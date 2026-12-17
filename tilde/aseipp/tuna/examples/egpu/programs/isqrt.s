; SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
; SPDX-License-Identifier: Apache-2.0

; From the eGPU toolchain, examples/isqrt.s, unchanged below.

; Integer square root of 512 unsigned 32-bit numbers, digit by digit:
; 16 rounds of compare-and-subtract under an unsigned predicate (IF.HS).
;
;   egpu-emu examples/isqrt.s --dump ROOT:8:u32

N = 512
        .threads N

        .data
NUM:    .for i = 0, N
        .word (i * i * 2654435761 + i * 40503) & 0xFFFFFFFF
        .endfor
ROOT:   .space N

        .text
        TDX      R0
        LOD      R1, (R0)+NUM       ; remainder
        CLR      R2                 ; result
        LOD.HI   R3, #0x4000        ; bit = 1 << 30
        LOD      R4, #1
        LOD      R5, #2
        NOP      16
        .loop 16
        ADD      R6, R2, R3         ; result + bit
        IF.HS    R1, R6
        SUB      R1, R1, R6
        SHR.U32  R2, R2, R4
        ADD      R2, R2, R3
        ELSE
        SHR.U32  R2, R2, R4
        ENDIF
        SHR.U32  R3, R3, R5         ; bit >>= 2
        .endloop
        STO      R2, (R0)+ROOT
        STOP
