package leak_next_turn

import "core:fmt"
import "core:strings"

longest :: proc(words: []string) -> string {
	best := strings.clone("")
	for w in words {
		if len(w) > len(best) {best = strings.to_upper(w)} // want
	}
	return best
}

joined :: proc(words: []string) -> string {
	all: string
	for w in words {
		all = strings.concatenate({all, w}) // want
	}
	return all
}

last_even :: proc(numbers: []int) -> (text: string) {
	for n in numbers {
		if n % 2 == 0 {text = fmt.aprint(n)} // want
	}
	return
}

// The rest lose nothing.

freed_first :: proc(words: []string) -> string {
	best := strings.clone("")
	for w in words {
		if len(w) > len(best) {
			delete(best)
			best = strings.to_upper(w)
		}
	}
	return best
}

first_only :: proc(words: []string) -> string {
	first: string
	for w in words {
		if first == "" {first = strings.clone(w)}
	}
	return first
}

by_flag :: proc(words: []string) -> string {
	first: string
	found := false
	for w in words {
		if !found {
			first = strings.clone(w)
			found = true
		}
	}
	return first
}

leaves :: proc(words: []string, n: int) -> string {
	out: string
	for w in words {
		if len(w) == n {
			out = strings.clone(w)
			break
		}
	}
	return out
}

handed_on :: proc(words: []string, out: ^[dynamic]string) {
	up: string
	for w in words {
		up = strings.to_upper(w)
		append(out, up)
	}
}

new_each_turn :: proc(words: []string) {
	for w in words {
		up: string
		up = strings.to_upper(w)
		fmt.println(up)
		delete(up)
	}
}

by_name :: proc(lines: []string) -> string {
	title: string
	for line in lines {
		if strings.has_prefix(line, "title=") {title = strings.clone(line[6:])}
	}
	return title
}

temp_text :: proc(words: []string) {
	all := ""
	for w in words {
		all = strings.concatenate({all, w}, context.temp_allocator)
	}
	fmt.println(all)
}
