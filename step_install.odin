package builder

import "core:log"
import "core:os"
import "core:path/filepath"
Step_Install :: struct {
	using step:       Step,
	/// The base directory in which to install files.
	directory:        Lazy_Path,
	subdirectory_bin: string,
	artifacts:        [dynamic]Artifact,
}

Artifact :: struct {
	kind: Artifact_Kind,
	path: Lazy_Path,
}
Artifact_Kind :: enum {
	executable,
}

add_install :: proc() -> (step: ^Step_Install) {
	return add_install_to(path(builder.build_directory, "out"))
}
add_install_to :: proc(directory: Lazy_Path) -> (step: ^Step_Install) {
	step = step_new(Step_Install, .install, execute_install_step)
	step.directory = directory
	builder.paths[directory].output_of = step.index
	step.subdirectory_bin = "bin"
	return step
}

install_odin_package :: proc(step: ^Step_Install, build_odin: ^Step_Build_Odin) {
	append(&step.artifacts, {kind = .executable, path = build_odin.target_path})
	step_depend_on(step, build_odin.target_path)
}
install :: proc {
	install_odin_package,
}

execute_install_step :: proc(step: ^Step_Install) -> (ok := false) {
	base_directory := path_resolve(step.directory) or_return
	for artifact in step.artifacts {
		middle_part: string
		switch (artifact.kind) {
		case .executable:
			middle_part = step.subdirectory_bin
		}
		input_path := path_resolve(artifact.path) or_return

		output_path: string
		if path, error := filepath.join(
			{base_directory, middle_part, filepath.base(input_path)},
			context.temp_allocator,
		); error != nil {
			log.errorf("Could not create path for %v", artifact, output_path)
		} else {
			output_path = path
		}

		log.debugf("Copying %v to %v", input_path, output_path)

		if os.is_directory(output_path) {
			if error := os.remove_all(output_path); error != nil && error != .Not_Exist {
				log.warnf("Could not remove existing directory %v: %v", output_path, error)
			}
		}
		if os.is_file(output_path) {
			if error := os.remove(output_path); error != nil && error != .Not_Exist {
				log.warnf("Could not remove existing file %v: %v", output_path, error)
			}
		}

		if os.is_directory(input_path) {
			if error := os.copy_directory_all(output_path, input_path); error != nil {
				log.errorf("Could not copy directory %v to %v: %v", input_path, output_path)
				return
			}
		} else {
			output_parent := filepath.dir(output_path)
			if error := os.make_directory_all(output_parent); error != nil && error != .Exist {
				log.errorf("Could not create directory %v: %v", output_parent, error)
				return
			}
			if error := os.copy_file(output_path, input_path); error != nil {
				log.errorf("Could not copy file %v to %v: %v", input_path, output_path, error)
				return
			}
		}
	}

	return true
}
