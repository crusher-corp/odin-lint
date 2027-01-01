// caught: lint
// says: [stale]
// Uses a slice of a list after the list was deleted by a helper.
package bug

import "core:fmt"

Enemy :: struct {
	hp: int,
}

World :: struct {
	enemies: [dynamic]Enemy,
}

world_destroy :: proc(w: ^World) {
	delete(w.enemies)
}

main :: proc() {
	w: World
	append(&w.enemies, Enemy{5})
	alive := w.enemies[:]
	world_destroy(&w)
	fmt.println(alive[0].hp)
}
