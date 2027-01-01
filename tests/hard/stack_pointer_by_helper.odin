// caught: vet
// Returns a pointer to a local variable that went through a helper.
package bug

import "core:fmt"

Enemy :: struct {
	hp: int,
}

armed :: proc(e: ^Enemy) -> ^Enemy {
	e.hp += 1
	return e
}

make_enemy :: proc() -> ^Enemy {
	e := Enemy{9}
	return armed(&e)
}

main :: proc() {
	fmt.println(make_enemy().hp)
}
