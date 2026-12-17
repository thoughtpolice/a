-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Backend.Verilog
import Std.Data.HashSet.Lemmas

/-!
# The names the emitter invents are distinct and no reserved words

Every identifier the SystemVerilog printer (`emitBuilt`,
`Tuna.Backend.Verilog`) declares in its module is made by `fresh`, in
two blocks: `portNames` (the clock and reset ports, the methods' ports
and the leaves, from no names taken) and `wireNames` (the wires of the
registers', memories' and externs' inputs, of the rules' `fire`s, of the
extern calls' results, the other wires and the variable of the loops
that fill memories, from the names the first block took). This module
proves that those names are pairwise distinct and none is one of
SystemVerilog's reserved words (`keywords`): `names_fresh`, so that the
module declares no identifier twice and no keyword as an identifier.

The proof is in three steps. `freshName x taken count` is `x` or `x_k`
(`freshName_form`), and when `taken` is the set's membership and `count`
its size it is not taken (`freshName_fresh`): if `x` and `x_1` to
`x_count` were all taken, the set would hold `count + 1` distinct names
(`suffix_inj`, `suffix_ne`). `sanitize` gives no reserved word
(`sanitize_not_keyword`: it appends `_` to one, and no reserved word ends
in `_`), and neither is `x_k` (`suffix_not_keyword`: no reserved word has
a `_` and ends in a digit), both by `decide` over the list. Then a
computation that makes fresh names (`Fresh`: distinct, not taken before,
no reserved words, and added to the set, nothing else) composes
(`FreshAfter.seq`, `Fresh.mapM`), and the two blocks are such
computations (`Fresh.portNames`, `Fresh.wireNames`).
-/

@[expose] public section

namespace Tuna.Verilog

open Std (HashSet)

/-! ## `freshName` -/

theorem underscore_toList : "_".toList = ['_'] := by decide

/-- `x_k`, as `freshName` writes it, is `x`, `_` and the digits of `k`. -/
theorem suffix_toList (x : String) (k : Nat) :
    (s!"{x}_{k}").toList = x.toList ++ '_' :: Nat.toDigits 10 k := by
  change (x ++ "_" ++ k.repr).toList = _
  simp [String.toList_append, underscore_toList]

/-- `x_j` and `x_k` are distinct names for distinct `j`, `k`. -/
theorem suffix_inj {x : String} {j k : Nat} (h : s!"{x}_{j}" = s!"{x}_{k}") : j = k := by
  have h := congrArg String.toList h
  simp only [suffix_toList, List.append_cancel_left_eq, List.cons.injEq, true_and] at h
  simpa using congrArg (Nat.ofDigitChars 10 · 0) h

/-- `x_k` is not `x`. -/
theorem suffix_ne (x : String) (k : Nat) : s!"{x}_{k}" ≠ x := by
  intro h
  have h := congrArg (·.toList.length) h
  simp only [suffix_toList, List.length_append, List.length_cons] at h
  omega

theorem freshName.go_form (x : String) (taken : String → Bool) (k fuel : Nat) :
    ∃ j : Nat, freshName.go x taken k fuel = s!"{x}_{j}" := by
  induction fuel generalizing k with
  | zero => exact ⟨k, rfl⟩
  | succ fuel ih =>
    simp only [freshName.go]
    split
    · exact ih (k + 1)
    · exact ⟨k, rfl⟩

/-- If the name `go` finds is taken, so is every one it tried. -/
theorem freshName.go_taken (x : String) (taken : String → Bool) (k fuel : Nat)
    (h : taken (freshName.go x taken k fuel) = true) :
    ∀ j, k ≤ j → j < k + fuel → taken s!"{x}_{j}" = true := by
  induction fuel generalizing k with
  | zero => intro j h₁ h₂; omega
  | succ fuel ih =>
    simp only [freshName.go] at h
    intro j h₁ h₂
    split at h
    · next hk =>
      by_cases hj : j = k
      · subst hj; exact hk
      · exact ih (k + 1) h j (by omega) (by omega)
    · next hk => exact absurd h hk

/-- `freshName x` is `x` or `x_k`. -/
theorem freshName_form (x : String) (taken : String → Bool) (count : Nat) :
    freshName x taken count = x ∨ ∃ k : Nat, freshName x taken count = s!"{x}_{k}" := by
  unfold freshName
  split
  · exact .inr (freshName.go_form x taken 1 count)
  · exact .inl rfl

/-- A set holds at most its size of distinct names. -/
theorem length_le_size {s : HashSet String} {l : List String} (hl : l.Nodup)
    (h : ∀ n ∈ l, s.contains n = true) : l.length ≤ s.size := by
  rw [← HashSet.length_toList]
  exact hl.length_le_of_subset fun n hn => HashSet.mem_toList.2 (HashSet.mem_iff_contains.2 (h n hn))

/-- The name `freshName` gives from a set's membership and size is not in
the set: of `x` and `x_1` to `x_(size + 1)`, `size + 2` distinct names,
one is not. -/
theorem freshName_fresh (s : HashSet String) (x : String) :
    ¬ s.contains (freshName x s.contains s.size) = true := by
  unfold freshName
  split
  · next hx =>
    intro h
    have hall := freshName.go_taken x s.contains 1 s.size h
    have hnd : (x :: (List.range' 1 s.size).map fun j => s!"{x}_{j}").Nodup := by
      refine List.nodup_cons.2 ⟨?_, (List.nodup_range' (s := 1) (n := s.size)).map _
        fun _ _ hab heq => hab (suffix_inj heq)⟩
      simp only [List.mem_map, not_exists, not_and]
      exact fun j _ => suffix_ne x j
    have hle := length_le_size hnd fun n hn => by
      simp only [List.mem_cons, List.mem_map, List.mem_range'_1] at hn
      rcases hn with rfl | ⟨j, ⟨hj₁, hj₂⟩, rfl⟩
      · exact hx
      · exact hall j hj₁ hj₂
    simp only [List.length_cons, List.length_map, List.length_range'] at hle
    omega
  · next hx => exact hx

/-! ## Reserved words -/

/-- No reserved word ends in `_`. -/
theorem keywords_no_underscore : ∀ w ∈ keywords, w.toList.getLast? ≠ some '_' := by
  decide +kernel

/-- No reserved word has a `_` and ends in a digit. -/
theorem keywords_no_suffix :
    ∀ w ∈ keywords, '_' ∈ w.toList → w.toList.getLast?.any Char.isDigit = false := by
  decide +kernel

/-- The last step of `sanitize`, a `_` after a reserved word, gives none. -/
theorem not_keyword_of (t : String) :
    (if keywordSet.contains t = true then t ++ "_" else t) ∉ keywords := by
  split
  · intro h
    exact keywords_no_underscore _ h (by simp [String.toList_append, underscore_toList])
  · next ht => simpa [keywordSet] using ht

theorem sanitize_not_keyword (s : String) : sanitize s ∉ keywords := by
  unfold sanitize
  exact not_keyword_of _

theorem append_underscore_ne_empty (t : String) : t ++ "_" ≠ "" := by
  intro h
  have h := congrArg (·.toList.length) h
  simp [String.toList_append, underscore_toList] at h

theorem sanitize_ne_empty (s : String) : sanitize s ≠ "" := by
  unfold sanitize
  have hA (A : String) :
      (if A.isEmpty || (A.toList.head?.map Char.isDigit).getD false then "_" ++ A else A) ≠ "" := by
    split
    · intro h
      have h := congrArg (·.toList.length) h
      simp [String.toList_append, underscore_toList] at h
    · next h => simp_all
  have hB (B : String) (hB : B ≠ "") :
      (if keywordSet.contains B = true then B ++ "_" else B) ≠ "" := by
    split
    · exact append_underscore_ne_empty B
    · exact hB
  exact hB _ (hA _)

theorem suffix_not_keyword (x : String) (k : Nat) : s!"{x}_{k}" ∉ keywords := by
  intro h
  have h' := keywords_no_suffix _ h (by rw [suffix_toList]; simp)
  rw [suffix_toList] at h'
  rcases List.eq_nil_or_concat (Nat.toDigits 10 k) with hd | ⟨ds, d, hd⟩
  · exact Nat.toDigits_ne_nil hd
  · have hdig : d.isDigit = true :=
      Nat.isDigit_of_mem_toDigits (b := 10) (n := k) (by decide) (by decide) (by simp [hd])
    rw [hd] at h'
    rw [List.concat_eq_append, ← List.cons_append, ← List.append_assoc, List.getLast?_concat,
      Option.any_some, hdig] at h'
    exact Bool.noConfusion h'

/-- What `fresh` makes is no reserved word, nor empty. -/
theorem freshName_sanitize (x : String) (taken : String → Bool) (count : Nat) :
    freshName (sanitize x) taken count ∉ keywords ∧ freshName (sanitize x) taken count ≠ "" := by
  rcases freshName_form (sanitize x) taken count with h | ⟨k, h⟩ <;> rw [h]
  · exact ⟨sanitize_not_keyword x, sanitize_ne_empty x⟩
  · exact ⟨suffix_not_keyword _ k, fun h' => by simpa using congrArg (·.toList) h'⟩

theorem fresh_run (x : String) (s : Names) :
    (fresh x).run s = (freshName (sanitize x) s.contains s.size,
      s.insert (freshName (sanitize x) s.contains s.size)) := rfl

/-! ## Fresh names, in sequence -/

/-- `m` makes the names `f r` of its result `r`: distinct, none taken
before and none a reserved word, and taken after, with nothing else. -/
def Fresh {α : Type} (m : StateM Names α) (f : α → List String) : Prop :=
  ∀ s r s', m.run s = (r, s') → (f r).Nodup ∧ (∀ n ∈ f r, ¬ s.contains n ∧ n ∉ keywords) ∧
    ∀ n, s'.contains n ↔ s.contains n ∨ n ∈ f r

/-- `Fresh` after names `pre` made earlier: `f r` is `pre` and the names
`m` makes. -/
def FreshAfter {α : Type} (pre : List String) (m : StateM Names α) (f : α → List String) :
    Prop :=
  ∀ s r s', m.run s = (r, s') → ∃ post, f r = pre ++ post ∧ post.Nodup ∧
    (∀ n ∈ post, ¬ s.contains n ∧ n ∉ keywords) ∧ ∀ n, s'.contains n ↔ s.contains n ∨ n ∈ post

theorem run_bind_of_run {α β : Type} {m : StateM Names α} {k : α → StateM Names β} {s s₁ : Names}
    {a : α} (h : m.run s = (a, s₁)) : (m >>= k).run s = (k a).run s₁ := by
  rw [StateT.run_bind, h]
  rfl

theorem FreshAfter.fresh {α : Type} {m : StateM Names α} {f : α → List String}
    (h : FreshAfter [] m f) : Fresh m f := by
  intro s r s' hr
  obtain ⟨post, hf, h⟩ := h s r s' hr
  simp only [List.nil_append] at hf
  exact hf ▸ h

theorem FreshAfter.pure {α : Type} {pre : List String} {a : α} {f : α → List String}
    (h : f a = pre) : FreshAfter pre (Pure.pure a : StateM Names α) f := by
  intro s r s' hr
  cases hr
  exact ⟨[], by simp [h], List.nodup_nil, by simp, by simp⟩

theorem FreshAfter.bind {α β : Type} {pre : List String} {m : StateM Names α}
    {k : α → StateM Names β} {f : α → List String} {h : β → List String}
    (hm : FreshAfter pre m f) (hk : ∀ a, FreshAfter (f a) (k a) h) :
    FreshAfter pre (m >>= k) h := by
  intro s r s' hr
  rcases h₁ : m.run s with ⟨a, s₁⟩
  rw [run_bind_of_run h₁] at hr
  obtain ⟨post₁, hf₁, hnd₁, hfr₁, hs₁⟩ := hm s a s₁ h₁
  obtain ⟨post₂, hf₂, hnd₂, hfr₂, hs₂⟩ := hk a s₁ r s' hr
  refine ⟨post₁ ++ post₂, by simp [hf₂, hf₁], ?_, ?_, ?_⟩
  · refine List.nodup_append.2 ⟨hnd₁, hnd₂, fun n hn n' hn' heq => ?_⟩
    subst heq
    exact (hfr₂ n hn').1 ((hs₁ n).2 (.inr hn))
  · intro n hn
    rcases List.mem_append.1 hn with hn | hn
    · exact hfr₁ n hn
    · exact ⟨fun h => (hfr₂ n hn).1 ((hs₁ n).2 (.inl h)), (hfr₂ n hn).2⟩
  · intro n
    rw [hs₂ n, hs₁ n, List.mem_append, or_assoc]

/-- A fresh computation after `pre`. -/
theorem Fresh.after {α : Type} {m : StateM Names α} {f : α → List String} (h : Fresh m f)
    (pre : List String) : FreshAfter pre m (fun r => pre ++ f r) := by
  intro s r s' hr
  exact ⟨f r, rfl, h s r s' hr⟩

/-- A fresh computation, then the rest. -/
theorem FreshAfter.seq {α β : Type} {pre : List String} {m : StateM Names α}
    {k : α → StateM Names β} {g : α → List String} {h : β → List String}
    (hm : Fresh m g) (hk : ∀ a, FreshAfter (pre ++ g a) (k a) h) :
    FreshAfter pre (m >>= k) h :=
  (hm.after pre).bind hk

theorem Fresh.congr {α : Type} {m : StateM Names α} {f g : α → List String} (h : Fresh m f)
    (hfg : ∀ r, f r = g r) : Fresh m g := by
  intro s r s' hr
  rw [← hfg r]
  exact h s r s' hr

theorem Fresh.pure {α : Type} {a : α} {f : α → List String} (h : f a = []) :
    Fresh (Pure.pure a : StateM Names α) f :=
  (FreshAfter.pure h).fresh

/-- `fresh` makes one fresh name. -/
theorem Fresh.fresh (x : String) : Fresh (Verilog.fresh x) fun n => [n] := by
  intro s r s' hr
  rw [fresh_run, Prod.mk.injEq] at hr
  obtain ⟨rfl, rfl⟩ := hr
  refine ⟨List.nodup_cons.2 ⟨List.not_mem_nil, List.nodup_nil⟩, ?_, ?_⟩
  · intro n hn
    rw [List.mem_singleton] at hn
    subst hn
    exact ⟨freshName_fresh s _, (freshName_sanitize x _ _).1⟩
  · intro n
    rw [HashSet.contains_insert, List.mem_singleton, Bool.or_eq_true, beq_iff_eq]
    grind

/-- `fresh` makes a name that is not empty. -/
theorem fresh_ne_empty {x : String} {s s' : Names} {n : String} (h : (fresh x).run s = (n, s')) :
    n ≠ "" := by
  rw [fresh_run, Prod.mk.injEq] at h
  exact h.1 ▸ (freshName_sanitize x _ _).2

theorem Fresh.mapM {α γ : Type} {xs : List γ} {m : γ → StateM Names α} {g : α → List String}
    (h : ∀ x ∈ xs, Fresh (m x) g) : Fresh (xs.mapM m) fun ys => ys.flatMap g := by
  induction xs with
  | nil => exact Fresh.pure rfl
  | cons x xs ih =>
    rw [List.mapM_cons]
    exact FreshAfter.fresh <| .seq (h x (List.mem_cons_self ..)) fun b =>
      .seq (ih fun x hx => h x (List.mem_cons_of_mem _ hx)) fun bs => .pure (by simp)

theorem map_snd_eq {α : Type} (ys : List (α × String)) :
    ys.flatMap (fun y => [y.2]) = ys.map (·.2) := by
  induction ys <;> simp_all

theorem Fresh.freshEach {α : Type} (xs : List (α × String)) :
    Fresh (Verilog.freshEach xs) fun ys => ys.map (·.2) := by
  refine (Fresh.mapM (g := fun y => [y.2]) fun p _ => ?_).congr map_snd_eq
  obtain ⟨a, base⟩ := p
  exact FreshAfter.fresh <| .seq (.fresh base) fun n => .pure rfl

theorem Fresh.freshPort (w : Nat) (base : String) :
    Fresh (Verilog.freshPort w base) Option.toList := by
  unfold Verilog.freshPort
  split
  · exact Fresh.pure rfl
  · rw [map_eq_pure_bind]
    exact FreshAfter.fresh <| .seq (.fresh base) fun n => .pure rfl

/-! ## The printer's names -/

/-- Every name `portNames` made: of the clocks, resets, value and action
methods' ports, and of the leaves that are printed. -/
def portNames.all :
    List (String × String) × List (String × String) ×
      List (Option String × Option String × String) × List (String × Option String × String) ×
      List String → List String
  | (clocks, resets, values, actions, leaves) =>
    clocks.map (·.2) ++ resets.map (·.2) ++
      values.flatMap (fun (arg, ret, ok) => arg.toList ++ ret.toList ++ [ok]) ++
      actions.flatMap (fun (en, arg, ok) => en :: arg.toList ++ [ok]) ++
      leaves.filter (· != "")

/-- Every name `wireNames` made. -/
def wireNames.all {α β : Type} :
    List (α × String) × List (α × String) × List (β × String) × List (Nat × String) × String →
      List String
  | (inputs, fires, results, others, loop) =>
    inputs.map (·.2) ++ fires.map (·.2) ++ results.map (·.2) ++ others.map (·.2) ++ [loop]

theorem flatMap_nonempty (l : List String) :
    l.flatMap (fun n => if n = "" then [] else [n]) = l.filter (· != "") := by
  induction l with
  | nil => rfl
  | cons n l ih => by_cases h : n = "" <;> simp [h, ih]

theorem Fresh.portNames (clocks resets : List String) (I : Interface)
    (leaves : List (Option String)) :
    Fresh (Verilog.portNames clocks resets I leaves) portNames.all := by
  unfold Verilog.portNames
  refine FreshAfter.fresh <| .seq (.freshEach _) fun cs => .seq (.freshEach _) fun rs =>
    .seq (g := fun vs => vs.flatMap fun (arg, ret, ok) => arg.toList ++ ret.toList ++ [ok])
      (.mapM fun sig _ => ?_) fun vs =>
    .seq (g := fun as => as.flatMap fun (en, arg, ok) => en :: arg.toList ++ [ok])
      (.mapM fun sig _ => ?_) fun as =>
    .seq (g := fun ls => ls.flatMap fun n => if n = "" then [] else [n])
      (.mapM fun leaf _ => ?_) fun ls => .pure ?_
  · exact FreshAfter.fresh <| .seq (.freshPort _ _) fun arg => .seq (.freshPort _ _) fun ret =>
      .seq (.fresh _) fun ok => .pure (by simp)
  · exact FreshAfter.fresh <| .seq (.fresh _) fun en => .seq (.freshPort _ _) fun arg =>
      .seq (.fresh _) fun ok => .pure (by simp)
  · cases leaf with
    | none => exact Fresh.pure rfl
    | some x =>
      intro s r s' hr
      have hne := fresh_ne_empty hr
      simp only [hne, ↓reduceIte]
      exact Fresh.fresh x s r s' hr
  · simp [portNames.all, flatMap_nonempty]

theorem Fresh.wireNames {α β : Type} (inputs fires : List (α × String)) (calls : List (β × String))
    (others : List (Nat × String)) :
    Fresh (Verilog.wireNames inputs fires calls others) wireNames.all := by
  unfold Verilog.wireNames
  exact FreshAfter.fresh <| .seq (.freshEach _) fun _ => .seq (.freshEach _) fun _ =>
    .seq (.freshEach _) fun _ => .seq (.freshEach _) fun _ => .seq (.fresh _) fun _ =>
    .pure (by simp [wireNames.all])

/-- **The names the printer invents are distinct and no reserved words**:
the names of the ports and leaves (`portNames`, from none taken) and of
the wires (`wireNames`, from the names the first took), as `emitBuilt`
makes them, are pairwise distinct, and none is a reserved word of
SystemVerilog (`keywords`). -/
theorem names_fresh {α β : Type} (clocks resets : List String) (I : Interface)
    (leaves : List (Option String)) (inputs fires : List (α × String))
    (calls : List (β × String)) (others : List (Nat × String)) :
    let ports := (portNames clocks resets I leaves).run {}
    let wires := ((wireNames inputs fires calls others).run ports.2).1
    (portNames.all ports.1 ++ wireNames.all wires).Nodup ∧
      ∀ n ∈ portNames.all ports.1 ++ wireNames.all wires, n ∉ keywords := by
  intro ports wires
  obtain ⟨hnd₁, hfr₁, hs₁⟩ := Fresh.portNames clocks resets I leaves {} ports.1 ports.2 rfl
  obtain ⟨hnd₂, hfr₂, -⟩ := Fresh.wireNames inputs fires calls others ports.2 wires
    ((wireNames inputs fires calls others).run ports.2).2 rfl
  refine ⟨List.nodup_append.2 ⟨hnd₁, hnd₂, fun n hn n' hn' heq => ?_⟩, fun n hn => ?_⟩
  · subst heq
    exact (hfr₂ n hn').1 ((hs₁ n).2 (.inr hn))
  · rcases List.mem_append.1 hn with hn | hn
    · exact (hfr₁ n hn).2
    · exact (hfr₂ n hn).2

end Tuna.Verilog
