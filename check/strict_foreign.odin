package odin_lint

import "core:odin/ast"
import tf "core:odin/tool-format"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

// The types of the packages that strict mode does not check. The compiler's export gives the type of a value from such a
// package as a bare name, `Error`, and says what it is made of only when the checked code names the type itself. Without
// this the name is unknown, or worse: it is taken for a type of the checked code that has the same name. So the
// declarations are read from the source of those packages.
Foreign :: struct {
	dirs:     map[string]map[string]bool, // a name in the type of something foreign to the folders of those somethings
	reached:  map[string]Reached, // a folder to all that it imports, itself included
	packages: map[string]Foreign_Package,
	sources:  Explain, // finds and reads the files
	root:     string, // of the toolchain
}

Reached :: struct {
	dirs:     []string,
	complete: bool, // false when an import could not be found
}

Foreign_Package :: struct {
	types:    map[string][dynamic]Foreign_Type,
	imports:  []string,
	complete: bool,
}

Foreign_Type :: struct {
	expr:      ^ast.Expr,
	dir, file: string,
}

// Notes which names the types of foreign entities use. A value of a foreign type comes from one of those, or from
// `context`, or from a field or an element of such a value, which is an entity as well.
collect_foreign :: proc(f: ^Foreign, sem: ^tf.Semantics, checks: []Check, collections: map[string]string) {
	f.sources = explain("", collections)
	f.root = toolchain_of(sem.files)
	if f.root != "" {
		for name in ([]string{"base", "core", "vendor"}) {
			f.sources.collections[name] = join_path(f.root, name)
		}
	}
	checked: map[int]bool
	for c in checks {
		checked[c.exported.file] = true
	}
	for e in sem.entities {
		if e.file < 0 || e.type < 0 || checked[e.file] {
			continue
		}
		dir := filepath.dir(sem.files[e.file])
		names_in(f, sem.types[e.type], dir)
		if e.kind == .Type {
			names_in(f, e.name, dir)
		}
	}
	names_in(f, "Context Type_Info", join_path(f.sources.collections["base"], "runtime"))
}

// The export lists only the files of what the program uses, which need not be the runtime. A folder that only happens to
// be called `core` has no runtime beside it.
@(private = "file")
toolchain_of :: proc(files: []string) -> string {
	for file in files {
		for name in ([]string{"/base/", "/core/", "/vendor/"}) {
			at := strings.index(file, name)
			if at >= 0 && os.is_dir(join_path(file[:at], "base/runtime")) {
				return file[:at]
			}
		}
	}
	return ""
}

@(private = "file")
names_in :: proc(f: ^Foreign, text, dir: string) {
	is_letter :: proc(c: u8) -> bool {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_', 0x80 ..= 0xff:
			return true
		}
		return false
	}
	for at := 0; at < len(text); {
		if !is_letter(text[at]) {
			at += 1
			continue
		}
		start := at
		for at < len(text) && is_letter(text[at]) {
			at += 1
		}
		name := text[start:at]
		if name not_in f.dirs {
			f.dirs[name] = {}
		}
		(&f.dirs[name])[dir] = true
	}
}

// What the foreign types called `name` are, the worst of all that the value could be of, and how many packages
// declare one. That is 0 when nothing foreign uses the name. Every package that can be reached is looked at, not only the
// one that the value comes from: a type can be passed on without being named there.
foreign_kind :: proc(f: ^Foreign, name: string) -> (kind: Kind, packages: int) {
	kind = .Plain
	counted: map[string]bool
	is_basic := is_plain_name(name) || slice.contains(REFERENCE_NAMES, name)
	for from in f.dirs[name] {
		// Odin's own packages use the basic names for what they are.
		if is_basic && is_below(from, f.root) {
			continue
		}
		reached := reached_from(f, from)
		if !reached.complete && !is_basic {
			kind = .Unknown
			counted[from] = true
		}
		for dir in reached.dirs {
			if is_basic && is_below(dir, f.root) {
				continue
			}
			if name in foreign_package(f, dir).types {
				open: map[string]bool
				kind = worse(kind, named_kind(f, name, dir, &open))
				counted[dir] = true
			}
		}
	}
	return kind, len(counted)
}

is_below :: proc(dir, root: string) -> bool {
	return root != "" && strings.has_prefix(dir, root) && strings.has_prefix(dir[len(root):], "/")
}

@(private = "file")
reached_from :: proc(f: ^Foreign, from: string) -> Reached {
	if known, seen := f.reached[from]; seen {
		return known
	}
	dirs: [dynamic]string
	seen: map[string]bool
	append(&dirs, from)
	seen[from] = true
	complete := true
	for i := 0; i < len(dirs); i += 1 {
		folder := foreign_package(f, dirs[i])
		complete &&= folder.complete
		for dir in folder.imports {
			if !seen[dir] {
				seen[dir] = true
				append(&dirs, dir)
			}
		}
	}
	f.reached[from] = {dirs[:], complete}
	return f.reached[from]
}

// The declarations `Name :: ...` of a package, those in every branch of a `when` too, as which one counts is not known.
@(private = "file")
foreign_package :: proc(f: ^Foreign, dir: string) -> Foreign_Package {
	if known, seen := f.packages[dir]; seen {
		return known
	}
	Reader :: struct {
		out:       Foreign_Package,
		dir, file: string,
	}
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return nil
		}
		r := (^Reader)(v.data)
		#partial switch n in node.derived {
		case ^ast.When_Stmt, ^ast.Block_Stmt:
			return v
		case ^ast.Value_Decl:
			for value, i in n.values {
				if n.is_mutable || i >= len(n.names) {
					continue
				}
				name, is_ident := n.names[i].derived.(^ast.Ident)
				#partial switch _ in value.derived {
				case ^ast.Proc_Lit, ^ast.Proc_Group, ^ast.Basic_Lit:
					continue
				}
				if !is_ident {
					continue
				}
				if name.name not_in r.out.types {
					r.out.types[name.name] = {}
				}
				append(&r.out.types[name.name], Foreign_Type{value, r.dir, r.file})
			}
		}
		return nil
	}
	r := Reader{dir = dir}
	imports: [dynamic]string
	entries, err := os.read_all_directory_by_path(dir, context.allocator)
	r.out.complete = err == nil
	for entry in entries {
		if entry.type == .Directory || !strings.has_suffix(entry.name, ".odin") || !is_for_system(entry.name) {
			continue
		}
		r.file = join_path(dir, entry.name)
		file, ok := user_file(&f.sources, r.file)
		if !ok || file.syntax_error_count > 0 {
			r.out.complete = false
			continue
		}
		for imp in file.imports {
			if to, known := foreign_import(f, r.file, imp); !known {
				r.out.complete = false
			} else if to != "" {
				append(&imports, to)
			}
		}
		v := ast.Visitor{visit, &r}
		for decl in file.decls {
			ast.walk(&v, decl)
		}
	}
	r.out.imports = imports[:]
	f.packages[dir] = r.out
	return r.out
}

// The folder that is imported, "" for the packages that are in the compiler and declare only numbers and procedures.
@(private = "file")
foreign_import :: proc(f: ^Foreign, file: string, imp: ^ast.Import_Decl) -> (dir: string, ok: bool) {
	switch strings.trim(imp.relpath.text, "\"`") {
	case "base:builtin", "base:intrinsics":
		return "", true
	}
	dir = import_dir(&f.sources, file, imp) or_return
	return dir, os.is_directory(dir)
}

// `open` holds the types that are being looked into: coming back to one adds nothing to what it is made of.
@(private = "file")
named_kind :: proc(f: ^Foreign, name, dir: string, open: ^map[string]bool) -> Kind {
	declared, found := foreign_package(f, dir).types[name]
	runtime := join_path(f.sources.collections["base"], "runtime")
	if dir == runtime && is_plain_name(name) {
		return .Plain
	}
	if !found {
		switch name {
		case "string", "cstring", "string16", "cstring16":
			return .Ref
		case "rawptr", "any":
			return .Raw
		}
		if is_plain_name(name) {
			return .Plain
		}
		if declared, found = foreign_package(f, runtime).types[name]; !found {
			return .Unknown
		}
	}
	key := strings.concatenate({declared[0].dir, ":", name})
	if open[key] {
		return .Plain
	}
	open[key] = true
	kind := Kind.Plain
	for d in declared {
		kind = worse(kind, written_kind(f, d.expr, d, open))
	}
	open[key] = false
	return kind
}

// What the type written as `e` in the file of `d` is.
@(private = "file")
written_kind :: proc(f: ^Foreign, e: ^ast.Expr, d: Foreign_Type, open: ^map[string]bool) -> Kind {
	if e == nil {
		return .Unknown // `a := 1`, a field cannot be that
	}
	fields_kind :: proc(f: ^Foreign, list: ^ast.Field_List, d: Foreign_Type, open: ^map[string]bool) -> Kind {
		kind := Kind.Plain
		for field in list.list {
			kind = worse(kind, inside_kind(written_kind(f, field.type, d, open)))
		}
		return kind
	}
	#partial switch n in e.derived {
	case ^ast.Ident:
		return named_kind(f, n.name, d.dir, open)
	case ^ast.Selector_Expr:
		name, is_name := n.expr.derived.(^ast.Ident)
		if !is_name || n.field == nil {
			return .Unknown
		}
		file, parsed := user_file(&f.sources, d.file)
		if !parsed {
			return .Unknown
		}
		for imp in file.imports {
			if import_name(imp) != name.name {
				continue
			}
			to, known := foreign_import(f, d.file, imp)
			switch {
			case !known:
				return .Unknown
			case to != "":
				return named_kind(f, n.field.name, to, open)
			case is_plain_name(n.field.name):
				return .Plain // builtin.int
			}
		}
		return .Unknown
	case ^ast.Paren_Expr:
		return written_kind(f, n.expr, d, open)
	case ^ast.Distinct_Type:
		return written_kind(f, n.type, d, open)
	case ^ast.Helper_Type:
		return written_kind(f, n.type, d, open)
	case ^ast.Ternary_When_Expr:
		return worse(written_kind(f, n.x, d, open), written_kind(f, n.y, d, open))
	case ^ast.Pointer_Type:
		return .Ref
	case ^ast.Multi_Pointer_Type:
		return .Raw
	case ^ast.Array_Type:
		if tag, tagged := directive_name(n.tag); tagged && tag != "simd" {
			return .Raw
		}
		return .Ref if n.len == nil else inside_kind(written_kind(f, n.elem, d, open))
	case ^ast.Dynamic_Array_Type, ^ast.Map_Type:
		return .Owner
	case ^ast.Proc_Type, ^ast.Enum_Type, ^ast.Bit_Set_Type, ^ast.Bit_Field_Type, ^ast.Matrix_Type, ^ast.Typeid_Type:
		return .Plain
	case ^ast.Struct_Type:
		if n.poly_params != nil {
			return .Owner // a type parameter may turn out to be anything
		}
		return fields_kind(f, n.fields, d, open)
	case ^ast.Union_Type:
		if n.poly_params != nil {
			return .Owner
		}
		kind := Kind.Plain
		for variant in n.variants {
			kind = worse(kind, inside_kind(written_kind(f, variant, d, open)))
		}
		return kind
	}
	return .Unknown
}

@(private = "file")
directive_name :: proc(tag: ^ast.Expr) -> (name: string, ok: bool) {
	if tag == nil {
		return
	}
	directive, is_directive := tag.derived.(^ast.Basic_Directive)
	return directive.name if is_directive else "", true
}
