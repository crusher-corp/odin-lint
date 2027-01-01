# Details

How each part works, what it was measured on and what it misses. Start with the [README](../README.md).

## Score

The first tool that notices each bug in `tests/bugs/` (23 simple ones) and `tests/hard/` (30 harder ones):

| Tool | When | Simple | Hard |
|---|---|---|---|
| `check` | every edit | 3 | 0 |
| `vet` | every edit | 4 | 2 |
| `lint` | every edit | 12 | 25 |
| `run`: the program stops by itself | when a test reaches the bug | 2 | 0 |
| `checked`: `checked.sh` | when a test run through it reaches the bug | 2 | 3 |

All five that only `checked` notices are about numbers that overflow or do not fit. `tests/bugs.sh` measures this table,
and `tests/rust.sh` does the same for the Rust twins of the hard ones:

| In Rust | Hard ones |
|---|---|
| the compiler refuses it | 21 |
| it cannot be written | 2 |
| a debug build stops when it runs | 5 |
| it hangs: a lock taken twice | 1 |
| nothing notices: a length cut short by a cast | 1 |

### How new bugs fare

The rules were improved until they caught the programs above, so the table says little about other bugs. Two more sets of
24 programs each were measured before anything was changed for them:

| Set | Caught at first | Caught after the rules were improved for it |
|---|---|---|
| 1 | 12 of 24 | 23 |
| 2, harder | 5 of 24 | 22 |

The first number is the one to expect for a new form of a bug. Of set 2, Rust's compiler refuses 13, and 3 more cannot be
written in Rust. All of these programs were written by the model that wrote the
rules, which makes them less of a surprise than bugs made by others.

So the rules also ran on real fixes from Odin's own repository, on the code before and after each fix. What counts is a
report that goes away with the fix.

| Fixes | Compile today | With such a report |
|---|---|---|
| 31 that the rules were improved on | about 22 | 10, and 2 before the rules were improved |
| 40 others, picked by hash and not looked at | 27 | 2 |

Of those 27, one fixed a memory bug, and it is among the 2. In the other, four dropped errors went away with a fix for
something else. The rest are mistakes in logic or maths.

## The checker

It follows each procedure from top to bottom, through branches, loops and `defer`, with
names and types from the compiler.

- `freed`: memory used, freed again or returned after `free` or `delete`.
- `stale`: a pointer or slice used after an `append`, an insert or a delete may have moved
  what it points to, or memory of an arena used after the arena was reset or destroyed. Also the address of a local
  variable that outlives its procedure, and a loop that changes the
  list it walks, see [Loops that change their list](#loops-that-change-their-list).
- `shared`: data that a thread and other code both touch without a lock, an atomic or a join
  between them. Also a mutex that is taken twice, and two that are taken in both orders.
- `leak`: memory from the default allocator that some way out of the procedure neither frees nor
  hands on. Also a list deleted without the memory in it, and a field that its destroy procedure forgets.
- `values`: a value that is certainly wrong where it is used: read before it was set, an index past the end, the -1 of a
  search used as an index, a length out of a packet that nobody checked.
- `ignored`: an error or ok flag that a statement drops, or an error dropped with `_` and no
  comment saying why. An `Allocator_Error` from a library procedure is left out, except from `core:mem/virtual`.
- `nil`: a pointer followed before anything looked at it, when it came from a procedure with a
  `return nil`, or from `&m[key]` on a map that may not have the key. A procedure of `core:` or another package counts
  too, also when it only returns what another one there gave it: `thread.create` is nil when the system refuses a thread.
  Not in `@(test)` procedures, where a nil pointer only fails the test.
- `needs`: a procedure that touches more than the comment above it allows, see [Needs](#needs).
- `must`: a file, socket, thread or anything else with an opener that is still open when nobody can close it any more,
  see [Must close](#must-close).
- `logic`: code that is legal but nearly never meant. The same thing on both sides of an operator, twice in a condition
  or in both branches. A comparison that always comes out the same, a shift by the whole width. A loop that never ends or
  never takes a second turn. A copied line in which one name was not changed, two arguments in each other's place, a
  format with more or fewer verbs than arguments. It reads how the code is written and does not know what it should
  compute, so a wrong formula passes.

`leak` stays silent where it cannot be sure: most memory kept in fields or elements, a free under a
condition, procedures that may run with another `context.allocator`, memory lost right before `os.exit`, and `main`.
An allocator set
by another package is not seen, so code meant for an arena can be reported.
It can also be wrong where two conditions always go together and it does not know that.

`freed`, `stale`, `leak`, `nil` and `values` look into the procedures a call reaches, as long as they are in the same
package. So they know that `kill_boss(&level)` frees `level.boss`, or that `spawn(&world)` may move `world.items`. What a
procedure of another package does to its arguments is mostly unknown, and then they stay silent. `shared` follows threads, and
the order of locks, through the files of one package too.

In a very large package `shared` leaves out the longest ways through the program, and says nothing about them. If the linter
would need more than 4 GB of memory it stops, says so and exits with status 2.

### Loops that change their list

Odin reads the length of a list again on every turn, in `for x in list` and in `for i in 0 ..< len(list)`. `stale` reports:

- an `append` or insert on every turn, with no way out of the loop: it never ends;
- a removal at the loop's own index, or of the first element, after which the loop goes on: the next element moves into
  the gap and is skipped. Walk the list with `#reverse` instead;
- a change to the list while the loop walks a slice of it, `for x in list[:]`: the loop goes on in the old memory.

It stays silent where the code may be right: growth on some turns only, which is a work list, a list that is filled again
after the removal, and a `break` or `return` anywhere behind the removal. So it misses a loop whose `break` has nothing to
do with the removal. Loops written `for i := 0; i < len(list); i += 1` are not checked.

### Arenas

Memory made with an arena belongs to it, and so does what is built from that memory: a slice of it, a struct or a list
that holds it. When the arena is reset, freed or destroyed, all of that is stale. `stale` reports a later use, and arena
memory that is returned although a `defer` destroys the arena. `context.temp_allocator` is an arena like any other, and
`context.allocator = x` holds until the end of its block.

An arena is known by the variable or field it is kept in. A reset inside a called procedure counts, and so does arena memory
that one leaves with its caller, if the procedure is of the same package.

### Must close

A comment above the procedure that opens names the one that closes, or several with commas between them:

```odin
// must: close
open :: proc(t: ^Transport, port: int) -> Error
```

Whoever opens a local that way has to close it or hand it on, on every path. Reported are a path that leaves with it
open, a second opening or a new value while it is open, a loop that comes round again, and a handle dropped at once.
Handing on means returning it, storing it, or passing it to a procedure that closes or keeps it. A path on which the
opening failed owes nothing. After `testing.expect(t, !open(&t, 1))` it counts as failed.

What is held is the first result if the closer takes it, else the last pointer that opener and closer both take. A mark
that fits neither is reported, and so is one for a numbered part, as in `view_open(it, view)` and `view_close(it, view)`.

The openers of `core:os`, `core:net`, `core:thread`, `core:dynlib`, `core:mem/virtual` and `core:sys/linux` need no mark.

Not seen: what is opened into a field, an element, a global, a parameter or a named result; a close under a condition
that has nothing to do with the opening; a second thing opened in the same variable with another closer; and `main`. A
procedure that opens something and returns it owes its caller a mark of its own, or the caller is not checked.
Closing twice is not reported.

On 2026-12-31 the rule read about 330 real packages without marks and reported one thing, threads that live as long as
the program. In a copy of a networking library with about 95 openers marked, it reported five, all true and all in
tests and benchmarks: `open(&a) || open(&b)`, where the first stays open if the second fails.

### Needs

A comment says what a procedure may touch besides its arguments:

```odin
// needs: files, clock
save_replay :: proc(path: string, game: ^Game) { ... }

// needs: nothing
step :: proc(game: ^Game, dt: f32) { ... }
```

If `step`, or anything it calls in its package, comes to read the clock, the line that leads there is reported along with
the place where it happens. This is for code that has to give the same result every time, such as a game step that runs on
two machines, and for code that must not allocate. A procedure without a comment is not checked. Above the `package`
line, the comment holds for every procedure of the file that has none of its own.

| Word | Means |
|---|---|
| `files`, `network`, `clock`, `random`, `console` | as they say. Logging is `console` |
| `process` | arguments, environment, other programs, exit |
| `threads` | threads and locks |
| `memory` | the heap, `append` and new map keys included. Not memory from an allocator that the call is given, `context.temp_allocator` included |
| `globals` | package variables, read or written, except `@(rodata)` |
| `callbacks` | calling a procedure kept in a field or variable |
| `foreign` | C libraries, the system, assembly |
| the name of a package | anything in a package outside Odin's core. It is not looked into |

A procedure passed as an argument counts for the one that passes it, not for the one that calls its parameter.

What a core package needs comes from its procedures' types and a list in `check/rule_needs.odin`, not from reading its
source, so a gap in that list is a miss. A need that is listed but no longer used is not reported.

`// never:` is the other way round: it forbids what it lists and leaves the rest free.

```odin
// never: blocking, memory
mix :: proc(voices: []Voice, out: []f32) { ... }
```

```
`mix` says `never: blocking`, but `next_block` can wait (through `refill`, `os.read` at stream.odin:41)
```

It takes the words of the table, and one more:

- `blocking`: waits for a lock, a thread, a channel, a file, the network or a time. `try_lock` and `unlock` do not wait.
  It does not know that a socket was set not to block, so accept those lines.
  Printing and heap memory can wait too, now and then, but have words of their own: `console` and `memory`.

What nobody looks into is not reported here unless it is named: code behind a field or variable (`callbacks`), C libraries
(`foreign`) and packages outside Odin's core. So for an audio callback or the like, write
`// never: blocking, memory, callbacks, foreign`. A procedure can have both comments. A second `never:` line adds to the
first. To accept a line, put `// lint:ignore needs: reason` above it, as for `// needs:`.

On 2027-01-01 the rules above, without `values`, read about 330 real packages, Odin's own and private ones. Compared with
the version before, they report about 100 more lines, most of them leaks. Those in Odin's own packages are in `net`,
`encoding/base64`, `text/regex`, `odin/parser` and `thread`.

On 2027-01-01 `logic` read about 600 packages, Odin's own in two versions and private ones, and reported 12 lines, all
real bugs or worth changing. Its first version reported 570 lines, nearly all of them fine, and was narrowed on these same
packages. So 12 out of 12 says little about code it has not seen. On 43 packages from public repositories that nobody had
narrowed it on, it reported 17 lines: 13 were real or worth changing, 2 of them plain bugs, and 4 were wrong, all in the
form for loops that end in their first round. That form now asks for more, and the 4 are gone. Most forms found nothing
outside their own tests. It makes a check about 4% slower.

A rule for narrowing casts was written and left out (2026-12-22): it found its planted cases, but
289,000 lines of real code gave 150 findings, and two random samples, 25 and 12, held no bug.

To accept a line it reports, put `// lint:ignore RULE: reason` above it.

## Strict mode (pilot)

The rules above look for known bugs and are silent about what they cannot follow. Strict mode does the reverse: it
refuses every line it cannot show to be memory safe, including lines it does not understand.

```sh
LINT_ARGS=-strict ./lint.sh PATH
```

It looks for use after free, double free, freeing memory that is not owned, pointers and slices that outlive what they
point to, and pointers into a container that has since grown. What a procedure does with its arguments is worked out
from its body, so bugs split over several files are found without annotations. Three comments tell it what it cannot
see:

| Comment | Where | Meaning |
|---|---|---|
| `// static` | a struct field | it only holds literals |
| `// trusted: reason` | an import | its procedures only borrow what they are given |
| `// unsafe: reason` | a line, or the one above | the programmer vouches for it |

Results so far, measured 2027-01-01. Refused counts the lines of the package itself, not of packages it imports.
"Before" is strict mode as it was a day earlier, run on the same source:

| Package | Lines without tests | Refused before | Refused now | Marks needed |
|---|---|---|---|---|
| Ballistics library | 520 | 0 | 0 | 0 |
| Network code: who sees what | 776 | 4 | 4 | 5, one of them on an import |
| Network code: sockets | 1,966 | 190 | 147 | not tried |
| Network code: encoding | 8,338 | 702 | 695 | not tried |
| Game effects library, 7 packages | 3,482 | 0 | 0 | 0 |
| Animation helper | 183 | 0 | 0 | 0 |
| `check/`, this checker | 36,079 | 7,639 | 7,528 | not tried |
| `core:encoding`, 16 packages that ran before | 17,325 | 2,324 | 1,943 | not tried |
| `core:encoding/json` | 5,310 | crashed | 919 | not tried |
| All 445 folders that ran before and now | 621,177 | 78,141 | 50,103 | not tried |

It suits code that computes on its own data. Code that talks to the system, casts pointers or leans on a large
library gets too many refusals to be worth it yet.

Limits:

- It is tested, not proven. A bug it accepts is a bug in strict mode: add it to `tests/strict/bugs/`.
- It does not cover leaks, races, overflow (see below), nil, a bad index, or freeing with another allocator than the
  one that allocated. Nil and a bad index stop the program.
- `_test.odin` files are not checked.
- Strict mode used to crash on 26 of 663 folders it was run on. It now gets through all of them. A name or a construct
  it does not know is refused.
- A folder in which the compiler finds no file for this system is an error, not a clean result.
- Packages imported by a relative path are checked along with the one named, and what is refused in them is reported
  too. A `// trusted` mark on the import leaves a package out. A short list of core packages (`TRUSTED_CORE` in
  `check/strict.odin`) can be used for the calls it knows to be harmless; any other import, such as one from a
  collection, needs the mark.
- Types are told apart by name only. When two packages in reach have a type of the same name and one of the two holds
  references, values of it can be refused. Two packages that use the same names in a circle are refused too.
- For a package it does not check, it reads the type declarations of the files for this system only.
- Another name for a builtin (`imag :: builtin.imag`) is refused where it is called.
- A write to read-only memory, such as a string literal turned into a `[]u8`, is not reported. It stops the program.
- A slice stored in a struct counts as handed over for good. A procedure that keeps the caller's slice cannot be
  called twice with the same one from strict code.
- `tests/strict/limits/` has other right code that it refuses.

## Overflow

Odin wraps integers in silence and has no flag to stop it. `checked.sh` runs `odin` on a copy of the package, and of the
packages it imports from outside the compiler, in which `+`, `-`, `*` and casts to integers panic when the result does not
fit:

```sh
./checked.sh test ~/game/net -collection:wire=$HOME/wire
# /home/me/game/net/ring.odin(107) Overflow: 65517 + 64 does not fit in u16
```

Rust debug builds do this for arithmetic. For casts this goes further than Rust: a cast panics when a signed integer does
not fit a smaller type, or a float does not fit at all. Casts from an unsigned integer, or to a type of the same size or
larger, are how code takes bits, and pass.

Say that wrapping is meant with `// wraps: reason`, on the line or in the comment above the procedure. Two kinds of hashing
need no mark: a factor or term that takes up more than half the bits of its unsigned type, and products joined with `~`.

The first place that fails stops the program. To see them all in one run, as in a game that should play on, set
`CHECKED_GO_ON=1`: each place is reported once, a contract too, and the program goes on with the number it would have had.
The exit status is then the program's own, so a run that ends well may still have reported something.

```sh
CHECKED_GO_ON=1 ./checked.sh run ~/game
```

What `#load` names is linked into the copy, at the same place beside the source.

Operations whose type the checker cannot tell are left alone, and the count is printed. Packages that came with the
compiler are used as they are, and so is their arithmetic.

## Contracts as the program runs

`checked.sh` also turns the contracts of the prover (see [Proofs](#proofs)) into checks in the copy: `requires:` at the
start of a procedure, `ensures:` at each way out, `invariant:` at each turn of a loop or wherever a struct is taken or
given, `decreases:` at the start of each turn, against the turn before. So a promise that the prover could not decide is still tested, and no z3 is needed. A broken one stops the program:

```sh
./checked.sh test ~/game/net
# /home/me/game/net/ring.odin(12) Ensures: forall i in 0..<len(xs): result >= xs[i]
```

- A `forall` or `exists` over a long range looks at part of it: the start, the end and some places between. So this can miss
  a fault that the prover finds.
- What cannot be checked is named, with the reason. The rest still runs.
- `// makes:` and `old(...)` mean what they mean to the prover.

## Made-up arguments

`checked.sh fuzz` calls each procedure that has a contract or `// prove` 5000 times, with arguments that meet what it
requires, and prints the simplest ones that break a contract, overflow, crash or do not return:

```sh
./checked.sh fuzz ~/game/net
# /home/me/game/net/bank.odin(27) move fails:
# 	move(from = &Account{owed = 0, limit = 0}, to = from, n = 1)
# 	/home/me/game/net/bank.odin(26) Ensures: to.owed == old(to.owed) + n
# fuzz: called 4 of 5 procedures, 1 failed
```

It has no annotations of its own. Numbers in the code and its contract are tried often, and two pointers or slices may be
the same one. The same code gets the same calls each time.

- A procedure that needs files, the network, other programs or the like, by the rules of `// needs:`, is not called.
  `FUZZ_ALLOW=files,network` allows those.
- Nor is one that takes a procedure, a `rawptr`, an `any` or a raw union. Each one that is not called is named.
- `FUZZ_TRIES=50000` makes more calls. A procedure stops after 10 seconds, and says so;
  `FUZZ_SECONDS=60` gives it more, as on a slow or busy machine.
- With `-sanitize:address` it also finds what no check of Odin sees: a `mem.copy` or a pointer that goes past the end of
  an argument, and memory used after it was freed. Each call is slower, so give it `FUZZ_SECONDS=60`. It says nothing
  about the right procedures of the prover's corpus either.

No finding is no proof. On the corpus of the prover it finds 118 of the 153 procedures with a planted fault, and nothing in
the 174 right ones that it can call. What it misses are mostly procedures that take a procedure, and faults that need a
global or a NaN.

## Proofs

The prover turns a procedure into questions for the solver [z3](https://github.com/Z3Prover/z3): can this index be out of
range, can this sum overflow, can the promise be broken? If z3 shows that the answer is no for every input, the procedure
is proved. Otherwise the report gives an input that breaks it, or says that the solver could not decide.

```sh
LINT_ARGS=-prove ./lint.sh ~/game/net      # what has a contract
LINT_ARGS=-prove:all ./lint.sh ~/game/net  # every procedure, with one line for each
```

z3 is the one that `Z3` names, or `build/z3/bin/z3` in this repo, or the one on `PATH`. It was tested with z3
5.5.0. The older 4.16.0 works too, but left 1 of 149 procedures in the tests undecided.

### What to write

| comment | where | meaning |
| --- | --- | --- |
| `// requires: lo <= hi` | above a procedure | callers must see to this |
| `// ensures: result >= lo` | above a procedure | the procedure promises this |
| `// prove` | above a procedure | nothing to promise, but prove that it cannot fail |
| `// invariant: sum >= 0` | above a loop | holds before the loop and after each turn |
| `// decreases: hi - lo` | above a loop | the loop ends: this whole number is never below 0 when a turn starts, and each turn makes it smaller |
| `// invariant: n <= len(items)` | above a struct, or a field of it | holds for every value of this struct |
| `// makes: q` | above a procedure | sets up `q`, whose invariant need not hold yet when it is called |
| `// wraps: reason` | above a procedure, or on the line | arithmetic is meant to wrap |

The conditions are Odin expressions, with a few additions:

- `result`, or the names of the results
- `old(x)`: what `x` was when the procedure was called
- `a ==> b`: if `a`, then `b`
- `forall i in 0..<n: items[i] >= 0`, and `exists` in the same way
- `fresh(p)`: `p` is new memory, which nothing else points to
- `index`, in the `invariant` or `decreases` of a loop: how many turns are done

```odin
// requires: len(items) > 0
// ensures: forall i in 0..<len(items): items[i] <= result
largest :: proc(items: []int) -> int {
	most := items[0]
	// invariant: forall i in 0..<index: items[i] <= most
	for item in items {
		most = max(most, item)
	}
	return most
}
```

A call of a procedure with a contract is judged by the contract alone. A call of one without is judged by its body. Asserts
at the top of a procedure count as `requires`, and also stop a caller that nobody proved, so prefer them where the condition
is plain Odin.

Many simple invariants of loops are found without your help. Write one when a report about code after or in a loop makes no
sense to you: the prover knows nothing about a loop except its invariants.

The invariant of a struct holds for every value of it that exists, unused array elements and zero values included. If the
zero value breaks it, mark the procedure that sets it up with `// makes:`.

### What a proof covers

For every input that meets the `requires`, a proved procedure

- keeps its `ensures` and the invariants,
- stays within its arrays and slices, and follows no nil pointer,
- does not overflow, divide by zero or lose bits in a cast, except where `wraps` allows it,
- starts no endless number of turns in a loop that has a `decreases` (a turn itself can still hang, in a loop without one or
  in something it calls),
- fails no `assert`, and meets the `requires` of what it calls.

### What it does not cover

- What happens inside a library procedure. `slice.last` needs a slice that is not empty and `mem.copy` needs a length that
  fits, but those procedures have no contract, so a proof does not check it.
- That a loop without a `decreases` ends. `-prove:all` tries to show it from the condition of the loop, and lists those
  where it cannot. Most of them do end, so this is no finding.
- That a procedure that calls itself ever stops doing so.
- Other threads. A value read atomically can be anything, and a contract about shared memory speaks for one thread only.
- Use after free. `-strict` does that.
- Every call from code without a contract. Each one is looked at, but briefly, and only one that certainly breaks the
  `requires` is reported. Many stay undecided; `-prove:all` lists those, often with the `requires` that would settle it. A
  call through a procedure value is not looked at. Pointers that such a caller is given itself are taken to be non-nil, and
  one that leaves a struct with a broken invariant is not reported.
- A caller that passes a pointer into something that it passes whole in the same call.
- Running out of memory, unless the code asks for the error.
- Tests: they are not read, so what they do to globals is not seen.

It takes these things as given:

- The Odin compiler and z3 are right.
- A procedure from `core:` or `base:` changes only what its arguments lead to. After a callback or a foreign procedure,
  all memory and all globals are unknown.
- Allocators and loggers do not touch the data of the program.
- Code outside the package gives and keeps no pointer into the middle of an array element.

If it meets code that it does not know, it reports `cannot prove`, with the line and the reason. The common ones are type
parameters, a `switch` over the type of a union, indexing a map, casts from `rawptr`, `or_break` in the head of a loop, and
some addresses of parts of bigger things.

### Limits and speed

A question gets about 10 seconds of work, a procedure two minutes, and up to 8 solvers run at the same time with at most
2 GB each. A caller without a contract gets at most 5 seconds for each look at it, after all the proofs are done. What the solver said is kept in `~/.cache/odin-lint/answers`, so only procedures whose questions changed are
asked again. A ballistics package takes 5 seconds the first time and a quarter of a second after that.

### How well it works

On real packages that were written without proofs in mind, with nothing added to them:

| package | proved | not proved | not understood |
| --- | --- | --- | --- |
| age of wounds | 5 | 0 | 0 |
| splashes | 11 | 0 | 0 |
| hit zones | 15 | 3 | 1 |
| ballistics | 7 | 6 | 0 |
| motion of things | 5 | 5 | 1 |
| rope | 4 | 9 | 0 |
| flickering lights | 1 | 4 | 0 |
| pools of liquid | 9 | 13 | 0 |
| flying pieces | 2 | 7 | 1 |
| soft bodies | 7 | 20 | 4 |
| wounds | 14 | 29 | 7 |
| who gets which network update | 7 | 72 | 50 |
| network packets | 24 | 232 | 319 |

"Not proved" is mostly not a bug: a condition that the author knew is written nowhere. In copies of two of these packages it
was written down. One line, an invariant that a rope has between 2 and the most points, brought `rope` from 4 to 12 of 13.
Two invariants, four `requires` and one `ensures` brought `ballistics` from 7 to 13 of 13.

Two tests look for errors in the prover itself. `tests/prove_fuzz.py` writes random procedures, runs them, and asks for a
proof of a wrong result. `tests/prove_sums.py` tries every input of random small sums. The first has seen about 4,000
procedures. It found false proofs in loops, which are fixed; the more than 900 since then had none. That is good evidence,
not certainty. With `callers` as its third argument it does the same for calls from code without a contract.

## Help with compile errors

Odin has too little public code for a model to know its library by heart, so it guesses names from Go or Rust and
then searches for the right one. `odin-lint -explain` reads the compiler's errors and adds what they leave out:

```
$ odin check game 2>&1 | odin-lint -explain
help: game.odin:12: there is no testing.errorf; use, from "core:testing": expectf :: proc(t: ^T, ok: bool, ...
help: game.odin:20: add `import "core:slice"`
help: game.odin:31: hurt is not a field; Odin has no methods, so call enemy_hurt :: proc(e: ^Enemy, by: int)
help: game.odin:40,44: follows from another error, fix that one first
```

Everything it names is looked up in the source, so it exists in the version in use. It reads the plain output and that of
`-json-errors`, from a file or from standard input. Collections come from `ols.json`, `-collection:NAME=DIR` or the
folders above the file.

To measure it, real code was broken in five ways that AI sessions break it (a wrong field, a wrong name, an argument left
out, a missing import, a method call). Of 553 broken programs, the compiler's own message held the answer for 205, and
the message with this help for 528. The breaks were made by a script, so this shows how often the answer is there, not
how much faster a model gets to working code.

`bench/bench.py` measures that. A model without tools writes 12 small programs, each with hidden tests, and gets the
errors back until the tests pass. One run of each with Haiku 5.5, on 2026-12-22:

|                                     | right at first try | tries in all | output tokens |
| ----------------------------------- | ------------------ | ------------ | ------------- |
| Rust                                | 12 of 12           | 12           | 47,013        |
| Odin                                | 7 of 12            | 18           | 67,596        |
| Odin, with `rules/odin.md` and help | 2 of 12            | 22           | 106,128       |

A right answer counts as right whatever the exit status, as the tasks name none; that decided two of the 36 runs.

The help did not make Odin faster here. It comes after the first failure, and in both Odin rows nearly every program was
right at the second try, so there was little left to save. One run each is too few to say that the rules make a first
try worse. What did cost tries was old library names: 13 of the 16 programs that did not compile used a `core:os` from
before 2026. `rules/odin.md` and `-explain` have named the new ones since then; that is not measured yet.

## The hooks

`odin-check-shell.sh` finds the `.odin` files a shell command wrote and checks each. It costs 15 to 45 ms on
a command that wrote no Odin, and a second or two on one that did. Its header says which files it cannot find.

Collections come from an `ols.json` above the file. One that is not listed there is looked for in the folders above:
`wire:codec` is `wire/codec`, or else `codec`, in the nearest of them that has every package the file imports from
`wire`. If there is none, the hook reports that it could not check the file.

`odin-check.sh` reports findings on changed lines only, with two exceptions. A change in one file can break a `needs` comment
in another, so it reads the whole package and shows all of them. It shows a race when either side is on a changed line, and
reads the whole package when a file of it imports `core:thread`.

If a package has contracts, `odin-check.sh` also proves them, in at most 20 seconds (`ODIN_PROVE_TIMEOUT`), and then looks at
the calls from code without one. When the time is up, it still reports what was found until then. If that is nothing, or
there is no z3, it says so and lets the edit pass. The next edit goes on from the answers that are kept.
