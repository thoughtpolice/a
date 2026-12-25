# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# Actions run on x86_64 Linux executors unless a target's `exec_cpu`, or its
# toolchain's, names another CPU; see native_attrs.

load("@cellar//bootstrap:defs.bzl", "native_attrs")

# The M2-built and TCC-built helpers that actions run around a tool. BUILD
# files ask for them by role, as `chdir = True` or `capture = True`.
CHDIRENV = "cellar//bootstrap/stage0-posix/cellar-extra:chdirenv"
CAPTURE = "cellar//bootstrap/stage1/tools:capture"
SOURCE_ALIAS = "cellar//bootstrap/stage1/tools:source-alias"
WITHENV = "cellar//bootstrap/stage1/tools:withenv"
BYTECMP = "cellar//bootstrap/stage0-posix/cellar-extra:bytecmp"
EXPECT_EXIT = "cellar//bootstrap/stage1/tools:expect-exit"

def _generate_action(ctx):
    output = ctx.actions.declare_output(ctx.attrs.output, dir = ctx.attrs.directory, has_content_based_path = False)

    # Visit complete input trees before projected arguments. The native
    # sandbox otherwise creates partial parent directories for child paths.
    command = cmd_args(cmd_args(hidden = ctx.attrs.inputs), ctx.attrs.tool[RunInfo], ctx.attrs.args)
    if ctx.attrs.source_tree != None:
        if ctx.attrs.chdir == None or ctx.attrs.source_alias == None:
            fail("logical generator sources require chdir and source_alias")
        command = cmd_args(ctx.attrs.source_alias[RunInfo], ctx.attrs.source_tree, command)
    elif ctx.attrs.source_alias != None:
        fail("source_alias requires source_tree")
    env = ctx.attrs.env
    if ctx.attrs.capture != None:
        if ctx.attrs.directory or ctx.attrs.chdir != None or ctx.attrs.output_flags:
            fail("stdout capture requires a file output without output flags or chdir")
        capture = cmd_args(ctx.attrs.capture[RunInfo])
        if ctx.attrs.stdin != None or ctx.attrs.working_directory != None:
            # Either may lie inside an input tree.
            capture.add(cmd_args(hidden = ctx.attrs.inputs))
        if ctx.attrs.stdin != None:
            capture.add("--stdin", ctx.attrs.stdin)
        if ctx.attrs.working_directory != None:
            capture.add("--cwd", ctx.attrs.working_directory)
            command = cmd_args(command, relative_to = ctx.attrs.working_directory)
            env = {key: cmd_args(value, relative_to = ctx.attrs.working_directory) for key, value in env.items()}
        command = cmd_args(capture, output.as_output(), command)
    elif ctx.attrs.chdir != None:
        if ctx.attrs.stdin != None or ctx.attrs.working_directory != None:
            fail("stdin and working_directory require capture")
        if not ctx.attrs.directory:
            fail("a generator working directory must be a directory output")
        command = cmd_args(
            ctx.attrs.chdir[RunInfo],
            output.as_output(),
            cmd_args(command, relative_to = output),
        )
        env = {key: cmd_args(value, relative_to = output) for key, value in env.items()}
    else:
        if ctx.attrs.stdin != None or ctx.attrs.working_directory != None:
            fail("stdin and working_directory require capture")
        command.add(ctx.attrs.output_flags, output.as_output())
    ctx.actions.run(command, env = env, clear_environment = True, category = "bootstrap_generate")
    return output

def _generate_impl(ctx):
    output = _generate_action(ctx)
    return [DefaultInfo(
        default_output = output,
        sub_targets = {path: [DefaultInfo(default_output = output.project(path))] for path in ctx.attrs.files},
    )]

_GENERATE_ATTRS = {
    "tool": attrs.exec_dep(providers = [RunInfo]),
    "source_tree": attrs.option(attrs.source(), default = None),
    "source_alias": attrs.option(attrs.exec_dep(providers = [RunInfo]), default = None),
    "args": attrs.list(attrs.arg(), default = []),
    "env": attrs.dict(attrs.string(), attrs.arg(), default = {}),
    "inputs": attrs.list(attrs.source(), default = []),
    "output": attrs.string(default = "out"),
    "output_flags": attrs.list(attrs.string(), default = []),
    "directory": attrs.bool(default = False),
    "files": attrs.list(attrs.string(), default = []),
    "chdir": attrs.option(attrs.exec_dep(providers = [RunInfo]), default = None),
    "capture": attrs.option(attrs.exec_dep(providers = [RunInfo]), default = None),
    "stdin": attrs.option(attrs.source(), default = None),
    "working_directory": attrs.option(attrs.source(), default = None),
}

_generate_rule = rule(impl = _generate_impl, attrs = _GENERATE_ATTRS)

# `chdir = True` runs the tool inside its directory output, and
# `capture = True` writes the tool's standard output to the output file. A
# `source_tree` is aliased into the action by the source-alias helper.
def generate(chdir = False, capture = False, **kwargs):
    _generate_rule(**native_attrs(_generator_helpers(chdir, capture, kwargs)))

def _generator_helpers(chdir, capture, kwargs):
    if chdir:
        kwargs["chdir"] = CHDIRENV if chdir == True else chdir
    if capture:
        kwargs["capture"] = CAPTURE if capture == True else capture
    if kwargs.get("source_tree") != None:
        kwargs.setdefault("source_alias", SOURCE_ALIAS)
    return kwargs

def _concatenate_impl(ctx):
    output = ctx.actions.declare_output(ctx.attrs.output, has_content_based_path = False)
    ctx.actions.run(
        cmd_args(ctx.attrs.tool[RunInfo], output.as_output(), ctx.attrs.inputs),
        clear_environment = True,
        category = "bootstrap_concatenate",
    )
    return [DefaultInfo(default_output = output)]

# catm accepts the output first, followed by an ordered list of inputs.
_concatenate_rule = rule(impl = _concatenate_impl, attrs = {
    "tool": attrs.exec_dep(providers = [RunInfo]),
    "inputs": attrs.list(attrs.source()),
    "output": attrs.string(default = "out"),
})

def concatenate(**kwargs):
    _concatenate_rule(**native_attrs(kwargs))

def _configured_tool_impl(ctx):
    command = cmd_args(ctx.attrs.tool[RunInfo], ctx.attrs.args)
    if ctx.attrs.env:
        assignments = [cmd_args(key + "=", value, delimiter = "") for key, value in ctx.attrs.env.items()]
        command = cmd_args(ctx.attrs.env_tool[RunInfo], assignments, "--", command)
    return [DefaultInfo(default_outputs = ctx.attrs.tool[DefaultInfo].default_outputs), RunInfo(args = command)]

# Preserve artifact dependencies in both arguments and environment values.
# Consumers must use RunInfo; DefaultInfo refers to the underlying executable.
_configured_tool_rule = rule(impl = _configured_tool_impl, attrs = {
    "tool": attrs.exec_dep(providers = [RunInfo]),
    "args": attrs.list(attrs.arg(), default = []),
    "env": attrs.dict(attrs.string(), attrs.arg(), default = {}),
    "env_tool": attrs.option(attrs.exec_dep(providers = [RunInfo]), default = None),
})

def configured_tool(**kwargs):
    if kwargs.get("env"):
        kwargs.setdefault("env_tool", WITHENV)
    _configured_tool_rule(**native_attrs(kwargs))

def _command_test_impl(ctx):
    command = cmd_args(cmd_args(hidden = ctx.attrs.inputs), ctx.attrs.tool[RunInfo], ctx.attrs.args)
    return [DefaultInfo(), ExternalRunnerTestInfo(
        type = "simple",
        command = [command],
        env = ctx.attrs.env,
        labels = ctx.attrs.labels,
        run_from_project_root = True,
        use_project_relative_paths = True,
    )]

_command_test_rule = rule(impl = _command_test_impl, attrs = {
    "tool": attrs.exec_dep(providers = [RunInfo]),
    "args": attrs.list(attrs.arg(), default = []),
    "env": attrs.dict(attrs.string(), attrs.arg(), default = {}),
    "inputs": attrs.list(attrs.source(), default = []),
    "labels": attrs.list(attrs.string(), default = []),
})

def command_test(**kwargs):
    _command_test_rule(**native_attrs(kwargs))

# Passes when two files hold the same bytes.
def compare_test(name, actual, expected, **kwargs):
    command_test(
        name = name,
        args = [
            "$(location {})".format(actual),
            "$(location {})".format(expected),
        ],
        tool = BYTECMP,
        **kwargs
    )

# A build action that checks something writes `passed` to its result file
# once every check succeeds. The test then only compares that file.
PASSED = "cellar//bootstrap:passed"

def result_test(name, result, **kwargs):
    compare_test(name = name, actual = result, expected = PASSED, **kwargs)

def _exit_test_impl(ctx):
    scratch = ctx.actions.declare_output("scratch", dir = True, has_content_based_path = False)
    check = cmd_args(
        cmd_args(hidden = ctx.attrs.inputs),
        ctx.attrs._expect_exit[RunInfo],
        "--passed",
        "passed",
        ctx.attrs.args,
        relative_to = scratch,
    )
    ctx.actions.run(
        cmd_args(ctx.attrs._chdir[RunInfo], scratch.as_output(), check),
        env = {key: cmd_args(value, relative_to = scratch) for key, value in ctx.attrs.env.items()},
        clear_environment = True,
        category = "bootstrap_exit_test",
    )
    return [DefaultInfo(), ExternalRunnerTestInfo(
        type = "simple",
        command = [cmd_args(ctx.attrs._bytecmp[RunInfo], scratch.project("passed"), ctx.attrs._passed)],
        labels = ctx.attrs.labels,
        run_from_project_root = True,
        use_project_relative_paths = True,
    )]

_exit_test_rule = rule(impl = _exit_test_impl, attrs = {
    "args": attrs.list(attrs.arg(), default = []),
    "env": attrs.dict(attrs.string(), attrs.arg(), default = {}),
    "inputs": attrs.list(attrs.source(), default = []),
    "labels": attrs.list(attrs.string(), default = []),
    "_bytecmp": attrs.exec_dep(providers = [RunInfo], default = BYTECMP),
    "_chdir": attrs.exec_dep(providers = [RunInfo], default = CHDIRENV),
    "_expect_exit": attrs.exec_dep(providers = [RunInfo], default = EXPECT_EXIT),
    "_passed": attrs.source(default = PASSED),
})

# Passes when a command exits with the expected status. `args` are
# expect-exit's: the status, then the command. The test's own build action
# runs it inside a fresh directory, where outputs such as `-o out` and
# temporary files land; an action sees nothing but its declared inputs, not
# even /dev/null. The test then compares the `passed` file that expect-exit
# writes once the status matches.
def exit_test(**kwargs):
    _exit_test_rule(**native_attrs(kwargs))

def _generated_result_test_impl(ctx):
    output = _generate_action(ctx)
    command = cmd_args(ctx.attrs._bytecmp[RunInfo], output.project(ctx.attrs.result), ctx.attrs._passed)
    return [DefaultInfo(), ExternalRunnerTestInfo(
        type = "simple",
        command = [command],
        labels = ctx.attrs.labels,
        run_from_project_root = True,
        use_project_relative_paths = True,
    )]

_generated_result_test_rule = rule(impl = _generated_result_test_impl, attrs = _GENERATE_ATTRS | {
    "result": attrs.string(),
    "labels": attrs.list(attrs.string(), default = []),
    "_bytecmp": attrs.exec_dep(providers = [RunInfo], default = BYTECMP),
    "_passed": attrs.source(default = PASSED),
})

# A result test whose checking action belongs to the test target itself, not
# to a separate generator. A test sweep that leaves the test out by its label
# then runs none of the check either.
def generated_result_test(result = "result", chdir = False, capture = False, **kwargs):
    _generated_result_test_rule(result = result, **native_attrs(_generator_helpers(chdir, capture, kwargs)))

def _installed_tool_impl(ctx):
    path = ctx.attrs.path
    if not path or path.startswith("/") or ".." in path.split("/"):
        fail("installed executable must have a relative path within its installation")
    executable = ctx.attrs.installation.project(path)

    # Keep the complete installation visible before the executable projection
    # creates its parent directories in the native sandbox.
    command = cmd_args(cmd_args(hidden = ctx.attrs.installation), executable)
    return [DefaultInfo(default_output = executable), RunInfo(args = command)]

# A runnable projection retains the complete installation as an input: the
# executable can locate its declared runtime, headers and helpers at runtime.
_installed_tool_rule = rule(impl = _installed_tool_impl, attrs = {
    "installation": attrs.source(),
    "path": attrs.string(),
})

def installed_tool(**kwargs):
    _installed_tool_rule(**native_attrs(kwargs))
