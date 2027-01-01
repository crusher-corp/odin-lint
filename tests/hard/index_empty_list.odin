// caught: lint
// says: [values]
// Takes the first element of a list that can be empty.
package bug

import "core:fmt"

largest :: proc(xs: []int) -> int {
	most := xs[0]
	for x in xs {
		most = max(most, x)
	}
	return most
}

main :: proc() {
	none: [dynamic]int
	fmt.println(largest(none[:]))
}
