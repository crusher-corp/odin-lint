// caught: lint
// says: [freed]
// Two structs hold the same pointer and both free it.
package bug

Enemy :: struct {
	hp: int,
}

Squad :: struct {
	leader: ^Enemy,
}

squad_destroy :: proc(s: Squad) {
	free(s.leader)
}

main :: proc() {
	e := new(Enemy)
	a := Squad{e}
	b := Squad{e}
	squad_destroy(a)
	squad_destroy(b)
}
