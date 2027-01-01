/*
Part of `stale`: a thread that is handed the address of a local variable by a procedure that ends without waiting for
the thread. The variable is gone when the thread reads it.

Seen where the thread starts with the address (`thread.run_with_data(&job, work)`), and where the address is put in
`t.data`. Left alone: `main`, which ends the program, and a procedure that waits after the start, itself or through a
procedure it calls. Anything that may be waiting counts, such as a call to a procedure of another package.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

@(private = "file")
Thread_Walk :: struct {
	c:      ^Check,
	handed: [dynamic]Lent_Local,
	calls:  [dynamic]^ast.Call_Expr,
	loops:  [dynamic]^ast.Node, // with no condition
}

// `expr` gives a thread the address of `name`, a local variable.
@(private = "file")
Lent_Local :: struct {
	expr: ^ast.Expr,
	name: string,
}

stale_thread :: proc(c: ^Check) {
	if !strings.contains(c.file.src, "core:thread") {
		return
	}
	for p in c.procs {
		if p.name == "main" || is_inactive(c, p.lit) {
			continue
		}
		walk := Thread_Walk {
			c = c,
		}
		visitor := ast.Visitor {
			visit = visit_threads,
			data  = &walk,
		}
		ast.walk(&visitor, p.lit.body)
		for local in walk.handed {
			if !waits_after(&walk, local.expr.pos.offset) {
				report(
					c,
					local.expr.pos,
					"the thread gets `%s`, and `%s` is gone when this procedure ends: wait for the thread here, or allocate it",
					text_of(c, local.expr),
					local.name,
				)
			}
		}
	}
}

@(private = "file")
visit_threads :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return nil
	}
	walk := (^Thread_Walk)(v.data)
	#partial switch n in node.derived {
	case ^ast.Proc_Lit:
		return nil
	case ^ast.For_Stmt:
		if n.cond == nil {
			append(&walk.loops, node)
		}
	case ^ast.Assign_Stmt:
		if len(n.lhs) == 1 && len(n.rhs) == 1 {
			field, is_field := n.lhs[0].derived.(^ast.Selector_Expr)
			if is_field &&
			   field.field.name == "data" &&
			   strings.has_suffix(type_of(walk.c, field.expr), "Thread") {
				note_lent(walk, n.rhs[0])
			}
		}
	case ^ast.Call_Expr:
		append(&walk.calls, n)
		callee, known := callee_of(walk.c, n)
		if known && callee.pkg == "thread" && starts_thread(callee.called) {
			for arg in n.args {
				note_lent(walk, arg)
			}
		}
	}
	return v
}

@(private = "file")
starts_thread :: proc(name: string) -> bool {
	return strings.has_prefix(name, "run") || strings.has_prefix(name, "create_and_start")
}

// `&x`, `&x.field` and `x[:]`, where the memory of `x` is in the frame of the procedure.
@(private = "file")
note_lent :: proc(walk: ^Thread_Walk, value: ^ast.Expr) {
	expr := unwrap(value)
	inner: ^ast.Expr
	#partial switch e in expr.derived {
	case ^ast.Unary_Expr:
		if e.op.kind == .And {
			inner = ast.unparen_expr(e.expr)
		}
	case ^ast.Slice_Expr:
		type := type_of(walk.c, e.expr)
		is_array := strings.has_prefix(type, "[") && !strings.has_prefix(type, "[]")
		if is_array && !strings.has_prefix(type, "[dynamic") && !is_pointer(type) {
			inner = ast.unparen_expr(e.expr)
		}
	}
	if inner == nil {
		return
	}
	for {
		field := inner.derived.(^ast.Selector_Expr) or_break
		if is_pointer(type_of(walk.c, field.expr)) {
			return
		}
		inner = ast.unparen_expr(field.expr)
	}
	ident, is_ident := inner.derived.(^ast.Ident)
	if !is_ident {
		return
	}
	place, found := variable_at(walk.c, ident.pos.offset)
	e, known := entity(walk.c, place.entity)
	if !found || !known || e.pkg != "" || shared_is_global(walk.c, place.entity) {
		return
	}
	append(&walk.handed, Lent_Local{expr, ident.name})
}

// Whether something after the offset `at` may wait for the thread. A deferred call runs last wherever it stands.
@(private = "file")
waits_after :: proc(walk: ^Thread_Walk, at: int) -> bool {
	for loop in walk.loops {
		if loop.end.offset > at {
			return true
		}
	}
	for call in walk.calls {
		if call.pos.offset > at && may_wait(walk.c, call) {
			return true
		}
	}
	return waits_deferred(walk, at)
}

@(private = "file")
waits_deferred :: proc(walk: ^Thread_Walk, at: int) -> bool {
	for call in walk.calls {
		line_start := 1 + strings.last_index_byte(walk.c.file.src[:call.pos.offset], '\n')
		line := walk.c.file.src[line_start:call.pos.offset]
		if call.pos.offset < at && strings.contains(line, "defer") && may_wait(walk.c, call) {
			return true
		}
	}
	return false
}

@(private = "file")
may_wait :: proc(c: ^Check, call: ^ast.Call_Expr) -> bool {
	callee, known := callee_of(c, call)
	if !known {
		return strings.has_prefix(type_of(c, call.expr), "proc") // through a variable, or else a cast
	}
	switch callee.pkg {
	case "thread":
		return callee.called != "start" && !starts_thread(callee.called)
	case "runtime", "fmt", "log", "strings", "mem", "intrinsics":
		return false
	}
	home := home_of(c, callee.entity) or_else {}
	if home.c == nil {
		return true
	}
	body := home.c.file.src[home.lit.pos.offset:home.lit.end.offset]
	for word in ([?]string{"join", "wait", "finish", "destroy", "sync.", "for {"}) {
		if strings.contains(body, word) {
			return true
		}
	}
	return false
}
