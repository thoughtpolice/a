#!/bin/sh
# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0
#
#   compare-c.sh SPEC T1KC DIR RT OPTION...
#
# t1kc's code generator against spec's, on every test under DIR, given the
# same options: where spec compiles a test, t1kc must write the same C,
# byte for byte, after the same output; where spec does not, t1kc must
# stop with the same errors. Each test goes to t1kc in a bundle of its own:
# the kernel's sources, the test, then the runtime's sources from RT, which
# t1kc copies into the C as spec does.
set -u

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
spec=$1
t1kc=$2
rt=$(cd "$4" && pwd)
cd "$3"
shift 4
opts="$*"
n=0
compiled=0
bad=0
for f in $(find tests -name '*.t1' | sort); do
    n=$((n + 1))
    name=$(basename "$f" .t1)
    rm -f "$tmp/$name.c"
    "$spec" $opts -o "$tmp/$name.c" "$f" >"$tmp/want" 2>"$tmp/want-err" </dev/null
    # What t1kc writes is the program's output while it is interpreted,
    # then the C.
    if [ -f "$tmp/$name.c" ]; then
        compiled=$((compiled + 1))
        cat "$tmp/$name.c" >>"$tmp/want"
    fi
    { echo "$opts -o $name.c"
      for s in kernel/*.t1 "$f" "$rt"/t1k.h "$rt"/gc_portable.c "$rt"/gc_c4.c "$rt"/vm.c; do
          echo "@ $(wc -c <"$s") $s"; cat "$s"
      done
      echo "@@"; } | "$t1kc" >"$tmp/got" 2>"$tmp/got-err"
    if ! cmp -s "$tmp/want" "$tmp/got" || ! cmp -s "$tmp/want-err" "$tmp/got-err"; then
        bad=$((bad + 1))
        echo "differs: $f"
        diff "$tmp/want" "$tmp/got" | head -6
        diff "$tmp/want-err" "$tmp/got-err" | head -6
    fi
done
echo "$n tests, $compiled compiled, $bad differing"
[ "$bad" -eq 0 ]
