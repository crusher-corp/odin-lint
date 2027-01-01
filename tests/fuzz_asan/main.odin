// Cases for tests/fuzz.sh, called with `-sanitize:address`. Nothing but the sanitizer notices what is wrong here.
package fuzz_asan_cases

import "core:mem"

// prints: fails: copied_past_the_end(bytes = [0, 0], n = 3)
// requires: 0 < n && n <= 16 && len(bytes) > 0
copied_past_the_end :: proc(bytes: []u8, n: int) -> u8 {
	body: [16]u8
	mem.copy(&body[0], &bytes[0], n)
	return body[0]
}

Node :: struct {
	value: int,
}

// prints: fails: read_after_free(n = 0)
// ensures: result == result
read_after_free :: proc(n: int) -> int {
	node := new(Node)
	node.value = n
	free(node)
	// lint:ignore freed: planted
	return node.value
}

// prints: fails: written_by_pointer(bytes = [0])
// requires: len(bytes) > 0
// ensures: len(bytes) > 0
written_by_pointer :: proc(bytes: []u8) {
	// lint:ignore prove: for fuzz only
	end := mem.ptr_offset(raw_data(bytes), len(bytes))
	end[0] = 1
}

// prints: fails: read_behind_text(text = "")
// ensures: len(text) >= 0
read_behind_text :: proc(text: string) -> u8 {
	// lint:ignore prove: for fuzz only
	return mem.ptr_offset(raw_data(text), len(text))[0]
}
