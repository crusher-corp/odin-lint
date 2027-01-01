// caught: lint
// says: [freed]
// Frees one name of a pointer and uses the other.
package bug

import "core:fmt"

Enemy :: struct {
	hp: int,
}

main :: proc() {
	boss := new(Enemy)
	target := boss
	free(boss)
	fmt.println(target.hp)
}
