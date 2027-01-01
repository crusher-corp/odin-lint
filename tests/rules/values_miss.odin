package values_miss

import "core:strings"

find :: proc(xs: []int, x: int) -> int {
	for v, i in xs {
		if v == x {return i}
	}
	return -1
}

first_space :: proc(s: string) -> string {
	at := strings.index(s, " ")
	return s[:at] // want
}

found_in_place :: proc(xs: []int) -> int {
	return xs[find(xs, 3)] // want
}

found_then_used :: proc(xs: []int) -> int {
	at := find(xs, 3)
	return xs[at] // want
}

cut_from_last :: proc(s: string) -> string {
	return s[strings.last_index(s, "/"):] // want
}

looked_at :: proc(s: string) -> string {
	at := strings.index(s, " ")
	if at < 0 {return s}
	return s[:at]
}

after_last :: proc(s: string) -> string {
	return s[strings.last_index(s, "/") + 1:]
}

looked_at_by_choice :: proc(s: string) -> string {
	at := strings.index_byte(s, ' ')
	return at == -1 ? s : s[:at]
}

replaced_on_a_miss :: proc(s: string) -> string {
	at := strings.index(s, " ")
	if at == -1 {at = len(s)}
	return s[:at]
}

is_key :: proc(names: map[int]string, xs: []int) -> string {
	return names[find(xs, 3)]
}
