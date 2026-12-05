# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

"""Lean 4 toolchain and build rules.

Lean is driven directly, one action per module, with no Lake. A library's
sources are parsed for their imports by one `lean --deps-json` action, and
a dynamic action (`dynamic_actions`, run by `dynamic_output_new`) reads
that import graph, and takes the resolved graphs of the library's direct
Lean dependencies as the dynamic values their own dynamic actions returned
(`LeanGraphInfo`), to lay out the per-module actions. It runs once the
import headers are parsed, before anything compiles, and each module's
action takes only the artifacts of the modules it imports. So a module
compiles as soon as its imports are done, whichever targets they live in:
`tests:granular` queries the action graph behind one module of a library
and checks that the dependency's unrelated module is not in it.

The per-module actions:

  elab   `lean --setup` produces the module's .olean files, .ilean, IR
         and C. The setup file maps every module in the import closure to
         the exact files Buck built for it, so there is no LEAN_PATH and
         no search; stdlib modules come from the toolchain's own lib/lean.
  ir     with `split_codegen`, a `module` file's elab action stops at the
         .olean files and `leanir` produces .ir.sig, .ir and the C code
         afterwards (compiler.postponeCompile). An importer that is
         itself a `module` then elaborates without waiting for its
         imports' code generation. This is experimental in Lean, and see
         `split_codegen` for where it fails.

The generated C goes to an ordinary `cxx_library` (or `cxx_binary`) built
with the C++ toolchain, which links against `toolchains//lean:runtime`.
Lean code therefore links into C++ and Rust programs, and C++ libraries
can implement `@[extern]` declarations, through plain `deps`.

`lean_library` returns the C++ library's providers along with
LeanLibraryInfo, the per-module artifacts the Lean side needs.
"""

load("@prelude//cxx:cxx_toolchain_types.bzl", "CxxToolchainInfo", "LinkerType")
load("@prelude//cxx:linker.bzl", "get_link_whole_args")
load("@prelude//linking:link_info.bzl", "LinkStrategy", "MergedLinkInfo", "get_link_args_for_strategy", "unpack_link_args")

# What `leanc --print-cflags` passes when compiling generated C, minus its
# -I flag. The toolchain check fails if the installed Lean disagrees.
LEAN_C_FLAGS = [
    "-fstack-clash-protection",
    "-ffp-contract=off",
    "-fdata-sections",
    "-ffunction-sections",
    "-fPIC",
    "-fvisibility=hidden",
]

# Generated C is compiled the way Lake compiles it on every non-Windows
# platform (LEAN_EXPORTING objects, even in executables), and its warnings
# are not ours to fix.
LEAN_C_COMPILE_FLAGS = LEAN_C_FLAGS + [
    "-DLEAN_EXPORTING",
    "-w",
]

def _release_flags():
    """What a release build adds to the generated C, as Lake's release build
    type does: `-O3` comes with the C++ toolchain's flags in that mode, and
    `NDEBUG` turns off the runtime's assertions, `lean.h`'s checks on every
    constructor field and array access, which slow an allocating program
    by a quarter."""
    return select({
        "mode//:build-mode[debug]": [],
        "mode//:build-mode[release]": ["-DNDEBUG"],
    })

# Root namespaces of the modules shipped in the toolchain's lib/lean. An
# import under one of these that no dependency provides is left to Lean,
# which finds it next to its own binary.
STDLIB_ROOTS = [
    "Init",
    "Lake",
    "LakeMain",
    "Lean",
    "LeanChecker",
    "LeanExport",
    "LeanIR",
    "Leanc",
    "Std",
]

RUNTIME = "toolchains//lean:runtime"

# MARK: Providers

LeanToolchainInfo = provider(
    doc = "The Lean toolchain found on PATH",
    fields = {
        # RunInfo of the action helper (tool.py)
        "tool": provider_field(typing.Any),
        # Output of the toolchain check. Every Lean action takes it as an
        # input, so a different Lean build changes every action key.
        "stamp": provider_field(typing.Any),
    },
)

LeanModule = record(
    name = field(str),
    src = field(Artifact),
    # NAME.olean, NAME.olean.server, NAME.olean.private, NAME.ilean
    elab = field(Artifact),
    # NAME.ir.sig, which is all that leanir needs from an import
    sig = field(Artifact),
    # NAME.ir, which the interpreter needs from `meta` imports and
    # non-module importers
    ir = field(Artifact),
    c = field(Artifact),
    # The module's code as a shared object, which the other modules of a
    # precompiled target load when they import it
    shared = field(Artifact | None, default = None),
)

LeanGraphInfo = provider(
    doc = "A Lean library's import graph, resolved; what its importers' dynamic actions read",
    fields = {
        # Every module reachable from the library, its own included, to its
        # header as `tool.py deps` writes it: {"isModule": bool, "imports":
        # [{"module": str, "meta": bool, "all": bool}, ...]}
        "graph": provider_field(typing.Any),
        # Every module reachable from the library to the sorted names of the
        # non-stdlib modules it imports, directly or not
        "closures": provider_field(typing.Any),
    },
)

LeanLibraryInfo = provider(
    doc = "Lean modules and everything they import",
    fields = {
        "package": provider_field(str),
        "options": provider_field(typing.Any),
        # Names of this library's own modules
        "own": provider_field(list[str]),
        # Every module reachable through deps, this library's included,
        # keyed by module name
        "modules": provider_field(typing.Any),
        # This library's LeanGraphInfo, as the dynamic value the compile
        # action of each importer takes. It resolves once this library's
        # import headers are parsed, not once its modules compile.
        "graph": provider_field(DynamicValue),
        # Import graphs (JSON, written by `tool.py deps`) of this library and
        # every library reachable through deps, for the language server
        "graphs": provider_field(list[Artifact]),
        # Shared objects of precompiled libraries that this library's modules
        # load while elaborating, in load order
        "dynlibs": provider_field(list[Artifact]),
        # What a module of a precompiled target loads before the shared
        # objects of the target's own modules it imports. Every Lean library
        # under the target, then the target's @[extern] code.
        "local_dynlibs": provider_field(list[Artifact]),
    },
)

LeanDynlibInfo = provider(
    doc = "The shared objects a Lean library's importers load while elaborating",
    fields = {
        # This library's shared object after those of every Lean library it
        # depends on, which is everything loading it takes
        "closure": provider_field(list[Artifact]),
        # What an importer loads: the closure of every precompiled library
        # reachable from here, dependencies first
        "importers": provider_field(list[Artifact]),
    },
)

# MARK: Toolchain

def _lean_toolchain_check_impl(ctx: AnalysisContext) -> list[Provider]:
    cflags = ctx.actions.declare_output("cflags.txt")
    ldflags = ctx.actions.declare_output("ldflags.txt")
    ctx.actions.run(
        cmd_args(
            ctx.attrs.tool[RunInfo],
            "toolchain",
            "--nix-expr",
            ctx.attrs.nix_expr,
            ["--expect-cflag=" + flag for flag in LEAN_C_FLAGS],
            cmd_args(ctx.attrs._cxx_toolchain[CxxToolchainInfo].linker_info.linker, format = "--cxx={}"),
            "--cflags-out",
            cflags.as_output(),
            "--ldflags-out",
            ldflags.as_output(),
            hidden = ctx.attrs.nix_lock,
        ),
        category = "lean_toolchain",
        # The answer depends on the PATH of the machine running Buck, and
        # holds Nix store paths. Never take it from, or give it to, the
        # shared cache.
        local_only = True,
        allow_cache_upload = False,
    )
    return [
        DefaultInfo(
            default_outputs = [cflags, ldflags],
            sub_targets = {
                "cflags": [DefaultInfo(default_output = cflags)],
                "ldflags": [DefaultInfo(default_output = ldflags)],
            },
        ),
    ]

lean_toolchain_check = rule(
    impl = _lean_toolchain_check_impl,
    attrs = {
        # The Nix expression that builds the Lean in the dev shell; its
        # `version` is the one `lean --version` must report.
        "nix_expr": attrs.source(),
        "nix_lock": attrs.source(),
        "tool": attrs.exec_dep(providers = [RunInfo]),
        "_cxx_toolchain": attrs.toolchain_dep(default = "toolchains//:cxx", providers = [CxxToolchainInfo]),
    },
)

def _lean_toolchain_impl(ctx: AnalysisContext) -> list[Provider]:
    return [
        DefaultInfo(),
        LeanToolchainInfo(
            tool = ctx.attrs.tool[RunInfo],
            stamp = ctx.attrs.check[DefaultInfo].sub_targets["cflags"][DefaultInfo].default_outputs[0],
        ),
    ]

lean_toolchain = rule(
    impl = _lean_toolchain_impl,
    attrs = {
        "check": attrs.dep(),
        "tool": attrs.exec_dep(providers = [RunInfo]),
    },
    is_toolchain_rule = True,
)

def _cxx_toolchain_for_exec_impl(ctx: AnalysisContext) -> list[Provider]:
    return [DefaultInfo(), ctx.attrs._cxx_toolchain[CxxToolchainInfo]]

# The C++ toolchain, as something an exec_dep can name; buck2 takes a
# toolchain rule only through toolchain_dep, which follows the target's
# configuration. Shared objects that the lean process loads build with it.
cxx_toolchain_for_exec = rule(
    impl = _cxx_toolchain_for_exec_impl,
    attrs = {
        "_cxx_toolchain": attrs.toolchain_dep(default = "toolchains//:cxx", providers = [CxxToolchainInfo]),
    },
)

# MARK: Modules

def module_name(src: str, root: str) -> str:
    """`Foo/Bar.lean` under `root` is module `Foo.Bar`."""
    path = src
    if root:
        prefix = root.rstrip("/") + "/"
        if not path.startswith(prefix):
            fail("source {} is not under root {}".format(src, root))
        path = path[len(prefix):]
    if not path.endswith(".lean"):
        fail("source {} does not end in .lean".format(src))
    return path[:-len(".lean")].replace("/", ".")

def _modules(srcs: list[str], root: str) -> dict[str, str]:
    modules = {}
    for src in srcs:
        name = module_name(src, root)
        if name in modules:
            fail("module {} comes from both {} and {}".format(name, modules[name], src))
        modules[name] = src
    return modules

def _is_stdlib(name: str) -> bool:
    return name.split(".")[0] in STDLIB_ROOTS

def _import_arg(module: LeanModule, with_ir: bool, for_leanir: bool = False) -> cmd_args:
    if for_leanir:
        dirs = [module.elab, module.sig]
    elif with_ir:
        dirs = [module.elab, module.sig, module.ir]
    else:
        dirs = [module.elab]
    return cmd_args("--import=", module.name, "=", cmd_args(dirs, delimiter = ","), delimiter = "")

def _topo(names: list[str], graph: dict) -> list[str]:
    """`names` ordered so that each comes after those of them it imports."""
    wanted = {n: True for n in names}
    pending = {n: [i["module"] for i in graph[n]["imports"] if i["module"] in wanted] for n in names}
    order = []
    for _ in range(len(names) + 1):
        ready = sorted([n for n, deps in pending.items() if not [d for d in deps if d in pending]])
        if not ready:
            break
        for n in ready:
            order.append(n)
            pending.pop(n)
    if pending:
        fail("import cycle among {}".format(sorted(pending.keys())))
    return order

def _plugin_flags(linker_type: LinkerType) -> list[str]:
    """Link flags for a shared object that the lean process loads.

    Such an object leaves the Lean symbols it does not define to the process.
    An ELF shared object may; a Mach-O one has to say so.
    """
    if linker_type == LinkerType("darwin"):
        return ["-Wl,-undefined,dynamic_lookup"]
    return []

def _precompile_externs(ctx: AnalysisContext, plugin_infos: list) -> list[Artifact]:
    """What a module of a precompiled target loads before the shared objects
    of the target's own modules: those of every Lean library under the
    target, then one holding the target's @[extern] C code.

    That code gets an object of its own rather than going into each module's,
    which would define its symbols (and any state) once per module. Like the
    modules' objects, it is built for the machine running Lean.
    """
    cxx = ctx.attrs._exec_cxx_toolchain[CxxToolchainInfo]
    local = _ordered([lib for d in plugin_infos for lib in d.closure])
    externs = [d[MergedLinkInfo] for d in ctx.attrs.plugin_deps if LeanLibraryInfo not in d and MergedLinkInfo in d]
    if externs:
        shared = ctx.actions.declare_output("shared", "externs.so")
        args = get_link_args_for_strategy(ctx.actions, ctx.label, cxx.linker_info, externs, LinkStrategy("static_pic"), False, None)
        if cxx.linker_info.type == LinkerType("darwin"):
            # ld64 cannot end a whole-archive span, but every archive here
            # is to be linked whole.
            whole = ["-Wl,-all_load", unpack_link_args(args)]
        else:
            whole = ["-Wl,--whole-archive", unpack_link_args(args), "-Wl,--no-whole-archive"]
        ctx.actions.run(
            cmd_args(
                cxx.linker_info.linker,
                cxx.linker_info.linker_flags,
                "-shared",
                _plugin_flags(cxx.linker_info.type),
                "-o",
                shared.as_output(),
                whole,
            ),
            category = "lean_externs_plugin",
        )
        local.append(shared)
    return local

def _precompile_modules(ctx: AnalysisContext, toolchain: LeanToolchainInfo, own: list[LeanModule]):
    """Compile each module's C on its own into a shared object."""
    cxx = ctx.attrs._exec_cxx_toolchain[CxxToolchainInfo]
    for m in own:
        ctx.actions.run(
            cmd_args(
                cxx.c_compiler_info.compiler,
                cxx.c_compiler_info.compiler_flags,
                LEAN_C_COMPILE_FLAGS,
                cmd_args(toolchain.stamp, format = "@{}"),
                "-shared",
                _plugin_flags(cxx.linker_info.type),
                "-o",
                m.shared.as_output(),
                m.c,
            ),
            category = "lean_module_plugin",
            identifier = m.name,
        )

def _compile_impl(
        actions: AnalysisActions,
        graph: ArtifactValue,
        deps: list[ResolvedDynamicValue],
        outputs: dict[str, tuple],
        srcs: dict[str, Artifact],
        shared: dict[str, Artifact],
        modules: dict[str, LeanModule],
        toolchain: LeanToolchainInfo,
        package: str,
        options_json: str,
        lean_flags: list[str],
        split_codegen: bool,
        allow_sorry: bool,
        precompile: bool,
        dynlibs: list[Artifact],
        local_dynlibs: list[Artifact]) -> list[Provider]:
    """The per-module actions of a `lean_modules` target, laid out from its
    import graph (`graph`, the output of `tool.py deps`) and the resolved
    graphs of its direct Lean dependencies (`deps`, their `LeanGraphInfo`).

    `outputs` has, per own module, its elab, sig, ir and C outputs;
    `modules` has the dependencies' modules, whose artifacts are inputs
    here. Returns this target's `LeanGraphInfo` for its importers.
    """
    import_graph = {}
    closures = {}
    for dep in deps:
        info = dep.providers[LeanGraphInfo]
        import_graph.update(info.graph)
        closures.update(info.closures)
    import_graph.update(graph.read_json())

    own = {}
    for name, (elab, sig, ir, c) in outputs.items():
        own[name] = LeanModule(
            name = name,
            src = srcs[name],
            elab = elab.as_input(),
            sig = sig.as_input(),
            ir = ir.as_input(),
            c = c.as_input(),
            shared = shared.get(name),
        )
    all_modules = dict(modules)
    all_modules.update(own)

    # Each own module's closure from those of its imports, which are either a
    # dependency's (resolved already) or an own module's earlier in import
    # order. `_topo` reports an import cycle among the own modules. The
    # actions are declared in the same order, since one taking an own
    # module's output as an input needs the action producing it declared.
    order = _topo(own.keys(), import_graph)
    for name in order:
        closure = {}
        for i in import_graph[name]["imports"]:
            dep = i["module"]
            if dep not in all_modules:
                if _is_stdlib(dep):
                    continue
                fail("module {} imports {}, which no dependency of this target provides".format(name, dep))
            closure[dep] = True
            for below in closures[dep]:
                closure[below] = True
        closures[name] = sorted(closure.keys())

    for name in order:
        m = own[name]
        header = import_graph[name]
        closure = [all_modules[dep] for dep in closures[name]]
        elab_out, sig_out, ir_out, c_out = outputs[name]

        # Native code for the target's own modules this one imports, after
        # everything that code refers to.
        module_dynlibs = dynlibs
        local = [dep.name for dep in closure if dep.name in own]
        if precompile and local:
            module_dynlibs = _ordered(local_dynlibs + [own[dep].shared for dep in _topo(local, import_graph)])

        # The interpreter runs imported code for `meta` and `import all`
        # imports, and for anything a non-module file elaborates; those need
        # the IR of everything below them. So does generating code in the
        # elab action, which inlines and specializes imported definitions.
        # Only a split `module` file goes without.
        split = header["isModule"] and split_codegen
        needs_ir = not split
        for i in header["imports"]:
            if i["meta"] or i["all"]:
                needs_ir = True

        elab = cmd_args(
            toolchain.tool,
            "elab",
            "--module",
            name,
            "--package",
            package,
            "--options",
            options_json,
            "--src",
            m.src,
            "--elab-out",
            elab_out,
            [_import_arg(dep, needs_ir) for dep in closure],
            ["--lean-flag=" + flag for flag in lean_flags],
            cmd_args(module_dynlibs, format = "--dynlib={}"),
            hidden = toolchain.stamp,
        )
        if allow_sorry:
            elab.add("--allow-sorry")
        if split:
            elab.add("--postpone")
        else:
            elab.add("--c-out", c_out, "--empty-dir", sig_out, "--empty-dir", ir_out)
        actions.run(elab, category = "lean_elab", identifier = name)

        if split:
            actions.run(
                cmd_args(
                    toolchain.tool,
                    "ir",
                    "--module",
                    name,
                    "--package",
                    package,
                    "--options",
                    options_json,
                    "--self-dir",
                    m.elab,
                    "--sig-out",
                    sig_out,
                    "--ir-out",
                    ir_out,
                    "--c-out",
                    c_out,
                    [_import_arg(dep, True, for_leanir = True) for dep in closure],
                    hidden = toolchain.stamp,
                ),
                category = "lean_ir",
                identifier = name,
            )

    return [LeanGraphInfo(graph = import_graph, closures = closures)]

# The compile step of a `lean_modules` target. Only `graph` is read before it
# runs, and the dependencies' dynamic values resolve as soon as their own
# compile steps have run (not once their modules have compiled); the
# artifacts in `modules`, `shared`, `dynlibs` and `local_dynlibs` are inputs
# of the actions declared inside, nothing more.
_compile = dynamic_actions(
    impl = _compile_impl,
    attrs = {
        "allow_sorry": dynattrs.value(bool),
        "deps": dynattrs.list(dynattrs.dynamic_value()),
        "dynlibs": dynattrs.value(list[Artifact]),
        "graph": dynattrs.artifact_value(),
        "lean_flags": dynattrs.value(list[str]),
        "local_dynlibs": dynattrs.value(list[Artifact]),
        "modules": dynattrs.value(dict[str, LeanModule]),
        "options_json": dynattrs.value(str),
        # Module name to (elab, sig, ir, c)
        "outputs": dynattrs.dict(str, dynattrs.tuple(dynattrs.output(), dynattrs.output(), dynattrs.output(), dynattrs.output())),
        "package": dynattrs.value(str),
        "precompile": dynattrs.value(bool),
        "shared": dynattrs.value(dict[str, Artifact]),
        "split_codegen": dynattrs.value(bool),
        "srcs": dynattrs.value(dict[str, Artifact]),
        "toolchain": dynattrs.value(LeanToolchainInfo),
    },
)

def _lean_modules_impl(ctx: AnalysisContext) -> list[Provider]:
    toolchain = ctx.attrs._lean_toolchain[LeanToolchainInfo]
    package = ctx.attrs.package or ctx.label.name
    options = dict(ctx.attrs.options)
    if ctx.attrs.warnings_as_errors:
        options["warningAsError"] = True

    dep_infos = [d[LeanLibraryInfo] for d in ctx.attrs.deps if LeanLibraryInfo in d]
    plugin_infos = [d[LeanDynlibInfo] for d in ctx.attrs.plugin_deps if LeanDynlibInfo in d]
    dynlibs = _ordered([lib for d in plugin_infos for lib in d.importers])
    precompile = ctx.attrs.precompile
    dep_modules = {}
    graphs = {}
    for info in dep_infos:
        dep_modules.update(info.modules)
        for g in info.graphs:
            graphs[g] = True

    own = {}
    for name, src in ctx.attrs.modules.items():
        if name in dep_modules:
            fail("module {} is also provided by a dependency".format(name))
        own[name] = LeanModule(
            name = name,
            src = src,
            elab = ctx.actions.declare_output("elab", name, dir = True),
            sig = ctx.actions.declare_output("sig", name, dir = True),
            ir = ctx.actions.declare_output("ir", name, dir = True),
            c = ctx.actions.declare_output("c", name.replace(".", "/") + ".c"),
            shared = ctx.actions.declare_output("shared", "lib{}.so".format(name)) if precompile else None,
        )
    modules = dict(dep_modules)
    modules.update(own)

    local_dynlibs = _precompile_externs(ctx, plugin_infos) if precompile else []

    graph = ctx.actions.declare_output("imports.json")
    ctx.actions.run(
        cmd_args(
            toolchain.tool,
            "deps",
            "--out",
            graph.as_output(),
            [cmd_args("--module=", m.name, "=", m.src, delimiter = "") for m in own.values()],
            hidden = toolchain.stamp,
        ),
        category = "lean_deps",
    )
    dep_graphs = list(graphs.keys())

    graph_value = ctx.actions.dynamic_output_new(_compile(
        graph = graph,
        deps = [info.graph for info in dep_infos],
        outputs = {m.name: (m.elab.as_output(), m.sig.as_output(), m.ir.as_output(), m.c.as_output()) for m in own.values()},
        srcs = {m.name: m.src for m in own.values()},
        shared = {m.name: m.shared for m in own.values() if m.shared},
        modules = dep_modules,
        toolchain = toolchain,
        package = package,
        options_json = json.encode(options),
        lean_flags = ctx.attrs.lean_flags,
        split_codegen = ctx.attrs.split_codegen,
        allow_sorry = ctx.attrs.allow_sorry,
        precompile = precompile,
        dynlibs = dynlibs,
        local_dynlibs = local_dynlibs,
    ))
    if precompile:
        _precompile_modules(ctx, toolchain, own.values())

    sub_targets = {
        "elab": [DefaultInfo(
            default_outputs = [m.elab for m in own.values()],
            sub_targets = {m.name: [DefaultInfo(default_output = m.elab)] for m in own.values()},
        )],
        "imports.json": [DefaultInfo(default_output = graph)],
    }
    for m in own.values():
        sub_targets[m.name] = [DefaultInfo(default_outputs = [m.elab, m.sig, m.ir])]
        if m.shared:
            sub_targets[m.name + ".so"] = [DefaultInfo(default_output = m.shared)]
        sub_targets[m.name + ".c"] = [DefaultInfo(default_output = m.c)]

    return [
        DefaultInfo(
            default_outputs = [m.elab for m in own.values()] + [m.c for m in own.values()],
            sub_targets = sub_targets,
        ),
        LeanLibraryInfo(
            package = package,
            options = options,
            own = list(own.keys()),
            modules = modules,
            graph = graph_value,
            graphs = dep_graphs + [graph],
            dynlibs = dynlibs,
            local_dynlibs = local_dynlibs,
        ),
    ]

lean_modules = rule(
    impl = _lean_modules_impl,
    attrs = {
        # Module name to source file
        "modules": attrs.dict(attrs.string(), attrs.source(), sorted = False),
        # Lean libraries; anything else (the C++ side of an @[extern]) is
        # ignored here and linked by the C++ rules
        "deps": attrs.list(attrs.dep(), default = []),
        # The package id Lean mangles into this library's symbols
        # (lp_<package>_..., initialize_<package>_...). Defaults to the
        # target name.
        "package": attrs.option(attrs.string(), default = None),
        "options": attrs.dict(attrs.string(), attrs.one_of(attrs.bool(), attrs.int(), attrs.string()), default = {}),
        "allow_sorry": attrs.bool(default = False),
        "warnings_as_errors": attrs.bool(default = False),
        # Generate code for `module` files in a separate leanir action. leanir
        # reads only the .ir.sig of what a module imports, and every .ir.sig
        # in the toolchain's own lib/lean is an empty placeholder, since
        # Lean's standard library is not built this way. So code that needs
        # the code generator's data for a stdlib function (for example
        # List.replicate in a fold, "Unknown constant
        # List.replicateTR._redArg") fails here. And code generated this
        # way fails the IR check ("unknown join point") of an importer that
        # generates its own code in one step, so it has to cover a whole
        # import closure. It is off by default.
        "split_codegen": attrs.bool(default = False),
        "lean_flags": attrs.list(attrs.string(), default = []),
        # `deps` again, configured for the machine running Lean: precompiled
        # libraries load into the lean process, so their shared objects are
        # built for it rather than for the target (a fuzzing configuration
        # would leave coverage hooks in them that lean cannot resolve).
        "plugin_deps": attrs.list(attrs.exec_dep(), default = []),
        # Each module's code also becomes a shared object, which the target's
        # other modules load when they import it (Lake's precompileModules).
        # Importers in other targets load lean_library_rule's shared object
        # for the whole library instead.
        "precompile": attrs.bool(default = False),
        "_exec_cxx_toolchain": attrs.exec_dep(default = "toolchains//lean:exec-cxx", providers = [CxxToolchainInfo]),
        "_lean_toolchain": attrs.toolchain_dep(default = "toolchains//:lean", providers = [LeanToolchainInfo]),
    },
)

# MARK: Libraries

def _ordered(artifacts: list[Artifact]) -> list[Artifact]:
    """The artifacts without repeats, each where it first appears."""
    return list({a: True for a in artifacts}.keys())

def _lean_library_impl(ctx: AnalysisContext) -> list[Provider]:
    native = ctx.attrs.native
    cxx = ctx.attrs._cxx_toolchain[CxxToolchainInfo]

    # The library as a shared object for the lean process to load. It holds
    # this library's code and the C/C++ behind its @[extern] functions, and
    # leaves every Lean symbol it does not define (the runtime, the standard
    # library, other Lean libraries) to whatever the process loaded before
    # it. Built only when an importer asks for it.
    shared = ctx.actions.declare_output("lib{}.so".format(ctx.label.name))
    externs = get_link_args_for_strategy(
        ctx.actions,
        ctx.label,
        cxx.linker_info,
        [d[MergedLinkInfo] for d in ctx.attrs.deps if LeanLibraryInfo not in d and MergedLinkInfo in d],
        LinkStrategy("static_pic"),
        False,
        None,
    )
    ctx.actions.run(
        cmd_args(
            cxx.linker_info.linker,
            cxx.linker_info.linker_flags,
            "-shared",
            _plugin_flags(cxx.linker_info.type),
            "-o",
            shared.as_output(),
            get_link_whole_args(cxx.linker_info.type, native[DefaultInfo].sub_targets["static-pic"][DefaultInfo].default_outputs),
            unpack_link_args(externs),
        ),
        category = "lean_plugin",
    )

    dep_dynlibs = [d[LeanDynlibInfo] for d in ctx.attrs.deps if LeanDynlibInfo in d]
    closure = _ordered([lib for d in dep_dynlibs for lib in d.closure] + [shared])
    importers = closure if ctx.attrs.precompile else _ordered([lib for d in dep_dynlibs for lib in d.importers])

    providers = [p for p in native.providers if not isinstance(p, DefaultInfo)]
    providers.append(ctx.attrs.lean[LeanLibraryInfo])
    providers.append(LeanDynlibInfo(closure = closure, importers = importers))
    providers.append(DefaultInfo(
        default_outputs = ctx.attrs.lean[DefaultInfo].default_outputs + native[DefaultInfo].default_outputs,
        sub_targets = {"shared": [DefaultInfo(default_output = shared)]},
    ))
    return providers

lean_library_rule = rule(
    impl = _lean_library_impl,
    attrs = {
        "deps": attrs.list(attrs.dep(), default = []),
        "lean": attrs.dep(providers = [LeanLibraryInfo]),
        "native": attrs.dep(),
        # Importers in other targets load this library (and the Lean
        # libraries under it) as native code while they elaborate, instead
        # of interpreting it. Needed to run its @[extern] functions at
        # elaboration time, and faster for tactics and other metaprograms.
        "precompile": attrs.bool(default = False),
        "_cxx_toolchain": attrs.toolchain_dep(default = "toolchains//:cxx", providers = [CxxToolchainInfo]),
    },
)

# MARK: Tests

def _lean_test_impl(ctx: AnalysisContext) -> list[Provider]:
    toolchain = ctx.attrs._lean_toolchain[LeanToolchainInfo]
    info = ctx.attrs.lean[LeanLibraryInfo]
    own = [info.modules[name] for name in info.own]

    commands = []
    if ctx.attrs.leanchecker:
        commands.append(cmd_args(
            toolchain.tool,
            "check",
            [cmd_args("--import=", m.name, "=", m.elab, delimiter = "") for m in info.modules.values()],
            info.own,
        ))
    if ctx.attrs.binary:
        commands.append(cmd_args(ctx.attrs.binary[RunInfo], ctx.attrs.args))

    # Building the modules is the test of a proof. Elaboration fails on a
    # wrong one, and on `sorry` unless allowed.
    hidden = [m.elab for m in own]
    if not commands:
        commands.append(cmd_args("true"))
    script, _ = ctx.actions.write(
        "{}.sh".format(ctx.label.name),
        ["#!/usr/bin/env bash", "set -euo pipefail"] + [cmd_args(c, delimiter = " ", quote = "shell") for c in commands],
        is_executable = True,
        allow_args = True,
    )
    command = cmd_args(script, hidden = hidden + commands)
    return [
        DefaultInfo(default_outputs = hidden),
        RunInfo(args = command),
        ExternalRunnerTestInfo(
            type = "custom",
            command = [command],
            env = ctx.attrs.env,
        ),
    ]

lean_test_rule = rule(
    impl = _lean_test_impl,
    attrs = {
        "args": attrs.list(attrs.arg(), default = []),
        "binary": attrs.option(attrs.dep(providers = [RunInfo]), default = None),
        "env": attrs.dict(attrs.string(), attrs.arg(), default = {}),
        "lean": attrs.dep(providers = [LeanLibraryInfo]),
        "leanchecker": attrs.bool(default = True),
        "_lean_toolchain": attrs.toolchain_dep(default = "toolchains//:lean", providers = [LeanToolchainInfo]),
    },
)

# MARK: Macros

_SHARED_ATTRS = ["compatible_with", "labels", "target_compatible_with", "visibility"]

_LEAN_ATTRS = ["allow_sorry", "lean_flags", "options", "package", "precompile", "split_codegen", "warnings_as_errors"]

def _split(kwargs: dict, keys: list[str]) -> dict:
    return {k: kwargs.pop(k) for k in keys if k in kwargs}

def _modules_target(name: str, srcs: list[str], root: str, deps: list[str], lean_kwargs: dict, shared: dict) -> list[str]:
    modules = _modules(srcs, root)
    lean_modules(
        name = name,
        modules = modules,
        deps = deps,
        plugin_deps = deps,
        **dict(lean_kwargs, **shared)
    )
    return [":{}[{}.c]".format(name, m) for m in modules.keys()]

def lean_library(
        name: str,
        srcs: list[str],
        deps: list[str] = [],
        root: str = "",
        compiler_flags: list[str] = [],
        cxx_library = None,
        **kwargs):
    """Lean modules, compiled to a C++ library.

    `srcs` are .lean files whose module names follow their paths below
    `root` (a directory relative to this package). `deps` are Lean
    libraries and the C++ libraries implementing any @[extern] functions.
    `compiler_flags` go to the C compiler, after the toolchain's.

    `precompile` runs this library as native code while elaborating its
    importers: those in other targets load the whole library (see
    `lean_library_rule`), its own modules load each other module by module
    (see `lean_modules`). `binary` and `test` take it for the second half.
    The other Lean attributes (`package`, `options`, `allow_sorry`,
    `warnings_as_errors`, `split_codegen`, `lean_flags`) are documented on
    `lean_modules`.
    """
    cxx_library = cxx_library or native.cxx_library
    shared = _split(kwargs, _SHARED_ATTRS)
    lean_kwargs = _split(kwargs, _LEAN_ATTRS)
    lean_kwargs.setdefault("package", name)

    c_srcs = _modules_target(name + "--lean", srcs, root, deps, lean_kwargs, shared)
    cxx_library(
        name = name + "--native",
        srcs = c_srcs,
        deps = deps,
        # C and C++ which call into the library include lean.h, and link with
        # the runtime its code needs, so both are part of its interface. In the
        # Nix shell the compiler wrapper adds Lean's include directory to every
        # compile, which hides a consumer this would otherwise leave without.
        exported_deps = [RUNTIME],
        compiler_flags = LEAN_C_COMPILE_FLAGS + _release_flags() + compiler_flags,
        # Lean's own runtime and standard library are static archives built
        # without -fPIC, so nothing linking them can be a shared object.
        preferred_linkage = "static",
        **shared
    )
    lean_library_rule(
        name = name,
        deps = deps,
        lean = ":{}--lean".format(name),
        native = ":{}--native".format(name),
        precompile = lean_kwargs.get("precompile", False),
        **dict(shared, **kwargs)
    )

def lean_binary(
        name: str,
        srcs: list[str],
        deps: list[str] = [],
        root: str = "",
        compiler_flags: list[str] = [],
        cxx_binary = None,
        **kwargs):
    """A Lean program; one of `srcs` defines `main`.

    Takes the attributes of `lean_library`; the rest go to `cxx_binary`.
    """
    cxx_binary = cxx_binary or native.cxx_binary
    shared = _split(kwargs, _SHARED_ATTRS)
    lean_kwargs = _split(kwargs, _LEAN_ATTRS)
    lean_kwargs.setdefault("package", name)

    c_srcs = _modules_target(name + "--lean", srcs, root, deps, lean_kwargs, shared)
    cxx_binary(
        name = name,
        srcs = c_srcs,
        deps = [RUNTIME] + deps,
        compiler_flags = LEAN_C_COMPILE_FLAGS + _release_flags() + compiler_flags,
        **dict(shared, **kwargs)
    )

def lean_test(
        name: str,
        srcs: list[str],
        deps: list[str] = [],
        root: str = "",
        executable: bool = False,
        leanchecker: bool = True,
        args: list[str] = [],
        env: dict[str, str] = {},
        compiler_flags: list[str] = [],
        cxx_binary = None,
        **kwargs):
    """Lean modules checked as a test.

    The modules elaborate at build time, so a failed proof (or `sorry`,
    unless `allow_sorry`) fails the test. With `leanchecker` (the default)
    the test also replays every declaration its own modules' sources make,
    and everything those use, through the kernel. With `executable`, one of
    `srcs` defines `main`, and the test runs the program with `args` and
    `env` and passes if it exits 0.
    """
    shared = _split(kwargs, _SHARED_ATTRS)
    lean_kwargs = _split(kwargs, _LEAN_ATTRS)
    lean_kwargs.setdefault("package", name)

    lean_target = name + "--lean"
    c_srcs = _modules_target(lean_target, srcs, root, deps, lean_kwargs, shared)
    binary = None
    if executable:
        binary = ":{}--bin".format(name)
        (cxx_binary or native.cxx_binary)(
            name = name + "--bin",
            srcs = c_srcs,
            deps = [RUNTIME] + deps,
            compiler_flags = LEAN_C_COMPILE_FLAGS + _release_flags() + compiler_flags,
            **shared
        )
    lean_test_rule(
        name = name,
        lean = ":" + lean_target,
        binary = binary,
        leanchecker = leanchecker,
        args = args,
        env = env,
        **dict(shared, **kwargs)
    )

lean = struct(
    library = lean_library,
    binary = lean_binary,
    test = lean_test,
)
