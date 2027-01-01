/*
leak, through the procedures of the package: whether a call returns memory that its caller must free, whether it keeps
what it is given, and which fields it fills with new memory without a look at what they held.

Each procedure is run once by the rule itself, with its parameters as memory that somebody owns. What is still owned on
every way out was only borrowed.
*/
package odin_lint

import "core:odin/ast"
import "core:strings"

// Kinds of facts of this rule. Where paths meet, the higher one wins.
LEAK_OWNED :: 1
LEAK_ZERO :: 2 // a named result that nothing has set yet
LEAK_FIELD :: 3 // a field that was given new memory

Leak_Summary :: struct {
	makes: string, // how the first result is freed, as in `delete(`. "" if it is not always memory for the caller
	keeps: []bool, // for each parameter: it may be stored, freed or handed on
	sets:  []Leak_Set,
	lent:  Leak_Lent,
}

// The parameter `allocator := context.temp_allocator`: a caller that leaves it alone gets memory it does not free.
Leak_Lent :: struct {
	name:  string, // "" if there is none
	index: int,
}

// A field of a parameter that gets new memory on every way out, whatever it held.
Leak_Set :: struct {
	param:   int,
	path:    string,
	release: string,
}

// What a run of the rule finds out about the procedure itself.
Leak_Run :: struct {
	params:    []Place,
	names:     []string,
	allocator: string, // the parameter that says where to allocate, "" if none
	result:    Place, // the first result, if it has a name
	kept:      []bool,
	fresh:     string,
	other:     bool, // some way out returns something else
	exits:     int,
	sets:      map[Place]string, // the blind ones so far, and how each is freed
	lent:      Leak_Lent,
}

@(private = "file")
the_summaries: map[i32]^Leak_Summary

// nil for a procedure that is not seen, or that is being looked at right now.
leak_summary :: proc(c: ^Check, callee: i32) -> ^Leak_Summary {
	if known, has := the_summaries[callee]; has {
		return known
	}
	the_summaries[callee] = nil
	home, found := home_of(c, callee)
	if !found || home.lit.body == nil {
		return nil
	}
	survey := leak_survey(home.c, home.lit)
	if survey.frees_all {
		return nil
	}
	run := leak_run_of(home.c, home.lit)
	survey.run = &run
	f := Flow {
		c         = home.c, // a second copy of the file: what is reported here is not seen
		on_event  = leak_event,
		lit       = home.lit,
		own_calls = true,
		user      = &survey,
	}
	for place, i in run.params {
		f.state.facts[place] = {
			kind = LEAK_OWNED,
			at   = -1 - i,
		}
	}
	if run.result.entity >= 0 {
		f.state.facts[run.result] = {
			kind = LEAK_ZERO,
		}
	}
	exec(&f, home.lit.body)
	emit(&f, {kind = .Exit, at = home.lit.body.end.offset - 1})
	the_summaries[callee] = leak_settle(&run)
	return the_summaries[callee]
}

@(private = "file")
leak_run_of :: proc(c: ^Check, lit: ^ast.Proc_Lit) -> Leak_Run {
	run := Leak_Run {
		params = param_places(c, lit),
		result = {-1, ""},
	}
	run.kept = make([]bool, len(run.params))
	names: [dynamic]string
	if lit.type.params != nil {
		for field in lit.type.params.list {
			variadic := false
			if field.type != nil {
				_, variadic = field.type.derived.(^ast.Ellipsis)
			}
			for name in field.names {
				run.kept[len(names)] = variadic
				append(&names, text_of(c, name))
			}
		}
	}
	run.names = names[:]
	run.allocator, run.lent = leak_allocator_param(c, lit)
	if results := lit.type.results;
	   results != nil && len(results.list) > 0 && len(results.list[0].names) > 0 {
		run.result = place_of(c, results.list[0].names[0]) or_else Place{-1, ""}
	}
	return run
}

// The parameter that says where the result is allocated: the one that is `context.allocator` by default, or else the
// last one.
@(private = "file")
leak_allocator_param :: proc(c: ^Check, lit: ^ast.Proc_Lit) -> (name: string, lent: Leak_Lent) {
	if lit.type.params == nil {
		return
	}
	index := 0
	for field in lit.type.params.list {
		for param in field.names {
			if strings.has_suffix(type_of(c, param), "Allocator") {
				name = text_of(c, param)
				lent = {}
				if field.default_value != nil {
					if text_of(c, field.default_value) == "context.allocator" {
						return
					}
					lent = {name, index}
				}
			}
			index += 1
		}
	}
	return
}

// Whether `call` leaves the parameter of `lent` at its default.
leak_is_lent :: proc(c: ^Check, call: ^ast.Call_Expr, lent: Leak_Lent) -> bool {
	if lent.name == "" {
		return false
	}
	for arg, i in call.args {
		field, is_named := arg.derived.(^ast.Field_Value)
		if is_named ? text_of(c, field.field) == lent.name : i == lent.index {
			return false
		}
	}
	return true
}

@(private = "file")
leak_settle :: proc(run: ^Leak_Run) -> ^Leak_Summary {
	summary := new(Leak_Summary)
	summary.keeps = run.kept
	summary.lent = run.lent
	if run.exits == 0 {
		return summary
	}
	if !run.other {
		summary.makes = run.fresh
	}
	sets: [dynamic]Leak_Set
	for place, release in run.sets {
		for param, i in run.params {
			if param.entity == place.entity {
				append(&sets, Leak_Set{i, strings.trim_prefix(place.path, "^"), release})
			}
		}
	}
	summary.sets = sets[:]
	return summary
}

// --- while a procedure is looked at ---

// Sorts what the procedure returns into memory for the caller, nothing, and anything else.
leak_returned :: proc(f: ^Flow, s: ^Leak_Survey, results: []^ast.Expr) {
	run := s.run
	if len(results) == 0 {
		fact, known := f.state.facts[run.result]
		if !known || fact.maybe {
			run.other = true
		} else if fact.kind == LEAK_OWNED {
			run.fresh = leak_opening(s.allocations[fact.at].release)
		}
		return
	}
	value := ast.unparen_expr(results[0])
	if is_nil_literal(value) || text_of(f.c, value) == `""` || text_of(f.c, value) == "{}" {
		return
	}
	if fact, known := s.returned[value.pos.offset]; known && !fact.maybe && fact.at >= 0 {
		run.fresh = leak_opening(s.allocations[fact.at].release)
		return
	}
	if _, release, ok := leak_made(f.c, s, value); ok {
		run.fresh = release
		return
	}
	if leak_built_string(f, s, value) {
		run.fresh = "delete("
		return
	}
	run.other = true
}

// `strings.to_string(sb)` of a builder made here.
@(private = "file")
leak_built_string :: proc(f: ^Flow, s: ^Leak_Survey, value: ^ast.Expr) -> bool {
	call := value.derived.(^ast.Call_Expr) or_return
	callee := callee_of(f.c, call) or_return
	if callee.pkg != "strings" || callee.called != "to_string" || len(call.args) != 1 {
		return false
	}
	place := place_of(f.c, call.args[0]) or_return
	fact := f.state.facts[place] or_return
	return fact.kind == LEAK_OWNED && !fact.maybe && fact.at >= 0
}

// `delete(x)` gives `delete(`.
@(private = "file")
leak_opening :: proc(release: string) -> string {
	open := strings.index_byte(release, '(')
	return release[:open + 1]
}

leak_left :: proc(f: ^Flow, s: ^Leak_Survey) {
	run := s.run
	for place, i in run.params {
		fact, still := f.state.facts[place]
		run.kept[i] ||= !still || fact.maybe
	}
	now: map[Place]string
	for place, fact in f.state.facts {
		if fact.kind == LEAK_FIELD && !fact.maybe && s.blind[fact.at] {
			now[place] = s.allocations[fact.at].release
		}
	}
	if run.exits == 0 {
		run.sets = now
	}
	for place in run.sets {
		if place not_in now {
			delete_key(&run.sets, place)
		}
	}
	run.exits += 1
}

// --- at a call ---

// Hands on the arguments that the called procedure may keep, and applies what it does to the fields it is given.
leak_through_call :: proc(
	f: ^Flow,
	s: ^Leak_Survey,
	call: ^ast.Call_Expr,
	callee: Callee,
	summary: ^Leak_Summary,
) {
	before := clone_state(f.state)
	for arg, i in call.args {
		param, value := i, arg
		if field, named := arg.derived.(^ast.Field_Value); named {
			param, value =
				leak_param_named(f.c, callee.entity, text_of(f.c, field.field)), field.value
		}
		unary, is_unary := ast.unparen_expr(value).derived.(^ast.Unary_Expr)
		if param < 0 ||
		   param >= len(summary.keeps) ||
		   summary.keeps[param] ||
		   (is_unary && unary.op.kind == .And) {
			leak_hand_on(f, value)
		} else {
			leak_dropped(f, s, value)
		}
	}
	for set in summary.sets {
		arg := argument_at(f.c, call, set.param, callee.entity) or_continue
		if unary, is_unary := ast.unparen_expr(arg).derived.(^ast.Unary_Expr); is_unary {
			arg = unary.expr
		}
		place := place_of(f.c, arg) or_continue
		place.path = strings.concatenate({place.path, set.path})
		old, had := before.facts[place]
		leak_field_set(f, s, call, place, set.release, had ? old : Fact{})
	}
}

@(private = "file")
leak_param_named :: proc(c: ^Check, callee: i32, name: string) -> int {
	home, known := home_of(c, callee)
	if !known {
		return -1
	}
	at := 0
	for field in home.lit.type.params.list {
		for given in field.names {
			if text_of(home.c, given) == name {
				return at
			}
			at += 1
		}
	}
	return -1
}

// New memory that nothing takes, as in `len(numbers(10))`.
leak_dropped :: proc(f: ^Flow, s: ^Leak_Survey, expr: ^ast.Expr) {
	call, release, ok := leak_made(f.c, s, expr)
	if !ok || leak_before_exit(f.c, f.lit, call.pos.offset) {
		return
	}
	name := text_of(f.c, call.expr)
	report(
		f.c,
		call.pos,
		"`%s` returns new memory here and nothing keeps it, so it is lost; put it in a variable and `%s...)` it",
		name,
		release,
	)
}

// --- fields ---

leak_field_written :: proc(f: ^Flow, s: ^Leak_Survey, e: Event) {
	if e.result != 0 || e.rhs == nil {
		return
	}
	call, release, ok := leak_made(f.c, s, e.rhs)
	if !ok {
		return
	}
	if s.run != nil && leak_is_blind(f.c, f.lit, e.place, e.node) {
		s.blind[call.pos.offset] = true
	}
	leak_field_set(f, s, call, e.place, release, e.had_old ? e.old_fact : Fact{})
}

// A field gets new memory, from a statement or from a call. `old` is what was known of it before.
@(private = "file")
leak_field_set :: proc(
	f: ^Flow,
	s: ^Leak_Survey,
	call: ^ast.Call_Expr,
	place: Place,
	release: string,
	old: Fact,
) {
	owner := entity(f.c, place.entity) or_else nil
	if owner == nil ||
	   owner.pkg != "" ||
	   place.entity in s.exposed ||
	   leak_guarded(s, owner.name, "", call.pos.offset) {
		return
	}
	both := leak_conditional(s, call.pos.offset) && leak_conditional(s, old.at)
	if old.kind == LEAK_FIELD && !(old.maybe && both) {
		name := place_name(f.c, place)
		line := line_of(f.c, old.at)
		report(
			f.c,
			call.pos,
			"`%s` gets new memory here while it still owns that from line %d, which is then lost; `%s%s)` first",
			name,
			line,
			release,
			name,
		)
	}
	s.allocations[call.pos.offset] = {
		name    = owner.name,
		pos     = call.pos,
		release = release,
	}
	f.state.facts[place] = {
		kind = LEAK_FIELD,
		at   = call.pos.offset,
	}
}

// A call can free what a pointer leads to without being given the pointer.
leak_forget_fields :: proc(f: ^Flow, s: ^Leak_Survey) {
	if s.run != nil {
		return
	}
	gone: [dynamic]Place
	for place, fact in f.state.facts {
		if fact.kind == LEAK_FIELD && is_pointer(entity_type(f.c, place.entity)) {
			append(&gone, place)
		}
	}
	for place in gone {
		delete_key(&f.state.facts, place)
	}
}

// True if nothing before the write looks at the field or takes the whole value it is part of.
@(private = "file")
leak_is_blind :: proc(c: ^Check, lit: ^ast.Proc_Lit, place: Place, target: ^ast.Expr) -> bool {
	Look :: struct {
		c:      ^Check,
		target: ^ast.Expr,
		owner:  i32,
		field:  string,
		bases:  map[int]bool, // offsets of names that are only the start of `name.field`
		seen:   bool,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		look := (^Look)(v.data)
		if node == nil || look.seen || node.pos.offset >= look.target.pos.offset {
			return nil
		}
		#partial switch n in node.derived {
		case ^ast.Selector_Expr:
			look.seen = n.field.name == look.field
			look.bases[n.expr.pos.offset] = true
		case ^ast.Ident:
			look.seen =
				n.pos.offset not_in look.bases && entity_at(look.c, n.pos.offset) == look.owner
		}
		return v
	}
	look := Look {
		c      = c,
		target = target,
		owner  = place.entity,
		field  = place.path[strings.last_index_byte(place.path, '.') + 1:],
	}
	v := ast.Visitor{visit, &look}
	ast.walk(&v, lit.body)
	return !look.seen
}
