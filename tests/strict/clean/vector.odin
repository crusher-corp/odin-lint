// Vectors of numbers are numbers, and the builtins for them keep nothing.
package clean

import "base:intrinsics"
import "core:simd"

F32x4 :: #simd[4]f32

Body :: struct {
	at, speed: F32x4,
	hits:      u32,
}

step :: proc(bodies: []Body, dt: f32) -> f32 {
	total: F32x4
	scale := F32x4(dt)
	for &b in bodies {
		moved := simd.add(simd.mul(b.speed, scale), b.at)
		b.at = simd.select(simd.lanes_lt(moved, F32x4(0)), F32x4(0), moved)
		total = total + simd.shuffle(b.at, b.at, 3, 2, 1, 0)
		intrinsics.atomic_add(&b.hits, 1)
	}
	return simd.extract(total, 0) + simd.reduce_add_ordered(total)
}

last_lane :: proc(b: ^Body) -> f32 {
	return simd.extract(b.speed, 3)
}

claim :: proc(flag: ^u32) -> bool {
	old, done := intrinsics.atomic_compare_exchange_strong(flag, 0, 1)
	intrinsics.volatile_store(flag, intrinsics.volatile_load(flag) + old)
	return done
}
