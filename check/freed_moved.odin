/*
Part of the rule `freed`: `mem.resize` and `realloc` may move the memory, and then the old pointer is freed. When they
fail the old memory is still there, so the fact ends where the error is found to be set, or is handed on.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

// What a call that moves memory is given.
moved_from :: proc(c: ^Check, call: ^ast.Call_Expr) -> (target: ^ast.Expr, ok: bool) {
	callee := callee_of(c, call) or_return
	if len(call.args) == 0 {
		return
	}
	switch callee.pkg {
	case "mem":
		return call.args[0], strings.has_prefix(callee.called, "resize")
	case "libc", "posix":
		return call.args[0], callee.called == "realloc"
	}
	return
}

// The facts it makes have `from` set, and `other` once the error has a name.
moved_call :: proc(f: ^Flow, e: Event) {
	old, moves := moved_from(f.c, e.call)
	if !moves {
		return
	}
	place, ok := place_of(f.c, old)
	if !ok {
		return
	}
	at := e.call.pos.offset
	freed_end(f, place, at)
	for _, &fact in f.state.facts {
		if fact.kind == int(Freed_Fact.Freed) && fact.at == at {
			fact.from = at
		}
	}
}

// `new, err := mem.resize(old, ...)`: the old pointer depends on `err` from here on.
moved_error :: proc(f: ^Flow, e: Event) {
	if !e.several || e.result != 1 {
		return
	}
	call, is_call := ast.unparen_expr(e.rhs).derived.(^ast.Call_Expr)
	if !is_call {
		return
	}
	if _, moves := moved_from(f.c, call); !moves {
		return
	}
	for _, &fact in f.state.facts {
		if fact.kind == int(Freed_Fact.Freed) && fact.from == call.pos.offset {
			fact.other = e.place
		}
	}
}

// Past a condition that says the call failed, the old memory is still there.
moved_branch :: proc(f: ^Flow, e: Event) {
	if e.node == nil {
		return
	}
	kept: [dynamic]Place
	for place, fact in f.state.facts {
		if fact.kind != int(Freed_Fact.Freed) || fact.from == 0 {
			continue
		}
		failed: bool
		if e.failed {
			call, is_call := ast.unparen_expr(e.node).derived.(^ast.Call_Expr)
			failed = is_call && call.pos.offset == fact.from
		} else if fact.other != {} {
			failed = leak_says_empty(f.c, e.node, place_name(f.c, fact.other), e.holds, true)
		} else {
			// `or_return` put the error in a named result, which a deferred statement looks at.
			for name in result_names(f) {
				failed ||= leak_says_empty(f.c, e.node, text_of(f.c, name), e.holds, true)
			}
		}
		if failed {
			append(&kept, place)
		}
	}
	for place in kept {
		delete_key(&f.state.facts, place)
	}
}

// The error is looked at in a way this does not follow.
moved_error_read :: proc(f: ^Flow, error: Place) {
	kept: [dynamic]Place
	for place, fact in f.state.facts {
		if fact.kind == int(Freed_Fact.Freed) && fact.other == error {
			append(&kept, place)
		}
	}
	for place in kept {
		delete_key(&f.state.facts, place)
	}
}
