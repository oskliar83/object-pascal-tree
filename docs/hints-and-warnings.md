# Hints and warnings

PasTree can report the hints (`H2xxx`) and warnings (`W1xxx`) `dcc` reports,
under the settings the project gives the compiler. The language-side rules
are spec 1.3.6; this file is what the library does with them and how a
checker plugs in. The first target is parity with dcc 37.0.

**Status: complete for the messages a source analysis can decide.** 65 of
the 130 hint and warning numbers of dcc 37.0 are reported (54 warnings, 11
hints), and `W1030` as the error `E1030` it is:

| Family | Numbers |
|---|---|
| hint directives | `W1000` - `W1007` |
| declarations | `W1009`, `W1010`, `W1020`, `W1029`, `W1055`, `H2269`, `H2365`, `H2509` |
| strings and characters | `W1014`, `W1044`, `W1050`, `W1057` - `W1064`, `W1068` |
| integers | `W1012`, `W1013`, `W1018`, `W1021` - `W1024`, `W1071` - `W1073` |
| unused | `H2164`, `H2219` |
| flow analysis | `H2077`, `W1035`, `W1036`, `W1037` |
| statements | `W1015`, `W1019`, `H2135`, `H2243`, `H2244` |
| inline, casts, the rest | `H2443`, `H2445`, `W1075`, `W1076`, `W1077`, `W1048`, `W1046`, `W1079`, `E1030` |
| unsafe code, real literals, interface bindings | `W1047`, `W1066`, `W1008` |
| emitted before the option existed | `W1011`, `W1074` (with its `W1025` twin), `W1078`, `{$MESSAGE}` (`W1054` / `H1054`) |

The other 64 and why are under "Not emitted"; the shapes of an emitted
message that PasTree does not match are in `docs/coverage.md` under the
section that governs each, and summed up under "Known differences".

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
  'x'}` `F1054` - the last ends the unit's hints and warnings there (see
  "Behind the final `end.`" below).
- Every driver honours it: `AnalyzeProject`, `AnalyzeDirectory`,
  `AnalyzeStaged`, a module run, and `AnalyzeFile` for the one unit it
  analyzes (until v0.234.0 `AnalyzeFile` ran no hintuse stage: it said the
  warnings of the typing passes and none of H2164 / H2219 / the flow rows /
  W1000). No host calls `AnalyzeFile`; the project tool does for a bare
  file without `-proj`.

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

4. **The code page** - not a warning setting, but what the string
   conversion warnings are decided by: `TPasSemaProject.CodePage`
   (`TPasAsyncSession.SetCodePage`; the CLIs take dcc's own
   `--codepage:N`), a `.dproj`'s `DCC_CodePage` through
   `TPasDProj.CodePage`. 0, the default, is the system's ANSI code page -
   what dcc assumes with no switch, so the same sources report differently
   on two machines, as they do under dcc. A host that wants one answer
   everywhere names the code page.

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
deprecated / platform warnings (a member named after a `.` on a value: the
name itself), the token after the right operand for the signed / unsigned
ones (past a `>`, and past the type-argument list dcc tries after
`name <`), the token after a routine's final `end` for
everything the flow analysis reports (`H2077`, `W1035`, `W1036`) - `H2164`
at the OUTERMOST routine's - and for `H2219` the member's name and the
unit's final `.`, both.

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

### The settings matrix

`tests/WarnSettingsSmoke` (`tests/fixtures/warnsettings/probes.txt`) takes
every emitted id - 66 of them, W1025 through the custom-attribute probe -
with one minimal source each (two instances of the construct, so a
directive can stand before both, between them, or as a push / pop pair) and
runs it through every way to set the id: dcc's default, `-W-NAME`,
`-W+NAME`, `-W^NAME`, `-W-` / `-W^` / `-H-` / `-H+`, `{$WARN NAME ON|OFF|
ERROR|DEFAULT}` before and between the instances, `{$WARNINGS OFF|ERROR}`,
`{$HINTS OFF|ON}` (a hint answers to the last two and `-H` alone - the cross
cases: `{$HINTS OFF}` does not silence a warning, `{$WARNINGS OFF}` and `-W-`
do not silence a hint), the directive over a project switch in both
directions, and `{$PUSHOPT}` .. `{$POPOPT}` restoring the state. Every
expected row is dcc64's and dcc32's own, a row raised to an error is dcc's `E`
row with its text, and a state is analyzed for Win64 and for Win32. A second
leg writes a `.dproj` carrying the state as `DCC_<NAME>` / `DCC_Warnings` /
`DCC_Hints` for eleven ids and needs the rows the command line gave (a
value equal to the MSBuild task's default passes no switch, so it is
compared with the state without one).

No state is left out. The fixture also holds, as cases of their own
(`CUT.*`, each a whole source with its list of switches), what dcc leaves
unsaid after an error - see "After an error" below - and the unit variables
a deleted `Initialize` / `Finalize` names (`USE.*`, spec 3.3.3). Eleven ids
keep a single-instance case beside the two-instance one (`W1035.1`).

### After an error

An error of the compiler's own (`E2003`, ...) and a warning the settings
raise to an error (`-W^NAME`, `{$WARN NAME ERROR}`, `{$WARNINGS ERROR}`,
`DCC_<NAME>` = `error`) are errors for the compiler alike, and after the
first one dcc says less (spec 1.3.6, "After an error the compiler says
less"):

- no routine-end message (W1035 - W1037, H2077, H2164, the `while` half of
  H2135, H2443 / H2445) of a body that ends after it; the body one of whose
  own rows is that error is still reported in full;
- no message a pass says at the end of a type section (the second W1008) or
  of the unit (W1029);
- no message beside the one said last: the same kind (error, warning,
  hint), the same line, at most ten columns away - the rows about a
  variable (W1036, W1037, H2164) have no column, so two of one line are one;
- nothing past a `uses` entry that names a unit not compiled yet: the
  compiler compiles that unit (its rows with these rules applying from its
  first line) and stops there with `F2063`; a unit that ended with an error
  is `F2063` at its importer's entry in the same way, so the units after it
  in the order of compiling, and the program, say nothing.

**By default PasTree keeps none of this** (the ten rows a body past an
error, "Departures from dcc", apart): every row is reported, and a
raised one is an error wherever it stands (two functions with no result
under `DCC_NO_RETVAL` = `error` are two `E1035` rows, where dcc prints the
first and stops) - an editor shows what is wrong in the text, and what the
compiler would print after fixing the first row is the second.
`TPasSemaProject.DccErrorCut` (the CLI's `-errorcut`, the harness's
`-dcc:`) gives dcc's rows instead, for a comparison with a compiler's log:
`CheckUnusedHints` (`PastError`, `CutRaised`) for the routine-end rows,
`CutUnits` / `CutAfterError` for the rest. `CutUnits` walks the closure of
the one program in dcc's order (depth-first over the `uses` entries as the
text gives them, a unit still being compiled not again) and decides, per
unit, whether it is compiled before the first error (as it stands), after it
(`APrior`: no routine-end row, no end pass), at a `uses` entry that stops the
compile (the rows from there on go, and the entry itself says `F2063 Could
not compile used unit` with the file name of the unit it names), or never
(no row at all); with no
program or several, a unit is cut by itself and the first `uses` entry of a
unit read from source past its error is the stop.

Which errors count depends on the analysis: with the library (the System
unit resolved - the CLI with a Studio, a fixture marked `rtl`) every error
row of dcc's numbering does, `E2003` included; without it only the raised
warnings do, because a probe analyzed without the RTL carries `E2003` rows
dcc does not print (`PInteger` undeclared), and they would silence correct
rows. With the library an error PasTree reports and dcc does not (a defect
of PasTree's) still counts, and silences what follows it - the price of the
switch being a comparison with dcc's log, where such a row is a difference
to fix. The routine-end rows' own cut (`PastError`) has always read every
`E` / `F` row of the unit, library or not.

What still differs: the column of rule 3 is the reported one, which is
dcc's for W1000 (the name) and W1023 (the `;` after the comparison) but not
for W1009 / W1010, whose position no column of the text accounts for (spec
1.3.6) - after an error dcc drops a W1010 beside a W1009 or a W1000 of its
line at any distance, PasTree says it; and the order of compiling is read
from the `uses` entries of source units alone (a `.dcu`, a package, a
conditional `uses` branch the analysis did not take are not in it).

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
  at the routine's `end`, a class's method bound to an interface's - and
  the ones the compiler makes itself: the class operator an operator, a
  conversion, a cast or `Inc` / `Dec` / `Round` / `Trunc` applies (named
  `&op_Addition`, at the token after the expression; the operator is the
  one the operands choose, scored as the typer scores it), the
  `GetEnumerator` / `MoveNext` / `Current` of a for-in loop, a name inside
  a `{$IF}` expression (`TPasPreprocessed.IfNameRefs`, at the name's own
  line under the state at the directive). The walk of the operators and of
  the loops runs only when some operator or some method of the analysis
  carries a directive. The abstract methods of a class constructed are
  `CheckDeclWarnings`'s, beside their W1020 rows.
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
| `W1029` | two constructors of one type with one parameter list, a second destructor - a unit's interface; for Win64, and elsewhere under C++ output (a `-J` switch, `DCC_CBuilderOutput`) or in a package | 11.3.1 |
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
  before the property's type, W1055 at the word `published` (directly
  after `class`: the token after it), W1029 at the unit's final `.` (a
  directive after it is not read), W1020 at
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

## Strings and characters: W1014, W1044, W1050, W1057 - W1064, W1068

A value of one string kind where another is expected, a string cast, a
WideChar in a set expression, a constant its target cannot hold. The rules
are spec 7.3.2 (the classes, the matrix, the names, constants, the code
page), 4.7 (the operands of `+` and of a comparison), 4.10 (casts), 2.4.1
(W1050), 2.2.3 (W1061 / W1063), 7.1.3 (W1014) and 7.2.1 (W1068) - each a
dcc64 / dcc32 37.0 probe; `tests/StrConvSmoke` holds the probes with dcc's
own rows (`tests/fixtures/strconv/probes.txt`: 82 programs, 7,985 rows,
most of them matrices of a statement per (target, source) pair).

- **One rule set, no model behind it.** `PasTree.Warnings` decides:
  `PasStrConvSteps` (a value for a target), `PasStrCastSteps` (a cast),
  `PasStrOpSteps` (two operands: their rows and the common type),
  `PasCodePageHolds` / `PasAnsiBytesValid` (what a code page holds) over
  `TPasStrCls` - a kind, a code page, a capacity. The project only
  classifies its types and names them.
- **Where the conversion is already decided.** The check sits in the
  cross-type pass's `CheckAssigns`, on the walk's own types: at an
  assignment, the arguments of a bound call against the CHOSEN overload's
  parameters, `Exit(V)`, an initializer, a typed constant and its
  aggregate's leaves, a default parameter value, a for-in element, a case
  label, the operands of `+` / a comparison / `in`, a cast, a set type,
  the index arguments of an array property (`StrCheckIndex`), the elements
  of a `[...]` for a dynamic array (`StrDynArrayValue`: the rows stand
  where the constructor gets its type) and the built-in leg of a record's
  conversion operator or of its own binary operator (`StrUserOp`,
  `StrRecordOp` - the one operator that fits, no verdict among several).
  Nothing is typed for it: it reads the types the walk left, a `+` chain
  once, bottom up (no recursion along a 10,000-term chain), and a type's
  class once per unit.
- **Constants are judged by their characters**, not their type: a literal,
  a true constant, a `+` of them is read as text (`StrLitText`), a cast of
  a constant or a constant naming one (System's `sLineBreak`) is a
  compile-time value with no row. What the target's code page lacks is
  asked of Windows (`WideCharToMultiByte` with no best fit).
- **1-byte constants keep their bytes** (spec 7.3.2). A `#$80`..`#$FF`
  literal, a cast of a constant to a 1-byte type (`AnsiChar(#$81)`,
  `AnsiString(#$81'x')`: `TStrVal.RawLen` bytes of its text, the
  argument's own or its characters in the compiler code page - no string
  field of their own, the record is built for every value read) and a `+`
  of two such are 1-byte
  constants; a 1-byte constant joined with any other is a wide string read
  through the code page (`'xy' + #$81`, in `StrOp` and in `StrConstM` for a
  true constant declared so). `StrNoCPText` asks whether the bytes are text
  of a multi-byte code page (`PasAnsiBytesValid`: UTF-8 by Windows, a
  double-byte page lead byte by lead byte); one that is not stays 1-byte
  and is widened where it goes - W1057 to a string, W1063 to a WideChar
  (an assignment, an argument, a case label, an operand of a comparison),
  W1064 to a Char array - except that a constant read through its name
  says nothing for a WideChar (`TStrVal.Named`), as in dcc.
  `AnsiChar(C)` of a character the code page lacks as one byte is W1061 at
  the cast (`StrCheckCast`).
- **A double-byte page reads a literal as characters** (`DbcsOneCharLit`,
  `IsDbcsOneChar`: escapes and quoted one-byte text with one `#$80`..`#$FF`
  that `PasAnsiBytesValid` accepts and `PasDecodeAnsi` turns into ONE
  character, `#$81#$40` under 932). That literal is a Char - typed so by
  `LiteralTypeName`, a WideChar constant of the decoded character in
  `StrConstM`, no E2010 for a character target. `PasLeadBytePage` gates it
  (cached in `FDbcsPage`; one integer test per literal under any other page).
- **A `+` of constants is a string** (`TStrVal.Sum`, set in `StrOp`'s
  constant head): one character long it is still no Char - the name `'string'`
  in W1058, no W1061 beside an AnsiChar, E2010 for a Char target of a `+`
  of literals (`PlusOfLiterals` in `AssignConvX`; operands that are names
  or calls give no verdict). A cast of ONE character to a short string
  (`StrOneCharVal`) is a ShortString value, not a constant: no row of its
  own, W1057 where it meets a string; a cast constant of another unit is
  read from that unit's literal (`StrValueOf`, `ForeignLit`).
- **Position.** Every row stands at the token AFTER the converted
  expression - dcc's line, and where it reads the state - with the
  expression's node as `TSemaDiag.Node`: a host takes the range from the
  node, never from the line and column. Those of a `+` before `>` (or `name <`)
  are read one token further, as the integer operators' rows are
  (`PasStateTokAfterOperand` through `LStrState`, 1.3.6).
- **No verdict** rather than a guess where the binding is one: a call
  chosen among overloads with an argument the walk did not type or with a
  character constant typed by a cast, a statement inside a `with` whose
  target is untyped, an open generic type. A static array of characters is
  an operand of `+` and of a comparison with rows of its own (spec 4.7): an
  AnsiChar array a short value of its length, a Char array narrowed beside
  a 1-byte string (`Result := Result + P^.IPAddress` is `W1057 from
  'AnsiChar' to 'string'`). A character subrange is a value of its low
  bound's character type under its own name (`CharTypeKindX`: `#$80..#$FF`
  is an AnsiChar subrange, `'a'..'z'` a Char one). A `#$80`..`#$FF` escape
  is read by `{$HIGHCHARUNICODE}` at its own token
  (`TPasPreprocessed.HighCharUnicodeAt`) and is a WideChar when written in
  hex with three digits or more. Outside the option the typing rules that
  changed with these messages are dcc's: a `+` over string constants has
  the type the operator gives its operands - a `string` beside a literal,
  an AnsiString for two 1-byte ones (`ConstPlusTypeX`, 3.1.3) - for a true
  constant and for an inline variable; an inline variable initialized by
  one `#$80`..`#$FF` escape is an AnsiChar; and a static array of
  characters prefers the string overload of its own character (6.3.1).
- **Libraries.** As for the other messages: nothing is reported inside a
  light unit or a `.dcu`.
- **Cost** (the option on, beside the other warning passes; frozen client,
  3,750 units): +40 ms of a 1.5 s multi-threaded light analysis and +180 ms
  of a 3.1 s full one, all in the cross-type stage - the client is string
  code throughout; single-threaded over the 665-unit library corpus +0.3%
  CPU. A call with no text argument and a target of no text type end at
  their first test. With the option off: nothing.

Where PasTree is narrower than dcc for these messages: `docs/coverage.md`,
chapter 7.

## Integers: W1012, W1013, W1018, W1021 - W1024, W1071 - W1073

A signed and an unsigned operand compared or combined, a comparison a
constant decides, a constant outside a 32- or 64-bit target, a literal 0
for a pointer, a value going to a target that does not hold its range. The
rules are spec 2.2.5 (the host of a subrange), 4.5 (W1023, W1021 / W1022),
4.2.1 (W1024 / W1073), 2.6.1 (W1012 beside E1012, W1071 / W1072), 5.3.2
(case labels, W1018) and 10.1.2 (W1013) - each a dcc64 / dcc32 37.0 probe
matrix; `tests/IntWarnSmoke` holds a share of them with dcc's own rows
(`tests/fixtures/intwarn/probes.txt`: 27 programs, 7,182 rows, most of them
a statement per pair of operand types or per (target, constant) pair).

| Message | What | Spec |
|---|---|---|
| `W1023` | a comparison of an unsigned host with an operand that can be negative in a host no larger | 4.5 |
| `W1024` | `+ - * div mod` of a 4-byte unsigned host with an operand of 4 bytes or less that can be negative; `or` / `xor` by the comparison's rule | 4.2.1 |
| `W1073` | `+ - * div mod` of a UInt64 with an operand that can be negative or is a signed 64-bit one | 4.2.1 |
| `W1021` / `W1022` | a comparison a constant decides for every value of the other operand's host | 4.5 |
| `W1012` | a constant outside its target that dcc lets through (the rest is E1012) | 2.6.1 |
| `W1018` | a case label that, cut to the bytes of the selector's host, lies outside a subrange selector - beside its E1012 or W1012; each bound of a label range | 5.3.2 |
| `W1013` | a literal 0 where a pointer is expected | 10.1.2 |
| `W1071` / `W1072` | a value for an integer target that does not hold its range (off by default) | 2.6.1 |

- **One rule set, no model behind it.** `PasTree.Warnings` decides over
  `TPasIntOpnd` - a host (size and sign), the values taken, a constant's
  value: `PasIntBeside` (a constant beside a variable adapts),
  `PasIntMix` (what two operands do to each other under a comparison, an
  arithmetic operator, `or` / `xor`), `PasIntCompareDecided`,
  `PasIntLoss`, `PasIntBounds` (E1012 or W1012). The project only reads
  its values into operands.
- **Where the types already are.** The checks sit in the cross-type pass's
  `CheckAssigns`, beside the string ones: `IntCheckOp` at every binary
  operator, `IntConvAt` at every place a value goes to a target (the same
  hook as `StrConvAt`: an assignment, the arguments of a bound call
  against the chosen overload's parameters, an element for an open array,
  `Exit(V)`, an initializer, a `for` bound), and W1012 inside
  `ConstOutside`, the one test E1012 already went through - so the split
  between the error and the warning is one decision, at every site E1012
  had. An operand is read from the typer's own facts (`OpFactsX`: a
  constant's value, a folded intrinsic's row of 4.2.1) and its type's
  range; an Integer operator from its operands' ranges (`B + B2` cannot be
  negative), the same reading the typer makes beside a Cardinal.
- **E1012 changed with it**, in the direction of dcc: the verdict for an
  integer target is now `PasIntBounds`', so a 64-bit constant into a
  4-byte target (`C := -2147483649`) and a Cardinal value into a signed
  target that holds it as an Integer (`Sh := $FFFFFFFF`) are no longer
  E1012 (dcc: W1012), and a `case` label over a 64-bit selector is never
  one. This is the one change with the option off; the frozen client and
  the library corpus hold no such line. Since v0.232.0 a constant typed by
  a cast or an intrinsic is judged there too, with the option off as well
  (`B := Word(300)`, `C := Integer(-1)`, `B := 18446744073709551615` are
  E1012; they said nothing) - 868 statements of the constant matrix, every
  E1012 dcc's.
- **No verdict rather than a guess.** An operand this walk did not type; a
  value an overload choice typed; an Integer operator one of whose operands
  is a call that is no cast, or untyped (its sign is then unknown); a
  constant read by its value that does not fold here (`SizeOf` of a
  record of another unit, a constant naming one, `High` of a static array
  - it would adapt by a value not known); a constant under `not` or `+` at
  the very left of an operator where it is typed. These are the
  false-positive classes the library oracle found, each closed by
  withholding.
- **The value of `and` / `or` / `xor`** going to a target is `IntBitCover`'s,
  not the typer's type of the node: the first of ShortInt, Byte, SmallInt,
  Word, Integer, Cardinal that holds both operands' ranges - a subrange's
  own bounds, a constant's value - Int64 for the W1024 mix of `or` / `xor`,
  the pair's 64-bit type beside a 64-bit operand. A SmallInt or Integer
  cover of operands that cannot be negative starts at 0, a ShortInt cover
  does not. `Swap(X)` is a value of X's type; the element of a for-in over
  an array or a set is a value going to the loop variable
  (`IntForInLoss`).
- **Two constants, and a sign at the left.** `IntOpRows` judges a pair of
  constants by the rule of 4.5: each is the constant for the other read
  as a value of its own type (`PasIntCompareDecided` twice - `128 < 0` is
  two W1021), W1023 / W1024 / W1073 by `PasIntMix` over the two, `SizeOf`
  an Integer that is not negative. A constant under a `-` written at the
  very left with no parentheses is `IntLeadSign`'s: a typed operand - an
  Int64 over a Cardinal or 64-bit operand, else a signed value of its
  value's type, and one narrower than Integer is still computed in
  Integer, so both operands widen unless the other's host is Integer
  (`-1 < Sh` is W1023). A constant under a unary `+` is an Integer of its
  one value. The rule came from 5,776 constant pairs under each operator
  and 1,760 sign-at-the-left pairs, dcc64 and dcc32 (local/gi/m).
- **Position.** Every row stands at the token after the expression - an
  operator's after its right operand, a constant's or a value's after
  itself - with the expression's node as `TSemaDiag.Node`, as for the
  string warnings.
- **W1071 / W1072 cost nothing unless asked for.** Both are off by default,
  and the values of every assignment and call argument are theirs to read:
  a unit is checked for them only when its start state or one of its own
  directives switches either on (`LIntLoss`).
- **Libraries.** As for the other messages: nothing is reported inside a
  light unit or a `.dcu`.
- **Cost** (the option on, beside the other warning passes; frozen client,
  3,750 units): +20 ms of a 1.8 s multi-threaded light analysis and +150 ms
  of a 3.6 s full one, in the cross-type stage - two operands read at every
  integer comparison and operator; single-threaded over the 665-unit
  library corpus +1.8% CPU. The reliability tests run only where a row
  would be said, and a constant inside its target's range ends at its
  first test. With the option off: nothing.

Where PasTree is narrower than dcc for these messages: `docs/coverage.md`,
chapter 4.

## Unused: H2164, H2219

A variable no generated code names, and a private member no name in the
unit is bound to. The rules are spec 3.3.1 (H2164) and 11.2.1 (H2219), the
tokens whose state decides 1.3.6 - each a dcc64 / dcc32 37.0 probe;
`tests/UnusedHintSmoke` holds the probes with dcc's own rows
(`tests/fixtures/unusedhint/probes.txt`: 94 programs, 2,356 rows).

- **Not the lint.** `PasTree.Sema.Lint`'s `FindUnusedSymbols` answers a
  wider question on demand - what could be deleted, with doubts, across
  units. These two hints are dcc's narrower set, said during analysis from
  what one unit's own model holds: nothing is searched, no other unit's
  body is read.
- **One pass, with the other hint passes.** `TPasSemaProject.CheckUnusedHints`
  runs in the `hintuse` stage (hints on): the unit's symbols give the
  candidates - a `var` of a routine, of a statement part, of the
  implementation section or of a program; a field, class variable, method
  or property of a private section - one walk over `RefMap` marks the ones
  a name is bound to, and what is left is reported. A unit with no
  candidate left ends there, which is nearly every unit.
- **Two notions of a use**, as in dcc. H2219 counts every bound name -
  inside `SizeOf`, in dead code, in an unused method, in the method's own
  body. H2164 counts generated code: a name inside `SizeOf` / `Low` /
  `NameOf` / `IsManagedType` / `GetTypeKind`, `High` / `Length` of a
  variable whose answer is a constant, the branch a constant condition does
  not take (`FoldBool` / `FoldInt` / `FoldOrd`: literals, true constants,
  `not` / `and` / `or`, comparisons, `SizeOf` of a type or of a variable
  of a named type), a `for` over an empty constant range, an
  `Initialize` / `Finalize` that needs none (the variable at the root of its
  designator - a field, an element, a `^`, a cast: `Finalize(R.A)`,
  `Finalize(PInteger(P)^)` - is no use and is not read either, so no
  W1036 at the call; `FinalDeleted`; but a unit's or program's own
  variable such a call names in a routine is used, unless a `^` lies on
  the path, as dcc has it: spec 3.3.3, 5.8.4) and a `with` target no
  name of the body goes through are no uses. Which target a bare name goes
  through is derived, not recorded (`WithReads`): the last target whose
  type has a member of that name (`FindMemberX`), a nested `with` first;
  a record's field and an element at constant indexes compute nothing
  (`with V.R do`, `with V[0] do`).
- **A size and a constant from a worker.** The stage runs a unit per
  worker, and `TypeSizeOf` / `ConstOrdinalOf` are single-consumer (they
  set fields of the project and rehydrate a demoted model where they
  stand). The stage asks `HintTypeSize` / `HintConstOrdinal` instead:
  the same `$IF` oracle walk with the mode kept per thread, a demoted
  model going the stage's way (`HintText`: noted, the unit's check
  abandoned, rehydrated by the driver and run again).
- **A private class operator** is applied by no name: it is said where no
  site of the unit could take it (`OperatorApplied`). An assignment IS one: `V := 1` alone is H2077's
  variable (batch 8), never H2164's.
- **Uses no name shows** keep a private member: a method an interface of
  the class - or of a descendant in the unit - names; a member of a
  `private` (not `strict private`) section whose name a descendant in the
  unit declares a method or property under. An `override`, a `message`
  method, a class constructor / destructor are never candidates. A default
  array property reached by `[ ]` alone is NOT kept - dcc reports it.
- **No verdict rather than a guess.** A candidate whose name is written
  anywhere in the unit where the analysis bound nothing (an untyped
  `with`, a member of an expression it could not type, `asm`) is withheld;
  so is every class operator (their uses carry no name here), a unit
  variable of a unit that links object files (`{$L}`), a local of a routine
  written in assembler, an inline variable of a type parameter.
- **Position and state.** H2164 at the variable's name - an inline
  variable's at the token ending its body - under the state of the token
  after the OUTERMOST routine's final `end` (a unit's or program's own at
  its closing `end`, a unit with no initialization part at the `.`).
  H2219 at the member's name, under the name's state AND the final `.`'s.
  The routine named in H2164 is dcc's: `TType.Method`, a nested routine's
  own name, `Unit.TGen<T>.M` under a generic type, `Routine.[N]` for an
  anonymous method, the unit's name, `Finalization`. Both messages name a
  generic method with the constraints of its declaration
  (`G<T:Unit.TBase>`), whatever the implementation heading writes.
- **After an error** in the unit dcc's H2164 stops: routines ending before
  its line are reported, later ones and the unit's own variables are not.
  PasTree keeps judging them, ten rows a body at most ("Departures from
  dcc"); `DccErrorCut` gives dcc's cut-off, a raised warning being such
  an error ("After an error"). H2219 is not affected.
- **dcc32's limit is not kept** - a deliberate departure from parity. The
  32-bit compiler says H2164 of the first 31 variables its code generator
  numbers in a routine alone (and again from the 128th on); an unused
  variable is unused on either platform, so for `pfWin32` PasTree reports
  every one, as dcc64 does for the same source (spec 3.3.1). A comparison
  with a dcc32 log shows such rows as PasTree's alone: they are dcc64's.
- **Libraries.** Nothing is reported inside a light unit or a `.dcu`.
- **Incremental.** Both rows are the unit's own, redone with it; the facts
  of other units behind them - an interface's methods, a type's
  managedness, a record's lifecycle operators, a constant in a condition -
  are symbols the unit already pairs with. The harness scenario
  `unusedhint` (`PasTreeDiffHarness -scenario:unusedhint -module -hints`)
  is the gate.
- **Cost** (hints on, beside the other passes; frozen client, 3,750
  units): +30 ms of a 1.3 s multi-threaded light analysis (the `hintuse`
  stage from ~40 to ~60 ms), within the noise of a 3.7 s full one (the
  stage from ~180 to ~230 ms); single-threaded over the 665-unit library
  corpus +90 ms (+1.4%). Everything that reads a type is asked of the
  unused candidates alone - a handful per project. With hints off: nothing.

Where PasTree is narrower than dcc for these messages: `docs/coverage.md`,
3.3.1 and 11.2.1.

## Flow analysis: H2077, W1035, W1036, W1037

A value stored that nothing reads, a function's Result that an exit leaves
unassigned, a variable read that some way never assigned, a `for` counter
read after its loop. The rules are spec 5.8 - each a dcc64 / dcc32 37.0
probe; `tests/FlowWarnSmoke` holds the probes with dcc's own rows
(`tests/fixtures/flowwarn/probes.txt`: 115 programs, 7,435 rows).

- **One analysis per body**, in the `hintuse` stage beside the unused
  hints (`FlowPass` inside `TPasSemaProject.CheckUnusedHints`), for a
  routine, an anonymous method, an initialization / finalization part, a
  program's main block - when hints or warnings are on and the state after
  the body's `end` reports one of the four. One scan of the body finds the
  variables and what each of their names does; then two walks over the
  statement tree with sets of variables as bits - backward for the
  stores nothing reads, forward for what is assigned on every way. No
  graph is built (a label is a set the walks meet at) and nothing is allocated per statement: a set is one word
  in place, with a block from the analyzing thread's arena only for a body
  past 64 variables, and holds nothing managed (`TFlowSet`).
- **The variables** are dcc's: locals, inline variables and constants,
  value parameters and Result of a simple type - ordinal, real, pointer,
  class, class reference, procedural - or of a type parameter's type (in
  the generic's own body, whatever the constraint), the variable of an `on
  E: T do` handler (assigned where the handler starts), and a unit's or
  program's variable
  whose every name stands in one initialization part or main block (never
  one of a finalization part). A variable whose address is taken anywhere in the body (`@`, a
  `var` / `out` / untyped / `const [Ref]` argument, a cast to a record or
  array type, a property whose setter takes `var`, a helper method's Self)
  or that a nested routine or an anonymous method names is not judged at
  all, as in dcc. A cast decides by what it does: a real through another
  name of its own representation (`Double(V)` over a TDateTime) and a
  string type over anything but a character or a pointer to characters
  name the variable's memory; a real to another representation (`Double(V)`
  over a Comp) and `string(P)` over a PChar are conversions - reads.
- **dcc's own reading, not a textbook's.** The folding of constant
  conditions comes first (`if False`, `while True`, a `for` over constant
  bounds runs at least once). A dead store whose right side makes no call
  is removed with its reads - the cascade (`W := 1; V := W;` reports
  both) - but not across a loop's back edge, and **only with optimization
  on**: under `{$O-}` (`DCC_Optimize` off - a debug build) no right side
  is removed, every name in a dead store is read, `V := V` included.
  `Inc(V)` and `V := V + X` do not read `V` unless something reads it
  later - through a cast to the variable's own type or a wider one too
  (`V := Int64(V) + 1`); `V := F(V)` and `N := N.Parent` do. A `case` listing every value of an enumeration is
  read as complete at the read and as open afterwards: its W1036 stands at
  the routine's `end` line, as dcc's does. Statements after an `Exit` in
  its own list are read on. Result is read at the body's end only when the
  end is reached (`Abort; Result := 0; end` is a dead store; so is one
  after a `repeat` whose body never reaches its `until`).
- **Two readings.** dcc reads a body twice, and what the second reading
  adds stands at the routine's `end` line (W1036) or after it (W1035, when
  the first reading found no place). Three things differ between them: a
  `case` listing every value of an enumeration (complete, then open); a
  noreturn call - `Halt`, a failing assertion - under a branch or a loop
  of a try BLOCK (it ends the flow, then returns: `try if C then V := 1
  else Fatal; finally .. end; Use(V);` is W1036 at the `end` line); an
  `Exit` in the list of a `while` over a run-time condition (nothing
  follows it, then the statements after it are read: `while C do begin
  Exit; Use(W); end`). The forward walk runs a second time only for a body
  that holds one of the three. In a `repeat`, a `for` or a `while True`
  the statements after an `Exit` are read on at once, as outside a loop.
- **`for .. in`** over a static array runs at least once; over a dynamic
  array, a string, a set or an enumerator it may run no time, and the
  element and what the body assigns are after it what they were before.
- **W1037** is said when the counter is undefined on some way to the
  read: at the read while it is inside the statement holding the loop, at
  the `for` line once the flow has left it (`if C then for I := 0 to 3 do
  ; Use(I);`).
- **A failing assertion** - `Assert(False)`, `Assert(False, 'text')`, a
  constant condition that folds to False - is a call that does not return
  when assertions AND optimization are on, and an ordinary call otherwise:
  `Result := 0; Assert(False);` is a dead store only then. The assertions
  switch is read at the token after the call, the optimization switch
  where the body's hints state is read (the token after the outermost
  routine's final `end`); both are journaled per unit
  (`TPasPreprocessed.AssertionsAt`, `OptimizationAt` - one event a unit for
  a project built with optimization off, none otherwise) and start from
  the project's `DCC_AssertionsAtRuntime` / `DCC_Optimize`. A debug build
  therefore has none of these rows, as under dcc.
- **`Exit` inside `try .. finally`.** An `Exit` reached with Result
  unassigned is W1035's place unless a finally part on its way out assigns
  Result on every way (`finally Result := X; end`, an enclosing part too);
  a `Break` does not take the part's assignment along.
- **Facts of other units**: a callee's parameter modes, `noreturn`
  (`sfNoReturn`, stamped with the hint flags from the declaration - a
  light unit's interface carries it; for a `.dcu`, which keeps none, the
  RTL's own noreturn routines by name), a property's setter, a local's
  type. A `case` statement's completeness comes from the checks that read
  its labels (`TPasSemaModel.CaseTotals`, filled only with the option on).
- **No verdict rather than a guess.** A call whose callee no pass settled,
  a condition that may be a constant dcc folds (it names no variable and
  is not folded here), a right side that may or may not call, a property
  that cannot be read to its setter: nothing is said of the variables
  involved.
- **Labels and `goto`.** A body with labels is judged by the same two
  walks, each label carrying a set: backward, what is read from the label
  on - the weak walk is repeated until the sets stand, a jump takes its
  label's (the cascade does not cross a jump); forward, what every jump to
  the label leaves assigned. dcc's first reading ends the flow at a
  `goto` (one that jumps to the statement that follows anyway is no
  jump), its second follows the jumps: a read that only a jump reaches
  unassigned is W1036 at the routine's `end` line. The second reading's
  walk is repeated without a word until the labels' states stand.
- **`asm` statements.** A body with one is judged (Win32; dcc64 takes
  none): the statement falls through, and a variable one of its words
  names - `mov eax, V`, `mov @Result, 1` - is not judged at all.
- **No limit on a body's variables** - a deliberate departure from parity.
  dcc judges only the 31 heaviest variables it numbers in a body, on both
  platforms, its own temporaries among them, and is silent about the
  rest. PasTree judges every variable of every body (the sets are sized to
  the body: 64 variables in place, a block of words past that), so in a
  large routine it reports rows dcc does not. Each is a row dcc says once
  the body is cut down until the variable is among its 31 (spec 5.8.1) -
  that, not dcc's silence, is the test of such a row. The project's
  settings are honoured for these rows as for any other: where the
  project promotes the number to an error (`DCC_NO_RETVAL`,
  `DCC_USE_BEFORE_DEF`), a row past dcc's limit is an error too, in code
  dcc builds.
- **Position and state.** W1036 / W1037 at the line the reading statement
  begins on (a `case` at its selector, `Exit(V)` at the argument,
  `until` at the condition), one row per variable - its first read;
  H2077 at each dead store's first line; W1035 once, at the first place
  Result is found unassigned - an `Exit` (its own line), the statement
  that reads Result, or the token after the function's `end` when the end
  is the first. `TSemaDiag.Node` is the name read or stored - a host
  takes the range from it. All under the state of the token after the
  OUTERMOST routine's final `end`; after the unit's first error ten rows a
  body at most (dcc: none - "Departures from dcc").
  Result is named as dcc names the routine (`TCls.M`, `Unit.TGen<T>.M`,
  `Outer.[0]`).
- **Libraries.** Nothing is reported inside a light unit or a `.dcu`.
- **Incremental.** The rows are the unit's own, redone with it; the facts
  behind them are declarations the unit already pairs with. The harness
  scenario `flowwarn` (`PasTreeDiffHarness -scenario:flowwarn -module
  -hints -warnings`: a callee turns noreturn, a parameter var then out, an
  alias managed; an assignment and a use added and removed) is the gate.
- **Cost**: about a quarter of the `hintuse` stage - see "Cost" at the
  end. With the option off: nothing - the outputs are byte-identical.

Where PasTree is narrower than dcc for these messages: `docs/coverage.md`,
5.8.

## Statements: W1015, W1019, H2135, H2243, H2244

What a statement is told where it stands: a `for` loop's counter passed to a
`var` parameter, a unit's variable as a counter inside a routine, a loop
that runs zero times, `Initialize` / `Finalize` of a value with nothing
managed in it. The rules are spec 5.5.1 (W1015, W1019, the `for` half of
H2135), 5.5.3 (the `while` half) and 20.3.4 (H2243 / H2244) - each a dcc64 /
dcc32 37.0 probe; `tests/StmtWarnSmoke` holds the probes with dcc's own rows
(`tests/fixtures/stmtwarn/probes.txt`: 24 programs, 816 rows).

| Message | What | Spec |
|---|---|---|
| `W1019` | a variable of the unit or the program as the counter of a `for` / `for in` loop in a routine, an anonymous method or a finalization part | 5.5.1 |
| `W1015` | the counter of an enclosing loop as an argument for a `var`, `out` or untyped `var` parameter - a row per argument | 5.5.1 |
| `H2135` | a `for` loop over an empty constant range; a `while` loop whose condition folds to False | 5.5.1, 5.5.3 |
| `H2243` | `Initialize` / `Finalize` of a value whose type has nothing managed and is no pointer | 20.3.4 |
| `H2244` | `Initialize` / `Finalize` of a pointer | 20.3.4 |

- **One walk, in the pass that is already there.** `StmtRows`, beside the
  flow analysis inside `TPasSemaProject.CheckUnusedHints` (the `hintuse`
  stage): one scan of the unit's nodes for the loops and the two
  intrinsics, a second one over its calls only when a loop named a counter.
  Nothing is typed for it - an argument's type is the one the cross-type
  pass left, a callee the one it bound.
- **Two kinds of row under one number.** dcc says the `for` half of H2135,
  W1015, W1019 and H2243 / H2244 as it reads the statement: under the state
  of the token after the construct (the `do`, the token after the
  argument, after the counter, after the call), in dead code, in a generic
  routine, after an earlier error. The `while` half of H2135 is its dead
  code pass's: under the state after the OUTERMOST routine's `end`, not in
  code a fold already removed, not in a generic routine, capped after
  the unit's first error - the flow rows' manners, and the same helpers
  (`StateTokOf`, `PastError`, `CondOf`).
- **Constants** are the typer's own fold (`FoldedIntValueOver`: operators,
  casts, `SizeOf`, `Ord`, `High` / `Low` of a numeric type, an
  enumeration's values) beside the hint pass's `FoldInt` / `FoldBool`; a
  `while` condition also folds through an `and` whose other operand
  computes nothing (`B and False`).
- **By reference** is read from the callee the call was bound to: a
  routine's parameter (`var`, `out`), a procedural type's when the callee is
  a variable, a field or a property of one, and the compiler's own routines
  from the probed list (`FillChar`, `Move`'s destination, `Val`'s code,
  `BlockRead` / `BlockWrite`, `Initialize` / `Finalize`).
- **Nothing to finalize** is `IsManagedTypeX` turned strict (`FinalKindX`):
  a record or a static array is told only when every field's type resolved
  and none is managed; a type parameter, a pointer to one and anything
  built on one say nothing, as in dcc.
- **No verdict rather than a guess.** A callee no pass settled; a bound or a
  condition the folds do not read; a `while` loop in a branch whose
  condition may be a constant. A counter that is another unit's variable, a
  `threadvar` or `absolute` is dcc's error `E1019`, said with the option
  off too (the unit's `CheckCounterPlace`, the project's
  `CheckForCounter`), and gets no W1019.
- **Libraries.** Nothing is reported inside a light unit or a `.dcu`; a
  library routine's parameter modes and a library record's fields are read
  from the interface a light unit keeps.
- **Incremental.** The rows are the unit's own, redone with it; the facts
  behind them - a parameter's mode, a record's fields, a constant - are
  declarations the unit already pairs with. The harness scenario `stmtwarn`
  (`PasTreeDiffHarness -scenario:stmtwarn -module -hints -warnings`) is the
  gate.
- **Cost**: not measured for this batch (the performance gate of the
  hints and warnings work is run once, at its end). With the option off
  nothing runs; with it on, two linear scans of a unit's nodes.

Where PasTree is narrower than dcc for these messages: `docs/coverage.md`,
5.5.1 / 5.5.3 and 20.3.4.

## The rest: H2443, H2445, W1075, W1076, W1077, W1048, W1046, W1079, E1030

The last batch: a call of an inline routine that dcc does not expand, an
array property over an inherited one with another index type, the casts
between pointers and whole numbers, a variant record, a `$PUSHOPT` left
open, and a hints / warnings directive dcc refuses. The rules are spec 6.4.1
(H2443 / H2445), 13.1.4 (W1075), 4.10 (W1076 / W1077 / W1048), 9.1.3
(W1046), 1.3.4 (W1079) and 1.3.6 (E1030) - each a dcc64 / dcc32 37.0 probe;
`tests/TailWarnSmoke` holds the probes with dcc's own rows
(`tests/fixtures/tailwarn/probes.txt`: 34 programs, 668 rows).

| Message | What | Default | Spec |
|---|---|---|---|
| `H2443` | a call of an inline routine whose body needs a unit the calling unit's `uses` does not list - one row a call, naming the first such unit | on | 6.4.1 |
| `H2445` | in an inline routine, a call of an inline routine whose unit is in the implementation `uses` alone | on | 6.4.1 |
| `W1075` | an array property under the name of an inherited one whose one index is another whole-number type | on | 13.1.4 |
| `W1076` | a cast between a pointer (class, class reference, dynamic array) and an ordinal narrower than a pointer | off | 4.10 |
| `W1077` | the same with a 4-byte ordinal, for a 32-bit target | off | 4.10 |
| `W1048` | a cast between a class instance and a pointer, a class reference or a pointer-sized whole number; a type of another unit named with its unit, as dcc does in this message alone | off | 4.10 |
| `W1046` | a record with a variant part | off | 9.1.3 |
| `W1079` | a file ending with a `$PUSHOPT` open | on | 1.3.4 |
| `E1030` | a `$WARN` / `$WARNINGS` / `$HINTS` / `$MESSAGE` directive dcc refuses - an error, said with either kind asked for | - | 1.3.6 |

- **The inline hints are a statement about ANOTHER unit's body.** dcc
  expands a call only when the calling unit's own `uses` lists every unit
  the callee's body needs, and names the first one missing in the order of
  the body's text. `NeedsOf` (inside `StmtRows`, the `hintuse` stage) reads
  the callee's body in its own model: a method's own unit first; then, in
  text order, the unit of every routine, variable, typed or string
  constant and property accessor it binds, of a type under `is` / `as` /
  `TypeInfo` / `Default`; then the units that DECLARE the routine's own
  types - its parameters', its result's, its locals', a type of any kind;
  then, in text order again, the units of the types the body passes
  through with no name of theirs written: the result and parameter types
  of every routine it calls, the type of every field and property it reads
  or writes (`TFont.GetStyle` needs `System.UITypes` for the set its
  `FResource^.Font.Style` is). A field's own unit is not needed - a field
  is an offset. An inline routine the body calls
  was itself expanded there, or not, by the same rule applied to the
  callee's unit - expanded, its needs are the outer body's. The bodies are
  found through `TPasSemaModel.InlineImpl` (routine -> the node holding its
  body, filled with the hint flags for a host that asked for hints).
- **Inline expansion must be ON.** dcc says neither hint under
  `--inline:off` - MSBuild's `DCC_Inlining=off`, the Debug setting of many
  projects (both oracle projects) - nor where `{$INLINE OFF}` is in effect
  at the token the hints state is read at. `TPasDProj.WarnSwitches` carries
  `--inline:off`, `PasStartOptState` reads it, and `{$INLINE}` is journaled
  with the hints state (`TPasWarnSettings.InlineOff` / `NoInline`); a
  routine whose body was read under `{$INLINE OFF}` is no inline routine
  for its callers.
- **No verdict rather than a guess**, and here that is most calls. Nothing
  is said of a callee whose body is not in sight (a unit read for its
  interface, a `.dcu`) or holds anything in doubt: a name bound to
  nothing, a `with`, a cast to another unit's type, `inherited`, a local
  type or constant section, a member of a generic type's instance, a
  nested inline routine whose own body is not known, an overloaded routine
  whose implementation could not be paired by its parameter types. An
  inline class operator is a callee where which one the compiler took is
  certain - a binary or unary operator whose operand types declare exactly
  one operator of the token's name (`OperatorCall`; named as dcc names it,
  `TRec.&op_Addition`); an operator chosen among overloads and the
  conversions the compiler adds (`Implicit`, `Explicit`, `Inc`, `Trunc`)
  are not judged. A generic callee is silent, as in dcc. Nothing is said either when the two
  units use each other through any chain: which body dcc had read when it
  met the call depends on where the compilation started. Where more than
  one unit is missing and their order is not certain - a unit needed
  through the class of a value a method is called on (`Obj.Free`), or
  through the types of a nested inline call, beside any other - nothing is
  said. The unit of a VARIABLE's type may be needed (a literal or an
  operator's value stored into it) or not (a copy, a comparison): missing,
  it withholds the row.
- **Position and state.** H2443 on the line dcc gives the statement the
  call stands in - its first line, with two exceptions `SimpleStmtTok`
  holds (spec 6.4.1): the FIRST statement of a list of two or more, of a
  `try` block and of an initialization section stands at the first line of
  its right side when it is an assignment (`I := <newline> F;`), and the
  statement a `with` takes stands at the line of the `with`. An inline
  variable's row is at its value, `Exit(F)`'s at the argument. H2445 on
  the line of the calling routine's `end` - or on the statement's line for
  a call under a short-circuit `and` / `or`, but for the two operands of
  the `and` an `if` with no `else` tests; `{$B}` is journaled for it
  (`TPasPreprocessed.BoolEvalAt`). Both under the state of the token after
  the OUTERMOST routine's final `end`, capped after the unit's first error
  as the flow rows are, none in the branch a constant `if` drops.
  `TSemaDiag.Node` is the call's name.
- **W1075 and W1046** sit in `CheckDeclWarnings` beside W1009: the same
  ancestor lookup, then two index types compared by size and sign for the
  platform; a variant part is found by its node.
- **The casts** sit in the cross-type pass beside the string casts
  (`PtrCheckCast`), and cost nothing unless asked for: all three are off
  by default, and a unit is checked for them only when its start state or
  one of its own directives switches one on (`LPtrCast`), as W1071 / W1072
  are. The names are dcc's: a nested type through its owners, an instance
  with its arguments, a class's name (and `Self` in a class method) as
  `'class of T'`, `not X` by the type of X. An enumeration's size - what
  decides between W1076 and W1077 on a 32-bit target - is what its values
  need raised to the `$Z` state at its declaration; a subrange of one has
  the size of its own bounds.
- **W1079 and E1030** come from the preprocessor's journal
  (`TPasPreprocessed.Rejects`), read by the model for a host that asked for
  hints or warnings: with the option off a refused directive still changes
  nothing and says nothing, as before.
- **Libraries.** Nothing is reported inside a light unit or a `.dcu`. In
  light mode the inline hints are said for callees whose bodies were read -
  the project's own units' - and not where the answer needs the body of a
  light unit: a library callee, and an own callee whose body calls a
  library inline routine. They come when that unit is promoted (below,
  "Light mode"). W1075 against a library ancestor is said in full and in
  light mode alike.
- **Incremental.** With hints on, an inline routine's body is part of what
  its callers hold: `DiffInterface` counts a change of its text, or of its
  unit's `uses` lists, as a change of the routine (a method's of its type).
  A routine nested two levels down - the body of an inline routine that an
  inline routine calls - is not followed. The harness scenario `tailwarn`
  (`PasTreeDiffHarness -scenario:tailwarn -module -hints -warnings`) is the
  gate.
- **Cost**: not measured for this batch (the performance gate of the
  hints and warnings work is run once, at its end). With the option off
  nothing runs. With hints on: one pass over the unit's cross-unit bindings
  for inline callees - nearly all units end there -, a body walk per
  distinct callee, a `uses` reachability walk only where a row would be
  said.

Where PasTree is narrower than dcc for these messages: `docs/coverage.md`,
6.4.1, 4.10 and the list under 1.3.6.

## Departures from dcc

Parity is the rule; three things go past it, on purpose.

- **No limit on the variables judged.** dcc's flow analysis judges the 31
  heaviest variables of a body (both compilers) and the 32-bit compiler
  says H2164 of the first 31 it numbers; PasTree judges every variable of
  every body. In a large routine it therefore reports rows the compiler's
  build log lacks. Each is dcc's own row once the body is cut down until
  the variable is among the judged - that, not dcc's silence, is the test
  of such a row, and a comparison with a build log has to make it.
- **The project's settings are always honoured.** A row dcc does not print
  for its limit answers to the settings like any other: where the project
  raises its number to an error (`DCC_NO_RETVAL`, `DCC_USE_BEFORE_DEF` =
  `error`) it is reported as an error, in code dcc builds.

- **Bodies past a unit's first error are judged.** dcc says no routine-end
  message - `H2164`, the flow rows, the `while` half of `H2135`, `H2443` /
  `H2445` - of a body that ends at or past the unit's first error. An
  editor nearly always holds an error somewhere, and one false error would
  silence every true row below it, so PasTree judges such a body like any
  other and reports the first ten of its rows (`PAS_ROWS_PAST_ERROR`; the
  rows of the nested routines count with their outermost one). A host that
  compares with a compiler's log sets `TPasSemaProject.DccErrorCut` (the
  CLI's `-errorcut`; the harness sets it for `-dcc:`): no row of such a
  body, as in dcc - and the rest of what dcc leaves unsaid after an error
  ("After an error" under the settings matrix).

Not a departure but worth knowing: rows are also reported in units a
project build does not compile - a library present as source beside its
`.dcu`, the RTL's own sources on the search path.

## Light mode: what a host gets

- **The project's own units report everything**, as in a full analysis.
  One family is narrower: the inline hints (`H2443` / `H2445`) are a
  statement about the callee's body, and a light unit has none - nothing
  is said of a call whose answer needs one (a library callee; an own
  callee whose body goes through a library inline routine).
- **Nothing is reported inside a light unit** - a unit under
  `TPasSemaProject.LightPaths`, read for its interface. Its bodies are not
  analyzed, so no flow row, no unused variable, no conversion warning of a
  body exists for it.
- **A library unit's rows appear once its body is analyzed.** The call is
  `TPasSemaProject.PromoteUnit(APath)` (asynchronously
  `TPasAsyncSession.CreateForPromotion`), what a host does when the unit
  is opened in an editor: the unit becomes a fully analyzed one in place
  and its model's diagnostics hold its hints and warnings like any full
  unit's. Where `PromoteUnit` refuses (`StageTimings` says
  `module=refused:promote-needs-rebuild(...)`), the host rebuilds with the
  unit kept in `PromotedFiles`, which loads it full; a unit the light run
  never loaded (`unknown-file`: only the implementation section of a light
  unit uses it) comes in with `EnsureFull` or that rebuild.
- **A promotion brings the inline hints of the units that waited for it**
  (0.241.0). A check that asks for an inline body of a light unit says
  nothing and notes the unit on its own model
  (`TPasSemaModel.InlineWaits`); when that unit is promoted - `PromoteUnit`,
  `EnsureFull`'s batch - the units that noted it have the rows of their
  last hint check (`CheckUnusedHints`: the unused, flow and inline rows)
  taken back and said again in the same run, on the pool. Nothing else of
  them is redone: a promotion changes no interface, so their bindings and
  types stand. A unit promoted earlier waits like any other (a library
  unit's own `H2445` for a unit that was light beside it). With every
  library unit promoted the rows of the whole project are the full
  analysis's (`tests/WarnLightSmoke`). The run says how many units it
  re-said in `StageTimings` (`mp=...,hintredo:<n>,`); their diagnostics
  changed beside the promoted unit's, so a host that shows hints re-reads
  the diagnostics of the files it displays after a promotion, as after an
  edit that redid consumers. A waiting unit whose text was demoted is
  rehydrated for it; one that cannot be keeps its rows.

## A module run over text-demoted units

A host that keeps memory low drops the library units' text after a build
(`DemoteText`), and every edit after that is a module run
(`AnalyzeModuleOnly`) over a closure whose other units have symbols and
trees and no tokens. The checks read those units' text - a constant's
initializer a condition folds, a property's `read` / `write`, a method's
directives, an inline routine's body, a type's unit name and bounds. The
rows of a module run are the rows of a rebuild all the same:

- **Kept when the text goes** (`TPasSemaModel.PropSpecWord`, `DeclUnitName`,
  `DemotedIntArg`, `DemotedRange`): which accessor a property specifier is,
  the unit's name as written, the literal `N` of a `type AnsiString(N)` and
  a `string[N]` (a field's, a variable's and an array element's written in
  place too), the character type of a character subrange and of a true
  constant that is one AnsiChar escape, the bounds of every enumeration and
  subrange type - the
  last read by the typer for every unit (`OrdFactsX`), hints and warnings or
  not.
- **Got back when a check needs more** (`TPasSemaProject.HintText`): the
  check goes on with "not known" for that text and the unit's rows of the
  round are dropped; the units whose text it wanted - all of them, noted in
  the one round - are rehydrated on the driver thread, and the unit is
  checked again (`RunHintUseOver`). The rehydrated units stay so until the host demotes
  again: the first edit after a build pays for the units the edited one
  reads (31 of 166 for a form unit of the demo, about 160 ms), the next
  ones pay nothing.
- **Not known still**: an `N` or a bound written as a constant's name in a
  demoted unit is kept only where it folded when the text went; a demoted
  unit that cannot be rehydrated (its file changed on disk) answers as a
  unit with no text.

Every probe of the hints and warnings suites takes this step after its full
analysis (`tests/WarnModuleRun.inc`: the other units demoted, the root
edited, a module run, the same rows required), and the differential harness
has it as `-light -demotetext` with a `tail` edit, the one kind a program
takes.

## Known differences

Where an emitted message is not matched, the row is one dcc says and
PasTree does not - never the reverse, the departures above apart. Each
shape is listed in `docs/coverage.md` under the section that governs it.
What they cost on real code, measured on two large projects built by the
compiler with their own settings (a 32-bit client and a 64-bit server,
over three million lines each with their libraries) and on library units
compiled one by one with their warning directives blanked:

- on the two projects: **none** - every row dcc printed is reported, text
  included (30 and 42 rows; the last one was `W1000` for a deprecated
  overload chosen by arguments of an array type written in place, `var Buf:
  array[0..200] of Char; .. GetPrinter(Buf, ..)` - such a variable is a
  value of its unnamed type now, with the option off too: an overload is
  bound by it and an assignment checked against it);
  PasTree adds 12 rows past dcc's limit of judged variables,
  each proven by cutting the routine down;
- with inlining forced on (both projects build with it off): nothing
  more - dcc's four `H2443` of the client are reported;
- over ~1,500 library units compiled alone: the inline hints of three
  calls in the Studio samples, said by both compilers (6 rows: a callee
  whose body calls a helper's member, a helper's method reached through
  another unit), one `W1075`;
- `W1048`, off by default: implemented for a written cast between a class
  instance and a pointer, a class reference or a whole number. dcc says it
  far more widely - a class instance wherever a `Pointer` is taken with no
  cast written, a cast to or from any record, an untyped parameter cast to
  anything, a class to an unrelated class (900 rows in 553 library units
  with the identifier switched on). That is not one rule but half a dozen,
  each with its own naming; it stays unimplemented.

dcc says less after a unit's first error ("After an error"). PasTree does
so only under `DccErrorCut`, by the errors PasTree itself reports (with the
library in the analysis) and the warnings the settings raise, over the
compile order of the program's closure ("After an error"). Not matched: the
W1009 / W1010 columns, and a closure with no program or with several.

## The breadth suite

`tests/WarnBreadthSmoke` (fixture `tests/fixtures/warnbreadth/probes.txt`,
rows dcc 37.0 printed, both compilers) holds what the family suites do not
hold evenly:

- **The thin ids over their shapes**: the kind of symbol, where it is
  declared, how it is used and the message's variant, for W1000 - W1008,
  W1011, W1018, W1025, W1044, W1050, W1054 / H1054, W1063, W1064, W1068,
  W1074, W1078, W1079, H2269, H2365. A statement grid keeps the statements
  dcc compiles and drops those it refuses; a probe with a `codes=` word in
  its header is compared on those codes alone, a `%DIR%` in a row stands for
  the probe's directory (W1078 names its file).
- **Where the state is read** (spec 1.3.6's table): for each row of the
  table, a probe per token of the construct with the `{$WARN X OFF}` /
  `{$WARN X ON}` (or `{$HINTS OFF}` / `{$HINTS ON}`) pair around that token
  alone, so the fixture shows which positions silence the row in dcc64 and
  dcc32 and PasTree must silence the same ones.

Shapes and positions where PasTree and dcc differ are kept out of the
fixture (the generator routes them to a file of their own) until they are
fixed; a difference that is fixed moves its probes into the fixture.

The read positions the suite found off, each now one rule of spec 1.3.6
with its probes in the fixture (`p1_*_dispatch`, `p3_w1055_after_public`,
`p3_w1029_t54`, `p5_w1024_cmp`, `i1_*` / `i2_*`, and the `q3_` - `q8_`
probes that hold each rule over its shapes):

- **A member named after a `.` on a value** (`C.M`, `R.F`, `P^.F`,
  `CR.CM`, a call's result) answers to the state at its own name; a member
  named through a type or a unit, and a bare name, at the token after
  (`UseAt.MemberOfValue`).
- **A class's method bound to an interface's** (W1000 - W1003 and W1008):
  a nested class's second row and the state of both are the OUTERMOST type
  section's end; a generic class, and a class inside a generic type, has
  the row at its own line alone. A signature over the class's own type
  parameter (`A(X: T): Integer` against `A(X: T): HRESULT`) is judged.
- **W1055** is read at the word `published`; directly after `class`, at
  the token after it.
- **W1029** is read at the unit's final `.`; a directive after it is not.
- **`>`, and `<` after a name** (`PasStateTokAfterOperand`): W1024 /
  W1073 of a sum and W1000 - W1003 of a class operator answer one token
  past a following `>`; after `name <` - the name's own message too - to
  the state where the type-argument list dcc tries there stops (the token
  after the `<`, the next one when that is a name). A name with type
  arguments answers at their closing `>`.

Two of the suite's differences were the probes' own: W1020, and the W1000 -
W1003 of an abstract method written `virtual; deprecated; abstract;`, need
the constructor `TObject.Create`, which a probe analyzed without the
library's sources does not have. Their probes (`p3_w1020*`,
`p1_*_abstract*`) carry the `rtl` word now and agree with dcc as they
stand.

Still different there: the string messages (W1057 and its family) of a
`+` before `>` or `name <` are read at the operator, where dcc reads one
token further as above (`if A + U > U2 then`, `if A + U < U2 then`).

## Behind the final `end.`, `{$MESSAGE}`, `{$POPOPT}` in an include, attributes that are no name

Four of the breadth suite's differences, fixed in 0.244.0; their probes
(`m1_` .. `m4_`, `p10_`) and the probes of the rules behind them (`m5_`) are
in its fixture.

- **The text behind the final `end.`** (spec 1.1.1) is not read for
  directives: no `{$MESSAGE}` row, no `E1030`, no `W1078`, no `F1026` from
  there, and a `{$PUSHOPT}`, `{$POPOPT}` or `{$WARN}` there does not move
  `W1079` - `{$PUSHOPT} begin end.` and then `{$POPOPT}` warns, `end {$WARN
  MISSING_POPOPT OFF} . {$WARN MISSING_POPOPT ON}` does not. The text ends
  where dcc's does: at the `{$ENDIF}` closing the outermost conditional open
  at the `end.`, or at the end of the file holding it
  (`TPasPreprocessed.SkipAfterFinalEnd`); directives behind that are read up
  to the first token. WHICH `end.` is final is the parser's to say, so the
  rows are filtered where the model takes them in
  (`TPasSemaModel.AddParseDiags`) and the preprocessor reads the file as it
  did: after an `end.` that is an error (a routine's, a record's) the
  directives are read, as dcc reads them. The unit's `W1079` is replayed
  from `OptionRefs` over the directives read.
- **`{$MESSAGE FATAL}`** ends the unit's hints and warnings where it
  stands: no later `{$MESSAGE}`, `W1078` or `W1079`, and no hint or warning
  whose state is read at a token behind it (`TPasSemaModel.FatalCut`, asked
  by `ReportsAt`) - a later `W1000`, the `H2219` rows said at the unit's
  end. The analysis itself goes on: the tree, the bindings and the errors
  are what they were. `ERROR` and `FATAL` answer to no setting.
- **A directive's argument ends with its first line**: a state word, an
  identifier or a text on a later line is `E1030`, a `{$MESSAGE}` text its
  line does not close is `E2052` and the row holds the text up to there
  (with the `ERROR` kind the `E2052` alone, as dcc shows one error a line).
  A refused `{$HINTS}` switches the hints off, as in dcc.
- **`{$POPOPT}` in an include file** (spec 1.3.4): one that finds only its
  includer's `{$PUSHOPT}` is `W1078` naming the include and restores that
  snapshot all the same; the row answers to the state before the restore. A
  `{$PUSHOPT}` an include leaves open is its includer's to pop.
- **Attributes that are no name** (spec 19.3.6, 19.3.7): `W1074` (`W1025`
  with the id off) for an expression, a string and a target word needs no
  `TCustomAttribute` - it is said in an analysis that holds no `System`
  too. `unit` is a target word (`[unit: Zork]`), an expression may stand
  before the `:` (`[1: Zork]`), what follows a dropped attribute up to its
  `,` or `]` is not parsed, and behind a target word the state is read at
  the token after the `:`.

What was left different there is closed in 0.247.0 (probes `t2_` in the
same fixture; spec 1.1.1, 1.3.3, 1.3.6, 19.3.7):

- **`{$MESSAGE FATAL}` in a used unit** ends the whole compilation, as in
  dcc (`TPasSemaProject.CutAfterFatal`, under `DccErrorCut` alone - the
  default analysis keeps every unit's rows, an editor goes on analyzing). The
  compiler is depth first - the program's `uses` entries in turn, for each
  unit its interface `uses`, its text, its implementation `uses`, the rest;
  a unit already begun is not begun again - so after the fatal a unit not
  begun says nothing, a unit waiting for the one that held the fatal says
  what stands before the `uses` entry that led down, and a unit done
  keeps its rows. Read from one root (a program, a library, a package) alone;
  with several in the project nothing is cut. The rows dropped are the
  hints, warnings, directive messages and errors of 1xxx numbers; the
  analysis' own errors (E2003 and the like) stay, as they do behind a fatal
  in the same unit. Run after the last round of the hint stage over every
  model, so a module run that redoes some units cuts again the same way.
- **`E2280`** stands at the directive that opened the conditional, one row
  for each one still open, the inner first, in the unit's own file as behind
  the final `end.` - not at the end of the file.
- **The first token of text behind the final `end.`** ends the reading of
  the file that holds it, whichever file that is
  (`TPasSemaModel.AddParseDiags`: `LTextFile` / `LTextStart`): the rest of an
  include that holds the text is not read, the files above it are read in
  full. When the include with the `end.` has an element of its own behind it
  (W1011 stands there) nothing in the files that follow is cut.
- **A dropped attribute is not evaluated**: no E2098 / E2099 from the
  expression walk over its nodes (a W1074 / W1025 row on the attribute marks
  it; the walk skips the nodes by token range).

What stays different there:

- the typer's own rows over a dropped attribute's expression - `E2010` for
  `[Zork('a' + 1)]`, `E2015` for `[Zork(5 shr 1.5)]` - are still said; dcc
  reads nothing of them. They come from the typing pass, not the walk the
  fix above skips;
- an attribute dropped with W1074 and W1025 both off leaves no row to mark it,
  so its E2098 / E2099 are still said;
- after a `{$MESSAGE FATAL}` or an `E2280` (also fatal in dcc) the parser's
  follow-up rows (`"." expected` after a conditional left open) are still
  said - dcc stops;
- a unit analyzed alone by a module run has no root to follow: its fatal
  cuts that unit, not the ones dcc would have compiled after it.

## W1047, W1066, W1008

Three messages the first pass over dcc's table left out, each for want of
its rule; the probes that settled them are `tests/fixtures/tailwarn`
(`s01` - `s04`, `t01` - `t03`, `v01`, `v02`).

| Message | What | Spec |
|---|---|---|
| `W1047` (off by default) | each use of `^`, `@` (not of a routine's name or a procedural variable), `Addr`, `Ptr`, `GetMem`, `ReallocMem`, `FreeMem`, `BlockRead`, `BlockWrite`, `absolute`, `asm`, and an element of a long string assigned, passed by reference or addressed (`String index to var param`) | C.2.48 |
| `W1066` (off by default, Win64) | a real literal whose value a Double does not hold, unless it is written as a Currency holds it | 2.3.1 |
| `W1008` | a class method that implements an interface method with `Integer` and `HRESULT` interchanged | 14.2.1 |

- **W1047 has no rule of repeats.** The earlier note "`I := P^ + P^` is
  one row" was the comparison's own doing (a row dcc prints twice counts
  once): dcc prints a row for every use. `CheckDeclWarnings.UnsafeCode`
  walks the nodes once - only in a unit where the message can be on (its
  start state or one of its `$WARN` directives) - and reports each at dcc's
  token: after the `^`, after the operand of `@`, after the routine's
  name, at `absolute` / `asm`, after `:=` for an assigned string element.
- **W1066 is the lexer's.** Every real literal token is tested by
  `PasRealLiteralLosesExtended` (`PasTree.Warnings`): the decimal value,
  rounded to 64 bits of mantissa with exact arithmetic, must be a Double;
  a literal with no exponent, at most four fractional digits and a value
  within Currency's range is exempt. 906 literals against dcc64, no
  difference. Reported for `pfWin64` alone.
- **W1008 rides on the interface bindings** `CheckHintUses` already walks
  for the hint directives: an interface method with an `Integer` or
  `HRESULT` place is compared with the class's methods of its name, in
  declaration order, place by place; the first that fits decides. Two
  rows for each place interchanged (a parameter, the result), at the class
  and at the token ending the outermost type section, as dcc - the end
  token repeats them for every class of the section; the suites compare
  rows as a set and cannot see a repeat, so the count was checked by hand
  against dcc64 and dcc32 (kit: `pr.js` of the gap kits compares the rows
  as a multiset; probes `fx2_w1008_*` of the warnbreadth fixture); one, at the class, for a generic class or one inside a generic
  type.
  The interchange beside an error (`E2291`: another place differs, the
  `safecall` / `stdcall` pair) is not reported.
- An `asm` statement inside a `begin` block is reported for Win64 too,
  where dcc64 refuses the statement (`E1025`), an error PasTree does not
  say.

## Not emitted

64 of the 130 numbers (`W1030` apart, which is the error `E1030`), by reason:

- **Never reproduced with dcc 37.0** (14): the rest of the inline family
  (`H2440`, `H2444`, `H2456`, `H2457`, `H2578`), `H2218`, `H2586`, `H2593`,
  `H2655`, `H2656`, `W1201` - `W1204`.
- **XML documentation comments** (4): `W1205` - `W1208` are reproducible
  but need a reader of `///` comments checked against the declaration;
  PasTree keeps no documentation model.
- **Errors under a warning's number** (5): `W1026`, `E1038`, `F1027`,
  `F2085`, `E2618` - the preprocessor's and the analyzer's own errors.
- **Build, linker and package messages** (22): nothing a source analysis
  can know - `W1028`, `W1031` - `W1034`, `W1039`, `W1043`, `W1049`,
  `W1056`, `W1067`, `H2161`, `H2235`, `H2596`, `H2620` and the eight
  file and format messages of the 2xxx range.
- **Obsolete** (19): dcc 37.0 does not say them - the .NET, Kylix and old
  Delphi messages (`W1016`, `W1017`, `W1040` - `W1042`, `W1045`, `W1051` -
  `W1053`, `W1065`, `W1069`, `W1070` and seven of the 2xxx range).

## Cost

Measured once, at the end of the work, on three builds: the last commit
before the feature (v0.217.1), the final tree with the option off, and
with hints and warnings on. Interleaved rounds, the lower quartile of each
stage (the machine had bursts of other load); milliseconds.

| | before the feature | option off | option on |
|---|---|---|---|
| library corpus, 665 units, single-threaded | 5,518 | 4,627 | 5,795 |
| ... `hintuse` stage | - | - | 814 |
| ... `xtype` stage | 2,190 | 1,621 | 1,909 |
| large project, light, multi-threaded | 1,282 | 1,138 | 1,284 |
| ... `hintuse` stage | - | - | 87 |
| ... `xtype` stage | 305 | 231 | 288 |
| the same project, full, multi-threaded | 2,708 | 2,261 | 2,890 |
| ... `hintuse` stage | - | - | 340 |
| ... `xtype` stage | 952 | 683 | 923 |

- **Option off: nothing.** No stage is slower than before the feature; the
  difference in its favour is an optimization pass that landed between the
  two builds, not the feature. The outputs are identical to the old ones
  (the corpus runs byte for byte, the project's bindings and types but for
  one unit, where an inference fix made with the string warnings changed
  five type rows).
- **Option on: +25% single-threaded over the corpus, +13% of a light
  analysis, +28% of a full one.** Two places pay it: the `hintuse` stage,
  which exists only with the option on, and the `xtype` stage, where the
  string and integer conversion checks ride the typing walk (+18% of that
  stage single-threaded).
- **Inside `hintuse`**, single-threaded over the corpus, by a build with a
  timer around each part: the uses of names carrying a hint directive
  (W1000 - W1007) about 31%, the flow walks about 27%, the declaration
  checks about 19%, the unused scan 12% (half of it the bare `inherited`
  statements), the statement and inline rows 9%.

The figures in the family sections above are each batch's own, taken as it
landed on a machine in another state; this table is the whole.
