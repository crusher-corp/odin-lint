package holds

// Loops that end.

// requires: 0 <= a && 0 <= b
// ensures: 0 <= result
greatest_divisor :: proc(a, b: int) -> int {
	a, b := a, b
	// invariant: 0 <= a && 0 <= b
	// decreases: b
	for b != 0 {
		a, b = b, a % b
	}
	return a
}

// prove
count_digits :: proc(n: u32) -> int {
	n, digits := n, 1
	for n >= 10 {
		// invariant: 1 <= digits
		// decreases: n
		n /= 10
		if digits < 10 {
			digits += 1
		}
	}
	return digits
}

// ensures: 0 <= result && result <= len(s)
first_not_below :: proc(s: []int, x: int) -> int {
	low, high := 0, len(s)
	// invariant: 0 <= low && low <= high && high <= len(s)
	// decreases: high - low
	for low < high {
		middle := low + (high - low) / 2
		if s[middle] < x {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low
}

// A turn may end early, as long as it got on.
// prove
count_set :: proc(s: []bool) -> int {
	i, n := 0, 0
	// invariant: 0 <= i && i <= len(s) && 0 <= n && n <= i
	// decreases: len(s) - i
	for i < len(s) {
		i += 1
		if !s[i - 1] {
			continue
		}
		n += 1
	}
	return n
}

// Left from inside.
// requires: 0 <= n
take_all :: proc(n: int) {
	n := n
	// invariant: 0 <= n
	// decreases: n
	for {
		if n == 0 {
			break
		}
		n -= 1
	}
}

// A turn that always leaves need not count down.
// prove
only_once :: proc(n: int) -> int {
	// decreases: 0
	for n > 3 {
		return n
	}
	return 3
}

// requires: 0 <= n
inner_loops :: proc(n: int) -> int {
	i, turns := 0, 0
	// invariant: 0 <= i && i <= n
	// decreases: n - i
	for i < n {
		k := i
		// invariant: 0 <= k && k <= i
		// decreases: k
		for k > 0 {
			k -= 1
		}
		i += 1
		turns = i
	}
	return turns
}

// prove
counts_its_turns :: proc(s: []u8) -> u8 {
	last: u8
	// decreases: len(s) - index
	for x in s {
		last = x
	}
	return last
}
