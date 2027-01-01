/*
Part of `nil`: where the program has already dealt with nil, so that a pointer from a source of nil is not doubted.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

// The body of an `if p == nil`.
Fallback :: struct {
	span:    Loop_Span,
	pointer: string, // `p`, as written
}

fallbacks_of :: proc(c: ^Check, lit: ^ast.Proc_Lit) -> []Fallback {
	Search :: struct {
		c:         ^Check,
		fallbacks: [dynamic]Fallback,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		branch, is_if := node.derived.(^ast.If_Stmt)
		if !is_if || branch.cond == nil || branch.body == nil {
			return v
		}
		test, compares := ast.unparen_expr(branch.cond).derived.(^ast.Binary_Expr)
		if compares && test.op.kind == .Cmp_Eq && is_nil_literal(test.right) {
			search := (^Search)(v.data)
			span := Loop_Span{branch.body.pos.offset, branch.body.end.offset}
			append(&search.fallbacks, Fallback{span, text_of(search.c, test.left)})
		}
		return v
	}
	search := Search {
		c = c,
	}
	v := ast.Visitor{visit, &search}
	ast.walk(&v, lit.body)
	return search.fallbacks[:]
}

// `p := find(a)` and then `if p == nil {p = find(b)}`: `b` is the default. Another procedure's nil is still doubted.
is_fallback :: proc(f: ^Flow, write: Event) -> bool {
	call, is_call := ast.unparen_expr(write.rhs).derived.(^ast.Call_Expr)
	if !is_call {
		return false
	}
	at, target := write.node.pos.offset, text_of(f.c, write.node)
	for fallback in (^Nil_Run)(f.user).fallbacks {
		if at < fallback.span.start || fallback.span.end <= at || fallback.pointer != target {
			continue
		}
		before := f.c.file.src[f.lit.pos.offset:fallback.span.start]
		for sets in ([?]string{" := ", " = "}) {
			if strings.contains(before, strings.concatenate({target, sets, text_of(f.c, call.expr), "("})) {
				return true
			}
		}
	}
	return false
}

// `slice.last_ptr(lines[:])` after an `append` to `lines`, by text: then there is a last one. One in a branch counts
// too, as the program knows when it ran.
is_end_of_appended :: proc(f: ^Flow, callee: Callee, call: ^ast.Call_Expr) -> bool {
	if callee.pkg != "slice" || len(call.args) != 1 {
		return false
	}
	if callee.name != "last_ptr" && callee.name != "first_ptr" {
		return false
	}
	list, is_slice := ast.unparen_expr(call.args[0]).derived.(^ast.Slice_Expr)
	if !is_slice || list.low != nil || list.high != nil {
		return false
	}
	before, name := f.c.file.src[f.lit.pos.offset:call.pos.offset], text_of(f.c, list.expr)
	for start in ([?]string{"append(", "append(&"}) {
		for end in ([?]string{",", "^,"}) {
			if strings.contains(before, strings.concatenate({start, name, end})) {
				return true
			}
		}
	}
	return false
}
