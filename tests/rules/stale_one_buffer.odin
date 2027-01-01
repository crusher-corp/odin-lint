// Planted cases for `stale`: a loop that keeps views of one buffer that every turn writes over.
package stale_one_buffer

import "core:fmt"
import "core:strings"

Row :: struct {
	name: string,
	n:    int,
}

appended :: proc() -> string {
	names: [dynamic]string
	defer delete(names)
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for i in 0 ..< 3 {
		strings.builder_reset(&b)
		fmt.sbprintf(&b, "unit %d", i)
		append(&names, strings.to_string(b)) // want
	}
	return strings.clone(names[0])
}

indexed :: proc(names: []string) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for i in 0 ..< 3 {
		strings.builder_reset(&b)
		fmt.sbprintf(&b, "unit %d", i)
		names[i] = strings.trim_space(strings.to_string(b)) // want
	}
}

by_reference :: proc(rows: []Row) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for &r, i in rows {
		strings.builder_reset(&b)
		fmt.sbprintf(&b, "unit %d", i)
		r.name = strings.to_string(b) // want
	}
}

in_a_literal :: proc(rows: ^[dynamic]Row, n: int) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	i := 0
	for i < n {
		fmt.sbprintf(&b, "unit %d", i)
		s := strings.to_string(b)
		append(rows, Row{name = s, n = i}) // want
		strings.builder_reset(&b)
		i += 1
	}
}

one_array :: proc() {
	names: [dynamic]string
	defer delete(names)
	buf: [64]u8
	for i in 0 ..< 3 {
		append(&names, fmt.bprintf(buf[:], "unit %d", i)) // want
	}
	fmt.println(names)
}

keys :: proc(words: []string, seen: ^map[string]int) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for w in words {
		strings.builder_reset(&b)
		strings.write_string(&b, w)
		key := strings.to_string(b)
		seen[key] = len(w) // want
	}
}

// --- right ---

copied :: proc(names: ^[dynamic]string) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for i in 0 ..< 3 {
		strings.builder_reset(&b)
		fmt.sbprintf(&b, "unit %d", i)
		append(names, strings.clone(strings.to_string(b)))
		s := strings.to_string(b)
		s = strings.clone(s)
		append(names, s)
	}
}

used_each_turn :: proc() {
	parts: [dynamic]string
	defer delete(parts)
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	last := ""
	for i in 0 ..< 3 {
		strings.builder_reset(&b)
		clear(&parts)
		fmt.sbprintf(&b, "unit %d", i)
		last = strings.to_string(b)
		append(&parts, last)
		fmt.println(parts)
	}
	fmt.println(last)
}

own_builder_each_turn :: proc(names: ^[dynamic]string) {
	for i in 0 ..< 3 {
		b := strings.builder_make()
		strings.builder_reset(&b)
		fmt.sbprintf(&b, "unit %d", i)
		append(names, strings.to_string(b))
	}
}

first_one :: proc(names: ^[dynamic]string, b: ^strings.Builder) {
	for i in 0 ..< 3 {
		strings.builder_reset(b)
		fmt.sbprintf(b, "unit %d", i)
		if i == 2 {
			append(names, strings.to_string(b^))
			break
		}
	}
}

bytes_out :: proc(out: ^[dynamic]u8) {
	buf: [64]u8
	for i in 0 ..< 3 {
		append(out, fmt.bprintf(buf[:], "unit %d", i))
	}
}

side_by_side :: proc(names: ^[3]string, buf: []u8) {
	at := 0
	for i in 0 ..< 3 {
		names[i] = fmt.bprintf(buf[at:], "unit %d", i)
		at += len(names[i])
	}
}

main :: proc() {
	names: [3]string
	rows: [dynamic]Row
	more: [dynamic]string
	seen: map[string]int
	fmt.println(appended())
	indexed(names[:])
	in_a_literal(&rows, 2)
	by_reference(rows[:])
	one_array()
	keys(names[:], &seen)
	copied(&more)
	used_each_turn()
	own_builder_each_turn(&more)
	b: strings.Builder
	first_one(&more, &b)
	out: [dynamic]u8
	bytes_out(&out)
	buf: [200]u8
	side_by_side(&names, buf[:])
}
