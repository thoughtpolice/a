; SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
; SPDX-License-Identifier: Apache-2.0

; From the eGPU toolchain, examples/floyd_warshall.s, unchanged below.

; All-pairs shortest paths (Floyd-Warshall) on a 16-node weighted graph.
;
; Thread (i, j) owns d[i][j].  Step k broadcasts row k and column k through
; shared memory and every thread relaxes d[i][j] = min(d[i][j], d[i][k] +
; d[k][j]) with the integer MIN.  "No edge" is a large value that cannot
; overflow when two of them are added.
;
;   egpu-emu examples/floyd_warshall.s --dump DIST:16:i32

N = 16
INF = 1 << 20
        .threads N, N               ; TDX = j, TDY = i

        .data
DIST:   .for e = 0, N * N
i_ = e / N
j_ = e % N
        .word i_ == j_ ? 0 : ((i_ * 5 + j_ * 3) % 7 < 3 ? 1 + (i_ * 7 + j_ * 11) % 9 : INF)
        .endfor

        .text
        TDX      R0                 ; j
        TDY      R1                 ; i
        LOD      R2, #log2(N)
        SHL      R3, R1, R2         ; i * N
        ADD      R4, R3, R0         ; &d[i][j]
        NOP      8
        LOD      R5, (R4)+DIST
        .for k = 0, N
        LOD      R6, (R3)+DIST+k    ; d[i][k]
        LOD      R7, (R0)+DIST+k*N  ; d[k][j]
        NOP      17
        ADD      R8, R6, R7
        MIN.INT32 R5, R5, R8
        STO      R5, (R4)+DIST
        NOP      4
        .endfor
        STOP
