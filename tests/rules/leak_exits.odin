package leak_exits

import "core:fmt"
import "core:os"
import "core:strings"

// The program ends at once: nothing to free.
fail :: proc(section: string) {
	fmt.eprintln(strings.to_upper(section))
	fmt.eprintln("stopped")
	os.exit(1)
}

fail_if :: proc(section: string, bad: bool) {
	if bad {
		fmt.eprintln(strings.to_upper(section))
		os.exit(1)
	}
	fmt.println(strings.to_lower(section)) // want
}

// It may come back before the end.
maybe :: proc(section: string, bad: bool) {
	fmt.eprintln(strings.to_upper(section)) // want
	if !bad {
		return
	}
	os.exit(1)
}

// Only a later branch ends the program.
branch :: proc(section: string, bad: bool) -> int {
	count := strings.count(strings.to_upper(section), "A") // want
	if bad {
		os.exit(1)
	}
	return count
}

// Lost again on every turn.
many :: proc(sections: []string) {
	for section in sections {
		fmt.eprintln(strings.to_upper(section)) // want
	}
	os.exit(1)
}

main :: proc() {
	fail_if("a", len(os.args) > 9)
	maybe("b", len(os.args) > 8)
	if len(os.args) > 7 {
		many(os.args)
	}
	fmt.println(branch("d", len(os.args) > 6))
	fail("c")
}
