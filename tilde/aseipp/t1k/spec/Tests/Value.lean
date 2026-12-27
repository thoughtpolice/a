-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Value

open T1k

-- What no program can observe. The integer kinds, the target's range of
-- std::int and initial values are tested by the shared tests (tests/arith/).

#guard IntKind.ofName? "i16" == some .i16 && IntKind.ofName? "int" == none

-- Basic type ids are distinct and below `basicCount`.
#guard let ids := [TypeId.object, .bool, .int, .type] ++ IntKind.all.map TypeId.ofKind
  ids.eraseDups.length == TypeId.basicCount && ids.all (· < TypeId.basicCount)
#guard IntKind.all.all fun k => TypeId.kind? (TypeId.ofKind k) == some k
