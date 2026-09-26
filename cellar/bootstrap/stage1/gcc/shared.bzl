# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# What the GCC 4.7 port shares with those of GCC 10 and later, which defs.bzl
# and libstdcxx.bzl describe.

load("@cellar//bootstrap:actions.bzl", "command_test", "compare_test", "concatenate", "configured_tool", "exit_test", "generate", "result_test")
load("@cellar//bootstrap:defs.bzl", "filegroup")
load("@cellar//bootstrap:source.bzl", "write_file")
load("@cellar//bootstrap/stage1:defs.bzl", "c_binary", "c_object", "compiler")

SHARED = "cellar//bootstrap/stage1/gcc"

GCC40 = "cellar//bootstrap/stage1/gcc40"

MUSL = "cellar//bootstrap/stage1/musl12"

SED = "cellar//bootstrap/stage1/sed:sed"

CATM = "cellar//bootstrap/stage0-posix/mescc-tools-extra:catm"

EXPECT_EXIT = "cellar//bootstrap/stage1/tools:expect-exit"

# Every compiler stage instantiates the generators and support libraries anew.
# Host programs link their predecessor's C runtime and C++ library; target
# libraries are built by, and belong to, the newly built compiler.
STAGES = [
    "stage1",
    "stage2",
    "stage3",
]

REPRODUCIBLE_FLAGS = [
    "-frandom-seed=bootstrap",
    "-g0",
    "-Wno-builtin-macro-redefined",
    '-D__DATE__="Jan  1 1970"',
    '-D__TIME__="00:00:00"',
    '-D__TIMESTAMP__="Thu Jan  1 00:00:00 1970"',
]

# Each stage recompiles the already regenerated binutils zlib.
ZLIB_OBJECTS = [
    "adler32",
    "compress",
    "crc32",
    "deflate",
    "gzclose",
    "gzlib",
    "gzread",
    "gzwrite",
    "infback",
    "inffast",
    "inflate",
    "inftrees",
    "trees",
    "uncompr",
    "zutil",
]

def gcc_compiler(name, command, sysroot, binutils):
    """A static x86_64 GCC compiler that runs on musl 1.2.5.

    Args:
        name: target name.
        command: the driver, as a runnable target.
        sysroot: the C library and runtime the driver links against.
        binutils: package whose ar and ld archive and link its output.
    """
    compiler(
        name = name,
        abi = "x86_64-sysv",
        archive_flags = ["crsD"],
        archive_format = "ar",
        archiver = binutils + ":ar",
        cflags = REPRODUCIBLE_FLAGS,
        compiler = command,
        execution_runtime = MUSL + ":runtime",
        family = "gcc",
        ldflags = ["-static"],
        linker = binutils + ":ld",
        object_format = "elf64-x86-64",
        sysroot = sysroot,
    )

def _program(name, objects, host_cc, host_runtime, libraries = []):
    c_binary(
        name = name,
        libraries = libraries,
        objects = objects,
        runtime = host_runtime,
        toolchain = host_cc,
    )

def number_tables(source, host_cc, host_runtime):
    """Regenerate libiberty's CRC table and libdecnumber's DPD and BID tables in
    each stage, which must match the release's shipped copies.

    The generators are the crc-generator.c this takes from crc32.c, and
    decDPD.c, which the port builds as each stage's gen-crc-generator and
    gen-decDPD, and bid-tables.c. The decimal tables' values are compared, so
    updated notices do not matter.

    Args:
        source: the release's tree.
        host_cc: the compiler that builds each stage's generators.
        host_runtime: the runtime that they link.
    """
    [
        generate(
            name = name,
            args = args + ["$(location {}[libiberty/crc32.c])".format(source)],
            capture = True,
            output = name,
            tool = SED,
        )
        for name, args in [
            (
                "crc-generator.c",
                [
                    "-n",
                    "/^   #include <stdio.h>/,/^   }/p",
                ],
            ),
            (
                "crc-prefix.c",
                ["/crc_v3\\.txt/{n;q;}"],
            ),
            (
                "crc-suffix.c",
                ["1,/^};$/d"],
            ),
        ]
    ]

    [
        [
            generate(
                name = stage + "-crc-table.c",
                capture = True,
                tool = ":" + stage + "-gen-crc-generator",
            ),
            concatenate(
                name = stage + "-crc32.c",
                inputs = [
                    ":crc-prefix.c",
                    ":" + stage + "-crc-table.c",
                    ":crc-suffix.c",
                ],
                output = "crc32.c",
                tool = CATM,
            ),
            generate(
                name = stage + "-decimal-tables",
                capture = True,
                tool = ":" + stage + "-gen-decDPD",
            ),
            concatenate(
                name = stage + "-decDPD.h",
                inputs = [
                    SHARED + ":generators/decDPD.preamble",
                    ":" + stage + "-decimal-tables",
                ],
                output = "decDPD.h",
                tool = CATM,
            ),
            compare_test(
                name = stage + "-crc-regeneration",
                actual = ":" + stage + "-crc32.c",
                expected = source + "[libiberty/crc32.c]",
            ),
        ]
        for stage in STAGES
    ]

    [
        [
            filegroup(
                name = "decimal-" + kind,
                srcs = {
                    "decDPD.h": header,
                    "decDPDSymbols.h": source + "[libdecnumber/decDPDSymbols.h]",
                },
            ),
            c_object(
                name = "decimal-" + kind + ".o",
                src = SHARED + ":tests/decimal-tables.c",
                flags = [
                    "-O2",
                    "-Werror",
                ],
                headers = [":decimal-" + kind],
                includes = [":decimal-" + kind],
                toolchain = host_cc["stage1"],
            ),
            _program(
                name = "decimal-" + kind + "-program",
                objects = [":decimal-" + kind + ".o"],
                host_cc = host_cc["stage1"],
                host_runtime = host_runtime["stage1"],
            ),
            generate(
                name = "decimal-" + kind + "-values",
                capture = True,
                tool = ":decimal-" + kind + "-program",
            ),
        ]
        for kind, header in [(
            stage + "-regenerated",
            ":" + stage + "-decDPD.h",
        ) for stage in STAGES] + [
            ("fixture", source + "[libdecnumber/decDPD.h]"),
        ]
    ]

    [compare_test(
        name = stage + "-decimal-regeneration",
        actual = ":decimal-" + stage + "-regenerated-values",
        expected = ":decimal-fixture-values",
    ) for stage in STAGES]

    generate(
        name = "bid-preamble",
        args = [
            "/^static const UINT128 reciprocals10_128/,$d",
            "$(location {}[libdecnumber/bid/bid2dpd_dpd2bid.h])".format(source),
        ],
        capture = True,
        tool = SED,
    )

    [
        [
            filegroup(
                name = stage + "-bid-generator-source",
                srcs = {
                    "bid-tables.c": SHARED + ":generators/bid-tables.c",
                    "decDPD.h": ":" + stage + "-decDPD.h",
                    "decDPDSymbols.h": source + "[libdecnumber/decDPDSymbols.h]",
                },
            ),
            c_object(
                name = stage + "-gen-bid.o",
                src = ":" + stage + "-bid-generator-source[bid-tables.c]",
                flags = [
                    "-O2",
                    "-Werror",
                ],
                includes = ["cellar//bootstrap/stage1/gmp:headers"],
                logical_source = "bid-tables.c",
                source_tree = ":" + stage + "-bid-generator-source",
                toolchain = host_cc[stage],
            ),
            _program(
                name = stage + "-gen-bid",
                libraries = ["cellar//bootstrap/stage1/gmp:libgmp.a"],
                objects = [":" + stage + "-gen-bid.o"],
                host_cc = host_cc[stage],
                host_runtime = host_runtime[stage],
            ),
            generate(
                name = stage + "-bid-tables",
                capture = True,
                tool = ":" + stage + "-gen-bid",
            ),
            concatenate(
                name = stage + "-bid2dpd_dpd2bid.h",
                inputs = [
                    ":bid-preamble",
                    ":" + stage + "-bid-tables",
                ],
                output = "bid2dpd_dpd2bid.h",
                tool = CATM,
            ),
        ]
        for stage in STAGES
    ]

    [
        [
            filegroup(
                name = "bid-" + kind,
                srcs = {"bid2dpd_dpd2bid.h": header},
            ),
            c_object(
                name = "bid-" + kind + ".o",
                src = SHARED + ":tests/bid-tables.c",
                flags = [
                    "-O2",
                    "-Werror",
                ],
                includes = [":bid-" + kind],
                toolchain = host_cc["stage1"],
            ),
            _program(
                name = "bid-" + kind + "-program",
                objects = [":bid-" + kind + ".o"],
                host_cc = host_cc["stage1"],
                host_runtime = host_runtime["stage1"],
            ),
            generate(
                name = "bid-" + kind + "-values",
                capture = True,
                tool = ":bid-" + kind + "-program",
            ),
        ]
        for kind, header in [(
            stage + "-regenerated",
            ":" + stage + "-bid2dpd_dpd2bid.h",
        ) for stage in STAGES] + [
            ("fixture", source + "[libdecnumber/bid/bid2dpd_dpd2bid.h]"),
        ]
    ]

    [compare_test(
        name = stage + "-bid-regeneration",
        actual = ":bid-" + stage + "-regenerated-values",
        expected = ":bid-fixture-values",
    ) for stage in STAGES]

def support_library_tests():
    """Run stage1's test programs for libiberty, libcpp and libdecnumber."""
    command_test(
        name = "libiberty-test",
        tool = ":libiberty-test-bin",
    )

    command_test(
        name = "decimal-arithmetic",
        tool = ":decimal-test-bin",
    )

    generate(
        name = "libiberty-temp-run",
        args = ["temp"],
        chdir = True,
        directory = True,
        env = {"TMPDIR": "."},
        files = ["passed"],
        tool = ":libiberty-test-bin",
    )

    result_test(
        name = "libiberty-temp",
        result = ":libiberty-temp-run[passed]",
    )

    command_test(
        name = "libiberty-missing-tmpdir",
        args = [
            "1",
            "$(exe :libiberty-test-bin)",
            "temp",
        ],
        env = {"TMPDIR": "/nonexistent-bootstrap-tmp"},
        tool = EXPECT_EXIT,
    )

    filegroup(
        name = "cpp-fixtures",
        srcs = {
            "input.c": GCC40 + ":cpp-input.c",
            "included.h": GCC40 + ":included.h",
        },
    )

    generate(
        name = "cpp-result",
        args = ["$(location :cpp-fixtures[input.c])"],
        capture = True,
        inputs = [":cpp-fixtures"],
        tool = ":cpp-test-bin",
    )

    compare_test(
        name = "cpp-tokens",
        actual = ":cpp-result",
        expected = GCC40 + ":cpp-expected",
    )

    command_test(
        name = "cpp-missing-include",
        args = [
            "1",
            "$(exe :cpp-test-bin)",
            "$(location " + GCC40 + ":cpp-bad.c)",
        ],
        tool = EXPECT_EXIT,
    )

def front_end_tests():
    """Check stage1's front ends and driver: their diagnostics, that the driver
    does not search PATH for a missing program, and preprocessing."""
    write_file(
        name = "invalid.c",
        content = "int main(void) { return undeclared; }\n",
    )

    write_file(
        name = "invalid.cc",
        content = "template<class T> struct A { typedef typename T::missing type; }; A<int>::type value;\n",
    )

    write_file(
        name = "tiny.c",
        content = "int main(void) { return 0; }\n",
    )

    [
        exit_test(
            name = "frontend-" + frontend + "-diagnostic",
            args = [
                "1",
                "$(exe :stage1-" + frontend + ")",
                "-quiet",
                "-frandom-seed=bootstrap",
                "-nostdinc",
                "$(location :" + source + ")",
                "-o",
                "out",
            ],
        )
        for frontend, source in [
            ("cc1", "invalid.c"),
            ("cc1plus", "invalid.cc"),
        ]
    ]

    exit_test(
        name = "frontend-missing-header",
        args = [
            "1",
            "$(exe :stage1-cc1)",
            "-quiet",
            "-frandom-seed=bootstrap",
            "-nostdinc",
            "$(location " + GCC40 + ":tests/c-language.c)",
            "-o",
            "out",
        ],
    )

    filegroup(
        name = "no-assembler",
        srcs = {"cc1": ":stage1-cc1"},
    )

    # PATH names a directory that holds the missing tool, which the driver
    # must not search. The same command with that directory as a -B prefix
    # succeeds, and -nostdinc keeps newer GCCs from preincluding a header.
    [
        exit_test(
            name = name,
            args = [
                status,
                "$(exe :stage1-xgcc)",
                "-B$(location :{})/".format(tools),
                "-nostdinc",
                "-pipe",
                "-frandom-seed=bootstrap",
                "-c",
                "$(location :tiny.c)",
                "-o",
                "out",
            ],
            env = {
                "PATH": "$(location :stage1-native-tools)",
                "TMPDIR": ".",
            },
        )
        for name, status, tools in [
            ("driver-finds-assembler", "0", "stage1-native-tools"),
            ("driver-missing-assembler", "1", "no-assembler"),
        ]
    ]

    exit_test(
        name = "driver-missing-cc1",
        args = [
            "1",
            "$(exe :stage1-xgcc)",
            "-fsyntax-only",
            "$(location :tiny.c)",
        ],
        env = {
            "PATH": "$(location :no-assembler)",
            "TMPDIR": ".",
        },
    )

    write_file(
        name = "cpp-input.c",
        content = "#define TWICE(x) ((x)+(x))\nTWICE(21)\n",
    )

    write_file(
        name = "cpp-expected.txt",
        content = "((21)+(21))\n",
    )

    generate(
        name = "cpp-output.txt",
        args = [
            "-B$(location :stage1-native-tools)/",
            "-nostdinc",
            "-P",
            "-frandom-seed=bootstrap",
            "$(location :cpp-input.c)",
        ],
        capture = True,
        tool = ":stage1-cpp",
    )

    compare_test(
        name = "driver-preprocessing",
        actual = ":cpp-output.txt",
        expected = ":cpp-expected.txt",
    )

def libstdcxx_test(name, standard, threaded = False, writes = False, source = None):
    """One program each stage's g++ builds in a C++ dialect, and runs, at -O0 and
    -O2. One that writes files runs in its own output directory."""
    return struct(
        source = source or "{}:tests/libstdcxx/{}.cc".format(SHARED, name),
        standard = standard,
        threaded = threaded,
        writes = writes,
    )

# Exceptions across translation units, the standalone ABI library, C++98
# containers, C++11 facilities, threads and streams.
LIBSTDCXX_TESTS = {name: libstdcxx_test(name, **test) for name, test in {
    "exceptions": {"standard": "gnu++11"},
    "supcxx": {"standard": "gnu++98"},
    "containers": {"standard": "gnu++98"},
    "cxx11": {"standard": "gnu++11"},
    "threads": {
        "standard": "gnu++11",
        "threaded": True,
    },
    "streams": {
        "standard": "gnu++98",
        "writes": True,
    },
}.items()}

def libstdcxx_acceptance(gcc, archives, compared, tests = LIBSTDCXX_TESTS):
    """Each stage's archives and g++, the programs it builds, and the comparison
    of stage2 with stage3.

    Args:
        gcc: package of the compilers.
        archives: names of the libraries, without lib and .a.
        compared: the objects and archives to compare, without their stage.
        tests: programs to build, from libstdcxx_test.
    """
    [filegroup(
        name = stage + "-libraries",
        srcs = {"lib" + library + ".a": ":" + stage + "-lib" + library + ".a" for library in archives},
    ) for stage in STAGES]

    [configured_tool(
        name = stage + "-g++",
        args = [
            "-B$(location " + gcc + ":" + stage + "-native-tools)/",
            "-B$(location " + gcc + ":" + stage + "-runtime)/lib/",
            "-L$(location :" + stage + "-libraries)",
            "-nostdinc",
            "-nostdinc++",
            "-isystem",
            "$(location :headers)",
            "-isystem",
            "$(location " + gcc + ":compiler-headers)",
            "-isystem",
            "$(location " + gcc + ":" + stage + "-runtime[include])",
        ],
        env = {"TMPDIR": "."},
        tool = gcc + ":" + stage + "-g++",
    ) for stage in STAGES]

    filegroup(
        name = "tests",
        srcs = {
            "tests/" + name: SHARED + ":tests/libstdcxx/" + name
            for name in [
                "exception.h",
                "throw.cc",
            ]
        } | {
            "tests/" + name + ".cc": test.source
            for name, test in tests.items()
        },
    )

    [generate(
        name = stage + "-" + name + "-" + optimization + "-program",
        args = [
            "-" + optimization,
            "-g0",
            "-frandom-seed=bootstrap",
            "-Werror",
            "-std=" + test.standard,
            "source/tests/" + name + ".cc",
        ] + (["-pthread"] if test.threaded else []) + (["source/tests/throw.cc"] if name in [
            "exceptions",
            "supcxx",
        ] else []) + ([
            "-nodefaultlibs",
            "-Wl,--start-group",
            "-lsupc++",
            "-lgcc",
            "-lc",
            "-Wl,--end-group",
        ] if name == "supcxx" else []) + [
            "-o",
            "program",
        ],
        chdir = True,
        directory = True,
        files = ["program"],
        source_tree = ":tests",
        tool = ":" + stage + "-g++",
    ) for stage in STAGES for name, test in tests.items() for optimization in [
        "O0",
        "O2",
    ]]

    [command_test(
        name = stage + "-" + name + "-" + optimization,
        args = [
            "0",
            "$(location :" + stage + "-" + name + "-" + optimization + "-program[program])",
        ],
        tool = EXPECT_EXIT,
    ) for stage in STAGES for name, test in tests.items() if not test.writes for optimization in [
        "O0",
        "O2",
    ]]

    [[
        generate(
            name = stage + "-" + name + "-" + optimization + "-work",
            args = [
                "0",
                "$(location :" + stage + "-" + name + "-" + optimization + "-program[program])",
            ],
            chdir = True,
            directory = True,
            files = ["passed"],
            tool = EXPECT_EXIT,
        ),
        result_test(
            name = stage + "-" + name + "-" + optimization,
            result = ":" + stage + "-" + name + "-" + optimization + "-work[passed]",
        ),
    ] for stage in STAGES for name, test in tests.items() if test.writes for optimization in [
        "O0",
        "O2",
    ]]

    [compare_test(
        name = "compare-" + name,
        actual = ":stage2-" + name,
        expected = ":stage3-" + name,
    ) for name in compared]

    filegroup(
        name = "stage-comparison",
        srcs = {},
        tests = [":compare-" + name for name in compared],
    )
