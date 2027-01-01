/*
Places inside lists and maps, `names[3]` or `names[id]`, for the rule `freed` and for what calls do. `Check.elements`
turns them on: the other rules take an element as no place at all.

Two places with the same index are the same element. Two with different indexes may be, so a write through one ends what
is known of all. A path that ends in "[" stands for every element.
*/
package odin_lint

import "core:fmt"
import "core:odin/ast"
import "core:strconv"
import "core:strings"

element_place :: proc(c: ^Check, e: ^ast.Index_Expr) -> (place: Place, ok: bool) {
	if !c.elements {
		return
	}
	base := place_of(c, e.expr) or_return
	key := index_key(c, e.index) or_return
	return {base.entity, strings.concatenate({base.path, "[", key, "]"})}, true
}

// "3" or "\"name\"" for a literal, "@12" for the variable with the entity 12.
index_key :: proc(c: ^Check, index: ^ast.Expr) -> (key: string, ok: bool) {
	#partial switch e in ast.unparen_expr(index).derived {
	case ^ast.Basic_Lit:
		has_mark := strings.contains_any(e.tok.text, "[].^#@")
		return e.tok.text, !has_mark
	case ^ast.Ident:
		place := variable_at(c, e.pos.offset) or_return
		return fmt.aprintf("@%d", place.entity), true
	}
	return
}

// The place with every index left out, "names[].first".
@(private = "file")
any_element :: proc(place: Place) -> Place {
	out := strings.builder_make()
	inside := false
	for i in 0 ..< len(place.path) {
		char := place.path[i]
		inside &&= char != ']'
		if !inside {
			strings.write_byte(&out, char)
		}
		inside ||= char == '['
	}
	return {place.entity, strings.to_string(out)}
}

// Something was written at `written`. What is known of the same place in the other elements may be over.
forget_elements :: proc(f: ^Flow, written: Place) {
	variable := fmt.aprintf("[@%d]", written.entity)
	defer delete(variable)
	through := strings.contains(written.path, "[")
	wide := any_element(written)
	gone: [dynamic]Place
	for key, fact in f.state.facts {
		for place in ([2]Place{key, fact.other}) {
			renamed := written.path == "" && strings.contains(place.path, variable)
			inside := strings.contains(place.path, "[")
			if renamed || (through && inside && is_within(any_element(place), wide)) {
				append(&gone, key)
			}
		}
	}
	for key in gone {
		delete_key(&f.state.facts, key)
	}
}

// Widens a path to all elements of the first list on it, "names[3].first" to "names[".
widened :: proc(path: string) -> string {
	at := strings.index_byte(path, '[')
	return at < 0 ? path : path[:at + 1]
}

// Puts the caller's indexes in place of the parameters of the called procedure. False if one is no literal and no
// variable.
indexes_at_call :: proc(
	c: ^Check,
	call: ^ast.Call_Expr,
	path: string,
	callee: i32,
) -> (
	out: string,
	ok: bool,
) {
	out = path
	home := home_of(c, callee) or_return
	turns := strings.count(path, "[@")
	// Asked for every effect of every call, and hardly any path has such an index.
	params := turns == 0 ? nil : param_places(home.c, home.lit)
	for _ in 0 ..< turns {
		start := strings.index(out, "[@")
		if start < 0 {
			break // `path` has a "[@" for every turn, and a turn replaces one
		}
		length := strings.index_byte(out[start:], ']')
		id := strconv.parse_int(out[start + 2:start + length], 10) or_return
		found := false
		for param, i in params {
			if int(param.entity) == id {
				arg := argument_at(c, call, i, callee) or_return
				key := index_key(c, arg) or_return
				key, _ = strings.replace(key, "@", "%", 1) // done, not to be looked up again
				out = strings.concatenate({out[:start + 1], key, out[start + length:]})
				found = true
				break
			}
		}
		if !found {
			return path, false
		}
	}
	out, _ = strings.replace_all(out, "[%", "[@")
	return out, true
}
