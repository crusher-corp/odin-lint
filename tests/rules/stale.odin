package stale

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:strings"

Item :: struct {
	hp:   int,
	next: ^Item,
	name: string,
	arr:  [4]int,
}

World :: struct {
	items: [dynamic]Item,
}

use :: proc(p: ^int) {}
show :: proc(s: string) {}
fail :: proc() -> bool {return false}

after_append :: proc(list: ^[dynamic]int) {
	p := &list[0]
	append(list, 1)
	p^ = 2 // want
}

slice_after_append :: proc() {
	list: [dynamic]int
	s := list[:]
	append(&list, 1)
	s[0] = 2 // want
}

loop_reference :: proc(w: ^World) {
	for &x in w.items {
		append(&w.items, Item{}) // want
		x.hp = 1 // want
	}
}

loop_removed :: proc(w: ^World) {
	for &x, i in w.items {
		unordered_remove(&w.items, i) // want
		x.hp += 1 // want
	}
}

field_pointer :: proc(w: ^World) {
	hp := &w.items[0].arr[1]
	ordered_remove(&w.items, 0)
	use(hp) // want
}

copied :: proc(w: ^World) {
	p := &w.items[0]
	q := p
	resize(&w.items, 10)
	q.hp = 1 // want
}

found_in_loop :: proc(w: ^World) {
	found: ^Item
	for &x in w.items {
		if x.hp == 0 {
			found = &x
			break
		}
	}
	inject_at(&w.items, 0, Item{})
	found.hp = 1 // want
}

on_one_path :: proc(list: ^[dynamic]int) {
	p := &list[0]
	if fail() {
		clear(list)
	}
	use(p) // want
}

popped_top :: proc(list: ^[dynamic]int) {
	top := &list[len(list) - 1]
	pop(list)
	use(top) // want
}

map_inserted :: proc(m: ^map[string]int) {
	p := &m["a"]
	m["b"] = 1
	p^ = 2 // want
}

map_deleted :: proc(m: map[string]int) {
	m := m
	p := &m["a"] or_else nil
	delete_key(&m, "b")
	use(p) // want
}

map_loop :: proc(m: ^map[string]int) {
	for _, &v in m {
		m["new"] = 1 // want
		use(&v) // want
	}
}

entry :: proc(m: ^map[string]int) {
	_, value, _, _ := map_entry(m, "a")
	map_insert(m, "b", 2)
	use(value) // want
}

temp_print :: proc() {
	s := fmt.tprintf("%d", 1)
	free_all(context.temp_allocator)
	show(s) // want
}

temp_clone :: proc(name: string) {
	s := strings.clone(name, context.temp_allocator)
	t := s
	free_all(context.temp_allocator)
	show(t) // want
}

temp_list :: proc() {
	list := make([dynamic]int, context.temp_allocator)
	p := new(int, context.temp_allocator)
	free_all(context.temp_allocator)
	append(&list, 1) // want
	use(p) // want
}

temp_returned :: proc() -> string {
	defer free_all(context.temp_allocator)
	return fmt.tprint("x") // want
}

temp_guarded :: proc(name: string) -> string {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	s := strings.to_upper(name, context.temp_allocator)
	return s // want
}

loop_written :: proc(xs: ^[dynamic]int) {
	for &x in xs {
		if x == 0 {
			append(xs, 1)
			x = 2 // want
		}
	}
}

loop_grows :: proc(xs: ^[dynamic]int) {
	for x in xs {
		append(xs, x) // want
	}
}

loop_grows_by_index :: proc() {
	xs: [dynamic]int
	for i in 0 ..< len(xs) {
		if i > 3 {
			fmt.println(i)
		}
		append(&xs, i) // want
	}
}

loop_drops_first :: proc(xs: ^[dynamic]int) {
	for x in xs {
		if x > 0 {
			pop_front(xs) // want
		}
	}
	for _ in 0 ..< len(xs) {
		ordered_remove(xs, 0) // want
	}
}

loop_over_slice :: proc(xs: ^[dynamic]int) {
	for x in xs[:] {
		if x > 0 {
			append(xs, x) // want
		}
	}
}

loop_skips :: proc(w: ^World) {
	for item, i in w.items {
		if item.hp <= 0 {
			ordered_remove(&w.items, i) // want
		}
	}
}

loop_skips_by_index :: proc(w: ^World) {
	for i in 0 ..< len(w.items) {
		if w.items[i].hp > 0 {
			continue
		}
		unordered_remove(&w.items, i) // want
		show("gone")
	}
}

spawn_then_write :: proc(w: ^World, item: ^Item) {
	append(&w.items, Item{})
	item.hp = 1
}

handed_element :: proc(w: ^World) {
	spawn_then_write(w, &w.items[0]) // want
}

handed_variable :: proc() {
	w: World
	first := &w.items[0]
	spawn_then_write(&w, first) // want
}

handed_in_loop :: proc(w: ^World) {
	for &item in w.items {
		spawn_then_write(w, &item) // want
	}
}

add_all :: proc(to: ^[dynamic]int, from: []int) {
	for x in from {
		append(to, x)
	}
}

handed_slice :: proc(xs: ^[dynamic]int) {
	add_all(xs, xs[:]) // want
}

pass_on :: proc(w: ^World, item: ^Item) {
	spawn_then_write(w, item) // want
}

handed_twice :: proc(w: ^World) {
	pass_on(w, &w.items[0])
}

all_items: [dynamic]Item

grow_all :: proc(item: ^Item) {
	append(&all_items, Item{})
	item.hp = 1
}

handed_global :: proc() {
	grow_all(&all_items[0]) // want
}

// --- nothing below is wrong ---

ok_loop_left :: proc(w: ^World) -> bool {
	for item, i in w.items {
		if item.hp == 0 {
			unordered_remove(&w.items, i)
			break
		}
		if item.hp == 1 {
			ordered_remove(&w.items, i)
			return true
		}
	}
	return false
}

ok_loop_reverse :: proc(w: ^World) {
	#reverse for item, i in w.items {
		if item.hp == 0 {
			unordered_remove(&w.items, i)
		}
	}
	#reverse for item in w.items {
		append(&w.items, item)
	}
}

ok_work_list :: proc(todo: ^[dynamic]int) {
	for x in todo {
		if x > 0 {
			append(todo, x - 1)
		}
		for y in 0 ..< x {
			append(todo, y)
		}
	}
}

ok_loop_with_end :: proc(todo: ^[dynamic]int) {
	for x in todo {
		append(todo, x + 1)
		if len(todo) > 100 {
			break
		}
	}
}

ok_loop_other_list :: proc(from, to: ^[dynamic]int) {
	for x in from {
		append(to, x)
	}
	for x in from[:] {
		append(to, x)
	}
	n := len(from)
	for i in 0 ..< n {
		append(from, i)
	}
}

ok_loops_nested :: proc(rounds: int, xs: ^[dynamic]int) {
	for _ in 0 ..< rounds {
		for x in xs {
			use(nil)
			_ = x
		}
		append(xs, 1)
		unordered_remove(xs, 0)
	}
}

ok_loop_removes_ahead :: proc(xs: ^[dynamic]int) {
	for x, i in xs {
		for j in i + 1 ..< len(xs) {
			if xs[j] == x {
				ordered_remove(xs, j)
				break
			}
		}
	}
}

ok_loop_adds_maybe_nothing :: proc(xs: ^[dynamic]int, more: []int) {
	for _ in xs {
		append(xs, ..more)
	}
}

ok_loop_trimmed :: proc(w: ^World) {
	for item in w.items {
		append(&w.items, item)
		trim(w)
	}
	for item in all_items {
		append(&all_items, item)
		trim_all()
	}
}

trim :: proc(w: ^World) {
	resize(&w.items, 1)
}

trim_all :: proc() {
	resize(&all_items, 1)
}

ok_loop_emptied :: proc(xs: ^[dynamic]int) {
	for x in xs {
		append(xs, x)
		clear(xs)
	}
}

write_then_spawn :: proc(w: ^World, item: ^Item) {
	item.hp = 1
	append(&w.items, Item{})
}

read_both :: proc(w: ^World, item: ^Item) -> bool {
	return len(w.items) > 0 && item.hp > 0
}

ok_handed :: proc(w, other: ^World) {
	write_then_spawn(w, &w.items[0])
	if read_both(w, &w.items[0]) {
		spawn_then_write(other, &w.items[0])
	}
	item := w.items[0]
	spawn_then_write(w, &item)
}

ok_loop_element_written :: proc(xs: ^[dynamic]int) {
	for &x in xs {
		x = 2
		append(xs, 1)
		break
	}
}

ok_taken_again :: proc(list: ^[dynamic]int) {
	p := &list[0]
	p^ = 1
	append(list, 1)
	p = &list[0]
	p^ = 2
}

ok_other_array :: proc(a, b: ^[dynamic]int) {
	p := &a[0]
	append(b, 1)
	p^ = 1
}

ok_value_copy :: proc(w: ^World) {
	x := w.items[0]
	next := w.items[0].next
	append(&w.items, Item{})
	x.hp = 1
	next.hp = 1
}

ok_reserved :: proc() {
	list: [dynamic]int
	reserve(&list, 10)
	append(&list, 0)
	p := &list[0]
	append(&list, 1)
	p^ = 1
}

ok_made_with_room :: proc() {
	list := make([dynamic]int, 0, 16)
	append(&list, 0)
	s := list[:]
	append(&list, 1)
	s[0] = 1
}

ok_fixed_and_plain :: proc(s: []int) {
	fixed: [4]int
	list: [dynamic]int
	p, q := &fixed[0], &s[0]
	append(&list, 1)
	p^ = 1
	q^ = 1
}

ok_pop_other :: proc(list: ^[dynamic]int) {
	p := &list[0]
	pop(list)
	p^ = 1
}

ok_remove_then_leave :: proc(w: ^World) {
	#reverse for &x, i in w.items {
		if x.hp == 0 {
			unordered_remove(&w.items, i)
			continue
		}
		x.hp -= 1
	}
}

ok_append_and_return :: proc(w: ^World) {
	p := &w.items[0]
	if fail() {
		append(&w.items, Item{})
		return
	}
	p.hp = 1
}

ok_copied_element :: proc(lists: ^[dynamic][]int) {
	first: []int
	for &x in lists {
		first = x
		break
	}
	append(lists, nil)
	first[0] = 1
}

ok_replaced :: proc(w: ^World) {
	p := &w.items[0]
	w.items = {}
	append(&w.items, Item{})
	p.hp = 1
}

ok_same_key :: proc(m: ^map[string]int) {
	p := &m["a"]
	m["a"] = 3
	p^ = 1
}

ok_get_or_insert :: proc(m: ^map[string]int, key: string) {
	p := &m[key]
	if p == nil {
		m[key] = 1
		p = &m[key]
	}
	p^ += 1
}

ok_temp_each_time :: proc() {
	for i in 0 ..< 3 {
		s := fmt.tprint(i)
		show(s)
		free_all(context.temp_allocator)
	}
}

ok_temp_copied_out :: proc() -> string {
	defer free_all(context.temp_allocator)
	s := fmt.tprint("x")
	n := len(s)
	_ = n
	return strings.clone(s)
}

ok_temp_for_caller :: proc(name: string) -> string {
	return strings.clone(name, context.temp_allocator)
}

ok_heap_after_free_all :: proc() {
	s := fmt.aprint("x")
	free_all(context.temp_allocator)
	show(s)
}

// --- regions: memory released all at once ---

Doc :: struct {
	arena: virtual.Arena,
	names: [dynamic]string,
	title: string,
}

last_title: string

arena_used_after_destroy :: proc() {
	arena: virtual.Arena
	list := make([]int, 4, virtual.arena_allocator(&arena))
	virtual.arena_destroy(&arena)
	list[0] = 1 // want
}

arena_named_allocator :: proc() {
	arena: virtual.Arena
	alloc := virtual.arena_allocator(&arena)
	item := new(Item, alloc)
	free_all(alloc)
	item.hp = 1 // want
}

arena_part_of_slice :: proc() {
	arena: virtual.Arena
	alloc := virtual.arena_allocator(&arena)
	list := make([]int, 4, alloc)
	first := &list[0]
	tail := list[1:]
	virtual.arena_free_all(&arena)
	first^ = 1 // want
	tail[0] = 1 // want
}

arena_through_context :: proc() {
	arena: mem.Arena
	context.allocator = mem.arena_allocator(&arena)
	s := strings.clone("x")
	mem.arena_free_all(&arena)
	show(s) // want
}

arena_own_new :: proc() {
	arena: virtual.Arena
	item, err := virtual.new(&arena, Item)
	if err != nil {
		return
	}
	virtual.arena_destroy(&arena)
	item.hp = 1 // want
}

arena_returned :: proc(name: string) -> string {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	return strings.clone(name, virtual.arena_allocator(&arena)) // want
}

arena_returned_variable :: proc() -> []int {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	list := make([]int, 4, virtual.arena_allocator(&arena))
	return list[:2] // want
}

arena_returned_in_list :: proc(name: string) -> [dynamic]string {
	arena: virtual.Arena
	alloc := virtual.arena_allocator(&arena)
	defer free_all(alloc)
	out: [dynamic]string
	append(&out, strings.clone(name, alloc))
	return out // want
}

arena_returned_in_struct :: proc(name: string) -> Item {
	arena: virtual.Arena
	alloc := virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	item: Item
	item.name = strings.clone(name, alloc)
	return item // want
}

arena_returned_from_builder :: proc() -> string {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	b := strings.builder_make(virtual.arena_allocator(&arena))
	strings.write_string(&b, "x")
	s := strings.to_string(b)
	return s // want
}

arena_left_in_parameter :: proc(doc: ^Doc, name: string) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	doc.title = strings.clone(name, virtual.arena_allocator(&arena)) // want
}

arena_left_in_list :: proc(doc: ^Doc, name: string) {
	arena: virtual.Arena
	alloc := virtual.arena_allocator(&arena)
	append(&doc.names, strings.clone(name, alloc)) // want
	virtual.arena_destroy(&arena)
}

arena_left_in_global :: proc(name: string) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	last_title = strings.clone(name, virtual.arena_allocator(&arena)) // want
}

temp_left_in_global :: proc(n: int) {
	last_title = fmt.tprint(n) // want
	free_all(context.temp_allocator)
}

arena_mark_used_after_end :: proc() {
	arena: virtual.Arena
	alloc := virtual.arena_allocator(&arena)
	temp := virtual.arena_temp_begin(&arena)
	list := make([]int, 4, alloc)
	virtual.arena_temp_end(temp)
	list[0] = 1 // want
	virtual.arena_destroy(&arena)
}

parameter_allocator_used_after :: proc(allocator: mem.Allocator) {
	list := make([]int, 4, allocator)
	free_all(allocator)
	list[0] = 1 // want
}

parsed :: proc(text: string, allocator := context.allocator) -> []string {
	return strings.split(text, ",", allocator)
}

arena_through_own_procedure :: proc(text: string) -> []string {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	parts := parsed(text, virtual.arena_allocator(&arena))
	return parts // want
}

ok_arena_used_before :: proc() {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	list := make([]int, 4, virtual.arena_allocator(&arena))
	list[0] = 1
}

ok_arena_copied_out :: proc(name: string) -> (out: string) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	inner := strings.clone(name, virtual.arena_allocator(&arena))
	out = strings.clone(inner)
	return out
}

ok_arena_number_out :: proc() -> int {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	list := make([]int, 4, virtual.arena_allocator(&arena))
	return list[0] + len(list)
}

ok_arena_each_round :: proc() {
	arena: virtual.Arena
	alloc := virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	for i in 0 ..< 4 {
		list := make([]int, i, alloc)
		list[0] = 1
		free_all(alloc)
	}
}

ok_arena_refilled :: proc(doc: ^Doc) {
	alloc := virtual.arena_allocator(&doc.arena)
	doc.title = strings.clone("a", alloc)
	free_all(alloc)
	doc.title = strings.clone("b", alloc)
}

ok_arena_reset_by_owner :: proc(doc: ^Doc) {
	doc.title = strings.clone("a", virtual.arena_allocator(&doc.arena))
	virtual.arena_free_all(&doc.arena)
}

ok_arena_moves_with_result :: proc(name: string) -> (doc: Doc, ok: bool) {
	alloc := virtual.arena_allocator(&doc.arena)
	defer if !ok {
		virtual.arena_destroy(&doc.arena)
	}
	doc.title = strings.clone(name, alloc)
	return doc, true
}

ok_other_arena :: proc() {
	first, second: virtual.Arena
	list := make([]int, 4, virtual.arena_allocator(&first))
	virtual.arena_destroy(&second)
	list[0] = 1
	virtual.arena_destroy(&first)
}

ok_context_set_in_block :: proc() {
	arena: virtual.Arena
	{
		context.allocator = virtual.arena_allocator(&arena)
		show(strings.clone("x"))
	}
	s := strings.clone("y")
	virtual.arena_destroy(&arena)
	show(s)
	delete(s)
}

ok_before_mark :: proc() {
	arena: virtual.Arena
	alloc := virtual.arena_allocator(&arena)
	list := make([]int, 4, alloc)
	temp := virtual.arena_temp_begin(&arena)
	show(strings.clone("x", alloc))
	virtual.arena_temp_end(temp)
	list[0] = 1
	virtual.arena_destroy(&arena)
}

ok_list_cleared :: proc(doc: ^Doc, name: string) {
	arena: virtual.Arena
	append(&doc.names, strings.clone(name, virtual.arena_allocator(&arena)))
	clear(&doc.names)
	virtual.arena_destroy(&arena)
}

// The way out comes before the removal, so the loop goes on after it.
loop_leaves_too_early :: proc(xs: ^[dynamic]int, want: int) {
	for x, i in xs {
		if x < 0 {
			break
		}
		if x == want {
			ordered_remove(xs, i) // want
		}
	}
}

loop_grows_twice :: proc(xs: ^[dynamic]int, more: []int) {
	for x in xs {
		append(xs, x) // want
		append(xs, ..more)
	}
}

ok_remove_then_flag :: proc(xs: ^[dynamic]int, want: int) -> bool {
	found := false
	for x, i in xs {
		if x == want {
			ordered_remove(xs, i)
			found = true
		}
		if found {
			break
		}
	}
	return found
}

ok_queue_turns :: proc(queue: ^[dynamic]int) -> (sum: int) {
	for _ in 0 ..< len(queue) {
		x := pop_front(queue)
		sum += x
		append(queue, x)
	}
	return
}

ok_replace_here :: proc(xs: ^[dynamic]int) {
	for x, i in xs {
		if x < 0 {
			ordered_remove(xs, i)
			inject_at(xs, i, -x)
		}
	}
}

ok_queue_refilled_by_call :: proc(queue: ^[dynamic]int) {
	for _ in 0 ..< len(queue) {
		x := pop_front(queue)
		put_back(queue, x)
	}
}

put_back :: proc(queue: ^[dynamic]int, x: int) {
	append(queue, x)
}

// --- what a called procedure moves, releases or returns ---

Foe :: struct {
	id, hp: int,
}

Arena_World :: struct {
	foes:  [dynamic]Foe,
	names: map[int]Foe,
	count: int,
	fixed: [8]Foe,
}

add_foe :: proc(w: ^Arena_World) {
	append(&w.foes, Foe{})
}

add_foe_twice_removed :: proc(w: ^Arena_World, on: bool) {
	if on {
		add_foe(w)
	}
}

count_up :: proc(w: ^Arena_World) {
	w.count += 1
}

name_foe :: proc(w: ^Arena_World, id: int) {
	w.names[id] = {}
}

pop_foe :: proc(list: ^[dynamic]Foe) {
	pop(list)
}

temp_end :: proc() {
	free_all(context.temp_allocator)
}

temp_end_sometimes :: proc(on: bool) {
	if on {
		free_all(context.temp_allocator)
	}
}

find_foe :: proc(w: ^Arena_World, id: int) -> (foe: ^Foe, ok: bool) {
	for &f in w.foes {
		if f.id == id {
			return &f, true
		}
	}
	return nil, false
}

find_fixed :: proc(w: ^Arena_World, id: int) -> ^Foe {
	return &w.fixed[id]
}

foe_copy :: proc(w: ^Arena_World, id: int) -> ^Foe {
	return new_clone(w.foes[id])
}

grown_by_call :: proc(w: ^Arena_World) {
	foe := &w.foes[0]
	add_foe(w)
	foe.hp = 1 // want
}

grown_two_calls_down :: proc(w: ^Arena_World) {
	foe := &w.foes[0]
	add_foe_twice_removed(w, true)
	foe.hp = 1 // want
}

map_grown_by_call :: proc(w: ^Arena_World) {
	foe := &w.names[0]
	name_foe(w, 3)
	foe.hp = 1 // want
}

temp_released_by_call :: proc() -> int {
	list := make([]int, 4, context.temp_allocator)
	temp_end()
	return list[0] // want
}

found_then_grown :: proc(w: ^Arena_World) {
	foe, ok := find_foe(w, 3)
	append(&w.foes, Foe{})
	if ok {
		foe.hp = 1 // want
	}
}

// Not bugs.

other_call :: proc(w: ^Arena_World) {
	foe := &w.foes[0]
	count_up(w)
	foe.hp = 1
}

other_list :: proc(w, v: ^Arena_World) {
	foe := &w.foes[0]
	add_foe(v)
	name_foe(w, 1)
	foe.hp = 1
}

room_kept :: proc(w: ^Arena_World) {
	reserve(&w.foes, len(w.foes) + 1)
	foe := &w.foes[0]
	add_foe(w)
	foe.hp = 1
}

popped_by_call :: proc(w: ^Arena_World) {
	foe := &w.foes[0]
	pop_foe(&w.foes)
	foe.hp = 1
}

temp_perhaps_released :: proc() -> int {
	list := make([]int, 4, context.temp_allocator)
	temp_end_sometimes(false)
	return list[0]
}

taken_again :: proc(w: ^Arena_World) {
	foe := find_foe(w, 3) or_else nil
	add_foe(w)
	foe = find_foe(w, 3) or_else nil
	foe.hp = 1
}

found_elsewhere :: proc(w: ^Arena_World) {
	fixed := find_fixed(w, 3)
	copied := foe_copy(w, 3)
	add_foe(w)
	fixed.hp = 1
	copied.hp = 1
	free(copied)
}
