// A list of borrows, and what is found through it.
package bugs

import "core:fmt"
import "core:strings"

first_of :: proc(list: []string) -> string {
	return list[0]
}

same_list :: proc(list: []string) -> []string {
	return list
}

drop_text :: proc(s: string) -> string {
	delete(s) // takes: s
	return "x"
}

two_lists :: proc(list: []string, s: string) {
	fmt.println(list, s)
}

drop_and_show :: proc(s: string, list: []string) {
	delete(s) // takes: s
	fmt.println(list)
}

drop_and_show_all :: proc(s: string, lists: ..[]string) {
	delete(s) // takes: s
	fmt.println(lists)
}

views_found :: proc() {
	a := strings.clone("home")
	y := []string{a}
	v := first_of(y)
	delete(a)
	fmt.println(v) // want
}

views_same :: proc() {
	a := strings.clone("home")
	y := []string{a}
	v := same_list(y)
	delete(a)
	fmt.println(v) // want
}

views_sliced :: proc() {
	a := strings.clone("home")
	y := [1]string{a}
	s := y[:]
	delete(a)
	fmt.println(s) // want
}

views_filled_later :: proc() {
	a := strings.clone("home")
	y := [1]string{"x"}
	s := y[:]
	y[0] = a
	delete(a)
	fmt.println(s) // want
}

views_replaced :: proc() {
	a := strings.clone("home")
	y := [1]string{a}
	v := first_of(y[:])
	y[0] = "x"
	delete(a)
	fmt.println(v) // want
}

views_looped :: proc() {
	a := strings.clone("home")
	y := [1]string{a}
	s := y[:]
	for i in 0 ..< 2 {
		fmt.println(s) // want
		if i == 0 {
			delete(a) // want
		}
	}
}

views_deferred :: proc() {
	a := strings.clone("home")
	y := [1]string{a}
	s := y[:]
	defer fmt.println(s) // want
	delete(a)
}

// The arguments and the elements are made one after the other.
views_in_order :: proc() {
	a := strings.clone("home")
	two_lists([]string{a}, drop_text(a)) // want
	b := strings.clone("home")
	two_lists([]string{b, drop_text(b)}, "") // want
}

views_both :: proc() {
	a := strings.clone("home")
	drop_and_show(a, []string{a}) // want
	b := strings.clone("home")
	drop_and_show_all(b, []string{"x"}, []string{b}) // want
}

show_texts :: proc(list: ..string) {
	fmt.println(list)
}

views_variadic :: proc() {
	a := strings.clone("home")
	show_texts(a, drop_text(a)) // want
}
