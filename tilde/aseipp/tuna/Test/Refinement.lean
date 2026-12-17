-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.Refinement
public import Tuna.Examples
-- Lets `#guard` run the specification while this module elaborates.
meta import Tuna.Proofs.Refinement
meta import Tuna.Examples

/-!
# Refinement

Fjfj §6.1 in Tuna: the one-element FIFO `fifo1`, two registers, refines a
specification written directly as a `Denot`, a queue as a list (Theorem
6.1, with Fjfj's relation). Then the congruence (Theorem 6.2) puts the
specification in the place of the FIFO in `fifoPipe`, as a denotation and
as an extern the oracle gives that denotation.
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples

-- Outcomes are compared as values.
deriving instance BEq for Except

namespace QueueSpec

/-! ## The specification -/

/-- A queue of bytes holding at most `n` of them, as a list, with `fifo1`'s
interface: `first` is the head, `canEnq` whether there is room, `canDeq`
whether it holds anything, `deq` drops the head and `enq` appends. Only the
capacity is bounded, and only `canEnq` observes it: a queue that refines
this one must report room exactly when the list has it. It has no rules:
everything happens in its methods. -/
def queueSpec (n : Nat) : Denot fifo1.iface where
  State := List (BitVec 8)
  init := []
  rules := []
  value
    | ⟨0, _⟩, l, _ =>
      match l with
      | x :: _ => .ok x
      | [] => .error .abort
    | ⟨1, _⟩, l, _ => .ok (if l.length < n then 1#1 else 0#1)
    | ⟨2, _⟩, l, _ => .ok (if l.isEmpty then 0#1 else 1#1)
    | ⟨_ + 3, h⟩, _, _ => absurd h (by simp [fifo1.iface])
  action
    | ⟨0, _⟩, l, _ =>
      match l with
      | _ :: rest => .ok rest
      | [] => .error .abort
    | ⟨1, _⟩, l, v => if l.length < n then .ok (l.concat v) else .error .abort
    | ⟨_ + 2, h⟩, _, _ => absurd h (by simp [fifo1.iface])
  reset _ l := l
  tick _ l := l
  format l := repr l

/-- `first`. -/
def first : Fin fifo1.iface.values.length := ⟨0, by decide⟩

/-- `enq`. -/
def enq : Fin fifo1.iface.actions.length := ⟨1, by decide⟩

/-- `deq`. -/
def deq : Fin fifo1.iface.actions.length := ⟨0, by decide⟩

/-- Enqueues `xs` one after the other in the queue of capacity `n`, from
empty: the list, or the failure of the first that does not fit. -/
def enqAll (n : Nat) (xs : List (BitVec 8)) : Except Failure (List (BitVec 8)) :=
  xs.foldlM (fun l x => (queueSpec n).action enq l x) []

/-- Dequeues from `l` in the queue of capacity 2. -/
def deqFrom (l : List (BitVec 8)) : Except Failure (List (BitVec 8)) :=
  (queueSpec 2).action deq l 0

-- The specification enqueues up to its capacity, then refuses, and
-- dequeues from the front.
#guard enqAll 2 [1, 2] == .ok [1, 2]
#guard enqAll 2 [1, 2, 3] == .error .abort
#guard (((queueSpec 2).value first [7, 8] 0 : Except Failure (BitVec 8)) == .ok 7)
#guard deqFrom [7, 8] == .ok [8]
#guard deqFrom [] == .error .abort

/-! ## `fifo1` refines the specification of capacity 1 -/

/-- `valid` of `fifo1`. -/
def validIdx : Fin fifo1.scope.length := ⟨0, by decide⟩

/-- `data` of `fifo1`. -/
def dataIdx : Fin fifo1.scope.length := ⟨1, by decide⟩

/-- The state of `fifo1` with `valid` and `data` given. -/
def mk {O : Oracle} (v : BitVec 1) (d : BitVec 8) : fifo1.module.State O :=
  updateAt (updateAt (fifo1.module.init O) validIdx v) dataIdx d

/-- Every state of `fifo1` is `mk` of its two registers. -/
theorem eta {O : Oracle} (s : fifo1.module.State O) : s = mk (s validIdx) (s dataIdx) := by
  funext j
  rcases j with ⟨_ | _ | k, hk⟩
  · rfl
  · rfl
  · exfalso; simp [fifo1.scope] at hk <;> omega

/-- `mk`'s `valid`, at any proof of its position. `canEnq` returns the
complement of `valid`, which `rfl` computes on a literal only (`Nat.xor`
is not exposed, so it cannot be unfolded): the read is rewritten first. -/
theorem mk_valid {O : Oracle} (v : BitVec 1) (d : BitVec 8) (p : 0 < fifo1.scope.length) :
    (mk (O := O) v d) ⟨0, p⟩ = v := rfl

/-- Fjfj's relation for its §6.1 queue: an empty FIFO is the empty list,
a full one the list of its element. -/
def Rel {O : Oracle} (s : fifo1.module.State O) (l : List (BitVec 8)) : Prop :=
  (s validIdx = 0#1 ∧ l = []) ∨ (s validIdx = 1#1 ∧ l = [s dataIdx])

/-- `fifo1` resets to itself: its registers have no reset. -/
theorem reset_self (mode : Mode) (O : Oracle) (rs : String)
    (s : (fifo1.module.denot mode O).State) : (fifo1.module.denot mode O).reset rs s = s := by
  funext j
  rcases j with ⟨_ | _ | k, hk⟩
  · rfl
  · rfl
  · exfalso; simp [fifo1.scope] at hk <;> omega

/-- **Fjfj Theorem 6.1**: the one-element FIFO refines the list queue of
capacity 1, in either mode and under any oracle. Every case is a
computation once the state is `mk 0#1 d` or `mk 1#1 d`. -/
theorem fifo1_refines (mode : Mode) (O : Oracle) :
    (fifo1.module.denot mode O).Refines (queueSpec 1) := by
  refine ⟨Rel, ⟨.inl ⟨rfl, rfl⟩, ?_, ?_, ?_, ?_⟩⟩
  · intro s l m arg v hφ hv
    rw [eta s] at hv
    rcases hφ with ⟨h0, rfl⟩ | ⟨h1, rfl⟩
    · rw [h0] at hv
      rcases m with ⟨_ | _ | _ | k, hk⟩
      · cases mode <;> cases hv
      · cases mode <;> (cases hv; erw [mk_valid]; rfl)
      · cases mode <;> (cases hv; rfl)
      · exfalso; simp [fifo1.iface] at hk <;> omega
    · rw [h1] at hv
      rcases m with ⟨_ | _ | _ | k, hk⟩
      · cases mode <;> (cases hv; rfl)
      · cases mode <;> (cases hv; erw [mk_valid]; rfl)
      · cases mode <;> (cases hv; rfl)
      · exfalso; simp [fifo1.iface] at hk <;> omega
  · intro s l name f s' _ hm _
    have : (fifo1.module.denot mode O).rules = [] := rfl
    rw [this] at hm
    cases hm
  · intro s l m arg s' hφ ha
    rw [eta s] at ha
    rcases hφ with ⟨h0, rfl⟩ | ⟨h1, rfl⟩
    · rw [h0] at ha
      rcases m with ⟨_ | _ | k, hk⟩
      · cases mode <;> cases ha
      · cases mode <;> (cases ha; exact ⟨[arg], [arg], rfl, .refl _, .inr ⟨rfl, rfl⟩⟩)
      · exfalso; simp [fifo1.iface] at hk <;> omega
    · rw [h1] at ha
      rcases m with ⟨_ | _ | k, hk⟩
      · cases mode <;> (cases ha; exact ⟨[], [], rfl, .refl _, .inl ⟨rfl, rfl⟩⟩)
      · cases mode <;> cases ha
      · exfalso; simp [fifo1.iface] at hk <;> omega
  · intro s l rs hφ
    rw [reset_self]
    exact hφ

/-- Trace inclusion for the FIFO (Fjfj §6.3): whatever the environment
sees of `fifo1`, it could see of the list queue. -/
theorem fifo1_behaviors (mode : Mode) (O : Oracle) {l : List (Denot.Interaction fifo1.iface)}
    {e : fifo1.module.State O}
    (h : (fifo1.module.denot mode O).Behavior l (fifo1.module.denot mode O).init e) :
    ∃ e', (queueSpec 1).Behavior l [] e' :=
  (fifo1_refines mode O).behaviors h

/-! ## The congruence on `fifoPipe`

`fifoPipe` runs its rules over a `fifo1`; with the FIFO replaced by its
specification, the pipeline over the specification is refined by the real
one. -/

/-- The children of `fifoPipe`: the FIFO `q`, `counter`, `sink`. -/
def children : (j : Fin fifoPipe.scope.length) → Module fifoPipe.scope[j].2 :=
  (Children.cons "q" fifo1.module
    (.cons "counter" (.reg fifoPipe.counter) (.cons "sink" (.reg fifoPipe.sink) .nil))).get

example : fifoPipe.module = .node fifoPipe.body children := rfl

/-- `q` of `fifoPipe`. -/
def qIdx : Fin fifoPipe.scope.length := ⟨0, by decide⟩

/-- **Fjfj Theorem 6.2 on `fifoPipe`**, with the specification given as a
denotation: `fifoPipe` refines its body over the children's denotations
with the FIFO's replaced by the list queue. -/
theorem fifoPipe_refines (mode : Mode) (O : Oracle) :
    (fifoPipe.design.denot mode O).Refines
      (fifoPipe.body.denot mode
        (updateAt (fun j => (children j).denot mode O) qIdx (queueSpec 1))) :=
  Body.denot_refines mode fifoPipe.body (fun j => (children j).denot mode O)
      (updateAt (fun j => (children j).denot mode O) qIdx (queueSpec 1)) fun j => by
    by_cases h : j = qIdx
    · subst h
      have e : updateAt (fun j => (children j).denot mode O) qIdx (queueSpec 1) qIdx =
          queueSpec 1 := updateAt_same _ _ _
      rw [e]
      exact fifo1_refines mode O
    · have e : updateAt (fun j => (children j).denot mode O) qIdx (queueSpec 1) j =
          (children j).denot mode O := updateAt_ne _ _ h
      rw [e]
      exact Denot.Refines.refl _

/-- An oracle that gives the extern `queue` the list queue's meaning. -/
def queueOracle : Oracle := .ofList [("queue", ⟨fifo1.iface, queueSpec 1⟩)]

/-- The extern `queue` means the list queue. -/
theorem extern_queue (mode : Mode) :
    (Module.extern "queue" fifo1.iface).denot mode queueOracle = queueSpec 1 := rfl

/-- The same with the specification as a module of the tree, an extern:
`fifoPipe` refines `fifoPipe` with its FIFO replaced by the extern
`queue` (`Module.denot_update_refines`). -/
theorem fifoPipe_refines_extern (mode : Mode) :
    (fifoPipe.module.denot mode queueOracle).Refines
      ((Module.node fifoPipe.body
        (updateAt children qIdx (.extern "queue" fifo1.iface))).denot mode queueOracle) := by
  have := Module.denot_update_refines mode queueOracle fifoPipe.body children qIdx
    fifo1.module (.extern "queue" fifo1.iface)
    (fifo1_refines mode queueOracle)
  rwa [show updateAt children qIdx fifo1.module = children from updateAt_eq_self children qIdx]
    at this

end QueueSpec

end
