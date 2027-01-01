/*
Part of the rule `values`: a value read out of JSON or CBOR that is asserted to be of some type, with nothing to take
care of the case where it is not.

	hp := value.(json.Object)["hp"].(json.Float) // stops the program if `hp` is a text, or missing

Whoever wrote the file picks the type. One report a procedure, at the first: the others have the same cure. Left alone
are an assertion with a second result or an `or_else` and the like, a value that the procedure asks the type of
elsewhere, and test files.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

@(private = "file")
Shape_Run :: struct {
	c:       ^Check,
	nodes:   [dynamic]^ast.Node, // the way down to the node being visited
	assumed: [dynamic]^ast.Type_Assertion,
	asked:   map[string]bool, // values whose type is asked for, as written
}

assumed_shape :: proc(c: ^Check, lit: ^ast.Proc_Lit) {
	if strings.has_suffix(c.file.fullpath, "_test.odin") {
		return
	}
	run := Shape_Run {
		c = c,
	}
	v := ast.Visitor{shape_visit, &run}
	ast.walk(&v, lit.body)
	for assertion in run.assumed {
		value := text_of(c, assertion.expr)
		if value in run.asked {
			continue
		}
		report(
			c,
			assertion.pos,
			"whoever wrote the data picks what `%s` is, and the program stops here if it is no `%s`: take the second result, `x, ok := ...`, or use `or_return`",
			value,
			text_of(c, assertion.type),
		)
		return
	}
}

@(private = "file")
shape_visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	run := (^Shape_Run)(v.data)
	if node == nil {
		pop(&run.nodes)
		return nil
	}
	#partial switch n in node.derived {
	case ^ast.Proc_Lit:
		return nil
	case ^ast.Type_Switch_Stmt:
		if tag, ok := n.tag.derived.(^ast.Assign_Stmt); ok && len(tag.rhs) == 1 {
			run.asked[text_of(run.c, tag.rhs[0])] = true
		}
	case ^ast.Type_Assertion:
		if !is_data_type(run.c, n.type) {
			break
		}
		if is_answered(run) {
			run.asked[text_of(run.c, n.expr)] = true
		} else {
			append(&run.assumed, n)
		}
	}
	append(&run.nodes, node)
	return v
}

@(private = "file")
is_data_type :: proc(c: ^Check, type: ^ast.Expr) -> bool {
	if type == nil {
		return false
	}
	name := text_of(c, type)
	return strings.has_prefix(name, "json.") || strings.has_prefix(name, "cbor.")
}

// Whether the assertion being visited says how it went to someone: a second result, or an `or_` form.
@(private = "file")
is_answered :: proc(run: ^Shape_Run) -> bool {
	#reverse for node in run.nodes {
		#partial switch n in node.derived {
		case ^ast.Paren_Expr:
			continue
		case ^ast.Or_Else_Expr, ^ast.Or_Return_Expr, ^ast.Or_Branch_Expr:
			return true
		case ^ast.Value_Decl:
			return len(n.names) == 2 && len(n.values) == 1
		case ^ast.Assign_Stmt:
			return len(n.lhs) == 2 && len(n.rhs) == 1
		}
		return false
	}
	return false
}
