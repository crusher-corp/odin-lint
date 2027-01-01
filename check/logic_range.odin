/*
Part of the rule `logic`: comparisons that come out the same every time.

A comparison of a value with a constant leaves a range of the number line. Two ranges that do not meet are never both
true, and two that cover the line are always true together. `a < b` is the same question about `a - b` and 0.
*/
package odin_lint

import "core:math"
import "core:odin/ast"
import "core:odin/tokenizer"
import "core:strconv"
import "core:strings"

// A constant. Text and other things that have no order are only equal or not.
Fixed :: struct {
	number: f64,
	text:   string, // "" for a number
}

// Numbers up to here are exact in an f64. Larger ones count as unknown.
@(private = "file")
EXACT :: f64(1 << 53)

// What a comparison says: its subject lies between `low` and `high`, or with `outside` everywhere but there.
Atom :: struct {
	left, right: []tokenizer.Token, // the subject. `right` is empty when it is compared with a constant
	is_in:       bool, // `left in right`
	is_whole:    bool, // the subject has no value between two whole numbers
	is_bool:     bool,
	low, high:   f64,
	low_open:    bool, // `low` itself is not part of it
	high_open:   bool,
	text:        string, // it is this constant, and the numbers say nothing
	outside:     bool,
}

// --- constants ---

fixed_of :: proc(c: ^Check, expr: ^ast.Expr) -> (fixed: Fixed, ok: bool) {
	#partial switch e in ast.unparen_expr(expr).derived {
	case ^ast.Basic_Lit:
		return fixed_literal(e.tok)
	case ^ast.Ident:
		return fixed_name(c, e.pos.offset)
	case ^ast.Selector_Expr:
		return fixed_name(c, e.field.pos.offset)
	case ^ast.Implicit_Selector_Expr:
		return fixed_name(c, e.field.pos.offset)
	case ^ast.Unary_Expr:
		fixed = fixed_of(c, e.expr) or_return
		if e.op.kind == .Sub && fixed.text == "" {
			return {number = -fixed.number}, true
		}
	case ^ast.Binary_Expr:
		left := fixed_of(c, e.left) or_return
		right := fixed_of(c, e.right) or_return
		if left.text == "" && right.text == "" {
			return fixed_sum(e.op.kind, left.number, right.number)
		}
	}
	return {}, false
}

@(private = "file")
fixed_sum :: proc(op: tokenizer.Token_Kind, a, b: f64) -> (fixed: Fixed, ok: bool) {
	#partial switch op {
	case .Add:
		fixed.number = a + b
	case .Sub:
		fixed.number = a - b
	case .Mul:
		fixed.number = a * b
	case .Shl:
		if b < 0 || b > 53 {
			return
		}
		fixed.number = a * math.pow(2, b)
	case:
		return
	}
	return fixed, abs(fixed.number) <= EXACT
}

@(private = "file")
fixed_literal :: proc(token: tokenizer.Token) -> (fixed: Fixed, ok: bool) {
	#partial switch token.kind {
	case .Integer:
		number := strconv.parse_i128(token.text) or_return
		fixed.number = f64(number)
	case .Float:
		fixed.number = strconv.parse_f64(token.text) or_return
	case .Rune:
		if len(token.text) < 3 {
			return
		}
		letter, _, rest, err := strconv.unquote_char(token.text[1:len(token.text) - 1], '\'')
		fixed.number = f64(letter)
		return fixed, err == nil && rest == ""
	case .String:
		fixed.text = token.text
	case:
		return
	}
	return fixed, abs(fixed.number) <= EXACT
}

@(private = "file")
fixed_name :: proc(c: ^Check, offset: int) -> (fixed: Fixed, ok: bool) {
	e := entity(c, entity_at(c, offset)) or_return
	if e.kind != .Constant || e.value == "" {
		return
	}
	switch {
	case e.value == "true":
		return {number = 1}, true
	case e.value == "false":
		return {}, true
	case e.value[0] != '-' && (e.value[0] < '0' || e.value[0] > '9'):
		return {text = e.value}, true
	}
	number, _, divisor := strings.partition(e.value, "/")
	fixed.number = strconv.parse_f64(number) or_return
	if divisor != "" {
		below := strconv.parse_f64(divisor) or_return
		fixed.number /= below
	}
	return fixed, abs(fixed.number) <= EXACT
}

// A constant that stands in the code as a number, and not under a name that may have another value elsewhere.
@(private = "file")
is_literal :: proc(expr: ^ast.Expr) -> bool {
	#partial switch e in ast.unparen_expr(expr).derived {
	case ^ast.Basic_Lit:
		return true
	case ^ast.Unary_Expr:
		return is_literal(e.expr)
	}
	return false
}

// --- types ---

Integer :: struct {
	bits:   int,
	signed: bool,
}

// The integer type of an expression. False for any other type, and for one this does not know.
integer_type :: proc(c: ^Check, expr: ^ast.Expr) -> (type: Integer, ok: bool) {
	e := ast.unparen_expr(expr)
	#partial switch n in e.derived {
	case ^ast.Binary_Expr:
		#partial switch n.op.kind {
		case .Cmp_Eq, .Not_Eq, .Lt, .Gt, .Lt_Eq, .Gt_Eq, .Cmp_And, .Cmp_Or, .In, .Not_In:
			return
		case .Shl, .Shr:
			return integer_type(c, n.left)
		}
		if type, ok = integer_type(c, n.left); ok {
			return
		}
		return integer_type(c, n.right)
	case ^ast.Unary_Expr:
		if n.op.kind == .And || n.op.kind == .Not {
			return
		}
		return integer_type(c, n.expr)
	case ^ast.Call_Expr:
		if is_cast(c, n) {
			return integer_named(c, text_of(c, n.expr))
		}
		if callee, known := callee_of(c, n); known && callee.type == "" && (callee.called == "len" || callee.called == "cap") {
			return {64, true}, true
		}
	}
	return integer_named(c, type_of(c, e))
}

@(private = "file")
integer_named :: proc(c: ^Check, type: string) -> (Integer, bool) {
	switch underlying(c, type) {
	case "i8":
		return {8, true}, true
	case "i16":
		return {16, true}, true
	case "i32", "rune":
		return {32, true}, true
	case "i64", "int":
		return {64, true}, true
	case "i128":
		return {128, true}, true
	case "u8", "byte":
		return {8, false}, true
	case "u16":
		return {16, false}, true
	case "u32":
		return {32, false}, true
	case "u64", "uint", "uintptr":
		return {64, false}, true
	case "u128":
		return {128, false}, true
	}
	return {}, false
}

@(private = "file")
type_names: map[string]string

// What a type with a name of its own is made of: `distinct u32` gives "u32". Any other type gives itself, and so does a
// name that two packages have for different things.
underlying :: proc(c: ^Check, type: string) -> string {
	if len(type_names) == 0 {
		for e in c.sem.entities {
			if e.kind != .Type || e.type < 0 {
				continue
			}
			made_of := c.sem.types[e.type]
			if known, is_known := type_names[e.name]; is_known && known != made_of {
				made_of = e.name
			}
			type_names[e.name] = made_of
		}
	}
	name := type[strings.last_index_byte(type, '.') + 1:]
	return type_names[name] or_else type
}

// --- atoms ---

// Reads `x < 3`, `3 > x`, `x != .A`, `a < b`, `k in m`, `done` and `!done`.
atom_of :: proc(l: ^Logic, expr: ^ast.Expr) -> (atom: Atom, ok: bool) {
	e := ast.unparen_expr(expr)
	if unary, is_unary := e.derived.(^ast.Unary_Expr); is_unary && unary.op.kind == .Not {
		atom = atom_of(l, unary.expr) or_return
		return opposite(atom), true
	}
	n, is_binary := e.derived.(^ast.Binary_Expr)
	if !is_binary {
		truth := Atom {
			left     = words_of(l, e),
			is_bool  = true,
			is_whole = true,
			low      = 1,
			high     = 1,
		}
		return truth, true
	}
	#partial switch n.op.kind {
	case .In, .Not_In:
		held: f64 = n.op.kind == .In ? 1 : 0
		atom = {
			left     = words_of(l, n.left),
			right    = words_of(l, n.right),
			is_in    = true,
			is_bool  = true,
			is_whole = true,
			low      = held,
			high     = held,
		}
		return atom, true
	case .Cmp_Eq, .Not_Eq, .Lt, .Gt, .Lt_Eq, .Gt_Eq:
		return atom_compared(l, n)
	}
	return
}

@(private = "file")
atom_compared :: proc(l: ^Logic, n: ^ast.Binary_Expr) -> (atom: Atom, ok: bool) {
	left, left_fixed := fixed_of(l.c, n.left)
	right, right_fixed := fixed_of(l.c, n.right)
	if left_fixed && right_fixed {
		return
	}
	subject := left_fixed ? n.right : n.left
	type := type_of(l.c, subject)
	_, atom.is_whole = integer_type(l.c, subject)
	atom.is_bool = type == "bool"
	atom.is_whole ||= atom.is_bool
	atom.left = words_of(l, ast.unparen_expr(subject))
	point := left_fixed ? left : right
	if !left_fixed && !right_fixed {
		atom.right, atom.is_bool = words_of(l, ast.unparen_expr(n.right)), false
	}
	atom.text = point.text
	atom.low, atom.high = point.number, point.number
	op := left_fixed ? mirrored(n.op.kind) : n.op.kind
	#partial switch op {
	case .Not_Eq:
		atom.outside = true
	case .Lt:
		atom.low, atom.high_open = math.inf_f64(-1), true
	case .Lt_Eq:
		atom.low = math.inf_f64(-1)
	case .Gt:
		atom.high, atom.low_open = math.inf_f64(1), true
	case .Gt_Eq:
		atom.high = math.inf_f64(1)
	}
	if atom.text != "" && op != .Cmp_Eq && op != .Not_Eq {
		return
	}
	return settled(atom), true
}

@(private = "file")
mirrored :: proc(op: tokenizer.Token_Kind) -> tokenizer.Token_Kind {
	#partial switch op {
	case .Lt:
		return .Gt
	case .Gt:
		return .Lt
	case .Lt_Eq:
		return .Gt_Eq
	case .Gt_Eq:
		return .Lt_Eq
	}
	return op
}

// For a whole number `x > 3` is `x >= 4`.
@(private = "file")
settled :: proc(atom: Atom) -> Atom {
	a := atom
	if !a.is_whole {
		return a
	}
	a.low = a.low_open ? math.floor(a.low) + 1 : math.ceil(a.low)
	a.high = a.high_open ? math.ceil(a.high) - 1 : math.floor(a.high)
	a.low_open, a.high_open = false, false
	return a
}

@(private = "file")
is_point :: proc(a: Atom) -> bool {
	return a.text != "" || a.low == a.high
}

opposite :: proc(atom: Atom) -> Atom {
	a := atom
	switch {
	case a.is_bool && a.text == "" && !a.outside:
		a.low, a.high = 1 - a.low, 1 - a.low
	case a.outside || is_point(a):
		a.outside = !a.outside
	case math.is_inf(a.low, -1):
		a.low, a.low_open, a.high, a.high_open = a.high, !a.high_open, math.inf_f64(1), false
		a = settled_half(a)
	case:
		a.high, a.high_open, a.low, a.low_open = a.low, !a.low_open, math.inf_f64(-1), false
		a = settled_half(a)
	}
	return a
}

// `opposite` of `x >= 4` on whole numbers is `x < 4`, which is `x <= 3`.
@(private = "file")
settled_half :: proc(a: Atom) -> Atom {
	return a.is_whole ? settled(a) : a
}

// Whether the two ask about the same subject. `b` is turned round when it asks about `b - a`.
@(private = "file")
same_subject :: proc(a: Atom, b: ^Atom) -> bool {
	if a.is_in != b.is_in || a.is_bool != b.is_bool {
		return false
	}
	if same_words(a.left, b.left) && same_words(a.right, b.right) {
		return true
	}
	if a.is_in || len(a.right) == 0 || !same_words(a.left, b.right) || !same_words(a.right, b.left) {
		return false
	}
	b.low, b.high = -b.high, -b.low
	b.low_open, b.high_open = b.high_open, b.low_open
	return true
}

never_both :: proc(l: ^Logic, a, b: Atom) -> bool {
	b := b
	if !same_subject(a, &b) || (a.text == "") != (b.text == "") {
		return false
	}
	switch {
	case a.outside && b.outside:
		return false
	case a.outside:
		return is_inside(b, a)
	case b.outside:
		return is_inside(a, b)
	case a.text != "":
		return a.text != b.text
	}
	return ends_before(a, b) || ends_before(b, a)
}

// Whether the range `a` lies in the range `b`, whatever `outside` says.
@(private = "file")
is_inside :: proc(a, b: Atom) -> bool {
	if a.text != "" {
		return a.text == b.text
	}
	return(
		(a.low > b.low || a.low == b.low && (a.low_open || !b.low_open)) &&
		(a.high < b.high || a.high == b.high && (a.high_open || !b.high_open)) \
	)
}

@(private = "file")
ends_before :: proc(a, b: Atom) -> bool {
	return a.high < b.low || a.high == b.low && (a.high_open || b.low_open)
}

// Two lower limits or two upper limits for the same number.
is_same_way :: proc(a, b: Atom) -> bool {
	same, ok := same_limits(a, b)
	return ok && same
}

// A lower and an upper limit for the same number.
is_other_way :: proc(a, b: Atom) -> bool {
	same, ok := same_limits(a, b)
	return ok && !same
}

@(private = "file")
same_limits :: proc(a, b: Atom) -> (same, ok: bool) {
	b := b
	if !same_subject(a, &b) || len(a.right) > 0 || a.outside || b.outside || is_point(a) || is_point(b) {
		return
	}
	return math.is_inf(a.low, -1) == math.is_inf(b.low, -1), true
}

// Whether a float that is no number at all would slip through both `a` and `b`.
lets_nan_through :: proc(a, b: Atom) -> bool {
	return !a.is_whole && !is_point(a) && !is_point(b)
}

// --- rules on one comparison ---

// `b > 255` for a u8, `len(xs) < 0`.
outside_type :: proc(l: ^Logic, n: ^ast.Binary_Expr) {
	value := n.left if is_literal(n.right) else n.right
	if !is_literal(n.right) && !is_literal(n.left) || n in l.chained || is_generic(l.c, n.pos.offset) {
		return
	}
	type, is_integer := integer_type(l.c, value)
	atom, ok := atom_of(l, n)
	if !is_integer || !ok || atom.text != "" {
		return
	}
	lowest := type.signed ? -math.pow(2, f64(type.bits - 1)) : 0
	highest := math.pow(2, f64(type.signed ? type.bits - 1 : type.bits)) - 1
	if _, is_length := length_of(l.c, value); is_length {
		lowest = 0
	}
	all := Atom {
		left     = atom.left,
		is_whole = true,
		low      = lowest,
		high     = highest,
	}
	if never_both(l, all, atom) {
		report(l.c, n.pos, "`%s` is never true: `%s` is from %.0f to %.0f", text_of(l.c, n), text_of(l.c, value), lowest, highest)
	} else if never_both(l, all, opposite(atom)) {
		report(l.c, n.pos, "`%s` is always true: `%s` is from %.0f to %.0f", text_of(l.c, n), text_of(l.c, value), lowest, highest)
	}
}

// `x & 4 == 2` and `x | 4 == 2`
mask_misses :: proc(l: ^Logic, n: ^ast.Binary_Expr) {
	if n.op.kind != .Cmp_Eq && n.op.kind != .Not_Eq {
		return
	}
	masked, is_masked := ast.unparen_expr(n.left).derived.(^ast.Binary_Expr)
	wanted, is_fixed := fixed_of(l.c, n.right)
	if !is_masked || !is_fixed || wanted.text != "" || masked.op.kind != .And && masked.op.kind != .Or {
		return
	}
	mask, ok := fixed_of(l.c, masked.right)
	if !ok {
		mask, ok = fixed_of(l.c, masked.left)
	}
	if !ok || mask.text != "" || mask.number < 0 || wanted.number < 0 {
		return
	}
	bits, want := i64(mask.number), i64(wanted.number)
	left_over := masked.op.kind == .And ? want &~ bits : bits &~ want
	if left_over == 0 {
		return
	}
	report(
		l.c,
		n.pos,
		"`%s` is %s: `%s` %s the bits 0x%x",
		text_of(l.c, n),
		n.op.kind == .Cmp_Eq ? "never true" : "always true",
		text_of(l.c, masked),
		masked.op.kind == .And ? "never has" : "always has",
		left_over,
	)
}

// `x << 8` for a u8
wide_shift :: proc(l: ^Logic, op: tokenizer.Token, value, distance: ^ast.Expr) {
	#partial switch op.kind {
	case .Shl, .Shr, .Shl_Eq, .Shr_Eq:
	case:
		return
	}
	by, is_fixed := fixed_of(l.c, distance)
	type, is_integer := integer_type(l.c, value)
	if !is_fixed || by.text != "" || !is_integer || by.number < f64(type.bits) || is_generic(l.c, op.pos.offset) {
		return
	}
	report(
		l.c,
		value.pos,
		"`%s` has %d bits, so a shift by %.0f leaves nothing of it: widen it first",
		text_of(l.c, value),
		type.bits,
		by.number,
	)
}
