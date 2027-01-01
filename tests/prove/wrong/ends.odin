package wrong

// Loops that may not end.

// prove
skips_the_step :: proc(s: []bool) -> int {
	i, n := 0, 0
	// invariant: 0 <= i && i <= len(s) && 0 <= n && n <= i
	// decreases: len(s) - i // want
	for i < len(s) {
		if !s[i] {
			continue
		}
		i += 1
		n += 1
	}
	return n
}

// prove
keeps_the_middle :: proc(s: []int, x: int) -> int {
	low, high := 0, len(s)
	// invariant: 0 <= low && low <= high && high <= len(s)
	// decreases: high - low // want
	for low < high {
		middle := low + (high - low) / 2
		if s[middle] < x {
			low = middle
		} else {
			high = middle
		}
	}
	return low
}

// Passes 0 if n is below it.
// prove
counts_past_zero :: proc(n: i8) -> int {
	n, turns := int(n), 0
	// decreases: n // want
	for n != 0 {
		n -= 1
		turns = n
	}
	return turns
}

// The last turn starts at -1, no lower.
// prove
counts_one_too_few :: proc(n: u8) -> int {
	last := 0
	// decreases: int(n) - i - 1 // want
	for i := 0; i <= int(n); i += 1 {
		last = i
	}
	return last
}

// prove
goes_up ::proc(n: u8) -> u8 {
	n := n
	// decreases: n // want
	for n > 3 {
		n ~= 1
	}
	return n
}

// prove
runs_after_its_end :: proc(n: u8) -> int {
	n, last := int(n), 0
	for i in 0 ..< n {
		// invariant: i <= n
		// decreases: n - i // want
		if n < 1000 {
			n += 1
		}
		last = i
	}
	return last
}

// prove
goes_back_out :: proc(n: u8) -> int {
	n, turns := int(n), 0
	// invariant: 0 <= n
	// decreases: n // want
	outer: for n > 0 {
		// decreases: 5 - i
		for i := 0; i < 5; i += 1 {
			if n == 7 && i == 3 {
				continue outer
			}
			turns = i
		}
		n -= 1
	}
	return turns
}

// decreases: 1 // want
no_loop :: proc() {}

// prove
not_above_a_loop :: proc(n: int) -> int {
	// decreases: n // want
	return n
}

// decrease: n // want
not_a_word :: proc() {}
