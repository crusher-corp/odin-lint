/*
Part of `stale`: something that outlives the procedure still shows one of its local variables when it ends.

	buf: [32]u8
	status = fmt.bprintf(buf[:], "level %d", n) // `status` is a global, and `buf` is gone after the return

The same for `&local`, for a slice or pointer literal, which also lies in the frame of the procedure, and for a list
that got one by `append`. A procedure that keeps its parameter in such a place, `register(&local)`, counts as if the
caller had written it there. Quiet when the place got another value first, or when a call may have given it one.

Each place that shows a local has a fact under its own name with "#frame" added.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

@(private = "file")
FRAME :: "#frame"

// Stands for the memory of a literal, which has no name.
@(private = "file")
LITERAL :: Place{-7, ""}

// A procedure that still has its parameter `from` in `place` when it ends.
Left :: struct {
	from:  int,
	param: int, // -1: `place` is in a global variable
	place: Place, // as the procedure itself names it
	exits: int, // how many ways out of the procedure leave it so
}

@(private = "file")
frame_key :: proc(place: Place) -> Place {
	return {place.entity, strings.concatenate({place.path, FRAME})}
}

// --- what a value shows ---

// The local variable, or the parameter, whose memory `value` refers to.
@(private = "file")
frame_of :: proc(f: ^Flow, value: ^ast.Expr) -> (root: Place, ok: bool) {
	expr := unwrap(value)
	if view, is_view := view_of(f.c, expr); is_view {
		expr = view.of
	}
	#partial switch e in expr.derived {
	case ^ast.Unary_Expr:
		if e.op.kind != .And {
			return
		}
		if _, is_literal := ast.unparen_expr(e.expr).derived.(^ast.Comp_Lit); is_literal {
			return LITERAL, true
		}
		return local_root(f.c, e.expr)
	case ^ast.Slice_Expr:
		return local_root(f.c, e.expr)
	case ^ast.Call_Expr:
		if len(e.args) > 0 && writes_into_first(f.c, e) {
			return frame_of(f, e.args[0])
		}
	case ^ast.Comp_Lit:
		return frame_in_literal(f, e)
	case ^ast.Ident, ^ast.Selector_Expr:
		place := place_of(f.c, expr) or_return
		if fact, has := f.state.facts[frame_key(place)]; has && !fact.maybe {
			return fact.other, true
		}
		// a named result has the kind of a parameter too, but is in no list of them
		is_param := param_at(param_places(f.c, f.lit), place) >= 0
		return place, is_param && owns_memory(type_of(f.c, expr))
	}
	return
}

@(private = "file")
frame_in_literal :: proc(f: ^Flow, literal: ^ast.Comp_Lit) -> (root: Place, ok: bool) {
	if literal.type == nil || len(literal.elems) == 0 {
		return
	}
	if array, is_array := literal.type.derived.(^ast.Array_Type); is_array && array.len == nil {
		return LITERAL, true
	}
	for elem in literal.elems {
		field, is_field := elem.derived.(^ast.Field_Value)
		if root, ok = frame_of(f, is_field ? field.value : elem); ok {
			return
		}
	}
	return
}

// Procedures that give back text in the buffer they were handed.
@(private = "file")
writes_into_first :: proc(c: ^Check, call: ^ast.Call_Expr) -> bool {
	callee := callee_of(c, call) or_return
	switch callee.pkg {
	case "fmt":
		return strings.has_prefix(callee.called, "bprint")
	case "strconv":
		return strings.has_prefix(callee.called, "write_") || callee.called == "itoa"
	}
	return false
}

// The variable of this procedure that `expr`, a variable or a part of one, lies in.
local_root :: proc(c: ^Check, expr: ^ast.Expr) -> (root: Place, ok: bool) {
	inner := ast.unparen_expr(expr)
	for {
		#partial switch e in inner.derived {
		case ^ast.Selector_Expr:
			if type := type_of(c, e.expr); type == "" || is_pointer(type) {
				return
			}
			inner = ast.unparen_expr(e.expr)
		case ^ast.Index_Expr:
			if !is_fixed_array(type_of(c, e.expr)) {
				return
			}
			inner = ast.unparen_expr(e.expr)
		case ^ast.Ident:
			if inner == ast.unparen_expr(expr) && type_of(c, inner) == "" {
				return
			}
			root = variable_at(c, e.pos.offset) or_return
			variable := entity(c, root.entity) or_return
			// the variable of a `for &x in` has a package, and is not in the frame
			in_frame := variable.kind == .Variable && variable.pkg == ""
			return root, in_frame && !shared_is_global(c, root.entity)
		case:
			return
		}
	}
}

// --- where it is kept ---

// An assignment. `list[i] = value` adds to what the list shows.
frame_written :: proc(f: ^Flow, e: Event) {
	if e.rhs == nil || e.result != 0 || e.ranged {
		return
	}
	place := e.place
	if !e.has_place {
		index, is_index := ast.unparen_expr(e.node).derived.(^ast.Index_Expr)
		if !is_index {
			return
		}
		place = container_of(place_of(f.c, index.expr) or_else Place{-1, ""})
		if place.entity < 0 {
			return
		}
	}
	keep_frame(f, place, e.rhs, e.rhs.pos.offset)
}

@(private = "file")
keep_frame :: proc(f: ^Flow, place: Place, value: ^ast.Expr, at: int) {
	key := frame_key(place)
	root, ok := frame_of(f, value)
	if !ok || root.entity == place.entity {
		delete_key(&f.state.facts, key)
		return
	}
	f.state.facts[key] = {
		kind  = int(Stale_Kind.Frame),
		at    = at,
		other = root,
	}
}

// A built-in that changes `list`: only `append` and its like add, and anything else may take out what was added.
frame_builtin :: proc(f: ^Flow, call: ^ast.Call_Expr, called: string, list: Place) {
	switch called {
	case "append", "inject_at", "assign_at", "append_elems":
		held := strings.trim_prefix(type_of(f.c, call.args[0]), "^")
		if call.args[0].derived != nil && !strings.has_prefix(held, "[dynamic]") {
			if unary, is_unary := ast.unparen_expr(call.args[0]).derived.(^ast.Unary_Expr);
			   is_unary {
				held = type_of(f.c, unary.expr)
			}
		}
		if strings.has_suffix(held, "]u8") || strings.has_suffix(held, "]byte") {
			return // text is copied into the list
		}
		for arg in call.args[1:] {
			if _, found := frame_of(f, arg); found {
				keep_frame(f, list, arg, call.pos.offset)
			}
		}
	case "reserve", "non_zero_reserve", "shrink", "len", "cap":
	case:
		delete_key(&f.state.facts, frame_key(list))
	}
}

// --- calls ---

// The facts of this kind that the call leaves as they are, to put back after the engine has dropped them.
frames_through :: proc(f: ^Flow, call: ^ast.Call_Expr) -> map[Place]Fact {
	kept: map[Place]Fact
	effects, callee, known := call_effects(f.c, call)
	if !known && !leaves_globals(f.c, call) {
		return kept
	}
	next: for key, fact in f.state.facts {
		if fact.kind != int(Stale_Kind.Frame) {
			continue
		}
		place := Place{key.entity, strings.trim_suffix(key.path, FRAME)}
		if e := entity(f.c, place.entity) or_else nil;
		   !known && (e == nil || !is_own_file(f.c, e.file)) {
			continue
		}
		for effect in known ? effects : nil {
			#partial switch effect.kind {
			case .Writes, .Shifts, .Pops:
				changed := place_at_call(f.c, call, effect, callee.entity) or_continue
				if changed.entity == place.entity {
					continue next
				}
			}
		}
		kept[key] = fact
	}
	return kept
}

// What the called procedure keeps of its arguments.
frames_by_call :: proc(f: ^Flow, call: ^ast.Call_Expr, through: map[Place]Fact) {
	for key, fact in through {
		f.state.facts[key] = fact
	}
	callee, lent, ok := lent_at(f, call)
	if !ok {
		return
	}
	for left in lent.left {
		if left.exits != lent.exits {
			continue
		}
		arg := argument_at(f.c, call, left.from, callee.entity) or_continue
		effect := Effect {
			kind  = .Writes,
			param = left.param,
			place = left.place,
		}
		place := place_at_call(f.c, call, effect, callee.entity) or_continue
		if _, shows := frame_of(f, arg); shows {
			keep_frame(f, place, arg, call.pos.offset)
		}
	}
}

// --- the end of the procedure ---

frames_at_exit :: proc(f: ^Flow) {
	if f.state.dead {
		return
	}
	params := param_places(f.c, f.lit)
	for key, fact in f.state.facts {
		if fact.kind != int(Stale_Kind.Frame) || fact.maybe {
			continue
		}
		place := Place{key.entity, strings.trim_suffix(key.path, FRAME)}
		if !outlives(f.c, place) {
			continue
		}
		if from := param_at(params, fact.other); from >= 0 {
			note_left(f, {from, param_at(params, {place.entity, ""}), place, 1})
		} else if !is_main(f) {
			report_frame(f, place, fact)
		}
	}
}

@(private = "file")
param_at :: proc(params: []Place, place: Place) -> int {
	for p, i in params {
		if p == place {
			return i
		}
	}
	return -1
}

@(private = "file")
note_left :: proc(f: ^Flow, new: Left) {
	lent := (^Stale_Run)(f.user).lent
	if lent == nil {
		return
	}
	for &old in lent.left {
		if old.from == new.from && old.place == new.place {
			old.exits += 1
			return
		}
	}
	append(&lent.left, new)
}

@(private = "file")
is_main :: proc(f: ^Flow) -> bool {
	for p in f.c.procs {
		if p.lit == f.lit {
			return p.name == "main"
		}
	}
	return false
}

@(private = "file")
report_frame :: proc(f: ^Flow, place: Place, fact: Fact) {
	what := "a literal"
	if e, known := entity(f.c, fact.other.entity); known {
		what = strings.concatenate({"the local variable `", e.name, "`"})
	}
	report(
		f.c,
		pos_at(f.c, fact.at),
		"`%s` still points to %s when this procedure ends, and that memory is gone then: allocate it",
		place_name(f.c, place),
		what,
	)
}
