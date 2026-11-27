# Hints and warnings

PasTree can report the hints (`H2xxx`) and warnings (`W1xxx`) `dcc` reports,
under the settings the project gives the compiler. The language-side rules
are spec 1.3.6; this file is what the library does with them and how a
checker plugs in. The first target is parity with dcc 37.0.

**Status: the machinery and the first messages.** Reported today: the three
warnings PasTree already emitted (`W1011`, `W1074` with its `W1025` twin,
`W1078`), `{$MESSAGE}`, and the hint-directive warnings `W1000`-`W1007`
(below). The other messages are added by later stages, each through the one
helper below.

## The option

Off by default. `TPasSemaProject.ReportOptions` is a set of `roHints` and
`roWarnings` (`TPasAsyncSession.SetReportOptions`; CLI `-hints`, `-warnings`),
set before analyzing.

- **Both off**: the diagnostics are what they were before the option existed,
  byte for byte, and nothing is computed for it. `W1011`, `W1074` and `W1078`
  are emitted unconditionally, as they always were - no directive and no
  project setting silences them in this mode.
- **`roWarnings`**: warnings are reported as dcc would report them: silenced
  where the settings switch them off, and as an **error** where the settings
  say so - `E1000 Symbol 'Old' is deprecated`, dcc's own wording, with
  `TSemaDiag.Severity = svError`. The three old warnings now answer to the
  settings like any other. `{$MESSAGE WARN 'x'}` is `W1054`.
- **`roHints`**: hints are reported, `TSemaDiag.Severity = svHint`.
  `{$MESSAGE 'x'}` and `{$MESSAGE HINT 'x'}` are `H1054`.
- With either on, `{$MESSAGE ERROR 'x'}` is `E1054` and `{$MESSAGE FATAL
  'x'}` `F1054`.

## What is honoured

The settings stack in dcc's order; each layer overrides the one before it
from where it applies.

1. **dcc's defaults** - hints and warnings on, twelve identifiers off
   (`UNSAFE_CODE` and its kin, the explicit string casts, the implicit
   integer and floating conversions, the pointer-width casts). `PasWarnDefaults`.
2. **The project** - a `.dproj`'s `DCC_Hints`, `DCC_Warnings` and one
   `DCC_<ID>` per identifier (`true` / `false` / `error`), resolved through
   the same PropertyGroup chain as `DCC_Define`. `TPasDProj.WarnSwitches`
   holds them as the switches MSBuild's DCC task passes (`-H-`, `-W^`,
   `-W-SYMBOL_PLATFORM`), and `PasStartOptState(D.Switches + D.WarnSwitches)`
   turns them into the start state a host hands to
   `TPasSemaProject.SwitchStart`. The same call takes dcc's command-line
   forms directly.
3. **The source** - `{$HINTS ON|OFF}`, `{$WARNINGS ON|OFF|ERROR}`,
   `{$WARN <id> ON|OFF|ERROR|DEFAULT}`, by position: a directive holds from
   where it is written to the end of the unit, an include's in its includer
   after it, a dead branch's not at all, a program's not in the units it
   uses. `{$PUSHOPT}` / `{$POPOPT}` save and restore the lot. `DEFAULT` goes
   back to the project's state.

Two levels, as in dcc: `{$WARNINGS OFF}` silences a warning its own
`{$WARN X ON}` names, and `{$WARNINGS ERROR}` raises every warning not
switched off.

## One table

`PasTree.Warnings` holds the single identifier table, `PAS_WARN_IDS`: message
number, `{$WARN}` identifier, `DCC_` property, default state - 88 rows, dcc
37.0's own, in the compiler's order (an identifier's index is its number less
1000). A hint has no identifier and answers to the hints state alone.

## For a checker

A checker never tests a setting itself. It finds its candidate and reports it
through the emit helper, naming the token whose state decides:

```pascal
// W1000 for the name at ANameTok: dcc reads the state at the token AFTER it.
EmitWarnAtToken(LM, LNode, ANameTok, ANameTok + 1, 'W1000',
  Format('W1000 Symbol ''%s'' is deprecated', [LName]));
```

- `TPasSemaProject.EmitWarnAt(AModel, ANode, AStateTok, ACode, AMsg)` and
  `EmitWarnAtToken(AModel, ANode, ATok, AStateTok, ACode, AMsg)` - emit
  nothing and return False when the host did not ask for the kind or the
  settings at `AStateTok` switch the message off; emit it as an error where
  they raise it.
- `TPasSemaModel.ReportsAt(AVisIndex, ACode, out ASeverity)` - the query
  itself, for a checker that needs the verdict before it builds its message.
  A binary search over the unit's directive journal, and no search at all in
  a unit with no such directive.
- A checker whose candidates are costly to find tests
  `roWarnings in ReportOptions` (or `roHints`) first and skips the search.

**Which token** is the message's own rule, and dcc's is not the line the
message names (spec 1.3.6's table): the token after the name for the
deprecated / platform warnings, the token after the right operand for the
signed / unsigned ones, the token after a routine's final `end` for
everything the flow analysis reports (`H2164`, `H2077`, `W1035`, `W1036`).

Underneath, `TPasPreprocessed` carries the journal (`WarnStart`, `WarnRefs`,
`Messages`) with `WarnAt`, `MessageAt` and their by-row-count twins for a
message that stands at a directive rather than at a token.

## The gate

`PasTreeDiffHarness <root.dpr> -dcc:<log>` compares the H / W rows of a full
analysis with the ones dcc printed for the same sources (`<log>` is dcc's
saved output, in dcc's or msbuild's form), by file, line and code, a warning
raised to an error marked as such. `-codes:W1000,H2164` narrows both sides
to the messages a stage has implemented; `-dccmsg` compares the text too.
`-hints` / `-warnings` also run the harness's incremental comparison with the
option on.

## Hint directives: W1000 - W1007

A use of a symbol declared `deprecated`, `library`, `platform` or
`experimental` (W1000-W1003) and a `uses` entry naming a unit whose heading
carries one (W1004-W1007). The rules are spec 2.5.2 and 1.2.1, each a dcc64
37.0 probe; `tests/HintDirectiveSmoke` holds the probes with dcc's own rows
(`tests/fixtures/hintdir/probes.txt`).

- **Kept only when asked for.** A model built under `roWarnings` reads the
  directives once (`TPasSemaModel.StampHintFlags`): four symbol flags
  (`sfHintDeprecated` .. `sfHintExperimental`, `SemaHintFlags`), the
  text of a `deprecated '...'` (`HintTexts`), the unit heading's
  (`UnitHints`, `UnitHintName`), and `sfVirtual`. The flag set is still
  four bytes; with the option off no symbol carries one and nothing is read.
  A class's, interface's, object's and helper's members take the type's
  flags, as in dcc.
- **One pass, last.** `TPasSemaProject.CheckHintUses` runs after the
  cross-type pass (the `hintuse` stage, absent with warnings off; the module
  path runs it over the redone set): every binding in `RefMap` /
  `ExtRefMap` whose target carries a flag is a candidate, then 2.5.2's
  rules decide - the declaration's own name, the order rule inside the
  declaring unit, a type named through its unit, the place that silences its
  own kind, the overload a call chose. It also reports the uses no name
  stands for: an `override` of a marked method, a bare `inherited`, the
  second message of a dispatched call and of a property's virtual accessor
  at the routine's `end`, a class's method bound to an interface's.
- **Libraries.** A light unit is read for its interface, where the
  directives are, so a project unit's uses of library symbols are reported
  in light mode as in full; nothing is reported INSIDE a light unit or a
  `.dcu` (dcc compiles neither). The `.dcu` / `.dcp` printer writes the
  directives it finds - of symbols, of a type (`end deprecated 'x';`), of
  the unit heading - so a unit known only as a `.dcu` reports the same.
- **Incremental.** A directive added or removed is an interface change of
  the symbol (its flags are compared); a class's reaches its members; a unit
  heading's takes the full reach, every `uses` entry being its use. The
  harness scenario `hintdir` (`PasTreeDiffHarness -scenario:hintdir -module
  -warnings`) is the gate.
- **Cost** (frozen client, 3,750 units): the pass is ~100 ms of a 2.7 s
  multi-threaded full analysis and ~20 ms of a 1.3 s light one; ~30 KB held.
  With the option off: nothing beyond 130 bytes of empty fields per model.

Where PasTree is narrower than dcc for these messages: `docs/coverage.md`,
2.5.2.

## Not done

- `E1030` for a hints / warnings directive dcc rejects (an unknown
  identifier, a missing state word): such a directive changes nothing, as in
  dcc, but is not reported.
- `W1079` (a `{$PUSHOPT}` still open at the end of the unit).
- dcc stops reporting the routine-end messages after a unit's first error;
  nothing models that yet, and no such message is implemented yet.
