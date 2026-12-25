<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# gawk 5.3.2

A current GNU awk for the packages whose scripts need more than the
[3.0.4](../gawk-final/README.md) the early stages build with; glibc wants 3.1.2
or later. [GCC 13.5](../gcc13/README.md) and musl 1.2.5 build it, and
[Bison 3.4.1](../bison-final/README.md) generates both of its parsers from
their grammars. `config.h` states what configure finds, without readline,
MPFR, translations, loadable extensions or persistent memory.

gawk runs commands with `/bin/sh`, which no action has, so it takes a shell
from `BOOTSTRAP_SHELL` first. `:gawk` names the bootstrapped Bash there.

```sh
buck2 test cellar//bootstrap/stage1/gawk53:
```
