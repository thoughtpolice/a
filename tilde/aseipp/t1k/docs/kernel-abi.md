<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# The kernel ABI

The kernel ([`kernel/`](../kernel)) is written in T1K on top of the natives listed here. Every
implementation of T1K provides exactly these, with these names, parameter
types and stack effects; everything else is the kernel's. The Lean
implementation registers them in `spec/T1k/Kernel.lean`.

Stack effects read `( before -- after )`, top of the stack last. *Exported*
natives are in the export list of `std`, so every namespace sees them
unqualified; the others are reached as `std::name`, or unqualified from
the kernel itself, which is in namespace `std`.

## Types

| Name | Params | Effect | Exported |
| --- | --- | --- | --- |
| `object` `bool` `int` `type` `u8` ... `i64` `any-array` `any-array&` `any-arena` `string` | | `( -- type )` | yes |
| any type's name `T` | | `( -- type )` the type function, registered when `T` is first named | if `T` is |
| `new` | type | `( type -- obj )` closes a structure type and instantiates it on the heap; for an array type, an uninitialized view; not for an arena | yes |
| `arena` | int | `( n -- type )` the type of arenas of `n` bytes, a positive multiple of 8, `(n std::arena)`, a sub-type of `std::any-arena` | yes |
| `new-in` | type any-arena | `( type arena -- obj )` as `new`, in the arena | yes |
| `array` `array&` | type | `( elem -- array-type )` creates the array type and its accessors on first use | yes |
| `subtype` | type type | `( sub super -- )` | yes |
| `close` | type | `( type -- )` closes a structure, registering its accessors | yes |
| `type-of` | object | `( v -- type )` the run-time type of a value | yes |
| `subtype?` | type type | `( sub super -- bool )` | yes |

`std::string` is another name for `(std::u8 std::array)`. Every
`(T std::array)` is a sub-type of `std::any-array`, every `(T std::array&)`
of `std::any-array&`.

## Stack and equality

| Name | Params | Effect |
| --- | --- | --- |
| `dup` | object | `( a -- a a )` |
| `drop` | object | `( a -- )` |
| `swap` | object object | `( a b -- b a )` |
| `over` | object object | `( a b -- a b a )` |
| `rot` | object object object | `( a b c -- b c a )` |
| `-rot` | object object object | `( a b c -- c a b )` |
| `pick` | int | `( x_n ... x_0 n -- x_n ... x_0 x_n )` |
| `roll` | int | `( x_n ... x_0 n -- x_n-1 ... x_0 x_n )` |
| `=` `<>` | object object | `( a b -- bool )` same reference, or same basic value of the same type |

All exported.

## Booleans and integers

All exported. For `std::bool`: `not` `( a -- b )`; `and` `or` `xor` `eqv`
`( a b -- c )`.

For `std::int` (checked; every result outside the target's range aborts)
and each modular type `T` (wrapping), with operands of the same type:

| Name | Effect | Notes |
| --- | --- | --- |
| `+` `-` `*` `/` `%` `min` `max` | `( a b -- c )` | `/` and `%` truncate; division by zero aborts |
| `and` `or` `xor` `eqv` | `( a b -- c )` | bitwise; on `int`, of its two's-complement form |
| `neg` `++` `--` `not` | `( a -- b )` | `not` is bitwise |
| `<` `<=` `>` `>=` | `( a b -- bool )` | signed or unsigned by type |
| `<<` `>>` | `( a n -- b )` | `n` is an `int`; negative aborts; `>>` is arithmetic on signed types; on `int`, `<<` aborts on overflow |
| `rotl` `rotr` | `( a n -- b )` | modular types only; `n` modulo the width |
| `popcount` `clz` `ctz` | `( a -- n )` | modular types only; result is an `int` |
| `/%` | `( a b -- q r )` | |
| `*x` | `( a b -- c )` | product in the type of twice the width; not on 64-bit types |
| `*hl` | `( a b -- hi lo )` | `lo` is unsigned (`u8` for `i8`) |
| `^int` `^u8` ... `^i64` | `( a -- b )` | conversion; reduces modulo 2^width, sign-extending a signed source; `^int` aborts if out of range |

## Accessors

Registered when a structure closes, for each element named `ns::x` of
structure `S`:

| Element | Accessors |
| --- | --- |
| field of type `F` | `ns::x ( s -- v )`, `ns::->x ( v s -- )` (registered with `(F S)`, so only `F` values dispatch), `ns::Z->x ( s -- )` (back to uninitialized, or zero/false), `ns::x? ( s -- bool )` |
| embedded instance | `ns::x& ( s -- e )` |
| array of `F` fields | `ns::x@ ( i s -- v )`, `ns::->x@ ( v i s -- )`, `ns::Z->x@ ( i s -- )`, `ns::x@? ( i s -- bool )`, `ns::x* ( arr s -- )` makes the `(F std::array)` instance `arr` a view of the elements |
| array of instances | `ns::x@& ( i s -- e )`, `ns::x* ( arr s -- )` with a `(T std::array&)` |

An extension `&& T` is an embedded instance named after `T`: `T& ( s -- t
)`. Accessors of `T` also work on `S`, through the extension.

Each structure `S` also gets `std::copy` (exported), with parameters `S
S`: `( src dst -- )` copies the elements of `src` over those of `dst`
(design.md, section 4.3).

Registered when an array type `A` of element type `E` is created:

| Name | Params | Effect |
| --- | --- | --- |
| `make` | int A | `( n arr -- arr )` points `arr` to `n` new elements (zero, false, uninitialized, or new instances) |
| `make-in` | int A any-arena | `( n arr arena -- arr )` as `make`, in the arena |
| `sub` | int int A A | `( off len src dst -- )` points `dst` to part of `src` |
| `copy` | A A | `( src dst -- )` copies the first elements of `src` over those of `dst`, as many as the shorter has (the contents, for instances); the views may overlap |
| `init?` | A | `( arr -- bool )` |
| `length` | A | `( arr -- n )` |
| `@` `->@` `Z->@` `@?` | int A (`->@`: E int A) | arrays of references: read, write, clear, is initialized |
| `@&` | int A | arrays of instances: `( i arr -- e )` |

## Strings, errors, output

| Name | Params | Effect | Exported |
| --- | --- | --- | --- |
| `+` | string string | `( a b -- a++b )` a new string | yes |
| `fail` | string | `( msg -- )` aborts with `msg` | yes |
| `print` `println` | object | `( v -- )` writes `v` (a string as its bytes), `println` then a newline | yes |
| `to-string` | object | `( v -- string )` what `print` would write | yes |
| `DEBUG` | | `( -- )` prints the stack | yes |

## Capabilities

References are read-write or read-only (design.md, section 4.2): writing
through a read-only reference aborts, and what is read through it is
read-only too, views made from it included.

| Name | Params | Effect | Exported |
| --- | --- | --- | --- |
| `readonly` | object | `( v -- v' )` a read-only reference to the same object; any other value unchanged | yes |
| `freeze` | object | `( v -- v' )` the same, which the analysis proves to leave no other way to write what it reaches (design.md, section 4.4) | yes |

## Ports

The coroutine's interface to its host (design.md, section 6.3). In the
interpreter the input port is standard input and the output port standard
output; a compiled program's host supplies buffers, and the words that
cannot proceed suspend the program until it has.

| Name | Params | Effect | Exported |
| --- | --- | --- | --- |
| `read-byte` | | `( -- u8 )` the next input byte; waits for input, aborts once the input has ended | yes |
| `eof?` | | `( -- bool )` whether the input has ended; waits until there is input or the host has ended it | yes |
| `write-byte` | u8 | `( b -- )` | yes |
| `yield` | | `( -- )` suspends, returning control to the host; nothing in the interpreter | yes |
| `write-error-byte` | u8 | `( b -- )` writes to standard error (in compiled code, the host's error port) | yes |
| `exit` | int | `( n -- )` ends the program with status `n`, 0 to 255 (aborts otherwise), as the host reports it; interpreting, the files that follow are not read, and nothing is compiled | yes |

## The interpreter

These are what the kernel builds the syntax with. Tokens are strings: a
word or punctuation is itself, a literal string is `"` followed by its
contents, a character constant is `` ` `` followed by the character.

The implementation exports `:` and `;`. The kernel exports, so that
programs may build syntax of their own, those from `next-token` to
`do-local` in the table, `depth`, and `compiling?`; the others are reached
as `std::name`. Where the kernel builds words of its own on these, a note
says so: the kernel's `cs-ahead`, `cs-ahead-if` and `cs-ahead-ifnot` are
`cs-forward` of kinds 0 to 2, its `cs-again` words `cs-backward`, and its
`define-local`, `define-local-array`, `define-local-embed` and
`define-local-embed-array` are `declare-local`; `qualified?`, `raw-name`,
`namespace-of` (for names), `concat`, `to-type-element` and
`check-type-elements` (for type references) are kernel words with no
native at all (docs/kernel-review.md).

| Name | Params | Effect |
| --- | --- | --- |
| `:` | (immediate) | reads `name <qualifiers> ( params )` and starts building a function |
| `;` | (immediate) | finishes the function being built and registers it |
| `next-token` | | `( -- tok )`; aborts at the end of the source |
| `pushback-token` | string | `( tok -- )` |
| `complete-name` | string | `( tok -- name )` qualifies a name token (aliases, then the current namespace); a literal string token gives its contents |
| `parse-constant` | string | `( tok -- v true \| false )` |
| `literal` | object | `( v -- )` compiles `const v` |
| `compile-call` | string | `( name -- )` compiles a call |
| `interpret-name` | string | `( name -- )` runs the immediate function `name`, or compiles a call to it |
| `run-interpreter` | string | `( stop -- array )` runs a nested interpreter, with a stack of its own, up to the token `stop`, and returns what it left |
| `cs-forward` | int | `( kind -- )` compiles a forward jump of the kind (0 always, 1 if true, 2 if false) and pushes it as an origin |
| `cs-resolve` | | pop an origin and point it at the next opcode |
| `cs-mark` | | push the next opcode as a destination |
| `cs-backward` | int | `( kind -- )` pops a destination and compiles a jump of the kind back to it |
| `cs-roll` `cs-pick` | int | rearrange the control-flow stack |
| `cs-drop` | | drop its top entry |
| `compile-ret` | | compile `ret` |
| `declare-local` | string bool (object array) | `( name embedded elements -- )` declares a local from a type reference, as `add-struct-element` an element: a variable (accessors `name`, `->name`), an array (`name@`, `->name@`, `name*`), an instance (`name&`) or an array of instances (`name@&`, `name*`); declaring one again, identically, reuses it |
| `do-local` | string | `( name -- bool )` compiles the accessor `name` if it exists |
| `start-struct` | string | `( name -- type )` opens a structure and makes it current |
| `end-struct` | bool | `( exported -- )` |
| `add-struct-element` | string bool (object array) | `( name embedded elements -- )` elements: a type, or a count and a type; `name` as written, each accessor's name being completed (aliases, then the current namespace) like any name written here |
| `add-struct-extend` | type | `( base -- )` |
| `set-namespace` | string | `( ns -- )` |
| `import-namespace` | string | `( ns -- )` |
| `add-alias` | string string | `( raw dest -- )` |
| `export-name` | string | `( name -- )` qualifies the name and adds it to its namespace's export list |
| `find-type` | string | `( name -- type true \| false )` an existing type by its full name |
| `type-named` | string | `( name -- type )` the type of a full name, created (named, with its type function) if new |
| `add-extern` | string (object array) (object array) string | `( name params results c-name -- )` registers `name` as the C function `c-name` (the kernel's `extern`) |
| `compiling?` | | `( -- bool )` whether the script is interpreted to be compiled |
| `add-entry` | string | `( name -- )` makes the function `name` an entry point of the compiled program (the kernel's `start`) |
| `depth` | | `( -- n )` |
