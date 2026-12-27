-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Lexer

open T1k

def lex (s : String) : Option (List Token) :=
  (Lexer.ofString "test" s).tokens.toOption

def lexBytes (b : List UInt8) : Option (List Token) :=
  (Lexer.ofBytes "test" (ByteArray.mk b.toArray)).tokens.toOption

def str (s : String) : Token := .str s.toUTF8

def failsAt (s : String) (line col : Nat) : Bool :=
  match (Lexer.ofString "test" s).tokens with
  | .error e => e.pos == { line, col }
  | .ok _ => false

-- Words, punctuation and whitespace.
#guard lex ": foo (int) dup + ;" ==
  some [.word ":", .word "foo", .punct '(', .word "int", .punct ')', .word "dup", .word "+",
    .word ";"]
#guard lex "->{a b}" == some [.word "->", .punct '{', .word "a", .word "b", .punct '}']
#guard lex "'if x@&" == some [.punct '\'', .word "if", .word "x@&"]
#guard lex "a\tb\r\nc\x00d" == some [.word "a", .word "b", .word "c", .word "d"]
#guard lex "" == some []

-- Comments run to the end of the line; `#` inside a word ends it.
#guard lex "a # comment ( \" \nb" == some [.word "a", .word "b"]
#guard lex "a#b" == some [.word "a"]
#guard lex "# only a comment" == some []

-- Character constants are self-delimiting.
#guard lex "`a" == some [.char 97]
#guard lex "`ab" == some [.char 97, .word "b"]
#guard lex "`\\n `\\s `\\\\ `( `\\`" == some [.char 10, .char 32, .char 92, .char 40, .char 96]
#guard (lex "`\\x41") == none
#guard (lex "` ") == none

-- Literal strings.
#guard lex "\"hello, world\"" == some [str "hello, world"]
#guard lex "\"a\\tb\\\"c\\\\\"" == some [str "a\tb\"c\\"]
#guard lex "\"caf\\u00E9\" \"caf\\U0000E9\" \"caf\\xc3\\xa9\" \"café\"" ==
  some [str "café", str "café", str "café", str "café"]
#guard lex "\"Hello\\\n    \" World!\"" == some [str "Hello World!"]
#guard lex "\"a\\\r\n\"b\"" == some [str "ab"]
#guard lex "\"\\U01F600\"" == some [str "😀"]
-- `\x` is a raw byte, not a code point (bootstrap defect 2).
#guard lex "\"\\xff\"" == some [.str (ByteArray.mk #[0xff])]
-- Raw control bytes are allowed; non-ASCII bytes too, but only in strings.
#guard lexBytes [34, 1, 0xC3, 0xA9, 34] == some [.str (ByteArray.mk #[1, 0xC3, 0xA9])]
#guard (lexBytes [0xC3, 0xA9]) == none

-- Errors, with positions.
#guard failsAt "ab \"cd\nef\"" 1 7
#guard failsAt "ab\n  \"cd" 2 6
#guard failsAt "x \"a\\q\"" 1 5
#guard failsAt "\"\\uD800\"" 1 2
#guard failsAt "\"\\U110000\"" 1 2
#guard failsAt "\"a\\\n  x\"" 2 3

-- The token encoding seen by T1 code round-trips.
#guard [Token.word "foo", str "a b", .char 96, .punct '('].all
  fun t => Token.ofBytes t.toBytes == t
#guard Token.ofBytes "\"".toUTF8 == str ""
