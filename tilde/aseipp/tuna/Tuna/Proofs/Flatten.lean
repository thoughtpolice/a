-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.FlattenCycle
public import Tuna.Proofs.FlattenKernel
public import Tuna.Circuit.Compile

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
  firing a rule, calling a method, resetting and setting a reset's level
  commute with `Design.flatState`, up to why something failed (`Agree`).
  A reset's level is a leaf of the flattening at its place
  (`Module.flatten_level`).

The proofs are in `Tuna.Proofs.FlattenCycle` and
`Tuna.Proofs.FlattenKernel`. And what the circuit compiler takes:
`Design.flatten_compile`, a design whose top module is a node compiles
after flattening, and `Design.applyTop_compile`, an optimization of the
top's body keeps a design compilable, and not compilable.
-/

@[expose] public section

namespace Tuna

/-- The schedule and the commit of a tick of the flattened design
(`Design.tickCore`) from the flattened state are those of the design:
the flattened state and log, the same rules fired and failed, the same
results to the environment, up to why something failed. -/
theorem Design.flatten_tickCore (D : Design) (O : Oracle) (c : String) (env : TickEnv D.iface)
    (R : D.State O) (resets : String → Bool) (hap : D.top.DerivedApart) :
    (D.flatten.tickCore .fjfj O c env (D.flatState O R) resets).1 =
        D.flatState O (D.tickCore .fjfj O c env R resets).1 ∧
      (D.flatten.tickCore .fjfj O c env (D.flatState O R) resets).2.log =
        D.flatLog (D.tickCore .fjfj O c env R resets).2.log ∧
      (D.flatten.tickCore .fjfj O c env (D.flatState O R) resets).2.fired.fired =
        (D.tickCore .fjfj O c env R resets).2.fired.fired ∧
      (D.flatten.tickCore .fjfj O c env (D.flatState O R) resets).2.fired.failed.map Prod.fst =
        (D.tickCore .fjfj O c env R resets).2.fired.failed.map Prod.fst ∧
      (D.flatten.tickCore .fjfj O c env (D.flatState O R) resets).2.out.forget =
        (D.tickCore .fjfj O c env R resets).2.out.forget := by
  obtain ⟨h1, h2, h3, h4⟩ := D.top.flatten_tick O c env R (· == c) (D.sampledPred c resets)
    hap
  simp only [Design.tickCore, Design.flatten, Design.flatState, Design.flatLog]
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

/-- Setting the level of a reset in the flattening is setting it in the
design (`Module.flatten_level`). -/
theorem Design.flatten_level (D : Design) (O : Oracle) (rs : String) (b : Bool) (s : D.State O)
    (hap : D.top.DerivedApart) :
    D.flatten.level O rs b (D.flatState O s) = D.flatState O (D.level O rs b s) :=
  D.top.flatten_level O (· == rs) b s hap

/-- Setting levels one after the other in the flattening is setting them
in the design. -/
theorem Design.flatten_setLevels (D : Design) (O : Oracle) (ls : List (String × Bool))
    (s : D.State O) (hap : D.top.DerivedApart) :
    D.flatten.setLevels O ls (D.flatState O s) = D.flatState O (D.setLevels O ls s) := by
  induction ls generalizing s with
  | nil => rfl
  | cons l ls ih =>
    show D.flatten.setLevels O ls (D.flatten.level O l.1 l.2 (D.flatState O s)) = _
    rw [D.flatten_level O l.1 l.2 s hap]
    exact ih _

/-- A settle of the flattening is the design's (`Module.flatten_settle`). -/
theorem Design.flatten_settle (D : Design) (O : Oracle) (s : D.State O) (hap : D.top.DerivedApart) :
    D.flatten.settle O (D.flatState O s) = D.flatState O (D.settle O s) :=
  D.top.flatten_settle O s s hap

namespace Module

/-- No leaf of a tree has derived resets: its registers, memories, externs
and levels have none, and a token's body has none. -/
theorem leaves_derived {I : Interface} (M : Module I) : ∀ x ∈ M.leaves, x.2.derived = [] := by
  induction M with
  | node body children ih =>
    simp only [leaves, List.mem_append, List.mem_flatMap, List.mem_finRange, true_and,
      List.mem_singleton]
    rintro x (⟨j, hx⟩ | rfl)
    · exact ih j x hx
    · rfl
  | _ => simp only [leaves, List.mem_singleton, forall_eq]; rfl

/-- What holds of the leaves of a node's children holds of the children of
its flattening. -/
theorem flatChildren_of_leaves {S : Scope} (children : (j : Fin S.length) → Module S[j].2)
    (P : SomeModule → Prop) (h : ∀ j, ∀ x ∈ (children j).leaves, P x)
    (k : Fin (flatScope children).length) : P ⟨_, flatChildren children k⟩ := by
  have hmem : ((flatLeaves children)[k.val]'(by simpa [leafScope] using k.isLt)).2 ∈
      (List.finRange S.length).flatMap fun j => (children j).leaves := by
    rw [← flatLeaves_snd]; exact List.mem_map_of_mem (List.getElem_mem _)
  obtain ⟨j, -, hj⟩ := List.mem_flatMap.mp hmem
  rw [show (⟨_, flatChildren children k⟩ : SomeModule) = _ from
    leafChildren_get (flatLeaves children) k]
  exact h j _ hj

/-- The children of a flattened node, the tree's leaves, have no derived
resets: the flattening's are all at its top. -/
theorem flatChildren_derived {S : Scope} (children : (j : Fin S.length) → Module S[j].2)
    (k : Fin (flatScope children).length) : (flatChildren children k).derived = [] :=
  flatChildren_of_leaves children (fun x => x.2.derived = [])
    (fun j => leaves_derived (children j)) k

/-- The kinds of a tree's derived resets hoisted by the flattening
(`Module.flatDerived`) are the tree's, in its order. -/
theorem flatDerived_kinds (T : Scope) {I : Interface} (M : Module I) :
    ∀ (path : List String) (o : Nat) (σ : Binding),
      (M.flatDerived T path o σ).map (·.kind) = M.derived.map (·.2.2.2) := by
  induction M with
  | @node S body children ih =>
    intro path o σ
    simp only [Module.flatDerived, Module.derived, List.map_append, List.map_map, List.map_flatMap]
    -- the node's own keep their kinds by `hoist`'s definition; its
    -- children's by induction
    congr 2
    funext j
    rw [ih j]
    simp [Function.comp_def]
  | _ => intros; rfl

/-- A tree's flattening has the tree's derived resets, of the same kinds in
the same order, all at its top. -/
theorem flatten_derived_kinds {I : Interface} (M : Module I) :
    M.flatten.derived.map (·.2.2.2) = M.derived.map (·.2.2.2) := by
  cases M with
  | @node S body children =>
    have h1 : (Module.node (flatBody body children) (flatChildren children)).derived =
        (flatBody body children).derived.map fun d => ([], d.name, d.clock, d.kind) := by
      simp only [Module.derived]
      rw [List.flatMap_eq_nil_iff.mpr fun j _ => by rw [flatChildren_derived]; rfl,
        List.append_nil]
    show (Module.node (flatBody body children) (flatChildren children)).derived.map _ = _
    rw [h1, List.map_map]
    exact (flatDerived_kinds (flatScope children) (.node body children) [] 0 .id)
  | _ => rfl

end Module

/-- A flattening settles in as many passes as the design: it has the
design's derived resets, of the same kinds (`Module.flatten_derived_kinds`). -/
theorem Design.flatten_settlePasses (D : Design) : D.flatten.settlePasses = D.settlePasses := by
  simp only [Design.settlePasses]
  rw [show D.flatten.derived.map (·.2.2.2) = D.derived.map (·.2.2.2) from
    D.top.flatten_derived_kinds]

/-- The design settled, flattened, is its flattening settled: a pass at a
time (`Design.flatten_settle`), as many in both
(`Design.flatten_settlePasses`). -/
theorem Design.flatten_settleAll (D : Design) (O : Oracle) (s : D.State O)
    (hap : D.top.DerivedApart) :
    D.flatten.settleAll O (D.flatState O s) = D.flatState O (D.settleAll O s) := by
  unfold Design.settleAll
  rw [D.flatten_settlePasses]
  generalize D.settlePasses = n
  induction n with
  | zero => rfl
  | succ n ih =>
    show D.flatten.settle O (Nat.iterate (D.flatten.settle O) n (D.flatState O s)) =
      D.flatState O (D.settle O (Nat.iterate (D.settle O) n s))
    rw [ih, D.flatten_settle O _ hap]

/-- A reset of the flattening, of the reset ports `rs` and the derived
resets named `ds`, is the design's (`Module.flatten_reset`). -/
theorem Design.flatten_reset (D : Design) (O : Oracle) (rs ds : String → Bool) (s : D.State O)
    (hap : D.top.DerivedApart) :
    D.flatten.reset O rs (D.flatState O s) ds = D.flatState O (D.reset O rs s ds) :=
  D.top.flatten_reset O rs ds s hap

/-- **Flatten, cycle semantics.** A tick of the flattened design from the
flattened state is the tick of the design: it ends in the flattened state
and log, fires the same rules and fails the same rules, and gives the
environment the same results; only why something failed may differ. The
flattening has the design's resets, so a tick sets the same levels, which
commute with `Design.flatState` (`flatten_setLevels`), and settles in as
many passes (`flatten_settleAll`), around its schedule and commit
(`flatten_tickCore`). -/
theorem Design.flatten_tick (D : Design) (O : Oracle) (c : String) (env : TickEnv D.iface)
    (R : D.State O) (resets : String → Bool) (hap : D.top.DerivedApart) :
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
  have hpre := D.flatten_setLevels O (D.sampledLevels c resets) R hap
  have hsettle := D.flatten_settleAll O (D.setLevels O (D.sampledLevels c resets) R) hap
  obtain ⟨h1, h2, h3, h4, h5⟩ :=
    D.flatten_tickCore O c env (D.settleAll O (D.setLevels O (D.sampledLevels c resets) R)) resets hap
  have hs : D.flatten.sampledLevels c resets = D.sampledLevels c resets := rfl
  have hr : D.flatten.raisedLevels c resets = D.raisedLevels c resets := rfl
  simp only [Design.tick, hs, hr, hpre, hsettle]
  refine ⟨?_, h2, h3, h4, h5⟩
  rw [h1, D.flatten_setLevels O _ _ hap]
  exact D.flatten_settleAll O _ hap

/-- Firing a rule of the flattening from a flattened state agrees with
firing it in the design (`Design.flatten_denot`'s third part), assuming
that the design's own externs have no rules: for every oracle when the
design has no externs. -/
theorem Design.flatten_fire (D : Design) (O : Oracle)
    (hO : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = []) (name : String)
    (s : D.State O) :
    Agree (fun s₁ s₂ => s₁ = D.flatState O s₂) (D.flatten.fire .fjfj O name (D.flatState O s))
      (D.fire .fjfj O name s) := by
  simp only [Design.fire]
  rcases Forall₂.lookup (δ := D.top.flatten.State O → Except Failure (D.top.flatten.State O))
      (ε := D.top.State O → Except Failure (D.top.State O))
      (R := fun x y => ∀ s, Agree (fun s₁ s₂ => s₁ = D.top.flatState O s₂)
      (x (D.top.flatState O s)) (y s)) (D.top.flatten_denot_rules_of hO) name with
    ⟨h1, h2⟩ | ⟨x, y, h1, h2, h3⟩
  · rw [show (D.flatten.denot .fjfj O).rules.lookup name = none from h1,
      show (D.denot .fjfj O).rules.lookup name = none from h2]; trivial
  · rw [show (D.flatten.denot .fjfj O).rules.lookup name = some x from h1,
      show (D.denot .fjfj O).rules.lookup name = some y from h2]; exact h3 s

/-- **Flatten, kernel.** The flattened design starts in the flattened
initial state; it has the same rules, by name and in order; firing a rule,
reading an output and driving an input from a flattened state agree with
the design's, up to why something failed, and end in the flattened state;
so do resets and setting the level of a reset. The design's externs are
assumed to have no rules of their own under the oracle (`Oracle.empty` and `Denot.ofFunction` have none),
which the flattening would otherwise list last. -/
theorem Design.flatten_denot (D : Design) (O : Oracle)
    (hO : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = [])
    (hap : D.top.DerivedApart) :
    (D.flatten.denot .fjfj O).init = D.flatState O (D.denot .fjfj O).init ∧
      (D.flatten.denot .fjfj O).rules.map Prod.fst = (D.denot .fjfj O).rules.map Prod.fst ∧
      (∀ name s, Agree (fun s₁ s₂ => s₁ = D.flatState O s₂)
        (D.flatten.fire .fjfj O name (D.flatState O s)) (D.fire .fjfj O name s)) ∧
      (∀ m arg s, Agree Eq (D.flatten.callValue .fjfj O m arg (D.flatState O s))
        (D.callValue .fjfj O m arg s)) ∧
      (∀ m arg s, Agree (fun s₁ s₂ => s₁ = D.flatState O s₂)
        (D.flatten.callAction .fjfj O m arg (D.flatState O s)) (D.callAction .fjfj O m arg s)) ∧
      (∀ rs ds s, D.flatten.reset O rs (D.flatState O s) ds = D.flatState O (D.reset O rs s ds)) ∧
      (∀ rs b s, D.flatten.level O rs b (D.flatState O s) = D.flatState O (D.level O rs b s)) ∧
      ∀ s, D.flatten.settle O (D.flatState O s) = D.flatState O (D.settle O s) := by
  refine ⟨D.top.flatten_denot_init O,
    (D.top.flatten_denot_rules_of hO).map_fst fun _ _ h => h.1,
    fun name s => D.flatten_fire O hO name s,
    fun m arg s => D.top.flatten_denot_value O m s arg,
    fun m arg s => D.top.flatten_denot_action O m s arg,
    fun rs ds s => D.flatten_reset O rs ds s hap,
    fun rs b s => D.flatten_level O rs b s hap,
    fun s => D.flatten_settle O s hap⟩

/-- A design compiles under any flags exactly when its top module is flat
(`toFlat?`). -/
theorem Design.compileWith_isSome (f : Flags) (D : Design) :
    (D.compileWith f).isSome = D.toFlat?.isSome := by
  unfold Design.compileWith
  split <;> simp_all

/-- A design compiles exactly when its top module is flat (`toFlat?`). -/
theorem Design.compile_isSome (D : Design) : D.compile.isSome = D.toFlat?.isSome :=
  D.compileWith_isSome .optimized

/-- **Every flattening compiles.** A design whose top module is a node
compiles after flattening (`Module.flatten_toFlat?`); one whose top is a
register, a memory, an extern or a reset level does not, flattened or not. -/
theorem Design.flatten_compile (D : Design) :
    D.flatten.compile.isSome =
      match D.iface, D.top with | _, .node _ _ => true | _, _ => false := by
  rw [compile_isSome]
  obtain ⟨_, _, top⟩ := D
  exact top.flatten_toFlat?

/-- **Optimizing keeps a design compilable.** An optimization of the top
module's body (`Design.applyTop`) leaves the children, all that
`toFlat?` looks at, so the design compiles after it exactly when it did
before (`Module.applyTop_toFlat?`). -/
theorem Design.applyTop_compile (o : BodyOpt) (D : Design) :
    (D.applyTop o).compile.isSome = D.compile.isSome := by
  rw [compile_isSome, compile_isSome]
  exact D.top.applyTop_toFlat? o

end Tuna
