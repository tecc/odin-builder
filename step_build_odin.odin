package builder

import "core:fmt"
import "core:log"
import "core:os"
import "core:path/filepath"

// Build an Odin package.
Step_Build_Odin :: struct {
	using step:  Step,
	name:        string,
	// Source path.
	source_path: Lazy_Path,
	// Target path.
	// Only guaranteed to be valid after this step has run.
	target_path: Lazy_Path,
	collections: [dynamic]Odin_Collection,
}

add_odin_executable :: proc(source_path: Lazy_Path) -> (step: ^Step_Build_Odin) {
	step = step_new(Step_Build_Odin, execute_build_odin)
	step.source_path = source_path
	step.target_path = lazy_path_reserve(step.index)
	step.collections = make([dynamic]Odin_Collection)

	return step
}
add_collection :: proc(step: ^Step_Build_Odin, name: string, lazy_path: Lazy_Path) {
	append(&step.collections, {name = name, path = lazy_path})
}

Odin_Collection :: struct {
	name: string,
	path: Lazy_Path,
}

execute_build_odin :: proc(step: ^Step_Build_Odin) -> (ok: bool) {
	command_line: [dynamic]string = make([dynamic]string, context.temp_allocator)
	defer delete(command_line)
	Data :: struct {
		source_path:    string,
		source_info:    os.File_Info,
		step_directory: string,
		target_path:    string,
	}

	data: Data
	data.source_path = path_resolve(step.source_path) or_return

	if step.name == "" {
		step.name = filepath.stem(filepath.base(data.source_path))
	}

	if file_info, error := os.stat(data.source_path, context.temp_allocator); error != nil {
		log.errorf("Could not stat path %s: %v", data.source_path, error)
		return
	} else {
		data.source_info = file_info
	}

	data.step_directory = step_directory(step, step.name) or_return
	if path, error := filepath.join({data.step_directory, step.name}); error != nil {
		log.errorf("Could not create output file: %v", error)
		return
	} else {
		data.target_path = path
	}

	build_command_line :: proc(
		command_line: ^[dynamic]string,
		step: ^Step_Build_Odin,
		data: ^Data,
	) -> bool {
		append(command_line, "odin", "build")

		source_path := path_resolve(step.source_path) or_return
		append(command_line, source_path)
		if data.source_info.type == .Regular {
			append(command_line, "-file")
		} else if data.source_info.type != .Directory {
			log.errorf("Source path %v is not a file nor is it a directory", source_path)
			return false
		}

		arg_out := fmt.tprintf("-out:%s", data.target_path)
		append(command_line, arg_out)

		for collection in step.collections {
			path := path_resolve(collection.path) or_return
			argument := fmt.tprintf("-collection:%s=%s", collection.name, path)
			append(command_line, argument)
		}

		MAP_PATH :: "-path-prefix-map:%s=%s"
		append(command_line, fmt.tprintf(MAP_PATH, ODIN_ROOT, "odin"))
		root_workspace_directory := path_resolve(workspace_list[0].directory) or_return
		for workspace in workspace_list {
			workspace_directory := path_resolve(workspace.directory) or_return
			relative_path, relative_error := filepath.rel(
				root_workspace_directory,
				workspace_directory,
			)
			if relative_error != nil {
				log.errorf(
					"Could not get path %v relative to path %v",
					workspace_directory,
					root_workspace_directory,
				)
				return false
			}

			append(command_line, fmt.tprintf(MAP_PATH, workspace_directory, relative_path))
		}

		return true
	}

	build_command_line(&command_line, step, &data) or_return

	process: os.Process
	log.debugf("Spawning process: %v", command_line[:])
	if spawned_process, error := os.process_start(
		{command = command_line[:], stdout = os.stdout, stderr = os.stderr},
	); error != nil {
		log.errorf("Could not spawn Odin compiler process: %v", error)
	} else {
		process = spawned_process
	}

	if state, error := os.process_wait(process); error != nil {
		log.errorf("Waiting on Odin compiler process failed: %v", error)
		return
	} else if state.exit_code != 0 {
		log.errorf("Odin compiler process exited with non-zero exit code %v", state.exit_code)
		return
	}

	lazy_path_resolve(step.target_path, data.target_path)

	return true
}
