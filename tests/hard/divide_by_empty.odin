// caught: lint
// says: [values]
// Divides by the length of an empty list.
package bug

import "core:fmt"

average :: proc(xs: []int) -> int {
	sum := 0
	for x in xs {
		sum += x
	}
	return sum / len(xs)
}

main :: proc() {
	none: [dynamic]int
	fmt.println(average(none[:]))
}
