-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.Oraat
public import Tuna.Examples
-- Lets `#guard` run both semantics on the examples while this module elaborates.
meta import Tuna.Proofs.Oraat
meta import Tuna.Examples

/-!
# One rule at a time

`Design.oraat` on the examples of Kôika §2-§4 and on the designs with
memories, inputs, outputs and resets: each instance is the theorem
applied, its hypotheses discharged by `decide`, and the `#guard`s compute
both sides on a concrete state, the kernel run of the tick's events and the
tick itself, and the events the tick stands for.
-/

-- Exposed so that the code generator sees the designs defined here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples

/-! ## Helpers -/

-- Outcomes are compared as values.
deriving instance BEq for Except

/-- The registers and the first sixteen entries of every memory of a state
of a module tree, by dotted path, as numbers. -/
def regValues (O : Oracle) : {I : Interface} → (M : Module I) → M.State O → List (String × Nat)
  | _, .reg r, s => [("", (s : r.ty.denote).toNat)]
  | _, .mem m, s =>
    (List.range (min (2 ^ m.addr) 16)).map fun i =>
      (s!"[{i}]", ((s : m.Contents) (BitVec.ofNat m.addr i)).toNat)
  | _, .extern _ _, _ => []
  | _, @Module.node S _ children, s =>
    (List.finRange S.length).flatMap fun j =>
      (regValues O (children j) (s j)).map fun (p, v) =>
        (if p.isEmpty then S[j].1 else if p.startsWith "[" then S[j].1 ++ p
         else S[j].1 ++ "." ++ p, v)

/-- The oracle for designs without externs. -/
abbrev O₀ : Oracle := .empty

/-- Both sides of the theorem on a state, as registers: the kernel run of
the tick's events from `s`, and the state the tick commits. -/
def bothSides (D : Design) (c : String) (env : TickEnv D.iface) (s : D.State O₀)
    (resets : String → Bool := fun _ => false) :
    Except Failure (List (String × Nat)) × List (String × Nat) :=
  ((D.run .fjfj O₀ (D.tickEvents .fjfj O₀ c env s resets) s).map (regValues O₀ D.top),
    regValues O₀ D.top (D.tick .fjfj O₀ c env s resets).1)

/-- A step, printed. -/
def describe {D : Design} : TickStep D.iface → String
  | .fire name => s!"fire {name}"
  | .action m arg => s!"action {D.iface.actions[m].name}({arg.toNat})"
  | .value m arg r => s!"value {D.iface.values[m].name}({arg.toNat}) = {r.toNat}"
  | .reset rs => s!"reset {rs}"

/-- The steps a tick stands for, printed. -/
def steps (D : Design) (c : String) (env : TickEnv D.iface) (s : D.State O₀)
    (resets : String → Bool := fun _ => false) : List String :=
  (D.tickSteps .fjfj O₀ c env s resets).map describe

/-- No reset asserted satisfies the reset hypothesis of the theorem. -/
theorem noResets (D : Design) (c : String) :
    ∀ d ∈ D.resets, (fun _ => false : String → Bool) d.name = true → d.clock = c :=
  fun _ _ h => by simp at h

/-! ## Kôika §4: `oraat`

"The same result can be obtained by running one rule per cycle, in the
order specified by the scheduler": for every state, environment, mode and
oracle. -/

theorem oraat_oraat (mode : Mode) (O : Oracle) (env : TickEnv oraat.design.iface)
    (R : oraat.design.State O) :
    oraat.design.run mode O (oraat.design.tickEvents mode O "clk" env R) R =
      .ok (oraat.design.tick mode O "clk" env R).1 :=
  Design.oraat_run mode O oraat.design (by decide) (by decide) (by decide) (by decide)
    (noResets _ _) env R

/-- `x` of `oraat`. -/
def oraatX : Fin oraat.scope.length := ⟨0, by decide⟩

/-- `oraat` with `x = 5`. -/
def oraat5 : oraat.design.State O₀ := updateAt (oraat.design.init O₀) oraatX 5#8

#guard steps oraat.design "clk" (.silent _) oraat5 == ["fire incr", "fire copy", "fire decr"]
#guard bothSides oraat.design "clk" (.silent _) oraat5 ==
  (.ok [("x", 5), ("y", 6)], [("x", 5), ("y", 6)])

/-! ## Kôika §2.3: `collatzEhr`

From 6 both rules fire; from 7 only `multiply` writes, but `divide`, which
writes nothing, still fires, and so is an event. -/

theorem oraat_collatzEhr (mode : Mode) (O : Oracle) (env : TickEnv collatzEhr.design.iface)
    (R : collatzEhr.design.State O) :
    collatzEhr.design.run mode O (collatzEhr.design.tickEvents mode O "clk" env R) R =
      .ok (collatzEhr.design.tick mode O "clk" env R).1 :=
  Design.oraat_run mode O collatzEhr.design (by decide) (by decide) (by decide) (by decide)
    (noResets _ _) env R

/-- `r` of `collatzEhr`. -/
def ehrR : Fin collatzEhr.scope.length := ⟨0, by decide⟩

/-- `collatzEhr` holding `v`. -/
def ehrFrom (v : BitVec 8) : collatzEhr.design.State O₀ :=
  updateAt (collatzEhr.design.init O₀) ehrR v

#guard steps collatzEhr.design "clk" (.silent _) (ehrFrom 6) == ["fire divide", "fire multiply"]
#guard bothSides collatzEhr.design "clk" (.silent _) (ehrFrom 6) == (.ok [("r", 10)], [("r", 10)])
#guard bothSides collatzEhr.design "clk" (.silent _) (ehrFrom 7) == (.ok [("r", 22)], [("r", 22)])
#guard bothSides collatzEhr.design "clk" (.silent _) (ehrFrom 8) == (.ok [("r", 4)], [("r", 4)])

/-! ## Forwarding through port 1: `fwd` -/

theorem oraat_fwd (mode : Mode) (O : Oracle) (env : TickEnv fwd.design.iface)
    (R : fwd.design.State O) :
    fwd.design.run mode O (fwd.design.tickEvents mode O "clk" env R) R =
      .ok (fwd.design.tick mode O "clk" env R).1 :=
  Design.oraat_run mode O fwd.design (by decide) (by decide) (by decide) (by decide)
    (noResets _ _) env R

/-- `r` of `fwd`. -/
def fwdR : Fin fwd.scope.length := ⟨0, by decide⟩

/-- `fwd` with `r` holding `v`. -/
def fwdFrom (v : BitVec 3) : fwd.design.State O₀ := updateAt (fwd.design.init O₀) fwdR v

#guard steps fwd.design "clk" (.silent _) (fwdFrom 3) == ["fire inc_r", "fire check_r"]
#guard bothSides fwd.design "clk" (.silent _) (fwdFrom 3) ==
  (.ok [("r", 4), ("s", 4)], [("r", 4), ("s", 4)])
#guard bothSides fwd.design "clk" (.silent _) (fwdFrom 5) ==
  (.ok [("r", 5), ("s", 0)], [("r", 5), ("s", 0)])

/-! ## A memory: `memFwd`

`readSame` sees `writer`'s port-0 write forwarded through port 1 within the
cycle, which in the kernel is a read after the write. -/

theorem oraat_memFwd (mode : Mode) (O : Oracle) (env : TickEnv memFwd.design.iface)
    (R : memFwd.design.State O) :
    memFwd.design.run mode O (memFwd.design.tickEvents mode O "clk" env R) R =
      .ok (memFwd.design.tick mode O "clk" env R).1 :=
  Design.oraat_run mode O memFwd.design (by decide) (by decide) (by decide) (by decide)
    (noResets _ _) env R

#guard steps memFwd.design "clk" (.silent _) (memFwd.design.init O₀) ==
  ["fire writer", "fire readSame", "fire readOther"]
#guard (bothSides memFwd.design "clk" (.silent _) (memFwd.design.init O₀)).1 ==
  .ok (bothSides memFwd.design "clk" (.silent _) (memFwd.design.init O₀)).2
#guard ((bothSides memFwd.design "clk" (.silent _) (memFwd.design.init O₀)).2.drop 4) ==
  [("x", 0x2a), ("y", 0x2a), ("z", 0xa1)]

/-! ## Inputs and outputs: `io`

The environment's input `put` is an action event at its place in the
schedule, and its output `get` returns in the kernel, after the events
before it, what it returns in the tick. -/

theorem oraat_io (mode : Mode) (O : Oracle) (env : TickEnv io.design.iface)
    (R : io.design.State O) :
    io.design.run mode O (io.design.tickEvents mode O "clk" env R) R =
      .ok (io.design.tick mode O "clk" env R).1 :=
  Design.oraat_run mode O io.design (by decide) (by decide) (by decide) (by decide)
    (noResets _ _) env R

/-- `get`, the output of `io`. -/
def get : Fin io.design.iface.values.length := ⟨0, by decide⟩

/-- `put`, the input of `io`. -/
def put : Fin io.design.iface.actions.length := ⟨0, by decide⟩

theorem oraat_io_get (mode : Mode) (O : Oracle) (env : TickEnv io.design.iface)
    (R : io.design.State O) {v : io.design.iface.values[get].ret.denote}
    (h : (io.design.tick mode O "clk" env R).2.out.values get = some (.ok v)) :
    ∃ pre post s,
      io.design.tickSteps mode O "clk" env R = pre ++ .value get (env.values get) v :: post ∧
      io.design.run mode O (pre.filterMap io.design.stepEvent) R = .ok s ∧
      io.design.callValue mode O get (env.values get) s = .ok v :=
  Design.oraat_value mode O io.design (by decide) (by decide) (by decide) (by decide)
    (noResets _ _) env R h

/-- The environment driving `put` with `v`, if any. -/
def ioEnv (v : Option (BitVec 8)) : TickEnv io.design.iface :=
  { TickEnv.silent _ with actions := updateAt (TickEnv.silent _).actions put v }

#guard steps io.design "clk" (ioEnv (some 5)) (io.design.init O₀) ==
  ["action put(5)", "value get(0) = 5", "fire bump"]
#guard bothSides io.design "clk" (ioEnv (some 5)) (io.design.init O₀) ==
  (.ok [("v", 6)], [("v", 6)])
#guard steps io.design "clk" (ioEnv none) (io.design.init O₀) == ["value get(0) = 0", "fire bump"]

-- The read, replayed: the kernel's `get` after the events before it.
#guard ((io.design.run .fjfj O₀ [.action put 5] (io.design.init O₀)).bind
    (io.design.callValue .fjfj O₀ get 0)).map BitVec.toNat == .ok 5

/-! ## Resets: `twoClocks`

A tick of `clkA` with `rstA` asserted: the reset is the last event. `rstB`
is a reset of the other clock, so it may not be asserted in this tick. -/

theorem oraat_twoClocks (mode : Mode) (O : Oracle) (env : TickEnv twoClocks.design.iface)
    (R : twoClocks.design.State O) :
    twoClocks.design.run mode O
        (twoClocks.design.tickEvents mode O "clkA" env R (· == "rstA")) R =
      .ok (twoClocks.design.tick mode O "clkA" env R (· == "rstA")).1 :=
  Design.oraat_run mode O twoClocks.design (by decide) (by decide) (by decide) (by decide)
    (by decide) env R

/-- `twoClocks` after three ticks of `clkA`: `a` is 3. -/
def threeA : twoClocks.design.State O₀ :=
  (twoClocks.design.runCycles .fjfj O₀ (List.replicate 3 (.silent "clkA"))
    (twoClocks.design.init O₀)).1

#guard steps twoClocks.design "clkA" (.silent _) threeA (· == "rstA") ==
  ["fire countA", "reset rstA"]
#guard bothSides twoClocks.design "clkA" (.silent _) threeA (· == "rstA") ==
  (.ok [("a", 0), ("s1", 0), ("s2", 0)], [("a", 0), ("s1", 0), ("s2", 0)])
#guard bothSides twoClocks.design "clkA" (.silent _) threeA ==
  (.ok [("a", 4), ("s1", 0), ("s2", 0)], [("a", 4), ("s1", 0), ("s2", 0)])

/-! ## The fired rules are the tick's

The rules the steps fire are the ones the tick reports as fired, in
order. -/

example (mode : Mode) (O : Oracle) (env : TickEnv oraat.design.iface) (R : oraat.design.State O) :
    (oraat.design.tickSteps mode O "clk" env R).filterMap TickStep.rule? =
      (oraat.design.tick mode O "clk" env R).2.fired.fired :=
  Design.tickSteps_fired mode O oraat.design (by decide) "clk" env R _

end
