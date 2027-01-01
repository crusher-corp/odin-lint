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
	for word, i in above {
		switch {
		case word.text != old:
			if word.text != line[i].text {
				return // something else is different too
			}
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

@(private = "file")
is_step :: proc(line: []tokenizer.Token, at: int) -> bool {
	return line[at].kind == .Ident || line[at].kind == .Integer && at > 0 && line[at - 1].kind == .Open_Bracket
}

// The only line in which `place` differs from `key`, where it has the key of a line next to it.
@(private = "file")
line_out_of_step :: proc(lines: Lines, key, place: int) -> (found: int, ok: bool) {
	found = -1
	if place == key || !is_step(lines[0], place) || lines[0][key].kind != lines[0][place].kind {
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

// `area(height, width)` for `area :: proc(width, height: int)`
swapped_arguments :: proc(l: ^Logic, call: ^ast.Call_Expr) {
	callee, ok := callee_of(l.c, call)
	if !ok || len(call.args) < 2 {
		return
	}
	for arg, j in call.args {
		b := name_of_value(arg)
		for other, i in call.args[:j] {
			a := name_of_value(other)
			if a == "" || b == "" || a == b {
				continue
			}
			if parameter_name(l.c, callee, i) == b && parameter_name(l.c, callee, j) == a {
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
parameter_name :: proc(c: ^Check, callee: Callee, param: int) -> string {
	if home, ok := home_of(c, callee.entity); ok {
		return param_name(home.lit.type, param)
	}
	e := entity(c, callee.entity) or_else nil
	if e == nil || e.pkg == "" || e.file < 0 || e.file >= len(c.sem.files) {
		return ""
	}
	return param_of(os.dir(c.sem.files[e.file]), callee.name, param)
}
