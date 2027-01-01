package freed_result

Error :: enum {
	None,
	Bad,
}

read :: proc(into: []u8) -> Error {
	return into[0] == 1 ? .Bad : .None
}

// The caller gets what was freed.

left_by_or_return :: proc(n: int) -> (data: []u8, err: Error) {
	data = make([]u8, n)
	defer if err != nil {delete(data)} // want
	read(data) or_return
	return
}

left_before_ok :: proc(n: int) -> (data: []u8, ok: bool) {
	data = make([]u8, n)
	defer if !ok {delete(data)} // want
	if n > 4 {return}
	ok = true
	return
}

left_after_a_test :: proc(n: int) -> (node: ^int, err: Error) {
	node = new(int)
	err = read({u8(n)})
	if err != nil {
		free(node) // want
		return
	}
	return
}

freed_on_one_path :: proc(n: int) -> (node: ^int, ok: bool) {
	node = new(int)
	ok = n > 2
	if !ok {free(node)} // want
	return
}

// The rest return nothing that was freed.

lists_its_results :: proc(n: int) -> (data: []u8, err: Error) {
	data = make([]u8, n)
	defer if err != nil {delete(data)}
	if e := read(data); e != nil {return nil, e}
	return data, nil
}

sets_it_to_nil :: proc(n: int) -> (data: []u8, err: Error) {
	data = make([]u8, n)
	defer if err != nil {
		delete(data)
		data = nil
	}
	read(data) or_return
	return
}

only_when_good :: proc(n: int) -> (data: []u8, ok: bool) {
	data = make([]u8, n)
	defer if !ok {delete(data)}
	ok = true
	return
}

never_failed :: proc(n: int) -> (data: []u8, err: Error) {
	data = make([]u8, n)
	defer if err != nil {delete(data)}
	return
}

failure_left_earlier :: proc(n: int) -> (data: []u8, err: Error) {
	err = read({u8(n)})
	if err != nil {return}
	data = make([]u8, n)
	defer if err != nil {delete(data)}
	return
}

in_a_local :: proc(n: int) -> (data: []u8, err: Error) {
	bytes := make([]u8, n)
	defer if err != nil {delete(bytes)}
	read(bytes) or_return
	return bytes, nil
}
