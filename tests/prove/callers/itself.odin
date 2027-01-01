package callers

// Types that hold themselves, through a pointer, a slice and a growing array.

Pipe :: struct {
	tx:     []int,
	parent: ^Pipe,
	sent:   int,
}

Branch :: struct {
	kids:  []Branch,
	grown: [dynamic]Branch,
	size:  int,
}

// requires: len(xs) <= len(p.tx)
send :: proc(p: ^Pipe, xs: []int) -> int {
	return len(xs)
}

in_parts :: proc(t: ^Pipe, xs: []int) -> int {
	return send(t.parent, xs[:min(len(t.parent.tx), len(xs))])
}

all_at_once :: proc(t: ^Pipe, xs: []int) -> int {
	return send(t.parent, xs)
}

to_an_empty_one :: proc() -> int {
	top, low: Pipe
	low.parent = &top
	xs: [2]int
	return send(low.parent, xs[:]) // want
}

// ensures: result == b.size
size_of_branch :: proc(b: ^Branch) -> int {
	return b.size
}

// ensures: result >= 0
count_branches :: proc(b: []Branch) -> int {
	return len(b)
}
