-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.IR.Types
public import Tuna.IR.Prims
public import Tuna.IR.Syntax
public import Tuna.Semantics.State
public import Tuna.Semantics.ForceState
public import Tuna.Semantics.Kernel
public import Tuna.Semantics.Cycle
public import Tuna.Semantics.Force
public import Tuna.Semantics.Refinement
public import Tuna.Semantics.Spec
public import Tuna.Semantics.Equiv
public import Tuna.Check.WellFormed
public import Tuna.Check.Lint
public import Tuna.Flat.Basic
public import Tuna.Flat.Flatten
public import Tuna.Opt.Basic
public import Tuna.Opt.Assume
public import Tuna.Opt.Lift
public import Tuna.Opt.Local
public import Tuna.Opt.Schedule
public import Tuna.Circuit.Basic
public import Tuna.Circuit.Compile
public import Tuna.Backend.Netlist
public import Tuna.Backend.Expr
public import Tuna.Backend.Verilog
public import Tuna.Backend.Cpp
public import Tuna.Backend.Testbench
public import Tuna.Concrete.Surface
public import Tuna.Concrete.Parse
public import Tuna.Concrete.MemFile
public import Tuna.Concrete.Elab
public import Tuna.Concrete.Pretty
public import Tuna.Externs
public import Tuna.Stimulus
public import Tuna.Proofs.IR
public import Tuna.Proofs.Semantics
public import Tuna.Proofs.WellFormed
public import Tuna.Proofs.Flat
public import Tuna.Proofs.Circuit
public import Tuna.Proofs.Externs
public import Tuna.Proofs.Refinement
public import Tuna.Proofs.Spec
public import Tuna.Proofs.Oraat
public import Tuna.Proofs.FlattenCycle
public import Tuna.Proofs.FlattenKernel
public import Tuna.Proofs.Flatten
public import Tuna.Proofs.OraatTree
public import Tuna.Proofs.Certificate
public import Tuna.Proofs.Compile
public import Tuna.Proofs.Netlist
public import Tuna.Proofs.NetlistRules
public import Tuna.Proofs.NetlistBuild
public import Tuna.Proofs.NetlistWF
public import Tuna.Proofs.NetlistExpr
public import Tuna.Proofs.NetlistDerived
public import Tuna.Proofs.NetlistReady
public import Tuna.Proofs.NetlistNames
public import Tuna.Proofs.Certify
public import Tuna.Proofs.Equiv
public import Tuna.Proofs.KernelEquiv
public import Tuna.Proofs.Schedule
public import Tuna.Proofs.Reads
public import Tuna.Proofs.Reorder
public import Tuna.Proofs.Assume
public import Tuna.Proofs.Lift
public import Tuna.Proofs.Guard
public import Tuna.Proofs.Scheduler
public import Tuna.Theorems

/-!
# Tuna

Tuna is the core intermediate representation of a Kôika-style language for
rule-based hardware: registers and memories with ports, rules that fire
atomically, and modules that call each other's methods. A front end
compiles a richer surface language to it, backends compile it to RTL and
to simulators, and this Lean development defines its semantics and proves
things about it: that flattening a design (`Tuna.Flat.Flatten`) preserves
both semantics (`Tuna.Proofs.Flatten`), and that the compiler to circuits
(`Tuna.Circuit.Compile`) implements the cycle semantics
(`Tuna.Proofs.Compile`); `Tuna.Theorems` lists every theorem, and those
still to prove. `notes/design.md` is the specification the code follows.

The modules, in import order:

- `Tuna.IR`: the intermediate representation, its types and values
  (`Types`), primitive operators (`Prims`) and syntax (`Syntax`).
- `Tuna.Semantics`: states (`State`), the kernel, one rule at a time
  (`Kernel`), the cycle semantics (`Cycle`) and the forced tick its
  compiled code runs (`Force`), what refinement is (`Refinement`), and
  relational specifications (`Spec`).
- `Tuna.Check`: well-formedness (`WellFormed`) and lints (`Lint`).
- `Tuna.Flat`: flat modules and their leaves (`Basic`), and flattening
  (`Flatten`).
- `Tuna.Circuit`: circuits (`Basic`) and the compiler to them (`Compile`).
- `Tuna.Backend`: SystemVerilog (`Verilog`), the C++ simulator (`Cpp`) and
  the Verilator testbench (`Testbench`).
- `Tuna.Concrete`: the concrete syntax, its surface syntax (`Surface`),
  parser (`Parse`), elaborator (`Elab`) and printer (`Pretty`).
- `Tuna.Externs`, the library of externs that designs bind by name, each
  with a Lean specification and a C++ provider for the simulator, and
  `Tuna.Stimulus`, the stimulus files of `tuna run`.
- `Tuna.Proofs`: the theorems, and the lemmas about the definitions of
  each code module above, which no code module imports.
- `Tuna.Theorems`: the index of the theorems.

The examples (`Tuna.Examples`) and the `tuna` program (`Tuna.Driver`) are
libraries of their own.
-/
