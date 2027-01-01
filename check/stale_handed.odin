/*
Part of `stale`: a call that gets a list and a pointer into it, `hit(&world, &world.items[i])`. If the called
procedure changes the list and then uses the pointer, each side looks right on its own. So the called procedure
runs once more, this time knowing where its pointer points. It has to be in the same file.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

// One such call, kept until every procedure of the file ran by itself. What is found after that is due to the call.
Handed :: struct {
	call:  ^ast.Call_Expr,
	arg:   ^ast.Expr, // the pointer or slice
	to:    Proc,
	start: map[Place]Fact, // what the called procedure knows when it starts
}

// Calls of `f`'s procedure that hand over a pointer into a list the called procedure can reach.
note_handed :: proc(f: ^Flow, call: ^ast.Call_Expr) {
	callee, known := callee_of(f.c, call)
	if !known || callee.pkg != f.c.file.pkg_name {
		return
	}
	to, found := proc_named(f.c, callee.name)
	if !found {
		return
	}
	params := param_places(f.c, to.lit)
	if len(params) < len(call.args) {
		return
	}
	for arg, i in call.args {
		fact := borrow_of(f, arg) or_continue
		inside := seen_by_callee(f, call, params, fact.other) or_continue
		start: map[Place]Fact
		if spare, has := f.state.facts[reserved_key(fact.other)]; has {
			start[reserved_key(inside)] = spare
		}
		fact.other = inside
		start[params[i]] = fact
		note(f, {call, arg, to, start})
	}
}

@(private = "file")
note :: proc(f: ^Flow, handed: Handed) {
	noted := &(^Stale_Run)(f.user).noted
	for other in noted {
		if other.arg == handed.arg {
			return
		}
	}
	append(noted, handed)
}

// Runs the called procedures of all noted calls. A run can note further calls, each at most once.
report_handed :: proc(c: ^Check, run: ^Stale_Run) {
	for i := 0; i < len(run.noted); i += 1 {
		handed := run.noted[i]
		before := len(c.findings)
		run_stale(c, handed.to.lit, handed.start, run)
		if len(c.findings) == before {
			continue
		}
		line := c.findings[before].line
		resize(&c.findings, before)
		report(
			c,
			handed.arg.pos,
			"`%s` gets `%s` and can change the list it points into before it uses it on line %d: pass the index instead",
			text_of(c, handed.call.expr),
			text_of(c, handed.arg),
			line,
		)
	}
}

// The list that a pointer or a slice points into.
borrow_of :: proc(f: ^Flow, value: ^ast.Expr) -> (fact: Fact, ok: bool) {
	expr := ast.unparen_expr(value)
	#partial switch e in expr.derived {
	case ^ast.Unary_Expr:
		if e.op.kind != .And {
			return
		}
		fact = reach(f, e.expr) or_return
	case ^ast.Slice_Expr:
		fact = reach(f, expr) or_return
	case:
		if !is_reference(type_of(f.c, expr)) {
			return
		}
		fact = held(f, expr) or_return
	}
	return fact, is_borrow(fact)
}

// The place under which the called procedure knows `list`: part of a parameter, or a global variable.
@(private = "file")
seen_by_callee :: proc(f: ^Flow, call: ^ast.Call_Expr, params: []Place, list: Place) -> (place: Place, ok: bool) {
	if e, known := entity(f.c, list.entity); known && e.pkg != "" {
		return list, true
	}
	for arg, i in call.args {
		passed := argument_place(f.c, arg) or_continue
		if is_within(list, passed) {
			return {params[i].entity, strings.trim_prefix(list.path[len(passed.path):], "^")}, true
		}
	}
	return
}

// The only procedure of the file with this name.
@(private = "file")
proc_named :: proc(c: ^Check, name: string) -> (found: Proc, ok: bool) {
	for p in c.procs {
		if p.name != name {
			continue
		}
		if ok {
			return {}, false
		}
		found, ok = p, true
	}
	return found, ok && !is_inactive(c, found.lit)
}

// The parameters of a procedure, in order. One without a name has the entity -1.
param_places :: proc(c: ^Check, lit: ^ast.Proc_Lit) -> []Place {
	places: [dynamic]Place
	if lit.type.params == nil {
		return nil
	}
	for field in lit.type.params.list {
		for name in field.names {
			place := place_of(c, name) or_else Place{-1, ""}
			append(&places, place)
		}
	}
	return places[:]
}
