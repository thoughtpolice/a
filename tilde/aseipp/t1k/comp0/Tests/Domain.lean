-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Analysis.Domain

open T1k Analysis

-- What no program can observe. Which merges the analysis allows, and which
-- regions outlive which, are tested by the shared tests (tests/analysis/).

def ref (t : TypeId) (r : Region) : AVal := { ty := t, region := r }

-- Sets are sorted without duplicates, so equal sets are equal.
#guard (ASet.empty.insert (ref 20 (.heap 0 0))).insert (ref 15 .static) ==
  (ASet.empty.insert (ref 15 .static)).insert (ref 20 (.heap 0 0))
#guard ((ASet.ofType TypeId.int).insert { ty := TypeId.int }).vals.size == 1
#guard (ASet.ofType (TypeId.ofKind .u8)).subset ((ASet.ofType (TypeId.ofKind .u8)).insert (ref 3 (.heap 0 0)))
