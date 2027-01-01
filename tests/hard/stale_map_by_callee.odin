// caught: lint
// says: [stale]
// Holds a pointer to a map value while a helper adds keys.
package bug

import "core:fmt"

learn :: proc(scores: ^map[int]int) {
	for i in 1 ..< 500 {
		scores[i] = i
	}
}

main :: proc() {
	scores := make(map[int]int)
	defer delete(scores)
	scores[0] = 7
	mine, found := &scores[0]
	if !found {
		return
	}
	learn(&scores)
	fmt.println(mine^)
}
