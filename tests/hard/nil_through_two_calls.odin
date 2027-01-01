// caught: lint
// says: [nil]
// Follows a pointer that is nil two calls down.
package bug

import "core:fmt"

Enemy :: struct {
	hp: int,
}

World :: struct {
	enemies: [dynamic]Enemy,
}

find :: proc(w: ^World, hp: int) -> ^Enemy {
	for &e in w.enemies {
		if e.hp == hp {
			return &e
		}
	}
	return nil
}

strongest :: proc(w: ^World) -> ^Enemy {
	return find(w, 100)
}

main :: proc() {
	w: World
	fmt.println(strongest(&w).hp)
}
