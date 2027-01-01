/*
must: something a procedure opens and then loses. A procedure says what its caller owes with a comment above it:

	// must: close
	open :: proc(t: ^Transport, port: int) -> Error

A local opened by such a procedure is reported when some path leaves with it neither closed nor handed on, when it is
overwritten or opened again while still open, and when what was opened is dropped at once. Several closers may be named,
separated by commas. The openers of core (files, sockets, threads, libraries, virtual arenas) are known without a mark.

What is held is the first result if the closer takes one, else the argument the closer takes too. A path on which the
opener failed owes nothing: the rule follows `ok`, `err != nil`, `f == nil`, or_return and the like.

Handed on means: returned, stored, copied, its address kept, or passed to a procedure that closes or keeps it. That is
read from the called procedure's own text, also in imported packages.

Not seen, on purpose: things opened into fields, elements, globals, parameters and named results, a `switch` on the
error, a close under a condition that has nothing to do with the opening, and `main`. Closing twice is not reported.
*/
package odin_lint

import "core:fmt"
import "core:odin/ast"
import "core:odin/tokenizer"
import "core:path/filepath"
import "core:slice"
import "core:strings"

// A branch of an `if`, or a clause of a `switch`.
@(private = "file")
Arm :: struct {
	start, end: int,
	names:      []string, // that its condition mentions
	leaves:     bool, // ends in return, break or continue
	deferred:   bool,
}

@(private = "file")
Closing :: struct {
	name:   string, // of the closed variable
	closer: string,
	offset: int,
}

// `names = value`
@(private = "file")
Filled :: struct {
	start, end: int,
	names:      []string,
}

@(private = "file")
Opened :: struct {
	name:   string,
	pos:    tokenizer.Pos,
	opener: Opener,
	with:   string, // the opener as called
	close:  string, // the call that closes it
}

// What is collected from a procedure before it runs.
@(private = "file")
Must_Survey :: struct {
	c:        ^Check,
	arms:     [dynamic]Arm,
	tags:     [dynamic]^ast.Expr, // what a `switch` decides by
	deferred: [dynamic][2]int,
	closings: [dynamic]Closing,
	filled:   [dynamic]Filled,
	operands: map[^ast.Expr]bool, // names that are only an operand, as in `key in seen`
	excluded: map[i32]bool, // named results and static variables
	opened:   map[int]Opened, // by the offset of the call
}

// What a condition says about an opening.
@(private = "file")
Outcome :: enum {
	Unknown,
	Failed, // nothing was opened
}

@(private = "file")
OPEN :: 1

@(private = "file")
LINKED :: 1 // Fact.from: `other` is the variable with the opener's error or success

rule_must :: proc(c: ^Check) {
	report_marks(c)
	for p in c.procs {
		if is_inactive(c, p.lit) || p.name == "main" {
			continue
		}
		s := must_survey(c, p.lit)
		f := Flow {
			c         = c,
			on_event  = must_event,
			lit       = p.lit,
			own_calls = true,
			user      = &s,
		}
		exec(&f, p.lit.body)
		emit(&f, {kind = .Exit, at = p.lit.body.end.offset - 1})
	}
}

// --- before the run ---

@(private = "file")
must_survey :: proc(c: ^Check, lit: ^ast.Proc_Lit) -> Must_Survey {
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		must_survey_node((^Must_Survey)(v.data), node)
		return v
	}
	s := Must_Survey {
		c = c,
	}
	v := ast.Visitor{visit, &s}
	ast.walk(&v, lit.body)
	if lit.type.results != nil {
		for field in lit.type.results.list {
			must_exclude(&s, field.names)
		}
	}
	for &arm in s.arms {
		for span in s.deferred {
			arm.deferred ||= span[0] <= arm.start && arm.start < span[1]
		}
	}
	return s
}

@(private = "file")
must_exclude :: proc(s: ^Must_Survey, names: []^ast.Expr) {
	for name in names {
		if place, ok := place_of(s.c, name); ok {
			s.excluded[place.entity] = true
		}
	}
}

@(private = "file")
must_survey_node :: proc(s: ^Must_Survey, node: ^ast.Node) {
	#partial switch n in node.derived {
	case ^ast.Defer_Stmt:
		append(&s.deferred, [2]int{n.pos.offset, n.end.offset})
	case ^ast.If_Stmt:
		names := names_in(n.cond)
		must_add_arm(s, n.body, names)
		if n.else_stmt != nil {
			must_add_arm(s, n.else_stmt, names)
		}
	case ^ast.Switch_Stmt:
		must_survey_switch(s, n.cond, n.body)
	case ^ast.Type_Switch_Stmt:
		tag, ok := n.tag.derived.(^ast.Assign_Stmt)
		must_survey_switch(s, ok && len(tag.rhs) == 1 ? tag.rhs[0] : n.expr, n.body)
	case ^ast.Binary_Expr:
		if n.op.kind != .Cmp_And && n.op.kind != .Cmp_Or {
			s.operands[ast.unparen_expr(n.left)] = true
			s.operands[ast.unparen_expr(n.right)] = true
		}
	case ^ast.Assign_Stmt:
		must_survey_filled(s, n.lhs, n.rhs)
	case ^ast.Value_Decl:
		if is_static(n) {
			must_exclude(s, n.names)
		}
		must_survey_filled(s, n.names, n.values)
	case ^ast.Call_Expr:
		callee := callee_of(s.c, n) or_else Callee{}
		for arg in n.args {
			if name := bare_name(arg); name != "" {
				append(&s.closings, Closing{name, callee.called, n.pos.offset})
			}
		}
	}
}

@(private = "file")
must_survey_switch :: proc(s: ^Must_Survey, tag: ^ast.Expr, body: ^ast.Stmt) {
	block, ok := body.derived.(^ast.Block_Stmt)
	if !ok {
		return
	}
	if tag != nil {
		append(&s.tags, tag)
	}
	for stmt in block.stmts {
		clause := stmt.derived.(^ast.Case_Clause) or_continue
		names: [dynamic]string
		append(&names, ..names_in(tag))
		for expr in clause.list {
			append(&names, ..names_in(expr))
			if tag == nil {
				append(&s.tags, expr)
			}
		}
		append(&s.arms, Arm{clause.pos.offset, clause.end.offset, names[:], must_leaves(clause.body), false})
	}
}

@(private = "file")
must_survey_filled :: proc(s: ^Must_Survey, targets, values: []^ast.Expr) {
	for value, i in values {
		names: [dynamic]string
		for target, k in targets {
			if len(values) == 1 || i == k {
				append(&names, text_of(s.c, target))
			}
		}
		append(&s.filled, Filled{value.pos.offset, value.end.offset, names[:]})
	}
}

@(private = "file")
must_add_arm :: proc(s: ^Must_Survey, body: ^ast.Stmt, names: []string) {
	block, ok := body.derived.(^ast.Block_Stmt)
	if ok {
		append(&s.arms, Arm{body.pos.offset, body.end.offset, names, must_leaves(block.stmts), false})
	}
}

@(private = "file")
must_leaves :: proc(stmts: []^ast.Stmt) -> bool {
	if len(stmts) == 0 {
		return false
	}
	#partial switch s in stmts[len(stmts) - 1].derived {
	case ^ast.Return_Stmt:
		return true
	case ^ast.Branch_Stmt:
		return s.tok.kind != .Fallthrough
	}
	return false
}

@(private = "file")
names_in :: proc(expr: ^ast.Expr) -> []string {
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		if ident, ok := node.derived.(^ast.Ident); ok {
			append((^[dynamic]string)(v.data), ident.name)
		}
		return v
	}
	names: [dynamic]string
	if expr != nil {
		v := ast.Visitor{visit, &names}
		ast.walk(&v, expr)
	}
	return names[:]
}

// "x" for `x`, `&x`, `x^` and `T(x)`.
@(private = "file")
bare_name :: proc(expr: ^ast.Expr) -> string {
	bare := bare_operand(expr)
	if bare == nil {
		return ""
	}
	ident, ok := bare.derived.(^ast.Ident)
	return ok ? ident.name : ""
}

@(private = "file")
spans :: proc(node: ^ast.Node, offset: int) -> bool {
	return node != nil && node.pos.offset <= offset && offset < node.end.offset
}

// True when which paths close the variable depends on something the flow engine cannot follow.
@(private = "file")
must_guarded :: proc(s: ^Must_Survey, name: string, opener: Opener, call: ^ast.Call_Expr) -> bool {
	at := call.pos.offset
	own: [dynamic]string // names whose test the run follows
	append(&own, name, "nil", "true", "false")
	for fill in s.filled {
		if fill.start <= at && at < fill.end {
			append(&own, ..fill.names)
		}
	}
	for tag in s.tags {
		if spans(tag, at) {
			return true
		}
		for mentioned in names_in(tag) {
			if mentioned == name || slice.contains(own[4:], mentioned) {
				return true
			}
		}
	}
	for closing in s.closings {
		if closing.name != name || !slice.contains(opener.closers, closing.closer) {
			continue
		}
		inner := Arm{}
		for arm in s.arms {
			holds_closing := arm.start <= closing.offset && closing.offset < arm.end
			holds_opening := arm.start <= at && at < arm.end
			if holds_closing && !holds_opening && arm.start >= inner.start {
				inner = arm
			}
		}
		if inner.end == 0 || (inner.leaves && !inner.deferred) {
			continue
		}
		for mentioned in inner.names {
			if !slice.contains(own[:], mentioned) {
				return true
			}
		}
	}
	return false
}

@(private = "file")
must_conditional :: proc(s: ^Must_Survey, offset: int) -> bool {
	for arm in s.arms {
		if arm.start <= offset && offset < arm.end {
			return true
		}
	}
	return false
}

// --- during the run ---

@(private = "file")
must_event :: proc(f: ^Flow, e: Event) {
	s := (^Must_Survey)(f.user)
	#partial switch e.kind {
	case .Read:
		if (e.use == .Value || e.use == .Return) && e.place.path == "" && e.node not_in s.operands {
			delete_key(&f.state.facts, e.place) // a copy
		}
	case .Address:
		if e.use != .Arg && e.has_place {
			delete_key(&f.state.facts, Place{e.place.entity, ""})
		}
	case .Call:
		must_call(f, s, e)
	case .Write:
		must_write(f, s, e)
	case .Branch:
		must_branch(f, e)
	case .Exit:
		must_exit(f, s, e.at)
	}
}

@(private = "file")
must_call :: proc(f: ^Flow, s: ^Must_Survey, e: Event) {
	callee, known := callee_of(f.c, e.call)
	if known && e.use == .Discard && must_insists(callee) {
		must_learn(f, e.call, true)
		return
	}
	opener, opens := opener_of(f.c, callee)
	opens &&= known && !must_cleans_itself(f.c, callee, opener, e.call)
	for arg, i in e.call.args {
		bare := bare_operand(arg)
		place, ok := place_of(f.c, bare)
		if !ok || place not_in f.state.facts || (opens && i == opener.param) {
			continue
		}
		held := s.opened[f.state.facts[place].at]
		if !known || must_takes(f.c, callee, arg, i, held.opener) {
			delete_key(&f.state.facts, place)
		}
	}
	if !opens {
		return
	}
	if opener.param < 0 {
		if e.use == .Discard {
			must_dropped(f.c, e.call, opener)
		}
		return
	}
	if opener.param >= len(e.call.args) {
		return
	}
	target, is_address := ast.unparen_expr(e.call.args[opener.param]).derived.(^ast.Unary_Expr)
	if !is_address || target.op.kind != .And {
		return
	}
	place, ok := place_of(f.c, target.expr)
	if !ok || !must_followed(f.c, s, place) {
		return
	}
	if old, had := f.state.facts[place]; had {
		if !must_same_part(s.opened[old.at].opener, opener) {
			return // `init(&w)` and then `start(&w)`: the first one goes on being followed
		}
		must_lost(f.c, s, old, e.call, place)
	}
	must_open(f, s, place, text_of(f.c, target.expr), opener, e.call)
}

// Two openers with no closer in common open different things in one variable.
@(private = "file")
must_same_part :: proc(a, b: Opener) -> bool {
	for closer in a.closers {
		if slice.contains(b.closers, closer) {
			return a.folder == b.folder
		}
	}
	return false
}

// `testing.expect(t, !open(&l))`: what comes after is about the case where that holds.
@(private = "file")
must_insists :: proc(callee: Callee) -> bool {
	switch callee.called {
	case "expect", "expectf", "expect_value":
		return callee.pkg == "testing"
	case "assert", "assertf", "ensure", "ensuref":
		return callee.pkg == "runtime"
	}
	return false
}

// Only plain locals: who closes a field, a global or a parameter is not decided here.
@(private = "file")
must_followed :: proc(c: ^Check, s: ^Must_Survey, place: Place) -> bool {
	e := entity(c, place.entity) or_return
	return place.path == "" && e.kind == .Variable && e.pkg == "" && place.entity not_in s.excluded
}

@(private = "file")
must_open :: proc(f: ^Flow, s: ^Must_Survey, place: Place, name: string, opener: Opener, call: ^ast.Call_Expr) {
	delete_key(&f.state.facts, place)
	if must_guarded(s, name, opener, call) {
		return
	}
	s.opened[call.pos.offset] = {
		name   = name,
		pos    = call.pos,
		opener = opener,
		with   = text_of(f.c, call.expr),
		close  = must_close_text(f.c, name, opener, call),
	}
	f.state.facts[place] = {
		kind = OPEN,
		at   = call.pos.offset,
	}
}

// `transport.close(&t)` for something opened with `transport.open(&t)`.
@(private = "file")
must_close_text :: proc(c: ^Check, name: string, opener: Opener, call: ^ast.Call_Expr) -> string {
	prefix := ""
	if selector, ok := ast.unparen_expr(call.expr).derived.(^ast.Selector_Expr); ok {
		prefix = fmt.tprintf("%s.", text_of(c, selector.expr))
	}
	return fmt.aprintf("%s%s(%s%s)", prefix, opener.closers[0], opener.param >= 0 ? "&" : "", name)
}

// `self_cleanup = true`: the thread frees itself.
@(private = "file")
must_cleans_itself :: proc(c: ^Check, callee: Callee, opener: Opener, call: ^ast.Call_Expr) -> bool {
	for arg, i in call.args {
		if field, named := arg.derived.(^ast.Field_Value); named {
			if text_of(c, field.field) == "self_cleanup" {
				return text_of(c, field.value) != "false"
			}
		} else if param_of(opener.folder, callee.name, i) == "self_cleanup" {
			return text_of(c, arg) != "false"
		}
	}
	return false
}

// Whether the called procedure closes the argument, or keeps it.
@(private = "file")
must_takes :: proc(c: ^Check, callee: Callee, arg: ^ast.Expr, index: int, opener: Opener) -> bool {
	e := entity(c, callee.entity) or_else nil
	if e == nil || e.kind == .Variable || e.kind == .Parameter || e.kind == .Field {
		return true
	}
	if callee.pkg == "runtime" || e.kind == .Builtin || e.file < 0 || e.file >= len(c.sem.files) {
		return index > 0 && keeps_by_name(callee.called) || callee.called == "free" || callee.called == "delete"
	}
	folder := filepath.dir(c.sem.files[e.file])
	if folder == opener.folder && (slice.contains(opener.closers, callee.called) || slice.contains(opener.closers, callee.name)) {
		return true
	}
	if folder == opener.folder && is_core(folder) {
		return false // `net.set_blocking(socket, true)`, `virtual.arena_allocator(&arena)`
	}
	_, named := arg.derived.(^ast.Field_Value)
	return named || proc_takes(folder, callee.name, index, opener)
}

@(private = "file")
must_write :: proc(f: ^Flow, s: ^Must_Survey, e: Event) {
	if e.ranged {
		return
	}
	for _, &fact in f.state.facts {
		if fact.from == LINKED && e.has_place && fact.other == e.place {
			fact.from = 0 // the error now belongs to something else
		}
	}
	for place, &fact in f.state.facts {
		in_place := s.opened[fact.at].opener.param >= 0
		if e.rhs != nil && spans(e.rhs, fact.at) && e.has_place && place != e.place && (in_place || e.result > 0) {
			fact.other = e.place
			fact.from = LINKED
		}
	}
	call, opener, opens := must_opening(f.c, e.rhs)
	opens &&= e.result == 0 && opener.param < 0
	if opens && !e.has_place && text_of(f.c, e.node) == "_" {
		must_dropped(f.c, call, opener)
		return
	}
	if !e.has_place || e.place.path != "" {
		return
	}
	if e.had_old && !slice.contains(names_in(e.rhs), s.opened[e.old_fact.at].name) {
		must_lost(f.c, s, e.old_fact, e.node, e.place)
	}
	if opens && must_followed(f.c, s, e.place) {
		must_open(f, s, e.place, text_of(f.c, e.node), opener, call)
	}
}

// The opener a value comes from, through or_return, or_else and casts.
@(private = "file")
must_opening :: proc(c: ^Check, value: ^ast.Expr) -> (call: ^ast.Call_Expr, opener: Opener, ok: bool) {
	at := value
	for at != nil {
		#partial switch e in at.derived {
		case ^ast.Paren_Expr:
			at = e.expr
		case ^ast.Or_Return_Expr:
			at = e.expr
		case ^ast.Or_Branch_Expr:
			at = e.expr
		case ^ast.Or_Else_Expr:
			at = e.x
		case ^ast.Type_Cast:
			at = e.expr
		case ^ast.Call_Expr:
			callee := callee_of(c, e) or_return
			opener = opener_of(c, callee) or_return
			return e, opener, !must_cleans_itself(c, callee, opener, e)
		case:
			return
		}
	}
	return
}

// --- conditions ---

@(private = "file")
must_branch :: proc(f: ^Flow, e: Event) {
	if !e.failed {
		must_learn(f, e.node, e.holds)
		return
	}
	failed: [dynamic]Place
	for place, fact in f.state.facts {
		if must_concerns(f.c, e.node, place, fact) {
			append(&failed, place)
		}
	}
	must_forget(f, failed[:])
}

// Drops every opening that failed, given that `cond` came out as `holds`.
@(private = "file")
must_learn :: proc(f: ^Flow, cond: ^ast.Expr, holds: bool) {
	failed: [dynamic]Place
	for place, fact in f.state.facts {
		if must_outcome(f.c, cond, holds, place, fact) == .Failed {
			append(&failed, place)
		}
	}
	must_forget(f, failed[:])
}

@(private = "file")
must_forget :: proc(f: ^Flow, places: []Place) {
	for place in places {
		delete_key(&f.state.facts, place)
	}
}

// Whether the expression contains the opening, or the variable with its error.
@(private = "file")
must_concerns :: proc(c: ^Check, expr: ^ast.Expr, place: Place, fact: Fact) -> bool {
	Search :: struct {
		c:     ^Check,
		place: Place,
		found: bool,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		search := (^Search)(v.data)
		if ident, ok := node.derived.(^ast.Ident); ok {
			at, _ := place_of(search.c, ident)
			search.found ||= at == search.place
		}
		return v
	}
	if spans(expr, fact.at) {
		return true
	}
	if fact.from != LINKED {
		return false
	}
	search := Search{c, fact.other, false}
	v := ast.Visitor{visit, &search}
	ast.walk(&v, expr)
	return search.found
}

@(private = "file")
Subject :: enum {
	Other,
	Handle,
	Status, // the error or success of the opening
}

@(private = "file")
must_subject :: proc(c: ^Check, expr: ^ast.Expr, place: Place, fact: Fact) -> Subject {
	at := ast.unparen_expr(expr)
	for {
		if cast_expr, ok := at.derived.(^ast.Type_Cast); ok {
			at = ast.unparen_expr(cast_expr.expr)
			continue
		}
		break
	}
	if call, ok := at.derived.(^ast.Call_Expr); ok {
		if call.pos.offset == fact.at {
			return .Status
		}
		if len(call.args) != 1 {
			return .Other
		}
		// `i32(f)` and `is_valid(f)` say something about the opening, `flush(f)` does not.
		subject := must_subject(c, call.args[0], place, fact)
		return subject == .Handle && !must_tests(c, call) ? .Other : subject
	}
	found, known := place_of(c, at)
	switch {
	case !known:
		return .Other
	case is_within(found, place):
		return .Handle
	case fact.from == LINKED && is_within(found, fact.other):
		return .Status
	}
	return .Other
}

// What is known about the opening once `cond` came out as `holds`.
@(private = "file")
must_outcome :: proc(c: ^Check, cond: ^ast.Expr, holds: bool, place: Place, fact: Fact) -> Outcome {
	#partial switch e in cond.derived {
	case ^ast.Paren_Expr:
		return must_outcome(c, e.expr, holds, place, fact)
	case ^ast.Unary_Expr:
		return e.op.kind == .Not ? must_outcome(c, e.expr, !holds, place, fact) : .Unknown
	case ^ast.Ident, ^ast.Selector_Expr:
		return !holds && must_subject(c, cond, place, fact) != .Other ? .Failed : .Unknown
	case ^ast.Call_Expr:
		return must_call_outcome(c, e, holds, place, fact)
	case ^ast.Binary_Expr:
		#partial switch e.op.kind {
		case .Cmp_And, .Cmp_Or:
			left := must_outcome(c, e.left, holds, place, fact)
			right := must_outcome(c, e.right, holds, place, fact)
			if (e.op.kind == .Cmp_And) == holds { // both sides came out as `holds`
				return left == .Failed || right == .Failed ? .Failed : .Unknown
			}
			// At least one did. An opening on the right did not run if it was the left one.
			return right == .Failed && (left == .Failed || spans(e.right, fact.at)) ? .Failed : .Unknown
		case .Cmp_Eq, .Not_Eq:
			return must_compared(c, e.left, e.right, (e.op.kind == .Cmp_Eq) == holds, place, fact)
		case .Lt, .Lt_Eq:
			return holds && must_subject(c, e.left, place, fact) != .Other ? .Failed : .Unknown
		case .Gt, .Gt_Eq:
			return !holds && must_subject(c, e.left, place, fact) != .Other ? .Failed : .Unknown
		}
	}
	return .Unknown
}

// A cast written as a call, or a procedure such as `is_valid`.
@(private = "file")
must_tests :: proc(c: ^Check, call: ^ast.Call_Expr) -> bool {
	callee, known := callee_of(c, call)
	return !known || strings.has_prefix(callee.called, "is_") || strings.contains(callee.called, "valid")
}

// `testing.expect(t, ok)` and `is_ok(err)` come out as what they are given does.
@(private = "file")
must_call_outcome :: proc(c: ^Check, call: ^ast.Call_Expr, holds: bool, place: Place, fact: Fact) -> Outcome {
	if call.pos.offset == fact.at {
		return holds ? .Unknown : .Failed
	}
	callee, known := callee_of(c, call)
	compares := known && callee.called == "expect_value"
	for arg, i in call.args {
		if must_subject(c, arg, place, fact) == .Handle && !must_tests(c, call) {
			continue
		}
		if must_outcome(c, arg, holds, place, fact) == .Failed {
			return .Failed
		}
		// `testing.expect_value(t, err, nil)`, but not the `t` before it
		if compares && i == 1 && len(call.args) > 2 && must_compared(c, arg, call.args[2], holds, place, fact) == .Failed {
			return .Failed
		}
	}
	return .Unknown
}

@(private = "file")
must_compared :: proc(c: ^Check, left, right: ^ast.Expr, equal: bool, place: Place, fact: Fact) -> Outcome {
	subject, other := must_subject(c, left, place, fact), right
	if subject == .Other {
		subject, other = must_subject(c, right, place, fact), left
	}
	if subject == .Other {
		return .Unknown
	}
	nonzero, known := is_nonzero(other)
	if !known {
		if selector, ok := other.derived.(^ast.Selector_Expr); ok {
			known = strings.equal_fold(selector.field.name, "none")
		} else if implicit, is_implicit := other.derived.(^ast.Implicit_Selector_Expr); is_implicit {
			name := implicit.field.name
			known = strings.equal_fold(name, "none") || strings.equal_fold(name, "ok") || strings.equal_fold(name, "success")
		}
	}
	text := text_of(c, other)
	if known && subject == .Status && text != "false" && text != "true" {
		return equal ? .Unknown : .Failed // `err == nil` is success
	}
	if text == "true" {
		nonzero = true
	}
	return equal != nonzero ? .Failed : .Unknown
}

// --- reports ---

@(private = "file")
must_lost :: proc(c: ^Check, s: ^Must_Survey, old: Fact, now: ^ast.Expr, place: Place) {
	opened := s.opened[old.at]
	// Run again by a loop: the same call, or the declaration before it.
	if now.pos.offset <= old.at {
		report(
			c,
			opened.pos,
			"`%s` is opened here by `%s` and %s still open when the loop comes round again; call `%s` before that",
			opened.name,
			opened.with,
			old.maybe ? "may be" : "is",
			opened.close,
		)
		return
	}
	// Two branches that each open look like this on the second pass of a loop.
	if old.maybe && must_conditional(s, now.pos.offset) && must_conditional(s, old.at) {
		return
	}
	report(
		c,
		now.pos,
		"`%s` is set here while what `%s` opened on line %d may still be open, and nothing can close that afterwards; call `%s` first",
		opened.name,
		opened.with,
		opened.pos.line,
		opened.close,
	)
}

@(private = "file")
must_dropped :: proc(c: ^Check, call: ^ast.Call_Expr, opener: Opener) {
	report(
		c,
		call.pos,
		"what `%s` opens is dropped here, so nothing can close it; keep the result and give it to `%s`",
		text_of(c, call.expr),
		opener.closers[0],
	)
}

@(private = "file")
must_exit :: proc(f: ^Flow, s: ^Must_Survey, at: int) {
	// Reports are deduplicated by position, so the order of the map only picks which exit is named.
	for _, fact in f.state.facts {
		opened := s.opened[fact.at]
		report(
			f.c,
			opened.pos,
			"`%s` is opened here by `%s` but %s still open when the procedure leaves on line %d; call `%s` before that, or defer it once the opening succeeded",
			opened.name,
			opened.with,
			fact.maybe ? "on some path is" : "is",
			line_of(f.c, at),
			opened.close,
		)
	}
}
