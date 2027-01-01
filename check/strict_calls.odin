package odin_lint

import "core:fmt"
import "core:odin/ast"
import "core:path/filepath"
import "core:strings"

// What a procedure of the core library does with memory.
Core_Effect :: enum {
	Fresh, // returns new memory, owned by the caller
	Borrow, // returns a part of its first argument
	Temp, // returns temporary memory
	Write, // may grow what its first argument points to
	Destroy, // frees what its first argument points to
	Read, // reads its arguments, and returns only plain values
	Close, // takes its first argument over and frees it
	Advance, // returns the next part of the text its first argument points to, and shortens that text
}

Core_Proc :: struct {
	name:   string, // its folder below core and its own name, not the one of a group it is in or an alias for it
	effect: Core_Effect,
}

// Each was read, down to what it calls: none of them keeps an argument, and what it returns is what its effect says on
// every way out. So the effect is all a caller can notice. One that returns its argument on some ways and new memory on
// others, such as `strings.replace_all`, has no effect here and is refused.
// The rest of the packages in TRUSTED_CORE may be called with plain values and text, when they return plain values.
@(rodata)
CORE_PROCS := []Core_Proc {
	{"strings.clone", .Fresh}, {"strings.concatenate", .Fresh}, {"strings.join", .Fresh}, {"strings.repeat", .Fresh},
	{"strings.to_lower", .Fresh}, {"strings.to_upper", .Fresh}, {"strings.clone_from_bytes", .Fresh},
	{"strings.clone_to_cstring", .Fresh}, {"strings.reverse", .Fresh}, {"strings.builder_make", .Fresh},
	{"strings.builder_make_none", .Fresh}, {"strings.builder_make_len", .Fresh}, {"strings.builder_make_len_cap", .Fresh},
	{"strings.trim", .Borrow}, {"strings.trim_space", .Borrow}, {"strings.trim_left", .Borrow}, {"strings.trim_right", .Borrow},
	{"strings.trim_prefix", .Borrow}, {"strings.trim_suffix", .Borrow}, {"strings.trim_null", .Borrow},
	{"strings.trim_left_space", .Borrow}, {"strings.trim_right_space", .Borrow}, {"strings.partition", .Borrow},
	{"strings.cut", .Borrow}, {"strings.substring", .Borrow}, {"strings.to_string", .Borrow},
	{"strings.builder_destroy", .Destroy}, {"strings.builder_reset", .Write}, {"strings.builder_grow", .Write},
	{"strings.write_string", .Write}, {"strings.write_byte", .Write}, {"strings.write_rune", .Write},
	{"strings.write_int", .Write}, {"strings.write_bytes", .Write}, {"strings.write_quoted_string", .Write},
	{"strings.pop_byte", .Write}, {"strings.pop_rune", .Write},
	{"fmt.aprint", .Fresh}, {"fmt.aprintln", .Fresh}, {"fmt.aprintf", .Fresh}, {"fmt.aprintfln", .Fresh},
	{"fmt.tprint", .Temp}, {"fmt.tprintln", .Temp}, {"fmt.tprintf", .Temp}, {"fmt.tprintfln", .Temp},
	{"fmt.bprint", .Borrow}, {"fmt.bprintln", .Borrow}, {"fmt.bprintf", .Borrow}, {"fmt.bprintfln", .Borrow},
	{"fmt.sbprint", .Write}, {"fmt.sbprintln", .Write}, {"fmt.sbprintf", .Write}, {"fmt.sbprintfln", .Write},
	{"fmt.ctprint", .Temp}, {"fmt.ctprintf", .Temp}, {"fmt.ctprintfln", .Temp},
	{"slice.clone", .Fresh}, {"mem.zero_slice", .Borrow},
	{"slice.contains", .Read}, {"slice.linear_search", .Read}, {"slice.equal", .Read}, {"slice.has_prefix", .Read},
	{"strings.builder_len", .Read}, {"strings.truncate_to_byte", .Borrow}, {"strings.truncate_to_rune", .Borrow},
	{"strings.split_iterator", .Advance}, {"strings.split_lines_iterator", .Advance}, {"strings.fields_iterator", .Advance},
	{"reflect.struct_tag_get", .Borrow}, {"reflect.struct_tag_lookup", .Borrow},
	{"path/filepath.join", .Fresh}, {"path/filepath.clean", .Fresh}, {"os.join_path", .Fresh}, {"os.clean_path", .Fresh},
	{"os.base", .Borrow}, {"os.dir", .Borrow}, {"os.stem", .Borrow}, {"os.ext", .Borrow},
	{"os.read_entire_file_from_path", .Fresh}, {"os.read_entire_file_from_file", .Fresh},
	{"os.get_executable_path", .Fresh}, {"os.open", .Fresh}, {"os.close", .Close}, {"os.read", .Read}, {"os.read_at", .Read},
	{"os.write", .Read}, {"os.write_at", .Read}, {"os.write_string", .Read}, {"os.seek", .Read}, {"os.file_size", .Read},
	{"os.flush", .Read}, {"os.sync", .Read},
}

// The name of a procedure in CORE_PROCS, "" for one that is not declared in `core`.
@(private = "file")
core_name :: proc(w: ^Walker, callee: Callee) -> string {
	file := w.c.sem.entities[callee.entity].file
	folder := filepath.dir(w.c.sem.files[file]) if file >= 0 else ""
	core := strings.concatenate({w.types.outside.root, "/core"})
	return fmt.aprintf("%s.%s", folder[len(core) + 1:], callee.name) if is_below(folder, core) else ""
}

// Argument `i` of a call, whatever way it was written.
Argument :: struct {
	node:  ^ast.Expr,
	value: Value,
	given: bool,
}

call_values :: proc(w: ^Walker, call: ^ast.Call_Expr, want: string) -> []Value {
	one :: proc(v: Value) -> []Value {
		out := make([]Value, 1)
		out[0] = v
		return out
	}
	c := w.c
	called := ast.unparen_expr(call.expr)
	if tag, is_tag := called.derived.(^ast.Tag_Expr); is_tag {
		called = ast.unparen_expr(tag.expr)
	}
	if directive, is_directive := called.derived.(^ast.Basic_Directive); is_directive {
		switch directive.name {
		case "load":
			return one({type = "[]u8" if len(call.args) < 2 else written_type(c, call.args[1]), static = true, at = len(w.events)})
		case "config":
			return one(value_of(w, call.args[1], want))
		case "assert", "panic", "defined", "exists", "hash", "location", "caller_location":
			return one(plain("int"))
		}
		no(w, call, "strict mode does not know #%s", directive.name)
		return one(plain("int"))
	}
	if is_type_expr(c, called) {
		if len(call.args) != 1 {
			for arg in call.args {
				value_of(w, arg)
			}
			return one(plain(written_type(c, called)))
		}
		return one(cast_value(w, value_of(w, call.args[0]), written_type(c, called), call, false))
	}
	if lit, is_lit := called.derived.(^ast.Proc_Lit); is_lit {
		return call_strict(w, call, w.lits[lit], "", want)
	}
	callee, ok := callee_of(c, call)
	if !ok {
		no(w, call, "strict mode cannot tell what this calls")
		return one(plain("int"))
	}
	e := &c.sem.entities[callee.entity]
	if !one_meaning(w, called) {
		return results_plain(w, callee.type)
	}
	if e.kind == .Builtin {
		// What a builtin does is known by its name, and the checked code can give it another: `min :: intrinsics.mem_zero`.
		for other in w.checks {
			if other.exported.file == e.file {
				no(w, call, "%s is another name for a builtin: call it by its own", callee.called)
				return one(plain("int"))
			}
		}
		return builtin_values(w, call, callee, want)
	}
	if e.kind != .Procedure {
		return call_unknown(w, call, callee)
	}
	if p, found := w.procs[{e.file, e.offset}]; found {
		return call_strict(w, call, p, callee.type, want)
	}
	file := c.sem.files[e.file] if e.file >= 0 else ""
	if callee.pkg == "runtime" {
		return runtime_values(w, call, callee, want)
	}
	if strings.contains(file, "/core/") || strings.contains(file, "/base/") || w.trusted[callee.pkg] {
		return core_values(w, call, callee)
	}
	no(w, call, "%s is not checked: it has to be part of the checked package", callee.name)
	return results_plain(w, callee.type)
}

@(private = "file")
results_plain :: proc(w: ^Walker, type: string) -> []Value {
	types := results_of(type)
	out := make([]Value, len(types))
	for t, i in types {
		out[i] = {
			type   = result_type(t),
			static = kind(w, result_type(t)) != .Plain,
			at     = len(w.events),
		}
	}
	return out
}

// The results of a call, with the type parameters replaced by what the arguments make them.
@(private = "file")
results_bound :: proc(w: ^Walker, call: ^ast.Call_Expr, type: string, args: []Argument) -> []Value {
	bound: map[string]string
	open := strings.index_byte(type, '(')
	close := open < 0 ? -1 : matching_paren(type, open)
	in_order := true
	for arg in call.args {
		_, is_pair := arg.derived.(^ast.Field_Value)
		in_order &&= !is_pair
	}
	if close >= 0 && in_order {
		params := split_types(type[open + 1:close])
		for p, i in params {
			if i < len(args) {
				bind(w, &bound, result_type(p), args[i].value.type)
			}
		}
	}
	results := results_plain(w, type)
	for &v in results {
		name := strings.trim_prefix(v.type, "$")
		if to, found := bound[name]; found {
			v.type = to
			v.static = kind(w, to) != .Plain
		} else {
			// "$[LANES]E" and "#simd[LANES]E"
			lanes := strings.trim_prefix(name, "#simd")
			if !strings.has_prefix(lanes, "[") || strings.has_prefix(lanes, "[]") {
				continue
			}
			if to, found = bound[strings.trim_prefix(element_type(lanes), "$")]; found {
				v.type = fmt.aprintf("%s%s", name[:len(name) - len(element_type(lanes))], to)
				v.static = kind(w, v.type) != .Plain
			}
		}
	}
	return results
}

// Matches the type of a parameter, like `$T/[]$E`, with that of its argument.
@(private = "file")
bind :: proc(w: ^Walker, bound: ^map[string]string, pattern, type: string) {
	if type == "" || strings.has_prefix(type, "untyped") && len(bound) > 0 {
		return
	}
	pattern := pattern
	if strings.has_prefix(pattern, "$") {
		slash := strings.index_byte(pattern, '/')
		name := pattern[1:slash] if slash >= 0 else pattern[1:]
		if name not_in bound || strings.has_prefix(bound[name], "untyped") {
			bound[name] = type
		}
		if slash < 0 {
			return
		}
		pattern = pattern[slash + 1:]
	}
	if strings.has_prefix(pattern, "#simd[") {
		bind(w, bound, element_type(pattern[len("#simd"):]), element_type(strings.trim_prefix(shape(w, type), "#simd")))
	} else if strings.has_prefix(pattern, "matrix[") {
		bind(w, bound, element_type(pattern[len("matrix"):]), element_type(strings.trim_prefix(shape(w, type), "matrix")))
	} else if strings.has_prefix(pattern, "[") {
		bind(w, bound, element_type(pattern), element_type(shape(w, type)))
	}
}

// "name: T" or "T"
@(private = "file")
result_type :: proc(t: string) -> string {
	colon := strings.index(t, ": ")
	return t[colon + 2:] if colon >= 0 && !strings.contains_any(t[:colon], "([{") else t
}

@(private = "file")
is_temp :: proc(w: ^Walker, e: ^ast.Expr) -> bool {
	field, is_field := ast.unparen_expr(e).derived.(^ast.Selector_Expr)
	if !is_field || field.field.name != "temp_allocator" {
		return false
	}
	_, is_context := field.expr.derived.(^ast.Implicit)
	return is_context
}

// The value of argument `k`. In `f(g(), x)` all results of `g` are arguments, unless it may be called without its last
// one, which the semantics do not tell. Every argument after the first result would be taken for another, so this is
// refused, except where the second result cannot be an argument: nothing is left for it, or not the right type.
@(private = "file")
argument_value :: proc(w: ^Walker, call: ^ast.Call_Expr, k: int, arg: ^ast.Expr, want: string, params: []string) -> Value {
	given := values_of(w, arg, want)
	if len(given) < 2 {
		return given[0] if len(given) > 0 else {}
	}
	spread := len(given) > 2 || kind(w, given[1].type) != .Plain
	if k + 1 < len(call.args) && len(call.args) < len(params) {
		next := shape(w, params[k + 1])
		refers := strings.has_prefix(next, "^") || strings.has_prefix(next, "[]") || next == "string" || next == "Allocator"
		spread ||= !refers
	}
	if spread {
		no(w, arg, "strict mode cannot tell which arguments the results of this call are")
	}
	return given[0]
}

// The types of the parameters in the type of a procedure.
@(private = "file")
params_in :: proc(type: string) -> []string {
	open := strings.index_byte(type, '(')
	close := open < 0 ? -1 : matching_paren(type, open)
	return split_types(type[open + 1:close]) if close >= 0 && close < len(type) else nil
}

// The arguments in the order they were written, `context.temp_allocator` left out.
@(private = "file")
plain_arguments :: proc(w: ^Walker, call: ^ast.Call_Expr) -> (args: []Argument, temp: bool) {
	list: [dynamic]Argument
	params := params_in(type_of(w.c, call.expr))
	for arg, k in call.args {
		value := arg
		want := params[k] if k < len(params) else "" // what a `{a, b}` is
		if pair, is_pair := arg.derived.(^ast.Field_Value); is_pair {
			value, want = pair.value, ""
		}
		if strings.contains_any(want, "$.") {
			want = ""
		}
		if is_temp(w, value) {
			temp = true
			continue
		}
		append(&list, Argument{value, argument_value(w, call, k, value, want, params), true})
	}
	for a in list {
		still_good(w, a.value, a.node)
	}
	return list[:], temp
}

// A call through a value. What can be stored in one does nothing that matters: see check_proc_value.
@(private = "file")
call_unknown :: proc(w: ^Walker, call: ^ast.Call_Expr, callee: Callee) -> []Value {
	_, _ = plain_arguments(w, call) // for what it reports about them
	values_of(w, call.expr)
	out := results_plain(w, callee.type)
	for v in out {
		if kind(w, v.type) != .Plain {
			no(w, call, "strict mode cannot tell what the result of a call through a value points into")
		}
	}
	return out
}

// `volatile_load(p)`, `atomic_add(p, x)` and the like read or write one value through a pointer, as `p^` does, and keep
// nothing. So they are safe where `p^` is, as long as that value holds no reference: one stored here would get no owner.
@(private = "file")
through_memory :: proc(w: ^Walker, call: ^ast.Call_Expr, callee: Callee) -> (out: []Value, ok: bool) {
	if len(call.args) == 0 || is_type_expr(w.c, call.args[0]) {
		return
	}
	for arg in call.args {
		if _, is_pair := arg.derived.(^ast.Field_Value); is_pair {
			return
		}
	}
	to := value_of(w, call.args[0])
	pointer := shape(w, to.type)
	if !strings.has_prefix(pointer, "^") || kind(w, pointer[1:]) != .Plain {
		return
	}
	for arg in call.args[1:] {
		if kind(w, value_of(w, arg, pointer[1:]).type) != .Plain {
			return
		}
	}
	still_good(w, to, call.args[0])
	for root in to.roots {
		check_alive(w, root, call.args[0], false)
	}
	if strings.contains(callee.name, "compare_exchange") {
		out = make([]Value, 2)
		out[1] = plain("bool")
	} else {
		out = make([]Value, 1)
	}
	out[0] = plain(pointer[1:])
	return out, true
}

// The procedures on vectors that touch memory take a pointer, or a vector of them. Every other one computes its result
// from its arguments alone, so when those hold no reference the result holds none either.
@(private = "file")
lanes_value :: proc(w: ^Walker, call: ^ast.Call_Expr, callee: Callee) -> (out: Value, ok: bool) {
	name := strings.trim_prefix(callee.name, "simd_")
	if name == "deinterleave" || len(call.args) == 0 { 	// it returns several
		return
	}
	types: [dynamic]string
	for arg in call.args {
		type := written_type(w.c, arg) if is_type_expr(w.c, arg) else value_of(w, arg).type
		if kind(w, type) != .Plain {
			return
		}
		append(&types, type)
	}
	type := types[1] if name == "select" && len(types) > 1 else types[0]
	if name == "extract" || strings.has_prefix(name, "reduce_") {
		type = element_type(strings.trim_prefix(shape(w, type), "#simd"))
	}
	return plain(type), true
}

@(private = "file")
builtin_values :: proc(w: ^Walker, call: ^ast.Call_Expr, callee: Callee, want: string) -> []Value {
	one :: proc(v: Value) -> []Value {
		out := make([]Value, 1)
		out[0] = v
		return out
	}
	switch callee.called {
	case "len", "cap":
		if len(call.args) == 1 && !is_type_expr(w.c, call.args[0]) {
			places, type, static := places_of(w, call.args[0])
			if !static {
				read_spots(w, places, type, call.args[0], false)
			}
		}
		return one(plain("int"))
	case "size_of", "align_of", "offset_of", "offset_of_member", "offset_of_selector", "offset_of_by_string", "type_of", "typeid_of", "type_info_of":
		return one(plain("int"))
	case "count_ones", "count_zeros", "count_trailing_zeros", "count_leading_zeros", "reverse_bits", "byte_swap", "sqrt", "fused_mul_add", "min", "max", "abs", "clamp", "swizzle", "real", "imag", "conj", "complex", "quaternion", "transpose", "outer_product", "hadamard_product", "matrix_flatten", "jmag", "kmag", "expand_values":
		type := want
		found: bool
		for arg in call.args {
			if is_type_expr(w.c, arg) {
				type, found = written_type(w.c, arg), true
				continue
			}
			v := value_of(w, arg, want)
			if kind(w, v.type) != .Plain {
				no(w, arg, "strict mode does not know %s on a %s", callee.called, v.type)
			}
			if !found && !strings.has_prefix(v.type, "untyped") {
				type, found = v.type, true
			}
		}
		return one(plain(type if type != "" else "int"))
	}
	if strings.has_prefix(callee.name, "volatile_") || strings.has_prefix(callee.name, "atomic_") || strings.has_prefix(callee.name, "unaligned_") || strings.has_prefix(callee.name, "non_temporal_") {
		if out, ok := through_memory(w, call, callee); ok {
			return out
		}
	} else if callee.pkg == "simd" || strings.has_prefix(callee.name, "simd_") {
		if out, ok := lanes_value(w, call, callee); ok {
			return one(out)
		}
	}
	no(w, call, "strict mode does not follow %s", callee.called)
	return one(plain("int"))
}

// All that a procedure given `v` can return a borrow of: what it points into and, when there are references in that, what
// those point into.
@(private = "file")
reached_by :: proc(w: ^Walker, v: Value) -> []Spot {
	t := shape(w, v.type)
	inner := strings.trim_prefix(t, "^") if strings.has_prefix(t, "^") else element_type(t)
	if t == "string" || t == "cstring" || inner != "" && kind(w, inner) == .Plain {
		return v.roots
	}
	return through_views(w, at_paths(v.roots, "*"))
}

// The places a parameter's place stands for at a call.
@(private = "file")
at_call :: proc(w: ^Walker, v: Value, path: string) -> []Spot {
	if path == "" {
		return v.src
	}
	if kind(w, v.type) == .Ref {
		if path[0] == '^' {
			return at_paths(v.roots, path[1:])
		}
		return at_paths(v.roots, "*")
	}
	if len(v.src) > 0 {
		return at_paths(v.src, path)
	}
	return at_paths(v.roots, "*")
}

@(private = "file")
call_strict :: proc(w: ^Walker, call: ^ast.Call_Expr, p: ^Strict_Proc, type, want: string) -> []Value {
	args := make([]Argument, len(p.params))
	rest: [dynamic]Value // of a variadic parameter
	temp: bool
	next: int
	params := params_in(type)
	for arg, at in call.args {
		value := arg
		i := next
		if pair, is_pair := arg.derived.(^ast.Field_Value); is_pair {
			value = pair.value
			for param, k in p.params {
				if param.name == text_of(w.c, pair.field) {
					i = k
				}
			}
		} else {
			next += 1
		}
		if is_temp(w, value) {
			temp = true
			continue
		}
		if i < len(args) && p.params[i].variadic && call.ellipsis.pos.offset == 0 {
			next = i
			append(&rest, argument_value(w, call, at, value, element_type(p.params[i].type), params))
			args[i] = {value, {}, true}
			continue
		}
		if i >= len(args) {
			no(w, call, "strict mode cannot match the arguments of %s", p.name)
			return results_plain(w, type)
		}
		v := argument_value(w, call, at, value, p.params[i].type, params)
		if v.empty {
			v.type = p.params[i].type
		}
		args[i] = {value, v, true}
	}
	for &a, i in args {
		if !a.given {
			k := kind(w, p.params[i].type)
			a = {call, {type = p.params[i].type, static = k == .Ref, empty = k == .Owner, at = len(w.events)}, false}
			continue
		}
		if p.params[i].variadic && len(rest) > 0 {
			for v in rest {
				still_good(w, v, a.node) // one argument can free what an earlier one points into
			}
			id := node_var(w, call, true)
			var := declare(w, id)
			a.value = {
				type = p.params[i].type,
				at   = len(w.events),
			}
			roots := make([]Spot, 1)
			roots[0] = {id, ""}
			a.value.roots = roots
			var.owned = false
			for v in rest {
				for r in v.roots {
					var.roots[r] = true
				}
			}
		}
	}
	for a in args {
		if !still_good(w, a.value, a.node) {
			return results_plain(w, type)
		}
		// Nothing the procedure can reach may be gone.
		for root in a.value.roots {
			check_alive(w, root, a.node, true)
		}
	}
	// It was checked as if its arguments had nothing to do with each other.
	effects: for list in ([2][]Spot{keys_of(p.summary.events), keys_of(p.summary.dead)}) {
		for e in list {
			for a, j in args {
				if int(e.var) == j || kind(w, a.value.type) == .Plain {
					continue
				}
				places := e.var == TEMP.var ? held_place(e) : at_call(w, args[e.var].value, e.path)
				for place in places {
					for root in through_views(w, a.value.roots) {
						if r, _ := relate(place, root); r != .Apart {
							no(w, a.node, "%s changes %s, which argument %d also reaches", p.name, name_of(w, place), j + 1)
							break effects
						}
					}
				}
			}
		}
	}
	results := make([]Value, len(p.results))
	types := results_of(type)
	for r, i in p.summary.results {
		v := Value {
			type = p.results[i].type,
		}
		if len(types) == len(results) {
			v.type = result_type(types[i])
		}
		if kind(w, v.type) == .Plain {
			results[i] = v
			continue
		}
		switch {
		case r.owned && temp:
			v.roots = held_place(TEMP)
		case r.owned:
			v.fresh = true
		case r.borrowed:
			for root in keys_of(r.roots) {
				if root.var == TEMP.var {
					v.roots = union_places(v.roots, held_place(root))
				} else {
					v.roots = union_places(v.roots, root.path == "" ? args[root.var].value.src : at_call(w, args[root.var].value, root.path))
				}
			}
			v.roots = through_views(w, v.roots)
			v.static = r.static || len(v.roots) == 0
		case r.static:
			v.static = true
		case:
			v.empty = true
		}
		results[i] = v
	}
	if temp && (len(p.summary.events) > 0 || len(p.summary.dead) > 0) {
		no(w, call, "%s changes memory that is given to it, so it must not get the temporary allocator", p.name)
	}
	for d in keys_of(p.summary.dead) {
		if d.var == TEMP.var {
			continue
		}
		a := args[d.var]
		why := fmt.aprintf("freed or moved by %s", p.name)
		if d.path == "" {
			take(w, a.value, a.node, why)
			continue
		}
		if a.value.fresh || a.value.empty {
			continue
		}
		places := at_call(w, a.value, d.path)
		if len(places) == 0 {
			no(w, a.node, "a literal cannot be %s", why)
		}
		for place in places {
			if change(w, place, a.node, why) {
				mark_dead(w, place, fmt.aprintf("%s on line %d", why, call.pos.line))
			}
		}
	}
	for e in keys_of(p.summary.events) {
		if e.var == TEMP.var {
			event(w, e, call, fmt.aprintf("freed by %s", p.name))
			continue
		}
		a := args[e.var]
		if e.path == "" || a.value.fresh || a.value.empty {
			continue // with its own storage: `dead` says it
		}
		places := at_call(w, a.value, e.path)
		if len(places) == 0 {
			no(w, a.node, "a literal cannot be changed by %s", p.name)
		}
		for place in places {
			change(w, place, a.node, fmt.aprintf("changed by %s", p.name))
		}
	}
	for &v in results {
		v.at = len(w.events)
	}
	return results
}

held_place :: proc(p: Spot) -> []Spot {
	out := make([]Spot, 1)
	out[0] = p
	return out
}

// A new value, or one in temporary memory.
@(private = "file")
allocated :: proc(w: ^Walker, type: string, temp: bool) -> Value {
	v := Value {
		type  = type,
		fresh = !temp,
		at    = len(w.events),
	}
	if temp {
		v.roots = held_place(TEMP)
	}
	return v
}

// The storage the first argument, a pointer, points to.
@(private = "file")
pointed :: proc(w: ^Walker, call: ^ast.Call_Expr) -> (places: []Spot, type: string, ok: bool) {
	if len(call.args) == 0 {
		return
	}
	if unary, is_unary := ast.unparen_expr(call.args[0]).derived.(^ast.Unary_Expr); is_unary && unary.op.kind == .And {
		static: bool
		places, type, static = places_of(w, unary.expr)
		if static {
			places = held_place({GLOBAL, ""})
		}
		return places, type, true
	}
	v := value_of(w, call.args[0])
	t := shape(w, v.type)
	if !strings.has_prefix(t, "^") {
		no(w, call.args[0], "strict mode expected a pointer here")
		return
	}
	if v.static || len(v.roots) == 0 {
		return held_place({GLOBAL, ""}), t[1:], true
	}
	return v.roots, t[1:], true
}

@(private = "file")
revive_elements :: proc(w: ^Walker, p: Spot) {
	for d in keys_of(w.s.dead) {
		if r, _ := relate(p, d); r == .Holds {
			delete_key(&w.s.dead, d)
		}
	}
}

@(private = "file")
runtime_values :: proc(w: ^Walker, call: ^ast.Call_Expr, callee: Callee, want: string) -> []Value {
	one :: proc(v: Value, more: ..Value) -> []Value {
		out := make([]Value, 1 + len(more))
		out[0] = v
		copy(out[1:], more)
		return out
	}
	now := len(w.events)
	args := call.args
	// `loc =` and allocators do nothing here, but have to be read.
	named: [dynamic]^ast.Expr
	temp: bool
	for i := 0; i < len(args); {
		pair, is_pair := args[i].derived.(^ast.Field_Value)
		value := pair.value if is_pair else args[i]
		if is_temp(w, value) {
			temp = true
		} else if is_pair {
			append(&named, value)
		} else {
			i += 1
			continue
		}
		args = args[:i]
	}
	if len(args) + len(named) + (1 if temp else 0) != len(call.args) {
		no(w, call, "strict mode follows this call only with the named arguments last")
		return results_plain(w, callee.type)
	}
	for e in named {
		if kind(w, value_of(w, e).type) != .Plain {
			no(w, e, "strict mode does not know this argument")
		}
	}
	rest_plain :: proc(w: ^Walker, args: []^ast.Expr) {
		for arg in args {
			if kind(w, value_of(w, arg).type) != .Plain {
				no(w, arg, "strict mode does not know this argument")
			}
		}
	}
	err := plain("Allocator_Error")
	switch callee.called {
	case "make", "new":
		if len(args) == 0 || !is_type_expr(w.c, args[0]) {
			break
		}
		type := written_type(w.c, args[0])
		if callee.called == "new" {
			type = fmt.aprintf("^%s", type)
		}
		if k := kind(w, type); k == .Raw || k == .Unknown {
			no(w, call, "strict mode cannot follow a %s", type)
		}
		rest_plain(w, args[1:])
		return one(allocated(w, type, temp), err)
	case "new_clone":
		if len(args) == 0 {
			break
		}
		v := value_of(w, args[0])
		take(w, v, args[0], "stored elsewhere")
		return one(allocated(w, fmt.aprintf("^%s", v.type), temp), err)
	case "delete", "free":
		if len(args) == 0 || temp {
			break
		}
		// What it holds may be gone already: that is how a list of owned things is freed.
		places, type, static := places_of(w, args[0])
		v := static ? Value{type = type, static = true, at = now} : read_spots(w, places, type, args[0], false)
		rest_plain(w, args[1:])
		if v.static || len(v.src) > 0 || len(v.roots) > 0 || kind(w, v.type) == .Raw {
			take(w, v, args[0], "freed")
		}
		return one(err)
	case "free_all":
		if !temp || len(args) > 0 {
			break
		}
		event(w, {TEMP.var, ""}, call, "freed")
		return one(err)
	case "assert", "assertf", "panic", "panicf", "ensure", "ensuref", "unimplemented", "unimplementedf":
		for arg in args {
			value_of(w, arg)
		}
		if strings.has_prefix(callee.called, "panic") || strings.has_prefix(callee.called, "unimplemented") {
			w.s.reachable = false
		}
		return nil
	case "card":
		rest_plain(w, args)
		return one(plain("int"))
	case "copy", "copy_slice", "copy_from_string":
		if len(args) != 2 {
			break
		}
		to := value_of(w, args[0])
		from := value_of(w, args[1])
		still_good(w, to, args[0])
		element := element_type(shape(w, to.type))
		if kind(w, element) != .Plain {
			no(w, call, "copy gives what a %s holds a second owner", element)
		}
		if to.static && len(to.roots) == 0 {
			no(w, call, "a literal cannot be written to")
		}
		_ = from
		return one(plain("int"))
	case "append", "append_elem", "append_elems", "append_string", "append_nothing", "inject_at", "assign_at", "append_elem_string", "append_elems_string":
		places, type, ok := pointed(w, call)
		if !ok {
			break
		}
		held := Value{roots = places, at = now}
		element := element_type(shape(w, type))
		owns := kind(w, element) != .Plain
		values: [dynamic]Value
		for arg in args[1:] {
			v := value_of(w, arg, element)
			if owns && v.type != "" && kind(w, v.type) != .Plain && call.ellipsis.pos.offset != 0 {
				no(w, arg, "this gives what the elements hold a second owner")
			}
			append(&values, v)
		}
		still_good(w, held, args[0], false)
		for v, i in values {
			still_good(w, v, args[i + 1])
			if owns {
				take(w, v, args[i + 1], "stored elsewhere")
			}
		}
		for p in places {
			change(w, p, call, "grown")
			check_alive(w, p, call, false)
		}
		return one(plain("int"), err)
	case "clear", "clear_dynamic_array", "clear_map", "reserve", "resize", "non_zero_resize", "non_zero_reserve", "shrink", "ordered_remove", "unordered_remove", "remove_range", "pop", "pop_safe", "pop_front", "pop_front_safe", "delete_key":
		places, type, ok := pointed(w, call)
		if !ok || strings.has_prefix(callee.called, "non_zero") {
			break
		}
		t := shape(w, type)
		for arg in args[1:] {
			value_of(w, arg)
		}
		for p in places {
			check_alive(w, p, call, strings.has_prefix(callee.called, "pop"))
			change(w, p, call, "resized" if callee.called != "clear" else "cleared")
			if callee.called == "clear" {
				revive_elements(w, p)
			}
		}
		element := element_type(t)
		k := kind(w, element)
		switch callee.called {
		case "pop", "pop_safe", "pop_front", "pop_front_safe":
			return one({type = element, fresh = k != .Plain, at = len(w.events)}, plain("bool"))
		case "delete_key":
			for p in places {
				check_alive(w, p, call, true)
			}
			key := t[4:matching_square(t, 3)]
			return one({type = key, fresh = kind(w, key) != .Plain, at = len(w.events)}, {type = element, fresh = k != .Plain, at = len(w.events)})
		}
		return one(err)
	}
	no(w, call, "strict mode does not know %s used this way", callee.called)
	return results_plain(w, callee.type)
}

// `split_iterator(&text, sep)` and the like: what they return, and what is left in `text`, are both parts of what `text`
// was. That is a borrow of the same memory, so only the result needs roots. It must be a local that borrows: an owner
// would lose the start of its memory, which is what has to be freed.
@(private = "file")
next_part :: proc(w: ^Walker, call: ^ast.Call_Expr, callee: Callee) -> []Value {
	results := results_plain(w, callee.type)
	for arg in call.args[1:] {
		_ = still_good(w, value_of(w, arg), arg)
	}
	text: Value
	if unary, is_unary := ast.unparen_expr(call.args[0]).derived.(^ast.Unary_Expr); is_unary && unary.op.kind == .And {
		if name, is_name := ast.unparen_expr(unary.expr).derived.(^ast.Ident); is_name {
			v, is_local := w.s.vars[entity_at(w.c, name.pos.offset)]
			text = value_of(w, name)
			if is_local && !v.owned && !v.by_ref && len(text.src) == 0 && !text.fresh && still_good(w, text, name) {
				results[0].roots, results[0].static = text.roots, text.static
				results[0].at = len(w.events)
				return results
			}
		}
	}
	no(w, call.args[0], "strict mode follows %s only for a local variable that borrows its text", callee.name)
	return results
}

@(private = "file")
core_values :: proc(w: ^Walker, call: ^ast.Call_Expr, callee: Callee) -> []Value {
	name := fmt.aprintf("%s.%s", callee.pkg, callee.called)
	in_core := core_name(w, callee)
	for entry in CORE_PROCS {
		if entry.name != in_core {
			continue
		}
		if entry.effect == .Advance {
			return next_part(w, call, callee)
		}
		if entry.effect == .Write || entry.effect == .Destroy {
			results := results_plain(w, callee.type)
			places, _, ok := pointed(w, call)
			if !ok {
				return results
			}
			held := Value{roots = places, at = len(w.events)}
			for arg in call.args[1:] {
				v := value_of(w, arg)
				for p in places {
					for root in v.roots {
						if r, _ := relate(p, root); r != .Apart {
							no(w, arg, "%s changes %s while it reads this from it", name, name_of(w, p))
						}
					}
				}
			}
			still_good(w, held, call.args[0], false)
			for p in places {
				check_alive(w, p, call, true)
				if change(w, p, call, "freed" if entry.effect == .Destroy else "written to") && entry.effect == .Destroy {
					mark_dead(w, p, fmt.aprintf("freed on line %d", call.pos.line))
				}
			}
			for &v in results {
				v.at = len(w.events)
			}
			return results
		}
		args, temp := plain_arguments(w, call)
		results := results_bound(w, call, callee.type, args)
		if (in_core == "slice.clone" || in_core == "mem.zero_slice") && len(args) > 0 && kind(w, element_type(shape(w, args[0].value.type))) != .Plain {
			no(w, call, "strict mode follows %s only for elements that own nothing", name)
		}
		if entry.effect == .Close {
			// As with `free`. A file that is also in another place is refused there: this one was its owner.
			if len(call.args) != 1 || len(args) != 1 {
				no(w, call, "strict mode does not know %s used this way", name)
			} else {
				take(w, args[0].value, args[0].node, "closed")
			}
		}
		for &v in results {
			if kind(w, v.type) == .Plain {
				continue
			}
			#partial switch entry.effect {
			case .Fresh:
				if in_core == "slice.clone" && len(args) > 0 {
					v.type = fmt.aprintf("[]%s", element_type(shape(w, args[0].value.type)))
				}
				v = allocated(w, v.type, temp)
			case .Temp:
				v = allocated(w, v.type, true)
			case .Borrow:
				v.static = false
				if len(args) > 0 {
					v.roots = args[0].value.roots
					v.static = args[0].value.static
				}
			case:
				no(w, call, "strict mode does not know who owns what %s returns", name)
			}
		}
		return results
	}
	args, _ := plain_arguments(w, call)
	results := results_bound(w, call, callee.type, args)
	if w.types.outside.root == "" {
		no(w, call, "strict mode cannot find the library that %s comes from", name)
		return results
	}
	trusted := w.trusted[callee.pkg]
	if strings.contains(callee.type, "rawptr") || strings.contains(callee.type, "[^]") {
		no(w, call, "%s takes or returns memory of no known size", name)
		return results
	}
	for a in args {
		k := kind(w, a.value.type)
		if k == .Plain || trusted {
			continue
		}
		t := shape(w, a.value.type)
		prints := strings.contains(callee.type, "..any") || strings.contains(callee.type, "[]any")
		if !prints && t != "string" && t != "cstring" && !(strings.has_prefix(t, "[]") && kind(w, element_type(t)) == .Plain) {
			no(w, a.node, "strict mode does not know what %s does with a %s", name, a.value.type)
		}
	}
	for &v in results {
		if kind(w, v.type) == .Plain {
			continue
		}
		if !trusted {
			no(w, call, "strict mode does not know who owns what %s returns", name)
			continue
		}
		v.static = true
		for a in args {
			v.roots = union_places(v.roots, reached_by(w, a.value))
			v.static &&= len(a.value.roots) == 0
		}
	}
	return results
}
