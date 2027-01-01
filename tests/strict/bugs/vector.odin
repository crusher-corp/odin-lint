// Vectors, and the builtin procedures that read and write through a pointer.
package bugs

import "base:intrinsics"
import "core:fmt"
import "core:simd"

F32x4 :: #simd[4]f32

pointer_in_vector :: proc() {
	p := new(u64)
	v := transmute(#simd[2]u64)[2]^u64{p, p} // want
	free(p)
	fmt.println((transmute([2]^u64)v)[0]^) // want
}

vector_freed :: proc() {
	v := new(F32x4)
	free(v)
	fmt.println(simd.extract(v^, 0)) // want
}

vector_moved_in_map :: proc() {
	m: map[int]F32x4
	m[1] = {1, 2, 3, 4}
	p := &m[1]
	for i in 2 ..< 200 {
		m[i] = simd.neg(p^) // want
	}
	delete(m)
}

// A parameter that matches the lanes of a vector still names what is in them.
kept_twice :: proc(x: $T/#simd[$N]$E, p: ^E) -> [2]^E {
	return {p, p}
}

pattern_keeps :: proc() {
	p := new(f32)
	a := kept_twice(F32x4{}, p)
	free(p)
	fmt.println(a[1]^) // want
}

loaded_after_free :: proc() {
	p := new(int)
	free(p)
	fmt.println(intrinsics.volatile_load(p)) // want
}

added_after_free :: proc() {
	s := make([]u32, 4)
	p := &s[1]
	delete(s)
	fmt.println(intrinsics.atomic_add(p, 7)) // want
}

// The load hands out the pointer that the slot holds.
pointer_loaded :: proc() {
	slot := new(int)
	p := intrinsics.volatile_load(&slot) // want
	free(slot)
	fmt.println(p^)
}

pointer_exchanged :: proc(at: ^^Item) -> ^Item {
	return intrinsics.atomic_exchange(at, nil) // want
}

union_loaded :: proc() {
	Held :: union {
		int,
		^int,
	}
	p := new(int)
	u: Held = p
	v := intrinsics.volatile_load(&u) // want
	free(p)
	fmt.println(v.(^int)^)
}

Counted :: struct {
	n: ^int,
}

count_up :: proc(c: ^Counted) {
	intrinsics.atomic_add(c.n, 1)
}

counted_after_free :: proc() {
	c := Counted{new(int)}
	free(c.n)
	count_up(&c) // want
}

counted_in_loop :: proc() {
	p := new(int)
	for _ in 0 ..< 2 {
		intrinsics.atomic_sub(p, 1) // want
		free(p) // want
	}
}

loaded_in_defer :: proc() {
	p := new(int)
	defer fmt.println(intrinsics.volatile_load(p)) // want
	free(p)
}

freed_in_value :: proc() {
	p := new(int)
	intrinsics.volatile_store(p, free_and_count(p)) // want
}

free_and_count :: proc(p: ^int) -> int {
	free(p)
	return 3
}

freed_on_early_return :: proc(stop: bool) -> int {
	p := new(int)
	if stop {
		free(p)
	}
	return intrinsics.atomic_load(p) // want
}

// Another name for a builtin hides which one it is.
min :: intrinsics.mem_zero

alias_of_builtin :: proc() {
	p := new(int)
	min(p, 8) // want
	free(p)
}
