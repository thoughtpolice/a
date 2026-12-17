-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.Oraat
public import Tuna.Proofs.Flatten

/-!
# One rule at a time, for module trees

Kôika's Theorem 1 for every design, whatever its nesting, in `Mode.fjfj`
(`Design.oraat_tree_externs`, and `Design.oraat_tree` without externs):
the flat theorem (`Design.oraat_of`) applied to the design's flattening,
and carried back to the design along the two theorems about flattening
(`Design.flatten_tick`, `Design.flatten_denot`).

- The flattening is flat (`Module.flatten_flatExt`; `Module.flatten_flat`
  without externs): its children are the tree's registers, memories and
  externs and the tokens of its sub-modules, which are nodes with neither
  children nor rules. Its externs are the tree's, so they are call-driven
  when the tree's are (`Module.flatten_flatOK`).
- What `Design.oraat_of` needs of well-formedness holds of the flattening
  of a well-formed design. An inlined body acts on the clock its source
  acts on (`Body.actsOn_inline`): a call of a leaf stays a call of the
  leaf, a token's action methods are on the clocks of the methods they
  stand for, an inlined action method acts on its own clock and an inlined
  value method acts on none (`Module.callTr_clockOK`); so the rules and the
  inputs of the flattened schedule of `c` act on `c`
  (`Module.flatten_actsOnClock`). Its registers are the tree's
  (`Module.flatten_resetsDeclared`), and its rules are the tree's, named
  with their paths (`Design.flatten_names`).
- The steps a tick of the flattening stands for are those of the tick of
  the tree (`Module.flatten_tickSteps`): both are read off runs of the
  schedules that `Tuna.Proofs.FlattenCycle` relates item by item
  (`TopRel`), rule by rule and output by output.
- The kernel of the flattening replays them, so the kernel of the tree
  replays them too (`Design.Replays.of_flatten`, by `Design.flatten_fire`
  and the other parts of `Design.flatten_denot`, step by step, which ask
  that the tree's externs have no rules of their own), to a state
  whose flattening is the state the flattening's tick commits, which is
  the flattening of the state the tree's tick commits; `flatState` is
  injective.
-/

@[expose] public section

namespace Tuna

/-! ## Definitions -/

/-- A call translation keeps clocks: an action call of a method, with an
argument that acts on the method's clock, becomes code that acts on that
clock, and a value call becomes code that acts on whatever clock its
argument acts on. -/
def CallTr.ClockOK {T : Scope} {I : Interface} (tr : CallTr T I) : Prop :=
  (∀ (m : Fin I.actions.length) {Γ : Ctx} (x : Action T Γ I.actions[m].arg),
    Body.ActsOn I.actions[m].clock x → Body.ActsOn I.actions[m].clock (tr.action m x)) ∧
  ∀ (m : Fin I.values.length) {Γ : Ctx} (x : Action T Γ I.values[m].arg) (c : String),
    Body.ActsOn c x → Body.ActsOn c (tr.value m x)

/-! ## The flattening is flat -/

namespace Module

theorem externs_child {S : Scope} {body : Body S} {children : (j : Fin S.length) → Module S[j].2}
    (h : (node body children).externs = []) (j : Fin S.length) : (children j).externs = [] := by
  simp only [externs, List.flatMap_eq_nil_iff, List.mem_finRange, true_implies,
    List.map_eq_nil_iff] at h
  exact h j

/-- What holds of the leaves of a node's children holds of the children of
its flattening. -/
theorem flatChildren_of_leaves {S : Scope} (children : (j : Fin S.length) → Module S[j].2)
    (P : SomeModule → Prop) (h : ∀ j, ∀ x ∈ (children j).leaves, P x)
    (k : Fin (flatScope children).length) : P ⟨_, flatChildren children k⟩ := by
  have hx : (⟨_, flatChildren children k⟩ : SomeModule) =
      ((flatLeaves children)[k.val]'(by simpa [leafScope] using k.isLt)).2 :=
    leafChildren_get (flatLeaves children) k
  have hmem : ((flatLeaves children)[k.val]'(by simpa [leafScope] using k.isLt)).2 ∈
      (List.finRange S.length).flatMap fun j => (children j).leaves := by
    rw [← flatLeaves_snd]; exact List.mem_map_of_mem (List.getElem_mem _)
  simp only [List.mem_flatMap, List.mem_finRange, true_and] at hmem
  obtain ⟨j, hj⟩ := hmem
  have := h j _ hj
  rw [← hx] at this
  exact this

/-- The leaves of a tree without externs are plain: registers, memories and
tokens. -/
theorem leaves_isPlainLeaf {I : Interface} (M : Module I) (h : M.externs = []) :
    ∀ x ∈ M.leaves, x.2.isPlainLeaf = true := by
  induction M with
  | reg r => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; rfl
  | mem m => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; rfl
  | extern e J args => simp [externs] at h
  | node body children ih =>
    simp only [leaves, List.mem_append, List.mem_flatMap, List.mem_finRange, true_and,
      List.mem_singleton]
    rintro x (⟨j, hx⟩ | rfl)
    · exact ih j (externs_child h j) x hx
    · rfl

/-- The flattening of a module without externs is flat. -/
theorem flatten_flat {I : Interface} (M : Module I) (h : M.externs = []) :
    M.flatten.flat = true := by
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e J args => simp [externs] at h
  | node body children =>
    simp only [flatten, flat, List.all_eq_true, List.mem_finRange, true_implies]
    exact fun k => flatChildren_of_leaves children (fun x => x.2.isPlainLeaf = true)
      (fun j => leaves_isPlainLeaf (children j) (externs_child h j)) k

/-- The leaves of a tree are leaves a flat module may have: registers,
memories, externs and tokens. -/
theorem leaves_isFlatLeaf {I : Interface} (M : Module I) :
    ∀ x ∈ M.leaves, x.2.isFlatLeaf = true := by
  induction M with
  | reg r => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; rfl
  | mem m => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; rfl
  | extern e J args => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; rfl
  | node body children ih =>
    simp only [leaves, List.mem_append, List.mem_flatMap, List.mem_finRange, true_and,
      List.mem_singleton]
    rintro x (⟨j, hx⟩ | rfl)
    · exact ih j x hx
    · rfl

/-- Every flattening is flat, its externs included. -/
theorem flatten_flatExt {I : Interface} (M : Module I) : M.flatten.flatExt = true := by
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e J args => rfl
  | node body children =>
    simp only [flatten, flatExt, List.all_eq_true, List.mem_finRange, true_implies]
    exact fun k => flatChildren_of_leaves children (fun x => x.2.isFlatLeaf = true)
      (fun j => leaves_isFlatLeaf (children j)) k

/-- The leaves of a tree whose externs are call-driven are leaves the proof
of `Design.oraat_of` takes. -/
theorem leaves_leafOK {O : Oracle} {I : Interface} (M : Module I)
    (h : ∀ p e J args, (p, e, J, args) ∈ M.externs → (O.denot e J args).CallDriven) :
    ∀ x ∈ M.leaves, x.2.LeafOK O := by
  induction M with
  | reg r => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; trivial
  | mem m => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; trivial
  | extern e J args =>
    intro x hx
    simp only [leaves, List.mem_singleton] at hx
    subst hx
    exact h [] e J args (List.mem_singleton_self _)
  | node body children ih =>
    simp only [leaves, List.mem_append, List.mem_flatMap, List.mem_finRange, true_and,
      List.mem_singleton]
    rintro x (⟨j, hx⟩ | rfl)
    · exact ih j (fun p e J args hm => h _ e J args (mem_externs_child j hm)) x hx
    · rfl

/-- The flattening of a tree whose externs are call-driven is a flat
module the proof of `Design.oraat_of` takes. -/
theorem flatten_flatOK {O : Oracle} {I : Interface} (M : Module I)
    (h : ∀ p e J args, (p, e, J, args) ∈ M.externs → (O.denot e J args).CallDriven) : M.flatten.FlatOK O := by
  cases M with
  | reg r => trivial
  | mem m => trivial
  | extern e _ args => exact h [] e I args (List.mem_singleton_self _)
  | node body children =>
    show ∀ k, (flatChildren children k).LeafOK O
    exact fun k => flatChildren_of_leaves children (fun x => x.2.LeafOK O)
      (fun j => leaves_leafOK (children j) fun p e J args hm => h _ e J args (mem_externs_child j hm)) k

/-- A module without sub-instances and without rules is a leaf a flat
module may have. -/
theorem isFlatLeaf_of_isAtom {I : Interface} (M : Module I) (h : M.isAtom) (hr : M.rules = []) :
    M.isFlatLeaf := by
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e => rfl
  | @node S body children =>
    have hb : body.rules = [] := by
      simp only [rules, List.append_eq_nil_iff, List.map_eq_nil_iff] at hr
      exact hr.1
    simp only [isAtom] at h
    simp [isFlatLeaf, isPlainLeaf, h, hb]

/-- `Module.IsFlat` without rules below the top is `flatExt`: the form of
`Design.oraat_externs` for `IsFlat`. The rules below the top are those of
childless nodes, which `IsFlat` allows. -/
theorem flatExt_of_isFlat {I : Interface} (M : Module I) (h : M.IsFlat)
    (hrules : ∀ x ∈ M.rules, x.1 = []) : M.flatExt := by
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e => rfl
  | @node S body children =>
    simp only [IsFlat, isFlat, List.all_eq_true, List.mem_finRange, true_implies] at h
    simp only [flatExt, List.all_eq_true, List.mem_finRange, true_implies]
    intro j
    refine isFlatLeaf_of_isAtom (children j) (h j) ?_
    rcases hr : (children j).rules with _ | ⟨⟨p, r⟩, xs⟩
    · rfl
    · have hx : (S[j].1 :: p, r) ∈ (node body children).rules := by
        simp only [rules, List.mem_append, List.mem_flatMap, List.mem_finRange, true_and,
          List.mem_map]
        exact .inr ⟨j, (p, r), by simp [hr], rfl⟩
      exact absurd (hrules _ hx) (List.cons_ne_nil _ _)

/-! ## Resets -/

theorem leaves_resetsDeclared (rdecls : List ResetDecl) {I : Interface} (M : Module I)
    (h : M.ResetsDeclared rdecls) : ∀ x ∈ M.leaves, x.2.ResetsDeclared rdecls := by
  induction M with
  | reg r => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; exact h
  | mem m => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; trivial
  | extern e J args => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; trivial
  | node body children ih =>
    simp only [leaves, List.mem_append, List.mem_flatMap, List.mem_finRange, true_and,
      List.mem_singleton]
    rintro x (⟨j, hx⟩ | rfl)
    · exact ih j (h j) x hx
    · exact fun j => j.elim0

/-- The flattening's registers are the tree's. -/
theorem flatten_resetsDeclared (rdecls : List ResetDecl) {I : Interface} (M : Module I)
    (h : M.ResetsDeclared rdecls) : M.flatten.ResetsDeclared rdecls := by
  cases M with
  | reg r => exact h
  | mem m => trivial
  | extern e J args => trivial
  | node body children =>
    exact fun k => flatChildren_of_leaves children (fun x => x.2.ResetsDeclared rdecls)
      (fun j => leaves_resetsDeclared rdecls (children j) (h j)) k

end Module

/-! ## Clocks of inlined code -/

theorem Action.actionCalls_weakenTail {S : Scope} {Γ Δ : Ctx} {τ : Ty} (a : Action S Δ τ) :
    (a.weakenTail (Γ := Γ)).actionCalls = a.actionCalls := by
  induction a with
  | const v => rfl
  | var x => rfl
  | abort => rfl
  | let_ x e b ihe ihb => simp only [Action.weakenTail, Action.actionCalls, ihe, ihb]
  | seq a b iha ihb => simp only [Action.weakenTail, Action.actionCalls, iha, ihb]
  | ite b t e ihb iht ihe => simp only [Action.weakenTail, Action.actionCalls, ihb, iht, ihe]
  | unop op a iha => simp only [Action.weakenTail, Action.actionCalls, iha]
  | binop op a b iha ihb => simp only [Action.weakenTail, Action.actionCalls, iha, ihb]
  | callValue j m arg ih => simp only [Action.weakenTail, Action.actionCalls, ih]
  | callAction j m arg ih => simp only [Action.weakenTail, Action.actionCalls, ih]

theorem Action.actionCalls_readOnly {S : Scope} {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    a.readOnly.actionCalls = [] := by
  induction a <;> simp_all [Action.readOnly, Action.actionCalls]

namespace Body

/-- An inlined action acts on the clock its source acts on, when the
translations of the calls keep clocks. -/
theorem actsOn_inline {S T : Scope} (tr : (j : Fin S.length) → CallTr T S[j].2)
    (htr : ∀ j, (tr j).ClockOK) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ c, ActsOn c a → ActsOn c (a.inline tr) := by
  induction a with
  | const v => intro c _ j mm hm; simp [Action.inline, Action.actionCalls] at hm
  | var x => intro c _ j mm hm; simp [Action.inline, Action.actionCalls] at hm
  | abort => intro c _ j mm hm; simp [Action.inline, Action.actionCalls] at hm
  | let_ x e b ihe ihb =>
    intro c h
    have he := ihe c fun j mm hm => h j mm (by simp [Action.actionCalls, hm])
    have hb := ihb c fun j mm hm => h j mm (by simp [Action.actionCalls, hm])
    intro j mm hm
    simp only [Action.inline, Action.actionCalls, List.mem_append] at hm
    rcases hm with hm | hm
    · exact he j mm hm
    · exact hb j mm hm
  | seq a b iha ihb =>
    intro c h
    have ha := iha c fun j mm hm => h j mm (by simp [Action.actionCalls, hm])
    have hb := ihb c fun j mm hm => h j mm (by simp [Action.actionCalls, hm])
    intro j mm hm
    simp only [Action.inline, Action.actionCalls, List.mem_append] at hm
    rcases hm with hm | hm
    · exact ha j mm hm
    · exact hb j mm hm
  | ite b t e ihb iht ihe =>
    intro c h
    have hb := ihb c fun j mm hm => h j mm (by simp [Action.actionCalls, hm])
    have ht := iht c fun j mm hm => h j mm (by simp [Action.actionCalls, hm])
    have he := ihe c fun j mm hm => h j mm (by simp [Action.actionCalls, hm])
    intro j mm hm
    simp only [Action.inline, Action.actionCalls, List.mem_append] at hm
    rcases hm with (hm | hm) | hm
    · exact hb j mm hm
    · exact ht j mm hm
    · exact he j mm hm
  | unop op a iha => intro c h; exact iha c h
  | binop op a b iha ihb =>
    intro c h
    have ha := iha c fun j mm hm => h j mm (by simp [Action.actionCalls, hm])
    have hb := ihb c fun j mm hm => h j mm (by simp [Action.actionCalls, hm])
    intro j mm hm
    simp only [Action.inline, Action.actionCalls, List.mem_append] at hm
    rcases hm with hm | hm
    · exact ha j mm hm
    · exact hb j mm hm
  | callValue j m arg ih =>
    intro c h
    exact (htr j).2 m (arg.inline tr) c (ih c h)
  | callAction j m arg ih =>
    intro c h
    have hcl : S[j].2.actions[m].clock = c := h j m (by simp [Action.actionCalls])
    have harg : ActsOn c arg := fun j' mm hm => h j' mm (by simp [Action.actionCalls, hm])
    subst hcl
    exact (htr j).1 m (arg.inline tr) (ih _ harg)

end Body

/-- A leaf's calls, moved to its place, keep their clocks. -/
theorem CallTr.leafAt_clockOK (T : Scope) (I : Interface) (p : Nat) :
    (CallTr.leafAt T I p).ClockOK := by
  refine ⟨fun m Γ x hx => ?_, fun m Γ x c hx => ?_⟩
  · show Body.ActsOn _ (if hp : p < T.length then
      if h : T[p].2 = I then Action.callActionAs ⟨p, hp⟩ h m x else .abort else .abort)
    split
    · rename_i hp
      split
      · rename_i h
        subst h
        intro j mm hm
        simp only [Action.callActionAs, Action.actionCalls, List.mem_append, List.mem_singleton,
          Prod.mk.injEq] at hm
        rcases hm with hm | ⟨rfl, hmm⟩
        · exact hx j mm hm
        · obtain rfl : mm = m := Fin.ext hmm
          rfl
      · intro j mm hm; simp [Action.actionCalls] at hm
    · intro j mm hm; simp [Action.actionCalls] at hm
  · show Body.ActsOn _ (if hp : p < T.length then
      if h : T[p].2 = I then Action.callValueAs ⟨p, hp⟩ h m x else .abort else .abort)
    split
    · rename_i hp
      split
      · rename_i h
        subst h
        exact hx
      · intro j mm hm; simp [Action.actionCalls] at hm
    · intro j mm hm; simp [Action.actionCalls] at hm

/-- A token's action methods are on the clocks of the methods they stand for. -/
theorem token_clock {J I : Interface} (h : J = tokenIface I) (mm : Fin J.actions.length)
    (m : Fin I.actions.length) (hv : mm.val = m.val) :
    J.actions[mm].clock = I.actions[m].clock := by
  subst h
  obtain ⟨k, hk⟩ := mm
  obtain ⟨k', hk'⟩ := m
  simp only at hv
  subst hv
  simp [tokenIface]

/-- The call of a token for a method acts on the method's clock. -/
theorem CallTr.tokenCall_actsOn (T : Scope) (I : Interface) (p : Nat) (m : Fin I.actions.length)
    {Γ : Ctx} : Body.ActsOn I.actions[m].clock (CallTr.tokenCall T I p m (Γ := Γ)) := by
  unfold CallTr.tokenCall
  split
  · split
    · rename_i hp h
      intro j mm hm
      simp only [Action.actionCalls, List.nil_append, List.mem_singleton, Prod.mk.injEq] at hm
      obtain ⟨rfl, hmm⟩ := hm
      exact token_clock h mm m hmm
    · intro j mm hm; simp [Action.actionCalls] at hm
  · intro j mm hm; simp [Action.actionCalls] at hm

/-- The translation of the calls of a well-formed tree keeps clocks: its
action methods act on their clocks, and its value methods, made
read-only, act on none. -/
theorem Module.callTr_clockOK (T : Scope) (c : String) :
    ∀ {I : Interface} (M : Module I), M.TreeWF c → ∀ o, (M.callTr T o).ClockOK := by
  intro I M
  induction M with
  | reg r => intro _ o; exact CallTr.leafAt_clockOK T r.iface o
  | mem m => intro _ o; exact CallTr.leafAt_clockOK T m.iface o
  | extern e J args => intro _ o; exact CallTr.leafAt_clockOK T J o
  | @node S body children ih =>
    intro hwf o
    obtain ⟨⟨-, -, -, hact⟩, hkids⟩ := hwf
    have htr : ∀ j, ((children j).callTr T (o + childStart children j)).ClockOK :=
      fun j => ih j (hkids j) _
    refine ⟨fun m Γ x hx => ?_, fun m Γ x c' hx => ?_⟩
    · have hbody := Body.actsOn_inline _ htr (body.actions m) _ (hact m)
      intro j mm hm
      simp only [callTr, CallTr.inlined, Action.actionCalls, List.mem_append,
        Action.actionCalls_weakenTail] at hm
      rcases hm with hm | hm | hm
      · exact hx j mm hm
      · exact CallTr.tokenCall_actsOn T body.iface _ m j mm hm
      · exact hbody j mm hm
    · intro j mm hm
      simp only [callTr, CallTr.inlined, Action.actionCalls, List.mem_append,
        Action.actionCalls_weakenTail, Action.actionCalls_readOnly, List.not_mem_nil,
        or_false] at hm
      exact hx j mm hm

/-! ## The flattened schedule's clocks -/

namespace Module

theorem ruleItem_rules {T : Scope} {I : Interface} (n k : Nat) :
    ∀ x ∈ (ruleItem n k : List (SchedItem T I n)), ∃ k', x = .rule k' := by
  intro x hx
  unfold ruleItem at hx
  split at hx
  · simp only [List.mem_singleton] at hx; exact ⟨_, hx⟩
  · simp at hx

/-- The items standing for a subtree's schedule are rules. -/
theorem subSchedule_rules (T : Scope) (I₀ : Interface) (n : Nat) (c : String) {I : Interface}
    (M : Module I) (ro : Nat) : ∀ x ∈ M.subSchedule T I₀ n c ro, ∃ k, x = .rule k := by
  induction M generalizing ro with
  | reg r => simp [subSchedule]
  | mem m => simp [subSchedule]
  | extern e J args => simp [subSchedule]
  | @node S body children ih =>
    intro x hx
    simp only [subSchedule, List.mem_flatMap] at hx
    obtain ⟨y, -, hy⟩ := hx
    cases y with
    | rule i => exact ruleItem_rules n (ro + i.val) x hy
    | inst j => exact ih j _ x hy
    | value m => simp [subItems] at hy
    | action m => simp [subItems] at hy

/-- A rule standing for an item of a well-formed node's schedule for `c`
acts on `c`: one of the node's own rules, inlined, or one of a child's. -/
theorem items_actsOn {T S : Scope} (rules : List (Rule T)) {I₀ : Interface} {body : Body S}
    {children : (j : Fin S.length) → Module S[j].2} {c : String}
    (hwf : (node body children).TreeWF c) (p : List String) (o ro : Nat)
    (hrules : RulesAt rules (.node body children) p o ro)
    (sched : Fin S.length → List (SchedItem T I₀ rules.length))
    (hsched : ∀ j (k : Fin rules.length), .rule k ∈ sched j → Body.ActsOn c rules[k].body)
    (x : SchedItem S body.iface body.rules.length) (hx : x ∈ body.schedule c)
    (k : Fin rules.length) (hk : .rule k ∈ subItems ro sched x) : Body.ActsOn c rules[k].body := by
  obtain ⟨⟨hrc, -, hra, -⟩, hkids⟩ := hwf
  cases x with
  | rule i =>
    simp only [subItems, ruleItem] at hk
    split at hk
    · rename_i hlt
      simp only [List.mem_singleton, SchedItem.rule.injEq] at hk
      subst hk
      have hr := hrules i.val (by simp only [ruleCount]; omega)
      rw [flatRules_own T body children p o i.val i.isLt] at hr
      have hget := (List.getElem?_eq_some_iff.mp hr).2
      show Body.ActsOn c rules[ro + i.val].body
      rw [hget]
      exact Body.actsOn_inline _ (fun j => callTr_clockOK T c (children j) (hkids j) _) _ c
        (by rw [← hrc i hx]; exact hra i)
    · simp at hk
  | inst j => exact hsched j k hk
  | value m => simp [subItems] at hk
  | action m => simp [subItems] at hk

/-- The rules standing for a well-formed subtree's schedule for `c` act on
`c`. -/
theorem subSchedule_actsOn {T : Scope} (rules : List (Rule T)) (I₀ : Interface) (c : String) :
    ∀ {I : Interface} (M : Module I), M.TreeWF c → ∀ (p : List String) (o ro : Nat),
      RulesAt rules M p o ro → ∀ k : Fin rules.length,
      .rule k ∈ M.subSchedule T I₀ rules.length c ro → Body.ActsOn c rules[k].body := by
  intro I M
  induction M with
  | reg r => intro _ p o ro _ k hk; simp [subSchedule] at hk
  | mem m => intro _ p o ro _ k hk; simp [subSchedule] at hk
  | extern e J args => intro _ p o ro _ k hk; simp [subSchedule] at hk
  | @node S body children ih =>
    intro hwf p o ro hrules k hk
    simp only [subSchedule, List.mem_flatMap] at hk
    obtain ⟨x, hx, hk⟩ := hk
    exact items_actsOn rules hwf p o ro hrules _
      (fun j k' hk' => ih j (hwf.2 j) _ _ _ (hrules.child j) k' hk') x hx k hk

/-- The flattening of a well-formed module acts on `c` in the schedule of
`c`. -/
theorem flatten_actsOnClock {c : String} {I : Interface} (M : Module I) (hM : M.TreeWF c) :
    M.flatten.ActsOnClock c := by
  cases M with
  | reg r => trivial
  | mem m => trivial
  | extern e J args => trivial
  | @node S body children =>
    have hrules : RulesAt (flatBody body children).rules (.node body children) [] 0 0 := by
      intro k _; rw [Nat.zero_add]; rfl
    have hsched : ∀ j (k : Fin (flatBody body children).rules.length),
        .rule k ∈ (children j).subSchedule (flatScope children) body.iface
          (flatRulesOf body children).length c (childRuleStart body children j) →
        Body.ActsOn c (flatBody body children).rules[k].body := by
      intro j k hk
      have hrj := hrules.child j
      rw [Nat.zero_add (childRuleStart body children j)] at hrj
      exact subSchedule_actsOn _ body.iface c (children j) (hM.2 j) _ _ _ hrj k hk
    have hkids : ∀ j, ((children j).callTr (flatScope children)
        (0 + childStart children j)).ClockOK :=
      fun j => callTr_clockOK _ c (children j) (hM.2 j) _
    refine ⟨fun k hk => ?_, fun m hm => ?_⟩
    · have hk' : SchedItem.rule k ∈ (body.schedule c).flatMap (topItems fun j =>
          (children j).subSchedule (flatScope children) body.iface
            (flatRulesOf body children).length c (childRuleStart body children j)) := hk
      obtain ⟨x, hx, hkx⟩ := List.mem_flatMap.mp hk'
      refine items_actsOn _ hM [] 0 0 hrules _ hsched x hx k ?_
      cases x with
      | rule i =>
        show .rule k ∈ ruleItem _ (0 + i.val)
        rw [Nat.zero_add]; exact hkx
      | inst j => exact hkx
      | value m => cases hkx with | tail _ h => cases h
      | action m => cases hkx with | tail _ h => cases h
    · have hm' : SchedItem.action m ∈ (body.schedule c).flatMap (topItems fun j =>
          (children j).subSchedule (flatScope children) body.iface
            (flatRulesOf body children).length c (childRuleStart body children j)) := hm
      obtain ⟨x, hx, hmx⟩ := List.mem_flatMap.mp hm'
      have hm'' : .action m ∈ body.schedule c := by
        cases x with
        | rule i =>
          obtain ⟨k, hk⟩ := ruleItem_rules _ _ _ hmx
          cases hk
        | inst j =>
          obtain ⟨k, hk⟩ := subSchedule_rules _ _ _ _ _ _ _ hmx
          cases hk
        | value m' => cases hmx with | tail _ h => cases h
        | action m' =>
          cases hmx with
          | head => exact hx
          | tail _ h => cases h
      obtain ⟨⟨-, hac, -, haa⟩, -⟩ := hM
      exact Body.actsOn_inline _ hkids (body.actions m) c (by rw [← hac m hm'']; exact haa m)

end Module

/-! ## Rule names -/

namespace Module

theorem flatRules_names (T : Scope) {I : Interface} (M : Module I) (p : List String) (o : Nat) :
    (M.flatRules T p o).map (·.name) =
      M.rules.map fun x => String.intercalate "." (p ++ x.1 ++ [x.2.1]) := by
  induction M generalizing p o with
  | reg r => rfl
  | mem m => rfl
  | extern e J args => rfl
  | @node S body children ih =>
    simp only [flatRules, rules, List.map_append, List.map_map, List.map_flatMap]
    congr 1
    · simp [Function.comp_def]
    · congr 1
      funext j
      rw [ih j]
      simp [Function.comp_def, List.append_assoc]

/-- A leaf has no rules. -/
theorem leaves_rules {I : Interface} (M : Module I) : ∀ x ∈ M.leaves, x.2.rules = [] := by
  induction M with
  | reg r => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; rfl
  | mem m => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; rfl
  | extern e J args => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; rfl
  | node body children ih =>
    simp only [leaves, List.mem_append, List.mem_flatMap, List.mem_finRange, true_and,
      List.mem_singleton]
    rintro x (⟨j, hx⟩ | rfl)
    · exact ih j x hx
    · simp [rules, token, tokenBody]

end Module

/-- A node whose children have no rules has only its own. -/
theorem Module.rules_map_of_kids {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (h : ∀ j, (children j).rules = []) :
    (node body children).rules.map (·.2.1) = body.rules.map (·.name) := by
  have h2 : ((List.finRange S.length).flatMap fun j =>
      (children j).rules.map fun (x : List String × String × String) => (S[j].1 :: x.1, x.2)) =
      [] :=
    List.flatMap_eq_nil_iff.mpr fun j _ => by rw [h j]; rfl
  show (body.rules.map (fun (r : Rule S) => (([] : List String), r.name, r.clock)) ++
    (List.finRange S.length).flatMap fun j => (children j).rules.map
      fun (x : List String × String × String) => (S[j].1 :: x.1, x.2)).map
        (fun (x : List String × String × String) => x.2.1) = _
  rw [h2, List.append_nil, List.map_map]
  rfl

/-- The flattening's rules, all at its top, are the design's, named with
their paths. -/
theorem Design.flatten_rules (D : Design) : D.flatten.rules.map (·.2.1) = D.ruleNames := by
  obtain ⟨dname, clocks, rdecls, I, top⟩ := D
  cases top with
  | reg r => rfl
  | mem m => rfl
  | extern e J args => rfl
  | @node S body children =>
    have hk : ∀ k, (flatChildren children k).rules = [] := fun k =>
      Module.flatChildren_of_leaves children (fun x => x.2.rules = [])
        (fun j => Module.leaves_rules (children j)) k
    show (Module.node (flatBody body children) (flatChildren children)).rules.map (·.2.1) = _
    rw [Module.rules_map_of_kids _ _ hk]
    show (flatRulesOf body children).map (·.name) =
      (Module.node body children).rules.map fun x => String.intercalate "." (x.1 ++ [x.2.1])
    rw [Module.flatRules_names]
    simp

/-- The flattening's rules have distinct names if the design's do. -/
theorem Design.flatten_names (D : Design) (h : D.ruleNames.Nodup) :
    (D.flatten.rules.map (·.2.1)).Nodup := by
  rw [D.flatten_rules]; exact h

/-! ## The steps -/

namespace Body

theorem runSteps_flatMap {S₁ S₂ : Scope} {I : Interface} {n₁ n₂ : Nat} {X Y : Type}
    (env : TickEnv I) (f : X × TickOut I × Fired → SchedItem S₁ I n₁ → X × TickOut I × Fired)
    (g : Y × TickOut I × Fired → SchedItem S₂ I n₂ → Y × TickOut I × Fired)
    (t : SchedItem S₁ I n₁ → List (SchedItem S₂ I n₂))
    (Rel : X × TickOut I × Fired → Y × TickOut I × Fired → Prop) :
    ∀ (l : List (SchedItem S₁ I n₁)) (a : X × TickOut I × Fired) (b : Y × TickOut I × Fired),
      Rel a b →
      (∀ x ∈ l, ∀ a b, Rel a b →
        Rel (f a x) ((t x).foldl g b) ∧ itemSteps env x a (f a x) = runSteps env g (t x) b) →
      runSteps env f l a = runSteps env g (l.flatMap t) b
  | [], _, _, _, _ => rfl
  | x :: l, a, b, hab, h => by
    obtain ⟨h1, h2⟩ := h x List.mem_cons_self a b hab
    rw [List.flatMap_cons, runSteps_append]
    show itemSteps env x a (f a x) ++ runSteps env f l (f a x) = _
    rw [h2, runSteps_flatMap env f g t Rel l _ _ h1 fun y hy => h y (List.mem_cons_of_mem _ hy)]

/-- An output read is the same step when the results agree up to failures. -/
theorem itemSteps_value {S₁ S₂ : Scope} {I : Interface} {n₁ n₂ : Nat} {X Y : Type}
    (env : TickEnv I) (m : Fin I.values.length) (b₁ a₁ : X × TickOut I × Fired)
    (b₂ a₂ : Y × TickOut I × Fired) (h : a₁.2.1.forget = a₂.2.1.forget) :
    itemSteps (S := S₁) (n := n₁) env (.value m) b₁ a₁ =
      itemSteps (S := S₂) (n := n₂) env (.value m) b₂ a₂ := by
  have hv := congrFun (congrArg TickOut.values h) m
  simp only [TickOut.forget] at hv
  simp only [itemSteps]
  generalize a₁.2.1.values m = o₁ at hv ⊢
  generalize a₂.2.1.values m = o₂ at hv ⊢
  rcases o₁ with _ | (f₁ | r₁) <;> rcases o₂ with _ | (f₂ | r₂) <;> simp_all [Except.mapError]

/-- An input driven is the same step when the results agree up to failures. -/
theorem itemSteps_action {S₁ S₂ : Scope} {I : Interface} {n₁ n₂ : Nat} {X Y : Type}
    (env : TickEnv I) (m : Fin I.actions.length) (b₁ a₁ : X × TickOut I × Fired)
    (b₂ a₂ : Y × TickOut I × Fired) (h : a₁.2.1.forget = a₂.2.1.forget) :
    itemSteps (S := S₁) (n := n₁) env (.action m) b₁ a₁ =
      itemSteps (S := S₂) (n := n₂) env (.action m) b₂ a₂ := by
  have hv := congrFun (congrArg TickOut.actions h) m
  simp only [TickOut.forget] at hv
  simp only [itemSteps]
  generalize a₁.2.1.actions m = o₁ at hv ⊢
  generalize a₂.2.1.actions m = o₂ at hv ⊢
  cases env.actions m <;> rcases o₁ with _ | (f₁ | r₁) <;> rcases o₂ with _ | (f₂ | r₂) <;>
    simp_all [Except.mapError]

end Body

/-- The steps a tick of the flattening stands for, from the flattened
state, are those of the tick of the module: item by item of the top
node's schedule, the same rules fire and the same outputs and inputs
succeed, with the same results (`TopRel`). -/
theorem Module.flatten_tickSteps {I : Interface} (M : Module I) (O : Oracle) (c : String)
    (env : TickEnv I) (R : M.State O) :
    M.flatten.tickSteps .fjfj O c env (M.flatState O R) = M.tickSteps .fjfj O c env R := by
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e J args => rfl
  | @node S body children =>
    have hR : ∀ j, Module.StateAt O (flatChildren children)
        ((Module.node body children).flatState O R) (children j)
        (0 + Module.childStart children j) (R j) := fun j => by
      rw [Nat.zero_add]; exact Module.stateAt_flatState O body children R j
    have hf : ∀ acc item, ∃ xs,
        (topItem .fjfj O c (flatBody body children) (flatChildren children) env
          ((Module.node body children).flatState O R) acc item).2.2.fired = acc.2.2.fired ++ xs :=
      fun acc item => Body.runItem_fired .fjfj _ _ _ _ _ _ item acc
    show Body.runSteps env (topItem .fjfj O c (flatBody body children) (flatChildren children) env
          ((Module.node body children).flatState O R))
        ((body.schedule c).flatMap (Module.topItems fun j => (children j).subSchedule
          (flatScope children) body.iface (flatRulesOf body children).length c
          (Module.childRuleStart body children j)))
        (Log.empty (Module.node (flatBody body children) (flatChildren children)),
          TickOut.empty _, Fired.empty) =
      Body.runSteps env (topItem .fjfj O c body children env R) (body.schedule c)
        (Log.empty (Module.node body children), TickOut.empty _, Fired.empty)
    symm
    refine Body.runSteps_flatMap env _ _ _ (TopRel (flatChildren children) children) _ _ _
      ⟨fun j => LogAt.empty (children j) _ (placed_children₀ children j), rfl, rfl⟩ ?_
    intro x _ a b hab
    have hrel : TopRel (flatChildren children) children
        (topItem .fjfj O c body children env R a x)
        ((Module.topItems (fun j => (children j).subSchedule (flatScope children) body.iface
            (flatRulesOf body children).length c (Module.childRuleStart body children j)) x).foldl
          (topItem .fjfj O c (flatBody body children) (flatChildren children) env
            ((Module.node body children).flatState O R)) b) := by
      cases x with
      | rule i => exact top_rule body children _ _ _ env R _ hR i a b hab
      | inst j => exact top_inst c body children _ env R _ hR j a b hab
      | value m => exact top_value body children _ _ env R _ hR _ m a b hab
      | action m => exact top_action body children _ _ env R _ hR _ m a b hab
    refine ⟨hrel, ?_⟩
    have hfa : b.2.2.fired = a.2.2.fired := by
      have := congrArg Fired.fired hab.fired; exact this
    have hfa' := congrArg Fired.fired hrel.fired
    cases x with
    | rule i =>
      simp only [Module.topItems]
      refine Eq.trans ?_ (Body.runSteps_fires env _ hf _ b (Module.ruleItem_rules _ _)).symm
      simp only [Body.itemSteps]
      rw [hfa]
      congr 2
      exact hfa'.symm
    | inst j =>
      simp only [Module.topItems]
      refine Eq.trans ?_
        (Body.runSteps_fires env _ hf _ b (Module.subSchedule_rules _ _ _ _ _ _)).symm
      simp only [Body.itemSteps]
      rw [hfa]
      congr 2
      exact hfa'.symm
    | value m =>
      simp only [Module.topItems, Body.runSteps, List.append_nil] at hrel ⊢
      exact Body.itemSteps_value env m _ _ _ _ hrel.out.symm
    | action m =>
      simp only [Module.topItems, Body.runSteps, List.append_nil] at hrel ⊢
      exact Body.itemSteps_action env m _ _ _ _ hrel.out.symm

/-- The steps a tick of a design's flattening stands for, from the
flattened state, are those of the design's tick. -/
theorem Design.flatten_tickSteps (D : Design) (O : Oracle) (c : String) (env : TickEnv D.iface)
    (R : D.State O) (resets : String → Bool) :
    D.flatten.tickSteps .fjfj O c env (D.flatState O R) resets =
      D.tickSteps .fjfj O c env R resets := by
  simp only [Design.tickSteps]
  rw [show D.flatten.top.tickSteps .fjfj O c env (D.flatState O R) =
    D.top.tickSteps .fjfj O c env R from D.top.flatten_tickSteps O c env R]
  rfl

/-! ## The kernel -/

/-- A run of the flattening's kernel from a flattened state is a run of
the design's kernel, through the same steps, to a state whose flattening
it ends in. The design's externs, if any, have no rules. -/
theorem Design.Replays.of_flatten {O : Oracle} {D : Design}
    (hO : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = [])
    {steps : List (TickStep D.flatten.iface)} {s₁ s₁' : D.flatten.State O}
    (h : D.flatten.Replays .fjfj O steps s₁ s₁') :
    ∀ s, s₁ = D.flatState O s → ∃ s', D.Replays .fjfj O steps s s' ∧ s₁' = D.flatState O s' := by
  induction h with
  | nil s₁ => intro s hs; exact ⟨s, .nil s, hs⟩
  | @fire name s₁ s₂ s₃ rest hf _ ih =>
    intro s hs
    subst hs
    have ha := D.flatten_fire O hO name s
    rw [hf] at ha
    rcases hd : D.fire .fjfj O name s with f | s'
    · rw [hd] at ha; exact (ha : False).elim
    · rw [hd] at ha
      obtain ⟨s'', hr, he⟩ := ih s' ha
      exact ⟨s'', .fire hd hr, he⟩
  | @action m arg s₁ s₂ s₃ rest hf _ ih =>
    intro s hs
    subst hs
    have ha : Agree (fun s₁ s₂ => s₁ = D.flatState O s₂)
        (D.flatten.callAction .fjfj O m arg (D.flatState O s)) (D.callAction .fjfj O m arg s) :=
      D.top.flatten_denot_action O m s arg
    rw [hf] at ha
    rcases hd : D.callAction .fjfj O m arg s with f | s'
    · rw [hd] at ha; exact (ha : False).elim
    · rw [hd] at ha
      obtain ⟨s'', hr, he⟩ := ih s' ha
      exact ⟨s'', .action hd hr, he⟩
  | @value m arg ret s₁ s₃ rest hf _ ih =>
    intro s hs
    subst hs
    have ha : Agree Eq (D.flatten.callValue .fjfj O m arg (D.flatState O s))
        (D.callValue .fjfj O m arg s) :=
      D.top.flatten_denot_value O m s arg
    rw [hf] at ha
    rcases hd : D.callValue .fjfj O m arg s with f | r
    · rw [hd] at ha; exact (ha : False).elim
    · rw [hd] at ha
      obtain ⟨s'', hr, he⟩ := ih s rfl
      exact ⟨s'', .value (hd.trans (congrArg Except.ok (ha : ret = r).symm)) hr, he⟩
  | @reset rs s₁ s₃ rest _ ih =>
    intro s hs
    subst hs
    have hrs : D.flatten.reset O rs (D.flatState O s) = D.flatState O (D.reset O rs s) :=
      D.top.flatten_reset O (D.resetClocks rs) rs s
    obtain ⟨s'', hr, he⟩ := ih _ hrs
    exact ⟨s'', .reset hr, he⟩

/-! ## The theorem -/

/-- **One rule at a time for module trees** (Kôika, Theorem 1, in the form
of `Design.oraat`), for every design, whatever its nesting, in
`Mode.fjfj`: a tick of a declared clock `c` is explained by the kernel.
The steps the tick stands for (`Design.tickSteps`: the rules that fire,
the nodes' own and their sub-modules' wherever the schedules run them,
named with their paths; the inputs driven and the outputs read
successfully, at their places in the top's schedule; then the resets
asserted) succeed one at a time in the kernel and reach the state the
tick commits, and every output read returns in the kernel what it
returned in the tick (`Design.Replays`).

The hypotheses are `Design.oraat_externs`'s with the flatness gone: the
design's externs are call-driven under the oracle (`Oracle.CallDrivenOn`)
and have no rules of their own (which the flattening would list after the
design's), well-formedness, distinct rule names (as the kernel names them,
with their paths), a declared clock, and every asserted reset a reset of
`c`. The proof applies `Design.oraat_of` to the flattening and carries the
run back to the design (see the module's documentation). `Mode.fjfj` is
the mode in which flattening is correct. -/
theorem Design.oraat_tree_externs (O : Oracle) (D : Design) (hO : O.CallDrivenOn D)
    (hrules : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays .fjfj O (D.tickSteps .fjfj O c env R resets) R (D.tick .fjfj O c env R resets).1 := by
  have h := Design.oraat_of .fjfj O D.flatten (D.top.flatten_flatOK hO)
    (D.top.flatten_actsOnClock (D.treeWF hwf hc))
    (D.top.flatten_resetsDeclared D.resets (D.resetsDeclared hwf)) (D.flatten_names hnames) hres
    env (D.flatState O R)
  rw [(D.flatten_tick O c env R resets).1, D.flatten_tickSteps O c env R resets] at h
  obtain ⟨s', hs', he⟩ := Replays.of_flatten hrules h R rfl
  rw [D.flatState_injective O he]
  exact hs'

/-- **One rule at a time for module trees without externs**
(`Design.oraat_tree_externs`, whose hypotheses on the oracle hold of every
oracle when there are no externs). -/
theorem Design.oraat_tree (O : Oracle) (D : Design) (hno : D.externs = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays .fjfj O (D.tickSteps .fjfj O c env R resets) R (D.tick .fjfj O c env R resets).1 :=
  D.oraat_tree_externs O (fun p e J args hm => by simp [hno] at hm)
    (fun p e J args hm => by simp [hno] at hm)
    hwf hnames hc hres env R

/-- The kernel events of a tick of a design without externs run from the
state the tick started in to the state it commits (`oraat_tree`). -/
theorem Design.oraat_tree_run (O : Oracle) (D : Design) (hno : D.externs = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.run .fjfj O (D.tickEvents .fjfj O c env R resets) R =
      .ok (D.tick .fjfj O c env R resets).1 :=
  (D.oraat_tree O hno hwf hnames hc hres env R).run

/-- The kernel events of a tick of a design whose externs are call-driven
and have no rules run from the state the tick started in to the state it
commits (`oraat_tree_externs`). -/
theorem Design.oraat_tree_externs_run (O : Oracle) (D : Design) (hO : O.CallDrivenOn D)
    (hrules : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.run .fjfj O (D.tickEvents .fjfj O c env R resets) R =
      .ok (D.tick .fjfj O c env R resets).1 :=
  (D.oraat_tree_externs O hO hrules hwf hnames hc hres env R).run

/-- A result the tick of a design gives the environment is the flattening's,
when it is a success. -/
theorem TickOut.forget_ok {ε A : Type} {f : ε → ε} {x : Option (Except ε A)} {y : Except ε A}
    {v : A} (h : x.map (Except.mapError f) = some (y.mapError f)) (hy : y = .ok v) :
    x = some (.ok v) := by
  subst hy
  rcases x with _ | (e | r)
  · cases h
  · cases h
  · simp only [Option.map_some, Option.some.injEq] at h
    cases h; rfl

/-- The rules the tick of a design reports as fired are, in order, those its
steps fire. Every design, every oracle. -/
theorem Design.tickSteps_fired_tree (O : Oracle) (D : Design) (c : String)
    (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool) :
    (D.tickSteps .fjfj O c env R resets).filterMap TickStep.rule? =
      (D.tick .fjfj O c env R resets).2.fired.fired := by
  rw [← D.flatten_tickSteps O c env R resets]
  exact (D.flatten.tickSteps_fired .fjfj O (D.top.flatten_flatExt) c env (D.flatState O R)
    resets).trans (D.flatten_tick O c env R resets).2.2.1

/-- Every output the tick of a design reads successfully is a read among its
steps, with the argument the environment gave. -/
theorem Design.tickSteps_value_tree (O : Oracle) (D : Design) (c : String)
    (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool)
    {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick .fjfj O c env R resets).2.out.values m = some (.ok v)) :
    TickStep.value m (env.values m) v ∈ D.tickSteps .fjfj O c env R resets := by
  rw [← D.flatten_tickSteps O c env R resets]
  refine D.flatten.tickSteps_value .fjfj O (D.top.flatten_flatExt) c env (D.flatState O R)
    resets ?_
  have hout := congrFun (congrArg TickOut.values (D.flatten_tick O c env R resets).2.2.2.2) m
  simp only [TickOut.forget, h, Option.map_some] at hout
  exact TickOut.forget_ok hout rfl

/-- Every input the tick of a design takes is an action among its steps,
with the argument the environment gave. -/
theorem Design.tickSteps_action_tree (O : Oracle) (D : Design) (c : String)
    (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool)
    {m : Fin D.iface.actions.length}
    (h : (D.tick .fjfj O c env R resets).2.out.actions m = some (.ok ())) :
    ∃ v, env.actions m = some v ∧ TickStep.action m v ∈ D.tickSteps .fjfj O c env R resets := by
  rw [← D.flatten_tickSteps O c env R resets]
  refine D.flatten.tickSteps_action .fjfj O (D.top.flatten_flatExt) c env (D.flatState O R)
    resets ?_
  have hout := congrFun (congrArg TickOut.actions (D.flatten_tick O c env R resets).2.2.2.2) m
  simp only [TickOut.forget, h, Option.map_some] at hout
  exact TickOut.forget_ok hout rfl

/-- An output read in a tick of a design is replayed: the read is among
the steps, and returns what it returned in the tick, in the state the
steps before it reach. -/
theorem Design.replays_value_tree {O : Oracle} {D : Design} {c : String} {env : TickEnv D.iface}
    {R : D.State O} {resets : String → Bool}
    (hrep : D.Replays .fjfj O (D.tickSteps .fjfj O c env R resets) R
      (D.tick .fjfj O c env R resets).1)
    {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick .fjfj O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps .fjfj O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run .fjfj O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue .fjfj O m (env.values m) s = .ok v := by
  obtain ⟨pre, post, hsplit⟩ := List.append_of_mem (D.tickSteps_value_tree O c env R resets h)
  rw [hsplit] at hrep
  obtain ⟨s, hs, hv⟩ := hrep.value_of
  exact ⟨pre, post, s, hsplit, hs, hv⟩

/-- **The outputs of a tick** of a design without externs, under
`oraat_tree`'s hypotheses: every output the environment reads successfully
returns the same in the kernel, in the state that the tick's kernel events
before the read reach. -/
theorem Design.oraat_tree_value (O : Oracle) (D : Design) (hno : D.externs = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick .fjfj O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps .fjfj O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run .fjfj O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue .fjfj O m (env.values m) s = .ok v :=
  Design.replays_value_tree (D.oraat_tree O hno hwf hnames hc hres env R) h

/-- **The outputs of a tick** of a design whose externs are call-driven and
have no rules, under `oraat_tree_externs`'s hypotheses: every output the
environment reads successfully returns the same in the kernel, in the state
that the tick's kernel events before the read reach. -/
theorem Design.oraat_tree_externs_value (O : Oracle) (D : Design) (hO : O.CallDrivenOn D)
    (hrules : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick .fjfj O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps .fjfj O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run .fjfj O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue .fjfj O m (env.values m) s = .ok v :=
  Design.replays_value_tree (D.oraat_tree_externs O hO hrules hwf hnames hc hres env R) h

end Tuna
