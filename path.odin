package builder

import "core:fmt"
import "core:log"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

// Lazy path.
Lazy_Path :: distinct u32
Lazy_Path_Info :: struct {
	is_resolved: bool,
	path:        string,
	parts:       []Lazy_Path_Part,
	output_of:   Maybe(Step_Index),
}
nil_path :: Lazy_Path(0)

Lazy_Path_Part :: union #no_nil {
	string,
	Lazy_Path,
}

lazy_path_reserve :: proc(
	output_of: Maybe(Step_Index) = nil,
	location := #caller_location,
) -> Lazy_Path {
	log.debugf("Reserving %v at %v", Lazy_Path(len(builder.paths)), location)
	append(&builder.paths, {is_resolved = false, output_of = output_of})
	return Lazy_Path(len(builder.paths) - 1)
}
// Set the resolved path of a lazy path.
lazy_path_resolve :: proc(lazy_path: Lazy_Path, resolved_path: string) -> (ok: bool) {
	if lazy_path == nil_path {
		return false
	}
	log.debugf("Setting %v to %w", lazy_path, resolved_path)
	path_info := &builder.paths[lazy_path]
	path_info.is_resolved = true
	path_info.path = resolved_path
	return true
}
format_path :: proc(
	parts: []Lazy_Path_Part,
	allocator := context.allocator,
) -> (
	path: string,
	ok: bool,
) {
	path_current: string

	for part in parts {
		child: string
		switch part in part {
		case Lazy_Path:
			child = path_resolve(part) or_return
		case string:
			child = part
		}

		if filepath.is_abs(child) {
			path_current = child
			continue
		}

		if path_new, error := filepath.join({path_current, child}, context.temp_allocator);
		   error != nil {
			log.errorf("Could not join path: %v", error)
			panic("whoo")
		} else {
			path_current = path_new
		}
	}

	return strings.clone(path_current, allocator), true
}
lazy_path_is_resolved :: proc(lazy_path: Lazy_Path) -> bool {
	return builder.paths[lazy_path].is_resolved
}

// Creates a lazy path relative to the current workspace's directory.
path :: proc(
	parts: ..Lazy_Path_Part,
	prefix_workspace := true,
	location := #caller_location,
) -> Lazy_Path {
	lazy_path := lazy_path_reserve(nil, location)

	lazy_path_info := &builder.paths[lazy_path]

	parts := parts
	if prefix_workspace && workspace_current != nil {
		new_parts := make([]Lazy_Path_Part, len(parts) + 1, context.temp_allocator)
		new_parts[0] = workspace_current.directory
		copy(new_parts[1:], parts)
		parts = new_parts
	}

	resolvable := true
	loop: for part in parts {
		switch part in part {
		case Lazy_Path:
			if !lazy_path_is_resolved(part) {
				resolvable = false
				break loop
			}
		case string:
		}
	}
	early_resolve: if resolvable {
		path, ok := format_path(parts)
		if !ok {
			break early_resolve
		}
		lazy_path_resolve(lazy_path, path)
		return lazy_path
	}
	lazy_path_info.parts = slice.clone(parts)

	log.debugf("Registered path %v: %v", lazy_path, lazy_path_info)

	return lazy_path
}
// Resolves a path.
path_resolve :: proc(lazy_path: Lazy_Path, loc := #caller_location) -> (path: string, ok: bool) {
	if lazy_path == nil_path {
		log.warnf("Attempted to resolve %v at %v", lazy_path, loc)
		return "", false
	}
	path_info := &builder.paths[lazy_path]
	if path_info.is_resolved {
		return path_info.path, true
	}
	if path_info.parts != nil {
		lazy_path_resolve(lazy_path, format_path(path_info.parts) or_return)
		return path_info.path, true
	}

	log.warnf("Cannot resolve %v at %v: %v", lazy_path, loc, builder.paths[lazy_path])
	return "", false
}

// Creates a new artifact path.
step_directory :: proc(step: ^Step, name := "") -> (directory: string, ok: bool) {
	directory_name := fmt.tprintf(
		"%v-%v-%v",
		step.kind,
		step.index,
		name if name != "" else "unnamed",
	)
	directory = format_path({builder.build_tmp_directory, directory_name}) or_return
	if error := os.make_directory_all(directory); error != nil && error != .Exist {
		log.errorf("Could not create step directory %v: %v", directory, error)
		return directory, false
	}
	return directory, true
}
