/*
Part of `stale`: a procedure that leaves memory of a region with its caller. `rename :: proc(p: ^Player, id: int)
{p.name = fmt.tprintf("player %d", id)}` puts temporary memory in the caller's player, and `title :: proc() -> string
{return fmt.tprintf(...)}` returns some. Where the caller releases the region, both end.
*/
package odin_lint

import "core:odin/ast"

// A place of the caller that holds memory of a region after the call.
Kept :: struct {
	param:  int, // -1: `place` is in a global variable
	place:  Place, // as the procedure itself names it
	region: Place,
	exits:  int, // how many ways out of the procedure leave it so
}

note_kept :: proc(f: ^Flow) {
	lent := (^Stale_Run)(f.user).lent
	if lent == nil || f.state.dead {
		return
	}
	lent.exits += 1
	params := param_places(f.c, f.lit)
	for key, fact in f.state.facts {
		if fact.kind != int(Stale_Kind.Held) ||
		   fact.maybe ||
		   !outlives(f.c, key) ||
		   !is_callers(params, fact.other) {
			continue
		}
		param := -1
		for p, i in params {
			if p.entity == key.entity {
				param = i
			}
		}
		add_kept(lent, {param, key, fact.other, 1})
	}
}

// A region the caller knows too: temporary memory, or an allocator that is a parameter.
@(private = "file")
is_callers :: proc(params: []Place, region: Place) -> bool {
	for p in params {
		if p == region {
			return true
		}
	}
	return region == TEMP_REGION
}

@(private = "file")
add_kept :: proc(lent: ^Lent, new: Kept) {
	for &old in lent.kept {
		if old.place == new.place && old.region == new.region {
			old.exits += 1
			return
		}
	}
	append(&lent.kept, new)
}

// Whether the first result is temporary memory, in every return that gives any.
note_temp_result :: proc(f: ^Flow, results: []^ast.Expr) {
	lent := (^Stale_Run)(f.user).lent
	if lent == nil || len(results) == 0 || is_nothing(results[0]) {
		return
	}
	fact, ok := region_fact(f, results[0])
	if ok && fact.other == TEMP_REGION && !fact.maybe {
		lent.returns_temp = true
	} else {
		lent.returns_other = true
	}
}

// After a call: what it left in the caller's places.
kept_by_call :: proc(f: ^Flow, call: ^ast.Call_Expr) {
	callee, lent, ok := lent_at(f, call)
	if !ok {
		return
	}
	for kept in lent.kept {
		if kept.exits != lent.exits {
			continue
		}
		region := kept_region(f, call, kept, callee) or_continue
		place := place_at_call(
			f.c,
			call,
			{param = kept.param, place = kept.place},
			callee.entity,
		) or_continue
		f.state.facts[place] = {
			kind  = int(Stale_Kind.Held),
			at    = call.pos.offset,
			other = region,
			from  = call.pos.offset,
		}
	}
}

@(private = "file")
kept_region :: proc(
	f: ^Flow,
	call: ^ast.Call_Expr,
	kept: Kept,
	callee: Callee,
) -> (
	region: Place,
	ok: bool,
) {
	if kept.region == TEMP_REGION {
		return context_region(f, TEMP_REGION, call.pos.offset)
	}
	home := home_of(f.c, callee.entity) or_return
	for param, i in param_places(home.c, home.lit) {
		if param == kept.region {
			allocator := argument_at(f.c, call, i, callee.entity) or_return
			return region_of(f, allocator)
		}
	}
	return
}

// The region of what a procedure of the program returns.
result_region :: proc(f: ^Flow, call: ^ast.Call_Expr) -> (region: Place, ok: bool) {
	_, lent := lent_at(f, call) or_return
	if !lent.returns_temp || lent.returns_other {
		return
	}
	return context_region(f, TEMP_REGION, call.pos.offset)
}
