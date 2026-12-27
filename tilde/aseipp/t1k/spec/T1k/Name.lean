-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: MIT AND Apache-2.0

/-!
# Qualified names

Functions, types and namespaces are named by strings. A name containing
`::` is *qualified*: the part before the first `::` is its namespace and
the rest is its *raw* name. Further `::` belong to the raw name, so
`std:::` is the function `:` of namespace `std`.

Ported from `Names.cs` of the T1 bootstrap (© 2019 Thomas Pornin, MIT;
see `LICENSE-T1.md`).
-/

namespace T1k.Name

/-- The separator between a namespace and a raw name. -/
def sep : String := "::"

/-- Splits a qualified name into its namespace and raw name, at the first
`::`; `none` for an unqualified name. -/
def split? (name : String) : Option (String × String) :=
  match name.splitOn sep with
  | ns :: rest@(_ :: _) => some (ns, sep.intercalate rest)
  | _ => none

/-- Whether the name contains `::`. -/
def isQualified (name : String) : Bool :=
  (split? name).isSome

/-- The namespace of a qualified name. -/
def namespace? (name : String) : Option String :=
  (split? name).map (·.1)

/-- The name without its namespace (the name itself if unqualified). -/
def raw (name : String) : String :=
  match split? name with
  | some (_, r) => r
  | none => name

/-- `ns::raw`. -/
def qualify (ns raw : String) : String :=
  ns ++ sep ++ raw

/-- Adds a prefix and a suffix to the raw part of a name, keeping its
namespace: `decorate "->" "def::x" ""` is `def::->x`. Accessor names are
built this way. -/
def decorate (pre name suf : String) : String :=
  match split? name with
  | some (ns, r) => qualify ns (pre ++ r ++ suf)
  | none => pre ++ name ++ suf

end T1k.Name
