package freed_views

import "core:fmt"
import "core:mem"

Mesh :: struct {
	verts: []f32,
}

copy_then_free :: proc() {
	a := Mesh{make([]f32, 4)}
	b := a
	delete(a.verts)
	fmt.println(b.verts[0]) // want
}

resized :: proc() {
	old, _ := mem.alloc(16)
	bigger, _ := mem.resize(old, 16, 4096)
	(cast(^int)old)^ = 3 // want
	mem.free(bigger)
}

element_freed :: proc(names: ^map[int]string) {
	name := names[1]
	delete(name)
	fmt.println(names[1]) // want
}

element_freed_list :: proc(meshes: []Mesh) {
	m := meshes[0]
	delete(m.verts)
	fmt.println(meshes[0].verts[0]) // want
}
