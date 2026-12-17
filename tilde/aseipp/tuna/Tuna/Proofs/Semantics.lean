-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Kernel
public import Tuna.Semantics.Force
public import Tuna.Proofs.IR

/-!
# Lemmas of the semantics

What the proofs use about states, the kernel and the cycle semantics
(`Tuna.Semantics.State`, `Tuna.Semantics.Kernel`, `Tuna.Semantics.Cycle`),
which no definition needs.
-/

@[expose] public section

namespace Tuna

/-! ## Lemmas of `Tuna.Semantics.State` -/

/-! ### Denotations -/

namespace Denot

variable {I : Interface}

@[simp] theorem toOn_toDenot (d : Denot I) : d.toOn.toDenot = d := rfl

@[simp] theorem On.toDenot_State {σ : Type} (d : Denot.On I σ) : d.toDenot.State = σ := rfl

end Denot

/-! ### Memories -/

@[simp] theorem Mem.update_same {m : Mem} (s : m.Contents) (a : BitVec m.addr)
    (d : BitVec m.data) : Mem.update s a d a = d := by
  simp [Mem.update]

theorem Mem.update_ne {m : Mem} (s : m.Contents) {a a' : BitVec m.addr} (d : BitVec m.data)
    (h : a' ≠ a) : Mem.update s a d a' = s a' := by
  simp [Mem.update, h]

/-- Writing `a ++ d` writes `d` at `a`. -/
@[simp] theorem Mem.write_append {m : Mem} (s : m.Contents) (a : BitVec m.addr)
    (d : BitVec m.data) : Mem.write s (a ++ d) = Mem.update s a d := by
  simp [Mem.write]

/-! ### States of module trees -/

@[simp] theorem updateAt_same {n : Nat} {β : Fin n → Sort _} (f : (k : Fin n) → β k)
    (j : Fin n) (v : β j) : updateAt f j v j = v := by
  simp [updateAt]

theorem updateAt_ne {n : Nat} {β : Fin n → Sort _} (f : (k : Fin n) → β k) {j k : Fin n}
    (v : β j) (h : k ≠ j) : updateAt f j v k = f k := by
  simp [updateAt, h]

/-! ## Lemmas of `Tuna.Semantics.Kernel` -/

namespace Module

variable {mode : Mode} {O : Oracle} {I : Interface}

theorem denot_State (M : Module I) : (M.denot mode O).State = M.State O := rfl

@[simp] theorem denot_reg (r : Reg) : (reg r).denot mode O = r.denot := rfl

@[simp] theorem denot_mem (m : Mem) : (mem m).denot mode O = m.denot := rfl

@[simp] theorem denot_extern (name : String) (I : Interface) (args : ExternArgs) :
    (extern name I args).denot mode O = O.denot name I args := rfl

@[simp] theorem denot_node {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) :
    (node body children).denot mode O = body.denot mode fun j => (children j).denot mode O :=
  rfl

/-- The kernel starts where `Module.init` says. -/
theorem denot_init (M : Module I) : (M.denot mode O).init = M.init O := by
  induction M with
  | reg r => rfl
  | mem m => rfl
  | extern name I args => rfl
  | node body children ih => exact funext ih

/-- The kernel's denotation presents a reset to every leaf: its `reset` is
`Module.reset` for the clocks `cs` when every extern of the tree has a
method on one of `cs`, and for every `cs` when the tree has no extern. A
design does not reset through it but with `Design.reset`, which presents
a reset only to the externs with a method on one of the clocks the design
declares it on. -/
theorem denot_reset (M : Module I) (cs : List String)
    (h : ∀ x ∈ M.externs, cs.any x.2.2.1.hasClock = true) :
    (M.denot mode O).reset = M.reset O cs := by
  induction M with
  | reg r => rfl
  | mem m => rfl
  | extern name J args =>
    have hc : cs.any J.hasClock = true := h ([], name, J, args) (List.mem_singleton_self _)
    funext rs s
    have e : (extern name J args).reset O cs rs s = (O.denot name J args).reset rs s := by
      simp only [Module.reset, hc, ↓reduceIte]
      rfl
    exact e.symm
  | @node S body children ih =>
    funext rs s
    refine funext fun j => congrFun (congrFun (ih j fun x hx => ?_) rs) (s j)
    have hm : (S[j].1 :: x.1, x.2) ∈ (node body children).externs := by
      simp only [Module.externs, List.mem_flatMap, List.mem_map]
      exact ⟨j, List.mem_finRange j, x, hx, rfl⟩
    exact h (S[j].1 :: x.1, x.2) hm

/-- The kernel prints states as `Module.format` does. -/
theorem denot_format (M : Module I) : (M.denot mode O).format = M.format O := by
  induction M with
  | reg r => rfl
  | mem m => rfl
  | extern name I args => rfl
  | node body children ih =>
    funext s
    show formatRecord _ = formatRecord _
    congr 1
    exact List.map_congr_left fun j _ => congrArg (Prod.mk _) (congrFun (ih j) (s j))

end Module

/-! ## Lemmas of `Tuna.Semantics.Cycle` -/

/-! ### Register logs -/

namespace RegLog

variable {τ : Ty}

@[simp] theorem append_empty (l : RegLog τ) : l.append empty = l := by
  cases l; simp [append, empty]

@[simp] theorem empty_append (l : RegLog τ) : empty.append l = l := by
  cases l; simp [append, empty]

theorem append_assoc (a b c : RegLog τ) : (a.append b).append c = a.append (b.append c) := by
  cases a; cases b; cases c; simp [append, Bool.or_assoc, Option.or_assoc]

end RegLog

/-! ### Memory logs -/

namespace MemLog

variable {m : Mem}

@[simp] theorem append_empty (l : MemLog m) : l.append empty = l := by
  cases l; simp [append, empty]

@[simp] theorem empty_append (l : MemLog m) : empty.append l = l := by
  cases l; simp [append, empty]

theorem append_assoc (a b c : MemLog m) : (a.append b).append c = a.append (b.append c) := by
  cases a; cases b; cases c; simp [append, Bool.or_assoc, Option.or_assoc]

/-- A cycle that wrote nothing leaves the contents as they were. -/
@[simp] theorem apply_empty (R : m.Contents) : (empty : MemLog m).apply R = R := rfl

end MemLog

/-! ### Extern logs -/

namespace ExternLog

variable {I : Interface}

@[simp] theorem append_empty (l : ExternLog I) : l.append empty = l := by
  cases l; simp [append, empty]

@[simp] theorem empty_append (l : ExternLog I) : empty.append l = l := by
  cases l; simp [append, empty]

theorem append_assoc (a b c : ExternLog I) : (a.append b).append c = a.append (b.append c) := by
  cases a; cases b; cases c; simp [append, Bool.or_assoc, Option.or_assoc]

theorem anyAction_eq_false (l : ExternLog I) : l.anyAction = false ↔ ∀ k, l.wr k = none := by
  simp [anyAction]

theorem actionFrom_eq_none (l : ExternLog I) (m : Fin I.actions.length) :
    l.actionFrom m = none ↔ ∀ k, m ≤ k → l.wr k = none := by
  simp [actionFrom]

end ExternLog

/-! ### Module logs -/

namespace Module

theorem Log.append_empty : {I : Interface} → (M : Module I) → (l : M.Log) →
    l.append (Log.empty M) = l
  | _, reg _, l => RegLog.append_empty l
  | _, mem _, l => MemLog.append_empty l
  | _, extern _ _ _, l => ExternLog.append_empty l
  | _, node _ children, l => funext fun j => Log.append_empty (children j) (l j)

theorem Log.empty_append : {I : Interface} → (M : Module I) → (l : M.Log) →
    (Log.empty M).append l = l
  | _, reg _, l => RegLog.empty_append l
  | _, mem _, l => MemLog.empty_append l
  | _, extern _ _ _, l => ExternLog.empty_append l
  | _, node _ children, l => funext fun j => Log.empty_append (children j) (l j)

theorem Log.append_assoc : {I : Interface} → (M : Module I) → (a b c : M.Log) →
    (a.append b).append c = a.append (b.append c)
  | _, reg _, a, b, c => RegLog.append_assoc a b c
  | _, mem _, a, b, c => MemLog.append_assoc a b c
  | _, extern _ _ _, a, b, c => ExternLog.append_assoc a b c
  | _, node _ children, a, b, c => funext fun j => Log.append_assoc (children j) (a j) (b j) (c j)

end Module

/-! ### Schedules -/

namespace Module

/-- A register no rule touched keeps its value when no reset is asserted,
whatever the clock. -/
theorem commitReg_empty (r : Reg) (c : String) (R : r.ty.denote) :
    commitReg r c (fun _ => false) RegLog.empty R = R := by
  unfold commitReg
  split
  · split <;> rfl
  · rfl

/-- A memory no rule wrote keeps its contents, whatever the clock. -/
theorem commitMem_empty (m : Mem) (c : String) (R : m.Contents) :
    commitMem m c MemLog.empty R = R := by
  unfold commitMem
  split <;> rfl

/-- The resets a tick presents to an extern are the asserted resets of the
tick's clock among those declared on the clocks of the extern's methods. -/
theorem externResets_eq (I : Interface) (rdecls : List ResetDecl) (c : String)
    (resets : String → Bool) :
    externResets I rdecls c resets =
      sampledResets (rdecls.filter fun d => I.hasClock d.clock) c resets := by
  unfold externResets sampledResets
  rw [List.filter_filter]
  split
  · rename_i h
    congr 1
    apply List.filter_congr
    intro d _
    by_cases hc : d.clock = c
    · subst hc; simp [h]
    · simp [hc]
  · rename_i h
    symm
    apply List.map_eq_nil_iff.mpr
    apply List.filter_eq_nil_iff.mpr
    intro d _
    by_cases hc : d.clock = c
    · subst hc; simp [h]
    · simp [hc]

/-- Committing a memory's empty log leaves its contents as they were, for
every clock and whatever resets are asserted. -/
theorem commit_mem_empty (O : Oracle) (c : String) (rdecls : List ResetDecl)
    (resets : String → Bool) (m : Mem) (R : (mem m).State O) :
    (mem m).commit O c rdecls resets R (Log.empty (mem m)) = R :=
  commitMem_empty m c R

end Module

end Tuna
