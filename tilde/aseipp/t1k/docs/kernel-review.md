<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# Kernel review

Can T1K's kernel, the natives of [kernel-abi.md](kernel-abi.md) and what
the kernel's T1K ([`kernel/`](../kernel)) builds on them, be simpler without losing
expressiveness or performance? Reviewed on 2026-10-30, after the memory
model was complete. The user approved A, B, D1 and D3, which are applied;
D2 waits for the self-hosted compiler. The question matters most for the self-hosted
compiler (comp), which must implement every native again; what the
kernel holds, it gets for free.

## What there is

- **48 interpreter natives**: `:` and `;`, tokens (4), compiling (4),
  the control-flow stack (12), locals (5), structures (5), names (8),
  type references (3), `add-extern`, `compiling?`, `add-entry`, `depth`
  and `DEBUG`.
- **Run-time natives**: the type functions, `new` `name` `array`
  `array&` `subtype` `close` `type-of` `subtype?` `arena` `new-in`, the
  stack words (8) and `=` `<>`, the boolean words (5), arithmetic on
  `int` and on each modular type (some 40 words per type, conversions
  included), strings and output (6), the ports (4), `readonly` and
  `freeze`; and per array type 11 accessors, per structure 4 or 5 per
  element and `copy`.
- **The kernel**: the syntax (control structures, locals, quoting,
  `case`, type references, `struct`, `local`, `extern`, `start`,
  namespaces), stack words, counted loops, strings, lists and arena lists,
  buffers, formatting, hashing, hash and sorted maps, sorting.

The layering is sound: every native is either an operation on interpreter
state that T1K cannot express, or a run-time operation that compiled code
needs as one instruction. The proposals below remove the natives that are
neither.

## A. Natives that can move into the kernel

These run only while a script is interpreted, so moving them costs nothing
at run time; the kernel's exported names do not change.

| Natives | Replacement | Natives saved |
| --- | --- | --- |
| `qualified?` `raw-name` `namespace-of` | T1K scanning for `::` (only `alias` uses them) | 3 |
| `concat` | T1K: `make`, then two loops | 1 |
| `check-type-elements` | T1K: the four shapes of a type reference, by `type-of` | 1 |
| `to-type-element` | T1K over `parse-constant`, `complete-name` and a new `type-named ( name -- type )` (find or create), which `struct` and `local` can share | 0 |
| `add-struct-super` | `start-struct` returns the type, and `<sub> T` calls `subtype`, the native that already does this | 1 |
| `define-local` `define-local-array` `define-local-embed` `define-local-embed-array` | one native taking `( name embedded elements -- )` like `add-struct-element`; `define-local ( name type -- )` and the others stay as kernel words, and `define-typed-local` disappears | 3 |
| `cs-ahead` `cs-ahead-if` `cs-ahead-ifnot`, `cs-again` `cs-again-if` `cs-again-ifnot` | `cs-ahead ( kind -- )` and `cs-again ( kind -- )`, with the six names as kernel words | 4 |

Together: 48 interpreter natives become 35.

## B. Run-time natives that other words already express

| Native | Same as | Cost in compiled code |
| --- | --- | --- |
| `subself ( off len a -- )`, on every array type | `dup sub` | one permutation, merged with its neighbours; `ASUBS` leaves the VM |
| `name ( type -- string )` | `to-string`, which renders a type as its name | none; `TNAME` leaves the VM |
| `*h`, on every modular type | `*hl drop` | one more instruction (`MULHL` then a `WPERM`); `MULH` leaves the VM |

## C. Kept, and why

- **Stack words over `pick` and `roll`, `<>` over `= not`, `println`,
  `++` and `--`.** Each is one instruction or none in compiled code (stack
  words become permutations, merged across a sequence); as kernel words
  they would cost a call each, since the code generator does not inline.
- **String `+`, `to-string` and `print`.** One copy, or none (`print`
  writes without allocating); in T1K they would loop over bytes.
- **`min`, `max`, `rotl`, `rotr`, `popcount`, `clz`, `ctz`, `*x`.**
  One instruction each, or C builtins; their T1K forms would be loops or
  several instructions.
- **`new` and `new-in`, `make` and `make-in`.** One family with a "heap"
  pseudo-arena would merge them, but the analysis must see which a path
  takes (a program without a heap must never reach the heap one), which
  separate words give it for free.
- **`readonly` and `freeze`.** The same at run time; the analysis gives
  `freeze` its meaning.
- **`pushback-token`, `cs-pick`, `cs-drop`.** The kernel does not use
  them, but they belong to the metaprogramming interface that programs
  build syntax with.
- **`:` and `;`.** The kernel is written with them.

## D. Additions that would make the kernel simpler

Not removals, but each would let the kernel do with less:

1. **`copy` on arrays** (the elements of one view over another's, of the
   same type and length, as `memmove`). List growth, map growth and string
   building become one instruction instead of a loop, and string `+` could
   then move into the kernel at no cost.
2. **Inlining small kernel words** in the code generator. `<>`, `-rot`,
   `println`, `nip` and the like could then be kernel words at no cost,
   and C's list would shrink. This is compiler work, which may move to T1
   with comp rather than be done in spec.
3. **Counted loops reusing a name.** Two `do i` loops in one function
   collide (`local name collision on i`); `do` could reuse an `int` local
   of the same name.

## Recommendation

Apply A and B: the kernel ABI loses 13 interpreter natives and 3 run-time
words (and the VM 3 instructions), with no change to what programs can
say and no cost at run time beyond one instruction for `*h`. Of D, the
first is worth adding now; the second belongs with the self-hosted
compiler, and the third is a small language change.
