// Imported through a symbolic link, from where `../scale` is another package.
package near

import "../scale"

four_times :: proc(v: u8) -> u8 {
	return scale.twice(scale.twice(v))
}
