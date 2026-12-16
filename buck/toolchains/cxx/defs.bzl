# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp, Meta Platforms Inc.
# SPDX-License-Identifier: Apache-2.0

# NOTE (aseipp): this is just a copy of the system_cxx_toolchain rule from the
# buck2 prelude, but patched to remove a forced use of `-fuse-ld=lld` for the
# linker, since that doesn't work when linking UEFI binaries via rust's
# `unknown-uefi` toolchains.

load(
    "@prelude//cxx:cxx_toolchain_types.bzl",
    "AsCompilerInfo",
    "AsmCompilerInfo",
    "BinaryUtilitiesInfo",
    "CCompilerInfo",
    "CvtresCompilerInfo",
    "CxxCompilerInfo",
    "CxxInternalTools",
    "CxxPlatformInfo",
    "CxxToolchainInfo",
    "DepTrackingMode",
    "HeaderMode",
    "LinkerInfo",
    "LinkerType",
    "PicBehavior",
    "RcCompilerInfo",
    "RuntimeDependencyHandling",
    "ShlibInterfacesMode",
)
load("@prelude//cxx:debug.bzl", "SplitDebugMode")
load("@prelude//cxx:linker.bzl", "is_pdb_generated")
load("@prelude//decls:common.bzl", "buck")
load("@prelude//linking:link_info.bzl", "LinkOrdering")
load("@prelude//linking:types.bzl", "LinkStyle", "LtoMode")
load("@prelude//os_lookup:defs.bzl", "Os", "OsLookup")

CxxToolsInfo = provider(
    fields = {
        "archiver": provider_field(typing.Any, default = None),
        "archiver_type": provider_field(typing.Any, default = None),
        "asm_compiler": provider_field(typing.Any, default = None),
        "asm_compiler_type": provider_field(typing.Any, default = None),
        "compiler": provider_field(typing.Any, default = None),
        "compiler_type": provider_field(typing.Any, default = None),
        "cvtres_compiler": provider_field(typing.Any, default = None),
        "cxx_compiler": provider_field(typing.Any, default = None),
        "linker": provider_field(typing.Any, default = None),
        "linker_type": LinkerType,
        "rc_compiler": provider_field(typing.Any, default = None),
    },
)

def _legacy_equivalent_cxx_tools_info_windows(ctx: AnalysisContext, default_toolchain: CxxToolsInfo) -> CxxToolsInfo:
    return CxxToolsInfo(
        compiler = default_toolchain.compiler if ctx.attrs.compiler == None or ctx.attrs.compiler == "cl.exe" else ctx.attrs.compiler,
        compiler_type = default_toolchain.compiler_type if ctx.attrs.compiler_type == None else ctx.attrs.compiler_type,
        cxx_compiler = default_toolchain.cxx_compiler if ctx.attrs.compiler == None or ctx.attrs.compiler == "cl.exe" else ctx.attrs.compiler,
        asm_compiler = default_toolchain.asm_compiler,
        asm_compiler_type = default_toolchain.asm_compiler_type,
        rc_compiler = default_toolchain.rc_compiler if ctx.attrs.rc_compiler == None or ctx.attrs.rc_compiler == "rc.exe" else ctx.attrs.rc_compiler,
        cvtres_compiler = default_toolchain.cvtres_compiler if ctx.attrs.cvtres_compiler == None or ctx.attrs.cvtres_compiler == "cvtres.exe" else ctx.attrs.cvtres_compiler,
        archiver = default_toolchain.archiver if ctx.attrs.archiver == None else ctx.attrs.archiver,
        archiver_type = default_toolchain.archiver_type,
        linker = default_toolchain.linker if ctx.attrs.linker == None or ctx.attrs.linker == "link.exe" else ctx.attrs.linker,
        linker_type = default_toolchain.linker_type,
    )

def _legacy_equivalent_cxx_tools_info_non_windows(ctx: AnalysisContext, default_toolchain: CxxToolsInfo) -> CxxToolsInfo:
    return CxxToolsInfo(
        compiler = default_toolchain.compiler if ctx.attrs.compiler == None else ctx.attrs.compiler,
        compiler_type = default_toolchain.compiler_type if ctx.attrs.compiler_type == None else ctx.attrs.compiler_type,
        cxx_compiler = default_toolchain.cxx_compiler if ctx.attrs.cxx_compiler == None else ctx.attrs.cxx_compiler,
        asm_compiler = default_toolchain.asm_compiler if ctx.attrs.compiler == None else ctx.attrs.compiler,
        asm_compiler_type = default_toolchain.asm_compiler_type if ctx.attrs.compiler_type == None else ctx.attrs.compiler_type,
        rc_compiler = default_toolchain.rc_compiler if ctx.attrs.rc_compiler == None else ctx.attrs.rc_compiler,
        cvtres_compiler = default_toolchain.cvtres_compiler if ctx.attrs.cvtres_compiler == None else ctx.attrs.cvtres_compiler,
        archiver = default_toolchain.archiver if ctx.attrs.archiver == None else ctx.attrs.archiver,
        archiver_type = default_toolchain.archiver_type,
        linker = default_toolchain.linker if ctx.attrs.linker == None else ctx.attrs.linker,
        linker_type = default_toolchain.linker_type,
    )

def _system_cxx_toolchain_impl(ctx: AnalysisContext):
    """
    A very simple toolchain that is hardcoded to the current environment.
    """

    os = ctx.attrs._target_os_type[OsLookup].os.value
    arch_name = ctx.attrs._target_os_type[OsLookup].cpu
    cxx_tools_info = ctx.attrs._cxx_tools_info[CxxToolsInfo]
    cxx_tools_info = _legacy_equivalent_cxx_tools_info_windows(ctx, cxx_tools_info) if os == "windows" else _legacy_equivalent_cxx_tools_info_non_windows(ctx, cxx_tools_info)
    target_name = os
    if arch_name:
        target_name += "-" + arch_name
    return _cxx_toolchain_from_cxx_tools_info(ctx, cxx_tools_info, target_name)

def _cxx_tools_info_toolchain_impl(ctx: AnalysisContext):
    return _cxx_toolchain_from_cxx_tools_info(ctx, ctx.attrs.cxx_tools_info[CxxToolsInfo])

def _cxx_toolchain_from_cxx_tools_info(ctx: AnalysisContext, cxx_tools_info: CxxToolsInfo, target_name = "x86_64"):
    os = ctx.attrs._target_os_type[OsLookup].os
    archiver_supports_argfiles = os != Os("macos")

    if os == Os("windows"):
        linker_type = LinkerType("windows")
        binary_extension = "exe"
        object_file_extension = "obj"
        static_library_extension = "lib"
        shared_library_name_default_prefix = ""
        shared_library_name_format = "{}.dll"
        shared_library_versioned_name_format = "{}.dll"
        pic_behavior = PicBehavior("not_supported")
    else:
        binary_extension = ""
        object_file_extension = "o"
        static_library_extension = "a"
        shared_library_name_default_prefix = "lib"
        shared_library_name_format = "{}.so"
        shared_library_versioned_name_format = "{}.so.{}"

        if os == Os("macos"):
            linker_type = LinkerType("darwin")
            pic_behavior = PicBehavior("always_enabled")
        else:
            linker_type = LinkerType("gnu")
            pic_behavior = PicBehavior("supported")

    # config//os still names the host under a transition that only moves the
    # target triple, so the os alone would call a wasm32 link a Darwin or GNU
    # one. The BUILD file says which linker type such a triple really wants.
    if ctx.attrs.linker_type != None:
        linker_type = LinkerType(ctx.attrs.linker_type)
        if linker_type == LinkerType("wasm"):
            binary_extension = "wasm"
            shared_library_name_format = "{}.wasm"
            shared_library_versioned_name_format = "{}.{}.wasm"

            # llvm-ar, the archiver that indexes WebAssembly objects, reads
            # argfiles on every host.
            archiver_supports_argfiles = True

    # Windows has no GNU binutils; LLVM's, which ship with clang-cl, read
    # COFF and PDB as well.
    binutil = (lambda name: "llvm-" + name) if os == Os("windows") else (lambda name: name)

    if cxx_tools_info.compiler_type == "clang":
        llvm_link = RunInfo(args = ["llvm-link"])
    else:
        llvm_link = None

    toolchain = CxxToolchainInfo(
        internal_tools = ctx.attrs._internal_tools[CxxInternalTools],
        linker_info = LinkerInfo(
            linker = _run_info(cxx_tools_info.linker),
            linker_flags = ctx.attrs.link_flags,
            post_linker_flags = ctx.attrs.post_link_flags,
            archiver = _run_info(cxx_tools_info.archiver),
            archiver_type = cxx_tools_info.archiver_type,
            archiver_supports_argfiles = archiver_supports_argfiles,
            generate_linker_maps = False,
            lto_mode = LtoMode("none"),
            type = linker_type,
            link_binaries_locally = True,
            link_libraries_locally = True,
            archive_objects_locally = True,
            use_archiver_flags = True,
            static_dep_runtime_ld_flags = [],
            static_pic_dep_runtime_ld_flags = [],
            shared_dep_runtime_ld_flags = [],
            independent_shlib_interface_linker_flags = [],
            shlib_interfaces = ShlibInterfacesMode("disabled"),
            link_style = LinkStyle(ctx.attrs.link_style),
            link_weight = 1,
            binary_extension = binary_extension,
            object_file_extension = object_file_extension,
            shared_library_name_default_prefix = shared_library_name_default_prefix,
            shared_library_name_format = shared_library_name_format,
            shared_library_versioned_name_format = shared_library_versioned_name_format,
            static_library_extension = static_library_extension,
            force_full_hybrid_if_capable = False,
            # The prelude looks for /DEBUG among flags as a target's
            # linker_flags render, quoted; these are plain strings.
            is_pdb_generated = is_pdb_generated(linker_type, ['"{}"'.format(f) for f in ctx.attrs.link_flags]),
            link_ordering = ctx.attrs.link_ordering,
        ),
        bolt_enabled = False,
        runtime_dependency_handling = RuntimeDependencyHandling("no_symlink"),
        binary_utilities_info = BinaryUtilitiesInfo(
            nm = RunInfo(args = [binutil("nm")]),
            objcopy = RunInfo(args = [binutil("objcopy")]),
            objdump = RunInfo(args = [binutil("objdump")]),
            ranlib = RunInfo(args = [binutil("ranlib")]),
            strip = RunInfo(args = [binutil("strip")]),
            dwp = RunInfo(args = [ctx.attrs.dwp]) if ctx.attrs.dwp else None,
            bolt = None,
        ),
        cxx_compiler_info = CxxCompilerInfo(
            compiler = _compiler_run_info(ctx, cxx_tools_info.cxx_compiler),
            preprocessor_flags = [],
            compiler_flags = ctx.attrs.cxx_flags,
            compiler_type = cxx_tools_info.compiler_type,
        ),
        c_compiler_info = CCompilerInfo(
            compiler = _compiler_run_info(ctx, cxx_tools_info.compiler),
            preprocessor_flags = [],
            compiler_flags = ctx.attrs.c_flags,
            compiler_type = cxx_tools_info.compiler_type,
        ),
        as_compiler_info = AsCompilerInfo(
            compiler = _compiler_run_info(ctx, cxx_tools_info.compiler),
            compiler_type = cxx_tools_info.compiler_type,
            compiler_flags = ctx.attrs.as_flags,
        ),
        asm_compiler_info = AsmCompilerInfo(
            compiler = _compiler_run_info(ctx, cxx_tools_info.asm_compiler),
            compiler_type = cxx_tools_info.asm_compiler_type,
            compiler_flags = ctx.attrs.asm_flags,
        ),
        cvtres_compiler_info = CvtresCompilerInfo(
            compiler = _run_info(cxx_tools_info.cvtres_compiler),
            preprocessor_flags = [],
            compiler_flags = ctx.attrs.cvtres_flags,
            compiler_type = cxx_tools_info.compiler_type,
        ),
        rc_compiler_info = RcCompilerInfo(
            compiler = _run_info(cxx_tools_info.rc_compiler),
            preprocessor_flags = [],
            compiler_flags = ctx.attrs.rc_flags,
            compiler_type = cxx_tools_info.compiler_type,
        ),
        header_mode = HeaderMode("symlink_tree_only"),
        split_debug_mode = SplitDebugMode(ctx.attrs.split_debug_mode or "none"),
        cpp_dep_tracking_mode = DepTrackingMode(ctx.attrs.cpp_dep_tracking_mode),
        pic_behavior = pic_behavior,
        llvm_link = llvm_link,
    )
    return [
        DefaultInfo(),
        toolchain,
        CxxPlatformInfo(name = target_name),
        _template_placeholders(toolchain),
    ]

def _template_placeholders(toolchain: CxxToolchainInfo) -> TemplatePlaceholderInfo:
    """The `$(cc)`-style macros a cxx_genrule expands, as the prelude's own
    cxx_toolchain provides them, so a foreign build system can be handed the
    toolchain's tools and flags."""
    c = toolchain.c_compiler_info
    cxx = toolchain.cxx_compiler_info
    linker = toolchain.linker_info
    quote = lambda xs: cmd_args(xs, quote = "shell")
    variables = {
        "ar": linker.archiver,
        "cc": c.compiler,
        "cflags": quote(c.compiler_flags),
        "cppflags": quote(c.preprocessor_flags),
        "cxx": cxx.compiler,
        "cxxflags": quote(cxx.compiler_flags),
        "cxxppflags": quote(cxx.preprocessor_flags),
        "ld": linker.linker,
        "ldflags-shared": quote(linker.linker_flags),
        "ldflags-static": quote(linker.linker_flags),
        "ldflags-static-pic": quote(linker.linker_flags),
        "objcopy": toolchain.binary_utilities_info.objcopy,
    }
    return TemplatePlaceholderInfo(unkeyed_variables = {
        name: value
        for name, value in variables.items()
        if value != None
    })

def _run_info(args):
    return None if args == None else RunInfo(args = [args])

def _compiler_run_info(ctx: AnalysisContext, compiler):
    if compiler == None or ctx.attrs.compiler_wrapper == None:
        return _run_info(compiler)
    return RunInfo(args = ["bash", ctx.attrs.compiler_wrapper, compiler])

system_cxx_toolchain = rule(
    impl = _system_cxx_toolchain_impl,
    attrs = {
        "archiver": attrs.option(attrs.string(), default = None),
        "as_flags": attrs.list(
            attrs.string(),
            default = [],
            doc = "Flags for the C compiler where it assembles .S sources.",
        ),
        "asm_flags": attrs.list(
            attrs.string(),
            default = [],
            doc = "Flags for the assembler of .asm sources (llvm-ml, on Windows).",
        ),
        "c_flags": attrs.list(attrs.string(), default = []),
        "compiler": attrs.option(attrs.string(), default = None),
        "compiler_type": attrs.option(attrs.string(), default = None),  # one of CxxToolProviderType
        "compiler_wrapper": attrs.option(attrs.source(), default = None),
        "cpp_dep_tracking_mode": attrs.enum(DepTrackingMode.values(), default = "makefile"),
        "cvtres_compiler": attrs.option(attrs.string(), default = None),
        "cvtres_flags": attrs.list(attrs.string(), default = []),
        "cxx_compiler": attrs.option(attrs.string(), default = None),
        "cxx_flags": attrs.list(attrs.string(), default = []),
        "dwp": attrs.option(
            attrs.string(),
            default = None,
            doc = "The tool that packs a binary's split debug info into one .dwp file (llvm-dwp).",
        ),
        "link_flags": attrs.list(attrs.string(), default = []),
        "link_ordering": attrs.option(attrs.enum(LinkOrdering.values()), default = None),
        "link_style": attrs.string(default = "shared"),
        "linker": attrs.option(attrs.string(), default = None),
        "linker_type": attrs.option(
            attrs.enum(LinkerType.values()),
            default = None,
            doc = "Overrides the linker type derived from the target os, for a triple such as wasm32 that is built under the host's os.",
        ),
        "post_link_flags": attrs.list(attrs.string(), default = []),
        "rc_compiler": attrs.option(attrs.string(), default = None),
        "rc_flags": attrs.list(attrs.string(), default = []),
        "split_debug_mode": attrs.option(
            attrs.enum(SplitDebugMode.values()),
            default = None,
            doc = "Where debug info goes: none (into binaries), single (left in the objects, with -gsplit-dwarf=single) or split. Rust follows it with -Csplit-debuginfo=unpacked.",
        ),
        "_cxx_tools_info": attrs.exec_dep(
            providers = [CxxToolsInfo],
            # By the target's os, not the host's: clang-cl and lld-link for
            # Windows, whatever builds it.
            default = select({
                "DEFAULT": "toolchains//cxx/clang:path_clang_tools",
                "config//os:windows": "toolchains//cxx/clang:windows_clang_tools",
            }),
        ),
        "_internal_tools": attrs.default_only(attrs.exec_dep(providers = [CxxInternalTools], default = "prelude//cxx/tools:internal_tools")),
        "_target_os_type": buck.target_os_type_arg(),
    },
    is_toolchain_rule = True,
)

def _path_clang_tools_impl(_ctx) -> list[Provider]:
    return [
        DefaultInfo(),
        CxxToolsInfo(
            compiler = "clang",
            compiler_type = "clang",
            cxx_compiler = "clang++",
            asm_compiler = "clang",
            asm_compiler_type = "clang",
            rc_compiler = None,
            cvtres_compiler = None,
            archiver = "ar",
            archiver_type = "gnu",
            linker = "clang++",
            linker_type = LinkerType("gnu"),
        ),
    ]

cxx_tools_info_toolchain = rule(
    impl = _cxx_tools_info_toolchain_impl,
    attrs = {
        "as_flags": attrs.list(attrs.string(), default = []),
        "asm_flags": attrs.list(attrs.string(), default = []),
        "c_flags": attrs.list(attrs.string(), default = []),
        "compiler_wrapper": attrs.option(attrs.source(), default = None),
        "cpp_dep_tracking_mode": attrs.enum(DepTrackingMode.values(), default = "makefile"),
        "cvtres_flags": attrs.list(attrs.string(), default = []),
        "cxx_flags": attrs.list(attrs.string(), default = []),
        "cxx_tools_info": attrs.exec_dep(providers = [CxxToolsInfo], default = select({
            "DEFAULT": "prelude//toolchains/cxx/clang:path_clang_tools",
            "config//os:windows": "prelude//toolchains/msvc:msvc_tools",
        })),
        "link_flags": attrs.list(attrs.string(), default = []),
        "link_ordering": attrs.option(attrs.enum(LinkOrdering.values()), default = None),
        "link_style": attrs.enum(
            LinkStyle.values(),
            default = "shared",
            doc = """
            The default value of the `link_style` attribute for rules that use this toolchain.
            """,
        ),
        "linker_type": attrs.option(attrs.enum(LinkerType.values()), default = None),
        "post_link_flags": attrs.list(attrs.string(), default = []),
        "rc_flags": attrs.list(attrs.string(), default = []),
        "_internal_tools": attrs.default_only(attrs.exec_dep(providers = [CxxInternalTools], default = "prelude//cxx/tools:internal_tools")),
        "_target_os_type": buck.target_os_type_arg(),
    },
    is_toolchain_rule = True,
)

path_clang_tools = rule(
    impl = _path_clang_tools_impl,
    attrs = {},
)

def _windows_clang_tools_impl(ctx: AnalysisContext) -> list[Provider]:
    # LLVM's MSVC-compatible drivers, from PATH. clang-cl and lld-link find
    # the Visual Studio installation and the Windows SDK themselves (through
    # the Setup Configuration API and the registry), so unlike cl.exe and
    # link.exe they need no vcvars environment, and a build runs from any
    # shell. The target's own flags (--target, /machine) come from the
    # toolchain's BUILD file, which knows the triple.
    return [
        DefaultInfo(),
        CxxToolsInfo(
            compiler = "clang-cl",
            # As cl.exe: see compiler_type in toolchains//cxx:BUILD.
            compiler_type = "windows",
            cxx_compiler = "clang-cl",
            # Through ml.py, which reads the response files llvm-ml does not.
            asm_compiler = cmd_args(ctx.attrs._ml[RunInfo], "llvm-ml"),
            asm_compiler_type = "windows_ml64",
            rc_compiler = "llvm-rc",
            cvtres_compiler = "llvm-cvtres",
            archiver = "llvm-lib",
            # Not "windows", which is lib.exe, with flags llvm-lib lacks.
            archiver_type = "windows_clang",
            linker = "lld-link",
            linker_type = LinkerType("windows"),
        ),
    ]

windows_clang_tools = rule(
    impl = _windows_clang_tools_impl,
    attrs = {
        "_ml": attrs.default_only(attrs.exec_dep(providers = [RunInfo], default = "toolchains//cxx:ml")),
    },
)
