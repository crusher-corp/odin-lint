package odin_lint_checked

import "base:intrinsics"
import "base:runtime"

/*
What the checks of contracts call, which `-checked` writes into the copy. Numbers in a contract never wrap around, so
when one does here, or a long range was only looked at in part, the check is in doubt and says nothing.
*/

MOST_KEPT :: 1 << 16 // elements of one `old(s[i])`

@(private, thread_local)
busy: bool // a check does not check the procedures it calls

@(private, thread_local)
doubt: bool

enter :: proc "contextless" () -> bool {
	if busy {
		return false
	}
	busy, doubt = true, false
	return true
}

exit :: proc "contextless" () -> (sure: bool) {
	busy = false
	return !doubt
}

// Ends the check of what a made-up argument must be.
met :: proc "contextless" (holds: bool) -> bool {
	return exit() && holds
}

unsure :: proc "contextless" () {
	doubt = true
}

leave :: proc "contextless" (holds: bool, kind, text: string, line: int, loc := #caller_location) {
	if !exit() || holds {
		return
	}
	at := loc
	at.line, at.column = i32(line), 0 // one contract has a check at each way out
	if !reports(at, text) {
		return
	}
	m := start(at, kind)
	put(&m, text)
	m.used = min(m.used, len(m.bytes) - 1)
	put(&m, "\n")
	runtime.stderr_write(m.bytes[:m.used])
	halt()
}

// `total` is what Odin makes of it, and gives the type when a or b is a constant.
plus :: proc "contextless" (total: $T, a, b: T) -> T {
	when intrinsics.type_is_integer(T) {
		_, overflow := intrinsics.overflow_add(a, b)
		doubt ||= overflow
	}
	return total
}

less :: proc "contextless" (total: $T, a, b: T) -> T {
	when intrinsics.type_is_integer(T) {
		_, overflow := intrinsics.overflow_sub(a, b)
		doubt ||= overflow
	}
	return total
}

times :: proc "contextless" (total: $T, a, b: T) -> T {
	when intrinsics.type_is_integer(T) {
		_, overflow := intrinsics.overflow_mul(a, b)
		doubt ||= overflow
	}
	return total
}

// The number that a loop counts down, as it was when the last turn started.
Left :: struct {
	value: i128,
	known: bool,
}

counts_down :: proc "contextless" (left: ^Left, now: $T) -> (holds: bool) where intrinsics.type_is_integer(T) {
	now := i128(now)
	holds = now >= 0 && (!left.known || now < left.value)
	left^ = {now, !doubt}
	return
}

// What was kept of a value from the start of the procedure.
was :: proc "contextless" (value: $T, known: bool) -> T {
	doubt ||= !known
	return value
}

// The elements that something had at the start of the procedure.
Kept :: struct($E: typeid) {
	items: [^]E,
	saved: int,
	count: int,
	known: bool,
}

keep :: proc {
	keep_slice,
	keep_string,
	keep_dynamic,
	keep_array,
	keep_array_pointer,
	keep_dynamic_pointer,
}

keep_slice :: proc "contextless" (s: []$E) -> (k: Kept(E)) {
	k = {nil, min(len(s), MOST_KEPT), len(s), true}
	if k.saved > 0 {
		k.items = ([^]E)(runtime.heap_alloc(k.saved * size_of(E), false))
		if k.items == nil {
			return {}
		}
		intrinsics.mem_copy_non_overlapping(k.items, raw_data(s), k.saved * size_of(E))
	}
	return
}

keep_string :: proc "contextless" (s: string) -> Kept(u8) {
	return keep_slice(transmute([]u8)s)
}

keep_dynamic :: proc "contextless" (s: [dynamic]$E) -> Kept(E) {
	return keep_slice(s[:])
}

keep_array :: proc "contextless" (s: [$N]$E) -> Kept(E) {
	s := s
	return keep_slice(s[:])
}

keep_array_pointer :: proc "contextless" (s: ^[$N]$E) -> Kept(E) {
	return s == nil ? {} : keep_slice(s[:])
}

keep_dynamic_pointer :: proc "contextless" (s: ^[dynamic]$E) -> Kept(E) {
	return s == nil ? {} : keep_slice(s[:])
}

drop :: proc "contextless" (k: Kept($E)) {
	runtime.heap_free(k.items)
}

nth :: proc "contextless" (k: Kept($E), #any_int i: int, loc := #caller_location) -> (e: E) {
	if !k.known {
		doubt = true
		return
	}
	runtime.bounds_check_error_loc(loc, i, k.count)
	if i >= k.saved {
		doubt = true
		return
	}
	return k.items[i]
}

// For `old(s[i].next.x)`: what the element points to was not kept.
nth_deep :: proc "contextless" (k: Kept($E), #any_int i: int, loc := #caller_location) -> E {
	doubt ||= points(type_info_of(E))
	return nth(k, i, loc)
}

@(private)
points :: proc "contextless" (type: ^runtime.Type_Info) -> bool {
	#partial switch t in type.variant {
	case ^runtime.Type_Info_Named:
		return points(t.base)
	case ^runtime.Type_Info_Array:
		return points(t.elem)
	case ^runtime.Type_Info_Enumerated_Array:
		return points(t.elem)
	case ^runtime.Type_Info_Struct:
		for field in t.types[:t.field_count] {
			if points(field) {
				return true
			}
		}
	case ^runtime.Type_Info_Pointer, ^runtime.Type_Info_Multi_Pointer, ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Map, ^runtime.Type_Info_Any, ^runtime.Type_Info_Union:
		return true
	}
	return false
}

// Whether `x.field` and `x^` can be read.
there :: proc "contextless" (x: $T) -> bool {
	when intrinsics.type_is_pointer(T) || intrinsics.type_is_multi_pointer(T) {
		return x != nil
	} else {
		return true
	}
}

inside :: proc "contextless" (i: $I, count: int) -> bool {
	when intrinsics.type_is_integer(I) {
		return i >= 0 && u128(i) < u128(count)
	} else {
		return true
	}
}

size :: proc {
	size_slice,
	size_string,
	size_dynamic,
	size_array,
	size_array_pointer,
}

size_slice :: proc "contextless" (s: []$E) -> int {
	return len(s)
}

size_string :: proc "contextless" (s: string) -> int {
	return len(s)
}

size_dynamic :: proc "contextless" (s: [dynamic]$E) -> int {
	return len(s)
}

size_array :: proc "contextless" (s: [$N]$E) -> int {
	return N
}

size_array_pointer :: proc "contextless" (s: ^[$N]$E) -> int {
	return N
}

// The numbers of a quantifier: all of them, or of a long range the first and the last `window`.
Look :: struct($T: typeid) {
	at, last: T,
	seen:     int,
	window:   int,
	done:     bool,
	skipped:  bool,
}

// `type` is a number of the range, which has a type when `low` is a constant.
look :: proc "contextless" (type: $T, low, high: T, closed: bool, window: int) -> (l: Look(T)) where intrinsics.type_is_integer(T) {
	l = {at = low, last = high, window = window, done = closed ? low > high : low >= high}
	if !closed && !l.done {
		l.last -= 1
	}
	return
}

next :: proc "contextless" (l: ^Look($T)) -> (v: T, more: bool) {
	if l.done {
		return
	}
	v = l.at
	l.seen += 1
	l.done = v == l.last
	if l.done {
		return v, true
	}
	l.at += 1
	if l.seen == l.window && i128(l.last) - i128(v) > i128(l.window) {
		l.at = T(i128(l.last) - i128(l.window) + 1)
		l.skipped = true
	}
	return v, true
}

// Ends a loop over `l`, as the answer is known.
stop :: proc "contextless" (l: ^Look($T)) {
	l.done, l.skipped = true, false
}
