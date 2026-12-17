-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.State

/-!
# The kernel: one rule at a time

The reference semantics of Tuna, "Semantics 1" of `notes/design.md`: Fjfj's
denotation of a module as a state machine. It knows nothing of clocks,
schedules or ports. A rule is an atomic transition of the whole state, a
method is a function on its instance's state, and a run is any sequence of
rules, calls from the environment and resets.

A module body is evaluated against the denotations of its sub-instances
only, never their syntax (`Body.eval`), which is what makes the semantics
compositional: `Module.denot` is a fold over the module tree, and the
denotation of a child can be replaced by any other of the same interface.

Within one invocation of a rule or method:

- every read (value call) sees the state the invocation started in;
- an action call computes its instance's next state at once but the
  invocation's own state stays as it was; the new states are recorded in
  **α** and replace the old ones when the invocation ends (`Body.commit`);
- a second action call on one instance fails (α), and in `Mode.strict` so
  does a second call of one value method of one instance (**β**);
- a failure anywhere discards everything.
-/

@[expose] public section

namespace Tuna

namespace Body

variable {S : Scope}

/-- The state of a body over the denotations `subs` of its sub-instances:
one state per sub-instance. -/
abbrev State (subs : (j : Fin S.length) → Denot S[j].2) : Type :=
  (j : Fin S.length) → (subs j).State

/-- Fjfj's α: for each sub-instance, the state its action call in this
invocation produced, if it had one. -/
abbrev Written (subs : (j : Fin S.length) → Denot S[j].2) : Type :=
  (j : Fin S.length) → Option (subs j).State

/-- Fjfj's β: the value methods called in this invocation, as (instance,
method position), the latest first. -/
abbrev Called (S : Scope) : Type := List (Fin S.length × Nat)

/-- Evaluates an action of a body over the sub-instance denotations `subs`
in the state `s` the invocation started in, with the environment `ρ`, the
action calls `α` and the value calls `β` made so far. Returns the action's
value and the new α and β, or why it failed. Left to right, arguments
before calls:

- `callValue j m arg` evaluates `arg` to `v`; in `Mode.strict` it fails if
  `(j, m)` is in β; it calls `(subs j).value m` on `s j` (never on the state
  α holds) and `v`, records `(j, m)` in β and returns the result;
- `callAction j m arg` evaluates `arg` to `v`; it fails if `j` is in α; it
  calls `(subs j).action m` on `s j` and `v` and records the new state in α;
- a failure inside a method is wrapped in `Failure.inMethod`;
- `abort` fails; `ite` takes the first branch on `1#1`; `let_` binds;
  `seq` discards the unit its first action returns. -/
def eval (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2) (s : State subs) :
    {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Env Γ → Written subs → Called S →
      Except Failure (τ.denote × Written subs × Called S)
  | _, _, .const v, _, α, β => .ok (v, α, β)
  | _, _, .var x, ρ, α, β => .ok (ρ.lookup x, α, β)
  | _, _, .abort, _, _, _ => .error .abort
  | _, _, .let_ _ e body, ρ, α, β =>
    match eval mode subs s e ρ α β with
    | .error f => .error f
    | .ok (v, α, β) => eval mode subs s body (.cons v ρ) α β
  | _, _, .seq a b, ρ, α, β =>
    match eval mode subs s a ρ α β with
    | .error f => .error f
    | .ok (_, α, β) => eval mode subs s b ρ α β
  | _, _, .ite c t e, ρ, α, β =>
    match eval mode subs s c ρ α β with
    | .error f => .error f
    | .ok (v, α, β) =>
      if v = 1#1 then eval mode subs s t ρ α β else eval mode subs s e ρ α β
  | _, _, .unop op a, ρ, α, β =>
    match eval mode subs s a ρ α β with
    | .error f => .error f
    | .ok (v, α, β) => .ok (op.eval v, α, β)
  | _, _, .binop op a b, ρ, α, β =>
    match eval mode subs s a ρ α β with
    | .error f => .error f
    | .ok (v₁, α, β) =>
      match eval mode subs s b ρ α β with
      | .error f => .error f
      | .ok (v₂, α, β) => .ok (op.eval v₁ v₂, α, β)
  | _, _, .callValue j m arg, ρ, α, β =>
    match eval mode subs s arg ρ α β with
    | .error f => .error f
    | .ok (v, α, β) =>
      if mode = .strict ∧ (j, m.val) ∈ β then
        .error (.repeatedValueCall S[j].1 S[j].2.values[m].name)
      else
        match (subs j).value m (s j) v with
        | .error f => .error (.inMethod S[j].1 S[j].2.values[m].name f)
        | .ok r => .ok (r, α, (j, m.val) :: β)
  | _, _, .callAction j m arg, ρ, α, β =>
    match eval mode subs s arg ρ α β with
    | .error f => .error f
    | .ok (v, α, β) =>
      match α j with
      | some _ => .error (.repeatedActionCall S[j].1)
      | none =>
        match (subs j).action m (s j) v with
        | .error f => .error (.inMethod S[j].1 S[j].2.actions[m].name f)
        | .ok sj => .ok (0#0, updateAt α j (some sj), β)

/-- The state at the end of an invocation that started in `s` and made the
action calls `α`: each sub-instance that received one takes the state the
call produced, the others keep theirs. -/
def commit {subs : (j : Fin S.length) → Denot S[j].2} (s : State subs) (α : Written subs) :
    State subs :=
  fun j => (α j).getD (s j)

/-- The first sub-instance an invocation made an action call on, if any. -/
def firstWritten {subs : (j : Fin S.length) → Denot S[j].2} (α : Written subs) :
    Option (Fin S.length) :=
  (List.finRange S.length).find? fun j => (α j).isSome

/-- Fires rule `r` in state `s`: evaluates its body with no variables and
nothing called yet, then commits its action calls. -/
def runRule (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2) (r : Rule S)
    (s : State subs) : Except Failure (State subs) :=
  match eval mode subs s r.body .nil (fun _ => none) [] with
  | .error f => .error f
  | .ok (_, α, _) => .ok (commit s α)

/-- Calls value method `m` of a body in state `s`: evaluates its body with
the argument bound to `arg`. It fails with `Failure.valueMethodWrites` if
the body made an action call, since a value method changes nothing. -/
def runValue (mode : Mode) (body : Body S) (subs : (j : Fin S.length) → Denot S[j].2)
    (m : Fin body.iface.values.length) (s : State subs)
    (arg : body.iface.values[m].arg.denote) :
    Except Failure body.iface.values[m].ret.denote :=
  match eval mode subs s (body.values m) (.cons arg .nil) (fun _ => none) [] with
  | .error f => .error f
  | .ok (v, α, _) =>
    match firstWritten α with
    | some j => .error (.valueMethodWrites S[j].1 body.iface.values[m].name)
    | none => .ok v

/-- Calls action method `m` of a body in state `s`: evaluates its body with
the argument bound to `arg`, then commits its action calls. -/
def runAction (mode : Mode) (body : Body S) (subs : (j : Fin S.length) → Denot S[j].2)
    (m : Fin body.iface.actions.length) (s : State subs)
    (arg : body.iface.actions[m].arg.denote) : Except Failure (State subs) :=
  match eval mode subs s (body.actions m) (.cons arg .nil) (fun _ => none) [] with
  | .error f => .error f
  | .ok (_, α, _) => .ok (commit s α)

/-- A rule of sub-instance `j` as a rule of the body: it changes `j`'s part
of the state and leaves the rest alone. -/
def liftRule (subs : (j : Fin S.length) → Denot S[j].2) (j : Fin S.length)
    (f : (subs j).State → Except Failure (subs j).State) (s : State subs) :
    Except Failure (State subs) :=
  match f (s j) with
  | .error e => .error e
  | .ok sj => .ok (updateAt s j sj)

/-- Every rule of every sub-instance, in scope order, as rules of the body,
named `child.rule` after the sub-instance's name in the scope. -/
def liftedRules (subs : (j : Fin S.length) → Denot S[j].2) :
    List (String × (State subs → Except Failure (State subs))) :=
  (List.finRange S.length).flatMap fun j =>
    (subs j).rules.map fun r => (S[j].1 ++ "." ++ r.1, liftRule subs j r.2)

/-- The meaning of a body over the meanings `subs` of its sub-instances,
Fjfj's ⟦(S, R, V, A)⟧: the product of their states; the body's own rules,
then theirs lifted; the method bodies run by `runValue` and `runAction`;
resets, ticks and printing pointwise, by instance name. A reset is
presented to every sub-instance: which externs a design's reset reaches is
the design's business (`Design.reset`), since a body does not know on
which clocks the reset is declared. -/
def denot (mode : Mode) (body : Body S) (subs : (j : Fin S.length) → Denot S[j].2) :
    Denot body.iface where
  State := Body.State subs
  init := fun j => (subs j).init
  rules := body.rules.map (fun r => (r.name, runRule mode subs r)) ++ liftedRules subs
  value := body.runValue mode subs
  action := body.runAction mode subs
  reset rs s := fun j => (subs j).reset rs (s j)
  tick c s := fun j => (subs j).tick c (s j)
  format s := formatRecord ((List.finRange S.length).map fun j => (S[j].1, (subs j).format (s j)))

end Body

namespace Module

/-- The meaning of a module tree, at the state type `M.State O`: a
register's or a memory's, the oracle's for an extern, and at a node the
body's over its children's. A structural recursion; `Module.denot` is what
to use. -/
def denotOn (mode : Mode) (O : Oracle) : {I : Interface} → (M : Module I) → Denot.On I (M.State O)
  | _, reg r => r.denot.toOn
  | _, mem m => m.denot.toOn
  | _, extern name I => (O.denot name I).toOn
  | _, node body children => (body.denot mode fun j => ((children j).denotOn mode O).toDenot).toOn

/-- The meaning of a module tree in the kernel, given the meaning of its
externs. Its state type is `M.State O` by definition, for every `M`. -/
def denot (mode : Mode) (O : Oracle) {I : Interface} (M : Module I) : Denot I :=
  (M.denotOn mode O).toDenot

variable {mode : Mode} {O : Oracle} {I : Interface}

theorem denot_State (M : Module I) : (M.denot mode O).State = M.State O := rfl

@[simp] theorem denot_reg (r : Reg) : (reg r).denot mode O = r.denot := rfl

@[simp] theorem denot_mem (m : Mem) : (mem m).denot mode O = m.denot := rfl

@[simp] theorem denot_extern (name : String) (I : Interface) :
    (extern name I).denot mode O = O.denot name I := rfl

@[simp] theorem denot_node {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) :
    (node body children).denot mode O = body.denot mode fun j => (children j).denot mode O :=
  rfl

/-- The kernel starts where `Module.init` says. -/
theorem denot_init (M : Module I) : (M.denot mode O).init = M.init O := by
  induction M with
  | reg r => rfl
  | mem m => rfl
  | extern name I => rfl
  | node body children ih => exact funext ih

/-- The kernel's denotation presents a reset to every leaf: its `reset` is
`Module.reset` for the clocks `cs` when every extern of the tree has a
method on one of `cs`, and for every `cs` when the tree has no extern. A
design does not reset through it but with `Design.reset`, which presents
a reset only to the externs with a method on one of the clocks the design
declares it on. -/
theorem denot_reset (M : Module I) (cs : List String)
    (h : ∀ x ∈ M.externs, cs.any x.2.2.hasClock = true) :
    (M.denot mode O).reset = M.reset O cs := by
  induction M with
  | reg r => rfl
  | mem m => rfl
  | extern name J =>
    have hc : cs.any J.hasClock = true := h ([], name, J) (List.mem_singleton_self _)
    funext rs s
    have e : (extern name J).reset O cs rs s = (O.denot name J).reset rs s := by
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
  | extern name I => rfl
  | node body children ih =>
    funext s
    show formatRecord _ = formatRecord _
    congr 1
    exact List.map_congr_left fun j _ => congrArg (Prod.mk _) (congrFun (ih j) (s j))

end Module

/-! ## Designs -/

namespace Design

/-- The meaning of a design in the kernel: its top module's. -/
def denot (mode : Mode) (O : Oracle) (D : Design) : Denot D.iface := D.top.denot mode O

/-- The names of the design's rules, each prefixed with the path of the
instance it belongs to, `child.grandchild.rule`, in the order of
`(D.denot mode O).rules`. An extern's rules come from the oracle and are
not among them; the externs of the examples have none. -/
def ruleNames (D : Design) : List String :=
  D.rules.map fun (path, name, _) => String.intercalate "." (path ++ [name])

/-- Fires the rule called `name`, the first if there are several. Unknown
names fail with `Failure.noSuchRule`. -/
def fire (mode : Mode) (O : Oracle) (D : Design) (name : String) (s : D.State O) :
    Except Failure (D.State O) :=
  match (D.denot mode O).rules.lookup name with
  | some f => f s
  | none => .error (.noSuchRule name)

/-- Reads output `m` (value method `m` of the top module) with argument `arg`. -/
def callValue (mode : Mode) (O : Oracle) (D : Design) (m : Fin D.iface.values.length)
    (arg : D.iface.values[m].arg.denote) (s : D.State O) :
    Except Failure D.iface.values[m].ret.denote :=
  (D.denot mode O).value m s arg

/-- Drives input `m` (action method `m` of the top module) with argument `arg`. -/
def callAction (mode : Mode) (O : Oracle) (D : Design) (m : Fin D.iface.actions.length)
    (arg : D.iface.actions[m].arg.denote) (s : D.State O) : Except Failure (D.State O) :=
  (D.denot mode O).action m s arg

/-- One thing that can happen to a design in the kernel: a rule fires, the
environment calls an input, or a reset is asserted. Value methods change
nothing, so reading an output is not an event. -/
inductive Event (D : Design) where
  /-- The rule named `rule` fires (`Design.fire`). -/
  | fire (rule : String)
  /-- The environment drives input `m` with `arg` (`Design.callAction`). -/
  | action (m : Fin D.iface.actions.length) (arg : D.iface.actions[m].arg.denote)
  /-- The reset `rs` is asserted (`Design.reset`). -/
  | reset (rs : String)

/-- The state after one event, or why the event failed. -/
def step (mode : Mode) (O : Oracle) (D : Design) : Event D → D.State O → Except Failure (D.State O)
  | .fire name, s => D.fire mode O name s
  | .action m arg, s => D.callAction mode O m arg s
  | .reset rs, s => .ok (D.reset O rs s)

/-- Runs events in order, stopping at the first that fails. -/
def run (mode : Mode) (O : Oracle) (D : Design) :
    List (Event D) → D.State O → Except Failure (D.State O)
  | [], s => .ok s
  | e :: es, s =>
    match D.step mode O e s with
    | .error f => .error f
    | .ok s' => D.run mode O es s'

/-- Runs events in order and reports each one's outcome. A failed event
leaves the state as it was and the run goes on, like a rule that aborts in
a cycle (Kôika's SeqFail). -/
def trace (mode : Mode) (O : Oracle) (D : Design) :
    List (Event D) → D.State O → List (Event D × Except Failure (D.State O))
  | [], _ => []
  | e :: es, s =>
    let r := D.step mode O e s
    (e, r) :: D.trace mode O es (match r with | .ok s' => s' | .error _ => s)

end Design

end Tuna
