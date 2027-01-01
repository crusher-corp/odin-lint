package freed_allocator

import "core:encoding/json"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"

Node :: struct {
	name: string,
	kids: []Node,
}

Tree :: union {
	string,
	[]Tree,
}

Pool :: struct {
	allocator: mem.Allocator,
	block:     []byte,
}

// --- freed with another allocator than it came from ---

made_with_param :: proc(tag: []byte, allocator := context.allocator) -> bool {
	derived := make([]byte, len(tag), allocator)
	defer delete(derived) // want
	copy(derived, tag)
	return slice.equal(derived, tag)
}

made_by_a_call :: proc(name: string, allocator := context.allocator) -> (n: int, err: os.Error) {
	data := os.read_entire_file(name, allocator) or_return
	defer delete(data) // want
	return len(data), nil
}

on_one_path :: proc(n: int, allocator := context.allocator) -> ([]byte, bool) {
	msg := make([]byte, n, allocator)
	if n > 4 {
		delete(msg) // want
		return nil, false
	}
	return msg, true
}

with_free :: proc(n: int, allocator := context.allocator) -> (pool: ^Pool, ok: bool) {
	pool = new(Pool, allocator)
	if n > 4 {
		free(pool) // want
		return nil, false
	}
	return pool, true
}

in_a_field :: proc(pool: ^Pool, n: int) {
	old := make([]byte, n, pool.allocator)
	copy(old, pool.block)
	free(raw_data(old), pool.allocator)
	scratch, _ := make([]byte, n, pool.allocator)
	delete(scratch) // want
}

the_other_way :: proc(text: string, allocator := context.allocator) -> int {
	low := strings.to_lower(text)
	defer delete(low, allocator) // want
	return len(low)
}

node_destroy :: proc(node: Node, allocator := context.allocator, loc := #caller_location) {
	for kid in node.kids {
		node_destroy(kid, loc = loc) // want
	}
	delete(node.kids, allocator, loc)
}

tree_destroy :: proc(tree: Tree, allocator := context.allocator) {
	switch t in tree {
	case string:
		delete(t) // want
	case []Tree:
		for part in t {
			tree_destroy(part, allocator)
		}
		delete(t, allocator)
	}
}

Parser :: struct {
	allocator: mem.Allocator,
	at:        int,
}

parse_node :: proc(p: ^Parser) -> (node: Node, ok: bool) {
	p.at += 1
	return Node{name = strings.clone("x", p.allocator)}, p.at < 10
}

parse_key :: proc(p: ^Parser) -> (key: string, ok: bool) {
	return strings.clone("k", p.allocator), p.at < 10
}

from_a_parser :: proc(p: ^Parser) -> (node: Node, ok: bool) {
	key := parse_key(p) or_return
	defer delete(key, p.allocator)
	found := parse_node(p) or_return
	if p.at > 5 {
		node_destroy(found) // want
		return
	}
	return found, true
}

elements_of_a_list :: proc(p: ^Parser) -> (nodes: [dynamic]Node, ok: bool) {
	nodes.allocator = p.allocator
	defer if !ok {
		for node in nodes {
			node_destroy(node) // want
		}
		delete(nodes)
		nodes = nil
	}
	append(&nodes, parse_node(p) or_return)
	return nodes, true
}

own_or_lent :: proc(into: []byte, n: int, allocator := context.allocator) -> []byte {
	msg: []byte
	own := false
	if n <= len(into) {
		msg = into[:n]
	} else {
		msg = make([]byte, n, allocator)
		own = true
	}
	if n > 4 && own {
		delete(msg) // want
		return nil
	}
	return msg
}

// --- right ---

from_elsewhere :: proc(p: ^Parser, allocator := context.allocator) -> bool {
	key := parse_key(p) or_return
	defer delete(key, p.allocator)
	low := strings.to_lower(key)
	defer delete(low)
	return low == key
}

both_named :: proc(tag: []byte, allocator := context.allocator) -> bool {
	derived := make([]byte, len(tag), allocator)
	defer delete(derived, allocator)
	copy(derived, tag)
	return slice.equal(derived, tag)
}

knows_its_own :: proc(n: int, allocator := context.allocator) -> int {
	list := make([dynamic]int, 0, n, allocator)
	defer delete(list)
	seen := make(map[int]bool, allocator)
	defer delete(seen)
	append(&list, n)
	seen[n] = true
	return len(list) + len(seen)
}

set_for_all :: proc(n: int, allocator := context.allocator) -> int {
	context.allocator = allocator
	list := make([]int, n, allocator)
	defer delete(list)
	return len(list)
}

made_either_way :: proc(text: string, own: bool, allocator := context.allocator) -> int {
	low := strings.to_lower(text, allocator)
	if own {
		delete(low, allocator)
		low = strings.to_upper(text)
	}
	defer if own {delete(low)}
	return len(low)
}

for_itself :: proc(text: string, allocator := context.allocator) -> string {
	parts := strings.split(text, ",")
	defer delete(parts)
	return strings.clone(parts[0], allocator)
}

handed_over :: proc(value: json.Value, text: string, allocator := context.allocator) -> string {
	defer json.destroy_value(value)
	low := strings.to_lower(text)
	defer delete(low)
	return strings.clone(low, allocator)
}

leaf_destroy :: proc(node: Node, allocator := context.allocator) {
	for kid in node.kids {
		leaf_destroy(kid, allocator)
	}
	delete(node.kids, allocator)
}
