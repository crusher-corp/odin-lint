/*
Indexes that leave their list, for the rule `values`:
- `xs[len(xs)]`;
- `xs[i + 1]` in a loop over all of `xs`, which goes past the end in the last turn, and `xs[i - 1]`, which goes before the
  start in the first. Only where it runs in every turn (`certain_nodes`) and the loop does not change the list.

What is compared is the distance: `for i in 0 ..< len(xs) - 1` leaves room for `xs[i + 1]`, and not for `xs[i + 2]`.
Nothing under `#no_bounds_check` is reported: there the program means to reach past the length.
*/
package odin_lint

import "core:odin/ast"
import "core:strconv"

// `for i in LOW ..< len(list) + OVER`, with what it counts to made inclusive.
@(private = "file")
Count :: struct {
	index:    i32, // the variable that counts
	list:     Place,
	low:      int, // the first index
	has_low:  bool,
	over:     int, // the last index less the length: -1 for the last item
	has_over: bool,
}

past_end :: proc(c: ^Check, lit: ^ast.Proc_Lit) {
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil || .No_Bounds_Check in node.state_flags {
			return nil
		}
		c := (^Check)(v.data)
		#partial switch n in node.derived {
		case ^ast.Proc_Lit:
			return nil
		case ^ast.Index_Expr:
			at_length(c, n)
		case ^ast.Range_Stmt:
			if count, ok := count_of(c, n); ok && !is_changed(c, n.body, count.list) {
				for inner in certain_nodes(c, n.body) {
					if index, is_index := inner.derived.(^ast.Index_Expr); is_index {
						outside_loop(c, count, index)
					}
				}
			}
		}
		return v
	}
	if .No_Bounds_Check in lit.tags {
		return
	}
	v := ast.Visitor{visit, c}
	ast.walk(&v, lit.body)
}

// `xs[len(xs)]`
@(private = "file")
at_length :: proc(c: ^Check, index: ^ast.Index_Expr) {
	list, over, ok := length_plus(c, index.index)
	place, known := place_of(c, index.expr)
	if ok && known && list == place && over >= 0 && is_indexed_by_place(type_of(c, index.expr)) {
		report(
			c,
			index.pos,
			"this is past the end: the last item of `%s` is at `len - 1`",
			text_of(c, index.expr),
		)
	}
}

@(private = "file")
outside_loop :: proc(c: ^Check, count: Count, index: ^ast.Index_Expr) {
	place, known := place_of(c, index.expr)
	variable, distance, ok := variable_plus(c, index.index)
	if !known || !ok || place != count.list || variable != count.index {
		return
	}
	text := text_of(c, index)
	if count.has_over && count.over + distance >= 0 {
		report(c, index.pos, "`%s` is past the end in the last turn of this loop", text)
	} else if count.has_low && count.low + distance < 0 {
		report(c, index.pos, "`%s` is before the start in the first turn of this loop", text)
	}
}

@(private = "file")
count_of :: proc(c: ^Check, loop: ^ast.Range_Stmt) -> (count: Count, ok: bool) {
	range, is_range := ast.unparen_expr(loop.expr).derived.(^ast.Binary_Expr)
	if is_range && (range.op.kind == .Range_Half || range.op.kind == .Range_Full) {
		if len(loop.vals) != 1 {
			return
		}
		count.list, count.over = length_plus(c, range.right) or_return
		count.has_over = true
		count.over -= range.op.kind == .Range_Half ? 1 : 0
		count.low, count.has_low = number_of(range.left)
		count.index = entity_at(c, loop.vals[0].pos.offset)
		return count, count.index >= 0
	}
	if len(loop.vals) != 2 || !is_indexed_by_place(type_of(c, loop.expr)) {
		return
	}
	count.list = place_of(c, ast.unparen_expr(loop.expr)) or_return
	count.index = entity_at(c, loop.vals[1].pos.offset)
	count.over, count.has_over = -1, type_of(c, loop.expr) != "string" // the index of a rune is that of its first byte
	count.has_low = true
	return count, count.index >= 0
}

// `len(xs)`, `len(xs) + 2`, `len(xs) - 1`
@(private = "file")
length_plus :: proc(c: ^Check, expr: ^ast.Expr) -> (list: Place, over: int, ok: bool) {
	rest: ^ast.Expr
	rest, over = split_number(expr)
	list = place_of(c, length_of(c, rest) or_return) or_return
	return list, over, true
}

// `i`, `i + 1`, `i - 1`
@(private = "file")
variable_plus :: proc(c: ^Check, expr: ^ast.Expr) -> (variable: i32, distance: int, ok: bool) {
	rest: ^ast.Expr
	rest, distance = split_number(expr)
	place := place_of(c, rest) or_return
	return place.entity, distance, place.path == ""
}

// Takes the number off `x + 1`, `1 + x` and `x - 1`.
@(private = "file")
split_number :: proc(expr: ^ast.Expr) -> (rest: ^ast.Expr, number: int) {
	rest = ast.unparen_expr(expr)
	sum, is_binary := rest.derived.(^ast.Binary_Expr)
	if !is_binary || sum.op.kind != .Add && sum.op.kind != .Sub {
		return
	}
	if right, ok := number_of(sum.right); ok {
		return ast.unparen_expr(sum.left), sum.op.kind == .Add ? right : -right
	}
	if left, ok := number_of(sum.left); ok && sum.op.kind == .Add {
		return ast.unparen_expr(sum.right), left
	}
	return
}

number_of :: proc(expr: ^ast.Expr) -> (number: int, ok: bool) {
	literal := ast.unparen_expr(expr).derived.(^ast.Basic_Lit) or_return
	return strconv.parse_int(literal.tok.text)
}

// A list whose items are counted from 0. Not a map, nor an array with an enum or a range as its index.
@(private = "file")
is_indexed_by_place :: proc(type: string) -> bool {
	if is_list(type) {
		return true
	}
	return(
		len(type) > 1 &&
		type[0] == '[' &&
		type[1] >= '0' &&
		type[1] <= '9' &&
		element_type(type) != "" \
	)
}

// Whether the loop may change which items the list has: it writes the list, takes its address, or hands on what holds it.
@(private = "file")
is_changed :: proc(c: ^Check, body: ^ast.Stmt, list: Place) -> bool {
	Change :: struct {
		c:     ^Check,
		list:  Place,
		found: bool,
	}
	touches :: proc(change: ^Change, expr: ^ast.Expr) -> bool {
		place := place_of(change.c, expr) or_return
		return is_within(change.list, place)
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		change := (^Change)(v.data)
		if node == nil || change.found {
			return nil
		}
		#partial switch n in node.derived {
		case ^ast.Assign_Stmt:
			for target in n.lhs {
				change.found ||= touches(change, target)
			}
		case ^ast.Unary_Expr:
			change.found ||= n.op.kind == .And && touches(change, n.expr)
		case ^ast.Call_Expr:
			for arg in n.args {
				change.found ||=
					change.list.path != "" && touches(change, arg) && length_is_not(change.c, n)
			}
			if selector, ok := n.expr.derived.(^ast.Selector_Expr); ok && is_method_call(n) {
				change.found ||= touches(change, selector.expr)
			}
		}
		return v
	}
	e, known := entity(c, list.entity)
	if !known || e.pkg != "" {
		return true // anyone can change a global variable
	}
	change := Change {
		c    = c,
		list = list,
	}
	v := ast.Visitor{visit, &change}
	ast.walk(&v, body)
	return change.found
}

@(private = "file")
length_is_not :: proc(c: ^Check, call: ^ast.Call_Expr) -> bool {
	_, is_length := length_of(c, call)
	return !is_length
}
