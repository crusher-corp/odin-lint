/*
Part of the rule `values`: an array declared with `---`, filled item by item up to a count, and then read whole.

	buf: [8]int = ---
	for n > 0 {buf[count] = n % 10; n /= 10; count += 1}
	for d in buf {sum += d} // the items from count on are whatever was in memory

Rust refuses that: an array there is set as a whole. Speaks up only if all of these hold:

- The array is only ever set through `buf[i] = ...`, its address goes nowhere, and no call is given a slice of it that
  it may fill.
- The items set are certainly or probably fewer than all: `i` counts under a condition or in a loop of unknown length,
  or is the index of a walk over a list of another length, or only some constant indexes are written.
- Nothing compares the count or the length with anything, other than to guard the writing itself.
- All of it is read: walked, printed, made a string of, or handed to a procedure of `slice` or `math`.
*/
package odin_lint

import "core:odin/ast"
import "core:strconv"
import "core:strings"

@(private = "file")
Part_Array :: struct {
	name:    string,
	size:    int,
	by:      map[i32]bool, // the variables it is written with as index
	fixed:   map[int]bool, // the constant indexes written
	reads:   [dynamic]^ast.Node, // where all of it is read
	unknown: bool, // used in a way that may set it, or that this does not follow
}

@(private = "file")
Part_Run :: struct {
	c:        ^Check,
	nodes:    [dynamic]^ast.Node, // the way down to the node being visited
	arrays:   map[i32]^Part_Array,
	short:    map[i32]bool, // counts and indexes that may end before the array does
	compared: map[i32]bool, // variables that something other than a guard looks at
	measured: map[string]bool, // the lists whose length is asked for, as written
}

part_set :: proc(c: ^Check, lit: ^ast.Proc_Lit) {
	run := Part_Run {
		c = c,
	}
	find := ast.Visitor{find_visit, &run}
	ast.walk(&find, lit.body)
	if len(run.arrays) == 0 {
		return
	}
	use := ast.Visitor{use_visit, &run}
	ast.walk(&use, lit.body)
	for _, array in run.arrays {
		if array.unknown || !is_part(&run, array) {
			continue
		}
		for read in array.reads {
			report(
				c,
				read.pos,
				"`%s` is declared with `---` and only some of its %d items are set, but this reads all of them: cut it to the items that were set, or declare it without `---`",
				array.name,
				array.size,
			)
		}
	}
}

@(private = "file")
is_part :: proc(run: ^Part_Run, array: ^Part_Array) -> bool {
	if len(array.by) == 0 {
		return 0 < len(array.fixed) && len(array.fixed) < array.size
	}
	if array.name in run.measured {
		return false
	}
	for index in array.by {
		if !run.short[index] || run.compared[index] {
			return false
		}
	}
	return true
}

@(private = "file")
find_visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return nil
	}
	run := (^Part_Run)(v.data)
	#partial switch n in node.derived {
	case ^ast.Proc_Lit:
		return nil
	case ^ast.Value_Decl:
		for name, i in n.names {
			ident := name.derived.(^ast.Ident) or_continue
			if i >= len(n.values) {
				break
			}
			_ = n.values[i].derived.(^ast.Undef) or_continue
			index := entity_at(run.c, ident.pos.offset)
			size := array_size(entity_type(run.c, index)) or_continue
			array := new(Part_Array)
			array^ = {
				name = ident.name,
				size = size,
			}
			run.arrays[index] = array
		}
	}
	return v
}

@(private = "file")
array_size :: proc(type: string) -> (size: int, ok: bool) {
	if !is_fixed_array(type) {
		return 0, false
	}
	end := strings.index_byte(type, ']')
	if end < 0 {
		return 0, false
	}
	return strconv.parse_int(type[1:end])
}

// --- what the procedure does with them ---

@(private = "file")
use_visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	run := (^Part_Run)(v.data)
	if node == nil {
		pop(&run.nodes)
		return nil
	}
	#partial switch n in node.derived {
	case ^ast.Ident:
		index := entity_at(run.c, n.pos.offset)
		if array, ok := run.arrays[index]; ok {
			note_array(run, array, node)
		}
		note_looked(run, index)
	case ^ast.Assign_Stmt:
		if n.op.kind == .Add_Eq && len(n.lhs) == 1 && may_be_skipped(run) {
			note_short(run, n.lhs[0])
		}
	case ^ast.Range_Stmt:
		note_walk(run, n)
	}
	append(&run.nodes, node)
	return v
}

// The node that stands `up` steps above the one being visited, without brackets. nil at the top.
@(private = "file")
above :: proc(run: ^Part_Run, up: int) -> ^ast.Node {
	left := up
	#reverse for node in run.nodes {
		if _, is_paren := node.derived.(^ast.Paren_Expr); is_paren {
			continue
		}
		left -= 1
		if left == 0 {
			return node
		}
	}
	return nil
}

// Sorts one mention of the array into written, read whole, harmless and unknown.
@(private = "file")
note_array :: proc(run: ^Part_Run, array: ^Part_Array, node: ^ast.Node) {
	parent := above(run, 1)
	if parent == nil {
		array.unknown = true
		return
	}
	#partial switch n in parent.derived {
	case ^ast.Value_Decl:
		if len(n.names) > 0 && n.pos.offset <= node.pos.offset && is_among(n.names, node) {
			return // its own declaration
		}
	case ^ast.Index_Expr:
		if n.expr.pos.offset == node.pos.offset {
			note_item(run, array, n)
			return
		}
	case ^ast.Range_Stmt:
		if n.expr.pos.offset == node.pos.offset && !walks_by_address(n) {
			append(&array.reads, node)
			return
		}
	case ^ast.Call_Expr:
		if reads_whole(run, array, n) {
			append(&array.reads, node)
			return
		}
	case ^ast.Slice_Expr:
		if note_cut(run, array, n, node) {
			return
		}
	}
	array.unknown = true
}

@(private = "file")
is_among :: proc(names: []^ast.Expr, node: ^ast.Node) -> bool {
	for name in names {
		if name.pos.offset == node.pos.offset {
			return true
		}
	}
	return false
}

@(private = "file")
walks_by_address :: proc(loop: ^ast.Range_Stmt) -> bool {
	for value in loop.vals {
		if value == nil {
			continue
		}
		if unary, ok := value.derived.(^ast.Unary_Expr); ok && unary.op.kind == .And {
			return true
		}
	}
	return false
}

// `len` and the procedures that print read nothing they could set. Of these only printing reads the items.
@(private = "file")
reads_whole :: proc(run: ^Part_Run, array: ^Part_Array, call: ^ast.Call_Expr) -> bool {
	callee, known := callee_of(run.c, call)
	if text_of(run.c, call.expr) == "len" {
		run.measured[array.name] = true
	}
	return known && callee.pkg == "fmt"
}

// An item is written if it stands left of `=`, or its address is taken. Otherwise it is read, which is no concern here.
@(private = "file")
note_item :: proc(run: ^Part_Run, array: ^Part_Array, item: ^ast.Index_Expr) {
	if !is_written(run, item) {
		return
	}
	#partial switch index in ast.unparen_expr(item.index).derived {
	case ^ast.Basic_Lit:
		if value, ok := strconv.parse_int(index.tok.text); ok {
			array.fixed[value] = true
			return
		}
	case ^ast.Ident:
		array.by[entity_at(run.c, index.pos.offset)] = true
		return
	}
	array.unknown = true
}

@(private = "file")
is_written :: proc(run: ^Part_Run, item: ^ast.Index_Expr) -> bool {
	#reverse for node in run.nodes {
		#partial switch n in node.derived {
		case ^ast.Index_Expr, ^ast.Selector_Expr, ^ast.Paren_Expr:
			continue
		case ^ast.Unary_Expr:
			return n.op.kind == .And
		case ^ast.Slice_Expr:
			return true
		case ^ast.Assign_Stmt:
			for target in n.lhs {
				if target.pos.offset <= item.pos.offset && item.end.offset <= target.end.offset {
					return true
				}
			}
		}
		return false
	}
	return false
}

// `buf[:]` handed to something that only reads is read whole. `buf[:count]` is how it should be.
@(private = "file")
note_cut :: proc(
	run: ^Part_Run,
	array: ^Part_Array,
	cut: ^ast.Slice_Expr,
	node: ^ast.Node,
) -> bool {
	if cut.expr.pos.offset != node.pos.offset {
		return true // stands in a bound
	}
	if cut.high != nil {
		_, is_count := ast.unparen_expr(cut.high).derived.(^ast.Ident)
		return is_count
	}
	user := above(run, 2)
	if user == nil {
		return false
	}
	#partial switch n in user.derived {
	case ^ast.Range_Stmt:
		if walks_by_address(n) {
			return false
		}
	case ^ast.Call_Expr:
		callee, known := callee_of(run.c, n)
		is_text := text_of(run.c, n.expr) == "string"
		if !is_text &&
		   !(known && (callee.pkg == "fmt" || callee.pkg == "slice" || callee.pkg == "math")) {
			return false
		}
		if known && strings.has_prefix(callee.name, "fill") || callee.name == "zero" {
			return false
		}
	case:
		return false
	}
	append(&array.reads, node)
	return true
}

// --- how far the index gets ---

@(private = "file")
note_short :: proc(run: ^Part_Run, count: ^ast.Expr) {
	if ident, ok := count.derived.(^ast.Ident); ok {
		run.short[entity_at(run.c, ident.pos.offset)] = true
	}
}

// Whether the visited node stands in a branch, in a loop of unknown length, or in one that is left or cut short.
@(private = "file")
may_be_skipped :: proc(run: ^Part_Run) -> bool {
	for node in run.nodes {
		#partial switch n in node.derived {
		case ^ast.If_Stmt, ^ast.Case_Clause:
			return true
		case ^ast.For_Stmt:
			return true
		case ^ast.Range_Stmt:
			if !has_known_length(run, n.expr) || has_branch(n.body) {
				return true
			}
		}
	}
	return false
}

@(private = "file")
has_known_length :: proc(run: ^Part_Run, walked: ^ast.Expr) -> bool {
	#partial switch n in ast.unparen_expr(walked).derived {
	case ^ast.Binary_Expr:
		return !varies(run.c, n.left) && !varies(run.c, n.right)
	}
	return element_type(type_of(run.c, walked)) == "" || is_fixed_array(type_of(run.c, walked))
}

@(private = "file")
has_branch :: proc(body: ^ast.Node) -> bool {
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		if _, ok := node.derived.(^ast.Branch_Stmt); ok {
			(^bool)(v.data)^ = true
		}
		return v
	}
	found := false
	v := ast.Visitor{visit, &found}
	ast.walk(&v, body)
	return found
}

// `for x, i in xs` over a list, and `for i in 0 ..< n`: the last index depends on `xs` or `n`, not on the array.
@(private = "file")
note_walk :: proc(run: ^Part_Run, loop: ^ast.Range_Stmt) {
	if has_known_length(run, loop.expr) {
		return
	}
	range, is_range := ast.unparen_expr(loop.expr).derived.(^ast.Binary_Expr)
	at := is_range ? 0 : 1
	if at >= len(loop.vals) || loop.vals[at] == nil {
		return
	}
	note_short(run, loop.vals[at])
	index, named := loop.vals[at].derived.(^ast.Ident)
	if !named {
		return
	}
	// a length that is looked at anywhere may well be known to fit
	length := is_range ? range.right : loop.expr
	if ident, ok := ast.unparen_expr(length).derived.(^ast.Ident); !ok || is_compared(run, ident) {
		run.compared[entity_at(run.c, index.pos.offset)] = true
	}
}

// Whether the procedure compares this variable, or its length, or gives it to `assert` or `min`, anywhere.
@(private = "file")
is_compared :: proc(run: ^Part_Run, of: ^ast.Ident) -> bool {
	Search :: struct {
		c:     ^Check,
		index: i32,
		depth: int, // how many comparisons the visited node stands in
		nodes: [dynamic]bool,
		found: bool,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		s := (^Search)(v.data)
		if node == nil {
			s.depth -= int(pop(&s.nodes))
			return nil
		}
		looks := false
		#partial switch n in node.derived {
		case ^ast.Binary_Expr:
			looks = compares(n)
		case ^ast.Call_Expr:
			name := text_of(s.c, n.expr)
			looks = name == "assert" || name == "min"
		case ^ast.Ident:
			s.found ||= s.depth > 0 && entity_at(s.c, n.pos.offset) == s.index
		}
		s.depth += int(looks)
		append(&s.nodes, looks)
		return v
	}
	s := Search {
		c     = run.c,
		index = entity_at(run.c, of.pos.offset),
	}
	v := ast.Visitor{visit, &s}
	ast.walk(&v, run.nodes[0])
	return s.found
}

@(private = "file")
compares :: proc(e: ^ast.Binary_Expr) -> bool {
	#partial switch e.op.kind {
	case .Cmp_Eq, .Not_Eq, .Lt, .Gt, .Lt_Eq, .Gt_Eq:
		return true
	}
	return false
}

// A comparison of the count says that the program thought of it, unless it only guards a write:
// `if count < len(buf) {buf[count] = x; count += 1}`, or one of several conditions of a loop.
@(private = "file")
note_looked :: proc(run: ^Part_Run, index: i32) {
	in_comparison, among_others := false, false
	#reverse for node in run.nodes {
		#partial switch n in node.derived {
		case ^ast.Binary_Expr:
			in_comparison ||= compares(n)
			among_others ||= n.op.kind == .Cmp_And
		case ^ast.Call_Expr:
			in_comparison ||= text_of(run.c, n.expr) == "assert"
		case ^ast.If_Stmt:
			if in_comparison && !adds_to(run.c, n.body, index) {
				run.compared[index] = true
			}
			return
		case ^ast.For_Stmt:
			if in_comparison && !among_others {
				run.compared[index] = true
			}
			return
		case ^ast.Block_Stmt:
			if in_comparison {
				run.compared[index] = true
			}
			return
		}
	}
}

@(private = "file")
adds_to :: proc(c: ^Check, body: ^ast.Node, index: i32) -> bool {
	Search :: struct {
		c:     ^Check,
		index: i32,
		found: bool,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		s := (^Search)(v.data)
		if n, ok := node.derived.(^ast.Assign_Stmt);
		   ok && n.op.kind == .Add_Eq && len(n.lhs) == 1 {
			if ident, named := n.lhs[0].derived.(^ast.Ident); named {
				s.found ||= entity_at(s.c, ident.pos.offset) == s.index
			}
		}
		return v
	}
	s := Search{c, index, false}
	v := ast.Visitor{visit, &s}
	ast.walk(&v, body)
	return s.found
}
