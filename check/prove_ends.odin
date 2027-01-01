package odin_lint

import "core:fmt"
import "core:odin/ast"
import "core:odin/tokenizer"

/*
That a loop ends. It does if some whole number is at least 0 whenever a turn starts and smaller after every turn: it
cannot go down forever.

The author names that number with `// decreases: EXPRESSION`, where an invariant would stand. Without one `-prove:all`
looks for it in the condition: `for i < n` may count down `n - i`. Nothing that a guess says is taken as given, since a
wrong one would make everything after it provable. A failed guess is no finding either: of the loops it could not show to
end in real code, none was endless.
*/

// A loop for which no number was named, and what came of looking for one.
Ending :: struct {
	c:    ^Check,
	pos:  tokenizer.Pos,
	ways: int, // numbers that may count down
	sure: bool, // no turn leads to another one
}

// A number that may count down. Without `more` it is the turns that are left of a `for in`.
Countdown :: struct {
	more, less: ^ast.Expr,
	either:     bool, // it is the distance between the two
	clause:     Clause,
	start:      string, // its value when the turn starts
}

MOST_COUNTDOWNS :: 4

// Called when it is known that there is another turn, and before anything of it has run.
start_countdown :: proc(p: ^Prover, loop: ^Turning) {
	loop.ending = -1
	if p.state.dead || p.refused != "" {
		return
	}
	named := len(loop.named) > 0
	if p.calling != nil || !named && !p.all.guess_ends {
		return
	}
	loop.countdowns = countdowns_of(p, loop)
	if loop.kind == .While && !named {
		loop.ending = len(p.endings)
		append(&p.endings, Ending{c = p.c, pos = loop.node.pos, ways = len(loop.countdowns)})
	}
	for &way, i in loop.countdowns {
		way.start = name_term(p, "Int", countdown_term(p, loop, way), "left")
		if p.refused != "" {
			return
		}
		switch {
		case named:
			ask(p, question(p, .Contract, way.clause.pos, fmt.aprintf("`decreases: %s` may be below 0 when a turn starts", way.clause.text)), fmt.aprintf("(<= 0 %s)", way.start))
		case loop.kind == .While:
			ask(p, {kind = .Ends, loop = loop.ending, way = i}, fmt.aprintf("(<= 0 %s)", way.start))
		}
	}
}

// Called when the turn is over, and only if a run can get that far.
finish_countdown :: proc(p: ^Prover, loop: ^Turning) {
	if p.refused != "" || p.calling != nil {
		return
	}
	if p.state.dead {
		if loop.ending >= 0 {
			p.endings[loop.ending].sure = true
		}
		return
	}
	for way, i in loop.countdowns {
		now := countdown_term(p, loop, way)
		if len(loop.named) > 0 {
			ask(p, question(p, .Contract, way.clause.pos, fmt.aprintf("`decreases: %s` may not go down in a turn of the loop", way.clause.text)), fmt.aprintf("(< %s %s)", now, way.start))
			continue
		}
		if loop.kind != .While {
			// The end of a `for in` is read at every turn, but seldom moves.
			if loop_end(p, loop) == loop.end {
				return
			}
			loop.ending = len(p.endings)
			append(&p.endings, Ending{c = p.c, pos = loop.node.pos, ways = 1})
		}
		ask(p, {kind = .Ends, loop = loop.ending, way = i}, fmt.aprintf("(< %s %s)", now, way.start))
	}
}

@(private = "file")
countdowns_of :: proc(p: ^Prover, loop: ^Turning) -> []Countdown {
	list: [dynamic]Countdown
	if len(loop.named) > 0 {
		for clause in loop.named {
			append(&list, Countdown{clause = clause})
		}
		return list[:]
	}
	switch loop.kind {
	case .Slice, .Text: // taken once
	case .Range, .Elements:
		loop.end = loop_end(p, loop)
		if loop.end != "" {
			append(&list, Countdown{})
		}
	case .While:
		for e in parts_of(loop.cond, proc(n: ^ast.Node) -> ^ast.Expr {
			binary, ok := n.derived.(^ast.Binary_Expr)
			return ok ? binary : nil
		}) {
			n := e.derived.(^ast.Binary_Expr)
			if len(list) == MOST_COUNTDOWNS || !is_known_here(p, n.left) || !is_known_here(p, n.right) {
				continue
			}
			#partial switch n.op.kind {
			case .Lt, .Lt_Eq:
				append(&list, Countdown{more = n.right, less = n.left})
			case .Gt, .Gt_Eq:
				append(&list, Countdown{more = n.left, less = n.right})
			case .Not_Eq:
				append(&list, Countdown{more = n.left, less = n.right, either = true})
			case:
				continue
			}
			if !is_whole_type(quiet_val(p, n.left).type) || !is_whole_type(quiet_val(p, n.right).type) {
				pop(&list)
			}
		}
	}
	return list[:]
}

// Where a `for in` stops, as far as its body can move it. "" if it cannot.
@(private = "file")
loop_end :: proc(p: ^Prover, loop: ^Turning) -> string {
	if loop.kind == .Range {
		return loop.high_expr == nil || loop.backwards ? "" : quiet_val(p, loop.high_expr).term
	}
	return loop.over.type.kind == .Array || loop.length != "" ? "" : over_length(p, loop)
}

@(private = "file")
countdown_term :: proc(p: ^Prover, loop: ^Turning, way: Countdown) -> string {
	if way.clause.spec != nil {
		names := len(p.names)
		name_position(p, loop)
		defer resize(&p.names, names)
		return clause_number(p, way.clause)
	}
	if way.more == nil {
		return fmt.aprintf("(- %s %s)", loop_end(p, loop), position(p, loop))
	}
	a, b := quiet_val(p, way.more).term, quiet_val(p, way.less).term
	if way.either {
		return fmt.aprintf("(ite (<= %s %s) (- %s %s) (- %s %s))", b, a, a, b, b, a)
	}
	return fmt.aprintf("(- %s %s)", a, b)
}

// Places of the loops of this procedure that were not shown to end, each once.
open_endings :: proc(p: ^Prover) -> []Ending {
	open: [dynamic]Ending
	next: for ending, at in p.endings {
		if ending.sure {
			continue
		}
		failed: bit_set[0 ..< MOST_COUNTDOWNS]
		for q in p.questions {
			if q.kind == .Ends && q.loop == at && q.answer != .Proved {
				failed += {q.way}
			}
		}
		if card(failed) < ending.ways {
			continue
		}
		for old in open {
			if old.c == ending.c && old.pos.offset == ending.pos.offset {
				continue next
			}
		}
		append(&open, ending)
	}
	return open[:]
}
