// caught: lint
// says: [values]
// Asserts one variant of a union that can hold another.
package bug

import "core:fmt"

Hit :: struct {
	damage: int,
}

Miss :: struct {}

Event :: union {
	Hit,
	Miss,
}

damage_of :: proc(e: Event) -> int {
	return e.(Hit).damage
}

main :: proc() {
	fmt.println(damage_of(Miss{}))
}
