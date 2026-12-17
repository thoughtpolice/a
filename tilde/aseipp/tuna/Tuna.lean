-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Types
public import Tuna.Prims
public import Tuna.Syntax
public import Tuna.State
public import Tuna.Externs
public import Tuna.Kernel
public import Tuna.Cycle
public import Tuna.WellFormed
public import Tuna.Lint
public import Tuna.Pretty
public import Tuna.Surface
public import Tuna.Parse
public import Tuna.Elab
public import Tuna.Stimulus
public import Tuna.Flat
public import Tuna.Circuit
public import Tuna.Compile
public import Tuna.Verilog
public import Tuna.Cpp
public import Tuna.Testbench
public import Tuna.Flatten
public import Tuna.Proofs.Oraat
public import Tuna.Proofs.Refinement
public import Tuna.Spec
public import Tuna.Proofs.Spec
public import Tuna.Proofs.Flatten
public import Tuna.Proofs.OraatTree
public import Tuna.Proofs.Compile
public import Tuna.Theorems

/-!
# Tuna

Tuna is the core intermediate representation of a Kôika-style language for
rule-based hardware: registers and memories with ports, rules that fire
atomically, and modules that call each other's methods. A front end compiles a richer
surface language to it, backends compile it to RTL and to simulators, and
this Lean development defines its semantics and proves things about it:
that flattening a design (`Tuna.Flatten`) preserves both semantics
(`Tuna.Proofs.Flatten`), and that the compiler to circuits
(`Tuna.Compile`) implements the cycle semantics (`Tuna.Proofs.Compile`);
`Tuna.Theorems` lists every theorem, and those still to prove.
`Tuna.Externs` is the library of externs that designs bind by name, each
with a Lean specification and a C++ provider for the simulator.
`notes/design.md` is the specification the code follows.
-/
