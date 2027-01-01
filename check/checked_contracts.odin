package odin_lint

import "core:fmt"
import "core:odin/ast"
import "core:os"
import "core:slice"
import "core:strings"

/*
The contracts in a copy made by `-checked`: `requires` is checked when a procedure starts, `ensures` when it returns,
and `invariant` each time a loop is about to take a turn and when it is done. `decreases` is compared with what it was
when the turn before started. The invariants of structs come along, as they are short for contracts.

Odin has no expressions for `forall` and `old`, so a condition becomes statements that work out a bool:

	// ensures: forall i in 0..<len(s): s[i] >= old(s[i])

keeps the elements of `s` at the start and has a `defer` with a loop. All of it goes on the line of the `{`, so that
line numbers stay. What is written for one condition lies between markers with its number. This does not know the types
in it, so when the compiler refuses it, `-uncheck` takes it out again and says so.
*/

CONTRACTS_LIST :: "contracts.txt" // in OUT: file, number of the chunk, line, condition

Contract_Writer :: struct {
	k:       ^Checked,
	all:     ^Prove,
	chunks:  int,
	moved:   [dynamic]Moved,
	list:    strings.Builder,
	skipped: int,
	offers:  int, // procedures for `-fuzz`
}

// The condition of a loop goes into its body, behind the invariants.
Moved :: struct {
	edit: int,
	cond: ^ast.Expr,
}

// One condition that is being written.
Saying :: struct {
	w:       ^Contract_Writer,
	id:      int,
	made:    int, // names
	windows: [3]int, // numbers looked at on each end of a long range, by how many quantifiers are in each other
	deep:    int, // how many are in each other here
	params:  []string,
	known:   map[string]string, // what results and `index` are called in the copy
	bound:   [dynamic]string, // by quantifiers
	kept:    map[^ast.Node]string, // what stands for a part of an `old`
	before:  strings.Builder, // for the start of the procedure
	problem: string,
}

@(private = "file")
Rendering :: struct {
	s:     ^Saying,
	text:  string,
	edits: [dynamic]Edit,
	raw:   bool, // arithmetic stays as it is
	past:  bool, // in an `old`
	deep:  bool, // in something of which a field or an element is taken
}

WINDOWS :: [3]int{2048, 64, 16}
LOOP_WINDOWS :: [3]int{64, 16, 8} // as it is done at each turn

write_contracts :: proc(k: ^Checked, all: ^Prove) -> Contract_Writer {
	w := Contract_Writer{k = k, all = all}
	if all == nil {
		return w
	}
	for info in all.order {
		if info.c == k.c {
			write_contract(&w, info)
		}
	}
	search := Loop_Search{&w, nil}
	v := ast.Visitor{visit_loops, &search}
	for decl in k.c.file.decls {
		ast.walk(&v, decl)
	}
	say_unread(&w)
	return w
}

// A promise that nobody checks must not go by in silence: one that belongs to nothing, or the invariant of a struct that
// cannot be read.
@(private = "file")
say_unread :: proc(w: ^Contract_Writer) {
	path := w.k.c.file.fullpath
	for at, text in w.all.comments {
		if at.file != w.k.c || w.all.used[at] {
			continue
		}
		word, colon, _ := strings.partition(text, ":")
		if colon != "" && (word == "requires" || word == "ensures" || word == "invariant" || word == "decreases") {
			fmt.eprintfln("%s(%d) not checked: `%s`: it is not directly above what it is about", path, at.line, text)
		}
	}
	for _, rules in w.all.rules {
		if rules.c != w.k.c {
			continue
		}
		for text, i in rules.texts {
			_, unread := make_clause(rules.c, rules.lines[i], text)
			problem := rules.problem != "" ? rules.problem : unread.? or_else ""
			if problem != "" {
				fmt.eprintfln("%s(%d) not checked: `invariant:%s`: %s", path, rules.lines[i], text, problem)
			}
		}
	}
}

// After all other edits: those in a condition move with it.
move_conditions :: proc(w: ^Contract_Writer) {
	edits := &w.k.edits
	gone := make([]bool, len(edits))
	defer delete(gone)
	for moved in w.moved {
		from, to := moved.cond.pos.offset, moved.cond.end.offset
		inner: [dynamic]Edit
		for e, i in edits {
			if e.at >= from && e.end <= to && (e.at < to || e.closes) {
				gone[i] = true
				append(&inner, Edit{e.at - from, e.end - from, e.text, e.closes})
			}
		}
		text := apply_edits(w.k.c.file.src[from:to], inner[:])
		edits[moved.edit].text = fmt.tprintf("if !(%s) {{break}}; ", text)
		append(edits, Edit{from, to, "", false})
	}
	left: [dynamic]Edit
	for e, i in edits {
		if i >= len(gone) || !gone[i] {
			append(&left, e)
		}
	}
	w.k.edits = left
}

add_to_list :: proc(out, lines: string) {
	if lines == "" {
		return
	}
	path := fmt.tprintf("%s/%s", out, CONTRACTS_LIST)
	file, err := os.open(path, {.Write, .Create, .Append})
	if err != nil {
		fail("cannot open", path, err)
	}
	defer os.close(file)
	if _, write_err := os.write_string(file, lines); write_err != nil {
		fail("cannot write", path, write_err)
	}
}

say :: proc(w: ^Contract_Writer, lit: ^ast.Proc_Lit, windows: [3]int) -> Saying {
	w.chunks += 1
	s := Saying{w = w, id = w.chunks, windows = windows}
	if lit != nil {
		s.params = names_in(w.k.c, lit.type.params)
	}
	return s
}

// Lists a chunk. False if nothing is to be written because there is a problem.
finish_saying :: proc(s: ^Saying, line: int, kind, text: string) -> bool {
	w := s.w
	if s.problem != "" {
		w.skipped += 1
		fmt.eprintfln("%s(%d) not checked: `%s: %s`: %s", w.k.c.file.fullpath, line, strings.to_lower(kind), text, s.problem)
		return false
	}
	fmt.sbprintfln(&w.list, "%s\t%d\t%d\t%s: %s", w.k.c.file.fullpath, s.id, line, strings.to_lower(kind), text)
	return true
}

add_chunk :: proc(s: ^Saying, at: int, text: string) {
	if text != "" {
		append(&s.w.k.edits, Edit{at, at, fmt.tprintf("/*rc%d{{*/%s/*}}rc%d*/", s.id, text, s.id), false})
	}
}

@(private = "file")
names_in :: proc(c: ^Check, list: ^ast.Field_List) -> []string {
	names: [dynamic]string
	if list != nil {
		for field in list.list {
			for name in field.names {
				append(&names, strings.trim_prefix(text_of(c, name), "$"))
			}
		}
	}
	return names[:]
}

body_of :: proc(c: ^Check, body: ^ast.Stmt) -> (start: int, ok: bool) {
	if body == nil {
		return
	}
	block, is_block := body.derived.(^ast.Block_Stmt)
	if !is_block || block.uses_do || c.file.src[body.pos.offset] != '{' {
		return
	}
	return body.pos.offset + 1, true
}

@(private = "file")
write_contract :: proc(w: ^Contract_Writer, info: ^PProc) {
	start, has_body := body_of(info.c, info.lit.body)
	if !has_body || len(info.requires) + len(info.ensures) == 0 {
		return
	}
	line := info.lit.pos.line
	for clause in info.requires {
		s := say(w, info.lit, WINDOWS)
		text := check_text(&s, clause, info, "Requires", line)
		if finish_saying(&s, clause.pos.line, "Requires", clause.text) {
			add_chunk(&s, start, fmt.tprintf("%s%s; ", strings.to_string(s.before), text))
		}
	}
	if len(info.ensures) == 0 {
		return
	}
	known := name_results(w, info.lit.type.results)
	late := changed_late(info)
	for clause in info.ensures {
		s := say(w, info.lit, WINDOWS)
		s.known = known
		text := check_text(&s, clause, info, "Ensures", line)
		if names_any(clause.spec, late) {
			s.problem = "a `defer` changes the result after it is taken"
		}
		if finish_saying(&s, clause.pos.line, "Ensures", clause.text) {
			add_chunk(&s, start, fmt.tprintf("%sdefer {{%s}}; ", strings.to_string(s.before), text))
		}
	}
}

// Gives the results names, as a `defer` cannot reach them otherwise.
@(private = "file")
name_results :: proc(w: ^Contract_Writer, results: ^ast.Field_List) -> (known: map[string]string) {
	if results == nil {
		return
	}
	names: [dynamic]string
	for field in results.list {
		if field.type == nil || w.k.c.file.src[field.type.pos.offset] == '!' {
			return
		}
		at := field.type.pos.offset
		if len(field.names) == 0 { // `-> int`
			append(&names, "odin_lint_result")
			append(&w.k.edits, Edit{at, at, "(odin_lint_result: ", false})
			append(&w.k.edits, Edit{field.type.end.offset, field.type.end.offset, ")", true})
		}
		for name in field.names {
			called := fmt.tprintf("odin_lint_result%d", len(names))
			text := text_of(w.k.c, name)
			if name.pos.offset == at { // `-> (int, bool)`
				append(&w.k.edits, Edit{at, at, fmt.tprintf("%s: ", called), false})
			} else if text == "_" {
				append(&w.k.edits, Edit{name.pos.offset, name.end.offset, called, false})
			} else {
				called = text
			}
			append(&names, called)
		}
	}
	for name, i in names {
		said := len(names) == 1 ? "result" : fmt.tprintf("result%d", i)
		if !slice.contains(names[:], said) {
			known[said] = name
		}
	}
	return
}

// The statement that checks a condition.
@(private = "file")
check_text :: proc(s: ^Saying, clause: Clause, info: ^PProc, kind: string, line: int) -> string {
	if clause.problem != "" {
		s.problem = clause.problem
		return ""
	}
	b := strings.builder_make()
	fmt.sbprintf(&b, "if %s.enter() {{ holds := true; ", HELPERS)
	assign_clause(s, &b, clause, info)
	said := clause.of == "" ? kind : fmt.tprintf("%s (invariant of %s)", kind, clause.of)
	at := clause.of == "" ? clause.pos.line : line
	fmt.sbprintf(&b, " %s.leave(holds, %q, %q, %d) }}", HELPERS, said, clause.text, at)
	return strings.to_string(b)
}

assign_clause :: proc(s: ^Saying, b: ^strings.Builder, clause: Clause, info: ^PProc) {
	// A pointer is asked for only what the procedure needs, which may be nothing if it is nil.
	guard := info != nil && clause.of != "" && is_plain_pointer(info, clause.about)
	if guard {
		fmt.sbprintf(b, "if %s != nil {{", clause.about)
	}
	assign(s, b, clause.spec, false)
	if guard {
		strings.write_string(b, "};")
	}
}

@(private = "file")
is_plain_pointer :: proc(info: ^PProc, name: string) -> bool {
	for param in info.params {
		if param.name == name {
			return param.type != nil && param.type.kind == .Pointer && !param.may_be_nil
		}
	}
	return false
}

// Writes statements that set `holds`. `left` is for what is on the left of `==>`, where too little seen is no proof.
@(private = "file")
assign :: proc(s: ^Saying, b: ^strings.Builder, spec: ^Spec, left: bool) {
	switch spec.kind {
	case .Expr:
		fmt.sbprintf(b, "holds = bool(%s); ", render_all(s, spec.text, spec.expr))
	case .And:
		assign(s, b, spec.a, left)
		strings.write_string(b, "if holds {")
		assign(s, b, spec.b, left)
		strings.write_string(b, "}; ")
	case .Or:
		assign(s, b, spec.a, left)
		strings.write_string(b, "if !holds {")
		assign(s, b, spec.b, left)
		strings.write_string(b, "}; ")
	case .Implies:
		assign(s, b, spec.a, true)
		strings.write_string(b, "if holds {")
		assign(s, b, spec.b, left)
		strings.write_string(b, "} else {holds = true}; ")
	case .Forall, .Exists:
		assign_quantifier(s, b, spec, left)
	}
}

@(private = "file")
assign_quantifier :: proc(s: ^Saying, b: ^strings.Builder, spec: ^Spec, left: bool) {
	all := spec.kind == .Forall
	looks := make([]string, len(spec.names))
	defer delete(looks)
	low, high := render_all(s, spec.ends[0], spec.low), render_all(s, spec.ends[1], spec.high)
	window := s.windows[min(s.deep + quantifiers_in(spec), len(s.windows)) - 1]
	fmt.sbprintf(b, "holds = %v; ", all)
	for name, i in spec.names {
		looks[i] = made_name(s)
		fmt.sbprintf(
			b, "%s := %s.look(min(%s, %s), %s, %s, %v, %d); for %s in %s.next(&%s) {{",
			looks[i], HELPERS, low, high, low, high, spec.closed, window, name, HELPERS, looks[i],
		)
		append(&s.bound, name)
	}
	s.deep += len(spec.names)
	assign(s, b, spec.a, left)
	s.deep -= len(spec.names)
	resize(&s.bound, len(s.bound) - len(spec.names))
	fmt.sbprintf(b, "if %sholds {{", all ? "!" : "")
	for l in looks { // a `defer` cannot have a `break` with a label
		fmt.sbprintf(b, "%s.stop(&%s); ", HELPERS, l)
	}
	strings.write_string(b, "}")
	#reverse for l in looks {
		strings.write_string(b, "}; ")
		if left || !all {
			fmt.sbprintf(b, "if %s.skipped {{%s.unsure()}}; ", l, HELPERS)
		}
	}
}

// How many numbers are chosen at once in the deepest place.
@(private = "file")
quantifiers_in :: proc(spec: ^Spec) -> int {
	if spec == nil {
		return 0
	}
	return len(spec.names) + max(quantifiers_in(spec.a), quantifiers_in(spec.b))
}

@(private = "file")
made_name :: proc(s: ^Saying) -> string {
	s.made += 1
	return fmt.tprintf("rc%d_%d", s.id, s.made)
}

@(private = "file")
render_all :: proc(s: ^Saying, text: string, expr: ^ast.Expr) -> string {
	r := Rendering{s = s, text = text}
	v := ast.Visitor{render_visit, &r}
	ast.walk(&v, expr)
	return apply_edits(text, r.edits[:])
}

@(private = "file")
render :: proc(s: ^Saying, text: string, node: ^ast.Node, raw, past: bool) -> string {
	r := Rendering{s = s, text = text, raw = raw, past = past}
	v := ast.Visitor{render_visit, &r}
	ast.walk(&v, node)
	from := node.pos.offset
	for &e in r.edits {
		e.at, e.end = e.at - from, e.end - from
	}
	return apply_edits(text[from:node.end.offset], r.edits[:])
}

@(private = "file")
replace :: proc(r: ^Rendering, node: ^ast.Node, text: string) {
	append(&r.edits, Edit{node.pos.offset, node.end.offset, text, false})
}

@(private = "file")
render_visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return nil
	}
	r := (^Rendering)(v.data)
	s := r.s
	if text, ok := s.kept[node]; ok {
		replace(r, node, text)
		return nil
	}
	if r.past && !has_bound(s, node) {
		if !is_constant(s, node) {
			s.kept[node] = keep_value(s, r.text, node)
			replace(r, node, s.kept[node])
		}
		return nil
	}
	#partial switch n in node.derived {
	case ^ast.Ident:
		if new, ok := s.known[n.name]; ok && !slice.contains(s.bound[:], n.name) {
			if new == "" {
				s.problem = fmt.tprintf("`%s` is not known here", n.name)
			}
			replace(r, node, new)
		}
		return nil
	case ^ast.Implicit_Selector_Expr:
		return nil
	case ^ast.Selector_Expr:
		walk_deep(v, n.expr)
		return nil
	case ^ast.Deref_Expr:
		walk_deep(v, n.expr)
		return nil
	case ^ast.Field_Value:
		ast.walk(v, n.value)
		return nil
	case ^ast.Comp_Lit:
		for elem in n.elems {
			ast.walk(v, elem)
		}
		return nil
	case ^ast.Call_Expr:
		ident, _ := n.expr.derived.(^ast.Ident)
		if ident != nil && ident.name == "fresh" {
			replace(r, node, "true") // nobody can tell
			return nil
		}
		if ident != nil && ident.name == "old" && len(n.args) == 1 {
			replace(r, node, fmt.tprintf("(%s)", render(s, r.text, n.args[0], r.raw, true)))
			return nil
		}
		for arg in n.args {
			ast.walk(v, arg)
		}
		return nil
	case ^ast.Index_Expr:
		if r.past && !has_bound(s, n.expr) {
			kept := keep_elements(s, r.text, n.expr)
			at := render(s, r.text, n.index, r.raw, true)
			replace(r, node, fmt.tprintf("%s.%s(%s, %s)", HELPERS, r.deep ? "nth_deep" : "nth", kept, at))
			return nil
		}
		walk_deep(v, n.expr)
		ast.walk(v, n.index)
		return nil
	case ^ast.Slice_Expr:
		if r.past {
			s.problem = "a part of something, chosen by a quantifier, in `old`"
			return nil
		}
	case ^ast.Binary_Expr:
		helper := contract_helper(n)
		if !r.raw && helper != "" {
			whole := render(s, r.text, node, true, r.past)
			append(&r.edits, Edit{n.left.pos.offset, n.left.pos.offset, fmt.tprintf("%s.%s(%s, ", HELPERS, helper, whole), false})
			append(&r.edits, Edit{n.op.pos.offset, n.op.pos.offset + len(n.op.text), ",", false})
			append(&r.edits, Edit{n.right.end.offset, n.right.end.offset, ")", true})
		}
	case ^ast.Unary_Expr:
		if _, is_lit := n.expr.derived.(^ast.Basic_Lit); !r.raw && n.op.kind == .Sub && !is_lit {
			whole := render(s, r.text, node, true, r.past)
			append(&r.edits, Edit{n.pos.offset, n.expr.pos.offset, fmt.tprintf("%s.less(%s, {{}}, ", HELPERS, whole), false})
			append(&r.edits, Edit{n.expr.end.offset, n.expr.end.offset, ")", true})
		}
	}
	return v
}

@(private = "file")
walk_deep :: proc(v: ^ast.Visitor, node: ^ast.Node) {
	r := (^Rendering)(v.data)
	before := r.deep
	r.deep = true
	ast.walk(v, node)
	r.deep = before
}

@(private = "file")
contract_helper :: proc(n: ^ast.Binary_Expr) -> string {
	_, left := n.left.derived.(^ast.Basic_Lit)
	_, right := n.right.derived.(^ast.Basic_Lit)
	if left && right {
		return ""
	}
	#partial switch n.op.kind {
	case .Add:
		return "plus"
	case .Sub:
		return "less"
	case .Mul:
		return "times"
	}
	return ""
}

// Keeps the value of an expression from the start of the procedure. It may be one that only makes sense sometimes, as in
// `n > 0 ==> old(s[0]) == 1`, so it is looked at only if it is there.
@(private = "file")
keep_value :: proc(s: ^Saying, text: string, node: ^ast.Node) -> string {
	name := made_name(s)
	value := render(s, text, node, false, false)
	type := is_question(node) ? "bool" : fmt.tprintf("type_of(%s)", value)
	fmt.sbprintf(
		&s.before, "%s: %s; %s_known: bool; if %s.enter() {{if %s{{%s = %s; %s_known = true}}; if !%s.exit() {{%s_known = false}}}}; ",
		name, type, name, HELPERS, conditions(s, text, node), name, value, name, HELPERS, name,
	)
	return fmt.tprintf("%s.was(%s, %s_known)", HELPERS, name, name)
}

@(private = "file")
keep_elements :: proc(s: ^Saying, text: string, node: ^ast.Node) -> string {
	if name, ok := s.kept[node]; ok {
		return name
	}
	name := made_name(s)
	value := render(s, text, node, false, false)
	fmt.sbprintf(
		&s.before, "%s: type_of(%s.keep(%s)); if %s.enter() {{if %s{{%s = %s.keep(%s)}}; if !%s.exit() {{%s.known = false}}}}; defer %s.drop(%s); ",
		name, HELPERS, value, HELPERS, conditions(s, text, node), name, HELPERS, value, HELPERS, name, HELPERS, name,
	)
	s.kept[node] = name
	return name
}

@(private = "file")
is_question :: proc(node: ^ast.Node) -> bool {
	#partial switch n in node.derived {
	case ^ast.Paren_Expr:
		return is_question(n.expr)
	case ^ast.Unary_Expr:
		return n.op.kind == .Not
	case ^ast.Binary_Expr:
		#partial switch n.op.kind {
		case .Cmp_Eq, .Not_Eq, .Lt, .Lt_Eq, .Gt, .Gt_Eq, .Cmp_And, .Cmp_Or, .In, .Not_In:
			return true
		}
	}
	return false
}

// What has to hold for an expression to be read safely, for an `if`.
@(private = "file")
conditions :: proc(s: ^Saying, text: string, node: ^ast.Node) -> string {
	parts: [dynamic]string
	need(s, text, node, &parts)
	return len(parts) == 0 ? "true " : fmt.tprintf("%s ", strings.join(parts[:], " && "))
}

@(private = "file")
need :: proc(s: ^Saying, text: string, node: ^ast.Node, parts: ^[dynamic]string) {
	if node == nil {
		return
	}
	said :: proc(s: ^Saying, text: string, node: ^ast.Node) -> string {
		return render(s, text, node, false, false)
	}
	#partial switch n in node.derived {
	case ^ast.Paren_Expr:
		need(s, text, n.expr, parts)
	case ^ast.Unary_Expr:
		need(s, text, n.expr, parts)
	case ^ast.Selector_Expr:
		need(s, text, n.expr, parts)
		if starts_at_param(s, n.expr) {
			append(parts, fmt.tprintf("%s.there(%s)", HELPERS, said(s, text, n.expr)))
		}
	case ^ast.Deref_Expr:
		need(s, text, n.expr, parts)
		append(parts, fmt.tprintf("%s.there(%s)", HELPERS, said(s, text, n.expr)))
	case ^ast.Index_Expr:
		need(s, text, n.expr, parts)
		need(s, text, n.index, parts)
		base := said(s, text, n.expr)
		append(parts, fmt.tprintf("%s.there(%s) && %s.inside(%s, len(%s))", HELPERS, base, HELPERS, said(s, text, n.index), base))
	case ^ast.Slice_Expr:
		need(s, text, n.expr, parts)
		need(s, text, n.low, parts)
		need(s, text, n.high, parts)
		append(parts, fmt.tprintf("%s.there(%s)", HELPERS, said(s, text, n.expr)))
		size := fmt.tprintf("len(%s)", said(s, text, n.expr))
		high := n.high == nil ? size : said(s, text, n.high)
		low := n.low == nil ? "0" : said(s, text, n.low)
		append(parts, fmt.tprintf("0 <= (%s) && (%s) <= (%s) && (%s) <= %s", low, low, high, high, size))
	case ^ast.Binary_Expr:
		need(s, text, n.left, parts)
		need(s, text, n.right, parts)
		if n.op.kind == .Quo || n.op.kind == .Mod || n.op.kind == .Mod_Mod {
			append(parts, fmt.tprintf("(%s) != 0", said(s, text, n.right)))
		}
	case ^ast.Call_Expr:
		for arg in n.args {
			need(s, text, arg, parts)
		}
		if callee, is_name := n.expr.derived.(^ast.Ident); is_name && (callee.name == "len" || callee.name == "cap") && len(n.args) == 1 {
			append(parts, fmt.tprintf("%s.there(%s)", HELPERS, said(s, text, n.args[0])))
		}
	}
}

@(private = "file")
starts_at_param :: proc(s: ^Saying, node: ^ast.Node) -> bool {
	#partial switch n in node.derived {
	case ^ast.Ident:
		return slice.contains(s.params, n.name)
	case ^ast.Paren_Expr:
		return starts_at_param(s, n.expr)
	case ^ast.Selector_Expr:
		return starts_at_param(s, n.expr)
	case ^ast.Index_Expr:
		return starts_at_param(s, n.expr)
	case ^ast.Deref_Expr:
		return starts_at_param(s, n.expr)
	}
	return false
}

@(private = "file")
is_constant :: proc(s: ^Saying, node: ^ast.Node) -> bool {
	#partial switch n in node.derived {
	case ^ast.Basic_Lit, ^ast.Implicit_Selector_Expr:
		return true
	case ^ast.Paren_Expr:
		return is_constant(s, n.expr)
	case ^ast.Unary_Expr:
		return is_constant(s, n.expr)
	case ^ast.Binary_Expr:
		return is_constant(s, n.left) && is_constant(s, n.right)
	case ^ast.Ident:
		if slice.contains(s.params, n.name) {
			return false
		}
		if n.name == "nil" || n.name == "true" || n.name == "false" {
			return true
		}
		for index in s.w.all.by_name[n.name] {
			if s.w.all.types.sem.entities[index].kind == .Constant {
				return true
			}
		}
	}
	return false
}

@(private = "file")
has_bound :: proc(s: ^Saying, node: ^ast.Node) -> bool {
	return names_one_of(node, s.bound[:])
}

@(private = "file")
names_one_of :: proc(node: ^ast.Node, names: []string) -> bool {
	Search :: struct {
		names: []string,
		found: bool,
	}
	search := Search{names, false}
	v := ast.Visitor {
		visit = proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
			if node == nil {
				return nil
			}
			search := (^Search)(v.data)
			#partial switch n in node.derived {
			case ^ast.Ident:
				search.found ||= slice.contains(search.names, n.name)
			case ^ast.Selector_Expr:
				ast.walk(v, n.expr)
				return nil
			case ^ast.Implicit_Selector_Expr:
				return nil
			}
			return v
		},
		data = &search,
	}
	if len(names) > 0 {
		ast.walk(&v, node)
	}
	return search.found
}

@(private = "file")
names_any :: proc(spec: ^Spec, names: []string) -> bool {
	for name in names {
		if spec_names(spec, name) {
			return true
		}
	}
	return false
}

// What a contract calls the results that a `defer` assigns to or takes the address of. Odin has taken the result by
// then, but the check of `ensures` comes after it.
@(private = "file")
changed_late :: proc(info: ^PProc) -> []string {
	Search :: struct {
		names:    []string,
		in_defer: bool,
		found:    [dynamic]string,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		s := (^Search)(v.data)
		changed :: proc(s: ^Search, expr: ^ast.Expr) {
			for name in s.names {
				if s.in_defer && names_one_of(expr, {name}) {
					append(&s.found, name)
				}
			}
		}
		#partial switch n in node.derived {
		case ^ast.Proc_Lit:
			return nil
		case ^ast.Defer_Stmt:
			was := s.in_defer
			s.in_defer = true
			ast.walk(v, n.stmt)
			s.in_defer = was
			return nil
		case ^ast.Assign_Stmt:
			for expr in n.lhs {
				changed(s, expr)
			}
		case ^ast.Unary_Expr:
			if n.op.kind == .And {
				changed(s, n.expr)
			}
		}
		return v
	}
	s := Search{names = names_in(info.c, info.lit.type.results)}
	if len(s.names) == 0 {
		return nil
	}
	v := ast.Visitor{visit, &s}
	ast.walk(&v, info.lit.body)
	for name, i in s.names {
		if slice.contains(s.found[:], name) {
			append(&s.found, len(s.names) == 1 ? "result" : fmt.aprintf("result%d", i))
		}
	}
	return s.found[:]
}

@(private = "file")
spec_names :: proc(spec: ^Spec, name: string) -> bool {
	if spec == nil || slice.contains(spec.names, name) {
		return false
	}
	for expr in ([]^ast.Expr{spec.expr, spec.low, spec.high}) {
		if expr != nil && names_one_of(expr, {name}) {
			return true
		}
	}
	return spec_names(spec.a, name) || spec_names(spec.b, name)
}

@(private = "file")
Loop_Search :: struct {
	w:   ^Contract_Writer,
	lit: ^ast.Proc_Lit, // the procedure around it
}

@(private = "file")
visit_loops :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return nil
	}
	search := (^Loop_Search)(v.data)
	if is_inactive(search.w.k.c, node) {
		return nil
	}
	#partial switch n in node.derived {
	case ^ast.Proc_Lit:
		if n.body != nil {
			inner := Loop_Search{search.w, n}
			inside := ast.Visitor{visit_loops, &inner}
			ast.walk(&inside, n.body)
		}
		return nil
	case ^ast.For_Stmt:
		write_invariants(search.w, search.lit, n, n.label, n.body, n, nil)
		write_countdowns(search.w, search.lit, n, n.body, nil)
	case ^ast.Range_Stmt:
		write_invariants(search.w, search.lit, n, n.label, n.body, nil, n)
		write_countdowns(search.w, search.lit, n, n.body, n)
	}
	return v
}

// The number has to be smaller than when the last turn started. This goes behind the condition of the loop, which may be
// what keeps the number from falling below 0.
@(private = "file")
write_countdowns :: proc(w: ^Contract_Writer, lit: ^ast.Proc_Lit, stmt: ^ast.Stmt, body: ^ast.Stmt, range: ^ast.Range_Stmt) {
	clauses := loop_clauses(w.all, w.k.c, stmt, body, "decreases")
	if len(clauses) == 0 || lit == nil {
		return
	}
	start, has_body := body_of(w.k.c, body)
	top, has_top := body_of(w.k.c, lit.body)
	before, has_before := statement_start(w.k.c.file.src, stmt.pos.offset)
	index_taken := has_variable(w.k.c, lit, stmt.pos.offset, "index")
	for clause in clauses {
		s := say(w, lit, LOOP_WINDOWS)
		ahead, counts, number: string
		switch {
		case !has_body || !has_top:
			s.problem = "the loop has no `{`"
		case !has_before:
			s.problem = "the loop is not on a line of its own"
		case clause.problem != "":
			s.problem = clause.problem
		case clause.spec.kind != .Expr:
			s.problem = "it is not a number"
		case:
			if !index_taken && spec_names(clause.spec, "index") {
				index := index_name(&s, range, has_before)
				s.known["index"] = index
				if range_index(range) == "" {
					ahead = fmt.tprintf("%s := -1; ", index)
					counts = fmt.tprintf("%s += 1; ", index)
				}
			}
			number = render_all(&s, clause.spec.text, clause.spec.expr)
		}
		if !finish_saying(&s, clause.pos.line, "Decreases", clause.text) {
			continue
		}
		left := made_name(&s)
		add_chunk(&s, top, strings.to_string(s.before))
		add_chunk(&s, before, fmt.tprintf("%s%s: %s.Left; ", ahead, left, HELPERS))
		add_chunk(&s, start, fmt.tprintf("%sif %s.enter() {{ holds := %s.counts_down(&%s, %s); %s.leave(holds, \"Decreases\", %q, %d) }}; ",
			counts, HELPERS, HELPERS, left, number, HELPERS, clause.text, clause.pos.line))
	}
}

@(private = "file")
write_invariants :: proc(w: ^Contract_Writer, lit: ^ast.Proc_Lit, stmt: ^ast.Stmt, label: ^ast.Expr, body: ^ast.Stmt, while: ^ast.For_Stmt, range: ^ast.Range_Stmt) {
	clauses := loop_clauses(w.all, w.k.c, stmt, body, "invariant")
	if len(clauses) == 0 || lit == nil {
		return
	}
	start, has_body := body_of(w.k.c, body)
	top, has_top := body_of(w.k.c, lit.body)
	before, has_before := statement_start(w.k.c.file.src, stmt.pos.offset)
	index_taken := has_variable(w.k.c, lit, stmt.pos.offset, "index")
	for clause in clauses {
		s := say(w, lit, LOOP_WINDOWS)
		if !has_body || !has_top {
			s.problem = "the loop has no `{`"
		}
		turns := clause.spec != nil && !index_taken && spec_names(clause.spec, "index")
		if turns {
			s.known["index"] = index_name(&s, range, has_before)
		}
		text := check_text(&s, clause, nil, "Invariant", 0)
		if !finish_saying(&s, clause.pos.line, "Invariant", clause.text) {
			continue
		}
		add_chunk(&s, top, strings.to_string(s.before))
		if turns && range_index(range) == "" {
			add_chunk(&s, before, fmt.tprintf("%s := -1; ", s.known["index"]))
			text = fmt.tprintf("%s += 1; %s", s.known["index"], text)
		}
		add_chunk(&s, start, fmt.tprintf("%s; ", text))
		if range != nil && has_before {
			write_last(w, lit, range, label, clause, turns, before, start, top)
		}
	}
	if while != nil && while.cond != nil && has_body && !has_literal(while.cond) {
		append(&w.moved, Moved{len(w.k.edits), while.cond})
		append(&w.k.edits, Edit{start, start, "", false})
	}
}

// What `index` is called. In a text it counts bytes, as the second variable of the loop does.
@(private = "file")
index_name :: proc(s: ^Saying, range: ^ast.Range_Stmt, has_before: bool) -> string {
	if name := range_index(range); name != "" {
		return name
	}
	if range != nil && len(range.vals) > 0 && range.vals[0] != nil {
		if entity_type(s.w.k.c, entity_at(s.w.k.c, range.vals[0].pos.offset)) == "rune" {
			s.problem = "`index` in a loop over a text needs `for letter, i in`"
		}
	}
	if !has_before {
		s.problem = "`index` needs a loop on a line of its own"
	}
	return made_name(s)
}

// The second variable of `for x, i in` counts what `index` does, unless the loop runs backwards.
@(private = "file")
range_index :: proc(range: ^ast.Range_Stmt) -> string {
	if range == nil || range.reverse || len(range.vals) < 2 {
		return ""
	}
	if _, is_range := range_ends(range); is_range {
		return ""
	}
	ident, is_ident := range.vals[1].derived.(^ast.Ident)
	return is_ident && ident.name != "_" ? ident.name : ""
}

@(private = "file")
range_ends :: proc(range: ^ast.Range_Stmt) -> (ends: ^ast.Binary_Expr, ok: bool) {
	expr := range.expr
	for {
		paren := expr.derived.(^ast.Paren_Expr) or_break
		expr = paren.expr
	}
	ends = expr.derived.(^ast.Binary_Expr) or_return
	return ends, ends.op.kind == .Range_Half || ends.op.kind == .Range_Full
}

// Checks the invariant of a `for in` after its last turn, when the number that is next is the end of the range.
@(private = "file")
write_last :: proc(w: ^Contract_Writer, lit: ^ast.Proc_Lit, range: ^ast.Range_Stmt, label: ^ast.Expr, clause: Clause, turns: bool, before, start, top: int) {
	if range.reverse || range.init != nil || can_break(range.body, label) || has_call(range.expr) {
		return
	}
	s := say(w, lit, LOOP_WINDOWS)
	first, last, ahead: string
	c := w.k.c
	ends, is_range := range_ends(range)
	if is_range {
		low := text_of(c, ends.left)
		if _, is_lit := ends.left.derived.(^ast.Basic_Lit); !is_lit {
			name := made_name(&s)
			ahead, low = fmt.tprintf("%s := %s; ", name, low), name
		}
		high := text_of(c, ends.right)
		if ends.op.kind == .Range_Full {
			high = fmt.tprintf("%s.plus((%s) + 1, %s, 1)", HELPERS, high, high)
		}
		last = fmt.tprintf("max(%s, %s)", low, high)
	} else {
		name := made_name(&s)
		ahead = fmt.tprintf("%s := %s.size(%s); ", name, HELPERS, text_of(c, range.expr))
		last = name
	}
	for val, i in range.vals {
		name := strings.trim_prefix(text_of(c, val), "&")
		if name == "_" || !spec_names(clause.spec, name) {
			continue
		}
		if i != (is_range ? 0 : 1) {
			return // there is no such element
		}
		first = fmt.tprintf("%s := %s; ", name, last)
	}
	if turns {
		counter := made_name(&s)
		if is_range {
			ahead = fmt.tprintf("%s%s := 0; ", ahead, counter)
			s.known["index"] = counter
		} else {
			s.known["index"] = last
		}
	}
	text := check_text(&s, clause, nil, "Invariant", 0)
	if !finish_saying(&s, clause.pos.line, "Invariant", clause.text) {
		return
	}
	add_chunk(&s, top, strings.to_string(s.before))
	add_chunk(&s, before, ahead)
	if turns && is_range {
		add_chunk(&s, start, fmt.tprintf("%s += 1; ", s.known["index"]))
	}
	add_chunk(&s, range.end.offset, fmt.tprintf("; {{%s%s}}", first, text))
}

// Where something can be put in front of a statement: before its label, if it is the first thing on its line or in a
// block.
@(private = "file")
statement_start :: proc(src: string, offset: int) -> (at: int, ok: bool) {
	skip :: proc(src: string, at: int) -> int {
		at := at
		for at > 0 && (src[at - 1] == ' ' || src[at - 1] == '\t') {
			at -= 1
		}
		return at
	}
	is_start :: proc(src: string, at: int) -> bool {
		return at == 0 || src[at - 1] == '\n' || src[at - 1] == '{' || src[at - 1] == ';'
	}
	back := skip(src, offset)
	if is_start(src, back) {
		return offset, true
	}
	if src[back - 1] != ':' {
		return
	}
	end := skip(src, back - 1)
	name := end
	for name > 0 && is_letter(src[name - 1]) {
		name -= 1
	}
	return name, name < end && src[name:end] != "case" && is_start(src, skip(src, name))
}

@(private = "file")
has_variable :: proc(c: ^Check, lit: ^ast.Proc_Lit, before: int, name: string) -> bool {
	for &e in c.sem.entities {
		if e.kind == .Variable && e.name == name && e.file == int(c.exported.file) && e.offset >= lit.pos.offset && e.offset < before {
			return true
		}
	}
	return false
}

@(private = "file")
has_literal :: proc(expr: ^ast.Expr) -> bool {
	found := false
	v := ast.Visitor {
		visit = proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
			if node != nil {
				if _, is_lit := node.derived.(^ast.Proc_Lit); is_lit {
					(^bool)(v.data)^ = true
				}
			}
			return v
		},
		data = &found,
	}
	ast.walk(&v, expr)
	return found
}

// True if the loop may end before its time. Any `break` with a label counts.
@(private = "file")
can_break :: proc(body: ^ast.Stmt, label: ^ast.Expr) -> bool {
	Search :: struct {
		found: bool,
		inner: int, // offset up to which a plain `break` is for something else
	}
	search: Search
	v := ast.Visitor {
		visit = proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
			if node == nil {
				return nil
			}
			search := (^Search)(v.data)
			#partial switch n in node.derived {
			case ^ast.Proc_Lit:
				return nil
			case ^ast.For_Stmt, ^ast.Range_Stmt, ^ast.Switch_Stmt, ^ast.Type_Switch_Stmt:
				search.inner = max(search.inner, node.end.offset)
			case ^ast.Branch_Stmt:
				search.found ||= n.tok.kind == .Break && (n.label != nil || node.pos.offset >= search.inner)
			case ^ast.Or_Branch_Expr:
				search.found ||= n.token.kind == .Or_Break && (n.label != nil || node.pos.offset >= search.inner)
			}
			return v
		},
		data = &search,
	}
	ast.walk(&v, body)
	return search.found
}

/*
`-uncheck:OUT` with the output of the compiler for the copy in OUT: takes out the chunks it found errors in, and says
which. If there are none it takes out all of them and fails.
*/
run_uncheck :: proc(errors, out: string) {
	listed: map[string]string // file and number to line and condition
	list, err := os.read_entire_file(strings.concatenate({out, "/", CONTRACTS_LIST}), context.allocator)
	if err != nil {
		fail("cannot read the list of contracts in", out, err)
	}
	for line in strings.split_lines(string(list)) {
		parts := strings.split_n(line, "\t", 4)
		defer delete(parts)
		if len(parts) == 4 {
			listed[fmt.tprintf("%s %s", parts[0], parts[1])] = fmt.tprintf("%s(%s) not checked: `%s`", parts[0], parts[2], parts[3])
		}
	}
	sources: map[string]string
	gone: map[string]map[string]bool
	prefix := fmt.tprintf("%s/", out)
	for line in strings.split_lines(errors) {
		open, close := strings.index(line, "("), strings.index(line, ")")
		if !strings.has_prefix(line, prefix) || open < 0 || close < open {
			continue
		}
		path := line[:open]
		row, column, ok := read_position(line[open + 1:close])
		if !ok {
			continue
		}
		if path not_in sources {
			sources[path] = read_copy(path)
			gone[path] = {}
		}
		id := chunk_at(sources[path], row, column)
		ids := &gone[path]
		if id == "" || ids[id] {
			continue
		}
		ids[id] = true
		_, _, why := strings.partition(line[close:], "rror: ")
		fmt.eprintfln("%s: %s", listed[fmt.tprintf("%s %s", path[len(out):], id)], why)
	}
	found := false
	for _, ids in gone {
		found ||= len(ids) > 0
	}
	if !found { // the errors are in something else, so take out all of it to show them
		for key in listed {
			path, _, id := strings.partition(key, " ")
			path = fmt.tprintf("%s%s", out, path)
			if path not_in sources {
				sources[path] = read_copy(path)
			}
			if path not_in gone {
				gone[path] = {}
			}
			ids := &gone[path]
			ids[id] = true
		}
		fmt.eprintln("no contract is checked, as the copy has errors without them too")
	}
	for path, ids in gone {
		text := sources[path]
		for id in ids {
			text = without_chunk(text, id)
		}
		if write_err := os.write_entire_file(path, transmute([]byte)text); write_err != nil {
			fail("cannot write", path, write_err)
		}
	}
	if !found {
		os.exit(EXIT_FOUND)
	}
}

@(private = "file")
read_copy :: proc(path: string) -> string {
	src, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fail("cannot read", path, err)
	}
	return string(src)
}

@(private = "file")
read_position :: proc(text: string) -> (row, column: int, ok: bool) {
	first, _, second := strings.partition(text, ":")
	return number_in(first), number_in(second), number_in(first) > 0 && number_in(second) > 0
}

@(private = "file")
number_in :: proc(text: string) -> (n: int) {
	for b in transmute([]u8)text {
		if b < '0' || b > '9' || n > 1 << 30 {
			return 0
		}
		n = n * 10 + int(b - '0')
	}
	return
}

@(private = "file")
chunk_at :: proc(src: string, row, column: int) -> string {
	at := 0
	for _ in 1 ..< row {
		found := strings.index_byte(src[at:], '\n')
		if found < 0 {
			return ""
		}
		at += found + 1
	}
	at = min(at + column - 1, len(src))
	opened := strings.last_index(src[:at], "/*rc")
	if opened < 0 {
		return ""
	}
	id, _, _ := strings.partition(src[opened + len("/*rc"):], "{")
	closed := strings.index(src[opened:], fmt.tprintf("/*}}rc%s*/", id))
	return closed >= 0 && opened + closed >= at ? id : ""
}

@(private = "file")
without_chunk :: proc(src, id: string) -> string {
	b := strings.builder_make()
	open, close := fmt.tprintf("/*rc%s{{*/", id), fmt.tprintf("/*}}rc%s*/", id)
	rest := src
	for {
		from := strings.index(rest, open)
		to := from < 0 ? -1 : strings.index(rest[from:], close)
		if to < 0 {
			break
		}
		strings.write_string(&b, rest[:from])
		rest = rest[from + to + len(close):]
	}
	strings.write_string(&b, rest)
	return strings.to_string(b)
}
