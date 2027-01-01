/*
The flow engine: runs one procedure's statements in the order they execute and tells a rule what happens.

A rule keeps facts about places ("p was freed on line 9"). Where paths meet, facts from both are kept, so a fact
means "on some path". Loops run twice, which carries a fact from the end of the body back to its start. Deferred
statements run where the program would run them: at the end of their block, and at each return, break, continue and
or_return that leaves it.

Not seen: anything reached through an index. A call that could have changed a place ends the facts about it, so what a
rule does not know stays silent. What a called procedure of the package does is in call_effects.odin.
*/
package odin_lint

import "core:mem"
import "core:mem/virtual"
import "core:odin/ast"
import "core:os"
import "core:strings"

// A variable, or a field reached from one by name: `p` is {p, ""}, `s.buf` is {s, ".buf"}, `p^` is {p, "^"}.
Place :: struct {
	entity: i32,
	path:   string,
}

Fact :: struct {
	kind:  int, // the rule's own meaning. Where two paths disagree the higher kind wins
	at:    int, // offset of the cause, for the message
	other: Place, // a second place this one depends on, if the rule needs it
	maybe: bool, // holds on some paths only
	from:  int, // offset of a second cause, if the rule needs it
}

State :: struct {
	facts:   map[Place]Fact,
	results: map[Place]bool, // results and tested variables known to be zero (false) or not (true), see flow_results.odin
	dead:    bool, // no path gets here
}

Use :: enum {
	Value, // its value is read
	Arg, // passed to a call
	Release, // given to the built-in `free` or `delete`
	Return, // returned
	Compare, // an operand of == or !=
	Deref, // followed as a pointer
	Index, // indexed, sliced or iterated
	Base, // a struct value one of whose fields is reached. The struct itself is not read
	Discard, // evaluated as a statement
}

Event_Kind :: enum {
	Read,
	Address, // `&place`, or `&expr` when there is no place
	Write, // assigned or declared
	Call, // after its arguments were evaluated
	Return, // after its results were evaluated, before deferred statements run
	Exit, // the procedure is left by `return` or `or_return`, after deferred statements ran
	Loop, // a `for ... in` loop is about to start
	Again, // such a loop ran its body and takes its next turn
	Branch, // a path that is taken only if the condition `node` came out as `holds`
	Undo, // the block is left in which `call` stands, whose `@(deferred_...)` partner runs now
}

Event :: struct {
	kind:      Event_Kind,
	node:      ^ast.Expr, // the expression, to report at. nil for Return
	place:     Place,
	has_place: bool, // false for a target or operand like `a[i]`
	use:       Use, // Read, Call: what happens to the value
	rhs:       ^ast.Expr, // Write: the value, nil when zeroed
	result:    int, // Write: which result of `rhs`, when one call fills several targets
	several:   bool, // Write: `rhs` fills several targets
	targets:   []^ast.Expr, // Write: all of them, then
	rhs_fact:  Fact, // Write: the fact the value's place had
	has_fact:  bool, // Write: whether it had one
	ranged:    bool, // Write: a loop variable over `rhs`
	by_ref:    bool, // Write: a loop variable declared as `&x`
	call:      ^ast.Call_Expr, // Call, Undo
	loop:      ^ast.Range_Stmt, // Loop, Again
	results:   []^ast.Expr, // Return
	at:        int, // Exit: offset of what leaves
	old_fact:  Fact, // Write: the fact the target had before
	had_old:   bool, // Write: whether it had one
	holds:     bool, // Branch: what the condition came to
	failed:    bool, // Branch: `node` is no condition but the operand of an or_return, or_break or or_continue that left
}

Flow :: struct {
	storing:   bool, // the list being read is read only to write one of its elements
	c:         ^Check,
	on_event:  proc(f: ^Flow, e: Event),
	lit:       ^ast.Proc_Lit,
	state:     State,
	defers:    [dynamic]^ast.Stmt,
	frames:    [dynamic]Frame,
	returning: []^ast.Expr, // while deferred statements run because of a return: what it returns
	own_calls: bool, // the rule decides what a call does to its facts
	user:      rawptr, // the rule's own data
	learns:    bool, // one pass of a loop can change what the next finds without a change to the state
	settled:   map[Place]bool, // while they run: named results known to be zero (false) or not (true)
	results:   map[Place]bool, // the named results and tested variables that are followed. False: a pointer to it was taken
}

Frame_Kind :: enum {
	Block,
	Switch,
	Loop,
}

// Something `break` or `continue` can leave.
Frame :: struct {
	kind:      Frame_Kind,
	label:     string,
	defers:    int, // how many were pending on entry
	breaks:    [dynamic]State,
	continues: [dynamic]State,
}

// Runs every procedure in the file through `on_event`, each starting with no facts.
run_flow :: proc(c: ^Check, on_event: proc(f: ^Flow, e: Event), own_calls := false) {
	for p in c.procs {
		if is_inactive(c, p.lit) {
			continue
		}
		f := Flow {
			c         = c,
			on_event  = on_event,
			lit       = p.lit,
			own_calls = own_calls,
		}
		exec(&f, p.lit.body)
	}
}

// --- places and facts ---

place_of :: proc(c: ^Check, expr: ^ast.Expr) -> (place: Place, ok: bool) {
	if expr == nil {
		return
	}
	#partial switch e in expr.derived {
	case ^ast.Paren_Expr:
		return place_of(c, e.expr)
	case ^ast.Ident:
		return variable_at(c, e.pos.offset)
	case ^ast.Selector_Expr:
		if is_package(c, e.expr) {
			return variable_at(c, e.field.pos.offset)
		}
		base := place_of(c, e.expr) or_return
		return {base.entity, strings.concatenate({base.path, ".", e.field.name})}, true
	case ^ast.Deref_Expr:
		base := place_of(c, e.expr) or_return
		return {base.entity, strings.concatenate({base.path, "^"})}, true
	case ^ast.Index_Expr:
		return element_place(c, e)
	}
	return
}

variable_at :: proc(c: ^Check, offset: int) -> (place: Place, ok: bool) {
	index := entity_at(c, offset)
	e := entity(c, index) or_return
	return {index, ""}, e.kind == .Variable || e.kind == .Parameter
}

is_package :: proc(c: ^Check, expr: ^ast.Expr) -> bool {
	ident := expr.derived.(^ast.Ident) or_return
	e := entity(c, entity_at(c, ident.pos.offset)) or_return
	return e.kind == .Import
}

// True for the place itself and everything reached through it. An `outer` path that ends in "." stands for the fields.
is_within :: proc(inner, outer: Place) -> bool {
	if inner.entity != outer.entity || !strings.has_prefix(inner.path, outer.path) {
		return false
	}
	rest := inner.path[len(outer.path):]
	return(
		rest == "" ||
		strings.has_suffix(outer.path, ".") ||
		strings.has_suffix(outer.path, "[") ||
		strings.index_byte(".^#[", rest[0]) >= 0 \
	)
}

// Whether `path[:length]` can be the path of a place that `path` is within, see `is_within`.
ends_step :: proc(path: string, length: int) -> bool {
	switch {
	case length == len(path):
		return true
	case length > 0 && (path[length - 1] == '.' || path[length - 1] == '['):
		return true
	}
	return strings.index_byte(".^#[", path[length]) >= 0
}

forget :: proc(state: ^State, place: Place) {
	gone: [dynamic]Place
	for key in state.facts {
		if is_within(key, place) {
			append(&gone, key)
		}
	}
	for key in gone {
		delete_key(&state.facts, key)
	}
}

// Holds the copies of states. They are most of what a run allocates and no walk needs those of another, so the walks
// that run inside one another give theirs back, see `work_out`.
the_states: virtual.Arena

// Copies in `the_states` that no path needs any more, for `clone_state` to use again. A large procedure makes tens of
// thousands of copies and needs a few dozen at a time.
spare_states: [dynamic]State

// A walk that runs inside another, or whose states nobody reads once it is over. `end_states` gives back all it copied.
State_Mark :: struct {
	memory: virtual.Arena_Temp,
	spare:  [dynamic]State,
}

begin_states :: proc() -> State_Mark {
	mark := State_Mark{virtual.arena_temp_begin(&the_states), spare_states}
	spare_states = make([dynamic]State, short_lived())
	return mark
}

end_states :: proc(mark: State_Mark) {
	delete(spare_states)
	spare_states = mark.spare
	virtual.arena_temp_end(mark.memory)
}

clone_state :: proc(s: State) -> State {
	out, reused := pop_safe(&spare_states)
	if reused {
		clear(&out.facts)
		clear(&out.results)
		// A third of the run went into growing these step by step.
		reserve(&out.facts, room_for(len(s.facts)))
		reserve(&out.results, room_for(len(s.results)))
	} else {
		memory := limited(&the_states)
		out.facts = make(map[Place]Fact, room_for(len(s.facts)), memory)
		out.results = make(map[Place]bool, room_for(len(s.results)), memory)
	}
	out.dead = s.dead
	for key, fact in s.facts {
		out.facts[key] = fact
	}
	for place, nonzero in s.results {
		out.results[place] = nonzero
	}
	return out
}

// For lists that end with the procedure that made them, and are made too often to leave in the arena. Delete them.
short_lived :: proc() -> mem.Allocator {
	return os.heap_allocator()
}

// A map grows once it is three quarters full, and what it grew out of is lost in an arena.
room_for :: proc(count: int) -> int {
	return count == 0 ? 0 : count * 4 / 3 + 1
}

// Gives back a state that nothing looks at again. Only for one that `clone_state` made.
drop_state :: proc(s: State) {
	if s.facts.allocator.data == &the_states && s.results.allocator.data == &the_states {
		append(&spare_states, s)
	}
}

// Where two paths meet. A fact held on one of them only is kept, marked `maybe`. Uses up both: the result is made of
// their maps, as every path that ends here is gone afterwards, and a copy at each branch took half of the run.
join :: proc(a, b: State) -> State {
	if a.dead {
		drop_state(a)
		return b
	}
	defer drop_state(b)
	if b.dead {
		return a
	}
	out := a
	for key, &mine in out.facts {
		fact, both := b.facts[key]
		if !both {
			mine.maybe = true
			continue
		}
		maybe := mine.maybe || fact.maybe || mine.kind != fact.kind
		mine = mine.kind >= fact.kind ? mine : fact
		mine.maybe = maybe
	}
	for key, fact in b.facts {
		if key not_in out.facts {
			out.facts[key] = fact
			(&out.facts[key]).maybe = true
		}
	}
	unsure: [dynamic]Place
	for place, nonzero in out.results {
		if other, known := b.results[place]; !known || other != nonzero {
			append(&unsure, place)
		}
	}
	for place in unsure {
		delete_key(&out.results, place)
	}
	return out
}

// Whether `join(a, b)` is the same as `a`.
adds_nothing :: proc(a, b: State) -> bool {
	if b.dead {
		return true
	}
	if a.dead || len(b.facts) > len(a.facts) || len(b.results) < len(a.results) {
		return false
	}
	for key, mine in a.facts {
		fact, both := b.facts[key]
		if both ? fact != mine : !mine.maybe {
			return false
		}
	}
	for key in b.facts {
		if key not_in a.facts {
			return false
		}
	}
	for place, nonzero in a.results {
		if other, known := b.results[place]; !known || other != nonzero {
			return false
		}
	}
	return true
}

emit :: proc(f: ^Flow, e: Event) {
	if !f.state.dead {
		f.on_event(f, e)
	}
}

// --- expressions, in evaluation order ---

eval :: proc(f: ^Flow, expr: ^ast.Expr, use := Use.Value) {
	if expr == nil || f.state.dead {
		return
	}
	#partial switch e in expr.derived {
	case ^ast.Ident:
		read(f, expr, use)
	case ^ast.Paren_Expr:
		eval(f, e.expr, use)
	case ^ast.Selector_Expr:
		eval_base(f, e.expr)
		read(f, expr, use)
	case ^ast.Deref_Expr:
		eval(f, e.expr, .Deref)
		read(f, expr, use)
	case ^ast.Index_Expr:
		eval(f, e.expr, .Index)
		eval(f, e.index)
		read(f, expr, use)
	case ^ast.Matrix_Index_Expr:
		eval(f, e.expr, .Index)
		eval(f, e.row_index)
		eval(f, e.column_index)
	case ^ast.Slice_Expr:
		eval(f, e.expr, .Index)
		eval(f, e.low)
		eval(f, e.high)
	case ^ast.Unary_Expr:
		if e.op.kind == .And {
			eval_target(f, e.expr)
			place, ok := place_of(f.c, e.expr)
			share_result(f, e.expr)
			emit(f, {kind = .Address, node = expr, place = place, has_place = ok, use = use})
		} else {
			eval(f, e.expr)
		}
	case ^ast.Binary_Expr:
		#partial switch e.op.kind {
		case .Cmp_And, .Cmp_Or:
			holds, fails := eval_cond(f, expr)
			f.state = join(holds, fails)
		case .Cmp_Eq, .Not_Eq:
			eval(f, e.left, .Compare)
			eval(f, e.right, .Compare)
		case:
			eval(f, e.left)
			eval(f, e.right)
		}
	case ^ast.Ternary_If_Expr:
		holds, fails := eval_cond(f, e.cond)
		f.state = holds
		eval(f, e.x, use)
		after_x := f.state
		f.state = fails
		eval(f, e.y, use)
		f.state = join(after_x, f.state)
	case ^ast.Ternary_When_Expr:
		eval_either(f, e.x, e.y, use)
	case ^ast.Or_Else_Expr:
		eval(f, e.x, use)
		eval_maybe(f, e.y)
	case ^ast.Or_Return_Expr:
		eval(f, e.expr, use)
		settle_failure(f)
		// That path ends here. Only what its deferred statements and the exit reported matters.
		staying := clone_state(f.state)
		emit(f, {kind = .Branch, node = e.expr, failed = true})
		run_defers(f, 0)
		emit(f, {kind = .Exit, at = e.pos.offset})
		drop_state(f.state)
		f.state = staying
		f.settled = nil
	case ^ast.Or_Branch_Expr:
		eval(f, e.expr, use)
		staying := clone_state(f.state)
		emit(f, {kind = .Branch, node = e.expr, failed = true})
		branch(f, e.token.kind == .Or_Break, label_text(e.label))
		drop_state(f.state)
		f.state = staying
	case ^ast.Type_Assertion:
		eval(f, e.expr, use)
	case ^ast.Type_Cast:
		eval(f, e.expr, use)
	case ^ast.Auto_Cast:
		eval(f, e.expr, use)
	case ^ast.Tag_Expr:
		eval(f, e.expr, use)
	case ^ast.Ellipsis:
		eval(f, e.expr, use)
	case ^ast.Field_Value:
		eval(f, e.value, use)
	case ^ast.Comp_Lit:
		for elem in e.elems {
			eval(f, elem)
		}
	case ^ast.Selector_Call_Expr:
		eval(f, e.call, use)
	case ^ast.Call_Expr:
		eval_call(f, e, use)
	}
	// Literals and types read nothing. A procedure literal is run on its own.
}

eval_call :: proc(f: ^Flow, e: ^ast.Call_Expr, use: Use) {
	callee, known := callee_of(f.c, e)
	if !known {
		eval(f, e.expr)
	} else if selector, ok := ast.unparen_expr(e.expr).derived.(^ast.Selector_Expr); ok {
		eval_base(f, selector.expr) // `s.callback(x)` and `s->method(x)` read `s`
	}
	if known && only_names(f.c, callee) {
		return
	}
	target := released(f.c, e) or_else nil
	for arg in e.args {
		eval(f, arg, arg == target ? .Release : .Arg)
	}
	emit(f, {kind = .Call, node = e, call = e, use = use})
	if !f.own_calls && (!known || callee.pkg != "runtime") {
		forget_reachable(f, e)
	}
	if known && is_undone(f.c, callee) {
		defer_undo(f, e)
	}
	if known && never_returns(f.c, callee) {
		f.state.dead = true
	}
}

// A call such as `size_of(p^)` looks at the type of its argument. Nothing is read.
only_names :: proc(c: ^Check, callee: Callee) -> bool {
	switch callee.called {
	case "size_of", "align_of", "offset_of", "offset_of_by_string", "type_of", "typeid_of":
		return(
			callee.pkg == "runtime" ||
			callee.pkg == "intrinsics" ||
			entity(c, callee.entity).kind == .Builtin \
		)
	}
	return false
}

// The exported types leave out `-> !`, so this knows the core procedures by name and reads the declarations of
// this file. One declared `-> !` in another file of the project is not seen.
never_returns :: proc(c: ^Check, callee: Callee) -> bool {
	switch callee.called {
	case "panic", "panic_contextless", "unimplemented", "unreachable", "trap":
		return callee.pkg == "runtime" || callee.pkg == "intrinsics" || entity(c, callee.entity).kind == .Builtin
	case "exit", "abort":
		return callee.pkg == "os"
	case "panicf":
		return callee.pkg == "fmt" || callee.pkg == "log"
	}
	if callee.pkg != c.file.pkg_name {
		return false
	}
	return callee.called in c.diverging
}

// What a call to the built-in `free` or `delete` releases.
released :: proc(c: ^Check, call: ^ast.Call_Expr) -> (target: ^ast.Expr, ok: bool) {
	callee := callee_of(c, call) or_return
	if len(call.args) == 0 {
		return
	}
	switch callee.pkg {
	case "runtime", "libc", "posix":
		return call.args[0], callee.called == "free" || callee.called == "delete"
	case "mem":
		frees := callee.called == "free" || callee.called == "free_with_size"
		return call.args[0], frees || strings.has_prefix(callee.called, "delete")
	}
	return
}

// Ends the facts about everything the called procedure could have written: globals, `&x`, and what pointers reach.
// Returns those places, without the globals.
forget_reachable :: proc(f: ^Flow, call: ^ast.Call_Expr) -> []Place {
	gone: [dynamic]Place
	for key in f.state.facts {
		if e, known := entity(f.c, key.entity); known && e.pkg != "" {
			append(&gone, key)
		}
	}
	for key in gone {
		delete_key(&f.state.facts, key)
	}
	reached: [dynamic]Place
	for arg in call.args {
		reach_through(f, arg, &reached)
	}
	if selector, ok := ast.unparen_expr(call.expr).derived.(^ast.Selector_Expr); ok {
		reach_through(f, selector.expr, &reached) // `s->method()` passes s
	}
	for place in reached {
		forget(&f.state, place)
	}
	return reached[:]
}

reach_through :: proc(f: ^Flow, passed: ^ast.Expr, reached: ^[dynamic]Place) {
	expr := ast.unparen_expr(passed)
	if field, ok := expr.derived.(^ast.Field_Value); ok {
		expr = field.value
	}
	if unary, ok := expr.derived.(^ast.Unary_Expr); ok && unary.op.kind == .And {
		if place, found := place_of(f.c, unary.expr); found {
			append(reached, place)
		}
		return
	}
	place, ok := place_of(f.c, expr)
	if ok && is_pointer(type_of(f.c, expr)) {
		append(reached, Place{place.entity, strings.concatenate({place.path, "."})})
		append(reached, Place{place.entity, strings.concatenate({place.path, "^"})})
	}
}

read :: proc(f: ^Flow, expr: ^ast.Expr, use: Use) {
	if place, ok := place_of(f.c, expr); ok {
		emit(f, {kind = .Read, node = expr, place = place, has_place = true, use = use})
	}
}

// The part before the dot. A pointer there is followed, a struct value is not read as a whole.
eval_base :: proc(f: ^Flow, expr: ^ast.Expr) {
	if is_package(f.c, expr) {
		return
	}
	eval(f, expr, is_pointer(type_of(f.c, expr)) ? .Deref : .Base)
}

// The left side of an assignment, or the operand of `&`: everything read to find it, but not the target itself.
eval_target :: proc(f: ^Flow, expr: ^ast.Expr) {
	if expr == nil {
		return
	}
	#partial switch e in expr.derived {
	case ^ast.Ident:
	case ^ast.Paren_Expr:
		eval_target(f, e.expr)
	case ^ast.Selector_Expr:
		f.storing = true
		eval_base(f, e.expr)
		f.storing = false
	case ^ast.Deref_Expr:
		eval(f, e.expr, .Deref)
	case ^ast.Index_Expr:
		f.storing = true
		eval(f, e.expr, .Index)
		f.storing = false
		eval(f, e.index)
	case:
		eval(f, expr)
	}
}

// Evaluates a condition and gives the state where it holds and the state where it does not. After `a || p == nil`
// does not hold, both sides were evaluated.
eval_cond :: proc(f: ^Flow, cond: ^ast.Expr) -> (holds, fails: State) {
	if cond != nil {
		#partial switch e in cond.derived {
		case ^ast.Paren_Expr:
			return eval_cond(f, e.expr)
		case ^ast.Unary_Expr:
			if e.op.kind == .Not {
				fails, holds = eval_cond(f, e.expr)
				return
			}
		case ^ast.Binary_Expr:
			if e.op.kind == .Cmp_And {
				left_holds, left_fails := eval_cond(f, e.left)
				f.state = left_holds
				holds, fails = eval_cond(f, e.right)
				return holds, join(left_fails, fails)
			}
			if e.op.kind == .Cmp_Or {
				left_holds, left_fails := eval_cond(f, e.left)
				f.state = left_fails
				holds, fails = eval_cond(f, e.right)
				return join(left_holds, holds), fails
			}
		}
	}
	eval(f, cond)
	holds, fails = f.state, clone_state(f.state)
	learn_results(f, cond, &holds, &fails)
	return
}

// Evaluates something that only some paths reach.
eval_maybe :: proc(f: ^Flow, expr: ^ast.Expr) {
	before := clone_state(f.state)
	eval(f, expr)
	f.state = join(f.state, before)
}

eval_either :: proc(f: ^Flow, x, y: ^ast.Expr, use: Use) {
	before := clone_state(f.state)
	eval(f, x, use)
	after_x := f.state
	f.state = before
	eval(f, y, use)
	f.state = join(after_x, f.state)
}

// --- leaving blocks ---

// The state after running what is deferred above `base`, on a copy. The path that stays is untouched.
leave :: proc(f: ^Flow, base: int) -> State {
	staying := clone_state(f.state)
	run_defers(f, base)
	left := f.state
	f.state = staying
	return left
}

// Runs the statements deferred above `base`, last first. They stay pending for other paths.
run_defers :: proc(f: ^Flow, base: int) {
	pending := f.defers
	defer f.defers = pending
	for i := len(pending) - 1; i >= base; i -= 1 {
		f.defers = {}
		if undo, is_undo := pending[i].derived.(^ast.Defer_Stmt); is_undo {
			call := undo.stmt.derived.(^ast.Expr_Stmt).expr.derived.(^ast.Call_Expr)
			emit(f, {kind = .Undo, node = call, call = call})
			continue
		}
		exec(f, pending[i])
	}
}

// True for a procedure declared with `@(deferred_in=partner)` and the like, such as `sync.guard`.
is_undone :: proc(c: ^Check, callee: Callee) -> bool {
	e := entity(c, callee.entity) or_return
	for attribute in e.attributes {
		if strings.has_prefix(attribute.name, "deferred") {
			return true
		}
	}
	return false
}

// A deferred statement is kept without its `defer`, so one that still has it marks the partner of a call.
@(private = "file")
defer_undo :: proc(f: ^Flow, call: ^ast.Call_Expr) {
	stmt := ast.new(ast.Expr_Stmt, call.pos, call.end)
	stmt.expr = call
	mark := ast.new(ast.Defer_Stmt, call.pos, call.end)
	mark.stmt = stmt
	append(&f.defers, mark)
}

branch :: proc(f: ^Flow, is_break: bool, label: string) {
	for i := len(f.frames) - 1; i >= 0; i -= 1 {
		kind := f.frames[i].kind
		matches := label != "" ? f.frames[i].label == label : kind == .Loop || (is_break && kind == .Switch)
		if !matches {
			continue
		}
		left := leave(f, f.frames[i].defers)
		if is_break {
			append(&f.frames[i].breaks, left)
		} else {
			append(&f.frames[i].continues, left)
		}
		return
	}
}

push_frame :: proc(f: ^Flow, kind: Frame_Kind, label: ^ast.Expr) {
	append(&f.frames, Frame{kind = kind, label = label_text(label), defers = len(f.defers)})
}

join_all :: proc(state: State, others: []State) -> State {
	out := state
	for other in others {
		out = join(out, other)
	}
	return out
}

label_text :: proc(label: ^ast.Expr) -> string {
	if label == nil {
		return ""
	}
	ident, ok := label.derived.(^ast.Ident)
	return ok ? ident.name : ""
}

// --- statements ---

exec_block :: proc(f: ^Flow, stmts: []^ast.Stmt) {
	base := len(f.defers)
	for stmt in stmts {
		exec(f, stmt)
	}
	run_defers(f, base)
	resize(&f.defers, base)
}

exec :: proc(f: ^Flow, stmt: ^ast.Stmt) {
	if stmt == f.lit.body && stmt != nil {
		start_results(f)
	}
	if stmt == nil || f.state.dead {
		return
	}
	#partial switch s in stmt.derived {
	case ^ast.Block_Stmt:
		push_frame(f, .Block, s.label)
		exec_block(f, s.stmts)
		f.state = join_all(f.state, pop(&f.frames).breaks[:])
	case ^ast.Expr_Stmt:
		eval(f, s.expr, .Discard)
	case ^ast.Tag_Stmt:
		exec(f, s.stmt)
	case ^ast.Using_Stmt:
		for expr in s.list {
			eval(f, expr, .Base)
		}
	case ^ast.Value_Decl:
		if s.is_mutable && !is_static(s) {
			assign(f, s.names, s.values)
		}
	case ^ast.Assign_Stmt:
		if s.op.kind != .Eq {
			for target in s.lhs {
				eval(f, target) // `x += 1` reads x first
			}
		}
		assign(f, s.lhs, s.rhs)
		if s.op.kind != .Eq {
			for target in s.lhs {
				forget_result(f, target)
			}
		}
	case ^ast.Defer_Stmt:
		append(&f.defers, s.stmt)
	case ^ast.Return_Stmt:
		for result in s.results {
			eval(f, result, .Return)
		}
		emit(f, {kind = .Return, results = s.results})
		f.returning = s.results
		if len(s.results) == 0 {
			settle_known(f)
		} else {
			settle_results(f, s.results)
		}
		run_defers(f, 0)
		emit(f, {kind = .Exit, at = s.pos.offset})
		f.returning = nil
		f.settled = nil
		f.state.dead = true
	case ^ast.Branch_Stmt:
		// `fallthrough` ends its clause, and exec_clauses carries the state on
		if s.tok.kind == .Break || s.tok.kind == .Continue {
			branch(f, s.tok.kind == .Break, s.label != nil ? s.label.name : "")
			f.state.dead = true
		}
	case ^ast.If_Stmt:
		exec_if(f, s)
	case ^ast.When_Stmt:
		exec_when(f, s)
	case ^ast.For_Stmt:
		exec_block_scope(f, s.init, s, proc(f: ^Flow, stmt: ^ast.Stmt) {
			s := stmt.derived.(^ast.For_Stmt)
			exec_loop(f, {label = s.label, cond = s.cond, post = s.post, body = s.body})
		})
	case ^ast.Range_Stmt:
		eval(f, s.expr, .Index)
		exec_loop(f, {label = s.label, vals = s.vals, over = s.expr, body = s.body, ranged = true, stmt = s})
	case ^ast.Unroll_Range_Stmt:
		eval(f, s.expr, .Index)
		exec_loop(f, {label = s.label, over = s.expr, body = s.body, ranged = true})
	case ^ast.Switch_Stmt:
		exec_block_scope(f, s.init, s, proc(f: ^Flow, stmt: ^ast.Stmt) {
			s := stmt.derived.(^ast.Switch_Stmt)
			eval(f, s.cond)
			exec_clauses(f, s.label, s.body)
		})
	case ^ast.Type_Switch_Stmt:
		if tag, ok := s.tag.derived.(^ast.Assign_Stmt); ok {
			assign(f, tag.lhs, tag.rhs)
		} else {
			eval(f, s.expr)
		}
		exec_clauses(f, s.label, s.body)
	}
	// Declarations of constants, types and procedures do nothing when run.
}

// Runs `init` and then `rest`, in a scope of their own.
exec_block_scope :: proc(f: ^Flow, init, stmt: ^ast.Stmt, rest: proc(f: ^Flow, stmt: ^ast.Stmt)) {
	base := len(f.defers)
	exec(f, init)
	rest(f, stmt)
	run_defers(f, base)
	resize(&f.defers, base)
}

is_static :: proc(decl: ^ast.Value_Decl) -> bool {
	for attribute in decl.attributes {
		for elem in attribute.elems {
			if ident, ok := elem.derived.(^ast.Ident); ok && ident.name == "static" {
				return true
			}
		}
	}
	return false
}

assign :: proc(f: ^Flow, targets, values: []^ast.Expr) {
	for value in values {
		eval(f, value)
	}
	for target in targets {
		eval_target(f, target)
	}
	for target in targets {
		if place, ok := place_of(f.c, target); ok {
			delete_key(&f.settled, place) // a deferred statement gave the result a new value
		}
	}
	if f.state.dead {
		return
	}
	writes := make([dynamic]Event, 0, len(targets), short_lived())
	defer delete(writes)
	for target, i in targets {
		e := Event {
			kind = .Write,
			node = target,
		}
		if len(values) == len(targets) {
			e.rhs = values[i]
		} else if len(values) == 1 {
			e.rhs = values[0]
			e.result = i
			e.several = true
			e.targets = targets
		}
		if source, ok := place_of(f.c, e.rhs); ok {
			e.rhs_fact, e.has_fact = f.state.facts[source]
		}
		e.place, e.has_place = place_of(f.c, target)
		if e.has_place {
			e.old_fact, e.had_old = f.state.facts[e.place]
		}
		append(&writes, e)
	}
	for e in writes {
		if e.has_place {
			forget(&f.state, e.place)
			note_result(f, e)
		}
	}
	for e in writes {
		emit(f, e)
	}
}

exec_if :: proc(f: ^Flow, s: ^ast.If_Stmt) {
	base := len(f.defers)
	push_frame(f, .Block, s.label)
	exec(f, s.init)
	holds, fails := eval_cond(f, s.cond)
	if truth, known := settled_truth(f, s.cond); known {
		f.state = truth ? holds : fails
		exec(f, truth ? s.body : s.else_stmt)
	} else {
		f.state = holds
		emit(f, {kind = .Branch, node = s.cond, holds = true})
		exec(f, s.body)
		after_body := f.state
		f.state = fails
		emit(f, {kind = .Branch, node = s.cond, holds = false})
		exec(f, s.else_stmt)
		f.state = join(after_body, f.state)
	}
	run_defers(f, base)
	resize(&f.defers, base)
	f.state = join_all(f.state, pop(&f.frames).breaks[:])
}

// `when` picks a branch at compile time and makes no scope: a `defer` in it belongs to the block around it.
exec_when :: proc(f: ^Flow, s: ^ast.When_Stmt) {
	run_open :: proc(f: ^Flow, stmt: ^ast.Stmt) {
		if block, ok := stmt.derived.(^ast.Block_Stmt); ok {
			for inner in block.stmts {
				exec(f, inner)
			}
		} else {
			exec(f, stmt)
		}
	}
	if !is_inactive(f.c, s.body) {
		run_open(f, s.body)
	} else if s.else_stmt != nil {
		run_open(f, s.else_stmt)
	}
}

Loop :: struct {
	label:  ^ast.Expr,
	cond:   ^ast.Expr,
	post:   ^ast.Stmt,
	body:   ^ast.Stmt,
	vals:   []^ast.Expr,
	over:   ^ast.Expr,
	ranged: bool,
	stmt:   ^ast.Range_Stmt, // nil for another kind of loop
}

LOOP_PASSES :: 2

exec_loop :: proc(f: ^Flow, loop: Loop) {
	push_frame(f, .Loop, loop.label)
	exits: [dynamic]State
	if loop.stmt != nil {
		emit(f, {kind = .Loop, loop = loop.stmt})
	}
	for _ in 0 ..< LOOP_PASSES {
		start := clone_state(f.state)
		loop_cond(f, loop, &exits)
		if loop.cond != nil {
			emit(f, {kind = .Branch, node = loop.cond, holds = true})
		}
		bind_loop_values(f, loop)
		exec(f, loop.body)
		frame := &f.frames[len(f.frames) - 1]
		f.state = join_all(f.state, frame.continues[:])
		clear(&frame.continues)
		if loop.stmt != nil {
			emit(f, {kind = .Again, loop = loop.stmt})
		}
		exec(f, loop.post)
		settled := !f.learns && adds_nothing(start, f.state)
		f.state = join(start, f.state)
		if settled {
			break // another pass would start from the same state, and loops in loops double the work at each level
		}
	}
	loop_cond(f, loop, &exits)
	f.state = join_all(State{dead = true}, exits[:])
	f.state = join_all(f.state, pop(&f.frames).breaks[:])
}

// Evaluates the condition, adds the state in which the loop ends because it no longer holds, and goes on with the
// state in which it does.
loop_cond :: proc(f: ^Flow, loop: Loop, exits: ^[dynamic]State) {
	if loop.cond == nil {
		if loop.ranged {
			append(exits, clone_state(f.state))
		}
		return
	}
	holds, fails := eval_cond(f, loop.cond)
	f.state = fails
	emit(f, {kind = .Branch, node = loop.cond, holds = false})
	append(exits, f.state)
	f.state = holds
}

bind_loop_values :: proc(f: ^Flow, loop: Loop) {
	for val, i in loop.vals {
		if val == nil {
			continue
		}
		name := val
		by_ref := false
		if unary, ok := val.derived.(^ast.Unary_Expr); ok && unary.op.kind == .And {
			name = unary.expr
			by_ref = true
		}
		place := place_of(f.c, name) or_continue
		forget(&f.state, place)
		emit(
			f,
			{
				kind = .Write,
				node = name,
				place = place,
				has_place = true,
				rhs = loop.over,
				result = i,
				ranged = true,
				by_ref = by_ref,
			},
		)
	}
}

exec_clauses :: proc(f: ^Flow, label: ^ast.Expr, body: ^ast.Stmt) {
	block, ok := body.derived.(^ast.Block_Stmt)
	if !ok {
		return
	}
	push_frame(f, .Switch, label)
	entry := clone_state(f.state)
	after := State {
		dead = true,
	}
	fell := after
	has_default := false
	for stmt in block.stmts {
		clause := stmt.derived.(^ast.Case_Clause) or_continue
		has_default ||= len(clause.list) == 0
		f.state = clone_state(entry)
		for expr in clause.list {
			eval(f, expr)
		}
		f.state = join(f.state, fell)
		exec_block(f, clause.body)
		if ends_in_fallthrough(clause.body) {
			fell = f.state
		} else {
			after = join(after, f.state)
			fell = {
				dead = true,
			}
		}
	}
	if !has_default {
		after = join(after, entry)
	}
	f.state = join_all(after, pop(&f.frames).breaks[:])
}

ends_in_fallthrough :: proc(stmts: []^ast.Stmt) -> bool {
	if len(stmts) == 0 {
		return false
	}
	last, ok := stmts[len(stmts) - 1].derived.(^ast.Branch_Stmt)
	return ok && last.tok.kind == .Fallthrough
}
