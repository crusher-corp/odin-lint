package leak_leaves

import "core:mem"
import "core:strings"

Rec :: union {
	string,
	int,
}

parse :: proc(r: []u8, at: ^int) -> (rec: Rec, ok: bool) {
	if at^ >= len(r) {return}
	at^ += 1
	return int(r[at^ - 1]), true
}

skip :: proc(r: []u8, at: int) -> (n: int, ok: bool) {
	return 1, at < len(r)
}

destroy_all :: proc(recs: []Rec) {
	for r in recs {
		if s, ok := r.(string); ok {delete(s)}
	}
	delete(recs)
}

// Lost when the loop leaves early.
response :: proc(r: []u8, allocator := context.allocator) -> (recs: []Rec, ok: bool) {
	context.allocator = allocator
	list := make([dynamic]Rec, 0) // want
	at := 0
	for _ in 0 ..< 3 {
		at += skip(r, at) or_return
	}
	for _ in 0 ..< 3 {
		rec, rec_ok := parse(r, &at)
		if !rec_ok {
			destroy_all(list[:])
			return
		}
		append(&list, rec)
	}
	return list[:], true
}

Value :: union {
	^string,
	^[]Value,
	^Pairs,
}
Pairs :: distinct []Value

// Lost in a nested procedure, when the next step fails.
build :: proc(n: int, allocator := context.allocator) -> (Value, mem.Allocator_Error) {
	inner :: proc(n: int) -> (v: Value, err: mem.Allocator_Error) {
		switch n {
		case 0:
			box := new(string) or_return // want
			box^ = strings.clone("x") or_return
			return box, nil
		case 1:
			arr := new([]Value) or_return // want
			arr^ = make([]Value, n) or_return
			for _, i in arr {
				arr[i] = inner(n - 1) or_return
			}
			return arr, nil
		case 2:
			list := make([dynamic]Value, 0, n) or_return // want
			for i in 0 ..< n {
				append(&list, inner(i) or_return) or_return
			}
			all := new(Pairs) or_return
			all^ = Pairs(list[:])
			return all, nil
		}
		return nil, nil
	}
	context.allocator = allocator
	return inner(n)
}

// The rest lose nothing.

Err :: union {
	mem.Allocator_Error,
	int,
}
read :: proc(n: int) -> (data: []u8, err: Err) {
	if n > 9 {return nil, n}
	return make([]u8, n), nil
}

// Nothing was read when the error is set, whichever way that is asked.
load :: proc(n: int, allocator := context.allocator) -> (out: []u8, err: Err) {
	context.allocator = allocator
	data, data_err := read(n)
	if _, full := data_err.(mem.Allocator_Error); full {return nil, 1}
	if data_err != nil {return nil, 2}
	return data, nil
}

// An empty list holds no memory.
some :: proc(n: int) -> (out: []int) {
	list := make([dynamic]int)
	for i in 0 ..< n {append(&list, i)}
	if len(list) > 0 {out = list[:]}
	return
}

// `d_err` is set there, so `err` is, and the `defer` frees.
undone :: proc(n: int) -> (out: []int, err: Err) {
	list := make([dynamic]int, 0, n) or_return
	defer if err != nil {delete(list)}
	for i in 0 ..< n {
		d, d_err := read(i)
		if d_err != nil {
			return nil, d_err
		}
		append(&list, len(d))
		delete(d)
	}
	return list[:], nil
}
