// This file is longer than the other up to its first name, so that a place in one cannot pass for a place in the other.
// It holds the thread procedures, and what they share with the code that starts them is in both files.
// The offsets of the two files overlap, as do their line numbers.
package shared_files

import "core:sync"
import "core:thread"

total: int
locked_total: int
flag: bool

@(private = "file")
lock: sync.Mutex

count_up :: proc() {
	for _ in 0 ..< 1000 {
		total += 1
	}
}

count_locked :: proc() {
	for _ in 0 ..< 1000 {
		add_locked(1)
	}
}

add_locked :: proc(n: int) {
	sync.guard(&lock)
	locked_total += n
}

work :: proc(job: ^Job) {
	job.done += 1 // want
	job.failed += job.rank
}

start_work :: proc(job: ^Job) {
	job.thread = thread.create_and_start_with_poly_data(job, work)
}

// Runs beside the thread that the other file starts, until the join.
stop_work :: proc(job: ^Job) {
	thread.join(job.thread)
	thread.destroy(job.thread)
}

wait_for_flag :: proc() {
	for !sync.atomic_load(&flag) {
		sync.cpu_relax()
	}
}

// Every turn has another job, so a turn does not write what an earlier thread reads.
start_each :: proc(jobs: []Job) {
	for &job, i in jobs {
		job.rank = i
		job.thread = thread.create_and_start_with_poly_data(&job, work)
	}
	for &job in jobs {
		stop_work(&job)
	}
}

start_each_late :: proc(jobs: []Job) {
	for &job, i in jobs {
		job.thread = thread.create_and_start_with_poly_data(&job, work)
		job.rank = i // want
	}
	for &job in jobs {
		stop_work(&job)
	}
}
