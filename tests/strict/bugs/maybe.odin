// A reference inside a Maybe is still that reference.
package bugs

Slot :: struct {
	at: Maybe(^int),
}

maybe_then_freed :: proc() -> int {
	p := new(int)
	m: Maybe(^int) = p
	q := m.?
	free(p)
	return q^ // want
}

keep_in :: proc(s: ^Slot, p: ^int) {
	s.at = p
}

maybe_in_field :: proc() -> int {
	p := new(int)
	s: Slot
	keep_in(&s, p)
	free(p) // want
	if q, ok := s.at.?; ok {
		return q^
	}
	return 0
}

hand_out :: proc(m: Maybe($T)) -> T {
	return m.?
}

maybe_handed_out :: proc() -> int {
	p := new(int)
	q := hand_out(Maybe(^int)(p)) // want
	free(p)
	return q^ // want
}

maybe_in_loop :: proc(n: int) -> int {
	kept: Maybe(^int)
	sum := 0
	for _ in 0 ..< n {
		if old, ok := kept.?; ok { // want
			sum += old^
		}
		p := new(int)
		kept = p
		free(p)
	}
	return sum
}
