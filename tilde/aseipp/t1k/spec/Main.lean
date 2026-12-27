-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k

/-!
# t1k

    t1k [--kernel PATH] [--target NAME] [--int-bits N] [--no-heap]
        [--analyze NAME]... [--check] [--stats] [--analysis-limit N]
        [--dump tokens|code|analysis]
        [-o FILE] [-c] [--compile NAME]... [--header FILE] [--prefix P]
        [--cc CC] [--runtime DIR] [--collect-every N]
        FILE...

Interprets the kernel, then each file in turn. The kernel is `--kernel`,
else `$T1K_KERNEL`, else `kernel/` beside the executable or in
`../share/t1k/` from it: a directory, whose `.t1` files are interpreted in
the order of their names, or a single file. Then, for each `--analyze
NAME`, runs the flow analysis from the function NAME (qualified with `def`
if it has no namespace), as compiling it would, for a target with a heap
unless `--no-heap`. `--check` interprets the files as compiling them would,
and analyses the entry points (below), but writes nothing unless `-o` asks
for it. Both print what the analysis found, one line per function analysed;
`--stats` adds its cost on standard error, and `--analysis-limit N` stops
it after N opcode visits (default 2000000).

`--dump tokens` prints the tokens of the files, without interpreting them;
`--dump code` interprets them as compiling would, then prints the functions
they registered and the objects their code refers to; `--dump analysis`
prints the call graph the analysis finds from each entry point, as
`--check` would analyse them (`docs/dumps.md`).

`-o FILE` compiles the program, as a C compiler would: to a single,
standalone C source if FILE ends in `.c` (`docs/design.md`, section 6.3;
the runtime is part of it), to an object file if it ends in `.o`, to an
executable otherwise. Its entry points are those `--compile` names, else
those the script declared with `start`, else `main`. The program has a C
`main` that runs the first entry point on standard input and output, and
if it allocates, gives it a heap that sizes itself (`docs/gc.md`); `-c`
leaves it out, for a C host that drives the program through
`P_start_NAME`, `P_run`, `P_heap` (which chooses its heap) and `P_stop`
(the prefix P is `--prefix`, default `prog`), and without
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
Between batches it frees the objects nothing can reach (`T1k.Collect`)
once as many have been allocated since the last time as are live;
`--collect-every N`, for testing the collector, does so after every N steps
instead.

With `T1K_COVERAGE` naming a directory, each run also writes there what it
covered of the kernel (tests/coverage.sh): how many times each function the
kernel registered was called, and the error that ended the run, if any.
-/

open T1k

structure Options where
  kernel : Option System.FilePath := none
  target : Option Target := none
  intBits : Nat := 32
  heap : Bool := true
  analyze : List String := []
  /-- `--check`: analyse the entry points as compiling would. -/
  check : Bool := false
  stats : Bool := false
  analysisLimit : Nat := Analysis.stepLimit
  /-- `--dump tokens`, `--dump code` or `--dump analysis`. -/
  dump : Option String := none
  compile : List String := []
  output : Option System.FilePath := none
  header : Option System.FilePath := none
  cPrefix : String := "prog"
  /-- `-c`: no C `main`. -/
  noMain : Bool := false
  cc : Option String := none
  runtime : Option System.FilePath := none
  /-- `--collect-every N`: collect after every N steps. -/
  collectEvery : Option Nat := none
  files : List System.FilePath := []

def usage : IO UInt32 := do
  IO.eprintln "usage: t1k [--kernel PATH] [--target host|p32|p64|i386] [--int-bits N] [--no-heap]"
  IO.eprintln "           [--analyze NAME]... [--check] [--stats] [--analysis-limit N]"
  IO.eprintln "           [--dump tokens|code|analysis]"
  IO.eprintln "           [-o FILE.c|FILE.o|FILE] [-c] [--compile NAME]..."
  IO.eprintln "           [--header FILE] [--prefix P] [--cc CC] [--runtime DIR]"
  IO.eprintln "           [--collect-every N]"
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
  | "--check" :: rest, o => parseArgs rest { o with check := true }
  | "--dump" :: w :: rest, o =>
    if w == "tokens" || w == "code" || w == "analysis" then parseArgs rest { o with dump := some w }
    else .error s!"--dump takes tokens, code or analysis, got {w}"
  | "--collect-every" :: n :: rest, o =>
    match n.toNat? with
    | some k => if k > 0 then parseArgs rest { o with collectEvery := some k }
                else .error "--collect-every needs a positive number of steps"
    | none => .error s!"--collect-every needs a number of steps, got {n}"
  | "--stats" :: rest, o => parseArgs rest { o with stats := true }
  | "--analysis-limit" :: n :: rest, o =>
    match n.toNat? with
    | some k => parseArgs rest { o with analysisLimit := k }
    | none => .error s!"--analysis-limit needs a number of opcode visits, got {n}"
  | "--compile" :: n :: rest, o => parseArgs rest { o with compile := n :: o.compile }
  | "-o" :: f :: rest, o => parseArgs rest { o with output := some f }
  | "--header" :: f :: rest, o => parseArgs rest { o with header := some f }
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

/-- The directory holding the runtime: `t1k.h`, `gc_portable.c`, `gc_c4.c`, `vm.c`. -/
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
  throw <| IO.userError "cannot find the runtime (t1k.h, gc_portable.c, gc_c4.c, vm.c): pass --runtime DIR or set T1K_RUNTIME"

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
    -- The VM's instructions are leaves (each ends in a tail call): they need
    -- no frame pointer, which every other function keeps.
    let args := ccArgs ++ ["-std=c11", "-O2", "-momit-leaf-frame-pointer"] ++
      (if object then ["-c"] else []) ++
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

/-- Collects once as many objects have been allocated since the last
collection as it left live (the live objects less those allocated since),
which keeps its cost proportional to allocation; after every batch with
`--collect-every`. -/
def maybeCollect (o : Options) (m : Machine) : Machine :=
  let allocs := m.heap.allocs
  if o.collectEvery.isSome || allocs ≥ Nat.max 100000 (m.live - allocs) then m.collect else m

/-- Runs the machine until it halts, in batches of steps. -/
partial def drive (o : Options) (m : Machine) : IO (Except (Err × Machine) Machine) := do
  match m.runFor (o.collectEvery.getD 100000) with
  | .error (e, m) => return .error (e, ← flush m)
  | .ok m =>
    let m ← flush m
    if m.halted then return .ok m
    let m := maybeCollect o m
    if m.waiting then
      -- The input port is standard input.
      let chunk ← (← IO.getStdin).read 4096
      drive o (if chunk.isEmpty then m.endInput else m.feed chunk)
    else drive o m

/-- What `T1K_COVERAGE` collects of a run. -/
structure Coverage where
  dir : System.FilePath
  /-- The machine as the run left it. -/
  m : Option Machine := none
  /-- How many functions there were once the kernel was read: those whose
  calls are reported. -/
  kernelFns : Nat := 0
  /-- What ended the run: `abort MESSAGE` or `reject MESSAGE`. -/
  notes : Array String := #[]

abbrev CoverageRef := IO.Ref (Option Coverage)

def CoverageRef.update (r : CoverageRef) (f : Coverage → Coverage) : IO Unit :=
  r.modify (·.map f)

/-- Records the first line of an error. -/
def CoverageRef.note (r : CoverageRef) (kind msg : String) : IO Unit :=
  r.update fun c => { c with notes := c.notes.push s!"{kind} {(msg.splitOn "\n").head!}" }

/-- Writes one line per function the kernel registered, `fn COUNT NAME
(PARAMS)`, then the notes, in a file of its own in the directory. -/
def writeCoverage (c : Coverage) : IO Unit := do
  let some m := c.m | return
  let calls := m.calls.getD {}
  let mut names : Std.HashMap FnId String := {}
  for (n, regs) in m.registry.byName.toList do
    for r in regs do
      names := names.insert r.fn s!"{n} ({Dispatch.describeTypes m.types r.types})"
  let mut out := ""
  for f in [0:c.kernelFns] do
    if let some n := names[f]? then
      out := out ++ s!"fn {calls.getD f 0} {n}\n"
  for n in c.notes do out := out ++ n ++ "\n"
  IO.FS.writeFile (c.dir / s!"t1k-{← IO.Process.getPID}-{← IO.monoNanosNow}.cov") out

/-- Analyses the program from an entry point, printing what the analysis
found, and with `--stats` its cost. -/
def analyzeEntry (o : Options) (cov : CoverageRef) (m : Machine) (entry : String) :
    IO (Option Analysis.Result) := do
  let start ← IO.monoMsNow
  match Analysis.analyze m entry o.analysisLimit with
  | .ok r =>
    IO.println s!"{entry}: accepted ({r.functions.size} functions, {r.order.size} call nodes)"
    if o.stats then
      IO.eprintln s!"analysis of {entry}: {r.order.size} call nodes ({r.nodes.size} made), {r.steps} opcode visits, \
        {r.cells} cells, {(← IO.monoMsNow) - start} ms"
    return some r
  | .error e =>
    cov.note "reject" e
    IO.eprintln s!"error: analysis of {entry}: {e}"; return none

def runFile (o : Options) (m : Machine) (path : System.FilePath) :
    IO (Except (Err × Machine) Machine) := do
  let src ← IO.FS.readBinFile path
  match m.beginSource path.toString src with
  | .error e => return .error (e, m)
  | .ok m => drive o m

def run (o : Options) (cov : CoverageRef) : IO UInt32 := do
    if o.files.isEmpty then return ← usage
    if o.dump == some "tokens" then
      for f in o.files do
        match Dump.tokens f.toString (← IO.FS.readBinFile f) with
        | .ok t => IO.print s!"file {f}\n{t}"
        | .error e => IO.eprintln s!"error: {e}"; return 1
      return 0
    let kernel ← findKernel o
    let kfiles ← try kernelFiles kernel
      catch e => IO.eprintln s!"error: {e}"; return 2
    let compiling := !o.compile.isEmpty || o.output.isSome || o.noMain || o.check || o.dump.isSome
    let target := o.target.getD hostTarget
    let some m := (Machine.boot { target with intBits := o.intBits, heap := o.heap }).toOption
      | IO.eprintln "kernel initialization failed"; return 1
    -- A script interpreted to be compiled reads no input: it would wait for
    -- input meant for the compiled program.
    let mut m := if compiling then { m.endInput with compiling := true } else m
    if (← cov.get).isSome then m := { m with calls := some {} }
    let mut read := 0
    let mut kernelFns := 0
    for f in kfiles ++ o.files do
      if read == kfiles.length then
        kernelFns := m.fns.size
        cov.update ({ · with kernelFns := m.fns.size })
      read := read + 1
      match ← runFile o m f with
      | .ok m' => m := m'; cov.update ({ · with m := some m })
      | .error (e, m') =>
        cov.update ({ · with m := some m' }); cov.note "abort" e.msg
        IO.eprintln s!"error: {e}"; return 1
      -- exit ends everything, compiling included.
      if let some s := m.exitStatus then return s.toUInt32
    if o.dump == some "code" then
      -- Every type closed, with its accessors, as compiling sees them.
      match Analysis.closeAll m >>= (Dump.code · kernelFns) with
      | .ok t => IO.print t
      | .error e => IO.eprintln s!"error: {e}"; return 1
      if o.compile.isEmpty && o.output.isNone && !o.noMain && !o.check then return 0
    let check := o.check || o.dump == some "analysis"
    for n in o.analyze do
      let entry := if Name.isQualified n then n else Name.qualify "def" n
      if (← analyzeEntry o cov m entry).isNone then return 1
    unless compiling do return 0
    -- What to write: -o FILE by its extension; with -c alone, the object
    -- file of the last source; with --check alone, nothing.
    let out? ← match o.output, o.files.getLast? with
      | some f, _ => pure (some f)
      | none, some src =>
        if o.noMain then pure (some (src.withExtension "o"))
        else if check then pure none
        else IO.eprintln "error: --compile needs -o FILE"; return 2
      | none, none => return 2
    let ext := out?.bind (·.extension)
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
      if o.dump == some "analysis" then
        match Analysis.analyze m entry o.analysisLimit with
        | .ok r =>
          IO.print s!"entry {entry}\n{Dump.analysis r}"
          results := results.push (n, r)
        | .error e =>
          cov.note "reject" e
          IO.eprintln s!"error: analysis of {entry}: {e}"; return 1
      else if o.check then
        let some r ← analyzeEntry o cov m entry | return 1
        results := results.push (n, r)
      else
        match Analysis.analyze m entry o.analysisLimit with
        | .ok r => results := results.push (n, r)
        | .error e =>
          cov.note "reject" e
          IO.eprintln s!"error: analysis of {entry}: {e}"; return 1
    let some out := out? | return 0
    let p ← match Gen.generate results with
      | .ok p => pure p
      | .error e => IO.eprintln s!"error: compiling: {e}"; return 1
    -- The runtime, which every C file holds.
    let rtDir ← try findRuntime o kernel
      catch e => IO.eprintln s!"error: {e}"; return 2
    let rt := Gen.Runtime.ofFiles (← IO.FS.readFile (rtDir / "t1k.h"))
      (← IO.FS.readFile (rtDir / "gc_portable.c")) (← IO.FS.readFile (rtDir / "gc_c4.c"))
      (← IO.FS.readFile (rtDir / "vm.c"))
    let opts : Gen.EmitOptions :=
      { cPrefix := o.cPrefix, cMain := !o.noMain,
        fileName := if ext == some "c" then out.fileName else none }
    let c ← match Gen.emit p opts rt with
      | .ok c => pure c
      | .error e => IO.eprintln s!"error: compiling: {e}"; return 1
    if let some h := o.header then
      match Gen.emitHeader p opts rt with
      | .ok text => IO.FS.writeFile h text
      | .error e => IO.eprintln s!"error: compiling: {e}"; return 1
    if ext == some "c" then
      IO.FS.writeFile out c
      return 0
    return ← buildC o c (ext == some "o") out
    return 0

def main (args : List String) : IO UInt32 := do
  match parseArgs args {} with
  | .error e => IO.eprintln e; usage
  | .ok o =>
    let cov : CoverageRef ← IO.mkRef none
    if let some d ← IO.getEnv "T1K_COVERAGE" then cov.set (some { dir := d })
    let status ← run o cov
    if let some c ← cov.get then writeCoverage c
    return status
