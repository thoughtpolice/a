#!/usr/bin/env python3
# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

"""Turn the record of a glibc build into a cellar inventory.

reference.sh builds glibc with its own Makefiles. This reads the commands that
make printed and writes, as Starlark data, how each object of the installed
libraries is compiled and which objects each library holds. No build runs it.

    inventory.py path/to/reference inventory.bzl

With --check, it compares the result with an existing inventory instead.
"""

import argparse
import collections
import itertools
import os
import re
import shlex
import sys

OBJECT = re.compile(r"\.(o|os|oS)$")

# Archives of programs and tests, which nothing installed here links.
SKIPPED_ARCHIVES = re.compile(r"libsupport|libtest|/linkobj")

# Objects that are installed as they are. mcheck-init.o becomes libmcheck.a.
INSTALLED_OBJECTS = {"csu/crti.o", "csu/crtn.o", "csu/Mcrt1.o", "malloc/mcheck-init.o"}

# Link outputs of the same kind. linkobj/libc.so also defines the deprecated
# RPC symbols for linking, which the installed libc.so only has at run time.
SKIPPED_LINKS = re.compile(r"iconvdata|sotruss|/tst-|support/|librtld\.map\.o|/mod-")

# What defs.bzl makes by running a program. Every other generated file is a
# few lines that the Makefiles or configure print, which the inventory quotes.
SCRIPTED = re.compile(
    r"(abi-versions|dl-tunable-list|first-versions|gcc-macros|libc-abis|libc-modules)\.h$"
    r"|locale/C-translit\.h$|posix/posix-conf-vars-def\.h$|misc/bits/syscall\.h$|intl/plural\.c$"
    r"|stdio-common/(errlist-data|siglist)-aux(-shared)?\.S$"
)


def fail(*message):
    sys.exit("inventory: " + " ".join(str(m) for m in message))


def commands(log, build):
    """(subdirectory, command) for each command, with continuations joined."""
    source = re.search(r"Entering directory '(.*?/glibc-[\d.]+)(?:/[^']*)?'", log).group(1)
    directories, pending = [], ""
    for line in log.split("\n"):
        m = re.match(r"make(?:\[\d+\])?: (Entering|Leaving) directory '(.*)'", line)
        if m:
            if m.group(1) == "Entering":
                directories.append(os.path.relpath(m.group(2), source))
            elif directories:
                directories.pop()
            continue
        line = pending + line
        if line.endswith("\\"):
            pending = line[:-1] + " "
            continue
        pending = ""
        if line.strip():
            yield (directories[-1] if directories else "."), line.replace(build, "@BUILD@")


def parse_compile(directory, command):
    """(object, entry) of a compile, or None."""
    content = None
    if " | " in command:
        # A system call stub: echoed lines that Clang assembles from its
        # standard input.
        script, command = command.split(" | ", 1)
        content = re.findall(r"echo '([^']*)'", script)
    try:
        words = shlex.split(command)
    except ValueError:
        return None
    if not words or not words[0].endswith("/clang") or "-c" not in words:
        return None
    flags, includes, source, output = [], [], None, None
    words = iter(words[1:])
    for word in words:
        if word == "-o":
            output = next(words)
        elif word in ("-MF", "-MT", "-isystem"):
            next(words)
        elif word in ("-MD", "-MP", "-c", "--no-default-config") or word.startswith("--config="):
            pass
        elif word.startswith("-I"):
            includes.append(re.sub("^-I@BUILD@/" + re.escape(directory) + "$", "-I@BUILD@/@DIRECTORY@", word))
        elif word == "-include":
            flags += [word, next(words)]
        elif word == "-x":
            flags += [word, next(words)]
        elif word in ("-", "/dev/null") or (not word.startswith("-") and word.endswith((".c", ".S"))):
            source = word
        elif word.startswith("-"):
            flags.append(word)
        else:
            fail("unexpected word", word, "in", command)
    if output is None or source is None or not OBJECT.search(output):
        return None
    if (source == "-") != (content is not None):
        fail("cannot tell the source of", output)
    if source.startswith("@BUILD@/"):
        source = os.path.normpath(source)
    elif source not in ("-", "/dev/null"):
        source = os.path.normpath(os.path.join(directory, source))
    # The Makefiles put the flags every C file shares first, then a file's
    # own, then the preprocessor's.
    head = flags.index("-Wold-style-definition") + 1 if "-Wold-style-definition" in flags else 0
    tail = flags.index("-nostdinc") if "-nostdinc" in flags else len(flags)
    return output.removeprefix("@BUILD@/"), {
        "directory": directory,
        "src": source,
        "head": flags[:head],
        "own": flags[head:tail],
        "tail": flags[tail:],
        "includes": includes,
        "content": content,
    }


def split_includes(objects):
    """Factor out the include path nearly every object shares. What an object
    searches before it joins its own flags, and what it searches after, the
    last ones."""
    common = collections.Counter(tuple(e["includes"]) for e in objects.values()).most_common(1)[0][0]
    for name, entry in objects.items():
        mine, n = entry.pop("includes"), len(common)
        if not mine:
            continue
        for i in range(len(mine) - n + 1):
            if tuple(mine[i:i + n]) == common:
                break
        else:
            fail("unusual include path of", name)
        entry["own"] = entry["own"] + mine[:i]
        entry["tail"] = entry["tail"] + mine[i + n:]
    return list(common)


def links(log):
    """The arguments of each relocatable and shared link, but for the search
    paths, which find nothing the arguments do not name."""
    result = {}
    for _, command in log:
        if not re.match(r"\S*/clang ", command) or not (" -r " in command or " -shared " in command):
            continue
        words = shlex.split(command)[1:]
        if "-c" in words or "-S" in words or "-o" not in words:
            continue
        output = words[words.index("-o") + 1].removeprefix("@BUILD@/")
        if SKIPPED_LINKS.search(output):
            continue
        args, skip = [], False
        for word in words:
            if skip or word == "-o":
                skip = not skip
            elif not word.startswith(("--no-default-config", "--config=", "-L", "-B", "-Wl,-rpath-link=", "-Wl,-Map,")):
                # The links to a library's versioned name are its file here.
                args.append(re.sub(r"^(@BUILD@/.*\.so)\.[\d.]+$", r"\1", word))
        result[output.removesuffix(".new")] = args
    return result


def generated_files(objects, build):
    """The files of the build directory that compiles read."""
    result = set()
    for name in objects:
        try:
            with open(os.path.join(build, name + ".d")) as f:
                text = f.read().replace("\\\n", " ")
        except FileNotFoundError:
            continue
        for path in re.findall(r"\$\(common-objpfx\)([^:\s]+)", text):
            if not re.search(r"\.(o|os|oS|d)$", path):
                result.add(os.path.normpath(path))
    return result


def constants(log):
    """The .sym file behind each header of assembly constants."""
    result = {}
    for directory, command in log:
        m = re.search(r"gen-as-const\.py --cc=.*\"\s+(\S+\.sym) > @BUILD@/(\S+)T$", command)
        if m:
            result[m.group(2)] = os.path.normpath(os.path.join(directory, m.group(1)))
    return result


def arguments(log, pattern):
    """The words a command matching pattern captures, which are paths."""
    for directory, command in log:
        m = re.search(pattern, command)
        if m:
            return [os.path.normpath(os.path.join(directory, w)) for w in m.group(1).split()]
    fail("no command matches", pattern)


def headers(log, install):
    """The source of each installed header."""
    result = {}
    for directory, command in log:
        m = re.search(r"/install -c -m 644 (\S+) \S*?/install/usr/include/(\S+)$", command)
        if m:
            source, name = m.groups()
            if not source.startswith("@BUILD@"):
                source = os.path.normpath(os.path.join(directory, source))
            result[os.path.normpath(name)] = source
    tree = os.path.join(install, "usr/include")
    for root, _, files in os.walk(tree):
        for file in files:
            result.setdefault(os.path.relpath(os.path.join(root, file), tree), None)
    return result


def archives(log_commands, build):
    """Members of each archive, in order."""
    result = {}
    for _, command in log_commands:
        m = re.match(r"(?:cd (\S+) && )?\S*/llvm-ar (?:cruv|crv|cqv) (\S+)(.*)", command)
        if not m or SKIPPED_ARCHIVES.search(m.group(2)):
            continue
        base = (m.group(1) or "").removeprefix("@BUILD@").strip("/")
        name = os.path.normpath(os.path.join(base, m.group(2).removeprefix("@BUILD@/")))
        members = []
        rest = m.group(3)
        stamps = re.search(r"`cat (.*?)`", rest)
        if stamps:
            for stamp in stamps.group(1).split():
                with open(os.path.join(build, stamp)) as f:
                    members += f.read().split()
        else:
            for word in rest.split():
                word = word.removeprefix("@BUILD@/") if word.startswith("@") else os.path.join(base, word)
                if OBJECT.search(word):
                    members.append(os.path.normpath(word))
        result[name.removesuffix("T")] = members
    return result


def starlark(value, indent=0):
    pad = "    " * indent
    if isinstance(value, dict):
        if not value:
            return "{}"
        return "{\n" + "".join(
            "{}    {}: {},\n".format(pad, starlark(k), starlark(v, indent + 1)) for k, v in sorted(value.items())
        ) + pad + "}"
    if isinstance(value, list):
        if not value:
            return "[]"
        return "[\n" + "".join("{}    {},\n".format(pad, starlark(v, indent + 1)) for v in value) + pad + "]"
    if isinstance(value, tuple):
        return "(" + ", ".join(starlark(v) for v in value) + ")"
    if isinstance(value, str):
        return '"' + value.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\t", "\\t") + '"'
    return repr(value)


HEADER = """\
# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# Generated by inventory.py from the record of a glibc build; do not edit.
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", action="store_true")
    parser.add_argument("reference")
    parser.add_argument("output")
    args = parser.parse_args()
    root = os.path.realpath(args.reference)
    build = os.path.join(root, "build")
    # Where the commands ran, which is elsewhere if that was in a sandbox.
    with open(os.path.join(root, "root")) as f:
        built = os.path.join(f.read().strip(), "build")
    with open(os.path.join(root, "make.log"), errors="replace") as f:
        log = list(commands(f.read(), built))

    members = archives(log, build)
    needed = INSTALLED_OBJECTS | {o for objects in members.values() for o in objects}
    linked = links(log)
    for args_ in linked.values():
        needed |= {w.removeprefix("@BUILD@/") for w in args_ if OBJECT.search(w)}
    # Only what is needed is parsed, and strictly: the test programs' commands
    # embed shell that this does not evaluate.
    compiled = {}
    for directory, command in log:
        output = re.search(r" -o @BUILD@/(\S+)", command)
        if output and output.group(1) in needed:
            compiled.update(filter(None, [parse_compile(directory, command)]))
    objects = dict(sorted(compiled.items()))
    includes = split_includes(objects)

    with open(os.path.join(root, "install.log"), errors="replace") as f:
        installed = headers(list(commands(f.read(), built)), os.path.join(root, "install"))
    syms = constants(log)
    generated = generated_files(objects, build)
    generated |= {e["src"].removeprefix("@BUILD@/") for e in objects.values() if e["src"].startswith("@BUILD@/")}
    files = {}
    for path in sorted(generated):
        if path not in syms and not SCRIPTED.search(path):
            with open(os.path.join(build, path)) as f:
                files[path] = f.read()
    for name, source in installed.items():
        if source is None:
            # Printed into the installation, such as gnu/stubs.h.
            installed[name] = "@BUILD@/include/" + name
            with open(os.path.join(root, "install/usr/include", name)) as f:
                files["include/" + name] = f.read()
        elif source.startswith("@BUILD@/") and not SCRIPTED.search(source):
            path = source.removeprefix("@BUILD@/")
            with open(os.path.join(build, path)) as f:
                files[path] = f.read()

    tables = {"head": [], "own": [], "tail": []}
    for entry in objects.values():
        for name, table in tables.items():
            if entry[name] not in table:
                table.append(entry[name])
    flags, listing = [], {}
    for name, e in objects.items():
        combination = tuple(tables[t].index(e[t]) for t in ("head", "own", "tail"))
        if combination not in flags:
            flags.append(combination)
        listing.setdefault(e["directory"], {})[name] = (e["src"], flags.index(combination))
    text = HEADER + "".join("\n{} = {}\n".format(name, starlark(value)) for name, value in [
        ("INCLUDES", includes),
        ("HEADS", tables["head"]),
        ("OWN_FLAGS", tables["own"]),
        ("TAILS", tables["tail"]),
        # Indices into the three tables above.
        ("FLAGS", flags),
        # By source directory, each object's source and index into FLAGS.
        ("OBJECTS", listing),
        ("SYSCALLS", {o: "\n".join(e["content"]) + "\n" for o, e in objects.items() if e["content"] is not None}),
        # Members in order, as runs of names in one directory.
        ("ARCHIVES", {
            name: [
                (directory, " ".join(o.rpartition("/")[2] for o in run))
                for directory, run in itertools.groupby(names, lambda o: o.rpartition("/")[0])
            ]
            for name, names in members.items()
        }),
        ("LINKS", linked),
        ("FILES", files),
        ("CONSTANTS", {k: v for k, v in syms.items() if k in generated}),
        ("HEADERS", installed),
        ("SHLIB_VERSIONS", arguments(log, r"^sed .*?'\s+((?:\S*shlib-versions\s+)+)\|")),
        ("VERSIONS", arguments(log, r"^sed .*?'\s+((?:\S*/Versions\s+)+)\|")),
        ("TUNABLES", arguments(log, r"gen-tunables\.awk ((?:\S+\.list ?)+)>")),
    ]) + "\nINVENTORY = struct(\n" + "".join("    {} = {},\n".format(n.lower(), n) for n in (
        "ARCHIVES", "CONSTANTS", "FILES", "FLAGS", "HEADERS", "HEADS", "INCLUDES", "LINKS", "OBJECTS", "OWN_FLAGS",
        "SHLIB_VERSIONS", "SYSCALLS", "TAILS", "TUNABLES", "VERSIONS")) + ")\n"
    if args.check:
        with open(args.output) as f:
            if f.read() != text:
                fail(args.output, "differs from the reference build; regenerate it")
        print("passed")
        return
    with open(args.output, "w") as f:
        f.write(text)
    print("{} objects, {} archives, {} heads, {} own flag lists, {} tails; not compiled: {}".format(
        len(objects), len(members), *(len(t) for t in tables.values()), " ".join(sorted(needed - set(compiled)))))


if __name__ == "__main__":
    main()
