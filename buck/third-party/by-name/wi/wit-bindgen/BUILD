# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

VERSION = "0.64.1"

ARCH = "aarch64" if host_info().arch.is_aarch64 else ("x86_64" if host_info().arch.is_x86_64 else "unsupported")

OS = "macos" if host_info().os.is_macos else ("linux" if host_info().os.is_linux else "unsupported")

PLATFORM = "{}-{}".format(ARCH, OS)

CHECKSUMS = {
    "aarch64-linux": "dd4c6cf02a35036fc6b84a719b8cc9b0e3df5ea0b3db929f6c749ff7fc944fe8",
    "aarch64-macos": "ff775e30c86082a50060601d8944b4c84e6fa697cc468010d24acf353ea202c0",
    "x86_64-linux": "89a947e25c2d5916e58c5d26a9e5c1e075844c5002644b1c37cf81be62a2558f",
    "x86_64-macos": "4c6aa31d61323a79fd9af7465b90ecf17514c6b6bc3d52079adc88c56a421604",
}

depot.http_archive(
    name = "release",
    sha256 = CHECKSUMS[PLATFORM],
    strip_prefix = "wit-bindgen-{}-{}".format(VERSION, PLATFORM),
    sub_targets = [
        "wit-bindgen",
        "LICENSE-APACHE",
        "LICENSE-Apache-2.0_WITH_LLVM-exception",
        "LICENSE-MIT",
    ],
    type = "tar.gz",
    urls = ["https://github.com/bytecodealliance/wit-bindgen/releases/download/v{0}/wit-bindgen-{0}-{1}.tar.gz".format(VERSION, PLATFORM)],
)

depot.command(
    name = "wit-bindgen",
    cmd = ["$(location :release[wit-bindgen])"],
    visibility = ["PUBLIC"],
)
