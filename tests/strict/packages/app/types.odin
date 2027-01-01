// Values whose types are declared in a package that is not checked.
package app

import "../outside" // trusted: only adds numbers

// Plain, unlike the one in outside. The compiler gives both the same name, so neither is followed.
Note :: struct {
	at: int,
}

// A name that is plain in the packages of Odin.
Source_Code_Location :: struct {
	at: ^int,
}

plain_from_outside :: proc() -> bool {
	s := outside.status(3)
	before := s
	m: Maybe(int) = 4
	return s != nil && before == s && m.? == 4
}

same_name :: proc() -> int {
	own := Note{1} // want
	n := outside.note() // want
	outside.drop()
	return n.at^ + own.at
}

two_away :: proc() -> int {
	n := outside.inner() // want
	outside.drop()
	return n.at^
}

in_union :: proc() -> int {
	e := outside.either() // want
	outside.drop()
	return e.(^int)^
}

in_instance :: proc() -> int {
	b := outside.box() // want
	outside.drop()
	return b.value^
}

own_location :: proc() -> int {
	a := Source_Code_Location{new(int)} // want
	b := a // want
	free(a.at)
	return b.at^
}
