/*
logic: code that is legal and does something, but nearly never what was meant.

- The same thing twice: on both sides of an operator, in a chain of `&&` or `||`, as a condition further down an if chain
  or switch, in both branches, or assigned twice in a row (logic_same.odin).
- A comparison that comes out the same every time, by the type or by another one next to it, a mask that can never match,
  and a shift by the whole width (logic_range.odin).
- A loop that never ends, never runs, or never takes a second turn (logic_loops.odin).
- A line copied from the one above in which one name was not changed, and two arguments in each other's place
  (logic_copies.odin).
- A format string with more or fewer verbs than arguments, and sizes and sets of letters handed over wrongly
  (logic_calls.odin).

These look at how the code is written, not at what runs before it. Expressions are compared by their words, so spaces and
comments make no difference. An expression with a call in it may give something else the second time, so it is left alone.
*/
package odin_lint

import "core:odin/ast"
import "core:odin/tokenizer"
import "core:slice"
import "core:strings"

Logic :: struct {
	c:       ^Check,
	words:   []tokenizer.Token, // the whole file, without comments
	chained: map[^ast.Node]bool, // parts of a chain that was looked at from its start
}

rule_logic :: proc(c: ^Check) {
	l := Logic {
		c     = c,
		words = words_in(c.file),
	}
	v := ast.Visitor{logic_visit, &l}
	for decl in c.file.decls {
		ast.walk(&v, decl)
	}
	for p in c.procs {
		calls_itself(&l, p)
	}
}

@(private = "file")
logic_visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return nil
	}
	l := (^Logic)(v.data)
	#partial switch n in node.derived {
	case ^ast.Block_Stmt:
		if is_inactive(l.c, n) {
			return nil
		}
		logic_list(l, n.stmts)
	case ^ast.Case_Clause:
		logic_list(l, n.body)
	case ^ast.If_Stmt:
		same_branches(l, n)
		if_chain(l, n)
	case ^ast.Switch_Stmt:
		switch_chain(l, n)
	case ^ast.Or_Else_Expr:
		// The compiler takes `a or_else b if c else d` as `(a or_else b) if c else d`, the parser here does not.
		l.chained[n.y] = true
	case ^ast.Ternary_If_Expr:
		same_choice(l, n)
	case ^ast.Binary_Expr:
		logic_binary(l, n)
	case ^ast.Assign_Stmt:
		self_assigned(l, n)
		wide_shift(l, n.op, n.lhs[0], n.rhs[0])
	case ^ast.For_Stmt:
		logic_loop(l, n)
	case ^ast.Range_Stmt:
		logic_range_loop(l, n)
	case ^ast.Call_Expr:
		logic_call(l, n)
	case ^ast.Comp_Lit:
		copied_items(l, n.elems)
		component_twice(l, n.elems)
	}
	return v
}

@(private = "file")
logic_list :: proc(l: ^Logic, stmts: []^ast.Stmt) {
	for i in 1 ..< len(stmts) {
		same_condition_again(l, stmts[i - 1], stmts[i])
		assigned_twice(l, stmts[i - 1], stmts[i])
		lost_swap(l, stmts[i - 1], stmts[i])
	}
	copied_items(l, slice.reinterpret([]^ast.Expr, stmts))
}

@(private = "file")
logic_binary :: proc(l: ^Logic, n: ^ast.Binary_Expr) {
	#partial switch n.op.kind {
	case .Cmp_And, .Cmp_Or:
		logic_chain(l, n)
	case .Shl, .Shr:
		wide_shift(l, n.op, n.left, n.right)
	case .Cmp_Eq, .Not_Eq, .Lt, .Gt, .Lt_Eq, .Gt_Eq:
		same_sides(l, n)
		mask_misses(l, n)
		outside_type(l, n)
	case .Sub, .Quo, .Mod, .Mod_Mod, .And, .Or, .Xor, .And_Not:
		same_sides(l, n)
	}
}

// --- words ---

@(private = "file")
words_in :: proc(file: ^ast.File) -> []tokenizer.Token {
	t: tokenizer.Tokenizer
	tokenizer.init(&t, file.src, file.fullpath, nil)
	words := make([dynamic]tokenizer.Token, 0, len(file.src) / 4)
	for {
		word := tokenizer.scan(&t)
		if word.kind == .EOF {
			return words[:]
		}
		if word.kind != .Comment {
			append(&words, word)
		}
	}
}

words_of :: proc(l: ^Logic, node: ^ast.Node) -> []tokenizer.Token {
	by_offset :: proc(word: tokenizer.Token, offset: int) -> slice.Ordering {
		return slice.cmp(word.pos.offset, offset)
	}
	low, _ := slice.binary_search_by(l.words, node.pos.offset, by_offset)
	high, _ := slice.binary_search_by(l.words, node.end.offset, by_offset)
	return l.words[low:high]
}

same_words :: proc(a, b: []tokenizer.Token) -> bool {
	if len(a) != len(b) {
		return false
	}
	for word, i in a {
		if word.kind != b[i].kind || word.text != b[i].text {
			return false
		}
	}
	return true
}

is_same :: proc(l: ^Logic, a, b: ^ast.Expr) -> bool {
	return same_words(words_of(l, ast.unparen_expr(a)), words_of(l, ast.unparen_expr(b)))
}

// Whether `part` stands somewhere in `node`, as a name of its own and not as a field of something else.
mentions :: proc(l: ^Logic, node: ^ast.Node, part: []tokenizer.Token) -> bool {
	words := words_of(l, node)
	for at in 0 ..= len(words) - len(part) {
		if same_words(words[at:][:len(part)], part) && (at == 0 || words[at - 1].kind != .Period) {
			return true
		}
	}
	return false
}

// True when reading it twice gives the same and changes nothing: no calls but casts and the likes of `len`.
is_plain :: proc(c: ^Check, expr: ^ast.Node) -> bool {
	Search :: struct {
		c:     ^Check,
		other: bool,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		search := (^Search)(v.data)
		#partial switch n in node.derived {
		case ^ast.Call_Expr:
			search.other ||= !is_cast(search.c, n) && !is_plain_call(search.c, n)
		case ^ast.Or_Return_Expr, ^ast.Or_Branch_Expr, ^ast.Proc_Lit, ^ast.Undef, ^ast.Selector_Call_Expr:
			search.other = true
		}
		return search.other ? nil : v
	}
	search := Search{c, false}
	v := ast.Visitor{visit, &search}
	ast.walk(&v, expr)
	return !search.other
}

@(private = "file")
is_plain_call :: proc(c: ^Check, call: ^ast.Call_Expr) -> bool {
	callee, ok := callee_of(c, call)
	if !ok {
		return false
	}
	switch callee.called {
	case "len", "cap", "size_of", "align_of", "offset_of", "type_of", "typeid_of", "min", "max", "abs", "clamp", "raw_data", "real", "imag":
		return callee.pkg == "" || callee.pkg == "runtime"
	}
	return false
}

// Whether the code is part of a generic procedure, where a name has another type each time.
is_generic :: proc(c: ^Check, offset: int) -> bool {
	for p in c.procs {
		if p.lit.pos.offset <= offset && offset < p.lit.end.offset {
			if strings.index_byte(text_of(c, p.lit.type), '$') >= 0 {
				return true
			}
		}
	}
	return false
}

// A variable of a procedure, or a field of one, that nothing else can write: not through a pointer.
is_own_variable :: proc(c: ^Check, expr: ^ast.Expr) -> bool {
	place, ok := place_of(c, expr)
	variable := entity(c, place.entity) or_else nil
	if !ok || variable == nil || variable.pkg != "" || strings.index_byte(place.path, '^') >= 0 {
		return false
	}
	type := entity_type(c, place.entity)
	return place.path == "" || type != "" && !is_pointer(type) && strings.count(place.path, ".") == 1 && strings.index_byte(place.path, '[') < 0
}
