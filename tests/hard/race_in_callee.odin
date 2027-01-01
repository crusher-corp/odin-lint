// caught: lint
// says: [shared]
// Two threads reach a global through a helper.
package bug

import "core:thread"

kills: int

score :: proc() {
	kills += 1
}

work :: proc() {
	for _ in 0 ..< 5_000_000 {
		score()
	}
}

main :: proc() {
	a := thread.create_and_start(work)
	b := thread.create_and_start(work)
	thread.join(a)
	thread.join(b)
	thread.destroy(a)
	thread.destroy(b)
}
