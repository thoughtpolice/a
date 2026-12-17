-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Std.Data.HashMap
public import Std.Data.HashSet
public import Tuna.Externs
public import Tuna.Flat.Basic
public import Tuna.Concrete.Pretty
public import Tuna.Stimulus
public import Tuna.Check.WellFormed

/-!
# A C++ simulator in the style of Cuttlesim

A flat design (`Design.toFlat?`; every design is flat once flattened)
printed as one self-contained C++17 translation unit that simulates its
cycle semantics in `Mode.fjfj` (`Design.tick`), the way Cuttlesim
(Pit-Claudel et al., ASPLOS 2021, §3) compiles Kôika: a function per
rule that runs it against a cycle log and returns `false` as soon as it
aborts, a scheduler that calls the rules in order, and a commit at the
end of the cycle. Like the SystemVerilog emitter it is not verified;
the tests compare its traces with the semantics'.

- **Values.** A value of `w` bits, of any width, is computed in a
  `uint64_t` up to 64 bits, an `unsigned __int128` (`u128`) up to 128,
  and above that a `wide<w>` of the prelude, `⌈w / 64⌉` 64-bit words,
  the least significant first (`cty`); always the value in the low bits
  and the bits above the width 0. `wide` has the operators of C++ that
  the IR's map to (`~ & | ^ + - * << >> == < <=`, which keep its value
  to its width), so most operators print as the same C++ at every width
  (`unopExpr`, `binopExpr`); conversions between widths are casts.
- **State.** `struct state_t` has a field per register, of its value's
  type, and a `std::array` per memory (of the smallest unsigned type that
  holds an entry, or a `wide`), at their initial values: a memory's are
  one value, every entry, or the most common value and the entries that
  differ, whichever is shorter (`Mem.Image.layout`). Tokens and other
  childless nodes have no state and compile to nothing but their methods'
  bodies, inlined where they are called.
- **Logs.** `struct log_t` is Kôika's log (`RegLog`, `MemLog`,
  `ExternLog`), for the leaves that some rule or method writes (only
  those can conflict): `rd1`, `wr0`, `wr1`, `data0`, `data1` per
  register, and the addresses of the writes too per memory; per extern,
  an enable and an argument per action method. `rd0` and an extern's
  value calls are not recorded, since no rule asks for them. The model
  keeps two logs, as Cuttlesim does: `log`, Kôika's `L`, what the rules
  that fired so far in the cycle did, and `acc`, `L ++ ℓ`, the same with
  what the current rule did so far. Reads check `log` (`RegLog.read0`,
  `read1` ask `L`), writes check `acc` (`write0`, `write1` ask `L ++ ℓ`),
  and a port-1 read forwards `log`'s port-0 write, never the rule's own
  (`MemLog.forward` by address for a memory).
- **Rules.** `bool rule_<r>()` evaluates the rule's body in evaluation
  order: every check is a statement where the semantics makes it, and
  every value an expression over constants and `const` locals, which the
  rule cannot change (`state` changes at the commit only, `log` at the
  end of a rule). On a conflict, on `abort`, on Fjfj's α (a local flag
  per instance that one path of the rule may call twice, `maxCalls`) and
  on an extern that refuses, it sets `why` to the failure, as
  `Failure.format` prints it, and returns `false`. Each rule has a static
  footprint (Cuttlesim §3.3), the leaves whose `acc` entry it may change:
  it commits it by copying it from `acc` to `log`, and on a failure after
  it changed `acc`, rolls it back by copying it from `log` to `acc`; a
  failure before that returns at once. A leaf that nothing writes has no
  log at all, and reading it checks nothing; what is known on every path
  leaves out more checks (`Gen`): a check of `log` that passed before, α
  at a first call, and everything after a certain failure. Locals that
  nothing reads are removed (`prune`). A value method of the top module
  is a function like a rule's that also returns the value and fails
  with `valueMethodWrites` if it made an action call; an action method
  likewise.
- **Ticks.** `void cycle_<c>(const inputs&, const resets&, report*)` is
  `Design.tick` for the clock `c`: it empties the logs, runs the items
  of `c`'s schedule in order (an `inst` item runs a leaf's schedule,
  which does nothing; a `value` item calls the method with its argument
  in `inputs`; an `action` item calls it if `inputs` drives it), and
  commits: every register on `c` takes its initial value if its reset
  is asserted, else its port-1 write, else its port-0 write; every
  memory on `c` applies its port-0 then its port-1 write; every extern
  applies its action calls in method order, then its `tick`, then each
  of its reset ports that is an asserted reset of `c`, one at a time, in
  port order (`Module.commitExtern`). `report` collects the rules that
  fired and failed and what the environment got. `async_reset` is
  `Design.asyncReset`: the registers with the reset, and the externs
  with the reset among their reset ports (`Module.reset`).
- **Externs.** `struct externs` has, for every extern instance `e`, a
  virtual method per value method (`bool e_m(arg, ret&)`), two per
  action method (`bool e_m_ready(arg)`, whether a call would succeed in
  the state the cycle started in, and `bool e_m(arg)`, which applies the
  call at the commit, or refuses it and changes nothing), and `e_tick`,
  `e_reset` and `e_show` (the state, as the trace prints it). The
  defaults are stubs: value methods return 0, every method succeeds and
  changes nothing, and the state prints as `()`, as `Oracle.empty`'s
  externs do. An argument or a
  result of `w` bits is of `w`'s type, as everywhere in the model: a
  `uint64_t`, a `u128` or a `wide<w>`, passed by value, a result through
  a reference. An instance of a library extern (`Tuna.Externs`: its name
  and its interface are the library's on some clock, `Externs.findIn`) is
  bound to its provider instead: `externs` has a member of the provider's
  class (`tuna::ext::ddr`, of `tuna_externs.hpp`, which the program then
  includes), and the instance's methods call it (`providerNames`). A
  provider knows no clock: its `on_tick()` is a tick of the clock of the
  instance, and the generated `e_tick(c)` calls it only when `c` is that
  clock, as the specification on that clock counts its ticks only; the
  generated `e_reset` calls `on_reset()` at every reset presented to the
  instance, which the commit and `async_reset` present only within the
  instance's clock domain, as the specifications are. A program can still
  override any of them. An
  extern's failure is reported as `in e.m: abort`.
- **The program.** `main` (left out if `TUNA_NO_MAIN` is defined, so
  that another file can include the model and supply its own externs to
  `tuna::run`) takes the arguments `tuna run` takes, `[cycles]
  [--stimulus file]`, and prints the plain trace (`runEvents`). Without a
  stimulus it runs `cycles` cycles (5 by default), each a tick of every
  clock in the order the design declares them, with no input driven,
  every output read with argument 0 and no reset asserted. With one it
  reads the file as `Tuna.Stimulus` does, with a small reader in the
  prelude (`parse_stimulus`, standard library only, the same errors with
  the same line numbers, exit code 2), against the design's names
  (`describe()`), and runs its events, fitted to `cycles` cycles if given
  (`fit`, `Stimulus.fit`, the ticks it adds made one at a time as the run
  reaches them, `run_events`): `model::event` makes a tick's `inputs` and
  `resets` and calls `cycle_<c>`, or calls `async_reset`. `print_state`
  keeps what it printed of each memory until a commit writes the memory
  (`shown_entries`), and one `report` serves every tick.

Values of every width are supported. Memories of more than `2 ^ 20`
entries are not (`Mem.unsupported?`, the limit of every backend), nor
designs whose top module is not flat; `program` reports them.

## The plain trace

`runPlain` is `tuna run --plain`, the trace the C++ program prints too:

```
initial
  r = 0x07#8
tick 1 clk: fired divide multiply; failed other (why); get = 0x00#8
  r = 0x16#8
tick 2 clk [put=0x05#8 rst]: fired divide multiply; get = 0x05#8; put ok
  r = 0x07#8
async rstB
  r = 0x07#8
```

`initial` and the state, then per tick of a clock a line with the tick's
number among the ticks of its clock (in a run of cycles, its cycle), the
clock, what the environment did if anything (`Stimulus.args`: the inputs
driven, the outputs read with an argument other than 0 and the resets
asserted), the rules that fired, those that failed with why
(`Failure.format`), and what each output and input of the top module
returned (`TickOut.format`), then the state after the commit: a line
per register, memory and extern, in scope order, named by its path, a
value in Lean's `BitVec` notation, a memory as its first 256 entries and
a digest of all of them (`showMem`, `memDigest`), an extern as its oracle
prints it. An asynchronous reset is a line
`async rs` and the state after it. A flattened design's trace is the
design's except for some failures' reasons (`Design.flatten_tick`).
-/

@[expose] public section

namespace Tuna.Cpp

open Std (Format HashMap HashSet)

/-! ## The plain trace -/

/-- A value as the trace prints it (`Tuna.showBits`). -/
def showValue {w : Nat} (v : BitVec w) : String := showBits v

/-- How many entries of a memory the trace lists at most. -/
def maxEntries : Nat := 256

/-- The digest of a memory's contents `f` that the trace prints, so that
it shows every entry, not only those it lists: 64-bit FNV-1a over the
bytes of every entry in address order, each entry's value as the
`(data + 7) / 8` bytes of its `data` bits, the least significant first
(none at 0 bits). From the offset basis `0xcbf29ce484222325`, each byte is
XORed into the hash, which is then multiplied by the prime
`0x100000001b3`, modulo `2 ^ 64` (`Externs.fnvWord`, which a `bram`'s
digest folds too). The C++ program's `entries` computes the same. -/
def memDigest {addr data : Nat} (f : BitVec addr → BitVec data) : UInt64 := Id.run do
  let mut h : UInt64 := Externs.fnvBasis
  for a in [0:2 ^ addr] do
    h := Externs.fnvWord h data (f (BitVec.ofNat addr a)).toNat
  return h

/-- A digest as the trace prints it: `0x` and sixteen hexadecimal
digits (`Externs.showDigest`). -/
def showDigest (h : UInt64) : String := Externs.showDigest h

/-- A memory's contents as the trace prints them, `[0x00#8, 0x03#8] #fnv64
0x08328507b4eb6ad4`: its first `maxEntries` entries, then `...` if it has
more, then the digest of all of them (`memDigest`). A memory larger than
the backends support (`Mem.unsupported?`) is not enumerated and has no
digest; `tuna run --plain` refuses a design with one, as `tuna cpp`
does. -/
def showMem {addr data : Nat} (f : BitVec addr → BitVec data) : String :=
  let shown := (List.range (min (2 ^ addr) maxEntries)).map fun i =>
    showValue (f (BitVec.ofNat addr i))
  "[" ++ ", ".intercalate (shown ++ if maxEntries < 2 ^ addr then ["..."] else []) ++ "]" ++
    if Mem.maxAddr < addr then "" else s!" #fnv64 {showDigest (memDigest f)}"

/-- A format on one line. -/
def oneLine (f : Format) : String := f.pretty 1000000

/-- A state of a module tree as the trace prints it: a line per register,
memory and extern, in scope order, `  q.valid = 0x0#1`, named by its path
from the top joined by dots. A childless node, such as a flattening's
token, has no state and no line, so a design and its flattening print
alike, and neither has a reset level, which the SystemVerilog keeps in
no storage of its own (its reset's port) and which shows in the registers
and outputs that read it. With `rtl`, the lines that a simulation of the SystemVerilog can
show (`Tuna.Testbench`): an extern's state is the business of its module,
which keeps it in a form of its own, and has no line; it shows in the
registers and outputs that read the extern. -/
def stateLines (O : Oracle) (rtl : Bool) :
    {I : Interface} → (M : Module I) → List String → M.State O → List String
  | _, .reg _, p, s => [s!"  {".".intercalate p} = {showValue s}"]
  | _, .mem _, p, s => [s!"  {".".intercalate p} = {showMem s}"]
  | _, .extern e I args, p, s =>
    if rtl then [] else [s!"  {".".intercalate p} = {oneLine ((O.denot e I args).format s)}"]
  | _, .rst _ _, _, _ => []
  | _, @Module.node S _ children, p, s =>
    (List.finRange S.length).flatMap fun j =>
      stateLines O rtl (children j) (p ++ [S[j].1]) (s j)

/-- What a tick did, on one line: `tick 2 clk [put=0x05#8 rst]: fired a b;
failed c (why); get = 0x05#8`. The tick's number among the ticks of its
clock, the clock, what the environment did (`Stimulus.args`, left out if
nothing), the rules that fired, those that failed with why (left out if
none failed), then one part per output read and input driven
(`TickOut.format`). With `rtl`, the line a simulation of the
SystemVerilog can show, whose circuits know whether a rule fired or a
method succeeded and not why: the failures without their reasons, `failed
c d`, and an output or input that failed as `get failed`. -/
def tickLine {I : Interface} (rtl : Bool) (k : Nat) (c : String) (args : String) (fired : Fired)
    (out : TickOut I) : String :=
  let outs := if rtl then
      (List.finRange I.values.length).filterMap (fun m =>
        (out.values m).map fun
          | .ok v =>
            oneLine (Format.text (I.values[m].name ++ " = ") ++ I.values[m].ret.prettyValue v)
          | .error _ => I.values[m].name ++ " failed") ++
      (List.finRange I.actions.length).filterMap (fun m =>
        (out.actions m).map fun
          | .ok () => I.actions[m].name ++ " ok"
          | .error _ => I.actions[m].name ++ " failed")
    else out.format.map oneLine
  s!"tick {k} {c}{args}: fired" ++ String.join (fired.fired.map (" " ++ ·)) ++
    (if fired.failed.isEmpty then ""
     else "; failed" ++
       String.join (fired.failed.map fun (r, f) =>
         if rtl then s!" {r}" else s!" {r} ({oneLine f.format})")) ++
    String.join (outs.map ("; " ++ ·))

/-- The events `evs` of `D` under `O` in the cycle semantics as the plain
trace prints them (`tuna run --plain`, with a stimulus or without):
`initial` and the state a simulation starts in (`Design.start`), then for each event its line and the
state after it. A tick's line is `tickLine`, numbered among the ticks of
its clock (`Stimulus.run`); an asynchronous reset's is `async rstB`. The
run tabulates every memory the trace digests after each event
(`Stimulus.run` up to `Mem.maxAddr`), so that its listing and its digest
read the table. With `rtl` (`tuna run --rtl`), the trace that a
simulation of the SystemVerilog prints (`Tuna.Testbench`): no reasons
for failures and no state of externs (`tickLine`, `stateLines`). -/
def runEvents (mode : Mode) (O : Oracle) (D : Design) (evs : List (Design.CycleEvent D))
    (rtl : Bool := false) : String :=
  let lines := (Stimulus.run mode O D evs Mem.maxAddr).foldl
    (fun (acc : Array String) step =>
      let line := match step with
        | .tick k c args r _ => tickLine rtl k c args r.fired r.out
        | .async rs _ => s!"async {rs}"
      (acc.push line) ++ (stateLines O rtl D.top [] step.state).toArray)
    (#["initial"] ++ (stateLines O rtl D.top [] (D.start O)).toArray)
  joinLines lines.toList

/-- `n` cycles of `D` under `O` as the plain trace prints them (`tuna run
--plain` without a stimulus): a cycle is a tick of each clock in the order
the design declares them, with no input driven, every output read with
argument 0, and no reset asserted (`Stimulus.cycles`); with `rtl`, as a
simulation of the SystemVerilog prints them (`runEvents`). -/
def runPlain (mode : Mode) (O : Oracle) (D : Design) (n : Nat) (rtl : Bool := false) : String :=
  runEvents mode O D (Stimulus.cycles D n) rtl

/-! ## Names -/

/-- C++'s keywords, and the names the generated code uses unqualified in
the scopes where a design's names become identifiers. -/
def reserved : List String :=
  ["alignas", "alignof", "and", "and_eq", "asm", "auto", "bitand", "bitor", "bool", "break",
   "case", "catch", "char", "char8_t", "char16_t", "char32_t", "class", "compl", "concept",
   "const", "consteval", "constexpr", "constinit", "const_cast", "continue", "co_await",
   "co_return", "co_yield", "decltype", "default", "delete", "do", "double", "dynamic_cast",
   "else", "enum", "explicit", "export", "extern", "false", "final", "float", "for", "friend",
   "goto", "if", "import", "inline", "int", "long", "module", "mutable", "namespace", "new",
   "noexcept", "not", "not_eq", "nullptr", "operator", "or", "or_eq", "override", "private",
   "protected", "public", "register", "reinterpret_cast", "requires", "return", "short",
   "signed", "sizeof", "static", "static_assert", "static_cast", "struct", "switch",
   "template", "this", "thread_local", "throw", "true", "try", "typedef", "typeid",
   "typename", "union", "unsigned", "using", "virtual", "void", "volatile", "wchar_t",
   "while", "xor", "xor_eq",
   -- Macros of the standard headers that a lower-case name could meet.
   "assert", "errno", "offsetof", "setjmp", "stderr", "stdin", "stdout", "va_arg", "va_copy",
   "va_end", "va_start",
   -- What the generated code names unqualified.
   "std", "tuna", "u128", "wide", "bits", "uint8_t", "uint16_t", "uint32_t", "uint64_t",
   "size_t", "main", "value_of", "amount", "sel", "slt", "sle", "byte_at",
   "state", "log", "acc", "ext", "why", "fail", "ret", "rep", "in", "rs", "ok",
   "state_t", "log_t", "externs", "model", "inputs", "resets", "report", "value_out",
   "action_out", "clock_id", "reset_id", "run", "print_tick", "print_state", "cycle",
   "async_reset", "hex", "entries", "sext", "ashr", "describe", "event", "method_desc",
   "reset_desc", "design_desc", "stim_event", "silent_tick", "find_named", "digit",
   "parse_value", "split_words", "parse_line", "parse_stimulus", "fit", "bracket",
   "read_args", "word", "hex_digits", "max_entries", "shown_entries", "run_events"]

/-- Whether a name could be a macro of the standard headers (`EOF`,
`NULL`, `BUFSIZ`): three characters or more, upper case. -/
def isMacroLike (s : String) : Bool :=
  3 ≤ s.length && s.all (fun c => c.isUpper || c.isDigit || c == '_') && s.any Char.isUpper

/-- `s` changed so that it is neither a reserved name nor one containing
`__`. -/
def suffixed (s : String) : String := if s.endsWith "_" then s ++ "x" else s ++ "_"

/-- A name as a C++ identifier: other characters than letters, digits and
`_` become `_`, runs of `_` one (a name with `__` is the implementation's),
a leading digit or `_` gets an `x` before it, and a reserved name or one
that could be a macro an `_` after it. -/
def sanitize (s : String) : String :=
  let cs := s.toList.map fun c => if c.isAlphanum || c == '_' then c else '_'
  let cs := cs.foldr (fun c acc => if c == '_' && acc.head? == some '_' then acc else c :: acc) []
  let s := String.ofList cs
  let s := match s.toList.head? with
    | none => "x"
    | some c => if c.isDigit || c == '_' then "x" ++ s else s
  if reserved.contains s || isMacroLike s then suffixed s else s

/-- `base` with the number `k` after it, without a `__`. -/
def numbered (base : String) (k : Nat) : String :=
  if base.endsWith "_" then base ++ toString k else s!"{base}_{k}"

/-- The first `numbered base k'` with `k' ≥ k` that is not taken; `fuel`,
the number of names taken, bounds the search. -/
def firstFree (taken : HashSet String) (base : String) : Nat → Nat → Nat
  | k, 0 => k
  | k, fuel + 1 => if taken.contains (numbered base k) then firstFree taken base (k + 1) fuel else k

/-- The identifiers taken in one C++ scope, and the next number to try
after each base that is. -/
structure Names where
  taken : HashSet String := {}
  next : HashMap String Nat := {}

namespace Names

/-- A scope where the reserved names are taken. -/
def initial : Names := { taken := HashSet.ofList reserved }

/-- `base` as an identifier (`sanitize`), with `_1`, `_2`, … after it if
it is taken; the name, now taken. -/
def fresh (ns : Names) (base : String) : String × Names :=
  let base := sanitize base
  if !ns.taken.contains base then (base, { ns with taken := ns.taken.insert base })
  else
    let k := firstFree ns.taken base (ns.next.getD base 1) (ns.taken.size + 1)
    let name := numbered base k
    (name, { taken := ns.taken.insert name, next := ns.next.insert base (k + 1) })

/-- Fresh names for each of `bases`, in order. -/
def freshAll (ns : Names) (bases : List String) : List String × Names :=
  let (names, ns) := bases.foldl (fun (acc : Array String × Names) b =>
      let (n, ns) := acc.2.fresh b
      (acc.1.push n, ns))
    (#[], ns)
  (names.toList, ns)

end Names

/-- A character in a C++ string literal. -/
def escapeChar (c : Char) : String :=
  if c == '"' then "\\\""
  else if c == '\\' then "\\\\"
  else if c == '\n' then "\\n"
  else if c.toNat < 32 || c.toNat == 127 then
    "\\" ++ toString (c.toNat / 64) ++ toString (c.toNat / 8 % 8) ++ toString (c.toNat % 8)
  else c.toString

/-- `s` as a C++ string literal. -/
def cstr (s : String) : String := "\"" ++ String.join (s.toList.map escapeChar) ++ "\""

/-- A format as `//` comment lines, indented by `ind`. A backslash, which
would continue a comment at the end of a line, is printed as `/`. -/
def comment (ind : String) (f : Format) : List String :=
  ((f.pretty 76).splitOn "\n").map fun l =>
    ind ++ "// " ++ l.map fun c => if c == '\\' then '/' else c

/-! ## Values and expressions -/

/-- Whether a value of `w` bits is a `wide<w>`: more than 128 bits. -/
def isWide (w : Nat) : Bool := 128 < w

/-- The C++ type a value of `w` bits is computed in: `uint64_t` up to 64
bits, `u128` (`unsigned __int128`) up to 128, and `wide<w>` above, the
prelude's type of `⌈w / 64⌉` words. Values are held in the low bits, the
bits above the width 0. -/
def cty (w : Nat) : String :=
  if w ≤ 64 then "uint64_t" else if w ≤ 128 then "u128" else s!"wide<{w}>"

/-- The smallest C++ type that stores a value of `w` bits, for memories. -/
def sty (w : Nat) : String :=
  if w ≤ 8 then "uint8_t" else if w ≤ 16 then "uint16_t" else if w ≤ 32 then "uint32_t"
  else cty w

/-- What a local or a field of `w`'s type is initialized to when it starts
at 0: `0`, or for a `wide`, `{}`. -/
def zeroOf (w : Nat) : String := if isWide w then "{}" else "0"

/-- Hexadecimal digits. -/
def hexOf (v : Nat) : String := String.ofList (Nat.toDigits 16 v)

/-- The 64-bit words of `v`, below `2 ^ w`, the least significant first,
without the words of 0 at the top. -/
def wordsOf (w v : Nat) : List Nat :=
  let ws := (List.range ((w + 63) / 64)).map fun i => v / 2 ^ (64 * i) % 2 ^ 64
  (ws.reverse.dropWhile (· == 0)).reverse

/-- The constant `v`, below `2 ^ w`, as a literal of `w`'s computation
type: `0x2aull`, `((u128)0x2aull)`, and for a `wide` its words, the least
significant first, those at the top that are 0 left out:
`wide<200>{0x1ull, 0x2ull}` is `2 ^ 65 + 1`, `wide<200>{}` is 0. -/
def litCode (w v : Nat) : String :=
  if w ≤ 64 then s!"0x{hexOf v}ull"
  else if w ≤ 128 then
    if v < 2 ^ 64 then s!"((u128)0x{hexOf v}ull)"
    else s!"(((u128)0x{hexOf (v / 2 ^ 64)}ull << 64) | 0x{hexOf (v % 2 ^ 64)}ull)"
  else s!"wide<{w}>\{{", ".intercalate ((wordsOf w v).map fun x => s!"0x{hexOf x}ull")}}"

/-- The mask of the low `w` bits. -/
def maskCode (w : Nat) : String := litCode w (2 ^ w - 1)

/-- `code`, computed in `w`'s type, cut to `w` bits. A `wide`'s operators
cut their results themselves. -/
def masked (w : Nat) (code : String) : String :=
  if w = 0 then litCode 0 0
  else if w = 64 ∨ w = 128 ∨ isWide w then code
  else s!"({code} & {maskCode w})"

/-- `code`, a value of `src` bits, in the computation type of `dst` bits:
a cast where the types differ, which keeps the low bits of a wider value
(cut to `dst` bits if it makes a `wide`, else not) and zero-extends a
narrower one. -/
def conv (src dst : Nat) (code : String) : String :=
  if cty src = cty dst then code else s!"(({cty dst}){code})"

/-- Whether `s` is an identifier or a number, which can be repeated
freely. -/
def isAtom (s : String) : Bool := !s.isEmpty && s.all fun c => c.isAlphanum || c == '_'

/-- A C++ expression for a value: its code, safe as an operand; its value,
if it is a constant; whether it is a C++ `bool` (a comparison, or a choice
between comparisons), which an operator must convert first, since a
`bool` is promoted to `int`; and for a comparison, its code without the
parentheses, for a condition (`if ((a == b))` draws a warning). The
expressions of a rule refer only to constants and `const` locals, which
the rule does not change, so where one is evaluated does not matter. -/
structure E where
  code : String
  val : Option Nat := none
  isBool : Bool := false
  bare : Option String := none
  deriving Inhabited

namespace E

/-- The constant `v` at `w` bits. -/
def lit (w v : Nat) : E := let v := v % 2 ^ w; { code := litCode w v, val := some v }

/-- A comparison. -/
def cmp (bare : String) : E := { code := s!"({bare})", isBool := true, bare := some bare }

/-- The expression as an operand of an operator. -/
def operand (e : E) : String := if e.isBool then s!"((uint64_t){e.code})" else e.code

/-- The expression as a condition, an initializer or a function's
argument, where a `bool` converts as it should. -/
def value (e : E) : String := e.bare.getD e.code

end E

/-! ## Rules and methods -/

/-- Indentation for a depth. -/
def indent (depth : Nat) : String := String.ofList (List.replicate (2 * depth) ' ')

/-- A statement of a compiled body: its depth (each two spaces of
indentation) and its text, and what `finish` needs to know of it without
reading the text back: the local that it only declares or assigns (`T n =
e;` or `n = e;`, with `e` pure), which `prune` removes with the local, and
the α flag that it sets, which goes if no check reads the flag. -/
structure Line where
  depth : Nat
  text : String
  sets : Option String := none
  flag : Option String := none
  deriving Inhabited

/-- The statement as C++, `extra` levels deeper than its depth. -/
def Line.render (l : Line) (extra : Nat := 0) : String := indent (l.depth + extra) ++ l.text

/-- What compiling one function of the model has produced so far: its
statements, at `depth`, the names taken, the locals
declared (`prune` removes those nothing reads), whether the current rule's
log `acc` may have changed on the way to
here (a failure then rolls it back, else it just returns), whether a
rollback is needed, and the α flags declared (instance, name) and those
read. Along the way, what is known of every
path to here, to leave out checks whose outcome it decides: the instances
that may have had an action call (only for those does a call check α),
those that surely had one (a call fails), the checks of `log` passed (a
rule does not change `log`, so they pass again), and whether a failure
was certain (nothing after it runs, and it is not printed). -/
structure Gen where
  lines : Array Line := #[]
  depth : Nat := 0
  names : Names := .initial
  locals : Array String := #[]
  dirty : Bool := false
  rollback : Bool := false
  alphas : Array (Nat × String) := #[]
  alphasRead : List String := []
  called : List Nat := []
  sure : List Nat := []
  passed : List String := []
  dead : Bool := false

/-- Compiling a function of the model. -/
abbrev GenM := StateM Gen

/-- Adds the statement `s`, unless no path reaches it: one that only sets
the local `sets`, or the α flag `flag`, if given (`Line`). -/
def emit (s : String) (sets flag : Option String := none) : GenM Unit :=
  modify fun g =>
    if g.dead then g
    else { g with lines := g.lines.push { depth := g.depth, text := s, sets, flag } }

/-- Adds the declaration `decl` of the local `name` bound by a `let`
before the statements `inner` of its body, if a path reaches the `let`
(`reached`, before the body: the body may end in a certain failure). -/
def emitBound (reached : Bool) (name decl : String) (inner : Array Line) : GenM Unit :=
  modify fun g =>
    if reached then
      { g with lines := g.lines.push { depth := g.depth, text := decl, sets := some name } ++ inner,
               locals := g.locals.push name }
    else { g with lines := g.lines ++ inner }

/-- Adds statements made elsewhere, at their own depths. -/
def emitLines (ls : Array Line) : GenM Unit := modify fun g => { g with lines := g.lines ++ ls }

/-- A fresh local named after `base`. -/
def freshLocal (base : String) : GenM String :=
  modifyGet fun g => let (n, ns) := g.names.fresh base; (n, { g with names := ns })

/-- Records `n` as a local that `prune` may remove. -/
def declared (n : String) : GenM Unit := modify fun g => { g with locals := g.locals.push n }

/-- Records that `acc` may have changed. -/
def setDirty : GenM Unit := modify fun g => { g with dirty := true }

/-- Runs `k` and returns the statements it adds instead of adding them. -/
def capture {α : Type} (k : GenM α) : GenM (α × Array Line) := do
  let saved := (← get).lines
  modify fun g => { g with lines := #[] }
  let r ← k
  let inner := (← get).lines
  modify fun g => { g with lines := saved }
  return (r, inner)

/-- Runs `k` as a branch of an `if`, one level deeper, and returns what it
adds instead of adding it: its result, its statements, and what is known
at its end (`Gen`). -/
def branch {α : Type} (k : GenM α) : GenM (α × Array Line × Gen) := do
  let saved ← get
  set { saved with lines := #[], depth := saved.depth + 1 }
  let r ← k
  let g ← get
  set { g with lines := saved.lines, depth := saved.depth, dirty := saved.dirty,
               called := saved.called, sure := saved.sure, passed := saved.passed,
               dead := saved.dead }
  return (r, g.lines, g)

/-- `if (cond) { yes } else { no }`, either part left out if it is
empty. -/
def emitIf (cond : String) (yes no : Array Line) : GenM Unit := do
  if yes.isEmpty then
    emit s!"if (!({cond})) \{"
    emitLines no
    emit "}"
  else
    emit s!"if ({cond}) \{"
    emitLines yes
    if no.isEmpty then emit "}"
    else
      emit "} else {"
      emitLines no
      emit "}"

/-- How a failure reads in the generated code: `Failure.format`, as a
string literal. -/
def reason (f : Failure) : String := cstr (oneLine f.format)

/-- Fails with `f` if `cond` holds: returns `false` at once if `acc` has
not changed, and rolls back first otherwise. A check of `log` (`stable`)
that passed on the way to here is left out. -/
def failIf (cond : String) (f : Failure) (stable : Bool := false) : GenM Unit := do
  let g ← get
  if g.dead || (stable && g.passed.contains cond) then return
  if g.dirty then
    modify fun g => { g with rollback := true }
    emit s!"if ({cond}) \{ why = {reason f}; goto rollback; }"
  else emit s!"if ({cond}) return fail({reason f});"
  if stable then modify fun g => { g with passed := cond :: g.passed }

/-- Fails with `f`. -/
def failNow (f : Failure) : GenM Unit := do
  if (← get).dirty then
    modify fun g => { g with rollback := true }
    emit s!"why = {reason f};"
    emit "goto rollback;"
  else emit s!"return fail({reason f});"
  modify fun g => { g with dead := true }

/-- `e` as an identifier or a constant, bound to a fresh `const` local if
it is neither, so that it can be used twice. -/
def atom (w : Nat) (e : E) : GenM E := do
  if e.val.isSome || isAtom e.code then return e
  let t ← freshLocal "t"
  declared t
  emit s!"const {cty w} {t} = {e.value};" (sets := some t)
  return { code := t }

/-- Runs `k`, the rest of a body, with `v` of `w` bits as it is if it is a
constant or an identifier, and else with a fresh `const` local named after
`base` that holds it, declared before `k`'s statements if a path reaches it
(`emitBound`). -/
def bindLocal (base : String) (w : Nat) (v : E) (k : E → GenM E) : GenM E := do
  if v.val.isSome || isAtom v.code then k v
  else
    let name ← freshLocal base
    let reached := !(← get).dead
    let (r, inner) ← capture (k { code := name })
    emitBound reached name s!"const {cty w} {name} = {v.value};" inner
    return r

/-- A unary operator on `a` of `n` bits, giving `w` bits. At every width
the same C++, a `wide`'s operators and casts standing for the built-in
ones, but for a sign extension to a `wide`, `tuna::sext(a, n)`. -/
def unopExpr {σ τ : Ty} : Unop σ τ → (n w : Nat) → E → E
  | .not, _, w, a => { code := masked w s!"(~{a.operand})" }
  | .zext _, n, w, a =>
    { code := if n ≤ w then conv n w a.operand else masked w (conv n w a.operand) }
  | .sext _, n, w, a =>
    if n = 0 then E.lit w 0
    else if w ≤ n then { code := masked w (conv n w a.operand) }
    else if isWide w then { code := s!"tuna::sext({conv n w a.operand}, {n})" }
    else { code := s!"tuna::sext<{cty w}>({conv n w a.operand}, {n}, {maskCode w})" }
  | .slice lo _, n, w, a =>
    if w = 0 ∨ n ≤ lo then E.lit w 0
    else
      let shifted := if lo = 0 then a.operand else s!"({a.operand} >> {lo})"
      { code := if n - lo ≤ w then conv n w shifted else masked w (conv n w shifted) }
  | .repeat k, n, w, a =>
    if w = 0 then E.lit w 0
    else if k = 1 then { code := conv n w a.operand }
    else { code := s!"tuna::rep<{cty w}>({conv n w a.operand}, {n}, {k})" }

/-- A shift amount or a bit position `b` of `m` bits as C++ compares it
with a width: itself, or above 128 bits `tuna::amount(b)`, a `uint64_t`
that is `b` if it fits and else beyond every width. -/
def amountOf (m : Nat) (b : E) : E :=
  if isWide m then { code := s!"tuna::amount({b.code})" } else b

/-- `amountOf m b` as an identifier or a constant (`atom`), at the width of
its type. -/
def amountAtom (m : Nat) (b : E) : GenM E :=
  if isWide m then atom 64 (amountOf m b) else atom m b

/-- A binary operator on `a` of `n` bits and `b` of `m` bits, giving `w`
bits. A shift amount or a bit position that is a constant is folded;
otherwise it is compared with the width first, since C++ does not shift
by the width or more, except for a `wide`, whose shifts and bit test take
any amount. At every width the same C++, a `wide`'s operators standing for
the built-in ones, but on a `wide`: a shift by an amount that is not a
constant, `(a << b)`; `tuna::ashr(a, b)`; `tuna::slt(a, b)` and
`tuna::sle(a, b)`; and the bit test, `tuna::sel(a, b)`. An amount of more
than 128 bits is `tuna::amount(b)` (`amountOf`). -/
def binopExpr {σ₁ σ₂ τ : Ty} : Binop σ₁ σ₂ τ → (n m w : Nat) → E → E → GenM E
  | .and, _, _, _, a, b => return { code := s!"({a.operand} & {b.operand})" }
  | .or, _, _, _, a, b => return { code := s!"({a.operand} | {b.operand})" }
  | .xor, _, _, _, a, b => return { code := s!"({a.operand} ^ {b.operand})" }
  | .add, _, _, w, a, b => return { code := masked w s!"({a.operand} + {b.operand})" }
  | .sub, _, _, w, a, b => return { code := masked w s!"({a.operand} - {b.operand})" }
  | .mul, _, _, w, a, b => return { code := masked w s!"({a.operand} * {b.operand})" }
  | .shl, n, m, w, a, b => do
    if n = 0 then return E.lit w 0
    match b.val with
    | some k => return if n ≤ k then E.lit w 0 else { code := masked n s!"({a.operand} << {k})" }
    | none =>
      if isWide n then return { code := s!"({a.operand} << {(amountOf m b).operand})" }
      let b ← amountAtom m b
      return { code :=
        s!"({b.code} >= {n} ? {litCode n 0} : {masked n s!"({a.operand} << {b.code})"})" }
  | .lshr, n, m, w, a, b => do
    if n = 0 then return E.lit w 0
    match b.val with
    | some k => return if n ≤ k then E.lit w 0 else { code := s!"({a.operand} >> {k})" }
    | none =>
      if isWide n then return { code := s!"({a.operand} >> {(amountOf m b).operand})" }
      let b ← amountAtom m b
      return { code := s!"({b.code} >= {n} ? {litCode n 0} : ({a.operand} >> {b.code}))" }
  | .ashr, n, m, w, a, b => do
    if n = 0 then return E.lit w 0
    let b := (amountOf m b).operand
    if isWide n then return { code := s!"tuna::ashr({a.operand}, {b})" }
    return { code := s!"tuna::ashr<{cty n}>({a.operand}, {b}, {n}, {maskCode n})" }
  | .concat, n, m, w, a, b =>
    if n = 0 then return { code := conv m w b.operand }
    else if m = 0 then return { code := conv n w a.operand }
    else return { code := s!"(({conv n w a.operand} << {m}) | {conv m w b.operand})" }
  | .eq, _, _, _, a, b => return E.cmp s!"{a.operand} == {b.operand}"
  | .ult, _, _, _, a, b => return E.cmp s!"{a.operand} < {b.operand}"
  | .ule, _, _, _, a, b => return E.cmp s!"{a.operand} <= {b.operand}"
  | .slt, n, _, _, a, b => do
    if n = 0 then return E.lit 1 0
    if isWide n then return E.cmp s!"tuna::slt({a.operand}, {b.operand})"
    let s := litCode n (2 ^ (n - 1))
    return E.cmp s!"({a.operand} ^ {s}) < ({b.operand} ^ {s})"
  | .sle, n, _, _, a, b => do
    if n = 0 then return E.lit 1 1
    if isWide n then return E.cmp s!"tuna::sle({a.operand}, {b.operand})"
    let s := litCode n (2 ^ (n - 1))
    return E.cmp s!"({a.operand} ^ {s}) <= ({b.operand} ^ {s})"
  | .sel, n, m, _, a, b => do
    if n = 0 then return E.lit 1 0
    match b.val with
    | some k =>
      return if n ≤ k then E.lit 1 0
        else if isWide n then { code := s!"tuna::sel({a.operand}, {k})" }
        else if k = 0 then { code := s!"({a.operand} & 0x1ull)" }
        else { code := s!"(({a.operand} >> {k}) & 0x1ull)" }
    | none =>
      if isWide n then return { code := s!"tuna::sel({a.operand}, {(amountOf m b).operand})" }
      let b ← amountAtom m b
      return { code := s!"({b.code} >= {n} ? 0x0ull : (({a.operand} >> {b.code}) & 0x1ull))" }

/-- How the calls of the instances of a scope compile: given the
argument, a value call's statements and result, an action call's
statements. -/
structure Calls (S : Scope) where
  value : (j : Fin S.length) → (m : Fin S[j].2.values.length) → E → GenM E
  action : (j : Fin S.length) → (m : Fin S[j].2.actions.length) → E → GenM Unit

/-- The calls of the empty scope, of which there are none. -/
def noCalls : Calls [] where
  value j := j.elim0
  action j := j.elim0

/-- Compiles an action whose variables are `ρ`, innermost first, in
evaluation order (`Body.cycleEval`): it adds the statements that check
what the semantics checks, in order, and returns the expression of its
value. `wrap` is applied to an `abort`'s failure, for the body of a
childless node's method inlined where it is called (`inMethod`). A `let`
whose value is not a constant or a local becomes a `const` local, left
out if nothing reads it; an `ite` whose branches have no statements is a
`?:`, and otherwise an `if` assigning a local; an `ite` on a constant is
its branch; operators on constants are folded with the IR's own. -/
def compile {S : Scope} (calls : Calls S) (wrap : Failure → Failure) :
    {Γ : Ctx} → {τ : Ty} → Action S Γ τ → List E → GenM E
  | _, τ, .const v, _ => return E.lit τ.width v.toNat
  | _, τ, .var x, ρ => return ρ[x.index]?.getD (E.lit τ.width 0)
  | _, τ, .abort, _ => do
    failNow (wrap .abort)
    return E.lit τ.width 0
  | _, _, .let_ (σ := σ) x e body, ρ => do
    let v ← compile calls wrap e ρ
    bindLocal x σ.width v fun v => compile calls wrap body (v :: ρ)
  | _, _, .seq a b, ρ => do
    let _ ← compile calls wrap a ρ
    compile calls wrap b ρ
  | _, τ, .ite c t e, ρ => do
    let vc ← compile calls wrap c ρ
    match vc.val with
    | some 1 => compile calls wrap t ρ
    | some _ => compile calls wrap e ρ
    | none =>
      let (vt, lt, gt) ← branch (compile calls wrap t ρ)
      let (ve, le, ge) ← branch (compile calls wrap e ρ)
      -- What is known after the `if`, once it is printed.
      let merge : GenM Unit := modify fun g =>
        { g with dirty := gt.dirty || ge.dirty, called := (gt.called ++ ge.called).eraseDups,
                 sure := gt.sure.filter ge.sure.contains, dead := gt.dead && ge.dead }
      if lt.isEmpty && le.isEmpty then
        merge
        if τ.width = 0 then return E.lit 0 0
        else
          return { code := s!"({vc.value} ? {vt.code} : {ve.code})",
                   isBool := vt.isBool && ve.isBool }
      else if τ.width = 0 then
        emitIf vc.value lt le
        merge
        return E.lit 0 0
      else
        let r ← freshLocal "v"
        declared r
        emit s!"{cty τ.width} {r} = {zeroOf τ.width};" (sets := some r)
        let depth := (← get).depth + 1
        let assign (v : E) : Line := { depth, text := s!"{r} = {v.value};", sets := some r }
        emitIf vc.value (if gt.dead then lt else lt.push (assign vt))
          (if ge.dead then le else le.push (assign ve))
        merge
        return { code := r }
  | _, τ, .unop (σ := σ) op a, ρ => do
    let va ← compile calls wrap a ρ
    match va.val with
    | some k => return E.lit τ.width (op.eval (BitVec.ofNat σ.width k)).toNat
    | none => return unopExpr op σ.width τ.width va
  | _, τ, .binop (σ₁ := σ₁) (σ₂ := σ₂) op a b, ρ => do
    let va ← compile calls wrap a ρ
    let vb ← compile calls wrap b ρ
    match va.val, vb.val with
    | some x, some y =>
      return E.lit τ.width (op.eval (BitVec.ofNat σ₁.width x) (BitVec.ofNat σ₂.width y)).toNat
    | _, _ => binopExpr op σ₁.width σ₂.width τ.width va vb
  | _, _, .callValue j m arg, ρ => do
    let va ← compile calls wrap arg ρ
    calls.value j m va
  | _, _, .callAction j m arg, ρ => do
    let va ← compile calls wrap arg ρ
    calls.action j m va
    return E.lit 0 0

/-! ## Leaves -/

/-- What the generated code knows of a leaf: its name in the scope (for
failures and the trace), its identifier as a field of `state_t` and
`log_t`, what it is (`Leaf.kind`), whether some rule or method makes an
action call on it (only then does it have a log), and for an extern the
names of its methods in `externs`: per value method, per action method its
readiness and its application, then `tick`, `reset` and `show`; and for an
instance of a library extern, the provider's class in `tuna::ext`, the
member of `externs` that holds it and the clock the instance is on
(`Externs.findIn`). -/
structure Info where
  name : String
  id : String
  kind : Leaf.Kind
  written : Bool
  values : Array String := #[]
  ready : Array String := #[]
  apply : Array String := #[]
  tick : String := ""
  reset : String := ""
  showFn : String := ""
  provider : Option (String × String × String) := none
  /-- The braces that construct the provider, with the image of an
  instance that has one (`Extern.imageWidths`): `{{0x0ull, 0x13ull}, …}`, the
  `(address, word)` of each entry; nothing to construct it empty. -/
  providerInit : String := ""
  deriving Inhabited

/-- The member functions of a C++ provider of an extern at interface `J`
(`cpp/tuna_externs.hpp`), which the methods of `externs` of an instance
bound to it call: per value method `m`, `bool m(arg, ret&)`; per action
method `bool m_ready(arg)`, whether it would accept the call, and `bool
m(arg)`, the call, which refuses and changes nothing if it would not;
then `void on_tick()`, at every tick of the instance's clock (the
generated `e_tick` calls it for the ticks of that clock only, so a
provider knows no clock), `void on_reset()`, at every reset presented to
it (a reset of the instance's clock, at a tick of that clock or, for an
asynchronous one, at once), and `std::string show()`, which prints the
state as the
specification's `format` does.
Each `m` is the method's name as an identifier (`sanitize`), and each
argument and result of `w` bits is of `w`'s type (`cty`), as in `externs`. -/
structure ProviderNames where
  values : List String
  ready : List String
  apply : List String

/-- The names of the member functions of a provider of an extern at
interface `J` (`ProviderNames`). -/
def providerNames (J : Interface) : ProviderNames where
  values := J.values.map (sanitize ·.name)
  ready := J.actions.map (sanitize ·.name ++ "_ready")
  apply := J.actions.map (sanitize ·.name)

/-- The method body `code` of a childless node called `inst`, inlined
with the argument `a`: its failures are the method's (`inMethod`). -/
def inlineMethod {arg τ : Ty} (inst meth : String) (a : E)
    (code : Action [] [("arg", arg)] τ) : GenM E :=
  bindLocal "arg" arg.width a fun a => compile noCalls (Failure.inMethod inst meth) code [a]

/-- The checks of a read through `port` of a register or a memory that some
rule or method writes (`RegLog.read0`, `RegLog.read1`, and `MemLog`'s):
through port 0, that no earlier rule wrote it; through port 1, that none
wrote it through port 1, and the read is marked in `acc`. -/
def checkRead (info : Info) (port : Nat) : GenM Unit := do
  let id := info.id
  if port = 0 then
    failIf s!"log.{id}.wr0 || log.{id}.wr1" (.read0AfterWrite info.name) (stable := true)
  else
    failIf s!"log.{id}.wr1" (.read1AfterWrite1 info.name) (stable := true)
    emit s!"acc.{id}.rd1 = true;"
    setDirty

/-- The check of a write through `port` of a register or a memory
(`RegLog.write0`, `RegLog.write1`, and `MemLog`'s): through port 0, that
the cycle so far, the current rule included, neither wrote it nor read it
through port 1; through port 1, that it did not write it through port
1. -/
def checkWrite (info : Info) (port : Nat) : GenM Unit :=
  let id := info.id
  if port = 0 then
    failIf s!"acc.{id}.wr0 || acc.{id}.wr1 || acc.{id}.rd1" (.write0Conflict info.name)
  else failIf s!"acc.{id}.wr1" (.write1Conflict info.name)

/-- A call of value method `m` of a leaf with the argument `a`
(`Module.regInvoker`, `memInvoker`, `externInvoker`): a register's `rd0`
checks that no earlier rule wrote it and reads the state, its `rd1`
checks that none wrote it through port 1, marks the read and reads what
an earlier rule wrote through port 0, or the state; a memory's likewise,
forwarding by address; an extern's checks that no earlier rule called an
action method and calls the method; a reset level's reads its flag; a
childless node's is its body. A leaf that nothing writes is only read. -/
def leafValue (info : Info) : {J : Interface} → Leaf J → (m : Fin J.values.length) → E → GenM E
  | _, .reg _, m, _ => do
    let id := info.id
    if !info.written then return { code := s!"state.{id}" }
    checkRead info m.val
    return { code :=
      if m.val = 0 then s!"state.{id}" else s!"(log.{id}.wr0 ? log.{id}.data0 : state.{id})" }
  | _, .mem mm, m, a => do
    let id := info.id
    let read (a : E) : String := s!"(({cty mm.data})state.{id}[{a.value}])"
    if !info.written then return { code := read a }
    if m.val = 0 then
      checkRead info 0
      return { code := read a }
    let a ← atom mm.addr a
    checkRead info 1
    return { code :=
      s!"((log.{id}.wr0 && log.{id}.addr0 == {a.code}) ? log.{id}.data0 : {read a})" }
  | _, .extern _ J _, m, a => do
    let id := info.id
    let sig := J.values[m]
    let anyCall :=
      " || ".intercalate ((List.range J.actions.length).map fun k => s!"log.{id}.en{k}")
    if info.written && !anyCall.isEmpty then
      failIf anyCall (.externValueAfterAction info.name sig.name) (stable := true)
    let t ← freshLocal sig.name
    emit s!"{cty sig.ret.width} {t} = {zeroOf sig.ret.width};"
    failIf s!"!ext.{info.values.getD m.val ""}({a.value}, {t})"
      (.inMethod info.name sig.name .abort)
    return { code := t }
  | _, .rst _ _, ⟨0, _⟩, _ => return { code := s!"uint64_t(state.{info.id})" }
  | _, .rst _ _, ⟨_ + 1, h⟩, _ => absurd h (by simp [Interface.resetLevel])
  | _, .childless body _, m, a =>
    inlineMethod info.name body.iface.values[m].name a (body.values m)

/-- A call of action method `m` of a leaf with the argument `v`, after α:
a register's `wr0` checks that the cycle so far, this rule included,
neither wrote it nor read it through port 1, its `wr1` that it did not
write it through port 1, and both record the write in `acc`; a memory's
likewise, with the address above the data; an extern's checks that the
cycle so far called neither this method nor a later one and that the
extern accepts the call, and records it; a childless node's is its
body. -/
def leafAction (info : Info) : {J : Interface} → Leaf J → (m : Fin J.actions.length) → E → GenM Unit
  | _, .reg _, m, v => do
    let id := info.id
    let p := m.val
    checkWrite info p
    emit s!"acc.{id}.wr{p} = true;"
    emit s!"acc.{id}.data{p} = {v.value};"
    setDirty
  | _, .mem mm, m, v => do
    let id := info.id
    let w := mm.addr + mm.data
    let v ← atom w v
    let (addr, data) := match v.val with
      | some k =>
        let (a, d) := mm.splitWrite (BitVec.ofNat _ k)
        (litCode mm.addr a.toNat, litCode mm.data d.toNat)
      | none =>
        (if mm.addr = 0 then litCode 0 0
         else conv w mm.addr (if mm.data = 0 then v.operand else s!"({v.operand} >> {mm.data})"),
         masked mm.data (conv w mm.data v.operand))
    let p := m.val
    checkWrite info p
    emit s!"acc.{id}.wr{p} = true;"
    emit s!"acc.{id}.addr{p} = {addr};"
    emit s!"acc.{id}.data{p} = {data};"
    setDirty
  | _, .extern _ J _, m, v => do
    let id := info.id
    let sig := J.actions[m]
    for k in List.range J.actions.length do
      if m.val ≤ k then
        failIf s!"acc.{id}.en{k}"
          (if k = m.val then .externActionTwice info.name sig.name
           else .externActionOrder info.name sig.name ((J.actions[k]?.map (·.name)).getD ""))
    failIf s!"!ext.{info.ready.getD m.val ""}({v.value})" (.inMethod info.name sig.name .abort)
    emit s!"acc.{id}.en{m.val} = true;"
    if 0 < sig.arg.width then emit s!"acc.{id}.arg{m.val} = {v.value};"
    setDirty
  | _, .rst _ _, m, _ => absurd m.isLt (by simp [Interface.resetLevel])
  | _, .childless body _, m, v => do
    let _ ← inlineMethod info.name body.iface.actions[m].name v (body.actions m)

/-- The α flag of instance `j`, declared the first time it is asked
for. -/
def alphaFlag (j : Nat) (id : String) : GenM String := do
  match (← get).alphas.find? (·.1 == j) with
  | some (_, flag) => return flag
  | none =>
    let flag ← freshLocal ("alpha_" ++ id)
    modify fun g => { g with alphas := g.alphas.push (j, flag) }
    return flag

/-- The calls of a flat module's leaves, `alpha j` saying whether an
action call on `j` sets an α flag (`Body.cycleEval`'s
`repeatedActionCall`). It checks the flag only where an earlier call may
have set it. -/
def leafCalls {S : Scope} (leaves : (j : Fin S.length) → Leaf S[j].2) (info : Fin S.length → Info)
    (alpha : Fin S.length → Bool) : Calls S where
  value j m a := leafValue (info j) (leaves j) m a
  action j m v := do
    if (← get).dead then return
    if (← get).sure.contains j.val then failNow (.repeatedActionCall (info j).name)
    else if alpha j then
      let flag ← alphaFlag j.val (info j).id
      if (← get).called.contains j.val then
        failIf flag (.repeatedActionCall (info j).name)
        modify fun g => { g with alphasRead := flag :: g.alphasRead }
      emit s!"{flag} = true;" (flag := some flag)
    modify fun g =>
      { g with called := if g.called.contains j.val then g.called else j.val :: g.called,
               sure := if g.sure.contains j.val then g.sure else j.val :: g.sure }
    leafAction (info j) (leaves j) m v

/-- The most action calls of each instance `j` that one run of an action
can make, as the count of `(j, 0)` (`CallCounts`, which
`Action.valueCallCounts` keeps for value calls): the calls in sequence add
up (`CallCounts.seq`), and an `ite` makes those of one of its branches
(`CallCounts.alt`). -/
def actionCallCounts {S : Scope} : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → CallCounts S
  | _, _, .const _ | _, _, .var _ | _, _, .abort => []
  | _, _, .let_ _ e body => CallCounts.seq (actionCallCounts e) (actionCallCounts body)
  | _, _, .seq a b => CallCounts.seq (actionCallCounts a) (actionCallCounts b)
  | _, _, .ite c t e =>
    CallCounts.seq (actionCallCounts c) (CallCounts.alt (actionCallCounts t) (actionCallCounts e))
  | _, _, .unop _ a => actionCallCounts a
  | _, _, .binop _ a b => CallCounts.seq (actionCallCounts a) (actionCallCounts b)
  | _, _, .callValue _ _ arg => actionCallCounts arg
  | _, _, .callAction i _ arg => CallCounts.seq (actionCallCounts arg) [((i, 0), 1)]

/-- The most action calls of each instance that one run of `a` can make
(`actionCallCounts`), by instance, from one pass over `a`. Only an instance
that a rule may call twice needs α. -/
def maxCalls {S : Scope} {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) : Array Nat :=
  (actionCallCounts a).foldl (fun acc ((j, _), k) => acc.set! j.val k) (Array.replicate S.length 0)

/-- `line` without what its string literals hold. -/
def stripStrings (line : String) : String :=
  let (cs, _, _) := line.toList.foldl
    (fun (acc : List Char × Bool × Bool) c =>
      let (cs, inString, escaped) := acc
      if inString then
        if escaped then (cs, true, false)
        else if c == '\\' then (cs, true, true)
        else if c == '"' then (c :: cs, false, false)
        else (cs, true, false)
      else (c :: cs, c == '"', false))
    ([], false, false)
  String.ofList cs.reverse

/-- The identifiers that `line` names, each with how many times: the runs
of letters, digits and `_`, but those after a `.` (members) and those in
string literals. -/
def identifiers (line : String) : HashMap String Nat :=
  let add (m : HashMap String Nat) (id : String) (member : Bool) : HashMap String Nat :=
    if id.isEmpty || member then m else m.insert id (m.getD id 0 + 1)
  -- The identifiers so far, the one being read, whether a `.` is before
  -- it, and the previous character.
  let (m, id, member, _) := (stripStrings line).toList.foldl
    (fun (acc : HashMap String Nat × String × Bool × Char) c =>
      let (m, id, member, prev) := acc
      if c.isAlphanum || c == '_' then
        if id.isEmpty then (m, c.toString, prev == '.', c) else (m, id.push c, member, c)
      else (add m id member, "", false, c))
    ({}, "", false, ' ')
  add m id member

/-- Whether `line` names the local `name` (`identifiers`). -/
def mentions (line name : String) : Bool := (identifiers line).contains name

/-- `lines` without the declarations and assignments of the locals that
no other line reads, until none is left: they compute values that nothing
uses, without effects. A local is dead when every line left that names it
only sets it (`Line.sets`); its lines go, and the locals they name are
looked at again, until no local is left to look at. Each line's
identifiers are counted once (`identifiers`). -/
def prune (locals : List String) (lines : Array Line) : Array Line := Id.run do
  let ids := lines.map (identifiers ·.text)
  let isLocal : HashSet String := HashSet.ofList locals
  -- The lines that name each local.
  let mut uses : HashMap String (Array Nat) := {}
  for h : k in [0:ids.size] do
    for (n, _) in ids[k] do
      if isLocal.contains n then uses := uses.insert n ((uses.getD n #[]).push k)
  let mut removed : Array Bool := Array.replicate lines.size false
  let mut dead : HashSet String := {}
  let mut work := locals
  while true do
    match work with
    | [] => break
    | n :: rest =>
      work := rest
      if dead.contains n then continue
      let left := (uses.getD n #[]).filter (!removed.getD · true)
      if left.all fun k => (lines.getD k default).sets == some n then
        dead := dead.insert n
        for k in left do
          removed := removed.set! k true
          for (m, _) in ids.getD k {} do
            if isLocal.contains m && !dead.contains m then work := m :: work
  return (lines.zip removed).filterMap fun (l, r) => if r then none else some l

/-- The statements of a compiled body, without the α flags that no check
reads and the locals that nothing reads. -/
def finish (g : Gen) : Array Line :=
  let read : HashSet String := HashSet.ofList g.alphasRead
  prune g.locals.toList (g.lines.filter fun l => l.flag.all read.contains)

/-- A function of the model, from what compiling its body produced at
depth 2 (`g`, and its statements as `finish` leaves them): its α flags
that some check reads, its statements, then unless they always fail the commit of
its footprint `fp` (`log = acc`) and `return true`, and if a failure
needs it, the rollback
(`acc = log`) after the label `rollback`, which the statements jump to
from inside a block of their own, so that they bypass no declaration. -/
def wrapFunction (sig : String) (fp : List String) (g : Gen) (lines : Array Line) : List String :=
  let alphas := g.alphas.toList.filterMap fun (_, flag) =>
    if g.alphasRead.contains flag then some s!"bool {flag} = false;" else none
  -- A body that always fails ends in a jump or a return.
  let commit :=
    if g.dead then [] else fp.map (fun id => s!"    log.{id} = acc.{id};") ++ ["    return true;"]
  if g.rollback then
    [s!"  {sig} \{", "    {"] ++ alphas.map ("      " ++ ·) ++ (lines.map (·.render 1)).toList ++
      ["    }"] ++ commit ++ ["  rollback:"] ++
      fp.map (fun id => s!"    acc.{id} = log.{id};") ++ ["    return false;", "  }"]
  else
    [s!"  {sig} \{"] ++ alphas.map ("    " ++ ·) ++ (lines.map (·.render)).toList ++ commit ++
      ["  }"]

/-! ## The translation unit -/

/-- The fixed part of every model: includes and the helpers of namespace
`tuna`, with the trace's `maxEntries`. -/
def prelude : String := r##"#include <array>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <initializer_list>
#include <memory>
#include <string>
#include <type_traits>
#include <utility>
#include <vector>

namespace tuna {

using u128 = unsigned __int128;

// Operators that take more than one C++ operator, on values of n bits held
// in the low bits of a uint64_t or a u128, the bits above 0.

// The n-bit value a (0 < n < the width of T) sign-extended to the mask m.
template <class T> inline T sext(T a, unsigned n, T m) {
  return ((a >> (n - 1)) & 1) ? (a | (m & ~((T(1) << n) - 1))) : a;
}

// The n-bit value a (n > 0, m its mask) shifted right by b, filling with
// copies of its sign bit.
template <class T, class U> inline T ashr(T a, U b, unsigned n, T m) {
  T s = ((a >> (n - 1)) & 1) ? m : T(0);
  if (b >= n) return s;
  unsigned k = unsigned(b);
  return (a >> k) | (s & ~(m >> k));
}

// k copies of the n-bit value a side by side (k >= 2, n * k at most the
// width of T, or of a wide's value).
template <class T> inline T rep(T a, unsigned n, unsigned k) {
  T r{};
  for (unsigned i = 0; i < k; i++) r = (r << n) | a;
  return r;
}

// A value of any width as a stimulus gives it: its 64-bit words, the least
// significant first, as many as it has (none for 0). An argument of up to
// 128 bits is its u128, and a wider one is made from it (`wide`).
struct bits {
  std::vector<uint64_t> w;
  bool zero() const {
    for (uint64_t x : w)
      if (x != 0) return false;
    return true;
  }
  operator u128() const;
};

// Word i of a value, its 64-bit words the least significant first, 0 beyond
// those it has: of a uint64_t or a u128 and of a stimulus's bits here, of a
// wide below.
inline uint64_t word(u128 v, std::size_t i) { return i < 2 ? uint64_t(v >> (64 * i)) : 0; }
inline uint64_t word(const bits& v, std::size_t i) { return i < v.w.size() ? v.w[i] : 0; }

inline bits::operator u128() const { return u128(word(*this, 0)) | (u128(word(*this, 1)) << 64); }

// A value of N bits wider than a u128 holds (Tuna's `bits N` for N > 128):
// (N + 63) / 64 words of 64 bits, the least significant first, the value in
// the low N bits and the bits of the top word above them 0. Every operation
// below keeps them 0: it computes modulo 2^N, as Tuna's operators do. It
// converts to and from the other widths explicitly only: from a uint64_t, a
// u128, another wide or a stimulus's bits by zero extension or by keeping the
// low N bits, and to a uint64_t or a u128 by keeping their low bits. A literal
// lists the words, the least significant first, those left out 0:
// wide<200>{0x1ull, 0x2ull} is 2^65 + 1, and wide<200>{} is 0.
template <unsigned N> struct wide {
  static_assert(N > 0, "a wide value has bits");
  static constexpr unsigned words = (N + 63) / 64;
  // The bits of the top word that the value has.
  static constexpr uint64_t top = N % 64 == 0 ? ~uint64_t(0) : (uint64_t(1) << (N % 64)) - 1;
  std::array<uint64_t, words> w{};

  wide() = default;
  wide(std::initializer_list<uint64_t> ws) {
    unsigned i = 0;
    for (uint64_t x : ws)
      if (i < words) w[i++] = x;
    trim();
  }
  template <class T, class = typename std::enable_if<std::is_integral<T>::value>::type>
  explicit wide(T v) {
    w[0] = uint64_t(v);
    trim();
  }
  explicit wide(u128 v) {
    w[0] = uint64_t(v);
    if (words > 1) w[1] = uint64_t(v >> 64);
    trim();
  }
  template <unsigned M> explicit wide(const wide<M>& v) {
    for (unsigned i = 0; i < words && i < wide<M>::words; i++) w[i] = v.w[i];
    trim();
  }
  explicit wide(const bits& v) {
    for (unsigned i = 0; i < words; i++) w[i] = word(v, i);
    trim();
  }
  explicit operator uint64_t() const { return w[0]; }
  explicit operator u128() const { return u128(w[0]) | (words > 1 ? u128(w[1]) << 64 : 0); }
  // Bit i, for i < N.
  uint64_t bit(unsigned i) const { return (w[i / 64] >> (i % 64)) & 1; }
  // Clears the bits above N.
  void trim() { w[words - 1] &= top; }
};

template <unsigned N> inline wide<N> operator~(const wide<N>& a) {
  wide<N> r;
  for (unsigned i = 0; i < wide<N>::words; i++) r.w[i] = ~a.w[i];
  r.trim();
  return r;
}

template <unsigned N> inline wide<N> operator&(const wide<N>& a, const wide<N>& b) {
  wide<N> r;
  for (unsigned i = 0; i < wide<N>::words; i++) r.w[i] = a.w[i] & b.w[i];
  return r;
}

template <unsigned N> inline wide<N> operator|(const wide<N>& a, const wide<N>& b) {
  wide<N> r;
  for (unsigned i = 0; i < wide<N>::words; i++) r.w[i] = a.w[i] | b.w[i];
  return r;
}

template <unsigned N> inline wide<N> operator^(const wide<N>& a, const wide<N>& b) {
  wide<N> r;
  for (unsigned i = 0; i < wide<N>::words; i++) r.w[i] = a.w[i] ^ b.w[i];
  return r;
}

// a + b modulo 2^N, word by word with the carries.
template <unsigned N> inline wide<N> operator+(const wide<N>& a, const wide<N>& b) {
  wide<N> r;
  uint64_t carry = 0;
  for (unsigned i = 0; i < wide<N>::words; i++) {
    const u128 t = u128(a.w[i]) + b.w[i] + carry;
    r.w[i] = uint64_t(t);
    carry = uint64_t(t >> 64);
  }
  r.trim();
  return r;
}

// a - b modulo 2^N, word by word with the borrows.
template <unsigned N> inline wide<N> operator-(const wide<N>& a, const wide<N>& b) {
  wide<N> r;
  uint64_t borrow = 0;
  for (unsigned i = 0; i < wide<N>::words; i++) {
    const u128 t = u128(a.w[i]) - b.w[i] - borrow;
    r.w[i] = uint64_t(t);
    borrow = uint64_t(t >> 64) & 1;
  }
  r.trim();
  return r;
}

// The low N bits of a * b: the schoolbook product, without the words above
// the width.
template <unsigned N> inline wide<N> operator*(const wide<N>& a, const wide<N>& b) {
  wide<N> r;
  for (unsigned i = 0; i < wide<N>::words; i++) {
    uint64_t carry = 0;
    for (unsigned j = 0; i + j < wide<N>::words; j++) {
      const u128 t = u128(a.w[i]) * b.w[j] + r.w[i + j] + carry;
      r.w[i + j] = uint64_t(t);
      carry = uint64_t(t >> 64);
    }
  }
  r.trim();
  return r;
}

// a shifted left by k, of any unsigned type: 0 if k >= N.
template <unsigned N, class U> inline wide<N> operator<<(const wide<N>& a, U k) {
  wide<N> r;
  if (u128(k) >= N) return r;
  const unsigned q = unsigned(k) / 64, s = unsigned(k) % 64;
  for (unsigned i = q; i < wide<N>::words; i++) {
    r.w[i] = a.w[i - q] << s;
    if (s != 0 && i > q) r.w[i] |= a.w[i - q - 1] >> (64 - s);
  }
  r.trim();
  return r;
}

// a shifted right by k, filling with zeroes: 0 if k >= N.
template <unsigned N, class U> inline wide<N> operator>>(const wide<N>& a, U k) {
  wide<N> r;
  if (u128(k) >= N) return r;
  const unsigned q = unsigned(k) / 64, s = unsigned(k) % 64;
  for (unsigned i = 0; i + q < wide<N>::words; i++) {
    r.w[i] = a.w[i + q] >> s;
    if (s != 0 && i + q + 1 < wide<N>::words) r.w[i] |= a.w[i + q + 1] << (64 - s);
  }
  return r;
}

// a shifted right by k, filling with copies of its sign bit: every bit a
// copy of it if k >= N.
template <unsigned N, class U> inline wide<N> ashr(const wide<N>& a, U k) {
  wide<N> r = a >> k;
  if (a.bit(N - 1)) r = r | ~(~wide<N>() >> k);
  return r;
}

// The n-bit value a (0 < n < N) sign-extended to N bits.
template <unsigned N> inline wide<N> sext(const wide<N>& a, unsigned n) {
  return a.bit(n - 1) ? a | ~(~wide<N>() >> (N - n)) : a;
}

template <unsigned N> inline bool operator==(const wide<N>& a, const wide<N>& b) {
  return a.w == b.w;
}

// Unsigned less than, from the top word down.
template <unsigned N> inline bool operator<(const wide<N>& a, const wide<N>& b) {
  for (unsigned i = wide<N>::words; i-- > 0;)
    if (a.w[i] != b.w[i]) return a.w[i] < b.w[i];
  return false;
}

template <unsigned N> inline bool operator<=(const wide<N>& a, const wide<N>& b) {
  return !(b < a);
}

// Signed (two's complement) less than: a negative value is below every other
// one, and two of the same sign compare as unsigned.
template <unsigned N> inline bool slt(const wide<N>& a, const wide<N>& b) {
  return a.bit(N - 1) != b.bit(N - 1) ? a.bit(N - 1) == 1 : a < b;
}

// Signed less than or equal.
template <unsigned N> inline bool sle(const wide<N>& a, const wide<N>& b) {
  return a.bit(N - 1) != b.bit(N - 1) ? a.bit(N - 1) == 1 : a <= b;
}

// Bit k of a, of any unsigned type, as 0 or 1: 0 if k >= N.
template <unsigned N, class U> inline uint64_t sel(const wide<N>& a, U k) {
  return u128(k) >= N ? 0 : a.bit(unsigned(k));
}

// A shift amount or a bit position of more than 128 bits as a uint64_t: its
// value if that fits, else 2^64 - 1, which is beyond every width as well.
template <unsigned N> inline uint64_t amount(const wide<N>& a) {
  for (unsigned i = 1; i < wide<N>::words; i++)
    if (a.w[i] != 0) return ~uint64_t(0);
  return a.w[0];
}

// Word i of a wide (`word` above).
template <unsigned N> inline uint64_t word(const wide<N>& v, std::size_t i) {
  return i < wide<N>::words ? v.w[i] : 0;
}

// The low n hexadecimal digits of a value (of any type `word` takes), the
// most significant first.
template <class V> inline std::string hex_digits(const V& v, unsigned n) {
  std::string s;
  for (unsigned i = n; i-- > 0;) s += "0123456789abcdef"[(word(v, i / 16) >> (4 * (i % 16))) & 15];
  return s;
}

// A value of w bits as the trace prints it, in Lean's BitVec notation:
// 0x2a#8, as many hexadecimal digits as the width needs, one at width 0.
template <class V> inline std::string hex(const V& v, unsigned w) {
  return "0x" + hex_digits(v, w == 0 ? 1 : (w + 3) / 4) + "#" + std::to_string(w);
}

// Byte k of a value, the least significant first.
template <class V> inline uint64_t byte_at(const V& v, unsigned k) {
  return (word(v, k / 8) >> (8 * (k % 8))) & 0xffull;
}

"## ++ s!"// How many entries of a memory the trace lists at most (Tuna's `Cpp.maxEntries`).
constexpr std::size_t max_entries = {maxEntries};
" ++ r##"
// A memory's contents as the trace prints them: its first max_entries
// entries, then " #fnv64 " and the digest of all of them (Tuna's
// `Cpp.memDigest`): 64-bit FNV-1a over every entry in address order, each as
// the (w + 7) / 8 bytes of its value, the least significant first.
template <class T, std::size_t N>
inline std::string entries(const std::array<T, N>& m, unsigned w) {
  std::string s = "[";
  for (std::size_t i = 0; i < N && i < max_entries; i++) {
    if (i > 0) s += ", ";
    s += hex(m[i], w);
  }
  if (N > max_entries) s += ", ...";
  uint64_t h = 0xcbf29ce484222325ull;
  for (std::size_t i = 0; i < N; i++) {
    for (unsigned k = 0; k < (w + 7) / 8; k++) {
      h ^= byte_at(m[i], k);
      h *= 0x100000001b3ull;
    }
  }
  return s + "] #fnv64 0x" + hex_digits(h, 16);
}

// What the trace prints of a memory (`entries`), kept from one print to the
// next: only a commit that writes the memory changes it (memories have no
// reset), and the model's commit then clears it.
struct shown_entries {
  std::string text;  // empty until the next print computes it
  template <class T, std::size_t N>
  const std::string& of(const std::array<T, N>& m, unsigned w) {
    if (text.empty()) text = entries(m, w);
    return text;
  }
  void clear() { text.clear(); }
};

// What the environment got from a value method and an action method of
// the design in a tick, if it called it. A value method's result is held
// in a u128 (`value_out`) unless one of the design's is wider.
template <class T> struct value_of {
  bool called = false;
  bool ok = false;
  T ret{};
  const char* why = nullptr;
};
using value_out = value_of<u128>;
struct action_out {
  bool called = false;
  bool ok = false;
  const char* why = nullptr;
};

// Stimuli, as `tuna run --stimulus` reads them (Tuna.Stimulus): one event per
// line, `tick <clock> <input>=<value> <output>=<value> <reset>...` or `async
// <reset>`, a word that starts with `#` starting a comment. What follows reads
// one in terms of the design's names (`design_desc`), with Tuna's errors, and
// fits it to a number of cycles.

// An input or output of the design: its name, its argument's width and its
// clock.
struct method_desc {
  const char* name;
  unsigned width;
  const char* clock;
};

// A reset of the design: its name, the clock it is declared on, and whether
// it is asynchronous.
struct reset_desc {
  const char* name;
  const char* clock;
  bool async;
};

// The design's clocks, inputs, outputs and resets, in declaration order.
struct design_desc {
  std::vector<const char*> clocks;
  std::vector<method_desc> inputs;
  std::vector<method_desc> outputs;
  std::vector<reset_desc> resets;
};

// An event of a run: a tick of the clock `index`, with whether each input is
// driven and with what, each output's argument and whether each reset is
// asserted; or the asynchronous reset `index`.
struct stim_event {
  bool async = false;
  std::size_t index = 0;
  std::vector<bool> driven;
  std::vector<bits> in_args;
  std::vector<bits> out_args;
  std::vector<bool> asserted;
};

// A tick of the clock `c` with no input driven, every output read with 0 and
// no reset asserted.
inline stim_event silent_tick(const design_desc& d, std::size_t c) {
  stim_event e;
  e.index = c;
  e.driven.assign(d.inputs.size(), false);
  e.in_args.assign(d.inputs.size(), bits());
  e.out_args.assign(d.outputs.size(), bits());
  e.asserted.assign(d.resets.size(), false);
  return e;
}

// The position of the first entry of `v` named `name`, or its size if none is.
template <class T>
inline std::size_t find_named(const std::vector<T>& v, const std::string& name) {
  std::size_t i = 0;
  while (i < v.size() && name != v[i].name) i++;
  return i;
}

// The value of the digit `c` in `base`, or -1 if it is not one.
inline int digit(char c, unsigned base) {
  const int v = c >= '0' && c <= '9'   ? c - '0'
                : c >= 'a' && c <= 'f' ? c - 'a' + 10
                : c >= 'A' && c <= 'F' ? c - 'A' + 10
                                       : 16;
  return v < int(base) ? v : -1;
}

// A value as a stimulus writes it, an IR literal: `tt`, or decimal, `0x`
// hexadecimal or `0b` binary digits, then optionally `#` and a decimal width.
// False if `text` is not one; otherwise whether its value needs more than
// `limit` bits, its value if not, and its width: the one after `#` (saturated
// above every width, at 10^10), else a binary literal's count of digits, else
// -1. The value is computed in limit / 64 + 1 words, which hold every value
// that fits.
inline bool parse_value(const std::string& text, unsigned limit, bits& value, bool& overflow,
                        long long& width) {
  value.w.assign(limit / 64 + 1, 0);
  overflow = false;
  width = -1;
  if (text == "tt") {
    width = 0;
    return true;
  }
  unsigned base = 10;
  std::size_t i = 0;
  if (text.size() >= 2 && text[0] == '0' && (text[1] == 'x' || text[1] == 'X')) {
    base = 16;
    i = 2;
  } else if (text.size() >= 2 && text[0] == '0' && (text[1] == 'b' || text[1] == 'B')) {
    base = 2;
    i = 2;
  }
  const std::size_t start = i;
  for (; i < text.size(); i++) {
    const int v = digit(text[i], base);
    if (v < 0) break;
    if (overflow) continue;
    uint64_t carry = uint64_t(v);
    for (uint64_t& x : value.w) {
      const u128 t = u128(x) * base + carry;
      x = uint64_t(t);
      carry = uint64_t(t >> 64);
    }
    if (carry != 0 || (value.w.back() >> (limit % 64)) != 0) overflow = true;
  }
  if (i == start) return false;
  if (base == 2) width = (long long)(i - start);
  if (i == text.size()) return true;
  if (text[i] != '#' || i + 1 == text.size()) return false;
  long long w = 0;
  for (i++; i < text.size(); i++) {
    if (text[i] < '0' || text[i] > '9') return false;
    if (w < 10000000000LL) w = w * 10 + (text[i] - '0');
  }
  width = w;
  return true;
}

// The words of a line: the runs of characters other than spaces, tabs and
// carriage returns, up to the first that starts with `#`.
inline std::vector<std::string> split_words(const std::string& line) {
  std::vector<std::string> words;
  std::string word;
  for (char c : line) {
    if (c != ' ' && c != '\t' && c != '\r') {
      word += c;
    } else if (!word.empty()) {
      words.push_back(word);
      word.clear();
    }
  }
  if (!word.empty()) words.push_back(word);
  std::size_t n = 0;
  while (n < words.size() && words[n][0] != '#') n++;
  words.resize(n);
  return words;
}

// The event of a line whose words are `w`, which are not none, appended to
// `events`; or false, and what is wrong with the line in `err`. The checks
// are Tuna's (`Stimulus.parseLine`), in its order.
inline bool parse_line(const design_desc& d, const std::vector<std::string>& w,
                       std::vector<stim_event>& events, std::string& err) {
  if (w[0] == "async") {
    if (w.size() != 2) {
      err = "async takes one reset";
      return false;
    }
    const std::size_t r = find_named(d.resets, w[1]);
    if (r == d.resets.size()) {
      err = "no reset named " + w[1];
      return false;
    }
    if (!d.resets[r].async) {
      err = w[1] + " is synchronous; assert it on a tick of " + d.resets[r].clock;
      return false;
    }
    stim_event e = silent_tick(d, 0);
    e.async = true;
    e.index = r;
    events.push_back(e);
    return true;
  }
  if (w[0] != "tick") {
    err = "expected tick or async, found " + w[0];
    return false;
  }
  if (w.size() == 1) {
    err = "expected a clock after tick";
    return false;
  }
  const std::string& clk = w[1];
  std::size_t c = 0;
  while (c < d.clocks.size() && clk != d.clocks[c]) c++;
  if (c == d.clocks.size()) {
    err = "no clock named " + clk;
    if (d.clocks.empty()) err += "; the design has no clocks";
    else err += "; the clocks are ";
    for (std::size_t i = 0; i < d.clocks.size(); i++) {
      if (i > 0) err += ", ";
      err += d.clocks[i];
    }
    return false;
  }
  stim_event e = silent_tick(d, c);
  std::vector<bool> read(d.outputs.size(), false);
  for (std::size_t i = 2; i < w.size(); i++) {
    const std::string& item = w[i];
    const std::size_t eq = item.find('=');
    const std::string name = item.substr(0, eq);
    if (eq == std::string::npos) {
      const std::size_t r = find_named(d.resets, name);
      if (r == d.resets.size()) {
        if (find_named(d.inputs, name) < d.inputs.size() ||
            find_named(d.outputs, name) < d.outputs.size())
          err = name + " needs a value, " + name + "=v";
        else
          err = "no reset named " + name;
        return false;
      }
      if (e.asserted[r]) {
        err = name + " given twice";
        return false;
      }
      if (clk != d.resets[r].clock) {
        err = name + " is on clock " + d.resets[r].clock + ", not " + clk;
        return false;
      }
      e.asserted[r] = true;
      continue;
    }
    const std::string text = item.substr(eq + 1);
    if (name.empty()) {
      err = "expected a name before = in " + item;
      return false;
    }
    std::size_t m = find_named(d.inputs, name);
    const bool input = m < d.inputs.size();
    if (!input) m = find_named(d.outputs, name);
    if (!input && m == d.outputs.size()) {
      if (find_named(d.resets, name) < d.resets.size())
        err = name + " is a reset, asserted without a value";
      else
        err = "no input or output named " + name;
      return false;
    }
    const method_desc& md = input ? d.inputs[m] : d.outputs[m];
    if (input ? e.driven[m] : read[m]) {
      err = name + " given twice";
      return false;
    }
    if (clk != md.clock) {
      err = name + " is on clock " + md.clock + ", not " + clk;
      return false;
    }
    if (text.empty()) {
      err = "expected a value after " + name + "=";
      return false;
    }
    bits v;
    bool overflow = false;
    long long width = -1;
    if (!parse_value(text, md.width, v, overflow, width)) {
      err = text + " is not a value";
      return false;
    }
    if (width >= 0 && width != (long long)md.width) {
      err = name + " takes bits " + std::to_string(md.width) + ", not " + text;
      return false;
    }
    if (overflow) {
      err = text + " does not fit in " + std::to_string(md.width) + " bits";
      return false;
    }
    if (input) {
      e.driven[m] = true;
      e.in_args[m] = v;
    } else {
      read[m] = true;
      e.out_args[m] = v;
    }
  }
  events.push_back(e);
  return true;
}

// The events of the stimulus `text`, appended to `events`; or false, and the
// line that is wrong and what is wrong with it.
inline bool parse_stimulus(const design_desc& d, const std::string& text,
                           std::vector<stim_event>& events, unsigned long& line,
                           std::string& err) {
  std::size_t start = 0;
  line = 0;
  while (start <= text.size()) {
    std::size_t end = text.find('\n', start);
    if (end == std::string::npos) end = text.size();
    line++;
    const std::vector<std::string> words = split_words(text.substr(start, end - start));
    if (!words.empty() && !parse_line(d, words, events, err)) return false;
    start = end + 1;
  }
  return true;
}

// The events of a run, as a range: those of a stimulus (`given`), then the
// ticks that `fit` adds, made as the run reaches them: for each cycle k below
// `cycles`, in the order of the clocks, the tick with nothing driven or
// asserted (`silent`) of each clock that `given` ticks at most k times
// (`ticks`).
struct run_events {
  std::vector<stim_event> given;
  std::vector<stim_event> silent;    // per clock
  std::vector<unsigned long> ticks;  // per clock
  unsigned long cycles = 0;

  // An event: the i-th of `given` or, past them, the silent tick of the
  // clock c in the cycle k.
  class iterator {
   public:
    iterator(const run_events& events, std::size_t at, unsigned long cycle)
        : r(&events), i(at), k(cycle) {
      settle();
    }
    const stim_event& operator*() const { return i < r->given.size() ? r->given[i] : r->silent[c]; }
    iterator& operator++() {
      if (i < r->given.size())
        i++;
      else
        c++;
      settle();
      return *this;
    }
    bool operator!=(const iterator& o) const { return i != o.i || k != o.k || c != o.c; }

   private:
    // Past `given`, moves to the first silent tick from (k, c) on, or to
    // the end, (cycles, 0).
    void settle() {
      if (i < r->given.size()) return;
      for (; k < r->cycles; k++, c = 0)
        for (; c < r->ticks.size(); c++)
          if (r->ticks[c] <= k) return;
    }
    const run_events* r;
    std::size_t i;
    unsigned long k;
    std::size_t c = 0;
  };
  iterator begin() const { return iterator(*this, 0, 0); }
  iterator end() const { return iterator(*this, given.size(), cycles); }
};

// The events as a run of `n` cycles (Tuna's `Stimulus.fit`): their longest
// prefix in which no clock ticks more than `n` times, then ticks with nothing
// driven or asserted that bring every clock to `n` ticks, in the order of
// their numbers and, for one number, of the clocks (`run_events`).
inline void fit(const design_desc& d, run_events& r, unsigned long n) {
  r.ticks.assign(d.clocks.size(), 0);
  std::size_t keep = 0;
  while (keep < r.given.size() && (r.given[keep].async || r.ticks[r.given[keep].index] < n)) {
    if (!r.given[keep].async) r.ticks[r.given[keep].index]++;
    keep++;
  }
  r.given.resize(keep);
  r.silent.clear();
  for (std::size_t c = 0; c < d.clocks.size(); c++) r.silent.push_back(silent_tick(d, c));
  r.cycles = n;
}

// What the trace shows of a tick's environment (Tuna's `Stimulus.args`):
// " [put=0x05#8 rst]", the inputs driven, the outputs read with an argument
// other than 0 and the resets asserted, or nothing if there are none.
inline std::string bracket(const design_desc& d, const stim_event& e) {
  std::string s;
  for (std::size_t i = 0; i < d.inputs.size(); i++)
    if (e.driven[i])
      s += (s.empty() ? "" : " ") + std::string(d.inputs[i].name) + "=" +
           hex(e.in_args[i], d.inputs[i].width);
  for (std::size_t i = 0; i < d.outputs.size(); i++)
    if (!e.out_args[i].zero())
      s += (s.empty() ? "" : " ") + std::string(d.outputs[i].name) + "=" +
           hex(e.out_args[i], d.outputs[i].width);
  for (std::size_t i = 0; i < d.resets.size(); i++)
    if (e.asserted[i]) s += (s.empty() ? "" : " ") + std::string(d.resets[i].name);
  return s.empty() ? s : " [" + s + "]";
}

// The events of a run from the program's arguments, as `tuna run` takes them:
// `[cycles] [--stimulus file]`, in either order. Without a stimulus, `cycles`
// cycles (5 by default), each a tick of every clock in the order the design
// declares them, with no input driven, every output read with 0 and no reset
// asserted; with one, its events, as a run of `cycles` cycles if that is given
// (`fit`). Returns 0, or the exit code of an error, which it reported.
inline int read_args(int argc, char** argv, const design_desc& d, run_events& events) {
  const char* path = nullptr;
  bool counted = false;
  unsigned long n = 5;
  for (int i = 1; i < argc; i++) {
    const std::string a = argv[i];
    if (a == "--stimulus" && i + 1 < argc && !path) {
      path = argv[++i];
    } else if (!counted && !a.empty() && a.find_first_not_of("0123456789") == std::string::npos) {
      n = std::strtoul(argv[i], nullptr, 10);
      counted = true;
    } else {
      std::fprintf(stderr, "usage: %s [cycles] [--stimulus file]\n", argv[0]);
      return 2;
    }
  }
  if (!path) {
    fit(d, events, n);
    return 0;
  }
  std::FILE* f = std::fopen(path, "rb");
  std::string text;
  if (f) {
    char buf[4096];
    std::size_t got = 0;
    while ((got = std::fread(buf, 1, sizeof buf, f)) > 0) text.append(buf, got);
  }
  if (!f || std::ferror(f)) {
    if (f) std::fclose(f);
    std::fprintf(stderr, "%s: cannot read %s\n", argv[0], path);
    return 2;
  }
  std::fclose(f);
  unsigned long line = 0;
  std::string err;
  if (!parse_stimulus(d, text, events.given, line, err)) {
    std::fprintf(stderr, "%s: %s:%lu: %s\n", argv[0], path, line, err.c_str());
    return 2;
  }
  if (counted) fit(d, events, n);
  return 0;
}
"##

/-- The enumerators of an `enum`, between its braces. -/
def enumerators (ids : List String) : String :=
  if ids.isEmpty then "" else " " ++ ", ".intercalate ids ++ " "

/-- The resets of `D` by name, in declaration order, once each: what a
stimulus asserts by position (`stim_event::asserted`). -/
def resetNames (D : Design) : List String := (D.resets.map (·.name)).eraseDups

/-- `describe()`, the design's clocks, inputs, outputs and resets by name
(`design_desc`), against which the prelude reads a stimulus: the clocks
and resets in declaration order, the inputs (action methods) and outputs
(value methods) in the interface's. The C++ simulator and the testbench
of the SystemVerilog (`Tuna.Testbench`) both print it. -/
def describeCode (D : Design) : List String :=
  ["", "// The design's clocks, inputs, outputs and resets, by name, as a stimulus",
   "// refers to them.", "inline design_desc describe() {", "  design_desc d;"] ++
  D.clocks.eraseDups.map (fun c => s!"  d.clocks.push_back({cstr c});") ++
  D.iface.actions.map (fun sig =>
    s!"  d.inputs.push_back(\{{cstr sig.name}, {sig.arg.width}u, {cstr sig.clock}});") ++
  D.iface.values.map (fun sig =>
    s!"  d.outputs.push_back(\{{cstr sig.name}, {sig.arg.width}u, {cstr sig.clock}});") ++
  (resetNames D).map (fun rs =>
    let clock := ((Stimulus.resetDecl? D rs).map (·.clock)).getD ""
    s!"  d.resets.push_back(\{{cstr rs}, {cstr clock}, " ++
      s!"{if D.isAsync rs then "true" else "false"}});") ++
  ["  return d;", "}"]

/-- The design's model, the part after `prelude` (see the module's
documentation), for its flat top module `body` over `leaves`, or what is
not supported: memories larger than every backend supports
(`Design.unsupported`), with their message. -/
def designCode (D : Design) (lib : List Externs.Extern) {S : Scope} (body : Body S)
    (leaves : (j : Fin S.length) → Leaf S[j].2) : Except String String := Id.run do
  let tooLarge := D.unsupported
  if !tooLarge.isEmpty then return .error ("; ".intercalate tooLarge)
  let n := S.length
  let I := body.iface
  let js := List.finRange n
  -- Each leaf in the design's names, its ports renamed through its binding.
  let kinds : Array Leaf.Kind := js.toArray.map fun j => (leaves j).kind.through (body.binds j)
  let kind (j : Fin n) : Leaf.Kind := kinds.getD j.val .childless
  -- What every rule and method calls, for the leaves that have a log.
  let called : Array Bool :=
    body.calls.2.foldl (fun a (j, _) => a.set! j.val true) (Array.replicate n false)
  let written (j : Fin n) : Bool :=
    (match kind j with | .childless => false | _ => true) && called.getD j.val false
  -- Names: the leaves' fields, the externs' methods, the model's functions.
  let ids := (Names.initial.freshAll (js.map fun j => S[j].1)).1.toArray
  let mut extNames : Names := .initial
  let mut infos : Array Info := #[]
  for j in js do
    let id := ids.getD j.val ""
    let base : Info := { name := S[j].1, id, kind := kind j, written := written j }
    match kind j with
    | .extern e J args =>
      let (values, ns) := extNames.freshAll (J.values.map fun s => id ++ "_" ++ s.name)
      let (ready, ns) := ns.freshAll (J.actions.map fun s => id ++ "_" ++ s.name ++ "_ready")
      let (apply, ns) := ns.freshAll (J.actions.map fun s => id ++ "_" ++ s.name)
      let (fixed, ns) := ns.freshAll [id ++ "_tick", id ++ "_reset", id ++ "_show"]
      -- An instance of a library extern holds its provider in a member.
      -- Its class is a template of the parameters of an extern generic in
      -- its widths, `bram<9, 8>`, and it is constructed with its image.
      let (provider, providerInit, ns) := match Externs.findIn lib e J with
        | some (x, p, clk) =>
          let (member, ns) := ns.fresh (id ++ "_impl")
          let targs := match x.cppParams p with
            | [] => ""
            | ts => "<" ++ ", ".intercalate (ts.map toString) ++ ">"
          let init := match x.imageWidths p, args.lookup "image" with
            | some _, some (.image es@(_ :: _)) =>
              "{" ++ ", ".intercalate ((MemFile.normalize es).map fun (a, v) =>
                s!"\{0x{MemFile.hexDigits 1 a}ull, 0x{MemFile.hexDigits 1 v}ull}") ++ "}"
            | _, _ => ""
          (some (x.name ++ targs, member, clk), init, ns)
        | none => (none, "", ns)
      extNames := ns
      let ext : Info :=
        { base with
          values := values.toArray, ready := ready.toArray, apply := apply.toArray,
          tick := fixed.getD 0 "", reset := fixed.getD 1 "", showFn := fixed.getD 2 "",
          provider, providerInit }
      infos := infos.push ext
    | _ => infos := infos.push base
  let info (j : Fin n) : Info := infos.getD j.val default
  let clocks := D.clocks.eraseDups
  let resetDecls := D.resets.eraseDups
  let resetNames := Cpp.resetNames D
  -- The derived resets of the flat top, after the ports among the resets'
  -- ids, so that a stimulus's positions are the ports' still.
  let derived := body.derived
  let derivedNames := (derived.map (·.name)).eraseDups
  let (clockIds, _) := Names.initial.freshAll clocks
  let (allResetIds, _) := Names.initial.freshAll (resetNames ++ derivedNames)
  let resetIds := allResetIds.take resetNames.length
  let derivedIds := allResetIds.drop resetNames.length
  let derivedId? (x : String) : Option String := (derivedNames.zip derivedIds).lookup x
  let derivedDecl? (x : String) : Option (DerivedReset S) := derived.find? (·.name == x)
  let clockId (c : String) : String := ((clocks.zip clockIds).lookup c).getD ""
  let resetId? (rs : String) : Option String := (resetNames.zip resetIds).lookup rs
  -- Whether `x` is a derived reset of `c`, which a tick of `c` samples, or an
  -- asynchronous one, which a settle applies.
  let derivedOn (c x : String) : Bool := (derivedDecl? x).any (·.clock == c)
  let derivedAsync (x : String) : Bool := (derivedDecl? x).any (·.kind == .async)
  let (inputNames, _) := Names.initial.freshAll
    ((I.values.map (·.name ++ "_arg")) ++
      I.actions.flatMap fun s => [s.name ++ "_en", s.name ++ "_arg"])
  let inputArg (m : Nat) : String := inputNames.getD m ""
  let inputEn (m : Nat) : String := inputNames.getD (I.values.length + 2 * m) ""
  let inputActArg (m : Nat) : String := inputNames.getD (I.values.length + 2 * m + 1) ""
  let (ruleFns, members) := Names.initial.freshAll (body.rules.map ("rule_" ++ ·.name))
  let (valueFns, members) := members.freshAll (I.values.map ("value_" ++ ·.name))
  let (actionFns, members) := members.freshAll (I.actions.map ("action_" ++ ·.name))
  let (cycleFns, members) := members.freshAll (clocks.map ("cycle_" ++ ·))
  let (derivedFns, members) := members.freshAll (derived.map ("derived_" ++ ·.name))
  let (assertedFns, members) := members.freshAll (derived.map ("asserted_" ++ ·.name))
  let (settleFn, members) := members.fresh "settle"
  -- Whether the design settles at all: one without derived resets makes no
  -- passes (`Design.settlePasses`), so it has no settle function and no
  -- calls of one.
  let settles := D.settlePasses != 0
  let settleCall : List String := if settles then [s!"    {settleFn}();"] else []
  -- The local of a tick or a settle that holds whether the derived reset `x`
  -- is asserted, its condition evaluated on the state the step started in.
  let (derivedLocals, members) := members.freshAll (derivedIds.map ("is_" ++ ·))
  let derivedLocal (x : String) : String :=
    ((derivedNames.zip derivedLocals).lookup x).getD ""
  -- The counter of a settle's passes.
  let (passLocal, members) := members.fresh "pass"
  -- What the trace prints of each memory, kept until a commit writes it.
  let memIds := infos.toList.filterMap fun i => match i.kind with | .mem _ => some i.id | _ => none
  let (shownIds, _) := members.freshAll (memIds.map (· ++ "_shown"))
  let shownOf (id : String) : String := ((memIds.zip shownIds).lookup id).getD ""
  let cycleFn (c : String) : String := ((clocks.zip cycleFns).lookup c).getD ""
  -- The footprint of a body: the leaves whose `acc` entry it may change, those
  -- written that it calls an action method of or reads through port 1.
  let footprint (acts : List (Fin n × Nat)) (vals : List (Fin n × Nat)) : List String :=
    let acted : HashSet Nat := HashSet.ofList (acts.map (·.1.val))
    let read1 : HashSet Nat :=
      HashSet.ofList (vals.filterMap fun (j, p) => if p == 1 then some j.val else none)
    js.filterMap fun j =>
      let i := info j
      let ports := match i.kind with | .reg _ | .mem _ => true | _ => false
      if i.written && (acted.contains j.val || (ports && read1.contains j.val)) then some i.id
      else none
  -- Rules: α only for an instance the rule may call twice.
  let mut functions : Array String := #[]
  for i in List.finRange body.rules.length do
    let r := body.rules[i]
    let acts := r.body.actionCalls
    let counts := maxCalls r.body
    let calls := leafCalls leaves info fun j => 2 ≤ counts.getD j.val 0
    let (_, g) := (compile calls id r.body []).run { depth := 2 }
    functions := functions ++ [""] ++ comment "  " r.pretty ++
      wrapFunction s!"bool {ruleFns.getD i.val ""}()" (footprint acts r.body.valueCalls) g
        (finish g)
  -- A method of the interface, `name`, as the function `fn`: like a rule's,
  -- with its argument, named only if the body reads it, α for an instance
  -- that one path may call `threshold` times, and `epilogue` given the
  -- body's value; a value method's also returns its value, its type `ret`,
  -- through a reference, which its epilogue assigns at the end of every
  -- path that reaches it, and so named unless every path fails.
  let methodFn {σ τ : Ty} (fn name : String) (code : Action S [("arg", σ)] τ) (threshold : Nat)
      (ret : Option Nat) (epilogue : E → GenM Unit) : List String :=
    let counts := maxCalls code
    let calls := leafCalls leaves info fun j => threshold ≤ counts.getD j.val 0
    let k : GenM String := do
      let arg ← freshLocal "arg"
      epilogue (← compile calls id code [{ code := arg }])
      return arg
    let (arg, g) := k.run { depth := 2 }
    let lines := finish g
    let param := cty σ.width ++ if lines.any (mentions ·.text arg) then " " ++ arg else ""
    let retParam := match ret with
      | some w => s!", {cty w}&" ++ if g.dead then "" else " ret"
      | none => ""
    [""] ++ comment "  " (Body.prettyMethod name code.pretty) ++
      wrapFunction s!"bool {fn}({param}{retParam})" (footprint code.actionCalls code.valueCalls)
        g lines
  -- Value methods: α for every instance, since an action call fails.
  for m in List.finRange I.values.length do
    let sig := I.values[m]
    functions := functions ++ methodFn (valueFns.getD m.val "") sig.name (body.values m) 1
      (some sig.ret.width) fun r => do
        for j in js do
          let g ← get
          if g.dead then pure ()
          else if g.sure.contains j.val then failNow (.valueMethodWrites (info j).name sig.name)
          else if g.called.contains j.val then
            let flag ← alphaFlag j.val (info j).id
            failIf flag (.valueMethodWrites (info j).name sig.name)
            modify fun g => { g with alphasRead := flag :: g.alphasRead }
        emit s!"ret = {r.value};"
  for m in List.finRange I.actions.length do
    let sig := I.actions[m]
    functions := functions ++
      methodFn (actionFns.getD m.val "") sig.name (body.actions m) 2 none fun _ => pure ()
  -- Derived resets: each condition a function like a value method's,
  -- without an argument, which fails after an action call, and whether the
  -- reset is asserted, its wire at the polarity's asserted level, a failure
  -- not asserted. They are called with an empty log, as the semantics reads
  -- a condition (`DerivedReset.asserted`).
  for (k, d) in (List.range derived.length).zip derived do
    let counts := maxCalls d.cond
    let calls := leafCalls leaves info fun j => 1 ≤ counts.getD j.val 0
    let gen : GenM Unit := do
      let r ← compile calls id d.cond []
      for j in js do
        let g ← get
        if g.dead then pure ()
        else if g.sure.contains j.val then failNow (.valueMethodWrites (info j).name d.name)
        else if g.called.contains j.val then
          let flag ← alphaFlag j.val (info j).id
          failIf flag (.valueMethodWrites (info j).name d.name)
          modify fun g => { g with alphasRead := flag :: g.alphasRead }
      emit s!"ret = {r.value};"
    let (_, g) := gen.run { depth := 2 }
    let fn := derivedFns.getD k ""
    let level := if d.polarity.assertedLevel then "1" else "0"
    functions := functions ++ [""] ++ comment "  " d.pretty ++
      wrapFunction s!"bool {fn}(uint64_t&{if g.dead then "" else " ret"})"
        (footprint d.cond.actionCalls d.cond.valueCalls) g (finish g) ++
      [s!"  bool {assertedFns.getD k ""}() \{",
       "    uint64_t wire = 0;",
       s!"    return {fn}(wire) && wire == {level};", "  }"]
  -- Clocks, resets, inputs and the report, which holds what the outputs
  -- returned in a `u128` (`value_out`), or if one is wider, in a `wide` of
  -- the widest.
  let widest := (I.values.map (·.ret.width)).foldl max 0
  let valueTy := if isWide widest then s!"value_of<{cty widest}>" else "value_out"
  let enums :=
    ["", "// The design's clocks and resets.",
     s!"enum class clock_id \{{enumerators clockIds}};",
     s!"enum class reset_id \{{enumerators allResetIds}};",
     "", "// The resets asserted in a tick.", "struct resets {"] ++
    (resetIds.zip resetNames).map (fun (id, rs) =>
      let kinds := resetDecls.filter (·.name == rs) |>.map fun d =>
        d.kind.pretty ++ " on " ++ d.clock
      s!"  bool {id} = false;  // {", ".intercalate kinds}") ++
    ["};", "",
     "// The environment's side of a tick: the argument of every output (value",
     "// method) read, and whether every input (action method) is driven, and",
     "// with what.", "struct inputs {"] ++
    ((List.finRange I.values.length).map fun m =>
      s!"  {cty I.values[m].arg.width} {inputArg m.val} = {zeroOf I.values[m].arg.width};") ++
    ((List.finRange I.actions.length).flatMap fun m =>
      [s!"  bool {inputEn m.val} = false;",
       s!"  {cty I.actions[m].arg.width} {inputActArg m.val} = " ++
         s!"{zeroOf I.actions[m].arg.width};"]) ++
    ["};", "",
     "// What a tick did: the rules that fired, those that failed and why, and",
     "// what each output and input of the design returned.", "struct report {",
     "  std::vector<const char*> fired;",
     "  std::vector<std::pair<const char*, const char*>> failed;",
     s!"  std::array<{valueTy}, {I.values.length}> values\{};",
     s!"  std::array<action_out, {I.actions.length}> actions\{};",
     "  // Empties it for the next tick, keeping the vectors' storage.", "  void clear() {",
     "    fired.clear();", "    failed.clear();", "    values = {};", "    actions = {};", "  }",
     "};"]
  -- Externs.
  let externs :=
    ["", "// The externs, to be implemented by overriding these methods. The defaults",
     "// are stubs: a value method returns 0, every method succeeds and changes",
     "// nothing, and the state prints as ().", "struct externs {",
     "  virtual ~externs() = default;"] ++
    infos.toList.flatMap fun i =>
      match i.kind with
      | .extern e J _ =>
        -- Bound to the library's provider, every method calls it, and the
        -- ticks of the instance's clock tick it, those of other clocks not;
        -- else every method is a stub.
        let pn := providerNames J
        let (member, clk) := match i.provider with
          | some (_, member, clk) => (member, clk)
          | none => ("", "")
        -- A method: `virtual ret name(params) {body}`, its parameters and
        -- body `bound` with a provider, `stub` without, each parameter named
        -- only where the body uses it.
        let method (ret name : String) (bound stub : String × String) : String :=
          let (params, body) := if i.provider.isSome then bound else stub
          s!"  virtual {ret} {name}({params}) \{{body}}"
        -- A body that returns what the provider's `f` returns on `args`.
        let forward (f args : String) : String := s!" return {member}.{f}({args}); "
        let provider := match i.provider with
          | some (cls, _, _) =>
            [s!"  // The library's {e} on {clk}, by its provider tuna::ext::{cls}.",
             s!"  ::tuna::ext::{cls} {member}{i.providerInit};"]
          | none => []
        let tick :=
          if clocks.contains clk then
            ("clock_id c", s!" if (c == clock_id::{clockId clk}) {member}.on_tick(); ")
          else ("clock_id", "")
        [s!"  // {i.name}: " ++ oneLine (Module.externLine i.name e J (binding := false))] ++ provider ++
          ((List.finRange J.values.length).map fun m =>
            let (arg, r) := (cty J.values[m].arg.width, cty J.values[m].ret.width)
            method "bool" (i.values.getD m.val "")
              (s!"{arg} arg, {r}& ret", forward (pn.values.getD m.val "") "arg, ret")
              (s!"{arg}, {r}& ret", s!" ret = {zeroOf J.values[m].ret.width}; return true; ")) ++
          ((List.finRange J.actions.length).flatMap fun m =>
            let arg := cty J.actions[m].arg.width
            [method "bool" (i.ready.getD m.val "")
               (s!"{arg} arg", forward (pn.ready.getD m.val "") "arg") (arg, " return true; "),
             method "bool" (i.apply.getD m.val "")
               (s!"{arg} arg", forward (pn.apply.getD m.val "") "arg") (arg, " return true; ")]) ++
          [method "void" i.tick tick ("clock_id", ""),
           method "void" i.reset ("reset_id", s!" {member}.on_reset(); ") ("reset_id", ""),
           method "std::string" i.showFn ("", forward "show" "") ("", " return \"()\"; ")]
      | _ => []
  let externs := externs ++ ["};"]
  -- State.
  let fields := infos.toList.flatMap fun i =>
    match i.kind with
    | .reg r => [s!"  {cty r.ty.width} {i.id} = {litCode r.ty.width r.init.toNat};  // " ++
        oneLine (Reg.pretty i.name r)]
    | .mem m =>
      [s!"  std::array<{sty m.data}, {2 ^ m.addr}> {i.id};  // " ++
        oneLine (Mem.prettyHead i.name m)]
    | .rst rs _ => [s!"  bool {i.id} = false;  // the level of reset {rs}"]
    | _ => []
  -- A memory's initial contents (`Mem.Image.layout`): one value, every
  -- entry, or the most common value and the entries that differ. Each in a
  -- block of its own, the fields as members of `this`, so that no field is
  -- hidden by the locals.
  let inits := infos.toList.flatMap fun i =>
    match i.kind with
    | .mem m =>
      let n := 2 ^ m.addr
      let rows (items : List String) : List String :=
        [",\n".intercalate ((chunks 8 items).map fun row => "        " ++ ", ".intercalate row)]
      match m.image.layout with
      | .fill d => [s!"    this->{i.id}.fill({litCode m.data d});"]
      | .dense entries =>
        ["    {", s!"      static const {sty m.data} init[{n}] = \{"] ++
          rows (entries.toList.map (litCode m.data)) ++
          ["      };", s!"      for (std::size_t k = 0; k < {n}; k++) this->{i.id}[k] = init[k];",
           "    }"]
      | .sparse d exceptions =>
        ["    {",
         s!"      static const struct \{ uint32_t a; {sty m.data} v; } init[" ++
           s!"{exceptions.size}] = \{"] ++
          rows (exceptions.toList.map fun (a, v) => s!"\{{a}, {litCode m.data v}}") ++
          ["      };", s!"      this->{i.id}.fill({litCode m.data d});",
           s!"      for (const auto& e : init) this->{i.id}[e.a] = e.v;", "    }"]
    | _ => []
  let state :=
    ["", "// The state: a field per register, an array per memory and a flag per reset",
     "// level.", "struct state_t {"] ++
      fields ++ (if inits.isEmpty then [] else ["  state_t() {"] ++ inits ++ ["  }"]) ++ ["};"]
  -- Logs.
  let logFields := infos.toList.flatMap fun i =>
    if !i.written then []
    else match i.kind with
      | .reg r => [s!"  struct \{ bool rd1, wr0, wr1; {cty r.ty.width} data0, data1; } {i.id};"]
      | .mem m =>
        [s!"  struct \{ bool rd1, wr0, wr1; {cty m.addr} addr0, addr1; " ++
          s!"{cty m.data} data0, data1; } {i.id};"]
      | .extern _ J _ =>
        let ens := (List.range J.actions.length).map (s!"en{·}")
        let args := (List.finRange J.actions.length).filterMap fun m =>
          if 0 < J.actions[m].arg.width then some s!" {cty J.actions[m].arg.width} arg{m.val};"
          else none
        [s!"  struct \{ bool {", ".intercalate ens};{String.join args} } {i.id};"]
      | .rst _ _ | .childless => []
  let logs :=
    ["", "// A cycle's log, Kôika's: per register and memory, whether it was read",
     "// through port 1 and what was written through each port; per extern, the",
     "// action calls. Only for what some rule or method writes.", "struct log_t {"] ++
      logFields ++ ["};"]
  -- Ticks. The resets a tick of `c` presents to an extern with interface
  -- `J`: its reset ports that are resets of `c`, in port order, each alone
  -- (`Module.commitExtern`, `Denot.resetPorts`).
  let externResets (J : Interface) (c : String) : List String :=
    (J.resets.filter fun r => resetDecls.any fun d => d.name == r.name && d.clock == c).map
      (·.name)
  let usesResets (c : String) : Bool :=
    infos.toList.any fun i => match i.kind with
      | .reg r => r.clock == c && (r.reset.bind resetId?).isSome
      | .extern _ J _ => !(externResets J c).isEmpty
      | .rst rs _ => D.resets.any fun d => d.clock == c && d.name == rs
      | _ => false
  -- The levels a tick of `c` sets (`Design.sampledLevels`, before its
  -- schedule, and `Design.raisedLevels`, after its commit), at every reset
  -- level of each reset declared on `c`, in declaration order.
  let levelsOf (c : String) (stmt : ResetPort → String → String → Option String) :
      List String :=
    D.resets.flatMap fun d =>
      if d.clock != c then []
      else match resetId? d.name with
        | none => []
        | some rid => infos.toList.filterMap fun i => match i.kind with
          | .rst rs _ => if rs == d.name then stmt d rid i.id else none
          | _ => none
  let sampled (c : String) : List String := levelsOf c fun d rid id =>
    match d.kind with
    | .sync => some s!"    state.{id} = rs.{rid};"
    | .async => some s!"    if (!rs.{rid}) state.{id} = false;"
  let raised (c : String) : List String := levelsOf c fun d rid id =>
    match d.kind with
    | .sync => none
    | .async => some s!"    if (rs.{rid}) state.{id} = true;"
  let cycles := clocks.flatMap fun c =>
    let items := body.schedule c
    let usesInputs := items.any fun | .value _ | .action _ => true | _ => false
    let usesReport := items.any fun | .inst _ => false | _ => true
    let schedule := match body.prettySchedule c with
      | some f => comment "  " f
      | none => ["  // (nothing scheduled)"]
    let run := items.flatMap fun
      | .rule i =>
        let name := cstr body.rules[i].name
        [s!"    if ({ruleFns.getD i.val ""}()) \{ if (rep) rep->fired.push_back({name}); }",
         s!"    else if (rep) rep->failed.emplace_back({name}, why);"]
      | .inst j => [s!"    // inst {S[j].1}: a leaf, whose schedule does nothing"]
      | .value m =>
        let w := I.values[m].ret.width
        ["    {", s!"      {cty w} ret = {zeroOf w};",
         s!"      bool ok = {valueFns.getD m.val ""}(in.{inputArg m.val}, ret);",
         s!"      if (rep) rep->values[{m.val}] = {valueTy}\{true, ok, " ++
           s!"{if isWide widest then conv w widest "ret" else "ret"}, ok ? nullptr : why};",
         "    }"]
      | .action m =>
        [s!"    if (in.{inputEn m.val}) \{",
         s!"      bool ok = {actionFns.getD m.val ""}(in.{inputActArg m.val});",
         s!"      if (rep) rep->actions[{m.val}] = action_out\{true, ok, ok ? nullptr : why};",
         "    }"]
    let commit := infos.toList.flatMap fun i =>
      match i.kind with
      | .reg r =>
        if r.clock != c then []
        else
          -- Its reset: a port asserted by the tick, or a derived reset of `c`
          -- as its condition said on the state the tick started in.
          let reset := match r.reset with
            | some x =>
              match resetId? x with
              | some rs => some s!"if (rs.{rs}) state.{i.id} = {litCode r.ty.width r.init.toNat};"
              | none =>
                if derivedOn c x then
                  some s!"if ({derivedLocal x}) state.{i.id} = {litCode r.ty.width r.init.toNat};"
                else none
            | none => none
          let writes :=
            if i.written then
              [s!"if (log.{i.id}.wr1) state.{i.id} = log.{i.id}.data1;",
               s!"else if (log.{i.id}.wr0) state.{i.id} = log.{i.id}.data0;"]
            else []
          match reset, writes with
          | some rl, w :: ws => ["    " ++ rl, "    else " ++ w] ++ ws.map ("    " ++ ·)
          | some rl, [] => ["    " ++ rl]
          | none, ws => ws.map ("    " ++ ·)
      | .mem m =>
        if m.clock != c || !i.written then []
        else
          [s!"    if (log.{i.id}.wr0) state.{i.id}[log.{i.id}.addr0] = log.{i.id}.data0;",
           s!"    if (log.{i.id}.wr1) state.{i.id}[log.{i.id}.addr1] = log.{i.id}.data1;",
           s!"    if (log.{i.id}.wr0 || log.{i.id}.wr1) {shownOf i.id}.clear();"]
      | .extern _ J _ =>
        (if i.written then
          (List.finRange J.actions.length).map fun m =>
            let arg := if 0 < J.actions[m].arg.width then s!"log.{i.id}.arg{m.val}" else "0"
            s!"    if (log.{i.id}.en{m.val}) ext.{i.apply.getD m.val ""}({arg});"
         else []) ++
        [s!"    ext.{i.tick}(clock_id::{clockId c});"] ++
        (J.resets.filterMap fun r =>
          if resetDecls.any fun d => d.name == r.name && d.clock == c then
            (resetId? r.name).map fun rs => s!"    if (rs.{rs}) ext.{i.reset}(reset_id::{rs});"
          else if derivedOn c r.name then
            (derivedId? r.name).map fun rs =>
              s!"    if ({derivedLocal r.name}) ext.{i.reset}(reset_id::{rs});"
          else none)
      | .rst _ _ | .childless => []
    let pre := sampled c
    let post := raised c
    -- The derived resets of `c` that the commit reads, evaluated on the
    -- state the schedule reads, from an empty log, before it runs.
    let onC := derivedNames.filter fun x =>
      derivedOn c x && commit.any (mentions · (derivedLocal x))
    let sample := if onC.isEmpty then []
      else ["    // The derived resets of the clock, on the state the cycle starts in.",
        "    log = log_t{};", "    acc = log_t{};"] ++
        onC.map (fun x =>
          let k := (derived.findIdx? (·.name == x)).getD 0
          s!"    const bool {derivedLocal x} = {assertedFns.getD k ""}();")
    [""] ++ schedule ++
      [s!"  void {cycleFn c}(const inputs&{if usesInputs then " in" else ""}, " ++
        s!"const resets&{if usesResets c then " rs" else ""}, " ++
        s!"report*{if usesReport then " rep" else ""}) \{"] ++
      (if pre.isEmpty then [] else ["    // The levels of the resets of the clock."] ++ pre) ++
      settleCall ++ sample ++
      ["    log = log_t{};", "    acc = log_t{};"] ++ run ++
      (if commit.isEmpty then [] else ["    // The commit."] ++ commit) ++
      (if post.isEmpty then []
       else ["    // The asynchronous resets asserted, from the edge on."] ++ post) ++
      settleCall ++ ["  }"]
  -- Asynchronous resets.
  let asyncs := resetNames.filter D.isAsync
  let asyncReset :=
    if asyncs.isEmpty then []
    else
      ["", "  // An asynchronous reset between ticks: its levels are raised, every",
       "  // register with that reset takes its initial value, and every extern with",
       "  // that reset among its reset ports is reset.",
       "  void async_reset(reset_id r) {"] ++
      asyncs.flatMap (fun rs =>
        let id := (resetId? rs).getD ""
        [s!"    if (r == reset_id::{id}) \{"] ++
          (infos.toList.flatMap fun i => match i.kind with
            | .reg reg =>
              if reg.reset == some rs then
                [s!"      state.{i.id} = {litCode reg.ty.width reg.init.toNat};"]
              else []
            | .extern _ J _ =>
              if J.resets.any (·.name == rs) then [s!"      ext.{i.reset}(r);"] else []
            | .rst r _ => if r == rs then [s!"      state.{i.id} = true;"] else []
            | _ => []) ++ ["    }"])
      ++ settleCall ++ ["  }"]
  -- A pass of a settle (`Design.settle`): every derived reset's condition
  -- evaluated on the state the pass starts in, from an empty log, then the
  -- asynchronous ones asserted applied, to the registers and the externs
  -- they reset, and every level of a port bound to a derived reset set. The
  -- settle makes `Design.settlePasses` of them (`Design.settleAll`).
  let applied : List String := infos.toList.flatMap fun i => match i.kind with
        | .reg reg =>
          match reg.reset with
          | some x =>
            if derivedAsync x then
              [s!"    if ({derivedLocal x}) state.{i.id} = {litCode reg.ty.width reg.init.toNat};"]
            else []
          | none => []
        | .extern _ J _ =>
          J.resets.filterMap fun r =>
            if derivedAsync r.name then
              (derivedId? r.name).map fun rs =>
                s!"    if ({derivedLocal r.name}) ext.{i.reset}(reset_id::{rs});"
            else none
        | .rst r _ =>
          if (derivedDecl? r).isSome then [s!"    state.{i.id} = {derivedLocal r};"] else []
        | _ => []
  -- The derived resets the settle reads, each evaluated once, the first of a
  -- name.
  let evaluated := derivedNames.filter fun x => applied.any (mentions · (derivedLocal x))
  let settle :=
    if !settles then []
    else
      let pass : List String :=
        ["    log = log_t{};", "    acc = log_t{};"] ++
        evaluated.map (fun x =>
          let k := (derived.findIdx? (·.name == x)).getD 0
          s!"    const bool {derivedLocal x} = {assertedFns.getD k ""}();") ++
        ["    log = log_t{};", "    acc = log_t{};"] ++ applied
      ["", "  // A settle (`Design.settleAll`), one pass more than the design has",
       "  // asynchronous derived resets, so that a cascade of them settles: each",
       "  // pass the derived resets' conditions on the state as it is, then the",
       "  // asynchronous ones asserted, and the levels bound to derived resets.",
       s!"  void {settleFn}() \{",
       s!"    for (int {passLocal} = 0; {passLocal} < {D.settlePasses}; {passLocal}++) \{"] ++
      pass.map ("  " ++ ·) ++ ["    }", "  }"]
  -- Printing.
  let printState :=
    ["", "  // The state as the trace prints it: a line per register, memory and extern.",
     "  void print_state() {"] ++
    infos.toList.filterMap (fun i =>
      let line (shown : String) : String :=
        s!"    std::printf(\"  %s = %s\\n\", {cstr i.name}, {shown}.c_str());"
      match i.kind with
      | .reg r => some (line s!"hex(state.{i.id}, {r.ty.width})")
      | .mem m => some (line s!"{shownOf i.id}.of(state.{i.id}, {m.data})")
      | .extern _ _ _ => some (line s!"ext.{i.showFn}()")
      | .rst _ _ | .childless => none) ++ ["  }"] ++
    (if memIds.isEmpty then []
     else ["", "  // What it prints of each memory, kept until a commit writes the memory."] ++
       shownIds.map (s!"  shown_entries {·};"))
  -- Events of a run: the stimulus's inputs, outputs and resets by position
  -- (`describe`) into `inputs` and `resets`, and the tick of a clock by
  -- position.
  -- A stimulus's value (`bits`) in the type of `w` bits.
  let fromStim (w : Nat) (v : String) : String :=
    if cty w = "u128" then v else s!"({cty w}){v}"
  let tickPart :=
    if clocks.isEmpty then []
    else
      ["    inputs in;"] ++
      ((List.finRange I.values.length).map fun m =>
        s!"    in.{inputArg m.val} = {fromStim I.values[m].arg.width s!"e.out_args[{m.val}]"};") ++
      ((List.finRange I.actions.length).flatMap fun m =>
        [s!"    in.{inputEn m.val} = e.driven[{m.val}];",
         s!"    in.{inputActArg m.val} = " ++
           s!"{fromStim I.actions[m].arg.width s!"e.in_args[{m.val}]"};"]) ++
      ["    resets rs;"] ++
      ((List.range resetIds.length).zip resetIds |>.map fun (k, id) =>
        s!"    rs.{id} = e.asserted[{k}];") ++
      ((List.range clocks.length).zip clocks |>.map fun (k, c) =>
        s!"    {if k = 0 then "if" else "else if"} (e.index == {k}) {cycleFn c}(in, rs, rep);")
  let event :=
    ["", "  // An event of a run (`stim_event`): a tick of a clock, with the inputs it",
     "  // drives, the arguments of the outputs and the resets it asserts, or an",
     "  // asynchronous reset.",
     s!"  void event(const stim_event& e, report*{if clocks.isEmpty then "" else " rep"}) \{",
     "    if (e.async) {"] ++
      (if asyncs.isEmpty then [] else ["      async_reset(static_cast<reset_id>(e.index));"]) ++
      ["      return;", "    }"] ++ tickPart ++ ["  }"]
  let model :=
    ["", "// The model: the state, the cycle's logs, and a function per rule, per",
     "// method of the design's interface and per clock.", "struct model {",
     "  explicit model(externs& e) : ext(e) {}", "  state_t state;",
     "  log_t log;  // what the rules that fired so far in the cycle did (Kôika's L)",
     "  log_t acc;  // that, and what the current rule did so far (L ++ ℓ)",
     "  externs& ext;", "  const char* why = nullptr;  // why the last rule or method failed",
     "  bool fail(const char* w) {", "    why = w;", "    return false;", "  }"] ++
      functions.toList ++ cycles ++ asyncReset ++ settle ++ event ++ printState ++ ["};"]
  let printTick :=
    ["", "// A tick's line of the trace.",
     "inline void print_tick(unsigned long k, const char* clk, const std::string& args,",
     "                       const report& r) {",
     "  std::printf(\"tick %lu %s%s: fired\", k, clk, args.c_str());",
     "  for (const char* f : r.fired) std::printf(\" %s\", f);",
     "  if (!r.failed.empty()) {", "    std::printf(\"; failed\");",
     "    for (const auto& f : r.failed) std::printf(\" %s (%s)\", f.first, f.second);", "  }"] ++
    ((List.finRange I.values.length).flatMap fun m =>
      let sig := I.values[m]
      let shown := if sig.ret.width = 0 then "\"tt\""
        else s!"hex(r.values[{m.val}].ret, {sig.ret.width}).c_str()"
      [s!"  if (r.values[{m.val}].called) \{",
       s!"    if (r.values[{m.val}].ok) std::printf(\"; %s = %s\", {cstr sig.name}, {shown});",
       s!"    else std::printf(\"; %s failed: %s\", {cstr sig.name}, r.values[{m.val}].why);",
       "  }"]) ++
    ((List.finRange I.actions.length).flatMap fun m =>
      let sig := I.actions[m]
      [s!"  if (r.actions[{m.val}].called) \{",
       s!"    if (r.actions[{m.val}].ok) std::printf(\"; %s ok\", {cstr sig.name});",
       s!"    else std::printf(\"; %s failed: %s\", {cstr sig.name}, r.actions[{m.val}].why);",
       "  }"]) ++
    ["  std::printf(\"\\n\");", "}"]
  let runFn :=
    ["", "// The program: the run its arguments say, `[cycles] [--stimulus file]`",
     "// (`read_args`), printed as the plain trace of `tuna run --plain`: a tick's",
     "// line numbered among the ticks of its clock, an asynchronous reset's",
     "// `async <reset>`, each followed by the state.",
     "inline int run(int argc, char** argv, externs& ext) {",
     "  const design_desc d = describe();", "  run_events events;",
     "  if (int status = read_args(argc, argv, d, events)) return status;",
     "  std::unique_ptr<model> m(new model(ext));"] ++
    (if settles then [s!"  m->{settleFn}();  // the state a run starts in"] else []) ++
    ["  std::printf(\"initial\\n\");",
     "  m->print_state();", "  std::vector<unsigned long> ticks(d.clocks.size(), 0);",
     "  report rep;", "  for (const stim_event& e : events) {", "    rep.clear();",
     "    m->event(e, &rep);",
     "    if (e.async) std::printf(\"async %s\\n\", d.resets[e.index].name);",
     "    else print_tick(++ticks[e.index], d.clocks[e.index], bracket(d, e), rep);",
     "    m->print_state();", "  }", "  return 0;", "}"]
  return .ok (joinLines (enums ++ externs ++ state ++ logs ++ model ++ printTick ++
    describeCode D ++ runFn))

/-- The design's part of its model (`designCode`), with the externs of
`lib` bound to their providers, if its top module is flat; otherwise why
not. -/
def designPart (D : Design) (lib : List Externs.Extern := Externs.all) : Except String String :=
  match D.toFlat? with
  | none => .error Design.notFlatMessage
  | some F => designCode D lib F.body F.leaves

/-- The headers the model includes for the providers of the externs of
`D` that `lib` has: the library's (`Externs.cppHeader`) if it has one. -/
def providerHeaders (D : Design) (lib : List Externs.Extern) : List String :=
  if D.externs.any fun (_, e, I, _) => (Externs.findIn lib e I).isSome then [Externs.cppHeader]
  else []

/-- The design as one C++17 translation unit (see the module's
documentation), with every instance of an extern of `lib` (by default the
library, `Externs.all`), on whatever clock, bound to its provider, if its
top module is flat
and it uses nothing that is not supported; otherwise why not. -/
def program (D : Design) (lib : List Externs.Extern := Externs.all) : Except String String :=
  match designPart D lib with
  | .error e => .error e
  | .ok code =>
    let includes := match providerHeaders D lib with
      | [] => []
      | hs => ["// The providers of the library's externs that the design uses."] ++
          hs.map (fun h => s!"#include \"{h}\"") ++ [""]
    .ok (joinLines
        ([s!"// The design {D.name}, compiled by Tuna to a C++ model of its cycle semantics",
          "// in the style of Cuttlesim (Pit-Claudel et al., ASPLOS 2021). Not verified.",
          "// `<program> [cycles] [--stimulus file]` prints the plain trace of `tuna run",
          "// --plain`.", ""] ++ includes) ++
      prelude ++ code ++ "\n}  // namespace tuna\n\n" ++
      joinLines ["#ifndef TUNA_NO_MAIN", "int main(int argc, char** argv) {",
        "  tuna::externs ext;", "  return tuna::run(argc, argv, ext);", "}", "#endif"])

end Tuna.Cpp

/-- The design as a C++ simulator (`Tuna.Cpp.program`), its instances of
the library's externs bound to their providers, or why it cannot be
compiled to one. -/
def Tuna.Design.toCpp (D : Tuna.Design) : Except String String :=
  Tuna.Cpp.program D Tuna.Externs.all
