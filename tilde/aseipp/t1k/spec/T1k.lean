-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Analysis.Domain
import T1k.Analysis.Flow
import T1k.Arith
import T1k.Code
import T1k.Collect
import T1k.Dispatch
import T1k.Dump
import T1k.Gen.Asm
import T1k.Gen.Emit
import T1k.Gen.Image
import T1k.Gen.Layout
import T1k.Gen.Opt
import T1k.Gen.Reg
import T1k.Gen.Select
import T1k.Heap
import T1k.Interp
import T1k.Kernel
import T1k.Lexer
import T1k.Literal
import T1k.Machine
import T1k.Name
import T1k.Semantics.Basic
import T1k.Semantics.Core
import T1k.Types
import T1k.Value

/-!
# T1K

An implementation of T1, Thomas Pornin's language for small embedded
systems. See `docs/design.md` for the architecture and `docs/t1-review.md`
for the language it starts from.
-/
