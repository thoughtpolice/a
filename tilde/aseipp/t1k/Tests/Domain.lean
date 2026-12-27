-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Analysis.Domain

open T1k Analysis

def u8 : TypeId := TypeId.ofKind .u8
def ref (t : TypeId) (r : Region) : AVal := { ty := t, region := r }

-- Sets are sorted without duplicates, so equal sets are equal.
#guard (ASet.empty.insert (ref 20 .heap)).insert (ref 15 .static) ==
  (ASet.empty.insert (ref 15 .static)).insert (ref 20 .heap)
#guard ((ASet.ofType TypeId.int).insert { ty := TypeId.int }).vals.size == 1

-- Joining: union, but restricted types (booleans and integers, `std::int`
-- included) merge only with themselves.
#guard (ASet.join (ASet.single (ref 15 .static)) (ASet.single (ref 20 .heap))).toOption.map
  (·.vals.size) == some 2
#guard (ASet.join (ASet.ofType TypeId.int) (ASet.single (ref 20 .heap))).toOption.isNone
#guard (ASet.join (ASet.ofType u8) (ASet.ofType u8)).toOption == some (ASet.ofType u8)
#guard (ASet.join (ASet.ofType u8) (ASet.ofType TypeId.bool)).toOption.isNone
#guard (ASet.join (ASet.ofType u8) (ASet.ofType TypeId.int)).toOption.isNone
#guard (ASet.join ASet.empty (ASet.ofType u8)).toOption == some (ASet.ofType u8)
#guard (ASet.ofType u8).subset ((ASet.ofType u8).insert (ref 3 .heap))

-- Regions: static and heap outlive everything, frames outlive descendants.
def anc (m n : NodeId) : Bool := m ≤ n   -- a chain 0 → 1 → 2 → ...
#guard outlives anc .heap (.frame 3 0)
#guard outlives anc (.frame 1 0) (.frame 2 5)
#guard !outlives anc (.frame 2 0) (.frame 1 0)
#guard !outlives anc (.frame 2 0) .heap
#guard !outlives anc (.frame 2 0) .static
