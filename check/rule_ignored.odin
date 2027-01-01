/*
ignored: an error or ok flag that nothing looks at. It gives Odin what `#[must_use]` on Result gives Rust.

Reports a call used as a statement, also inside `defer`, whose last result is an error or an ok flag, and an error
dropped with `_` when no comment on that line or directly above says why. In test code only the first is reported. An
ok flag dropped with `_` is left alone: it is on purpose, in plain sight, and usually right.

An error is a type named `...Error`, `...Err` or `Errno`, a result named `err` or `error`, or a type that some
`or_return` in the checked package takes. A bool is an ok flag when it has a name like `ok` or `found`, or follows
another result. A procedure tagged `#optional_ok` or `#optional_allocator_error` says its caller may drop it.

Does not see: `_ = err` on a variable, a variable that is set and never checked, an error that is not the last
result, or a lone bool from a call through a procedure value.
*/
package odin_lint

import "core:odin/ast"
import "core:odin/parser"
import "core:os"
import "core:strings"

@(private = "file")
Kind :: enum {
	None,
	Error,
	Ok,
}

// Calls whose result real code leaves alone. A name ending in `*` is a prefix, an empty package is any package.
@(private = "file")
Exempt :: struct {
	pkg:      string,
	name:     string,
	deferred: bool, // only inside `defer`, where there is nothing left to do about a failure
}

@(private = "file")
EXEMPT := [?]Exempt {
	{"runtime", "*", false}, // free, delete, append, reserve, resize
	{"mem", "free*", false},
	{"mem", "delete*", false},
	{"linux", "munmap", false}, // unmapping is freeing
	{"posix", "munmap", false},
	{"fmt", "*", false},
	{"strings", "write_*", false},
	{"sync", "*", false},
	{"thread", "*", false},
	{"", "close*", true},
	{"os", "remove*", true},
	{"os", "flush", true},
}

// Writing to these is printing.
@(private = "file")
STANDARD_STREAMS := [?]string{"os.stdout", "os.stderr"}

@(private = "file")
OK_NAMES := [?]string{"ok", "okay", "success", "succeeded", "found"}

// A second result that says something about the first, not whether the call worked.
@(private = "file")
ANSWER_NAMES := [?]string{"allocated", "applied", "changed", "clamped", "done", "full", "more", "stored"}

@(private = "file")
ANSWER_PREFIXES := [?]string{"has_", "is_", "was_"}

Declared :: struct {
	last:       string, // the name of the last result, "" when it has none
	optional:   bool,
	can_be_nil: bool, // its first result is a pointer, and it has a `return nil`, see `gives_pointer`
	when_asked: bool, // that only under an `if .Closed in options`, so a caller without `.Closed` never gets it
	several:    bool, // and others follow
	hands_on:   []string, // its first result is a pointer, and can be the nil of these, see nil_library.odin
	can_miss:   bool, // its only result is a number, and it has a `return -1`
}

// What a file declares.
Declarations :: struct {
	at:    map[int]Declared, // by the offset of the procedure's name
	built: bool, // its `#+build` lines let it in
	named: map[string][dynamic]int, // where the procedures outside of others are, more than one with a `when`
}

// What is learnt once for the whole run.
@(private = "file")
Known :: struct {
	files:    map[string]^Declarations, // by the path
	returned: map[string]bool, // types that an `or_return` takes
	scanned:  bool,
}

@(private = "file")
known: Known

@(private = "file")
Span :: struct {
	from, to: int,
}

@(private = "file")
Walk :: struct {
	c:        ^Check,
	lines:    []string,
	deferred: [dynamic]Span,
	tests:    [dynamic]Span,
}

rule_ignored :: proc(c: ^Check) {
	ignored_scan_package(c)
	walk := Walk {
		c     = c,
		lines = strings.split(c.file.src, "\n"),
	}
	v := ast.Visitor{ignored_visit, &walk}
	for decl in c.file.decls {
		ast.walk(&v, decl)
	}
}

@(private = "file")
ignored_visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return nil
	}
	w := (^Walk)(v.data)
	#partial switch n in node.derived {
	case ^ast.Defer_Stmt:
		append(&w.deferred, Span{n.pos.offset, n.end.offset})
	case ^ast.Expr_Stmt:
		ignored_statement(w, n)
	case ^ast.Value_Decl:
		if is_test(n) {
			append(&w.tests, Span{n.pos.offset, n.end.offset})
		}
		if n.is_mutable {
			ignored_blanks(w, n, n.names, n.values)
		}
	case ^ast.Assign_Stmt:
		if n.op.kind == .Eq {
			ignored_blanks(w, n, n.lhs, n.rhs)
		}
	}
	return v
}

is_test :: proc(decl: ^ast.Value_Decl) -> bool {
	for attribute in decl.attributes {
		for elem in attribute.elems {
			if ident, ok := elem.derived.(^ast.Ident); ok && ident.name == "test" {
				return true
			}
		}
	}
	return false
}

@(private = "file")
in_spans :: proc(spans: []Span, offset: int) -> bool {
	for span in spans {
		if span.from <= offset && offset < span.to {
			return true
		}
	}
	return false
}

@(private = "file")
call_in :: proc(expr: ^ast.Expr) -> (call: ^ast.Call_Expr, ok: bool) {
	#partial switch e in ast.unparen_expr(expr).derived {
	case ^ast.Call_Expr:
		return e, true
	case ^ast.Selector_Call_Expr:
		return e.call, true
	}
	return
}

@(private = "file")
ignored_statement :: proc(w: ^Walk, stmt: ^ast.Expr_Stmt) {
	call := call_in(stmt.expr) or_else nil
	if call == nil {
		return
	}
	kind, type, callee := judge(w.c, call)
	if kind == .None || is_exempt(w, call, callee) || is_library_allocation(w.c, callee, type) {
		return
	}
	report(
		w.c,
		stmt.pos,
		"`%s` returns %s (`%s`) that this statement drops: add `or_return`, check it, or write `_ =`%s",
		text_of(w.c, call.expr),
		kind == .Error ? "an error" : "an ok flag",
		type,
		kind == .Error ? " with a comment giving the reason" : "",
	)
}

// `_ = f()`, `value, _ := f()` and `_, _ = f(), g()`.
@(private = "file")
ignored_blanks :: proc(w: ^Walk, stmt: ^ast.Node, lhs, rhs: []^ast.Expr) {
	if len(lhs) == 0 || len(rhs) == 0 || strings.has_suffix(w.c.file.pkg_name, "_test") {
		return
	}
	if in_spans(w.tests[:], stmt.pos.offset) {
		return
	}
	if len(rhs) == 1 {
		ignored_blank(w, stmt, lhs[len(lhs) - 1], rhs[0], len(lhs))
	} else if len(lhs) == len(rhs) {
		for value, i in rhs {
			ignored_blank(w, stmt, lhs[i], value, 1)
		}
	}
}

@(private = "file")
ignored_blank :: proc(w: ^Walk, stmt: ^ast.Node, target, value: ^ast.Expr, taken: int) {
	ident, is_ident := target.derived.(^ast.Ident)
	if !is_ident || ident.name != "_" {
		return
	}
	call := call_in(value) or_else nil
	if call == nil || len(result_types(w.c, call)) != taken {
		return
	}
	kind, type, callee := judge(w.c, call)
	if kind != .Error || is_exempt(w, call, callee) || is_library_allocation(w.c, callee, type) {
		return
	}
	if has_reason(w, stmt) {
		return
	}
	report(
		w.c,
		ident.pos,
		"`_` drops the error (`%s`) from `%s`: add `or_return`, check it, or say why in a comment on this line or above",
		type,
		text_of(w.c, call.expr),
	)
}

// Whether the last result of a call is one that must be looked at.
@(private = "file")
judge :: proc(c: ^Check, call: ^ast.Call_Expr) -> (kind: Kind, type: string, callee: Callee) {
	found: bool
	callee, found = callee_of(c, call)
	if !found {
		return
	}
	results := results_of(callee.type)
	if len(results) == 0 {
		return
	}
	type = results[len(results) - 1]
	declared := declared_of(c, callee.entity)
	if declared.optional {
		return
	}
	switch {
	case is_bool(type):
		kind = is_ok_flag(declared.last, len(results)) ? .Ok : .None
	case is_error_name(type) || (is_type_name(type) && type in known.returned):
		kind = .Error
	case is_error_result(declared.last) && !strings.contains(type, "f32") && !strings.contains(type, "f64"):
		kind = .Error // a fit's `error: f32` is a measure, not a failure
	}
	return
}

@(private = "file")
is_bool :: proc(type: string) -> bool {
	switch type {
	case "bool", "b8", "b16", "b32", "b64":
		return true
	}
	return false
}

@(private = "file")
is_type_name :: proc(type: string) -> bool {
	for r in type {
		switch r {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_':
		case:
			return false
		}
	}
	return type != ""
}

@(private = "file")
is_error_name :: proc(type: string) -> bool {
	named := strings.has_suffix(type, "Error") || strings.has_suffix(type, "Err") || type == "Errno"
	return named && is_type_name(type)
}

@(private = "file")
is_error_result :: proc(name: string) -> bool {
	return name == "err" || name == "error" || strings.has_suffix(name, "_err") || strings.has_suffix(name, "_error")
}

@(private = "file")
is_ok_flag :: proc(name: string, results: int) -> bool {
	for ok_name in OK_NAMES {
		if name == ok_name || (strings.has_suffix(name, ok_name) && strings.has_suffix(name[:len(name) - len(ok_name)], "_")) {
			return true
		}
	}
	for answer in ANSWER_NAMES {
		if name == answer {
			return false
		}
	}
	for prefix in ANSWER_PREFIXES {
		if strings.has_prefix(name, prefix) {
			return false
		}
	}
	return results > 1
}

@(private = "file")
is_exempt :: proc(w: ^Walk, call: ^ast.Call_Expr, callee: Callee) -> bool {
	deferred := in_spans(w.deferred[:], call.pos.offset)
	for row in EXEMPT {
		if row.deferred && !deferred {
			continue
		}
		if row.pkg != "" && row.pkg != callee.pkg {
			continue
		}
		prefix := strings.trim_suffix(row.name, "*")
		if prefix == row.name ? callee.name == row.name : strings.has_prefix(callee.name, prefix) {
			return true
		}
	}
	if callee.pkg == "os" && len(call.args) > 0 {
		first := text_of(w.c, call.args[0])
		for stream in STANDARD_STREAMS {
			if first == stream {
				return true
			}
		}
	}
	return false
}

// `keys, _ := slice.map_keys(m)` and `queue.push_back(&q, x)`: running out of memory in the library is customarily left
// alone, as it is for `append`. Not for `virtual`: it reserves address space, which fails on machines with memory to spare.
@(private = "file")
is_library_allocation :: proc(c: ^Check, callee: Callee, type: string) -> bool {
	e := entity(c, callee.entity) or_else nil
	if type != "Allocator_Error" || callee.pkg == "mem_virtual" || e == nil || e.file < 0 {
		return false
	}
	return strings.has_prefix(c.sem.files[e.file], ODIN_ROOT)
}

// A comment on the statement's lines, or on its own lines directly above it and any drops it is grouped with.
@(private = "file")
has_reason :: proc(w: ^Walk, stmt: ^ast.Node) -> bool {
	first, last := stmt.pos.line, stmt.end.line
	above := first - 1
	for above >= 1 && is_drop_line(w.lines[above - 1]) {
		above -= 1
	}
	for group in w.c.file.comments {
		for token in group.list {
			// `// want` marks this linter's own cases, `//+` and `#+` are build tags.
			if strings.has_prefix(token.text, "// want") || strings.has_prefix(token.text, "//+") {
				continue
			}
			from := token.pos.line
			to := from + strings.count(token.text, "\n")
			if from <= last && to >= first {
				return true
			}
			before := w.c.file.src[:token.pos.offset]
			start := strings.last_index_byte(before, '\n') + 1
			if to == above && strings.trim_space(before[start:]) == "" {
				return true
			}
		}
	}
	return false
}

@(private = "file")
is_drop_line :: proc(line: string) -> bool {
	text := strings.trim_space(line)
	return strings.has_prefix(text, "_ =") || strings.contains(text, ", _ =") || strings.contains(text, ", _ :=")
}

// What the declaration of a procedure says that its type string leaves out. Empty for a procedure value.
declared_of :: proc(c: ^Check, index: i32) -> Declared {
	e := entity(c, index) or_else nil
	if e == nil || e.file < 0 || e.kind != .Procedure {
		return {}
	}
	return declarations_of(c.sem.files[e.file]).at[e.offset]
}

// Parses a file the first time something asks for it.
declarations_of :: proc(path: string) -> ^Declarations {
	if old, has := known.files[path]; has {
		return old
	}
	declarations := new(Declarations)
	known.files[path] = declarations
	read_declarations(path, declarations)
	return declarations
}

@(private = "file")
read_declarations :: proc(path: string, declarations: ^Declarations) {
	src, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		return
	}
	file := new(ast.File)
	file.fullpath = path
	file.src = string(src)
	p := parser.default_parser()
	p.err = nil
	p.warn = nil
	if !parser.parse_file(&p, file) {
		return
	}
	target := parser.Build_Target{ODIN_OS, ODIN_ARCH, ""}
	declarations.built = parser.match_build_tags(parser.parse_file_tags(file^), target)
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		decl := node.derived.(^ast.Value_Decl) or_else nil
		if decl == nil {
			return v
		}
		for value, i in decl.values {
			lit := value.derived.(^ast.Proc_Lit) or_continue
			if i < len(decl.names) {
				(^Declarations)(v.data).at[decl.names[i].pos.offset] = declared_by(lit)
			}
		}
		return v
	}
	v := ast.Visitor{visit, declarations}
	for decl in file.decls {
		ast.walk(&v, decl)
		name_declared(declarations, decl)
	}
}

// Notes the names of the procedures that the rest of the package can call.
@(private = "file")
name_declared :: proc(declarations: ^Declarations, stmt: ^ast.Stmt) {
	if stmt == nil {
		return
	}
	#partial switch s in stmt.derived_stmt { 	// nothing else holds a declaration outside of a procedure
	case ^ast.Value_Decl:
		for name in s.names {
			ident := name.derived.(^ast.Ident) or_continue
			if ident.pos.offset in declarations.at {
				if ident.name not_in declarations.named {
					declarations.named[ident.name] = {}
				}
				append(&declarations.named[ident.name], ident.pos.offset)
			}
		}
	case ^ast.When_Stmt:
		name_declared(declarations, s.body)
		name_declared(declarations, s.else_stmt)
	case ^ast.Block_Stmt:
		for inner in s.stmts {
			name_declared(declarations, inner)
		}
	}
}

@(private = "file")
declared_by :: proc(lit: ^ast.Proc_Lit) -> (declared: Declared) {
	declared.optional = .Optional_Ok in lit.tags || .Optional_Allocator_Error in lit.tags
	results := lit.type.results
	if results == nil || len(results.list) == 0 {
		return
	}
	pointer: bool
	pointer, declared.several = gives_pointer(lit)
	declared.can_be_nil = pointer && has_return_nil(lit)
	declared.when_asked = declared.can_be_nil && !has_return_nil(lit, flags = false)
	if pointer && (!declared.can_be_nil || declared.when_asked) {
		declared.hands_on = handed_on(lit)
	}
	declared.can_miss = !declared.several && has_return_minus_one(lit)
	names := results.list[len(results.list) - 1].names
	if len(names) == 0 {
		return
	}
	if ident, ok := names[len(names) - 1].derived.(^ast.Ident); ok && ident.name != "_" {
		declared.last = ident.name
	}
	return
}

// Whether the procedure is told the type to make, as `new` is. Those fail only when memory or setup does.
takes_type :: proc(lit: ^ast.Proc_Lit) -> bool {
	if lit.type.params == nil {
		return false
	}
	for field in lit.type.params.list {
		if field.type != nil {
			if _, is_type := field.type.derived.(^ast.Typeid_Type); is_type {
				return true
			}
		}
	}
	return false
}

@(private = "file")
has_return_minus_one :: proc(lit: ^ast.Proc_Lit) -> (found: bool) {
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		#partial switch n in node.derived {
		case ^ast.Proc_Lit:
			return nil
		case ^ast.Return_Stmt:
			if len(n.results) != 1 {
				return nil
			}
			if minus, ok := n.results[0].derived.(^ast.Unary_Expr); ok && minus.op.kind == .Sub {
				number, is_number := number_of(minus.expr)
				(^bool)(v.data)^ ||= is_number && number == 1
			}
		}
		return v
	}
	v := ast.Visitor{visit, &found}
	ast.walk(&v, lit.body)
	return
}

// Whether some `return nil` may surprise a caller. Left out: `if p == nil {return nil}` for a parameter, as that caller
// passed nil. Without `flags` also `if .Closed in options {return nil}`, as that caller asked for it.
@(private = "file")
has_return_nil :: proc(lit: ^ast.Proc_Lit, flags := true) -> bool {
	Search :: struct {
		flags:  bool,
		params: map[string]bool,
		found:  bool,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		s := (^Search)(v.data)
		#partial switch n in node.derived {
		case ^ast.Proc_Lit:
			return nil
		case ^ast.If_Stmt:
			if n.init == nil && (is_param_nil(s.params, n.cond) || !s.flags && is_param_flag(s.params, n.cond)) {
				if n.else_stmt != nil {
					ast.walk(v, n.else_stmt)
				}
				return nil
			}
		case ^ast.Return_Stmt:
			s.found ||= len(n.results) > 0 && is_nil(n.results[0])
		}
		return v
	}
	is_param_nil :: proc(params: map[string]bool, cond: ^ast.Expr) -> bool {
		test, ok := cond.derived.(^ast.Binary_Expr)
		if !ok || test.op.kind != .Cmp_Eq || !is_nil(test.right) {
			return false
		}
		param, named := test.left.derived.(^ast.Ident)
		return named && param.name in params
	}
	is_param_flag :: proc(params: map[string]bool, cond: ^ast.Expr) -> bool {
		test, ok := cond.derived.(^ast.Binary_Expr)
		if !ok || test.op.kind != .In {
			return false
		}
		_, flag := test.left.derived.(^ast.Implicit_Selector_Expr)
		param, named := test.right.derived.(^ast.Ident)
		return flag && named && param.name in params
	}
	is_nil :: proc(e: ^ast.Expr) -> bool {
		ident, ok := e.derived.(^ast.Ident)
		return ok && ident.name == "nil"
	}

	s := Search{flags = flags}
	if lit.type.params != nil {
		for field in lit.type.params.list {
			for name in field.names {
				if ident, ok := name.derived.(^ast.Ident); ok {
					s.params[ident.name] = true
				}
			}
		}
	}
	v := ast.Visitor{visit, &s}
	ast.walk(&v, lit.body)
	return s.found
}

// Collects the types that `or_return` takes, in every file of the package: the language says those are failures.
@(private = "file")
ignored_scan_package :: proc(c: ^Check) {
	if known.scanned {
		return
	}
	known.scanned = true
	for &exported in c.sem.exported {
		other := load_file(c.sem, &exported) or_continue
		v := ast.Visitor{returned_visit, &other}
		for decl in other.file.decls {
			ast.walk(&v, decl)
		}
	}
}

@(private = "file")
returned_visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return nil
	}
	if taken, is_or := node.derived.(^ast.Or_Return_Expr); is_or {
		c := (^Check)(v.data)
		if call, ok := call_in(taken.expr); ok {
			results := result_types(c, call)
			if len(results) > 0 && !is_bool(results[len(results) - 1]) {
				known.returned[results[len(results) - 1]] = true
			}
		}
	}
	return v
}
