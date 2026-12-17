; SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
; SPDX-License-Identifier: Apache-2.0

; From the eGPU toolchain, examples/fir_q15.s, unchanged below.

; 16-tap FIR low-pass filter in Q15 fixed point, one output per thread.
;
; Integer DSP on the INT ALU: MUL16LO multiplies the 16-bit operands into a
; Q30 product, SHR.INT32 by 15 brings it back to Q15, and MIN/MAX saturate
; the result to 16 bits.  The coefficients are a Hann-windowed sinc computed
; by the assembler.
;
;   egpu-emu examples/fir_q15.s --dump Y:8:i32

N = 512
TAPS = 16
FC = 0.1                            ; cut-off, fraction of the sample rate
        .threads N

        .data
H:      .for k = 0, TAPS
m_ = k - (TAPS - 1) / 2.0
        .word round(32767 * 2 * FC * (m_ == 0 ? 1.0 : sin(2 * pi * FC * m_) / (2 * pi * FC * m_)) \
                    * (0.5 - 0.5 * cos(2 * pi * (k + 0.5) / TAPS)))
        .endfor
        .space TAPS - 1             ; x[n] = 0 for n < 0
X:      .for i = 0, N
        .word round(14000 * sin(2 * pi * 7 * i / N) + 9000 * sin(2 * pi * 150 * i / N))
        .endfor
Y:      .space N

        .text
        TDX      R0                 ; n
        CLR      R1                 ; accumulator
        MOV      R2, R0             ; x index n - k
        CLR      R3                 ; tap index k
        LOD      R4, #1
        LOD      R5, #15
        .loop TAPS
        LOD      R6, (R3)+H         ; h[k] (every thread loads the same word)
        LOD      R7, (R2)+X         ; x[n - k]
        ADD      R3, R3, R4
        SUB      R2, R2, R4
        MUL16LO.INT32 R8, R6, R7    ; Q15 * Q15 = Q30
        SHR.INT32 R8, R8, R5        ; back to Q15 (truncating)
        ADD      R1, R1, R8
        .endloop
        LI       R9, 32767
        LI       R10, -32768
        MIN.INT32 R1, R1, R9        ; saturate
        MAX.INT32 R1, R1, R10
        STO      R1, (R0)+Y
        STOP
