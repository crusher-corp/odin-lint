/*
Part of `leak`: a variable from before a loop that gets new memory on any turn, and loses what it got on the turn before.

	best := strings.clone("")
	for w in words {
		if len(w) > len(best) {best = strings.to_upper(w)}
	}

The flow engine sees the same line allocate twice and cannot tell this from a loop that fills the variable once. So
this part looks at what the loop says. It is quiet when

- the variable is used in the loop for anything but looking at it: it may be freed or handed on there,
- something behind the assignment can leave the loop,
- a condition around the assignment compares the variable with a constant, as in `if name == ""`, reads a variable that
  is set beside the assignment, as in `if !found`, or names a text, as in `if key == "title"`,
- the assignment is in a `switch`, which picks each of its cases once as a rule.
*/
package odin_lint

import "core:odin/ast"

@(private = "file")
Turn_Mention :: struct {
	entity: i32,
	at:     int,
	looks:  bool, // neither frees the memory nor keeps it
}

@(private = "file")
Turn_Gift :: struct {
	entity:  i32,
	target:  ^ast.Expr,
	line:    int,
	loop:    ^ast.Node,
	body:    ^ast.Stmt, // of the loop
	ifs:     []^ast.If_Stmt, // between the loop and the assignment
	release: string,
}

@(private = "file")
Turn_Walk :: struct {
	c:        ^Check,
	survey:   ^Leak_Survey,
	above:    [dynamic]^ast.Node, // the way down to the node being visited
	mentions: [dynamic]Turn_Mention,
	sets:     [dynamic]Turn_Mention, // assignments and declarations; `looks` is set for a declaration
	gifts:    [dynamic]Turn_Gift,
}

leak_next_turn :: proc(c: ^Check, survey: ^Leak_Survey, lit: ^ast.Proc_Lit) {
	walk := Turn_Walk {
		c      = c,
		survey = survey,
	}
	visitor := ast.Visitor{visit_turns, &walk}
	ast.walk(&visitor, lit.body)
	for gift in walk.gifts {
		if !lost_next_turn(&walk, gift) {
			continue
		}
		name := text_of(c, gift.target)
		report(
			c,
			gift.target.pos,
			"`%s` is set again here on a later turn of the loop on line %d, and the memory it got on the turn before is lost; free the old one with `%s%s)`",
			name,
			gift.loop.pos.line,
			gift.release,
			name,
		)
	}
}

// --- what the loops do with their variables ---

@(private = "file")
visit_turns :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	walk := (^Turn_Walk)(v.data)
	if node == nil {
		pop(&walk.above)
		return nil
	}
	#partial switch n in node.derived {
	case ^ast.Proc_Lit:
		return nil
	case ^ast.Value_Decl:
		for name in n.names {
			append(
				&walk.sets,
				Turn_Mention{entity_at(walk.c, name.pos.offset), name.pos.offset, true},
			)
		}
	case ^ast.Assign_Stmt:
		for target in n.lhs {
			if ident, ok := ast.unparen_expr(target).derived.(^ast.Ident); ok {
				at := ident.pos.offset
				append(&walk.sets, Turn_Mention{entity_at(walk.c, at), at, false})
			}
		}
		note_gift(walk, n)
	case ^ast.Ident:
		at := n.pos.offset
		append(&walk.mentions, Turn_Mention{entity_at(walk.c, at), at, only_looks(walk, n)})
	}
	append(&walk.above, node)
	return v
}

// Whether the place where a variable is named leaves its memory with it.
@(private = "file")
only_looks :: proc(walk: ^Turn_Walk, ident: ^ast.Ident) -> bool {
	child: ^ast.Node = ident
	#reverse for above in walk.above {
		#partial switch n in above.derived {
		case ^ast.Paren_Expr, ^ast.Comp_Lit, ^ast.Field_Value:
		case ^ast.Binary_Expr:
			return true
		case ^ast.Index_Expr:
			return n.expr == child
		case ^ast.Range_Stmt:
			return n.expr == child
		case ^ast.Assign_Stmt:
			for target in n.lhs {
				if target == child {
					return true
				}
			}
			return false
		case ^ast.Call_Expr:
			callee, known := callee_of(walk.c, n)
			return(
				known &&
				(callee.pkg == "fmt" || callee.pkg == "strings" || callee.called == "len") \
			)
		case:
			return false
		}
		child = above
	}
	return false
}

// `name = call()` in a loop, where the call allocates.
@(private = "file")
note_gift :: proc(walk: ^Turn_Walk, n: ^ast.Assign_Stmt) {
	if n.op.kind != .Eq || len(n.lhs) != 1 || len(n.rhs) != 1 {
		return
	}
	target := ast.unparen_expr(n.lhs[0])
	if _, is_ident := target.derived.(^ast.Ident); !is_ident {
		return
	}
	_, release, ok := leak_made(walk.c, walk.survey, n.rhs[0])
	if !ok {
		return
	}
	gift := Turn_Gift {
		entity  = entity_at(walk.c, target.pos.offset),
		target  = target,
		release = release,
	}
	if e, known := entity(walk.c, gift.entity); !known || e.pkg != "" {
		return
	}
	ifs: [dynamic]^ast.If_Stmt
	search: #reverse for above in walk.above {
		#partial switch a in above.derived {
		case ^ast.Case_Clause, ^ast.Defer_Stmt, ^ast.When_Stmt:
			return
		case ^ast.If_Stmt:
			append(&ifs, a)
		case ^ast.For_Stmt:
			gift.loop, gift.body = a, a.body
			break search
		case ^ast.Range_Stmt:
			gift.loop, gift.body = a, a.body
			break search
		}
	}
	if gift.loop != nil {
		gift.ifs = ifs[:]
		append(&walk.gifts, gift)
	}
}

// --- what is lost ---

@(private = "file")
lost_next_turn :: proc(walk: ^Turn_Walk, gift: Turn_Gift) -> bool {
	start, end := gift.loop.pos.offset, gift.loop.end.offset
	for mention in walk.mentions {
		if mention.entity == gift.entity &&
		   start <= mention.at &&
		   mention.at < end &&
		   !mention.looks {
			return false
		}
	}
	for set in walk.sets {
		if set.entity == gift.entity && start <= set.at && set.at < end && set.looks {
			return false // declared in the loop: a new variable on each turn
		}
	}
	for branch in gift.ifs {
		if picks_once(walk, gift, branch) {
			return false
		}
	}
	return !can_leave(walk.c, gift.body, gift.target.pos.offset)
}

// Whether the condition may hold on one turn only, so that nothing is there to be lost.
@(private = "file")
picks_once :: proc(walk: ^Turn_Walk, gift: Turn_Gift, branch: ^ast.If_Stmt) -> bool {
	Search :: struct {
		walk:   ^Turn_Walk,
		gift:   Turn_Gift,
		branch: ^ast.If_Stmt,
		found:  bool,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		s := (^Search)(v.data)
		if node == nil || s.found {
			return nil
		}
		#partial switch n in node.derived {
		case ^ast.Basic_Lit:
			s.found = n.tok.kind == .String || n.tok.kind == .Rune
		case ^ast.Ident:
			entity := entity_at(s.walk.c, n.pos.offset)
			if entity == s.gift.entity {
				break
			}
			for set in s.walk.sets {
				s.found ||=
					set.entity == entity &&
					s.branch.body.pos.offset <= set.at &&
					set.at < s.branch.end.offset
			}
		case ^ast.Binary_Expr:
			if n.op.kind == .Cmp_And || n.op.kind == .Cmp_Or {
				break
			}
			left, right :=
				names_entity(s.walk, n.left, s.gift.entity),
				names_entity(s.walk, n.right, s.gift.entity)
			s.found = (left && !varies(s.walk.c, n.right)) || (right && !varies(s.walk.c, n.left))
		}
		return v
	}
	search := Search{walk, gift, branch, false}
	visitor := ast.Visitor{visit, &search}
	ast.walk(&visitor, branch.cond)
	return search.found
}

@(private = "file")
names_entity :: proc(walk: ^Turn_Walk, expr: ^ast.Expr, wanted: i32) -> bool {
	for mention in walk.mentions {
		if mention.entity == wanted &&
		   expr.pos.offset <= mention.at &&
		   mention.at < expr.end.offset {
			return true
		}
	}
	return false
}
