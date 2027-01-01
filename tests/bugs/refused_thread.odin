// caught: lint
// says: `create` hands on what can be nil: `_create` has a `return nil`
// Uses a new thread without looking whether there is one. Odin's own thread pool did this.
package bug

import "base:runtime"
import "core:fmt"
import "core:thread"

work :: proc(t: ^thread.Thread) {
	fmt.println("worker", t.user_index)
}

main :: proc() {
	context.allocator = runtime.nil_allocator() // as when the system has nothing left for another thread
	t := thread.create(work)
	t.user_index = 3
	thread.start(t)
	thread.join(t)
}
