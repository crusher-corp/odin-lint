// caught: lint
// says: [values]
// Reads a variable that only one branch set.
package bug

import "core:fmt"
import "core:os"

main :: proc() {
	speed: int = ---
	if len(os.args) > 5 {
		speed = 3
	}
	fmt.println(speed)
}
