-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Opt.Schedule
public import Tuna.Proofs.KernelEquiv
public import Tuna.Proofs.Oraat

/-!
# The scheduler

What `Opt.schedule` keeps, whatever order its analysis chooses
(`Tuna.Opt.Schedule`):

- it changes the schedules only (`Opt.schedule_scheduleOnly`), so the
  kernel is the original's (`Design.denot_applyTop`), and each schedule of
  a clock port into a permutation of itself (`Opt.schedule_permutes`): the
  order is applied by a stable sort of the items by rank
  (`Opt.permuteBy_perm`), so no item is lost or repeated even if the plan
  were wrong;
- a design's problems depend on its schedules only through how often each
  item occurs in each, so an optimization that permutes the schedules
  keeps them (`Design.problems_applyTop`) and well-formedness with them
  (`Design.wf_applyTop`);
- ORAAT with externs through a schedule-only optimization
  (`Design.oraat_externs_applyTop`): every tick of the optimized flat
  design is replayed by the original's kernel.
-/

@[expose] public section

namespace Tuna

namespace Opt

/-- `permuteBy` puts the items in some order: a permutation of them. -/
theorem permuteBy_perm {α : Type} (order : List Nat) (items : List α) :
    (permuteBy order items).Perm items := by
  unfold permuteBy
  have h := (List.mergeSort_perm items.zipIdx
    (fun a b => decide (((order.zipIdx.foldl (fun r (k, pos) => r.set! k pos)
      (Array.replicate items.length items.length)).getD a.2 0) ≤
      ((order.zipIdx.foldl (fun r (k, pos) => r.set! k pos)
      (Array.replicate items.length items.length)).getD b.2 0)))).map Prod.fst
  rwa [List.zipIdx_map_fst] at h

end Opt

namespace Body.Parts

variable {S : Scope} {I : Interface}

/-- A schedule of `mapSchedules` is `f` of the parts' schedule of its
clock, or that schedule. -/
theorem mapSchedules_cases (p : Parts S I) (cs : List String)
    (f : List (SchedItem S I p.rules.length) → List (SchedItem S I p.rules.length)) (c : String) :
    p.mapSchedules cs f c = f (p.schedule c) ∨ p.mapSchedules cs f c = p.schedule c := by
  unfold mapSchedules
  split
  · rename_i items h
    left
    have hmem := List.mem_of_find?_eq_some h
    have hc := List.find?_some h
    obtain ⟨c', _, he⟩ := List.mem_map.mp hmem
    simp only [Prod.mk.injEq] at he
    obtain ⟨rfl, rfl⟩ := he
    simp only [beq_iff_eq] at hc
    rw [hc]
  · exact Or.inr rfl

/-- The schedules of `mapSchedules` with an `f` that permutes are
permutations of the parts'. -/
theorem mapSchedules_perm (p : Parts S I) (cs : List String)
    (f : List (SchedItem S I p.rules.length) → List (SchedItem S I p.rules.length))
    (hf : ∀ items, (f items).Perm items) (c : String) :
    (p.mapSchedules cs f c).Perm (p.schedule c) := by
  rcases mapSchedules_cases p cs f c with h | h
  · rw [h]; exact hf _
  · rw [h]

end Body.Parts

namespace Opt

/-- **The scheduler changes the schedules only**: what the kernel never
reads. -/
theorem schedule_scheduleOnly (kind : Nat → ChildKind) : BodyOpt.ScheduleOnly (schedule kind) :=
  fun _ => ⟨_, rfl⟩

/-- **The scheduler permutes every schedule.** -/
theorem schedule_permutes (kind : Nat → ChildKind) : BodyOpt.Permutes (schedule kind) := fun p =>
  ⟨_, rfl, Body.Parts.mapSchedules_perm p _ _ fun items => permuteBy_perm _ items⟩

end Opt

/-! ## Well-formedness -/

/-- A module tree's problems do not depend on the design they are
reported for. -/
theorem Module.problems_design (D D' : Design) :
    ∀ {I : Interface} (path : List String) (M : Module I), M.problems D path = M.problems D' path
  | _, _, .reg _ => rfl
  | _, _, .mem _ => rfl
  | _, _, .rst _ _ => rfl
  | _, _, .extern _ _ _ => rfl
  | _, path, @Module.node S body children => by
    simp only [Module.problems]
    congr 1
    congr 1
    funext j
    exact Module.problems_design D D' _ (children j)

/-- The problems of the schedule of a clock of a node whose schedules are
permutations of another's are the other's: they count the items. -/
theorem Problems.schedule_perm {S : Scope} (path : List String) (b : Body S)
    (children : (j : Fin S.length) → Module S[j].2)
    (sch : String → List (SchedItem S b.iface b.rules.length))
    (hp : ∀ c, (sch c).Perm (b.schedule c)) (c : String) :
    Problems.schedule path { b with schedule := sch } children c =
      Problems.schedule path b children c := by
  -- The decidability instances of the conditions mention the counts: equal
  -- as subsingletons, which `congr` sees. The predicates counted match on
  -- an item with the body as a parameter: equal item by item.
  simp only [Problems.schedule, (hp c).countP_eq]
  congr
  all_goals
    funext i
    congr
    all_goals funext x; cases x <;> rfl

/-- The problems of a node whose schedules are permutations of another's
are the other's. -/
theorem Module.problems_node_perm (D : Design) {S : Scope} (path : List String) (b : Body S)
    (children : (j : Fin S.length) → Module S[j].2)
    (sch : String → List (SchedItem S b.iface b.rules.length))
    (hp : ∀ c, (sch c).Perm (b.schedule c)) :
    (Module.node { b with schedule := sch } children).problems D path =
      (Module.node b children).problems D path := by
  simp only [Module.problems]
  congr 2
  exact congrArg (b.iface.clocks.eraseDups.flatMap ·)
    (funext (Problems.schedule_perm path b children sch hp))

/-- **An optimization that permutes the schedules keeps a design's
problems**: they read a schedule only through how often each rule, each
instance and each method occurs in it. -/
theorem Design.problems_applyTop (o : BodyOpt) (ho : o.Permutes) (D : Design) :
    (D.applyTop o).problems = D.problems := by
  obtain ⟨name, I, top⟩ := D
  cases top with
  | node b cs =>
    obtain ⟨sch, h, hp⟩ := ho b.parts
    show Design.problems ⟨name, b.iface, .node (Body.ofParts b.iface (o b.parts)) cs⟩ = _
    generalize o b.parts = q at h
    subst h
    have hm : Module.problems ⟨name, b.iface, .node b cs⟩ []
        (.node (Body.ofParts b.iface { b.parts with schedule := sch }) cs) =
          Module.problems ⟨name, b.iface, .node b cs⟩ [] (.node b cs) :=
      Module.problems_node_perm _ [] b cs sch hp
    unfold Design.problems
    rw [Module.problems_design _ ⟨name, b.iface, .node b cs⟩]
    -- `congr` closes the problems of the node by `hm`, and the rest, which
    -- read no schedule, by `rfl`.
    congr 1
  | _ => rfl

/-- **An optimization that permutes the schedules keeps well-formedness.** -/
theorem Design.wf_applyTop (o : BodyOpt) (ho : o.Permutes) (D : Design) :
    (D.applyTop o).WF ↔ D.WF := by
  simp only [Design.WF, Design.problems_applyTop o ho D]

/-! ## ORAAT with externs -/

/-- **ORAAT with externs through an optimization of the schedule**
(`Design.oraat_externs`, `Design.replays_schedule`): every tick of a
node-shaped design whose top body's schedule an optimization changed, under
`oraat_externs`'s hypotheses for the optimized design (flat with externs,
well formed, the rule names distinct, the externs call-driven, a declared
clock), is replayed by the original's kernel, from the state the tick
starts in to the state it commits, in either mode. -/
theorem Design.oraat_externs_applyTop (o : BodyOpt) (ho : o.ScheduleOnly) (mode : Mode)
    (O : Oracle) {S : Scope} {I : Interface} (name : String)
    (p : Body.Parts S I) (cs : (j : Fin S.length) → Module S[j].2)
    (hflat : (Design.applyTop o ⟨name, I, .node (Body.ofParts I p) cs⟩).top.flatExt)
    (hwf : (Design.applyTop o ⟨name, I, .node (Body.ofParts I p) cs⟩).WF)
    (hnames : ((Design.applyTop o ⟨name, I, .node (Body.ofParts I p) cs⟩).rules.map
      (·.2.1)).Nodup)
    (hO : O.CallDrivenOn (Design.applyTop o ⟨name, I, .node (Body.ofParts I p) cs⟩))
    {c : String} (hc : c ∈ I.clocks) {rs : String → Bool} (env : TickEnv I)
    (R : (j : Fin S.length) → (cs j).State O) :
    Replays mode O ⟨name, I, .node (Body.ofParts I p) cs⟩
      ((Design.applyTop o ⟨name, I, .node (Body.ofParts I p) cs⟩).tickSteps
        mode O c env R rs)
      R ((Design.applyTop o ⟨name, I, .node (Body.ofParts I p) cs⟩).tick
        mode O c env R rs).1 :=
  replays_schedule name (Body.ofParts I p).parts cs (q := o (Body.ofParts I p).parts)
    (ho (Body.ofParts I p).parts)
    (Design.oraat_externs mode O
      (Design.applyTop o ⟨name, I, .node (Body.ofParts I p) cs⟩) hflat hwf hnames hO hc
      env R)

end Tuna
