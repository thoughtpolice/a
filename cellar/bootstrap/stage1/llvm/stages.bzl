# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# What the LLVM packages of each CPU share: a stage that Clang builds, the
# tests of its runtimes, and the installation. A config, such as X86_64 in
# runtimes.bzl, says what they build for.

load("@cellar//bootstrap:actions.bzl", "CHDIRENV", "command_test", "compare_test", "configured_tool", "generate")
load("@cellar//bootstrap:defs.bzl", "filegroup")
load("@cellar//bootstrap:source.bzl", "write_file")
load("@cellar//bootstrap/stage1:defs.bzl", "c_binary", "c_object")
load(":defs.bzl", "ALIASES", "LICENSED_PROJECTS", "LINK_FLAGS", "PYTHON", "SOURCE", "llvm_stage", "resource_headers", "target_name")
load(":inventory.bzl", "BINARIES")
load(":runtimes.bzl", "RUNTIMES_SOURCE", "RUNTIME_PROJECTS", "clang_compilers", "llvm_runtimes", "runtime_installation")

def compiler_tree(stage):
    """stage-toolchain, the tree a stage's compiler runs from: Clang finds LLD
    and its resource headers beside itself."""
    filegroup(
        name = stage + "-toolchain",
        srcs = {
            "bin/clang": ":{}-clang-clang".format(stage),
            "bin/ld.lld": ":{}-lld-lld".format(stage),
        } | resource_headers(stage),
    )

def clang_stage(stage, config, tree, archiver, tool_cpu = "amd64", chdir = CHDIRENV, link_flags = LINK_FLAGS, generators = None):
    """The runtimes and the whole of LLVM, built by the Clang in tree and by
    archiver, its llvm-ar, which are programs for tool_cpu as chdir is."""
    clang_compilers(
        archiver = archiver,
        chdir = chdir,
        config = config,
        stage = stage,
        tool_cpu = tool_cpu,
        tree = tree,
    )
    llvm_runtimes(stage, config)
    llvm_stage(
        chdir = chdir,
        config = config,
        generators = generators,
        link_flags = link_flags,
        link_objects = [":{}-mimalloc.o".format(stage)],
        runtime = ":{}-link-runtime".format(stage),
        stage = stage,
        target_cpu = config.cpu,
        toolchains = {
            "c": ":{}-cc".format(stage),
            "c++": ":{}-c++".format(stage),
        },
    )
    compiler_tree(stage)

def compared_outputs(stage, config):
    """What two stages must build alike, named without the stage: every program
    in the inventory, and every runtime the installation takes from the stage,
    with mimalloc, which the programs link."""
    prefix = ":{}-".format(stage)
    return [target_name(name) for name in BINARIES] + sorted({
        label.removeprefix(prefix): None
        for label in runtime_installation(stage, config).values()
        if label.startswith(prefix)
    }.keys()) + ["mimalloc.o"]

# --- Tests ---

# Programs that use the C library and runtimes, and what they print.
RUNTIME_OUTPUTS = {
    "native-c": "native C 4294967325\n",
    "native-cxx": "native C++ 4294967299\n",
    "runtimes": "runtimes a/c 555555555 1.5e+300\n",
}

def runtime_tests(stage, config, acceptance_source, capture = True):
    """Link each program of RUNTIME_OUTPUTS against one stage's runtimes, and run
    it with capture, both programs for the config's CPU."""
    sources = {
        "native-c": {
            "helper.c": acceptance_source + "[helper.c]",
            "native.c": acceptance_source + "[native.c]",
        },
        "native-cxx": {
            "helper.c": acceptance_source + "[helper.c]",
            "native.cc": acceptance_source + "[native.cc]",
        },
        "runtimes": {"runtimes.cc": ":tests/runtimes.cc"},
    }
    for test, expected in RUNTIME_OUTPUTS.items():
        name = "{}-{}".format(stage, test)
        for source, src in sources[test].items():
            cxx = source.endswith(".cc")
            c_object(
                name = "{}-{}".format(name, source),
                src = src,
                flags = [
                    "-O2",
                    "-pthread",
                ] + (["-std=c++23"] if cxx else []),
                object_name = source.rsplit(".", 1)[0] + ".o",
                target_cpu = config.cpu,
                toolchain = ":{}-{}".format(stage, "c++" if cxx else "cc"),
            )
        c_binary(
            name = name,
            objects = [":{}-{}".format(name, source) for source in sources[test]],
            output = test,
            runtime = ":{}-link-runtime".format(stage),
            target_cpu = config.cpu,
            toolchain = ":{}-c++".format(stage),
        )
        generate(
            name = name + "-output",
            capture = capture,
            exec_cpu = config.cpu,
            target_cpu = config.cpu,
            tool = ":" + name,
        )
        write_file(
            name = name + "-expected",
            content = expected,
        )
        compare_test(
            name = name + "-test",
            actual = ":{}-output".format(name),
            expected = ":{}-expected".format(name),
            target_cpu = config.cpu,
        )

# --- Installation ---

def musl_toolchain(stage, config, programs, extra = {}):
    """toolchain, an installation of a stage and its runtimes that is its own
    sysroot. programs are its clang, ld.lld and llvm, and extra adds files."""
    for alias, target in ALIASES.items():
        c_object(
            name = "{}-{}-alias.o".format(stage, alias),
            src = ":alias.c",
            defines = ['TARGET="{}"'.format(target)],
            flags = [
                "-std=c11",
                "-O2",
            ],
            object_name = "alias.o",
            target_cpu = config.cpu,
            toolchain = ":{}-cc".format(stage),
        )
        c_binary(
            name = "{}-{}-alias".format(stage, alias),
            objects = [":{}-{}-alias.o".format(stage, alias)],
            output = alias,
            runtime = ":{}-link-runtime".format(stage),
            target_cpu = config.cpu,
            toolchain = ":{}-cc".format(stage),
        )

    # The configuration file beside Clang selects the installation's runtimes.
    configuration = config.triple + ".cfg"
    write_file(
        name = configuration,
        content = "\n".join([
            "--sysroot=<CFGDIR>/..",
            "-rtlib=compiler-rt",
            "-unwindlib=libunwind",
            "-stdlib=libc++",
            "-fuse-ld=lld",
            "-static",
        ]) + "\n",
    )
    filegroup(
        name = "toolchain",
        srcs = {
            "bin/" + program: label
            for program, label in programs.items()
        } | {
            "bin/" + alias: ":{}-{}-alias".format(stage, alias)
            for alias in ALIASES
        } | {
            "bin/" + configuration: ":" + configuration,
            "share/licenses/linux": config.linux + ":installation[share/licenses/linux]",
            "share/licenses/mimalloc/LICENSE": config.mimalloc + "[LICENSE]",
            "share/licenses/musl/COPYRIGHT": config.libc + ":source[COPYRIGHT]",
        } | {
            "share/licenses/{}/LICENSE.TXT".format(project): "{}[{}/LICENSE.TXT]".format(tree, project)
            for tree, projects in {
                RUNTIMES_SOURCE: RUNTIME_PROJECTS,
                SOURCE: LICENSED_PROJECTS,
            }.items()
            for project in projects
        } | resource_headers(stage) | runtime_installation(stage, config) | extra,
    )

# --- Inventory ---

def inventory_targets(flags = [], roots = [], **kwargs):
    """inventory, which rewrites inventory.bzl from the extracted trees, and
    inventory-test, which fails if that would change it. Both run inventory.py
    with flags. The first also names the roots, and any more given after --."""
    args = flags + [
        "--runtimes",
        "$(location {})".format(RUNTIMES_SOURCE),
        "$(location {})".format(SOURCE),
        "$(location :inventory.bzl)",
    ]
    configured_tool(
        name = "inventory",
        args = ["$(location :inventory.py)"] + args + roots,
        tool = PYTHON,
        **kwargs
    )
    command_test(
        name = "inventory-test",
        args = [
            "$(location :inventory.py)",
            "--check",
        ] + args,
        tool = PYTHON,
        **kwargs
    )
