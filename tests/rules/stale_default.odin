package stale_default

import "core:fmt"
import "core:mem"
import "core:strings"

Rec :: struct {
	name:  string,
	words: []string,
}

// --- the caller's allocator was forgotten ---

named :: proc(s: string, allocator := context.allocator) -> (r: Rec, ok: bool) {
	r.words = make([]string, 2, allocator)
	r.name = strings.clone(s) // want
	return r, true
}

made :: proc(n: int, allocator := context.allocator) -> []int {
	out := make([]int, n) // want
	for &x, i in out {
		x = i
	}
	return out
}

literal :: proc(s: string, allocator := context.allocator) -> ^Rec {
	r := new(Rec, allocator)
	r^ = Rec {
		name = strings.to_upper(s), // want
	}
	return r
}

listed :: proc(s: string, allocator := context.allocator) -> []string {
	out := make([dynamic]string, allocator)
	append(&out, strings.clone(s)) // want
	return out[:]
}

built :: proc(s: string, allocator := context.allocator) -> string {
	b := strings.builder_make() // want
	strings.write_string(&b, s)
	return strings.to_string(b)
}

direct :: proc(s: string, allocator := context.allocator) -> string {
	return strings.clone(s) // want
}

// --- correct ---

given :: proc(s: string, allocator := context.allocator) -> (r: Rec) {
	r.name = strings.clone(s, allocator)
	r.words = make([]string, 1, allocator = allocator)
	return
}

in_context :: proc(s: string, allocator := context.allocator) -> (r: Rec) {
	context.allocator = allocator
	r.name = strings.clone(s)
	return
}

// Work memory of its own, freed before the end.
scratch :: proc(s: string, allocator := context.allocator) -> string {
	up := strings.to_upper(s)
	defer delete(up)
	return strings.concatenate({up, up}, allocator)
}

// No allocator was promised.
plain :: proc(s: string) -> string {
	return strings.clone(s)
}

// What went wrong.
told :: proc(s: string, allocator := context.allocator) -> (r: string, err: string) {
	if s == "" {
		return "", fmt.aprintf("empty: %q", s)
	}
	return strings.clone(s, allocator), ""
}

replaced :: proc(s: string, allocator := context.allocator) -> string {
	r := strings.to_upper(s)
	defer delete(r)
	r2 := r
	r2 = strings.clone(r, allocator)
	return r2
}

arena :: proc(a: ^mem.Arena, s: string, allocator := context.allocator) -> string {
	return strings.clone(s, mem.arena_allocator(a))
}
