# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

# Chainguard glibc-dynamic base images for building application containers
# https://images.chainguard.dev/directory/image/glibc-dynamic

depot.oci.pull(
    name = "chainguard_glibc_dynamic_arm64",
    image = "cgr.dev/chainguard/glibc-dynamic@sha256:2f24fad7f0c4ebec78c018db762824c9ba744d6f60f64b52915d323ed66253df",
    platform = "linux/arm64",
    visibility = ["PUBLIC"],
)

depot.oci.pull(
    name = "chainguard_glibc_dynamic_amd64",
    image = "cgr.dev/chainguard/glibc-dynamic@sha256:2f24fad7f0c4ebec78c018db762824c9ba744d6f60f64b52915d323ed66253df",
    platform = "linux/amd64",
    visibility = ["PUBLIC"],
)
