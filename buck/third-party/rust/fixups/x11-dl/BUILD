# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", "shims")

# The build script's list of libraries. A crate version that adds one fails to
# compile until it is added here.
LIBRARIES = [
    "gl",
    "x11",
    "xcursor",
    "xext",
    "xft",
    "xi",
    "xinerama",
    "xlib_xcb",
    "xmu",
    "xpresent",
    "xrandr",
    "xrender",
    "xscrnsaver",
    "xt",
    "xtst",
    "xxf86vm",
]

# What the build script writes when pkg-config finds none of them.
shims.write_file(
    name = "config.rs",
    contents = [
        "pub mod config { pub mod libdir {",
    ] + [
        "pub const {}: Option<&'static str> = None;".format(lib)
        for lib in LIBRARIES
    ] + [
        "}}",
        "",
    ],
)

shims.filegroup(
    name = "out_dir",
    srcs = [":config.rs"],
    visibility = ["third-party//rust/..."],
)
