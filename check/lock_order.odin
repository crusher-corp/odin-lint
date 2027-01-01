/*
Part of the rule `shared`, on the runs of `lock_twice.odin`.

Order: two mutexes in global variables that one procedure locks as first `a`, then `b`, and another as first `b`, then
`a`. Two threads that have one each wait for each other for ever. Seen over all files of the package and through the
procedures it calls. Quiet when both hold a third mutex meanwhile, which lets one of them in at a time.

Copies: a variable that is a copy of a parameter, a global, or something reached through a pointer or an index, and
whose own mutex is locked. Nobody else can hold that one, so it keeps nobody out.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

// `second` is locked at `at` while `first` is held.
Lock_Pair :: struct {
	first, second: Place,
	c:             ^Check,
	at:            int,
	held:          []Place, // all that is held there
}

@(private = "file")
the_pairs: struct {
	known: bool,
	list:  [dynamic]Lock_Pair,
}

// --- order ---

// What is held already when the mutex at `place` is taken.
note_order :: proc(f: ^Flow, call: ^ast.Call_Expr, place: Place, pairs: ^[dynamic]Lock_Pair) {
	if !is_global_place(f.c, place) {
		return
	}
	held: [dynamic]Place
	for key, fact in f.state.facts {
		if is_taken(fact) && key != place {
			append(&held, key)
		}
	}
	for first in held {
		if is_global_place(f.c, first) {
			append(pairs, Lock_Pair{first, place, f.c, call.pos.offset, held[:]})
		}
	}
}

@(private = "file")
is_global_place :: proc(c: ^Check, place: Place) -> bool {
	return shared_is_global(c, place.entity) && strings.index_byte(place.path, '[') < 0
}

judge_order :: proc(c: ^Check, own: []Lock_Pair) {
	if len(own) == 0 {
		return
	}
	if !the_pairs.known {
		the_pairs.known = true
		for home in all_homes(c) {
			if strings.contains(home.c.file.src, "core:sync") {
				run := run_locks(home.c, home.lit)
				append(&the_pairs.list, ..run.pairs[:])
			}
		}
	}
	for mine in own {
		for other in the_pairs.list {
			if other.first != mine.second ||
			   other.second != mine.first ||
			   share_third(mine, other) {
				continue
			}
			report(
				c,
				pos_at(c, mine.at),
				"this locks `%s` while it holds `%s`, and %s:%d locks them the other way round: two threads can wait for each other for ever",
				place_name(c, mine.second),
				place_name(c, mine.first),
				base_name(other.c.file.fullpath),
				line_of(other.c, other.at),
			)
			break
		}
	}
}

@(private = "file")
share_third :: proc(a, b: Lock_Pair) -> bool {
	for x in a.held {
		for y in b.held {
			if x == y {
				return true // neither of the pair, which are held in turn
			}
		}
	}
	return false
}

@(private = "file")
base_name :: proc(path: string) -> string {
	return path[strings.last_index_byte(path, '/') + 1:]
}

// --- copies ---

// `mine := theirs`: the variables that are such a copy, by entity, with the offset of the value.
note_copy :: proc(f: ^Flow, e: Event, copies: ^map[i32]int) {
	if e.rhs == nil || e.ranged || e.result != 0 || e.place.path != "" {
		return
	}
	delete_key(copies, e.place.entity)
	if type := type_of(f.c, e.node); type == "" || owns_memory(type) {
		return
	}
	if is_others(f.c, unwrap(e.rhs)) {
		copies[e.place.entity] = e.rhs.pos.offset
	}
}

// A value that stays where it is: a parameter, a global, or what a pointer or an index leads to.
@(private = "file")
is_others :: proc(c: ^Check, value: ^ast.Expr) -> bool {
	#partial switch v in value.derived {
	case ^ast.Deref_Expr, ^ast.Index_Expr:
		return true
	case ^ast.Selector_Expr:
		return is_pointer(type_of(c, v.expr)) || is_others(c, ast.unparen_expr(v.expr))
	case ^ast.Ident:
		place := place_of(c, value) or_return
		e := entity(c, place.entity) or_return
		return e.kind == .Parameter || shared_is_global(c, place.entity)
	}
	return false
}

// A lock that `call` takes, itself or inside the procedure that gets `arg`.
judge_copy :: proc(f: ^Flow, call: ^ast.Call_Expr, arg: ^ast.Expr, copies: map[i32]int) {
	unary, is_unary := ast.unparen_expr(arg).derived.(^ast.Unary_Expr)
	if !is_unary || unary.op.kind != .And {
		return
	}
	root, in_frame := local_root(f.c, unary.expr)
	at, is_copy := copies[root.entity]
	if !in_frame || !is_copy {
		return
	}
	report(
		f.c,
		call.pos,
		"this locks the mutex of `%s`, a copy made on line %d: nobody else holds that one, so use a pointer to the original",
		entity(f.c, root.entity).name,
		line_of(f.c, at),
	)
}

// Whether the mutex at `path` lies in the value that a parameter of this type points to, and not behind a pointer.
lies_within :: proc(c: ^Check, type, path: string) -> bool {
	rest := strings.trim_prefix(path, "^")
	if rest == "" {
		return true
	}
	if rest[0] != '.' || strings.contains_any(rest[1:], ".^[") {
		return false
	}
	for name in pointers_of_type(c, strings.trim_prefix(type, "^")) {
		if name == rest[1:] {
			return false
		}
	}
	return true
}
