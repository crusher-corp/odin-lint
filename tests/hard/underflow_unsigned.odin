// caught: checked
// Takes more from a u32 than it holds.
package bug

import "core:fmt"

hurt :: proc(hp, damage: u32) -> u32 {
	return hp - damage
}

main :: proc() {
	fmt.println(hurt(10, 25))
}
