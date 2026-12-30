# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", "shims")
load(
    ":defs.bzl",
    "csharp_toolchain",
    "dotnet_host",
    "download_dotnet_sdk",
    "download_runtime_packages",
    "roslyn_library",
    "target_rid_select",
)

# The SDK pin, matched by tilde//aseipp/cs2wasm's global.json. The runtime
# version is the one bundled with that SDK (BundledNETCoreAppPackageVersion);
# every NuGet package below ships at the runtime's version.
DOTNET_SDK_VERSION = "11.0.101"

DOTNET_RUNTIME_VERSION = "11.0.1"

TARGET_FRAMEWORK = "net11.0"

# Official SDK archives, keyed by the runtime identifier they run on.
DOTNET_SDK_ARCHIVES = {
    "linux-arm64": "494a1a10199b0830bdad25655e14cffcb173b324571e3651498a50a2d91eb690",
    "linux-x64": "1cd08a89c9ec94222d3f2fdcc20afa744e1350c3d1f05f491eb294b3a6ccaef4",
    "osx-arm64": "16e112174b7fb592eee2d0acd1c1cc9191ff4f365fc1b16fb6c2f55ea82de041",
    "win-x64": "de706aea182b1552e652f6e8827ccf0b8d6ee3e6ab52f924df6b2aebc34286e2",
}

# runtime.<rid>.Microsoft.DotNet.ILCompiler: the ilc executable and its JITs,
# for the machine running the build.
ILCOMPILER_PACKAGES = {
    "linux-arm64": "c5a67cb9cb74af229415b4b489b356f3cb66ccdc72d9c34124f6fae885929cda",
    "linux-x64": "1e3025db1bc053ebd0c2ed81bdc7cc81beb879a4f25c84d4571c93e509d05f57",
    "osx-arm64": "b4d91f7774d2b32a15496ddda702a6cbe256337eb2bc5018e963d990d9089e35",
}

# Microsoft.NETCore.App.Runtime.NativeAOT.<rid>: the framework assemblies and
# static runtime libraries an AOT executable is compiled and linked against,
# for the platform the executable runs on.
NATIVEAOT_RUNTIME_PACKS = {
    "linux-arm64": "2bb052f4a2c2c27298dae68646edf9346d4b254b059846d0be4ee65a8bc435ae",
    "linux-x64": "4cc85a7bfe6348717cba9aeedf640ff492a044a896f17b819308e74d7d321d54",
    "osx-arm64": "c4edd80f93a29a981ea81a7ca1439ffb36fc5f4b35db347d950337d4e11631ee",
}

# Microsoft.NETCore.App.Crossgen2.<rid>: the ReadyToRun compiler, for the
# machine running the build.
CROSSGEN2_PACKAGES = {
    "linux-arm64": "dcd628543d9556636f46513a1323936db2784b50407c3b057fd11fd868c203ec",
    "linux-x64": "8f5ba7647995328d26ba985d03941b9315bd32c6a3941a83ed52bd75e3f236ee",
    "osx-arm64": "6d32fc8f1e51d46b60f16b535b5fbe3492c6c79d904ef89bd1475def930e1167",
}

download_dotnet_sdk(
    hashes = DOTNET_SDK_ARCHIVES,
    version = DOTNET_SDK_VERSION,
)

# What an exec-platform package select falls back to on a machine without
# one: the profiles that need the package fail with a message, the others
# keep working.
shims.filegroup(
    name = "unavailable",
    srcs = [],
)

ilc = download_runtime_packages(
    executables = ["tools/ilc"],
    hashes = ILCOMPILER_PACKAGES,
    kind = "ilcompiler",
    package = "runtime.{rid}.Microsoft.DotNet.ILCompiler",
    target = False,
    version = DOTNET_RUNTIME_VERSION,
)

crossgen2 = download_runtime_packages(
    executables = ["tools/crossgen2"],
    hashes = CROSSGEN2_PACKAGES,
    kind = "crossgen2",
    package = "Microsoft.NETCore.App.Crossgen2.{rid}",
    target = False,
    version = DOTNET_RUNTIME_VERSION,
)

nativeaot_pack = download_runtime_packages(
    hashes = NATIVEAOT_RUNTIME_PACKS,
    kind = "nativeaot",
    package = "Microsoft.NETCore.App.Runtime.NativeAOT.{rid}",
    target = True,
    version = DOTNET_RUNTIME_VERSION,
)

# Composes every compiler and linker invocation; see tool.py.
shims.python_binary(
    name = "tool",
    main = "tool.py",
    visibility = ["PUBLIC"],
)

csharp_toolchain(
    name = "csharp-{}".format(DOTNET_SDK_VERSION),
    # NativeAOT's Linux link line is written for bfd or lld; lld is the one
    # the C++ toolchain already requires, and it needs the linker script the
    # helper writes for it.
    aot_linker_flavor = shims.select({
        "config//os:linux": "lld",
        "DEFAULT": None,
    }),
    build_mode = shims.select({
        "mode//:build-mode[debug]": "debug",
        "mode//:build-mode[release]": "release",
    }),
    crossgen2 = crossgen2,
    ilc = ilc,
    lang_version = "14.0",
    nativeaot_pack = nativeaot_pack,
    profile = shims.select({
        "toolchains//cfg/csharp:profile[aot]": "aot",
        "toolchains//cfg/csharp:profile[jit]": "jit",
        "toolchains//cfg/csharp:profile[pgojit]": "pgojit",
        "toolchains//cfg/csharp:profile[r2r]": "r2r",
    }),
    rid = target_rid_select(),
    runtime_version = DOTNET_RUNTIME_VERSION,
    sdk = ":sdk-{}".format(DOTNET_SDK_VERSION),
    sdk_version = DOTNET_SDK_VERSION,
    tfm = TARGET_FRAMEWORK,
)

shims.toolchain_alias(
    name = "csharp",
    actual = ":csharp-{}".format(DOTNET_SDK_VERSION),
)

# `buck2 run toolchains//csharp:dotnet -- --info`
dotnet_host(
    name = "dotnet",
    muxer = shims.select({
        "config//os:windows": "dotnet.exe",
        "DEFAULT": "dotnet",
    }),
    sdk = ":sdk-{}".format(DOTNET_SDK_VERSION),
    visibility = ["PUBLIC"],
)

# What analyzers and source generators are compiled against.
roslyn_library(
    name = "roslyn",
    visibility = ["PUBLIC"],
)
