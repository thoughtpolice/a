-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Value

open T1k

#guard IntKind.all.map (·.width) == [8, 16, 32, 64, 8, 16, 32, 64]
#guard IntKind.i8.min == -128 && IntKind.i8.max == 127
#guard IntKind.u64.max == 18446744073709551615
#guard IntKind.ofName? "i16" == some .i16 && IntKind.ofName? "int" == none
#guard IntKind.all.all fun k => (k.wide?.map (·.width)).all (· == 2 * k.width)

#guard ({} : Target).intMin == -2147483648 && ({} : Target).intMax == 2147483647
#guard ({ intBits := 16 } : Target).intFits 32767 && !({ intBits := 16 } : Target).intFits 32768

-- Basic type ids are distinct and below `basicCount`.
#guard let ids := [TypeId.object, .bool, .int, .type] ++ IntKind.all.map TypeId.ofKind
  ids.eraseDups.length == TypeId.basicCount && ids.all (· < TypeId.basicCount)
#guard IntKind.all.all fun k => TypeId.kind? (TypeId.ofKind k) == some k

#guard Value.ofInt .u8 300 == Value.ofInt .u8 44
#guard (Value.ofInt .i8 (-1)).basicToString == "-1"
#guard (Value.ofInt .u8 (-1)).basicToString == "255"
#guard Slot.init TypeId.bool == some (.bool false)
#guard Slot.init (TypeId.ofKind .u16) == some (Value.ofInt .u16 0)
#guard Slot.init TypeId.int == some (.int 0)
#guard Slot.init TypeId.object == none
#guard Slot.init 99 == none
