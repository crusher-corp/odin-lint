package odin_lint

import "core:fmt"
import "core:odin/ast"
import "core:slice"
import "core:strconv"
import "core:strings"

/*
`-fuzz` with `-checked:OUT`: for each procedure with a contract or `// prove`, writes one at the end of the file that makes up
arguments, looks whether they meet what the procedure requires, and calls it. `fuzz/fuzz.odin` is what runs them. They
are in the file itself because there the names of its imports and its private procedures are known:

	@(init, private="file") odin_lint_offer_7 :: proc "contextless" () {
		odin_lint_fuzz.offer({name = "find", ..., attempt = proc(odin_lint_source: ^odin_lint_fuzz.Source) -> bool {
			s: []int; odin_lint_fuzz.make_up(odin_lint_source, &s, "s")
			...
		}})
	}

A procedure is run with arguments that nobody has thought about, so one that can do harm is not called: see SAFE.
*/

FUZZ :: "odin_lint_fuzz" // the package name, and its folder in OUT

// What a procedure may need to be called. The user can allow more.
@(private = "file")
SAFE := [?]string{"clock", "random", "console", "memory", "globals"}

// The arguments of one procedure, as text.
@(private = "file")
Arguments :: struct {
	types:   strings.Builder, // `T :: int; `
	declare: strings.Builder,
	call:    strings.Builder,
	problem: string,
}

write_offers :: proc(w: ^Contract_Writer, allowed: []string) {
	src := w.k.c.file.src
	for info in w.all.order {
		if info.c == w.k.c && info.lit.body != nil && info.marked {
			write_offer(w, info, allowed, len(src))
		}
	}
}

@(private = "file")
write_offer :: proc(w: ^Contract_Writer, info: ^PProc, allowed: []string, at: int) {
	line := info.lit.pos.line
	s := say(w, info.lit, WINDOWS)
	args := arguments_of(info)
	problem := args.problem
	if problem == "" {
		problem = harm_of(info, allowed)
	}
	if problem == "" && !slice.contains(info.c.file.decls[:], cast(^ast.Stmt)info.decl) {
		problem = "it is not at the top level of the file"
	}
	if problem == "" && info.hashing {
		problem = "it starts with an assert in which numbers may wrap around"
	}
	met := strings.builder_make()
	if problem == "" {
		for clause in info.expects {
			clause := clause
			if clause.of == "" && clause.problem == "" { // an assert is part of the file, and has to be a text of its own
				unread: Maybe(string)
				clause.spec, unread = read_spec(clause.text)
				clause.problem = unread.? or_else ""
			}
			if clause.problem != "" {
				problem = fmt.tprintf("`%s` cannot be read: %s", clause.text, clause.problem)
				break
			}
			fmt.sbprintf(&met, "if %s.enter() {{ holds := true; ", HELPERS)
			assign_clause(&s, &met, clause, info)
			fmt.sbprintf(&met, " if !%s.met(holds) {{return false}}; }}; ", HELPERS)
		}
	}
	if problem == "" && s.problem != "" {
		problem = fmt.tprintf("what it requires is not checked: %s", s.problem)
	}
	s.problem = ""
	w.offers += 1
	if !finish_saying(&s, line, "Fuzz", info.name) {
		return
	}
	b := strings.builder_make()
	fmt.sbprintf(&b, "\n@(init, private=\"file\") odin_lint_offer_%d :: proc \"contextless\" () {{", s.id)
	fmt.sbprintf(&b, "%s.offer({{name = %q, file = %q, line = %d, ", FUZZ, info.name, w.k.c.file.fullpath, line)
	if problem != "" {
		fmt.sbprintf(&b, "problem = %q", problem)
	} else {
		fmt.sbprintf(&b, "hints = {{%s}}, ", numbers_in(info))
		fmt.sbprintf(&b, "attempt = proc(odin_lint_source: ^%s.Source) -> bool {{", FUZZ)
		strings.write_string(&b, strings.to_string(args.types))
		strings.write_string(&b, strings.to_string(args.declare))
		fmt.sbprintf(&b, "if !%s.made(odin_lint_source) {{return false}}; ", FUZZ)
		strings.write_string(&b, strings.to_string(met))
		for _, i in info.results {
			strings.write_string(&b, i == 0 ? "_" : ", _")
		}
		strings.write_string(&b, len(info.results) > 0 ? " = " : "")
		fmt.sbprintf(&b, "%s(%s); return true }}", info.name, strings.to_string(args.call))
	}
	strings.write_string(&b, "})}")
	add_chunk(&s, at, strings.to_string(b))
}

// Why a procedure must not be called with made-up arguments, or "".
@(private = "file")
harm_of :: proc(info: ^PProc, allowed: []string) -> string {
	needs, known := needs_of(info.c, info.lit)
	if !known {
		return "what it needs is not known"
	}
	for need in needs {
		if !slice.contains(SAFE[:], need) && !slice.contains(allowed, need) {
			return fmt.tprintf("it needs %s, which FUZZ_ALLOW=%s allows", need, need)
		}
	}
	return ""
}

MOST_HINTS :: 24

// The numbers written in a procedure and its contract, which are where it changes its ways.
@(private = "file")
numbers_in :: proc(info: ^PProc) -> string {
	Search :: struct {
		found: [dynamic]string,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		s := (^Search)(v.data)
		lit, is_lit := node.derived.(^ast.Basic_Lit)
		if is_lit && lit.tok.kind == .Integer && len(s.found) < MOST_HINTS && !slice.contains(s.found[:], lit.tok.text) {
			if n, ok := strconv.parse_int(lit.tok.text); ok && n > 1 {
				append(&s.found, lit.tok.text)
			}
		}
		return v
	}
	in_spec :: proc(v: ^ast.Visitor, spec: ^Spec) {
		if spec == nil {
			return
		}
		if spec.expr != nil {
			ast.walk(v, spec.expr)
		}
		in_spec(v, spec.a)
		in_spec(v, spec.b)
	}
	s: Search
	v := ast.Visitor{visit, &s}
	for clause in info.expects {
		in_spec(&v, clause.spec)
	}
	ast.walk(&v, info.lit.body)
	return strings.join(s.found[:], ", ")
}

@(private = "file")
arguments_of :: proc(info: ^PProc) -> (args: Arguments) {
	type := info.lit.type
	if type.params == nil {
		return
	}
	floats := false // for a procedure of any type
	for clause in info.lit.where_clauses {
		floats ||= strings.contains(text_of(info.c, clause), "float")
	}
	at := 0
	after_variadic := false
	for field in type.params.list {
		default := field.default_value == nil ? "" : text_of(info.c, field.default_value)
		if strings.has_prefix(default, "#caller") {
			at += len(field.names)
			continue // it has a value of its own
		}
		text := ""
		variadic := false
		if field.type != nil {
			kind := field.type
			if ellipsis, is_ellipsis := kind.derived.(^ast.Ellipsis); is_ellipsis {
				variadic = true
				kind = ellipsis.expr
			}
			text = type_text(info, kind, floats, &args.types)
			if variadic {
				text = fmt.tprintf("[]%s", text)
			}
		}
		for name in field.names {
			called := text_of(info.c, name)
			param := info.params[at] if at < len(info.params) else {}
			at += 1
			if called == "" || called == "_" {
				args.problem = "a parameter has no name"
				return
			}
			if called[0] == '$' {
				called = called[1:]
				if text == "typeid" || strings.has_prefix(text, "typeid/") {
					fmt.sbprintf(&args.types, "%s :: %s; ", called, floats ? "f32" : "int")
				} else {
					fmt.sbprintf(&args.types, "%s :: %s(3); ", called, text)
				}
			} else if text == "" {
				fmt.sbprintf(&args.declare, "%s := %s; ", called, default)
				write_make_up(&args, called, false)
			} else {
				fmt.sbprintf(&args.declare, "%s: %s; ", called, text)
				write_make_up(&args, called, param.may_be_nil)
			}
			if len(args.call.buf) > 0 {
				strings.write_string(&args.call, ", ")
			}
			if after_variadic {
				fmt.sbprintf(&args.call, "%s = ", called)
			}
			fmt.sbprintf(&args.call, variadic ? "..%s" : "%s", called)
		}
		after_variadic ||= variadic
	}
	return
}

@(private = "file")
write_make_up :: proc(args: ^Arguments, name: string, may_be_nil: bool) {
	fmt.sbprintf(&args.declare, "%s.make_up(odin_lint_source, &%s, %q, %v); ", FUZZ, name, name, may_be_nil)
}

// A type with its `$T` named in `types`: a number, or what it is specialized to.
@(private = "file")
type_text :: proc(info: ^PProc, type: ^ast.Expr, floats: bool, types: ^strings.Builder) -> string {
	Search :: struct {
		info:   ^PProc,
		floats: bool,
		types:  ^strings.Builder,
		from:   int,
		edits:  [dynamic]Edit,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		poly, is_poly := node.derived.(^ast.Poly_Type)
		if !is_poly {
			return v
		}
		s := (^Search)(v.data)
		meant := s.floats ? "f32" : "int"
		if poly.specialization != nil {
			meant = type_text(s.info, poly.specialization, s.floats, s.types)
		}
		fmt.sbprintf(s.types, "%s :: %s; ", poly.type.name, meant)
		append(&s.edits, Edit{poly.pos.offset - s.from, poly.end.offset - s.from, poly.type.name, false})
		return nil
	}
	s := Search{info, floats, types, type.pos.offset, {}}
	v := ast.Visitor{visit, &s}
	ast.walk(&v, type)
	return apply_edits(text_of(info.c, type), s.edits[:])
}
