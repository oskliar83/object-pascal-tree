# Coverage: where PasTree is narrower than the language

What this file is: the list of places where PasTree knowingly implements LESS
than `object-pascal-spec` describes. Every entry is keyed by the spec section
it belongs to, so the pair reads in one direction - the spec says what Object
Pascal is, this says how far we currently follow it.

**Why it lives here and not in the spec.** These are facts about this parser,
not about the language. A spec section that says "PasTree does not implement
X yet" is unverifiable by anyone reading the spec, rots the moment the code
changes, and has no owner: nothing fails when it goes stale. Three such notes
were written into the spec on 2026-08-31 and were already FALSE a day later
(inline-var structural types, subrange categorization, the named-constant GUID
clause - all fixed in v0.14.0/v0.14.1). Here they sit beside the code that
makes them true or false, and a reviewer touching that code sees them.

The spec keeps exactly one PasTree-facing convention, and it earns its place:
the `*AST:*` hints, which name the node kind a construct lowers to. Those are
a vocabulary contract, and `tools/KindsCheck` mechanically cross-checks them.

**Status: as of v0.190.8 (2026-11-14).** A gap is either listed here or it is
not a known gap. When you close one, delete the entry in the same commit.

Not listed here, deliberately: bugs (those are fixed, not documented) and
error-tolerance decisions (PasTree analyzes broken source on purpose - see the
README's own section on that). Two neighbours hold the rest: the facts a
parse keeps only in a token, which a consumer still reads there
(`docs/tree-contract.md` sec. 4 - a few of them are also entries below, by
section), and the parser-fidelity findings still open with what the checks
against dcc cannot see (`docs/parser-fidelity.md`).

Not listed either: what light mode leaves out on purpose
(`TPasSemaProject.LightPaths` - a library unit analyzed interface-only, its
text read to the end of its implementation `uses`). That is a host's choice
of less work, not a gap in following the language; its consequences are in
`docs/library-light-mode.md`. Every entry below holds in both modes.

---

## 01-program-structure.md

### 1.2.1 The `uses` clause
- an interface-only `uses` cycle (F2047) is reported once, at the entry
  that closes it from a unit to one loaded before it; dcc reports it at the
  entry that closes it in its compile order. Load order follows the `uses`
  lists from the root as dcc's does, but a cycle reached from two roots of a
  directory analysis may be reported at another entry of it.

### 1.3.1 Switch & parameter directives
- `{$X-}`'s E2014 (a function called as a statement) is withheld for an
  overloaded function and inside a `with` whose target was not typed, as
  E2010 is: an overload choice may have bound a function where dcc took a
  procedure. Every other effect of a switch on a name or a type is modelled
  at the position dcc reads it (spec 1.3.1's table: `$SCOPEDENUMS`, `$Z`,
  `$A`, `$T`, `$J`, `$P`, `$X`); `$H`, `$V`, `$B` and the code-generation
  switches change no name or type PasTree computes.
- the argument of a directive that takes a number, a quoted text or an
  identifier (`CODEALIGN`, `IMAGEBASE`, `DESCRIPTION`, `LIBSUFFIX`,
  `EXTERNALSYM` ...) is not checked: dcc's E1030 / E2003 there are not
  reported. The ON / OFF names, the word and number choices, the switch
  letters and groups and `{$M}` are (spec 1.3.1).

### 1.3.2 Conditional compilation
- the predefined sets (`PasTree.Platforms`) are the installed dcc 37.0
  compilers' answers for eight targets; Linux64's and WinArm64's are not
  probed (no compiler installed): Linux64 follows the other LLVM targets,
  WinArm64 the release notes. They are 37.0's for every compiler version a
  project names - an older version's set (no `MANAGED_RECORD` before 10.4)
  is not modelled.
- a shipped unit is evaluated under the project's defines, not the ones its
  own `.dcu` was built with. No corpus shows a difference: the one case that
  looked like it (`CPP_ABI_ADJUST`, 24 on Win64) is defined by System.pas
  itself, and PasTree's wrong value there was a stale read, fixed (F25).
- a `$IF` computes a real in Double - which is every target's real but
  dcc32's, whose 80-bit Extended tells apart what a Double rounds alike
  (`9007199254740993 * 1.0 = 9007199254740992` is False on dcc32, True here
  and on dcc64); `0.1 + 0.2 = 0.3`, True for both compilers, is False here.
  Integers fold in dcc's widths (spec 1.3.8), with their E2099 / E2098.
- `High` / `Low` in a `$IF` of a true constant (its narrow type's bound,
  3.2.1: `High(CI) = 127` with `const CI = 5`), of `ShortString` and of a
  dynamic array stay a guess.
- of a `$IF` expression's errors only E2029 (it does not parse), E2012
  (a value that is no Boolean, when no declared constant reached it) and a
  fold's E2099 / E2098 are reported: not E2008 (`True = 1`, taken here
  where dcc takes the other branch), E2089 (a real cast to an integer type)
  or the W1021 / W1022 of a comparison whose result its types decide. A dereference (`{$IF C^}`, dcc's E2017) and `is`
  (`{$IF C is TObject}`, E2015) report nothing; the branch is decided as
  before.
- CONSOLE follows the MAIN program only: `AnalyzeDirectory` has none, so
  there every unit and program sees CONSOLE exactly when the host's
  `ConsoleTarget` (-CC) is set, whatever a `.dpr` in the directory says; a
  library's or a package's `{$APPTYPE}` decides nothing. Which program a
  unit is compiled with is the host's to say: a directory may hold several,
  and dcc defines CONSOLE per compile, not per directory.
- the switch start state is what the host sets (`SwitchStart`): a `.dproj`
  gives its DCC_* switch properties (`TPasDProj.Switches`), a bare `.dpr`
  dcc's no-config state. A `dcc64.cfg` beside the project, which plain dcc
  reads and msbuild's `--no-config` does not, is not read: whether a host
  builds as plain dcc (the cfg beside the project and the compiler's own)
  or as msbuild is its choice, made through SwitchStart.

### 1.3.3 Include files
- dcc 37.0 has no insertion form: `{$I %DATE%}` names the file
  `%DATE%.pas`, read as such (F1026 when it is not there).
- an include is looked up as dcc 37.0 does (beside the unit, the project
  directory, the search paths) and then, where dcc finds nothing (F1026),
  beside the include file that names it - a tolerance: it never picks
  another file than dcc's, but accepts a layout dcc refuses. A name with no
  extension is dcc's `name.pas`; the bare `name` is a further tolerance,
  after that whole sweep missed. A host's unsaved buffer is a file. The
  project directory stands for dcc's current directory, and the search
  paths for its `-I` (the IDE passes one path to both `-U` and `-I`); a
  project that sets a separate include path is read with its unit path.
- a missing or recursive include is reported in dcc's words (F1026,
  E2245), and like an unresolved import it gates the unit's E2003s - its
  declarations are missing, not the names after it. dcc stops at the
  F1026; the rest of the unit is still analyzed here. The preprocessor's
  other rows are dcc's too: E1030 for an `{$ELSE}`/`{$ENDIF}` with
  nothing open, E2280 for an unterminated conditional, W1078 for a lone
  `{$POPOPT}`. An include nested deeper than PasTree's limit gates the
  E2003s but has no row of its own.
- a conditional that crosses an include boundary - opened in an include
  and closed by its includer, or an include's `$ELSE`/`$ELSEIF`/`$ENDIF`
  on the includer's conditional - is refused by dcc 37.0 (E2280, or a
  garbled includer) and diagnosed in the preprocessor's rows
  (ppUnterminatedConditional at the include, ppCrossIncludeConditional;
  only the first reaches a model, as E2280), but read as one stack: the tokens
  follow what the author evidently meant, not dcc's recovery.

### 1.3.6 Hints, warnings & `{$MESSAGE}`
- the machinery is whole (the settings stack, the journal by position, the
  verdict, error promotion - `docs/hints-and-warnings.md`), the messages are
  not: with the option on PasTree reports W1011, W1074 (W1025 where its
  identifier is off), W1078, `{$MESSAGE}`, the hint-directive warnings
  W1000-W1007 (2.5.2 below), the declaration messages W1009, W1010,
  W1020, W1029, W1055, H2269, H2365, H2509 (chapter 12 below) and the
  string and character conversion warnings W1014, W1044, W1050,
  W1057-W1064, W1068 (chapter 7 below), the integer sign and range warnings
  W1012, W1013, W1018, W1021-W1024, W1071-W1073 (chapter 4 below), the
  unused hints H2164 and H2219 (3.3.1 and 11.2.1 below), the flow analysis's
  H2077, W1035, W1036, W1037 (5.8), the statement messages W1015, W1019,
  H2135, H2243, H2244 (5.5.1, 20.3.4), and the last batch: H2443, H2445
  (6.4.1 below), W1075, W1046, W1048, W1076, W1077 (4.10 below), W1079,
  and W1047, W1066, W1008 (spec C.2.48, 2.3.1, 14.2.1).
- of those three: W1047 says nothing for the `@` of an operand that is
  neither typed nor bound, and for a string element passed to a routine
  whose overload no pass settled or to an intrinsic other than `Inc`,
  `Dec`, `FillChar`, `Move`, `Addr`; W1066 is reported for Win64 alone
  (the other targets whose Extended is 8 bytes were not probed); W1008 is
  not reported beside the error E2291 (a pair that differs in something
  else too), and not for a generic method or a place of an open type.
- NOT emitted, of what dcc 37.0 can be made to say about source code:
  the rest of dcc's table - the linker's and the package builder's
  messages, the XML documentation ones (W1201-W1208, under `--doc`), the
  .NET-era and obsolete ones dcc 37.0 never printed in a probe - is listed
  with the reason in spec appendix C.
- a hints / warnings directive dcc rejects with E1030 (an unknown
  identifier or state word, `{$MESSAGE}` with no quoted text) changes
  nothing, as in dcc, and is reported only to a host that asked for hints
  or warnings - with the option off the output stays what it was. W1079
  counts a `{$PUSHOPT}` written after the final `end.` as not read only in
  the unit's main file.
- with the option OFF, W1011, W1074 and W1078 are emitted whatever the
  directives and the project say - the behaviour older than the option,
  kept so that the default analysis does not change.

### 1.3.5 Compiler-version symbols
- the VERxxx symbol and CompilerVersion/RTLVersion follow the one
  compiler version a project is created with (default 37.0); a host
  cannot mix versions inside one project, and no other version-dependent
  behaviour (language features gated per release) is emulated.

### 1.4.1 Nesting depth
The compiler dies of its own stack on deep text (F2084, from about 25,500
links of an operator or member chain, 1,300 - 3,200 levels of nesting and
14,000 - 18,000 arms of an `else if` chain, spec 1.4.1). PasTree draws its
line lower, at the parser, and says so with the same number:
- **The limit.** The parser never builds a tree deeper than `PasMaxNesting`
  (`PasTree.Parser`): `PAS_MAX_NESTING` = 960 levels for every whole
  megabyte of the stack reserve the running image declares - 960 in a
  1 MB process (the test suites), 15,360 in the 16 MB hosts. The depth of a
  point is its statements and declarations above it plus the height of the
  expression being built there. Every expression routine keeps the height
  of what it built (a leaf 1, a node one more than its tallest child, a
  type argument and an anonymous method's body included), so the loops that
  build depth without recursing are bounded too - a left-associative
  operator chain, a selector chain (`^`, `[ ]`, `.`, a call, `<...>`), a
  dotted name, an `else if` chain. A statement weighs `PAS_STMT_WEIGHT` = 5
  levels, and so does the block a `try`, `case` or `repeat` wraps its
  statements in (the flow pass's frame, below). The recursion alone stops at
  `PAS_MAX_RECURSION` = 512 as before (`EnterGuard`).
- **Why from the stack reserve.** The tree is bounded so that no walker of
  the analysis overflows the stack, and an overflow ends the process. What
  that takes is the stack, so the limit is taken from it: the reserve in
  the image's own header, which every thread gets that does not ask for a
  size of its own - the RTL's `TThread`, the thread pool's workers; nothing
  in PasTree asks. One constant sized for 1 MB would refuse, in a 16 MB
  host, valid text it has the stack for (a generated 2,000-term chain of
  variables, a 300-arm `else if`). The price is that the same text gives
  F2084 in a 1 MB process and not in a 16 MB one; real code is far below
  both (the corpus below), so only generated text sees the difference. 960
  is the floor.
- **Past it.** `F2084 Expression too complex: nested over N levels` for an
  expression, `F2084 Nesting too deep: over N levels` for a statement, a
  declaration or the recursion, at the token where the limit was passed -
  one row for the deep construct: the rest of it goes under one nkError
  (to the `)` or `]` it did not open, to the end of its statement or
  clause, past the blocks it opens), the statements beside it as deep as it
  fail quietly, the errors the enclosing constructs would report where the
  skip stopped are not recorded, and parsing goes on. An `else if` chain
  keeps the arms below the limit and loses the rest. F2084 stops no other
  row: the dcc-order cut (DccErrorCut) treats it as any error, and only a
  MESSAGE FATAL directive cuts like a fatal. So text between PasTree's
  limit and the compiler's is an F2084 here that dcc does not give. Real
  code is far below: across 3,146 files of a large real project, the RTL
  and the VCL the deepest tree is 122 levels, the longest expression run
  118, and nothing is cut at 960.
- **Literal chains are built balanced.** A chain of 128 or more literal
  operands joined by `+` - `'..' + '..' + ...`, the shape a long embedded
  text takes since one literal holds 255 characters at most, or
  `1 + 1 + ...` - is built as a balanced tree of the same leaves in the
  same order (`ParseLiteralChain`): the compiler folds it at any length
  (53,198 string terms before it runs out of memory), concatenation and the
  addition of literals are associative, and the tree is about log2 of the
  chain deep. It is never cut. A chain with a variable in it is not
  touched; the compiler keeps that tree, and so does PasTree.
- **How the numbers were measured.** Stack committed by a single-threaded
  parse and analysis with hints and warnings on (TEB StackBase -
  StackLimit) at two sizes of each shape (kit kept out of the tree). An
  expression level costs about 540 bytes on Win64 and 475 on Win32 -
  parentheses, calls, `^`, `[ ]` and member chains, an operator chain less.
  A statement level costs the flow pass's frame (`Live`, `CheckUnusedHints`):
  about 2.5 KB on Win64 and 1.5 KB on Win32 for an `if` or an `else if`
  arm, about 5.2 KB (3.1) for a nested `try` or `case` - hence the weight
  of 5. At the limit every shape, and a unit holding all of them, commits
  at most 492 KB on Win64 and 424 KB on Win32 of the 1 MB the suites run
  with (`SemaProjectSmoke`, "depth at the limit", runs them there).
- **Chained declarations.** A range read through bounds that name other
  types (`t2 = Low(t1)..High(t1); t1 = Low(t0)..High(t0)`) is folded one
  declaration inside the other, about 1.5 KB of stack a hop on Win64.
  The compiler takes such a chain at any length; PasTree follows 64 hops
  (`SEMA_MAX_ORD_CHAIN`, `OrdinalDefRange` in `PasTree.Sema.Types`) and
  leaves the range unknown past it - no diagnostic, and no verdict that
  needs the range.
- **Slow, not deep.** Flat but huge input still finishes, slowly: a
  200,000-member enumeration (over 2 minutes), 100,000 case labels, a
  100,000-variable list. Not bounded.

## 02-fundamental-types.md

### 2.2.1 Integer types
- the Linux64 facts (LongInt / LongWord 8, Extended 16 aligned to 16) are
  Embarcadero's table, seeded and ranked as on the other LP64 targets; no
  dcclinux64 was installed to probe them.

### 2.2.4 Enumerated types
- an unscoped enum's value that takes a name already declared where it
  counts - or that a later declaration takes - is E2004, but not for an enum
  written after an include that did not load: that file may switch
  SCOPEDENUMS on, so its values clash with nothing (CollectEnum). dcc would
  stop at the missing include anyway.

### 2.2.5 Subrange types
- a bound that folds through `SizeOf` of a type other than an integer one
  (a record, a class, a string - its size is the layout's) has no value
  here: the subrange is categorized by the bound's shape but has no range,
  so an argument of it gives no evidence in overload choice.

### 2.6.1 Identity, compatibility, assignment-compatibility
- assignment-compatibility is checked (E2010) at an assignment, an
  initialized variable or typed constant, an inline variable, a `for`
  counter's bounds and a `for-in` variable, by the one conversion rule set
  of 6.3.1 (the project's CheckAssigns, the unit typer's CheckAssign for a
  unit analyzed alone); a side typed only loosely (through a generic
  parameter, an overloaded call's result) is not judged. Not reported: an
  argument of a routine that is not overloaded against its parameter -
  dcc's E2010 (`PL(S)` for `PL(X: Integer)`), E2033 for a `var` / `out`
  argument of another type (a Byte, a distinct `type Integer` for `var X:
  Integer`), E2197 for a constant there; in an overload set the same rules
  only rank (E2250, 6.3.1). A constant out of its target's range is E1012
  by one rule (CrossType's ConstOutside: an assignment, an initialized
  declaration, a plain routine's argument, a `for` bound, a `[...]`
  element, an index, a `case` label, a default value, `Exit(V)`, an
  aggregate initializer's elements and fields, a short string's index),
  but not for an argument of an overload set (`PO(300)`), nor a constant
  the fold does not read - a cast inside an operator (`TSub(3) + 10`),
  `Low` / `High` of a static array variable (`A[Low(A) - 1]`) - nor a
  character target (`Ch := #256` is dcc's W1061). Variant-part labels have
  their own check (CheckVariantLabels). The split between E1012 and W1012
  for an integer target is dcc's (PasIntBounds, 2.6.1); a constant typed by
  a cast or an intrinsic (`B := Word(300)`) and a literal above High(Int64)
  are judged for W1012 alone - their E1012 is not reported.
- an untyped pointer dereferenced as the target (`U^ := X`) is E2015
  whatever X is (10.1.2), when U binds surely and no unopened `with` may
  rebind it.
- `@X`, `[...]` and an untyped `U^` on the right of `:=` are judged by
  their own rule (ValueVerdict, 2.6.1) at an assignment only - not at an
  initialized declaration, an argument or `Exit(X)`; an anonymous target
  type (`var P: procedure`), `@` of a routine or a procedural variable, a
  record with an `Implicit` or `Explicit` operator, and a set target of
  `[...]` (its elements against the set's base) get no verdict there, nor
  does a target or an `@` operand whose binding is not sure (a `uses` unit
  missing, the class's ancestry unknown). Under `{$T+}` an `@X` to a typed
  pointer of another base is not judged here.

### 2.5.2 Hint directives (W1000-W1007)
Reported at parity with dcc 37.0 over the probe set
(`tests/fixtures/hintdir`), with these differences:
- *uses dcc makes itself* - a marked class operator (`A + B`, an `Implicit`
  / `Explicit` conversion, `Inc` / `Dec` / `Round` / `Trunc`), the
  `GetEnumerator` / `MoveNext` / `Current` of a `for ... in`, a name in a
  `{$IF}` expression, the abstract method W1020 names - are reported. Not
  reported of them: an operator or a conversion over an operand the passes
  did not type, in a call whose overload no pass settled, for a parameter
  of an open type parameter, and for the elements of an array constructor
  joined to an array (`D := D + [3]`); an operator among several that fit
  the operands alike and are marked differently (no verdict); the
  `Initialize` / `Finalize` / `Assign` operators of a managed record; a
  `{$IF}` name found in a unit only the implementation's `uses` lists
  while the directive stands in the interface.
- *the overload is PasTree's choice.* A name of an overloaded set is judged
  by the routine the passes chose for the call. Where they recorded no
  choice, or weighed an argument they could not type - an expression with
  no type - the name is reported only for the kinds EVERY routine of the
  set carries. (A variable or field of an array type written in place is a
  typed argument: `Printer.GetPrinter(Device, Driver, Port, Mode)` over
  `array[0..200] of Char` buffers reports the deprecated PChar overload dcc
  binds.) And where the typer's ranking differs from dcc's the
  warning follows the typer: a static Char array between `string` and
  `PChar` parameters, a descendant's `override` of one overload against
  the ancestor's set.
- *a directive written on an implementation heading alone*
  (`procedure P; deprecated;` in the implementation, none in the
  interface) is read from a fully analyzed unit and from a `.dcu`, not
  from a LIGHT unit, whose implementation is never parsed. In the declaring
  unit it holds from the end of that routine, where dcc starts at the
  heading's own end (the routine's body is silent either way).
- *the number of rows.* dcc prints a use in a type position, a member named
  through its type and a dispatched call's second message once per
  occurrence, often twice with the same line and text; PasTree reports a row
  once.
- *a unit's row* stands on the name when the token after it is on the
  name's line (dcc gives no column), on that token otherwise.
- *library units compiled from source.* Nothing is reported inside a light
  unit or a `.dcu`; a library unit analyzed in FULL reports its own uses
  like a project unit - dcc says nothing there only because it reads the
  library's `.dcu`.
- `deprecated ''` read from a `.dcu` is `deprecated` (the file does not
  tell them apart, and dcc prints no text then either).

## 03-variables-constants.md

### 3.1.1 A kind that is no type in a type position (E2029 / E2007 / E2005 / E2622)
- judged for the type of a variable, a field, a parameter and an inline
  variable written as a name; an array's element type, a pointer's target
  and a generic argument are not, nor a declaration with a syntax error in
  its span (the parser's recovery), nor a routine named as an inline
  variable's type (dcc's internal error).

### 3.1.3 Inline variables & type inference
- `var X := Expr` / `const C = Expr` in a body and a `for var I := From`
  counter are typed from the initializer at the PROJECT level (CrossType);
  the intra-unit typer still has no ExprType for them. The inference refuses
  rather than guesses: a designator naming a routine that still requires
  arguments (dcc's E2035), a call whose overload selection tied between
  different result types, with or without parentheses, a bare type name (a
  class reference with no named `class of` type), `nil`, and a set
  constructor (an anonymous type) all leave the declaration untyped.
- A literal initializer gets dcc's exact type (LiteralTypeX, probed on both
  compilers): Integer/Cardinal/Int64/UInt64 by magnitude with the sign
  folded, Char for a one-unit string literal, Currency for an exponent-free
  real with at most four fractional digits on a 64-bit target (Extended
  otherwise). An OPERATOR initializer is typed from its operands with the
  4.2.1 rules (OperatorResultX), literals read exactly - `var X :=
  5000000000 + 1` is an Int64. The Currency rule was probed on Win64 only;
  the other 64-bit targets are assumed to share it.

### 3.2.1 True constants
- a section-level `const C = Expr` is typed from its initializer in the
  declared-type pass (BindTypesX), so another unit's `C.ToString` binds; the
  same literal, operator (4.2.1) and intrinsic (4.11.4) rules as 3.1.3
  apply, whether the operands are literals or other constants.
- what PasTree gives a true constant is the type an inline `var X := C`
  would get - dcc's WIDENED answer - not the constant's own type, which dcc
  keeps narrower and which is what a member lookup on the constant sees
  (the spec's 3.2.1 table): an integer constant is sized by its VALUE
  (`100` finds TShortIntHelper, `200` TByteHelper, `Ord('A')` TWordHelper,
  `High(Byte)` TByteHelper - here all TIntegerHelper), a Currency-shaped
  real literal is Currency on Win32 too, `Double(1.5)` is Extended, and a
  folded `not Byte(5)` is a signed value, not a Byte. The integer folder
  (FoldedIntValue) has the value, but the declared type stays the widened
  one; the navigation that results lands on a sibling helper of the same
  family, never on nothing.
- the intra-unit typer types an INTEGER true constant of its own unit (its
  initializer's type, a literal by its value); a text, real or other
  constant stays untyped there and is the project level's.
- a set constructor (`[1, 2]`, `[meA, meB]`) and `nil` give a constant no
  type: dcc's are anonymous, and nothing in PasTree can name them.

### 3.2.2 Typed constants
- an empty `()` for an array constant (`A: array[0..1] of Integer = ()`,
  dcc's E2029) is not reported: the parser cannot tell it from a record
  constant's, which compiles.

### 3.3.1 A variable never used (H2164)
H2164 is reported at parity with dcc for the probed shapes
(local/warnings/probe-b6: 85 programs, both compilers). Narrower:
- a use dcc folds away that is not folded here still counts, so the row is
  missing: a condition over `SizeOf` of a generic declaration, of an
  instantiation named in place or of a variable whose type is written in
  place (the layout walk answers a named type alone here), a typed
  constant under `{$J-}`.
- a `with` target is judged by the member lookup of 5.7 (the last target
  whose type has the name); where a target has no type or a bare name of
  the body is bound to nothing, every target stays used. A member named
  inside `High` / `Length` of an array or a string still reads its
  target.
- `High` / `Length` of a field or an element of the variable whose bound
  is a constant (`High(V[0])` of a static array of static arrays) still
  counts as a use, where dcc says H2164 (spec 3.3.3); `Low` of any such
  designator is no use, as there.
- a variable whose name is written where the analysis bound nothing is not
  reported (an untyped `with`, an unresolved unit); nor is a unit variable
  of a unit with a `{$L}` directive, used or not.
- after an error the cut-off (kept under `DccErrorCut` alone) follows
  PasTree's own first error, not dcc's, and the compile order of the one
  program's closure as read from the source units' `uses` entries; W1010's
  position after an error is not matched (`docs/hints-and-warnings.md`,
  "After an error").
- dcc32's limit of 31 variables is NOT kept, on purpose: for Win32 PasTree
  says H2164 of every unused variable, where the 32-bit compiler stops after
  the first 31 it numbers in a routine (and resumes at the 128th). Each such
  row is dcc64's row for the same source.
- the name of an anonymous method inside a method of a NESTED generic type
  is not probed (`Unit.TGen`1.M<T>.[0]` is, for one level).

### 3.3.2 Name resolution order
- an implementation heading is checked against its declaration (E2037) only
  where the pairing is certain: a routine of the unit that is not overloaded
  (but for a method's bare heading beside overloads that all have
  parameters), neither it nor its struct generic, the heading without
  `overload` and no operator, every compared type a plain name resolved on
  both sides and sure, a default compared only between literals (or the
  same text). An unqualified heading of another parameter type is E2267 +
  E2065 under the same conditions. dcc's E2004 for both halves of a forward
  completed after an E2003 above it is not given.
- the error symbol (an undeclared name entered into its scope, a later
  declaration of it E2004) is kept under `DccErrorCut` alone.
- a program whose main block's `end` has no `.` is read no further here;
  dcc reads on and reports what the text below it holds (`begin end;
  begin Zork; end.` adds dcc's E2003 of `Zork`).
- the declaration rules (CheckDeclRules: heritage, helper targets, `class
  of`, `[weak]`, message ids, `implements`, defaults on a list of names,
  New / Dispose's second argument, `High` of a string type, a constructor
  through Self, an attribute naming a generic's instance) give no verdict
  that rests on a binding read through a unit missing one of its own
  `uses` at any depth (TypeVerdictSureX), nor on a name read in a struct
  - its methods or its declaration - whose ancestry has no source
  (BareNamesSure). dcc stops at the missing unit (F2613); a row PasTree
  could still prove is not given there. The same gate family - the unit,
  the bare names, the type chain; TPasSemaProject.NameBindingSure and its
  siblings - holds back every rule of the 2026-12 coverage batches.

## 04-expressions-operators.md

### 4.1.1 Which operand pairs an operator takes
- the operand-class verdicts of 4.1.1, 4.1.2 and 12.4.1 (and CheckRelation's
  scalar pairs) need every name of the operand bound surely: none is given in
  a unit with a missing or last-segment-guessed `uses` entry (a unit later in
  the clause may declare the name again, 3.3.2), nor over a bare name in a
  method of a struct whose ancestry has no source (an inherited member would
  bind it). An editor host with an incomplete search path is in that state.
- judged by the class of each operand (CheckOpKinds); an operand of no
  class there is not judged: a record (CheckRecordOps' own: not judged
  while one of its declared operators of that name may take the pair, nor
  when an `Implicit` of it meets a string), a Variant, a type name, a
  `reference to` value, a function value whose result is no number,
  Boolean or character (a parameterless one is called and judged by its
  result), a procedure taking parameters, `Self`, a pointer to a character type of one's own, an
  operand typed by an overload choice or of a generic parameter's type.
- a variable whose set or enumeration type is written in place (`var S:
  set of Byte`, `E: (e0, e1)`) is judged by its class alone; the pairs
  that need its type (two such sets, an element against its base) are not.
- the pairs whose code depends on the two types are not judged: two sets
  of different bases, two enumerations, two unrelated classes or
  interfaces, a typed pointer beside an object, an ordinal beside a set of
  another base under `in` (dcc's E2010 naming the element and the base;
  judged only against a `[...]` constructor, CheckInElems);
  nor two procedures compared anywhere but as the source of `:=`, an `if`
  condition or an untyped inline `var` (the code depends on where the value
  goes; beside `nil` or a number it is E2008 everywhere and judged), two
  `[...]` under `*` / `-` (E2015), nor a ShortString beside anything but
  a number, a Boolean or an enumeration.
- a file operand is judged by its class (no pair taken); beside a long
  string or an object it is not (dcc's E2010 names a `Text` as `'Text'`, the
  other file kinds not probed).
- inside an attribute's arguments and an enumeration's own value list no
  operator is judged.

### 4.1.2 Which operand a selector takes
- judged by the class of the base (CheckPostfix); not judged: a type
  name, a property (an array property's base), a function value (it may be
  called), an operand typed by an overload choice or of a generic
  parameter's type, an `inherited` call, a selector inside an `asm` block.
- indices past an array's dimensions index its element (`A[0, 0]` over an
  `array of Integer`, E2016), read through named types and nested
  `array of` rows; not through an instantiated generic array type.
- a class, a class reference, an interface or a record indexed is not
  judged (the default property's E2149), nor what such an index gives
  indexed again (`A[1][2]` over a default property of two parameters is
  dcc's E2035).
- `X.Name` over a name another unit declares - also through parentheses
  and casts to its own type - is not judged: a field's or an unqualified
  global's declaring unit's helpers reach it (4.1.2), and which helpers that
  unit sees is not computed here. That leaves dcc's E2018 unsaid where the
  reach does not hold (a unit-qualified global, a constant, a function
  result of another unit). The members of an active helper that are missing
  (dcc's E2003) are not judged either.
- after a refused `X.Name` in a call argument or a condition dcc reports
  nothing more of the body or loses the statement structure (4.1.2); the
  rows here go on, so a body with two such errors holds rows dcc's does
  not.
- `X[I, J, K]` past the second index is not judged.

### 4.2.1 Result type of an operator expression
- one rule table (OperatorAnswer in PasTree.Sema.Types) serves both typers:
  the intra-unit one inside a body, OperatorResultX at the project level for
  the positions the first leaves untyped - an operand that is a true
  constant or another unit's name - and for every inline-var initializer.
  An operand that Phase 1 bound to a TYPE name (an inherited cross-unit
  member named `Word`) types the operator as nothing and is not judged.
- an E2010 names an operation's value as dcc does (4.2.1's table: `P := D
  * 2` 'Double' on Win64, `Cu + Cu` 'Comp') at an assignment, an argument,
  an open-array argument and a string compared with a number - but not
  the unit typer's string-and-number operator E2010 (`S + (D * 2)` names
  'Extended' where dcc64 says 'Double', `S + (Cu + Cu)` 'Currency' for
  'Comp'); the code is dcc's. An integer operation or an argument for a
  `Pointer` (`P := B + B`, `PP(D * 2)`) is not judged at all (an operator
  for a pointer may be a constant 0).
- the type `var X :=` infers for `and` / `or` / `xor` over a narrow
  SUBRANGE operand is Integer here; dcc's follows neither the hull of the
  operands nor their order alone (`Su and Su2` of two `0..9` ShortInt, `W
  and Su` Word, `X128 and X200` Byte but `X200 and X128` Integer, spec
  4.2.1), so it is not modelled - overload ranking reads such an operator
  as dcc does (OpRangeConv). `-1 and B` ranks as `B and -1` (a SmallInt)
  here, as an Integer in dcc. A constant operand
  adapts to the other operand by its value when it is a literal, an
  integer operator over constants folded as dcc folds it (FoldedIntValue:
  `C + (N + 1)`, `C + (K shl 2)`, `not`, the shifts wrapping), `Hi` / `Lo`
  / `Swap` / `Succ` / `Pred` of one, or a true constant naming any of
  them. Not folded: `SizeOf` of a type other than an integer one, a value
  past High(Int64), a chain of more than 8 constants or 64 nested
  operators. A UInt64 constant expression is folded while its value stays
  within Int64's: `UInt64(High(Int64)) + 1` is a value not held here, so
  an operator over it has no value and its E2099 is not reported
  (`UInt64(High(Int64)) * 2 + 2`, `High(UInt64) + 1`, `UInt64(-1) + 1`,
  `-(UInt64(High(Int64)) + 2)`), nor the W1073 of two constants (spec 4.2.1). A constant expression over a TYPECAST constant is typed by
  the cast here, by its folded value in dcc (`KC + 0` of `KC =
  Cardinal($200)`, `(Cardinal(1) shl 31) - 1` Integer; spec 4.2.1, local/
  cov-exprs-2026-11 tc, tc2) - beside a variable both keep the cast's type.
  The intra-unit typer cannot tell a code-page string declared
  in another unit (UTF8String, RawByteString) from a plain AnsiString-kind
  type it does not see, so those joins are the project level's.

### Integer sign and range warnings (2.6.1, 4.2.1, 4.5, 5.3.2, 10.1.2)
W1012, W1013, W1018, W1021-W1024 and W1071-W1073 are reported at parity
with dcc 37.0 over the probe set (`tests/fixtures/intwarn`; the whole set,
201 programs on dcc64 and dcc32, is the gate of local/warnings/probe-b4),
with these differences - each a row dcc reports and PasTree does not,
unless it says otherwise:
- *two constants compared or combined* (`if K5 < 300`, `128 < -1`, `-1 +
  4294967295`) are judged (4.5, 4.2.1) - but for a constant that does not
  fold here (`SizeOf` of a record, `High` / `Low` of a static array), `Lo`
  / `Hi` / `Swap` of a negative constant, `Ord(#nn)`, and the W1012 of a
  folded value past High(Int64) (`I64 := 18446744073709551615 + 0`).
- *a constant under a sign at the very left* of a comparison or an
  operator: a `-` is read as dcc reads it (`-1 < Sh` W1023, `-2147483648 +
  C` silent). Not judged: a `-` over a Cardinal or a 64-bit operand under
  `=` / `<>` (`-2147483648 = B`: W1021 and W1023 in dcc); the mix of a
  constant under `not` or `+` there that is typed (`not Integer(5) < Sh`,
  `+-1 < C`), or that stands beside another constant; `- -200` beside
  another constant.
- *an operand whose sign is not known here*: an Integer operator one of
  whose operands is a call that is no cast (`(Length(S) - 1) < C`,
  `C + Ord(Ch) * 2`), or an operand the walk did not type; a value an
  overload choice typed (`Max(I, J) < C`, `B := Pos('a', S)`,
  `B := Random(10)`).
- *a constant read by its value that does not fold here* (`SizeOf` of a
  record, a constant naming one, `High` / `Low` of a static array) beside a
  variable: it would adapt by its value - no verdict, where dcc reports what
  the value decides (`B >= Low(A)` is W1022).
- *an arithmetic operator typed as a 64-bit signed value with no 64-bit
  operand* (`C * SizeOf(TRec)`, a Cardinal for dcc) beside a UInt64: read
  by its operands - unsigned when one of them is and they do not widen, no
  verdict when they do not say.
- *W1071 / W1072*: the value of an intrinsic other than `Length`, `High`,
  `Ord`, `Abs`, `Succ`, `Pred`, `Trunc`, `Round`, `Sqr`, `Hi`, `Lo`,
  `Swap` - and `Swap` of a Byte (a 'signed 16-bit integer' in dcc) or of a
  64-bit value; a value an overload choice typed (`B := Random(10)`, `B :=
  Pos('a', S)`); the element of a for-in over an enumerator's `Current`,
  over a `[...]` written in place or over a set whose type is written in
  place (`var S: set of Byte`); a target of an in-place subrange type (it
  has no name to print). The value of `and` / `or` / `xor` is read in the
  cover type of 4.2.1 - a subrange operand and a constant past the other
  operand's type included (`B := Su and Sh`, `B := B and 300`).
- *W1012 / E1012*: a constant typed by a cast or an intrinsic is judged as
  one read by its value is (`B := Word(300)` is E1012, with the option off
  too). `High(UInt64)`, a literal past High(Int64) and `UInt64(K)` of a
  negative K (`I64 := UInt64(-1)`) are read, but no other typed constant
  of a value above High(Int64) but `UInt64(<literal>)` - a named one
  (`KBig = $FFFFFFFFFFFFFFFF`), a folded
  operator (`not UInt64(8)`, `UInt64(3) shl 62`): the fold holds no value
  past High(Int64), so their W1012 into an Int64 and the E2099 of an
  operator over one (`(not UInt64(8)) + 9`, `High(UInt64) + 1`) are not
  reported.
- *W1013*: a dynamic-array or class-reference target is not judged (dcc:
  E2010 for both).

### 4.8 `@` of what is no variable (E2036)
- a method reached through `with` (`with O do P := @M`) and an overloaded
  method are not reported, nor a bare `@CM` inside a class method declared
  `overload`; the binding must be sure (every `uses`
  resolved, none by a guess at its leaf name, the class's ancestry known) -
  of the operand and of `Addr`, `Read`, `Write`, `BlockWrite`, `Str`, `Inc`,
  `Dec`, `Include` and `Exclude` alike.

### 4.10 Type casts

Value casts (E2089) and casts written to (E2064):
- E2089 beyond a real to an ordinal is judged for a cast of a VARIABLE, a
  field or a parameter declared with a named type (CheckCastKinds): a
  constant, an expression or a function's result as the operand, a type
  written in place (`S: set of Byte`), a procedural type, a Variant as the
  target, a record with an `Explicit` or `Implicit` operator, an array of
  characters and a generic parameter get no verdict.
- a cast on the left of `:=` or in `Inc` is judged the same way
  (CastNoVariable): over two scalar types of a variable declared with a
  named type; a string, a record, an array or a set on either side is not
  judged (dcc's E2089 for `Integer(R) := 1` of a record of another size is
  not reported).
- sizes are compared only where the layout is known whole: a type holding
  `[Align(N)]` - on a record type, on a field, on an array type (which dcc
  ignores) - and one holding `Real` (6 bytes under `{$REALCOMPATIBILITY
  ON}`, which PasTree does not track) get no size verdict, nor does a cast
  between `Real` and another real on the left of `:=`. Neither is
  modelled by the layout walk itself: `SizeOf` of such a type, in a `$IF`
  too, is the size without them.
- a type or a variable whose binding is not sure (as 4.8) gets no verdict.

Casts between pointers and whole numbers (W1076, W1077, W1048), implemented
with the option on, all three off by default. Rows dcc says and PasTree does
not:
- an enumeration of a unit with no text (a `.dcu`) cast to or from a
  pointer for a 32-bit target: its size, which decides between W1076 and
  W1077, is its values' and `$Z`'s at its declaration.
- a pointer value the analysis gives no named type (an `@X` under `{$T+}`).
- `not X` of an X narrower than 4 bytes as the value.
- a type nested in a GENERIC type.
- W1048 where no cast between a class and a pointer or number is written -
  most of its rows in working code: a class instance passed or assigned
  where a `Pointer` is taken (`List.Add(Obj)`), a cast to a record type
  (`TVarData(V)`, `TMethod(E)`), a cast of an untyped parameter, a cast to
  an unrelated class.

### 4.9 Type-test & type-cast operators (`is`, `as`)
- a type name on the right of `is` ends that operand (`O is TFoo and C` is
  `(O is TFoo) and C`), any other operand follows the precedence table - and
  which names are types is not known to the parser, so a NAME-SHAPED operand
  (an identifier, a dotted chain, type arguments) is taken for a type. dcc
  compiles one shape that groups otherwise: a name-shaped VALUE whose
  overloaded operator yields a class reference - `O is R and C` with R a
  record variable (or a parameterless function returning one) and a `class
  operator LogicalAnd(...): TClass` is `O is (R and C)` for dcc, `(O is R) and
  C` in the tree. Written `O is (R) and C` or `O is RA[0] and C` it parses as
  dcc groups it (dcc64 37.0, probed 2026-09-26).
- `as` / `is` are judged with a type name on the right only; a GUID-less
  interface's name as an argument is E2232 only where the call's head binds
  a routine of the source - under an undeclared routine (dcc's E2232 beside
  its E2003, `Supports` with no SysUtils) only the E2003 is reported. An
  interface declared with any bracket counts as having a GUID, though dcc
  may drop the bracket's items as attributes (14.1.1).

### 4.11.3 OLE named arguments
- `Name := Value` in an argument list is taken as a named argument whatever
  the callee: the parser wraps it (nkNamedArg) and the resolver never looks
  the name up. dcc accepts the form only on a `Variant` / `OleVariant`
  callee and reports E2003 on the name elsewhere (a class or interface
  method, a statically typed dispinterface, a plain routine). E2166 (an
  unnamed argument after a named one) is not reported. A lost diagnostic,
  never a false one.

### 4.11.4 Result types of the value-returning intrinsics
- the result rules are implemented in both typers from the spec's probe
  table, with these edges left out: `Ord` of an enumeration or subrange
  reads its range from bounds and values the integer folder reads (`0..N *
  8000` is Word) - one it cannot (`SizeOf(T)` of a record or another
  non-integer type) leaves the range unknown and `Ord` Integer;
  `GetTypeKind` is typed at the
  project level only (System.TTypeKind is a real declaration the intra-unit
  typer cannot see); `Slice` stays untyped (it is legal in one position only,
  where its type is never read); the intra-unit typer gives `Pred` /
  `Succ` of an enumeration subrange bounded by ANOTHER unit's value the
  subrange, which the project pass then types as its base.
- a VALUE-taking intrinsic whose argument resolved to a TYPE NAME (a member
  named `Word` bound to the builtin, the CheckAssign mis-binding case) types
  as nothing rather than as that type.
- `Ord`, `Hi`, `Lo` and `Swap` of a constant are Integer for every argument
  dcc folds (one rule, ConstExprKind: `Ord(High(Char))`, `Swap(Byte(5))`,
  `Hi(N * 300)`) - the answer `var X :=` infers; as an overload argument it
  is read by its value (`F(Ord(High(Char)))` takes `F(X: Word)`). The unit
  pass sees only its own unit's constants; another unit's are the project
  level's. An argument the rule cannot type (`High` of an expression it
  has no type for) is no constant.

### 4.11.5 The kind of an intrinsic's argument, and its count
- an argument of an intrinsic of the spec's table (`Ord`, `Length`, `Reset`,
  `Val`, `Include` ...) whose category the slot refuses is E2008, the first
  such argument only; a count below the table's minimum is E2035 (`Copy(S)` /
  `SetLength(S)` only over a string), `Reset(T, 1)` of a Text or a typed
  file E2034, `Str` with a precision over a non-real value E2034. Not judged:
  an argument typed loosely or by a binding not sure, a set constructor, a
  named string constant (it may be one character), a procedural value, a
  record whose binding is not sure, that declares an `Implicit` or that a
  helper is active for, and a call under an unopened `with`. The string of
  `SetLength` / `Delete` and `Insert`'s destination that is no variable
  (a literal, a true constant, an expression, a call, a character, a
  character pointer, a character array, a Variant) is E2197; a typed
  constant is not judged there (the J switch decides).
  System routines that are no intrinsics (`Move`, `IOResult`, `Flush`)
  are not counted in a program without a `uses` clause, nor is `Slice`.
- dcc ends a routine's body at `Str`'s E2034; PasTree goes on, so a later
  error of that body is a row dcc does not print.

## 4.12 Operator overloading (cross-reference)
- an operator on a record operand is typed by the `class operator` it
  calls (RecordOperatorX, 9.3.1): the arithmetic, logical and unary ones,
  and the comparisons and `in`, whose result need not be Boolean (4.5); the
  unit's own typer leaves them to the project's. An operator no operand
  record declares under its name and arity is E2015 (`P = P2` for a record
  with no `Equal`, `R + R` beside an E2517 `Add(A: TR)`; CheckRecordOps);
  so is one every declared candidate of the name surely refuses (`R + 1`
  beside only `Add(TR, TR)`). Not reported: one a candidate may fit (an
  operand or parameter type not known), one with a Variant operand, one on
  a record a helper is active for, one where a record's `Implicit` meets a
  string (`S + R` for an Implicit to string compiles - the operand's type
  decides, spec 9.3.1), and an arithmetic operator on a
  class or interface operand (E2015). Best-scoring overloads that disagree on their result
  type leave the expression untyped.

## 05-statements.md

### 5 (introduction) An error ends the construct
- what dcc leaves unsaid after an error is cut in two places. On the
  DEFAULT output, within the construct that error ends only: a parser
  `E2066` after a syntax or lexical row inside its own statement, `E2599`
  / `E2169` after a syntax error in the type's HEAD (from its first token
  to its body's first; an error in an earlier member does not count), a
  second `read` / `write` accessor's `E2168` after an error in the same
  property, and the E2003 a forward ancestor's `E2086` or an
  `inherited` outside a method's `E2075` replaces at the same name. Under
  `DccErrorCut` alone: an assignment's `E2010` beside another error of its
  statement (to the token after its last), an E2003 at or after a syntax
  error of its declaration, `E2291` after a resolution clause that did not
  parse, and the error symbol (3.3.2).

### 5.4.1 Inline `if` expression
- the branches are unified by the spec's rule in both typers, two classes
  in their nearest common ancestor at the project level (the intra-unit
  typer leaves two different classes to it); a pair the rule leaves open -
  a real THEN branch with an integer ELSE literal, two unrelated string
  kinds - is untyped (an Integer and a Double variable are E2010 in dcc
  either way).
- the condition's E2012 is the statements' check (CheckCondition); a
  condition the project level re-types inside a `with` body
  (RecheckWithBodies) is re-checked only when it is a statement's own.

### 5.5.1 / 5.5.3 The for counter's warnings, the zero-times loop (W1015, W1019, H2135)

Implemented with the option on (`docs/hints-and-warnings.md`). Every item
is a row dcc says and PasTree does not, unless marked.
- `E2250` for a loop counter passed to a `var` / `out` parameter of an
  OVERLOADED routine is not reported; where an overload was chosen the
  W1015 dcc64 prints beside its error is said. (The rule is the overload
  choice's - a counter is no candidate for a `var` parameter - and dcc32
  does not always print the W1015.)
- `for GE := ga to gb` over a variable of an enumeration written in place
  is dcc's `E2010 Incompatible types: ':2' and 'Integer'`; not reported.
- W1015: a callee no pass settled (one of several overloads, the result of
  a call that returns a procedural value) and a compiler routine outside
  the probed list (`FillChar`, `Move`, `Val`, `BlockRead`, `BlockWrite`,
  `Initialize`, `Finalize`) say nothing.
- H2135, both halves: a bound or a condition over `SizeOf` of a type that
  is no fundamental one (`SizeOf(TE) + 1 to SizeOf(TE)`); a `while` loop
  standing in a branch whose condition is such a constant is withheld.

### 5.5.2 `for … in` (for-in loop)
- an untyped `for var E in C` element is typed from the collection at the
  project level only (arrays incl. `TArray<T>`, strings, sets, and a
  class/record/interface's `GetEnumerator` result's `Current` property); the
  intra-unit typer still has no ExprType for it.
- the enumerator pattern's E2431 (a public GetEnumerator, MoveNext of a
  Boolean type, a Current property) is not judged over a collection typed
  loosely (an open generic type, an overload choice), a missing
  GetEnumerator not where the type's ancestry is not all known, and nothing
  after a GetEnumerator that is a procedure (dcc crashes on it) or whose
  enumerator is not typed.

### 5.6 Flow-control statements
- every E2126 is reported; dcc stops the compilation at the first.
- E2127 is checked for a `try` statement and for a block declaring an inline
  variable of a managed type (written, or inferred where the type is sure);
  dcc's third case, a for-in whose enumerator has a destructor, is not.
- Break / Continue / Exit in an unopened `with` body (the binding a guess)
  are not judged.
- a used unit's own `Exit(X: Integer); overload;` hides the intrinsic,
  which does not join its set: a bare `Exit;` is E2250 (6.6.1 below);
  without `overload` it is E2035.

### 5.7 The `with` statement
- a value of a function type as the target is called and its result is
  the scope (named types, `of object`, `reference to`); for a function
  type written in place (`G: function: Integer`) the result is not typed,
  so the target is an untyped one - no E2018 for a simple result, and
  nothing reported in its body. A function type with parameters opens its
  result's scope here; dcc's `E2035 Not enough actual parameters` at it is
  not reported.
- the write rule behind `with (R) do X := 1` (E2064, a write into a part of
  a value) is judged at an assignment's target only: a value passed to a
  `var` parameter (dcc: E2197) or to `Inc` / `Dec` (E2064) is not refused,
  and neither is a write into a `const` parameter's record (E2064).
- the intra-unit resolver opens only member sets it can see in its own unit;
  a target of a cross-unit type, or a same-unit type with a cross-unit
  ancestor, is completed by the project pass. Navigation before the project
  pass has run therefore sees a subset.

### 5.8 Flow analysis of a body (H2077, W1035, W1036, W1037)

Implemented with the option on (`docs/hints-and-warnings.md`). Every item
below is a row dcc says and PasTree does not; the probes are
`local/warnings/probe-b8` `x_*`. The reverse happens in one place, on
purpose: dcc judges the 31 heaviest variables of a body and PasTree every
one, so in a body past that limit PasTree reports rows dcc is silent
about (each one dcc's own once the body is cut down to the variable).

- **A body with a label / `goto`** is judged (the jumps are followed).
  Not said: what is unassigned at a label that only a jump back reaches
  (`goto M; L: Use(V); Exit; M: if C then V := 1; goto L;` - dcc: W1036
  at the read); what the second reading adds in a main block or an
  initialization part (dcc: at the `end.` line); a dead store before a
  jump is not followed into what its right side read (as dcc: the cascade
  stops at a jump); what is unassigned after an `Exit(E)` that stands
  right before a label.
- **A body with an `asm` statement** is judged as the 32-bit compiler
  judges it: the statement falls through and a variable it names is not
  judged.
- **A variable of a type parameter `T`**: a member of it is not followed
  (`W.Free` over an unassigned `W: T` with a `class` constraint is W1036
  for dcc); what the right side of a dead store of one reads is not said.
- **H2077**: an in-place store through a cast outside the probed rule - to
  a distinct type of more bytes (`type Integer` over a Byte), over a
  subrange or a character (`V := Char(Ord(V) + 1)`), under parentheses
  around the cast, `Inc(Integer(V))`; the stores feeding a dead right side
  whose call-or-not is not known here (a property not read to its getter,
  `Pos` for the 32-bit compiler - a matter of what dcc32 inlines); stores
  inside a branch of a condition that may be a constant (one that names no
  variable, field or call and is not folded here; `Length` of a string is
  a run-time value).
- **W1036**: a read after an `Exit` in a loop outside the probed places -
  in a `repeat` whose following statements assign the variable, in a `for
  .. in` over a dynamic array (dcc: at the `for` line), under a branch of a
  `repeat` / `for` (no verdict on what is unassigned there); the element
  of a `for .. in` over a collection whose type is not known here (a set
  constructor); a variable assigned in every branch of a `case` whose
  labels the checks did not read; a `goto` into a nested `begin .. end`
  over the inline variable it declares (dcc: at the main block's `end.`
  line, as for a jump over a top-level one).
- **H2077 / W1036 and the optimizer**: a later statement computing the
  same subexpression keeps the read of a dead store's right side (5.8.3),
  modelled for the statements after the store in its own list. Not
  modelled: a part shared with or inside a loop (dcc reports those reads
  at the routine's `end`), and dcc's odd keeps (`I := PA - PA` over a
  PAnsiChar into an Integer; `C := UpCase(C)`, an inline RTL call kept).
- **W1037**: of two loops that reach one read from outside their
  statements dcc reports each at its `for` line, PasTree the last; a row
  dcc prints twice (a read inside a later loop, a body with `Continue`, a
  loop inside a `while`) is said once.
- **No verdict by design**: a variable passed to a callee no pass settled
  (an overload not chosen, a procedural value, a late-bound call), written
  to a property whose setter cannot be read, cast to a record or array
  type, the Self of a helper call.

## 06-routines.md

### 6.2.5 The count of arguments against one routine
- a method, a nested routine or one named through its unit, not overloaded,
  is E2034 / E2035 with more arguments than parameters or fewer than the
  ones with no default - only when every argument a parameter takes surely
  converts to it (dcc's E2010 comes first) and the receiver's type is sure.
  Not judged: a generic or varargs routine, an open-array parameter, an
  untyped or helper receiver, a call under an unopened `with`, a bare name
  in an expression (`I := F`), a procedural value or event, a default array
  property's call.

### 6.2.6 Open array & `array of const` parameters
- `P(1..3)` is no range for dcc: the constant `1` is E2192 at the `..`,
  whose E2029 goes (an argument is judged at the token after it). Reported
  so for a plain routine's open array; a procedural variable's (`V(1..3)`)
  keeps the E2029, and so does an argument's other verdict at the cut
  (`P(I + 1 ..3)` is dcc's E2010). dcc skips the rest of the block after
  such a cut; PasTree goes on.

### 6.1.2 Forward and interface declarations never implemented (E2065)
- CheckUnsatisfied judges by name, not by parameter list: any heading of
  the name completes the declaration, so an overload left without a body
  beside an implemented one is not reported; the E2065 after a heading of
  another parameter type is CheckHeadingDiffers'. A method repeated with
  the same parameters (E2252) is unpaired whatever bodies the name has,
  and an `external` with no library is E2065 in a module that links no
  object file (`{$L}`). Not judged: other `external` and `abstract` routines, an
  interface's methods, a light unit, a text other than `.pas` / `.dpr`
  (a compiled unit's), a module with a syntax error or read in part, the
  methods of a module where a body is qualified by a name that is no struct
  of it (an alias, `TA = TC; procedure TA.M`), and a declaration whose
  heading holds an error.

### 6.3.1 The `overload` directive
- two routines with one parameter list are E2004, `overload` or not
  (CheckDeclRules' CheckOverloadTwins), only where every slot's type resolves - an inline
  `array of` slot, a type parameter or an unresolved type leaves the pair
  unjudged. The same pair of members of one struct is E2252 (E2301 for
  conversion operators of one result) under the same slot rule; the E2252
  sits at the later member's name where dcc puts it after the heading - on
  the next line when no directive follows.
- E2254 / E2267 (`overload` missing) are judged on the declarations of one
  scope. An implementation-section header without `overload` that matches
  none of the interface's declarations exactly is taken as the completion
  of the nearest one (CompletionOf's best slot match), so where dcc reports
  the E2267 / E2254 at that header PasTree reports it at a later header of
  the name - an interface `D(X: Integer)` with `D(X: string)` then `D(X:
  Integer)` in the implementation: dcc at the first, PasTree at the second.
- E2250 (no candidate takes the arguments) is reported where the whole set
  is read: the routines of the unit-level name the bare call's search meets
  (only in a unit whose every `uses` entry is bound), a unit-qualified
  call's own unit, or a method's set - its struct's routines and, while
  they say `overload`, the ancestors', a helper of a type with no members
  of its own (the string helper's `S.Replace('a')`). Not judged: a set
  with a generic, untyped, `var` / `out` or array parameter or a
  constructor (`UniqueString(I)`), an argument that is no plain typed value,
  a level a helper is active for, an override, a generic struct, and a
  call without parentheses in an expression (`S := S.Substring`).
- E2251 (two candidates best alike, spec 6.3.8) is reported over the same
  whole set, constructors and open-array parameters included, for
  arguments that are literals, nil, plain typed names, elements, a call's
  value typed surely and a `[...]` of those; the call still binds to the
  candidate the scores pick. A nearer level's candidate with the written
  arguments' parameter types hides the farther one and is no tie. Silent
  where dcc reports (the probes with `=~` rows in
  `tests/fixtures/speccov-g3/known.txt`):
  - ties the ranking does not model: a Variant between its scales (a
    number and a string, an enumeration, a Boolean, a dynamic array),
    Currency beside Double for an integer or beside Single for a real
    literal, a ShortString or an AnsiChar for AnsiString / RawByteString,
    two `Implicit` records through lossy parts, a record's two result
    conversions, `[]` between a set and an array or beside `array of
    const`;
  - sets not judged: a generic method (type arguments written or
    inferred), an override in a level, a call through another unit's
    name;
  - arguments not judged: an operator, a cast, a dereference, a function
    or a method named without parentheses, a named array;
  - other positions: a name with no argument and no parentheses (`D4;`,
    `I := D7`), a property's accessor with two fitting overloads (dcc's
    row at the property), an overloaded routine passed for a procedural
    parameter of an overloaded callee.
- a Boolean EXPRESSION (`True`, `I > 0`, `Bo and Bo2`, `not Bo`) against
  overloads for Boolean, ByteBool, WordBool and LongBool is dcc's E2251
  (spec 2.2.2: only a variable picks its own overload); the ranking takes
  the Boolean one as exact for any Boolean argument and reports nothing.
  Telling the two apart is the argument scorer's question (ArgScore), left
  for an overload batch of its own.
- which declaration an implementation header completes is decided by
  parameter modes and type identity as far as the unit itself can follow
  it (plain aliases declared in the unit). A type named through another
  unit's alias is compared by name: an `overload` header spelling one so
  completes the one declaration all of whose other slots match, and
  stays a routine of its own when two are as likely (the resolver's
  CompletionOf).
- overload resolution ranks each argument's conversion by the
  type-conversion rules (ConvRank, TSemaConvView - spec 6.3.1's tables);
  a tie goes to the first candidate. A tie between candidates with DIFFERENT result types
  is recorded (CrossType's LAmbig) and refuses inline-var inference from the
  call, but the call node itself still carries the first candidate's type.
  A few corners are decided rather than scored: a scalar argument (integer,
  float, Boolean, Char, string) rejects a class, interface or class-reference
  parameter, an enumeration and another scalar reject each other, and a
  one-character literal - a Char constant, in parentheses and as both
  branches of an inline `if` too, never the joint `#13#10` - scores a Char
  parameter above a string one and a string one above AnsiChar (both passes
  type literals `string`). An anonymous-method literal or a procedure
  designator rejects a non-procedural parameter, two distinct records (no
  conversion operator) reject each other, and so do an array and a record,
  class or interface. One type under two seeded names (Integer / LongInt,
  Char / WideChar, PChar / PWideChar, a native integer and its sized twin),
  and a weak alias and its target, are an exact match - the unit pass chases
  aliases declared in the unit only. A call whose every arity-fitting local
  candidate is rejected stays untyped in the unit pass. Both scorers share
  these rules (Sema.Types: ArgShapeRejects, ArgCatRejects, ArgStructRejects,
  IsCharLiteralExpr, CallArgCount). Other non-assignable scalar pairs (a Boolean argument for a
  Cardinal parameter) are scored 0, not rejected. A
  distinct alias (`TId = type Integer`) is still only "assignable" from its
  base, so it wins over an overload the argument fits no better, not over
  an exact one. A `[...]` argument (set, open array or dynamic array
  constructor) rejects a parameter it cannot be passed to - a string, a
  scalar, a pointer, an enum, a class, an interface, a class reference, a
  procedural type - so it picks the open-array, set or dynamic-array overload
  in either declaration order (dcc32 37.0 probed); a record or Variant
  parameter is still only scored. An open-array parameter is scored by its
  element type, `array of const` by System.TVarRec (6.2.6; both scorers
  share OpenArrayArgFit): an array of exactly that element fits - one whose
  type is written inline (`var A: array of string`, an open-array parameter
  passed on) read off its declaration - below a parameter of the argument's
  own type, and an array of another element or one value of another type is
  out; a value of the element type itself (a one-element array only when it
  is a variable) gives no evidence. A `[...]` fits as its worst element does
  (6.3.1; CtorElemFit, on a doubled scale whose odd steps are a dynamic
  array's): `array of const` takes any element a TVarRec holds just below an
  exact match, and is out for an enumeration, a record, a set or a static
  array (E2150); `array of T` ranks above it only when every element is
  exact for T (a Char value for string too - though not an AnsiChar for
  AnsiString, which dcc counts exact as well), and one element merely
  assignable to T gives no evidence, which leaves `array of const` the
  better, as dcc has it. A dynamic array of T (`TArray<T>`, a named `array
  of T`) ranks each element a step below the open array of T: an exact one
  above `array of const`; an exact constant other than a string or a
  character - one dcc reads by value (ConstExprKind's sckValue: a number,
  True, a true constant, an enumeration value, an operator or an intrinsic
  over constants, `[Low(Integer)]`), or a class name - below it, with no
  evidence - dcc ranks it above a conversion, but every integer literal is
  Integer here, so that step would take `TArray<Integer>` for
  `[5000000000]` (dcc: `TArray<Int64>`) and for `[1]` beside `array of
  Byte` (dcc: the open array), and is left out: `[1]` beside `array of
  Int64` takes the first declared (dcc: `TArray<Integer>`). A typecast,
  Default, Ptr and `nil` are values of their type (sckTyped), exact:
  `[Integer(5)]` takes `TArray<Integer>` over `array of const`. Completion
  tells a constant by its shape alone (IsConstValue: a literal, a true
  constant, an enumeration value, an operator over those), so there an
  intrinsic call (`[Low(Integer)]`) is a value and a true constant
  initialized by a typecast a constant. Between two typed arrays
  the scorers rank no conversion against another, so when neither is exact
  the first declared wins: `[B, B, I]` for `array of Byte` / `array of
  Integer` (dcc: Integer, the worst element's conversion is better), `[1,
  'b']` for `array of string` / `array of Variant` (dcc: Variant - the
  string one is out, which the scorers do not prove), `[B]` for `array of
  Int64` / `TArray<Integer>` (dcc: the open array - a widening ranks above
  a dynamic array's) and `[I64]` for `array of Integer` / `TArray<Integer>`
  (dcc: the dynamic array - a narrowing ranks below it). A bracket against
  a set parameter is not scored, though dcc ranks it by the elements too
  (6.3.1). A bracket in parentheses (`R(([1, 2]))`) is a set constructor
  and fits no open array, `array of const` or dynamic array in either
  scorer (IsParenthesizedCtor), so beside a set overload the set one is
  taken, as dcc has it.
  A literal is typed as itself here - an integer one Integer, a real one
  Extended - and so counts exact for that type, where dcc ranks a constant
  a step lower: `[1]` takes `array of Integer` over `array of Byte` (dcc:
  Byte) as `F(1)` takes F(Integer) over F(Byte), `[5000000000]` `array of
  Integer` (dcc: Int64), `[1.5]` `array of Extended` over `array of const`
  (dcc: const); and `nil` is no exact match for Pointer (dcc: `[nil]` takes
  `array of Pointer` and `TArray<Pointer>` over `array of const`).
- the completion overlay picks a call's overload by the project's rule
  (`TPasSemaProject.ArgFitX`, `OpenArgFitX` for an open array, the
  cross-type scorer's verdict per argument), arguments and parameters
  typed in project space, a `[...]`'s elements too (`CtorElemX`): the unit
  pass cannot see another unit's types, nor a category for an alias of
  one - nor the element of an instantiation, so it leaves a `[...]` for
  `TArray<T>` to the cross-type pass.
- a bare routine name in a value position - a member qualifier, a `with`
  target or an inline initializer - means the overload that needs no
  argument (6.6.1): one with no parameters, else one whose parameters all
  have defaults; a method's set on the qualifying or enclosing type and its
  ancestors, a unit-level routine's set across the units its search meets.
  The same holds for the value a statement reads - the condition of an
  `if`, a `while`, a `repeat` and an if-expression, a `case` selector, a
  `for` bound, an index.
  The same rule is NOT applied in other value positions (an argument, a
  parenthesized name, a set element), where the first-declared overload
  still wins.
- the argument-count check measures a bare call against every used unit's
  routines of the name whether or not the set found first says `overload`
  (dcc stops at a set without it, and admits a later routine only when it
  is overloaded itself - E2250). Only System's and SysInit's routines follow
  the rule; for a used unit the check stays lenient, so `F(1.5)` beside a
  plain `F(D: Double)` of a used unit and the unit's own `F(X: Integer);
  overload;` is not reported.

### 6.3.3 A constructor named through Self (E2382)
- not judged in a class helper's method, in an `asm` block, under a `with`
  target whose type is not surely bound, and for a name that is the first
  segment of a longer designator (`Create.Free`).

### 6.4.1 Inline calls that are not expanded (H2443, H2445)

Implemented with hints on (`docs/hints-and-warnings.md`). dcc's decision
hangs on another unit's body and on the order units were compiled in; a row
is said only where both are certain. Rows dcc says and PasTree does not:
- every call of an inline routine of a unit read for its interface alone -
  in light mode all library callees (`MessageDlg`, `Point`), and any `.dcu`.
- a callee whose body holds a name the analysis bound to nothing, a `with`,
  `inherited`, a cast to another unit's type, an anonymous method, a local
  `const` / `type` section, a member of a generic type's instance; an
  overloaded callee whose implementation is not told apart by its
  parameter types.
- an inline class operator the compiler chose among overloads (two `Add`
  of one record), and every conversion it adds itself: `Implicit`,
  `Explicit`, `Inc` / `Dec`, `Trunc` / `Round`. A binary or unary operator
  over a record that declares ONE operator of that name is reported
  (`TRec.&op_Addition`).
- a missing unit that only the type of a VARIABLE or typed constant the
  body touches brings in: dcc needs it for a value computed in that type
  or a literal stored into it (`GSet := []`, `GCls := nil`, `GSet + G2`,
  the copy of an enumeration variable) and not for a copy, a comparison or
  an index - missing, it withholds the row. (The routine's own types, a
  called routine's result and parameter types and a field's or property's
  type are read: `TFont.GetStyle` needing `System.UITypes` is reported.)
- two units missing where the order between them is not known: a unit
  needed through a value's class (`Obj.Free`) or through a nested inline
  call's types beside any other.
- a caller and a callee whose units use each other through any chain.
- a nested inline routine's body two levels down is not followed by the
  incremental path (a change there leaves the outer caller's row as it was
  until the caller or the middle routine changes).

### 6.6.1 Procedure/function pointer types
- a call statement of a bare designator whose set has nothing callable
  without arguments (`Foo;`, `M;`, `C.M;`, `N;`, `inherited M;`) is E2035,
  E2250 for a set that says `overload`: a unit-level set as CheckCallsRange
  gathers it, a method's up the ancestry, a nested routine's in its scope.
  Not judged: an unbound name, a unit-qualified one (`U.Foo;`), a call in
  an unopened `with`, a generic or varargs routine, a method set with an
  ancestry that does not resolve, one a helper's routine of the name joins
  (it may fit), and a constructor called on a class (`TC.Create;`, dcc's
  E2035) - the name binds to a parameterless ancestor's `Create` the class
  hides.
- a routine's name as a value (CheckRoutineValue): `N := Twice;` (E2035)
  and `N := Proc;` (E2010 naming 'procedure, untyped pointer or untyped
  parameter') are judged on an assignment's right side and a binary
  operator's bare operand, for one routine alone: not an overloaded one,
  a builtin, an override (its parameterless overload may sit in the
  ancestor), a generic one; and not where the target is procedural or of
  no known type. An argument (`P(Twice)`) is not judged.
- an overloaded METHOD named for an `of object` target with no overload of
  the target's signature in its set (`MI := D.M`, dcc's E2010 / E2009) is
  judged by the first declared method, when that one has the target's
  parameter count; with another count (dcc: E2010 or E2009 by the first
  parameters) nothing is reported. Not judged either: a `reference to`
  target (dcc's E2010 naming 'Procedure of object'), a method named
  through its type (`PI := TD.C`), and the argument of an overloaded
  callee (`Ov(D.M)`, dcc's E2250).
### 6.9 Nested routines
- E2094 is judged where E2555 is: a nested routine as an assignment's whole
  source or as a bare argument whose parameter is read. Against an `of
  object` type (dcc: E2009) and for a nested function whose result is the
  procedure type (dcc: E2010) nothing is reported.

## 6.10 Inline assembly (`asm … end`)
- where an asm body ends is decided by the preprocessor, which knows the
  live branches (F26): only live text switches the mode, dead text is
  scanned as Pascal even inside an asm body, and the mode runs on through
  an include, as dcc does. `TPasLexer.Tokenize` used on its own - no
  preprocessor, as `ParseExpressionText` and a highlighter without a model
  use it - still guesses: an `asm` opened in a conditional branch is closed
  by that branch's `$ELSE`, and a dead `asm` or `end` switches the mode.
- the Pascal names of an asm body (6.10, TPasParser.ParseAsmBody) are
  bound, but which words they are is read without the target platform: the
  64-bit registers (`RAX`, `R8`, `XMM8`...) are taken as reserved for both,
  so a Pascal name spelled so in Win32 asm is not bound. A name the
  analysis cannot bind is not reported (dcc says E2003): the words of an
  instruction are told apart by its shape, not by BASM's grammar. In `A.B`
  the plain reading of `B` (no member `B` in `A`'s type) finds this unit's
  scopes, the used units, System and SysInit - not an inherited member of
  another unit's ancestor.

## 07-strings.md

### 7.1.3 `ShortString` / `string[N]`
- a cast to an in-place `string[N]` (`string[10](S)`, dcc's E2029 at the
  `(`) is not reported: the expression routines read it.

### 7.1.2 `AnsiString` (with code page)
- `AnsiString(codepage)` declarations parse via the
  generic call-selector path (an nkCall in type position); there is no
  dedicated AST shape for the codepage clause.

### String and character conversion warnings (7.3.2, 4.7, 4.10, 2.4.1, 2.2.3, 7.1.3, 7.2.1)
W1014, W1044, W1050, W1057-W1064 and W1068 are reported at parity with dcc
37.0 over the probe set (`tests/fixtures/strconv`) and over 37 library
units compiled with their own `{$WARN ... OFF}` blanked (682 rows of dcc's,
682 shared, none of PasTree's alone), with these differences - each a row
dcc reports and PasTree does not, unless it says otherwise:
- *a user conversion* is judged through the ONE operator that takes or
  gives a string type (`RA := U`, `U := RA`, `TRA(U)`, `string(RA)`, a
  record operand of `+` or a comparison, a record's own `Add` / `Equal` /
  `LessThan` ...). Not judged: a record with several such operators on
  the side asked (`Implicit(const S: AnsiString)` beside `Implicit(const
  S: UTF8String)`, or beside one taking a Variant) - which one dcc picks is
  not stated; several operators of one name (`Add` twice); a record's
  operators other than `+` and the comparisons (`Subtract`, `Multiply`,
  the unary ones); a record that declares `Explicit` alone as the
  ARGUMENT of a cast to a string type (`string(RE)`; `TRE(U)` is judged).
- *an array property's index arguments*, a generic method called with
  written type arguments and the elements of a `[...]` for a dynamic
  array are judged (7.3.2). Not judged: a default array property declared
  more than once (overloaded by its index parameters); a `[...]` in
  parentheses.
- *a guessed overload is no verdict.* A call bound among overloads with an
  argument the walk did not type or with a character constant typed by a
  cast (`F(S, AnsiChar('/'))`) reports neither its arguments' conversions
  nor its result's; so does anything inside a `with` whose target is
  untyped.
- *types with no class:* a `type AnsiString(N)` whose N is no constant
  PasTree folds; a character subrange whose low bound is not read (a bound
  bound in another unit through anything but a true constant or a type);
  the value of `Succ` / `Pred` over a variable of a subrange written in
  place.
- *a static array of characters as an operand* of `+` or a comparison is
  judged by the rows of 4.7. Not judged: an AnsiChar array whose length
  is not a range of constants (`array[Boolean] of AnsiChar`, `array[TEnum]
  of AnsiChar`) beside a short string, an AnsiChar or a one-character
  constant; an AnsiChar array with a low bound other than 0 under `+` with
  a `PChar` / `PAnsiChar`; an array among `Concat`'s arguments.
- *a `string[N]` written in place as an operand* reads as a ShortString of
  255 (`var S5: string[5]` beside a short value: the common type is taken
  for an AnsiString where dcc makes a ShortString); a named `string[N]`
  type is read by its capacity.
- *W1014 for the fields of a variable whose RECORD type is written in
  place* (`G: record S: string[4] end = (S: 'abcde')`): an in-place
  record is no type here; a named record's fields, an array's elements and
  a variable's own `string[N]` are read.
- *`{$HIGHCHARUNICODE}`* is read at each character escape; its state is
  taken to start OFF in every unit (a project-wide setting is not read) and
  is not saved by `{$PUSHOPT}`.
- *a constant's text of another unit, in a module run:* a string or
  character constant declared in a unit whose text was demoted is a
  constant of unknown text there (no W1014 / W1058 + W1062 of its
  characters), where the full analysis reads it; its type, a subrange's
  character type and a `string[N]` capacity are kept.
- *intrinsics:* `Concat`, `Insert`, `Str`, `Val`, `Inc` / `Dec` and
  `Exit` are judged; the other compiler routines by the types the walk
  gives their values (`Copy`, `StringOfChar`), their own argument
  conversions not.
- *the type of a constant.* A `+` of string constants is typed as dcc
  folds it (3.1.3), named or written in place. Still not dcc's: a literal
  of two or more `#$80`..`#$FF` escapes standing ALONE under a multi-byte
  compiler code page (`var X := #$E9#$EA` under 65001 is an AnsiString in
  dcc, a `string` here); a constant cast to a named `string[N]` type
  (`KS5 = TS5('abc'); var X := KS5` is named `'TS5'` where dcc says
  `'ShortString'`). A true constant that is one `#$80`..`#$FF` escape
  keeps the type Char outside an inline variable's inference (dcc: an
  AnsiChar; overload ranking reads the type).
- *1-byte constants under a multi-byte compiler code page* (7.3.2) are
  judged for a literal, a cast (`AnsiChar(#$81)`, `AnsiString(#$81'x')`), a
  `+` of them and a true constant of the unit naming one - or of ANOTHER unit
  when it is a cast of a literal (a cast of a `+`, `KP = 'xy' + AnsiChar(#$81)`,
  keeps no bytes there: no W1058 of it). A literal that a double-byte page
  reads as one character is that WideChar; a cast of one character to a short
  string is a ShortString value. Not dcc's: the names in an E2010 - dcc
  says `'Char'` for a WideChar variable (PasTree `'WideChar'`) and
  `'AnsiString'` for a literal of 1-byte characters that is no text of the
  page (`W := #$81#$81` under 950, `#$E9#$EA` under 65001; PasTree
  `'string'`);
  a cast to a short string declared in ANOTHER unit (`K = ShortString('a')`)
  is read as a folded constant; a cast of bytes to a short string into a Char
  array says no W1064 where the bytes but the last are text of the page yet
  dcc does (`ShortString('a'#$81'b')` under 932 / 950). A module run keeps no
  bytes of another unit's cast constant. dcc prints the W1062 of a wide constant for a
  short string target twice (7.3.2); PasTree once - one message said by two
  conversion steps (spec 1.3.6). A repeat that counts a place or a class,
  W1008's at the end of a type section (14.2.1), is kept as dcc prints it.
- W1068's row for a `var` argument and for `Inc` stands at the token after
  the argument; dcc's line is the same, the state position was probed for
  the assignment alone.

### 7.2.1 String indexing
- an element of a PAnsiChar, of a `string[N]` or of a code-page AnsiString
  (`PA[0]`, `S20[1]`, `Cy[1]`) is ranked as dcc ranks it at the project
  level (TSemaArgConv.AnsiElem) - but between AnsiChar and ShortString the
  two tie here (the raw ranks have no step between AnsiString and
  ShortString), so the first declared wins where dcc takes AnsiChar; the
  unit pass leaves the element untyped (8.1.2), so a call of the unit's own
  overloads is not ranked by it.

## 08-arrays.md

### 8.1.2 Multidimensional static arrays
- index expressions are untyped by the intra-unit typer (no ExprType
  case); the project level peels one level per index expression, a chain
  from its root, and leaves an anonymous row (`J[1]` over `array of array
  of T`) untyped - no E2018 is reported on a member after one. A
  multi-dimensional row (`High(M[0])` of `array[a, b] of T`) has no bounds
  type.

- an index list's trailing comma (`A[0, ]`) and a set constructor's
  (`[1, 2, ]`), dcc's E2029, are not reported: the expression routines read
  them.

### 8.2.2 Dynamic arrays
- `+` over a `[...]` operand is not judged, nor `+` of a static array with
  a scalar (`S + 1`).
- `+` and a comparison over a static array of characters are not checked
  for the pairs dcc rejects (two Char arrays under `+`, a Char array beside
  a short string or a character: E2008; two character arrays of different
  sizes compared: E2015), and such a `+` has no type of its own - only the
  string conversion warnings read it.

## 09-records.md

### 9.1.3 Variant records (`case` part)
- branch labels are checked (E2026, E2010, E1012, E2027) at the label,
  where dcc reports at the token after it - another line only for a label
  that ends its line (a line after the variant part is judged at dcc's
  token). Not judged: a 32-bit unsigned or 64-bit tag past Integer's range
  (dcc's own 32-bit reading).
- dcc drops an error 10 columns or fewer after the last one it showed on
  the same line (09 sec. 9.1.3: `X := Y + Z;` with all three undeclared is
  one E2003). PasTree applies that only to the line after a variant part;
  everywhere else it reports each error it finds.
- the record's `end` after such a line gets the E2029 dcc gives for a type
  that ends in a name or is `string`; an `array` type there (`A, B:
  array[0..1] of Byte;`, which dcc reads as an attribute) or a subrange
  (`A: 0..9;`) gets `type expected` where dcc's errors differ.
- a branch field of a generic record typed by an unconstrained type
  parameter (`0: (V: T)`) is not reported; dcc says `E2569 Type parameter
  'T' may need finalization` at the declaration.

### 9.2.1 Methods, properties, class members
- a destructor in a record helper (`E2295 A class helper cannot introduce
  a destructor`) is not reported; `automated` in a record (an E2169 cascade
  for dcc) is not judged.

### 9.3.1 `class operator` declarations
- after an operator whose name is no operator name (E2393) dcc's reading of
  the rest of the record goes off - E2029 / E2058 / E2086 on that line and
  the next ones, and E2393 at the record's later operator headings; PasTree
  reports the E2393 and checks nothing more of that record.
- an operand of a record type with no usable operator (`R + R` for a record
  without `Add`, or whose `Add` has the wrong arity) is not reported; dcc
  says `E2015 Operator not applicable to this operand type`.
- a record helper's `class operator` (dcc accepts the declaration) is not
  checked for its name or arity.
- `class operator TR.Add(...)` for an operator TR does not declare is E2003
  (11.1.3's rule); one TR declares with another parameter list (dcc's
  E2037) is not reported.

## 10-pointers-files.md

### 10.1.4 What each pointer kind supports
- a typed pointer read from a .dcu carries no {$POINTERMATH} state and
  counts as having pointer math; a character pointer beside a typed one
  (`C - P`) and a character pointer with a real or Boolean operand
  (`C + 1.5`, E2008) are not judged; `P[I]` over a pointer without pointer
  math (E2016) is not reported, and `P - Q` types as the pointer, not as
  the Int64 distance (`P := P - B` is no E2010 here). A character pointer
  with a one-character literal (`PC + 'a'`) is a string to dcc - `PC :=
  PC + 'a'` is E2010 'PWideChar' and 'string' - and is not typed so here.

### 10.2.1 Typed, text, and untyped files
- `=` of two files (E2008) is not judged.
- `Write` to a typed file of what is no variable (E2036) is judged only for
  an element of an integer, real or Boolean type or an enumeration, the
  value's type the element's; `Read(F, 5)` of a typed file (E2008) is not
  reported, nor `Str`'s W1057 beside its E2064.

## 11-classes.md

### 11.1.3 Methods
- a method directive out of dcc's order is E2169 (E2599 in a helper) at the
  word, and the field's missing type only at an `end` right after it; when
  a member follows, dcc reads it as that field's type and reports on into
  its line (E2070, E2058, E2003 on the implementation) - not reproduced.
  The tail group's own rules after `final` and `abstract` (only `inline`,
  and `final` after `abstract`) are not judged: dcc's reports there vary
  with what follows.
- `F, G: Integer` in a helper is dcc's E2599 plus an E2029 "'END' expected
  but ';' found" at the `;`; PasTree reports the E2599 alone.
- an implementation header naming no member of its struct (E2003) or a
  field or property (E2037) is judged for a struct declared in the same
  unit only: a header through an alias (`TA = TC; procedure TA.X`), or of
  another unit's type, is not; nor is dcc's cascade E2003 at that body's
  `Result`.

### 11.2.1 `private` / `protected` / `public` / `published` (+ `strict`)
- E2361 / E2362 (ReportVisibility, opt-in by design) are judged at a
  qualified access in a method body or in unit-level code; a protected
  member named in a type declaration (a property's accessor, a field's
  type) is not judged, and neither is one reached from a type nested in
  another - their rules are not probed.
- the intra-unit resolver's lookup does not filter by visibility: a member
  of a same-unit with target or ancestor that dcc passes over (strict
  private, strict protected) is bound there; the project's with and
  inherited passes filter all four kinds.
- H2219 (a private symbol never used) is reported at parity for fields,
  class variables, methods and properties. A class operator is reported
  where no site could apply it: one written with a symbol (`Add`,
  `Equal`, `Negative`, `In` ..) or as an intrinsic (`Inc`, `Dec`,
  `Trunc`, `Round`) when no use of that symbol has an operand of the
  record's type or of no known type; `Implicit`, `Explicit` and
  `Assign` only when the unit holds no value of the type at all. Not
  reported, where dcc does: a conversion operator of a type that is used
  (dcc tells which of two `Implicit` overloads a site takes), an operator
  beside an overload of the same name that is applied. A `strict private`
  operator applied outside its type is dcc's `E2015`; not reported. A
  member whose name is
  written where the analysis bound nothing is not reported. The order of a
  generic method's constraints in the message is probed for `class` /
  `record`, `constructor` and one type; a constraint that is itself a
  generic instance is printed as written. The methods of an overloaded
  set are judged one by one, by the method each use takes (11.2.2); where
  the position does not tell one - an untyped argument, a target type not
  read - the whole set counts as used. Not reported, where dcc does:
  - a class's own method of the name of an interface method that a
    resolution clause binds elsewhere, when the INTERFACE overloads that
    name (`procedure I.OM = Impl` leaves the class's `OM` of the first
    `OM`'s parameters unused); the overloads of `Impl` are judged;
  - a set named where a record with an `Implicit` operator is due (`RI :=
    O.Z`: which operand type the operator takes is not asked);
  - a set named as an element of a constructor that is no set's (`Take([O.M])`
    for an open array of method pointers uses one method), as the
    argument of `Assigned` or of an intrinsic not in the value list
    (RoutineUse.CValueIntrinsics), of a cast to a procedural, record or pointer type, of a
    generic routine or for an untyped parameter;
  - a set named where a method reference is due as the argument of an
    overloaded METHOD, or of a unit's overloaded routine one of whose
    overloads takes another type there: the method of the reference's
    signature counts as used (dcc: none, when it takes the reference
    overload);
  - the result's name assigned to inside a routine nested in the function
    (`H := 1`).

## 12-inheritance-polymorphism.md

### 12.2.1 `virtual` / `override`, 12.2.4 `abstract`
- `class sealed abstract` is the E2383 alone here; dcc adds `E2540
  Cannot seal abstract type` (12.2.5).
- the class-body checks (TPasSemaProject.CheckClassDecls) judge classes
  only, not `object` types, records or helpers. An `override` whose
  signature cannot be compared with a candidate - a type written in place
  (`array of const`), an open type parameter, an unresolved type, a generic
  method - is not judged at all.
- E2065 (a declaration with no implementation) is reported only where the
  module holds no implementation heading of the name at all: a scope's
  `forward` routine, a unit interface's routine, a method of a class,
  record, object or helper (CheckUnsatisfied), and a method whose
  `abstract` is no directive. An overload left out beside an implemented
  one, a heading whose parameters differ, an `external` routine (an object
  file may hold it), a generic type's methods, the methods of a module
  that qualifies a body by an alias of its type (`procedure TA.M` for
  `TA = TC`) and a module with a syntax error are not judged. E2136 is not
  judged for an overloaded name.
- `static` on an instance method makes dcc read it as a class method (its
  implementation `procedure TA.St` is E2037); PasTree reports the E2376
  alone.
- a `stored` specifier naming a member declared below is not judged (dcc's
  report varies), nor E2356 (an instance property reading a class var).

### Declaration hints and warnings (12.2.1, 12.2.3, 12.2.4, 13.1.1, 13.2.1, 11.3.1, 16.2.1)
W1009, W1010, W1020, W1029, W1055, H2269, H2365 and H2509 are reported at
parity with dcc 37.0 over the probe set (`tests/fixtures/declwarn`), with
these differences:
- *a `.dcu`'s class* has the RTTI flag the compiled unit records for it
  (its own `{$M+}`, an ancestor's or a `published` section's - one bit,
  which the printed text carries as `{$M+}` before the class), so W1055
  below a class known only as a `.dcu` is the source's. Under a project
  started with `{$M+}` on the command line every class of a `.dcu` reads
  as having RTTI (the text does not restate `{$M-}`).
- *a signature that cannot be compared* - a parameter of an open type
  parameter, a type written in place, an unresolved type - ends the check
  silently: W1010 against an overload set, W1029's pair, and H2365 / H2269
  when two overloads of the ancestor could both be the one overridden.
- *W1029 outside Win64* is reported as dcc32 says it: under C++ output - a
  `-J` switch other than `-JL` among the start switches, which a .dproj's
  `DCC_CBuilderOutput` gives (`TPasDProj.WarnSwitches`) - and for the units
  of an analysis that holds a package. The compilers of the other
  platforms were probed for the switch alone, not for the package.
- *W1020's rows* follow the names PasTree binds: the constructor must be a
  bound name of a class written as a type name; a class reached through an
  expression PasTree does not type is silent.
- *the number of rows.* dcc repeats H2509 once per enclosing type and W1029
  five times under C++ output; PasTree reports each once - narrower than
  spec 1.3.6 for H2509, whose copies count the enclosing types.
- *W1029's place* is the line after the file's last, as dcc counts it - a
  line no editor has; the diagnostic's node is the constructor's
  declaration.
- *library units compiled from source.* As for the hint directives (2.5.2):
  nothing inside a light unit or a `.dcu`, a library unit analyzed in full
  reports like a project unit.
- H2218 (a published method with an unpublishable type) and 2367 (an
  accessor's letter case) are not reported: dcc 37.0 could not be made to
  emit them (spec appendix C lists what was tried).

### 12.1.2 `inherited`
- intra-unit, the name after `inherited` binds to the ancestor's member when
  the unit's own ancestry declares it; a member only an ancestor in another
  unit declares is bound by the project pass, and before it the name binds as
  an ordinary name - to the class's own member when it redeclares one. The
  intra-unit typer leaves the `inherited` expression untyped: typing it there
  read an overload set's head (false E2010 / E2015 on the Studio sources);
  the project pass types it. The project pass types a bare `inherited M`
  over an overloaded `M` by no overload choice either (`inherited GetValue
  as IDispatch` over `GetValue: IUnknown` read as a Variant), so no
  operand check judges an `inherited` operand.
- a bare `inherited` over an abstract method, or with no method of the
  name in any ancestor, read as a value is judged where it is assigned
  (E2010) or an operand (E2008); as an argument, under a cast or before a
  selector (dcc's E2010, E2089, E2018) it is not, nor in a record helper's
  method. A signature with a type parameter inside an instantiation that
  differs (`TArray<U>` against `TArray<Integer>`) is not compared: no
  E2008 / E2250 there.

### 12.4.1 `is` / `as` operands
- judged by the class of each operand (CheckIsAsKinds); not judged: a type
  name or `Self` on the left, a function or `reference to` value, an
  `inherited` call, an operand typed by an overload choice or of a generic
  parameter's type, a right operand of a shape a syntax error left, a
  member read through a type name (`O as C.F` is dcc's E2096).
- a procedure or method value taking parameters (`N is TObject` over a
  TNotifyEvent: dcc's E2035) is not judged, nor is E2035 reported there.
- a `reference to` value on the left (dcc's E2015) is not judged, nor an
  interface value beside a class reference type on the right (dcc's
  E2010 naming the two).

## 13-properties-events.md

### 13.1 Property specifiers
- `dispid` on a class's property (dcc's E2183) is not reported. After an
  out-of-order specifier dcc reads the rest of the declaration as fields
  (a `read G` after it is a field named `read`, its E2029 / E2037 /
  E2065 rows); PasTree reports the one E2029 and reads the specifier on.

### 13.1.3 Indexed properties (`index` directive)
- an accessor's signature is checked (E2008) by parameter count, function
  or procedure, and type category - identity within a category only for
  builtin scalars: a getter returning another class or record than the
  property's, or an overloaded accessor (E2271 beside `index`; an array
  property's overloads, which dcc picks among, are bound by name), is not
  judged. The `index` parameter's own type is (Integer or an enumeration,
  E2008 otherwise); an enumeration's subrange there is not judged. On the
  completion overlay a default
  array property of a type declared in the edited unit is read off that
  type's last-good analysis, so one typed since then is not seen.

### 13.1.4 Default array properties
- two default properties overloaded by index type are told apart by the
  cross-type pass only: completion after `L['a'].` (and its signature help
  inside the brackets) reads the first one declared.

## 14-interfaces.md

### 14.1.1 The GUID clause
- whether the first bracket after `interface` is the GUID or the first
  member's attribute group is dcc's call by what its name binds to (a true
  constant is the GUID, an attribute class an attribute). The tree keeps
  one shape: a bracket that starts with a string or `(`, or a name, dotted
  or not, followed by `]` or `+`, is an nkGuid; the resolver binds the name
  as an attribute's, suffix first, as dcc does - so `[Mark]` is a reference
  to MarkAttribute and `[Unit.SID]` to the constant - but the node stays an
  nkGuid, not an attribute group of the first member, and a comma list there
  (`[GT, S]`) is an attribute group whose true constant is the GUID. A comma
  after the GUID (`[S, GT]`, dcc's E2029) is not reported.

### 14.2.1 Classes implementing interfaces
- the list after a class's ancestor is read where dcc reads it - a
  conversion to an interface (XImplementsX, 6.3.1) and an interface
  constraint (16.4.1) reach what the class's or an ancestor class's list
  names, member lookup none of it. `E2291 Missing implementation of
  interface method` matches a method by NAME, not by parameter list: a
  `procedure B(S: string)` for an interface's `B(const S: string)` is dcc's
  E2291 and silent here (an overload set would need 6.3's identity
  comparison per candidate, across generic frames). Not judged at all: a
  class whose ancestry or listed interface does not resolve, a class an
  ancestor class of which delegates any interface (`implements`), an
  `implements` naming no interface type. A class-typed delegate is judged
  by name only, the outer class's methods first, and only where one
  delegate answers the interface. The reader-type E2010 of an
  `implements` property (`property P: IFoo read FB implements IFoo` with
  `FB: IBar`) is the one accessor-type check made, and only there.

## 15-class-mechanics-helpers.md

### 15.1.1 Class methods (E2124, E2233)
- an instance field or property named in a class method is judged as a
  bare name; `Self.F` (the same row for dcc) is not.

### 15.2.1 `class of` types
- member/constructor access through a metaclass value is not typed by the
  intra-unit pass: a unit analyzed without the project passes binds no member
  of `C.` (`C: class of TBase` of the unit itself); the project pass binds and
  types them, and refuses the instance ones (E2124 / E2233 / E2076).

### 15.3.4 Where a helper is active
- completion over an edited buffer (an overlay, not the analysis's own
  model) reads the helpers of a type of ANOTHER unit as the end of the unit
  does: an own helper for it declared below the caret is offered there. The
  overlay's tokens are not the analysis's, so its caret has no position in
  the registry; a type of the unit itself is the overlay's own and follows
  the caret.

## 16-generics.md

### 16.1.2 A generic of another arity (E2003 'TBox<,>')
- judged where type arguments are written; a bare generic name with no
  arguments (`W: TBox` beside `TBox<T>` only) is not.

### 16.3.1 Generic instantiation syntax
- there is no intra-unit instantiation - members of
  `TList<TFoo>` type as the open generic's members; project-level frames
  exist, and on the completion overlay an own-unit generic written with
  arguments takes its last-good twin's frame (`class(TList<T>)`,
  `class(TSensor<TCustomLocationSensor>)`); a generic or an argument the
  last analysis never saw stays unsubstituted - the overlay generic's
  members, its parameters open.
- `Id<...>` in an expression is told from a comparison by syntax, where dcc
  decides by what the head names (spec 16.3.1), in every shape but one: a
  call argument written exactly `H < I1, ..., In > (E)` (names only in the
  list, one expression in the tail, the argument ending after it) is an
  nkAmbiguous whose reading follows the head, as dcc's does. Still read by
  syntax: the same shape in an index or a set constructor (`X[A < B, C >
  (D)]`), which stays generic; a tail followed by an operator or a selector, or a head with an operand
  to its left (`F(X + A < B, C > (D))`), which stay a generic call or cast;
  the bare-head tails `GetData<Integer> + 1` and `GetData<PRec>^.X`
  without a member before the head, which stay comparisons - in each the
  tail parses differently in the two readings, so no flat node holds both;
  and a Variant chain `VA < VB > -VC` written after a member (`R.VA <
  ...`), read as type arguments.
- a type written in place as an argument (`TG<array[1..2] of Char>`) in an
  expression or an inline var's type is E2029 at its first word, where dcc
  reads `TG<` as a comparison and reports E2003 on `TG` - the same line. Two
  instances over different arguments are judged (E2010, E2008 for two array
  writings, E2033 for a `var` argument) only when an argument pair is surely
  two types: an open parameter, an unresolved argument or two anonymous sets
  or files leave the pair unjudged, and two `string[N]` writings, which dcc
  counts as two types, read as one ShortString here. An E2010's text names
  an anonymous argument by its writing, not by dcc's `:N`.
  On the completion overlay such an argument takes its last-good twin by
  position under the enclosing named declaration; an edit that changed that
  declaration's shape leaves the instance open.

### 16.4.1 Type-parameter constraints
- `unmanaged`: an open type parameter as the argument (`TG<U>` in another
  generic) is not judged - dcc refuses it always (E2668), even `U:
  unmanaged`.
- an interface constraint leaves a typed pointer and a procedural type
  argument unjudged (dcc: E2514, but a `reference to` type meets `T:
  IInterface`), and a generic class whose list names another instance of
  the interface (`TGImpl<string>` for `T: IG<Integer>`). Constraint members
  are available for lookup.
- a class-type constraint (and the attribute check of 19.3.2) is reported
  only when the argument's ancestry is followed to its end: an ancestor
  that does not resolve - its unit neither on the search path nor read as
  a .dcu - leaves the argument unchecked. dcc, which has that unit, knows;
  without its declaration there is nothing to follow, and a verdict would
  be a guess.
- the declaration's own constraint list is judged up to the first
  constraint that does not resolve (a type of a unit not on the path): the
  rest of that list is not read. A plain procedural type as a constraint
  (not `reference to`) is not judged.

## 17-anonymous-methods.md

### 17.1.1 Anonymous-method reference types
- a `reference to` type written in place (not a type declaration's right
  side) is E2003 on `reference` and E2029 at the token after `procedure` /
  `function`, worded as dcc words a variable's; a parameter's, an inline
  variable's and a typed constant's E2029 read differently in dcc, and its
  recovery errors after them are not reproduced. The type stays in the
  tree.

### 17.2.1 Inline `procedure`/`function` literals
- a literal fits a `reference to` parameter by its parameter count,
  procedure / function kind and parameter types (overload scoring,
  ParamTypesFit) and rejects any other parameter; dcc compares no result
  type either (spec 17.2.1: two reference types differing only in it are
  E2250), but beside an Integer overload dcc takes `F9(X: Integer)` for a
  literal where PasTree takes the `reference to` one - not modelled.
- a function literal with no result type (`function begin Result := 1;
  end`, dcc's E2023) is not reported.

### 17.3.1 What a literal captures (E2555)
- a function's `Result` named in a procedure literal is not judged under a
  `with` - between the literal and its routine or inside the literal - since
  a target's member of the name (one of an ancestor with no source too)
  would take it; dcc's E2555 for `with X do Result := 1` where X has no
  `Result` is not given. Self of a record / `object` method captured (dcc
  stands its rows at the method's `end`) and an assignment to the function
  name in a nested routine are not judged either.

## 18-exceptions.md

### 18.1.2 / 18.3.1 Handler types and raise operands
- E2021 / E2017 are judged over a typed operand only: an untyped one, one
  an overload choice typed, an open generic type say nothing.

## 19-rtti-attributes.md

### 19.2.1 Extended RTTI & the `{$RTTI}` directive
- the clause list's shape (E1030), a literal argument (E2572) and the
  directive before the module header (E2609) are dcc's; the expression is
  not resolved: an undeclared name is E2003 only when it looks like a
  misspelt visibility name (`vc`-prefixed, not one of the four) or stands
  before the header, so `FIELDS([NoSuch])` and `FIELDS(NoSuchConst)` are
  silent, and dcc's E2572 after a second element beside an undeclared one is
  not reported.

### 19.3.2 Applying attributes
- an attribute is a name with its arguments or ONE expression (the
  expression form dcc drops with W1074). dcc is wider still: after a name
  that is no attribute class it skips tokens up to the `,` or `]` - `[C + + ]`
  and `[C (]` compile - and PasTree reads an expression there, so token runs
  that are no expression are parse errors. That stays: the tree has no node
  for a run of tokens that is no expression - an nkError there would put an
  error node into valid code (the tree checker's I8) and a new raw-token kind
  would be a contract read for the checker, the printer and every consumer,
  for code no one writes; and whether the run is skipped or E2029 is the
  name's question (an attribute class's is E2029), which the parser cannot
  ask. `[C < 1]` reads as type arguments. The expression's leading name is
  judged as dcc judges it (`[C + 1]` W1074 `'C'`, `[TA + 1]` E2029, `[TObject
  + 1]` E2010), but an attribute class with arguments before the rest
  (`[TA(1) + 1]`, its arguments judged first) and a dotted name past one
  (`[TA.ClassName]`, E2029 at the `.`) are not reported.
- `[TA<Integer>]` over a TA that is not generic (dcc's E2029 at the `<`)
  is not reported - whether TA is generic is the resolver's to know.
- E2289 for a group dcc cannot place is reported where the walk is read
  exactly: a `Result:` attribute on a parameter, in a class's or an
  interface's member list with no function before its `end`, before a
  procedure, constructor or destructor with a body, on a class's type
  declaration; a plain group with nothing after it before a class's `end`.
  A record's list is read as a class's; past its `end` only to the end of
  its type section (a later type there is not read).
  Not read, so silent: a nested type section on the way (a class there ends
  the walk at its own `end`), a `var` section's end, a group dangling before `implementation`,
  a routine's `begin` or a section word at unit level, and the other
  positions (generic parameters, enumeration values, variant parts, local
  variables). dcc reports the first E2289 of a compile alone; every one is
  reported here.
- what follows a dropped attribute - an expression, a target other than
  `Result` - is skipped up to its `,` or `]`, parentheses matched, so
  `[1: Tag]`, `[1 + 2: Zork]` and `[Zork: Other: Third]` parse (W1074); the
  expression itself is still read as one, and folded (`[MaxInt + 1]` is
  E2099 beside the W1074, where dcc reads nothing of it).
- an attribute's arguments are checked against its constructors (E2010,
  E2034, E2035, E2250, E2026) only where every part is read reliably: a
  record or procedural parameter in the set, a Variant or untyped one
  (of a single constructor, whose variable argument is still E2026), an open
  array or a `var` / `out` parameter of an overload set (dcc takes a
  constant for a record or a Variant by its own rule -
  TValue's `[TV('x')]` compiles, `[TV(1)]` is E2026), a generic class, an
  argument typed by an overload choice and a helper's Create leave the
  attribute unchecked. A string of more than one character for a Char is
  not reported (the assignment's leniency), nor a constant out of a
  parameter's range (E1012 / W1012); E2026 only for a variable, a typed
  constant, a declared function, `@X`, a type-qualified function or class
  var (`TK.G`, `TObject.ClassName`), an operator over one of them, an open
  array's `[...]`, a `var` / `out` parameter's variable of its type and a
  string or character constant for a PChar (`Length(GS)` passes; E2192, E2197 and E2033 are not reported). dcc
  reports one error a line; two failing attributes on one line are two diagnostics here.

## 20-memory-management.md

### 20.3.4 `Initialize` / `Finalize` of a value that needs none (H2243, H2244)

Implemented with the option on (`docs/hints-and-warnings.md`). Rows dcc
says and PasTree does not:
- an argument the analysis gives no type (a call's result of an
  unresolved routine, a cast to a type not read).
- the flow rows around a deleted call are not all said: after
  `Finalize(P^)` of an untyped pointer or `Finalize(AB[I, 1])` dcc reads
  neither P nor I (`H2077` for their stores), and `Initialize(Q^)` over
  an unassigned Q is no `W1036` - here the argument is still a read.
- a record or static array one of whose fields' types does not resolve is
  not judged at all.

## B-lexical-grammar.md

### B.5.2 Real literals
- `$1.5` and `100.e2` (member access on an integer literal, dcc's E2018)
  are not reported.
- after an exponent with no digit (E2053) dcc reports no other syntax error
  on that line, and PasTree drops its own parser rows there likewise; on the
  lines after, both read the word the `e` begins as the literal's (`2end`
  leaves the block open), but the rows each recovery gives are not matched
  one for one.

### B.6.1 Quoted string & character literals
- the lexer emits adjacent string elements as separate
  tokens by design (full-fidelity contract); folding them into one literal is
  the consumer's job.

### B.6.2 Caret control characters
- `^` + a letter (`^M`) is two raw tokens, caret and identifier; the parser
  decides caret char vs pointer type vs dereference positionally. `^` + a
  printable non-letter (`^[ ^^ ^? ^1`) is one `tkCaretChar` token when the
  caret cannot be a postfix dereference. The lexer judges that from the
  tokens before it, not the position: a reserved-word member (`TC.Array^[0]`)
  and a generic call's closing `>` (`GetA<Integer>^[1]`, a bounded scan back
  to its `<`) end an operand; of the directive words that take a constant
  only `default` and `name` make the caret a character (`default ^[`).
- dcc also takes whitespace after the caret (`^ ` is chr 96, `^` + CR is
  `M`); PasTree reports "control character expected" instead - a token
  spanning a newline would break every line-based consumer, and no real
  code writes it.
- `^{`, `^(` and `^//` are not caret chars either: `{`, `(*` and `//` keep
  opening comments and directives, because real code glues a directive to a
  pointer-type caret (`{$IFNDEF CLR}^{$ENDIF}TBitmap` in the VCL).
- `^&` is not a caret char, so that a pointer type to an escaped name
  (`^&Type`) lexes; dcc takes it in an operand as chr 102 (`C := ^&;`
  compiles), PasTree reports "control character expected" there.
- `^Mx` is diagnosed as one node over `^Mx` ("takes exactly one character")
  rather than split into `^M` and a stray `x` as dcc does.

