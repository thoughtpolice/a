; SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
; SPDX-License-Identifier: Apache-2.0

; From the eGPU toolchain, examples/cordic.s, unchanged below.

; CORDIC: sine and cosine of 512 angles with shifts and adds only.
;
; Fixed point Q2.29.  Each of 24 iterations rotates (x, y) by +-atan(2^-i);
; the direction depends on the sign of the remaining angle, so the update is
; an IF/ELSE.  The shift amount i lives in a register (SHR.INT32 by a
; variable count), and the atan table is a broadcast load.
;
;   egpu-emu examples/cordic.s --dump COS:8:i32

N = 512
ITERS = 24
ONE = 1 << 29                       ; 1.0 in Q2.29
        .threads N

        .data
ANGLE:  .for i = 0, N               ; -pi/2 .. pi/2
        .word round((-pi / 2 + pi * i / (N - 1)) * ONE)
        .endfor
ATAN:   .for i = 0, ITERS
        .word round(atan2(1.0, pow(2.0, i)) * ONE)
        .endfor
COS:    .space N
SIN:    .space N

        .text
        TDX      R0
        LOD      R1, (R0)+ANGLE     ; z
        LI       R2, round(0.6072529350088813 * ONE), R9   ; x = K (the CORDIC gain)
        CLR      R3                 ; y
        CLR      R4                 ; i
        CLR      R5                 ; 0
        LOD      R6, #1
        NOP      16
        .loop ITERS
        LOD      R7, (R4)+ATAN      ; atan(2^-i)
        SHR.INT32 R8, R3, R4        ; y >> i
        SHR.INT32 R9, R2, R4        ; x >> i
        ADD      R4, R4, R6
        IF.GE.INT32 R1, R5          ; z >= 0: rotate by -atan
        SUB      R2, R2, R8
        ADD      R3, R3, R9
        SUB      R1, R1, R7
        ELSE                        ; z < 0: rotate by +atan
        ADD      R2, R2, R8
        SUB      R3, R3, R9
        ADD      R1, R1, R7
        ENDIF
        .endloop
        STO      R2, (R0)+COS
        STO      R3, (R0)+SIN
        STOP
