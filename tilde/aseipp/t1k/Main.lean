-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k

/-!
# t1k

    t1k [--kernel FILE] [--int-bits N] [--no-heap] [--analyze NAME]... FILE...

Interprets the kernel, then each file in turn. The kernel is `--kernel`,
else `$T1K_KERNEL`, else `kern.t1` beside the executable or in
`../share/t1k/` from it. Then, for each `--analyze NAME`, runs the flow
analysis from the function NAME (qualified with `def` if it has no
namespace), as compiling it would, for a target with a heap unless
`--no-heap`.

This is the only place with effects: the machine itself is a pure function,
and this loop runs it, a batch of steps at a time, printing its output in
between.
-/

open T1k

structure Options where
  kernel : Option System.FilePath := none
  intBits : Nat := 32
  heap : Bool := true
  analyze : List String := []
  files : List System.FilePath := []

def usage : IO UInt32 := do
  IO.eprintln "usage: t1k [--kernel FILE] [--int-bits N] [--no-heap] [--analyze NAME]... FILE..."
  return 2

def parseArgs : List String → Options → Except String Options
  | [], o => .ok { o with files := o.files.reverse, analyze := o.analyze.reverse }
  | "--kernel" :: f :: rest, o => parseArgs rest { o with kernel := some f }
  | "--no-heap" :: rest, o => parseArgs rest { o with heap := false }
  | "--analyze" :: n :: rest, o => parseArgs rest { o with analyze := n :: o.analyze }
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
    if m.halted then return .ok m else drive m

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
    let some m := (Machine.boot { intBits := o.intBits, heap := o.heap }).toOption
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
    return 0
