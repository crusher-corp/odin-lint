/*
Part of the rule `nil`: procedures that return a pointer and whether it worked, `load(path) -> (^Config, bool)`, and
named results that a bare `return` leaves nil.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

// Whether the first result is a pointer: the only one, or with a last one that says if it worked. What fails only when
// memory runs out does not count.
gives_pointer :: proc(lit: ^ast.Proc_Lit) -> (pointer, several: bool) {
	results := lit.type.results
	if results == nil || len(results.list) == 0 || takes_type(lit) {
		return
	}
	first, last := results.list[0], results.list[len(results.list) - 1]
	if first.type != nil { 	// `-> (n := 0)` has no type
		_, pointer = first.type.derived.(^ast.Pointer_Type)
	}
	several = len(results.list) > 1 || len(last.names) > 1
	if several && last.type != nil {
		#partial switch type in last.type.derived {
		case ^ast.Pointer_Type:
			pointer = false
		case ^ast.Ident:
			pointer &&= type.name != "Allocator_Error"
		case ^ast.Selector_Expr:
			pointer &&= type.field.name != "Allocator_Error"
		}
	}
	return
}

// `c, _ := load(path)` and `c, ok := load(path)`: nil until something looks at `ok`.
nil_unchecked :: proc(f: ^Flow, e: Event) {
	if e.result != 0 || e.rhs == nil || !is_pointer(type_of(f.c, e.node)) {
		return
	}
	if (^Nil_Run)(f.user).test {
		return
	}
	call, is_call := ast.unparen_expr(e.rhs).derived.(^ast.Call_Expr)
	if !is_call {
		return
	}
	callee, known := callee_of(f.c, call)
	if !known {
		return
	}
	cause, several := nil_result(f.c, callee)
	if cause == "" || !several {
		return
	}
	fact := Fact {
		kind = int(Nil_Kind.Unchecked),
		at   = e.rhs.pos.offset,
	}
	status := ast.unparen_expr(e.targets[len(e.targets) - 1])
	name := text_of(f.c, status)
	if name == "_" {
		name = "the result that says so"
	} else {
		place, has_place := place_of(f.c, status)
		if !has_place {
			return
		}
		fact.other = place
		name = strings.concatenate({"`", name, "`"})
	}
	(^Nil_Run)(f.user).causes[fact.at] = strings.concatenate(
		{cause, ", and nothing looked at ", name},
	)
	f.state.facts[e.place] = fact
}

// Something reads `read`: whoever looks at `ok` knows about the pointer.
nil_checked :: proc(f: ^Flow, read: Place) {
	checked: [dynamic]Place
	defer delete(checked)
	for key, fact in f.state.facts {
		if fact.kind == int(Nil_Kind.Unchecked) && fact.other == read {
			append(&checked, key)
		}
	}
	for key in checked {
		delete_key(&f.state.facts, key)
	}
}

// A named result is nil until something sets it.
nil_named_results :: proc(f: ^Flow) {
	names := result_names(f)
	if len(names) == 0 {
		return
	}
	if place, ok := place_of(f.c, names[0]); ok {
		f.state.facts[place] = {
			kind = int(Nil_Kind.Unset),
			at   = names[0].pos.offset,
		}
	}
}

// `if p == nil {return}` for a parameter: that caller passed nil, and is not surprised.
nil_was_given :: proc(f: ^Flow, e: Event) {
	if (^Nil_Run)(f.user).returned == nil || e.failed || !e.holds {
		return
	}
	test, is_test := ast.unparen_expr(e.node).derived.(^ast.Binary_Expr)
	if !is_test || test.op.kind != .Cmp_Eq || !is_nil_literal(test.right) {
		return
	}
	given, has_place := place_of(f.c, test.left)
	names := result_names(f)
	if !has_place || len(names) == 0 {
		return
	}
	for param in param_places(f.c, f.lit) {
		if param == given {
			result := place_of(f.c, names[0]) or_continue
			delete_key(&f.state.facts, result)
		}
	}
}
