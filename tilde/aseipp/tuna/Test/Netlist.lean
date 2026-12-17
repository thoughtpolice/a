-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.NetlistBuild
public import Tuna.Examples
public import Test.Common
-- Lets `#guard` evaluate the netlist while this module elaborates.
meta import Tuna.Proofs.NetlistBuild
meta import Tuna.Examples
meta import Test.Common

/-!
# The netlist of the SystemVerilog emitter

The theorems of `Tuna.Proofs.NetlistBuild` (`Built.step_of_extending`,
`Built.outputs_of_extending`, `Built.fired_of_extending`: a netlist that
extends `build`'s, as the one the emitter prints does, computes what the
circuits do), checked on `build`'s instances: for every example design of
the registry that compiles, and for every one flattened, a dozen ticks
from its initial state, cycling through its clocks, with the environment
silent or calling every input with `0`, and every reset asserted at every
fifth tick. At each tick, from the state the cycle semantics reached,
the netlist's next state (`Built.step`, by the values of its nodes,
`Netlist.values`) is the circuits' (`Compiled.step`), and so are what the
environment sees (`Built.outputs`) and the rules' `fire` nodes
(`Built.fired`). Then the `fire` nodes of the state machine of
`Test/Compile.lean`, which the static certificate decouples, tick by
tick.
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples Tuna.Test Tuna.Verilog

/-! ## The check -/

/-- What is compared of two states of a design: its registers and memory
entries, and the printed state, which also shows the externs' states. -/
def stateKey (O : Oracle) (D : Design) (s : D.State O) : List (String × Nat) × String :=
  (regValues O D.top s, toString (D.formatState O s))

/-- Whether two observations of a tick agree. -/
def Tuna.TickObs.agree {I : Interface} (a b : TickObs I) : Bool :=
  ((List.finRange I.values.length).all fun m => a.values m == b.values m) &&
    (List.finRange I.actions.length).all fun m => a.actions m == b.actions m

/-- The environment that calls every input with `0`. -/
def busy (I : Interface) : TickEnv I := ⟨fun _ => 0, fun _ => some 0⟩

/-- Tick `n` of a run: a clock of the design's in turn, the environment
silent or busy in turn, and every reset asserted at every fifth tick. -/
def event (D : Design) (n : Nat) : String × TickEnv D.iface × (String → Bool) :=
  (D.clocks[n % D.clocks.length]?.getD "clk", if n % 2 = 0 then .silent _ else busy _,
    fun _ => n % 5 == 4)

/-- Whether the netlist `B` of `C` and the circuits agree on a tick of `c`
from `R`: the state after it, what the environment sees and the rules'
`fire` nodes. -/
def tickAgrees (O : Oracle) {D : Design} (C : Compiled D) (B : Built) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) : Bool :=
  stateKey O D (B.step C O c env resets R) == stateKey O D (C.step O c env resets R) &&
    (B.outputs C O c env resets R).agree (C.outputs O c env resets R) &&
    B.fired C O c env resets R == C.fired O c env resets R

/-- Whether the design compiles and its netlist agrees with its circuits
at each of `n` ticks (`event`) from its initial state, each from the state
the cycle semantics reached. -/
def agrees (O : Oracle) (D : Design) (n : Nat := 12) : Bool :=
  match D.compile with
  | some C => go C (build D C) 0 n (D.init O)
  | none => false
where
  /-- Ticks `k` to `k + left - 1` from `R`. -/
  go (C : Compiled D) (B : Built) (k : Nat) : Nat → D.State O → Bool
    | 0, _ => true
    | left + 1, R =>
      let (c, env, resets) := event D k
      tickAgrees O C B c env resets R && go C B (k + 1) left (D.tick .fjfj O c env R resets).1

/-! ## The examples -/

-- Every example compiles but the three whose top module has a module
-- child, so the checks below cover nineteen designs as they are.
#guard (all.filter (·.design.compile.isSome)).length == 19

-- Every registered example that compiles, under its own oracle.
#guard all.all fun e => e.design.compile.isNone || agrees e.oracle e.design

-- Every example, flattened.
#guard all.all fun e => agrees e.oracle e.design.flatten

/-! ## The state machine's `fire` nodes

The state machine of `Test/Compile.lean`: `tick`, a counter, then one
rule per state, `s0`, `s1`, `s2`, each guarded by the state, and `stall`,
which fires only when none of them does. -/

namespace fsm

/-- The state, from 0 to 3. -/
def state : Reg := .mk' (.bits 2) 0

/-- What the rules compute. -/
def out : Reg := .mk' (.bits 8) 1

/-- A free-running counter. -/
def count : Reg := .mk' (.bits 8) 0

/-- `state`, `out`, `count`. -/
def scope : Scope := [("state", state.iface), ("out", out.iface), ("count", count.iface)]

/-- `rule name when state.rd1 == c = out.wr0(f(out.rd0)); state.wr1(next)`. -/
def step (name : String) (c : BitVec 2) (f : Action scope [] (.bits 8) → Action scope [] (.bits 8))
    (next : Action scope [] (.bits 2)) : Rule scope :=
  ⟨name, "clk",
    .ite (.binop .eq (.rd .p1 0) (.const c)) (.seq (.wr .p0 1 (f (.rd .p0 1))) (.wr .p1 0 next))
      .abort⟩

/-- `count.wr0(count.rd0 + 1)` -/
def tick : Rule scope := ⟨"tick", "clk", .wr .p0 2 (.binop .add (.rd .p0 2) (.const 1))⟩

/-- `out + 3`, to state 1. -/
def s0 : Rule scope := step "s0" 0 (.binop .add · (.const 3)) (.const 1)

/-- `out << 1`, to state 2. -/
def s1 : Rule scope := step "s1" 1 (.binop .shl · (.const (1#8))) (.const 2)

/-- `out ^ 0x5a`, to state 3 if bit 2 of `out ^ 0x5a` is set, else to 0. -/
def s2 : Rule scope :=
  step "s2" 2 (.binop .xor · (.const 0x5a))
    (.ite (.binop .eq (.unop (.slice 2 1) (.binop .xor (.rd .p0 1) (.const 0x5a))) (.const 1))
      (.const 3) (.const 0))

/-- `out.wr0(count.rd1); state.wr1(0)` -/
def stall : Rule scope := ⟨"stall", "clk", .seq (.wr .p0 1 (.rd .p1 2)) (.wr .p1 0 (.const 0))⟩

/-- The rules in schedule order. -/
def rules : List (Rule scope) := [tick, s0, s1, s2, stall]

/-- The state machine. -/
def design : Design where
  name := "fsm"
  iface := .onClocks ["clk"]
  top :=
    .node' (.noMethods rules (Body.singleClock "clk" ((List.finRange rules.length).map .rule)))
      (.cons "state" (.reg state) (.cons "out" (.reg out) (.cons "count" (.reg count) .nil)))

/-- The netlist's `fire` nodes in the first `n` ticks from the initial
state, each from the state the cycle semantics reached. -/
def fired (n : Nat) : List (List (String × Bool)) :=
  match design.compile with
  | some C =>
    let B := build design C
    (List.range n).foldl (fun (acc : List (List (String × Bool)) × design.State O₀) _ =>
      (acc.1 ++ [B.fired C O₀ "clk" (.silent _) (fun _ => false) acc.2],
        (design.tick .fjfj O₀ "clk" (.silent _) acc.2 fun _ => false).1))
      ([], design.init O₀) |>.1
  | none => []

end fsm

#guard agrees O₀ fsm.design

-- Each state's rule in turn, `tick` always, and `stall` never: from
-- `out = 1`, `s0` gives 4, `s1` 8, and `s2` `8 ^ 0x5a`, whose bit 2 is
-- clear, back to state 0.
#guard fsm.fired 4 ==
  [[("tick", true), ("s0", true), ("s1", false), ("s2", false), ("stall", false)],
   [("tick", true), ("s0", false), ("s1", true), ("s2", false), ("stall", false)],
   [("tick", true), ("s0", false), ("s1", false), ("s2", true), ("stall", false)],
   [("tick", true), ("s0", true), ("s1", false), ("s2", false), ("stall", false)]]
