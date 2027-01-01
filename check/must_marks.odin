/*
What `must` knows about procedures before it looks at any caller: which ones open something (`// must: close` above the
declaration, and a list for core), and which ones take over what they are given. Read from the syntax of the folder that
declares them, so it also works for imported packages.
*/
package odin_lint

import "core:odin/ast"
import "core:odin/parser"
import "core:odin/tokenizer"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

MUST_MARK :: "must:"

// A procedure whose caller has to close something.
Opener :: struct {
	folder:  string, // of the package that declares it
	closers: []string,
	param:   int, // which argument holds what was opened, -1 when result 0 does
}

// One folder's procedures by name. Files for other systems can declare one more than once.
Folder :: struct {
	procs:  map[string][dynamic]^ast.Proc_Type,
	bodies: map[^ast.Proc_Type]^ast.Stmt,
	groups: map[string][]string,
	srcs:   map[string]string, // file to text
}

@(private = "file", rodata)
WHOLE_NUMBERS := []string{"int", "uint", "i8", "i16", "i32", "i64", "u8", "u16", "u32", "u64"}

@(private = "file")
Mark_Error :: struct {
	at:   int,
	text: string,
}

// The marks of one file: offset of a procedure's name to what it opens.
Must_File :: struct {
	openers: map[int]Opener,
	errors:  [dynamic]Mark_Error,
}

@(private = "file")
folders: map[string]^Folder

@(private = "file")
marked: map[string]^Must_File

// --- marks ---

// What the called procedure opens. Every opener of core gives its first result.
opener_of :: proc(c: ^Check, callee: Callee) -> (opener: Opener, ok: bool) {
	e := entity(c, callee.entity) or_return
	if e.kind != .Procedure || e.file < 0 || e.file >= len(c.sem.files) {
		return
	}
	path := c.sem.files[e.file]
	folder := filepath.dir(path)
	if is_core(folder) {
		if folder == filepath.dir(c.file.fullpath) {
			return // core builds its own closers and iterators from these
		}
		at := strings.last_index(folder, "/core/")
		return core_opener(folder, folder[at + len("/core/"):], callee.name)
	}
	return must_file(path).openers[e.offset]
}

is_core :: proc(folder: string) -> bool {
	return strings.contains(folder, "/core/")
}

@(private = "file")
core_opener :: proc(folder, name, called: string) -> (opener: Opener, ok: bool) {
	closer := ""
	param := -1
	switch name {
	case "os":
		switch called {
		case "open", "create", "create_temp_file":
			closer = "close"
		}
	case "net":
		for prefix in ([?]string{"dial_tcp", "listen_tcp", "accept_tcp", "make_unbound_udp", "make_bound_udp", "create_socket"}) {
			if strings.has_prefix(called, prefix) {
				closer = "close"
			}
		}
	case "thread":
		if strings.has_prefix(called, "create") {
			closer = "destroy"
		}
	case "dynlib":
		if called == "load_library" {
			closer = "unload_library"
		}
	case "mem/virtual":
		if called == "arena_init_growing" || called == "arena_init_static" {
			closer = "arena_destroy"
			param = 0
		}
	case "sys/linux":
		switch called {
		case "open", "openat", "creat", "socket", "accept", "dup", "epoll_create", "epoll_create1", "eventfd",
		     "timerfd_create", "inotify_init", "inotify_init1", "memfd_create":
			closer = "close"
		}
	}
	if closer == "" {
		return
	}
	return {folder, slice.clone([]string{closer}), param}, true
}

must_file :: proc(path: string) -> ^Must_File {
	if found, ok := marked[path]; ok {
		return found
	}
	out := new(Must_File)
	marked[path] = out
	src, err := os.read_entire_file(path, context.allocator)
	if err != nil || !strings.contains(string(src), MUST_MARK) {
		return out
	}
	file := parse_quietly(path, string(src))
	if file == nil {
		return out
	}
	folder := filepath.dir(path)
	used: map[int]bool
	read_marks(out, folder, file.decls[:], &used)
	for group in file.comments {
		for token in group.list {
			if _, ok := must_words(token); ok && !used[token.pos.offset] {
				append(&out.errors, Mark_Error{token.pos.offset, "stands above no procedure, so it does nothing"})
			}
		}
	}
	return out
}

@(private = "file")
parse_quietly :: proc(path, src: string) -> ^ast.File {
	file := new(ast.File)
	file.fullpath = path
	file.src = src
	p := parser.default_parser()
	p.err = nil
	p.warn = nil
	return parser.parse_file(&p, file) ? file : nil
}

// The closers named by a `// must: close, abandon` comment.
@(private = "file")
must_words :: proc(token: tokenizer.Token) -> (closers: []string, ok: bool) {
	strings.has_prefix(token.text, "//") or_return
	text := strings.trim_space(token.text[2:])
	strings.has_prefix(text, MUST_MARK) or_return
	text = text[len(MUST_MARK):]
	if end := strings.index(text, "//"); end >= 0 {
		text = text[:end]
	}
	closers = strings.split(text, ",")
	for &closer in closers {
		closer = strings.trim_space(closer)
	}
	return closers, true
}

@(private = "file")
read_marks :: proc(out: ^Must_File, folder: string, decls: []^ast.Stmt, used: ^map[int]bool) {
	for stmt in decls {
		#partial switch decl in stmt.derived {
		case ^ast.Foreign_Block_Decl:
			if block, ok := decl.body.derived.(^ast.Block_Stmt); ok {
				read_marks(out, folder, block.stmts, used)
			}
		case ^ast.When_Stmt:
			for at: ^ast.Stmt = decl; at != nil; {
				when_stmt, chained := at.derived.(^ast.When_Stmt)
				if block, ok := (chained ? when_stmt.body : at).derived.(^ast.Block_Stmt); ok {
					read_marks(out, folder, block.stmts, used)
				}
				at = chained ? when_stmt.else_stmt : nil
			}
		case ^ast.Value_Decl:
			if decl.docs == nil || len(decl.values) != 1 {
				continue
			}
			type := proc_type(decl.values[0])
			for token in decl.docs.list {
				closers := must_words(token) or_continue
				if type == nil {
					continue
				}
				used[token.pos.offset] = true
				opener, wrong := make_opener(folder, type, closers)
				if wrong != "" {
					append(&out.errors, Mark_Error{token.pos.offset, wrong})
				} else {
					out.openers[decl.names[0].pos.offset] = opener
				}
			}
		}
	}
}

@(private = "file")
proc_type :: proc(value: ^ast.Expr) -> ^ast.Proc_Type {
	lit := value.derived.(^ast.Proc_Lit) or_else nil
	return lit == nil ? nil : lit.type
}

// Finds what is held: the first result if a closer takes one, else the last `^T` parameter that a closer takes too.
// The last, because owners and `t: ^testing.T` come first: `peer_init(s: ^Server, p: ^Peer)`, `peer_destroy(s, p)`.
@(private = "file")
make_opener :: proc(folder: string, type: ^ast.Proc_Type, closers: []string) -> (opener: Opener, wrong: string) {
	package_of := folder_of(folder)
	taken: [dynamic]string
	// Plain numbers of a closer that takes just what this takes: `view_open(it, view)`, `view_close(it, view)`.
	// With other parameters beside it, a number both take is more likely a time or a size.
	numbers: [dynamic]string
	params := field_types(package_of, type.params)
	for closer in closers {
		members := package_of.groups[closer] or_else []string{closer}
		found := false
		for member in members {
			for declared in package_of.procs[member] {
				found = true
				types := field_types(package_of, declared.params)
				append(&taken, ..types)
				for type_text, i in types {
					if slice.equal(types, params) && slice.contains(WHOLE_NUMBERS, type_text) {
						append(&numbers, param_name(declared, i))
					}
				}
			}
		}
		if !found {
			return {}, strings.concatenate({"names `", closer, "`, which is no procedure of this package"})
		}
	}
	opener = {folder, closers, -1}
	if results := field_types(package_of, type.results); len(results) > 0 && results[0] != "" {
		if slice.contains(taken[:], results[0]) || slice.contains(taken[:], strings.concatenate({"^", results[0]})) {
			return opener, ""
		}
	}
	for param, i in params {
		if strings.has_prefix(param, "^") && param != "^testing.T" && slice.contains(taken[:], param) {
			opener.param = i
		}
		if name := param_name(type, i); slice.contains(WHOLE_NUMBERS, param) && slice.contains(numbers[:], name) {
			return {}, strings.concatenate({"is for a part numbered by `", name, "`, and the rule follows only whole variables"})
		}
	}
	if opener.param < 0 {
		return {}, "names a procedure that takes neither the first result nor a pointer parameter of this one"
	}
	return opener, ""
}

// The type of every parameter or result as written, without spaces. "" where it is left out.
@(private = "file")
field_types :: proc(folder: ^Folder, fields: ^ast.Field_List) -> []string {
	types: [dynamic]string
	if fields == nil {
		return nil
	}
	for field in fields.list {
		text := ""
		if field.type != nil {
			src := folder.srcs[field.type.pos.file]
			if field.type.end.offset <= len(src) {
				text, _ = strings.remove_all(src[field.type.pos.offset:field.type.end.offset], " ")
			}
		}
		for _ in 0 ..< max(1, len(field.names)) {
			append(&types, text)
		}
	}
	return types[:]
}

// Reports the marks of this file that say something impossible.
report_marks :: proc(c: ^Check) {
	file := must_file(c.file.fullpath)
	for group in c.file.comments {
		for token in group.list {
			for wrong in file.errors {
				if wrong.at == token.pos.offset {
					report(c, token.pos, "this `// must:` %s", wrong.text)
				}
			}
		}
	}
}

// --- folders ---

folder_of :: proc(path: string) -> ^Folder {
	if found, ok := folders[path]; ok {
		return found
	}
	out := new(Folder)
	folders[path] = out
	files, err := filepath.glob(strings.concatenate({path, "/*.odin"}))
	if err != nil {
		return out
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		decl := node.derived.(^ast.Value_Decl) or_else nil
		if decl == nil || len(decl.values) != len(decl.names) {
			return v
		}
		out := (^Folder)(v.data)
		for value, i in decl.values {
			name := decl.names[i].derived.(^ast.Ident) or_continue
			#partial switch n in value.derived {
			case ^ast.Proc_Lit:
				known := out.procs[name.name]
				append(&known, n.type)
				out.procs[name.name] = known
				out.bodies[n.type] = n.body
			case ^ast.Proc_Group:
				members: [dynamic]string
				for arg in n.args {
					if member, ok := arg.derived.(^ast.Ident); ok {
						append(&members, member.name)
					}
				}
				out.groups[name.name] = members[:]
			}
		}
		return v
	}
	v := ast.Visitor{visit, out}
	for name in files {
		src, read_err := os.read_entire_file(name, context.allocator)
		out.srcs[name] = string(src)
		file := read_err == nil ? parse_quietly(name, string(src)) : nil
		if file == nil {
			continue
		}
		for decl in file.decls {
			ast.walk(&v, decl)
		}
	}
	return out
}

// --- what a procedure does with an argument ---

@(private = "file")
Taking :: struct {
	folder: string,
	name:   string,
	param:  int,
	closer: string,
}

@(private = "file")
takings: map[Taking]bool

@(private = "file")
Take_Walk :: struct {
	folder: string,
	name:   string, // of the parameter
	opener: Opener,
	takes:  bool,
}

// Whether the procedure closes its parameter, or keeps a copy of it somewhere.
proc_takes :: proc(folder, name: string, param: int, opener: Opener) -> bool {
	key := Taking{folder, name, param, opener.closers[0]}
	if known, ok := takings[key]; ok {
		return known
	}
	takings[key] = false // for one that calls itself
	from := folder_of(folder)
	if group, ok := from.groups[name]; ok {
		for member in group {
			if proc_takes(folder, member, param, opener) {
				takings[key] = true
				return true
			}
		}
		return false
	}
	declared, known := from.procs[name]
	if !known {
		return true // a procedure value
	}
	for type in declared {
		body := from.bodies[type]
		if body == nil {
			takings[key] ||= closes_by_name(name) // foreign
			continue
		}
		w := Take_Walk {
			folder = folder,
			name   = param_name(type, param),
			opener = opener,
		}
		v := ast.Visitor{visit_taking, &w}
		ast.walk(&v, body)
		takings[key] ||= w.takes
	}
	return takings[key]
}

// The name of a procedure's parameter, "" if the folder declares no such procedure.
param_of :: proc(folder, name: string, param: int) -> string {
	declared := folder_of(folder).procs[name] or_else nil
	return len(declared) == 0 ? "" : param_name(declared[0], param)
}

// The name of parameter number `param`. A variadic one gives its name to all that follow.
param_name :: proc(type: ^ast.Proc_Type, param: int) -> string {
	at := 0
	if type.params == nil {
		return ""
	}
	last := ""
	for field in type.params.list {
		for name in field.names {
			#partial switch n in name.derived {
			case ^ast.Ident:
				last = n.name
			case ^ast.Poly_Type:
				last = n.type.name
			}
			if at == param {
				return last
			}
			at += 1
		}
	}
	return last // variadic
}

@(private = "file")
visit_taking :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return nil
	}
	w := (^Take_Walk)(v.data)
	#partial switch n in node.derived {
	case ^ast.Return_Stmt:
		for result in n.results {
			w.takes ||= is_copy_of(result, w.name)
		}
	case ^ast.Assign_Stmt:
		for value in n.rhs {
			w.takes ||= is_copy_of(value, w.name)
		}
	case ^ast.Value_Decl:
		for value in n.values {
			w.takes ||= is_copy_of(value, w.name)
		}
	case ^ast.Comp_Lit:
		for elem in n.elems {
			w.takes ||= is_copy_of(elem, w.name)
		}
	case ^ast.Call_Expr:
		for arg, i in n.args {
			if is_copy_of(arg, w.name) {
				w.takes ||= call_takes(w, n, i)
			}
		}
	}
	return w.takes ? nil : v
}

@(private = "file")
call_takes :: proc(w: ^Take_Walk, call: ^ast.Call_Expr, arg: int) -> bool {
	#partial switch e in ast.unparen_expr(call.expr).derived {
	case ^ast.Ident:
		switch {
		case slice.contains(w.opener.closers, e.name):
			return true
		case e.name in folder_of(w.folder).procs || e.name in folder_of(w.folder).groups:
			return proc_takes(w.folder, e.name, arg, w.opener)
		}
		return keeps_by_name(e.name) || closes_by_name(e.name)
	case ^ast.Selector_Expr:
		name := e.field.name
		return slice.contains(w.opener.closers, name) || keeps_by_name(name) || closes_by_name(name)
	}
	return true
}

// `x`, `&x`, `x^`, `T(x)` and `field = x`, but not `x.y` or `f(x)`.
is_copy_of :: proc(expr: ^ast.Expr, name: string) -> bool {
	bare := bare_operand(expr)
	if bare == nil || name == "" {
		return false
	}
	ident, ok := bare.derived.(^ast.Ident)
	return ok && ident.name == name
}

// What is left without parentheses, `&`, `^`, casts and `field =`. nil for anything that is no name or field.
bare_operand :: proc(expr: ^ast.Expr) -> ^ast.Expr {
	at := expr
	for at != nil {
		#partial switch e in at.derived {
		case ^ast.Paren_Expr:
			at = e.expr
		case ^ast.Field_Value:
			at = e.value
		case ^ast.Type_Cast:
			at = e.expr
		case ^ast.Auto_Cast:
			at = e.expr
		case ^ast.Deref_Expr:
			at = e.expr
		case ^ast.Unary_Expr:
			if e.op.kind != .And {
				return nil
			}
			at = e.expr
		case ^ast.Call_Expr:
			if len(e.args) != 1 || !is_type_name(e.expr) {
				return nil
			}
			at = e.args[0]
		case ^ast.Ident, ^ast.Selector_Expr:
			return at
		case:
			return nil
		}
	}
	return nil
}

// Whether `name(x)` is a cast, as far as the text tells: types are written `Like_This`.
@(private = "file")
is_type_name :: proc(expr: ^ast.Expr) -> bool {
	name := ""
	#partial switch e in ast.unparen_expr(expr).derived {
	case ^ast.Ident:
		name = e.name
	case ^ast.Selector_Expr:
		name = e.field.name
	case ^ast.Pointer_Type, ^ast.Multi_Pointer_Type, ^ast.Distinct_Type:
		return true
	}
	switch name {
	case "":
		return false
	case "rawptr", "uintptr", "int", "uint", "i32", "u32", "i64", "u64":
		return true
	}
	return name[0] >= 'A' && name[0] <= 'Z'
}

closes_by_name :: proc(name: string) -> bool {
	return has_word(name, {"close", "destroy", "free", "delete", "release", "shutdown", "unload", "deinit", "fini"})
}

keeps_by_name :: proc(name: string) -> bool {
	return has_word(name, {"append", "push", "insert", "inject", "add", "put", "enqueue", "assign", "create", "spawn", "register", "new"})
}

// `net_close` and `closesocket` hold "close", `address` does not hold "add".
@(private = "file")
has_word :: proc(name: string, words: []string) -> bool {
	lower := strings.to_lower(name)
	for part in strings.split(lower, "_") {
		for word in words {
			if part == word || (len(word) >= 5 && strings.contains(part, word)) {
				return true
			}
		}
	}
	return false
}
