; SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
; SPDX-License-Identifier: Apache-2.0

; From the eGPU toolchain, examples/hamming_knn.s, unchanged below.

; Nearest neighbour under Hamming distance: 512 32-bit query codes against a
; database of 64 codes (binary embeddings, as in similarity search).
;
; distance = POP(query XOR code); a running minimum under an IF keeps the
; best index (first one wins ties).
;
;   egpu-emu examples/hamming_knn.s --dump BEST:8:u32

Q = 512
D = 64
        .threads Q

        .data
DB:     .for i = 0, D
        .word (i * 2654435761 + 12345) & 0xFFFFFFFF
        .endfor
QUERY:  .for i = 0, Q               ; database codes with a few flipped bits
        .word (((i % D) * 2654435761 + 12345) ^ (1 << (i % 32)) ^ (i * 0x01010101 & 0x00110000)) \
              & 0xFFFFFFFF
        .endfor
BEST:   .space Q
DIST:   .space Q

        .text
        TDX      R0
        LOD      R1, (R0)+QUERY
        CLR      R2                 ; database index
        LOD      R3, #1
        LOD      R4, #33            ; best distance so far (more than 32)
        CLR      R5                 ; best index
        NOP      16
        .loop D
        LOD      R6, (R2)+DB        ; the same code for every thread
        NOP      17
        XOR      R7, R6, R1
        POP      R7, R7
        IF.LT    R7, R4
        MOV      R4, R7
        MOV      R5, R2
        ENDIF
        ADD      R2, R2, R3
        .endloop
        STO      R5, (R0)+BEST
        STO      R4, (R0)+DIST
        STOP
