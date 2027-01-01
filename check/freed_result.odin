/*
freed: a named result that was freed and is still returned.

`if !ok {free(res)}` and then `return`, or an `or_return` that runs `defer if err != nil {free(res)}`: the caller gets a
pointer that looks good. One that frees what it was given, whatever the error says, frees it twice. `return nil, err`
and setting the result to nil are both right. Results that the `return` lists are checked in rule_freed.odin.
*/
package odin_lint

// At the exit, after the deferred statements.
freed_result :: proc(f: ^Flow, exit: int) {
	if len(f.returning) > 0 {
		return
	}
	for name in result_names(f) {
		place := place_of(f.c, name) or_continue
		fact := f.state.facts[place] or_continue
		if fact.kind != int(Freed_Fact.Freed) {
			continue
		}
		report(
			f.c,
			pos_at(f.c, fact.at),
			"the result `%s` is freed here and still returned on line %d; set it to nil",
			text_of(f.c, name),
			line_of(f.c, exit),
		)
	}
}
