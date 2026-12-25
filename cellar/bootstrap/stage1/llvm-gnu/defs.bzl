# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:actions.bzl", "compare_test", "generate", "installed_tool", "result_test")
load("@cellar//bootstrap:defs.bzl", "amd64_dep", "filegroup")
load("@cellar//bootstrap:source.bzl", "write_file")
load("@cellar//bootstrap/stage1:defs.bzl", "c_object")
load("@cellar//bootstrap/stage1/glibc:defs.bzl", "LOADERS", "RELEASES", GLIBC_VERSION = "VERSION")
load("@cellar//bootstrap/stage1/llvm:defs.bzl", "ALIASES", "LLVM_MAJOR")
load("@cellar//bootstrap/stage1/llvm:runtimes.bzl", "BUILTINS_FLAGS", "LIBUNWIND_SOURCES", "X86_64", "clang_compilers", "llvm_runtimes", "runtime_headers")
load("@cellar//bootstrap/stage1/llvm:stages.bzl", "RUNTIME_OUTPUTS")
load("@cellar//bootstrap/stage2/aarch64/llvm:config.bzl", "AARCH64")

LLVM = "cellar//bootstrap/stage1/llvm"

RESOURCE = "lib/clang/{}/".format(LLVM_MAJOR)

# The CPUs with a glibc, each with its config for musl. x86_64 programs build
# both toolchains, and `programs` are what each kind of toolchain has in bin, by
# the prefix of its name, with the target those programs were built for.
_CPUS = {
    "aarch64": struct(
        capture = "cellar//bootstrap/stage2/aarch64/llvm:capture",
        chdir = "cellar//bootstrap/stage2/aarch64/llvm:chdir",
        glibc = "cellar//bootstrap/stage2/aarch64/glibc",
        musl = AARCH64,
        programs = {
            "": ("cellar//bootstrap/stage2/aarch64/llvm:toolchain", AARCH64.triple),
            "cross-": (":llvm", X86_64.triple),
        },
    ),
    "x86_64": struct(
        capture = True,
        chdir = True,
        glibc = "cellar//bootstrap/stage1/glibc",
        musl = X86_64,
        programs = {
            "": (":llvm", X86_64.triple),
        },
    ),
}

def _config(cpu, release = None):
    """The runtime macros' config for a CPU with glibc's current version or an
    older release."""
    target = _CPUS[cpu]
    musl = target.musl
    return struct(
        abi = musl.abi,
        builtins_flags = musl.builtins_flags,
        builtins_sources = musl.builtins_sources,
        cpu = musl.cpu,
        glibc = True,
        libc_headers = "{}:headers{}".format(target.glibc, "-" + release if release else ""),
        linux = musl.linux,
        object_format = musl.object_format,
        outline_atomics = musl.outline_atomics,
        triple = cpu + "-unknown-linux-gnu",
    )

def _driver_configuration(cpu):
    """The files that point Clang at an installation's own sysroot."""
    triple = cpu + "-unknown-linux-gnu"
    flags = [
        "--sysroot=<CFGDIR>/../sysroot",
        "-rtlib=compiler-rt",
        "-unwindlib=libunwind",
        "-stdlib=libc++",
        "-fuse-ld=lld",
    ]

    write_file(
        name = triple + ".cfg",
        content = "\n".join(flags) + "\n",
    )

    # Clang reads the file named for its built-in target, which is musl, when no
    # --target is given. This makes glibc the target of the installation.
    write_file(
        name = "default.cfg",
        content = "\n".join(["--target=" + triple] + flags) + "\n",
    )

def gnu_toolchains(cpu):
    """toolchain, and toolchain-RELEASE for programs that also run with an older
    glibc. For AArch64 those hold AArch64 programs, and cross-toolchain and
    cross-toolchain-RELEASE are the same for use on x86_64."""

    # The runtime macros name their sources in the package that calls them.
    for name in ["compiler-source", "headers.sh", "runtimes-source"]:
        amd64_dep(
            name = name,
            actual = "{}:{}".format(LLVM, name),
        )
    amd64_dep(
        name = "llvm",
        actual = LLVM + ":toolchain",
    )
    runtime_headers(_config(cpu))
    filegroup(
        name = "sysroot-libunwind",
        srcs = {"usr/include": ":libunwind-installed-headers"},
    )
    _driver_configuration(cpu)
    for release in [None] + RELEASES:
        _toolchain(cpu, release)

def _toolchain(cpu, release):
    """The runtimes are compiled for each release: what they use of the C library
    depends on its headers."""
    target = _CPUS[cpu]
    suffix = "-" + release if release else ""
    stage = "gnu" + suffix
    glibc = "{}:installation{}".format(target.glibc, suffix)
    config = _config(cpu, release)
    clang_compilers(
        archiver = LLVM + ":stage3-llvm-llvm-ar",
        config = config,
        stage = stage,
        tree = ":llvm",
    )
    llvm_runtimes(stage, config)

    # The builtins hide C's personality routine, which glibc finds here by name.
    c_object(
        name = "gcc_personality_v0.o" + suffix,
        src = ":runtimes-source[compiler-rt/lib/builtins/gcc_personality_v0.c]",
        flags = [flag for flag in BUILTINS_FLAGS if flag not in [
            "-fvisibility=hidden",
            "-DVISIBILITY_HIDDEN",
        ]],
        headers = [
            ":compiler-source",
            ":runtimes-source",
        ],
        object_name = "gcc_personality_v0.o",
        target_cpu = config.cpu,
        toolchain = ":{}-cc".format(stage),
    )

    # GCC's unwinder library, which glibc opens for pthread_exit and backtrace and
    # which Rust and C++ shared libraries share to unwind through one another. It
    # is libunwind under GCC's name and symbol versions.
    generate(
        name = "libgcc_s.so.1" + suffix,
        target_cpu = config.cpu,
        args = [
            "--target=" + config.triple,
            "--sysroot=/nonexistent",
            "-fuse-ld=lld",
            "-nostdlib",
            "-shared",
            "-Wl,-soname=libgcc_s.so.1",
            "-Wl,--version-script=$(location cellar//bootstrap/stage1/llvm-gnu:libgcc_s.map)",
            "-Wl,-z,defs",
            "-Wl,-z,relro",
            "-Wl,-z,now",
        ] + ["$(location :{}-libunwind-{})".format(stage, i) for i in range(len(LIBUNWIND_SOURCES))] + [
            "$(location :gcc_personality_v0.o{})".format(suffix),
            "$(location :{}-libclang_rt.builtins.a)".format(stage),
            "$(location {}[lib64/libc.so.6])".format(glibc),
            "$(location {}[usr/lib64/libc_nonshared.a])".format(glibc),
            "$(location {}[{}])".format(glibc, LOADERS[cpu]),
        ],
        output = "libgcc_s.so.1",
        output_flags = ["-o"],
        tool = ":{}-driver".format(stage),
    )

    runtimes = {
        RESOURCE + "lib/{}/{}".format(
            config.triple,
            name,
        ): ":{}-{}".format(stage, name)
        for name in [
            "clang_rt.crtbegin.o",
            "clang_rt.crtend.o",
            "libclang_rt.builtins.a",
        ]
    }

    # The kernel's headers and libunwind's join glibc's, and libgcc_s joins its
    # libraries.
    filegroup(
        name = "sysroot-additions" + suffix,
        srcs = {
            "lib64/libgcc_s.so.1": ":libgcc_s.so.1" + suffix,
            "usr/include": config.linux + ":headers",
            "usr/lib64/libgcc_s.so": ":libgcc_s.so.1" + suffix,
        },
    )

    generate(
        name = "sysroot" + suffix,
        target_cpu = config.cpu,
        args = [
            "--noprofile",
            "--norc",
            "$(location :headers.sh)",
            "$(exe cellar//bootstrap/stage1/coreutils-final:mkdir)",
            "$(exe cellar//bootstrap/stage1/coreutils-final:cp)",
            "$(location {})".format(glibc),
            "$(location :sysroot-additions{})".format(suffix),
            "$(location :sysroot-libunwind)",
        ],
        chdir = True,
        directory = True,
        env = {
            "LC_ALL": "C",
            "PATH": "/nonexistent-bootstrap-path",
        },
        tool = "cellar//bootstrap/stage1/bash:bash",
    )

    # LLVM's programs with a glibc sysroot and the runtimes for it. Programs link
    # glibc dynamically, and libc++ and libunwind statically.
    for prefix, (programs, default_triple) in target.programs.items():
        filegroup(
            name = prefix + "toolchain" + suffix,
            srcs = {
                "bin/" + program: "{}[bin/{}]".format(programs, program)
                for program in [
                    "clang",
                    "ld.lld",
                    "llvm",
                ] + ALIASES.keys()
            } | {
                "bin/{}.cfg".format(config.triple): ":{}.cfg".format(config.triple),
                "bin/{}.cfg".format(default_triple): ":default.cfg",
                "include": ":libcxx-headers",
                RESOURCE + "include": ":llvm[{}include]".format(RESOURCE),
                "share/licenses": ":llvm[share/licenses]",
                "sysroot": ":sysroot" + suffix,
            } | {
                "lib/{}/{}".format(
                    config.triple,
                    library,
                ): ":{}-{}".format(stage, library)
                for library in [
                    "libc++.a",
                    "libc++abi.a",
                    "libc++experimental.a",
                    "libunwind.a",
                ]
            } | runtimes,
        )

# --- Tests ---

# The programs gnu.sh builds, and what they print. Those of the first kind run
# with the current glibc's loader, since they name the loader by its usual path, where
# the host's is, or none.
_DYNAMIC = RUNTIME_OUTPUTS | {
    "copy": "copied\n",
    "gnu": "glibc {}\n".format(GLIBC_VERSION),
    "throw": "caught 42\n",
}
_STATIC = {
    "static": RUNTIME_OUTPUTS["runtimes"],
    "static-pie": RUNTIME_OUTPUTS["runtimes"],
}

def gnu_tests(cpu):
    """toolchain-test checks what the toolchain that runs on x86_64 builds, and
    toolchain-PROGRAM-test runs each program on its own CPU. Each older release
    has the same. The latter need an executor for that CPU."""
    target = _CPUS[cpu]
    config = target.musl
    tests = "cellar//bootstrap/stage1/llvm-gnu:tests/"
    for name in ["installation:acceptance-source", "llvm:tests/runtimes.cc"]:
        amd64_dep(
            name = name.split(":")[1],
            actual = "cellar//bootstrap/stage1/" + name,
        )
    for name, output in (_DYNAMIC | _STATIC).items():
        write_file(
            name = "expected-" + name,
            content = output,
        )
    installed_tool(
        name = "loader",
        target_cpu = config.cpu,
        installation = ":sysroot",
        path = LOADERS[cpu],
    )
    for release in [None] + RELEASES:
        suffix = "-" + release if release else ""
        programs = "toolchain{}-programs".format(suffix)
        generate(
            name = programs,
            target_cpu = config.cpu,
            args = [
                "--noprofile",
                "--norc",
                "$(location {}gnu.sh)".format(tests),
                "$(location :{}toolchain{})".format("" if cpu == "x86_64" else "cross-", suffix),
                cpu,
                release or GLIBC_VERSION,
                "$(location :acceptance-source)",
                "$(location :tests/runtimes.cc)",
                "$(location {}gnu.c)".format(tests),
                "$(location {}throw.cc)".format(tests),
                "$(location {}plugin.cc)".format(tests),
                "$(exe cellar//bootstrap/stage1/grep:grep)",
                "/" + LOADERS[cpu],
            ],
            chdir = True,
            directory = True,
            env = {
                "LC_ALL": "C",
                "PATH": "/nonexistent-bootstrap-path",
                "TMPDIR": ".",
            },
            files = ["passed", "plugin.so"] + _DYNAMIC.keys() + _STATIC.keys(),
            tool = "cellar//bootstrap/stage1/bash:bash",
        )
        result_test(
            name = "toolchain{}-test".format(suffix),
            target_cpu = config.cpu,
            result = ":{}[passed]".format(programs),
        )
        if cpu != "x86_64":
            # The toolchain made of programs for this CPU builds what the one that
            # gnu.sh checks does.
            installed_tool(
                name = "toolchain{}-clang++".format(suffix),
                target_cpu = config.cpu,
                installation = ":toolchain" + suffix,
                path = "bin/clang++",
            )
            generate(
                name = "toolchain{}-native".format(suffix),
                target_cpu = config.cpu,
                exec_cpu = config.cpu,
                args = [
                    "-std=c++23",
                    "-O2",
                    "$(location :tests/runtimes.cc)",
                    "-o",
                    "runtimes",
                ],
                chdir = target.chdir,
                directory = True,
                env = {
                    "LC_ALL": "C",
                    "PATH": "/nonexistent-bootstrap-path",
                    "TMPDIR": ".",
                },
                files = ["runtimes"],
                tool = ":toolchain{}-clang++".format(suffix),
            )
            compare_test(
                name = "toolchain{}-native-test".format(suffix),
                target_cpu = config.cpu,
                actual = ":toolchain{}-native[runtimes]".format(suffix),
                expected = ":{}[runtimes]".format(programs),
            )
        for name in _STATIC:
            installed_tool(
                name = "{}-{}".format(programs, name),
                target_cpu = config.cpu,
                installation = ":" + programs,
                path = name,
            )
        for name in _DYNAMIC.keys() + _STATIC.keys():
            result = "toolchain{}-{}".format(suffix, name)
            generate(
                name = result + "-output",
                target_cpu = config.cpu,
                exec_cpu = config.cpu,
                args = [
                    "--library-path",
                    "$(location :sysroot)/lib64",
                    "$(location :{}[{}])".format(programs, name),
                ] + (["$(location :{}[plugin.so])".format(programs)] if name == "throw" else []) if name in _DYNAMIC else [],
                capture = target.capture,
                tool = ":loader" if name in _DYNAMIC else ":{}-{}".format(programs, name),
            )
            compare_test(
                name = result + "-test",
                target_cpu = config.cpu,
                actual = ":{}-output".format(result),
                expected = ":expected-" + name,
            )
