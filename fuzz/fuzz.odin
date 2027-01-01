package odin_lint_fuzz

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

/*
Calls procedures with made-up arguments, for `checked.sh fuzz`. Their contracts and arithmetic are checked as they run, in
a copy made by `odin-lint -checked -fuzz`, which writes an `offer` for each procedure.

A broken contract stops the program, so the calls are made by other processes that run this same program:

	PROGRAM                            runs everything and reports
	PROGRAM sweep INDEX FIRST FILES    calls one procedure many times; FILES.state has the number of the current call
	PROGRAM once INDEX NUMBER FILES    makes the call with this number; writes its choices and arguments
	"sweep small" and "once small" make up no large numbers.
	PROGRAM replay INDEX - FILES       makes the call whose choices are in FILES.choices

All that is made up comes from a list of choices, each a number for which 0 is the simplest. A failing call is made
simpler by changing that list for as long as the same thing goes wrong.
*/

Offer :: struct {
	name:    string,
	file:    string,
	line:    int,
	attempt: proc(s: ^Source) -> bool, // false if the arguments do not meet what the procedure requires
	hints:   []int, // numbers in the procedure and its contract
	problem: string, // why it is not called
}

TRIES :: #config(FUZZ_TRIES, 5000)
LONGEST_SWEEP :: #config(FUZZ_SECONDS, 10) * time.Second
when ODIN_SANITIZER_FLAGS & {.Address, .Memory, .Thread} == {} {
	LONGEST_CALL :: time.Second
} else {
	LONGEST_CALL :: 10 * time.Second // a sanitizer is slow, and slower still to report
}
BACKSTOP :: LONGEST_SWEEP + 20 * time.Second // should a child not end by itself
MOST_SHRINKS :: 1000
LONGEST_SHRINK :: LONGEST_SWEEP / 2
MOST_SLOW :: 2 // calls that are cut short, before only small numbers are made up

// Exit statuses of a child, away from the numbers of signals.
SLOW :: 103
IMPOSSIBLE :: 104 // to make up an argument

@(private)
offers: [dynamic]Offer

// Called before `main`, by what is written into the copy.
offer :: proc "contextless" (o: Offer) {
	context = default_context()
	o := o
	o.hints = slice.clone(o.hints) // they are on the stack of the caller
	append(&offers, o)
}

Outcome :: struct {
	tried, met: int,
	slow:       int, // calls cut short that had large numbers in them
	failed:     bool,
	said:       string,
	arguments:  string,
}

@(private = "file")
Job :: struct {
	offer:   Offer,
	index:   int,
	files:   string,
	outcome: Outcome,
}

run :: proc() {
	if len(os.args) == 5 {
		run_child(os.args[1], number(os.args[2]), number(os.args[3]), os.args[4])
		return
	}
	jobs := make([]Job, len(offers))
	slice.stable_sort_by(offers[:], by_place)
	pool: thread.Pool
	thread.pool_init(&pool, context.allocator, clamp(os.get_processor_core_count() / 2, 1, 12))
	thread.pool_start(&pool)
	folder := os.args[1] if len(os.args) > 1 else "."
	for &job, i in jobs {
		job = {offer = offers[i], index = i, files = fmt.aprintf("%s/fuzz_%d", folder, i)}
		if job.offer.problem == "" {
			thread.pool_add_task(&pool, context.allocator, do_job, &job, i)
		}
	}
	thread.pool_finish(&pool)

	failed, called := 0, 0
	for job in jobs {
		o := job.outcome
		switch {
		case job.offer.problem != "":
			fmt.printfln("%s(%d) %s: not called: %s", job.offer.file, job.offer.line, job.offer.name, job.offer.problem)
			continue
		case o.failed:
			failed += 1
			fmt.printfln("%s(%d) %s fails:", job.offer.file, job.offer.line, job.offer.name)
			fmt.printfln("\t%s(%s)", job.offer.name, o.arguments)
			fmt.printfln("\t%s", o.said)
		case o.met == 0:
			fmt.printfln("%s(%d) %s: not called: none of %d made-up arguments met what it requires", job.offer.file, job.offer.line, job.offer.name, o.tried)
			continue
		}
		if !o.failed && (o.slow > 0 || o.tried < TRIES) {
			fmt.printf("%s(%d) %s: called %d times", job.offer.file, job.offer.line, job.offer.name, o.tried)
			fmt.println(o.slow > 0 ? ", mostly with small numbers, as it takes too long with large ones" : ", for which the time ran out")
		}
		called += 1
	}
	fmt.printfln("fuzz: called %d of %d procedures, %d failed", called, len(jobs), failed)
	os.exit(failed > 0 ? 1 : 0)
}

@(private = "file")
by_place :: proc(a, b: Offer) -> bool {
	return a.file != b.file ? a.file < b.file : a.line < b.line
}

@(private = "file")
number :: proc(text: string) -> int {
	n, _ := strconv.parse_int(text) // "-" where none is needed
	return n
}

@(private = "file")
State :: struct {
	tried, met: int,
	large:      bool, // the current call has a large number in it
}

@(private = "file")
the_state: State

@(private = "file")
current: int // number of the call, for `watch`

@(private = "file")
state_file: ^os.File

// The arguments of a call are there.
@(private)
begin_call :: proc(large: bool) {
	if large != the_state.large {
		the_state.large = large
		save(state_file, &the_state)
	}
}

// Ends the program when one call takes too long.
@(private = "file")
watch :: proc() {
	before, since := -1, time.tick_now()
	for {
		time.sleep(50 * time.Millisecond)
		now := sync.atomic_load(&current)
		if now != before {
			before, since = now, time.tick_now()
		} else if time.tick_since(since) > LONGEST_CALL {
			os.exit(SLOW)
		}
	}
}

@(private = "file")
run_child :: proc(mode: string, index, n: int, files: string) {
	leave_no_core_dump()
	slice.stable_sort_by(offers[:], by_place)
	o := offers[index]
	err: os.Error
	state_file, err = os.open(fmt.aprintf("%s.state", files), {.Write, .Create, .Trunc})
	if err != nil {
		fmt.eprintln("cannot write the state", err)
		os.exit(1)
	}
	save(state_file, &the_state)
	thread.create_and_start(watch)
	small := strings.has_suffix(mode, " small")
	if strings.has_prefix(mode, "sweep") {
		start := time.tick_now()
		for i in n ..< TRIES {
			sync.atomic_store(&current, i + 1)
			the_state.tried = i + 1
			save(state_file, &the_state)
			s := Source{random = seed(i), size = i, small = small, hints = o.hints}
			if o.attempt(&s) {
				the_state.met += 1
			}
			free_all(context.temp_allocator)
			if time.tick_since(start) > LONGEST_SWEEP {
				break
			}
		}
		save(state_file, &the_state)
		os.exit(0)
	}
	s := Source{random = seed(n), size = n, small = small, hints = o.hints, files = files}
	if mode == "replay" {
		data, read_err := os.read_entire_file(fmt.aprintf("%s.choices", files), context.allocator)
		if read_err != nil {
			fmt.eprintln("cannot read the choices", read_err)
			os.exit(1)
		}
		s.replaying = true
		s.given = slice.reinterpret([]u64, data)
	}
	o.attempt(&s)
	os.exit(0)
}

@(private = "file")
save :: proc(file: ^os.File, state: ^State) {
	if _, err := os.write_at(file, slice.bytes_from_ptr(state, size_of(State)), 0); err != nil {
		fmt.eprintln("cannot write the state", err)
		os.exit(1)
	}
}

@(private = "file")
seed :: proc(n: int) -> u64 {
	return (u64(n) + 1) * 0xD6E8_FEB8_6659_FD93 // not the step of `choose`, which would make each call like the last one
}

@(private = "file")
Result :: struct {
	failed: bool,
	code:   int, // SLOW, IMPOSSIBLE or something else
	said:   string,
	state:  State,
}

// Runs this program as a child.
@(private = "file")
call :: proc(job: ^Job, mode: string, n: int) -> (r: Result) {
	path := fmt.tprintf("%s.said", job.files)
	file, err := os.open(path, {.Write, .Create, .Trunc})
	if err != nil {
		return {failed = true, said = fmt.aprintf("cannot write %s: %v", path, err)}
	}
	index, count: [32]byte
	process, start_err := os.process_start(
		{
			command = {os.args[0], mode, fmt.bprintf(index[:], "%d", job.index), fmt.bprintf(count[:], "%d", n), job.files},
			stdout = file,
			stderr = file,
		},
	)
	_ = os.close(file) // the child has its own
	if start_err != nil {
		return {failed = true, said = fmt.aprintf("cannot start: %v", start_err)}
	}
	ended, wait_err := os.process_wait(process, BACKSTOP)
	if wait_err != nil {
		_ = os.process_kill(process) // it may have ended just now
		_, _ = os.process_wait(process) // only to have it gone
		ended = {exit_code = SLOW}
	}
	if data, state_err := os.read_entire_file(fmt.tprintf("%s.state", job.files), context.allocator); state_err == nil {
		defer delete(data)
		if len(data) == size_of(State) {
			r.state = (^State)(raw_data(data))^
		}
	}
	if ended.exit_code == 0 && ended.success {
		return
	}
	r.failed, r.code = true, ended.exit_code
	if r.code == SLOW {
		r.said = fmt.aprintf("does not return within %v", LONGEST_CALL)
		return
	}
	text, _ := os.read_entire_file(path, context.allocator) // then it is empty
	r.said = strings.trim_space(string(text))
	if short, is_report := sanitizer_report(r.said); is_report {
		r.said = short
	}
	if r.said == "" {
		r.said = "stops without a word, as for memory that is not there"
	}
	return
}

// A report of AddressSanitizer in one line, with the first place in it that is code of the user.
@(private = "file")
sanitizer_report :: proc(said: string) -> (short: string, ok: bool) {
	HEAD :: "ERROR: AddressSanitizer: "
	at := strings.index(said, HEAD)
	if at < 0 {
		return
	}
	copies := os.dir(os.args[0]) // the copy of /a/b.odin is COPIES/a/b.odin
	kind, access, place: string
	lines := said[at + len(HEAD):]
	for line in strings.split_lines_iterator(&lines) {
		switch {
		case kind == "":
			kind, _, _ = strings.partition(line, " ")
		case access == "" && (strings.has_prefix(line, "READ of size ") || strings.has_prefix(line, "WRITE of size ")):
			access, _, _ = strings.partition(line, " at ")
			access, _, _ = strings.partition(access, " thread ")
		case place == "":
			place = place_in_copy(line, copies)
		}
	}
	if kind == "use-after-poison" {
		kind = "use-after-poison, past the end of an argument or in arena memory that was freed"
	}
	return fmt.aprintf("%s%sAddressSanitizer: %s%s%s", place, place == "" ? "" : " ", kind, access == "" ? "" : ", ", access), true
}

// "/a/b.odin(7)" of a stack frame that ends in "COPIES/a/b.odin:7:2", or "" if it is in no copy of a package.
@(private = "file")
place_in_copy :: proc(frame, copies: string) -> string {
	at := strings.index(frame, copies)
	if at < 0 || !strings.has_prefix(strings.trim_space(frame), "#") {
		return ""
	}
	path := frame[at + len(copies):]
	colon := strings.index(path, ".odin:")
	if colon < 0 || strings.has_prefix(path, "/odin_lint_") {
		return ""
	}
	line, _, _ := strings.partition(path[colon + len(".odin:"):], ":")
	return fmt.tprintf("%s(%s)", path[:colon + len(".odin")], line)
}

// What went wrong, without the numbers that differ from call to call: the place, or all of it if there is none.
@(private = "file")
fault :: proc(said: string) -> string {
	at := strings.index(said, ") ")
	return at < 0 ? said : said[:at]
}

@(private = "file")
do_job :: proc(task: thread.Task) {
	job := (^Job)(task.data)
	o := &job.outcome
	r: Result
	for o.tried < TRIES {
		r = call(job, o.slow < MOST_SLOW ? "sweep" : "sweep small", o.tried)
		o.met += r.state.met
		o.tried = max(r.state.tried, o.tried + 1)
		if r.code != SLOW || !r.state.large {
			break
		}
		o.slow += 1
		o.met += 1
	}
	switch {
	case !r.failed || r.code == SLOW && r.state.large:
		return
	case r.code == IMPOSSIBLE:
		job.offer.problem = r.said
		return
	}
	o.failed = true
	again := call(job, o.slow < MOST_SLOW ? "once" : "once small", o.tried - 1)
	o.arguments, _ = read_text(job, "arguments")
	if !again.failed {
		o.said = fmt.aprintf("%s (only after other calls)", r.said)
		return
	}
	o.said = again.said
	shrink(job)
}

@(private = "file")
read_text :: proc(job: ^Job, what: string) -> (text: string, ok: bool) {
	data, err := os.read_entire_file(fmt.tprintf("%s.%s", job.files, what), context.allocator)
	return string(data), err == nil
}

@(private = "file")
shrink :: proc(job: ^Job) {
	text, ok := read_text(job, "choices")
	if !ok {
		return
	}
	best := slice.clone_to_dynamic(slice.reinterpret([]u64, transmute([]byte)text))
	defer delete(best)
	left := strings.has_prefix(job.outcome.said, "does not return") ? 10 : MOST_SHRINKS
	start := time.tick_now()
	for better := true; better && left > 0; {
		better = false
		for size := max(len(best) / 2, 1); size > 0; size /= 2 {
			for at := len(best) - size; at > -size; at -= size {
				from, to := max(at, 0), min(at + size, len(best))
				if from >= to {
					continue
				}
				shorter := slice.clone_to_dynamic(best[:])
				remove_range(&shorter, from, to)
				if is_still_wrong(job, &best, shorter, &left, start) {
					better = true
					continue
				}
				simpler := slice.clone_to_dynamic(best[:])
				slice.zero(simpler[from:to])
				if !slice.equal(simpler[:], best[:]) {
					better |= is_still_wrong(job, &best, simpler, &left, start)
				}
			}
		}
		for i := 0; i < len(best); i += 1 {
			for by := best[i]; by > 0 && i < len(best); by /= 2 {
				if by > best[i] {
					continue
				}
				smaller := slice.clone_to_dynamic(best[:])
				smaller[i] -= by
				better |= is_still_wrong(job, &best, smaller, &left, start)
			}
		}
	}
}

// Takes `other` for the best list if the same thing goes wrong with it.
@(private = "file")
is_still_wrong :: proc(job: ^Job, best: ^[dynamic]u64, other: [dynamic]u64, left: ^int, start: time.Tick) -> bool {
	if left^ <= 0 || time.tick_since(start) > LONGEST_SHRINK {
		left^ = 0
		return false
	}
	left^ -= 1
	if os.write_entire_file(fmt.tprintf("%s.choices", job.files), slice.to_bytes(other[:])) != nil {
		left^ = 0
		return false
	}
	r := call(job, "replay", 0)
	if !r.failed || fault(r.said) != fault(job.outcome.said) || r.code == SLOW && r.state.large {
		return false
	}
	delete(best^)
	best^ = other
	job.outcome.said = r.said
	job.outcome.arguments, _ = read_text(job, "arguments")
	return true
}
