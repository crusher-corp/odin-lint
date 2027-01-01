/*
Part of `stale`: a procedure that takes `allocator := context.allocator` and returns memory from `context.allocator`,
because a call inside was not given `allocator`. It goes unnoticed until a caller passes another one: then the result
is freed with the wrong allocator, or never.

	copy.name = strings.clone(name) // `allocator` is missing
	return copy

- Nothing is said once `context.allocator` or `context` was set, nor about a text that tells what went wrong.
- Only calls that say in their own signature that they take an allocator count, so a procedure that always uses
  `context.allocator` is not followed.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

default_result :: proc(f: ^Flow, e: Event) {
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
		if fact, ok := default_inside(f, result); ok {
			report(
				f.c,
				pos_at(f.c, fact.at),
				"`%s` goes back to the caller with this memory from `context.allocator`, but this procedure takes `%s` for what it returns: pass `%s` here",
				text_of(f.c, result),
				allocator,
				allocator,
			)
		}
	}
}

// Where the memory from `context.allocator` in a place is noted.
default_key :: proc(place: Place) -> Place {
	return {place.entity, strings.concatenate({place.path, "#default"})}
}

// After `place = value`, or after `value` was put into the container `place`.
default_written :: proc(f: ^Flow, place: Place, value: ^ast.Expr) {
	if value == nil {
		return
	}
	if fact, ok := default_inside(f, value); ok {
		f.state.facts[default_key(place)] = fact
	}
}

// The memory from `context.allocator` that a value is, shows or holds: the earliest.
@(private = "file")
default_inside :: proc(f: ^Flow, value: ^ast.Expr) -> (first: Fact, ok: bool) {
	expr := unwrap(value)
	if expr == nil {
		return
	}
	if view, is_view := view_of(f.c, expr); is_view {
		expr = view.of
	}
	#partial switch e in expr.derived {
	case ^ast.Comp_Lit:
		for elem in e.elems {
			field, is_field := elem.derived.(^ast.Field_Value)
			if first, ok = default_inside(f, is_field ? field.value : elem); ok {
				return
			}
		}
		return
	case ^ast.Call_Expr:
		if !uses_default(f, e) {
			return
		}
		return {kind = int(Stale_Kind.Default), at = expr.pos.offset}, true
	}
	place := container_of(place_of(f.c, expr) or_return)
	for key, fact in f.state.facts {
		if fact.kind == int(Stale_Kind.Default) &&
		   is_within(key, place) &&
		   (!ok || fact.at < first.at) {
			first, ok = fact, true
		}
	}
	return
}

// Whether `call` allocates what it returns, could be given an allocator for it, and uses `context.allocator`.
@(private = "file")
uses_default :: proc(f: ^Flow, call: ^ast.Call_Expr) -> bool {
	callee := callee_of(f.c, call) or_return
	is_new := false
	switch callee.called {
	case "new", "new_clone", "make":
		is_new = is_memory_package(callee.pkg)
	}
	if !is_new {
		results := results_of(callee.type)
		if len(results) == 0 ||
		   !(owns_memory(results[0]) || strings.has_suffix(results[0], "Builder")) ||
		   !strings.contains(callee.type, "Allocator") {
			return false
		}
	}
	for arg in call.args {
		value := arg
		if field, is_field := arg.derived.(^ast.Field_Value); is_field {
			value = field.value
		}
		if is_allocator_value(f.c, value) {
			region, known := region_of(f, value)
			return known && region == DEFAULT
		}
	}
	region, known := context_region(f, DEFAULT, call.pos.offset)
	return known && region == DEFAULT
}
