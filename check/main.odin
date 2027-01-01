/*
odin-lint: checks for bugs the Odin compiler accepts.

	odin-lint SEMANTICS_FILE [-json] [-rules:a,b]
	odin-lint SEMANTICS_FILE -strict [-json]                          (see strict.odin)
	odin-lint SEMANTICS_FILE -prove [-json]                           (see prove.odin, needs z3)
	odin-lint SEMANTICS_FILE -checked:OUT [-collection:NAME=DIR ...]   (see checked.odin)
	odin-lint SEMANTICS_FILE -checked:OUT -fuzz[:NEED,...]             (see checked_offers.odin)
	odin-lint -explain [FILE] [-collection:NAME=DIR ...]              (see explain.odin)

SEMANTICS_FILE is what `odin check -export-semantics:json -export-semantics-file:F` wrote. It says which
declaration each name refers to, so no rule here has to guess. `lint.sh` runs both steps.

`-json` prints findings in the shape of the compiler's own `-json-errors`.
Exit status: 0 nothing found, 1 findings, 2 could not run.

A finding is silenced by `// lint:ignore RULE: reason` on its line or the line above. The reason is required.
*/
package odin_lint

import "core:encoding/json"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strings"
import tf "core:odin/tool-format"

EXIT_FOUND :: 1
EXIT_BROKEN :: 2

main :: proc() {
	if virtual.arena_init_growing(&the_program) != nil {
		fail("out of memory")
	}
	context.allocator = limited(&the_program)

	path: string
	as_json: bool
	only: []string
	edited: string
	strict: bool
	prove, prove_everything: bool
	checked_out, uncheck_out: string
	fuzz: Maybe([]string) // what the procedures that it calls may need
	explaining: bool
	collections: map[string]string
	for arg in os.args[1:] {
		switch {
		case arg == "-json":
			as_json = true
		case arg == "-explain":
			explaining = true
		case arg == "-strict":
			strict = true
		case arg == "-prove":
			prove = true
		case arg == "-prove:all":
			prove, prove_everything = true, true
		case strings.has_prefix(arg, "-rules:"):
			only = strings.split(arg[len("-rules:"):], ",")
			for name in only {
				if !rule_exists(name) {
					fail("no such rule:", name)
				}
			}
		case strings.has_prefix(arg, "-edited:"):
			edited = arg[len("-edited:"):]
		case strings.has_prefix(arg, "-checked:"):
			checked_out = arg[len("-checked:"):]
		case arg == "-fuzz" || arg == "-fuzz:":
			fuzz = []string{}
		case strings.has_prefix(arg, "-fuzz:"):
			fuzz = strings.split(arg[len("-fuzz:"):], ",")
		case strings.has_prefix(arg, "-uncheck:"):
			uncheck_out = arg[len("-uncheck:"):]
		case strings.has_prefix(arg, "-collection:"):
			name, _, dir := strings.partition(arg[len("-collection:"):], "=")
			collections[name] = dir
		case strings.has_prefix(arg, "-") || path != "":
			fail("unexpected argument:", arg)
		case:
			path = arg
		}
	}
	if explaining || uncheck_out != "" {
		output: []u8
		err: os.Error
		if path == "" {
			output, err = os.read_entire_file(os.stdin, context.allocator)
		} else {
			output, err = os.read_entire_file(path, context.allocator)
		}
		if err != nil {
			fail("cannot read the compiler's output", err)
		}
		if uncheck_out != "" {
			run_uncheck(string(output), uncheck_out)
			return
		}
		x := explain(string(output), collections)
		print_helps(&x)
		return
	}
	if path == "" {
		fail("usage: odin-lint SEMANTICS_FILE [-json] [-rules:a,b]")
	}

	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		fail("cannot read", path, read_err)
	}
	sem: tf.Semantics
	if err := tf.unmarshal_semantics(data, &sem, context.allocator); err != nil {
		fail("cannot decode", path, err)
	}

	if checked_out != "" {
		packages: map[string]bool
		done, unknown, contracts: int
		all: Prove
		load_prove(&all, &sem)
		for &exported in sem.exported {
			loaded: Check
			c := check_of(&all, &exported)
			if c == nil { // tests have no contracts
				ok: bool
				if loaded, ok = load_file(&sem, &exported); !ok {
					fail("cannot parse", sem.files[exported.file])
				}
				c = &loaded
			}
			more_done, more_unknown, more_contracts := write_checked(c, checked_out, collections, &packages, &all, fuzz)
			done += more_done
			unknown += more_unknown
			contracts += more_contracts
		}
		for dir in packages {
			fmt.println(dir)
		}
		fmt.eprintf("checked: %d operations, %d left alone as their type is not known", done, unknown)
		fmt.eprintln(contracts > 0 ? fmt.tprintf("; %d contracts", contracts) : "")
		return
	}

	findings: [dynamic]Finding
	shown := 0
	if strict {
		append(&findings, ..run_strict(&sem, collections))
	}
	if prove {
		all, broken := run_prove(&sem, fmt.aprintf("%s.prove", strings.trim_suffix(path, ".json")), prove_everything)
		append(&findings, ..broken)
		if !as_json { // whoever stops the run from here on has these
			print_findings(findings[:])
			shown = len(findings)
		}
		append(&findings, ..prove_calls(all, prove_everything))
	}
	if !strict && !prove {
		run_rules(&sem, only, edited, &findings)
	}

	if as_json {
		sort_findings(findings[:])
		print_json(findings[:])
	} else {
		print_findings(findings[shown:])
	}
	if len(findings) > 0 {
		os.exit(EXIT_FOUND)
	}
}

sort_findings :: proc(findings: []Finding) {
	slice.sort_by(findings, proc(a, b: Finding) -> bool {
		if a.file != b.file {
			return a.file < b.file
		}
		return a.offset < b.offset
	})
}

print_findings :: proc(findings: []Finding) {
	sort_findings(findings)
	for f in findings {
		fmt.printfln("%s:%d:%d: [%s] %s", f.file, f.line, f.column, f.rule, f.message)
	}
}

// Runs the rules named in `only`, or all when it is empty. With `edited`, the rules that look at one file at a
// time look at that one only. In a big package that saves most of the time.
run_rules :: proc(sem: ^tf.Semantics, only: []string, edited: string, findings: ^[dynamic]Finding) {
	files: [dynamic]^Check
	folders: map[string][dynamic]^Check
	for &exported in sem.exported {
		c, ok := load_file(sem, &exported)
		if !ok {
			fail("cannot parse", sem.files[exported.file])
		}
		kept := new_clone(c)
		append(&files, kept)
		folder := os.dir(kept.file.fullpath)
		if folder not_in folders {
			folders[folder] = {}
		}
		append(&folders[folder], kept)
		if edited == "" || edited == kept.file.fullpath {
			run_rules_on(kept, only, .On_File)
		}
		run_rules_on(kept, only, .On_All)
	}
	wanted := false
	for rule in RULES {
		wanted ||= rule.runs == .Joined && (len(only) == 0 || slice.contains(only, rule.name))
	}
	for _, own in folders {
		if !wanted {
			break
		}
		run_rules_on(join_files(own[:]), only, .Joined)
	}
	for c in files {
		append(findings, ..c.findings[:])
	}
}

run_rules_on :: proc(c: ^Check, only: []string, runs: Runs) {
	for rule in RULES {
		if rule.runs == runs && (len(only) == 0 || slice.contains(only, rule.name)) {
			c.rule = rule.name
			rule.run(c)
		}
	}
}

rule_exists :: proc(name: string) -> bool {
	for rule in RULES {
		if rule.name == name {
			return true
		}
	}
	return false
}

fail :: proc(args: ..any) -> ! {
	fmt.eprint("odin-lint: ")
	fmt.eprintln(..args)
	os.exit(EXIT_BROKEN)
}

print_json :: proc(findings: []Finding) {
	Pos :: struct {
		file:   string,
		offset: int,
		line:   int,
		column: int,
	}
	Error :: struct {
		type: string,
		pos:  Pos,
		msgs: []string,
	}
	Report :: struct {
		error_count: int,
		errors:      []Error,
	}
	errors := make([]Error, len(findings))
	for f, i in findings {
		msgs := make([]string, 1)
		msgs[0] = fmt.aprintf("[%s] %s", f.rule, f.message)
		errors[i] = {"error", {f.file, f.offset, f.line, f.column}, msgs}
	}
	out, err := json.marshal(Report{len(findings), errors})
	if err != nil {
		fail("cannot write JSON", err)
	}
	fmt.println(string(out))
}
