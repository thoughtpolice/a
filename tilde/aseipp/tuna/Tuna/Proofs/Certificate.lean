-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Circuit.Compile
public import Tuna.Proofs.Semantics

/-!
# What a certificate for the compiler must say

The compiler to circuits leaves a rule's checks out at the leaves a
certificate names (`Certificate`, `compileItem`). This module says what a
certificate must be right about for the compiler to stay correct
(`Certificate.Sound`), in terms of the cycle semantics and of what a
circuit reads of a leaf:

- A circuit reads a leaf whether or not the semantics lets the read
  happen: a register's or a memory's port-1 read forwards the earlier
  rules' port-0 write, every other read is the leaf on its
  beginning-of-cycle state (`Leaf.relaxed`). A condition that reads only
  computes, from such reads, the value its circuit computes
  (`Action.evalPure`); a rule's condition holds as the circuits see it
  when that value is `1` (`Rule.GuardHolds`).
- A certificate is sound when, after the items it was shown, a rule whose
  condition holds as the circuits see it finds nothing written at every
  leaf the certificate names, and nothing at all at those it writes: then
  the checks it leaves out would have passed (`Certificate.Sound`).

`Certificate.dynamic` names no leaf and is sound at once; the static
conflict analysis (`Certificate.static`) is sound by `Tuna.Proofs.Certify`,
and the compiler is correct under any sound certificate by
`Tuna.Proofs.Compile`.
-/

@[expose] public section

namespace Tuna

/-! ## What a circuit reads of a leaf -/

/-- What a circuit reads of value method `m` of the leaf with the argument
`a`, from the state `R` the cycle started in and the log `L` of the earlier
rules, whether or not the semantics lets the read happen: a register's or
a memory's port-1 read is the earlier rules' port-0 write if there is one
(`RegLog.read1`, `MemLog.forward`), every other read of a register, a
memory, an extern or a reset level is the leaf on its state (`Leaf.value`), and a
childless node's is its method's body on the argument, which may abort
(`none`). -/
def Leaf.relaxed (O : Oracle) : {J : Interface} → (l : Leaf J) → l.State O → l.Log →
    (m : Fin J.values.length) → J.values[m].arg.denote → Option J.values[m].ret.denote
  | _, reg _, R, _, ⟨0, _⟩, _ => some R
  | _, reg _, R, L, ⟨1, _⟩, _ => some (L.wr0.getD R)
  | _, reg _, _, _, ⟨_ + 2, h⟩, _ => absurd h (by simp [Reg.iface])
  | _, mem _, R, _, ⟨0, _⟩, a => some (R a)
  | _, mem _, R, L, ⟨1, _⟩, a => some (MemLog.forward R a L)
  | _, mem _, _, _, ⟨_ + 2, h⟩, _ => absurd h (by simp [Mem.iface])
  | _, extern e J args, R, _, m, a => some ((Leaf.extern e J args).value O R m a)
  | _, rst rs clock, R, _, m, a => some ((Leaf.rst rs clock).value O R m a)
  | _, childless body h, R, _, m, a =>
    match (Module.invoker .fjfj O "" (Leaf.childless body h).toModule).value m a R
        (Module.Log.empty _) (Module.Log.empty _) with
    | .ok (_, v) => some v
    | .error _ => none

/-- What the circuits read of the leaves `leaves`, from the state `R` and
the log `L`: `Leaf.relaxed` at every leaf. -/
def Leaf.relaxedOf (O : Oracle) {S : Scope} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O)
    (L : Body.ChildLog fun j => (leaves j).toModule) :
    (j : Fin S.length) → (m : Fin S[j].2.values.length) → S[j].2.values[m].arg.denote →
      Option S[j].2.values[m].ret.denote :=
  fun j m a => (leaves j).relaxed O (R j) (L j) m a

/-- The value of an action that reads only, with `rd` saying what a value
call returns (`Leaf.relaxedOf`: what the circuits read): `none` where it
aborts, or where `rd` does. An action call, which the action is assumed
not to make, has no value here. -/
def Action.evalPure {S : Scope}
    (rd : (j : Fin S.length) → (m : Fin S[j].2.values.length) → S[j].2.values[m].arg.denote →
      Option S[j].2.values[m].ret.denote) :
    {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Env Γ → Option τ.denote
  | _, _, .const v, _ => some v
  | _, _, .var x, ρ => some (ρ.lookup x)
  | _, _, .abort, _ => none
  | _, _, .let_ _ e body, ρ =>
    match evalPure rd e ρ with
    | none => none
    | some v => evalPure rd body (.cons v ρ)
  | _, _, .seq a b, ρ =>
    match evalPure rd a ρ with
    | none => none
    | some _ => evalPure rd b ρ
  | _, _, .ite c t e, ρ =>
    match evalPure rd c ρ with
    | none => none
    | some v => if v = 1#1 then evalPure rd t ρ else evalPure rd e ρ
  | _, _, .unop op a, ρ =>
    match evalPure rd a ρ with
    | none => none
    | some v => some (op.eval v)
  | _, _, .binop op a b, ρ =>
    match evalPure rd a ρ with
    | none => none
    | some v₁ =>
      match evalPure rd b ρ with
      | none => none
      | some v₂ => some (op.eval v₁ v₂)
  | _, _, .callValue j m arg, ρ =>
    match evalPure rd arg ρ with
    | none => none
    | some v => rd j m v
  | _, _, .callAction _ _ _, _ => none

/-- Whether the rule's condition (`Action.guard?`), if it has one that
reads only, holds as the circuits compute it from the state `R` and the
log `L` of the earlier rules: its value from what the circuits read
(`Action.evalPure` over `Leaf.relaxedOf`) is `1`. A rule without such a
condition holds vacuously. -/
def Rule.GuardHolds (O : Oracle) {S : Scope} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O)
    (L : Body.ChildLog fun j => (leaves j).toModule) (r : Rule S) : Prop :=
  ∀ g body, r.body.guard? = some (g, body) → g.hasActionCall = false →
    g.evalPure (Leaf.relaxedOf O leaves R L) .nil = some 1#1

/-- The log of the cycle semantics after the items `pre` of a schedule of
`body` over the leaves `leaves`, from the state `R` and the empty log, with
`sub` for the leaves' schedules, as `Module.runSchedule` runs them. -/
def Body.logAfter (O : Oracle) {S : Scope} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (body : Body S) (env : TickEnv body.iface)
    (sub : (j : Fin S.length) → (leaves j).State O → (leaves j).Log → (leaves j).Log × Fired)
    (pre : List (SchedItem S body.iface body.rules.length)) :
    Body.ChildLog fun j => (leaves j).toModule :=
  (pre.foldl (fun acc item => body.runItem .fjfj
      (fun j => Module.invoker .fjfj O S[j].1 (leaves j).toModule) sub (some env) [] R item acc)
    (Module.Log.empty (Module.node body fun j => (leaves j).toModule), TickOut.empty _,
      Fired.empty)).1

/-! ## Sound certificates -/

/-- A certificate is sound when what it says holds of the cycle semantics
over any leaves, with any `sub` that does what a leaf's schedule does,
nothing: after the items `pre` of a schedule, run from the empty log
(`Body.logAfter`), a rule whose condition holds as the circuits compute it
(`Rule.GuardHolds`) finds, at every leaf the certificate names for it,
nothing written if the rule calls the leaf (`Module.Log.ReadOnly`), and
nothing at all if it writes it. Then every check the compiler leaves out
would have passed (`Tuna.Proofs.Compile`). -/
def Certificate.Sound (cert : Certificate) : Prop :=
  ∀ {S : Scope} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (body : Body S) (env : TickEnv body.iface)
    (sub : (j : Fin S.length) → (leaves j).State O → (leaves j).Log → (leaves j).Log × Fired),
    (∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty)) →
    ∀ (pre : List (SchedItem S body.iface body.rules.length)) (r : Rule S) (k : Fin S.length),
      cert.says body pre r k = true →
      r.GuardHolds O leaves R (body.logAfter O leaves R env sub pre) →
      (k ∈ r.footprint → (body.logAfter O leaves R env sub pre k).ReadOnly) ∧
        (k ∈ r.writes → body.logAfter O leaves R env sub pre k = Module.Log.empty _)

/-- The certificate that keeps every check names no leaf, and is sound. -/
theorem Certificate.dynamic_sound : Certificate.dynamic.Sound := by
  intro S O leaves R body env sub hsub pre r k h
  exact absurd h Bool.false_ne_true

end Tuna
