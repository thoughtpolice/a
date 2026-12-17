-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Compile

/-!
# The compiler is correct

Kôika's Theorem 2 for Tuna (`Design.compile_step`, `Design.compile_outputs`,
`Design.compile_fired`): evaluating the circuits a design compiles to, from
the state a tick starts in, gives the state the cycle semantics commits in
`Mode.fjfj`, what the environment sees of the tick, and the rules that fire
and fail, in order, provided that the design's externs are total under the
oracle (`Oracle.TotalOn`, implied by `Oracle.Total`: an extern's value
method never fails, since a circuit reads a value whatever happens; a
design without externs needs nothing). The proof is Kôika's (Appendix A),
with the shapes of the logs aligned by construction:

- **Logs.** A hardware log evaluates to a log of the cycle semantics
  (`Leaf.evalLog`, `HwLog.eval`): a flag to whether it is `1`, a write's
  enable and data to an `Option`, a memory's data to its address and data,
  a childless node's to nothing. The empty log evaluates to the empty log,
  `HwLog.merge` to `append`, `HwLog.mux` to the branch its condition picks.
- **Deferred checks.** `Wf L ℓ` says what Kôika's Figure 5 checks of the
  rule's log `ℓ` against the earlier rules' `L`, and `HwLog.wf` evaluates to
  it (`HwLog.eval_wf`). `Rises ℓ ℓ'` says that `ℓ'` has every flag of `ℓ`;
  `Wf L` is antitone along it.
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
- **Schedules** (`compileItem_correct`): the scheduler's state is related to
  the semantics' log, outputs and fired rules item by item (`CompileSchedRel`).
- **Commit** (`Leaf.step_correct`): leaf by leaf.
- **Designs** (`FlatModule.compile_correct`, then the design's state cast
  along `Compiled.flat_eq`).

Everything is about `Mode.fjfj`, the compiler's specification. The
definitions come first, with their implicit arguments as binders of their
own, as in `Tuna.Proofs.Oraat`.

The compiler's circuits are typed by their leaves' interfaces, so a
register's data circuit has type `r.iface.actions[k].arg`, which is `r.ty`
only after unfolding `Reg.iface`; `simp` and `rw` do not see through that,
and the lemmas about a register's or a memory's log (`Leaf.reg_wr0`, …)
are stated at the semantics' types and proved with `show` and `exact`,
which do.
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
  ∀ (name : String) (I : Interface) (m : Fin I.values.length) (s : (O.denot name I).State)
    (a : I.values[m].arg.denote), ∃ v, (O.denot name I).value m s a = .ok v

/-- The externs of the design `D` are total under the oracle `O`: the value
methods of every extern of the design (`Design.externs`) succeed on every
state and argument. This is what the compiler's correctness needs. It
follows from `Oracle.Total` (`Oracle.Total.totalOn`), and every oracle is
total on a design without externs (`Oracle.totalOn_of_externs_nil`), such
as `Oracle.empty`, under which every extern fails. -/
def Oracle.TotalOn (O : Oracle) (D : Design) : Prop :=
  ∀ (p : List String) (name : String) (I : Interface), (p, name, I) ∈ D.externs →
    ∀ (m : Fin I.values.length) (s : (O.denot name I).State) (a : I.values[m].arg.denote),
      ∃ v, (O.denot name I).value m s a = .ok v

/-- The leaf's value methods never fail under the oracle `O`: always, but
for an extern, whose oracle's value methods must succeed on every state
and argument. -/
def Leaf.ValueTotal (O : Oracle) : {J : Interface} → Leaf J → Prop
  | _, .extern e J => ∀ (m : Fin J.values.length) (s : (O.denot e J).State)
      (a : J.values[m].arg.denote), ∃ v, (O.denot e J).value m s a = .ok v
  | _, .reg _ => True
  | _, .mem _ => True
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
def Rises {I : Interface} (a b : ExternLog I) : Prop := ∀ k, (a k).isSome = true → (b k).isSome = true

/-- No action method is called in both the earlier rules' `L` and the
current rule's `ℓ`. -/
def Wf {I : Interface} (L ℓ : ExternLog I) : Prop := ∀ k, (ℓ k).isSome = true → L k = none

end ExternLog

namespace LeafLog

/-- Whether the hardware log `ℓ` records a call of value method `m`: its
`rd` wire evaluates to `1`. -/
def rdVal (O : Oracle) {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    {J : Interface} (ℓ : LeafLog S I J) (m : Fin J.values.length) : Bool :=
  (ℓ.rd m).eval O leaves R env resets = 1#1

/-- The call of action method `m` that the hardware log `ℓ` records: the
value of its `data` wire if its `wr` wire evaluates to `1`. -/
def wrVal (O : Oracle) {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    {J : Interface} (ℓ : LeafLog S I J) (m : Fin J.actions.length) : Option J.actions[m].arg.denote :=
  if (ℓ.wr m).eval O leaves R env resets = 1#1 then some ((ℓ.data m).eval O leaves R env resets)
  else none

/-- The register log that the hardware log `ℓ` of a register evaluates
to. -/
def regLog (O : Oracle) {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    {r : Reg} (ℓ : LeafLog S I r.iface) : RegLog r.ty :=
  ⟨ℓ.rdVal O leaves R env resets (r.rd .p0), ℓ.rdVal O leaves R env resets (r.rd .p1),
    ℓ.wrVal O leaves R env resets (r.wr .p0), ℓ.wrVal O leaves R env resets (r.wr .p1)⟩

/-- The memory log that the hardware log `ℓ` of a memory evaluates to: a
write's argument is its address and data. -/
def memLog (O : Oracle) {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    {m : Mem} (ℓ : LeafLog S I m.iface) : MemLog m :=
  ⟨ℓ.rdVal O leaves R env resets (m.rd .p0), ℓ.rdVal O leaves R env resets (m.rd .p1),
    Option.map (α := m.iface.actions[m.wr .p0].arg.denote) m.splitWrite
      (ℓ.wrVal O leaves R env resets (m.wr .p0)),
    Option.map (α := m.iface.actions[m.wr .p1].arg.denote) m.splitWrite
      (ℓ.wrVal O leaves R env resets (m.wr .p1))⟩

end LeafLog

namespace Leaf

/-- The leaf's log `b` has every flag of `a`; a childless node's log has
none. -/
def Rises : {J : Interface} → (l : Leaf J) → l.Log → l.Log → Prop
  | _, reg r, a, b => RegLog.Rises (τ := r.ty) a b
  | _, mem m, a, b => MemLog.Rises (m := m) a b
  | _, extern _ J, a, b => ExternLog.Rises (I := J) a b
  | _, childless _ _, _, _ => True

/-- The current rule's log `ℓ` of the leaf may follow the earlier rules'
`L` (Kôika's Figure 5), what `Leaf.wf` computes. -/
def Wf : {J : Interface} → (l : Leaf J) → l.Log → l.Log → Prop
  | _, reg r, L, ℓ => RegLog.Wf (τ := r.ty) L ℓ
  | _, mem m, L, ℓ => MemLog.Wf (m := m) L ℓ
  | _, extern _ J, L, ℓ => ExternLog.Wf (I := J) L ℓ
  | _, childless _ _, _, _ => True

/-- The log of the cycle semantics that the hardware log `ℓ` of the leaf
evaluates to, its circuits evaluated with the oracle `O`, the scope's
leaves `leaves`, their state `R`, the environment `env` and the resets
`resets` (`LeafLog.rdVal`, `LeafLog.wrVal`): a flag is set when its circuit
is `1`, a write is the data circuit's value when its enable is `1`, a
memory's data is its address and data (`Mem.splitWrite`), and a childless
node's log is empty. -/
def evalLog (O : Oracle) {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool) :
    {J : Interface} → (l : Leaf J) → LeafLog S I J → l.Log
  | _, reg _, ℓ => ℓ.regLog O leaves R env resets
  | _, mem _, ℓ => ℓ.memLog O leaves R env resets
  | _, extern _ _, ℓ => ℓ.wrVal O leaves R env resets
  | _, childless _ _, _ => fun j => j.elim0

end Leaf

/-- The log of the cycle semantics that a hardware log evaluates to, leaf
by leaf (`Leaf.evalLog`): a log of the flat module's children. -/
def HwLog.eval (O : Oracle) {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (ℓ : HwLog S I) : Body.ChildLog (fun j => (leaves j).toModule) :=
  fun j => (leaves j).evalLog O leaves R env resets (ℓ j)

/-- `Leaf.Rises` at every leaf. -/
def HwLog.Rises {S : Scope} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (a b : Body.ChildLog (fun j => (leaves j).toModule)) : Prop :=
  ∀ j, (leaves j).Rises (a j) (b j)

/-- `Leaf.Wf` at every leaf: what `HwLog.wf` computes. -/
def HwLog.Wf {S : Scope} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (L ℓ : Body.ChildLog (fun j => (leaves j).toModule)) : Prop :=
  ∀ j, (leaves j).Wf (L j) (ℓ j)

/-- The values of the circuits of the variables. -/
def CEnv.eval (O : Oracle) {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool) :
    {Γ : Ctx} → CEnv S I Γ → Env Γ
  | _, .nil => .nil
  | _, .cons c ρ => .cons (c.eval O leaves R env resets) (CEnv.eval O leaves R env resets ρ)

/-- What the environment sees of a value method from the scheduler's state
`st`, as `FlatModule.outputs` reads it. -/
def SchedState.obsValue (O : Oracle) {S : Scope} {I : Interface}
    (leaves : (j : Fin S.length) → Leaf S[j].2) (R : (j : Fin S.length) → (leaves j).State O)
    (env : TickEnv I) (resets : String → Bool) (st : SchedState S I) (m : Fin I.values.length) :
    Option (Option I.values[m].ret.denote) :=
  (st.values m).map fun o =>
    if o.ok.eval O leaves R env resets = 1#1 then some (o.ret.eval O leaves R env resets) else none

/-- What the environment sees of an action method from the scheduler's
state `st`, as `FlatModule.outputs` reads it. -/
def SchedState.obsAction (O : Oracle) {S : Scope} {I : Interface}
    (leaves : (j : Fin S.length) → Leaf S[j].2) (R : (j : Fin S.length) → (leaves j).State O)
    (env : TickEnv I) (resets : String → Bool) (st : SchedState S I) (m : Fin I.actions.length) :
    Option Bool :=
  (st.actions m).bind fun ok => (env.actions m).map fun _ => ok.eval O leaves R env resets = 1#1

/-- The rules of the scheduler's state `st` with whether each fires, as
`FlatModule.fired` reads them. -/
def SchedState.obsFired (O : Oracle) {S : Scope} {I : Interface}
    (leaves : (j : Fin S.length) → Leaf S[j].2) (R : (j : Fin S.length) → (leaves j).State O)
    (env : TickEnv I) (resets : String → Bool) (st : SchedState S I) : List (String × Bool) :=
  st.fired.map fun (name, fire) => (name, fire.eval O leaves R env resets = 1#1)

/-- The names of the rules that fired, and of those that failed, in a list
of rules with whether each fired. -/
def splitFired (fs : List (String × Bool)) : List String × List String :=
  ((fs.filter (·.2)).map (·.1), (fs.filter (!·.2)).map (·.1))

/-- The scheduler's state `st`, evaluated, is the cycle semantics' state
after the same items of the schedule: the log, the outputs, and the rules
that fired and failed. -/
def CompileSchedRel (O : Oracle) {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (st : SchedState S I)
    (acc : Body.ChildLog (fun j => (leaves j).toModule) × TickOut I × Fired) : Prop :=
  HwLog.eval O leaves R env resets st.log = acc.1 ∧
    (∀ m, st.obsValue O leaves R env resets m = (acc.2.1.values m).map Except.toOption) ∧
    (∀ m, st.obsAction O leaves R env resets m = (acc.2.1.actions m).map Except.isOk) ∧
    splitFired (st.obsFired O leaves R env resets) = (acc.2.2.fired, acc.2.2.failed.map (·.1))

/-! ## Boolean circuits -/

namespace Circuit

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}

theorem bv_and_eq_one (x y : BitVec 1) : x &&& y = 1#1 ↔ x = 1#1 ∧ y = 1#1 := by
  rcases bool_cases x with rfl | rfl <;> rcases bool_cases y with rfl | rfl <;> decide

theorem bv_or_eq_one (x y : BitVec 1) : x ||| y = 1#1 ↔ x = 1#1 ∨ y = 1#1 := by
  rcases bool_cases x with rfl | rfl <;> rcases bool_cases y with rfl | rfl <;> decide

theorem bv_not_eq_one (x : BitVec 1) : ~~~x = 1#1 ↔ ¬x = 1#1 := by
  rcases bool_cases x with rfl | rfl <;> decide

theorem ofBool_eq_one (b : Bool) : BitVec.ofBool b = 1#1 ↔ b = true := by
  cases b <;> decide

@[simp] theorem eval_one_eq_one : (one : Circuit S I .bool).eval O leaves R env resets = 1#1 := rfl

@[simp] theorem eval_zero_ne_one : ¬(zero : Circuit S I .bool).eval O leaves R env resets = 1#1 := by
  show ¬(0#1 = 1#1); decide

@[simp] theorem eval_andS_eq_one (a b : Circuit S I .bool) :
    (andS a b).eval O leaves R env resets = 1#1 ↔
      a.eval O leaves R env resets = 1#1 ∧ b.eval O leaves R env resets = 1#1 := by
  rw [eval_andS, eval_and, bv_and_eq_one]

@[simp] theorem eval_orS_eq_one (a b : Circuit S I .bool) :
    (orS a b).eval O leaves R env resets = 1#1 ↔
      a.eval O leaves R env resets = 1#1 ∨ b.eval O leaves R env resets = 1#1 := by
  rw [eval_orS, eval_or, bv_or_eq_one]

@[simp] theorem eval_notS_eq_one (a : Circuit S I .bool) :
    (notS a).eval O leaves R env resets = 1#1 ↔ ¬a.eval O leaves R env resets = 1#1 := by
  rw [eval_notS, eval_not, bv_not_eq_one]

@[simp] theorem eval_impliesS_eq_one (a b : Circuit S I .bool) :
    (impliesS a b).eval O leaves R env resets = 1#1 ↔
      (a.eval O leaves R env resets = 1#1 → b.eval O leaves R env resets = 1#1) := by
  rw [eval_impliesS, eval_implies, bv_or_eq_one, bv_not_eq_one]
  constructor
  · rintro (h | h) h' <;> first | exact absurd h' h | exact h
  · intro h
    by_cases h' : a.eval O leaves R env resets = 1#1
    · exact .inr (h h')
    · exact .inl h'

@[simp] theorem eval_muxB_eq_one (c t e : Circuit S I .bool) :
    (muxB c t e).eval O leaves R env resets = 1#1 ↔
      if c.eval O leaves R env resets = 1#1 then t.eval O leaves R env resets = 1#1
      else e.eval O leaves R env resets = 1#1 := by
  rw [eval_muxB, eval_mux]
  split <;> exact Iff.rfl

@[simp] theorem eval_muxS' {τ : Ty} (c : Circuit S I .bool) (t e : Circuit S I τ) :
    (muxS c t e).eval O leaves R env resets =
      if c.eval O leaves R env resets = 1#1 then t.eval O leaves R env resets
      else e.eval O leaves R env resets := by
  rw [eval_muxS, eval_mux]

@[simp] theorem eval_allS_eq_one {α : Type} (xs : List α) (f : α → Circuit S I .bool) :
    (allS xs f).eval O leaves R env resets = 1#1 ↔ ∀ x ∈ xs, (f x).eval O leaves R env resets = 1#1 := by
  induction xs with
  | nil => simp [allS]
  | cons x xs ih =>
    simp only [allS, List.foldr] at ih ⊢
    rw [eval_andS_eq_one, ih]
    simp

@[simp] theorem eval_leafReady_eq_one (j : Fin S.length) (m : Fin S[j].2.actions.length)
    (a : Circuit S I S[j].2.actions[m].arg) :
    (leafReady j m a).eval O leaves R env resets = 1#1 ↔
      (leaves j).ready O (R j) m (a.eval O leaves R env resets) = true := by
  exact ofBool_eq_one _

@[simp] theorem eval_leafValue (j : Fin S.length) (m : Fin S[j].2.values.length)
    (a : Circuit S I S[j].2.values[m].arg) :
    (leafValue j m a).eval O leaves R env resets =
      (leaves j).value O (R j) m (a.eval O leaves R env resets) := rfl

@[simp] theorem eval_inputEn_eq_one (m : Fin I.actions.length) :
    (inputEn m : Circuit S I .bool).eval O leaves R env resets = 1#1 ↔ (env.actions m).isSome = true := by
  exact ofBool_eq_one _

@[simp] theorem eval_inputReset_eq_one (rs : String) :
    (inputReset rs : Circuit S I .bool).eval O leaves R env resets = 1#1 ↔ resets rs = true := by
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

set_option hygiene false in
local notation "⟪" c "⟫" => Circuit.eval O leaves R env resets c

set_option hygiene false in
local notation "ev[" l "]" => Leaf.evalLog O leaves R env resets l

namespace LeafLog

variable {J : Interface}

theorem rdVal_eq_true (ℓ : LeafLog S I J) (m : Fin J.values.length) :
    ℓ.rdVal O leaves R env resets m = true ↔ ⟪ℓ.rd m⟫ = 1#1 := by
  simp [rdVal]

theorem wrVal_isSome (ℓ : LeafLog S I J) (m : Fin J.actions.length) :
    (ℓ.wrVal O leaves R env resets m).isSome = true ↔ ⟪ℓ.wr m⟫ = 1#1 := by
  unfold wrVal; split <;> simp_all

theorem wrVal_eq_none (ℓ : LeafLog S I J) (m : Fin J.actions.length) :
    ℓ.wrVal O leaves R env resets m = none ↔ ¬⟪ℓ.wr m⟫ = 1#1 := by
  unfold wrVal; split <;> simp_all

@[simp] theorem rdVal_empty (m : Fin J.values.length) :
    (LeafLog.empty : LeafLog S I J).rdVal O leaves R env resets m = false := by
  simp [rdVal, LeafLog.empty]

@[simp] theorem wrVal_empty (m : Fin J.actions.length) :
    (LeafLog.empty : LeafLog S I J).wrVal O leaves R env resets m = none := by
  simp [wrVal, LeafLog.empty]

@[simp] theorem rdVal_merge (A B : LeafLog S I J) (m : Fin J.values.length) :
    (A.merge B).rdVal O leaves R env resets m =
      (A.rdVal O leaves R env resets m || B.rdVal O leaves R env resets m) := by
  simp [rdVal, LeafLog.merge]

@[simp] theorem wrVal_merge (A B : LeafLog S I J) (m : Fin J.actions.length) :
    (A.merge B).wrVal O leaves R env resets m =
      (B.wrVal O leaves R env resets m).or (A.wrVal O leaves R env resets m) := by
  simp only [wrVal, LeafLog.merge, Table.get_ofFn, Circuit.eval_orS_eq_one, Circuit.eval_muxS']
  by_cases ha : ⟪A.wr m⟫ = 1#1 <;> by_cases hb : ⟪B.wr m⟫ = 1#1 <;> simp [ha, hb]

@[simp] theorem rdVal_mux (c : Circuit S I .bool) (A B : LeafLog S I J) (m : Fin J.values.length) :
    (A.mux c B).rdVal O leaves R env resets m =
      if ⟪c⟫ = 1#1 then A.rdVal O leaves R env resets m else B.rdVal O leaves R env resets m := by
  by_cases hc : ⟪c⟫ = 1#1 <;> simp [rdVal, LeafLog.mux, hc]

@[simp] theorem wrVal_mux (c : Circuit S I .bool) (A B : LeafLog S I J) (m : Fin J.actions.length) :
    (A.mux c B).wrVal O leaves R env resets m =
      if ⟪c⟫ = 1#1 then A.wrVal O leaves R env resets m else B.wrVal O leaves R env resets m := by
  by_cases hc : ⟪c⟫ = 1#1 <;> simp [wrVal, LeafLog.mux, hc]

theorem rdVal_markRead (ℓ : LeafLog S I J) (m k : Fin J.values.length) :
    (ℓ.markRead m).rdVal O leaves R env resets k =
      (decide (k = m) || ℓ.rdVal O leaves R env resets k) := by
  by_cases h : k = m <;> simp [rdVal, LeafLog.markRead, Table.get_set_const, h]

@[simp] theorem wrVal_markRead (ℓ : LeafLog S I J) (m : Fin J.values.length) :
    (ℓ.markRead m).wrVal O leaves R env resets = ℓ.wrVal O leaves R env resets := rfl

@[simp] theorem rdVal_markWrite (ℓ : LeafLog S I J) (m : Fin J.actions.length)
    (v : Circuit S I J.actions[m].arg) :
    (ℓ.markWrite m v).rdVal O leaves R env resets = ℓ.rdVal O leaves R env resets := rfl

theorem wrVal_markWrite (ℓ : LeafLog S I J) (m : Fin J.actions.length)
    (v : Circuit S I J.actions[m].arg) :
    (ℓ.markWrite m v).wrVal O leaves R env resets =
      updateAt (β := fun k => Option J.actions[k].arg.denote) (ℓ.wrVal O leaves R env resets) m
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
and `LeafLog.wrVal` by `show`, which unfolds what `simp` would not. -/

section RegFields

variable {r : Reg} (ℓ : LeafLog S I r.iface)

theorem _root_.Tuna.Reg.iface_values_length (r : Reg) : r.iface.values.length = 2 := rfl
theorem _root_.Tuna.Reg.iface_actions_length (r : Reg) : r.iface.actions.length = 2 := rfl
theorem _root_.Tuna.Mem.iface_values_length (m : Mem) : m.iface.values.length = 2 := rfl
theorem _root_.Tuna.Mem.iface_actions_length (m : Mem) : m.iface.actions.length = 2 := rfl

theorem reg_rd0 : (ℓ.regLog O leaves R env resets).rd0 = true ↔ ⟪ℓ.rd (r.rd .p0)⟫ = 1#1 :=
  LeafLog.rdVal_eq_true ℓ (r.rd .p0)

theorem reg_rd1 : (ℓ.regLog O leaves R env resets).rd1 = true ↔ ⟪ℓ.rd (r.rd .p1)⟫ = 1#1 :=
  LeafLog.rdVal_eq_true ℓ (r.rd .p1)

theorem reg_wr0_isSome :
    (ℓ.regLog O leaves R env resets).wr0.isSome = true ↔ ⟪ℓ.wr (r.wr .p0)⟫ = 1#1 :=
  LeafLog.wrVal_isSome ℓ (r.wr .p0)

theorem reg_wr1_isSome :
    (ℓ.regLog O leaves R env resets).wr1.isSome = true ↔ ⟪ℓ.wr (r.wr .p1)⟫ = 1#1 :=
  LeafLog.wrVal_isSome ℓ (r.wr .p1)

theorem reg_wr0_eq_none : (ℓ.regLog O leaves R env resets).wr0 = none ↔ ¬⟪ℓ.wr (r.wr .p0)⟫ = 1#1 :=
  LeafLog.wrVal_eq_none ℓ (r.wr .p0)

theorem reg_wr1_eq_none : (ℓ.regLog O leaves R env resets).wr1 = none ↔ ¬⟪ℓ.wr (r.wr .p1)⟫ = 1#1 :=
  LeafLog.wrVal_eq_none ℓ (r.wr .p1)

theorem reg_wr0 : (ℓ.regLog O leaves R env resets).wr0 =
    if ⟪ℓ.wr (r.wr .p0)⟫ = 1#1 then
      some (Circuit.eval (τ := r.ty) O leaves R env resets (ℓ.data (r.wr .p0)))
    else none := rfl

theorem reg_wr1 : (ℓ.regLog O leaves R env resets).wr1 =
    if ⟪ℓ.wr (r.wr .p1)⟫ = 1#1 then
      some (Circuit.eval (τ := r.ty) O leaves R env resets (ℓ.data (r.wr .p1)))
    else none := rfl

theorem reg_markRead0 (h : 0 < r.iface.values.length) :
    (ℓ.markRead ⟨0, h⟩).regLog O leaves R env resets =
      { ℓ.regLog O leaves R env resets with rd0 := true } := by
  apply RegLog.ext'
  · show (ℓ.markRead ⟨0, h⟩).rdVal O leaves R env resets ⟨0, h⟩ = true
    simp [LeafLog.rdVal_markRead]
  · show (ℓ.markRead ⟨0, h⟩).rdVal O leaves R env resets ⟨1, by simp [Reg.iface_values_length]⟩ =
      ℓ.rdVal O leaves R env resets ⟨1, by simp [Reg.iface_values_length]⟩
    simp [LeafLog.rdVal_markRead, Fin.ext_iff]
  · rfl
  · rfl

theorem reg_markRead1 (h : 1 < r.iface.values.length) :
    (ℓ.markRead ⟨1, h⟩).regLog O leaves R env resets =
      { ℓ.regLog O leaves R env resets with rd1 := true } := by
  apply RegLog.ext'
  · show (ℓ.markRead ⟨1, h⟩).rdVal O leaves R env resets ⟨0, by simp [Reg.iface_values_length]⟩ =
      ℓ.rdVal O leaves R env resets ⟨0, by simp [Reg.iface_values_length]⟩
    simp [LeafLog.rdVal_markRead, Fin.ext_iff]
  · show (ℓ.markRead ⟨1, h⟩).rdVal O leaves R env resets ⟨1, h⟩ = true
    simp [LeafLog.rdVal_markRead]
  · rfl
  · rfl

theorem reg_markWrite0 (h : 0 < r.iface.actions.length)
    (v : Circuit S I r.iface.actions[(⟨0, h⟩ : Fin _)].arg) :
    (ℓ.markWrite ⟨0, h⟩ v).regLog O leaves R env resets =
      { ℓ.regLog O leaves R env resets with wr0 := some ⟪v⟫ } := by
  apply RegLog.ext'
  · rfl
  · rfl
  · show (ℓ.markWrite ⟨0, h⟩ v).wrVal O leaves R env resets ⟨0, h⟩ = some ⟪v⟫
    rw [LeafLog.wrVal_markWrite, updateAt_same]
  · show (ℓ.markWrite ⟨0, h⟩ v).wrVal O leaves R env resets ⟨1, by simp [Reg.iface_actions_length]⟩ =
      ℓ.wrVal O leaves R env resets ⟨1, by simp [Reg.iface_actions_length]⟩
    rw [LeafLog.wrVal_markWrite, updateAt_ne _ _ (by simp [Fin.ext_iff])]

theorem reg_markWrite1 (h : 1 < r.iface.actions.length)
    (v : Circuit S I r.iface.actions[(⟨1, h⟩ : Fin _)].arg) :
    (ℓ.markWrite ⟨1, h⟩ v).regLog O leaves R env resets =
      { ℓ.regLog O leaves R env resets with wr1 := some ⟪v⟫ } := by
  apply RegLog.ext'
  · rfl
  · rfl
  · show (ℓ.markWrite ⟨1, h⟩ v).wrVal O leaves R env resets ⟨0, by simp [Reg.iface_actions_length]⟩ =
      ℓ.wrVal O leaves R env resets ⟨0, by simp [Reg.iface_actions_length]⟩
    rw [LeafLog.wrVal_markWrite, updateAt_ne _ _ (by simp [Fin.ext_iff])]
  · show (ℓ.markWrite ⟨1, h⟩ v).wrVal O leaves R env resets ⟨1, h⟩ = some ⟪v⟫
    rw [LeafLog.wrVal_markWrite, updateAt_same]

end RegFields

section MemFields

variable {m : Mem} (ℓ : LeafLog S I m.iface)

theorem mem_rd0 : (ℓ.memLog O leaves R env resets).rd0 = true ↔ ⟪ℓ.rd (m.rd .p0)⟫ = 1#1 :=
  LeafLog.rdVal_eq_true ℓ (m.rd .p0)

theorem mem_rd1 : (ℓ.memLog O leaves R env resets).rd1 = true ↔ ⟪ℓ.rd (m.rd .p1)⟫ = 1#1 :=
  LeafLog.rdVal_eq_true ℓ (m.rd .p1)

theorem mem_wr0_isSome :
    (ℓ.memLog O leaves R env resets).wr0.isSome = true ↔ ⟪ℓ.wr (m.wr .p0)⟫ = 1#1 := by
  exact (isSome_map_iff _ _).trans (LeafLog.wrVal_isSome ℓ (m.wr .p0))

theorem mem_wr1_isSome :
    (ℓ.memLog O leaves R env resets).wr1.isSome = true ↔ ⟪ℓ.wr (m.wr .p1)⟫ = 1#1 := by
  exact (isSome_map_iff _ _).trans (LeafLog.wrVal_isSome ℓ (m.wr .p1))

theorem mem_wr0_eq_none : (ℓ.memLog O leaves R env resets).wr0 = none ↔ ¬⟪ℓ.wr (m.wr .p0)⟫ = 1#1 := by
  rw [← mem_wr0_isSome]; simp

theorem mem_wr1_eq_none : (ℓ.memLog O leaves R env resets).wr1 = none ↔ ¬⟪ℓ.wr (m.wr .p1)⟫ = 1#1 := by
  rw [← mem_wr1_isSome]; simp

theorem mem_wr0 : (ℓ.memLog O leaves R env resets).wr0 =
    if ⟪ℓ.wr (m.wr .p0)⟫ = 1#1 then
      some (m.splitWrite
        (Circuit.eval (τ := .bits (m.addr + m.data)) O leaves R env resets (ℓ.data (m.wr .p0))))
    else none := by
  simp only [LeafLog.memLog, LeafLog.wrVal]
  split <;> rfl

theorem mem_wr1 : (ℓ.memLog O leaves R env resets).wr1 =
    if ⟪ℓ.wr (m.wr .p1)⟫ = 1#1 then
      some (m.splitWrite
        (Circuit.eval (τ := .bits (m.addr + m.data)) O leaves R env resets (ℓ.data (m.wr .p1))))
    else none := by
  simp only [LeafLog.memLog, LeafLog.wrVal]
  split <;> rfl

theorem mem_markRead0 (h : 0 < m.iface.values.length) :
    (ℓ.markRead ⟨0, h⟩).memLog O leaves R env resets =
      { ℓ.memLog O leaves R env resets with rd0 := true } := by
  apply MemLog.ext'
  · show (ℓ.markRead ⟨0, h⟩).rdVal O leaves R env resets ⟨0, h⟩ = true
    simp [LeafLog.rdVal_markRead]
  · show (ℓ.markRead ⟨0, h⟩).rdVal O leaves R env resets ⟨1, by simp [Mem.iface_values_length]⟩ =
      ℓ.rdVal O leaves R env resets ⟨1, by simp [Mem.iface_values_length]⟩
    simp [LeafLog.rdVal_markRead, Fin.ext_iff]
  · rfl
  · rfl

theorem mem_markRead1 (h : 1 < m.iface.values.length) :
    (ℓ.markRead ⟨1, h⟩).memLog O leaves R env resets =
      { ℓ.memLog O leaves R env resets with rd1 := true } := by
  apply MemLog.ext'
  · show (ℓ.markRead ⟨1, h⟩).rdVal O leaves R env resets ⟨0, by simp [Mem.iface_values_length]⟩ =
      ℓ.rdVal O leaves R env resets ⟨0, by simp [Mem.iface_values_length]⟩
    simp [LeafLog.rdVal_markRead, Fin.ext_iff]
  · show (ℓ.markRead ⟨1, h⟩).rdVal O leaves R env resets ⟨1, h⟩ = true
    simp [LeafLog.rdVal_markRead]
  · rfl
  · rfl

theorem mem_markWrite0 (h : 0 < m.iface.actions.length)
    (v : Circuit S I m.iface.actions[(⟨0, h⟩ : Fin _)].arg) :
    (ℓ.markWrite ⟨0, h⟩ v).memLog O leaves R env resets =
      { ℓ.memLog O leaves R env resets with wr0 := some (m.splitWrite ⟪v⟫) } := by
  apply MemLog.ext'
  · rfl
  · rfl
  · show Option.map (α := m.iface.actions[(⟨0, h⟩ : Fin _)].arg.denote) m.splitWrite
        ((ℓ.markWrite ⟨0, h⟩ v).wrVal O leaves R env resets ⟨0, h⟩) = some (m.splitWrite ⟪v⟫)
    rw [LeafLog.wrVal_markWrite, updateAt_same]; rfl
  · show Option.map (α := m.iface.actions[(⟨1, by simp [Mem.iface_actions_length]⟩ : Fin _)].arg.denote)
        m.splitWrite ((ℓ.markWrite ⟨0, h⟩ v).wrVal O leaves R env resets
          ⟨1, by simp [Mem.iface_actions_length]⟩) =
      Option.map (α := m.iface.actions[(⟨1, by simp [Mem.iface_actions_length]⟩ : Fin _)].arg.denote)
        m.splitWrite (ℓ.wrVal O leaves R env resets ⟨1, by simp [Mem.iface_actions_length]⟩)
    rw [LeafLog.wrVal_markWrite, updateAt_ne _ _ (by simp [Fin.ext_iff])]

theorem mem_markWrite1 (h : 1 < m.iface.actions.length)
    (v : Circuit S I m.iface.actions[(⟨1, h⟩ : Fin _)].arg) :
    (ℓ.markWrite ⟨1, h⟩ v).memLog O leaves R env resets =
      { ℓ.memLog O leaves R env resets with wr1 := some (m.splitWrite ⟪v⟫) } := by
  apply MemLog.ext'
  · rfl
  · rfl
  · show Option.map (α := m.iface.actions[(⟨0, by simp [Mem.iface_actions_length]⟩ : Fin _)].arg.denote)
        m.splitWrite ((ℓ.markWrite ⟨1, h⟩ v).wrVal O leaves R env resets
          ⟨0, by simp [Mem.iface_actions_length]⟩) =
      Option.map (α := m.iface.actions[(⟨0, by simp [Mem.iface_actions_length]⟩ : Fin _)].arg.denote)
        m.splitWrite (ℓ.wrVal O leaves R env resets ⟨0, by simp [Mem.iface_actions_length]⟩)
    rw [LeafLog.wrVal_markWrite, updateAt_ne _ _ (by simp [Fin.ext_iff])]
  · show Option.map (α := m.iface.actions[(⟨1, h⟩ : Fin _)].arg.denote) m.splitWrite
        ((ℓ.markWrite ⟨1, h⟩ v).wrVal O leaves R env resets ⟨1, h⟩) = some (m.splitWrite ⟪v⟫)
    rw [LeafLog.wrVal_markWrite, updateAt_same]; rfl

end MemFields

theorem evalLog_empty {J : Interface} (l : Leaf J) :
    ev[l] LeafLog.empty = Module.Log.empty l.toModule := by
  cases l with
  | reg r =>
    show (LeafLog.empty : LeafLog S I r.iface).regLog O leaves R env resets = RegLog.empty
    apply RegLog.ext' <;> simp [reg_wr0_eq_none, reg_wr1_eq_none, LeafLog.empty, RegLog.empty,
      ← Bool.not_eq_true, reg_rd0, reg_rd1]
  | mem m =>
    show (LeafLog.empty : LeafLog S I m.iface).memLog O leaves R env resets = MemLog.empty
    apply MemLog.ext' <;> simp [mem_wr0_eq_none, mem_wr1_eq_none, LeafLog.empty, MemLog.empty,
      ← Bool.not_eq_true, mem_rd0, mem_rd1]
  | extern e J => funext k; simp [evalLog, Module.Log.empty, ExternLog.empty, toModule]
  | childless body h => funext j; exact j.elim0

theorem evalLog_merge {J : Interface} (l : Leaf J) (A B : LeafLog S I J) :
    ev[l] (A.merge B) = Module.Log.append (M := l.toModule) (ev[l] A) (ev[l] B) := by
  cases l with
  | reg r =>
    show (A.merge B).regLog O leaves R env resets =
      (A.regLog O leaves R env resets).append (B.regLog O leaves R env resets)
    apply RegLog.ext'
    · exact LeafLog.rdVal_merge A B (r.rd .p0)
    · exact LeafLog.rdVal_merge A B (r.rd .p1)
    · exact LeafLog.wrVal_merge A B (r.wr .p0)
    · exact LeafLog.wrVal_merge A B (r.wr .p1)
  | mem m =>
    show (A.merge B).memLog O leaves R env resets =
      (A.memLog O leaves R env resets).append (B.memLog O leaves R env resets)
    apply MemLog.ext'
    · exact LeafLog.rdVal_merge A B (m.rd .p0)
    · exact LeafLog.rdVal_merge A B (m.rd .p1)
    · simp only [LeafLog.memLog, MemLog.append, LeafLog.wrVal_merge]
      exact option_map_or _ _ _
    · simp only [LeafLog.memLog, MemLog.append, LeafLog.wrVal_merge]
      exact option_map_or _ _ _
  | extern e J => funext k; exact LeafLog.wrVal_merge A B k
  | childless body h => funext j; exact j.elim0

theorem evalLog_mux {J : Interface} (l : Leaf J) (c : Circuit S I .bool) (A B : LeafLog S I J) :
    ev[l] (A.mux c B) = if ⟪c⟫ = 1#1 then ev[l] A else ev[l] B := by
  by_cases hc : ⟪c⟫ = 1#1
  · rw [ite_eq_left hc]
    cases l with
    | reg r =>
      show (A.mux c B).regLog O leaves R env resets = A.regLog O leaves R env resets
      simp [LeafLog.regLog, hc]
    | mem m =>
      show (A.mux c B).memLog O leaves R env resets = A.memLog O leaves R env resets
      simp [LeafLog.memLog, hc]
    | extern e J => funext k; exact (LeafLog.wrVal_mux c A B k).trans (ite_eq_left hc)
    | childless body h => funext j; exact j.elim0
  · rw [ite_eq_right hc]
    cases l with
    | reg r =>
      show (A.mux c B).regLog O leaves R env resets = B.regLog O leaves R env resets
      simp [LeafLog.regLog, hc]
    | mem m =>
      show (A.mux c B).memLog O leaves R env resets = B.memLog O leaves R env resets
      simp [LeafLog.memLog, hc]
    | extern e J => funext k; exact (LeafLog.wrVal_mux c A B k).trans (ite_eq_right hc)
    | childless body h => funext j; exact j.elim0

theorem rises_refl {J : Interface} (l : Leaf J) (a : l.Log) : l.Rises a a := by
  cases l <;> simp [Rises, RegLog.Rises, MemLog.Rises, ExternLog.Rises]

theorem rises_trans {J : Interface} (l : Leaf J) {a b c : l.Log} (hab : l.Rises a b)
    (hbc : l.Rises b c) : l.Rises a c := by
  cases l with
  | reg r =>
    simp only [Rises, RegLog.Rises] at hab hbc ⊢
    exact ⟨hbc.1 ∘ hab.1, hbc.2.1 ∘ hab.2.1, hbc.2.2.1 ∘ hab.2.2.1, hbc.2.2.2 ∘ hab.2.2.2⟩
  | mem m =>
    simp only [Rises, MemLog.Rises] at hab hbc ⊢
    exact ⟨hbc.1 ∘ hab.1, hbc.2.1 ∘ hab.2.1, hbc.2.2.1 ∘ hab.2.2.1, hbc.2.2.2 ∘ hab.2.2.2⟩
  | extern e J =>
    simp only [Rises, ExternLog.Rises] at hab hbc ⊢
    exact fun k => hbc k ∘ hab k
  | childless body h => trivial

/-- `Wf L` is antitone along `Rises`: a log with fewer flags conflicts with
less. -/
theorem wf_of_rises {J : Interface} (l : Leaf J) {L ℓ ℓ' : l.Log} (h : l.Rises ℓ ℓ')
    (hw : l.Wf L ℓ') : l.Wf L ℓ := by
  cases l with
  | reg r =>
    simp only [Rises, RegLog.Rises, Wf, RegLog.Wf] at h hw ⊢
    refine ⟨fun h0 => hw.1 (h.1 h0), fun h0 => hw.2.1 (h.2.2.1 h0), fun h0 => hw.2.2 ?_⟩
    rcases h0 with h0 | h0
    · exact .inl (h.2.1 h0)
    · exact .inr (h.2.2.2 h0)
  | mem m =>
    simp only [Rises, MemLog.Rises, Wf, MemLog.Wf] at h hw ⊢
    refine ⟨fun h0 => hw.1 (h.1 h0), fun h0 => hw.2.1 (h.2.2.1 h0), fun h0 => hw.2.2 ?_⟩
    rcases h0 with h0 | h0
    · exact .inl (h.2.1 h0)
    · exact .inr (h.2.2.2 h0)
  | extern e J =>
    simp only [Rises, ExternLog.Rises, Wf, ExternLog.Wf] at h hw ⊢
    exact fun k hk => hw k (h k hk)
  | childless body h => trivial

/-- The empty log may follow any. -/
theorem wf_empty {J : Interface} (l : Leaf J) (L : l.Log) : l.Wf L (Module.Log.empty l.toModule) := by
  cases l <;> simp [Wf, RegLog.Wf, MemLog.Wf, ExternLog.Wf, Module.Log.empty, toModule,
    RegLog.empty, MemLog.empty, ExternLog.empty]

/-- `Leaf.wf` computes `Wf`. -/
theorem eval_wf {J : Interface} (l : Leaf J) (L ℓ : LeafLog S I J) :
    ⟪l.wf L ℓ⟫ = 1#1 ↔ l.Wf (ev[l] L) (ev[l] ℓ) := by
  cases l with
  | reg r =>
    show _ ↔ RegLog.Wf (L.regLog O leaves R env resets) (ℓ.regLog O leaves R env resets)
    simp only [wf, portsWf, RegLog.Wf, Circuit.eval_andS_eq_one,
      Circuit.eval_impliesS_eq_one, Circuit.eval_notS_eq_one, Circuit.eval_orS_eq_one,
      reg_rd0, reg_rd1, reg_wr0_isSome, reg_wr1_isSome, reg_wr0_eq_none, reg_wr1_eq_none,
      Bool.eq_false_iff, ne_eq]
    grind
  | mem m =>
    show _ ↔ MemLog.Wf (L.memLog O leaves R env resets) (ℓ.memLog O leaves R env resets)
    simp only [wf, portsWf, MemLog.Wf, Circuit.eval_andS_eq_one,
      Circuit.eval_impliesS_eq_one, Circuit.eval_notS_eq_one, Circuit.eval_orS_eq_one,
      mem_rd0, mem_rd1, mem_wr0_isSome, mem_wr1_isSome, mem_wr0_eq_none, mem_wr1_eq_none,
      Bool.eq_false_iff, ne_eq]
    grind
  | extern e J =>
    simp only [wf, Wf, ExternLog.Wf, Circuit.eval_allS_eq_one,
      Circuit.eval_impliesS_eq_one, Circuit.eval_notS_eq_one, List.mem_finRange, true_implies]
    exact forall_congr' fun k =>
      imp_congr (LeafLog.wrVal_isSome ℓ k).symm (LeafLog.wrVal_eq_none L k).symm
  | childless body h => simp [wf, Wf]

end Leaf

namespace HwLog

theorem eval_empty :
    HwLog.eval O leaves R env resets (HwLog.empty : HwLog S I) = Body.ChildLog.empty := by
  funext j
  simp [HwLog.eval, HwLog.empty, Leaf.evalLog_empty, Body.ChildLog.empty]

theorem eval_merge (A B : HwLog S I) :
    HwLog.eval O leaves R env resets (A.merge B) =
      Body.ChildLog.append (HwLog.eval O leaves R env resets A) (HwLog.eval O leaves R env resets B) := by
  funext j
  simp [HwLog.eval, HwLog.merge, Leaf.evalLog_merge, Body.ChildLog.append]

theorem eval_mux (c : Circuit S I .bool) (A B : HwLog S I) :
    HwLog.eval O leaves R env resets (HwLog.mux c A B) =
      if ⟪c⟫ = 1#1 then HwLog.eval O leaves R env resets A else HwLog.eval O leaves R env resets B := by
  funext j
  by_cases hc : ⟪c⟫ = 1#1 <;> simp [HwLog.eval, HwLog.mux, Leaf.evalLog_mux, hc]

theorem eval_set (ℓ : HwLog S I) (j : Fin S.length) (v : LeafLog S I S[j].2) :
    HwLog.eval O leaves R env resets (ℓ.set j v) =
      updateAt (HwLog.eval O leaves R env resets ℓ) j (ev[leaves j] v) := by
  funext k
  simp only [HwLog.eval, Table.get_set]
  by_cases h : k = j
  · subst h; simp
  · simp [updateAt_ne _ _ h, HwLog.eval]

theorem eval_wf (L ℓ : HwLog S I) :
    ⟪HwLog.wf leaves L ℓ⟫ = 1#1 ↔
      HwLog.Wf leaves (HwLog.eval O leaves R env resets L) (HwLog.eval O leaves R env resets ℓ) := by
  simp only [HwLog.wf, Circuit.eval_allS_eq_one, List.mem_finRange, true_implies, HwLog.Wf,
    HwLog.eval, Leaf.eval_wf]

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

theorem wf_update_iff (L ℓ : (k : Fin I.actions.length) → Option I.actions[k].arg.denote)
    (k : Fin I.actions.length) (v : I.actions[k].arg.denote)
    (hL : L k = none) :
    Wf L (updateAt (β := fun k => Option I.actions[k].arg.denote) ℓ k (some v)) ↔ Wf L ℓ := by
  constructor
  · intro hw k' hk'
    by_cases h : k' = k
    · subst h; exact hL
    · exact hw k' (by rw [updateAt_ne _ _ h]; exact hk')
  · intro hw k' hk'
    by_cases h : k' = k
    · subst h; exact hL
    · exact hw k' (by rw [updateAt_ne _ _ h] at hk'; exact hk')

theorem not_wf_update (L ℓ : (k : Fin I.actions.length) → Option I.actions[k].arg.denote)
    (k : Fin I.actions.length) (v : I.actions[k].arg.denote)
    (hL : (L k).isSome = true) :
    ¬Wf L (updateAt (β := fun k => Option I.actions[k].arg.denote) ℓ k (some v)) := by
  intro hw
  have := hw k (by rw [updateAt_same]; rfl)
  simp [this] at hL

end ExternLog

section Calls

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}

set_option hygiene false in
local notation "⟪" c "⟫" => Circuit.eval O leaves R env resets c

set_option hygiene false in
local notation "ev[" l "]" => Leaf.evalLog O leaves R env resets l

set_option hygiene false in
local notation "evρ" => CEnv.eval O leaves R env resets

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
  intro Γ τ a
  induction a with
  | const v =>
    intro ρc okc ℓ α β vc okc' h
    simp only [compileClosed, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h
    exact ⟨id, rfl, Iff.rfl⟩
  | var x =>
    intro ρc okc ℓ α β vc okc' h
    simp only [compileClosed, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h
    exact ⟨id, (CEnv.eval_lookup ρc x).symm, Iff.rfl⟩
  | abort =>
    intro ρc okc ℓ α β vc okc' h
    simp only [compileClosed, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h
    exact ⟨fun h => absurd h (Circuit.eval_zero_ne_one), Circuit.eval_zero_ne_one⟩
  | let_ x e body ihe ihb =>
    intro ρc okc ℓ α β vc okc' h
    simp only [compileClosed] at h
    rcases he : compileClosed e ρc okc with ⟨v1, ok1⟩
    rw [he] at h
    have IHe := ihe ρc okc ℓ α β he
    simp only [Body.cycleEval]
    rcases hse : Body.cycleEval mode inv Rs Ls e (evρ ρc) ℓ α β with f | ⟨v, ℓ1, α1, β1⟩ <;>
      rw [hse] at IHe <;> dsimp only
    · have IHb := ihb (.cons v1 ρc) ok1 ℓ α β h
      exact ⟨fun h' => IHe.1 (IHb.1 h'), fun h' => IHe.2 (IHb.1 h')⟩
    · obtain ⟨hv, hok⟩ := IHe.2
      have IHb := ihb (.cons v1 ρc) ok1 ℓ1 α1 β1 h
      have hρ : evρ (CEnv.cons (b := (x, _)) v1 ρc) = Env.cons (b := (x, _)) v (evρ ρc) := by
        simp [CEnv.eval, hv]
      rw [hρ] at IHb
      refine ⟨fun h' => IHe.1 (IHb.1 h'), ?_⟩
      rcases hsb : Body.cycleEval mode inv Rs Ls body (.cons v (evρ ρc)) ℓ1 α1 β1 with
        f | ⟨w, ℓ2, α2, β2⟩ <;> rw [hsb] at IHb <;> dsimp only
      · exact IHb.2
      · exact ⟨IHb.2.1, IHb.2.2.trans hok⟩
  | seq a b iha ihb =>
    intro ρc okc ℓ α β vc okc' h
    simp only [compileClosed] at h
    rcases he : compileClosed a ρc okc with ⟨v1, ok1⟩
    rw [he] at h
    have IHa := iha ρc okc ℓ α β he
    simp only [Body.cycleEval]
    rcases hse : Body.cycleEval mode inv Rs Ls a (evρ ρc) ℓ α β with f | ⟨v, ℓ1, α1, β1⟩ <;>
      rw [hse] at IHa <;> dsimp only
    · have IHb := ihb ρc ok1 ℓ α β h
      exact ⟨fun h' => IHa.1 (IHb.1 h'), fun h' => IHa.2 (IHb.1 h')⟩
    · obtain ⟨_, hok⟩ := IHa.2
      have IHb := ihb ρc ok1 ℓ1 α1 β1 h
      refine ⟨fun h' => IHa.1 (IHb.1 h'), ?_⟩
      rcases hsb : Body.cycleEval mode inv Rs Ls b (evρ ρc) ℓ1 α1 β1 with
        f | ⟨w, ℓ2, α2, β2⟩ <;> rw [hsb] at IHb <;> dsimp only
      · exact IHb.2
      · exact ⟨IHb.2.1, IHb.2.2.trans hok⟩
  | ite c t e ihc iht ihe =>
    intro ρc okc ℓ α β vc okc' h
    simp only [compileClosed] at h
    rcases hc : compileClosed c ρc okc with ⟨v1, ok1⟩
    rw [hc] at h
    rcases ht : compileClosed t ρc ok1 with ⟨tv, tok⟩
    rcases hte : compileClosed e ρc ok1 with ⟨ev, eok⟩
    rw [ht, hte] at h
    simp only [Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h
    have IHc := ihc ρc okc ℓ α β hc
    have hmono : ⟪Circuit.muxB v1 tok eok⟫ = 1#1 → ⟪ok1⟫ = 1#1 := by
      rw [Circuit.eval_muxB_eq_one]
      split
      · exact (iht ρc ok1 ℓ α β ht).1
      · exact (ihe ρc ok1 ℓ α β hte).1
    refine ⟨fun h' => IHc.1 (hmono h'), ?_⟩
    simp only [Body.cycleEval]
    rcases hse : Body.cycleEval mode inv Rs Ls c (evρ ρc) ℓ α β with f | ⟨v, ℓ1, α1, β1⟩ <;>
      rw [hse] at IHc <;> dsimp only
    · exact fun h' => IHc.2 (hmono h')
    · obtain ⟨hv, hok⟩ := IHc.2
      by_cases hv1 : v = 1#1
      · simp only [hv1, ↓reduceIte]
        have IHt := iht ρc ok1 ℓ1 α1 β1 ht
        rcases hst : Body.cycleEval mode inv Rs Ls t (evρ ρc) ℓ1 α1 β1 with
          f | ⟨w, ℓ2, α2, β2⟩ <;> rw [hst] at IHt <;> dsimp only
        · rw [Circuit.eval_muxB_eq_one, hv, ite_eq_left hv1]; exact IHt.2
        · rw [Circuit.eval_muxS', Circuit.eval_muxB_eq_one, hv, ite_eq_left hv1, ite_eq_left hv1]
          exact ⟨IHt.2.1, IHt.2.2.trans hok⟩
      · simp only [hv1, ↓reduceIte]
        have IHe := ihe ρc ok1 ℓ1 α1 β1 hte
        rcases hst : Body.cycleEval mode inv Rs Ls e (evρ ρc) ℓ1 α1 β1 with
          f | ⟨w, ℓ2, α2, β2⟩ <;> rw [hst] at IHe <;> dsimp only
        · rw [Circuit.eval_muxB_eq_one, hv, ite_eq_right hv1]; exact IHe.2
        · rw [Circuit.eval_muxS', Circuit.eval_muxB_eq_one, hv, ite_eq_right hv1, ite_eq_right hv1]
          exact ⟨IHe.2.1, IHe.2.2.trans hok⟩
  | unop op a iha =>
    intro ρc okc ℓ α β vc okc' h
    simp only [compileClosed] at h
    rcases he : compileClosed a ρc okc with ⟨v1, ok1⟩
    rw [he] at h
    simp only [Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h
    have IHa := iha ρc okc ℓ α β he
    refine ⟨IHa.1, ?_⟩
    simp only [Body.cycleEval]
    rcases hse : Body.cycleEval mode inv Rs Ls a (evρ ρc) ℓ α β with f | ⟨v, ℓ1, α1, β1⟩ <;>
      rw [hse] at IHa <;> dsimp only
    · exact IHa.2
    · exact ⟨by simp [Circuit.eval, IHa.2.1], IHa.2.2⟩
  | binop op a b iha ihb =>
    intro ρc okc ℓ α β vc okc' h
    simp only [compileClosed] at h
    rcases he : compileClosed a ρc okc with ⟨v1, ok1⟩
    rw [he] at h
    rcases hb : compileClosed b ρc ok1 with ⟨v2, ok2⟩
    rw [hb] at h
    simp only [Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h
    have IHa := iha ρc okc ℓ α β he
    refine ⟨fun h' => IHa.1 ((ihb ρc ok1 ℓ α β hb).1 h'), ?_⟩
    simp only [Body.cycleEval]
    rcases hse : Body.cycleEval mode inv Rs Ls a (evρ ρc) ℓ α β with f | ⟨v, ℓ1, α1, β1⟩ <;>
      rw [hse] at IHa <;> dsimp only
    · exact fun h' => IHa.2 ((ihb ρc ok1 ℓ α β hb).1 h')
    · have IHb := ihb ρc ok1 ℓ1 α1 β1 hb
      rcases hsb : Body.cycleEval mode inv Rs Ls b (evρ ρc) ℓ1 α1 β1 with
        f | ⟨w, ℓ2, α2, β2⟩ <;> rw [hsb] at IHb <;> dsimp only
      · exact IHb.2
      · exact ⟨by simp [Circuit.eval, IHa.2.1, IHb.2.1], IHb.2.2.trans IHa.2.2⟩
  | callValue j _ _ _ => exact j.elim0
  | callAction j _ _ _ => exact j.elim0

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
    (resets := resets) (mode := mode) inv Rs Ls a ρc okc ℓ α β h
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
      ((ℓc.regLog O leaves R env resets).wr0 = none ∧ (ℓc.regLog O leaves R env resets).wr1 = none ∧
        (ℓc.regLog O leaves R env resets).rd1 = false) := by
  simp only [portsWrite, Circuit.eval_andS_eq_one, Circuit.eval_notS_eq_one, reg_wr0_eq_none,
    reg_wr1_eq_none, Bool.eq_false_iff, ne_eq, reg_rd1]

theorem reg_ports_p1 {r : Reg} (ℓc : LeafLog S I r.iface) :
    ⟪portsWrite ℓc (r.rd .p1) (r.wr .p0) (r.wr .p1) .p1⟫ = 1#1 ↔
      (ℓc.regLog O leaves R env resets).wr1 = none := by
  simp only [portsWrite, Circuit.eval_notS_eq_one, reg_wr1_eq_none]

theorem mem_ports_p0 {m : Mem} (ℓc : LeafLog S I m.iface) :
    ⟪portsWrite ℓc (m.rd .p1) (m.wr .p0) (m.wr .p1) .p0⟫ = 1#1 ↔
      ((ℓc.memLog O leaves R env resets).wr0 = none ∧ (ℓc.memLog O leaves R env resets).wr1 = none ∧
        (ℓc.memLog O leaves R env resets).rd1 = false) := by
  simp only [portsWrite, Circuit.eval_andS_eq_one, Circuit.eval_notS_eq_one, mem_wr0_eq_none,
    mem_wr1_eq_none, Bool.eq_false_iff, ne_eq, mem_rd1]

theorem mem_ports_p1 {m : Mem} (ℓc : LeafLog S I m.iface) :
    ⟪portsWrite ℓc (m.rd .p1) (m.wr .p0) (m.wr .p1) .p1⟫ = 1#1 ↔
      (ℓc.memLog O leaves R env resets).wr1 = none := by
  simp only [portsWrite, Circuit.eval_notS_eq_one, mem_wr1_eq_none]

/-- A memory's port-1 read compiles to `MemLog.forward`. -/
theorem mem_forward {m : Mem} (Lc : LeafLog S I m.iface) (Rl : m.Contents)
    (a : Circuit S I (.bits m.addr)) (raw : Circuit S I (.bits m.data)) (hraw : ⟪raw⟫ = Rl ⟪a⟫) :
    ⟪Circuit.muxS (Circuit.andS (Lc.wr (m.wr .p0)) (.binop .eq (memAddr m (Lc.data (m.wr .p0))) a))
        (memData m (Lc.data (m.wr .p0))) raw⟫ =
      MemLog.forward Rl ⟪a⟫ (Lc.memLog O leaves R env resets) := by
  refine (Circuit.eval_muxS' _ _ _).trans ?_
  simp only [MemLog.forward, mem_wr0, Circuit.eval_andS_eq_one]
  by_cases hc : ⟪Lc.wr (m.wr .p0)⟫ = 1#1
  · simp only [hc, true_and, ↓reduceIte, Mem.splitWrite, memAddr, memData, Circuit.eval,
      Unop.eval, Binop.eval, hraw]
    exact ite_iff_eq (ofBool_beq_eq_one _ _) _ _
  · simp only [hc, false_and, ↓reduceIte, hraw]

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
  cases l with
  | reg r =>
    rcases m with ⟨_ | _ | k, hm⟩
    · simp only [callValue, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl, rfl⟩ := h
      have e : (Module.invoker .fjfj O name (reg r).toModule).value ⟨0, hm⟩ ⟪a⟫ Rl
          (ev[reg r] Lc) (ev[reg r] ℓc) =
            RegLog.read0 name Rl (Lc.regLog O leaves R env resets)
              (ℓc.regLog O leaves R env resets) := rfl
      rw [e]
      have hs := RegLog.read0_outcome name Rl (Lc.regLog O leaves R env resets)
        (ℓc.regLog O leaves R env resets)
      rcases hrd : RegLog.read0 name Rl (Lc.regLog O leaves R env resets)
          (ℓc.regLog O leaves R env resets) with f | ⟨ℓ', v⟩ <;> rw [hrd] at hs <;> dsimp only
      · right
        show ¬RegLog.Wf (Lc.regLog O leaves R env resets)
          ((ℓc.markRead ⟨0, hm⟩).regLog O leaves R env resets)
        rw [reg_markRead0]; exact hs
      · obtain ⟨rfl, rfl, hw⟩ := hs
        exact ⟨hraw, reg_markRead0 ℓc hm, rfl, hw⟩
    · simp only [callValue, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl, rfl⟩ := h
      have e : (Module.invoker .fjfj O name (reg r).toModule).value ⟨1, hm⟩ ⟪a⟫ Rl
          (ev[reg r] Lc) (ev[reg r] ℓc) =
            RegLog.read1 name Rl (Lc.regLog O leaves R env resets)
              (ℓc.regLog O leaves R env resets) := rfl
      rw [e]
      have hs := RegLog.read1_outcome name Rl (Lc.regLog O leaves R env resets)
        (ℓc.regLog O leaves R env resets)
      rcases hrd : RegLog.read1 name Rl (Lc.regLog O leaves R env resets)
          (ℓc.regLog O leaves R env resets) with f | ⟨ℓ', v⟩ <;> rw [hrd] at hs <;> dsimp only
      · right
        show ¬RegLog.Wf (Lc.regLog O leaves R env resets)
          ((ℓc.markRead ⟨1, hm⟩).regLog O leaves R env resets)
        rw [reg_markRead1]; exact hs
      · obtain ⟨rfl, rfl, hw⟩ := hs
        refine ⟨(Circuit.eval_muxS' _ _ _).trans (ite_getD_eq (reg_wr0 Lc) hraw),
          reg_markRead1 ℓc hm, rfl, hw⟩
    · exact absurd hm (by simp [Reg.iface_values_length])
  | mem mm =>
    rcases m with ⟨_ | _ | k, hm⟩
    · simp only [callValue, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl, rfl⟩ := h
      have e : (Module.invoker .fjfj O name (mem mm).toModule).value ⟨0, hm⟩ ⟪a⟫ Rl
          (ev[mem mm] Lc) (ev[mem mm] ℓc) =
            MemLog.read0 name Rl ⟪a⟫ (Lc.memLog O leaves R env resets)
              (ℓc.memLog O leaves R env resets) := rfl
      rw [e]
      have hs := MemLog.read0_outcome name Rl ⟪a⟫ (Lc.memLog O leaves R env resets)
        (ℓc.memLog O leaves R env resets)
      rcases hrd : MemLog.read0 name Rl ⟪a⟫ (Lc.memLog O leaves R env resets)
          (ℓc.memLog O leaves R env resets) with f | ⟨ℓ', v⟩ <;> rw [hrd] at hs <;> dsimp only
      · right
        show ¬MemLog.Wf (Lc.memLog O leaves R env resets)
          ((ℓc.markRead ⟨0, hm⟩).memLog O leaves R env resets)
        rw [mem_markRead0]; exact hs
      · obtain ⟨rfl, rfl, hw⟩ := hs
        exact ⟨hraw, mem_markRead0 ℓc hm, rfl, hw⟩
    · simp only [callValue, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl, rfl⟩ := h
      have e : (Module.invoker .fjfj O name (mem mm).toModule).value ⟨1, hm⟩ ⟪a⟫ Rl
          (ev[mem mm] Lc) (ev[mem mm] ℓc) =
            MemLog.read1 name Rl ⟪a⟫ (Lc.memLog O leaves R env resets)
              (ℓc.memLog O leaves R env resets) := rfl
      rw [e]
      have hs := MemLog.read1_outcome name Rl ⟪a⟫ (Lc.memLog O leaves R env resets)
        (ℓc.memLog O leaves R env resets)
      rcases hrd : MemLog.read1 name Rl ⟪a⟫ (Lc.memLog O leaves R env resets)
          (ℓc.memLog O leaves R env resets) with f | ⟨ℓ', v⟩ <;> rw [hrd] at hs <;> dsimp only
      · right
        show ¬MemLog.Wf (Lc.memLog O leaves R env resets)
          ((ℓc.markRead ⟨1, hm⟩).memLog O leaves R env resets)
        rw [mem_markRead1]; exact hs
      · obtain ⟨rfl, rfl, hw⟩ := hs
        exact ⟨mem_forward Lc Rl a raw hraw, mem_markRead1 ℓc hm, rfl, hw⟩
    · exact absurd hm (by simp [Mem.iface_values_length])
  | extern e _ =>
    simp only [callValue, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl⟩ := h
    obtain ⟨v, hv⟩ := (hO : Leaf.ValueTotal O (extern e J)) m Rl ⟪a⟫
    have e1 : (Module.invoker .fjfj O name (extern e J).toModule).value m ⟪a⟫ Rl
        (ev[extern e J] Lc) (ev[extern e J] ℓc) = .ok (ev[extern e J] ℓc, v) := by
      simp only [toModule, Module.invoker, Module.externInvoker, hv]
    rw [e1]
    refine ⟨?_, rfl, rfl, Iff.rfl⟩
    rw [hraw]
    simp only [Leaf.value, hv]
  | childless body hb =>
    simp only [callValue] at h
    rcases hcc : compileClosed (body.values m) (.cons a .nil) .one with ⟨rv, okv⟩
    rw [hcc] at h
    simp only [Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl⟩ := h
    simp only [toModule, Module.invoker, Body.cycleValue]
    generalize hce : Body.cycleEval .fjfj _ Rl (ev[childless body hb] Lc) (body.values m)
      (Env.cons ⟪a⟫ Env.nil) (ev[childless body hb] ℓc) [] [] = res
    have hc := compileClosed_sim hcc hce
    rcases res with f | ⟨v, ℓ', α', β'⟩ <;> dsimp only at hc ⊢
    · exact .inl hc.2
    · rw [firstCalled_empty_scope]
      dsimp only
      exact ⟨hc.2.1, funext fun j => j.elim0, hc.2.2.mpr rfl, Iff.rfl⟩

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
  cases l with
  | reg r =>
    rcases m with ⟨_ | _ | k, hm⟩
    · simp only [callAction, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      have e : (Module.invoker .fjfj O name (reg r).toModule).action ⟨0, hm⟩ ⟪a⟫ Rl
          (ev[reg r] Lc) (ev[reg r] ℓc) =
            RegLog.write0 name ⟪a⟫ (Lc.regLog O leaves R env resets)
              (ℓc.regLog O leaves R env resets) := rfl
      rw [e]
      have hs := RegLog.write0_outcome name ⟪a⟫ (Lc.regLog O leaves R env resets)
        (ℓc.regLog O leaves R env resets)
      rcases hrd : RegLog.write0 name ⟪a⟫ (Lc.regLog O leaves R env resets)
          (ℓc.regLog O leaves R env resets) with f | ℓ' <;> rw [hrd] at hs <;> dsimp only
      · rcases hs with hs | hs
        · exact .inl fun hok => hs ((reg_ports_p0 ℓc).mp hok)
        · right
          show ¬RegLog.Wf (Lc.regLog O leaves R env resets)
            ((ℓc.markWrite ⟨0, hm⟩ a).regLog O leaves R env resets)
          rw [reg_markWrite0]; exact hs
      · obtain ⟨rfl, hc, hw⟩ := hs
        exact ⟨reg_markWrite0 ℓc hm a, (reg_ports_p0 ℓc).mpr hc, hw⟩
    · simp only [callAction, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      have e : (Module.invoker .fjfj O name (reg r).toModule).action ⟨1, hm⟩ ⟪a⟫ Rl
          (ev[reg r] Lc) (ev[reg r] ℓc) =
            RegLog.write1 name ⟪a⟫ (Lc.regLog O leaves R env resets)
              (ℓc.regLog O leaves R env resets) := rfl
      rw [e]
      have hs := RegLog.write1_outcome name ⟪a⟫ (Lc.regLog O leaves R env resets)
        (ℓc.regLog O leaves R env resets)
      rcases hrd : RegLog.write1 name ⟪a⟫ (Lc.regLog O leaves R env resets)
          (ℓc.regLog O leaves R env resets) with f | ℓ' <;> rw [hrd] at hs <;> dsimp only
      · rcases hs with hs | hs
        · exact .inl fun hok => hs ((reg_ports_p1 ℓc).mp hok)
        · right
          show ¬RegLog.Wf (Lc.regLog O leaves R env resets)
            ((ℓc.markWrite ⟨1, hm⟩ a).regLog O leaves R env resets)
          rw [reg_markWrite1]; exact hs
      · obtain ⟨rfl, hc, hw⟩ := hs
        exact ⟨reg_markWrite1 ℓc hm a, (reg_ports_p1 ℓc).mpr hc, hw⟩
    · exact absurd hm (by simp [Reg.iface_actions_length])
  | mem mm =>
    rcases m with ⟨_ | _ | k, hm⟩
    · simp only [callAction, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      have e : (Module.invoker .fjfj O name (mem mm).toModule).action ⟨0, hm⟩ ⟪a⟫ Rl
          (ev[mem mm] Lc) (ev[mem mm] ℓc) =
            MemLog.write0 name (mm.splitWrite ⟪a⟫) (Lc.memLog O leaves R env resets)
              (ℓc.memLog O leaves R env resets) := rfl
      rw [e]
      have hs := MemLog.write0_outcome name (mm.splitWrite ⟪a⟫) (Lc.memLog O leaves R env resets)
        (ℓc.memLog O leaves R env resets)
      rcases hrd : MemLog.write0 name (mm.splitWrite ⟪a⟫) (Lc.memLog O leaves R env resets)
          (ℓc.memLog O leaves R env resets) with f | ℓ' <;> rw [hrd] at hs <;> dsimp only
      · rcases hs with hs | hs
        · exact .inl fun hok => hs ((mem_ports_p0 ℓc).mp hok)
        · right
          show ¬MemLog.Wf (Lc.memLog O leaves R env resets)
            ((ℓc.markWrite ⟨0, hm⟩ a).memLog O leaves R env resets)
          rw [mem_markWrite0]; exact hs
      · obtain ⟨rfl, hc, hw⟩ := hs
        exact ⟨mem_markWrite0 ℓc hm a, (mem_ports_p0 ℓc).mpr hc, hw⟩
    · simp only [callAction, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      have e : (Module.invoker .fjfj O name (mem mm).toModule).action ⟨1, hm⟩ ⟪a⟫ Rl
          (ev[mem mm] Lc) (ev[mem mm] ℓc) =
            MemLog.write1 name (mm.splitWrite ⟪a⟫) (Lc.memLog O leaves R env resets)
              (ℓc.memLog O leaves R env resets) := rfl
      rw [e]
      have hs := MemLog.write1_outcome name (mm.splitWrite ⟪a⟫) (Lc.memLog O leaves R env resets)
        (ℓc.memLog O leaves R env resets)
      rcases hrd : MemLog.write1 name (mm.splitWrite ⟪a⟫) (Lc.memLog O leaves R env resets)
          (ℓc.memLog O leaves R env resets) with f | ℓ' <;> rw [hrd] at hs <;> dsimp only
      · rcases hs with hs | hs
        · exact .inl fun hok => hs ((mem_ports_p1 ℓc).mp hok)
        · right
          show ¬MemLog.Wf (Lc.memLog O leaves R env resets)
            ((ℓc.markWrite ⟨1, hm⟩ a).memLog O leaves R env resets)
          rw [mem_markWrite1]; exact hs
      · obtain ⟨rfl, hc, hw⟩ := hs
        exact ⟨mem_markWrite1 ℓc hm a, (mem_ports_p1 ℓc).mpr hc, hw⟩
    · exact absurd hm (by simp [Mem.iface_actions_length])
  | extern e _ =>
    simp only [callAction, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h
    simp only [toModule, Module.invoker, Module.externInvoker, ExternLog.append, Option.isSome_or]
    have hok : ⟪Circuit.andS (Circuit.notS (ℓc.wr m)) ready⟫ = 1#1 ↔
        ¬((ev[extern e J] ℓc) m).isSome = true ∧ (extern e J).ready O Rl m ⟪a⟫ = true := by
      rw [Circuit.eval_andS_eq_one, Circuit.eval_notS_eq_one, hready]
      exact and_congr_left' (not_congr (LeafLog.wrVal_isSome ℓc m).symm)
    have hev : ev[extern e J] (ℓc.markWrite m a) =
        updateAt (β := fun m => Option J.actions[m].arg.denote) (ev[extern e J] ℓc) m (some ⟪a⟫) :=
      LeafLog.wrVal_markWrite ℓc m a
    by_cases h1 : ((ev[extern e J] ℓc) m).isSome = true
    · simp only [h1, Bool.true_or, ↓reduceIte]
      exact .inl fun h' => (hok.mp h').1 h1
    · by_cases h2 : ((ev[extern e J] Lc) m).isSome = true
      · simp only [h2, Bool.or_true, ↓reduceIte]
        right
        simp only [hev]
        exact ExternLog.not_wf_update _ _ m ⟪a⟫ h2
      · simp only [h1, h2, Bool.or_false, Bool.false_eq_true, ↓reduceIte]
        rcases hact : (O.denot e J).action m Rl ⟪a⟫ with f | s' <;> dsimp only
        · exact .inl fun h' => by have := (hok.mp h').2; simp [Leaf.ready, hact] at this
        · refine ⟨hev, hok.mpr ⟨h1, by simp [Leaf.ready, hact]⟩, ?_⟩
          exact ExternLog.wf_update_iff _ _ m ⟪a⟫ (by simpa using h2)
  | childless body hb =>
    simp only [callAction, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h
    rcases hcc : compileClosed (body.actions m) (.cons a .nil) .one with ⟨rv, okv⟩
    simp only [toModule, Module.invoker, Body.cycleAction]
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
  cases l with
  | reg r =>
    rcases m with ⟨_ | _ | k, hm⟩
    · simp only [callValue, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl, rfl⟩ := h
      show RegLog.Rises (ℓc.regLog O leaves R env resets)
        ((ℓc.markRead ⟨0, hm⟩).regLog O leaves R env resets)
      rw [reg_markRead0]; simp [RegLog.Rises]
    · simp only [callValue, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl, rfl⟩ := h
      show RegLog.Rises (ℓc.regLog O leaves R env resets)
        ((ℓc.markRead ⟨1, hm⟩).regLog O leaves R env resets)
      rw [reg_markRead1]; simp [RegLog.Rises]
    · exact absurd hm (by simp [Reg.iface_values_length])
  | mem mm =>
    rcases m with ⟨_ | _ | k, hm⟩
    · simp only [callValue, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl, rfl⟩ := h
      show MemLog.Rises (ℓc.memLog O leaves R env resets)
        ((ℓc.markRead ⟨0, hm⟩).memLog O leaves R env resets)
      rw [mem_markRead0]; simp [MemLog.Rises]
    · simp only [callValue, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl, rfl⟩ := h
      show MemLog.Rises (ℓc.memLog O leaves R env resets)
        ((ℓc.markRead ⟨1, hm⟩).memLog O leaves R env resets)
      rw [mem_markRead1]; simp [MemLog.Rises]
    · exact absurd hm (by simp [Mem.iface_values_length])
  | extern e _ =>
    simp only [callValue, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl⟩ := h
    exact rises_refl _ _
  | childless body hb => trivial

theorem callAction_rises {J : Interface} (l : Leaf J) (ℓc : LeafLog S I J)
    (m : Fin J.actions.length) (a : Circuit S I J.actions[m].arg) (ready : Circuit S I .bool)
    {ℓc' : LeafLog S I J} {okc : Circuit S I .bool}
    (h : l.callAction ℓc m a ready = (ℓc', okc)) : l.Rises (ev[l] ℓc) (ev[l] ℓc') := by
  cases l with
  | reg r =>
    rcases m with ⟨_ | _ | k, hm⟩
    · simp only [callAction, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      show RegLog.Rises (ℓc.regLog O leaves R env resets)
        ((ℓc.markWrite ⟨0, hm⟩ a).regLog O leaves R env resets)
      rw [reg_markWrite0]; simp [RegLog.Rises]
    · simp only [callAction, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      show RegLog.Rises (ℓc.regLog O leaves R env resets)
        ((ℓc.markWrite ⟨1, hm⟩ a).regLog O leaves R env resets)
      rw [reg_markWrite1]; simp [RegLog.Rises]
    · exact absurd hm (by simp [Reg.iface_actions_length])
  | mem mm =>
    rcases m with ⟨_ | _ | k, hm⟩
    · simp only [callAction, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      show MemLog.Rises (ℓc.memLog O leaves R env resets)
        ((ℓc.markWrite ⟨0, hm⟩ a).memLog O leaves R env resets)
      rw [mem_markWrite0]; simp [MemLog.Rises]
    · simp only [callAction, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      show MemLog.Rises (ℓc.memLog O leaves R env resets)
        ((ℓc.markWrite ⟨1, hm⟩ a).memLog O leaves R env resets)
      rw [mem_markWrite1]; simp [MemLog.Rises]
    · exact absurd hm (by simp [Mem.iface_actions_length])
  | extern e _ =>
    simp only [callAction, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h
    simp only [Rises, ExternLog.Rises]
    intro k hk
    have := congrFun (LeafLog.wrVal_markWrite (O := O) (leaves := leaves) (R := R) (env := env)
      (resets := resets) ℓc m a) k
    show ((ℓc.markWrite m a).wrVal O leaves R env resets k).isSome = true
    rw [this]
    by_cases hkm : k = m
    · subst hkm; rw [updateAt_same]; rfl
    · rw [updateAt_ne _ _ hkm]; exact hk
  | childless body hb => trivial

end Leaf

end Calls

/-! ## Rules (Kôika's Figure 3) -/

section Rules

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}

set_option hygiene false in
local notation "⟪" c "⟫" => Circuit.eval O leaves R env resets c

set_option hygiene false in
local notation "ev[" l "]" => Leaf.evalLog O leaves R env resets l

set_option hygiene false in
local notation "evρ" => CEnv.eval O leaves R env resets

set_option hygiene false in
local notation "hw[" ℓ "]" => HwLog.eval O leaves R env resets ℓ

namespace HwLog

theorem rises_update (ℓ : Body.ChildLog (fun j => (leaves j).toModule)) (j : Fin S.length)
    (x : (leaves j).Log) (h : (leaves j).Rises (ℓ j) x) :
    HwLog.Rises leaves ℓ (updateAt ℓ j x) := by
  intro k
  by_cases hk : k = j
  · subst hk; rw [updateAt_same]; exact h
  · rw [updateAt_ne _ _ hk]; exact (leaves k).rises_refl _

theorem wf_update_iff (L ℓ : Body.ChildLog (fun j => (leaves j).toModule)) (j : Fin S.length)
    (x : (leaves j).Log) (h : (leaves j).Wf (L j) x ↔ (leaves j).Wf (L j) (ℓ j)) :
    HwLog.Wf leaves L (updateAt ℓ j x) ↔ HwLog.Wf leaves L ℓ := by
  constructor
  · intro hw k
    by_cases hk : k = j
    · subst hk; have := hw k; rw [updateAt_same] at this; exact h.mp this
    · have := hw k; rw [updateAt_ne _ _ hk] at this; exact this
  · intro hw k
    by_cases hk : k = j
    · subst hk; rw [updateAt_same]; exact h.mpr (hw k)
    · rw [updateAt_ne _ _ hk]; exact hw k

theorem not_wf_update (L ℓ : Body.ChildLog (fun j => (leaves j).toModule)) (j : Fin S.length)
    (x : (leaves j).Log) (h : ¬(leaves j).Wf (L j) x) : ¬HwLog.Wf leaves L (updateAt ℓ j x) := by
  intro hw
  have := hw j
  rw [updateAt_same] at this
  exact h this

end HwLog

/-- Along a rule, `ok` only falls and the log's flags only rise, whatever
the semantics does: Kôika's `rwset_circuit_le_compile_action_correct`. -/
theorem compileAction_mono (Lc : HwLog S I) :
    ∀ {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) (ρc : CEnv S I Γ) (ℓc : HwLog S I) (αc : Called S I)
      (okc : Circuit S I .bool) {retc : Circuit S I τ} {ℓc' : HwLog S I} {αc' : Called S I}
      {okc' : Circuit S I .bool},
      compileAction leaves Lc a ρc ℓc αc okc = (retc, ℓc', αc', okc') →
      (⟪okc'⟫ = 1#1 → ⟪okc⟫ = 1#1) ∧ HwLog.Rises leaves hw[ℓc] hw[ℓc'] := by
  intro Γ τ a
  induction a with
  | const v =>
    intro ρc ℓc αc okc retc ℓc' αc' okc' h
    simp only [compileAction, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl, rfl⟩ := h
    exact ⟨id, HwLog.rises_refl _⟩
  | var x =>
    intro ρc ℓc αc okc retc ℓc' αc' okc' h
    simp only [compileAction, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl, rfl⟩ := h
    exact ⟨id, HwLog.rises_refl _⟩
  | abort =>
    intro ρc ℓc αc okc retc ℓc' αc' okc' h
    simp only [compileAction, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl, rfl⟩ := h
    exact ⟨fun h => absurd h Circuit.eval_zero_ne_one, HwLog.rises_refl _⟩
  | let_ x e body ihe ihb =>
    intro ρc ℓc αc okc retc ℓc' αc' okc' h
    simp only [compileAction] at h
    rcases he : compileAction leaves Lc e ρc ℓc αc okc with ⟨v1, ℓ1, α1, ok1⟩
    rw [he] at h
    have h1 := ihe ρc ℓc αc okc he
    have h2 := ihb (.cons v1 ρc) ℓ1 α1 ok1 h
    exact ⟨h1.1 ∘ h2.1, HwLog.rises_trans h1.2 h2.2⟩
  | seq a b iha ihb =>
    intro ρc ℓc αc okc retc ℓc' αc' okc' h
    simp only [compileAction] at h
    rcases he : compileAction leaves Lc a ρc ℓc αc okc with ⟨v1, ℓ1, α1, ok1⟩
    rw [he] at h
    have h1 := iha ρc ℓc αc okc he
    have h2 := ihb ρc ℓ1 α1 ok1 h
    exact ⟨h1.1 ∘ h2.1, HwLog.rises_trans h1.2 h2.2⟩
  | ite c t e ihc iht ihe =>
    intro ρc ℓc αc okc retc ℓc' αc' okc' h
    simp only [compileAction] at h
    rcases hc : compileAction leaves Lc c ρc ℓc αc okc with ⟨v1, ℓ1, α1, ok1⟩
    rw [hc] at h
    rcases ht : compileAction leaves Lc t ρc ℓ1 α1 ok1 with ⟨tv, tℓ, tα, tok⟩
    rcases hte : compileAction leaves Lc e ρc ℓ1 α1 ok1 with ⟨ev, eℓ, eα, eok⟩
    rw [ht, hte] at h
    simp only [Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl, rfl⟩ := h
    have h1 := ihc ρc ℓc αc okc hc
    have h2 := iht ρc ℓ1 α1 ok1 ht
    have h3 := ihe ρc ℓ1 α1 ok1 hte
    rw [Circuit.eval_muxB_eq_one, HwLog.eval_mux]
    by_cases hv : ⟪v1⟫ = 1#1
    · simp only [hv, ↓reduceIte]
      exact ⟨h1.1 ∘ h2.1, HwLog.rises_trans h1.2 h2.2⟩
    · simp only [hv, ↓reduceIte]
      exact ⟨h1.1 ∘ h3.1, HwLog.rises_trans h1.2 h3.2⟩
  | unop op a iha =>
    intro ρc ℓc αc okc retc ℓc' αc' okc' h
    simp only [compileAction] at h
    rcases he : compileAction leaves Lc a ρc ℓc αc okc with ⟨v1, ℓ1, α1, ok1⟩
    rw [he] at h
    simp only [Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl, rfl⟩ := h
    exact iha ρc ℓc αc okc he
  | binop op a b iha ihb =>
    intro ρc ℓc αc okc retc ℓc' αc' okc' h
    simp only [compileAction] at h
    rcases he : compileAction leaves Lc a ρc ℓc αc okc with ⟨v1, ℓ1, α1, ok1⟩
    rw [he] at h
    rcases hb : compileAction leaves Lc b ρc ℓ1 α1 ok1 with ⟨v2, ℓ2, α2, ok2⟩
    rw [hb] at h
    simp only [Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl, rfl⟩ := h
    have h1 := iha ρc ℓc αc okc he
    have h2 := ihb ρc ℓ1 α1 ok1 hb
    exact ⟨h1.1 ∘ h2.1, HwLog.rises_trans h1.2 h2.2⟩
  | callValue j m arg iha =>
    intro ρc ℓc αc okc retc ℓc' αc' okc' h
    simp only [compileAction] at h
    rcases he : compileAction leaves Lc arg ρc ℓc αc okc with ⟨a1, ℓ1, α1, ok1⟩
    rw [he] at h
    rcases hcv : (leaves j).callValue (Lc j) (ℓ1 j) m a1 (.leafValue j m a1) with ⟨r, ℓj, okj⟩
    rw [hcv] at h
    simp only [Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl, rfl⟩ := h
    have h1 := iha ρc ℓc αc okc he
    refine ⟨fun h' => h1.1 ((Circuit.eval_andS_eq_one _ _).mp h').1, ?_⟩
    rw [HwLog.eval_set]
    exact HwLog.rises_trans h1.2 (HwLog.rises_update _ j _ (Leaf.callValue_rises _ _ _ _ _ _ hcv))
  | callAction j m arg iha =>
    intro ρc ℓc αc okc retc ℓc' αc' okc' h
    simp only [compileAction] at h
    rcases he : compileAction leaves Lc arg ρc ℓc αc okc with ⟨a1, ℓ1, α1, ok1⟩
    rw [he] at h
    rcases hca : (leaves j).callAction (ℓ1 j) m a1 (.leafReady j m a1) with ⟨ℓj, okj⟩
    rw [hca] at h
    simp only [Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl, rfl⟩ := h
    have h1 := iha ρc ℓc αc okc he
    refine ⟨fun h' => h1.1 ?_, ?_⟩
    · simp only [Circuit.eval_andS_eq_one] at h'
      exact h'.1.1
    · rw [HwLog.eval_set]
      exact HwLog.rises_trans h1.2 (HwLog.rises_update _ j _ (Leaf.callAction_rises _ _ _ _ _ hca))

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
  intro Γ τ a
  induction a with
  | const v =>
    intro ρc ℓc αc okc α β retc ℓc' αc' okc' hα h
    simp only [compileAction, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl, rfl⟩ := h
    exact ⟨rfl, rfl, hα, Iff.rfl, Iff.rfl⟩
  | var x =>
    intro ρc ℓc αc okc α β retc ℓc' αc' okc' hα h
    simp only [compileAction, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl, rfl⟩ := h
    exact ⟨(CEnv.eval_lookup ρc x).symm, rfl, hα, Iff.rfl, Iff.rfl⟩
  | abort =>
    intro ρc ℓc αc okc α β retc ℓc' αc' okc' hα h
    simp only [compileAction, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl, rfl⟩ := h
    exact .inl Circuit.eval_zero_ne_one
  | let_ x e body ihe ihb =>
    intro ρc ℓc αc okc α β retc ℓc' αc' okc' hα h
    simp only [compileAction] at h
    rcases he : compileAction leaves Lc e ρc ℓc αc okc with ⟨v1, ℓ1, α1, ok1⟩
    rw [he] at h
    have IHe := ihe ρc ℓc αc okc α β hα he
    simp only [Body.cycleEval]
    rcases hse : Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
        R hw[Lc] e (evρ ρc) hw[ℓc] α β with f | ⟨v, ℓs, αs, βs⟩ <;>
      rw [hse] at IHe <;> dsimp only
    · have hm := compileAction_mono (O := O) (R := R) (env := env) (resets := resets) Lc body (.cons v1 ρc) ℓ1 α1 ok1 h
      rcases IHe with h1 | h1
      · exact .inl fun h' => h1 (hm.1 h')
      · exact .inr fun h' => h1 (HwLog.wf_of_rises hm.2 h')
    · obtain ⟨hv, hℓ, hα1, hok, hw⟩ := IHe
      have IHb := ihb (.cons v1 ρc) ℓ1 α1 ok1 αs βs hα1 h
      have hρ : evρ (CEnv.cons (b := (x, _)) v1 ρc) = Env.cons (b := (x, _)) v (evρ ρc) := by
        simp [CEnv.eval, hv]
      rw [hρ, hℓ] at IHb
      rcases hsb : Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
          R hw[Lc] body (.cons v (evρ ρc)) ℓs αs βs with f | ⟨w, ℓ2, α2, β2⟩ <;>
        rw [hsb] at IHb <;> dsimp only
      · exact IHb
      · obtain ⟨h1, h2, h3, h4, h5⟩ := IHb
        exact ⟨h1, h2, h3, h4.trans hok, h5.trans hw⟩
  | seq a b iha ihb =>
    intro ρc ℓc αc okc α β retc ℓc' αc' okc' hα h
    simp only [compileAction] at h
    rcases he : compileAction leaves Lc a ρc ℓc αc okc with ⟨v1, ℓ1, α1, ok1⟩
    rw [he] at h
    have IHa := iha ρc ℓc αc okc α β hα he
    simp only [Body.cycleEval]
    rcases hse : Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
        R hw[Lc] a (evρ ρc) hw[ℓc] α β with f | ⟨v, ℓs, αs, βs⟩ <;>
      rw [hse] at IHa <;> dsimp only
    · have hm := compileAction_mono (O := O) (R := R) (env := env) (resets := resets) Lc b ρc ℓ1 α1 ok1 h
      rcases IHa with h1 | h1
      · exact .inl fun h' => h1 (hm.1 h')
      · exact .inr fun h' => h1 (HwLog.wf_of_rises hm.2 h')
    · obtain ⟨-, hℓ, hα1, hok, hw⟩ := IHa
      have IHb := ihb ρc ℓ1 α1 ok1 αs βs hα1 h
      rw [hℓ] at IHb
      rcases hsb : Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
          R hw[Lc] b (evρ ρc) ℓs αs βs with f | ⟨w, ℓ2, α2, β2⟩ <;>
        rw [hsb] at IHb <;> dsimp only
      · exact IHb
      · obtain ⟨h1, h2, h3, h4, h5⟩ := IHb
        exact ⟨h1, h2, h3, h4.trans hok, h5.trans hw⟩
  | ite c t e ihc iht ihe =>
    intro ρc ℓc αc okc α β retc ℓc' αc' okc' hα h
    simp only [compileAction] at h
    rcases hc : compileAction leaves Lc c ρc ℓc αc okc with ⟨v1, ℓ1, α1, ok1⟩
    rw [hc] at h
    rcases ht : compileAction leaves Lc t ρc ℓ1 α1 ok1 with ⟨tv, tℓ, tα, tok⟩
    rcases hte : compileAction leaves Lc e ρc ℓ1 α1 ok1 with ⟨ev, eℓ, eα, eok⟩
    rw [ht, hte] at h
    simp only [Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl, rfl⟩ := h
    have IHc := ihc ρc ℓc αc okc α β hα hc
    have hmt := compileAction_mono (O := O) (R := R) (env := env) (resets := resets) Lc t ρc ℓ1 α1 ok1 ht
    have hme := compileAction_mono (O := O) (R := R) (env := env) (resets := resets) Lc e ρc ℓ1 α1 ok1 hte
    simp only [Body.cycleEval]
    rw [Circuit.eval_muxB_eq_one, HwLog.eval_mux]
    rcases hse : Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
        R hw[Lc] c (evρ ρc) hw[ℓc] α β with f | ⟨w, ℓs, αs, βs⟩ <;>
      rw [hse] at IHc <;> dsimp only
    · by_cases hv : ⟪v1⟫ = 1#1
      · simp only [hv, ↓reduceIte]
        rcases IHc with h1 | h1
        · exact .inl fun h' => h1 (hmt.1 h')
        · exact .inr fun h' => h1 (HwLog.wf_of_rises hmt.2 h')
      · simp only [hv, ↓reduceIte]
        rcases IHc with h1 | h1
        · exact .inl fun h' => h1 (hme.1 h')
        · exact .inr fun h' => h1 (HwLog.wf_of_rises hme.2 h')
    · obtain ⟨hv, hℓ, hα1, hok, hw⟩ := IHc
      by_cases hw1 : w = 1#1
      · have hv1 : ⟪v1⟫ = 1#1 := hv.trans hw1
        simp only [hw1, hv1, ↓reduceIte]
        have IHt := iht ρc ℓ1 α1 ok1 αs βs hα1 ht
        rw [hℓ] at IHt
        rcases hst : Body.cycleEval .fjfj
            (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
            R hw[Lc] t (evρ ρc) ℓs αs βs with f | ⟨u, ℓ2, α2, β2⟩ <;>
          rw [hst] at IHt <;> dsimp only
        · exact IHt
        · obtain ⟨h1, h2, h3, h4, h5⟩ := IHt
          refine ⟨?_, h2, fun j => ?_, h4.trans hok, h5.trans hw⟩
          · rw [Circuit.eval_muxS', hv1]; exact h1
          · rw [Table.get_ofFn, Circuit.eval_muxB_eq_one, hv1]; exact h3 j
      · have hv1 : ¬⟪v1⟫ = 1#1 := fun h' => hw1 (hv.symm.trans h')
        simp only [hw1, hv1, ↓reduceIte]
        have IHe := ihe ρc ℓ1 α1 ok1 αs βs hα1 hte
        rw [hℓ] at IHe
        rcases hst : Body.cycleEval .fjfj
            (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
            R hw[Lc] e (evρ ρc) ℓs αs βs with f | ⟨u, ℓ2, α2, β2⟩ <;>
          rw [hst] at IHe <;> dsimp only
        · exact IHe
        · obtain ⟨h1, h2, h3, h4, h5⟩ := IHe
          refine ⟨?_, h2, fun j => ?_, h4.trans hok, h5.trans hw⟩
          · rw [Circuit.eval_muxS']; simp only [hv1, ↓reduceIte]; exact h1
          · rw [Table.get_ofFn, Circuit.eval_muxB_eq_one]; simp only [hv1, ↓reduceIte]
            exact h3 j
  | unop op a iha =>
    intro ρc ℓc αc okc α β retc ℓc' αc' okc' hα h
    simp only [compileAction] at h
    rcases he : compileAction leaves Lc a ρc ℓc αc okc with ⟨v1, ℓ1, α1, ok1⟩
    rw [he] at h
    simp only [Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl, rfl⟩ := h
    have IHa := iha ρc ℓc αc okc α β hα he
    simp only [Body.cycleEval]
    rcases hse : Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
        R hw[Lc] a (evρ ρc) hw[ℓc] α β with f | ⟨v, ℓs, αs, βs⟩ <;>
      rw [hse] at IHa <;> dsimp only
    · exact IHa
    · obtain ⟨h1, h2, h3, h4, h5⟩ := IHa
      exact ⟨by simp [Circuit.eval, h1], h2, h3, h4, h5⟩
  | binop op a b iha ihb =>
    intro ρc ℓc αc okc α β retc ℓc' αc' okc' hα h
    simp only [compileAction] at h
    rcases he : compileAction leaves Lc a ρc ℓc αc okc with ⟨v1, ℓ1, α1, ok1⟩
    rw [he] at h
    rcases hb : compileAction leaves Lc b ρc ℓ1 α1 ok1 with ⟨v2, ℓ2, α2, ok2⟩
    rw [hb] at h
    simp only [Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl, rfl⟩ := h
    have IHa := iha ρc ℓc αc okc α β hα he
    simp only [Body.cycleEval]
    rcases hse : Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
        R hw[Lc] a (evρ ρc) hw[ℓc] α β with f | ⟨v, ℓs, αs, βs⟩ <;>
      rw [hse] at IHa <;> dsimp only
    · have hm := compileAction_mono (O := O) (R := R) (env := env) (resets := resets) Lc b ρc ℓ1 α1 ok1 hb
      rcases IHa with h1 | h1
      · exact .inl fun h' => h1 (hm.1 h')
      · exact .inr fun h' => h1 (HwLog.wf_of_rises hm.2 h')
    · obtain ⟨hv, hℓ, hα1, hok, hw⟩ := IHa
      have IHb := ihb ρc ℓ1 α1 ok1 αs βs hα1 hb
      rw [hℓ] at IHb
      rcases hsb : Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
          R hw[Lc] b (evρ ρc) ℓs αs βs with f | ⟨w, ℓt, αt, βt⟩ <;>
        rw [hsb] at IHb <;> dsimp only
      · exact IHb
      · obtain ⟨h1, h2, h3, h4, h5⟩ := IHb
        exact ⟨by simp [Circuit.eval, hv, h1], h2, h3, h4.trans hok, h5.trans hw⟩
  | callValue j m arg iha =>
    intro ρc ℓc αc okc α β retc ℓc' αc' okc' hα h
    simp only [compileAction] at h
    rcases he : compileAction leaves Lc arg ρc ℓc αc okc with ⟨a1, ℓ1, α1, ok1⟩
    rw [he] at h
    rcases hcv : (leaves j).callValue (Lc j) (ℓ1 j) m a1 (.leafValue j m a1) with ⟨r, ℓj, okj⟩
    rw [hcv] at h
    simp only [Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl, rfl⟩ := h
    have IHa := iha ρc ℓc αc okc α β hα he
    have hrise : HwLog.Rises leaves hw[ℓ1] hw[ℓ1.set j ℓj] := by
      rw [HwLog.eval_set]
      exact HwLog.rises_update _ j _ (Leaf.callValue_rises _ _ _ _ _ _ hcv)
    simp only [Body.cycleEval]
    rcases hse : Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
        R hw[Lc] arg (evρ ρc) hw[ℓc] α β with f | ⟨v, ℓs, αs, βs⟩ <;>
      rw [hse] at IHa <;> dsimp only
    · rcases IHa with h1 | h1
      · exact .inl fun h' => h1 ((Circuit.eval_andS_eq_one _ _).mp h').1
      · exact .inr fun h' => h1 (HwLog.wf_of_rises hrise h')
    · obtain ⟨hv, hℓ, hα1, hok, hw⟩ := IHa
      subst hv hℓ
      simp only [reduceCtorEq, false_and, ↓reduceIte]
      have hl := Leaf.callValue_correct (R := R) (env := env) (resets := resets) S[j].1
        (leaves j) (hO j) (R j) (Lc j) (ℓ1 j) m a1 (.leafValue j m a1) rfl hcv
      rcases hsv : (Module.invoker .fjfj O S[j].1 (leaves j).toModule).value m ⟪a1⟫ (R j)
          (ev[leaves j] (Lc j)) (ev[leaves j] (ℓ1 j)) with f | ⟨ℓj', r'⟩
      · have hsv' : (Module.invoker .fjfj O S[j].1 (leaves j).toModule).value m ⟪a1⟫ (R j)
            (hw[Lc] j) (hw[ℓ1] j) = .error f := hsv
        rw [hsv] at hl
        simp only [hsv']
        rcases hl with h1 | h1
        · exact .inl fun h' => h1 ((Circuit.eval_andS_eq_one _ _).mp h').2
        · right
          rw [HwLog.eval_set]
          exact HwLog.not_wf_update _ _ j _ h1
      · have hsv' : (Module.invoker .fjfj O S[j].1 (leaves j).toModule).value m ⟪a1⟫ (R j)
            (hw[Lc] j) (hw[ℓ1] j) = .ok (ℓj', r') := hsv
        rw [hsv] at hl
        simp only [hsv']
        obtain ⟨h1, h2, h3, h4⟩ := hl
        refine ⟨h1, ?_, hα1, ?_, ?_⟩
        · rw [HwLog.eval_set, h2]
        · rw [Circuit.eval_andS_eq_one]
          exact ⟨fun h' => hok.mp h'.1, fun h' => ⟨hok.mpr h', h3⟩⟩
        · exact (HwLog.wf_update_iff _ _ j _ h4).trans hw
  | callAction j m arg iha =>
    intro ρc ℓc αc okc α β retc ℓc' αc' okc' hα h
    simp only [compileAction] at h
    rcases he : compileAction leaves Lc arg ρc ℓc αc okc with ⟨a1, ℓ1, α1, ok1⟩
    rw [he] at h
    rcases hca : (leaves j).callAction (ℓ1 j) m a1 (.leafReady j m a1) with ⟨ℓj, okj⟩
    rw [hca] at h
    simp only [Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl, rfl⟩ := h
    have IHa := iha ρc ℓc αc okc α β hα he
    have hrise : HwLog.Rises leaves hw[ℓ1] hw[ℓ1.set j ℓj] := by
      rw [HwLog.eval_set]
      exact HwLog.rises_update _ j _ (Leaf.callAction_rises _ _ _ _ _ hca)
    simp only [Body.cycleEval]
    rcases hse : Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
        R hw[Lc] arg (evρ ρc) hw[ℓc] α β with f | ⟨v, ℓs, αs, βs⟩ <;>
      rw [hse] at IHa <;> dsimp only
    · rcases IHa with h1 | h1
      · exact .inl fun h' => h1 (by simp only [Circuit.eval_andS_eq_one] at h'; exact h'.1.1)
      · exact .inr fun h' => h1 (HwLog.wf_of_rises hrise h')
    · obtain ⟨hv, hℓ, hα1, hok, hw⟩ := IHa
      subst hv hℓ
      by_cases hj : j ∈ αs
      · simp only [hj, ↓reduceIte]
        refine .inl fun h' => ?_
        simp only [Circuit.eval_andS_eq_one, Circuit.eval_notS_eq_one] at h'
        exact h'.1.2 ((hα1 j).mpr hj)
      · simp only [hj, ↓reduceIte]
        have hl := Leaf.callAction_correct (R := R) (env := env) (resets := resets) S[j].1
          (leaves j) (R j) (Lc j) (ℓ1 j) m a1 (.leafReady j m a1)
          (Circuit.eval_leafReady_eq_one j m a1) hca
        rcases hsa : (Module.invoker .fjfj O S[j].1 (leaves j).toModule).action m ⟪a1⟫ (R j)
            (ev[leaves j] (Lc j)) (ev[leaves j] (ℓ1 j)) with f | ℓj'
        · have hsa' : (Module.invoker .fjfj O S[j].1 (leaves j).toModule).action m ⟪a1⟫ (R j)
              (hw[Lc] j) (hw[ℓ1] j) = .error f := hsa
          rw [hsa] at hl
          simp only [hsa']
          rcases hl with h1 | h1
          · exact .inl fun h' => h1 ((Circuit.eval_andS_eq_one _ _).mp h').2
          · right
            rw [HwLog.eval_set]
            exact HwLog.not_wf_update _ _ j _ h1
        · have hsa' : (Module.invoker .fjfj O S[j].1 (leaves j).toModule).action m ⟪a1⟫ (R j)
              (hw[Lc] j) (hw[ℓ1] j) = .ok ℓj' := hsa
          rw [hsa] at hl
          simp only [hsa']
          obtain ⟨h2, h3, h4⟩ := hl
          refine ⟨rfl, ?_, fun k => ?_, ?_, ?_⟩
          · rw [HwLog.eval_set, h2]
          · rw [Table.get_set_const]
            by_cases hk : k = j
            · subst hk; simp
            · simp [hk, hα1 k]
          · simp only [Circuit.eval_andS_eq_one, Circuit.eval_notS_eq_one]
            exact ⟨fun h' => hok.mp h'.1.1,
              fun h' => ⟨⟨hok.mpr h', fun h'' => hj ((hα1 j).mp h'')⟩, h3⟩⟩
          · exact (HwLog.wf_update_iff _ _ j _ h4).trans hw

end Rules

/-! ## The scheduler (Kôika §6.3) -/

theorem splitFired_append (fs : List (String × Bool)) (n : String) (b : Bool) :
    splitFired (fs ++ [(n, b)]) =
      if b then ((splitFired fs).1 ++ [n], (splitFired fs).2)
      else ((splitFired fs).1, (splitFired fs).2 ++ [n]) := by
  cases b <;> simp [splitFired]

theorem updateAt_self_eq {n : Nat} {β : Fin n → Sort _} (f : (k : Fin n) → β k) (j : Fin n) :
    updateAt f j (f j) = f := by
  funext k
  by_cases h : k = j
  · subst h; simp
  · simp [updateAt_ne _ _ h]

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
local notation "⟪" c "⟫" => Circuit.eval O leaves R env resets c

set_option hygiene false in
local notation "hw[" ℓ "]" => HwLog.eval O leaves R env resets ℓ

/-- The empty table of α: nothing called. -/
theorem eval_called_empty {I : Interface} {env : TickEnv I} (j : Fin S.length) :
    ⟪(Table.ofFn fun _ => Circuit.zero : Called S I) j⟫ = 1#1 ↔ j ∈ ([] : List (Fin S.length)) := by
  simp

/-- One item of the schedule: the scheduler's state after it is related to
the cycle semantics' after it (`CompileSchedRel`), given that it was before.
`sub` is what running a leaf's schedule does, which is nothing. -/
theorem compileItem_correct (hO : ∀ j, (leaves j).ValueTotal O) (body : Body S) {env : TickEnv body.iface}
    (sub : (j : Fin S.length) → (leaves j).State O → (leaves j).Log → (leaves j).Log × Fired)
    (hsub : ∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty))
    (item : SchedItem S body.iface body.rules.length) (st : SchedState S body.iface)
    (acc : Body.ChildLog (fun j => (leaves j).toModule) × TickOut body.iface × Fired)
    (h : CompileSchedRel O leaves R env resets st acc) :
    CompileSchedRel O leaves R env resets (compileItem body leaves item st)
      (body.runItem .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub
        (some env) [] R item acc) := by
  obtain ⟨L, out, fired⟩ := acc
  obtain ⟨hL, hv, ha, hf⟩ := h
  dsimp only at hL hv ha hf
  cases item with
  | rule i =>
    simp only [compileItem]
    rcases hc : compileAction leaves st.log body.rules[i].body .nil HwLog.empty
        (.ofFn fun _ => .zero) .one with ⟨retc, ℓc, αc, okc⟩
    have hcorr := compileAction_correct (R := R) (env := env) (resets := resets) hO st.log
      body.rules[i].body .nil HwLog.empty (.ofFn fun _ => .zero) .one [] [] eval_called_empty hc
    rw [HwLog.eval_empty, hL] at hcorr
    simp only [CEnv.eval] at hcorr
    simp only [Body.runItem, List.nil_append, String.intercalate_singleton]
    have hwf := HwLog.eval_wf (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
      st.log ℓc
    rw [hL] at hwf
    rcases hse : Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
        R L body.rules[i].body .nil Body.ChildLog.empty [] [] with f | ⟨v, ℓ', α', β'⟩ <;>
      rw [hse] at hcorr <;> dsimp only at hcorr ⊢
    · have hfire : ¬⟪Circuit.andS okc (HwLog.wf leaves st.log ℓc)⟫ = 1#1 := by
        rw [Circuit.eval_andS_eq_one, hwf]
        rintro ⟨h1, h2⟩
        rcases hcorr with h | h
        · exact h h1
        · exact h h2
      refine ⟨?_, hv, ha, ?_⟩
      · rw [HwLog.eval_mux]; simp only [hfire, ↓reduceIte]; exact hL
      · simp only [SchedState.obsFired, List.map_append, List.map_cons, List.map_nil] at hf ⊢
        rw [splitFired_append, hf]
        simp [hfire, Fired.fail]
    · obtain ⟨-, hℓ, -, hok, hw⟩ := hcorr
      have hfire : ⟪Circuit.andS okc (HwLog.wf leaves st.log ℓc)⟫ = 1#1 := by
        rw [Circuit.eval_andS_eq_one, hwf]
        exact ⟨hok.mpr rfl, by rw [hℓ]; exact hw.mpr (HwLog.wf_empty _)⟩
      refine ⟨?_, hv, ha, ?_⟩
      · rw [HwLog.eval_mux]; simp only [hfire, ↓reduceIte]
        rw [HwLog.eval_merge, hL, hℓ]
      · simp only [SchedState.obsFired, List.map_append, List.map_cons, List.map_nil] at hf ⊢
        rw [splitFired_append, hf]
        simp [hfire, Fired.fire]
  | inst j =>
    simp only [compileItem, Body.runItem, hsub, updateAt_self_eq, fired_append_empty]
    exact ⟨hL, hv, ha, hf⟩
  | value m =>
    simp only [compileItem]
    rcases hc : compileAction leaves st.log (body.values m) (.cons (.inputArg m) .nil) HwLog.empty
        (.ofFn fun _ => .zero) .one with ⟨retc, ℓc, αc, okc⟩
    have hcorr := compileAction_correct (R := R) (env := env) (resets := resets) hO st.log
      (body.values m) (.cons (.inputArg m) .nil) HwLog.empty (.ofFn fun _ => .zero) .one [] []
      eval_called_empty hc
    rw [HwLog.eval_empty, hL] at hcorr
    simp only [Body.runItem, Body.cycleValue]
    have hwf := HwLog.eval_wf (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
      st.log ℓc
    rw [hL] at hwf
    simp only [CEnv.eval, Circuit.eval] at hcorr
    rcases hse : Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
        R L (body.values m) (.cons (env.values m) .nil) Body.ChildLog.empty [] [] with
      f | ⟨v, ℓ', α', β'⟩ <;> rw [hse] at hcorr <;> dsimp only at hcorr ⊢
    · have hok : ¬⟪Circuit.andS (Circuit.andS okc (HwLog.wf leaves st.log ℓc))
          (Circuit.allS (List.finRange S.length) fun j => Circuit.notS (αc j))⟫ = 1#1 := by
        rw [Circuit.eval_andS_eq_one, Circuit.eval_andS_eq_one, hwf]
        rintro ⟨⟨h1, h2⟩, -⟩
        rcases hcorr with h | h
        · exact h h1
        · exact h h2
      refine ⟨?_, fun m' => ?_, ha, hf⟩
      · rw [HwLog.eval_mux]; simp only [hok, ↓reduceIte]; exact hL
      · by_cases hm : m' = m
        · subst hm
          (simp [SchedState.obsValue, hok]) <;> rfl
        · simp only [SchedState.obsValue] at hv ⊢
          rw [updateAt_ne _ _ hm, updateAt_ne _ _ hm]
          exact hv m'
    · obtain ⟨hret, hℓ, hα', hok, hw⟩ := hcorr
      have hα0 : ⟪Circuit.allS (List.finRange S.length) fun j => Circuit.notS (αc j)⟫ = 1#1 ↔
          Body.firstCalled α' = none := by
        rw [Circuit.eval_allS_eq_one, Body.firstCalled_eq_none_iff]
        simp [hα']
      by_cases hfc : Body.firstCalled α' = none
      · have hok' : ⟪Circuit.andS (Circuit.andS okc (HwLog.wf leaves st.log ℓc))
            (Circuit.allS (List.finRange S.length) fun j => Circuit.notS (αc j))⟫ = 1#1 := by
          rw [Circuit.eval_andS_eq_one, Circuit.eval_andS_eq_one, hwf, hα0]
          exact ⟨⟨hok.mpr (by simp), by rw [hℓ]; exact hw.mpr (HwLog.wf_empty _)⟩, hfc⟩
        simp only [hfc]
        refine ⟨?_, fun m' => ?_, ha, hf⟩
        · rw [HwLog.eval_mux]; simp only [hok', ↓reduceIte]
          rw [HwLog.eval_merge, hL, hℓ]
        · by_cases hm : m' = m
          · subst hm
            (simp [SchedState.obsValue, hok', hret]) <;> rfl
          · simp only [SchedState.obsValue] at hv ⊢
            rw [updateAt_ne _ _ hm, updateAt_ne _ _ hm]
            exact hv m'
      · have hok' : ¬⟪Circuit.andS (Circuit.andS okc (HwLog.wf leaves st.log ℓc))
            (Circuit.allS (List.finRange S.length) fun j => Circuit.notS (αc j))⟫ = 1#1 := by
          rw [Circuit.eval_andS_eq_one, hα0]
          exact fun h' => hfc h'.2
        obtain ⟨j, hj⟩ := Option.ne_none_iff_exists'.mp hfc
        simp only [hj]
        refine ⟨?_, fun m' => ?_, ha, hf⟩
        · rw [HwLog.eval_mux]; simp only [hok', ↓reduceIte]; exact hL
        · by_cases hm : m' = m
          · subst hm
            (simp [SchedState.obsValue, hok']) <;> rfl
          · simp only [SchedState.obsValue] at hv ⊢
            rw [updateAt_ne _ _ hm, updateAt_ne _ _ hm]
            exact hv m'
  | action m =>
    simp only [compileItem]
    rcases hc : compileAction leaves st.log (body.actions m) (.cons (.inputActArg m) .nil)
        HwLog.empty (.ofFn fun _ => .zero) .one with ⟨retc, ℓc, αc, okc⟩
    simp only [Body.runItem]
    have hwf := HwLog.eval_wf (O := O) (leaves := leaves) (R := R) (env := env) (resets := resets)
      st.log ℓc
    rw [hL] at hwf
    rcases hea : env.actions m with _ | v
    · -- Not called: nothing changes, and the output stays unobserved.
      have hen : ¬⟪(Circuit.inputEn m : Circuit S body.iface .bool)⟫ = 1#1 := by
        rw [Circuit.eval_inputEn_eq_one, hea]; simp
      refine ⟨?_, hv, fun m' => ?_, hf⟩
      · rw [HwLog.eval_mux]; simp only [Circuit.eval_andS_eq_one, hen, false_and, ↓reduceIte]
        exact hL
      · by_cases hm : m' = m
        · subst hm
          have := ha m'
          simp only [SchedState.obsAction, hea] at this ⊢
          simp [updateAt_same, ← this]
        · simp only [SchedState.obsAction] at ha ⊢
          rw [updateAt_ne _ _ hm]
          exact ha m'
    · have hcorr := compileAction_correct (R := R) (env := env) (resets := resets) hO st.log
        (body.actions m) (.cons (.inputActArg m) .nil) HwLog.empty (.ofFn fun _ => .zero) .one [] []
        eval_called_empty hc
      rw [HwLog.eval_empty, hL] at hcorr
      simp only [CEnv.eval, Circuit.eval, hea, Option.getD_some] at hcorr
      have hen : ⟪(Circuit.inputEn m : Circuit S body.iface .bool)⟫ = 1#1 := by
        rw [Circuit.eval_inputEn_eq_one, hea]; rfl
      simp only [Body.cycleAction]
      rcases hse : Body.cycleEval .fjfj
          (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
          R L (body.actions m) (.cons v .nil) Body.ChildLog.empty [] [] with
        f | ⟨u, ℓ', α', β'⟩ <;> rw [hse] at hcorr <;> dsimp only at hcorr ⊢
      · have hok : ¬⟪Circuit.andS okc (HwLog.wf leaves st.log ℓc)⟫ = 1#1 := by
          rw [Circuit.eval_andS_eq_one, hwf]
          rintro ⟨h1, h2⟩
          rcases hcorr with h | h
          · exact h h1
          · exact h h2
        refine ⟨?_, hv, fun m' => ?_, hf⟩
        · rw [HwLog.eval_mux]; simp only [Circuit.eval_andS_eq_one] at hok ⊢
          simp only [hok, and_false, ↓reduceIte]
          exact hL
        · by_cases hm : m' = m
          · subst hm
            (simp [SchedState.obsAction, hok, hea]) <;> rfl
          · simp only [SchedState.obsAction] at ha ⊢
            rw [updateAt_ne _ _ hm, updateAt_ne _ _ hm]
            exact ha m'
      · obtain ⟨-, hℓ, -, hok, hw⟩ := hcorr
        have hok' : ⟪Circuit.andS okc (HwLog.wf leaves st.log ℓc)⟫ = 1#1 := by
          rw [Circuit.eval_andS_eq_one, hwf]
          exact ⟨hok.mpr (by simp), by rw [hℓ]; exact hw.mpr (HwLog.wf_empty _)⟩
        refine ⟨?_, hv, fun m' => ?_, hf⟩
        · rw [HwLog.eval_mux]; simp only [Circuit.eval_andS_eq_one] at hok' ⊢
          simp only [hen, hok', and_self, ↓reduceIte]
          rw [HwLog.eval_merge, hL, hℓ]
        · by_cases hm : m' = m
          · subst hm
            (simp [SchedState.obsAction, hok', hea]) <;> rfl
          · simp only [SchedState.obsAction] at ha ⊢
            rw [updateAt_ne _ _ hm, updateAt_ne _ _ hm]
            exact ha m'

end Sched

/-! ## Schedules, leaves' schedules and the commit -/

theorem foldl_preserves {α β : Type _} (f : α → β → α) (P : α → Prop)
    (h : ∀ a b, P a → P (f a b)) : ∀ (l : List β) (a : α), P a → P (l.foldl f a)
  | [], _, ha => ha
  | b :: l, a, ha => foldl_preserves f P h l (f a b) (h a b ha)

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
  | extern e J => exact ⟨rfl, rfl⟩
  | childless body hb =>
    simp only [Leaf.toModule, Module.runSchedule]
    refine foldl_preserves _ (fun acc => acc.1 = Ll ∧ acc.2.2 = Fired.empty)
      (fun acc item h => ⟨(runItem_childless body hb _ _ path Rl item acc).1.trans h.1,
        (runItem_childless body hb _ _ path Rl item acc).2.trans h.2⟩) _ _ ?_
    exact ⟨rfl, rfl⟩

section Commit

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}

set_option hygiene false in
local notation "⟪" c "⟫" => Circuit.eval O leaves R env resets c

set_option hygiene false in
local notation "ev[" l "]" => Leaf.evalLog O leaves R env resets l

/-- A register's latest write, as the commit reads it: port 1's data,
else port 0's, else its value. -/
theorem Leaf.reg_latest {r : Reg} (Lc : LeafLog S I r.iface) (Rl : r.ty.denote)
    (old : Circuit S I r.ty) (hold : ⟪old⟫ = Rl) :
    ⟪Circuit.muxS (τ := r.ty) (Lc.wr (r.wr .p1)) (Lc.data (r.wr .p1))
        (Circuit.muxS (τ := r.ty) (Lc.wr (r.wr .p0)) (Lc.data (r.wr .p0)) old)⟫ =
      (Lc.regLog O leaves R env resets).latest Rl := by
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
      (Lc.memLog O leaves R env resets).wr0 := by
  simp only [WritePort.eval, memPort, LeafLog.memLog, LeafLog.wrVal]
  by_cases h : ⟪Lc.wr (m.wr .p0)⟫ = 1#1
  · simp only [h, ↓reduceIte]; rfl
  · simp only [h, ↓reduceIte]; rfl

theorem Leaf.mem_port1 {m : Mem} (Lc : LeafLog S I m.iface) :
    (memPort m (Lc.wr (m.wr .p1)) (Lc.data (m.wr .p1))).eval (fun x => ⟪x⟫) =
      (Lc.memLog O leaves R env resets).wr1 := by
  simp only [WritePort.eval, memPort, LeafLog.memLog, LeafLog.wrVal]
  by_cases h : ⟪Lc.wr (m.wr .p1)⟫ = 1#1
  · simp only [h, ↓reduceIte]; rfl
  · simp only [h, ↓reduceIte]; rfl

/-- The commit, leaf by leaf (§6.3, end): evaluating a leaf's next-state
circuits from the final hardware log is `Module.commit` of the log it
evaluates to. `rd` reads the leaf's value methods on the
beginning-of-cycle state, as `leafValue` does. -/
theorem Leaf.step_correct (c : String) {J : Interface} (l : Leaf J) (Rl : l.State O)
    (Lc : LeafLog S I J)
    (rd : (m : Fin J.values.length) → Circuit S I J.values[m].arg → Circuit S I J.values[m].ret)
    (hrd : ∀ m a, ⟪rd m a⟫ = l.value O Rl m ⟪a⟫) :
    l.step O c (fun x => ⟪x⟫) (l.next c Lc rd) Rl = Module.commit O c resets l.toModule Rl (ev[l] Lc) := by
  cases l with
  | reg r =>
    have hold : ⟪rd (r.rd .p0) (.const 0)⟫ = Rl := hrd _ _
    have hlatest := Leaf.reg_latest Lc Rl _ hold
    show ⟪(reg r).next c Lc rd⟫ = Module.commitReg r c resets (Lc.regLog O leaves R env resets) Rl
    unfold Leaf.next Module.commitReg
    by_cases hc : r.clock = c
    · simp only [hc, ↓reduceIte]
      cases hr : r.reset with
      | none => exact hlatest
      | some rs =>
        refine (Circuit.eval_muxS' _ _ _).trans ?_
        by_cases hrs : resets rs = true
        · simp only [Circuit.eval_inputReset_eq_one, hrs, ↓reduceIte]; rfl
        · simp only [Circuit.eval_inputReset_eq_one, hrs, Bool.false_eq_true, ↓reduceIte]
          exact hlatest
    · simp only [hc, ↓reduceIte]; exact hold
  | mem m =>
    show MemLog.apply ⟨false, false, ((mem m).next c Lc rd).1.eval (fun x => ⟪x⟫),
        ((mem m).next c Lc rd).2.eval (fun x => ⟪x⟫)⟩ Rl =
      Module.commitMem m c (Lc.memLog O leaves R env resets) Rl
    unfold Leaf.next Module.commitMem
    by_cases hc : m.clock = c
    · simp only [hc, ↓reduceIte, Leaf.mem_port0, Leaf.mem_port1]
      rfl
    · simp only [hc, ↓reduceIte]
      rfl
  | extern e _ => rfl
  | childless body hb => funext j; exact j.elim0

end Commit

section Flat

variable {S : Scope} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {resets : String → Bool}

/-- The scheduler and the cycle semantics agree item by item over a whole
schedule. -/
theorem compileSched_correct (hO : ∀ j, (leaves j).ValueTotal O) (body : Body S) {env : TickEnv body.iface}
    (sub : (j : Fin S.length) → (leaves j).State O → (leaves j).Log → (leaves j).Log × Fired)
    (hsub : ∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty)) :
    ∀ (items : List (SchedItem S body.iface body.rules.length)) (st : SchedState S body.iface)
      (acc : Body.ChildLog (fun j => (leaves j).toModule) × TickOut body.iface × Fired),
      CompileSchedRel O leaves R env resets st acc →
      CompileSchedRel O leaves R env resets (items.foldl (fun st item => compileItem body leaves item st) st)
        (items.foldl (fun acc item => body.runItem .fjfj
          (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
          acc)
  | [], _, _, h => h
  | item :: items, st, acc, h =>
    compileSched_correct hO body sub hsub items _ _ (compileItem_correct hO body sub hsub item st acc h)

/-- Before the first item: the empty hardware log, no outputs, no rules. -/
theorem compileSchedRel_empty (body : Body S) (env : TickEnv body.iface) :
    CompileSchedRel O leaves R env resets SchedState.empty
      (Module.Log.empty (Module.node body fun j => (leaves j).toModule), TickOut.empty body.iface,
        Fired.empty) :=
  ⟨HwLog.eval_empty, fun _ => rfl, fun _ => rfl, rfl⟩

/-- `FlatModule.compile_correct` with the semantics' schedule run with any
`sub` that does what a leaf's schedule does: nothing. -/
theorem compileFlat_correct (hO : ∀ j, (leaves j).ValueTotal O) (body : Body S) (c : String) (env : TickEnv body.iface)
    (sub : (j : Fin S.length) → (leaves j).State O → (leaves j).Log → (leaves j).Log × Fired)
    (hsub : ∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty)) :
    FlatModule.step O c (FlatModule.mk body leaves) ((FlatModule.mk body leaves).compile c) env resets R =
        Module.commit O c resets (Module.node body fun j => (leaves j).toModule) R
          ((body.schedule c).foldl (fun acc item => body.runItem .fjfj
            (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
            (Module.Log.empty (Module.node body fun j => (leaves j).toModule), TickOut.empty _,
              Fired.empty)).1 ∧
      FlatModule.outputs O (FlatModule.mk body leaves) ((FlatModule.mk body leaves).compile c) env resets R =
        ((body.schedule c).foldl (fun acc item => body.runItem .fjfj
            (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
            (Module.Log.empty (Module.node body fun j => (leaves j).toModule), TickOut.empty _,
              Fired.empty)).2.1.observe ∧
      splitFired (FlatModule.fired O (FlatModule.mk body leaves) ((FlatModule.mk body leaves).compile c)
          env resets R) =
        (((body.schedule c).foldl (fun acc item => body.runItem .fjfj
            (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
            (Module.Log.empty (Module.node body fun j => (leaves j).toModule), TickOut.empty _,
              Fired.empty)).2.2.fired,
          ((body.schedule c).foldl (fun acc item => body.runItem .fjfj
            (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
            (Module.Log.empty (Module.node body fun j => (leaves j).toModule), TickOut.empty _,
              Fired.empty)).2.2.failed.map (·.1)) := by
  have hrel := compileSched_correct (R := R) (resets := resets) hO body sub hsub (body.schedule c)
    SchedState.empty _ (compileSchedRel_empty body env)
  simp only [FlatModule.step, FlatModule.outputs, FlatModule.fired, FlatModule.compile, compileClock]
  generalize (body.schedule c).foldl (fun st item => compileItem body leaves item st)
    SchedState.empty = st at hrel ⊢
  generalize (body.schedule c).foldl (fun acc item => body.runItem .fjfj
    (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
    (Module.Log.empty (Module.node body fun j => (leaves j).toModule), TickOut.empty _,
      Fired.empty) = acc at hrel ⊢
  obtain ⟨L, out, fired⟩ := acc
  obtain ⟨hL, hv, ha, hf⟩ := hrel
  dsimp only at hL hv ha hf ⊢
  refine ⟨?_, ?_, hf⟩
  · funext j
    rw [Leaf.step_correct c (leaves j) (R j) (st.log j) (fun m a => .leafValue j m a) (fun _ _ => rfl)]
    rw [← hL]
    rfl
  · show TickObs.mk _ _ = TickObs.mk _ _
    congr 1
    · funext m; exact hv m
    · funext m; exact ha m

end Flat

/-! ## The theorem (Kôika's Theorem 2) -/

theorem Oracle.Total.totalOn {O : Oracle} (h : O.Total) (D : Design) : O.TotalOn D :=
  fun _ name I _ => h name I

theorem Oracle.totalOn_of_externs_nil {O : Oracle} {D : Design} (h : D.externs = []) :
    O.TotalOn D := by
  intro p name I hm
  simp [h] at hm

theorem Leaf.valueTotal_of {O : Oracle} {J : Interface} (l : Leaf J)
    (h : ∀ (p : List String) (name : String) (J' : Interface), (p, name, J') ∈ l.toModule.externs →
      ∀ (m : Fin J'.values.length) (s : (O.denot name J').State) (a : J'.values[m].arg.denote),
        ∃ v, (O.denot name J').value m s a = .ok v) :
    l.ValueTotal O := by
  cases l with
  | extern e J => exact h [] e J (by simp [Leaf.toModule, Module.externs])
  | reg r => trivial
  | mem m => trivial
  | childless b hb => trivial

theorem FlatModule.externs_mem {I : Interface} (F : FlatModule I) (j : Fin F.S.length)
    {p : List String} {name : String} {J : Interface}
    (h : (p, name, J) ∈ (F.leaves j).toModule.externs) :
    (F.S[j].1 :: p, name, J) ∈ F.toModule.externs := by
  cases F with
  | @mk S body leaves =>
    simp only [FlatModule.toModule, Module.externs, List.mem_flatMap, List.mem_finRange,
      true_and, List.mem_map]
    exact ⟨j, (p, name, J), h, rfl⟩

/-- A compiled design's leaves are total under an oracle total on the
design. -/
theorem Compiled.valueTotal {D : Design} (C : Compiled D) {O : Oracle} (hO : O.TotalOn D)
    (j : Fin C.flat.S.length) : (C.flat.leaves j).ValueTotal O :=
  Leaf.valueTotal_of _ fun p name J' hmem => by
    have := FlatModule.externs_mem C.flat j hmem
    rw [C.flat_eq] at this
    exact hO _ name J' this

/-- A compiled design's circuits are its flat module's (`FlatModule.compile`). -/
theorem Compiled.clock_of_compile {D : Design} {C : Compiled D} (h : D.compile = some C)
    (c : String) : C.clock c = C.flat.compile c := by
  unfold Design.compile at h
  split at h
  · cases h; rfl
  · cases h

/-- A tick of a design: the schedule from the empty log, then the
commit. -/
theorem Design.tick_eq_commit (mode : Mode) (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (s : D.State O) (resets : String → Bool) :
    D.tick mode O c env s resets =
      (D.top.commit O c resets s (D.top.runSchedule mode O c (some env) [] s (Module.Log.empty D.top)).1,
        ⟨(D.top.runSchedule mode O c (some env) [] s (Module.Log.empty D.top)).1,
          (D.top.runSchedule mode O c (some env) [] s (Module.Log.empty D.top)).2.1,
          (D.top.runSchedule mode O c (some env) [] s (Module.Log.empty D.top)).2.2⟩) := by
  unfold Design.tick
  rcases D.top.runSchedule mode O c (some env) [] s (Module.Log.empty D.top) with ⟨L, out, fired⟩
  rfl

/-- The compiler is correct for a flat module and total externs: the
circuits of clock `c`, evaluated on the state `R` the tick starts in, give
the state `Module.commit` leaves after the schedule (`Module.runSchedule`
in `Mode.fjfj`), what the environment sees of the tick, and the rules
that fire and fail, in order. -/
theorem FlatModule.compile_correct {O : Oracle} {I : Interface} (F : FlatModule I)
    (hO : ∀ j, (F.leaves j).ValueTotal O) (c : String) (env : TickEnv I) (resets : String → Bool)
    (R : F.State O) :
    F.step O c (F.compile c) env resets R =
        F.toModule.commit O c resets R
          (F.toModule.runSchedule .fjfj O c (some env) [] R (Module.Log.empty F.toModule)).1 ∧
      F.outputs O (F.compile c) env resets R =
        (F.toModule.runSchedule .fjfj O c (some env) [] R (Module.Log.empty F.toModule)).2.1.observe ∧
      splitFired (F.fired O (F.compile c) env resets R) =
        ((F.toModule.runSchedule .fjfj O c (some env) [] R (Module.Log.empty F.toModule)).2.2.fired,
          (F.toModule.runSchedule .fjfj O c (some env) [] R
            (Module.Log.empty F.toModule)).2.2.failed.map (·.1)) := by
  cases F with
  | @mk S body leaves =>
    have hO' : ∀ j, (leaves j).ValueTotal O := hO
    simp only [FlatModule.toModule, Module.runSchedule]
    refine compileFlat_correct hO' body c env _ ?_
    intro j Rj Lj
    obtain ⟨h1, h2⟩ := Leaf.runSchedule_toModule .fjfj O c (leaves j) ([] ++ [S[j].1]) Rj Lj
    rw [h1, h2]

theorem commit_transport {I : Interface} {M M' : Module I} (h : M' = M) (O : Oracle) (c : String)
    (env : TickEnv I) (resets : String → Bool) (R : M.State O) :
    M.commit O c resets R (M.runSchedule .fjfj O c (some env) [] R (Module.Log.empty M)).1 =
      cast (congrArg (Module.State O) h)
        (M'.commit O c resets (cast (congrArg (Module.State O) h).symm R)
          (M'.runSchedule .fjfj O c (some env) [] (cast (congrArg (Module.State O) h).symm R)
            (Module.Log.empty M')).1) := by
  subst h; rfl

theorem runSchedule_transport {I : Interface} {M M' : Module I} (h : M' = M) (O : Oracle)
    (c : String) (env : TickEnv I) (R : M.State O) :
    (M.runSchedule .fjfj O c (some env) [] R (Module.Log.empty M)).2 =
      (M'.runSchedule .fjfj O c (some env) [] (cast (congrArg (Module.State O) h).symm R)
        (Module.Log.empty M')).2 := by
  subst h; rfl

/-- **The compiler is correct** (Kôika's Theorem 2): for a design `D` that
compiles to `C` (`Design.compile`, which every flattened design does) and
an oracle whose externs are total (`Oracle.Total`), evaluating the
circuits of clock `c` from the state `R` with the environment `env` and
the resets `resets` gives the state that a tick of the cycle semantics in
`Mode.fjfj` commits. -/
theorem Design.compile_step {D : Design} {C : Compiled D} (hC : D.compile = some C) {O : Oracle}
    (hO : O.TotalOn D) (c : String) (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    C.step O c env resets R = (D.tick .fjfj O c env R resets).1 := by
  rw [Design.tick_eq_commit, commit_transport C.flat_eq O c env resets R]
  show cast _ (C.flat.step O c (C.clock c) env resets (cast _ R)) = _
  rw [Compiled.clock_of_compile hC, (FlatModule.compile_correct C.flat (C.valueTotal hO) c env resets _).1]
  rfl

/-- What the environment sees of a tick (`TickOut.observe`: the outputs'
results and whether the inputs' calls succeed, without the reasons of
failures) is what the circuits compute, under the hypotheses of
`Design.compile_step`. -/
theorem Design.compile_outputs {D : Design} {C : Compiled D} (hC : D.compile = some C)
    {O : Oracle} (hO : O.TotalOn D) (c : String) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) :
    C.outputs O c env resets R = (D.tick .fjfj O c env R resets).2.out.observe := by
  rw [Design.tick_eq_commit]
  show C.flat.outputs O (C.clock c) env resets (cast _ R) =
    (D.top.runSchedule .fjfj O c (some env) [] R (Module.Log.empty D.top)).2.1.observe
  rw [runSchedule_transport C.flat_eq O c env R, Compiled.clock_of_compile hC,
    (FlatModule.compile_correct C.flat (C.valueTotal hO) c env resets _).2.1]
  rfl

/-- The rules whose `fire` wires are `1` are the rules that fire in the
tick, and the others are those that fail, each in schedule order, under
the hypotheses of `Design.compile_step`. -/
theorem Design.compile_fired {D : Design} {C : Compiled D} (hC : D.compile = some C)
    {O : Oracle} (hO : O.TotalOn D) (c : String) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) :
    ((C.fired O c env resets R).filter (·.2)).map (·.1) = (D.tick .fjfj O c env R resets).2.fired.fired ∧
      ((C.fired O c env resets R).filter (!·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.failed.map (·.1) := by
  rw [Design.tick_eq_commit]
  show ((C.flat.fired O (C.clock c) env resets (cast _ R)).filter (·.2)).map (·.1) =
      (D.top.runSchedule .fjfj O c (some env) [] R (Module.Log.empty D.top)).2.2.fired ∧
    ((C.flat.fired O (C.clock c) env resets (cast _ R)).filter (!·.2)).map (·.1) =
      (D.top.runSchedule .fjfj O c (some env) [] R (Module.Log.empty D.top)).2.2.failed.map (·.1)
  rw [runSchedule_transport C.flat_eq O c env R, Compiled.clock_of_compile hC]
  have h := (FlatModule.compile_correct C.flat (C.valueTotal hO) c env resets
    (cast (congrArg (Module.State O) C.flat_eq).symm R)).2.2
  simp only [splitFired, Prod.mk.injEq] at h
  exact h
