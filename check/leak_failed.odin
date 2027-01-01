package odin_lint

// Part of the rule `leak`: a call that failed gave nothing to free. The last of several results says so (`ok` is
// false, `err` is not nil), or the memory itself is nil.

import "core:odin/ast"

// True when the error variable of the allocation still speaks of it at `at`: no later call has filled it again.
leak_tells :: proc(s: ^Leak_Survey, allocation: Leak_Allocation, at: int) -> bool {
	for offset, name in s.errors {
		if name == allocation.error && allocation.pos.offset < offset && offset < at {
			return false
		}
	}
	return allocation.error != ""
}

// Past a condition that says an allocation failed, there is nothing to free.
leak_branch :: proc(f: ^Flow, s: ^Leak_Survey, cond: ^ast.Expr, holds: bool) {
	if cond == nil {
		return
	}
	failed := make([dynamic]Place, context.temp_allocator)
	for place, fact in f.state.facts {
		allocation := s.allocations[fact.at] or_continue
		if fact.kind != LEAK_OWNED {
			continue
		}
		if leak_says_empty(s.c, cond, allocation.name, holds, false) ||
		   (leak_tells(s, allocation, cond.pos.offset) &&
				   leak_says_empty(s.c, cond, allocation.error, holds, true)) {
			append(&failed, place)
		}
	}
	for place in failed {
		delete_key(&f.state.facts, place)
	}
}

// True when `cond` coming out as `holds` means that `name` is false, nil, or an error that is set. With
// `is_error`, nil is the good outcome.
leak_says_empty :: proc(c: ^Check, cond: ^ast.Expr, name: string, holds, is_error: bool) -> bool {
	#partial switch e in cond.derived {
	case ^ast.Ident:
		return e.name == name && !holds
	case ^ast.Paren_Expr:
		return leak_says_empty(c, e.expr, name, holds, is_error)
	case ^ast.Unary_Expr:
		return e.op.kind == .Not && leak_says_empty(c, e.expr, name, !holds, is_error)
	case ^ast.Binary_Expr:
		#partial switch e.op.kind {
		case .Cmp_And, .Cmp_Or:
			left := leak_says_empty(c, e.left, name, holds, is_error)
			right := leak_says_empty(c, e.right, name, holds, is_error)
			// Both sides came out the same way when `&&` holds or `||` fails; else either may have decided it.
			certain := holds == (e.op.kind == .Cmp_And)
			return certain ? left || right : left && right
		case .Gt:
			return(
				!is_error &&
				!holds &&
				text_of(c, e.right) == "0" &&
				leak_is_len(c, e.left, name) \
			)
		case .Cmp_Eq, .Not_Eq:
			same := holds == (e.op.kind == .Cmp_Eq)
			if !is_error && same && text_of(c, e.right) == "0" {
				return leak_is_len(c, e.left, name)
			}
			if text_of(c, e.left) != name {
				return false
			}
			switch text_of(c, e.right) {
			case "nil", ".None", "{}", "0":
				return same != is_error
			case "false":
				return same
			case "true":
				return !same
			}
			return same && is_error // one certain error
		}
	}
	return false
}

// `len(name)`
@(private = "file")
leak_is_len :: proc(c: ^Check, expr: ^ast.Expr, name: string) -> bool {
	call, ok := expr.derived.(^ast.Call_Expr)
	return(
		ok &&
		len(call.args) == 1 &&
		text_of(c, call.expr) == "len" &&
		text_of(c, call.args[0]) == name \
	)
}
