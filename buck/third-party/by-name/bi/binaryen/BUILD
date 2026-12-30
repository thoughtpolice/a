# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

# 134 itself was never released: 134.a is its rebuild, and the release.
VERSION = "134.a"

# The macOS builds are published under the architecture's other name.
ARCH = "aarch64" if host_info().arch.is_aarch64 else ("x86_64" if host_info().arch.is_x86_64 else "unsupported")

OS = "macos" if host_info().os.is_macos else ("linux" if host_info().os.is_linux else "unsupported")

PLATFORM = ("arm64-macos" if ARCH == "aarch64" else "x86_64-macos") if OS == "macos" else "{}-linux".format(ARCH)

CHECKSUMS = {
    "aarch64-linux": "9dee1c7735f4aaff2a18bd62b6087147f49dff66e709de436ffa7560a208c4df",
    "arm64-macos": "59b85a599916ea2956cf2cd83d7daf26911b3aa695c2102bb1daf39b818d732c",
    "x86_64-linux": "1d36402f83ccef82f7d53ed5cc4a1f55b73b4e9e141e469397cdcdc33d46f6dd",
    "x86_64-macos": "d79456af91d338282f04bce729445c84da569442b91fb1f0eab2c94175ed99ac",
}

depot.http_archive(
    name = "release",
    sha256 = CHECKSUMS[PLATFORM],
    strip_prefix = "binaryen-version_{}".format(VERSION),
    sub_targets = ["bin/wasm-opt"],
    type = "tar.gz",
    urls = ["https://github.com/WebAssembly/binaryen/releases/download/version_{0}/binaryen-version_{0}-{1}.tar.gz".format(VERSION, PLATFORM)],
)

depot.command(
    name = "wasm-opt",
    cmd = ["$(location :release[bin/wasm-opt])"],
    visibility = ["PUBLIC"],
)
