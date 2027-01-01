/*
Part of the rule `values`: a number or a table entry that can be wrong in one way everybody knows, in a procedure that
never looks at it.

- `packet[4:4 + n]` where `n` was read out of a packet or a text: whoever wrote that picks the number.
- `cost[Kind(raw)]` where `raw` may be no value of the enum `Kind`.
- `sum / n` where `n` counts what a loop found, and it may have found nothing.
- `handlers[name]()` on a map, which gives nil for a key that it does not have.
- `int(w * h)` where the product is worked out in the small type of `w` and `h`.

"Looks at it" is any comparison, `in`, `switch`, or call that is given the value, anywhere in the procedure. Which way
it went is not checked, so that code that does take care is left alone. Test files are left alone as well: there the
fault stops the test, as it should.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

@(private = "file")
Set_To :: struct {
	value:  ^ast.Expr, // nil if declared without one
	result: int, // which result of the call `value`
	adds:   bool, // `+=`
	at:     int,
	unsure: bool, // some way through the procedure does not come here
}

@(private = "file")
Unlooked_Run :: struct {
	c:      ^Check,
	nodes:  [dynamic]^ast.Node, // the way down to the node being visited
	sets:   map[i32][dynamic]Set_To,
	looked: map[i32]bool, // variables
	texts:  map[string]bool, // fields and elements, as written
	tables: map[i32]bool, // variables that stand behind `in`, or whose address was taken
	filled: map[string]bool, // elements that are written, as written
}

unlooked :: proc(c: ^Check, lit: ^ast.Proc_Lit) {
	if strings.has_suffix(c.file.fullpath, "_test.odin") {
		return
	}
	run := Unlooked_Run {
		c = c,
	}
	gather := ast.Visitor{gather_visit, &run}
	ast.walk(&gather, lit.body)
	judge := ast.Visitor{judge_visit, &run}
	ast.walk(&judge, lit.body)
}

// --- what the procedure does with its variables ---

@(private = "file")
gather_visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	run := (^Unlooked_Run)(v.data)
	if node == nil {
		pop(&run.nodes)
		return nil
	}
	#partial switch n in node.derived {
	case ^ast.Proc_Lit:
		return nil
	case ^ast.Binary_Expr:
		#partial switch n.op.kind {
		case .Cmp_Eq, .Not_Eq, .Lt, .Gt, .Lt_Eq, .Gt_Eq, .In, .Not_In:
			look(run, n)
		}
		if n.op.kind == .In || n.op.kind == .Not_In {
			note_table(run, n.right)
		}
	case ^ast.Switch_Stmt:
		look(run, n.cond)
	case ^ast.Call_Expr:
		look_in_call(run, n)
	case ^ast.Range_Stmt:
		if _, is_range := ast.unparen_expr(n.expr).derived.(^ast.Binary_Expr); is_range {
			for value in n.vals {
				look(run, value)
			}
		}
	case ^ast.Value_Decl:
		gather_sets(run, n.names, n.values, false)
	case ^ast.Assign_Stmt:
		gather_sets(run, n.lhs, n.rhs, n.op.kind == .Add_Eq)
	case ^ast.Unary_Expr:
		if n.op.kind == .And {
			look(run, n.expr) // whoever gets the address may set it
			note_table(run, n.expr)
		}
	}
	append(&run.nodes, node)
	return v
}

@(private = "file")
note_table :: proc(run: ^Unlooked_Run, expr: ^ast.Expr) {
	if ident, ok := ast.unparen_expr(expr).derived.(^ast.Ident); ok {
		run.tables[entity_at(run.c, ident.pos.offset)] = true
	}
	run.texts[text_of(run.c, expr)] = true
}

// A call may look at what it is given. A conversion does not, and neither does printing.
@(private = "file")
look_in_call :: proc(run: ^Unlooked_Run, call: ^ast.Call_Expr) {
	callee, known := callee_of(run.c, call)
	if (!known && named_type(run.c, call.expr) != "") ||
	   callee.pkg == "fmt" ||
	   callee.pkg == "log" {
		return
	}
	if known && !strings.has_prefix(callee.type, "proc") {
		return
	}
	for arg in call.args {
		look(run, arg)
	}
}

@(private = "file")
look :: proc(run: ^Unlooked_Run, node: ^ast.Node) {
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		run := (^Unlooked_Run)(v.data)
		#partial switch n in node.derived {
		case ^ast.Proc_Lit:
			return nil
		case ^ast.Ident:
			run.looked[entity_at(run.c, n.pos.offset)] = true
		case ^ast.Selector_Expr, ^ast.Index_Expr:
			run.texts[text_of(run.c, node)] = true
		}
		return v
	}
	if node != nil {
		v := ast.Visitor{visit, run}
		ast.walk(&v, node)
	}
}

@(private = "file")
gather_sets :: proc(run: ^Unlooked_Run, names, values: []^ast.Expr, adds: bool) {
	unsure := is_unsure(run)
	for name, i in names {
		run.filled[text_of(run.c, name)] = true
		ident := name.derived.(^ast.Ident) or_continue
		index := entity_at(run.c, ident.pos.offset)
		set := Set_To {
			adds   = adds,
			at     = name.pos.offset,
			unsure = unsure,
		}
		if i < len(values) {
			set.value = values[i]
		} else if len(values) > 0 {
			set.value = values[0]
			set.result = i
		}
		sets := run.sets[index]
		append(&sets, set)
		run.sets[index] = sets
	}
}

// Whether the visited node stands in a branch, or in a loop that may have no turn.
@(private = "file")
is_unsure :: proc(run: ^Unlooked_Run) -> bool {
	for node in run.nodes {
		#partial switch n in node.derived {
		case ^ast.If_Stmt, ^ast.Case_Clause, ^ast.For_Stmt:
			return true
		case ^ast.Range_Stmt:
			if varies(run.c, n.expr) {
				return true
			}
		}
	}
	return false
}

// --- what is wrong ---

@(private = "file")
judge_visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return nil
	}
	run := (^Unlooked_Run)(v.data)
	#partial switch n in node.derived {
	case ^ast.Proc_Lit:
		return nil
	case ^ast.Binary_Expr:
		#partial switch n.op.kind {
		case .Quo, .Mod, .Mod_Mod:
			judge_divisor(run, n.right)
		}
	case ^ast.Assign_Stmt:
		#partial switch n.op.kind {
		case .Quo_Eq, .Mod_Eq, .Mod_Mod_Eq:
			judge_divisor(run, n.rhs[0])
		}
	case ^ast.Index_Expr:
		type := strings.trim_prefix(type_of(run.c, n.expr), "^")
		if !strings.has_prefix(type, "map[") {
			judge_outside(run, n.index)
			judge_enum(run, n, type)
		}
	case ^ast.Slice_Expr:
		judge_outside(run, n.low)
		judge_outside(run, n.high)
	case ^ast.Call_Expr:
		judge_entry(run, n)
		if len(n.args) == 1 {
			judge_product(run, n.args[0], named_type(run.c, n.expr))
		}
	case ^ast.Type_Cast:
		if n.tok.kind == .Cast {
			judge_product(run, n.expr, named_type(run.c, n.type))
		}
	}
	return v
}

@(private = "file")
is_looked_at :: proc(run: ^Unlooked_Run, expr: ^ast.Expr) -> bool {
	if ident, ok := expr.derived.(^ast.Ident); ok {
		return run.looked[entity_at(run.c, ident.pos.offset)]
	}
	return run.texts[text_of(run.c, expr)]
}

@(private = "file")
judge_divisor :: proc(run: ^Unlooked_Run, divisor: ^ast.Expr) {
	if to := conversion_type(run.c, divisor); to != "" && !is_integer_name(to) {
		return // a float divided by 0 is not a crash
	}
	name := without_conversions(run.c, divisor)
	ident, ok := name.derived.(^ast.Ident)
	if !ok || !is_integer_name(type_of(run.c, name)) || is_looked_at(run, name) {
		return
	}
	sets := run.sets[entity_at(run.c, ident.pos.offset)]
	if len(sets) < 2 || (sets[0].value != nil && text_of(run.c, sets[0].value) != "0") {
		return
	}
	for set in sets[1:] {
		if !set.adds || !set.unsure {
			return
		}
	}
	report(
		run.c,
		divisor.pos,
		"`%s` is still 0 here if line %d was never reached: look at it before dividing",
		ident.name,
		line_of(run.c, sets[1].at),
	)
}

@(private = "file")
judge_outside :: proc(run: ^Unlooked_Run, index: ^ast.Expr) {
	source, name := outside_number(run, index, 0)
	if source == nil {
		return
	}
	callee, _ := callee_of(run.c, source)
	report(
		run.c,
		index.pos,
		"`%s` is used as an index, and `%s` on line %d read it from outside, where it can be anything: compare it with the length first",
		name == "" ? text_of(run.c, index) : name,
		callee.called,
		source.pos.line,
	)
}

// The call that read a number out of bytes or text, if `expr` is that number, or a sum with it, and nothing looked at it.
@(private = "file")
outside_number :: proc(
	run: ^Unlooked_Run,
	expr: ^ast.Expr,
	depth: int,
) -> (
	source: ^ast.Call_Expr,
	name: string,
) {
	MAX_DEPTH :: 8
	if expr == nil || depth > MAX_DEPTH {
		return
	}
	bare := without_conversions(run.c, expr)
	#partial switch e in bare.derived {
	case ^ast.Binary_Expr:
		#partial switch e.op.kind {
		case .Add, .Sub, .Mul:
			if source, name = outside_number(run, e.left, depth + 1); source != nil {
				return
			}
			return outside_number(run, e.right, depth + 1)
		}
	case ^ast.Call_Expr:
		callee, known := callee_of(run.c, e)
		if known && reads_number(callee) {
			return e, ""
		}
	case ^ast.Ident:
		sets := run.sets[entity_at(run.c, e.pos.offset)]
		if len(sets) != 1 ||
		   sets[0].result != 0 ||
		   sets[0].value == nil ||
		   is_looked_at(run, bare) {
			return
		}
		source, _ = outside_number(run, sets[0].value, depth + 1)
		return source, e.name
	}
	return
}

@(private = "file")
reads_number :: proc(callee: Callee) -> bool {
	switch callee.pkg {
	case "encoding_endian":
		return(
			strings.has_prefix(callee.called, "get_") ||
			strings.has_prefix(callee.called, "unchecked_get_") \
		)
	case "strconv":
		return strings.has_prefix(callee.called, "parse_") || callee.called == "atoi"
	}
	return false
}

@(private = "file")
judge_enum :: proc(run: ^Unlooked_Run, index: ^ast.Index_Expr, array: string) {
	bare := ast.unparen_expr(index.index)
	if ident, is_ident := bare.derived.(^ast.Ident); is_ident {
		sets := run.sets[entity_at(run.c, ident.pos.offset)]
		if len(sets) != 1 || sets[0].value == nil || is_looked_at(run, bare) {
			return
		}
		bare = ast.unparen_expr(sets[0].value)
	}
	call, is_call := bare.derived.(^ast.Call_Expr)
	if !is_call || len(call.args) != 1 {
		return
	}
	enum_type := text_of(run.c, call.expr)
	if !strings.has_prefix(named_type(run.c, call.expr), "enum ") ||
	   !strings.has_prefix(array, "[") {
		return
	}
	raw := without_conversions(run.c, call.args[0])
	#partial switch _ in raw.derived {
	case ^ast.Ident, ^ast.Selector_Expr, ^ast.Index_Expr:
		if is_looked_at(run, raw) || !is_integer_name(type_of(run.c, raw)) || !varies(run.c, raw) {
			return
		}
		report(
			run.c,
			index.index.pos,
			"`%s` may be no value of `%s`, and then it is past the end of `%s`: look at it first",
			text_of(run.c, raw),
			enum_type,
			text_of(run.c, index.expr),
		)
	}
}

@(private = "file")
judge_entry :: proc(run: ^Unlooked_Run, call: ^ast.Call_Expr) {
	entry, is_index := ast.unparen_expr(call.expr).derived.(^ast.Index_Expr)
	if !is_index || is_looked_at(run, entry) || run.filled[text_of(run.c, entry)] {
		return
	}
	table, is_ident := ast.unparen_expr(entry.expr).derived.(^ast.Ident)
	if is_ident ? run.tables[entity_at(run.c, table.pos.offset)] : is_looked_at(run, entry.expr) {
		return
	}
	if !varies(run.c, entry.index) && !(is_ident && is_filled_here(run, table)) {
		return // one known key of a table that is filled elsewhere
	}
	if strings.has_prefix(strings.trim_prefix(type_of(run.c, entry.expr), "^"), "map[") {
		report(
			run.c,
			call.pos,
			"`%s` is nil if `%s` has no such key, and it is called here: look with `in` first",
			text_of(run.c, entry),
			text_of(run.c, entry.expr),
		)
	}
}

// Whether a map starts out empty in this procedure, so that all its keys are seen.
@(private = "file")
is_filled_here :: proc(run: ^Unlooked_Run, table: ^ast.Ident) -> bool {
	sets := run.sets[entity_at(run.c, table.pos.offset)]
	if len(sets) != 1 {
		return false
	}
	return sets[0].value == nil || strings.has_prefix(text_of(run.c, sets[0].value), "make(")
}

@(private = "file")
judge_product :: proc(run: ^Unlooked_Run, expr: ^ast.Expr, wanted: string) {
	product, is_binary := ast.unparen_expr(expr).derived.(^ast.Binary_Expr)
	if !is_binary || product.op.kind != .Mul || !is_integer_name(wanted) {
		return
	}
	if !varies(run.c, product.left) || !varies(run.c, product.right) {
		return
	}
	type := joint_type(number_type(run.c, product.left), number_type(run.c, product.right))
	if !is_small(type) || is_small(wanted) {
		return
	}
	report(
		run.c,
		product.pos,
		"`%s` is worked out as `%s`, which may be too small for it, and only then made `%s`: convert both sides first",
		text_of(run.c, product),
		type,
		wanted,
	)
}

// 32 bits are left alone: widths and heights are kept in them all over, and their product fits.
@(private = "file")
is_small :: proc(type: string) -> bool {
	switch type {
	case "u8", "i8", "byte", "u16", "i16", "u16le", "u16be", "i16le", "i16be":
		return true
	}
	return false
}

@(private = "file")
conversion_type :: proc(c: ^Check, expr: ^ast.Expr) -> string {
	#partial switch e in unwrap(expr).derived {
	case ^ast.Call_Expr:
		return named_type(c, e.expr)
	case ^ast.Type_Cast:
		return named_type(c, e.type)
	}
	return ""
}

// `n` in `int(n)`, `(n)`, `cast(int)n`, and in `n or_else 0` or `n or_return`.
@(private = "file")
without_conversions :: proc(c: ^Check, expr: ^ast.Expr) -> ^ast.Expr {
	inner := unwrap(expr)
	for {
		#partial switch e in inner.derived {
		case ^ast.Or_Else_Expr:
			inner = unwrap(e.x)
		case ^ast.Type_Cast:
			inner = unwrap(e.expr)
		case ^ast.Call_Expr:
			if len(e.args) != 1 || named_type(c, e.expr) == "" {
				return inner
			}
			inner = unwrap(e.args[0])
		case:
			return inner
		}
	}
}
