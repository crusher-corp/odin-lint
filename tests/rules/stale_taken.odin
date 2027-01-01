package stale_taken

import "core:fmt"
import "core:mem"
import "core:strings"

View :: struct {
	rows: []int,
	top:  int,
}

slice_in_literal :: proc() {
	rows: [dynamic]int
	defer delete(rows)
	append(&rows, 1, 2, 3)
	view := View {
		rows = rows[:],
	}
	for i in 0 ..< 100 {append(&rows, i)}
	view.top = 1
	fmt.println(view.rows[view.top]) // want
}

literal_taken_again :: proc() {
	rows: [dynamic]int
	defer delete(rows)
	append(&rows, 1, 2, 3)
	view := View {
		rows = rows[:],
	}
	append(&rows, 4)
	view = View {
		rows = rows[:],
	}
	fmt.println(view.rows[0], view.top)
}

other_field :: proc() {
	rows: [dynamic]int
	defer delete(rows)
	view := View {
		rows = rows[:],
	}
	append(&rows, 4)
	fmt.println(view.top)
}

label :: proc(n: int) -> string {return fmt.tprintf("item %d", n)}

temp_deleted :: proc() {
	s := label(3)
	fmt.println(s)
	delete(s) // want
}

temp_deleted_direct :: proc() {
	s := fmt.tprint(3)
	defer delete(s) // want
	fmt.println(s)
}

arena_deleted :: proc(arena: ^mem.Arena) {
	s := strings.clone("x", mem.arena_allocator(arena))
	fmt.println(s)
	delete(s) // want
}

right_allocator :: proc() {
	s := strings.clone("x", context.temp_allocator)
	delete(s, context.temp_allocator)
	t := strings.clone("x")
	delete(t)
	list := make([dynamic]int, context.temp_allocator)
	append(&list, 1)
	delete(list)
}

temp_is_default :: proc() {
	context.allocator = context.temp_allocator
	s := fmt.tprint(3)
	delete(s)
}

map_grown :: proc(links: ^map[int]int) {
	for from, to in links {
		if to not_in links {links[to] = from} // want
	}
	for from, to in links {
		map_insert(links, to, from) // want
	}
}

map_same_keys :: proc(links: map[int]int, other: ^map[int]int) {
	links := links
	for from in links {links[from] = 1}
	for from, to in links {other[to] = from}
	for from, to in links {
		if to in links {links[to] = from}
	}
	for from, to in links {
		if to == 7 {
			links[to + 1] = from
			break
		}
	}
}
