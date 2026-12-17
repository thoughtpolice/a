-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Flat.Basic
public import Tuna.Flat.Flatten
public import Tuna.Opt.Basic
public import Tuna.Proofs.Semantics

/-!
# Lemmas of flat modules and of flattening

What the proofs use about flat modules and their leaves (`Tuna.Flat.Basic`)
and about the definitions of flattening (`Tuna.Flat.Flatten`): blocks of a
concatenation, the leaves of a tree and where they land in the flat
module, and the states and logs moved between the two. The theorems that
flattening preserves the semantics are in `Tuna.Proofs.Flatten`.
-/

@[expose] public section

namespace Tuna

/-! ## Lemmas of `Tuna.Flat.Basic` -/

/-! ### Flat modules -/

namespace FlatModule

variable {I : Interface}

/-- The state of a flat module is one state per leaf, by definition. -/
theorem state_eq (O : Oracle) {S : Scope} (body : Body S)
    (leaves : (j : Fin S.length) → Leaf S[j].2) :
    (mk body leaves).State O = ((j : Fin S.length) → (leaves j).State O) := rfl

end FlatModule

/-! ## Lemmas of `Tuna.Flat.Flatten` -/

/-! ### Blocks of a concatenation -/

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

/-! ### Leaves -/

/-! ### The leaves as children -/

theorem length_flatScope {S : Scope} (children : (j : Fin S.length) → Module S[j].2) :
    (flatScope children).length = Module.childTotal children := by
  rw [length_leafScope, length_flatLeaves]

/-! ### Flat modules -/

namespace Module

theorem leaves_isAtom {I : Interface} (M : Module I) : ∀ x ∈ M.leaves, x.2.isAtom = true := by
  induction M with
  | node body children ih =>
    simp only [leaves, List.mem_append, List.mem_flatMap, List.mem_finRange, true_and,
      List.mem_singleton]
    rintro x (⟨j, hx⟩ | rfl)
    · exact ih j x hx
    · rfl
  | _ => simp [leaves, isAtom]

theorem flatten_isFlat {I : Interface} (M : Module I) : M.flatten.IsFlat := by
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e I args => rfl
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

theorem Module.size_pos {I : Interface} (M : Module I) : 0 < M.size := by
  cases M <;> simp [Module.size]

/-! ### Values at the leaves -/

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

variable {ch F split}

/-- Only the values in the block of `M` matter. -/
theorem ValAt.frame {V V' : (p : Fin T.length) → F (ch p)} {I : Interface} {M : Module I} {o : Nat}
    {s : F M} (h : ValAt ch F split V M o s)
    (hf : ∀ p : Fin T.length, o ≤ p.val → p.val < o + M.size → V' p = V p) :
    ValAt ch F split V' M o s := by
  induction M generalizing o with
  | node body children ih =>
    intro j
    have hb := Module.childStart_add_le children j
    have hs := Module.size_node body children
    exact ih j (h j) fun p h1 h2 => hf p (by omega) (by omega)
  | _ => intro p hp; rw [hf p (by omega) (by simp [Module.size]; omega)]; exact h p hp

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
  | _ =>
    intro p h1 h2; simp [Module.size] at h2
    exact eq_of_heq ((h p (by omega)).trans (h' p (by omega)).symm)

theorem length_leafVals (tok : (I : Interface) → F (Module.token I)) {I : Interface}
    (M : Module I) (s : F M) : (leafVals F split tok M s).length = M.size := by
  rw [← List.length_map (f := Sigma.fst), leafVals_fst, Module.length_leaves]

/-- A tree's value is at its leaves. -/
theorem valAt_of_leafVals (tok : (I : Interface) → F (Module.token I))
    {V : (p : Fin T.length) → F (ch p)} {I : Interface} (M : Module I) (o : Nat) (s : F M)
    (h : ∀ k (p : Fin T.length), p.val = o + k → ∀ x, (leafVals F split tok M s)[k]? = some x →
      HEq (V p) x.2) : ValAt ch F split V M o s := by
  induction M generalizing o with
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
  | _ => intro p hp; exact h 0 p hp _ rfl

end Values

/-! ### States and logs of the flat module -/

section Flat

variable {S : Scope} (children : (j : Fin S.length) → Module S[j].2)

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
    rw [hp, flatVals, ← List.append_nil ((List.finRange S.length).flatMap _),
      getElem?_flatMap_append _ (fun i => (children i).size)
        (fun i => length_leafVals (split := split) tok (children i) _) _ j k hk]
    exact hx
  rw [(List.getElem?_eq_some_iff.mp h1).2]

end Flat

/-! ### Reading a tree's value back -/

section Read

variable {T : Scope} (ch : (p : Fin T.length) → Module T[p].2)
  {F : {I : Interface} → Module I → Type}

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
  | node body children ih =>
    simp only [readVal]
    rw [← hms s]
    congr 1
    funext j
    exact ih j _ (h.1 j) _ (hv j)
  | _ => exact eq_of_heq ((leafCast_heq _ _).trans (hv _ rfl))

end Read

/-! ### States and logs -/

namespace Module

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
  | node body children =>
    funext j
    exact readVal_eq _ (fun _ => rfl) _ _ _ _ (stateAt_flatState O body children s j)
  | _ => rfl

@[simp] theorem unflatLog_flatLog {I : Interface} (M : Module I) (l : M.Log) :
    M.unflatLog (M.flatLog l) = l := by
  cases M with
  | node body children =>
    funext j
    exact readVal_eq _ (fun _ => rfl) _ _ _ _ (logAt_flatLog body children l j)
  | _ => rfl

theorem flatState_injective (O : Oracle) {I : Interface} (M : Module I) :
    Function.Injective (M.flatState O) := fun a b h => by
  rw [← unflatState_flatState O M a, h, unflatState_flatState]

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

/-! ### Flattenings and optimizations as flat modules -/

/-- `allSome?` succeeds when every member of the family does. -/
theorem allSome?_isSome {n : Nat} {β : Fin n → Type} {f : (j : Fin n) → Option (β j)}
    (h : ∀ j, (f j).isSome) : (allSome? f).isSome = true := by
  simp [allSome?, h]

/-- A flat module over a body exists exactly when the leaves do. -/
theorem isSome_map_mk {S : Scope} (body : Body S)
    (x : Option ((j : Fin S.length) → Leaf S[j].2)) :
    (x.map (FlatModule.mk body)).isSome = x.isSome := by
  cases x <;> rfl

namespace Module

/-- Every leaf of a tree is a leaf of a flat module (`toLeaf?`): a
register, a memory, an extern, or a token, a node without children or
rules. -/
theorem leaves_toLeaf? {I : Interface} (M : Module I) : ∀ x ∈ M.leaves, x.2.toLeaf?.isSome := by
  induction M with
  | node body children ih =>
    simp only [leaves, List.mem_append, List.mem_flatMap, List.mem_finRange, true_and,
      List.mem_singleton]
    rintro x (⟨j, hx⟩ | rfl)
    · exact ih j x hx
    · rfl
  | _ => simp only [leaves, List.mem_singleton, forall_eq]; rfl

/-- The children of a flattened node, the tree's leaves, are all leaves of
a flat module (`toLeaf?`): the top of a flattened design has the leaf
children the static conflict analysis assumes. -/
theorem flatChildren_leafChildren {S : Scope} (children : (j : Fin S.length) → Module S[j].2) :
    LeafChildren (flatChildren children) := fun k => by
  have h := congrArg (fun x : SomeModule => x.2.toLeaf?.isSome)
    (leafChildren_get (flatLeaves children) k)
  simp only at h
  rw [h]
  have hmem :
      (flatLeaves children)[k.val]'(by simpa [leafScope] using k.isLt) ∈ flatLeaves children :=
    List.getElem_mem _
  have hsnd := List.mem_map_of_mem (f := Prod.snd) hmem
  rw [flatLeaves_snd] at hsnd
  simp only [List.mem_flatMap, List.mem_finRange, true_and] at hsnd
  obtain ⟨j, hj⟩ := hsnd
  exact leaves_toLeaf? (children j) _ hj

/-- A node's flattening is a flat module (`toFlat?`): its children, the
tree's leaves, are all leaves of a flat module. A register, a memory or an
extern flattens to itself, which is not a node, so it has none. -/
theorem flatten_toFlat? {I : Interface} (M : Module I) :
    M.flatten.toFlat?.isSome = match M with | node _ _ => true | _ => false := by
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e I args => rfl
  | node body children =>
    exact (isSome_map_mk _ _).trans (allSome?_isSome (flatChildren_leafChildren children))

/-- Optimizing the top's body keeps the module flat, and not flat: `toFlat?`
of a node looks at its children only, which `applyTop` keeps. -/
theorem applyTop_toFlat? (o : BodyOpt) {I : Interface} (M : Module I) :
    (M.applyTop o).toFlat?.isSome = M.toFlat?.isSome := by
  cases M <;> first | rfl | exact (isSome_map_mk _ _).trans (isSome_map_mk _ _).symm

end Module

/-! ### Designs -/

namespace Design

@[simp] theorem unflatState_flatState (O : Oracle) (D : Design) (s : D.State O) :
    D.unflatState O (D.flatState O s) = s :=
  D.top.unflatState_flatState O s

theorem flatState_injective (O : Oracle) (D : Design) : Function.Injective (D.flatState O) :=
  D.top.flatState_injective O

end Design

end Tuna
