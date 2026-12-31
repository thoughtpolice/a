# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")
load("@root//src/images/minimos:defs.bzl", "minimos")
load("@third-party//by-name/wo/wolfi:devcontainer.bzl", "DEVCONTAINER_CLOSURE")

# The devcontainer: a Wolfi userland with the host tools this repository's
# build expects, so a clone builds in it with nothing else installed. See
# README.md.

_TOOLS = "//src/images/devcontainer/tools"

# Read by the resolver and people rather than by a build rule.
depot.lint_files(
    name = "files",
    srcs = [
        "README.md",
        "packages.txt",
    ],
)

_WOLFI = "third-party//by-name/wo/wolfi"

# Wolfi's openssf-compiler-options, which clang and gcc depend on, puts
# distro build flags in clang's default configuration files: -O2,
# -D_FORTIFY_SOURCE=3, -fno-strict-overflow (which hides UBSan's signed
# overflow checks), -march=x86-64-v2 and more. Builds here take their
# flags from buck/toolchains/cxx, so leave the files out, along with the
# per-version links to their directory.
_CLANG_CONFIG = ["etc/clang"] + ["etc/clang-{}".format(v) for v in range(14, 24)]

# clang-23 ships clang's and clang-tidy's libraries as static archives,
# almost 800MB that only a program linking clang into itself would use.
_CLANG_ARCHIVES = [
    "usr/lib/llvm-23/lib/*.a",
    "usr/lib/libclang.a",
]

# wolfi-baselayout 20230201-r30, which BUILD pins, ships /tmp and /var/tmp
# world-writable without the sticky bit.
_CHMOD = [
    "tmp:1777",
    "var/tmp:1777",
]

depot.genrule(
    name = "wolfi-layer",
    out = "wolfi-layer.tar.gz",
    cmd = " ".join(
        [
            "$(exe {}:apk_layer)".format(_TOOLS),
            "--out",
            "$OUT",
        ] + ["--exclude '{}'".format(path) for path in _CLANG_CONFIG + _CLANG_ARCHIVES] +
        ["--chmod " + spec for spec in _CHMOD] +
        ["$(location {}:{}.apk)".format(_WOLFI, package) for package in DEVCONTAINER_CLOSURE],
    ),
)

# Rust from upstream, because the toolchain needs nightly features
# (-Zthreads, -Zsanitizer) and Wolfi packages stable releases only. This
# is the nightly the Nix dev shell runs, with std for every target
# buck/toolchains/rust builds. The hashes come from that date's
# https://static.rust-lang.org/dist/<date>/channel-rust-nightly.toml.
_RUST_DATE = "2026-12-29"

_RUST_COMPONENTS = {
    "cargo-nightly-x86_64-unknown-linux-gnu": "68378c707ffed4bc7332c698a6c5ebf04caa3b9155536f4130d9db0689d4378f",
    "clippy-nightly-x86_64-unknown-linux-gnu": "1911c2bf572b077ee09c7e55c972e08fe69b239b7e1a2644f5da29b7950f97ae",
    "rust-analyzer-nightly-x86_64-unknown-linux-gnu": "d5ba6ecaa24a5a8daaa55417ed73f386da72bde6b580c091d6c93f6b57b92718",
    "rust-src-nightly": "b88ee144e8a8a85c2248c866067b52de7263a6561c0384db6955d1e2f4b68a1c",
    "rust-std-nightly-aarch64-unknown-linux-gnu": "a217500733dd25377d36cd4985eebfeed8856ecd78f517222910c65b092e40be",
    "rust-std-nightly-aarch64-unknown-uefi": "d349f0c25a7e27aaf9b95f97b35431a5f757cd13d1f7cf44c1cc7df10cf396ee",
    "rust-std-nightly-wasm32-unknown-unknown": "8873876f001f868ee6a179704de353721e88927afc117e2504604b37bb2d5a7f",
    "rust-std-nightly-x86_64-unknown-linux-gnu": "d8aced05ba401e10b415c77e73b0ec81fe63c45992ad9438866f8d5fb8622f0f",
    "rust-std-nightly-x86_64-unknown-uefi": "a95351951d6d709b00de9198841e01755503cd0bdd855708540c01fc2adb66be",
    "rustc-nightly-x86_64-unknown-linux-gnu": "c3b56739289a4cbc6852122d3f139916125662d87d9881fc421a52344d101783",
    "rustfmt-nightly-x86_64-unknown-linux-gnu": "7b0ec51d95d3cbd7c84b9b80409788fa63ca066e801a5906c6374489cde1e682",
}

[
    depot.http_file(
        name = component + ".tar.xz",
        sha256 = sha256,
        urls = ["https://static.rust-lang.org/dist/{}/{}.tar.xz".format(_RUST_DATE, component)],
    )
    for component, sha256 in _RUST_COMPONENTS.items()
]

depot.genrule(
    name = "rust-layer",
    out = "rust-layer.tar.gz",
    cmd = " ".join(
        [
            "$(exe {}:rust_layer)".format(_TOOLS),
            "--out",
            "$OUT",
            "--prefix",
            "usr/local",
        ] + ["$(location :{}.tar.xz)".format(component) for component in sorted(_RUST_COMPONENTS)],
    ),
)

# Lean's published build of the release or nightly buck/nix/lean4.nix
# pins, as CI's install-lean action installs it; buck/toolchains/lean
# checks the version. It goes in /opt/lean, less what _LEAN_EXCLUDES
# leaves out, and config/lean.sh puts its tools on PATH.
_LEAN_VERSION = "4.38.0-nightly-2026-12-05"

# The release unpacks to 3.6GB. Most of what goes:
_LEAN_EXCLUDES = [
    # The C toolchain leanc drives: clang, lld, llvm-ar, LLVM's and
    # clang's libraries, clang's headers and a glibc to link against.
    # buck/toolchains/lean asks leanc for its flags only, and compiles
    # and links with buck/toolchains/cxx. leanmake and lean.mk drive it.
    "bin/clang",
    "bin/ld.lld",
    "bin/llvm-ar",
    "bin/leanmake",
    "include/clang",
    "lib/*crt*.o",
    "lib/glibc",
    "lib/libLLVM*",
    "lib/libclang-cpp*",
    "share/lean",
    # Checkers, servers and tools that nothing here runs.
    "bin/beam-daemon",
    "bin/con-leche",
    "bin/con-ron",
    "bin/lean-beam*",
    "bin/leanchecker-paranoid",
    "bin/leantar",
    # The Lean and Lake libraries' .olean, .ir and .ilean files and
    # sources, 1.8GB, which only `import Lean` and `import Lake` read.
    # Nothing in the repository imports either, and the language server
    # gets its setup from buck/toolchains/lean/lsp/lake rather than Lake.
    # libLean.a, libLake.a and the shared libraries stay, since every
    # Lean program and Lean's own binaries link them.
    "lib/lean/Lake",
    "lib/lean/Lake.*",
    "lib/lean/LakeMain.*",
    "lib/lean/Lean",
    "lib/lean/Lean.*",
    "src/lean/Lean",
    "src/lean/Lean.lean",
    "src/lean/lake",
]

depot.http_file(
    name = "lean.tar.zst",
    sha256 = "e6388ba4e5e4f41a018ef0a543f182db11877affc72eabf5d3955c1754792edf",
    urls = ["https://github.com/leanprover/lean4-nightly/releases/download/nightly-{}/lean-{}-linux.tar.zst".format(
        _LEAN_VERSION.split("-nightly-")[1],
        _LEAN_VERSION,
    )],
)

depot.genrule(
    name = "lean-layer",
    out = "lean-layer.tar.gz",
    cmd = " ".join(
        [
            "$(exe {}:archive_layer)".format(_TOOLS),
            "--out",
            "$OUT",
            "--prefix",
            "opt/lean",
        ] + ["--exclude '{}'".format(path) for path in _LEAN_EXCLUDES] + [
            "$(location :lean.tar.zst)",
        ],
    ),
)

_LEAN_TOOLS = [
    "lake",
    "lean",
    "leanc",
    "leanchecker",
    "leanexport",
    "leanir",
]

# DotSlash runs every launcher in buck/bin, buck2 included. The musl
# build is static.
depot.http_archive(
    name = "dotslash",
    sha256 = "4c75c6eb7890ae35993b962073f6d9bbe78b42b81a5691303ad70f63bfbf7196",
    sub_targets = ["dotslash"],
    type = "tar.gz",
    urls = ["https://github.com/facebook/dotslash/releases/download/v0.5.9/dotslash-linux-musl.x86_64.v0.5.9.tar.gz"],
)

# /etc/depot/devcontainer marks the image, for tools such as doctor.py
# that check the host differently inside it.
minimos.overlay(
    name = "overlay-layer",
    dirs = [
        "etc/depot",
        "usr/local/bin",
    ],
    empty_files = ["etc/depot/devcontainer"],
    files = {
        "etc/buckconfig": "config/buckconfig",
        "usr/local/bin/buck2": "config/launcher.sh:755",
        "usr/local/bin/docker": "config/podman.sh:755",
        "usr/local/bin/dotslash": ":dotslash[dotslash]:755",
        "usr/local/bin/jj": "config/launcher.sh:755",
        "usr/local/bin/podman": "config/podman.sh:755",
    } | {
        "usr/local/bin/" + tool: "config/lean.sh:755"
        for tool in _LEAN_TOOLS
    },
    # UTC, as on Debian's and Ubuntu's images.
    symlinks = {"etc/localtime": "../usr/share/zoneinfo/UTC"},
)

_LAYERS = [
    ":wolfi-layer",
    ":rust-layer",
    ":lean-layer",
    ":overlay-layer",
]

_ENV = {
    "PATH": "/usr/local/bin:/usr/bin",
    "LANG": "C.UTF-8",
}

_LABELS = {
    "org.opencontainers.image.title": "devcontainer",
    "org.opencontainers.image.description": "Wolfi with the host tools the Buck2 build in thoughtpolice/a expects",
    "org.opencontainers.image.source": "https://github.com/thoughtpolice/a",
    "org.opencontainers.image.licenses": "Apache-2.0",
}

depot.genrule(
    name = "devcontainer",
    out = ".",
    cmd = " ".join(
        [
            "$(exe //src/images/minimos/tools:scratch_image)",
            "build",
            "--output",
            "$OUT",
            "--cmd",
            "/bin/bash",
            "--user",
            "root",
            "--arch",
            "amd64",
            "--os",
            "linux",
        ] + ["--layer $(location {})".format(layer) for layer in _LAYERS] +
        ["--env '{}={}'".format(key, value) for key, value in _ENV.items()] +
        ["--label '{}={}'".format(key, value) for key, value in _LABELS.items()],
    ),
    visibility = ["PUBLIC"],
)

depot.oci.archive(
    name = "devcontainer-docker",
    out = "devcontainer.tar",
    image = ":devcontainer",
    image_name = "devcontainer",
)

# CI publishes with `-- --tag <tag>`; a destination such as
# ttl.sh/$USER-devcontainer:1h pushes anywhere else.
depot.oci.push(
    name = "devcontainer-push",
    image = ":devcontainer",
    repository = "ghcr.io/thoughtpolice/a/devcontainer",
)

depot.command(
    name = "smoke-runner",
    cmd = [
        "bash",
        "$(location :smoke.sh)",
    ],
)

depot.export_file(
    name = "smoke.sh",
    src = "smoke.sh",
    mode = "reference",
)

# A dynamic test, so a host without docker reports SKIP rather than
# failing; `buck2 run` on it fails instead.
depot.dynamic_test(
    name = "smoke",
    args = [
        "$(exe root//buck/tools/oci:oci)",
        "$(location :devcontainer)",
        "$(location :smoke-inside.sh)",
    ],
    dep = ":smoke-runner",
)

depot.export_file(
    name = "smoke-inside.sh",
    src = "smoke-inside.sh",
    mode = "reference",
)
