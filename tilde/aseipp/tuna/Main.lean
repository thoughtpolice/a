-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import Tuna.Driver

/-! The `tuna` program: `Tuna.Driver.exec` says what to print and the exit
code; this prints it. -/

def main (args : List String) : IO UInt32 := do
  let r := Tuna.Driver.exec args
  IO.print r.out
  IO.eprint r.err
  return r.code
