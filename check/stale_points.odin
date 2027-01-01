/*
Part of `stale`: a pointer into a growing list that is kept in an element of a list, the same one or another.

	bodies[0].target = &bodies[1]
	append(&bodies, Body{})
	bodies[0].target.hp -= 1 // the old memory

All elements of a list share one fact for each field, kept under the place of the list with "#points" and the field
added. Once any of them is written again after the change, nothing is said about that field any more.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

@(private = "file")
POINTS :: "#points"

@(private = "file")
points_key :: proc(list: Place, field: string) -> Place {
	return {list.entity, strings.concatenate({list.path, POINTS, field})}
}

@(private = "file")
renewed_key :: proc(key: Place) -> Place {
	return {key.entity, strings.concatenate({key.path, "#renewed"})}
}

// `list[i] = value` and `list[i].field = value`.
points_written :: proc(f: ^Flow, e: Event) {
	if e.rhs == nil || e.result != 0 {
		return
	}
	target := ast.unparen_expr(e.node)
	#partial switch t in target.derived {
	case ^ast.Selector_Expr:
		if whole, ok := reach(f, ast.unparen_expr(t.expr)); ok && is_borrow(whole) {
			write_pointer(
				f,
				points_key(whole.other, strings.concatenate({".", t.field.name})),
				e.rhs,
			)
		}
	case ^ast.Index_Expr:
		if whole, ok := reach(f, target); ok && is_borrow(whole) {
			write_pointer(f, points_key(whole.other, ""), e.rhs)
		}
	}
}

// `append(&list, value)`.
points_appended :: proc(f: ^Flow, list: Place, value: ^ast.Expr) {
	literal, is_literal := unwrap(value).derived.(^ast.Comp_Lit)
	if !is_literal {
		if is_reference(type_of(f.c, value)) {
			keep_pointer(f, points_key(list, ""), value)
		}
		return
	}
	for elem in literal.elems {
		field := elem.derived.(^ast.Field_Value) or_continue
		name := field.field.derived.(^ast.Ident) or_continue
		if is_reference(type_of(f.c, field.value)) {
			keep_pointer(f, points_key(list, strings.concatenate({".", name.name})), field.value)
		}
	}
}

// `view := View{rows = list[:]}`: each field that points into a list has its own fact, as if it was assigned alone.
points_in_literal :: proc(f: ^Flow, e: Event) {
	literal, is_literal := unwrap(e.rhs).derived.(^ast.Comp_Lit)
	if !is_literal || e.result != 0 {
		return
	}
	for elem in literal.elems {
		field := elem.derived.(^ast.Field_Value) or_continue
		name := field.field.derived.(^ast.Ident) or_continue
		if type := type_of(f.c, field.value); type != "" && !owns_memory(type) {
			continue // a copy of an element, not a reference
		}
		fact := pointer_fact(f, field.value) or_continue
		fact.from = e.node.pos.offset
		f.state.facts[{e.place.entity, strings.concatenate({e.place.path, ".", name.name})}] = fact
	}
}

// The new element adds to what the list holds, so a pointer that is out of date already stays so.
@(private = "file")
keep_pointer :: proc(f: ^Flow, key: Place, value: ^ast.Expr) {
	old, had := f.state.facts[key]
	if had && old.kind == int(Stale_Kind.Moved) {
		return
	}
	if fact, ok := pointer_fact(f, value); ok {
		f.state.facts[key] = fact
	}
}

@(private = "file")
write_pointer :: proc(f: ^Flow, key: Place, value: ^ast.Expr) {
	old, had := f.state.facts[key]
	fact, ok := pointer_fact(f, value)
	if ok && (!had || old.kind != int(Stale_Kind.Moved)) {
		f.state.facts[key] = fact
	} else if had {
		f.state.facts[renewed_key(key)] = {
			kind = int(Stale_Kind.Reserved),
			at   = value.pos.offset,
		}
	}
}

// What `&list[i]`, or a variable that holds such a pointer, points into.
@(private = "file")
pointer_fact :: proc(f: ^Flow, value: ^ast.Expr) -> (fact: Fact, ok: bool) {
	expr := unwrap(value)
	if unary, is_unary := expr.derived.(^ast.Unary_Expr); is_unary && unary.op.kind == .And {
		fact, ok = reach(f, unary.expr)
	} else if _, is_slice := expr.derived.(^ast.Slice_Expr); is_slice {
		fact, ok = reach(f, expr)
	} else if place, found := place_of(f.c, expr); found {
		fact, ok = f.state.facts[place]
	}
	return fact, ok && fact.kind != int(Stale_Kind.Element) && is_borrow(fact)
}

// `clear` and `delete` leave no element.
points_forgotten :: proc(f: ^Flow, list: Place) {
	forget(&f.state, points_key(list, ""))
}

// The list `e.place` is indexed. Looks at what follows the index: the element itself, or one of its fields.
points_read :: proc(f: ^Flow, e: Event) {
	src := f.c.file.src
	after, indexed := index_end(src, e.node.end.offset)
	if !indexed {
		return
	}
	list := container_of(e.place)
	field := ""
	if after < len(src) && src[after] == '.' {
		end := after + 1
		for end < len(src) && is_name_byte(src[end]) {
			end += 1
		}
		field = src[after:end]
	}
	for name in ([2]string{field, ""}) {
		fact := f.state.facts[points_key(list, name)] or_continue
		if fact.kind != int(Stale_Kind.Moved) ||
		   renewed_key(points_key(list, name)) in f.state.facts {
			continue
		}
		end := after + len(name)
		followed := end < len(src) && strings.index_byte(".^[", src[end]) >= 0
		if f.storing && !followed {
			continue // it is being written
		}
		report(
			f.c,
			e.node.pos,
			"`%s` points into `%s`, which `%s` on line %d %schanged: keep the index instead of a pointer",
			src[e.node.pos.offset:end],
			place_name(f.c, fact.other),
			cause_text(f.c, fact.at),
			line_of(f.c, fact.at),
			fact.maybe ? "may have " : "",
		)
		return
	}
}

// `for x in list`: `x` and its fields hold what the elements hold.
points_walked :: proc(f: ^Flow, e: Event) {
	if e.result != 0 {
		return
	}
	list, ok := place_of(f.c, ast.unparen_expr(e.rhs))
	if !ok {
		return
	}
	prefix := points_key(container_of(list), "")
	moved: map[Place]Fact
	for key, fact in f.state.facts {
		if fact.kind == int(Stale_Kind.Moved) &&
		   key.entity == prefix.entity &&
		   strings.has_prefix(key.path, prefix.path) &&
		   renewed_key(key) not_in f.state.facts {
			moved[{e.place.entity, key.path[len(prefix.path):]}] = fact
		}
	}
	for place, fact in moved {
		f.state.facts[place] = fact
	}
}

// Where `[...]` that starts at `start` ends.
@(private = "file")
index_end :: proc(src: string, start: int) -> (end: int, ok: bool) {
	if start >= len(src) || src[start] != '[' {
		return
	}
	depth := 0
	for i in start ..< len(src) {
		switch src[i] {
		case '[':
			depth += 1
		case ']':
			depth -= 1
			if depth == 0 {
				return i + 1, true
			}
		}
	}
	return
}

@(private = "file")
is_name_byte :: proc(b: u8) -> bool {
	return(
		b == '_' ||
		b >= 0x80 ||
		b >= 'a' && b <= 'z' ||
		b >= 'A' && b <= 'Z' ||
		b >= '0' && b <= '9' \
	)
}
