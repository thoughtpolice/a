-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k

/-!
# t1k

    t1k [--kernel PATH] [--target NAME] [--int-bits N] [--no-heap]
        [--analyze NAME]...
        [-o FILE] [-c] [--compile NAME]... [--header FILE] [--prefix P]
        [--heap N] [--cc CC] [--runtime DIR]
        FILE...

Interprets the kernel, then each file in turn. The kernel is `--kernel`,
else `$T1K_KERNEL`, else `kernel/` beside the executable or in
`../share/t1k/` from it: a directory, whose `.t1` files are interpreted in
the order of their names, or a single file. Then, for each `--analyze
NAME`, runs the flow analysis from the function NAME (qualified with `def`
if it has no namespace), as compiling it would, for a target with a heap
unless `--no-heap`.

`-o FILE` compiles the program, as a C compiler would: to a single,
standalone C source if FILE ends in `.c` (`docs/design.md`, section 6.3;
the runtime is part of it), to an object file if it ends in `.o`, to an
executable otherwise. Its entry points are those `--compile` names, else
those the script declared with `start`, else `main`. The program has a C
`main` that runs the first entry point on standard input and output, with
a heap of `--heap` bytes (default 1 MiB) if it allocates; `-c` leaves it
out, for a C host that drives the program through `P_start_NAME`, `P_run`
and `P_heap` (the prefix P is `--prefix`, default `prog`), and without
`-o`, writes the object file named after the last source. `--header` also
writes the declarations such a host includes, standalone as well.

Objects and executables are built by the C compiler `--cc`, else `$CC`,
else `cc` (a command line that may carry flags), from the C source. Every
compilation reads the runtime's sources: `--runtime`, else
`$T1K_RUNTIME`, else `rt/` beside the kernel's directory, else the kernel's
directory itself, else `../share/t1k/rt/` from the executable.

The target (`host`, the default: this machine; `p32`: 32-bit pointers;
`p64`; `i386`: 32-bit pointers and 64-bit integers aligned to 4 bytes)
must match the C compiler's. A script compiled reads no input while it is
interpreted, and `compiling?` tells it that it is being compiled.

This is the only place with effects: the machine itself is a pure function,
and this loop runs it, a batch of steps at a time, printing its output in
between, and reading standard input when the machine waits for input.
-/

open T1k

structure Options where
  kernel : Option System.FilePath := none
  target : Option Target := none
  intBits : Nat := 32
  heap : Bool := true
  analyze : List String := []
  compile : List String := []
  output : Option System.FilePath := none
  header : Option System.FilePath := none
  heapSize : Nat := 1048576
  cPrefix : String := "prog"
  /-- `-c`: no C `main`. -/
  noMain : Bool := false
  cc : Option String := none
  runtime : Option System.FilePath := none
  files : List System.FilePath := []

def usage : IO UInt32 := do
  IO.eprintln "usage: t1k [--kernel PATH] [--target host|p32|p64|i386] [--int-bits N] [--no-heap]"
  IO.eprintln "           [--analyze NAME]... [-o FILE.c|FILE.o|FILE] [-c] [--compile NAME]..."
  IO.eprintln "           [--header FILE] [--prefix P] [--heap N] [--cc CC] [--runtime DIR]"
  IO.eprintln "           FILE..."
  return 2

/-- This machine, as a target: its pointer size. -/
def hostTarget : Target :=
  if System.Platform.numBits == 64 then { ptrBytes := 8, ptrAlign := 8 } else {}

def targets : List (String × Target) :=
  [("p32", {}), ("p64", { ptrBytes := 8, ptrAlign := 8 }), ("i386", { align64 := 4 }),
   ("host", hostTarget)]

def parseArgs : List String → Options → Except String Options
  | [], o => .ok { o with files := o.files.reverse, analyze := o.analyze.reverse,
                          compile := o.compile.reverse }
  | "--kernel" :: f :: rest, o => parseArgs rest { o with kernel := some f }
  | "--no-heap" :: rest, o => parseArgs rest { o with heap := false }
  | "--analyze" :: n :: rest, o => parseArgs rest { o with analyze := n :: o.analyze }
  | "--compile" :: n :: rest, o => parseArgs rest { o with compile := n :: o.compile }
  | "-o" :: f :: rest, o => parseArgs rest { o with output := some f }
  | "--header" :: f :: rest, o => parseArgs rest { o with header := some f }
  | "--heap" :: n :: rest, o =>
    match n.toNat? with
    | some b => parseArgs rest { o with heapSize := b }
    | none => .error s!"--heap needs a number of bytes, got {n}"
  | "--prefix" :: p :: rest, o => parseArgs rest { o with cPrefix := p }
  | "-c" :: rest, o => parseArgs rest { o with noMain := true }
  | "--cc" :: c :: rest, o => parseArgs rest { o with cc := some c }
  | "--runtime" :: d :: rest, o => parseArgs rest { o with runtime := some d }
  | "--target" :: t :: rest, o =>
    match targets.find? (·.1 == t) with
    | some (_, tg) => parseArgs rest { o with target := some tg }
    | none => .error s!"unknown target {t} (host, p32, p64 or i386)"
  | "--int-bits" :: n :: rest, o =>
    match n.toNat? with
    | some b => if 2 ≤ b && b ≤ 64 then parseArgs rest { o with intBits := b }
                else .error s!"--int-bits must be between 2 and 64, got {b}"
    | none => .error s!"--int-bits needs a number, got {n}"
  | f :: rest, o =>
    if f.startsWith "-" then .error s!"unknown option {f}"
    else parseArgs rest { o with files := f :: o.files }

def findKernel (o : Options) : IO System.FilePath := do
  if let some k := o.kernel then return k
  if let some k ← IO.getEnv "T1K_KERNEL" then return k
  let exe ← IO.appPath
  for c in [exe.parent.map (· / "kernel"), exe.parent.map (· / ".." / "share" / "t1k" / "kernel")] do
    if let some p := c then
      if ← p.pathExists then return p
  throw <| IO.userError "cannot find the kernel: pass --kernel PATH or set T1K_KERNEL"

/-- The kernel's sources, in the order they are interpreted: the `.t1` files
of a directory, by name, or a single file. -/
def kernelFiles (k : System.FilePath) : IO (List System.FilePath) := do
  unless ← k.isDir do return [k]
  let fs := ((← k.readDir).filter (·.path.extension == some "t1")).qsort (·.fileName < ·.fileName)
  if fs.isEmpty then throw <| IO.userError s!"the kernel directory {k} holds no .t1 files"
  return (fs.map (·.path)).toList

/-- The directory holding the runtime: `t1k.h`, `heap.c`, `vm.c`. -/
def findRuntime (o : Options) (kernel : System.FilePath) : IO System.FilePath := do
  if let some d := o.runtime then return d
  if let some d ← IO.getEnv "T1K_RUNTIME" then return d
  let exe ← IO.appPath
  -- The directory of the kernel's files; a bare file name is in the
  -- current directory.
  let kdir : System.FilePath ← if ← kernel.isDir then pure kernel else
    pure <| match kernel.parent with
      | some d => if d.toString.isEmpty then "." else d
      | none => "."
  for c in [some (kdir / ".." / "rt"), some kdir, exe.parent.map (· / ".." / "share" / "t1k" / "rt")] do
    if let some d := c then
      if ← (d / "t1k.h").pathExists then return d
  throw <| IO.userError "cannot find the runtime (t1k.h, heap.c, vm.c): pass --runtime DIR or set T1K_RUNTIME"

/-- The C compiler, a command line split on spaces as `make` takes `$CC`. -/
def ccCommand (o : Options) : IO (Option (String × List String)) := do
  let line ← match o.cc with
    | some c => pure c
    | none => pure ((← IO.getEnv "CC").getD "cc")
  match (line.splitOn " ").filter (· != "") with
  | cc :: args => return some (cc, args)
  | [] => return none

/-- Builds standalone C into an object file (with `-c`) or an executable. -/
def buildC (o : Options) (c : String) (object : Bool) (out : System.FilePath) : IO UInt32 := do
  let some (cc, ccArgs) ← ccCommand o | IO.eprintln "error: empty C compiler command"; return 2
  let dir ← IO.FS.createTempDir
  try
    let src := dir / "prog.c"
    IO.FS.writeFile src c
    let args := ccArgs ++ ["-std=c11", "-O2"] ++ (if object then ["-c"] else []) ++
      [src.toString, "-o", out.toString]
    let r ← IO.Process.output { cmd := cc, args := args.toArray }
    unless r.stdout.isEmpty do IO.print r.stdout
    unless r.stderr.isEmpty do IO.eprint r.stderr
    if r.exitCode != 0 then
      IO.eprintln s!"error: {cc} failed (exit status {r.exitCode})"
      return 1
    return 0
  finally
    IO.FS.removeDirAll dir

def flush (m : Machine) : IO Machine := do
  let (out, m) := m.takeOut
  if out.size > 0 then
    let stdout ← IO.getStdout
    stdout.write out
    stdout.flush
  let (warnings, m) := m.takeWarnings
  if warnings.size > 0 then
    let stderr ← IO.getStderr
    stderr.write warnings
    stderr.flush
  return m

/-- Runs the machine until it halts, in batches of steps. -/
partial def drive (m : Machine) : IO (Except Err Machine) := do
  match m.runFor 100000 with
  | .error (e, m) => discard (flush m); return .error e
  | .ok m =>
    let m ← flush m
    if m.halted then return .ok m
    else if m.waiting then
      -- The input port is standard input.
      let chunk ← (← IO.getStdin).read 4096
      drive (if chunk.isEmpty then m.endInput else m.feed chunk)
    else drive m

def runFile (m : Machine) (path : System.FilePath) : IO (Except Err Machine) := do
  let src ← IO.FS.readBinFile path
  match m.beginSource path.toString src with
  | .error e => return .error e
  | .ok m => drive m

def main (args : List String) : IO UInt32 := do
  match parseArgs args {} with
  | .error e => IO.eprintln e; usage
  | .ok o =>
    if o.files.isEmpty then return ← usage
    let kernel ← findKernel o
    let kfiles ← try kernelFiles kernel
      catch e => IO.eprintln s!"error: {e}"; return 2
    let compiling := !o.compile.isEmpty || o.output.isSome || o.noMain
    let target := o.target.getD hostTarget
    let some m := (Machine.boot { target with intBits := o.intBits, heap := o.heap }).toOption
      | IO.eprintln "kernel initialization failed"; return 1
    -- A script interpreted to be compiled reads no input: it would wait for
    -- input meant for the compiled program.
    let mut m := if compiling then { m.endInput with compiling := true } else m
    for f in kfiles ++ o.files do
      match ← runFile m f with
      | .ok m' => m := m'
      | .error e => IO.eprintln s!"error: {e}"; return 1
    for n in o.analyze do
      let entry := if Name.isQualified n then n else Name.qualify "def" n
      match Analysis.analyze m entry with
      | .ok r => IO.println s!"{entry}: accepted ({r.functions.size} functions, {r.nodes.size} call nodes)"
      | .error e => IO.eprintln s!"error: analysis of {entry}: {e}"; return 1
    unless compiling do return 0
    -- What to write: -o FILE by its extension; with -c alone, the object
    -- file of the last source.
    let out ← match o.output, o.files.getLast? with
      | some f, _ => pure f
      | none, some src =>
        if o.noMain then pure (src.withExtension "o")
        else IO.eprintln "error: --compile needs -o FILE"; return 2
      | none, none => return 2
    let ext := out.extension
    if o.noMain && ext != some "c" && ext != some "o" then
      IO.eprintln "error: -c makes no program: write FILE.c or FILE.o"
      return 2
    let entries : List String :=
      if !o.compile.isEmpty then o.compile
      else if !m.entryPoints.isEmpty then m.entryPoints.toList
      else ["main"]
    if o.compile.isEmpty && m.entryPoints.isEmpty && (m.registry.noArgs? "def::main").isNone then
      IO.eprintln "error: nothing to compile: define main and end the script with start main, \
        or name an entry point with --compile"
      return 1
    let mut results := #[]
    for n in entries do
      let entry := if Name.isQualified n then n else Name.qualify "def" n
      match Analysis.analyze m entry with
      | .ok r => results := results.push (n, r)
      | .error e => IO.eprintln s!"error: analysis of {entry}: {e}"; return 1
    let p ← match Gen.generate results with
      | .ok p => pure p
      | .error e => IO.eprintln s!"error: compiling: {e}"; return 1
    -- The runtime, which every C file holds.
    let rtDir ← try findRuntime o kernel
      catch e => IO.eprintln s!"error: {e}"; return 2
    let rt := Gen.Runtime.ofFiles (← IO.FS.readFile (rtDir / "t1k.h"))
      (← IO.FS.readFile (rtDir / "heap.c")) (← IO.FS.readFile (rtDir / "vm.c"))
    let opts : Gen.EmitOptions :=
      { cPrefix := o.cPrefix, cMain := !o.noMain, heapSize := o.heapSize,
        fileName := if ext == some "c" then out.fileName else none }
    let c ← match Gen.emit p opts rt with
      | .ok c => pure c
      | .error e => IO.eprintln s!"error: compiling: {e}"; return 1
    if let some h := o.header then IO.FS.writeFile h (Gen.emitHeader p opts rt)
    if ext == some "c" then
      IO.FS.writeFile out c
      return 0
    return ← buildC o c (ext == some "o") out
    return 0
