# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail
trap 'echo "toolchain test failed at line $LINENO" >&2' ERR
# Builds the test programs and checks the toolchain and what it made, all without
# running them: they may be for another CPU, and actions of their own run them.
#
# usage: gnu.sh toolchain cpu release acceptance-source runtimes.cc gnu.c throw.cc plugin.cc grep loader
tree=$(cd "$1" && pwd -P)
cpu=$2 release=$3
tests=$4 runtimes=$5 gnu=$6 throw=$7 plugin=$8 grep=$9 loader=${10}
clang=$tree/bin/clang
cxx=$tree/bin/clang++
readelf=$tree/bin/llvm-readelf
sysroot=$tree/sysroot
triple=$cpu-unknown-linux-gnu
case $cpu in
aarch64) oldest=2.17 copy=R_AARCH64_COPY ;;
x86_64) oldest=2.2.5 copy=R_X86_64_COPY ;;
esac

# glibc is the target with and without --target.
[[ $("$clang" --version) == *"Target: $triple"* ]]
[[ $("$clang" --target=$triple --version) == *"Target: $triple"* ]]

"$clang" -O2 -c "$tests/helper.c" -o helper.o
# glibc converts UTF-16 with a module, which the sysroot leaves out and the host
# may have. UCS-2 is inside libc.so.6, and the same for these characters.
source=$(<"$tests/native.c")
[[ $source == *UTF-16LE* ]]
printf '%s\n' "${source/UTF-16LE/UCS-2LE}" > native.c
"$clang" -O2 -pthread native.c helper.o -o native-c
"$cxx" -O2 -pthread "$tests/native.cc" helper.o -o native-cxx
"$cxx" -std=c++23 -O2 "$runtimes" -o runtimes
"$clang" -O2 "$gnu" -lm -o gnu

# A position-independent executable that names the standard loader and needs
# nothing but glibc: libc++ and libunwind are inside it.
[[ $("$readelf" -hW runtimes) == *'DYN ('* ]]
[[ $("$readelf" -lW runtimes) == *"interpreter: $loader]"* ]]
dynamic=$("$readelf" -dW runtimes)
[[ $dynamic == *'[libc.so.6]'* ]]
while read -r _ kind _ _ name; do
    [[ $kind != '(NEEDED)' ]] && continue
    case $name in
    '[libc.so.6]' | '[libm.so.6]' | "[${loader##*/}]") ;;
    *) echo "runtimes needs $name" >&2 && exit 1 ;;
    esac
done <<< "$dynamic"

# No program or library asks for a symbol version newer than the release, and
# the headers are the release's.
for file in native-c native-cxx runtimes gnu "$sysroot/lib64/libgcc_s.so.1"; do
    needed=
    while read -r line; do
        [[ $line =~ Name:\ GLIBC_2\.([0-9]+) ]] || continue
        needed=${BASH_REMATCH[1]}
        if ((needed > ${release#2.})); then
            echo "$file needs glibc 2.$needed" >&2
            exit 1
        fi
    done < <("$readelf" -VW "$file")
    [[ -n $needed ]]
done
printf '%s\n' '#include <features.h>' "#if __GLIBC__ != 2 || __GLIBC_MINOR__ != ${release#2.}" '#error' '#endif' > version.c
"$clang" -fsyntax-only version.c
# Since 2.38 the headers can turn strtol into a newer function.
printf '%s\n' '#define _GNU_SOURCE' '#include <stdlib.h>' 'int main(int n, char **v) { return strtol(v[0], 0, 10); }' > strtol.c
"$clang" strtol.c -o strtol
symbols=$("$readelf" --dyn-syms -W strtol)
if ((${release#2.} < 38)); then
    [[ $symbols == *" strtol@GLIBC_$oldest"* ]]
else
    [[ $symbols == *' __isoc23_strtol@GLIBC_2.38'* ]]
fi
# A function that came with 2.43 is missing from an older release.
printf '%s\n' 'int openat2(void);' 'int main(void) { return openat2(); }' > newer.c
if errors=$("$clang" newer.c -o newer 2>&1); then
    ((${release#2.} >= 43))
else
    ((${release#2.} < 43))
    [[ $errors == *'undefined symbol: openat2'* ]]
fi
# A program's copy of a variable has all of its names.
printf '%s\n' '#define _GNU_SOURCE' '#include <stdio.h>' '#include <unistd.h>' 'extern char **__environ;' \
    'int main(void) {' \
    '    char ***volatile one = &environ, ***volatile other = &__environ;' \
    '    return one == other && *one != NULL && fputs("copied\n", stdout) >= 0 ? 0 : 1;' '}' > copy.c
"$clang" -fno-pie -no-pie copy.c -o copy
[[ $("$readelf" -rW copy) == *$copy* ]]

# AArch64's vector functions keep registers that others do not. A program that
# binds one lazily must say so, which the linker learns from the library.
if [[ $cpu == aarch64 ]] && ((${release#2.} >= 38)); then
    printf '%s\n' '#include <arm_neon.h>' '__attribute__((aarch64_vector_pcs)) float32x4_t _ZGVnN4v_sinf(float32x4_t);' \
        'int main(void) { return (int)_ZGVnN4v_sinf(vdupq_n_f32(0))[0]; }' > vector.c
    "$clang" -O2 -Wl,-z,lazy vector.c -lm -o vector
    [[ $("$readelf" -dW vector) == *'[libmvec.so.1]'* && $("$readelf" -dW vector) == *AARCH64_VARIANT_PCS* ]]
fi

# Static programs, at a fixed address and position-independent.
for mode in static static-pie; do
    "$cxx" -std=c++23 -O2 -$mode "$runtimes" -o $mode
    segments=$("$readelf" -lW $mode)
    [[ $segments == *LOAD* && $segments != *INTERP* ]]
done

# A plugin that links the static C++ runtimes itself exchanges exceptions with
# the program that loads it.
"$cxx" -O2 -fPIC -shared "$plugin" -o plugin.so
"$cxx" -O2 -rdynamic "$throw" -o throw
# libgcc_s links under its usual name.
"$clang" -O2 -shared -fPIC "$tests/helper.c" -unwindlib=libgcc -Wl,--no-as-needed -lgcc_s -o shared.so
[[ $("$readelf" -dW shared.so) == *'[libgcc_s.so.1]'* ]]

# Every absolute path the driver uses lies in the installation, but for the
# loader's.
commands=$("$cxx" -### -O2 -pthread "$tests/native.cc" -o native-cxx 2>&1)
[[ $commands == *ld.lld* ]]
while read -r -a words; do
    for word in "${words[@]}"; do
        word=${word#\"}
        word=${word%\"}
        case $word in
        -fdebug-compilation-dir=* | -fcoverage-compilation-dir=*) continue ;;
        -*=*) word=${word#*=} ;;
        -?/*) word=${word#-?} ;;
        esac
        case $word in
        "$loader") ;;
        /*) [[ $word == "$tree"/* ]] ;;
        esac
    done
done <<< "$commands"

# Nothing GCC compiled reaches the libraries or the programs. grep finds nothing
# with status 1, and fails with any other.
for file in "$sysroot"/lib*/*.so* "$sysroot"/usr/lib64/*.[ao] "$tree"/lib/$triple/*.a \
    "$tree"/lib/clang/*/lib/$triple/* native-cxx static; do
    status=0
    "$grep" -a -q 'GCC: (GNU)' "$file" || status=$?
    if ((status != 1)); then
        echo "$file holds GCC-compiled code, or grep failed: $status" >&2
        exit 1
    fi
done
printf 'passed\n' > passed
