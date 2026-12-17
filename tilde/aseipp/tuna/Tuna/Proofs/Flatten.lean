-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.FlattenCycle
public import Tuna.Proofs.FlattenKernel

/-!
# Flattening is correct

The two theorems of "Theorems" item 2 of `notes/design.md`, for a design
and its flattening (`Design.flatten`), in `Mode.fjfj`:

- `Design.flatten_tick`: a tick of the flattening from the flattened
  state ends in the flattened state and log, fires the same rules, fails
  the same rules and gives the environment the same results, up to why
  something failed (`TickOut.forget`);
- `Design.flatten_denot`: in the kernel, the flattening starts in the
  flattened initial state, has the same rules by name and in order, and
  firing a rule, calling a method and resetting commute with
  `Design.flatState`, up to why something failed (`Agree`).

The proofs are in `Tuna.Proofs.FlattenCycle` and
`Tuna.Proofs.FlattenKernel`.
-/

@[expose] public section

namespace Tuna

/-- **Flatten, cycle semantics.** A tick of the flattened design from the
flattened state is the tick of the design: it ends in the flattened state
and log, fires the same rules and fails the same rules, and gives the
environment the same results; only why something failed may differ. -/
theorem Design.flatten_tick (D : Design) (O : Oracle) (c : String) (env : TickEnv D.iface)
    (R : D.State O) (resets : String → Bool) :
    (D.flatten.tick .fjfj O c env (D.flatState O R) resets).1 =
        D.flatState O (D.tick .fjfj O c env R resets).1 ∧
      (D.flatten.tick .fjfj O c env (D.flatState O R) resets).2.log =
        D.flatLog (D.tick .fjfj O c env R resets).2.log ∧
      (D.flatten.tick .fjfj O c env (D.flatState O R) resets).2.fired.fired =
        (D.tick .fjfj O c env R resets).2.fired.fired ∧
      (D.flatten.tick .fjfj O c env (D.flatState O R) resets).2.fired.failed.map Prod.fst =
        (D.tick .fjfj O c env R resets).2.fired.failed.map Prod.fst ∧
      (D.flatten.tick .fjfj O c env (D.flatState O R) resets).2.out.forget =
        (D.tick .fjfj O c env R resets).2.out.forget := by
  obtain ⟨h1, h2, h3, h4⟩ := D.top.flatten_tick O c env R D.resets resets
  simp only [Design.tick, Design.flatten, Design.flatState, Design.flatLog]
  revert h1 h2 h3 h4
  generalize D.top.runSchedule .fjfj O c (some env) [] R (Module.Log.empty D.top) = r₂
  generalize D.top.flatten.runSchedule .fjfj O c (some env) [] (D.top.flatState O R)
    (Module.Log.empty D.top.flatten) = r₁
  obtain ⟨L₂, out₂, f₂⟩ := r₂
  obtain ⟨L₁, out₁, f₁⟩ := r₁
  intro h1 h2 h3 h4
  refine ⟨h4, h1, by simpa [Fired.forget] using congrArg Fired.fired h3, ?_, h2⟩
  have := congrArg (fun f : Fired => f.failed.map Prod.fst) h3
  simpa [Fired.forget, Function.comp_def] using this

/-- **Flatten, kernel.** The flattened design starts in the flattened
initial state; it has the same rules, by name and in order; firing a rule,
reading an output and driving an input from a flattened state agree with
the design's, up to why something failed, and end in the flattened state;
so do resets. The oracle's externs are assumed to have no rules of their
own (`Oracle.empty` and `Denot.ofFunction` have none). -/
theorem Design.flatten_denot (D : Design) (O : Oracle) (hO : ∀ e I, (O.denot e I).rules = []) :
    (D.flatten.denot .fjfj O).init = D.flatState O (D.denot .fjfj O).init ∧
      (D.flatten.denot .fjfj O).rules.map Prod.fst = (D.denot .fjfj O).rules.map Prod.fst ∧
      (∀ name s, Agree (fun s₁ s₂ => s₁ = D.flatState O s₂)
        (D.flatten.fire .fjfj O name (D.flatState O s)) (D.fire .fjfj O name s)) ∧
      (∀ m arg s, Agree Eq (D.flatten.callValue .fjfj O m arg (D.flatState O s))
        (D.callValue .fjfj O m arg s)) ∧
      (∀ m arg s, Agree (fun s₁ s₂ => s₁ = D.flatState O s₂)
        (D.flatten.callAction .fjfj O m arg (D.flatState O s)) (D.callAction .fjfj O m arg s)) ∧
      ∀ rs s, D.flatten.reset O rs (D.flatState O s) = D.flatState O (D.reset O rs s) := by
  have hr := D.top.flatten_denot_rules hO
  refine ⟨D.top.flatten_denot_init O, hr.map_fst fun _ _ h => h.1, fun name s => ?_,
    fun m arg s => D.top.flatten_denot_value O m s arg,
    fun m arg s => D.top.flatten_denot_action O m s arg, fun rs s => ?_⟩
  · simp only [Design.fire]
    rcases Forall₂.lookup (δ := D.top.flatten.State O → Except Failure (D.top.flatten.State O))
        (ε := D.top.State O → Except Failure (D.top.State O))
        (R := fun x y => ∀ s, Agree (fun s₁ s₂ => s₁ = D.top.flatState O s₂)
        (x (D.top.flatState O s)) (y s)) hr name with ⟨h1, h2⟩ | ⟨x, y, h1, h2, h3⟩
    · have e1 : (D.flatten.denot .fjfj O).rules.lookup name = none := h1
      have e2 : (D.denot .fjfj O).rules.lookup name = none := h2
      rw [e1, e2]; trivial
    · have e1 : (D.flatten.denot .fjfj O).rules.lookup name = some x := h1
      have e2 : (D.denot .fjfj O).rules.lookup name = some y := h2
      rw [e1, e2]; exact h3 s
  · have := D.top.flatten_denot_reset O rs s
    rw [Module.denot_reset, Module.denot_reset] at this
    exact this

/-- Firing a rule of the flattening from a flattened state agrees with
firing it in the design (`Design.flatten_denot`'s third part), assuming
only that the design's own externs have no rules: for every oracle when
the design has no externs. -/
theorem Design.flatten_fire (D : Design) (O : Oracle)
    (hO : ∀ p e J, (p, e, J) ∈ D.externs → (O.denot e J).rules = []) (name : String)
    (s : D.State O) :
    Agree (fun s₁ s₂ => s₁ = D.flatState O s₂) (D.flatten.fire .fjfj O name (D.flatState O s))
      (D.fire .fjfj O name s) := by
  have hr := D.top.flatten_denot_rules_of hO
  simp only [Design.fire]
  rcases Forall₂.lookup (δ := D.top.flatten.State O → Except Failure (D.top.flatten.State O))
      (ε := D.top.State O → Except Failure (D.top.State O))
      (R := fun x y => ∀ s, Agree (fun s₁ s₂ => s₁ = D.top.flatState O s₂)
      (x (D.top.flatState O s)) (y s)) hr name with ⟨h1, h2⟩ | ⟨x, y, h1, h2, h3⟩
  · have e1 : (D.flatten.denot .fjfj O).rules.lookup name = none := h1
    have e2 : (D.denot .fjfj O).rules.lookup name = none := h2
    rw [e1, e2]; trivial
  · have e1 : (D.flatten.denot .fjfj O).rules.lookup name = some x := h1
    have e2 : (D.denot .fjfj O).rules.lookup name = some y := h2
    rw [e1, e2]; exact h3 s

end Tuna
