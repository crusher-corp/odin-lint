package stale_result

import "core:fmt"
import "core:strings"

Rec :: struct {
	name: string,
	size: int,
}

Pair :: struct {
	kept, lent: string,
}

// --- temporary memory where the caller's allocator was promised ---

split_name :: proc(s: string, allocator := context.allocator) -> (r: Rec, ok: bool) {
	low := strings.to_lower(s, context.temp_allocator)
	parts := strings.split_n(low, ".", 3, context.temp_allocator)
	if len(parts) != 3 {
		return
	}
	r = Rec {
		name = parts[0],
	}
	return r, true // want
}

field :: proc(s: string, allocator := context.allocator) -> (r: Rec, ok: bool) {
	low := strings.to_lower(s, context.temp_allocator)
	r.name = low[1:]
	return r, true // want
}

trimmed :: proc(s: string, allocator := context.allocator) -> string {
	low := strings.to_lower(s, context.temp_allocator)
	return strings.trim_space(low) // want
}

lines :: proc(s: string, allocator := context.allocator) -> []string {
	out := make([dynamic]string, allocator)
	up := strings.to_upper(s, context.temp_allocator)
	for line in strings.split_lines(up, context.temp_allocator) {
		append(&out, line)
	}
	return out[:] // want
}

bare :: proc(s: string, allocator := context.allocator) -> (r: Rec) {
	low := strings.to_lower(s, context.temp_allocator)
	r.name = low // want
	return
}

// One part from the caller's allocator, one from the temporary memory.
mixed :: proc(s: string, allocator := context.allocator) -> (r: Pair, ok: bool) {
	context.allocator = allocator
	low := strings.to_lower(s, context.temp_allocator)
	kept := strings.clone(s)
	x, y := kept, low[1:]
	r = Pair {
		kept = x,
		lent = y,
	}
	return r, true // want
}

// Two ways lead to the return, and only one of them put temporary memory there.
either :: proc(s: string, allocator := context.allocator) -> (r: Pair, ok: bool) {
	low := strings.to_lower(s, context.temp_allocator)
	out: Pair
	switch len(s) {
	case 1:
		out = Pair {
			kept = strings.clone(s, allocator),
		}
	case 2:
		out = Pair {
			lent = low,
		}
	case 3:
		out = Pair {
			lent = strings.clone(low, allocator),
		}
	}
	return out, true // want
}

// --- correct ---

cloned :: proc(s: string, allocator := context.allocator) -> (r: Rec, ok: bool) {
	low := strings.to_lower(s, context.temp_allocator)
	parts := strings.split_n(low, ".", 3, context.temp_allocator)
	r = Rec {
		name = strings.clone(parts[0], allocator),
		size = len(parts),
	}
	return r, true
}

// Pieces of the caller's own text.
of_input :: proc(s: string, allocator := context.allocator) -> string {
	parts := strings.split_n(s, ".", 3, context.temp_allocator)
	return parts[0]
}

// No allocator is asked for, so temporary memory is how it works.
temp :: proc(s: string) -> string {
	return strings.to_lower(s, context.temp_allocator)
}

joined :: proc(s: string, allocator := context.allocator) -> string {
	parts := strings.split_n(strings.to_lower(s, context.temp_allocator), ".", 3, context.temp_allocator)
	return strings.join(parts, "-", allocator)
}

// What went wrong is read and dropped.
parsed :: proc(s: string, allocator := context.allocator) -> (name: string, err: string) {
	if s == "" {
		return "", fmt.tprintf("no name in %q", s)
	}
	return strings.clone(s, allocator), ""
}
