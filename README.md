# odin-lint

odin-lint helps AI coding tools write correct [Odin](https://odin-lang.org).

The Odin compiler accepts some serious mistakes, such as using memory after it was freed. AI models make those
mistakes, and they also guess at library names that do not exist. odin-lint checks the code right after each edit and
tells the model what is wrong, so it can fix it straight away.

It can also go further and prove that a procedure is right, for every input. You write what the procedure promises in a
comment; odin-lint shows that the code keeps the promise, or gives an input that breaks it.

It plugs into [Claude Code](https://claude.com/claude-code). You can also run every part by hand, with no AI involved.

## An example: finding a bug

This compiles without a warning:

```odin
package main

main :: proc() {
	items: [dynamic]int
	defer delete(items)
	append(&items, 1)
	first := &items[0]
	for i in 0 ..< 1000 do append(&items, i)
	first^ = 2 // the array has moved, so this writes to freed memory
}
```

odin-lint says:

```
main.odin:9:2: [stale] `first` points into `items`, which `append(&items, i)` on line 8 may have changed: take it again after that line
```

## An example: proving code

The comments above a procedure say what it needs (`requires`) and what it promises (`ensures`):

```odin
// ensures: lo <= result && result <= hi
middle :: proc(lo, hi: int) -> int {
	return (lo + hi) / 2
}
```

This looks fine and passes most tests. Added below the first example, it gets two reports, each with an input that breaks it:

```
main.odin:14:2: [prove] `ensures: lo <= result && result <= hi` may not hold here, for example with hi = 1, lo = 9223372036854775806
main.odin:14:10: [prove] `lo + hi` may not fit in int, for example with hi = 1, lo = 9223372036854775807
```

The first is a hole in the contract: nobody said that `lo` must not be larger than `hi`. The second is an overflow. This
version is proved:

```odin
// requires: lo <= hi && lo >= 0
// ensures: lo <= result && result <= hi
middle :: proc(lo, hi: int) -> int {
	return lo + (hi - lo) / 2
}
```

A proved procedure also never reads past the end of an array, follows a nil pointer, overflows, divides by zero or fails
an `assert`, for any input that meets its `requires`. That holds for your code, not inside the library procedures it calls:
`slice.last` of an empty slice still stops the program. [docs/details.md](docs/details.md#proofs) explains loops, structs
and what else a proof does not cover.

## What you get

**After every edit, with nothing to set up in your code**

- **Bugs the compiler lets through:** use after free, stale pointers, memory used after its arena was reset, leaks, ignored
  errors, nil pointers, data shared between threads without a lock, and files, sockets or threads that some path forgets
  to close. Also slips in logic that show in how the code is written, such as a condition that is always true or a copied
  line with one name not changed. The compiler's own strict flags are on too.
- **Better compile errors.** When the model calls something that does not exist, it is told what does, looked up in your
  own copy of Odin: ``there is no testing.errorf; use, from "core:testing": expectf``.
- **Rules for the model.** `rules/odin.md` is a short page of advice on writing Odin, loaded when the model opens an Odin
  file.

**After every edit, where you write a comment that asks for it**

| Comment above a procedure | What is checked |
|---|---|
| `// requires: lo <= hi`, `// ensures: result >= lo` | a proof that the code keeps its promise |
| `// needs: files, clock` | it touches nothing else outside its arguments, and neither does what it calls in its package. `// needs: nothing` allows nothing |
| `// never: blocking, network` | the other way round: these are forbidden, the rest is free |
| `// must: close` | whoever calls it also calls `close` or hands the thing on, on every path |

**When you run it**

- **Overflow checks for your tests.** Odin wraps integers in silence. `checked.sh` runs your tests so that they stop when
  a number does not fit, or a contract is broken.
- **Made-up tests.** `checked.sh fuzz` calls each procedure that has a contract with thousands of made-up arguments, and
  prints the simplest ones that break it.
- **Strict mode (experimental).** Refuses any line it cannot show to be memory safe.

## Install

It has only been tested on Linux. You need `git`, `jq` and Odin from December 2026 or later. For proofs you also need the
solver [z3](https://github.com/Z3Prover/z3), which most package managers have; without it the rest still works.

**1. Build it.** Keep the folder afterwards, as the next step links to it.

```sh
git clone https://github.com/crusher-corp/odin-lint.git
cd odin-lint
./build.sh
```

**2. Link it into Claude Code.**

```sh
mkdir -p ~/.claude/hooks ~/.claude/rules
ln -s "$PWD"/integrations/claude-code/*.sh ~/.claude/hooks/
ln -s "$PWD/rules/odin.md" ~/.claude/rules/
```

**3. Turn it on.** Add this to `~/.claude/settings.json`. If you already have a `hooks` section, merge the entries into it.

```json
{
  "hooks": {
    "PostToolUse": [
      {
        "matcher": "Edit|Write",
        "hooks": [
          {"type": "command", "command": "bash \"$HOME/.claude/hooks/odin-check.sh\"", "timeout": 90}
        ]
      },
      {
        "matcher": "Bash",
        "hooks": [
          {"type": "command", "command": "bash \"$HOME/.claude/hooks/odin-explain.sh\"", "timeout": 15},
          {"type": "command", "command": "bash \"$HOME/.claude/hooks/odin-check-shell.sh\"", "timeout": 90}
        ]
      }
    ],
    "PostToolUseFailure": [
      {
        "matcher": "Bash",
        "hooks": [
          {"type": "command", "command": "bash \"$HOME/.claude/hooks/odin-explain.sh\"", "timeout": 15}
        ]
      }
    ]
  }
}
```

The three scripts do different jobs:

| Script | Job |
|---|---|
| `odin-check.sh` | checks a file after Claude edits it |
| `odin-check-shell.sh` | the same, for files changed by a shell command |
| `odin-explain.sh` | adds help to compile errors |

**4. See that it works.** Start a new Claude Code session and ask it to write the first example above to a file. It should
be told about `first` right after the edit. To test the checker without Claude Code, run `./tests/bugs.sh`.

To update later, run `git pull` and `./build.sh` in the same folder.

## Use it by hand

```sh
./lint.sh path/to/package                      # look for bugs
./checked.sh test path/to/package              # run tests, stop on overflow or a broken contract
CHECKED_GO_ON=1 ./checked.sh run path/to/it    # the same as it runs, but report each place once and go on
./checked.sh fuzz path/to/package              # call what has a contract with made-up arguments
LINT_ARGS=-prove ./lint.sh path/to/package     # prove what has a contract
LINT_ARGS=-prove:all ./lint.sh path/to/package # try every procedure, and list how each went
LINT_ARGS=-strict ./lint.sh path/to/package    # strict mode
odin check path/to/package 2>&1 | ./build/odin-lint -explain    # help with compile errors
```

If a report is wrong, or the code is meant that way, put a comment above the line:

```odin
// lint:ignore stale: the array was reserved up front, so it cannot move
```

In your own test script, use the same compiler flags as the hook and fail on leaks:

```sh
odin test pkg -vet -vet-style -vet-semicolon -vet-tabs -vet-nil-deref \
	-vet-uninitialized -vet-atomic-access -vet-using-param -warnings-as-errors \
	-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```

## How good is it?

It helps, but it does not make Odin as safe as Rust.

**Catching bugs.** Each program in these two folders holds one bug:

| Programs | Caught at the edit | Caught when a test reaches the bug |
|---|---|---|
| `tests/bugs/`: 23 simple ones | 19 | 4 |
| `tests/hard/`: 30 harder ones, such as a pointer freed by another procedure | 27 | 3 |

The hard ones have a twin in Rust. Its compiler refuses 21 of them and 2 cannot be written at all. Of the other 7, 5 stop
when they run, one hangs and one goes unnoticed.

That does not make the two equal. The rules here were improved until they caught these programs. On 48 other new ones
they caught 17 at first, before they were improved for those too. So a bug in a form that nobody thought of can get
past, and Rust refuses a whole kind of bug in every form.

**Bugs that people really made.** Here it is weak. We took 93 fixes from 45 public repositories, chosen before the linter saw
any of them, and ran it on the code from before each fix. In 37 the code still compiled. It caught 1 of those 37: 1 of 16
memory bugs, and none of the 9 pointers that outlived their memory, 5 nil pointers, 5 mistakes in logic, 1 race and 1
error that was not handled. Most of them cross a border it does not see over, such as a `destroy` procedure that forgets
one field, or a library call that keeps what it is given.

It also reports things that nobody would fix. Of 60 reports picked at random from that code, 22 were right and 7 were wrong.
The other 31 were results that the code drops on purpose, such as the error of closing a file. The `logic` rule was added
later and is not in these numbers.

**Helping a model get there faster.** Not shown yet. In one small trial, a model that was given the rules and the error help
needed more tries than one without them: 22 against 18, for 12 programs. In Rust it needed 12. The trial did not test the
check after each edit, and has not been repeated since the help was improved. [The numbers](docs/details.md#help-with-compile-errors)
are in the details.

**Proving code.** It works well on code that computes: numbers, arrays, structs, loops. Of 190 procedures in eleven game
libraries, it proves 80 with no help at all. Most others need a condition that is written nowhere: a ballistics library
went from 7 of 13 to all 13 with seven lines of contracts. Code that talks to the system, or that uses generic procedures a
lot, is often more than the prover understands. It says so then, and does not call it proved.

Is that as good as a language made for proofs, such as [Rattle](https://github.com/anthropics/rattle)? No. There, everything
is proved; here, only what you put a contract on. A caller without a contract is looked at too, but only reported when it
certainly breaks one. The prover is also young. It has been tested on about 4,000 random procedures, but nobody has proved
the prover.

For code without contracts, no report means that it found nothing, not that there is nothing to find.

## Find your way around

| Folder | Holds |
|---|---|
| `check/` | the checker and the prover, written in Odin |
| `checked/` | the checks that `checked.sh` adds |
| `fuzz/` | makes up arguments for `checked.sh fuzz` |
| `integrations/claude-code/` | the Claude Code scripts |
| `rules/` | advice for the model |
| `tests/` | the tests; `tests/all.sh` runs every suite, and each script in it, such as `tests/bugs.sh`, runs one |
| `bench/` | the trial above |

[docs/details.md](docs/details.md) has the rest: what each rule looks for, how strict mode works, the measurements and the
known limits.

## License

MIT
