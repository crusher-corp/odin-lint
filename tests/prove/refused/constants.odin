package refused

// Procedures with constant parameters of which more than a number depends on the constant.

// ensures: result == N
length_of_it :: proc($N: int) -> int { // want
	xs: [N]int
	return len(xs)
}

// ensures: result == 1
without_a_size :: proc($N: uint) -> int { // want
	return (1 << N) >> N
}

// ensures: result == N
constant_of_it :: proc($N: int) -> int { // want
	TWICE :: N * 2
	return TWICE / 2
}

// ensures: true
made_exactly :: proc($F: f32) -> bool { // want
	return F / 3 * 3 == F
}

// ensures: true
rounded_once :: proc($N: int) -> f32 { // want
	return f32(N) / 3
}

// ensures: result == (ON ? 1 : 2)
named_in_when :: proc($ON: bool) -> int { // want
	when ON {
		x := 1
	} else {
		x := 2
	}
	return x
}

// ensures: true
deferred_in_when :: proc($ON: bool, n: ^int) { // want
	when ON {
		defer n^ = 1
	}
}

// ensures: true
type_by_it :: proc($ON: bool) -> int { // want
	x := 1 when ON else 2
	return x
}

// ensures: true
half_of_it :: proc($ON: bool) -> int { // want
	when ON {
		x := 1
		return x
	} else {
		x := 2
		return x
	}
}

// ensures: result == N
nobody_calls_it :: proc($N: int) -> int { // want
	x := N
	return x
}

// ensures: true
kept_for_each :: proc($N: int) -> int {
	@(static) seen: int // want
	seen += N
	return seen
}

constants_used :: proc(n: ^int) -> int {
	deferred_in_when(true, n)
	deferred_in_when(false, n)
	x := length_of_it(4) + without_a_size(3) + constant_of_it(3) + int(rounded_once(2)) + named_in_when(true)
	return x + named_in_when(false) + type_by_it(true) + type_by_it(false) + half_of_it(true) + int(made_exactly(2)) + kept_for_each(2)
}
