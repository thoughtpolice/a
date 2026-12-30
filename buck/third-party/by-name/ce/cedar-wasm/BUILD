# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:package.bzl", "pkg")
load("@root//buck/shims:shims.bzl", depot = "shims")

VERSION = pkg.version()

depot.http_archive(
    name = "src",
    sha256 = "17ed4fea251eabbdbf6e4cccced9cb1bc9e0170c53a251b94d0a022db7541ec6",
    strip_prefix = "package",
    sub_targets = [
        "web/cedar_wasm.d.ts",
        "web/cedar_wasm_bg.wasm",
    ],
    type = "tar.gz",
    urls = ["https://registry.npmjs.org/@cedar-policy/cedar-wasm/-/cedar-wasm-{}.tgz".format(VERSION)],
)

depot.alias(
    name = "wasm",
    actual = ":src[web/cedar_wasm_bg.wasm]",
)

depot.alias(
    name = "types",
    actual = ":src[web/cedar_wasm.d.ts]",
)
