-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Kernel

open T1k

/-- A few control words, the way `kern.t1` defines them. -/
def prelude : String := "
\"std\" std::set-namespace
: if <export> <immediate> () cs-ahead-ifnot ;
: else <export> <immediate> () cs-ahead 1 cs-roll cs-resolve ;
: then <export> <immediate> () cs-resolve ;
: begin <export> <immediate> () cs-mark ;
: again <export> <immediate> () cs-again ;
: while <export> <immediate> () cs-ahead-ifnot 1 cs-roll ;
: repeat <export> <immediate> () cs-again cs-resolve ;
"

def booted : Machine := (Machine.boot).toOption.get!

def withPrelude : Machine :=
  match booted.runSource "prelude" prelude with
  | .ok m => m
  | .error _ => booted

/-- The output of a program, or its error. -/
def out (src : String) (m : Machine := withPrelude) : String :=
  match m.runSource "test" src with
  | .ok m => String.fromUTF8? m.out |>.getD "<bad utf-8>"
  | .error e => s!"error: {e.msg}"

#guard out "1 2 + println" == "3\n"
#guard out "\"hello\" println 42u8 print" == "hello\n42"
#guard out ": sq (int) dup * ; 7 sq println" == "49\n"
#guard out ": sq (int) dup * ; true sq" == "error: no matching function for call def::sq on: std::bool"
#guard out "2147483647 1 + println" == "error: std::int overflow (2147483648)"
#guard out "nosuchword" == "error: no such function: def::nosuchword"
#guard out "12abc" == "error: invalid number constant: 12abc"

-- Control flow runs at top level too, once the structure is closed.
#guard out "true if 1 else 2 then println false if 1 else 2 then println" == "1\n2\n"
#guard out ": count (int) 0 begin dup 3 < while dup print 1 + repeat drop drop ; 9 count" == "012"

-- Nested definitions and immediate functions.
#guard out ": outer () : inner () 5 println ; inner ; outer" == "5\n"
#guard out ": shout <immediate> () \"now\" println ; : f () shout 1 println ; f" == "now\n1\n"

-- Errors carry the position of the last token.
#guard
  match withPrelude.runSource "f.t1" "1 println\n  2 nope" with
  | .error e => e.pos == { line := 2, col := 5 } && e.file == "f.t1"
  | .ok _ => false

-- An unfinished definition at the end of the source is an error.
#guard out ": f () 1" == "error: unfinished definition or control structure at end of source"
#guard out "true if 1" == "error: unfinished definition or control structure at end of source"
