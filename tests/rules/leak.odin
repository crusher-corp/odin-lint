package leak

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

Node :: struct {
	next: ^Node,
	buf:  []u8,
	n:    int,
}

Kind :: enum {
	A,
	B,
}

kept: []u8

kept_int: ^int

keep :: proc(p: ^int) {kept_int = p}
keep_bytes :: proc(b: []u8) {kept = b}
fail :: proc() -> bool {return false}
try :: proc() -> (ok: bool) {return false}

never_freed :: proc() {
	p := new(int) // want
	p^ = 1
}

early_return :: proc() {
	b := make([]u8, 4) // want
	if fail() {
		return
	}
	delete(b)
}

one_branch_only :: proc(done: bool) {
	p := new(int) // want
	if done {
		free(p)
	}
}

lost_on_or_return :: proc() -> (ok: bool) {
	b := make([dynamic]int) // want
	try() or_return
	delete(b)
	return true
}

only_printed :: proc(a: string) {
	s := strings.clone(a) // want
	fmt.println(s, len(s))
}

formatted :: proc(n: int) -> int {
	s := fmt.aprintf("%d", n) // want
	return len(s)
}

overwritten :: proc(a: string) {
	s := strings.clone(a)
	s = strings.clone(a) // want
	delete(s)
}

set_to_nil :: proc() {
	p := new(int)
	p = nil // want
}

grown_in_a_loop :: proc(parts: []string) {
	s := strings.clone("")
	for part in parts {
		s = strings.concatenate({s, part}) // want
	}
	delete(s)
}

lookup_only :: proc(k: int) -> bool {
	seen := make(map[int]bool) // want
	seen[1] = true
	return k in seen
}

appended_to :: proc() -> int {
	list: [dynamic]int
	other := make([dynamic]int) // want
	append(&other, 1)
	append(&list, ..other[:])
	delete(list)
	return 0
}

builder_kept :: proc() {
	sb := strings.builder_make() // want
	strings.write_string(&sb, "a")
	fmt.println(strings.to_string(sb))
}

file_read :: proc(path: string) -> int {
	data, err := os.read_entire_file(path, context.allocator) // want
	if err != nil {
		return 0
	}
	return len(data)
}

wrong_length :: proc(a: string) -> bool {
	parts := strings.split(a, ",") // want
	if len(parts) != 2 {
		return false
	}
	delete(parts)
	return true
}

elements_only :: proc(a: []int) {
	c := slice.clone(a) // want
	for i in 0 ..< len(c) {
		c[i] += 1
	}
}

lost_in_a_loop :: proc() {
	for _ in 0 ..< 3 {
		p := new(int) // want
		p^ = 1
	}
}

named_context_allocator :: proc() {
	b := make([]u8, 4, context.allocator) // want
	b[0] = 1
}

Mesh :: struct {
	points: []int,
}

numbers :: proc(n: int) -> []int {
	out := make([]int, n)
	return out
}

numbers_of :: proc(n: int) -> []int {
	return numbers(n * 2)
}

total :: proc(list: []int) -> (sum: int) {
	for x in list {
		sum += x
	}
	return
}

fill :: proc(m: ^Mesh, n: int) {
	m.points = make([]int, n)
}

dropped_in_len :: proc() -> int {
	return len(numbers(3)) // want
}

dropped_by_index :: proc() -> int {
	return numbers(3)[0] // want
}

dropped_by_a_loop :: proc() -> (sum: int) {
	for x in numbers(3) { 	// want
		sum += x
	}
	return
}

dropped_by_name :: proc() {
	_ = numbers_of(3) // want
}

dropped_by_a_helper :: proc() -> int {
	return total(numbers(3)) // want
}

never_freed_result :: proc() -> int {
	list := numbers_of(3) // want
	return list[0]
}

only_lent :: proc() -> int {
	list := make([]int, 3) // want
	return total(list)
}

filled_twice :: proc() {
	m: Mesh
	fill(&m, 1)
	fill(&m, 2) // want
	delete(m.points)
}

filled_in_a_loop :: proc() {
	m: Mesh
	for i in 0 ..< 3 {
		fill(&m, i) // want
	}
	delete(m.points)
}

numbers_or_not :: proc(n: int) -> (out: []int, ok: bool) {
	list := make([]int, n)
	if n == 9 {
		delete(list)
		return nil, false
	}
	return list, true
}

// The second `ok` says nothing of the first list.
second_one_failed :: proc() {
	a, ok := numbers_or_not(3) // want
	if !ok {
		return
	}
	b: []int
	b, ok = numbers_or_not(4)
	if !ok {
		return
	}
	delete(a)
	delete(b)
}

next_after_success :: proc() {
	for n in 0 ..< 3 {
		list, ok := numbers_or_not(n) // want
		if ok {
			continue
		}
		delete(list)
	}
}

// --- correct ---

deferred :: proc() {
	p := new(int)
	defer free(p)
	if fail() {
		return
	}
	p^ = 1
}

deferred_past_or_return :: proc() -> (ok: bool) {
	b := make([]u8, 4)
	defer delete(b)
	try() or_return
	return true
}

freed_on_both :: proc() {
	p := new(int)
	if fail() {
		free(p)
		return
	}
	free(p)
}

nil_checked :: proc() {
	p := new(int)
	if p != nil {
		free(p)
	}
}

returned :: proc() -> ^int {
	p := new(int)
	return p
}

returned_slice :: proc() -> []u8 {
	b := make([]u8, 4)
	return b[:2]
}

named_result :: proc() -> (out: []u8) {
	out = make([]u8, 4)
	return
}

stored :: proc(n: ^Node) {
	b := make([]u8, 4)
	n.buf = b
	p := new(Node)
	n.next = p
	g := make([]u8, 4)
	kept = g
}

passed_on :: proc() {
	p := new(int)
	keep(p)
	b := make([]u8, 4)
	keep_bytes(b[:])
}

in_a_literal :: proc(list: ^[dynamic]Node) {
	b := make([]u8, 4)
	append(list, Node{buf = b})
	p := new(Node)
	append(list, p^)
}

address_taken :: proc(out: ^^[dynamic]int) {
	list := make([dynamic]int)
	out^ = &list
}

copied :: proc() {
	p := new(int)
	q := p
	free(q)
}

temporary :: proc(a: string) {
	s := strings.clone(a, context.temp_allocator)
	b := make([]u8, 4, context.temp_allocator)
	t := fmt.aprintf("%s", s, allocator = context.temp_allocator)
	fmt.println(s, b, t)
}

own_arena :: proc(allocator := context.allocator) {
	context.allocator = context.temp_allocator
	p := new(int)
	p^ = 1
}

main :: proc() {
	p := new(int)
	p^ = 1
}

give_up :: proc() -> ! {
	os.exit(2)
}

never_comes_back :: proc() {
	p := new(int)
	if fail() {
		os.exit(1)
	}
	if fail() {
		panic("no")
	}
	if fail() {
		give_up()
	}
	free(p)
}

builder_destroyed :: proc() {
	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	strings.write_string(&sb, "a")
}

builder_handed_back :: proc() -> string {
	sb := strings.builder_make()
	fmt.sbprintf(&sb, "%d", 1)
	return strings.to_string(sb)
}

failed_read :: proc(path: string) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		return
	}
	delete(data)
}

freed_when_read :: proc(path: string) {
	data, err := os.read_entire_file(path, context.allocator)
	if err == nil {
		delete(data)
	}
}

same_condition :: proc(wanted: bool) {
	b: []u8
	if wanted {
		b = make([]u8, 4)
	}
	if wanted {
		delete(b)
	}
}

every_case :: proc(kind: Kind) {
	p := new(int)
	switch kind {
	case .A:
		free(p)
	case .B:
		free(p)
	}
}

lazy_in_a_loop :: proc() {
	b: []u8
	for _ in 0 ..< 3 {
		if b == nil {
			b = make([]u8, 4)
		}
	}
	delete(b)
}

freed_each_pass :: proc() {
	for _ in 0 ..< 3 {
		p := new(int)
		defer free(p)
		p^ = 1
	}
}

resliced :: proc() -> []u8 {
	b := make([]u8, 4)
	b = b[1:]
	return b
}

split_keeps_source :: proc(a: string) -> []string {
	s := strings.clone(a)
	parts := strings.split(s, ",")
	return parts
}

empty_slice :: proc() {
	b := make([]u8, 0)
	fmt.println(b)
}

measured_then_lost :: proc(a: string) -> int {
	s := strings.clone(a) // want
	n := len(s)
	return n
}

literal_borrowed :: proc(a: string) {
	x := strings.clone(a)
	y := strings.concatenate({x, a})
	delete(y)
	delete(x)
}

freed_unless_done :: proc() -> (out: []u8, ok: bool) {
	b := make([]u8, 4)
	defer if !ok {
		delete(b)
	}
	if fail() {
		return
	}
	return b, true
}

runs_with_scratch :: proc() -> int {
	context.allocator = context.temp_allocator
	return inherits_scratch()
}

inherits_scratch :: proc() -> int {
	b := make([]u8, 4)
	return len(b) + inherits_deeper()
}

inherits_deeper :: proc() -> int {
	b := make([]u8, 4)
	return len(b)
}

same_list :: proc(list: []int) -> []int {
	return list
}

drop_list :: proc(list: []int) {
	delete(list)
}

mesh_destroy :: proc(m: ^Mesh) {
	delete(m.points)
	m.points = nil
}

refill :: proc(m: ^Mesh, n: int) {
	delete(m.points)
	m.points = make([]int, n)
}

fill_once :: proc(m: ^Mesh) {
	if m.points == nil {
		m.points = make([]int, 4)
	}
}

numbers_with :: proc(n: int, allocator := context.allocator) -> []int {
	return make([]int, n, allocator)
}

kept_mesh: ^Mesh

result_freed :: proc() -> int {
	list := numbers_of(3)
	defer delete(list)
	return total(list)
}

result_freed_by_a_helper :: proc() {
	drop_list(numbers(3))
	list := numbers(3)
	drop_list(list)
}

handed_back_through :: proc() -> []int {
	return same_list(numbers(3))
}

freed_through :: proc() {
	list := same_list(numbers(3))
	delete(list)
}

filled_then_destroyed :: proc() {
	m: Mesh
	fill(&m, 1)
	mesh_destroy(&m)
	fill(&m, 2)
	delete(m.points)
	fill(&m, 3)
	mesh_destroy(&m)
}

filled_by_careful_helpers :: proc() {
	m: Mesh
	refill(&m, 1)
	refill(&m, 2)
	fill_once(&m)
	fill_once(&m)
	mesh_destroy(&m)
}

dropped_from_scratch :: proc() -> int {
	return total(numbers_with(3, context.temp_allocator))
}

filled_and_moved :: proc(out: ^Mesh) {
	m: Mesh
	fill(&m, 1)
	out^ = m
	fill(&m, 2)
	kept_mesh = new_clone(m)
}

next_after_a_failure :: proc() {
	for n in 0 ..< 3 {
		list, ok := numbers_or_not(n)
		if !ok || n == 7 && !ok {
			continue
		}
		defer delete(list)
		if n == 2 {
			continue
		}
	}
	for name in ([]string{"a", "b"}) {
		data, err := os.read_entire_file(name, context.allocator)
		if err != nil {
			continue
		}
		delete(data)
	}
}

Step :: struct {
	run: proc(),
}

STEPS := [?]Step{{in_a_table}}

in_a_table :: proc() {
	list := make([]int, 3)
	list[0] = 1
}

runs_the_table :: proc() {
	context.allocator = context.temp_allocator
	for step in STEPS {
		step.run()
	}
}
