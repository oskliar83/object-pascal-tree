# Hints and warnings

PasTree can report the hints (`H2xxx`) and warnings (`W1xxx`) `dcc` reports,
under the settings the project gives the compiler. The language-side rules
are spec 1.3.6; this file is what the library does with them and how a
checker plugs in. The first target is parity with dcc 37.0.

**Status: the machinery and the first messages.** Reported today: the three
warnings PasTree already emitted (`W1011`, `W1074` with its `W1025` twin,
`W1078`), `{$MESSAGE}`, the hint-directive warnings `W1000`-`W1007` and the
declaration messages `W1009`, `W1010`, `W1020`, `W1029`, `W1055`, `H2269`,
`H2365`, `H2509` (both below). The other messages are added by later stages,
each through the one helper below.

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

## Declarations: W1009, W1010, W1020, W1029, W1055, H2269, H2365, H2509

What a class's declaration, or the construction of one, is told about its
ancestors. Each rule is a dcc64 37.0 probe written into the spec section that
governs the construct; `tests/DeclWarnSmoke` holds the probes with dcc's own
rows (`tests/fixtures/declwarn/probes.txt`).

| Message | What | Spec |
|---|---|---|
| `W1010` | a method with neither `reintroduce` nor `override` whose name finds a virtual method in the ancestors | 12.2.3 |
| `W1009` | a property declared with a type whose name finds an inherited member that is not a property | 13.1.1 |
| `W1055` | a `published` section in a class with no `{$M+}` and no ancestor with RTTI | 13.2.1 |
| `W1020` | a constructor called through a class's name while a name of an abstract method still finds one | 12.2.4 |
| `W1029` | two constructors of one type with one parameter list, a second destructor - Win64, a unit's interface | 11.3.1 |
| `H2365` | an `override` spelled in another letter case than the method introducing its slot | 12.2.1 |
| `H2269` | an `override` in a lower visibility level than the method overridden - a unit's interface | 12.2.1 |
| `H2509` | a type parameter of a generic method or nested generic type named like a container's | 16.2.1 |

- **One pass, with the hint directives.** `TPasSemaProject.CheckDeclWarnings`
  runs in the same `hintuse` stage as `CheckHintUses` (the stage now exists
  with hints OR warnings on, and is still absent with both off): one walk
  over the model's class, interface and object bodies and its generic
  parameter lists, and one over its constructor bindings for W1020.
- **The lookup is the language's.** W1010 and W1009 ask
  `FindVisibleMemberX` from the ancestor - nearest class first, a helper in
  scope before the class, a member the class cannot see passed over - which
  is dcc's own question: a helper for the ancestor declaring the name
  silences W1010, and a private virtual method of another unit's ancestor is
  not hidden. W1020 asks `FindMemberX` from the class constructed, with no
  visibility, per abstract method of every ancestor: the NAME's lookup, not
  the method's slot. W1010 against an overloaded ancestor matches by
  parameter types (`SameParamTypesX`), an `override` counting as overloaded
  when the method it overrides is.
- **The class's `{$M}` flag** (`ClassMFlag`) is one token's state - the first
  after the word `class`, the second when that is an identifier - and a
  forward declaration's own; `ClassTypeInfoX` now answers "has RTTI" with
  it, and counts an ancestor that took a `published` section without the
  flag. The same answer decides the default visibility for `E2217` with the
  option off, so that check moved with it (a class under such an ancestor).
- **Names** are dcc's, and three forms of them: W1010 and H2269's base class
  (`WarnTypeName`: `TG<Integer>`, `UnitB.TG<UnitB.TRec>`), W1020
  (`DccTypeName`, E2362's `{Unit}TG<System.Integer>`), W1055 and the hints'
  own class (`DeclTypeNameOf`: ``TG`1``, `TG<T>`).
- **Positions.** Every row goes through `EmitWarnAtToken` with the token
  spec 1.3.6's table names: W1010, H2365 and H2269 read the state at the
  first token after the method's binding directives, W1009 at the `:`
  before the property's type, W1055 after the word `published`, W1020 at
  the token after the call (where the row stands too), H2509 at the type
  parameter. W1029 alone has no token: dcc reports it once the unit is
  complete, on the line after the file's last, with the state of the final
  `end.` - the diagnostic carries that line and the constructor's node.
- **Libraries.** Nothing is reported inside a light unit or a `.dcu`; a
  project class over a library ancestor is judged from the library's
  interface, which a light unit and a `.dcu`'s printed text both have (the
  `{$M}` flag of a `.dcu`'s class excepted - `docs/coverage.md`).
- **Incremental.** A descendant is told about an ancestor's member it never
  names, and holds a pair to the ancestor TYPE alone. With hints or
  warnings on, `DiffInterface` therefore counts a changed, added or removed
  member as a change of its type, and a class's `{$M}` flag with it; with
  both off the selection is what it was. The harness scenario `declwarn`
  (`PasTreeDiffHarness -scenario:declwarn -module -warnings -hints`) is the
  gate.
- **Cost** (frozen client, 3,750 units, beside the hint-directive pass): the
  `hintuse` stage grows from ~190 to ~325 ms of a 5.4 s multi-threaded full
  analysis and from ~35 to ~71 ms of a 2.4 s light one; single-threaded over
  the 665-unit library corpus +1.2% CPU. With the option off: nothing.

Where PasTree is narrower than dcc for these messages: `docs/coverage.md`,
chapter 12.

## Not done

- `E1030` for a hints / warnings directive dcc rejects (an unknown
  identifier, a missing state word): such a directive changes nothing, as in
  dcc, but is not reported.
- `W1079` (a `{$PUSHOPT}` still open at the end of the unit).
- dcc stops reporting the routine-end messages after a unit's first error;
  nothing models that yet, and no such message is implemented yet.
