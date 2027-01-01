// caught: lint
// says: [stale]
// A helper returns a pointer into a list, another one grows it.
package bug

import "core:fmt"

Enemy :: struct {
	hp: int,
}

World :: struct {
	enemies: [dynamic]Enemy,
}

weakest :: proc(w: ^World) -> ^Enemy {
	best := &w.enemies[0]
	for &e in w.enemies {
		if e.hp < best.hp {
			best = &e
		}
	}
	return best
}

spawn :: proc(w: ^World) {
	for i in 0 ..< 100 {
		append(&w.enemies, Enemy{i})
	}
}

main :: proc() {
	w: World
	defer delete(w.enemies)
	append(&w.enemies, Enemy{5}, Enemy{2})
	e := weakest(&w)
	spawn(&w)
	fmt.println(e.hp)
}
