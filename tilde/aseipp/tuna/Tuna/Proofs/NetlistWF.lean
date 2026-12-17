-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.NetlistBuild
public import Tuna.Proofs.Oraat

/-!
# Well-formed designs meet the netlist's conditions

The netlist of the SystemVerilog emitter computes what the circuits do
for a declared clock `c` under two conditions (`Tuna.Proofs.NetlistBuild`):
the externs' action calls of `c`'s tick are on `c`
(`Compiled.ExternsIdle`), and no other declared clock's schedule has a
stage of a method that `c`'s has (`Compiled.MethodsApart`). Both hold of
a well-formed design (`Design.WF`), and so the netlist is the cycle
semantics with no condition but well-formedness (`Design.netlist_step_wf`,
`Design.netlist_outputs_wf`, `Design.netlist_fired_wf`).

- **The clock discipline of the circuits.** A compiled action leaves the
  write wire of a method it does not call as it was (`compileAction_wr`):
  a value call marks a read, an action call writes its own method, and a
  multiplexer of two such wires is the wire. So an item of the schedule of
  `c` whose action calls are on `c` (`itemCalls`; a rule or an action
  method by `Body.ActsOn`, a value method by making none) keeps every
  write wire of a method on another clock `0` (`compileItem_idle`, the
  log's wires as the next item reads them, `HwLog.eval_named_wr`), and so
  does the schedule (`compileItems_idle`): an extern's action port of a
  method on another clock is not enabled (`FlatModule.compile_idle`). This
  is about the circuits alone, on every oracle, as `Compiled.ExternsIdle`
  asks; the compiler's correctness, which needs total externs, is not
  used.
- **The stages of a method.** A stage of a value or action method comes
  from its item in the schedule (`compileItems_stages`), and
  well-formedness puts such an item in its method's clock's schedule only
  (`Module.MethodsOn`), so two declared clocks have no stage of one method
  (`FlatModule.compile_apart`).
-/

@[expose] public section

namespace Tuna

/-! ## What well-formedness says of the methods of a schedule -/

namespace Module

/-- The value and action methods of a node's schedule for `c` are on `c`,
and no value method of the node makes an action call; nothing for a leaf.
What well-formedness gives (`Module.methodsOn_of_problems`). -/
def MethodsOn (c : String) : {I : Interface} → Module I → Prop
  | _, @node _ body _ =>
    (∀ m, .value m ∈ body.schedule c → body.iface.values[m].clock = c) ∧
      (∀ m, .action m ∈ body.schedule c → body.iface.actions[m].clock = c) ∧
      ∀ m, (body.values m).actionCalls = []
  | _, reg _ => True
  | _, mem _ => True
  | _, extern _ _ _ => True

end Module

namespace Body

variable {S : Scope}

/-- No schedule problem on `c`: an output in `c`'s schedule is on `c`. -/
theorem value_clock {children : (j : Fin S.length) → Module S[j].2} {body : Body S} {c : String}
    {path : List String} (h : Problems.schedule path body children c = [])
    (m : Fin body.iface.values.length)
    (hm : .value m ∈ body.schedule c) : body.iface.values[m].clock = c := by
  simp only [Problems.schedule, List.append_eq_nil_iff, List.flatMap_eq_nil_iff] at h
  have h' := h.1.2 m (List.mem_finRange m)
  simp only [Problems.methodItems] at h'
  by_cases hne : body.iface.values[m].clock = c
  · exact hne
  · exfalso
    split at h'
    · rename_i hzero
      have := List.countP_eq_zero.mp hzero _ hm
      simp at this
    · simp at h'

/-- No `valueMethodWrites` problem: a value method makes no action call. -/
theorem actionCalls_of_valueMethod {path : List String} {body : Body S}
    {m : Fin body.iface.values.length} (h : Problems.valueMethod path body m = []) :
    (body.values m).actionCalls = [] := by
  simp only [Problems.valueMethod, List.append_eq_nil_iff, List.map_eq_nil_iff] at h
  rw [List.eq_nil_iff_forall_not_mem]
  intro x hx
  have : x.1 ∈ ((body.values m).actionCalls.map (·.1)).eraseDups :=
    List.mem_eraseDups.mpr (List.mem_map_of_mem hx)
  rw [h.1] at this
  cases this

end Body

namespace Module

/-- The methods of the schedules of a node whose problems are none, for a
declared clock `c`. -/
theorem methodsOn_of_problems (D : Design) {c : String} (hc : c ∈ D.clocks) :
    ∀ {I : Interface} (M : Module I) (path : List String), M.problems D path = [] → M.MethodsOn c
  | _, reg _, _, _ => trivial
  | _, mem _, _, _ => trivial
  | _, extern _ _ _, _, _ => trivial
  | _, @node S body children, path, h => by
    simp only [problems, List.append_eq_nil_iff, List.flatMap_eq_nil_iff] at h
    obtain ⟨⟨⟨⟨⟨⟨-, -⟩, -⟩, hvalP⟩, -⟩, hschedP⟩, -⟩ := h
    have hsched := hschedP c (List.mem_eraseDups.mpr hc)
    exact ⟨fun m hm => Body.value_clock hsched m hm, fun m hm => Body.action_clock hsched m hm,
      fun m => Body.actionCalls_of_valueMethod (hvalP m (List.mem_finRange m))⟩

end Module

namespace Design

/-- A well-formed design's top module puts each method in its clock's
schedule only, and its value methods make no action call. -/
theorem methodsOn {D : Design} (hwf : D.WF) {c : String} (hc : c ∈ D.clocks) :
    D.top.MethodsOn c :=
  Module.methodsOn_of_problems D hc D.top []
    (List.append_eq_nil_iff.mp (List.append_eq_nil_iff.mp (show Problems.declarations D ++
      (D.top.leafProblems D [] D.name ++ D.top.problems D []) = [] from hwf)).2).2

end Design

/-! ## The circuits' write wires -/

/-- The action calls in the syntax of a schedule item's body: a rule's,
a value method's or an action method's; none for an `inst` item. -/
def Body.itemCalls {S : Scope} (body : Body S) :
    SchedItem S body.iface body.rules.length → List (Fin S.length × Nat)
  | .rule i => body.rules[i].body.actionCalls
  | .inst _ => []
  | .value m => (body.values m).actionCalls
  | .action m => (body.actions m).actionCalls

/-- The write wires of the log `L` of every method on a clock other than
`c` are not `1` in the values `vals`. -/
def HwLog.IdleOff {S : Scope} {I : Interface} (c : String) (O : Oracle)
    (leaves : (j : Fin S.length) → Leaf S[j].2) (R : (j : Fin S.length) → (leaves j).State O)
    (env : TickEnv I) (resets : String → Bool) (vals : LogVals S) (L : HwLog S I) : Prop :=
  ∀ (j : Fin S.length) (k : Fin S[j].2.actions.length), S[j].2.actions[k].clock ≠ c →
    ¬((L j).wr k).eval O leaves R env resets vals = 1#1

/-- A value call leaves the write wires as they were. -/
theorem Leaf.callValue_wr {S : Scope} {I J : Interface} (l : Leaf J) (L ℓ : LeafLog S I J)
    (m : Fin J.values.length) (a : Circuit S I J.values[m].arg)
    (raw : Circuit S I J.values[m].ret) : (l.callValue L ℓ m a raw).2.1.wr = ℓ.wr := by
  unfold Leaf.callValue
  split
  all_goals first
    | rfl
    | exact absurd ‹_ + 2 < _› (by simp [Reg.iface, Mem.iface])
    | (split; rfl)

/-- An action call of `m` leaves the write wires of the other methods as
they were. -/
theorem Leaf.callAction_wr {S : Scope} {I J : Interface} (l : Leaf J) (ℓ : LeafLog S I J)
    (m : Fin J.actions.length) (v : Circuit S I J.actions[m].arg) (ready : Circuit S I .bool)
    (k : Fin J.actions.length) (hk : k ≠ m) : (l.callAction ℓ m v ready).1.wr k = ℓ.wr k := by
  unfold Leaf.callAction
  split <;> first
    | rfl
    | simp only [LeafLog.markWrite, Table.get_set_const, hk, ↓reduceIte]
    | exact absurd ‹_ + 2 < _› (by simp [Reg.iface, Mem.iface])

section Wires

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}
  {vals : LogVals S}

set_option hygiene false in
local notation "⟪" c "⟫" => Circuit.eval O leaves R env resets vals c

/-- A compiled action leaves the write wire of every method it does not
call as it was: `compileAction_frame` method by method, on the wires. -/
theorem compileAction_wr (Lc : HwLog S I) :
    ∀ {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) (ρc : CEnv S I Γ) (ℓc : HwLog S I) (αc : Called S I)
      (okc : Circuit S I .bool) {retc : Circuit S I τ} {ℓc' : HwLog S I} {αc' : Called S I}
      {okc' : Circuit S I .bool},
      compileAction leaves Lc a ρc ℓc αc okc = (retc, ℓc', αc', okc') →
      ∀ (j : Fin S.length) (k : Fin S[j].2.actions.length), (j, k.val) ∉ a.actionCalls →
        (⟪(ℓc' j).wr k⟫ = 1#1 ↔ ⟪(ℓc j).wr k⟫ = 1#1) := by
  intro Γ τ a ρc ℓc αc okc retc ℓc' αc' okc' h
  fun_induction compileAction leaves Lc a ρc ℓc αc okc generalizing ℓc' αc' okc'
  all_goals try (simp only [Prod.mk.injEq] at h; obtain ⟨rfl, rfl, rfl, rfl⟩ := h)
  all_goals intro j k hk
  all_goals try simp only [Action.actionCalls, List.mem_append, List.mem_singleton, not_or] at hk
  · exact Iff.rfl -- a constant
  · exact Iff.rfl -- a variable
  · exact Iff.rfl -- `abort`
  · -- `let_`
    rename_i he ihe ihb
    exact (ihb h j k hk.2).trans (ihe he j k hk.1)
  · -- `seq`
    rename_i he iha ihb
    exact (ihb h j k hk.2).trans (iha he j k hk.1)
  · -- `ite`: both branches keep the wire, and so does their multiplexer
    rename_i hc _ _ _ _ _ _ _ _ hte ht ihc iht ihe
    simp only [HwLog.mux, LeafLog.mux, Table.get_ofFn, Circuit.eval_muxB_eq_one]
    split
    · exact (iht ht j k hk.1.2).trans (ihc hc j k hk.1.1)
    · exact (ihe hte j k hk.2).trans (ihc hc j k hk.1.1)
  · -- `unop`
    rename_i ha iha
    exact iha ha j k hk
  · -- `binop`
    rename_i ha _ _ _ _ hb iha ihb
    exact (ihb hb j k hk.2).trans (iha ha j k hk.1)
  · -- a value call: the leaf's log marks a read
    rename_i j' m arg ρ ℓ₀ α₀ ok₀ a₁ ℓ₁ α₁ ok₁ hca r ℓj okj hcv ih
    refine Iff.trans ?_ (ih hca j k hk)
    rw [Table.get_set]
    by_cases hj : j = j'
    · subst hj
      have := congrArg (·.2.1.wr) hcv
      simp only [Leaf.callValue_wr] at this
      simp only [updateAt_same, ← this]
    · simp only [updateAt_ne _ _ hj]
  · -- an action call: the leaf's log, at the method it calls
    rename_i j' m arg ρ ℓ₀ α₀ ok₀ a₁ ℓ₁ α₁ ok₁ hca ℓj okj hcv ih
    refine Iff.trans ?_ (ih hca j k hk.1)
    rw [Table.get_set]
    by_cases hj : j = j'
    · subst hj
      have hkm : k ≠ m := fun h => hk.2 (by rw [h])
      have := congrArg (fun p => p.1.wr k) hcv
      simp only [Leaf.callAction_wr _ _ _ _ _ _ hkm] at this
      simp only [updateAt_same, ← this]
    · simp only [updateAt_ne _ _ hj]

/-- An action whose action calls are on `c`, compiled from the empty log,
writes no method on another clock. -/
theorem compileAction_idle {c : String} (Lc : HwLog S I) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ)
    (ρc : CEnv S I Γ) {retc : Circuit S I τ} {ℓ : HwLog S I} {α : Called S I}
    {ok : Circuit S I .bool} (ha : Body.ActsOn c a)
    (h : compileAction leaves Lc a ρc HwLog.empty (.ofFn fun _ => .zero) .one = (retc, ℓ, α, ok)) :
    HwLog.IdleOff c O leaves R env resets vals ℓ := by
  intro j k hne hw
  have := (compileAction_wr Lc a ρc _ _ _ h j k (fun hm => hne (ha j k hm))).mp hw
  simp [HwLog.empty, LeafLog.empty] at this

end Wires

/-! ## The write wires of a schedule -/

section Stages

variable {S : Scope} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {resets : String → Bool}

/-- Before the first item, nothing is written. -/
theorem SchedState.empty_idle {I : Interface} (c : String) (env : TickEnv I) :
    HwLog.IdleOff c O leaves R env resets
      ((SchedState.empty : SchedState S I).run O leaves R env resets).vals SchedState.empty.log := by
  intro j k _ h
  simp [SchedState.empty, HwLog.empty, LeafLog.empty] at h

/-- A stage whose log is the log before it merged with an item's log
(either merge, `HwLog.mergeWith`), if neither writes a method on another
clock than `c`, writes none, as the next item reads it
(`HwLog.eval_named_wr`). -/
theorem SchedState.push_idle {I : Interface} {c : String} {env : TickEnv I} (st : SchedState S I)
    (onehot : Bool) (f : Circuit S I .bool) (ℓ : HwLog S I) (out : StageOut S I)
    (hst : HwLog.IdleOff c O leaves R env resets (st.run O leaves R env resets).vals st.log)
    (hℓ : HwLog.IdleOff c O leaves R env resets (st.run O leaves R env resets).vals ℓ) :
    HwLog.IdleOff c O leaves R env resets
      ((st.push (HwLog.mergeWith onehot f st.log ℓ) out).run O leaves R env resets).vals
      (st.push (HwLog.mergeWith onehot f st.log ℓ) out).log := by
  intro j k hne
  rw [SchedState.run_push, Verilog.Stage.run_vals]
  simp only [SchedState.push]
  rw [HwLog.eval_named_wr (fun _ => rfl)]
  cases onehot
  · simp only [HwLog.mergeWith, Bool.false_eq_true, ↓reduceIte, HwLog.mux, LeafLog.mux,
      HwLog.merge, LeafLog.merge, Table.get_ofFn, Circuit.eval_muxB_eq_one,
      Circuit.eval_orS_eq_one]
    have := hst j k hne
    have := hℓ j k hne
    split <;> simp_all
  · simp only [HwLog.mergeWith, ↓reduceIte, HwLog.mergeGated, LeafLog.mergeGated, Table.get_ofFn,
      Circuit.eval_orS_eq_one, Circuit.eval_andS_eq_one, not_or, not_and]
    exact ⟨hst j k hne, fun _ => hℓ j k hne⟩

/-- An item of the schedule of `c` whose action calls are on `c`
(`Body.itemCalls`) keeps the methods on other clocks unwritten. -/
theorem compileItem_idle {c : String} (body : Body S) {env : TickEnv body.iface} (f : Flags)
    (skip : Fin S.length → Bool) (it : SchedItem S body.iface body.rules.length)
    (st : SchedState S body.iface)
    (hit : ∀ (j : Fin S.length) (k : Fin S[j].2.actions.length), (j, k.val) ∈ body.itemCalls it →
      S[j].2.actions[k].clock = c)
    (hst : HwLog.IdleOff c O leaves R env resets (st.run O leaves R env resets).vals st.log) :
    HwLog.IdleOff c O leaves R env resets
      ((compileItem body leaves f skip it st).run O leaves R env resets).vals
      (compileItem body leaves f skip it st).log := by
  cases it with
  | rule i =>
    rcases hca : compileAction leaves st.log body.rules[i].body .nil HwLog.empty
      (.ofFn fun _ => .zero) .one with ⟨r, ℓ, α, ok⟩
    simp only [compileItem, hca]
    exact SchedState.push_idle st _ _ ℓ _ hst (compileAction_idle _ _ _ hit hca)
  | inst j => exact hst
  | value m =>
    rcases hca : compileAction leaves st.log (body.values m) (.cons (.inputArg m) .nil) HwLog.empty
      (.ofFn fun _ => .zero) .one with ⟨r, ℓ, α, ok⟩
    simp only [compileItem, hca]
    exact SchedState.push_idle st _ _ ℓ _ hst (compileAction_idle _ _ _ hit hca)
  | action m =>
    rcases hca : compileAction leaves st.log (body.actions m) (.cons (.inputActArg m) .nil)
      HwLog.empty (.ofFn fun _ => .zero) .one with ⟨r, ℓ, α, ok⟩
    simp only [compileItem, hca]
    exact SchedState.push_idle st _ _ ℓ _ hst (compileAction_idle _ _ _ hit hca)

/-- The items of a schedule of `c` whose action calls are on `c` keep the
methods on other clocks unwritten. -/
theorem compileItems_idle {c : String} (body : Body S) {env : TickEnv body.iface}
    (f : Flags) :
    ∀ (items pre : List (SchedItem S body.iface body.rules.length)) (st : SchedState S body.iface),
      (∀ it ∈ items, ∀ (j : Fin S.length) (k : Fin S[j].2.actions.length),
        (j, k.val) ∈ body.itemCalls it → S[j].2.actions[k].clock = c) →
      HwLog.IdleOff c O leaves R env resets (st.run O leaves R env resets).vals st.log →
      HwLog.IdleOff c O leaves R env resets
        ((compileItems body leaves f pre items st).run O leaves R env resets).vals
        (compileItems body leaves f pre items st).log
  | [], _, _, _, h => h
  | it :: items, pre, st, hit, h =>
    compileItems_idle body f items (pre ++ [it]) _
      (fun it' h' => hit it' (List.mem_cons_of_mem _ h'))
      (compileItem_idle body f _ it st (hit it List.mem_cons_self) h)

end Stages

/-- A leaf's next state from a log that writes no method on another clock
than `c` drives no action port of such a method. -/
theorem Leaf.idleOff_next {S : Scope} {I : Interface} (c : String) (rdecls : List ResetDecl)
    (ev : {τ : Ty} → Circuit S I τ → τ.denote) {J : Interface} (l : Leaf J) (L : LeafLog S I J)
    (rd : (m : Fin J.values.length) → Circuit S I J.values[m].arg → Circuit S I J.values[m].ret)
    (h : ∀ k : Fin J.actions.length, J.actions[k].clock ≠ c → ¬ev (L.wr k) = 1#1) :
    Verilog.Leaf.IdleOff c ev l (l.next c rdecls L rd) := by
  cases l
  all_goals first | trivial | exact h

/-- The circuits of clock `c` of a body whose schedule of `c` calls action
methods on `c` only (`Module.ActsOnClock`, and value methods none) drive
no action port of an extern's method on another clock. -/
theorem compileClock_idle {S : Scope} (body : Body S) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (f : Flags) (rdecls : List ResetDecl) (c : String)
    (hr : ∀ i, .rule i ∈ body.schedule c → Body.ActsOn c body.rules[i].body)
    (ha : ∀ m, .action m ∈ body.schedule c → Body.ActsOn c (body.actions m))
    (hv : ∀ m, (body.values m).actionCalls = []) (O : Oracle)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv body.iface)
    (resets : String → Bool) (j : Fin S.length) :
    Verilog.Leaf.IdleOff c
      (fun x => x.eval O leaves R env resets
        ((compileClock body leaves f rdecls c).run O R env resets).vals)
      (leaves j) ((compileClock body leaves f rdecls c).next j) := by
  have hidle := compileItems_idle (O := O) (leaves := leaves) (R := R) (resets := resets)
    (env := env) body f (body.schedule c) [] SchedState.empty (fun it hit j k hk => by
      cases it with
      | rule i => exact hr i hit j k hk
      | inst _ => cases hk
      | value m => simp [Body.itemCalls, hv m] at hk
      | action m => exact ha m hit j k hk) (SchedState.empty_idle c env)
  simp only [ClockCircuits.run, compileClock, ClockCircuits.run_stages]
  exact Leaf.idleOff_next c rdecls _ (leaves j) _ _ fun k hk => hidle j k hk

/-- `compileClock_idle` for a flat module. -/
theorem FlatModule.compile_idle {I : Interface} (F : FlatModule I) (f : Flags)
    (rdecls : List ResetDecl) (c : String) (hacts : F.toModule.ActsOnClock c)
    (hm : F.toModule.MethodsOn c) (O : Oracle) (R : (j : Fin F.S.length) → (F.leaves j).State O)
    (env : TickEnv I) (resets : String → Bool) (j : Fin F.S.length) :
    Verilog.Leaf.IdleOff c
      (fun x => x.eval O F.leaves R env resets ((F.compile f rdecls c).run O R env resets).vals)
      (F.leaves j) ((F.compile f rdecls c).next j) := by
  cases F with
  | @mk S body leaves =>
    obtain ⟨hr, ha⟩ := hacts
    obtain ⟨-, -, hv⟩ := hm
    exact compileClock_idle body leaves f rdecls c hr ha hv O R env resets j

/-- **A well-formed design's externs are idle off the clock**: the
circuits of a tick of a declared clock `c` of a well-formed design drive
no action port of an extern's method on another clock
(`Compiled.ExternsIdle`), on every oracle. -/
theorem Compiled.externsIdle_of_wf {D : Design} {f : Flags} {C : Compiled D}
    (hwf : D.WF) (hC : D.compileWith f = some C) {c : String} (hc : c ∈ D.clocks) :
    C.ExternsIdle c := by
  have hacts : C.flat.toModule.ActsOnClock c :=
    C.flat_eq ▸ Module.actsOnClock_of_treeWF _ (Design.treeWF hwf hc)
  have hm : C.flat.toModule.MethodsOn c := C.flat_eq ▸ Design.methodsOn hwf hc
  intro O R env resets j
  rw [Compiled.clock_of_compileWith hC]
  exact FlatModule.compile_idle C.flat f D.resets c hacts hm O R env resets j

/-! ## The stages of a method -/

/-- A stage of a value or action method comes from that method's item
`it` of the schedule. -/
def Stage.Of {S : Scope} (body : Body S) (it : SchedItem S body.iface body.rules.length)
    (s : Stage S body.iface) : Prop :=
  (∀ v, s.out.valueIdx = some v → ∃ m, it = .value m ∧ m.val = v) ∧
    ∀ a, s.out.actionIdx = some a → ∃ m, it = .action m ∧ m.val = a

section MethodStages

variable {S : Scope} (body : Body S) (leaves : (j : Fin S.length) → Leaf S[j].2)

/-- An item adds at most one stage, of its own method if any. -/
theorem compileItem_stages (f : Flags) (skip : Fin S.length → Bool)
    (it : SchedItem S body.iface body.rules.length) (st : SchedState S body.iface) :
    ∀ s ∈ (compileItem body leaves f skip it st).stages, s ∈ st.stages ∨ Stage.Of body it s := by
  intro s hs
  cases it with
  | rule i =>
    rcases hca : compileAction leaves st.log body.rules[i].body .nil HwLog.empty
      (.ofFn fun _ => .zero) .one with ⟨r, ℓ, α, ok⟩
    simp only [compileItem, hca, SchedState.push, List.mem_cons] at hs
    rcases hs with rfl | hs
    · exact .inr ⟨fun _ h => (nomatch h), fun _ h => (nomatch h)⟩
    · exact .inl hs
  | inst j => exact .inl hs
  | value m =>
    rcases hca : compileAction leaves st.log (body.values m) (.cons (.inputArg m) .nil) HwLog.empty
      (.ofFn fun _ => .zero) .one with ⟨r, ℓ, α, ok⟩
    simp only [compileItem, hca, SchedState.push, List.mem_cons] at hs
    rcases hs with rfl | hs
    · exact .inr ⟨fun _ h => ⟨m, rfl, Option.some.inj h⟩, fun _ h => (nomatch h)⟩
    · exact .inl hs
  | action m =>
    rcases hca : compileAction leaves st.log (body.actions m) (.cons (.inputActArg m) .nil)
      HwLog.empty (.ofFn fun _ => .zero) .one with ⟨r, ℓ, α, ok⟩
    simp only [compileItem, hca, SchedState.push, List.mem_cons] at hs
    rcases hs with rfl | hs
    · exact .inr ⟨fun _ h => (nomatch h), fun _ h => ⟨m, rfl, Option.some.inj h⟩⟩
    · exact .inl hs

/-- A stage of the items of a schedule comes from one of them. -/
theorem compileItems_stages (f : Flags) :
    ∀ (items pre : List (SchedItem S body.iface body.rules.length)) (st : SchedState S body.iface),
      ∀ s ∈ (compileItems body leaves f pre items st).stages,
        s ∈ st.stages ∨ ∃ it ∈ items, Stage.Of body it s
  | [], _, _, s, hs => .inl hs
  | it :: items, pre, st, s, hs => by
    rcases compileItems_stages f items (pre ++ [it]) _ s hs with hs | ⟨it', hit', ho⟩
    · rcases compileItem_stages body leaves f _ it st s hs with hs | ho
      · exact .inl hs
      · exact .inr ⟨it, List.mem_cons_self, ho⟩
    · exact .inr ⟨it', List.mem_cons_of_mem _ hit', ho⟩

/-- A stage of clock `c` comes from an item of `c`'s schedule. -/
theorem compileClock_stages (f : Flags) (rdecls : List ResetDecl) (c : String) :
    ∀ s ∈ (compileClock body leaves f rdecls c).stages, ∃ it ∈ body.schedule c, Stage.Of body it s := by
  intro s hs
  simp only [compileClock, List.mem_reverse] at hs
  rcases compileItems_stages body leaves f (body.schedule c) [] .empty s hs with hs | h
  · simp [SchedState.empty] at hs
  · exact h

/-- Two clocks whose schedules put each method in its clock's schedule
only (`Module.MethodsOn`) have no stage of one method. -/
theorem compileClock_apart (f : Flags) (rdecls : List ResetDecl) {c c' : String}
    (hne : c' ≠ c)
    (hv : ∀ m, .value m ∈ body.schedule c → body.iface.values[m].clock = c)
    (ha : ∀ m, .action m ∈ body.schedule c → body.iface.actions[m].clock = c)
    (hv' : ∀ m, .value m ∈ body.schedule c' → body.iface.values[m].clock = c')
    (ha' : ∀ m, .action m ∈ body.schedule c' → body.iface.actions[m].clock = c') :
    ∀ s ∈ (compileClock body leaves f rdecls c').stages,
      ∀ s' ∈ (compileClock body leaves f rdecls c).stages,
        (s.out.valueIdx.isSome → s.out.valueIdx ≠ s'.out.valueIdx) ∧
          (s.out.actionIdx.isSome → s.out.actionIdx ≠ s'.out.actionIdx) := by
  intro s hs s' hs'
  obtain ⟨it, hit, ho⟩ := compileClock_stages body leaves f rdecls c' s hs
  obtain ⟨it', hit', ho'⟩ := compileClock_stages body leaves f rdecls c s' hs'
  refine ⟨fun hsome heq => ?_, fun hsome heq => ?_⟩
  · obtain ⟨v, hv0⟩ := Option.isSome_iff_exists.mp hsome
    obtain ⟨m, rfl, rfl⟩ := ho.1 _ hv0
    obtain ⟨m', rfl, hmm⟩ := ho'.1 _ (heq ▸ hv0)
    obtain rfl : m' = m := Fin.ext hmm
    exact hne ((hv' m' hit).symm.trans (hv m' hit'))
  · obtain ⟨v, hv0⟩ := Option.isSome_iff_exists.mp hsome
    obtain ⟨m, rfl, rfl⟩ := ho.2 _ hv0
    obtain ⟨m', rfl, hmm⟩ := ho'.2 _ (heq ▸ hv0)
    obtain rfl : m' = m := Fin.ext hmm
    exact hne ((ha' m' hit).symm.trans (ha m' hit'))

end MethodStages

/-- `compileClock_apart` for a flat module. -/
theorem FlatModule.compile_apart {I : Interface} (F : FlatModule I) (f : Flags)
    (rdecls : List ResetDecl) {c c' : String} (hne : c' ≠ c) (hm : F.toModule.MethodsOn c)
    (hm' : F.toModule.MethodsOn c') :
    ∀ s ∈ (F.compile f rdecls c').stages, ∀ s' ∈ (F.compile f rdecls c).stages,
      (s.out.valueIdx.isSome → s.out.valueIdx ≠ s'.out.valueIdx) ∧
        (s.out.actionIdx.isSome → s.out.actionIdx ≠ s'.out.actionIdx) := by
  cases F with
  | @mk S body leaves =>
    obtain ⟨hv, ha, -⟩ := hm
    obtain ⟨hv', ha', -⟩ := hm'
    exact compileClock_apart body leaves f rdecls hne hv ha hv' ha'

/-- **A well-formed design's clocks share no method**: no other declared
clock's schedule has a stage of a method that the schedule of a declared
clock `c` of a well-formed design has (`Compiled.MethodsApart`). -/
theorem Compiled.methodsApart_of_wf {D : Design} {f : Flags} {C : Compiled D}
    (hwf : D.WF) (hC : D.compileWith f = some C) {c : String} (hc : c ∈ D.clocks) :
    C.MethodsApart c := by
  intro c' hc' hne
  rw [Compiled.clock_of_compileWith hC, Compiled.clock_of_compileWith hC]
  exact FlatModule.compile_apart C.flat f D.resets hne (C.flat_eq ▸ Design.methodsOn hwf hc)
    (C.flat_eq ▸ Design.methodsOn hwf hc')

/-! ## The netlist of a well-formed design -/

namespace Verilog

/-- **The netlist the emitter prints steps as the cycle semantics does**,
for a well-formed design (`Design.netlist_step`, with its condition from
`Compiled.externsIdle_of_wf`): for a well-formed design that compiles,
total externs and a declared clock `c`, the state after a tick of `c` of
the netlist `build D C` is the tick's. -/
theorem _root_.Tuna.Design.netlist_step_wf {D : Design} {C : Compiled D} (hwf : D.WF)
    (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) {c : String} (hc : c ∈ D.clocks)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    (build D C).step C O c env resets R = (D.tick .fjfj O c env R resets).1 :=
  Design.netlist_step hC hO hc (C.externsIdle_of_wf hwf hC hc) env resets R

/-- What the environment sees of the netlist's tick is what it sees of the
cycle semantics', for a well-formed design (`Design.netlist_outputs`,
with its condition from `Compiled.methodsApart_of_wf`). -/
theorem _root_.Tuna.Design.netlist_outputs_wf {D : Design} {C : Compiled D} (hwf : D.WF)
    (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) {c : String} (hc : c ∈ D.clocks)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    (build D C).outputs C O c env resets R = (D.tick .fjfj O c env R resets).2.out.observe :=
  Design.netlist_outputs hC hO hc (C.methodsApart_of_wf hwf hC hc) env resets R

/-- The rules whose fire nodes are `1` in the netlist of a well-formed
design are the rules that fire in the tick, and the others those that
fail, in schedule order: `Design.netlist_fired`, which needs no condition
of the design but that it compiles. -/
theorem _root_.Tuna.Design.netlist_fired_wf {D : Design} {C : Compiled D} (_hwf : D.WF)
    (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) {c : String} (hc : c ∈ D.clocks)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    (((build D C).fired C O c env resets R).filter (·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.fired ∧
      (((build D C).fired C O c env resets R).filter (!·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.failed.map (·.1) :=
  Design.netlist_fired hC hO hc env resets R

end Verilog

end Tuna
