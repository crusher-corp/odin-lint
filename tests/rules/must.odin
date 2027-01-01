package must

import "core:mem/virtual"
import "core:net"
import "core:os"
import "core:testing"
import "core:thread"

Error :: enum {
	None,
	Busy,
}

Link :: struct {
	port: int,
	up:   bool,
}

Pool :: struct {
	links: [4]Link,
	first: ^Link,
	kept:  i32,
}

pool: Pool

// must: link_close, link_abandon
link_open :: proc(l: ^Link, port: int) -> Error {
	l^ = {port, true}
	return .None
}

// must: link_close, link_abandon
link_up :: proc(l: ^Link, port: int) {l^ = {port, true}}

link_close :: proc(l: ^Link) {l.up = false}
link_abandon :: proc(l: ^Link) {l.up = false}
link_send :: proc(l: ^Link, n: int) -> bool {return l.up}

// must: link_close
link_make :: proc(port: int) -> (l: ^Link, ok: bool) {
	return new_clone(Link{port, true}), true
}

// Numbers have no type of their own.
// must: give_back
take_slot :: proc() -> i32 {return 3}
give_back :: proc(slot: i32) {}
slot_name :: proc(slot: i32) -> string {return ""}

// must: link_shut // want
misspelt :: proc(l: ^Link) {}

// must: give_back // want
wrong_closer :: proc(name: string) -> bool {return true}

// must: link_close // want
no_procedure :: 3

// must: port_close // want
numbered_part :: proc(p: ^Pool, port: int) {}
port_close :: proc(p: ^Pool, port: int) {}

// Both take the time, which numbers nothing.
// must: tape_close
tape_open :: proc(l: ^Link, name: string, now: int) {}
tape_close :: proc(l: ^Link, now: int) {}

// The pool owns the link, and the link is what is held.
// must: member_close
member_open :: proc(p: ^Pool, l: ^Link) -> bool {return true}
member_close :: proc(p: ^Pool, l: ^Link) {}

// A second thing opened in the same variable.
// must: link_stop
link_start :: proc(l: ^Link) {}
link_stop :: proc(l: ^Link) {}

closes_for_me :: proc(l: ^Link) {link_close(l)}
keeps_it :: proc(l: ^Link) {pool.first = l}
only_looks :: proc(l: ^Link) -> bool {return l.up}
fail :: proc() -> bool {return false}
try :: proc() -> Error {return .None}

// --- lost ---

member_left_open :: proc(p: ^Pool) {
	l: Link
	member_open(p, &l) // want
	link_send(&l, 2)
}

tape_left_open :: proc() {
	l: Link
	tape_open(&l, "a", 1) // want
	link_send(&l, 2)
}

first_of_two_left_open :: proc() {
	l: Link
	link_up(&l, 1) // want
	link_start(&l)
	link_stop(&l)
}

@(test)
expected_to_work :: proc(t: ^testing.T) {
	l: Link
	testing.expect(t, link_open(&l, 1) == .None) // want
	m: Link
	testing.expect(t, member_open(&pool, &m)) // want
	n: Link
	if !testing.expect(t, member_open(&pool, &n)) { // want
		return
	}
	o: Link
	testing.expect_value(t, link_open(&o, 1), Error.None) // want
}

never_closed :: proc() {
	l: Link
	link_up(&l, 1) // want
	link_send(&l, 2)
}

early_return :: proc() -> bool {
	l: Link
	if link_open(&l, 1) != .None { // want
		return false
	}
	if !link_send(&l, 2) {
		return false
	}
	link_close(&l)
	return true
}

or_return_between :: proc() -> Error {
	l: Link
	link_open(&l, 1) or_return // want
	try() or_return
	link_close(&l)
	return .None
}

result_leaks :: proc() {
	l, ok := link_make(1) // want
	if !ok {
		return
	}
	link_send(l, 1)
}

opened_again :: proc() {
	slot := take_slot()
	slot = take_slot() // want
	give_back(slot)
}

opened_by_a_loop :: proc() {
	for _ in 0 ..< 3 {
		slot := take_slot() // want
		if slot_name(slot) == "" {
			continue
		}
		give_back(slot)
	}
}

dropped :: proc() {
	take_slot() // want
	_ = take_slot() // want
}

looked_at_only :: proc() {
	l: Link
	link_up(&l, 1) // want
	only_looks(&l)
}

second_fails :: proc() -> bool {
	a, b: Link
	err := link_open(&a, 1) // want
	if err != .None {
		return false
	}
	err = link_open(&b, 2)
	if err != .None { // `a` is open here
		return false
	}
	link_close(&a)
	link_close(&b)
	return true
}

file_leaks :: proc(path: string) -> bool {
	f, err := os.open(path) // want
	if err != nil {
		return false
	}
	size, size_err := os.file_size(f)
	if size_err != nil || size == 0 {
		return false
	}
	_ = os.close(f) // only read from
	return true
}

socket_leaks :: proc() -> bool {
	socket, err := net.make_unbound_udp_socket(.IP4) // want
	if err != nil {
		return false
	}
	if net.set_blocking(socket, false) != nil {
		return false
	}
	net.close(socket)
	return true
}

arena_leaks :: proc() {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil { // want
		return
	}
	context.allocator = virtual.arena_allocator(&arena)
	if fail() {
		return
	}
	virtual.arena_destroy(&arena)
}

// --- fine ---

deferred :: proc() -> bool {
	l: Link
	if link_open(&l, 1) != .None {
		return false
	}
	defer link_close(&l)
	return link_send(&l, 2)
}

either_closer :: proc() {
	l: Link
	link_up(&l, 1)
	if fail() {
		link_abandon(&l)
		return
	}
	link_close(&l)
}

returned :: proc() -> (^Link, bool) {
	l, ok := link_make(1)
	return l, ok
}

made_or_return :: proc() -> (ok: bool) {
	l := link_make(1) or_return
	defer link_close(l)
	return link_send(l, 1)
}

nil_means_failed :: proc() {
	l, _ := link_make(1)
	if l == nil {
		return
	}
	link_close(l)
}

ok_in_the_condition :: proc() {
	if l, ok := link_make(1); ok {
		link_close(l)
	}
}

stored :: proc() {
	slot := take_slot()
	pool.kept = slot
}

kept_by_a_helper :: proc() {
	l, ok := link_make(1)
	if ok {
		keeps_it(l)
	}
}

closed_by_a_helper :: proc() {
	l: Link
	link_up(&l, 1)
	closes_for_me(&l)
}

into_a_field :: proc() {
	link_up(&pool.links[0], 1)
}

for_the_caller :: proc(l: ^Link) -> Error {
	return link_open(l, 1)
}

closed_if_opened :: proc() {
	l: Link
	opened := link_open(&l, 1) == .None
	link_send(&l, 1)
	if opened {
		link_close(&l)
	}
}

decided_by_a_switch :: proc() {
	l: Link
	switch link_open(&l, 1) {
	case .None:
		link_close(&l)
	case .Busy:
	}
}

each_one_in_a_loop :: proc() {
	for port in 0 ..< 3 {
		l: Link
		link_up(&l, port)
		defer link_close(&l)
		if fail() {
			break
		}
	}
}

@(test)
expected :: proc(t: ^testing.T) {
	l, ok := link_make(1)
	if !testing.expect(t, ok) {
		return
	}
	link_close(l)
}

joined :: proc() {
	worker := thread.create(proc(t: ^thread.Thread) {})
	thread.start(worker)
	thread.join(worker)
	thread.destroy(worker)
}

frees_itself :: proc() {
	thread.create_and_start(proc() {}, nil, .Normal, true)
	thread.create_and_start(proc() {}, self_cleanup = true)
}

@(test)
expected_to_fail :: proc(t: ^testing.T) {
	l: Link
	testing.expect(t, link_open(&l, 1) != .None)
	testing.expectf(t, !member_open(&pool, &l), "port %d", 1)
	testing.expect_value(t, link_open(&l, 2), Error.Busy)
	assert(!member_open(&pool, &l))
}

opens_two_things :: proc() {
	l: Link
	link_up(&l, 1)
	defer link_close(&l)
	link_start(&l)
	defer link_stop(&l)
}
