<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# Dumps

Canonical text forms of what an implementation makes of a program:
`t1k --dump tokens|code|analysis FILE...`. comp prints the
same forms, so each of its modules can be compared with spec's on every
test as soon as it is written: the lexer on the tokens of every source
before the interpreter exists, the interpreter on the code it builds before
the analysis exists, the analysis on the graph it finds
([bootstrap.md](bootstrap.md), plan E). An implementation that dumps has
the lit feature `dump`.

Nothing in a dump depends on how an implementation numbers what it makes:
types are written by name, and objects are numbered `@0`, `@1`, ... in the
order the dump first mentions them.

## Tokens

For each file, a line `file PATH`, then one line per token, `LINE:COL KIND
TEXT`, where the position is the token's first byte (lines and columns from
1, columns in bytes) and

| Kind | Text |
| --- | --- |
| `word` | the word |
| `string` | the string's bytes, quoted: printable ASCII as itself except `"` and `\`, written `\"` and `\\`; any other byte as `\xHH` (lower case) |
| `char` | the character's code, in decimal |
| `punct` | the character: `( ) [ ] { } '` |

The files are not interpreted, so the tokens are the lexer's alone, not
what a program reading tokens would make of them. A lexing error ends the
dump with the error, as interpreting would report it.

## Code

The files are interpreted after the kernel as compiling them would (no
input is read, and `start` declares an entry point without running it),
every type that is still open is closed, and then come the functions the
files registered, in the order they were registered:

- `fn NAME (PARAMS) = PRIM` for a primitive (a type's function, an
  accessor), `fn NAME (PARAMS)` then its code for a function of code, with
  ` immediate` after the parameters of an immediate one. `PARAMS` are type
  names, the top of the stack last, or `<nothing>`.
- In a function of code: `locals TYPE...` (the declared types of its
  locals, in order), `array NAME LEN TYPE [embedded]` for each local array,
  `instance TYPE` for each local instance, then one line per opcode,
  `INDEX OPCODE`.

| Opcode | Meaning |
| --- | --- |
| `call NAME` | a call through dispatch |
| `callfn NAME (PARAMS)` | a call of that registration, without dispatch |
| `const VALUE` | pushes a constant |
| `getlocal I`, `putlocal I TYPE` | local variable `I`, written with its declared type |
| `getlocalidx A`, `putlocalidx A TYPE`, `reflocalidx A`, `viewlocal A TYPE` | local array `A` |
| `reflocal I` | local instance `I` |
| `jump T`, `jumpif T`, `jumpifnot T`, `ret` | control |
| `prim PRIM` | a primitive, run directly |

A value is `bool true`, `int -3`, `u8 255` (the modular kinds by name,
signed ones as signed numbers), `type NAME`, or an object's number, with `
readonly` after it for a read-only reference. A primitive is its name in
spec (the constructor of `T1k.Prim`) and its arguments, with types by name
and objects by number: `fieldGet def::point 0`, `wordBin u8 add`.

Last come the objects, in the order they were first mentioned, each as
`object @N` and its contents:

| Object | Contents |
| --- | --- |
| a structure | `struct TYPE`, then a line per field (`field VALUE`, or `field uninitialized`), per embedded instance (`instance @N`) and per embedded array (`array @N`, its storage) |
| an array | `array TYPE @N OFF LEN [readonly]`: the storage it views and the part of it, or `array TYPE uninitialized` |
| storage | `bytes "..."` for an array of `std::u8`, quoted as strings are above; otherwise `chunk LEN` and a line per element |
| an arena | `arena TYPE USED` |

## Analysis

The files are interpreted and analysed as `--check` would. For each entry
point, a line `entry NAME`, then the call graph from it: a node per
function and context ([design.md](design.md), section 4), numbered from
`@0`, the entry point, in the order the calls reach them, depth first in
the order of the code. Each node is

```
node @N FUNCTION
  key SET...
  call OPCODE FUNCTION @M
  returns SET...
```

`key` is the node's context, a set per slot from the top of the stack
(none for a function that reaches no slot);
`call` a call it makes, by the index of the opcode, and the node it enters,
one line per call and function it may resolve to, in the order of the code;
`returns` the stack it returns, the part above its key (nothing after the
word for an empty one), or `returns nothing` if it never returns.

A set is `{VALUE, ...}`, its values in the order of their text, each a type
name and then, as they apply: `of TYPE` for a type value that denotes a
known type, `= N` for an integer constant, the region (`static`, `heap
FUNCTION OPCODE` for an allocation site, `frame @N K` and `arena @N K` for
local instance or arena `K` of node `@N`), and `readonly`.
