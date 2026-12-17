-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Circuit.Compile
public import Tuna.Flat.Flatten
public import Tuna.Proofs.Compile
public import Tuna.Proofs.Certify
public import Tuna.Examples
public import Test.Common
-- Lets `#guard` run the compiler and both semantics while this module
-- elaborates.
meta import Tuna.Circuit.Compile
meta import Tuna.Flat.Flatten
meta import Tuna.Examples
meta import Test.Common

/-!
# The compiler to circuits

The correctness theorem of the compiler, `Compiled.step = Design.tick`
(proved in `Tuna.Proofs.Compile`, and instantiated at the end), checked
on instances: for every example design whose top module is flat,
and for every tick of a run (the runs of `Test/Cycle.lean`, with their
environments and resets), evaluating the compiled circuits from the state
before the tick gives the state the cycle semantics reaches, the outputs
the environment sees (`TickOut.observe`), and the rules that fire and
fail. Also a few designs of `Test/Cycle.lean` that are not in the
registry: externs with action methods, an extern's ports called in and
out of order, an extern sampling resets, the ports of a memory, the
departures from the paper, a module with all its methods in its
schedule; and `resetDomains`, externs on two clocks that the resets of
their own clock reach and those of the other do not, with resets of both
kinds asserted. Then every design flattened (`Design.flatten`), which
always compiles: the examples with sub-modules, and a design two levels
deep. All of that is Kôika's compiler as it was (`Flags.plain`). Then
all of it again with every optimization (`Flags.optimized`: the static
certificate, `Certificate.static`, which leaves out the checks between
conflict-free rules, the one-hot merge and the fold; what the
SystemVerilog backend compiles with by default), and a state machine
whose exclusive rules the certificate decouples: their `fire` wires no
longer read the log of the rules before them, and are smaller.
-/

-- Exposed so that the code generator sees the designs defined here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples Tuna.Test

/-! ## The check -/

/-- What is compared of two states of a design: its registers and memory
entries, and the printed state, which also shows the externs' states. -/
def stateKey (O : Oracle) (D : Design) (s : D.State O) : List (String × Nat) × String :=
  (regValues O D.top s, toString (D.formatState O s))

/-- Whether two observations of a tick agree. -/
def Tuna.TickObs.agree {I : Interface} (a b : TickObs I) : Bool :=
  ((List.finRange I.values.length).all fun m => a.values m == b.values m) &&
    (List.finRange I.actions.length).all fun m => a.actions m == b.actions m

/-- Whether the rules the circuits say fire and fail, in schedule order,
are those of the cycle semantics. -/
def firedAgree (fs : List (String × Bool)) (r : Fired) : Bool :=
  (fs.filter (·.2)).map (·.1) == r.fired && (fs.filter (!·.2)).map (·.1) == r.failed.map (·.1)

/-- A tick of clock `c` of `C` from `R` by the circuits `cc`, evaluated
once (`ClockCircuits.run`) on the state with the tick's levels set and
settled (`Compiled.start`), with the resets it samples
(`Compiled.resetsAt`): the state after it, with the levels it raises and
settled again, what the environment sees of
it, and each rule of the schedule with whether it fires. With
`cc = C.clock c` these are `C.step`, `C.outputs` and `C.fired`
(`circuitTick_eq`), each of which compiles the clock and evaluates its
circuits anew. -/
def circuitTick (O : Oracle) {D : Design} (C : Compiled D) (c : String)
    (cc : ClockCircuits C.flat.S D.iface C.flat.leaves) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) :
    D.State O × TickObs D.iface × List (String × Bool) :=
  let R₁ := C.start O c resets R
  let R' := cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R₁)
  let rs := C.resetsAt O c resets R₁
  let sv := cc.run O R' env rs
  (D.settleAll O (D.setLevels O (D.raisedLevels c resets) (cast (C.state_eq O).symm
      (cast (C.flat.state_eq_leaves O).symm
        (FlatModule.stepFrom O c C.flat.body.binds C.flat.leaves cc.next R' env rs sv.vals)))),
    ⟨sv.values, sv.actions⟩, sv.fired.reverse)

/-- What `FlatModule.outputs` and `FlatModule.fired` give: the stages
evaluated as `circuitTick` evaluates them. -/
theorem outputs_fired_run (O : Oracle) {I : Interface} (F : FlatModule I)
    (cc : ClockCircuits F.S I F.leaves) (env : TickEnv I) (resets : String → Bool)
    (R : F.State O) :
    F.outputs O cc env resets R =
        ⟨(cc.run O (cast (F.state_eq_leaves O) R) env resets).values,
          (cc.run O (cast (F.state_eq_leaves O) R) env resets).actions⟩ ∧
      F.fired O cc env resets R =
        (cc.run O (cast (F.state_eq_leaves O) R) env resets).fired.reverse := by
  cases F
  exact ⟨rfl, rfl⟩

/-- `circuitTick` on the circuits of `C`'s clock is `C.step`, `C.outputs`
and `C.fired`: what `tickAgrees` checks is what they compute. -/
theorem circuitTick_eq (O : Oracle) {D : Design} (C : Compiled D) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    circuitTick O C c (C.clock c) env resets R =
      (C.step O c env resets R, C.outputs O c env resets R, C.fired O c env resets R) := by
  obtain ⟨ho, hf⟩ := outputs_fired_run O C.flat (C.clock c) env
    (C.resetsAt O c resets (C.start O c resets R)) (cast (C.state_eq O) (C.start O c resets R))
  rw [show C.outputs O c env resets R = _ from ho, show C.fired O c env resets R = _ from hf]
  rfl

/-- For a tick of clock `c` from `R`, whose outcome in the cycle semantics
is `tick` (`D.tick .fjfj O c env R resets`): whether the compiled circuits
give its state, its observations and its fired rules. -/
def tickAgrees (O : Oracle) (D : Design) (C : Compiled D) (c : String) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) (tick : D.State O × TickResult D) : Bool :=
  match circuitTick O C c (C.clock c) env resets R with
  | (R', out, fired) =>
    stateKey O D R' == stateKey O D tick.1 && out.agree tick.2.out.observe &&
      firedAgree fired tick.2.fired

/-- For a run of events from `R`, each tick's agreement (`tickAgrees`),
the next tick starting where the cycle semantics left the state. An
asynchronous reset is no tick and checks nothing. -/
def runAgrees (O : Oracle) (D : Design) (C : Compiled D) :
    List (Design.CycleEvent D) → D.State O → List Bool
  | [], _ => []
  | .tick c env resets :: es, R =>
    let tick := D.tick .fjfj O c env R resets
    tickAgrees O D C c env resets R tick :: runAgrees O D C es tick.1
  | .asyncReset rs :: es, R => runAgrees O D C es (D.asyncReset O rs R)

/-- Whether the design compiles under the flags `f` (Kôika's compiler,
`Flags.plain`, unless told otherwise) and its circuits agree
with the cycle semantics at every tick of the run `events` from `R` (the
initial state unless told otherwise). -/
def agrees (O : Oracle) (D : Design) (events : List (Design.CycleEvent D))
    (R : D.State O := D.init O) (f : Flags := .plain) : Bool :=
  match D.compileWith f with
  | some C => (runAgrees O D C events R).all id
  | none => false

/-- `n` ticks of `clk` with no inputs or resets. -/
def silent (D : Design) (n : Nat := 4) : List (Design.CycleEvent D) := List.replicate n .silent

/-! ## Which designs compile

A design compiles when its top module is flat: every example but the four
whose top module has a module child. -/

#guard all.all fun e =>
  e.design.compile.isSome ==
    !["fifoPipe", "fifoPipe2", "fjfjViolation", "resetLevels"].contains e.name
#guard fifoPipe.design.toFlat?.isNone && fifoPipe2.design.toFlat?.isNone &&
  fjfjViolation.design.toFlat?.isNone

/-! ## The examples, four ticks from their initial state -/

#guard agrees O₀ increment.design (silent _)
#guard agrees O₀ swap.design (silent _)
#guard agrees O₀ aborts.design (silent _)
#guard agrees O₀ conditionalAbort.design (silent _)
#guard agrees O₀ collatz.design (silent _)
#guard agrees O₀ collatzEhr.design (silent _)
#guard agrees O₀ fwd.design (silent _)
#guard agrees O₀ blocked.design (silent _)
#guard agrees O₀ parallel.design (silent _)
#guard agrees O₀ oraat.design (silent _)
#guard agrees pipeline.oracle pipeline.design (silent _)
#guard agrees O₀ memSum.design (silent _)
#guard agrees O₀ memFwd.design (silent _)
#guard agrees O₀ memConflict.design (silent _)

-- Every registered flat example under its own oracle, a dozen ticks.
#guard all.all fun e =>
  ["fifoPipe", "fifoPipe2", "fjfjViolation", "resetLevels"].contains e.name ||
    agrees e.oracle e.design (silent _ 12)

/-! ## The states of `Test/Cycle.lean` -/

/-- A state of `D` with register `j` (a position in the top scope) set to
`v`, if it is a register of that width. -/
def withReg (O : Oracle) (D : Design) (R : D.State O) (j : Nat) (v : Nat) : D.State O :=
  match D.compile with
  | none => R
  | some C => cast (C.state_eq O).symm (set C.flat (cast (C.state_eq O) R))
where
  /-- A register's state set to `v`; any other leaf's unchanged. -/
  setLeaf : {J : Interface} → (l : Leaf J) → l.State O → l.State O
    | _, .reg r, _ => (BitVec.ofNat r.ty.width v : r.ty.denote)
    | _, .mem _, s => s
    | _, .extern _ _ _, s => s
    | _, .rst _ _, s => s
    | _, .childless _ _, s => s
  /-- The flat module's state with leaf `j` set. -/
  set : {I : Interface} → (F : FlatModule I) → F.State O → F.State O
    | _, .mk _ leaves, R => fun k => if k.val = j then setLeaf (leaves k) (R k) else R k

-- `collatzEhr` from 6, 7 and 8: both rules, `divide` alone, `multiply`
-- alone.
#guard [6, 7, 8, 9, 12].all fun v =>
  agrees O₀ collatzEhr.design (silent _)
    (withReg O₀ collatzEhr.design (collatzEhr.design.init O₀) 0 v)
-- `fwd` from 3 and 5: forwarding through port 1.
#guard [3, 5, 6].all fun v =>
  agrees O₀ fwd.design (silent _) (withReg O₀ fwd.design (fwd.design.init O₀) 0 v)
-- `conditionalAbort` from every pair of 0 and 1.
#guard [(0, 0), (0, 1), (1, 0), (1, 1)].all fun (r, s) =>
  agrees O₀ conditionalAbort.design (silent _)
    (withReg O₀ conditionalAbort.design
      (withReg O₀ conditionalAbort.design (conditionalAbort.design.init O₀) 0 r) 1 s)
-- `oraat` from 5.
#guard agrees O₀ oraat.design (silent _) (withReg O₀ oraat.design (oraat.design.init O₀) 0 5)
-- `pipeline` without its oracle: every extern call aborts in the
-- semantics, while a circuit reads 0 from a failing extern, so they agree
-- only where no rule reaches an extern: never here. The compiler's
-- correctness assumes total externs.
#guard !agrees O₀ pipeline.design (silent _ 1)

/-! ## Inputs and outputs: `io` -/

/-- `put`, the input of `io`. -/
def put : Fin io.design.iface.actions.length := ⟨0, by decide⟩

/-- The environment driving `put` with `v`, if any. -/
def ioEnv (v : Option (BitVec 8)) : TickEnv io.design.iface :=
  { TickEnv.silent _ with actions := updateAt (TickEnv.silent _).actions put v }

#guard agrees O₀ io.design
  ([some 5, none, some 7, none, none, some 0].map fun v => .tick "clk" (ioEnv v) fun _ => false)

/-! ## Clocks and resets: `twoClocks` -/

/-- Asserts the resets in `rs`. -/
def asserted (rs : List String) : String → Bool := fun r => rs.contains r

#guard agrees O₀ twoClocks.design
  [.silent "clkA", .silent "clkA", .silent "clkB", .silent "clkB", .asyncReset "rstA",
   .tick "clkB" (.silent _) (asserted ["rstA"]), .tick "clkA" (.silent _) (asserted ["rstA"]),
   .asyncReset "rstB"]
#guard agrees O₀ twoClocks.design
  [.silent "clkA", .silent "clkA", .silent "clkB", .tick "clkB" (.silent _) (asserted ["rstB"]),
   .tick "clkA" (.silent _) (asserted ["rstA", "rstB"]), .silent "clkB", .silent "clkA"]
-- A clock the design does not have ticks nothing.
#guard agrees O₀ twoClocks.design [.silent "clkA", .silent "other", .silent "clkB"]

/-! ## Designs of `Test/Cycle.lean` that are not in the registry -/

namespace fwdRd0

/-- `rule check_r = let v = r.rd0 in if even(v) then s.wr0(v)`: `fwd`'s
`check_r` reading through port 0. -/
def check_r : Rule fwd.scope where
  name := "check_r"
  clock := "clk"
  body := .let_ "v" (.rd .p0 0) (.ifThen (isEven (.var .here)) (.wr .p0 1 (.var .here)))

/-- `fwd` with that `check_r`. -/
def design : Design where
  name := "fwdRd0"
  iface := .onClocks ["clk"]
  top := .node' (.noMethods [fwd.inc_r, check_r] (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1]))
    (.cons "r" (.reg fwd.r) (.cons "s" (.reg fwd.s) .nil))

end fwdRd0

#guard [3, 5, 6].all fun v =>
  agrees O₀ fwdRd0.design (silent _) (withReg O₀ fwdRd0.design (fwdRd0.design.init O₀) 0 v)

namespace accum

/-- An accumulator: `peek` reads it and `add` adds to it. -/
def iface : Interface := ⟨["clk"], [], [⟨"peek", .unit, .bits 8, "clk"⟩], [⟨"add", .bits 8, "clk"⟩]⟩

/-- What the accumulator means: a byte, read by `peek` and added to by
`add`, which refuses to add 0. -/
def denot : Denot iface where
  State := BitVec 8
  init := 0
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok s
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface])
  action
    | ⟨0, _⟩, s, v => if v = 0 then .error .abort else .ok (BitVec.add s v)
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface])
  reset _ _ := 0
  tick _ s := s
  format s := repr s

/-- The oracle with the accumulator. -/
def O : Oracle := .ofList [("accum", ⟨iface, denot⟩)]

/-- Where `look` copies the accumulator. -/
def seen : Reg := .mk' (.bits 8) 0

/-- `acc`, `seen`. -/
def scope : Scope := [("acc", iface), ("seen", seen.iface)]

/-- `[add_seen; look; add_one; add_two]`: `add_seen` is
`acc.add(seen.rd0)`, which the extern refuses while `seen` is 0, `look` is
`seen.wr0(acc.peek())`, `add_one` is `acc.add(1)` and `add_two` is
`acc.add(2)`: the first of the three `add`s that the extern accepts takes
effect, and the others abort, and so does `look` after `add_seen`. -/
def body : Body scope :=
  .noMethods
    [⟨"look", "clk", .wr .p0 1 (.call 0 0 .skip)⟩, ⟨"add_seen", "clk", .act 0 0 (.rd .p0 1)⟩,
     ⟨"add_one", "clk", .act 0 0 (.const 1)⟩, ⟨"add_two", "clk", .act 0 0 (.const 2)⟩]
    (Body.singleClock "clk" [.ruleAt 1, .ruleAt 0, .ruleAt 2, .ruleAt 3])

/-- The rules over the accumulator and a register. -/
def design : Design where
  name := "accum"
  iface := .onClocks ["clk"]
  top := .node' body (.cons "acc" (.extern "accum" iface []) (.cons "seen" (.reg seen) .nil))

end accum

#guard agrees accum.O accum.design (silent _ 6)
-- `add_seen` is refused until `look` has copied a nonzero accumulator into
-- `seen`, at the end of the second tick; then it fires, `look`, a value
-- call after its action call, aborts, and so does `add_one`.
#guard match accum.design.compile with
  | some C =>
    let O := accum.O
    let R₂ := (accum.design.runCycles .fjfj O (silent _ 2) (accum.design.init O)).1
    C.fired O "clk" (.silent _) (fun _ => false) (accum.design.init O) ==
        [("add_seen", false), ("look", true), ("add_one", true), ("add_two", false)] &&
      C.fired O "clk" (.silent _) (fun _ => false) R₂ ==
        [("add_seen", true), ("look", false), ("add_one", false), ("add_two", false)]
  | none => false

namespace ports

/-- A byte: `peek` reads it, `add` adds to it, refusing to add 0, and
`double` doubles it, in that order. `add` and `double` do not commute. -/
def iface : Interface :=
  ⟨["clk"], [], [⟨"peek", .unit, .bits 8, "clk"⟩], [⟨"add", .bits 8, "clk"⟩, ⟨"double", .unit, "clk"⟩]⟩

/-- What the byte means; it starts at 3. -/
def denot : Denot iface where
  State := BitVec 8
  init := 3
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok s
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface])
  action
    | ⟨0, _⟩, s, v => if v = 0 then .error .abort else .ok (BitVec.add s v)
    | ⟨1, _⟩, s, _ => .ok (BitVec.add s s)
    | ⟨_ + 2, h⟩, _, _ => absurd h (by simp [iface])
  reset _ s := s
  tick _ s := s
  format s := repr s

/-- The oracle with the byte. -/
def O : Oracle := .ofList [("byte", ⟨iface, denot⟩)]

/-- Where `look` copies the byte. -/
def seen : Reg := .mk' (.bits 8) 0

/-- `x`, `seen`. -/
def scope : Scope := [("x", iface), ("seen", seen.iface)]

/-- `seen.wr0(x.peek())` -/
def look : Rule scope := ⟨"look", "clk", .wr .p0 1 (.call 0 0 .skip)⟩

/-- `x.add(1)` -/
def add : Rule scope := ⟨"add", "clk", .act 0 0 (.const 1)⟩

/-- `x.add(seen.rd0)`, which the byte refuses while `seen` is 0. -/
def addSeen : Rule scope := ⟨"addSeen", "clk", .act 0 0 (.rd .p0 1)⟩

/-- `x.double()` -/
def double : Rule scope := ⟨"double", "clk", .act 0 1 .skip⟩

/-- `x.add(1); seen.wr0(x.peek())`: a value call after an action call in
one rule. -/
def addLook : Rule scope :=
  ⟨"addLook", "clk", .seq (.act 0 0 (.const 1)) (.wr .p0 1 (.call 0 0 .skip))⟩

/-- The rules `rules`, scheduled in order. -/
def design (rules : List (Rule scope)) : Design where
  name := "ports"
  iface := .onClocks ["clk"]
  top :=
    .node' (.noMethods rules (Body.singleClock "clk" ((List.finRange rules.length).map .rule)))
    (.cons "x" (.extern "byte" iface []) (.cons "seen" (.reg seen) .nil))

/-- Schedules over the byte: a value call after an action call of an
earlier rule, before one, after one of the same rule; action calls in
method order and out of it, twice the same method, and all of it. -/
def schedules : List (List (Rule scope)) :=
  [[add, look], [look, add], [addLook], [add, double], [double, add], [add, add],
   [look, add, double], [double, look, add], [addSeen, look, double], [double, addSeen],
   [look, addSeen, add, double], [addLook, double, look]]

/-- Each rule of `rules` with whether its `fire` wire is `1` in the first
tick. -/
def firstFired (rules : List (Rule scope)) : List (String × Bool) :=
  match (design rules).compile with
  | some C => C.fired O "clk" (.silent _) (fun _ => false) ((design rules).init O)
  | none => []

end ports

-- The order of an extern's ports, compiled: every schedule over the byte
-- agrees with the cycle semantics for six ticks.
#guard ports.schedules.all fun rules => agrees ports.O (ports.design rules) (silent _ 6)
-- `add` after `double` does not fire, nor does `look` after `add`; in
-- method order, and with `look` first, they all do.
#guard ports.firstFired [ports.double, ports.add] == [("double", true), ("add", false)]
#guard ports.firstFired [ports.add, ports.look, ports.double] ==
  [("add", true), ("look", false), ("double", true)]
#guard ports.firstFired [ports.look, ports.add, ports.double] ==
  [("look", true), ("add", true), ("double", true)]

namespace resetAcc

-- `accum`'s register.
open accum (seen)

/-- `accum`'s interface, connected to the reset `rst` of `clk`. -/
def iface : Interface := { accum.iface with resets := [⟨"rst", "clk", .sync, .high⟩] }

/-- `acc`, `seen`. -/
def scope : Scope := [("acc", iface), ("seen", seen.iface)]

/-- The accumulator, from 0; any reset it is presented sets it to 16. -/
def denot : Denot iface where
  State := BitVec 8
  init := 0
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok s
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface, accum.iface])
  action
    | ⟨0, _⟩, s, v => .ok (BitVec.add s v)
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface, accum.iface])
  reset _ _ := 16
  tick _ s := s
  format s := repr s

/-- The oracle with the accumulator. -/
def O : Oracle := .ofList [("accum", ⟨iface, denot⟩)]

/-- `[look; add_one]` on `clk`. -/
def body : Body scope :=
  .noMethodsOn ["clk", "clk2"] [⟨"rst", "clk", .sync, .high⟩, ⟨"rst2", "clk2", .sync, .high⟩]
    [⟨"look", "clk", .wr .p0 1 (.call 0 0 .skip)⟩, ⟨"add_one", "clk", .act 0 0 (.const 1)⟩]
    (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1])

/-- The rules over the accumulator and a register, with the synchronous
resets `rst` on `clk` and `rst2` on `clk2`. -/
def design : Design where
  name := "resetAcc"
  iface := .onClocks ["clk", "clk2"] [⟨"rst", "clk", .sync, .high⟩, ⟨"rst2", "clk2", .sync, .high⟩]
  top := .node' body (.cons "acc" (.extern "accum" iface []) (.cons "seen" (.reg seen) .nil))

end resetAcc

-- An extern sampling resets: the circuits apply the asserted resets of the
-- tick's clock that the extern is connected to after the calls, as the
-- commit does, and no others.
#guard agrees resetAcc.O resetAcc.design
  [.silent "clk", .tick "clk" (.silent _) (asserted ["rst"]),
   .tick "clk" (.silent _) (asserted ["rst2"]), .tick "clk2" (.silent _) (asserted ["rst"]),
   .silent "clk", .tick "clk2" (.silent _) (asserted ["rst2"]), .asyncReset "rst",
   .tick "clk" (.silent _) (asserted ["rst", "rst2"]), .silent "clk"]
-- The circuits' tick resets the extern by its reset ports: `rst` puts the
-- accumulator back to 16 after `add_one`, and `rst2`, which it is not
-- connected to, does nothing to it.
#guard match resetAcc.design.compile with
  | some C =>
    let R := resetAcc.design.init resetAcc.O
    let acc (rs : List String) : String :=
      toString (resetAcc.design.formatState resetAcc.O
        (C.step resetAcc.O "clk" (.silent _) (asserted rs) R))
    acc ["rst"] == "{ acc := 0x10#8, seen := 0x00#8 }" &&
      acc ["rst2"] == "{ acc := 0x01#8, seen := 0x00#8 }" &&
      acc [] == "{ acc := 0x01#8, seen := 0x00#8 }"
  | none => false

-- Externs on two clocks, each with a synchronous and an asynchronous
-- reset (`resetDomains`): at a tick, the circuits reset the extern of the
-- tick's clock with the asserted resets of that clock, and the other
-- extern with none, whichever resets are asserted, as the commit does;
-- the asynchronous events between the ticks are the cycle semantics'.
#guard agrees resetDomains.oracle resetDomains.design
  [.silent "clkA", .silent "clkB", .silent "clkA", .silent "clkB",
   .tick "clkA" (.silent _) (asserted ["rstA"]), .silent "clkB",
   .tick "clkB" (.silent _) (asserted ["rstB"]), .silent "clkA",
   .tick "clkA" (.silent _) (asserted ["arstA"]), .tick "clkB" (.silent _) (asserted ["arstB"]),
   .asyncReset "arstA", .silent "clkA", .asyncReset "arstB", .silent "clkB",
   .tick "clkA" (.silent _) (asserted ["rstA", "arstA", "rstB", "arstB"]),
   .tick "clkB" (.silent _) (asserted ["rstA", "arstA", "rstB", "arstB"]),
   .tick "clkA" (.silent _) (asserted ["rstB", "arstB"]),
   .tick "clkB" (.silent _) (asserted ["rstA", "arstA"]), .silent "clkA", .silent "clkB"]
-- The check sees which resets reach an extern: circuits evaluated with
-- every reset a tick asserts, rather than those it samples, reset `accA` at
-- a tick of `clkA` with `rstB` asserted, which reaches nothing in the
-- commit.
#guard match resetDomains.design.compile with
  | some C =>
    let R := resetDomains.design.init resetDomains.oracle
    let warm := (resetDomains.design.runCycles .fjfj resetDomains.oracle
      [.silent "clkA", .silent "clkB"] R).1
    let raw := C.stepCore resetDomains.oracle "clkA" (.silent _) (asserted ["rstB"]) warm
    let sampled := C.step resetDomains.oracle "clkA" (.silent _) (asserted ["rstB"]) warm
    toString (resetDomains.design.formatState resetDomains.oracle sampled) ==
        toString (resetDomains.design.formatState resetDomains.oracle
          (resetDomains.design.tick .fjfj resetDomains.oracle "clkA" (.silent _) warm
            (asserted ["rstB"])).1) &&
      toString (resetDomains.design.formatState resetDomains.oracle raw) !=
        toString (resetDomains.design.formatState resetDomains.oracle sampled)
  | none => false

-- Resets read as values (`resetLevels`, flattened, its sub-module's level
-- a leaf of the top): the circuits read a level as its leaf's state, which
-- the tick sets before its circuits are evaluated and raises after them, at
-- every tick of the run of `stimuli/resetLevels.stim`, under either flags.

/-- The events of `stimuli/resetLevels.stim`. -/
def levelEvents (D : Design) : List (Design.CycleEvent D) :=
  [.silent "clk", .tick "clk" (.silent _) (asserted ["rst"]), .silent "clk",
   .tick "clk" (.silent _) (asserted ["arst"]), .silent "slow",
   .tick "clk" (.silent _) (asserted ["arst"]), .silent "clk", .silent "slow",
   .asyncReset "arst", .silent "slow", .tick "clk" (.silent _) (asserted ["rst", "arst"]),
   .silent "clk", .silent "slow"]

#guard agrees O₀ resetLevels.design.flatten (levelEvents _)
#guard agrees O₀ resetLevels.design.flatten (levelEvents _) (f := .optimized)
-- The circuits do read the levels: those of a tick asserting `rst` give
-- `record` a `1` for `inReset`, and those of one that asserts nothing a
-- `0`, from one state.
#guard match resetLevels.design.flatten.compile with
  | some C =>
    let D := resetLevels.design.flatten
    let R := D.init O₀
    let inReset (rs : List String) : Option Nat :=
      (regValues O₀ D.top (C.step O₀ "clk" (.silent _) (asserted rs) R)).lookup "inReset"
    inReset ["rst"] == some 1 && inReset [] == some 0
  | none => false

namespace memPorts

/-- Four bytes, all zero. -/
def rf : Mem := .mk' 2 8 0

/-- Where reads are copied. -/
def t : Reg := .mk' (.bits 8) 0

/-- `rf`, `t`. -/
def scope : Scope := [("rf", rf.iface), ("t", t.iface)]

/-- `rf.wr0(0, 1)` -/
def w0 : Rule scope := ⟨"w0", "clk", .memWr .p0 0 (.const 0) (.const 1)⟩

/-- `rf.wr1(0, 2)`: the address `w0` writes. -/
def w1Same : Rule scope := ⟨"w1Same", "clk", .memWr .p1 0 (.const 0) (.const 2)⟩

/-- `rf.wr1(3, 3)`: another address. -/
def w1Other : Rule scope := ⟨"w1Other", "clk", .memWr .p1 0 (.const 3) (.const 3)⟩

/-- `t.wr0(rf.rd0(2))`: an address nothing writes. -/
def r0 : Rule scope := ⟨"r0", "clk", .wr .p0 1 (.memRd .p0 0 (.const 2))⟩

/-- `t.wr0(rf.rd1(0))` -/
def r1 : Rule scope := ⟨"r1", "clk", .wr .p0 1 (.memRd .p1 0 (.const 0))⟩

/-- `t.wr0(rf.rd1(t.rd1))`: an address that changes. -/
def r1t : Rule scope := ⟨"r1t", "clk", .wr .p0 1 (.memRd .p1 0 (.unop (.slice 0 2) (.rd .p1 1)))⟩

/-- `rf.wr0(t.rd0, t.rd0 + 1)` -/
def wt : Rule scope :=
  ⟨"wt", "clk", .memWr .p0 0 (.unop (.slice 0 2) (.rd .p0 1)) (inc (.rd .p0 1))⟩

/-- `let _ = rf.wr0(0, 5) in t.wr0(rf.rd1(0))`: reads what it wrote itself. -/
def own : Rule scope :=
  ⟨"own", "clk",
    .let_ "_" (.memWr .p0 0 (.const 0) (.const 5)) (.wr .p0 1 (.memRd .p1 0 (.const 0)))⟩

/-- The rules `rules`, scheduled in order. -/
def design (rules : List (Rule scope)) : Design where
  name := "memPorts"
  iface := .onClocks ["clk"]
  top :=
    .node' (.noMethods rules (Body.singleClock "clk" ((List.finRange rules.length).map .rule)))
    (.cons "rf" (.mem rf) (.cons "t" (.reg t) .nil))

end memPorts

open memPorts in
#guard [[w0, w1Other], [w0, w1Same], [w0, r0], [r0, w0], [w1Other, r1], [w0, r1], [r1, w0],
    [w1Same, w1Other], [own], [wt, r1t], [r1t, wt], [wt, w1Other, r1t]].all fun rules =>
  agrees O₀ (design rules) (silent _)

namespace modes

/-- The register written twice. -/
def r : Reg := .mk' (.bits 8) 3

/-- Where `own_write` copies `r`. -/
def s : Reg := .mk' (.bits 8) 0

/-- `r`, `s`. -/
def scope : Scope := [("r", r.iface), ("s", s.iface)]

/-- `rule both_ports = r.wr0(1); r.wr1(2)` -/
def bothPorts : Rule scope :=
  ⟨"both_ports", "clk", .seq (.wr .p0 0 (.const 1)) (.wr .p1 0 (.const 2))⟩

/-- `rule own_write = let _ = r.wr0(5) in s.wr0(r.rd1)` -/
def ownWrite : Rule scope :=
  ⟨"own_write", "clk", .let_ "_" (.wr .p0 0 (.const 5)) (.wr .p0 1 (.rd .p1 0))⟩

/-- `rule read_then_write = let v = r.rd1 in r.wr0(v)`: Write0 after an
`rd1` in the same rule. -/
def readThenWrite : Rule scope :=
  ⟨"read_then_write", "clk", .let_ "v" (.rd .p1 0) (.wr .p0 0 (.var .here))⟩

/-- A design with the rules `rules`, in order. -/
def design (rules : List (Rule scope)) : Design where
  name := "modes"
  iface := .onClocks ["clk"]
  top := .node' (.noMethods rules (Body.singleClock "clk" ((List.finRange rules.length).map .rule)))
    (.cons "r" (.reg r) (.cons "s" (.reg s) .nil))

end modes

open modes in
#guard [[bothPorts], [ownWrite], [readThenWrite], [ownWrite, readThenWrite]].all fun rules =>
  agrees O₀ (design rules) (silent _)

/-! ## A module with its methods in the schedule

`fifo1`, the FIFO of `Test/Cycle.lean`, as a top module whose schedule
reads every value method and offers every action method, and a value
method that writes, which fails. -/

namespace fifoTop

open fifo1 in
/-- `peekWrite() = valid.wr0(0); data.rd0`: well typed, but it writes. -/
def peekWrite : Action scope [("arg", .unit)] (.bits 8) := .seq (.wr .p0 0 (.const 0)) (.rd .p0 1)

/-- `fifo1`'s interface with `peekWrite`. -/
def iface : Interface :=
  { fifo1.iface with values := fifo1.iface.values ++ [⟨"peekWrite", .unit, .bits 8, "clk"⟩] }

open fifo1 in
/-- `fifo1`'s body with `peekWrite`, and the schedule
`[canDeq; first; deq; canEnq; enq; peekWrite]`. -/
def body : Body scope where
  iface := iface
  rules := []
  values := (ValueBodies.cons first (.cons canEnq (.cons canDeq (.cons peekWrite .nil))) :
    ValueBodies scope iface.values).get
  actions := (ActionBodies.cons deq (.cons enq .nil) : ActionBodies scope iface.actions).get
  schedule := Body.singleClock "clk"
    [.valueAt 2, .valueAt 0, .actionAt 0, .valueAt 1, .actionAt 1, .valueAt 3]

/-- The FIFO as a design. -/
def design : Design where
  name := "fifoTop"
  iface := iface
  top := .node' body (.cons "valid" (.reg fifo1.valid) (.cons "data" (.reg fifo1.data) .nil))

/-- `deq`. -/
def deq : Fin design.iface.actions.length := ⟨0, by decide⟩

/-- `enq`. -/
def enq : Fin design.iface.actions.length := ⟨1, by decide⟩

/-- A tick calling `deq` if `d` and `enq` with `e` if any. -/
def tick (d : Bool) (e : Option (BitVec 8)) : Design.CycleEvent design :=
  .tick "clk"
    { TickEnv.silent _ with
      actions := updateAt (updateAt (TickEnv.silent _).actions deq (if d then some 0 else none))
        enq e }
    fun _ => false

end fifoTop

open fifoTop in
#guard agrees O₀ design
  [tick false none, tick true none, tick false (some 3), tick false (some 4), tick true (some 5),
   tick true none, tick true none, tick true (some 6), tick false none]

/-! ## Flattened designs

A design with sub-modules compiles once flattened: its top module is then
a node over registers, memories, externs and the tokens of its former
sub-modules, childless nodes (`Leaf.childless`), whose calls compile to
their bodies. The circuits agree with the cycle semantics of the
flattening, and so, by `Design.flatten_tick`, with that of the design. -/

#guard all.all fun e => e.design.flatten.compile.isSome
#guard agrees O₀ fifoPipe.design.flatten (silent _)
#guard agrees O₀ fjfjViolation.design.flatten (silent _)
-- `fifoPipe` from a full FIFO holding 5: `consume` empties it, `produce`
-- fills it again. `q.valid` and `q.data` are the first two leaves.
#guard agrees O₀ fifoPipe.design.flatten (silent _)
  (withReg O₀ fifoPipe.design.flatten
    (withReg O₀ fifoPipe.design.flatten (fifoPipe.design.flatten.init O₀) 0 1) 1 5)
-- `enq_deq` aborts at its second call on `q.tok`, and never fires.
#guard match fjfjViolation.design.flatten.compile with
  | some C =>
    let O := O₀
    C.fired O "clk" (.silent _) (fun _ => false) (fjfjViolation.design.flatten.init O) ==
      [("enq_deq", false)]
  | none => false
-- Every example, flattened, a dozen ticks.
#guard all.all fun e => agrees e.oracle e.design.flatten (silent _ 12)

namespace twoLevel

/-! The design two levels deep of `Test/Flatten.lean`: `top` has a
sub-module `q`, which has a sub-module `p`, a counter with a rule of its
own; `q`'s methods call `p`'s, and `top`'s rule calls `q`'s. -/

/-- `p`'s counter. -/
def c : Reg := .mk' (.bits 8) 1

/-- `c`. -/
def pScope : Scope := [("c", c.iface)]

/-- `p`'s interface: read the counter, bump it. -/
def pIface : Interface := ⟨["clk"], [], [⟨"get", .unit, .bits 8, "clk"⟩], [⟨"bump", .unit, "clk"⟩]⟩

/-- `get() = c.rd0`, `bump() = c.wr0(c.rd0 + 1)`, and `rule double =
c.wr1(c.rd1 + c.rd1)`, which sees `bump`'s write through port 1. -/
def pBody : Body pScope where
  iface := pIface
  rules := [⟨"double", "clk", .wr .p1 0 (.binop .add (.rd .p1 0) (.rd .p1 0))⟩]
  values := (ValueBodies.cons (.rd .p0 0) .nil : ValueBodies pScope pIface.values).get
  actions := (ActionBodies.cons (.wr .p0 0 (.binop .add (.rd .p0 0) (.const 1))) .nil :
    ActionBodies pScope pIface.actions).get
  schedule := Body.singleClock "clk" [.ruleAt 0]

/-- `p`. -/
def p : Module pIface := .node' pBody (.cons "c" (.reg c) .nil)

/-- `q`'s register. -/
def x : Reg := .mk' (.bits 8) 0

/-- `p`, `x`. -/
def qScope : Scope := [("p", pIface), ("x", x.iface)]

/-- `q`'s interface: peek at `p` and `x`, push a value. -/
def qIface : Interface := ⟨["clk"], [], [⟨"peek", .unit, .bits 8, "clk"⟩], [⟨"push", .bits 8, "clk"⟩]⟩

/-- `peek() = p.get() + x.rd0`, `push(v) = x.wr0(v); p.bump()`, and `rule
step = x.wr1(x.rd1 + 1)`; `p`'s schedule after `step`. -/
def qBody : Body qScope where
  iface := qIface
  rules := [⟨"step", "clk", .wr .p1 1 (.binop .add (.rd .p1 1) (.const 1))⟩]
  values := (ValueBodies.cons (.binop .add (.call 0 0 .skip) (.rd .p0 1)) .nil :
    ValueBodies qScope qIface.values).get
  actions := (ActionBodies.cons (.seq (.wr .p0 1 (.var .here)) (.act 0 0 .skip)) .nil :
    ActionBodies qScope qIface.actions).get
  schedule := Body.singleClock "clk" [.ruleAt 0, .instAt 0]

/-- `q`. -/
def q : Module qIface := .node' qBody (.cons "p" p (.cons "x" (.reg x) .nil))

/-- The top's register. -/
def out : Reg := .mk' (.bits 8) 0

/-- `q`, `out`. -/
def scope : Scope := [("q", qIface), ("out", out.iface)]

/-- `rule tick = out.wr0(q.peek()); q.push(out.rd0)`, then `q`'s schedule. -/
def body : Body scope :=
  .noMethods [⟨"tick", "clk", .seq (.wr .p0 1 (.call 0 0 .skip)) (.act 0 0 (.rd .p0 1))⟩]
    (Body.singleClock "clk" [.ruleAt 0, .instAt 0])

/-- The design. -/
def design : Design where
  name := "twoLevel"
  iface := .onClocks ["clk"]
  top := .node' body (.cons "q" q (.cons "out" (.reg out) .nil))

end twoLevel

#guard twoLevel.design.compile.isNone && twoLevel.design.flatten.compile.isSome
#guard agrees O₀ twoLevel.design.flatten (silent _)
#guard match twoLevel.design.flatten.compile with
  | some C => ((C.clock "clk").fired.map (·.1)) == ["tick", "q.step", "q.p.double"]
  | none => false

/-! ## A chain of conflicting rules

The chain of `Test/Chain.lean`, at 20 rules: rule `i` is `if r.rd0 == i
then r.wr0(r.rd0 + 1)`, so that each wire of the log after a rule reads
the same wire before it three times, and the circuits as trees would have
some 10⁹ gates. The compiler names the log after each rule, and evaluating
the stages one after the other takes time linear in the chain: from each
value of `r`, the rule testing it fires and every other fails. -/

namespace chain

/-- The register every rule reads and writes. -/
def r : Reg := .mk' (.bits 16) 0

/-- `r`. -/
def scope : Scope := [("r", r.iface)]

/-- `if r.rd0 == i then r.wr0(r.rd0 + 1)`. -/
def rule (i : Nat) : Rule scope where
  name := s!"r{i}"
  clock := "clk"
  body :=
    .ifThen (.binop .eq (.rd .p0 0) (.const (BitVec.ofNat 16 i)))
      (.wr .p0 0 (.binop .add (.rd .p0 0) (.const 1)))

/-- Rules `0` to `k - 1` over `r`, in that order. -/
def design (k : Nat) : Design where
  name := s!"chain{k}"
  iface := .onClocks ["clk"]
  top := .node' (.noMethods ((List.range k).map rule)
      (Body.singleClock "clk" ((List.finRange _).map .rule)))
    (.cons "r" (.reg r) .nil)

end chain

#guard [0, 1, 7, 17, 19, 20, 300].all fun v =>
  agrees O₀ (chain.design 20) (silent _ 3)
    (withReg O₀ (chain.design 20) ((chain.design 20).init O₀) 0 v)
/-- The number of gates of a stage's circuits as trees: its log's wires
and its output. -/
def stageSize {S : Scope} {I : Interface} (s : Stage S I) : Nat :=
  ((List.finRange S.length).map fun j =>
    ((List.finRange S[j].2.values.length).map fun m => ((s.log j).rd m).size).sum +
      ((List.finRange S[j].2.actions.length).map fun m =>
        ((s.log j).wr m).size + ((s.log j).data m).size).sum).sum +
  match s.out with
  | .rule _ fire => fire.size
  | .value _ o => o.ret.size + o.ok.size
  | .action _ ok => ok.size

-- One stage per rule, each of a few dozen gates.
#guard match (chain.design 20).compile with
  | some C =>
    let stages := (C.clock "clk").stages
    stages.length == 20 && stages.all (stageSize · < 100)
  | none => false

/-! ## The theorem

What the checks above test on instances, `Design.compile_step` and its
companions prove of every design that compiles and every oracle total on
it. A design without externs needs nothing of the oracle, not even
`Oracle.empty`, under which an extern always fails. -/

example {C : Compiled collatz.design} (hC : collatz.design.compile = some C) (c : String)
    (env : TickEnv collatz.design.iface) (resets : String → Bool) (R : collatz.design.State O₀) :
    C.step O₀ c env resets R = (collatz.design.tick .fjfj O₀ c env R resets).1 :=
  Design.compile_step hC (Oracle.totalOn_of_externs_nil rfl) c env resets R

example {C : Compiled fifoPipe.design.flatten} (hC : fifoPipe.design.flatten.compile = some C)
    (env : TickEnv fifoPipe.design.flatten.iface) (R : fifoPipe.design.flatten.State O₀) :
    C.outputs O₀ "clk" env (fun _ => false) R =
      (fifoPipe.design.flatten.tick .fjfj O₀ "clk" env R).2.out.observe :=
  Design.compile_outputs hC (Oracle.totalOn_of_externs_nil (by decide)) "clk" env _ R

/-! ## The check can fail

Wrong circuits disagree with the semantics: those of the other clock, in
the state and the rules that fire, and an output that ignores its value,
in what the environment sees. -/

#guard match twoClocks.design.compile with
  | some C =>
    !(runAgrees O₀ twoClocks.design { C with clock := fun _ => C.clock "clkA" }
      [.silent "clkA", .silent "clkA", .silent "clkB"] (twoClocks.design.init O₀)).all id
  | none => false
#guard match io.design.compile with
  | some C =>
    let wrong : Compiled io.design :=
      { C with
        clock := fun c =>
          { C.clock c with
            stages := (C.clock c).stages.map fun s =>
              match s.out with
              | .value m o => { s with out := .value m { o with ret := .const 0 } }
              | _ => s } }
    !(runAgrees O₀ io.design wrong [.tick "clk" (ioEnv (some 5)) fun _ => false]
      (io.design.init O₀)).all id
  | none => false

/-! ## Circuit sizes

The smart constructors fold the tracking of rules whose footprint is
static: in `collatzEhr` every rule always fires, and its register's next
state is the two rules' data path and nothing more. -/

open collatzEhr in
#guard match design.compile with
  | some C => (C.clock "clk").fired.all fun (_, fire) => fire.isConst? == some 1#1
  | none => false

-- `blocked`'s `read_r` fires exactly when `write_r` did not write `r`,
-- which it always does.
open blocked in
#guard match design.compile with
  | some C => ((C.clock "clk").fired.map fun (n, fire) => (n, fire.isConst?)) ==
      [("write_r", some 1#1), ("read_r", some 0#1)]
  | none => false

/-! ## The optimized compiler

The circuits compiled under `Flags.optimized` (`Design.compile`), which
leave out a rule's checks against earlier rules conflict-free with it
(`Certificate.static`, `Body.skipCheck`), merge a port's writes one-hot
and fold a rule's own write flag out of its checks, agree with the cycle
semantics wherever Kôika's do: every example, the designs above, from the
same states. -/

#guard all.all fun e =>
  ["fifoPipe", "fifoPipe2", "fjfjViolation", "resetLevels"].contains e.name ||
    agrees e.oracle e.design (silent _ 12) (f := .optimized)
#guard all.all fun e => agrees e.oracle e.design.flatten (silent _ 12) (f := .optimized)
#guard [6, 7, 8, 9, 12].all fun v =>
  agrees O₀ collatzEhr.design (silent _)
    (withReg O₀ collatzEhr.design (collatzEhr.design.init O₀) 0 v) .optimized
#guard [3, 5, 6].all fun v =>
  agrees O₀ fwd.design (silent _) (withReg O₀ fwd.design (fwd.design.init O₀) 0 v) .optimized &&
    agrees O₀ fwdRd0.design (silent _) (withReg O₀ fwdRd0.design (fwdRd0.design.init O₀) 0 v)
      .optimized
#guard [(0, 0), (0, 1), (1, 0), (1, 1)].all fun (r, s) =>
  agrees O₀ conditionalAbort.design (silent _)
    (withReg O₀ conditionalAbort.design
      (withReg O₀ conditionalAbort.design (conditionalAbort.design.init O₀) 0 r) 1 s) .optimized
#guard agrees O₀ oraat.design (silent _) (withReg O₀ oraat.design (oraat.design.init O₀) 0 5)
  .optimized
#guard agrees O₀ io.design
  ([some 5, none, some 7, none, none, some 0].map fun v => .tick "clk" (ioEnv v) fun _ => false)
  (f := .optimized)
#guard agrees O₀ twoClocks.design
  [.silent "clkA", .silent "clkA", .silent "clkB", .tick "clkB" (.silent _) (asserted ["rstB"]),
   .tick "clkA" (.silent _) (asserted ["rstA", "rstB"]), .asyncReset "rstA", .silent "clkB",
   .silent "clkA"] (f := .optimized)
#guard agrees accum.O accum.design (silent _ 6) (f := .optimized)
#guard ports.schedules.all fun rules =>
  agrees ports.O (ports.design rules) (silent _ 6) (f := .optimized)
#guard agrees resetAcc.O resetAcc.design
  [.silent "clk", .tick "clk" (.silent _) (asserted ["rst"]),
   .tick "clk2" (.silent _) (asserted ["rst"]), .silent "clk"] (f := .optimized)
#guard agrees resetDomains.oracle resetDomains.design
  [.silent "clkA", .silent "clkB", .tick "clkA" (.silent _) (asserted ["rstA", "rstB"]),
   .asyncReset "arstB", .silent "clkB", .silent "clkA"] (f := .optimized)
open memPorts in
#guard [[w0, w1Other], [w0, w1Same], [w0, r0], [r0, w0], [w1Other, r1], [w0, r1], [r1, w0],
    [w1Same, w1Other], [own], [wt, r1t], [r1t, wt], [wt, w1Other, r1t]].all fun rules =>
  agrees O₀ (design rules) (silent _) (f := .optimized)
open modes in
#guard [[bothPorts], [ownWrite], [readThenWrite], [ownWrite, readThenWrite]].all fun rules =>
  agrees O₀ (design rules) (silent _) (f := .optimized)
open fifoTop in
#guard agrees O₀ design
  [tick false none, tick true none, tick false (some 3), tick false (some 4), tick true (some 5),
   tick true none, tick true none, tick true (some 6), tick false none] (f := .optimized)
#guard agrees O₀ fifoPipe.design.flatten (silent _)
  (withReg O₀ fifoPipe.design.flatten
    (withReg O₀ fifoPipe.design.flatten (fifoPipe.design.flatten.init O₀) 0 1) 1 5) .optimized
#guard agrees O₀ twoLevel.design.flatten (silent _) (f := .optimized)
#guard [0, 1, 7, 17, 19, 20, 300].all fun v =>
  agrees O₀ (chain.design 20) (silent _ 3)
    (withReg O₀ (chain.design 20) ((chain.design 20).init O₀) 0 v) .optimized

/-! ### A state machine

`examples/fsm.tuna`, built here: one rule per state, `s0`, `s1` and `s2`,
each `when state.rd1 == c` for its own constant `c`, so that at most one of
them fires (`Rule.ExclusiveGuards`), each writing `out` through port 0 and
`state` through port 1; `tick`, a counter no other rule touches; and
`stall`, unguarded, which writes `out` and `state` as they do and so fires
only when none of them did (in state 3), which only its checks say. With
every check, `s1`'s `fire` wire checks its log against `s0`'s, and `s2`'s
against both; the certificate leaves those checks out, and keeps
`stall`'s. -/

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

end fsm

-- Every state, and `out` with and without bit 2 after `s2`, under Kôika's
-- compiler, the certificate alone and every optimization, a dozen ticks:
-- through state 3 and `stall`.
#guard [0, 1, 2, 3].all fun v => [0x01, 0xe6, 0x5e].all fun o =>
  [Flags.plain, { Flags.plain with cert := .static }, .optimized].all fun f =>
    agrees O₀ fsm.design (silent _ 12)
      (withReg O₀ fsm.design (withReg O₀ fsm.design (fsm.design.init O₀) 0 v) 1 o) f
-- Each rule fires in turn, `stall` in state 3.
#guard [0, 1, 2, 3].map (fun v =>
    match fsm.design.compile with
    | some C =>
      ((C.fired O₀ "clk" (.silent _) (fun _ => false)
        (withReg O₀ fsm.design (fsm.design.init O₀) 0 v)).filter (·.2)).map (·.1)
    | none => []) ==
  [["tick", "s0"], ["tick", "s1"], ["tick", "s2"], ["tick", "stall"]]

/-- The size of the circuits of the `fire` wires of the rules of clock
`c` of `D`, as trees, compiled under the flags `f` (0 if `D` does not
compile). -/
def firedSize (f : Flags) (D : Design) (c : String := "clk") : Nat :=
  match D.compileWith f with
  | some C => ((C.clock c).fired.map fun (_, fire) => fire.size).sum
  | none => 0

/-- Whether a circuit reads the log of the items before it (`prevRd`,
`prevWr`, `prevData`). -/
def Tuna.Circuit.mentionsPrev {S : Scope} {I : Interface} : {τ : Ty} → Circuit S I τ → Bool
  | _, .const _ => false
  | _, .unop _ a => a.mentionsPrev
  | _, .binop _ a b => a.mentionsPrev || b.mentionsPrev
  | _, .mux c t e => c.mentionsPrev || t.mentionsPrev || e.mentionsPrev
  | _, .leafValue _ _ arg => arg.mentionsPrev
  | _, .leafReady _ _ arg => arg.mentionsPrev
  | _, .inputArg _ | _, .inputEn _ | _, .inputActArg _ | _, .inputReset _ => false
  | _, .prevRd _ _ | _, .prevWr _ _ | _, .prevData _ _ => true

/-- Each rule of clock `c` of `D` under the flags `f` with whether its
`fire` wire reads the log of the items before it. -/
def firedReadsLog (f : Flags) (D : Design) (c : String := "clk") :
    List (String × Bool) :=
  match D.compileWith f with
  | some C => (C.clock c).fired.map fun (name, fire) => (name, fire.mentionsPrev)
  | none => []

-- With every check, `s1` and `s2` read the log `s0` left, and `stall` that
-- of all three; under the certificate, the three are their guards alone,
-- and `stall` keeps its checks. `tick`, first, reads no log either way.
#guard firedReadsLog .plain fsm.design ==
  [("tick", false), ("s0", false), ("s1", true), ("s2", true), ("stall", true)]
#guard firedReadsLog .optimized fsm.design ==
  [("tick", false), ("s0", false), ("s1", false), ("s2", false), ("stall", true)]
-- The certificate alone does it: the merge and the fold leave which logs
-- a `fire` wire reads as they are.
#guard firedReadsLog { Flags.plain with cert := .static } fsm.design ==
  firedReadsLog .optimized fsm.design
#guard firedReadsLog { Flags.optimized with cert := .dynamic } fsm.design ==
  firedReadsLog .plain fsm.design
-- So the certified `fire` wires are smaller, and never larger for any
-- example, flattened, on any of its clocks, by the certificate alone or
-- with the fold.
#guard firedSize .optimized fsm.design <
  firedSize { Flags.optimized with cert := .dynamic } fsm.design
#guard all.all fun e =>
  let D := e.design.flatten
  D.clocks.all fun c =>
    firedSize .optimized D c ≤ firedSize { Flags.optimized with cert := .dynamic } D c &&
      firedSize { Flags.plain with cert := .static } D c ≤ firedSize .plain D c &&
      firedSize .optimized D c ≤ firedSize .plain D c

end
