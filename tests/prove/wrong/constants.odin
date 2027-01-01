package wrong

// Procedures with constant parameters: what is wrong for some of the constants is wrong, whether the program has them or not.

Way :: enum {
	Up,
	Down,
	Level,
}

// requires: abs(x) < 1000
// ensures: result > x
only_up :: proc($WAY: Way, x: int) -> int {
	when WAY == .Up {
		return x + 1
	} else when WAY == .Down {
		return x - 1 // want
	} else {
		return 7 // want
	}
}

// prove
step_to :: proc($N: int, xs: []int) -> int {
	return N < len(xs) ? xs[N] : 0 // want
}

// requires: abs(x) < 1000
// ensures: LESS ==> result < x
either_way :: proc($LESS: bool, x: int) -> int {
	when LESS {
		return x - 1
	}
	return x + 1
}

// What the last of the calls below makes of it is not what the first one does.
// ensures: result < 5
takes_the_last :: proc() -> int {
	return either_way(false, 5) // want
}

// prove
takes_too_much :: proc() -> int {
	return either_way(true, 5) + either_way(false, 2000) // want
}

// ensures: old(n^) == n^
changes_if :: proc($CHANGES: bool, n: ^int) {
	when CHANGES {
		n^ = 3
	}
} // want

changes_unsaid :: proc($CHANGES: bool, n: ^int) {
	when CHANGES {
		n^ = 3
	}
}

// ensures: result == 1
changed_by_one :: proc() -> int {
	n := 1
	changes_unsaid(true, &n)
	changes_unsaid(false, &n)
	return n // want
}

// ensures: result == 300
made_with_u8 :: proc($N: u8) -> int {
	return int(N + 100) // want
}

constants_used :: proc(xs: []int) -> int {
	n: int
	changes_if(true, &n)
	changes_if(false, &n)
	return only_up(.Up, 1) + only_up(.Down, 1) + only_up(.Level, 1) + step_to(2, xs) + made_with_u8(100)
}

// ensures: result == 5
deferred_in_when :: proc() -> int {
	x := 1
	when ODIN_ARCH != .Unknown {
		defer x = 5
	}
	return x // want
}
