-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import Tuna.Driver

/-! The `tuna` program: `Tuna.Driver.exec` says what to print and the exit
code; this reads the design and stimulus files it names and prints it. -/

/-- The contents of the file `path`, or why it could not be read. -/
def readFile (path : String) : IO (Except String String) := do
  try return .ok (← IO.FS.readFile path)
  catch e => return .error (toString e)

/-- The files among the arguments: the one after `--stimulus`, whatever its
name, and every argument that ends in `.tuna`, or that names an existing
file and no example, with its contents or why they could not be read. -/
def readFiles : List String → IO Tuna.Driver.Files
  | [] => return []
  | "--stimulus" :: f :: rest => do return (f, ← readFile f) :: (← readFiles rest)
  | a :: rest => do
    let isFile := Tuna.Driver.isDesignFile a ||
      ((Tuna.Examples.find a).isNone && !a.startsWith "-" && (← System.FilePath.pathExists ⟨a⟩))
    let files ← readFiles rest
    if isFile then return (a, ← readFile a) :: files else return files

def main (args : List String) : IO UInt32 := do
  let r := Tuna.Driver.exec args (← readFiles args)
  IO.print r.out
  IO.eprint r.err
  return r.code
