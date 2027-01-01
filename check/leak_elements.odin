/*
Part of `leak`: a list or map that is deleted in the procedure that filled it with new memory, where nothing frees what
was in it. `delete(names)` frees the list, not the strings.

A value counts where it is made in the call, `append(&names, fmt.aprintf("n%d", i))`, in a field of a literal there, or
in a variable that goes nowhere else. The list must be a local variable, and every other use of it, and of the variable
of a loop over it, must be known to take nothing out: a length, a comparison, a number read from it, a call that only
borrows. Any other use, such as a call to a procedure that may free the elements, ends the check for that list.

`main` is checked too: the program that deletes its list means to free what it made.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

@(private = "file")
Use_Kind :: enum {
	Harmless,
	Deleted,
	Put, // into the list or map `other`
	Walked, // by a loop with the variable `other`
	Unknown,
}

@(private = "file")
Holder_Use :: struct {
	entity: i32,
	kind:   Use_Kind,
	other:  i32,
	at:     ^ast.Node,
}

// New memory that goes into the list or map `holder`.
@(private = "file")
New_Element :: struct {
	holder: i32,
	value:  ^ast.Expr,
}

@(private = "file")
Holder_Walk :: struct {
	c:      ^Check,
	survey: ^Leak_Survey,
	above:  [dynamic]^ast.Node,
	uses:   [dynamic]Holder_Use,
	puts:   [dynamic]New_Element,
	locals: map[i32]string, // lists and maps declared in the procedure
	made:   map[i32]bool, // variables declared with new memory
}

leak_elements :: proc(c: ^Check, survey: ^Leak_Survey, lit: ^ast.Proc_Lit) {
	if len(survey.releases) == 0 {
		return
	}
	walk := Holder_Walk {
		c      = c,
		survey = survey,
	}
	defer {
		delete(walk.above)
		delete(walk.uses)
		delete(walk.puts)
		delete(walk.locals)
		delete(walk.made)
	}
	visitor := ast.Visitor {
		visit = visit_holders,
		data  = &walk,
	}
	ast.walk(&visitor, lit.body)
	reported: map[i32]bool
	defer delete(reported)
	for put in walk.puts {
		name := walk.locals[put.holder] or_continue
		if put.holder in reported || !put_is_new(&walk, put) || !only_deleted(&walk, put.holder) {
			continue
		}
		reported[put.holder] = true
		report(
			c,
			put.value.pos,
			"`delete(%s)` frees `%s` and not the memory put in it here: free each element first",
			name,
			name,
		)
	}
}

@(private = "file")
visit_holders :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	walk := (^Holder_Walk)(v.data)
	if node == nil {
		pop(&walk.above)
		return nil
	}
	#partial switch n in node.derived {
	case ^ast.Ident:
		note_use(walk, n)
	case ^ast.Value_Decl:
		note_declared(walk, n)
	case ^ast.Call_Expr:
		if is_append(walk.c, n) && len(n.args) > 1 {
			if holder, ok := holder_of(walk, n.args[0]); ok {
				for value in n.args[1:] {
					note_put(walk, holder, value)
				}
			}
		}
	case ^ast.Assign_Stmt:
		note_map_writes(walk, n)
	}
	append(&walk.above, node)
	return v
}

@(private = "file")
is_append :: proc(c: ^Check, call: ^ast.Call_Expr) -> bool {
	callee, ok := callee_of(c, call)
	return ok && leak_builtin(c, callee) && strings.has_prefix(callee.called, "append")
}

// The variable in `xs` or `&xs`.
@(private = "file")
holder_of :: proc(walk: ^Holder_Walk, expr: ^ast.Expr) -> (entity: i32, ok: bool) {
	at := ast.unparen_expr(expr)
	if address, is_address := at.derived.(^ast.Unary_Expr); is_address && address.op.kind == .And {
		at = ast.unparen_expr(address.expr)
	}
	_ = at.derived.(^ast.Ident) or_return
	place := place_of(walk.c, at) or_return
	return place.entity, true
}

@(private = "file")
note_declared :: proc(walk: ^Holder_Walk, n: ^ast.Value_Decl) {
	for name, i in n.names {
		place := place_of(walk.c, name) or_continue
		type := type_of(walk.c, name)
		if strings.has_prefix(type, "[dynamic]") || strings.has_prefix(type, "map[") {
			walk.locals[place.entity] = text_of(walk.c, name)
		}
		if i < len(n.values) {
			_, _, is_new := leak_made(walk.c, walk.survey, n.values[i])
			walk.made[place.entity] = is_new
		}
	}
}

// `m[key] = value`: both the key and the value may be new.
@(private = "file")
note_map_writes :: proc(walk: ^Holder_Walk, n: ^ast.Assign_Stmt) {
	for target, i in n.lhs {
		element := ast.unparen_expr(target).derived.(^ast.Index_Expr) or_continue
		if !strings.has_prefix(type_of(walk.c, element.expr), "map[") {
			continue
		}
		holder := holder_of(walk, element.expr) or_continue
		note_put(walk, holder, element.index)
		if len(n.lhs) == len(n.rhs) {
			note_put(walk, holder, n.rhs[i])
		}
	}
}

@(private = "file")
note_put :: proc(walk: ^Holder_Walk, holder: i32, value: ^ast.Expr) {
	literal, is_literal := ast.unparen_expr(value).derived.(^ast.Comp_Lit)
	if !is_literal {
		append(&walk.puts, New_Element{holder, value})
		return
	}
	for elem in literal.elems {
		field, named := elem.derived.(^ast.Field_Value)
		append(&walk.puts, New_Element{holder, named ? field.value : elem})
	}
}

@(private = "file")
put_is_new :: proc(walk: ^Holder_Walk, put: New_Element) -> bool {
	if _, _, is_new := leak_made(walk.c, walk.survey, put.value); is_new {
		return true
	}
	entity, ok := holder_of(walk, put.value)
	if !ok || !walk.made[entity] {
		return false
	}
	puts := 0
	for use in walk.uses {
		if use.entity != entity {
			continue
		}
		switch use.kind {
		case .Unknown, .Walked:
			return false
		case .Deleted:
			// Right on a path that leaves before the value is put in the list.
			at := use.at.pos.offset
			if at > put.value.pos.offset || leak_in_any(walk.survey.deferred[:], at) {
				return false
			}
		case .Put:
			if use.other != put.holder {
				return false
			}
		case .Harmless:
		}
		puts += int(use.kind == .Put)
	}
	return puts == 1
}

// The list is deleted, and no use of it can free an element or hand one on.
@(private = "file")
only_deleted :: proc(walk: ^Holder_Walk, holder: i32) -> bool {
	deleted := false
	for use in walk.uses {
		if use.entity != holder {
			continue
		}
		switch use.kind {
		case .Unknown, .Put:
			return false
		case .Deleted:
			deleted = true
		case .Walked:
			for inner in walk.uses {
				if inner.entity == use.other && inner.kind != .Harmless {
					return false
				}
			}
		case .Harmless:
		}
	}
	return deleted
}

// --- what one mention of a variable does ---

@(private = "file")
note_use :: proc(walk: ^Holder_Walk, ident: ^ast.Ident) {
	place, ok := place_of(walk.c, ident)
	if !ok || leak_is_plain(type_of(walk.c, ident)) {
		return
	}
	// `node` grows from the variable to the whole value it is part of, as in `names[i].first`.
	node: ^ast.Node = ident
	part, literal := false, false
	climb: #reverse for above in walk.above {
		#partial switch n in above.derived {
		case ^ast.Paren_Expr:
		case ^ast.Unary_Expr:
			if n.op.kind != .And {
				append(&walk.uses, Holder_Use{place.entity, .Harmless, 0, ident})
				return
			}
		case ^ast.Comp_Lit:
			literal = true
		case ^ast.Field_Value:
			if n.value != node {
				return
			}
		case ^ast.Selector_Expr:
			if n.expr != node {
				return
			}
			part = true
		case ^ast.Index_Expr:
			if n.expr != node {
				break climb
			}
			part = true
		case ^ast.Slice_Expr:
			if n.expr != node {
				break climb
			}
		case:
			break climb
		}
		node = above
	}
	use := Holder_Use{place.entity, .Unknown, 0, ident}
	if above := above_of(walk, node); above != nil {
		use.kind, use.other = use_in(walk, above, node, part, literal)
	}
	append(&walk.uses, use)
}

@(private = "file")
above_of :: proc(walk: ^Holder_Walk, node: ^ast.Node) -> ^ast.Node {
	for above, i in walk.above {
		if above == node {
			return i > 0 ? walk.above[i - 1] : nil
		}
	}
	return len(walk.above) > 0 ? walk.above[len(walk.above) - 1] : nil
}

// What `above` does with `node`. `part`: it is an element or a field of the variable. `literal`: a literal that holds it.
@(private = "file")
use_in :: proc(
	walk: ^Holder_Walk,
	above, node: ^ast.Node,
	part, literal: bool,
) -> (
	kind: Use_Kind,
	other: i32,
) {
	#partial switch n in above.derived {
	case ^ast.Binary_Expr:
		return .Harmless, 0
	case ^ast.Call_Expr:
		return use_in_call(walk, n, node, part, literal)
	case ^ast.Value_Decl:
		for name in n.names {
			if name == node {
				return .Harmless, 0
			}
		}
	case ^ast.Range_Stmt:
		if n.expr != node {
			return .Harmless, 0 // the variable of the loop
		}
		return use_in_loop(walk, n, part)
	case ^ast.Assign_Stmt:
		for target, i in n.lhs {
			element, is_element := target.derived.(^ast.Index_Expr)
			if !is_element || !strings.has_prefix(type_of(walk.c, element.expr), "map[") {
				continue
			}
			if target == node {
				return .Harmless, 0 // `note_map_writes` has what goes in
			}
			if holder, ok := holder_of(walk, element.expr);
			   ok && !part && len(n.lhs) == len(n.rhs) && n.rhs[i] == node {
				return .Put, holder
			}
		}
	}
	expr, is_expr := node.derived.(^ast.Selector_Expr)
	if is_expr && leak_is_plain(type_of(walk.c, expr)) {
		return .Harmless, 0
	}
	return .Unknown, 0
}

@(private = "file")
use_in_loop :: proc(
	walk: ^Holder_Walk,
	loop: ^ast.Range_Stmt,
	part: bool,
) -> (
	kind: Use_Kind,
	other: i32,
) {
	if part {
		return .Unknown, 0
	}
	kind = .Harmless
	for val in loop.vals {
		entity := holder_of(walk, val) or_continue
		if leak_is_plain(type_of(walk.c, val)) {
			continue
		}
		if kind == .Walked {
			return .Unknown, 0 // both the key and the value of a map may be memory
		}
		kind, other = .Walked, entity
	}
	return
}

@(private = "file")
use_in_call :: proc(
	walk: ^Holder_Walk,
	call: ^ast.Call_Expr,
	node: ^ast.Node,
	part, literal: bool,
) -> (
	kind: Use_Kind,
	other: i32,
) {
	callee, ok := callee_of(walk.c, call)
	if !ok || len(call.args) == 0 {
		return .Unknown, 0
	}
	first := call.args[0] == node
	if leak_builtin(walk.c, callee) {
		switch callee.called {
		case "len", "cap":
			return .Harmless, 0
		case "reserve", "clear", "shrink":
			return first && !part ? .Harmless : .Unknown, 0
		case "delete":
			return first && !part ? .Deleted : .Unknown, 0
		}
		if !is_append(walk.c, call) || part {
			return .Unknown, 0
		}
		if first {
			return .Harmless, 0
		}
		holder, known := holder_of(walk, call.args[0])
		return known ? .Put : .Unknown, holder
	}
	// A copy of the list has the same elements.
	if literal || callee.pkg == "slice" || !leak_borrows(callee, false) {
		return .Unknown, 0
	}
	return .Harmless, 0
}
