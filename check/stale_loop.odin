/*
Part of `stale`: a loop that changes the list it walks. Odin reads the length again on every turn, in
`for x in list` and in `for i in 0 ..< len(list)` alike.

- Grown on every turn: the loop never ends. Growth on some turns only is a work list, which is fine.
- The element at the loop's own index, or the first one, removed, and the loop goes on: another element moved into
  the gap and is skipped. `#reverse` walks the other way and skips nothing. Any other index may lie ahead: not reported.
  Quiet too when the list may be filled again, as in a queue that turns round, or when a way out of the loop follows
  the removal, as in `if found {break}`.
- A new key put in the map that the loop walks: the map may move, and the loop goes on in the old memory. Quiet for the
  loop's own key, for a key that the loop asked for with `in`, and when a way out of the loop follows.
- A loop over a slice of the list, `for x in list[:]`, goes on in the old memory after the list changed.
*/
package odin_lint

import "core:odin/ast"
import "core:strconv"
import "core:strings"

// The loop at offset N keeps its fact under this entity and the path "N", where no call or assignment ends it.
@(private = "file")
LOOP :: i32(-1)

// `from` of a loop's fact is the variable that holds its index, or this.
@(private = "file")
NO_INDEX :: -1

@(private = "file")
loop_key :: proc(loop: ^ast.Range_Stmt) -> Place {
	buf := make([]byte, 20)
	return {LOOP, strconv.write_int(buf, i64(loop.pos.offset), 10)}
}

loop_starts :: proc(f: ^Flow, loop: ^ast.Range_Stmt) {
	if fact, ok := borrow_of(f, loop.expr); ok {
		f.state.facts[loop_key(loop)] = fact
		return
	}
	map_grows(f.c, loop)
	if loop.reverse {
		return
	}
	list, ok := walked_list(f.c, loop.expr)
	if !ok {
		return
	}
	index := i32(NO_INDEX)
	if at := list == ast.unparen_expr(loop.expr) ? 1 : 0; len(loop.vals) > at && loop.vals[at] != nil {
		index = entity_at(f.c, loop.vals[at].pos.offset)
	}
	if place, found := place_of(f.c, list); found {
		f.state.facts[loop_key(loop)] = {
			kind  = int(Stale_Kind.Walked),
			at    = list.pos.offset,
			other = container_of(place),
			from  = int(index),
		}
	}
}

// `list` of `for x in list` and of `for i in 0 ..< len(list)`.
@(private = "file")
walked_list :: proc(c: ^Check, over: ^ast.Expr) -> (list: ^ast.Expr, ok: bool) {
	list = ast.unparen_expr(over)
	if range, is_range := list.derived.(^ast.Binary_Expr); is_range {
		if range.op.kind != .Range_Half && range.op.kind != .Range_Full {
			return
		}
		call := ast.unparen_expr(range.right).derived.(^ast.Call_Expr) or_return
		if text_of(c, call.expr) != "len" || len(call.args) != 1 {
			return
		}
		list = ast.unparen_expr(call.args[0])
	}
	return list, strings.has_prefix(strings.trim_prefix(type_of(c, list), "^"), "[dynamic]")
}

// A built-in changed `list`.
loop_list_changed :: proc(f: ^Flow, call: ^ast.Call_Expr, called: string, list: Place) {
	kind: Stale_Kind
	switch called {
	case "append", "append_elems", "append_nothing", "non_zero_append", "inject_at":
		kind = .Grown
	case "ordered_remove", "unordered_remove", "remove_range", "pop_front", "pop_front_safe":
		kind = .Shrunk
	case "pop", "pop_safe", "clear", "resize", "non_zero_resize", "delete", "shrink":
		kind = .Unsure // where the loop ends now is not known
	case:
		return
	}
	for key, &fact in f.state.facts {
		if key.entity != LOOP || fact.other != list || fact.kind > int(Stale_Kind.Unsure) {
			continue
		}
		if kind == .Shrunk && !leaves_gap_behind(f.c, call, fact.from) {
			continue
		}
		if kind == .Unsure || (kind == .Grown && fact.kind == int(Stale_Kind.Shrunk)) {
			fact.kind = int(Stale_Kind.Unsure)
		} else if kind == .Grown && call.ellipsis.kind == .Ellipsis {
			continue // `..more` may be empty
		} else if fact.kind != int(Stale_Kind.Unsure) && fact.kind != int(Stale_Kind.Shrunk) {
			fact = {kind = int(kind), at = call.pos.offset, other = list, from = fact.from}
		}
	}
}

// Whether a removal takes the element the loop is at, or the first one.
@(private = "file")
leaves_gap_behind :: proc(c: ^Check, call: ^ast.Call_Expr, index: int) -> bool {
	if len(call.args) < 2 {
		return true // pop_front
	}
	place, ok := place_of(c, call.args[1])
	if ok {
		return place.path == "" && index != NO_INDEX && int(place.entity) == index
	}
	return text_of(c, call.args[1]) == "0"
}

// A procedure that gets the list, or can reach it because it is global, may undo the change.
loop_list_passed :: proc(f: ^Flow, call: ^ast.Call_Expr) {
	for key, &fact in f.state.facts {
		if key.entity != LOOP || !is_length_change(fact) {
			continue
		}
		if e, known := entity(f.c, fact.other.entity); known && e.pkg != "" {
			fact.kind = int(Stale_Kind.Unsure)
		}
	}
	for arg in call.args {
		place := argument_place(f.c, arg) or_continue
		for key, &fact in f.state.facts {
			if key.entity == LOOP && is_length_change(fact) && is_within(fact.other, place) {
				fact.kind = int(Stale_Kind.Unsure)
			}
		}
	}
}

@(private = "file")
is_length_change :: proc(fact: Fact) -> bool {
	return fact.kind == int(Stale_Kind.Grown) || fact.kind == int(Stale_Kind.Shrunk)
}

// The body ran and the loop takes its next turn.
loop_goes_on :: proc(f: ^Flow, loop: ^ast.Range_Stmt) {
	fact, ok := f.state.facts[loop_key(loop)]
	if !ok {
		return
	}
	list := place_name(f.c, fact.other)
	cause := cause_text(f.c, fact.at)
	line := loop.pos.line
	#partial switch Stale_Kind(fact.kind) {
	case .Grown:
		if !fact.maybe && !can_leave(f.c, loop.body, 0) {
			report(
				f.c,
				pos_at(f.c, fact.at),
				"`%s` runs on every turn of the loop over `%s` on line %d, so the loop never ends: take the length before the loop",
				cause,
				list,
				line,
			)
		}
	case .Shrunk:
		if !can_leave(f.c, loop.body, fact.at) {
			report(
				f.c,
				pos_at(f.c, fact.at),
				"`%s` moves another element of `%s` into the gap, and the loop on line %d goes on past it: walk the list with `#reverse`",
				cause,
				list,
				line,
			)
		}
	case .Moved:
		report(
			f.c,
			pos_at(f.c, fact.at),
			"`%s` changes `%s` while the loop on line %d still walks a slice of it, in the old memory: walk a copy",
			cause,
			list,
			line,
		)
	}
}

// Whether anything in a loop's body behind the offset `after` can leave the loop. One that only leaves a loop or switch inside it counts too.
can_leave :: proc(c: ^Check, body: ^ast.Stmt, after: int) -> bool {
	Search :: struct {
		c:     ^Check,
		after: int,
		found: bool,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		search := (^Search)(v.data)
		if node.end.offset <= search.after {
			return nil
		}
		#partial switch n in node.derived {
		case ^ast.Proc_Lit:
			return nil
		case ^ast.Return_Stmt, ^ast.Or_Return_Expr:
			search.found = true
		case ^ast.Branch_Stmt:
			search.found ||= n.tok.kind != .Fallthrough && (n.tok.kind == .Break || n.label != nil)
		case ^ast.Or_Branch_Expr:
			search.found ||= n.token.kind == .Or_Break || n.label != nil
		case ^ast.Call_Expr:
			callee, known := callee_of(search.c, n)
			search.found ||= known && never_returns(search.c, callee)
		}
		return search.found ? nil : v
	}
	search := Search{c, after, false}
	v := ast.Visitor{visit, &search}
	ast.walk(&v, body)
	return search.found
}

// `m[key] = value` in `for k, v in m`.
@(private = "file")
map_grows :: proc(c: ^Check, loop: ^ast.Range_Stmt) {
	Search :: struct {
		c:    ^Check,
		loop: ^ast.Range_Stmt,
		over: Place,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		s := (^Search)(v.data)
		#partial switch n in node.derived {
		case ^ast.Proc_Lit:
			return nil
		case ^ast.Assign_Stmt:
			for target in n.lhs {
				if index, ok := ast.unparen_expr(target).derived.(^ast.Index_Expr); ok {
					map_put(s.c, s.loop, s.over, index.expr, index.index)
				}
			}
		case ^ast.Call_Expr:
			callee := callee_of(s.c, n) or_break
			switch callee.called {
			case "map_insert", "map_upsert", "map_entry":
				if callee.pkg == "runtime" && len(n.args) >= 2 {
					map_put(s.c, s.loop, s.over, n.args[0], n.args[1])
				}
			}
		}
		return v
	}
	if !strings.has_prefix(strings.trim_prefix(type_of(c, loop.expr), "^"), "map[") {
		return
	}
	over, ok := argument_place(c, loop.expr)
	if !ok {
		return
	}
	search := Search{c, loop, over}
	v := ast.Visitor{visit, &search}
	ast.walk(&v, loop.body)
}

@(private = "file")
map_put :: proc(c: ^Check, loop: ^ast.Range_Stmt, over: Place, target, key: ^ast.Expr) {
	place, ok := argument_place(c, target)
	if !ok || place != over || can_leave(c, loop.body, target.pos.offset) {
		return
	}
	written := text_of(c, key)
	if len(loop.vals) > 0 && loop.vals[0] != nil && written == text_of(c, loop.vals[0]) {
		return
	}
	asked := strings.concatenate({written, " in ", text_of(c, loop.expr)}, context.temp_allocator)
	if strings.contains(text_of(c, loop.body), asked) {
		return
	}
	report(
		c,
		target.pos,
		"a new key in `%s` may move the map while the loop on line %d walks it, in the old memory: gather the new keys and put them in after the loop",
		text_of(c, loop.expr),
		loop.pos.line,
	)
}
