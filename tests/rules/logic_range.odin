package logic_range_cases

Kind :: enum {
	A,
	B,
	C,
}
Flag :: enum {
	Open,
	Done,
}
FIRST :: 0x10
LAST :: 0x20
WIDTH :: 8

// --- two comparisons ---

always :: proc(k: Kind) -> bool {
	return k != .A || k != .B // want
}

never :: proc(k: Kind) -> bool {
	return k == .A && k == .B // want
}

neither :: proc(k: Kind) -> bool {
	return k != .A && k != .B
}

outside_a_range :: proc(n: int) -> bool {
	return n < FIRST && n > LAST // want
}

in_a_range :: proc(n: int) -> bool {
	return n >= FIRST && n <= LAST
}

any_letter :: proc(r: rune) -> bool {
	return r >= 'a' || r <= 'z' // want
}

no_whole_number_between :: proc(n: int) -> bool {
	return n > 3 && n < 4 // want
}

a_float_between :: proc(x: f32) -> bool {
	return x > 3 && x < 4
}

a_float_or_nan :: proc(x: f32) -> bool {
	return x < 3 || x >= 3
}

two_limits :: proc(n: int) -> bool {
	return n > 3 && n > 30 // want
}

against_itself :: proc(a, b: int, done: bool) -> bool {
	if a < b && b < a { // want
		return true
	}
	return done && !done // want
}

in_and_out :: proc(f: bit_set[Flag], m: map[int]int) -> bool {
	if .Open in f && .Open not_in f { // want
		return true
	}
	return .Open in f && .Done not_in f
}

two_words :: proc(s: string) -> bool {
	return s == "yes" && s == "y" // want
}

one_of_two_words :: proc(s: string) -> bool {
	return s == "yes" || s == "y"
}

// --- the type ---

above_a_byte :: proc(b: u8) -> bool {
	return b > 255 // want
}

below_zero :: proc(n: uint, xs: []int) -> bool {
	if n < 0 { // want
		return true
	}
	return len(xs) < 0 // want
}

signed_below_zero :: proc(n: int, b: u8, xs: []int) -> bool {
	return n < 0 || b >= 255 || len(xs) <= 0
}

generic_below_zero :: proc(n: $T) -> bool {
	return n < 0
}

// --- bits ---

mask_without_the_bit :: proc(n: int) -> bool {
	return n & 4 == 2 // want
}

bits_always_there :: proc(n: int) -> bool {
	return n | 4 != 2 // want
}

mask_with_the_bit :: proc(n: int) -> bool {
	return n & 6 == 2 && n & 0xf00 != 0
}

shifted_out :: proc(a, b: u8) -> u16 {
	return u16(a << 8) | u16(b) // want
}

shifted_in_place :: proc(n: u32) -> u32 {
	n := n
	n >>= 32 // want
	return n
}

widened_first :: proc(a, b: u8) -> u16 {
	return u16(a) << WIDTH | u16(b) >> 4
}

// --- limits ---

limits_turned :: proc(n: int) -> int {
	return clamp(n, 10, 0) // want
}

one_answer :: proc(n: int) -> int {
	return min(0, max(10, n)) // want
}

same_twice :: proc(a, b: int) -> int {
	return max(a, a) // want
}

limits :: proc(n, a: int) -> int {
	return clamp(n, 0, 10) + min(10, max(0, n)) + max(n, a)
}

one_digit :: proc(b: u8) -> bool {
	return !(0 <= b && b < 10)
}
