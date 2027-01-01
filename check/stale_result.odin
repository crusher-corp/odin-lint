/*
Part of `stale`: a procedure that takes `allocator := context.allocator` and returns temporary memory. The caller reads
the signature, keeps the result for as long as its allocator lasts, and deletes it with that allocator.

	low := strings.to_lower(name, context.temp_allocator)
	parts := strings.split(low, ".", context.temp_allocator)
	return Record{name = parts[0]}, true // `parts[0]` is a piece of `low`

- Followed through slices, trims, splits, fields of a struct and the elements of a list.
- A procedure without such a parameter may return temporary memory: that is then how it works.
- Nothing is said where the return tells of a failure, as nobody looks at the rest then, nor about a text that tells
  what went wrong: that one is read and dropped.
*/
package odin_lint

import "core:odin/ast"
import "core:odin/tokenizer"
import "core:strings"

temp_result :: proc(f: ^Flow, e: Event) {
	allocator := f.lit == nil ? "" : leak_default_param(f.c, f.lit)
	if allocator == "" {
		return
	}
	is_bare := len(e.results) == 0
	results := is_bare ? result_names(f) : e.results
	if len(results) == 0 || tells_failure(f, results[len(results) - 1]) {
		return
	}
	for result, i in results {
		if is_message(f, i, len(results)) {
			continue
		}
		if fact, ok := temp_inside(f, result); ok {
			pos := is_bare ? pos_at(f.c, fact.from > 0 ? fact.from : fact.at) : result.pos
			report_temp_result(f, pos, result, fact, allocator)
		}
	}
}

@(private = "file")
report_temp_result :: proc(
	f: ^Flow,
	pos: tokenizer.Pos,
	result: ^ast.Expr,
	fact: Fact,
	allocator: string,
) {
	report(
		f.c,
		pos,
		"`%s` is returned with temporary memory in it, allocated on line %d, but this procedure takes `%s` for what it returns: clone it with `%s`",
		text_of(f.c, result),
		line_of(f.c, fact.at),
		allocator,
		allocator,
	)
}

// Whether result number `i` of `count` is there to tell what went wrong: by its name, or the last of several without
// names if it is a string.
is_message :: proc(f: ^Flow, i, count: int) -> bool {
	names := result_names(f)
	if len(names) != count {
		last := f.lit.type.results.list
		return count > 1 && i == count - 1 && text_of(f.c, last[len(last) - 1].type) == "string"
	}
	name := text_of(f.c, names[i])
	switch name {
	case "msg", "message", "why", "reason", "problem":
		return true
	}
	return strings.has_prefix(name, "err")
}

// `false`, or a result known to be false here.
tells_failure :: proc(f: ^Flow, last: ^ast.Expr) -> bool {
	if nonzero, known := is_nonzero(last); known {
		return !nonzero && text_of(f.c, last) == "false"
	}
	if type_of(f.c, last) != "bool" {
		return false
	}
	place := place_of(f.c, last) or_return
	nonzero, known := f.state.results[place]
	return known && !nonzero
}

// The temporary memory that a value is, points into or holds.
@(private = "file")
temp_inside :: proc(f: ^Flow, value: ^ast.Expr) -> (first: Fact, ok: bool) {
	expr := unwrap(value)
	if literal, is_literal := expr.derived.(^ast.Comp_Lit); is_literal {
		for elem in literal.elems {
			field, is_field := elem.derived.(^ast.Field_Value)
			if first, ok = temp_inside(f, is_field ? field.value : elem); ok {
				return
			}
		}
		return
	}
	if fact, known := region_fact(f, expr); known && fact.other == TEMP_REGION {
		return fact, true
	}
	if view, is_view := view_of(f.c, expr); is_view {
		expr = view.of
	}
	place := container_of(place_of(f.c, expr) or_return)
	if others_key(place) in f.state.facts {
		return
	}
	for key, fact in f.state.facts {
		if fact.kind == int(Stale_Kind.Held) &&
		   fact.other == TEMP_REGION &&
		   is_within(key, place) &&
		   (!ok || fact.at < first.at) {
			first, ok = fact, true
		}
	}
	return
}

// --- pieces of a text ---

// The region of the text that a call cuts into a list of pieces.
@(private = "file")
pieces_fact :: proc(f: ^Flow, value: ^ast.Expr) -> (fact: Fact, ok: bool) {
	call := unwrap(value).derived.(^ast.Call_Expr) or_return
	callee := callee_of(f.c, call) or_return
	if callee.pkg != "strings" || len(call.args) == 0 || strings.contains(callee.called, "itera") {
		return
	}
	if !strings.has_prefix(callee.called, "split") &&
	   !strings.has_prefix(callee.called, "fields") {
		return
	}
	return region_fact(f, call.args[0])
}

// `parts := strings.split(text, ...)`: the elements are memory of `text`, wherever the list itself is.
pieces_written :: proc(f: ^Flow, e: Event) {
	if fact, ok := pieces_fact(f, e.rhs); ok {
		fact.from = e.node.pos.offset
		f.state.facts[inside_key(e.place)] = fact
	}
}

// What the elements of a list hold, for `list[i]` and the variable of a loop over it.
element_fact :: proc(f: ^Flow, list: ^ast.Expr) -> (fact: Fact, ok: bool) {
	if fact, ok = pieces_fact(f, list); ok {
		return
	}
	place := container_of(place_of(f.c, unwrap(list)) or_return)
	if others_key(place) in f.state.facts {
		return
	}
	fact = f.state.facts[inside_key(place)] or_return
	return fact, fact.kind == int(Stale_Kind.Held)
}

// `for piece in pieces`
pieces_walked :: proc(f: ^Flow, e: Event) {
	if e.result != 0 || e.place in f.state.facts || !is_text(type_of(f.c, e.node)) {
		return
	}
	if fact, ok := element_fact(f, e.rhs); ok {
		fact.from = e.node.pos.offset
		f.state.facts[e.place] = fact
	}
}

is_text :: proc(type: string) -> bool {
	return type == "string" || type == "cstring" || type == "[]byte" || type == "[]u8"
}
