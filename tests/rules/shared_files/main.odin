package shared_files

import "core:sync"
import "core:thread"

Job :: struct {
	done:   int,
	failed: int,
	rank:   int,
	thread: ^thread.Thread,
}

start_bare :: proc() {
	t := thread.create_and_start(count_up)
	total += 1 // want
	thread.join(t)
	thread.destroy(t)
	total += 1
}

// The access of the other file is under the lock, and so is this one.
start_locked :: proc() {
	t := thread.create_and_start(count_locked)
	add_locked(1)
	thread.join(t)
	thread.destroy(t)
}

start_handed :: proc(job: ^Job) {
	job.thread = thread.create_and_start_with_poly_data(job, work)
	job.failed = 0 // want
}

// Starts through a procedure of the other file, and reads before it is joined.
start_through :: proc(job: ^Job) -> int {
	start_work(job)
	early := job.done // the other side of `done` in worker.odin
	stop_work(job)
	return early + job.done
}

set_flag :: proc() {
	sync.atomic_store(&flag, true)
}
