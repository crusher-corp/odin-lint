package odin_lint

import "core:fmt"
import "core:odin/ast"
import "core:strings"

/*
What a procedure requires is asked of every caller with a contract, as a part of the proof of that caller. This is about
the callers without one. They are run in the same way, but nothing is asked about them except whether what they hand
over is what the callee requires:

	shown        it holds at the call, whatever the caller is given
	broken       it can hold in no run that gets to the call, or in none that gets there by a way that the caller
	             itself tells apart: a branch of an `if` or a `switch`, the first or the last turn of a loop
	not decided  anything else. Mostly it depends on what the caller is given, and then its own callers are looked at,
	             with the caller run in place of the call

Only what is broken is a finding. `-prove:all` lists all of it, and for what depends on the parameters of the caller it
looks for the `requires` that would show it.

Nobody proves that such a caller is free of other mistakes, so here arithmetic wraps around, a float that does not fit
gives any number, and only where the program would stop may the rest rely on a check: an index out of range, nil, a
division by zero or a failed assert. What does not hold at one call is not relied on after it either.

When the prover does not understand the caller it takes each call by itself, with any value in every variable. That
still finds `f(-1)`.
*/

Calling :: struct {
	of:       ^Caller,
	alone:    ^ast.Call_Expr, // only this call, not the procedure around it
	only:     map[Need_Key]bool, // demands in procedures that are run in place of a call. Without it: those of the caller
	single:   bool, // only the demand `key` of the caller
	key:      Need_Key,
	given:    []Clause, // taken as required by the caller
	structs:  bool, // the caller is given structs that keep their invariants
	probing:  bool, // look for ways on which a demand never holds
	answers:  []Answer, // of the demands, when `probing`
	// Filled while the caller is run.
	demands:  [dynamic]Need,
	branches: [dynamic]Branch,
}

Need_Key :: struct {
	call:   ^ast.Call_Expr,
	clause: int, // of `requires`, or below 0 for a pointer that may not be nil
}

// One requirement at one call.
Need :: struct {
	key:    Need_Key,
	callee: ^PProc,
	what:   string,
	q:      Question,
	pc:     string,
	goal:   string,
	names:  []PName, // the parameters of the callee
	chain:  []^PProc, // what is run in place of calls around it
}

// A way through the caller, and the demands that it may lead to.
Branch :: struct {
	pc:   string,
	what: string,
	from: int,
	to:   int,
}

NO_END :: max(int)
MOST_BRANCHES :: 8 // that are looked at for one demand, the nearest first

Verdict :: enum {
	Shown,
	Broken,
	Open,
}

// How one requirement at one call came out.
Outcome :: struct {
	demand:  Need,
	verdict: Verdict,
	text:    string, // what is wrong
	why:     string, // the prover does not understand the caller
	advice:  string, // what to write above it
}

Caller :: struct {
	info:     ^PProc,
	sites:    [dynamic]^ast.Call_Expr, // calls to procedures with requirements
	through:  [dynamic]Passage, // calls to procedures without a contract
	outcomes: [dynamic]Outcome,
}

Passage :: struct {
	call: ^ast.Call_Expr,
	to:   ^PProc,
}

Callers :: struct {
	all:  ^Prove,
	list: [dynamic]^Caller,
	of:   map[^PProc]^Caller,
	lits: map[^ast.Proc_Lit]bool, // procedures with a name
}

Caller_Count :: [Verdict]int

// Looks at all callers without a contract. What is broken is reported, or listed with the rest if `everything` is.
check_callers :: proc(all: ^Prove, everything: bool) {
	demanding := false
	for info in all.order {
		demanding ||= is_demanding(info)
	}
	if !demanding {
		return
	}
	w := Callers{all = all}
	collect_callers(&w)
	look_at_sites(&w)
	beyond := look_further(&w)
	count: Caller_Count
	if everything {
		advise(&w)
		for caller in w.list {
			print_caller(caller, &count)
		}
		for o in beyond {
			fmt.printfln("%s:%d: %s", o.demand.q.c.file.fullpath, o.demand.q.pos.line, o.text)
		}
		fmt.printfln("calls from code without a contract: %d shown, %d broken, %d not decided; %d broken further away", count[.Shown], count[.Broken], count[.Open], len(beyond))
		return
	}
	for caller in w.list {
		for call in caller.sites {
			count[verdict_of(caller, call)] += 1
		}
		for o in caller.outcomes {
			if o.verdict == .Broken {
				report(o.demand.q.c, o.demand.q.pos, "%s", o.text)
			}
		}
	}
	for o in beyond {
		report(o.demand.q.c, o.demand.q.pos, "%s", o.text)
	}
	if count != {} {
		fmt.eprintfln("odin-lint: calls from code without a contract: %d shown, %d broken, %d not decided (-prove:all lists them)", count[.Shown], count[.Broken], count[.Open])
	}
}

is_demanding :: proc(info: ^PProc) -> bool {
	return info.marked && len(info.requires) > 0
}

// Finding the callers.

@(private = "file")
Call_Search :: struct {
	w:      ^Callers,
	caller: ^Caller,
	c:      ^Check,
	nested: [dynamic]^ast.Proc_Lit, // without a name
}

@(private = "file")
collect_callers :: proc(w: ^Callers) {
	for info in w.all.order {
		w.lits[info.lit] = true
	}
	for info in w.all.order {
		if !info.marked {
			add_caller(w, info, info.lit.body)
		} else {
			add_nameless(w, info.c, info.lit.body)
		}
	}
	for &c in w.all.checks {
		for decl in c.file.decls {
			if value, ok := decl.derived.(^ast.Value_Decl); ok && value.is_mutable && !is_inactive(&c, value) {
				lit := new(ast.Proc_Lit)
				lit.pos = value.pos
				info := new_clone(PProc{name = "a package variable", entity = -1, c = &c, lit = lit})
				info.refused = "is no procedure"
				add_caller(w, info, value)
			}
		}
	}
}

@(private = "file")
add_caller :: proc(w: ^Callers, info: ^PProc, body: ^ast.Node) {
	caller := new_clone(Caller{info = info})
	k := Call_Search{w = w, caller = caller, c = info.c}
	search(&k, body)
	append(&w.list, caller)
	w.of[info] = caller
}

// The procedures without a name in one that is proved by itself.
@(private = "file")
add_nameless :: proc(w: ^Callers, c: ^Check, body: ^ast.Node) {
	k := Call_Search{w = w, c = c}
	search(&k, body)
}

@(private = "file")
search :: proc(k: ^Call_Search, body: ^ast.Node) {
	visit := ast.Visitor{visit_calls, k}
	ast.walk(&visit, body)
	for lit in k.nested {
		if lit.body != nil {
			add_caller(k.w, nameless_proc(k.w.all, k.c, lit), lit.body)
		}
	}
}

@(private = "file")
visit_calls :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	k := (^Call_Search)(v.data)
	if node == nil || is_inactive(k.c, node) {
		return nil
	}
	#partial switch n in node.derived {
	case ^ast.Proc_Lit:
		if !k.w.lits[n] {
			append(&k.nested, n)
		}
		return nil
	case ^ast.Call_Expr:
		if k.caller == nil {
			break
		}
		callee, ok := callee_of(k.c, n)
		info := ok ? k.w.all.procs[callee.entity] : nil
		if info == nil {
			break
		}
		if is_demanding(info) {
			append(&k.caller.sites, n)
		} else if !info.marked {
			append(&k.caller.through, Passage{n, info})
		}
	}
	return v
}

// Asking.

// Takes note of a requirement at a call and asks it. Gives the goal back: what the callee ensures holds only with it.
demand :: proc(p: ^Prover, info: ^PProc, clause: int, goal, what: string, c: ^Check, call: ^ast.Call_Expr) {
	k := p.calling
	if p.spec || p.quiet || p.refused != "" || p.state.dead {
		return
	}
	key := Need_Key{call, clause}
	if k.only == nil ? len(p.inlined) > 0 || k.single && k.key != key : len(p.inlined) == 0 || !k.only[key] {
		return
	}
	d := Need{key = key, callee = info, what = what, pc = p.state.pc, goal = goal}
	inner := p.c
	p.c = c
	d.q = question(p, .Demand, call.pos, "")
	p.c = inner
	if len(p.inlined) > 0 {
		d.q.text = fmt.aprintf(" on line %d in `%s`", call.pos.line, p.inlined[len(p.inlined) - 1].name)
	}
	d.q.loop = len(k.demands)
	d.q.known = known_values(p)
	d.names = make([]PName, len(p.names))
	copy(d.names, p.names[:])
	chain := make([]^PProc, len(p.inlined))
	for inlined, i in p.inlined {
		chain[i] = inlined.info
	}
	d.chain = chain
	append(&k.demands, d)
	if !k.probing {
		ask(p, d.q, goal)
	}
}

// The arguments that are known without asking the solver.
@(private = "file")
known_values :: proc(p: ^Prover) -> string {
	b := strings.builder_make()
	for n in p.names {
		if n.entity == -1 && n.val.whole {
			fmt.sbprintf(&b, "%s%s = %d", strings.builder_len(b) == 0 ? "" : ", ", n.name, n.val.value)
		}
	}
	return strings.to_string(b)
}

// Whether the code that is being run does without the checks that stop a program.
is_unchecked :: proc(p: ^Prover) -> bool {
	known, seen := p.all.unchecked[p.c]
	if !seen {
		src := p.c.file.src
		known = strings.contains(src, "#no_bounds_check") || strings.contains(src, "#no_type_assert")
		p.all.unchecked[p.c] = known
	}
	return known
}

// Notes that the caller tells the runs apart that are here now.
note_branch :: proc(p: ^Prover, cond, format: string, args: ..any) {
	if p.calling != nil && len(p.inlined) == 0 && !p.state.dead && p.refused == "" && cond != "true" && cond != "false" {
		append(&p.calling.branches, Branch{p.state.pc, fmt.aprintf(format, ..args), len(p.calling.demands), NO_END})
	}
}

// The same for one turn of a loop that has just been run.
note_turn :: proc(p: ^Prover, pc, which: string, line, from: int) {
	append(&p.calling.branches, Branch{pc, fmt.aprintf("in the %s turn of the loop on line %d", which, line), from, len(p.calling.demands)})
}

// Asks whether there are runs in which the open demands hold, at all and by each way that leads to them.
probe :: proc(p: ^Prover) {
	k := p.calling
	for d, i in k.demands {
		if i >= len(k.answers) || k.answers[i] == .Proved {
			continue
		}
		p.names = {}
		append(&p.names, ..d.names)
		q := Question{kind = .Probe, c = d.q.c, pos = d.q.pos, loop = i, known = d.q.known}
		ask(p, q, fmt.aprintf("(and %s %s)", d.pc, d.goal))
		left := MOST_BRANCHES
		#reverse for b, j in k.branches {
			if i < b.from || i >= b.to || b.pc == d.pc {
				continue
			}
			if left == 0 {
				break
			}
			left -= 1
			for goal, part in ([]string{
				fmt.aprintf("(and %s (not %s))", b.pc, d.pc),
				fmt.aprintf("(and %s %s %s)", b.pc, d.pc, d.goal),
				fmt.aprintf("(and %s %s (not %s))", b.pc, d.pc, d.goal),
			}) {
				q.way = 1 + 3 * j + part
				ask(p, q, goal)
			}
		}
	}
}

// Runs one call alone. What the variables hold is not known.
run_alone :: proc(p: ^Prover, call: ^ast.Call_Expr) {
	visit := ast.Visitor {
		visit = proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
			p := (^Prover)(v.data)
			if node == nil {
				return nil
			}
			if ident, ok := node.derived.(^ast.Ident); ok {
				any_value(p, ident)
			}
			return v
		},
		data = p,
	}
	ast.walk(&visit, call)
	p.frame = new(PFrame)
	p.frame.info = p.info
	p.old = copy_pstate(p.state)
	eval_all(p, call)
}

@(private = "file")
any_value :: proc(p: ^Prover, ident: ^ast.Ident) {
	index := entity_at(p.c, ident.pos.offset)
	e, ok := entity(p.c, index)
	if !ok || e.kind != .Variable || is_global(p, index) || index in p.state.vars {
		return
	}
	if index in p.all.parts || index in p.all.aliases {
		refuse_proof(p, ident, "the prover cannot follow the address in `%s`", ident.name)
		return
	}
	type := ptype_of(p.types, entity_type(p.c, index))
	if p.all.boxed[index] {
		object := unknown_term(p, "Int", ident.name)
		fact(p, fmt.aprintf("(and (< 0 %s) (< %s %s))", object, object, p.state.next))
		p.state.vars[index] = {term = object, type = type}
		return
	}
	p.state.vars[index] = unknown_val(p, type, ident.name)
}

// Reading the answers.

@(private = "file")
Look :: struct {
	outcomes: []Outcome, // of the demands, in their order
	why:      string, // nothing can be said
}

/*
Runs the callers as asked and sorts out what comes back. Those with a demand that is not shown are run once more, to see
whether it can hold at all.
*/
@(private = "file")
look :: proc(all: ^Prove, callings: []Calling) -> []Look {
	looks := make([]Look, len(callings))
	jobs: [dynamic]Job
	for calling in callings {
		append(&jobs, Job{info = calling.of.info, at = len(jobs), guessing = true, calling = calling})
	}
	provers := run_jobs(all, jobs[:])
	again: [dynamic]Job
	places: [dynamic]int
	for p, i in provers {
		looks[i].why = why_nothing(p)
		if looks[i].why != "" {
			continue
		}
		looks[i].outcomes = first_outcomes(p)
		open := false
		for o in looks[i].outcomes {
			open ||= o.verdict != .Shown
		}
		if open && !callings[i].single && !callings[i].structs {
			calling := callings[i]
			calling.probing = true
			calling.answers = make([]Answer, len(p.calling.demands))
			for q in p.questions {
				if q.kind == .Demand {
					calling.answers[q.loop] = q.answer
				}
			}
			append(&places, i)
			append(&again, Job{info = p.info, at = len(again), dropped = p.dropped, calling = calling})
		}
	}
	for p, n in run_jobs(all, again[:]) {
		if why_nothing(p) == "" {
			find_broken(p, looks[places[n]].outcomes)
		}
	}
	return looks
}

@(private = "file")
why_nothing :: proc(p: ^Prover) -> string {
	if p.refused != "" {
		return fmt.aprintf("line %d: %s", p.refused_pos.line, p.refused)
	}
	if p.complaint != "" {
		return fmt.aprintf("the solver did not understand odin-lint, which is a bug in it: %s", p.complaint)
	}
	for q in p.questions {
		if q.kind == .Ground && q.answer != .Proved || q.kind == .Contract && q.answer != .Proved || q.kind == .Sane && q.answer == .Proved {
			return fmt.aprintf("line %d: %s", q.pos.line, q.text)
		}
	}
	return ""
}

@(private = "file")
first_outcomes :: proc(p: ^Prover) -> []Outcome {
	outcomes := make([]Outcome, len(p.calling.demands))
	for d, i in p.calling.demands {
		outcomes[i] = {demand = d, verdict = .Shown}
	}
	for q in p.questions {
		if q.kind != .Demand || q.answer == .Proved {
			continue
		}
		o := &outcomes[q.loop]
		o.verdict = .Open
		o.demand.q.example = q.answer == .Refuted ? q.example : q.known
	}
	return outcomes
}

@(private = "file")
find_broken :: proc(p: ^Prover, outcomes: []Outcome) {
	answers: map[[2]int]^Question
	for &q in p.questions {
		if q.kind == .Probe {
			answers[{q.loop, q.way}] = &q
		}
	}
	for &o, i in outcomes {
		never := answers[{i, 0}] or_continue
		if never.answer == .Proved {
			o.verdict = .Broken
			o.text = broken_text(o.demand, len(o.demand.chain) > 0 ? "when called from here" : "here", o.demand.q.example)
			continue
		}
		#reverse for b, j in p.calling.branches {
			away := answers[{i, 1 + 3 * j}] or_continue
			holds, fails := answers[{i, 2 + 3 * j}], answers[{i, 3 + 3 * j}]
			if away.answer == .Proved && holds.answer == .Proved && fails.answer == .Refuted {
				o.verdict = .Broken
				o.text = broken_text(o.demand, b.what, fails.example)
				break
			}
		}
	}
}

@(private = "file")
broken_text :: proc(d: Need, when_, example: string) -> string {
	return fmt.aprintf("%s, which does not hold%s %s%s%s", d.what, d.q.text, when_, example == "" ? "" : ", for example with ", example)
}

// The calls with requirements.

@(private = "file")
look_at_sites :: proc(w: ^Callers) {
	callings: [dynamic]Calling
	for caller in w.list {
		if len(caller.sites) > 0 {
			append(&callings, Calling{of = caller})
		}
	}
	alone: [dynamic]Calling
	whys: [dynamic]string
	for l, i in look(w.all, callings[:]) {
		caller := callings[i].of
		if l.why == "" {
			append(&caller.outcomes, ..l.outcomes)
			continue
		}
		for call in caller.sites {
			append(&alone, Calling{of = caller, alone = call})
			append(&whys, l.why)
		}
	}
	for l, i in look(w.all, alone[:]) {
		caller := alone[i].of
		for &o in l.outcomes {
			o.why = whys[i]
			append(&caller.outcomes, o)
		}
		if l.why != "" {
			call := alone[i].alone
			callee, _ := callee_of(caller.info.c, call)
			info := w.all.procs[callee.entity]
			q := Question{c = caller.info.c, pos = call.pos}
			append(&caller.outcomes, Outcome{demand = {key = {call, 0}, callee = info, q = q}, verdict = .Open, why = whys[i]})
		}
	}
}

// What is open may be broken by the callers of the caller. Only that is given back.
@(private = "file")
look_further :: proc(w: ^Callers) -> []Outcome {
	wanted: map[^Caller]map[Need_Key]bool
	for caller in w.list {
		keys: [dynamic]Need_Key
		for o in caller.outcomes {
			if o.verdict == .Open && o.why == "" && o.demand.key.clause >= 0 {
				append(&keys, o.demand.key)
			}
		}
		if len(keys) > 0 {
			spread(w, caller, keys[:], &wanted)
		}
	}
	callings: [dynamic]Calling
	for caller in w.list {
		if keys, ok := wanted[caller]; ok {
			append(&callings, Calling{of = caller, only = keys})
		}
	}
	alone: [dynamic]Calling
	found: [dynamic]Outcome
	for l, i in look(w.all, callings[:]) {
		if l.why == "" {
			keep_broken(callings[i].of, l.outcomes, &found)
			continue
		}
		for passage in callings[i].of.through {
			to := w.of[passage.to] or_continue
			if to in wanted || has_open(to) {
				append(&alone, Calling{of = callings[i].of, alone = passage.call, only = callings[i].only})
			}
		}
	}
	for l, i in look(w.all, alone[:]) {
		keep_broken(alone[i].of, l.outcomes, &found)
	}
	return without_echoes(found[:])
}

@(private = "file")
has_open :: proc(caller: ^Caller) -> bool {
	for o in caller.outcomes {
		if o.verdict == .Open && o.why == "" && o.demand.key.clause >= 0 {
			return true
		}
	}
	return false
}

// Notes the demands at all procedures that lead to `caller`, as far as calls are run in place.
@(private = "file")
spread :: proc(w: ^Callers, caller: ^Caller, keys: []Need_Key, wanted: ^map[^Caller]map[Need_Key]bool) {
	seen: map[^Caller]bool
	seen[caller] = true
	edge := make([]^Caller, 1)
	edge[0] = caller
	for _ in 0 ..< MOST_INLINED {
		next: [dynamic]^Caller
		for other in w.list {
			if seen[other] {
				continue
			}
			leads := false
			for passage in other.through {
				for to in edge {
					leads ||= passage.to == to.info
				}
			}
			if !leads {
				continue
			}
			seen[other] = true
			append(&next, other)
			if other not_in wanted {
				wanted[other] = {}
			}
			set := &wanted[other]
			for key in keys {
				set[key] = true
			}
		}
		edge = next[:]
	}
}

@(private = "file")
keep_broken :: proc(caller: ^Caller, outcomes: []Outcome, found: ^[dynamic]Outcome) {
	for o in outcomes {
		if o.verdict == .Broken {
			n := o
			chain := make([]^PProc, len(o.demand.chain) + 1)
			chain[0] = caller.info
			copy(chain[1:], o.demand.chain)
			n.demand.chain = chain
			append(found, n)
		}
	}
}

// Leaves out what one of the procedures on the way breaks by itself.
@(private = "file")
without_echoes :: proc(found: []Outcome) -> []Outcome {
	kept: [dynamic]Outcome
	next: for o in found {
		for other in found {
			if other.demand.key == o.demand.key {
				for info in o.demand.chain[1:] {
					if other.demand.chain[0] == info {
						continue next
					}
				}
			}
		}
		append(&kept, o)
	}
	return kept[:]
}

// The list.

// The worst that came of the requirements at a call. One that no run gets to has none.
@(private = "file")
verdict_of :: proc(caller: ^Caller, call: ^ast.Call_Expr) -> Verdict {
	worst := Verdict.Shown
	for o in caller.outcomes {
		if o.demand.key.call != call || o.verdict == .Shown || o.demand.key.clause < 0 && o.verdict == .Open {
			continue
		}
		if o.verdict == .Broken {
			return .Broken
		}
		worst = .Open
	}
	return worst
}

@(private = "file")
print_caller :: proc(caller: ^Caller, count: ^Caller_Count) {
	for call in caller.sites {
		verdict := verdict_of(caller, call)
		count[verdict] += 1
		callee, _ := callee_of(caller.info.c, call)
		where_ := fmt.aprintf("%s:%d: %s calls `%s`", caller.info.c.file.fullpath, call.pos.line, caller.info.name, callee.name)
		if verdict == .Shown {
			reached := false
			for o in caller.outcomes {
				reached ||= o.demand.key.call == call
			}
			fmt.printfln("%s: shown%s", where_, reached ? "" : ", as no run gets there")
			continue
		}
		said: map[string]bool
		for o in caller.outcomes {
			if o.demand.key.call != call || o.verdict == .Shown || o.demand.key.clause < 0 && o.verdict == .Open {
				continue
			}
			text := open_text(o)
			if !said[text] {
				said[text] = true
				fmt.printfln("%s: %s", where_, text)
			}
		}
	}
}

@(private = "file")
open_text :: proc(o: Outcome) -> string {
	if o.verdict == .Broken {
		return fmt.aprintf("broken: %s", o.text)
	}
	b := strings.builder_make()
	strings.write_string(&b, "not decided")
	if o.demand.what != "" {
		fmt.sbprintf(&b, ": %s", o.demand.what)
	}
	if o.why != "" {
		fmt.sbprintf(&b, ", and the prover does not understand the caller: %s", o.why)
		return strings.to_string(b)
	}
	if o.demand.q.example != "" {
		fmt.sbprintf(&b, ", which would be wrong with %s", o.demand.q.example)
	}
	strings.write_string(&b, o.advice == "" ? ". No `requires` was found that would show it" : fmt.aprintf(". This above it would show it: %s", o.advice))
	return strings.to_string(b)
}

// The comment that a caller lacks.

@(private = "file")
Advice :: struct {
	outcome: ^Outcome,
	texts:   []string, // the best first
	tries:   int, // where they start in the list of questions
	structs: int, // where the question is whether the invariants of its structs are enough, -1 for none
}

@(private = "file")
advise :: proc(w: ^Callers) {
	tries: [dynamic]Calling
	advices: [dynamic]Advice
	for caller in w.list {
		structs := -1
		for &o in caller.outcomes {
			if o.verdict != .Open || o.why != "" || o.demand.key.clause < 0 {
				continue
			}
			if structs < 0 && len(caller.info.requires) > 0 {
				structs = len(tries)
				append(&tries, Calling{of = caller, structs = true})
			}
			a := Advice{outcome = &o, texts = conditions_for(caller, o.demand), tries = len(tries), structs = structs}
			for text in a.texts {
				clause, problem := make_clause(caller.info.c, caller.info.lit.pos.line, text)
				given := make([]Clause, problem == nil ? 1 : 0)
				if problem == nil {
					given[0] = clause
				}
				append(&tries, Calling{of = caller, single = true, key = o.demand.key, given = given})
			}
			append(&advices, a)
		}
	}
	looks := look(w.all, tries[:])
	for a in advices {
		if a.structs >= 0 && shows(looks[a.structs], a.outcome.demand.key) {
			a.outcome.advice = "// prove"
			continue
		}
		for text, i in a.texts {
			if len(tries[a.tries + i].given) > 0 && shows(looks[a.tries + i], a.outcome.demand.key) {
				a.outcome.advice = fmt.aprintf("// requires: %s", text)
				break
			}
		}
	}
}

@(private = "file")
shows :: proc(l: Look, key: Need_Key) -> bool {
	if l.why != "" {
		return false
	}
	seen := false
	for o in l.outcomes {
		if o.demand.key == key {
			if o.verdict != .Shown {
				return false
			}
			seen = true
		}
	}
	return seen
}

MOST_EXPANDED :: 4

/*
Conditions on the parameters of the caller that may give what the callee requires: its own condition with the arguments
put in, and with the variables in those replaced by what they were made from. Around it go the conditions and the loops
around the call. Each is tried before it is offered, so a wrong one here does no harm.
*/
@(private = "file")
conditions_for :: proc(caller: ^Caller, d: Need) -> []string {
	info := caller.info
	text := d.callee.requires[d.key.clause].text
	args: map[string]string
	for param, i in d.callee.params {
		if param.variadic {
			continue
		}
		arg := argument_of(d.callee, d.key.call, i)
		if arg != nil {
			args[param.name] = text_of(info.c, arg)
		} else if param.default != nil {
			args[param.name] = text_of(d.callee.c, param.default)
		}
	}
	g := Guards{c = info.c, at = d.key.call.pos.offset}
	collect_locals(&g, info.lit.body)
	for param in info.params {
		delete_key(&g.locals, param.name)
	}
	collect_guards(&g, info.lit.body)
	text = put_in(text, args)
	all, loops := strings.builder_make(), strings.builder_make()
	for guard in g.list {
		strings.write_string(&all, guard.text)
		if guard.loop {
			strings.write_string(&loops, guard.text)
		}
	}
	found: [dynamic]string
	next: for around in ([]string{strings.to_string(all), strings.to_string(loops), ""}) {
		whole := strings.concatenate({around, text})
		for _ in 0 ..< MOST_EXPANDED {
			whole = put_in(whole, g.locals)
		}
		for old in found {
			if old == whole {
				continue next
			}
		}
		append(&found, whole)
	}
	return found[:]
}

// The text with names replaced. Not those of fields, and not in quotes.
@(private = "file")
put_in :: proc(text: string, by: map[string]string) -> string {
	b := strings.builder_make()
	quote: byte
	for i := 0; i < len(text); {
		if quote != 0 || !is_letter(text[i]) {
			if quote != 0 && text[i] == quote {
				quote = 0
			} else if quote == 0 && (text[i] == '"' || text[i] == '\'' || text[i] == '`') {
				quote = text[i]
			}
			strings.write_byte(&b, text[i])
			i += 1
			continue
		}
		end := i
		for end < len(text) && is_letter(text[end]) {
			end += 1
		}
		word := text[i:end]
		value, known := by[word]
		field := i > 0 && text[i - 1] == '.' && !(i > 1 && text[i - 2] == '.')
		switch {
		case !known || field:
			strings.write_string(&b, word)
		case value != "" && value[0] == '&' && end < len(text) && text[end] == '.':
			strings.write_string(&b, value[1:])
		case is_simple(value):
			strings.write_string(&b, value)
		case:
			fmt.sbprintf(&b, "(%s)", value)
		}
		i = end
	}
	return strings.to_string(b)
}

// Whether a value needs no parentheses wherever it is put.
@(private = "file")
is_simple :: proc(s: string) -> bool {
	depth := 0
	for i in 0 ..< len(s) {
		switch s[i] {
		case '(', '[':
			if i == 0 {
				return false
			}
			depth += 1
		case ')', ']':
			depth -= 1
		case '.':
		case:
			if depth == 0 && !is_letter(s[i]) {
				return false
			}
		}
	}
	return true
}

@(private = "file")
Guard :: struct {
	text: string,
	loop: bool,
}

@(private = "file")
Guards :: struct {
	c:      ^Check,
	at:     int, // the offset of the call
	list:   [dynamic]Guard, // the outermost first
	locals: map[string]string, // variables and what they start as
}

@(private = "file")
collect_locals :: proc(g: ^Guards, body: ^ast.Node) {
	visit := ast.Visitor {
		visit = proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
			g := (^Guards)(v.data)
			if node == nil {
				return nil
			}
			#partial switch n in node.derived {
			case ^ast.Proc_Lit:
				return nil
			case ^ast.Value_Decl:
				if n.is_mutable && len(n.names) == len(n.values) {
					for name, i in n.names {
						text := text_of(g.c, name)
						g.locals[text] = text in g.locals ? text : text_of(g.c, n.values[i])
					}
				}
			}
			return v
		},
		data = g,
	}
	ast.walk(&visit, body)
}

@(private = "file")
is_around :: proc(g: ^Guards, n: ^ast.Node) -> bool {
	return n != nil && n.pos.offset <= g.at && g.at < n.end.offset
}

@(private = "file")
add_guard :: proc(g: ^Guards, holds: bool, cond: ^ast.Expr) {
	text := text_of(g.c, cond)
	append(&g.list, Guard{text = holds ? fmt.aprintf("%s ==> ", text) : fmt.aprintf("!(%s) ==> ", text)})
}

// Follows the statements down to the call.
@(private = "file")
collect_guards :: proc(g: ^Guards, stmt: ^ast.Stmt) {
	if stmt == nil {
		return
	}
	#partial switch n in stmt.derived {
	case ^ast.Block_Stmt:
		for s in n.stmts {
			if is_around(g, s) {
				collect_guards(g, s)
				return
			}
			if early, ok := s.derived.(^ast.If_Stmt); ok && early.else_stmt == nil && leaves(early.body) {
				add_guard(g, false, early.cond)
			}
		}
	case ^ast.If_Stmt:
		if is_around(g, n.body) {
			add_guard(g, true, n.cond)
			collect_guards(g, n.body)
		} else if is_around(g, n.else_stmt) {
			add_guard(g, false, n.cond)
			collect_guards(g, n.else_stmt)
		}
	case ^ast.Range_Stmt:
		if is_around(g, n.body) {
			add_range(g, n)
			collect_guards(g, n.body)
		}
	case ^ast.For_Stmt:
		if is_around(g, n.body) {
			add_counter(g, n)
			collect_guards(g, n.body)
		}
	}
}

@(private = "file")
leaves :: proc(body: ^ast.Stmt) -> bool {
	block, ok := body.derived.(^ast.Block_Stmt)
	if !ok || len(block.stmts) == 0 {
		return false
	}
	#partial switch _ in block.stmts[len(block.stmts) - 1].derived {
	case ^ast.Return_Stmt, ^ast.Branch_Stmt:
		return true
	}
	return false
}

@(private = "file")
add_range :: proc(g: ^Guards, n: ^ast.Range_Stmt) {
	first := len(n.vals) > 0 && n.vals[0] != nil ? text_of(g.c, n.vals[0]) : "_"
	if range, ok := ast.unparen_expr(n.expr).derived.(^ast.Binary_Expr); ok {
		if first != "_" {
			upto := range.op.kind == .Range_Half ? "..<" : "..="
			append(&g.list, Guard{fmt.aprintf("forall %s in %s%s%s: ", first, text_of(g.c, range.left), upto, text_of(g.c, range.right)), true})
		}
		return
	}
	over := text_of(g.c, n.expr)
	index := len(n.vals) > 1 && n.vals[1] != nil ? text_of(g.c, n.vals[1]) : "_"
	if index == "_" {
		index = "at"
	}
	first = strings.trim_prefix(first, "&")
	g.locals[first] = fmt.aprintf("%s[%s]", over, index)
	append(&g.list, Guard{fmt.aprintf("forall %s in 0..<len(%s): ", index, over), true})
}

// `for i := low; i < high; i += 1`
@(private = "file")
add_counter :: proc(g: ^Guards, n: ^ast.For_Stmt) {
	if n.init == nil || n.cond == nil {
		return
	}
	init, is_decl := n.init.derived.(^ast.Value_Decl)
	cond, is_compare := n.cond.derived.(^ast.Binary_Expr)
	if !is_decl || !is_compare || len(init.names) != 1 || len(init.values) != 1 || cond.op.kind != .Lt && cond.op.kind != .Lt_Eq {
		return
	}
	name := text_of(g.c, init.names[0])
	if text_of(g.c, cond.left) != name {
		return
	}
	delete_key(&g.locals, name)
	upto := cond.op.kind == .Lt ? "..<" : "..="
	append(&g.list, Guard{fmt.aprintf("forall %s in %s%s%s: ", name, text_of(g.c, init.values[0]), upto, text_of(g.c, cond.right)), true})
}
