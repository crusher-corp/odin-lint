package logic_cases

import "core:fmt"

Vec :: struct {
	x, y, z: f32,
}
Kind :: enum {
	A,
	B,
	C,
}
Box :: struct {
	kind:   Kind,
	size:   int,
	lo, hi: Vec,
	next:   ^Box,
}

next_number :: proc() -> int {
	@(static) n: int
	n += 1
	return n
}

// --- the same on both sides ---

same_field :: proc(a, b: Box) -> bool {
	return a.size == b.size && a.kind == a.kind // want
}

same_difference :: proc(a, b: Box) -> int {
	return a.size - a.size // want
}

same_flags :: proc(a, b: bool) -> bool {
	return a || b || a // want
}

same_call_twice :: proc() -> bool {
	return next_number() == next_number()
}

is_nan :: proc(x: f32) -> bool {
	return x != x
}

same_generic :: proc(x: $T) -> bool {
	return x != x // NaN for a float
}

other_side :: proc(a, b: Box) -> bool {
	return a.size == b.size && a.kind == b.kind
}

// --- chains of conditions ---

asked_before :: proc(k: Kind) -> int {
	if k == .A {
		return 1
	} else if k == .B {
		return 2
	} else if k == .A { // want
		return 3
	}
	return 0
}

asked_wider_before :: proc(n: int) -> int {
	if n > 10 {
		return 1
	} else if n > 100 { // want
		return 2
	}
	return 0
}

asked_in_order :: proc(n: int) -> int {
	if n > 100 {
		return 2
	} else if n > 10 {
		return 1
	}
	return 0
}

asked_after_a_change :: proc(n: int) -> int {
	if next_number() > 10 {
		return 1
	} else if next_number() > 10 {
		return 2
	}
	return 0
}

switch_asked_before :: proc(n: int) -> int {
	switch {
	case n < 0:
		return 1
	case n > 5:
		return 2
	case n < -3: // want
		return 3
	}
	return 0
}

left_already :: proc(n: int) -> int {
	if n == 3 {
		return 1
	}
	if n == 3 { // want
		return 2
	}
	return 0
}

not_left_yet :: proc(n: int) -> int {
	n := n
	if n == 3 {
		n += 1
	}
	if n == 3 {
		return 2
	}
	return 0
}

both_ways :: proc(n: int) -> int {
	if n == 3 { // want
		return 1
	} else {
		return 1
	}
}

either_choice :: proc(n, a, b: int) -> int {
	return n > 2 ? a : a // want
}

two_ways :: proc(n, a, b: int) -> int {
	if n == 3 {
		return a
	} else {
		return b
	}
}

// --- assignments ---

to_itself :: proc(a, b: ^Box) {
	a.lo = b.lo
	a.hi = a.hi // want
}

kept_parameter :: proc(n: int) -> int {
	n := n
	n += 1
	return n
}

set_twice :: proc(a: ^Box, n: int) {
	a.size = n
	a.size = n + 1 // want
}

set_and_used :: proc(a: ^Box, n: int) {
	a.size = n
	a.size = a.size + 1
}

set_and_seen_by_a_call :: proc(a: ^Box) {
	a.size = 1
	a.size = size_in(a)
}

size_in :: proc(a: ^Box) -> int {
	return a.size
}

checked_and_dropped :: proc(a: int) {
	_ = a
	_ = a
}

no_swap :: proc(a, b: ^int) {
	a^ = b^
	b^ = a^ // want
}

real_swap :: proc(a, b: ^int) {
	c := a^
	a^ = b^
	b^ = c
}

silenced :: proc(a: ^Box) {
	// lint:ignore logic: keeps the address alive
	a.size = a.size
}

// --- itself ---

for_ever :: proc(b: ^Box) -> int {
	fmt.println(b.size)
	return for_ever(b.next) + 1 // want
}

to_the_end :: proc(b: ^Box) -> int {
	if b == nil {
		return 0
	}
	return to_the_end(b.next) + 1
}

to_the_end_in_one :: proc(b: ^Box) -> int {
	return b == nil ? 0 : to_the_end_in_one(b.next) + 1
}

either_ends :: proc(b: ^Box) -> bool {
	return b == nil || either_ends(b.next)
}

// `(ok or_else 1) if deep else 1`
one_or_more :: proc(xs: map[int]int, deep: bool) -> int {
	return xs[3] or_else 1 if deep else 1
}

is_finite :: proc(x: f32) -> bool {
	return x - x == 0
}

keeps_some :: proc(v: ^[3]int) {
	v.x, v.y, v.z = 0, 0, v.z
}
