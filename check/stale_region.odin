/*
Regions, for the rule `stale`: memory that is released all at once.

A region is an arena, `context.temp_allocator`, or an allocator whose arena is not known, such as a parameter. It is
named by the place of the arena or the allocator. What is allocated from it carries a fact with the region in `other`.

- Released by `free_all(allocator)`, by `arena_destroy`, `arena_free_all` and the like, and by `arena_temp_end` for
  what was allocated after the matching `arena_temp_begin`.
- Reported when it is used after that, when it is returned past a deferred release, and when a parameter's memory or a
  global still holds memory of a local arena as the procedure ends.
- `context.allocator = a` holds until the end of its block, so what is allocated there without naming an allocator is
  from `a`.

A call that is given an allocator is taken to return memory from it. A release inside a called procedure counts if the
procedure is of the same package. See call_effects.odin.
*/
package odin_lint

import "core:odin/ast"
import "core:odin/tokenizer"
import "core:strings"

TEMP_REGION :: Place{-2, "context.temp_allocator"}
DEFAULT :: Place{-2, "context.allocator"}
// Places from this entity number down stand for what is being returned, one for each offset.
@(private = "file")
RETURNED :: -3

is_region :: proc(fact: Fact) -> bool {
	#partial switch Stale_Kind(fact.kind) {
	case .Held, .Allocator, .Mark:
		return true
	}
	return false
}

region_name :: proc(c: ^Check, region: Place) -> string {
	switch region {
	case TEMP_REGION:
		return "temporary memory"
	case DEFAULT:
		return "memory of `context.allocator`"
	}
	return strings.concatenate({"memory of `", place_name(c, region), "`"})
}

// Where a container or a struct keeps the fact that something in it is memory of a region.
inside_key :: proc(place: Place) -> Place {
	return {place.entity, strings.concatenate({place.path, "#inside"})}
}

// The same for temporary memory alone, so that it is not lost where another path put other memory there.
temp_key :: proc(place: Place) -> Place {
	return {place.entity, strings.concatenate({place.path, "#temp"})}
}

// --- which region ---

is_allocator_value :: proc(c: ^Check, expr: ^ast.Expr) -> bool {
	switch text_of(c, expr) {
	case TEMP_REGION.path, DEFAULT.path:
		return true
	}
	return strings.has_suffix(type_of(c, expr), "Allocator")
}

region_of :: proc(f: ^Flow, allocator: ^ast.Expr) -> (region: Place, ok: bool) {
	expr := unwrap(allocator)
	switch text_of(f.c, expr) {
	case TEMP_REGION.path:
		return context_region(f, TEMP_REGION, expr.pos.offset)
	case DEFAULT.path:
		return context_region(f, DEFAULT, expr.pos.offset)
	}
	if call, is_call := expr.derived.(^ast.Call_Expr); is_call {
		callee := callee_of(f.c, call) or_return
		if is_memory_package(callee.pkg) && strings.has_suffix(callee.called, "_allocator") && len(call.args) == 1 {
			return argument_place(f.c, call.args[0])
		}
		return
	}
	place := place_of(f.c, expr) or_return
	if fact, found := f.state.facts[place]; found && fact.kind == int(Stale_Kind.Allocator) {
		return fact.other, true
	}
	return container_of(place), true
}

@(private = "file")
Context_Search :: struct {
	c:     ^Check,
	field: string,
	at:    int,
	value: ^ast.Expr, // what the field was last set to, nil when all of `context` was
	set:   bool,
}

// The region behind `context.allocator` or `context.temp_allocator` for the code at `at`: `field` itself, unless this
// procedure set it to another one. False when it was set to something this does not know.
context_region :: proc(f: ^Flow, field: Place, at: int) -> (region: Place, ok: bool) {
	search := Context_Search{f.c, field.path, at, nil, false}
	walk_blocks_around(f.lit.body, at, &search, proc(data: rawptr, stmts: []^ast.Stmt) {
		search := (^Context_Search)(data)
		for stmt in stmts {
			if stmt.end.offset > search.at {
				break
			}
			assignment := stmt.derived.(^ast.Assign_Stmt) or_continue
			if len(assignment.lhs) != 1 || len(assignment.rhs) != 1 {
				continue
			}
			switch text_of(search.c, assignment.lhs[0]) {
			case search.field:
				search.value, search.set = assignment.rhs[0], true
			case "context":
				search.value, search.set = nil, true
			}
		}
	})
	if !search.set {
		return field, true
	}
	if search.value == nil {
		return
	}
	return region_of(f, search.value)
}

// Calls `visit` with the statements of each block and clause around `at`, outermost first.
@(private = "file")
walk_blocks_around :: proc(body: ^ast.Stmt, at: int, data: rawptr, visit: proc(data: rawptr, stmts: []^ast.Stmt)) {
	Walk :: struct {
		at:    int,
		data:  rawptr,
		visit: proc(data: rawptr, stmts: []^ast.Stmt),
	}
	walk := Walk{at, data, visit}
	v := ast.Visitor {
		proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
			walk := (^Walk)(v.data)
			if node == nil || walk.at < node.pos.offset || walk.at >= node.end.offset {
				return nil
			}
			#partial switch n in node.derived {
			case ^ast.Proc_Lit:
				return nil
			case ^ast.Block_Stmt:
				walk.visit(walk.data, n.stmts)
			case ^ast.Case_Clause:
				walk.visit(walk.data, n.body)
			}
			return v
		},
		&walk,
	}
	ast.walk(&v, body)
}

// --- what is allocated ---

unwrap :: proc(expr: ^ast.Expr) -> ^ast.Expr {
	out := expr
	for out != nil {
		#partial switch e in out.derived {
		case ^ast.Paren_Expr:
			out = e.expr
		case ^ast.Or_Else_Expr:
			out = e.x
		case ^ast.Or_Return_Expr:
			out = e.expr
		case ^ast.Or_Branch_Expr:
			out = e.expr
		case ^ast.Selector_Call_Expr:
			out = e.call
		case:
			return out
		}
	}
	return out
}

is_memory_package :: proc(pkg: string) -> bool {
	return pkg == "runtime" || pkg == "mem" || pkg == "mem_virtual"
}

// Built-ins and core procedures that change nothing this rule keeps facts about, unless it says so. Writing to a
// builder leaves its memory where it was allocated.
is_memory_call :: proc(c: ^Check, call: ^ast.Call_Expr) -> bool {
	callee, ok := callee_of(c, call)
	return ok && (is_memory_package(callee.pkg) || callee.pkg == "strings" || callee.pkg == "fmt")
}

// The region that the result of a call was allocated from.
@(private = "file")
call_region :: proc(f: ^Flow, call: ^ast.Call_Expr) -> (region: Place, ok: bool) {
	callee := callee_of(f.c, call) or_return
	is_new := false
	switch callee.called {
	case "new", "new_clone", "make":
		is_new = is_memory_package(callee.pkg)
	case "arena_alloc", "arena_alloc_bytes", "dynamic_arena_alloc", "dynamic_arena_alloc_bytes":
		is_new = callee.pkg == "mem" || callee.pkg == "mem_virtual"
	}
	if is_new && callee.pkg != "runtime" && len(call.args) > 0 {
		if strings.has_suffix(type_of(f.c, call.args[0]), "Arena") {
			return argument_place(f.c, call.args[0])
		}
	}
	if callee.pkg == "fmt" {
		if strings.has_prefix(callee.called, "tprint") ||
		   strings.has_prefix(callee.called, "ctprint") {
			return context_region(f, TEMP_REGION, call.pos.offset)
		}
	}
	if !is_new {
		results := results_of(callee.type)
		if len(results) == 0 || !(owns_memory(results[0]) || strings.has_suffix(results[0], "Builder")) {
			return
		}
	}
	for arg in call.args {
		value := arg
		if field, is_field := arg.derived.(^ast.Field_Value); is_field {
			value = field.value
		}
		if is_allocator_value(f.c, value) {
			return region_of(f, value)
		}
	}
	if is_new || strings.contains(callee.type, "Allocator") {
		region = context_region(f, DEFAULT, call.pos.offset) or_return
		return region, region != DEFAULT
	}
	return
}

// The fact for a value that is memory of a region, points into some, or holds some.
region_fact :: proc(f: ^Flow, value: ^ast.Expr) -> (fact: Fact, ok: bool) {
	expr := unwrap(value)
	if expr == nil {
		return
	}
	#partial switch e in expr.derived {
	case ^ast.Comp_Lit:
		for elem in e.elems {
			field, is_field := elem.derived.(^ast.Field_Value)
			part := region_fact(f, is_field ? field.value : elem) or_continue
			if !ok || (part.other == TEMP_REGION && fact.other != TEMP_REGION) {
				fact, ok = part, true // of several regions the temporary memory ends first
			}
		}
		return
	case ^ast.Type_Cast:
		return region_fact(f, e.expr)
	case ^ast.Auto_Cast:
		return region_fact(f, e.expr)
	case ^ast.Call_Expr:
		if _, known := callee_of(f.c, e); !known {
			if len(e.args) == 1 && owns_memory(text_of(f.c, e.expr)) {
				return region_fact(f, e.args[0]) // `string(bytes)`
			}
			return
		}
		if view, is_view := view_of(f.c, expr); is_view {
			return region_fact(f, view.of)
		}
		region, allocates := call_region(f, e)
		if !allocates {
			region = result_region(f, e) or_return
		}
		return {kind = int(Stale_Kind.Held), at = expr.pos.offset, other = region}, true
	case ^ast.Unary_Expr:
		if e.op.kind == .And {
			fact = reach(f, e.expr) or_return
		}
	case ^ast.Slice_Expr:
		fact = reach(f, expr) or_return
	case ^ast.Index_Expr:
		if !is_text(type_of(f.c, expr)) {
			return
		}
		return element_fact(f, e.expr)
	case:
		place := place_of(f.c, expr) or_return
		found: bool
		fact, found = f.state.facts[place]
		if !found || !(is_borrow(fact) || fact.kind == int(Stale_Kind.Held)) {
			return held_inside(f, place)
		}
	}
	if is_borrow(fact) {
		fact = f.state.facts[fact.other] or_return
	}
	return fact, fact.kind == int(Stale_Kind.Held)
}

// What a struct or container holds of a region. The earliest, so that the message is always the same one.
@(private = "file")
held_inside :: proc(f: ^Flow, place: Place) -> (first: Fact, ok: bool) {
	for key, fact in f.state.facts {
		if fact.kind == int(Stale_Kind.Held) && is_within(key, place) && (!ok || fact.at < first.at) {
			first, ok = fact, true
		}
	}
	return
}

// An assignment that starts no borrow.
region_write :: proc(f: ^Flow, e: Event) {
	place := e.place
	type := type_of(f.c, e.node)
	if strings.has_suffix(type, "Allocator") {
		if region, ok := region_of(f, e.rhs); ok && region != e.place {
			f.state.facts[place] = {kind = int(Stale_Kind.Allocator), at = e.rhs.pos.offset, other = region}
		}
		return
	}
	if call, is_call := unwrap(e.rhs).derived.(^ast.Call_Expr); is_call {
		if region, ok := marked_region(f, call); ok {
			f.state.facts[place] = {kind = int(Stale_Kind.Mark), at = call.pos.offset, other = region}
			return
		}
	}
	fact, ok := region_fact(f, e.rhs)
	if !ok {
		return
	}
	fact.from = e.node.pos.offset
	fact.maybe = false
	if type != "" && !owns_memory(type) {
		if fact.other == TEMP_REGION {
			f.state.facts[temp_key(place)] = fact
		}
		place = inside_key(place)
	}
	f.state.facts[place] = fact
}

// `container` now holds `value`. Nothing new when the container is itself memory of that region.
keep_inside :: proc(f: ^Flow, container: Place, value: ^ast.Expr, at: int) {
	if value == nil {
		return
	}
	default_written(f, container, value)
	fact, ok := region_fact(f, value)
	if !ok {
		return
	}
	if own, has := f.state.facts[container]; has && own.kind == int(Stale_Kind.Held) && own.other == fact.other {
		return
	}
	fact.from = at
	f.state.facts[inside_key(container)] = fact
}

// --- release ---

@(private = "file")
marked_region :: proc(f: ^Flow, call: ^ast.Call_Expr) -> (region: Place, ok: bool) {
	callee := callee_of(f.c, call) or_return
	if !is_memory_package(callee.pkg) {
		return
	}
	switch callee.called {
	case "arena_temp_begin", "begin_arena_temp_memory":
		if len(call.args) > 0 {
			return argument_place(f.c, call.args[0])
		}
	case "default_temp_allocator_temp_begin":
		return TEMP_REGION, true
	}
	return
}

// Releases what a call releases. False when it is no such call.
release_call :: proc(f: ^Flow, callee: Callee, call: ^ast.Call_Expr) -> bool {
	if !is_memory_package(callee.pkg) || len(call.args) == 0 {
		return false
	}
	region: Place
	ok: bool
	since := 0
	switch callee.called {
	case "free_all":
		region, ok = region_of(f, call.args[0])
	case "arena_destroy", "arena_free_all", "dynamic_arena_destroy", "dynamic_arena_free_all", "dynamic_arena_reset", "scratch_destroy", "scratch_allocator_destroy", "scratch_free_all":
		region, ok = argument_place(f.c, call.args[0])
	case "arena_temp_end", "end_arena_temp_memory", "default_temp_allocator_temp_end":
		place, found := place_of(f.c, call.args[0])
		mark, has := f.state.facts[place]
		if found && has && mark.kind == int(Stale_Kind.Mark) {
			region, ok, since = mark.other, true, mark.at
		}
	case:
		return false
	}
	if ok {
		release_region(f, region, call.pos.offset, since)
	}
	return true
}

// `delete(text)` of text that lies in the temporary memory or in an arena: the heap gets an address it never gave.
// Lists and maps know their own allocator.
wrong_allocator :: proc(f: ^Flow, callee: Callee, call: ^ast.Call_Expr) {
	if (callee.called != "delete" && callee.called != "free") || len(call.args) != 1 {
		return
	}
	type := type_of(f.c, call.args[0])
	if !owns_memory(type) ||
	   strings.has_prefix(type, "[dynamic]") ||
	   strings.has_prefix(type, "map[") {
		return
	}
	place, ok := place_of(f.c, call.args[0])
	fact, known := f.state.facts[place]
	if !ok || !known || fact.maybe || fact.kind != int(Stale_Kind.Held) {
		return
	}
	heap, is_known := context_region(f, DEFAULT, call.pos.offset)
	if !is_known || heap != DEFAULT || fact.other == DEFAULT {
		return
	}
	if fact.other != TEMP_REGION &&
	   !strings.has_suffix(
			   strings.trim_prefix(entity_type(f.c, fact.other.entity), "^"),
			   "Arena",
		   ) {
		return
	}
	report(
		f.c,
		call.pos,
		"`%s` gives `context.allocator` what is %s, allocated on line %d: leave it to that allocator",
		text_of(f.c, call),
		region_name(f.c, fact.other),
		line_of(f.c, fact.at),
	)
}

release_region :: proc(f: ^Flow, region: Place, at, since: int) {
	gone: [dynamic]Place
	for key, fact in f.state.facts {
		owner := is_borrow(fact) ? f.state.facts[fact.other] : fact
		if owner.kind == int(Stale_Kind.Held) && owner.other == region && owner.at >= since {
			append(&gone, key)
		}
	}
	for key in gone {
		fact := &f.state.facts[key]
		fact^ = {kind = int(Stale_Kind.Released), at = at, other = region, maybe = fact.maybe, from = fact.from}
	}
}

// --- what outlives the procedure ---

// Notes the memory being returned as if it were kept somewhere, so that deferred statements can release it.
region_return :: proc(f: ^Flow, results: []^ast.Expr) {
	for result in results {
		expr := unwrap(result)
		if literal, ok := expr.derived.(^ast.Comp_Lit); ok {
			for elem in literal.elems {
				field, is_field := elem.derived.(^ast.Field_Value)
				value := [1]^ast.Expr{is_field ? field.value : elem}
				region_return(f, value[:])
			}
			continue
		}
		fact := region_fact(f, expr) or_continue
		if fact.other == TEMP_REGION && in_temp_guard(f, expr.pos.offset) {
			report_returned(f, expr, fact)
			continue
		}
		f.state.facts[returned_key(expr)] = fact
	}
}

@(private = "file")
returned_key :: proc(expr: ^ast.Expr) -> Place {
	return {RETURNED - i32(expr.pos.offset), ""}
}

@(private = "file")
report_returned :: proc(f: ^Flow, expr: ^ast.Expr, fact: Fact) {
	report(
		f.c,
		expr.pos,
		"`%s` is %s released as this procedure returns: allocate it with the caller's allocator",
		text_of(f.c, expr),
		region_name(f.c, fact.other),
	)
}

region_exit :: proc(f: ^Flow) {
	report_results(f, f.returning)
	for key, fact in f.state.facts {
		if fact.kind != int(Stale_Kind.Released) || fact.maybe || !outlives(f.c, key) || !ends_here(f.c, fact.other) {
			continue
		}
		report(
			f.c,
			pos_at(f.c, fact.from),
			"`%s` still holds %s, which `%s` on line %d released, when this procedure ends: copy it first",
			holder_name(f.c, key),
			region_name(f.c, fact.other),
			cause_text(f.c, fact.at),
			line_of(f.c, fact.at),
		)
	}
}

@(private = "file")
report_results :: proc(f: ^Flow, results: []^ast.Expr) {
	for result in results {
		expr := unwrap(result)
		if literal, ok := expr.derived.(^ast.Comp_Lit); ok {
			for elem in literal.elems {
				field, is_field := elem.derived.(^ast.Field_Value)
				value := [1]^ast.Expr{is_field ? field.value : elem}
				report_results(f, value[:])
			}
			continue
		}
		fact := f.state.facts[returned_key(expr)] or_continue
		if fact.kind == int(Stale_Kind.Released) && !fact.maybe {
			report_returned(f, expr, fact)
		}
	}
}

// A global, or something reached through a parameter.
outlives :: proc(c: ^Check, place: Place) -> bool {
	e := entity(c, place.entity) or_return
	is_global := e.pkg != "" && !shared_is_inside(c, e)
	return is_global || (e.kind == .Parameter && place.path != "" && owns_memory(entity_type(c, place.entity)))
}

// Whether a region is only this procedure's: a local arena, or temporary memory. Others are reset by design while
// something still points into them, to be filled again.
@(private = "file")
ends_here :: proc(c: ^Check, region: Place) -> bool {
	if region == TEMP_REGION {
		return true
	}
	e := entity(c, region.entity) or_return
	is_local := e.pkg == "" || shared_is_inside(c, e)
	return e.kind == .Variable && is_local && region.path == "" && !is_pointer(entity_type(c, region.entity))
}

pos_at :: proc(c: ^Check, offset: int) -> tokenizer.Pos {
	start := 1 + strings.last_index_byte(c.file.src[:offset], '\n')
	return {file = c.file.fullpath, offset = offset, line = line_of(c, offset), column = 1 + offset - start}
}

@(private = "file")
Guard_Search :: struct {
	c:     ^Check,
	at:    int,
	found: bool,
}

// Whether a block around `at` has a temp guard before it, which releases as the block ends.
@(private = "file")
in_temp_guard :: proc(f: ^Flow, at: int) -> bool {
	search := Guard_Search{f.c, at, false}
	walk_blocks_around(f.lit.body, at, &search, proc(data: rawptr, stmts: []^ast.Stmt) {
		search := (^Guard_Search)(data)
		for stmt in stmts {
			if stmt.pos.offset >= search.at {
				break
			}
			if s, ok := stmt.derived.(^ast.Expr_Stmt); ok {
				search.found ||= strings.has_suffix(text_of(search.c, s.expr), "DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()")
			}
		}
	})
	return search.found
}
