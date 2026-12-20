package builder

import "base:intrinsics"
import "core:flags"
import "core:fmt"
import "core:log"
import "core:os"
import "core:path/filepath"

Builder :: struct {
	steps:               [dynamic]^Step,
	paths:               [dynamic]Lazy_Path_Info,
	named_steps:         map[string]Step_Index,
	workspace_directory: string,
	// Directory where build artifacts are put.
	// By default `{workspace_directory}/build`
	build_directory:     Lazy_Path,
	build_tmp_directory: Lazy_Path,
	default_step:        ^Step,
}

builder: ^Builder

passthrough: []string

// Starts building a project.
// Must be invoked from a file in the workspace directory.
build :: proc(build_proc: proc(_: ^Builder), location := #caller_location) {
	Options :: struct {
		job:       string `args:"pos=0" usage:"The job to run."`,
		list_jobs: bool `usage:"List jobs."`,
		verbose:   bool `usage:"Verbose output"`,
		overflow:  [dynamic]string,
	}
	options: Options
	flags.parse_or_exit(&options, os.args)

	context.logger = log.create_console_logger(.Debug if options.verbose else .Info)

	formatters := new(map[typeid]fmt.User_Formatter)
	fmt.set_user_formatters(formatters)
	fmt.register_user_formatter(Lazy_Path, proc(info: ^fmt.Info, arg: any, verb: rune) -> bool {
		lazy_path := arg.(Lazy_Path)
		fmt.wprintf(info.writer, "Lazy_Path(%v)", u32(lazy_path))
		return true
	})
	fmt.register_user_formatter(Step, proc(info: ^fmt.Info, arg: any, verb: rune) -> bool {
		step := arg.(Step)
		fmt.wprintf(info.writer, "%v/%v", step.index, step.kind)
		return true
	})

	builder = new(Builder)
	builder.workspace_directory = filepath.dir(location.file_path)
	append(&builder.paths, {is_resolved = false, path = "\x00Lazy_Path(0)"})
	builder.build_directory = path(builder.workspace_directory, "odin-build")
	builder.named_steps = make(map[string]Step_Index)

	passthrough = options.overflow[:]
	build_proc(builder)
	free_all(context.temp_allocator)

	if options.list_jobs {
		log.info("Listing named steps")
		for name, step_index in builder.named_steps {
			log.infof("%v: %v", name, builder.steps[step_index])
		}
		return
	}

	step_to_run: ^Step
	if options.job != "" {
		step_index, exists := builder.named_steps[options.job]
		if !exists {
			log.errorf("No step %v exists", options.job)
			os.exit(1)
		}
		step_to_run = builder.steps[step_index]
		log.infof("Evaluating until step %v: %v", options.job, step_to_run^)
	} else {
		step_to_run = builder.default_step
		log.infof("Executing until default step: %v", step_to_run^)
	}

	if step_to_run == nil {
		log.errorf("No step to run - exiting")
		os.exit(1)
	}

	// TODO: Check for cycles (for now just don't make them)
	eval_order := make([dynamic]Step_Index)
	Toposort_Mark :: enum {
		none,
		temporary,
		permanent,
	}
	toposort_marks := make([]Toposort_Mark, len(builder.steps))
	Step_Dag :: struct {
		order: [dynamic]Step_Index,
		marks: []Toposort_Mark,
	}

	Toposort_Error :: union {
		Step_Index, // Cyclic dependency.
	}
	toposort_steps :: proc(
		eval_order: ^[dynamic]Step_Index,
		marks: []Toposort_Mark,
		step: ^Step,
	) -> (
		error: Toposort_Error,
	) {
		if marks[step.index] == .permanent do return nil
		if marks[step.index] == .temporary do return step.index
		marks[step.index] = .temporary
		deduplicate: for step_before in step.depends_on {
			toposort_steps(eval_order, marks, builder.steps[step_before]) or_return
		}
		marks[step.index] = .permanent
		append(eval_order, step.index)
		return nil
	}
	if error := toposort_steps(&eval_order, toposort_marks, step_to_run); error != nil {
		switch error in error {
		case Step_Index:
			log.errorf("Cyclic dependency detected in step %v", builder.steps[error])
		}
	}

	if !lazy_path_is_resolved(builder.build_tmp_directory) {
		builder.build_tmp_directory = path(builder.build_directory, "tmp")
	}

	tmp_directory := path_resolve(builder.build_tmp_directory) or_else os.exit(1)
	if os.exists(tmp_directory) {
		log.debugf("Deleting %v", builder.build_tmp_directory)
		if error := os.remove_all(tmp_directory); error != nil {
			log.warnf("Could not delete temporary directory: %v", error)
		}
	}

	for step_index in eval_order {
		step := builder.steps[step_index]
		log.infof("[%v/%v] Executing step %v", step_index, len(eval_order), step^)
		if !step->execute_proc() {
			log.errorf("[%v/%v] Step failed", step_index, len(eval_order))
			os.exit(1)
		}
		free_all(context.temp_allocator)
	}

	log.infof("[%v/%v] All steps have been run", len(eval_order), len(eval_order))
}

Step :: struct {
	index:        Step_Index,
	kind:         typeid,
	execute_proc: Execute_Step,
	depends_on:   [dynamic]Step_Index,
}
Step_Index :: distinct u32

// A procedure that executes a Step.
Execute_Step :: proc(step: ^Step) -> (ok: bool)

name_step :: proc(name: string, step: ^Step) {
	builder.named_steps[name] = step.index
}

step_new :: proc(
	$T: typeid,
	execute_proc: proc(_: ^T) -> (ok: bool),
) -> ^T where intrinsics.type_is_subtype_of(T, Step) {
	step := new(T)
	step_inner: ^Step = step
	step_inner.kind = T
	step_inner.execute_proc = transmute(Execute_Step)execute_proc
	append(&builder.steps, step_inner)
	step_inner.index = Step_Index(len(builder.steps) - 1)
	log.debugf("Created step %v", step_inner^)
	return step
}

step_depend_on :: proc(step: ^Step, path: Lazy_Path) {
	path_info := builder.paths[path]
	if path_info.output_of == nil {
		return
	}
	append(&step.depends_on, path_info.output_of.(Step_Index))
}
