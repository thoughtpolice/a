# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load(":defs.bzl", "constraint", "execution_platforms", "never", "platform")

constraint(
    name = "cpu",
    values = [
        "amd64",
        "arm64",
    ],
)

constraint(
    name = "os",
    values = ["linux"],
)

never(name = "never")

[platform(
    name = cpu + "-linux",
    constraint_values = [
        ":cpu[{}]".format(cpu),
        ":os[linux]",
    ],
) for cpu in [
    "amd64",
    "arm64",
]]

execution_platforms(
    name = "execution",
    platforms = {
        "amd64": ":amd64-linux",
        "arm64": ":arm64-linux",
    },
)
