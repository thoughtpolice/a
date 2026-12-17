-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Opt.Local
public import Tuna.Proofs.Assume

/-!
# Calls merged across exclusive branches

Why `Opt.liftCalls` is sound (`Tuna.Opt.Lift`, "Calls merged across
exclusive branches" in `notes/design.md`), in `Mode.fjfj`: a tick
equivalence over leaf children (`Opt.liftCalls_tickEquiv`,
`Opt.liftCalls_sameFired`) and a kernel equivalence over any children
(`Opt.liftCalls_kernelEquiv`).

- `if c then j.m(x) else j.m(y)` and `j.m(if c then x else y)` run alike,
  step for step, in either semantics, mode and children
  (`Opt.ite_callAction_cycle`, `Opt.ite_callValue_cycle` and their kernel
  forms): `c`, then the argument of the branch taken, then the call.
- A unit action runs as the sequence of its items (`Action.seqs_items_cycle`),
  and a sequence of two lists as the first then the second
  (`Action.seqs_append_cycle`).
- Where a condition holds (`Opt.Holds`, `Opt.KHolds`: run again, it gives
  its value and changes nothing but β), a conditional on it runs as the
  branch it picks, and so does a call on a multiplexer by it; so the
  merged branches run as the branch the condition picks
  (`Opt.mergeItems_cycle`, `Opt.mergeItems_eval`), since each part of
  them evaluates the condition first and then runs that branch's part.
- A condition without action calls that ran holds from the log it left
  (`Opt.Holds.of_run`, the stability rule of `Tuna.Proofs.Assume`), and
  every part of the merged branches starts by evaluating it
  (`Opt.StartsWith`), so evaluating it once more in front changes nothing
  (`Opt.StartsWith.ite_self_cycle`): the merged branches run as the
  conditional (`Opt.mergeIte_cycleEquivOn`, `Opt.mergeIte_evalEquiv`).
-/

@[expose] public section

namespace Tuna

/-! ## Sequences -/

namespace Action

variable {S : Scope}

theorem asCall?_some {Γ : Ctx} {τ : Ty} {a : Action S Γ τ} {j : Fin S.length}
    {m : Fin S[j].2.actions.length} {x : Action S Γ S[j].2.actions[m].arg}
    (h : a.asCall? = some ⟨j, m, x⟩) : HEq a (callAction j m x : Action S Γ .unit) := by
  cases a with
  | callAction j' m' x' =>
    simp only [asCall?, Option.some.injEq] at h
    cases h
    rfl
  | _ => simp [asCall?] at h

theorem actionArg?_some {Γ : Ctx} {τ : Ty} {a : Action S Γ τ} {j : Fin S.length}
    {m : Fin S[j].2.actions.length} {y : Action S Γ S[j].2.actions[m].arg}
    (h : a.actionArg? j m = some y) : HEq a (callAction j m y : Action S Γ .unit) := by
  cases a with
  | callAction j' m' y' =>
    simp only [actionArg?] at h
    split at h
    · rename_i hj
      subst hj
      simp only at h
      split at h
      · rename_i hm
        subst hm
        cases h
        rfl
      · cases h
    · cases h
  | _ => simp [actionArg?] at h

theorem valueArg?_some {Γ : Ctx} {τ : Ty} {a : Action S Γ τ} {j : Fin S.length}
    {m : Fin S[j].2.values.length} {y : Action S Γ S[j].2.values[m].arg}
    (h : a.valueArg? j m = some y) :
    HEq a (callValue j m y : Action S Γ S[j].2.values[m].ret) := by
  cases a with
  | callValue j' m' y' =>
    simp only [valueArg?] at h
    split at h
    · rename_i hj
      subst hj
      simp only at h
      split at h
      · rename_i hm
        subst hm
        cases h
        rfl
      · cases h
    · cases h
  | _ => simp [valueArg?] at h

theorem items_ne_nil {Γ : Ctx} (a : Action S Γ .unit) : a.items ≠ [] := by
  fun_induction items a <;> simp_all

theorem seqs_startsWith {Γ : Ctx} {P : Action S Γ .unit → Prop}
    (hseq : ∀ a b, P a → P (seq a b)) :
    ∀ {xs : List (Action S Γ .unit)}, xs ≠ [] → (∀ x ∈ xs, P x) → P (seqs xs)
  | [], h, _ => absurd rfl h
  | [x], _, hx => hx x (by simp)
  | x :: y :: ys, _, hx => hseq _ _ (hx x (by simp))

section Cycle

variable {O : Oracle} {children : (j : Fin S.length) → Module S[j].2} (mode : Mode)
  (inv : (j : Fin S.length) → Invoker O (children j)) (R : Body.ChildState O children)
  (L : Body.ChildLog children)

theorem seqs_cons_cycle {Γ : Ctx} (x : Action S Γ .unit) (xs : List (Action S Γ .unit))
    (ρ : Env Γ) (ℓ : Body.ChildLog children) (α : List (Fin S.length))
    (β : List (Fin S.length × Nat)) :
    Body.cycleEval mode inv R L (seqs (x :: xs)) ρ ℓ α β =
      (Body.cycleEval mode inv R L x ρ ℓ α β).bind fun r =>
        Body.cycleEval mode inv R L (seqs xs) ρ r.2.1 r.2.2.1 r.2.2.2 := by
  cases xs with
  | nil =>
    simp only [seqs, skip, Body.cycleEval]
    rcases Body.cycleEval mode inv R L x ρ ℓ α β with _ | ⟨v, _, _, _⟩
    · rfl
    · simp only [Except.bind]
      rw [BitVec.eq_nil v]
      rfl
  | cons y ys =>
    rw [seqs, Body.cycleEval_seq]
    simp

theorem seqs_append_cycle {Γ : Ctx} (xs ys : List (Action S Γ .unit)) (ρ : Env Γ) :
    ∀ (ℓ : Body.ChildLog children) (α : List (Fin S.length)) (β : List (Fin S.length × Nat)),
      Body.cycleEval mode inv R L (seqs (xs ++ ys)) ρ ℓ α β =
        (Body.cycleEval mode inv R L (seqs xs) ρ ℓ α β).bind fun r =>
          Body.cycleEval mode inv R L (seqs ys) ρ r.2.1 r.2.2.1 r.2.2.2 := by
  induction xs with
  | nil => intro ℓ α β; rfl
  | cons x xs ih =>
    intro ℓ α β
    rw [List.cons_append, seqs_cons_cycle, seqs_cons_cycle]
    rcases Body.cycleEval mode inv R L x ρ ℓ α β with _ | ⟨v, ℓ', α', β'⟩
    · rfl
    · exact ih ℓ' α' β'

theorem seqs_append_cons_cycle {Γ : Ctx} (xs : List (Action S Γ .unit)) (k : Action S Γ .unit)
    (ys : List (Action S Γ .unit)) (ρ : Env Γ) (ℓ : Body.ChildLog children)
    (α : List (Fin S.length)) (β : List (Fin S.length × Nat)) :
    Body.cycleEval mode inv R L (seqs (xs ++ k :: ys)) ρ ℓ α β =
      (Body.cycleEval mode inv R L (seqs xs) ρ ℓ α β).bind fun r =>
        (Body.cycleEval mode inv R L k ρ r.2.1 r.2.2.1 r.2.2.2).bind fun r' =>
          Body.cycleEval mode inv R L (seqs ys) ρ r'.2.1 r'.2.2.1 r'.2.2.2 := by
  rw [seqs_append_cycle]
  congr 1
  funext r
  rw [seqs_cons_cycle]

theorem seqs_items_cycle {Γ : Ctx} (a : Action S Γ .unit) (ρ : Env Γ)
    (ℓ : Body.ChildLog children) (α : List (Fin S.length)) (β : List (Fin S.length × Nat)) :
    Body.cycleEval mode inv R L (seqs a.items) ρ ℓ α β = Body.cycleEval mode inv R L a ρ ℓ α β := by
  fun_induction items a generalizing ℓ α β with
  | case1 a b iha ihb =>
    rw [seqs_append_cycle, Body.cycleEval_seq, iha]
    congr 1
    funext r
    exact ihb _ _ _
  | case2 a _ => rfl

end Cycle

section Kernel

variable (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2) (s : Body.State subs)

theorem seqs_cons_eval {Γ : Ctx} (x : Action S Γ .unit) (xs : List (Action S Γ .unit))
    (ρ : Env Γ) (α : Body.Written subs) (β : Body.Called S) :
    Body.eval mode subs s (seqs (x :: xs)) ρ α β =
      (Body.eval mode subs s x ρ α β).bind fun r =>
        Body.eval mode subs s (seqs xs) ρ r.2.1 r.2.2 := by
  cases xs with
  | nil =>
    simp only [seqs, skip, Body.eval]
    rcases Body.eval mode subs s x ρ α β with _ | ⟨v, _, _⟩
    · rfl
    · simp only [Except.bind]
      rw [BitVec.eq_nil v]
      rfl
  | cons y ys =>
    rw [seqs, Body.eval_seq]
    simp

theorem seqs_append_eval {Γ : Ctx} (xs ys : List (Action S Γ .unit)) (ρ : Env Γ) :
    ∀ (α : Body.Written subs) (β : Body.Called S),
      Body.eval mode subs s (seqs (xs ++ ys)) ρ α β =
        (Body.eval mode subs s (seqs xs) ρ α β).bind fun r =>
          Body.eval mode subs s (seqs ys) ρ r.2.1 r.2.2 := by
  induction xs with
  | nil => intro α β; rfl
  | cons x xs ih =>
    intro α β
    rw [List.cons_append, seqs_cons_eval, seqs_cons_eval]
    rcases Body.eval mode subs s x ρ α β with _ | ⟨v, α', β'⟩
    · rfl
    · exact ih α' β'

theorem seqs_append_cons_eval {Γ : Ctx} (xs : List (Action S Γ .unit)) (k : Action S Γ .unit)
    (ys : List (Action S Γ .unit)) (ρ : Env Γ) (α : Body.Written subs) (β : Body.Called S) :
    Body.eval mode subs s (seqs (xs ++ k :: ys)) ρ α β =
      (Body.eval mode subs s (seqs xs) ρ α β).bind fun r =>
        (Body.eval mode subs s k ρ r.2.1 r.2.2).bind fun r' =>
          Body.eval mode subs s (seqs ys) ρ r'.2.1 r'.2.2 := by
  rw [seqs_append_eval]
  congr 1
  funext r
  rw [seqs_cons_eval]

theorem seqs_items_eval {Γ : Ctx} (a : Action S Γ .unit) (ρ : Env Γ) (α : Body.Written subs)
    (β : Body.Called S) :
    Body.eval mode subs s (seqs a.items) ρ α β = Body.eval mode subs s a ρ α β := by
  fun_induction items a generalizing α β with
  | case1 a b iha ihb =>
    rw [seqs_append_eval, Body.eval_seq, iha]
    congr 1
    funext r
    exact ihb _ _
  | case2 a _ => rfl

end Kernel

end Action

/-! ## The merged branches, syntactically -/

namespace Opt

variable {S : Scope}

theorem findCall_some {Γ : Ctx} {j : Fin S.length} {m : Fin S[j].2.actions.length} :
    ∀ {es pre post : List (Action S Γ .unit)} {y : Action S Γ S[j].2.actions[m].arg},
      findCall j m es = some (pre, y, post) → es = pre ++ .callAction j m y :: post
  | [], _, _, _, h => by simp [findCall] at h
  | e :: es, pre, post, y, h => by
    simp only [findCall] at h
    split at h
    · rename_i y' hy
      simp only [Option.some.injEq, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl, rfl⟩ := h
      simp [eq_of_heq (Action.actionArg?_some hy)]
    · rw [Option.map_eq_some_iff] at h
      obtain ⟨⟨pre', y', post'⟩, h', he⟩ := h
      simp only [Prod.mk.injEq] at he
      obtain ⟨rfl, rfl, rfl⟩ := he
      simp [findCall_some h']

/-- An action that evaluates `c` before anything else: a conditional on
`c`, or a sequence or an action call whose first part does. Every part
of the merged branches is one (`mergeItems_startsWith`). -/
inductive StartsWith {Γ : Ctx} (c : Action S Γ .bool) : {τ : Ty} → Action S Γ τ → Prop
  | ite {τ : Ty} (t e : Action S Γ τ) : StartsWith c (.ite c t e)
  | seq {τ : Ty} {a : Action S Γ .unit} (b : Action S Γ τ) :
      StartsWith c a → StartsWith c (.seq a b)
  | callAction (j : Fin S.length) (m : Fin S[j].2.actions.length)
      {arg : Action S Γ S[j].2.actions[m].arg} :
      StartsWith c arg → StartsWith c (.callAction j m arg)

theorem mergeItems_startsWith {Γ : Ctx} (c : Action S Γ .bool) :
    ∀ (ts acc es : List (Action S Γ .unit)), ∀ x ∈ mergeItems c acc ts es, StartsWith c x := by
  intro ts
  induction ts with
  | nil =>
    intro acc es x hx
    simp only [mergeItems] at hx
    split at hx
    · simp at hx
    · simp only [List.mem_singleton] at hx
      subst hx
      exact .ite _ _
  | cons t ts ih =>
    intro acc es x hx
    simp only [mergeItems] at hx
    split at hx
    · split at hx
      · simp only [List.mem_append, List.mem_cons] at hx
        rcases hx with hx | hx | hx
        · split at hx
          · simp at hx
          · simp only [List.mem_singleton] at hx
            subst hx
            exact .ite _ _
        · subst hx
          exact .callAction _ _ (.ite _ _)
        · exact ih _ _ x hx
      · exact ih _ _ x hx
    · exact ih _ _ x hx

theorem mergeItems_ne_nil {Γ : Ctx} (c : Action S Γ .bool) :
    ∀ (ts acc es : List (Action S Γ .unit)), acc ≠ [] ∨ ts ≠ [] → mergeItems c acc ts es ≠ [] := by
  intro ts
  induction ts with
  | nil =>
    intro acc es h
    simp only [ne_eq, not_true_eq_false, or_false] at h
    simp only [mergeItems]
    split
    · rename_i hE
      simp only [Bool.and_eq_true, List.isEmpty_iff] at hE
      exact absurd hE.1 h
    · simp
  | cons t ts ih =>
    intro acc es _
    simp only [mergeItems]
    split
    · split
      · simp
      · exact ih _ _ (.inl (by simp))
    · exact ih _ _ (.inl (by simp))

theorem seqs_merge_startsWith {Γ : Ctx} (c : Action S Γ .bool) {ts : List (Action S Γ .unit)}
    (es : List (Action S Γ .unit)) (hts : ts ≠ []) :
    StartsWith c (Action.seqs (mergeItems c [] ts es)) :=
  Action.seqs_startsWith (fun _ b h => .seq b h) (mergeItems_ne_nil c ts [] es (.inr hts))
    (mergeItems_startsWith c ts [] es)

/-! ## Within a cycle -/

/-- A conditional whose branches call one action method runs as the call
on the multiplexer of the arguments, step for step. -/
theorem ite_callAction_cycle {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j))
    (R : Body.ChildState O children) (L : Body.ChildLog children) {Γ : Ctx}
    (c : Action S Γ .bool) (j : Fin S.length) (m : Fin S[j].2.actions.length)
    (x y : Action S Γ S[j].2.actions[m].arg) (ρ : Env Γ) (ℓ : Body.ChildLog children)
    (α : List (Fin S.length)) (β : List (Fin S.length × Nat)) :
    Body.cycleEval mode inv R L (.ite c (.callAction j m x) (.callAction j m y)) ρ ℓ α β =
      Body.cycleEval mode inv R L (.callAction j m (.ite c x y)) ρ ℓ α β := by
  simp only [Body.cycleEval_ite, Body.cycleEval_callAction]
  rcases Body.cycleEval mode inv R L c ρ ℓ α β with _ | ⟨v, ℓ', α', β'⟩
  · rfl
  · simp only [Except.bind]
    split <;> rfl

/-- A conditional whose branches call one value method runs as the call
on the multiplexer of the arguments, step for step. -/
theorem ite_callValue_cycle {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j))
    (R : Body.ChildState O children) (L : Body.ChildLog children) {Γ : Ctx}
    (c : Action S Γ .bool) (j : Fin S.length) (m : Fin S[j].2.values.length)
    (x y : Action S Γ S[j].2.values[m].arg) (ρ : Env Γ) (ℓ : Body.ChildLog children)
    (α : List (Fin S.length)) (β : List (Fin S.length × Nat)) :
    Body.cycleEval mode inv R L (.ite c (.callValue j m x) (.callValue j m y)) ρ ℓ α β =
      Body.cycleEval mode inv R L (.callValue j m (.ite c x y)) ρ ℓ α β := by
  simp only [Body.cycleEval_ite, Body.cycleEval_callValue_mode]
  rcases Body.cycleEval mode inv R L c ρ ℓ α β with _ | ⟨v, ℓ', α', β'⟩
  · rfl
  · simp only [Except.bind]
    split <;> rfl

theorem ite_callAction_cycleEquiv {Γ : Ctx} (c : Action S Γ .bool) (j : Fin S.length)
    (m : Fin S[j].2.actions.length) (x y : Action S Γ S[j].2.actions[m].arg) :
    Action.CycleEquiv (.ite c (.callAction j m x) (.callAction j m y))
      (.callAction j m (.ite c x y)) := by
  intro O children inv R L ρ ℓ α β
  rw [ite_callAction_cycle]
  exact Action.CycleEquiv.refl _ O children inv R L ρ ℓ α β

theorem ite_callValue_cycleEquiv {Γ : Ctx} (c : Action S Γ .bool) (j : Fin S.length)
    (m : Fin S[j].2.values.length) (x y : Action S Γ S[j].2.values[m].arg) :
    Action.CycleEquiv (.ite c (.callValue j m x) (.callValue j m y))
      (.callValue j m (.ite c x y)) := by
  intro O children inv R L ρ ℓ α β
  rw [ite_callValue_cycle]
  exact Action.CycleEquiv.refl _ O children inv R L ρ ℓ α β

section Holds

-- `S[j]'j.isLt`, as in `Tuna.Proofs.Assume`.
variable {O : Oracle} {cs : (j : Fin S.length) → Module (S[j]'j.isLt).2}
  {R : Body.ChildState O cs} {L : Body.ChildLog cs} {Γ : Ctx} {c : Action S Γ .bool} {b : Bool}
  {ρ : Env Γ}

/-- Where `c` holds, a conditional on it runs as the branch it picks. -/
theorem ite_holds {ℓ : Body.ChildLog cs} (h : Holds R L c b ρ ℓ) {τ : Ty} (t e : Action S Γ τ)
    (α : List (Fin S.length)) (β : Body.Called S) :
    Agree Action.SameRun
      (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L (.ite c t e) ρ ℓ α β)
      (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L (if b then t else e)
        ρ ℓ α β) := by
  obtain ⟨β', hc⟩ := h ℓ (Body.ChildLog.Marks.refl ℓ) α β
  rw [Body.cycleEval_ite, hc]
  cases b
  · exact Action.cycleEval_beta _ _ _ e ρ ℓ α β' β
  · exact Action.cycleEval_beta _ _ _ t ρ ℓ α β' β

/-- Where `c` holds, a call on a multiplexer by it runs as the call on the
argument it picks. -/
theorem callAction_ite_holds {ℓ : Body.ChildLog cs} (h : Holds R L c b ρ ℓ) (j : Fin S.length)
    (m : Fin S[j].2.actions.length) (x y : Action S Γ S[j].2.actions[m].arg)
    (α : List (Fin S.length)) (β : Body.Called S) :
    Agree Action.SameRun
      (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L
        (.callAction j m (.ite c x y)) ρ ℓ α β)
      (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L
        (.callAction j m (if b then x else y)) ρ ℓ α β) := by
  rw [Body.cycleEval_callAction, Body.cycleEval_callAction]
  refine Action.SameRun.agree_bind (ite_holds h x y α β) fun _ _ _ _ _ => ?_
  split
  · trivial
  · exact (Agree.refl _).map fun _ _ h => by subst h; exact ⟨rfl, rfl, rfl⟩

/-- Where `c` holds, the part of the merged branches before a merged call
runs as the part of the branch `c` picks. -/
theorem segment_holds {ℓ : Body.ChildLog cs} (h : Holds R L c b ρ ℓ)
    (acc pre : List (Action S Γ .unit)) (α : List (Fin S.length)) (β : Body.Called S) :
    Agree Action.SameRun
      (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L
        (Action.seqs (if acc.isEmpty && pre.isEmpty then []
          else [.ite c (Action.seqs acc.reverse) (Action.seqs pre)])) ρ ℓ α β)
      (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L
        (Action.seqs (if b then acc.reverse else pre)) ρ ℓ α β) := by
  split
  · rename_i hE
    simp only [Bool.and_eq_true, List.isEmpty_iff] at hE
    obtain ⟨rfl, rfl⟩ := hE
    cases b <;> exact sameRun_refl _
  · have := ite_holds h (Action.seqs acc.reverse) (Action.seqs pre) α β
    cases b <;> simpa [Action.seqs] using this

/-- **The merged branches within a cycle.** Where `c`
holds with the value `b`, the branches `acc.reverse ++ ts` and `es` merged
run as the one `b` picks. -/
theorem mergeItems_cycle :
    ∀ (ts acc es : List (Action S Γ .unit)) (ℓ : Body.ChildLog cs) (α : List (Fin S.length))
      (β : Body.Called S), Holds R L c b ρ ℓ →
      Agree Action.SameRun
        (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L
          (Action.seqs (mergeItems c acc ts es)) ρ ℓ α β)
        (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L
          (Action.seqs (if b then acc.reverse ++ ts else es)) ρ ℓ α β) := by
  intro ts
  induction ts with
  | nil =>
    intro acc es ℓ α β h
    have := segment_holds h acc es α β
    simp only [mergeItems, List.append_nil]
    split
    · rename_i hE
      simp only [Bool.and_eq_true, List.isEmpty_iff] at hE
      obtain ⟨rfl, rfl⟩ := hE
      cases b <;> exact sameRun_refl _
    · rename_i hE
      simpa [hE] using this
  | cons t ts ih =>
    intro acc es ℓ α β h
    -- An item that matches nothing joins the part before the next match.
    have hskip : ∀ es, Agree Action.SameRun
        (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L
          (Action.seqs (mergeItems c (t :: acc) ts es)) ρ ℓ α β)
        (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L
          (Action.seqs (if b then acc.reverse ++ t :: ts else es)) ρ ℓ α β) := by
      intro es
      simpa using ih (t :: acc) es ℓ α β h
    simp only [mergeItems]
    split
    · rename_i j m x hcall
      have ht : t = .callAction j m x := eq_of_heq (Action.asCall?_some hcall)
      split
      · rename_i pre y post hfind
        have hes := findCall_some hfind
        subst ht hes
        -- The part before the call, the call, the rest, each as the branch's.
        rw [Action.seqs_append_cons_cycle]
        have hrhs : Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L
            (Action.seqs (if b then acc.reverse ++ .callAction j m x :: ts
              else pre ++ .callAction j m y :: post)) ρ ℓ α β =
            (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L
              (Action.seqs (if b then acc.reverse else pre)) ρ ℓ α β).bind fun r =>
              (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L
                (.callAction j m (if b then x else y)) ρ r.2.1 r.2.2.1 r.2.2.2).bind fun r' =>
                Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L
                  (Action.seqs (if b then ts else post)) ρ r'.2.1 r'.2.2.1 r'.2.2.2 := by
          cases b <;> simp only [Bool.false_eq_true, ↓reduceIte, Action.seqs_append_cons_cycle]
        rw [hrhs]
        refine agree_bind_run (segment_holds h acc pre α β) fun v₁ ℓ₁ α₁ β₁ β₁' h₁ => ?_
        have hm₁ := Body.cycleEval_marks R L _ _ _ _ _ _ _ _ _ h₁
        refine agree_bind_run
          (Action.SameRun.agree_trans (callAction_ite_holds (h.mono hm₁) j m x y α₁ β₁)
            (Action.cycleEval_beta _ _ _ _ ρ ℓ₁ α₁ β₁ β₁')) fun v₂ ℓ₂ α₂ β₂ β₂' h₂ => ?_
        have hm₂ := Body.cycleEval_marks R L _ _ _ _ _ _ _ _ _ h₂
        have := ih [] post ℓ₂ α₂ β₂ ((h.mono hm₁).mono hm₂)
        refine Action.SameRun.agree_trans ?_ (Action.cycleEval_beta _ _ _ _ ρ ℓ₂ α₂ β₂ β₂')
        cases b <;> simpa using this
      · exact hskip es
    · exact hskip es

/-- Where the merged branches start by evaluating `c`, evaluating it once
more in front changes nothing: over leaf children, after `c` ran without
action calls, a part that starts with `c` runs from where `c` left the run
as it does from before `c`, up to β. -/
theorem StartsWith.cycle (hcs : Module.LeafChildren cs) (hp : c.hasActionCall = false)
    {τ : Ty} {X : Action S Γ τ} (hX : StartsWith c X) (ℓ : Body.ChildLog cs)
    (α : List (Fin S.length)) (β : Body.Called S) :
    (∀ f, Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L c ρ ℓ α β = .error f →
      ∃ f', Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L X ρ ℓ α β = .error f') ∧
    (∀ v ℓ₁ α₁ β₁,
      Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L c ρ ℓ α β = .ok (v, ℓ₁, α₁, β₁) →
      Agree Action.SameRun
        (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L X ρ ℓ₁ α₁ β₁)
        (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L X ρ ℓ α β)) := by
  induction hX with
  | ite t e =>
    refine ⟨fun f hc => ⟨f, by rw [Body.cycleEval_ite, hc]; rfl⟩, fun v ℓ₁ α₁ β₁ hc => ?_⟩
    obtain ⟨β', hc'⟩ := Body.cycleEval_reread hcs R L c hp _ _ _ _ _ _ _ _ hc ℓ₁
      (Body.ChildLog.Marks.refl ℓ₁) α₁ β₁
    rw [Body.cycleEval_ite, Body.cycleEval_ite, hc, hc']
    simp only [Except.bind]
    split
    · exact Action.cycleEval_beta _ _ _ t ρ ℓ₁ α₁ β' β₁
    · exact Action.cycleEval_beta _ _ _ e ρ ℓ₁ α₁ β' β₁
  | seq b _ ih =>
    refine ⟨fun f hc => ?_, fun v ℓ₁ α₁ β₁ hc => ?_⟩
    · obtain ⟨f', h'⟩ := ih.1 f hc
      exact ⟨f', by rw [Body.cycleEval_seq, h']; rfl⟩
    · rw [Body.cycleEval_seq, Body.cycleEval_seq]
      exact Action.SameRun.agree_bind (ih.2 v ℓ₁ α₁ β₁ hc) fun _ _ _ _ _ =>
        Action.cycleEval_beta ..
  | callAction j m _ ih =>
    refine ⟨fun f hc => ?_, fun v ℓ₁ α₁ β₁ hc => ?_⟩
    · obtain ⟨f', h'⟩ := ih.1 f hc
      exact ⟨f', by rw [Body.cycleEval_callAction, h']; rfl⟩
    · rw [Body.cycleEval_callAction, Body.cycleEval_callAction]
      refine Action.SameRun.agree_bind (ih.2 v ℓ₁ α₁ β₁ hc) fun _ _ _ _ _ => ?_
      split
      · trivial
      · exact (Agree.refl _).map fun _ _ h => by subst h; exact ⟨rfl, rfl, rfl⟩

theorem StartsWith.ite_self_cycle (hcs : Module.LeafChildren cs) (hp : c.hasActionCall = false)
    {τ : Ty} {X : Action S Γ τ} (hX : StartsWith c X) (ℓ : Body.ChildLog cs)
    (α : List (Fin S.length)) (β : Body.Called S) :
    Agree Action.SameRun
      (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L (.ite c X X) ρ ℓ α β)
      (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L X ρ ℓ α β) := by
  obtain ⟨h₁, h₂⟩ := hX.cycle (R := R) (L := L) (ρ := ρ) hcs hp ℓ α β
  rw [Body.cycleEval_ite]
  rcases hc : Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L c ρ ℓ α β with
    f | ⟨v, ℓ₁, α₁, β₁⟩
  · obtain ⟨f', h'⟩ := h₁ f hc
    rw [h']
    trivial
  · simp only [Except.bind, ite_self]
    exact h₂ v ℓ₁ α₁ β₁ hc

end Holds

theorem bool_ofBool_decide (v : Ty.bool.denote) : BitVec.ofBool (decide (v = 1#1)) = v := by
  revert v
  decide

section Equiv

variable {O : Oracle} {cs : (j : Fin S.length) → Module (S[j]'j.isLt).2}

/-- The branches of a conditional merged run as the conditional, over leaf
children. -/
theorem mergeIte_cycleEquivOn (hcs : Module.LeafChildren cs) {Γ : Ctx} {τ : Ty}
    (c : Action S Γ .bool) (t e : Action S Γ τ) :
    Action.CycleEquivOn O cs (.ite c t e) (mergeIte c t e) := by
  unfold mergeIte
  split
  · rename_i hτ
    subst hτ
    dsimp only
    split
    · rename_i hcond
      simp only [Bool.and_eq_true, Bool.not_eq_eq_eq_not, Bool.not_true] at hcond
      have hp := hcond.1
      intro R L ρ ℓ α β
      -- The branches as the sequences of their items.
      have h₁ : Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L (.ite c t e) ρ ℓ α β =
          Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L
            (.ite c (Action.seqs t.items) (Action.seqs e.items)) ρ ℓ α β := by
        simp only [Body.cycleEval_ite, Action.seqs_items_cycle]
      rw [h₁]
      -- After `c`, the merged branches run as the branch it picks.
      have h₂ : Agree Action.SameRun
          (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L
            (.ite c (Action.seqs t.items) (Action.seqs e.items)) ρ ℓ α β)
          (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L
            (.ite c (Action.seqs (mergeItems c [] t.items e.items))
              (Action.seqs (mergeItems c [] t.items e.items))) ρ ℓ α β) := by
        rw [Body.cycleEval_ite, Body.cycleEval_ite]
        rcases hc : Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L c ρ ℓ α β with
          f | ⟨v, ℓ₁, α₁, β₁⟩
        · trivial
        · simp only [Except.bind, ite_self]
          have hh : Holds R L c (decide (v = 1#1)) ρ ℓ₁ :=
            Holds.of_run hcs hp hc (bool_ofBool_decide v)
          have := (mergeItems_cycle t.items [] e.items ℓ₁ α₁ β₁ hh).swap.mono
            fun _ _ ⟨h₁, h₂, h₃⟩ => (⟨h₁.symm, h₂.symm, h₃.symm⟩ : Action.SameRun _ _)
          by_cases hv : v = 1#1 <;> simpa [hv] using this
      exact Action.SameRun.agree_trans h₂
        ((seqs_merge_startsWith c e.items (Action.items_ne_nil t)).ite_self_cycle hcs hp ℓ α β)
    · exact Action.CycleEquivOn.refl _
  · exact Action.CycleEquivOn.refl _

/-- Each step of merging runs as the action it replaces, over leaf
children. -/
theorem liftStep_cycleEquivOn (hcs : Module.LeafChildren cs) {Γ : Ctx} {τ : Ty}
    (a : Action S Γ τ) : Action.CycleEquivOn O cs a (liftStep a) := by
  cases a with
  | ite c t e =>
    simp only [liftStep]
    cases t with
    | callAction j m x =>
      simp only [liftIte]
      split
      · rename_i y hy
        obtain rfl := eq_of_heq (Action.actionArg?_some hy)
        exact (ite_callAction_cycleEquiv c j m x y).on O cs
      · exact mergeIte_cycleEquivOn hcs c _ e
    | callValue j m x =>
      simp only [liftIte]
      split
      · rename_i y hy
        obtain rfl := eq_of_heq (Action.valueArg?_some hy)
        exact (ite_callValue_cycleEquiv c j m x y).on O cs
      · exact mergeIte_cycleEquivOn hcs c _ e
    | _ => exact mergeIte_cycleEquivOn hcs c _ e
  | _ => exact Action.CycleEquivOn.refl _

/-- **Calls merged across exclusive branches tick the same**, over leaf
children. -/
theorem liftCalls_tickEquiv {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module (S[j]'j.isLt).2) (hcs : Module.LeafChildren cs)
    (p : Body.Parts S I) : Body.TickEquiv O cs p (liftCalls p) :=
  Body.Parts.mapActions_tickEquiv O cs
    (fun a => Action.rewrite_cycleEquivOn liftStep (liftStep_cycleEquivOn hcs) a) p

/-- **Calls merged across exclusive branches keep the rules run**, by name
and in order, over leaf children. -/
theorem liftCalls_sameFired {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module (S[j]'j.isLt).2) (hcs : Module.LeafChildren cs)
    (p : Body.Parts S I) : Body.SameFired O cs p (liftCalls p) :=
  Body.Parts.mapActions_sameFired O cs
    (fun a => Action.rewrite_cycleEquivOn liftStep (liftStep_cycleEquivOn hcs) a) p

end Equiv

/-! ## In the kernel -/

/-- A conditional whose branches call one action method runs in the kernel
as the call on the multiplexer of the arguments, step for step. -/
theorem ite_callAction_eval (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : Body.State subs) {Γ : Ctx} (c : Action S Γ .bool) (j : Fin S.length)
    (m : Fin S[j].2.actions.length) (x y : Action S Γ S[j].2.actions[m].arg) (ρ : Env Γ)
    (α : Body.Written subs) (β : Body.Called S) :
    Body.eval mode subs s (.ite c (.callAction j m x) (.callAction j m y)) ρ α β =
      Body.eval mode subs s (.callAction j m (.ite c x y)) ρ α β := by
  simp only [Body.eval_ite, Body.eval_callAction]
  rcases Body.eval mode subs s c ρ α β with _ | ⟨v, α', β'⟩
  · rfl
  · simp only [Except.bind]
    split <;> rfl

/-- A conditional whose branches call one value method runs in the kernel
as the call on the multiplexer of the arguments, step for step. -/
theorem ite_callValue_eval (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : Body.State subs) {Γ : Ctx} (c : Action S Γ .bool) (j : Fin S.length)
    (m : Fin S[j].2.values.length) (x y : Action S Γ S[j].2.values[m].arg) (ρ : Env Γ)
    (α : Body.Written subs) (β : Body.Called S) :
    Body.eval mode subs s (.ite c (.callValue j m x) (.callValue j m y)) ρ α β =
      Body.eval mode subs s (.callValue j m (.ite c x y)) ρ α β := by
  simp only [Body.eval_ite, Body.eval_callValue_mode]
  rcases Body.eval mode subs s c ρ α β with _ | ⟨v, α', β'⟩
  · rfl
  · simp only [Except.bind]
    split <;> rfl

section KHolds

variable {subs : (j : Fin S.length) → Denot S[j].2} {s : Body.State subs} {Γ : Ctx}
  {c : Action S Γ .bool} {b : Bool} {ρ : Env Γ}

theorem ite_kholds (h : KHolds subs s c b ρ) {τ : Ty} (t e : Action S Γ τ)
    (α : Body.Written subs) (β : Body.Called S) :
    Agree KSame (Body.eval .fjfj subs s (.ite c t e) ρ α β)
      (Body.eval .fjfj subs s (if b then t else e) ρ α β) := by
  obtain ⟨β', hc⟩ := h α β
  rw [Body.eval_ite, hc]
  cases b
  · exact Body.eval_fjfj_called subs s e ρ α β' β
  · exact Body.eval_fjfj_called subs s t ρ α β' β

theorem callAction_ite_kholds (h : KHolds subs s c b ρ) (j : Fin S.length)
    (m : Fin S[j].2.actions.length) (x y : Action S Γ S[j].2.actions[m].arg)
    (α : Body.Written subs) (β : Body.Called S) :
    Agree KSame (Body.eval .fjfj subs s (.callAction j m (.ite c x y)) ρ α β)
      (Body.eval .fjfj subs s (.callAction j m (if b then x else y)) ρ α β) := by
  rw [Body.eval_callAction, Body.eval_callAction]
  refine kagree_bind_run (ite_kholds h x y α β) fun _ _ _ _ _ => ?_
  split
  · trivial
  · exact (Agree.refl _).map fun _ _ h => by subst h; exact ⟨rfl, rfl⟩

theorem segment_kholds (h : KHolds subs s c b ρ) (acc pre : List (Action S Γ .unit))
    (α : Body.Written subs) (β : Body.Called S) :
    Agree KSame
      (Body.eval .fjfj subs s
        (Action.seqs (if acc.isEmpty && pre.isEmpty then []
          else [.ite c (Action.seqs acc.reverse) (Action.seqs pre)])) ρ α β)
      (Body.eval .fjfj subs s (Action.seqs (if b then acc.reverse else pre)) ρ α β) := by
  split
  · rename_i hE
    simp only [Bool.and_eq_true, List.isEmpty_iff] at hE
    obtain ⟨rfl, rfl⟩ := hE
    cases b <;> exact kagree_refl _
  · have := ite_kholds h (Action.seqs acc.reverse) (Action.seqs pre) α β
    cases b <;> simpa [Action.seqs] using this

/-- **The merged branches in the kernel.** Over any children, where `c`
holds with the value `b`, the branches `acc.reverse ++ ts` and `es` merged
run as the one `b` picks. -/
theorem mergeItems_eval :
    ∀ (ts acc es : List (Action S Γ .unit)) (α : Body.Written subs) (β : Body.Called S),
      KHolds subs s c b ρ →
      Agree KSame (Body.eval .fjfj subs s (Action.seqs (mergeItems c acc ts es)) ρ α β)
        (Body.eval .fjfj subs s (Action.seqs (if b then acc.reverse ++ ts else es)) ρ α β) := by
  intro ts
  induction ts with
  | nil =>
    intro acc es α β h
    have := segment_kholds h acc es α β
    simp only [mergeItems, List.append_nil]
    split
    · rename_i hE
      simp only [Bool.and_eq_true, List.isEmpty_iff] at hE
      obtain ⟨rfl, rfl⟩ := hE
      cases b <;> exact kagree_refl _
    · rename_i hE
      simpa [hE] using this
  | cons t ts ih =>
    intro acc es α β h
    have hskip : ∀ es, Agree KSame
        (Body.eval .fjfj subs s (Action.seqs (mergeItems c (t :: acc) ts es)) ρ α β)
        (Body.eval .fjfj subs s (Action.seqs (if b then acc.reverse ++ t :: ts else es))
          ρ α β) := by
      intro es
      simpa using ih (t :: acc) es α β h
    simp only [mergeItems]
    split
    · rename_i j m x hcall
      have ht : t = .callAction j m x := eq_of_heq (Action.asCall?_some hcall)
      split
      · rename_i pre y post hfind
        have hes := findCall_some hfind
        subst ht hes
        rw [Action.seqs_append_cons_eval]
        have hrhs : Body.eval .fjfj subs s
            (Action.seqs (if b then acc.reverse ++ .callAction j m x :: ts
              else pre ++ .callAction j m y :: post)) ρ α β =
            (Body.eval .fjfj subs s (Action.seqs (if b then acc.reverse else pre)) ρ α β).bind
              fun r =>
              (Body.eval .fjfj subs s (.callAction j m (if b then x else y)) ρ r.2.1 r.2.2).bind
                fun r' =>
                  Body.eval .fjfj subs s (Action.seqs (if b then ts else post)) ρ r'.2.1
                    r'.2.2 := by
          cases b <;> simp only [Bool.false_eq_true, ↓reduceIte, Action.seqs_append_cons_eval]
        rw [hrhs]
        refine kagree_bind_run (segment_kholds h acc pre α β) fun v₁ α₁ β₁ β₁' _ => ?_
        refine kagree_bind_run
          (kagree_trans (callAction_ite_kholds h j m x y α₁ β₁)
            (Body.eval_fjfj_called subs s _ ρ α₁ β₁ β₁')) fun v₂ α₂ β₂ β₂' _ => ?_
        have := ih [] post α₂ β₂ h
        refine kagree_trans ?_ (Body.eval_fjfj_called subs s _ ρ α₂ β₂ β₂')
        cases b <;> simpa using this
      · exact hskip es
    · exact hskip es

theorem StartsWith.eval (hp : c.hasActionCall = false) {τ : Ty} {X : Action S Γ τ}
    (hX : StartsWith c X) (α : Body.Written subs) (β : Body.Called S) :
    (∀ f, Body.eval .fjfj subs s c ρ α β = .error f →
      ∃ f', Body.eval .fjfj subs s X ρ α β = .error f') ∧
    (∀ v α₁ β₁, Body.eval .fjfj subs s c ρ α β = .ok (v, α₁, β₁) →
      Agree KSame (Body.eval .fjfj subs s X ρ α₁ β₁) (Body.eval .fjfj subs s X ρ α β)) := by
  induction hX with
  | ite t e =>
    refine ⟨fun f hc => ⟨f, by rw [Body.eval_ite, hc]; rfl⟩, fun v α₁ β₁ hc => ?_⟩
    obtain ⟨β', hc'⟩ := Body.eval_reread subs s c hp _ _ _ _ _ _ hc α₁ β₁
    rw [Body.eval_ite, Body.eval_ite, hc, hc']
    simp only [Except.bind]
    split
    · exact Body.eval_fjfj_called subs s t ρ α₁ β' β₁
    · exact Body.eval_fjfj_called subs s e ρ α₁ β' β₁
  | seq b _ ih =>
    refine ⟨fun f hc => ?_, fun v α₁ β₁ hc => ?_⟩
    · obtain ⟨f', h'⟩ := ih.1 f hc
      exact ⟨f', by rw [Body.eval_seq, h']; rfl⟩
    · rw [Body.eval_seq, Body.eval_seq]
      exact kagree_bind_run (ih.2 v α₁ β₁ hc) fun _ _ _ _ _ => Body.eval_fjfj_called ..
  | callAction j m _ ih =>
    refine ⟨fun f hc => ?_, fun v α₁ β₁ hc => ?_⟩
    · obtain ⟨f', h'⟩ := ih.1 f hc
      exact ⟨f', by rw [Body.eval_callAction, h']; rfl⟩
    · rw [Body.eval_callAction, Body.eval_callAction]
      refine kagree_bind_run (ih.2 v α₁ β₁ hc) fun _ _ _ _ _ => ?_
      split
      · trivial
      · exact (Agree.refl _).map fun _ _ h => by subst h; exact ⟨rfl, rfl⟩

theorem StartsWith.ite_self_eval (hp : c.hasActionCall = false) {τ : Ty} {X : Action S Γ τ}
    (hX : StartsWith c X) (α : Body.Written subs) (β : Body.Called S) :
    Agree KSame (Body.eval .fjfj subs s (.ite c X X) ρ α β) (Body.eval .fjfj subs s X ρ α β) := by
  obtain ⟨h₁, h₂⟩ := hX.eval (subs := subs) (s := s) (ρ := ρ) hp α β
  rw [Body.eval_ite]
  rcases hc : Body.eval .fjfj subs s c ρ α β with f | ⟨v, α₁, β₁⟩
  · obtain ⟨f', h'⟩ := h₁ f hc
    rw [h']
    trivial
  · simp only [Except.bind, ite_self]
    exact h₂ v α₁ β₁ hc

end KHolds

/-- The branches of a conditional merged run in the kernel as the
conditional, over any children. -/
theorem mergeIte_evalEquiv {Γ : Ctx} {τ : Ty} (c : Action S Γ .bool) (t e : Action S Γ τ) :
    Action.EvalEquiv (.ite c t e) (mergeIte c t e) := by
  unfold mergeIte
  split
  · rename_i hτ
    subst hτ
    dsimp only
    split
    · rename_i hcond
      simp only [Bool.and_eq_true, Bool.not_eq_eq_eq_not, Bool.not_true] at hcond
      have hp := hcond.1
      intro subs s ρ α β
      have h₁ : Body.eval .fjfj subs s (.ite c t e) ρ α β =
          Body.eval .fjfj subs s (.ite c (Action.seqs t.items) (Action.seqs e.items)) ρ α β := by
        simp only [Body.eval_ite, Action.seqs_items_eval]
      rw [h₁]
      have h₂ : Agree KSame
          (Body.eval .fjfj subs s (.ite c (Action.seqs t.items) (Action.seqs e.items)) ρ α β)
          (Body.eval .fjfj subs s (.ite c (Action.seqs (mergeItems c [] t.items e.items))
            (Action.seqs (mergeItems c [] t.items e.items))) ρ α β) := by
        rw [Body.eval_ite, Body.eval_ite]
        rcases hc : Body.eval .fjfj subs s c ρ α β with f | ⟨v, α₁, β₁⟩
        · trivial
        · simp only [Except.bind, ite_self]
          have hh : KHolds subs s c (decide (v = 1#1)) ρ :=
            KHolds.of_run hp hc (bool_ofBool_decide v)
          have := (mergeItems_eval t.items [] e.items α₁ β₁ hh).swap.mono
            fun _ _ ⟨h₁, h₂⟩ => (⟨h₁.symm, h₂.symm⟩ : KSame _ _)
          by_cases hv : v = 1#1 <;> simpa [hv] using this
      exact kagree_trans h₂
        ((seqs_merge_startsWith c e.items (Action.items_ne_nil t)).ite_self_eval hp α β)
    · exact Action.EvalEquiv.refl _
  · exact Action.EvalEquiv.refl _

/-- Each step of merging runs in the kernel as the action it replaces,
over any children. -/
theorem liftStep_evalEquiv {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    Action.EvalEquiv a (liftStep a) := by
  cases a with
  | ite c t e =>
    simp only [liftStep]
    cases t with
    | callAction j m x =>
      simp only [liftIte]
      split
      · rename_i y hy
        obtain rfl := eq_of_heq (Action.actionArg?_some hy)
        exact Action.EvalEquiv.of_eval_eq fun subs s ρ α β =>
          ite_callAction_eval .fjfj subs s c j m x y ρ α β
      · exact mergeIte_evalEquiv c _ e
    | callValue j m x =>
      simp only [liftIte]
      split
      · rename_i y hy
        obtain rfl := eq_of_heq (Action.valueArg?_some hy)
        exact Action.EvalEquiv.of_eval_eq fun subs s ρ α β =>
          ite_callValue_eval .fjfj subs s c j m x y ρ α β
      · exact mergeIte_evalEquiv c _ e
    | _ => exact mergeIte_evalEquiv c _ e
  | _ => exact Action.EvalEquiv.refl _

/-- **Calls merged across exclusive branches mean the same to the
kernel**, over any children. -/
theorem liftCalls_kernelEquiv {I : Interface} (subs : (j : Fin S.length) → Denot S[j].2)
    (p : Body.Parts S I) : Body.KernelEquiv subs p (liftCalls p) :=
  Body.mapActions_kernelEquiv subs _ (Action.rewrite_evalEquiv liftStep liftStep_evalEquiv) p

end Opt

/-! ## Axioms -/

/--
info: 'Tuna.Opt.liftCalls_tickEquiv' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Opt.liftCalls_tickEquiv

/--
info: 'Tuna.Opt.liftCalls_sameFired' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Opt.liftCalls_sameFired

/--
info: 'Tuna.Opt.liftCalls_kernelEquiv' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Opt.liftCalls_kernelEquiv

end Tuna
