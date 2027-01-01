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
