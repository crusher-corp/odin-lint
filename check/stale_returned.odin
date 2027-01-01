/*
Part of `stale`: a procedure that returns a pointer into a list it was given, `find(&world, id) -> ^Enemy`. What the
caller gets points into the caller's own list, so a later change of that list ends it.
*/
package odin_lint

import "core:odin/ast"

// One result of a procedure that points into a list the caller knows.
Returned :: struct {
	result: int,
	param:  int, // -1: the list is a global variable
	list:   Place, // as the procedure itself names it
	last:   bool,
}

// What one procedure leaves with its caller.
Lent :: struct {
	list:          [dynamic]Returned,
	kept:          [dynamic]Kept,
	left:          [dynamic]Left,
	exits:         int,
	returns_temp:  bool, // the first result is temporary memory,
	returns_other: bool, // or something else
	running:       bool,
}

@(private = "file")
the_lent: map[i32]^Lent

// Keeps what the return statement gives, if this run is there to find that out.
note_returned :: proc(f: ^Flow, results: []^ast.Expr) {
	lent := (^Stale_Run)(f.user).lent
	if lent == nil {
		return
	}
	returned := &lent.list
	for result, i in results {
		fact := borrow_of(f, result) or_continue
		for param, at in param_places(f.c, f.lit) {
			if param.entity == fact.other.entity {
				append(
					returned,
					Returned{i, at, fact.other, fact.kind == int(Stale_Kind.Borrow_Last)},
				)
			}
		}
		if e, known := entity(f.c, fact.other.entity); known && e.pkg != "" {
			append(returned, Returned{i, -1, fact.other, fact.kind == int(Stale_Kind.Borrow_Last)})
		}
	}
}

// The list that result number `result` of a call points into.
returned_borrow :: proc(f: ^Flow, call: ^ast.Call_Expr, result: int) -> (fact: Fact, ok: bool) {
	callee, lent := lent_at(f, call) or_return
	for one in lent.list {
		if one.result != result {
			continue
		}
		place := place_at_call(
			f.c,
			call,
			{param = one.param, place = one.list},
			callee.entity,
		) or_continue
		kind := one.last ? Stale_Kind.Borrow_Last : Stale_Kind.Borrow
		return {kind = int(kind), at = call.pos.offset, other = container_of(place)}, true
	}
	return
}

// What the procedure called here leaves with its caller, if it is part of the program.
lent_at :: proc(f: ^Flow, call: ^ast.Call_Expr) -> (callee: Callee, lent: ^Lent, ok: bool) {
	callee = callee_of(f.c, call) or_return
	if callee.pkg == "runtime" || is_method_call(call) {
		return
	}
	lent, ok = lent_by(f.c, callee.entity)
	return
}

@(private = "file")
lent_by :: proc(c: ^Check, index: i32) -> (lent: ^Lent, ok: bool) {
	if known, has := the_lent[index]; has {
		return known, !known.running
	}
	home := home_of(c, index) or_return
	lent = new(Lent)
	lent.running = true
	the_lent[index] = lent
	run := Stale_Run {
		lent = lent,
	}
	run_stale(home.c, home.lit, nil, &run) // `home.c` is a second copy of the file, so nothing is reported twice
	lent.running = false
	return lent, true
}
