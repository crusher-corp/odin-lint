package logic_copy_cases

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"

Vec :: struct {
	x, y, z: f32,
}

// --- copied lines ---

lower :: proc(a, b: Vec) -> (lo: Vec) {
	lo.x = min(a.x, b.x)
	lo.y = min(a.y, b.x) // want
	lo.z = min(a.z, b.z)
	return
}

taken :: proc(v: Vec) -> (x, y, z: f32) {
	x = v.x
	y = v.y
	z = v.y // want
	return
}

taken_by_number :: proc(v: [3]f32) -> (o: [3]f32) {
	o[0] = v[0]
	o[1] = v[1]
	o[2] = v[1] // want
	return
}

same_place :: proc(a, b: Vec) -> bool {
	return a.x == b.x && a.y == b.x && a.z == b.z // want
}

taken_in_turn :: proc(v: Vec) -> (x, y, z: f32) {
	x = v.y
	y = v.z
	z = v.x
	return
}

corners :: proc(a, b: Vec) -> [4][2]f32 {
	return {{a.x, a.y}, {b.x, a.y}, {b.x, b.y}, {a.x, b.y}}
}

twice_the_height :: proc(v: Vec) -> Vec {
	return {v.x, v.y, v.y} // want
}

flat :: proc(v: Vec) -> Vec {
	return {v.x, v.x, v.x}
}

// The rows of a turned matrix: the `x` of `m.x` is another one than that in `a.x`.
turned :: proc(a, b, c: Vec) -> [3][3]f32 {
	x, y, z := a, b, c
	return {{x.x, y.x, z.x}, {x.y, y.y, z.y}, {x.z, y.z, z.z}}
}

Span :: struct {
	kind:     int,
	from, to: int,
}

empty_span :: proc(s: Span) -> Span {
	return {kind = s.kind, from = s.from, to = s.from}
}

// --- arguments ---

area :: proc(width, height: int, name: string) -> int {
	fmt.println(name)
	return width * height
}

area_turned :: proc(width, height: int) -> int {
	return area(height, width, "turned") // want
}

area_right :: proc(width, height: int) -> int {
	return area(width, height, "right") + area(height, height, "square")
}

area_both_ways :: proc(width, height: int) -> int {
	return area(width, height, "right") + area(height, width, "turned")
}

// The angle from the y axis.
bearing :: proc(v: Vec) -> f32 {
	return math.atan2(v.x, v.y)
}

needle_first :: proc(s, substr: string) -> bool {
	return strings.contains(substr, s) // want
}

// --- calls ---

said :: proc(a, b: int, args: []any) {
	fmt.printfln("%d and %d", a) // want
	fmt.printf("%d\n", a, b) // want
	fmt.printfln("%d and %d, %.2f%%", a, b, 3.5)
	fmt.printfln("%*d {}", a, b)
	fmt.printf("%d %d", ..args)
	fmt.printf("%v\n", a, flush = false)
}

copied :: proc(a, b: []int, c, d: []byte, p, q: ^Vec) {
	mem.copy(raw_data(a), raw_data(b), len(a)) // want
	mem.copy(p, q, size_of(p)) // want
	mem.copy(raw_data(c), raw_data(d), len(c))
	mem.copy(raw_data(a), raw_data(b), len(a) * size_of(int))
	mem.copy(p, q, size_of(p^))
	mem.set(raw_data(c), 1, len(a)) // a byte for each of them
}

stem :: proc(name: string) -> string {
	return strings.trim_right(name, ".odin") // want
}

digits :: proc(s: string) -> string {
	return strings.trim_left(s, "0123456789abcdefABCDEF")
}

trimmed :: proc(name: string) -> string {
	return strings.trim_suffix(strings.trim(name, " \t\r\n"), ".odin")
}
