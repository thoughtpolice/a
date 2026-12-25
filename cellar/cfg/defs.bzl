# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# The configurations of the cellar, defined here rather than taken from the
# prelude or the repository. A configuration's constraints and label are hashed
# into the path of every output that names one, and so into the key of every
# action, so whatever can change them can rebuild the whole bootstrap. Only
# this package can.

def _constraint_impl(ctx: AnalysisContext) -> list[Provider]:
    label = ctx.label.raw_target()
    setting = ConstraintSettingInfo(label = label)
    sub_targets = {}
    for name in ctx.attrs.values:
        value = ConstraintValueInfo(setting = setting, label = label.with_sub_target(name))
        sub_targets[name] = [
            DefaultInfo(),
            value,
            ConfigurationInfo(constraints = {label: value}, values = {}),
        ]
    return [DefaultInfo(sub_targets = sub_targets), setting]

constraint = rule(
    doc = "A constraint setting whose values are its sub-targets, as in `:cpu[amd64]`.",
    impl = _constraint_impl,
    attrs = {"values": attrs.list(attrs.string())},
    is_configuration_rule = True,
)

def _never_impl(ctx: AnalysisContext) -> list[Provider]:
    label = ctx.label.raw_target()
    value = ConstraintValueInfo(setting = ConstraintSettingInfo(label = label), label = label)
    return [DefaultInfo(), ConfigurationInfo(constraints = {label: value}, values = {})]

never = rule(
    doc = "A constraint no platform has, for a target that nothing can build.",
    impl = _never_impl,
    attrs = {},
    is_configuration_rule = True,
)

def _platform_impl(ctx: AnalysisContext) -> list[Provider]:
    constraints = {}
    for value in ctx.attrs.constraint_values:
        constraints.update(value[ConfigurationInfo].constraints)
    return [DefaultInfo(), PlatformInfo(
        label = str(ctx.label.raw_target()),
        configuration = ConfigurationInfo(constraints = constraints, values = {}),
    )]

platform = rule(
    doc = "A target platform with exactly `constraint_values`.",
    impl = _platform_impl,
    attrs = {"constraint_values": attrs.list(attrs.dep(providers = [ConfigurationInfo]))},
    is_configuration_rule = True,
)

def _execution_platforms_impl(ctx: AnalysisContext) -> list[Provider]:
    platforms = []
    for cpu, dep in ctx.attrs.platforms.items():
        local = cpu == ctx.attrs.local_cpu
        if not local and not ctx.attrs.remote:
            continue
        settings = {}
        if ctx.attrs.sandbox_mode != "disabled":
            settings["local_sandbox_mode"] = ctx.attrs.sandbox_mode
            if ctx.attrs.sandbox_read_paths != None:
                settings["local_sandbox_read_paths"] = ctx.attrs.sandbox_read_paths
        if ctx.attrs.remote:
            settings |= {
                "remote_cache_enabled": True,
                "remote_dep_file_cache_enabled": True,
                "allow_cache_uploads": ctx.attrs.cache_upload,
                "remote_output_paths": "strict",
                "remote_execution_use_case": "buck2-default",
                "remote_execution_properties": {
                    "OSFamily": "Linux",
                    "Arch": cpu,
                    "container-image": ctx.attrs.container_image,
                },
                "use_limited_hybrid": not local,
            }
        platforms.append(ExecutionPlatformInfo(
            label = dep.label.raw_target(),
            configuration = dep[PlatformInfo].configuration,
            executor_config = CommandExecutorConfig(
                local_enabled = local,
                remote_enabled = ctx.attrs.remote,
                use_windows_path_separators = False,
                **settings
            ),
        ))
    return [DefaultInfo(), ExecutionPlatformRegistrationInfo(platforms = platforms)]

_execution_platforms = rule(impl = _execution_platforms_impl, attrs = {
    "cache_upload": attrs.bool(),
    "container_image": attrs.string(),
    "local_cpu": attrs.option(attrs.string(), default = None),
    "platforms": attrs.dict(attrs.string(), attrs.dep(providers = [PlatformInfo])),
    "remote": attrs.bool(),
    "sandbox_mode": attrs.string(),
    "sandbox_read_paths": attrs.option(attrs.list(attrs.string()), default = None),
})

def execution_platforms(name, platforms):
    """The executors of cellar built as a project of its own.

    The client runs actions of its own CPU, and remote workers those of
    either with buck2_re_client.default_mode = full-remote. Built as a cell
    of the repository, cellar runs on the executors root//buck/platforms
    registers for the same platforms.
    """
    host = host_info()
    read_paths = read_root_config("buck2", "local_sandbox_read_paths", "")
    _execution_platforms(
        name = name,
        cache_upload = read_root_config("buck2_re_client", "cache_upload", "false") == "true",
        container_image = read_root_config("buck2_re_client", "container_image", "empty"),
        local_cpu = ("arm64" if host.arch.is_aarch64 else "amd64") if host.os.is_linux else None,
        platforms = platforms,
        remote = read_root_config("buck2_re_client", "default_mode", "none") == "full-remote",
        sandbox_mode = read_root_config("buck2", "local_sandbox_mode", "disabled"),
        sandbox_read_paths = [path.strip() for path in read_paths.split(",")] if read_paths else None,
    )
