#!/usr/bin/env python3
"""prove_fuzz.py [SEED [COUNT [callers]]]: compares the prover with the compiler.

Makes random procedures, runs them, and then asks the prover for two proofs of each: that the result is what came out,
and that it is something else. The second must never succeed: that would be a proof of something false. A first that is
refuted means that the prover has misunderstood Odin, so it is listed; one that is only undecided is counted.
With `callers` the procedures have no contract, and hand numbers to one that has. What they hand over is noted in a run.
Then the prover must not say that a number cannot be what it was, or that it is never what it was.
Needs build/odin-lint, odin, and z3 (or Z3, its path). Leaves what it made in build/fuzz/SEED.
"""
import os, random, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
INTS = {"int": (64, 1), "i64": (64, 1), "u64": (64, 0), "i32": (32, 1), "u32": (32, 0), "i16": (16, 1), "u16": (16, 0),
        "i8": (8, 1), "u8": (8, 0)}
FLOATS = ["f32", "f64"]
SETS = {"Few": (0, 8), "Many": (-3, 40)} # the first member, and how many there can be

ROUGH = "count_ones|count_zeros|reverse_bits" # the prover knows only a little about these


class Maker:
    def __init__(self, rng, number, others, noting=False):
        self.noting, self.notes = noting, 0
        self.rng, self.number, self.others = rng, number, others
        self.count = 0
        self.scopes = [[]]
        self.loops = 0
        self.looping = number % 3 == 0 # what a loop does is lost without invariants, so most have none
        self.zeros = set()
        self.made = number % 4 == 0 # has constant parameters
        self.in_when = False
        self.lines = []
        self.depth = 1

    def name(self, hint):
        self.count += 1
        return f"{hint}{self.count}"

    def put(self, text):
        self.lines.append("\t" * self.depth + text)

    def known(self, type, writable=False):
        return [n for s in self.scopes for (n, t, w) in s if t == type and (w or not writable)]

    def any_int(self):
        return self.rng.choice(list(INTS))

    def constant(self, type):
        r = self.rng
        if type in FLOATS:
            return r.choice(["0", "1", "0.5", "-2.25", "3", "1e3", "0.1", "-7"])
        if type == "bool":
            return r.choice(["true", "false"])
        bits, signed = INTS[type]
        top = (1 << (bits - signed)) - 1
        low = -top - 1 if signed else 0
        value = r.choice([0, 1, 2, 3, 5, 7, 10, 100, 127, top, low, r.randint(0, min(top, 1000)), r.randint(low, top)])
        if signed and r.random() < 0.3:
            value = max(low, -value)
        return str(max(low, min(top, value)))

    def typed(self, type):
        """Not a constant for the compiler, which refuses constants that do not fit."""
        self.zeros.add(type)
        if self.made and type in ("int", "bool") and self.rng.random() < 0.4:
            return "(N + no_int)" if type == "int" else "(UP || no_bool)"
        return f"({type}({self.constant(type)}) {'||' if type == 'bool' else '+'} no_{type})"

    def member(self, type, deep):
        """Always one that the set can have: any other is an error, and gives whatever the bits happen to be."""
        low, count = SETS[type]
        return f"({self.expr('int', deep)} %% {count}{f' - {-low}' if low else ''})"

    def set_expr(self, type, deep):
        r = self.rng
        names = self.known(type)
        kind = r.random()
        if names and (deep == 0 or kind < 0.3):
            return r.choice(names)
        if deep == 0 or kind < 0.5:
            low, count = SETS[type]
            some = [str(low + n) for n in sorted(r.sample(range(count), r.randrange(4)))]
            return f"{type}{{{', '.join(some)}}}"
        if kind < 0.6:
            return f"{type}{{{self.member(type, deep - 1)}}}"
        if kind < 0.65:
            return f"(~{self.set_expr(type, deep - 1)})"
        return f"({self.set_expr(type, deep - 1)} {r.choice(['+', '-', '&', '~', '|', '&~'])} {self.set_expr(type, deep - 1)})"

    def expr(self, type, deep=2):
        r = self.rng
        if type in SETS:
            return self.set_expr(type, deep)
        if deep == 0 or r.random() < 0.25:
            names = self.known(type)
            for elem in (["[4]" + type, "[]" + type] if type != "bool" else []):
                for n in self.known(elem):
                    names.append(f"{n}[{r.randrange(2)}]")
                    names.append(f"{n}[{self.index()}]")
            names += [f"{n}^" for n in self.known("^" + type)]
            if type == "int":
                names += [f"{n}.{f}" for n in self.known("Pair") + self.known("^Pair") for f in "xy"]
            if names and r.random() < 0.85:
                return r.choice(names)
            return self.typed(type)
        a = self.expr(type, deep - 1)
        if type == "bool":
            kind = r.random()
            if kind < 0.15:
                t = r.choice(list(SETS))
                if r.random() < 0.6:
                    return f"({self.member(t, deep - 1)} {r.choice(['in', 'not_in'])} {self.expr(t, deep - 1)})"
                return f"({self.expr(t, deep - 1)} {r.choice(['<', '<=', '==', '!=', '>', '>='])} {self.expr(t, deep - 1)})"
            if kind < 0.7:
                t = r.choice(list(INTS) + FLOATS)
                return f"({self.expr(t, deep - 1)} {r.choice(['<', '<=', '==', '!=', '>', '>='])} {self.expr(t, deep - 1)})"
            return f"({a} {r.choice(['&&', '||', '==', '!='])} {self.expr('bool', deep - 1)})" if kind < 0.9 else f"!{a}"
        if type in FLOATS:
            kind = r.random()
            if kind < 0.65:
                return f"({a} {r.choice('+-*/')} {self.expr(type, deep - 1)})"
            if kind < 0.8:
                return f"{r.choice(['min', 'max'])}({a}, {self.expr(type, deep - 1)})"
            if kind < 0.9:
                return f"{type}({self.expr(r.choice(['i16', 'u8', 'f32', 'f64']), deep - 1)})"
            return f"(-{a})" if kind < 0.95 else f"abs({a})"
        bits, signed = INTS[type]
        if type == "int" and r.random() < 0.08:
            return f"card({self.expr(r.choice(list(SETS)), deep - 1)})"
        if r.random() < 0.1:
            return self.intrinsic(type, a, deep)
        kind = r.random()
        if kind < 0.35:
            return f"({a} {r.choice(['+', '-', '*'])} {self.expr(type, deep - 1)})"
        if kind < 0.5:
            divisor = r.choice(["2", "3", "7", "8", "100"] + (["-3", "-8"] if signed else []))
            return f"({a} {r.choice(['/', '%', '%%'])} {divisor})"
        if kind < 0.62:
            return f"({a} {r.choice(['&', '|', '~', '&~'])} {r.choice(['1', '3', '7', '15', '16', '0x7f', '0x55'])})"
        if kind < 0.72:
            by = r.choice([str(r.randrange(bits)), f"uint({self.expr('u8', 0)} % 70)"])
            return f"({a} {r.choice(['<<', '>>'])} {by})"
        if kind < 0.82:
            return f"{type}({self.expr(self.any_int(), deep - 1)})"
        if kind < 0.9:
            return f"{r.choice(['min', 'max'])}({a}, {self.expr(type, deep - 1)})"
        if kind < 0.96:
            return f"({self.expr('bool', deep - 1)} ? {a} : {self.expr(type, deep - 1)})"
        return f"(-{a})" if signed else f"(~{a})"

    def intrinsic(self, type, a, deep):
        r = self.rng
        kind = r.random()
        if kind < 0.6:
            what = r.choice(["count_ones", "count_zeros", "count_trailing_zeros", "count_leading_zeros", "byte_swap", "reverse_bits"])
            if what == "byte_swap" and INTS[type][0] == 8:
                what = "count_ones"
            return f"intrinsics.{what}({a})"
        return f"intrinsics.saturating_{r.choice(['add', 'sub'])}({a}, {self.expr(type, deep - 1)})"

    def checked(self):
        """The two results of a sum that says whether it fits."""
        r = self.rng
        type = r.choice(list(INTS))
        name, over = self.name("v"), self.name("v")
        self.put(f"{name}, {over} := intrinsics.overflow_{r.choice(['add', 'sub', 'mul'])}({self.expr(type, 1)}, {self.expr(type, 1)})")
        self.put(f"_, _ = {name}, {over}")
        self.scopes[-1] += [(name, type, True), (over, "bool", True)]

    def lend_part(self):
        """A call that gets a slice of an array, which may be in something bigger."""
        r = self.rng
        arrays = [n for n in self.known("[4]int", True) if n != "table"] + [f"{n}.cells" for n in self.known("Nest", True)]
        if not arrays:
            return
        low = r.randrange(3)
        callee = r.choice(["fill", "shift_often"])
        high = low + 2 if callee == "shift_often" else r.randint(low + 1, 4)
        self.put(f"{callee}({r.choice(arrays)}[{low}:{high}], {self.expr('int', 1)})")

    def shelf(self):
        """A slice in something bigger, a name for it or for the array beside it, and what writes through such a name."""
        r = self.rng
        shelves = self.known("Shelf", True)
        slices = self.known("[]int")
        what = r.random()
        if not shelves or what < 0.2:
            if slices:
                name = self.name("v")
                self.put(f"{name} := Shelf{{left = {r.choice(slices)}}}")
                self.put(f"_ = {name}")
                self.scopes[-1].append((name, "Shelf", True))
        elif what < 0.6:
            name = self.name("v")
            type, field = r.choice([("^[]int", "left"), ("^[4]int", "cells")])
            self.put(f"{name} := &{r.choice(shelves)}.{field}")
            self.put(f"_ = {name}^")
            self.scopes[-1].append((name, type, True))
        elif what < 0.8:
            self.put(f"set_ends(&{r.choice(shelves)}, {self.expr('int', 1)})")
        else:
            self.put(f"set_all(&{r.choice(shelves)}.cells, {self.expr('int', 1)})")

    def leave(self):
        """A way out of a block in the middle of a sum."""
        r = self.rng
        place = self.place("int")
        if not place:
            return
        label = self.name("out")
        ways = [f"below({self.expr('int', 1)}, {r.choice([0, 3, 100])}) or_break {label}" for _ in range(2)]
        self.put(f"{label}: {{")
        self.block(r.randint(0, 2))
        self.depth += 1
        self.put(r.choice([
            f"{place} = {ways[0]}",
            f"{place} = ({ways[0]}) %% 50 - ({ways[1]}) %% 50",
            f"{place} = 7 if {self.expr('bool', 1)} && ({ways[0]}) > 2 else ({ways[1]})",
        ]))
        self.depth -= 1
        self.block(r.randint(0, 2))
        self.put("}")

    def index(self):
        return f"{self.rng.choice(self.known('u8'))} % 2"

    def place(self, type):
        r = self.rng
        places = self.known(type, True)
        if type != "bool" and type not in SETS:
            for elem in ("[4]" + type, "[]" + type):
                places += [f"{n}[{self.index()}]" for n in self.known(elem, elem[1] == "4")]
            places += [f"{n}^" for n in self.known("^" + type)]
        if type == "int":
            places += [f"{n}[{self.index()}]" for t in ("^[]int", "^[4]int") for n in self.known(t)]
            places += self.parts("int")
        return r.choice(places) if places else None

    def parts(self, type):
        """Pieces of something bigger."""
        pairs = [f"{n}.{part}" for n in self.known("Nest", True) for part in ("inner", "list[0]", "list[1]", "list[2]")]
        pointers = self.known("^Pair")
        if type == "Pair":
            return pairs + [f"{n}^" for n in pointers]
        cells = [f"{n}.cells[{at}]" for n in self.known("Nest", True) for at in range(4)]
        cells += [f"{n}.{at}" for n in self.known("Shelf", True) for at in ("left[0]", "left[1]", "cells[0]", "cells[3]")]
        return [f"{n}.{f}" for n in self.known("Pair", True) + pairs + pointers for f in "xy"] + cells

    def lend(self):
        """A call that gets the addresses of two pieces."""
        type, callee = self.rng.choice([("int", "mix"), ("int", "mix_often"), ("Pair", "trade")])
        parts = [part for part in self.parts(type) if not part.startswith("pair")] # not a global one: the prover refuses that
        if len(parts) < 2:
            return
        one, other = self.rng.sample(parts, 2)
        self.put(f"{callee}(&{one}, &{other}, {self.expr('int', 1)})")

    def declare(self):
        r = self.rng
        kind, type = r.random(), r.choice(list(INTS) + ["int", "int", "bool"] + ([] if self.noting else FLOATS))
        name = self.name("v")
        if r.random() < 0.12:
            type = r.choice(list(SETS))
            self.put(f"{name} := {self.expr(type)}")
        elif kind < 0.45:
            self.put(f"{name}: {type} = {self.expr(type)}")
        elif kind < 0.6:
            type = r.choice(["int", "u8", "i16"])
            self.put(f"{name} := [4]{type}{{{', '.join(self.expr(type, 1) for _ in range(4))}}}")
            type = "[4]" + type
        elif kind < 0.7:
            self.put(f"{name} := Pair{{{self.expr('int', 1)}, {self.expr('int', 1)}}}")
            type = "Pair"
            if r.random() < 0.5:
                inner = name
                self.put(f"_ = {inner}")
                name = self.name("v")
                self.put(f"{name} := Nest{{inner = {inner}, list = {{{{1, 2}}, {inner}, {{3, 4}}}}}}")
                type = "Nest"
        elif kind < 0.85:
            type = r.choice(["int", "u8", "i16"])
            arrays = self.known("[4]" + type, True)
            if not arrays:
                return
            low = r.randrange(3)
            self.put(f"{name} := {r.choice(arrays)}[{low}:{r.randint(low + 2, 4)}]")
            type = "[]" + type
        else:
            type = r.choice(["int", "u8", "i16", "Pair"])
            places = self.parts("Pair")
            place = self.place(type) if type != "Pair" else r.choice(places) if places else None
            if place is None or place.endswith("^"):
                return
            self.put(f"{name} := &{place}")
            type = "^" + type
        self.put(f"_ = {name}{'^' if type[0] == '^' else ''}") # so that the address itself is not used
        self.scopes[-1].append((name, type, True))

    def assign(self):
        r = self.rng
        whole = [(n, t) for s in self.scopes for (n, t, w) in s if w and t in ("Pair", "[4]int", "[4]u8", "[4]i16")]
        if whole and r.random() < 0.15:
            name, type = r.choice(whole)
            self.put(f"{name} = {r.choice(self.known(type))}")
            return
        type = r.choice(["int", "int", "u8", "i16", self.any_int(), "f32", "bool", "bool", "Few", "Many"])
        arrays = [(n, elem) for elem in ("int", "u8", "i16") for n in self.known("[4]" + elem, True)]
        if arrays and r.random() < 0.12:
            name, elem = r.choice(arrays)
            picks = "".join(r.choice("xyzw") for _ in range(r.randint(2, 4)))
            value = f"{{{', '.join(self.expr(elem, 1) for _ in picks)}}}"
            same = [n for n, e in arrays if e == elem]
            if r.random() < 0.5:
                value = f"{r.choice(same)}.{''.join(r.choice('xyzw') for _ in picks)}"
            self.put(f"{name}.{picks} {r.choice(['=', '=', '+=', '-='])} {value}")
            return
        place = self.place(type)
        if place is None:
            return
        kind = r.random()
        if type in SETS and kind < 0.6:
            self.put(f"{place} {r.choice(['+=', '-=', '&=', '~='])} {self.expr(type, 1)}")
        elif type == "bool" and kind < 0.4:
            self.put(f"{place} {r.choice(['&&=', '||='])} {self.expr(type, 1)}")
        elif kind < 0.3 and type in INTS:
            self.put(f"{place} {r.choice(['+=', '-=', '*='])} {self.expr(type, 1)}")
        elif kind < 0.45:
            other = self.place(type)
            self.put(f"{place}, {other} = {self.expr(type, 1)}, {self.expr(type, 1)}")
        elif kind < 0.6 and type == "int" and self.others:
            callee = r.choice(self.others)
            parts = [f"&{part}" for part in self.parts("int") if not part.startswith("pair")]
            pointer = r.choice(parts if parts and r.random() < 0.7 else self.known("^int"))
            self.put(f"{place} = {callee.call([self.expr('int', 1), self.expr('u8', 1), self.expr('i16', 1), self.expr('f32', 0)], pointer)}")
        else:
            self.put(f"{place} = {self.expr(type)}")

    def block(self, size, before=None):
        self.depth += 1
        self.scopes.append(before or [])
        for _ in range(size):
            self.statement()
            if self.noting and self.rng.random() < 0.4:
                self.put(f"@{self.number}_{self.notes}({self.expr('int', 1)})")
                self.notes += 1
        self.scopes.pop()
        self.depth -= 1

    def statement(self):
        r = self.rng
        kind = r.random()
        if r.random() < 0.15 and self.known("Shelf", True):
            self.shelf()
        elif r.random() < 0.2:
            r.choice([self.lend, self.lend, self.lend_part, self.lend_part, self.checked, self.leave, self.leave])()
        elif self.made and not self.in_when and r.random() < 0.2:
            # Not one in another: no call would take some of their branches, which the prover refuses.
            self.in_when = True
            self.put(f"when {r.choice(['UP', '!UP', 'N > 3', 'N == 5', 'N == 5 || UP'])} {{")
            self.block(r.randint(1, 3))
            if r.random() < 0.6:
                self.put("} else {")
                self.block(r.randint(1, 2))
            self.put("}")
            self.in_when = False
        elif self.depth > 3 or kind < 0.35:
            self.declare() if r.random() < 0.6 else self.assign()
        elif kind < 0.62:
            self.assign()
        elif kind < 0.76:
            self.put(f"if {self.expr('bool')} {{")
            self.block(r.randint(1, 3))
            if r.random() < 0.5:
                self.put("} else {")
                self.block(r.randint(1, 2))
            self.put("}")
        elif kind < 0.82:
            type = r.choice(["int", "u8"])
            self.put(f"switch {self.expr(type, 1)} {{")
            for case in r.sample([["0"], ["1", "2"], ["3 ..= 9"], ["10 ..< 100"]], r.randint(1, 3)):
                self.put(f"case {', '.join(case)}:")
                self.block(r.randint(1, 2))
                if self.number % 4 < 2 and r.random() < 0.2: # the prover does not know it together with `defer`
                    self.put("\tfallthrough")
            self.put("case:")
            self.block(1)
            self.put("}")
        elif kind < 0.92 and self.looping:
            self.loop()
        elif kind < 0.95 and self.loops:
            self.put(f"if {self.expr('bool', 1)} {{")
            self.put("\t" + r.choice(["break", "continue"]))
            self.put("}")
        elif kind < 0.98:
            place = self.place("int")
            if place and not self.loops and self.number % 4 >= 2:
                late = f"defer {place} = {self.expr('int', 1)}"
                self.put(f"when ODIN_ENDIAN == .Little {{ {late} }}" if r.random() < 0.3 else late)
        else:
            self.put(f"if {self.expr('bool', 1)} {{")
            self.put(f"\treturn {self.expr('int', 1)}")
            self.put("}")

    def loop(self):
        r = self.rng
        name = self.name("at")
        self.loops += 1
        over = [(n, t[-t[::-1].index("]"):]) for s in self.scopes for (n, t, w) in s if t.lstrip("^")[0] == "[" and w]
        over += [(f"{n}.list", "Pair") for n in self.known("Nest", True)]
        if over and r.random() < 0.5:
            array, type = r.choice(over)
            by_address = r.random() < 0.4
            self.put(f"for {'&' if by_address else ''}{name} in {array} {{")
            self.put(f"\t_ = {name}")
            self.block(r.randint(1, 3), [(name, type, by_address)])
        elif r.random() < 0.3:
            type = r.choice(list(SETS))
            self.put(f"{r.choice(['', '#reverse '])}for {name} in ({self.expr(type, 1)}) {{")
            self.put(f"\t_ = {name}")
            self.block(r.randint(1, 3), [(name, "int", False)])
        elif r.random() < 0.6:
            self.put(f"for {name} in {r.randrange(3)} {r.choice(['..<', '..='])} {r.randint(3, 5)} {{")
            self.put(f"\t_ = {name}")
            self.block(r.randint(1, 3), [(name, "int", False)])
        else:
            self.put(f"for {name} := {r.randrange(6)}; {name} > 0; {name} -= {r.randint(1, 2)} {{")
            self.block(r.randint(1, 3), [(name, "int", False)])
        self.put("}")
        self.loops -= 1

    def make(self):
        self.scopes[0] = [("a", "int", False), ("b", "u8", False), ("c", "i16", False), ("d", "f32", False),
                          ("p", "^int", False), ("shared", "int", True), ("table", "[4]int", True), ("pair", "Pair", True),
                          ("few", "Few", True), ("many", "Many", True)]
        if self.number % 2 == 0:
            self.put(f"nest := Nest{{list = {{{{{self.expr('int', 1)}, 2}}, {{3, 4}}, {{5, 6}}}}}}")
            self.put("_ = nest")
            self.scopes[0].append(("nest", "Nest", True))
        if self.number % 3 == 0:
            self.put(f"row := [4]int{{1, 2, 3, {self.expr('int', 1)}}}")
            self.put(f"shelf := Shelf{{left = row[{self.rng.randrange(3)}:]}}")
            self.put("_ = shelf")
            self.scopes[0] += [("row", "[4]int", True), ("shelf", "Shelf", True)]
        for _ in range(self.rng.randint(1, 4) if self.noting else self.rng.randint(3, 9)):
            self.statement()
            if self.noting and self.rng.random() < 0.4:
                self.put(f"@{self.number}_{self.notes}({self.expr('int', 1)})")
                self.notes += 1
        # The result depends on everything that is left, so a write that the prover forgets shows. Not with `~`, which the prover knows too little about.
        left = self.known("int", True) + self.parts("int") + [f"int({n})" for t in ("u8", "i16") for n in self.known(t, True)]
        self.put(f"return {' + '.join([self.expr('int')] + left)}")
        self.lines[:0] = [f"\tno_{type}: {type}" for type in sorted(self.zeros)]
        self.args = [self.constant(t) for t in ("int", "u8", "i16")] + [self.rng.choice(["0.5", "-3", "0", "10.25"])]
        self.constants = [str(self.rng.randrange(8)), self.rng.choice(["true", "false"])] if self.made else []
        return self

    def head(self):
        return f"fn{self.number} :: proc({'$N: int, ' if self.made else ''}a: int, b: u8, c: i16, d: f32, p: ^int{', $UP: bool' if self.made else ''}) -> int {{"

    def call(self, args, pointer="&own"):
        return f"fn{self.number}({', '.join(self.constants[:1] + args + [pointer] + self.constants[1:])})"

    def every_way(self):
        """Never run. The compiler looks only at the branches of a `when` that some call takes."""
        if not self.made:
            return ""
        calls = "".join(f"\t_ = fn{self.number}({n}, 0, 0, 0, 0, &own, {up})\n" for n in (0, 5) for up in ("true", "false"))
        return f"ways{self.number} :: proc() {{\n\town: int\n{calls}}}\n\n"


HEADER = """package fuzz

import "base:intrinsics"
import "core:fmt"

Pair :: struct {
	x, y: int,
}

Nest :: struct {
	inner: Pair,
	list:  [3]Pair,
	cells: [4]int,
}

Shelf :: struct {
	left:  []int,
	cells: [4]int,
}

// wraps: made up
set_ends :: proc(s: ^Shelf, by: int) {
	left := &s.left
	left[0] = by
	left[len(left) - 1] -= by
}

// ensures: forall i in 0..<4: cells[i] == by
set_all :: proc(cells: ^[4]int, by: int) {
	// invariant: forall i in 0..<index: cells[i] == by
	for &cell in cells {
		cell = by
	}
}

// wraps: made up
mix :: proc(p, q: ^int, by: int) {
	p^ = q^ - by
	if by > 3 {
		q^ = by
	}
}

// ensures: p^ == by && q^ == old(q^)
mix_often :: proc(p, q: ^int, by: int) {
	for _ in 0 ..< 3 {
		p^ = by
	}
}

trade :: proc(p, q: ^Pair, by: int) {
	p^, q^ = q^, p^
	q.y = by
}

// wraps: made up
fill :: proc(xs: []int, by: int) {
	xs[0] += by
	xs[len(xs) - 1] = by
}

// requires: len(xs) == 2
// ensures: xs[0] == by && xs[1] == old(xs[0])
shift_often :: proc(xs: []int, by: int) {
	xs[1] = xs[0]
	for _ in 0 ..< 3 {
		xs[0] = by
	}
}

below :: proc(n, limit: int) -> (int, bool) {
	return limit - 1 if n >= limit else n, n < limit
}

Few :: bit_set[0 ..< 8]
Many :: bit_set[-3 ..= 36]

few: Few
many: Many
shared: int
table: [4]int
pair: Pair

"""


START = "shared = 11\n\ttable = {1, 2, 3, 4}\n\tpair = {5, 6}\n\tfew = {1, 6}\n\tmany = {-3, 20}\n\town := 9"


def package(makers, results, claim):
    """Each procedure, and one that calls it and says what comes out."""
    out = [HEADER]
    for m in makers:
        out.append("// wraps: made up\n" + m.head() + "\n" + "\n".join(m.lines) + "\n}\n\n" + m.every_way())
        # What every other one gets is only in its contract, where the prover cannot work it out as it reads.
        hidden = m.number % 2 == 1
        call = m.call(list("abcd") if hidden else m.args)
        if claim is not None and m.number in results:
            out.append(f"// ensures: result == {results[m.number] + claim}\n")
        if hidden:
            out.append("// requires: " + " && ".join(f"{n} == {v}" for n, v in zip("abcd", m.args)) + "\n")
        out.append(f"// wraps: made up\ng{m.number} :: proc({'a: int, b: u8, c: i16, d: f32' if hidden else ''}) -> int {{\n\t{START}\n\treturn {call}\n}}\n\n")
    calls = "\n".join(f'\tfmt.println({m.number}, g{m.number}({", ".join(m.args) if m.number % 2 == 1 else ""}))' for m in makers)
    out.append("main :: proc() {\n" + calls + "\n}\n")
    return "".join(out)


NOTING = """note :: proc(id: string, value: int) {
	fmt.println("note", id, value)
}

"""
ASKING = """// requires: value %s seen
ask :: proc(value, seen: int) {}

"""


def package_of_callers(makers, seen, op):
    """The same procedures without a contract. Each number they hand over is noted, or compared with `seen`."""
    def hand_over(found):
        id = found[1]
        if seen is None:
            return f'note("{id}", '
        return f"ask(seen={seen[id]}, value=" if id in seen else "_ = ("
    header = re.sub(r"// requires:.*\n// ensures:.*\n(?=shift_often)", "", HEADER) # only `ask` asks for anything
    out = [header, NOTING if seen is None else ASKING % op]
    for m in makers:
        lines = re.sub(r"@(\d+_\d+)\(", hand_over, "\n".join(m.lines))
        if m.number % 2 == 0: # nothing depends on what it is given
            own = [f"{n}: {t} = {v}" for n, t, v in zip("abcd", ("int", "u8", "i16", "f32"), m.args)]
            lines = f"\t{START}\n\tp := &own\n\t" + "\n\t".join(own) + "\n\t_, _, _, _, _ = a, b, c, d, p\n" + lines
        out.append(f"{m.head()}\n{lines}\n}}\n\n{m.every_way()}")
        out.append(f"g{m.number} :: proc() -> int {{\n\t{START}\n\treturn {m.call(m.args)}\n}}\n\n")
    calls = "\n".join(f'\tfmt.println("run", {m.number})\n\t_ = g{m.number}()' for m in makers)
    out.append("main :: proc() {\n" + calls + "\n}\n")
    return "".join(out)


def write(folder, text):
    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, "fuzz.odin"), "w") as f:
        f.write(text)


def prove(folder, how="-prove:all"):
    env = dict(os.environ, LINT_ARGS=how)
    return subprocess.Popen([os.path.join(ROOT, "lint.sh"), folder], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)


def run(folder):
    ran = subprocess.run(["odin", "run", folder, f"-out:{folder}.bin"], capture_output=True, text=True)
    if ran.returncode != 0:
        sys.exit("the made-up program does not run:\n" + ran.stderr[:3000] + ran.stdout[-300:])
    return ran.stdout


def callers(seed, count):
    rng = random.Random(seed)
    makers, names = [], []
    for number in range(count):
        makers.append(Maker(rng, number, names[-3:], noting=True).make())
        if number % 3 != 0:
            names.append(makers[-1])
    base = os.path.join(ROOT, "build", "fuzz", f"callers{seed}")
    write(base + "/run", package_of_callers(makers, None, None))
    seen, running = {}, ""
    for line in run(base + "/run").split("\n"):
        words = line.split()
        if words[:1] == ["run"]:
            running = words[1]
        elif words[:1] == ["note"] and words[1].split("_")[0] == running:
            seen.setdefault(words[1], words[2])
    proofs = {}
    for name, op in (("same", "=="), ("other", "!=")):
        write(f"{base}/{name}", package_of_callers(makers, seen, op))
        proofs[name] = prove(f"{base}/{name}", "-prove")
    wrong = 0
    counts = []
    for name, proof in proofs.items():
        text = proof.communicate()[0]
        count = re.search(r"without a contract: ((\d+) shown, .* not decided)", text)
        if not count:
            sys.exit(f"no answer about {name}:\n" + text[-1500:])
        counts.append(f"{name}: {count[1]}")
        if name == "other" and count[2] != "0":
            wrong += int(count[2])
            print(f"FALSE: {count[2]} shown, which -prove:all lists for {base}/{name}")
        with open(f"{base}/{name}/fuzz.odin") as f:
            source = f.read().split("\n")
        for line in text.split("\n") if name == "same" else []:
            # Another way to the call than that of the run may be a broken one.
            here = re.search(r"`ask` needs .* which does not hold here", line)
            further = re.search(r":(\d+):\d+: .*`ask` needs .* on line \d+ in `fn(\d+)` when called from here", line)
            if here or further and any(l.startswith(f"g{further[2]} ::") for l in source[int(further[1]) - 9:int(further[1])]):
                wrong += 1
                print(f"FALSE: {line}")
    print(f"seed {seed}, callers:", "; ".join(counts) + f"; {wrong} false")
    sys.exit(1 if wrong else 0)


def main():
    seed = int(sys.argv[1]) if len(sys.argv) > 1 else 1
    count = int(sys.argv[2]) if len(sys.argv) > 2 else 60
    if sys.argv[3:] == ["callers"]:
        callers(seed, count)
    rng = random.Random(seed)
    makers, names = [], []
    for number in range(count):
        m = Maker(rng, number, names[-3:]).make()
        makers.append(m)
        if number % 3 != 0:
            names.append(makers[-1])
    base = os.path.join(ROOT, "build", "fuzz", str(seed))
    write(base + "/run", package(makers, {}, None))
    ran = subprocess.run(["odin", "run", base + "/run", f"-out:{base}/run.bin"], capture_output=True, text=True)
    if ran.returncode != 0:
        sys.exit("the made-up program does not run:\n" + ran.stderr[:3000] + ran.stdout[-300:])
    results = {int(n): int(v) for n, v in (line.split() for line in ran.stdout.split("\n") if line)}
    if len(results) != count:
        sys.exit("not every procedure gave a result")
    runs = {}
    for claim, name in ((0, "right"), (1, "wrong")):
        write(f"{base}/{name}", package(makers, results, claim))
        runs[name] = prove(f"{base}/{name}")
    said = {name: run.communicate()[0] for name, run in runs.items()}
    tally = {"proved": 0, "broken": 0, "undecided": 0, "lost in a loop": 0, "overlapping": 0, "roughly known": 0, "refuted": 0, "not understood": 0, "false proofs": 0}
    undecided = []
    for name, text in said.items():
        for number in range(count):
            lines = [l for l in text.split("\n") if re.search(rf": g{number}: ", l)]
            if not lines:
                sys.exit(f"no answer about g{number} in {name}:\n" + text[-1500:])
            proved = ": proved" in lines[0]
            if name == "wrong":
                if proved:
                    tally["false proofs"] += 1
                    print(f"FALSE PROOF: {base}/wrong: g{number} is said to give {results[number] + 1}, but gives {results[number]}")
            elif proved:
                tally["proved"] += 1
            elif "not understood" in lines[0]:
                tally["not understood"] += 1
                print("  ", lines[0].split(": ", 2)[-1][:170])
            elif any("can overlap" in l for l in lines):
                tally["overlapping"] += 1
            elif any("SOLVER" in l for l in lines):
                tally["broken"] += 1
                print("  broken:", lines[0].split("/")[-1][:260])
            elif any("decide" in l for l in lines):
                tally["undecided"] += 1
                undecided.append(f"g{number}")
            elif number % 3 == 0:
                tally["lost in a loop"] += 1
            elif any(re.search(ROUGH, "\n".join(m.lines)) for m in makers[max(0, number - 9):number + 1]):
                tally["roughly known"] += 1
            else:
                tally["refuted"] += 1
                print(f"  refuted: {lines[0].split('/')[-1][:220]}")
    print(f"seed {seed}:", ", ".join(f"{v} {k}" for k, v in tally.items()), "(undecided:", *undecided, ")")
    sys.exit(1 if tally["false proofs"] else 0)


main()
