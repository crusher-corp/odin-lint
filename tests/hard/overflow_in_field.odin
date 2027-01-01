// caught: checked
// Heals past what a u8 holds.
package bug

import "core:fmt"

Player :: struct {
	hp: u8,
}

heal :: proc(p: ^Player, by: u8) {
	p.hp += by
}

main :: proc() {
	p := Player{200}
	heal(&p, 100)
	fmt.println(p.hp)
}
