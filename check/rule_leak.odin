/*
leak: memory a procedure allocates with the default allocator and then loses. A local set from `new`, `make`,
`strings.clone`, `fmt.aprintf` and the like is reported when some path leaves the procedure with it neither freed nor
handed on, or when it is overwritten.

Handed on means: returned, stored anywhere but a plain local, copied, sliced into something, its address taken, or
passed to a procedure not known to only borrow it.

Not seen, on purpose, to avoid false alarms: a variable freed or set under an `if` that tests it (or tests the error
it came with) or under an `if` in a `defer`, one allocated and freed under two different conditions, one used in a `switch` that covers an enum
without a default, exits under `if x == nil` or an error check, procedures that assign `context` or call `free_all`,
procedures that a caller in the same package may run with another `context.allocator`, and `main`.

Memory in fields and elements is followed in some forms only, each in its own file:
- leak_elements.odin: a list or map deleted without what was in it;
- leak_forgotten.odin: a destroy procedure that forgets a field;
- leak_next_turn.odin: a variable that gets new memory on every turn of a loop;
- leak_through.odin: memory that a call returns, keeps or puts in a field.
What a call that failed gave is no leak: leak_failed.odin. Nor is what is lost right before the program ends:
leak_exits.odin.
*/
package odin_lint

import "core:odin/ast"
import "core:odin/tokenizer"
import "core:slice"
import "core:strings"

// A branch of an `if` or a clause of a `switch`.
Leak_Region :: struct {
	start, end: int,
	names:      []string, // that the condition mentions
	nils:       []string, // that the condition compares with nil
	complete:   bool, // a clause of a switch that may cover every case without a default
}

Leak_Mention :: struct {
	name:   string,
	offset: int,
}

Leak_Allocation :: struct {
	name:    string,
	pos:     tokenizer.Pos,
	release: string, // the statement that frees it
	error:   string, // the variable for the last of several results, "" if none
}

Leak_Loss :: struct {
	exit:  int, // offset
	maybe: bool,
}

// What is collected from a procedure before it runs.
Leak_Survey :: struct {
	c:           ^Check,
	regions:     [dynamic]Leak_Region,
	deferred:    [dynamic]Leak_Region, // `defer` statements
	changes:     [dynamic]Leak_Mention, // names freed or assigned
	releases:    [dynamic]Leak_Mention, // names freed
	idents:      [dynamic]Leak_Mention,
	errors:      map[int]string, // offset of a call to the last of several variables it fills
	operands:    map[^ast.Expr]bool, // names that are only an operand, as in `key in seen`
	results:     map[i32]bool, // named results
	allocations: map[int]Leak_Allocation,
	context_at:  int, // first assignment to `context` or `context.allocator`, or max(int)
	frees_all:   bool,
	dropped:     map[^ast.Expr]bool, // calls whose result is only looked at, as in `f()[0]`
	losses:      map[int]Leak_Loss, // by allocation: the first exit that loses it
	settled:     map[int]bool, // allocations that some path frees or hands on
	returned:    map[int]Fact, // what was known of a returned variable, by its offset
	exposed:     map[i32]bool, // variables that something else may point into or share memory with
	blind:       map[int]bool, // offsets of allocations put in a field without a look at what it held
	is_main:     bool, // what it still owns at its end goes with the program
	callers:     string, // the parameter `allocator := context.allocator`, which counts as the default one. "" if none
	run:         ^Leak_Run, // set while the procedure is run to find out what it does for its callers
}

rule_leak :: proc(c: ^Check) {
	leak_scan_package(c)
	leak_forgotten(c)
	for p in c.procs {
		if is_inactive(c, p.lit) || p.name in inheriting {
			continue
		}
		survey := leak_survey(c, p.lit)
		if survey.frees_all {
			continue
		}
		survey.is_main = p.name == "main"
		leak_elements(c, &survey, p.lit)
		leak_next_turn(c, &survey, p.lit)
		f := Flow {
			c         = c,
			on_event  = leak_event,
			lit       = p.lit,
			own_calls = true,
			user      = &survey,
		}
		exec(&f, p.lit.body)
		emit(&f, {kind = .Exit, at = p.lit.body.end.offset - 1})
		leak_report(&survey)
	}
}

// --- before the run ---

// Procedures of the package that may run with an allocator set by a caller: named in a procedure that assigns
// `context.allocator`, or named in one of those, and so on.
@(private = "file")
inheriting: map[string]bool

@(private = "file")
scanned: bool

@(private = "file")
Names :: struct {
	c:       ^Check,
	used:    [dynamic]string,
	callers: string, // as in `Leak_Survey`
	swaps:   bool,
}

@(private = "file")
leak_scan_package :: proc(c: ^Check) {
	if scanned {
		return
	}
	scanned = true
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		names := (^Names)(v.data)
		#partial switch n in node.derived {
		case ^ast.Ident:
			append(&names.used, n.name)
		case ^ast.Assign_Stmt:
			for target in n.lhs {
				names.swaps ||=
					text_of(names.c, target) == "context.allocator" &&
					!leak_sets_default(names.c, n, names.callers)
			}
		}
		return v
	}
	uses: map[string][]string
	queue: [dynamic]string
	for &exported in c.sem.exported {
		other := load_file(c.sem, &exported) or_continue
		leak_scan_tables(&other, visit, &uses)
		for p in other.procs {
			names := Names {
				c       = &other,
				callers = leak_default_param(&other, p.lit),
			}
			v := ast.Visitor{visit, &names}
			ast.walk(&v, p.lit.body)
			// Procedures private to their files may share a name.
			used := slice.concatenate([][]string{uses[p.name], names.used[:]})
			uses[p.name] = used
			if names.swaps {
				append(&queue, ..names.used[:])
			}
		}
	}
	for len(queue) > 0 {
		name := pop(&queue)
		if name in uses && name not_in inheriting {
			inheriting[name] = true
			append(&queue, ..uses[name])
		}
	}
}

// Naming a table of procedures may run any of them.
@(private = "file")
leak_scan_tables :: proc(
	c: ^Check,
	visit: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor,
	uses: ^map[string][]string,
) {
	for decl in c.file.decls {
		table := decl.derived.(^ast.Value_Decl) or_continue
		names := Names {
			c = c,
		}
		v := ast.Visitor{visit, &names}
		for value in table.values {
			if _, is_proc := value.derived.(^ast.Proc_Lit); !is_proc {
				ast.walk(&v, value)
			}
		}
		for name in table.names {
			if len(names.used) > 0 {
				uses[text_of(c, name)] = names.used[:]
			}
		}
	}
}

leak_survey :: proc(c: ^Check, lit: ^ast.Proc_Lit) -> Leak_Survey {
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		leak_survey_node((^Leak_Survey)(v.data), node)
		return v
	}
	s := Leak_Survey {
		c          = c,
		context_at = max(int),
		callers    = leak_default_param(c, lit),
	}
	v := ast.Visitor{visit, &s}
	ast.walk(&v, lit.body)
	if lit.type.results != nil {
		for field in lit.type.results.list {
			for name in field.names {
				if place, ok := place_of(c, name); ok {
					s.results[place.entity] = true
				}
			}
		}
	}
	return s
}

@(private = "file")
leak_survey_node :: proc(s: ^Leak_Survey, node: ^ast.Node) {
	#partial switch n in node.derived {
	case ^ast.Ident:
		append(&s.idents, Leak_Mention{n.name, n.pos.offset})
	case ^ast.Defer_Stmt:
		append(&s.deferred, Leak_Region{start = n.pos.offset, end = n.end.offset})
	case ^ast.If_Stmt:
		region := Leak_Region {
			start = n.body.pos.offset,
			end   = n.end.offset,
		}
		region.names, region.nils = leak_condition(n.cond)
		// `if _, full := err.(Out_Of_Space); full {`: also about `err`.
		if n.init != nil {
			region.names = slice.concatenate([][]string{region.names, leak_init_names(n.init)})
		}
		append(&s.regions, region)
	case ^ast.Switch_Stmt:
		leak_survey_clauses(s, n.cond, n.body, n.cond != nil && !n.partial)
	case ^ast.Type_Switch_Stmt:
		tag, ok := n.tag.derived.(^ast.Assign_Stmt)
		expr := ok && len(tag.rhs) == 1 ? tag.rhs[0] : n.expr
		leak_survey_clauses(s, expr, n.body, !n.partial)
	case ^ast.Binary_Expr:
		if n.op.kind != .Cmp_And && n.op.kind != .Cmp_Or {
			s.operands[ast.unparen_expr(n.left)] = true
			s.operands[ast.unparen_expr(n.right)] = true
		}
	case ^ast.Assign_Stmt:
		leak_survey_assign(s, n)
	case ^ast.Value_Decl:
		if len(n.names) >= 2 && len(n.values) == 1 {
			leak_survey_error(s, n.names[len(n.names) - 1], n.values[0])
		}
		if len(n.names) > 0 && len(n.values) == 1 {
			leak_survey_blank(s, n.names[0], n.values[0])
		}
	case ^ast.Call_Expr:
		leak_survey_call(s, n)
	case ^ast.Index_Expr:
		s.dropped[ast.unparen_expr(n.expr)] = true
	case ^ast.Deref_Expr:
		s.dropped[ast.unparen_expr(n.expr)] = true
	case ^ast.Range_Stmt:
		s.dropped[ast.unparen_expr(n.expr)] = true
	}
}

@(private = "file")
leak_init_names :: proc(init: ^ast.Stmt) -> []string {
	names: [dynamic]string
	if decl, ok := init.derived.(^ast.Value_Decl); ok {
		for value in decl.values {
			used, _ := leak_condition(value)
			append(&names, ..used)
		}
	}
	return names[:]
}

@(private = "file")
leak_survey_blank :: proc(s: ^Leak_Survey, target, value: ^ast.Expr) {
	if text_of(s.c, target) == "_" {
		s.dropped[ast.unparen_expr(value)] = true
	}
}

@(private = "file")
leak_survey_clauses :: proc(
	s: ^Leak_Survey,
	tag: ^ast.Expr,
	body: ^ast.Stmt,
	may_be_complete: bool,
) {
	block, ok := body.derived.(^ast.Block_Stmt)
	if !ok {
		return
	}
	has_default := false
	for stmt in block.stmts {
		clause := stmt.derived.(^ast.Case_Clause) or_continue
		has_default ||= len(clause.list) == 0
	}
	names, _ := leak_condition(tag)
	for stmt in block.stmts {
		clause := stmt.derived.(^ast.Case_Clause) or_continue
		append(
			&s.regions,
			Leak_Region {
				start = clause.pos.offset,
				end = clause.end.offset,
				names = names,
				complete = may_be_complete && !has_default,
			},
		)
	}
}

@(private = "file")
leak_survey_assign :: proc(s: ^Leak_Survey, n: ^ast.Assign_Stmt) {
	for target in n.lhs {
		text := text_of(s.c, target)
		if text == "context" ||
		   (text == "context.allocator" && !leak_sets_default(s.c, n, s.callers)) {
			s.context_at = min(s.context_at, n.pos.offset)
		}
		if ident, ok := target.derived.(^ast.Ident); ok {
			append(&s.changes, Leak_Mention{ident.name, n.pos.offset})
		}
	}
	if len(n.lhs) > 0 && len(n.rhs) == 1 {
		leak_survey_blank(s, n.lhs[0], n.rhs[0])
	}
	if len(n.lhs) >= 2 && len(n.rhs) == 1 {
		leak_survey_error(s, n.lhs[len(n.lhs) - 1], n.rhs[0])
	}
}

@(private = "file")
leak_survey_error :: proc(s: ^Leak_Survey, second, value: ^ast.Expr) {
	ident, ok := second.derived.(^ast.Ident)
	if ok && ident.name != "_" {
		s.errors[ast.unparen_expr(value).pos.offset] = ident.name
	}
}

@(private = "file")
leak_survey_call :: proc(s: ^Leak_Survey, call: ^ast.Call_Expr) {
	// What a literal argument holds goes where the argument goes, which may be into a procedure that only borrows it.
	for arg in call.args {
		literal := arg.derived.(^ast.Comp_Lit) or_continue
		for elem in literal.elems {
			field, named := elem.derived.(^ast.Field_Value)
			s.operands[ast.unparen_expr(named ? field.value : elem)] = true
		}
	}
	callee, ok := callee_of(s.c, call)
	if !ok {
		return
	}
	switch callee.called {
	case "free_all":
		s.frees_all = true
	case "free", "delete", "builder_destroy":
		if len(call.args) == 0 {
			return
		}
		if name := leak_root_name(call.args[0]); name != "" {
			append(&s.changes, Leak_Mention{name, call.pos.offset})
			append(&s.releases, Leak_Mention{name, call.pos.offset})
		}
	}
}

// `x`, `x[:]`, `&x` and `x.buf` give "x".
@(private = "file")
leak_root_name :: proc(expr: ^ast.Expr) -> string {
	at := expr
	for at != nil {
		#partial switch e in at.derived {
		case ^ast.Ident:
			return e.name
		case ^ast.Paren_Expr:
			at = e.expr
		case ^ast.Slice_Expr:
			at = e.expr
		case ^ast.Selector_Expr:
			at = e.expr
		case ^ast.Unary_Expr:
			at = e.expr
		case:
			return ""
		}
	}
	return ""
}

@(private = "file")
leak_condition :: proc(cond: ^ast.Expr) -> (names, nils: []string) {
	Found :: struct {
		names, nils: [dynamic]string,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		found := (^Found)(v.data)
		#partial switch n in node.derived {
		case ^ast.Ident:
			append(&found.names, n.name)
		case ^ast.Binary_Expr:
			if n.op.kind != .Cmp_Eq && n.op.kind != .Not_Eq {
				break
			}
			for side, i in ([2]^ast.Expr{n.left, n.right}) {
				other := i == 0 ? n.right : n.left
				if ident, ok := other.derived.(^ast.Ident); ok && ident.name == "nil" {
					append(&found.nils, leak_root_name(side))
				}
			}
		}
		return v
	}
	found: Found
	if cond != nil {
		v := ast.Visitor{visit, &found}
		ast.walk(&v, cond)
	}
	return found.names[:], found.nils[:]
}

@(private = "file")
leak_inside :: proc(r: Leak_Region, offset: int) -> bool {
	return r.start <= offset && offset < r.end
}

leak_in_any :: proc(regions: []Leak_Region, offset: int) -> bool {
	for r in regions {
		if leak_inside(r, offset) {
			return true
		}
	}
	return false
}

leak_conditional :: proc(s: ^Leak_Survey, offset: int) -> bool {
	return leak_in_any(s.regions[:], offset)
}

// True when which paths free the variable depends on something the flow engine cannot follow.
leak_guarded :: proc(s: ^Leak_Survey, name, error: string, at: int) -> bool {
	conditional := leak_conditional(s, at)
	for r in s.regions {
		if slice.contains(r.names, name) || (error != "" && slice.contains(r.names, error)) {
			for change in s.changes {
				if change.name == name && leak_inside(r, change.offset) {
					return true
				}
			}
		}
		if (conditional && !leak_inside(r, at)) || leak_in_any(s.deferred[:], r.start) {
			for release in s.releases {
				if release.name == name && leak_inside(r, release.offset) {
					return true
				}
			}
		}
		if r.complete && !leak_inside(r, at) {
			for ident in s.idents {
				if ident.name == name && leak_inside(r, ident.offset) {
					return true
				}
			}
		}
	}
	return false
}

// --- during the run ---

leak_event :: proc(f: ^Flow, e: Event) {
	s := (^Leak_Survey)(f.user)
	#partial switch e.kind {
	case .Read:
		// A copy. Calls, returns and views are followed where they are seen whole.
		if fact, owned := f.state.facts[e.place]; owned && e.use == .Return {
			s.returned[e.node.pos.offset] = fact
		}
		if (e.use == .Value || e.use == .Return) &&
		   e.place.path == "" &&
		   e.node not_in s.operands {
			leak_settled(f, e.place)
		}
	case .Call:
		if e.use == .Discard || e.call in s.dropped {
			leak_dropped(f, s, e.call)
		}
		leak_call(f, s, e.call)
	case .Return:
		if s.run != nil {
			leak_returned(f, s, e.results)
		}
		for result in e.results {
			leak_hand_on(f, result)
		}
	case .Write:
		leak_write(f, s, e)
	case .Branch:
		if !e.failed {
			leak_branch(f, s, e.node, e.holds)
		}
	case .Exit:
		if s.run != nil {
			leak_left(f, s)
		} else if !s.is_main {
			leak_exit(f, s, e.at)
		}
	}
}

leak_builtin :: proc(c: ^Check, callee: Callee) -> bool {
	return callee.pkg == "runtime" || entity(c, callee.entity).kind == .Builtin
}

@(private = "file")
leak_call :: proc(f: ^Flow, s: ^Leak_Survey, call: ^ast.Call_Expr) {
	callee, known := callee_of(f.c, call)
	if target, ok := released(f.c, call); ok {
		leak_release(f, target)
		return
	}
	first := 0
	if known {
		builtin := leak_builtin(f.c, callee)
		switch {
		case never_returns(f.c, callee):
			return
		case callee.pkg == "strings" && callee.called == "builder_destroy" && len(call.args) > 0:
			leak_release(f, call.args[0])
			return
		case builtin && leak_appends(callee.called):
			first = 1
		case leak_borrows(callee, builtin):
			for arg in call.args {
				leak_dropped(f, s, arg)
			}
			return
		case leak_views(callee):
			return
		case !is_method_call(call):
			if summary := leak_summary(f.c, callee.entity); summary != nil {
				leak_forget_fields(f, s)
				leak_through_call(f, s, call, callee, summary)
				return
			}
		}
	}
	leak_forget_fields(f, s)
	for i in first ..< len(call.args) {
		spread := i == len(call.args) - 1 && call.ellipsis.kind == .Ellipsis
		if !spread || !leak_copies_plain(f.c, call.args[i]) {
			leak_hand_on(f, call.args[i])
		}
	}
	// `s.callback()` and `s->method()` may keep `s`.
	if selector, ok := ast.unparen_expr(call.expr).derived.(^ast.Selector_Expr); ok && first == 0 {
		if !is_package(f.c, selector.expr) {
			leak_hand_on(f, selector.expr)
		}
	}
}

// Borrows its first argument and keeps the others.
leak_appends :: proc(name: string) -> bool {
	switch name {
	case "append", "append_elem", "append_elems", "inject_at", "assign_at", "append_string":
		return true
	}
	return false
}

// Procedures that do not keep what they are given.
leak_borrows :: proc(callee: Callee, builtin: bool) -> bool {
	name := callee.called
	switch builtin ? "runtime" : callee.pkg {
	case "runtime":
		switch name {
		case "len", "cap", "copy", "clear", "reserve", "resize", "shrink", "print", "println", "printf", "assert",
		     "ensure", "min", "max", "size_of", "align_of", "type_of", "ordered_remove", "unordered_remove", "pop",
		     "pop_safe", "pop_front", "delete_key":
			return true
		}
	case "fmt":
		for prefix in ([?]string{"print", "eprint", "aprint", "tprint", "bprint", "sbprint", "caprint", "ctprint"}) {
			if strings.has_prefix(name, prefix) {
				return true
			}
		}
		return strings.has_prefix(name, "fprint") || strings.has_prefix(name, "assertf") || name == "panicf"
	case "strings":
		for prefix in ([?]string{"contains", "has_", "index", "last_index", "write_", "clone", "to_"}) {
			if strings.has_prefix(name, prefix) {
				return name != "to_string" && name != "to_reader"
			}
		}
		switch name {
		case "equal_fold", "compare", "count", "concatenate", "join", "repeat", "builder_len", "builder_reset",
		     "rune_count":
			return true
		}
	case "slice":
		switch name {
		case "contains", "linear_search", "binary_search", "sort", "sort_by", "reverse", "max", "min", "clone",
		     "concatenate", "equal":
			return true
		}
	case "strconv":
		return strings.has_prefix(name, "parse_")
	case "os":
		return name == "write_entire_file" || name == "exists"
	}
	return false
}

// Procedures whose result points into an argument: the argument goes where the result goes.
@(private = "file")
leak_views :: proc(callee: Callee) -> bool {
	switch callee.pkg {
	case "strings":
		return(
			callee.called == "to_string" ||
			strings.has_prefix(callee.called, "trim") ||
			strings.has_prefix(callee.called, "split") ||
			strings.has_prefix(callee.called, "truncate") ||
			callee.called == "fields" \
		)
	}
	return false
}

// Ends the fact of every variable whose memory `expr` can carry to where the expression goes.
leak_hand_on :: proc(f: ^Flow, expr: ^ast.Expr) {
	found: [dynamic]Place
	leak_carried(f.c, expr, &found)
	for place in found {
		leak_settled(f, place)
	}
}

// Freed or handed on here.
@(private = "file")
leak_settled :: proc(f: ^Flow, place: Place) {
	s := (^Leak_Survey)(f.user)
	if fact, owned := f.state.facts[place]; owned {
		s.settled[fact.at] = true
	}
	forget(&f.state, place)
}

@(private = "file")
leak_carried :: proc(c: ^Check, expr: ^ast.Expr, out: ^[dynamic]Place) {
	if expr == nil {
		return
	}
	#partial switch e in expr.derived {
	case ^ast.Ident:
		if place, ok := place_of(c, expr); ok {
			append(out, place)
		}
	case ^ast.Paren_Expr:
		leak_carried(c, e.expr, out)
	case ^ast.Slice_Expr:
		leak_carried(c, e.expr, out)
	case ^ast.Deref_Expr:
		leak_carried(c, e.expr, out)
	case ^ast.Type_Cast:
		leak_carried(c, e.expr, out)
	case ^ast.Auto_Cast:
		leak_carried(c, e.expr, out)
	case ^ast.Type_Assertion:
		leak_carried(c, e.expr, out)
	case ^ast.Unary_Expr:
		if e.op.kind == .And {
			leak_carried_address(c, e.expr, out)
		}
	case ^ast.Selector_Expr:
		if !leak_is_plain(type_of(c, expr)) {
			leak_carried(c, e.expr, out)
		}
	case ^ast.Index_Expr:
		if !leak_is_plain(type_of(c, expr)) {
			leak_carried(c, e.expr, out)
		}
	case ^ast.Ellipsis:
		if !leak_copies_plain(c, e.expr) {
			leak_carried(c, e.expr, out)
		}
	case ^ast.Field_Value:
		leak_carried(c, e.value, out)
	case ^ast.Comp_Lit:
		for elem in e.elems {
			leak_carried(c, elem, out)
		}
	case ^ast.Ternary_If_Expr:
		leak_carried(c, e.x, out)
		leak_carried(c, e.y, out)
	case ^ast.Ternary_When_Expr:
		leak_carried(c, e.x, out)
		leak_carried(c, e.y, out)
	case ^ast.Or_Else_Expr:
		leak_carried(c, e.x, out)
		leak_carried(c, e.y, out)
	case ^ast.Or_Return_Expr:
		leak_carried(c, e.expr, out)
	case ^ast.Call_Expr:
		// Other calls are handled when they run.
		if callee, ok := callee_of(c, e); ok && leak_views(callee) {
			for arg in e.args {
				leak_carried(c, arg, out)
			}
		}
	}
}

// `&x`, `&x.field` and `&x[i]` all point into x.
@(private = "file")
leak_carried_address :: proc(c: ^Check, expr: ^ast.Expr, out: ^[dynamic]Place) {
	#partial switch e in expr.derived {
	case ^ast.Selector_Expr:
		leak_carried_address(c, e.expr, out)
	case ^ast.Index_Expr:
		leak_carried_address(c, e.expr, out)
	case:
		leak_carried(c, expr, out)
	}
}

// `..xs` copies the elements, so plain ones leave nothing behind that points into xs.
@(private = "file")
leak_copies_plain :: proc(c: ^Check, spread: ^ast.Expr) -> bool {
	source := spread
	if ellipsis, ok := source.derived.(^ast.Ellipsis); ok {
		source = ellipsis.expr
	}
	if sliced, ok := source.derived.(^ast.Slice_Expr); ok {
		source = sliced.expr
	}
	return leak_is_plain(element_type(type_of(c, source)))
}

// A type that holds no pointer, as far as its name says.
leak_is_plain :: proc(type: string) -> bool {
	switch type {
	case "int", "uint", "i8", "i16", "i32", "i64", "u8", "u16", "u32", "u64", "f16", "f32", "f64", "bool", "byte",
	     "rune", "uintptr":
		return true
	}
	return false
}

// `delete(x)`, `delete(x[:])`, `builder_destroy(&x)` and `delete(sb.buf)` free x. `delete(x[i])` and `delete(p.buf)` through a pointer do not.
@(private = "file")
leak_release :: proc(f: ^Flow, target: ^ast.Expr) {
	at := target
	for at != nil {
		#partial switch e in at.derived {
		case ^ast.Paren_Expr:
			at = e.expr
		case ^ast.Slice_Expr:
			at = e.expr
		case ^ast.Unary_Expr:
			at = e.expr
		case ^ast.Type_Cast:
			at = e.expr
		case ^ast.Selector_Expr:
			if is_pointer(type_of(f.c, e.expr)) {
				if place, ok := place_of(f.c, at); ok {
					leak_settled(f, place)
				}
				return
			}
			at = e.expr
		case:
			if place, ok := place_of(f.c, at); ok {
				leak_settled(f, place)
			}
			return
		}
	}
}

@(private = "file")
leak_write :: proc(f: ^Flow, s: ^Leak_Survey, e: Event) {
	if e.ranged {
		return
	}
	carried: [dynamic]Place
	leak_carried(f.c, e.rhs, &carried)
	// `x = x[1:]` keeps the memory in x.
	if e.has_place && slice.contains(carried[:], e.place) {
		if e.had_old {
			f.state.facts[e.place] = e.old_fact
		}
		return
	}
	for place in carried {
		leak_settled(f, place)
		s.exposed[place.entity] = true
	}
	if index, ok := e.node.derived.(^ast.Index_Expr); ok {
		leak_hand_on(f, index.index) // `m[key] = v` keeps the key
	}
	if !e.has_place {
		return
	}
	if e.place.path != "" {
		leak_field_written(f, s, e)
		return
	}
	if e.had_old {
		leak_overwritten(f, s, e)
	}
	leak_allocated(f, s, e)
}

@(private = "file")
leak_overwritten :: proc(f: ^Flow, s: ^Leak_Survey, e: Event) {
	if e.old_fact.kind != LEAK_OWNED || s.run != nil {
		return
	}
	old := s.allocations[e.old_fact.at]
	// A declaration run again by a loop: the exit reports it.
	if old.pos.line == e.node.pos.line {
		return
	}
	// Two branches that each allocate look like this on the second pass of a loop.
	if e.old_fact.maybe && leak_conditional(s, e.node.pos.offset) && leak_conditional(s, e.old_fact.at) {
		return
	}
	report(
		f.c,
		e.node.pos,
		"`%s` is set here while it may still own the memory allocated on line %d, which is then lost; `%s` first",
		old.name,
		old.pos.line,
		old.release,
	)
}

@(private = "file")
leak_allocated :: proc(f: ^Flow, s: ^Leak_Survey, e: Event) {
	if e.result != 0 || e.rhs == nil || entity(f.c, e.place.entity).pkg != "" {
		return
	}
	if e.place.entity in s.results && (s.run == nil || e.place != s.run.result) {
		return
	}
	call, release, ok := leak_made(f.c, s, e.rhs)
	if !ok {
		return
	}
	name := text_of(f.c, e.node)
	error := s.errors[call.pos.offset]
	if leak_guarded(s, name, error, call.pos.offset) {
		return
	}
	statement := strings.concatenate({release, name, ")"})
	s.allocations[call.pos.offset] = {name, call.pos, statement, error}
	f.state.facts[e.place] = {
		kind = LEAK_OWNED,
		at   = call.pos.offset,
	}
}

// The parameter `allocator := context.allocator`. Callers that leave it alone lose whatever the procedure loses.
leak_default_param :: proc(c: ^Check, lit: ^ast.Proc_Lit) -> string {
	if lit.type.params == nil {
		return ""
	}
	for field in lit.type.params.list {
		if field.default_value != nil &&
		   len(field.names) == 1 &&
		   text_of(c, field.default_value) == "context.allocator" {
			return text_of(c, field.names[0])
		}
	}
	return ""
}

// `context.allocator = allocator`, with the parameter `callers`: still the default one for callers that leave it alone.
@(private = "file")
leak_sets_default :: proc(c: ^Check, n: ^ast.Assign_Stmt, callers: string) -> bool {
	return callers != "" && len(n.lhs) == 1 && len(n.rhs) == 1 && text_of(c, n.rhs[0]) == callers
}

// The call in `value` that gives memory from the default allocator to whoever takes its first result, and how that is
// freed.
leak_made :: proc(
	c: ^Check,
	s: ^Leak_Survey,
	value: ^ast.Expr,
) -> (
	call: ^ast.Call_Expr,
	release: string,
	ok: bool,
) {
	at := ast.unparen_expr(value)
	if at == nil {
		return
	}
	if wrapped, is_wrapped := at.derived.(^ast.Or_Return_Expr); is_wrapped {
		at = ast.unparen_expr(wrapped.expr)
	}
	call = at.derived.(^ast.Call_Expr) or_return
	if s.context_at < call.pos.offset {
		return
	}
	release, ok = leak_allocator_call(c, call)
	callers := s.run != nil ? s.run.allocator : s.callers
	if !ok {
		callee := callee_of(c, call) or_return
		summary := is_method_call(call) ? nil : leak_summary(c, callee.entity)
		if summary == nil || summary.makes == "" || leak_is_lent(c, call, summary.lent) {
			return
		}
		release = summary.makes
	}
	return call, release, !leak_elsewhere(c, call, callers)
}

// Whether the call returns memory the caller owns, and how that memory is freed: the text before the name.
leak_allocator_call :: proc(c: ^Check, call: ^ast.Call_Expr) -> (release: string, ok: bool) {
	callee := callee_of(c, call) or_return
	name := callee.called
	switch callee.pkg {
	case "runtime", "builtin":
		switch name {
		case "new", "new_clone":
			return "free(", true
		case "make":
			// An empty slice allocates nothing.
			empty := len(call.args) == 2 && text_of(c, call.args[1]) == "0" && strings.has_prefix(text_of(c, call.args[0]), "[]")
			return "delete(", !empty
		}
	case "strings":
		switch name {
		case "builder_make", "builder_make_none", "builder_make_len", "builder_make_len_cap":
			return "strings.builder_destroy(&", true
		case "clone", "clone_to_cstring", "clone_from_bytes", "clone_from_cstring", "clone_from", "concatenate",
		     "join", "repeat", "to_upper", "to_lower", "split", "split_n", "split_lines", "fields":
			return "delete(", true
		}
	case "slice":
		return "delete(", name == "clone" || name == "clone_to_dynamic" || name == "concatenate"
	case "bytes":
		return "delete(", name == "clone"
	case "fmt":
		return "delete(", strings.has_prefix(name, "aprint") || strings.has_prefix(name, "caprint")
	case "os":
		return "delete(", name == "read_entire_file" || name == "read_entire_file_from_path"
	}
	return
}

// An allocator other than `context.allocator` is named: the memory belongs to whoever owns that. `callers` is a
// parameter that leaves the choice to the caller, and is judged at the call.
leak_elsewhere :: proc(c: ^Check, call: ^ast.Call_Expr, callers: string) -> bool {
	for arg in call.args {
		value := arg
		named := false
		if field, ok := arg.derived.(^ast.Field_Value); ok {
			value = field.value
			named = text_of(c, field.field) == "allocator"
		}
		text := text_of(c, value)
		if text == "context.allocator" || (callers != "" && text == callers) {
			continue
		}
		if named || strings.contains(text, "allocator") || strings.has_suffix(type_of(c, value), "Allocator") {
			return true
		}
	}
	return false
}

@(private = "file")
leak_exit :: proc(f: ^Flow, s: ^Leak_Survey, at: int) {
	for _, fact in f.state.facts {
		if fact.kind != LEAK_OWNED {
			continue
		}
		if fact.at not_in s.losses && !leak_checked(s, s.allocations[fact.at], at) {
			s.losses[fact.at] = {at, fact.maybe}
		}
	}
}

// After the run, when it is known what the other paths do: a `defer` that always frees would break those that keep
// or free the memory themselves.
@(private = "file")
leak_report :: proc(s: ^Leak_Survey) {
	for offset, loss in s.losses {
		allocation := s.allocations[offset]
		first := "`%s` is allocated here but %s freed or handed on when the procedure leaves on line %d; "
		state := loss.maybe ? "on some path is not" : "is not"
		exit := line_of(s.c, loss.exit)
		if s.settled[offset] {
			report(
				s.c,
				allocation.pos,
				strings.concatenate({first, "`%s` on that path"}),
				allocation.name,
				state,
				exit,
				allocation.release,
			)
			continue
		}
		report(
			s.c,
			allocation.pos,
			strings.concatenate({first, "add `defer %s` after line %d"}),
			allocation.name,
			state,
			exit,
			allocation.release,
			allocation.pos.line,
		)
	}
}

// An exit taken because the allocation failed.
@(private = "file")
leak_checked :: proc(s: ^Leak_Survey, allocation: Leak_Allocation, at: int) -> bool {
	for r in s.regions {
		if !leak_inside(r, at) || leak_inside(r, allocation.pos.offset) {
			continue
		}
		if slice.contains(r.nils, allocation.name) {
			return true
		}
		if leak_tells(s, allocation, r.start) && slice.contains(r.names, allocation.error) {
			return true
		}
	}
	return false
}
