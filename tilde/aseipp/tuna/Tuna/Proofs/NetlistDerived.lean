-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.NetlistExpr
public import Tuna.Proofs.OraatTree

/-!
# The netlist's derived reset wires, and the printed module that reads them

The netlist the SystemVerilog emitter prints (`Verilog.buildAll`) is
`build`'s, then the signal of each derived reset of the flat module
appended (`buildDerivedM`): its condition compiled as a value method's
body without an argument from the empty log, at the level a port of its
polarity carries (`derivedSignal`). The printed module reads a derived
reset as that wire wherever it reads it, at any time and whatever the
clock; here the model of it does too, and is the cycle semantics:

- **The signal.** `derivedSignal_correct`: on every state, environment,
  resets and values of the previous log, the signal is `1` exactly when
  the derived reset's assertion (`DerivedReset.asserted`, the cycle
  semantics' condition from the empty log) is its polarity's asserted
  level, from Kôika's main lemma (`compileAction_correct`) for a log and
  an α that start empty: the condition succeeds, calls no action method
  and is at the asserted level. It reads no reset and no input of the
  environment: the right-hand side has none.
- **The nodes.** `buildAll`'s nodes after `build`'s are the signals'
  (`buildDerivedM_correct`, `addCircuitWith_correct` in the context of
  the first stage, whose `prev*` wires read the empty log, `ctxValsC_zero`),
  so `build`'s are a prefix and its roots `buildAll`'s
  (`buildAll_extending`), and it is well formed (`buildAll_wf`): the
  theorems of the netlist, stated for every netlist that extends
  `buildM`'s (`Design.netlist_step_wf` and its kin), hold of it.
- **The wires, on every clock.** `buildAll_derived`, and so
  `Built.DerivedWires` (`buildAll_derivedWires`): `buildAll`'s derived
  roots are the flat module's derived resets, by name and in order, and
  each one's node has, on every state, environment and resets, the value
  of the derived reset's assertion at its asserted level
  (`Built.DerivedWires.level`, whatever the reset's clock). For a derived
  reset on the clock that ticks, the input `inputReset` the circuits read
  (`Compiled.resetsAt`) is the same assertion (`Compiled.resetsAt_derived`).
  So `Design.netlist_derived` and, in any solution of the printed
  module's equations, `Design.printed_derived`.
- **The settles from the wires.** The netlist's own settle
  (`Built.settle`, `Built.settleAll`, `Built.start`, `Built.asyncReset`)
  applies the asynchronous derived resets and sets the derived levels as
  its wires say on the state the pass starts from; the wires say what the
  conditions do (`Built.DerivedWires.settleAsserted_eq`), so it is the
  design's (`Built.DerivedWires.settle_eq`, `settleAll_eq`, `start_eq`,
  `asyncReset_eq`).
- **What a tick reads.** The circuits of a tick read a reset only as a
  register's: the log of the rules reads none (`FlatModule.compile_log`),
  so two readings of the resets that agree at the reset of every register
  on the tick's clock step the leaves alike (`Leaf.step_congr`,
  `Built.stepCore_congr`), the externs' reset ports given apart. A
  well-formed design's register reads a reset of its own clock
  (`Design.resetOnClock_of_wf`), where the wire and the commit's input
  agree (`Built.DerivedWires.readReset_eq`, `Plan.readAt_eq`).
- **The printed module.** Its tick (`Plan.step`, `Plan.outputs`,
  `Plan.fired`), its derived resets read from the wires (`Plan.readAt`)
  and its settles made from them, is the cycle semantics'
  (`Design.printed_step_wf`, `Design.printed_outputs_wf`,
  `Design.printed_fired`), and the netlist's (`Plan.step_eq`,
  `Plan.outputs_eq`); its equations as its text reads them
  (`Plan.SolutionAt`) have one solution (`Plan.solutionAt_unique`), and
  under any of them it is the cycle semantics too
  (`Design.printed_step_any` and its kin). An extern's reset ports are
  presented as the tick's commit presents them (`Compiled.resetsAt`): the
  instances' `rst` and `arst`, whose text is scaffolding.
-/

@[expose] public section

namespace Tuna.Verilog

/-! ## The signal -/

/-- **The signal of a derived reset is its assertion** at its polarity's
asserted level: `1` exactly when the condition, evaluated as the cycle
semantics evaluates it from the empty log (`DerivedReset.asserted`),
succeeds without an action call at the asserted level, for an
active-high reset, and exactly when it does not, for an active-low one,
whose wire is low while it is asserted. On every state of the leaves
whose externs' value methods are total, and whatever the environment,
the resets and the values of the previous log, which the signal does not
read. -/
theorem derivedSignal_correct {I : Interface} (F : FlatModule I) {O : Oracle}
    (hO : ∀ j, (F.leaves j).ValueTotal O) (d : DerivedReset F.S)
    (R : (j : Fin F.S.length) → (F.leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (vals : LogVals F.S) :
    (derivedSignal F d).eval O F.leaves R env resets vals =
      BitVec.ofBool (d.asserted O (fun j => (F.leaves j).toModule) R == d.polarity.assertedLevel) := by
  unfold derivedSignal
  rcases hc : compileAction F.leaves HwLog.empty d.cond .nil HwLog.empty (.ofFn fun _ => .zero) .one
    with ⟨v, ℓ, α, ok⟩
  have hcorr := compileAction_correct (R := R) (env := env) (resets := resets) (vals := vals) hO
    HwLog.empty d.cond .nil HwLog.empty (.ofFn fun _ => .zero) .one [] [] eval_called_empty hc
  have hwf := HwLog.eval_wf (O := O) (leaves := F.leaves) (R := R) (env := env) (resets := resets)
    (vals := vals) HwLog.empty ℓ
  rw [HwLog.eval_empty] at hcorr hwf
  simp only [CEnv.eval] at hcorr
  unfold DerivedReset.asserted
  split_result hcorr
  · rename_i v' ℓ' α' β'
    obtain ⟨hv, hℓ, hα, hok, hw⟩ := hcorr
    -- the condition succeeded: `ok` and `wf` are `1`, the gate is whether
    -- it made no action call, and the signal is the value through the gate
    have hok1 : ok.eval O F.leaves R env resets vals = 1#1 := hok.mpr rfl
    have hwf1 : (HwLog.wf F.leaves HwLog.empty ℓ).eval O F.leaves R env resets vals = 1#1 :=
      hwf.mpr (hℓ ▸ hw.mpr (HwLog.wf_empty _))
    have hall : (Circuit.allS (List.finRange F.S.length) fun j => Circuit.notS (α j)).eval O
        F.leaves R env resets vals = 1#1 ↔ α' = [] := by
      rw [Circuit.eval_allS_eq_one]
      constructor
      · intro h
        cases α' with
        | nil => rfl
        | cons j _ =>
          exact absurd ((hα j).mpr (List.mem_cons_self ..))
            ((Circuit.eval_notS_eq_one _).mp (h j (List.mem_finRange j)))
      · rintro rfl j _
        exact (Circuit.eval_notS_eq_one _).mpr fun h => by simpa using (hα j).mp h
    have hG : (Circuit.andS (Circuit.andS ok (HwLog.wf F.leaves HwLog.empty ℓ))
        (Circuit.allS (List.finRange F.S.length) fun j => Circuit.notS (α j))).eval O F.leaves R
          env resets vals = BitVec.ofBool (decide (α' = [])) := by
      rw [← ofBool_decide_eq_one ((Circuit.andS (Circuit.andS ok (HwLog.wf F.leaves HwLog.empty ℓ))
        (Circuit.allS (List.finRange F.S.length) fun j => Circuit.notS (α j))).eval O F.leaves R
          env resets vals)]
      congr 1
      apply decide_eq_decide.mpr
      rw [Circuit.eval_andS_eq_one, Circuit.eval_andS_eq_one, hall]
      exact ⟨fun h => h.2, fun h => ⟨⟨hok1, hwf1⟩, h⟩⟩
    rcases bv1_cases v' with rfl | rfl <;> cases α' <;> cases d.polarity <;>
      simp only [Circuit.eval_andS, Circuit.eval_and, Circuit.eval_notS, Circuit.eval_not, hG, hv,
        reduceCtorEq, decide_true, decide_false] <;> decide
  · -- the condition failed: the gate is `0`, and the signal the deasserted level
    have hz : (Circuit.andS (Circuit.andS ok (HwLog.wf F.leaves HwLog.empty ℓ))
        (Circuit.allS (List.finRange F.S.length) fun j => Circuit.notS (α j))).eval O F.leaves R
          env resets vals = 0#1 := by
      rcases bv1_cases ((Circuit.andS (Circuit.andS ok (HwLog.wf F.leaves HwLog.empty ℓ))
        (Circuit.allS (List.finRange F.S.length) fun j => Circuit.notS (α j))).eval O F.leaves R
          env resets vals) with h | h
      · exact h
      · rw [Circuit.eval_andS_eq_one, Circuit.eval_andS_eq_one, hwf] at h
        rcases hcorr with h' | h'
        · exact absurd h.1.1 h'
        · exact absurd h.1.2 h'
    cases d.polarity <;>
      simp only [Circuit.eval_andS, Circuit.eval_and, Circuit.eval_notS, Circuit.eval_not, hz] <;> generalize Circuit.eval O F.leaves R env resets vals v = x <;> revert x <;> decide

/-! ## The nodes -/

/-- The context of the first stage of the first clock reads the empty
log, as every context of no clock does (`ctxValsOf`). -/
theorem ctxValsC_zero (D : Design) (C : Compiled D) (O : Oracle)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
    (resets : String → Bool) : ctxValsC D C O R env resets 0 = LogVals.empty := by
  unfold ctxValsC ctxValsOf
  split
  · rename_i cv hcv
    have h := List.find?_some hcv
    simp only [Bool.and_eq_true, decide_eq_true_eq] at h
    rw [show 0 - cv.base = 0 by omega]
    rfl
  · rfl

/-- The derived resets' phase of `buildAll` (`buildDerivedM`): it keeps
the invariant and only grows the netlist, and gives each derived reset of
the flat module, in order, its name and a node that computes its signal
in the first context, which reads the empty log. -/
theorem buildDerivedM_correct (D : Design) (C : Compiled D) {st st' : Conv C.flat.S D.iface}
    {ders : List (String × Nat)} (hinv : Conv.Inv C.flat.leaves (ctxValsC D C) st)
    (h : (buildDerivedM D C).run st = (ders, st')) :
    Conv.Inv C.flat.leaves (ctxValsC D C) st' ∧ st.1.Extends st'.1 ∧
      ders.length = C.flat.body.derived.length ∧
      ∀ k (hk : k < C.flat.body.derived.length), ∃ y, ders[k]? = some y ∧
        y.1 = C.flat.body.derived[k].name ∧
        Conv.NodeOf C.flat.leaves (ctxValsC D C) st'.1 0
          (derivedSignal C.flat C.flat.body.derived[k]) y.2 := by
  unfold buildDerivedM at h
  exact mapM_spec' (P := Conv.Inv C.flat.leaves (ctxValsC D C))
    (E := fun s s' => s.1.Extends s'.1)
    (Q := fun (d : DerivedReset C.flat.S) (y : String × Nat) (s : Conv C.flat.S D.iface) =>
      y.1 = d.name ∧ Conv.NodeOf C.flat.leaves (ctxValsC D C) s.1 0 (derivedSignal C.flat d) y.2)
    (fun _ => Builder.Extends.refl _) (fun _ _ _ h₁ h₂ => h₁.trans h₂)
    (fun (d : DerivedReset C.flat.S) (y : String × Nat) s s' hs _ he hq =>
      ⟨hq.1, hq.2.mono C.flat.leaves (ctxValsC D C) hs.1 he⟩)
    h hinv (fun d _ s hs r s' hr => by
      obtain ⟨i, s₁, h₁, h₂⟩ := run_bind_eq hr
      obtain ⟨hr₁, hs₁⟩ := run_pure_eq h₂
      subst hr₁
      rw [hs₁]
      obtain ⟨hi, he, hn⟩ := addCircuitWith_correct C.flat.leaves (ctxValsC D C) mkNode_adder 0 _
        (prevSound_zero C.flat.leaves (ctxValsC D C) mkNode_adder
          (fun O R env resets => ctxValsC_zero D C O R env resets))
        (derivedSignal C.flat d) s i s₁ hs h₁
      exact ⟨hi, he, rfl, hn⟩)

/-- **`build`'s netlist is a prefix of `buildAll`'s**, whose roots are
`build`'s and the signals': `buildAll` extends `buildM`'s netlist
(`Built.Extending`), so every theorem of `build`'s holds of it. -/
theorem buildAll_extending (D : Design) (C : Compiled D) : (buildAll D C).Extending D C := by
  have hinv := (buildM_correct mkNode_adder D C (rfl : (buildM D C).run ({}, {}) = _)).1
  obtain ⟨-, he, -, -⟩ := buildDerivedM_correct D C hinv
    (rfl : (buildDerivedM D C).run ((buildM D C).run ({}, {})).2 = _)
  exact ⟨((buildM D C).run ({}, {})).2, rfl, he⟩

/-- The netlist `buildAll` gives is well formed, as a builder with no
index: every node comes after its operands (the invariant, `Conv.Inv`). -/
theorem buildAll_wf (D : Design) (C : Compiled D) :
    ({ nodes := (buildAll D C).nodes } : Builder).Wf := by
  have hinv := (buildM_correct mkNode_adder D C (rfl : (buildM D C).run ({}, {}) = _)).1
  obtain ⟨hinv', -, -, -⟩ := buildDerivedM_correct D C hinv
    (rfl : (buildDerivedM D C).run ((buildM D C).run ({}, {})).2 = _)
  refine ⟨fun n i h => ?_, fun i n h => ?_⟩
  · simp at h
  · exact hinv'.1.2 i n h

/-- **The signals' nodes are the assertions**: `buildAll`'s derived roots
are the flat module's derived resets, by name and in order, and the node
of each has, on every state of the leaves whose externs' value methods
are total, whatever the environment and the resets, the value of the
derived reset's assertion (`DerivedReset.asserted`) at its polarity's
asserted level (`derivedSignal_correct`): it reads no reset and no input. -/
theorem buildAll_derived (D : Design) (C : Compiled D) :
    (buildAll D C).derived.length = C.flat.body.derived.length ∧
      ∀ k (hk : k < C.flat.body.derived.length), ∃ i,
        (buildAll D C).derived[k]? = some (C.flat.body.derived[k].name, i) ∧
        i < (buildAll D C).nodes.size ∧
        ∀ {O : Oracle}, (∀ j, (C.flat.leaves j).ValueTotal O) →
          ∀ (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
            (resets : String → Bool),
            (buildAll D C).val C O R env resets i =
              (BitVec.ofBool (C.flat.body.derived[k].asserted O
                (fun j => (C.flat.leaves j).toModule) R ==
                  C.flat.body.derived[k].polarity.assertedLevel)).toNat := by
  have hinv := (buildM_correct mkNode_adder D C (rfl : (buildM D C).run ({}, {}) = _)).1
  obtain ⟨-, -, hlen, hq⟩ := buildDerivedM_correct D C hinv
    (rfl : (buildDerivedM D C).run ((buildM D C).run ({}, {})).2 = _)
  refine ⟨hlen, fun k hk => ?_⟩
  obtain ⟨⟨name, i⟩, hy, hname, hn⟩ := hq k hk
  simp only at hname
  subst hname
  refine ⟨i, hy, hn.1, fun hO R env resets => ?_⟩
  rw [Built.val, ← derivedSignal_correct C.flat hO _ R env resets
    (ctxValsC D C _ R env resets 0)]
  exact hn.2.2 _ R env resets

/-! ## The circuits' input -/

/-- A flat module's derived resets, as its top module lists them with
their paths (`Module.derived`): its own, then its leaves'. -/
theorem _root_.Tuna.FlatModule.derived_toModule {I : Interface} (F : FlatModule I) :
    F.toModule.derived = F.body.derived.map (fun d => ([], d.name, d.clock, d.kind)) ++
      (List.finRange F.S.length).flatMap fun j =>
        (F.leaves j).toModule.derived.map fun (p, n, c, k) =>
          (F.S[j].1 :: p, n, (F.body.binds j).clock c, k) := by
  cases F; rfl

/-- The commit of a tick of `c` asserts, at a derived reset of a flat
module on `c`, exactly what its condition says on the state the commit
reads (`DerivedReset.asserted`), when the module's derived resets are
named apart (`Module.commitPred`, `Module.commitResets`). -/
theorem _root_.Tuna.FlatModule.commitPred_derived {I : Interface} (F : FlatModule I)
    (hnd : (F.body.derived.map (·.name)).Nodup) (O : Oracle) (c : String) (rs : String → Bool)
    (R : (j : Fin F.S.length) → (F.leaves j).State O) {d : DerivedReset F.S}
    (hd : d ∈ F.body.derived) (hc : d.clock = c) :
    F.toModule.commitPred O (· == c) rs (cast (F.state_eq_leaves O).symm R) d.name =
      d.asserted O (fun j => (F.leaves j).toModule) R := by
  cases F with
  | mk body leaves =>
    show Module.commitResets O body (fun j => (leaves j).toModule) (· == c) rs R d.name = _
    unfold Module.commitResets Body.resetPred Body.derivedAsserted
    have hisd : body.isDerived d.name = true := List.any_eq_true.mpr ⟨d, hd, beq_self_eq_true _⟩
    simp only [hisd, ↓reduceIte]
    rw [Bool.eq_iff_iff, List.elem_iff, List.mem_map]
    constructor
    · rintro ⟨e, he, hn⟩
      rw [List.mem_filter, Bool.and_eq_true] at he
      obtain rfl : e = d := eq_of_nodup_map (·.name) hnd he.1 hd hn
      exact he.2.2
    · intro ha
      refine ⟨d, List.mem_filter.mpr ⟨hd, ?_⟩, rfl⟩
      rw [Bool.and_eq_true, beq_iff_eq]
      exact ⟨hc, ha⟩

/-- **The circuits' input of a derived reset is its assertion**: for a
compiled design whose flat module's derived resets are named apart, the
reset the circuits of a tick of `c` read for a derived reset on `c`
(`Compiled.resetsAt`, `Circuit.inputReset`) is its condition on the state
they read (`DerivedReset.asserted`), on every state. -/
theorem _root_.Tuna.Compiled.resetsAt_derived {D : Design} (C : Compiled D)
    (hnd : (C.flat.body.derived.map (·.name)).Nodup) (O : Oracle) (c : String)
    (resets : String → Bool) (R : D.State O) {d : DerivedReset C.flat.S}
    (hd : d ∈ C.flat.body.derived) (hc : d.clock = c) :
    C.resetsAt O c resets R d.name =
      d.asserted O (fun j => (C.flat.leaves j).toModule)
        (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) := by
  unfold Compiled.resetsAt
  rw [commitPred_transport C.flat_eq O c (D.sampledPred c resets) R,
    ← C.flat.commitPred_derived hnd O c (D.sampledPred c resets) _ hd hc]
  congr 1
  rw [cast_cast]
  rfl

/-- A well-formed design's derived resets are named apart
(`Design.derivedApart_of_wf`), and so are those of the flat module it
compiles to, which are its top's own. -/
theorem _root_.Tuna.Design.derived_nodup_of_wf {D : Design} (hwf : D.WF) (C : Compiled D) :
    (C.flat.body.derived.map (·.name)).Nodup := by
  have hnd : D.derivedNames.Nodup := (Design.derivedApart_top (Design.derivedApart_of_wf hwf)).1
  unfold Design.derivedNames Design.derived at hnd
  rw [← C.flat_eq, FlatModule.derived_toModule, List.map_append, List.map_map] at hnd
  have := (List.nodup_append.mp hnd).1
  simpa [Function.comp_def, String.intercalate_singleton] using this

/-! ## The derived wires, on every clock -/

/-- What the derived roots of a netlist must be for the printed module to
read its derived resets from them (`Built.readReset`, `Built.settle`):
the flat module's derived resets, by name and in order, the node of each
having, on every state of the leaves whose externs' value methods are
total, whatever the environment and the resets, the value of its reset's
assertion at its asserted level. `buildAll`'s are (`buildAll_derivedWires`). -/
def Built.DerivedWires (B : Built) {D : Design} (C : Compiled D) : Prop :=
  B.derived.length = C.flat.body.derived.length ∧
    ∀ k (hk : k < C.flat.body.derived.length), ∃ i,
      B.derived[k]? = some (C.flat.body.derived[k].name, i) ∧
      ∀ {O : Oracle}, (∀ j, (C.flat.leaves j).ValueTotal O) →
        ∀ (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
          (resets : String → Bool),
          B.val C O R env resets i =
            (BitVec.ofBool (C.flat.body.derived[k].asserted O (fun j => (C.flat.leaves j).toModule)
              R == C.flat.body.derived[k].polarity.assertedLevel)).toNat

/-- `buildAll`'s derived roots are the derived resets' wires
(`buildAll_derived`). -/
theorem buildAll_derivedWires (D : Design) (C : Compiled D) : (buildAll D C).DerivedWires C := by
  obtain ⟨hlen, hk⟩ := buildAll_derived D C
  exact ⟨hlen, fun k hk' => let ⟨i, h1, _, h3⟩ := hk k hk'; ⟨i, h1, h3⟩⟩

/-- A wire carrying `a == p`, read at the level `p`, is `a`. -/
theorem level_ofBool (a p : Bool) :
    (decide ((BitVec.ofBool (a == p)).toNat % 2 = 1) == p) = a := by
  cases a <;> cases p <;> decide

namespace Built.DerivedWires

variable {B : Built} {D : Design} {C : Compiled D}

/-- The derived roots name the flat module's derived resets, in order. -/
theorem names (h : B.DerivedWires C) :
    B.derived.map (·.1) = C.flat.body.derived.map (·.name) := by
  apply List.ext_getElem?
  intro k
  simp only [List.getElem?_map]
  by_cases hk' : k < C.flat.body.derived.length
  · obtain ⟨i, hi, -⟩ := h.2 k hk'
    rw [hi, List.getElem?_eq_getElem hk']
    rfl
  · rw [List.getElem?_eq_none (by have := h.1; omega), List.getElem?_eq_none (by omega)]
    rfl

/-- A derived root's node reads no reset and no input of the
environment. -/
theorem val_congr (h : B.DerivedWires C) {O : Oracle} (hO : ∀ j, (C.flat.leaves j).ValueTotal O)
    {p : String × Nat} (hp : p ∈ B.derived)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env env' : TickEnv D.iface)
    (rs rs' : String → Bool) : B.val C O R env rs p.2 = B.val C O R env' rs' p.2 := by
  obtain ⟨k, hkl, rfl⟩ := List.getElem_of_mem hp
  obtain ⟨i, hi, hval⟩ := h.2 k (by have := h.1; omega)
  rw [List.getElem?_eq_getElem hkl, Option.some.injEq] at hi
  rw [hi, hval hO, hval hO]

/-- **The wire of every derived reset is its assertion**, whatever its
clock: in a flat module whose derived resets are named apart, the node of
a derived reset's root is at its asserted level exactly when the reset's
condition holds on the state (`DerivedReset.asserted`). -/
theorem level (h : B.DerivedWires C) (hnd : (C.flat.body.derived.map (·.name)).Nodup)
    {O : Oracle} (hO : ∀ j, (C.flat.leaves j).ValueTotal O) {d : DerivedReset C.flat.S}
    (hd : d ∈ C.flat.body.derived) {i : Nat} (hi : (d.name, i) ∈ B.derived)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
    (resets : String → Bool) :
    (decide (B.val C O R env resets i % 2 = 1) == d.polarity.assertedLevel) =
      d.asserted O (fun j => (C.flat.leaves j).toModule) R := by
  obtain ⟨k, hkl, hkd⟩ := List.getElem_of_mem hd
  obtain ⟨k', hk'l, hk'd⟩ := List.getElem_of_mem hi
  obtain ⟨i', hi', hval⟩ := h.2 k' (by have := h.1; omega)
  rw [List.getElem?_eq_getElem hk'l, hk'd, Option.some.injEq, Prod.mk.injEq] at hi'
  obtain ⟨hn, rfl⟩ := hi'
  have hkk : k' = k := hnd.getElem_inj.mp
    (show (C.flat.body.derived.map (·.name))[k']'(by simp; have := h.1; omega) =
      (C.flat.body.derived.map (·.name))[k]'(by simp; omega) by simp [hn, hkd])
  subst hkk
  rw [hkd] at hval
  rw [hval hO]
  exact level_ofBool _ _

/-- The printed module reads a reset where the commit of a tick of `c`
presents it (`Compiled.resetsAt`) at every reset that no derived reset of
another clock is named as: a port as the tick samples it, and a derived
reset on `c` by its wire, which `wire` reads at its node as the netlist's
wires are, at the reset's assertion. -/
theorem readReset_eq (h : B.DerivedWires C) (hnd : (C.flat.body.derived.map (·.name)).Nodup)
    {O : Oracle} {c : String} {resets : String → Bool} {R : D.State O} {wire : Nat → Nat}
    (hw : ∀ d ∈ C.flat.body.derived, ∀ i, (d.name, i) ∈ B.derived →
      (decide (wire i % 2 = 1) == d.polarity.assertedLevel) =
        d.asserted O (fun j => (C.flat.leaves j).toModule)
          (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)))
    (x : String) (hx : ∀ d ∈ C.flat.body.derived, d.name = x → d.clock = c) :
    B.readReset C wire (C.resetsAt O c resets R) x = C.resetsAt O c resets R x := by
  unfold Built.readReset
  cases hl : B.derived.lookup x with
  | none => rfl
  | some i =>
    have hmem := mem_of_lookup hl
    have hx' : x ∈ C.flat.body.derived.map (·.name) := h.names ▸ List.mem_map.mpr ⟨_, hmem, rfl⟩
    obtain ⟨d, hd, rfl⟩ := List.mem_map.mp hx'
    have hfind : C.flat.body.derived.find? (·.name == d.name) = some d := by
      obtain ⟨d', hd'⟩ : ∃ d', C.flat.body.derived.find? (·.name == d.name) = some d' :=
        Option.isSome_iff_exists.mp (List.find?_isSome.mpr ⟨d, hd, by simp⟩)
      have hn := List.find?_some hd'
      rw [hd', eq_of_nodup_map (·.name) hnd (List.mem_of_find?_eq_some hd') hd (by simpa using hn)]
    simp only [hfind, Option.map_some, Option.getD_some]
    rw [hw d hd i hmem, Compiled.resetsAt_derived C hnd O c resets R hd (hx d hd rfl)]

end Built.DerivedWires

/-- The reading of the resets depends on `wire` only at the derived
roots. -/
theorem Built.readReset_congr {B : Built} {D : Design} {C : Compiled D} {wire wire' : Nat → Nat}
    (hw : ∀ p ∈ B.derived, wire p.2 = wire' p.2) (ports : String → Bool) :
    B.readReset C wire ports = B.readReset C wire' ports := by
  funext x
  unfold Built.readReset
  cases hl : B.derived.lookup x with
  | none => rfl
  | some i => simp only [hw _ (mem_of_lookup hl)]

/-! ## The settles from the wires -/

/-- The pairs of a list with what `f` gives each. -/
theorem zip_map_self {α β : Type} (f : α → β) :
    ∀ l : List α, l.zip (l.map f) = l.map fun a => (a, f a)
  | [] => rfl
  | a :: l => by simp only [List.map_cons, List.zip_cons_cons, zip_map_self f l]

/-- Filtering a list paired with another, by what each pair says of its
first element, is filtering the list. -/
theorem zip_filter_fst {α β : Type} (f : α → Bool) (g : α × β → Bool) :
    ∀ (l : List α) (l' : List β), l'.length = l.length →
      (∀ k (hk : k < l.length) (hk' : k < l'.length), g (l[k], l'[k]) = f l[k]) →
      ((l.zip l').filter g).map (·.1) = l.filter f
  | [], _, _, _ => by simp
  | _ :: _, [], h, _ => by simp at h
  | a :: l, b :: l', h, hg => by
    have h0 : g (a, b) = f a := hg 0 (by simp) (by simp)
    have ih := zip_filter_fst f g l l' (by simpa using h) fun k hk hk' => by
      have := hg (k + 1) (by simp; omega) (by simp; omega)
      simp only [List.getElem_cons_succ] at this
      exact this
    simp only [List.zip_cons_cons, List.filter_cons, h0]
    split <;> simp [ih]

/-- A flat module's derived resets asserted on `s₀`, as a settle reads
them (`Module.settleAsserted`). -/
theorem _root_.Tuna.FlatModule.settleAsserted_toModule {I : Interface} (F : FlatModule I)
    (O : Oracle) (s₀ : F.State O) :
    F.toModule.settleAsserted O s₀ =
      (((F.body.derived.filter fun d =>
          d.asserted O (fun j => (F.leaves j).toModule) (cast (F.state_eq_leaves O) s₀)).filter
            fun d => d.kind == .async).map (·.name),
        (F.body.derived.filter fun d =>
          d.asserted O (fun j => (F.leaves j).toModule) (cast (F.state_eq_leaves O) s₀)).map
            (·.name)) := by
  cases F; rfl

namespace Built.DerivedWires

variable {B : Built} {D : Design} {C : Compiled D}

/-- The derived resets the wires assert are those the conditions do: a
settle of the netlist applies what a settle of the flat module does. -/
theorem settleAsserted_eq (h : B.DerivedWires C) {O : Oracle}
    (hO : ∀ j, (C.flat.leaves j).ValueTotal O)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) :
    B.settleAsserted C O R =
      C.flat.toModule.settleAsserted O (cast (C.flat.state_eq_leaves O).symm R) := by
  rw [FlatModule.settleAsserted_toModule, cast_cast, cast_eq]
  simp only [Built.settleAsserted]
  rw [zip_filter_fst (fun d => d.asserted O (fun j => (C.flat.leaves j).toModule) R) _ _ _ h.1
    fun k hk hk' => ?_]
  obtain ⟨i, hi, hval⟩ := h.2 k hk
  rw [List.getElem?_eq_getElem hk', Option.some.injEq] at hi
  simp only [hi]
  rw [hval hO]
  exact level_ofBool _ _

/-- A settle of a design is one of the flat module it compiles to. -/
theorem _root_.Tuna.Verilog.settle_transport {I : Interface} {M M' : Module I} (h : M' = M)
    (O : Oracle) (s : M.State O) :
    M.settle O (fun _ => false) (fun _ => none) s s =
      cast (congrArg (Module.State O) h) (M'.settle O (fun _ => false) (fun _ => none)
        (cast (congrArg (Module.State O) h).symm s) (cast (congrArg (Module.State O) h).symm s)) := by
  subst h; rfl

/-- **A pass of the netlist's settle is the design's**: the wires assert
what the conditions do, on the state the pass starts from. -/
theorem settle_eq (h : B.DerivedWires C) {O : Oracle} (hO : ∀ j, (C.flat.leaves j).ValueTotal O)
    (s : D.State O) : B.settle C O s = D.settle O s := by
  simp only [Built.settle, Design.settle]
  rw [settle_transport C.flat_eq O s, h.settleAsserted_eq hO, cast_cast, cast_eq,
    Module.settleWith_eq]
  rfl

/-- The netlist's settle is the design's (`Design.settleAll`). -/
theorem settleAll_eq (h : B.DerivedWires C) {O : Oracle} (hO : ∀ j, (C.flat.leaves j).ValueTotal O)
    (s : D.State O) : B.settleAll C O s = D.settleAll O s := by
  unfold Built.settleAll Design.settleAll
  rw [show B.settle C O = D.settle O from funext (h.settle_eq hO)]

/-- The state the printed module's circuits of a tick read is the
circuits' (`Compiled.start`). -/
theorem start_eq (h : B.DerivedWires C) {O : Oracle} (hO : ∀ j, (C.flat.leaves j).ValueTotal O)
    (c : String) (resets : String → Bool) (R : D.State O) :
    B.start C O c resets R = C.start O c resets R :=
  h.settleAll_eq hO _

/-- An asynchronous reset between ticks in the printed module is the
design's (`Design.asyncReset`). -/
theorem asyncReset_eq (h : B.DerivedWires C) {O : Oracle}
    (hO : ∀ j, (C.flat.leaves j).ValueTotal O) (rs : String) (s : D.State O) :
    B.asyncReset C O rs s = D.asyncReset O rs s := by
  unfold Built.asyncReset Design.asyncReset
  split
  · exact h.settleAll_eq hO _
  · rfl

end Built.DerivedWires

/-! ## What a register reads -/

/-- A leaf of a flat module puts its reset on its clock when it is one of
the module's derived resets `ds`: a register's reset, if it has one and
a derived reset is named as it, is on the register's clock, through the
leaf's binding `σ`. Nothing of the other leaves. -/
def _root_.Tuna.Leaf.ResetOnClock {S : Scope} (ds : List (DerivedReset S)) (σ : Binding) :
    {J : Interface} → Leaf J → Prop
  | _, .reg r => ∀ x, r.reset = some x → ∀ d ∈ ds, d.name = σ.reset x → d.clock = σ.clock r.clock
  | _, _ => True

/-- A leaf without problems in a module whose reset namespace `P'` names
each reset once, among them the derived resets `ds`, puts its reset on
its clock: a register's reset is a reset of `P'` on its clock
(`Module.resetsDeclared_reg`). -/
theorem _root_.Tuna.Leaf.resetOnClock_of {S : Scope} {J : Interface} (l : Leaf J)
    (ds : List (DerivedReset S)) (P P' : Interface) (path : List String) (name : String)
    (σ : Binding) (hds : ∀ d ∈ ds, (⟨d.name, d.clock, d.kind, d.polarity⟩ : ResetPort) ∈ P'.resets)
    (hnd : (P'.resets.map (·.name)).Nodup) (hp : l.toModule.leafProblems P P' path name σ = []) :
    l.ResetOnClock ds σ := by
  cases l with
  | reg r =>
    intro x hx d hd hn
    obtain ⟨q, hq, hqn, hqc⟩ := Module.resetsDeclared_reg P P' path name σ r hp x hx
    have := eq_of_nodup_map (·.name) hnd (hds d hd) hq (hn.trans hqn.symm)
    rw [← hqc, ← this]
  | mem _ | extern _ _ _ | rst _ _ | childless _ _ => trivial

/-- A flat module without problems puts each register's reset on the
register's clock when it is one of its derived resets. -/
theorem _root_.Tuna.FlatModule.resetOnClock {I : Interface} (F : FlatModule I) (D : Design)
    (path : List String) (h : F.toModule.problems D path = []) (j : Fin F.S.length) :
    (F.leaves j).ResetOnClock F.body.derived (F.body.binds j) := by
  cases F with
  | @mk S body leaves =>
    have hnd := Module.resets_nodup_of_iface path body.resetSpace (by
      simp only [FlatModule.toModule, Module.problems, List.append_eq_nil_iff] at h
      exact h.1.1.1.1.1.1)
    simp only [FlatModule.toModule, Module.problems, List.append_eq_nil_iff,
      List.flatMap_eq_nil_iff] at h
    obtain ⟨⟨⟨⟨⟨⟨-, hleafP⟩, -⟩, -⟩, -⟩, -⟩, -⟩ := h
    exact Leaf.resetOnClock_of (leaves j) body.derived body.iface body.resetSpace path _
      (body.binds j) (fun d hd => List.mem_append_right _ (List.mem_map.mpr ⟨d, hd, rfl⟩)) hnd
      (hleafP j (List.mem_finRange j))

/-- A well-formed design's flat module puts each register's reset on the
register's clock when it is one of its derived resets. -/
theorem _root_.Tuna.Design.resetOnClock_of_wf {D : Design} (hwf : D.WF) (C : Compiled D)
    (j : Fin C.flat.S.length) :
    (C.flat.leaves j).ResetOnClock C.flat.body.derived (C.flat.body.binds j) := by
  have h := (List.append_eq_nil_iff.mp (Design.problems_tree hwf)).2
  rw [← C.flat_eq] at h
  exact C.flat.resetOnClock D [] h j

/-- Two readings of the resets agree where a leaf's commit of a tick of
`c` reads them: at a register on `c`, its reset (`Module.commitReg`); an
extern's reset ports are read apart (`Leaf.step`'s `resets`). -/
def _root_.Tuna.Leaf.ResetsAgree (c : String) (σ : Binding) (rs rs' : String → Bool) :
    {J : Interface} → Leaf J → Prop
  | _, .reg r => σ.clock r.clock = c → ∀ x, r.reset = some x → rs (σ.reset x) = rs' (σ.reset x)
  | _, _ => True

/-- Readings that agree at every reset no derived reset of another clock
than `c` is named as agree where a leaf that puts its reset on its clock
reads them. -/
theorem _root_.Tuna.Leaf.resetsAgree_of {S : Scope} {J : Interface} (l : Leaf J)
    {ds : List (DerivedReset S)} {σ : Binding} (hl : l.ResetOnClock ds σ) (c : String)
    {rs rs' : String → Bool} (h : ∀ x, (∀ d ∈ ds, d.name = x → d.clock = c) → rs x = rs' x) :
    l.ResetsAgree c σ rs rs' := by
  cases l with
  | reg r =>
    intro hc x hx
    exact h _ fun d hd hn => (hl x hx d hd hn).trans hc
  | mem _ | extern _ _ _ | rst _ _ | childless _ _ => trivial

/-- A leaf's step is the same under two readings of the resets that agree
where its commit reads them, when its log evaluates alike under both:
the circuits read a reset only as a register's, and the externs' reset
ports are given apart (`ext`). -/
theorem _root_.Tuna.Leaf.step_congr {S : Scope} {I : Interface} {O : Oracle}
    {leaves : (j : Fin S.length) → Leaf S[j].2} {R : (j : Fin S.length) → (leaves j).State O}
    {env : TickEnv I} (c : String) (σ : Binding) {J : Interface} (l : Leaf J) (Rl : l.State O)
    (Lc : LeafLog S I J)
    (rd : (m : Fin J.values.length) → Circuit S I J.values[m].arg → Circuit S I J.values[m].ret)
    {rs rs' ext : String → Bool} {vals vals' : LogVals S}
    (hrd : ∀ m a, (rd m a).eval O leaves R env rs vals =
      l.value O Rl m (a.eval O leaves R env rs vals))
    (hrd' : ∀ m a, (rd m a).eval O leaves R env rs' vals' =
      l.value O Rl m (a.eval O leaves R env rs' vals'))
    (hlog : l.evalLog O leaves R env rs vals Lc = l.evalLog O leaves R env rs' vals' Lc)
    (hag : l.ResetsAgree c σ rs rs') :
    l.step O c σ ext (fun x => x.eval O leaves R env rs vals) (l.next c σ Lc rd) Rl =
      l.step O c σ ext (fun x => x.eval O leaves R env rs' vals') (l.next c σ Lc rd) Rl := by
  cases l with
  | reg r =>
    have h1 := Leaf.step_correct (resets := rs) (vals := vals) c σ (.reg r) Rl Lc rd hrd
    have h2 := Leaf.step_correct (resets := rs') (vals := vals') c σ (.reg r) Rl Lc rd hrd'
    show (Leaf.reg r).step O c σ rs _ _ Rl = (Leaf.reg r).step O c σ rs' _ _ Rl
    rw [h1, h2, hlog]
    show Module.commitReg r _ _ _ Rl = Module.commitReg r _ _ _ Rl
    unfold Module.commitReg
    by_cases hc : σ.clock r.clock = c
    · simp only [hc, beq_self_eq_true, ↓reduceIte]
      cases hr : r.reset with
      | none => rfl
      | some x => simp only [hag hc x hr]
    · simp [hc] <;> rfl
  | mem m =>
    have h1 := Leaf.step_correct (resets := rs) (vals := vals) c σ (.mem m) Rl Lc rd hrd
    have h2 := Leaf.step_correct (resets := rs') (vals := vals') c σ (.mem m) Rl Lc rd hrd'
    show (Leaf.mem m).step O c σ rs _ _ Rl = (Leaf.mem m).step O c σ rs' _ _ Rl
    rw [h1, h2, hlog]
    rfl
  | extern e J args =>
    have hw : LeafLog.wrVal O leaves R env rs vals Lc = LeafLog.wrVal O leaves R env rs' vals' Lc :=
      congrArg ExternLog.wr hlog
    show Module.commitExtern _ _ _ ⟨fun _ => false, LeafLog.wrVal O leaves R env rs vals Lc⟩ Rl =
      Module.commitExtern _ _ _ ⟨fun _ => false, LeafLog.wrVal O leaves R env rs' vals' Lc⟩ Rl
    rw [hw]
  | rst _ _ => rfl
  | childless _ _ => rfl

/-- **The netlist's step is the circuits' under a reading of the resets
that agrees with the commit's where the registers of the tick read
them**: for a design compiled under flags with a sound certificate, an
oracle total on its externs and a declared clock `c` whose externs' action
calls are on `c`, a netlist that extends `buildM`'s steps, with its
expressions and registers reading `rs` and its externs' reset ports
`ext`, as the circuits do with `ext`, when `rs` and `ext` agree at the
reset of every register on `c`: the circuits read a reset only there,
the log of the rules reading none (`FlatModule.compile_log`). -/
theorem Built.stepCore_congr {B : Built} {D : Design} {f : Flags} {C : Compiled D}
    (hB : B.Extending D C) (hC : D.compileWith f = some C) (hcert : f.cert.Sound) {O : Oracle}
    (hO : O.TotalOn D) {c : String} (hc : c ∈ D.clocks) (hidle : C.ExternsIdle c)
    (env : TickEnv D.iface) (rs ext : String → Bool) (R : D.State O)
    (hag : ∀ j, (C.flat.leaves j).ResetsAgree c (C.flat.body.binds j) rs ext) :
    B.stepCore C O c env rs ext R = C.stepCore O c env ext R := by
  rw [← Built.stepCore_of_extending hB hC hc hidle O env ext R]
  simp only [Built.stepCore]
  congr 2
  funext j
  generalize cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R) = R'
  rw [Built.stepLeaf_of_extending hB hC hc hidle O env rs ext R' j,
    Built.stepLeaf_of_extending hB hC hc hidle O env ext ext R' j]
  obtain ⟨L, Lsem, hnext, hlog⟩ := C.flat.compile_log (C.valueTotal hO) hcert c env R'
  rw [Compiled.clock_of_compileWith hC, hnext j]
  exact Leaf.step_congr c _ _ (R' j) (L j) _ (fun _ _ => rfl) (fun _ _ => rfl)
    (congrFun ((hlog rs).trans (hlog ext).symm) j) (hag j)

/-! ## The printed module reads the derived wires -/

/-- The plan's derived roots are the unfoldings of the netlist's. -/
theorem plan_derived (B : Built) :
    (plan B).derived = B.derived.map fun p => (p.1, B.unfold p.2) := rfl

/-- **The printed module's tick from the state it reads, as its text
reads the resets, is the semantics'**: for a well-formed design that
compiles, an oracle total on its externs and a declared clock `c`, the
expressions of the plan of a well-formed netlist extending `buildM`'s
whose derived roots are the derived resets' wires, evaluated with every
derived reset read as its wire says (`Plan.readAt`) or by any reading
`rs` that agrees with it at each derived reset of `c` and at every other
reset that is no derived reset, the externs' reset ports as the commit
presents them, give the state the schedule and the commit of a tick of
`c` leave (`Design.tickCore`). A register reads only resets of its own
clock (`Design.resetOnClock_of_wf`), where the wire and the commit's
input are the same assertion (`Built.DerivedWires.readReset_eq`). -/
theorem Plan.stepCore_read {B : Built} {D : Design} {C : Compiled D} (hB : B.Extending D C)
    (hBwf : B.builder.Wf) (hwf : D.WF) (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D)
    {c : String} (hc : c ∈ D.clocks) (env : TickEnv D.iface) (resets rs : String → Bool)
    (R : D.State O)
    (hrs : ∀ x, (∀ d ∈ C.flat.body.derived, d.name = x → d.clock = c) →
      rs x = C.resetsAt O c resets R x) :
    (plan B).stepCore B C O c env rs (C.resetsAt O c resets R) R =
      (D.tickCore .fjfj O c env R resets).1 := by
  rw [Plan.stepCore_eq hBwf, Built.stepCore_congr hB hC (f := .optimized) Certificate.static_sound hO hc
    (C.externsIdle_of_wf hwf hC hc) env _ _ R
    fun j => Leaf.resetsAgree_of _ (Design.resetOnClock_of_wf hwf C j) c hrs]
  exact Design.compileWith_stepCore (f := .optimized) Certificate.static_sound hC hO c env resets R

/-- The reading of a derived reset from the netlist's values, with any
resets, is its assertion: `Plan.readAt` agrees with the commit's input at
every reset of the tick's clock and at every port. -/
theorem Plan.readAt_eq {B : Built} {D : Design} {C : Compiled D} (hder : B.DerivedWires C)
    (hwf : D.WF) {O : Oracle} (hO : O.TotalOn D) {c : String} (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) (x : String)
    (hx : ∀ d ∈ C.flat.body.derived, d.name = x → d.clock = c) :
    Plan.readAt B C O c env resets R x = C.resetsAt O c resets R x :=
  hder.readReset_eq (Design.derived_nodup_of_wf hwf C)
    (fun _ hd _ hi => hder.level (Design.derived_nodup_of_wf hwf C) (C.valueTotal hO) hd hi _ _ _)
    x hx

/-- What the printed module's outputs read from the state it reads is
what the schedule of a tick gives, whatever reading of the resets: no
output reads one. -/
theorem Plan.outputsCore_read {B : Built} {D : Design} {C : Compiled D} (hB : B.Extending D C)
    (hBwf : B.builder.Wf) (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D)
    {c : String} (hc : c ∈ D.clocks) (hapart : C.MethodsApart c) (env : TickEnv D.iface)
    (rs resets : String → Bool) (R : D.State O) :
    (plan B).outputsCore B C O c env rs R = (D.tickCore .fjfj O c env R resets).2.out.observe := by
  rw [Plan.outputsCore_eq hBwf, Built.outputsCore_of_extending hB hc hapart O env rs R]
  exact Design.compileWith_outputsCore (f := .optimized) Certificate.static_sound hC hO c env rs
    resets R

/-- The rules the printed module fires from the state it reads are those
of the schedule of a tick, whatever reading of the resets. -/
theorem Plan.firedCore_read {B : Built} {D : Design} {C : Compiled D} (hB : B.Extending D C)
    (hBwf : B.builder.Wf) (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D)
    {c : String} (hc : c ∈ D.clocks) (env : TickEnv D.iface) (rs resets : String → Bool)
    (R : D.State O) :
    (((plan B).firedCore B C O c env rs R).filter (·.2)).map (·.1) =
        (D.tickCore .fjfj O c env R resets).2.fired.fired ∧
      (((plan B).firedCore B C O c env rs R).filter (!·.2)).map (·.1) =
        (D.tickCore .fjfj O c env R resets).2.fired.failed.map (·.1) := by
  rw [Plan.firedCore_eq hBwf, Built.firedCore_of_extending hB hc O env rs R]
  exact Design.compileWith_firedCore (f := .optimized) Certificate.static_sound hC hO c env rs
    resets R

/-- **The printed module is the cycle semantics**: for a well-formed
design that compiles, an oracle total on its externs and a declared clock
`c`, the tick of `c` that the expressions of the plan compute
(`Plan.step`), from the plan of a well-formed netlist extending `buildM`'s
whose derived roots are the derived resets' wires (`buildAll`'s, which the
emitter prints), with the netlist's own settles around it
(`Built.settleAll`) and a derived reset read as its wire, is the tick's. -/
theorem _root_.Tuna.Design.printed_step_wf {D : Design} {C : Compiled D} {B : Built}
    (hB : B.Extending D C) (hBwf : B.builder.Wf) (hder : B.DerivedWires C) (hwf : D.WF)
    (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) {c : String} (hc : c ∈ D.clocks)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    (plan B).step B C O c env resets R = (D.tick .fjfj O c env R resets).1 := by
  simp only [Plan.step]
  rw [hder.start_eq (C.valueTotal hO), Plan.stepCore_read hB hBwf hwf hC hO hc env resets _ _
    (Plan.readAt_eq hder hwf hO env resets _), hder.settleAll_eq (C.valueTotal hO)]
  rfl

/-- What the environment sees of the printed module's tick is what it
sees of the cycle semantics', under `Design.printed_step_wf`'s
hypotheses. -/
theorem _root_.Tuna.Design.printed_outputs_wf {D : Design} {C : Compiled D} {B : Built}
    (hB : B.Extending D C) (hBwf : B.builder.Wf) (hder : B.DerivedWires C) (hwf : D.WF)
    (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) {c : String} (hc : c ∈ D.clocks)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    (plan B).outputs B C O c env resets R = (D.tick .fjfj O c env R resets).2.out.observe := by
  simp only [Plan.outputs]
  rw [hder.start_eq (C.valueTotal hO), Plan.outputsCore_read hB hBwf hC hO hc
    (C.methodsApart_of_wf hwf hC hc) env _ resets]
  rfl

/-- The rules whose `fire` expressions are `1` in the printed module are
the rules the tick fires, the others those that fail, in schedule order,
for any design that compiles. -/
theorem _root_.Tuna.Design.printed_fired {D : Design} {C : Compiled D} {B : Built}
    (hB : B.Extending D C) (hBwf : B.builder.Wf) (hder : B.DerivedWires C)
    (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) {c : String} (hc : c ∈ D.clocks)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    (((plan B).fired B C O c env resets R).filter (·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.fired ∧
      (((plan B).fired B C O c env resets R).filter (!·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.failed.map (·.1) := by
  simp only [Plan.fired]
  rw [hder.start_eq (C.valueTotal hO)]
  exact Plan.firedCore_read hB hBwf hC hO hc env _ resets _

/-- The printed module's tick, its derived resets read from the wires and
its settles made from them, is the netlist's (`Built.step`, which takes
the semantics' settles and the commit's inputs), under
`Design.printed_step_wf`'s hypotheses. -/
theorem Plan.step_eq {D : Design} {C : Compiled D} {B : Built} (hB : B.Extending D C)
    (hBwf : B.builder.Wf) (hder : B.DerivedWires C) (hwf : D.WF) (hC : D.compile = some C)
    {O : Oracle} (hO : O.TotalOn D) {c : String} (hc : c ∈ D.clocks) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) :
    (plan B).step B C O c env resets R = B.step C O c env resets R :=
  (Design.printed_step_wf hB hBwf hder hwf hC hO hc env resets R).trans
    (Design.netlist_step_wf hB hwf hC hO hc env resets R).symm

/-- What the environment sees of the printed module's tick is what it
sees of the netlist's (`Built.outputs`), under `Design.printed_step_wf`'s
hypotheses. -/
theorem Plan.outputs_eq {D : Design} {C : Compiled D} {B : Built} (hB : B.Extending D C)
    (hBwf : B.builder.Wf) (hder : B.DerivedWires C) (hwf : D.WF) (hC : D.compile = some C)
    {O : Oracle} (hO : O.TotalOn D) {c : String} (hc : c ∈ D.clocks) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) :
    (plan B).outputs B C O c env resets R = B.outputs C O c env resets R :=
  (Design.printed_outputs_wf hB hBwf hder hwf hC hO hc env resets R).trans
    (Design.netlist_outputs_wf hB hwf hC hO hc env resets R).symm

/-! ## The printed module under any solution of its equations -/

/-- In a solution of the printed module's equations as its text reads
them (`Plan.SolutionAt`), each derived root reads as its node's value. -/
theorem Plan.SolutionAt.derived {B : Built} {D : Design} {C : Compiled D} (hBwf : B.builder.Wf)
    {O : Oracle} {R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O}
    {env : TickEnv D.iface} {ports : String → Bool} {wire : Nat → Nat}
    (hsol : (plan B).SolutionAt B C O R env ports wire) {p : String × Nat} (hp : p ∈ B.derived) :
    wire p.2 = B.val C O R env (B.readReset C wire ports) p.2 := by
  have hz : (p, (p.1, B.unfold p.2)) ∈ B.derived.zip (plan B).derived := by
    rw [plan_derived, zip_map_self]
    exact List.mem_map.mpr ⟨p, hp, rfl⟩
  rw [hsol.2 _ hz]
  exact Plan.eval_unfold_solution hBwf hsol.1 p.2

/-- In a solution of the printed module's equations as its text reads
them, the reading of the resets is the one from the netlist's values. -/
theorem Plan.SolutionAt.readReset_eq {B : Built} {D : Design} {C : Compiled D}
    (hBwf : B.builder.Wf) (hder : B.DerivedWires C) {O : Oracle}
    (hO : ∀ j, (C.flat.leaves j).ValueTotal O)
    {R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O} {env : TickEnv D.iface}
    {ports : String → Bool} {wire : Nat → Nat} (hsol : (plan B).SolutionAt B C O R env ports wire)
    (env' : TickEnv D.iface) (rs : String → Bool) :
    B.readReset C wire ports = B.readReset C (B.val C O R env' rs) ports :=
  Built.readReset_congr (fun _ hp => (hsol.derived hBwf hp).trans (hder.val_congr hO hp R _ _ _ _))
    ports

/-- **The printed module's equations, as its text reads the resets, have
one solution**: the netlist's values, with the resets read from them
(`Built.readReset`), solve them, and every solution reads every name, a
wire, an extern call or a derived reset's wire, as its node's value with
those resets. -/
theorem Plan.solutionAt_unique {B : Built} {D : Design} {C : Compiled D} (hBwf : B.builder.Wf)
    (hder : B.DerivedWires C) {O : Oracle} (hO : ∀ j, (C.flat.leaves j).ValueTotal O)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
    (ports : String → Bool) :
    let rd := B.readReset C (B.val C O R env ports) ports
    (plan B).SolutionAt B C O R env ports (B.val C O R env rd) ∧
      ∀ wire, (plan B).SolutionAt B C O R env ports wire →
        ∀ i, ((plan B).named i = true ∨ (B.builder.get i).isCall = true ∨ i ∈ B.derived.map (·.2)) →
          wire i = B.val C O R env rd i := by
  intro rd
  have hrd : B.readReset C (B.val C O R env rd) ports = rd :=
    Built.readReset_congr (fun _ hp => hder.val_congr hO hp R _ _ _ _) ports
  refine ⟨⟨?_, fun p hp => ?_⟩, fun wire hsol i hi => ?_⟩
  · rw [hrd]
    exact Plan.solution_val hBwf C O R env rd
  · rw [hrd]
    rw [plan_derived, zip_map_self] at hp
    obtain ⟨q, -, rfl⟩ := List.mem_map.mp hp
    exact (Plan.eval_unfold hBwf C O R env rd q.2).symm
  · have hw : B.readReset C wire ports = rd := hsol.readReset_eq hBwf hder hO env ports
    rcases hi with hi | hi | hi
    · rw [Plan.solution_unique hBwf hsol.1 i (.inl hi), hw]
    · rw [Plan.solution_unique hBwf hsol.1 i (.inr hi), hw]
    · obtain ⟨p, hp, rfl⟩ := List.mem_map.mp hi
      rw [hsol.derived hBwf hp, hw]

/-- Under any solution of its equations as its text reads them, on the
state the netlist's start leaves, the printed module's tick is the cycle
semantics' (`Plan.stepWith`): its expressions and registers read each
derived reset as its wire in the solution, the node's value. -/
theorem _root_.Tuna.Design.printed_step_any {D : Design} {C : Compiled D} {B : Built}
    (hB : B.Extending D C) (hBwf : B.builder.Wf) (hder : B.DerivedWires C) (hwf : D.WF)
    (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) {c : String} (hc : c ∈ D.clocks)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) {wire : Nat → Nat}
    (hsol : (plan B).SolutionAt B C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O)
      (B.start C O c resets R))) env (C.resetsAt O c resets (B.start C O c resets R)) wire) :
    (plan B).stepWith B C O c env resets R wire = (D.tick .fjfj O c env R resets).1 := by
  simp only [Plan.stepWith]
  rw [Plan.stepWithCore_eq hBwf C O c env _ _ _ hsol.1,
    hsol.readReset_eq hBwf hder (C.valueTotal hO) env (C.resetsAt O c resets (B.start C O c resets R))]
  rw [show B.readReset C _ _ = Plan.readAt B C O c env resets (B.start C O c resets R) from rfl]
  rw [hder.start_eq (C.valueTotal hO), Plan.stepCore_read hB hBwf hwf hC hO hc env resets _ _
    (Plan.readAt_eq hder hwf hO env resets _), hder.settleAll_eq (C.valueTotal hO)]
  rfl

/-- What the environment sees of the printed module's tick, under any
solution of its equations as its text reads them, is what it sees of the
cycle semantics'. -/
theorem _root_.Tuna.Design.printed_outputs_any {D : Design} {C : Compiled D} {B : Built}
    (hB : B.Extending D C) (hBwf : B.builder.Wf) (hder : B.DerivedWires C) (hwf : D.WF)
    (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) {c : String} (hc : c ∈ D.clocks)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) {wire : Nat → Nat}
    (hsol : (plan B).SolutionAt B C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O)
      (B.start C O c resets R))) env (C.resetsAt O c resets (B.start C O c resets R)) wire) :
    (plan B).outputsWith B C O c env resets R wire =
      (D.tick .fjfj O c env R resets).2.out.observe := by
  simp only [Plan.outputsWith]
  rw [Plan.outputsWithCore_eq hBwf C O c env _ _ hsol.1]
  generalize B.readReset C wire _ = rs
  rw [hder.start_eq (C.valueTotal hO), Plan.outputsCore_read hB hBwf hC hO hc
    (C.methodsApart_of_wf hwf hC hc) env _ resets]
  rfl

/-- The rules whose `fire` expressions are `1` in the printed module,
under any solution of its equations as its text reads them, are the
rules the tick fires, the others those that fail, in schedule order. -/
theorem _root_.Tuna.Design.printed_fired_any {D : Design} {C : Compiled D} {B : Built}
    (hB : B.Extending D C) (hBwf : B.builder.Wf) (hder : B.DerivedWires C)
    (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) {c : String} (hc : c ∈ D.clocks)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) {wire : Nat → Nat}
    (hsol : (plan B).SolutionAt B C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O)
      (B.start C O c resets R))) env (C.resetsAt O c resets (B.start C O c resets R)) wire) :
    (((plan B).firedWith B C O c env resets R wire).filter (·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.fired ∧
      (((plan B).firedWith B C O c env resets R wire).filter (!·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.failed.map (·.1) := by
  simp only [Plan.firedWith]
  rw [Plan.firedWithCore_eq hBwf C O c env _ _ hsol.1]
  generalize B.readReset C wire _ = rs
  rw [hder.start_eq (C.valueTotal hO)]
  exact Plan.firedCore_read hB hBwf hC hO hc env _ resets _

/-! ## The derived wires and the cycle semantics -/

/-- **The netlist's derived reset wires are their assertions, on every
clock**: for a well-formed design compiled to `C`, an oracle total on its
externs and every state `R`, the derived roots of the netlist the
emitter prints (`buildAll`) are the flat module's derived resets by name,
in order, and for each one, whatever its clock, its node on `R`, whatever
the environment and the resets it is evaluated with (it reads neither),
is at the reset's asserted level exactly when the reset's condition holds
on `R` (`DerivedReset.asserted`); and for one on a clock `c`, the reset
the circuits of a tick of `c` read for it (`Compiled.resetsAt`) is that
wire. -/
theorem _root_.Tuna.Design.netlist_derived {D : Design} {C : Compiled D} (hwf : D.WF)
    {O : Oracle} (hO : O.TotalOn D) (R : D.State O) (env : TickEnv D.iface)
    (rs : String → Bool) :
    (buildAll D C).derived.map (·.1) = C.flat.body.derived.map (·.name) ∧
      ∀ d ∈ C.flat.body.derived, ∀ i, (d.name, i) ∈ (buildAll D C).derived →
        (decide ((buildAll D C).val C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R))
            env rs i % 2 = 1) == d.polarity.assertedLevel) =
          d.asserted O (fun j => (C.flat.leaves j).toModule)
            (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) ∧
        ∀ (c : String) (resets : String → Bool), d.clock = c →
          C.resetsAt O c resets R d.name =
            (decide ((buildAll D C).val C O (cast (C.flat.state_eq_leaves O)
              (cast (C.state_eq O) R)) env rs i % 2 = 1) == d.polarity.assertedLevel) := by
  have hnd := Design.derived_nodup_of_wf hwf C
  have hder := buildAll_derivedWires D C
  refine ⟨hder.names, fun d hd i hi => ⟨hder.level hnd (C.valueTotal hO) hd hi _ env rs,
    fun c resets hc => ?_⟩⟩
  rw [Compiled.resetsAt_derived C hnd O c resets R hd hc, hder.level hnd (C.valueTotal hO) hd hi]

/-- The printed module's derived wires, whatever solution of its equations
reads its names: the expression the printer gives each derived reset's
wire (`plan`'s derived root, `Built.unfold` of its node) evaluates to the
node's value (`Plan.eval_unfold_solution`), at its reset's asserted level
exactly when the reset's condition holds, whatever its clock, and for one
on a clock `c` to the reset the circuits of a tick of `c` read for it
(`Design.netlist_derived`). -/
theorem _root_.Tuna.Design.printed_derived {D : Design} {C : Compiled D} (hwf : D.WF)
    {O : Oracle} (hO : O.TotalOn D) (R : D.State O) (env : TickEnv D.iface) (rs : String → Bool)
    {wire : Nat → Nat}
    (hsol : (plan (buildAll D C)).Solution (buildAll D C) C O
      (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env rs wire) :
    (plan (buildAll D C)).derived =
        (buildAll D C).derived.map (fun p => (p.1, (buildAll D C).unfold p.2)) ∧
      ∀ d ∈ C.flat.body.derived, ∀ i, (d.name, i) ∈ (buildAll D C).derived →
        (decide (((buildAll D C).unfold i).eval O C.flat.leaves
            (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env rs wire % 2 = 1) ==
              d.polarity.assertedLevel) =
          d.asserted O (fun j => (C.flat.leaves j).toModule)
            (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) ∧
        ∀ (c : String) (resets : String → Bool), d.clock = c →
          C.resetsAt O c resets R d.name =
            (decide (((buildAll D C).unfold i).eval O C.flat.leaves
              (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env rs wire % 2 = 1) ==
                d.polarity.assertedLevel) := by
  refine ⟨rfl, fun d hd i hmem => ?_⟩
  rw [Plan.eval_unfold_solution (buildAll_wf D C) hsol i]
  exact (Design.netlist_derived hwf hO R env rs).2 d hd i hmem

end Tuna.Verilog
