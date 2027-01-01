package stale_thread

import "core:fmt"
import "core:sync"
import "core:thread"

Job :: struct {
	n:    int,
	done: bool,
}

work :: proc(j: ^Job) {
	fmt.println(j.n)
}

raw :: proc(p: rawptr) {
	work((^Job)(p))
}

body :: proc(t: ^thread.Thread) {
	work((^Job)(t.data))
}

see :: proc(xs: []int) {
	fmt.println(len(xs))}
g: Job

returns_the_thread :: proc() -> ^thread.Thread {
	j := Job {
		n = 1,
	}
	return thread.create_and_start_with_poly_data(&j, work) // want
}

starts_and_leaves :: proc() {
	j: Job
	thread.run_with_data(&j, raw) // want
}

address_in_thread_data :: proc() -> ^thread.Thread {
	j: Job
	t := thread.create(body)
	t.data = &j // want
	thread.start(t)
	return t
}

slice_of_an_array :: proc() {
	xs: [4]int
	thread.run_with_poly_data(xs[:], see) // want
}

variable_of_a_loop :: proc(ts: ^[dynamic]^thread.Thread) {
	for i in 0 ..< 4 {j := Job {
			n = i,
		}
		append(ts, thread.create_and_start_with_poly_data(&j, work))} // want
}

joined :: proc() {
	j: Job
	t := thread.create_and_start_with_poly_data(&j, work)
	thread.join(t)
	thread.destroy(t)
}

joined_by_destroy :: proc() {
	j: Job
	t := thread.create_and_start_with_poly_data(&j, work)
	defer thread.destroy(t)
	fmt.println(1)
}

global_handed :: proc() {
	thread.run_with_poly_data(&g, work)
}

allocated :: proc() {
	j := new(Job)
	thread.run_with_poly_data(j, work)
}

waited_by_group :: proc() {
	wg: sync.Wait_Group
	sync.wait_group_add(&wg, 1)
	thread.run_with_poly_data(&wg, proc(w: ^sync.Wait_Group) {sync.wait_group_done(w)})
	sync.wait_group_wait(&wg)
}

static_handed :: proc() {
	@(static) j: Job
	thread.run_with_poly_data(&j, work)
}

parameter_handed :: proc(j: ^Job) {
	thread.run_with_poly_data(j, work)
}

waited_by_call :: proc() {
	j: Job
	thread.run_with_poly_data(&j, work)
	wait_for(&j)
}

wait_for :: proc(j: ^Job) {
	for !sync.atomic_load(&j.done) {}
}

slice_of_heap :: proc() {
	xs := make([]int, 3)
	thread.run_with_poly_data(xs[:], see)
}

main :: proc() {
	j: Job
	thread.run_with_poly_data(&j, work)
	returns_the_thread()
	starts_and_leaves()
	address_in_thread_data()
	slice_of_an_array()
	for {}
}
