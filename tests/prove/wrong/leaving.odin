package wrong

Bowl :: struct {
	// invariant: 0 <= count && count <= 8
	count:  int,
	shells: [8]int,
}

// ensures: ok == (old(b.count) > 0)
take_shell :: proc(b: ^Bowl) -> (shell: int, ok: bool) {
	if b.count == 0 {
		return 0, false
	}
	b.count -= 1
	return b.shells[b.count], true
}

small_enough :: proc(n: int) -> (int, bool) {
	return n, n < 10
}

// ensures: b.count == 0
empty_bowl :: proc(b: ^Bowl, turns: int) {
	for _ in 0 ..< turns {
		_ = take_shell(b) or_break
	}
	return // want
}

// ensures: result == 1 + n
forgets_block :: proc(n: int) -> int {
	sum := 1
	work: {
		sum += small_enough(n) or_break work
	}
	return sum // want
}

// ensures: result == 0
forgets_way_out :: proc(a, b: int) -> int {
	work: {
		_ = a < 10 && (small_enough(b) or_break work) < 100
		return 0
	}
	return 1 // want
}

// The switch is left, not the loop: the others are still counted.
// ensures: result == 0 || xs[0] < 10
leaves_only_switch :: proc(xs: [2]int) -> int {
	count := 0
	for x in xs {
		switch {
		case:
			_ = small_enough(x) or_break
			count += 1
		}
	}
	return count // want
}

// ensures: result == 2
leaves_wrong_loop :: proc(n: int) -> int {
	count := 0
	all: for _ in 0 ..< 2 {
		for _ in 0 ..< 2 {
			_ = small_enough(n) or_break all
		}
		count += 1
	}
	return count // want
}

// ensures: result == 0
defers_then_leaves :: proc(n: int) -> int {
	kept := 0
	work: {
		defer kept = 7
		_ = small_enough(n) or_break work
	}
	return kept // want
}

// ensures: result == 0
unchecked_index :: proc(b: ^Bowl, at: int) -> int {
	for _ in 0 ..< 3 {
		n := take_shell(b) or_break
		b.shells[n] = 0 // want
	}
	return 0
}
