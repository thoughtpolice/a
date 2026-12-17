-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.Certificate
public import Tuna.Proofs.Compile
public import Tuna.Proofs.Guard

/-!
# The static conflict analysis is a sound certificate

The compiler to circuits may leave a rule's checks out at the leaves the
static conflict analysis names (`Certificate.static`, `Body.skipCheck`):
every earlier item of the schedule that calls such a leaf is a rule that
is independent of the rule (`Rule.Independent`), or whose guard excludes
the rule's (`Rule.ExclusiveGuards`) with no port-0 write between the two
of a leaf both guards read through port 1, or one of the environment's
items whose method body is independent of the rule's
(`Action.Independent`). This module proves that this
certificate is sound (`Certificate.static_sound`, `Certificate.Sound` in
`Tuna.Proofs.Certificate`), in `Mode.fjfj`, over the leaves of a flat
module:

- a condition that reads only and succeeds in the cycle semantics
  computes its value from what the circuits read of the leaves
  (`Action.evalPure_of_cycleEval`): a leaf's value call returns its
  `Leaf.relaxed` read (`Leaf.relaxed_of_value`); that value depends on the
  reads at the condition's value calls only (`Action.evalPure_congr`), and
  two conditions `Action.disjoint` tells apart are never both `1` from
  reads that agree at the calls they share (`Action.disjoint_evalPure`,
  the analogue of `Action.disjoint_spec` for the circuits' reads);
- what the circuits read of a leaf depends on the earlier rules' log
  through its port-0 write only, for a read through port 1 only
  (`Module.Log.port0`, `Leaf.relaxed_port0`), and an item of a schedule
  keeps that write wherever it makes no call of action method 0
  (`Body.cycleEval_port0`, `Body.runItems_port0`);
- an item either leaves the cycle's log as it was or appends the log of a
  run of an action that calls what the item calls (`Body.runItem_log`), so
  it leaves the log as it was at every leaf it does not call
  (`Body.runItem_outside`);
- `Body.skipCheck`, item by item (`Body.skipCheck_step`,
  `Body.skipCheck_sound`): an item that does not call the leaf keeps the
  log there; an independent rule, or one of the environment's items
  independent of the later rule, writes nothing there if the later rule
  calls it, and does not call it if the later rule writes it
  (`Body.independent_step`, by `Body.cycleEval_dropReads_outside_writes`);
  a rule whose guard excludes
  the later rule's does not fire when the later rule's condition holds as
  the circuits see it, since its own guard would then have held from the
  same reads (`Body.cycleEval_guard`), and no item between the two changed
  what both guards read through port 1.
-/

@[expose] public section

namespace Tuna

/-! ## What a leaf's value call returns -/

namespace Leaf

variable {O : Oracle}

/-- Every leaf is a leaf of a flat module (`Module.toLeaf?`). -/
theorem toModule_toLeaf?_isSome {J : Interface} : (l : Leaf J) → l.toModule.toLeaf?.isSome = true
  | reg _ => rfl
  | mem _ => rfl
  | extern _ _ _ => rfl
  | rst _ _ => rfl
  | childless _ h => by simp [Leaf.toModule, Module.toLeaf?, h]

/-- A value call of a leaf that succeeds returns what the circuits read of
it (`Leaf.relaxed`). -/
theorem relaxed_of_value (name : String) {J : Interface} (l : Leaf J) (R : l.State O)
    (L ℓ ℓ' : l.Log) (m : Fin J.values.length) (x : J.values[m].arg.denote)
    (v : J.values[m].ret.denote)
    (h : (Module.invoker .fjfj O name l.toModule).value m x R L ℓ = .ok (ℓ', v)) :
    l.relaxed O R L m x = some v := by
  cases l with
  | reg r =>
    -- `R` through port 0, the earlier rules' port-0 write or `R` through port 1
    ports m <;>
      simp only [Leaf.toModule, Module.invoker, Module.regInvoker, RegLog.read0,
        RegLog.read1] at h <;>
      split_ok h <;> cases h <;> rfl
  | mem mm =>
    -- likewise at the address, port 1 forwarding by address
    ports m <;>
      simp only [Leaf.toModule, Module.invoker, Module.memInvoker, MemLog.read0,
        MemLog.read1] at h <;>
      split_ok h <;> cases h <;> rfl
  | extern e I args =>
    -- the oracle's value method, which succeeded
    simp only [Leaf.toModule, Module.invoker, Module.externInvoker] at h
    split_ok h
    split_ok h
    rename_i hv
    cases h
    simp only [Leaf.relaxed, Leaf.value, hv]
  | rst rs clock =>
    -- the level, which the read returns whatever the logs
    simp only [Leaf.toModule, Module.invoker, Leaf.rstInvoker_value] at h
    cases h
    rfl
  | childless body hb =>
    -- the method's body, whose logs over the empty scope are all the same
    obtain rfl : L = Module.Log.empty _ := funext fun j => j.elim0
    obtain rfl : ℓ = Module.Log.empty _ := funext fun j => j.elim0
    simp only [Leaf.relaxed]
    simp only [Leaf.toModule, Module.invoker] at h ⊢
    split_ok h
    cases h
    rfl

end Leaf

/-! ## What a condition computes from the circuits' reads -/

namespace Action

variable {S : Scope}

/-- A run of an action without action calls over the leaves' invokers
that succeeds computes, from what the circuits read of the leaves
(`Leaf.relaxedOf`), the value it returned. -/
theorem evalPure_of_cycleEval (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O)
    (L : Body.ChildLog fun j => (leaves j).toModule) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : Body.ChildLog fun j => (leaves j).toModule) (α : List (Fin S.length))
      (β : List (Fin S.length × Nat)) (v : τ.denote)
      (ℓ' : Body.ChildLog fun j => (leaves j).toModule)
      (α' : List (Fin S.length)) (β' : List (Fin S.length × Nat)), a.hasActionCall = false →
      Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) R L a ρ
        ℓ α β = .ok (v, ℓ', α', β') →
      a.evalPure (Leaf.relaxedOf O leaves R L) ρ = some v := by
  intro ρ ℓ α β v ℓ' α' β' hp h
  fun_induction Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule)
    R L a ρ ℓ α β generalizing ℓ' α' β'
  all_goals try grind [Action.evalPure, Action.hasActionCall]
  -- A value call: the leaf returns what the circuits read of it.
  rename_i ha _ ℓj r hv ih
  cases h
  simp only [Action.hasActionCall] at hp
  simp only [Action.evalPure, ih _ _ _ _ hp ha, Leaf.relaxedOf,
    Leaf.relaxed_of_value _ _ _ _ _ _ _ _ _ hv]

/-- A condition's value depends on what the reads return at its value
calls only. -/
theorem evalPure_congr
    {rd rd' : (j : Fin S.length) → (m : Fin S[j].2.values.length) →
      S[j].2.values[m].arg.denote → Option S[j].2.values[m].ret.denote}
    {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) (ρ : Env Γ)
    (h : ∀ j m, (j, m.val) ∈ a.valueCalls → rd j m = rd' j m) :
    a.evalPure rd ρ = a.evalPure rd' ρ := by
  have sub : ∀ {l l' : List (Fin S.length × Nat)}, (∀ c, c ∈ l → c ∈ l') →
      (∀ j m, (j, m.val) ∈ l' → rd j m = rd' j m) → ∀ j m, (j, m.val) ∈ l → rd j m = rd' j m :=
    fun hl h j m hm => h j m (hl _ hm)
  induction a with
  | const | var | abort => rfl
  | let_ x e b ihe ihb =>
    simp only [evalPure, ihe ρ (sub (by simp [valueCalls]; grind) h)]
    cases evalPure rd' e ρ <;> simp only [ihb _ (sub (by simp [valueCalls]; grind) h)]
  | seq a b iha ihb =>
    simp only [evalPure, iha ρ (sub (by simp [valueCalls]; grind) h),
      ihb ρ (sub (by simp [valueCalls]; grind) h)]
  | ite c t e ihc iht ihe =>
    simp only [evalPure, ihc ρ (sub (by simp [valueCalls]; grind) h),
      iht ρ (sub (by simp [valueCalls]; grind) h), ihe ρ (sub (by simp [valueCalls]; grind) h)]
  | unop op a ih => simp only [evalPure, ih ρ (sub (by simp [valueCalls]) h)]
  | binop op a b iha ihb =>
    simp only [evalPure, iha ρ (sub (by simp [valueCalls]; grind) h),
      ihb ρ (sub (by simp [valueCalls]; grind) h)]
  | callValue i m arg ih =>
    simp only [evalPure, ih ρ (sub (by simp [valueCalls]; grind) h),
      h i m (by simp [valueCalls])]
  | callAction i m arg => rfl

/-- A conjunction that is `1` has both conjuncts `1`. -/
theorem evalPure_and_eq_one
    {rd : (j : Fin S.length) → (m : Fin S[j].2.values.length) →
      S[j].2.values[m].arg.denote → Option S[j].2.values[m].ret.denote}
    {Γ : Ctx} {a b : Action S Γ .bool} {ρ : Env Γ}
    (h : (binop .and a b).evalPure rd ρ = some 1#1) :
    a.evalPure rd ρ = some 1#1 ∧ b.evalPure rd ρ = some 1#1 := by
  simp only [evalPure] at h
  rcases hva : evalPure rd a ρ with _ | va <;> rcases hvb : evalPure rd b ρ with _ | vb <;>
    simp only [hva, hvb, reduceCtorEq, Option.some.injEq, Binop.eval] at h
  obtain ⟨rfl, rfl⟩ := Ty.bool_and_eq_one h
  exact ⟨rfl, rfl⟩

/-- A disjunction that is `1` has a disjunct `1`. -/
theorem evalPure_or_eq_one
    {rd : (j : Fin S.length) → (m : Fin S[j].2.values.length) →
      S[j].2.values[m].arg.denote → Option S[j].2.values[m].ret.denote}
    {Γ : Ctx} {a b : Action S Γ .bool} {ρ : Env Γ}
    (h : (binop .or a b).evalPure rd ρ = some 1#1) :
    a.evalPure rd ρ = some 1#1 ∨ b.evalPure rd ρ = some 1#1 := by
  simp only [evalPure] at h
  rcases hva : evalPure rd a ρ with _ | va <;> rcases hvb : evalPure rd b ρ with _ | vb <;>
    simp only [hva, hvb, reduceCtorEq, Option.some.injEq, Binop.eval] at h
  rcases Ty.bool_or_eq_one h with rfl | rfl
  · exact .inl rfl
  · exact .inr rfl

/-- A comparison with a bound (`Action.compareBound?`) makes the value
calls of the expression it bounds: the other operand is a constant. -/
theorem compareBound?_valueCalls {Γ : Ctx} {σ₁ σ₂ : Ty} {neg : Bool} {op : Binop σ₁ σ₂ .bool}
    {a : Action S Γ σ₁} {b : Action S Γ σ₂} {τ : Ty} {e : Action S Γ τ} {lo hi : Nat}
    (h : compareBound? neg op a b = some ⟨τ, e, lo, hi⟩) :
    (binop op a b).valueCalls = e.valueCalls := by
  unfold compareBound? at h
  cases neg <;> simp only [Bool.false_eq_true, ↓reduceIte] at h <;>
    split at h <;> (try split at h) <;> (try cases h) <;>
    obtain rfl := const?_eq_some ‹_› <;>
    simp [valueCalls]

/-- An atom with a bound (`Action.bound?`) makes the value calls of the
expression it bounds. -/
theorem bound?_valueCalls {Γ : Ctx} {g : Action S Γ .bool} {τ : Ty} {a : Action S Γ τ}
    {lo hi : Nat} (h : g.bound? = some ⟨τ, a, lo, hi⟩) : g.valueCalls = a.valueCalls := by
  unfold bound? at h
  split at h
  · exact compareBound?_valueCalls h
  · split at h
    · exact compareBound?_valueCalls h
    · cases h
  · cases h

/-- A comparison with a bound (`Action.compareBound?`), negated if `neg`,
that is `1` has the expression it bounds valued in the interval. -/
theorem compareBound?_evalPure
    {rd : (j : Fin S.length) → (m : Fin S[j].2.values.length) →
      S[j].2.values[m].arg.denote → Option S[j].2.values[m].ret.denote}
    {Γ : Ctx} {σ₁ σ₂ : Ty} {neg : Bool} {op : Binop σ₁ σ₂ .bool}
    {a : Action S Γ σ₁} {b : Action S Γ σ₂} {τ : Ty} {e : Action S Γ τ} {lo hi : Nat}
    (h : compareBound? neg op a b = some ⟨τ, e, lo, hi⟩) {ρ : Env Γ} {v : Ty.bool.denote}
    (hg : (binop op a b).evalPure rd ρ = some v) (hv : (bif neg then ~~~v else v) = 1#1) :
    ∃ x : τ.denote, e.evalPure rd ρ = some x ∧ lo ≤ x.toNat ∧ x.toNat ≤ hi := by
  unfold compareBound? at h
  cases neg <;>
    simp only [Bool.false_eq_true, ↓reduceIte, Bool.cond_false, Bool.cond_true] at h hv <;>
    split at h <;> (try split at h) <;> (try cases h) <;>
    obtain rfl := const?_eq_some ‹_›
  -- The value of the other operand, what the comparison says of it, and
  -- that it is below `2 ^ n`.
  all_goals
    simp only [evalPure] at hg
    split at hg
    · cases hg
    · rename_i x hx
      simp only [Option.some.injEq] at hg
      subst hg
      refine ⟨x, hx, ?_⟩
      simp only [Binop.eval] at hv
      first
      | have hh := Ty.ofBool_eq_one hv
      | have hh := Ty.not_ofBool_eq_one hv
      simp only [beq_iff_eq, BitVec.ult, BitVec.ule, decide_eq_true_eq, decide_eq_false_iff_not,
        Nat.not_lt, Nat.not_le] at hh
      have := x.isLt
      try subst hh
      omega

/-- An atom with a bound (`Action.bound?`) that is `1` has the expression
it bounds valued in the interval. -/
theorem bound?_evalPure
    {rd : (j : Fin S.length) → (m : Fin S[j].2.values.length) →
      S[j].2.values[m].arg.denote → Option S[j].2.values[m].ret.denote}
    {Γ : Ctx} {g : Action S Γ .bool} {τ : Ty} {a : Action S Γ τ} {lo hi : Nat}
    (h : g.bound? = some ⟨τ, a, lo, hi⟩) {ρ : Env Γ} (hg : g.evalPure rd ρ = some 1#1) :
    ∃ x : τ.denote, a.evalPure rd ρ = some x ∧ lo ≤ x.toNat ∧ x.toNat ≤ hi := by
  unfold bound? at h
  split at h
  · exact compareBound?_evalPure h hg rfl
  · split at h
    · simp only [evalPure] at hg
      split at hg
      · cases hg
      · rename_i v hv
        simp only [Option.some.injEq] at hg
        exact compareBound?_evalPure h hv hg
    · cases h
  · cases h

/-- Conditions that `Action.disjoint` tells apart never both hold, from
reads that agree at the value calls they share. -/
theorem disjoint_evalPure {Γ : Ctx} (g₁ g₂ : Action S Γ .bool) (h : g₁.disjoint g₂ = true)
    {rd₁ rd₂ : (j : Fin S.length) → (m : Fin S[j].2.values.length) →
      S[j].2.values[m].arg.denote → Option S[j].2.values[m].ret.denote}
    (ρ : Env Γ) (h₁ : g₁.evalPure rd₁ ρ = some 1#1) (h₂ : g₂.evalPure rd₂ ρ = some 1#1)
    (hrd : ∀ j m, (j, m.val) ∈ g₁.valueCalls → (j, m.val) ∈ g₂.valueCalls → rd₁ j m = rd₂ j m) :
    False := by
  fun_induction Action.disjoint g₁ g₂
  rename_i ihl ihr
  simp only [Bool.or_eq_true] at h
  rcases h with (((h | h) | h) | h) | h
  -- `not a` and `a`: `a` reads the same from both, so it is `1` and not `1`.
  · split at h
    · obtain ⟨-, he⟩ := Action.beqHet_spec _ _ h
      have := eq_of_heq he
      subst this
      rw [evalPure_congr (rd' := rd₂) _ ρ fun j m hm => hrd j m hm hm] at h₁
      revert h₁
      simp only [evalPure, h₂, Unop.eval]
      decide
    · cases h
  -- `b` and `not b`, likewise.
  · split at h
    · obtain ⟨-, he⟩ := Action.beqHet_spec _ _ h
      have := eq_of_heq he
      subst this
      rw [evalPure_congr (rd' := rd₂) _ ρ fun j m hm => hrd j m hm hm] at h₁
      revert h₂
      simp only [evalPure, h₁, Unop.eval]
      decide
    · cases h
  -- Two atoms that bound one expression by disjoint intervals: it reads
  -- the same from both, so its value is in both.
  · split at h
    · rename_i hb₁ hb₂
      simp only [Bool.and_eq_true, Bool.or_eq_true, decide_eq_true_eq] at h
      obtain ⟨hab, hd⟩ := h
      obtain ⟨hτ, he⟩ := Action.beqHet_spec _ _ hab
      cases hτ
      have := eq_of_heq he
      subst this
      obtain ⟨x, hx, hx₁, hx₂⟩ := bound?_evalPure hb₁ h₁
      obtain ⟨y, hy, hy₁, hy₂⟩ := bound?_evalPure hb₂ h₂
      rw [evalPure_congr (rd' := rd₂) _ ρ fun j m hm =>
        hrd j m (bound?_valueCalls hb₁ ▸ hm) (bound?_valueCalls hb₂ ▸ hm), hy] at hx
      cases hx
      omega
    · cases h
  -- `g₁` is a conjunction, one of whose conjuncts is told apart from `g₂`,
  -- or a disjunction, both of whose disjuncts are.
  · split at h
    · obtain ⟨ha, hb⟩ := evalPure_and_eq_one h₁
      simp only [Bool.or_eq_true] at h
      rcases h with h | h
      · exact ihl.1 h ha h₂ fun j m h₁ h₂ => hrd j m (List.mem_append_left _ h₁) h₂
      · exact ihl.2 h hb h₂ fun j m h₁ h₂ => hrd j m (List.mem_append_right _ h₁) h₂
    · simp only [Bool.and_eq_true] at h
      rcases evalPure_or_eq_one h₁ with ha | hb
      · exact ihl.1 h.1 ha h₂ fun j m h₁ h₂ => hrd j m (List.mem_append_left _ h₁) h₂
      · exact ihl.2 h.2 hb h₂ fun j m h₁ h₂ => hrd j m (List.mem_append_right _ h₁) h₂
    · cases h
  -- `g₂` is a conjunction or a disjunction, likewise.
  · split at h
    · obtain ⟨ha, hb⟩ := evalPure_and_eq_one h₂
      simp only [Bool.or_eq_true] at h
      rcases h with h | h
      · exact ihr.1 h h₁ ha fun j m h₁ h₂ => hrd j m h₁ (List.mem_append_left _ h₂)
      · exact ihr.2 h h₁ hb fun j m h₁ h₂ => hrd j m h₁ (List.mem_append_right _ h₂)
    · simp only [Bool.and_eq_true] at h
      rcases evalPure_or_eq_one h₂ with ha | hb
      · exact ihr.1 h.1 h₁ ha fun j m h₁ h₂ => hrd j m h₁ (List.mem_append_left _ h₂)
      · exact ihr.2 h.2 h₁ hb fun j m h₁ h₂ => hrd j m h₁ (List.mem_append_right _ h₂)
    · cases h

end Action

/-! ## Port-0 writes -/

namespace Module

/-- The log's write through port 0 alone: a register's or a memory's
`wr0`, and nothing at an extern, a reset level or a node, which have no
port 0. What a
port-1 read returns depends on the earlier rules' log through it only
(`Leaf.relaxed_port0`). -/
def Log.port0 : {I : Interface} → {M : Module I} → M.Log → M.Log
  | _, reg _, l => (⟨false, false, RegLog.wr0 l, none⟩ : RegLog _)
  | _, mem _, l => (⟨false, false, MemLog.wr0 l, none⟩ : MemLog _)
  | _, extern _ _ _, _ => ExternLog.empty
  | _, rst _ _, _ => ()
  | _, node _ children, _ => Log.empty (node _ children)

/-- Logs with the same writes have the same port-0 write. -/
theorem Log.port0_eq_of_dropReads {I : Interface} {M : Module I} {l l' : M.Log}
    (h : l.dropReads = l'.dropReads) : l.port0 = l'.port0 := by
  cases M with
  | reg _ => simp only [Log.port0]; rw [(RegLog.dropReads_eq_iff.mp h).1]
  | mem _ => simp only [Log.port0]; rw [(MemLog.dropReads_eq_iff.mp h).1]
  | extern _ _ _ | rst _ _ | node _ _ => rfl

/-- Appending a log without a port-0 write keeps the port-0 write. -/
theorem Log.port0_append {I : Interface} {M : Module I} {L ℓ : M.Log}
    (h : ℓ.port0 = (Log.empty M).port0) : (L.append ℓ).port0 = L.port0 := by
  cases M with
  | reg _ =>
    have h0 : RegLog.wr0 ℓ = none := congrArg RegLog.wr0 h
    simp only [Log.port0, Log.append, RegLog.append]
    rw [h0]
    rfl
  | mem _ =>
    have h0 : MemLog.wr0 ℓ = none := congrArg MemLog.wr0 h
    simp only [Log.port0, Log.append, MemLog.append]
    rw [h0]
    rfl
  | extern _ _ _ | rst _ _ | node _ _ => rfl

variable {O : Oracle}

/-- A value call keeps the port-0 write of the rule's log. -/
theorem value_port0 {I : Interface} (M : Module I) (name : String) (m : Fin I.values.length)
    (v : I.values[m].arg.denote) (R : M.State O) (L ℓ ℓ' : M.Log) (r : I.values[m].ret.denote)
    (h : (invoker .fjfj O name M).value m v R L ℓ = .ok (ℓ', r)) : ℓ'.port0 = ℓ.port0 := by
  cases M with
  | reg _ =>
    exact Log.port0_eq_of_dropReads
      ((regInvoker_readsOnly O name _).value_dropReads _ _ _ _ _ _ _ h)
  | mem _ =>
    exact Log.port0_eq_of_dropReads
      ((memInvoker_readsOnly O name _).value_dropReads _ _ _ _ _ _ _ h)
  | extern _ _ _ | rst _ _ | node _ _ => rfl

/-- An action call of a method other than 0 keeps the port-0 write of the
rule's log: a register's or a memory's `wr1` sets `wr1` only. -/
theorem action_port0 {I : Interface} (M : Module I) (name : String) (m : Fin I.actions.length)
    (v : I.actions[m].arg.denote) (R : M.State O) (L ℓ ℓ' : M.Log)
    (h : (invoker .fjfj O name M).action m v R L ℓ = .ok ℓ') (hm : m.val ≠ 0) :
    ℓ'.port0 = ℓ.port0 := by
  cases M with
  | reg _ =>
    ports m
    · exact absurd rfl hm
    · simp only [invoker, regInvoker, RegLog.write1] at h
      split_ok h
      cases h
      rfl
  | mem _ =>
    ports m
    · exact absurd rfl hm
    · simp only [invoker, memInvoker, MemLog.write1] at h
      split_ok h
      cases h
      rfl
  | extern _ _ _ | rst _ _ | node _ _ => rfl

end Module

namespace Leaf

variable {O : Oracle}

/-- What the circuits read of a leaf depends on the earlier rules' log
through its port-0 write only, and only for a read through port 1. -/
theorem relaxed_port0 {J : Interface} (l : Leaf J) (R : l.State O) (L L' : l.Log)
    (m : Fin J.values.length) (x : J.values[m].arg.denote)
    (h : m.val = 1 → Module.Log.port0 L = Module.Log.port0 L') :
    l.relaxed O R L m x = l.relaxed O R L' m x := by
  cases l with
  | reg r =>
    ports m
    · rfl
    · have h0 := congrArg RegLog.wr0
        (show (Module.Log.port0 (M := .reg r) L : RegLog r.ty) = Module.Log.port0 L' from h rfl)
      change RegLog.wr0 L = RegLog.wr0 L' at h0
      simp only [Leaf.relaxed, h0]
  | mem mm =>
    ports m
    · rfl
    · have h0 := congrArg MemLog.wr0
        (show (Module.Log.port0 (M := .mem mm) L : MemLog mm) = Module.Log.port0 L' from h rfl)
      change MemLog.wr0 L = MemLog.wr0 L' at h0
      simp only [Leaf.relaxed, MemLog.forward, h0]
  | extern _ _ _ | rst _ _ | childless _ _ => rfl

end Leaf

namespace Action

variable {S : Scope} {Γ : Ctx} {τ : Ty}

/-- The instances an action writes through port 0 are those it calls
action method 0 of. -/
theorem mem_writesPort0 (a : Action S Γ τ) (j : Fin S.length) :
    j ∈ a.writesPort0 ↔ (j, 0) ∈ a.actionCalls := by
  simp only [writesPort0, List.mem_map, List.mem_filter, beq_iff_eq]
  grind

/-- The instances an action reads through port 1 are those it calls value
method 1 of. -/
theorem mem_readsPort1 (a : Action S Γ τ) (j : Fin S.length) :
    j ∈ a.readsPort1 ↔ (j, 1) ∈ a.valueCalls := by
  simp only [readsPort1, List.mem_map, List.mem_filter, beq_iff_eq]
  grind

end Action

namespace Body

variable {S : Scope} {O : Oracle}

/-- An action keeps the port-0 write of the rule's log at every instance
whose action method 0 it does not call. -/
theorem cycleEval_port0 {cs : (j : Fin S.length) → Module S[j].2} (R : ChildState O cs)
    (L : ChildLog cs) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog cs) (α : List (Fin S.length)) (β : List (Fin S.length × Nat))
      (v : τ.denote) (ℓ' : ChildLog cs) (α' : List (Fin S.length))
      (β' : List (Fin S.length × Nat)),
      cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (cs j)) R L a ρ ℓ α β =
        .ok (v, ℓ', α', β') →
      ∀ j, (j, 0) ∉ a.actionCalls → (ℓ' j).port0 = (ℓ j).port0 := by
  intro ρ ℓ α β v ℓ' α' β' h
  fun_induction cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (cs j)) R L a ρ ℓ α β
    generalizing ℓ' α' β'
  all_goals try grind [cycleEval, Action.actionCalls]
  -- A value call keeps the port-0 write at its callee.
  · rename_i ha _ _ _ hv ih
    cases h
    have := Module.value_port0 _ _ _ _ _ _ _ _ _ hv
    have := ih _ _ _ _ ha
    grind [Action.actionCalls]
  -- An action call keeps it if it is not of method 0.
  · rename_i ha _ _ hv ih
    cases h
    have := Module.action_port0 _ _ _ _ _ _ _ _ hv
    have := ih _ _ _ _ ha
    grind [Action.actionCalls]

end Body

/-! ## Items of a schedule -/

namespace Body

variable {S : Scope} {O : Oracle}

/-- An item of a schedule leaves the cycle's log as it was, or appends to
it the log of a run of an action from the empty log that calls the
instances the item may call and writes through port 0 those it may: a
rule's body, or a method's body for the environment's items. A
sub-instance's schedule does nothing when `sub` does nothing. -/
theorem runItem_log {cs : (j : Fin S.length) → Module S[j].2} (mode : Mode) (body : Body S)
    (inv : (j : Fin S.length) → Invoker O (cs j))
    (sub : (j : Fin S.length) → (cs j).State O → (cs j).Log → (cs j).Log × Fired)
    (hsub : ∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty)) (env : Option (TickEnv body.iface))
    (path : List String) (R : ChildState O cs) (it : SchedItem S body.iface body.rules.length)
    (acc : ChildLog cs × TickOut body.iface × Fired) :
    (body.runItem mode inv sub env path R it acc).1 = acc.1 ∨
      ∃ (Γ : Ctx) (τ : Ty) (a : Action S Γ τ) (ρ : Env Γ) (v : τ.denote) (ℓ : ChildLog cs)
        (α : List (Fin S.length)) (β : List (Fin S.length × Nat)),
        a.instances = body.itemInstances it ∧ a.writes = body.itemWrites it ∧
        a.writesPort0 = body.itemWritesPort0 it ∧
        cycleEval mode inv R acc.1 a ρ ChildLog.empty [] [] = .ok (v, ℓ, α, β) ∧
        (body.runItem mode inv sub env path R it acc).1 = acc.1.append ℓ := by
  obtain ⟨L, out, fired⟩ := acc
  cases it with
  | rule i =>
    simp only [runItem]
    split
    · exact .inl rfl
    · rename_i h
      exact .inr ⟨_, _, _, _, _, _, _, _, rfl, rfl, rfl, h, rfl⟩
  | inst j => exact .inl (by simp only [runItem, hsub, updateAt_self])
  | value m =>
    cases env with
    | none => exact .inl rfl
    | some e =>
      simp only [runItem]
      split
      · exact .inl rfl
      · rename_i h
        simp only [cycleValue] at h
        split_ok h
        split_ok h
        cases h
        exact .inr ⟨_, _, _, _, _, _, _, _, rfl, rfl, rfl, by assumption, rfl⟩
  | action m =>
    cases env with
    | none => exact .inl rfl
    | some e =>
      simp only [runItem]
      split
      · exact .inl rfl
      · split
        · exact .inl rfl
        · rename_i h
          simp only [cycleAction] at h
          split_ok h
          cases h
          exact .inr ⟨_, _, _, _, _, _, _, _, rfl, rfl, rfl, by assumption, rfl⟩

/-- An item leaves the cycle's log as it was at every instance it does not
call. -/
theorem runItem_outside {cs : (j : Fin S.length) → Module S[j].2} (mode : Mode) (body : Body S)
    (inv : (j : Fin S.length) → Invoker O (cs j))
    (sub : (j : Fin S.length) → (cs j).State O → (cs j).Log → (cs j).Log × Fired)
    (hsub : ∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty)) (env : Option (TickEnv body.iface))
    (path : List String) (R : ChildState O cs) (it : SchedItem S body.iface body.rules.length)
    (acc : ChildLog cs × TickOut body.iface × Fired) (k : Fin S.length)
    (hk : k ∉ body.itemInstances it) :
    (body.runItem mode inv sub env path R it acc).1 k = acc.1 k := by
  rcases runItem_log mode body inv sub hsub env path R it acc with
    h | ⟨Γ, τ, a, ρ, v, ℓ, α, β, hi, -, -, ha, h⟩
  · rw [h]
  · rw [h]
    have := cycleEval_frame mode inv R acc.1 a ρ ChildLog.empty [] [] v ℓ α β ha k (hi ▸ hk)
    simp only [ChildLog.append, this, ChildLog.empty, Module.Log.append_empty]

/-- An item keeps the port-0 write of the cycle's log at every instance it
does not write through port 0. -/
theorem runItem_port0 {cs : (j : Fin S.length) → Module S[j].2} (body : Body S)
    (sub : (j : Fin S.length) → (cs j).State O → (cs j).Log → (cs j).Log × Fired)
    (hsub : ∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty)) (env : Option (TickEnv body.iface))
    (path : List String) (R : ChildState O cs) (it : SchedItem S body.iface body.rules.length)
    (acc : ChildLog cs × TickOut body.iface × Fired) (z : Fin S.length)
    (hz : z ∉ body.itemWritesPort0 it) :
    ((body.runItem .fjfj (fun j => Module.invoker .fjfj O S[j].1 (cs j)) sub env path R it
      acc).1 z).port0 = (acc.1 z).port0 := by
  rcases runItem_log .fjfj body _ sub hsub env path R it acc with
    h | ⟨Γ, τ, a, ρ, v, ℓ, α, β, -, -, hw, ha, h⟩
  · rw [h]
  · rw [h]
    exact Module.Log.port0_append (cycleEval_port0 R acc.1 a _ _ _ _ _ _ _ _ ha z
      (by rw [← Action.mem_writesPort0, hw]; exact hz))

/-- Items that do not write an instance through port 0 keep the port-0
write of the cycle's log there. -/
theorem runItems_port0 {cs : (j : Fin S.length) → Module S[j].2} (body : Body S)
    (sub : (j : Fin S.length) → (cs j).State O → (cs j).Log → (cs j).Log × Fired)
    (hsub : ∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty)) (env : Option (TickEnv body.iface))
    (path : List String) (R : ChildState O cs) (z : Fin S.length) :
    ∀ (items : List (SchedItem S body.iface body.rules.length))
      (acc : ChildLog cs × TickOut body.iface × Fired),
      (∀ it ∈ items, z ∉ body.itemWritesPort0 it) →
      ((items.foldl (fun acc item => body.runItem .fjfj
          (fun j => Module.invoker .fjfj O S[j].1 (cs j)) sub env path R item acc) acc).1
        z).port0 = (acc.1 z).port0
  | [], _, _ => rfl
  | it :: rest, acc, h => by
    rw [List.foldl_cons, runItems_port0 body sub hsub env path R z rest _
      fun it' hit' => h it' (List.mem_cons_of_mem _ hit'),
      runItem_port0 body sub hsub env path R it acc z (h it (by simp))]

end Body

/-! ## The static conflict analysis -/

namespace Body

variable {S : Scope}

/-- An action independent of the rule `r` (`Action.Independent`), run
after the earlier items, keeps what `r` must find at `k`: it writes
nothing at `k` if `r` calls `k`, and does not call `k` if `r` writes it.
This is the step for an independent rule and for the environment's items
alike. -/
theorem independent_step {O : Oracle} {cs : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (inv : (j : Fin S.length) → Invoker O (cs j)) (hinv : ∀ j, (inv j).ReadsOnly)
    (R : ChildState O cs) (L : ChildLog cs) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) (ρ : Env Γ)
    {v : τ.denote} {ℓ : ChildLog cs} {α : List (Fin S.length)} {β : Called S}
    (ha : cycleEval mode inv R L a ρ ChildLog.empty [] [] = .ok (v, ℓ, α, β)) (r : Rule S)
    (hind : a.Independent r.body = true) (k : Fin S.length)
    (h₁ : k ∈ r.footprint → (L k).ReadOnly) (h₂ : k ∈ r.writes → L k = Module.Log.empty _) :
    (k ∈ r.footprint → ((L.append ℓ) k).ReadOnly) ∧
      (k ∈ r.writes → (L.append ℓ) k = Module.Log.empty _) := by
  dsimp only [ChildLog.append]
  by_cases hka : k ∈ a.instances
  · have := List.all_eq_true.mp hind k hka
    simp only [List.contains_eq_mem, Bool.or_eq_true, Bool.not_eq_eq_eq_not,
      Bool.not_true, decide_eq_false_iff_not, Bool.and_eq_true] at this
    rcases this with hnr | ⟨hwa, hwr⟩
    · exact ⟨fun h => absurd h hnr,
        fun h => absurd (Action.mem_instances_of_mem_writes h) hnr⟩
    · refine ⟨fun hf => ?_, fun h => absurd h hwr⟩
      have hro : (ℓ k).ReadOnly := by
        have := cycleEval_dropReads_outside_writes mode _ hinv R L _ _ _ _ _ _ _ _ _ ha k hwa
        unfold Module.Log.ReadOnly
        rw [this]
        rfl
      unfold Module.Log.ReadOnly
      rw [Module.Log.dropReads_append_of_readOnly hro]
      exact h₁ hf
  · rw [cycleEval_frame mode _ R L _ _ _ _ _ _ _ _ _ ha k hka]
    simp only [ChildLog.empty, Module.Log.append_empty]
    exact ⟨h₁, h₂⟩

/-- One item of `Body.skipCheck`: an item that does not call `k`, or that
`Body.certifies` does not hinder the rule `r`, keeps what `r` must find at
`k` (nothing written if `r` calls `k`, nothing at all if it writes it),
as long as `r`'s condition holds, as the circuits compute it, after the
item and the rest of the items before `r`. An independent rule, or one of
the environment's items independent of `r`, writes nothing at `k` if `r`
calls it, and does not call it if `r` writes it (`independent_step`); a
rule whose guard excludes `r`'s does not fire, since the two guards read
the same at the port-1 reads they share. -/
theorem skipCheck_step (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (body : Body S) (env : TickEnv body.iface)
    (sub : (j : Fin S.length) → (leaves j).State O → (leaves j).Log → (leaves j).Log × Fired)
    (hsub : ∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty))
    (it : SchedItem S body.iface body.rules.length)
    (rest : List (SchedItem S body.iface body.rules.length)) (r : Rule S) (k : Fin S.length)
    (acc₀ : (ChildLog fun j => (leaves j).toModule) × TickOut body.iface × Fired)
    (hc : (!(body.itemInstances it).contains k || body.certifies it rest r) = true)
    (h₁ : k ∈ r.footprint → (acc₀.1 k).ReadOnly)
    (h₂ : k ∈ r.writes → acc₀.1 k = Module.Log.empty _)
    (hg : r.GuardHolds O leaves R ((it :: rest).foldl (fun acc item => body.runItem .fjfj
      (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
      acc₀).1) :
    (k ∈ r.footprint → ((body.runItem .fjfj
        (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R it
        acc₀).1 k).ReadOnly) ∧
      (k ∈ r.writes → (body.runItem .fjfj
        (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R it
        acc₀).1 k = Module.Log.empty _) := by
  have hinv : ∀ j, (Module.invoker .fjfj O S[j].1 (leaves j).toModule).ReadsOnly :=
    fun j => Module.invoker_readsOnly .fjfj O _ _ (leaves j).toModule_toLeaf?_isSome
  cases hk : (body.itemInstances it).contains k
  -- The item does not call `k`: the log there is as it was.
  · rw [runItem_outside .fjfj body _ sub hsub _ _ R it acc₀ k (by simpa using hk)]
    exact ⟨h₁, h₂⟩
  simp only [hk, Bool.not_true, Bool.false_or] at hc
  cases it with
  | rule i =>
    simp only [certifies, Bool.or_eq_true, Bool.and_eq_true] at hc
    obtain ⟨L, out, fired⟩ := acc₀
    rcases hc with hind | ⟨hex, hall⟩
    -- An independent rule (`independent_step`).
    · simp only [runItem]
      split
      · exact ⟨h₁, h₂⟩
      · rename_i hrun
        exact independent_step .fjfj _ hinv R L _ _ hrun r hind k h₁ h₂
    -- A rule whose guard excludes `r`'s: it does not fire, since its guard
    -- and `r`'s would both hold, from reads that agree where both read.
    · have hnf : ∀ res, cycleEval .fjfj
          (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) R L body.rules[i].body
          .nil ChildLog.empty [] [] ≠ .ok res := by
        intro res hrun
        unfold Rule.ExclusiveGuards at hex
        split at hex
        · rename_i gi bi gr br hgi hgr
          simp only [Bool.and_eq_true, Bool.not_eq_eq_eq_not, Bool.not_true] at hex
          obtain ⟨⟨hpi, hpr⟩, hd⟩ := hex
          rw [Action.guard?_eq hgi] at hrun
          obtain ⟨ℓg, αg, βg, hgrun, -⟩ := cycleEval_guard R L gi bi _ _ _ _ _ hrun
          refine Action.disjoint_evalPure gi gr hd .nil
            (Action.evalPure_of_cycleEval O leaves R L gi _ _ _ _ _ _ _ _ hpi hgrun)
            (hg gr br hgr hpr) fun j m hj₁ hj₂ => funext fun x => ?_
          refine Leaf.relaxed_port0 _ _ _ _ _ _ fun hm => ?_
          have hs : j ∈ body.rules[i].sharedForwardReads r := by
            unfold Rule.sharedForwardReads
            rw [hgi, hgr]
            simp only [List.mem_filter, Action.mem_readsPort1, List.contains_eq_mem,
              decide_eq_true_eq]
            exact ⟨hm ▸ hj₁, hm ▸ hj₂⟩
          refine (runItems_port0 body sub hsub (some env) [] R j (.rule i :: rest) (L, out, fired)
            fun h hh hz => ?_).symm
          have := List.all_eq_true.mp (List.all_eq_true.mp hall h hh) j hz
          simp only [Fin.getElem_fin, List.contains_eq_mem, Bool.not_eq_eq_eq_not, Bool.not_true,
            decide_eq_false_iff_not] at this
          exact this hs
        · cases hex
      simp only [runItem]
      split
      · exact ⟨h₁, h₂⟩
      · rename_i hrun
        exact absurd hrun (hnf _)
  | inst _ => simp [certifies] at hc
  -- One of the environment's items, independent of `r` (`independent_step`).
  | value m | action m =>
    simp only [certifies] at hc
    rcases runItem_log .fjfj body _ sub hsub (some env) [] R _ acc₀ with
      h | ⟨Γ, τ, a, ρ, v, ℓ, α, β, hi, hw, -, ha, h⟩
    · rw [h]
      exact ⟨h₁, h₂⟩
    · rw [h]
      refine independent_step .fjfj _ hinv R acc₀.1 a ρ ha r ?_ k h₁ h₂
      simp only [itemInstances, itemWrites] at hi hw
      unfold Action.Independent
      rw [hi, hw]
      exact hc

/-- `Body.skipCheck` item by item (`skipCheck_step`): after the items it
checked, run from a log that held what the rule `r` must find at `k`, the
log still holds it, if `r`'s condition holds as the circuits compute it
after them. -/
theorem skipCheck_sound (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (body : Body S) (env : TickEnv body.iface)
    (sub : (j : Fin S.length) → (leaves j).State O → (leaves j).Log → (leaves j).Log × Fired)
    (hsub : ∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty)) (r : Rule S) (k : Fin S.length) :
    ∀ (pre : List (SchedItem S body.iface body.rules.length))
      (acc₀ : (ChildLog fun j => (leaves j).toModule) × TickOut body.iface × Fired),
      body.skipCheck pre r k = true →
      (k ∈ r.footprint → (acc₀.1 k).ReadOnly) →
      (k ∈ r.writes → acc₀.1 k = Module.Log.empty _) →
      r.GuardHolds O leaves R (pre.foldl (fun acc item => body.runItem .fjfj
        (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
        acc₀).1 →
      (k ∈ r.footprint → ((pre.foldl (fun acc item => body.runItem .fjfj
        (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
        acc₀).1 k).ReadOnly) ∧
        (k ∈ r.writes → (pre.foldl (fun acc item => body.runItem .fjfj
          (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item
          acc) acc₀).1 k = Module.Log.empty _)
  | [], _, _, h₁, h₂, _ => ⟨h₁, h₂⟩
  | it :: rest, acc₀, hs, h₁, h₂, hg => by
    simp only [skipCheck, Bool.and_eq_true] at hs
    have ⟨h₁', h₂'⟩ := skipCheck_step O leaves R body env sub hsub it rest r k acc₀ hs.1 h₁ h₂ hg
    exact skipCheck_sound O leaves R body env sub hsub r k rest _ hs.2 h₁' h₂' hg

end Body

/-- The static conflict analysis (`Body.skipCheck`) is a sound
certificate for the compiler. -/
theorem Certificate.static_sound : Certificate.static.Sound := by
  intro S O leaves R body env sub hsub pre r k hs hg
  exact Body.skipCheck_sound O leaves R body env sub hsub r k pre _ hs (fun _ => rfl)
    (fun _ => rfl) hg

/-! ## The compiler, as it is used

`Design.compile` compiles under `Flags.optimized`, whose certificate is
the static one, so Kôika's Theorem 2 holds of it: `Design.compileWith_step`
and its companions (`Tuna.Proofs.Compile`) with `Certificate.static_sound`,
whatever the one-hot merge and the fold do to the circuits. -/

/-- **The compiler is correct** (Kôika's Theorem 2): for a design `D` that
compiles to `C` (`Design.compile`, which every flattened design does) and
an oracle whose externs are total (`Oracle.Total`), evaluating the
circuits of clock `c` from the state `R` with the environment `env` and
the resets `resets` gives the state that a tick of the cycle semantics in
`Mode.fjfj` commits, though the checks the static conflict analysis
certifies are left out. -/
theorem Design.compile_step {D : Design} {C : Compiled D} (hC : D.compile = some C) {O : Oracle}
    (hO : O.TotalOn D) (c : String) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) :
    C.step O c env resets R = (D.tick .fjfj O c env R resets).1 :=
  Design.compileWith_step (f := .optimized) Certificate.static_sound hC hO c env resets R

/-- What the environment sees of a tick is what the circuits compute,
under the hypotheses of `Design.compile_step`. -/
theorem Design.compile_outputs {D : Design} {C : Compiled D} (hC : D.compile = some C)
    {O : Oracle} (hO : O.TotalOn D) (c : String) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) :
    C.outputs O c env resets R = (D.tick .fjfj O c env R resets).2.out.observe :=
  Design.compileWith_outputs (f := .optimized) Certificate.static_sound hC hO c env resets R

/-- The rules whose `fire` wires are `1` are the rules that fire in the
tick, and the others are those that fail, each in schedule order, under
the hypotheses of `Design.compile_step`. -/
theorem Design.compile_fired {D : Design} {C : Compiled D} (hC : D.compile = some C)
    {O : Oracle} (hO : O.TotalOn D) (c : String) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) :
    ((C.fired O c env resets R).filter (·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.fired ∧
      ((C.fired O c env resets R).filter (!·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.failed.map (·.1) :=
  Design.compileWith_fired (f := .optimized) Certificate.static_sound hC hO c env resets R

end Tuna
