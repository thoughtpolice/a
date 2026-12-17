; SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
; SPDX-License-Identifier: Apache-2.0

; From the eGPU toolchain, examples/collatz.s, unchanged below.

; Collatz stopping times of 1..N: how many steps of n -> n/2 (n even) or
; n -> 3n + 1 (n odd) until n reaches 1.
;
; The number of steps is not known in advance, so a hardware loop would need
; a guessed bound.  A data-dependent loop (the `branch` extension) runs until
; the last thread reaches 1: .do/.enddo open a loop level with IF, take
; finished threads out of it with WHILE and repeat with JANY while any thread
; is left.  The step itself is an IF/ELSE nested inside the loop.  NOP auto
; leaves the assembler to count the NOPs a result needs.
;
;   egpu-emu examples/collatz.s --dump STEPS:32:u32

N = 512
        .threads N

        .data
STEPS:  .space N

        .text
        TDX      R0
        LOD      R1, #1
        CLR      R2                 ; 0
        CLR      R3                 ; steps
        ADD      R4, R0, R1         ; n = thread + 1
        NOP      auto
        .do      NE R4, R1          ; the loop level: n = 1 needs no steps
        AND      R5, R4, R1
        IF.EQ    R5, R2             ;   even:
        SHR.U32  R4, R4, R1         ;     n = n / 2
        ELSE                        ;   odd:
        ADD      R6, R4, R4
        ADD      R6, R6, R4
        ADD      R4, R6, R1         ;     n = 3n + 1
        ENDIF
        ADD      R3, R3, R1
        .enddo   NE R4, R1          ; threads at 1 leave the loop
        STO      R3, (R0)+STEPS
        STOP
