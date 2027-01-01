package freed_moved

import "core:c/libc"
import "core:mem"

err_dropped :: proc(old: rawptr) {
	a, _ := mem.resize(old, 16, 32)
	_ = a
	(cast(^int)old)^ = 3 // want
}

err_checked :: proc(old: rawptr) -> rawptr {
	a, err := mem.resize(old, 16, 32)
	if err != nil {
		mem.free(old)
		return nil
	}
	(cast(^int)old)^ = 3 // want
	return a
}

err_checked_right :: proc(old: rawptr) -> rawptr {
	a, err := mem.resize(old, 16, 32)
	if err != .None {
		mem.free(old)
		return nil
	}
	return a
}

same_name :: proc(start: rawptr) -> mem.Allocator_Error {
	p := start
	p = mem.resize(p, 16, 32) or_return
	(cast(^int)p)^ = 3
	mem.free(p)
	return nil
}

with_return :: proc(start: rawptr) -> (q: rawptr, err: mem.Allocator_Error) {
	p := start
	defer if err != nil {mem.free(p)}
	q = mem.resize(p, 16, 32) or_return
	return
}

twice :: proc(old: rawptr) {
	b := libc.realloc(old, 32)
	libc.free(b)
	libc.free(old) // want
}

mem_twice :: proc(xs: []int) {
	mem.delete(xs)
	xs[0] = 1 // want
}

handed :: proc(old: rawptr) {
	_, err := mem.resize(old, 16, 32)
	switch err {
	case .None:
	case .Out_Of_Memory, .Invalid_Pointer, .Invalid_Argument, .Mode_Not_Implemented:
		mem.free(old)
	}
}
