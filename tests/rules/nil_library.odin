package nil_library_cases

import "core:container/intrusive/list"
import "core:os"
import "core:thread"
import "vendor:microui"

Job :: struct {
	node:  list.Node,
	value: int,
}

work :: proc(t: ^thread.Thread) {}

count :: proc(n: ^int) {
	n^ += 1
}

// `create` is `return _create(...)`, and `_create` is in a file for the system.
handed_on_in_core :: proc() {
	t := thread.create(work)
	t.user_index = 3 // want
	thread.destroy(t)
}

// Here it is `if t = create(...); t == nil {return}`.
handed_on_by_name :: proc() {
	n: int
	t := thread.create_and_start_with_poly_data(&n, count)
	t.user_index = 3 // want
	thread.destroy(t)
}

start :: proc() -> ^thread.Thread {
	return thread.create(work)
}

handed_on_twice :: proc() {
	t := start()
	t.user_index = 3 // want
	thread.destroy(t)
}

said_in_core :: proc(jobs: ^list.List) -> rawptr {
	return list.pop_front(jobs).next // want
}

looked_at :: proc() {
	t := thread.create(work)
	if t == nil {
		return
	}
	t.user_index = 3
	thread.destroy(t)
}

asserted :: proc() {
	t := thread.create(work)
	assert(t != nil)
	t.user_index = 3
	thread.destroy(t)
}

passed_on :: proc(threads: ^[dynamic]^thread.Thread) {
	append(threads, thread.create(work))
}

opened :: proc() -> string {
	f, err := os.open("a")
	if err != nil {
		return ""
	}
	defer os.close(f)
	return os.name(f)
}

// Gives nil only to a caller that passes `.CLOSED`.
asked_for :: proc(ctx: ^microui.Context) {
	microui.get_container(ctx, "Log").open = true
}

Option :: enum {
	Closed,
}

found :: proc(job: ^Job, options: bit_set[Option]) -> ^Job {
	if .Closed in options {
		return nil
	}
	return job
}

// Here the flag can come from the caller.
asked_by_caller :: proc(job: ^Job, options: bit_set[Option]) {
	found(job, options).value = 1 // want
}

made :: proc() -> int {
	job := new(Job)
	defer free(job)
	job.value = 3
	return job.value
}

// The type of `fine` is left out, and the linter once stopped at that.
no_type :: proc(job: ^Job) -> (found: ^Job, fine := true) {
	if job.value == 0 {
		return nil, false
	}
	return job, true
}

no_type_looked_at :: proc(job: ^Job) -> int {
	found, fine := no_type(job)
	return fine ? found.value : 0
}

only_no_type :: proc() -> (n := 0) {
	return
}

only_no_type_called :: proc() -> int {
	return only_no_type()
}
