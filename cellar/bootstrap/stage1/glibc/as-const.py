# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

"""Run glibc's gen-as-const.py without a shell or a temporary directory.

    as-const.py scripts-directory file.sym compiler [argument...]
"""

import re
import runpy
import subprocess
import sys

scripts, sym, *compiler = sys.argv[1:]
sys.path.insert(0, scripts)

import glibcextract


def compute_c_consts(sym_data, cc):
    """glibcextract's function of this name, which passes the compiler its
    input and output through files and /bin/sh, with pipes instead."""
    lines = []
    for arg in sym_data:
        if arg == "START":
            lines.append("void\ndummy (void)\n{")
        elif isinstance(arg, str):
            lines.append(arg)
        else:
            lines.append('asm ("/* @@@name@@@%s@@@value@@@%%0@@@end@@@ */" : : "i" ((long int) (%s)));' % arg)
    lines.append("}\n")
    assembly = subprocess.run(
        compiler + ["-S", "-o", "-", "-x", "c", "-"],
        input="\n".join(lines), stdout=subprocess.PIPE, text=True, check=True,
    ).stdout
    consts = {}
    for name, value in re.findall(
        r"@@@name@@@([^@]*)@@@value@@@[^0-9Xxa-fA-F-]*([0-9Xxa-fA-F-]+).*@@@end@@@", assembly
    ):
        if consts.setdefault(name, value) != value:
            raise ValueError("two values of " + name)
    return consts


glibcextract.compute_c_consts = compute_c_consts
sys.argv = ["gen-as-const.py", "--cc=unused", sym]
runpy.run_path(scripts + "/gen-as-const.py", run_name="__main__")
