// Cases for tests/fuzz.sh. After `// prints:` stands what `checked.sh fuzz` must say about the procedure below it.
package fuzz_cases

import "core:os"

Account :: struct {
	owed, limit: int,
}

// prints: fails: most(xs = [0, 1])
// requires: len(xs) > 0
// ensures: forall i in 0..<len(xs): result >= xs[i]
most :: proc(xs: []int) -> int {
	return xs[0]
}

// Found only with the number 4711 from the code.
// prints: fails: rare(n = 4711)
// ensures: result != 1
rare :: proc(n: int) -> int {
	return n == 4711 ? 1 : 0
}

// prints: fails: move(from = &Account{owed = 0, limit = 0}, to = from, n = 1)
// requires: n >= 0 && n < 1000 && from.owed > -1000 && from.owed < 1000 && to.owed > -1000 && to.owed < 1000
// ensures: to.owed == old(to.owed) + n
move :: proc(from, to: ^Account, n: int) {
	from.owed -= n
	to.owed += n
}

// Goes on for too long with a large number, which breaks nothing.
// prints: called 5000 times, mostly with small numbers, as it takes too long with large ones
// ensures: result >= 0
counts :: proc(n: int) -> int {
	sum := 0
	for i in 0 ..< n {
		sum = (sum ~ i) & 0xFF
	}
	return sum
}

// Must never be called: it would write where a made-up name says.
// prints: not called: it needs files, which FUZZ_ALLOW=files allows
// ensures: result
keep :: proc(name: string) -> bool {
	return os.write_entire_file(name, "x") == nil
}

// prints: not called: none of 5000 made-up arguments met what it requires
// requires: n > 5 && n < 5
half :: proc(n: int) -> int {
	return n / 2
}

// What it asserts first is a requirement too.
// prints: fails: cut(n = 2, size = 2)
// ensures: result > 1
cut :: proc(n, size: int) -> int {
	assert(size > 1 && n >= size, "too little")
	return n / size
}

// prints: not called: it starts with an assert in which numbers may wrap around
// prove
mixed :: proc(n: u32) -> u32 {
	assert(n * 7 != 3) // wraps: a hash
	return n ~ 1
}

main :: proc() {}
