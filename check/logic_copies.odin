/*
Part of the rule `logic`: a line that was copied and not changed all the way, and arguments in the wrong order.
*/
package odin_lint

import "core:odin/ast"
import "core:odin/tokenizer"
import "core:os"

// Longer lists of lines that look alike are tables.
@(private = "file")
TABLE :: 64

@(private = "file")
Lines :: [][]tokenizer.Token

// Statements, the items of a literal, or the parts of a condition.
copied_items :: proc(l: ^Logic, items: []^ast.Expr) {
	if len(items) < 2 {
		return
	}
	lines: [dynamic][]tokenizer.Token
	for item, i in items {
		words := words_of(l, item)
		if len(lines) > 0 && !is_alike(lines[len(lines) - 1], words) {
			copied_lines(l, lines[:])
			clear(&lines)
		}
		append(&lines, words)
		if i == len(items) - 1 {
			copied_lines(l, lines[:])
		}
	}
}

// Whether two lines differ in names and numbers only.
@(private = "file")
is_alike :: proc(a, b: []tokenizer.Token) -> bool {
	if len(a) != len(b) {
		return false
	}
	for word, i in a {
		if word.kind != b[i].kind {
			return false
		}
	}
	return true
}

@(private = "file")
copied_lines :: proc(l: ^Logic, lines: Lines) {
	if len(lines) < 2 || len(lines) > TABLE {
		return
	}
	for i in 1 ..< len(lines) {
		forgotten_name(l, lines[i - 1], lines[i])
	}
	if len(lines) > 2 {
		out_of_step(l, lines)
	}
}

// `lo.x = min(a.x, b.x)` and then `lo.y = min(a.y, b.x)`: every `x` became a `y` but one.
@(private = "file")
forgotten_name :: proc(l: ^Logic, above, line: []tokenizer.Token) {
	first := -1
	for word, i in line {
		if word.text != above[i].text {
			first = i
			break
		}
	}
	if first < 0 || line[first].kind != .Ident {
		return
	}
	old, new := above[first].text, line[first].text
	changed, kept := 0, 0
	left: tokenizer.Token
	use := use_of(line, first)
	for word, i in above {
		switch {
		case word.text != old:
			if word.text != line[i].text {
				return // something else is different too
			}
		case use_of(line, i) != use:
			return // the `x` in `x.y` is another one than that in `v.x`
		case line[i].text == new:
			changed += 1
		case line[i].text == old:
			kept += 1
			left = line[i]
		case:
			return
		}
	}
	if changed >= 2 && kept == 1 {
		report(
			l.c,
			left.pos,
			"this line is the one on line %d with `%s` for `%s`, but this `%s` is still there",
			above[0].pos.line,
			new,
			old,
			old,
		)
	}
}

// What a name is there for: a field of something, something with fields, both or neither.
@(private = "file")
use_of :: proc(line: []tokenizer.Token, at: int) -> (use: [2]bool) {
	use[0] = at > 0 && line[at - 1].kind == .Period
	if at + 1 < len(line) {
		next := line[at + 1].kind
		use[1] = next == .Period || next == .Open_Bracket || next == .Open_Paren || next == .Pointer
	}
	return
}

// `x = v.x`, `y = v.y`, `z = v.y`: two places go through the lines in step, and one line is out of it.
@(private = "file")
out_of_step :: proc(l: ^Logic, lines: Lines) {
	for _, key in lines[0] {
		if !is_key(lines, key) {
			continue
		}
		for _, place in lines[0] {
			line, ok := line_out_of_step(lines, key, place)
			if !ok {
				continue
			}
			report(
				l.c,
				lines[line][place].pos,
				"`%s` here breaks the pattern of the lines around it, which have the same name in both places: `%s`?",
				lines[line][place].text,
				lines[line][key].text,
			)
			return
		}
	}
}

// A place with another name, or another index, in each line.
@(private = "file")
is_key :: proc(lines: Lines, at: int) -> bool {
	for line, i in lines {
		if !is_step(line, at) {
			return false
		}
		for other in lines[:i] {
			if other[at].text == line[at].text {
				return false
			}
		}
	}
	return true
}

// A coordinate or an index. Fields with longer names are given the same value on purpose all the time.
@(private = "file")
is_step :: proc(line: []tokenizer.Token, at: int) -> bool {
	#partial switch line[at].kind {
	case .Ident:
		return len(line[at].text) == 1
	case .Integer:
		return at > 0 && line[at - 1].kind == .Open_Bracket
	}
	return false
}

// The only line in which `place` differs from `key`, where it has the key of a line next to it.
@(private = "file")
line_out_of_step :: proc(lines: Lines, key, place: int) -> (found: int, ok: bool) {
	found = -1
	if place == key || !is_step(lines[0], place) || !use_of(lines[0], place)[0] && lines[0][place].kind == .Ident || lines[0][key].kind != lines[0][place].kind {
		return
	}
	for line, i in lines {
		if line[place].text == line[key].text {
			continue
		}
		if found >= 0 {
			return
		}
		found = i
	}
	if found < 0 {
		return
	}
	text := lines[found][place].text
	return found, found > 0 && lines[found - 1][key].text == text || found + 1 < len(lines) && lines[found + 1][key].text == text
}

// `{v.x, v.y, v.y}`
component_twice :: proc(l: ^Logic, items: []^ast.Expr) {
	if len(items) < 3 {
		return
	}
	ORDERS :: [3]string{"xyzw", "rgba", "uvw"}
	first := words_of(l, items[0])
	for order in ORDERS {
		for item, i in items {
			words := words_of(l, item)
			if i >= len(order) || len(words) != len(first) || len(words) < 3 || !same_words(words[:len(words) - 1], first[:len(first) - 1]) {
				break
			}
			field := words[len(words) - 1]
			if field.kind != .Ident || words[len(words) - 2].kind != .Period || len(field.text) != 1 {
				break
			}
			if field.text[0] == order[i] {
				continue
			}
			if i >= 2 && field.text[0] == order[i - 1] {
				report(l.c, field.pos, "`%s` stands here twice: `%s`?", text_of(l.c, item), order[i:i + 1])
			}
			break
		}
	}
}

// --- arguments ---

// `area(height, width)` for `area :: proc(width, height: int)`. Not when the procedure calls it the right way round as
// well: then it wants both. Short names are `a` and `b`, or the `x` and `y` of an angle from the other axis.
swapped_arguments :: proc(l: ^Logic, call: ^ast.Call_Expr) {
	callee, ok := callee_of(l.c, call)
	if !ok || len(call.args) < 2 {
		return
	}
	for arg, j in call.args {
		b := name_of_value(arg)
		for other, i in call.args[:j] {
			a := name_of_value(other)
			if max(len(a), len(b)) < 3 || a == "" || b == "" || a == b {
				continue
			}
			if parameter_name(l.c, callee, i) == b && parameter_name(l.c, callee, j) == a && !is_called_right(l.c, call, i, j) {
				report(
					l.c,
					other.pos,
					"`%s` and `%s` are in each other's place: `%s` takes `%s` first",
					text_of(l.c, other),
					text_of(l.c, arg),
					callee.name,
					b,
				)
			}
		}
	}
}

// Whether another call in the same procedure has the two in the order of the parameters.
@(private = "file")
is_called_right :: proc(c: ^Check, call: ^ast.Call_Expr, i, j: int) -> bool {
	Search :: struct {
		call:  ^ast.Call_Expr,
		name:  string,
		i, j:  int,
		found: bool,
		c:     ^Check,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		search := (^Search)(v.data)
		if other, ok := node.derived.(^ast.Call_Expr); ok && len(other.args) > search.j && text_of(search.c, other.expr) == search.name {
			a, b := name_of_value(search.call.args[search.i]), name_of_value(search.call.args[search.j])
			search.found ||= name_of_value(other.args[search.i]) == b && name_of_value(other.args[search.j]) == a
		}
		return v
	}
	search := Search{call, text_of(c, call.expr), i, j, false, c}
	v := ast.Visitor{visit, &search}
	for p in c.procs {
		if p.lit.pos.offset <= call.pos.offset && call.pos.offset < p.lit.end.offset {
			ast.walk(&v, p.lit)
		}
	}
	return search.found
}

@(private = "file")
name_of_value :: proc(arg: ^ast.Expr) -> string {
	#partial switch e in ast.unparen_expr(arg).derived {
	case ^ast.Ident:
		return e.name
	case ^ast.Selector_Expr:
		return e.field.name
	case ^ast.Unary_Expr:
		return e.op.kind == .And ? name_of_value(e.expr) : ""
	}
	return ""
}

@(private = "file")
parameter_names_known: map[i32][]string // per entity: a popular procedure is called a thousand times

@(private = "file")
declaring_sources: map[int]string // per file

// The name of parameter number `param`, "" when this cannot see it. Read from the words of the declaration: parsing the
// whole package it stands in would take longer than all the rest of the rule.
@(private = "file")
parameter_name :: proc(c: ^Check, callee: Callee, param: int) -> string {
	names, known := parameter_names_known[callee.entity]
	if !known {
		names = declared_parameters(c, callee.entity)
		parameter_names_known[callee.entity] = names
	}
	return param < len(names) ? names[param] : ""
}

@(private = "file")
declared_parameters :: proc(c: ^Check, index: i32) -> []string {
	e := entity(c, index) or_else nil
	if e == nil || e.file < 0 || e.file >= len(c.sem.files) || e.offset < 0 {
		return nil
	}
	src, is_read := declaring_sources[e.file]
	if !is_read {
		data, err := os.read_entire_file(c.sem.files[e.file], context.allocator)
		src = err == nil ? string(data) : ""
		declaring_sources[e.file] = src
	}
	if e.offset >= len(src) {
		return nil
	}
	t: tokenizer.Tokenizer
	tokenizer.init(&t, src[e.offset:], "", nil)
	if name := tokenizer.scan(&t); name.text != e.name {
		return nil // the file changed since
	}
	for {
		#partial switch word := tokenizer.scan(&t); word.kind {
		case .Colon, .Proc, .String, .Hash, .Ident, .Comment:
		case .Open_Paren:
			return names_in_list(&t)
		case:
			return nil // a group, or a value
		}
	}
}

// The names in `a, b: int, c := 1)`.
@(private = "file")
names_in_list :: proc(t: ^tokenizer.Tokenizer) -> []string {
	names: [dynamic]string
	in_type, depth := false, 0
	for {
		#partial switch word := tokenizer.scan(t); word.kind {
		case .EOF:
			return nil
		case .Open_Paren, .Open_Bracket, .Open_Brace:
			depth += 1
		case .Close_Paren, .Close_Bracket, .Close_Brace:
			if depth == 0 {
				return names[:]
			}
			depth -= 1
		case .Colon:
			in_type = true
		case .Comma:
			in_type &&= depth > 0
		case .Hash:
			tokenizer.scan(t) // `#any_int`
		case .Ident:
			if !in_type {
				append(&names, word.text)
			}
		}
	}
}
