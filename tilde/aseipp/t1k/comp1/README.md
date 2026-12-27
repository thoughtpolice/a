<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# comp1

comp1 is T1K's self-hosted compiler, `t1kc`: a T1K program that comp0, the
Lean implementation ([`../comp0`](../comp0)), compiles to C. It runs the
same kernel and runtime, and must agree with comp0 on every program. The
plan, its constraints and the bootstrapping are in
[docs/selfhost.md](../docs/selfhost.md).

It is not written yet. Each module is a file, one per row of selfhost.md's
table, saying what it will hold; [`t1kc.t1`](t1kc.t1), the entry point,
only prints that t1kc is not written.

```
buck2 build depot-tilde//aseipp/t1k/comp1:t1kc
```

is stage 0: comp0's `t1k` interprets the kernel and then t1kc's sources, in
the order `BUILD` lists them, and compiles `main` to one C file
(`:stage0-c`), which the C++ toolchain compiles. `buck2 test
depot-tilde//aseipp/t1k/comp1:stage0` builds and runs it.
