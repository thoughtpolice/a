-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k

/-!
# t1k

    t1k [--kernel FILE] [--target NAME] [--int-bits N] [--no-heap]
        [--analyze NAME]...
        [--compile NAME... -o FILE [--header FILE] [--prefix P] [--main [--heap N]]]
        FILE...

Interprets the kernel, then each file in turn. The kernel is `--kernel`,
else `$T1K_KERNEL`, else `kern.t1` beside the executable or in
`../share/t1k/` from it. Then, for each `--analyze NAME`, runs the flow
analysis from the function NAME (qualified with `def` if it has no
namespace), as compiling it would, for a target with a heap unless
`--no-heap`.

`--compile NAME` makes NAME an entry point of the compiled program, which
is written as C to the `-o` file (`docs/design.md`, section 6.3): functions
`P_start_NAME` and `P_run` for the prefix P (`--prefix`, default `prog`),
and with `--main`, a C `main` that runs the first entry point, with a heap
of `--heap` bytes (default 1 MiB) if the program allocates.
`--header` also writes the declarations a host in another C file needs (the
context type, those functions and the externs). The target
(`p32`, the default: 32-bit pointers; `p64`; `i386`: 32-bit pointers and
64-bit integers aligned to 4 bytes) must match the C compiler's.

This is the only place with effects: the machine itself is a pure function,
and this loop runs it, a batch of steps at a time, printing its output in
between, and reading standard input when the machine waits for input.
-/

open T1k

structure Options where
  kernel : Option System.FilePath := none
  target : Target := {}
  intBits : Nat := 32
  heap : Bool := true
  analyze : List String := []
  compile : List String := []
  output : Option System.FilePath := none
  header : Option System.FilePath := none
  heapSize : Nat := 1048576
  cPrefix : String := "prog"
  cMain : Bool := false
  files : List System.FilePath := []

def usage : IO UInt32 := do
  IO.eprintln "usage: t1k [--kernel FILE] [--target p32|p64|i386] [--int-bits N] [--no-heap]"
  IO.eprintln "           [--analyze NAME]... [--compile NAME... -o FILE [--header FILE]"
  IO.eprintln "           [--prefix P] [--main [--heap N]]] FILE..."
  return 2

def targets : List (String × Target) :=
  [("p32", {}), ("p64", { ptrBytes := 8, ptrAlign := 8 }), ("i386", { align64 := 4 })]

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
  | "--main" :: rest, o => parseArgs rest { o with cMain := true }
  | "--target" :: t :: rest, o =>
    match targets.find? (·.1 == t) with
    | some (_, tg) => parseArgs rest { o with target := tg }
    | none => .error s!"unknown target {t} (p32, p64 or i386)"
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
  for c in [exe.parent.map (· / "kern.t1"), exe.parent.map (· / ".." / "share" / "t1k" / "kern.t1")] do
    if let some p := c then
      if ← p.pathExists then return p
  throw <| IO.userError "cannot find kern.t1: pass --kernel FILE or set T1K_KERNEL"

def flush (m : Machine) : IO Machine := do
  let (out, m) := m.takeOut
  if out.size > 0 then
    let stdout ← IO.getStdout
    stdout.write out
    stdout.flush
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
    let some m := (Machine.boot { o.target with intBits := o.intBits, heap := o.heap }).toOption
      | IO.eprintln "kernel initialization failed"; return 1
    let mut m := m
    for f in kernel :: o.files do
      match ← runFile m f with
      | .ok m' => m := m'
      | .error e => IO.eprintln s!"error: {e}"; return 1
    for n in o.analyze do
      let entry := if Name.isQualified n then n else Name.qualify "def" n
      match Analysis.analyze m entry with
      | .ok r => IO.println s!"{entry}: accepted ({r.functions.size} functions, {r.nodes.size} call nodes)"
      | .error e => IO.eprintln s!"error: analysis of {entry}: {e}"; return 1
    unless o.compile.isEmpty do
      let some out := o.output | IO.eprintln "--compile needs -o FILE"; return 2
      let mut results := #[]
      for n in o.compile do
        let entry := if Name.isQualified n then n else Name.qualify "def" n
        match Analysis.analyze m entry with
        | .ok r => results := results.push (n, r)
        | .error e => IO.eprintln s!"error: analysis of {entry}: {e}"; return 1
      let opts : Gen.EmitOptions :=
        { cPrefix := o.cPrefix, cMain := o.cMain, header := o.header.bind (·.fileName),
          heapSize := o.heapSize }
      match Gen.generate results with
      | .error e => IO.eprintln s!"error: compiling: {e}"; return 1
      | .ok p =>
        match Gen.emit p opts with
        | .error e => IO.eprintln s!"error: compiling: {e}"; return 1
        | .ok c =>
          IO.FS.writeFile out c
          if let some h := o.header then IO.FS.writeFile h (Gen.emitHeader p opts)
    return 0
