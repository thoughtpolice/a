# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

"""Write the source of a library to link against in place of an older glibc's.

    stub.py readelf library release.abilist version

glibc keeps every symbol version it ever had, so its current library has all
that the older one did. The older release's abilist says which those are and how
large its data was. This writes stub.s and stub.map, which link to a library
with the same symbols and versions and nothing behind them.
"""

import collections
import re
import subprocess
import sys

VERSION = re.compile(r"GLIBC_(\d+(?:\.\d+)+)$")

# Where a program's copy of a variable goes depends on the kind of section the
# library keeps it in.
SECTIONS = {
    ".bss": ".data",
    ".data": ".data",
    ".data.rel.ro": ".data.rel.ro",
    ".rodata": ".rodata",
}

# A copy is aligned as its section and address are in the library.
MAX_ALIGNMENT = 64

Symbol = collections.namedtuple("Symbol", "default section address variant_pcs")

# How readelf marks an AArch64 function that keeps other registers than usual,
# as vector functions do. The linker looks for the mark in the library.
VARIANT_PCS = " [VARIANT_PCS] "


def number(version):
    return tuple(int(part) for part in VERSION.match(version).group(1).split("."))


def read_library(readelf, library):
    """(name, version) of each symbol the library defines, as a Symbol."""
    text = subprocess.run(
        [readelf, "--sections", "--dyn-syms", "--wide", library], check=True, stdout=subprocess.PIPE, text=True
    ).stdout
    sections = dict(re.findall(r"^ *\[ *(\d+)\] (\S+)", text, re.MULTILINE))
    symbols = {}
    for line in text.splitlines():
        fields = line.replace(VARIANT_PCS, " ").split()
        if len(fields) < 8 or not re.fullmatch(r"\d+:", fields[0]) or fields[6] == "UND":
            continue
        name, at, version = fields[7].partition("@")
        default = version.startswith("@")
        version = version.lstrip("@")
        if VERSION.match(version):
            symbols[name, version] = Symbol(default, sections.get(fields[6]), int(fields[1], 16), VARIANT_PCS in line)
    return symbols


def main():
    readelf, library, abilist, baseline = sys.argv[1:]
    baseline = number("GLIBC_" + baseline)
    symbols = read_library(readelf, library)
    release = {}
    with open(abilist) as f:
        for line in f:
            version, name, kind = line.rstrip("\n").split(" ", 2)
            release[name, version] = kind
    missing = sorted(set(release) - set(symbols))
    if missing or not release:
        sys.exit("{} lacks {}".format(library, missing or "symbols"))

    versions = collections.defaultdict(list)
    for name, version in symbols:
        versions[name].append(number(version))

    def binding(name, version):
        """@@ for the version that linking against the release gives. It is the
        library's default, or was before a later release added another."""
        mine = number(version)
        newer = [v for v in versions[name] if v > mine]
        superseded = newer and min(newer) > baseline
        return "@@" if symbols[name, version].default or superseded else "@"

    lines = [".text"]
    data = collections.defaultdict(list)
    for i, ((name, version), kind) in enumerate(sorted(release.items())):
        label = "stub{}".format(i)
        lines.append(".symver {}, {}{}{}, remove".format(label, name, binding(name, version), version))
        if symbols[name, version].variant_pcs:
            lines.append(".variant_pcs " + label)
        if kind == "F":
            lines += [".globl " + label, ".type {}, @function".format(label), label + ":", ".byte 0"]
        elif kind.startswith("D "):
            symbol = symbols[name, version]
            data[SECTIONS[symbol.section], symbol.address].append((label, int(kind[2:], 16)))
        else:
            sys.exit("{}@{} is of an unknown kind, {}".format(name, version, kind))

    # Names of one variable share an address, so that a program's copy of it
    # under one name is found under the others.
    for (section, address), names in sorted(data.items()):
        lines.append('.section {}, "{}", @progbits'.format(section, "a" if section == ".rodata" else "aw"))
        lines.append(".balign {}".format(min(address & -address or MAX_ALIGNMENT, MAX_ALIGNMENT)))
        for label, size in names:
            lines += [".globl " + label, ".type {}, @object".format(label), label + ":"]
            lines.append(".size {}, {}".format(label, size))
        lines.append(".zero {}".format(max(size for _, size in names)))
    lines.append('.section .note.GNU-stack, "", @progbits')
    with open("stub.s", "w") as f:
        f.write("\n".join(lines) + "\n")

    with open("stub.map", "w") as f:
        previous = ""
        for version in sorted({version for _, version in release}, key=number):
            f.write("{} {{ }}{};\n".format(version, previous))
            previous = " " + version


if __name__ == "__main__":
    main()
