package stale_inside

import "core:fmt"
import "core:strings"

Player :: struct {
	tags: [dynamic]string,
}

element_after_release :: proc() {
	xs: [dynamic]string
	defer delete(xs)
	append(&xs, fmt.tprintf("x"))
	free_all(context.temp_allocator)
	fmt.println(xs[0]) // want
}

element_of_a_field :: proc() {
	p: Player
	defer delete(p.tags)
	append(&p.tags, fmt.tprintf("x"))
	free_all(context.temp_allocator)
	fmt.println(p.tags[0]) // want
}

walked_after_release :: proc() {
	xs: [dynamic]string
	defer delete(xs)
	append(&xs, fmt.tprintf("x"))
	free_all(context.temp_allocator)
	for x in xs {fmt.println(x)} // want
	fmt.println(xs)
	fmt.println(len(xs))

}

keys_after_release :: proc() {
	m: map[string]int
	defer delete(m)
	m[fmt.tprintf("x")] = 1
	free_all(context.temp_allocator)
	fmt.println(m["x"]) // want
	for k in m {fmt.println(k)} // want
}

key_copied_when_new :: proc(key: string) {
	m: map[string]int
	defer delete(m)
	k := fmt.tprintf("x%s", key)
	if k not_in m {m[strings.clone(k)] = 0}
	m[k] += 1
	free_all(context.temp_allocator)
	fmt.println(m["x"])
}

ok_2 :: proc() {
	xs: [dynamic]string
	defer delete(xs)
	append(&xs, fmt.tprintf("x"))
	for &x in xs {x = strings.clone(x)}
	free_all(context.temp_allocator)
	fmt.println(xs[0])
}

list_cleared_each_turn :: proc() {
	xs: [dynamic]string
	defer delete(xs)
	for i in 0 ..< 3 {append(&xs, fmt.tprintf("x"))
		fmt.println(xs[0])
		clear(&xs)
		free_all(context.temp_allocator)}
	append(&xs, "a")
	fmt.println(xs[0])
}

elements_copied_first :: proc(n: int) {
	xs: [dynamic]string
	defer delete(xs)
	for i in 0 ..< n {append(&xs, fmt.tprintf("x"))}
	for i in 0 ..< len(xs) {xs[i] = strings.clone(xs[i])}
	free_all(context.temp_allocator)
	for x in xs {fmt.println(x)}
}

list_gone_too :: proc(n: int) {
	xs := make([dynamic]string, context.temp_allocator)
	append(&xs, fmt.tprintf("x"))
	fmt.println(strings.join(xs[:], ", ", context.temp_allocator))
	free_all(context.temp_allocator)
	m := make(map[string]string, context.temp_allocator)
	m["a"] = fmt.tprint(n)
	fmt.println(m["a"])
}
