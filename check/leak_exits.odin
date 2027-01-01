/*
Memory that is lost right before the program ends, as in

	fmt.eprintln(strings.to_upper(text))
	os.exit(1)

The system takes it back at once, so the leak rule says nothing about it.
*/
package odin_lint

import "core:odin/ast"

@(private = "file")
Exits :: struct {
	c:      ^Check,
	offset: int,
	found:  bool,
}

// Whether the program always ends soon after `offset`: later in the same list of statements stands a call that never
// returns, and nothing on the way there leaves the list or repeats.
leak_before_exit :: proc(c: ^Check, lit: ^ast.Proc_Lit, offset: int) -> bool {
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		exits := (^Exits)(v.data)
		if node == nil || exits.found {
			return nil
		}
		#partial switch n in node.derived {
		case ^ast.Block_Stmt:
			exits.found = ends_after(exits, n.stmts)
		case ^ast.Case_Clause:
			exits.found = ends_after(exits, n.body)
		}
		return v
	}
	exits := Exits{c, offset, false}
	visitor := ast.Visitor{visit, &exits}
	ast.walk(&visitor, lit.body)
	return exits.found
}

@(private = "file")
ends_after :: proc(exits: ^Exits, stmts: []^ast.Stmt) -> bool {
	within := false // the list holds `offset`, and this is past it
	for stmt in stmts {
		if stmt.end.offset <= exits.offset {
			continue
		}
		if within && is_last_call(exits.c, stmt) {
			return true
		}
		if !within && stmt.pos.offset > exits.offset {
			return false
		}
		within = true
		if may_turn(stmt) {
			return false
		}
	}
	return false
}

@(private = "file")
is_last_call :: proc(c: ^Check, stmt: ^ast.Stmt) -> bool {
	expr, is_expr := stmt.derived.(^ast.Expr_Stmt)
	if !is_expr {
		return false
	}
	call, is_call := ast.unparen_expr(expr.expr).derived.(^ast.Call_Expr)
	if !is_call {
		return false
	}
	callee, known := callee_of(c, call)
	return known && never_returns(c, callee)
}

// Whether `stmt` may leave the list it stands in, or do something more than once.
@(private = "file")
may_turn :: proc(stmt: ^ast.Stmt) -> bool {
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		#partial switch _ in node.derived {
		case ^ast.Return_Stmt, ^ast.Branch_Stmt, ^ast.Or_Return_Expr, ^ast.Or_Branch_Expr, ^ast.For_Stmt,
		     ^ast.Range_Stmt, ^ast.Unroll_Range_Stmt:
			(^bool)(v.data)^ = true
			return nil
		}
		return v
	}
	turns := false
	visitor := ast.Visitor{visit, &turns}
	ast.walk(&visitor, stmt)
	return turns
}
