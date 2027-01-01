package stale_local

import "core:fmt"
import "core:strings"
import "core:time"

Listener :: struct {
	hits: int,
	name: string,
}

Screen :: struct {
	title: string,
	focus: ^Listener,
	rows:  []int,
}

status: string
listeners: [dynamic]^Listener
names: [dynamic]string
letters: [dynamic]u8
current: ^Listener
steps: []int
by_name: map[string]^Listener

register :: proc(l: ^Listener) {append(&listeners, l)}
register_if :: proc(l: ^Listener) {if l.hits > 3 {append(&listeners, l)}}
unregister :: proc() {pop(&listeners)}
set_current :: proc(l: ^Listener) {current = l}
focus :: proc(s: ^Screen, l: ^Listener) {s.focus = l}
look :: proc() -> int {return len(listeners)}

// --- planted ---

text_in_global :: proc(n: int) {
	buf: [32]u8
	status = fmt.bprintf(buf[:], "level %d", n) // want
}

text_through_a_name :: proc(n: int) {
	buf: [32]u8
	text := fmt.bprintf(buf[:], "level %d", n)
	status = strings.trim_space(text) // want
}

text_in_the_callers :: proc(s: ^Screen, n: int) {
	buf: [32]u8
	s.title = string(buf[:n]) // want
}

pointer_in_list :: proc() {
	l := Listener{}
	append(&listeners, &l) // want
}

pointer_through_call :: proc() {
	l := Listener{}
	register(&l) // want
	time.sleep(time.Millisecond)
	fmt.println(look())
}

pointer_into_param :: proc(s: ^Screen) {
	l := Listener{}
	focus(s, &l) // want
}

slice_literal :: proc() {
	steps = []int{1, 2, 3} // want
}

pointer_in_map :: proc() {
	l := Listener{}
	by_name["one"] = &l // want
}

// --- not faults ---

set_back :: proc() {
	l := Listener{}
	old := current
	current = &l
	defer current = old
	fmt.println(look())
}

set_back_by_call :: proc() {
	l := Listener{}
	set_current(&l)
	fmt.println(look())
	set_current(nil)
}

taken_out :: proc() {
	l := Listener{}
	register(&l)
	defer unregister()
	fmt.println(look())
}

taken_out_here :: proc() {
	l := Listener{}
	append(&listeners, &l)
	defer pop(&listeners)
	fmt.println(look())
}

maybe_kept :: proc() {
	l := Listener{}
	register_if(&l)
}

copied :: proc(n: int) {
	buf: [32]u8
	text := fmt.bprintf(buf[:], "level %d", n)
	append(&letters, text)
	append(&letters, ..buf[:])
	status = strings.clone(text)
	append(&names, strings.clone(text))
}

by_reference :: proc(all: []Listener) {
	for &l in all {
		append(&listeners, &l)
	}
}

lasting :: proc() {
	@(static) l: Listener
	current = &l
	@(static) table := [3]int{1, 2, 3}
	steps = table[:]
}

allocated :: proc() {
	l := new(Listener)
	register(l)
	current = l
	list := make([]int, 4)
	steps = list[1:]
}

kept_by_a_local :: proc() -> int {
	l := Listener{}
	s := Screen{focus = &l}
	focus(&s, &l)
	return s.focus.hits
}

the_callers_own :: proc(s: ^Screen, l: ^Listener) {
	s.focus = l
	s.title = l.name
	current = &s.focus^
}

find_or_add :: proc(name: string) -> (l: ^Listener, ok: bool) {
	l = new(Listener)
	l.name = name
	by_name[name] = l
	register(l)
	return l, true
}

main :: proc() {
	l := Listener{}
	register(&l)
}
