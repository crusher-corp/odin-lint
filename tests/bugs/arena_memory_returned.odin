// caught: lint
// says: [stale]
// Returns a slice that lives in an arena which is destroyed on the way out.
package bug

import "core:fmt"
import "core:mem/virtual"

squares :: proc(n: int) -> []int {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	list := make([]int, n, virtual.arena_allocator(&arena))
	for &x, i in list {
		x = i * i
	}
	return list
}

main :: proc() {
	list := squares(4)
	fmt.println(list[3])
}
