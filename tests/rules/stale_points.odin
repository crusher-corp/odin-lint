package stale_points

import "core:fmt"

Body :: struct {
	hp:     int,
	target: ^Body,
}

Job :: struct {
	body: ^Body,
	n:    int,
}

target_in_grown_list :: proc() {
	bodies: [dynamic]Body
	defer delete(bodies)
	append(&bodies, Body{hp = 3}, Body{hp = 4})
	bodies[0].target = &bodies[1]
	for i in 0 ..< 20 {append(&bodies, Body{hp = i})}
	bodies[0].target.hp -= 1 // want
}

field_into_grown_list :: proc(bodies: ^[dynamic]Body) {
	jobs: [dynamic]Job
	defer delete(jobs)
	append(&jobs, Job{body = &bodies[0]})
	append(bodies, Body{})
	fmt.println(jobs[0].body.hp) // want
}

list_of_pointers :: proc(bodies: ^[dynamic]Body) {
	ps: [dynamic]^Body
	defer delete(ps)
	for &b in bodies {append(&ps, &b)}
	append(bodies, Body{})
	for p in ps {fmt.println(p.hp)} // want
}

pointers_after_clear :: proc(bodies: ^[dynamic]Body) {
	ps: [dynamic]^Body
	defer delete(ps)
	for i in 0 ..< len(bodies) {append(&ps, &bodies[i])}
	clear(bodies)
	ps[0].hp = 3 // want
}

walked_fields :: proc(bodies: ^[dynamic]Body) {
	jobs: [dynamic]Job
	defer delete(jobs)
	append(&jobs, Job{body = &bodies[0]})
	append(bodies, Body{})
	for job in jobs {fmt.println(job.body.hp)} // want
}

pointer_into_map :: proc() {
	m: map[string]Body
	by: [dynamic]^Body
	defer delete(m)
	defer delete(by)
	append(&by, &m["a"])
	m["b"] = {}
	fmt.println(by[0].hp) // want
}

target_taken_again :: proc(bodies: ^[dynamic]Body) {
	bodies[0].target = &bodies[1]
	append(bodies, Body{})
	bodies[0].target = &bodies[1]
	fmt.println(bodies[0].target.hp)
}

targets_all_set_again :: proc(bodies: ^[dynamic]Body) {
	bodies[0].target = &bodies[1]
	append(bodies, Body{})
	for &b in bodies {b.target = &bodies[0]}
	fmt.println(bodies[0].target.hp)
}

other_field_read :: proc(bodies: ^[dynamic]Body) {
	jobs: [dynamic]Job
	defer delete(jobs)
	append(&jobs, Job{body = &bodies[0]})
	append(bodies, Body{})
	fmt.println(jobs[0].n)
	clear(&jobs)
	append(&jobs, Job{body = &bodies[0]})
	fmt.println(jobs[0].body.hp)
}

room_reserved :: proc() {
	bodies := make([dynamic]Body, 0, 9)
	defer delete(bodies)
	append(&bodies, Body{}, Body{})
	bodies[0].target = &bodies[1]
	append(&bodies, Body{})
	fmt.println(bodies[0].target.hp)
}

pointers_taken_each_turn :: proc(bodies: ^[dynamic]Body, n: int) {
	ps: [dynamic]^Body
	defer delete(ps)
	for i in 0 ..< n {clear(&ps)
		for &b in bodies {append(&ps, &b)}
		for p in ps {p.hp += 1}
		append(bodies, Body{})}
}

pointers_copied :: proc(bodies: ^[dynamic]^Body) {
	ps: [dynamic]^Body
	defer delete(ps)
	for b in bodies {append(&ps, b)}
	append(bodies, new(Body))
	fmt.println(ps[0].hp)
}
