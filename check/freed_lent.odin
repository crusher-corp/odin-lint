/*
Part of `freed`: procedures that return memory of what they were given, `name_of(&player) -> string`. The caller's
result ends when that memory is freed.
*/
package odin_lint

import "core:odin/ast"

Lend :: struct {
	from: Effect, // the parameter and the place, as an effect of the call
	part: bool,
	off:  bool, // another way out returns something that is not understood
}

@(private = "file")
Lends :: struct {
	results: map[int]Lend,
	running: bool,
}

@(private = "file")
the_lends: map[i32]^Lends

// While the rule runs to find out what a procedure returns.
Freed_Run :: struct {
	lends: ^map[int]Lend,
}

// The memory a value shows: `part` when only some of it, `same` when the value is just another name of the place.
shown_by :: proc(f: ^Flow, value: ^ast.Expr) -> (place: Place, part, ok: bool) {
	view := view_of(f.c, value) or_else View{of = unwrap(value)}
	if call, is_call := view.of.derived.(^ast.Call_Expr); is_call {
		lend := lend_of(f.c, call) or_return
		callee := callee_of(f.c, call) or_return
		place = place_at_call(f.c, call, lend.from, callee.entity) or_return
		return place, view.part || lend.part, true
	}
	place = place_of(f.c, view.of) or_return
	return place, view.part, true
}

// What the first result of a call shows.
@(private = "file")
lend_of :: proc(c: ^Check, call: ^ast.Call_Expr) -> (lend: Lend, ok: bool) {
	callee := callee_of(c, call) or_return
	if callee.pkg == "runtime" || is_method_call(call) {
		return
	}
	lends, known := the_lends[callee.entity]
	if !known {
		home := home_of(c, callee.entity) or_return
		lends = new(Lends)
		lends.running = true
		the_lends[callee.entity] = lends
		run := Freed_Run{&lends.results}
		run_freed(home.c, home.lit, &run) // `home.c` is a second copy of the file, so nothing is reported twice
		lends.running = false
	}
	if lends.running {
		return
	}
	lend = lends.results[0] or_return
	return lend, !lend.off
}

note_lent :: proc(f: ^Flow, results: []^ast.Expr) {
	run := (^Freed_Run)(f.user)
	if run == nil || run.lends == nil || len(results) == 0 || is_nothing(results[0]) {
		return
	}
	lend, ok := lent_value(f, results[0])
	known, has := run.lends[0]
	lend.off =
		!ok ||
		(has &&
				(known.off ||
						known.from.param != lend.from.param ||
						known.from.place != lend.from.place))
	run.lends[0] = lend
}

@(private = "file")
lent_value :: proc(f: ^Flow, value: ^ast.Expr) -> (lend: Lend, ok: bool) {
	place, part := shown_by(f, value) or_return
	if fact, has := f.state.facts[place]; has {
		if fact.kind != int(Freed_Fact.Alias) && fact.kind != int(Freed_Fact.View) {
			return
		}
		part ||= fact.kind == int(Freed_Fact.View)
		place = fact.other
	}
	for param, i in param_places(f.c, f.lit) {
		if param.entity == place.entity {
			return {from = {kind = .Uses, param = i, place = place}, part = part}, true
		}
	}
	e := entity(f.c, place.entity) or_return
	return {from = {kind = .Uses, param = -1, place = place}, part = part}, e.pkg != ""
}

// `nil`, "" and the like: the caller gets no memory.
is_nothing :: proc(value: ^ast.Expr) -> bool {
	#partial switch e in ast.unparen_expr(value).derived {
	case ^ast.Basic_Lit:
		return true
	case ^ast.Comp_Lit:
		return len(e.elems) == 0
	}
	return is_nil_literal(value)
}
