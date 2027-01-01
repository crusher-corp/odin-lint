// caught: lint
// says: [stale]
// Holds a pointer into a list while a helper adds to it.
package bug

import "core:fmt"

Enemy :: struct {
	hp: int,
}

World :: struct {
	enemies: [dynamic]Enemy,
}

spawn :: proc(w: ^World) {
	for i in 0 ..< 100 {
		append(&w.enemies, Enemy{i})
	}
}

main :: proc() {
	w: World
	defer delete(w.enemies)
	append(&w.enemies, Enemy{5})
	first := &w.enemies[0]
	spawn(&w)
	fmt.println(first.hp)
}
