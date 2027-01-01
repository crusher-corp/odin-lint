package odin_lint_fuzz

import "core:sys/linux"

// Most children end in a crash. Without this each one is handed to the system's crash reporter, which takes far longer
// than the call and fills its log; a limit of 0 on core files does not stop that.
@(private)
leave_no_core_dump :: proc() {
	PR_SET_DUMPABLE :: 4
	_ = linux.prctl(PR_SET_DUMPABLE, 0, 0, 0, 0) // without it things are only slower
}
