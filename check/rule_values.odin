/*
values: a value that is certainly wrong where it is used, seen without running the program.

- A number, bool or pointer declared with `---` and read before every path to the read has set it. Rust refuses that too.
- A list that is certainly empty and is indexed, or whose length something is divided by.
- A union that certainly holds one type and is asserted to be another.
- The last two also where the value is handed to a procedure of the package that does this before any way out
  (demands.odin), as `largest(none[:])` does when `largest` starts with `xs[0]`.
- An index that leaves its list in the first or last turn of a loop over it (past_end.odin).
- The -1 of a search that found nothing, used as an index before anything looked at it (miss_index.odin).
- A length or an enum value read out of input, and a count that can be zero, used unlooked (unlooked.odin).
- A value out of JSON or CBOR that is asserted to be of some type (assumed_shape.odin).
- An array declared with `---`, filled up to a count and read whole (part_set.odin).

Anything that looks at a list or union, such as `len(xs)` or a type switch, ends what is known of it: the program may
know more than this does. So does a write, and taking its address.

Does not see: fields, global variables, and a struct or array declared with `---`, whose parts are set one by one.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

@(private = "file")
Value_Kind :: enum {
	Empty, // a list without items
	Variant, // a union whose type is known: the text in `Value_Run.types`, "nil" for none
	Unset, // declared with `---`. Last, as it also counts when it holds on some paths only
}

@(private = "file")
Value_Run :: struct {
	demands: map[int]Demand, // by the offset of the value that something is demanded of
	types:   map[int]string, // what a union holds, by the offset of its cause
	exposed: map[i32]bool, // variables whose address was taken: anyone may set them
	loops:   []Loop_Span,
}

rule_values :: proc(c: ^Check) {
	for p in c.procs {
		if is_inactive(c, p.lit) {
			continue
		}
		run := Value_Run {
			loops = loops_of(p.lit),
		}
		for demand in demands_in(c, p.lit) {
			run.demands[demand.of.pos.offset] = demand
		}
		f := Flow {
			c        = c,
			on_event = value_event,
			lit      = p.lit,
			user     = &run,
		}
		exec(&f, p.lit.body)
		past_end(c, p.lit)
		missed_index(c, p.lit)
		unlooked(c, p.lit)
		part_set(c, p.lit)
		assumed_shape(c, p.lit)
	}
}

@(private = "file")
value_event :: proc(f: ^Flow, e: Event) {
	run := (^Value_Run)(f.user)
	#partial switch e.kind {
	case .Write:
		value_written(f, e)
	case .Address:
		if e.has_place {
			run.exposed[e.place.entity] = true
			forget(&f.state, {e.place.entity, ""})
		}
	case .Read:
		value_read(f, e)
	case .Call:
		value_passed(f, e.call)
	}
}

@(private = "file")
value_written :: proc(f: ^Flow, e: Event) {
	run := (^Value_Run)(f.user)
	if !e.has_place ||
	   e.place.path != "" ||
	   e.ranged ||
	   e.several ||
	   e.place.entity in run.exposed {
		return
	}
	variable, known := entity(f.c, e.place.entity)
	if !known || variable.pkg != "" {
		return
	}
	type := type_of(f.c, e.node)
	at := e.rhs == nil ? e.node.pos.offset : e.rhs.pos.offset
	if e.rhs != nil {
		if _, is_undef := e.rhs.derived.(^ast.Undef); is_undef {
			if is_scalar(type) {
				f.state.facts[e.place] = Fact {
					kind = int(Value_Kind.Unset),
					at   = at,
				}
			}
			return
		}
	}
	if is_list(type) {
		if e.rhs == nil || is_empty_value(f, e.rhs) {
			f.state.facts[e.place] = Fact {
				kind = int(Value_Kind.Empty),
				at   = at,
			}
		}
		return
	}
	if held := e.rhs == nil ? "nil" : held_type(f, e.rhs, type); held != "" {
		run.types[at] = held
		f.state.facts[e.place] = Fact {
			kind = int(Value_Kind.Variant),
			at   = at,
		}
	}
}

@(private = "file")
value_read :: proc(f: ^Flow, e: Event) {
	run := (^Value_Run)(f.user)
	fact, known := f.state.facts[e.place]
	if !known {
		return
	}
	at := e.node.pos.offset
	name, line := text_of(f.c, e.node), line_of(f.c, fact.at)
	if fact.kind == int(Value_Kind.Unset) {
		delete_key(&f.state.facts, e.place)
		some := fact.maybe ? "on some way here " : ""
		report(
			f.c,
			e.node.pos,
			"`%s` is read here, but %snothing set it since the `---` on line %d",
			name,
			some,
			line,
		)
		return
	}
	demand, demanded := run.demands[at]
	is_about := (demand.kind == .Variant) == (fact.kind == int(Value_Kind.Variant))
	if demanded && is_about && is_certain(run, fact, at) {
		#partial switch demand.kind {
		case .Item:
			report(
				f.c,
				e.node.pos,
				"`%s` is indexed here, but it is empty since line %d",
				name,
				line,
			)
		case .Length:
			report(
				f.c,
				e.node.pos,
				"this divides by the length of `%s`, which is empty since line %d",
				name,
				line,
			)
		case .Variant:
			if held := run.types[fact.at]; is_other_type(held, demand.type) {
				report(
					f.c,
					e.node.pos,
					"`%s` is asserted to be `%s` here, but it holds `%s` since line %d",
					name,
					demand.type,
					held,
					line,
				)
			}
		}
	}
	if e.use != .Arg && !(e.use == .Index && !demanded) {
		delete_key(&f.state.facts, e.place)
	}
}

// Whether the fact holds on every path, and in every turn of a loop around the use.
@(private = "file")
is_certain :: proc(run: ^Value_Run, fact: Fact, at: int) -> bool {
	for loop in run.loops {
		if loop.start <= at && at < loop.end && fact.at < loop.start {
			return false
		}
	}
	return !fact.maybe
}

// A call of a procedure that demands something of what it gets, before any way out.
@(private = "file")
value_passed :: proc(f: ^Flow, call: ^ast.Call_Expr) {
	callee, known := callee_of(f.c, call)
	if !known || is_method_call(call) {
		return
	}
	if callee.pkg == "runtime" || entity(f.c, callee.entity).kind == .Builtin {
		if len(call.args) > 0 {
			if place, ok := place_of(f.c, call.args[0]); ok {
				forget(&f.state, place) // `len(xs)`: the program looks at it
			}
		}
		return
	}
	for demand in demands_on_params(f.c, callee.entity) {
		arg := argument_at(f.c, call, demand.param, callee.entity) or_continue
		name := text_of(demand.c, demand.of)
		line := line_of(demand.c, demand.of.pos.offset)
		if demand.kind == .Variant {
			held := certain_type(f, arg, demand.param_type)
			if held != "" && is_other_type(held, demand.type) {
				report(
					f.c,
					arg.pos,
					"`%s` asserts on line %d that `%s` is `%s`, but it is given `%s`",
					callee.called,
					line,
					name,
					demand.type,
					held,
				)
			}
		} else if is_certainly_empty(f, arg) {
			what := demand.kind == .Item ? "indexes" : "divides by the length of"
			report(
				f.c,
				arg.pos,
				"`%s` %s `%s` on line %d, but this is empty",
				callee.called,
				what,
				name,
				line,
			)
		}
	}
}

@(private = "file")
is_certainly_empty :: proc(f: ^Flow, value: ^ast.Expr) -> bool {
	if is_empty_value(f, value) {
		return true
	}
	place := place_of(f.c, value) or_return
	fact := f.state.facts[place] or_return
	return(
		fact.kind == int(Value_Kind.Empty) &&
		is_certain((^Value_Run)(f.user), fact, value.pos.offset) \
	)
}

// `nil`, `{}`, `""`, `make([dynamic]T)`, `make([]T, 0)`, and a slice of what is empty.
@(private = "file")
is_empty_value :: proc(f: ^Flow, value: ^ast.Expr) -> bool {
	#partial switch e in ast.unparen_expr(value).derived {
	case ^ast.Ident:
		return e.name == "nil"
	case ^ast.Comp_Lit:
		return len(e.elems) == 0 && (e.type == nil || is_list(text_of(f.c, e.type)))
	case ^ast.Basic_Lit:
		return e.tok.text == `""` || e.tok.text == "``"
	case ^ast.Slice_Expr:
		return is_list(type_of(f.c, e.expr)) && is_certainly_empty(f, e.expr)
	case ^ast.Call_Expr:
		callee := callee_of(f.c, e) or_return
		if callee.pkg != "runtime" || callee.called != "make" || len(e.args) == 0 {
			return false
		}
		if len(e.args) == 1 {
			return strings.has_prefix(text_of(f.c, e.args[0]), "[dynamic]")
		}
		return is_list(text_of(f.c, e.args[0])) && text_of(f.c, e.args[1]) == "0"
	}
	return false
}

// What the union given here certainly holds, "" when this does not know.
@(private = "file")
certain_type :: proc(f: ^Flow, value: ^ast.Expr, union_type: string) -> string {
	if held := held_type(f, value, union_type); held != "" {
		return held
	}
	run := (^Value_Run)(f.user)
	place, ok := place_of(f.c, value)
	fact, has := f.state.facts[place]
	if !ok ||
	   !has ||
	   fact.kind != int(Value_Kind.Variant) ||
	   !is_certain(run, fact, value.pos.offset) {
		return ""
	}
	return run.types[fact.at]
}

// The type of a value that becomes a union: "nil", or the type it has before, "" when it is that union already.
@(private = "file")
held_type :: proc(f: ^Flow, value: ^ast.Expr, union_type: string) -> string {
	if is_nil_literal(value) {
		return "nil"
	}
	type: string
	if literal, ok := ast.unparen_expr(value).derived.(^ast.Comp_Lit); ok {
		if literal.type == nil {
			return len(literal.elems) == 0 ? "nil" : ""
		}
		type = text_of(f.c, literal.type)
	} else {
		type = type_of(f.c, value)
	}
	return union_type == "" || bare_type(type) == bare_type(union_type) ? "" : type
}

@(private = "file")
is_other_type :: proc(held, asserted: string) -> bool {
	return bare_type(held) != bare_type(asserted) && (asserted != "?" || held == "nil")
}

// The type without the names of packages: one package writes `Hit`, another `game.Hit`.
@(private = "file")
bare_type :: proc(type: string) -> string {
	out := strings.builder_make()
	word := 0
	for i in 0 ..< len(type) {
		switch type[i] {
		case '.':
			resize(&out.buf, word)
			continue
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_':
		case:
			word = len(out.buf) + 1
		}
		strings.write_byte(&out, type[i])
	}
	return strings.to_string(out)
}

// A slice, dynamic array or string: what can be empty. An index into a map may always miss.
is_list :: proc(type: string) -> bool {
	return(
		strings.has_prefix(type, "[]") ||
		strings.has_prefix(type, "[dynamic]") ||
		type == "string" \
	)
}

@(private = "file")
is_scalar :: proc(type: string) -> bool {
	switch type {
	case "int", "uint", "uintptr", "bool", "rune", "rawptr", "cstring", "string", "typeid", "byte":
		return true
	case "i8", "i16", "i32", "i64", "i128", "u8", "u16", "u32", "u64", "u128", "f16", "f32", "f64":
		return true
	case "b8", "b16", "b32", "b64":
		return true
	}
	return is_pointer(type)
}
