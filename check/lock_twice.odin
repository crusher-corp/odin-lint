/*
Part of the rule `shared`: a mutex of `core:sync` that a procedure locks while it holds it already, itself or through
a procedure of the package it calls, which waits for ever. Also a way out of a procedure that keeps the lock another
way out gives back.

A place that is locked on some paths only is left alone, and so is a mutex reached through an index.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

Lock_Act :: enum {
	None,
	Shares, // a reader's lock
	Locks,
	Unlocks,
}

// Kinds of facts, by the place of the mutex.
@(private = "file")
Lock_Fact :: enum int {
	Given_Back = 1, // it was locked at `at` and unlocked since
	Shared,
	Held,
}

Lock_Run :: struct {
	calls:  map[int]^ast.Call_Expr, // the locks, by offset
	kept:   map[int]int, // offset of a lock to that of a way out that keeps it
	given:  map[int]bool, // locks that some way out gave back
	pairs:  [dynamic]Lock_Pair,
	copies: map[i32]int, // see `note_copy`
}

// What a call to `core:sync` does to the mutex it is given, and where that mutex is. A recursive one never waits for
// its own thread, so locking it counts as nothing.
lock_act :: proc(c: ^Check, call: ^ast.Call_Expr) -> (act: Lock_Act, place: Place) {
	callee, known := callee_of(c, call)
	if !known || callee.pkg != "sync" || len(call.args) != 1 {
		return
	}
	switch strings.trim_prefix(callee.name, "atomic_") {
	case "mutex_lock",
	     "mutex_guard",
	     "rw_mutex_lock",
	     "rw_mutex_guard",
	     "ticket_mutex_lock",
	     "ticket_mutex_guard",
	     "benaphore_lock",
	     "benaphore_guard":
		act = .Locks
	case "rw_mutex_shared_lock", "rw_mutex_shared_guard":
		act = .Shares
	case "mutex_unlock",
	     "rw_mutex_unlock",
	     "rw_mutex_shared_unlock",
	     "ticket_mutex_unlock",
	     "benaphore_unlock":
		act = .Unlocks
	case:
		return
	}
	expr := ast.unparen_expr(call.args[0])
	if unary, is_unary := expr.derived.(^ast.Unary_Expr); is_unary && unary.op.kind == .And {
		place = place_of(c, unary.expr) or_else Place{-1, ""}
	} else if pointer, ok := place_of(c, expr); ok {
		place = {pointer.entity, strings.concatenate({pointer.path, "^"})}
	} else {
		place = {-1, ""}
	}
	return act, same_way(place)
}

// `p^.lock` and `p.lock` are one place.
@(private = "file")
same_way :: proc(place: Place) -> Place {
	path, _ := strings.replace_all(place.path, "^.", ".")
	return {place.entity, path}
}

lock_twice :: proc(c: ^Check) {
	for p in c.procs {
		if is_inactive(c, p.lit) {
			continue
		}
		run := run_locks(c, p.lit)
		judge_order(c, run.pairs[:])
		for at, exit in run.kept {
			if at in run.given {
				lock_report_kept(c, run.calls[at], exit)
			}
		}
	}
}

run_locks :: proc(c: ^Check, lit: ^ast.Proc_Lit) -> ^Lock_Run {
	run := new(Lock_Run)
	f := Flow {
		c         = c,
		on_event  = lock_event,
		lit       = lit,
		own_calls = true,
		user      = run,
		learns    = true, // the copies
	}
	exec(&f, lit.body)
	emit(&f, {kind = .Exit, at = lit.body.end.offset - 1})
	return run
}

// Held now, on every path.
is_taken :: proc(fact: Fact) -> bool {
	return !fact.maybe && (fact.kind == int(Lock_Fact.Held) || fact.kind == int(Lock_Fact.Shared))
}

@(private = "file")
lock_event :: proc(f: ^Flow, e: Event) {
	#partial switch e.kind {
	case .Write:
		if e.has_place {
			lock_forget(f, e.place)
			note_copy(f, e, &(^Lock_Run)(f.user).copies)
		}
	case .Call:
		lock_call(f, e.call)
	case .Undo:
		lock_undo(f, e.call)
	case .Exit:
		lock_exit(f, e.at)
	}
}

@(private = "file")
lock_forget :: proc(f: ^Flow, written: Place) {
	gone: [dynamic]Place
	for key in f.state.facts {
		if covers(written, key) {
			append(&gone, key)
		}
	}
	for key in gone {
		delete_key(&f.state.facts, key)
	}
}

// --- calls ---

@(private = "file")
lock_call :: proc(f: ^Flow, call: ^ast.Call_Expr) {
	callee, known := callee_of(f.c, call)
	if known && callee.pkg == "runtime" {
		return
	}
	act, place := lock_act(f.c, call)
	switch act {
	case .Locks, .Shares:
		judge_copy(f, call, call.args[0], (^Lock_Run)(f.user).copies)
		lock_taken(f, call, place, act, direct = true)
		return
	case .Unlocks:
		lock_given(f, place)
		return
	case .None:
		if known && (callee.pkg == "sync" || callee.pkg == "fmt" || callee.pkg == "log") {
			return // `cond_wait` holds the lock again when it is done
		}
	}
	effects, _, understood := call_effects(f.c, call)
	if !understood {
		if known && callee.pkg != "" && callee.pkg != f.c.file.pkg_name {
			forget_but_own(f, call)
		} else {
			clear(&f.state.facts)
		}
		return
	}
	lock_through(f, call, callee, effects)
}

@(private = "file")
forget_but_own :: proc(f: ^Flow, call: ^ast.Call_Expr) {
	own: map[Place]Fact
	if leaves_globals(f.c, call) {
		for key, fact in f.state.facts {
			if e, known := entity(f.c, key.entity); known && is_own_file(f.c, e.file) {
				own[key] = fact
			}
		}
	}
	forget_reachable(f, call)
	for key, fact in own {
		f.state.facts[key] = fact
	}
}

@(private = "file")
lock_through :: proc(f: ^Flow, call: ^ast.Call_Expr, callee: Callee, effects: []Effect) {
	for effect in effects {
		#partial switch effect.kind {
		case .Locks:
			place := place_at_call(f.c, call, effect, callee.entity) or_continue
			arg := argument_at(f.c, call, effect.param, callee.entity) or_else nil
			if arg != nil && lies_within(f.c, type_of(f.c, arg), effect.place.path) {
				judge_copy(f, call, arg, (^Lock_Run)(f.user).copies)
			}
			if effect.certain {
				lock_taken(f, call, same_way(place), .Locks, direct = false)
			}
			if !effect.certain || has_effect(effects, .Unlocks, effect.place) {
				delete_key(&f.state.facts, same_way(place))
			}
		case .Unlocks:
			if !has_effect(effects, .Locks, effect.place) {
				place := place_at_call(f.c, call, effect, callee.entity) or_else Place{-1, ""}
				lock_given(f, same_way(place))
			}
		case .Writes:
			if place, ok := place_at_call(f.c, call, effect, callee.entity); ok {
				lock_forget(f, same_way(place))
			}
		}
	}
}

@(private = "file")
has_effect :: proc(effects: []Effect, kind: Effect_Kind, place: Place) -> bool {
	for effect in effects {
		if effect.kind == kind && effect.place == place {
			return true
		}
	}
	return false
}

// The lock is taken, by this call or inside the procedure it calls.
@(private = "file")
lock_taken :: proc(f: ^Flow, call: ^ast.Call_Expr, place: Place, act: Lock_Act, direct: bool) {
	if place.entity < 0 {
		return
	}
	old, has := f.state.facts[place]
	waits :=
		old.kind == int(Lock_Fact.Held) || (old.kind == int(Lock_Fact.Shared) && act == .Locks)
	if has && !old.maybe && waits {
		callee, _ := callee_of(f.c, call)
		report(
			f.c,
			call.pos,
			"%s `%s`, which line %d has locked already: it waits for itself for ever",
			direct ? "this locks" : strings.concatenate({"`", callee.called, "` locks"}),
			place_name(f.c, {place.entity, strings.trim_suffix(place.path, "^")}),
			line_of(f.c, old.at),
		)
	}
	note_order(f, call, place, &(^Lock_Run)(f.user).pairs)
	(^Lock_Run)(f.user).calls[call.pos.offset] = call
	f.state.facts[place] = {
		kind = int(act == .Locks ? Lock_Fact.Held : Lock_Fact.Shared),
		at   = call.pos.offset,
		from = direct ? 1 : 0,
	}
}

// An unlock of a place not known to be locked may mean any of those that are, by another name.
@(private = "file")
lock_given :: proc(f: ^Flow, place: Place) {
	fact, has := &f.state.facts[place]
	if !has {
		clear(&f.state.facts)
		return
	}
	fact.kind = int(Lock_Fact.Given_Back)
}

@(private = "file")
lock_undo :: proc(f: ^Flow, call: ^ast.Call_Expr) {
	if act, place := lock_act(f.c, call); act != .None {
		lock_given(f, place)
		return
	}
	effects, callee, _ := call_effects(f.c, call)
	for effect in effects {
		if effect.kind == .Locks {
			place := place_at_call(f.c, call, effect, callee.entity) or_else Place{-1, ""}
			lock_given(f, same_way(place))
		}
	}
}

// --- ways out ---

@(private = "file")
lock_exit :: proc(f: ^Flow, at: int) {
	run := (^Lock_Run)(f.user)
	for _, fact in f.state.facts {
		if fact.maybe || fact.from == 0 {
			continue
		}
		if fact.kind == int(Lock_Fact.Given_Back) {
			run.given[fact.at] = true
		} else if fact.at not_in run.kept && !hands_over(f, at) {
			run.kept[fact.at] = at
		}
	}
}

// True if the results may tell the caller that it holds the lock now: anything but `false` or an error at the end.
@(private = "file")
hands_over :: proc(f: ^Flow, at: int) -> bool {
	if f.lit.type.results == nil || !strings.has_prefix(f.c.file.src[at:], "return") {
		return false // the end of the body, or an `or_return`
	}
	if len(f.returning) == 0 {
		return true
	}
	last := f.returning[len(f.returning) - 1]
	if text_of(f.c, last) == "false" {
		return false
	}
	_, known := is_nonzero(last)
	return known || !strings.contains(type_of(f.c, last), "Err")
}

@(private = "file")
lock_report_kept :: proc(c: ^Check, lock: ^ast.Call_Expr, exit: int) {
	report(
		c,
		lock.pos,
		"line %d leaves the procedure without unlocking this, which other ways out do",
		line_of(c, exit),
	)
}
