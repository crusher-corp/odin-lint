package fuzz_asan_cases

import "core:mem"

// Right, so nothing may be said about it.
// requires: 0 < n && n <= 16 && n <= len(bytes)
copied_inside :: proc(bytes: []u8, n: int) -> u8 {
	body: [16]u8
	mem.copy(&body[0], &bytes[0], n)
	return body[0]
}

// A leak is for the rule `leak` to find, not for this.
// requires: n > 0
// ensures: result == n
leaks :: proc(n: int) -> int {
	// lint:ignore leak: planted
	node := new(Node)
	node.value = n
	return node.value
}

// A huge length may not be there, which is no fault.
// ensures: result >= 0
asks_for_much :: proc(n: u32) -> int {
	// lint:ignore prove: for fuzz only
	bytes, err := make([]u8, int(n) * 64)
	if err != nil {
		return 0
	}
	defer delete(bytes)
	return len(bytes)
}

// The caller hands it over.
// ensures: result == old(len(xs))
frees_it :: proc(xs: []int) -> int {
	n := len(xs)
	delete(xs)
	return n
}

// ensures: len(xs) == old(len(xs)) + 1
grows :: proc(xs: ^[dynamic]u16) {
	append(xs, 1)
}
