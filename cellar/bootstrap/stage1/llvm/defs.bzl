# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# Instantiate the LLVM inventory for one compiler stage. The inventory names
# libraries and binaries as "package:name" and paths relative to the source
# tarball; every stage compiles the same sources with its own toolchain and
# runs its own TableGen binaries.

load("@cellar//bootstrap:actions.bzl", "CHDIRENV", "concatenate", "generate")
load("@cellar//bootstrap:defs.bzl", "filegroup")
load("@cellar//bootstrap:source.bzl", "write_file")
load("@cellar//bootstrap/stage1:defs.bzl", "c_binary", "c_library", "c_object")
load(":inventory.bzl", "BINARIES", "FILES", "LIBRARIES", "OVERLAY_FILES", "RESOURCE_HEADERS", "TABLEGEN")

# The release. BUILD holds its hash, and each inventory.bzl describes it.
LLVM_VERSION = "23.1.8"

# The compiler's part of the tarball. The runtimes have a tree of their own,
# so that their files never change this one.
SOURCE = ":compiler-source"

LLVM_MAJOR = LLVM_VERSION.split(".")[0]

SED = "cellar//bootstrap/stage1/sed:sed"

CATM = "cellar//bootstrap/stage0-posix/mescc-tools-extra:catm"

PYTHON = "cellar//bootstrap/stage1/python:python3"

# Generated headers are grouped by the program that makes them. A library
# compiles against the tree of the latest generator it needs, so the
# TableGen binaries themselves never wait on their own outputs.
GENERATORS = [
    "config",
    "llvm:llvm-min-tblgen",
    "llvm:llvm-tblgen",
    "clang:clang-tblgen",
]

# The other names an installation gives its programs, each a launcher built
# from alias.c, since Buck keeps no links inside an installation. The llvm
# program is every LLVM tool in inventory.py's DRIVER_TOOLS, and like Clang and
# LLD does the work of the name it runs under.
ALIASES = {
    "clang++": "clang",
    "clang-cl": "clang",
    "clang-cpp": "clang",
    "ld64.lld": "ld.lld",
    "lld-link": "ld.lld",
    "llvm-addr2line": "llvm",
    "llvm-ar": "llvm",
    "llvm-cxxfilt": "llvm",
    "llvm-dlltool": "llvm",
    "llvm-dwp": "llvm",
    "llvm-ifs": "llvm",
    "llvm-lib": "llvm",
    "llvm-ml": "llvm",
    "llvm-nm": "llvm",
    "llvm-objcopy": "llvm",
    "llvm-objdump": "llvm",
    "llvm-ranlib": "llvm",
    "llvm-rc": "llvm",
    "llvm-readelf": "llvm",
    "llvm-readobj": "llvm",
    "llvm-size": "llvm",
    "llvm-strip": "llvm",
    "llvm-symbolizer": "llvm",
    "sancov": "llvm",
    "wasm-ld": "ld.lld",
}

# The compiler projects whose code the toolchain installs, each with its own
# notice. The runtimes' tree holds the runtime projects' notices.
LICENSED_PROJECTS = [
    "clang",
    "libc",
    "lld",
    "llvm",
]

# LLVM's release flags at the -O2 of Bazel's opt mode, where CMake's release
# builds use -O3: no assertions, exceptions or RTTI, and each function and
# datum in a section of its own, which the link drops if no program reaches
# it.
_FLAGS = [
    "-O2",
    "-DNDEBUG",
    "-ffunction-sections",
    "-fdata-sections",
]

LLVM_FLAGS = {
    "c": ["-std=gnu11"] + _FLAGS,
    "c++": ["-std=c++17"] + _FLAGS + [
        "-fno-exceptions",
        "-fno-rtti",
    ],
}

# --gc-sections as LLVM's CMake links its programs outside debug builds.
# musl's default 128 KiB thread stack is too small for LLVM's recursive
# passes; its threads take the size from PT_GNU_STACK.
LINK_FLAGS = [
    "--gc-sections",
    "-z",
    "stack-size=8388608",
]

def target_name(name):
    return name.replace(":", "-").replace("/", "-")

def _level(generators):
    level = 0
    for generator in generators:
        level = max(level, GENERATORS.index(generator))
    return level

def sed_replacement(text):
    """text as the replacement of a sed s|pattern|replacement| command, which
    reads a backslash, an ampersand, the delimiter and a newline specially."""
    return text.replace("\\", "\\\\").replace("&", "\\&").replace("|", "\\|").replace("\n", "\\n")

def source_files():
    """Every tarball path the stages project out of the extracted source."""
    paths = {}

    # AArch64's Support library uses NEON in place of the x86 BLAKE3 assembly.
    # This is only a projection; both inventories share the extracted tree.
    paths["llvm/lib/Support/BLAKE3/blake3_neon.c"] = None
    for entry in LIBRARIES.values() + BINARIES.values():
        for src in entry["srcs"]:
            if src not in FILES:
                paths[src] = None
    for gen in TABLEGEN.values():
        paths[gen["td_file"]] = None
    for physical in OVERLAY_FILES.values():
        paths[physical] = None
    generated = _generated_paths()
    for path in RESOURCE_HEADERS:
        if path not in generated:
            paths[path] = None
    for recipe in FILES.values():
        for path in [recipe.get("template"), recipe.get("wrap"), recipe.get("script")] + recipe.get("args", []):
            if path and path not in FILES:
                paths[path] = None
    return sorted(paths.keys())

def _sed_script(substitutions):
    args = []
    for old, new in substitutions:
        for c in old.elems():
            if not (c.isalnum() or c in "_@# "):
                fail("template placeholder needs escaping: " + old)
        args += ["-e", "s|{}|{}|".format(old, sed_replacement(new))]
    return args

def llvm_files(cpu = "amd64"):
    """Configuration files shared by every stage, made from the tarball."""
    for path, recipe in FILES.items():
        name = "file-" + target_name(path)

        # Compilers choose a language by extension, so outputs keep the name.
        output = path.rsplit("/", 1)[-1]
        if "content" in recipe:
            write_file(
                name = name,
                content = recipe["content"],
            )
        elif "template" in recipe:
            generate(
                name = name,
                args = _sed_script(recipe["substitutions"]) + ["$(location {}[{}])".format(SOURCE, recipe["template"])],
                capture = True,
                output = output,
                tool = SED,
                target_cpu = cpu,
            )
        elif "wrap" in recipe:
            write_file(
                name = name + "-prefix",
                content = recipe["prefix"],
            )
            write_file(
                name = name + "-suffix",
                content = recipe["suffix"],
            )
            concatenate(
                name = name,
                inputs = [
                    ":" + name + "-prefix",
                    "{}[{}]".format(SOURCE, recipe["wrap"]),
                    ":" + name + "-suffix",
                ],
                output = output,
                tool = CATM,
                target_cpu = cpu,
            )
        else:
            # The script runs in its output directory and names its output
            # among its arguments.
            generate(
                name = name,
                args = ["$(location {}[{}])".format(SOURCE, recipe["script"])] + [
                    output if arg == path else "$(location {}[{}])".format(SOURCE, arg)
                    for arg in recipe["args"]
                ],
                chdir = True,
                directory = True,
                files = [output],
                tool = PYTHON,
                target_cpu = cpu,
            )

def _file(path):
    """The target that holds a file the inventory makes from the tarball."""
    if "script" in FILES[path]:
        return ":file-{}[{}]".format(target_name(path), path.rsplit("/", 1)[-1])
    return ":file-" + target_name(path)

def _scripted_files():
    """The files LLVM's Python scripts make, which only the last generated
    tree holds, so that only the libraries compiling against clang-tblgen's
    outputs wait for the bootstrapped Python."""
    paths = [path for path, recipe in FILES.items() if "script" in recipe]
    for path in paths:
        if not path.startswith("clang/"):
            fail("files made by scripts join only clang-tblgen's tree, which no LLVM library compiles against: " + path)
    return paths

def _generated_paths():
    return {out: None for gen in TABLEGEN.values() for opts, outs in gen["outs"] for out in outs}

def resource_headers(stage):
    """Clang's resource directory headers, some made by clang-tblgen."""
    outputs = _tablegen_outputs(stage)
    return {
        "lib/clang/{}/include/{}".format(LLVM_MAJOR, path[len("clang/lib/Headers/"):]): outputs.get(path, "{}[{}]".format(SOURCE, path))
        for path in RESOURCE_HEADERS
    }

def _tablegen_outputs(stage):
    outputs = {}
    for key, gen in TABLEGEN.items():
        for i, (opts, outs) in enumerate(gen["outs"]):
            for out in outs:
                outputs[out] = ":{}-tblgen-{}-{}[{}]".format(stage, target_name(key), i, out.rsplit("/", 1)[-1])
    return outputs

def _generated_trees(stage):
    files = {path: _file(path) for path in FILES}
    files.update({path: SOURCE + "[" + physical + "]" for path, physical in OVERLAY_FILES.items()})
    scripted = _scripted_files()
    outputs = _tablegen_outputs(stage)
    for level, generator in enumerate(GENERATORS):
        tree = {
            path: target
            for path, target in files.items()
            if path not in scripted or generator == GENERATORS[-1]
        }
        for key, gen in TABLEGEN.items():
            if GENERATORS.index(gen["tool"]) <= level:
                for opts, outs in gen["outs"]:
                    for out in outs:
                        tree[out] = outputs[out]
        filegroup(
            name = "{}-generated-{}".format(stage, level),
            srcs = tree,
        )

def _include_flags(includes, generated):
    flags = [
        "-iquote",
        "$(location {})".format(SOURCE),
        "-iquote",
        "$(location {})".format(generated),
    ]
    for include in includes:
        flags += [
            "-isystem",
            "$(location {})/{}".format(SOURCE, include),
            "-isystem",
            "$(location {})/{}".format(generated, include),
        ]
    return flags

def _objects(stage, config, name, entry, toolchains, kwargs):
    generated = ":{}-generated-{}".format(stage, _level(entry["generators"]))
    includes = _include_flags(entry["includes"], generated)
    copts = [
        copt.replace("@SOURCE@", "$(location {})".format(SOURCE)).replace("@GENERATED@", "$(location {})".format(generated))
        for copt in entry["copts"]
    ]

    # The overlay's triples name glibc; this LLVM runs on and defaults to musl.
    triples = {
        name: '{}="{}"'.format(name, config.triple)
        for name in [
            "LLVM_HOST_TRIPLE",
            "LLVM_DEFAULT_TARGET_TRIPLE",
        ]
    }
    defines = [triples.get(define.split("=")[0], define) for define in config.defines[entry["defines"]]]
    objects = []
    for i, src in enumerate(entry["srcs"]):
        language = "c" if src.endswith((".c", ".S")) else "c++"
        target = "{}-{}-{}".format(stage, target_name(name), i)
        c_object(
            name = target,
            src = _file(src) if src in FILES else SOURCE + "[" + src + "]",
            defines = defines,
            flags = LLVM_FLAGS[language] + copts + includes,
            headers = [SOURCE, generated],
            object_name = "{}.o".format(i),
            toolchain = toolchains[language],
            **kwargs
        )
        objects.append(":" + target)
    return objects

def llvm_stage(stage, config, toolchains, runtime, link_objects, link_flags = LINK_FLAGS, link_libraries = [], generators = None, chdir = CHDIRENV, **kwargs):
    """Libraries, TableGen outputs and binaries of one stage for a config.

    toolchains maps "c" and "c++" to compilers. Binaries link against runtime
    with link_flags, with link_objects before their own objects and
    link_libraries after their own libraries. A stage runs the TableGen
    programs it builds, on its own CPU with that CPU's chdir, or with
    `generators` the x86_64 ones that this label begins the names of. kwargs
    has target_cpu for compilers that c_toolchain declares.
    """
    _generated_trees(stage)
    for key, gen in TABLEGEN.items():
        includes = []
        for include in gen["includes"]:
            includes += ["-I", "$(location {})/{}".format(SOURCE, include)]
        for i, (opts, outs) in enumerate(gen["outs"]):
            generate(
                name = "{}-tblgen-{}-{}".format(stage, target_name(key), i),
                args = opts + ["$(location {})/{}".format(SOURCE, gen["td_file"])] + includes + [
                    "-o",
                    outs[0].rsplit("/", 1)[-1],
                ],
                chdir = chdir,
                directory = True,
                exec_cpu = "amd64" if generators else config.cpu,
                files = [out.rsplit("/", 1)[-1] for out in outs],
                inputs = [SOURCE],
                target_cpu = config.cpu,
                tool = "{}-{}".format(generators or ":" + stage, target_name(gen["tool"])),
            )
    for name, entry in config.libraries.items():
        c_library(
            name = "{}-{}.a".format(stage, target_name(name)),
            objects = _objects(stage, config, name, entry, toolchains, kwargs),
            output = "lib{}.a".format(target_name(name)),
            toolchain = toolchains["c++"],
            **kwargs
        )
    for name, entry in BINARIES.items():
        c_binary(
            name = "{}-{}".format(stage, target_name(name)),
            flags = link_flags,
            libraries = [":{}-{}.a".format(stage, target_name(dep)) for dep in entry["link"]] + link_libraries,
            objects = link_objects + _objects(stage, config, name, entry, toolchains, kwargs),
            output = name.split(":")[1],
            runtime = runtime,
            toolchain = toolchains["c++"],
            **kwargs
        )
