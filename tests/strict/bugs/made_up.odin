// Procedures made from numbers.
package bugs

Number_Or_Proc :: struct #raw_union {
	number: uintptr,
	call:   proc(), // want
}

Number_Or_Type :: struct #raw_union {
	number: u64,
	type:   typeid, // want
}

call_number :: proc(n: uintptr) {
	(transmute(proc())n)() // want
}

call_read :: proc(n: uintptr) {
	r: Number_Or_Proc
	r.number = n
	r.call()
}
