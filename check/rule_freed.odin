/*
freed: memory used, freed again or returned after `free` or `delete`.

Follows copies: after `q := p`, freeing either ends both. Setting the variable, to nil or anything else, ends the
fact. Comparing a freed pointer is allowed, as it does not touch the memory.

A struct that is copied or filled from variables holds the same pointers as they do. After a loop that frees elements of
a list, the list holds freed pointers until it changes.

A call frees what the called procedure frees on every way out, if it is a procedure of the same package. See
call_effects.odin.

Parts in other files:
- freed_result.odin: a named result that was freed and is still returned;
- freed_lent.odin: a result that is memory of what the procedure was given;
- freed_moved.odin: the old pointer after `mem.resize`;
- freed_allocator.odin: memory given back to another allocator than its own.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

Freed_Fact :: enum int {
	Element, // the variable walks over the list `other`. Kept under the variable's place with "#of" added
	Alias, // `other` holds the same pointer, or is a struct with the same content
	View, // it shows memory of `other`, so it ends with it. Freeing the view is not freeing `other`
	Inside, // the list holds pointers that were freed at `at`. Kept under the list's place with "#" added
	Freed,
}

rule_freed :: proc(c: ^Check) {
	for p in c.procs {
		if !is_inactive(c, p.lit) {
			run_freed(c, p.lit, nil)
			freed_allocator(c, p)
		}
	}
}

run_freed :: proc(c: ^Check, lit: ^ast.Proc_Lit, run: ^Freed_Run) {
	had := c.elements
	c.elements = true
	defer c.elements = had
	f := Flow {
		c         = c,
		on_event  = freed_event,
		lit       = lit,
		own_calls = true,
		user      = run,
	}
	exec(&f, lit.body)
}

freed_event :: proc(f: ^Flow, e: Event) {
	#partial switch e.kind {
	case .Write:
		freed_write(f, e)
		moved_error(f, e)
	case .Branch:
		moved_branch(f, e)
	case .Return:
		note_lent(f, e.results)
	case .Exit:
		freed_result(f, e.at)
	case .Read:
		if e.use != .Compare {
			moved_error_read(f, e.place)
		}
		fact, ok := f.state.facts[e.place]
		if !ok || fact.kind != int(Freed_Fact.Freed) {
			return
		}
		if e.use != .Compare && e.use != .Base && e.use != .Release {
			freed_report(f, e.node, fact)
		}
	case .Call:
		if target, ok := released(f.c, e.call); ok {
			place := place_of(f.c, target) or_break
			freed_element(f, place, e.node.pos.offset)
			freed_release(f, e, target, place)
		} else {
			freed_builtin(f, e)
			freed_by_call(f, e)
			moved_call(f, e)
		}
	}
}

// What the called procedure uses and frees.
freed_by_call :: proc(f: ^Flow, e: Event) {
	callee, named := callee_of(f.c, e.call)
	if named && callee.pkg == "runtime" {
		return
	}
	effects, _, known := call_effects(f.c, e.call)
	if known {
		for effect in effects {
			freed_used_by_call(f, e, effect, callee)
		}
	}
	// First with the copies still known, as the procedure may put something else in the place it freed.
	freed_by_effects(f, e, effects if known else nil, callee, before = true)
	for place in forget_reachable(f, e.call) {
		freed_unlink(f, place)
	}
	freed_list_changed(f, e.call)
	freed_by_effects(f, e, effects if known else nil, callee, before = false)
}

@(private = "file")
freed_by_effects :: proc(f: ^Flow, e: Event, effects: []Effect, callee: Callee, before: bool) {
	for effect in effects {
		if effect.kind != .Frees || !effect.certain || (effect.reset && !before) {
			continue
		}
		place := place_at_call(f.c, e.call, effect, callee.entity) or_continue
		if before {
			freed_returned(f, place)
		} else {
			freed_element(f, place, e.node.pos.offset)
		}
		freed_end(f, place, e.node.pos.offset)
		if effect.reset {
			forget(&f.state, place)
		}
	}
}

// The called procedure follows or frees a pointer that is freed already. One passed by itself is reported as read.
freed_used_by_call :: proc(f: ^Flow, e: Event, effect: Effect, callee: Callee) {
	if !effect.certain ||
	   (effect.kind != .Uses && effect.kind != .Frees) ||
	   effect.place.path == "" {
		return
	}
	place, ok := place_at_call(f.c, e.call, effect, callee.entity)
	fact, has := f.state.facts[place]
	if !ok || !has || fact.kind != int(Freed_Fact.Freed) {
		return
	}
	report(
		f.c,
		e.node.pos,
		"`%s` %s `%s`, which %s freed on line %d",
		callee.called,
		effect.kind == .Uses ? "uses" : "frees",
		place_name(f.c, place),
		fact.maybe ? "may have been" : "was",
		line_of(f.c, fact.at),
	)
}

// `append(&list, x)` after `delete(list)`. Only the built-ins: any other procedure may set the variable up again.
freed_builtin :: proc(f: ^Flow, e: Event) {
	callee, ok := callee_of(f.c, e.call)
	if !ok || callee.pkg != "runtime" {
		return
	}
	freed_list_changed(f, e.call)
	for arg in e.call.args {
		unary := arg.derived.(^ast.Unary_Expr) or_continue
		place := place_of(f.c, unary.expr) or_continue
		fact := f.state.facts[place] or_continue
		if unary.op.kind == .And && fact.kind == int(Freed_Fact.Freed) {
			freed_report(f, unary.expr, fact)
		}
	}
}

freed_report :: proc(f: ^Flow, expr: ^ast.Expr, fact: Fact) {
	report(
		f.c,
		expr.pos,
		"`%s` is used here but %s freed on line %d",
		text_of(f.c, expr),
		fact.maybe ? "may have been" : "was",
		line_of(f.c, fact.at),
	)
}

freed_write :: proc(f: ^Flow, e: Event) {
	if index, is_index := ast.unparen_expr(e.node).derived.(^ast.Index_Expr); is_index {
		freed_list_written(f, index.expr)
	}
	if !e.has_place {
		return
	}
	forget_elements(f, e.place)
	freed_unlink(f, e.place)
	if e.ranged {
		freed_walk(f, e)
		return
	}
	if freed_fields(f, e) {
		return
	}
	if freed_view(f, e) || e.several {
		return
	}
	source, ok := place_of(f.c, e.rhs)
	if !ok || is_within(source, e.place) || is_within(e.place, source) {
		return
	}
	type := type_of(f.c, e.rhs)
	if !owns_memory(type) && fields_of_type(f.c, type) == nil {
		return
	}
	if e.has_fact && e.rhs_fact.kind == int(Freed_Fact.Alias) && is_within(e.rhs_fact.other, e.place) {
		return
	}
	f.state.facts[e.place] =
		e.has_fact ? e.rhs_fact : Fact{kind = int(Freed_Fact.Alias), at = e.node.pos.offset, other = source}
}

// `head := data[:4]`, `name := string(data)`. What shows a growing list or a builder is left to the rule `stale`.
@(private = "file")
freed_view :: proc(f: ^Flow, e: Event) -> bool {
	if e.rhs == nil || e.result != 0 {
		return false
	}
	source, part := shown_by(f, e.rhs) or_return
	named, is_name := place_of(f.c, e.rhs)
	if (is_name && named == source && !e.several) ||
	   is_within(source, e.place) ||
	   is_within(e.place, source) {
		return false
	}
	view := view_of(f.c, e.rhs) or_else View{of = unwrap(e.rhs)}
	_, is_call := view.of.derived.(^ast.Call_Expr)
	if !is_call && !is_plain_memory(type_of(f.c, view.of)) {
		return false
	}
	if !owns_memory(type_of(f.c, e.node)) {
		return false // `n := count_of(list)`
	}
	known, has := f.state.facts[source]
	if has && (known.kind == int(Freed_Fact.Freed) || known.kind == int(Freed_Fact.View)) {
		f.state.facts[e.place] = known
		return true
	}
	f.state.facts[e.place] = {
		kind  = int(part ? Freed_Fact.View : Freed_Fact.Alias),
		at    = e.node.pos.offset,
		other = source,
	}
	return true
}

@(private = "file")
is_plain_memory :: proc(type: string) -> bool {
	return(
		is_pointer(type) ||
		strings.has_prefix(type, "[]") ||
		type == "string" ||
		type == "cstring" \
	)
}

// The place holds something else now, so whatever was a copy of it no longer is. Nor is a struct it is part of.
freed_unlink :: proc(f: ^Flow, written: Place) {
	unlinked: [dynamic]Place
	for key, fact in f.state.facts {
		if fact.kind != int(Freed_Fact.Alias) && fact.kind != int(Freed_Fact.View) {
			continue
		}
		part := is_within(written, fact.other) || is_within(written, key)
		if part || covers(written, fact.other) {
			append(&unlinked, key)
		}
	}
	for key in unlinked {
		delete_key(&f.state.facts, key)
	}
}

// `Squad{leader = e}` holds the same pointer as `e`.
freed_fields :: proc(f: ^Flow, e: Event) -> bool {
	if e.rhs == nil || e.several {
		return false
	}
	literal, is_literal := ast.unparen_expr(e.rhs).derived.(^ast.Comp_Lit)
	if !is_literal {
		return false
	}
	names := fields_of_type(
		f.c,
		literal.type == nil ? type_of(f.c, e.node) : text_of(f.c, literal.type),
	)
	for elem, i in literal.elems {
		value := elem
		name := i < len(names) ? names[i] : ""
		if field, is_field := elem.derived.(^ast.Field_Value); is_field {
			value, name = field.value, text_of(f.c, field.field)
		}
		source, ok := place_of(f.c, value)
		if !ok ||
		   name == "" ||
		   names == nil ||
		   !owns_memory(type_of(f.c, value)) ||
		   is_within(source, e.place) {
			continue
		}
		key := Place{e.place.entity, strings.concatenate({e.place.path, ".", name})}
		known, has := f.state.facts[source]
		f.state.facts[key] =
			has ? known : Fact{kind = int(Freed_Fact.Alias), at = e.node.pos.offset, other = source}
	}
	return true
}

// --- pointers in a list ---

@(private = "file")
list_key :: proc(list: Place) -> Place {
	return {list.entity, strings.concatenate({list.path, "#"})}
}

// `free(e)` in `for e in list`: the list still holds the pointer.
freed_element :: proc(f: ^Flow, place: Place, at: int) {
	fact, known := f.state.facts[element_key(place)]
	if known {
		f.state.facts[list_key(fact.other)] = {
			kind = int(Freed_Fact.Inside),
			at   = at,
		}
	}
}

@(private = "file")
element_key :: proc(variable: Place) -> Place {
	return {variable.entity, strings.concatenate({variable.path, "#of"})}
}

// The loop variable takes the next element of a list.
@(private = "file")
freed_walk :: proc(f: ^Flow, e: Event) {
	list, ok := place_of(f.c, e.rhs)
	if !ok || e.result != 0 || !is_pointer(element_type(type_of(f.c, e.rhs))) || e.by_ref {
		return
	}
	f.state.facts[element_key(e.place)] = {
		kind  = int(Freed_Fact.Element),
		other = list,
	}
	// one freed further down was freed by an earlier turn of this loop, which is past it
	if inside, has := f.state.facts[list_key(list)]; has && inside.at < e.node.pos.offset {
		f.state.facts[e.place] = {
			kind  = int(Freed_Fact.Freed),
			at    = inside.at,
			maybe = true,
		}
	}
}

// Any call that gets the list, or a slice of it, may have taken the freed pointers out.
@(private = "file")
freed_list_changed :: proc(f: ^Flow, call: ^ast.Call_Expr) {
	for arg in call.args {
		expr := ast.unparen_expr(arg)
		if unary, is_unary := expr.derived.(^ast.Unary_Expr); is_unary {
			expr = ast.unparen_expr(unary.expr)
		}
		if slice, is_slice := expr.derived.(^ast.Slice_Expr); is_slice {
			expr = slice.expr
		}
		freed_list_written(f, expr)
	}
}

@(private = "file")
freed_list_written :: proc(f: ^Flow, list: ^ast.Expr) {
	if place, ok := place_of(f.c, list); ok {
		delete_key(&f.state.facts, list_key(place))
		elements := Place{place.entity, strings.concatenate({place.path, "["})}
		forget(&f.state, elements)
		freed_unlink(f, elements)
	}
}

// --- what is freed ---

freed_release :: proc(f: ^Flow, e: Event, target: ^ast.Expr, place: Place) {
	fact, known := f.state.facts[place]
	if known && fact.kind == int(Freed_Fact.Freed) {
		report(
			f.c,
			e.node.pos,
			"`%s` is freed twice, %s on line %d",
			text_of(f.c, target),
			fact.maybe ? "on some paths first" : "first",
			line_of(f.c, fact.at),
		)
		return
	}
	freed_returned(f, place)
	freed_end(f, place, e.node.pos.offset)
}

freed_returned :: proc(f: ^Flow, place: Place) {
	for result in returned_values(f.returning) {
		view := view_of(f.c, result) or_else View{of = result}
		returned := place_of(f.c, view.of) or_continue
		if returned == place &&
		   view.of != unwrap(result) &&
		   !is_plain_memory(type_of(f.c, view.of)) {
			continue // a growing list: `stale` says it
		}
		fact, known := f.state.facts[returned]
		shows := known && (fact.kind == int(Freed_Fact.Alias) || fact.kind == int(Freed_Fact.View))
		if returned == place {
			text :=
				view.of == result ? "it" : strings.concatenate({"`", text_of(f.c, view.of), "`"})
			report(
				f.c,
				result.pos,
				"`%s` is returned here, but a `defer` frees %s first",
				text_of(f.c, result),
				text,
			)
		} else if shows && fact.other == place {
			text, owner := text_of(f.c, result), place_name(f.c, place)
			report(
				f.c,
				result.pos,
				"`%s` is returned here, but a `defer` frees `%s` first, whose memory it shows",
				text,
				owner,
			)
		}
	}
}

// Marks a place and all its copies as freed.
freed_end :: proc(f: ^Flow, place: Place, at: int) {
	fact, known := f.state.facts[place]
	owner := known && fact.kind == int(Freed_Fact.Alias) ? fact.other : place
	freed := Fact {
		kind = int(Freed_Fact.Freed),
		at   = at,
	}
	copies: [dynamic]Place
	for key, other in f.state.facts {
		if other.kind != int(Freed_Fact.Alias) && other.kind != int(Freed_Fact.View) {
			continue
		}
		if other.kind == int(Freed_Fact.View) {
			if other.other == owner || other.other == place {
				append(&copies, key)
			}
			continue
		}
		if is_within(owner, other.other) {
			append(
				&copies,
				Place {
					key.entity,
					strings.concatenate({key.path, owner.path[len(other.other.path):]}),
				},
			)
		}
		if is_within(owner, key) && owner != key { 	// part of a copied struct
			rest := owner.path[len(key.path):]
			append(
				&copies,
				Place{other.other.entity, strings.concatenate({other.other.path, rest})},
			)
		}
	}
	for copy in copies {
		f.state.facts[copy] = freed
	}
	f.state.facts[owner] = freed
	f.state.facts[place] = freed
}

owns_memory :: proc(type: string) -> bool {
	return is_pointer(type) || element_type(type) != "" || type == "string" || type == "cstring"
}
