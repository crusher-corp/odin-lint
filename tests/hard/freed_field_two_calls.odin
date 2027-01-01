// caught: lint
// says: [freed]
// One helper frees a field, the next one uses it.
package bug

import "core:fmt"

Enemy :: struct {
	hp: int,
}

Level :: struct {
	boss: ^Enemy,
}

kill_boss :: proc(l: ^Level) {
	free(l.boss)
}

hurt_boss :: proc(l: ^Level) {
	l.boss.hp -= 1
}

main :: proc() {
	l := Level{new(Enemy)}
	kill_boss(&l)
	hurt_boss(&l)
	fmt.println("done")
}
