-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

/-!
# t1k

    t1k ...
-/

def usage : IO UInt32 := do
  IO.eprintln "usage: t1k ..."
  return 2

def main : List String → IO UInt32
  | _ => usage
