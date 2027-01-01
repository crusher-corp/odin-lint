// A label on a switch, and what comes after it in the loop around it.
package bugs

freed_before_break :: proc(n: int) -> int {
	p := new(Item)
	for i in 0 ..< n {
		pick: switch i {
		case 0:
			break pick
		}
		if i == 2 {
			free(p)
			break
		}
	}
	return p.id // want
}
