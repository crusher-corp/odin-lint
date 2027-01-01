/*
Part of the rule `logic`: calls whose arguments cannot be what was meant.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

logic_call :: proc(l: ^Logic, call: ^ast.Call_Expr) {
	component_twice(l, call.args)
	callee, ok := callee_of(l.c, call)
	if !ok {
		return
	}
	switch callee.pkg {
	case "fmt", "log", "testing":
		format_arguments(l, call, callee)
	case "mem", "intrinsics":
		copied_size(l, call, callee)
	case "strings":
		trimmed_word(l, call, callee)
	}
	if callee.type == "" || callee.pkg == "builtin" {
		narrowed(l, call, callee)
	}
	swapped_arguments(l, call)
}

// --- min, max and clamp ---

@(private = "file")
narrowed :: proc(l: ^Logic, call: ^ast.Call_Expr, callee: Callee) {
	args := call.args
	switch callee.called {
	case "clamp":
		if len(args) != 3 {
			return
		}
		low, is_low := fixed_of(l.c, args[1])
		high, is_high := fixed_of(l.c, args[2])
		if is_low && is_high && low.number > high.number {
			report(l.c, call.pos, "the lower limit `%s` is above the upper one `%s`", text_of(l.c, args[1]), text_of(l.c, args[2]))
		}
	case "min", "max":
		if len(args) != 2 {
			return
		}
		if is_same(l, args[0], args[1]) && is_plain(l.c, args[0]) {
			report(l.c, call.pos, "both arguments of `%s` are `%s`", callee.called, text_of(l.c, args[0]))
		}
		limit, inner, ok := limited(l, call)
		if !ok || inner == nil {
			return
		}
		other, _, is_limited := limited(l, inner)
		inner_callee := callee_of(l.c, inner) or_else {}
		if !is_limited || inner_callee.called != (callee.called == "min" ? "max" : "min") {
			return
		}
		if callee.called == "min" ? limit < other : limit > other {
			report(l.c, call.pos, "`%s` always gives %v, whatever the value", text_of(l.c, call), limit)
		}
	}
}

// Takes `min(10, x)` apart into 10 and `x`, which may be a call again.
@(private = "file")
limited :: proc(l: ^Logic, call: ^ast.Call_Expr) -> (limit: f64, inner: ^ast.Call_Expr, ok: bool) {
	if len(call.args) != 2 {
		return
	}
	for arg, i in call.args {
		if fixed, is_fixed := fixed_of(l.c, arg); is_fixed && fixed.text == "" {
			inner = ast.unparen_expr(call.args[1 - i]).derived.(^ast.Call_Expr) or_else nil
			return fixed.number, inner, true
		}
	}
	return
}

// --- sizes and sets ---

// `mem.copy(a, b, len(xs))` copies bytes, and `size_of(p)` is the size of the pointer.
@(private = "file")
copied_size :: proc(l: ^Logic, call: ^ast.Call_Expr, callee: Callee) {
	switch callee.called {
	case "copy", "copy_non_overlapping", "set", "zero", "mem_copy", "mem_copy_non_overlapping", "mem_zero", "compare_ptrs":
	case:
		return
	}
	size := ast.unparen_expr(call.args[len(call.args) - 1])
	if list, ok := length_of(l.c, size); ok {
		switch item := element_type(type_of(l.c, list)); item {
		case "", "u8", "i8", "byte", "bool", "b8":
		case:
			to := ast.unparen_expr(call.args[0])
			if inner, is_call := to.derived.(^ast.Call_Expr); is_call && len(inner.args) == 1 {
				to = inner.args[0] // `raw_data(xs)`
			}
			if !strings.has_suffix(type_of(l.c, to), item) {
				return // a list of bytes, one for each item of this one
			}
			report(l.c, size.pos, "`%s` counts items of type `%s`, and `%s` takes bytes", text_of(l.c, size), item, callee.called)
		}
		return
	}
	inner, is_call := size.derived.(^ast.Call_Expr)
	if !is_call || len(inner.args) != 1 {
		return
	}
	of, ok := callee_of(l.c, inner)
	if place, is_place := place_of(l.c, inner.args[0]); ok && is_place && place.entity >= 0 && of.called == "size_of" {
		if is_pointer(type_of(l.c, inner.args[0])) {
			report(l.c, size.pos, "`%s` is the size of the pointer, not of what it points at", text_of(l.c, size))
		}
	}
}

// `strings.trim_right(name, ".txt")` takes any of these letters off, in any order.
@(private = "file")
trimmed_word :: proc(l: ^Logic, call: ^ast.Call_Expr, callee: Callee) {
	switch callee.called {
	case "trim", "trim_left", "trim_right":
	case:
		return
	}
	if len(call.args) != 2 {
		return
	}
	set, ok := ast.unparen_expr(call.args[1]).derived.(^ast.Basic_Lit)
	if !ok || set.tok.kind != .String || len(set.tok.text) < 4 {
		return
	}
	letters := set.tok.text[1:len(set.tok.text) - 1]
	if strings.contains(letters, "abc") || strings.contains(letters, "ABC") {
		return // digits of base 16, the alphabet
	}
	words, twice := 0, false
	for letter, i in letters {
		words += letter >= 'a' && letter <= 'z' || letter >= 'A' && letter <= 'Z' ? 1 : 0
		twice ||= strings.index_rune(letters[:i], letter) >= 0
	}
	if strings.index_byte(letters, '\\') < 0 && words >= 2 && (twice || words >= 3) {
		report(
			l.c,
			set.pos,
			"`%s` takes off any of the letters %s, not the word: use `trim_prefix` or `trim_suffix`",
			callee.called,
			set.tok.text,
		)
	}
}

// --- formats ---

// The position of the format, for the procedures that take one.
@(private = "file")
format_at :: proc(callee: Callee) -> (at: int, ok: bool) {
	name := strings.trim_suffix(callee.called, "ln")
	switch callee.pkg {
	case "fmt":
		switch name {
		case "printf", "eprintf", "aprintf", "tprintf", "caprintf", "ctprintf", "panicf":
			return 0, true
		case "fprintf", "bprintf", "sbprintf", "wprintf", "assertf", "ensuref":
			return 1, true
		}
	case "log":
		switch name {
		case "debugf", "infof", "warnf", "errorf", "fatalf", "panicf":
			return 0, true
		case "logf", "assertf", "ensuref":
			return 1, true
		}
	case "testing":
		return 2, name == "expectf"
	}
	return
}

@(private = "file")
format_arguments :: proc(l: ^Logic, call: ^ast.Call_Expr, callee: Callee) {
	at, ok := format_at(callee)
	if !ok || len(call.args) <= at || call.ellipsis.kind == .Ellipsis {
		return // `..args`
	}
	format, is_literal := ast.unparen_expr(call.args[at]).derived.(^ast.Basic_Lit)
	if !is_literal || format.tok.kind != .String {
		return
	}
	given := 0
	for arg in call.args[at + 1:] {
		name, is_named := arg.derived.(^ast.Field_Value)
		if is_named && text_of(l.c, name.field) == "args" {
			return
		}
		given += is_named ? 0 : 1
	}
	wanted, is_known := verbs_in(format.tok.text)
	if is_known && wanted != given {
		report(l.c, format.pos, "this format has %d verbs and gets %d arguments", wanted, given)
	}
}

// How many arguments a format takes. Not known with `{}`, `%[1]d` and `%*d`.
@(private = "file")
verbs_in :: proc(format: string) -> (count: int, ok: bool) {
	if strings.contains_any(format, "{}") {
		return
	}
	for i := 0; i < len(format); i += 1 {
		if format[i] != '%' {
			continue
		}
		i += 1
		for i < len(format) && strings.index_byte("+-# 0123456789.", format[i]) >= 0 {
			i += 1
		}
		if i >= len(format) || format[i] == '[' || format[i] == '*' {
			return
		}
		count += format[i] == '%' ? 0 : 1
	}
	return count, true
}
