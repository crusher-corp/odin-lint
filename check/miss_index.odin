/*
Part of the rule `values`: a search that says "not found" with -1, whose result is used as an index or as the end of a
slice before anything looked at it. In Rust a search returns an Option, which has to be opened first.

`xs[find(xs, x) + 1:]` is left alone: with -1 that is the whole list, and is often meant so. So are test files: there a
miss stops the test, as it should.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

@(private = "file")
Miss_Run :: struct {
	c:       ^Check,
	indexes: map[int]bool, // offsets of the expressions that index or cut a list
	names:   map[int]string, // the searches in the procedure, by offset
	added:   map[int]bool, // offsets of values that `+=` and the like add to what was there
}

missed_index :: proc(c: ^Check, lit: ^ast.Proc_Lit) {
	if strings.has_suffix(c.file.fullpath, "_test.odin") {
		return
	}
	run := Miss_Run {
		c = c,
	}
	v := ast.Visitor{miss_visit, &run}
	ast.walk(&v, lit.body)
	if len(run.names) == 0 || len(run.indexes) == 0 {
		return
	}
	f := Flow {
		c        = c,
		on_event = miss_event,
		lit      = lit,
		user     = &run,
	}
	exec(&f, lit.body)
}

@(private = "file")
miss_visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return nil
	}
	run := (^Miss_Run)(v.data)
	#partial switch n in node.derived {
	case ^ast.Proc_Lit:
		return nil
	case ^ast.Index_Expr:
		if !strings.has_prefix(strings.trim_prefix(type_of(run.c, n.expr), "^"), "map[") {
			note_index(run, n.index)
		}
	case ^ast.Slice_Expr:
		note_index(run, n.low)
		note_index(run, n.high)
	case ^ast.Assign_Stmt:
		if n.op.kind != .Eq {
			for value in n.rhs {
				run.added[ast.unparen_expr(value).pos.offset] = true
			}
		}
	case ^ast.Call_Expr:
		if name := search_of(run.c, n); name != "" {
			run.names[n.pos.offset] = name
		}
	}
	return v
}

// Only an index that is the searched value itself: `at + 1` starts at the same offset as `at`, and is another value.
@(private = "file")
note_index :: proc(run: ^Miss_Run, index: ^ast.Expr) {
	if index == nil {
		return
	}
	bare := ast.unparen_expr(index)
	#partial switch _ in bare.derived {
	case ^ast.Call_Expr, ^ast.Ident, ^ast.Selector_Expr:
		run.indexes[bare.pos.offset] = true
	}
}

// The name of the called procedure if it returns -1 for "not found".
@(private = "file")
search_of :: proc(c: ^Check, call: ^ast.Call_Expr) -> string {
	callee, known := callee_of(c, call)
	if !known {
		return ""
	}
	in_text := callee.pkg == "strings" || callee.pkg == "bytes"
	if in_text &&
	   (strings.has_prefix(callee.called, "index") ||
			   strings.has_prefix(callee.called, "last_index")) {
		return callee.called
	}
	return declared_of(c, callee.entity).can_miss ? callee.called : ""
}

@(private = "file")
miss_event :: proc(f: ^Flow, e: Event) {
	run := (^Miss_Run)(f.user)
	#partial switch e.kind {
	case .Write:
		if !e.has_place || e.rhs == nil || e.several || e.ranged {
			return
		}
		value := ast.unparen_expr(e.rhs)
		at := value.pos.offset
		if _, is_call := value.derived.(^ast.Call_Expr);
		   is_call && at in run.names && at not_in run.added {
			f.state.facts[e.place] = {
				at = at,
			}
		}
	case .Call:
		at := e.call.pos.offset
		if name, is_search := run.names[at]; is_search && at in run.indexes {
			report(
				f.c,
				e.call.pos,
				"`%s` returns -1 when it finds nothing, and that is no index: look at it first",
				name,
			)
		}
	case .Read:
		fact, known := f.state.facts[e.place]
		if !known {
			return
		}
		delete_key(&f.state.facts, e.place)
		if e.node.pos.offset in run.indexes {
			report(
				f.c,
				e.node.pos,
				"`%s` is used as an index here, but `%s` on line %d returns -1 when it finds nothing: look at it first",
				text_of(f.c, e.node),
				run.names[fact.at],
				line_of(f.c, fact.at),
			)
		}
	case .Address:
		if e.has_place {
			forget(&f.state, e.place)
		}
	}
}
