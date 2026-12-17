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
  without externs): its children are the tree's registers, memories,
  externs and reset levels and the tokens of its sub-modules, which are nodes with neither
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
  (`TopRel`), rule by rule and output by output; the flattening has the
  tree's resets, so the tick sets the same levels around them, which
  commute with `flatState` (`Design.flatten_tickSteps`,
  `Design.flatten_setLevels`).
- The kernel of the flattening replays them, so the kernel of the tree
  replays them too (`Design.Replays.of_flatten`, by `Design.flatten_fire`
  and the other parts of `Design.flatten_denot`, a level by
  `Design.flatten_level`, step by step, which ask
  that the tree's externs have no rules of their own), to a state
  whose flattening is the state the flattening's tick commits, which is
  the flattening of the state the tree's tick commits; `flatState` is
  injective.
-/

@[expose] public section

namespace Tuna

/-- No derived reset of a design whose derived resets are apart is named
as one of its reset ports, as a reset its modules name without declaring
it (`Module.resetNamesUp`), or as another derived reset
(`Design.derivedClashes`). -/
theorem Design.DerivedApart.not_clash {D : Design} (h : D.DerivedApart) :
    ∀ n ∈ D.derivedNames, ¬ ((D.resets.map (·.name)).contains n || D.top.resetNamesUp.contains n ||
      decide (D.derivedNames.count n ≥ 2)) = true := by
  have he := List.map_eq_nil_iff.mp h
  intro n hn hp
  have hm := List.mem_eraseDups.mpr ((List.mem_filter (p := fun n =>
    (D.resets.map (·.name)).contains n || D.top.resetNamesUp.contains n ||
      decide (D.derivedNames.count n ≥ 2))).mpr ⟨hn, hp⟩)
  rw [he] at hm
  exact List.not_mem_nil hm

/-- A design whose derived resets are apart (`Design.DerivedApart`, no
problem of `Design.derivedClashes`) has its top module's apart. -/
theorem Design.derivedApart_top {D : Design} (h : D.DerivedApart) : D.top.DerivedApart := by
  have hf := h.not_clash
  have hd : D.derivedNames = D.top.derivedDotted := rfl
  refine ⟨?_, fun x hx hmem => ?_⟩
  · rw [← hd]
    refine List.nodup_iff_count.mpr fun n => ?_
    by_cases hn : n ∈ D.derivedNames
    · have := hf n hn
      simp only [Bool.or_eq_true, decide_eq_true_eq, not_or] at this
      omega
    · rw [List.count_eq_zero_of_not_mem hn]; omega
  · rw [← hd] at hmem
    have := hf x hmem
    simp only [Bool.or_eq_true, not_or] at this
    exact this.1.2 (List.contains_iff_mem.mpr hx)

/-- A well-formed design's derived resets are apart (`Design.problems`
holds `Design.derivedClashes`). -/
theorem Design.derivedApart_of_wf {D : Design} (hwf : D.WF) : D.DerivedApart :=
  (List.append_eq_nil_iff.mp (List.append_eq_nil_iff.mp (List.append_eq_nil_iff.mp hwf).2).1).2

/-! ## Definitions -/

/-- A call translation keeps clocks, the instances of `T` bound by `bs`
and the translated instance's ports seen through `σ`: an action call of a
method, with an argument that acts on the clock the method's clock is
connected to, becomes code that acts on that clock, and a value call
becomes code that acts on whatever clock its argument acts on. -/
def CallTr.ClockOK {T : Scope} {I : Interface} (bs : Fin T.length → Binding) (σ : Binding)
    (tr : CallTr T I) : Prop :=
  (∀ (m : Fin I.actions.length) {Γ : Ctx} (x : Action T Γ I.actions[m].arg),
    Body.ActsOn bs (σ.clock I.actions[m].clock) x →
      Body.ActsOn bs (σ.clock I.actions[m].clock) (tr.action m x)) ∧
  ∀ (m : Fin I.values.length) {Γ : Ctx} (x : Action T Γ I.values[m].arg) (c : String),
    Body.ActsOn bs c x → Body.ActsOn bs c (tr.value m x)

/-! ## The flattening is flat -/

namespace Module

theorem externs_child {S : Scope} {body : Body S} {children : (j : Fin S.length) → Module S[j].2}
    (h : (node body children).externs = []) (j : Fin S.length) : (children j).externs = [] := by
  simp_all [externs]

/-- What holds of a node's children's leaves and of its token holds of its
leaves: the step of the proofs by induction that a property holds of every
leaf of a tree. -/
private theorem forall_mem_leaves_node {S : Scope} {body : Body S}
    {children : (j : Fin S.length) → Module S[j].2} {P : SomeModule → Prop}
    (hkids : ∀ j, ∀ x ∈ (children j).leaves, P x) (htok : P ⟨_, token body.iface⟩) :
    ∀ x ∈ (node body children).leaves, P x := by
  simp only [leaves, List.mem_append, List.mem_flatMap, List.mem_finRange, true_and,
    List.mem_singleton]
  rintro x (⟨j, hx⟩ | rfl)
  · exact hkids j x hx
  · exact htok

/-- The leaves of a tree without externs are plain: registers, memories and
tokens. -/
theorem leaves_isPlainLeaf {I : Interface} (M : Module I) (h : M.externs = []) :
    ∀ x ∈ M.leaves, x.2.isPlainLeaf = true := by
  induction M with
  | node body children ih => exact forall_mem_leaves_node (fun j => ih j (externs_child h j)) rfl
  | _ => simp_all [leaves, externs, isPlainLeaf]

/-- The flattening of a module without externs is flat. -/
theorem flatten_flat {I : Interface} (M : Module I) (h : M.externs = []) :
    M.flatten.flat = true := by
  cases M with
  | node body children =>
    simp only [flatten, flat, List.all_eq_true, List.mem_finRange, true_implies]
    exact flatChildren_of_leaves children (fun x => x.2.isPlainLeaf = true)
      (fun j => leaves_isPlainLeaf (children j) (externs_child h j))
  | _ => simp_all [externs, flatten, flat]

/-- The leaves of a tree are leaves a flat module may have: registers,
memories, externs and tokens. -/
theorem leaves_isFlatLeaf {I : Interface} (M : Module I) :
    ∀ x ∈ M.leaves, x.2.isFlatLeaf = true := by
  induction M with
  | node body children ih => exact forall_mem_leaves_node ih rfl
  | _ => simp [leaves, isFlatLeaf]

/-- Every flattening is flat, its externs included. -/
theorem flatten_flatExt {I : Interface} (M : Module I) : M.flatten.flatExt = true := by
  cases M with
  | node body children =>
    simp only [flatten, flatExt, List.all_eq_true, List.mem_finRange, true_implies]
    exact flatChildren_of_leaves children (fun x => x.2.isFlatLeaf = true)
      (fun j => leaves_isFlatLeaf (children j))
  | _ => rfl

/-- The leaves of a tree whose externs are call-driven are leaves the proof
of `Design.oraat_of` takes. -/
theorem leaves_leafOK {O : Oracle} {I : Interface} (M : Module I)
    (h : ∀ p e J args, (p, e, J, args) ∈ M.externs → (O.denot e J args).CallDriven) :
    ∀ x ∈ M.leaves, x.2.LeafOK O := by
  induction M with
  | node body children ih =>
    exact forall_mem_leaves_node
      (fun j => ih j fun p e J args hm => h _ e J args (mem_externs_child j hm)) rfl
  | _ => simp_all [leaves, externs, LeafOK]

/-- The flattening of a tree whose externs are call-driven is a flat
module the proof of `Design.oraat_of` takes. -/
theorem flatten_flatOK {O : Oracle} {I : Interface} (M : Module I)
    (h : ∀ p e J args, (p, e, J, args) ∈ M.externs → (O.denot e J args).CallDriven) :
    M.flatten.FlatOK O := by
  cases M with
  | node body children =>
    exact flatChildren_of_leaves children (fun x => x.2.LeafOK O)
      (fun j => leaves_leafOK (children j) fun p e J args hm => h _ e J args
        (mem_externs_child j hm))
  | _ => simp_all [externs, flatten, FlatOK]

/-- A module without sub-instances, rules and derived resets is a leaf a
flat module may have. -/
theorem isFlatLeaf_of_isAtom {I : Interface} (M : Module I) (h : M.isAtom) (hr : M.rules = [])
    (hd : M.derived = []) : M.isFlatLeaf := by
  cases M <;> simp_all [rules, derived, isAtom, isFlatLeaf, isPlainLeaf]

/-- `Module.IsFlat` without rules below the top is `flatExt`: the form of
`Design.oraat_externs` for `IsFlat`. The rules below the top are those of
childless nodes, which `IsFlat` allows; so are the derived resets below
the top. -/
theorem flatExt_of_isFlat {I : Interface} (M : Module I) (h : M.IsFlat)
    (hrules : ∀ x ∈ M.rules, x.1 = []) (hder : ∀ x ∈ M.derived, x.1 = []) : M.flatExt := by
  cases M with
  | @node S body children =>
    simp only [IsFlat, isFlat, flatExt, List.all_eq_true, List.mem_finRange, true_implies] at h ⊢
    refine fun j => isFlatLeaf_of_isAtom (children j) (h j)
      (List.eq_nil_iff_forall_not_mem.mpr fun y hy => ?_)
      (List.eq_nil_iff_forall_not_mem.mpr fun y hy => ?_)
    · have := hrules (S[j].1 :: y.1, y.2.1, (body.binds j).clock y.2.2) (by simp only [rules]; grind)
      simp at this
    · have := hder (S[j].1 :: y.1, y.2.1, (body.binds j).clock y.2.2.1, y.2.2.2)
        (by simp only [derived]; grind)
      simp at this
  | _ => rfl

/-! ## Resets -/

/-- A flat leaf whose binding is a tree leaf's: a register's reset is
declared through it as through the tree leaf's. -/
theorem leaves_resetsDeclared (rdecls : List ResetPort) {I : Interface} (M : Module I)
    (σ : Binding) (path : List String) (h : M.ResetsDeclared rdecls σ path) :
    ∀ x ∈ M.leaves.zip (M.leafBinds σ path), ∀ q, x.1.2.ResetsDeclared rdecls x.2 q := by
  induction M generalizing σ path with
  | @node S body children ih =>
    simp only [leaves, leafBinds]
    rw [List.zip_append (by simp [length_leaves, length_leafBinds])]
    simp only [List.mem_append, List.zip_cons_cons, List.zip_nil_left, List.mem_singleton]
    rintro x (hx | rfl)
    · rw [zip_flatMap _ _ _ (fun j => by simp [length_leaves, length_leafBinds])] at hx
      obtain ⟨j, -, hj⟩ := List.mem_flatMap.mp hx
      exact ih j _ _ (h j) x hj
    · exact fun _ j => j.elim0
  | _ =>
    simp only [leaves, leafBinds, List.zip_cons_cons, List.zip_nil_left, List.mem_singleton]
    rintro x rfl q
    exact h

/-- The flattening's registers are the tree's, bound to the same ports. -/
theorem flatten_resetsDeclared (rdecls : List ResetPort) {I : Interface} (M : Module I)
    (h : M.ResetsDeclared rdecls .id []) : M.flatten.ResetsDeclared rdecls .id [] := by
  cases M with
  | @node S body children =>
    intro k
    rw [Binding.withDerived_nil_comp]
    have hpair := flatLeaf_binds body children k
    have hmem : ((⟨_, flatChildren children k⟩ : SomeModule), (flatBody body children).binds k) ∈
        (List.finRange S.length).flatMap fun j =>
          (children j).leaves.zip ((children j).leafBinds (body.binds j) [S[j].1]) := hpair
    obtain ⟨j, -, hj⟩ := List.mem_flatMap.mp hmem
    have hj' := h j
    rw [Binding.withDerived_nil_comp, List.nil_append] at hj'
    exact leaves_resetsDeclared rdecls (children j) (body.binds j) [S[j].1] hj' _ hj _
  | _ => exact h
end Module

/-! ## Clocks of inlined code -/

theorem Action.actionCalls_weakenTail {S : Scope} {Γ Δ : Ctx} {τ : Ty} (a : Action S Δ τ) :
    (a.weakenTail (Γ := Γ)).actionCalls = a.actionCalls := by
  induction a <;> simp_all [Action.weakenTail, Action.actionCalls]

theorem Action.actionCalls_readOnly {S : Scope} {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    a.readOnly.actionCalls = [] := by
  induction a <;> simp_all [Action.readOnly, Action.actionCalls]

namespace Body

/-- An inlined action acts on the clock its source's clock is connected
to, when the translations of the calls keep clocks: the source's
instances are bound by `binds` and its ports seen through `σ`, the
inlined code's instances bound by `bs`. -/
theorem actsOn_inline {S T : Scope} (tr : (j : Fin S.length) → CallTr T S[j].2)
    (bs : Fin T.length → Binding) (binds : Fin S.length → Binding) (σ : Binding)
    (htr : ∀ j, (tr j).ClockOK bs (σ.comp (binds j))) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ c, ActsOn binds c a → ActsOn bs (σ.clock c) (a.inline tr) := by
  induction a with
  | callValue j m arg ih =>
    -- a value call acts on the clocks its argument acts on
    exact fun c h => (htr j).2 m (arg.inline tr) _ (ih c h)
  | callAction j m arg ih =>
    -- an action call acts on its method's clock and on its argument's
    intro c h
    have hcl : (binds j).clock S[j].2.actions[m].clock = c := h j m (by simp [Action.actionCalls])
    have e : (σ.comp (binds j)).clock S[j].2.actions[m].clock = σ.clock c := congrArg σ.clock hcl
    have := (htr j).1 m (arg.inline tr)
      (e ▸ ih c fun j' mm hm => h j' mm (by simp [Action.actionCalls, hm]))
    exact e ▸ this
  | _ => simp_all only [ActsOn, Action.inline, Action.actionCalls, List.mem_append, or_imp,
      forall_and, List.not_mem_nil, false_imp_iff, implies_true, and_self]

end Body

/-- A leaf's calls, moved to its place `p`, keep their clocks, the place
bound by `σ`. -/
theorem CallTr.leafAt_clockOK (T : Scope) (bs : Fin T.length → Binding) (σ : Binding)
    (I : Interface) (p : Nat) (hb : ∀ hp : p < T.length, bs ⟨p, hp⟩ = σ) :
    (CallTr.leafAt T I p).ClockOK bs σ := by
  refine ⟨fun m Γ x hx => ?_, fun m Γ x c hx => ?_⟩ <;> dsimp only [CallTr.leafAt] <;>
    split <;> (try split) <;> try (intro j mm hm; simp [Action.actionCalls] at hm; done)
  · -- an action call at the leaf's place: on the method's clock, and the argument's calls
    rename_i hp h
    subst h
    intro j mm hm
    simp only [Action.callActionAs, Action.actionCalls, List.mem_append, List.mem_singleton,
      Prod.mk.injEq] at hm
    rcases hm with hm | ⟨rfl, hmm⟩
    · exact hx j mm hm
    · obtain rfl : mm = m := Fin.ext hmm
      rw [hb hp]
      rfl
  · -- a value call at the leaf's place: only the argument's calls
    rename_i hp h
    subst h
    exact hx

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

/-- The call of a token for a method acts on the clock the method's clock
is connected to, the token's place bound by `σ`. -/
theorem CallTr.tokenCall_actsOn (T : Scope) (bs : Fin T.length → Binding) (σ : Binding)
    (I : Interface) (p : Nat) (hb : ∀ hp : p < T.length, bs ⟨p, hp⟩ = σ)
    (m : Fin I.actions.length) {Γ : Ctx} :
    Body.ActsOn bs (σ.clock I.actions[m].clock) (CallTr.tokenCall T I p m (Γ := Γ)) := by
  unfold CallTr.tokenCall
  split <;> (try split) <;> try (intro j mm hm; simp [Action.actionCalls] at hm; done)
  -- the call of the token's method for `m`
  rename_i hp h
  intro j mm hm
  simp only [Action.actionCalls, List.nil_append, List.mem_singleton, Prod.mk.injEq] at hm
  obtain ⟨rfl, hmm⟩ := hm
  rw [hb hp]
  exact congrArg σ.clock (token_clock h mm m hmm)

/-- The translation of the calls of a tree whose code is on its clocks
(`MethodsOK`), placed where `BindsAt` says, keeps clocks: its action
methods act on their clocks, and its value methods, made read-only, act on
none. -/
theorem Module.callTr_clockOK (T : Scope) (bs : Fin T.length → Binding) :
    ∀ {I : Interface} (M : Module I), M.MethodsOK → ∀ o σ path, BindsAt bs M o σ path →
      (M.callTr T o).ClockOK bs σ := by
  intro I M
  induction M with
  | @node S body children ih =>
    intro hwf o σ path hb
    obtain ⟨⟨-, hact⟩, hkids⟩ := hwf
    -- a code's clocks are its binding's clocks, which naming the derived
    -- resets (`Binding.withDerived`) leaves alone
    have htr : ∀ j, ((children j).callTr T (o + childStart children j)).ClockOK bs
        (σ.comp (body.binds j)) :=
      fun j => (ih j (hkids j) _ _ _ (hb.1 j) :)
    refine ⟨fun m Γ x hx => ?_, fun m Γ x c' hx => ?_⟩
    · -- an inlined action method: the argument's calls, the token's, and the body's
      have hbody := Body.actsOn_inline _ bs body.binds σ htr (body.actions m) _ (hact m)
      intro j mm hm
      simp only [callTr, CallTr.inlined, Action.actionCalls, List.mem_append,
        Action.actionCalls_weakenTail] at hm
      rcases hm with hm | hm | hm
      · exact hx j mm hm
      · exact CallTr.tokenCall_actsOn T bs σ body.iface _ hb.2 m j mm hm
      · exact hbody j mm hm
    · -- an inlined value method, read-only: only the argument's calls
      intro j mm hm
      simp only [callTr, CallTr.inlined, Action.actionCalls, List.mem_append,
        Action.actionCalls_weakenTail, Action.actionCalls_readOnly, List.not_mem_nil,
        or_false] at hm
      exact hx j mm hm
  | _ => exact fun _ o σ _ hb => CallTr.leafAt_clockOK T bs σ _ o hb

/-! ## The flattened schedule's clocks -/

namespace Module

theorem ruleItem_rules {T : Scope} {I : Interface} (n k : Nat) :
    ∀ x ∈ (ruleItem n k : List (SchedItem T I n)), ∃ k', x = .rule k' := by
  unfold ruleItem
  split <;> simp

/-- The items standing for a subtree's schedule are rules. -/
theorem subSchedule_rules (T : Scope) (I₀ : Interface) (n : Nat) (c : String) {I : Interface}
    (M : Module I) (ro : Nat) : ∀ x ∈ M.subSchedule T I₀ n c ro, ∃ k, x = .rule k := by
  induction M generalizing ro c with
  | node body children ih =>
    simp only [subSchedule, List.mem_flatMap]
    rintro x ⟨y, -, hy⟩
    cases y with
    | rule i => exact ruleItem_rules n (ro + i.val) x hy
    | inst j =>
      obtain ⟨c', -, hc'⟩ := List.mem_flatMap.mp hy
      exact ih j _ _ x hc'
    | _ => simp [subItems] at hy
  | _ => simp [subSchedule]

/-- A tree's rules in the flat module read their binding's clocks only. -/
theorem flatRules_clock_congr (T : Scope) {I : Interface} (M : Module I) (p : List String)
    (o : Nat) (σ σ' : Binding) (h : σ.clock = σ'.clock) :
    M.flatRules T p o σ = M.flatRules T p o σ' := by
  induction M generalizing p o σ σ' with
  | node body children ih =>
    simp only [flatRules, h]
    congr 1
    exact congrArg (fun f => List.flatMap f _)
      (funext fun j => ih j _ _ _ _ (by simp only [Binding.comp, h]))
  | _ => rfl

/-- A rule standing for an item of a well-formed node's schedule for `c`
acts on the clock `c` is connected to, the node's ports seen through `σ`:
one of the node's own rules, inlined, or one of a child's. -/
theorem items_actsOn {T S : Scope} (rules : List (Rule T)) (bs : Fin T.length → Binding)
    {I₀ : Interface} {body : Body S}
    {children : (j : Fin S.length) → Module S[j].2} {c : String}
    (hwf : (node body children).TreeWF c) (hm : (node body children).MethodsOK)
    (p : List String) (o ro : Nat) (σ : Binding) (hb : BindsAt bs (node body children) o σ p)
    (hrules : RulesAt rules (.node body children) p o ro σ)
    (sched : Fin S.length → List (SchedItem T I₀ rules.length))
    (hsched : ∀ j (k : Fin rules.length), .rule k ∈ sched j → Body.ActsOn bs (σ.clock c) rules[k].body)
    (x : SchedItem S body.iface body.rules.length) (hx : x ∈ body.schedule c)
    (k : Fin rules.length) (hk : .rule k ∈ subItems ro sched x) :
    Body.ActsOn bs (σ.clock c) rules[k].body := by
  obtain ⟨⟨hrc, -⟩, -⟩ := hwf
  obtain ⟨⟨hra, -⟩, hkids⟩ := hm
  cases x with
  | rule i =>
    -- the node's own rule `i`, inlined, at `ro + i`
    simp only [subItems, ruleItem] at hk
    split at hk
    · rename_i hlt
      simp only [List.mem_singleton, SchedItem.rule.injEq] at hk
      subst hk
      have hr := hrules i.val (by simp only [ruleCount]; omega)
      rw [flatRules_own T body children p o σ i.val i.isLt] at hr
      have hget := (List.getElem?_eq_some_iff.mp hr).2
      show Body.ActsOn bs (σ.clock c) rules[ro + i.val].body
      rw [hget]
      exact Body.actsOn_inline _ bs body.binds σ
        (fun j => (callTr_clockOK T bs (children j) (hkids j) _ _ _ (hb.1 j) :)) _ c
        (by rw [← hrc i hx]; exact hra i)
    · simp at hk
  | inst j => exact hsched j k hk
  | _ => simp [subItems] at hk

/-- The rules standing for a well-formed subtree's schedule for `c` act on
the clock `c` is connected to. -/
theorem subSchedule_actsOn {T : Scope} (rules : List (Rule T)) (bs : Fin T.length → Binding)
    (I₀ : Interface) :
    ∀ {I : Interface} (M : Module I) (c : String), M.TreeWF c → M.MethodsOK →
      ∀ (p : List String) (o ro : Nat) (σ : Binding), BindsAt bs M o σ p →
      RulesAt rules M p o ro σ → ∀ k : Fin rules.length,
      .rule k ∈ M.subSchedule T I₀ rules.length c ro → Body.ActsOn bs (σ.clock c) rules[k].body := by
  intro I M
  induction M with
  | @node S body children ih =>
    intro c hwf hm p o ro σ hb hrules k hk
    obtain ⟨x, hx, hk⟩ := List.mem_flatMap.mp hk
    refine items_actsOn rules bs hwf hm p o ro σ hb hrules _ (fun j k' hk' => ?_) x hx k hk
    obtain ⟨c', hc', hk''⟩ := List.mem_flatMap.mp hk'
    have hcc : (body.binds j).clock c' = c := by
      simpa [Binding.ticking] using (List.mem_filter.mp hc').2
    have hr : RulesAt rules (children j) (p ++ [S[j].1]) (o + childStart children j)
        (ro + childRuleStart body children j)
        ((σ.withDerived p body.derivedNames).comp (body.binds j)) := fun k hk =>
      (hrules.child j k hk).trans (congrArg (·[k]?) (flatRules_clock_congr _ _ _ _ _ _ rfl))
    have := ih j c' (hwf.2 j c' hc') (hm.2 j) _ _ _ _ (hb.1 j) hr k' hk''
    have e : ((σ.withDerived p body.derivedNames).comp (body.binds j)).clock c' = σ.clock c :=
      congrArg σ.clock hcc
    exact e ▸ this
  | _ => intro c _ _ p o ro σ _ _ k hk; simp [subSchedule] at hk

/-- The flattening of a well-formed module acts on `c` in the schedule of
`c`. -/
theorem flatten_actsOnClock {c : String} {I : Interface} (M : Module I) (hM : M.TreeWF c)
    (hm : M.MethodsOK) : M.flatten.ActsOnClock c := by
  cases M with
  | @node S body children =>
    let bs := (flatBody body children).binds
    have hb₀ : ∀ j, BindsAt bs (children j) (0 + childStart children j)
        (Binding.id.comp (body.binds j)) [S[j].1] := fun j => by
      rw [Nat.zero_add]; exact bindsAt_children body children j
    have hb : BindsAt bs (node body children) 0 .id [] :=
      ⟨fun j => by rw [Binding.withDerived_nil_comp, List.nil_append]; exact hb₀ j, fun h => by
        show (flatBinds body children).getD _ .id = .id
        rw [List.getD_eq_getElem?_getD, List.getElem?_eq_none (by
          simp only [flatBinds, length_flatMap_finRange, Module.length_leafBinds,
            Module.childTotal]; omega)]
        rfl⟩
    have hrules : RulesAt (flatBody body children).rules (.node body children) [] 0 0 .id := by
      intro k _; rw [Nat.zero_add]; rfl
    have hsched : ∀ j (k : Fin (flatBody body children).rules.length),
        .rule k ∈ (((body.binds j).ticking S[j].2 c).flatMap fun c' =>
          (children j).subSchedule (flatScope children) body.iface
            (flatRulesOf body children).length c' (childRuleStart body children j)) →
        Body.ActsOn bs (Binding.id.clock c) (flatBody body children).rules[k].body := by
      intro j k hk
      obtain ⟨c', hc', hk'⟩ := List.mem_flatMap.mp hk
      have hrj := hrules.child j
      rw [Nat.zero_add (childRuleStart body children j)] at hrj
      have hcc : (body.binds j).clock c' = c := by
        simpa [Binding.ticking] using (List.mem_filter.mp hc').2
      have := subSchedule_actsOn _ bs body.iface (children j) c' (hM.2 j c' hc') (hm.2 j) _ _ _ _
        (hb₀ j) hrj k hk'
      have e : (Binding.id.comp (body.binds j)).clock c' = Binding.id.clock c := hcc
      exact e ▸ this
    have hkids : ∀ j, ((children j).callTr (flatScope children)
        (0 + childStart children j)).ClockOK bs (Binding.id.comp (body.binds j)) :=
      fun j => callTr_clockOK _ bs (children j) (hm.2 j) _ _ _ (hb₀ j)
    have ⟨⟨_, hac⟩, _⟩ := hM
    have ⟨⟨_, haa⟩, _⟩ := hm
    -- The flattened schedule, as items of the node's schedule.
    let items := (body.schedule c).flatMap (topItems fun j =>
      ((body.binds j).ticking S[j].2 c).flatMap fun c' =>
        (children j).subSchedule (flatScope children) body.iface
          (flatRulesOf body children).length c' (childRuleStart body children j))
    refine ⟨fun k hk => ?_, fun m hm' => ?_⟩
    · -- a flattened rule stands for an item of the node's schedule
      obtain ⟨x, hx, hkx⟩ := List.mem_flatMap.mp (show SchedItem.rule k ∈ items from hk)
      refine items_actsOn _ bs hM hm [] 0 0 .id hb hrules _ hsched x hx k ?_
      cases x with
      | rule i => show .rule k ∈ ruleItem _ (0 + i.val); rw [Nat.zero_add]; exact hkx
      | inst j => exact hkx
      | _ => cases hkx with | tail _ h => cases h
    · -- a flattened input is the node's own, inlined
      obtain ⟨x, hx, hmx⟩ := List.mem_flatMap.mp (show SchedItem.action m ∈ items from hm')
      have hm'' : .action m ∈ body.schedule c := by
        cases x with
        | rule i => obtain ⟨k, hk⟩ := ruleItem_rules _ _ _ hmx; cases hk
        | inst j =>
          obtain ⟨c', -, hc'⟩ := List.mem_flatMap.mp hmx
          obtain ⟨k, hk⟩ := subSchedule_rules _ _ _ _ _ _ _ hc'; cases hk
        | value m' => cases hmx with | tail _ h => cases h
        | action m' => cases hmx with | head => exact hx | tail _ h => cases h
      exact Body.actsOn_inline _ bs body.binds .id hkids (body.actions m) c
        (by rw [← hac m hm'']; exact haa m)
  | _ => trivial

end Module

/-! ## Rule names -/

namespace Module

theorem flatRules_names (T : Scope) {I : Interface} (M : Module I) (p : List String) (o : Nat)
    (σ : Binding) :
    (M.flatRules T p o σ).map (·.name) =
      M.rules.map fun x => String.intercalate "." (p ++ x.1 ++ [x.2.1]) := by
  induction M generalizing p o σ with
  | reg r => rfl
  | mem m => rfl
  | extern e J args => rfl
  | rst rs clock => rfl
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
  | node body children ih => exact forall_mem_leaves_node ih (by simp [rules, token, tokenBody])
  | _ => simp [leaves, rules]

end Module

/-- A node whose children have no rules has only its own. -/
theorem Module.rules_map_of_kids {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (h : ∀ j, (children j).rules = []) :
    (node body children).rules.map (·.2.1) = body.rules.map (·.name) := by
  simp [rules, h, List.flatMap_eq_nil_iff, Function.comp_def]

/-- The flattening's rules, all at its top, are the design's, named with
their paths. -/
theorem Design.flatten_rules (D : Design) : D.flatten.rules.map (·.2.1) = D.ruleNames := by
  obtain ⟨dname, I, top⟩ := D
  cases top with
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
  | _ => rfl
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

/-- `p ∧ q` from `p` and what `p` gives: to use a relation proved for a
step in the proof of the step's events. -/
private theorem and_of_left {p q : Prop} (hp : p) (hq : p → q) : p ∧ q := ⟨hp, hq hp⟩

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
  | rst rs clock => rfl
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
        ((body.schedule c).flatMap (Module.topItems fun j =>
          ((body.binds j).ticking S[j].2 c).flatMap fun c' => (children j).subSchedule
            (flatScope children) body.iface (flatRulesOf body children).length c'
            (Module.childRuleStart body children j)))
        (Log.empty (Module.node (flatBody body children) (flatChildren children)),
          TickOut.empty _, Fired.empty) =
      Body.runSteps env (topItem .fjfj O c body children env R) (body.schedule c)
        (Log.empty (Module.node body children), TickOut.empty _, Fired.empty)
    symm
    refine Body.runSteps_flatMap env _ _ _ (TopRel (flatChildren children) children) _ _ _
      ⟨fun j => LogAt.empty (children j) _ (placed_children₀ children j), rfl, rfl⟩ ?_
    intro x _ a b hab
    have hfa : b.2.2.fired = a.2.2.fired := (congrArg Fired.fired hab.fired :)
    cases x with
    | rule i =>
      -- a rule of the node: the rules it stands for fire as it does
      refine and_of_left (top_rule body children _ _ _ env R _ hR i a b hab) fun hrel =>
        Eq.trans ?_ (Body.runSteps_fires env _ hf _ b (Module.ruleItem_rules _ _)).symm
      simp only [Body.itemSteps, hfa]
      congr 2
      exact (congrArg Fired.fired hrel.fired).symm
    | inst j =>
      -- a sub-module's schedule: the rules it stands for fire as its rules do
      refine and_of_left (top_inst c body children _ env R _ hR j a b hab) fun hrel =>
        Eq.trans ?_ (Body.runSteps_fires env _ hf _ b fun x hx => by
          obtain ⟨c', -, hc'⟩ := List.mem_flatMap.mp hx
          exact Module.subSchedule_rules _ _ _ _ _ _ x hc').symm
      simp only [Body.itemSteps, hfa]
      congr 2
      exact (congrArg Fired.fired hrel.fired).symm
    | value m =>
      -- an output read: the same result
      refine and_of_left (top_value body children _ _ env R _ hR _ m a b hab) fun hrel => ?_
      simp only [Module.topItems, Body.runSteps, List.append_nil] at hrel ⊢
      exact Body.itemSteps_value env m _ _ _ _ hrel.out.symm
    | action m =>
      -- an input driven: the same result
      refine and_of_left (top_action body children _ _ env R _ hR _ m a b hab) fun hrel => ?_
      simp only [Module.topItems, Body.runSteps, List.append_nil] at hrel ⊢
      exact Body.itemSteps_action env m _ _ _ _ hrel.out.symm

/-- A tree's flattening asserts the tree's derived resets, by their paths,
in the same order, from the flattened state (`Module.flatDerived_asserted`). -/
theorem Module.flatten_derivedAssertedNames {I : Interface} (M : Module I) (O : Oracle)
    (join : String → ResetKind → Bool) (s : M.State O) :
    M.flatten.derivedAssertedNames O join (M.flatState O s) = M.derivedAssertedNames O join s := by
  cases M with
  | @node S body children =>
    have hleaf := Module.flatten_flatExt (.node body children)
    simp only [Module.flatten, Module.flatExt, List.all_eq_true, List.mem_finRange,
      true_implies] at hleaf
    have hR : ∀ j, Module.StateAt O (flatChildren children)
        ((Module.node body children).flatState O s) (children j)
        (0 + Module.childStart children j) (s j) := fun j => by
      rw [Nat.zero_add]; exact Module.stateAt_flatState O body children s j
    refine (Module.derivedAssertedNames_flat (O := O) join (flatBody body children)
      (flatChildren children) hleaf ((Module.node body children).flatState O s)).trans ?_
    have hders : (flatBody body children).derived =
        (Module.node body children).flatDerived (flatScope children) [] 0 .id := rfl
    simp only [Body.derivedAsserted, hders, Module.flatDerived, Module.derivedAssertedNames,
      List.filter_append, List.map_append]
    congr 1
    · rw [List.filter_map, List.map_map]
      have hf : (body.derived.filter ((fun d => join d.clock d.kind &&
          d.asserted O (flatChildren children) ((Module.node body children).flatState O s)) ∘
          DerivedReset.hoist (Module.childTr (flatScope children) children 0) .id [])) =
          body.derived.filter fun d => join d.clock d.kind && d.asserted O children s := by
        refine List.filter_congr fun d _ => ?_
        simp only [Function.comp_apply]
        rw [asserted_hoist _ body children 0 (placed_children₀ children) s hR .id [] d]
        rfl
      rw [hf]
      refine List.map_congr_left fun d _ => ?_
      simp [DerivedReset.hoist]
    · rw [List.filter_flatMap, List.map_flatMap]
      congr 1
      funext j
      rw [Module.flatDerived_asserted _ join (children j) ([] ++ [S[j].1]) _
        (Binding.id.comp (body.binds j)) (s j) (placed_children₀ children j) (hR j) _
        (fun _ _ => rfl)]
      refine List.map_congr_left fun n _ => ?_
      simp [String.intercalate_cons_cons]
  | _ => rfl

/-- The steps a tick of a design's flattening stands for, from the
flattened state, are those of the design's tick, when its derived resets
are apart: the same levels set, since the flattening has the design's
resets, as many settles as the design (`Design.flatten_settlePasses`),
and from the levelled and settled states, flattened (`Design.flatten_setLevels`,
`Design.flatten_settleAll`), the same steps of
the schedule and the same derived resets asserted at its commit
(`Module.flatten_derivedAssertedNames`). -/
theorem Design.flatten_tickSteps (D : Design) (O : Oracle) (c : String) (env : TickEnv D.iface)
    (R : D.State O) (resets : String → Bool) (hap : D.top.DerivedApart) :
    D.flatten.tickSteps .fjfj O c env (D.flatState O R) resets =
      D.tickSteps .fjfj O c env R resets := by
  have hss : D.flatten.settleSteps = D.settleSteps :=
    congrArg (fun n => (List.replicate n .settle : List (TickStep D.iface))) D.flatten_settlePasses
  simp only [tickSteps, tickStepsCore, hss]
  rw [show D.flatten.sampledLevels c resets = D.sampledLevels c resets from rfl,
    D.flatten_setLevels O _ _ hap, D.flatten_settleAll O _ hap]
  have h1 := D.top.flatten_tickSteps O c env (D.settleAll O (D.setLevels O (D.sampledLevels c resets) R))
  have h2 := D.top.flatten_derivedAssertedNames O (fun c' _ => c' == c)
    (D.settleAll O (D.setLevels O (D.sampledLevels c resets) R))
  have h3 : (D.top.flatten.tickSteps .fjfj O c env
        (D.top.flatState O (D.settleAll O (D.setLevels O (D.sampledLevels c resets) R))) ++
      resetSteps (D.sampledResets c resets) (D.top.flatten.derivedAssertedNames O
        (fun c' _ => c' == c)
        (D.top.flatState O (D.settleAll O (D.setLevels O (D.sampledLevels c resets) R)))) :
          List (TickStep D.iface)) =
      D.top.tickSteps .fjfj O c env (D.settleAll O (D.setLevels O (D.sampledLevels c resets) R)) ++
        resetSteps (D.sampledResets c resets) (D.top.derivedAssertedNames O (fun c' _ => c' == c)
          (D.settleAll O (D.setLevels O (D.sampledLevels c resets) R))) := by
    rw [h1, h2]
  have h4 := congrArg (fun x : List (TickStep D.iface) =>
    (levelSteps (D.sampledLevels c resets) : List (TickStep D.iface)) ++ D.settleSteps ++ x ++
      levelSteps (D.raisedLevels c resets) ++ D.settleSteps) h3
  exact h4

/-! ## The kernel -/

/-- A run of the flattening's kernel from a flattened state is a run of
the design's kernel, through the same steps, to a state whose flattening
it ends in. The design's externs, if any, have no rules. -/
theorem Design.Replays.of_flatten {O : Oracle} {D : Design}
    (hO : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = [])
    (hap : D.top.DerivedApart)
    {steps : List (TickStep D.flatten.iface)} {s₁ s₁' : D.flatten.State O}
    (h : D.flatten.Replays .fjfj O steps s₁ s₁') :
    ∀ s, s₁ = D.flatState O s → ∃ s', D.Replays .fjfj O steps s s' ∧ s₁' = D.flatState O s' := by
  induction h with
  | nil s₁ => intro s hs; exact ⟨s, .nil s, hs⟩
  | @fire name s₁ s₂ s₃ rest hf _ ih =>
    -- the design fires the rule to a state the flattening's is the flattening of
    rintro s rfl
    obtain ⟨s', hd, ha⟩ := Agree.of_ok (hf ▸ D.flatten_fire O hO name s)
    obtain ⟨s'', hr, he⟩ := ih s' ha
    exact ⟨s'', .fire hd hr, he⟩
  | @action m arg s₁ s₂ s₃ rest hf _ ih =>
    -- the design takes the input to a state the flattening's is the flattening of
    rintro s rfl
    have ha : Agree (fun s₁ s₂ => s₁ = D.flatState O s₂)
        (D.flatten.callAction .fjfj O m arg (D.flatState O s)) (D.callAction .fjfj O m arg s) :=
      D.top.flatten_denot_action O m s arg
    obtain ⟨s', hd, ha⟩ := Agree.of_ok (hf ▸ ha)
    obtain ⟨s'', hr, he⟩ := ih s' ha
    exact ⟨s'', .action hd hr, he⟩
  | @value m arg ret s₁ s₃ rest hf _ ih =>
    -- the design's output read returns what the flattening's does
    rintro s rfl
    have ha : Agree Eq (D.flatten.callValue .fjfj O m arg (D.flatState O s))
        (D.callValue .fjfj O m arg s) :=
      D.top.flatten_denot_value O m s arg
    obtain ⟨r, hd, rfl⟩ := Agree.of_ok (hf ▸ ha)
    obtain ⟨s'', hr, he⟩ := ih s rfl
    exact ⟨s'', .value hd hr, he⟩
  | @reset rs ds s₁ s₃ rest _ ih =>
    -- the design's reset, flattened, is the flattening's
    rintro s rfl
    obtain ⟨s'', hr, he⟩ := ih _ (D.flatten_reset O _ _ s hap)
    exact ⟨s'', .reset hr, he⟩
  | @level rs b s₁ s₃ rest _ ih =>
    -- the design's level, flattened, is the flattening's
    rintro s rfl
    obtain ⟨s'', hr, he⟩ := ih _ (D.flatten_level O rs b s hap)
    exact ⟨s'', .level hr, he⟩
  | @settle s₁ s₃ rest _ ih =>
    -- the design's settle, flattened, is the flattening's
    rintro s rfl
    obtain ⟨s'', hr, he⟩ := ih _ (D.flatten_settle O s hap)
    exact ⟨s'', .settle hr, he⟩

/-! ## The flattening's resets -/

/-- The derived resets of a tree hoisted among `ders` (`HoistedAt`) are
declared in `rdecls` (`Module.DerivedDeclared`) when `rdecls` determines
each of `ders` by its name to be on its clock. -/
theorem Module.derivedDeclared_of_hoistedAt {T : Scope} (rdecls : List ResetPort)
    (ders : List (DerivedReset T)) (hdet : ∀ d ∈ ders, Module.Determines rdecls d.name d.clock)
    {I : Interface} (M : Module I) :
    ∀ σ path o, HoistedAt ders σ path o M → M.DerivedDeclared rdecls σ path := by
  induction M with
  | node body children ih =>
    intro σ path o hH
    refine ⟨fun d hd => ?_, fun j => ih j _ _ _ (hH.2.2 j)⟩
    have := hdet _ (hH.1 d hd)
    simpa [DerivedReset.hoist] using this
  | _ => intros; trivial

/-- A well-formed design's flattening has its registers' resets declared on
their clocks among its reset namespace (`Design.resetSpace`): the design's
reset ports, named once, and the hoisted derived resets, named once by
their paths and apart from the ports (`Design.DerivedApart`). -/
theorem Design.flatten_resetsDeclared {D : Design} (hwf : D.WF) :
    D.flatten.top.ResetsDeclared D.flatten.resetSpace .id [] := by
  have hap := Design.derivedApart_of_wf hwf
  have hf := hap.not_clash
  have hapt := Design.derivedApart_top hap
  have h := List.append_eq_nil_iff.mp (problems_tree hwf)
  obtain ⟨name, I, top⟩ := D
  cases top with
  | @node S body children =>
    have h2 := h.2
    simp only [Module.problems, List.append_eq_nil_iff] at h2
    have hndP := Module.resets_nodup_of_iface [] body.resetSpace h2.1.1.1.1.1.1
    have hports : (body.iface.resets.map (·.name)).Nodup := by
      simp only [Body.resetSpace, List.map_append] at hndP
      exact (List.nodup_append.mp hndP).1
    obtain ⟨hnd, -, -, -⟩ := flat_derived_facts body children hapt
    have hders : (flatBody body children).derived =
        (Module.node body children).flatDerived (flatScope children) [] 0 .id := rfl
    have hnames : (flatBody body children).derived.map (·.name) =
        Design.derivedNames ⟨name, _, .node body children⟩ := by
      rw [hders, Module.flatDerived_names]
      simp [Design.derivedNames, Design.derived]
    have hnd' : ((flatBody body children).resetSpace.resets.map (·.name)).Nodup := by
      simp only [Body.resetSpace, List.map_append, List.map_map]
      refine List.nodup_append.mpr ⟨hports, ?_, fun a ha b hb hab => ?_⟩
      · simpa [Function.comp_def] using hnd
      · subst hab
        have hb' : a ∈ (flatBody body children).derived.map (·.name) := by
          simpa [Function.comp_def] using hb
        rw [hnames] at hb'
        have := hf a hb'
        simp only [Bool.or_eq_true, not_or] at this
        exact this.1.1 (List.contains_iff_mem.mpr (by simpa [Design.resets, flatBody] using ha))
    refine Module.flatten_resetsDeclared _ (.node body children)
      (resetsDeclared_of hwf _ (fun p hp => Module.determines_of_nodup hnd'
        (List.mem_append_left _ hp)) ?_)
    exact Module.derivedDeclared_of_hoistedAt _ (flatBody body children).derived
      (fun d hd => Module.determines_of_nodup hnd'
        (List.mem_append_right _ (List.mem_map.mpr ⟨d, hd, rfl⟩)))
      (.node body children) .id [] 0
      (hoistedAt_of_flatDerived _ (.node body children) [] 0 .id .id (fun _ => rfl)
        (fun d hd => hd) hnd)
  | reg r => exact Design.resetsDeclared hwf (Module.flatten_flatExt (.reg r))
  | mem m => exact Design.resetsDeclared hwf (Module.flatten_flatExt (.mem m))
  | extern e _ args => exact Design.resetsDeclared hwf (Module.flatten_flatExt (.extern e I args))
  | rst r clock => exact Design.resetsDeclared hwf (Module.flatten_flatExt (.rst r clock))

/-! ## The theorem -/

/-- **One rule at a time for module trees** (Kôika, Theorem 1, in the form
of `Design.oraat`), for every design, whatever its nesting, in
`Mode.fjfj`: a tick of a declared clock `c` is explained by the kernel.
The steps the tick stands for (`Design.tickSteps`: the levels of the
resets of `c` it sets; the rules that fire, the nodes' own and their
sub-modules' wherever the schedules run them, named with their paths; the
inputs driven and the outputs read successfully, at their places in the
top's schedule; then the resets asserted and the levels the tick raises)
succeed one at a time in the kernel and reach the state the
tick commits, and every output read returns in the kernel what it
returned in the tick (`Design.Replays`).

The hypotheses are `Design.oraat_externs`'s with the flatness gone: the
design's externs are call-driven under the oracle (`Oracle.CallDrivenOn`)
and have no rules of their own (which the flattening would list after the
design's), well-formedness, distinct rule names (as the kernel names them,
with their paths) and a declared clock. The proof applies `Design.oraat_of` to the flattening and carries the
run back to the design (see the module's documentation). `Mode.fjfj` is
the mode in which flattening is correct. -/
theorem Design.oraat_tree_externs (O : Oracle) (D : Design) (hO : O.CallDrivenOn D)
    (hrules : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays .fjfj O (D.tickSteps .fjfj O c env R resets) R (D.tick .fjfj O c env R resets).1 := by
  have hap := Design.derivedApart_top (Design.derivedApart_of_wf hwf)
  have h := Design.oraat_of .fjfj O D.flatten (D.top.flatten_flatOK hO)
    (D.top.flatten_actsOnClock (D.treeWF hwf hc) (D.methodsOK hwf))
    (Design.flatten_resetsDeclared hwf) (D.flatten_names hnames) (resets := resets)
    env (D.flatState O R)
  rw [(D.flatten_tick O c env R resets hap).1, D.flatten_tickSteps O c env R resets hap] at h
  obtain ⟨s', hs', he⟩ := Replays.of_flatten hrules hap h R rfl
  rw [D.flatState_injective O he]
  exact hs'

/-- **One rule at a time for module trees without externs**
(`Design.oraat_tree_externs`, whose hypotheses on the oracle hold of every
oracle when there are no externs). -/
theorem Design.oraat_tree (O : Oracle) (D : Design) (hno : D.externs = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays .fjfj O (D.tickSteps .fjfj O c env R resets) R (D.tick .fjfj O c env R resets).1 :=
  D.oraat_tree_externs O (fun p e J args hm => by simp [hno] at hm)
    (fun p e J args hm => by simp [hno] at hm)
    hwf hnames hc env R

/-- The kernel events of a tick of a design without externs run from the
state the tick started in to the state it commits (`oraat_tree`). -/
theorem Design.oraat_tree_run (O : Oracle) (D : Design) (hno : D.externs = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) :
    D.run .fjfj O (D.tickEvents .fjfj O c env R resets) R =
      .ok (D.tick .fjfj O c env R resets).1 :=
  (D.oraat_tree O hno hwf hnames hc env R).run

/-- The kernel events of a tick of a design whose externs are call-driven
and have no rules run from the state the tick started in to the state it
commits (`oraat_tree_externs`). -/
theorem Design.oraat_tree_externs_run (O : Oracle) (D : Design) (hO : O.CallDrivenOn D)
    (hrules : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) :
    D.run .fjfj O (D.tickEvents .fjfj O c env R resets) R =
      .ok (D.tick .fjfj O c env R resets).1 :=
  (D.oraat_tree_externs O hO hrules hwf hnames hc env R).run

/-- A result the tick of a design gives the environment is the flattening's,
when it is a success. -/
theorem TickOut.forget_ok {ε A : Type} {f : ε → ε} {x : Option (Except ε A)} {y : Except ε A}
    {v : A} (h : x.map (Except.mapError f) = some (y.mapError f)) (hy : y = .ok v) :
    x = some (.ok v) := by
  subst hy
  rcases x with _ | (e | r) <;> simp_all [Except.mapError]

/-- The rules the tick of a design reports as fired are, in order, those its
steps fire. Every design, every oracle. -/
theorem Design.tickSteps_fired_tree (O : Oracle) (D : Design) (c : String)
    (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool) (hap : D.DerivedApart) :
    (D.tickSteps .fjfj O c env R resets).filterMap TickStep.rule? =
      (D.tick .fjfj O c env R resets).2.fired.fired := by
  have hapt := Design.derivedApart_top hap
  rw [← D.flatten_tickSteps O c env R resets hapt]
  exact (D.flatten.tickSteps_fired .fjfj O (D.top.flatten_flatExt) c env (D.flatState O R)
    resets).trans (D.flatten_tick O c env R resets hapt).2.2.1

/-- Every output the tick of a design reads successfully is a read among its
steps, with the argument the environment gave. -/
theorem Design.tickSteps_value_tree (O : Oracle) (D : Design) (c : String)
    (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool) (hap : D.DerivedApart)
    {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick .fjfj O c env R resets).2.out.values m = some (.ok v)) :
    TickStep.value m (env.values m) v ∈ D.tickSteps .fjfj O c env R resets := by
  have hapt := Design.derivedApart_top hap
  rw [← D.flatten_tickSteps O c env R resets hapt]
  refine D.flatten.tickSteps_value .fjfj O (D.top.flatten_flatExt) c env (D.flatState O R)
    resets ?_
  have hout := congrFun (congrArg TickOut.values (D.flatten_tick O c env R resets hapt).2.2.2.2) m
  simp only [TickOut.forget, h, Option.map_some] at hout
  exact TickOut.forget_ok hout rfl

/-- Every input the tick of a design takes is an action among its steps,
with the argument the environment gave. -/
theorem Design.tickSteps_action_tree (O : Oracle) (D : Design) (c : String)
    (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool) (hap : D.DerivedApart)
    {m : Fin D.iface.actions.length}
    (h : (D.tick .fjfj O c env R resets).2.out.actions m = some (.ok ())) :
    ∃ v, env.actions m = some v ∧ TickStep.action m v ∈ D.tickSteps .fjfj O c env R resets := by
  have hapt := Design.derivedApart_top hap
  rw [← D.flatten_tickSteps O c env R resets hapt]
  refine D.flatten.tickSteps_action .fjfj O (D.top.flatten_flatExt) c env (D.flatState O R)
    resets ?_
  have hout := congrFun (congrArg TickOut.actions (D.flatten_tick O c env R resets hapt).2.2.2.2) m
  simp only [TickOut.forget, h, Option.map_some] at hout
  exact TickOut.forget_ok hout rfl

/-- An output read in a tick of a design is replayed: the read is among
the steps, and returns what it returned in the tick, in the state the
steps before it reach. -/
theorem Design.replays_value_tree {O : Oracle} {D : Design} {c : String} {env : TickEnv D.iface}
    {R : D.State O} {resets : String → Bool} (hap : D.DerivedApart)
    (hrep : D.Replays .fjfj O (D.tickSteps .fjfj O c env R resets) R
      (D.tick .fjfj O c env R resets).1)
    {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick .fjfj O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps .fjfj O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run .fjfj O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue .fjfj O m (env.values m) s = .ok v := by
  obtain ⟨pre, post, hsplit⟩ := List.append_of_mem (D.tickSteps_value_tree O c env R resets hap h)
  rw [hsplit] at hrep
  obtain ⟨s, hs, hv⟩ := hrep.value_of
  exact ⟨pre, post, s, hsplit, hs, hv⟩

/-- **The outputs of a tick** of a design without externs, under
`oraat_tree`'s hypotheses: every output the environment reads successfully
returns the same in the kernel, in the state that the tick's kernel events
before the read reach. -/
theorem Design.oraat_tree_value (O : Oracle) (D : Design) (hno : D.externs = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick .fjfj O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps .fjfj O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run .fjfj O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue .fjfj O m (env.values m) s = .ok v :=
  Design.replays_value_tree (Design.derivedApart_of_wf hwf) (D.oraat_tree O hno hwf hnames hc env R) h

/-- **The outputs of a tick** of a design whose externs are call-driven and
have no rules, under `oraat_tree_externs`'s hypotheses: every output the
environment reads successfully returns the same in the kernel, in the state
that the tick's kernel events before the read reach. -/
theorem Design.oraat_tree_externs_value (O : Oracle) (D : Design) (hO : O.CallDrivenOn D)
    (hrules : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick .fjfj O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps .fjfj O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run .fjfj O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue .fjfj O m (env.values m) s = .ok v :=
  Design.replays_value_tree (Design.derivedApart_of_wf hwf)
    (D.oraat_tree_externs O hO hrules hwf hnames hc env R) h

end Tuna
