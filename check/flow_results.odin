/*
What the flow engine knows about named results, and about variables that a condition tests: that one is still zero, or
is not.

`defer if !ok {free(p)}` runs on a path only if `ok` is false there. A result starts as zero, `ok = true` and
`return p, nil` settle it, and so does `if err != nil {return}`.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

// Before the body: every result is zero. A map changes without being assigned, so it is left out.
start_results :: proc(f: ^Flow) {
	if f.lit.type.results == nil {
		return
	}
	for field in f.lit.type.results.list {
		if field.default_value != nil {
			continue
		}
		for name in field.names {
			place := place_of(f.c, name) or_continue
			if !strings.has_prefix(type_of(f.c, name), "map[") {
				f.state.results[place] = false
				f.results[place] = true
			}
		}
	}
}

// A result got a new value, or a part of one did.
note_result :: proc(f: ^Flow, e: Event) {
	whole := Place{e.place.entity, ""}
	if !f.results[whole] {
		return
	}
	delete_key(&f.state.results, whole)
	if e.place.path != "" || e.several || e.ranged || e.rhs == nil {
		return
	}
	if nonzero, known := is_nonzero(e.rhs); known {
		f.state.results[whole] = nonzero
	}
}

// `&err`: whoever holds the pointer may change it later.
share_result :: proc(f: ^Flow, expr: ^ast.Expr) {
	forget_result(f, expr)
	if root, ok := local_root(f.c, expr); ok && root not_in f.results {
		f.results[root] = false
	}
}

// It changed in a way that is not followed: `n += 1`.
forget_result :: proc(f: ^Flow, expr: ^ast.Expr) {
	if place, ok := place_of(f.c, expr); ok {
		delete_key(&f.state.results, Place{place.entity, ""})
	}
}

// What `ok`, `err != nil` and `p == nil` say about a result where they hold and where they do not.
learn_results :: proc(f: ^Flow, cond: ^ast.Expr, holds, fails: ^State) {
	if cond == nil {
		return
	}
	tested, when_holds := cond, true
	if e, ok := cond.derived.(^ast.Binary_Expr); ok {
		if e.op.kind != .Cmp_Eq && e.op.kind != .Not_Eq {
			return
		}
		tested = e.left
		other, known := is_nonzero(e.right)
		if !known {
			tested = e.right
			other, known = is_nonzero(e.left)
		}
		if !known {
			return
		}
		when_holds = other == (e.op.kind == .Cmp_Eq)
	}
	place, ok := place_of(f.c, tested)
	if !ok || place.path != "" {
		return
	}
	if place not_in f.results {
		root, is_local := local_root(f.c, tested)
		if !is_local || root != place {
			return
		}
		f.results[place] = true
	}
	if f.results[place] {
		holds.results[place] = when_holds
		fails.results[place] = !when_holds
	}
}

// A bare `return` and an `or_return` return what the results hold.
settle_known :: proc(f: ^Flow) {
	for place, nonzero in f.state.results {
		f.settled[place] = nonzero
	}
}

// `return p, nil` sets the named result `err` to nil before `defer if err != nil {...}` runs.
settle_results :: proc(f: ^Flow, results: []^ast.Expr) {
	names := result_names(f)
	if len(names) != len(results) {
		return
	}
	for name, i in names {
		place := place_of(f.c, name) or_continue
		if nonzero, known := is_nonzero(results[i]); known {
			f.settled[place] = nonzero
		} else if nonzero, known = f.state.results[place_of(f.c, results[i]) or_continue]; known {
			f.settled[place] = nonzero
		}
	}
}

// `or_return` leaves with the last result set to what failed: false, or an error that is not nil.
settle_failure :: proc(f: ^Flow) {
	settle_known(f)
	names := result_names(f)
	if len(names) == 0 {
		return
	}
	last := names[len(names) - 1]
	if place, ok := place_of(f.c, last); ok {
		f.settled[place] = type_of(f.c, last) != "bool"
	}
}

result_names :: proc(f: ^Flow) -> []^ast.Expr {
	names: [dynamic]^ast.Expr
	if f.lit.type.results != nil {
		for field in f.lit.type.results.list {
			append(&names, ..field.names)
		}
	}
	return names[:]
}

is_nonzero :: proc(expr: ^ast.Expr) -> (nonzero, known: bool) {
	#partial switch e in expr.derived {
	case ^ast.Paren_Expr:
		return is_nonzero(e.expr)
	case ^ast.Ident:
		return e.name == "true", e.name == "nil" || e.name == "false" || e.name == "true"
	case ^ast.Implicit_Selector_Expr:
		return false, e.field.name == "None"
	case ^ast.Comp_Lit:
		return false, e.type == nil && len(e.elems) == 0
	}
	return
}

// What a condition comes to, when named results settle it.
settled_truth :: proc(f: ^Flow, cond: ^ast.Expr) -> (holds, known: bool) {
	if cond == nil || len(f.settled) == 0 {
		return
	}
	#partial switch e in cond.derived {
	case ^ast.Paren_Expr:
		return settled_truth(f, e.expr)
	case ^ast.Ident:
		place := place_of(f.c, e) or_return
		return f.settled[place]
	case ^ast.Unary_Expr:
		if e.op.kind == .Not {
			holds = settled_truth(f, e.expr) or_return
			return !holds, true
		}
	case ^ast.Binary_Expr:
		#partial switch e.op.kind {
		case .Cmp_And, .Cmp_Or:
			decides := e.op.kind == .Cmp_Or // `true ||` and `false &&` settle it alone
			left, left_known := settled_truth(f, e.left)
			right, right_known := settled_truth(f, e.right)
			if (left_known && left == decides) || (right_known && right == decides) {
				return decides, true
			}
			return !decides, left_known && right_known
		case .Cmp_Eq, .Not_Eq:
			value, other := e.left, e.right
			if _, ok := is_nonzero(value); ok {
				value, other = other, value
			}
			other_nonzero := is_nonzero(other) or_return
			place := place_of(f.c, value) or_return
			nonzero := f.settled[place] or_return
			if nonzero && other_nonzero && type_of(f.c, value) != "bool" {
				return // two values that are not zero can still differ
			}
			return (nonzero == other_nonzero) == (e.op.kind == .Cmp_Eq), true
		}
	}
	return
}
