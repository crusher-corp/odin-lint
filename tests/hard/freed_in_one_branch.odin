// caught: lint
// says: [freed]
// Frees in one branch and uses after it.
package bug

import "core:fmt"
import "core:os"

Enemy :: struct {
	hp: int,
}

main :: proc() {
	e := new(Enemy)
	if len(os.args) > 0 {
		free(e)
	}
	e.hp = 3
	fmt.println(e.hp)
}
