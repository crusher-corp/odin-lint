/*
What a call does to its caller's memory. For every procedure of the package that is called, this works out from its
body what it frees, which lists and maps it can move, what it writes, and what it follows, all in terms of its
parameters: `kill_boss :: proc(l: ^Level) {free(l.boss)}` frees `.boss` of parameter 0. Calls inside it count too.

The rules `freed` and `stale` apply these effects at each call. What is not understood gives no effect, and a
procedure of another package is taken to write everything it can reach.
*/
package odin_lint

import "core:odin/ast"
import "core:slice"
import "core:strings"

// Each kind is kept under its own letter in front of the path, so the facts of two kinds never meet.
Effect_Kind :: enum int {
	Frees, // the pointer, slice, list, map or string at the place is released
	Uses, // the memory the place refers to is read or written, before the procedure changes the place
	Grows, // elements were added to the list or map: it moves unless it has spare capacity
	Shifts, // the list or map lost or moved elements, or was deleted
	Pops, // the list lost its last element
	Locks, // the mutex at the place is locked, without having been unlocked before
	Unlocks, // it is unlocked
	Resets_Temp, // everything in `context.temp_allocator` is released
	Writes, // the place gets another value, or may get one. Last, as it ends what is known of the place
}

@(private = "file", rodata)
LETTER := [Effect_Kind]string {
	.Frees       = "F",
	.Uses        = "U",
	.Grows       = "G",
	.Shifts      = "S",
	.Pops        = "P",
	.Locks       = "L",
	.Unlocks     = "X",
	.Resets_Temp = "T",
	.Writes      = "W",
}

// Facts of the run that are no effects.
@(private = "file")
NIL_LETTER :: "N" // the place is nil on this path
@(private = "file")
ALIAS :: 100 // a local variable that holds the value of `other`
@(private = "file")
ADDRESS :: 101 // a local variable that holds the address of `other`

Effect :: struct {
	kind:       Effect_Kind,
	param:      int, // -1: `place` is a global variable
	place:      Place, // as the called procedure names it
	certain:    bool, // on every way out of the procedure
	reset:      bool, // Frees: the place may have got another value afterwards
	unless_nil: bool, // some way out had nothing to do, as the place is nil there
}

Call_Effects :: struct {
	list:    []Effect, // in the order of their kinds
	unknown: bool, // it may write everything it can reach
	running: bool,
}

// A procedure of the package and the file it stands in.
Home :: struct {
	c:   ^Check,
	lit: ^ast.Proc_Lit,
}

@(private = "file")
Program :: struct {
	read:     bool,
	homes:    map[i32]Home, // by entity
	fields:   map[string][]string, // the fields of each struct of the package, by its name
	pointers: map[string][]string, // those of them that are pointers
	effects:  map[i32]^Call_Effects,
}

@(private = "file")
the_program: Program

@(private = "file")
Run :: struct {
	params: map[i32]int, // entity to position
	exits:  [dynamic]State,
	frees:  map[Place]bool, // really freed somewhere, and not only known to be nil
}

// --- the procedures of the package ---

home_of :: proc(c: ^Check, index: i32) -> (home: Home, ok: bool) {
	read_program(c)
	return the_program.homes[index]
}

all_homes :: proc(c: ^Check) -> []Home {
	read_program(c)
	homes: [dynamic]Home
	for _, home in the_program.homes {
		append(&homes, home)
	}
	return homes[:]
}

// The fields of a struct that the package declares, in order. nil for any other type.
fields_of_type :: proc(c: ^Check, type: string) -> []string {
	read_program(c)
	return the_program.fields[own_type(c, type)]
}

// Those of its fields that are pointers.
pointers_of_type :: proc(c: ^Check, type: string) -> []string {
	read_program(c)
	return the_program.pointers[own_type(c, type)]
}

// The bare name of a type of this package, "" for one of another.
own_type :: proc(c: ^Check, type: string) -> string {
	dot := strings.last_index_byte(type, '.')
	return dot < 0 || type[:dot] == c.file.pkg_name ? type[dot + 1:] : ""
}

@(private = "file")
read_program :: proc(c: ^Check) {
	if the_program.read {
		return
	}
	the_program.read = true
	for &exported in c.sem.exported {
		loaded := load_file(c.sem, &exported) or_continue
		add_homes(new_clone(loaded))
	}
}

@(private = "file")
add_homes :: proc(c: ^Check) {
	for p in c.procs {
		if p.at >= 0 && !is_inactive(c, p.lit) {
			the_program.homes[entity_at(c, p.at)] = {c, p.lit}
		}
	}
	for stmt in c.file.decls {
		decl, is_decl := stmt.derived.(^ast.Value_Decl)
		if !is_decl || is_inactive(c, decl) {
			continue
		}
		for value, i in decl.values {
			type, is_struct := value.derived.(^ast.Struct_Type)
			if is_struct && i < len(decl.names) && !type.is_raw_union {
				name := text_of(c, decl.names[i])
				the_program.fields[name] = field_names(c, type)
				the_program.pointers[name] = field_names(c, type, pointers_only = true)
			}
		}
	}
}

@(private = "file")
field_names :: proc(c: ^Check, type: ^ast.Struct_Type, pointers_only := false) -> []string {
	names := make([dynamic]string)
	if type.fields != nil {
		for field in type.fields.list {
			if _, is_pointer := field.type.derived.(^ast.Pointer_Type);
			   pointers_only && !is_pointer {
				continue
			}
			for name in field.names {
				append(&names, text_of(c, name))
			}
		}
	}
	return names[:]
}

effects_of :: proc(c: ^Check, index: i32) -> ^Call_Effects {
	if known, has := the_program.effects[index]; has {
		if known.running {
			return &UNKNOWN // a procedure that calls itself
		}
		return known
	}
	home, found := home_of(c, index)
	if !found {
		return &UNKNOWN
	}
	effects := new(Call_Effects)
	effects.running = true
	the_program.effects[index] = effects
	work_out(home, effects)
	effects.running = false
	return effects
}

@(private = "file")
UNKNOWN := Call_Effects {
	unknown = true,
}

@(private = "file")
work_out :: proc(home: Home, effects: ^Call_Effects) {
	c, lit := home.c, home.lit
	if strings.contains(text_of(c, lit), "using ") {
		effects.unknown = true // fields written by their bare names would not be seen
		return
	}
	had := c.elements
	c.elements = true
	defer c.elements = had
	states := begin_states()
	defer end_states(states)
	run: Run
	for place, i in param_places(c, lit) {
		run.params[place.entity] = i
	}
	f := Flow {
		c         = c,
		on_event  = effect_event,
		lit       = lit,
		own_calls = true,
		user      = &run,
	}
	exec(&f, lit.body)
	emit(&f, {kind = .Exit, at = lit.body.end.offset - 1})
	settle(&run, effects)
}

// Puts the ways out together.
@(private = "file")
settle :: proc(run: ^Run, effects: ^Call_Effects) {
	list: [dynamic]Effect
	seen: map[Place]bool
	for exit in run.exits {
		for key, fact in exit.facts {
			if fact.kind >= ALIAS || strings.has_prefix(key.path, NIL_LETTER) || key in seen {
				continue
			}
			seen[key] = true
			kind := Effect_Kind(fact.kind)
			if kind == .Frees && key not_in run.frees {
				continue
			}
			effect := Effect {
				kind    = kind,
				place   = {key.entity, key.path[1:]},
				param   = run.params[key.entity] or_else -1,
				certain = true,
			}
			for other in run.exits {
				there, has := other.facts[key]
				skipped := !has && is_nil_there(other, effect.place)
				effect.certain &&= has ? !there.maybe : skipped
				effect.unless_nil ||= skipped
				effect.reset ||= there.from != 0
			}
			append(&list, effect)
		}
	}
	slice.stable_sort_by(list[:], proc(a, b: Effect) -> bool {return a.kind < b.kind})
	effects.list = list[:]
}

// The place, or a pointer on the way to it, is nil.
@(private = "file")
is_nil_there :: proc(exit: State, place: Place) -> bool {
	for key, fact in exit.facts {
		if !fact.maybe &&
		   strings.has_prefix(key.path, NIL_LETTER) &&
		   is_within(place, {key.entity, key.path[1:]}) {
			return true
		}
	}
	return false
}

// --- one run ---

@(private = "file")
effect_event :: proc(f: ^Flow, e: Event) {
	run := (^Run)(f.user)
	#partial switch e.kind {
	case .Read:
		if place, ok := outside(f, e.place); ok && (e.use == .Deref || e.use == .Index) {
			add(f, .Uses, place)
		}
	case .Write:
		effect_write(f, e)
	case .Call:
		effect_call(f, e.call)
	case .Undo:
		effect_undo(f, e.call)
	case .Branch:
		if !e.failed {
			learn_nil(f, e.node, e.holds)
		}
	case .Exit:
		append(&run.exits, clone_state(f.state))
	}
}

// What the caller knows a place of this procedure by: part of a parameter, or a global variable.
@(private = "file")
outside :: proc(f: ^Flow, place: Place) -> (seen: Place, ok: bool) {
	run := (^Run)(f.user)
	best := -1
	source: Fact
	for length := len(place.path); length >= 0 && best < 0; length -= 1 {
		if !ends_step(place.path, length) {
			continue
		}
		fact, has := f.state.facts[{place.entity, place.path[:length]}]
		if has && fact.kind >= ALIAS {
			best, source = length, fact
		}
	}
	seen = place
	if best >= 0 {
		rest := place.path[best:]
		if source.kind == ADDRESS {
			if rest == "" {
				return // the address itself is a value of this procedure
			}
			rest = strings.trim_prefix(rest, "^")
		}
		seen = {source.other.entity, strings.concatenate({source.other.path, rest})}
	}
	seen.path, _ = strings.replace_all(seen.path, "^.", ".")
	if seen.entity in run.params {
		return seen, true
	}
	e := entity(f.c, seen.entity) or_return
	return seen, e.pkg != ""
}

@(private = "file")
PROBE :: 256

@(private = "file")
effect_key :: proc(kind: Effect_Kind, place: Place) -> Place {
	return {place.entity, strings.concatenate({LETTER[kind], place.path})}
}

// The same key, for a lookup only: it stands in `buffer` unless it is too long. Nearly every call of a large program asks
// after thousands of effects that are known already.
@(private = "file")
probe_key :: proc(buffer: []u8, kind: Effect_Kind, place: Place) -> Place {
	if len(place.path) >= len(buffer) {
		return effect_key(kind, place)
	}
	buffer[0] = LETTER[kind][0]
	copy(buffer[1:], place.path)
	return {place.entity, string(buffer[:len(place.path) + 1])}
}

// Notes an effect on a place that still has the value the caller gave it.
@(private = "file")
add :: proc(f: ^Flow, kind: Effect_Kind, place: Place, maybe := false, reset := false) {
	if was_written(f, place) {
		return
	}
	buffer: [PROBE]u8
	if kind == .Uses && probe_key(buffer[:], .Frees, place) in f.state.facts {
		return
	}
	if kind == .Locks && probe_key(buffer[:], .Unlocks, place) in f.state.facts {
		return // a helper that lets go of its caller's lock and takes it again
	}
	old, has := f.state.facts[probe_key(buffer[:], kind, place)]
	known := has && !old.maybe
	if known && (kind != .Frees || maybe) {
		return
	}
	key := effect_key(kind, place)
	if kind == .Frees && !maybe {
		(^Run)(f.user).frees[key] = true
	}
	if known {
		return
	}
	f.state.facts[key] = {
		kind  = int(kind),
		maybe = maybe,
		from  = reset ? 1 : 0,
	}
}

@(private = "file")
was_written :: proc(f: ^Flow, place: Place) -> bool {
	buffer: [PROBE]u8
	key := probe_key(buffer[:], .Writes, place)
	path := transmute([]u8)key.path
	for length in 0 ..= len(place.path) {
		if ends_step(place.path, length) && (Place{key.entity, key.path[:length + 1]} in f.state.facts) {
			return true
		}
		// A written path that ends in "." covers what is behind a "^" there too, see `covers`.
		if length < len(place.path) && place.path[length] == '^' {
			path[length + 1] = '.'
			fields := Place{key.entity, key.path[:length + 2]} in f.state.facts
			path[length + 1] = '^'
			if fields {
				return true
			}
		}
	}
	return false
}

// True if a write to `written` can change what is at `place`. A path that ends in "." stands for all that a pointer
// leads to.
covers :: proc(written, place: Place) -> bool {
	if is_within(place, written) {
		return true
	}
	return(
		written.entity == place.entity &&
		strings.has_suffix(written.path, ".") &&
		strings.has_prefix(
			place.path,
			strings.concatenate({written.path[:len(written.path) - 1], "^"}),
		) \
	)
}

@(private = "file")
note_written :: proc(f: ^Flow, place: Place) {
	written := Place{place.entity, widened(place.path)}
	if strings.has_suffix(written.path, "^") {
		written.path = strings.concatenate({written.path[:len(written.path) - 1], "."})
	}
	for key, &fact in f.state.facts {
		if fact.kind == int(Effect_Kind.Frees) && covers(written, {key.entity, key.path[1:]}) {
			fact.from = 1
		}
	}
	fact := Fact{kind = int(Effect_Kind.Writes)}
	buffer: [PROBE]u8
	if known, has := &f.state.facts[probe_key(buffer[:], .Writes, written)]; has {
		known^ = fact
		return
	}
	f.state.facts[effect_key(.Writes, written)] = fact
}

@(private = "file")
effect_write :: proc(f: ^Flow, e: Event) {
	map_written(f, e.node)
	if !e.has_place {
		return
	}
	run := (^Run)(f.user)
	place, ok := outside(f, e.place)
	if ok && !(place.entity in run.params && place.path == "") {
		note_written(f, place)
	}
	if e.ranged || e.several || e.rhs == nil || e.place.path != "" {
		return
	}
	value := ast.unparen_expr(e.rhs)
	kind := ALIAS
	if unary, is_unary := value.derived.(^ast.Unary_Expr); is_unary && unary.op.kind == .And {
		kind, value = ADDRESS, unary.expr
	} else if !owns_memory(type_of(f.c, value)) {
		return
	}
	source := place_of(f.c, value) or_else Place{-1, ""}
	if from, known := outside(f, source);
	   known && source.entity != e.place.entity && !was_written(f, from) {
		f.state.facts[e.place] = {
			kind  = kind,
			other = from,
		}
	}
}

// `m[key] = value` can move the whole map.
@(private = "file")
map_written :: proc(f: ^Flow, target: ^ast.Expr) {
	index, is_index := ast.unparen_expr(target).derived.(^ast.Index_Expr)
	if !is_index ||
	   !strings.has_prefix(strings.trim_prefix(type_of(f.c, index.expr), "^"), "map[") {
		return
	}
	if place, ok := place_of(f.c, index.expr); ok {
		add_list(f, .Grows, place, true)
	}
}

@(private = "file")
add_list :: proc(f: ^Flow, kind: Effect_Kind, list: Place, maybe := false) {
	if place, ok := outside(f, list); ok {
		add(f, kind, container_of(place), maybe)
	}
}

@(private = "file")
effect_call :: proc(f: ^Flow, call: ^ast.Call_Expr) {
	callee, known := callee_of(f.c, call)
	if known && callee.called == "free_all" && callee.pkg == "runtime" {
		if len(call.args) == 1 && text_of(f.c, call.args[0]) == "context.temp_allocator" {
			add(f, .Resets_Temp, TEMP_REGION)
		}
		return
	}
	if known && callee.pkg == "runtime" {
		effect_builtin(f, call, callee)
		return
	}
	if known && only_reads(callee.pkg) {
		return
	}
	if act, place := lock_act(f.c, call); act != .None {
		if seen, ok := outside(f, place); ok && act != .Shares {
			add(f, act == .Locks ? .Locks : .Unlocks, seen)
		}
		return
	}
	effects := known ? effects_of(f.c, callee.entity) : &UNKNOWN
	if effects.unknown || is_method_call(call) {
		written_by_unknown(f, call)
		return
	}
	for effect in effects.list {
		place := place_at_call(f.c, call, effect, callee.entity) or_continue
		seen := outside(f, place) or_continue
		if effect.kind == .Writes {
			note_written(f, seen)
		} else {
			add(f, effect.kind, seen, !effect.certain, effect.reset)
		}
	}
}

// The partner of a guard unlocks what the guard locked.
@(private = "file")
effect_undo :: proc(f: ^Flow, call: ^ast.Call_Expr) {
	if act, place := lock_act(f.c, call); act == .Locks {
		if seen, ok := outside(f, place); ok {
			add(f, .Unlocks, seen)
		}
		return
	}
	effects, callee, _ := call_effects(f.c, call)
	for effect in effects {
		if effect.kind == .Locks {
			place := place_at_call(f.c, call, effect, callee.entity) or_continue
			if seen, ok := outside(f, place); ok {
				add(f, .Unlocks, seen)
			}
		}
	}
}

@(private = "file")
effect_builtin :: proc(f: ^Flow, call: ^ast.Call_Expr, callee: Callee) {
	if target, is_release := released(f.c, call); is_release {
		if place, ok := place_of(f.c, target); ok {
			if seen, known := outside(f, place); known {
				add(f, .Frees, seen)
			}
			if callee.called == "delete" {
				add_list(f, .Shifts, place)
			}
		}
		return
	}
	if len(call.args) == 0 {
		return
	}
	kind, moves := list_effect(callee.called)
	if !moves {
		return
	}
	if list, ok := argument_place(f.c, call.args[0]); ok {
		add_list(f, kind, list)
	}
}

// What a built-in does to the list or map it is given.
list_effect :: proc(called: string) -> (kind: Effect_Kind, ok: bool) {
	switch called {
	case "append",
	     "append_elems",
	     "append_nothing",
	     "append_string",
	     "non_zero_append",
	     "assign_at",
	     "map_insert",
	     "map_entry",
	     "map_upsert":
		return .Grows, true
	case "inject_at",
	     "resize",
	     "non_zero_resize",
	     "ordered_remove",
	     "unordered_remove",
	     "remove_range",
	     "pop_front",
	     "pop_front_safe",
	     "clear",
	     "delete_key",
	     "shrink",
	     "delete",
	     "reserve",
	     "non_zero_reserve":
		return .Shifts, true
	case "pop", "pop_safe":
		return .Pops, true
	}
	return
}

// Packages whose procedures change nothing they are given to print or to measure.
@(private = "file")
only_reads :: proc(pkg: string) -> bool {
	switch pkg {
	case "fmt", "log", "math", "strings":
		return true
	}
	return false
}

// A package that is imported here cannot name our globals, so a call to it leaves them alone, unless it is handed
// something: a pointer, or a procedure to call.
leaves_globals :: proc(c: ^Check, call: ^ast.Call_Expr) -> bool {
	callee := callee_of(c, call) or_return
	e := entity(c, callee.entity) or_return
	if is_own_file(c, e.file) || is_method_call(call) {
		return false
	}
	for arg in call.args {
		value := ast.unparen_expr(arg)
		if field, is_field := value.derived.(^ast.Field_Value); is_field {
			value = ast.unparen_expr(field.value)
		}
		if unary, is_unary := value.derived.(^ast.Unary_Expr); is_unary && unary.op.kind == .And {
			return false
		}
		type := type_of(c, value)
		if is_pointer(type) || strings.has_prefix(type, "proc") {
			return false
		}
	}
	return true
}

// `s->method()` passes `s` without naming it among the arguments.
is_method_call :: proc(call: ^ast.Call_Expr) -> bool {
	selector, ok := ast.unparen_expr(call.expr).derived.(^ast.Selector_Expr)
	return ok && selector.op.kind == .Arrow_Right
}

@(private = "file")
written_by_unknown :: proc(f: ^Flow, call: ^ast.Call_Expr) {
	for arg in call.args {
		written_through(f, arg)
	}
	if selector, ok := ast.unparen_expr(call.expr).derived.(^ast.Selector_Expr); ok {
		written_through(f, selector.expr)
	}
	for key, &fact in f.state.facts {
		e, known := entity(f.c, key.entity)
		if known && e.pkg != "" && fact.kind == int(Effect_Kind.Frees) {
			fact.from = 1
		}
	}
}

@(private = "file")
written_through :: proc(f: ^Flow, arg: ^ast.Expr) {
	expr := ast.unparen_expr(arg)
	if field, is_field := expr.derived.(^ast.Field_Value); is_field {
		expr = ast.unparen_expr(field.value)
	}
	if unary, is_unary := expr.derived.(^ast.Unary_Expr); is_unary && unary.op.kind == .And {
		place := place_of(f.c, unary.expr) or_else Place{-1, ""}
		if seen, ok := outside(f, place); ok {
			note_written(f, seen)
		}
		return
	}
	place := place_of(f.c, expr) or_else Place{-1, ""}
	if seen, ok := outside(f, place); ok && is_pointer(type_of(f.c, expr)) {
		note_written(f, {seen.entity, strings.concatenate({seen.path, "^"})})
	}
}

// Keeps in mind that a parameter is nil on this path: there is nothing to free there.
@(private = "file")
learn_nil :: proc(f: ^Flow, cond: ^ast.Expr, holds: bool) {
	binary, is_binary := ast.unparen_expr(cond).derived.(^ast.Binary_Expr)
	if !is_binary {
		return
	}
	#partial switch binary.op.kind {
	case .Cmp_And, .Cmp_Or:
		if holds == (binary.op.kind == .Cmp_And) {
			learn_nil(f, binary.left, holds)
			learn_nil(f, binary.right, holds)
		}
		return
	case .Cmp_Eq, .Not_Eq:
	case:
		return
	}
	if text_of(f.c, binary.right) != "nil" || holds != (binary.op.kind == .Cmp_Eq) {
		return
	}
	place := place_of(f.c, binary.left) or_else Place{-1, ""}
	seen, ok := outside(f, place)
	if !ok || was_written(f, seen) {
		return
	}
	f.state.facts[{seen.entity, strings.concatenate({NIL_LETTER, seen.path})}] = {
		kind = int(max(Effect_Kind)) + 1,
	}
	key := effect_key(.Frees, seen)
	if key not_in f.state.facts {
		f.state.facts[key] = {
			kind = int(Effect_Kind.Frees),
		}
	}
}

// --- at the call ---

// The caller's name for the place of an effect.
place_at_call :: proc(
	c: ^Check,
	call: ^ast.Call_Expr,
	effect: Effect,
	callee: i32,
) -> (
	place: Place,
	ok: bool,
) {
	path, translated := indexes_at_call(c, call, effect.place.path, callee)
	if !translated {
		return
	}
	if effect.param < 0 {
		return {effect.place.entity, path}, true
	}
	arg := argument_at(c, call, effect.param, callee) or_return
	expr := ast.unparen_expr(arg)
	if unary, is_unary := expr.derived.(^ast.Unary_Expr); is_unary && unary.op.kind == .And {
		if path == "" && effect.kind == .Frees {
			return // a pointer to a variable, which nobody can free
		}
		expr = unary.expr
		path = strings.trim_prefix(path, "^")
	}
	place = place_of(c, expr) or_return
	if path == "." && expr != ast.unparen_expr(arg) {
		path = "" // everything behind `&x` is `x`
	}
	place.path = strings.concatenate({place.path, path})
	return place, true
}

// The argument given for a parameter, by position or by name. None for -1, which stands for a global variable.
argument_at :: proc(
	c: ^Check,
	call: ^ast.Call_Expr,
	param: int,
	callee: i32,
) -> (
	arg: ^ast.Expr,
	ok: bool,
) {
	if param < 0 {
		return
	}
	home := home_of(c, callee) or_return
	names: [dynamic]string
	for field in home.lit.type.params.list {
		if field.type != nil {
			if _, is_variadic := field.type.derived.(^ast.Ellipsis);
			   is_variadic && len(names) <= param {
				return
			}
		}
		for name in field.names {
			append(&names, text_of(home.c, name))
		}
	}
	for given, i in call.args {
		if field, is_field := given.derived.(^ast.Field_Value); is_field {
			if param < len(names) && text_of(c, field.field) == names[param] {
				return field.value, true
			}
		} else if i == param {
			return given, true
		}
	}
	return
}

// The effects of a call on its caller. None for a call this does not understand.
call_effects :: proc(
	c: ^Check,
	call: ^ast.Call_Expr,
) -> (
	effects: []Effect,
	callee: Callee,
	ok: bool,
) {
	callee = callee_of(c, call) or_return
	if callee.pkg == "runtime" || is_method_call(call) {
		return
	}
	found := effects_of(c, callee.entity)
	return found.list, callee, !found.unknown
}
