// Planted cases for `leak`: a procedure that destroys a struct and forgets a field of it.
package leak_forgotten

import "core:fmt"
import "core:strings"

Mesh :: struct {
	verts: []f32,
	faces: []int,
}

mesh_make :: proc() -> Mesh {
	return {verts = make([]f32, 9), faces = make([]int, 3)}
}

mesh_destroy :: proc(m: ^Mesh) { // want
	delete(m.verts)
}

Player :: struct {
	name:  string,
	items: [dynamic]int,
	seen:  map[int]bool,
	hp:    int,
}

player_add :: proc(p: ^Player, item: int) {
	append(&p.items, item)
	p.seen[item] = true
	p.hp += len(p.items)
}

player_init :: proc(p: ^Player, name: string) {
	copied := strings.clone(name)
	p.name = copied
}

// Forgets the name and the items.
player_free :: proc(p: ^Player) { // want
	delete(p.seen)
	p.hp = 0
}

// --- right ---

Whole :: struct {
	a, b: []int,
}

whole_init :: proc(w: ^Whole) {
	w.a = make([]int, 3)
	w.b = make([]int, 3)
}

whole_destroy :: proc(w: ^Whole) {
	delete(w.a)
	whole_rest(w)
}

whole_rest :: proc(w: ^Whole) {
	delete(w.b)
}

// The title is a literal in one place, so it cannot be freed.
Window :: struct {
	rows:  []int,
	title: string,
}

window_init :: proc(w: ^Window, n: int) {
	w.rows = make([]int, n)
	w.title = n > 3 ? "big" : "small"
	if n > 9 {
		w.title = fmt.aprintf("%d", n)
	}
}

window_destroy :: proc(w: ^Window) {
	delete(w.rows)
}

// The scratch list is in the temporary allocator, the log is handed to whoever asks for it.
Job :: struct {
	input:   []int,
	scratch: []int,
	log:     [dynamic]string,
}

job_init :: proc(j: ^Job) {
	j.input = make([]int, 3)
	j.scratch = make([]int, 3, context.temp_allocator)
	append(&j.log, "start")
}

job_take_log :: proc(j: ^Job) -> []string {
	return j.log[:]
}

job_destroy :: proc(j: ^Job) {
	delete(j.input)
}

// Each ends its own part of the stage.
Stage :: struct {
	lights, actors: [dynamic]int,
}

lights_free :: proc(s: ^Stage) {
	delete(s.lights)
}

stage_run :: proc() {
	s: Stage
	append(&s.lights, 1)
	append(&s.actors, 1)
	lights_free(&s)
}

// This ends one part of it, and the name does not say that it ends the whole.
mesh_drop_verts :: proc(w: ^Whole) {
	delete(w.a)
	w.a = nil
}

// The caller frees the buffer through the variable it made it in.
Reader :: struct {
	lines:  [dynamic]int,
	buffer: []u8,
}

read_all :: proc() -> int {
	buffer := make([]u8, 64)
	defer delete(buffer)
	r := Reader {
		buffer = buffer,
	}
	defer reader_destroy(&r)
	append(&r.lines, 3)
	return len(r.lines) + len(r.buffer)
}

reader_destroy :: proc(r: ^Reader) {
	delete(r.lines)
}

main :: proc() {
	m := mesh_make()
	defer mesh_destroy(&m)
	p: Player
	defer player_free(&p)
	player_init(&p, "x")
	player_add(&p, 3)
	w: Whole
	whole_init(&w)
	mesh_drop_verts(&w)
	defer whole_destroy(&w)
	win: Window
	window_init(&win, 3)
	defer window_destroy(&win)
	stage_run()
	j: Job
	job_init(&j)
	defer job_destroy(&j)
	fmt.println(len(m.faces), m.verts, job_take_log(&j), win.title, read_all())
}
