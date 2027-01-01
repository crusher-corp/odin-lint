package stale_kept

import "core:fmt"
import "core:mem"
import "core:strings"

Player :: struct {
	name: string,
	tags: [dynamic]string,
	id:   int,
}

rename :: proc(p: ^Player, id: int) {
	p.name = fmt.tprintf("player %d", id)
}

rename_if :: proc(p: ^Player, id: int) {
	if id > 3 {p.name = fmt.tprintf("player %d", id)}
}

tag :: proc(p: ^Player, id: int) {
	append(&p.tags, fmt.tprintf("tag %d", id))
}

name_third :: proc(p: ^Player) {
	rename(p, 3)
}

load :: proc(p: ^Player, a: mem.Allocator) {
	p.name = strings.clone("x", a)
}

title :: proc(id: int) -> string {
	if id < 0 {return ""}
	return fmt.tprintf("t %d", id)
}

title_of :: proc(id: int) -> string {
	return title(id)
}

either :: proc(id: int) -> string {
	if id < 0 {return "none"}
	return strings.clone("x")
}

name_kept :: proc() {
	p: Player
	rename(&p, 4)
	free_all(context.temp_allocator)
	fmt.println(p.name) // want
}

name_kept_two_calls_down :: proc() {
	p: Player
	name_third(&p)
	free_all(context.temp_allocator)
	fmt.println(p.name) // want
}

tag_kept :: proc() {
	p: Player
	defer delete(p.tags)
	tag(&p, 4)
	free_all(context.temp_allocator)
	fmt.println(p.tags[0]) // want
}

name_from_scratch :: proc() {
	p: Player
	load(&p, context.temp_allocator)
	free_all(context.temp_allocator)
	fmt.println(p.name) // want
}

title_returned :: proc() {
	t := title(3)
	free_all(context.temp_allocator)
	fmt.println(t) // want
}

title_returned_twice :: proc() {
	t := title_of(3)
	free_all(context.temp_allocator)
	fmt.println(t) // want
}

other_field_after :: proc() {
	p: Player
	rename(&p, 4)
	free_all(context.temp_allocator)
	fmt.println(p.id)
}

named_again :: proc() {
	p: Player
	rename(&p, 4)
	free_all(context.temp_allocator)
	rename(&p, 5)
	fmt.println(p.name)
}

name_on_the_heap :: proc() {
	p: Player
	load(&p, context.allocator)
	free_all(context.temp_allocator)
	fmt.println(p.name)
	delete(p.name)
}

perhaps_a_literal :: proc() {
	t := either(3)
	free_all(context.temp_allocator)
	fmt.println(t)
}

read_before_release :: proc() {
	p: Player
	rename(&p, 4)
	fmt.println(p.name)
	free_all(context.temp_allocator)
}

title_copied :: proc() {
	t := strings.clone(title(3))
	free_all(context.temp_allocator)
	fmt.println(t)
	delete(t)
}
