package holds

Bowl :: struct {
	// invariant: 0 <= count && count <= 8
	count:  int,
	shells: [8]int,
}

// ensures: ok == (old(b.count) > 0)
// ensures: b.count == old(b.count) - (1 if ok else 0)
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

// Nothing is left: only an empty bowl ends the loop.
// ensures: b.count == 0
empty_bowl :: proc(b: ^Bowl) {
	for {
		_ = take_shell(b) or_break
	}
}

// ensures: 0 <= result && result <= 8 && b.count <= old(b.count)
best_of_bowl :: proc(b: ^Bowl, turns: int) -> int {
	most := 0
	// invariant: 0 <= most && most <= 8 && b.count <= old(b.count)
	for _ in 0 ..< turns {
		shell := take_shell(b) or_break
		most = min(max(shell, most), 8)
	}
	return most
}

// The sum has its old value if the last step is left in the middle.
// ensures: result == (1 if n >= 10 else 1 + n)
leaves_block :: proc(n: int) -> int {
	sum := 1
	work: {
		sum += small_enough(n) or_break work
	}
	return sum
}

// ensures: result == (a if a >= 10 || b >= 10 else 0)
leaves_later_half :: proc(a, b: int) -> int {
	work: {
		if (small_enough(a) or_break work) < 100 && (small_enough(b) or_break work) < 100 {
			return 0
		}
	}
	return a
}

// The second is asked only if the first one is small.
// ensures: result == (1 if a < 10 && b >= 10 else 0)
leaves_if_asked :: proc(a, b: int) -> int {
	work: {
		_ = a < 10 && (small_enough(b) or_break work) < 100
		return 0
	}
	return 1
}

// `or_break` in a switch leaves the switch, `or_continue` the turn of the loop.
// ensures: result == (1 if n >= 10 else 2)
leaves_switch :: proc(n: int) -> int {
	result := 1
	switch n {
	case:
		_ = small_enough(n) or_break
		result = 2
	}
	return result
}

// ensures: 0 <= result && result <= 3
counts_turns :: proc(xs: [3]int) -> int {
	count := 0
	// invariant: 0 <= count && count <= index
	for x in xs {
		switch {
		case x > 5:
			_ = small_enough(x) or_continue
		}
		count += 1
	}
	return count
}

// ensures: result <= 1
leaves_both :: proc(xs: []int) -> int {
	found := 0
	// invariant: found <= 1
	outer: for x in xs {
		// invariant: found <= 1
		for y in xs {
			_ = small_enough(x) or_break outer
			_ = small_enough(y) or_continue outer
			found = 1
		}
	}
	return found
}

// The inner loop is left, and the outer one goes on.
// ensures: result == 2
leaves_inner_loop :: proc(n: int) -> int {
	count := 0
	for _ in 0 ..< 2 {
		for _ in 0 ..< 2 {
			_ = small_enough(n) or_break
		}
		count += 1
	}
	return count
}

// What is deferred runs on the way.
// ensures: result == 7
defers_then_leaves :: proc(n: int) -> int {
	kept := 0
	work: {
		defer kept = 7
		_ = small_enough(n) or_break work
	}
	return kept
}
