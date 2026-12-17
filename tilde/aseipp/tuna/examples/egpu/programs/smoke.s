; SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
; SPDX-License-Identifier: Apache-2.0

; A short program over the integer core: every implemented instruction
; class, the three thread-space widths, the predicates and the sequencer,
; on 32 threads (two wavefronts) and a 16-word table, so that the cycle
; semantics of Tuna runs it in a few hundred cycles. The results go to
; OUT, one row of N words per test, by thread.

N = 32
        .threads N
        .autonop

        .data
OUT:    .space 20 * N
TAB:    .word 3, 1, 4, 1, 5, 9, 2, 6, 5, 3, 5, 8, 9, 7, 9, 3

        .text
        TDX      R0                 ; t
        LOD      R1, #1
        LOD      R2, #-3            ; INT32 immediate
        LOD.U32  R3, #40000         ; UINT32 immediate
        LOD.FP32 R4, #1.5           ; FP32 immediate (its bits)
        SHL      R5, R0, R1         ; 2t
        ADD      R6, R5, R2         ; 2t - 3
        SUB      R7, R2, R0         ; -3 - t
        NEG      R8, R7             ; 3 + t
        ABS      R9, R6             ; |2t - 3|
        MAX      R10, R6, R0        ; max(2t - 3, t), signed
        MIN.U32  R11, R6, R0        ; min(2t - 3, t), unsigned
        MUL16LO  R12, R6, R8        ; (2t - 3)(3 + t)
        MUL16HI  R13, R3, R3        ; the low halves of 40000 squared, signed, >> 16
        MUL24LO  R14, R6, R6        ; (2t - 3)^2
        MUL24HI.U32 R15, R3, R3     ; 40000^2 >> 24
        AND      R16, R6, R3
        OR       R17, R6, R3
        XOR      R18, R6, R3
        NOT      R19, R6
        CNOT     R20, R16           ; 1 where R16 == 0
        BVS      R21, R6
        POP      R22, R6
        SHR.U32  R23, R6, R1        ; logical
        SHR      R24, R6, R1        ; arithmetic
        STO      R4, (R0)+OUT
        STO      R6, (R0)+OUT+N
        STO      R7, (R0)+OUT+2*N
        STO      R8, (R0)+OUT+3*N
        STO      R9, (R0)+OUT+4*N
        STO      R10, (R0)+OUT+5*N
        STO      R11, (R0)+OUT+6*N
        STO      R12, (R0)+OUT+7*N
        STO      R13, (R0)+OUT+8*N
        STO      R14, (R0)+OUT+9*N
        STO      R15, (R0)+OUT+10*N
        STO      R16, (R0)+OUT+11*N
        STO      R17, (R0)+OUT+12*N
        STO      R18, (R0)+OUT+13*N
        STO      R19, (R0)+OUT+14*N
        STO      R20, (R0)+OUT+15*N
        STO      R21, (R0)+OUT+16*N
        STO      R22, (R0)+OUT+17*N
        STO      R23, (R0)+OUT+18*N
        STO      R24, (R0)+OUT+19*N
        ; A gather, TAB[t mod 16], and a hardware loop over it.
        LOD      R26, #15
        AND      R25, R0, R26       ; t mod 16
        LOD      R27, (R25)+TAB
        CLR      R28
        .loop 4
        ADD      R28, R28, R27      ; 4 * TAB[t mod 16]
        .endloop
        ; Predicates: the odd threads double, the others negate.
        AND      R29, R0, R1        ; t mod 2
        IF.EQ    R29, R1
        ADD      R28, R28, R28
        ELSE
        NEG      R28, R28
        ENDIF
        ; A data-dependent loop: count TAB[t mod 16] down to zero.
        CLR      R30
        CLR      R31
        .do      NE R27, R31
        SUB      R27, R27, R1
        ADD      R30, R30, R1       ; the steps taken
        .enddo   NE R27, R31
        ; A subroutine, and the narrow thread spaces.
        JSR      subr
        ADD.w4   R28, R28, R1       ; lanes 0..3 of every wavefront
        ADD.t0   R28, R28, R1       ; thread 0 only
        ADD.wf0  R30, R30, R1       ; wavefront 0 only
        STO      R28, (R0)+OUT      ; over the first three rows
        STO      R30, (R0)+OUT+N
        STO.w1   R29, (R0)+OUT+2*N  ; lane 0 of each wavefront
        STOP
subr:   ADD      R28, R28, R2
        RTS
