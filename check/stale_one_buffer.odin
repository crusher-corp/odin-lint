/*
Part of `stale`: a loop that writes each turn's text into one buffer and keeps a view of it. In the end every view shows
the text of the last turn, or memory the builder has left.

	for i in 0 ..< 3 {
		strings.builder_reset(&b)
		fmt.sbprintf(&b, "unit %d", i)
		append(&names, strings.to_string(b))
	}

- The buffer is a builder that every turn resets, or the start of a buffer given to `fmt.bprint`, and lives longer than
  the loop.
- Kept is: appended to a list, put under an index or key that changes from turn to turn, or put in the element that
  `for &x in list` walks. The list must live longer than the loop, and nothing in the loop may empty it.
- Quiet when a way out of the loop follows, as then only one text may have been kept.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

@(private = "file")
Keep :: struct {
	list:  ^ast.Expr, // where it goes, as written
	value: ^ast.Expr,
}

// One loop without the loops inside it. They are looked at on their own.
@(private = "file")
Turn :: struct {
	c:        ^Check,
	loop:     ^ast.Node,
	body:     ^ast.Stmt,
	walked:   []^ast.Expr, // the variables of `for k, v in`
	by_ref:   i32, // the variable of `for &x in`, or -1
	resets:   map[Place]^ast.Node, // builders emptied on every turn
	set_to:   map[i32]^ast.Expr, // variables declared in the body, with their value
	changing: map[i32]bool, // variables that the body sets
	emptied:  map[Place]bool,
	keeps:    [dynamic]Keep,
}

one_buffer :: proc(c: ^Check, lit: ^ast.Proc_Lit) {
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		c := (^Check)(v.data)
		#partial switch n in node.derived {
		case ^ast.Proc_Lit:
			return nil // `c.procs` has it as well
		case ^ast.For_Stmt:
			judge_turn(c, n, n.body, nil, n.post)
		case ^ast.Range_Stmt:
			judge_turn(c, n, n.body, n.vals, nil)
		}
		return v
	}
	v := ast.Visitor{visit, c}
	ast.walk(&v, lit.body)
}

@(private = "file")
judge_turn :: proc(
	c: ^Check,
	loop: ^ast.Node,
	body: ^ast.Stmt,
	vals: []^ast.Expr,
	post: ^ast.Stmt,
) {
	block, is_block := body.derived.(^ast.Block_Stmt)
	if !is_block {
		return
	}
	turn := Turn {
		c      = c,
		loop   = loop,
		body   = body,
		walked = vals,
		by_ref = -1,
	}
	if len(vals) > 0 && vals[0] != nil {
		if address, is_address := vals[0].derived.(^ast.Unary_Expr);
		   is_address && address.op.kind == .And {
			if place, ok := place_of(c, address.expr); ok {
				turn.by_ref = place.entity
			}
		}
	}
	for stmt in block.stmts {
		note_reset(&turn, stmt)
	}
	v := ast.Visitor{visit_turn, &turn}
	ast.walk(&v, body)
	if post != nil {
		ast.walk(&v, post)
	}
	for keep in turn.keeps {
		judge_keep(&turn, keep)
	}
}

// Only a reset that every turn comes to: a statement of the body itself.
@(private = "file")
note_reset :: proc(turn: ^Turn, stmt: ^ast.Stmt) {
	expr, is_expr := stmt.derived.(^ast.Expr_Stmt)
	if !is_expr {
		return
	}
	call, is_call := expr.expr.derived.(^ast.Call_Expr)
	if !is_call || len(call.args) != 1 {
		return
	}
	callee, known := callee_of(turn.c, call)
	if !known || callee.pkg != "strings" || callee.called != "builder_reset" {
		return
	}
	if place, ok := argument_place(turn.c, call.args[0]); ok {
		turn.resets[place] = call
	}
}

@(private = "file")
visit_turn :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return nil
	}
	turn := (^Turn)(v.data)
	#partial switch n in node.derived {
	case ^ast.Proc_Lit:
		return nil
	case ^ast.Value_Decl:
		for name, i in n.names {
			if place, ok := place_of(turn.c, name); ok {
				turn.changing[place.entity] = true
				if len(n.names) == len(n.values) {
					turn.set_to[place.entity] = n.values[i]
				}
			}
		}
	case ^ast.Assign_Stmt:
		note_assigned(turn, n)
	case ^ast.Call_Expr:
		note_called(turn, n)
	}
	return v
}

@(private = "file")
note_assigned :: proc(turn: ^Turn, n: ^ast.Assign_Stmt) {
	for target, i in n.lhs {
		root := leftmost(target)
		place, ok := place_of(turn.c, target)
		if ok && place.path == "" {
			turn.changing[place.entity] = true
			delete_key(&turn.set_to, place.entity)
		}
		if ok && n.op.kind == .Eq && place.entity != turn.by_ref {
			turn.emptied[place] = true // the list itself is set
		}
		if n.op.kind != .Eq || len(n.lhs) != len(n.rhs) || in_inner_loop(turn, n) {
			continue
		}
		if start, known := place_of(turn.c, root);
		   known && start.entity == turn.by_ref && turn.by_ref >= 0 {
			append(&turn.keeps, Keep{root, n.rhs[i]})
			continue
		}
		index := index_in(target)
		if index == nil || !varies(turn, index.index) {
			continue
		}
		append(&turn.keeps, Keep{index.expr, n.rhs[i]})
		if strings.has_prefix(strings.trim_prefix(type_of(turn.c, index.expr), "^"), "map[") {
			append(&turn.keeps, Keep{index.expr, index.index})
		}
	}
}

@(private = "file")
note_called :: proc(turn: ^Turn, call: ^ast.Call_Expr) {
	callee, known := callee_of(turn.c, call)
	if !known || callee.pkg != "runtime" && callee.pkg != "builtin" || len(call.args) == 0 {
		return
	}
	switch callee.called {
	case "clear",
	     "delete",
	     "pop",
	     "pop_safe",
	     "pop_front",
	     "resize",
	     "ordered_remove",
	     "unordered_remove",
	     "remove_range",
	     "delete_key":
		if place, ok := argument_place(turn.c, call.args[0]); ok {
			turn.emptied[place] = true
		}
	case "append", "append_elem", "append_elems":
		address, is_address := ast.unparen_expr(call.args[0]).derived.(^ast.Unary_Expr)
		list := is_address ? address.expr : call.args[0]
		if in_inner_loop(turn, call) ||
		   !owns_memory(strings.trim_prefix(element_type(type_of(turn.c, list)), "^")) &&
			   !holds_text(turn.c, list) {
			return
		}
		for value in call.args[1:] {
			append(&turn.keeps, Keep{list, value})
		}
	}
}

// A list of structs: what goes in may have a text in a field.
@(private = "file")
holds_text :: proc(c: ^Check, list: ^ast.Expr) -> bool {
	return fields_of_type(c, element_type(type_of(c, list))) != nil
}

// Whether `node` stands in a loop inside this one.
@(private = "file")
in_inner_loop :: proc(turn: ^Turn, node: ^ast.Node) -> bool {
	Search :: struct {
		at:    int,
		found: bool,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		search := (^Search)(v.data)
		if node == nil ||
		   search.found ||
		   search.at < node.pos.offset ||
		   node.end.offset <= search.at {
			return nil
		}
		#partial switch n in node.derived {
		case ^ast.For_Stmt, ^ast.Range_Stmt:
			search.found = true
		}
		return v
	}
	search := Search {
		at = node.pos.offset,
	}
	v := ast.Visitor{visit, &search}
	ast.walk(&v, turn.body)
	return search.found
}

// `names` of `names[i].first`.
@(private = "file")
leftmost :: proc(expr: ^ast.Expr) -> ^ast.Expr {
	at := ast.unparen_expr(expr)
	for {
		#partial switch n in at.derived {
		case ^ast.Selector_Expr:
			at = ast.unparen_expr(n.expr)
		case ^ast.Index_Expr:
			at = ast.unparen_expr(n.expr)
		case ^ast.Deref_Expr:
			at = ast.unparen_expr(n.expr)
		case:
			return at
		}
	}
}

// `names[i]` of `names[i].first`.
@(private = "file")
index_in :: proc(expr: ^ast.Expr) -> ^ast.Index_Expr {
	at := ast.unparen_expr(expr)
	for {
		#partial switch n in at.derived {
		case ^ast.Index_Expr:
			return n
		case ^ast.Selector_Expr:
			at = ast.unparen_expr(n.expr)
		case ^ast.Deref_Expr:
			at = ast.unparen_expr(n.expr)
		case:
			return nil
		}
	}
}

// Whether the index is another one on every turn: it names a variable of the loop, or one that the body sets.
@(private = "file")
varies :: proc(turn: ^Turn, index: ^ast.Expr) -> bool {
	place, ok := place_of(turn.c, index)
	if !ok {
		return false
	}
	for val in turn.walked {
		if val == nil {
			continue
		}
		if walked, known := place_of(turn.c, val); known && walked.entity == place.entity {
			return true
		}
	}
	return turn.changing[place.entity]
}

// --- is it a view of the one buffer ---

@(private = "file")
judge_keep :: proc(turn: ^Turn, keep: Keep) {
	c := turn.c
	list, known := place_of(c, keep.list)
	if !known || turn.emptied[list] || list.entity != turn.by_ref && !is_older(turn, list) {
		return
	}
	buffer, cause := view_in_turn(turn, keep.value, 0)
	if buffer == nil || can_leave(c, turn.body, keep.value.pos.offset) {
		return
	}
	report(
		c,
		keep.value.pos,
		"this keeps a view of `%s`, and the next turn of the loop writes over it in line %d: keep `strings.clone(...)` of it",
		text_of(c, buffer),
		cause.pos.line,
	)
}

// Declared outside of the loop.
@(private = "file")
is_older :: proc(turn: ^Turn, place: Place) -> bool {
	e := entity(turn.c, place.entity) or_return
	if e.pkg != "" {
		return true
	}
	return int(e.offset) < turn.loop.pos.offset
}

// The buffer that every turn writes from its start, if `value` is a view of it or a struct that holds one.
@(private = "file")
view_in_turn :: proc(
	turn: ^Turn,
	value: ^ast.Expr,
	depth: int,
) -> (
	buffer: ^ast.Expr,
	cause: ^ast.Node,
) {
	if depth > 4 || value == nil {
		return
	}
	c := turn.c
	at := ast.unparen_expr(value)
	#partial switch n in at.derived {
	case ^ast.Comp_Lit:
		for elem in n.elems {
			field, is_field := elem.derived.(^ast.Field_Value)
			if buffer, cause = view_in_turn(turn, is_field ? field.value : elem, depth + 1);
			   buffer != nil {
				return
			}
		}
	case ^ast.Ident:
		place, ok := place_of(c, at)
		if ok && place.path == "" {
			return view_in_turn(turn, turn.set_to[place.entity], depth + 1)
		}
	case ^ast.Slice_Expr:
		if type_of(c, n.expr) == "string" {
			return view_in_turn(turn, n.expr, depth + 1)
		}
	case ^ast.Call_Expr:
		callee, known := callee_of(c, n)
		if !known || len(n.args) == 0 {
			return
		}
		if callee.pkg == "strings" && callee.called == "to_string" {
			place, ok := argument_place(c, n.args[0])
			if reset := turn.resets[place]; ok && reset != nil && is_older(turn, place) {
				return n.args[0], reset
			}
		}
		if callee.pkg == "strings" && only_cuts(callee.called) {
			return view_in_turn(turn, n.args[0], depth + 1)
		}
		if callee.pkg == "fmt" && strings.has_prefix(callee.called, "bprint") {
			slice, is_slice := ast.unparen_expr(n.args[0]).derived.(^ast.Slice_Expr)
			if !is_slice || slice.low != nil {
				return
			}
			place, ok := place_of(c, slice.expr)
			if ok && is_older(turn, place) && !turn.changing[place.entity] {
				return slice.expr, n
			}
		}
	}
	return
}
