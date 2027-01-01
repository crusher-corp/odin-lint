/*
Part of the rule `logic`: the same thing written twice.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

// `a.y == a.y`. A float that is compared with itself asks for NaN, so only types known to be something else count there.
same_sides :: proc(l: ^Logic, n: ^ast.Binary_Expr) {
	if !is_same(l, n.left, n.right) || !is_plain(l.c, n.left) {
		return
	}
	if _, is_fixed := fixed_of(l.c, n.left); is_fixed {
		return // `1 - 1` in a table
	}
	is_equality := n.op.kind == .Cmp_Eq || n.op.kind == .Not_Eq
	if is_equality && (is_generic(l.c, n.pos.offset) || !is_never_nan(l, n.left)) {
		return
	}
	report(l.c, n.pos, "both sides of `%s` are `%s`", n.op.text, text_of(l.c, ast.unparen_expr(n.left)))
}

@(private = "file")
is_never_nan :: proc(l: ^Logic, expr: ^ast.Expr) -> bool {
	type := underlying(l.c, type_of(l.c, expr))
	if type == "string" || type == "bool" || is_pointer(type) || strings.has_prefix(type, "enum") || strings.has_prefix(type, "bit_set") {
		return true
	}
	_, is_integer := integer_type(l.c, expr)
	return is_integer
}

// The parts of `a && b && c`, or of `a || b || c`.
chain_parts :: proc(expr: ^ast.Expr, op: Chain_Op) -> []^ast.Expr {
	add :: proc(parts: ^[dynamic]^ast.Expr, expr: ^ast.Expr, op: Chain_Op) {
		e := ast.unparen_expr(expr)
		if n, ok := e.derived.(^ast.Binary_Expr); ok && n.op.kind == (op == .And ? .Cmp_And : .Cmp_Or) {
			add(parts, n.left, op)
			add(parts, n.right, op)
			return
		}
		append(parts, e)
	}
	parts: [dynamic]^ast.Expr
	add(&parts, expr, op)
	return parts[:]
}

Chain_Op :: enum {
	And,
	Or,
}

// A chain of `&&` or `||`: the same part twice, and two parts that rule each other out.
logic_chain :: proc(l: ^Logic, n: ^ast.Binary_Expr) {
	op: Chain_Op = n.op.kind == .Cmp_And ? .And : .Or
	for side in ([2]^ast.Expr{n.left, n.right}) {
		if inner, ok := ast.unparen_expr(side).derived.(^ast.Binary_Expr); ok && inner.op.kind == n.op.kind {
			l.chained[inner] = true
		}
	}
	if n in l.chained {
		return
	}
	parts := chain_parts(n, op)
	copied_items(l, parts)
	for part, j in parts {
		for other, i in parts[:j] {
			if !all_plain(l.c, parts[i:j + 1]) {
				continue
			}
			if is_same(l, part, other) {
				report(l.c, part.pos, "`%s` already stands in this condition", text_of(l.c, part))
				break
			}
			a, b := atom_of(l, other) or_continue, atom_of(l, part) or_continue
			if op == .And && never_both(l, a, b) {
				report(l.c, part.pos, "`%s` and `%s` are never both true", text_of(l.c, other), text_of(l.c, part))
			} else if op == .Or && !lets_nan_through(a, b) && never_both(l, opposite(a), opposite(b)) {
				report(l.c, part.pos, "`%s` or `%s` is always true", text_of(l.c, other), text_of(l.c, part))
			} else if op == .And && is_same_way(a, b) && (never_both(l, a, opposite(b)) || never_both(l, b, opposite(a))) {
				report(l.c, part.pos, "`%s` and `%s`: one of them says it all", text_of(l.c, other), text_of(l.c, part))
			}
		}
	}
}

@(private = "file")
all_plain :: proc(c: ^Check, parts: []^ast.Expr) -> bool {
	for part in parts {
		if !is_plain(c, part) {
			return false
		}
	}
	return true
}

// `if a {} else if b {} else if a {}`
if_chain :: proc(l: ^Logic, head: ^ast.If_Stmt) {
	if head in l.chained {
		return
	}
	conds: [dynamic]^ast.Expr
	append(&conds, head.cond)
	for next := head.else_stmt; next != nil; {
		s := next.derived.(^ast.If_Stmt) or_break
		if s.init != nil {
			break // the rest is looked at as a chain of its own
		}
		l.chained[s] = true
		append(&conds, s.cond)
		next = s.else_stmt
	}
	taken_before(l, conds[:])
}

// `switch { case a: case b: case a: }`
switch_chain :: proc(l: ^Logic, s: ^ast.Switch_Stmt) {
	body, ok := s.body.derived.(^ast.Block_Stmt)
	if s.cond != nil || !ok {
		return
	}
	conds: [dynamic]^ast.Expr
	for stmt in body.stmts {
		clause := stmt.derived.(^ast.Case_Clause) or_continue
		append(&conds, ..clause.list)
	}
	taken_before(l, conds[:])
}

// Reports a condition that can only hold where one above it holds already.
@(private = "file")
taken_before :: proc(l: ^Logic, conds: []^ast.Expr) {
	for cond, j in conds {
		for above, i in conds[:j] {
			if !all_plain(l.c, conds[i:j + 1]) || !is_covered(l, cond, above) {
				continue
			}
			report(
				l.c,
				cond.pos,
				"this is never reached: where `%s` holds, `%s` on line %d was taken",
				text_of(l.c, cond),
				text_of(l.c, above),
				above.pos.line,
			)
			break
		}
	}
}

// Whether `above` holds wherever `cond` does.
@(private = "file")
is_covered :: proc(l: ^Logic, cond, above: ^ast.Expr) -> bool {
	if is_same(l, cond, above) {
		return true
	}
	for part in chain_parts(cond, .And) {
		for other in chain_parts(above, .Or) {
			if is_same(l, part, other) {
				return true
			}
			a, b := atom_of(l, part) or_continue, atom_of(l, other) or_continue
			if never_both(l, a, opposite(b)) {
				return true
			}
		}
	}
	return false
}

// `if c { return x } else { return x }`
same_branches :: proc(l: ^Logic, n: ^ast.If_Stmt) {
	if n.else_stmt == nil {
		return
	}
	other, ok := n.else_stmt.derived.(^ast.Block_Stmt)
	body := words_of(l, n.body)
	if ok && len(body) > 2 && len(other.stmts) > 0 && same_words(body, words_of(l, other)) {
		report(l.c, n.pos, "both branches do the same, so `%s` decides nothing", text_of(l.c, n.cond))
	}
}

same_choice :: proc(l: ^Logic, n: ^ast.Ternary_If_Expr) {
	if is_same(l, n.x, n.y) {
		report(l.c, n.pos, "both choices are `%s`, so `%s` decides nothing", text_of(l.c, n.x), text_of(l.c, n.cond))
	}
}

// `if c { return } if c { ... }`
same_condition_again :: proc(l: ^Logic, before, stmt: ^ast.Stmt) {
	first := before.derived.(^ast.If_Stmt) or_else nil
	second := stmt.derived.(^ast.If_Stmt) or_else nil
	if first == nil || second == nil || first.init != nil || second.init != nil || first.else_stmt != nil {
		return
	}
	body, ok := first.body.derived.(^ast.Block_Stmt)
	if !ok || !leaves(body) || !is_plain(l.c, first.cond) || !is_plain(l.c, second.cond) {
		return
	}
	if is_covered(l, second.cond, first.cond) {
		report(
			l.c,
			second.pos,
			"this never runs: where `%s` holds, line %d has left already",
			text_of(l.c, second.cond),
			first.pos.line,
		)
	}
}

// Whether the last statement of the block is a jump out of it.
leaves :: proc(body: ^ast.Block_Stmt) -> bool {
	if len(body.stmts) == 0 {
		return false
	}
	#partial switch last in body.stmts[len(body.stmts) - 1].derived {
	case ^ast.Return_Stmt:
		return true
	case ^ast.Branch_Stmt:
		return last.tok.kind != .Fallthrough
	}
	return false
}

// --- assignments ---

// `a.x = a.x`, `a.x, a.y = b.x, a.y`, and `a += a + b`.
self_assigned :: proc(l: ^Logic, n: ^ast.Assign_Stmt) {
	if len(n.lhs) != len(n.rhs) {
		return
	}
	if n.op.kind == .Eq {
		for target, i in n.lhs {
			if is_same(l, target, n.rhs[i]) && is_plain(l.c, target) {
				report(l.c, target.pos, "`%s` is assigned to itself", text_of(l.c, target))
			}
		}
		return
	}
	sum, ok := ast.unparen_expr(n.rhs[0]).derived.(^ast.Binary_Expr)
	if !ok || !is_plain(l.c, n.lhs[0]) || !(n.op.kind == .Add_Eq && sum.op.kind == .Add || n.op.kind == .Sub_Eq && sum.op.kind == .Sub) {
		return
	}
	if is_same(l, n.lhs[0], sum.left) {
		report(l.c, n.pos, "`%s` counts twice here, as `%s` takes it too", text_of(l.c, n.lhs[0]), n.op.text)
	}
}

@(private = "file")
single_assignment :: proc(stmt: ^ast.Stmt) -> (target, value: ^ast.Expr, ok: bool) {
	n := stmt.derived.(^ast.Assign_Stmt) or_return
	if n.op.kind != .Eq || len(n.lhs) != 1 || len(n.rhs) != 1 {
		return
	}
	return n.lhs[0], n.rhs[0], true
}

// `s.x = a` and right after it `s.x = b`. Also `x := x`, the way to a parameter that can be written, before `x = b`.
assigned_twice :: proc(l: ^Logic, before, stmt: ^ast.Stmt) {
	target, value, ok := single_assignment(stmt)
	if !ok {
		return
	}
	first, _, is_assigned := single_assignment(before)
	if decl, is_decl := before.derived.(^ast.Value_Decl); is_decl && len(decl.names) == 1 && len(decl.values) == 1 {
		first, is_assigned = decl.names[0], is_same(l, decl.names[0], decl.values[0])
	}
	if !is_assigned || !is_same(l, target, first) || !is_plain(l.c, target) {
		return
	}
	if name, is_name := target.derived.(^ast.Ident); is_name && name.name == "_" {
		return
	}
	if mentions(l, value, words_of(l, target)) || !is_plain(l.c, value) && !is_own_variable(l.c, target) {
		return // what it calls may read it
	}
	report(
		l.c,
		target.pos,
		"`%s` was set on line %d and nothing read that value",
		text_of(l.c, target),
		first.pos.line,
	)
}

// `a = b` and right after it `b = a`
lost_swap :: proc(l: ^Logic, before, stmt: ^ast.Stmt) {
	a, b, is_first := single_assignment(before)
	c, d, is_second := single_assignment(stmt)
	if is_first && is_second && is_same(l, a, d) && is_same(l, b, c) && !is_same(l, a, b) && is_plain(l.c, a) && is_plain(l.c, b) {
		report(
			l.c,
			c.pos,
			"`%s` has just been given this value: to swap the two write `%s, %s = %s, %s`",
			text_of(l.c, a),
			text_of(l.c, a),
			text_of(l.c, b),
			text_of(l.c, b),
			text_of(l.c, a),
		)
	}
}
