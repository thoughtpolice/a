-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.IR.Types
public import Tuna.Proofs.IR
-- Lets `#guard` run the library's code while this module elaborates.
meta import Tuna.IR.Types

/-!
# Types, interfaces and registers

The definitions unfold outside their own module, so types compute and
interfaces can be checked by `rfl` and `decide`.
-/

open Tuna

/-! ## Types -/

example : Ty.denote (.bits 8) = BitVec 8 := rfl
example : Ty.unit.denote = BitVec 0 := rfl
example : Ty.bool.denote = BitVec 1 := rfl
example : (Ty.bits 12).width = 12 := rfl

-- Values of a Tuna type are bit vectors to instance search, at a known
-- width and at an unknown one.
example : ((0xFF#8 : (Ty.bits 8).denote) + 1) = 0#8 := by decide
example (n : Nat) (x : (Ty.bits n).denote) : x + 0 = x := by simp
example (τ : Ty) : DecidableEq τ.denote := inferInstance

#guard (Ty.bits 3 == Ty.bits 3) && (Ty.bits 3 != Ty.bits 4)

/-! ## Ports -/

example : Port.p0.toFin = 0 ∧ Port.p1.toFin = 1 := ⟨rfl, rfl⟩
example (p : Port) : Port.ofFin p.toFin = p := by simp
example : ∀ i : Fin 2, (Port.ofFin i).toFin = i := by decide

/-! ## Registers -/

/-- Every register has the same four methods, in port order. -/
theorem reg_method_names (r : Reg) :
    r.iface.values.map (·.name) = ["rd0", "rd1"] ∧
    r.iface.actions.map (·.name) = ["wr0", "wr1"] :=
  ⟨rfl, rfl⟩

/-- Port `p`'s methods are named for it. -/
example (r : Reg) :
    r.iface.values[r.rd .p0].name = "rd0" ∧ r.iface.values[r.rd .p1].name = "rd1" ∧
    r.iface.actions[r.wr .p0].name = "wr0" ∧ r.iface.actions[r.wr .p1].name = "wr1" :=
  ⟨rfl, rfl, rfl, rfl⟩

/-- An 8-bit register's whole interface. -/
example : (Reg.mk' (.bits 8) 0x5A#8).iface =
    { clocks := ["clk"], resets := []
      values := [⟨"rd0", .unit, .bits 8, "clk"⟩, ⟨"rd1", .unit, .bits 8, "clk"⟩],
      actions := [⟨"wr0", .bits 8, "clk"⟩, ⟨"wr1", .bits 8, "clk"⟩] } := by
  decide

example (r : Reg) (p : Port) : r.iface.values[r.rd p].ret = r.ty := by simp
example (r : Reg) (p : Port) : r.iface.actions[r.wr p].clock = r.clock := by cases p <;> rfl

#guard (Reg.mk' .bool 1#1 (clock := "fast") (reset := some "rst")).iface.actions.all
  (·.clock == "fast")

#guard (repr (Reg.mk' (.bits 8) 0x5A#8 (reset := some "rst"))).pretty ==
  "{ ty := Tuna.Ty.bits 8, clock := \"clk\", reset := some \"rst\", init := 0x5a#8 }"
#guard (repr Ty.bool).pretty == "Tuna.Ty.bits 1"
#guard (reprArg Ty.bool).pretty == "(Tuna.Ty.bits 1)"

/-! ## Memories -/

/-- Four bytes, the entry at address `a` holding `a`. -/
def m4 : Mem where
  addr := 2
  data := 8
  clock := "clk"
  init a := a.setWidth 8

/-- Every memory has the same four methods, in port order, as a register. -/
theorem mem_method_names (m : Mem) :
    m.iface.values.map (·.name) = ["rd0", "rd1"] ∧
    m.iface.actions.map (·.name) = ["wr0", "wr1"] :=
  ⟨rfl, rfl⟩

/-- A memory of four bytes: a read takes a 2-bit address and returns a
byte, a write takes the address above the byte, 10 bits. -/
example : (Mem.mk' 2 8 0).iface =
    { clocks := ["clk"], resets := []
      values := [⟨"rd0", .bits 2, .bits 8, "clk"⟩, ⟨"rd1", .bits 2, .bits 8, "clk"⟩],
      actions := [⟨"wr0", .bits 10, "clk"⟩, ⟨"wr1", .bits 10, "clk"⟩] } := by
  decide

example (m : Mem) (p : Port) :
    m.iface.values[m.rd p].arg = .bits m.addr ∧ m.iface.values[m.rd p].ret = .bits m.data ∧
    m.iface.actions[m.wr p].arg = .bits (m.addr + m.data) := by
  simp
example (m : Mem) (p : Port) : m.iface.actions[m.wr p].clock = m.clock := by cases p <;> rfl

#guard (Mem.mk' 4 16 0 (clock := "fast")).iface.values.all (·.clock == "fast")

-- A write's argument is the address above the data.
#guard m4.splitWrite 0x2AB#10 == (0b10#2, 0xAB#8)
#guard m4.splitWrite (0b01#2 ++ 0xCD#8) == (0b01#2, 0xCD#8)
example : m4.splitWrite (0b10#2 ++ 0xAB#8) = (0b10#2, 0xAB#8) := Mem.splitWrite_append m4 _ _
example (m : Mem) (a : BitVec m.addr) (d : BitVec m.data) : m.splitWrite (a ++ d) = (a, d) := by
  simp
example (m : Mem) (v : BitVec (m.addr + m.data)) :
    (m.splitWrite v).1 ++ (m.splitWrite v).2 = v :=
  Mem.append_splitWrite m v
-- On every argument of a memory of four 2-bit entries: the address is the
-- argument divided by four, the data the remainder.
#guard (List.range 16).all fun i =>
  (Mem.mk' 2 2 0).splitWrite (BitVec.ofNat 4 i) == (BitVec.ofNat 2 (i / 4), BitVec.ofNat 2 (i % 4))

-- A memory prints its first entries, at most eight.
#guard (repr m4).pretty ==
  "{ addr := 2, data := 8, clock := \"clk\", init := [0x00#8, 0x01#8, 0x02#8, 0x03#8] }"
#guard (Mem.formatEntries fun (a : BitVec 4) => a).pretty 200 ==
  "[0x0#4, 0x1#4, 0x2#4, 0x3#4, 0x4#4, 0x5#4, 0x6#4, 0x7#4, ...]"
#guard (Mem.formatEntries fun (_ : BitVec 0) => 0x7#3).pretty == "[0x7#3]"

/-! ## What the backends support -/

-- The most common value, the smallest of several equally common ones,
-- with a majority and without one.
#guard Mem.mostCommon #[5, 5, 2] == 5 && Mem.mostCommon #[] == 0
#guard Mem.mostCommon #[3, 1, 3, 1] == 1 && Mem.mostCommon #[7, 2, 7, 2, 9] == 2
#guard Mem.mostCommon #[4, 9, 9, 4, 4, 1] == 4
-- A memory's contents as the backends write them down: the entries, the
-- most common value and the entries that differ, by address.
#guard (Mem.image { m4 with init := fun a => if a = 2 then 7 else 1 }).exceptions == #[(2, 7)]
#guard (Mem.image m4).entries == #[0, 1, 2, 3] && (Mem.image m4).default == 0 &&
  (Mem.image m4).exceptions == #[(1, 1), (2, 2), (3, 3)]
-- Up to `2 ^ 20` entries, and one message for a larger memory.
#guard Mem.unsupported? "m" 20 == none
#guard Mem.unsupported? "q.m" 21 ==
  some "memory q.m has 2 ^ 21 entries (up to 2 ^ 20 are supported)"
