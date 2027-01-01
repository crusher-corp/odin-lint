// caught: lint
// says: [values]
// Compares each element with the next one, up to the last.
package bug

import "core:fmt"

is_sorted :: proc(xs: []int) -> bool {
	for i in 0 ..< len(xs) {
		if xs[i] > xs[i + 1] {
			return false
		}
	}
	return true
}

main :: proc() {
	fmt.println(is_sorted({1, 2, 3}))
}
