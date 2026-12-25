# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

"""Compare the installation Buck builds with upstream's own, byte for byte.

    compare.py installation reference/install
"""

import os
import sys

# What BUILD leaves out: the programs' data, and an auditing module.
SKIPPED = ("usr/lib64/gconv/", "usr/lib64/audit/")

ours, theirs = sys.argv[1:]


def files(root, *directories):
    for directory in directories:
        for parent, _, names in os.walk(os.path.join(root, directory)):
            for name in names:
                path = os.path.relpath(os.path.join(parent, name), root)
                if not path.startswith(SKIPPED):
                    yield path


def content(root, path):
    # Installed links are absolute, relative to the installation.
    path = os.path.join(root, path)
    if os.path.islink(path) and os.path.isabs(os.readlink(path)):
        path = root + os.readlink(path)
    with open(path, "rb") as f:
        return f.read()


directories = ("lib64", "usr/lib64", "usr/include")
mine, reference = set(files(ours, *directories)), set(files(theirs, *directories))
problems = ["only in ours: " + path for path in sorted(mine - reference)]
problems += ["missing: " + path for path in sorted(reference - mine)]
problems += ["differs: " + path for path in sorted(mine & reference) if content(ours, path) != content(theirs, path)]
if problems or not mine:
    sys.exit("\n".join(problems) or "nothing to compare")
print("passed")
