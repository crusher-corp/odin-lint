package nil_cases

import "core:fmt"

Item :: struct {
	id:   int,
	next: ^Item,
	tags: [4]int,
}

find :: proc(items: []Item, id: int) -> ^Item {
	for &item in items {
		if item.id == id {
			return &item
		}
	}
	return nil
}

first_free :: proc(items: []Item) -> (item: ^Item) {
	for &it in items {
		if it.id == 0 {
			return &it
		}
	}
	return nil
}

// Nil only for a nil argument.
last :: proc(item: ^Item) -> ^Item {
	if item == nil {
		return nil
	}
	return item.next == nil ? item : last(item.next)
}

last_of_many :: proc(item: ^Item, limit: int) -> ^Item {
	if limit == 0 || item == nil {
		return nil
	}
	return item
}

// Nil only when the allocator fails.
create :: proc($T: typeid) -> ^T {
	made, err := new(T)
	if err != nil {
		return nil
	}
	return made
}

lookup :: proc(items: []Item, id: int) -> (^Item, bool) {
	item := find(items, id)
	return item, item != nil
}

field :: proc(items: []Item) -> int {
	item := find(items, 3)
	return item.id // want
}

field_set :: proc(items: []Item) {
	item := first_free(items)
	item.id = 3 // want
}

direct :: proc(items: []Item) -> int {
	return find(items, 3).id // want
}

whole :: proc(items: []Item) -> Item {
	return find(items, 3)^ // want
}

element :: proc(items: []Item) -> int {
	item := find(items, 3)
	return item.tags[1] // want
}

in_condition :: proc(items: []Item) -> bool {
	item := find(items, 3)
	return item.id == 3 && item != nil // want
}

one_path :: proc(items: []Item, id: int) -> int {
	item := find(items, id)
	if id > 4 {
		if item == nil {
			return 0
		}
	}
	return item.id // want
}

several_reasons :: proc(items: []Item) -> int {
	item := last_of_many(&items[0], len(items))
	return item.id // want
}

in_map :: proc(ages: map[string]Item) -> int {
	ages := ages
	item := &ages["bo"]
	return item.id // want
}

in_map_passed :: proc(ages: ^map[string]int) {
	age := &ages["bo"]
	age^ += 1 // want
}

checked :: proc(items: []Item) -> int {
	item := find(items, 3)
	if item == nil {
		return 0
	}
	return item.id
}

checked_inside :: proc(items: []Item) -> int {
	if item := find(items, 3); item != nil {
		return item.id
	}
	return 0
}

checked_first :: proc(items: []Item) -> bool {
	item := find(items, 3)
	return item != nil && item.id == 3
}

asserted :: proc(items: []Item) -> int {
	item := find(items, 3)
	assert(item != nil)
	return item.id
}

looped :: proc(items: []Item) {
	for item := find(items, 3); item != nil; item = find(items, item.id + 1) {
		item.tags[0] += 1
	}
}

with_flag :: proc(items: []Item) -> int {
	item, ok := lookup(items, 3)
	return ok ? item.id : 0
}

passed_on :: proc(items: []Item) {
	item := find(items, 3)
	fmt.println(item)
}

given_another :: proc(items: []Item) -> int {
	item := find(items, 3)
	item = &items[0]
	return item.id
}

through :: proc(items: []Item) -> int {
	return last(&items[0]).id
}

created :: proc() -> int {
	item := create(Item)
	defer free(item)
	return item.id
}

map_checked :: proc(ages: ^map[string]int) {
	if "bo" in ages {
		age := &ages["bo"]
		age^ += 1
	}
}

map_filled :: proc(ages: ^map[string]int) {
	ages["bo"] = 1
	age := &ages["bo"]
	age^ += 1
}

map_looped :: proc(ages: ^map[string]int) {
	for name in ages {
		age := &ages[name]
		age^ += 1
	}
}

map_flag :: proc(ages: ^map[string]int) {
	age, ok := &ages["bo"]
	if ok {
		age^ += 1
	}
}

of_array :: proc(items: []Item) -> int {
	item := &items[2]
	return item.id
}

accepted :: proc(items: []Item) -> int {
	item := find(items, 3)
	// lint:ignore nil: 3 is always there
	return item.id
}

// --- nil that comes through other procedures ---

World :: struct {
	items:  []Item,
	player: ^Item,
	target: ^Item,
	count:  int,
}

Anchor :: struct {
	on:   bool,
	item: ^Item,
}

find_three :: proc(items: []Item) -> ^Item {
	return find(items, 3)
}

find_lowest :: proc(items: []Item) -> ^Item {
	best: ^Item
	for &item in items {
		if best == nil || item.id < best.id {
			best = &item
		}
	}
	return best
}

pick :: proc(items: []Item, on: bool) -> ^Item {
	return on ? &items[0] : nil
}

find_checked :: proc(items: []Item) -> ^Item {
	item := find(items, 3)
	if item == nil {
		return &items[0]
	}
	return item
}

bump :: proc(item: ^Item) {
	item.id += 1
}

bump_if_any :: proc(item: ^Item) {
	if item != nil {
		item.id += 1
	}
}

bump_or_leave :: proc(item: ^Item) {
	if item == nil {
		return
	}
	item.id += 1
}

bump_next :: proc(item: ^Item) {
	item.next.id += 1
}

set_up :: proc(w: ^World) {
	w.player = &w.items[0]
}

followed_two_calls :: proc(items: []Item) -> int {
	return find_three(items).id // want
}

kept_two_calls :: proc(items: []Item) -> int {
	item := find_three(items)
	return item.id // want
}

lowest_of_none :: proc(items: []Item) -> int {
	return find_lowest(items).id // want
}

picked :: proc(items: []Item) -> int {
	return pick(items, false).id // want
}

given_to_user :: proc(items: []Item) {
	bump(find(items, 3)) // want
	item := find(items, 4)
	bump(item) // want
	bump(nil) // want
}

or_else_nil :: proc(items: []Item) -> int {
	item := lookup(items, 3) or_else nil
	return item.id // want
}

never_set :: proc() -> int {
	item: ^Item
	return item.id // want
}

field_never_set :: proc() -> int {
	w: World
	return w.player.id // want
}

field_left_out :: proc() -> int {
	w := World {
		count = 1,
	}
	return w.player.id // want
}

field_given_nil :: proc() {
	item := Item{1, nil, {}}
	bump_next(&item) // want
}

// Not bugs.

checked_by_callee :: proc(items: []Item) -> int {
	bump_if_any(find(items, 3))
	bump_or_leave(find(items, 3))
	bump_if_any(nil)
	return find_checked(items).id
}

set_by_branches :: proc(items: []Item, on: bool) -> int {
	item: ^Item
	if on {
		item = &items[0]
	} else {
		item = &items[1]
	}
	return item.id
}

set_when_flagged :: proc(items: []Item, on: bool) -> int {
	item: ^Item
	if on {
		item = &items[0]
	}
	if on {
		return item.id
	}
	return 0
}

set_last_turn :: proc(items: []Item) {
	before: ^Item
	for &item, i in items {
		if i > 0 {
			before.next = &item
		}
		before = &item
	}
}

set_through_address :: proc(items: []Item) -> int {
	w: World
	w.items = items
	set_up(&w)
	item: ^Item
	place := &item
	place^ = &items[0]
	return w.player.id + item.id
}

set_by_field :: proc(items: []Item) -> int {
	w := World {
		items  = items,
		player = &items[0],
	}
	w.target = w.player
	a := Anchor{true, &items[0]}
	a.item.id = 2
	bump(w.target)
	return w.target.id + w.player.id
}

set_by_bare_name :: proc(items: []Item) -> int {
	using w: World
	player = &items[0]
	return w.player.id
}

set_later :: proc(items: []Item) -> int {
	w: World
	size := size_of(w.player^)
	w = World {
		player = &items[0],
	}
	return w.player.id + size
}

kept_between_calls :: proc(items: []Item) -> int {
	@(static) kept: ^Item
	if kept != nil {
		return kept.id
	}
	kept = &items[0]
	return 0
}

guarded_in_second_half :: proc(items: []Item, on: bool) -> int {
	item := find(items, 3)
	if on || item == nil {
		return 0
	}
	return item.id
}

guarded_after_not :: proc(items: []Item, on: bool) -> int {
	item := find(items, 3)
	if !(on && item != nil) {
		return 0
	}
	return item.id
}

guarded_by_choice :: proc(items: []Item, on: bool) -> int {
	item := find(items, 3)
	return on && item != nil ? item.id : 0
}

guarded_by_loop :: proc(items: []Item, on: bool) -> (sum: int) {
	item := find(items, 3)
	for on && item != nil {
		sum += item.id
		item = find(items, sum)
	}
	return
}

guarded_on_one_side :: proc(items: []Item, on: bool) -> int {
	item := find(items, 3)
	if on && item == nil {
		return 0
	}
	return item.id // want
}

sum_of :: proc(items: []Item) -> int {
	return items[0].id
}

empty_slice_given :: proc() -> int {
	return sum_of(nil)
}
