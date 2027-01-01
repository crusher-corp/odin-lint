// caught: lint
// says: [shared]
// One thread takes the lock, the other forgets it.
package bug

import "core:sync"
import "core:thread"

guard: sync.Mutex
kills: int

careful :: proc() {
	for _ in 0 ..< 1_000_000 {
		sync.lock(&guard)
		kills += 1
		sync.unlock(&guard)
	}
}

careless :: proc() {
	for _ in 0 ..< 1_000_000 {
		kills += 1
	}
}

main :: proc() {
	a := thread.create_and_start(careful)
	b := thread.create_and_start(careless)
	thread.join(a)
	thread.join(b)
	thread.destroy(a)
	thread.destroy(b)
}
