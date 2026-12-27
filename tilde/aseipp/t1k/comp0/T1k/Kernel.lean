-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: MIT AND Apache-2.0

import T1k.Interp

/-!
# The native kernel

Registers every native function under its `std::` name, before `kern.t1`
runs: the type functions of the basic types, the arrays of basic types,
the run-time natives (exported, so every namespace sees them through the
aliases of `std`), and the interpreter natives that `kern.t1` builds the
syntax with (not exported; `kern.t1` is in namespace `std` and decides
what to export). `docs/kernel-abi.md` lists them all with their stack
effects.

Ported from `Kernel.Init` of the T1 bootstrap (© 2019 Thomas Pornin, MIT;
see `LICENSE-T1.md`).
-/

namespace T1k

namespace Kernel

open M

def std (n : String) : String := "std::" ++ n

/-- Registers and exports a run-time native. -/
def exp (n : String) (params : Array TypeId) (p : Prim) : M Unit := do
  registerPrim (std n) params p
  exportName (std n)

/-- Registers an interpreter native, not exported. -/
def nat (n : String) (params : Array TypeId) (x : Native) : M Unit :=
  registerPrim (std n) params (.native x)

def basicTypes : M Unit := do
  let o := TypeId.object
  let names : List (String × TypeId) :=
    [("object", o), ("bool", TypeId.bool), ("int", TypeId.int), ("type", TypeId.type),
     ("any-array", TypeId.anyArray), ("any-array&", TypeId.anyArrayEmbed)] ++
    IntKind.all.map fun k => (k.name, TypeId.ofKind k)
  for (n, t) in names do exp n #[] (.pushType t)
  -- Arrays of the basic types, as the bootstrap creates them at start-up.
  let str ← arrayType (TypeId.ofKind .u8) false
  let objs ← arrayType o false
  discard <| arrayType TypeId.bool false
  for k in IntKind.all do discard <| arrayType (TypeId.ofKind k) false
  modify fun m => { m with strType := str, objArrayType := objs,
                           types := m.types.alias (std "string") str }
  exp "string" #[] (.pushType str)

def stackWords : M Unit := do
  let o := TypeId.object
  let i := TypeId.int
  exp "dup" #[o] .dup
  exp "drop" #[o] .drop
  exp "swap" #[o, o] .swap
  exp "over" #[o, o] .over
  exp "rot" #[o, o, o] .rot
  exp "-rot" #[o, o, o] .nrot
  exp "pick" #[i] .pick
  exp "roll" #[i] .roll
  exp "=" #[o, o] .eq
  exp "<>" #[o, o] .ne

def boolWords : M Unit := do
  let b := TypeId.bool
  exp "not" #[b] .bnot
  exp "and" #[b, b] .band
  exp "or" #[b, b] .bor
  exp "xor" #[b, b] .bxor
  exp "eqv" #[b, b] .beqv

/-- The name of a conversion to a type (`^int`, `^u8`, ...). -/
def convName : Option IntKind → String
  | none => "^int"
  | some k => "^" ++ k.name

def intWords : M Unit := do
  let i := TypeId.int
  for op in Arith.Bin.all do exp op.name #[i, i] (.intBin op)
  for op in Arith.Un.all do exp op.name #[i] (.intUn op)
  for op in Arith.Cmp.all do exp op.name #[i, i] (.intCmp op)
  for op in [Arith.Shift.shl, .shr] do exp op.name #[i, i] (.intShift op)
  exp "/%" #[i, i] .intDivMod
  for dst in none :: IntKind.all.map some do exp (convName dst) #[i] (.conv none dst)

def wordWords (k : IntKind) : M Unit := do
  let t := TypeId.ofKind k
  let i := TypeId.int
  for op in Arith.Bin.all do exp op.name #[t, t] (.wordBin k op)
  for op in Arith.Un.all do exp op.name #[t] (.wordUn k op)
  for op in Arith.Cmp.all do exp op.name #[t, t] (.wordCmp k op)
  for op in Arith.Shift.all do exp op.name #[t, i] (.wordShift k op)
  for op in Arith.Count.all do exp op.name #[t] (.wordCount k op)
  exp "/%" #[t, t] (.wordDivMod k)
  if k.wide?.isSome then exp "*x" #[t, t] (.mulX k)
  exp "*h" #[t, t] (.mulH k)
  exp "*hl" #[t, t] (.mulHL k)
  for dst in none :: IntKind.all.map some do exp (convName dst) #[t] (.conv (some k) dst)

def objectWords : M Unit := do
  let ty := TypeId.type
  let o := TypeId.object
  let m ← get
  let str := m.strType
  exp "new" #[ty] .new
  exp "name" #[ty] .typeName
  exp "array" #[ty] (.arrayType false)
  exp "array&" #[ty] (.arrayType true)
  exp "subtype" #[ty, ty] .subtype
  exp "close" #[ty] .closeType
  exp "+" #[str, str] .strConcat
  exp "fail" #[str] .fail
  exp "to-string" #[o] .toString
  exp "type-of" #[o] .typeOf
  exp "subtype?" #[ty, ty] .isSubtype
  exp "print" #[o] .print
  exp "println" #[o] .println
  exp "read-byte" #[] .readByte
  exp "eof?" #[] .atEof
  exp "write-byte" #[TypeId.ofKind .u8] .writeByte
  exp "yield" #[] .yield

def interpreterWords : M Unit := do
  let str := (← get).strType
  let objs := (← get).objArrayType
  let o := TypeId.object
  let i := TypeId.int
  let b := TypeId.bool
  let ty := TypeId.type
  let imm (n : String) (x : Native) : M Unit := do
    discard <| register (std n) #[] (.prim (std n) (.native x)) (immediate := true)
    exportName (std n)
  imm ":" .colon
  imm ";" .semicolon
  nat "next-token" #[] .nextToken
  nat "pushback-token" #[str] .pushbackToken
  nat "complete-name" #[str] .completeName
  nat "parse-constant" #[str] .parseConstant
  nat "literal" #[o] .literal
  nat "compile-call" #[str] .compileCall
  nat "interpret-name" #[str] .interpretName
  nat "run-interpreter" #[str] .runInterpreter
  nat "cs-ahead" #[] .ahead
  nat "cs-ahead-if" #[] .aheadIf
  nat "cs-ahead-ifnot" #[] .aheadIfNot
  nat "cs-resolve" #[] .resolve
  nat "cs-mark" #[] .mark
  nat "cs-again" #[] .again
  nat "cs-again-if" #[] .againIf
  nat "cs-again-ifnot" #[] .againIfNot
  nat "cs-roll" #[i] .csRoll
  nat "cs-pick" #[i] .csPick
  nat "cs-drop" #[] .csDrop
  nat "compile-ret" #[] .compileRet
  nat "define-local" #[str, ty] .defineLocal
  nat "define-local-array" #[str, i, ty] .defineLocalArray
  nat "define-local-embed" #[str, ty] .defineLocalEmbed
  nat "define-local-embed-array" #[str, i, ty] .defineLocalEmbedArray
  nat "do-local" #[str] .doLocal
  nat "start-struct" #[str] .startStruct
  nat "end-struct" #[b] .endStruct
  nat "add-struct-element" #[str, b, objs] .addStructElement
  nat "add-struct-extend" #[ty] .addStructExtend
  nat "add-struct-super" #[ty] .addStructSuper
  nat "set-namespace" #[str] .setNamespace
  nat "import-namespace" #[str] .importNamespace
  nat "add-alias" #[str, str] .addAlias
  nat "export-name" #[str] .exportName
  nat "qualified?" #[str] .isQualified
  nat "raw-name" #[str] .rawName
  nat "namespace-of" #[str] .namespaceOf
  nat "find-type" #[str] .findType
  nat "concat" #[objs, objs] .concatObjects
  nat "check-type-elements" #[objs] .checkTypeElements
  nat "to-type-element" #[str] .toTypeElement
  nat "add-extern" #[str, objs, objs, str] .addExtern
  nat "compiling?" #[] .isCompiling
  nat "add-entry" #[str] .addEntry
  nat "depth" #[] .depth
  exp "DEBUG" #[] (.native .debugStack)

end Kernel

namespace Machine

/-- A machine with every native registered, ready to run `kern.t1`. -/
def boot (target : Target := {}) : Except String Machine :=
  let init : M Unit := do
    Kernel.basicTypes
    Kernel.stackWords
    Kernel.boolWords
    Kernel.intWords
    for k in IntKind.all do Kernel.wordWords k
    Kernel.objectWords
    Kernel.interpreterWords
  match init.run.run { target } with
  | (.ok _, m) => .ok m
  | (.error e, _) => .error s!"kernel initialization failed: {e}"

/-- Interprets a whole source within `fuel` steps (for tests; the program
uses an unbounded loop). -/
def runSource (m : Machine) (file : String) (src : String) (fuel : Nat := 10000000) :
    Except Err Machine := do
  let m ← m.beginSource file src.toUTF8
  let m ← match m.runFor fuel with
    | .ok m => pure m
    | .error (e, _) => throw e
  if m.halted then return m
  else throw { msg := "step budget exhausted", file, pos := m.interp.pos, trace := [] }

end Machine

end T1k
