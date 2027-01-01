/*
Values that show memory they do not own: a slice or a string cut out of another, a pointer to an element, the text of a
builder. Whatever ends the memory ends them too. For the rules `freed` and `stale`.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

// How `expr` comes by its memory.
View :: struct {
	of:   ^ast.Expr, // the value or container whose memory it shows
	part: bool, // maybe only a part, so freeing it is not freeing the whole
}

// Goes back from a value to what it was taken from, through casts, slices, `&x[i]` and procedures that only cut.
// False when the value has memory of its own, or is no more than another name.
view_of :: proc(c: ^Check, expr: ^ast.Expr) -> (view: View, ok: bool) {
	view.of = unwrap(expr)
	for view.of != nil {
		inner, part := view_step(c, view.of) or_break
		view = {unwrap(inner), view.part || part}
		ok = true
	}
	return
}

@(private = "file")
view_step :: proc(c: ^Check, expr: ^ast.Expr) -> (inner: ^ast.Expr, part, ok: bool) {
	#partial switch e in expr.derived {
	case ^ast.Type_Cast:
		return e.expr, false, true
	case ^ast.Auto_Cast:
		return e.expr, false, true
	case ^ast.Slice_Expr:
		if is_fixed_array(type_of(c, e.expr)) {
			return // part of its owner, which nothing frees
		}
		return e.expr, true, true
	case ^ast.Unary_Expr:
		if index, is_index := ast.unparen_expr(e.expr).derived.(^ast.Index_Expr);
		   is_index && e.op.kind == .And {
			if !is_fixed_array(type_of(c, index.expr)) {
				return index.expr, true, true
			}
		}
	case ^ast.Call_Expr:
		if len(e.args) == 0 {
			return
		}
		callee, known := callee_of(c, e)
		if !known {
			return e.args[0], false, len(e.args) == 1 && is_text_cast(c, e)
		}
		return e.args[0], true, callee.pkg == "strings" && only_cuts(callee.called)
	}
	return
}

// `string(bytes)`, `cstring(s)`.
@(private = "file")
is_text_cast :: proc(c: ^Check, call: ^ast.Call_Expr) -> bool {
	name := ast.unparen_expr(call.expr).derived.(^ast.Ident) or_return
	return name.name == "string" || name.name == "cstring"
}

// Procedures of `core:strings` whose first result is a part of their first argument.
only_cuts :: proc(name: string) -> bool {
	return(
		name == "to_string" ||
		name == "cut" ||
		strings.has_prefix(name, "trim") ||
		strings.has_prefix(name, "substring") ||
		strings.has_prefix(name, "truncate_to_") \
	)
}

is_fixed_array :: proc(type: string) -> bool {
	return(
		strings.has_prefix(type, "[") &&
		!strings.has_prefix(type, "[]") &&
		!strings.has_prefix(type, "[dynamic") \
	)
}

is_builder :: proc(type: string) -> bool {
	return(
		strings.trim_prefix(type, "^") == "Builder" ||
		strings.trim_prefix(type, "^") == "strings.Builder" \
	)
}

// The values that leave with a returned expression: itself, or the fields of a struct literal.
returned_values :: proc(results: []^ast.Expr) -> []^ast.Expr {
	values := make([dynamic]^ast.Expr)
	for result in results {
		expr := unwrap(result)
		literal, is_literal := expr.derived.(^ast.Comp_Lit)
		if !is_literal {
			append(&values, expr)
			continue
		}
		for elem in literal.elems {
			field, is_field := elem.derived.(^ast.Field_Value)
			inner := [1]^ast.Expr{is_field ? field.value : elem}
			append(&values, ..returned_values(inner[:]))
		}
	}
	return values[:]
}
