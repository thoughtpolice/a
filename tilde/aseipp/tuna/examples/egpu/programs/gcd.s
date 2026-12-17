; SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
; SPDX-License-Identifier: Apache-2.0

; From the eGPU toolchain, examples/gcd.s, unchanged below.

; Greatest common divisor of 512 pairs of 32-bit numbers: binary GCD
; (Stein's algorithm) in a data-dependent loop.
;
; There is no count-trailing-zeros instruction, but ctz(x) = POP((x & -x) - 1).
; Swapping into (min, max) uses the unsigned MIN/MAX.  Each pair leaves the
; loop when b reaches zero, and the loop ends when every pair has: as many
; iterations as the slowest pair needs, instead of the 64 that 32-bit inputs
; could need in the worst case.  .do/.enddo write the loop (IF.NE, WHILE.NE,
; JANY, ENDIF), and .autonop works out every NOP, flag latency included.
;
;   egpu-emu examples/gcd.s --dump G:8:u32

N = 512
        .threads N
        .autonop

        .data
A:      .for i = 0, N               ; pairs built around a known common factor
g_ = (i % 9 + 1) * (1 << (i % 5)) * (i % 3 == 0 ? 7 : 1)
        .word g_ * (((i * 7919) % 50021) * 2 + 1)
        .endfor
B:      .for i = 0, N
g_ = (i % 9 + 1) * (1 << (i % 5)) * (i % 3 == 0 ? 7 : 1)
        .word g_ * (((i * 104729) % 70001) + 3)
        .endfor
G:      .space N

        .text
        .macro CTZ d, x, t          ; d = number of trailing zeros of x
        NEG      \t, \x
        AND      \t, \t, \x
        SUB      \t, \t, R10
        POP      \d, \t
        .endm
        TDX      R0
        LOD      R1, (R0)+A
        LOD      R2, (R0)+B
        LOD      R10, #1
        CLR      R11                ; 0
        OR       R3, R1, R2
        CTZ      R4, R3, R5         ; k: common factors of two
        CTZ      R6, R1, R5
        SHR.U32  R1, R1, R6         ; a odd
        .do      NE R2, R11         ; pairs not done yet enter the loop
        CTZ      R6, R2, R5
        SHR.U32  R2, R2, R6         ; b odd
        MIN.UINT32 R7, R1, R2
        MAX.UINT32 R8, R1, R2
        MOV      R1, R7             ; a = min
        SUB      R2, R8, R7         ; b = max - min (even, or zero when done)
        .enddo   NE R2, R11         ; done pairs leave it
        SHL      R1, R1, R4
        STO      R1, (R0)+G
        STOP
