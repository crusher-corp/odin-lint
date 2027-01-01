package holds

// Procedures with constant parameters are proved for every value of them. What a `when` defers waits for the end of what
// the `when` stands in.

Way :: enum {
	Up,
	Down,
	Level,
}

// requires: abs(x) < 1000
// ensures: WAY == .Up ==> result == x + BY
// ensures: WAY == .Down ==> result == x - int(BY)
// ensures: WAY == .Level ==> result == 0
moved :: proc($WAY: Way, $BY: u8, x: int) -> int {
	when WAY == .Up {
		up := x + int(BY)
		return up
	} else when WAY == .Down {
		down := x - int(BY)
		return down
	} else {
		return 0
	}
}

// requires: N > 0
// requires: len(xs) >= N
// ensures: forall i in 0..<N: xs[i] == (ZERO ? 0 : value)
// ensures: forall i in N..<len(xs): xs[i] == old(xs[i])
fill_first :: proc($N: int, $ZERO: bool, xs: []int, value: int) {
	// invariant: forall i in 0..<k: xs[i] == (ZERO ? 0 : value)
	// invariant: forall i in k..<len(xs): xs[i] == old(xs[i])
	for k in 0 ..< N {
		when ZERO {
			xs[k] = 0
		} else {
			xs[k] = value
		}
	}
}

// requires: N >= 0
// ensures: result == N
counted_down :: proc($N: int) -> int {
	when N > 0 {
		return 1 + counted_down(N - 1)
	} else {
		return N
	}
}

// requires: BITS < 32
// ensures: result == x & ((1 << BITS) - 1)
low_bits :: proc(x: u32, $BITS: uint) -> u32 {
	return x & (u32(1) << BITS - 1)
}

// ensures: result == 7 + 5 + 3 + 5
constants_used :: proc() -> int {
	xs: [4]int
	fill_first(2, false, xs[:], 7)
	fill_first(1, true, xs[:], 7)
	return xs[1] + moved(.Up, 4, 1) + moved(.Down, x = 9, BY = 9) + moved(.Level, 1, 9) + counted_down(3) + int(low_bits(0xfd, 3))
}

// ensures: result == 1
deferred_in_when :: proc() -> int {
	x := 1
	when ODIN_ARCH != .Unknown {
		defer x = 5
	}
	return x
}

// ensures: g.size == 8
deferred_late :: proc(g: ^Grid_Like) {
	when ODIN_ARCH != .Unknown {
		defer g.size = 8
	}
	g.size = 2
}

Grid_Like :: struct {
	size: int,
}
