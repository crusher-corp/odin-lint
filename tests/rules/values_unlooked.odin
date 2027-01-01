package values_unlooked

import "core:encoding/endian"
import "core:strconv"

Kind :: enum u8 {
	Grass,
	Water,
	Rock,
}

Size :: struct {
	w, h: u16,
}

Tile :: struct {
	kind: u8,
}

costs := [Kind]int {
	.Grass = 1,
	.Water = 5,
	.Rock  = 9,
}

// --- a number from outside ---

packet_body :: proc(packet: []u8) -> []u8 {
	n, _ := endian.get_u32(packet, .Little)
	return packet[4:4 + int(n)] // want
}

named_by_text :: proc(names: []string, text: string) -> string {
	at, ok := strconv.parse_int(text)
	if !ok {return ""}
	return names[at] // want
}

packet_body_checked :: proc(packet: []u8) -> []u8 {
	n, _ := endian.get_u32(packet, .Little)
	if int(n) > len(packet) - 4 {return nil}
	return packet[4:4 + int(n)]
}

packet_body_cut :: proc(packet: []u8) -> []u8 {
	n, _ := endian.get_u32(packet, .Little)
	return packet[4:min(4 + int(n), len(packet))]
}

key_from_outside :: proc(names: map[u32]string, packet: []u8) -> string {
	id, _ := endian.get_u32(packet, .Little)
	return names[id]
}

// --- an enum from a number ---

cost_of_number :: proc(raw: u8) -> int {
	return costs[Kind(raw)] // want
}

cost_of_tile :: proc(tile: Tile) -> int {
	kind := Kind(tile.kind)
	return costs[kind] // want
}

cost_checked :: proc(raw: u8) -> int {
	if raw > u8(max(Kind)) {return 0}
	return costs[Kind(raw)]
}

cost_of_all :: proc() -> (sum: int) {
	for i in 0 ..< len(Kind) {
		sum += costs[Kind(i)]
	}
	return
}

cost_of_kind :: proc(kind: Kind) -> int {
	return costs[kind]
}

// --- a counter that may be 0 ---

average_alive :: proc(hps: []int) -> int {
	sum, n := 0, 0
	for hp in hps {
		if hp > 0 {
			sum += hp
			n += 1
		}
	}
	return sum / n // want
}

average_alive_or_0 :: proc(hps: []int) -> int {
	sum, n := 0, 0
	for hp in hps {
		if hp > 0 {
			sum += hp
			n += 1
		}
	}
	return n == 0 ? 0 : sum / n
}

average_of_four :: proc(hps: [4]int) -> int {
	sum, n := 0, 0
	for i in 0 ..< 4 {
		sum += hps[i]
		n += 1
	}
	return sum / n
}

average_as_float :: proc(hps: []int) -> f64 {
	sum, n := 0, 0
	for hp in hps {
		sum += hp
		n += 1
	}
	return f64(sum) / f64(n)
}

// --- a procedure out of a map ---

handle :: proc(handlers: map[string]proc(n: int), name: string) {
	handlers[name](1) // want
}

handle_missing :: proc() {
	handlers: map[string]proc(n: int)
	defer delete(handlers)
	handlers["jump"] = proc(n: int) {}
	handlers["jump"](1)
	handlers["duck"](2) // want
}

handle_known :: proc(handlers: map[string]proc(n: int), name: string) {
	if name in handlers {
		handlers[name](1)
	}
}

// --- a product in a small type ---

pixels :: proc(s: Size) -> int {
	return int(s.w * s.h) // want
}

pixels_by_cast :: proc(s: Size) -> int {
	return cast(int)(s.w * s.h) // want
}

pixels_converted :: proc(s: Size) -> int {
	return int(s.w) * int(s.h)
}

stays_small :: proc(s: Size) -> u16 {
	return u16(s.w * s.h)
}
