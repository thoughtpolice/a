-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.IR.Syntax
-- Lets `#guard` run the library's code while this module elaborates.
meta import Tuna.IR.Syntax

/-!
# Actions and modules

The syntax on a small concrete scope: variables and environments compute,
the helpers taking plain numbers unfold to the constructors, the summaries
count what they should, and everything stays in `Type`.
-/

open Tuna

/-! ## Variables and environments -/

/-- `x : bits 8` innermost, then `b : bool`. -/
abbrev Γ₂ : Ctx := [("x", .bits 8), ("b", .bool)]

/-- `x = 0x2A`, `b = 1`. -/
def ρ₂ : Env Γ₂ := .cons 0x2A#8 (.cons 1#1 .nil)

example : ρ₂.lookup .here = 0x2A#8 := rfl
example : ρ₂.lookup (.there .here) = 1#1 := by decide

theorem lookup_here {Γ : Ctx} {b : String × Ty} (v : b.2.denote) (ρ : Env Γ) :
    (Env.cons v ρ).lookup .here = v := rfl

theorem lookup_there {Γ : Ctx} {b : String × Ty} {τ : Ty} (v : b.2.denote) (ρ : Env Γ)
    (x : Var Γ τ) : (Env.cons v ρ).lookup (.there x) = ρ.lookup x := rfl

/-! ## A concrete scope -/

/-- An 8-bit register. -/
def r8 : Reg := .mk' (.bits 8) 0

/-- A one-bit register. -/
def rb : Reg := .mk' .bool 0

/-- One value method, `bits 8 → bool`, and one action method, `bits 4`. -/
def other : Interface where
  clocks := ["clk"]
  resets := []
  values := [⟨"test", .bits 8, .bool, "clk"⟩]
  actions := [⟨"push", .bits 4, "clk"⟩]

/-- `r : bits 8`, `b : bool`, `o : other`. -/
abbrev S₃ : Scope := [("r", r8.iface), ("b", rb.iface), ("o", other)]

-- The argument types by number, and unit past the end.
example : S₃.valueArg 0 1 = .unit := rfl
example : S₃.actionArg 0 1 = .bits 8 := rfl
example : S₃.valueArg 2 0 = .bits 8 := rfl
example : S₃.actionArg 2 0 = .bits 4 := rfl
example : S₃.valueArg 3 0 = .unit ∧ S₃.actionArg 2 1 = .unit := ⟨rfl, rfl⟩

/-! ## The helpers unfold to the constructors -/

example : (Action.rd .p1 0 : Action S₃ [] (.bits 8)) =
    .callValue ⟨0, by decide⟩ ⟨1, by decide⟩ (.const 0#0) := rfl

example : (Action.wr .p0 1 (.const 1#1) : Action S₃ [] .unit) =
    .callAction ⟨1, by decide⟩ ⟨0, by decide⟩ (.const 1#1) := rfl

example : (Action.call 2 0 (.rd .p0 0) : Action S₃ [] .bool) =
    .callValue ⟨2, by decide⟩ ⟨0, by decide⟩ (.rd .p0 0) := rfl

example : (Action.act 2 0 (.const 0xF#4) : Action S₃ [] .unit) =
    .callAction ⟨2, by decide⟩ ⟨0, by decide⟩ (.const 0xF#4) := rfl

example {Γ : Ctx} (c : Action S₃ Γ .bool) (a : Action S₃ Γ .unit) :
    Action.ifThen c a = .ite c a .skip := rfl

example {Γ : Ctx} : (Action.skip : Action S₃ Γ .unit) = .const 0#0 := rfl

/-- A rule using every helper: `if o.test(r.rd0) then (b.wr1(1); o.push(0xF))
else r.wr0(r.rd1 + 1)`, with the read bound to `v` first. -/
def sample : Action S₃ [] .unit :=
  .let_ "v" (.rd .p0 0)
    (.ite (.call 2 0 (.var .here))
      (.seq (.wr .p1 1 (.const 1)) (.act 2 0 (.const 0xF#4)))
      (.wr .p0 0 (.binop .add (.rd .p1 0) (.const 1))))

-- The helpers' types are the constructors' types: the call's result is
-- `bool`, and the variable has the register's type.
example : Action S₃ [("v", .bits 8)] .bool := .call 2 0 (.var .here)

#guard sample.valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 0), (2, 0), (0, 1)]
#guard sample.actionCalls.map (fun (i, m) => (i.val, m)) == [(1, 1), (2, 0), (0, 0)]
#guard sample.hasActionCall && !sample.hasAbort
#guard sample.size == 16

-- The summaries compute in the kernel too, through the casts of the helpers.
example : sample.size = 16 := by decide
example : (sample.valueCalls.map fun (i, m) => (i.val, m)) = [(0, 0), (2, 0), (0, 1)] := by
  decide

example : (Action.abort : Action S₃ [] .unit).hasAbort = true := rfl
example : (Action.rd .p0 1 : Action S₃ [] .bool).hasActionCall = false := rfl

theorem size_seq {S : Scope} {Γ : Ctx} {τ : Ty} (a : Action S Γ .unit) (b : Action S Γ τ) :
    (Action.seq a b).size = a.size + b.size + 1 := rfl

theorem size_pos {S : Scope} {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) : 0 < a.size := by
  cases a <;> simp [Action.size]

/-! ## Schedules and bodies -/

example : (SchedItem.ruleAt 1 : SchedItem S₃ .empty 2) = .rule ⟨1, by decide⟩ := rfl
example : (SchedItem.instAt 2 : SchedItem S₃ .empty 0) = .inst ⟨2, by decide⟩ := rfl
example : (SchedItem.valueAt 0 : SchedItem S₃ other 0) = .value ⟨0, by decide⟩ := rfl
example : (SchedItem.actionAt 0 : SchedItem S₃ other 0) = .action ⟨0, by decide⟩ := rfl

/-- The sample as a rule. -/
def sampleRule : Rule S₃ := ⟨"sample", "clk", sample⟩

/-- A body with only rules, on two clocks. -/
def twoClockBody : Body S₃ :=
  .noMethodsOn ["clk", "slow"] [] [sampleRule, sampleRule]
    (Body.perClock [("clk", [.ruleAt 0, .instAt 2]), ("slow", [.ruleAt 1])])

#guard (twoClockBody.schedule "clk").length == 2
#guard (twoClockBody.schedule "slow").length == 1
#guard (twoClockBody.schedule "none").isEmpty
#guard (Body.singleClock "clk" [(.ruleAt 0 : SchedItem S₃ .empty 1)] "clk").length == 1
#guard (Body.singleClock "clk" [(.ruleAt 0 : SchedItem S₃ .empty 1)] "other").isEmpty

example : twoClockBody.iface = .onClocks ["clk", "slow"] := rfl

/-- A body offering `other` over the scope, its methods written as lists. -/
def otherBody : Body S₃ where
  iface := other
  rules := []
  values := (ValueBodies.cons (.binop .eq (.var .here) (.rd .p0 0)) .nil :
    ValueBodies S₃ other.values).get
  actions := (ActionBodies.cons (.wr .p0 0 (.unop (.zext 8) (.var .here))) .nil :
    ActionBodies S₃ other.actions).get
  schedule := fun _ => []

#guard (otherBody.values ⟨0, by decide⟩).valueCalls.map (fun (i, m) => (i.val, m)) == [(0, 0)]
#guard (otherBody.actions ⟨0, by decide⟩).hasActionCall

/-! ## Modules -/

/-- The children of a node over `S₃`: two registers and an extern. -/
def cs : Children S₃ :=
  .cons "r" (.reg r8) (.cons "b" (.reg rb) (.cons "o" (.extern "o" other []) .nil))

example : cs.get ⟨0, by decide⟩ = .reg r8 := rfl
example : cs.get ⟨1, by decide⟩ = .reg rb := rfl
example : cs.get ⟨2, by decide⟩ = .extern "o" other [] := rfl

/-- A node offering `other`, over the children. -/
def inner : Module other := .node' otherBody cs

/-- `node` again as a child, beside a register, under a node with rules. -/
def tree : Module (.onClocks ["clk"]) :=
  .node' (S := [("inner", other), ("r", r8.iface)])
    (.noMethods [⟨"poke", "clk", .act 0 0 (.const 3#4)⟩]
      (Body.singleClock "clk" [.ruleAt 0, .instAt 0]))
    (.cons "inner" inner (.cons "r" (.reg r8) .nil))

#guard tree.regs.map (·.1) == [["inner", "r"], ["inner", "b"], ["r"]]
#guard tree.regs.map (·.2.ty) == [.bits 8, .bool, .bits 8]
#guard tree.externs == [(["inner", "o"], "o", other, [])]
#guard tree.rules == [([], "poke", "clk")]
#guard tree.size == 6
#guard (Module.reg r8).regs.map (·.1) == [[]]
#guard (Module.extern "x" other []).externs == [([], "x", other, [])]

example : tree.size = 6 := by decide

/-! ## Memories -/

/-- A memory of four bytes. -/
def mem4 : Mem := .mk' 2 8 0

/-- `m`, a memory, and `r : bits 8`. -/
abbrev Sm : Scope := [("m", mem4.iface), ("r", r8.iface)]

-- A read's result is an entry, and the argument and result of reads by
-- number are an address and an entry.
example : Sm.valueArg 0 1 = .bits 2 ∧ Sm.valueRet 0 1 = .bits 8 := ⟨rfl, rfl⟩
example : Sm.actionArg 0 0 = .bits 10 := rfl
example : Sm.valueRet 1 0 = .bits 8 ∧ Sm.valueRet 2 0 = .unit := ⟨rfl, rfl⟩

-- `memRd` is a value call with the address for argument, and `memWr` an
-- action call with the address above the data; constants take their widths
-- from the memory.
example : (Action.memRd .p1 0 (.const 3) : Action Sm [] (.bits 8)) =
    .callValue ⟨0, by decide⟩ ⟨1, by decide⟩ (.const 3#2) := rfl

example : (Action.memWr .p0 0 (.const 1) (.rd .p0 1) : Action Sm [] .unit) =
    .callAction ⟨0, by decide⟩ ⟨0, by decide⟩ (.binop .concat (.const 1#2) (.rd .p0 1)) := rfl

/-- `let a = slice[0,2](r.rd0) in m.wr1(a, m.rd0(a) + 1)`: increments the
entry the register's low bits address. -/
def bump : Action Sm [] .unit :=
  .let_ "a" (.unop (.slice 0 2) (.rd .p0 1))
    (.memWr .p1 0 (.var .here) (.binop .add (.memRd .p0 0 (.var .here)) (.const 1)))

#guard bump.valueCalls.map (fun (i, m) => (i.val, m)) == [(1, 0), (0, 0)]
#guard bump.actionCalls.map (fun (i, m) => (i.val, m)) == [(0, 1)]

/-- A node over the memory and the register, beside another memory. -/
def memTree : Module (.onClocks ["clk"]) :=
  .node' (S := [("inner", .onClocks ["clk"]), ("big", (Mem.mk' 10 32 0).iface)])
    (.noMethods [] fun _ => [])
    (.cons "inner" (.node' (.noMethods [⟨"bump", "clk", bump⟩] (Body.singleClock "clk" [.ruleAt 0]))
      (.cons "m" (.mem mem4) (.cons "r" (.reg r8) .nil)))
      (.cons "big" (.mem (Mem.mk' 10 32 0)) .nil))

#guard memTree.mems.map (fun (p, m) => (p, m.addr, m.data)) ==
  [(["inner", "m"], 2, 8), (["big"], 10, 32)]
#guard memTree.regs.map (·.1) == [["inner", "r"]]
#guard memTree.externs.isEmpty
#guard memTree.size == 5
#guard (Module.mem mem4).mems.map (·.1) == [[]]

/-! ## Universes

`Module` stays in `Type`, so a module can be stored in a list, passed to a
function and given a state type in `Type`. -/

example : (Module : Interface → Type) = Module := rfl
example : (Action : Scope → Ctx → Ty → Type) = Action := rfl
example : (Design : Type) = Design := rfl
