<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# The T1K kernel

Everything a T1K program sees beyond the lexer is defined here, in T1K, on
top of a small set of natives ([kernel-abi.md](../docs/kernel-abi.md)):
the control structures, local variables, quoting, nested interpreters,
structure and local declarations, namespaces, and the library. Both
implementations of T1K ([spec](../spec) and, later, [comp](../comp)) run
these same files, so whatever can be written here instead of natively, is.

An implementation interprets the files in the order of their names, each
as a source of its own, before the program's; each starts by making `std`
the current namespace.

| File | Contents |
| --- | --- |
| [`00-control.t1`](00-control.t1) | the control-flow stack, and `if`, `begin`, `while` and the rest |
| [`01-syntax.t1`](01-syntax.t1) | the equality of arrays, locals, quoting, `case`, type references, `struct`, `local`, `extern`, `start` |
| [`02-names.t1`](02-names.t1) | names, namespaces, and the metaprogramming words exported for programs |
| [`03-words.t1`](03-words.t1) | stack words, counted loops, integers, strings, types |
| [`04-lists.t1`](04-lists.t1) | growable lists, on the heap or in an arena |
| [`05-text.t1`](05-text.t1) | byte buffers, formatting |
| [`06-maps.t1`](06-maps.t1) | hashing, hash maps, sorted maps |

**Conventions.** A comment of the form `( a b -- c )` gives a word's stack
effect: what it takes (top of the stack last) and what it leaves. Words
marked "immediate" run when the interpreter reads them, while a function is
being built; their stack effect is what they do at that moment, and the
comment then says what the code they build does when it runs. An unmarked
word is an ordinary function.

Derived from `kern.t1` of the T1 bootstrap (© 2019 Thomas Pornin, MIT; see
[`LICENSE-T1.md`](../LICENSE-T1.md)), which defined `case`, `(`, `struct`
and `local` this way and implemented the rest in C#.
