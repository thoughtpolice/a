-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Types
public import Tuna.Prims
public import Tuna.Syntax
public import Tuna.State
public import Tuna.Kernel
public import Tuna.Cycle
public import Tuna.WellFormed
public import Tuna.Lint
public import Tuna.Pretty

/-!
# Tuna

Tuna is the core intermediate representation of a Kôika-style language for
rule-based hardware: registers and memories with ports, rules that fire
atomically, and modules that call each other's methods. A front end compiles a richer
surface language to it, backends compile it to RTL and to simulators, and
this Lean development defines its semantics and proves things about it.
`notes/design.md` is the specification the code follows.
-/
