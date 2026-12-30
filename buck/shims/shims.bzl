# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@prelude//cfg/modifier:conditional_modifier.bzl", "conditional_modifier")
load("@prelude//utils:buckconfig.bzl", "read_choice")
load("@root//buck/lib/oci:defs.bzl", _native_binary_layer = "native_binary_layer", _oci_archive = "oci_archive", _oci_container_test = "oci_container_test", _oci_image = "oci_image", _oci_index = "oci_index", _oci_native_binary_image = "oci_native_binary_image", _oci_pull = "oci_pull", _oci_push = "oci_push", _oci_repack = "oci_repack", _oci_unpack = "oci_unpack")
load("@root//buck/lib/tar:defs.bzl", _tar_file = "tar_file")
load("@root//buck/shims:cross_binary.bzl", _cross_binary_rule = "cross_binary")
load("@root//buck/shims:cross_target.bzl", _cross_target_binary_rule = "cross_target_binary")
load("@root//buck/shims:dynamic_test_internal.bzl", _dynamic_test_external_rule = "dynamic_test_external", _dynamic_test_internal_rule = "dynamic_test_internal")
load("@root//buck/shims:go_test_internal.bzl", _go_test_internal_rule = "go_test_internal")
load("@root//buck/shims:mode_binary.bzl", _mode_binary_rule = "mode_binary")
load("@root//buck/shims:rust_test_internal.bzl", _rust_test_internal_rule = "rust_test_internal")
load("@root//buck/shims:srclint.bzl", _srclint = "srclint")
load("@root//buck/tools/filecheck:defs.bzl", _filecheck_lit_external_rule = "filecheck_lit_external", _filecheck_lit_internal_rule = "filecheck_lit_internal", _filecheck_test_rule = "filecheck_test")
load("@root//buck/tools/git-fetch:defs.bzl", _git_fetch_rule = "git_fetch")
load("@toolchains//csharp:defs.bzl", _csharp = "csharp")
load("@toolchains//deno:defs.bzl", _deno = "deno")
load("@toolchains//lean:defs.bzl", _lean = "lean")
load("@toolchains//uv:defs.bzl", _uv_impl = "uv")

# MARK: Package metadata handling

_COMPATIBILITY_ATTRIBUTES = ["target_compatible_with", "compatible_with"]

def _apply_package_compatibility(kwargs):
    """Apply the package-level compatibility default, if any, to rule kwargs.

    `pkg.info` may set `target_compatible_with` (every entry must match) or
    `compatible_with` (any entry may match). A target that sets either
    attribute keeps its own value, and an explicit None on either opts out of
    the package default. Buck2 rejects a target carrying both attributes, so
    the default is only injected when the target set neither.
    """
    explicit = [attribute for attribute in _COMPATIBILITY_ATTRIBUTES if attribute in kwargs]
    for attribute in explicit:
        if kwargs[attribute] == None:
            # Remove the None value so it doesn't get passed to the rule
            kwargs.pop(attribute)
    if explicit:
        return kwargs

    for attribute in _COMPATIBILITY_ATTRIBUTES:
        pkg_compat = read_package_value("meta." + attribute)
        if pkg_compat != None:
            kwargs[attribute] = pkg_compat
            return kwargs

    return kwargs

def _fix_kwargs(rule_name: str, kwargs):
    """Apply all package-level defaults and fixes to rule kwargs.

    Args:
        rule_name: The name of the rule being called (e.g., "rust_library", "cxx_binary")
        kwargs: The keyword arguments passed to the rule

    This is the central place to add new package-level defaults that should
    be applied to rules. Add new fixes here as needed, and they can be
    customized per rule type.
    """
    kwargs = _apply_package_compatibility(kwargs)

    # Every target declared through a shim gets a test over its sources; see
    # srclint.bzl. This pops the `srclint` argument the rule itself would
    # reject.
    kwargs = _srclint.attach(rule_name, kwargs)

    return kwargs

# MARK: Basic shims

DEPOT_VERSION = "2025.0+0"

# wrap native.rust_* (or a custom rust rule passed as `fn`), but provide some
# extra default args
def _depot_rust_rule(rule_name: str, fn = None, **kwargs):
    kwargs = _fix_kwargs(rule_name, kwargs)

    edition = kwargs.pop("edition", "2024")

    # Read package version from metadata
    package_version = read_package_value("meta.version")

    env = {
        "DEPOT_VERSION": DEPOT_VERSION,
    }

    # Add package version to env if it exists
    if package_version != None:
        env["DEPOT_PACKAGE_VERSION"] = package_version

    # Merge with user-provided env
    env = env | kwargs.pop("env", {})

    rustc_flags = [
        #'--cfg=buck_build',
    ] + kwargs.pop("rustc_flags", [])

    build_config = read_choice("project", "buildmode", [
        "debug",
        "release",
    ], "debug")

    fn = fn if fn != None else getattr(native, rule_name)
    fn(
        edition = edition,
        env = env,
        rustc_flags = rustc_flags,
        incremental_enabled = build_config == "debug",
        **kwargs
    )

def _depot_rust_library(**kwargs):
    _depot_rust_rule("rust_library", **kwargs)

def _depot_rust_binary(**kwargs):
    allow_cache_upload = kwargs.pop("allow_cache_upload", True)
    kwargs["allow_cache_upload"] = allow_cache_upload
    _depot_rust_rule("rust_binary", **kwargs)

def _use_internal_test_runner(framework: str) -> bool:
    runner = read_root_config("test", "use_internal_runner", "true")
    return runner == "true" or (
        runner != "false" and
        framework in [item.strip() for item in runner.split(",")]
    )

# libtest runs every test on its own thread, sized from RUST_MIN_STACK
# rather than the 8 MiB a main thread gets, and its 2 MiB default is too
# small for a test that interprets or recurses deeply in an unoptimized
# build. Give test threads the main thread's size.
RUST_TEST_STACK_BYTES = 8 * 1024 * 1024

def _depot_rust_test(**kwargs):
    """Define a Rust test using the configured Buck2 test runner."""
    kwargs["env"] = {"RUST_MIN_STACK": str(RUST_TEST_STACK_BYTES)} | kwargs.pop("env", {})
    if _use_internal_test_runner("rust"):
        _depot_rust_rule("rust_test", fn = _rust_test_internal_rule, **kwargs)
    else:
        if kwargs.pop("local_resources", None):
            fail("depot.rust_test: local_resources needs the internal test runner (test.use_internal_runner)")
        _depot_rust_rule("rust_test", **kwargs)

# MARK: Go

# The golang.org/x packages the toolchain builds; see
# buck/toolchains/golang/x/defs.bzl. Every Go target depends on them, so
# their import paths resolve like the standard library's.
_GO_X = "toolchains//golang/x:x"

def _go_kwargs(rule_name: str, kwargs):
    # The platforms turn cgo off for every Go target; see buck/platforms/BUILD.
    # These attributes would turn it back on for one target, or repeat that.
    for attr in ["cgo_enabled", "override_cgo_enabled"]:
        if attr in kwargs:
            fail("{}: cgo is off for every Go target (buck/platforms/BUILD); remove `{}`".format(rule_name, attr))
    kwargs = _fix_kwargs(rule_name, kwargs)
    kwargs["deps"] = kwargs.get("deps", []) + [_GO_X]
    return kwargs

def _depot_go_test(**kwargs):
    """Define a Go test using the configured Buck2 test runner."""
    kwargs = _go_kwargs("go_test", kwargs)
    if _use_internal_test_runner("go"):
        _go_test_internal_rule(**kwargs)
    else:
        native.go_test(**kwargs)

def _depot_dynamic_test(**kwargs):
    """Define a discovery-protocol command test using the configured runner."""
    kwargs = _fix_kwargs("dynamic_test", kwargs)
    if _use_internal_test_runner("dynamic"):
        _dynamic_test_internal_rule(**kwargs)
    else:
        _dynamic_test_external_rule(**kwargs)

def _depot_filecheck_test(**kwargs):
    """Run one tool and check its output against a FileCheck-style file."""
    kwargs = _fix_kwargs("filecheck_test", kwargs)
    _filecheck_test_rule(**kwargs)

def _depot_filecheck_lit(**kwargs):
    """Define lit-style RUN: tests using the configured Buck2 test runner."""
    kwargs = _fix_kwargs("filecheck_lit", kwargs)
    if _use_internal_test_runner("filecheck"):
        _filecheck_lit_internal_rule(**kwargs)
    else:
        _filecheck_lit_external_rule(**kwargs)

def _depot_cxx_library(**kwargs):
    kwargs = _fix_kwargs("cxx_library", kwargs)
    allow_cache_upload = kwargs.pop("allow_cache_upload", True)
    kwargs["allow_cache_upload"] = allow_cache_upload
    native.cxx_library(**kwargs)

def _depot_cxx_binary(**kwargs):
    kwargs = _fix_kwargs("cxx_binary", kwargs)
    allow_cache_upload = kwargs.pop("allow_cache_upload", True)
    kwargs["allow_cache_upload"] = allow_cache_upload
    native.cxx_binary(**kwargs)

def _depot_cxx_genrule(**kwargs):
    _srclint.lint_package()
    native.cxx_genrule(**kwargs)

def _depot_prebuilt_cxx_library(**kwargs):
    kwargs = _fix_kwargs("prebuilt_cxx_library", kwargs)
    allow_cache_upload = kwargs.pop("allow_cache_upload", True)
    kwargs["allow_cache_upload"] = allow_cache_upload
    native.prebuilt_cxx_library(**kwargs)

def _depot_export_file(**kwargs):
    kwargs = _fix_kwargs("export_file", kwargs)
    native.export_file(**kwargs)

def _depot_genrule(**kwargs):
    kwargs = _fix_kwargs("genrule", kwargs)
    native.genrule(**kwargs)

def _depot_filegroup(**kwargs):
    kwargs = _fix_kwargs("filegroup", kwargs)
    native.filegroup(**kwargs)

def _depot_cross_binary(**kwargs):
    kwargs = _fix_kwargs("cross_binary", kwargs)
    _cross_binary_rule(**kwargs)

def _depot_cross_target_binary(**kwargs):
    kwargs = _fix_kwargs("cross_target_binary", kwargs)
    _cross_target_binary_rule(**kwargs)

def _depot_mode_binary(**kwargs):
    kwargs = _fix_kwargs("mode_binary", kwargs)
    _mode_binary_rule(**kwargs)

# MARK: Supplemental rules

def _write_file_impl(ctx: AnalysisContext) -> list[Provider]:
    output = ctx.actions.declare_output(ctx.label.name)
    ctx.actions.write(output, "\n".join(ctx.attrs.contents))
    return [
        DefaultInfo(default_output = output),
    ]

_write_file_rule = rule(
    impl = _write_file_impl,
    attrs = {
        "contents": attrs.list(attrs.string()),
    },
)

def _write_file(**kwargs):
    kwargs = _fix_kwargs("write_file", kwargs)
    _write_file_rule(**kwargs)

def _copy_files_impl(ctx: AnalysisContext) -> list[Provider]:
    srcs = {
        name: src
        for name, src in ctx.attrs.srcs.items()
    }

    outdir = ctx.actions.declare_output(ctx.label.name, dir = True)
    outdir = ctx.actions.copied_dir(
        outdir,
        srcs,
    )

    return [
        DefaultInfo(
            default_output = outdir,
            sub_targets = {
                name: [DefaultInfo(default_output = outdir.project(name))]
                for name in ctx.attrs.srcs.keys()
            },
        ),
    ]

_copy_files_rule = rule(
    impl = _copy_files_impl,
    attrs = {
        "srcs": attrs.dict(attrs.string(), attrs.source()),
    },
)

def _copy_files(**kwargs):
    kwargs = _fix_kwargs("copy_files", kwargs)
    _copy_files_rule(**kwargs)

# The shared Buck2 daemon that .envrc, the Claude settings and CI select. A
# test inherits no BUCK2_* variable, so one that runs buck2 itself takes this
# as its `env`, and its calls join the daemon running the test in the same
# isolation directory. A buck2 outside that daemon could not use the
# checkout's buck-out while the daemon holds it.
_SHARED_DAEMON_ENV = {
    "BUCK2_DAEMON_GROUP": "station",
    "BUCK2_SHARE_DAEMON": "true",
}

def _command_test_impl(ctx: AnalysisContext) -> list[Provider]:
    if ctx.attrs.cmd and ctx.attrs.script:
        fail("command_test: 'cmd' and 'script' arguments are mutually exclusive")

    if not ctx.attrs.cmd and not ctx.attrs.script:
        fail("command_test: either 'cmd' or 'script' must be provided")

    if ctx.attrs.cmd:
        return [
            DefaultInfo(),
            RunInfo(args = cmd_args(ctx.attrs.cmd)),
            ExternalRunnerTestInfo(
                type = "custom",
                command = ctx.attrs.cmd,
                env = ctx.attrs.env,
            ),
        ]
    else:
        script_file = ctx.actions.declare_output("{}.sh".format(ctx.label.name))
        script_content = cmd_args("#!/bin/bash\nset -euo pipefail\n", ctx.attrs.script, delimiter = "")

        # Absolute, because `buck2 test` runs the script from the project root
        # but `buck2 run` from wherever it was typed, and a $(location) or
        # $(exe) path relative to the root breaks in the second.
        ctx.actions.write(script_file, script_content, allow_args = True, absolute = True)

        # The artifacts the script names through $(location) and $(exe) are
        # its inputs even though the command line only names the script;
        # without them a test only works when something else built them.
        command = cmd_args(["bash", script_file], hidden = [ctx.attrs.script])
        return [
            DefaultInfo(default_output = script_file),
            RunInfo(args = command),
            ExternalRunnerTestInfo(
                type = "custom",
                command = [command],
                env = ctx.attrs.env,
            ),
        ]

_command_test_rule = rule(
    impl = _command_test_impl,
    attrs = {
        # See the note on the same attribute in _run_test_rule.
        "ci_srcs": attrs.list(attrs.string(), default = []),
        "cmd": attrs.option(attrs.list(attrs.arg()), default = None),
        # Set for the test under `buck2 test`. Values take macros such as
        # $(location ...).
        "env": attrs.dict(attrs.string(), attrs.arg(), default = {}),
        "script": attrs.option(attrs.arg(), default = None),
    },
)

def _command_test(**kwargs):
    kwargs = _fix_kwargs("command_test", kwargs)
    _command_test_rule(**kwargs)

def _command_impl(ctx: AnalysisContext) -> list[Provider]:
    if (ctx.attrs.cmd == None) == (ctx.attrs.dep == None):
        fail("command: exactly one of 'cmd' and 'dep' must be provided")

    # A `dep` keeps the runnable's own argument list intact. Spelling it
    # `$(exe :dep)` inside `cmd` would not: a macro expands to one argument,
    # so a multi-argument RunInfo would arrive space-joined.
    args = ctx.attrs.cmd if ctx.attrs.cmd else [ctx.attrs.dep[RunInfo].args] + ctx.attrs.args
    return [
        DefaultInfo(),
        RunInfo(args = cmd_args(args)),
    ]

_command_rule = rule(
    impl = _command_impl,
    attrs = {
        "args": attrs.list(attrs.arg(), default = []),
        "cmd": attrs.option(attrs.list(attrs.arg()), default = None),
        "dep": attrs.option(attrs.dep(providers = [RunInfo]), default = None),
    },
)

def _command(**kwargs):
    kwargs = _fix_kwargs("command", kwargs)
    _command_rule(**kwargs)

def _run_test_impl(ctx: AnalysisContext) -> list[Provider]:
    prebuilt = [
        output
        for dep in ctx.attrs.prebuild
        for output in dep[DefaultInfo].default_outputs + dep[DefaultInfo].other_outputs
    ]
    command = [ctx.attrs.dep[RunInfo].args, cmd_args(hidden = prebuilt)] + ctx.attrs.args
    return [
        DefaultInfo(),
        RunInfo(args = cmd_args(command)),
        ExternalRunnerTestInfo(
            type = "custom",
            command = command,
            env = ctx.attrs.env,
        ),
    ]

_run_test_rule = rule(
    impl = _run_test_impl,
    attrs = {
        "args": attrs.list(attrs.arg(), default = []),
        # Read by the target determinator off the target graph, not during
        # analysis: it names the paths whose change should select this test even
        # though they are not declared inputs.
        "ci_srcs": attrs.list(attrs.string(), default = []),
        "dep": attrs.dep(providers = [RunInfo]),
        # See the note on the same attribute in _command_test_rule.
        "env": attrs.dict(attrs.string(), attrs.arg(), default = {}),
        # Targets built before the test starts, as hidden inputs of its
        # command. A test whose nested buck2 builds in the shared daemon
        # names what that build needs here. Otherwise the nested build waits
        # behind the outer command's queue while the test holds one of that
        # command's slots, and a busy `buck2 test` times it out. Unlike a
        # declared input, nothing here is passed to the test; it only finds
        # these targets already built.
        "prebuild": attrs.list(attrs.dep(), default = []),
    },
)

def _run_test(**kwargs):
    kwargs = _fix_kwargs("run_test", kwargs)
    _run_test_rule(**kwargs)

# starlark has no 'rjust', and 'format' does not support padding with
# zeros, so we have to do this manually.
def rjust(s: str, pad: str, width: int) -> str:
    if len(s) >= width:
        return s
    return pad * (width - len(s)) + s

# MARK: Utilities

def _hash_chance(seed: typing.Any, percent: int) -> bool:
    """
    Given a probability `p` to describe an event happening, and input seed `s`,
    return `True` if the event should happen, or `False` otherwise.
    """
    s = seed if isinstance(seed, str) else str(seed)
    h = hash(s)
    h = -h if h < 0 else h
    return (True if (h % 100) < percent else False)

def _hash_chance_ctx(ctx: AnalysisContext, percent: int) -> bool:
    """
    Given a probability `p` to describe an event happening, and input `ctx` object,
    return `True` if the event should happen, or `False` otherwise.
    """
    return _hash_chance(ctx.label, percent = percent)

def _enforce_starlark_memory_limit(bytes: [None, int] = None):
    """
    Set the peak memory usage for a BUILD file. This is mostly useful as a diagnostic tool when
    writing BUILD files since it can be included conveniently; it is not intended to be used
    everywhere all the time, at least not for now.
    """
    root_config_value = read_config("buck2", "default_starlark_peak_memory")
    if root_config_value != None:
        root_config_value = int(root_config_value)
    else:
        root_config_value = 0

    bytes = bytes if bytes != None else root_config_value

    if bytes > 0:
        set_starlark_peak_allocated_byte_limit(bytes)

# Easier setting of constraints and values
def _constraint(**kwargs):
    _srclint.lint_package()
    native.constraint(**kwargs)

def _alias(**kwargs):
    _srclint.lint_package()
    native.alias(**kwargs)

def _config_setting(**kwargs):
    _srclint.lint_package()
    native.config_setting(**kwargs)

def _toolchain_alias(**kwargs):
    _srclint.lint_package()
    native.toolchain_alias(**kwargs)

# Downloads take the package compatibility default like everything else:
# a package pinned to one cpu (wolfi, minimos) fetches archives built for
# it, and a host that can't use the archive shouldn't fetch it either.
def _http_archive(**kwargs):
    kwargs = _fix_kwargs("http_archive", kwargs)
    native.http_archive(**kwargs)

def _http_file(**kwargs):
    kwargs = _fix_kwargs("http_file", kwargs)
    native.http_file(**kwargs)

def _git_fetch(**kwargs):
    kwargs = _fix_kwargs("git_fetch", kwargs)

    # Not native.git_fetch: that runs the host's `git` with the host's git
    # configuration. This one fetches with git-fetch (buck/tools/git-fetch).
    _git_fetch_rule(**kwargs)

def _test_suite(**kwargs):
    kwargs = _fix_kwargs("test_suite", kwargs)
    native.test_suite(**kwargs)

# MARK: UV Python toolchain wrappers

def _depot_uv_python_binary(**kwargs):
    """Wrapper for uv.python_binary that applies package defaults."""
    kwargs = _fix_kwargs("uv_python_binary", kwargs)

    # Preserve the automatic lint test behavior from the original
    name = kwargs.get("name")
    tests = kwargs.pop("tests", [])
    lint_test = ":{}[lint]".format(name)
    if lint_test not in tests:
        tests = tests + [lint_test]
    _uv_impl.python_binary(tests = tests, **kwargs)

def _depot_uv_python_test(**kwargs):
    """Wrapper for uv.python_test that applies package defaults."""
    kwargs = _fix_kwargs("uv_python_test", kwargs)
    _uv_impl.python_test(**kwargs)

def _depot_uv_tool_format(**kwargs):
    """Wrapper for uv.tool_format that applies package defaults."""
    kwargs = _fix_kwargs("uv_tool_format", kwargs)
    _uv_impl.tool_format(**kwargs)

# MARK: C# toolchain wrappers

def _depot_csharp_library(**kwargs):
    """Wrapper for csharp.library that applies package defaults."""
    kwargs = _fix_kwargs("csharp_library", kwargs)
    _csharp.library(**kwargs)

def _depot_csharp_binary(**kwargs):
    """Wrapper for csharp.binary that applies package defaults."""
    kwargs = _fix_kwargs("csharp_binary", kwargs)
    _csharp.binary(**kwargs)

def _depot_csharp_test(**kwargs):
    """Wrapper for csharp.test that applies package defaults."""
    kwargs = _fix_kwargs("csharp_test", kwargs)
    _csharp.test(**kwargs)

def _depot_csharp_xunit_test(name: str, srcs, deps = [], **kwargs):
    """A csharp.test whose srcs hold xunit v2 tests ([Fact], [Theory]) and no
    Main; the entry point is toolchains//csharp/xunit:Main.cs. Arguments after
    `--` under `buck2 run` select tests by substring of their names.

    xunit finds and calls tests by reflection, so the profile is a JIT one
    whatever the configuration says."""
    kwargs.setdefault("profile", "jit")
    _depot_csharp_test(
        name = name,
        srcs = srcs + ["toolchains//csharp/xunit:Main.cs"],
        main = "XunitMain",
        deps = deps + [
            "third-party//csharp:xunit.assert",
            "third-party//csharp:xunit.extensibility.core",
            "third-party//csharp:xunit.extensibility.execution",
            "third-party//csharp:xunit.runner.utility",
        ],
        **kwargs
    )

def _depot_csharp_prebuilt_library(**kwargs):
    """Wrapper for csharp.prebuilt_library that applies package defaults."""
    kwargs = _fix_kwargs("csharp_prebuilt_library", kwargs)
    _csharp.prebuilt_library(**kwargs)

def _depot_csharp_reference_assembly(**kwargs):
    """Wrapper for csharp.reference_assembly that applies package defaults."""
    kwargs = _fix_kwargs("csharp_reference_assembly", kwargs)
    _csharp.reference_assembly(**kwargs)

# MARK: Lean toolchain wrappers

# The Lean macros emit C++ targets for the generated code; those go through
# the depot wrappers like any other C++ target.

def _depot_lean_library(**kwargs):
    kwargs = _fix_kwargs("lean_library", kwargs)
    _lean.library(cxx_library = _depot_cxx_library, **kwargs)

def _depot_lean_binary(**kwargs):
    kwargs = _fix_kwargs("lean_binary", kwargs)
    _lean.binary(cxx_binary = _depot_cxx_binary, **kwargs)

def _depot_lean_test(**kwargs):
    kwargs = _fix_kwargs("lean_test", kwargs)
    _lean.test(cxx_binary = _depot_cxx_binary, **kwargs)

# MARK: Public API

shims = struct(
    rust_library = _depot_rust_library,
    rust_binary = _depot_rust_binary,
    rust_test = _depot_rust_test,
    go_binary = lambda **kwargs: native.go_binary(**_go_kwargs("go_binary", kwargs)),
    go_library = lambda **kwargs: native.go_library(**_go_kwargs("go_library", kwargs)),
    go_test = _depot_go_test,
    erlang_app = lambda **kwargs: native.erlang_app(**_fix_kwargs("erlang_app", kwargs)),
    erlang_test = lambda **kwargs: native.erlang_test(**_fix_kwargs("erlang_test", kwargs)),
    erlang_escript = lambda **kwargs: native.erlang_escript(**_fix_kwargs("erlang_escript", kwargs)),
    python_binary = lambda **kwargs: native.python_binary(**_fix_kwargs("python_binary", kwargs)),
    python_library = lambda **kwargs: native.python_library(**_fix_kwargs("python_library", kwargs)),
    # Only for tools the build needs before the python toolchain can be used;
    # everything else wants python_binary/python_library above.
    python_bootstrap_binary = lambda **kwargs: native.python_bootstrap_binary(**_fix_kwargs("python_bootstrap_binary", kwargs)),
    python_bootstrap_library = lambda **kwargs: native.python_bootstrap_library(**_fix_kwargs("python_bootstrap_library", kwargs)),
    cxx_library = _depot_cxx_library,
    prebuilt_cxx_library = _depot_prebuilt_cxx_library,
    cxx_binary = _depot_cxx_binary,
    cxx_genrule = _depot_cxx_genrule,
    tar_file = lambda **kwargs: _tar_file(**_fix_kwargs("tar_file", kwargs)),
    oci = struct(
        pull = lambda **kwargs: _oci_pull(**_fix_kwargs("oci_pull", kwargs)),
        push = lambda **kwargs: _oci_push(**_fix_kwargs("oci_push", kwargs)),
        image = lambda **kwargs: _oci_image(**_fix_kwargs("oci_image", kwargs)),
        archive = lambda **kwargs: _oci_archive(**_fix_kwargs("oci_archive", kwargs)),
        container_test = lambda **kwargs: _oci_container_test(**_fix_kwargs("oci_container_test", kwargs)),
        native_binary_layer = lambda **kwargs: _native_binary_layer(**_fix_kwargs("native_binary_layer", kwargs)),
        native_binary_image = lambda **kwargs: _oci_native_binary_image(**_fix_kwargs("oci_native_binary_image", kwargs)),
        unpack = lambda **kwargs: _oci_unpack(**_fix_kwargs("oci_unpack", kwargs)),
        repack = lambda **kwargs: _oci_repack(**_fix_kwargs("oci_repack", kwargs)),
        index = lambda **kwargs: _oci_index(**_fix_kwargs("oci_index", kwargs)),
    ),
    uv = struct(
        python_binary = _depot_uv_python_binary,
        python_test = _depot_uv_python_test,
        tool_format = _depot_uv_tool_format,
    ),
    lean = struct(
        library = _depot_lean_library,
        binary = _depot_lean_binary,
        test = _depot_lean_test,
    ),
    csharp = struct(
        library = _depot_csharp_library,
        binary = _depot_csharp_binary,
        test = _depot_csharp_test,
        xunit_test = _depot_csharp_xunit_test,
        prebuilt_library = _depot_csharp_prebuilt_library,
        reference_assembly = _depot_csharp_reference_assembly,
        nuget_archive = _csharp.nuget_archive,
    ),
    deno = _deno,
    write_file = _write_file,
    copy_files = _copy_files,
    export_file = _depot_export_file,
    genrule = _depot_genrule,
    filegroup = _depot_filegroup,
    cross_binary = _depot_cross_binary,
    cross_target_binary = _depot_cross_target_binary,
    mode_binary = _depot_mode_binary,
    constraint = _constraint,
    alias = _alias,
    command_alias = lambda **kwargs: native.command_alias(**_fix_kwargs("command_alias", kwargs)),
    config_setting = _config_setting,
    toolchain_alias = _toolchain_alias,
    command_test = _command_test,
    lint_files = _srclint.lint_files,
    lint_package = _srclint.lint_package,
    run_test = _run_test,
    shared_daemon_env = _SHARED_DAEMON_ENV,
    dynamic_test = _depot_dynamic_test,
    filecheck = struct(
        test = _depot_filecheck_test,
        lit = _depot_filecheck_lit,
    ),
    command = _command,
    rjust = rjust,
    chance = _hash_chance,
    chance_ctx = _hash_chance_ctx,
    starlark_memory_limit = _enforce_starlark_memory_limit,
    modifiers = struct(
        conditional = conditional_modifier,
    ),
    select = native.select,
    http_archive = _http_archive,
    http_file = _http_file,
    git_fetch = _git_fetch,
    test_suite = _test_suite,
)
