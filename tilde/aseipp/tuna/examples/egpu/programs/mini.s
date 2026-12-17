; SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
; SPDX-License-Identifier: Apache-2.0

; The smallest program with a result: OUT[t] = t + 3 on 32 threads, a
; thread-space operation, an immediate, a load of nothing, a store and
; STOP, for the three engines to be compared on tick by tick (the cycle
; semantics of Tuna takes a while per tick on this design).

N = 32
        .threads N
        .autonop

        .data
OUT:    .space N

        .text
        TDX      R0
        LOD      R1, #3
        ADD      R2, R0, R1
        STO      R2, (R0)+OUT
        STOP
