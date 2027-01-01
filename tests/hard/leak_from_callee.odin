// caught: lint
// says: [leak]
// Drops memory that a helper made.
package bug

import "core:fmt"

numbers :: proc(n: int) -> []int {
	out := make([]int, n)
	for &x, i in out {
		x = i
	}
	return out
}

main :: proc() {
	fmt.println(len(numbers(10)))
}
