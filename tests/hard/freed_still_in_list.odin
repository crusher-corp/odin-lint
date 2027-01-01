// caught: lint
// says: [freed]
// Frees an enemy that a list still holds.
package bug

import "core:fmt"

Enemy :: struct {
	hp: int,
}

main :: proc() {
	all: [dynamic]^Enemy
	defer delete(all)
	append(&all, new(Enemy), new(Enemy))
	for e in all {
		if e.hp == 0 {
			free(e)
		}
	}
	for e in all {
		fmt.println(e.hp)
	}
}
