#!/bin/sh
# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0
#
#   t1k.sh T1KC KERNEL [--int-bits N] [--target T] [--heap N] [--no-heap]
#          [--check] [--analyze NAME]... [--compile NAME]... [--stats] [--progress]
#          [--analysis-limit N] [--dump tokens|code|analysis] FILE...
#
# t1kc with spec's command line, for the tests (README.md): a bundle of the
# kernel's sources, then the files, with the options, then what this
# script reads, the program's input. Without --dump, --check or --compile,
# t1kc runs the program.
set -eu

t1kc=$1
kernel=$2
shift 2
opts=--run
files=
while [ $# -gt 0 ]; do
    case $1 in
    --int-bits | --target | --heap | --analyze | --compile | --analysis-limit)
        opts="$opts $1 $2"; shift 2 ;;
    --no-heap | --check | --stats | --progress) opts="$opts $1"; shift ;;
    --dump) opts="--dump $2 ${opts#--run}"; shift 2 ;;
    -*) echo "t1kc: $1 is not supported yet" >&2; exit 2 ;;
    *)
        # No argument of a test holds a single quote or a space.
        files="$files $1"
        shift
        ;;
    esac
done
{
    echo "$opts --kernel $kernel"
    for f in "$kernel"/*.t1 $files; do
        echo "@ $(wc -c <"$f") $f"
        cat "$f"
    done
    echo "@@"
    case $opts in
    *--dump* | *--check* | *--compile*) ;;
    *) cat ;;
    esac
} | "$t1kc"
