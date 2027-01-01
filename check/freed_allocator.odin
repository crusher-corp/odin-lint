/*
Part of the rule `freed`: memory given back to another allocator than the one it came from.

	derived := make([]byte, n, allocator)
	defer delete(derived) // gives it to `context.allocator`

Works with the default allocator, so tests pass, and breaks for the first caller that hands in another one. Looks at
slices, strings and pointers: a `[dynamic]` array and a map know their own allocator. What counts as chosen by the caller
is a parameter and a field, such as `p.allocator`. Reported are:

- Memory from a chosen allocator, freed without naming it. The other way round only for a
  parameter, as a field may have been set from `context.allocator`.
- A call that frees what it is given, and takes an allocator, but is not told the chosen one: for memory that came from
  that, for the procedure calling itself, and where the same procedure names the allocator for its other memory.

Every value the variable is given must come from the same allocator. A procedure that sets `context.allocator` is left
alone.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

// Where the memory in a place came from, one for each value it is given.
@(private = "file")
Origin :: struct {
	place:     Place,
	allocator: string, // as written. "" for `context.allocator`
	known:     bool,
	given:     []^ast.Expr, // what the call it came from was given, where that names no allocator
	set:       string, // the allocator itself, where the place is `list.allocator`
	at:        int,
}

@(private = "file")
Release :: struct {
	call:      ^ast.Call_Expr,
	target:    ^ast.Expr,
	allocator: string, // as written, "" when none is named
	chosen:    bool, // it is named, and is a parameter or a field
	handed:    bool, // it is a parameter
	itself:    bool, // the procedure calls itself
}

@(private = "file")
Allocator_Run :: struct {
	c:        ^Check,
	self:     i32, // the procedure being looked at
	params:   []Place,
	origins:  [dynamic]Origin,
	releases: [dynamic]Release,
	parts:    map[i32]^ast.Expr, // the variable of a loop, and the list it walks
	switched: map[string]^ast.Expr, // the variable of a type switch, another one in each case, and what it shows
	sets:     bool, // the procedure sets `context` or `context.allocator`
}

freed_allocator :: proc(c: ^Check, p: Proc) {
	if p.lit.body == nil {
		return
	}
	run := Allocator_Run {
		c      = c,
		self   = p.at < 0 ? -1 : entity_at(c, p.at),
		params = param_places(c, p.lit),
	}
	v := ast.Visitor{allocator_visit, &run}
	ast.walk(&v, p.lit.body)
	if run.sets {
		return
	}
	for release in run.releases {
		judge_release(&run, release)
	}
}

@(private = "file")
judge_release :: proc(run: ^Allocator_Run, r: Release) {
	origin, single := origin_of(run, r.target)
	named := r.allocator != ""
	switch {
	case single && origin.allocator != "" && !named:
		report(
			run.c,
			r.call.pos,
			"`%s` gives `context.allocator` what `%s` allocated on line %d: name that allocator here too",
			text_of(run.c, r.call),
			origin.allocator,
			line_of(run.c, origin.at),
		)
	case single && origin.allocator == "" && r.handed:
		report(
			run.c,
			r.call.pos,
			"`%s` gives `%s` what `context.allocator` allocated on line %d: use one allocator for both",
			text_of(run.c, r.call),
			r.allocator,
			line_of(run.c, origin.at),
		)
	case !single && !named:
		chosen := ""
		if !is_from_caller(run, r.target) {
			chosen = chosen_by_source(run, r.target)
		} else {
			chosen = r.itself ? chosen_param(run) : chosen_elsewhere(run, r)
		}
		if chosen != "" {
			report(
				run.c,
				r.call.pos,
				"`%s` is not told about `%s`, which this procedure frees its other memory with: this frees with `context.allocator`",
				text_of(run.c, r.call),
				chosen,
			)
		}
	}
}

// The one allocator all values of the target come from.
@(private = "file")
origin_of :: proc(run: ^Allocator_Run, target: ^ast.Expr) -> (origin: Origin, single: bool) {
	place := place_of(run.c, target) or_return
	for o in run.origins {
		if o.place.entity != place.entity || !strings.has_prefix(place.path, o.place.path) {
			continue
		}
		if !o.known || o.place.path != place.path || (single && o.allocator != origin.allocator) {
			return {}, false
		}
		origin, single = o, true
	}
	return
}

// Whether the target hangs on a parameter, and the procedure never sets it.
@(private = "file")
is_from_caller :: proc(run: ^Allocator_Run, target: ^ast.Expr) -> bool {
	root := holder_of(run, target) or_return
	for o in run.origins {
		if o.place.entity == root {
			return false
		}
	}
	e := entity(run.c, root) or_return
	return e.kind == .Parameter
}

// The variable that the memory hangs on: `node` for `kid` in a loop over `node.kids`.
@(private = "file")
holder_of :: proc(run: ^Allocator_Run, target: ^ast.Expr) -> (holder: i32, ok: bool) {
	at := ast.unparen_expr(target)
	for _ in 0 ..< MAX_PARTS {
		#partial switch e in at.derived {
		case ^ast.Selector_Expr:
			at = ast.unparen_expr(e.expr)
		case ^ast.Index_Expr:
			at = ast.unparen_expr(e.expr)
		case ^ast.Deref_Expr:
			at = ast.unparen_expr(e.expr)
		case ^ast.Unary_Expr:
			at = ast.unparen_expr(e.expr)
		case ^ast.Ident:
			variable, known := variable_at(run.c, e.pos.offset)
			whole, is_part := run.parts[variable.entity]
			if !is_part {
				whole, is_part = run.switched[e.name]
			}
			if !is_part {
				return variable.entity, known
			}
			at = ast.unparen_expr(whole)
		case:
			return
		}
	}
	return
}

@(private = "file")
MAX_PARTS :: 32

@(private = "file")
chosen_param :: proc(run: ^Allocator_Run) -> string {
	for place in run.params {
		if place.entity >= 0 && is_allocator(entity_type(run.c, place.entity)) {
			e := entity(run.c, place.entity) or_break
			return e.name
		}
	}
	return ""
}

// For `elem := parse_value(p)` the allocator `p.allocator`, if the procedure frees something else with that. For an
// element of `list` the one that `list.allocator` was set to.
@(private = "file")
chosen_by_source :: proc(run: ^Allocator_Run, target: ^ast.Expr) -> string {
	holder, ok := holder_of(run, target)
	if !ok {
		return ""
	}
	chosen := ""
	for o in run.origins {
		if o.place.entity != holder {
			continue
		}
		if o.place.path == ".allocator" {
			return o.set
		}
		if o.place.path != "" || chosen != "" {
			return ""
		}
		for source in o.given {
			chosen = allocator_of_source(run, source)
			if chosen != "" {
				break
			}
		}
		if chosen == "" {
			return ""
		}
	}
	return chosen
}

@(private = "file")
allocator_of_source :: proc(run: ^Allocator_Run, source: ^ast.Expr) -> string {
	field := strings.concatenate({strings.trim_prefix(text_of(run.c, source), "&"), ".allocator"})
	for r in run.releases {
		if r.chosen && r.allocator == field {
			return field
		}
	}
	return ""
}

// The allocator that the procedure names when it frees something else that hangs on the same variable.
@(private = "file")
chosen_elsewhere :: proc(run: ^Allocator_Run, r: Release) -> string {
	root, ok := holder_of(run, r.target)
	if !ok {
		return ""
	}
	for other in run.releases {
		other_root := holder_of(run, other.target) or_continue
		if other.chosen && other_root == root {
			return other.allocator
		}
	}
	return ""
}

@(private = "file")
allocator_visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	run := (^Allocator_Run)(v.data)
	if node == nil {
		return nil
	}
	#partial switch n in node.derived {
	case ^ast.Proc_Lit:
		return nil
	case ^ast.Range_Stmt:
		for val in n.vals {
			note_part(run, val, n.expr)
		}
	case ^ast.Type_Switch_Stmt:
		if tag, ok := n.tag.derived.(^ast.Assign_Stmt);
		   ok && len(tag.lhs) == 1 && len(tag.rhs) == 1 {
			run.switched[text_of(run.c, tag.lhs[0])] = tag.rhs[0]
		}
	case ^ast.Value_Decl:
		note_origins(run, n.names, n.values)
	case ^ast.Assign_Stmt:
		note_origins(run, n.lhs, n.rhs)
	case ^ast.Unary_Expr:
		if place, ok := place_of(run.c, n.expr); ok && n.op.kind == .And {
			append(&run.origins, Origin{place = place})
		}
	case ^ast.Call_Expr:
		note_freeing(run, n)
	}
	return v
}

@(private = "file")
note_part :: proc(run: ^Allocator_Run, part, whole: ^ast.Expr) {
	name := part
	if unary, ok := part.derived.(^ast.Unary_Expr); ok {
		name = unary.expr
	}
	if place, ok := place_of(run.c, name); ok {
		run.parts[place.entity] = whole
	}
}

@(private = "file")
note_origins :: proc(run: ^Allocator_Run, names, values: []^ast.Expr) {
	for name, i in names {
		text := text_of(run.c, name)
		if text == "context" || text == "context.allocator" {
			run.sets = true
		}
		place, ok := place_of(run.c, name)
		if !ok || len(values) == 0 {
			continue
		}
		value := i < len(values) && len(names) == len(values) ? values[i] : nil
		if i == 0 && len(values) == 1 {
			value = values[0]
		}
		if value != nil && (is_empty_value(run.c, value) || is_cut(value)) {
			continue
		}
		origin := Origin {
			place = place,
			at    = name.pos.offset,
		}
		if value != nil {
			origin.allocator, origin.known = allocator_behind(run.c, value)
			origin.given = origin.known ? nil : given_to(run.c, value)
			origin.set = is_chosen(run.c, value) ? text_of(run.c, value) : ""
		}
		append(&run.origins, origin)
	}
}

// A piece of memory that belongs to something else, which no allocator takes back.
@(private = "file")
is_cut :: proc(value: ^ast.Expr) -> bool {
	_, ok := ast.unparen_expr(value).derived.(^ast.Slice_Expr)
	return ok
}

@(private = "file")
is_empty_value :: proc(c: ^Check, value: ^ast.Expr) -> bool {
	text := text_of(c, value)
	return text == "nil" || text == "{}" || text == `""`
}

// The allocator that a call took its first result from, if it is a chosen one or `context.allocator`.
@(private = "file")
allocator_behind :: proc(c: ^Check, value: ^ast.Expr) -> (allocator: string, known: bool) {
	at := ast.unparen_expr(value)
	if wrapped, ok := at.derived.(^ast.Or_Return_Expr); ok {
		at = ast.unparen_expr(wrapped.expr)
	}
	call := at.derived.(^ast.Call_Expr) or_return
	callee := callee_of(c, call) or_return
	if arg := allocator_argument(c, call); arg != nil {
		allocator = text_of(c, arg)
		return allocator, is_chosen(c, arg)
	}
	_, makes := leak_allocator_call(c, call)
	return "", makes && takes_allocator(callee.type)
}

@(private = "file")
given_to :: proc(c: ^Check, value: ^ast.Expr) -> []^ast.Expr {
	at := ast.unparen_expr(value)
	if wrapped, ok := at.derived.(^ast.Or_Return_Expr); ok {
		at = ast.unparen_expr(wrapped.expr)
	}
	call, ok := at.derived.(^ast.Call_Expr)
	return ok && allocator_argument(c, call) == nil ? call.args : nil
}

@(private = "file")
note_freeing :: proc(run: ^Allocator_Run, call: ^ast.Call_Expr) {
	callee, ok := callee_of(run.c, call)
	if !ok || len(call.args) == 0 || !takes_allocator(callee.type) {
		return
	}
	target := call.args[0]
	itself := callee.entity == run.self
	if callee.pkg == "runtime" || callee.pkg == "mem" {
		target = released(run.c, call) or_else nil
		if target == nil || !frees_plain_memory(callee) {
			return
		}
	} else if !is_freeing_name(callee.name) {
		return
	}
	release := Release {
		call   = call,
		target = target,
		itself = itself,
	}
	if arg := allocator_argument(run.c, call); arg != nil {
		release.allocator = text_of(run.c, arg)
		release.chosen = is_chosen(run.c, arg)
		_, is_name := ast.unparen_expr(arg).derived.(^ast.Ident)
		release.handed = release.chosen && is_name
	}
	append(&run.releases, release)
}

// Whether the built-in frees memory that does not know its allocator. Goes by its name, as the compiler leaves out the
// type of a variable of a type switch.
@(private = "file")
frees_plain_memory :: proc(callee: Callee) -> bool {
	if callee.called == "free" {
		return true
	}
	switch callee.name {
	case "delete_string", "delete_cstring", "delete_slice", "delete_string16", "delete_cstring16":
		return true
	}
	return false
}

@(private = "file")
is_freeing_name :: proc(name: string) -> bool {
	for word in ([]string{"destroy", "delete", "free"}) {
		if strings.contains(name, word) {
			return true
		}
	}
	return false
}

@(private = "file")
allocator_argument :: proc(c: ^Check, call: ^ast.Call_Expr) -> ^ast.Expr {
	for arg in call.args {
		value := arg
		if field, ok := arg.derived.(^ast.Field_Value); ok {
			value = field.value
		}
		if is_allocator(type_of(c, value)) {
			return value
		}
	}
	return nil
}

@(private = "file")
is_allocator :: proc(type: string) -> bool {
	return type == "Allocator" || strings.has_suffix(type, ".Allocator")
}

// Whether the allocator is a parameter, or a field of something other than `context`.
@(private = "file")
is_chosen :: proc(c: ^Check, allocator: ^ast.Expr) -> bool {
	#partial switch e in ast.unparen_expr(allocator).derived {
	case ^ast.Ident:
		found := entity(c, entity_at(c, e.pos.offset)) or_return
		return found.kind == .Parameter
	case ^ast.Selector_Expr:
		return !strings.has_prefix(text_of(c, allocator), "context.") && !is_package(c, e.expr)
	}
	return false
}

@(private = "file")
takes_allocator :: proc(type: string) -> bool {
	params := type
	if arrow := strings.last_index(type, ") ->"); arrow >= 0 {
		params = type[:arrow + 1]
	}
	for start in ([]string{"(", ", "}) {
		for end in ([]string{",", ")"}) {
			if strings.contains(params, strings.concatenate({start, "Allocator", end})) {
				return true
			}
		}
	}
	return false
}
