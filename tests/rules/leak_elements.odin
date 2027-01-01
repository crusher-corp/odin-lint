package leak_elements

import "core:fmt"
import "core:strings"

Item :: struct {
	name:  string,
	count: int,
}

bug_direct :: proc() {
	names: [dynamic]string
	for i in 0 ..< 3 {append(&names, fmt.aprintf("n%d", i))} // want
	fmt.println(names[:])
	delete(names)
}

bug_defer :: proc(a: string) -> int {
	names := make([dynamic]string)
	defer delete(names)
	append(&names, strings.clone(a)) // want
	total := 0
	for name in names {
		if name == "x" {total += 1}
		total += len(name)
	}
	return total
}

bug_field :: proc(a: string) -> int {
	items: [dynamic]Item
	defer delete(items)
	append(&items, Item{name = strings.clone(a), count = 2}) // want
	total := 0
	for item in items {
		total += item.count
	}
	return total + items[0].count
}

bug_variable :: proc(a: string) {
	names: [dynamic]string
	defer delete(names)
	copied := strings.clone(a)
	if copied == "" {
		delete(copied)
		return
	}
	append(&names, copied) // want
	fmt.println(len(names))
}

bug_key :: proc(a: string) -> bool {
	seen: map[string]int
	defer delete(seen)
	seen[strings.clone(a)] = 1 // want
	return "x" in seen
}

bug_value :: proc(a: string) {
	m: map[int]string
	defer delete(m)
	m[1] = strings.clone(a) // want
	fmt.println(m[1])
}

freed :: proc(a: string) {
	names: [dynamic]string
	append(&names, strings.clone(a))
	for name in names {delete(name)}
	delete(names)
}

freed_index :: proc(a: string) {
	names: [dynamic]string
	defer delete(names)
	append(&names, strings.clone(a))
	for i in 0 ..< len(names) {delete(names[i])}
}

freed_field :: proc(a: string) {
	items: [dynamic]Item
	defer delete(items)
	append(&items, Item{name = strings.clone(a)})
	for item in items {delete(item.name)}
}

freed_keys :: proc(a: string) {
	seen: map[string]int
	defer delete(seen)
	seen[strings.clone(a)] = 1
	for key in seen {delete(key)}
}

handed :: proc(a: string, out: ^[dynamic]string) {
	names: [dynamic]string
	defer delete(names)
	append(&names, strings.clone(a))
	append(out, ..names[:])
}

taken :: proc(a: string) -> string {
	names: [dynamic]string
	defer delete(names)
	append(&names, strings.clone(a))
	return names[0]
}

found :: proc(a: string) -> (found: string) {
	names: [dynamic]string
	defer delete(names)
	append(&names, strings.clone(a))
	for name in names {found = name}
	return
}

temp :: proc(a: string) {
	names: [dynamic]string
	defer delete(names)
	append(&names, fmt.tprintf("%s", a))
	append(&names, strings.clone(a, context.temp_allocator))
	fmt.println(names[:])
}

both :: proc(a: string) {
	names: [dynamic]string
	defer delete(names)
	copied := strings.clone(a)
	defer delete(copied)
	append(&names, copied)
	fmt.println(names[:])
}

two :: proc(a: string, other: ^[dynamic]string) {
	names: [dynamic]string
	defer delete(names)
	copied := strings.clone(a)
	append(&names, copied)
	append(other, copied)
	fmt.println(names[:])
}

destroyed_by_call :: proc(a: string) {
	names: [dynamic]string
	append(&names, strings.clone(a))
	destroy(&names)
}

destroy :: proc(names: ^[dynamic]string) {
	for name in names {delete(name)}
	delete(names^)
}

arena :: proc(a: string) {
	context.allocator = context.temp_allocator
	names: [dynamic]string
	defer delete(names)
	append(&names, strings.clone(a))
	fmt.println(names[:])
}
