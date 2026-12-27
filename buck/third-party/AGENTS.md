# Third-party code

<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

How to port a C or C++ project, or anything else with a build system of its
own, into this cell. [rust/](rust/AGENTS.md) and [csharp/](csharp/AGENTS.md)
have their own rules.

## Check in configuration; don't compute it in the build

A build here never runs a project's configuration step: no `configure`,
`config.status`, autoconf, autoheader, automake, M4, CMake or Meson, and no
program compiled and run to learn about the platform (a type's size, a struct's
offsets, whether a function exists). Instead:

1. Pick the build parameters: the features, and the platforms to support.
2. Run upstream's configuration once for each platform, by hand and outside the
   repository. Ask before running it, as for any command in third-party source.
3. Check in what it wrote (`config.h` and the like), and point the `BUILD` file
   at that.
4. Where platforms differ, check in a file for each and choose one with
   `shims.select()`, or use `#if` in a single file. Leave out the `DEFAULT`
   branch, so that an unsupported platform is an error and not a wrong guess.

The main reason is cross-compilation. A probe runs on the execution platform
and describes that machine, but its answer is compiled into code for the target
platform. On a native build the two agree, so the mistake stays hidden until
someone cross-compiles. Checked-in files also mean fewer build steps, and show
which platforms are supported.

Examples: `by-name/li/libffi` (`fficonfig.h`) and `by-name/vu/vulkan-loader`
(`gen_defines/`).

## Generated sources

Check in a generator's output when the generator is slow, or needs a tool that
would otherwise have to be ported or installed. Parsers are the usual case:
check in what flex and bison write rather than porting flex, bison and M4.

These may run in the build, since they give the same output on every machine:

- Template substitution (`config.h.in`, `version.h.in`) with every value
  written in the `BUILD` file.
- The project's own generator, when it is cheap and reads only the source
  archive and arguments fixed in the `BUILD` file. If its output depends on the
  target platform, pass the platform to it explicitly. Run a generator that is
  itself compiled as an execution dependency, with `$(exe ...)`.

## Keep checked-in files current

- Say in the `BUILD` file which command and options wrote the file, so that a
  version bump can repeat them.
- Where regenerating is cheap, add a test that does it and compares the result
  with the checked-in file, such as `gen-defines-up-to-date` in vulkan-loader
  or `sources-up-to-date` in several packages. Only the test may use the
  regenerated file, never the library.
- Keep upstream's copyright and license on generated files.
