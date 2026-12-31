# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", "shims")

# What shims.up_to_date_check runs.
shims.python_binary(
    name = "up-to-date",
    main = "up-to-date.py",
    visibility = ["PUBLIC"],
)

# Equal files pass. Different ones are reported as a failure, with the diff and
# the command that updates the file, by a tool that itself succeeds.
shims.command_test(
    name = "test-up-to-date",
    script = """
        dir=`mktemp -d`
        trap 'rm -rf "$dir"' EXIT
        printf 'a\\nb\\n' > "$dir/old"
        printf 'a\\nc\\n' > "$dir/new"

        $(exe :up-to-date) "$dir/same.json" "$dir/old" "$dir/old" //pkg:gen
        grep -q '"status": "success"' "$dir/same.json"

        $(exe :up-to-date) "$dir/diff.json" "$dir/old" "$dir/new" //pkg:gen
        grep -q '"status": "failure"' "$dir/diff.json"
        grep -qF -e "--show-simple-output '//pkg:gen'" "$dir/diff.json"
        grep -qF -e '-b\\n+c' "$dir/diff.json"
    """,
)

# The rule itself, on a file that matches.
shims.write_file(
    name = "generated",
    contents = ["generated"],
)

shims.up_to_date_check(
    name = "matches",
    checked_in = ":generated",
    expected = ":generated",
)
