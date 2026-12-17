-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Kernel
public import Tuna.Cycle

/-!
# Flattening

`Module.flatten` turns a module tree into one node whose children are all
leaves, by doing once and for all, syntactically, what both semantics do
when a node calls a method of a sub-module: run the method's body in the
sub-module's place. See "Flattening" in `notes/design.md`.

The flat module of a node keeps the node's interface. Its children are, in
order, the leaves of the node's children: a register, a memory or an
extern child stays as it is, and a node child is replaced by its own
leaves, named with its name as a prefix (`q.valid`), followed by its
**token** (`q.tok`), a node without children whose action methods, one
for each of the child's, do nothing. Its code is the node's with every
call of a child inlined (`Action.inline`, `Module.callTr`):

- a call of a leaf child is a call of the same leaf at its new place;
- a value call of a node child binds the argument to `arg` and runs the
  child's value method body, itself inlined, made read-only
  (`Action.readOnly`: a value method that makes an action call fails, as
  in both semantics);
- an action call of a node child binds the argument, calls the child's
  token, and runs the child's action method body, inlined.

The token call is what keeps Fjfj's restriction, one action call per
instance per rule or method (α), which both semantics check by instance:
a second action call on a former child is a second call on its token.
The token is a node rather than a 0-bit register because a register's
writes conflict across the rules of a cycle, and two rules of one cycle
may well call one instance's actions.

The flat module's rules are the node's own, then each node child's, in
order, recursively, named with their path (`q.rule`); its schedule is the
node's with every `inst` item replaced by the items of the child's
schedule.

`Module.flatState` and `Module.flatLog` give the flat module's state and
log for the tree's, leaf by leaf (a token's are empty), and
`Module.unflatState` and `Module.unflatLog` read them back. `Placed`,
`ValAt`, `Module.StateAt` and `Module.LogAt` say where a subtree's leaves
and values are among the flat module's, which is what the proofs
(`Tuna.Proofs.Flatten`) are about.
-/

@[expose] public section

namespace Tuna

/-! ## Blocks of a concatenation -/

/-- Where block `j` starts when blocks of sizes `sz 0, sz 1, …` are laid
end to end: the sum of the sizes of the first `j` blocks. `offset sz n` is
the size of all `n` blocks together. -/
def offset : {n : Nat} → (Fin n → Nat) → Nat → Nat
  | 0, _, _ => 0
  | _ + 1, _, 0 => 0
  | _ + 1, sz, k + 1 => sz 0 + offset (fun i => sz i.succ) k

theorem offset_zero {n : Nat} (sz : Fin n → Nat) : offset sz 0 = 0 := by
  cases n <;> rfl

theorem offset_succ {n : Nat} (sz : Fin n → Nat) (j : Nat) (hj : j < n) :
    offset sz (j + 1) = offset sz j + sz ⟨j, hj⟩ := by
  induction n generalizing j with
  | zero => omega
  | succ n ih =>
    cases j with
    | zero => simp only [offset, offset_zero]; simp
    | succ j =>
      have := ih (fun i => sz i.succ) j (by omega)
      simp only [offset] at this ⊢
      rw [this]; simp only [Fin.succ]; omega

theorem offset_mono {n : Nat} (sz : Fin n → Nat) {j j' : Nat} (h : j ≤ j') :
    offset sz j ≤ offset sz j' := by
  induction n generalizing j j' with
  | zero => simp [offset]
  | succ n ih =>
    cases j with
    | zero => simp [offset_zero]
    | succ j =>
      cases j' with
      | zero => omega
      | succ j' =>
        simp only [offset]
        have := ih (fun i => sz i.succ) (j := j) (j' := j') (by omega)
        omega

theorem offset_add_le {n : Nat} (sz : Fin n → Nat) (j : Fin n) {j' : Nat} (h : j.val < j') :
    offset sz j + sz j ≤ offset sz j' := by
  rw [← offset_succ sz j.val j.isLt]
  exact offset_mono sz h

theorem offset_le_total {n : Nat} (sz : Fin n → Nat) (j : Fin n) :
    offset sz j + sz j ≤ offset sz n :=
  offset_add_le sz j j.isLt

/-- Distinct blocks do not overlap. -/
theorem offset_disjoint {n : Nat} (sz : Fin n → Nat) {j j' : Fin n} (h : j ≠ j') :
    offset sz j + sz j ≤ offset sz j' ∨ offset sz j' + sz j' ≤ offset sz j := by
  rcases Nat.lt_or_gt_of_ne (Fin.val_ne_of_ne h) with h | h
  · exact .inl (offset_add_le sz j h)
  · exact .inr (offset_add_le sz j' h)

/-- Every position before the end is in some block. -/
theorem exists_block {n : Nat} (sz : Fin n → Nat) {q : Nat} (hq : q < offset sz n) :
    ∃ j : Fin n, offset sz j ≤ q ∧ q < offset sz j + sz j := by
  induction n generalizing q with
  | zero => simp [offset] at hq
  | succ n ih =>
    simp only [offset] at hq
    by_cases h0 : q < sz 0
    · exact ⟨0, by simp [offset_zero], by simp [offset_zero]; exact h0⟩
    · obtain ⟨j, hj1, hj2⟩ := ih (fun i => sz i.succ) (q := q - sz 0) (by omega)
      refine ⟨j.succ, ?_, ?_⟩ <;> simp only [Fin.val_succ, offset] <;> omega

theorem sum_map_finRange {n : Nat} (sz : Fin n → Nat) :
    ((List.finRange n).map sz).sum = offset sz n := by
  induction n with
  | zero => simp [offset]
  | succ n ih =>
    have := ih (fun i => sz i.succ)
    simp only [List.finRange_succ, List.map_cons, List.map_map, List.sum_cons, offset] at this ⊢
    rw [← this]; rfl

theorem length_flatMap_finRange {α : Type _} {n : Nat} (f : Fin n → List α) :
    ((List.finRange n).flatMap f).length = offset (fun i => (f i).length) n := by
  rw [List.length_flatMap]; exact sum_map_finRange _

theorem getElem?_flatMap_finRange {α : Type _} {n : Nat} (f : Fin n → List α) (j : Fin n) (k : Nat)
    (hk : k < (f j).length) :
    ((List.finRange n).flatMap f)[offset (fun i => (f i).length) j + k]? = (f j)[k]? := by
  induction n with
  | zero => exact j.elim0
  | succ n ih =>
    rw [List.finRange_succ, List.flatMap_cons, List.flatMap_map]
    obtain ⟨j, hj⟩ := j
    cases j with
    | zero =>
      simp only [offset_zero, Nat.zero_add]
      exact List.getElem?_append_left hk
    | succ j =>
      simp only [offset]
      rw [List.getElem?_append_right (by omega)]
      have := ih (fun i => f i.succ) ⟨j, by omega⟩ hk
      simp only at this
      rw [show (f 0).length + offset (fun i => (f i.succ).length) j + k - (f 0).length =
        offset (fun i => (f i.succ).length) j + k by omega, this]
      rfl

/-! ## Tokens -/

/-- The interface of the token of an instance with interface `I`: no value
methods, and an action method of type `unit` for each of `I`'s action
methods, with its name and clock. -/
def tokenIface (I : Interface) : Interface where
  values := []
  actions := I.actions.map fun a => { a with arg := .unit }

/-- The token's body: no rules, every action method `skip`. -/
def tokenBody (I : Interface) : Body [] where
  iface := tokenIface I
  rules := []
  values m := m.elim0
  actions _ := .skip
  schedule _ := []

/-- The token of a former sub-instance with interface `I`: a node without
children whose action methods do nothing. The flattening calls it before
the body of each of the sub-instance's action methods, so that a second
action call on the sub-instance in one rule or method is a second call on
its token, which both semantics reject (Fjfj's α). -/
def Module.token (I : Interface) : Module (tokenIface I) := .node (tokenBody I) fun j => j.elim0

/-! ## Leaves -/

/-- A module with its interface: a leaf of a flat module, or any module
moved from one place to another. -/
abbrev SomeModule : Type := Σ I : Interface, Module I

namespace Module

/-- The leaves of a tree as instances of a flat module, named after
`name`, the tree's own name, in order: a register, a memory or an extern
is itself; a node is its children's leaves, named `name.child...`, then
its token, `name.tok`. -/
def leafOf (name : String) : {I : Interface} → Module I → List (String × SomeModule)
  | _, reg r => [(name, ⟨_, reg r⟩)]
  | _, mem m => [(name, ⟨_, mem m⟩)]
  | _, extern e I => [(name, ⟨_, extern e I⟩)]
  | _, @node S body children =>
    (List.finRange S.length).flatMap (fun j => (children j).leafOf (name ++ "." ++ S[j].1)) ++
      [(name ++ ".tok", ⟨_, token body.iface⟩)]

/-- `leafOf` without the names (`leafOf_snd`). Its length is the tree's
`Module.size`. -/
def leaves : {I : Interface} → Module I → List SomeModule
  | _, reg r => [⟨_, reg r⟩]
  | _, mem m => [⟨_, mem m⟩]
  | _, extern e I => [⟨_, extern e I⟩]
  | _, @node S body children =>
    (List.finRange S.length).flatMap (fun j => (children j).leaves) ++ [⟨_, token body.iface⟩]

/-- The number of rules of the nodes of a tree, the length of its rules in
the flat module (`Module.flatRules`). -/
def ruleCount : {I : Interface} → Module I → Nat
  | _, reg _ => 0
  | _, mem _ => 0
  | _, extern _ _ => 0
  | _, @node S body children =>
    body.rules.length + ((List.finRange S.length).map fun j => (children j).ruleCount).sum

theorem leafOf_snd (name : String) {I : Interface} (M : Module I) :
    (M.leafOf name).map Prod.snd = M.leaves := by
  induction M generalizing name with
  | reg r => rfl
  | mem m => rfl
  | extern e I => rfl
  | node body children ih =>
    simp only [leafOf, leaves, List.map_append, List.map_flatMap, ih]
    rfl

theorem length_leaves {I : Interface} (M : Module I) : M.leaves.length = M.size := by
  induction M with
  | reg r => rfl
  | mem m => rfl
  | extern e I => rfl
  | node body children ih =>
    simp only [leaves, size, List.length_append, length_flatMap_finRange, ih, sum_map_finRange]
    rfl

theorem length_leafOf (name : String) {I : Interface} (M : Module I) :
    (M.leafOf name).length = M.size := by
  rw [← length_leaves, ← leafOf_snd name, List.length_map]

end Module

/-! ## Translating calls -/

/-- How to translate the calls of an instance with interface `I` into code
over the scope `T`. -/
structure CallTr (T : Scope) (I : Interface) where
  /-- A call of value method `m` with the argument, already translated. -/
  value : (m : Fin I.values.length) → {Γ : Ctx} → Action T Γ I.values[m].arg →
    Action T Γ I.values[m].ret
  /-- A call of action method `m` with the argument, already translated. -/
  action : (m : Fin I.actions.length) → {Γ : Ctx} → Action T Γ I.actions[m].arg →
    Action T Γ .unit

namespace Action

variable {S T : Scope}

/-- `a` with every call of an instance `j` of `S` translated by `tr j`,
as code over the scope `T`; everything else is kept. -/
def inline (tr : (j : Fin S.length) → CallTr T S[j].2) : {Γ : Ctx} → {τ : Ty} →
    Action S Γ τ → Action T Γ τ
  | _, _, .const v => .const v
  | _, _, .var x => .var x
  | _, _, .abort => .abort
  | _, _, .let_ x e body => .let_ x (inline tr e) (inline tr body)
  | _, _, .seq a b => .seq (inline tr a) (inline tr b)
  | _, _, .ite c t e => .ite (inline tr c) (inline tr t) (inline tr e)
  | _, _, .unop op a => .unop op (inline tr a)
  | _, _, .binop op a b => .binop op (inline tr a) (inline tr b)
  | _, _, .callValue j m arg => (tr j).value m (inline tr arg)
  | _, _, .callAction j m arg => (tr j).action m (inline tr arg)

/-- `a` with every action call replaced by `abort`: what a value method
body means where it is inlined, since a value method that makes an action
call fails in both semantics. -/
def readOnly : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Action S Γ τ
  | _, _, .const v => .const v
  | _, _, .var x => .var x
  | _, _, .abort => .abort
  | _, _, .let_ x e body => .let_ x (readOnly e) (readOnly body)
  | _, _, .seq a b => .seq (readOnly a) (readOnly b)
  | _, _, .ite c t e => .ite (readOnly c) (readOnly t) (readOnly e)
  | _, _, .unop op a => .unop op (readOnly a)
  | _, _, .binop op a b => .binop op (readOnly a) (readOnly b)
  | _, _, .callValue j m arg => .callValue j m (readOnly arg)
  | _, _, .callAction _ _ _ => .abort

/-- `callValue i m arg` for an instance whose interface is `I` by `h`,
with the method and the argument at `I`'s types. -/
def callValueAs {Γ : Ctx} (i : Fin S.length) {I : Interface} (h : S[i].2 = I)
    (m : Fin I.values.length) (arg : Action S Γ I.values[m].arg) : Action S Γ I.values[m].ret :=
  match I, h, m, arg with
  | _, rfl, m, arg => .callValue i m arg

/-- `callAction i m arg` for an instance whose interface is `I` by `h`. -/
def callActionAs {Γ : Ctx} (i : Fin S.length) {I : Interface} (h : S[i].2 = I)
    (m : Fin I.actions.length) (arg : Action S Γ I.actions[m].arg) : Action S Γ .unit :=
  match I, h, m, arg with
  | _, rfl, m, arg => .callAction i m arg

end Action

/-- A variable of `Δ` as one of `Δ ++ Γ`: the same position. -/
def Var.weakenTail {Γ : Ctx} : {Δ : Ctx} → {τ : Ty} → Var Δ τ → Var (Δ ++ Γ) τ
  | _, _, .here => .here
  | _, _, .there x => .there x.weakenTail

/-- An environment for `Δ` followed by one for `Γ`. -/
def Env.append {Γ : Ctx} : {Δ : Ctx} → Env Δ → Env Γ → Env (Δ ++ Γ)
  | _, .nil, ρ => ρ
  | _, .cons v ρ₁, ρ => .cons v (ρ₁.append ρ)

/-- `a`, over the variables `Δ`, as code over `Δ ++ Γ`: a method body,
whose only variable is `arg`, moved into a caller's context `Γ` under a
binder of `arg`. Variables keep their positions; the caller's are out of
reach. -/
def Action.weakenTail {S : Scope} {Γ : Ctx} : {Δ : Ctx} → {τ : Ty} → Action S Δ τ →
    Action S (Δ ++ Γ) τ
  | _, _, .const v => .const v
  | _, _, .var x => .var x.weakenTail
  | _, _, .abort => .abort
  | _, _, .let_ x e body => .let_ x e.weakenTail body.weakenTail
  | _, _, .seq a b => .seq a.weakenTail b.weakenTail
  | _, _, .ite c t e => .ite c.weakenTail t.weakenTail e.weakenTail
  | _, _, .unop op a => .unop op a.weakenTail
  | _, _, .binop op a b => .binop op a.weakenTail b.weakenTail
  | _, _, .callValue j m arg => .callValue j m arg.weakenTail
  | _, _, .callAction j m arg => .callAction j m arg.weakenTail

namespace CallTr

variable {T : Scope}

/-- The translation of the calls of a leaf placed at position `p` of `T`:
the same call of the instance at `p`. It is `abort` if `p` is not a
place of an instance with interface `I`, which never happens where
`flatten` uses it (`Placed`). -/
def leafAt (T : Scope) (I : Interface) (p : Nat) : CallTr T I where
  value m {_} arg :=
    if hp : p < T.length then
      if h : T[p].2 = I then .callValueAs ⟨p, hp⟩ h m arg else .abort
    else .abort
  action m {_} arg :=
    if hp : p < T.length then
      if h : T[p].2 = I then .callActionAs ⟨p, hp⟩ h m arg else .abort
    else .abort

theorem tokenIface_actions_length (I : Interface) :
    (tokenIface I).actions.length = I.actions.length := by
  simp [tokenIface]

/-- The call of the token at `p` for action method `m` of an instance with
interface `I`, with unit's value; `abort` if there is no such token. -/
def tokenCall (T : Scope) (I : Interface) (p : Nat) (m : Fin I.actions.length) {Γ : Ctx} :
    Action T Γ .unit :=
  if hp : p < T.length then
    if h : T[p].2 = tokenIface I then
      .callAction ⟨p, hp⟩
        ⟨m.val, by
          have h' : T[(⟨p, hp⟩ : Fin T.length)].2 = tokenIface I := h
          rw [h', tokenIface_actions_length]; exact m.isLt⟩
        (.const 0)
    else .abort
  else .abort

/-- The translation of the calls of a node child with interface `I`, whose
inlined method bodies are `values` and `actions` and whose token is at
`tok`: bind the argument to `arg` and run the body, read-only for a value
method, after a call of the token for an action method. -/
def inlined (T : Scope) (I : Interface) (tok : Nat)
    (values : (m : Fin I.values.length) → Action T [("arg", I.values[m].arg)] I.values[m].ret)
    (actions : (m : Fin I.actions.length) → Action T [("arg", I.actions[m].arg)] .unit) :
    CallTr T I where
  value m {_} arg := .let_ "arg" arg (values m).readOnly.weakenTail
  action m {_} arg := .let_ "arg" arg (.seq (tokenCall T I tok m) (actions m).weakenTail)

/-- The translation of the calls of an instance at position `p` of `T`,
whose interface is `I` by `h`: the same call there. -/
def moved {T : Scope} {I : Interface} (p : Fin T.length) (h : T[p].2 = I) : CallTr T I where
  value m {_} arg := .callValueAs p h m arg
  action m {_} arg := .callActionAs p h m arg

end CallTr

/-- `a` with its instances moved along `f`, which keeps their interfaces
(`h`): `inline` where every instance is a leaf. -/
def Action.rename {S T : Scope} (f : Fin S.length → Fin T.length) (h : ∀ j, T[f j].2 = S[j].2)
    {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) : Action T Γ τ :=
  a.inline fun j => .moved (f j) (h j)

namespace Module

/-- Where child `j`'s leaves start among those of a node's children. -/
abbrev childStart {S : Scope} (children : (j : Fin S.length) → Module S[j].2) (j : Fin S.length) :
    Nat :=
  offset (fun k => (children k).size) j

/-- How many leaves a node's children have together; the node's token
comes after them. -/
abbrev childTotal {S : Scope} (children : (j : Fin S.length) → Module S[j].2) : Nat :=
  offset (fun k => (children k).size) S.length

/-- How calls of `M`, whose leaves are placed at `o` in `T`, are
translated: at a leaf `CallTr.leafAt`, at a node `CallTr.inlined` with the
node's method bodies translated in turn. -/
def callTr (T : Scope) : {I : Interface} → Module I → Nat → CallTr T I
  | _, reg r, o => .leafAt T r.iface o
  | _, mem m, o => .leafAt T m.iface o
  | _, extern _ I, o => .leafAt T I o
  | _, @node S body children, o =>
    .inlined T body.iface (o + childTotal children)
      (fun m => (body.values m).inline fun j => (children j).callTr T (o + childStart children j))
      (fun m => (body.actions m).inline fun j => (children j).callTr T (o + childStart children j))

/-- The call translations of the children of a node at `o`. -/
abbrev childTr (T : Scope) {S : Scope} (children : (j : Fin S.length) → Module S[j].2) (o : Nat) :
    (j : Fin S.length) → CallTr T S[j].2 :=
  fun j => (children j).callTr T (o + childStart children j)

/-- The rules of the nodes of a tree at path `path` whose leaves start at
`o` in `T`, as rules of the flat module: a node's own rules, named with
their path (`q.rule`) and translated, then its children's, in order. -/
def flatRules (T : Scope) : {I : Interface} → Module I → List String → Nat → List (Rule T)
  | _, reg _, _, _ => []
  | _, mem _, _, _ => []
  | _, extern _ _, _, _ => []
  | _, @node S body children, path, o =>
    body.rules.map (fun r =>
        { name := String.intercalate "." (path ++ [r.name]), clock := r.clock,
          body := r.body.inline fun j => (children j).callTr T (o + childStart children j) }) ++
      (List.finRange S.length).flatMap fun j =>
        (children j).flatRules T (path ++ [S[j].1]) (o + childStart children j)

/-- The schedule item running rule `k`, if there is one. -/
def ruleItem {T : Scope} {I : Interface} (n k : Nat) : List (SchedItem T I n) :=
  if h : k < n then [.rule ⟨k, h⟩] else []

/-- Where child `j`'s rules start among those of a node's subtree. -/
abbrev childRuleStart {S : Scope} (body : Body S) (children : (j : Fin S.length) → Module S[j].2)
    (j : Fin S.length) : Nat :=
  body.rules.length + offset (fun k => (children k).ruleCount) j

/-- The items of the flat module's schedule that stand for one item of a
node's schedule, given those standing for the schedule of each child:
the node's rule `i`, whose rules start at `ro`, is the flat module's rule
`ro + i`; `inst j` is the child's items; the environment's `value` and
`action` items are ignored below the top, as the cycle semantics ignores
them. -/
def subItems {S T : Scope} {I₀ : Interface} {n : Nat} {body : Body S} (ro : Nat)
    (sched : Fin S.length → List (SchedItem T I₀ n)) :
    SchedItem S body.iface body.rules.length → List (SchedItem T I₀ n)
  | .rule i => ruleItem n (ro + i.val)
  | .inst j => sched j
  | .value _ => []
  | .action _ => []

/-- The schedule of a subtree for clock `c`, as items of the flat module
whose rules are `n` and interface `I₀`, the subtree's rules starting at
`ro`. -/
def subSchedule (T : Scope) (I₀ : Interface) (n : Nat) (c : String) :
    {I : Interface} → Module I → Nat → List (SchedItem T I₀ n)
  | _, reg _, _ => []
  | _, mem _, _ => []
  | _, extern _ _, _ => []
  | _, @node S body children, ro =>
    (body.schedule c).flatMap (subItems ro fun j =>
      (children j).subSchedule T I₀ n c (ro + childRuleStart body children j))

/-- The items of the flat module's schedule that stand for one item of the
top node's: as `subItems` from rule 0, but the environment's `value` and
`action` items are kept. -/
def topItems {S T : Scope} {n : Nat} {body : Body S}
    (sched : Fin S.length → List (SchedItem T body.iface n)) :
    SchedItem S body.iface body.rules.length → List (SchedItem T body.iface n)
  | .rule i => ruleItem n i.val
  | .inst j => sched j
  | .value m => [.value m]
  | .action m => [.action m]

end Module

/-- The leaves of a node's children, in order: the flat module's children
with their names. -/
def flatLeaves {S : Scope} (children : (j : Fin S.length) → Module S[j].2) : List (String × SomeModule) :=
  (List.finRange S.length).flatMap fun j => (children j).leafOf S[j].1

/-- The scope of a list of named leaves. -/
def leafScope (ls : List (String × SomeModule)) : Scope := ls.map fun e => (e.1, e.2.1)

/-- A list of named leaves as `Children` of a node over its scope. -/
def leafChildren : (ls : List (String × SomeModule)) → Children (leafScope ls)
  | [] => .nil
  | e :: es => .cons e.1 e.2.2 (leafChildren es)

/-- The scope of the flat module of a node with `children`. -/
abbrev flatScope {S : Scope} (children : (j : Fin S.length) → Module S[j].2) : Scope :=
  leafScope (flatLeaves children)

/-- The leaves of a node's children as the children of the flat module. -/
abbrev flatChildren {S : Scope} (children : (j : Fin S.length) → Module S[j].2) :
    (k : Fin (flatScope children).length) → Module (flatScope children)[k].2 :=
  (leafChildren (flatLeaves children)).get

/-- The rules of the flat module of a node. -/
abbrev flatRulesOf {S : Scope} (body : Body S) (children : (j : Fin S.length) → Module S[j].2) :
    List (Rule (flatScope children)) :=
  (Module.node body children).flatRules (flatScope children) [] 0

/-- The body of the flat module of a node: the node's interface, the
rules of the tree, the method bodies inlined, and the schedules with the
children's spliced in. The scope, the rules and their number are computed
once, not again at every call of a method or a schedule. -/
def flatBody {S : Scope} (body : Body S) (children : (j : Fin S.length) → Module S[j].2) :
    Body (flatScope children) :=
  let T := flatScope children
  let rules := flatRulesOf body children
  let n := rules.length
  let tr := Module.childTr T children 0
  { iface := body.iface
    rules := rules
    values m := (body.values m).inline tr
    actions m := (body.actions m).inline tr
    schedule c := (body.schedule c).flatMap (Module.topItems fun j =>
      (children j).subSchedule T body.iface n c (Module.childRuleStart body children j)) }

/-- A module as one node whose children are leaves, with the same
interface and meaning (`Design.flatten_tick`, `Design.flatten_denot`). A
register, a memory or an extern is already flat. -/
def Module.flatten : {I : Interface} → Module I → Module I
  | _, reg r => reg r
  | _, mem m => mem m
  | _, extern e I => extern e I
  | _, node body children => node (flatBody body children) (flatChildren children)

/-- A design with its top module flattened. -/
def Design.flatten (D : Design) : Design := { D with top := D.top.flatten }

/-! ## The leaves as children -/

theorem length_leafScope (ls : List (String × SomeModule)) : (leafScope ls).length = ls.length := by
  simp [leafScope]

/-- The child at `k` of the leaves as children is the `k`th leaf. -/
theorem leafChildren_get : (ls : List (String × SomeModule)) → (k : Fin (leafScope ls).length) →
    (⟨_, (leafChildren ls).get k⟩ : SomeModule) = (ls[k.val]'(by simpa [leafScope] using k.isLt)).2
  | [], k => k.elim0
  | _ :: _, ⟨0, _⟩ => rfl
  | _ :: es, ⟨k + 1, h⟩ => leafChildren_get es ⟨k, Nat.lt_of_succ_lt_succ h⟩

theorem flatLeaves_snd {S : Scope} (children : (j : Fin S.length) → Module S[j].2) :
    (flatLeaves children).map Prod.snd =
      (List.finRange S.length).flatMap fun j => (children j).leaves := by
  simp only [flatLeaves, List.map_flatMap, Module.leafOf_snd]

theorem length_flatLeaves {S : Scope} (children : (j : Fin S.length) → Module S[j].2) :
    (flatLeaves children).length = Module.childTotal children := by
  rw [← List.length_map (f := Prod.snd), flatLeaves_snd, length_flatMap_finRange]
  simp only [Module.length_leaves]

theorem length_flatScope {S : Scope} (children : (j : Fin S.length) → Module S[j].2) :
    (flatScope children).length = Module.childTotal children := by
  rw [length_leafScope, length_flatLeaves]

/-! ## Flat modules -/

namespace Module

/-- Whether a module has no sub-instances: a register, a memory, an extern,
or a node over the empty scope, such as a token. -/
def isAtom : {I : Interface} → Module I → Bool
  | _, reg _ => true
  | _, mem _ => true
  | _, extern _ _ => true
  | _, @node S _ _ => S.isEmpty

/-- Whether a module is flat (`Module.IsFlat`). -/
def isFlat : {I : Interface} → Module I → Bool
  | _, reg _ => true
  | _, mem _ => true
  | _, extern _ _ => true
  | _, @node S _ children => (List.finRange S.length).all fun j => (children j).isAtom

/-- A module is flat: a leaf, or a node whose children have no children
themselves (`Module.isAtom`). -/
def IsFlat {I : Interface} (M : Module I) : Prop := M.isFlat = true

/-- Flatness is decided by `isFlat`. -/
instance {I : Interface} (M : Module I) : Decidable M.IsFlat := inferInstanceAs (Decidable (_ = _))

theorem leaves_isAtom {I : Interface} (M : Module I) : ∀ x ∈ M.leaves, x.2.isAtom = true := by
  induction M with
  | reg r => simp [leaves, isAtom]
  | mem m => simp [leaves, isAtom]
  | extern e I => simp [leaves, isAtom]
  | node body children ih =>
    simp only [leaves, List.mem_append, List.mem_flatMap, List.mem_finRange, true_and,
      List.mem_singleton]
    rintro x (⟨j, hx⟩ | rfl)
    · exact ih j x hx
    · rfl

theorem flatten_isFlat {I : Interface} (M : Module I) : M.flatten.IsFlat := by
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e I => rfl
  | node body children =>
    simp only [IsFlat, flatten, isFlat, List.all_eq_true, List.mem_finRange, true_implies]
    intro k
    have h := congrArg (fun x : SomeModule => x.2.isAtom) (leafChildren_get (flatLeaves children) k)
    simp only at h
    rw [h]
    have hmem :
        (flatLeaves children)[k.val]'(by simpa [leafScope] using k.isLt) ∈ flatLeaves children :=
      List.getElem_mem _
    have hsnd := List.mem_map_of_mem (f := Prod.snd) hmem
    rw [flatLeaves_snd] at hsnd
    simp only [List.mem_flatMap, List.mem_finRange, true_and] at hsnd
    obtain ⟨j, hj⟩ := hsnd
    exact leaves_isAtom (children j) _ hj

end Module

theorem Module.size_node {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) :
    (node body children).size = childTotal children + 1 := by
  simp only [size, sum_map_finRange]

theorem Module.size_pos {I : Interface} (M : Module I) : 0 < M.size := by
  cases M <;> simp [Module.size]

theorem Module.childStart_add_le {S : Scope} (children : (j : Fin S.length) → Module S[j].2)
    (j : Fin S.length) : childStart children j + (children j).size ≤ childTotal children :=
  offset_le_total _ j

/-! ## Placement of a tree among the leaves of a flat module -/

section Placement

variable {T : Scope} (ch : (p : Fin T.length) → Module T[p].2)

/-- `Placed ch M o`: the leaves of `M` are those of the flat module `ch`
from position `o` on. -/
def Placed : {I : Interface} → Module I → Nat → Prop
  | _, .reg r, o => o < T.length ∧ ∀ h : o < T.length, (⟨_, ch ⟨o, h⟩⟩ : SomeModule) = ⟨_, .reg r⟩
  | _, .mem m, o => o < T.length ∧ ∀ h : o < T.length, (⟨_, ch ⟨o, h⟩⟩ : SomeModule) = ⟨_, .mem m⟩
  | _, .extern e I, o =>
    o < T.length ∧ ∀ h : o < T.length, (⟨_, ch ⟨o, h⟩⟩ : SomeModule) = ⟨_, .extern e I⟩
  | _, @Module.node S body children, o =>
    (∀ j, Placed (children j) (o + Module.childStart children j)) ∧
      o + Module.childTotal children < T.length ∧
        ∀ h : o + Module.childTotal children < T.length,
          (⟨_, ch ⟨_, h⟩⟩ : SomeModule) = ⟨_, Module.token body.iface⟩

/-- The leaf at a position does not depend on how the position is written. -/
theorem leafAt_congr {a b : Nat} (h : a = b) (ha : a < T.length) (hb : b < T.length) :
    (⟨_, ch ⟨a, ha⟩⟩ : SomeModule) = ⟨_, ch ⟨b, hb⟩⟩ := by
  subst h; rfl

/-- The leaves of a node: those of child `j` from where it starts. -/
theorem leaves_node_child {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (j : Fin S.length) (k : Nat)
    (hk : k < (children j).size) :
    (Module.node body children).leaves[Module.childStart children j + k]? =
      (children j).leaves[k]? := by
  have hb := Module.childStart_add_le children j
  simp only [Module.leaves]
  rw [List.getElem?_append_left (by
    rw [length_flatMap_finRange]; simp only [Module.length_leaves, Module.childTotal] at hb ⊢
    omega)]
  have := getElem?_flatMap_finRange (fun i => (children i).leaves) j k (by
    rw [Module.length_leaves]; exact hk)
  simp only [Module.length_leaves] at this
  exact this

/-- The last leaf of a node is its token. -/
theorem leaves_node_token {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) :
    (Module.node body children).leaves[Module.childTotal children]? =
      some ⟨_, Module.token body.iface⟩ := by
  simp only [Module.leaves]
  rw [List.getElem?_append_right (by
    rw [length_flatMap_finRange]; simp only [Module.length_leaves, Module.childTotal]; omega)]
  simp only [length_flatMap_finRange, Module.length_leaves, Module.childTotal, Nat.sub_self,
    List.getElem?_cons_zero]

/-- A tree is placed where its leaves are. -/
theorem placed_of_leaves {I : Interface} (M : Module I) (o : Nat)
    (h : ∀ k, (hk : k < M.size) → ∃ hp : o + k < T.length,
      some (⟨_, ch ⟨o + k, hp⟩⟩ : SomeModule) = M.leaves[k]?) : Placed ch M o := by
  induction M generalizing o with
  | reg r => obtain ⟨hp, he⟩ := h 0 (by simp [Module.size]); exact ⟨hp, fun _ => Option.some.inj he⟩
  | mem m => obtain ⟨hp, he⟩ := h 0 (by simp [Module.size]); exact ⟨hp, fun _ => Option.some.inj he⟩
  | extern e I =>
    obtain ⟨hp, he⟩ := h 0 (by simp [Module.size]); exact ⟨hp, fun _ => Option.some.inj he⟩
  | node body children ih =>
    have hsize := Module.size_node body children
    refine ⟨fun j => ih j _ fun k hk => ?_, ?_⟩
    · have hb := Module.childStart_add_le children j
      obtain ⟨hp, he⟩ := h (Module.childStart children j + k) (by omega)
      refine ⟨by omega, ?_⟩
      rw [leaves_node_child body children j k hk] at he
      rw [← he]; exact congrArg some (leafAt_congr ch (by omega) _ _)
    · obtain ⟨hp, he⟩ := h (Module.childTotal children) (by omega)
      refine ⟨hp, fun _ => ?_⟩
      rw [leaves_node_token] at he
      exact Option.some.inj he

end Placement

/-- The children of a node are placed among its flat leaves. -/
theorem placed_children {S : Scope} (children : (j : Fin S.length) → Module S[j].2)
    (j : Fin S.length) :
    Placed (leafChildren (flatLeaves children)).get (children j)
      (Module.childStart children j) := by
  apply placed_of_leaves
  intro k hk
  have hlen := length_flatLeaves children
  have hb := Module.childStart_add_le children j
  refine ⟨by rw [length_leafScope]; omega, ?_⟩
  rw [leafChildren_get]
  have h1 : ((flatLeaves children).map Prod.snd)[Module.childStart children j + k]? =
      (children j).leaves[k]? := by
    rw [flatLeaves_snd]
    have := getElem?_flatMap_finRange (fun i => (children i).leaves) j k
      (by rw [Module.length_leaves]; exact hk)
    simp only [Module.length_leaves] at this
    exact this
  rw [List.getElem?_map, List.getElem?_eq_getElem (by omega)] at h1
  exact h1

/-! ## Values at the leaves -/

/-- A value of a family over leaves, moved along an equality of leaves. -/
def leafCast {F : SomeModule → Type} {x y : SomeModule} (h : x = y) (v : F x) : F y := h ▸ v

theorem leafCast_heq {F : SomeModule → Type} {x y : SomeModule} (h : x = y) (v : F x) :
    HEq (leafCast h v) v := by
  subst h; rfl

/-- `xs` then `tail`, read in block `j` of `xs`. -/
theorem getElem?_flatMap_append {α : Type _} {n : Nat} (f : Fin n → List α) (sz : Fin n → Nat)
    (hsz : ∀ i, (f i).length = sz i) (tail : List α) (j : Fin n) (k : Nat) (hk : k < sz j) :
    ((List.finRange n).flatMap f ++ tail)[offset sz j + k]? = (f j)[k]? := by
  have hf : (fun i => (f i).length) = sz := funext hsz
  have hb := offset_le_total sz j
  rw [List.getElem?_append_left (by rw [length_flatMap_finRange, hf]; omega)]
  have := getElem?_flatMap_finRange f j k (by rw [hsz]; exact hk)
  rw [hf] at this
  exact this

section Values

variable {T : Scope} (ch : (p : Fin T.length) → Module T[p].2)
  (F : {I : Interface} → Module I → Type)
  (split : {S : Scope} → {body : Body S} → {children : (j : Fin S.length) → Module S[j].2} →
    F (.node body children) → (j : Fin S.length) → F (children j))

/-- `ValAt ch F split V M o s`: the values `V` of the leaves of the flat
module hold, from position `o` on, the value `s` of `M`, leaf by leaf. -/
def ValAt (V : (p : Fin T.length) → F (ch p)) : {I : Interface} → (M : Module I) → Nat → F M → Prop
  | _, .reg _, o, s => ∀ p : Fin T.length, p.val = o → HEq (V p) s
  | _, .mem _, o, s => ∀ p : Fin T.length, p.val = o → HEq (V p) s
  | _, .extern _ _, o, s => ∀ p : Fin T.length, p.val = o → HEq (V p) s
  | _, @Module.node S _ children, o, s =>
    ∀ j, ValAt V (children j) (o + Module.childStart children j) (split s j)

/-- The leaves of a tree with their values, in order. -/
def leafVals (tok : (I : Interface) → F (Module.token I)) :
    {I : Interface} → (M : Module I) → F M → List (Σ x : SomeModule, F x.2)
  | _, .reg r, s => [⟨⟨_, .reg r⟩, s⟩]
  | _, .mem m, s => [⟨⟨_, .mem m⟩, s⟩]
  | _, .extern e I, s => [⟨⟨_, .extern e I⟩, s⟩]
  | _, @Module.node S body children, s =>
    (List.finRange S.length).flatMap (fun j => leafVals tok (children j) (split s j)) ++
      [⟨⟨_, Module.token body.iface⟩, tok body.iface⟩]

variable {ch F split}

/-- Only the values in the block of `M` matter. -/
theorem ValAt.frame {V V' : (p : Fin T.length) → F (ch p)} {I : Interface} {M : Module I} {o : Nat}
    {s : F M} (h : ValAt ch F split V M o s)
    (hf : ∀ p : Fin T.length, o ≤ p.val → p.val < o + M.size → V' p = V p) :
    ValAt ch F split V' M o s := by
  induction M generalizing o with
  | reg r => intro p hp; rw [hf p (by omega) (by simp [Module.size]; omega)]; exact h p hp
  | mem m => intro p hp; rw [hf p (by omega) (by simp [Module.size]; omega)]; exact h p hp
  | extern e I => intro p hp; rw [hf p (by omega) (by simp [Module.size]; omega)]; exact h p hp
  | node body children ih =>
    intro j
    have hb := Module.childStart_add_le children j
    have hs := Module.size_node body children
    exact ih j (h j) fun p h1 h2 => hf p (by omega) (by omega)

/-- A value of a token's family is unique. -/
theorem token_unique (tok : ∀ (I : Interface) (a b : F (Module.token I)), a = b) {I : Interface}
    {x : SomeModule} (hx : x = ⟨_, Module.token I⟩) (a b : F x.2) : a = b := by
  subst hx; exact tok I a b

/-- The values of the block of a placed tree are determined by its value. -/
theorem ValAt.unique (tok : ∀ (I : Interface) (a b : F (Module.token I)), a = b)
    {V V' : (p : Fin T.length) → F (ch p)} {I : Interface} {M : Module I} {o : Nat} {s : F M}
    (hpl : Placed ch M o) (h : ValAt ch F split V M o s) (h' : ValAt ch F split V' M o s) :
    ∀ p : Fin T.length, o ≤ p.val → p.val < o + M.size → V p = V' p := by
  induction M generalizing o with
  | reg r =>
    intro p h1 h2; simp [Module.size] at h2
    exact eq_of_heq ((h p (by omega)).trans (h' p (by omega)).symm)
  | mem m =>
    intro p h1 h2; simp [Module.size] at h2
    exact eq_of_heq ((h p (by omega)).trans (h' p (by omega)).symm)
  | extern e I =>
    intro p h1 h2; simp [Module.size] at h2
    exact eq_of_heq ((h p (by omega)).trans (h' p (by omega)).symm)
  | node body children ih =>
    intro p h1 h2
    rw [Module.size_node] at h2
    by_cases hc : p.val - o < Module.childTotal children
    · obtain ⟨j, hj1, hj2⟩ := exists_block (fun k => (children k).size) hc
      exact ih j (hpl.1 j) (h j) (h' j) p (by simp only [Module.childStart]; omega)
        (by simp only [Module.childStart]; omega)
    · obtain ⟨hp, ht⟩ := hpl.2
      have ht := ht hp
      have hpeq : p = ⟨o + Module.childTotal children, hp⟩ :=
        Fin.ext (show p.val = o + Module.childTotal children by omega)
      subst hpeq
      exact token_unique tok ht _ _

theorem leafVals_fst (tok : (I : Interface) → F (Module.token I)) {I : Interface}
    (M : Module I) (s : F M) : (leafVals F split tok M s).map Sigma.fst = M.leaves := by
  induction M with
  | reg r => rfl
  | mem m => rfl
  | extern e I => rfl
  | node body children ih =>
    simp only [leafVals, Module.leaves, List.map_append, List.map_flatMap, ih]
    rfl

theorem length_leafVals (tok : (I : Interface) → F (Module.token I)) {I : Interface}
    (M : Module I) (s : F M) : (leafVals F split tok M s).length = M.size := by
  rw [← List.length_map (f := Sigma.fst), leafVals_fst, Module.length_leaves]

/-- A tree's value is at its leaves. -/
theorem valAt_of_leafVals (tok : (I : Interface) → F (Module.token I))
    {V : (p : Fin T.length) → F (ch p)} {I : Interface} (M : Module I) (o : Nat) (s : F M)
    (h : ∀ k (p : Fin T.length), p.val = o + k → ∀ x, (leafVals F split tok M s)[k]? = some x →
      HEq (V p) x.2) : ValAt ch F split V M o s := by
  induction M generalizing o with
  | reg r => intro p hp; exact h 0 p hp _ rfl
  | mem m => intro p hp; exact h 0 p hp _ rfl
  | extern e I => intro p hp; exact h 0 p hp _ rfl
  | node body children ih =>
    intro j
    apply ih j
    intro k p hp x hx
    have hk : k < (children j).size := by
      rw [← length_leafVals (split := split) tok (children j) (split s j)]
      exact (List.getElem?_eq_some_iff.mp hx).1
    refine h (Module.childStart children j + k) p (by omega) x ?_
    simp only [leafVals]
    rw [getElem?_flatMap_append _ (fun i => (children i).size)
      (fun i => length_leafVals (split := split) tok (children i) _) _ j k hk]
    exact hx

end Values

/-! ## States and logs of the flat module -/

section Flat

variable {S : Scope} (children : (j : Fin S.length) → Module S[j].2)

/-- The leaves of a node's children with their values `R`, in order. -/
abbrev flatVals (F : {I : Interface} → Module I → Type)
    (split : {S : Scope} → {body : Body S} → {children : (j : Fin S.length) → Module S[j].2} →
      F (.node body children) → (j : Fin S.length) → F (children j))
    (tok : (I : Interface) → F (Module.token I)) (R : (j : Fin S.length) → F (children j)) :
    List (Σ x : SomeModule, F x.2) :=
  (List.finRange S.length).flatMap fun j => leafVals F split tok (children j) (R j)

theorem flatVals_fst (F : {I : Interface} → Module I → Type)
    (split : {S : Scope} → {body : Body S} → {children : (j : Fin S.length) → Module S[j].2} →
      F (.node body children) → (j : Fin S.length) → F (children j))
    (tok : (I : Interface) → F (Module.token I)) (R : (j : Fin S.length) → F (children j)) :
    (flatVals children F split tok R).map Sigma.fst = (flatLeaves children).map Prod.snd := by
  simp only [flatVals, List.map_flatMap, leafVals_fst, flatLeaves_snd]

theorem flatVals_get (F : {I : Interface} → Module I → Type)
    (split : {S : Scope} → {body : Body S} → {children : (j : Fin S.length) → Module S[j].2} →
      F (.node body children) → (j : Fin S.length) → F (children j))
    (tok : (I : Interface) → F (Module.token I)) (R : (j : Fin S.length) → F (children j))
    (k : Fin (flatScope children).length) :
    ∃ hk : k.val < (flatVals children F split tok R).length,
      ((flatVals children F split tok R)[k.val]'hk).1 =
        ⟨_, (leafChildren (flatLeaves children)).get k⟩ := by
  have hlen : (flatVals children F split tok R).length = (flatLeaves children).length := by
    rw [← List.length_map (f := Sigma.fst), flatVals_fst, List.length_map]
  have hk : k.val < (flatVals children F split tok R).length := by
    rw [hlen]; simpa [leafScope] using k.isLt
  refine ⟨hk, ?_⟩
  rw [leafChildren_get]
  have := congrArg (fun l => l[k.val]?) (flatVals_fst children F split tok R)
  simp only [List.getElem?_map, List.getElem?_eq_getElem hk,
    List.getElem?_eq_getElem (show k.val < (flatLeaves children).length by omega),
    Option.map_some, Option.some.injEq] at this
  exact this

/-- The value of a node's flat module whose leaves hold the values `R` of
the node's children, each cast to its place. -/
def flatValOf (F : {I : Interface} → Module I → Type)
    (split : {S : Scope} → {body : Body S} → {children : (j : Fin S.length) → Module S[j].2} →
      F (.node body children) → (j : Fin S.length) → F (children j))
    (tok : (I : Interface) → F (Module.token I)) (R : (j : Fin S.length) → F (children j)) :
    (k : Fin (flatScope children).length) → F ((leafChildren (flatLeaves children)).get k) :=
  fun k =>
    leafCast (F := fun x => F x.2) (flatVals_get children F split tok R k).2
      ((flatVals children F split tok R)[k.val]'(flatVals_get children F split tok R k).1).2

theorem valAt_flatValOf (F : {I : Interface} → Module I → Type)
    (split : {S : Scope} → {body : Body S} → {children : (j : Fin S.length) → Module S[j].2} →
      F (.node body children) → (j : Fin S.length) → F (children j))
    (tok : (I : Interface) → F (Module.token I)) (R : (j : Fin S.length) → F (children j))
    (j : Fin S.length) :
    ValAt (leafChildren (flatLeaves children)).get F split (flatValOf children F split tok R)
      (children j) (Module.childStart children j) (R j) := by
  apply valAt_of_leafVals (split := split) tok
  intro k p hp x hx
  have hk : k < (children j).size := by
    rw [← length_leafVals (split := split) tok (children j) (R j)]
    exact (List.getElem?_eq_some_iff.mp hx).1
  refine (leafCast_heq _ _).trans ?_
  have h1 : (flatVals children F split tok R)[p.val]? = some x := by
    rw [hp, flatVals]
    rw [← List.append_nil ((List.finRange S.length).flatMap _)]
    rw [getElem?_flatMap_append _ (fun i => (children i).size)
      (fun i => length_leafVals (split := split) tok (children i) _) _ j k hk]
    exact hx
  rw [List.getElem?_eq_some_iff] at h1
  obtain ⟨_, h1⟩ := h1
  rw [h1]

end Flat

/-! ## Reading a tree's value back -/

section Read

variable {T : Scope} (ch : (p : Fin T.length) → Module T[p].2)
  {F : {I : Interface} → Module I → Type}

/-- The value of a placed tree, read off the values of the flat module. -/
def readVal
    (merge : {S : Scope} → {body : Body S} → {children : (j : Fin S.length) → Module S[j].2} →
      ((j : Fin S.length) → F (children j)) → F (.node body children))
    (V : (p : Fin T.length) → F (ch p)) :
    {I : Interface} → (M : Module I) → (o : Nat) → Placed ch M o → F M
  | _, .reg _, o, h => leafCast (F := fun x => F x.2) (h.2 h.1) (V ⟨o, h.1⟩)
  | _, .mem _, o, h => leafCast (F := fun x => F x.2) (h.2 h.1) (V ⟨o, h.1⟩)
  | _, .extern _ _, o, h => leafCast (F := fun x => F x.2) (h.2 h.1) (V ⟨o, h.1⟩)
  | _, .node _ children, o, h =>
    merge fun j => readVal merge V (children j) (o + Module.childStart children j) (h.1 j)

variable {merge : {S : Scope} → {body : Body S} → {children : (j : Fin S.length) → Module S[j].2} →
      ((j : Fin S.length) → F (children j)) → F (.node body children)}
variable {split : {S : Scope} → {body : Body S} → {children : (j : Fin S.length) → Module S[j].2} →
    F (.node body children) → (j : Fin S.length) → F (children j)}

theorem readVal_eq
    (hms : ∀ {S : Scope} {body : Body S} {children : (j : Fin S.length) → Module S[j].2}
      (s : F (.node body children)), merge (fun j => split s j) = s)
    {V : (p : Fin T.length) → F (ch p)} {I : Interface} (M : Module I) (o : Nat) (h : Placed ch M o)
    (s : F M) (hv : ValAt ch F split V M o s) : readVal ch merge V M o h = s := by
  induction M generalizing o with
  | reg r => exact eq_of_heq ((leafCast_heq _ _).trans (hv _ rfl))
  | mem m => exact eq_of_heq ((leafCast_heq _ _).trans (hv _ rfl))
  | extern e I => exact eq_of_heq ((leafCast_heq _ _).trans (hv _ rfl))
  | node body children ih =>
    simp only [readVal]
    rw [← hms s]
    congr 1
    funext j
    exact ih j _ (h.1 j) _ (hv j)

end Read

/-! ## States and logs -/

namespace Module

/-- `StateAt O ch RT M o s`: the states `RT` of a flat module's leaves hold
the state `s` of `M` from position `o` on, leaf by leaf. -/
abbrev StateAt (O : Oracle) {T : Scope} (ch : (p : Fin T.length) → Module T[p].2)
    (RT : (p : Fin T.length) → (ch p).State O) :
    {I : Interface} → (M : Module I) → Nat → M.State O → Prop :=
  @ValAt T ch (@Module.State O) (fun s => s) RT

/-- `LogAt ch LT M o l`: the logs `LT` of a flat module's leaves hold the
log `l` of `M` from position `o` on, leaf by leaf. -/
abbrev LogAt {T : Scope} (ch : (p : Fin T.length) → Module T[p].2)
    (LT : (p : Fin T.length) → (ch p).Log) :
    {I : Interface} → (M : Module I) → Nat → M.Log → Prop :=
  @ValAt T ch @Module.Log (fun s => s) LT

/-- The state of `M.flatten` for a state of `M`: every leaf's state at its
place, a token's (it has none) at its own. -/
def flatState (O : Oracle) : {I : Interface} → (M : Module I) → M.State O → M.flatten.State O
  | _, reg _, s => s
  | _, mem _, s => s
  | _, extern _ _, s => s
  | _, node _ children, R =>
    flatValOf children (@Module.State O) (fun s => s) (fun _ j => j.elim0) R

/-- The log of `M.flatten` for a log of `M`, as `flatState`. -/
def flatLog : {I : Interface} → (M : Module I) → M.Log → M.flatten.Log
  | _, reg _, l => l
  | _, mem _, l => l
  | _, extern _ _, l => l
  | _, node _ children, L => flatValOf children @Module.Log (fun s => s) (fun _ j => j.elim0) L

/-- The state of `M` from one of `M.flatten`: every leaf's state read off
its place; the inverse of `flatState` (`unflatState_flatState`). -/
def unflatState (O : Oracle) : {I : Interface} → (M : Module I) → M.flatten.State O → M.State O
  | _, reg _, s => s
  | _, mem _, s => s
  | _, extern _ _, s => s
  | _, node _ children, RT => fun j =>
    readVal (leafChildren (flatLeaves children)).get (F := @Module.State O) (fun f => f) RT
      (children j) (childStart children j) (placed_children children j)

/-- The log of `M` from one of `M.flatten`, as `unflatState`. -/
def unflatLog : {I : Interface} → (M : Module I) → M.flatten.Log → M.Log
  | _, reg _, l => l
  | _, mem _, l => l
  | _, extern _ _, l => l
  | _, node _ children, LT => fun j =>
    readVal (leafChildren (flatLeaves children)).get (F := @Module.Log) (fun f => f) LT
      (children j) (childStart children j) (placed_children children j)

theorem stateAt_flatState (O : Oracle) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (R : (node body children).State O)
    (j : Fin S.length) :
    StateAt O (leafChildren (flatLeaves children)).get ((node body children).flatState O R)
      (children j) (childStart children j) (R j) :=
  valAt_flatValOf children _ _ _ R j

theorem logAt_flatLog {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (L : (node body children).Log)
    (j : Fin S.length) :
    LogAt (leafChildren (flatLeaves children)).get ((node body children).flatLog L) (children j)
      (childStart children j) (L j) :=
  valAt_flatValOf children _ _ _ L j

@[simp] theorem unflatState_flatState (O : Oracle) {I : Interface} (M : Module I) (s : M.State O) :
    M.unflatState O (M.flatState O s) = s := by
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e I => rfl
  | node body children =>
    funext j
    exact readVal_eq _ (fun _ => rfl) _ _ _ _ (stateAt_flatState O body children s j)

@[simp] theorem unflatLog_flatLog {I : Interface} (M : Module I) (l : M.Log) :
    M.unflatLog (M.flatLog l) = l := by
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e I => rfl
  | node body children =>
    funext j
    exact readVal_eq _ (fun _ => rfl) _ _ _ _ (logAt_flatLog body children l j)

theorem flatState_injective (O : Oracle) {I : Interface} (M : Module I) :
    Function.Injective (M.flatState O) := fun a b h => by
  rw [← unflatState_flatState O M a, h, unflatState_flatState]

theorem flatLog_injective {I : Interface} (M : Module I) : Function.Injective M.flatLog :=
  fun a b h => by rw [← unflatLog_flatLog M a, h, unflatLog_flatLog]

/-- A state of the flat module whose leaves hold those of `s` is `flatState s`. -/
theorem eq_flatState (O : Oracle) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (R : (node body children).State O)
    (RT : (node body children).flatten.State O)
    (h : ∀ j, StateAt O (leafChildren (flatLeaves children)).get RT (children j)
      (childStart children j) (R j)) :
    RT = (node body children).flatState O R := by
  funext p
  have hp : p.val < childTotal children := lt_of_lt_of_eq p.isLt (length_flatScope children)
  obtain ⟨j, hj1, hj2⟩ := exists_block (fun k => (children k).size) hp
  exact ValAt.unique (fun _ _ _ => funext fun j => j.elim0) (placed_children children j) (h j)
    (stateAt_flatState O body children R j) p (by simp only [childStart]; omega)
    (by simp only [childStart]; omega)

/-- A log of the flat module whose leaves hold those of `L` is `flatLog L`. -/
theorem eq_flatLog {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (L : (node body children).Log)
    (LT : (node body children).flatten.Log)
    (h : ∀ j, LogAt (leafChildren (flatLeaves children)).get LT (children j)
      (childStart children j) (L j)) :
    LT = (node body children).flatLog L := by
  funext p
  have hp : p.val < childTotal children := lt_of_lt_of_eq p.isLt (length_flatScope children)
  obtain ⟨j, hj1, hj2⟩ := exists_block (fun k => (children k).size) hp
  exact ValAt.unique (fun _ _ _ => funext fun j => j.elim0) (placed_children children j) (h j)
    (logAt_flatLog body children L j) p (by simp only [childStart]; omega)
    (by simp only [childStart]; omega)

end Module

/-! ## Designs -/

namespace Design

/-- The state of a design's flattening for a state of the design. -/
def flatState (O : Oracle) (D : Design) (s : D.State O) : D.flatten.State O :=
  D.top.flatState O s

/-- The state of a design from one of its flattening. -/
def unflatState (O : Oracle) (D : Design) (s : D.flatten.State O) : D.State O :=
  D.top.unflatState O s

/-- The log of a design's flattening for a log of the design. -/
def flatLog (D : Design) (l : D.top.Log) : D.flatten.top.Log := D.top.flatLog l

@[simp] theorem unflatState_flatState (O : Oracle) (D : Design) (s : D.State O) :
    D.unflatState O (D.flatState O s) = s :=
  D.top.unflatState_flatState O s

theorem flatState_injective (O : Oracle) (D : Design) : Function.Injective (D.flatState O) :=
  D.top.flatState_injective O

end Design

/-! ## Agreeing up to failures

What the theorems about `flatten` compare. A failure's reason may differ
between a module and its flattening: a second action call on a former
child is a second call on its token, and a failure inside an inlined
method is not wrapped in `Failure.inMethod`. -/

/-- Two results agree up to failures: both failed, for whatever reasons, or
both succeeded with results related by `r`. -/
def Agree {ε A B : Type} (r : A → B → Prop) : Except ε A → Except ε B → Prop
  | .ok a, .ok b => r a b
  | .error _, .error _ => True
  | _, _ => False

/-- The rules that fired and failed, every failure told as `abort`. -/
def Fired.forget (f : Fired) : Fired := ⟨f.fired, f.failed.map fun e => (e.1, .abort)⟩

/-- The environment's results, every failure told as `abort`. -/
def TickOut.forget {I : Interface} (out : TickOut I) : TickOut I :=
  ⟨fun m => (out.values m).map (Except.mapError fun _ => .abort),
   fun m => (out.actions m).map (Except.mapError fun _ => .abort)⟩

end Tuna
