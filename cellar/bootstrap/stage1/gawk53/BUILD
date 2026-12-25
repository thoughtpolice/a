# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:actions.bzl", "command_test", "compare_test", "configured_tool", "generate")
load("@cellar//bootstrap:defs.bzl", "export_file", "filegroup")
load("@cellar//bootstrap:source.bzl", "download_file", "untar", "write_file")
load("@cellar//bootstrap/stage1:defs.bzl", "c_binary", "c_object")

GCC = "cellar//bootstrap/stage1/gcc13"

CC = GCC + ":stage3-gcc"

SED = "cellar//bootstrap/stage1/sed-final:sed"

SHELL = "$(exe cellar//bootstrap/stage1/bash:bash)"

FILES = [
    "COPYING",
    "array.c",
    "awk.h",
    "awkgram.y",
    "builtin.c",
    "cint_array.c",
    "cmd.h",
    "command.y",
    "custom.h",
    "debug.c",
    "eval.c",
    "ext.c",
    "field.c",
    "floatcomp.c",
    "floatmagic.h",
    "gawkapi.c",
    "gawkapi.h",
    "gawkmisc.c",
    "gettext.h",
    "int_array.c",
    "interpret.h",
    "io.c",
    "main.c",
    "mpfr.c",
    "msg.c",
    "node.c",
    "nonposix.h",
    "posix/gawkmisc.c",
    "printf.c",
    "profile.c",
    "protos.h",
    "re.c",
    "replace.c",
    "str_array.c",
    "support/attribute.h",
    "support/cdefs.h",
    "support/dfa.c",
    "support/dfa.h",
    "support/dynarray.h",
    "support/flexmember.h",
    "support/getopt.c",
    "support/getopt.h",
    "support/getopt1.c",
    "support/getopt_int.h",
    "support/idx.h",
    "support/intprops-internal.h",
    "support/intprops.h",
    "support/libc-config.h",
    "support/localeinfo.c",
    "support/localeinfo.h",
    "support/malloc/dynarray-skeleton.c",
    "support/malloc/dynarray.h",
    "support/malloc/dynarray_at_failure.c",
    "support/malloc/dynarray_emplace_enlarge.c",
    "support/malloc/dynarray_finalize.c",
    "support/malloc/dynarray_resize.c",
    "support/malloc/dynarray_resize_clear.c",
    "support/random.c",
    "support/random.h",
    "support/regcomp.c",
    "support/regex.c",
    "support/regex.h",
    "support/regex_internal.c",
    "support/regex_internal.h",
    "support/regexec.c",
    "support/verify.h",
    "support/xalloc.h",
    "symbol.c",
    "version.c",
]

download_file(
    name = "gawk-5.3.2.tar.xz",
    hash = "f8c3486509de705192138b00ef2c00bbbdd0e84c30d5c07d23fc73a9dc4cc9cc",
    size_bytes = 3749260,
    urls = ["https://ftp.gnu.org/gnu/gawk/gawk-5.3.2.tar.xz"],
)

untar(
    name = "gawk-5.3.2",
    decompress = "cellar//bootstrap/stage0-posix/mescc-tools-extra:unxz",
    files = FILES,
    flags = ["-x"],
    input = ":gawk-5.3.2.tar.xz",
    only = FILES,
    untar = "cellar//bootstrap/stage1/pax:untar",
)

# What configure finds with musl on x86_64 Linux, without readline, MPFR,
# translations, loadable extensions or persistent memory.
CONFIG_ON = [
    "GETPGRP_VOID",
    "HAVE_ALARM",
    "HAVE_ARPA_INET_H",
    "HAVE_ATEXIT",
    "HAVE_BTOWC",
    "HAVE_CLOCK_GETTIME",
    "HAVE_C_VARARRAYS",
    "HAVE_DECL_TZNAME",
    "HAVE_FCNTL_H",
    "HAVE_FMOD",
    "HAVE_FWRITE_UNLOCKED",
    "HAVE_GAI_STRERROR",
    "HAVE_GETADDRINFO",
    "HAVE_GETDTABLESIZE",
    "HAVE_GETGRENT",
    "HAVE_GETGROUPS",
    "HAVE_GETTIMEOFDAY",
    "HAVE_GRANTPT",
    "HAVE_INTMAX_T",
    "HAVE_INTTYPES_H",
    "HAVE_ISASCII",
    "HAVE_ISBLANK",
    "HAVE_ISWCTYPE",
    "HAVE_ISWLOWER",
    "HAVE_ISWUPPER",
    "HAVE_LANGINFO_CODESET",
    "HAVE_LC_MESSAGES",
    "HAVE_LOCALE_H",
    "HAVE_LONG_LONG_INT",
    "HAVE_LSTAT",
    "HAVE_MBRLEN",
    "HAVE_MBRTOWC",
    "HAVE_MEMCMP",
    "HAVE_MEMCPY",
    "HAVE_MEMMOVE",
    "HAVE_MEMORY_H",
    "HAVE_MEMSET",
    "HAVE_MKSTEMP",
    "HAVE_MKTIME",
    "HAVE_NETDB_H",
    "HAVE_NETINET_IN_H",
    "HAVE_POSIX_OPENPT",
    "HAVE_SETENV",
    "HAVE_SETLOCALE",
    "HAVE_SETSID",
    "HAVE_SIGPROCMASK",
    "HAVE_SNPRINTF",
    "HAVE_SOCKADDR_STORAGE",
    "HAVE_SOCKETS",
    "HAVE_SPAWN_H",
    "HAVE_STDBOOL_H",
    "HAVE_STDDEF_H",
    "HAVE_STDINT_H",
    "HAVE_STDIO_H",
    "HAVE_STDLIB_H",
    "HAVE_STRCASECMP",
    "HAVE_STRCHR",
    "HAVE_STRCOLL",
    "HAVE_STRERROR",
    "HAVE_STRFTIME",
    "HAVE_STRINGIZE",
    "HAVE_STRINGS_H",
    "HAVE_STRING_H",
    "HAVE_STRNCASECMP",
    "HAVE_STROPTS_H",
    "HAVE_STRSIGNAL",
    "HAVE_STRTOD",
    "HAVE_STRTOUL",
    "HAVE_STRUCT_GROUP_GR_PASSWD",
    "HAVE_STRUCT_PASSWD_PW_PASSWD",
    "HAVE_STRUCT_STAT_ST_BLKSIZE",
    "HAVE_STRUCT_TM_TM_ZONE",
    "HAVE_SYSTEM",
    "HAVE_SYS_IOCTL_H",
    "HAVE_SYS_PARAM_H",
    "HAVE_SYS_SELECT_H",
    "HAVE_SYS_SOCKET_H",
    "HAVE_SYS_STAT_H",
    "HAVE_SYS_TIME_H",
    "HAVE_SYS_TYPES_H",
    "HAVE_SYS_WAIT_H",
    "HAVE_TERMIOS_H",
    "HAVE_TIMEGM",
    "HAVE_TMPFILE",
    "HAVE_TM_ZONE",
    "HAVE_TOWLOWER",
    "HAVE_TOWUPPER",
    "HAVE_TZSET",
    "HAVE_UINTMAX_T",
    "HAVE_UNISTD_H",
    "HAVE_UNSIGNED_LONG_LONG_INT",
    "HAVE_USLEEP",
    "HAVE_WAITPID",
    "HAVE_WCHAR_H",
    "HAVE_WCRTOMB",
    "HAVE_WCSCOLL",
    "HAVE_WCTYPE",
    "HAVE_WCTYPE_H",
    "HAVE_WCTYPE_T",
    "HAVE_WINT_T",
    "PRINTF_HAS_A_FORMAT",
    "PRINTF_HAS_F_FORMAT",
    "STDC_HEADERS",
    "_GNU_SOURCE",
]

CONFIG_VALUES = {
    "GETGROUPS_T": "gid_t",
    "PACKAGE": '"gawk"',
    "PACKAGE_BUGREPORT": '"bug-gawk@gnu.org"',
    "PACKAGE_NAME": '"GNU Awk"',
    "PACKAGE_STRING": '"GNU Awk 5.3.2"',
    "PACKAGE_VERSION": '"5.3.2"',
    "SIZEOF_UNSIGNED_INT": "4",
    "SIZEOF_UNSIGNED_LONG": "8",
    "SIZEOF_VOID_P": "8",
    "VERSION": '"5.3.2"',
}

# Commands run in the shell BOOTSTRAP_SHELL names, since an action has no
# /bin/sh.
write_file(
    name = "config.h",
    content = "".join(["#define {} 1\n".format(name) for name in CONFIG_ON] + [
        "#define {} {}\n".format(name, value)
        for name, value in CONFIG_VALUES.items()
    ]) + """\
#include <stdbool.h>
#include <stdlib.h>
static inline const char *bootstrap_shell(void)
{
    const char *shell = getenv("BOOTSTRAP_SHELL");
    return shell ? shell : "/bin/sh";
}
#include "custom.h"
""",
)

[
    generate(
        name = name + "-shell",
        args = [
            "s|execl(\"/bin/sh\"|execl(bootstrap_shell()|",
            "$(location :gawk-5.3.2[{}])".format(name),
        ],
        capture = True,
        output = name,
        tool = SED,
    )
    for name in [
        "builtin.c",
        "io.c",
    ]
]

# As Makefile.am makes the parsers.
[
    [
        generate(
            name = name + "-parser",
            args = [
                "-o",
                name + ".c",
            ] + flags + ["source/{}.y".format(name)],
            chdir = True,
            directory = True,
            env = {"TMPDIR": "."},
            files = [name + ".c"],
            source_tree = ":gawk-5.3.2",
            tool = "cellar//bootstrap/stage1/bison-final:bison",
        ),
        generate(
            name = name + ".c",
            args = [
                "s/parse error/syntax error/g",
                "$(location :{}-parser[{}.c])".format(name, name),
            ],
            capture = True,
            output = name + ".c",
            tool = SED,
        ),
    ]
    for name, flags in [
        ("awkgram", []),
        (
            "command",
            [
                "-p",
                "zz",
            ],
        ),
    ]
]

filegroup(
    name = "source",
    srcs = {path: ":gawk-5.3.2[{}]".format(path) for path in FILES if not path.endswith(".y")} | {
        "awkgram.c": ":awkgram.c",
        "builtin.c": ":builtin.c-shell",
        "command.c": ":command.c",
        "config.h": ":config.h",
        "io.c": ":io.c-shell",
    },
)

SOURCES = [
    "array",
    "awkgram",
    "builtin",
    "cint_array",
    "command",
    "debug",
    "eval",
    "ext",
    "field",
    "floatcomp",
    "gawkapi",
    "gawkmisc",
    "int_array",
    "io",
    "main",
    "mpfr",
    "msg",
    "node",
    "printf",
    "profile",
    "re",
    "replace",
    "str_array",
    "symbol",
    "version",
]

SUPPORT_SOURCES = [
    "dfa",
    "getopt",
    "getopt1",
    "localeinfo",
    "random",
    "regex",
    "malloc/dynarray_at_failure",
    "malloc/dynarray_emplace_enlarge",
    "malloc/dynarray_finalize",
    "malloc/dynarray_resize",
    "malloc/dynarray_resize_clear",
]

[
    c_object(
        name = name.replace("/", "-") + ".o",
        src = ":source[{}.c]".format(name),
        flags = [
            "-O2",
            "-DDEFPATH=\".:/bootstrap/share/awk\"",
            "-DDEFLIBPATH=\"/bootstrap/lib/gawk\"",
            "-DSHLIBEXT=\"so\"",
            "-DHAVE_CONFIG_H",
            "-DGAWK",
            "-DLOCALEDIR=\"/bootstrap/share/locale\"",
        ] + (["-Dsystem=bootstrap_system"] if name == "builtin" else []),
        headers = [":source"],
        includes = [
            ":source",
            ":source[support]",
        ],
        object_name = name.split("/")[-1] + ".o",
        toolchain = CC,
    )
    for name in SOURCES + ["support/" + name for name in SUPPORT_SOURCES]
]

c_binary(
    name = "gawk-bin",
    libraries = ["cellar//bootstrap/stage1/tools-final:libshell.a"],
    objects = [":{}.o".format(name.replace("/", "-")) for name in SOURCES + ["support/" + name for name in SUPPORT_SOURCES]],
    output = "gawk",
    runtime = GCC + ":stage3-link-runtime",
    toolchain = CC,
)

configured_tool(
    name = "gawk",
    env = {"BOOTSTRAP_SHELL": SHELL},
    tool = ":gawk-bin",
)

export_file(name = "tests/language.awk")

export_file(name = "tests/language.expected")

# What 3.0.4 lacks and glibc's scripts use, and a pipe through the shell.
generate(
    name = "language-output",
    args = [
        "-f",
        "$(location :tests/language.awk)",
    ],
    capture = True,
    env = {"PATH": "/nonexistent-bootstrap-path"},
    tool = ":gawk",
)

compare_test(
    name = "language-test",
    actual = ":language-output",
    expected = ":tests/language.expected",
)

# Neither system() nor a pipe may find the host's shell.
[
    command_test(
        name = "missing-shell-" + name,
        args = [
            "1",
            "$(exe :gawk-bin)",
            program,
        ],
        env = {"BOOTSTRAP_SHELL": ""},
        tool = "cellar//bootstrap/stage1/tools:expect-exit",
    )
    for name, program in {
        "pipe": 'BEGIN { "echo host" | getline line; exit line == "" }',
        "system": 'BEGIN { exit system("exit 0") != 0 }',
    }.items()
]

filegroup(
    name = "installation",
    srcs = {
        "bin/gawk": ":gawk-bin",
        "share/licenses/gawk/COPYING": ":gawk-5.3.2[COPYING]",
    },
)
