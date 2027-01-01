/*
stale: a pointer or slice used after its memory moved or was reused.

- `p := &list[i]`, `s := list[:]` or `for &x in list` over a `[dynamic]` array, then a built-in that can move or
  shift it. `pop` counts only for a pointer to the last element. After a `reserve` or a `make` with a capacity,
  `append` and `assign_at` are trusted.
- `p := &m[key]`, then an insert under another key, or `delete_key`, `clear` or `delete` on the same map.
- Memory of an arena or of `context.temp_allocator` used, returned or left in something that lives longer, after it was
  released all at once. See stale_region.odin.

- A loop that changes the list it walks. See stale_loop.odin.
- A list and a pointer into it given to one call. See stale_handed.odin.

- A change made by a called procedure, and a pointer into a list that one returns, if it is of the same package. See
  call_effects.odin and stale_returned.odin.

- A pointer or arena memory kept in an element of a list or map. See stale_points.odin and stale_inside.odin.
- Arena memory that a procedure leaves with its caller. See stale_kept.odin, stale_result.odin and stale_default.odin.
- The address of a local variable that outlives its procedure. See stale_local.odin and stale_thread.odin.
- One buffer written on every turn of a loop, with views of it kept. See stale_one_buffer.odin.

Not seen: most containers under a second name, and what a procedure of another package does to its arguments.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

// Where two paths disagree the higher kind wins.
Stale_Kind :: enum int {
	Walked, // the loop over `other` at `at` is running. This kind and the next three are kept under the loop's own place
	Grown, // `other` got longer at `at`, in this turn of the loop
	Shrunk, // `other` lost an element at `at`, in this turn of the loop
	Unsure, // `other` changed in a way that leaves open when the loop ends
	Reserved, // the container has spare capacity. Kept under the container's place with "#" added
	Allocator, // an allocator of the region `other`
	Mark, // what `arena_temp_begin` gave for the region `other`, at `at`
	Element, // a `for &x` variable over `other`: an element, so copying `x` copies no reference
	Borrow, // points into `other`. `at` is the `other[...]` expression or the loop's container
	Borrow_Last, // the same, at the last element
	Held, // memory of the region `other`, allocated at `at`
	Moved, // `other` changed at `at`
	Default, // memory from `context.allocator`, allocated at `at`. Kept under the place with "#default"
	Released, // memory of the region `other`, released at `at`
	Frame, // shows the local variable `other` since `at`. Kept under the place with "#frame" added
}

// `from` of a Moved fact that was an Element: writing to the variable writes to the old memory.
@(private = "file")
WAS_ELEMENT :: -1

// What the runs over the procedures of a file leave behind.
Stale_Run :: struct {
	noted: [dynamic]Handed,
	lent:  ^Lent, // only while finding out what one procedure leaves with its caller
}

rule_stale :: proc(c: ^Check) {
	run: Stale_Run
	for p in c.procs {
		if !is_inactive(c, p.lit) {
			run_stale(c, p.lit, nil, &run)
			one_buffer(c, p.lit)
		}
	}
	report_handed(c, &run)
	stale_thread(c)
}

// Runs one procedure that starts with the facts `start`.
run_stale :: proc(c: ^Check, lit: ^ast.Proc_Lit, start: map[Place]Fact, run: ^Stale_Run) {
	f := Flow {
		c         = c,
		on_event  = stale_event,
		lit       = lit,
		own_calls = true,
		user      = run,
	}
	for place, fact in start {
		f.state.facts[place] = fact
	}
	exec(&f, lit.body)
	emit(&f, {kind = .Exit, at = lit.body.end.offset - 1})
}

@(private = "file")
stale_event :: proc(f: ^Flow, e: Event) {
	#partial switch e.kind {
	case .Read:
		stale_read(f, e)
	case .Address:
		stale_address(f, e)
	case .Write:
		stale_write(f, e)
	case .Call:
		stale_call(f, e.call)
		if !is_memory_call(f.c, e.call) {
			note_handed(f, e.call)
			stale_by_call(f, e.call)
			loop_list_passed(f, e.call)
			through := frames_through(f, e.call)
			forget_reachable(f, e.call)
			kept_by_call(f, e.call)
			frames_by_call(f, e.call, through)
		}
	case .Return:
		note_returned(f, e.results)
		note_temp_result(f, e.results)
		region_return(f, e.results)
		temp_result(f, e)
		default_result(f, e)
	case .Exit:
		region_exit(f)
		note_kept(f)
		frames_at_exit(f)
	case .Loop:
		loop_starts(f, e.loop)
	case .Again:
		loop_goes_on(f, e.loop)
	}
}

// --- uses ---

@(private = "file")
stale_read :: proc(f: ^Flow, e: Event) {
	if e.use == .Index {
		inside_read(f, e)
		points_read(f, e)
	}
	fact, ok := f.state.facts[e.place]
	if !ok || e.use == .Release {
		return
	}
	if e.use == .Compare && is_reference(type_of(f.c, e.node)) {
		return
	}
	stale_report(f, e.node, fact)
}

// `&x` of a `for &x` variable whose element moved.
@(private = "file")
stale_address :: proc(f: ^Flow, e: Event) {
	unary, is_unary := ast.unparen_expr(e.node).derived.(^ast.Unary_Expr)
	if !is_unary || !e.has_place {
		return
	}
	fact, ok := f.state.facts[e.place]
	if ok && fact.kind == int(Stale_Kind.Moved) && !is_reference(type_of(f.c, unary.expr)) {
		stale_report(f, unary.expr, fact)
	}
}

@(private = "file")
stale_report :: proc(f: ^Flow, expr: ^ast.Expr, fact: Fact) {
	line := line_of(f.c, fact.at)
	may := fact.maybe ? "may have " : ""
	#partial switch Stale_Kind(fact.kind) {
	case .Moved:
		report(
			f.c,
			expr.pos,
			"`%s` points into `%s`, which `%s` on line %d %schanged: take it again after that line",
			text_of(f.c, expr),
			place_name(f.c, fact.other),
			cause_text(f.c, fact.at),
			line,
			may,
		)
	case .Released:
		report(
			f.c,
			expr.pos,
			"`%s` is %s that `%s` on line %d %sreleased: copy it with another allocator first",
			text_of(f.c, expr),
			region_name(f.c, fact.other),
			cause_text(f.c, fact.at),
			line,
			may,
		)
	}
}

place_name :: proc(c: ^Check, place: Place) -> string {
	return strings.concatenate({entity(c, place.entity).name, strings.trim_suffix(place.path, "#")})
}

// The source from `at` to the end of its line, without a trailing comment or brace.
cause_text :: proc(c: ^Check, at: int) -> string {
	rest := c.file.src[at:]
	if end := strings.index_byte(rest, '\n'); end >= 0 {
		rest = rest[:end]
	}
	if end := strings.index(rest, "//"); end >= 0 {
		rest = rest[:end]
	}
	return strings.trim_right(rest, " \t\r}")
}

// --- assignments ---

@(private = "file")
stale_write :: proc(f: ^Flow, e: Event) {
	inside_written(f, e)
	points_written(f, e)
	frame_written(f, e)
	if !e.has_place {
		map_insert_at(f, e.node)
		if index, is_index := ast.unparen_expr(e.node).derived.(^ast.Index_Expr); is_index && !e.several {
			if place, ok := place_of(f.c, index.expr); ok {
				keep_inside(f, container_of(place), e.rhs, e.node.pos.offset)
			}
		}
		return
	}
	if e.had_old && e.old_fact.kind == int(Stale_Kind.Moved) && e.old_fact.from == WAS_ELEMENT {
		stale_report(f, e.node, e.old_fact)
	}
	drop_borrows_of(f, container_of(e.place))
	if e.ranged {
		if e.by_ref {
			bind_reference(f, e)
		} else {
			inside_walked(f, e)
			pieces_walked(f, e)
		}
		points_walked(f, e)
		return
	}
	if e.rhs == nil {
		return
	}
	points_in_literal(f, e)
	if e.result == 0 {
		default_written(f, e.place, e.rhs)
	}
	if has_capacity(f.c, e.rhs) && e.result == 0 {
		set_reserved(f, e.place, e.rhs.pos.offset)
	}
	if fact, ok := value_fact(f, e); ok {
		fact.from = e.node.pos.offset
		f.state.facts[e.place] = fact
	} else if e.result == 0 {
		region_write(f, e)
		pieces_written(f, e)
		if text, in_list := text_borrow(f, e.rhs); in_list && e.place not_in f.state.facts {
			text.from = e.node.pos.offset
			f.state.facts[e.place] = text
		}
	}
}

// The fact a target gets from what is assigned to it.
@(private = "file")
value_fact :: proc(f: ^Flow, e: Event) -> (fact: Fact, ok: bool) {
	rhs := unwrap(e.rhs)
	type := type_of(f.c, e.node)
	if call, is_call := rhs.derived.(^ast.Call_Expr); is_call {
		if fact, ok = entry_borrow(f, call, e.result); ok {
			return
		}
		if fact, ok = returned_borrow(f, call, e.result); ok {
			return
		}
	}
	if e.result != 0 {
		return
	}
	if e.has_fact && e.rhs_fact.kind >= int(Stale_Kind.Borrow) && e.rhs_fact.kind <= int(Stale_Kind.Held) {
		// copying a `for &x` variable copies the element, not the reference
		return e.rhs_fact, owns_memory(type)
	}
	#partial switch v in rhs.derived {
	case ^ast.Unary_Expr:
		if v.op.kind == .And {
			return reach(f, v.expr)
		}
	case ^ast.Slice_Expr:
		return reach(f, rhs)
	}
	return
}

// `map_insert` and `map_entry` give pointers into the map.
@(private = "file")
entry_borrow :: proc(f: ^Flow, call: ^ast.Call_Expr, result: int) -> (fact: Fact, ok: bool) {
	callee := callee_of(f.c, call) or_return
	if callee.pkg != "runtime" || len(call.args) == 0 {
		return
	}
	switch callee.called {
	case "map_insert":
		if result != 0 {
			return
		}
	case "map_entry":
		if result > 1 {
			return
		}
	case:
		return
	}
	place := argument_place(f.c, call.args[0]) or_return
	return {kind = int(Stale_Kind.Borrow), at = call.pos.offset, other = place}, true
}

@(private = "file")
bind_reference :: proc(f: ^Flow, e: Event) {
	over := ast.unparen_expr(e.rhs)
	type := strings.trim_prefix(type_of(f.c, over), "^")
	array := strings.has_prefix(type, "[dynamic]")
	if array || strings.has_prefix(type, "map[") {
		place, ok := place_of(f.c, over)
		if ok && e.result == (array ? 0 : 1) {
			f.state.facts[e.place] = {
				kind  = int(Stale_Kind.Element),
				at    = over.pos.offset,
				other = container_of(place),
			}
		}
		return
	}
	if fact, ok := reach(f, over); ok && e.result == 0 {
		f.state.facts[e.place] = fact
	}
}

// What the memory of an addressable expression or a slice belongs to.
reach :: proc(f: ^Flow, expr: ^ast.Expr) -> (fact: Fact, ok: bool) {
	#partial switch e in expr.derived {
	case ^ast.Paren_Expr:
		return reach(f, e.expr)
	case ^ast.Ident:
		if place, found := place_of(f.c, expr); found {
			if own, has := f.state.facts[place]; has && own.kind == int(Stale_Kind.Element) {
				own.kind = int(Stale_Kind.Borrow)
				return own, true
			}
		}
		if !is_reference(type_of(f.c, expr)) {
			return held(f, expr)
		}
	case ^ast.Deref_Expr:
		return held(f, e.expr)
	case ^ast.Selector_Expr:
		if is_pointer(type_of(f.c, e.expr)) {
			return held(f, e.expr)
		}
		return reach(f, e.expr)
	case ^ast.Index_Expr:
		return reach_inside(f, expr, e.expr, e.index)
	case ^ast.Slice_Expr:
		return reach_inside(f, expr, e.expr, nil)
	}
	return
}

// `base[...]`: a growing container starts a borrow, a fixed array is part of its owner, a slice carries its own.
@(private = "file")
reach_inside :: proc(f: ^Flow, whole, base, index: ^ast.Expr) -> (fact: Fact, ok: bool) {
	type := strings.trim_prefix(type_of(f.c, base), "^")
	if strings.has_prefix(type, "[dynamic]") || strings.has_prefix(type, "map[") {
		place := place_of(f.c, base) or_return
		kind := index != nil && is_last(f.c, base, index) ? Stale_Kind.Borrow_Last : Stale_Kind.Borrow
		return {kind = int(kind), at = whole.pos.offset, other = container_of(place)}, true
	}
	if strings.has_prefix(type, "[]") || is_pointer(type) || type == "string" {
		return held(f, base)
	}
	if strings.has_prefix(type, "[") && !strings.has_prefix(type, "[dynamic") {
		return reach(f, base)
	}
	return
}

held :: proc(f: ^Flow, expr: ^ast.Expr) -> (fact: Fact, ok: bool) {
	place := place_of(f.c, expr) or_return
	fact = f.state.facts[place] or_return
	return fact, fact.kind >= int(Stale_Kind.Borrow) && fact.kind <= int(Stale_Kind.Held)
}

@(private = "file")
is_last :: proc(c: ^Check, base, index: ^ast.Expr) -> bool {
	written, _ := strings.remove_all(text_of(c, index), " ")
	return written == strings.concatenate({"len(", text_of(c, base), ")-1"})
}

// A variable that holds a list by pointer and the list itself are one container.
container_of :: proc(place: Place) -> Place {
	return {place.entity, strings.trim_suffix(place.path, "^")}
}

// The container got a new value, so what pointed into the old one no longer follows it.
@(private = "file")
drop_borrows_of :: proc(f: ^Flow, written: Place) {
	gone: [dynamic]Place
	for key, fact in f.state.facts {
		if (is_borrow(fact) || is_region(fact)) && is_within(fact.other, written) {
			append(&gone, key)
		}
	}
	for key in gone {
		delete_key(&f.state.facts, key)
	}
}

is_borrow :: proc(fact: Fact) -> bool {
	return fact.kind >= int(Stale_Kind.Element) && fact.kind <= int(Stale_Kind.Borrow_Last)
}

// `m[key] = value`. Writing the key that was borrowed moves nothing.
@(private = "file")
map_insert_at :: proc(f: ^Flow, target: ^ast.Expr) {
	index, is_index := ast.unparen_expr(target).derived.(^ast.Index_Expr)
	if !is_index || !strings.has_prefix(strings.trim_prefix(type_of(f.c, index.expr), "^"), "map[") {
		return
	}
	place, ok := place_of(f.c, index.expr)
	if !ok {
		return
	}
	written := text_of(f.c, index)
	container := container_of(place)
	for _, &fact in f.state.facts {
		if !is_borrow(fact) || fact.other != container {
			continue
		}
		if !strings.has_prefix(f.c.file.src[fact.at:], written) {
			fact = {kind = int(Stale_Kind.Moved), at = target.pos.offset, other = container}
		}
	}
}

// --- calls ---

@(private = "file")
stale_call :: proc(f: ^Flow, call: ^ast.Call_Expr) {
	callee, ok := callee_of(f.c, call)
	if !ok || release_call(f, callee, call) || len(call.args) == 0 {
		return
	}
	if callee.pkg != "runtime" {
		builder_call(f, callee, call)
		return
	}
	released_builtin(f, call)
	wrong_allocator(f, callee, call)
	place, found := argument_place(f.c, call.args[0])
	if !found {
		return
	}
	loop_list_changed(f, call, callee.called, place)
	frame_builtin(f, call, callee.called, place)
	switch callee.called {
	case "append", "append_elems", "append_string", "assign_at", "inject_at":
		for arg in call.args[1:] {
			note_other(f, place, arg, arg.pos.offset)
			keep_inside(f, place, arg, arg.pos.offset)
			points_appended(f, place, arg)
		}
	case "clear", "delete":
		forget_inside(f, place)
		points_forgotten(f, place)
	}
	switch callee.called {
	case "append", "append_elems", "append_nothing", "append_string", "non_zero_append", "assign_at", "map_insert", "map_entry", "map_upsert":
		if reserved_key(place) not_in f.state.facts {
			move(f, call, place, false)
		}
	case "inject_at", "resize", "non_zero_resize", "ordered_remove", "unordered_remove", "remove_range", "pop_front", "pop_front_safe", "clear", "delete_key":
		move(f, call, place, false)
	case "pop", "pop_safe":
		move(f, call, place, true)
	case "shrink", "delete":
		move(f, call, place, false)
		delete_key(&f.state.facts, reserved_key(place))
	case "reserve", "non_zero_reserve":
		move(f, call, place, false)
		set_reserved(f, place, call.pos.offset)
	}
}

// What the called procedure moves or releases.
@(private = "file")
stale_by_call :: proc(f: ^Flow, call: ^ast.Call_Expr) {
	effects, callee, known := call_effects(f.c, call)
	if !known {
		return
	}
	for effect in effects {
		#partial switch effect.kind {
		case .Grows, .Shifts, .Pops:
			place := place_at_call(f.c, call, effect, callee.entity) or_continue
			list := container_of(place)
			if effect.kind != .Grows || reserved_key(list) not_in f.state.facts {
				move(f, call, list, effect.kind == .Pops)
			}
		case .Resets_Temp:
			if effect.certain {
				release_region(f, TEMP_REGION, call.pos.offset, 0)
			}
		}
	}
}

// `append(&list, x)` where `list` itself was in released temporary memory.
@(private = "file")
released_builtin :: proc(f: ^Flow, call: ^ast.Call_Expr) {
	unary, is_unary := call.args[0].derived.(^ast.Unary_Expr)
	if !is_unary || unary.op.kind != .And {
		return
	}
	place, ok := place_of(f.c, unary.expr)
	if !ok {
		return
	}
	if fact, found := f.state.facts[place]; found && fact.kind == int(Stale_Kind.Released) {
		stale_report(f, unary.expr, fact)
	}
}

// The container a built-in is given, as `&list` or as a pointer to it.
argument_place :: proc(c: ^Check, arg: ^ast.Expr) -> (place: Place, ok: bool) {
	expr := ast.unparen_expr(arg)
	if unary, is_unary := expr.derived.(^ast.Unary_Expr); is_unary && unary.op.kind == .And {
		expr = unary.expr
	}
	place = place_of(c, expr) or_return
	return container_of(place), true
}

// `strings.to_string(b)`, `string(list[:])` and cuts of those: text that lies in a builder or a growing list.
text_borrow :: proc(f: ^Flow, value: ^ast.Expr) -> (fact: Fact, ok: bool) {
	view := view_of(f.c, value) or_return
	type := type_of(f.c, view.of)
	place := place_of(f.c, view.of) or_return
	if is_builder(type) || strings.has_prefix(strings.trim_prefix(type, "^"), "[dynamic]") {
		return {kind = int(Stale_Kind.Borrow), at = value.pos.offset, other = container_of(place)},
			true
	}
	return held(f, view.of)
}

// Writing to a builder can move its text, and destroying or resetting it ends the text.
@(private = "file")
builder_call :: proc(f: ^Flow, callee: Callee, call: ^ast.Call_Expr) {
	if len(call.args) == 0 || !is_builder(type_of(f.c, call.args[0])) {
		return
	}
	place, found := argument_place(f.c, call.args[0])
	if !found {
		return
	}
	writes :=
		callee.pkg == "strings" &&
		(strings.has_prefix(callee.called, "write_") || callee.called == "builder_grow")
	ends :=
		callee.pkg == "strings" &&
		(callee.called == "builder_destroy" || callee.called == "builder_reset")
	if writes || ends || (callee.pkg == "fmt" && strings.has_prefix(callee.called, "sbprint")) {
		move(f, call, place, false)
	}
}

// A `defer` changes the list after the returned value was taken from it.
@(private = "file")
move_returned :: proc(f: ^Flow, call: ^ast.Call_Expr, container: Place, last_only: bool) {
	for result in returned_values(f.returning) {
		fact, ok := text_borrow(f, result)
		if !ok {
			fact = borrow_of(f, result) or_continue
		}
		if is_borrow(fact) &&
		   fact.other == container &&
		   (!last_only || fact.kind == int(Stale_Kind.Borrow_Last)) {
			text, cause := text_of(f.c, result), cause_text(f.c, call.pos.offset)
			report(
				f.c,
				result.pos,
				"`%s` is returned here, but it points into `%s`, which the deferred `%s` ends first",
				text,
				place_name(f.c, container),
				cause,
			)
		}
	}
}

@(private = "file")
move :: proc(f: ^Flow, call: ^ast.Call_Expr, container: Place, last_only: bool) {
	move_returned(f, call, container, last_only)
	for _, &fact in f.state.facts {
		hit := fact.kind == int(Stale_Kind.Borrow_Last) || (!last_only && is_borrow(fact))
		if hit && fact.other == container {
			from := fact.kind == int(Stale_Kind.Element) ? WAS_ELEMENT : 0
			fact = {kind = int(Stale_Kind.Moved), at = call.pos.offset, other = container, from = from}
		}
	}
}

reserved_key :: proc(place: Place) -> Place {
	return {place.entity, strings.concatenate({strings.trim_suffix(place.path, "^"), "#"})}
}

@(private = "file")
set_reserved :: proc(f: ^Flow, place: Place, at: int) {
	f.state.facts[reserved_key(place)] = {kind = int(Stale_Kind.Reserved), at = at}
}

// `make([dynamic]T, length, capacity)` or `make(map[K]V, capacity)`.
@(private = "file")
has_capacity :: proc(c: ^Check, expr: ^ast.Expr) -> bool {
	call := unwrap(expr).derived.(^ast.Call_Expr) or_return
	callee := callee_of(c, call) or_return
	if callee.pkg != "runtime" || callee.called != "make" || len(call.args) == 0 {
		return false
	}
	at := strings.has_prefix(text_of(c, call.args[0]), "map[") ? 1 : 2
	if len(call.args) <= at {
		return false
	}
	capacity := call.args[at]
	return !is_allocator_value(c, capacity)
}

// A pointer or a slice: a value that refers to memory it does not hold.
is_reference :: proc(type: string) -> bool {
	return is_pointer(type) || strings.has_prefix(type, "[]")
}
