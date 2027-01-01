package outside

import "deep"

Failure :: enum {
	None,
	Missing,
}

// Plain all the way down.
Status :: union #shared_nil {
	Failure,
	Code,
}

Code :: enum {
	Fine,
	Broken,
}

// Has the name of a plain type in app.
Note :: struct {
	at: ^int,
}

Alias :: deep.Deepest

Either :: union {
	int,
	^int,
}

Box :: struct($T: typeid) {
	value: T,
}

@(private = "file")
kept: ^int

drop :: proc() {
	free(kept)
	kept = nil
}

status :: proc(n: int) -> Status {
	return Failure.Missing if n > 2 else nil
}

note :: proc() -> Note {
	kept = new(int)
	return {kept}
}

inner :: proc() -> Alias {
	kept = new(int)
	return {kept}
}

either :: proc() -> Either {
	kept = new(int)
	return kept
}

box :: proc() -> Box(^int) {
	kept = new(int)
	return {kept}
}

count_box :: proc() -> Box(int) {
	return {3}
}

first :: proc(list: []string) -> string {
	return list[0]
}
