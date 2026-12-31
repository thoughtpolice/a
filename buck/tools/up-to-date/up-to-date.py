# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

"""Compare a checked-in file with what it should be, for Buck's ValidationInfo.

    up-to-date.py REPORT CHECKED_IN EXPECTED LABEL

Writes REPORT, whose verdict Buck reads; see buck/shims/up_to_date.bzl. A
difference is a verdict, not an error, so it still exits 0. LABEL is the target
EXPECTED comes from, for the command the message gives to update the file.
"""

import difflib
import json
import sys

# Enough to recognize the change; a version bump can touch thousands of lines.
MAX_DIFF_LINES = 40


def read_lines(path):
    with open(path, encoding="utf-8") as f:
        return f.read().splitlines()


def main():
    report, checked_in, expected, label = sys.argv[1:]
    diff = list(
        difflib.unified_diff(
            read_lines(checked_in),
            read_lines(expected),
            checked_in,
            label,
            lineterm="",
        )
    )
    data = {"status": "success"}
    if diff:
        shown = diff[:MAX_DIFF_LINES]
        if len(diff) > len(shown):
            shown.append("... {} more lines".format(len(diff) - len(shown)))
        data = {
            "status": "failure",
            "message": "\n".join(
                [
                    "{} is out of date. To update it, run".format(checked_in),
                    "",
                    "  cp $(buck2 build --show-simple-output '{}') \\".format(label),
                    "      {}".format(checked_in),
                    "",
                ]
                + shown
            ),
        }
    with open(report, "w", encoding="utf-8") as f:
        json.dump({"version": 1, "data": data}, f)


if __name__ == "__main__":
    main()
