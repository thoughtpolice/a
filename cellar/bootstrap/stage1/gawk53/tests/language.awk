# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

BEGIN {
    words["pear"]; words["apple"]; words["fig"]
    count = asorti(words, order)
    for (i = 1; i <= count; i++) printf "%s ", order[i]
    print count
    print strtonum("0x1f"), gensub(/a(.)/, "<\\1>", "g", "banana")
    switch ("abc") { case /^a/: print "matched"; break; default: print "missed" }
    grid[1][2] = 3; print length(grid[1]), isarray(grid[1])
    "echo shell; echo again" | getline line; print line
    print "to the shell" | "while read -r x; do echo \"$x\"; done"
    close("while read -r x; do echo \"$x\"; done")
    print system("exit 3")
    print PROCINFO["version"], toupper("fig")
}
