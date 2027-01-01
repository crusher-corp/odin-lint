// caught: lint
// says: [freed]
// Uses an enemy after a helper freed it.
package bug

import "core:fmt"

Enemy :: struct {
	hp: int,
}

retire :: proc(e: ^Enemy) {
	e.hp = 0
	free(e)
}

main :: proc() {
	e := new(Enemy)
	retire(e)
	fmt.println(e.hp)
}
