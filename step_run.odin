package builder

import "core:fmt"
import "core:log"
import "core:os"
import "core:path/filepath"

/*
Run any command.
Supports Lazy_Paths and plain strings as arguments for both inputs and outputs.
Create with `add_run`, and add arguments with `run_*` procedures.
*/
Step_Run :: struct {
	using step:   Step,
	command_line: [dynamic]Run_Arg,
	outputs:      [dynamic]struct {
		name:      string,
		lazy_path: Lazy_Path,
	},
	/*
	Working directory that the subprocess will have.
	*/
	workdir:      Lazy_Path,
	// Determines the behaviour of stdout.
	// By default `inherit`.
	stdout:       Run_Capture,
	// Determines the behaviour of stderr.
	// By default `inherit`.
	stderr:       Run_Capture,
}

// Run capture behaviour.
Run_Capture :: union #no_nil {
	Run_Capture_Behaviour,
	Lazy_Path,
}

Run_Capture_Behaviour :: enum {
	inherit,
	discard,
}

add_run :: proc(executable: Run_Arg) -> (step: ^Step_Run) {
	step = step_new(Step_Run, execute_run)
	step.stderr = .inherit
	step.stdout = .inherit
	step.workdir = workspace_current.directory
	run_add_inputs(step, executable)
	return step
}

run_add_inputs :: proc(step: ^Step_Run, arguments: ..Run_Arg) {
	reserve(&step.command_line, len(step.command_line) + len(arguments))
	for argument in arguments {
		append(&step.command_line, argument)
		switch argument in argument {
		case Lazy_Path:
			step_depend_on(step, argument)
		case string: // do nothing
		}
	}
}
// Add an output file as an argument to this command.
run_add_output :: proc(step: ^Step_Run, name := "") -> Lazy_Path {
	lazy_path := lazy_path_reserve(step.index)
	append(&step.command_line, lazy_path)
	append(&step.outputs, {name, lazy_path})
	return lazy_path
}
// Add an output file with an explicit output path.
run_add_output_explicit :: proc(step: ^Step_Run, output: Lazy_Path) {
	append(&step.command_line, output)
	builder.paths[output].output_of = step.index
}

// Adds any arguments passed to the build system.
// For example, given `build run abc def`, this will add `abc def` to the arguments.
run_add_passthrough_args :: proc(step: ^Step_Run) {
	reserve(&step.command_line, len(step.command_line) + len(passthrough))
	for argument in passthrough {
		append(&step.command_line, argument)
	}
}

Run_Arg :: union {
	Lazy_Path,
	string,
}

execute_run :: proc(step: ^Step_Run) -> (ok := false) {
	process_desc: os.Process_Desc
	process_desc.working_dir = path_resolve(step.workdir) or_return
	directory := step_directory(step) or_return
	unnamed_counter := 0
	for output in step.outputs {
		name: string
		if output.name == "" {
			unnamed_counter += 1
			name = fmt.tprintf("output-%v", unnamed_counter)
		} else {
			name = output.name
		}

		lazy_path_resolve(output.lazy_path, format_path({directory, name}) or_return)
	}

	command_line_resolved := make([]string, len(step.command_line), context.temp_allocator)
	for argument, index in step.command_line {
		switch value in argument {
		case Lazy_Path:
			resolved := path_resolve(value) or_return
			command_line_resolved[index] = resolved
		case string:
			command_line_resolved[index] = value
		}
	}
	process_desc.command = command_line_resolved
	capture_stream :: proc(
		behaviour: Run_Capture,
		inherit: ^os.File,
	) -> (
		target: ^os.File,
		ok: bool,
	) {
		switch value in behaviour {
		case Run_Capture_Behaviour:
			switch value {
			case .inherit:
				return inherit, true
			case .discard:
				return nil, true
			}
		case Lazy_Path:
			path := path_resolve(value) or_return
			parent_path := filepath.dir(path)
			if error := os.make_directory_all(parent_path); error != nil && error != .Exist {
				log.errorf("Could not create directory %v", parent_path)
				return nil, false
			}
			if file, error := os.open(path, {.Create, .Trunc, .Write}); error != nil {
				log.errorf("Could not create file %v", path)
				return nil, false
			} else do return file, true
		}
		return nil, false
	}
	process_desc.stdout = capture_stream(step.stdout, os.stdout) or_return
	process_desc.stdin = capture_stream(step.stderr, os.stderr) or_return

	log.infof("Executing command: %v", process_desc.command)
	spawned_process: os.Process
	if process, error := os.process_start(process_desc); error != nil {
		log.errorf("Could not run command: %v", error)
		return
	} else do spawned_process = process

	if state, error := os.process_wait(spawned_process); error != nil {
		log.errorf("Could not wait on spawned process: %v", error)
		return
	} else if state.exit_code != 0 {
		log.errorf("Spawned process exited with non-zero exit code %v", state.exit_code)
		return
	}

	return true
}
