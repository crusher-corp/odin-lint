package nil_answered_cases

import "core:slice"
import "core:testing"

Job :: struct {
	value: int,
}

Holder :: struct {
	job: ^Job,
}

find :: proc(jobs: []Job, value: int) -> ^Job {
	for &job in jobs {
		if job.value == value {
			return &job
		}
	}
	return nil
}

look :: proc(jobs: []Job, value: int) -> (^Job, bool) {
	job := find(jobs, value)
	return job, job != nil
}

// The same question again, with a default.
fallback :: proc(jobs: []Job) -> int {
	job := find(jobs, 3)
	if job == nil {job = find(jobs, 0)}
	return job.value
}

fallback_of_two :: proc(jobs: []Job) -> int {
	job := find(jobs, 3)
	if job == nil {
		job, _ = look(jobs, 0)
	}
	return job.value // want
}

// What answers can be nil itself, and it is the only thing asked.
fallback_of_another :: proc(jobs: []Job, given: ^Job) -> int {
	job := given
	if job == nil {job = find(jobs, 0)}
	return job.value // want
}

// The answer is for another pointer.
other_answered :: proc(jobs: []Job) -> int {
	first, second: ^Job
	first = find(jobs, 3)
	if first == nil {
		second = find(jobs, 0)
		return second.value // want
	}
	return first.value
}

// Asked and then overwritten after the branch.
answered_too_early :: proc(jobs: []Job) -> int {
	job := find(jobs, 3)
	if job == nil {
		return 0
	}
	job = find(jobs, 4)
	return job.value // want
}

last_of_appended :: proc(jobs: ^[dynamic]Job) -> ^Job {
	append(jobs, Job{1})
	return slice.last_ptr(jobs[:])
}

use_last :: proc(jobs: ^[dynamic]Job) {
	last_of_appended(jobs).value = 2
}

use_last_here :: proc() -> int {
	jobs: [dynamic]Job
	defer delete(jobs)
	append(&jobs, Job{1})
	return slice.last_ptr(jobs[:]).value
}

last_of_another :: proc(jobs: [dynamic]Job) -> int {
	others: [dynamic]Job
	defer delete(others)
	append(&others, Job{1})
	return slice.last_ptr(jobs[:]).value // want
}

last_of_part :: proc(jobs: ^[dynamic]Job, from: int) -> int {
	append(jobs, Job{1})
	return slice.last_ptr(jobs[from:]).value // want
}

// Following nil fails the test.
@(test)
in_a_test :: proc(t: ^testing.T) {
	jobs := []Job{{1}}
	testing.expect(t, find(jobs, 1).value == 1)
	job, _ := look(jobs, 1)
	job.value = 2
}

// Never set is still a mistake.
@(test)
unset_in_a_test :: proc(t: ^testing.T) {
	holder: Holder
	testing.expect(t, holder.job.value == 1) // want
}
