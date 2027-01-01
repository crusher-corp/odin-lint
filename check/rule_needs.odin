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

The other way round, what a procedure must not touch, with all else free:

	// never: network, blocking

It takes the same words, and `blocking`. What nobody looks into (callbacks, foreign code, other packages) is silent here
unless it is named too.
*/

NEEDS_MARK :: "needs:"
NEVER_MARK :: "never:"
BLOCKING :: "blocking" // waits for a lock, a thread, a file, the network or a time. Only for `never:`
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
	via:  ^Body, // the procedure it was called through, nil where it happens
}

// What the comments above a procedure say.
@(private = "file")
Limits :: struct {
	needs: Maybe([]string),
	never: []string,
}

@(private = "file")
Decl_Key :: struct {
	file, offset: int,
}

@(private = "file")
Body :: struct {
	c:            ^Check,
	name:         string,
	lit:          ^ast.Proc_Lit,
	using limits: Limits,
	mentions:     [dynamic]Mention, // in the order they are written
	reaches:      map[string]Cause, // its own needs and those of what it calls, and BLOCKING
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
	if !has_limits(c) {
		return
	}
	read_package(c.sem)
	for stray in the_package.stray {
		if stray.pos.file == c.file.fullpath {
			report(c, stray.pos, "%s", stray.text)
		}
	}
	for body in the_package.order {
		if body.c.file.fullpath != c.file.fullpath {
			continue
		}
		if allowed, is_declared := body.needs.?; is_declared {
			check_needs(c, body, allowed)
		}
		check_never(c, body)
	}
}

// What a procedure needs, sorted, and false if it is not one that this reads.
needs_of :: proc(c: ^Check, lit: ^ast.Proc_Lit) -> (needs: []string, ok: bool) {
	read_package(c.sem)
	for body in the_package.order {
		if body.c.file.fullpath == c.file.fullpath && body.lit.pos.offset == lit.pos.offset {
			found: [dynamic]string
			for need in body.reaches {
				if need != BLOCKING {
					append(&found, need)
				}
			}
			slice.sort(found[:])
			return found[:], true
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
			if m.need != BLOCKING && !slice.contains(allowed, m.need) && !told[m.need] {
				append(&missing, m.need)
			}
		} else {
			callee := the_package.bodies[m.callee]
			for need in callee.reaches {
				if need != BLOCKING && !slice.contains(allowed, need) && !told[need] {
					append(&missing, need)
				}
			}
			slice.sort(missing[:])
			if len(missing) > 0 {
				cause = callee.reaches[missing[0]]
			}
		}
		if len(missing) == 0 {
			continue
		}
		for need in missing {
			told[need] = true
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
			way_to(cause, missing[0]),
			list,
		)
	}
}

@(private = "file")
check_never :: proc(c: ^Check, body: ^Body) {
	for denied, i in body.never {
		if slice.contains(body.never[:i], denied) {
			continue
		}
		for m in body.mentions {
			cause: Cause
			if m.need == "" {
				if the_package.bodies[m.callee] == body {
					continue
				}
				cause = the_package.bodies[m.callee].reaches[denied] or_continue
			} else if m.need != denied {
				continue
			}
			report(
				c,
				m.pos,
				"`%s` says `never: %s`, but %s %s%s",
				body.name,
				denied,
				m.what,
				denied == BLOCKING ? "can wait" : fmt.aprintf("needs %s", denied),
				way_to(cause, denied),
			)
			break // the first place is enough
		}
	}
}

// " (through `read`, `os.open` at files.odin:12)", or "" when it happens right there.
@(private = "file")
way_to :: proc(cause: Cause, need: string) -> string {
	if cause.what == "" {
		return ""
	}
	b := strings.builder_make()
	strings.write_string(&b, " (")
	last := cause
	for last.via != nil {
		fmt.sbprintf(&b, "%s`%s`, ", last == cause ? "through " : "", last.via.name)
		last = last.via.reaches[need]
	}
	fmt.sbprintf(&b, "%s at %s:%d)", last.what, filepath.base(last.pos.file), last.pos.line)
	return strings.to_string(b)
}

// The words of a `// needs:` or `// never:` comment.
@(private = "file")
limit_text :: proc(token: tokenizer.Token) -> (mark, text: string, ok: bool) {
	if !strings.has_prefix(token.text, "//") {
		return
	}
	text = strings.trim_space(token.text[2:])
	switch {
	case strings.has_prefix(text, NEEDS_MARK):
		mark = NEEDS_MARK
	case strings.has_prefix(text, NEVER_MARK):
		mark = NEVER_MARK
	case:
		return
	}
	text = text[len(mark):]
	if end := strings.index(text, "//"); end >= 0 {
		text = text[:end]
	}
	return mark, strings.trim_space(text), true
}

@(private = "file")
has_limits :: proc(c: ^Check) -> bool {
	for group in c.file.comments {
		for token in group.list {
			if _, _, ok := limit_text(token); ok {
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
	header: Limits,
}

@(private = "file")
read_bodies :: proc(c: ^Check) {
	r := Reader {
		c     = c,
		lines = strings.split_lines(c.file.src),
	}
	for group in c.file.comments {
		for token in group.list {
			mark, text := limit_text(token) or_continue
			r.marks[token.pos.line] = token
			if token.pos.offset < c.file.pkg_token.pos.offset {
				r.used[token.pos.line] = true
				read_limit(c, &r.header, token.pos, mark, text)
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
	own: Limits
	for line := name.pos.line - 1; line > 0; line -= 1 {
		text := strings.trim_space(r.lines[line - 1])
		if !strings.has_prefix(text, "//") && !strings.has_prefix(text, "@") {
			break
		}
		if token, ok := r.marks[line]; ok && !r.used[line] {
			r.used[line] = true
			if mark, words, is_limit := limit_text(token); is_limit {
				read_limit(r.c, &own, token.pos, mark, words)
			}
		}
	}
	if own.needs == nil {
		own.needs = r.header.needs
	}
	if own.never == nil {
		own.never = r.header.never
	}
	if lit.body == nil {
		return
	}
	body := new_clone(Body{c = r.c, name = name.name, lit = lit, limits = own})
	the_package.bodies[{r.c.exported.file, name.pos.offset}] = body
	append(&the_package.order, body)
}

@(private = "file")
read_limit :: proc(c: ^Check, limits: ^Limits, pos: tokenizer.Pos, mark, text: string) {
	words: [dynamic]string
	if mark == NEVER_MARK {
		append(&words, ..limits.never) // a second line adds to the first
	}
	for part in strings.split(text, ",") {
		word := strings.trim_space(part)
		if mark == NEEDS_MARK && text == NOTHING {
			break
		}
		if !is_need(c, word) && !(mark == NEVER_MARK && word == BLOCKING) {
			append(
				&the_package.stray,
				Stray {
					pos,
					fmt.aprintf(
						"`%s` is not a need. There are %s, the name of a package this one imports, or `%s`%s",
						word,
						strings.join(NEEDS[:], ", "),
						mark == NEVER_MARK ? BLOCKING : NOTHING,
						mark == NEVER_MARK ? "" : " alone",
					),
				},
			)
		}
		append(&words, word)
	}
	if mark == NEVER_MARK {
		limits.never = words[:]
	} else {
		limits.needs = words[:]
	}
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
	need := need_by_name(folder, e.name)
	mention(w, name.pos, need, what)
	if can_wait(folder, e.name, need) {
		mention(w, name.pos, BLOCKING, what)
	}
}

@(private = "file")
can_wait :: proc(folder, name, need: string) -> bool {
	starts :: proc(name: string, prefixes: []string) -> bool {
		for prefix in prefixes {
			if strings.has_prefix(name, prefix) {
				return true
			}
		}
		return false
	}
	switch folder {
	case "time":
		return name == "sleep" || name == "accurate_sleep"
	case "net":
		return starts(name, {"accept", "dial", "recv", "send", "resolve", "get_dns", "enumerate"})
	case "nbio":
		return starts(name, {"run", "tick", "open_sync", "read_entire_file"})
	case "thread":
		return starts(name, {"join", "destroy", "pool_join", "pool_finish", "pool_destroy", "pool_shutdown"})
	case "os":
		return need == "files" || starts(name, {"process_wait", "process_exec"})
	case "sync/chan":
		return starts(name, {"send", "recv", "select"})
	}
	if folder == "sync" || strings.has_prefix(folder, "sync/") {
		if strings.contains(name, "try_") || strings.contains(name, "unlock") {
			return false
		}
		return(
			strings.contains(name, "lock") ||
			strings.contains(name, "guard") ||
			strings.has_suffix(name, "wait") ||
			strings.contains(name, "wait_with_timeout") ||
			starts(name, {"once_do", "park"}) \
		)
	}
	return need == "files"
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
		for need in body.needs.? or_else nil {
			body.reaches[need] = {"as it says itself", body.lit.pos, nil}
		}
		for m in body.mentions {
			if m.need != "" && passes_on(body, m.need) {
				body.reaches[m.need] = {m.what, m.pos, nil}
			}
		}
	}
	for changed := true; changed; {
		changed = false
		for body in the_package.order {
			for m in body.mentions {
				if m.need != "" {
					continue
				}
				callee := the_package.bodies[m.callee]
				if callee == body {
					continue // adding to a map while going through it
				}
				for need in callee.reaches {
					if passes_on(body, need) {
						body.reaches[need] = {m.what, m.pos, callee}
						changed = true
					}
				}
			}
		}
	}
}

// Whether `need` is news to the callers of `body`. Waiting is no need, so a `// needs:` comment does not speak of it.
@(private = "file")
passes_on :: proc(body: ^Body, need: string) -> bool {
	return need not_in body.reaches && (body.needs == nil || need == BLOCKING)
}
