package odin_lint

import "core:fmt"
import "core:odin/ast"
import "core:odin/tokenizer"
import tf "core:odin/tool-format"
import "core:path/filepath"
import "core:slice"
import "core:strings"

/*
What a procedure may touch besides its arguments, as a comment above it:

	// needs: files, clock
	// needs: nothing

Everything it calls in its own package counts too, so a file opened three calls down is found. Above the `package` line
the comment holds for every procedure of the file that has none of its own. Procedures without a comment are free.

A package outside Odin's core is not looked into: it is a need of its own, written as its name. A procedure handed over
as an argument is charged to whoever hands it over, not to the one that calls its parameter.
*/

NEEDS_MARK :: "needs:"
NOTHING :: "nothing"

NEEDS := [?]string {
	"files",
	"network",
	"clock",
	"random",
	"console",
	"process", // arguments, environment, other programs, exit
	"threads", // and locks
	"memory", // the heap. An allocator that is handed over is not a need
	"globals", // package variables that can change
	"callbacks", // procedures kept in fields and variables
	"foreign", // C libraries, the system, assembly
}

// Core packages by folder, the longest match first. "" is for those that touch nothing by themselves; what a single
// procedure of them needs is decided in `need_by_name`.
@(private = "file")
CORE := [?][2]string {
	{"math/rand", "random"},
	{"mem/virtual", ""},
	{"path", ""},
	{"math", ""},
	{"mem", ""},
	{"slice", ""},
	{"strings", ""},
	{"strconv", ""},
	{"unicode", ""},
	{"bytes", ""},
	{"bufio", ""},
	{"io", ""},
	{"container", ""},
	{"encoding", ""},
	{"compress", ""},
	{"image", ""},
	{"text", ""},
	{"hash", ""},
	{"crypto", ""},
	{"diff", ""},
	{"sort", ""},
	{"reflect", ""},
	{"relative", ""},
	{"simd", ""},
	{"testing", ""},
	{"fmt", ""},
	{"time", ""},
	{"odin", ""},
	{"runtime", ""},
	{"builtin", ""},
	{"intrinsics", ""},
	{"os", "files"},
	{"net", "network"},
	{"nbio", "network"},
	{"thread", "threads"},
	{"sync", "threads"},
	{"log", "console"},
	{"terminal", "console"},
	{"sys", "foreign"},
	{"c", "foreign"},
	{"dynlib", "foreign"},
	{"debug", "foreign"},
	{"sanitizer", ""},
}

@(private = "file")
CLOCK_NAMES := [?]string {
	"now",
	"since",
	"sleep",
	"accurate_sleep",
	"tick_now",
	"tick_since",
	"tick_lap_time",
	"stopwatch_start",
	"stopwatch_stop",
	"stopwatch_duration",
	"clock_from_stopwatch",
	"precise_clock_from_stopwatch",
	"benchmark",
	"read_cycle_counter",
	"tsc_frequency",
	"SCOPED_TICK_DURATION",
}

@(private = "file")
OS_TEXT_NAMES := [?]string { 	// work on names of files, or on what was read before
	"base",
	"basename",
	"dir",
	"ext",
	"stem",
	"short_stem",
	"long_ext",
	"split_filename",
	"split_filename_all",
	"split_path",
	"split_path_list",
	"join_path",
	"join_filename",
	"clean_path",
	"match",
	"error_string",
	"error_to_io_error",
	"is_platform_error",
	"is_path_separator",
	"is_absolute_path",
	"replace_path_separators",
	"file_info_clone",
	"file_info_delete",
	"file_info_slice_delete",
	"heap_allocator",
	"perm",
	"perm_number",
	"name",
	"fd",
}

@(private = "file")
OS_PROCESS_PREFIXES := [?]string {
	"exit",
	"process_",
	"current_process_info",
	"free_process_info",
	"get_args",
	"get_env",
	"lookup_env",
	"set_env",
	"unset_env",
	"clear_env",
	"environ",
	"get_pid",
	"get_ppid",
	"get_uid",
	"get_euid",
	"get_gid",
	"get_egid",
	"get_processor_core_count",
	"get_current_thread_id",
}

@(private = "file")
Mention :: struct {
	pos:    tokenizer.Pos,
	need:   string, // "" when it calls `callee`
	what:   string, // as shown to the reader
	callee: Decl_Key,
}

// Where a need comes from.
@(private = "file")
Cause :: struct {
	what: string,
	pos:  tokenizer.Pos,
}

@(private = "file")
Decl_Key :: struct {
	file, offset: int,
}

@(private = "file")
Body :: struct {
	c:        ^Check,
	name:     string,
	lit:      ^ast.Proc_Lit,
	declared: Maybe([]string),
	mentions: [dynamic]Mention, // in the order they are written
	needs:    map[string]Cause, // its own and those of what it calls
}

@(private = "file")
Package :: struct {
	read:    bool,
	bodies:  map[Decl_Key]^Body,
	order:   [dynamic]^Body,
	stray:   [dynamic]Stray,
}

@(private = "file")
Stray :: struct {
	pos:  tokenizer.Pos,
	text: string,
}

@(private = "file")
the_package: Package

rule_needs :: proc(c: ^Check) {
	if !has_needs(c) {
		return
	}
	read_package(c.sem)
	for stray in the_package.stray {
		if stray.pos.file == c.file.fullpath {
			report(c, stray.pos, "%s", stray.text)
		}
	}
	for body in the_package.order {
		allowed, is_declared := body.declared.?
		if is_declared && body.c.file.fullpath == c.file.fullpath {
			check_needs(c, body, allowed)
		}
	}
}

// What a procedure needs, sorted, and false if it is not one that this reads.
needs_of :: proc(c: ^Check, lit: ^ast.Proc_Lit) -> (needs: []string, ok: bool) {
	read_package(c.sem)
	for body in the_package.order {
		if body.c.file.fullpath == c.file.fullpath && body.lit.pos.offset == lit.pos.offset {
			needs, _ = slice.map_keys(body.needs) // the arena grows
			slice.sort(needs)
			return needs, true
		}
	}
	return
}

@(private = "file")
check_needs :: proc(c: ^Check, body: ^Body, allowed: []string) {
	told: map[string]bool
	for m in body.mentions {
		missing: [dynamic]string
		cause: Cause
		if m.need != "" {
			if !slice.contains(allowed, m.need) && !told[m.need] {
				append(&missing, m.need)
			}
		} else {
			callee := the_package.bodies[m.callee]
			for need in callee.needs {
				if !slice.contains(allowed, need) && !told[need] {
					append(&missing, need)
				}
			}
			slice.sort(missing[:])
			if len(missing) > 0 {
				cause = callee.needs[missing[0]]
			}
		}
		if len(missing) == 0 {
			continue
		}
		for need in missing {
			told[need] = true
		}
		through := ""
		if cause.what != "" {
			through = fmt.aprintf(
				" (%s at %s:%d)",
				cause.what,
				filepath.base(cause.pos.file),
				cause.pos.line,
			)
		}
		list := strings.join(missing[:], ", ")
		report(
			c,
			m.pos,
			"`%s` says it needs %s, but %s needs %s%s. Hand the result in as an argument, or add %s to its `// needs:`",
			body.name,
			len(allowed) == 0 ? NOTHING : fmt.aprintf("only %s", strings.join(allowed, ", ")),
			m.what,
			list,
			through,
			list,
		)
	}
}

@(private = "file")
needs_text :: proc(token: tokenizer.Token) -> (text: string, ok: bool) {
	if !strings.has_prefix(token.text, "//") {
		return
	}
	text = strings.trim_space(token.text[2:])
	if !strings.has_prefix(text, NEEDS_MARK) {
		return
	}
	text = text[len(NEEDS_MARK):]
	if end := strings.index(text, "//"); end >= 0 {
		text = text[:end]
	}
	return strings.trim_space(text), true
}

@(private = "file")
has_needs :: proc(c: ^Check) -> bool {
	for group in c.file.comments {
		for token in group.list {
			if _, ok := needs_text(token); ok {
				return true
			}
		}
	}
	return false
}

@(private = "file")
read_package :: proc(sem: ^tf.Semantics) {
	if the_package.read {
		return
	}
	the_package.read = true
	for &exported in sem.exported {
		loaded := load_file(sem, &exported) or_continue
		c := new_clone(loaded)
		read_bodies(c)
	}
	for body in the_package.order {
		w := Walk {
			c    = body.c,
			body = body,
		}
		v := ast.Visitor{visit_needs, &w}
		ast.walk(&v, body.lit.body)
		follow_deferred(body)
	}
	settle_needs()
}

@(private = "file")
Reader :: struct {
	c:      ^Check,
	lines: []string,
	marks:  map[int]tokenizer.Token, // by line
	used:   map[int]bool,
	header: Maybe([]string),
}

@(private = "file")
read_bodies :: proc(c: ^Check) {
	r := Reader {
		c     = c,
		lines = strings.split_lines(c.file.src),
	}
	for group in c.file.comments {
		for token in group.list {
			text := needs_text(token) or_continue
			r.marks[token.pos.line] = token
			if token.pos.offset < c.file.pkg_token.pos.offset {
				r.used[token.pos.line] = true
				r.header = read_needs(c, token.pos, text)
			}
		}
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		r := (^Reader)(v.data)
		if node == nil || is_inactive(r.c, node) {
			return nil
		}
		if decl, ok := node.derived.(^ast.Value_Decl); ok {
			for value, i in decl.values {
				lit, is_lit := value.derived.(^ast.Proc_Lit)
				if is_lit && i < len(decl.names) && !decl.is_mutable {
					add_body(r, decl.names[i], lit)
				}
			}
		}
		return v
	}
	v := ast.Visitor{visit, &r}
	for decl in c.file.decls {
		ast.walk(&v, decl)
	}
	for line, token in r.marks {
		if !r.used[line] {
			append(
				&the_package.stray,
				Stray{token.pos, "stands above no procedure, so nothing checks it"},
			)
		}
	}
}

@(private = "file")
add_body :: proc(r: ^Reader, name_expr: ^ast.Expr, lit: ^ast.Proc_Lit) {
	name, is_ident := name_expr.derived.(^ast.Ident)
	if !is_ident {
		return
	}
	declared := r.header
	for line := name.pos.line - 1; line > 0; line -= 1 {
		text := strings.trim_space(r.lines[line - 1])
		if !strings.has_prefix(text, "//") && !strings.has_prefix(text, "@") {
			break
		}
		if token, ok := r.marks[line]; ok && !r.used[line] {
			r.used[line] = true
			declared = read_needs(r.c, token.pos, needs_text(token) or_else "")
		}
	}
	if lit.body == nil {
		return
	}
	body := new_clone(Body{c = r.c, name = name.name, lit = lit, declared = declared})
	the_package.bodies[{r.c.exported.file, name.pos.offset}] = body
	append(&the_package.order, body)
}

@(private = "file")
read_needs :: proc(c: ^Check, pos: tokenizer.Pos, text: string) -> []string {
	needs: [dynamic]string
	if text == NOTHING {
		return needs[:]
	}
	for part in strings.split(text, ",") {
		word := strings.trim_space(part)
		if !is_need(c, word) {
			append(
				&the_package.stray,
				Stray {
					pos,
					fmt.aprintf(
						"`%s` is not a need. There are %s, the name of a package this one imports, or `%s` alone",
						word,
						strings.join(NEEDS[:], ", "),
						NOTHING,
					),
				},
			)
		}
		append(&needs, word)
	}
	return needs[:]
}

@(private = "file")
is_need :: proc(c: ^Check, word: string) -> bool {
	if slice.contains(NEEDS[:], word) {
		return true
	}
	for e in c.sem.entities {
		if word != "" && e.pkg == word {
			return true
		}
	}
	return false
}

@(private = "file")
Walk :: struct {
	c:     ^Check,
	body:  ^Body,
	given: map[int]Given, // by the offset of the called name
}

// What a call hands over, so that the callee does not take it from the context.
@(private = "file")
Given :: struct {
	allocator, generator: bool,
}

@(private = "file")
mention :: proc(w: ^Walk, pos: tokenizer.Pos, need, what: string) {
	if need != "" && !is_accepted(w.c, pos) {
		append(&w.body.mentions, Mention{pos = pos, need = need, what = what})
	}
}

@(private = "file")
is_accepted :: proc(c: ^Check, pos: tokenizer.Pos) -> bool {
	return slice.contains(c.ignores[pos.line][:], "needs")
}

@(private = "file")
visit_needs :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	w := (^Walk)(v.data)
	if node == nil || is_inactive(w.c, node) {
		return nil
	}
	#partial switch n in node.derived {
	case ^ast.Call_Expr:
		visit_call(w, n)
	case ^ast.Ident:
		visit_name(w, n)
	case ^ast.Selector_Expr:
		if text_of(w.c, n) == "context.allocator" {
			mention(w, n.pos, "memory", "`context.allocator`")
		}
	case ^ast.Assign_Stmt:
		for target in n.lhs {
			index, is_index := ast.unparen_expr(target).derived.(^ast.Index_Expr)
			if is_index &&
			   strings.has_prefix(strings.trim_prefix(type_of(w.c, index.expr), "^"), "map[") {
				mention(w, target.pos, "memory", "a new key in a map")
			}
		}
	case ^ast.Comp_Lit:
		type := n.type == nil ? "" : text_of(w.c, n.type)
		if len(n.elems) > 0 &&
		   (strings.has_prefix(type, "map[") || strings.has_prefix(type, "[dynamic]")) {
			mention(w, n.pos, "memory", fmt.aprintf("`%s{{...}}`", type))
		}
	}
	return v
}

@(private = "file")
visit_call :: proc(w: ^Walk, call: ^ast.Call_Expr) {
	given: Given
	for arg in call.args {
		value := arg
		if named, ok := arg.derived.(^ast.Field_Value); ok {
			value = named.value
		}
		type := type_of(w.c, value)
		given.allocator ||= type == "Allocator" // `context.allocator` is a need by itself
		given.generator ||= type == "Random_Generator"
		if kept_procedure(w.c, value) {
			mention(w, value.pos, "callbacks", fmt.aprintf("`%s`", text_of(w.c, value)))
		}
	}
	callee := ast.unparen_expr(call.expr)
	#partial switch e in callee.derived {
	case ^ast.Ident:
		w.given[e.pos.offset] = given
	case ^ast.Selector_Expr:
		w.given[e.field.pos.offset] = given
	}
	if kept_procedure(w.c, callee) {
		mention(w, call.pos, "callbacks", fmt.aprintf("`%s`", text_of(w.c, callee)))
	}
}

// A procedure that comes out of a field, a variable or a table, so nobody can say here what it does.
@(private = "file")
kept_procedure :: proc(c: ^Check, expr: ^ast.Expr) -> bool {
	#partial switch e in ast.unparen_expr(expr).derived {
	case ^ast.Ident:
		known := entity(c, entity_at(c, e.pos.offset)) or_return
		return known.kind == .Variable && strings.has_prefix(type_of(c, e), "proc")
	case ^ast.Selector_Expr:
		known := entity(c, entity_at(c, e.field.pos.offset)) or_return
		return(
			(known.kind == .Variable || known.kind == .Field) &&
			strings.has_prefix(type_of(c, e), "proc") \
		)
	case ^ast.Index_Expr, ^ast.Call_Expr:
		return strings.has_prefix(type_of(c, expr), "proc")
	}
	return false
}

@(private = "file")
visit_name :: proc(w: ^Walk, name: ^ast.Ident) {
	for found in tf.find_idents(w.c.exported.uses, name.pos.offset) {
		e := entity(w.c, found.entity) or_continue
		key := Decl_Key{e.file, e.offset}
		is_own := e.file >= 0 && e.file < len(w.c.sem.exported) && e.pkg != ""
		#partial switch e.kind {
		case .Procedure:
			if key in the_package.bodies {
				if !is_accepted(w.c, name.pos) {
					append(
						&w.body.mentions,
						Mention {
							pos = name.pos,
							what = fmt.aprintf("`%s`", name.name),
							callee = key,
						},
					)
				}
			} else if is_own {
				mention(w, name.pos, "foreign", fmt.aprintf("`%s`", name.name))
			} else if e.pkg != "" {
				outside_needs(w, name, e, entity_type(w.c, found.entity))
			}
		case .Asm:
			mention(w, name.pos, "foreign", fmt.aprintf("`%s`", name.name))
		case .Builtin:
			if strings.has_prefix(e.name, "syscall") {
				mention(w, name.pos, "foreign", fmt.aprintf("`%s`", e.name))
			} else if e.name == "read_cycle_counter" {
				mention(w, name.pos, "clock", fmt.aprintf("`%s`", e.name))
			}
		case .Variable:
			if is_own || e.pkg == "" {
				if (is_own && !shared_is_inside(w.c, e) || has_attribute(e, "static")) &&
				   !has_attribute(e, "rodata") {
					mention(w, name.pos, "globals", fmt.aprintf("`%s`", name.name))
				}
			} else if folder := core_folder(w.c, e); folder == "os" {
				mention(
					w,
					name.pos,
					e.name == "args" ? "process" : "console",
					fmt.aprintf("`os.%s`", e.name),
				)
			} else if folder == "" {
				mention(w, name.pos, e.pkg, fmt.aprintf("`%s.%s`", e.pkg, e.name))
			}
		}
	}
}

@(private = "file")
has_attribute :: proc(e: ^tf.Entity, name: string) -> bool {
	for attribute in e.attributes {
		if attribute.name == name {
			return true
		}
	}
	return false
}

// "math/rand" for what Odin itself brings, "" for everything else.
@(private = "file")
core_folder :: proc(c: ^Check, e: ^tf.Entity) -> string {
	dir := filepath.dir(c.sem.files[e.file])
	for root in ([2]string{"/core/", "/base/"}) {
		if at := strings.last_index(dir, root); at >= 0 {
			folder := dir[at + len(root):]
			for known in CORE {
				if folder == known[0] || strings.has_prefix(folder, fmt.tprintf("%s/", known[0])) {
					return folder
				}
			}
		}
	}
	return ""
}

@(private = "file")
outside_needs :: proc(w: ^Walk, name: ^ast.Ident, e: ^tf.Entity, type: string) {
	what := fmt.aprintf("`%s.%s`", e.pkg, name.name)
	folder := e.pkg == "intrinsics" || e.pkg == "builtin" ? e.pkg : core_folder(w.c, e)
	if folder == "" {
		mention(w, name.pos, e.pkg, what)
		return
	}
	given := w.given[name.pos.offset]
	open := strings.index_byte(type, '(')
	close := open < 0 ? -1 : matching_paren(type, open)
	if close >= 0 {
		takes, gives := type[open:close], type[close:]
		if !given.allocator &&
		   (has_word(takes, "Allocator") || strings.contains(gives, "Allocator_Error")) {
			mention(w, name.pos, "memory", what)
		}
		if !given.generator && has_word(takes, "Random_Generator") {
			mention(w, name.pos, "random", what)
		}
	}
	mention(w, name.pos, need_by_name(folder, e.name), what)
}

@(private = "file")
has_word :: proc(text, word: string) -> bool {
	at := strings.index(text, word)
	if at < 0 {
		return false
	}
	end := at + len(word)
	return(
		(at == 0 || !is_name_byte(text[at - 1])) &&
		(end == len(text) || !is_name_byte(text[end])) \
	)
}

@(private = "file")
need_by_name :: proc(folder, name: string) -> string {
	starts :: proc(name: string, prefixes: ..string) -> bool {
		for prefix in prefixes {
			if strings.has_prefix(name, prefix) {
				return true
			}
		}
		return false
	}
	switch folder {
	case "math/rand":
		return "" // the generator in the type says it
	case "fmt":
		return starts(name, "print", "eprint") ? "console" : starts(name, "fprint") ? "files" : ""
	case "runtime":
		return starts(name, "print") ? "console" : ""
	case "time":
		return slice.contains(CLOCK_NAMES[:], name) ? "clock" : ""
	case "crypto":
		return starts(name, "rand_bytes", "random_generator") ? "random" : ""
	case "path/filepath":
		return name == "abs" ? "files" : ""
	case "os":
		switch {
		case slice.contains(OS_TEXT_NAMES[:], name):
			return ""
		case starts(name, ..OS_PROCESS_PREFIXES[:]):
			return "process"
		case name == "random_string":
			return "random"
		case name == "print_error":
			return "console"
		}
		return "files"
	}
	for known in CORE {
		if folder == known[0] || strings.has_prefix(folder, fmt.tprintf("%s/", known[0])) {
			if known[1] == "" &&
			   (strings.contains(name, "_file") || strings.contains(name, "from_path")) {
				return "files"
			}
			return known[1]
		}
	}
	return ""
}

// `@(deferred_out=unlock)` calls `unlock` wherever this is called.
@(private = "file")
follow_deferred :: proc(body: ^Body) {
	e := entity(body.c, entity_at(body.c, body_offset(body))) or_else nil
	if e == nil {
		return
	}
	for attribute in e.attributes {
		if !strings.has_prefix(attribute.name, "deferred") {
			continue
		}
		for key, other in the_package.bodies {
			if other.name == attribute.value {
				append(
					&body.mentions,
					Mention {
						pos = body.lit.pos,
						what = fmt.aprintf("`%s`", other.name),
						callee = key,
					},
				)
			}
		}
	}
}

@(private = "file")
body_offset :: proc(body: ^Body) -> int {
	for key, other in the_package.bodies {
		if other == body {
			return key.offset
		}
	}
	return -1
}

// Hands the needs of each procedure to its callers until nothing changes. A comment is taken at its word: the
// procedure under it is checked against it on its own.
@(private = "file")
settle_needs :: proc() {
	for body in the_package.order {
		if declared, ok := body.declared.?; ok {
			for need in declared {
				body.needs[need] = {"as it says itself", body.lit.pos}
			}
			continue
		}
		for m in body.mentions {
			if m.need != "" && m.need not_in body.needs {
				body.needs[m.need] = {m.what, m.pos}
			}
		}
	}
	for changed := true; changed; {
		changed = false
		for body in the_package.order {
			if _, is_declared := body.declared.?; is_declared {
				continue
			}
			for m in body.mentions {
				if m.need != "" {
					continue
				}
				for need, cause in the_package.bodies[m.callee].needs {
					if need not_in body.needs {
						body.needs[need] = cause
						changed = true
					}
				}
			}
		}
	}
}
