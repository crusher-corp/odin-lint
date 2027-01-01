/*
Nil pointers on their way between procedures, for the rule `nil`: results that hand on the nil of another procedure,
pointers given to a procedure that follows them, and variables and fields that nothing has set yet.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

Loop_Span :: struct {
	start, end: int,
}

@(private = "file")
Result :: struct {
	cause:   string,
	library: string, // the same for a procedure of another package, and then the whole sentence
	running: bool,
}

@(private = "file")
the_results: map[i32]^Result

// Why the first result of a procedure can be nil, "" when it cannot or this does not know.
nil_result :: proc(c: ^Check, callee: Callee) -> (cause: string, several: bool) {
	declared := declared_of(c, callee.entity)
	several = declared.several
	if declared.can_be_nil {
		return strings.concatenate({"`", callee.called, "` has a `return nil`"}), several
	}
	known, has := the_results[callee.entity]
	if !has {
		known = new(Result)
		the_results[callee.entity] = known
		home, found := home_of(c, callee.entity)
		if !found {
			e := entity(c, callee.entity) or_else nil
			if e != nil && e.file >= 0 && len(declared.hands_on) > 0 {
				known.library = library_nil(c.sem.files[e.file], int(e.offset), callee.called)
			}
			return known.library, several
		}
		if pointer, _ := gives_pointer(home.lit); !pointer {
			return
		}
		known.running = true
		run := Nil_Run {
			returned = &known.cause,
		}
		run_nil(home.c, home.lit, &run) // `home.c` is a second copy of the file, so nothing is reported twice
		known.running = false
	}
	if known.library != "" {
		return known.library, several
	}
	if known.running || known.cause == "" {
		return
	}
	return strings.concatenate({"`", callee.called, "` hands on what can be nil: ", known.cause}),
		several
}

// Keeps why the returned value can be nil, if this run is there to find that out.
nil_returned :: proc(f: ^Flow, results: []^ast.Expr) {
	run := (^Nil_Run)(f.user)
	if run.returned == nil || run.returned^ != "" {
		return
	}
	if len(results) == 0 {
		for name in result_names(f) {
			if place, ok := place_of(f.c, name); ok && place in f.state.facts {
				run.returned^ = why_returned(run, f.state.facts[place])
			}
			return
		}
		return
	}
	value := results[0]
	if fact, known := run.passed[value.pos.offset]; known {
		run.returned^ = why_returned(run, fact)
		return
	}
	if choice, ok := ast.unparen_expr(value).derived.(^ast.Ternary_If_Expr); ok {
		if is_nil_literal(choice.x) || is_nil_literal(choice.y) {
			run.returned^ = strings.concatenate({"`", text_of(f.c, value), "`"})
		}
		return
	}
	run.returned^ = nil_source(f, value)
}

@(private = "file")
why_returned :: proc(run: ^Nil_Run, fact: Fact) -> string {
	return(
		fact.kind == int(Nil_Kind.Unset) ? "a variable that not every path sets" : run.causes[fact.at] \
	)
}

// A call whose procedure follows what it gets, on every way out.
nil_passed :: proc(f: ^Flow, call: ^ast.Call_Expr) {
	effects, callee, known := call_effects(f.c, call)
	if !known {
		return
	}
	run := (^Nil_Run)(f.user)
	for effect in effects {
		if effect.kind != .Uses || !effect.certain || effect.unless_nil || effect.param < 0 {
			continue
		}
		arg := argument_at(f.c, call, effect.param, callee.entity) or_continue
		fact, has := run.passed[arg.pos.offset]
		name := text_of(f.c, arg)
		if effect.place.path == "" {
			if !takes_pointer(f.c, callee.entity, effect.param) {
				continue // nil is an empty slice, map or procedure
			}
			if is_nil_literal(arg) {
				report(f.c, arg.pos, "`%s` follows this pointer, but it is nil", callee.called)
				continue
			}
			if !has && nil_source(f, arg) != "" {
				fact, has = Fact {
						at = arg.pos.offset,
					}, true
			}
		} else {
			place := place_at_call(f.c, call, effect, callee.entity) or_continue
			fact, has = known_at(f, arg, place)
			name = place_name(f.c, place)
		}
		if has && is_sure(run, fact, arg.pos.offset) {
			why, line := nil_why(f, fact), line_of(f.c, fact.at)
			report(
				f.c,
				arg.pos,
				"`%s` follows `%s`, but it %s on line %d",
				callee.called,
				name,
				why,
				line,
			)
		}
	}
}

// Is this parameter declared `^T`?
@(private = "file")
takes_pointer :: proc(c: ^Check, callee: i32, param: int) -> bool {
	home, known := home_of(c, callee)
	if !known {
		return false
	}
	at := 0
	for field in home.lit.type.params.list {
		if at += max(len(field.names), 1); param < at {
			if field.type == nil {
				return false // `p := DEFAULT`
			}
			_, is_pointer := field.type.derived.(^ast.Pointer_Type)
			return is_pointer
		}
	}
	return false
}

// What is known of a place that a call reaches through this argument.
@(private = "file")
known_at :: proc(f: ^Flow, arg: ^ast.Expr, place: Place) -> (fact: Fact, ok: bool) {
	if unary, is_unary := ast.unparen_expr(arg).derived.(^ast.Unary_Expr); is_unary {
		base := place_of(f.c, unary.expr) or_return
		return (^Nil_Run)(f.user).addressed[base][place]
	}
	return f.state.facts[place]
}

// A variable or field was set to nil or to nothing. Only a local variable and the fields of a local struct: what is
// behind a pointer can be set by anyone.
nil_unset :: proc(f: ^Flow, e: Event) {
	run := (^Nil_Run)(f.user)
	variable, known := entity(f.c, e.place.entity)
	if !known || variable.pkg != "" || e.place.entity in run.exposed {
		return
	}
	type := type_of(f.c, e.node)
	unset := Fact {
		kind = int(Nil_Kind.Unset),
		at   = e.node.pos.offset,
	}
	if is_pointer(type) {
		if e.place.path == "" && (e.rhs == nil || is_nil_literal(e.rhs)) {
			f.state.facts[e.place] = unset
		}
		return
	}
	literal: ^ast.Comp_Lit
	if e.rhs != nil {
		literal = ast.unparen_expr(e.rhs).derived.(^ast.Comp_Lit) or_else nil
		if literal == nil {
			return
		}
	}
	if run.uses || e.place.path != "" {
		return
	}
	for name in pointers_of_type(f.c, type) {
		if literal == nil || !is_given(f.c, literal, type, name) {
			f.state.facts[{e.place.entity, strings.concatenate({".", name})}] = unset
		}
	}
}

// Whether a struct literal gives a field a value other than nil.
@(private = "file")
is_given :: proc(c: ^Check, literal: ^ast.Comp_Lit, type, name: string) -> bool {
	names := fields_of_type(c, type)
	for elem, i in literal.elems {
		if field, is_field := elem.derived.(^ast.Field_Value); is_field {
			if text_of(c, field.field) == name {
				return !is_nil_literal(field.value)
			}
		} else if i < len(names) && names[i] == name {
			return !is_nil_literal(elem)
		}
	}
	return false
}

// `&x`: from now on `x` can be set by others.
nil_exposed :: proc(f: ^Flow, place: Place) {
	run := (^Nil_Run)(f.user)
	run.exposed[place.entity] = true
	taken: map[Place]Fact
	for key, fact in f.state.facts {
		if is_within(key, place) && fact.kind == int(Nil_Kind.Unset) {
			taken[key] = fact
		}
	}
	for key in taken {
		delete_key(&f.state.facts, key)
	}
	run.addressed[place] = taken
}

// A variable that only some paths left nil is not reported, nor one from before a loop: in a later turn it may be set.
is_sure :: proc(run: ^Nil_Run, fact: Fact, at: int) -> bool {
	if fact.kind != int(Nil_Kind.Unset) {
		return true
	}
	for loop in run.loops {
		if loop.start <= at && at < loop.end && fact.at < loop.start {
			return false
		}
	}
	return !fact.maybe
}

loops_of :: proc(lit: ^ast.Proc_Lit) -> []Loop_Span {
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		#partial switch n in node.derived {
		case ^ast.For_Stmt, ^ast.Range_Stmt:
			append((^[dynamic]Loop_Span)(v.data), Loop_Span{node.pos.offset, node.end.offset})
		}
		return v
	}
	loops: [dynamic]Loop_Span
	v := ast.Visitor{visit, &loops}
	ast.walk(&v, lit.body)
	return loops[:]
}
