// caught: lint
// says: [nil]
// Follows the next pointer of the last node.
package bug

import "core:fmt"

Node :: struct {
	value: int,
	next:  ^Node,
}

second :: proc(n: ^Node) -> int {
	return n.next.value
}

main :: proc() {
	n := Node{1, nil}
	fmt.println(second(&n))
}
