// Code that the prover does not know. It has to say so on the line marked `want`, and must never call it proved.
package refused

import "core:slice"

// ensures: true
elsewhere :: proc(s: []int) -> []int {
	return slice.mapper(s, proc(x: int) -> int { return x }) // want
}

// ensures: result == m[1]
from_map :: proc(m: map[int]int) -> int {
	return m[1] // want
}

// prove
bits_of :: proc(x: f32) -> u32 {
	return transmute(u32)x // want
}

Shape :: union {
	int,
	f32,
}

// ensures: result >= 0
of_union :: proc(s: Shape) -> int {
	switch v in s { // want
	case int:
		return abs(v)
	case f32:
		return 0
	}
	return 1
}

// ensures: result == 2
last_first :: proc(kind: int) -> int {
	left, result := 0, 0
	switch kind {
	case 0:
		defer left = 3
		fallthrough // want
	case:
		result = 2
	}
	return result
}

Part :: struct {
	x: int,
}

Whole :: struct {
	part: Part,
	next: ^Whole,
}

Holder :: struct {
	kept: ^Part,
}

the_whole: Whole
the_holder: Holder

touch_both :: proc(p: ^Part, w: ^Whole) {
	p.x = 1
	w.part.x = 2
}

touch_global :: proc(p: ^Part) {
	the_whole.part.x = 2
	p.x = 1
}

touch_global_below :: proc(p: ^Part) {
	touch_global(p)
}

same_back :: proc(p: ^Part) -> ^Part {
	return p
}

keep :: proc(p: ^Part) {
	the_holder.kept = p
}

keep_in :: proc(p: ^Part, h: ^Holder) {
	h.kept = p
}

// ensures: w.part.x == 1
sees_the_whole :: proc(w: ^Whole) {
	touch_both(&w.part, w) // want
}

// ensures: w.part.x == 1
sees_the_global :: proc(w: ^Whole) {
	touch_global_below(&w.part) // want
}

// ensures: w.part.x == old(w.part.x)
gives_back :: proc(w: ^Whole) {
	p := same_back(&w.part) // want
	p.x = 1
}

// ensures: w.part.x == old(w.part.x)
kept :: proc(w: ^Whole) {
	keep(&w.part) // want
	the_holder.kept.x = 1
}

// ensures: w.part.x == old(w.part.x)
kept_in :: proc(w: ^Whole, h: ^Holder) {
	keep_in(&w.part, h) // want
	h.kept.x = 1
}

// ensures: w.part.x == old(w.part.x)
name_set_again :: proc(w: ^Whole, other: ^Part) {
	p := &w.part // want
	p = other
	p.x = 1
}

// ensures: result != nil
name_returned :: proc(w: ^Whole) -> ^Part {
	p := &w.part // want
	return p
}

// ensures: w.part.x == old(w.part.x)
name_kept :: proc(w: ^Whole) {
	p := &w.part // want
	the_holder.kept = p
	the_holder.kept.x = 1
}

// ensures: w.part.x == 1
name_sees_the_whole :: proc(w: ^Whole) {
	p := &w.part
	touch_both(p, w) // want
}

// ensures: w.part.x == old(w.part.x)
address_of_name :: proc(w: ^Whole) {
	p := &w.part // want
	pp := &p
	pp^.x = 1
}

few_turns :: proc(n: ^int) -> (int, bool) {
	n^ = min(n^, 20) + 1
	return n^, n^ < 5
}

// In its head it leaves this loop, in the last part of the head the one around it.
// prove
leaves_in_condition :: proc(n: ^int) -> int {
	count := 0
	for _ in 0 ..< 3 {
		for (few_turns(n) or_break) > 0 {} // want
		count = 1
	}
	return count
}

// prove
leaves_in_start :: proc(n: ^int) -> int {
	for _ in 0 ..< 3 {
		for i := few_turns(n) or_break; i < 6; i += 1 {} // want
	}
	return 0
}

next_end :: proc(n: ^int) -> int {
	n^ = min(n^, 20) + 1
	return 0
}

// The end is worked out at every turn, the first one too, and not once more before.
// prove
end_changes :: proc() -> int {
	n: int
	for _ in 0 ..< next_end(&n) {} // want
	return n
}

// Through a pointer the loop reads the length of a slice again at every turn: this one has two turns.
// prove
slice_shrinks :: proc(s: ^[]int) -> int {
	turns := 0
	for _ in s { // want
		turns += 1
		if len(s^) > 2 {
			s^ = s^[:2]
		}
	}
	return turns
}

Lists :: struct {
	left: []int,
}

// prove
named_slice_shrinks :: proc(l: ^Lists) -> int {
	turns := 0
	left := &l.left
	for _ in left { // want
		turns += 1
		if len(l.left) > 2 {
			l.left = l.left[:2]
		}
	}
	return turns
}
