-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Machine

/-!
# Collection

The machine never frees an object, so a long interpretation, a compiler
interpreting a program for one, would hold every object it ever made.
`Machine.collect` frees the objects that nothing the machine holds can
reach: it marks from the roots, then puts every address left unmarked on the
heap's free list, holding the empty chunk, for allocation to reuse.

It is not part of the semantics: the driver runs it between batches of
steps, and nothing can tell that it did. Objects never move, so a live object
keeps its address, and an address is only compared with another, never
looked at; a freed address is reused only once nothing refers to it, so no
comparison involving it can happen. (The theorem to state: `collect` commutes
with `step` up to what unreachable addresses hold.)

The roots are what the machine holds outside the heap: the stack, the frames
(their locals, local arrays and instances, and their code), the functions'
code and the code the builders are building, whose constants and the
primitives naming the chunks of top-level locals hold addresses.
-/

namespace T1k

namespace Value

def addr? : Value → Option Addr
  | .ref a _ => some a
  | _ => none

end Value

namespace Collect

/-- Pushes the addresses a slot holds. -/
@[inline] def slot (todo : Array Addr) : Slot → Array Addr
  | some (.ref a _) => todo.push a
  | _ => todo

def prim (todo : Array Addr) : Prim → Array Addr
  | .slotGet c _ | .slotPut c _ | .chunkGet c _ | .chunkPut c _ | .chunkView c _ => todo.push c
  | _ => todo

def op (todo : Array Addr) : Op → Array Addr
  | .const (.ref a _) => todo.push a
  | .prim p => prim todo p
  | _ => todo

def ops (todo : Array Addr) (os : Array Op) : Array Addr :=
  os.foldl op todo

def frame (todo : Array Addr) (f : Frame) : Array Addr :=
  let todo := f.locals.foldl slot todo
  ops (todo ++ f.arrays ++ f.embeds) f.ops

def fn (todo : Array Addr) : Fn → Array Addr
  | .code c => ops todo c.ops
  | .prim _ p => prim todo p

def builder (todo : Array Addr) (b : Builder) : Array Addr :=
  ops (b.locals.foldl (fun t (_, o) => op t o) todo) b.code

end Collect

namespace Machine

/-- The addresses the machine holds outside the heap. -/
def roots (m : Machine) : Array Addr :=
  let todo := m.stack.foldl (fun t v => match v.addr? with | some a => t.push a | none => t) #[]
  let todo := m.frames.foldl Collect.frame todo
  let todo := m.fns.foldl Collect.fn todo
  m.interp.builders.foldl Collect.builder todo

end Machine

namespace Heap

/-- The objects reachable from `roots`: a depth-first walk with an explicit
stack, each object pushed once per reference to it. -/
def reachable (h : Heap) (roots : Array Addr) : Array Bool := Id.run do
  let mut marked := Array.replicate h.objs.size false
  let mut todo := roots
  while !todo.isEmpty do
    let a := todo.back!
    todo := todo.pop
    if ha : a < marked.size then
      if !marked[a] then
        marked := marked.set a true
        match h.objs[a]? with
        | some (.struct _ fields embeds arrays) =>
          todo := fields.foldl Collect.slot todo ++ embeds ++ arrays
        | some (.array _ (some v)) => todo := todo.push v.chunk
        | some (.chunk slots) => todo := slots.foldl Collect.slot todo
        | _ => pure ()  -- arenas, and chunks of bytes, refer to nothing
  return marked

end Heap

namespace Machine

/-- Frees every object nothing the machine holds can reach. -/
def collect (m : Machine) : Machine :=
  let (h, m) := m.takeHeap
  let marked := h.reachable m.roots
  let (objs, free) := Id.run do
    let mut objs := h.objs
    let mut free : Array Addr := #[]
    for a in [0:objs.size] do
      unless marked[a]! do
        objs := objs.set! a (.chunk #[])
        free := free.push a
    -- Last first: the lowest addresses are reused first.
    return (objs, free.reverse)
  { m with heap := { objs, free, allocs := 0 } }

/-- The objects in the heap. -/
def live (m : Machine) : Nat := m.heap.objs.size - m.heap.free.size

end Machine

end T1k
