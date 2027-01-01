// caught: lint
// says: [shared]
// Calls a helper that takes the lock its caller holds.
package bug

import "core:sync"

guard: sync.Mutex
kills: int

score :: proc() {
	sync.lock(&guard)
	kills += 1
	sync.unlock(&guard)
}

main :: proc() {
	sync.lock(&guard)
	score()
	sync.unlock(&guard)
}
