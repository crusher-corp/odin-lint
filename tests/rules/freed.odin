package freed

Node :: struct {
	next: ^Node,
	buf:  []u8,
}

use :: proc(p: ^int) {}
refill :: proc(n: ^Node) {}
fail :: proc() -> bool {return false}

used_after :: proc() {
	p := new(int)
	free(p)
	p^ = 1 // want
}

passed_after :: proc() {
	p := new(int)
	free(p)
	use(p) // want
}

twice :: proc() {
	p := new(int)
	free(p)
	free(p) // want
}

through_a_copy :: proc() {
	p := new(int)
	q := p
	free(p)
	q^ = 1 // want
}

on_one_path :: proc(done: bool) {
	p := new(int)
	if done {
		free(p)
	}
	p^ = 1 // want
}

around_the_loop :: proc() {
	p := new(int)
	for _ in 0 ..< 3 {
		p^ = 1 // want
		free(p) // want
	}
}

by_defer_too :: proc() {
	p := new(int)
	defer free(p) // want
	free(p)
}

returned_after_defer :: proc() -> ^int {
	p := new(int)
	defer free(p)
	return p // want
}

freed_before_early_return :: proc() -> bool {
	p := new(int)
	defer free(p) // want
	if fail() {
		free(p)
		return false
	}
	return true
}

in_a_field :: proc(n: ^Node) {
	delete(n.buf)
	n.buf[0] = 1 // want
}

appended_after :: proc() {
	list: [dynamic]int
	delete(list)
	append(&list, 1) // want
}

next_of_freed :: proc(first: ^Node) {
	n := first
	for n != nil {
		free(n)
		n = n.next // want
	}
}

in_a_switch :: proc(x: int) {
	p := new(int)
	switch x {
	case 1:
		free(p)
	case 2:
		p^ = 2
	}
	p^ = 3 // want
}

// --- nothing below is wrong ---

ok_deferred :: proc() -> int {
	p := new(int)
	defer free(p)
	p^ = 1
	return p^
}

ok_set_again :: proc() {
	p := new(int)
	free(p)
	p = new(int)
	p^ = 1
	free(p)
	p = nil
	if p == nil {
		return
	}
}

ok_early_return :: proc() {
	p := new(int)
	if fail() {
		free(p)
		return
	}
	p^ = 1
	free(p)
}

ok_list :: proc(first: ^Node) {
	n := first
	for n != nil {
		next := n.next
		free(n)
		n = next
	}
}

ok_each_time_round :: proc() {
	for _ in 0 ..< 3 {
		p := new(int)
		defer free(p)
		p^ = 1
	}
}

ok_break :: proc() {
	p := new(int)
	for {
		if fail() {
			free(p)
			break
		}
		p^ = 1
	}
}

ok_refilled :: proc(n: ^Node) {
	delete(n.buf)
	refill(n)
	n.buf[0] = 1
}

ok_other_variable :: proc() {
	p, q := new(int), new(int)
	free(p)
	q^ = 1
	free(q)
}

ok_switch :: proc(x: int) {
	p := new(int)
	switch x {
	case 1:
		p^ = 1
	case:
		p^ = 2
	}
	free(p)
}

ok_silenced :: proc() {
	p := new(int)
	free(p)
	// lint:ignore freed: shows that a reasoned ignore works
	p^ = 1
}

Problem :: enum {
	None,
	Bad,
}

ok_freed_on_error :: proc() -> (res: ^int, err: Problem) {
	p := new(int)
	defer if err != nil {
		free(p)
	}
	problem() or_return
	return p, nil
}

ok_freed_unless_done :: proc() -> (res: ^int, ok: bool) {
	p := new(int)
	defer if !ok {
		free(p)
	}
	return p, true
}

bad_freed_on_success :: proc() -> (res: ^int, err: Problem) {
	p := new(int)
	defer if err == .None {
		free(p)
	}
	return p, .None // want
}

bad_freed_on_failure :: proc() -> (res: ^int, err: Problem) {
	p := new(int)
	defer if err != nil {
		free(p) // want
	}
	free(p)
	problem() or_return
	return nil, nil
}

problem :: proc() -> Problem {
	return .Bad
}

Pair :: struct {
	buf:    []int,
	buffer: []int,
}

bad_longer_name :: proc(p: ^Pair, fresh: []int) {
	delete(p.buffer)
	p.buf = fresh
	p.buffer[0] = 1 // want
}

// `or_return` runs the deferred free only on the way out.
ok_after_or_return :: proc() -> (n: int, ok: bool) {
	p := new(int)
	defer free(p)
	n = may_fail() or_return
	p^ = n
	return p^, true
}

may_fail :: proc() -> (n: int, ok: bool) {
	return 1, true
}

// --- what a called procedure frees ---

Boss :: struct {
	hp:   int,
	refs: int,
	name: string,
}

Level :: struct {
	boss: ^Boss,
	tags: []int,
}

Squad :: struct {
	size:   int,
	leader: ^Boss,
}

retire :: proc(b: ^Boss) {
	b^ = {}
	free(b)
}

retire_if_any :: proc(b: ^Boss) {
	if b == nil {
		return
	}
	retire(b)
}

release :: proc(b: ^Boss) {
	b.refs -= 1
	if b.refs == 0 {
		free(b)
	}
}

kill :: proc(l: ^Level) {
	old := l.boss
	free(old)
}

kill_and_clear :: proc(l: ^Level) {
	free(l.boss)
	l.boss = nil
}

replace :: proc(l: ^Level) {
	free(l.boss)
	l^ = {
		boss = new(Boss),
	}
}

kill_then_refill :: proc(l: ^Level) {
	kill(l)
	fill(l)
}

fill :: proc(l: ^Level) {
	l.boss = new(Boss)
}

hurt :: proc(l: ^Level) {
	l.boss.hp -= 1
}

hurt_if_alive :: proc(l: ^Level, alive: bool) {
	if alive {
		l.boss.hp -= 1
	}
}

squad_end :: proc(s: Squad) {
	free(s.leader)
}

free_second :: proc(first, second: ^Boss) {
	free(second)
}

tree_free :: proc(n: ^Node) {
	if n == nil {
		return
	}
	tree_free(n.next)
	delete(n.buf)
	free(n)
}

freed_by_call :: proc(b: ^Boss) {
	retire(b)
	b.hp = 1 // want
}

freed_by_two_calls :: proc(b: ^Boss) -> int {
	retire_if_any(b)
	return b.hp // want
}

freed_by_call_then_here :: proc(b: ^Boss) {
	retire(b)
	free(b) // want
}

freed_tree :: proc(n: ^Node) -> ^Node {
	tree_free(n)
	return n.next // want
}

field_freed_by_call :: proc(l: ^Level) {
	kill(l)
	l.boss.hp = 1 // want
}

field_used_by_call :: proc(l: ^Level) {
	kill(l)
	hurt(l) // want
}

field_freed_by_two_calls :: proc(l: ^Level) {
	kill(l)
	kill(l) // want
}

copy_kept_over_call :: proc(l: ^Level) {
	boss := l.boss
	kill_and_clear(l)
	boss.hp = 1 // want
}

by_name :: proc(a, b: ^Boss) {
	free_second(second = a, first = b)
	b.hp = 1
	a.hp = 1 // want
}

deferred_call :: proc() -> ^Boss {
	b := new(Boss)
	defer retire(b)
	return b // want
}

two_owners :: proc(b: ^Boss) {
	one := Squad{1, b}
	two := Squad {
		leader = b,
	}
	squad_end(one)
	squad_end(two) // want
}

owner_copied :: proc(s: Squad) -> int {
	other := s
	free(s.leader)
	return other.leader.hp // want
}

freed_in_list :: proc(all: []^Boss) {
	for b in all {
		if b.hp == 0 {
			free(b)
		}
	}
	for b in all {
		b.hp = 1 // want
	}
}

// Not bugs.

counted :: proc(b: ^Boss) {
	release(b)
	b.hp = 1
}

cleared_by_call :: proc(l: ^Level) -> bool {
	kill_and_clear(l)
	return l.boss == nil || l.boss.hp > 0
}

replaced_by_call :: proc(l: ^Level) {
	replace(l)
	l.boss.hp = 1
	kill_then_refill(l)
	hurt(l)
}

set_after_call :: proc(l: ^Level) {
	kill(l)
	l.boss = new(Boss)
	hurt(l)
	kill(l)
	fill(l)
	hurt(l)
}

told_apart :: proc(l: ^Level) {
	kill(l)
	hurt_if_alive(l, false)
}

other_freed :: proc(a, b: ^Boss) {
	free_second(a, b)
	a.hp = 1
}

moved_out :: proc(s: ^Squad) -> int {
	old := s^
	s.leader = new(Boss)
	free(old.leader)
	return s.leader.hp
}

grown :: proc(n: ^Node) {
	old := n^
	n.buf = make([]u8, 2 * len(old.buf))
	copy(n.buf, old.buf)
	delete(old.buf)
	n.buf[0] = 1
}

refilled_between :: proc(l: ^Level) {
	old := l.boss
	fill(l)
	free(old)
	l.boss.hp = 1
}

all_freed :: proc(all: ^[dynamic]^Boss) {
	for b in all {
		b.hp = 0
		free(b)
	}
	clear(all)
	for b in all {
		b.hp = 1
	}
}

some_taken_out :: proc(all: ^[dynamic]^Boss) {
	kept := 0
	for b in all {
		if b.hp == 0 {
			free(b)
			continue
		}
		all[kept] = b
		kept += 1
	}
	resize(all, kept)
	for b in all {
		b.hp = 1
	}
}

freed_backwards :: proc(all: ^[dynamic]^Boss) {
	for turn in 0 ..< 3 {
		#reverse for b, i in all {
			if b.hp == turn {
				free(b)
				unordered_remove(all, i)
			}
		}
	}
	for b in all {
		b.hp = 1
	}
}
