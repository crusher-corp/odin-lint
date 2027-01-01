// Not the `scale` that the cases use. `../near` finds this one only when the link to it is resolved, which the compiler
// does not do.
package scale

twice :: proc(v: u8) -> u8 {
	return v
}
