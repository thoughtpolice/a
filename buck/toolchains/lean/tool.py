#!/usr/bin/env python3
# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

"""Action helper for the Lean toolchain.

Every Lean action runs through here, so that the `lean`, `leanir`, `leanc`
and `leanchecker` invocations live in one place and the setup files they
read are written at execution time, from the artifacts Buck hands over.

Subcommands:
  toolchain  check the Lean on PATH against the pinned version, and write
             the C include and link flags of its runtime
  deps       parse the import headers of a library's sources
  elab       elaborate one module into .olean/.ilean (and C, when the
             module is compiled in one step)
  ir         generate IR and C for a module elaborated with
             compiler.postponeCompile
  check      replay modules through the kernel with leanchecker

Imports are passed as NAME=DIR[,DIR...]. Each directory belongs to one
module and holds some of NAME.olean, NAME.olean.server, NAME.olean.private,
NAME.ir.sig and NAME.ir; whichever of those exist go into the setup file's
importArts, in the positions Lean expects. A module compiled from a
non-module file only has NAME.olean, and an importer that does not need IR
is never handed the directory holding it.
"""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

OLEAN_LEVELS = [".olean", ".olean.server", ".olean.private"]
IR_LEVELS = [".ir.sig", ".ir"]


def fail(msg: str):
    print("lean toolchain: " + msg, file=sys.stderr)
    sys.exit(1)


def run(cmd: list[str], **kwargs) -> subprocess.CompletedProcess:
    try:
        return subprocess.run(cmd, **kwargs)
    except FileNotFoundError:
        fail("'{}' is not on PATH; enter the Nix shell (buck/nix)".format(cmd[0]))


def lean_version() -> str:
    out = run(["lean", "--version"], capture_output=True, text=True, check=True).stdout
    m = re.match(r"Lean \(version ([^,]+),", out)
    if not m:
        fail("cannot parse 'lean --version' output: {!r}".format(out))
    return m.group(1)


def import_arts(imports: list[str]) -> dict:
    """Build importArts from NAME=DIR[,DIR...] arguments."""
    arts = {}
    for spec in imports:
        name, _, dirs = spec.partition("=")
        found = {}
        for d in dirs.split(","):
            for suffix in OLEAN_LEVELS + IR_LEVELS:
                path = os.path.join(d, name + suffix)
                if os.path.exists(path):
                    found[suffix] = os.path.abspath(path)
        if ".olean" not in found:
            fail("no {}.olean in {}".format(name, dirs))

        # Positional: [olean, server?, private?] then [ir.sig, ir?]. Lean reads
        # a missing tail as "this level does not exist".
        oleans = []
        for suffix in OLEAN_LEVELS:
            if suffix not in found:
                break
            oleans.append(found[suffix])
        entry = [oleans]
        irs = []
        for suffix in IR_LEVELS:
            if suffix not in found:
                break
            irs.append(found[suffix])
        if irs:
            entry.append(irs)
        arts[name] = entry
    return arts


def native_libs(dynlibs: list[str]) -> tuple[list[str], list[str]]:
    """The setup's dynlibs and plugins for loading precompiled libraries.

    Lean runs the initializers of every imported module it finds native code
    for, so the libraries load as plain dynlibs. Like Lake, this also loads
    the toolchain's libLake_shared.so as a plugin first: the dynamic loader
    does not find it for a library that needs it, because lean's runpath does
    not apply to the libraries it loads.
    """
    if not dynlibs:
        return [], []
    libdir = run(["lean", "--print-libdir"], capture_output=True, text=True, check=True).stdout.strip()
    lake = "libLake_shared.dylib" if sys.platform == "darwin" else "libLake_shared.so"
    return [os.path.abspath(d) for d in dynlibs], [os.path.join(libdir, lake)]


def scratch_dir() -> str | None:
    """Buck's scratch directory for the action, if any: it is on buck-out's
    filesystem, so link_tree's hard links into it work where ones into /tmp
    would fall back to copying every file."""
    path = os.environ.get("BUCK_SCRATCH_PATH")
    if path:
        os.makedirs(path, exist_ok=True)
    return path or None


def link_tree(imports: list[str], root: str, symlink: bool = False) -> dict:
    """Lay the modules of NAME=DIR[,DIR...] arguments out under root as a
    search path, root/A/B/C.olean for module A.B.C, by hard links (or copies
    across filesystems), or by symbolic links with `symlink`. Returns the
    .ilean of each module that has one.
    """
    ileans = {}
    for spec in imports:
        name, _, dirs = spec.partition("=")
        dest_dir = os.path.join(root, *name.split(".")[:-1])
        os.makedirs(dest_dir, exist_ok=True)
        leaf = name.split(".")[-1]
        for d in dirs.split(","):
            if os.path.exists(os.path.join(d, name + ".ilean")):
                ileans[name] = os.path.join(d, name + ".ilean")
            for suffix in OLEAN_LEVELS + IR_LEVELS:
                src = os.path.join(d, name + suffix)
                if not os.path.exists(src):
                    continue
                dest = os.path.join(dest_dir, leaf + suffix)
                if symlink:
                    os.symlink(os.path.abspath(src), dest)
                    continue
                try:
                    os.link(src, dest)
                except OSError:
                    shutil.copyfile(src, dest)
    return ileans


def write_setup(tmp: str, args, arts: dict, options: dict) -> str:
    dynlibs, plugins = native_libs(getattr(args, "dynlibs", []))
    setup = {
        "name": args.module,
        "package": args.package,
        "isModule": False,
        "importArts": arts,
        "dynlibs": dynlibs,
        "plugins": plugins,
        "options": options,
    }
    path = os.path.join(tmp, "setup.json")
    with open(path, "w") as f:
        json.dump(setup, f)
    return path


def report(proc: subprocess.CompletedProcess, what: str):
    """Pass Lean's messages through and fail the action if Lean failed.

    Lean prints its diagnostics on stdout; Buck shows an action's stderr on
    failure, so they move there.
    """
    if proc.stdout:
        sys.stderr.write(proc.stdout)
    if proc.stderr:
        sys.stderr.write(proc.stderr)
    if proc.returncode != 0:
        fail("{} failed with exit code {}".format(what, proc.returncode))


# MARK: toolchain


def defines_main(libdir: str, flag: str) -> bool:
    """Whether -l<name> names one of Lean's programs rather than a library.

    leanc links every archive of the toolchain, and since 4.35 that includes
    LeanExport, the archive of a command-line tool with its own main. A
    program defining main itself never pulls that member in, but a fuzz
    harness only has the weak main of its runtime, and the linker then takes
    the strong one from the archive.
    """
    if not flag.startswith("-l"):
        return False
    archive = os.path.join(libdir, "lib{}.a".format(flag[2:]))
    if not os.path.exists(archive):
        return False
    out = run(["nm", "--defined-only", "--extern-only", archive], capture_output=True, text=True, check=True).stdout
    # Mach-O symbol names carry a leading underscore.
    main = "_main" if sys.platform == "darwin" else "main"
    return any(line.split()[-2:] == ["T", main] for line in out.splitlines() if line.strip())


def libstdcxx_dirs(cxx: list[str]) -> list[str]:
    """Where the C++ toolchain's link finds libstdc++.so.

    The Nix compiler wrapper adds the -L that picks it, so the driver's own
    -print-file-name does not know; a traced link of an empty program does.

    macOS has no libstdc++ to find: C++ programs there use the system's
    libc++, and Apple's ld has no --trace.
    """
    if sys.platform == "darwin":
        return []
    with tempfile.TemporaryDirectory() as tmp:
        src = os.path.join(tmp, "main.cpp")
        with open(src, "w") as f:
            f.write("int main() { return 0; }\n")
        proc = run(
            cxx + [src, "-o", os.path.join(tmp, "main"), "-lstdc++", "-Wl,--trace"],
            capture_output=True,
            text=True,
        )
    if proc.returncode != 0:
        fail("cannot link with {}:\n{}".format(" ".join(cxx), proc.stderr))
    dirs = []
    for line in proc.stdout.splitlines() + proc.stderr.splitlines():
        path = line.strip()
        if os.path.basename(path).startswith("libstdc++.so") and os.path.isabs(path):
            dirs.append(os.path.dirname(os.path.realpath(path)))
    return dirs


def cmd_toolchain(args):
    with open(args.nix_expr) as f:
        m = re.search(r'^\s*version = "([^"]+)";', f.read(), re.MULTILINE)
    if not m:
        fail("no version in {}".format(args.nix_expr))
    pinned = m.group(1)
    found = lean_version()
    if found != pinned:
        fail(
            "the lean on PATH is {}, but {} builds {}. Reload the Nix shell "
            "(direnv reload), then restart Buck (buck2 kill) so its actions "
            "see the new PATH.".format(found, args.nix_expr, pinned)
        )

    cflags = run(["leanc", "--print-cflags"], capture_output=True, text=True, check=True).stdout.split()
    ldflags = run(["leanc", "--print-ldflags"], capture_output=True, text=True, check=True).stdout.split()

    # --print-ldflags repeats the cflags first.
    if ldflags[: len(cflags)] != cflags:
        fail("unexpected 'leanc --print-ldflags' output: {}".format(ldflags))
    ldflags = ldflags[len(cflags) :]

    include = []
    codegen = []
    i = 0
    while i < len(cflags):
        if cflags[i] == "-I":
            include += cflags[i : i + 2]
            i += 2
        else:
            codegen.append(cflags[i])
            i += 1
    expected = args.expect_cflags
    if sys.platform == "darwin":
        # Mach-O code is always position independent, so leanc does not say
        # -fPIC on macOS, where passing it anyway changes nothing.
        expected = [flag for flag in expected if flag != "-fPIC"]
        # A Lean that is not a standalone release build, as Nix's is not,
        # also names the SDK it was built against (-isysroot<dir>), and does
        # so among its link flags too. The SDK is the C++ toolchain's to
        # choose, as it is for all other C, and the Nix shell's clang already
        # builds against that one.
        codegen = [flag for flag in codegen if not flag.startswith("-isysroot")]
        ldflags = [flag for flag in ldflags if not flag.startswith("-isysroot")]
    if codegen != expected:
        fail(
            "leanc compiles generated C with {} but LEAN_C_FLAGS in "
            "buck/toolchains/lean/defs.bzl says {}; update it".format(codegen, args.expect_cflags)
        )

    libdir = os.path.join(run(["lean", "--print-prefix"], capture_output=True, text=True, check=True).stdout.strip(), "lib", "lean")
    ldflags = [flag for flag in ldflags if not defines_main(libdir, flag)]

    # A release build of Lean, as CI installs, keeps the gmp, libuv and
    # OpenSSL its runtime links against (and on Linux, libc++) in its own lib
    # directory, not the system's, and leanc names that directory only when
    # it drives its own clang. Name it for the C++ toolchain's linker too.
    # Nix's Lean takes them from the system, and has none there.
    bundled = os.path.dirname(libdir)
    if any(os.path.exists(os.path.join(bundled, lib)) for lib in ["libc++.a", "libgmp.a"]):
        ldflags = ["-L", bundled] + ldflags

    # The Nix ld wrapper adds a runpath for -L directories but not for shared
    # objects named by absolute path (gmp, openssl). lld, which the fozzie
    # configurations link with, bypasses the wrapper altogether and adds none,
    # so every library Lean's runtime needs gets one here, libstdc++ included.
    rpaths = []
    for i, flag in enumerate(ldflags):
        if flag.startswith("/") and ".so" in os.path.basename(flag):
            rpaths.append(os.path.dirname(flag))
        elif flag.startswith("-L") and flag != "-L":
            rpaths.append(flag[2:])
        elif flag == "-L":
            rpaths.append(ldflags[i + 1])
    if args.cxx:
        rpaths += libstdcxx_dirs(args.cxx)
    for d in dict.fromkeys(rpaths):
        if d != libdir:
            ldflags.append("-Wl,-rpath," + d)

    with open(args.cflags_out, "w") as f:
        f.write(" ".join(include) + "\n")
    with open(args.ldflags_out, "w") as f:
        f.write(" ".join(ldflags) + "\n")


# MARK: deps


def cmd_deps(args):
    modules = []
    files = []
    for spec in args.module:
        name, _, src = spec.partition("=")
        modules.append(name)
        files.append(src)

    proc = run(
        ["lean", "--deps-json", "--stdin"],
        input="\n".join(files) + "\n",
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        report(proc, "lean --deps-json")
    headers = json.loads(proc.stdout)["imports"]
    if len(headers) != len(files):
        fail("lean --deps-json returned {} headers for {} files".format(len(headers), len(files)))

    graph = {}
    errors = []
    for name, src, header in zip(modules, files, headers):
        if header.get("errors"):
            errors += ["{}: {}".format(src, e) for e in header["errors"]]
            continue
        result = header["result"]
        graph[name] = {
            "isModule": result["isModule"],
            "imports": [
                {
                    "module": i["module"],
                    "meta": i["isMeta"],
                    "all": i["importAll"],
                }
                for i in result["imports"]
            ],
        }
    if errors:
        fail("cannot parse imports:\n  " + "\n  ".join(errors))

    with open(args.out, "w") as f:
        json.dump(graph, f, indent=1, sort_keys=True)
        f.write("\n")


# MARK: elab


def cmd_elab(args):
    options = json.loads(args.options)
    if args.postpone:
        options["compiler.postponeCompile"] = True

    os.makedirs(args.elab_out, exist_ok=True)
    for d in args.empty_dirs:
        os.makedirs(d, exist_ok=True)
    if args.c_out:
        os.makedirs(os.path.dirname(args.c_out) or ".", exist_ok=True)

    cmd = ["lean", args.src]
    with tempfile.TemporaryDirectory(dir=scratch_dir()) as tmp:
        cmd += ["--setup", write_setup(tmp, args, import_arts(args.imports), options)]
        cmd += [
            "-o",
            os.path.join(args.elab_out, args.module + ".olean"),
            "-i",
            os.path.join(args.elab_out, args.module + ".ilean"),
        ]
        if args.c_out:
            cmd += ["-c", args.c_out]
        if not args.allow_sorry:
            cmd += ["-E", "hasSorry"]
        cmd += args.lean_flags
        # Lean finds the imports through the setup file, but `#print axioms`
        # of an imported declaration whose proof is private to its module
        # asks `lake collect-axioms`, which loads the modules' private data
        # from the search path; the closure goes on LEAN_PATH for it.
        root = os.path.join(tmp, "lib")
        link_tree(args.imports, root)
        env = dict(os.environ, LEAN_PATH=root)
        report(run(cmd, capture_output=True, text=True, env=env), "lean " + args.module)


# MARK: ir


def cmd_ir(args):
    for d in [args.ir_out, args.sig_out, os.path.dirname(args.c_out) or "."]:
        os.makedirs(d, exist_ok=True)

    # leanir imports the module itself with `import all`, which needs every
    # level of its own olean, and only the .ir.sig of what it imports.
    arts = import_arts(args.imports)
    arts.update(import_arts(["{}={}".format(args.module, args.self_dir)]))

    with tempfile.TemporaryDirectory() as tmp:
        setup = write_setup(tmp, args, arts, json.loads(args.options))
        ir = os.path.join(args.ir_out, args.module + ".ir")
        cmd = ["leanir", setup, ir, args.c_out]
        report(run(cmd, capture_output=True, text=True), "leanir " + args.module)

    # leanir writes NAME.ir.sig beside NAME.ir. The signature is all that
    # an importer's leanir reads, so it gets a directory of its own, and a
    # change to code that keeps the signature reruns nothing downstream.
    os.replace(ir + ".sig", os.path.join(args.sig_out, args.module + ".ir.sig"))


# MARK: check


def cmd_check(args):
    """Replay modules through the kernel.

    leanchecker replays a leanexport dump into an empty environment: every
    declaration in it, and so everything that each one uses, from the
    prelude up. Each module's export names the declarations its .ilean
    records, which are those its source declares, private ones included.
    What Lean generates beside them (recursors' casesOn, noConfusion, the
    injectivity lemmas and so on) is replayed when one of them uses it.
    Without names, leanexport dumps everything in scope, and replaying that
    much of Lean's own library takes most of a minute for each module.

    The modules go on LEAN_PATH as a tree of hard links (or copies across
    filesystems), as `lean` reads them.
    """
    with tempfile.TemporaryDirectory(dir=scratch_dir()) as tmp:
        root = os.path.join(tmp, "lib")
        ileans = link_tree(args.imports, root)
        env = dict(os.environ, LEAN_PATH=root)
        checked = 0
        for module in args.modules:
            if module not in ileans:
                fail("no .ilean for {} among its directories".format(module))
            with open(ileans[module]) as f:
                decls = list(json.load(f)["decls"])
            if not decls:
                continue
            export = os.path.join(tmp, module + ".ndjson")
            with open(export, "w") as out:
                proc = run(["leanexport", module, "--"] + decls, env=env, stdout=out, stderr=subprocess.PIPE, text=True)
            report(proc, "leanexport " + module)
            proc = run(["leanchecker", "--from-export", export], capture_output=True, text=True)
            if proc.returncode != 0:
                report(proc, "leanchecker " + module)
            os.remove(export)
            checked += 1
        print("leanchecker: {} module(s) replayed".format(checked))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("toolchain")
    p.add_argument("--nix-expr", required=True)
    p.add_argument("--expect-cflag", dest="expect_cflags", action="append", default=[])
    p.add_argument("--cxx", action="append", default=[], help="the C++ toolchain's linker driver, one word per flag")
    p.add_argument("--cflags-out", required=True)
    p.add_argument("--ldflags-out", required=True)
    p.set_defaults(func=cmd_toolchain)

    p = sub.add_parser("deps")
    p.add_argument("--module", action="append", default=[], help="NAME=SRC")
    p.add_argument("--out", required=True)
    p.set_defaults(func=cmd_deps)

    for name, func in [("elab", cmd_elab), ("ir", cmd_ir)]:
        p = sub.add_parser(name)
        p.add_argument("--module", required=True)
        p.add_argument("--package", required=True)
        p.add_argument("--options", default="{}")
        p.add_argument("--import", dest="imports", action="append", default=[], help="NAME=DIR[,DIR...]")
        p.add_argument("--c-out")
        p.set_defaults(func=func)
    elab = sub.choices["elab"]
    elab.add_argument("--src", required=True)
    elab.add_argument("--elab-out", required=True)
    elab.add_argument("--empty-dir", dest="empty_dirs", action="append", default=[], help="an IR directory this module leaves empty")
    elab.add_argument("--postpone", action="store_true")
    elab.add_argument("--allow-sorry", action="store_true")
    elab.add_argument("--lean-flag", dest="lean_flags", action="append", default=[])
    elab.add_argument("--dynlib", dest="dynlibs", action="append", default=[], help="a precompiled library to load")
    ir = sub.choices["ir"]
    ir.add_argument("--self-dir", required=True)
    ir.add_argument("--ir-out", required=True)
    ir.add_argument("--sig-out", required=True)

    p = sub.add_parser("check")
    p.add_argument("--import", dest="imports", action="append", default=[], help="NAME=DIR[,DIR...]")
    p.add_argument("modules", nargs="+")
    p.set_defaults(func=cmd_check)

    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
