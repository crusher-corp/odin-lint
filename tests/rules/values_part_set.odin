package values_part_set

import "core:fmt"
import "core:slice"

// --- an array declared with `---`, set in part and read whole ---

digits :: proc(number: int) -> (sum: int) {
	buf: [8]int = ---
	n, count := number, 0
	for n > 0 {
		buf[count] = n % 10
		n /= 10
		count += 1
	}
	for d in buf {sum += d} // want
	return
}

evens :: proc(xs: [8]int) -> int {
	found: [8]int = ---
	count := 0
	for x in xs {
		if x % 2 != 0 {continue}
		found[count] = x
		count += 1
	}
	return slice.max(found[:]) // want
}

guarded :: proc(xs: []int) {
	kept: [4]int = ---
	count := 0
	for x in xs {
		if count < len(xs) && x > 0 {
			kept[count] = x
			count += 1
		}
	}
	fmt.println(kept) // want
}

copied :: proc(xs: []int) -> (sum: int) {
	own: [16]int = ---
	for x, i in xs {own[i] = x}
	for x in own {sum += x} // want
	return
}

two_of_three :: proc() -> (sum: f32) {
	at: [3]f32 = ---
	at[0] = 1
	at[2] = 3
	for a in at {sum += a} // want
	return
}

letters :: proc(text: string) {
	buf: [32]u8 = ---
	count := 0
	for i in 0 ..< len(text) {
		if text[i] == ' ' {continue}
		buf[count] = text[i]
		count += 1
	}
	fmt.println(string(buf[:])) // want
}

// --- right ---

digits_cut :: proc(number: int) -> (sum: int) {
	buf: [8]int = ---
	n, count := number, 0
	for n > 0 {
		buf[count] = n % 10
		n /= 10
		count += 1
	}
	for d in buf[:count] {sum += d}
	return
}

digits_zeroed :: proc(number: int) -> (sum: int) {
	buf: [8]int
	n, count := number, 0
	for n > 0 {
		buf[count] = n % 10
		n /= 10
		count += 1
	}
	for d in buf {sum += d}
	return
}

padded :: proc(number: int) -> (sum: int) {
	buf: [8]int = ---
	n, count := number, 0
	for count < 8 {
		buf[count] = n % 10
		n /= 10
		count += 1
	}
	for d in buf {sum += d}
	return
}

rest_filled :: proc(xs: []int) -> (sum: int) {
	buf: [8]int = ---
	count := 0
	for x in xs {
		buf[count] = x
		count += 1
	}
	slice.fill(buf[count:], 0)
	for d in buf {sum += d}
	return
}

all_of_them :: proc(xs: [8]int) -> (sum: int) {
	buf: [8]int = ---
	count := 0
	for x in xs {
		buf[count] = x * 2
		count += 1
	}
	for d in buf {sum += d}
	return
}

by_index :: proc(xs: [8]int) -> (sum: int) {
	buf: [8]int = ---
	for x, i in xs {buf[i] = x * 2}
	for d in buf {sum += d}
	return
}

only_if_full :: proc(xs: []int) -> (sum: int) {
	buf: [8]int = ---
	count := 0
	for x in xs {
		buf[count] = x
		count += 1
	}
	if count == 8 {
		for d in buf {sum += d}
	}
	return
}

length_known :: proc(xs: []int) -> (sum: int) {
	assert(len(xs) == 8)
	buf: [8]int = ---
	for x, i in xs {buf[i] = x}
	for d in buf {sum += d}
	return
}

stops_at_count :: proc(xs: []int) -> (sum: int) {
	buf: [8]int = ---
	count := 0
	for x in xs {
		if x < 0 {continue}
		buf[count] = x
		count += 1
	}
	for d, i in buf {
		if i >= count {break}
		sum += d
	}
	return
}

filled_by_another :: proc(xs: []int) -> (sum: int) {
	buf: [8]int = ---
	copy(buf[:], xs)
	buf[0] = 1
	for d in buf {sum += d}
	return
}

three_of_three :: proc() -> (sum: f32) {
	at: [3]f32 = ---
	at[0], at[1] = 1, 2
	at[2] = 3
	for a in at {sum += a}
	return
}

main :: proc() {
	xs := [8]int{1, 2, 3, 4, 5, 6, 7, 8}
	fmt.println(digits(12), evens(xs), copied(xs[:]), two_of_three(), digits_cut(12), digits_zeroed(12))
	fmt.println(padded(12), rest_filled(xs[:]), all_of_them(xs), by_index(xs), only_if_full(xs[:]))
	fmt.println(length_known(xs[:]), stops_at_count(xs[:]), filled_by_another(xs[:]), three_of_three())
	guarded(xs[:])
	letters("a b")
}
