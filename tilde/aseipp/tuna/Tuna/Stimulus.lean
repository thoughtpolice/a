-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Force
public import Tuna.Concrete.Parse

/-!
# Stimuli

A stimulus is what the environment does to a design in a run of the cycle
semantics, written down: a list of `Design.CycleEvent`s in design terms,
read from a plain text file, which `tuna run --stimulus` and the
generated C++ simulator (`Tuna.Cpp`, `--stimulus`) both read and run, so
that their plain traces stay identical with inputs driven and resets
asserted. One event per line:

```
# A word that starts with `#` starts a comment, to the end of the line.
tick clk put=0x05#8 halfv=3 rst   # drive put with 0x05#8, read halfv with 3, assert rst
tick clk                          # a tick of clk with no inputs and no resets
async rstB                        # the asynchronous reset rstB, between ticks
```

- **Words.** A line is split into words at spaces, tabs and carriage
  returns; a word that starts with `#` starts a comment, to the end of the
  line (so `0x05#8` is a value and `#8` a comment). Empty lines are
  allowed. Line numbers count from 1.
- **`tick c item…`** is a tick of the clock `c` (`CycleEvent.tick`). Each
  item is `m=v`, which drives the input (action method) `m` of the top
  module with `v`, or reads the output (value method) `m` with the
  argument `v` (an input first, if a name is both), or a bare `r`, which
  asserts the reset `r`. An output not listed is read with argument 0 and
  an input not listed is not driven, as in `TickEnv.silent`; a reset not
  listed is not asserted. A method or reset may be listed once per line,
  and only on a tick of its own clock (anything else would do nothing).
- **`async r`** is the asynchronous reset `r` (`Design.asyncReset`), which
  must be declared asynchronous.
- **Values** are the IR's literals (`Tuna.Parse`): decimal, `0x`
  hexadecimal or `0b` binary digits, optionally `#w`, or `tt` (`0#0`). A
  value with a width (`0x05#8`; a binary one has as many bits as digits,
  as in the IR) must have the method's argument width, and every value must
  fit in it; one without takes it.

`parse` reports the first error with its line (`Error`), with the same
words as the C++ reader. `fit` makes a stimulus a run of `n` cycles:
its longest prefix in which no clock ticks more than `n` times, then
ticks with no inputs or resets until every declared clock has ticked `n`
times, in the order of their numbers and, for one number, in the order the
design declares the clocks; `cycles D n`, `fit` of the empty stimulus, is
`n` cycles of every clock in declaration order, what `tuna run` does
without a stimulus.

`run` runs events for a trace, numbering each tick among the ticks of its
clock (so `n` cycles number their ticks as cycles), and `args` is what the
traces show of a tick's environment: `[put=0x05#8 halfv=0x03#8 rst]`, the
inputs driven, the outputs read with an argument other than 0 and the
resets asserted, each in declaration order, left out when there are none.
-/

@[expose] public section

namespace Tuna.Stimulus

open Design (CycleEvent)

/-- What is wrong with a stimulus, and on which line. -/
structure Error where
  line : Nat
  msg : String
  deriving Inhabited, DecidableEq, Repr

/-- `line: message`, as a compiler prints it after a file name. -/
def Error.toString (e : Error) : String := s!"{e.line}: {e.msg}"

/-! ## Words and values -/

/-- The words of a line: the runs of characters other than whitespace
(`Char.isWhitespace`: spaces, tabs and carriage returns, since a line has
no newline), up to the first that starts with `#`, which starts a
comment. -/
def words (line : String) : List String :=
  ((line.split Char.isWhitespace).toList.filterMap fun w =>
    if w.isEmpty then none else some w.copy).takeWhile fun w => !w.startsWith "#"

/-- The value a stimulus writes, an IR literal (`Parse.numberAt`): `tt`,
or decimal, `0x` hexadecimal or `0b` binary digits, then optionally `#`
and a decimal width, and nothing after it. Its value and its width, if it
has one: the one after `#`, else a binary literal's count of digits.
`none` if it is not one. -/
def parseValue (text : String) : Option (Nat × Option Nat) :=
  if text == "tt" then some (0, some 0)
  else
    let cs := text.toList.toArray
    match Parse.numberAt cs 0 with
    | .ok n => if n.stop == cs.size then some (n.value, n.width <|> n.binDigits) else none
    | .error _ => none

/-! ## Lines -/

/-- What the items of a tick line said so far: the inputs driven and the
outputs read, as (method position, value), and the resets asserted. -/
structure Items where
  inputs : List (Nat × Nat) := []
  outputs : List (Nat × Nat) := []
  resets : List String := []

/-- The environment of a tick whose items are `st`: the outputs read with
the values given, else 0, and the inputs given driven. -/
def Items.env {I : Interface} (st : Items) : TickEnv I where
  values m := BitVec.ofNat _ ((st.outputs.lookup m.val).getD 0)
  actions m := (st.inputs.lookup m.val).map (BitVec.ofNat _)

/-- The first declaration of the reset `rs`. -/
def resetDecl? (D : Design) (rs : String) : Option ResetPort := D.resets.find? (·.name == rs)

/-- A method an item names: whether it is an input, its position, its
argument's width and its clock. -/
structure MethodRef where
  input : Bool
  index : Nat
  width : Nat
  clock : String

/-- The method of the design called `name`: an input first, else an
output. -/
def findMethod (D : Design) (name : String) : Option MethodRef :=
  match D.iface.actions.findFinIdx? (·.name == name) with
  | some m => some ⟨true, m.val, D.iface.actions[m].arg.width, D.iface.actions[m].clock⟩
  | none =>
    (D.iface.values.findFinIdx? (·.name == name)).map fun m =>
      ⟨false, m.val, D.iface.values[m].arg.width, D.iface.values[m].clock⟩

/-- Whether the design has an input or an output called `name`. -/
def isMethod (D : Design) (name : String) : Bool := (findMethod D name).isSome

/-- The item `w` of a tick of clock `c`, after the items `st`: a reset, or
`m=v` for a method. The checks, in this order, are the C++ reader's. -/
def parseItem (D : Design) (c : String) (st : Items) (w : String) : Except String Items :=
  let (nameCs, rest) := w.toList.span (· != '=')
  let name := String.ofList nameCs
  match rest with
  | [] =>
    match resetDecl? D name with
    | none =>
      if isMethod D name then .error s!"{name} needs a value, {name}=v"
      else .error s!"no reset named {name}"
    | some d =>
      if st.resets.contains name then .error s!"{name} given twice"
      else if d.clock != c then .error s!"{name} is on clock {d.clock}, not {c}"
      else .ok { st with resets := st.resets ++ [name] }
  | _ :: textCs =>
    let text := String.ofList textCs
    if name.isEmpty then .error s!"expected a name before = in {w}"
    else
      match findMethod D name with
      | none =>
        if (resetDecl? D name).isSome then .error s!"{name} is a reset, asserted without a value"
        else .error s!"no input or output named {name}"
      | some m =>
        if (if m.input then st.inputs else st.outputs).any (·.1 == m.index) then
          .error s!"{name} given twice"
        else if m.clock != c then .error s!"{name} is on clock {m.clock}, not {c}"
        else if text.isEmpty then .error s!"expected a value after {name}="
        else
          match parseValue text with
          | none => .error s!"{text} is not a value"
          | some (v, w?) =>
            if w?.any (· != m.width) then .error s!"{name} takes bits {m.width}, not {text}"
            else if 2 ^ m.width ≤ v then .error s!"{text} does not fit in {m.width} bits"
            else if m.input then .ok { st with inputs := st.inputs ++ [(m.index, v)] }
            else .ok { st with outputs := st.outputs ++ [(m.index, v)] }

/-- Why `c` is not a clock of the design. -/
def noClock (D : Design) (c : String) : String :=
  match D.clocks.eraseDups with
  | [] => s!"no clock named {c}; the design has no clocks"
  | cs => s!"no clock named {c}; the clocks are {", ".intercalate cs}"

/-- The event of a line with the words `ws`, which are not none, or what is
wrong with it. -/
def parseLine (D : Design) : List String → Except String (CycleEvent D)
  | ["async", rs] =>
    match resetDecl? D rs with
    | none => .error s!"no reset named {rs}"
    | some d =>
      if D.isAsync rs then .ok (.asyncReset rs)
      else .error s!"{rs} is synchronous; assert it on a tick of {d.clock}"
  | "async" :: _ => .error "async takes one reset"
  | ["tick"] => .error "expected a clock after tick"
  | "tick" :: c :: items =>
    if !D.clocks.contains c then .error (noClock D c)
    else do
      let st ← items.foldlM (parseItem D c) {}
      return .tick c st.env fun rs => st.resets.contains rs
  | w :: _ => .error s!"expected tick or async, found {w}"
  | [] => .error "an empty line"

/-- The events of the lines `ls`, the first numbered `k`, after `acc`. -/
def parseLines (D : Design) (acc : Array (CycleEvent D)) :
    Nat → List String → Except Error (List (CycleEvent D))
  | _, [] => .ok acc.toList
  | k, l :: ls =>
    match words l with
    | [] => parseLines D acc (k + 1) ls
    | ws =>
      match parseLine D ws with
      | .error msg => .error ⟨k, msg⟩
      | .ok ev => parseLines D (acc.push ev) (k + 1) ls

/-- The events of a stimulus for the design `D`, or its first error. -/
def parse (D : Design) (text : String) : Except Error (List (CycleEvent D)) :=
  parseLines D #[] 1 (text.splitOn "\n")

/-! ## Runs of `n` cycles -/

/-- How many ticks of `c` the counts `counts` record. -/
def countOf (counts : List (String × Nat)) (c : String) : Nat := (counts.lookup c).getD 0

/-- The counts with one more tick of `c`, and that tick's number. -/
def bump (counts : List (String × Nat)) (c : String) : Nat × List (String × Nat) :=
  let k := countOf counts c + 1
  (k, (c, k) :: counts.filter (·.1 != c))

/-- The longest prefix of `evs` in which no clock ticks more than `n`
times, the ticks before it counted in `counts`, and the counts after it. -/
def upTo {D : Design} (n : Nat) (acc : Array (CycleEvent D)) (counts : List (String × Nat)) :
    List (CycleEvent D) → List (CycleEvent D) × List (String × Nat)
  | [] => (acc.toList, counts)
  | .tick c env rs :: es =>
    if n ≤ countOf counts c then (acc.toList, counts)
    else upTo n (acc.push (.tick c env rs)) (bump counts c).2 es
  | .asyncReset rs :: es => upTo n (acc.push (.asyncReset rs)) counts es

/-- The events of `evs` as a run of `n` cycles: its longest prefix in which
no clock ticks more than `n` times, then ticks with no inputs or resets
that bring every declared clock to `n` ticks, in the order of their
numbers and, for one number, in the order the design declares the clocks. -/
def fit (D : Design) (n : Nat) (evs : List (CycleEvent D)) : List (CycleEvent D) :=
  let (pre, counts) := upTo n #[] [] evs
  pre ++ (List.range n).flatMap fun i =>
    (D.clocks.eraseDups.filter fun c => countOf counts c ≤ i).map (CycleEvent.silent ·)

/-- `n` cycles, each a tick of every clock in the order the design declares
them, with no inputs driven and no resets asserted: `tuna run` without a
stimulus. -/
def cycles (D : Design) (n : Nat) : List (CycleEvent D) := fit D n []

/-! ## Running for a trace -/

/-- What a trace shows of a tick's environment: ` [put=0x05#8 halfv=0x03#8
rst]`, the inputs driven, the outputs read with an argument other than 0
and the resets asserted, each in declaration order, or nothing if there
are none. -/
def args (D : Design) (env : TickEnv D.iface) (resets : String → Bool) : String :=
  let ws :=
    (List.finRange D.iface.actions.length).filterMap (fun m =>
      (env.actions m).map fun v => s!"{D.iface.actions[m].name}={showBits v}") ++
    (List.finRange D.iface.values.length).filterMap (fun m =>
      if env.values m = 0 then none
      else some s!"{D.iface.values[m].name}={showBits (env.values m)}") ++
    (D.resets.map (·.name)).eraseDups.filter resets
  if ws.isEmpty then "" else " [" ++ " ".intercalate ws ++ "]"

/-- An event as a stimulus line would write it, in the traces' words:
`tick clk [put=0x05#8 rst]`, `async rstB`. -/
def describe {D : Design} : CycleEvent D → String
  | .tick c env resets => s!"tick {c}{args D env resets}"
  | .asyncReset rs => s!"async {rs}"

/-- An event of a run, as a trace prints it: a tick with its number among
the ticks of its clock, its clock, `args` and its result, or an
asynchronous reset; and the state after it. -/
inductive Step (O : Oracle) (D : Design) where
  | tick (k : Nat) (c : String) (args : String) (r : TickResult D) (s : D.State O)
  | async (rs : String) (s : D.State O)

/-- The state after a step. -/
def Step.state {O : Oracle} {D : Design} : Step O D → D.State O
  | .tick _ _ _ _ s => s
  | .async _ s => s

/-- Runs `evs` in order from the state a simulation starts in
(`Design.start`, the initial state settled), as `Design.runCycles` does:
the step of every event. Every state is forced
(`Module.force`), the contents of the memories whose addresses have at
most `mems` bits included, so that the events after it, and a trace that
lists or digests every entry, read it as lookups. -/
def run (mode : Mode) (O : Oracle) (D : Design) (evs : List (CycleEvent D))
    (mems : Nat := Module.tickMems) : List (Step O D) :=
  let (_, _, steps) := evs.foldl
    (fun (acc : D.State O × List (String × Nat) × Array (Step O D)) ev =>
      let (s, counts, steps) := acc
      match ev with
      | .tick c env resets =>
        let (k, counts) := bump counts c
        match D.tick mode O c env s resets with
        | (s', r) =>
          let s' := D.top.force O mems s'
          (s', counts, steps.push (.tick k c (args D env resets) r s'))
      | .asyncReset rs =>
        let s' := D.top.force O mems (D.asyncReset O rs s)
        (s', counts, steps.push (.async rs s')))
    (D.top.force O mems (D.start O), [], #[])
  steps.toList

end Tuna.Stimulus
