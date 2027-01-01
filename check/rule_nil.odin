/*
nil: a pointer that can be nil, followed before anything looked at it. Rust has no such pointer: it returns an Option.

A pointer can be nil when it comes from:
- a procedure whose only result is a pointer and that says `return nil` somewhere (see `has_return_nil`), or that hands
  on what can be nil (nil_handed.odin), also in `core:` and other packages (nil_library.odin);
- `&m[key]` on a map, which is nil when the key is missing. Left alone when the procedure looked the key up, stored it or
  loops over the map before;
- a procedure that returns a pointer and whether it worked, when nothing looked at the second (nil_status.odin);
- `... or_else nil`;
- a local variable, or a pointer field of a local struct, that was set to nil or to nothing and to no other value since.

Followed means here, or in a procedure of the package that follows it on every way out. A comparison or a copy ends the
fact, and so does passing the pointer to a procedure, as the check may be there.

Does not see: a variable that only some paths set, as the program may know which, and a field of a struct that another
procedure filled. In a `@(test)` only what was never set is reported: following nil fails the test, as it should.
In `p := find(a)` and then `if p == nil {p = find(b)}`, `b` is taken as a default that is always there.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

Nil_Kind :: enum {
	Handed, // it came from something that can give nil
	Unset, // it is nil
	Unchecked, // as Handed, until the variable `other` is read, which says whether the call worked
}

Nil_Run :: struct {
	causes:    map[int]string, // why a value can be nil, by its offset
	passed:    map[int]Fact, // what was known of an argument or result when it was read, by its offset
	addressed: map[Place]map[Place]Fact, // what was known of `x` and its fields when `&x` was taken
	exposed:   map[i32]bool, // variables whose address was taken: anyone may set them
	loops:     []Loop_Span,
	fallbacks: []Fallback,
	test:      bool, // the procedure is a test: following nil there fails it, which is what a test is for
	uses:      bool, // the procedure has a `using`, so fields can be set by their bare names
	returned:  ^string, // when the run is there to find out why the result can be nil
}

rule_nil :: proc(c: ^Check) {
	for p in c.procs {
		if !is_inactive(c, p.lit) {
			run := Nil_Run {
				test = p.test,
			}
			run_nil(c, p.lit, &run)
		}
	}
}

run_nil :: proc(c: ^Check, lit: ^ast.Proc_Lit, run: ^Nil_Run) {
	run.loops = loops_of(lit)
	run.fallbacks = fallbacks_of(c, lit)
	run.uses = strings.contains(text_of(c, lit), "using ")
	f := Flow {
		c        = c,
		on_event = nil_event,
		lit      = lit,
		user     = run,
	}
	if run.returned != nil {
		nil_named_results(&f)
	}
	exec(&f, lit.body)
}

@(private = "file")
nil_event :: proc(f: ^Flow, e: Event) {
	#partial switch e.kind {
	case .Write:
		if e.has_place && e.several {
			nil_unchecked(f, e)
		}
		if !e.has_place || e.ranged || e.several {
			return
		}
		nil_unset(f, e)
		if e.rhs == nil || !is_pointer(type_of(f.c, e.node)) {
			return
		}
		if cause := nil_source(f, e.rhs); cause != "" && !is_fallback(f, e) {
			f.state.facts[e.place] = Fact{at = e.rhs.pos.offset}
		}
	case .Read:
		nil_read(f, e)
	case .Address:
		if e.has_place {
			nil_exposed(f, e.place)
		}
	case .Return:
		nil_returned(f, e.results)
	case .Branch:
		nil_was_given(f, e)
	case .Call:
		nil_passed(f, e.call)
		if e.use != .Deref && e.use != .Index {
			return
		}
		callee, known := callee_of(f.c, e.call)
		if e.use == .Index && known && declared_of(f.c, callee.entity).several {
			return // `for x in next(&it)`: the loop looks at the other result
		}
		if cause := nil_source(f, e.call); cause != "" {
			report(f.c, e.call.pos, "the result is followed here, but it can be nil: %s", cause)
		}
	}
}

@(private = "file")
nil_read :: proc(f: ^Flow, e: Event) {
	run := (^Nil_Run)(f.user)
	nil_checked(f, e.place)
	fact, known := f.state.facts[e.place]
	if e.use == .Arg || e.use == .Return {
		delete_key(&run.passed, e.node.pos.offset)
	}
	if !known {
		return
	}
	delete_key(&f.state.facts, e.place)
	#partial switch e.use {
	case .Arg, .Return:
		run.passed[e.node.pos.offset] = fact
	case .Deref, .Index:
		if is_sure(run, fact, e.node.pos.offset) {
			text := text_of(f.c, e.node)
			why, line := nil_why(f, fact), line_of(f.c, fact.at)
			report(f.c, e.node.pos, "`%s` is followed here, but it %s on line %d", text, why, line)
		}
	}
}

// Says it for a message that ends with the line.
nil_why :: proc(f: ^Flow, fact: Fact) -> string {
	if fact.kind == int(Nil_Kind.Unset) {
		return "is nil: nothing set it since it was made"
	}
	return strings.concatenate({"can be nil: ", (^Nil_Run)(f.user).causes[fact.at]})
}

// Why a value can be nil, "" when it cannot or this does not know.
nil_source :: proc(f: ^Flow, value: ^ast.Expr) -> (cause: string) {
	if (^Nil_Run)(f.user).test {
		return
	}
	#partial switch e in ast.unparen_expr(value).derived {
	case ^ast.Call_Expr:
		callee, ok := callee_of(f.c, e)
		if !ok || is_end_of_appended(f, callee, e) {
			return
		}
		several: bool
		cause, several = nil_result(f.c, callee)
		if several && cause != "" {
			cause = strings.concatenate({cause, ", and nothing looks at whether it worked"})
		}
	case ^ast.Or_Else_Expr:
		if !is_nil_literal(e.y) {
			return
		}
		cause = "it has an `or_else nil`"
	case ^ast.Unary_Expr:
		index, ok := ast.unparen_expr(e.expr).derived.(^ast.Index_Expr)
		if e.op.kind != .And || !ok || !is_map(type_of(f.c, index.expr)) || is_key_known(f, index) {
			return
		}
		cause = strings.concatenate({"the key may not be in `", text_of(f.c, index.expr), "`"})
	}
	if cause != "" {
		(^Nil_Run)(f.user).causes[value.pos.offset] = cause
	}
	return
}

is_nil_literal :: proc(e: ^ast.Expr) -> bool {
	ident, ok := ast.unparen_expr(e).derived.(^ast.Ident)
	return ok && ident.name == "nil"
}

@(private = "file")
is_map :: proc(type: string) -> bool {
	return strings.has_prefix(strings.trim_prefix(type, "^"), "map[")
}

// Whether the procedure, before `m[key]`, has `in m`, a loop over `m` included, or another `m[key]`. By text.
@(private = "file")
is_key_known :: proc(f: ^Flow, index: ^ast.Index_Expr) -> bool {
	before := f.c.file.src[f.lit.pos.offset:index.pos.offset]
	container := text_of(f.c, index.expr)
	return(
		strings.contains(before, strings.concatenate({"in ", container})) ||
		strings.contains(before, text_of(f.c, index)) ||
		strings.contains(before, strings.concatenate({"map_insert(&", container})) \
	)
}
