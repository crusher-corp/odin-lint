/*
Part of the rule `logic`: loops that never end, never take a second turn, or count the wrong variable.

A condition is only followed when it is made of the procedure's own variables and nobody has the address of one. Then
whatever changes them stands in the loop.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

logic_loop :: proc(l: ^Logic, n: ^ast.For_Stmt) {
	if n.cond == nil {
		return
	}
	names, ok := own_names(l.c, n.cond)
	if !ok || len(names) == 0 {
		return
	}
	counter, is_counted := counter_of(l.c, n.init)
	stepped, is_stepped := stepped_by(l.c, n.post)
	changed := false
	for name in names {
		changed ||= writes(l.c, n.body, name) || n.post != nil && writes(l.c, n.post, name)
	}
	switch {
	case is_counted && is_stepped && counter == stepped && !has_name(names, counter) && !changed:
		report(
			l.c,
			n.cond.pos,
			"this loop counts `%s`, but `%s` does not ask about it, and nothing in the loop changes the answer",
			entity(l.c, counter).name,
			text_of(l.c, n.cond),
		)
	case is_counted && is_stepped && counter != stepped && has_name(names, counter) && !has_name(names, stepped) && !writes(l.c, n.body, counter):
		report(
			l.c,
			n.post.pos,
			"this loop runs on `%s` and never changes it: this steps `%s`",
			entity(l.c, counter).name,
			entity(l.c, stepped).name,
		)
	case !changed && !can_leave(l.c, n.body, 0):
		report(l.c, n.cond.pos, "nothing in this loop changes `%s`, so it never ends once it runs", text_of(l.c, n.cond))
	case is_stepped && !writes(l.c, n.body, stepped):
		counts_away(l, n, stepped)
	}
}

// `for i := n; i < 0; i -= 1`
@(private = "file")
counts_away :: proc(l: ^Logic, n: ^ast.For_Stmt, counter: i32) {
	cond, is_binary := ast.unparen_expr(n.cond).derived.(^ast.Binary_Expr)
	step := n.post.derived.(^ast.Assign_Stmt)
	by, is_fixed := fixed_of(l.c, step.rhs[0])
	if !is_binary || !is_fixed || by.text != "" || by.number <= 0 {
		return
	}
	type, is_integer := integer_type(l.c, cond.left)
	place, ok := place_of(l.c, cond.left)
	if !is_integer || !type.signed || !ok || place.entity != counter || place.path != "" {
		return // an unsigned one that runs below 0 gets large, and the loop ends
	}
	below := cond.op.kind == .Lt || cond.op.kind == .Lt_Eq
	above := cond.op.kind == .Gt || cond.op.kind == .Gt_Eq
	if below && step.op.kind == .Sub_Eq || above && step.op.kind == .Add_Eq {
		report(l.c, n.post.pos, "`%s` runs away from the end that `%s` waits for", text_of(l.c, n.post), text_of(l.c, n.cond))
	}
}

// A loop over a list that looks at one item and leaves either way.
logic_range_loop :: proc(l: ^Logic, n: ^ast.Range_Stmt) {
	if !strings.has_prefix(strings.trim_prefix(type_of(l.c, n.expr), "^"), "map") {
		one_round(l, n.body, n.vals)
	}
}

// Leaving in any case is also how the first item is taken, and a question about that one is often meant. So this asks for
// a search: an item compared with something that is not in the list.
@(private = "file")
one_round :: proc(l: ^Logic, body: ^ast.Stmt, items: []^ast.Expr) {
	block, ok := body.derived.(^ast.Block_Stmt)
	if !ok || !leaves(block) && !leaves_either_way(block) || goes_on(body) {
		return
	}
	for stmt in block.stmts {
		choice := stmt.derived.(^ast.If_Stmt) or_continue
		inner := choice.body.derived.(^ast.Block_Stmt) or_continue
		if leaves(inner) && is_search(l, choice.cond, items) {
			last := block.stmts[len(block.stmts) - 1]
			report(l.c, last.pos, "this loop ends in its first round whatever it finds: line %d leaves it", last.pos.line)
			return
		}
	}
}

// `item == wanted`, where `wanted` is a variable and no item.
@(private = "file")
is_search :: proc(l: ^Logic, cond: ^ast.Expr, items: []^ast.Expr) -> bool {
	asks := ast.unparen_expr(cond).derived.(^ast.Binary_Expr) or_return
	if asks.op.kind != .Cmp_Eq {
		return false
	}
	left, right := asks_about(l, asks.left, items), asks_about(l, asks.right, items)
	wanted := left ? asks.right : asks.left
	_, is_fixed := fixed_of(l.c, wanted)
	_, is_variable := place_of(l.c, wanted)
	return left != right && is_variable && !is_fixed
}

@(private = "file")
asks_about :: proc(l: ^Logic, expr: ^ast.Expr, items: []^ast.Expr) -> bool {
	for item in items {
		if mentions(l, expr, words_of(l, item)) {
			return true
		}
	}
	return false
}

@(private = "file")
leaves_either_way :: proc(body: ^ast.Block_Stmt) -> bool {
	if len(body.stmts) == 0 {
		return false
	}
	next: ^ast.Stmt = body.stmts[len(body.stmts) - 1]
	if _, is_choice := next.derived.(^ast.If_Stmt); !is_choice {
		return false
	}
	for {
		#partial switch n in next.derived {
		case ^ast.If_Stmt:
			inner, ok := n.body.derived.(^ast.Block_Stmt)
			if !ok || !leaves(inner) || n.else_stmt == nil {
				return false
			}
			next = n.else_stmt
		case ^ast.Block_Stmt:
			return leaves(n)
		case:
			return false
		}
	}
}

// Whether something in it starts the next round early.
@(private = "file")
goes_on :: proc(body: ^ast.Stmt) -> bool {
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		found := (^bool)(v.data)
		#partial switch n in node.derived {
		case ^ast.Branch_Stmt:
			found^ ||= n.tok.kind == .Continue
		case ^ast.Or_Branch_Expr:
			found^ ||= n.token.kind == .Or_Continue
		case ^ast.Proc_Lit:
			return nil
		}
		return v
	}
	found := false
	v := ast.Visitor{visit, &found}
	ast.walk(&v, body)
	return found
}

// --- variables ---

// The variables in a condition. False when something in it may change without being named in the loop.
@(private = "file")
own_names :: proc(c: ^Check, cond: ^ast.Expr) -> (names: []i32, ok: bool) {
	Search :: struct {
		c:     ^Check,
		names: [dynamic]i32,
		other: bool,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		search := (^Search)(v.data)
		#partial switch n in node.derived {
		case ^ast.Selector_Expr:
			_, is_fixed := fixed_of(search.c, n)
			search.other ||= !is_fixed
			return nil
		case ^ast.Deref_Expr, ^ast.Index_Expr, ^ast.Slice_Expr:
			search.other = true
		case ^ast.Ident:
			e, known := entity(search.c, entity_at(search.c, n.pos.offset))
			if !known {
				search.other = true
			} else if e.kind == .Variable || e.kind == .Parameter {
				append(&search.names, entity_at(search.c, n.pos.offset))
				search.other ||= e.pkg != "" || is_pointer(entity_type(search.c, entity_at(search.c, n.pos.offset)))
			}
		}
		return v
	}
	if !is_plain(c, cond) {
		return nil, false
	}
	search := Search {
		c = c,
	}
	v := ast.Visitor{visit, &search}
	ast.walk(&v, cond)
	lit := proc_around(c, cond.pos.offset)
	if search.other || lit == nil {
		return nil, false
	}
	for name in search.names {
		if lends(c, lit.body, name) {
			return nil, false
		}
	}
	return search.names[:], true
}

@(private = "file")
has_name :: proc(names: []i32, name: i32) -> bool {
	for other in names {
		if other == name {
			return true
		}
	}
	return false
}

// The innermost procedure with this offset in it.
@(private = "file")
proc_around :: proc(c: ^Check, offset: int) -> (found: ^ast.Proc_Lit) {
	for p in c.procs {
		if p.lit.pos.offset <= offset && offset < p.lit.end.offset && (found == nil || p.lit.pos.offset > found.pos.offset) {
			found = p.lit
		}
	}
	return
}

// The variable that `i := 0` in the head of a loop makes.
@(private = "file")
counter_of :: proc(c: ^Check, init: ^ast.Stmt) -> (counter: i32, ok: bool) {
	if init == nil {
		return
	}
	decl := init.derived.(^ast.Value_Decl) or_return
	if len(decl.names) != 1 {
		return
	}
	counter = entity_at(c, decl.names[0].pos.offset)
	return counter, counter >= 0
}

// The variable that `i += 1` at the end of a loop's head steps.
@(private = "file")
stepped_by :: proc(c: ^Check, post: ^ast.Stmt) -> (stepped: i32, ok: bool) {
	if post == nil {
		return
	}
	n := post.derived.(^ast.Assign_Stmt) or_return
	if n.op.kind != .Add_Eq && n.op.kind != .Sub_Eq {
		return
	}
	place := place_of(c, n.lhs[0]) or_return
	return place.entity, place.path == ""
}

@(private = "file")
Use :: struct {
	c:      ^Check,
	name:   i32,
	writes: bool, // looks for assignments, and not only for its address
	found:  bool,
}

// Whether the code assigns to the variable or to a part of it.
writes :: proc(c: ^Check, code: ^ast.Node, name: i32) -> bool {
	use := Use{c, name, true, false}
	v := ast.Visitor{visit_use, &use}
	ast.walk(&v, code)
	return use.found
}

// Whether the code takes the address of the variable or of a part of it.
@(private = "file")
lends :: proc(c: ^Check, code: ^ast.Node, name: i32) -> bool {
	use := Use{c, name, false, false}
	v := ast.Visitor{visit_use, &use}
	ast.walk(&v, code)
	return use.found
}

@(private = "file")
visit_use :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	use := (^Use)(v.data)
	if node == nil || use.found {
		return nil
	}
	#partial switch n in node.derived {
	case ^ast.Unary_Expr:
		use.found ||= n.op.kind == .And && names_it(use, n.expr)
	case ^ast.Assign_Stmt:
		for target in n.lhs {
			use.found ||= use.writes && names_it(use, target)
		}
	}
	return v
}

// Whether `x`, `x.y`, `x[i]` and the like start at the variable.
@(private = "file")
names_it :: proc(use: ^Use, expr: ^ast.Expr) -> bool {
	e := ast.unparen_expr(expr)
	for {
		#partial switch n in e.derived {
		case ^ast.Ident:
			return entity_at(use.c, n.pos.offset) == use.name
		case ^ast.Selector_Expr:
			e = ast.unparen_expr(n.expr)
		case ^ast.Index_Expr:
			e = ast.unparen_expr(n.expr)
		case ^ast.Slice_Expr:
			e = ast.unparen_expr(n.expr)
		case ^ast.Deref_Expr:
			e = ast.unparen_expr(n.expr)
		case:
			return false
		}
	}
}

// --- calls ---

// A procedure that calls itself on every way through.
calls_itself :: proc(l: ^Logic, p: Proc) {
	self := entity_at(l.c, p.at)
	if self < 0 || p.lit.body == nil {
		return
	}
	for node in certain_nodes(l.c, p.lit.body) {
		call := node.derived.(^ast.Call_Expr) or_continue
		if callee, ok := callee_of(l.c, call); ok && callee.entity == self {
			report(l.c, call.pos, "`%s` calls itself here on every way through, so it never returns", p.name)
			return
		}
	}
}
