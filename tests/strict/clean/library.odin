package clean

import "core:fmt"
import "core:os" // trusted: only borrows, apart from the files
import "core:path/filepath" // trusted: only borrows
import "core:slice"
import "core:strings"

count_lines :: proc(path: string) -> int {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		return -1
	}
	defer delete(data)
	text := string(data)
	n := 0
	for line in strings.split_lines_iterator(&text) {
		n += len(strings.trim_space(line))
	}
	return n
}

write_note :: proc(folder, name: string) -> bool {
	path, err := filepath.join({folder, name}, context.allocator)
	if err != nil {
		return false
	}
	defer delete(path)
	f, failed := os.open(path, {.Write, .Create})
	if failed != nil {
		return false
	}
	defer os.close(f)
	n, wrong := os.write_string(f, filepath.base(path))
	return wrong == nil && n > 0 && slice.contains([]string{"a", "b"}, name)
}

first_name :: proc(names: []string) -> string {
	return names[0]
}

show_names :: proc(name: string, lists: ..[]string) {
	fmt.println(name, lists)
}

use_list :: proc() {
	a := strings.clone("home")
	y := [1]string{a}
	v := first_name(y[:])
	show_names(v, y[:], []string{a, "b"})
	delete(a)
	y[0] = "x"
}
