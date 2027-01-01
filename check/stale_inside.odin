/*
Part of `stale`: a list or a map that holds memory of a region in its elements. After `append(&names, fmt.tprintf(...))`
and `free_all(context.temp_allocator)` the list itself is fine and `names[0]` is not.

- Reported at a read of an element, at a loop over the list, and at a lookup in a map whose keys were released.
- A list that also got a value from elsewhere is left alone, as is one whose elements were written again.
- A key counts only where the procedure did not look for it first: writing under a key that is there keeps the old key.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

@(private = "file")
keys_key :: proc(place: Place) -> Place {
	return {place.entity, strings.concatenate({place.path, "#inside#keys"})}
}

// Set where a list got a reference that is not known to be memory of a region.
others_key :: proc(place: Place) -> Place {
	return {place.entity, strings.concatenate({place.path, "#others"})}
}

// The name of what a fact about the inside of a container belongs to.
holder_name :: proc(c: ^Check, place: Place) -> string {
	name := place_name(c, place)
	if at := strings.index_byte(name, '#'); at >= 0 {
		return name[:at]
	}
	return name
}

// `value` is put into `list`. Where it is no memory of a region, nothing is said about the elements any more.
note_other :: proc(f: ^Flow, list: Place, value: ^ast.Expr, at: int) {
	type := type_of(f.c, value) // "" for a call with an error as its second result
	if type != "" && !owns_memory(type) {
		return
	}
	held_now, holds := f.state.facts[inside_key(list)]
	new, known := region_fact(f, value)
	if !known || holds && new.other != held_now.other {
		f.state.facts[others_key(list)] = {
			kind = int(Stale_Kind.Reserved),
			at   = at,
		}
	}
}

// `clear` and `delete` leave nothing in `list`.
forget_inside :: proc(f: ^Flow, list: Place) {
	delete_key(&f.state.facts, inside_key(list))
	delete_key(&f.state.facts, temp_key(list))
	delete_key(&f.state.facts, default_key(list))
	delete_key(&f.state.facts, keys_key(list))
	delete_key(&f.state.facts, others_key(list))
}

// Writes to `list[i]`, and to the variable of a `for &x in list`, give elements new memory.
inside_written :: proc(f: ^Flow, e: Event) {
	target := ast.unparen_expr(e.node)
	if index, is_index := target.derived.(^ast.Index_Expr); is_index {
		if place, ok := place_of(f.c, index.expr); ok {
			list := container_of(place)
			if e.rhs != nil {
				note_other(f, list, e.rhs, target.pos.offset)
			}
			keep_key(f, index, list)
		}
	}
	if e.had_old && e.old_fact.kind == int(Stale_Kind.Element) && e.rhs != nil {
		note_other(f, e.old_fact.other, e.rhs, target.pos.offset)
	}
}

// `m[fmt.tprintf(...)] = value`: the map keeps the text of the key.
@(private = "file")
keep_key :: proc(f: ^Flow, target: ^ast.Index_Expr, m: Place) {
	if !strings.has_prefix(strings.trim_prefix(type_of(f.c, target.expr), "^"), "map[") {
		return
	}
	fact, ok := region_fact(f, target.index)
	if !ok || looked_up_before(f, target) {
		return
	}
	fact.from = target.pos.offset
	f.state.facts[keys_key(m)] = fact
}

@(private = "file")
looked_up_before :: proc(f: ^Flow, target: ^ast.Index_Expr) -> bool {
	if f.lit == nil {
		return true
	}
	before := f.c.file.src[f.lit.pos.offset:target.pos.offset]
	name := text_of(f.c, target.expr)
	return(
		strings.contains(before, text_of(f.c, target)) ||
		strings.contains(before, strings.concatenate({"in ", name})) \
	)
}

// A read of `list[i]`, `list[a:b]` or `m[key]`.
inside_read :: proc(f: ^Flow, e: Event) {
	src, end := f.c.file.src, e.node.end.offset
	if f.storing || end >= len(src) || src[end] != '[' {
		return
	}
	list := container_of(e.place)
	if fact, has := f.state.facts[keys_key(list)]; has {
		inside_report(f, e.node, fact)
		return
	}
	fact, has := released_elements(f, list)
	if has && owns_memory(element_type(type_of(f.c, e.node))) {
		inside_report(f, e.node, fact)
	}
}

// The variable of `for x in list` is one of the released elements.
inside_walked :: proc(f: ^Flow, e: Event) {
	place, ok := place_of(f.c, ast.unparen_expr(e.rhs))
	if !ok || !owns_memory(type_of(f.c, e.node)) {
		return
	}
	list := container_of(place)
	is_map := strings.has_prefix(strings.trim_prefix(type_of(f.c, e.rhs), "^"), "map[")
	fact: Fact
	has: bool
	if is_map && e.result == 0 {
		fact, has = f.state.facts[keys_key(list)]
		has &&= fact.kind == int(Stale_Kind.Released)
	} else if e.result == (is_map ? 1 : 0) {
		fact, has = released_elements(f, list)
	}
	if has {
		f.state.facts[e.place] = fact
	}
}

@(private = "file")
released_elements :: proc(f: ^Flow, list: Place) -> (fact: Fact, ok: bool) {
	if others_key(list) in f.state.facts {
		return
	}
	fact = f.state.facts[inside_key(list)] or_return
	return fact, fact.kind == int(Stale_Kind.Released)
}

@(private = "file")
inside_report :: proc(f: ^Flow, container: ^ast.Expr, fact: Fact) {
	if fact.kind != int(Stale_Kind.Released) {
		return
	}
	report(
		f.c,
		container.pos,
		"`%s` holds %s that `%s` on line %d %sreleased: copy it with another allocator first",
		text_of(f.c, container),
		region_name(f.c, fact.other),
		cause_text(f.c, fact.at),
		line_of(f.c, fact.at),
		fact.maybe ? "may have " : "",
	)
}
