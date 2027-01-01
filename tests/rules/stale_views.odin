package stale_views

import "core:fmt"
import "core:strings"

Mesh :: struct {
	verts: []f32,
}

slice_deferred :: proc() -> []int {
	xs: [dynamic]int
	defer delete(xs)
	append(&xs, 1)
	return xs[:] // want
}

builder_deferred :: proc() -> string {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_int(&b, 3)
	return strings.to_string(b) // want
}

builder_plain :: proc() {
	b := strings.builder_make()
	strings.write_int(&b, 3)
	s := strings.to_string(b)
	strings.builder_destroy(&b)
	fmt.println(s) // want
}

builder_grown :: proc() {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	s := strings.to_string(b)
	strings.write_string(&b, "a long text")
	fmt.println(s) // want
}

self_pointing :: proc() {
	Body :: struct {
		hp:     int,
		target: ^Body,
	}
	bodies: [dynamic]Body
	defer delete(bodies)
	append(&bodies, Body{hp = 3}, Body{hp = 4})
	bodies[0].target = &bodies[1]
	append(&bodies, Body{hp = 2})
	bodies[0].target.hp -= 1 // want
}
