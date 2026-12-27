#!/bin/sh
# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0
#
#   interp-exe.sh T1K ARG... -o OUT ARG...
#
# What %{exe} is for an implementation of T1K that only interprets
# (README.md, "Implementations"): writes OUT, an executable that interprets
# the program with T1K and the same arguments, less those only a compiler
# takes, on its standard input and output. A test that compiles a program
# and runs it then checks the interpreter a second time. What the test
# asks of the compiled program's collector (T1K_GC_STRESS, T1K_GC_MODE,
# docs/gc.md) is not asked of the interpreter's own.
set -eu

abs() {
    case $1 in
    /*) printf '%s' "$1" ;;
    *) printf '%s/%s' "$(pwd)" "$1" ;;
    esac
}

t1k=$(abs "$1")
shift
out=
args=
while [ $# -gt 0 ]; do
    case $1 in
    -o) out=$2; shift 2 ;;
    --compile | --cc | --prefix | --header) shift 2 ;;
    -c) shift ;;
    *)
        # The test's files, wherever the program runs from. No argument of
        # a test holds a single quote.
        if [ -e "$1" ]; then a=$(abs "$1"); else a=$1; fi
        args="$args '$a'"
        shift
        ;;
    esac
done
if [ -z "$out" ]; then
    echo "interp-exe.sh: no -o OUT" >&2
    exit 2
fi
printf "#!/bin/sh\nunset T1K_GC_STRESS T1K_GC_VERIFY T1K_GC_MODE\nexec '%s'%s\n" "$t1k" "$args" >"$out"
chmod +x "$out"
