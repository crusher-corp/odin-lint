// caught: lint
// says: [stale]
// Uses a temporary string after a helper cleared the arena.
package bug

import "core:fmt"

end_frame :: proc() {
	free_all(context.temp_allocator)
}

main :: proc() {
	name := fmt.tprintf("enemy %d", 7)
	end_frame()
	other := fmt.tprintf("%s", "overwritten")
	fmt.println(name, other)
}
