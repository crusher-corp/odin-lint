package app

import "core:fmt"
import "core:strings"

import "../outside" // trusted: only borrows

from_outside :: proc() {
	a := strings.clone("home")
	v := outside.first({a})
	delete(a)
	fmt.println(v) // want
}

from_outside_owner :: proc() {
	list := make([]string, 1)
	list[0] = strings.clone("home")
	v := outside.first(list)
	delete(list[0])
	fmt.println(v) // want
	delete(list)
}
