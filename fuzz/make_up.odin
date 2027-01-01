package odin_lint_fuzz

import "base:runtime"
@(require) import "base:sanitizer" // only used with -sanitize:address
import "core:fmt"
import "core:mem"
import "core:os"
import "core:reflect"
import "core:slice"
import "core:strings"

// Where made-up values come from.
Source :: struct {
	random:    u64,
	size:      int, // number of the call. The first ones get small values
	small:     bool, // no large numbers
	made:      [dynamic]u64, // the choices so far
	replaying: bool,
	given:     []u64, // the choices to make again, and 0 after them
	hints:     []int,
	large:     bool, // a large number was made
	arguments: strings.Builder,
	earlier:   [dynamic]Lent, // pointers and slices among the arguments
	problem:   string,
	files:     string, // where to write choices and arguments, or ""
}

@(private = "file")
Lent :: struct {
	value: any,
	name:  string,
}

@(private)
default_context :: proc "contextless" () -> runtime.Context {
	return runtime.default_context()
}

// A number below `n`.
@(private = "file")
choose :: proc(s: ^Source, n: u64) -> (v: u64) {
	if s.replaying {
		v = len(s.made) < len(s.given) ? s.given[len(s.made)] : 0
	} else { // splitmix64
		s.random += 0x9E37_79B9_7F4A_7C15
		v = s.random
		v = (v ~ (v >> 30)) * 0xBF58_476D_1CE4_E5B9
		v = (v ~ (v >> 27)) * 0x94D0_49BB_1331_11EB
		v ~= v >> 31
	}
	if n > 0 {
		v %= n
	}
	append(&s.made, v)
	return
}

// Fills an argument. `may_be_nil` is for a pointer.
make_up :: proc(s: ^Source, p: ^$T, name: string, may_be_nil := false) {
	info := reflect.type_info_base(type_info_of(T))
	pointer, is_pointer := info.variant.(^runtime.Type_Info_Pointer)
	same_as := ""
	_, is_slice := info.variant.(^runtime.Type_Info_Slice)
	if is_pointer || is_slice {
		same_as = lend_again(s, p, T)
	}
	switch {
	case same_as != "": // done
	case is_pointer && !may_be_nil:
		if pointer.elem == nil {
			s.problem = "a rawptr"
			return
		}
		to := new_value(pointer.elem)
		fill(s, to, pointer.elem, 0)
		(^rawptr)(p)^ = to
	case:
		fill(s, p, type_info_of(T), 0)
	}
	if same_as == "" && (is_pointer || is_slice) {
		append(&s.earlier, Lent{any{rawptr(p), typeid_of(T)}, name})
	}
	if s.files == "" {
		return
	}
	if len(s.arguments.buf) > 0 {
		strings.write_string(&s.arguments, ", ")
	}
	fmt.sbprintf(&s.arguments, "%s = ", name)
	if same_as != "" {
		strings.write_string(&s.arguments, same_as)
	} else if is_pointer && (^rawptr)(p)^ != nil {
		fmt.sbprintf(&s.arguments, "&%v", any{(^rawptr)(p)^, pointer.elem.id})
	} else {
		fmt.sbprintf(&s.arguments, type_info_is_text(info) ? "%q" : "%v", p^)
	}
}

// Two arguments may be the same pointer or slice. Gives the name of the other one, or "".
@(private = "file")
lend_again :: proc(s: ^Source, p: rawptr, type: typeid) -> string {
	for lent in s.earlier {
		if lent.value.id == type && choose(s, 8) == 7 {
			mem.copy(p, lent.value.data, type_info_of(type).size)
			return lent.name
		}
	}
	return ""
}

// All arguments are there. False if one could not be made.
made :: proc(s: ^Source) -> bool {
	if s.problem != "" {
		fmt.eprintfln("cannot make up %s", s.problem)
		os.exit(IMPOSSIBLE)
	}
	if s.files != "" {
		choices_err := os.write_entire_file(fmt.tprintf("%s.choices", s.files), slice.to_bytes(s.made[:]))
		arguments_err := os.write_entire_file(fmt.tprintf("%s.arguments", s.files), s.arguments.buf[:])
		if choices_err != nil || arguments_err != nil {
			fmt.eprintln("cannot write in", s.files)
			os.exit(1)
		}
	}
	begin_call(s.large)
	delete(s.earlier)
	s.earlier = nil
	delete(s.made)
	s.made = nil
	return true
}

@(private = "file")
type_info_is_text :: proc(info: ^runtime.Type_Info) -> bool {
	_, is_text := info.variant.(^runtime.Type_Info_String)
	return is_text
}

@(private = "file")
new_value :: proc(info: ^runtime.Type_Info, count := 1) -> rawptr {
	size, align := info.size * count, max(info.align, 1)
	data, _ := mem.alloc(max(size, 1), align) // nil is found when it is used
	forbid_rest(data, size, align)
	return data
}

// The allocator takes a little more than it was asked for. AddressSanitizer must report that too.
@(private = "file")
forbid_rest :: proc(data: rawptr, size, align: int) {
	when .Address in ODIN_SANITIZER_FLAGS {
		if data == nil {
			return
		}
		rest := 0
		for rest <= max(align, align_of(rawptr)) && !sanitizer.address_is_poisoned(rawptr(uintptr(data) + uintptr(size + rest))) {
			rest += 1
		}
		sanitizer.address_poison(rawptr(uintptr(data) + uintptr(size)), rest) // all at once: parts of 8 bytes are not kept
	}
}

@(private = "file")
DEEPEST :: 3 // pointers to pointers

// Types that hold procedures, and what stands for them.
@(private = "file")
fill_known :: proc(p: rawptr, id: typeid) -> bool {
	switch id {
	case runtime.Allocator:
		(^runtime.Allocator)(p)^ = context.allocator
	case:
		return false
	}
	return true
}

@(private = "file")
fill :: proc(s: ^Source, p: rawptr, info: ^runtime.Type_Info, deep: int) {
	if fill_known(p, info.id) {
		return
	}
	switch t in info.variant {
	case ^runtime.Type_Info_Named:
		fill(s, p, t.base, deep)
	case ^runtime.Type_Info_Integer:
		fill_integer(s, p, info.size, t.signed, t.endianness)
	case ^runtime.Type_Info_Rune:
		(^rune)(p)^ = letter(s)
	case ^runtime.Type_Info_Boolean:
		mem.set(p, u8(choose(s, 2)), 1)
	case ^runtime.Type_Info_Float:
		fill_float(s, p, info.size, t.endianness)
	case ^runtime.Type_Info_Complex:
		fill_floats(s, p, info.size / 2, 2)
	case ^runtime.Type_Info_Quaternion:
		fill_floats(s, p, info.size / 4, 4)
	case ^runtime.Type_Info_String:
		n := count(s)
		if t.is_cstring || t.encoding != .UTF_8 {
			s.problem = "a cstring or UTF-16"
			return
		}
		b := strings.builder_make()
		for _ in 0 ..< n {
			strings.write_rune(&b, letter(s))
		}
		text := strings.to_string(b)
		raw := (^runtime.Raw_String)(p)
		raw^ = {cast([^]u8)new_value(type_info_of(u8), len(text)), len(text)}
		mem.copy(raw.data, raw_data(text), len(text))
		strings.builder_destroy(&b)
	case ^runtime.Type_Info_Enum:
		if len(t.values) > 0 {
			v := t.values[choose(s, u64(len(t.values)))]
			mem.copy(p, &v, info.size)
		}
	case ^runtime.Type_Info_Bit_Set:
		bits := choose(s, 0)
		if width := uint(t.upper - t.lower + 1); width < 64 {
			bits &= 1 << width - 1
		}
		if t.elem != nil { // only values that the enum has
			if e, is_enum := reflect.type_info_base(t.elem).variant.(^runtime.Type_Info_Enum); is_enum {
				known: u64
				for v in e.values {
					known |= 1 << uint(i64(v) - t.lower)
				}
				bits &= known
			}
		}
		mem.copy(p, &bits, min(info.size, 8))
	case ^runtime.Type_Info_Array:
		fill_many(s, p, t.elem, t.count, t.elem_size, deep)
	case ^runtime.Type_Info_Enumerated_Array:
		fill_many(s, p, t.elem, t.count, t.elem_size, deep)
	case ^runtime.Type_Info_Matrix:
		fill_many(s, p, t.elem, t.elem_stride * t.column_count, t.elem_size, deep)
	case ^runtime.Type_Info_Simd_Vector:
		fill_many(s, p, t.elem, t.count, t.elem_size, deep)
	case ^runtime.Type_Info_Slice:
		n := count(s)
		raw := (^runtime.Raw_Slice)(p)
		raw^ = {new_value(t.elem, n), n}
		fill_many(s, raw.data, t.elem, n, t.elem_size, deep)
	case ^runtime.Type_Info_Dynamic_Array:
		n := count(s)
		raw := (^runtime.Raw_Dynamic_Array)(p)
		raw^ = {n == 0 ? nil : new_value(t.elem, n), n, n, context.allocator}
		fill_many(s, raw.data, t.elem, n, t.elem_size, deep)
	case ^runtime.Type_Info_Fixed_Capacity_Dynamic_Array:
		n := min(count(s), t.capacity)
		fill_many(s, p, t.elem, n, t.elem_size, deep)
		(^int)(uintptr(p) + t.len_offset)^ = n
	case ^runtime.Type_Info_Struct:
		if .raw_union in t.flags || t.soa_kind != .None {
			s.problem = "a raw union or #soa"
			return
		}
		for field, i in t.types[:t.field_count] {
			fill(s, rawptr(uintptr(p) + t.offsets[i]), field, deep)
		}
	case ^runtime.Type_Info_Union:
		kinds := u64(len(t.variants))
		which := choose(s, t.no_nil ? kinds : kinds + 1)
		if !t.no_nil && which == 0 {
			return
		}
		at := t.no_nil ? which : which - 1
		fill(s, p, t.variants[at], deep)
		if t.tag_type != nil { // one pointer is its own tag
			mem.copy(rawptr(uintptr(p) + t.tag_offset), &which, t.tag_type.size)
		}
	case ^runtime.Type_Info_Pointer:
		if t.elem == nil {
			return // nil
		}
		if deep < DEEPEST && choose(s, 4) > 0 {
			to := new_value(t.elem)
			fill(s, to, t.elem, deep + 1)
			(^rawptr)(p)^ = to
		}
	case ^runtime.Type_Info_Bit_Field:
		bits := choose(s, 0)
		mem.copy(p, &bits, min(info.size, 8))
	case ^runtime.Type_Info_Map: // empty
	case ^runtime.Type_Info_Procedure:
		s.problem = "a procedure"
	case ^runtime.Type_Info_Multi_Pointer, ^runtime.Type_Info_Soa_Pointer:
		s.problem = "a pointer of which the length is not known"
	case ^runtime.Type_Info_Any, ^runtime.Type_Info_Type_Id, ^runtime.Type_Info_Parameters:
		s.problem = "a value of any type"
	}
}

@(private = "file")
fill_many :: proc(s: ^Source, p: rawptr, elem: ^runtime.Type_Info, n, stride, deep: int) {
	for i in 0 ..< n {
		fill(s, rawptr(uintptr(p) + uintptr(i * stride)), elem, deep)
	}
}

// How long something is: mostly short, as a fault in a long one is nearly always there in a short one.
@(private = "file")
count :: proc(s: ^Source) -> int {
	switch choose(s, 32) {
	case 0 ..= 27:
		return int(choose(s, s.replaying ? 9 : u64(clamp(s.size / 8 + 2, 2, 9))))
	case 28 ..= 30:
		if n := hint(s); n >= 0 && n <= 4096 {
			return int(n)
		}
	}
	return int(choose(s, 65))
}

@(private = "file")
LARGE :: 100_000 // for a loop that runs as often

// One of the numbers in the procedure, or next to it.
@(private = "file")
hint :: proc(s: ^Source) -> i128 {
	n := i128(len(s.hints) > 0 ? s.hints[choose(s, u64(len(s.hints)))] : 0)
	switch choose(s, 4) {
	case 2:
		n += 1
	case 3:
		n -= 1
	}
	return s.small ? clamp(n, -LARGE, LARGE) : n
}

@(private = "file")
letter :: proc(s: ^Source) -> rune {
	switch choose(s, 8) {
	case 0 ..= 3:
		return 'a' + rune(choose(s, 4))
	case 4:
		return '0' + rune(choose(s, 10))
	case 5, 6:
		return ' ' + rune(choose(s, 95))
	}
	odd := [?]rune{0, '\n', '\t', 'é', '€', '😀', 0x7F, 0x10FFFF}
	return odd[choose(s, len(odd))]
}

@(private = "file")
fill_integer :: proc(s: ^Source, p: rawptr, size: int, signed: bool, endian: runtime.Platform_Endianness) {
	bits := uint(size * 8)
	v: u128
	which := choose(s, 16)
	if s.small && size > 2 && which > 12 {
		which = 0
	}
	switch which {
	case 0 ..= 8:
		v = near_zero(s, 12, signed)
	case 9, 10:
		v = near_zero(s, 300, signed)
	case 11, 12:
		h := hint(s)
		s.large ||= abs(h) > LARGE
		v = u128(h)
	case 13, 14: // near the ends of the type, or of half of its bits
		ends := [?]u128{1 << (bits - 1) - 1, 1 << (bits - 1), max(u128), 1 << (bits / 2), 1 << (bits / 2 - 1)}
		s.large ||= size > 2
		v = ends[choose(s, len(ends))] + near_zero(s, 3, true) // wraps
	case:
		s.large ||= size > 2
		v = u128(choose(s, 0)) | u128(size > 8 ? choose(s, 0) : 0) << 64
	}
	big := endian == .Big
	for i in 0 ..< size {
		([^]u8)(p)[big ? size - 1 - i : i] = u8(v >> uint(i * 8))
	}
}

// 0, 1, 2 and so on up to `n`, or as often below 0.
@(private = "file")
near_zero :: proc(s: ^Source, n: u64, signed: bool) -> u128 {
	v := u128(choose(s, n))
	if signed && choose(s, 4) == 3 {
		v = -v // wraps
	}
	return v
}

@(private = "file")
fill_float :: proc(s: ^Source, p: rawptr, size: int, endian: runtime.Platform_Endianness) {
	v: f64
	switch choose(s, 8) {
	case 0 ..= 3:
		v = f64(choose(s, 10))
	case 4, 5:
		v = f64(choose(s, 1001)) / 1000
	case 6:
		v = f64(choose(s, 1_000_001)) / 100
	case:
		v = f64(choose(s, 1_000_001))
	}
	if choose(s, 4) == 3 {
		v = -v
	}
	switch size {
	case 2:
		x := f16(v)
		mem.copy(p, &x, 2)
	case 4:
		x := f32(v)
		mem.copy(p, &x, 4)
	case 8:
		mem.copy(p, &v, 8)
	}
	if endian == .Big {
		slice.reverse(([^]u8)(p)[:size])
	}
}

@(private = "file")
fill_floats :: proc(s: ^Source, p: rawptr, size, n: int) {
	for i in 0 ..< n {
		fill_float(s, rawptr(uintptr(p) + uintptr(i * size)), size, .Platform)
	}
}
