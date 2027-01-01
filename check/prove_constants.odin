package odin_lint

import "core:fmt"
import "core:odin/ast"
import "core:strings"

/*
Procedures with constant parameters: `proc($N: int, $UP: bool, x: int)`.

The compiler makes one procedure of it for each set of constants, but tells of all of them at once: the types that it gives
for the names inside are those of the last one. The prover takes the constants for ordinary parameters and proves the
procedure for every value they can have, which holds for each of those that are made. That is right only where a constant
is nothing but a number: no type may depend on it, and no calculation with it may be one that the compiler does in another
way than the program would. So each place where its name stands must be one of those listed here.

A `when` in such a procedure is an `if`: what one of them leaves out, another has.
*/

Numbers :: struct {
	c:     ^Check,
	names: [dynamic]string, // of the constants
	above: [dynamic]^ast.Node, // what the walk is in, outermost first
	why:   string, // why it cannot be proved, "" if it can
	lit:   ^ast.Proc_Lit,
}

// Finds the procedures with constant parameters.
collect_numbers :: proc(all: ^Prove, c: ^Check) {
	for p in c.procs {
		names, why, only := takes_constants(all, c, p.lit)
		if only || p.lit.type.generic {
			append(&c.every_branch, [2]int{p.lit.pos.offset, p.lit.end.offset})
		}
		if !only {
			continue
		}
		all.constant_heads[p.lit] = why
		if why == "" {
			for index in names {
				all.numbers[index] = true
			}
		}
	}
}

// Whether this name is that of a constant here, and not that of a constant parameter.
is_constant_entity :: proc(all: ^Prove, c: ^Check, index: i32) -> bool {
	e, known := entity(c, index)
	return known && e.kind == .Constant && index not_in all.numbers
}

// Whether this stands in a generic procedure. What a `when` leaves out of one that is made of it, another may have.
has_every_branch :: proc(c: ^Check, node: ^ast.Node) -> bool {
	for range in c.every_branch {
		if range[0] <= node.pos.offset && node.pos.offset < range[1] {
			return true
		}
	}
	return false
}

// Whether every `$` in the head of this procedure is that of a constant. Then `why` says what keeps it from being proved
// for all of them, if anything does.
takes_constants :: proc(all: ^Prove, c: ^Check, lit: ^ast.Proc_Lit) -> (names: []i32, why: string, only: bool) {
	if lit.body == nil || lit.type.params == nil || len(lit.where_clauses) > 0 {
		return
	}
	k := Numbers{c = c, lit = lit}
	entities: [dynamic]i32
	for field in lit.type.params.list {
		if has_poly(field.type != nil ? field.type : field) {
			return
		}
		for name in field.names {
			poly := name.derived.(^ast.Poly_Type) or_continue
			if poly.type == nil || poly.specialization != nil {
				return
			}
			index := entity_at(c, poly.type.pos.offset)
			if e, known := entity(c, index); !known || e.kind != .Constant {
				return
			}
			#partial switch ptype_of(&all.types, entity_type(c, index)).kind {
			case .Int, .Bool, .Enum:
			case:
				// The compiler keeps a fraction exact where the program would round it.
				no_number(&k, "is generic, and `%s` is no whole number, `bool` or `enum`", poly.type.name)
			}
			append(&k.names, poly.type.name)
			append(&entities, index)
		}
	}
	if len(k.names) == 0 || lit.type.results != nil && has_poly(lit.type.results) {
		return
	}
	visit := ast.Visitor{visit_numbers, &k}
	for field in lit.type.params.list {
		for part in ([]^ast.Expr{field.type, field.default_value}) {
			if part != nil {
				ast.walk(&visit, part)
			}
		}
	}
	if lit.type.results != nil {
		ast.walk(&visit, lit.type.results)
	}
	if has_names(c, lit.body, false) && !has_names(c, lit.body, true) {
		no_number(&k, "is generic, and nothing calls it, so the compiler does not say what is in it")
	}
	if k.why == "" {
		ast.walk(&visit, lit.body)
	}
	return entities[:], k.why, true
}

@(private = "file")
has_poly :: proc(node: ^ast.Node) -> bool {
	found := false
	visit := ast.Visitor {
		visit = proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
			if node == nil {
				return nil
			}
			if _, is_poly := node.derived.(^ast.Poly_Type); is_poly {
				(^bool)(v.data)^ = true
			}
			return v
		},
		data = &found,
	}
	ast.walk(&visit, node)
	return found
}

@(private = "file")
visit_numbers :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	k := (^Numbers)(v.data)
	if node == nil {
		pop(&k.above)
		return nil
	}
	#partial switch n in node.derived {
	case ^ast.Ident:
		for name in k.names {
			if name == n.name {
				look_at_use(k, n)
			}
		}
		return nil
	case ^ast.When_Stmt:
		look_at_when(k, n)
	}
	append(&k.above, node)
	return v
}

@(private = "file")
no_number :: proc(k: ^Numbers, format: string, args: ..any) {
	if k.why == "" {
		k.why = fmt.aprintf(format, ..args)
	}
}

@(private = "file")
look_at_use :: proc(k: ^Numbers, use: ^ast.Ident) {
	node: ^ast.Node = use
	if len(k.above) == 0 {
		no_number(k, "is generic: a type in its head depends on `%s`", use.name)
		return
	}
	#reverse for above in k.above {
		if !is_number_in(k, above, node) {
			no_number(k, "is generic, and the prover does not know what `%s` makes of `%s`", short_source(k.c, above), use.name)
			return
		}
		node = above
	}
}

@(private = "file")
short_source :: proc(c: ^Check, node: ^ast.Node) -> string {
	text := text_of(c, node)
	if end := strings.index_byte(text, '\n'); end >= 0 {
		text = text[:end]
	}
	return len(text) > 60 ? fmt.aprintf("%s...", text[:60]) : text
}

// Whether `part`, which has a constant in it, is only a number to what it stands in, or no value at all.
@(private = "file")
is_number_in :: proc(k: ^Numbers, above, part: ^ast.Node) -> bool {
	#partial switch n in above.derived {
	case ^ast.Block_Stmt, ^ast.Expr_Stmt, ^ast.If_Stmt, ^ast.When_Stmt, ^ast.For_Stmt, ^ast.Range_Stmt, ^ast.Switch_Stmt,
	     ^ast.Case_Clause, ^ast.Return_Stmt, ^ast.Assign_Stmt, ^ast.Defer_Stmt, ^ast.Paren_Expr, ^ast.Unary_Expr,
	     ^ast.Ternary_If_Expr, ^ast.Index_Expr, ^ast.Slice_Expr, ^ast.Selector_Expr, ^ast.Deref_Expr, ^ast.Or_Else_Expr,
	     ^ast.Or_Return_Expr, ^ast.Or_Branch_Expr:
		return true
	case ^ast.Value_Decl:
		// The value of a constant is that of the last procedure made, and a static variable is another in each of them.
		return n.is_mutable && len(n.attributes) == 0 && (n.type == nil || rawptr(n.type) != rawptr(part))
	case ^ast.Field_Value:
		return rawptr(n.value) == rawptr(part)
	case ^ast.Comp_Lit:
		return n.type == nil || rawptr(n.type) != rawptr(part)
	case ^ast.Binary_Expr:
		// `1 << N` has as many bits as it needs when the compiler works it out.
		shifts := n.op.kind == .Shl || n.op.kind == .Shr
		return !shifts || rawptr(n.right) != rawptr(part) || has_type(k.c, n.left)
	case ^ast.Type_Cast:
		return n.tok.kind == .Cast && rawptr(n.expr) == rawptr(part) && is_integer_name(text_of(k.c, n.type))
	case ^ast.Call_Expr:
		if is_static_assert(n) {
			return true
		}
		if rawptr(n.expr) == rawptr(part) {
			return false
		}
		if is_cast(k.c, n) {
			return is_integer_name(text_of(k.c, n.expr)) // a float that the compiler works out is rounded once
		}
		callee, known := callee_of(k.c, n)
		// The type of what another generic procedure gives may depend on the constant. One of this package is looked at.
		return known && (!strings.contains_rune(callee.type, '$') || callee.pkg == k.c.file.pkg_name)
	}
	return false
}

// Whether something in this expression has a type of its own, so that it is no number without one.
@(private = "file")
has_type :: proc(c: ^Check, e: ^ast.Expr) -> bool {
	#partial switch n in e.derived {
	case ^ast.Paren_Expr:
		return has_type(c, n.expr)
	case ^ast.Binary_Expr:
		return has_type(c, n.left) || has_type(c, n.right)
	case ^ast.Unary_Expr:
		return has_type(c, n.expr)
	case ^ast.Ident:
		e, known := entity(c, entity_at(c, n.pos.offset))
		return known && (e.kind == .Variable || e.kind == .Parameter)
	case ^ast.Type_Cast:
		return true
	case ^ast.Call_Expr:
		return is_cast(c, n)
	case ^ast.Index_Expr, ^ast.Deref_Expr:
		return true
	}
	return false
}

// A `when` opens no scope: what stands directly in its branch belongs to what the `when` stands in.
@(private = "file")
look_at_when :: proc(k: ^Numbers, n: ^ast.When_Stmt) {
	for branch in ([]^ast.Stmt{n.body, n.else_stmt}) {
		if branch == nil {
			continue
		}
		if has_names(k.c, branch, false) && !has_names(k.c, branch, true) {
			no_number(k, "is generic, and nothing calls it with constants that take the `when` on line %d this way", n.pos.line)
		}
		block := branch.derived.(^ast.Block_Stmt) or_continue
		for stmt in block.stmts {
			#partial switch s in stmt.derived {
			case ^ast.Defer_Stmt, ^ast.Using_Stmt:
				no_number(k, "is generic, and has `%s` in a `when`", short_source(k.c, stmt))
			case ^ast.Value_Decl:
				for name in s.names {
					if s.is_using || is_named_after(k.lit.body, text_of(k.c, name), n.end.offset) {
						no_number(k, "is generic, and uses `%s` after the `when` that declares it", text_of(k.c, name))
					}
				}
			}
		}
	}
}

// Whether there is a name in this, or one of which the compiler says what it is.
@(private = "file")
has_names :: proc(c: ^Check, node: ^ast.Node, known: bool) -> bool {
	Search :: struct {
		c:            ^Check,
		known, found: bool,
	}
	s := Search{c, known, false}
	visit := ast.Visitor {
		visit = proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
			if node == nil {
				return nil
			}
			s := (^Search)(v.data)
			if ident, is_ident := node.derived.(^ast.Ident); is_ident {
				s.found ||= !s.known || entity_at(s.c, ident.pos.offset) >= 0
			}
			return v
		},
		data = &s,
	}
	ast.walk(&visit, node)
	return s.found
}

@(private = "file")
is_named_after :: proc(body: ^ast.Node, name: string, offset: int) -> bool {
	Search :: struct {
		name:   string,
		offset: int,
		found:  bool,
	}
	s := Search{name, offset, false}
	visit := ast.Visitor {
		visit = proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
			if node == nil {
				return nil
			}
			s := (^Search)(v.data)
			if ident, is_ident := node.derived.(^ast.Ident); is_ident {
				s.found ||= ident.name == s.name && ident.pos.offset >= s.offset
			}
			return v
		},
		data = &s,
	}
	ast.walk(&visit, body)
	return s.found
}
