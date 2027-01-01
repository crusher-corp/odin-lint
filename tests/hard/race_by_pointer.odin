// caught: lint
// says: [shared]
// A thread and its maker change the same struct through a pointer.
package bug

import "core:fmt"
import "core:thread"

Stats :: struct {
	kills: int,
}

count :: proc(data: rawptr) {
	s := (^Stats)(data)
	for _ in 0 ..< 5_000_000 {
		s.kills += 1
	}
}

main :: proc() {
	s: Stats
	t := thread.create_and_start_with_data(&s, count)
	for _ in 0 ..< 5_000_000 {
		s.kills += 1
	}
	thread.join(t)
	thread.destroy(t)
	fmt.println(s.kills)
}
