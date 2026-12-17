-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.Refinement
public import Tuna.Proofs.Spec
public import Tuna.Examples
public import Test.Common
-- Lets `#guard` run the specification while this module elaborates.
meta import Tuna.Proofs.Refinement
meta import Tuna.Examples
meta import Test.Common

/-!
# Refinement

Fjfj §6.1 in Tuna: the one-element FIFO `fifo1`, two registers, refines a
specification written directly as a `Denot`, a queue as a list (Theorem
6.1, with Fjfj's relation). Then the congruence (Theorem 6.2) puts the
specification in the place of the FIFO in `fifoPipe`, as a denotation and
as an extern the oracle gives that denotation.

Then relational specifications (`Tuna.Spec`), which no `Denot` can
write down: an input stream that may give any byte and a queue of any
capacity whose `canEnq` and `canDeq` may refuse at will, put in the place
of a child by the congruence with relational children
(`Body.denotRel_refines`), and the relational semantics of a body run on
`fifoPipe`.

Last, a pipelined FIFO in the spirit of Fjfj §6: two arbitrary queues in
series are an arbitrary queue, proved by hand over the relational semantics of
`fifo2`'s body, so `fifo2` over any two queues that refine the arbitrary
queue refines it, as do `fifo2` over `fifo1`s, the four-element FIFO over
`fifo2`s and `fifoPipe2` over `fifo2` its pipeline's specification; and
`fifo2` refines no list queue, of any capacity.
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples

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
    (Module.extern "queue" fifo1.iface []).denot mode queueOracle = queueSpec 1 := rfl

/-- The same with the specification as a module of the tree, an extern:
`fifoPipe` refines `fifoPipe` with its FIFO replaced by the extern
`queue` (`Module.denot_update_refines`). -/
theorem fifoPipe_refines_extern (mode : Mode) :
    (fifoPipe.module.denot mode queueOracle).Refines
      ((Module.node fifoPipe.body
        (updateAt children qIdx (.extern "queue" fifo1.iface []))).denot mode queueOracle) := by
  have := Module.denot_update_refines mode queueOracle fifoPipe.body children qIdx
    fifo1.module (.extern "queue" fifo1.iface [])
    (fifo1_refines mode queueOracle)
  rwa [show updateAt children qIdx fifo1.module = children from updateAt_eq_self children qIdx]
    at this

end QueueSpec

/-! ## Relational specifications

Specifications no `Denot` can write down (`Tuna.Spec`;
`anyByte_not_denot`, `anyQueue_not_denot`): an input stream that may give
any byte, and a queue whose capacity is chosen when it starts and whose
`canEnq` and `canDeq` may refuse at will. With the congruence with relational children
(`Module.denotRel_replace_refines`), the pipeline refines its body over
the arbitrary stream whatever the oracle, so one specification covers
every input stream, and `fifoPipe` refines its body over the arbitrary
queue, as does `fifoPipe` over a queue of capacity 2; `fifo1` refines the
arbitrary queue through the list queue (`RefinesSpec.of_refines`). -/

namespace RelSpec

open QueueSpec

/-! ### An arbitrary byte source -/

/-- An input stream that may give any byte at every call: one state, every
result. It has no actions, steps or resets to speak of. -/
def anyByte : Spec byteFunction where
  State := Unit
  init _ := True
  step _ _ := False
  value _ _ _ _ := True
  action _ _ _ _ := False
  reset _ _ _ := True

/-- `apply`. -/
def applyIdx : Fin byteFunction.values.length := ⟨0, by decide⟩

/-- Every denotation of the interface refines the arbitrary stream:
whatever it returns, the stream may return. -/
theorem refinesSpec_anyByte (d : Denot byteFunction) : RefinesSpec d anyByte :=
  ⟨fun _ _ => True,
    { init := fun _ _ => ⟨(), trivial, trivial⟩
      value := fun _ _ _ _ _ _ _ => trivial
      step := fun _ _ _ _ _ => ⟨(), .refl _, trivial⟩
      action := fun _ _ m => m.elim0
      reset := fun _ _ _ _ _ _ => ⟨(), trivial, trivial⟩ }⟩

/-- No denotation is as free as the arbitrary stream: its value method
gives one byte in a state, and the stream may give both `0` and `1` in
its one state, which a simulation relates to the denotation's initial
state. -/
theorem anyByte_not_denot (d : Denot byteFunction) : ¬anyByte.Refines (Spec.ofDenot d) := by
  rintro ⟨φ, hsim⟩
  obtain ⟨_, rfl, hφ⟩ := hsim.init () trivial
  have h₀ : d.value applyIdx d.init 0 = .ok 0 := hsim.value () d.init applyIdx 0 0 hφ trivial
  have h₁ : d.value applyIdx d.init 0 = .ok 1 := hsim.value () d.init applyIdx 0 1 hφ trivial
  rw [h₀] at h₁
  exact absurd (Except.ok.inj h₁) (by decide)

/-- The children of `pipeline`: five registers and three externs. -/
def pipelineChildren : (j : Fin pipeline.scope.length) → Module pipeline.scope[j].2 :=
  (Children.cons "clock" (.reg pipeline.clock) (.cons "input" (.reg pipeline.input)
    (.cons "r" (.reg pipeline.r) (.cons "empty" (.reg pipeline.empty)
      (.cons "out" (.reg pipeline.out)
        (.cons "input_stream" (.extern "input_stream" byteFunction [])
          (.cons "f1" (.extern "f1" byteFunction [])
            (.cons "f2" (.extern "f2" byteFunction []) .nil)))))))).get

example : pipeline.module = .node pipeline.body pipelineChildren := rfl

/-- `input_stream` of `pipeline`. -/
def inputStreamIdx : Fin pipeline.scope.length := ⟨5, by decide⟩

/-- The pipeline's children as specifications under the oracle `O`, the
input stream replaced by the arbitrary one. -/
def pipelineSpecs (mode : Mode) (O : Oracle) :
    (j : Fin pipeline.scope.length) → Spec pipeline.scope[j].2 :=
  updateAt (fun j => Spec.ofDenot ((pipelineChildren j).denot mode O)) inputStreamIdx anyByte

/-- **The congruence with a relational child on `pipeline`**: whatever
the oracle says the input stream is, the pipeline refines its body over
the arbitrary stream, the registers and the oracle's `f1` and `f2`. -/
theorem pipeline_refinesSpec (mode : Mode) (O : Oracle) :
    RefinesSpec (pipeline.design.denot mode O)
      (pipeline.body.denotRel mode (pipelineSpecs mode O)) :=
  Module.denotRel_replace_refines mode O pipeline.body pipelineChildren inputStreamIdx anyByte
    (refinesSpec_anyByte _)

/-- The pipeline's oracle with the input stream `f`: `pipeline.oracle`
with `f` in the place of the identity. -/
def streamOracle (f : BitVec 8 → BitVec 8) : Oracle :=
  .ofList
    [("input_stream", ⟨byteFunction, .ofFunction f⟩),
     ("f1", ⟨byteFunction, .ofFunction (· + 1)⟩),
     ("f2", ⟨byteFunction, .ofFunction (· * 2)⟩)]

/-- One specification for every input stream: whatever function the
input stream is, the pipeline refines its body over the arbitrary stream
and `pipeline.oracle`'s `f1` and `f2`. -/
theorem pipeline_any_stream (mode : Mode) (f : BitVec 8 → BitVec 8) :
    RefinesSpec (pipeline.design.denot mode (streamOracle f))
      (pipeline.body.denotRel mode (pipelineSpecs mode pipeline.oracle)) := by
  have hsame : ∀ j, j ≠ inputStreamIdx →
      (pipelineChildren j).denot mode (streamOracle f) =
        (pipelineChildren j).denot mode pipeline.oracle := by
    intro j hj
    rcases j with ⟨_ | _ | _ | _ | _ | _ | _ | _ | k, hk⟩
    any_goals rfl
    · exact absurd rfl hj
    · exfalso; simp [pipeline.scope] at hk <;> omega
  refine Module.denotRel_node_refines mode (streamOracle f) pipeline.body pipelineChildren _
    fun j => ?_
  by_cases h : j = inputStreamIdx
  · subst h
    have e : pipelineSpecs mode pipeline.oracle inputStreamIdx = anyByte := updateAt_same _ _ _
    rw [e]
    exact refinesSpec_anyByte _
  · have e : pipelineSpecs mode pipeline.oracle j =
        Spec.ofDenot ((pipelineChildren j).denot mode pipeline.oracle) := updateAt_ne _ _ h
    rw [e, ← hsame j h]
    exact RefinesSpec.refl _

/-- `input` after `feed_pipeline` from the initial state, with the input
stream `f`. -/
def fedInput (f : BitVec 8 → BitVec 8) : Except Failure (BitVec 8) :=
  (pipeline.design.fire .fjfj (streamOracle f) "feed_pipeline"
    (pipeline.design.init (streamOracle f))).map
    fun (s : pipeline.design.State (streamOracle f)) => (s ⟨1, by decide⟩ :)

-- Two of the pipelines `pipeline_any_stream` covers feed different bytes.
#guard fedInput id == .ok 0
#guard fedInput (fun _ => 42) == .ok 42

/-! ### A queue of any capacity, with a reluctant `canEnq` and `canDeq` -/

/-- A queue of bytes, as a list, of some capacity `n ≥ 1` chosen when it
starts and kept with the list, with `fifo1`'s interface. `first` is the
head, `deq` drops the head and `enq` appends if there is room; `canEnq`
and `canDeq` may answer false at will, and true only when there is room,
or something to dequeue: a queue with latency, such as `fifo2`, is not
ready for everything it has room for or holds. It has no steps and no
reset. -/
def anyQueue : Spec fifo1.iface where
  State := List (BitVec 8) × Nat
  init s := s.1 = [] ∧ 1 ≤ s.2
  step _ _ := False
  value
    | ⟨0, _⟩, s, _, v => s.1.head? = some v
    | ⟨1, _⟩, s, _, v => v = 0#1 ∨ s.1.length < s.2
    | ⟨2, _⟩, s, _, v => v = 0#1 ∨ s.1 ≠ []
    | ⟨_ + 3, h⟩, _, _, _ => absurd h (by simp [fifo1.iface])
  action
    | ⟨0, _⟩, s, _, t => s.1 ≠ [] ∧ t = (s.1.tail, s.2)
    | ⟨1, _⟩, s, v, t => s.1.length < s.2 ∧ t = (s.1.concat v, s.2)
    | ⟨_ + 2, h⟩, _, _, _ => absurd h (by simp [fifo1.iface])
  reset _ s t := t = s

/-- `canEnq`. -/
def canEnqIdx : Fin fifo1.iface.values.length := ⟨1, by decide⟩

/-- `canDeq`. -/
def canDeqIdx : Fin fifo1.iface.values.length := ⟨2, by decide⟩

-- With room, `canEnq` may answer either way; on a full queue only false.
example : anyQueue.value canEnqIdx ([7], 2) 0 0#1 := .inl rfl
example : anyQueue.value canEnqIdx ([7], 2) 0 1#1 := .inr (by decide)
example : anyQueue.value canEnqIdx ([7], 1) 0 0#1 := .inl rfl
example : ¬anyQueue.value canEnqIdx ([7], 1) 0 1#1 := by
  rintro (h | h)
  · have h' : (1#1 : BitVec 1) = 0#1 := h
    exact absurd h' (by decide)
  · exact absurd h (by decide)
-- With an element, `canDeq` may answer either way; on an empty queue only false.
example : anyQueue.value canDeqIdx ([7], 2) 0 0#1 := .inl rfl
example : anyQueue.value canDeqIdx ([7], 2) 0 1#1 := .inr (List.cons_ne_nil 7 [])
example : ¬anyQueue.value canDeqIdx ([], 2) 0 1#1 := by
  rintro (h | h)
  · have h' : (1#1 : BitVec 1) = 0#1 := h
    exact absurd h' (by decide)
  · exact h rfl
-- `enq` appends while there is room, and is refused on a full queue.
example : anyQueue.action enq ([7], 2) 8 ([7, 8], 2) := ⟨by decide, rfl⟩
example (t : List (BitVec 8) × Nat) : ¬anyQueue.action enq ([7, 8], 2) 9 t :=
  fun ⟨h, _⟩ => absurd h (by decide)

/-- The list queue of every capacity `n ≥ 1` refines the arbitrary queue,
whose capacity is `n` all along: its `canEnq` answers true exactly when
there is room. -/
theorem queueSpec_refines_anyQueue (n : Nat) (hn : 1 ≤ n) :
    (Spec.ofDenot (queueSpec n)).Refines anyQueue := by
  refine ⟨fun l s => s = (l, n), ⟨?_, ?_, ?_, ?_, ?_⟩⟩
  · rintro l rfl
    exact ⟨([], n), ⟨rfl, hn⟩, rfl⟩
  · rintro (l : List (BitVec 8)) s m arg v rfl hv
    rcases m with ⟨_ | _ | _ | k, hk⟩
    · cases l with
      | nil => cases hv
      | cons x rest =>
        cases hv
        rfl
    · cases hv
      by_cases h : l.length < n
      · exact Or.inr h
      · exact Or.inl (show (if l.length < n then (1#1 : BitVec 1) else 0#1) = 0#1 by
          rw [ite_eq_right h])
    · cases hv
      cases l with
      | nil => exact Or.inl rfl
      | cons x rest => exact Or.inr (List.cons_ne_nil x rest)
    · exfalso; simp [fifo1.iface] at hk <;> omega
  · rintro l s l' rfl ⟨r, hr, _⟩
    have : (queueSpec n).rules = [] := rfl
    rw [this] at hr
    cases hr
  · rintro (l : List (BitVec 8)) s m arg (l' : List (BitVec 8)) rfl ha
    rcases m with ⟨_ | _ | k, hk⟩
    · cases l with
      | nil => cases ha
      | cons x rest =>
        cases ha
        exact ⟨_, _, ⟨by simp, rfl⟩, .refl _, rfl⟩
    · have ha' : (if l.length < n then Except.ok (l.concat arg) else Except.error Failure.abort) =
          Except.ok l' := ha
      by_cases h : l.length < n
      · rw [ite_eq_left h] at ha'
        cases ha'
        exact ⟨_, _, ⟨h, rfl⟩, .refl _, rfl⟩
      · rw [ite_eq_right h] at ha'
        cases ha'
    · exfalso; simp [fifo1.iface] at hk <;> omega
  · rintro l s rs l' rfl rfl
    exact ⟨_, rfl, rfl⟩

/-- No denotation is as free as the arbitrary queue: its `canEnq` gives
one answer in a state, and the arbitrary queue may answer both ways in
its initial state of capacity 1. -/
theorem anyQueue_not_denot (d : Denot fifo1.iface) : ¬anyQueue.Refines (Spec.ofDenot d) := by
  rintro ⟨φ, hsim⟩
  obtain ⟨_, rfl, hφ⟩ := hsim.init ([], 1) ⟨rfl, by decide⟩
  have h₀ : d.value canEnqIdx d.init 0 = .ok 0#1 := hsim.value _ _ canEnqIdx 0 0#1 hφ (.inl rfl)
  have h₁ : d.value canEnqIdx d.init 0 = .ok 1#1 :=
    hsim.value _ _ canEnqIdx 0 1#1 hφ (.inr (by decide))
  rw [h₀] at h₁
  exact absurd (Except.ok.inj h₁ : (0#1 : BitVec 1) = 1#1) (by decide)

/-- **`fifo1` refines the arbitrary queue**, through the list queue of
capacity 1 (Fjfj Theorem 6.1, `fifo1_refines`, as a refinement of its
relational specification, `RefinesSpec.of_refines`), in either mode and
under any oracle. -/
theorem fifo1_refinesSpec (mode : Mode) (O : Oracle) :
    RefinesSpec (fifo1.module.denot mode O) anyQueue :=
  (RefinesSpec.of_refines (fifo1_refines mode O)).trans (queueSpec_refines_anyQueue 1 (by decide))

/-- Trace inclusion: whatever the environment sees of `fifo1`, it could
see of the arbitrary queue, started at some capacity. -/
theorem fifo1_anyQueue_behaviors (mode : Mode) (O : Oracle)
    {l : List (Denot.Interaction fifo1.iface)} {e : fifo1.module.State O}
    (h : (fifo1.module.denot mode O).Behavior l (fifo1.module.denot mode O).init e) :
    ∃ s e', anyQueue.init s ∧ anyQueue.Behavior l s e' :=
  (fifo1_refinesSpec mode O).behaviors h

/-- The children of `fifoPipe` as specifications, the queue replaced by
the arbitrary one. -/
def pipeSpecs (mode : Mode) (O : Oracle) :
    (j : Fin fifoPipe.scope.length) → Spec fifoPipe.scope[j].2 :=
  updateAt (fun j => Spec.ofDenot ((children j).denot mode O)) qIdx anyQueue

/-- **The congruence with a relational child on `fifoPipe`**: `fifoPipe`
refines its body over the arbitrary queue and its two registers. -/
theorem fifoPipe_refinesSpec (mode : Mode) (O : Oracle) :
    RefinesSpec (fifoPipe.design.denot mode O) (fifoPipe.body.denotRel mode (pipeSpecs mode O)) :=
  Module.denotRel_replace_refines mode O fifoPipe.body children qIdx anyQueue
    (fifo1_refinesSpec mode O)

/-- `fifoPipe` over a queue of capacity 2 instead of `fifo1`. -/
def pipe2 (mode : Mode) (O : Oracle) : Denot .empty :=
  fifoPipe.body.denot mode (updateAt (fun j => (children j).denot mode O) qIdx (queueSpec 2))

/-- The other queue refines the arbitrary queue too, so the same
specification covers both pipelines. -/
theorem pipe2_refinesSpec (mode : Mode) (O : Oracle) :
    RefinesSpec (pipe2 mode O) (fifoPipe.body.denotRel mode (pipeSpecs mode O)) :=
  Body.denotRel_refines mode fifoPipe.body _ _ fun j => by
    by_cases h : j = qIdx
    · subst h
      have e₁ : updateAt (fun j => (children j).denot mode O) qIdx (queueSpec 2) qIdx =
          queueSpec 2 := updateAt_same _ _ _
      have e₂ : pipeSpecs mode O qIdx = anyQueue := updateAt_same _ _ _
      rw [e₁, e₂]
      exact queueSpec_refines_anyQueue 2 (by decide)
    · have e₁ : updateAt (fun j => (children j).denot mode O) qIdx (queueSpec 2) j =
          (children j).denot mode O := updateAt_ne _ _ h
      have e₂ : pipeSpecs mode O j = Spec.ofDenot ((children j).denot mode O) :=
        updateAt_ne _ _ h
      rw [e₁, e₂]
      exact RefinesSpec.refl _

/-- Fires the rules `names` of `pipe2` in order from its initial state, and
gives the queue's contents and `counter`. -/
def pipe2Fires (names : List String) : Except Failure (List (BitVec 8) × BitVec 8) := do
  let d := pipe2 .fjfj .empty
  let s ← names.foldlM (fun s n =>
    match d.rules.lookup n with
    | some f => f s
    | none => .error (.noSuchRule n)) d.init
  return ((s qIdx :), (s ⟨1, by decide⟩ :))

-- The two pipelines behave differently: `produce` fires twice in a row
-- over the queue of capacity 2, not over `fifo1`.
#guard pipe2Fires ["produce", "produce"] == .ok ([0, 1], 2)
#guard pipe2Fires ["produce", "produce", "produce"] == .error (.inMethod "q" "enq" .abort)
#guard (fifoPipe.design.run .fjfj .empty [.fire "produce", .fire "produce"]
    (fifoPipe.design.init .empty)).toBool == false
-- `produce` reads `counter` twice.
#guard (fifoPipe.design.fire .strict .empty "produce" (fifoPipe.design.init .empty)).toBool ==
  false

/-! ### Running the relational semantics -/

/-- `counter` of `fifoPipe`. -/
def counterIdx : Fin fifoPipe.scope.length := ⟨1, by decide⟩

/-- The state of `fifoPipe` over the arbitrary queue with the queue `q`,
`counter` `c` and `sink` `d`. -/
def relState (mode : Mode) (O : Oracle) (q : List (BitVec 8) × Nat) (c d : BitVec 8) :
    (fifoPipe.body.denotRel mode (pipeSpecs mode O)).State
  | ⟨0, _⟩ => q
  | ⟨1, _⟩ => c
  | ⟨2, _⟩ => d
  | ⟨_ + 3, h⟩ => absurd h (by simp [fifoPipe.scope])

/-- `produce` of `fifoPipe` over the arbitrary queue: it enqueues `counter`
when the queue has room and increments `counter`. In `Mode.fjfj`, since
the rule reads `counter` twice, which `Mode.strict` refuses (β). -/
theorem produce_step (O : Oracle) (l : List (BitVec 8)) (n : Nat) (c d : BitVec 8)
    (h : l.length < n) :
    (fifoPipe.body.denotRel .fjfj (pipeSpecs .fjfj O)).step (relState .fjfj O (l, n) c d)
      (relState .fjfj O (l.concat c, n) (c + 1) d) := by
  -- `q.enq(counter.rd0)`, then `counter.wr0(counter.rd0 + 1)`; α and β
  -- after each call.
  let α₁ : Body.SpecWritten (pipeSpecs .fjfj O) :=
    updateAt (fun _ => none) qIdx (some (l.concat c, n))
  let α₂ : Body.SpecWritten (pipeSpecs .fjfj O) := updateAt α₁ counterIdx (some (c + 1 : BitVec 8))
  let β₁ : Body.Called fifoPipe.scope := [(counterIdx, 0)]
  let β₂ : Body.Called fifoPipe.scope := [(counterIdx, 0), (counterIdx, 0)]
  refine .inl ⟨fifoPipe.produce, by simp [fifoPipe.body, Body.noMethods],
    .ok (0#0, α₂, β₂), ?_, ?_⟩
  · exact ⟨.ok (0#0, α₁, β₁),
      ⟨.ok (c, fun _ => none, β₁), ⟨.ok (0#0, fun _ => none, []), rfl, .inl ⟨c, rfl, rfl⟩⟩,
        .inl ⟨(l.concat c, n), ⟨h, rfl⟩, rfl⟩⟩,
      ⟨.ok ((c + 1 : BitVec 8), α₁, β₂),
        ⟨.ok (c, α₁, β₂), ⟨.ok (0#0, α₁, β₁), rfl, .inl ⟨c, rfl, rfl⟩⟩,
          .ok ((1 : BitVec 8), α₁, β₂), rfl, rfl⟩,
        .inl ⟨(c + 1 : BitVec 8), rfl, rfl⟩⟩⟩
  · congr 1
    funext j
    rcases j with ⟨_ | _ | _ | k, hk⟩
    · rfl
    · rfl
    · rfl
    · exfalso; simp [fifoPipe.scope] at hk <;> omega

/-- Over the arbitrary queue started at capacity 2, `produce` fires twice
in a row, as over the list queue of capacity 2 (`pipe2Fires`) and unlike
over `fifo1`: the relational `fifoPipe` has both behaviors. -/
example (O : Oracle) :
    (fifoPipe.body.denotRel .fjfj (pipeSpecs .fjfj O)).init (relState .fjfj O ([], 2) 0 0) ∧
      (fifoPipe.body.denotRel .fjfj (pipeSpecs .fjfj O)).Steps (relState .fjfj O ([], 2) 0 0)
        (relState .fjfj O ([0, 1], 2) 2 0) := by
  refine ⟨?_, .step (produce_step O [] 2 0 0 (by decide))
    (.step (produce_step O [0] 2 1 0 (by decide)) (.refl _))⟩
  intro j
  rcases j with ⟨_ | _ | _ | k, hk⟩
  · exact ⟨rfl, (by decide : 1 ≤ 2)⟩
  · rfl
  · rfl
  · exfalso; simp [fifoPipe.scope] at hk <;> omega

end RelSpec

/-! ## A pipelined FIFO: two queues in series

`fifo2`, a pipelined FIFO in the spirit of Fjfj §6, offers `fifo1`'s
interface over two FIFOs, `q1` and `q2`, with a rule, `move`, that carries the head of `q1`
into `q2`. Two arbitrary queues in series are an arbitrary queue
(`fifo2_body_refines`, by hand, over the relational semantics of the
body), so by the congruence `fifo2` over any two queues that refine the
arbitrary queue refines it too (`fifo2_over_refinesSpec`): `fifo2` over
two `fifo1`s, and the four-element FIFO over two `fifo2`s. No list
queue will do (`fifo2_not_refines_queueSpec`): after one `enq`, `fifo2`
holds an element it is not ready to dequeue. Then `fifoPipe2`, the
pipeline over `fifo2`, refines its body over the arbitrary queue and the
two registers, the children's specifications of `fifoPipe_refinesSpec`
(`pipeSpecs`). -/

namespace PipelinedFifo

open QueueSpec RelSpec

/-- `q1` of `fifo2`, which `enq` and `canEnq` call. -/
def q1Idx : Fin fifo2.scope.length := ⟨0, by decide⟩

/-- `q2` of `fifo2`, which `first`, `canDeq` and `deq` call. -/
def q2Idx : Fin fifo2.scope.length := ⟨1, by decide⟩

/-- The children of `fifo2` as specifications: both arbitrary queues. -/
def twoQueues : (j : Fin fifo2.scope.length) → Spec fifo2.scope[j].2
  | ⟨0, _⟩ => anyQueue
  | ⟨1, _⟩ => anyQueue
  | ⟨_ + 2, h⟩ => absurd h (by simp [fifo2.scope])

/-- The simulation relation of `fifo2` over two arbitrary queues by one
arbitrary queue: its list is `q2`'s followed by `q1`'s, since `q2` holds
the older elements, its capacity is the sum of theirs, and each child's
list is within its own capacity, which `canEnq` needs: room in `q1` is
room in the whole only if `q2` is not over its capacity. -/
def Rel (s : Body.SpecState twoQueues) (t : anyQueue.State) : Prop :=
  t.1 = (s q2Idx).1 ++ (s q1Idx).1 ∧ t.2 = (s q1Idx).2 + (s q2Idx).2 ∧
    (s q1Idx).1.length ≤ (s q1Idx).2 ∧ (s q2Idx).1.length ≤ (s q2Idx).2

/-- `first` returns the head of `q2`. -/
theorem first_ok {mode : Mode} {s : Body.SpecState twoQueues} (p : 0 < fifo1.iface.values.length)
    {arg : BitVec 0} {v : BitVec 8}
    (h : Body.runValueRel mode fifo2.body twoQueues ⟨0, p⟩ s arg (.ok v)) :
    (s q2Idx).1.head? = some v := by
  obtain ⟨α, β, he, -⟩ := Body.runValueRel_ok h
  obtain ⟨_, _, -, -, hv, -⟩ :=
    Body.evalRel_callValue_ok (j := q2Idx) (m := ⟨0, by decide⟩) (arg := .const 0#0) he
  exact hv

/-- `canEnq` returns `q1`'s answer: false, or true when `q1` has
room. -/
theorem canEnq_ok {mode : Mode} {s : Body.SpecState twoQueues}
    (p : 1 < fifo1.iface.values.length) {arg : BitVec 0} {v : BitVec 1}
    (h : Body.runValueRel mode fifo2.body twoQueues ⟨1, p⟩ s arg (.ok v)) :
    v = 0#1 ∨ (s q1Idx).1.length < (s q1Idx).2 := by
  obtain ⟨α, β, he, -⟩ := Body.runValueRel_ok h
  obtain ⟨_, _, -, -, hv, -⟩ :=
    Body.evalRel_callValue_ok (j := q1Idx) (m := ⟨1, by decide⟩) (arg := .const 0#0) he
  exact hv

/-- `canDeq` returns `q2`'s answer: false, or true when `q2` holds
something. -/
theorem canDeq_ok {mode : Mode} {s : Body.SpecState twoQueues}
    (p : 2 < fifo1.iface.values.length) {arg : BitVec 0} {v : BitVec 1}
    (h : Body.runValueRel mode fifo2.body twoQueues ⟨2, p⟩ s arg (.ok v)) :
    v = 0#1 ∨ (s q2Idx).1 ≠ [] := by
  obtain ⟨α, β, he, -⟩ := Body.runValueRel_ok h
  obtain ⟨_, _, -, -, hv, -⟩ :=
    Body.evalRel_callValue_ok (j := q2Idx) (m := ⟨2, by decide⟩) (arg := .const 0#0) he
  exact hv

/-- `deq` drops the head of `q2`, which holds something, and leaves `q1`
alone. -/
theorem deq_ok {mode : Mode} {s s' : Body.SpecState twoQueues}
    (p : 0 < fifo1.iface.actions.length) {arg : BitVec 0}
    (h : Body.runActionRel mode fifo2.body twoQueues ⟨0, p⟩ s arg (.ok s')) :
    (s q2Idx).1 ≠ [] ∧ s' q1Idx = s q1Idx ∧ s' q2Idx = ((s q2Idx).1.tail, (s q2Idx).2) := by
  obtain ⟨u, α, β, he, rfl⟩ := Body.runActionRel_ok h
  obtain ⟨a, α₁, hc, -, t, ht, rfl⟩ :=
    Body.evalRel_callAction_ok (j := q2Idx) (m := ⟨0, by decide⟩) (arg := .const 0#0) he
  obtain ⟨rfl, rfl, rfl⟩ := Body.evalRel_const_ok hc
  obtain ⟨hne, rfl⟩ := ht
  exact ⟨hne, rfl, rfl⟩

/-- `enq` appends its argument to `q1`, which has room, and leaves `q2`
alone. -/
theorem enq_ok {mode : Mode} {s s' : Body.SpecState twoQueues}
    (p : 1 < fifo1.iface.actions.length) {arg : BitVec 8}
    (h : Body.runActionRel mode fifo2.body twoQueues ⟨1, p⟩ s arg (.ok s')) :
    (s q1Idx).1.length < (s q1Idx).2 ∧ s' q1Idx = ((s q1Idx).1.concat arg, (s q1Idx).2) ∧
      s' q2Idx = s q2Idx := by
  obtain ⟨u, α, β, he, rfl⟩ := Body.runActionRel_ok h
  obtain ⟨a, α₁, hc, -, t, ht, rfl⟩ :=
    Body.evalRel_callAction_ok (j := q1Idx) (m := ⟨1, by decide⟩) (arg := .var .here) he
  obtain ⟨rfl, rfl, rfl⟩ := Body.evalRel_var_ok hc
  obtain ⟨hlen, rfl⟩ := ht
  exact ⟨hlen, rfl, rfl⟩

/-- `move` takes the head `x` of `q1` and appends it to `q2`, which has
room. In `Mode.strict` its one value call, `q1.first()`, is the first of
the invocation, so β never refuses it. -/
theorem move_ok {mode : Mode} {s s' : Body.SpecState twoQueues}
    (h : Body.runRuleRel mode twoQueues fifo2.move s (.ok s')) :
    ∃ x, (s q1Idx).1.head? = some x ∧ (s q2Idx).1.length < (s q2Idx).2 ∧
      s' q1Idx = ((s q1Idx).1.tail, (s q1Idx).2) ∧
      s' q2Idx = ((s q2Idx).1.concat x, (s q2Idx).2) := by
  obtain ⟨u, α, β, he, rfl⟩ := Body.runRuleRel_ok h
  -- `q2.enq(q1.first())`, then `q1.deq()`.
  obtain ⟨u₁, α₁, β₁, he₁, he₂⟩ := Body.evalRel_seq_ok he
  obtain ⟨x, α₀, he₀, -, t₂, ht₂, rfl⟩ :=
    Body.evalRel_callAction_ok (j := q2Idx) (m := ⟨1, by decide⟩) he₁
  obtain ⟨a, β₀, hc, -, hx, -⟩ :=
    Body.evalRel_callValue_ok (j := q1Idx) (m := ⟨0, by decide⟩) (arg := .const 0#0) he₀
  obtain ⟨rfl, rfl, rfl⟩ := Body.evalRel_const_ok hc
  obtain ⟨y, α₂, hc', -, t₁, ht₁, rfl⟩ :=
    Body.evalRel_callAction_ok (j := q1Idx) (m := ⟨0, by decide⟩) (arg := .const 0#0) he₂
  obtain ⟨rfl, rfl, rfl⟩ := Body.evalRel_const_ok hc'
  obtain ⟨hlen, rfl⟩ := ht₂
  obtain ⟨-, rfl⟩ := ht₁
  exact ⟨x, hx, hlen, rfl, rfl⟩

/-- **Two arbitrary queues in series are an arbitrary queue**: the body of
`fifo2` over two arbitrary queues refines the arbitrary queue, in either
mode, with `Rel`. `move` changes nothing the relation sees, the head of
`q1` going to the end of `q2`, so the specification matches it with no
step; `first`, `canDeq` and `deq` are `q2`'s and act on the front of the
list, `canEnq` and `enq` are `q1`'s and act on its end. -/
theorem fifo2_body_refines (mode : Mode) :
    (fifo2.body.denotRel mode twoQueues).Refines anyQueue := by
  refine ⟨Rel, ⟨?_, ?_, ?_, ?_, ?_⟩⟩
  · intro s hs
    obtain ⟨h1, c1⟩ := hs q1Idx
    obtain ⟨h2, c2⟩ := hs q2Idx
    refine ⟨([], (s q1Idx).2 + (s q2Idx).2), ⟨rfl, by omega⟩, ?_⟩
    simp [Rel, h1, h2]
  · intro s t m arg v ⟨ht1, ht2, hb1, hb2⟩ hv
    rcases m with ⟨_ | _ | _ | k, hk⟩
    · show t.1.head? = some v
      rw [ht1, List.head?_append, first_ok hk hv]
      rfl
    · show v = 0#1 ∨ t.1.length < t.2
      rcases canEnq_ok hk hv with h | h
      · exact .inl h
      · right
        rw [ht1, ht2, List.length_append]
        omega
    · show v = 0#1 ∨ t.1 ≠ []
      rcases canDeq_ok hk hv with h | h
      · exact .inl h
      · right
        rw [ht1]
        simp [h]
    · exfalso; simp [fifo2.body, fifo1.iface] at hk <;> omega
  · rintro s t s' ⟨ht1, ht2, hb1, hb2⟩ (⟨r, hr, hrun⟩ | ⟨j, u, hj, -⟩)
    · have : fifo2.body.rules = [fifo2.move] := rfl
      rw [this, List.mem_singleton] at hr
      subst hr
      obtain ⟨x, hx, hlen, e1, e2⟩ := move_ok hrun
      refine ⟨t, .refl _, ?_⟩
      -- `q1` is `x :: rest`; `x` moves to the end of `q2`.
      obtain ⟨rest, hrest⟩ : ∃ rest, (s q1Idx).1 = x :: rest := by
        cases h : (s q1Idx).1 with
        | nil => rw [h] at hx; cases hx
        | cons y rest =>
          rw [h] at hx
          cases hx
          exact ⟨rest, rfl⟩
      unfold Rel
      rw [e1, e2]
      refine ⟨?_, ?_, ?_, ?_⟩ <;> simp [ht1, ht2, hrest] at * <;> omega
    · -- The children have no steps.
      rcases j with ⟨_ | _ | k, hk⟩
      · exact (hj : False).elim
      · exact (hj : False).elim
      · exfalso; simp [fifo2.scope] at hk <;> omega
  · intro s t m arg s' ⟨ht1, ht2, hb1, hb2⟩ ha
    rcases m with ⟨_ | _ | k, hk⟩
    · obtain ⟨hne, e1, e2⟩ := deq_ok hk ha
      refine ⟨(t.1.tail, t.2), _, ⟨?_, rfl⟩, .refl _, ?_⟩
      · rw [ht1]
        simp [hne]
      · unfold Rel
        rw [e1, e2]
        refine ⟨?_, ?_, ?_, ?_⟩
        · show t.1.tail = _
          rw [ht1, List.tail_append_of_ne_nil hne]
        · exact ht2
        · exact hb1
        · simp only [List.length_tail]
          omega
    · -- The argument as a byte, for the lemmas on lists.
      obtain ⟨x, rfl⟩ : ∃ x : BitVec 8, x = arg := ⟨arg, rfl⟩
      obtain ⟨hlen, e1, e2⟩ := enq_ok hk ha
      refine ⟨(t.1.concat x, t.2), _, ⟨?_, rfl⟩, .refl _, ?_⟩
      · rw [ht1, ht2, List.length_append]
        omega
      · unfold Rel
        rw [e1, e2]
        refine ⟨?_, ?_, ?_, ?_⟩
        · show t.1.concat x = _
          simp [ht1]
        · exact ht2
        · show ((s q1Idx).1.concat x).length ≤ (s q1Idx).2
          rw [List.length_concat]
          omega
        · exact hb2
    · exfalso; simp [fifo2.body, fifo1.iface] at hk <;> omega
  · intro s t rs s' hφ hr
    -- The children's resets change nothing, nor does the specification's.
    have e : s' = s := by
      funext j
      rcases j with ⟨_ | _ | k, hk⟩
      · exact hr ⟨0, hk⟩
      · exact hr ⟨1, hk⟩
      · exfalso; simp [fifo2.scope] at hk <;> omega
    subst e
    exact ⟨t, rfl, hφ⟩

/-- The children of `fifo2.over q1 q2`. -/
def overChildren (q1 q2 : Module fifo1.iface) :
    (j : Fin fifo2.scope.length) → Module fifo2.scope[j].2 :=
  (Children.cons "q1" q1 (.cons "q2" q2 .nil)).get

example (q1 q2 : Module fifo1.iface) : fifo2.over q1 q2 = .node fifo2.body (overChildren q1 q2) :=
  rfl

/-- **`fifo2` over two queues that refine the arbitrary queue refines
it**: by the congruence with relational children
(`Module.denotRel_node_refines`) it refines its body over two arbitrary
queues, which refines the arbitrary queue (`fifo2_body_refines`). -/
theorem fifo2_over_refinesSpec (mode : Mode) (O : Oracle) (q1 q2 : Module fifo1.iface)
    (h1 : RefinesSpec (q1.denot mode O) anyQueue) (h2 : RefinesSpec (q2.denot mode O) anyQueue) :
    RefinesSpec ((fifo2.over q1 q2).denot mode O) anyQueue :=
  (Module.denotRel_node_refines mode O fifo2.body (overChildren q1 q2) twoQueues fun j => by
    rcases j with ⟨_ | _ | k, hk⟩
    · exact h1
    · exact h2
    · exfalso; simp [fifo2.scope] at hk <;> omega).trans (fifo2_body_refines mode)

/-- **`fifo2` refines the arbitrary queue**, over two `fifo1`s
(`fifo1_refinesSpec`), in either mode and under any oracle. -/
theorem fifo2_refinesSpec (mode : Mode) (O : Oracle) :
    RefinesSpec (fifo2.module.denot mode O) anyQueue :=
  fifo2_over_refinesSpec mode O _ _ (fifo1_refinesSpec mode O) (fifo1_refinesSpec mode O)

/-- The four-element FIFO, `fifo2` over two `fifo2`s, refines the
arbitrary queue too. -/
theorem fifo4_refinesSpec (mode : Mode) (O : Oracle) :
    RefinesSpec ((fifo2.over fifo2.module fifo2.module).denot mode O) anyQueue :=
  fifo2_over_refinesSpec mode O _ _ (fifo2_refinesSpec mode O) (fifo2_refinesSpec mode O)

/-- Trace inclusion: whatever the environment sees of `fifo2`, it could
see of the arbitrary queue, started at some capacity. -/
theorem fifo2_anyQueue_behaviors (mode : Mode) (O : Oracle)
    {l : List (Denot.Interaction fifo1.iface)} {e : fifo2.module.State O}
    (h : (fifo2.module.denot mode O).Behavior l (fifo2.module.denot mode O).init e) :
    ∃ s e', anyQueue.init s ∧ anyQueue.Behavior l s e' :=
  (fifo2_refinesSpec mode O).behaviors h

/-! ### No list queue will do -/

/-- `canEnq` and `canDeq` of `fifo2` after `enqs` and then the rules
`fires`, from its initial state. -/
def ready (enqs : List (BitVec 8)) (fires : List String) :
    Except Failure (BitVec 1 × BitVec 1) := do
  let d := fifo2.module.denot .fjfj .empty
  let s ← enqs.foldlM (fun s x => d.action enq s x) d.init
  let s ← fires.foldlM (fun s n =>
    match d.rules.lookup n with
    | some f => f s
    | none => .error (.noSuchRule n)) s
  let e ← d.value canEnqIdx s 0
  let q ← d.value canDeqIdx s 0
  return (e, q)

-- Empty, `fifo2` can enqueue and not dequeue. After one `enq`, it can do
-- neither, although it holds one element of two: the element is in `q1`.
-- After `move`, it can do both.
#guard ready [] [] == .ok (1#1, 0#1)
#guard ready [7] [] == .ok (0#1, 0#1)
#guard ready [7] ["move"] == .ok (1#1, 1#1)
#guard ready [7, 8] ["move"] == .error (.inMethod "q1" "enq" .abort)

/-- The list queue has no rules, so its rule steps go nowhere. -/
theorem steps_queueSpec {n : Nat} {l l' : (queueSpec n).State} (h : (queueSpec n).Steps l l') :
    l' = l := by
  induction h with
  | refl => rfl
  | step hr _ _ =>
    have : (queueSpec n).rules = [] := rfl
    rw [this] at hr
    cases hr

/-- **`fifo2` refines no list queue**, of any capacity, in either mode and
under any oracle: after `enq 7` from the initial state the list queue
holds `[7]` and must answer true to `canDeq`, which `fifo2` answers false
while the element is in `q1`. Hence the relational specification. -/
theorem fifo2_not_refines_queueSpec (mode : Mode) (O : Oracle) (n : Nat) :
    ¬(fifo2.module.denot mode O).Refines (queueSpec n) := by
  rintro ⟨φ, hsim⟩
  obtain ⟨s, hs, hd⟩ : ∃ s, (fifo2.module.denot mode O).action enq
      (fifo2.module.denot mode O).init (7 : BitVec 8) = .ok s ∧
      (fifo2.module.denot mode O).value canDeqIdx s 0 = .ok 0#1 := by
    cases mode <;> exact ⟨_, rfl, rfl⟩
  obtain ⟨l, l', hl, hsteps, hφ⟩ := hsim.action _ _ enq (7 : BitVec 8) s hsim.init hs
  -- The list queue enqueues `7` in its empty list, then has no rules.
  have hl' : (if ([] : List (BitVec 8)).length < n then
      Except.ok (([] : List (BitVec 8)).concat 7) else Except.error Failure.abort) =
      Except.ok l := hl
  have e : l = [7] := by
    split at hl'
    · cases hl'
      rfl
    · cases hl'
  subst e
  obtain rfl := steps_queueSpec hsteps
  have h := hsim.value _ _ canDeqIdx 0 0#1 hφ hd
  have h' : (1#1 : BitVec 1) = 0#1 := Except.ok.inj h
  exact absurd h' (by decide)

/-! ### The pipeline over `fifo2` -/

/-- The children of `fifoPipe2`: `fifo2` as `q`, `counter`, `sink`. -/
def pipeChildren : (j : Fin fifoPipe.scope.length) → Module fifoPipe.scope[j].2 :=
  (Children.cons "q" fifo2.module
    (.cons "counter" (.reg fifoPipe.counter) (.cons "sink" (.reg fifoPipe.sink) .nil))).get

example : fifoPipe2.module = .node fifoPipe2.body pipeChildren := rfl

/-- **`fifoPipe2` refines `fifoPipe`'s specification**: its body over the
arbitrary queue and the two registers (`pipeSpecs`), as `fifoPipe` does
(`fifoPipe_refinesSpec`), since `fifo2` refines the arbitrary queue. The
two pipelines' children differ only in the queue, which the specification
replaces. -/
theorem fifoPipe2_refinesSpec (mode : Mode) (O : Oracle) :
    RefinesSpec (fifoPipe2.design.denot mode O)
      (fifoPipe2.body.denotRel mode (pipeSpecs mode O)) := by
  have e : updateAt (fun j => Spec.ofDenot ((pipeChildren j).denot mode O)) qIdx anyQueue =
      pipeSpecs mode O := by
    funext j
    rcases j with ⟨_ | _ | _ | k, hk⟩
    · rfl
    · rfl
    · rfl
    · exfalso; simp [fifoPipe.scope] at hk <;> omega
  rw [← e]
  exact Module.denotRel_replace_refines mode O fifoPipe2.body pipeChildren qIdx anyQueue
    (fifo2_refinesSpec mode O)

-- The two results use no axioms beyond Lean's, and in particular no `sorryAx`.
/--
info: 'PipelinedFifo.fifo2_refinesSpec' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms fifo2_refinesSpec

/--
info: 'PipelinedFifo.fifo2_not_refines_queueSpec' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms fifo2_not_refines_queueSpec

end PipelinedFifo

end
