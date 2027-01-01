package shared_order

import "core:sync"
import "core:time"

Counter :: struct {
	lock:  sync.Mutex,
	outer: ^sync.Mutex,
	n:     ^int,
}

Bank :: struct {
	lock:  sync.Mutex,
	total: int,
}

a_lock, b_lock, c_lock, d_lock, gate: sync.Mutex
bank: Bank
a, b: int
counters: [4]Counter

START :: Counter{}

inc :: proc(c: ^Counter) {
	sync.lock(&c.lock)
	c.n^ += 1
	sync.unlock(&c.lock)
}

inc_outer :: proc(c: ^Counter) {
	sync.lock(c.outer)
	c.n^ += 1
	sync.unlock(c.outer)
}

pay_in :: proc() {
	sync.guard(&bank.lock)
	bank.total += 1
}

// --- planted ---

to_b :: proc() {
	sync.lock(&a_lock)
	defer sync.unlock(&a_lock)
	time.sleep(time.Millisecond)
	sync.lock(&b_lock) // want
	defer sync.unlock(&b_lock)
	a -= 1
	b += 1
}

to_a :: proc() {
	sync.guard(&b_lock)
	sync.guard(&a_lock) // want
	b -= 1
	a += 1
}

through_a_call :: proc() {
	sync.guard(&c_lock)
	pay_in() // want
}

the_other_way :: proc() {
	sync.guard(&bank.lock)
	sync.guard(&c_lock) // want
	bank.total += 1
}

copied_parameter :: proc(c: Counter) {
	c := c
	sync.lock(&c.lock) // want
	c.n^ += 1
	sync.unlock(&c.lock)
}

copied_element :: proc(i: int) {
	c := counters[i]
	inc(&c) // want
}

// --- not faults ---

behind_a_gate :: proc() {
	sync.guard(&gate)
	sync.guard(&a_lock)
	sync.guard(&d_lock)
	a += 1
}

behind_the_same_gate :: proc() {
	sync.guard(&gate)
	sync.guard(&d_lock)
	sync.guard(&a_lock)
	a += 1
}

one_after_the_other :: proc() {
	sync.lock(&d_lock)
	a += 1
	sync.unlock(&d_lock)
	sync.lock(&c_lock)
	b += 1
	sync.unlock(&c_lock)
}

c_then_d :: proc() {
	sync.guard(&c_lock)
	sync.guard(&d_lock)
	a += 1
}

a_copy_with_a_shared_lock :: proc(c: Counter) {
	c := c
	sync.lock(c.outer)
	c.n^ += 1
	sync.unlock(c.outer)
	inc_outer(&c)
}

fresh_ones :: proc(n: ^int) {
	c := START
	c.n = n
	inc(&c)
	d := Counter {
		n = n,
	}
	inc(&d)
}

by_pointer :: proc(c: ^Counter, i: int) {
	p := c
	sync.lock(&p.lock)
	p.n^ += 1
	sync.unlock(&p.lock)
	inc(&counters[i])
}

only_read :: proc(i: int) -> ^int {
	c := counters[i]
	return c.n
}

// Only the second turn locks the copy that the first one made.
copy_from_the_last_turn :: proc(list: []Counter) {
	c: Counter
	for i in 0 ..< len(list) {
		sync.lock(&c.lock) // want
		sync.unlock(&c.lock)
		c = list[i]
	}
}
