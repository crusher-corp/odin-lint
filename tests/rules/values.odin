package values_cases

import "core:fmt"
import "core:os"

Hit :: struct {
	damage: int,
}
Miss :: struct {}
Event :: union {
	Hit,
	Miss,
}
Lists :: struct {
	items: [dynamic]int,
	more:  []int,
}
Side :: enum {
	Left,
	Right,
}

// --- `---` ---

unset_read :: proc() -> int {
	x: int = ---
	return x // want
}

unset_on_one_path :: proc(a: bool) -> f32 {
	speed: f32 = ---
	if a {
		speed = 2
	}
	return speed // want
}

unset_counted_up :: proc(xs: []int) -> int {
	sum: int = ---
	for x in xs {
		sum += x // want
	}
	return sum // want
}

unset_pointer :: proc() -> int {
	p: ^int = ---
	return p^ // want
}

set_on_both_paths :: proc(a: bool) -> int {
	x: int = ---
	if a {
		x = 1
	} else {
		x = 2
	}
	return x
}

set_or_left :: proc(a: int) -> int {
	x: int = ---
	switch a {
	case 0:
		x = 1
	case 1:
		x = 2
	case:
		return 0
	}
	return x
}

set_through_address :: proc() -> int {
	x: int = ---
	fill(&x)
	return x
}

fill :: proc(x: ^int) {
	x^ = 3
}

buffer_unset :: proc() -> int {
	buf: [64]u8 = ---
	return len(fmt.bprint(buf[:], 12))
}

// --- past the end ---

next_past :: proc(xs: []int) -> bool {
	for i in 0 ..< len(xs) {
		if xs[i] > xs[i + 1] { 	// want
			return false
		}
	}
	return true
}

next_of_item :: proc(xs: []int) -> (sum: int) {
	for x, i in xs {
		sum += x * xs[1 + i] // want
	}
	return
}

full_range :: proc(xs: [dynamic]int) -> (sum: int) {
	for i in 0 ..= len(xs) {
		sum += xs[i] // want
	}
	return
}

before_start :: proc(s: Lists) -> (sum: int) {
	for i in 0 ..< len(s.more) {
		sum += s.more[i] - s.more[i - 1] // want
	}
	return
}

two_past :: proc(xs: []int) -> (sum: int) {
	for i in 0 ..< len(xs) - 1 {
		sum += xs[i + 2] // want
	}
	return
}

last_item :: proc(xs: []int) -> int {
	return xs[len(xs)] // want
}

in_both_rooms :: proc(xs: []int) -> (sum: int) {
	for i in 0 ..< len(xs) - 1 {
		sum += xs[i + 1] - xs[i]
	}
	for i in 1 ..< len(xs) {
		sum += xs[i] - xs[i - 1]
	}
	for i in 1 ..= len(xs) {
		sum += xs[i - 1] + xs[len(xs) - i]
	}
	return sum + xs[len(xs) - 1]
}

looked_first :: proc(xs: []int) -> (sum: int) {
	for x, i in xs {
		if i + 1 < len(xs) && xs[i + 1] == x {
			sum += xs[i + 1]
		}
		sum += i > 0 ? xs[i - 1] : 0
		if i == len(xs) - 1 {
			break
		}
		sum += xs[i + 1]
	}
	return
}

exits_at_last :: proc(xs: []int) {
	for x, i in xs {
		if i == len(xs) - 1 {
			os.exit(x)
		}
		fmt.println(xs[i + 1])
	}
}

inner_loop_leaves_itself :: proc(xs, ys: []int) -> (sum: int) {
	for i in 0 ..< len(xs) {
		for y in ys {
			if y == 0 {
				break
			}
			sum += y
		}
		sum += xs[i + 1] // want
	}
	return
}

other_list :: proc(xs: []int) -> []int {
	sums := make([]int, len(xs) + 1)
	for x, i in xs {
		sums[i + 1] = sums[i] + x
	}
	return sums
}

grows_meanwhile :: proc(s: ^Lists) {
	xs: [dynamic]int
	append(&xs, 1)
	for i in 0 ..< len(xs) {
		append(&xs, 2)
		fmt.println(xs[i + 1])
	}
	for i in 0 ..< len(s.items) {
		grow(s)
		fmt.println(s.items[i + 1])
	}
}

grow :: proc(s: ^Lists) {
	append(&s.items, 1)
}

new_key :: proc(ids: ^map[int]string, name: string) -> string {
	ids[len(ids)] = name
	return ids[len(ids)]
}

zero_after_end :: proc(xs: []u8) -> bool {
	#no_bounds_check {
		return xs[len(xs)] == 0
	}
}

// --- empty lists ---

largest :: proc(xs: []int) -> int {
	most := xs[0]
	for x in xs {
		most = max(most, x)
	}
	return most
}

average :: proc(xs: []int) -> int {
	sum := 0
	for x in xs {
		if x < 0 {
			continue
		}
		sum += x
	}
	return sum / len(xs)
}

average_or_zero :: proc(xs: []int) -> int {
	if len(xs) == 0 {
		return 0
	}
	return largest(xs) / len(xs)
}

first_or_zero :: proc(xs: []int) -> int {
	return len(xs) > 0 ? xs[0] : 0
}

corner :: proc(at: [3]int) -> int {
	return at[0]
}

empty_handed_over :: proc() {
	none: [dynamic]int
	fmt.println(largest(none[:])) // want
	fmt.println(average(nil)) // want
	fmt.println(average(xs = {})) // want
	fmt.println(average_or_zero(none[:]), first_or_zero(nil), corner({}))
}

empty_here :: proc() -> int {
	made := make([dynamic]int)
	defer delete(made)
	return made[0] // want
}

empty_divides :: proc(total: int) -> int {
	names: []string
	return total / len(names) // want
}

filled_first :: proc(more: bool, given: []int) -> int {
	xs: [dynamic]int
	append(&xs, 4)
	ys: []int
	if more {
		ys = given
	}
	zs: []int
	zs = given
	return xs[0] + largest(ys) + largest(zs) + average(xs[:])
}

looked_at :: proc() -> int {
	xs: []int
	if len(xs) > 0 {
		return xs[0]
	}
	return 0
}

previous_turn :: proc(rows: [][]int) -> (sum: int) {
	before: []int
	for row, i in rows {
		if i > 0 {
			sum += before[0]
		}
		before = row
	}
	return
}

// --- unions ---

damage_of :: proc(e: Event) -> int {
	return e.(Hit).damage
}

damage_or_zero :: proc(e: Event) -> int {
	hit, ok := e.(Hit)
	return ok ? hit.damage : (e.(Hit) or_else Hit{}).damage
}

hit_of :: proc(e: Event) -> (Hit, bool) {
	return e.(Hit)
}

damage_if_hit :: proc(e: Event) -> int {
	#partial switch _ in e {
	case Hit:
		return e.(Hit).damage
	}
	return 0
}

wrong_variant :: proc() {
	miss := Miss{}
	e: Event = miss
	nothing: Event
	fmt.println(damage_of(Miss{})) // want
	fmt.println(damage_of(miss)) // want
	fmt.println(damage_of(e)) // want
	fmt.println(damage_of(nothing)) // want
	fmt.println(e.(Hit)) // want
}

wrong_maybe :: proc() -> int {
	m: Maybe(int)
	return m.? // want
}

right_variant :: proc(a: bool, given: Event) {
	hit := Hit{2}
	e: Event = hit
	either: Event = Miss{}
	if a {
		either = Hit{1}
	}
	fmt.println(
		damage_of(Hit{3}),
		damage_of(hit),
		damage_of(e),
		damage_of(either),
		damage_of(given),
	)
	fmt.println(damage_or_zero(Miss{}), damage_if_hit(Miss{}), damage_or_zero(nil))
	fmt.println(hit_of(Miss{}))
	m: Maybe(int) = 3
	fmt.println(m.?, e.(Hit))
	v: any = 3
	fmt.println(v.(int))
}
