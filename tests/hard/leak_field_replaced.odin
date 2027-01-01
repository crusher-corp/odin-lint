// caught: lint
// says: [leak]
// Overwrites a field that owns memory.
package bug

import "core:fmt"

Mesh :: struct {
	points: []int,
}

resize_mesh :: proc(m: ^Mesh, n: int) {
	m.points = make([]int, n)
}

main :: proc() {
	m: Mesh
	resize_mesh(&m, 10)
	resize_mesh(&m, 20)
	fmt.println(len(m.points))
	delete(m.points)
}
