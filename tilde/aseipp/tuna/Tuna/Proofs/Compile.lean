-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Circuit.Compile
public import Tuna.Proofs.Circuit
public import Tuna.Proofs.Certificate

/-!
# The compiler is correct

Kôika's Theorem 2 for Tuna, under any compiler flags whose certificate is
sound (`Flags`; `Design.compileWith_step`, `Design.compileWith_outputs`,
`Design.compileWith_fired`), and so for Kôika's compiler as it was
(`Design.compilePlain_step`, `Design.compilePlain_outputs`,
`Design.compilePlain_fired`; the compiler as it is used, `Design.compile`,
also leaves out what the static conflict analysis certifies, and is
correct by `Design.compile_step` in `Tuna.Proofs.Certify`):
evaluating the circuits a design compiles to, from
the state a tick starts in, gives the state the cycle semantics commits in
`Mode.fjfj`, what the environment sees of the tick, and the rules that fire
and fail, in order, provided that the design's externs are total under the
oracle (`Oracle.TotalOn`, implied by `Oracle.Total`: an extern's value
method never fails, since a circuit reads a value whatever happens; a
design without externs needs nothing). The proof is Kôika's (Appendix A),
with the shapes of the logs aligned by construction:

- **Logs.** A hardware log evaluates to a log of the cycle semantics
  (`Leaf.evalLog`, `HwLog.eval`), in the values of the previous stage's
  log that its `prev*` wires read: a flag to whether it is `1`, a write's
  enable and data to an `Option`, a memory's data to its address and data,
  a childless node's to nothing. The empty log evaluates to the empty log,
  `HwLog.mux` to the branch its condition picks, and a stage's log as the
  next stage reads it (`HwLog.named`), in the values of the stage's log,
  as the stage's log in the values before it (`HwLog.eval_named`). The
  scheduler's merge `HwLog.mergeWith onehot f L ℓ` evaluates to `L ++ ℓ`
  if `f` is `1` and to `L` if not (`HwLog.eval_mergeWith`): Kôika's,
  `Mux(f, L ++ ℓ, L)`, by `HwLog.eval_mux` and `HwLog.eval_merge`; the
  one-hot `HwLog.mergeGated` given that `ℓ` may follow `L` (`Wf`, below:
  `L` writes no port that `ℓ` writes) and that `L`'s data wires are `0`
  wherever their flags are `0` (`HwLog.DataZero`, which the empty log has
  and both merges and naming keep), so that the OR of a port's data is
  its one write's (`HwLog.eval_mergeGated`).
- **Deferred checks.** `Wf L ℓ` says what Kôika's Figure 5 checks of the
  rule's log `ℓ` against the earlier rules' `L`, and `HwLog.wf` evaluates to
  it (`HwLog.eval_wf`), `HwLog.wfWith` to it at every leaf it does not skip
  (`HwLog.eval_wfWith`). `Rises ℓ ℓ'` says that `ℓ'` has every flag of `ℓ`;
  `Wf L` is antitone along it. `Wf` holds when `L` is empty
  (`Leaf.wf_of_empty`), when `ℓ` is (`Leaf.wf_empty`), and when neither
  writes (`Leaf.wf_of_readOnly`).
- **Monotonicity** (`compileAction_mono`, Kôika's
  `rwset_circuit_le_compile_action_correct`): along a rule, `ok` only falls
  and the log's flags only rise, whatever the semantics does.
- **Rules** (`compileAction_correct`, Kôika's main lemma): if the circuits
  of the variables, the log and α evaluate to the semantics' and the
  semantics succeeds, the compiled value, log and α evaluate to its result,
  `ok` is unchanged and `Wf` is as it was; if the semantics fails, `ok` is
  `0` or `Wf` fails at the end. One leaf call at a time
  (`Leaf.callValue_correct`, `Leaf.callAction_correct`), and a childless
  node's method body (`compileClosed_correct`).
- **Checks left out** (what a certificate is used for). A rule's circuits
  read the leaves as `Leaf.relaxed` says: a condition without action calls
  whose `ok` holds computes `Action.evalPure` over those reads
  (`compileAction_pure`, from `Leaf.callValue_relaxed`), so a rule whose
  `ok` holds sees its condition hold (`guardHolds_of_ok`), which is what a
  sound certificate asks before it says anything (`Certificate.Sound`).
  Where a rule makes no call, its compiled log stays empty, and where it
  makes no action call, it writes nothing (`compileAction_frame`). So at a
  leaf the certificate names, the rule's log and the earlier rules' are
  empty, or neither writes, and the check left out would have passed.
- **Schedules** (`compileItem_correct`): the scheduler's state, with its
  stages evaluated in order (`SchedState.run`, which is
  `ClockCircuits.run`), is related to the semantics' log, outputs and fired
  rules item by item (`CompileSchedRel`): the log as the next item reads
  it, in the values of the last stage's log, evaluates to the semantics'
  log, and its data wires are `0` wherever their flags are `0`, which an
  item's merge needs (`HwLog.DataZero`): a rule that fires, a value
  method that succeeds and an action method that is called and succeeds
  may follow the log before them, and an item that does not leaves it.
  An item's circuits are compiled over that log, so the lemmas about
  rules apply to it as they would to any log, in those values. A rule's
  checks left out are those a sound certificate names after the items
  before it, and it is right about the semantics' log after them
  (`Body.logAfter`), which `compileItems_correct` carries along the
  schedule.
- **Commit** (`Leaf.step_correct`): leaf by leaf; an extern's resets,
  each applied if its `inputReset` is `1`, are the ones the commit
  presents to it (`Leaf.extern_resets`).
- **Designs** (`FlatModule.compile_correct`, then the design's state cast
  along `Compiled.flat_eq`), for any `Flags` whose certificate is sound:
  the merge and the fold change the circuits, not what they evaluate to
  (`HwLog.eval_mergeWith`, `Circuit.eval_andWith`). `Design.compilePlain`
  keeps every check, under `Certificate.dynamic`, which is sound
  (`Certificate.dynamic_sound`).

Everything is about `Mode.fjfj`, the compiler's specification. The
definitions come first, with their implicit arguments as binders of their
own, as in `Tuna.Proofs.Oraat`.

The compiler's circuits are typed by their leaves' interfaces, so a
register's data circuit has type `r.iface.actions[k].arg`, which is `r.ty`
only after unfolding `Reg.iface`; `simp` and `rw` do not see through that,
and the lemmas about a register's or a memory's log (`Leaf.reg_wr0`, …)
are stated at the semantics' types and proved field by field after
`dsimp` or `show`, which do. `grind` does not identify the two types
either: an equation at one of them is closed by `exact`.
-/

@[expose] public section

namespace Tuna

/-! ## Definitions -/

/-- The oracle's externs are total: every value method of every extern
succeeds, on every state and argument. The compiler reads an extern's value
method as a wire (`Circuit.leafValue`), which has a value whatever happens,
so its correctness needs this; an action method may fail, since a circuit
asks whether it would (`Circuit.leafReady`). -/
def Oracle.Total (O : Oracle) : Prop :=
  ∀ (name : String) (I : Interface) (args : ExternArgs) (m : Fin I.values.length)
    (s : (O.denot name I args).State)
    (a : I.values[m].arg.denote), ∃ v, (O.denot name I args).value m s a = .ok v

/-- The externs of the design `D` are total under the oracle `O`: the value
methods of every extern of the design (`Design.externs`) succeed on every
state and argument. This is what the compiler's correctness needs. It
follows from `Oracle.Total` (`Oracle.Total.totalOn`), and every oracle is
total on a design without externs (`Oracle.totalOn_of_externs_nil`), such
as `Oracle.empty`, under which every extern fails. -/
def Oracle.TotalOn (O : Oracle) (D : Design) : Prop :=
  ∀ (p : List String) (name : String) (I : Interface) (args : ExternArgs),
    (p, name, I, args) ∈ D.externs →
    ∀ (m : Fin I.values.length) (s : (O.denot name I args).State) (a : I.values[m].arg.denote),
      ∃ v, (O.denot name I args).value m s a = .ok v

/-- The leaf's value methods never fail under the oracle `O`: always, but
for an extern, whose oracle's value methods must succeed on every state
and argument. -/
def Leaf.ValueTotal (O : Oracle) : {J : Interface} → Leaf J → Prop
  | _, .extern e J args => ∀ (m : Fin J.values.length) (s : (O.denot e J args).State)
      (a : J.values[m].arg.denote), ∃ v, (O.denot e J args).value m s a = .ok v
  | _, .reg _ => True
  | _, .mem _ => True
  | _, .rst _ _ => True
  | _, .childless _ _ => True

namespace RegLog

/-- `b` has every flag of `a`: whatever `a` read or wrote, `b` did. -/
def Rises {τ : Ty} (a b : RegLog τ) : Prop :=
  (a.rd0 = true → b.rd0 = true) ∧ (a.rd1 = true → b.rd1 = true) ∧
    (a.wr0.isSome = true → b.wr0.isSome = true) ∧ (a.wr1.isSome = true → b.wr1.isSome = true)

/-- Kôika's Figure 5 for a register: the current rule's log `ℓ` may follow
the earlier rules' `L`. A port-0 read needs no write before it, a port-0
write no write and no port-1 read, and a port-1 read or write no port-1
write. -/
def Wf {τ : Ty} (L ℓ : RegLog τ) : Prop :=
  (ℓ.rd0 = true → L.wr0 = none ∧ L.wr1 = none) ∧
    (ℓ.wr0.isSome = true → L.wr0 = none ∧ L.wr1 = none ∧ L.rd1 = false) ∧
    (ℓ.rd1 = true ∨ ℓ.wr1.isSome = true → L.wr1 = none)

end RegLog

namespace MemLog

/-- `b` has every flag of `a`, as `RegLog.Rises`. -/
def Rises {m : Mem} (a b : MemLog m) : Prop :=
  (a.rd0 = true → b.rd0 = true) ∧ (a.rd1 = true → b.rd1 = true) ∧
    (a.wr0.isSome = true → b.wr0.isSome = true) ∧ (a.wr1.isSome = true → b.wr1.isSome = true)

/-- Kôika's Figure 5 for a memory, the memory as the unit of conflicts, as
`RegLog.Wf`. -/
def Wf {m : Mem} (L ℓ : MemLog m) : Prop :=
  (ℓ.rd0 = true → L.wr0 = none ∧ L.wr1 = none) ∧
    (ℓ.wr0.isSome = true → L.wr0 = none ∧ L.wr1 = none ∧ L.rd1 = false) ∧
    (ℓ.rd1 = true ∨ ℓ.wr1.isSome = true → L.wr1 = none)

end MemLog

namespace ExternLog

/-- `b` calls every method `a` calls. -/
def Rises {I : Interface} (a b : ExternLog I) : Prop :=
  (∀ m, a.rd m = true → b.rd m = true) ∧ ∀ k, (a.wr k).isSome = true → (b.wr k).isSome = true

/-- Kôika's Figure 5 for an extern, whose methods are ports in the order
of its interface, value methods first: if the current rule's log `ℓ`
calls a value method, the earlier rules' `L` calls no action method, and
if `ℓ` calls action method `m`, `L` calls neither `m` nor a later one. -/
def Wf {I : Interface} (L ℓ : ExternLog I) : Prop :=
  (∀ m, ℓ.rd m = true → ∀ k, L.wr k = none) ∧
    ∀ m, (ℓ.wr m).isSome = true → ∀ k, m ≤ k → L.wr k = none

end ExternLog

namespace LeafLog

/-- Whether the hardware log `ℓ` records a call of value method `m`: its
`rd` wire evaluates to `1`. -/
def rdVal (O : Oracle) {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (vals : LogVals S)
    {J : Interface} (ℓ : LeafLog S I J) (m : Fin J.values.length) : Bool :=
  (ℓ.rd m).eval O leaves R env resets vals = 1#1

/-- The call of action method `m` that the hardware log `ℓ` records: the
value of its `data` wire if its `wr` wire evaluates to `1`. -/
def wrVal (O : Oracle) {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (vals : LogVals S)
    {J : Interface} (ℓ : LeafLog S I J) (m : Fin J.actions.length) :
    Option J.actions[m].arg.denote :=
  if (ℓ.wr m).eval O leaves R env resets vals = 1#1 then
    some ((ℓ.data m).eval O leaves R env resets vals)
  else none

/-- The register log that the hardware log `ℓ` of a register evaluates
to. -/
def regLog (O : Oracle) {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (vals : LogVals S)
    {r : Reg} (ℓ : LeafLog S I r.iface) : RegLog r.ty :=
  ⟨ℓ.rdVal O leaves R env resets vals (r.rd .p0), ℓ.rdVal O leaves R env resets vals (r.rd .p1),
    ℓ.wrVal O leaves R env resets vals (r.wr .p0), ℓ.wrVal O leaves R env resets vals (r.wr .p1)⟩

/-- The memory log that the hardware log `ℓ` of a memory evaluates to: a
write's argument is its address and data. -/
def memLog (O : Oracle) {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (vals : LogVals S)
    {m : Mem} (ℓ : LeafLog S I m.iface) : MemLog m :=
  ⟨ℓ.rdVal O leaves R env resets vals (m.rd .p0), ℓ.rdVal O leaves R env resets vals (m.rd .p1),
    Option.map (α := m.iface.actions[m.wr .p0].arg.denote) m.splitWrite
      (ℓ.wrVal O leaves R env resets vals (m.wr .p0)),
    Option.map (α := m.iface.actions[m.wr .p1].arg.denote) m.splitWrite
      (ℓ.wrVal O leaves R env resets vals (m.wr .p1))⟩

end LeafLog

namespace Leaf

/-- The leaf's log `b` has every flag of `a`; a reset level's and a
childless node's logs have none. -/
def Rises : {J : Interface} → (l : Leaf J) → l.Log → l.Log → Prop
  | _, reg r, a, b => RegLog.Rises (τ := r.ty) a b
  | _, mem m, a, b => MemLog.Rises (m := m) a b
  | _, extern _ J _, a, b => ExternLog.Rises (I := J) a b
  | _, rst _ _, _, _ => True
  | _, childless _ _, _, _ => True

/-- The current rule's log `ℓ` of the leaf may follow the earlier rules'
`L` (Kôika's Figure 5), what `Leaf.wf` computes. -/
def Wf : {J : Interface} → (l : Leaf J) → l.Log → l.Log → Prop
  | _, reg r, L, ℓ => RegLog.Wf (τ := r.ty) L ℓ
  | _, mem m, L, ℓ => MemLog.Wf (m := m) L ℓ
  | _, extern _ J _, L, ℓ => ExternLog.Wf (I := J) L ℓ
  | _, rst _ _, _, _ => True
  | _, childless _ _, _, _ => True

/-- The log of the cycle semantics that the hardware log `ℓ` of the leaf
evaluates to, its circuits evaluated with the oracle `O`, the scope's
leaves `leaves`, their state `R`, the environment `env` and the resets
`resets` (`LeafLog.rdVal`, `LeafLog.wrVal`): a flag is set when its circuit
is `1`, a write is the data circuit's value when its enable is `1`, a
memory's data is its address and data (`Mem.splitWrite`), and a reset
level's and a childless node's logs are empty. -/
def evalLog (O : Oracle) {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (vals : LogVals S) :
    {J : Interface} → (l : Leaf J) → LeafLog S I J → l.Log
  | _, reg _, ℓ => ℓ.regLog O leaves R env resets vals
  | _, mem _, ℓ => ℓ.memLog O leaves R env resets vals
  | _, extern _ _ _, ℓ =>
    ExternLog.mk (ℓ.rdVal O leaves R env resets vals) (ℓ.wrVal O leaves R env resets vals)
  | _, rst _ _, _ => ()
  | _, childless _ _, _ => fun j => j.elim0

end Leaf

/-- The log of the cycle semantics that a hardware log evaluates to, leaf
by leaf (`Leaf.evalLog`): a log of the flat module's children. -/
def HwLog.eval (O : Oracle) {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (vals : LogVals S)
    (ℓ : HwLog S I) : Body.ChildLog (fun j => (leaves j).toModule) :=
  fun j => (leaves j).evalLog O leaves R env resets vals (ℓ j)

/-- `Leaf.Rises` at every leaf. -/
def HwLog.Rises {S : Scope} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (a b : Body.ChildLog (fun j => (leaves j).toModule)) : Prop :=
  ∀ j, (leaves j).Rises (a j) (b j)

/-- `Leaf.Wf` at every leaf: what `HwLog.wf` computes. -/
def HwLog.Wf {S : Scope} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (L ℓ : Body.ChildLog (fun j => (leaves j).toModule)) : Prop :=
  ∀ j, (leaves j).Wf (L j) (ℓ j)

/-- Every data wire of the hardware log `L` is `0` wherever its write flag
is `0`, in the values `vals` of the previous stage's log: what the
scheduler's one-hot merge (`HwLog.mergeGated`) needs of the log before an
item, and keeps. -/
def HwLog.DataZero (O : Oracle) {S : Scope} {I : Interface}
    (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (vals : LogVals S) (L : HwLog S I) : Prop :=
  ∀ j m, ¬((L j).wr m).eval O leaves R env resets vals = 1#1 →
    ((L j).data m).eval O leaves R env resets vals = 0

/-- The values of the circuits of the variables. -/
def CEnv.eval (O : Oracle) {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (vals : LogVals S) :
    {Γ : Ctx} → CEnv S I Γ → Env Γ
  | _, .nil => .nil
  | _, .cons c ρ =>
    .cons (c.eval O leaves R env resets vals) (CEnv.eval O leaves R env resets vals ρ)

/-- The scheduler's stages, kept last first, evaluated in schedule order
from the empty log (`Stage.run`), as `ClockCircuits.run` evaluates the
stages of a clock. -/
def SchedState.run (O : Oracle) {S : Scope} {I : Interface}
    (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (st : SchedState S I) : StageVals S I :=
  st.stages.foldr (fun s sv => Stage.run O leaves R env resets sv s) StageVals.empty

/-- The names of the rules that fired, and of those that failed, in a list
of rules with whether each fired. -/
def splitFired (fs : List (String × Bool)) : List String × List String :=
  ((fs.filter (·.2)).map (·.1), (fs.filter (!·.2)).map (·.1))

/-- The scheduler's state `st`, with its stages evaluated to `sv`, is the
cycle semantics' state after the same items of the schedule: the log as
the next item reads it, in the values of the last stage's log, evaluates
to the semantics' log, and the outputs and the rules that fired and failed
are the semantics'; and its data wires are `0` wherever their flags are `0`
(`HwLog.DataZero`), so that the next item's log can merge into it. -/
def CompileSchedRel (O : Oracle) {S : Scope} {I : Interface}
    (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (st : SchedState S I) (sv : StageVals S I)
    (acc : Body.ChildLog (fun j => (leaves j).toModule) × TickOut I × Fired) : Prop :=
  HwLog.eval O leaves R env resets sv.vals st.log = acc.1 ∧
    (∀ m, sv.values m = (acc.2.1.values m).map Except.toOption) ∧
    (∀ m, sv.actions m = (acc.2.1.actions m).map Except.isOk) ∧
    splitFired sv.fired.reverse = (acc.2.2.fired, acc.2.2.failed.map (·.1)) ∧
    HwLog.DataZero O leaves R env resets sv.vals st.log

/-! ## Boolean circuits -/

namespace Circuit

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}
  {vals : LogVals S}

theorem bv_and_eq_one (x y : BitVec 1) : x &&& y = 1#1 ↔ x = 1#1 ∧ y = 1#1 := by
  revert x y; decide

theorem bv_or_eq_one (x y : BitVec 1) : x ||| y = 1#1 ↔ x = 1#1 ∨ y = 1#1 := by
  revert x y; decide

theorem bv_not_eq_one (x : BitVec 1) : ~~~x = 1#1 ↔ ¬x = 1#1 := by
  revert x; decide

theorem ofBool_eq_one (b : Bool) : BitVec.ofBool b = 1#1 ↔ b = true := by
  cases b <;> decide

@[simp] theorem eval_one_eq_one :
    (one : Circuit S I .bool).eval O leaves R env resets vals = 1#1 := rfl

@[simp] theorem eval_zero_ne_one :
    ¬(zero : Circuit S I .bool).eval O leaves R env resets vals = 1#1 := by
  show ¬(0#1 = 1#1); decide

@[simp] theorem eval_andS_eq_one (a b : Circuit S I .bool) :
    (andS a b).eval O leaves R env resets vals = 1#1 ↔
      a.eval O leaves R env resets vals = 1#1 ∧ b.eval O leaves R env resets vals = 1#1 := by
  rw [eval_andS, eval_and, bv_and_eq_one]

@[simp] theorem eval_andWith_eq_one (fold : Bool) (a b : Circuit S I .bool) :
    (andWith fold a b).eval O leaves R env resets vals = 1#1 ↔
      a.eval O leaves R env resets vals = 1#1 ∧ b.eval O leaves R env resets vals = 1#1 := by
  rw [eval_andWith, eval_and, bv_and_eq_one]

@[simp] theorem eval_orS_eq_one (a b : Circuit S I .bool) :
    (orS a b).eval O leaves R env resets vals = 1#1 ↔
      a.eval O leaves R env resets vals = 1#1 ∨ b.eval O leaves R env resets vals = 1#1 := by
  rw [eval_orS, eval_or, bv_or_eq_one]

@[simp] theorem eval_notS_eq_one (a : Circuit S I .bool) :
    (notS a).eval O leaves R env resets vals = 1#1 ↔ ¬a.eval O leaves R env resets vals = 1#1 := by
  rw [eval_notS, eval_not, bv_not_eq_one]

@[simp] theorem eval_impliesS_eq_one (a b : Circuit S I .bool) :
    (impliesS a b).eval O leaves R env resets vals = 1#1 ↔
      (a.eval O leaves R env resets vals = 1#1 → b.eval O leaves R env resets vals = 1#1) := by
  rw [eval_impliesS, eval_implies, bv_or_eq_one, bv_not_eq_one,
    Decidable.imp_iff_not_or]

@[simp] theorem eval_muxB_eq_one (c t e : Circuit S I .bool) :
    (muxB c t e).eval O leaves R env resets vals = 1#1 ↔
      if c.eval O leaves R env resets vals = 1#1 then t.eval O leaves R env resets vals = 1#1
      else e.eval O leaves R env resets vals = 1#1 := by
  rw [eval_muxB, eval_mux]
  split <;> exact Iff.rfl

@[simp] theorem eval_muxS' {τ : Ty} (c : Circuit S I .bool) (t e : Circuit S I τ) :
    (muxS c t e).eval O leaves R env resets vals =
      if c.eval O leaves R env resets vals = 1#1 then t.eval O leaves R env resets vals
      else e.eval O leaves R env resets vals := by
  rw [eval_muxS, eval_mux]

@[simp] theorem eval_allS_eq_one {α : Type} (xs : List α) (f : α → Circuit S I .bool) :
    (allS xs f).eval O leaves R env resets vals = 1#1 ↔
      ∀ x ∈ xs, (f x).eval O leaves R env resets vals = 1#1 := by
  induction xs <;> simp_all [allS]

@[simp] theorem eval_leafReady_eq_one (j : Fin S.length) (m : Fin S[j].2.actions.length)
    (a : Circuit S I S[j].2.actions[m].arg) :
    (leafReady j m a).eval O leaves R env resets vals = 1#1 ↔
      (leaves j).ready O (R j) m (a.eval O leaves R env resets vals) = true := by
  exact ofBool_eq_one _

@[simp] theorem eval_inputEn_eq_one (m : Fin I.actions.length) :
    (inputEn m : Circuit S I .bool).eval O leaves R env resets vals = 1#1 ↔
      (env.actions m).isSome = true := by
  exact ofBool_eq_one _

@[simp] theorem eval_inputReset_eq_one (rs : String) :
    (inputReset rs : Circuit S I .bool).eval O leaves R env resets vals = 1#1 ↔
      resets rs = true := by
  exact ofBool_eq_one _

end Circuit

/-! ## Logs -/

theorem isSome_map_iff {α β : Type} (f : α → β) (o : Option α) :
    (o.map f).isSome = true ↔ o.isSome = true := by
  simp

theorem option_map_or {α β : Type} (f : α → β) (a b : Option α) :
    (a.or b).map f = (a.map f).or (b.map f) := by
  cases a <;> rfl

theorem Table.get_set_const {α γ : Type} {as : List α} (t : Table (fun _ => γ) as)
    (i k : Fin as.length) (v : γ) : (t.set i v).get k = if k = i then v else t.get k := by
  rw [Table.get_set]
  by_cases h : k = i
  · subst h; simp
  · simp [updateAt_ne _ _ h, h]


section Logs

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}
  {vals : LogVals S}

set_option hygiene false in
local notation "⟪" c "⟫" => Circuit.eval O leaves R env resets vals c

set_option hygiene false in
local notation "ev[" l "]" => Leaf.evalLog O leaves R env resets vals l

namespace LeafLog

variable {J : Interface}

theorem rdVal_eq_true (ℓ : LeafLog S I J) (m : Fin J.values.length) :
    ℓ.rdVal O leaves R env resets vals m = true ↔ ⟪ℓ.rd m⟫ = 1#1 := by
  simp [rdVal]

theorem wrVal_isSome (ℓ : LeafLog S I J) (m : Fin J.actions.length) :
    (ℓ.wrVal O leaves R env resets vals m).isSome = true ↔ ⟪ℓ.wr m⟫ = 1#1 := by
  unfold wrVal; split <;> simp_all

theorem wrVal_eq_none (ℓ : LeafLog S I J) (m : Fin J.actions.length) :
    ℓ.wrVal O leaves R env resets vals m = none ↔ ¬⟪ℓ.wr m⟫ = 1#1 := by
  unfold wrVal; split <;> simp_all

@[simp] theorem rdVal_empty (m : Fin J.values.length) :
    (LeafLog.empty : LeafLog S I J).rdVal O leaves R env resets vals m = false := by
  simp [rdVal, LeafLog.empty]

@[simp] theorem wrVal_empty (m : Fin J.actions.length) :
    (LeafLog.empty : LeafLog S I J).wrVal O leaves R env resets vals m = none := by
  simp [wrVal, LeafLog.empty]

theorem rdVal_mergeGated (f : Circuit S I .bool) (A B : LeafLog S I J) (m : Fin J.values.length) :
    (A.mergeGated f B).rdVal O leaves R env resets vals m =
      if ⟪f⟫ = 1#1 then
        (A.rdVal O leaves R env resets vals m || B.rdVal O leaves R env resets vals m)
      else A.rdVal O leaves R env resets vals m := by
  by_cases hf : ⟪f⟫ = 1#1 <;> simp [rdVal, LeafLog.mergeGated, hf]

/-- A port's write after the one-hot merge: `B`'s over `A`'s if `f` holds,
given that `A`'s data is `0` where it does not write and that `B` writes
only where `A` does not. -/
theorem wrVal_mergeGated (f : Circuit S I .bool) (A B : LeafLog S I J) (m : Fin J.actions.length)
    (hz : ¬⟪A.wr m⟫ = 1#1 → ⟪A.data m⟫ = 0)
    (hd : ⟪f⟫ = 1#1 → ⟪B.wr m⟫ = 1#1 → ¬⟪A.wr m⟫ = 1#1) :
    (A.mergeGated f B).wrVal O leaves R env resets vals m =
      if ⟪f⟫ = 1#1 then
        (B.wrVal O leaves R env resets vals m).or (A.wrVal O leaves R env resets vals m)
      else A.wrVal O leaves R env resets vals m := by
  simp only [wrVal, LeafLog.mergeGated, Table.get_ofFn, Circuit.eval_orS_eq_one,
    Circuit.eval_andS_eq_one, Circuit.eval_orBits, Circuit.eval_gateS]
  by_cases hf : ⟪f⟫ = 1#1 <;> by_cases ha : ⟪A.wr m⟫ = 1#1 <;>
    by_cases hb : ⟪B.wr m⟫ = 1#1 <;> simp_all

@[simp] theorem rdVal_merge (A B : LeafLog S I J) (m : Fin J.values.length) :
    (A.merge B).rdVal O leaves R env resets vals m =
      (A.rdVal O leaves R env resets vals m || B.rdVal O leaves R env resets vals m) := by
  simp [rdVal, LeafLog.merge]

@[simp] theorem wrVal_merge (A B : LeafLog S I J) (m : Fin J.actions.length) :
    (A.merge B).wrVal O leaves R env resets vals m =
      (B.wrVal O leaves R env resets vals m).or (A.wrVal O leaves R env resets vals m) := by
  simp only [wrVal, LeafLog.merge, Table.get_ofFn, Circuit.eval_orS_eq_one, Circuit.eval_muxS']
  by_cases ha : ⟪A.wr m⟫ = 1#1 <;> by_cases hb : ⟪B.wr m⟫ = 1#1 <;> simp [ha, hb]

/-- Kôika's merge, `Mux(f, A ++ B, A)`, keeps data wires `0` wherever
their flags are `0`: where its flag is `0`, neither `A` nor (if `f`
holds) `B` writes, and the data is `A`'s. -/
theorem data_mux_merge (f : Circuit S I .bool) (A B : LeafLog S I J) (m : Fin J.actions.length)
    (hz : ¬⟪A.wr m⟫ = 1#1 → ⟪A.data m⟫ = 0) :
    ¬⟪((A.merge B).mux f A).wr m⟫ = 1#1 → ⟪((A.merge B).mux f A).data m⟫ = 0 := by
  simp only [LeafLog.mux, LeafLog.merge, Table.get_ofFn, Circuit.eval_muxB_eq_one,
    Circuit.eval_muxS', Circuit.eval_orS_eq_one]
  by_cases hf : ⟪f⟫ = 1#1 <;> by_cases ha : ⟪A.wr m⟫ = 1#1 <;>
    by_cases hb : ⟪B.wr m⟫ = 1#1 <;> simp_all

/-- The one-hot merge keeps data wires `0` wherever their flags are `0`. -/
theorem data_mergeGated (f : Circuit S I .bool) (A B : LeafLog S I J) (m : Fin J.actions.length)
    (hz : ¬⟪A.wr m⟫ = 1#1 → ⟪A.data m⟫ = 0) :
    ¬⟪(A.mergeGated f B).wr m⟫ = 1#1 → ⟪(A.mergeGated f B).data m⟫ = 0 := by
  simp only [LeafLog.mergeGated, Table.get_ofFn, Circuit.eval_orS_eq_one,
    Circuit.eval_andS_eq_one, Circuit.eval_orBits, Circuit.eval_gateS]
  by_cases hf : ⟪f⟫ = 1#1 <;> by_cases ha : ⟪A.wr m⟫ = 1#1 <;>
    by_cases hb : ⟪B.wr m⟫ = 1#1 <;> simp_all

@[simp] theorem rdVal_mux (c : Circuit S I .bool) (A B : LeafLog S I J) (m : Fin J.values.length) :
    (A.mux c B).rdVal O leaves R env resets vals m =
      if ⟪c⟫ = 1#1 then A.rdVal O leaves R env resets vals m
      else B.rdVal O leaves R env resets vals m := by
  by_cases hc : ⟪c⟫ = 1#1 <;> simp [rdVal, LeafLog.mux, hc]

@[simp] theorem wrVal_mux (c : Circuit S I .bool) (A B : LeafLog S I J) (m : Fin J.actions.length) :
    (A.mux c B).wrVal O leaves R env resets vals m =
      if ⟪c⟫ = 1#1 then A.wrVal O leaves R env resets vals m
      else B.wrVal O leaves R env resets vals m := by
  by_cases hc : ⟪c⟫ = 1#1 <;> simp [wrVal, LeafLog.mux, hc]

theorem rdVal_markRead (ℓ : LeafLog S I J) (m k : Fin J.values.length) :
    (ℓ.markRead m).rdVal O leaves R env resets vals k =
      (decide (k = m) || ℓ.rdVal O leaves R env resets vals k) := by
  by_cases h : k = m <;> simp [rdVal, LeafLog.markRead, Table.get_set_const, h]

@[simp] theorem wrVal_markRead (ℓ : LeafLog S I J) (m : Fin J.values.length) :
    (ℓ.markRead m).wrVal O leaves R env resets vals = ℓ.wrVal O leaves R env resets vals := rfl

@[simp] theorem rdVal_markWrite (ℓ : LeafLog S I J) (m : Fin J.actions.length)
    (v : Circuit S I J.actions[m].arg) :
    (ℓ.markWrite m v).rdVal O leaves R env resets vals = ℓ.rdVal O leaves R env resets vals := rfl

theorem wrVal_markWrite (ℓ : LeafLog S I J) (m : Fin J.actions.length)
    (v : Circuit S I J.actions[m].arg) :
    (ℓ.markWrite m v).wrVal O leaves R env resets vals =
      updateAt (β := fun k => Option J.actions[k].arg.denote) (ℓ.wrVal O leaves R env resets vals) m
        (some ⟪v⟫) := by
  funext k
  by_cases h : k = m
  · subst h; simp [wrVal, LeafLog.markWrite, Table.get_set_const]
  · simp [wrVal, LeafLog.markWrite, Table.get_set_const, h, updateAt_ne _ _ h]

end LeafLog

theorem RegLog.ext' {τ : Ty} {a b : RegLog τ} (h0 : a.rd0 = b.rd0) (h1 : a.rd1 = b.rd1)
    (h2 : a.wr0 = b.wr0) (h3 : a.wr1 = b.wr1) : a = b := by
  cases a; cases b; simp_all

theorem MemLog.ext' {m : Mem} {a b : MemLog m} (h0 : a.rd0 = b.rd0) (h1 : a.rd1 = b.rd1)
    (h2 : a.wr0 = b.wr0) (h3 : a.wr1 = b.wr1) : a = b := by
  cases a; cases b; simp_all

namespace Leaf

/-! A register's and a memory's evaluated log, field by field
(`LeafLog.regLog`, `LeafLog.memLog`). A register's data is `r.ty.denote`,
which a hardware log's `data` circuit has only up to unfolding
`Reg.iface`, so these are proved from the lemmas about `LeafLog.rdVal`
and `LeafLog.wrVal` field by field, after `dsimp`, which unfolds what
`simp` would not. -/

section RegFields

variable {r : Reg} (ℓ : LeafLog S I r.iface)

theorem _root_.Tuna.Reg.iface_values_length (r : Reg) : r.iface.values.length = 2 := rfl
theorem _root_.Tuna.Reg.iface_actions_length (r : Reg) : r.iface.actions.length = 2 := rfl
theorem _root_.Tuna.Mem.iface_values_length (m : Mem) : m.iface.values.length = 2 := rfl
theorem _root_.Tuna.Mem.iface_actions_length (m : Mem) : m.iface.actions.length = 2 := rfl

theorem reg_rd0 : (ℓ.regLog O leaves R env resets vals).rd0 = true ↔ ⟪ℓ.rd (r.rd .p0)⟫ = 1#1 :=
  LeafLog.rdVal_eq_true ℓ (r.rd .p0)

theorem reg_rd1 : (ℓ.regLog O leaves R env resets vals).rd1 = true ↔ ⟪ℓ.rd (r.rd .p1)⟫ = 1#1 :=
  LeafLog.rdVal_eq_true ℓ (r.rd .p1)

theorem reg_wr0_isSome :
    (ℓ.regLog O leaves R env resets vals).wr0.isSome = true ↔ ⟪ℓ.wr (r.wr .p0)⟫ = 1#1 :=
  LeafLog.wrVal_isSome ℓ (r.wr .p0)

theorem reg_wr1_isSome :
    (ℓ.regLog O leaves R env resets vals).wr1.isSome = true ↔ ⟪ℓ.wr (r.wr .p1)⟫ = 1#1 :=
  LeafLog.wrVal_isSome ℓ (r.wr .p1)

theorem reg_wr0_eq_none :
    (ℓ.regLog O leaves R env resets vals).wr0 = none ↔ ¬⟪ℓ.wr (r.wr .p0)⟫ = 1#1 :=
  LeafLog.wrVal_eq_none ℓ (r.wr .p0)

theorem reg_wr1_eq_none :
    (ℓ.regLog O leaves R env resets vals).wr1 = none ↔ ¬⟪ℓ.wr (r.wr .p1)⟫ = 1#1 :=
  LeafLog.wrVal_eq_none ℓ (r.wr .p1)

theorem reg_wr0 : (ℓ.regLog O leaves R env resets vals).wr0 =
    if ⟪ℓ.wr (r.wr .p0)⟫ = 1#1 then
      some (Circuit.eval (τ := r.ty) O leaves R env resets vals (ℓ.data (r.wr .p0)))
    else none := rfl

theorem reg_wr1 : (ℓ.regLog O leaves R env resets vals).wr1 =
    if ⟪ℓ.wr (r.wr .p1)⟫ = 1#1 then
      some (Circuit.eval (τ := r.ty) O leaves R env resets vals (ℓ.data (r.wr .p1)))
    else none := rfl

theorem reg_markRead0 (h : 0 < r.iface.values.length) :
    (ℓ.markRead ⟨0, h⟩).regLog O leaves R env resets vals =
      { ℓ.regLog O leaves R env resets vals with rd0 := true } := by
  apply RegLog.ext' <;> dsimp only [LeafLog.regLog] <;>
    first | rfl | (rw [LeafLog.rdVal_markRead]; simp [Fin.ext_iff]) |
      (rw [LeafLog.wrVal_markWrite]; simp [updateAt, Fin.ext_iff])

theorem reg_markRead1 (h : 1 < r.iface.values.length) :
    (ℓ.markRead ⟨1, h⟩).regLog O leaves R env resets vals =
      { ℓ.regLog O leaves R env resets vals with rd1 := true } := by
  apply RegLog.ext' <;> dsimp only [LeafLog.regLog] <;>
    first | rfl | (rw [LeafLog.rdVal_markRead]; simp [Fin.ext_iff]) |
      (rw [LeafLog.wrVal_markWrite]; simp [updateAt, Fin.ext_iff])

theorem reg_markWrite0 (h : 0 < r.iface.actions.length)
    (v : Circuit S I r.iface.actions[(⟨0, h⟩ : Fin _)].arg) :
    (ℓ.markWrite ⟨0, h⟩ v).regLog O leaves R env resets vals =
      { ℓ.regLog O leaves R env resets vals with wr0 := some ⟪v⟫ } := by
  apply RegLog.ext' <;> dsimp only [LeafLog.regLog] <;>
    first | rfl | (rw [LeafLog.rdVal_markRead]; simp [Fin.ext_iff]) |
      (rw [LeafLog.wrVal_markWrite]; simp [updateAt, Fin.ext_iff])

theorem reg_markWrite1 (h : 1 < r.iface.actions.length)
    (v : Circuit S I r.iface.actions[(⟨1, h⟩ : Fin _)].arg) :
    (ℓ.markWrite ⟨1, h⟩ v).regLog O leaves R env resets vals =
      { ℓ.regLog O leaves R env resets vals with wr1 := some ⟪v⟫ } := by
  apply RegLog.ext' <;> dsimp only [LeafLog.regLog] <;>
    first | rfl | (rw [LeafLog.rdVal_markRead]; simp [Fin.ext_iff]) |
      (rw [LeafLog.wrVal_markWrite]; simp [updateAt, Fin.ext_iff])

end RegFields

section MemFields

variable {m : Mem} (ℓ : LeafLog S I m.iface)

theorem mem_rd0 : (ℓ.memLog O leaves R env resets vals).rd0 = true ↔ ⟪ℓ.rd (m.rd .p0)⟫ = 1#1 :=
  LeafLog.rdVal_eq_true ℓ (m.rd .p0)

theorem mem_rd1 : (ℓ.memLog O leaves R env resets vals).rd1 = true ↔ ⟪ℓ.rd (m.rd .p1)⟫ = 1#1 :=
  LeafLog.rdVal_eq_true ℓ (m.rd .p1)

theorem mem_wr0_isSome :
    (ℓ.memLog O leaves R env resets vals).wr0.isSome = true ↔ ⟪ℓ.wr (m.wr .p0)⟫ = 1#1 := by
  exact (isSome_map_iff _ _).trans (LeafLog.wrVal_isSome ℓ (m.wr .p0))

theorem mem_wr1_isSome :
    (ℓ.memLog O leaves R env resets vals).wr1.isSome = true ↔ ⟪ℓ.wr (m.wr .p1)⟫ = 1#1 := by
  exact (isSome_map_iff _ _).trans (LeafLog.wrVal_isSome ℓ (m.wr .p1))

theorem mem_wr0_eq_none :
    (ℓ.memLog O leaves R env resets vals).wr0 = none ↔ ¬⟪ℓ.wr (m.wr .p0)⟫ = 1#1 := by
  rw [← mem_wr0_isSome]; simp

theorem mem_wr1_eq_none :
    (ℓ.memLog O leaves R env resets vals).wr1 = none ↔ ¬⟪ℓ.wr (m.wr .p1)⟫ = 1#1 := by
  rw [← mem_wr1_isSome]; simp

theorem mem_wr0 : (ℓ.memLog O leaves R env resets vals).wr0 =
    if ⟪ℓ.wr (m.wr .p0)⟫ = 1#1 then
      some (m.splitWrite
        (Circuit.eval (τ := .bits (m.addr + m.data)) O leaves R env resets vals
          (ℓ.data (m.wr .p0))))
    else none := by
  simp only [LeafLog.memLog, LeafLog.wrVal]
  split <;> rfl

theorem mem_markRead0 (h : 0 < m.iface.values.length) :
    (ℓ.markRead ⟨0, h⟩).memLog O leaves R env resets vals =
      { ℓ.memLog O leaves R env resets vals with rd0 := true } := by
  apply MemLog.ext' <;> dsimp only [LeafLog.memLog] <;>
    first | rfl | (rw [LeafLog.rdVal_markRead]; simp [Fin.ext_iff]) |
      (rw [LeafLog.wrVal_markWrite]; simp [updateAt, Fin.ext_iff])

theorem mem_markRead1 (h : 1 < m.iface.values.length) :
    (ℓ.markRead ⟨1, h⟩).memLog O leaves R env resets vals =
      { ℓ.memLog O leaves R env resets vals with rd1 := true } := by
  apply MemLog.ext' <;> dsimp only [LeafLog.memLog] <;>
    first | rfl | (rw [LeafLog.rdVal_markRead]; simp [Fin.ext_iff]) |
      (rw [LeafLog.wrVal_markWrite]; simp [updateAt, Fin.ext_iff])

theorem mem_markWrite0 (h : 0 < m.iface.actions.length)
    (v : Circuit S I m.iface.actions[(⟨0, h⟩ : Fin _)].arg) :
    (ℓ.markWrite ⟨0, h⟩ v).memLog O leaves R env resets vals =
      { ℓ.memLog O leaves R env resets vals with wr0 := some (m.splitWrite ⟪v⟫) } := by
  apply MemLog.ext' <;> dsimp only [LeafLog.memLog] <;>
    first | rfl | (rw [LeafLog.rdVal_markRead]; simp [Fin.ext_iff]) |
      (rw [LeafLog.wrVal_markWrite]; simp [updateAt, Fin.ext_iff])

theorem mem_markWrite1 (h : 1 < m.iface.actions.length)
    (v : Circuit S I m.iface.actions[(⟨1, h⟩ : Fin _)].arg) :
    (ℓ.markWrite ⟨1, h⟩ v).memLog O leaves R env resets vals =
      { ℓ.memLog O leaves R env resets vals with wr1 := some (m.splitWrite ⟪v⟫) } := by
  apply MemLog.ext' <;> dsimp only [LeafLog.memLog] <;>
    first | rfl | (rw [LeafLog.rdVal_markRead]; simp [Fin.ext_iff]) |
      (rw [LeafLog.wrVal_markWrite]; simp [updateAt, Fin.ext_iff])

end MemFields

section ExternFields

variable {e : String} {J : Interface} {args : ExternArgs} (ℓ : LeafLog S I J)

/-- An extern's evaluated log, after a value call or an action call
(`ExternLog.markRead`, `ExternLog.markWrite`). -/
theorem extern_markRead (m : Fin J.values.length) :
    ev[extern e J args] (ℓ.markRead m) = ExternLog.markRead (ev[extern e J args] ℓ) m := by
  refine ExternLog.ext (funext fun k => ?_) rfl
  show (ℓ.markRead m).rdVal O leaves R env resets vals k =
    updateAt (ℓ.rdVal O leaves R env resets vals) m true k
  rw [LeafLog.rdVal_markRead]
  by_cases h : k = m
  · subst h; simp
  · simp [updateAt_ne _ _ h, h]

theorem extern_markWrite (m : Fin J.actions.length) (v : Circuit S I J.actions[m].arg) :
    ev[extern e J args] (ℓ.markWrite m v) = ExternLog.markWrite (ev[extern e J args] ℓ) m ⟪v⟫ :=
  ExternLog.ext rfl (LeafLog.wrVal_markWrite ℓ m v)

end ExternFields

theorem evalLog_empty {J : Interface} (l : Leaf J) :
    ev[l] LeafLog.empty = Module.Log.empty l.toModule := by
  cases l with
  | reg r =>
    show (LeafLog.empty : LeafLog S I r.iface).regLog O leaves R env resets vals = RegLog.empty
    apply RegLog.ext' <;> simp [reg_wr0_eq_none, reg_wr1_eq_none, LeafLog.empty, RegLog.empty,
      ← Bool.not_eq_true, reg_rd0, reg_rd1]
  | mem m =>
    show (LeafLog.empty : LeafLog S I m.iface).memLog O leaves R env resets vals = MemLog.empty
    apply MemLog.ext' <;> simp [mem_wr0_eq_none, mem_wr1_eq_none, LeafLog.empty, MemLog.empty,
      ← Bool.not_eq_true, mem_rd0, mem_rd1]
  | extern e J args =>
    exact ExternLog.ext (funext fun m => LeafLog.rdVal_empty m)
      (funext fun k => LeafLog.wrVal_empty k)
  | rst _ _ => rfl
  | childless body h => funext j; exact j.elim0

theorem evalLog_merge {J : Interface} (l : Leaf J) (A B : LeafLog S I J) :
    ev[l] (A.merge B) = Module.Log.append (M := l.toModule) (ev[l] A) (ev[l] B) := by
  cases l with
  | reg r =>
    show (A.merge B).regLog O leaves R env resets vals =
      (A.regLog O leaves R env resets vals).append (B.regLog O leaves R env resets vals)
    apply RegLog.ext'
    · exact LeafLog.rdVal_merge A B (r.rd .p0)
    · exact LeafLog.rdVal_merge A B (r.rd .p1)
    · exact LeafLog.wrVal_merge A B (r.wr .p0)
    · exact LeafLog.wrVal_merge A B (r.wr .p1)
  | mem m =>
    show (A.merge B).memLog O leaves R env resets vals =
      (A.memLog O leaves R env resets vals).append (B.memLog O leaves R env resets vals)
    apply MemLog.ext'
    · exact LeafLog.rdVal_merge A B (m.rd .p0)
    · exact LeafLog.rdVal_merge A B (m.rd .p1)
    · simp only [LeafLog.memLog, MemLog.append, LeafLog.wrVal_merge]
      exact option_map_or _ _ _
    · simp only [LeafLog.memLog, MemLog.append, LeafLog.wrVal_merge]
      exact option_map_or _ _ _
  | extern e J args =>
    exact ExternLog.ext (funext fun m => LeafLog.rdVal_merge A B m)
      (funext fun k => LeafLog.wrVal_merge A B k)
  | rst _ _ => rfl
  | childless body h => funext j; exact j.elim0

/-- The one-hot merge evaluates to `A ++ B` if `f` holds and to `A`
otherwise, when `A`'s data is `0` where it does not write and `B` may
follow `A` (so that it writes no port `A` writes). -/
theorem evalLog_mergeGated {J : Interface} (l : Leaf J) (f : Circuit S I .bool)
    (A B : LeafLog S I J) (hz : ∀ m, ¬⟪A.wr m⟫ = 1#1 → ⟪A.data m⟫ = 0)
    (hw : ⟪f⟫ = 1#1 → l.Wf (ev[l] A) (ev[l] B)) :
    ev[l] (A.mergeGated f B) =
      if ⟪f⟫ = 1#1 then Module.Log.append (M := l.toModule) (ev[l] A) (ev[l] B) else ev[l] A := by
  cases l with
  | reg r =>
    have hw' : ⟪f⟫ = 1#1 → RegLog.Wf (A.regLog O leaves R env resets vals)
        (B.regLog O leaves R env resets vals) := hw
    have hd0 : ⟪f⟫ = 1#1 → ⟪B.wr (r.wr .p0)⟫ = 1#1 → ¬⟪A.wr (r.wr .p0)⟫ = 1#1 := fun hf hb =>
      (reg_wr0_eq_none A).mp ((hw' hf).2.1 ((reg_wr0_isSome B).mpr hb)).1
    have hd1 : ⟪f⟫ = 1#1 → ⟪B.wr (r.wr .p1)⟫ = 1#1 → ¬⟪A.wr (r.wr .p1)⟫ = 1#1 := fun hf hb =>
      (reg_wr1_eq_none A).mp ((hw' hf).2.2 (Or.inr ((reg_wr1_isSome B).mpr hb)))
    show (A.mergeGated f B).regLog O leaves R env resets vals =
      if ⟪f⟫ = 1#1 then
        (A.regLog O leaves R env resets vals).append (B.regLog O leaves R env resets vals)
      else A.regLog O leaves R env resets vals
    by_cases hf : ⟪f⟫ = 1#1 <;> simp only [hf, ↓reduceIte] <;> apply RegLog.ext' <;>
      first
      | exact (LeafLog.rdVal_mergeGated f A B _).trans (by simp only [hf, ↓reduceIte]; rfl)
      | exact (LeafLog.wrVal_mergeGated f A B _ (hz _) hd0).trans
          (by simp only [hf, ↓reduceIte]; rfl)
      | exact (LeafLog.wrVal_mergeGated f A B _ (hz _) hd1).trans
          (by simp only [hf, ↓reduceIte]; rfl)
  | mem m =>
    have hw' : ⟪f⟫ = 1#1 → MemLog.Wf (A.memLog O leaves R env resets vals)
        (B.memLog O leaves R env resets vals) := hw
    have hd0 : ⟪f⟫ = 1#1 → ⟪B.wr (m.wr .p0)⟫ = 1#1 → ¬⟪A.wr (m.wr .p0)⟫ = 1#1 := fun hf hb =>
      (mem_wr0_eq_none A).mp ((hw' hf).2.1 ((mem_wr0_isSome B).mpr hb)).1
    have hd1 : ⟪f⟫ = 1#1 → ⟪B.wr (m.wr .p1)⟫ = 1#1 → ¬⟪A.wr (m.wr .p1)⟫ = 1#1 := fun hf hb =>
      (mem_wr1_eq_none A).mp ((hw' hf).2.2 (Or.inr ((mem_wr1_isSome B).mpr hb)))
    show (A.mergeGated f B).memLog O leaves R env resets vals =
      if ⟪f⟫ = 1#1 then
        (A.memLog O leaves R env resets vals).append (B.memLog O leaves R env resets vals)
      else A.memLog O leaves R env resets vals
    by_cases hf : ⟪f⟫ = 1#1 <;> simp only [hf, ↓reduceIte] <;> apply MemLog.ext' <;>
      first
      | exact (LeafLog.rdVal_mergeGated f A B _).trans (by simp only [hf, ↓reduceIte]; rfl)
      | (simp only [LeafLog.memLog, MemLog.append, LeafLog.wrVal_mergeGated f A B _ (hz _) hd0,
          LeafLog.wrVal_mergeGated f A B _ (hz _) hd1, hf, ↓reduceIte] <;>
         first | rfl | exact option_map_or _ _ _)
  | extern e J args =>
    have hw' : ⟪f⟫ = 1#1 → ExternLog.Wf (I := J)
        ⟨A.rdVal O leaves R env resets vals, A.wrVal O leaves R env resets vals⟩
        ⟨B.rdVal O leaves R env resets vals, B.wrVal O leaves R env resets vals⟩ := hw
    have hd : ∀ k, ⟪f⟫ = 1#1 → ⟪B.wr k⟫ = 1#1 → ¬⟪A.wr k⟫ = 1#1 := fun k hf hb =>
      (LeafLog.wrVal_eq_none A k).mp
        ((hw' hf).2 k ((LeafLog.wrVal_isSome B k).mpr hb) k (Nat.le_refl _))
    by_cases hf : ⟪f⟫ = 1#1 <;> simp only [hf, ↓reduceIte] <;>
      exact ExternLog.ext
        (funext fun m =>
          (LeafLog.rdVal_mergeGated f A B m).trans (by simp only [hf, ↓reduceIte]; rfl))
        (funext fun k => (LeafLog.wrVal_mergeGated f A B k (hz k) (hd k)).trans
          (by simp only [hf, ↓reduceIte]; rfl))
  | rst _ _ => split <;> rfl
  | childless body h => split <;> (funext j; exact j.elim0)

theorem evalLog_mux {J : Interface} (l : Leaf J) (c : Circuit S I .bool) (A B : LeafLog S I J) :
    ev[l] (A.mux c B) = if ⟪c⟫ = 1#1 then ev[l] A else ev[l] B := by
  by_cases hc : ⟪c⟫ = 1#1
  · rw [ite_eq_left hc]
    cases l with
    | reg r =>
      show (A.mux c B).regLog O leaves R env resets vals = A.regLog O leaves R env resets vals
      simp [LeafLog.regLog, hc]
    | mem m =>
      show (A.mux c B).memLog O leaves R env resets vals = A.memLog O leaves R env resets vals
      simp [LeafLog.memLog, hc]
    | extern e J args =>
      exact ExternLog.ext (funext fun m => (LeafLog.rdVal_mux c A B m).trans (ite_eq_left hc))
        (funext fun k => (LeafLog.wrVal_mux c A B k).trans (ite_eq_left hc))
    | rst _ _ => rfl
    | childless body h => funext j; exact j.elim0
  · rw [ite_eq_right hc]
    cases l with
    | reg r =>
      show (A.mux c B).regLog O leaves R env resets vals = B.regLog O leaves R env resets vals
      simp [LeafLog.regLog, hc]
    | mem m =>
      show (A.mux c B).memLog O leaves R env resets vals = B.memLog O leaves R env resets vals
      simp [LeafLog.memLog, hc]
    | extern e J args =>
      exact ExternLog.ext (funext fun m => (LeafLog.rdVal_mux c A B m).trans (ite_eq_right hc))
        (funext fun k => (LeafLog.wrVal_mux c A B k).trans (ite_eq_right hc))
    | rst _ _ => rfl
    | childless body h => funext j; exact j.elim0

theorem rises_refl {J : Interface} (l : Leaf J) (a : l.Log) : l.Rises a a := by
  cases l <;> simp [Rises, RegLog.Rises, MemLog.Rises, ExternLog.Rises]

theorem rises_trans {J : Interface} (l : Leaf J) {a b c : l.Log} (hab : l.Rises a b)
    (hbc : l.Rises b c) : l.Rises a c := by
  cases l <;> simp only [Rises, RegLog.Rises, MemLog.Rises, ExternLog.Rises] at hab hbc ⊢ <;>
    grind

/-- `Wf L` is antitone along `Rises`: a log with fewer flags conflicts with
less. -/
theorem wf_of_rises {J : Interface} (l : Leaf J) {L ℓ ℓ' : l.Log} (h : l.Rises ℓ ℓ')
    (hw : l.Wf L ℓ') : l.Wf L ℓ := by
  cases l <;>
    simp only [Rises, RegLog.Rises, MemLog.Rises, ExternLog.Rises, Wf, RegLog.Wf, MemLog.Wf,
      ExternLog.Wf] at h hw ⊢ <;>
    grind

/-- The empty log may follow any. -/
theorem wf_empty {J : Interface} (l : Leaf J) (L : l.Log) : l.Wf L (Module.Log.empty l.toModule) := by
  cases l <;> simp [Wf, RegLog.Wf, MemLog.Wf, ExternLog.Wf, Module.Log.empty, toModule,
    RegLog.empty, MemLog.empty, ExternLog.empty]

/-- Any log may follow the empty one. -/
theorem wf_of_empty {J : Interface} (l : Leaf J) (ℓ : l.Log) :
    l.Wf (Module.Log.empty l.toModule) ℓ := by
  cases l <;> simp [Wf, RegLog.Wf, MemLog.Wf, ExternLog.Wf, Module.Log.empty, toModule,
    RegLog.empty, MemLog.empty, ExternLog.empty]

/-- A log that writes nothing may follow one that writes nothing: every
check of Figure 5 asks for a write of one or the other. -/
theorem wf_of_readOnly {J : Interface} (l : Leaf J) {L ℓ : l.Log}
    (hL : Module.Log.ReadOnly (M := l.toModule) L) (hℓ : Module.Log.ReadOnly (M := l.toModule) ℓ) :
    l.Wf L ℓ := by
  cases l with
  | reg r =>
    have hL' : L.wr0 = none ∧ L.wr1 = none := RegLog.dropReads_eq_iff.mp hL
    have hℓ' : ℓ.wr0 = none ∧ ℓ.wr1 = none := RegLog.dropReads_eq_iff.mp hℓ
    simp_all [Wf, RegLog.Wf]
  | mem m =>
    have hL' : L.wr0 = none ∧ L.wr1 = none := MemLog.dropReads_eq_iff.mp hL
    have hℓ' : ℓ.wr0 = none ∧ ℓ.wr1 = none := MemLog.dropReads_eq_iff.mp hℓ
    simp_all [Wf, MemLog.Wf]
  | extern e J args =>
    have hL' : ∀ k, L.wr k = none := congrFun (ExternLog.dropReads_eq_iff.mp hL)
    have hℓ' : ∀ k, ℓ.wr k = none := congrFun (ExternLog.dropReads_eq_iff.mp hℓ)
    simp_all [Wf, ExternLog.Wf]
  | rst _ _ => trivial
  | childless body h => trivial

/-- `Leaf.wf` computes `Wf`. -/
theorem eval_wf {J : Interface} (l : Leaf J) (L ℓ : LeafLog S I J) :
    ⟪l.wf L ℓ⟫ = 1#1 ↔ l.Wf (ev[l] L) (ev[l] ℓ) := by
  cases l with
  | reg r =>
    show _ ↔ RegLog.Wf (L.regLog O leaves R env resets vals) (ℓ.regLog O leaves R env resets vals)
    simp only [wf, portsWf, RegLog.Wf, Circuit.eval_andS_eq_one,
      Circuit.eval_impliesS_eq_one, Circuit.eval_notS_eq_one, Circuit.eval_orS_eq_one,
      reg_rd0, reg_rd1, reg_wr0_isSome, reg_wr1_isSome, reg_wr0_eq_none, reg_wr1_eq_none,
      Bool.eq_false_iff, ne_eq]
    grind
  | mem m =>
    show _ ↔ MemLog.Wf (L.memLog O leaves R env resets vals) (ℓ.memLog O leaves R env resets vals)
    simp only [wf, portsWf, MemLog.Wf, Circuit.eval_andS_eq_one,
      Circuit.eval_impliesS_eq_one, Circuit.eval_notS_eq_one, Circuit.eval_orS_eq_one,
      mem_rd0, mem_rd1, mem_wr0_isSome, mem_wr1_isSome, mem_wr0_eq_none, mem_wr1_eq_none,
      Bool.eq_false_iff, ne_eq]
    grind
  | extern e J args =>
    show _ ↔ ExternLog.Wf (I := J)
      ⟨L.rdVal O leaves R env resets vals, L.wrVal O leaves R env resets vals⟩
      ⟨ℓ.rdVal O leaves R env resets vals, ℓ.wrVal O leaves R env resets vals⟩
    simp only [wf, ExternLog.Wf, actionsFrom, Circuit.eval_andS_eq_one, Circuit.eval_allS_eq_one,
      Circuit.eval_impliesS_eq_one, Circuit.eval_notS_eq_one, List.mem_finRange, List.mem_filter,
      true_and, decide_eq_true_eq, true_implies, LeafLog.rdVal_eq_true, LeafLog.wrVal_isSome,
      LeafLog.wrVal_eq_none]
  | rst _ _ => simp [wf, Wf]
  | childless body h => simp [wf, Wf]

end Leaf

namespace HwLog

theorem eval_empty :
    HwLog.eval O leaves R env resets vals (HwLog.empty : HwLog S I) = Body.ChildLog.empty := by
  funext j
  simp [HwLog.eval, HwLog.empty, Leaf.evalLog_empty, Body.ChildLog.empty]

/-- The scheduler's one-hot merge (`HwLog.mergeGated`) evaluates to
`A ++ B` if `f` holds, `A` otherwise, when `A`'s data wires are `0` where
their flags are and `B` may follow `A`: at most one write of a port
survives, so the OR of the data is that write's. -/
theorem eval_mergeGated {f : Circuit S I .bool} {A B : HwLog S I}
    (hz : HwLog.DataZero O leaves R env resets vals A)
    (hw : ⟪f⟫ = 1#1 → HwLog.Wf leaves (HwLog.eval O leaves R env resets vals A)
      (HwLog.eval O leaves R env resets vals B)) :
    HwLog.eval O leaves R env resets vals (A.mergeGated f B) =
      if ⟪f⟫ = 1#1 then
        Body.ChildLog.append (HwLog.eval O leaves R env resets vals A)
          (HwLog.eval O leaves R env resets vals B)
      else HwLog.eval O leaves R env resets vals A := by
  have h : ∀ j, HwLog.eval O leaves R env resets vals (A.mergeGated f B) j =
      if ⟪f⟫ = 1#1 then Module.Log.append (M := (leaves j).toModule) (ev[leaves j] (A j))
        (ev[leaves j] (B j)) else ev[leaves j] (A j) := fun j =>
    by simpa only [HwLog.eval, HwLog.mergeGated, Table.get_ofFn] using
      Leaf.evalLog_mergeGated (leaves j) f (A j) (B j) (hz j) (fun h => hw h j)
  funext j
  rw [h j]
  by_cases hf : ⟪f⟫ = 1#1 <;> simp only [hf, ↓reduceIte] <;> rfl

/-- The one-hot merge keeps data wires `0` wherever their flags are `0`. -/
theorem dataZero_mergeGated {f : Circuit S I .bool} {A B : HwLog S I}
    (hz : HwLog.DataZero O leaves R env resets vals A) :
    HwLog.DataZero O leaves R env resets vals (A.mergeGated f B) := fun j m => by
  simpa only [HwLog.mergeGated, Table.get_ofFn] using
    LeafLog.data_mergeGated f (A j) (B j) m (hz j m)

/-- The empty log's data wires are all `0`. -/
theorem dataZero_empty : HwLog.DataZero O leaves R env resets vals (HwLog.empty : HwLog S I) :=
  fun j m _ => by simp [HwLog.empty, LeafLog.empty]

theorem eval_mux (c : Circuit S I .bool) (A B : HwLog S I) :
    HwLog.eval O leaves R env resets vals (HwLog.mux c A B) =
      if ⟪c⟫ = 1#1 then HwLog.eval O leaves R env resets vals A
      else HwLog.eval O leaves R env resets vals B := by
  funext j
  by_cases hc : ⟪c⟫ = 1#1 <;> simp [HwLog.eval, HwLog.mux, Leaf.evalLog_mux, hc]

theorem eval_merge (A B : HwLog S I) :
    HwLog.eval O leaves R env resets vals (A.merge B) =
      Body.ChildLog.append (HwLog.eval O leaves R env resets vals A)
        (HwLog.eval O leaves R env resets vals B) := by
  funext j
  simp [HwLog.eval, HwLog.merge, Leaf.evalLog_merge, Body.ChildLog.append]

/-- The scheduler's merge (`HwLog.mergeWith`), one-hot or Kôika's,
evaluates to `A ++ B` if `f` holds, `A` otherwise, under the hypotheses of
`eval_mergeGated`, which Kôika's needs neither of. -/
theorem eval_mergeWith {onehot : Bool} {f : Circuit S I .bool} {A B : HwLog S I}
    (hz : HwLog.DataZero O leaves R env resets vals A)
    (hw : ⟪f⟫ = 1#1 → HwLog.Wf leaves (HwLog.eval O leaves R env resets vals A)
      (HwLog.eval O leaves R env resets vals B)) :
    HwLog.eval O leaves R env resets vals (HwLog.mergeWith onehot f A B) =
      if ⟪f⟫ = 1#1 then
        Body.ChildLog.append (HwLog.eval O leaves R env resets vals A)
          (HwLog.eval O leaves R env resets vals B)
      else HwLog.eval O leaves R env resets vals A := by
  cases onehot
  · simp only [HwLog.mergeWith, Bool.false_eq_true, ↓reduceIte, eval_mux, eval_merge]
  · exact eval_mergeGated hz hw

/-- Either merge keeps data wires `0` wherever their flags are `0`. -/
theorem dataZero_mergeWith {onehot : Bool} {f : Circuit S I .bool} {A B : HwLog S I}
    (hz : HwLog.DataZero O leaves R env resets vals A) :
    HwLog.DataZero O leaves R env resets vals (HwLog.mergeWith onehot f A B) := by
  cases onehot
  · intro j m
    simpa only [HwLog.mergeWith, Bool.false_eq_true, ↓reduceIte, HwLog.mux, HwLog.merge,
      Table.get_ofFn] using LeafLog.data_mux_merge f (A j) (B j) m (hz j m)
  · exact dataZero_mergeGated hz

theorem eval_set (ℓ : HwLog S I) (j : Fin S.length) (v : LeafLog S I S[j].2) :
    HwLog.eval O leaves R env resets vals (ℓ.set j v) =
      updateAt (HwLog.eval O leaves R env resets vals ℓ) j (ev[leaves j] v) := by
  funext k
  simp only [HwLog.eval, Table.get_set]
  by_cases h : k = j
  · subst h; simp
  · simp [updateAt_ne _ _ h, HwLog.eval]

theorem eval_wf (L ℓ : HwLog S I) :
    ⟪HwLog.wf leaves L ℓ⟫ = 1#1 ↔
      HwLog.Wf leaves (HwLog.eval O leaves R env resets vals L)
        (HwLog.eval O leaves R env resets vals ℓ) := by
  simp only [HwLog.wf, Circuit.eval_allS_eq_one, List.mem_finRange, true_implies, HwLog.Wf,
    HwLog.eval, Leaf.eval_wf]

/-- `wfWith` computes `Wf` at every leaf it does not skip. -/
theorem eval_wfWith (skip : Fin S.length → Bool) (L ℓ : HwLog S I) :
    ⟪HwLog.wfWith leaves skip L ℓ⟫ = 1#1 ↔
      ∀ j, skip j = false → (leaves j).Wf (HwLog.eval O leaves R env resets vals L j)
        (HwLog.eval O leaves R env resets vals ℓ j) := by
  simp only [HwLog.wfWith, Circuit.eval_allS_eq_one, List.mem_finRange, true_implies]
  refine forall_congr' fun j => ?_
  cases skip j <;> simp [Leaf.eval_wf, HwLog.eval]

theorem rises_refl (a : Body.ChildLog (fun j => (leaves j).toModule)) : HwLog.Rises leaves a a :=
  fun j => (leaves j).rises_refl (a j)

theorem rises_trans {a b c : Body.ChildLog (fun j => (leaves j).toModule)}
    (hab : HwLog.Rises leaves a b) (hbc : HwLog.Rises leaves b c) : HwLog.Rises leaves a c :=
  fun j => (leaves j).rises_trans (hab j) (hbc j)

theorem wf_of_rises {L ℓ ℓ' : Body.ChildLog (fun j => (leaves j).toModule)}
    (h : HwLog.Rises leaves ℓ ℓ') (hw : HwLog.Wf leaves L ℓ') : HwLog.Wf leaves L ℓ :=
  fun j => (leaves j).wf_of_rises (h j) (hw j)

theorem wf_empty (L : Body.ChildLog (fun j => (leaves j).toModule)) :
    HwLog.Wf leaves L Body.ChildLog.empty :=
  fun j => (leaves j).wf_empty (L j)

end HwLog

/-! ### Naming a stage's log

The next stage reads a stage's log by name (`HwLog.named`): its wires'
values (`HwLog.vals`) are what the names evaluate to, so the log as named,
in the values after the stage, evaluates as the stage's log in the values
before it. -/

/-- A Boolean read back from whether it is `1`. -/
theorem ofBool_decide_eq_one (x : BitVec 1) : BitVec.ofBool (decide (x = 1#1)) = x := by
  rcases Ty.bool_cases x with rfl | rfl <;> decide

/-- Two hardware logs whose wires evaluate alike, each in its own values
of the previous log, evaluate to the same log. -/
theorem Leaf.evalLog_congr {J : Interface} (l : Leaf J) {v₁ v₂ : LogVals S} {A B : LeafLog S I J}
    (hrd : ∀ m, (A.rd m).eval O leaves R env resets v₁ = (B.rd m).eval O leaves R env resets v₂)
    (hwr : ∀ m, (A.wr m).eval O leaves R env resets v₁ = (B.wr m).eval O leaves R env resets v₂)
    (hdata : ∀ m,
      (A.data m).eval O leaves R env resets v₁ = (B.data m).eval O leaves R env resets v₂) :
    l.evalLog O leaves R env resets v₁ A = l.evalLog O leaves R env resets v₂ B := by
  have h1 : A.rdVal O leaves R env resets v₁ = B.rdVal O leaves R env resets v₂ :=
    funext fun m => by simp only [LeafLog.rdVal, hrd]
  have h2 : A.wrVal O leaves R env resets v₁ = B.wrVal O leaves R env resets v₂ :=
    funext fun m => by simp only [LeafLog.wrVal, hwr, hdata]
  cases l <;> simp only [Leaf.evalLog, LeafLog.regLog, LeafLog.memLog, h1, h2] <;> rfl

/-- A write flag of a stage's log as the next stage reads it, in the
values of the stage's log, is the flag in the values before it. -/
theorem HwLog.eval_named_wr {ev : {τ : Ty} → Circuit S I τ → τ.denote}
    (hev : ∀ {τ : Ty} (c : Circuit S I τ), ev c = ⟪c⟫) (L : HwLog S I) (j : Fin S.length)
    (m : Fin S[j].2.actions.length) :
    ((L.named j).wr m).eval O leaves R env resets (L.vals ev) = ⟪(L j).wr m⟫ := by
  simp only [HwLog.named, LeafLog.named, Table.get_ofFn]
  split
  · rename_i h
    obtain ⟨v, hv⟩ := Option.isSome_iff_exists.mp h
    rw [Circuit.eq_of_isConst? hv]; rfl
  · simp only [Circuit.eval, HwLog.vals, LeafLog.vals, Table.get_map, hev]
    exact ofBool_decide_eq_one _

/-- A data wire of a stage's log as the next stage reads it, likewise. -/
theorem HwLog.eval_named_data {ev : {τ : Ty} → Circuit S I τ → τ.denote}
    (hev : ∀ {τ : Ty} (c : Circuit S I τ), ev c = ⟪c⟫) (L : HwLog S I) (j : Fin S.length)
    (m : Fin S[j].2.actions.length) :
    ((L.named j).data m).eval O leaves R env resets (L.vals ev) = ⟪(L j).data m⟫ := by
  simp only [HwLog.named, LeafLog.named, Table.get_ofFn]
  split
  · rename_i h
    obtain ⟨v, hv⟩ := Option.isSome_iff_exists.mp h
    rw [Circuit.eq_of_isConst? hv]; rfl
  · simp only [Circuit.eval, HwLog.vals, LeafLog.vals, Table.get_map, hev]

/-- A stage's log, as the next stage reads it, keeps its data wires `0`
wherever their flags are `0`. -/
theorem HwLog.dataZero_named {ev : {τ : Ty} → Circuit S I τ → τ.denote}
    (hev : ∀ {τ : Ty} (c : Circuit S I τ), ev c = ⟪c⟫) {L : HwLog S I}
    (hz : HwLog.DataZero O leaves R env resets vals L) :
    HwLog.DataZero O leaves R env resets (L.vals ev) L.named := fun j m h => by
  rw [HwLog.eval_named_wr hev] at h
  rw [HwLog.eval_named_data hev]
  exact hz j m h

/-- The log of a stage as the next stage reads it, in the values of the
stage's log, evaluates as the stage's log in the values before it. -/
theorem HwLog.eval_named {ev : {τ : Ty} → Circuit S I τ → τ.denote}
    (hev : ∀ {τ : Ty} (c : Circuit S I τ), ev c = ⟪c⟫) (L : HwLog S I) :
    HwLog.eval O leaves R env resets (L.vals ev) L.named =
      HwLog.eval O leaves R env resets vals L := by
  funext j
  simp only [HwLog.eval, HwLog.named, Table.get_ofFn]
  -- each wire, `rd`, `wr` and `data`: a constant as it was, or its value as named
  apply Leaf.evalLog_congr <;> intro m <;> simp only [LeafLog.named, Table.get_ofFn] <;> split
  all_goals first
    | (rename_i h
       obtain ⟨v, hv⟩ := Option.isSome_iff_exists.mp h
       rw [Circuit.eq_of_isConst? hv]; rfl)
    | (simp only [Circuit.eval, HwLog.vals, LeafLog.vals, Table.get_map, hev]
       try exact ofBool_decide_eq_one _)

end Logs

/-! ## One call of a leaf

What a call of a register's, a memory's or an extern's method does in the
cycle semantics, as a function of its logs (pure lemmas about `RegLog`,
`MemLog` and `ExternLog`), and then that a leaf's call compiles to it. -/

namespace RegLog

variable {τ : Ty}

theorem read0_outcome (name : String) (Rv : τ.denote) (L ℓ : RegLog τ) :
    match read0 name Rv L ℓ with
    | .ok (ℓ', v) => v = Rv ∧ ℓ' = { ℓ with rd0 := true } ∧ (Wf L ℓ' ↔ Wf L ℓ)
    | .error _ => ¬Wf L { ℓ with rd0 := true } := by
  obtain ⟨a0, a1, a2, a3⟩ := L
  cases a2 <;> cases a3 <;> simp [read0, Wf]

theorem read1_outcome (name : String) (Rv : τ.denote) (L ℓ : RegLog τ) :
    match read1 name Rv L ℓ with
    | .ok (ℓ', v) => v = L.wr0.getD Rv ∧ ℓ' = { ℓ with rd1 := true } ∧ (Wf L ℓ' ↔ Wf L ℓ)
    | .error _ => ¬Wf L { ℓ with rd1 := true } := by
  obtain ⟨a0, a1, a2, a3⟩ := L
  cases a3 <;> simp [read1, Wf]

theorem write0_outcome (name : String) (v : τ.denote) (L ℓ : RegLog τ) :
    match write0 name v L ℓ with
    | .ok ℓ' => ℓ' = { ℓ with wr0 := some v } ∧
        (ℓ.wr0 = none ∧ ℓ.wr1 = none ∧ ℓ.rd1 = false) ∧ (Wf L ℓ' ↔ Wf L ℓ)
    | .error _ => ¬(ℓ.wr0 = none ∧ ℓ.wr1 = none ∧ ℓ.rd1 = false) ∨
        ¬Wf L { ℓ with wr0 := some v } := by
  obtain ⟨a0, a1, a2, a3⟩ := L
  obtain ⟨b0, b1, b2, b3⟩ := ℓ
  cases a1 <;> cases a2 <;> cases a3 <;> cases b1 <;> cases b2 <;> cases b3 <;>
    simp [write0, append, Wf]

theorem write1_outcome (name : String) (v : τ.denote) (L ℓ : RegLog τ) :
    match write1 name v L ℓ with
    | .ok ℓ' => ℓ' = { ℓ with wr1 := some v } ∧ ℓ.wr1 = none ∧ (Wf L ℓ' ↔ Wf L ℓ)
    | .error _ => ¬ℓ.wr1 = none ∨ ¬Wf L { ℓ with wr1 := some v } := by
  obtain ⟨a0, a1, a2, a3⟩ := L
  obtain ⟨b0, b1, b2, b3⟩ := ℓ
  cases a3 <;> cases b3 <;> simp [write1, append, Wf]

end RegLog

namespace MemLog

variable {m : Mem}

theorem read0_outcome (name : String) (Rv : m.Contents) (ad : BitVec m.addr) (L ℓ : MemLog m) :
    match read0 name Rv ad L ℓ with
    | .ok (ℓ', v) => v = Rv ad ∧ ℓ' = { ℓ with rd0 := true } ∧ (Wf L ℓ' ↔ Wf L ℓ)
    | .error _ => ¬Wf L { ℓ with rd0 := true } := by
  obtain ⟨a0, a1, a2, a3⟩ := L
  cases a2 <;> cases a3 <;> simp [read0, Wf]

theorem read1_outcome (name : String) (Rv : m.Contents) (ad : BitVec m.addr) (L ℓ : MemLog m) :
    match read1 name Rv ad L ℓ with
    | .ok (ℓ', v) => v = forward Rv ad L ∧ ℓ' = { ℓ with rd1 := true } ∧ (Wf L ℓ' ↔ Wf L ℓ)
    | .error _ => ¬Wf L { ℓ with rd1 := true } := by
  obtain ⟨a0, a1, a2, a3⟩ := L
  cases a3 <;> simp [read1, Wf]

theorem write0_outcome (name : String) (w : BitVec m.addr × BitVec m.data) (L ℓ : MemLog m) :
    match write0 name w L ℓ with
    | .ok ℓ' => ℓ' = { ℓ with wr0 := some w } ∧
        (ℓ.wr0 = none ∧ ℓ.wr1 = none ∧ ℓ.rd1 = false) ∧ (Wf L ℓ' ↔ Wf L ℓ)
    | .error _ => ¬(ℓ.wr0 = none ∧ ℓ.wr1 = none ∧ ℓ.rd1 = false) ∨
        ¬Wf L { ℓ with wr0 := some w } := by
  obtain ⟨a0, a1, a2, a3⟩ := L
  obtain ⟨b0, b1, b2, b3⟩ := ℓ
  cases a1 <;> cases a2 <;> cases a3 <;> cases b1 <;> cases b2 <;> cases b3 <;>
    simp [write0, append, Wf]

theorem write1_outcome (name : String) (w : BitVec m.addr × BitVec m.data) (L ℓ : MemLog m) :
    match write1 name w L ℓ with
    | .ok ℓ' => ℓ' = { ℓ with wr1 := some w } ∧ ℓ.wr1 = none ∧ (Wf L ℓ' ↔ Wf L ℓ)
    | .error _ => ¬ℓ.wr1 = none ∨ ¬Wf L { ℓ with wr1 := some w } := by
  obtain ⟨a0, a1, a2, a3⟩ := L
  obtain ⟨b0, b1, b2, b3⟩ := ℓ
  cases a3 <;> cases b3 <;> simp [write1, append, Wf]

end MemLog

namespace ExternLog

variable {I : Interface}

/-- Every log may follow one without action calls. -/
theorem wf_of_idle {L : ExternLog I} (ℓ : ExternLog I) (hL : ∀ k, L.wr k = none) : Wf L ℓ :=
  ⟨fun _ _ k => hL k, fun _ _ k _ => hL k⟩

/-- A value call may not follow an action call. -/
theorem not_wf_markRead (L ℓ : ExternLog I) (m : Fin I.values.length) {k : Fin I.actions.length}
    (hL : (L.wr k).isSome = true) : ¬Wf L (ℓ.markRead m) := by
  intro hw
  have := hw.1 m (by simp [markRead]) k
  simp [this] at hL

/-- An action call of `m` that no call of `m` or a later method precedes
may follow as its log did. -/
theorem wf_markWrite_iff (L ℓ : ExternLog I) (m : Fin I.actions.length)
    (v : I.actions[m].arg.denote) (hL : ∀ k, m ≤ k → L.wr k = none) :
    Wf L (ℓ.markWrite m v) ↔ Wf L ℓ := by
  constructor
  · intro hw
    refine ⟨hw.1, fun m' hm' => hw.2 m' ?_⟩
    by_cases h : m' = m
    · subst h; simp [markWrite]
    · simpa [markWrite, updateAt_ne _ _ h] using hm'
  · intro hw
    refine ⟨hw.1, fun m' hm' => ?_⟩
    by_cases h : m' = m
    · subst h; exact hL
    · exact hw.2 m' (by simpa [markWrite, updateAt_ne _ _ h] using hm')

/-- An action call of `m` may not follow a call of `m` or a later
method. -/
theorem not_wf_markWrite (L ℓ : ExternLog I) (m : Fin I.actions.length)
    (v : I.actions[m].arg.denote) {k : Fin I.actions.length} (hk : m ≤ k)
    (hL : (L.wr k).isSome = true) : ¬Wf L (ℓ.markWrite m v) := by
  intro hw
  have := hw.2 m (by simp [markWrite]) k hk
  simp [this] at hL

end ExternLog

section Calls

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}
  {vals : LogVals S}

set_option hygiene false in
local notation "⟪" c "⟫" => Circuit.eval O leaves R env resets vals c

set_option hygiene false in
local notation "ev[" l "]" => Leaf.evalLog O leaves R env resets vals l

set_option hygiene false in
local notation "evρ" => CEnv.eval O leaves R env resets vals

theorem CEnv.eval_lookup : ∀ {Γ : Ctx} {τ : Ty} (ρ : CEnv S I Γ) (x : Var Γ τ),
    (evρ ρ).lookup x = ⟪ρ.lookup x⟫
  | _, _, .cons _ _, .here => rfl
  | _, _, .cons _ ρ, .there x => CEnv.eval_lookup ρ x

/-- A method body of a childless node (an action over the empty scope)
compiles to its value and its success: `ok` only falls, and it is
unchanged exactly when the semantics succeeds, with the compiled value. -/
theorem compileClosed_correct {mode : Mode}
    {children : (j : Fin ([] : Scope).length) → Module ([] : Scope)[j].2}
    (inv : (j : Fin ([] : Scope).length) → Invoker O (children j))
    (Rs : Body.ChildState O children) (Ls : Body.ChildLog children) :
    ∀ {Γ : Ctx} {τ : Ty} (a : Action [] Γ τ) (ρc : CEnv S I Γ) (okc : Circuit S I .bool)
      (ℓ : Body.ChildLog children) (α : List (Fin ([] : Scope).length))
      (β : List (Fin ([] : Scope).length × Nat)) {vc : Circuit S I τ} {okc' : Circuit S I .bool},
      compileClosed a ρc okc = (vc, okc') →
      (⟪okc'⟫ = 1#1 → ⟪okc⟫ = 1#1) ∧
      match Body.cycleEval mode inv Rs Ls a (evρ ρc) ℓ α β with
      | .ok (v, _, _, _) => ⟪vc⟫ = v ∧ (⟪okc'⟫ = 1#1 ↔ ⟪okc⟫ = 1#1)
      | .error _ => ¬⟪okc'⟫ = 1#1 := by
  intro Γ τ a ρc okc ℓ α β vc okc' h
  fun_induction compileClosed a ρc okc generalizing ℓ α β okc'
  all_goals try (simp only [Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h)
  all_goals simp only [Body.cycleEval]
  · exact ⟨id, rfl, trivial⟩ -- a constant
  · exact ⟨id, (CEnv.eval_lookup _ _).symm, trivial⟩ -- a variable
  · simp -- `abort`
  · -- `let_`: the bound value, then the body in the environment it extends
    rename_i v₁ ok₁ he ihe ihb
    obtain ⟨hm, IHe⟩ := ihe ℓ α β he
    clear ihe
    split_result IHe
    · rename_i v ℓs αs βs
      obtain ⟨hv, hok⟩ := IHe
      have IHb := ihb ℓs αs βs h
      clear ihb
      simp only [CEnv.eval, hv] at IHb
      obtain ⟨hm', IHb⟩ := IHb
      split_result IHb <;> grind
    · have := (ihb ℓ α β h).1
      clear ihb
      grind
  · -- `seq`: the first action, then the second
    rename_i v₁ ok₁ he iha ihb
    obtain ⟨hm, IHa⟩ := iha ℓ α β he
    clear iha
    split_result IHa
    · rename_i v ℓs αs βs
      obtain ⟨hm', IHb⟩ := ihb ℓs αs βs h
      clear ihb
      split_result IHb <;> grind
    · have := (ihb ℓ α β h).1
      clear ihb
      grind
  · -- `ite`: the condition, then the branch it picks, both compiled and multiplexed
    rename_i v₁ ok₁ hc tv tok ev eok hte ht ihc iht ihe
    have hmt := (iht ℓ α β ht).1
    have hme := (ihe ℓ α β hte).1
    rw [Circuit.eval_muxB_eq_one, Circuit.eval_muxS']
    obtain ⟨hm, IHc⟩ := ihc ℓ α β hc
    clear ihc
    split_result IHc
    · rename_i w ℓs αs βs
      obtain ⟨hv, hok⟩ := IHc
      by_cases hw₁ : w = 1#1 <;> simp only [hw₁, hv, ↓reduceIte]
      · obtain ⟨-, IHt⟩ := iht ℓs αs βs ht
        clear iht ihe
        split_result IHt <;> grind
      · obtain ⟨-, IHe⟩ := ihe ℓs αs βs hte
        clear iht ihe
        split_result IHe <;> grind
    · clear iht ihe
      grind
  · -- `unop`: the operand
    rename_i v₁ ok₁ he iha
    obtain ⟨hm, IHa⟩ := iha ℓ α β he
    clear iha
    split_result IHa
    · grind [Circuit.eval]
    · grind
  · -- `binop`: the first operand, then the second
    rename_i v₁ ok₁ ha v₂ ok₂ hb iha ihb
    obtain ⟨hm, IHa⟩ := iha ℓ α β ha
    clear iha
    split_result IHa
    · rename_i v ℓs αs βs
      obtain ⟨hv, hok⟩ := IHa
      obtain ⟨hm', IHb⟩ := ihb ℓs αs βs hb
      clear ihb
      split_result IHb <;> grind [Circuit.eval]
    · have := (ihb ℓ α β hb).1
      clear ihb
      grind
  -- no calls: the scope is empty
  · exact ‹Fin [].length›.elim0
  · exact ‹Fin [].length›.elim0

/-- `compileClosed_correct` for a result named by an equation, so that the
invokers can be inferred from it. -/
theorem compileClosed_sim {mode : Mode}
    {children : (j : Fin ([] : Scope).length) → Module ([] : Scope)[j].2}
    {inv : (j : Fin ([] : Scope).length) → Invoker O (children j)}
    {Rs : Body.ChildState O children} {Ls : Body.ChildLog children} {Γ : Ctx} {τ : Ty}
    {a : Action [] Γ τ} {ρc : CEnv S I Γ} {okc : Circuit S I .bool} {ℓ : Body.ChildLog children}
    {α : List (Fin ([] : Scope).length)} {β : List (Fin ([] : Scope).length × Nat)}
    {vc : Circuit S I τ} {okc' : Circuit S I .bool}
    {res : Except Failure (τ.denote × Body.ChildLog children × List (Fin ([] : Scope).length) ×
      List (Fin ([] : Scope).length × Nat))}
    (h : compileClosed a ρc okc = (vc, okc'))
    (hres : Body.cycleEval mode inv Rs Ls a (evρ ρc) ℓ α β = res) :
    (⟪okc'⟫ = 1#1 → ⟪okc⟫ = 1#1) ∧
      match (generalizing := false) res with
      | .ok (v, _, _, _) => ⟪vc⟫ = v ∧ (⟪okc'⟫ = 1#1 ↔ ⟪okc⟫ = 1#1)
      | .error _ => ¬⟪okc'⟫ = 1#1 := by
  have := compileClosed_correct (O := O) (leaves := leaves) (R := R) (env := env)
    (resets := resets) (vals := vals) (mode := mode) inv Rs Ls a ρc okc ℓ α β h
  rw [hres] at this
  exact this

theorem ofBool_beq_eq_one {w : Nat} (x y : BitVec w) : BitVec.ofBool (x == y) = 1#1 ↔ x = y := by
  rw [Circuit.ofBool_eq_one]; simp

theorem ite_iff_eq {α : Type} {P Q : Prop} [Decidable P] [Decidable Q] (h : P ↔ Q) (x y : α) :
    (if P then x else y) = if Q then x else y := by
  by_cases hp : P
  · rw [ite_eq_left hp, ite_eq_left (h.mp hp)]
  · rw [ite_eq_right hp, ite_eq_right (fun hq => hp (h.mpr hq))]

theorem ite_getD_eq {α : Type} {c : Prop} [Decidable c] {x y r : α} {o : Option α}
    (ho : o = if c then some x else none) (hy : y = r) : (if c then x else y) = o.getD r := by
  subst ho hy; split <;> rfl

theorem firstCalled_empty_scope (α : List (Fin ([] : Scope).length)) : Body.firstCalled α = none := by
  simp [Body.firstCalled]

namespace Leaf

theorem reg_ports_p0 {r : Reg} (ℓc : LeafLog S I r.iface) :
    ⟪portsWrite ℓc (r.rd .p1) (r.wr .p0) (r.wr .p1) .p0⟫ = 1#1 ↔
      ((ℓc.regLog O leaves R env resets vals).wr0 = none ∧
        (ℓc.regLog O leaves R env resets vals).wr1 = none ∧
        (ℓc.regLog O leaves R env resets vals).rd1 = false) := by
  simp only [portsWrite, Circuit.eval_andS_eq_one, Circuit.eval_notS_eq_one, reg_wr0_eq_none,
    reg_wr1_eq_none, Bool.eq_false_iff, ne_eq, reg_rd1]

theorem reg_ports_p1 {r : Reg} (ℓc : LeafLog S I r.iface) :
    ⟪portsWrite ℓc (r.rd .p1) (r.wr .p0) (r.wr .p1) .p1⟫ = 1#1 ↔
      (ℓc.regLog O leaves R env resets vals).wr1 = none := by
  simp only [portsWrite, Circuit.eval_notS_eq_one, reg_wr1_eq_none]

theorem mem_ports_p0 {m : Mem} (ℓc : LeafLog S I m.iface) :
    ⟪portsWrite ℓc (m.rd .p1) (m.wr .p0) (m.wr .p1) .p0⟫ = 1#1 ↔
      ((ℓc.memLog O leaves R env resets vals).wr0 = none ∧
        (ℓc.memLog O leaves R env resets vals).wr1 = none ∧
        (ℓc.memLog O leaves R env resets vals).rd1 = false) := by
  simp only [portsWrite, Circuit.eval_andS_eq_one, Circuit.eval_notS_eq_one, mem_wr0_eq_none,
    mem_wr1_eq_none, Bool.eq_false_iff, ne_eq, mem_rd1]

theorem mem_ports_p1 {m : Mem} (ℓc : LeafLog S I m.iface) :
    ⟪portsWrite ℓc (m.rd .p1) (m.wr .p0) (m.wr .p1) .p1⟫ = 1#1 ↔
      (ℓc.memLog O leaves R env resets vals).wr1 = none := by
  simp only [portsWrite, Circuit.eval_notS_eq_one, mem_wr1_eq_none]

/-- A memory's port-1 read compiles to `MemLog.forward`. -/
theorem mem_forward {m : Mem} (Lc : LeafLog S I m.iface) (Rl : m.Contents)
    (a : Circuit S I (.bits m.addr)) (raw : Circuit S I (.bits m.data)) (hraw : ⟪raw⟫ = Rl ⟪a⟫) :
    ⟪Circuit.muxS (Circuit.andS (Lc.wr (m.wr .p0)) (.binop .eq (memAddr m (Lc.data (m.wr .p0))) a))
        (memData m (Lc.data (m.wr .p0))) raw⟫ =
      MemLog.forward Rl ⟪a⟫ (Lc.memLog O leaves R env resets vals) := by
  refine (Circuit.eval_muxS' _ _ _).trans ?_
  simp only [MemLog.forward, mem_wr0, Circuit.eval_andS_eq_one]
  by_cases hc : ⟪Lc.wr (m.wr .p0)⟫ = 1#1
  · simp only [hc, true_and, ↓reduceIte, Mem.splitWrite, memAddr, memData, Circuit.eval,
      Unop.eval, Binop.eval, hraw]
    exact ite_iff_eq (ofBool_beq_eq_one _ _) _ _
  · simp only [hc, false_and, ↓reduceIte, hraw]

end Leaf

namespace Leaf

/-- A reset level's read is its level (`Leaf.value`), whatever the logs,
which it leaves as they are. -/
theorem rstInvoker_value (rs clock : String) (m : Fin (Interface.resetLevel clock).values.length)
    (v : (Interface.resetLevel clock).values[m].arg.denote) (Rl : (Leaf.rst rs clock).State O)
    (L ℓ : (Leaf.rst rs clock).Log) :
    (Module.rstInvoker O rs clock).value m v Rl L ℓ = .ok (ℓ, (Leaf.rst rs clock).value O Rl m v) := by
  obtain ⟨_ | k, hk⟩ := m
  · rfl
  · exact absurd hk (by simp [Interface.resetLevel])

/-- One value call of a leaf (`Leaf.callValue`) against its invoker: if the
call succeeds, the circuits give its result and log, the call's own
condition holds, and the log may follow `L` as before; if it fails, the
condition is `0` or the log may not follow `L`. -/
theorem callValue_correct (name : String) {J : Interface} (l : Leaf J) (hO : l.ValueTotal O)
    (Rl : l.State O) (Lc ℓc : LeafLog S I J) (m : Fin J.values.length)
    (a : Circuit S I J.values[m].arg) (raw : Circuit S I J.values[m].ret)
    (hraw : ⟪raw⟫ = l.value O Rl m ⟪a⟫) {rc : Circuit S I J.values[m].ret}
    {ℓc' : LeafLog S I J} {okc : Circuit S I .bool}
    (h : l.callValue Lc ℓc m a raw = (rc, ℓc', okc)) :
    match (Module.invoker .fjfj O name l.toModule).value m ⟪a⟫ Rl (ev[l] Lc) (ev[l] ℓc) with
    | .ok (ℓ', v) => ⟪rc⟫ = v ∧ ev[l] ℓc' = ℓ' ∧ ⟪okc⟫ = 1#1 ∧
        (l.Wf (ev[l] Lc) ℓ' ↔ l.Wf (ev[l] Lc) (ev[l] ℓc))
    | .error _ => ¬⟪okc⟫ = 1#1 ∨ ¬l.Wf (ev[l] Lc) (ev[l] ℓc') := by
  revert h
  fun_cases Leaf.callValue l Lc ℓc m a raw
  all_goals
    intro h; try (simp only [Leaf.callValue, Prod.mk.injEq] at h; obtain ⟨rfl, rfl, rfl⟩ := h)
  · -- a register's port-0 read: the value it started the cycle with
    rename_i r ℓc hm raw Lc a
    simp only [Leaf.toModule, Module.invoker, Module.regInvoker, Leaf.evalLog, Leaf.reg_markRead0]
    have hs := RegLog.read0_outcome name Rl
      (Lc.regLog O leaves R env resets vals) (ℓc.regLog O leaves R env resets vals)
    split_result hs <;>
      try grind [Leaf.value, Leaf.Wf, Circuit.eval_one_eq_one]
  · -- a register's port-1 read: port 0's write of the earlier rules, if any
    rename_i r Lc ℓc hm raw a
    simp only [Leaf.value] at hraw
    have := (Circuit.eval_muxS' _ _ _).trans (ite_getD_eq (reg_wr0 Lc) hraw)
    simp only [Leaf.toModule, Module.invoker, Module.regInvoker, Leaf.evalLog, Leaf.reg_markRead1]
    have hs := RegLog.read1_outcome name Rl
      (Lc.regLog O leaves R env resets vals) (ℓc.regLog O leaves R env resets vals)
    split_result hs <;>
      try grind [Leaf.value, Leaf.Wf, Circuit.eval_one_eq_one]
    -- the value, at the semantics' type, which `grind` does not identify with the interface's
    obtain ⟨rfl, hs⟩ := hs
    exact ⟨this, by grind [Leaf.Wf, Circuit.eval_one_eq_one]⟩
  · -- a memory's port-0 read
    rename_i mm ℓc hm raw Lc a
    simp only [Leaf.toModule, Module.invoker, Module.memInvoker, Leaf.evalLog, Leaf.mem_markRead0]
    have hs := MemLog.read0_outcome name Rl ⟪a⟫
      (Lc.memLog O leaves R env resets vals) (ℓc.memLog O leaves R env resets vals)
    split_result hs <;>
      try grind [Leaf.value, Leaf.Wf, Circuit.eval_one_eq_one]
  · -- a memory's port-1 read: forwarded from port 0's write at the same address
    rename_i mm Lc ℓc hm a raw
    have := mem_forward Lc Rl a raw hraw
    simp only [Leaf.toModule, Module.invoker, Module.memInvoker, Leaf.evalLog, Leaf.mem_markRead1]
    have hs := MemLog.read1_outcome name Rl ⟪a⟫
      (Lc.memLog O leaves R env resets vals) (ℓc.memLog O leaves R env resets vals)
    split_result hs <;>
      try grind [Leaf.value, Leaf.Wf, Circuit.eval_one_eq_one]
    obtain ⟨rfl, hs⟩ := hs
    exact ⟨this, by grind [Leaf.Wf, Circuit.eval_one_eq_one]⟩
  · -- an extern's value method, which the oracle makes total, after no action call
    rename_i e args
    obtain ⟨v, hv⟩ := (hO : Leaf.ValueTotal O (extern e J args)) m Rl ⟪a⟫
    simp only [Leaf.toModule, Module.invoker, Module.externInvoker, hv]
    by_cases hL : ExternLog.anyAction (ev[extern e J args] Lc) = true <;>
      simp only [hL, ↓reduceIte, Bool.false_eq_true]
    · obtain ⟨k, -, hk⟩ := List.any_eq_true.mp hL
      grind [extern_markRead, ExternLog.not_wf_markRead, Leaf.Wf]
    · have hidle := (ExternLog.anyAction_eq_false _).mp (Bool.eq_false_iff.mpr hL)
      grind [extern_markRead, ExternLog.wf_of_idle, Leaf.value, Leaf.Wf, Circuit.eval_one_eq_one]
  · -- a reset level's read: its level, which records nothing
    simp [Leaf.toModule, Module.invoker, Leaf.rstInvoker_value, hraw]
  · -- a childless node's value method: its body, compiled by `compileClosed`
    rename_i body hb ℓc m a r ok hcc Lc raw
    simp only [hcc, Leaf.toModule, Module.invoker, Body.cycleValue]
    generalize hce : Body.cycleEval .fjfj _ Rl (ev[childless body hb] Lc) (body.values m)
      (Env.cons ⟪a⟫ Env.nil) (ev[childless body hb] ℓc) [] [] = res
    have hc := compileClosed_sim hcc hce
    rcases res with f | ⟨v, ℓ', α', β'⟩ <;> simp only [firstCalled_empty_scope] at hc ⊢
    · exact .inl hc.2
    · exact ⟨hc.2.1, funext fun j => j.elim0, hc.2.2.mpr rfl, Iff.rfl⟩

/-- One action call of a leaf (`Leaf.callAction`) against its invoker, as
`callValue_correct`; `ready` is the leaf's readiness wire. -/
theorem callAction_correct (name : String) {J : Interface} (l : Leaf J)
    (Rl : l.State O) (Lc ℓc : LeafLog S I J) (m : Fin J.actions.length)
    (a : Circuit S I J.actions[m].arg) (ready : Circuit S I .bool)
    (hready : ⟪ready⟫ = 1#1 ↔ l.ready O Rl m ⟪a⟫ = true) {ℓc' : LeafLog S I J}
    {okc : Circuit S I .bool} (h : l.callAction ℓc m a ready = (ℓc', okc)) :
    match (Module.invoker .fjfj O name l.toModule).action m ⟪a⟫ Rl (ev[l] Lc) (ev[l] ℓc) with
    | .ok ℓ' => ev[l] ℓc' = ℓ' ∧ ⟪okc⟫ = 1#1 ∧ (l.Wf (ev[l] Lc) ℓ' ↔ l.Wf (ev[l] Lc) (ev[l] ℓc))
    | .error _ => ¬⟪okc⟫ = 1#1 ∨ ¬l.Wf (ev[l] Lc) (ev[l] ℓc') := by
  revert h
  fun_cases Leaf.callAction l ℓc m a ready
  all_goals intro h; simp only [Leaf.callAction, Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h
  · -- a register's port-0 write
    rename_i r ℓc hm a
    simp only [Leaf.toModule, Module.invoker, Module.regInvoker, Leaf.evalLog, Leaf.reg_markWrite0]
    have hs := RegLog.write0_outcome (τ := r.ty) name (⟪a⟫ :)
      (Lc.regLog O leaves R env resets vals) (ℓc.regLog O leaves R env resets vals)
    split_result hs
    · exact ⟨hs.1.symm, (Leaf.reg_ports_p0 ℓc).mpr hs.2.1, hs.2.2⟩
    · exact hs.imp (fun h hok => h ((Leaf.reg_ports_p0 ℓc).mp hok)) id
  · -- a register's port-1 write
    rename_i r ℓc hm a
    simp only [Leaf.toModule, Module.invoker, Module.regInvoker, Leaf.evalLog, Leaf.reg_markWrite1]
    have hs := RegLog.write1_outcome (τ := r.ty) name (⟪a⟫ :)
      (Lc.regLog O leaves R env resets vals) (ℓc.regLog O leaves R env resets vals)
    split_result hs
    · exact ⟨hs.1.symm, (Leaf.reg_ports_p1 ℓc).mpr hs.2.1, hs.2.2⟩
    · exact hs.imp (fun h hok => h ((Leaf.reg_ports_p1 ℓc).mp hok)) id
  · -- a memory's port-0 write
    rename_i mm ℓc hm a
    simp only [Leaf.toModule, Module.invoker, Module.memInvoker, Leaf.evalLog, Leaf.mem_markWrite0]
    have hs := MemLog.write0_outcome name (mm.splitWrite (⟪a⟫ :))
      (Lc.memLog O leaves R env resets vals) (ℓc.memLog O leaves R env resets vals)
    split_result hs
    · exact ⟨hs.1.symm, (Leaf.mem_ports_p0 ℓc).mpr hs.2.1, hs.2.2⟩
    · exact hs.imp (fun h hok => h ((Leaf.mem_ports_p0 ℓc).mp hok)) id
  · -- a memory's port-1 write
    rename_i mm ℓc hm a
    simp only [Leaf.toModule, Module.invoker, Module.memInvoker, Leaf.evalLog, Leaf.mem_markWrite1]
    have hs := MemLog.write1_outcome name (mm.splitWrite (⟪a⟫ :))
      (Lc.memLog O leaves R env resets vals) (ℓc.memLog O leaves R env resets vals)
    split_result hs
    · exact ⟨hs.1.symm, (Leaf.mem_ports_p1 ℓc).mpr hs.2.1, hs.2.2⟩
    · exact hs.imp (fun h hok => h ((Leaf.mem_ports_p1 ℓc).mp hok)) id
  · -- an extern's action method: no call of it or a later one in the cycle so far, and the
    -- oracle's acceptance
    rename_i e args
    have hok : ⟪Circuit.andS (Circuit.allS (actionsFrom J m) fun k => Circuit.notS (ℓc.wr k))
        ready⟫ = 1#1 ↔ (∀ k, m ≤ k → (ev[extern e J args] ℓc).wr k = none) ∧
          (extern e J args).ready O Rl m ⟪a⟫ = true := by
      simp [actionsFrom, hready, ← LeafLog.wrVal_eq_none, Leaf.evalLog]
    have hfrom : ExternLog.actionFrom
        (ExternLog.append (ev[extern e J args] Lc) (ev[extern e J args] ℓc)) m = none ↔
          (∀ k, m ≤ k → (ev[extern e J args] ℓc).wr k = none) ∧
            ∀ k, m ≤ k → (ev[extern e J args] Lc).wr k = none := by
      simp [ExternLog.actionFrom_eq_none, ExternLog.append, forall_and, and_comm]
    simp only [Leaf.toModule, Module.invoker, Module.externInvoker]
    rcases hres : ExternLog.actionFrom
        (ExternLog.append (ev[extern e J args] Lc) (ev[extern e J args] ℓc)) m with _ | k'
    · -- no such call: the oracle decides
      obtain ⟨h1, h2⟩ := hfrom.mp hres
      rcases hact : (O.denot e J args).action m Rl ⟪a⟫ with f | s' <;> simp only
      · exact .inl fun h' => by simpa [Leaf.ready, hact] using (hok.mp h').2
      · exact ⟨extern_markWrite ℓc m a, hok.mpr ⟨h1, by simp [Leaf.ready, hact]⟩,
          ExternLog.wf_markWrite_iff _ _ m ⟪a⟫ h2⟩
    · -- the cycle so far called `m` or a later method: in this rule, and the call's own
      -- condition fails, or in an earlier one, and `wf` fails
      by_cases h1 : ∀ k, m ≤ k → (ev[extern e J args] ℓc).wr k = none
      · have h2 : ¬∀ k, m ≤ k → (ev[extern e J args] Lc).wr k = none := fun h2 => by
          simp [hfrom.mpr ⟨h1, h2⟩] at hres
        obtain ⟨k, hk, hLk⟩ : ∃ k, m ≤ k ∧ ((ev[extern e J args] Lc).wr k).isSome := by
          simpa [Option.isSome_iff_ne_none] using h2
        by_cases hk' : k' = m <;> simp only [hk', ↓reduceIte] <;>
          exact .inr (extern_markWrite ℓc m a ▸ ExternLog.not_wf_markWrite _ _ m ⟪a⟫ hk hLk)
      · by_cases hk' : k' = m <;> simp only [hk', ↓reduceIte] <;>
          exact .inl fun h' => h1 (hok.mp h').1
  · -- a childless node's action method: its body, compiled by `compileClosed`
    rename_i body hb ℓc m a
    rcases hcc : compileClosed (body.actions m) (.cons a .nil) .one with ⟨rv, okv⟩
    simp only [Leaf.toModule, Module.invoker, Body.cycleAction]
    generalize hce : Body.cycleEval .fjfj _ Rl (ev[childless body hb] Lc) (body.actions m)
      (Env.cons ⟪a⟫ Env.nil) (ev[childless body hb] ℓc) [] [] = res
    have hc := compileClosed_sim hcc hce
    rcases res with f | ⟨v, ℓ', α', β'⟩ <;> dsimp only at hc ⊢
    · exact .inl hc.2
    · exact ⟨funext fun j => j.elim0, hc.2.2.mpr rfl, Iff.rfl⟩

/-- A leaf's calls only add flags to its log. -/
theorem callValue_rises {J : Interface} (l : Leaf J) (Lc ℓc : LeafLog S I J)
    (m : Fin J.values.length) (a : Circuit S I J.values[m].arg) (raw : Circuit S I J.values[m].ret)
    {rc : Circuit S I J.values[m].ret} {ℓc' : LeafLog S I J} {okc : Circuit S I .bool}
    (h : l.callValue Lc ℓc m a raw = (rc, ℓc', okc)) : l.Rises (ev[l] ℓc) (ev[l] ℓc') := by
  revert h
  fun_cases Leaf.callValue l Lc ℓc m a raw
  all_goals intro h; simp only [Leaf.callValue, Prod.mk.injEq] at h
  all_goals try obtain ⟨rfl, rfl, rfl⟩ := h
  all_goals try obtain ⟨rfl, rfl⟩ := h
  all_goals simp_all [Leaf.Rises, RegLog.Rises, MemLog.Rises, ExternLog.Rises, Leaf.evalLog,
    Leaf.reg_markRead0, Leaf.reg_markRead1, Leaf.mem_markRead0, Leaf.mem_markRead1,
    LeafLog.rdVal_markRead]

theorem callAction_rises {J : Interface} (l : Leaf J) (ℓc : LeafLog S I J)
    (m : Fin J.actions.length) (a : Circuit S I J.actions[m].arg) (ready : Circuit S I .bool)
    {ℓc' : LeafLog S I J} {okc : Circuit S I .bool}
    (h : l.callAction ℓc m a ready = (ℓc', okc)) : l.Rises (ev[l] ℓc) (ev[l] ℓc') := by
  revert h
  fun_cases Leaf.callAction l ℓc m a ready
  all_goals intro h; simp only [Leaf.callAction, Prod.mk.injEq] at h
  all_goals try obtain ⟨rfl, rfl, rfl⟩ := h
  all_goals try obtain ⟨rfl, rfl⟩ := h
  all_goals simp_all [Leaf.Rises, RegLog.Rises, MemLog.Rises, ExternLog.Rises, Leaf.evalLog,
    Leaf.reg_markWrite0, Leaf.reg_markWrite1, Leaf.mem_markWrite0, Leaf.mem_markWrite1,
    LeafLog.wrVal_markWrite]
  -- an extern's: the method called, and the others as they were
  intro k hk
  by_cases hkm : k = m
  · subst hkm; simp
  · simp [updateAt_ne _ _ hkm, hk]


/-- A value call whose own condition holds returns what a circuit reads of
the leaf (`Leaf.relaxed`), from the earlier rules' log, whether or not the
semantics would let the read happen. -/
theorem callValue_relaxed {J : Interface} (l : Leaf J) (Rl : l.State O) (Lc ℓc : LeafLog S I J)
    (m : Fin J.values.length) (a : Circuit S I J.values[m].arg) (raw : Circuit S I J.values[m].ret)
    (hraw : ⟪raw⟫ = l.value O Rl m ⟪a⟫) {rc : Circuit S I J.values[m].ret} {ℓc' : LeafLog S I J}
    {okc : Circuit S I .bool} (h : l.callValue Lc ℓc m a raw = (rc, ℓc', okc))
    (hok : ⟪okc⟫ = 1#1) : l.relaxed O Rl (ev[l] Lc) m ⟪a⟫ = some ⟪rc⟫ := by
  revert h
  fun_cases Leaf.callValue l Lc ℓc m a raw
  all_goals
    intro h; try (simp only [Leaf.callValue, Prod.mk.injEq] at h; obtain ⟨rfl, rfl, rfl⟩ := h)
  · exact congrArg some hraw.symm -- a register's port-0 read: its value
  · -- a register's port-1 read: port 0's write of the earlier rules, if any
    rename_i r Lc ℓc hm raw a
    simp only [Leaf.value] at hraw
    exact congrArg some ((Circuit.eval_muxS' _ _ _).trans (ite_getD_eq (reg_wr0 Lc) hraw)).symm
  · exact congrArg some hraw.symm -- a memory's port-0 read: its entry
  · -- a memory's port-1 read: forwarded from port 0's write at the same address
    rename_i mm Lc ℓc hm a raw
    exact congrArg some (mem_forward Lc Rl a raw hraw).symm
  · exact congrArg some hraw.symm -- an extern's value method: the oracle's
  · exact congrArg some hraw.symm -- a reset level's read: its level
  · -- a childless node's value method: its body, which does not abort since `ok` holds
    rename_i body hb ℓc m a r ok hcc Lc raw
    simp only [hcc] at hok ⊢
    simp only [Leaf.relaxed, Leaf.toModule, Module.invoker, Body.cycleValue]
    generalize hce : Body.cycleEval .fjfj _ Rl (Module.Log.empty (Module.node body fun j => j.elim0))
      (body.values m) (Env.cons ⟪a⟫ Env.nil) (Module.Log.empty (Module.node body fun j => j.elim0))
      [] [] = res
    have hc := compileClosed_sim hcc hce
    rcases res with f | ⟨v, ℓ', α', β'⟩ <;> simp only [firstCalled_empty_scope] at hc ⊢
    · exact absurd hok hc.2
    · exact congrArg some hc.2.1.symm

/-- A value call keeps the writes of the leaf's log: it only marks a
read. -/
theorem callValue_dropReads {J : Interface} (l : Leaf J) (Lc ℓc : LeafLog S I J)
    (m : Fin J.values.length) (a : Circuit S I J.values[m].arg) (raw : Circuit S I J.values[m].ret)
    {rc : Circuit S I J.values[m].ret} {ℓc' : LeafLog S I J} {okc : Circuit S I .bool}
    (h : l.callValue Lc ℓc m a raw = (rc, ℓc', okc)) :
    Module.Log.dropReads (M := l.toModule) (ev[l] ℓc') =
      Module.Log.dropReads (M := l.toModule) (ev[l] ℓc) := by
  revert h
  fun_cases Leaf.callValue l Lc ℓc m a raw
  all_goals intro h; simp only [Leaf.callValue, Prod.mk.injEq] at h
  all_goals try obtain ⟨rfl, rfl, rfl⟩ := h
  all_goals try obtain ⟨rfl, rfl⟩ := h
  all_goals first
    | rfl
    | (simp only [Leaf.toModule, Module.Log.dropReads, Leaf.evalLog, Leaf.reg_markRead0,
        Leaf.reg_markRead1, Leaf.mem_markRead0, Leaf.mem_markRead1, RegLog.dropReads,
        MemLog.dropReads])
    | (simp only [Leaf.toModule, Module.Log.dropReads]
       rw [extern_markRead]; rfl)

end Leaf

end Calls

/-! ## Rules (Kôika's Figure 3) -/

section Rules

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}
  {vals : LogVals S}

set_option hygiene false in
local notation "⟪" c "⟫" => Circuit.eval O leaves R env resets vals c

set_option hygiene false in
local notation "ev[" l "]" => Leaf.evalLog O leaves R env resets vals l

set_option hygiene false in
local notation "evρ" => CEnv.eval O leaves R env resets vals

set_option hygiene false in
local notation "hw[" ℓ "]" => HwLog.eval O leaves R env resets vals ℓ

namespace HwLog

theorem rises_update (ℓ : Body.ChildLog (fun j => (leaves j).toModule)) (j : Fin S.length)
    (x : (leaves j).Log) (h : (leaves j).Rises (ℓ j) x) :
    HwLog.Rises leaves ℓ (updateAt ℓ j x) := by
  intro k
  by_cases hk : k = j
  · subst hk; simpa using h
  · simpa [updateAt_ne _ _ hk] using (leaves k).rises_refl _

theorem wf_update_iff (L ℓ : Body.ChildLog (fun j => (leaves j).toModule)) (j : Fin S.length)
    (x : (leaves j).Log) (h : (leaves j).Wf (L j) x ↔ (leaves j).Wf (L j) (ℓ j)) :
    HwLog.Wf leaves L (updateAt ℓ j x) ↔ HwLog.Wf leaves L ℓ := by
  unfold HwLog.Wf
  refine forall_congr' fun k => ?_
  by_cases hk : k = j
  · subst hk; simpa using h
  · simp [updateAt_ne _ _ hk]

theorem not_wf_update (L ℓ : Body.ChildLog (fun j => (leaves j).toModule)) (j : Fin S.length)
    (x : (leaves j).Log) (h : ¬(leaves j).Wf (L j) x) : ¬HwLog.Wf leaves L (updateAt ℓ j x) := by
  exact fun hw => h (by simpa using hw j)

end HwLog

theorem HwLog.eval_apply (ℓ : HwLog S I) (j : Fin S.length) :
    hw[ℓ] j = ev[leaves j] (ℓ j) := rfl

/-- Two steps of `compileAction_mono`, one after the other. -/
theorem mono_trans {A B C : Prop} {x y z : Body.ChildLog (fun j => (leaves j).toModule)}
    (h₁ : (A → B) ∧ HwLog.Rises leaves x y) (h₂ : (C → A) ∧ HwLog.Rises leaves y z) :
    (C → B) ∧ HwLog.Rises leaves x z :=
  ⟨h₁.1 ∘ h₂.1, HwLog.rises_trans h₁.2 h₂.2⟩

/-- Along a rule, `ok` only falls and the log's flags only rise, whatever
the semantics does: Kôika's `rwset_circuit_le_compile_action_correct`. -/
theorem compileAction_mono (Lc : HwLog S I) :
    ∀ {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) (ρc : CEnv S I Γ) (ℓc : HwLog S I) (αc : Called S I)
      (okc : Circuit S I .bool) {retc : Circuit S I τ} {ℓc' : HwLog S I} {αc' : Called S I}
      {okc' : Circuit S I .bool},
      compileAction leaves Lc a ρc ℓc αc okc = (retc, ℓc', αc', okc') →
      (⟪okc'⟫ = 1#1 → ⟪okc⟫ = 1#1) ∧ HwLog.Rises leaves hw[ℓc] hw[ℓc'] := by
  intro Γ τ a ρc ℓc αc okc retc ℓc' αc' okc' h
  fun_induction compileAction leaves Lc a ρc ℓc αc okc generalizing ℓc' αc' okc'
  all_goals try (simp only [Prod.mk.injEq] at h; obtain ⟨rfl, rfl, rfl, rfl⟩ := h)
  · exact ⟨id, HwLog.rises_refl _⟩ -- a constant
  · exact ⟨id, HwLog.rises_refl _⟩ -- a variable
  · exact ⟨by simp, HwLog.rises_refl _⟩ -- `abort`
  · rename_i he ihe ihb; exact mono_trans (ihe he) (ihb h) -- `let_`
  · rename_i he iha ihb; exact mono_trans (iha he) (ihb h) -- `seq`
  · -- `ite`: whichever branch the multiplexers pick
    rename_i hc _ _ _ _ _ _ _ _ hte ht ihc iht ihe
    rw [Circuit.eval_muxB_eq_one, HwLog.eval_mux]
    split
    · exact mono_trans (ihc hc) (iht ht)
    · exact mono_trans (ihc hc) (ihe hte)
  · rename_i he iha; exact iha he -- `unop`
  · rename_i ha _ _ _ _ hb iha ihb; exact mono_trans (iha ha) (ihb hb) -- `binop`
  · -- a value call: `ok` gains the call's condition, and the leaf's log only rises
    rename_i ha _ _ _ hc ih
    refine mono_trans (ih ha) ⟨fun h => ((Circuit.eval_andS_eq_one _ _).mp h).1, ?_⟩
    rw [HwLog.eval_set]
    exact HwLog.rises_update _ _ _ (Leaf.callValue_rises _ _ _ _ _ _ hc)
  · -- an action call, likewise
    rename_i ha _ _ hc ih
    refine mono_trans (ih ha) ⟨fun h => by simp_all, ?_⟩
    rw [HwLog.eval_set]
    exact HwLog.rises_update _ _ _ (Leaf.callAction_rises _ _ _ _ _ hc)

/-- Kôika's main lemma for rules (`compile_action_correct`): if the
circuits of the variables evaluate to `evρ ρc` and α's circuits to the
membership of `α`, then compiling an action from the hardware log `ℓc` and
the `ok` wire `okc` agrees with the cycle semantics from the evaluated
log: when the semantics succeeds, the circuits evaluate to its value, log
and α, `ok` is unchanged and so is whether the log may follow `L` (`Wf`);
when it fails, `ok` is `0` or the log may not follow `L`, so that a rule
fires exactly when the semantics succeeds (`fire = ok ∧ wf`). -/
theorem compileAction_correct (hO : ∀ j, (leaves j).ValueTotal O) (Lc : HwLog S I) :
    ∀ {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) (ρc : CEnv S I Γ) (ℓc : HwLog S I) (αc : Called S I)
      (okc : Circuit S I .bool) (α : List (Fin S.length)) (β : List (Fin S.length × Nat))
      {retc : Circuit S I τ} {ℓc' : HwLog S I} {αc' : Called S I} {okc' : Circuit S I .bool},
      (∀ j, ⟪αc j⟫ = 1#1 ↔ j ∈ α) →
      compileAction leaves Lc a ρc ℓc αc okc = (retc, ℓc', αc', okc') →
      match Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) R
          hw[Lc] a (evρ ρc) hw[ℓc] α β with
      | .ok (v, ℓ', α', _) => ⟪retc⟫ = v ∧ hw[ℓc'] = ℓ' ∧ (∀ j, ⟪αc' j⟫ = 1#1 ↔ j ∈ α') ∧
          (⟪okc'⟫ = 1#1 ↔ ⟪okc⟫ = 1#1) ∧
          (HwLog.Wf leaves hw[Lc] ℓ' ↔ HwLog.Wf leaves hw[Lc] hw[ℓc])
      | .error _ => ¬⟪okc'⟫ = 1#1 ∨ ¬HwLog.Wf leaves hw[Lc] hw[ℓc'] := by
  intro Γ τ a ρc ℓc αc okc α β retc ℓc' αc' okc' hα h
  fun_induction compileAction leaves Lc a ρc ℓc αc okc generalizing α β ℓc' αc' okc'
  all_goals try (simp only [Prod.mk.injEq] at h; obtain ⟨rfl, rfl, rfl, rfl⟩ := h)
  all_goals simp only [Body.cycleEval, reduceCtorEq, false_and, ↓reduceIte]
  · -- a constant
    exact ⟨rfl, trivial, hα, trivial, trivial⟩
  · -- a variable
    exact ⟨(CEnv.eval_lookup _ _).symm, trivial, hα, trivial, trivial⟩
  · -- `abort`
    exact .inl Circuit.eval_zero_ne_one
  · -- `let_`: the bound value, then the body in the environment it extends
    rename_i v₁ ℓ₁ α₁ ok₁ he ihe ihb
    have IHe := ihe α β hα he
    clear ihe
    split_result IHe
    · rename_i v ℓs αs βs
      obtain ⟨hv, rfl, hα₁, hok, hw⟩ := IHe
      have IHb := ihb αs βs hα₁ h
      clear ihb
      simp only [CEnv.eval, hv] at IHb
      split_result IHb <;> grind
    · -- the value failed: the body only lowers `ok` and raises flags
      clear ihb
      have := compileAction_mono (O := O) (R := R) (env := env) (resets := resets)
          (vals := vals) _ _ _ _ _ _ h
      grind [HwLog.wf_of_rises]
  · -- `seq`: the first action, then the second
    rename_i v₁ ℓ₁ α₁ ok₁ he iha ihb
    have IHa := iha α β hα he
    clear iha
    split_result IHa
    · rename_i v ℓs αs βs
      obtain ⟨-, rfl, hα₁, hok, hw⟩ := IHa
      have IHb := ihb αs βs hα₁ h
      clear ihb
      split_result IHb <;> grind
    · clear ihb
      have := compileAction_mono (O := O) (R := R) (env := env) (resets := resets)
        (vals := vals) _ _ _ _ _ _ h
      grind [HwLog.wf_of_rises]
  · -- `ite`: the condition, then the branch it picks, both compiled and multiplexed
    rename_i v₁ ℓ₁ α₁ ok₁ hc tv tℓ tα tok ev eℓ eα eok hte ht ihc iht ihe
    have hmt := compileAction_mono (O := O) (R := R) (env := env) (resets := resets)
        (vals := vals) _ _ _ _ _ _ ht
    have hme := compileAction_mono (O := O) (R := R) (env := env) (resets := resets)
        (vals := vals) _ _ _ _ _ _ hte
    rw [Circuit.eval_muxB_eq_one, HwLog.eval_mux]
    have IHc := ihc α β hα hc
    clear ihc
    split_result IHc
    · rename_i w ℓs αs βs
      obtain ⟨hv, rfl, hα₁, hok, hw⟩ := IHc
      by_cases hw₁ : w = 1#1
      · simp only [hw₁, hv, ↓reduceIte]
        have IHt := iht αs βs hα₁ ht
        clear iht ihe
        split_result IHt <;>
          grind [Circuit.eval_muxS', Circuit.eval_muxB_eq_one, Table.get_ofFn]
      · simp only [hw₁, hv, ↓reduceIte]
        have IHe := ihe αs βs hα₁ hte
        clear iht ihe
        split_result IHe <;>
          grind [Circuit.eval_muxS', Circuit.eval_muxB_eq_one, Table.get_ofFn]
    · clear iht ihe
      grind [HwLog.wf_of_rises]
  · -- `unop`: the operand
    rename_i v₁ ℓ₁ α₁ ok₁ ha iha
    have IHa := iha α β hα ha
    clear iha
    split_result IHa
    · grind [Circuit.eval]
    · exact IHa
  · -- `binop`: the first operand, then the second
    rename_i v₁ ℓ₁ α₁ ok₁ ha v₂ ℓ₂ α₂ ok₂ hb iha ihb
    have IHa := iha α β hα ha
    clear iha
    split_result IHa
    · rename_i v ℓs αs βs
      obtain ⟨hv, rfl, hα₁, hok, hw⟩ := IHa
      have IHb := ihb αs βs hα₁ hb
      clear ihb
      split_result IHb <;> grind [Circuit.eval]
    · clear ihb
      have := compileAction_mono (O := O) (R := R) (env := env) (resets := resets)
        (vals := vals) _ _ _ _ _ _ hb
      grind [HwLog.wf_of_rises]
  · -- a value call: the argument, then the leaf's call
    rename_i j m arg ρ ℓ₀ α₀ ok₀ a₁ ℓ₁ α₁ ok₁ ha r ℓj okj hcv ih
    have hrise : HwLog.Rises leaves hw[ℓ₁] hw[ℓ₁.set j ℓj] := by
      rw [HwLog.eval_set]
      exact HwLog.rises_update _ j _ (Leaf.callValue_rises _ _ _ _ _ _ hcv)
    have IHa := ih α β hα ha
    clear ih
    split_result IHa
    · rename_i v ℓs αs βs
      obtain ⟨rfl, rfl, hα₁, hok, hw⟩ := IHa
      simp only [HwLog.eval_apply]
      have hl := Leaf.callValue_correct (env := env) (resets := resets) (vals := vals)
        S[j].1 (leaves j) (hO j) (R j) (Lc j) (ℓ₁ j) m a₁ (.leafValue j m a₁) rfl hcv
      split_result hl
      · grind [HwLog.eval_set, HwLog.eval_apply, HwLog.wf_update_iff, Circuit.eval_andS_eq_one]
      · grind [HwLog.eval_set, HwLog.eval_apply, HwLog.not_wf_update, Circuit.eval_andS_eq_one]
    · grind [HwLog.wf_of_rises, Circuit.eval_andS_eq_one]
  · -- an action call: the argument, then α's check and the leaf's call
    rename_i j m arg ρ ℓ₀ α₀ ok₀ a₁ ℓ₁ α₁ ok₁ ha ℓj okj hca ih
    have hrise : HwLog.Rises leaves hw[ℓ₁] hw[ℓ₁.set j ℓj] := by
      rw [HwLog.eval_set]
      exact HwLog.rises_update _ j _ (Leaf.callAction_rises _ _ _ _ _ hca)
    have IHa := ih α β hα ha
    clear ih
    split_result IHa
    · rename_i v ℓs αs βs
      obtain ⟨rfl, rfl, hα₁, hok, hw⟩ := IHa
      by_cases hj : j ∈ αs
      · -- `j` was called already
        simp only [hj, ↓reduceIte]
        grind [Circuit.eval_andS_eq_one, Circuit.eval_notS_eq_one]
      · simp only [hj, ↓reduceIte, HwLog.eval_apply]
        have hl := Leaf.callAction_correct (env := env) (resets := resets) (vals := vals)
          S[j].1 (leaves j) (R j) (Lc j) (ℓ₁ j) m a₁ (.leafReady j m a₁)
          (Circuit.eval_leafReady_eq_one j m a₁) hca
        split_result hl
        · grind [HwLog.eval_set, HwLog.eval_apply, HwLog.wf_update_iff, Circuit.eval_andS_eq_one,
            Circuit.eval_notS_eq_one, Table.get_set_const, Circuit.eval_one_eq_one]
        · grind [HwLog.eval_set, HwLog.eval_apply, HwLog.not_wf_update, Circuit.eval_andS_eq_one]
    · grind [HwLog.wf_of_rises, Circuit.eval_andS_eq_one]

/-- An action that makes no action call and whose `ok` holds computes, in
its circuit, its value from what the circuits read of the leaves
(`Action.evalPure` over `Leaf.relaxedOf`), whatever the semantics would
say of the reads: a rule's condition as the circuits see it. -/
theorem compileAction_pure (Lc : HwLog S I) :
    ∀ {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) (ρc : CEnv S I Γ) (ℓc : HwLog S I) (αc : Called S I)
      (okc : Circuit S I .bool) {retc : Circuit S I τ} {ℓc' : HwLog S I} {αc' : Called S I}
      {okc' : Circuit S I .bool}, a.hasActionCall = false →
      compileAction leaves Lc a ρc ℓc αc okc = (retc, ℓc', αc', okc') → ⟪okc'⟫ = 1#1 →
      a.evalPure (Leaf.relaxedOf O leaves R hw[Lc]) (evρ ρc) = some ⟪retc⟫ := by
  intro Γ τ a ρc ℓc αc okc retc ℓc' αc' okc' ha h hok
  fun_induction compileAction leaves Lc a ρc ℓc αc okc generalizing ℓc' αc' okc'
  all_goals try (simp only [Prod.mk.injEq] at h; obtain ⟨rfl, rfl, rfl, rfl⟩ := h)
  all_goals try simp only [Action.hasActionCall, Bool.or_eq_false_iff] at ha
  · rfl -- a constant
  · exact congrArg some (CEnv.eval_lookup _ _) -- a variable
  · exact absurd hok Circuit.eval_zero_ne_one -- `abort`
  · -- `let_`: the bound value, then the body in the environment it extends
    rename_i v₁ ℓ₁ α₁ ok₁ he ihe ihb
    have hok₁ := (compileAction_mono (O := O) (R := R) (env := env) (resets := resets)
      (vals := vals) _ _ _ _ _ _ h).1 hok
    simp only [Action.evalPure, ihe ha.1 he hok₁]
    exact ihb ha.2 h hok
  · -- `seq`: the first action, then the second
    rename_i v₁ ℓ₁ α₁ ok₁ he iha ihb
    have hok₁ := (compileAction_mono (O := O) (R := R) (env := env) (resets := resets)
      (vals := vals) _ _ _ _ _ _ h).1 hok
    simp only [Action.evalPure, iha ha.1 he hok₁]
    exact ihb ha.2 h hok
  · -- `ite`: the condition, then the branch whose `ok` the multiplexer picks
    rename_i v₁ ℓ₁ α₁ ok₁ hc tv tℓ tα tok ev eℓ eα eok hte ht ihc iht ihe
    rw [Circuit.eval_muxB_eq_one] at hok
    rw [Circuit.eval_muxS']
    by_cases hv : ⟪v₁⟫ = 1#1 <;> simp only [hv, ↓reduceIte] at hok ⊢
    · have hok₁ := (compileAction_mono (O := O) (R := R) (env := env) (resets := resets)
        (vals := vals) _ _ _ _ _ _ ht).1 hok
      simp only [Action.evalPure, ihc ha.1.1 hc hok₁, hv, ↓reduceIte]
      exact iht ha.1.2 ht hok
    · have hok₁ := (compileAction_mono (O := O) (R := R) (env := env) (resets := resets)
        (vals := vals) _ _ _ _ _ _ hte).1 hok
      simp only [Action.evalPure, ihc ha.1.1 hc hok₁, hv, ↓reduceIte]
      exact ihe ha.2 hte hok
  · -- `unop`: the operand
    rename_i v₁ ℓ₁ α₁ ok₁ hca iha
    simp only [Action.evalPure, iha ha hca hok]
    rfl
  · -- `binop`: the first operand, then the second
    rename_i v₁ ℓ₁ α₁ ok₁ hca v₂ ℓ₂ α₂ ok₂ hcb iha ihb
    have hok₁ := (compileAction_mono (O := O) (R := R) (env := env) (resets := resets)
      (vals := vals) _ _ _ _ _ _ hcb).1 hok
    simp only [Action.evalPure, iha ha.1 hca hok₁, ihb ha.2 hcb hok]
    rfl
  · -- a value call: what the circuits read of the leaf
    rename_i j m arg ρ ℓ₀ α₀ ok₀ a₁ ℓ₁ α₁ ok₁ hca r ℓj okj hcv ih
    obtain ⟨hok₁, hokj⟩ := (Circuit.eval_andS_eq_one _ _).mp hok
    simp only [Action.evalPure, ih ha hca hok₁]
    exact Leaf.callValue_relaxed (leaves j) (R j) (Lc j) (ℓ₁ j) m a₁ (.leafValue j m a₁) rfl hcv
      hokj
  · cases ha -- an action call, which the action does not make

/-- Where an action makes no call, its compiled log is as it was; where it
makes no action call, the compiled log keeps its writes. -/
theorem compileAction_frame (Lc : HwLog S I) :
    ∀ {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) (ρc : CEnv S I Γ) (ℓc : HwLog S I) (αc : Called S I)
      (okc : Circuit S I .bool) {retc : Circuit S I τ} {ℓc' : HwLog S I} {αc' : Called S I}
      {okc' : Circuit S I .bool},
      compileAction leaves Lc a ρc ℓc αc okc = (retc, ℓc', αc', okc') → ∀ k,
        (k ∉ a.instances → hw[ℓc'] k = hw[ℓc] k) ∧
        (k ∉ a.writes → Module.Log.dropReads (M := (leaves k).toModule) (hw[ℓc'] k) =
          Module.Log.dropReads (M := (leaves k).toModule) (hw[ℓc] k)) := by
  intro Γ τ a ρc ℓc αc okc retc ℓc' αc' okc' h
  fun_induction compileAction leaves Lc a ρc ℓc αc okc generalizing ℓc' αc' okc'
  all_goals try (simp only [Prod.mk.injEq] at h; obtain ⟨rfl, rfl, rfl, rfl⟩ := h)
  all_goals intro k
  · exact ⟨fun _ => rfl, fun _ => rfl⟩ -- a constant
  · exact ⟨fun _ => rfl, fun _ => rfl⟩ -- a variable
  · exact ⟨fun _ => rfl, fun _ => rfl⟩ -- `abort`
  · -- `let_`
    rename_i he ihe ihb
    have := ihe he k
    have := ihb h k
    grind
  · -- `seq`
    rename_i he iha ihb
    have := iha he k
    have := ihb h k
    grind
  · -- `ite`: whichever branch the multiplexers pick
    rename_i hc _ _ _ _ _ _ _ _ hte ht ihc iht ihe
    have := ihc hc k
    have := iht ht k
    have := ihe hte k
    rw [HwLog.eval_mux]
    split <;> grind
  · -- `unop`
    rename_i ha iha
    exact iha ha k
  · -- `binop`
    rename_i ha _ _ _ _ hb iha ihb
    have := iha ha k
    have := ihb hb k
    grind
  · -- a value call: the leaf's log marks a read
    rename_i j m arg ρ ℓ₀ α₀ ok₀ a₁ ℓ₁ α₁ ok₁ hca r ℓj okj hcv ih
    have := ih hca k
    rw [HwLog.eval_set]
    by_cases hk : k = j
    · subst hk
      simp only [updateAt_same]
      refine ⟨by grind, fun hw => ?_⟩
      rw [Leaf.callValue_dropReads _ _ _ _ _ _ hcv]
      exact (this.2 (by grind)).symm ▸ rfl
    · simp only [updateAt_ne _ _ hk]
      grind
  · -- an action call: the leaf's log, which the action writes
    rename_i j m arg ρ ℓ₀ α₀ ok₀ a₁ ℓ₁ α₁ ok₁ hca ℓj okj hcv ih
    have := ih hca k
    rw [HwLog.eval_set]
    by_cases hk : k = j
    · subst hk
      exact ⟨by grind, by grind⟩
    · simp only [updateAt_ne _ _ hk]
      grind

/-- A rule's circuits whose `ok` holds see its condition hold
(`Rule.GuardHolds`): the condition is the multiplexer's select, and the
`ok` of the branch it picks implies the condition's own `ok`. -/
theorem guardHolds_of_ok (Lc : HwLog S I) (r : Rule S) {retc : Circuit S I .unit}
    {ℓc : HwLog S I} {αc : Called S I} {okc : Circuit S I .bool}
    (h : compileAction leaves Lc r.body .nil HwLog.empty (.ofFn fun _ => .zero) .one =
      (retc, ℓc, αc, okc))
    (hok : ⟪okc⟫ = 1#1) : r.GuardHolds O leaves R hw[Lc] := by
  intro g body hg hga
  unfold Action.guard? at hg
  split at hg <;> cases hg
  rename_i heq
  rw [heq] at h
  rcases hc : compileAction leaves Lc g .nil HwLog.empty (.ofFn fun _ => .zero) .one with
    ⟨v, ℓ₁, α₁, ok₁⟩
  rcases ht : compileAction leaves Lc body .nil ℓ₁ α₁ ok₁ with ⟨tv, tℓ, tα, tok⟩
  simp only [compileAction, hc, ht, Prod.mk.injEq] at h
  obtain ⟨-, -, -, rfl⟩ := h
  rw [Circuit.eval_muxB_eq_one] at hok
  by_cases hv : ⟪v⟫ = 1#1 <;> simp only [hv, ↓reduceIte, Circuit.eval_zero_ne_one] at hok
  have hok₁ := (compileAction_mono (O := O) (R := R) (env := env) (resets := resets)
    (vals := vals) _ _ _ _ _ _ ht).1 hok
  exact (compileAction_pure Lc g .nil HwLog.empty _ .one hga hc hok₁).trans (congrArg some hv)

end Rules

/-! ## The scheduler (Kôika §6.3) -/

theorem splitFired_append (fs : List (String × Bool)) (n : String) (b : Bool) :
    splitFired (fs ++ [(n, b)]) =
      if b then ((splitFired fs).1 ++ [n], (splitFired fs).2)
      else ((splitFired fs).1, (splitFired fs).2 ++ [n]) := by
  cases b <;> simp [splitFired]

theorem fired_append_empty (f : Fired) : f ++ Fired.empty = f := by
  show Fired.append f Fired.empty = f
  cases f
  simp [Fired.append, Fired.empty]

theorem Body.firstCalled_eq_none_iff {S : Scope} (α : List (Fin S.length)) :
    Body.firstCalled α = none ↔ ∀ j, j ∉ α := by
  unfold Body.firstCalled
  rw [List.find?_eq_none]
  simp

section Sched

variable {S : Scope} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {resets : String → Bool}

set_option hygiene false in
local notation "⟪" c "⟫" => Circuit.eval O leaves R env resets vals c

set_option hygiene false in
local notation "hw[" ℓ "]" => HwLog.eval O leaves R env resets vals ℓ

/-- The empty table of α: nothing called. -/
theorem eval_called_empty {I : Interface} {env : TickEnv I} {vals : LogVals S} (j : Fin S.length) :
    ⟪(Table.ofFn fun _ => Circuit.zero : Called S I) j⟫ = 1#1 ↔ j ∈ ([] : List (Fin S.length)) := by
  simp

/-- A stage more is one more stage evaluated. -/
theorem SchedState.run_push {I : Interface} {env : TickEnv I} (st : SchedState S I)
    (log : HwLog S I) (out : StageOut S I) :
    (st.push log out).run O leaves R env resets =
      Stage.run O leaves R env resets (st.run O leaves R env resets) ⟨log, out⟩ := rfl

/-- One item of the schedule: the scheduler's state after it, with its
stages evaluated, is related to the cycle semantics' after it
(`CompileSchedRel`), given that it was before. The item's circuits are
evaluated in the values of the log before it, which the next item reads
as named (`HwLog.eval_named`). `sub` is what running a leaf's schedule
does, which is nothing. A rule's checks are left out at the leaves `skip`
names, which must be right about the semantics' log `acc.1` before the
rule as a sound certificate is (`Certificate.Sound`): if the rule's
condition holds as the circuits see it, a leaf it names has nothing
written if the rule calls it, and nothing at all if the rule writes it. -/
theorem compileItem_correct (hO : ∀ j, (leaves j).ValueTotal O) (body : Body S) (f : Flags)
    {env : TickEnv body.iface}
    (sub : (j : Fin S.length) → (leaves j).State O → (leaves j).Log → (leaves j).Log × Fired)
    (hsub : ∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty)) {skip : Fin S.length → Bool}
    (item : SchedItem S body.iface body.rules.length) (st : SchedState S body.iface)
    (acc : Body.ChildLog (fun j => (leaves j).toModule) × TickOut body.iface × Fired)
    (hskip : ∀ i, item = .rule i → ∀ k, skip k = true →
      body.rules[i].GuardHolds O leaves R acc.1 →
        (k ∈ body.rules[i].footprint → (acc.1 k).ReadOnly) ∧
          (k ∈ body.rules[i].writes → acc.1 k = Module.Log.empty _))
    (h : CompileSchedRel O leaves R env resets st (st.run O leaves R env resets) acc) :
    CompileSchedRel O leaves R env resets (compileItem body leaves f skip item st)
      ((compileItem body leaves f skip item st).run O leaves R env resets)
      (body.runItem .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub
        (some env) [] R item acc) := by
  generalize hsv : st.run O leaves R env resets = sv at h
  obtain ⟨vals, values, actions, fs⟩ := sv
  obtain ⟨L, out, fired⟩ := acc
  obtain ⟨hL, hv, ha, hf, hz⟩ := h
  dsimp only at hL hv ha hf hz
  have hz' := fun {g : Circuit S body.iface .bool} {ℓ : HwLog S body.iface} =>
    HwLog.dataZero_named (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
      (vals := vals) (fun _ => rfl) (HwLog.dataZero_mergeWith (onehot := f.onehot) (f := g) (B := ℓ) hz)
  cases item with
  | rule i =>
    -- a rule: it fires when `ok ∧ wf`, exactly when the semantics succeeds
    simp only [compileItem]
    rcases hc : compileAction leaves st.log body.rules[i].body .nil HwLog.empty
        (.ofFn fun _ => .zero) .one with ⟨retc, ℓc, αc, okc⟩
    have hcorr := compileAction_correct (R := R) (env := env) (resets := resets) (vals := vals) hO
      st.log body.rules[i].body .nil HwLog.empty (.ofFn fun _ => .zero) .one [] [] eval_called_empty
      hc
    rw [HwLog.eval_empty, hL] at hcorr
    simp only [CEnv.eval] at hcorr
    simp only [Body.runItem, List.nil_append, String.intercalate_singleton]
    have hwf := HwLog.eval_wfWith (O := O) (leaves := leaves) (R := R) (env := env)
      (resets := resets) (vals := vals) skip st.log ℓc
    rw [hL] at hwf
    -- with `ok`, the checks left out would have passed: at a leaf the rule writes, nothing
    -- was written before it; at one it reads only, neither log writes; at one it does not
    -- call, its log is empty
    have hall : ⟪okc⟫ = 1#1 → ⟪HwLog.wfWith leaves skip st.log ℓc⟫ = 1#1 →
        HwLog.Wf leaves L hw[ℓc] := by
      intro hok hw k
      cases hk : skip k
      · exact hwf.mp hw k hk
      · have hg := guardHolds_of_ok st.log body.rules[i] hc hok
        rw [hL] at hg
        obtain ⟨hfp, hwr⟩ := hskip i rfl k hk hg
        dsimp only at hfp hwr
        have hfr := compileAction_frame (O := O) (R := R) (env := env) (resets := resets)
          (vals := vals) st.log _ _ _ _ _ hc k
        rw [HwLog.eval_empty] at hfr
        by_cases hkw : k ∈ body.rules[i].writes
        · rw [hwr hkw]; exact Leaf.wf_of_empty _ _
        · by_cases hkf : k ∈ body.rules[i].footprint
          · exact Leaf.wf_of_readOnly _ (hfp hkf) (hfr.2 hkw)
          · rw [hfr.1 hkf]; exact Leaf.wf_empty _ _
    rw [SchedState.run_push, hsv]
    simp only [CompileSchedRel, SchedState.push, Stage.run]
    rw [HwLog.eval_named (fun _ => rfl), List.reverse_cons, splitFired_append]
    split_result hcorr
    · obtain ⟨-, hℓ, -, hok, hw⟩ := hcorr
      have hfire : ⟪Circuit.andWith f.foldFire okc (HwLog.wfWith leaves skip st.log ℓc)⟫ = 1#1 := by
        rw [Circuit.eval_andWith_eq_one, hwf]
        exact ⟨hok.mpr rfl, fun k _ => hℓ ▸ hw.mpr (HwLog.wf_empty _) k⟩
      have hwf' : HwLog.Wf leaves hw[st.log] hw[ℓc] := by
        rw [hL, hℓ]; exact hw.mpr (HwLog.wf_empty _)
      exact ⟨by rw [HwLog.eval_mergeWith hz fun _ => hwf']; simp [hfire, hL, hℓ], hv, ha,
        by simp [hf, hfire, Fired.fire], hz'⟩
    · have hfire : ¬⟪Circuit.andWith f.foldFire okc (HwLog.wfWith leaves skip st.log ℓc)⟫ = 1#1 := by
        rw [Circuit.eval_andWith_eq_one]
        rintro ⟨hok, hw⟩
        exact hcorr.elim (· hok) (· (hall hok hw))
      exact ⟨by rw [HwLog.eval_mergeWith hz fun h => absurd h hfire]; simp [hfire, hL], hv, ha,
        by simp [hf, hfire, Fired.fail], hz'⟩
  | inst j =>
    -- a leaf's schedule: nothing
    simp only [compileItem, Body.runItem, hsub, updateAt_self, fired_append_empty]
    rw [hsv]
    exact ⟨hL, hv, ha, hf, hz⟩
  | value m =>
    -- an output: it succeeds when `ok ∧ wf` and its body made no action call
    simp only [compileItem]
    rcases hc : compileAction leaves st.log (body.values m) (.cons (.inputArg m) .nil) HwLog.empty
        (.ofFn fun _ => .zero) .one with ⟨retc, ℓc, αc, okc⟩
    have hcorr := compileAction_correct (R := R) (env := env) (resets := resets) (vals := vals) hO
      st.log (body.values m) (.cons (.inputArg m) .nil) HwLog.empty (.ofFn fun _ => .zero) .one
      [] [] eval_called_empty hc
    rw [HwLog.eval_empty, hL] at hcorr
    simp only [Body.runItem, Body.cycleValue]
    have hwf := HwLog.eval_wf (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
      (vals := vals) st.log ℓc
    rw [hL] at hwf
    simp only [CEnv.eval, Circuit.eval] at hcorr
    rw [SchedState.run_push, hsv]
    simp only [CompileSchedRel, SchedState.push, Stage.run]
    rw [HwLog.eval_named (fun _ => rfl)]
    split_result hcorr
    · rename_i v ℓ' α' β'
      obtain ⟨hret, hℓ, hα', hok, hw⟩ := hcorr
      have hα0 : ⟪Circuit.allS (List.finRange S.length) fun j => Circuit.notS (αc j)⟫ = 1#1 ↔
          Body.firstCalled α' = none := by
        rw [Circuit.eval_allS_eq_one, Body.firstCalled_eq_none_iff]
        simp [hα']
      by_cases hfc : Body.firstCalled α' = none
      · have hok' : ⟪Circuit.andS (Circuit.andWith f.foldFire okc (HwLog.wf leaves st.log ℓc))
            (Circuit.allS (List.finRange S.length) fun j => Circuit.notS (αc j))⟫ = 1#1 := by
          rw [Circuit.eval_andS_eq_one, Circuit.eval_andWith_eq_one, hwf, hα0]
          exact ⟨⟨hok.mpr (by simp), hℓ ▸ hw.mpr (HwLog.wf_empty _)⟩, hfc⟩
        simp only [hfc]
        have hwf' : HwLog.Wf leaves hw[st.log] hw[ℓc] := by
          rw [hL, hℓ]; exact hw.mpr (HwLog.wf_empty _)
        refine ⟨by rw [HwLog.eval_mergeWith hz fun _ => hwf']; simp [hok', hL, hℓ], fun m' => ?_,
          ha, hf, hz'⟩
        by_cases hm : m' = m
        · subst hm; (simp [hok', hret]) <;> rfl
        · simp only [updateAt_ne _ _ hm, hv m']
      · -- the body made an action call
        have hok' : ¬⟪Circuit.andS (Circuit.andWith f.foldFire okc (HwLog.wf leaves st.log ℓc))
            (Circuit.allS (List.finRange S.length) fun j => Circuit.notS (αc j))⟫ = 1#1 := by
          rw [Circuit.eval_andS_eq_one, hα0]
          exact fun h' => hfc h'.2
        obtain ⟨j, hj⟩ := Option.ne_none_iff_exists'.mp hfc
        simp only [hj]
        refine ⟨by rw [HwLog.eval_mergeWith hz fun h => absurd h hok']; simp [hok', hL],
          fun m' => ?_, ha, hf, hz'⟩
        by_cases hm : m' = m
        · subst hm; (simp [hok']) <;> rfl
        · simp only [updateAt_ne _ _ hm, hv m']
    · have hok : ¬⟪Circuit.andS (Circuit.andWith f.foldFire okc (HwLog.wf leaves st.log ℓc))
          (Circuit.allS (List.finRange S.length) fun j => Circuit.notS (αc j))⟫ = 1#1 := by
        rw [Circuit.eval_andS_eq_one, Circuit.eval_andWith_eq_one, hwf]; grind
      refine ⟨by rw [HwLog.eval_mergeWith hz fun h => absurd h hok]; simp [hok, hL],
        fun m' => ?_, ha, hf, hz'⟩
      by_cases hm : m' = m
      · subst hm; (simp [hok]) <;> rfl
      · simp only [updateAt_ne _ _ hm, hv m']
  | action m =>
    -- an input: if the environment drives it, it succeeds when `ok ∧ wf`
    simp only [compileItem]
    rcases hc : compileAction leaves st.log (body.actions m) (.cons (.inputActArg m) .nil)
        HwLog.empty (.ofFn fun _ => .zero) .one with ⟨retc, ℓc, αc, okc⟩
    simp only [Body.runItem]
    have hwf := HwLog.eval_wf (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
      (vals := vals) st.log ℓc
    rw [hL] at hwf
    rw [SchedState.run_push, hsv]
    simp only [CompileSchedRel, SchedState.push, Stage.run]
    rcases hea : env.actions m with _ | v <;> dsimp only <;> rw [HwLog.eval_named (fun _ => rfl)]
    · -- not driven: nothing changes, and the output stays unobserved
      have hen : ¬⟪(Circuit.inputEn m : Circuit S body.iface .bool)⟫ = 1#1 := by simp [hea]
      have hen' : ¬⟪Circuit.andS (.inputEn m) (Circuit.andWith f.foldFire okc (HwLog.wf leaves st.log ℓc))⟫ = 1#1 :=
        by simp [hea]
      exact ⟨by rw [HwLog.eval_mergeWith hz fun h => absurd h hen']; simp [hen', hL], hv, ha, hf,
        hz'⟩
    · have hcorr := compileAction_correct (R := R) (env := env) (resets := resets) (vals := vals) hO
        st.log (body.actions m) (.cons (.inputActArg m) .nil) HwLog.empty
        (.ofFn fun _ => .zero) .one [] [] eval_called_empty hc
      rw [HwLog.eval_empty, hL] at hcorr
      simp only [CEnv.eval, Circuit.eval, hea, Option.getD_some] at hcorr
      have hen : ⟪(Circuit.inputEn m : Circuit S body.iface .bool)⟫ = 1#1 := by simp [hea]
      simp only [Body.cycleAction]
      split_result hcorr
      · obtain ⟨-, hℓ, -, hok, hw⟩ := hcorr
        have hok' : ⟪Circuit.andWith f.foldFire okc (HwLog.wf leaves st.log ℓc)⟫ = 1#1 := by
          rw [Circuit.eval_andWith_eq_one, hwf]
          exact ⟨hok.mpr (by simp), hℓ ▸ hw.mpr (HwLog.wf_empty _)⟩
        have hwf' : HwLog.Wf leaves hw[st.log] hw[ℓc] := by
          rw [hL, hℓ]; exact hw.mpr (HwLog.wf_empty _)
        refine ⟨by rw [HwLog.eval_mergeWith hz fun _ => hwf']; simp [hen, hok', hL, hℓ], hv,
          fun m' => ?_, hf, hz'⟩
        by_cases hm : m' = m
        · subst hm; (simp [hok']) <;> rfl
        · simp only [updateAt_ne _ _ hm, ha m']
      · have hok : ¬⟪Circuit.andWith f.foldFire okc (HwLog.wf leaves st.log ℓc)⟫ = 1#1 := by
          rw [Circuit.eval_andWith_eq_one, hwf]; grind
        refine ⟨by rw [HwLog.eval_mergeWith hz fun h => absurd h (by simp [hok])]; simp [hok, hL],
          hv, fun m' => ?_, hf, hz'⟩
        by_cases hm : m' = m
        · subst hm; (simp [hok]) <;> rfl
        · simp only [updateAt_ne _ _ hm, ha m']

end Sched

/-! ## Schedules, leaves' schedules and the commit -/

/-- An item of a childless node's schedule does nothing below the top: it
has no rules and no children, and the environment's items need the top. -/
theorem runItem_childless {O : Oracle} {mode : Mode}
    {children : (j : Fin ([] : Scope).length) → Module ([] : Scope)[j].2} (body : Body [])
    (hb : body.rules = []) (inv : (j : Fin ([] : Scope).length) → Invoker O (children j))
    (sub : (j : Fin ([] : Scope).length) → (children j).State O → (children j).Log →
      (children j).Log × Fired)
    (path : List String) (Rs : Body.ChildState O children)
    (item : SchedItem [] body.iface body.rules.length)
    (acc : Body.ChildLog children × TickOut body.iface × Fired) :
    (body.runItem mode inv sub none path Rs item acc).1 = acc.1 ∧
      (body.runItem mode inv sub none path Rs item acc).2.2 = acc.2.2 := by
  obtain ⟨L, out, fd⟩ := acc
  cases item with
  | rule i => exact absurd i.isLt (by simp [hb])
  | inst j => exact j.elim0
  | value m => exact ⟨rfl, rfl⟩
  | action m => exact ⟨rfl, rfl⟩

/-- A leaf's schedule, below the top, leaves the log as it was and fires
nothing. -/
theorem Leaf.runSchedule_toModule (mode : Mode) (O : Oracle) (c : String) {J : Interface} (l : Leaf J)
    (path : List String) (Rl : l.State O) (Ll : l.Log) :
    (Module.runSchedule mode O c l.toModule none path Rl Ll).1 = Ll ∧
      (Module.runSchedule mode O c l.toModule none path Rl Ll).2.2 = Fired.empty := by
  cases l with
  | reg r => exact ⟨rfl, rfl⟩
  | mem m => exact ⟨rfl, rfl⟩
  | extern e J args => exact ⟨rfl, rfl⟩
  | rst rs clock => exact ⟨rfl, rfl⟩
  | childless body hb =>
    simp only [Leaf.toModule, Module.runSchedule]
    refine List.foldlRecOn (motive := fun acc => acc.1 = Ll ∧ acc.2.2 = Fired.empty) _ _
      ?_ fun acc h item _ => ⟨(runItem_childless body hb _ _ path Rl item acc).1.trans h.1,
        (runItem_childless body hb _ _ path Rl item acc).2.trans h.2⟩
    exact ⟨rfl, rfl⟩

section Commit

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}
  {vals : LogVals S}

set_option hygiene false in
local notation "⟪" c "⟫" => Circuit.eval O leaves R env resets vals c

set_option hygiene false in
local notation "ev[" l "]" => Leaf.evalLog O leaves R env resets vals l

/-- A register's latest write, as the commit reads it: port 1's data,
else port 0's, else its value. -/
theorem Leaf.reg_latest {r : Reg} (Lc : LeafLog S I r.iface) (Rl : r.ty.denote)
    (old : Circuit S I r.ty) (hold : ⟪old⟫ = Rl) :
    ⟪Circuit.muxS (τ := r.ty) (Lc.wr (r.wr .p1)) (Lc.data (r.wr .p1))
        (Circuit.muxS (τ := r.ty) (Lc.wr (r.wr .p0)) (Lc.data (r.wr .p0)) old)⟫ =
      (Lc.regLog O leaves R env resets vals).latest Rl := by
  refine (Circuit.eval_muxS' _ _ _).trans ?_
  unfold RegLog.latest
  by_cases h1 : ⟪Lc.wr (r.wr .p1)⟫ = 1#1
  · simp only [h1, ↓reduceIte, Leaf.reg_wr1, Option.some_or, Option.getD_some]
  · simp only [h1, ↓reduceIte]
    refine (Circuit.eval_muxS' _ _ _).trans ?_
    simp only [Leaf.reg_wr1, Leaf.reg_wr0, h1, ↓reduceIte, Option.none_or]
    by_cases h0 : ⟪Lc.wr (r.wr .p0)⟫ = 1#1
    · simp only [h0, ↓reduceIte, Option.getD_some]
    · simp only [h0, ↓reduceIte, Option.getD_none]; exact hold

/-- A memory's write port, evaluated, is its log's write. -/
theorem Leaf.mem_port0 {m : Mem} (Lc : LeafLog S I m.iface) :
    (memPort m (Lc.wr (m.wr .p0)) (Lc.data (m.wr .p0))).eval (fun x => ⟪x⟫) =
      (Lc.memLog O leaves R env resets vals).wr0 := by
  simp only [WritePort.eval, memPort, LeafLog.memLog, LeafLog.wrVal]
  by_cases h : ⟪Lc.wr (m.wr .p0)⟫ = 1#1
  · simp only [h, ↓reduceIte]; rfl
  · simp only [h, ↓reduceIte]; rfl

theorem Leaf.mem_port1 {m : Mem} (Lc : LeafLog S I m.iface) :
    (memPort m (Lc.wr (m.wr .p1)) (Lc.data (m.wr .p1))).eval (fun x => ⟪x⟫) =
      (Lc.memLog O leaves R env resets vals).wr1 := by
  simp only [WritePort.eval, memPort, LeafLog.memLog, LeafLog.wrVal]
  by_cases h : ⟪Lc.wr (m.wr .p1)⟫ = 1#1
  · simp only [h, ↓reduceIte]; rfl
  · simp only [h, ↓reduceIte]; rfl

/-- The commit, leaf by leaf (§6.3, end): evaluating a leaf's next-state
circuits from the final hardware log, with the resets the circuits read,
is `Module.commit` of the log it evaluates to, for the tick's clock, the
leaf's ports connected to the flat module's by `σ`. `rd` reads the leaf's
value methods on the beginning-of-cycle state, as `leafValue` does. -/
theorem Leaf.step_correct (c : String) (σ : Binding) {J : Interface} (l : Leaf J)
    (Rl : l.State O) (Lc : LeafLog S I J)
    (rd : (m : Fin J.values.length) → Circuit S I J.values[m].arg → Circuit S I J.values[m].ret)
    (hrd : ∀ m a, ⟪rd m a⟫ = l.value O Rl m ⟪a⟫) :
    l.step O c σ resets (fun x => ⟪x⟫) (l.next c σ Lc rd) Rl =
      Module.commit O (fun x => σ.clock x == c) (fun x => resets (σ.reset x)) l.toModule Rl
        (ev[l] Lc) := by
  cases l with
  | reg r =>
    have hold : ⟪rd (r.rd .p0) (.const 0)⟫ = Rl := hrd _ _
    have hlatest := Leaf.reg_latest Lc Rl _ hold
    show ⟪(reg r).next c σ Lc rd⟫ =
      Module.commitReg r (fun x => σ.clock x == c) (fun x => resets (σ.reset x))
        (Lc.regLog O leaves R env resets vals) Rl
    unfold Leaf.next Module.commitReg
    by_cases hc : σ.clock r.clock = c <;> simp only [hc, ↓reduceIte, beq_self_eq_true, beq_iff_eq]
    · -- on the tick's clock: its reset's initial value, or its latest write
      cases r.reset
      · exact hlatest
      · refine (Circuit.eval_muxS' _ _ _).trans ?_
        split <;> simp_all
    · exact hold
  | mem m =>
    show MemLog.apply ⟨false, false, ((mem m).next c σ Lc rd).1.eval (fun x => ⟪x⟫),
        ((mem m).next c σ Lc rd).2.eval (fun x => ⟪x⟫)⟩ Rl =
      Module.commitMem m (fun x => σ.clock x == c) (Lc.memLog O leaves R env resets vals) Rl
    unfold Leaf.next Module.commitMem
    by_cases hc : σ.clock m.clock = c <;>
      simp only [hc, ↓reduceIte, beq_self_eq_true, beq_iff_eq, Leaf.mem_port0, Leaf.mem_port1] <;> rfl
  | extern e J args => rfl
  | rst rs clock => rfl
  | childless body hb => funext j; exact j.elim0

end Commit

namespace FlatModule

/-- `step` of a flat module given by its body and leaves. -/
theorem step_mk (O : Oracle) (c : String) {S : Scope} (body : Body S)
    (leaves : (j : Fin S.length) → Leaf S[j].2)
    (cc : ClockCircuits (mk body leaves).S body.iface (mk body leaves).leaves)
    (env : TickEnv body.iface) (resets : String → Bool)
    (R : (j : Fin S.length) → (leaves j).State O) :
    (mk body leaves).step O c cc env resets R =
      stepFrom O c body.binds leaves cc.next R env resets (cc.run O R env resets).vals := rfl

end FlatModule

section Flat

variable {S : Scope} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {resets : String → Bool}

/-- The scheduler and the cycle semantics agree item by item over a whole
schedule, after any items `pre`, under a sound certificate: what it says
of a rule after `pre` is right about the semantics' log after `pre`
(`Body.logAfter`), which the hypothesis of `compileItem_correct` asks. -/
theorem compileItems_correct (hO : ∀ j, (leaves j).ValueTotal O) (body : Body S)
    {env : TickEnv body.iface} {f : Flags} (hcert : f.cert.Sound)
    (sub : (j : Fin S.length) → (leaves j).State O → (leaves j).Log → (leaves j).Log × Fired)
    (hsub : ∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty)) :
    ∀ (items pre : List (SchedItem S body.iface body.rules.length)) (st : SchedState S body.iface),
      CompileSchedRel O leaves R env resets st (st.run O leaves R env resets)
        (pre.foldl (fun acc item => body.runItem .fjfj
          (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
          (Module.Log.empty (Module.node body fun j => (leaves j).toModule), TickOut.empty _,
            Fired.empty)) →
      CompileSchedRel O leaves R env resets
        (compileItems body leaves f pre items st)
        ((compileItems body leaves f pre items st).run O leaves R env resets)
        ((pre ++ items).foldl (fun acc item => body.runItem .fjfj
          (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
          (Module.Log.empty (Module.node body fun j => (leaves j).toModule), TickOut.empty _,
            Fired.empty))
  | [], pre, _, h => by rw [List.append_nil]; exact h
  | item :: items, pre, st, h => by
    have h' := compileItem_correct hO body f sub hsub (skip := f.cert.skip body pre item) item st _
      (fun i hi k hk hg => by
        subst hi
        exact hcert O leaves R body env sub hsub pre body.rules[i] k hk hg) h
    have := compileItems_correct hO body hcert sub hsub items (pre ++ [item]) _
      (by rw [List.foldl_append]; exact h')
    rwa [List.append_assoc, List.singleton_append] at this

/-- Before the first item: the empty hardware log, no stages. -/
theorem compileSchedRel_empty (body : Body S) (env : TickEnv body.iface) :
    CompileSchedRel O leaves R env resets SchedState.empty
      (SchedState.empty.run O leaves R env resets)
      (Module.Log.empty (Module.node body fun j => (leaves j).toModule), TickOut.empty body.iface,
        Fired.empty) :=
  ⟨HwLog.eval_empty, fun _ => rfl, fun _ => rfl, rfl, HwLog.dataZero_empty⟩

/-- A clock's stages, in schedule order, evaluated as the scheduler's,
last first. -/
theorem ClockCircuits.run_stages {I : Interface} (env : TickEnv I) (st : SchedState S I) :
    st.stages.reverse.foldl (Stage.run O leaves R env resets) StageVals.empty =
      st.run O leaves R env resets := by
  simp only [SchedState.run, List.foldl_reverse]

/-- `FlatModule.compile_correct` with the semantics' schedule run with any
`sub` that does what a leaf's schedule does: nothing. The circuits read
the resets `resets` over the node's reset namespace, and each leaf
commits with them through its binding, as the node's commit presents them
(`Module.commit`, `Module.commitResets`). -/
theorem compileFlat_correct (hO : ∀ j, (leaves j).ValueTotal O) {f : Flags}
    (hcert : f.cert.Sound) (body : Body S)
    (c : String) (env : TickEnv body.iface)
    (sub : (j : Fin S.length) → (leaves j).State O → (leaves j).Log → (leaves j).Log × Fired)
    (hsub : ∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty)) :
    FlatModule.step O c (FlatModule.mk body leaves)
        ((FlatModule.mk body leaves).compile f c) env resets R =
        (fun j => (leaves j).toModule.commit O (fun x => (body.binds j).clock x == c)
          (fun x => resets ((body.binds j).reset x)) (R j)
          (((body.schedule c).foldl (fun acc item => body.runItem .fjfj
            (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
            (Module.Log.empty (Module.node body fun j => (leaves j).toModule), TickOut.empty _,
              Fired.empty)).1 j)) ∧
      FlatModule.outputs O (FlatModule.mk body leaves)
          ((FlatModule.mk body leaves).compile f c) env resets R =
        ((body.schedule c).foldl (fun acc item => body.runItem .fjfj
            (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
            (Module.Log.empty (Module.node body fun j => (leaves j).toModule), TickOut.empty _,
              Fired.empty)).2.1.observe ∧
      splitFired (FlatModule.fired O (FlatModule.mk body leaves)
          ((FlatModule.mk body leaves).compile f c) env resets R) =
        (((body.schedule c).foldl (fun acc item => body.runItem .fjfj
            (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
            (Module.Log.empty (Module.node body fun j => (leaves j).toModule), TickOut.empty _,
              Fired.empty)).2.2.fired,
          ((body.schedule c).foldl (fun acc item => body.runItem .fjfj
            (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
            (Module.Log.empty (Module.node body fun j => (leaves j).toModule), TickOut.empty _,
              Fired.empty)).2.2.failed.map (·.1)) := by
  have hrel := compileItems_correct (R := R) (resets := resets) hO body hcert sub hsub
    (body.schedule c) [] SchedState.empty (compileSchedRel_empty body env)
  rw [List.nil_append] at hrel
  rw [FlatModule.step_mk]
  simp only [FlatModule.outputs, FlatModule.fired, FlatModule.compile, compileClock,
    ClockCircuits.run, ClockCircuits.run_stages]
  generalize compileItems body leaves f [] (body.schedule c) SchedState.empty = st
    at hrel ⊢
  generalize st.run O leaves R env resets = sv at hrel ⊢
  generalize (body.schedule c).foldl (fun acc item => body.runItem .fjfj
    (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
    (Module.Log.empty (Module.node body fun j => (leaves j).toModule), TickOut.empty _,
      Fired.empty) = acc at hrel ⊢
  obtain ⟨L, out, fired⟩ := acc
  obtain ⟨hL, hv, ha, hf, -⟩ := hrel
  dsimp only at hL hv ha hf ⊢
  refine ⟨?_, ?_, hf⟩
  · funext j
    simp only [FlatModule.stepFrom]
    rw [Leaf.step_correct (vals := sv.vals) c (body.binds j) (leaves j) (R j) (st.log j)
      (fun m a => .leafValue j m a) (fun _ _ => rfl)]
    rw [← hL]
    rfl
  · show TickObs.mk _ _ = TickObs.mk _ _
    congr 1
    · funext m; exact hv m
    · funext m; exact ha m

/-- The log the circuits of a clock leave, evaluated with any resets, is
the schedule's: a flat module's circuits of clock `c` give each leaf its
next state from one hardware log `L` (`Leaf.next`), which evaluates, in
the values of its stages with the resets `resets`, to one log `Lsem`
whatever `resets` are: the semantics' log of the schedule
(`compileItems_correct`), which reads no reset. So the circuits of a
tick depend on the resets only through what the leaves' next states make
of them, a register's reset. -/
theorem FlatModule.compile_log {I : Interface} (F : FlatModule I) {O : Oracle}
    (hO : ∀ j, (F.leaves j).ValueTotal O) {f : Flags} (hcert : f.cert.Sound) (c : String)
    (env : TickEnv I) (R : (j : Fin F.S.length) → (F.leaves j).State O) :
    ∃ (L : HwLog F.S I) (Lsem : Body.ChildLog (fun j => (F.leaves j).toModule)),
      (∀ j, (F.compile f c).next j =
        (F.leaves j).next c (F.body.binds j) (L j) (fun m a => .leafValue j m a)) ∧
      ∀ resets, HwLog.eval O F.leaves R env resets ((F.compile f c).run O R env resets).vals L =
        Lsem := by
  cases F with
  | @mk S body leaves =>
    refine ⟨(compileItems body leaves f [] (body.schedule c) SchedState.empty).log,
      ((body.schedule c).foldl (fun acc item => body.runItem .fjfj
        (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
        (fun _ Rj Lj => (Lj, Fired.empty)) (some env) [] R item acc)
        (Module.Log.empty (Module.node body fun j => (leaves j).toModule), TickOut.empty _,
          Fired.empty)).1, fun j => rfl, fun resets => ?_⟩
    have hrel := compileItems_correct (R := R) (resets := resets) hO body hcert
      (fun _ Rj Lj => (Lj, Fired.empty)) (fun _ _ _ => rfl) (body.schedule c) [] SchedState.empty
      (compileSchedRel_empty body env)
    have h := hrel.1
    rw [← ClockCircuits.run_stages] at h
    exact h

end Flat

/-! ## The theorem (Kôika's Theorem 2) -/

theorem Oracle.Total.totalOn {O : Oracle} (h : O.Total) (D : Design) : O.TotalOn D :=
  fun _ name I args _ => h name I args

theorem Oracle.totalOn_of_externs_nil {O : Oracle} {D : Design} (h : D.externs = []) :
    O.TotalOn D := by
  intro p name I args hm
  simp [h] at hm

theorem Leaf.valueTotal_of {O : Oracle} {J : Interface} (l : Leaf J)
    (h : ∀ (p : List String) (name : String) (J' : Interface) (args : ExternArgs),
      (p, name, J', args) ∈ l.toModule.externs →
      ∀ (m : Fin J'.values.length) (s : (O.denot name J' args).State)
        (a : J'.values[m].arg.denote), ∃ v, (O.denot name J' args).value m s a = .ok v) :
    l.ValueTotal O := by
  cases l with
  | extern e J args => exact h [] e J args (by simp [Leaf.toModule, Module.externs])
  | reg r => trivial
  | mem m => trivial
  | rst rs clock => trivial
  | childless b hb => trivial

theorem FlatModule.externs_mem {I : Interface} (F : FlatModule I) (j : Fin F.S.length)
    {p : List String} {name : String} {J : Interface} {args : ExternArgs}
    (h : (p, name, J, args) ∈ (F.leaves j).toModule.externs) :
    (F.S[j].1 :: p, name, J, args) ∈ F.toModule.externs := by
  cases F with
  | @mk S body leaves =>
    simp only [FlatModule.toModule, Module.externs, List.mem_flatMap, List.mem_finRange,
      true_and, List.mem_map]
    exact ⟨j, (p, name, J, args), h, rfl⟩

/-- A compiled design's leaves are total under an oracle total on the
design. -/
theorem Compiled.valueTotal {D : Design} (C : Compiled D) {O : Oracle} (hO : O.TotalOn D)
    (j : Fin C.flat.S.length) : (C.flat.leaves j).ValueTotal O :=
  Leaf.valueTotal_of _ fun p name J' args hmem => by
    have := FlatModule.externs_mem C.flat j hmem
    rw [C.flat_eq] at this
    exact hO _ name J' args this

/-- A compiled design's circuits are its flat module's (`FlatModule.compile`)
under the flags. -/
theorem Compiled.clock_of_compileWith {D : Design} {f : Flags} {C : Compiled D}
    (h : D.compileWith f = some C) (c : String) : C.clock c = C.flat.compile f c := by
  unfold Design.compileWith at h
  split at h
  · cases h; rfl
  · cases h

/-- A tick's schedule and commit (`Design.tickCore`): the schedule from
the empty log, then the commit of the clock and of the resets the tick
samples. -/
theorem Design.tickCore_eq_commit (mode : Mode) (O : Oracle) (D : Design) (c : String)
    (env : TickEnv D.iface) (s : D.State O) (resets : String → Bool) :
    D.tickCore mode O c env s resets =
      (D.top.commit O (· == c) (D.sampledPred c resets) s
          (D.top.runSchedule mode O c (some env) [] s (Module.Log.empty D.top)).1,
        ⟨(D.top.runSchedule mode O c (some env) [] s (Module.Log.empty D.top)).1,
          (D.top.runSchedule mode O c (some env) [] s (Module.Log.empty D.top)).2.1,
          (D.top.runSchedule mode O c (some env) [] s (Module.Log.empty D.top)).2.2⟩) := by
  unfold Design.tickCore
  rcases D.top.runSchedule mode O c (some env) [] s (Module.Log.empty D.top) with ⟨L, out, fired⟩
  rfl

/-- The compiler is correct for a flat module, total externs and flags
with a sound certificate: the circuits of clock `c`, evaluated on the
state `R` the tick starts in with the resets the commit of `resets`
presents to the leaves (`Module.commitPred`: the derived resets on `c`
whose conditions hold on `R` joining), give the state `Module.commit` of
`c` and `resets` leaves after the schedule (`Module.runSchedule` in
`Mode.fjfj`), what the environment sees of the tick, and the rules that
fire and fail, in order. -/
theorem FlatModule.compile_correct {O : Oracle} {I : Interface} (F : FlatModule I)
    (hO : ∀ j, (F.leaves j).ValueTotal O) {f : Flags} (hcert : f.cert.Sound) (c : String)
    (env : TickEnv I) (resets rs : String → Bool) (R : F.State O) :
    F.step O c (F.compile f c) env (F.toModule.commitPred O (· == c) resets R) R =
        F.toModule.commit O (· == c) resets R
          (F.toModule.runSchedule .fjfj O c (some env) [] R (Module.Log.empty F.toModule)).1 ∧
      F.outputs O (F.compile f c) env rs R =
        (F.toModule.runSchedule .fjfj O c (some env) [] R (Module.Log.empty F.toModule)).2.1.observe ∧
      splitFired (F.fired O (F.compile f c) env rs R) =
        ((F.toModule.runSchedule .fjfj O c (some env) [] R (Module.Log.empty F.toModule)).2.2.fired,
          (F.toModule.runSchedule .fjfj O c (some env) [] R
            (Module.Log.empty F.toModule)).2.2.failed.map (·.1)) := by
  cases F with
  | @mk S body leaves =>
    have hO' : ∀ j, (leaves j).ValueTotal O := hO
    simp only [FlatModule.toModule]
    erw [Module.runSchedule_node]
    have hsub : ∀ j Rj Lj, Module.childRun .fjfj O c body.binds (fun j => (leaves j).toModule) [] j
        Rj Lj = (Lj, Fired.empty) := fun j Rj Lj =>
      Module.runTicking_idle .fjfj O _ _ _ Rj Lj fun c' L' =>
        Leaf.runSchedule_toModule .fjfj O c' (leaves j) ([] ++ [S[j].1]) Rj L'
    exact ⟨(compileFlat_correct (resets := (Module.node body fun j => (leaves j).toModule).commitPred
        O (· == c) resets R) hO' hcert body c env _ hsub).1,
      (compileFlat_correct (resets := rs) hO' hcert body c env _ hsub).2⟩

theorem commit_transport {I : Interface} {M M' : Module I} (h : M' = M) (O : Oracle) (c : String)
    (env : TickEnv I) (resets : String → Bool) (R : M.State O) :
    M.commit O (· == c) resets R
        (M.runSchedule .fjfj O c (some env) [] R (Module.Log.empty M)).1 =
      cast (congrArg (Module.State O) h)
        (M'.commit O (· == c) resets (cast (congrArg (Module.State O) h).symm R)
          (M'.runSchedule .fjfj O c (some env) [] (cast (congrArg (Module.State O) h).symm R)
            (Module.Log.empty M')).1) := by
  subst h; rfl

theorem commitPred_transport {I : Interface} {M M' : Module I} (h : M' = M) (O : Oracle)
    (c : String) (resets : String → Bool) (R : M.State O) :
    M.commitPred O (· == c) resets R =
      M'.commitPred O (· == c) resets (cast (congrArg (Module.State O) h).symm R) := by
  subst h; rfl

theorem runSchedule_transport {I : Interface} {M M' : Module I} (h : M' = M) (O : Oracle)
    (c : String) (env : TickEnv I) (R : M.State O) :
    (M.runSchedule .fjfj O c (some env) [] R (Module.Log.empty M)).2 =
      (M'.runSchedule .fjfj O c (some env) [] (cast (congrArg (Module.State O) h).symm R)
        (Module.Log.empty M')).2 := by
  subst h; rfl

/-- The circuits of clock `c` evaluated from the state `R` they read with
the resets the tick's commit presents (`Compiled.stepCore`,
`Compiled.resetsAt`: the reset ports of `c` the tick samples and the
derived resets of `c` whose conditions hold on `R`) give the state the
schedule and the commit of a tick leave (`Design.tickCore`), under the
hypotheses of `Design.compileWith_step`. -/
theorem Design.compileWith_stepCore {D : Design} {f : Flags} (hcert : f.cert.Sound)
    {C : Compiled D} (hC : D.compileWith f = some C) {O : Oracle} (hO : O.TotalOn D) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    C.stepCore O c env (C.resetsAt O c resets R) R = (D.tickCore .fjfj O c env R resets).1 := by
  rw [Design.tickCore_eq_commit,
    commit_transport C.flat_eq O c env (D.sampledPred c resets) R]
  show cast _ (C.flat.step O c (C.clock c) env (D.top.commitPred O (· == c)
    (D.sampledPred c resets) R) (cast _ R)) = _
  rw [commitPred_transport C.flat_eq O c (D.sampledPred c resets) R,
    Compiled.clock_of_compileWith hC]
  erw [(FlatModule.compile_correct C.flat (C.valueTotal hO) hcert c env
      (D.sampledPred c resets) (D.sampledPred c resets) _).1]
  rfl

/-- What the environment sees of the circuits evaluated from the state
they read is what the schedule of a tick gives (`Design.tickCore`), under
the hypotheses of `Design.compileWith_step`. -/
theorem Design.compileWith_outputsCore {D : Design} {f : Flags} (hcert : f.cert.Sound)
    {C : Compiled D} (hC : D.compileWith f = some C) {O : Oracle} (hO : O.TotalOn D) (c : String)
    (env : TickEnv D.iface) (rs resets : String → Bool) (R : D.State O) :
    C.outputsCore O c env rs R = (D.tickCore .fjfj O c env R resets).2.out.observe := by
  rw [Design.tickCore_eq_commit]
  show C.flat.outputs O (C.clock c) env rs (cast _ R) =
    (D.top.runSchedule .fjfj O c (some env) [] R (Module.Log.empty D.top)).2.1.observe
  rw [runSchedule_transport C.flat_eq O c env R, Compiled.clock_of_compileWith hC,
    (FlatModule.compile_correct C.flat (C.valueTotal hO) hcert c env rs rs _).2.1]
  rfl

/-- The rules whose `fire` wires are `1`, the circuits evaluated from the
state they read, are the rules that fire in the schedule of a tick
(`Design.tickCore`), and the others those that fail, under the hypotheses
of `Design.compileWith_step`. -/
theorem Design.compileWith_firedCore {D : Design} {f : Flags} (hcert : f.cert.Sound)
    {C : Compiled D} (hC : D.compileWith f = some C) {O : Oracle} (hO : O.TotalOn D) (c : String)
    (env : TickEnv D.iface) (rs resets : String → Bool) (R : D.State O) :
    ((C.firedCore O c env rs R).filter (·.2)).map (·.1) =
        (D.tickCore .fjfj O c env R resets).2.fired.fired ∧
      ((C.firedCore O c env rs R).filter (!·.2)).map (·.1) =
        (D.tickCore .fjfj O c env R resets).2.fired.failed.map (·.1) := by
  rw [Design.tickCore_eq_commit]
  show ((C.flat.fired O (C.clock c) env rs (cast _ R)).filter (·.2)).map (·.1) =
      (D.top.runSchedule .fjfj O c (some env) [] R (Module.Log.empty D.top)).2.2.fired ∧
    ((C.flat.fired O (C.clock c) env rs (cast _ R)).filter (!·.2)).map (·.1) =
      (D.top.runSchedule .fjfj O c (some env) [] R (Module.Log.empty D.top)).2.2.failed.map (·.1)
  rw [runSchedule_transport C.flat_eq O c env R, Compiled.clock_of_compileWith hC]
  have h := (FlatModule.compile_correct C.flat (C.valueTotal hO) hcert c env rs rs
    (cast (congrArg (Module.State O) C.flat_eq).symm R)).2.2
  simp only [splitFired, Prod.mk.injEq] at h
  exact h

/-- **The compiler is correct under any flags with a sound certificate**
(Kôika's Theorem 2): for a design `D` that compiles to `C` under flags
whose certificate is sound (`Design.compileWith`, `Flags`,
`Certificate.Sound`), whichever merge and fold they ask for, and an oracle
whose externs are total (`Oracle.TotalOn`), evaluating the circuits of
clock `c` from the state `R` with the environment `env` and the resets
`resets` gives the state that a tick of the cycle semantics in
`Mode.fjfj` commits: both set the levels of the tick's resets around the
same schedule and commit (`Design.compileWith_stepCore`). -/
theorem Design.compileWith_step {D : Design} {f : Flags} (hcert : f.cert.Sound)
    {C : Compiled D} (hC : D.compileWith f = some C) {O : Oracle} (hO : O.TotalOn D) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    C.step O c env resets R = (D.tick .fjfj O c env R resets).1 :=
  congrArg (fun s => D.settleAll O (D.setLevels O (D.raisedLevels c resets) s))
    (Design.compileWith_stepCore hcert hC hO c env resets _)

/-- What the environment sees of a tick (`TickOut.observe`: the outputs'
results and whether the inputs' calls succeed, without the reasons of
failures) is what the circuits compute, under the hypotheses of
`Design.compileWith_step`. -/
theorem Design.compileWith_outputs {D : Design} {f : Flags} (hcert : f.cert.Sound)
    {C : Compiled D} (hC : D.compileWith f = some C) {O : Oracle} (hO : O.TotalOn D) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    C.outputs O c env resets R = (D.tick .fjfj O c env R resets).2.out.observe :=
  Design.compileWith_outputsCore hcert hC hO c env _ resets _

/-- The rules whose `fire` wires are `1` are the rules that fire in the
tick, and the others are those that fail, each in schedule order, under
the hypotheses of `Design.compileWith_step`. -/
theorem Design.compileWith_fired {D : Design} {f : Flags} (hcert : f.cert.Sound)
    {C : Compiled D} (hC : D.compileWith f = some C) {O : Oracle} (hO : O.TotalOn D) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    ((C.fired O c env resets R).filter (·.2)).map (·.1) = (D.tick .fjfj O c env R resets).2.fired.fired ∧
      ((C.fired O c env resets R).filter (!·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.failed.map (·.1) :=
  Design.compileWith_firedCore hcert hC hO c env _ resets _

/-- **Kôika's compiler is correct** (its Theorem 2): for a design `D` that
compiles to `C` with none of the optimizations (`Design.compilePlain`:
every check kept, writes merged by priority, nothing folded; which every
flattened design does) and an oracle whose externs are total
(`Oracle.TotalOn`), evaluating the circuits of clock `c` from the state `R`
with the environment `env` and the resets `resets` gives the state that a
tick of the cycle semantics in `Mode.fjfj` commits: `compileWith_step`
for `Flags.plain`, whose certificate is `Certificate.dynamic`, which is
sound. -/
theorem Design.compilePlain_step {D : Design} {C : Compiled D} (hC : D.compilePlain = some C)
    {O : Oracle} (hO : O.TotalOn D) (c : String) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) :
    C.step O c env resets R = (D.tick .fjfj O c env R resets).1 :=
  Design.compileWith_step (f := .plain) Certificate.dynamic_sound hC hO c env resets R

/-- What the environment sees of a tick is what the circuits compute,
under the hypotheses of `Design.compilePlain_step`. -/
theorem Design.compilePlain_outputs {D : Design} {C : Compiled D} (hC : D.compilePlain = some C)
    {O : Oracle} (hO : O.TotalOn D) (c : String) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) :
    C.outputs O c env resets R = (D.tick .fjfj O c env R resets).2.out.observe :=
  Design.compileWith_outputs (f := .plain) Certificate.dynamic_sound hC hO c env resets R

/-- The rules whose `fire` wires are `1` are the rules that fire in the
tick, and the others are those that fail, each in schedule order, under
the hypotheses of `Design.compilePlain_step`. -/
theorem Design.compilePlain_fired {D : Design} {C : Compiled D} (hC : D.compilePlain = some C)
    {O : Oracle} (hO : O.TotalOn D) (c : String) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) :
    ((C.fired O c env resets R).filter (·.2)).map (·.1) = (D.tick .fjfj O c env R resets).2.fired.fired ∧
      ((C.fired O c env resets R).filter (!·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.failed.map (·.1) :=
  Design.compileWith_fired (f := .plain) Certificate.dynamic_sound hC hO c env resets R
