# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# Build glibc from an inventory of its objects and links; see README.md.

load("@cellar//bootstrap:actions.bzl", "CHDIRENV", "generate", "installed_tool", "result_test")
load("@cellar//bootstrap:defs.bzl", "amd64_dep", "filegroup", "native_attrs")
load("@cellar//bootstrap:source.bzl", "project_files", "write_file")
load("@cellar//bootstrap/stage1/llvm:defs.bzl", "LLVM_MAJOR")

LLVM = "cellar//bootstrap/stage1/llvm:toolchain"
GAWK = "cellar//bootstrap/stage1/gawk53:gawk"
SED = "cellar//bootstrap/stage1/sed:sed"
BASH = "cellar//bootstrap/stage1/bash:bash"
BISON = "cellar//bootstrap/stage1/bison-final:bison"
PYTHON = "cellar//bootstrap/stage1/python:python3"
USERLAND = "cellar//bootstrap/stage1/installation:all"

VERSION = "2.44"

SOURCE = ":glibc-" + VERSION

# The older releases programs can link against, to run on systems with these or
# later. 2.34 is the oldest that works: it moved the threads, dlopen and the
# startup code's symbols to where 2.44's crt1.o and libc_nonshared.a look.
RELEASES = [
    "2.34",
    "2.39",
]

# The bootstrap's x86_64 programs that glibc's scripts and upstream's own build
# find in PATH.
_PROGRAMS = {
    "gawk": "cellar//bootstrap/stage1/gawk53:installation",
    "llvm": LLVM,
    "make": "cellar//bootstrap/stage1/make:make-tmpdir",
    "python": "cellar//bootstrap/stage1/python:installation",
    "shell": BASH,
    "userland": USERLAND,
}

# The scripts every CPU's package shares.
SCRIPTS = [
    "as-const.py",
    "compare.py",
    "inventory.py",
    "reference.sh",
    "release-headers.sh",
    "stub.py",
]

# What reference.sh and release-headers.sh take last.
_REFERENCE_TOOLS = ["$(location :{})".format(name) for name in ["userland", "python", "gawk", "make"]]

# The libraries a program can link, and the file that lists each one's symbols.
_LISTED_LIBRARIES = {
    "libBrokenLocale.so.1": "libBrokenLocale",
    "libanl.so.1": "libanl",
    "libc.so.6": "libc",
    "libc_malloc_debug.so.0": "libc_malloc_debug",
    "libdl.so.2": "libdl",
    "libm.so.6": "libm",
    "libmvec.so.1": "libmvec",
    "libnsl.so.1": "libnsl",
    "libpthread.so.0": "libpthread",
    "libresolv.so.2": "libresolv",
    "librt.so.1": "librt",
    "libthread_db.so.1": "libthread_db",
    "libutil.so.1": "libutil",
}

# Each CPU's dynamic linker, in the installation as in the system.
LOADERS = {
    "aarch64": "lib/ld-linux-aarch64.so.1",
    "x86_64": "lib64/ld-linux-x86-64.so.2",
}

# What differs between the CPUs glibc is built for. x86_64 programs build both.
# compiler-rt is the musl target's, which uses no C library.
_CPUS = {
    "aarch64": struct(
        abilists = "sysdeps/unix/sysv/linux/aarch64/{}.abilist",
        linux = "cellar//bootstrap/stage2/aarch64/linux-headers:headers",
        loader = LOADERS["aarch64"],
        # libmvec came to AArch64 with 2.38.
        lacks = {"2.34": ["libmvec.so.1"]},
        output_format = "elf64-littleaarch64",
        runtimes = "cellar//bootstrap/stage2/aarch64/llvm:stage0-{}",
        target_cpu = "arm64",
    ),
    "x86_64": struct(
        abilists = "sysdeps/unix/sysv/linux/x86_64/64/{}.abilist",
        linux = "cellar//bootstrap/stage1/linux-headers:headers",
        loader = LOADERS["x86_64"],
        lacks = {},
        output_format = "elf64-x86-64",
        runtimes = LLVM + "[lib/clang/{}/lib/x86_64-unknown-linux-musl/{{}}]".format(LLVM_MAJOR),
        target_cpu = "amd64",
    ),
}

_LICENSES = ["COPYING.LESSERv2", "COPYING.LIB", "COPYINGv2", "COPYINGv3", "LICENSES"]

# The older releases' names for them.
_RELEASE_LICENSES = ["COPYING", "COPYING.LIB", "LICENSES"]

# How every command names the build directory of upstream's Makefiles, which
# here is a tree of generated files, and in it the current subdirectory.
_BUILD = "@BUILD@"
_DIRECTORY = "@DIRECTORY@"

def _driver_flags(cpu):
    """What reference.sh puts in Clang's configuration file. The sysroot does
    not exist, so that Clang finds nothing of the host's."""
    return [
        "--no-default-config",
        "--target={}-unknown-linux-gnu".format(cpu),
        "--sysroot=/nonexistent",
        "-Wno-unused-command-line-argument",
        "-resource-dir=$(location :resource)",
        "-rtlib=compiler-rt",
        "-unwindlib=none",
        "-fuse-ld=lld",
    ]

def _tree_impl(ctx):
    srcs = dict(ctx.attrs.srcs)
    for path, content in ctx.attrs.contents.items():
        srcs[path] = ctx.actions.write("contents/" + path, content, has_content_based_path = False)
    output = ctx.actions.copied_dir("tree", srcs, has_content_based_path = False)
    return [DefaultInfo(default_output = output, sub_targets = {
        path: [DefaultInfo(default_output = output.project(path))]
        for path in srcs
    })]

# A directory of literal files and other targets' outputs.
_tree = rule(impl = _tree_impl, attrs = {
    "contents": attrs.dict(attrs.string(), attrs.string(), default = {}),
    "srcs": attrs.dict(attrs.string(), attrs.source(), default = {}),
})

def _objects_impl(ctx):
    source = ctx.attrs.source
    generated = ctx.attrs.generated

    # The Makefiles compile inside each source directory. __FILE__ and the
    # include path are relative to it, so these compile there too.
    directory = source.project(ctx.attrs.directory)

    def argument(arg):
        if _BUILD not in arg:
            return arg
        return cmd_args(generated, format = arg.replace(_BUILD, "{}").replace(_DIRECTORY, ctx.attrs.directory))

    includes = [argument(arg) for arg in ctx.attrs.includes]
    flags = [
        cmd_args([argument(arg) for arg in head], includes, [argument(arg) for arg in tail])
        for head, tail in ctx.attrs.flags
    ]
    outputs = {}
    for name, (src, index) in ctx.attrs.objects.items():
        output = ctx.actions.declare_output("objects", name, has_content_based_path = False)
        if name in ctx.attrs.contents:
            src = ctx.actions.write("sources/" + name + ".S", ctx.attrs.contents[name], has_content_based_path = False)
        elif src == "/dev/null":
            # The object records its source's file name.
            src = ctx.actions.write("sources/" + name + "/null", "", has_content_based_path = False)
        elif src.startswith(_BUILD + "/"):
            src = generated.project(src[len(_BUILD) + 1:])
        elif src.startswith(ctx.attrs.directory + "/"):
            # An artifact here would be ./name, which assert would record.
            src = src[len(ctx.attrs.directory) + 1:]
        else:
            src = source.project(src)
        ctx.actions.run(
            cmd_args(
                # Whole trees before anything inside them; see actions.bzl.
                cmd_args(hidden = [source, generated]),
                ctx.attrs._chdir[RunInfo],
                directory,
                cmd_args(
                    ctx.attrs.compiler[RunInfo],
                    ctx.attrs.driver_flags,
                    "-c",
                    flags[index],
                    "-o",
                    output.as_output(),
                    src,
                    relative_to = directory,
                ),
            ),
            category = "glibc_compile",
            clear_environment = True,
            identifier = name,
        )
        outputs[name] = output
    return [DefaultInfo(default_outputs = outputs.values(), sub_targets = {
        name: [DefaultInfo(default_output = output)]
        for name, output in outputs.items()
    })]

# The objects make compiles in one source directory.
_objects_rule = rule(impl = _objects_impl, attrs = {
    "compiler": attrs.exec_dep(providers = [RunInfo]),
    "contents": attrs.dict(attrs.string(), attrs.string(), default = {}),
    "directory": attrs.string(),
    "driver_flags": attrs.list(attrs.arg()),
    "flags": attrs.list(attrs.tuple(attrs.list(attrs.string()), attrs.list(attrs.string()))),
    "generated": attrs.source(),
    "includes": attrs.list(attrs.string()),
    "objects": attrs.dict(attrs.string(), attrs.tuple(attrs.string(), attrs.int())),
    "source": attrs.source(),
    "_chdir": attrs.exec_dep(providers = [RunInfo], default = CHDIRENV),
})

def _archive_impl(ctx):
    output = ctx.actions.declare_output(ctx.attrs.output, has_content_based_path = False)
    members = ctx.actions.write("members", ctx.attrs.objects, has_content_based_path = False)
    ctx.actions.run(
        cmd_args(
            ctx.attrs.archiver[RunInfo],
            "crs",
            output.as_output(),
            cmd_args(members, format = "@{}", hidden = ctx.attrs.objects),
        ),
        category = "glibc_archive",
        clear_environment = True,
    )
    return [DefaultInfo(default_output = output)]

_archive_rule = rule(impl = _archive_impl, attrs = {
    "archiver": attrs.exec_dep(providers = [RunInfo]),
    "objects": attrs.list(attrs.source()),
    "output": attrs.string(),
})

def _target(prefix, path):
    return prefix + "-" + path.replace("/", "-")

def _versions(cpu, inventory, driver_flags, preprocess):
    """The library versions, from the shlib-versions and Versions files."""
    for name, paths in [
        ("shlib-versions", inventory.shlib_versions),
        ("Versions", inventory.versions),
    ]:
        generate(
            name = name + ".in",
            target_cpu = _CPUS[cpu].target_cpu,
            args = ["/^[ \t]*%/!s/#.*$//;/^[ \t]*$/d;s/^[ \t]*%/#/"] + ["$(location {})/{}".format(SOURCE, path) for path in paths],
            capture = True,
            tool = SED,
        )
        generate(
            name = name + ".i",
            target_cpu = _CPUS[cpu].target_cpu,
            args = driver_flags + ["-E", "-undef"] + preprocess(":generated-config") + [
                "-D_LIBC_REENTRANT",
                "-include",
                "../include/libc-symbols.h",
                "-DTOP_NAMESPACE=glibc",
                "-x",
                "assembler-with-cpp",
                "$(location :{}.in)".format(name),
            ],
            capture = True,
            inputs = [SOURCE],
            tool = ":clang",
            working_directory = ":source[csu]",
        )
        generate(
            name = name + ".v",
            target_cpu = _CPUS[cpu].target_cpu,
            args = [
                "/^[ \t]*#/d;/^[ \t]*$/d",
                "$(location :{}.i)".format(name),
            ],
            capture = True,
            tool = SED,
        )
    _script(cpu, "soversions.i", "scripts/soversions.awk", ["$(location :shlib-versions.v)"])
    _script(cpu, "Versions.def", "scripts/versionlist.awk", ["$(location :Versions.v)"])
    generate(
        name = "Versions.default",
        target_cpu = _CPUS[cpu].target_cpu,
        args = [
            "$1 == \"DEFAULT\" && NF > 3 { print $2 \" : \" $4 }",
            "$(location :soversions.i)",
        ],
        capture = True,
        tool = GAWK,
    )
    _script(cpu, "Versions.all", "scripts/firstversions.awk", [
        "$(location :Versions.default)",
        "$(location :Versions.def)",
    ])

    # The version scripts of the libraries, and first-versions.h. The awk
    # program sorts through a pipe and renames what it wrote.
    generate(
        name = "versions",
        target_cpu = _CPUS[cpu].target_cpu,
        args = [
            "-v",
            "buildroot=",
            "-v",
            "defsfile=$(location :Versions.all)",
            "-v",
            "move_if_change=mv -f",
            "-f",
            "$(location {})/scripts/versions.awk".format(SOURCE),
            "$(location :Versions.v)",
        ],
        chdir = True,
        directory = True,
        env = _AWK_ENV,
        files = ["first-versions.h"] + sorted({
            arg.split(_BUILD + "/")[1]: None
            for args in inventory.links.values()
            for arg in args
            if arg.startswith("-Wl,--version-script=")
        }),
        tool = GAWK,
    )

# Some of the awk programs sort through a pipe, and print nothing when they
# cannot. GAWK names the shell, and this the programs that it runs.
_AWK_ENV = {
    "LC_ALL": "C",
    "PATH": "$(location :userland)/bin",
}

def _script(cpu, name, script, args = [], tool = GAWK, stdin = None, source = SOURCE):
    generate(
        name = name,
        target_cpu = _CPUS[cpu].target_cpu,
        args = (["-f"] if tool == GAWK else []) + ["$(location {})/{}".format(source, script)] + args,
        capture = True,
        env = _AWK_ENV if tool == GAWK else {"LC_ALL": "C"},
        inputs = [source],
        output = name.split("/")[-1],
        stdin = stdin,
        tool = tool,
    )

# Library modules that are not in shlib-versions, from Makeconfig.
_BUILD_LIST = "iconvprogs iconvdata ldconfig libmemusage libpcprofile librpcsvc locale_programs memusagestat nonlib nscd extramodules libnldbl libsupport testsuite testsuite_internal"

def _generated(cpu, inventory, driver_flags, preprocess):
    """The files compiles read from the build directory. Each tree holds what
    the programs that make the next one read."""
    config = {"config.h": inventory.files["config.h"]}
    _tree(
        name = "generated-config",
        contents = config,
    )
    _versions(cpu, inventory, driver_flags, preprocess)
    _script(cpu, "libc-modules.h", "scripts/gen-libc-modules.awk", [
        "-v",
        "buildlist=" + _BUILD_LIST,
        "$(location :soversions.i)",
    ])
    _script(cpu, "abi-versions.h", "scripts/abi-versions.awk", ["$(location :Versions.all)"])
    _script(cpu, "libc-abis.h", "scripts/gen-libc-abis", [cpu + "-pc-linux-gnu"], stdin = ":source[libc-abis]", tool = BASH)
    _script(cpu, "dl-tunable-list.h", "scripts/gen-tunables.awk", [
        "$(location {})/{}".format(SOURCE, path)
        for path in inventory.tunables
    ])
    _script(cpu, "syscall.h", "sysdeps/unix/sysv/linux/gen-syscall-h.awk", [
        "$(location {})/sysdeps/unix/sysv/linux/syscall-names.list".format(SOURCE),
    ])
    _script(cpu, "posix-conf-vars-def.h", "scripts/gen-posix-conf-vars.awk", [
        "$(location {})/posix/posix-conf-vars.list".format(SOURCE),
    ])
    _script(cpu, "C-translit.h", "locale/gen-translit.py", stdin = ":source[locale/C-translit.h.in]", tool = PYTHON)
    generate(
        name = "plural.c",
        target_cpu = _CPUS[cpu].target_cpu,
        args = [
            "--yacc",
            "--no-lines",
            "--name-prefix=__gettext",
            "--output=plural.c",
            "$(location {})/intl/plural.y".format(SOURCE),
        ],
        chdir = True,
        directory = True,
        env = {"TMPDIR": "."},
        files = ["plural.c"],
        tool = BISON,
    )
    scripted = {
        "abi-versions.h": ":abi-versions.h",
        "libc-abis.h": ":libc-abis.h",
        "libc-modules.h": ":libc-modules.h",
    }
    _tree(
        name = "generated-modules",
        contents = config,
        srcs = scripted,
    )

    # Files that Clang computes.
    compile = driver_flags + inventory.heads[0] + [
        "-fmath-errno",
        "-ftls-model=initial-exec",
    ] + preprocess(":generated-modules") + [
        "-D_LIBC_REENTRANT",
        "-include",
        "$(location :libc-modules.h)",
        "-DMODULE_NAME=libc",
        "-include",
        "../include/libc-symbols.h",
        "-DTOP_NAMESPACE=glibc",
    ]
    for name, sym in inventory.constants.items():
        generate(
            name = name,
            target_cpu = _CPUS[cpu].target_cpu,
            args = [
                "$(location :as-const.py)",
                "$(location {})/scripts".format(SOURCE),
                "$(location {})/{}".format(SOURCE, sym),
                "$(exe :clang)",
            ] + compile + ["-DGEN_AS_CONST_HEADERS"],
            capture = True,
            inputs = [SOURCE],
            tool = PYTHON,
            working_directory = ":source[csu]",
        )
        scripted[name] = ":" + name
    write_file(
        name = "empty.c",
        content = "",
    )
    generate(
        name = "gcc-macros.h.in",
        target_cpu = _CPUS[cpu].target_cpu,
        args = compile + [
            "-E",
            "-dM",
            "$(location :empty.c)",
        ],
        capture = True,
        inputs = [SOURCE],
        tool = ":clang",
        working_directory = ":source[csu]",
    )
    generate(
        name = "gcc-macros.h",
        target_cpu = _CPUS[cpu].target_cpu,
        args = [
            "s/^#define /#define GCCMACRO/",
            "$(location :gcc-macros.h.in)",
        ],
        capture = True,
        tool = SED,
    )
    for output, source in [
        ("errlist-data-aux", "errlist-data-gen.c"),
        ("siglist-aux", "siglist-gen.c"),
    ]:
        for suffix, flags in [
            ("", ["-fPIE"]),
            ("-shared", ["-DPIC", "-DSHARED", "-fPIC"]),
        ]:
            generate(
                name = output + suffix + ".S",
                target_cpu = _CPUS[cpu].target_cpu,
                args = compile + flags + [
                    "-D_IO_MTSAFE_IO",
                    "-fno-stack-protector",
                    "-DSTACK_PROTECTOR_LEVEL=0",
                    "-S",
                    "-o",
                    "-",
                    source,
                ],
                capture = True,
                inputs = [SOURCE],
                tool = ":clang",
                working_directory = ":source[stdio-common]",
            )
            scripted["stdio-common/{}{}.S".format(output, suffix)] = ":{}{}.S".format(output, suffix)
    _tree(
        name = "generated",
        contents = {path: text for path, text in inventory.files.items() if not path.startswith("include/")},
        srcs = scripted | {
            "dl-tunable-list.h": ":dl-tunable-list.h",
            "first-versions.h": ":versions[first-versions.h]",
            "gcc-macros.h": ":gcc-macros.h",
            "intl/plural.c": ":plural.c[plural.c]",
            "locale/C-translit.h": ":C-translit.h",
            "misc/bits/syscall.h": ":syscall.h",
            "posix/posix-conf-vars-def.h": ":posix-conf-vars-def.h",
        },
    )

def _compiles(cpu, inventory, driver_flags, isystem):
    """One target per source directory. Returns the target of each object."""
    targets = {}
    for directory, entries in inventory.objects.items():
        # Only the flags this directory uses, each once.
        used = {}
        objects = {}
        for name, (src, index) in entries.items():
            objects[name] = (src, used.setdefault(index, len(used)))
            targets[name] = ":{}[{}]".format(_target("objects", directory), name)
        _objects_rule(**native_attrs({
            "compiler": ":clang",
            "contents": {name: inventory.syscalls[name] for name in entries if name in inventory.syscalls},
            "directory": directory,
            "driver_flags": driver_flags + isystem,
            "flags": [
                (inventory.heads[head] + inventory.own_flags[own], inventory.tails[tail])
                for head, own, tail in [inventory.flags[index] for index in used]
            ],
            "generated": ":generated",
            "includes": inventory.includes,
            "name": _target("objects", directory),
            "objects": objects,
            "source": SOURCE,
            "target_cpu": _CPUS[cpu].target_cpu,
        }))
    return targets

def _archive(cpu, name, objects):
    _archive_rule(**native_attrs({
        "archiver": ":llvm-ar",
        "name": _target("archive", name),
        "objects": objects,
        "output": name.split("/")[-1],
        "target_cpu": _CPUS[cpu].target_cpu,
    }))

def _links(cpu, inventory, driver_flags, objects):
    """Archives, relocatable links and shared libraries. Returns the target
    of each."""
    targets = dict(objects)
    archives = {
        name: [
            "{}/{}".format(directory, member) if directory else member
            for directory, members in runs
            for member in members.split(" ")
        ]
        for name, runs in inventory.archives.items()
    }

    # What libraries that use the deprecated RPC symbols link against: libc with
    # the objects that define those in place of the ones that only keep them
    # for existing programs.
    compat = archives["sunrpc/librpc_compat_pic.a"]
    replaced = [member.replace("/compat-", "/") for member in compat]
    archives["linkobj/libc_pic.a"] = [member for member in archives["libc_pic.a"] if member not in replaced] + compat
    for name, members in archives.items():
        _archive(cpu, name, [objects[member] for member in members])
        targets[name] = ":" + _target("archive", name)
    for name in inventory.links:
        targets[name] = ":" + _target("link", name)
    targets["libc_pic.os.clean"] = ":libc_pic.os.clean"

    # The sections behind gnu/stubs.h.
    generate(
        name = "libc_pic.os.clean",
        target_cpu = _CPUS[cpu].target_cpu,
        args = [
            "--wildcard",
            "--remove-section=.gnu.glibc-stub.*",
            "$(location {})".format(targets["libc_pic.os"]),
        ],
        output = "libc_pic.os.clean",
        tool = ":llvm-objcopy",
    )

    # Where a link without -nostdlib finds its startup files and -lc.
    filegroup(
        name = "link-search",
        srcs = {
            "crti.o": targets["csu/crti.o"],
            "crtn.o": targets["csu/crtn.o"],
            "libc.so": targets["libc.so"],
        },
    )

    def argument(arg):
        if _BUILD not in arg:
            return arg
        prefix, path = arg.split(_BUILD + "/")
        target = ":versions[{}]".format(path) if path.endswith(".map") else targets[path]
        return "{}$(location {})".format(prefix, target)

    for name, args in inventory.links.items():
        search = [] if "-nostdlib" in args else [
            "-B$(location :link-search)",
            "-L$(location :link-search)",
        ]
        generate(
            name = _target("link", name),
            target_cpu = _CPUS[cpu].target_cpu,
            args = driver_flags + search + [argument(arg) for arg in args],
            output = name.split("/")[-1],
            output_flags = ["-o"],
            tool = ":clang",
        )
    return targets

# Linker scripts, as Makerules and math/Makefile print them.
def _linker_script(name, output_format, body, note = ""):
    write_file(
        name = name,
        content = "/* GNU ld script\n{}*/\nOUTPUT_FORMAT({})\n{}\n".format(note, output_format, body),
    )

_STARTUP_FILES = ["crt1.o", "crti.o", "crtn.o", "gcrt1.o", "grcrt1.o", "Mcrt1.o", "rcrt1.o", "Scrt1.o"]

# The libraries upstream installs a .so link to.
_LINKED_LIBRARIES = [
    "hesiod/libnss_hesiod.so",
    "locale/libBrokenLocale.so",
    "malloc/libc_malloc_debug.so",
    "mathvec/libmvec.so",
    "nptl_db/libthread_db.so",
    "nss/libnss_compat.so",
    "nss/libnss_db.so",
    "resolv/libanl.so",
    "resolv/libresolv.so",
]

def _installed_archives(inventory):
    """The archives installed as they are, by name."""
    archives = {name.split("/")[-1]: name for name in inventory.archives}
    return {
        base: name
        for base, name in archives.items()
        if not base.endswith("_pic.a") and base not in ["libm.a", "rtld-libc.a"]
    }

def _static_files(inventory):
    """What usr/lib64 holds for programs to link into themselves."""
    return _STARTUP_FILES + _installed_archives(inventory).keys() + ["libm-{}.a".format(VERSION), "libm.a", "libmcheck.a"]

def _library_path(cpu, soname):
    """Where an installation holds a library: AArch64's loader is in lib."""
    loader = _CPUS[cpu].loader
    return loader if loader.endswith("/" + soname) else "lib64/" + soname

def _installation(cpu, inventory, targets):
    output_format = _CPUS[cpu].output_format
    libraries = {}
    for name, args in inventory.links.items():
        sonames = [arg.split("=")[1] for arg in args if arg.startswith("-Wl,-soname=")]
        if sonames and not name.startswith("linkobj/"):
            libraries[name] = _library_path(cpu, sonames[0])
    _linker_script(
        "libc.so",
        output_format,
        "GROUP ( /lib64/libc.so.6 /usr/lib64/libc_nonshared.a  AS_NEEDED ( /{} ) )".format(_CPUS[cpu].loader),
        note = "   Use the shared library, but some functions are only in\n   the static library, so try that secondarily.  ",
    )
    _linker_script("libm.so", output_format, "GROUP ( /lib64/libm.so.6  AS_NEEDED ( /lib64/libmvec.so.1 ) )")
    _linker_script("libm.a", output_format, "GROUP ( /usr/lib64/libm-{}.a /usr/lib64/libmvec.a )".format(VERSION))
    srcs = {path: targets[name] for name, path in libraries.items()}
    srcs |= {
        "usr/lib64/libc.so": ":libc.so",
        "usr/lib64/libm-{}.a".format(VERSION): targets["math/libm.a"],
        "usr/lib64/libm.a": ":libm.a",
        "usr/lib64/libm.so": ":libm.so",
        "usr/lib64/libmcheck.a": targets["malloc/mcheck-init.o"],
    }
    for name in _STARTUP_FILES:
        srcs["usr/lib64/" + name] = targets["csu/" + name]
    for base, name in _installed_archives(inventory).items():
        srcs["usr/lib64/" + base] = targets[name]

    # Upstream installs links; a copy names the same library by its soname.
    for name in _LINKED_LIBRARIES:
        srcs["usr/lib64/" + name.split("/")[-1]] = targets[name]
    for path, src in inventory.headers.items():
        if not src.startswith(_BUILD + "/"):
            target = ":source[{}]".format(src)
        elif src.startswith(_BUILD + "/include/"):
            target = ":installed-headers[{}]".format(src[len(_BUILD) + 1:])
        else:
            target = ":generated[{}]".format(src[len(_BUILD) + 1:])
        srcs["usr/include/" + path] = target
    _tree(
        name = "installed-headers",
        contents = {path: text for path, text in inventory.files.items() if path.startswith("include/")},
    )
    filegroup(
        name = "headers",
        srcs = {
            path.removeprefix("usr/include/"): target
            for path, target in srcs.items()
            if path.startswith("usr/include/")
        },
    )
    for name in _LICENSES:
        srcs["usr/share/licenses/glibc/" + name] = ":source[{}]".format(name)
    filegroup(
        name = "installation",
        srcs = srcs,
    )

def _abilists(cpu, version):
    """The release's list of symbols of each library it has."""
    target = _CPUS[cpu]
    return {
        # x86_64's vector functions are not in its x32 and 64-bit directories.
        soname: target.abilists.replace("/64/", "/" if name == "libmvec" else "/64/").format(name)
        for soname, name in (_LISTED_LIBRARIES | {target.loader.split("/")[-1]: "ld"}).items()
        if soname not in target.lacks.get(version, [])
    }

def _release(version, cpu, inventory, headers, files):
    """What linking against an older release takes: its headers, and libraries
    that have its symbols and versions but no code.

    installation-VERSION is a sysroot like installation, though nothing can run
    in it. headers says how the release's headers differ from the inventory's,
    and files is the text of those its Makefiles print. The archives and startup
    files are those of the current version: programs hold them, so they need no
    match on the system.
    """
    abilists = _abilists(cpu, version)
    lacks = _CPUS[cpu].lacks.get(version, [])
    source = ":glibc-" + version
    sources = {}
    for path, src in (inventory.headers | headers).items():
        if src != None:
            sources[path] = src
    project_files(
        name = "source-" + version,
        target_cpu = _CPUS[cpu].target_cpu,
        files = sorted({
            path: None
            for path in sources.values() + abilists.values() + _RELEASE_LICENSES
            if not path.startswith(_BUILD)
        }),
        tree = source,
    )
    _script(cpu, "syscall.h-" + version, "sysdeps/unix/sysv/linux/gen-syscall-h.awk", [
        "$(location {})/sysdeps/unix/sysv/linux/syscall-names.list".format(source),
    ], source = source)
    _tree(
        name = "printed-" + version,
        contents = files,
    )
    srcs = {}
    for path, src in sources.items():
        if not src.startswith(_BUILD):
            target = ":source-{}[{}]".format(version, src)
        elif path == "bits/syscall.h":
            target = ":syscall.h-" + version
        elif path in files:
            target = ":printed-{}[{}]".format(version, path)
        elif path.startswith("gnu/lib-names") and lacks:
            # This version's, without the libraries the release lacks.
            target = ":{}-{}".format(path, version)
            generate(
                name = "{}-{}".format(path, version),
                target_cpu = _CPUS[cpu].target_cpu,
                args = ["/\"{}\"/d".format(soname.replace(".", "[.]")) for soname in lacks] + [
                    "$(location :installation[usr/include/{}])".format(path),
                ],
                capture = True,
                output = path.split("/")[-1],
                tool = SED,
            )
        else:
            # gnu/stubs.h and gnu/lib-names.h are this version's.
            target = ":installation[usr/include/{}]".format(path)
        srcs[path] = target
    filegroup(
        name = "headers-" + version,
        srcs = srcs,
    )
    srcs = {"usr/include/" + path: target for path, target in srcs.items()}

    for soname, abilist in abilists.items():
        name = "{}-{}".format(soname, version)
        generate(
            name = name + "-source",
            target_cpu = _CPUS[cpu].target_cpu,
            args = [
                "$(location :stub.py)",
                "$(exe :llvm-readelf)",
                "$(location :installation[{}])".format(_library_path(cpu, soname)),
                "$(location :source-{}[{}])".format(version, abilist),
                version,
            ],
            chdir = True,
            directory = True,
            files = ["stub.map", "stub.s"],
            tool = PYTHON,
        )
        generate(
            name = name,
            target_cpu = _CPUS[cpu].target_cpu,
            args = _driver_flags(cpu) + [
                "-shared",
                "-nostdlib",
                "-Wl,-soname=" + soname,
                "-Wl,--version-script=$(location :{}-source[stub.map])".format(name),
                "$(location :{}-source[stub.s])".format(name),
            ],
            output = soname,
            output_flags = ["-o"],
            tool = ":clang",
        )
        srcs[_library_path(cpu, soname)] = ":" + name
        link = soname.rsplit(".so.", 1)[0] + ".so"
        if link in [path.split("/")[-1] for path in _LINKED_LIBRARIES]:
            srcs["usr/lib64/" + link] = ":" + name
    for path in ["libc.so", "libm.so"] + _static_files(inventory):
        srcs["usr/lib64/" + path] = ":installation[usr/lib64/{}]".format(path)
    if "libmvec.so.1" not in abilists:
        # libm.so is a linker script that names both.
        srcs["usr/lib64/libm.so"] = ":libm.so.6-" + version
    for name in _RELEASE_LICENSES:
        srcs["usr/share/licenses/glibc/" + name] = ":source-{}[{}]".format(version, name)
    filegroup(
        name = "installation-" + version,
        srcs = srcs,
    )

def glibc_sources():
    """The sources and scripts, from the x86_64 package, for another CPU's."""
    for name in ["glibc-" + version for version in [VERSION] + RELEASES] + SCRIPTS:
        amd64_dep(
            name = name,
            actual = "cellar//bootstrap/stage1/glibc:" + name,
        )

def glibc_tools(cpu):
    """The programs that build glibc, and resource, a Clang resource directory
    for its target."""
    for name, actual in _PROGRAMS.items():
        amd64_dep(
            name = name,
            actual = actual,
        )
    include = "lib/clang/{}/include".format(LLVM_MAJOR)
    project_files(
        name = "llvm-files",
        target_cpu = _CPUS[cpu].target_cpu,
        files = [include],
        tree = ":llvm",
    )
    filegroup(
        name = "resource",
        srcs = {"include": ":llvm-files[{}]".format(include)} | {
            "lib/{}-unknown-linux-gnu/{}".format(cpu, name): _CPUS[cpu].runtimes.format(name)
            for name in ["clang_rt.crtbegin.o", "clang_rt.crtend.o", "libclang_rt.builtins.a"]
        },
    )
    for name in ["clang", "llvm-ar", "llvm-objcopy", "llvm-readelf"]:
        installed_tool(
            name = name,
            installation = LLVM,
            path = "bin/" + name,
        )

def glibc_reference(cpu):
    """What upstream's own build makes. Only tests and inventory.py use it."""
    generate(
        name = "reference",
        target_cpu = _CPUS[cpu].target_cpu,
        args = [
            "--noprofile",
            "--norc",
            "$(location :reference.sh)",
            "$(location {})".format(SOURCE),
            "$(location :llvm)",
            "$(location :resource)",
            "$(location {})".format(_CPUS[cpu].linux),
            cpu,
        ] + _REFERENCE_TOOLS,
        chdir = True,
        directory = True,
        tool = BASH,
    )

def glibc(cpu, inventory):
    """Every library, startup file and header glibc installs, without its
    programs, character sets, locales or translations."""
    files = {name: None for name in _LICENSES + ["csu", "libc-abis", "locale/C-translit.h.in", "stdio-common"]}
    for src in inventory.headers.values():
        if not src.startswith(_BUILD):
            files[src] = None
    project_files(
        name = "source",
        target_cpu = _CPUS[cpu].target_cpu,
        files = sorted(files),
        tree = SOURCE,
    )
    isystem = [
        "-isystem",
        "$(location :resource)/include",
        "-isystem",
        "$(location {})".format(_CPUS[cpu].linux),
    ]

    def preprocess(generated):
        return [
            arg.replace(_BUILD, "$(location {})".format(generated)).replace(_DIRECTORY, "csu")
            for arg in inventory.includes
        ] + ["-nostdinc"] + isystem

    driver_flags = _driver_flags(cpu)
    _generated(cpu, inventory, driver_flags, preprocess)
    _installation(cpu, inventory, _links(cpu, inventory, driver_flags, _compiles(cpu, inventory, driver_flags, isystem)))

def glibc_releases(cpu, inventory, headers, files):
    """installation-VERSION and headers-VERSION for each older release, and the
    headers upstream installs, which only tests and release-headers.py use."""
    for version in RELEASES:
        # A release being added has no entry until release-headers.py writes one
        # from the target below.
        _release(version, cpu, inventory, headers.get(version, {}), files.get(version, {}))
        generate(
            name = "release-headers-" + version,
            target_cpu = _CPUS[cpu].target_cpu,
            args = [
                "--noprofile",
                "--norc",
                "$(location :release-headers.sh)",
                "$(location :glibc-{})".format(version),
                "$(location {})".format(_CPUS[cpu].linux),
                cpu,
            ] + _REFERENCE_TOOLS,
            chdir = True,
            directory = True,
            tool = BASH,
        )

def glibc_tests(cpu, inventory):
    """The tests of the port: the inventory is what upstream's build does, what
    Buck builds from it is what upstream installs, and so are the older headers."""
    for name, args in ({
        "inventory": [
            "$(location :inventory.py)",
            "--check",
            "$(location :reference)",
            "$(location {})".format(inventory),
        ],
        "reference": [
            "$(location :compare.py)",
            "$(location :installation)",
            "$(location :reference)/install",
        ],
    } | {
        "release-headers-" + version: [
            "$(location :compare.py)",
            "$(location :installation-{})/usr/include".format(version),
            "$(location :release-headers-{})/install/usr/include".format(version),
            "gnu/stubs",
            "gnu/lib-names",
        ]
        for version in RELEASES
    }).items():
        generate(
            name = name + "-result",
            target_cpu = _CPUS[cpu].target_cpu,
            args = args,
            capture = True,
            tool = PYTHON,
        )
        result_test(
            name = name + "-test",
            target_cpu = _CPUS[cpu].target_cpu,
            result = ":{}-result".format(name),
        )
