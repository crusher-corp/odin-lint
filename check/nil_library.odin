/*
Results of other packages, for the rule `nil`. The compiler says of a procedure of `core:` where it is and no more, so
its file is read for a `return nil` (rule_ignored.odin), and this follows a result that one procedure of a package hands
on from another: `thread.create` is `return _create(...)`, and `_create` is in the file of the system.

Handed on is `return f(...)`, and `if p == nil {return}` after `p = f(...)` when `p` is what returns. The other
procedure is looked for in the files of that folder that are built for this system.
*/
package odin_lint

import "core:odin/ast"
import "core:odin/parser"
import "core:os"
import "core:path/filepath"
import "core:strings"

// `return f(...)` can be handed on from one to the next this often.
@(private = "file")
MAX_HANDS :: 8

@(private = "file")
Folder :: struct {
	paths: []string, // of the files whose name fits this system
	texts: []string,
}

@(private = "file")
folders: map[string]Folder

// Why the procedure at this place in this file can return nil, "" when this does not know. `called` is how to call it.
library_nil :: proc(path: string, offset: int, called: string, hands := 0) -> string {
	declared := declarations_of(path).at[offset]
	if declared.can_be_nil && (hands == 0 || !declared.when_asked) { 	// what was asked for on the way is not known here
		return strings.concatenate({"`", called, "` has a `return nil`"})
	}
	if hands == MAX_HANDS {
		return ""
	}
	for name in declared.hands_on {
		if cause := named_nil(path, name, hands + 1); cause != "" {
			return strings.concatenate({"`", called, "` hands on what can be nil: ", cause})
		}
	}
	return ""
}

// The same for a procedure that the file at `path` calls by its bare name. With more than one of that name, as with a
// `when`, all of them have to.
@(private = "file")
named_nil :: proc(path, name: string, hands: int) -> (cause: string) {
	here := declarations_of(path)
	if name in here.named {
		for offset in here.named[name] {
			cause = library_nil(path, offset, name, hands)
			if cause == "" {
				return
			}
		}
		return
	}
	folder := folder_of(filepath.dir(path))
	for text, i in folder.texts {
		if !strings.contains(text, name) { 	// most files, and parsing is what costs
			continue
		}
		there := declarations_of(folder.paths[i])
		if !there.built {
			continue
		}
		for offset in there.named[name] {
			cause = library_nil(folder.paths[i], offset, name, hands)
			if cause == "" {
				return
			}
		}
	}
	return
}

@(private = "file")
folder_of :: proc(dir: string) -> Folder {
	if old, has := folders[dir]; has {
		return old
	}
	paths, texts: [dynamic]string
	files, err := os.read_all_directory_by_path(dir, context.allocator)
	if err == nil {
		for file in files {
			if !strings.has_suffix(file.name, ".odin") || !is_for_system(file.name) {
				continue
			}
			src := os.read_entire_file(file.fullpath, context.allocator) or_continue
			append(&paths, file.fullpath)
			append(&texts, string(src))
		}
	}
	folder := Folder{paths[:], texts[:]}
	folders[dir] = folder
	return folder
}

// What the end of a file's name says: `_linux`, `_amd64` or `_linux_amd64`, as the compiler reads it.
@(private = "file")
is_for_system :: proc(name: string) -> bool {
	stem := strings.trim_suffix(name, ".odin")
	if strings.has_prefix(stem, ".") || strings.has_suffix(stem, "_test") {
		return false
	}
	at := strings.last_index_byte(stem, '_')
	if at < 0 {
		return true
	}
	last, rest := stem[at + 1:], stem[:at]
	before := rest[strings.last_index_byte(rest, '_') + 1:]
	return is_for_part(last) && (!is_part(last) || is_for_part(before))
}

@(private = "file")
is_part :: proc(word: string) -> bool {
	system, _ := parser.get_build_os_from_string(word)
	return system != .Unknown || parser.get_build_arch_from_string(word) != .Unknown
}

@(private = "file")
is_for_part :: proc(word: string) -> bool {
	system, _ := parser.get_build_os_from_string(word)
	arch := parser.get_build_arch_from_string(word)
	return (system == .Unknown || system == ODIN_OS) && (arch == .Unknown || arch == ODIN_ARCH)
}

// The procedures of the package whose nil this one returns as its first result.
handed_on :: proc(lit: ^ast.Proc_Lit) -> []string {
	Search :: struct {
		result: string, // the name of the first result, "" when it has none
		from:   map[string]string, // the procedure that a variable was last set from
		params: map[string]bool, // `return make(n)` calls the parameter `make`, if there is one
		found:  [dynamic]string,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		s := (^Search)(v.data)
		#partial switch n in node.derived { 	// only these set or return something
		case ^ast.Proc_Lit:
			return nil
		case ^ast.Assign_Stmt:
			set_from(&s.from, n.lhs, n.rhs)
		case ^ast.Value_Decl:
			set_from(&s.from, n.names, n.values)
		case ^ast.If_Stmt:
			if n.init != nil {
				ast.walk(v, n.init)
			}
			if name, ok := nil_way_out(n, s.result); ok && s.from[name] != "" && s.from[name] not_in s.params {
				append(&s.found, s.from[name])
			}
		case ^ast.Return_Stmt:
			if len(n.results) > 0 {
				if name := called_by_name(n.results[0]); name != "" && name not_in s.params {
					append(&s.found, name)
				}
			}
		}
		return v
	}
	s: Search
	if names := lit.type.results.list[0].names; len(names) > 0 {
		if ident, ok := names[0].derived.(^ast.Ident); ok {
			s.result = ident.name
		}
	}
	if lit.type.params != nil {
		for field in lit.type.params.list {
			for name in field.names {
				if ident, ok := name.derived.(^ast.Ident); ok {
					s.params[ident.name] = true
				}
			}
		}
	}
	v := ast.Visitor{visit, &s}
	ast.walk(&v, lit.body)
	return s.found[:]
}

@(private = "file")
set_from :: proc(from: ^map[string]string, to, values: []^ast.Expr) {
	for target, i in to {
		ident := target.derived.(^ast.Ident) or_continue
		from[ident.name] = i < len(values) ? called_by_name(values[i]) : ""
	}
}

// "f" for `f(...)`, "" for everything else, a procedure of another package too.
@(private = "file")
called_by_name :: proc(value: ^ast.Expr) -> string {
	if value == nil {
		return ""
	}
	call := ast.unparen_expr(value).derived.(^ast.Call_Expr) or_else nil
	if call == nil {
		return ""
	}
	ident := call.expr.derived.(^ast.Ident) or_else nil
	return ident == nil ? "" : ident.name
}

// `if p == nil {return p}`, or with a bare `return` when `p` is the result.
@(private = "file")
nil_way_out :: proc(branch: ^ast.If_Stmt, result: string) -> (name: string, ok: bool) {
	test := ast.unparen_expr(branch.cond).derived.(^ast.Binary_Expr) or_return
	if test.op.kind != .Cmp_Eq || !is_nil_literal(test.right) {
		return
	}
	name = (test.left.derived.(^ast.Ident) or_return).name
	block := branch.body.derived.(^ast.Block_Stmt) or_return
	for stmt in block.stmts {
		leave := stmt.derived.(^ast.Return_Stmt) or_continue
		if len(leave.results) == 0 {
			return name, name == result
		}
		back := ast.unparen_expr(leave.results[0]).derived.(^ast.Ident) or_return
		return name, back.name == name
	}
	return
}
