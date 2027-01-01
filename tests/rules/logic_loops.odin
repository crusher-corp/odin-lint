package logic_loop_cases

import "core:fmt"

Node :: struct {
	value: int,
	next:  ^Node,
}

// --- the wrong variable ---

asks_the_outer :: proc(n: int) {
	for i := 0; i < n; i += 1 {
		for j := 0; i < n; j += 1 { // want
			fmt.println(i, j)
		}
	}
}

steps_the_outer :: proc(n: int) {
	for i := 0; i < n; i += 1 {
		for j := 0; j < n; i += 1 { // want
			fmt.println(i, j)
		}
	}
}

asks_the_inner :: proc(n: int) {
	for i := 0; i < n; i += 1 {
		for j := 0; j < n; j += 1 {
			fmt.println(i, j)
		}
	}
}

counts_rounds :: proc(list: ^Node) -> int {
	count := 0
	for node := list; node != nil; count += 1 {
		node = node.next
	}
	return count
}

// --- the wrong way ---

counts_up_to_nothing :: proc(n: int) {
	for i := n - 1; i < n; i -= 1 { // want
		fmt.println(i)
	}
}

counts_down :: proc(n: int, xs: []int) {
	for i := n - 1; i >= 0; i -= 1 {
		fmt.println(i)
	}
	#reverse for x in xs {
		fmt.println(x)
	}
	for i := uint(n); i < uint(n); i -= 1 { // ends below 0
		fmt.println(i)
	}
}

// --- no end ---

waits_for_ever :: proc(n: int) {
	i := 0
	for i < n { // want
		fmt.println("again")
	}
}

waits_with_a_way_out :: proc(n: int) {
	done := false
	for !done {
		if n > 3 {
			break
		}
	}
}

waits_for_a_call :: proc() {
	done := false
	for !done {
		finish(&done)
	}
}

finish :: proc(done: ^bool) {
	done^ = true
}

// --- one round ---

first_or_nothing :: proc(xs: []int, wanted: int) -> bool {
	for x in xs {
		if x == wanted { // want
			return true
		} else {
			return false
		}
	}
	return false
}

gives_up_at_once :: proc(xs: []int, wanted: int) -> bool {
	for x in xs {
		if x == wanted {
			return true
		}
		return false // want
	}
	return false
}

looks_at_all :: proc(xs: []int, wanted: int) -> bool {
	for x in xs {
		if x == wanted {
			return true
		}
	}
	return false
}

first_wanted :: proc(xs: []int, wanted: int) -> int {
	for x in xs {
		if x != wanted {
			continue
		}
		return x
	}
	return 0
}

// A question about the first one, which decides for all.
starts_with_digit :: proc(text: string) -> bool {
	for letter in text {
		if letter < '0' || letter > '9' {
			return false
		}
		break
	}
	return true
}

last_if_even :: proc(xs: []int) -> int {
	for i := len(xs) - 1; i >= 0; i -= 1 {
		if xs[i] % 2 == 1 {
			return 0
		}
		return xs[i]
	}
	return 0
}

takes_the_first :: proc(xs: []int) -> int {
	for x in xs {
		return x
	}
	return 0
}

// The first one, or nothing where the list cannot be read.
first_read :: proc(xs: []int, is_open: bool) -> int {
	for x in xs {
		if !is_open {
			return 0
		}
		return x
	}
	return 0
}

in_blocks :: proc(xs: []int) -> (sum: int) {
	at := 0
	for at < len(xs) {
		for end := min(at + 16, len(xs)); at < end; at += 1 {
			sum += xs[at]
		}
	}
	return
}
