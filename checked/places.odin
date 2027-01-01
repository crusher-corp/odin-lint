package odin_lint_checked

import "base:intrinsics"
import "base:runtime"

// Off, a check that fails stops the program. On, each place that fails is reported once, and the program goes on with
// what it would have had without the check. `checked.sh` sets it from $CHECKED_GO_ON.
GO_ON :: #config(CHECKED_GO_ON, false)

PLACES :: 1 << 12

@(private)
places: [PLACES]u64 // the keys of those reported, each at the first free slot after its hash

@(private)
full: bool

// Whether to report a check that failed: always when that stops the program, otherwise once for each place. `text` tells
// apart two contracts on one line.
@(private, cold)
reports :: proc "contextless" (loc: runtime.Source_Code_Location, text := "") -> bool {
	when GO_ON {
		if intrinsics.atomic_load(&full) {
			return false
		}
		key := mixed(mixed(mixed(u64(uintptr(raw_data(loc.file_path)))) ~ u64(loc.line) << 32 ~ u64(loc.column)) ~ u64(uintptr(raw_data(text)))) | 1
		for i in 0 ..< u64(PLACES) {
			held, free := intrinsics.atomic_compare_exchange_strong(&places[(key >> 32 + i) % PLACES], 0, key)
			if free || held == key {
				return free
			}
		}
		if !intrinsics.atomic_exchange(&full, true) {
			runtime.stderr_write(transmute([]byte)string("checked.sh: more places fail than there is room for, the others are not reported\n"))
		}
		return false
	} else {
		return true
	}
}

// The end of MurmurHash3.
@(private)
mixed :: proc "contextless" (x: u64) -> u64 {
	x := x
	x = (x ~ x >> 33) * 0xff51_afd7_ed55_8ccd
	x = (x ~ x >> 33) * 0xc4ce_b9fe_1a85_ec53
	return x ~ x >> 33
}

@(private)
halt :: proc "contextless" () {
	when !GO_ON {
		runtime.trap()
	}
}
