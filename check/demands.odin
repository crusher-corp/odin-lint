/*
What a procedure demands of a value, for the rule `values`: that a list has an item, that its length is no zero, that a
union holds a type.

`certain_nodes` finds what runs whenever the statements run: nothing inside an `if`, a loop or the right side of `&&`, and
nothing after a statement that can leave. So a demand on a parameter is one that each call has to meet.
*/
package odin_lint

import "core:odin/ast"

Demand_Kind :: enum {
	Item, // `xs[i]`
	Length, // `n / len(xs)`
	Variant, // `u.(T)` without the second result
}

Demand :: struct {
	kind:       Demand_Kind,
	of:         ^ast.Expr,
	type:       string, // Variant: what it is asserted to be, "?" for `u.?`
	c:          ^Check, // the file it stands in
	param:      int, // the position of `of`, when it is a parameter
	param_type: string,
}

@(private = "file")
Scan :: struct {
	c:       ^Check,
	nodes:   [dynamic]^ast.Node,
	checked: map[rawptr]bool, // type assertions whose second result says whether they hold
	all:     bool, // not only what certainly runs
	left:    bool, // what follows may not run
	results: int, // how many results the procedure has
}

@(private = "file")
the_demands: map[i32][]Demand

// Every demand in the procedure.
demands_in :: proc(c: ^Check, lit: ^ast.Proc_Lit) -> []Demand {
	return demands_of(c, scan(c, lit.body, true, result_count(lit)))
}

// The demands that every call of a procedure of the package has to meet.
demands_on_params :: proc(c: ^Check, index: i32) -> []Demand {
	if known, has := the_demands[index]; has {
		return known
	}
	found: [dynamic]Demand
	home, is_known := home_of(c, index)
	if is_known &&
	   !(.No_Bounds_Check in home.lit.tags) &&
	   home.lit.body != nil &&
	   home.lit.type.params != nil {
		for demand in demands_of(
			home.c,
			scan(home.c, home.lit.body, false, result_count(home.lit)),
		) {
			place := place_of(home.c, demand.of) or_continue
			param := param_position(home, place) or_continue
			type := entity_type(home.c, place.entity)
			if type == "any" || demand.kind != .Variant && !is_list(type) {
				continue
			}
			on_param := demand
			on_param.param, on_param.param_type = param, type
			append(&found, on_param)
		}
	}
	the_demands[index] = found[:]
	return found[:]
}

@(private = "file")
param_position :: proc(home: Home, place: Place) -> (position: int, ok: bool) {
	if place.path != "" {
		return
	}
	for field in home.lit.type.params.list {
		for name in field.names {
			if entity_at(home.c, name.pos.offset) == place.entity {
				return position, true
			}
			position += 1
		}
	}
	return
}

// The nodes that run whenever the body of a loop or procedure runs.
certain_nodes :: proc(c: ^Check, body: ^ast.Stmt) -> []^ast.Node {
	return scan(c, body, false)
}

@(private = "file")
demands_of :: proc(c: ^Check, nodes: []^ast.Node) -> []Demand {
	found: [dynamic]Demand
	for node in nodes {
		demand := Demand {
			c = c,
		}
		#partial switch n in node.derived {
		case ^ast.Index_Expr:
			demand.kind, demand.of = .Item, n.expr
		case ^ast.Binary_Expr:
			#partial switch n.op.kind {
			case .Quo, .Mod, .Mod_Mod:
				demand.kind, demand.of = .Length, length_of(c, n.right) or_continue
			case:
				continue
			}
		case ^ast.Assign_Stmt:
			#partial switch n.op.kind {
			case .Quo_Eq, .Mod_Eq, .Mod_Mod_Eq:
				demand.kind, demand.of = .Length, length_of(c, n.rhs[0]) or_continue
			case:
				continue
			}
		case ^ast.Type_Assertion:
			if type_of(c, n.expr) == "any" {
				continue
			}
			demand.kind, demand.of, demand.type = .Variant, n.expr, text_of(c, n.type)
		case:
			continue
		}
		demand.of = ast.unparen_expr(demand.of)
		append(&found, demand)
	}
	return found[:]
}

// `len(xs)` gives `xs`.
length_of :: proc(c: ^Check, expr: ^ast.Expr) -> (list: ^ast.Expr, ok: bool) {
	call := ast.unparen_expr(expr).derived.(^ast.Call_Expr) or_return
	callee := callee_of(c, call) or_return
	if callee.called != "len" || len(call.args) != 1 || entity(c, callee.entity).kind != .Builtin {
		return
	}
	return ast.unparen_expr(call.args[0]), true
}

@(private = "file")
scan :: proc(c: ^Check, body: ^ast.Stmt, all: bool, results := 0) -> []^ast.Node {
	s := Scan {
		results = results,
		c       = c,
		all     = all,
	}
	v := ast.Visitor{scan_node, &s}
	ast.walk(&v, body)
	return s.nodes[:]
}

@(private = "file")
scan_node :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	s := (^Scan)(v.data)
	if node == nil || s.left || .No_Bounds_Check in node.state_flags {
		return nil
	}
	if _, is_proc := node.derived.(^ast.Proc_Lit); is_proc {
		return nil
	}
	note_checked(s, node)
	if s.all {
		note_node(s, node)
		return v
	}
	parts, is_split := certain_parts(node)
	if !is_split {
		note_node(s, node)
		return v
	}
	for part in parts {
		if part != nil {
			ast.walk(v, part)
		}
	}
	s.left ||= can_leave(s.c, node)
	return nil
}

@(private = "file")
note_node :: proc(s: ^Scan, node: ^ast.Node) {
	#partial switch n in node.derived {
	case ^ast.Index_Expr, ^ast.Binary_Expr, ^ast.Assign_Stmt, ^ast.Call_Expr:
		append(&s.nodes, node)
	case ^ast.Type_Assertion:
		if !(rawptr(n) in s.checked) {
			append(&s.nodes, node)
		}
	}
}

// What runs in any case of a node that does not run all its parts, or after which the next may not run.
@(private = "file")
certain_parts :: proc(node: ^ast.Node) -> (parts: [2]^ast.Node, ok: bool) {
	#partial switch n in node.derived {
	case ^ast.If_Stmt:
		return {n.init, n.cond}, true
	case ^ast.For_Stmt:
		return {n.init, n.cond}, true
	case ^ast.Range_Stmt:
		return {n.expr, nil}, true
	case ^ast.Switch_Stmt:
		return {n.init, n.cond}, true
	case ^ast.Type_Switch_Stmt,
	     ^ast.When_Stmt,
	     ^ast.Unroll_Range_Stmt,
	     ^ast.Defer_Stmt,
	     ^ast.Branch_Stmt:
		return {}, true
	case ^ast.Return_Stmt:
		for result, i in n.results {
			if i < len(parts) {
				parts[i] = result
			}
		}
		return parts, true
	case ^ast.Ternary_If_Expr:
		return {n.cond, nil}, true
	case ^ast.Ternary_When_Expr:
		return {}, true
	case ^ast.Or_Else_Expr:
		return {n.x, nil}, true
	case ^ast.Or_Return_Expr:
		return {n.expr, nil}, true
	case ^ast.Or_Branch_Expr:
		return {n.expr, nil}, true
	case ^ast.Binary_Expr:
		if n.op.kind == .Cmp_And || n.op.kind == .Cmp_Or {
			return {n.left, nil}, true
		}
	}
	return
}

// Remembers the assertions that cannot fail: `v, ok := u.(T)`, `u.(T) or_else x` and the like.
@(private = "file")
note_checked :: proc(s: ^Scan, node: ^ast.Node) {
	value: ^ast.Expr
	#partial switch n in node.derived {
	case ^ast.Value_Decl:
		if len(n.names) == 2 && len(n.values) == 1 {
			value = n.values[0]
		}
	case ^ast.Assign_Stmt:
		if len(n.lhs) == 2 && len(n.rhs) == 1 {
			value = n.rhs[0]
		}
	case ^ast.Or_Else_Expr:
		value = n.x
	case ^ast.Or_Return_Expr:
		value = n.expr
	case ^ast.Or_Branch_Expr:
		value = n.expr
	case ^ast.Return_Stmt:
		if len(n.results) == 1 && s.results == 2 {
			value = n.results[0]
		}
	}
	if value == nil {
		return
	}
	if assertion, ok := ast.unparen_expr(value).derived.(^ast.Type_Assertion); ok {
		s.checked[assertion] = true
	}
}

@(private = "file")
Leaving :: struct {
	c:      ^Check,
	inside: int, // the end of the loops entered so far: a plain `break` before it stays inside
	found:  bool,
}

// Whether the program can go elsewhere from inside this node than to what follows it.
@(private = "file")
can_leave :: proc(c: ^Check, node: ^ast.Node) -> bool {
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		l := (^Leaving)(v.data)
		if node == nil || l.found {
			return nil
		}
		#partial switch n in node.derived {
		case ^ast.Proc_Lit:
			return nil
		case ^ast.For_Stmt, ^ast.Range_Stmt, ^ast.Unroll_Range_Stmt:
			l.inside = max(l.inside, node.end.offset)
		case ^ast.Return_Stmt, ^ast.Or_Return_Expr:
			l.found = true
		case ^ast.Branch_Stmt:
			l.found = n.label != nil || n.tok.kind != .Fallthrough && node.pos.offset >= l.inside
		case ^ast.Or_Branch_Expr:
			l.found = n.label != nil || node.pos.offset >= l.inside
		case ^ast.Call_Expr:
			callee, known := callee_of(l.c, n)
			l.found = known && never_returns(l.c, callee)
		}
		return v
	}
	l := Leaving {
		c = c,
	}
	v := ast.Visitor{visit, &l}
	ast.walk(&v, node)
	return l.found
}

@(private = "file")
result_count :: proc(lit: ^ast.Proc_Lit) -> (count: int) {
	if lit.type.results == nil {
		return 0
	}
	for field in lit.type.results.list {
		count += max(len(field.names), 1)
	}
	return
}
