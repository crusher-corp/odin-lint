package nil_status

Config :: struct {
	size: int,
}

load :: proc(path: string) -> (^Config, bool) {
	if path == "" {return nil, false}
	return new(Config), true
}

find :: proc(all: []Config, size: int) -> (found: ^Config) {
	for &c in all {
		if c.size == size {
			found = &c
			break
		}
	}
	return
}

always :: proc() -> (made: ^Config) {
	made = new(Config)
	return
}

resized :: proc(c: ^Config) -> (out: ^Config) {
	if c == nil {return}
	out = new(Config)
	return
}

status_dropped :: proc() -> int {
	c, _ := load("a")
	return c.size // want
}

status_not_looked_at :: proc() -> (size: int, fine: bool) {
	c, ok := load("a")
	size = c.size // want
	return size, ok
}

named_result :: proc(all: []Config) -> int {
	return find(all, 3).size // want
}

status_checked :: proc() -> int {
	c, ok := load("a")
	if !ok {return 0}
	return c.size
}

status_returned :: proc() -> (size: int, fine: bool) {
	c := load("a") or_return
	return c.size, true
}

pointer_checked :: proc() -> int {
	c, _ := load("a")
	return c != nil ? c.size : 0
}

status_asserted :: proc() -> int {
	c, ok := load("a")
	assert(ok)
	return c.size
}

named_result_checked :: proc(all: []Config) -> int {
	c := find(all, 3)
	return c == nil ? 0 : c.size
}

named_result_always_set :: proc() -> int {
	return always().size
}

nil_only_for_nil :: proc(c: ^Config) -> int {
	return resized(c).size
}
