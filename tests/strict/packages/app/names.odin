package app

import "../pool"

// Here Inner holds an Outer, in pool it is the other way round. The names go in a circle, the types do not.
Inner :: struct {
	outer: pool.Outer,
}

inner_of :: proc(i: ^Inner) -> int {
	return i.outer.inner.n
}
