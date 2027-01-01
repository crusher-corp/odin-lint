// The package `tests/contracts.sh` builds with checked.sh. Every case but "holds" must stop at the contract after
// `// breaks:`, and nothing may be said about the contracts of the others.
package contract_cases

import "core:os"

// requires: n > 0
// ensures: result > 0
half_up :: proc(n: int) -> int {
	return (n + 1) / 2 - (n == 7 ? 4 : 0)
}

// ensures: result == (a > b ? a : b)
larger :: proc(a, b: int) -> int {
	if a == 13 {
		return b
	}
	return a if a > b else b
}

// ensures: result1 ==> result0 >= 0 && result0 < len(s) && s[result0] == x
// ensures: !result1 ==> (forall i in 0..<len(s): s[i] != x)
find :: proc(s: []int, x: int) -> (int, bool) {
	if x == 99 {
		return 0, true
	}
	if x == 98 {
		return 0, false
	}
	for v, i in s {
		if v == x {
			return i, true
		}
	}
	return 0, false
}

// ensures: forall i in 0..<len(s): s[i] == old(s[i]) + by
// ensures: len(s) > 0 ==> s[0] == old(s[0]) + by
raise :: proc(s: []int, by: int) {
	// invariant: forall i in 0..<index: s[i] == old(s[i]) + by
	for &v in s {
		v += by
	}
	if by == 5 {
		s[len(s) - 1] = 0
	}
}

Stack :: struct {
	// invariant: count >= 0 && count <= len(items)
	items: [4]int,
	count: int,
}

// requires: s.count < len(s.items)
// ensures: s.count == old(s.count) + 1
// ensures: s.items[old(s.count)] == x
push :: proc(s: ^Stack, x: int) {
	s.items[s.count] = x
	s.count += x == 50 ? 2 : 1
}

spoil :: proc(s: ^Stack, by: int) {
	s.count += by
}

// ensures: n > 0 ==> result > 0
total :: proc(n: int) -> (sum: int) {
	// invariant: sum >= 0 && sum <= 10 * i
	for i := 0; i < n; i += 1 {
		if i == 6 {
			sum = -1
		} else {
			sum += 1
		}
	}
	return
}

// Stays where it is at 7.
count_down :: proc(n: int) -> (turns: int) {
	n := n
	// decreases: n
	// invariant: n >= 0
	for n > 0 {
		if n != 7 || turns > 20 {
			n -= 1
		}
		turns += 1
	}
	return
}

// Goes past 0 if n is odd.
by_twos :: proc(n: int) -> (turns: int) {
	n := n
	// decreases: n
	for n != 0 && turns < 20 {
		n -= 2
		turns += 1
	}
	return
}

// The loop inside starts anew three times, and its third turn is one too many.
inner_turns :: proc(s: []int) -> (turns: int) {
	for _ in 0 ..< 3 {
		// decreases: 1 - index
		for _ in s {
			turns += 1
		}
	}
	return
}

// A loop whose last turn breaks what the invariant says: seen only once it is done.
count_up :: proc(n: int) -> (sum: int) {
	// invariant: sum == i || n != 3
	for i in 0 ..< n {
		sum += i == n - 1 ? 2 : 1
	}
	return
}

// ensures: exists i in 0..<len(s): s[i] == result
pick :: proc(s: []int) -> int {
	return s[0] + (s[0] == 3 ? 100 : 0)
}

// ensures: forall i, j in 0..<len(s): i < j ==> s[i] <= s[j]
sort :: proc(s: []$T) {
	outer: for i in 1 ..< len(s) {
		// invariant: j >= 0 && j <= i
		for j := i; j > 0; j -= 1 {
			if s[j - 1] <= s[j] {
				continue outer
			}
			if s[j] == 77 {
				break
			}
			s[j - 1], s[j] = s[j], s[j - 1]
		}
	}
}

// Nothing in a contract wraps around: `n + 1 > n` is true for the largest number too.
// ensures: n + 1 > n
// ensures: old(n) == n
largest :: proc(n: int) -> bool {
	return n == max(int)
}

// requires: list != nil ==> n >= 0
// ensures: list != nil ==> len(list) == old(len(list)) + n
// ensures: list != nil ==> (forall i in 0..<old(len(list)): list[i] == old(list[i]))
// ensures: table != nil ==> table[1] == old(table[1])
// ensures: table != nil ==> (forall i in 0..<4: table[i] == old(table[i]))
grow :: proc(list: ^[dynamic]int, table: ^[4]int, n: int) {
	for i in 0 ..< n {
		if list != nil {
			append(list, i)
		}
	}
	if n == 3 {
		list[0] = 8
	}
	if table != nil && n == 2 {
		table[2] += 1
	}
}

Node :: struct {
	next:  ^Node,
	value: int,
}

// requires: n != nil ==> n.value > 0
// ensures: n != nil ==> n.value == old(n.value) + 1
bump :: proc(n: ^Node) {
	if n != nil {
		n.value += n.value == 9 ? 2 : 1
	}
}

// The contract calls the procedure it belongs to, which is not checked in turn.
// ensures: n > 0 ==> result == n * factorial(n - 1)
factorial :: proc(n: int) -> int {
	if n <= 0 {
		return n == -1 ? 2 : 1
	}
	return n * factorial(n - 1)
}

holds :: proc(n: int) {
	s := []int{5, 4, 3, 2, 1}
	stack: Stack
	node := Node{nil, n}
	half_up(n)
	assert(larger(n, 4) == 4)
	at, ok := find(s, 2)
	assert(ok && at == 3)
	_, ok = find(s, 9)
	assert(!ok)
	raise(s, 1)
	raise(nil, 1)
	push(&stack, 7)
	spoil(&stack, 1)
	assert(total(4) == 4 && total(0) == 0 && count_up(5) == 6)
	assert(count_down(6) == 6 && by_twos(4) == 2 && inner_turns(s[:2]) == 6)
	pick(s)
	sort(s)
	sort([]f32{2, 1})
	largest(max(int))
	bump(&node)
	bump(nil)
	list := make([dynamic]int, 2)
	defer delete(list)
	grow(&list, &stack.items, n)
	grow(nil, nil, n)
	assert(factorial(5) == 120 && s[0] == 2)
}

main :: proc() {
	n := len(os.args) - 1 // 1, and not known when compiling
	s := []int{5, 4, 3, 2, 1}
	stack := Stack {
		count = n,
	}
	node := Node{nil, 9 * n}
	switch os.args[1] {
	case "holds":
		holds(n)
	case "requires": // breaks: Requires: n > 0
		half_up(n - 1)
	case "ensures": // breaks: Ensures: result > 0
		half_up(7 * n)
	case "choice": // breaks: Ensures: result == (a > b ? a : b)
		larger(13 * n, 4)
	case "results": // breaks: Ensures: result1 ==> result0 >= 0 && result0 < len(s) && s[result0] == x
		_, _ = find(s, 99 * n)
	case "forall": // breaks: Ensures: !result1 ==> (forall i in 0..<len(s): s[i] != x)
		s[4] = 98
		_, _ = find(s, 98 * n)
	case "old_elements": // breaks: Ensures: forall i in 0..<len(s): s[i] == old(s[i]) + by
		raise(s, 5 * n)
	case "room": // breaks: Requires: s.count < len(s.items)
		stack.count = 4 * n
		push(&stack, 1)
	case "old_field": // breaks: Ensures: s.count == old(s.count) + 1
		push(&stack, 50 * n)
	case "struct_before": // breaks: Requires (invariant of Stack): s.count >= 0 && s.count <= len(s.items)
		stack.count = -n
		spoil(&stack, 1)
	case "struct_after": // breaks: Ensures (invariant of Stack): s.count >= 0 && s.count <= len(s.items)
		spoil(&stack, 4 * n)
	case "loop": // breaks: Invariant: sum >= 0 && sum <= 10 * i
		total(8 * n)
	case "loop_end": // breaks: Invariant: sum == i || n != 3
		count_up(3 * n)
	case "stays": // breaks: Decreases: n
		count_down(8 * n)
	case "below_zero": // breaks: Decreases: n
		by_twos(3 * n)
	case "turns": // breaks: Decreases: 1 - index
		inner_turns(s[:3 * n])
	case "exists": // breaks: Ensures: exists i in 0..<len(s): s[i] == result
		s[0] = 3 * n
		pick(s)
	case "generic": // breaks: Ensures: forall i, j in 0..<len(s): i < j ==> s[i] <= s[j]
		s[4] = 77 * n
		s[3] = 78
		sort(s)
	case "list": // breaks: Ensures: list != nil ==> (forall i in 0..<old(len(list)): list[i] == old(list[i]))
		list := make([dynamic]int, 2)
		defer delete(list)
		grow(&list, nil, 3 * n)
	case "array": // breaks: Ensures: table != nil ==> (forall i in 0..<4: table[i] == old(table[i]))
		grow(nil, &stack.items, 2 * n)
	case "pointer": // breaks: Ensures: n != nil ==> n.value == old(n.value) + 1
		bump(&node)
	}
}
