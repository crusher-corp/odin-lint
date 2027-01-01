package refused

// prove
counts_by_a_half :: proc(x: f64) -> f64 {
	x := x
	// decreases: x // want
	for x > 1 {
		x /= 2
	}
	return x
}

// prove
counts_by_nothing :: proc(n: int) -> int {
	n := n
	// decreases: what_is_left // want
	for n > 0 {
		n -= 1
	}
	return n
}
