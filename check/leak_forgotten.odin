/*
Part of `leak`: a procedure that destroys a struct and forgets one of its fields.

	mesh_destroy :: proc(m: ^Mesh) {delete(m.verts)} // `faces` was made as well

A field is reported when the package puts new memory of the default allocator in it, and nothing in the package frees it,
hands it on, or gives it any other value. So one `delete(m.faces)` anywhere, one `faces := m.faces`, or one literal text in
the field is enough to leave it alone. The procedure must say by its name that it ends this struct (`area_free` of a
`Bench` ends a part of it), be the only one, free at least one other field itself, and not hand the whole struct on.
*/
package odin_lint

import "core:odin/ast"
import "core:path/filepath"
import "core:strings"

// A field of a struct of this package, as "Mesh.faces".
@(private = "file")
Field_Story :: struct {
	c:       ^Check, // of the file where memory is put in it, nil if none is
	at:      ^ast.Node,
	settled: bool, // freed, handed on, or not always new memory
}

@(private = "file")
Ending :: struct {
	c:     ^Check,
	name:  string,
	at:    int,
	type:  string, // the struct
	freed: string, // a field it frees
}

// A field set from a local variable: it counts as new memory if the variable is.
@(private = "file")
From_Variable :: struct {
	key:    string,
	entity: i32,
	at:     ^ast.Node,
}

@(private = "file")
Forgotten_Walk :: struct {
	c:        ^Check,
	lit:      ^ast.Proc_Lit,
	above:    [dynamic]^ast.Node,
	made:     map[string]^ast.Node, // fields this procedure puts new memory in
	from:     [dynamic]From_Variable,
	new_vars: map[i32]bool,
	freed:    map[i32]bool, // variables that are freed here
	swaps:    bool, // it sets `context`
}

@(private = "file")
the_stories: struct {
	read:    bool,
	fields:  map[string]Field_Story,
	bare:    map[string]bool, // fields named without their struct, by `using`
	endings: [dynamic]Ending,
	ends:    map[string]int, // how many of them each struct has
}

leak_forgotten :: proc(c: ^Check) {
	if !the_stories.read {
		the_stories.read = true
		for home in all_homes(c) {
			read_stories(home)
		}
		for home in all_homes(c) {
			read_ending(home)
		}
	}
	for ending in the_stories.endings {
		if ending.c.file.fullpath != c.file.fullpath || the_stories.ends[ending.type] != 1 {
			continue
		}
		for field in fields_of_type(c, ending.type) {
			story := the_stories.fields[field_key(ending.type, field)]
			if story.c == nil || story.settled || the_stories.bare[field] {
				continue
			}
			report(
				c,
				pos_at(c, ending.at),
				"`%s` frees `%s` and not `%s`, which gets new memory at %s:%d and is freed nowhere in this package",
				ending.name,
				ending.freed,
				field,
				filepath.base(story.c.file.fullpath),
				story.at.pos.line,
			)
		}
	}
}

@(private = "file")
field_key :: proc(type, field: string) -> string {
	return strings.concatenate({type, ".", field})
}

// The struct of this package that `expr` is, or points to.
@(private = "file")
struct_of :: proc(c: ^Check, expr: ^ast.Expr) -> (name: string, ok: bool) {
	name = own_type(c, strings.trim_prefix(type_of(c, expr), "^"))
	return name, name != "" && fields_of_type(c, name) != nil
}

@(private = "file")
field_of :: proc(c: ^Check, expr: ^ast.Expr) -> (key: string, ok: bool) {
	selector := ast.unparen_expr(expr).derived.(^ast.Selector_Expr) or_return
	type := struct_of(c, selector.expr) or_return
	return field_key(type, text_of(c, selector.field)), true
}

@(private = "file")
settle_field :: proc(key: string) {
	story := the_stories.fields[key]
	story.settled = true
	the_stories.fields[key] = story
}

// --- what the package does with the fields ---

@(private = "file")
read_stories :: proc(home: Home) {
	walk := Forgotten_Walk {
		c   = home.c,
		lit = home.lit,
	}
	visitor := ast.Visitor{visit_stories, &walk}
	ast.walk(&visitor, home.lit.body)
	for from in walk.from {
		if walk.new_vars[from.entity] && !walk.freed[from.entity] {
			walk.made[from.key] = from.at
		} else {
			settle_field(from.key)
		}
	}
	for key, at in walk.made {
		story := the_stories.fields[key]
		story.settled ||= walk.swaps
		if story.c == nil || at.pos.offset < story.at.pos.offset {
			story.c, story.at = home.c, at
		}
		the_stories.fields[key] = story
	}
}

@(private = "file")
visit_stories :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	walk := (^Forgotten_Walk)(v.data)
	if node == nil {
		pop(&walk.above)
		return nil
	}
	c := walk.c
	#partial switch n in node.derived {
	case ^ast.Comp_Lit:
		note_literal(walk, n)
	case ^ast.Assign_Stmt:
		for target, i in n.lhs {
			walk.swaps ||= strings.has_prefix(text_of(c, target), "context")
			if key, ok := field_of(c, target); ok {
				note_value(walk, key, len(n.lhs) == len(n.rhs) ? n.rhs[i] : nil)
			}
		}
	case ^ast.Value_Decl:
		for name, i in n.names {
			if i < len(n.values) && is_new_memory(c, n.values[i]) {
				if place, ok := place_of(c, name); ok {
					walk.new_vars[place.entity] = true
				}
			}
		}
	case ^ast.Call_Expr:
		if callee, ok := callee_of(c, n); ok && len(n.args) > 0 && is_freeing(callee.called) {
			if place, known := place_of(c, n.args[0]); known {
				walk.freed[place.entity] = true
			}
		}
	case ^ast.Ident:
		if len(walk.above) > 0 && is_bare(walk.above[len(walk.above) - 1], node) {
			if _, is_local := place_of(c, n); !is_local {
				the_stories.bare[n.name] = true
			}
		}
	case ^ast.Selector_Expr:
		if key, ok := field_of(c, n); ok && !keeps_field(walk, n, key) {
			settle_field(key)
		}
	}
	append(&walk.above, node)
	return v
}

// Not the field of a selector or the name in front of a `=` in a literal.
@(private = "file")
is_bare :: proc(above, node: ^ast.Node) -> bool {
	#partial switch n in above.derived {
	case ^ast.Selector_Expr:
		return n.field != node
	case ^ast.Field_Value:
		return n.field != node
	}
	return true
}

@(private = "file")
note_literal :: proc(walk: ^Forgotten_Walk, literal: ^ast.Comp_Lit) {
	type, ok := struct_of(walk.c, literal)
	if !ok {
		type = literal_type(walk, literal)
	}
	if type == "" {
		return
	}
	fields := fields_of_type(walk.c, type)
	for elem, i in literal.elems {
		if named, is_named := elem.derived.(^ast.Field_Value); is_named {
			note_value(walk, field_key(type, text_of(walk.c, named.field)), named.value)
		} else if i < len(fields) {
			note_value(walk, field_key(type, fields[i]), elem)
		}
	}
}

// The struct a literal without a type gets from where it stands: a `return`, an assignment or a declaration.
@(private = "file")
literal_type :: proc(walk: ^Forgotten_Walk, literal: ^ast.Comp_Lit) -> string {
	if literal.type != nil || len(walk.above) == 0 {
		return ""
	}
	written := ""
	#partial switch n in walk.above[len(walk.above) - 1].derived {
	case ^ast.Return_Stmt:
		lit := walk.lit
		for above in walk.above {
			lit = above.derived.(^ast.Proc_Lit) or_else lit
		}
		types: [dynamic]string
		defer delete(types)
		if lit.type.results != nil {
			for field in lit.type.results.list {
				for _ in 0 ..< max(len(field.names), 1) {
					append(&types, text_of(walk.c, field.type))
				}
			}
		}
		for result, i in n.results {
			if result == literal && i < len(types) {
				written = types[i]
			}
		}
	case ^ast.Assign_Stmt:
		for value, i in n.rhs {
			if value == literal && i < len(n.lhs) {
				written = type_of(walk.c, n.lhs[i])
			}
		}
	case ^ast.Value_Decl:
		written = n.type == nil ? "" : text_of(walk.c, n.type)
	}
	type := own_type(walk.c, written)
	return fields_of_type(walk.c, type) != nil ? type : ""
}

// `value`, nil if it is one of several results, goes into the field.
@(private = "file")
note_value :: proc(walk: ^Forgotten_Walk, key: string, value: ^ast.Expr) {
	if value != nil && is_new_memory(walk.c, value) {
		walk.made[key] = value
		return
	}
	if value != nil {
		if _, is_ident := ast.unparen_expr(value).derived.(^ast.Ident); is_ident {
			if place, ok := place_of(walk.c, value); ok {
				append(&walk.from, From_Variable{key, place.entity, value})
				return
			}
		}
	}
	settle_field(key)
}

@(private = "file")
is_new_memory :: proc(c: ^Check, value: ^ast.Expr) -> bool {
	at := ast.unparen_expr(value)
	if wrapped, is_wrapped := at.derived.(^ast.Or_Return_Expr); is_wrapped {
		at = ast.unparen_expr(wrapped.expr)
	}
	call, is_call := at.derived.(^ast.Call_Expr)
	if !is_call || leak_elsewhere(c, call, "") {
		return false
	}
	_, allocates := leak_allocator_call(c, call)
	return allocates
}

// Whether the field still holds its memory, and nothing else got hold of it, after this mention of it.
@(private = "file")
keeps_field :: proc(walk: ^Forgotten_Walk, mention: ^ast.Selector_Expr, key: string) -> bool {
	type := type_of(walk.c, mention)
	node: ^ast.Node = mention
	part := false
	#reverse for above in walk.above {
		#partial switch n in above.derived {
		case ^ast.Paren_Expr:
		case ^ast.Unary_Expr:
			if n.op.kind != .And {
				return true
			}
		case ^ast.Selector_Expr:
			part = true
		case ^ast.Slice_Expr:
			if n.expr != node {
				return true
			}
		case ^ast.Index_Expr:
			if n.expr != node {
				return true
			}
			part = true
		case ^ast.Binary_Expr:
			return true
		case ^ast.Range_Stmt:
			return n.expr == node && !owns_memory(element_type(type))
		case ^ast.Assign_Stmt:
			for target in n.lhs {
				if target == node {
					if part && strings.has_prefix(type, "map[") {
						walk.made[key] = mention
					}
					return true // `visit_stories` has what goes in
				}
			}
			return part && !owns_memory(type_of(walk.c, (^ast.Expr)(node)))
		case ^ast.Call_Expr:
			return part || keeps_in_call(walk, n, node, type, key)
		case:
			return part
		}
		node = above
	}
	return part
}

@(private = "file")
keeps_in_call :: proc(
	walk: ^Forgotten_Walk,
	call: ^ast.Call_Expr,
	node: ^ast.Node,
	type, key: string,
) -> bool {
	callee, ok := callee_of(walk.c, call)
	if !ok {
		return false
	}
	builtin := leak_builtin(walk.c, callee)
	if builtin && leak_appends(callee.called) && len(call.args) > 0 {
		if call.args[0] == node {
			walk.made[key] = call
		}
		return call.args[0] == node || call.args[len(call.args) - 1] == node
	}
	return leak_borrows(callee, builtin)
}

@(private = "file")
is_freeing :: proc(called: string) -> bool {
	return called == "delete" || called == "free" || called == "builder_destroy"
}

// --- the procedures that end a struct ---

@(private = "file")
Ending_Walk :: struct {
	c:     ^Check,
	param: i32,
	above: ^ast.Node,
	freed: string,
	whole: bool, // the struct itself goes somewhere
}

@(private = "file")
read_ending :: proc(home: Home) {
	name, at := name_of(home)
	what, ends := what_ends(name)
	if !ends {
		return
	}
	for param in param_places(home.c, home.lit) {
		type := own_type(home.c, strings.trim_prefix(entity_type(home.c, param.entity), "^"))
		if type == "" ||
		   fields_of_type(home.c, type) == nil ||
		   !strings.contains(plain_name(type), what) {
			continue
		}
		walk := Ending_Walk {
			c     = home.c,
			param = param.entity,
		}
		visitor := ast.Visitor{visit_ending, &walk}
		ast.walk(&visitor, home.lit.body)
		if walk.freed != "" && !walk.whole {
			append(&the_stories.endings, Ending{home.c, name, at, type, walk.freed})
			the_stories.ends[type] += 1
		}
	}
}

@(private = "file")
name_of :: proc(home: Home) -> (name: string, at: int) {
	for p in home.c.procs {
		if p.lit == home.lit {
			return p.name, p.at
		}
	}
	return "", -1
}

// "mesh" of `mesh_destroy`, "" of `destroy`.
@(private = "file")
what_ends :: proc(name: string) -> (what: string, ok: bool) {
	plain := plain_name(name)
	for word in ([?]string {
			"destroy",
			"delete",
			"free",
			"deinit",
			"dispose",
			"cleanup",
			"release",
			"unload",
			"fini",
			"shutdown",
		}) {
		at := strings.index(plain, word)
		if at >= 0 {
			return at > 0 ? plain[:at] : plain[len(word):], true
		}
	}
	return "", false
}

// In small letters, without the lines between words.
@(private = "file")
plain_name :: proc(name: string) -> string {
	text, _ := strings.remove_all(name, "_", context.temp_allocator)
	return strings.to_lower(text, context.temp_allocator)
}

@(private = "file")
visit_ending :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	walk := (^Ending_Walk)(v.data)
	if node == nil {
		return nil
	}
	c := walk.c
	#partial switch n in node.derived {
	case ^ast.Call_Expr:
		callee, known := callee_of(c, n)
		for arg in n.args {
			if !is_the_struct(walk, arg) {
				continue
			}
			walk.whole ||= !known || callee.called != "free"
		}
		if known && len(n.args) > 0 && is_freeing(callee.called) {
			freed := ast.unparen_expr(n.args[0])
			if address, is_address := freed.derived.(^ast.Unary_Expr); is_address {
				freed = ast.unparen_expr(address.expr)
			}
			selector, is_selector := freed.derived.(^ast.Selector_Expr)
			if is_selector && is_the_struct(walk, selector.expr) {
				walk.freed = text_of(c, selector.field)
			}
		}
	case ^ast.Assign_Stmt:
		for value in n.rhs {
			walk.whole ||= is_the_struct(walk, value)
		}
	case ^ast.Value_Decl:
		for value in n.values {
			walk.whole ||= is_the_struct(walk, value)
		}
	}
	return v
}

// The parameter, `p^` or `&p`.
@(private = "file")
is_the_struct :: proc(walk: ^Ending_Walk, expr: ^ast.Expr) -> bool {
	at := ast.unparen_expr(expr)
	#partial switch n in at.derived {
	case ^ast.Field_Value:
		return is_the_struct(walk, n.value)
	case ^ast.Deref_Expr:
		return is_the_struct(walk, n.expr)
	case ^ast.Unary_Expr:
		return is_the_struct(walk, n.expr)
	case ^ast.Ident:
		place, ok := place_of(walk.c, at)
		return ok && place.entity == walk.param && place.path == ""
	}
	return false
}
