<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# The T1K system

Where comp is going: a live, image-based programming system for T1K, whose
output is a static program, as Go's is.

- **Written in T1K, built by itself.** The system is written in T1K and
  bootstraps by interpretation ([bootstrap.md](bootstrap.md)).
- **Changeable while it runs.** It grows a REPL, an editor, an inspector
  and the rest, and every part of it can be changed while it runs, the
  compiler included.
- **One step at a time.** It gets there in steps, each usable on its own
  (below). Written on 2026-10-30, from the user's direction.

## Two dialects of one language

T1 was built this way from the start:
1. **Interpret.** A program is interpreted first: its top level runs,
   defines functions and types, and builds whatever data it likes.
2. **Compile.** Then what the interpretation built is compiled, from the
   entry points, after the flow analysis has checked it.

Two dialects follow:

| | Interpretable T1K | Compilable T1K |
| --- | --- | --- |
| What | any program the interpreter can run | the subset the analysis accepts |
| May | recurse, make types at run time, change definitions | none of these |
| Becomes | something to interpret | a static program, with fixed bounds |

The system uses both. A small core, written in compilable T1K, is
compiled. Everything else is interpreted by that core, and can be changed
while it runs: the compiler, the tools, the user's programs.

## Layers

| Layer | What | Dialect | Runs |
| --- | --- | --- | --- |
| core | the machine: lexer, values, types, heap, dispatch, the kernel's natives, the interpreter loop; and a host that runs one world on it | compilable | compiled |
| compiler | the flow analysis and the code generator, over a world | compilable | interpreted in the image, so that it can be changed; compiled into the binary too, for speed |
| tools | the REPL, the editor (colours, completion, inspection), loading and saving | interpretable | interpreted |

The compiler is a layer on top. The core runs any program without it,
and the compiler only decides what can become static. Its minimum job is
to compile the core. The compiled core then runs everything else,
including a full compiler, which can compile anything, the core included.

## Worlds

A *world* is the state of one interpreter:
- its registry and types;
- its functions with their code, and their source;
- its stacks and frames;
- the objects it made.

The machine is a library over worlds, with no global state.

- **The host's world.** The host runs one world, its own: the world of
  the interpreted layers.
- **A world to compile.** The compiler makes another world, interprets the
  program it compiles in it, then reads it to analyse and compile it.
  This is the interpreter inside t1kc of [selfhost.md](selfhost.md), now
  a library the whole system shares.
- **Code is data.** Functions, opcodes, types and objects are T1K data in
  a world. What spec keeps inside the Lean machine, a program here can
  read and build, and the dumps ([dumps.md](dumps.md)) print. That is
  what makes the system homoiconic: tokens and code are values, immediate
  words already build code while it is read, and the tools can take
  definitions apart and put them back.
- **One heap.** A world's objects are objects of the host, so the host's
  collector collects them; there is no second heap. A host object a world
  does not know (a world itself, a buffer of the editor's) can be one of
  its values, opaque to it, which natives take apart.

## Compiled and interpreted code together

- **Interpreted code calls compiled code** through natives. The kernel's
  natives are compiled functions of the core, and the core can export
  more. The exports are listed when the core is built, and an immediate
  word generates the glue: it takes the values off the interpreted stack
  by the parameters' types, calls the function and pushes its results.
  Exported this way, the machine's own functions let interpreted code
  drive worlds at compiled speed (the compiler, interpreted, interpreting
  the program it compiles), and a compiled compiler is a native as well.
- **Compiled code calls interpreted code** by running the machine on its
  world: it pushes the arguments, enters the interpreted function and
  runs until it returns. That is how the core reaches the tools' hooks:
  the REPL's printer, the editor's commands.
- **Redefinition.** An interpreted call dispatches by name every time it
  runs, so a new definition takes effect at once for interpreted callers.
  Compiled code was resolved when it was compiled, and stays as it was
  until the core is rebuilt. That is the line between the live system and
  its static core, as in Smalltalk between the image and its VM.

## The bootstrap

The minimum is a compiler that can compile the core:

1. **Stage 0.** An interpreter interprets the compiler: spec, or any
   implementation of T1K. The compiler interprets the core's source in a
   world of its own and compiles the core to C. Built, that C is `t1k`.
2. **Stage 1.** `t1k` runs the same compiler, interpreted on its world
   (its calls into the machine going to the core's compiled functions),
   and compiles the core again: the same C as stage 0.
3. **The full system.** From there `t1k` compiles anything: a program, the
   core with the compiler compiled in, the system with its tools loaded.

This is Squeak's way with its VM:
- the VM is written in a subset of the language;
- it runs simulated in the image;
- a translator in the image writes it out as C.

Here, the core is written in compilable T1K, the interpreter runs it as
any program, and the compiler writes it out as C.

## Images, step by step

1. **Interpreting and compiling are separate.** `t1k` is the compiled
   core. It loads source into its world through the ports and runs it.
   The compiler runs interpreted on it, which closes the bootstrap.
2. **A REPL.** The core's host reads and runs definitions as they come,
   prints results, and keeps going after an error. Definitions can be
   replaced (decision 1). The REPL is interpreted, so it is itself
   changeable.
3. **Embedded images.** A build may load code into the world before it
   compiles the core. T1K makes the objects that interpretation builds
   into the program's static data, so the binary starts with that code
   already loaded: the compiler, the tools, a user's work. Static data is
   read-only, so what changes at run time goes into the heap: a new
   definition shadows the static one in the registry, which looks in the
   heap first.
4. **Saved images.** A world is data, so it can be written out and read
   back, without a rebuild.
5. **The tools.** An editor, the inspector, colours and completion, built
   on the ports and on the natives of the host (below), all interpreted
   and changeable, saved with the image.

## Input and output

- **The bootstrap stays on the ports** (plan D of
  [bootstrap.md](bootstrap.md)). Stages 0 and 1 read a bundle and write
  C, so every implementation of T1K can run them.
- **The system's host adds natives** for what a live system needs: files,
  the terminal (raw mode, size), time. These are C functions declared
  with `extern`, so they exist in the compiled core only. Neither spec nor
  the bootstrap uses them, and an interpreter written for the bootstrap
  does without them.

## What it asks of the core, as it is ported

- **Worlds.** The machine is written over a world, with no global state,
  and its parts are kept separate and usable on their own: lexer,
  builder, machine, registry, types, heap.
- **Values.** A world's values hold host objects. Restricted values are
  held in parallel arrays, never boxed ([selfhost.md](selfhost.md)).
- **Natives.** The kernel's natives are compiled functions behind one
  dispatch, which exported functions join.
- **Source.** A world keeps each definition's source, for the editor.
- **Errors.** In the core as ported so far, an error ends the run, as it
  ends spec's driver: the machine reports it and exits. A REPL needs a
  world that survives its errors, which T1K, having no way to unwind,
  gets either from every fallible operation returning a status that its
  callers check, or from the language; that is a decision to take with
  the REPL.

## Decisions

Taken with the user on 2026-10-30:

1. **Redefinition.** In an interactive world, defining a function again
   with the same parameter types replaces the old definition. A native
   makes a world interactive, and the REPL does so. Elsewhere it stays an
   error, which catches accidental duplicates. spec implements it too.
2. **Images.** Both kinds, embedded in the binary first, then saved to
   files.
3. **The compiler** is in the binary twice: compiled in for speed, and
   loadable as interpreted source to be changed. For interpreted callers,
   interpreted definitions take precedence.
4. **The host's natives** (files, terminal, time) are externs, in the
   compiled core only. The bootstrap stays on the ports.
