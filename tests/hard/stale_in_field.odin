// caught: lint
// says: [stale]
// Keeps a pointer into a list in a field, then the list grows.
package bug

import "core:fmt"

Enemy :: struct {
	hp: int,
}

Game :: struct {
	enemies: [dynamic]Enemy,
	target:  ^Enemy,
}

main :: proc() {
	g: Game
	defer delete(g.enemies)
	append(&g.enemies, Enemy{5})
	g.target = &g.enemies[0]
	for i in 0 ..< 100 {
		append(&g.enemies, Enemy{i})
	}
	fmt.println(g.target.hp)
}
