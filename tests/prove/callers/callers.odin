package callers

// Callers without a contract. What they hand over is wrong at every line marked `want`, and nowhere else. What
// `-prove:all` says of a call stands behind `call:`.

// requires: n > 0
// ensures: result >= 1
half_up :: proc(n: int) -> int {
	return (n - 1) / 2 + 1
}

// requires: 0 <= i && i < len(s)
at :: proc(s: []int, i: int) -> int {
	return s[i]
}

// requires: lo <= hi
// ensures: lo <= result && result <= hi
within :: proc(x, lo, hi: int) -> int {
	return x < lo ? lo : x > hi ? hi : x
}

// prove
set :: proc(p: ^int) {
	p^ = 1
}

// requires: v >= 0
set_to :: proc(p: ^int, v: int) {
	p^ = v
}

constant_bad :: proc() -> int {
	return half_up(0) // want // call: broken
}

constant_good :: proc() -> int {
	return half_up(3) // call: shown
}

from_parameter :: proc(n: int) -> int {
	return half_up(n) // call: open // requires: n > 0
}

checked_first :: proc(n: int) -> int {
	if n <= 0 {
		return 0
	}
	return half_up(n) // call: shown
}

checked_wrong :: proc(n: int) -> int {
	if n > 0 {
		return 0
	}
	return half_up(n) // want // call: broken
}

// Only the way through the `else` breaks it.
one_way :: proc(up: bool) -> int {
	n := 4
	if up {
		n = 2
	} else {
		n = -2
	}
	return half_up(n) // want // call: broken
}

// Zero is never ruled out, but nothing here says that it comes.
checked_half :: proc(n: int) -> int {
	if n < 0 {
		return 0
	}
	return half_up(n) // call: open // requires: !(n < 0) ==> n > 0
}

by_kind :: proc(kind: int) -> int {
	n: int
	switch kind {
	case 1:
		n = 1
	case 2:
		n = 0
	case:
		n = 7
	}
	return half_up(n) // want // call: broken
}

// The last turn goes one too far.
sum_too_far :: proc(s: []int) -> int {
	sum := 0
	for i in 0 ..= len(s) {
		sum += at(s, i) // want // call: broken
	}
	return sum
}

sum_right :: proc(s: []int) -> int {
	sum := 0
	for i in 0 ..< len(s) {
		sum += at(s, i) // call: shown
	}
	return sum
}

sum_from_before :: proc(s: []int) -> int {
	sum := 0
	for i in 0 ..< len(s) {
		sum += at(s, i - 1) // want // call: broken
	}
	return sum
}

// It stops in time, the prover only does not see it.
stops_in_time :: proc(s: []int) -> int {
	sum := 0
	for i in 0 ..= len(s) {
		if i == len(s) {
			break
		}
		sum += at(s, i) // call: shown
	}
	return sum
}

first_of :: proc(s: []int) -> int {
	return at(s, 0) // call: open // requires: 0 <= 0 && 0 < len(s)
}

first_of_none :: proc() -> int {
	s: []int
	return at(s, 0) // want // call: broken
}

// What is broken at a call is not known after it.
after_a_wrong_one :: proc(n: int) -> int {
	a := half_up(-5) // want // call: broken
	b := half_up(a) // call: open
	return a + b
}

uses_what_is_ensured :: proc() -> int {
	a := half_up(5) // call: shown
	return half_up(a) // call: shown
}

// The sum can wrap around.
can_wrap :: proc(n: int) -> int {
	if n < 0 {
		return 0
	}
	return half_up(n + 1) // call: open
}

// Through one procedure without a contract.
pass_on :: proc(n: int) -> int {
	return half_up(n - 1) // call: open // requires: (n - 1) > 0
}

through_one_bad :: proc() -> int {
	return pass_on(1) // want
}

through_one_good :: proc() -> int {
	return pass_on(2)
}

no_pointer :: proc() {
	set_to(nil, 3) // want // call: broken
}

// Nothing is required but the pointer, which is not looked at.
no_pointer_alone :: proc() {
	set(nil)
}

never_run :: proc() -> int {
	if false {
		return half_up(0) // call: shown
	}
	return 0
}

nameless :: proc(s: []int) {
	f := proc(n: int) -> int {
		return half_up(-3) // want // call: broken
	}
	_ = f
}

// requires: n > 0
early :: proc "contextless" (n: int) -> int {
	return n
}

at_start := early(0) // want // call: broken

Kind :: enum {
	A,
	B,
}

// requires: k == .A
only_a :: proc(k: Kind) -> int {
	return 1
}

from_a_number :: proc(x: int) -> int {
	return only_a(Kind(1)) // want // call: broken
}

// The program stops before the call.
asserted :: proc(n: int) -> int {
	assert(n > 0)
	return half_up(n) // call: shown
}

// The prover does not understand all of it, but the call by itself is enough.
not_understood :: proc(x: any) -> int {
	switch v in x {
	case int:
		return half_up(-1) // want // call: broken
	case u8:
		return half_up(4) // call: shown
	}
	n := 3
	return half_up(n) // call: open
}

// Three together.
mixed :: proc(x: int) -> int {
	return within(x, 3, 2) // want // call: broken
}

mixed_good :: proc(x, a: int) -> int {
	return within(x, a, max(a, 9)) // call: shown
}

Ring :: struct {
	// invariant: 0 <= head && head < 8
	head: int,
}

// prove
step :: proc(r: ^Ring) {
	r.head = (r.head + 1) % 8
}

broken_ring :: proc() {
	r := Ring{head = 9}
	step(&r) // want // call: broken
}

good_ring :: proc() {
	r := Ring{head = 7}
	step(&r) // call: shown
	step(&r) // call: shown
}

given_ring :: proc(r: ^Ring) {
	step(r) // call: open // prove
}

Handler :: proc(n: int)

// The handler may stop the program, so the branch is not a way to the call.
handled :: proc(n: int, handler: Handler) -> int {
	if n <= 0 {
		handler(n)
	}
	return half_up(n) // call: open // requires: n > 0
}

stop :: proc(text: string) -> ! {
	panic(text)
}

stopped :: proc(n: int) -> int {
	if n <= 0 {
		stop("not above zero")
	}
	return half_up(n) // call: shown
}

// What a float gives that does not fit is not known.
from_big_float :: proc() -> int {
	x: f32 = 1e30
	return half_up(int(x)) // call: open
}

from_small_float :: proc() -> int {
	x: f32 = 0.5
	return half_up(int(x)) // want // call: broken
}

// It wraps around, which is no mistake by itself.
wrapped :: proc() -> int {
	n := max(int)
	n += 1
	return half_up(n) // want // call: broken
}

two_further :: proc(n: int) -> int {
	return pass_on(n)
}

through_two_bad :: proc() -> int {
	return two_further(1) // want
}
