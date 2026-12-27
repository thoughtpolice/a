-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Gen.Emit

open T1k Gen

-- What no program can observe. Merged permutations, C string literals,
-- initializers and the tidiness of the C file are tested through the C
-- that t1k writes (tests/c/).

-- A label that no jump names does not keep permutations apart.
#guard mergePerms #[.op .operm [1, 0], .label 3, .op .operm [1, 0]] ==
  #[.op .operm [2, 0]]
