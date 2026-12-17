-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Equiv
public import Tuna.Opt.Local
public import Tuna.Flat.Basic
public import Tuna.Proofs.Schedule

/-!
# Exclusive guards

Why rules with exclusive guards are exclusive (`Rule.ExclusiveGuards`),
hence commute in a schedule, over leaf children (`Module.LeafChildren`),
in `Mode.fjfj` ("Optimizations" in `notes/design.md`):

- the structural equality of actions is sound (`Action.beqHet_spec`, in
  `Tuna.Proofs.IR`), so the conditions `Action.disjoint` compares by
  syntax are the same terms;
- a leaf's value call keeps the marks of reads through port 1 and, as it
  only reads (`Invoker.ReadsOnly`), writes nothing; an action call keeps
  the marks and, after a read through port 1, does not write through
  port 0 (`Module.value_read1`, `Module.action_write0`, …), and so does a
  rule's run (`Body.cycleEval_read1`, `Body.cycleEval_write0_of_read1`,
  `Body.cycleEval_write0_of_pure`);
- a value call made again after a log that does not write through port 0
  what it read through port 1 fails or returns what it returned
  (`Module.value_stable`), and so does an action without action calls
  (`Body.cycleEval_stable`): a read through port 0 or an extern's value
  call returns the state the cycle started in, a read through port 1 the
  earlier rules' port-0 write, which the log does not change, and a
  childless node's log has nothing in it;
- so a condition `Action.disjoint` tells apart from one that held fails or
  is false, from the same log of the earlier rules
  (`Action.disjoint_spec`) and after a rule that fired guarded by the
  other (`Body.excludes_of_disjoint`), whose log, the guard's and then the
  body's, writes nothing the guard read through port 1;
- so rules with exclusive guards are exclusive (`Body.exclusive_of_guards`)
  and commute in a schedule (`Body.itemsCommute_of_exclusiveGuards`).

That a read writes nothing, here through port 0 (`Module.value_write0`,
`Body.cycleEval_write0_of_pure`), is the general fact of
`Tuna.Proofs.Semantics` that a read keeps the writes of the log
(`Invoker.ReadsOnly`, `Body.cycleEval_dropReads_outside_writes`); the
marks of reads through port 1 are this module's own.
-/

@[expose] public section

namespace Tuna

/-! ## Guards -/

namespace Action

variable {S : Scope}

/-- An action with a guard is the conditional it was read from. -/
theorem guard?_eq {Γ : Ctx} {a : Action S Γ .unit} {g : Action S Γ .bool}
    {body : Action S Γ .unit} (h : a.guard? = some (g, body)) : a = ite g body abort := by
  unfold guard? at h
  split at h <;> cases h
  rfl

end Action

/-! ## Reads and writes of a leaf

What a call of a leaf's method does to the marks of reads through port 1
and to the writes through port 0 of the rule's log (`Log.read1`,
`Log.write0`), and what a value call returns when it is made again after
another rule. Only `value_stable` asks for a leaf. -/

namespace Module

/-- Whether the log marks a read through port 1: a register's or a
memory's `rd1`. An extern, a reset level or a node has no such mark. -/
def Log.read1 : {I : Interface} → (M : Module I) → M.Log → Bool
  | _, reg _, l => RegLog.rd1 l
  | _, mem _, l => MemLog.rd1 l
  | _, extern _ _ _, _ => false
  | _, rst _ _, _ => false
  | _, node _ _, _ => false

/-- Whether the log records a write through port 0: a register's or a
memory's `wr0`. An extern, a reset level or a node has none. -/
def Log.write0 : {I : Interface} → (M : Module I) → M.Log → Bool
  | _, reg _, l => (RegLog.wr0 l).isSome
  | _, mem _, l => (MemLog.wr0 l).isSome
  | _, extern _ _ _, _ => false
  | _, rst _ _, _ => false
  | _, node _ _, _ => false

/-- The empty log writes nothing. -/
theorem Log.write0_empty {I : Interface} (M : Module I) : Log.write0 M (Log.empty M) = false := by
  cases M <;> rfl

/-- Two logs with the same writes (`Log.dropReads`) write the same
through port 0. -/
theorem Log.write0_eq_of_dropReads {I : Interface} {M : Module I} {l l' : M.Log}
    (h : l.dropReads = l'.dropReads) : Log.write0 M l = Log.write0 M l' := by
  cases M with
  | reg _ => simp only [Log.write0, (RegLog.dropReads_eq_iff.mp h).1]
  | mem _ => simp only [Log.write0, (MemLog.dropReads_eq_iff.mp h).1]
  | extern _ _ _ | rst _ _ | node _ _ => rfl

variable {O : Oracle}

/-- A value call keeps the marks of port-1 reads. -/
theorem value_read1 {I : Interface} (M : Module I) (name : String) (m : Fin I.values.length)
    (v : I.values[m].arg.denote) (R : M.State O) (L ℓ ℓ' : M.Log) (r : I.values[m].ret.denote)
    (h : (invoker .fjfj O name M).value m v R L ℓ = .ok (ℓ', r)) (hr : Log.read1 M ℓ = true) :
    Log.read1 M ℓ' = true := by
  cases M with
  | reg _ =>
    ports m <;> simp only [invoker, regInvoker, RegLog.read0, RegLog.read1] at h <;>
      split_ok h <;> cases h <;> first | exact hr | rfl
  | mem _ =>
    ports m <;> simp only [invoker, memInvoker, MemLog.read0, MemLog.read1] at h <;>
      split_ok h <;> cases h <;> first | exact hr | rfl
  | extern _ _ _ | rst _ _ | node _ _ => simp [Log.read1] at hr

/-- A value call writes nothing: a register's or a memory's reads keep the
writes (`Invoker.ReadsOnly`), and an extern or a node has no write
through port 0. -/
theorem value_write0 {I : Interface} (M : Module I) (name : String) (m : Fin I.values.length)
    (v : I.values[m].arg.denote) (R : M.State O) (L ℓ ℓ' : M.Log) (r : I.values[m].ret.denote)
    (h : (invoker .fjfj O name M).value m v R L ℓ = .ok (ℓ', r)) :
    Log.write0 M ℓ' = Log.write0 M ℓ := by
  cases M with
  | reg _ =>
    exact Log.write0_eq_of_dropReads
      ((regInvoker_readsOnly O name _).value_dropReads _ _ _ _ _ _ _ h)
  | mem _ =>
    exact Log.write0_eq_of_dropReads
      ((memInvoker_readsOnly O name _).value_dropReads _ _ _ _ _ _ _ h)
  | extern _ _ _ | rst _ _ | node _ _ => rfl

/-- An action call keeps the marks of port-1 reads. -/
theorem action_read1 {I : Interface} (M : Module I) (name : String) (m : Fin I.actions.length)
    (v : I.actions[m].arg.denote) (R : M.State O) (L ℓ ℓ' : M.Log)
    (h : (invoker .fjfj O name M).action m v R L ℓ = .ok ℓ') (hr : Log.read1 M ℓ = true) :
    Log.read1 M ℓ' = true := by
  cases M with
  | reg _ =>
    ports m <;> simp only [invoker, regInvoker, RegLog.write0, RegLog.write1] at h <;>
      split_ok h <;> cases h <;> exact hr
  | mem _ =>
    ports m <;> simp only [invoker, memInvoker, MemLog.write0, MemLog.write1] at h <;>
      split_ok h <;> cases h <;> exact hr
  | extern _ _ _ | rst _ _ | node _ _ => simp [Log.read1] at hr

/-- After a read through port 1, an action call does not write through
port 0: the write would conflict with the read. -/
theorem action_write0 {I : Interface} (M : Module I) (name : String) (m : Fin I.actions.length)
    (v : I.actions[m].arg.denote) (R : M.State O) (L ℓ ℓ' : M.Log)
    (h : (invoker .fjfj O name M).action m v R L ℓ = .ok ℓ') (hr : Log.read1 M ℓ = true) :
    Log.write0 M ℓ' = Log.write0 M ℓ := by
  cases M with
  | reg _ =>
    ports m <;> simp only [invoker, regInvoker, RegLog.write0, RegLog.write1] at h <;>
      split_ok h <;> cases h
    · simp_all [Log.read1, RegLog.append]
    · rfl
  | mem _ =>
    ports m <;> simp only [invoker, memInvoker, MemLog.write0, MemLog.write1] at h <;>
      split_ok h <;> cases h
    · simp_all [Log.read1, MemLog.append]
    · rfl
  | extern _ _ _ | rst _ _ | node _ _ => rfl

/-- A leaf's value call, made again after the log `L'` was appended to the
earlier rules', fails or returns what it returned, as long as `L'` does
not write through port 0 a register or a memory the call read through
port 1: a read checks the earlier rules' log and returns the state or
their port-0 write, an extern's value call returns the oracle's value on
the state, and a childless node's log has nothing in it. -/
theorem value_stable {I : Interface} (M : Module I) (hM : M.toLeaf?.isSome = true)
    (name : String) (m : Fin I.values.length) (v : I.values[m].arg.denote) (R : M.State O)
    (L ℓ ℓ' L' ℓ₂ ℓ₂' : M.Log) (r r' : I.values[m].ret.denote)
    (h : (invoker .fjfj O name M).value m v R L ℓ = .ok (ℓ', r))
    (hp : Log.read1 M ℓ' = true → Log.write0 M L' = false)
    (h' : (invoker .fjfj O name M).value m v R (L.append L') ℓ₂ = .ok (ℓ₂', r')) : r' = r := by
  cases M with
  | reg _ =>
    ports m <;>
      simp only [invoker, regInvoker, RegLog.read0, RegLog.read1, Log.append] at h h' <;>
      split_ok h <;> split_ok h' <;> cases h <;> cases h'
    · rfl
    · simp_all [Log.read1, Log.write0, RegLog.append] <;> rfl
  | mem _ =>
    ports m <;>
      simp only [invoker, memInvoker, MemLog.read0, MemLog.read1, Log.append] at h h' <;>
      split_ok h <;> split_ok h' <;> cases h <;> cases h'
    · rfl
    · simp_all [Log.read1, Log.write0, MemLog.append, MemLog.forward] <;> rfl
  | rst _ _ =>
    obtain ⟨_ | k, hk⟩ := m
    · simp only [invoker, rstInvoker] at h h'
      cases h; cases h'; rfl
    · exact absurd hk (by simp [Interface.resetLevel])
  | extern _ _ _ =>
    simp only [invoker, externInvoker] at h h'
    split_ok h; split_ok h'
    split_ok h <;> split_ok h'
    cases h; cases h'
    grind
  | @node S' body children =>
    cases S' with
    | cons => simp [toLeaf?] at hM
    | nil =>
      -- A node without children: its logs are functions on `Fin 0`.
      have e₁ : Log.append (M := node body children) L L' = L := funext fun j => j.elim0
      have e₂ : ℓ₂ = ℓ := funext fun j => j.elim0
      rw [e₁, e₂, h] at h'
      cases h'
      rfl

end Module

/-! ## Reads and writes of a rule

The facts of the leaves lifted to a rule's run, over any children but for
`cycleEval_write0_of_pure` and `cycleEval_stable`: the marks of reads
through port 1 stay, nothing is written through port 0 after such a
read, an action without action calls writes nothing, and it runs again
to the same value after a log that spares its reads. -/

namespace Body

-- `S[j]'j.isLt`, not `S[j]`: `S[j]` proves its bound by a tactic, whose
-- proof Lean abstracts into an auxiliary theorem, and the first one here
-- is made in a (private) proof body above, which every statement below
-- would then mention.
variable {S : Scope} {O : Oracle} {cs : (j : Fin S.length) → Module (S[j]'j.isLt).2}

/-- An action keeps the marks of port-1 reads in the rule's log. -/
theorem cycleEval_read1 (R : ChildState O cs) (L : ChildLog cs) {Γ : Ctx} {τ : Ty}
    (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog cs) (α : List (Fin S.length)) (β : Called S) (v : τ.denote)
      (ℓ' : ChildLog cs) (α' : List (Fin S.length)) (β' : Called S),
      cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β = .ok (v, ℓ', α', β') →
      ∀ j, Module.Log.read1 (cs j) (ℓ j) = true → Module.Log.read1 (cs j) (ℓ' j) = true := by
  intro ρ ℓ α β v ℓ' α' β' h
  fun_induction cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β
    generalizing ℓ' α' β'
  all_goals try grind [cycleEval]
  -- A value call: the callee's log keeps its marks.
  · rename_i hv _
    cases h
    have := Module.value_read1 _ _ _ _ _ _ _ _ _ hv
    grind
  -- An action call likewise.
  · rename_i hv _
    cases h
    have := Module.action_read1 _ _ _ _ _ _ _ _ hv
    grind

/-- After the rule read a register or a memory through port 1, an action
does not write it through port 0: a later write through port 0 would
conflict with the read, and a read writes nothing. -/
theorem cycleEval_write0_of_read1 (R : ChildState O cs) (L : ChildLog cs) {Γ : Ctx} {τ : Ty}
    (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog cs) (α : List (Fin S.length)) (β : Called S) (v : τ.denote)
      (ℓ' : ChildLog cs) (α' : List (Fin S.length)) (β' : Called S),
      cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β = .ok (v, ℓ', α', β') →
      ∀ j, Module.Log.read1 (cs j) (ℓ j) = true →
        Module.Log.write0 (cs j) (ℓ' j) = Module.Log.write0 (cs j) (ℓ j) := by
  intro ρ ℓ α β v ℓ' α' β' h
  fun_induction cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β
    generalizing ℓ' α' β'
  all_goals try grind [cycleEval, cycleEval_read1]
  -- A value call writes nothing.
  · rename_i hv _
    cases h
    have := Module.value_write0 _ _ _ _ _ _ _ _ _ hv
    grind
  -- An action call after a read through port 1 does not write through port 0.
  · rename_i ha _
    cases h
    have := Module.action_write0 _ _ _ _ _ _ _ _ ha
    grind [cycleEval_read1]

/-- Over leaf children, an action without action calls writes nothing: it
leaves the writes of the rule's log as they were outside the instances it
writes (`cycleEval_dropReads_outside_writes`), which are none. -/
theorem cycleEval_write0_of_pure (hcs : Module.LeafChildren cs) (R : ChildState O cs)
    (L : ChildLog cs) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) (hp : a.hasActionCall = false) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog cs) (α : List (Fin S.length)) (β : Called S) (v : τ.denote)
      (ℓ' : ChildLog cs) (α' : List (Fin S.length)) (β' : Called S),
      cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β = .ok (v, ℓ', α', β') →
      ∀ j, Module.Log.write0 (cs j) (ℓ' j) = Module.Log.write0 (cs j) (ℓ j) := by
  intro ρ ℓ α β v ℓ' α' β' h j
  have hw : ∀ {Γ : Ctx} {τ : Ty} (a : Action S Γ τ), a.hasActionCall = false → j ∉ a.writes := by
    intro Γ τ a; induction a <;> simp_all [Action.hasActionCall, Action.writes, Action.actionCalls]
  have hinv : ∀ k, (Module.childInvokers .fjfj O cs k).ReadsOnly :=
    fun k => Module.invoker_readsOnly .fjfj O _ (cs k) (hcs k)
  exact Module.Log.write0_eq_of_dropReads
    (cycleEval_dropReads_outside_writes .fjfj _ hinv R L a _ _ _ _ _ _ _ _ h j (hw a hp))

/-- `ℓ'` spares the reads of `ℓ`: it writes through port 0 none of the
registers and memories that `ℓ` read through port 1. -/
def ChildLog.SparesReads (ℓ' ℓ : ChildLog cs) : Prop :=
  ∀ j, Module.Log.read1 (cs j) (ℓ j) = true → Module.Log.write0 (cs j) (ℓ' j) = false

/-- A log that spares the reads of a rule's log after an action spares
those of its log before: an action keeps the marks (`cycleEval_read1`). -/
theorem ChildLog.SparesReads.of_run {ℓw ℓ' : ChildLog cs} (hw : ℓw.SparesReads ℓ')
    (R : ChildState O cs) (L : ChildLog cs) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) {ρ : Env Γ}
    {ℓ : ChildLog cs} {α α' : List (Fin S.length)} {β β' : Called S} {v : τ.denote}
    (h : cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β = .ok (v, ℓ', α', β')) :
    ℓw.SparesReads ℓ :=
  fun j hj => hw j (cycleEval_read1 R L a _ _ _ _ _ _ _ _ h j hj)

/-- Over leaf children, an action without action calls that succeeded
with the value `v` and the log `ℓ'`, run again after a log that spares
the reads of `ℓ'` was appended to the earlier rules', fails or returns
`v`: each of its value calls fails or returns what it returned
(`Module.value_stable`), whatever the rule's log, α and β. -/
theorem cycleEval_stable (hcs : Module.LeafChildren cs) (R : ChildState O cs)
    (L : ChildLog cs) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) (hp : a.hasActionCall = false) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog cs) (α : List (Fin S.length)) (β : Called S) (v : τ.denote)
      (ℓ' : ChildLog cs) (α' : List (Fin S.length)) (β' : Called S),
      cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β = .ok (v, ℓ', α', β') →
      ∀ ℓw : ChildLog cs, ℓw.SparesReads ℓ' → ∀ ℓ₂ α₂ β₂ r,
        cycleEval .fjfj (Module.childInvokers .fjfj O cs) R (L.append ℓw) a ρ ℓ₂ α₂ β₂ =
          .ok r → r.1 = v := by
  intro ρ ℓ α β v ℓ' α' β' h
  fun_induction cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β
    generalizing ℓ' α' β'
  all_goals try simp only [Action.hasActionCall, Bool.or_eq_false_iff] at hp
  all_goals try grind [cycleEval, ChildLog.SparesReads, cycleEval_read1]
  -- `let_`: the bound value is the same, then the body.
  · rename_i ve ℓe _ _ he ihe ihb
    intro ℓw hw ℓ₂ α₂ β₂ r h'
    rw [cycleEval_let, Except.bind_eq_ok] at h'
    obtain ⟨⟨ve', ℓe', αe', βe'⟩, he', hb⟩ := h'
    obtain rfl := ihe hp.1 _ _ _ _ he ℓw (hw.of_run R L _ h) _ _ _ _ he'
    exact ihb hp.2 _ _ _ _ h ℓw hw _ _ _ _ hb
  -- `ite`, the condition true: it is true again, then the branch.
  · rename_i ℓc _ _ hc ihc iht
    intro ℓw hw ℓ₂ α₂ β₂ r h'
    rw [cycleEval_ite, Except.bind_eq_ok] at h'
    obtain ⟨⟨vc', ℓc', αc', βc'⟩, hc', ht⟩ := h'
    obtain rfl := ihc hp.1.1 _ _ _ _ hc ℓw (hw.of_run R L _ h) _ _ _ _ hc'
    simp only [↓reduceIte] at ht
    exact iht hp.1.2 _ _ _ _ h ℓw hw _ _ _ _ ht
  -- `ite`, the condition false: it is false again, then the other branch.
  · rename_i vc ℓc _ _ hc hne ihc ihe
    intro ℓw hw ℓ₂ α₂ β₂ r h'
    rw [cycleEval_ite, Except.bind_eq_ok] at h'
    obtain ⟨⟨vc', ℓc', αc', βc'⟩, hc', he⟩ := h'
    obtain rfl := ihc hp.1.1 _ _ _ _ hc ℓw (hw.of_run R L _ h) _ _ _ _ hc'
    simp only [hne, ↓reduceIte] at he
    exact ihe hp.2 _ _ _ _ h ℓw hw _ _ _ _ he
  -- `binop`: both operands are the same.
  · rename_i va ℓa _ _ ha vb _ _ _ hb iha ihb
    cases h
    intro ℓw hw ℓ₂ α₂ β₂ r h'
    rw [cycleEval_binop, Except.bind_eq_ok] at h'
    obtain ⟨⟨va', ℓa', αa', βa'⟩, ha', hb'⟩ := h'
    rw [Except.map_eq_ok] at hb'
    obtain ⟨⟨vb', _, _, _⟩, hb', rfl⟩ := hb'
    obtain rfl := iha hp.1 _ _ _ _ ha ℓw (hw.of_run R L _ hb) _ _ _ _ ha'
    obtain rfl := ihb hp.2 _ _ _ _ hb ℓw hw _ _ _ _ hb'
    rfl
  -- A value call: the argument is the same, then the call (`Module.value_stable`).
  · rename_i j m _ _ _ _ _ va ℓa _ _ ha _ ℓj rv hv iha
    cases h
    intro ℓw hw ℓ₂ α₂ β₂ r h'
    rw [cycleEval_callValue, Except.bind_eq_ok] at h'
    obtain ⟨⟨va', ℓa', αa', βa'⟩, ha', hc⟩ := h'
    rw [Except.map_eq_ok] at hc
    obtain ⟨⟨ℓj', rv'⟩, hv', rfl⟩ := hc
    have := Module.value_read1 _ _ _ _ _ _ _ _ _ hv
    have hwa : ℓw.SparesReads ℓa := by grind [ChildLog.SparesReads]
    obtain rfl := iha hp _ _ _ _ ha ℓw hwa _ _ _ _ ha'
    exact Module.value_stable (cs j) (hcs j) _ _ _ _ _ _ _ _ _ _ _ _ hv
      (fun h => hw j (by simpa using h)) hv'

/-! ## Atoms with a bound

What an atom with a bound (`Action.bound?`) computes: its expression, then
a comparison with a constant, which changes nothing. -/

/-- An action that is a constant (`Action.const?`) is that constant. -/
theorem _root_.Tuna.Action.const?_eq_some {Γ : Ctx} {τ : Ty} {a : Action S Γ τ}
    {c : τ.denote} (h : a.const? = some c) : a = .const c := by
  cases a <;> simp_all [Action.const?]

/-- A comparison with a bound (`Action.compareBound?`), negated if `neg`,
that held in a run evaluated the expression it bounds to a value in the
interval, leaving the log, α and β as that expression's run did: the
constant changes nothing. -/
theorem _root_.Tuna.Action.compareBound?_cycleEval {mode : Mode}
    {inv : (j : Fin S.length) → Invoker O (cs j)} {R : ChildState O cs} {L : ChildLog cs}
    {Γ : Ctx} {σ₁ σ₂ : Ty} {neg : Bool} {op : Binop σ₁ σ₂ .bool} {a : Action S Γ σ₁}
    {b : Action S Γ σ₂} {τ : Ty} {e : Action S Γ τ} {lo hi : Nat}
    (h : Action.compareBound? neg op a b = some ⟨τ, e, lo, hi⟩) {ρ : Env Γ}
    {ℓ ℓ' : ChildLog cs} {α α' : List (Fin S.length)} {β β' : Called S} {v : Ty.bool.denote}
    (hg : cycleEval mode inv R L (.binop op a b) ρ ℓ α β = .ok (v, ℓ', α', β'))
    (hv : (bif neg then ~~~v else v) = 1#1) :
    ∃ x : τ.denote, cycleEval mode inv R L e ρ ℓ α β = .ok (x, ℓ', α', β') ∧
      lo ≤ x.toNat ∧ x.toNat ≤ hi := by
  rw [cycleEval_binop, Except.bind_eq_ok] at hg
  obtain ⟨⟨va, ℓa, αa, βa⟩, ha, hb⟩ := hg
  rw [Except.map_eq_ok] at hb
  obtain ⟨⟨vb, ℓb, αb, βb⟩, hb, he⟩ := hb
  simp only [Prod.mk.injEq] at he
  obtain ⟨rfl, rfl, rfl, rfl⟩ := he
  unfold Action.compareBound? at h
  cases neg <;>
    simp only [Bool.false_eq_true, ↓reduceIte, Bool.cond_false, Bool.cond_true] at h hv <;>
    split at h <;> (try split at h) <;> (try cases h) <;>
    obtain rfl := Action.const?_eq_some ‹_›
  all_goals
    first
    | simp only [cycleEval, Except.ok.injEq, Prod.mk.injEq] at hb
      obtain ⟨rfl, rfl, rfl, rfl⟩ := hb
      refine ⟨va, ha, ?_⟩
    | simp only [cycleEval, Except.ok.injEq, Prod.mk.injEq] at ha
      obtain ⟨rfl, rfl, rfl, rfl⟩ := ha
      refine ⟨vb, hb, ?_⟩
  -- What the comparison says of the value, and that it is below `2 ^ n`.
  all_goals
    simp only [Binop.eval] at hv
    first
    | have hh := Ty.ofBool_eq_one hv
    | have hh := Ty.not_ofBool_eq_one hv
    simp only [beq_iff_eq, BitVec.ult, BitVec.ule, decide_eq_true_eq, decide_eq_false_iff_not,
      Nat.not_lt, Nat.not_le] at hh
    first | have := va.isLt | have := vb.isLt
    try subst hh
    omega

/-- A comparison with a bound (`Action.compareBound?`) calls what the
expression it bounds calls: the other operand is a constant. -/
theorem _root_.Tuna.Action.compareBound?_hasActionCall {Γ : Ctx} {σ₁ σ₂ : Ty} {neg : Bool}
    {op : Binop σ₁ σ₂ .bool} {a : Action S Γ σ₁} {b : Action S Γ σ₂} {τ : Ty}
    {e : Action S Γ τ} {lo hi : Nat} (h : Action.compareBound? neg op a b = some ⟨τ, e, lo, hi⟩) :
    (Action.binop op a b).hasActionCall = e.hasActionCall := by
  unfold Action.compareBound? at h
  cases neg <;> simp only [Bool.false_eq_true, ↓reduceIte] at h <;>
    split at h <;> (try split at h) <;> (try cases h) <;>
    obtain rfl := Action.const?_eq_some ‹_› <;>
    simp [Action.hasActionCall]

/-- An atom with a bound (`Action.bound?`) calls what the expression it
bounds calls. -/
theorem _root_.Tuna.Action.bound?_hasActionCall {Γ : Ctx} {g : Action S Γ .bool} {τ : Ty}
    {a : Action S Γ τ} {lo hi : Nat} (h : g.bound? = some ⟨τ, a, lo, hi⟩) :
    g.hasActionCall = a.hasActionCall := by
  unfold Action.bound? at h
  split at h
  · exact Action.compareBound?_hasActionCall h
  · split at h
    · rw [← Action.compareBound?_hasActionCall h]
      simp [Action.hasActionCall]
    · cases h
  · cases h

/-- An atom with a bound (`Action.bound?`) that held in a run evaluated
the expression it bounds to a value in the interval, leaving the log, α
and β as that expression's run did. -/
theorem _root_.Tuna.Action.bound?_cycleEval {mode : Mode}
    {inv : (j : Fin S.length) → Invoker O (cs j)} {R : ChildState O cs} {L : ChildLog cs}
    {Γ : Ctx} {g : Action S Γ .bool} {τ : Ty} {a : Action S Γ τ} {lo hi : Nat}
    (h : g.bound? = some ⟨τ, a, lo, hi⟩) {ρ : Env Γ} {ℓ ℓ' : ChildLog cs}
    {α α' : List (Fin S.length)} {β β' : Called S}
    (hg : cycleEval mode inv R L g ρ ℓ α β = .ok (1#1, ℓ', α', β')) :
    ∃ x : τ.denote, cycleEval mode inv R L a ρ ℓ α β = .ok (x, ℓ', α', β') ∧
      lo ≤ x.toNat ∧ x.toNat ≤ hi := by
  unfold Action.bound? at h
  split at h
  · exact Action.compareBound?_cycleEval h hg rfl
  · split at h
    · rw [cycleEval_unop, Except.map_eq_ok] at hg
      obtain ⟨⟨v, ℓ₀, α₀, β₀⟩, h₀, he⟩ := hg
      simp only [Prod.mk.injEq] at he
      obtain ⟨hv, rfl, rfl, rfl⟩ := he
      exact Action.compareBound?_cycleEval h h₀ hv
    · cases h
  · cases h

/-! ## Conditions that exclude each other -/

/-- After `g₁` held in a rule's run, `g₂` fails or is false, from any log
of the rule, α and β, in a run after a log that spares the reads of the
rule's log after `g₁` (`ChildLog.SparesReads`). -/
def Excludes (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2) {Γ : Ctx}
    (g₁ g₂ : Action S Γ .bool) : Prop :=
  ∀ (R : ChildState O cs) (L : ChildLog cs) (ρ : Env Γ) (ℓ : ChildLog cs)
    (α : List (Fin S.length)) (β : Called S) (ℓ₁ : ChildLog cs) (α₁ : List (Fin S.length))
    (β₁ : Called S),
    cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L g₁ ρ ℓ α β = .ok (1#1, ℓ₁, α₁, β₁) →
    ∀ ℓw : ChildLog cs, ℓw.SparesReads ℓ₁ → ∀ ℓ₂ α₂ β₂ r,
      cycleEval .fjfj (Module.childInvokers .fjfj O cs) R (L.append ℓw) g₂ ρ ℓ₂ α₂ β₂ = .ok r →
        r.1 ≠ 1#1

/-- A condition that reads only and its negation exclude each other, in
either order. -/
theorem excludes_not (hcs : Module.LeafChildren cs) {Γ : Ctx} (a : Action S Γ .bool)
    (hp : a.hasActionCall = false) :
    Excludes O cs (.unop .not a) a ∧ Excludes O cs a (.unop .not a) := by
  constructor
  · intro R L ρ ℓ α β ℓ₁ α₁ β₁ h ℓw hw ℓ₂ α₂ β₂ r h'
    rw [cycleEval_unop, Except.map_eq_ok] at h
    obtain ⟨⟨va, ℓa, αa, βa⟩, ha, he⟩ := h
    simp only [Prod.mk.injEq] at he
    obtain ⟨hv, rfl, rfl, rfl⟩ := he
    rw [cycleEval_stable hcs R L a hp _ _ _ _ _ _ _ _ ha ℓw hw _ _ _ _ h']
    exact Ty.bool_not_eq_one hv
  · intro R L ρ ℓ α β ℓ₁ α₁ β₁ h ℓw hw ℓ₂ α₂ β₂ r h'
    rw [cycleEval_unop, Except.map_eq_ok] at h'
    obtain ⟨⟨va, ℓa, αa, βa⟩, ha, rfl⟩ := h'
    have hv : va = 1#1 := cycleEval_stable hcs R L a hp _ _ _ _ _ _ _ _ h ℓw hw _ _ _ _ ha
    subst hv
    simp only [Unop.eval]
    decide

/-- Two atoms that bound one expression that reads only (`Action.bound?`)
by disjoint intervals exclude each other: the expression has one value in
both runs (`cycleEval_stable`). -/
theorem excludes_bound (hcs : Module.LeafChildren cs) {Γ : Ctx} {g₁ g₂ : Action S Γ .bool}
    {τ : Ty} {a : Action S Γ τ} {lo₁ hi₁ lo₂ hi₂ : Nat} (h₁ : g₁.bound? = some ⟨τ, a, lo₁, hi₁⟩)
    (h₂ : g₂.bound? = some ⟨τ, a, lo₂, hi₂⟩) (hp : a.hasActionCall = false)
    (hd : hi₁ < lo₂ ∨ hi₂ < lo₁) : Excludes O cs g₁ g₂ := by
  intro R L ρ ℓ α β ℓ₁ α₁ β₁ hg ℓw hw ℓ₂ α₂ β₂ ⟨v, ℓ₂', α₂', β₂'⟩ hg' hv
  simp only at hv
  subst hv
  obtain ⟨x, hx, hx₁, hx₂⟩ := Action.bound?_cycleEval h₁ hg
  obtain ⟨y, hy, hy₁, hy₂⟩ := Action.bound?_cycleEval h₂ hg'
  obtain rfl : y = x := cycleEval_stable hcs R L a hp _ _ _ _ _ _ _ _ hx ℓw hw _ _ _ _ hy
  omega

/-- A conjunction whose first conjunct excludes `g` excludes `g`. -/
theorem excludes_and_left {Γ : Ctx} (a b g : Action S Γ .bool) (h : Excludes O cs a g) :
    Excludes O cs (.binop .and a b) g := by
  intro R L ρ ℓ α β ℓ₁ α₁ β₁ h₁ ℓw hw ℓ₂ α₂ β₂ r h'
  rw [cycleEval_binop, Except.bind_eq_ok] at h₁
  obtain ⟨⟨va, ℓa, αa, βa⟩, ha, hb⟩ := h₁
  rw [Except.map_eq_ok] at hb
  obtain ⟨⟨vb, ℓb, αb, βb⟩, hb, he⟩ := hb
  simp only [Prod.mk.injEq] at he
  obtain ⟨hv, rfl, rfl, rfl⟩ := he
  simp only [Binop.eval] at hv
  obtain ⟨rfl, -⟩ := Ty.bool_and_eq_one hv
  exact h R L ρ ℓ α β ℓa αa βa ha ℓw (hw.of_run R L b hb) ℓ₂ α₂ β₂ r h'

/-- A conjunction whose second conjunct excludes `g` excludes `g`. -/
theorem excludes_and_right {Γ : Ctx} (a b g : Action S Γ .bool) (h : Excludes O cs b g) :
    Excludes O cs (.binop .and a b) g := by
  intro R L ρ ℓ α β ℓ₁ α₁ β₁ h₁ ℓw hw ℓ₂ α₂ β₂ r h'
  rw [cycleEval_binop, Except.bind_eq_ok] at h₁
  obtain ⟨⟨va, ℓa, αa, βa⟩, ha, hb⟩ := h₁
  rw [Except.map_eq_ok] at hb
  obtain ⟨⟨vb, ℓb, αb, βb⟩, hb, he⟩ := hb
  simp only [Prod.mk.injEq] at he
  obtain ⟨hv, rfl, rfl, rfl⟩ := he
  simp only [Binop.eval] at hv
  obtain ⟨-, rfl⟩ := Ty.bool_and_eq_one hv
  exact h R L ρ ℓa αa βa ℓb αb βb hb ℓw hw ℓ₂ α₂ β₂ r h'

/-- `g` excludes a conjunction one of whose conjuncts it excludes: that
conjunct fails or is false, and so is the conjunction. -/
theorem excludes_of_and {Γ : Ctx} (g a b : Action S Γ .bool)
    (h : Excludes O cs g a ∨ Excludes O cs g b) : Excludes O cs g (.binop .and a b) := by
  intro R L ρ ℓ α β ℓ₁ α₁ β₁ h₁ ℓw hw ℓ₂ α₂ β₂ r h'
  rw [cycleEval_binop, Except.bind_eq_ok] at h'
  obtain ⟨⟨va, ℓa, αa, βa⟩, ha, hb⟩ := h'
  rw [Except.map_eq_ok] at hb
  obtain ⟨⟨vb, ℓb, αb, βb⟩, hb, rfl⟩ := hb
  simp only [Binop.eval]
  intro hv
  obtain ⟨rfl, rfl⟩ := Ty.bool_and_eq_one hv
  rcases h with h | h
  · exact h R L ρ ℓ α β ℓ₁ α₁ β₁ h₁ ℓw hw _ _ _ _ ha rfl
  · exact h R L ρ ℓ α β ℓ₁ α₁ β₁ h₁ ℓw hw _ _ _ _ hb rfl

/-- A disjunction both of whose disjuncts exclude `g` excludes `g`: the
disjunct that held does. -/
theorem excludes_or {Γ : Ctx} (a b g : Action S Γ .bool) (ha : Excludes O cs a g)
    (hb : Excludes O cs b g) : Excludes O cs (.binop .or a b) g := by
  intro R L ρ ℓ α β ℓ₁ α₁ β₁ h₁ ℓw hw ℓ₂ α₂ β₂ r h'
  rw [cycleEval_binop, Except.bind_eq_ok] at h₁
  obtain ⟨⟨va, ℓa, αa, βa⟩, ha', hb'⟩ := h₁
  rw [Except.map_eq_ok] at hb'
  obtain ⟨⟨vb, ℓb, αb, βb⟩, hb', he⟩ := hb'
  simp only [Prod.mk.injEq] at he
  obtain ⟨hv, rfl, rfl, rfl⟩ := he
  simp only [Binop.eval] at hv
  rcases Ty.bool_or_eq_one hv with rfl | rfl
  · exact ha R L ρ ℓ α β ℓa αa βa ha' ℓw (hw.of_run R L b hb') ℓ₂ α₂ β₂ r h'
  · exact hb R L ρ ℓa αa βa ℓb αb βb hb' ℓw hw ℓ₂ α₂ β₂ r h'

/-- `g` excludes a disjunction both of whose disjuncts it excludes: each
fails or is false, and so is the disjunction. -/
theorem excludes_of_or {Γ : Ctx} (g a b : Action S Γ .bool) (ha : Excludes O cs g a)
    (hb : Excludes O cs g b) : Excludes O cs g (.binop .or a b) := by
  intro R L ρ ℓ α β ℓ₁ α₁ β₁ h₁ ℓw hw ℓ₂ α₂ β₂ r h'
  rw [cycleEval_binop, Except.bind_eq_ok] at h'
  obtain ⟨⟨va, ℓa, αa, βa⟩, ha', hb'⟩ := h'
  rw [Except.map_eq_ok] at hb'
  obtain ⟨⟨vb, ℓb, αb, βb⟩, hb', rfl⟩ := hb'
  simp only [Binop.eval]
  intro hv
  rcases Ty.bool_or_eq_one hv with hv | hv
  · exact ha R L ρ ℓ α β ℓ₁ α₁ β₁ h₁ ℓw hw _ _ _ _ ha' hv
  · exact hb R L ρ ℓ α β ℓ₁ α₁ β₁ h₁ ℓw hw _ _ _ _ hb' hv

/-- Over leaf children, two conditions that read only and that
`Action.disjoint` tells apart exclude each other, in either order. -/
theorem excludes_of_disjoint (hcs : Module.LeafChildren cs) {Γ : Ctx} (g₁ g₂ : Action S Γ .bool)
    (h : g₁.disjoint g₂ = true) (h₁ : g₁.hasActionCall = false)
    (h₂ : g₂.hasActionCall = false) : Excludes O cs g₁ g₂ ∧ Excludes O cs g₂ g₁ := by
  fun_induction Action.disjoint g₁ g₂
  rename_i ihl ihr
  simp only [Bool.or_eq_true] at h
  rcases h with (((h | h) | h) | h) | h
  -- `not a` and `a`.
  · split at h
    · obtain ⟨-, he⟩ := Action.beqHet_spec _ _ h
      obtain rfl := eq_of_heq he
      exact excludes_not hcs _ (by simpa only [Action.hasActionCall] using h₁)
    · cases h
  -- `b` and `not b`.
  · split at h
    · obtain ⟨-, he⟩ := Action.beqHet_spec _ _ h
      obtain rfl := eq_of_heq he
      exact (excludes_not hcs _ h₁).symm
    · cases h
  -- Two atoms that bound one expression by disjoint intervals.
  · split at h
    · rename_i hb₁ hb₂
      simp only [Bool.and_eq_true, Bool.or_eq_true, decide_eq_true_eq] at h
      obtain ⟨hab, hd⟩ := h
      obtain ⟨hτ, he⟩ := Action.beqHet_spec _ _ hab
      cases hτ
      obtain rfl := eq_of_heq he
      have hp := (Action.bound?_hasActionCall hb₁).symm.trans h₁
      exact ⟨excludes_bound hcs hb₁ hb₂ hp hd, excludes_bound hcs hb₂ hb₁ hp hd.symm⟩
    · cases h
  -- `g₁` is a conjunction or a disjunction.
  · split at h
    · simp only [Bool.or_eq_true] at h
      simp only [Action.hasActionCall, Bool.or_eq_false_iff] at h₁
      rcases h with h | h
      · have := ihl.1 h h₁.1 h₂
        exact ⟨excludes_and_left _ _ _ this.1, excludes_of_and _ _ _ (.inl this.2)⟩
      · have := ihl.2 h h₁.2 h₂
        exact ⟨excludes_and_right _ _ _ this.1, excludes_of_and _ _ _ (.inr this.2)⟩
    · simp only [Bool.and_eq_true] at h
      simp only [Action.hasActionCall, Bool.or_eq_false_iff] at h₁
      have ha := ihl.1 h.1 h₁.1 h₂
      have hb := ihl.2 h.2 h₁.2 h₂
      exact ⟨excludes_or _ _ _ ha.1 hb.1, excludes_of_or _ _ _ ha.2 hb.2⟩
    · cases h
  -- `g₂` is a conjunction or a disjunction.
  · split at h
    · simp only [Bool.or_eq_true] at h
      simp only [Action.hasActionCall, Bool.or_eq_false_iff] at h₂
      rcases h with h | h
      · have := ihr.1 h h₁ h₂.1
        exact ⟨excludes_of_and _ _ _ (.inl this.1), excludes_and_left _ _ _ this.2⟩
      · have := ihr.2 h h₁ h₂.2
        exact ⟨excludes_of_and _ _ _ (.inr this.1), excludes_and_right _ _ _ this.2⟩
    · simp only [Bool.and_eq_true] at h
      simp only [Action.hasActionCall, Bool.or_eq_false_iff] at h₂
      have ha := ihr.1 h.1 h₁ h₂.1
      have hb := ihr.2 h.2 h₁ h₂.2
      exact ⟨excludes_of_or _ _ _ ha.1 hb.1, excludes_or _ _ _ ha.2 hb.2⟩
    · cases h

/-- The empty log spares every read. -/
theorem ChildLog.sparesReads_empty (ℓ : ChildLog cs) : ChildLog.empty.SparesReads ℓ :=
  fun j _ => Module.Log.write0_empty (cs j)

/-- Over leaf children, two conditions that read only and that
`Action.disjoint` tells apart never both hold from one state, one log of
the earlier rules and one environment. -/
theorem _root_.Tuna.Action.disjoint_spec (hcs : Module.LeafChildren cs) {Γ : Ctx}
    {g₁ g₂ : Action S Γ .bool} (h : g₁.disjoint g₂ = true) (h₁ : g₁.hasActionCall = false)
    (h₂ : g₂.hasActionCall = false) (R : ChildState O cs) (L : ChildLog cs) (ρ : Env Γ)
    (ℓ : ChildLog cs) (α : List (Fin S.length)) (β : Called S) (ℓ₁ : ChildLog cs)
    (α₁ : List (Fin S.length)) (β₁ : Called S) (ℓ₂ : ChildLog cs) (α₂ : List (Fin S.length))
    (β₂ : Called S) (r : Ty.bool.denote × ChildLog cs × List (Fin S.length) × Called S)
    (hg₁ : cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L g₁ ρ ℓ α β =
      .ok (1#1, ℓ₁, α₁, β₁))
    (hg₂ : cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L g₂ ρ ℓ₂ α₂ β₂ = .ok r) :
    r.1 ≠ 1#1 :=
  (excludes_of_disjoint hcs g₁ g₂ h h₁ h₂).1 R L ρ ℓ α β ℓ₁ α₁ β₁ hg₁ ChildLog.empty
    (ChildLog.sparesReads_empty ℓ₁) ℓ₂ α₂ β₂ r (by rw [ChildLog.append_empty]; exact hg₂)

/-- A guarded action that succeeds held its condition, then ran its body
from the log the condition left. -/
theorem cycleEval_guard {inv : (j : Fin S.length) → Invoker O (cs j)} (R : ChildState O cs)
    (L : ChildLog cs) {Γ : Ctx} {τ : Ty} (g : Action S Γ .bool) (body : Action S Γ τ) (ρ : Env Γ)
    (ℓ : ChildLog cs) (α : List (Fin S.length)) (β : Called S)
    (r : τ.denote × ChildLog cs × List (Fin S.length) × Called S)
    (h : cycleEval .fjfj inv R L (.ite g body .abort) ρ ℓ α β = .ok r) :
    ∃ ℓg αg βg, cycleEval .fjfj inv R L g ρ ℓ α β = .ok (1#1, ℓg, αg, βg) ∧
      cycleEval .fjfj inv R L body ρ ℓg αg βg = .ok r := by
  rw [cycleEval_ite, Except.bind_eq_ok] at h
  obtain ⟨⟨v, ℓg, αg, βg⟩, hg, hb⟩ := h
  simp only at hb
  split at hb
  · subst v
    exact ⟨ℓg, αg, βg, hg, hb⟩
  · simp [cycleEval] at hb

/-- Over leaf children, after a rule guarded by `g₁` fired, a rule
guarded by a condition `g₁` excludes fails: the guard of the first left a
log without writes, and the body did not write through port 0 what the
guard read through port 1 (`cycleEval_write0_of_read1`), so the rule's log
spares the reads of the guard's, and the second guard fails or is
false. -/
theorem fails_after_guard (hcs : Module.LeafChildren cs) (R : ChildState O cs) (L : ChildLog cs)
    {g₁ g₂ : Action S [] .bool} {body₁ body₂ : Action S [] .unit}
    (hp₁ : g₁.hasActionCall = false) (hx : Excludes O cs g₁ g₂)
    (r : Ty.unit.denote × ChildLog cs × List (Fin S.length) × Called S)
    (h : cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L (.ite g₁ body₁ .abort) .nil
      ChildLog.empty [] [] = .ok r) :
    (cycleEval .fjfj (Module.childInvokers .fjfj O cs) R (L.append r.2.1) (.ite g₂ body₂ .abort)
      .nil ChildLog.empty [] []).toOption.isNone := by
  obtain ⟨ℓg, αg, βg, hg, hb⟩ := cycleEval_guard R L g₁ body₁ _ _ _ _ _ h
  have hw : r.2.1.SparesReads ℓg := fun k hk => by
    rw [cycleEval_write0_of_read1 R L body₁ _ _ _ _ _ _ _ _ hb k hk,
      cycleEval_write0_of_pure hcs R L g₁ hp₁ _ _ _ _ _ _ _ _ hg k]
    exact Module.Log.write0_empty (cs k)
  rcases h' : cycleEval .fjfj (Module.childInvokers .fjfj O cs) R (L.append r.2.1)
    (.ite g₂ body₂ .abort) .nil ChildLog.empty [] [] with f | r'
  · rfl
  · obtain ⟨ℓg', αg', βg', hg', -⟩ := cycleEval_guard _ _ g₂ body₂ _ _ _ _ _ h'
    exact absurd rfl (hx R L .nil ChildLog.empty [] [] ℓg αg βg hg r.2.1 hw _ _ _ _ hg')

/-- Over leaf children, rules with exclusive guards are exclusive: their
guards never both hold from one log, and after one of them fires the
other's guard fails or is false. -/
theorem exclusive_of_guards (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (hcs : Module.LeafChildren cs) (b : Body S) (i j : Fin b.rules.length)
    (h : b.rules[i].ExclusiveGuards b.rules[j] = true) : Exclusive O cs b i j := by
  unfold Rule.ExclusiveGuards at h
  split at h
  · rename_i g₁ body₁ g₂ body₂ hi hj
    simp only [Bool.and_eq_true, Bool.not_eq_eq_eq_not, Bool.not_true] at h
    obtain ⟨⟨hp₁, hp₂⟩, hd⟩ := h
    have hx := excludes_of_disjoint (O := O) hcs g₁ g₂ hd hp₁ hp₂
    intro R L
    dsimp only
    rw [Action.guard?_eq hi, Action.guard?_eq hj]
    refine ⟨?_, fails_after_guard hcs R L hp₁ hx.1, fails_after_guard hcs R L hp₂ hx.2⟩
    -- From one log: the guards cannot both hold.
    rintro ⟨h₁, h₂⟩
    obtain ⟨r₁, h₁⟩ := Except.exists_ok_of_isSome h₁
    obtain ⟨r₂, h₂⟩ := Except.exists_ok_of_isSome h₂
    obtain ⟨ℓg, αg, βg, hg, -⟩ := cycleEval_guard R L g₁ body₁ _ _ _ _ _ h₁
    obtain ⟨ℓg', αg', βg', hg', -⟩ := cycleEval_guard R L g₂ body₂ _ _ _ _ _ h₂
    exact Action.disjoint_spec hcs hd hp₁ hp₂ R L .nil _ _ _ _ _ _ _ _ _ _ hg hg' rfl
  · cases h

/-- Over leaf children, rules with exclusive guards commute in a
schedule. -/
theorem itemsCommute_of_exclusiveGuards (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (hcs : Module.LeafChildren cs) (b : Body S) (c : String) (i j : Fin b.rules.length)
    (h : b.rules[i].ExclusiveGuards b.rules[j] = true) :
    ItemsCommute O cs b c (.rule i) (.rule j) :=
  itemsCommute_of_exclusive O cs b c i j (exclusive_of_guards O cs hcs b i j h)

end Body

/-! ## Axioms -/

/--
info: 'Tuna.Body.exclusive_of_guards' depends on axioms:
[propext, Classical.choice, Quot.sound]
-/
#guard_msgs (whitespace := lax) in
#print axioms Body.exclusive_of_guards

/--
info: 'Tuna.Body.itemsCommute_of_exclusiveGuards' depends on axioms:
[propext, Classical.choice, Quot.sound]
-/
#guard_msgs (whitespace := lax) in
#print axioms Body.itemsCommute_of_exclusiveGuards

/--
info: 'Tuna.Action.disjoint_spec' depends on axioms:
[propext, Classical.choice, Quot.sound]
-/
#guard_msgs (whitespace := lax) in
#print axioms Action.disjoint_spec

/--
info: 'Tuna.Action.beqHet_spec' depends on axioms:
[propext, Classical.choice, Quot.sound]
-/
#guard_msgs (whitespace := lax) in
#print axioms Action.beqHet_spec

end Tuna
