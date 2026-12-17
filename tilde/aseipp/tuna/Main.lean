-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import Tuna.Driver

/-! The `tuna` program: `Tuna.Driver.main` on the examples, which reads
the design and stimulus files the arguments name, and prints what
`Tuna.Driver.exec` says to. -/

def main (args : List String) : IO UInt32 := Tuna.Driver.main args
