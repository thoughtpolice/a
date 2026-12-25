# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# Copy a source tree into the current directory with one file replaced.
#
# usage: patch-tree.sh cp tree path replacement
set -eu
"$1" -Rp "$2/." .
# The copy keeps the original's mode, which may forbid writing.
"$1" -f "$4" "$3"
