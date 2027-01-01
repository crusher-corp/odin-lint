// The procedures of the core library that strict mode knows by name.
package bugs

import "core:fmt"
import "core:os" // trusted: only borrows, apart from the files
import "core:path/filepath" // trusted: only borrows
import "core:reflect" // trusted: only borrows
import "core:slice"
import "core:strings"

Log :: struct {
	file: ^os.File,
}

Sink :: union {
	^os.File,
	int,
}

// Another procedure under the name of one that makes a copy.
duplicate :: strings.trim_space

other_name :: proc() {
	s := strings.clone(" text ")
	t := duplicate(s)
	delete(s)
	fmt.println(t) // want
}

file_twice :: proc() {
	f, _ := os.open("a")
	os.close(f)
	os.close(f) // want
}

file_in_loop :: proc() {
	f, _ := os.open("a")
	for _ in 0 ..< 2 {
		os.close(f) // want
	}
}

file_deferred :: proc() {
	f, _ := os.open("a")
	defer os.close(f) // want
	os.close(f)
}

file_early :: proc(early: bool) -> i64 {
	f, _ := os.open("a")
	if early {
		os.close(f)
	}
	n, _ := os.file_size(f) // want
	os.close(f) // want
	return n
}

log_close :: proc(l: ^Log) {
	os.close(l.file) // takes: l.file
}

file_in_field :: proc() -> i64 {
	l: Log
	l.file, _ = os.open("a")
	log_close(&l)
	n, _ := os.file_size(l.file) // want
	return n
}

file_recursion :: proc(f: ^os.File, n: int) {
	if n > 0 {
		file_recursion(f, n - 1)
	}
	os.close(f) // want
}

file_in_union :: proc() -> i64 {
	f, _ := os.open("a")
	s: Sink = f
	os.close(f)
	if g, ok := s.(^os.File); ok { // want
		n, _ := os.file_size(g)
		return n
	}
	return 0
}

file_not_ours :: proc() {
	os.close(os.stdout) // want
}

line_after_delete :: proc() {
	s := strings.clone("one\ntwo")
	text := s[:]
	line, _ := strings.split_lines_iterator(&text)
	delete(s)
	fmt.println(line) // want
}

rest_after_delete :: proc() {
	s := strings.clone("one two")
	text := s[:]
	_, _ = strings.split_iterator(&text, " ")
	delete(s)
	fmt.println(text) // want
}

lines_of_freed :: proc() {
	s := strings.clone("one\ntwo")
	text := s[:]
	for line in strings.split_lines_iterator(&text) { // want
		fmt.println(line)
		delete(s) // want
	}
}

// It moves the start of the owner, which then cannot be freed.
owner_moved :: proc() {
	s := strings.clone("one two")
	_, _ = strings.split_iterator(&s, " ") // want
	delete(s)
}

owner_moved_by_pointer :: proc() {
	s := strings.clone("one two")
	p := &s
	_, _ = strings.fields_iterator(p) // want
	delete(s)
}

owner_moved_in_list :: proc(list: []string) {
	for &s in list {
		_, _ = strings.split_iterator(&s, " ") // want
	}
}

part_freed :: proc() {
	s := strings.clone("one two")
	text := s[:]
	line, _ := strings.split_iterator(&text, " ")
	delete(line) // want
	delete(s)
}

part_of_path :: proc() {
	p, _ := filepath.join({"a", "b"}, context.allocator)
	b := os.base(p)
	delete(p)
	fmt.println(b) // want
}

path_of_freed :: proc() {
	a := strings.clone("a")
	delete(a)
	p, _ := os.join_path({"/", a}, context.allocator) // want
	delete(p)
}

path_freed_meanwhile :: proc() {
	a := strings.clone("a")
	p, _ := os.join_path({a, drop_text(a)}, context.allocator) // want
	delete(p)
}

data_after_delete :: proc() {
	data, _ := os.read_entire_file("a", context.allocator)
	s := string(data)
	delete(data)
	fmt.println(s) // want
}

found_in_freed :: proc() -> bool {
	list := make([]string, 1)
	delete(list)
	return slice.contains(list, "a") // want
}

temp_text :: proc() {
	s := fmt.ctprintf("%d", 1)
	free_all(context.temp_allocator)
	fmt.println(s) // want
}

tag_after_delete :: proc() {
	s := strings.clone("json:\"name\"")
	v := reflect.struct_tag_get(reflect.Struct_Tag(s), "json")
	delete(s)
	fmt.println(v) // want
}
