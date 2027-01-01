/*
Every file of a package seen as one, for a rule that follows what the files share.

Offsets tell places in a file apart, so each file is moved behind the one before it. Its syntax tree and what the
compiler says about its names move along, and a rule written for one file works as it is. `report` and `line_of` turn
an offset back into a place in its own file.
*/
package odin_lint

import "core:fmt"
import "core:odin/ast"
import "core:os"
import "core:strings"
import tf "core:odin/tool-format"

Part :: struct {
	using c: ^Check,
	base:    int, // where the file starts in the joined text
}

// Joins files of one folder. Their trees and offsets are changed: no rule can look at the files on their own after this.
join_files :: proc(files: []^Check) -> ^Check {
	assert(len(files) > 0)
	if len(files) == 1 {
		return files[0]
	}
	joined := new(Check)
	joined.sem = files[0].sem
	joined.exported = new(tf.Exported_File)
	joined.exported.file = -1
	joined.file = new(ast.File)
	joined.file.pkg_name = files[0].file.pkg_name
	joined.file.fullpath = files[0].file.fullpath

	parts := make([]Part, len(files))
	procs: [dynamic]Proc
	uses, definitions, inactive: [dynamic]i32
	text: strings.Builder
	for c, i in files {
		// A node reached twice moves once: a base lies past every offset the file had.
		base := max(strings.builder_len(text), len(c.file.src)) + 1
		assert(base + len(c.file.src) < int(max(i32)))
		for strings.builder_len(text) < base {
			strings.write_byte(&text, '\n')
		}
		strings.write_string(&text, c.file.src)
		parts[i] = {c, base}
		move_tree(c.file, base)
		append_moved(&uses, c.exported.uses, base, 2)
		append_moved(&definitions, c.exported.definitions, base, 2)
		append_moved(&inactive, c.exported.inactive, base, 1)
		for name in c.diverging {
			joined.diverging[name] = true
		}
		for p in c.procs {
			append(&procs, Proc{p.name, p.lit, p.at < 0 ? -1 : p.at + base, p.test})
		}
		append(&joined.file.decls, ..c.file.decls[:])
		append(&joined.file.imports, ..c.file.imports[:])
	}
	joined.exported.uses = uses[:]
	joined.exported.definitions = definitions[:]
	joined.exported.inactive = inactive[:]
	joined.file.src = strings.to_string(text)
	joined.procs = procs[:]
	joined.parts = parts
	return joined
}

// Adds `base` to every `step`th number, the first included. The others are entities.
@(private = "file")
append_moved :: proc(to: ^[dynamic]i32, from: []i32, base, step: int) {
	for number, i in from {
		append(to, i % step == 0 ? number + i32(base) : number)
	}
}

@(private = "file")
move_tree :: proc(file: ^ast.File, base: int) {
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		base := (^int)(v.data)^
		if node != nil && node.pos.offset < base {
			node.pos.offset += base
			node.end.offset += base
		}
		return v
	}
	base := base
	v := ast.Visitor{visit, &base}
	for decl in file.decls {
		ast.walk(&v, decl)
	}
}

// The file that holds `offset`. A Check of one file is its own only part.
part_at :: proc(c: ^Check, offset: int) -> Part {
	#reverse for part in c.parts {
		if part.base <= offset {
			return part
		}
	}
	return {c, 0}
}

// Where the declaration of `e` is for this Check, if it is in one of its files.
declared_at :: proc(c: ^Check, e: ^tf.Entity) -> (offset: int, ok: bool) {
	for part in c.parts {
		if part.exported.file == e.file {
			return int(e.offset) + part.base, true
		}
	}
	return int(e.offset), c.exported.file == e.file
}

// "line 12", or "line 12 of worker.odin" when that is not the file `from` is in.
line_named :: proc(c: ^Check, offset, from: int) -> string {
	there := part_at(c, offset)
	if there.base == part_at(c, from).base {
		return fmt.aprintf("line %d", line_of(c, offset))
	}
	return fmt.aprintf("line %d of %s", line_of(c, offset), os.base(there.file.fullpath))
}
