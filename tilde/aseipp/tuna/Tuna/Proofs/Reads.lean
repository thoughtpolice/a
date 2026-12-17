-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Equiv
public import Tuna.Opt.Local
public import Tuna.Flat.Basic
public import Tuna.Proofs.Schedule

/-!
# Independent rules

Why independent rules commute (`Rule.Independent`), in `Mode.fjfj`: two
rules that share only instances they both read run each as it would have
without the other over leaf children (`Module.LeafChildren`), and their
logs append in either order (`Body.itemsCommute_of_independent`). This
generalizes `Body.itemsCommute_of_disjoint`, whose proof it follows:

- at every instance, one of two independent rules does not call it, or
  neither writes it (`Rule.independent_spec`);
- a leaf's value calls only read (`Module.invoker_readsOnly`), and over
  such invokers, after a rule that shares with it only instances neither
  writes, an action runs as before (`Body.cycleEval_append_independent`):
  it depends on the earlier rules' log at the instances it writes and on
  its writes only at those it reads, and the rule's log is empty or
  writes nothing there;
- so each rule runs as it would have without the other, and their logs,
  empty or read-only (`Log.ReadOnly`) at each child, append in either
  order (`Body.ChildLog.append_comm_of_readOnly`), since reads only
  accumulate.

The facts about logs, invokers and runs these rest on are general, and
are in `Tuna.Proofs.Semantics` ("Register logs" to "Module logs",
"Invokers whose reads only read", "Frames").
-/
@[expose] public section

namespace Tuna

/-! ## Independent rules -/

namespace Action

variable {S : Scope}

/-- At every instance, one of two independent actions does not call it,
or neither writes it. -/
theorem independent_spec {Γ τ Γ' τ'} {a : Action S Γ τ} {b : Action S Γ' τ'}
    (h : a.Independent b = true) (j : Fin S.length) :
    j ∉ a.instances ∨ j ∉ b.instances ∨ (j ∉ a.writes ∧ j ∉ b.writes) := by
  unfold Action.Independent at h
  simp only [List.all_eq_true, Bool.or_eq_true, Bool.not_eq_eq_eq_not, Bool.not_true,
    Bool.and_eq_true, List.contains_eq_mem, decide_eq_false_iff_not] at h
  grind

/-- Independence of actions is symmetric. -/
theorem independent_comm {Γ τ Γ' τ'} (a : Action S Γ τ) (b : Action S Γ' τ') :
    a.Independent b = b.Independent a := by
  unfold Action.Independent
  apply Bool.eq_iff_iff.mpr
  simp only [List.all_eq_true, Bool.or_eq_true, Bool.not_eq_eq_eq_not, Bool.not_true,
    Bool.and_eq_true, List.contains_eq_mem, decide_eq_false_iff_not]
  grind

end Action

namespace Rule

variable {S : Scope}

/-- At every instance, one of two independent rules does not call it, or
neither writes it. -/
theorem independent_spec {r₁ r₂ : Rule S} (h : r₁.Independent r₂ = true) (j : Fin S.length) :
    j ∉ r₁.body.instances ∨ j ∉ r₂.body.instances ∨
      (j ∉ r₁.body.writes ∧ j ∉ r₂.body.writes) :=
  Action.independent_spec h j

/-- Independence is symmetric. -/
theorem independent_comm (r₁ r₂ : Rule S) : r₁.Independent r₂ = r₂.Independent r₁ :=
  Action.independent_comm r₁.body r₂.body

/-- Disjoint rules are independent. -/
theorem independent_of_disjoint {r₁ r₂ : Rule S} (h : r₁.Disjoint r₂ = true) :
    r₁.Independent r₂ = true := by
  unfold Rule.Disjoint Rule.footprint at h
  unfold Rule.Independent Action.Independent
  simp only [List.all_eq_true, Bool.or_eq_true] at h ⊢
  grind

end Rule

/-! ## Independent rules commute -/

namespace Body

variable {S : Scope}

-- `S[j]'j.isLt`, not `S[j]`: `S[j]` proves its bound by a tactic, whose
-- proof Lean abstracts into an auxiliary theorem, and the first one here
-- is made in a (private) proof body above, which this statement would
-- then mention.
/-- Two independent rules over leaf children commute: each runs as it
would have without the other, and their logs, empty or read-only at each
child, append in either order. -/
theorem itemsCommute_of_independent (O : Oracle)
    (cs : (j : Fin S.length) → Module (S[j]'j.isLt).2)
    (hcs : Module.LeafChildren cs) (b : Body S) (c : String) (i j : Fin b.rules.length)
    (h : b.rules[i].Independent b.rules[j] = true) :
    ItemsCommute O cs b c (.rule i) (.rule j) := by
  have hd := Rule.independent_spec h
  have hd' := Rule.independent_spec (by rwa [Rule.independent_comm] at h)
  have hinv : ∀ k, (Module.childInvokers .fjfj O cs k).ReadsOnly :=
    fun k => Module.invoker_readsOnly .fjfj O _ (cs k) (hcs k)
  unfold ItemsCommute
  intro env path R ⟨L, out, fired⟩
  dsimp only
  rcases hx : cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L b.rules[i].body .nil
      ChildLog.empty [] [] with f₁ | ⟨v₁, ℓ₁, α₁, β₁⟩ <;>
    rcases hy : cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L b.rules[j].body .nil
      ChildLog.empty [] [] with f₂ | ⟨v₂, ℓ₂, α₂, β₂⟩
  · -- both fail
    simp only [runItem, hx, hy, true_and]
    exact Fired.perm_fail_fail _ _ _ _ _
  · -- `i` fails and `j` fires: `i` fails after `j` too
    have h₂ := cycleEval_append_independent .fjfj _ hinv R L L _ _ hd' hy
    simp only [runItem, hx, hy, h₂, true_and]
    exact Fired.Perm.refl _
  · -- `i` fires and `j` fails: `j` fails after `i` too
    have h₁ := cycleEval_append_independent .fjfj _ hinv R L L _ _ hd hx
    simp only [runItem, hx, hy, h₁, true_and]
    exact Fired.Perm.refl _
  · -- both fire, each as it would have alone
    have h₁ := cycleEval_append_independent .fjfj _ hinv R L L _ _ hd hx
    have h₂ := cycleEval_append_independent .fjfj _ hinv R L L _ _ hd' hy
    simp only [runItem, hx, hy, h₁, h₂, true_and]
    refine ⟨?_, Fired.perm_fire_fire _ _ _⟩
    apply ChildLog.append_comm_of_readOnly
    intro k
    rcases hd k with hk | hk | ⟨hk, hk'⟩
    · exact .inl (cycleEval_empty_outside .fjfj _ R L _ hx k hk)
    · exact .inr (.inl (cycleEval_empty_outside .fjfj _ R L _ hy k hk))
    · exact .inr (.inr
        ⟨cycleEval_dropReads_outside_writes .fjfj _ hinv R L _ _ _ _ _ _ _ _ _ hx k hk,
          cycleEval_dropReads_outside_writes .fjfj _ hinv R L _ _ _ _ _ _ _ _ _ hy k hk'⟩)

end Body

/-! ## Axioms -/

/--
info: 'Tuna.Body.itemsCommute_of_independent' depends on axioms:
[propext, Classical.choice, Quot.sound]
-/
#guard_msgs (whitespace := lax) in
#print axioms Body.itemsCommute_of_independent

/--
info: 'Tuna.Module.invoker_readsOnly' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Module.invoker_readsOnly

end Tuna
