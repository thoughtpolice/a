# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# Installs an older glibc's headers as upstream does, with its configure script
# and Makefiles, which compile nothing for this. Those releases do not accept
# Clang, so GCC configures them. Only a test and release-headers.py use the
# result.
#
# usage: release-headers.sh source linux-headers cpu userland python gawk make
set -eu
root=$PWD
abs() { (cd "$1" && pwd -P); }
source=$(abs "$1") linux=$(abs "$2")
cpu=$3
userland=$(abs "$4") python=$(abs "$5") gawk=$(abs "$6")
make=$(abs "${7%/*}")/${7##*/}
SHELL=$(cd "${BASH%/*}" && pwd -P)/${BASH##*/}
export PATH=$gawk/bin:$userland/bin:$python/bin
mkdir -p tmp build install/usr/include
# The log's paths start with this. A sandbox moves the directory afterwards.
echo "$root" > root
export LC_ALL=C TZ=UTC0 SOURCE_DATE_EPOCH=0 PYTHONDONTWRITEBYTECODE=1
export CONFIG_SHELL=$SHELL SHELL BOOTSTRAP_SHELL=$SHELL TMPDIR=$root/tmp

# GCC compiles for x86_64 whatever the CPU, which the headers do not show. AArch64's
# configure asks it for the vector instructions that libmvec, which this does not
# build, is made of.
export libc_cv_aarch64_variant_pcs=yes libc_cv_aarch64_sve_asm=yes libc_cv_aarch64_sve_acle=yes

cd build
if ! "$SHELL" "$source/configure" \
    --prefix=/usr --build=$cpu-build-linux-gnu --host=$cpu-linux-gnu \
    --with-headers="$linux" --disable-nls --disable-werror --without-selinux --disable-crypt \
    CC=gcc CXX=/nonexistent/c++ BUILD_CC=gcc AWK="$gawk/bin/gawk" \
    > ../configure.log 2>&1; then
    tail -40 ../configure.log
    tail -60 config.log
    exit 1
fi
# make-target-directory is as in reference.sh. gnu/stubs.h lists what the finished library lacks, and
# this setting leaves it empty.
mkdirs='make-target-directory=$(if $(wildcard $(@D)/.),,mkdir -p $(@D))'
"$make" -w SHELL="$SHELL" "$mkdirs" install-headers install-bootstrap-headers=yes \
    install_root="$root/install" > ../install.log 2>&1 || {
    tail -40 ../install.log
    exit 1
}
