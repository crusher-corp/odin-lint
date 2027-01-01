package odin_lint

Rule :: struct {
	name: string,
	run:  proc(c: ^Check),
	runs: Runs,
}

Runs :: enum {
	On_File, // once for each file, and what it reports there depends on a change in that file
	On_All, // once for each file, and a change in another file can make it report
	Joined, // once for each package, after the other rules, with its files joined
}

// One rule, one file: rule_NAME.odin, with its cases in tests/rules/NAME.odin.
RULES := [?]Rule {
	{"freed", rule_freed, .On_File},
	{"stale", rule_stale, .On_File},
	{"shared", lock_twice, .On_File},
	{"shared", rule_shared, .Joined},
	{"leak", rule_leak, .On_File},
	{"ignored", rule_ignored, .On_File},
	{"nil", rule_nil, .On_File},
	{"values", rule_values, .On_File},
	{"needs", rule_needs, .On_All},
	{"must", rule_must, .On_File},
	{"logic", rule_logic, .On_File},
}
