// caught: vet
// Leaves a pointer to a local variable in a struct that outlives it.
package bug

import "core:fmt"

Enemy :: struct {
	hp: int,
}

Game :: struct {
	target: ^Enemy,
}

aim :: proc(g: ^Game) {
	e := Enemy{9}
	g.target = &e
}

main :: proc() {
	g: Game
	aim(&g)
	fmt.println(g.target.hp)
}
