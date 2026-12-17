; SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
; SPDX-License-Identifier: Apache-2.0

; From the eGPU toolchain, examples/prefix_sum.s, unchanged below.

; Inclusive prefix sum (scan) of 512 integers, Hillis-Steele style.
;
; Step d (= 1, 2, 4, ... 256): every thread adds the value d places to its
; left.  Lockstep execution makes the in-place update safe: all threads load
; before any thread stores.  A zero pad below the array stands in for the
; values left of element 0, so no predicate is needed.
;
;   egpu-emu examples/prefix_sum.s --dump SCAN+504:8:i32

N = 512
        .threads N

        .data
PAD:    .space N / 2                ; zeros for "x[t - d]" with t < d
SCAN:   .for i = 0, N
        .word (i * 7919) % 23 - 9
        .endfor

        .text
        TDX      R0
        LOD      R1, (R0)+SCAN
        .for s = 0, log2(N)
        LOD      R2, (R0)+SCAN-(1 << s)
        ADD      R1, R1, R2
        STO      R1, (R0)+SCAN
        .endfor
        STOP
