// caught: lint
// says: [needs]
// A step that has to give the same result on every machine reads the clock two calls down.
package bug

import "core:fmt"
import "core:time"

// needs: nothing
step :: proc(at: f32) -> f32 {
	return at + speed()
}

speed :: proc() -> f32 {
	return time.now()._nsec % 2 == 0 ? 1 : 2
}

main :: proc() {
	fmt.println(step(1))
}
