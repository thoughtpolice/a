# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# Builds glibc as upstream does, with its configure script and Makefiles, and
# records every command make runs. inventory.py turns that record into the
# actions BUILD declares. No other target uses the result.
#
# usage: reference.sh source clang-toolchain clang-resource-directory linux-headers cpu userland python gawk make
set -eu
root=$PWD
abs() { (cd "$1" && pwd -P); }
source=$(abs "$1") llvm=$(abs "$2") resource=$(abs "$3") linux=$(abs "$4")
cpu=$5
userland=$(abs "$6") python=$(abs "$7") gawk=$(abs "$8")
make=$(abs "${9%/*}")/${9##*/}
triple=$cpu-unknown-linux-gnu
export PATH=$userland/bin
# The log's paths start with this. A sandbox moves the directory afterwards.
echo "$root" > root
# This shell and not the userland's, whose launcher puts its own programs
# first in PATH.
SHELL=$(cd "${BASH%/*}" && pwd -P)/${BASH##*/}
mkdir -p tmp build install shims sysroot
# make-syscalls.sh finds unsigned long arguments with grep -ob, which grep 2.4
# lacks.
cat > shims/grep <<EOF
#!$SHELL
if [ "\$1" = -ob ]; then
    exec $python/bin/python3 -c 'import re, sys
for m in re.finditer(sys.argv[1], sys.stdin.read()): print("%d:%s" % (m.start(), m.group()))' "\$2"
fi
exec $userland/bin/grep "\$@"
EOF
chmod +x shims/grep
# Python's subprocess runs its shell commands with /bin/sh, which no action has.
cat > shims/sitecustomize.py <<EOF
import subprocess
class Popen(subprocess.Popen):
    def __init__(self, *args, shell=False, executable=None, **kwargs):
        super().__init__(*args, shell=shell, executable=executable or ("$SHELL" if shell else None), **kwargs)
subprocess.Popen = Popen
EOF
export PYTHONPATH=$root/shims PYTHONDONTWRITEBYTECODE=1
export PATH=$root/shims:$gawk/bin:$userland/bin:$python/bin LC_ALL=C TZ=UTC0 SOURCE_DATE_EPOCH=0
# gawk would otherwise run commands with the host's /bin/sh.
export CONFIG_SHELL=$SHELL SHELL BOOTSTRAP_SHELL=$SHELL TMPDIR=$root/tmp

cp -R "$resource" resource
chmod -R u+w resource
# glibc asks for GCC's names of compiler-rt's startup files.
for kind in "" S T; do
    cp "resource/lib/$triple/clang_rt.crtbegin.o" "resource/lib/$triple/crtbegin$kind.o"
done
for kind in "" S; do
    cp "resource/lib/$triple/clang_rt.crtend.o" "resource/lib/$triple/crtend$kind.o"
done
# No libunwind or libgcc_s: nothing glibc installs may need them.
# Clang reports no unused argument that comes from a configuration file. The
# empty sysroot keeps it from finding the host's GCC and libraries.
printf '%s\n' "--target=$triple" "--sysroot=$root/sysroot" "-resource-dir=$root/resource" -rtlib=compiler-rt \
    -unwindlib=none -fuse-ld=lld > $triple.cfg
driver="--no-default-config --config=$root/$triple.cfg"

cd build
if ! "$SHELL" "$source/configure" \
    --prefix=/usr --build=$cpu-build-linux-gnu --host=$cpu-linux-gnu \
    --with-headers="$linux" --enable-stack-protector=strong \
    --disable-nls --disable-werror --without-selinux --disable-build-nscd \
    CC="$llvm/bin/clang $driver" CXX=/nonexistent/c++ \
    CFLAGS="-O2 -g0" \
    BUILD_CC="$llvm/bin/clang" AWK="$gawk/bin/gawk" \
    AR="$llvm/bin/llvm-ar" AS="$llvm/bin/clang" LD="$llvm/bin/ld.lld" NM="$llvm/bin/llvm-nm" \
    OBJCOPY="$llvm/bin/llvm-objcopy" OBJDUMP="$llvm/bin/llvm-objdump" \
    RANLIB="$llvm/bin/llvm-ranlib" READELF="$llvm/bin/llvm-readelf" STRIP="$llvm/bin/llvm-strip" \
    > ../configure.log 2>&1; then
    tail -40 ../configure.log
    tail -60 config.log
    exit 1
fi
cat ../configure.log
# Make executes scripts/mkinstalldirs itself, whose #!/bin/sh no action has, for
# each directory that does not exist.
mkdir -p ../install/usr/libexec/getconf
mkdirs='make-target-directory=$(if $(wildcard $(@D)/.),,mkdir -p $(@D))'
status=0
"$make" -w -Otarget -j16 SHELL="$SHELL" "$mkdirs" > ../make.log 2>&1 || status=$?
if [ $status = 0 ]; then
    "$make" -w SHELL="$SHELL" "$mkdirs" install DESTDIR="$root/install" > ../install.log 2>&1 || status=$?
fi
if [ $status != 0 ]; then
    grep -n -E 'error:|Error [0-9]|undefined' ../make.log ../install.log | head -60
    exit $status
fi
