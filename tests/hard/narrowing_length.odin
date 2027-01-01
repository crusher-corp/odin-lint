// caught: checked
// Writes a length into a byte of a packet.
package bug

import "core:fmt"

write_name :: proc(out: []u8, name: string) {
	out[0] = u8(len(name))
	copy(out[1:], name)
}

main :: proc() {
	name: [300]u8
	out: [400]u8
	write_name(out[:], string(name[:]))
	fmt.println(out[0])
}
