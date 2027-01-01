// Generic procedures, whose names can mean something else for each type they are used with.
package bugs

kept :: proc(x: int) {}

freed :: proc(x: ^int) {
	free(x)
}

done_with :: proc {
	kept,
	freed,
}

each_type :: proc(x: $T) {
	done_with(x) // want
}

freed_for_one_type :: proc() {
	n := new(int)
	each_type(1)
	each_type(n)
	n^ = 2
}

// Nothing uses it, so the compiler does not know what the names in it mean.
never_used :: proc(items: []$T) { // want
	for &item in items {
		p := &item
		free(p)
	}
}

freed_when_wide :: proc(x: $T, p: ^int) {
	when size_of(T) == 8 { // want
		free(p)
	}
}

kept_when_narrow :: proc(x: $T, p: ^int) {
	when size_of(T) == 4 { // want
		return
	}
	free(p)
}

one_of :: proc(x: $T, p, q: ^int) -> ^int {
	return p when size_of(T) == 8 else q
}

used_with_two_sizes :: proc() {
	a, b := new(int), new(int)
	freed_when_wide(i32(1), a)
	freed_when_wide(1, a)
	kept_when_narrow(i32(1), b)
	kept_when_narrow(1, b) // want
}

second_of_two_sizes :: proc() -> int {
	a, b := new(int), new(int)
	defer free(a)
	one := one_of(1, a, b)
	two := one_of(i32(1), a, b)
	free(b)
	return one^ + two^ // want
}
