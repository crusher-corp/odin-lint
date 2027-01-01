package leak_allocator

import "base:runtime"
import "core:os"
import "core:strings"

// Memory from the allocator the caller may leave out, lost on the way out.
fill :: proc(text: string, allocator := context.allocator) -> (out: []u8, ok: bool) {
	data := make([]u8, len(text), allocator) // want
	if text[0] == '#' {return nil, false}
	copy(data, text)
	return data, true
}

size_of_file :: proc(name: string, allocator := context.allocator) -> (size: int, err: os.Error) {
	data := os.read_entire_file(name, allocator) or_return // want
	return len(data), nil
}

// The rest lose nothing.

freed_with_it :: proc(text: string, allocator := context.allocator) -> (out: []u8, ok: bool) {
	data := make([]u8, len(text), allocator)
	if text[0] == '#' {
		delete(data, allocator)
		return nil, false
	}
	copy(data, text)
	return data, true
}

// The caller must name it: an arena is likely.
named :: proc(text: string, allocator: runtime.Allocator) -> int {
	data := make([]u8, len(text), allocator)
	copy(data, text)
	return len(data)
}

// By default, memory that frees itself.
scratch :: proc(text: string, allocator := context.temp_allocator) -> int {
	up := strings.to_upper(text, allocator)
	return strings.count(up, "A")
}

Names :: struct {
	all: [dynamic]string,
}

kept :: proc(names: ^Names, text: string, allocator := context.allocator) {
	up := strings.to_upper(text, allocator)
	append(&names.all, up)
}
