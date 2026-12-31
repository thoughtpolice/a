# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

"""Buck rules for instrumented Fozzie binaries and campaigns."""

load("@root//buck/shims:shims.bzl", depot = "shims")

_ENGINE = "root//src/fozzie/engine:fozzie"
_HARNESS = "root//src/fozzie/harness:fozzie"
_RUNTIME = "root//src/fozzie/runtime:runtime"
_MIMALLOC = "third-party//by-name/mi/mimalloc:rust"
_LINUX = "config//os:linux"
_MACOS = "config//os:macos"

# Linux fuzz binaries carry their own libgcc and libstdc++ so they run wherever
# the engine does. Darwin's clang rejects -static-libgcc and links the system
# libc++ regardless.
_SELF_CONTAINED_LINKER_FLAGS = depot.select({
    "config//os:linux": [
        "-static-libgcc",
        "-static-libstdc++",
    ],
    "DEFAULT": [],
})

_FOZZIE_TRANSITION_REFS = {
    "address": "toolchains//cfg/instrumentation:instrumentation[fozzie-asan]",
    "coverage": "toolchains//cfg/instrumentation:instrumentation[fozzie]",
}

def _fozzie_transition_impl(platform: PlatformInfo, refs: struct, attrs: struct) -> PlatformInfo:
    instrumentation = (
        refs.address[ConstraintValueInfo] if attrs.sanitizer == "address" else refs.coverage[ConstraintValueInfo]
    )
    constraints = dict(platform.configuration.constraints)
    constraints[instrumentation.setting.label] = instrumentation
    return PlatformInfo(
        label = platform.label,
        configuration = ConfigurationInfo(
            constraints = constraints,
            values = platform.configuration.values,
        ),
    )

_fozzie_transition = transition(
    impl = _fozzie_transition_impl,
    refs = _FOZZIE_TRANSITION_REFS,
    attrs = ["sanitizer"],
)

def _check_nonnegative(name: str, value: int):
    if value < 0:
        fail("{} must be nonnegative, got {}".format(name, value))

def _fuzz_command(ctx: AnalysisContext, target) -> cmd_args:
    command = cmd_args(ctx.attrs._engine[RunInfo].args)
    command.add("fuzz")
    command.add("--target", target)
    command.add("--target-label", str(ctx.label.raw_target()))
    command.add("--timeout-ms", str(ctx.attrs.timeout_ms))
    command.add("--max-input", str(ctx.attrs.max_input))
    command.add("--feature-capacity", str(ctx.attrs.feature_capacity))
    command.add("--cmp-capacity", str(ctx.attrs.cmp_capacity))
    command.add("--jobs", str(ctx.attrs.jobs))
    command.add("--sanitizer", ctx.attrs.sanitizer)
    if ctx.attrs.expect_finding:
        command.add("--expect-finding")
    command.add("--executor", ctx.attrs.executor)
    command.add("--startup-timeout-ms", str(ctx.attrs.startup_timeout_ms))
    command.add("--max-rss-mb", str(ctx.attrs.max_rss_mb))
    command.add("--malloc-fill-mb", str(ctx.attrs.malloc_fill_mb))
    command.add("--stability-runs", str(ctx.attrs.stability_runs))
    if ctx.attrs.leak_check:
        command.add("--leak-check")
    for source in ctx.attrs.corpus:
        command.add("--corpus", source)
    for source in ctx.attrs.dictionaries:
        command.add("--dictionary", source)
    for name, resource in ctx.attrs.resources.items():
        if name == "" or "=" in name:
            fail("resource names must be nonempty and cannot contain '=', got {!r}".format(name))
        outputs = resource[DefaultInfo].default_outputs
        if len(outputs) != 1:
            fail("resource {} must produce exactly one output, got {}".format(name, len(outputs)))
        hidden = [resource[RunInfo].args] if RunInfo in resource else []
        command.add("--resource", cmd_args(name, outputs[0], delimiter = "=", hidden = hidden))
    return command

def _fozzie_fuzz_binary_impl(ctx: AnalysisContext) -> list[Provider]:
    _check_nonnegative("duration_seconds", ctx.attrs.duration_seconds)
    _check_nonnegative("runs", ctx.attrs.runs)
    _check_nonnegative("jobs", ctx.attrs.jobs)
    _check_nonnegative("test_seed", ctx.attrs.test_seed)
    _check_nonnegative("max_rss_mb", ctx.attrs.max_rss_mb)
    _check_nonnegative("malloc_fill_mb", ctx.attrs.malloc_fill_mb)
    if ctx.attrs.timeout_ms <= 0:
        fail("timeout_ms must be positive, got {}".format(ctx.attrs.timeout_ms))
    if ctx.attrs.startup_timeout_ms <= 0:
        fail("startup_timeout_ms must be positive, got {}".format(ctx.attrs.startup_timeout_ms))
    if ctx.attrs.stability_runs < 1 or ctx.attrs.stability_runs > 10:
        fail("stability_runs must be between 1 and 10, got {}".format(ctx.attrs.stability_runs))
    if ctx.attrs.leak_check and ctx.attrs.sanitizer != "address":
        fail("leak_check requires sanitizer = \"address\"")
    if ctx.attrs.leak_check and ctx.attrs.executor == "persistent":
        fail("leak_check requires executor = \"auto\" or \"fresh\"")
    if ctx.attrs.max_input <= 0:
        fail("max_input must be positive, got {}".format(ctx.attrs.max_input))
    if ctx.attrs.feature_capacity <= 0:
        fail("feature_capacity must be positive, got {}".format(ctx.attrs.feature_capacity))
    if ctx.attrs.cmp_capacity <= 0:
        fail("cmp_capacity must be positive, got {}".format(ctx.attrs.cmp_capacity))
    if ctx.attrs.duration_seconds == 0 and ctx.attrs.runs == 0:
        fail("a fuzz test needs a nonzero duration_seconds or runs budget")

    target_default = ctx.attrs.target[DefaultInfo]
    target_run = ctx.attrs.target[RunInfo]
    outputs = target_default.default_outputs
    if len(outputs) != 1:
        fail("{} must produce exactly one output, got {}".format(
            ctx.attrs.target.label.raw_target(),
            len(outputs),
        ))
    target = outputs[0]

    # The engine receives exactly one executable path, while the target's
    # native RunInfo remains a hidden command dependency. This preserves
    # shared libraries, resources, and launcher-side runtime files without
    # rendering any additional arguments after --target.
    target_arg = cmd_args(target, hidden = target_run)

    # `buck2 run` is an unlimited durable campaign. The caller supplies its
    # destination as `-- --workdir PATH`; omitting it deliberately lets the
    # engine use a temporary directory.
    campaign_command = _fuzz_command(ctx, target_arg)
    campaign_command.add("--duration", "0")
    campaign_command.add("--runs", "0")

    # `buck2 test` is deterministic and bounded. It deliberately omits
    # --workdir so the engine removes successful temporary campaigns and
    # retains any campaign containing a finding or infrastructure failure.
    test_command = _fuzz_command(ctx, target_arg)
    test_command.add("--duration", str(ctx.attrs.duration_seconds))
    test_command.add("--runs", str(ctx.attrs.runs))
    test_command.add("--seed", str(ctx.attrs.test_seed))
    test_command.add("--test-mode")

    return [
        target_default,
        RunInfo(args = campaign_command),
        ExternalRunnerTestInfo(
            type = "fozzie",
            command = [test_command],
            default_executor = CommandExecutorConfig(
                local_enabled = True,
                remote_enabled = False,
                remote_cache_enabled = False,
            ),
            supports_test_execution_caching = False,
        ),
    ]

_fozzie_fuzz_binary = rule(
    impl = _fozzie_fuzz_binary_impl,
    attrs = {
        "_engine": attrs.default_only(attrs.exec_dep(
            default = _ENGINE,
            providers = [RunInfo],
        )),
        "cmp_capacity": attrs.int(default = 4096),
        "corpus": attrs.list(attrs.source(allow_directory = True), default = []),
        "dictionaries": attrs.list(attrs.source(), default = []),
        "duration_seconds": attrs.int(default = 10),
        "feature_capacity": attrs.int(default = 65536),
        "jobs": attrs.int(default = 0),
        "max_input": attrs.int(default = 65536),
        "max_rss_mb": attrs.int(default = 0),
        "malloc_fill_mb": attrs.int(default = 1024),
        "startup_timeout_ms": attrs.int(default = 10000),
        "stability_runs": attrs.int(default = 2),
        "leak_check": attrs.bool(default = False),
        # Files the harness asks for by name. They belong to the wrapper, not
        # the target, so they are built without instrumentation; the engine
        # hands the target their absolute paths.
        "resources": attrs.dict(key = attrs.string(), value = attrs.dep(), default = {}),
        "runs": attrs.int(default = 0),
        "executor": attrs.enum(["auto", "persistent", "fresh"], default = "auto"),
        "sanitizer": attrs.enum(["none", "address"], default = "none"),
        "expect_finding": attrs.bool(default = False),
        "target": attrs.transition_dep(
            cfg = _fozzie_transition,
            providers = [DefaultInfo, RunInfo],
        ),
        "test_seed": attrs.int(default = 0xF0221E),
        "timeout_ms": attrs.int(default = 1000),
    },
)

def _compatibility(binary_kwargs: dict):
    # What the shims would apply: the target's own requirements, else its
    # package's (see pkg.info), to which the host's are added.
    compatible_with = binary_kwargs.pop(
        "target_compatible_with",
        read_package_value("meta.target_compatible_with"),
    )
    if compatible_with == None:
        compatible_with = []
    host = host_info()
    if host.os.is_linux:
        if host.arch.is_aarch64:
            target = "toolchains//cfg/target:target[aarch64-unknown-linux-gnu]"
        elif host.arch.is_x86_64:
            target = "toolchains//cfg/target:target[x86_64-unknown-linux-gnu]"
        else:
            fail("Fozzie does not support this Linux host architecture")
        return compatible_with + [_LINUX, target]
    elif host.os.is_macos:
        if host.arch.is_aarch64:
            target = "toolchains//cfg/target:target[aarch64-apple-darwin]"
        else:
            fail("Fozzie does not support this macOS host architecture")
        return compatible_with + [_MACOS, target]
    elif host.os.is_windows:
        # Requiring two values from the OS constraint makes the local-only
        # executable incompatible without making this module fail to load.
        return compatible_with + [_LINUX, "config//os:windows"]
    else:
        fail("Fozzie does not support this host operating system")

def _require_static(binary_kwargs: dict):
    requested = binary_kwargs.pop("link_style", None)
    if requested != None and requested != "static":
        fail("Fozzie binaries require link_style = \"static\"")

def _declare_wrapper(
        name: str,
        target: str,
        corpus,
        dictionaries,
        resources,
        duration_seconds: int,
        runs: int,
        timeout_ms: int,
        max_input: int,
        feature_capacity: int,
        cmp_capacity: int,
        jobs: int,
        sanitizer: str,
        executor: str,
        startup_timeout_ms: int,
        max_rss_mb: int,
        malloc_fill_mb: int,
        leak_check: bool,
        stability_runs: int,
        test_seed: int,
        expect_finding: bool,
        visibility,
        target_compatible_with):
    kwargs = {
        "name": name,
        "target": target,
        "corpus": corpus,
        "dictionaries": dictionaries,
        "resources": resources,
        "duration_seconds": duration_seconds,
        "runs": runs,
        "timeout_ms": timeout_ms,
        "max_input": max_input,
        "feature_capacity": feature_capacity,
        "cmp_capacity": cmp_capacity,
        "jobs": jobs,
        "sanitizer": sanitizer,
        "executor": executor,
        "startup_timeout_ms": startup_timeout_ms,
        "max_rss_mb": max_rss_mb,
        "malloc_fill_mb": malloc_fill_mb,
        "leak_check": leak_check,
        "stability_runs": stability_runs,
        "test_seed": test_seed,
        "expect_finding": expect_finding,
        "target_compatible_with": target_compatible_with,
    }
    if visibility != None:
        kwargs["visibility"] = visibility
    _fozzie_fuzz_binary(**kwargs)

def cxx_fuzz_binary(
        name: str,
        srcs,
        deps = [],
        corpus = [],
        dictionaries = [],
        resources = {},
        duration_seconds: int = 10,
        runs: int = 0,
        timeout_ms: int = 1000,
        max_input: int = 65536,
        feature_capacity: int = 65536,
        cmp_capacity: int = 4096,
        jobs: int = 0,
        sanitizer: str = "address",
        executor: str = "auto",
        startup_timeout_ms: int = 10000,
        max_rss_mb: int = 0,
        malloc_fill_mb: int = 1024,
        leak_check: bool = False,
        stability_runs: int = 2,
        test_seed: int = 0xF0221E,
        expect_finding: bool = False,
        visibility = None,
        **binary_kwargs):
    """Build a C/C++ `LLVMFuzzerTestOneInput` harness and expose it as a test.

    C and C++ code fuzzes under ASan and UBSan unless `sanitizer = "none"`
    asks for coverage alone, since memory errors in C rarely crash by
    themselves.
    """
    target_compatible_with = _compatibility(binary_kwargs)
    _require_static(binary_kwargs)
    linker_flags = binary_kwargs.pop("linker_flags", []) + _SELF_CONTAINED_LINKER_FLAGS
    target_name = name + "-target"
    depot.cxx_binary(
        name = target_name,
        srcs = srcs,
        deps = deps + [_RUNTIME],
        link_style = "static",
        linker_flags = linker_flags,
        target_compatible_with = target_compatible_with,
        visibility = [],
        **binary_kwargs
    )
    _declare_wrapper(
        name = name,
        target = ":" + target_name,
        corpus = corpus,
        dictionaries = dictionaries,
        resources = resources,
        duration_seconds = duration_seconds,
        runs = runs,
        timeout_ms = timeout_ms,
        max_input = max_input,
        feature_capacity = feature_capacity,
        cmp_capacity = cmp_capacity,
        jobs = jobs,
        sanitizer = sanitizer,
        executor = executor,
        startup_timeout_ms = startup_timeout_ms,
        max_rss_mb = max_rss_mb,
        malloc_fill_mb = malloc_fill_mb,
        leak_check = leak_check,
        stability_runs = stability_runs,
        test_seed = test_seed,
        expect_finding = expect_finding,
        visibility = visibility,
        target_compatible_with = target_compatible_with,
    )

def rust_fuzz_binary(
        name: str,
        srcs,
        deps = [],
        corpus = [],
        dictionaries = [],
        resources = {},
        duration_seconds: int = 10,
        runs: int = 0,
        timeout_ms: int = 1000,
        max_input: int = 65536,
        feature_capacity: int = 65536,
        cmp_capacity: int = 4096,
        jobs: int = 0,
        sanitizer: str = "none",
        executor: str = "auto",
        startup_timeout_ms: int = 10000,
        max_rss_mb: int = 0,
        malloc_fill_mb: int = 1024,
        leak_check: bool = False,
        stability_runs: int = 2,
        test_seed: int = 0xF0221E,
        expect_finding: bool = False,
        visibility = None,
        **binary_kwargs):
    """Build a `#![no_main]` Rust Fozzie harness and expose it as a test."""
    target_compatible_with = _compatibility(binary_kwargs)
    _require_static(binary_kwargs)
    rustc_flags = binary_kwargs.pop("rustc_flags", []) + ["-Cpanic=abort"]
    linker_flags = binary_kwargs.pop("linker_flags", []) + _SELF_CONTAINED_LINKER_FLAGS
    if "crate_root" not in binary_kwargs and type(srcs) == "list" and len(srcs) == 1:
        binary_kwargs["crate_root"] = srcs[0]
    target_name = name + "-target"
    depot.rust_binary(
        name = target_name,
        srcs = srcs,
        deps = deps + [_HARNESS, _RUNTIME, _MIMALLOC],
        link_style = "static",
        linker_flags = linker_flags,
        rustc_flags = rustc_flags,
        target_compatible_with = target_compatible_with,
        visibility = [],
        **binary_kwargs
    )
    _declare_wrapper(
        name = name,
        target = ":" + target_name,
        corpus = corpus,
        dictionaries = dictionaries,
        resources = resources,
        duration_seconds = duration_seconds,
        runs = runs,
        timeout_ms = timeout_ms,
        max_input = max_input,
        feature_capacity = feature_capacity,
        cmp_capacity = cmp_capacity,
        jobs = jobs,
        sanitizer = sanitizer,
        executor = executor,
        startup_timeout_ms = startup_timeout_ms,
        max_rss_mb = max_rss_mb,
        malloc_fill_mb = malloc_fill_mb,
        leak_check = leak_check,
        stability_runs = stability_runs,
        test_seed = test_seed,
        expect_finding = expect_finding,
        visibility = visibility,
        target_compatible_with = target_compatible_with,
    )
