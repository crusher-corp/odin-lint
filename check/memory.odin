/*
Memory. The program is one short pass, so nothing is freed before exit: it lives in `the_program`, or in `the_states`
when it is a copy that a path through a procedure works on.

A very large package could use up the memory of the machine, and the linter runs after every edit. So past
`MEMORY_LIMIT` it stops, says so, and exits as broken. It must not go on with an allocation that failed: `append` would
drop the element in silence, and a bug with it.
*/
package odin_lint

import "core:mem"
import "core:mem/virtual"

MEMORY_LIMIT :: 4 * mem.Gigabyte

the_program: virtual.Arena

limited :: proc(arena: ^virtual.Arena) -> mem.Allocator {
	return {limited_proc, arena}
}

limited_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	out, err := virtual.arena_allocator_proc(data, mode, size, alignment, old, old_size, loc)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if err == .Out_Of_Memory || the_program.total_reserved + the_states.total_reserved > MEMORY_LIMIT {
			fail("gave up, this package needs more than", MEMORY_LIMIT / mem.Gigabyte, "GB of memory")
		}
	}
	return out, err
}
