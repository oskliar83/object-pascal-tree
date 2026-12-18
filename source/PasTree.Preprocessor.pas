unit PasTree.Preprocessor;

{
  PasTree - the preprocessor (spec: object-pascal-spec 1.3, B.2.2).

  Consumes raw token streams from the lexer and produces the VISIBLE token
  stream the parser reads:
  - evaluates conditional compilation ($IFDEF $IFNDEF $IF $ELSEIF $ELSE
    $ENDIF $IFEND $IFOPT) against a define set and switch state;
  - handles $DEFINE / $UNDEF (scoped to the unit being processed);
  - splices $I / $INCLUDE files, with an include stack (cycle guard) and
    per-token file identity, so spans always point into the right file;
  - tracks single-letter switch state (+/-, ON/OFF long forms) and the
    $PUSHOPT / $POPOPT stack; $IFOPT reads it;
  - records skipped (inactive) regions per file so raw-lexer diagnostics
    inside them can be suppressed;
  - conditional state spans include boundaries, as a tolerance: dcc 37.0
    refuses a conditional that crosses one (opened in an include and closed
    by the includer: E2280 at the include; an include's $ELSE/$ENDIF acting
    on the includer's conditional: E2280 or a garbled includer), so each
    crossing is diagnosed where it happens and the tokens follow the
    author's evident intent (F22).

  The visible stream is an array of (FileId, TokenIndex) pairs referencing
  the retained raw streams - full fidelity is preserved underneath.
}

interface

uses
  System.SysUtils,
  System.Generics.Collections,
  PasTree.Types,
  PasTree.Warnings,
  PasTree.SourceManager;

type
  TPasVisibleToken = record
    FileId: Integer;
    TokenIndex: Integer;
  end;

  TPasPPDiagCode = (
    ppUnbalancedElse,
    ppUnbalancedEndif,
    ppUnterminatedConditional,
    ppIncludeNotFound,
    ppIncludeCycle,
    ppIncludeTooDeep,
    ppBadIfExpression,
    ppIfNeedsSemantics,       // $IF references symbols (Ord(x), unit consts)
                              // only the semantic phase can evaluate. The
                              // GUESS sits at the leaf, so the verdict is
                              // frequently True (`{$IF not Declared(X)}` is
                              // the flagship case) - "treated as False" was
                              // never the whole story. Informational.
    ppUnsupportedInsertion,   // no longer reported: dcc reads {$I %VAR%}
                              // as a file name (audit B63)
    ppPopWithoutPush,
    ppCrossIncludeConditional, // an include's $ELSE/$ELSEIF/$ENDIF/$IFEND
                              // on a conditional its includer opened
    ppWrongConditionalEnd,    // under {$LEGACYIFEND ON}: an $IF closed by
                              // $ENDIF or an $IFDEF by $IFEND - dcc's E2029;
                              // Detail is the closer expected ('$IFEND' or
                              // '$ENDIF'). It closes all the same (1.3.2)
    // {$RTTI} (19.2.1), dcc's words: a clause list dcc cannot read (E1030
    // 'RTTI'); a misspelt visibility name, or any name before the module
    // header, Detail the name (E2003); a literal where the visibility set
    // stands (E2572); the directive before the module header (E2609).
    ppRttiInvalid,
    ppRttiUndeclared,
    ppRttiSetExpected,
    ppRttiBeforeHeader,
    // A row dcc reports for a directive, Detail its whole text with the code
    // first ('E1030 Invalid compiler directive: ''$M'''): the forms of 1.3.1
    // (CheckDirectiveForm), E2173 and E2279 of 1.3.2, $IFOPT's E1030, and an
    // $IF expression's E2029 / E2012 (CondErrorRow).
    ppDirectiveError
  );

  TPasSymbolQuery = (sqConstValue, sqSizeOfType, sqLengthOf, sqDeclared,
    sqHighOf, sqLowOf);   // High(T) / Low(T) of an ordinal type

  // A symbol question nobody could answer - recorded (deduplicated, source
  // order) exactly like UnresolvedDeclared, and consumed by the same second
  // pass to decide whether re-preprocessing could learn anything.
  TPasUnresolvedSymbol = record
    Query: TPasSymbolQuery;
    Name: string;
  end;

  // One `$IF Declared(X)` ask nobody could answer, and where it stood: the
  // directive's file (an index into FileNames) and offset. Every ask is kept,
  // duplicates too - dcc answers a unit's OWN names by position (1.3.2), so
  // one name can be declared at one ask and not yet at an earlier one.
  TPasDeclaredAsk = record
    Name: string;
    FileId: Integer;
    Offset: Integer;
  end;

  TPasPPDiagnostic = record
    Code: TPasPPDiagCode;
    FileId: Integer;
    Start: Integer;
    Len: Integer;
    Detail: string;
    // How many WarnRefs rows stood before this directive: the hints /
    // warnings state it was read in is TPasPreprocessed.WarnAfter(WarnSeq)
    // (W1078 answers to it, spec 1.3.6).
    WarnSeq: Integer;
    // How many Messages rows stood before it: a row after a {$MESSAGE FATAL}
    // is one dcc never reached.
    MsgSeq: Integer;
    // For ppIfNeedsSemantics: exactly what this evaluation could not answer.
    // The distinction a later pass needs is UNVERIFIED versus CONFIRMED: a
    // `Declared(X)` guess becomes provably correct the moment a full symbol
    // table says X is declared nowhere (the overwhelmingly common
    // platform-guard case), whereas `SizeOf(SomeExoticType)` may stay
    // unanswerable forever. Without this list the two are indistinguishable
    // and reporting both floods normal code - see
    // TPasSemaProject.ReportGuessedIfs.
    Unanswered: TArray<TPasUnresolvedSymbol>;
  end;

  // A name an {$RTTI} clause's expression holds that the preprocessor cannot
  // judge (19.2.1): resolved by the semantic side at the directive, where an
  // undeclared one is E2003 (TPasSemaProject.CheckRttiNames). Start / Len
  // are the directive's, as its diagnostics' are.
  TPasRttiName = record
    FileId: Integer;
    Start: Integer;
    Len: Integer;
    Name: string;
  end;

  TPasSkippedRegion = record
    Start: Integer;
    EndPos: Integer;
  end;

  // One change of a positional option, at its place in the VISIBLE stream:
  // the new Value applies to every visible token at index >= VisIndex. The
  // resolver needs an option's state AT A DECLARATION'S SITE, which a single
  // final value cannot answer - a unit routinely brackets one type with a
  // switch, and System.pas flips $Z mid-file. Three options are journaled
  // this way, each in its own array of TPasPreprocessed:
  // - {$SCOPEDENUMS ON/OFF}, Value 1 / 0 (ScopedEnumsEvents): an enum's
  //   values are scoped by the state at its declaration - System.Threading
  //   turns it ON for the whole unit while most of the RTL never does.
  // - {$Z1/2/4} / {$MINENUMSIZE}, Value the bytes 1, 2 or 4
  //   (MinEnumEvents): an enum's SIZE (what `$IF SizeOf(TEnum)` needs on the
  //   second pass). {$Z+} is {$Z4} and {$Z-} is {$Z1}, dcc's own
  //   equivalences.
  // - {$A}/{$ALIGN}, Value the bytes 1, 2, 4, 8 or 16 (AlignEvents): a
  //   record's SIZE. The value is the CAP on any single field's alignment,
  //   not a forced alignment: dcc-probed, `{$ALIGN 16}` and `{$ALIGN 8}`
  //   produce identical layouts because no builtin's natural alignment
  //   exceeds 8, while {$ALIGN 4/2/1} really do shrink it. {$A-} is {$A1}
  //   and {$A+} is {$A8}, dcc's own equivalences.
  TPasStateEvent = record
    VisIndex: Integer;
    Value: Integer;
  end;

  // A live `{$APPTYPE CONSOLE}` / `{$APPTYPE GUI}`, at the visible-stream
  // position it was met. A program's last one before its `uses` clause is
  // what decides CONSOLE for every other unit dcc compiles with it (1.3.2;
  // TPasSemaProject.ConsoleTarget). An APPTYPE with any other argument is
  // not recorded.
  TPasAppTypeEvent = record
    VisIndex: Integer;
    Console: Boolean;
  end;

  // One mention of a CONDITIONAL SYMBOL by name - the operand of $DEFINE /
  // $UNDEF / $IFDEF / $IFNDEF, or the argument of `Defined(X)` inside a $IF
  // or $ELSEIF expression. Recorded for every directive the preprocessor
  // walks, ACTIVE OR NOT (an $IFDEF nested in a dead branch is still a
  // reference a search must show, flagged so the reader can tell), in
  // PROCESSING order - an include's directives land where its {$I} was hit,
  // so "the nearest preceding $DEFINE" is a backward scan of this array.
  // Start/Len span the NAME as written in Files[FileId].Source, never the
  // whole directive. This is what Find References / Go to Definition on a
  // define read; nothing in parsing or resolution does.
  TPasDefineRefKind = (drDefine, drUndef, drIfdef, drIfndef, drDefined);
  // Name is POOLED per preprocessor (see TPasSpellingPool): the client closure
  // has 908k rows over 3101 distinct names. Field order is layout - Name last
  // makes the record 24 bytes instead of 32.
  TPasDefineRef = record
    FileId: Integer;
    Start: Integer;
    Len: Integer;
    Kind: TPasDefineRefKind;
    Active: Boolean;   // the directive itself sits in live code
    Name: string;
  end;

  // One mention of a name that is NOT a conditional symbol inside a `$IF` /
  // `$ELSEIF` expression - `CompilerVersion` of `{$IF CompilerVersion < 31}`,
  // a unit constant, the argument of `Declared(X)` or `SizeOf(T)`, a callee
  // (`SizeOf`, `Defined`, `Declared`) - so a hover or a jump on it has
  // something to find (pastree-lsp, 2026-10-07: neither answered there).
  // Recorded for active and dead directives alike, like TPasDefineRef - a
  // `$ELSEIF` after a taken branch and a `$IF` in a skipped region are parsed
  // for their names without being evaluated (0.94.1; until then neither
  // recorded anything) - and in the same coordinates: Start/Len span the name as
  // written in Files[FileId].Source. Resolution is the reader's - the name is
  // looked up as the unit's code would see it (TPasNavigator.IfNameAt).
  TPasIfNameRef = record
    FileId: Integer;
    Start: Integer;
    Len: Integer;
    Active: Boolean;
    Name: string;
  end;

  // One `{$I file}` / `{$INCLUDE file}` directive SITE, in the includer's file
  // coordinates - what a Go To list shows as an `include` row and what a jump
  // to "where is this file pulled in" lands on. Recorded whether or not the
  // include loaded: IncludedFileId is the pulled-in file's index into Files,
  // or -1 when it was not found, cycled or nested too deep (the diagnostic
  // says which). VisIndex is the index the FIRST visible token of the
  // included text would take (= Visible count when the directive was met),
  // so a source-ordered list can slot the row between the tokens around it.
  // Retained across DemoteText like DefineRefs (it is not text).
  TPasIncludeRef = record
    FileId: Integer;          // the includer
    Start: Integer;           // the directive's offset in that file
    Len: Integer;
    Arg: string;              // the file name as written
    Path: string;             // resolved full path; '' when not found
    IncludedFileId: Integer;  // index into Files; -1 when not loaded
    VisIndex: Integer;
  end;

  // Where a `$IF` directive stands, for an oracle that answers by position
  // (TPasDeclaredQuery, TPasCondSymbolQuery).
  TPasCondPos = record
    FileName: string;    // as the preprocessed unit's FileNames spells it
    Offset: Integer;     // the directive's offset in that file
  end;

  // A set's elements, ordinals 0..255 (TPasSymbolValue.SetBits).
  TPasSymbolSet = set of Byte;

  // What an oracle hands back for a symbol question. A constant is not always
  // a number: the version-guard idiom compares STRINGS -- Indy's
  // `$IF gsIdVersion >= '10.5.5'` -- and a numeric-only answer has to refuse
  // those, which turns a decidable guard into a residual guess.
  TPasSymbolValue = record
    IsStr: Boolean;
    Num: Double;
    // A constant's exact value when it is an integer (IsInt; Int holds the
    // bits of a UInt64 when Unsigned), or that it is a real (IsReal). An
    // answer with neither is a number read from Num - an integer when
    // integral (a size, a length). See TPasCondValue.
    IsInt: Boolean;
    Unsigned: Boolean;
    IsReal: Boolean;
    Int: Int64;
    Str: string;
    // Set when the oracle returned False because the NAME EXISTS NOWHERE, as
    // opposed to "it exists but I cannot fold its value". The two are
    // different questions: the first has a determined dcc answer to copy (see
    // PasTree.CondEval's abort rules), the second is a genuine open question
    // and the only one worth reporting. Only meaningful when the query
    // returned False, and only trustworthy when the asking unit's imports all
    // resolved -- a missing `uses` can hide a declaration. Also set for a
    // name that exists but is no constant to a `$IF` - a variable, a typed
    // constant - which dcc reads exactly like one declared nowhere (1.3.2).
    NoSymbol: Boolean;
    // Set when a DOTTED name's prefix names nothing at all - no unit, no
    // declaration: dcc's error token that reads False in every shape and
    // never aborts (1.3.2). Same trust condition as NoSymbol.
    UnknownPrefix: Boolean;
    // Set (with a False result) for a Boolean variable or typed Boolean
    // constant: what it reads as the whole expression (BoolBare) and once
    // parenthesized (BoolParen); any operator on it aborts True (1.3.8,
    // TPasCondValue.BoolSym).
    BoolSym: Boolean;
    BoolBare: Boolean;
    BoolParen: Boolean;
    // A Boolean constant (IsInt and Int its ordinal too, for a reader that
    // wants a number): `$IF not CFlag` is the Boolean `not`, never the
    // bitwise one over 1 (1.3.8).
    IsBool: Boolean;
    // A set constant (`CSet = [1, 3]`): its elements, ordinals 0..255.
    IsSet: Boolean;
    SetBits: TPasSymbolSet;
  end;

  { Answers symbol questions from a `$IF` expression - the widened sibling of
    TPasDeclaredQuery, same three-state contract: the RESULT says whether the
    oracle could answer at all, AValue is the answer when it could. Nil on the
    first pass; TPasSemaProject.SymbolQueryFor supplies it on the second.

    APos says where the directive stands, as for TPasDeclaredQuery: dcc
    reads the asking unit's own constants and types by position. FileName
    '' when there is no directive to place (a question asked again after
    the pass); the oracle then answers position-free. }
  TPasCondSymbolQuery = reference to function(AQuery: TPasSymbolQuery;
    const AName: string; const APos: TPasCondPos;
    out AValue: TPasSymbolValue): Boolean;

  TPasSwitchState = array['A'..'Z'] of Boolean;

  // {$RTTI mode METHODS(set) PROPERTIES(set) FIELDS(set)} (19.2.1) -- unlike
  // the single-letter switches this has real grammar to parse, not just an
  // ON/OFF flag: a mode word plus up to three category clauses, each an
  // explicit visibility set (or a AA..BB range). HasXxx tells "was this
  // category clause present at all" apart from "present with an empty set".
  TPasRttiVisibility = (rvPrivate, rvProtected, rvPublic, rvPublished);
  TPasRttiVisibilitySet = set of TPasRttiVisibility;
  TPasRttiMode = (rmInherit, rmExplicit);

  TPasRttiState = record
    Mode: TPasRttiMode;               // dcc default: INHERIT
    HasMethods: Boolean;
    Methods: TPasRttiVisibilitySet;
    HasFields: Boolean;
    Fields: TPasRttiVisibilitySet;
    HasProperties: Boolean;
    Properties: TPasRttiVisibilitySet;
  end;

  // Everything {$PUSHOPT} must save: the single-letter switches PLUS the
  // long-form-only options tracked individually (real dcc's PUSHOPT/POPOPT
  // covers all compiler options, SCOPEDENUMS and RTTI included).
  // Also the state a unit STARTS in (TPasPreprocessor.StartState): the
  // project's switches, which dcc takes from its command line (`-$D-`,
  // `-$A4`; a .dproj's DCC_* properties become exactly those) - only
  // Switches, MinEnumSize and Align have a command-line form, the rest start
  // at dcc's defaults whatever the record holds.
  TPasOptState = record
    Switches: TPasSwitchState;
    ScopedEnums: Boolean;
    Rtti: TPasRttiState;
    VarPropSetter: Boolean;
    LegacyIfEnd: Boolean;   // {$LEGACYIFEND ON}: each opener takes its own closer
    PointerMath: Boolean;   // {$POINTERMATH ON} (10.1.4), positional
    RealCompat: Boolean;    // {$REALCOMPATIBILITY ON} (4.10), positional
    // {$METHODINFO ON} (1.3.1): `{$IFOPT M+}` reads it beside the $M letter
    // - M+ is TYPEINFO or METHODINFO, and neither `{$M-}` nor `{$TYPEINFO
    // OFF}` takes this one back (dcc64 37.0, 2026-11-29).
    MethodInfo: Boolean;
    // {$ZEROBASEDSTRINGS ON} (7.2.1): `Low(string)` in an `{$IF}` is 0
    // under it, 1 otherwise.
    ZeroBasedStrings: Boolean;
    // {$TEXTBLOCK} (B.6.3): the line break a multiline literal's value
    // holds - PAS_TEXTBLOCK_NATIVE (the start state), _CR, _LF, _CRLF.
    // Positional, journaled in TPasPreprocessed.TextBlockEvents.
    TextBlock: Integer;
    MinEnumSize: Integer;
    Align: Integer;
    // The debug-information level and the reference-information kind, as
    // `{$IFOPT D1}` and `{$IFOPT YD}` read them (1.3.2): `{$D1}` is the
    // level 1 of D+ (D+ and `{$D2}` are level 2), and Y+ is `{$YD}` -
    // definitions only, the start state - unless `{$Y+}` asked for the
    // references too (YRefs).
    DebugLevel1: Boolean;
    YRefs: Boolean;
    // The hints / warnings state (spec 1.3.6): `{$HINTS}`, `{$WARNINGS}`,
    // `{$WARN id}`. The start state's is the project's command line (-H-,
    // -W-ID; PasStartOptState), and `{$WARN id DEFAULT}` goes back to it.
    // Journaled by position in TPasPreprocessed.WarnRefs.
    Warn: TPasWarnSettings;
  end;

  // One tracked option of TPasOptState: a single-letter switch (optA..optZ, in
  // letter order - $A carries the alignment cap and $Z the minimum enum size
  // too) or a long-form-only one.
  TPasOption = (optA, optB, optC, optD, optE, optF, optG, optH, optI, optJ, optK, optL,
    optM, optN, optO, optP, optQ, optR, optS, optT, optU, optV, optW, optX, optY, optZ,
    optScopedEnums, optRtti, optVarPropSetter, optLegacyIfEnd);
  TPasOptions = set of TPasOption;

const
  { The single-letter switches the analysis reads by position (spec 1.3.1's
    table): $J (a typed constant declared under it is a variable), $P (a
    `var` ShortString parameter declared under it is an open string), $T
    (`@X` is a typed pointer), $X (a function's implicit Result) and $M (a
    class declared under it publishes the members before its first section
    word, 11.2.1). Their state is journaled as one mask
    (TPasPreprocessed.SwitchEvents); every other letter changes no name or
    type and is read by $IFOPT alone. }
  PAS_SEMA_SWITCHES = [optJ, optM, optP, optT, optX];
  // dcc's no-config state of them as a SwitchEvents mask: $J-, $M-, $P+,
  // $T-, $X+.
  PAS_SEMA_SWITCH_DEFAULT = (1 shl Ord(optP)) or (1 shl Ord(optX));

type
  // One LIVE directive that changed the option state - a switch group, a
  // tracked long form, `$PUSHOPT` or `$POPOPT` - in processing order, an
  // include's where its `{$I}` was hit, exactly as TPasDefineRef. Options are
  // positional and linear (1.3.1): an include's switch outlives the include,
  // a `$PUSHOPT` in one pairs with the includer's `$POPOPT`, a switch in a
  // routine body outlives its `end`, and nothing reaches another unit. A
  // dead directive changes nothing and is not recorded, nor is a `$POPOPT`
  // with no snapshot (W1078). Touched names the options the directive WROTE,
  // even to the value they already had (orSet only); State is the whole state
  // after it, so the options at a position are the last row before it -
  // and where each came from is a replay with a stack of its own
  // (TPasNavigator.OptionsAt). Start/Len span the whole directive.
  // Retained across DemoteText (it is not text). Not read by parsing or
  // resolution.
  TPasOptionRefKind = (orSet, orPush, orPop);
  TPasOptionRef = record
    FileId: Integer;
    Start: Integer;
    Len: Integer;
    Kind: TPasOptionRefKind;
    Touched: TPasOptions;
    State: TPasOptState;
  end;

  // One LIVE `{$WARN}`, `{$WARNINGS}` or `{$HINTS}` directive that changed
  // the hints / warnings state, or a `{$POPOPT}` that restored another one
  // - in processing order, an include's where its `{$I}` was hit. State is
  // the whole state after it. VisIndex is the visible token that follows the
  // directive (the count of visible tokens before it), so the state at a
  // token is the last row whose VisIndex is not above it - the row order
  // breaks the tie between directives with no token between them. A
  // directive dcc rejects (E1030: an unknown identifier or state word)
  // changes nothing and is not recorded. Retained across DemoteText.
  TPasWarnRef = record
    VisIndex: Integer;
    FileId: Integer;
    Start: Integer;
    Len: Integer;
    State: TPasWarnSettings;
  end;

  // One LIVE `{$MESSAGE}` directive dcc accepts (spec 1.3.6): its kind word
  // (none is a hint), its text with the quotes resolved, and WarnSeq - the
  // count of WarnRefs rows before it, the state it is reported under
  // (TPasPreprocessed.WarnAfter). VisIndex is the visible token that follows
  // it, as TPasWarnRef's: what a FATAL one cuts from. Unterminated: the
  // literal ran into the end of its line (E2052, the text up to there).
  // Retained across DemoteText.
  TPasMessageKind = (mkHint, mkWarn, mkError, mkFatal);
  TPasMessageRef = record
    FileId: Integer;
    Start: Integer;
    Len: Integer;
    Kind: TPasMessageKind;
    Text: string;
    WarnSeq: Integer;
    VisIndex: Integer;
    Unterminated: Boolean;
  end;

  // A hints / warnings directive dcc refuses (E1030: Text is the word it
  // quotes) and a file's end with a {$PUSHOPT} still open (W1079: PushFile /
  // PushStart is that directive, FileId the file that ended) - 1.3.4,
  // 1.3.6. Read by a host that asked for hints or warnings alone.
  TPasRejectRef = record
    FileId: Integer;
    Start: Integer;
    Number: Integer;      // 1030, 1079 or 2052 (a {$MESSAGE} literal its line ends)
    MsgSeq: Integer;      // as TPasPPDiagnostic's
    Text: string;
    PushFile: Integer;
    PushStart: Integer;
    // W1079 of the main file: every {$PUSHOPT} open at its end, the
    // innermost last - a reader drops the ones written after the final
    // `end.`, which dcc does not read.
    Open: TArray<TPair<Integer, Integer>>;
    WarnSeq: Integer;
  end;

  TPasPreprocessed = record
  public
    FileNames: TArray<string>;              // [0] = main file
    Files: TArray<TPasTokenStream>;
    Visible: TArray<TPasVisibleToken>;
    Skipped: TArray<TArray<TPasSkippedRegion>>;  // per file, sorted
    // Per file, sorted: every directive that is itself dead code - the
    // spans Skipped leaves out of a dead branch. Skipped never holds a
    // directive (each one closes the region, which reopens after it), so a
    // `{$DEFINE X}` or a nested `{$IFDEF}` inside a dead branch was a hole
    // in it (pastree-lsp's inactive-code greying, 2026-10-09). A directive
    // is dead when the state it is read in is: a `$IF`/`$IFDEF`/`$IFNDEF`/
    // `$IFOPT` or any other directive when the code before it is dead, a
    // `$ELSEIF`/`$ELSE`/`$ENDIF` when its chain's enclosing state is - so
    // the markers of a chain in live code are never in it, whichever branch
    // was taken. Skipped plus this, merged, is everything dcc ignores.
    DeadDirectives: TArray<TArray<TPasSkippedRegion>>;
    Diagnostics: TArray<TPasPPDiagnostic>;
    // The names of the {$RTTI} clauses, in source order (TPasRttiName);
    // empty for nearly every unit.
    RttiNames: TArray<TPasRttiName>;
    // {$SCOPEDENUMS} state changes, ascending by VisIndex; empty for the
    // overwhelming majority of units (the switch defaults to OFF).
    ScopedEnumsEvents: TArray<TPasStateEvent>;
    // {$POINTERMATH} state changes, Value 1 / 0, ascending by VisIndex;
    // empty for nearly every unit (OFF by default). A typed pointer has
    // pointer math where the state is ON at the operator or was ON at the
    // pointer type's declaration (10.1.4) - read through PointerMathAt.
    PointerMathEvents: TArray<TPasStateEvent>;
    // {$REALCOMPATIBILITY} state changes, Value 1 / 0, ascending by
    // VisIndex; empty for nearly every unit (OFF by default). `Real` written
    // where the state is ON is the 6-byte Real48 (4.10) - RealCompatAt.
    RealCompatEvents: TArray<TPasStateEvent>;
    // {$HIGHCHARUNICODE} state changes, Value 1 / 0, ascending by VisIndex;
    // empty for nearly every unit (OFF by default). A `#$80`..`#$FF` escape
    // is a WideChar where the state is ON at its own token, an AnsiChar
    // otherwise (7.3.2) - read through HighCharUnicodeAt.
    HighCharEvents: TArray<TPasStateEvent>;
    // {$TEXTBLOCK} state changes (a PAS_TEXTBLOCK_* value), ascending by
    // VisIndex; empty for nearly every unit - read through TextBlockAt.
    TextBlockEvents: TArray<TPasStateEvent>;
    // {$ZEROBASEDSTRINGS} state changes, Value 1 / 0, ascending by VisIndex;
    // empty for nearly every unit (OFF by default) - read through
    // ZeroBasedStringsAt.
    ZeroBasedEvents: TArray<TPasStateEvent>;
    // Names a `$IF Declared(X)` guard asked about that no one could answer,
    // in source order, deduplicated. Empty unless the unit uses that guard AND
    // the run had no OnDeclared to ask - which is the signal a caller with a
    // symbol table uses to decide the unit is worth preprocessing again.
    UnresolvedDeclared: TArray<string>;
    // The same asks with their positions, processing order - see
    // TPasDeclaredAsk.
    DeclaredAsks: TArray<TPasDeclaredAsk>;
    // Same contract for the symbol questions (const values, SizeOf, Length)
    // no OnSymbol could answer - see TPasUnresolvedSymbol.
    UnresolvedSymbols: TArray<TPasUnresolvedSymbol>;
    // {$Z}/{$MINENUMSIZE} state changes, ascending by VisIndex; empty for
    // the overwhelming majority of units (the default is 1).
    MinEnumEvents: TArray<TPasStateEvent>;
    // {$A}/{$ALIGN} state changes, ascending by VisIndex; empty for the
    // overwhelming majority of units (the default is 8).
    AlignEvents: TArray<TPasStateEvent>;
    // The PAS_SEMA_SWITCHES state, Value a mask (bit Ord(optX) set when the
    // letter is on), ascending by VisIndex: an event wherever one of them
    // changes, and one at the first token when the start state is not dcc's
    // default (PAS_SEMA_SWITCH_DEFAULT). Empty for nearly every unit. Read
    // through SwitchAt.
    SwitchEvents: TArray<TPasStateEvent>;
    // The two switches the flow analysis reads - assertions ($C, bit 0) and
    // optimization ($O, bit 1) -, Value a mask, ascending by VisIndex: an
    // event wherever one changes, and one at the first token when the start
    // state is not both on (a project built with optimization off: one event
    // a unit). Read through AssertionsAt / OptimizationAt, by the flow
    // analysis alone (hints and warnings on). Bit 2 is complete Boolean
    // evaluation ($B, off at the start), read through BoolEvalAt by the
    // inline hints; bits 3 and 4 range and overflow checking ($R, $Q, off
    // at the start), read through RangeChecksAt / OverflowChecksAt where a
    // statement changes a variable in place (spec 5.8.3).
    FlowEvents: TArray<TPasStateEvent>;
    // {$APPTYPE} directives taken, ascending by VisIndex - see
    // TPasAppTypeEvent. Retained across DemoteText (it is not text).
    AppTypeEvents: TArray<TPasAppTypeEvent>;
    // Every conditional-symbol mention, processing order - see TPasDefineRef.
    // Retained across DemoteText (it is not text), so a project-wide define
    // search never rehydrates a unit just to test a name.
    DefineRefs: TArray<TPasDefineRef>;
    // Every `{$I}`/`{$INCLUDE}` directive site, processing order - see
    // TPasIncludeRef. Retained across DemoteText for the same reason.
    IncludeRefs: TArray<TPasIncludeRef>;
    // Every other name a `$IF`/`$ELSEIF` expression mentions - see
    // TPasIfNameRef. Retained across DemoteText too.
    IfNameRefs: TArray<TPasIfNameRef>;
    // Every live directive that changed the option state, processing order -
    // see TPasOptionRef. Retained across DemoteText too.
    OptionRefs: TArray<TPasOptionRef>;
    // The hints / warnings state the unit started in (the project's) and
    // every live directive that changed it - see TPasWarnRef; read through
    // WarnAt / MessageAt. Empty for a unit with no such directive.
    WarnStart: TPasWarnSettings;
    WarnRefs: TArray<TPasWarnRef>;
    // Every live `{$MESSAGE}` - see TPasMessageRef.
    Messages: TArray<TPasMessageRef>;
    Rejects: TArray<TPasRejectRef>;
    function VisibleToken(AIndex: Integer): TPasToken;
    { VisibleToken(AIndex).Kind without copying the token: the parser asks
      at every step (CurKind), and VisibleToken returns the whole record
      through a hidden result - 2.6% of a load's CPU, most of it from there
      (perf audit 2026-10, C17). }
    function VisibleKind(AIndex: Integer): TPasTokenKind; inline;
    function VisibleText(AIndex: Integer): string;
    { SameText(VisibleText(AIndex), AWord) without materializing the text -
      the parser's word tests run through here (see PasTree.Types.
      SliceEqualsWord for the folding contract). }
    function VisibleTextEquals(AIndex: Integer; const AWord: string): Boolean;
    { The raw (PChar, Len) slice of one visible token, for callers that test
      the same token against SEVERAL words (IsDirectiveWord's 30-word loop
      would otherwise re-resolve file and token per word). }
    procedure VisibleSlice(AIndex: Integer; out AText: PChar;
      out ALen: Integer); inline;
    function IsSkipped(AFileId, AOffset: Integer): Boolean;
    // The SCOPEDENUMS state in effect at visible-stream position AVisIndex
    // (False = unscoped, the default). Binary search over the event list.
    function ScopedEnumsAt(AVisIndex: Integer): Boolean;
    // The POINTERMATH state in effect at AVisIndex (False = OFF, the default).
    function PointerMathAt(AVisIndex: Integer): Boolean;
    // The REALCOMPATIBILITY state in effect at AVisIndex (False = OFF).
    function RealCompatAt(AVisIndex: Integer): Boolean;
    // The HIGHCHARUNICODE state in effect at AVisIndex (False = OFF, the
    // default): a character escape reads it at its own token.
    function HighCharUnicodeAt(AVisIndex: Integer): Boolean;
    // The TEXTBLOCK state in effect at AVisIndex (PAS_TEXTBLOCK_NATIVE, the
    // default): a multiline literal reads it at its own token (B.6.3).
    function TextBlockAt(AVisIndex: Integer): Integer;
    // Is {$ZEROBASEDSTRINGS} ON at the visible token AVisIndex (7.2.1)?
    function ZeroBasedStringsAt(AVisIndex: Integer): Boolean;
    // The minimum-enum-size in effect at AVisIndex (1 = the default).
    function MinEnumSizeAt(AVisIndex: Integer): Integer;
    // The record field-alignment CAP in effect at AVisIndex (8 = the default).
    function AlignAt(AVisIndex: Integer): Integer;
    // Is the switch AOption (one of PAS_SEMA_SWITCHES) on at visible token
    // AVisIndex? `@X` reads $T at the `@`, a typed constant $J at its name,
    // a parameter $P at its name, a routine's Result $X at its block.
    function SwitchAt(AVisIndex: Integer; AOption: TPasOption): Boolean;
    // Are assertions on ($C+) at visible token AVisIndex? An Assert reads
    // the switch at the token after its call (spec 5.8.2).
    function AssertionsAt(AVisIndex: Integer): Boolean;
    // Is optimization on ($O+) at visible token AVisIndex? A body reads it
    // at the token after the outermost routine's final end, where its hints
    // state is read (spec 5.8.7).
    function OptimizationAt(AVisIndex: Integer): Boolean;
    // Is complete Boolean evaluation on ($B+) at visible token AVisIndex?
    // An `and` / `or` reads it at the token after its operands (H2445's
    // row line, spec 6.4.1).
    function BoolEvalAt(AVisIndex: Integer): Boolean;
    // Are range checks ($R+) / overflow checks ($Q+) on at visible token
    // AVisIndex? A statement that changes a variable in place reads them at
    // its own first token (spec 5.8.3).
    function RangeChecksAt(AVisIndex: Integer): Boolean;
    function OverflowChecksAt(AVisIndex: Integer): Boolean;
    // The last {$APPTYPE} taken before visible position AVisIndex: False
    // when there is none, else AConsole says which.
    function AppTypeBefore(AVisIndex: Integer; out AConsole: Boolean): Boolean;
    { The hints / warnings state at visible token AVisIndex: the start state
      with every live directive written before that token applied (spec
      1.3.6). WHICH token to ask is the message's own rule - the token after
      the name for W1000, the token after a routine's final `end` for the
      flow messages. A binary search over WarnRefs; no rows, no search. }
    function WarnAt(AVisIndex: Integer): TPasWarnSettings;
    { The state after the first ASeq rows of WarnRefs - where a directive
      that recorded that count stood (TPasMessageRef.WarnSeq,
      TPasPPDiagnostic.WarnSeq). }
    function WarnAfter(ASeq: Integer): TPasWarnSettings;
    { How many WarnRefs rows are in effect at AVisIndex: WarnAt(AVisIndex) is
      WarnAfter of it. }
    function WarnSeqAt(AVisIndex: Integer): Integer;
    { THE QUERY: is message AKind + ANumber ('W', 1000) reported at visible
      token AVisIndex, and as what (PasMessageVerdict over WarnAt, with no
      record copied)? MessageAfter is the same for a row count. }
    function MessageAt(AVisIndex: Integer; AKind: Char; ANumber: Integer;
      out ASeverity: TPasSeverity): Boolean;
    function MessageAfter(ASeq: Integer; AKind: Char; ANumber: Integer;
      out ASeverity: TPasSeverity): Boolean;
    { Where dcc reads again after a final `end.` (spec 1.1.1): AFrom is the
      offset just past that `.` in file AFileId. From there the text is
      skipped as a conditional branch not taken is - conditionals matched,
      no other directive read - up to the $ENDIF / $IFEND that closes the
      OUTERMOST conditional open at the `end.`; the result is the offset
      past it, or the file's length when none is open or it is never
      closed. Reads the file's text: before DemoteText. }
    function SkipAfterFinalEnd(AFileId, AFrom: Integer): Integer;
  end;

const
  { The compiler the analyzer emulates when the host names none - see
    PasTree.Platforms, which republishes it under the same name. }
  DEFAULT_COMPILER_VERSION = 37.0;

  // The {$TEXTBLOCK} settings (B.6.3): the line break a multiline
  // literal's value holds. NATIVE is the target's, CR LF on Windows.
  PAS_TEXTBLOCK_NATIVE = 0;
  PAS_TEXTBLOCK_CR = 1;
  PAS_TEXTBLOCK_LF = 2;
  PAS_TEXTBLOCK_CRLF = 3;

  // The long name of each tracked option, the one its long-form directive
  // spells - '' for E, F, K and N, letters with no switch of their own.
  PAS_OPTION_NAMES: array[TPasOption] of string = (
    'ALIGN', 'BOOLEVAL', 'ASSERTIONS', 'DEBUGINFO', '', '', 'IMPORTEDDATA',
    'LONGSTRINGS', 'IOCHECKS', 'WRITEABLECONST', '', 'LOCALSYMBOLS',
    'TYPEINFO', '', 'OPTIMIZATION', 'OPENSTRINGS', 'OVERFLOWCHECKS',
    'RANGECHECKS', 'STACKCHECKS', 'TYPEDADDRESS', 'SAFEDIVIDE',
    'VARSTRINGCHECKS', 'STACKFRAMES', 'EXTENDEDSYNTAX', 'REFERENCEINFO',
    'MINENUMSIZE', 'SCOPEDENUMS', 'RTTI', 'VARPROPSETTER', 'LEGACYIFEND');

type
  TPasDefines = class
  private
    FMap: TDictionary<string, Boolean>;
    constructor Create(ACapacity: Integer); overload;   // Clone's pre-size
  public
    constructor Create; overload;
    constructor Create(const ANames: array of string); overload;
    destructor Destroy; override;
    procedure Define(const AName: string);
    procedure Undefine(const AName: string);
    function IsDefined(const AName: string): Boolean;
    function Clone: TPasDefines;
    // Every defined name, sorted case-insensitively - the enumeration a
    // "list all defines" command needs; nothing in preprocessing reads it.
    function Names: TArray<string>;
  end;

  { Answers a `$IF Declared(X)` guard. The preprocessor cannot: the symbol
    table it would need is built from the token stream this very decision
    produces. So the question is handed OUT to whoever has one - see
    TPasSemaProject.RunDeclaredPass, which supplies it on a second pass once
    every unit has a model. Nil means "nobody can answer", the ordinary
    first-pass state.

    A three-state answer, because "I do not know" is a real and common case:
    the RESULT says whether the query could answer at all, ADeclared is the
    answer when it could. A query that knows only the compiler-provided names
    can run on the FIRST pass - it needs no models - and takes the big RTL
    units out of the second pass entirely, which is most of what that pass
    would otherwise cost.

    APos says where the directive stands. dcc answers the asking unit's OWN
    names by position - declared above the directive and in scope there -
    so an oracle that answers those needs it; one that answers only from
    outside the unit ignores it (TPasCondPos). }
  TPasDeclaredQuery = reference to function(const AName: string;
    const APos: TPasCondPos; out ADeclared: Boolean): Boolean;

  // A preprocessor's conditional-symbol spellings: Intern returns the one heap
  // string of a slice's exact (case-sensitive) text, so DefineRefs rows share
  // their Name - and a slice already pooled costs no allocation at all.
  // Per instance and single-threaded, like the preprocessor itself.
  // Open addressing, pow2 capacity, at most half full, FNV-1a over the chars.
  TPasSpellingPool = record
  private
    FSlots: TArray<string>;
    FCount: Integer;
    procedure Grow;
  public
    function Intern(AText: PChar; ALen: Integer): string;
  end;

  TPasPreprocessor = class
  private type
    // The long switch names HandleDirective acts on, classified from the
    // directive's slice (ClassifyLongSwitch); lsNone is every other long
    // word - EXTERNALSYM, REGION, HPPEMIT, WARN ... - passthrough trivia,
    // dropped before anything is materialized.
    TLongSwitch = (lsNone, lsRangeChecks, lsOverflowChecks, lsIOChecks,
      lsOptimization, lsBoolEval, lsWriteableConst, lsTypedAddress,
      lsExtendedSyntax, lsLongStrings, lsStackFrames, lsSafeDivide,
      lsOpenStrings, lsAssertions, lsDebugInfo, lsLocalSymbols,
      lsReferenceInfo, lsTypeInfo, lsDefinitionInfo, lsStackChecks, lsYD,
      lsAppType, lsImportedData, lsVarStringChecks, lsScopedEnums, lsRtti,
      lsMinEnumSize, lsAlign, lsVarPropSetter, lsLegacyIfEnd, lsPointerMath,
      lsMethodInfo, lsZeroBasedStrings, lsHighCharUnicode, lsTextBlock,
      lsRealCompat);
  private type
    // One open conditional: whether the code around it is live
    // (ParentActive), whether a branch has been taken (AnyTaken), whether the
    // current branch is live (ThisActive) and whether an $ELSE was met; and
    // its opening directive (OpenFile, OpenStart, OpenLen) for the
    // unterminated-conditional diagnostics. WantsIfEnd: the closer
    // {$LEGACYIFEND ON} requires is $IFEND - an $IF opened it, or an
    // $ELSEIF continued it (dcc64 37.0: `{$IFDEF X}{$ELSEIF Y}{$ENDIF}` is
    // E2029 there, 1.3.2).
    TCondFrame = record
      ParentActive: Boolean;
      AnyTaken: Boolean;
      ThisActive: Boolean;
      SeenElse: Boolean;
      WantsIfEnd: Boolean;
      OpenFile: Integer;
      OpenStart: Integer;
      OpenLen: Integer;
    end;
  private
    FSourceManager: TPasSourceManager;
    FBaseDefines: TPasDefines;   // caller-owned project defines
    FDefines: TPasDefines;       // per-run clone: $DEFINE is unit-local!
    // The option state at the cursor; the positional options' changes are
    // journaled (TPasStateEvent) by their setters.
    FOpt: TPasOptState;
    FScopedEnumsEvents: TList<TPasStateEvent>;
    FPointerMathEvents: TList<TPasStateEvent>;
    FRealCompatEvents: TList<TPasStateEvent>;
    // {$HIGHCHARUNICODE}: its state and the journal of its changes.
    FHighChar: Boolean;
    FHighCharEvents: TList<TPasStateEvent>;
    FTextBlockEvents: TList<TPasStateEvent>;
    FZeroBasedEvents: TList<TPasStateEvent>;
    FMinEnumEvents: TList<TPasStateEvent>;
    FAlignEvents: TList<TPasStateEvent>;
    // PAS_SEMA_SWITCHES - journaled by AddOptionRef, which sees every option
    // change; FSemaSwitches is the mask last journaled.
    FSwitchEvents: TList<TPasStateEvent>;
    FSemaSwitches: Integer;
    // $C and $O - journaled by AddOptionRef as the mask above; FFlowSwitches
    // the mask last journaled.
    FFlowEvents: TList<TPasStateEvent>;
    FFlowSwitches: Integer;
    FDefineRefs: TList<TPasDefineRef>;
    FDefineNames: TPasSpellingPool;   // DefineRefs' Name, across runs
    FIncludeRefs: TList<TPasIncludeRef>;
    FIfNameRefs: TList<TPasIfNameRef>;
    FSwitchStack: TStack<TPasOptState>;
    FOptionRefs: TList<TPasOptionRef>;
    FWarnRefs: TList<TPasWarnRef>;
    FMessages: TList<TPasMessageRef>;
    FRejects: TList<TPasRejectRef>;
    // The open {$PUSHOPT}s, beside FSwitchStack: file id, offset.
    FPushSites: TList<TPair<Integer, Integer>>;
    // How many of them were open when the file being read began, less the
    // ones it has popped since: a {$POPOPT} at that depth has no {$PUSHOPT}
    // of its own file to match (W1078, 1.3.4).
    FPushBase: Integer;
    FTouched: TPasOptions;   // what the directive being handled wrote
    FStartState: TPasOptState;
    FProgramFile: string;
    FProgramDefines: TPasDefines;   // caller-owned; nil = FBaseDefines
    FAppTypeEvents: TList<TPasAppTypeEvent>;
    FFileNames: TList<string>;
    FFiles: TList<TPasTokenStream>;
    // Inside a live asm body: the lexing mode ProcessFile wants for live
    // text, across include boundaries (F26).
    FLiveAsm: Boolean;
    // StopAtImplementation (light mode): the property, whether this run has
    // stopped, and where it is - 0 before the first live `implementation`,
    // 1 right after it, 2 inside the `uses` clause that follows.
    FStopAtImpl: Boolean;
    FStopped: Boolean;
    FStopPhase: Integer;
    // The kind of the last live visible token: an `asm` after a dot is a
    // member name, not a block (spec B.8, the lexer's rule).
    FLastVisKind: TPasTokenKind;
    // The visible stream being built: FVisibleCount tokens in an array kept,
    // capacity and all, for the next file. An array and a count, not a list:
    // a list's Add is a call per visible token (AddVisible).
    FVisible: TArray<TPasVisibleToken>;
    FVisibleCount: Integer;
    FSkipped: TObjectList<TList<TPasSkippedRegion>>;
    FDeadDirectives: TObjectList<TList<TPasSkippedRegion>>;
    FDiags: TList<TPasPPDiagnostic>;
    FRttiNames: TList<TPasRttiName>;
    FIncludePathStack: TList<string>;
    // Conditional stack - shared across include boundaries (a tolerance,
    // diagnosed: see the unit header), one TCondFrame per open conditional;
    // FCondBase is the depth at which the file being processed began - an
    // entry below it is its includer's.
    FCond: TList<TCondFrame>;
    FCondBase: Integer;
    FCompilerVersion: Double;
    FTarget: TPasBuiltinTarget;
    FOnDeclared: TPasDeclaredQuery;
    FOnSymbol: TPasCondSymbolQuery;
    FUnresolvedDeclared: TList<string>;
    FDeclaredAsks: TList<TPasDeclaredAsk>;
    FUnresolvedSymbols: TList<TPasUnresolvedSymbol>;
    // The lexer's working array, kept for the next file like FVisible's
    // capacity (TPasLexer.Tokenize's scratch overload).
    FTokScratch: TArray<TPasToken>;
    FParseScratch: TObject;
    function Active: Boolean;
    procedure Diag(ACode: TPasPPDiagCode; AFileId, AStart, ALen: Integer;
      const ADetail: string = '');
    procedure DiagUn(ACode: TPasPPDiagCode; AFileId, AStart, ALen: Integer;
      const ADetail: string;
      const AUnanswered: TArray<TPasUnresolvedSymbol>);
    procedure MarkSkipped(AFileId, AStart, AEnd: Integer);
    procedure GrowVisible;
    procedure AddVisible(AFileId, ATokenIndex: Integer); inline;
    procedure ProcessFile(AFileId: Integer);
    procedure HandleDirective(AFileId: Integer; const AToken: TPasToken);
    procedure HandleInclude(AFileId: Integer; const AToken: TPasToken;
      const AArg: string);
    { Opens a conditional at AToken: the code around it live or not
      (AParent), its first branch taken or not. }
    procedure PushCond(AFileId: Integer; const AToken: TPasToken;
      AParent, ATaken, AWantsIfEnd: Boolean);
    procedure CheckCrossInclude(AFileId: Integer; const AToken: TPasToken;
      ATop: Integer);
    procedure ResetOptions;
    function ApplySwitches(const ABody: string): Integer;
    procedure ApplyLongSwitch(AKind: TLongSwitch; const AArg: string);
    procedure AddOptionRef(AFileId: Integer; const AToken: TPasToken;
      AKind: TPasOptionRefKind);
    procedure AddWarnRef(AFileId: Integer; const AToken: TPasToken);
    procedure AddReject(AFileId, AStart, ANumber: Integer; const AText: string);
    procedure CheckDirectiveForm(AFileId: Integer; const AToken: TPasToken;
      AText: PChar; ALen: Integer);
    procedure CheckDirectiveFormRows(AFileId: Integer; const AToken: TPasToken;
      AText: PChar; ALen: Integer);
    procedure DirError(AFileId: Integer; const AToken: TPasToken;
      const ARow: string);
    procedure NoteOpenPush(AFileId: Integer);
    // The $WARN, $WARNINGS, $HINTS and $MESSAGE directives (spec 1.3.6):
    // AWord / AWordLen the directive word, AArg / AArgLen what follows it.
    // False when the word is none of them.
    function HandleWarnDirective(AFileId: Integer; const AToken: TPasToken;
      AWord: PChar; AWordLen: Integer; AArg: PChar; AArgLen: Integer): Boolean;
    procedure Journal(AEvents: TList<TPasStateEvent>; AValue: Integer);
    procedure SetScopedEnums(AValue: Boolean);
    procedure SetPointerMath(AValue: Boolean);
    procedure SetRealCompat(AValue: Boolean);
    procedure SetTextBlock(AValue: Integer);
    procedure SetZeroBased(AValue: Boolean);
    procedure SetMinEnumSize(AValue: Integer);
    procedure SetAlign(AValue: Integer);
    procedure ApplyRtti(const AArg: string);
    procedure CheckRtti(AFileId: Integer; const AToken: TPasToken;
      const AArg: string);
    // AExprStart: file offset of AExpr's first character, so the
    // `Defined(X)` spans CondEval reports relative to the text can be recorded
    // as DefineRefs in file coordinates. AActive: the enclosing state, the
    // flag those refs carry.
    function EvalIfExpression(const AExpr: string; AFileId, AExprStart: Integer;
      AActive: Boolean; const AToken: TPasToken): Boolean;
    // An expression that is not evaluated - a `$ELSEIF` after a taken
    // branch, a `$IF` in a skipped region - still names what it names: its
    // refs are recorded from a parse alone (Alex, 2026-10-09: no hint on
    // MACOS in `{$ELSEIF Defined(MACOS)}` after a taken `$IF`).
    procedure RecordUnevaluatedIf(const AExpr: string; AFileId,
      AExprStart: Integer; AActive: Boolean; const AToken: TPasToken);
  public
    { APointerBytes / AExtendedBytes / ALongBytes / AExtendedAlign
      parameterize SizeOf() in $IF expressions for the target platform
      (TPasPlatformInfo's fields of those names: Win32 4 / 10 / 4 / 8, Win64
      8 / 8 / 4 / 8, OSX64 8 / 16 / 8 / 16). }
    constructor Create(ASourceManager: TPasSourceManager;
      ADefines: TPasDefines; ACompilerVersion: Double = DEFAULT_COMPILER_VERSION;
      APointerBytes: Integer = 8; AExtendedBytes: Integer = 8;
      ALongBytes: Integer = 4; AExtendedAlign: Integer = 8;
      AExtended80Align: Integer = 8);
    destructor Destroy; override;
    { Working memory a parser keeps with this preprocessor for the next unit
      it prepares - the project's TPasNodeScratch (PasTree.Ast), which this
      unit cannot name. Owned: freed with the preprocessor, which a project
      rents one per worker and drops at the end of a run. }
    property ParseScratch: TObject read FParseScratch write FParseScratch;
    { Preprocesses a main file loaded via the source manager. The instance
      can be reused for another file afterwards. }
    function Process(const AFileName: string): TPasPreprocessed;
    { Same, but with the main file's text supplied directly (tests, LSP
      buffers). AFileName is used for include resolution and reporting. }
    function ProcessText(const AFileName, ASource: string): TPasPreprocessed;
    { LIGHT MODE: the next runs stop at the end of the unit's implementation
      `uses` clause - after the first LIVE `implementation`, and after the
      `;` of the `uses` clause when one follows it at once (the part of a
      light unit the parser reads, pmInterfaceAndImplUses). The main file is
      lexed only that far too (TPasLexer.Tokenize's stop); the lexer cannot
      tell a live `implementation` from one in a branch not compiled, so when
      the preprocessor reaches the end of a truncated stream without having
      stopped, it goes on lexing from there in pull mode until a live stop
      or the real end of the text (the resume rule: a dead `implementation`
      in the interface must not cut it). An `implementation` written in an
      include stops the unit there. After a stop no conditional is reported
      unterminated (one may legally span the sections), and what lies after
      it - its skipped regions, define, option, include and `` name rows -
      is not recorded. A pooled preprocessor keeps the value: the caller
      sets it for each run. }
    property StopAtImplementation: Boolean read FStopAtImpl
      write FStopAtImpl;
    // The last run stopped early (StopAtImplementation).
    property Stopped: Boolean read FStopped;
    { Set to answer a `$IF Declared(X)` guard - see TPasDeclaredQuery. While
      set the expression is no longer flagged as needing semantics, because it
      no longer does. }
    property OnDeclared: TPasDeclaredQuery read FOnDeclared write FOnDeclared;
    { The symbol oracle for `$IF` const/SizeOf/Length questions - nil on the
      first pass, supplied by the project's second pass exactly like
      OnDeclared. See TPasCondSymbolQuery. }
    property OnSymbol: TPasCondSymbolQuery read FOnSymbol write FOnSymbol;
    { The switch state every file starts in - dcc's no-config state unless
      the host sets the project's (PasStartOptState). Read at the start of
      each Process/ProcessText call. }
    property StartState: TPasOptState read FStartState write FStartState;
    { The define set for the one file AFile (a full path, compared without
      case) when it differs from the set the instance was created with: a
      program's own text sees CONSOLE only under -CC, while the units
      compiled with it follow its APPTYPE directive (TPasSemaProject.
      ConsoleTarget). ADefines stays the caller's; nil drops the exception. }
    procedure SetProgramDefines(const AFile: string; ADefines: TPasDefines);
    { The single-letter switch state as of the end of the last Process/
      ProcessText call -- reset per file (like $DEFINE), so this answers
      "where did the unit leave it", exactly what $IFOPT itself reads.
      1.3.1/1.3.4 (switch directives, $PUSHOPT/$POPOPT) have no AST shape
      of their own to dump -- this is their observation surface, direct
      rather than round-tripped through a conditional's taken/not-taken
      branch (though that path is also tested - see 1.3.1's own case). }
    function SwitchState(ASwitch: Char): Boolean;
    function IfoptValueTaken(const AArg: string): Boolean;
    { Same idea for `SCOPEDENUMS`, whose positional history is already on
      TPasPreprocessed.ScopedEnumsEvents/ScopedEnumsAt -- this is just the
      value at END OF FILE, the one a PUSHOPT/POPOPT round-trip case needs. }
    function ScopedEnumsFinal: Boolean;
    { The `RTTI` directive state as of the end of the last Process/ProcessText call --
      reset per file, same "where did the unit leave it" contract as
      SwitchState/ScopedEnumsFinal. 19.2.1: unlike a plain switch this has
      structured content (mode + three optional visibility-set clauses), so
      it is a record, not a Boolean. }
    function RttiState: TPasRttiState;
    { 13.1.6 `VARPROPSETTER` -- long-form-only ON/OFF, OFF by default, and the
      gate on whether a property SETTER may take a `var` parameter (dcc32
      37.0: without it that declaration is a hard
      `E2282 Property setters cannot take var parameters`, reported at the
      PROPERTY declaration rather than at the setter's own; with it the same
      code compiles). Tracked as state only -- PasTree emits no E2282 of its
      own, so nothing here can turn a legal unit into a reported one. A real
      E2282 check would want this POSITIONALLY (the state at each property's
      declaration site, the way `TPasStateEvent` does for enums), not
      just the end-of-file value this accessor answers. }
    function VarPropSetterFinal: Boolean;
  end;

{ The state a unit starts in under dcc's command-line switches ASwitches, in
  order, each as dcc takes it (`-$D-`, `$O-`, `A4`, `-$YD`; the `-` and `$`
  are optional): dcc's no-config start state (1.3.2: A C D G H I L N O P V X
  Y on, $A8, $Z1) with each applied by the same rules as an in-file
  switch directive. Probed dcc64 37.0: `-$D0` is D-, `-$D1`/`-$D2` D+, `-$YD`
  Y+, `-$A4` A+, `-$A1` A-, `-$Z2` Z+. An argument the rules do not read
  changes nothing. The hints / warnings switches are read too, in dcc's
  command-line form alone - `-H-`, `-W-`, `-W^`, `-W-ID`, `-W+ID`, `-W^ID`
  with the leading `-` and no `$` (PasApplyWarnSwitch; a .dproj's are
  TPasDProj.WarnSwitches) - into the state's Warn, which starts at dcc's
  defaults (spec 1.3.6). }
function PasStartOptState(const ASwitches: array of string): TPasOptState;

{ The PAS_SEMA_SWITCHES of ASwitches as a SwitchEvents mask. }
function PasSemaSwitchMask(const ASwitches: TPasSwitchState): Integer;

{ AOption's value in AState as its long form takes it: ON / OFF, the byte
  count of ALIGN and MINENUMSIZE, the RTTI clause (its mode word and each
  category clause given, e.g. `EXPLICIT METHODS([vcPublic])`). }
function PasOptionValue(const AState: TPasOptState;
  AOption: TPasOption): string;

const
  PP_DIAG_MESSAGES: array[TPasPPDiagCode] of string = (
    '$ELSE/$ELSEIF without matching $IF',
    '$ENDIF/$IFEND without matching $IF',
    'Unterminated conditional block',
    'Include file not found',
    'Circular include',
    'Include nesting too deep',
    'Cannot evaluate $IF expression',
    '$IF needs semantic info (unknown leaves guessed False)',
    'Insertion form {$I %...%} is not supported',
    '$POPOPT without $PUSHOPT',
    'Conditional directive acts on a conditional opened outside this ' +
      'include file',
    '$IF closed by $ENDIF, or $IFDEF by $IFEND, under {$LEGACYIFEND ON}',
    'Invalid RTTI directive',
    'Undeclared identifier in an RTTI directive',
    'RTTI visibility set expected',
    'RTTI directive before the module header',
    'Directive error'
  );

implementation

uses
  System.Classes,   // EStreamError: an include that exists and cannot be read
  System.Generics.Defaults,
  PasTree.Lexer,
  // Legal circularity, deliberate: Parser interface-uses THIS unit (for
  // TPasPreprocessed), and CondEval implementation-uses Parser - the `$IF`
  // grammar is the language's own expression grammar, parsed by the one
  // real parser instead of a private re-implementation. Only the EVALUATION
  // lives in CondEval; see its unit comment.
  PasTree.CondEval;

const
  MAX_INCLUDE_DEPTH = 32;
  MAX_COND_NESTING = 32;

type
  { Case-insensitive comparer for the defines dictionary: hashes and compares
    without allocating, where the previous scheme paid a LowerCase(Trim(...))
    copy on EVERY Define/Undefine/IsDefined - i.e. per `$IFDEF` / `Defined()`
    evaluation across the whole closure. The fold is PasFoldChar, the
    identifiers' (audit E2-27, B2-09). }
  TDefinesNameComparer = class(TEqualityComparer<string>)
  public
    function Equals(const Left, Right: string): Boolean; overload; override;
    function GetHashCode(const Value: string): Integer; overload; override;
  end;

var
  GDefinesComparer: IEqualityComparer<string>;

function TDefinesNameComparer.Equals(const Left, Right: string): Boolean;
begin
  Result := PasSameSymbolName(Left, Right);
end;

{ FNV-1a through PasFnv1a (PasTree.Types), whose header holds the overflow
  story: the wraparound is the algorithm, and a host's Debug build with
  overflow checks on turned an unguarded copy into an EAccessViolation in an
  LSP server (2026-09-02). The one hash still written out with its own guard
  is TSemaInstanceComparer.GetHashCode in PasTree.Sema.Project, which mixes
  record fields rather than a run of characters. }
function TDefinesNameComparer.GetHashCode(const Value: string): Integer;
begin
  // FNV-1a over the symbol fold: an identifier's and 14 letter pairs more
  // (PasFoldSymbolChar; local/probe-b65 D, DF1-DF5).
  Result := Integer(PasSymbolHash(Value));
end;

{ Directive text helpers ---------------------------------------------------- }

type
  // Every directive HandleDirective dispatches on by NAME. pdSwitch is any
  // single-letter word except I (which is {$I file} or the {$I+}/{$I-} switch,
  // told apart by its argument); pdLong is every other multi-letter word -
  // the tracked long switches and passthrough trivia alike.
  TPPDirKind = (pdLong, pdSwitch, pdIfdef, pdIfndef, pdIf, pdIfopt, pdElseif,
    pdElse, pdEndif, pdDefine, pdUndef, pdInclude, pdPushopt, pdPopopt);

// Classifies the directive word without materializing a string. AText/ALen is
// the word run ([A-Za-z]+) at the start of the directive body.
function ClassifyDirective(AText: PChar; ALen: Integer): TPPDirKind;
begin
  Result := pdLong;
  if ALen = 1 then
  begin
    if (AText^ = 'I') or (AText^ = 'i') then
      Exit(pdInclude);
    Exit(pdSwitch);
  end;
  case AText^ of
    'I', 'i':
      if SliceEqualsWord(AText, ALen, 'IF') then Exit(pdIf)
      else if SliceEqualsWord(AText, ALen, 'IFDEF') then Exit(pdIfdef)
      else if SliceEqualsWord(AText, ALen, 'IFNDEF') then Exit(pdIfndef)
      else if SliceEqualsWord(AText, ALen, 'IFOPT') then Exit(pdIfopt)
      else if SliceEqualsWord(AText, ALen, 'IFEND') then Exit(pdEndif)
      else if SliceEqualsWord(AText, ALen, 'INCLUDE') then Exit(pdInclude);
    'E', 'e':
      if SliceEqualsWord(AText, ALen, 'ENDIF') then Exit(pdEndif)
      else if SliceEqualsWord(AText, ALen, 'ELSE') then Exit(pdElse)
      else if SliceEqualsWord(AText, ALen, 'ELSEIF') then Exit(pdElseif);
    'D', 'd':
      if SliceEqualsWord(AText, ALen, 'DEFINE') then Exit(pdDefine);
    'U', 'u':
      if SliceEqualsWord(AText, ALen, 'UNDEF') then Exit(pdUndef);
    'P', 'p':
      if SliceEqualsWord(AText, ALen, 'PUSHOPT') then Exit(pdPushopt)
      else if SliceEqualsWord(AText, ALen, 'POPOPT') then Exit(pdPopopt);
  end;
end;

const
  cLongSwitchNames: array[TPasPreprocessor.TLongSwitch] of string = ('',
    'RANGECHECKS', 'OVERFLOWCHECKS', 'IOCHECKS', 'OPTIMIZATION', 'BOOLEVAL',
    'WRITEABLECONST', 'TYPEDADDRESS', 'EXTENDEDSYNTAX', 'LONGSTRINGS',
    'STACKFRAMES', 'SAFEDIVIDE', 'OPENSTRINGS', 'ASSERTIONS', 'DEBUGINFO',
    'LOCALSYMBOLS', 'REFERENCEINFO', 'TYPEINFO', 'DEFINITIONINFO',
    'STACKCHECKS', 'YD', 'APPTYPE', 'IMPORTEDDATA', 'VARSTRINGCHECKS',
    'SCOPEDENUMS', 'RTTI', 'MINENUMSIZE', 'ALIGN', 'VARPROPSETTER',
    'LEGACYIFEND', 'POINTERMATH', 'METHODINFO',
    'ZEROBASEDSTRINGS', 'HIGHCHARUNICODE', 'TEXTBLOCK', 'REALCOMPATIBILITY');

// The long switch the word AText/ALen names (any case), lsNone for any other
// - a length test first, so a passthrough word builds no string and compares
// characters only against the few names of its length.
function ClassifyLongSwitch(AText: PChar; ALen: Integer)
  : TPasPreprocessor.TLongSwitch;
begin
  for Result := Succ(lsNone) to High(Result) do
    if (Length(cLongSwitchNames[Result]) = ALen) and
      SliceEqualsWord(AText, ALen, cLongSwitchNames[Result]) then
      Exit;
  Result := lsNone;
end;

{ TPasPreprocessed ----------------------------------------------------------- }

function TPasPreprocessed.VisibleToken(AIndex: Integer): TPasToken;
begin
  Result := Files[Visible[AIndex].FileId].Tokens[Visible[AIndex].TokenIndex];
end;

function TPasPreprocessed.VisibleKind(AIndex: Integer): TPasTokenKind;
begin
  Result :=
    Files[Visible[AIndex].FileId].Tokens[Visible[AIndex].TokenIndex].Kind;
end;

function TPasPreprocessed.VisibleText(AIndex: Integer): string;
begin
  Result := Files[Visible[AIndex].FileId].TokenText(
    Files[Visible[AIndex].FileId].Tokens[Visible[AIndex].TokenIndex]);
end;

function TPasPreprocessed.VisibleTextEquals(AIndex: Integer;
  const AWord: string): Boolean;
var
  LText: PChar;
  LLen: Integer;
begin
  VisibleSlice(AIndex, LText, LLen);
  Result := SliceEqualsWord(LText, LLen, AWord);
end;

procedure TPasPreprocessed.VisibleSlice(AIndex: Integer; out AText: PChar;
  out ALen: Integer);
var
  LFileId, LTokIdx: Integer;
begin
  LFileId := Visible[AIndex].FileId;
  LTokIdx := Visible[AIndex].TokenIndex;
  // Pointer() keeps the string field's refcount untouched; the slice is only
  // valid while this record (and its Files) stay alive, which every caller
  // guarantees by holding the TPasPreprocessed itself.
  AText := PChar(Pointer(Files[LFileId].Source)) +
    Files[LFileId].Tokens[LTokIdx].Start;
  ALen := Files[LFileId].Tokens[LTokIdx].Len;
end;

function TPasPreprocessed.IsSkipped(AFileId, AOffset: Integer): Boolean;
var
  LLo, LHi, LMid: Integer;
begin
  Result := False;
  if (AFileId < 0) or (AFileId > High(Skipped)) then
    Exit;
  LLo := 0;
  LHi := High(Skipped[AFileId]);
  while LLo <= LHi do
  begin
    LMid := (LLo + LHi) div 2;
    if AOffset < Skipped[AFileId][LMid].Start then
      LHi := LMid - 1
    else if AOffset >= Skipped[AFileId][LMid].EndPos then
      LLo := LMid + 1
    else
      Exit(True);
  end;
end;

// The value of the last event at or before AVisIndex (the events ascend by
// VisIndex); ADefault when there is none - dcc's default for the option.
function StateAt(const AEvents: TArray<TPasStateEvent>;
  AVisIndex, ADefault: Integer): Integer;
var
  LLo, LHi, LMid: Integer;
begin
  Result := ADefault;
  LLo := 0;
  LHi := High(AEvents);
  while LLo <= LHi do
  begin
    LMid := (LLo + LHi) div 2;
    if AEvents[LMid].VisIndex <= AVisIndex then
    begin
      Result := AEvents[LMid].Value;
      LLo := LMid + 1;
    end
    else
      LHi := LMid - 1;
  end;
end;

function TPasPreprocessed.PointerMathAt(AVisIndex: Integer): Boolean;
begin
  Result := StateAt(PointerMathEvents, AVisIndex, 0) <> 0;   // OFF
end;

function TPasPreprocessed.RealCompatAt(AVisIndex: Integer): Boolean;
begin
  Result := StateAt(RealCompatEvents, AVisIndex, 0) <> 0;   // OFF
end;

function TPasPreprocessed.TextBlockAt(AVisIndex: Integer): Integer;
begin
  if TextBlockEvents = nil then
    Result := PAS_TEXTBLOCK_NATIVE
  else
    Result := StateAt(TextBlockEvents, AVisIndex, PAS_TEXTBLOCK_NATIVE);
end;

function TPasPreprocessed.ZeroBasedStringsAt(AVisIndex: Integer): Boolean;
begin
  Result := (ZeroBasedEvents <> nil) and
    (StateAt(ZeroBasedEvents, AVisIndex, 0) <> 0);   // OFF
end;

function TPasPreprocessed.HighCharUnicodeAt(AVisIndex: Integer): Boolean;
begin
  Result := (HighCharEvents <> nil) and
    (StateAt(HighCharEvents, AVisIndex, 0) <> 0);   // OFF
end;

function TPasPreprocessed.ScopedEnumsAt(AVisIndex: Integer): Boolean;
begin
  Result := StateAt(ScopedEnumsEvents, AVisIndex, 0) <> 0;   // OFF
end;

function TPasPreprocessed.MinEnumSizeAt(AVisIndex: Integer): Integer;
begin
  Result := StateAt(MinEnumEvents, AVisIndex, 1);   // {$Z1}
end;

function TPasPreprocessed.AppTypeBefore(AVisIndex: Integer;
  out AConsole: Boolean): Boolean;
var
  LIdx: Integer;
begin
  AConsole := False;
  for LIdx := High(AppTypeEvents) downto 0 do
    if AppTypeEvents[LIdx].VisIndex <= AVisIndex then
    begin
      AConsole := AppTypeEvents[LIdx].Console;
      Exit(True);
    end;
  Result := False;
end;

function TPasPreprocessed.AlignAt(AVisIndex: Integer): Integer;
begin
  Result := StateAt(AlignEvents, AVisIndex, 8);   // {$A8}
end;

function TPasPreprocessed.SwitchAt(AVisIndex: Integer;
  AOption: TPasOption): Boolean;
begin
  Result := StateAt(SwitchEvents, AVisIndex, PAS_SEMA_SWITCH_DEFAULT) and
    (1 shl Ord(AOption)) <> 0;
end;

function TPasPreprocessed.AssertionsAt(AVisIndex: Integer): Boolean;
begin
  Result := StateAt(FlowEvents, AVisIndex, 3) and 1 <> 0;   // {$C+}
end;

function TPasPreprocessed.OptimizationAt(AVisIndex: Integer): Boolean;
begin
  Result := StateAt(FlowEvents, AVisIndex, 3) and 2 <> 0;   // {$O+}
end;

function TPasPreprocessed.BoolEvalAt(AVisIndex: Integer): Boolean;
begin
  Result := StateAt(FlowEvents, AVisIndex, 3) and 4 <> 0;   // {$B+}
end;

function TPasPreprocessed.RangeChecksAt(AVisIndex: Integer): Boolean;
begin
  Result := StateAt(FlowEvents, AVisIndex, 3) and 8 <> 0;   // {$R+}
end;

function TPasPreprocessed.OverflowChecksAt(AVisIndex: Integer): Boolean;
begin
  Result := StateAt(FlowEvents, AVisIndex, 3) and 16 <> 0;  // {$Q+}
end;

function TPasPreprocessed.WarnSeqAt(AVisIndex: Integer): Integer;
var
  LLo, LHi, LMid: Integer;
begin
  // The count of rows with VisIndex <= AVisIndex (they ascend).
  LLo := 0;
  LHi := Length(WarnRefs);
  while LLo < LHi do
  begin
    LMid := (LLo + LHi) shr 1;
    if WarnRefs[LMid].VisIndex <= AVisIndex then
      LLo := LMid + 1
    else
      LHi := LMid;
  end;
  Result := LLo;
end;

function TPasPreprocessed.WarnAfter(ASeq: Integer): TPasWarnSettings;
begin
  if ASeq > Length(WarnRefs) then
    ASeq := Length(WarnRefs);
  if ASeq <= 0 then
    Result := WarnStart
  else
    Result := WarnRefs[ASeq - 1].State;
end;

function TPasPreprocessed.WarnAt(AVisIndex: Integer): TPasWarnSettings;
begin
  if WarnRefs = nil then
    Result := WarnStart
  else
    Result := WarnAfter(WarnSeqAt(AVisIndex));
end;

function TPasPreprocessed.MessageAfter(ASeq: Integer; AKind: Char;
  ANumber: Integer; out ASeverity: TPasSeverity): Boolean;
begin
  if ASeq > Length(WarnRefs) then
    ASeq := Length(WarnRefs);
  if ASeq <= 0 then
    Result := PasMessageVerdict(WarnStart, AKind, ANumber, ASeverity)
  else
    Result := PasMessageVerdict(WarnRefs[ASeq - 1].State, AKind, ANumber,
      ASeverity);
end;

function TPasPreprocessed.MessageAt(AVisIndex: Integer; AKind: Char;
  ANumber: Integer; out ASeverity: TPasSeverity): Boolean;
begin
  if WarnRefs = nil then
    Result := PasMessageVerdict(WarnStart, AKind, ANumber, ASeverity)
  else
    Result := MessageAfter(WarnSeqAt(AVisIndex), AKind, ANumber, ASeverity);
end;

function TPasPreprocessed.SkipAfterFinalEnd(AFileId, AFrom: Integer): Integer;
var
  LSrc, LText: PChar;
  LIdx, LLen, LNameLen, LOpen, LNest: Integer;
  LKind: TPPDirKind;
begin
  Result := Length(Files[AFileId].Source);
  LSrc := PChar(Pointer(Files[AFileId].Source));
  if LSrc = nil then
    Exit;
  LOpen := 0;   // the conditionals open at AFrom
  LNest := 0;   // the ones opened after it
  for LIdx := 0 to High(Files[AFileId].Tokens) do
  begin
    if Files[AFileId].Tokens[LIdx].Kind <> tkDirective then
      Continue;
    if (Files[AFileId].Tokens[LIdx].Start >= AFrom) and (LOpen = 0) then
      Exit;
    // The directive's word, as TPasPreprocessor.HandleDirective isolates it.
    LText := LSrc + Files[AFileId].Tokens[LIdx].Start;
    LLen := Files[AFileId].Tokens[LIdx].Len;
    if (LLen >= 2) and (LText^ = '{') then
    begin
      Inc(LText, 2);
      Dec(LLen, 2);
    end
    else if (LLen >= 3) and (LText^ = '(') then
    begin
      Inc(LText, 3);
      Dec(LLen, 3);
    end;
    while (LLen > 0) and (LText^ <= ' ') do
    begin
      Inc(LText);
      Dec(LLen);
    end;
    LNameLen := 0;
    while (LNameLen < LLen) and
          CharInSet(LText[LNameLen], ['A'..'Z', 'a'..'z']) do
      Inc(LNameLen);
    LKind := ClassifyDirective(LText, LNameLen);
    if Files[AFileId].Tokens[LIdx].Start < AFrom then
      case LKind of
        pdIfdef, pdIfndef, pdIf, pdIfopt:
          Inc(LOpen);
        pdEndif:
          if LOpen > 0 then
            Dec(LOpen);
      end
    else
      case LKind of
        pdIfdef, pdIfndef, pdIf, pdIfopt:
          Inc(LNest);
        pdEndif:
          if LNest > 0 then
            Dec(LNest)
          else
          begin
            Dec(LOpen);
            if LOpen = 0 then
              Exit(Files[AFileId].Tokens[LIdx].Start +
                Files[AFileId].Tokens[LIdx].Len);
          end;
      end;
  end;
end;

function PasSemaSwitchMask(const ASwitches: TPasSwitchState): Integer;
var
  LOpt: TPasOption;
begin
  Result := 0;
  for LOpt in PAS_SEMA_SWITCHES do
    if ASwitches[Chr(Ord('A') + Ord(LOpt))] then
      Result := Result or (1 shl Ord(LOpt));
end;

{ TPasSpellingPool ----------------------------------------------------------- }

function SpellingHash(AText: PChar; ALen: Integer): Cardinal;
begin
  Result := PasFnv1a(AText, ALen, False);
end;

procedure TPasSpellingPool.Grow;
var
  LOld: TArray<string>;
  LIdx, LSlot, LMask: Integer;
begin
  LOld := FSlots;
  FSlots := nil;
  if Length(LOld) = 0 then
    SetLength(FSlots, 64)
  else
    SetLength(FSlots, Length(LOld) * 2);
  LMask := High(FSlots);
  for LIdx := 0 to High(LOld) do
    if Pointer(LOld[LIdx]) <> nil then
    begin
      LSlot := Integer(SpellingHash(PChar(Pointer(LOld[LIdx])),
        Length(LOld[LIdx])) and Cardinal(LMask));
      while Pointer(FSlots[LSlot]) <> nil do
        LSlot := (LSlot + 1) and LMask;
      FSlots[LSlot] := LOld[LIdx];
    end;
end;

function TPasSpellingPool.Intern(AText: PChar; ALen: Integer): string;
var
  LSlot, LMask: Integer;
begin
  if ALen <= 0 then
    Exit('');
  if FCount * 2 >= Length(FSlots) then
    Grow;
  LMask := High(FSlots);
  LSlot := Integer(SpellingHash(AText, ALen) and Cardinal(LMask));
  while Pointer(FSlots[LSlot]) <> nil do
  begin
    if (Length(FSlots[LSlot]) = ALen) and
       CompareMem(Pointer(FSlots[LSlot]), AText, ALen * SizeOf(Char)) then
      Exit(FSlots[LSlot]);
    LSlot := (LSlot + 1) and LMask;
  end;
  SetString(Result, AText, ALen);
  FSlots[LSlot] := Result;
  Inc(FCount);
end;

{ TPasDefines ---------------------------------------------------------------- }

constructor TPasDefines.Create;
begin
  inherited Create;
  FMap := TDictionary<string, Boolean>.Create(GDefinesComparer);
end;

constructor TPasDefines.Create(ACapacity: Integer);
begin
  inherited Create;
  FMap := TDictionary<string, Boolean>.Create(ACapacity, GDefinesComparer);
end;

constructor TPasDefines.Create(const ANames: array of string);
var
  LName: string;
begin
  Create;
  for LName in ANames do
    Define(LName);
end;

destructor TPasDefines.Destroy;
begin
  FMap.Free;
  inherited;
end;

// Trim only: the comparer folds case at hash/compare time, so no lowered
// copy is materialized (and Trim itself returns the SAME string, refcount
// bump only, when there is nothing to trim - the overwhelmingly common case).
procedure TPasDefines.Define(const AName: string);
begin
  FMap.AddOrSetValue(Trim(AName), True);
end;

procedure TPasDefines.Undefine(const AName: string);
begin
  FMap.Remove(Trim(AName));
end;

function TPasDefines.IsDefined(const AName: string): Boolean;
begin
  Result := FMap.ContainsKey(Trim(AName));
end;

// Names and Clone enumerate the dictionary itself, never FMap.Keys: the RTL
// creates the Keys collection lazily, writing a field of the dictionary
// without a lock, and a base define set is cloned by many preprocessors at
// once (TPasProject.ParseFiles) - each losing creation leaked a collection.
// The pair enumerator is a fresh object per loop and writes nothing shared.

function TPasDefines.Names: TArray<string>;
var
  LIdx: Integer;
begin
  SetLength(Result, FMap.Count);
  LIdx := 0;
  for var LPair in FMap do
  begin
    Result[LIdx] := LPair.Key;
    Inc(LIdx);
  end;
  TArray.Sort<string>(Result, TIStringComparer.Ordinal);
end;

function TPasDefines.Clone: TPasDefines;
begin
  // Pre-sized: this runs once per FILE (defines are unit-local), and growing
  // through rehashes cost more than the clone itself.
  Result := TPasDefines.Create(FMap.Count);
  for var LPair in FMap do
    Result.FMap.Add(LPair.Key, True);
end;

{ TPasPreprocessor ----------------------------------------------------------- }

constructor TPasPreprocessor.Create(ASourceManager: TPasSourceManager;
  ADefines: TPasDefines; ACompilerVersion: Double;
  APointerBytes: Integer; AExtendedBytes: Integer; ALongBytes: Integer;
  AExtendedAlign: Integer; AExtended80Align: Integer);
begin
  inherited Create;
  FSourceManager := ASourceManager;
  FBaseDefines := ADefines;
  FCompilerVersion := ACompilerVersion;
  FTarget := PasBuiltinTargetOf(APointerBytes, AExtendedBytes, AExtendedAlign,
    ALongBytes, AExtended80Align);
  FSwitchStack := TStack<TPasOptState>.Create;
  FOptionRefs := TList<TPasOptionRef>.Create;
  FWarnRefs := TList<TPasWarnRef>.Create;
  FMessages := TList<TPasMessageRef>.Create;
  FRejects := TList<TPasRejectRef>.Create;
  FPushSites := TList<TPair<Integer, Integer>>.Create;
  FScopedEnumsEvents := TList<TPasStateEvent>.Create;
  FPointerMathEvents := TList<TPasStateEvent>.Create;
  FRealCompatEvents := TList<TPasStateEvent>.Create;
  FHighCharEvents := TList<TPasStateEvent>.Create;
  FTextBlockEvents := TList<TPasStateEvent>.Create;
  FZeroBasedEvents := TList<TPasStateEvent>.Create;
  FMinEnumEvents := TList<TPasStateEvent>.Create;
  FAlignEvents := TList<TPasStateEvent>.Create;
  FSwitchEvents := TList<TPasStateEvent>.Create;
  FFlowEvents := TList<TPasStateEvent>.Create;
  FDefineRefs := TList<TPasDefineRef>.Create;
  FIncludeRefs := TList<TPasIncludeRef>.Create;
  FIfNameRefs := TList<TPasIfNameRef>.Create;
  FFileNames := TList<string>.Create;
  FFiles := TList<TPasTokenStream>.Create;
  FSkipped := TObjectList<TList<TPasSkippedRegion>>.Create(True);
  FDeadDirectives := TObjectList<TList<TPasSkippedRegion>>.Create(True);
  FDiags := TList<TPasPPDiagnostic>.Create;
  FRttiNames := TList<TPasRttiName>.Create;
  FIncludePathStack := TList<string>.Create;
  FUnresolvedDeclared := TList<string>.Create;
  FDeclaredAsks := TList<TPasDeclaredAsk>.Create;
  FUnresolvedSymbols := TList<TPasUnresolvedSymbol>.Create;
  FCond := TList<TCondFrame>.Create;
  FAppTypeEvents := TList<TPasAppTypeEvent>.Create;
  FStartState := PasStartOptState([]);
  ResetOptions;
end;

procedure TPasPreprocessor.SetProgramDefines(const AFile: string;
  ADefines: TPasDefines);
begin
  FProgramFile := AFile;
  FProgramDefines := ADefines;
end;

function TPasPreprocessor.SwitchState(ASwitch: Char): Boolean;
begin
  Result := FOpt.Switches[UpCase(ASwitch)] or
    ((UpCase(ASwitch) = 'M') and FOpt.MethodInfo);
end;

// A digit form of `{$IFOPT}` (`A8`, `Z1`, `D2`, `YD`; the caller checked
// its shape): is the option's value the one written (1.3.2)?
function TPasPreprocessor.IfoptValueTaken(const AArg: string): Boolean;
var
  LIdx, LNum, LLevel: Integer;
begin
  case UpCase(AArg[1]) of
    'A':
      begin
        LNum := 0;
        LIdx := 2;
        while (LIdx <= Length(AArg)) and CharInSet(AArg[LIdx], ['0'..'9']) and
              (LNum < 1000) do
        begin
          LNum := LNum * 10 + Ord(AArg[LIdx]) - Ord('0');
          Inc(LIdx);
        end;
        Result := FOpt.Align = LNum;
      end;
    'Z':
      Result := FOpt.MinEnumSize = Ord(AArg[2]) - Ord('0');
    'D':
      begin
        if not FOpt.Switches['D'] then
          LLevel := 0
        else if FOpt.DebugLevel1 then
          LLevel := 1
        else
          LLevel := 2;
        Result := LLevel = Ord(AArg[2]) - Ord('0');
      end;
  else
    Result := FOpt.Switches['Y'] and not FOpt.YRefs;
  end;
end;

function TPasPreprocessor.ScopedEnumsFinal: Boolean;
begin
  Result := FOpt.ScopedEnums;
end;

function TPasPreprocessor.RttiState: TPasRttiState;
begin
  Result := FOpt.Rtti;
end;

function TPasPreprocessor.VarPropSetterFinal: Boolean;
begin
  Result := FOpt.VarPropSetter;
end;


// dcc's no-config start state, the same on every dcc 37.0 target (probed
// with $IFOPT over A..Z: A C D G H I L N O P V X Y on).
function NoConfigOptState: TPasOptState;
var
  LCh: Char;
begin
  Result := Default(TPasOptState);
  for LCh := 'A' to 'Z' do
    Result.Switches[LCh] := False;
  Result.Switches['A'] := True;   // field alignment: the default IS {$A8}, so '+'
  Result.Switches['C'] := True;   // assertions
  Result.Switches['D'] := True;   // debug info
  Result.Switches['G'] := True;   // imported data
  Result.Switches['H'] := True;   // long strings
  Result.Switches['I'] := True;   // I/O checking
  Result.Switches['L'] := True;   // local symbols
  Result.Switches['N'] := True;   // numeric coprocessor (obsolete, still N+)
  Result.Switches['O'] := True;   // optimization
  Result.Switches['P'] := True;   // open strings
  Result.Switches['V'] := True;   // var-string checks
  Result.Switches['X'] := True;   // extended syntax
  Result.Switches['Y'] := True;   // symbol reference info
  Result.MinEnumSize := 1;        // {$Z1}
  Result.Align := 8;              // {$A8}
  Result.Warn := PasWarnDefaults; // hints and warnings on (1.3.6)
end;

procedure TPasPreprocessor.ResetOptions;
begin
  // Re-applied per processed file: option changes are unit-local, like
  // defines. The switches start as the host's (StartState), dcc's no-config
  // state by default - see PasStartOptState; everything else at dcc's
  // defaults (SCOPEDENUMS OFF, $Z1, $A8, RTTI inherit, VARPROPSETTER OFF
  // (13.1.6)). ProcessText then journals the host's $A / $Z start.
  FOpt := NoConfigOptState;
  FOpt.Switches := FStartState.Switches;
  FOpt.DebugLevel1 := FStartState.DebugLevel1;
  FOpt.YRefs := FStartState.YRefs;
  FOpt.Warn := FStartState.Warn;
end;

// One group of single-letter switches - `X+`, `X-`, `X+,Y-`, `Zn`, `An`,
// `Dn`, `YD` - applied to AState, the one reader of an in-file `{$...}`
// switch and of a command-line `-$...` (PasStartOptState). Anything else
// (`R *.res`) ends the group with no state to track. ATouched gains each
// letter the group wrote (TPasOptionRef).
//
// The items are joined by ONE comma and nothing else (1.3.1; dcc64 37.0,
// 2026-11-29): whatever else follows an item ends the directive unread -
// `{$R+ ,Q+}` and `{$R+junk}` set R alone. The LAST item may be a long form
// or a parameter directive (`{$R+,OVERFLOWCHECKS ON}`, `{$R-,I file.inc}`):
// the result is the 1-based index in ABody of such an item - text after a
// comma that is no single-letter item - for the caller to read as a directive
// of its own, 0 when the group ends in any other way.
function ApplySwitchText(var AState: TPasOptState; const ABody: string;
  var ATouched: TPasOptions): Integer;
var
  LIdx: Integer;
  LSwitch: Char;
begin
  Result := 0;
  LIdx := 1;
  while LIdx < Length(ABody) do
  begin
    if not CharInSet(ABody[LIdx], ['A'..'Z', 'a'..'z']) then
      Exit;
    LSwitch := UpCase(ABody[LIdx]);
    if CharInSet(ABody[LIdx + 1], ['+', '-']) then
    begin
      AState.Switches[LSwitch] := ABody[LIdx + 1] = '+';
      Include(ATouched, TPasOption(Ord(LSwitch) - Ord('A')));
      if LSwitch = 'D' then
        AState.DebugLevel1 := False
      else if LSwitch = 'Y' then
        AState.YRefs := ABody[LIdx + 1] = '+';
      // {$Z+} is {$Z4} and {$Z-} is {$Z1} - dcc's own equivalences; the
      // boolean table above keeps its generic entry ($IFOPT Z reads it),
      // the SIZE is what SizeOf-of-an-enum needs.
      if LSwitch = 'Z' then
        if ABody[LIdx + 1] = '+' then
          AState.MinEnumSize := 4
        else
          AState.MinEnumSize := 1;
      // {$A+} is {$A8} and {$A-} is {$A1}, the same shape one switch over.
      if LSwitch = 'A' then
        if ABody[LIdx + 1] = '+' then
          AState.Align := 8
        else
          AState.Align := 1;
      LIdx := LIdx + 2;
    end
    else if (LSwitch = 'Z') and CharInSet(ABody[LIdx + 1], ['1', '2', '4']) then
    begin
      // {$Z1/2/4}: minimum enum size, tracked positionally (see
      // TPasStateEvent). $IFOPT Z+ is any size above 1.
      AState.MinEnumSize := Ord(ABody[LIdx + 1]) - Ord('0');
      AState.Switches['Z'] := AState.MinEnumSize > 1;
      Include(ATouched, optZ);
      LIdx := LIdx + 2;
    end
    else if (LSwitch = 'A') and
            CharInSet(ABody[LIdx + 1], ['1', '2', '4', '8']) then
    begin
      // {$A1/2/4/8/16}: the record field-alignment cap, tracked positionally
      // (see TPasStateEvent). Two digits only for 16, and 16 caps nothing a
      // builtin can exceed - it lands on the same layout as 8, but it is
      // recorded as written rather than normalized. $IFOPT A+ is any cap
      // above 1.
      if (ABody[LIdx + 1] = '1') and (LIdx + 2 <= Length(ABody)) and
         (ABody[LIdx + 2] = '6') then
      begin
        AState.Align := 16;
        LIdx := LIdx + 3;
      end
      else
      begin
        AState.Align := Ord(ABody[LIdx + 1]) - Ord('0');
        LIdx := LIdx + 2;
      end;
      AState.Switches['A'] := AState.Align > 1;
      Include(ATouched, optA);
    end
    else if (LSwitch = 'D') and CharInSet(ABody[LIdx + 1], ['0', '1', '2']) then
    begin
      // {$D0} is D-, {$D1} and {$D2} D+ (dcc64 37.0; the .dproj's
      // DCC_DebugInformation 0 reaches dcc as -$D0). The group goes on.
      AState.Switches['D'] := ABody[LIdx + 1] <> '0';
      AState.DebugLevel1 := ABody[LIdx + 1] = '1';
      Include(ATouched, optD);
      LIdx := LIdx + 2;
    end
    else if (LSwitch = 'Y') and CharInSet(ABody[LIdx + 1], ['D', 'd']) then
    begin
      // {$YD}, definitions only, is Y+ to $IFOPT - and dcc reads nothing of
      // the group after it: `{$R-}{$YD,R+}` leaves R- (dcc64 37.0).
      AState.Switches['Y'] := True;
      AState.YRefs := False;
      Include(ATouched, optY);
      Exit;
    end
    else
    begin
      // {$R *.res} etc. - no state to track; past a comma, the group's last
      // item of another kind.
      if LIdx > 1 then
        Result := LIdx;
      Exit;
    end;
    if (LIdx > Length(ABody)) or (ABody[LIdx] <> ',') then
      Exit;
    Inc(LIdx);
  end;
  // One character is left after a comma (`{$Q+,R}`): no item, no tail.
end;

function PasStartOptState(const ASwitches: array of string): TPasOptState;
var
  LArg: string;
  LTouched: TPasOptions;
begin
  Result := NoConfigOptState;
  LTouched := [];
  for LArg in ASwitches do
    if PasIsWarnSwitch(LArg) then
      PasApplyWarnSwitch(Result.Warn, LArg)
    else if LArg.StartsWith('-$') then
      ApplySwitchText(Result, Copy(LArg, 3, MaxInt), LTouched)
    else if LArg.StartsWith('$') then
      ApplySwitchText(Result, Copy(LArg, 2, MaxInt), LTouched)
    else
      ApplySwitchText(Result, LArg, LTouched);
end;

function PasOptionValue(const AState: TPasOptState;
  AOption: TPasOption): string;

  function OnOff(AValue: Boolean): string;
  begin
    if AValue then
      Result := 'ON'
    else
      Result := 'OFF';
  end;

  function Clause(const AName: string; AHas: Boolean;
    AVis: TPasRttiVisibilitySet): string;
  const
    CVis: array[TPasRttiVisibility] of string =
      ('vcPrivate', 'vcProtected', 'vcPublic', 'vcPublished');
  var
    LVis: TPasRttiVisibility;
    LList: string;
  begin
    Result := '';
    if not AHas then
      Exit;
    LList := '';
    for LVis := Low(TPasRttiVisibility) to High(TPasRttiVisibility) do
      if LVis in AVis then
      begin
        if LList <> '' then
          LList := LList + ',';
        LList := LList + CVis[LVis];
      end;
    Result := ' ' + AName + '([' + LList + '])';
  end;

begin
  case AOption of
    optA: Result := IntToStr(AState.Align);
    optZ: Result := IntToStr(AState.MinEnumSize);
    optScopedEnums: Result := OnOff(AState.ScopedEnums);
    optVarPropSetter: Result := OnOff(AState.VarPropSetter);
    optLegacyIfEnd: Result := OnOff(AState.LegacyIfEnd);
    optRtti:
      begin
        if AState.Rtti.Mode = rmInherit then
          Result := 'INHERIT'
        else
          Result := 'EXPLICIT';
        Result := Result +
          Clause('METHODS', AState.Rtti.HasMethods, AState.Rtti.Methods) +
          Clause('FIELDS', AState.Rtti.HasFields, AState.Rtti.Fields) +
          Clause('PROPERTIES', AState.Rtti.HasProperties,
            AState.Rtti.Properties);
      end;
  else
    Result := OnOff(AState.Switches[Char(Ord('A') + Ord(AOption))]);
  end;
end;

destructor TPasPreprocessor.Destroy;
begin
  FDefines.Free;   // the per-run clone; FBaseDefines is caller-owned
  FCond.Free;
  FIncludePathStack.Free;
  FUnresolvedDeclared.Free;
  FDeclaredAsks.Free;
  FUnresolvedSymbols.Free;
  FDiags.Free;
  FRttiNames.Free;
  FDeadDirectives.Free;
  FSkipped.Free;
  FFiles.Free;
  FFileNames.Free;
  FScopedEnumsEvents.Free;
  FPointerMathEvents.Free;
  FRealCompatEvents.Free;
  FHighCharEvents.Free;
  FTextBlockEvents.Free;
  FZeroBasedEvents.Free;
  FMinEnumEvents.Free;
  FAlignEvents.Free;
  FSwitchEvents.Free;
  FFlowEvents.Free;
  FAppTypeEvents.Free;
  FDefineRefs.Free;
  FIncludeRefs.Free;
  FIfNameRefs.Free;
  FOptionRefs.Free;
  FWarnRefs.Free;
  FMessages.Free;
  FRejects.Free;
  FPushSites.Free;
  FSwitchStack.Free;
  FParseScratch.Free;
  inherited;
end;

function TPasPreprocessor.Active: Boolean;
begin
  Result := (FCond.Count = 0) or FCond.List[FCond.Count - 1].ThisActive;
end;

procedure TPasPreprocessor.Diag(ACode: TPasPPDiagCode; AFileId, AStart,
  ALen: Integer; const ADetail: string);
begin
  DiagUn(ACode, AFileId, AStart, ALen, ADetail, nil);
end;

procedure TPasPreprocessor.DiagUn(ACode: TPasPPDiagCode; AFileId, AStart,
  ALen: Integer; const ADetail: string;
  const AUnanswered: TArray<TPasUnresolvedSymbol>);
var
  LDiag: TPasPPDiagnostic;
begin
  LDiag.Code := ACode;
  LDiag.FileId := AFileId;
  LDiag.Start := AStart;
  LDiag.Len := ALen;
  LDiag.Detail := ADetail;
  LDiag.WarnSeq := FWarnRefs.Count;
  LDiag.MsgSeq := FMessages.Count;
  LDiag.Unanswered := AUnanswered;
  FDiags.Add(LDiag);
end;

procedure TPasPreprocessor.MarkSkipped(AFileId, AStart, AEnd: Integer);
var
  LList: TList<TPasSkippedRegion>;
  LRegion: TPasSkippedRegion;
begin
  if AEnd <= AStart then
    Exit;
  LList := FSkipped[AFileId];
  // Merge with the previous region when adjacent/overlapping.
  if (LList.Count > 0) and (LList[LList.Count - 1].EndPos >= AStart) then
  begin
    LRegion := LList[LList.Count - 1];
    if AEnd > LRegion.EndPos then
    begin
      LRegion.EndPos := AEnd;
      LList[LList.Count - 1] := LRegion;
    end;
  end
  else
  begin
    LRegion.Start := AStart;
    LRegion.EndPos := AEnd;
    LList.Add(LRegion);
  end;
end;

procedure TPasPreprocessor.GrowVisible;
begin
  SetLength(FVisible, Length(FVisible) * 2 + 16);
end;

// Before ProcessText and ProcessFile, its two callers: inlined there.
procedure TPasPreprocessor.AddVisible(AFileId, ATokenIndex: Integer);
begin
  if FVisibleCount = Length(FVisible) then
    GrowVisible;
  FVisible[FVisibleCount].FileId := AFileId;
  FVisible[FVisibleCount].TokenIndex := ATokenIndex;
  Inc(FVisibleCount);
end;

function TPasPreprocessor.Process(const AFileName: string): TPasPreprocessed;
begin
  Result := ProcessText(AFileName, FSourceManager.LoadText(AFileName));
end;

function TPasPreprocessor.ProcessText(const AFileName,
  ASource: string): TPasPreprocessed;
var
  LStream: TPasTokenStream;
  LIdx: Integer;
begin
  // Reset per-run state. $DEFINE/$UNDEF are LOCAL to the unit being
  // processed (matching dcc): work on a fresh clone of the project
  // defines, so one file's defines never leak into the next
  // (System.ObjAuto.pas mis-branched when an earlier unit's define
  // survived into its X64ASM chain).
  FDefines.Free;
  if (FProgramDefines <> nil) and SameText(AFileName, FProgramFile) then
    FDefines := FProgramDefines.Clone
  else
    FDefines := FBaseDefines.Clone;
  ResetOptions;
  FFileNames.Clear;
  FFiles.Clear;
  // The count alone: the array keeps its CAPACITY, and this instance is
  // reused across files (the project driver pools preprocessors) - a
  // 100k-token unit would otherwise re-grow it through ~13 doublings every
  // time.
  FVisibleCount := 0;
  FSkipped.Clear;
  FDeadDirectives.Clear;
  FDiags.Clear;
  FRttiNames.Clear;
  FIncludePathStack.Clear;
  FUnresolvedDeclared.Clear;
  FDeclaredAsks.Clear;
  FUnresolvedSymbols.Clear;
  FCond.Clear;
  FCondBase := 0;
  FSwitchStack.Clear;
  FScopedEnumsEvents.Clear;
  FPointerMathEvents.Clear;
  FRealCompatEvents.Clear;
  FHighCharEvents.Clear;
  FTextBlockEvents.Clear;
  FZeroBasedEvents.Clear;
  FHighChar := False;
  FMinEnumEvents.Clear;
  FAlignEvents.Clear;
  FSwitchEvents.Clear;
  FFlowEvents.Clear;
  FDefineRefs.Clear;
  FIncludeRefs.Clear;
  FIfNameRefs.Clear;
  FOptionRefs.Clear;
  FWarnRefs.Clear;
  FMessages.Clear;
  FRejects.Clear;
  FPushSites.Clear;
  FPushBase := 0;
  FAppTypeEvents.Clear;
  // The host's $A / $Z start (the project's -$A4, -$Z4): an event at the
  // first token when it is not dcc's default, so AlignAt / MinEnumSizeAt
  // answer it - the setters record only a change.
  SetMinEnumSize(FStartState.MinEnumSize);
  SetAlign(FStartState.Align);
  FSemaSwitches := PasSemaSwitchMask(FOpt.Switches);
  if FSemaSwitches <> PAS_SEMA_SWITCH_DEFAULT then
    Journal(FSwitchEvents, FSemaSwitches);
  FFlowSwitches := Ord(FOpt.Switches['C']) or (Ord(FOpt.Switches['O']) shl 1) or
    (Ord(FOpt.Switches['B']) shl 2) or (Ord(FOpt.Switches['R']) shl 3) or
    (Ord(FOpt.Switches['Q']) shl 4);
  if FFlowSwitches <> 3 then
    Journal(FFlowEvents, FFlowSwitches);
  FLiveAsm := False;
  FLastVisKind := tkEndOfFile;
  FStopped := False;
  FStopPhase := 0;

  LStream := TPasLexer.Tokenize(ASource, FStopAtImpl, FTokScratch);
  // Visible tokens <= the main file's raw tokens (trivia and skipped regions
  // only subtract; includes add, and then the array grows the ordinary way).
  if Length(FVisible) < Length(LStream.Tokens) then
  begin
    FVisible := nil;   // nothing in it to keep: a fresh block, no copy
    SetLength(FVisible, Length(LStream.Tokens));
  end;
  FFileNames.Add(AFileName);
  FFiles.Add(LStream);
  FSkipped.Add(TList<TPasSkippedRegion>.Create);
  FDeadDirectives.Add(TList<TPasSkippedRegion>.Create);
  FIncludePathStack.Add(LowerCase(AFileName));
  try
    ProcessFile(0);
  finally
    FIncludePathStack.Clear;
  end;

  // An entry an include opened was diagnosed at that include's end. A run
  // that stopped at the implementation has no end to judge it by.
  // dcc says one E2280 for each, at the directive that opened it, the inner
  // first (spec 1.3.3).
  if not FStopped then
  for LIdx := FCond.Count - 1 downto 0 do
    if FCond.List[LIdx].OpenFile = 0 then
      Diag(ppUnterminatedConditional, 0, FCond.List[LIdx].OpenStart,
        FCond.List[LIdx].OpenLen);

  // A {$PUSHOPT} the unit leaves open (W1079, 1.3.4).
  if not FStopped and (FPushSites.Count > 0) then
    NoteOpenPush(0);

  // Terminate the visible stream with the main file's EOF sentinel.
  AddVisible(0, High(FFiles.List[0].Tokens));

  Result.FileNames := FFileNames.ToArray;
  Result.Files := FFiles.ToArray;
  // Copy, not SetLength and a loop: SetLength zero-fills an array the size
  // of the unit's visible tokens before it is filled (perf audit 2026-10,
  // C16).
  Result.Visible := Copy(FVisible, 0, FVisibleCount);
  Result.Diagnostics := FDiags.ToArray;
  if FRttiNames.Count > 0 then
    Result.RttiNames := FRttiNames.ToArray;
  Result.ScopedEnumsEvents := FScopedEnumsEvents.ToArray;
  Result.PointerMathEvents := FPointerMathEvents.ToArray;
  Result.RealCompatEvents := FRealCompatEvents.ToArray;
  if FHighCharEvents.Count > 0 then
    Result.HighCharEvents := FHighCharEvents.ToArray;
  if FTextBlockEvents.Count > 0 then
    Result.TextBlockEvents := FTextBlockEvents.ToArray;
  if FZeroBasedEvents.Count > 0 then
    Result.ZeroBasedEvents := FZeroBasedEvents.ToArray;
  Result.UnresolvedDeclared := FUnresolvedDeclared.ToArray;
  Result.DeclaredAsks := FDeclaredAsks.ToArray;
  Result.UnresolvedSymbols := FUnresolvedSymbols.ToArray;
  Result.MinEnumEvents := FMinEnumEvents.ToArray;
  Result.AlignEvents := FAlignEvents.ToArray;
  Result.SwitchEvents := FSwitchEvents.ToArray;
  Result.FlowEvents := FFlowEvents.ToArray;
  Result.AppTypeEvents := FAppTypeEvents.ToArray;
  Result.DefineRefs := FDefineRefs.ToArray;
  Result.IncludeRefs := FIncludeRefs.ToArray;
  Result.IfNameRefs := FIfNameRefs.ToArray;
  Result.OptionRefs := FOptionRefs.ToArray;
  Result.WarnStart := FStartState.Warn;
  if FWarnRefs.Count > 0 then
    Result.WarnRefs := FWarnRefs.ToArray
  else
    Result.WarnRefs := nil;
  if FMessages.Count > 0 then
    Result.Messages := FMessages.ToArray
  else
    Result.Messages := nil;
  if FRejects.Count > 0 then
    Result.Rejects := FRejects.ToArray
  else
    Result.Rejects := nil;
  SetLength(Result.Skipped, FSkipped.Count);
  for LIdx := 0 to FSkipped.Count - 1 do
    Result.Skipped[LIdx] := FSkipped[LIdx].ToArray;
  SetLength(Result.DeadDirectives, FDeadDirectives.Count);
  for LIdx := 0 to FDeadDirectives.Count - 1 do
    Result.DeadDirectives[LIdx] := FDeadDirectives[LIdx].ToArray;
end;

// Where an asm body ends is the preprocessor's to say (F26; dcc32 37.0,
// probes of 2026-09-29): only LIVE text switches the mode - a live `asm`
// opens BASM mode, a live `end` in it closes it, a dead `asm` or a dead
// `end` does neither - and dead text is always scanned as Pascal, inside an
// asm body too (a dead `cmp al, "{"` there opens a comment that swallows
// the $ENDIF after it, dcc's E2280). The mode runs on through include
// boundaries: an include inside an asm body is BASM text, and an `end` in
// it closes the body. The file's stream came from TPasLexer.Tokenize, which
// had to guess; each token's mode (tfAsm) is checked against the one these
// rules want, and from the first that disagrees the rest of the file is
// lexed again, token by token, in the mode wanted at each step - into a
// stream of this unit's own (an include's stream is shared).
procedure TPasPreprocessor.ProcessFile(AFileId: Integer);
var
  LTokens: TArray<TPasToken>;
  LTok: TPasToken;
  LIdx, LLast: Integer;
  LSkipStart: Integer;
  LLexer: TPasLexer;
  LPull, LWantAsm: Boolean;
  // Active, read once per directive: the conditional stack moves only inside
  // HandleDirective (an include's nested ProcessFile returns through it), so
  // this is exact without a list read per raw token (audit C1-04).
  LActive: Boolean;
begin
  // FFiles.List, here and below: the indexer copies the whole stream record
  // to read one field, and an include's stream is shared by every worker -
  // four reference counts taken and dropped on memory they all write.
  LTokens := FFiles.List[AFileId].Tokens;
  LLast := High(LTokens);
  LSkipStart := -1;
  LPull := False;
  LIdx := 0;
  LActive := Active;
  while True do
  begin
    // StopAtImplementation: this file, or an include it opened, stopped.
    if FStopped then
      Break;
    LWantAsm := FLiveAsm and LActive;
    if LPull then
    begin
      if LIdx = LLexer.Count then
      begin
        if LLexer.AtEnd then
          Break;
        LLexer.Step(LWantAsm, not LActive);
      end;
      LTok := LLexer.Token(LIdx);
    end
    else
    begin
      if LIdx > LLast then
        Break;
      LTok := LTokens[LIdx];
      // A dead caret and quote the guessing lexer read as one caret character: in a
      // branch not taken the quote opens a string (1.3.2), which may hide the
      // directive after it - lexed again from here, like a wrong asm guess.
      if ((LTok.Kind <> tkEndOfFile) and ((tfAsm in LTok.Flags) <> LWantAsm)) or
         (not LActive and (LTok.Kind = tkCaretChar) and
          (FFiles.List[AFileId].Source[LTok.Start + 2] = '''')) then
      begin
        LLexer.Resume(FFiles.List[AFileId], LIdx);
        LPull := True;
        Continue;
      end;
    end;
    case LTok.Kind of
      tkDirective:
        begin
          // Close a pending skipped region before the directive; the
          // directive itself is never part of a skipped span (it may be
          // the one that reactivates output).
          if LSkipStart >= 0 then
          begin
            MarkSkipped(AFileId, LSkipStart, LTok.Start);
            LSkipStart := -1;
          end;
          HandleDirective(AFileId, LTok);
          LActive := Active;
          // A directive left open to the end of the file that leaves the
          // text dead is read by dcc's skipper, which says nothing of it:
          // `{$IFDEF X` with X not defined is the E2280 alone, no E2057
          // (B.2.1; dcc64 37.0, 2026-12-18). The skipped span takes it in.
          if not LActive and (tfUnterminated in LTok.Flags) then
            LSkipStart := LTok.Start
          else if not LActive then
            LSkipStart := LTok.EndPos;
        end;
      tkEndOfFile:
        // The resume rule (see StopAtImplementation): the lexer stopped at
        // an `implementation` this run has not stopped at - a dead one, or
        // the live one whose `uses` clause is still to come. Lex on, in pull
        // mode, from the end of the truncated stream.
        if FStopAtImpl and not LPull and FFiles.List[AFileId].Truncated then
        begin
          LLexer.Resume(FFiles.List[AFileId], LIdx);
          LPull := True;
          Continue;
        end;
        // else handled by Process for the main file
    else
      if LActive then
      begin
        if not IsTrivia(LTok.Kind) then
        begin
          // StopAtImplementation: a live `implementation` and then its
          // `uses` clause to its `;`; anything else after the keyword ends
          // the run before it is added.
          if FStopAtImpl then
            case FStopPhase of
              0:
                if LTok.Kind = tkImplementation then
                  FStopPhase := 1;
              1:
                if LTok.Kind = tkUses then
                  FStopPhase := 2
                else
                begin
                  FStopped := True;
                  Break;
                end;
            end;
          AddVisible(AFileId, LIdx);
          if FLiveAsm then
            FLiveAsm := LTok.Kind <> tkEnd
          else
            FLiveAsm := (LTok.Kind = tkAsm) and (FLastVisKind <> tkDot);
          FLastVisKind := LTok.Kind;
          if (FStopPhase = 2) and (LTok.Kind = tkSemicolon) then
          begin
            FStopped := True;
            Break;
          end;
        end;
      end
      else if LSkipStart < 0 then
        LSkipStart := LTok.Start;
    end;
    Inc(LIdx);
  end;
  // The main file ends here once its includes are done: an asm body still
  // open is unterminated. An include may end inside one (the includer
  // closes it).
  if LPull then
    FFiles[AFileId] := LLexer.Finish((AFileId = 0) and FLiveAsm and
      not FStopped);
  if LSkipStart >= 0 then
    MarkSkipped(AFileId, LSkipStart, Length(FFiles.List[AFileId].Source));
end;

// Is AArg - the trimmed argument of `{$I}` / `{$INCLUDE}` - a name alone?
// 1.3.3 (dcc64 37.0, 2026-11-29): a name in quotes may hold blanks; an
// unquoted one is everything up to the brace. A name, quoted or not, followed
// by a blank and more text includes NOTHING and reports nothing (`{$I q.inc
// junk}`, `{$I 'q.inc' junk}`, `{$I my file.inc}`).
function PasIncludeNameIsWhole(const AArg: string): Boolean;
var
  LIdx: Integer;
begin
  if (AArg <> '') and (AArg[1] = '''') then
  begin
    LIdx := Pos('''', AArg, 2);
    Exit((LIdx = 0) or (Trim(Copy(AArg, LIdx + 1, MaxInt)) = ''));
  end;
  for LIdx := 1 to Length(AArg) do
    if AArg[LIdx] <= ' ' then
      Exit(False);
  Result := True;
end;

procedure TPasPreprocessor.HandleDirective(AFileId: Integer;
  const AToken: TPasToken);
var
  LSrc, LText: PChar;
  LLen, LNameLen: Integer;
  LKind: TPPDirKind;
  LLong: TLongSwitch;
  LBody, LArg: string;
  LParent, LTaken: Boolean;
  LTop: Integer;
  LSwitch: Char;
  LWant: Boolean;
  LDead: TPasSkippedRegion;
  // File offset of Arg's / SymbolArg's first character, set by each call -
  // the DefineRefs need the name in file coordinates.
  LArgStart, LSymLen: Integer;
  // The character right after the dollar, before the trim: a blank or none
  // is a directive with no name (1.3.1, '$ ' / '$}').
  LRawFirst: Char;

  // E2173 for a conditional's missing symbol (1.3.2): AWord is the directive
  // as dcc quotes it.
  procedure NoSymbol(const AWord: string);
  begin
    if LSymLen = 0 then
      DirError(AFileId, AToken, Format('E2173 Missing or invalid conditional ' +
        'symbol in ''%s'' directive', [AWord]));
  end;

  // The argument after the name run, left-trimmed (the right edge was trimmed
  // with the body), as a slice; LArgStart is its file offset.
  procedure ArgSlice(out AP: PChar; out AN: Integer);
  begin
    AP := LText + LNameLen;
    AN := LLen - LNameLen;
    while (AN > 0) and (AP^ <= ' ') do
    begin
      Inc(AP);
      Dec(AN);
    end;
    LArgStart := AP - LSrc;
  end;

  // The argument - materialized ONLY by the branches that consume one.
  function Arg: string;
  var
    LP: PChar;
    LN: Integer;
  begin
    ArgSlice(LP, LN);
    SetString(Result, LP, LN);
  end;

  // Records the symbol SymbolArg just isolated (LArgStart/LSymLen) as one
  // TPasDefineRef. Nothing is recorded for an empty name (`{$IFDEF}`).
  procedure AddSymbolRef(const AName: string; AKind: TPasDefineRefKind;
    AActive: Boolean);
  var
    LRef: TPasDefineRef;
  begin
    if LSymLen = 0 then
      Exit;
    LRef.FileId := AFileId;
    LRef.Start := LArgStart;
    LRef.Len := LSymLen;
    LRef.Name := AName;
    LRef.Kind := AKind;
    LRef.Active := AActive;
    FDefineRefs.Add(LRef);
  end;

  // The SYMBOL a $IFDEF/$IFNDEF/$DEFINE/$UNDEF names: the leading identifier
  // of the argument, whatever follows it ignored - dcc-probed (35.0 and 37.0
  // agree): `{$ifdef CPU386)}` tests CPU386, `{$define FOO BAR}` defines FOO
  // only. Delphi 11's getmem.inc ships the stray paren, and reading the whole
  // argument as the name put Win32 on the Win64 branch (Move8 undeclared).
  function SymbolArg: string;
  var
    LP: PChar;
    LN, LIdent: Integer;
  begin
    ArgSlice(LP, LN);
    // dcc's identifier characters (PasIsIdentChar): a name starting with
    // A-umlaut is that name, where the ASCII scan read the empty name and
    // every non-ASCII IFDEF was true (dcc64 37.0, local/probe-b57 D1).
    LIdent := 0;
    while (LIdent < LN) and PasIsIdentChar(LP[LIdent]) do
      Inc(LIdent);
    LSymLen := LIdent;
    Result := FDefineNames.Intern(LP, LIdent);
  end;

  procedure DoSwitchGroup; forward;

  // `{$I name}` / `{$INCLUDE name}`, or the IOCHECKS switch.
  procedure DoInclude;
  begin
    // {$I+} / {$I-}: the IOCHECKS switch, not an include - only when the
    // sign follows the letter IMMEDIATELY (1.3.1: `{$I -}` names an include,
    // F1026 '-.pas'). And it can HEAD A GROUP - `{$I-,R+}` - so the remainder
    // goes through the ordinary switch parser (DoSwitchGroup).
    if (LNameLen = 1) and (LLen > 1) and CharInSet(LText[1], ['+', '-']) then
    begin
      DoSwitchGroup;
      Exit;
    end;
    LArg := Arg;
    // %DATE% too: dcc64 37.0 has no insertion form, {$I %DATE%} is
    // F1026 '%DATE%.pas' (local/probe-b63 misc PI) - a file name like any.
    // A name followed by a blank and more text includes NOTHING and reports
    // nothing (1.3.3, PasIncludeNameIsWhole).
    if PasIncludeNameIsWhole(LArg) then
      HandleInclude(AFileId, AToken, LArg);
  end;

  // A long-form switch we track; everything else is passthrough trivia,
  // classified from the slice and dropped with no string built (audit
  // C1-05: about 100,000 EXTERNALSYM / REGION / HPPEMIT in RTL+VCL).
  procedure DoLong;
  begin
    LLong := ClassifyLongSwitch(LText, LNameLen);
    if LLong = lsNone then
    begin
      // The hints / warnings family (1.3.6) - a first-letter test, so the
      // passthrough words still cost nothing.
      case LText^ of
        'W', 'w', 'H', 'h', 'M', 'm', 'I', 'i':
          begin
            var LArgP: PChar;
            var LArgN: Integer;
            ArgSlice(LArgP, LArgN);
            HandleWarnDirective(AFileId, AToken, LText, LNameLen, LArgP,
              LArgN);
          end;
      end;
      Exit;
    end;
    FTouched := [];
    if LLong = lsRtti then
      CheckRtti(AFileId, AToken, Arg);
    ApplyLongSwitch(LLong, Arg);
    if FTouched <> [] then
      AddOptionRef(AFileId, AToken, orSet);
  end;

  // Single-letter switch directive(s): {$R-}, {$O+,W-}, {$Z4}, {$R *.res}.
  // The group's last item may be a long form or a parameter directive
  // (1.3.1: `{$R+,OVERFLOWCHECKS ON}` sets both, `{$R-,I file.inc}`
  // includes the file): the text from that item on is read as a directive
  // of its own - the slice moves to it and the long or include branch runs.
  procedure DoSwitchGroup;
  var
    LTail: Integer;
  begin
    SetString(LBody, LText, LLen);
    FTouched := [];
    LTail := ApplySwitches(LBody);
    if FTouched <> [] then
      AddOptionRef(AFileId, AToken, orSet);
    if LTail = 0 then
      Exit;
    Inc(LText, LTail - 1);
    Dec(LLen, LTail - 1);
    LNameLen := 0;
    while (LNameLen < LLen) and
          (((LText[LNameLen] >= 'A') and (LText[LNameLen] <= 'Z')) or
           ((LText[LNameLen] >= 'a') and (LText[LNameLen] <= 'z'))) do
      Inc(LNameLen);
    case ClassifyDirective(LText, LNameLen) of
      // not the switch form again: a group's `I+` was read as its item
      pdInclude:
        begin
          LArg := Arg;
          if PasIncludeNameIsWhole(LArg) then
            HandleInclude(AFileId, AToken, LArg);
        end;
      pdLong:
        DoLong;
    end;
  end;

begin
  // The directive body as a SLICE of the file source - this runs for every
  // {$...} token, including those inside skipped regions, and the old
  // TokenText -> DirectiveBody -> SplitDirective chain materialized four to
  // five strings per directive before a single branch was taken. Classify
  // from the slice; materialize only what the taken branch consumes.
  // FFiles.List, not the indexer: that copies the whole stream record - its
  // text and three arrays - to read one field.
  LSrc := PChar(Pointer(FFiles.List[AFileId].Source));
  LText := LSrc + AToken.Start;
  LLen := AToken.Len;
  if (LLen >= 2) and (LText^ = '{') then
  begin
    Inc(LText, 2);                            // '{$'
    Dec(LLen, 2);
    if (LLen >= 1) and (LText[LLen - 1] = '}') then
      Dec(LLen);
    if LLen > 0 then
      LRawFirst := LText^
    else
      LRawFirst := '}';
  end
  else if (LLen >= 3) and (LText^ = '(') then
  begin
    Inc(LText, 3);                            // '(*$'
    Dec(LLen, 3);
    if (LLen >= 2) and (LText[LLen - 2] = '*') and (LText[LLen - 1] = ')') then
      Dec(LLen, 2);
    if LLen > 0 then
      LRawFirst := LText^
    else
      LRawFirst := '*';
  end
  else
    LRawFirst := 'A';
  while (LLen > 0) and (LText^ <= ' ') do     // Trim, both edges
  begin
    Inc(LText);
    Dec(LLen);
  end;
  while (LLen > 0) and (LText[LLen - 1] <= ' ') do
    Dec(LLen);
  LNameLen := 0;
  while (LNameLen < LLen) and
        (((LText[LNameLen] >= 'A') and (LText[LNameLen] <= 'Z')) or
         ((LText[LNameLen] >= 'a') and (LText[LNameLen] <= 'z'))) do
    Inc(LNameLen);
  LKind := ClassifyDirective(LText, LNameLen);

  // Is the directive itself dead code? See TPasPreprocessed.DeadDirectives.
  // Recorded here, before anything below can recurse into an include. For
  // every kind but $ELSEIF/$ELSE/$ENDIF, LParent is Active - the state of the
  // code around the directive, which the branches below read: nothing before
  // them moves the conditional stack.
  LTop := FCond.Count - 1;
  if LKind in [pdElseif, pdElse, pdEndif] then
    LParent := (LTop < 0) or FCond.List[LTop].ParentActive
  else
    LParent := Active;
  if not LParent then
  begin
    LDead.Start := AToken.Start;
    LDead.EndPos := AToken.Start + AToken.Len;
    FDeadDirectives[AFileId].Add(LDead);
  end;

  // ---- conditionals (always processed, active or not) ----
  if LKind = pdIfdef then
  begin
    LArg := SymbolArg;
    NoSymbol('$IFDEF');
    AddSymbolRef(LArg, drIfdef, LParent);
    LTaken := LParent and FDefines.IsDefined(LArg);
    PushCond(AFileId, AToken, LParent, LTaken, False);
  end
  else if LKind = pdIfndef then
  begin
    LArg := SymbolArg;
    NoSymbol('$IFNDEF');
    AddSymbolRef(LArg, drIfndef, LParent);
    LTaken := LParent and not FDefines.IsDefined(LArg);
    PushCond(AFileId, AToken, LParent, LTaken, False);
  end
  else if LKind = pdIf then
  begin
    LArg := Arg;
    if LParent then
      LTaken := EvalIfExpression(LArg, AFileId, LArgStart, LParent, AToken)
    else
    begin
      LTaken := False;
      RecordUnevaluatedIf(LArg, AFileId, LArgStart, LParent, AToken);
    end;
    PushCond(AFileId, AToken, LParent, LTaken, True);
  end
  else if LKind = pdIfopt then
  begin
    LArg := Arg;
    LTaken := False;
    if (Length(LArg) >= 2) and CharInSet(LArg[1], ['A'..'Z', 'a'..'z']) and
       CharInSet(LArg[2], ['+', '-']) then
    begin
      LSwitch := UpCase(LArg[1]);
      LWant := LArg[2] = '+';
      LTaken := LParent and (SwitchState(LSwitch) = LWant);
    end
    // The letter table's digit forms compile too - A and digits, D 0 / 1 /
    // 2, Z 1 / 2 / 4, YD, the rest unread - and each tests the option's
    // VALUE (1.3.2; dcc32 / dcc64 37.0, 2026-12-11): `{$IFOPT A8}` is taken
    // under {$A8} (the start state) and no other alignment, A reading all
    // its digits (`A16`); Z and D read one digit (`{$IFOPT Z1}` under
    // {$Z1}, the start state; `{$IFOPT D2}` under D+); `{$IFOPT YD}` under
    // definitions-only Y+, the start state.
    else if (Length(LArg) >= 2) and
            (((UpCase(LArg[1]) = 'A') and CharInSet(LArg[2], ['0'..'9'])) or
             ((UpCase(LArg[1]) = 'D') and CharInSet(LArg[2], ['0'..'2'])) or
             ((UpCase(LArg[1]) = 'Z') and CharInSet(LArg[2], ['1', '2', '4'])) or
             ((UpCase(LArg[1]) = 'Y') and CharInSet(LArg[2], ['D', 'd']))) then
      LTaken := LParent and IfoptValueTaken(LArg)
    // A long name, a blank before the sign, another digit, no sign: E1030 in
    // live text (1.3.2; not read in a skipped region).
    else if LParent then
      DirError(AFileId, AToken, 'E1030 Invalid compiler directive: ''$IFOPT''');
    PushCond(AFileId, AToken, LParent, LTaken, False);
  end
  else if LKind = pdElseif then
  begin
    LTop := FCond.Count - 1;
    CheckCrossInclude(AFileId, AToken, LTop);
    if LTop < 0 then
      Diag(ppUnbalancedElse, AFileId, AToken.Start, AToken.Len)
    else if FCond.List[LTop].SeenElse then
    begin
      // After the chain's $ELSE: E2029 naming the closer the chain wants -
      // $ENDIF for an $IF chain, $IFEND for the others, $IFEND for both
      // under {$LEGACYIFEND ON} - in a dead branch too, and its branch is
      // never taken (1.3.2, dcc64 37.0). Not the E1030 of a stray $ELSEIF:
      // the conditional is open.
      if FCond.List[LTop].WantsIfEnd and not FOpt.LegacyIfEnd then
        Diag(ppWrongConditionalEnd, AFileId, AToken.Start, AToken.Len,
          '$ENDIF')
      else
        Diag(ppWrongConditionalEnd, AFileId, AToken.Start, AToken.Len,
          '$IFEND');
      FCond.List[LTop].ThisActive := False;
    end
    else
    begin
      LArg := Arg;
      LParent := FCond.List[LTop].ParentActive;
      if LParent and not FCond.List[LTop].AnyTaken then
        LTaken := EvalIfExpression(LArg, AFileId, LArgStart, LParent, AToken)
      else
      begin
        LTaken := False;
        RecordUnevaluatedIf(LArg, AFileId, LArgStart, LParent, AToken);
      end;
      // The list again, not a pointer kept across the evaluation: a
      // `Declared` query may recurse into another file's processing.
      FCond.List[LTop].ThisActive := LTaken;
      FCond.List[LTop].WantsIfEnd := True;
      if LTaken then
        FCond.List[LTop].AnyTaken := True;
    end;
  end
  else if LKind = pdElse then
  begin
    LTop := FCond.Count - 1;
    CheckCrossInclude(AFileId, AToken, LTop);
    if LTop < 0 then
      Diag(ppUnbalancedElse, AFileId, AToken.Start, AToken.Len)
    else
    begin
      // NB: dcc tolerates MULTIPLE $ELSE in one chain (System.ObjAuto.pas
      // ships `...{$ELSE}...{$ELSE OTHERCPU}...`). Each $ELSE activates
      // iff no earlier branch was taken - so we deliberately do NOT error
      // on a repeated $ELSE.
      FCond.List[LTop].SeenElse := True;
      FCond.List[LTop].ThisActive := FCond.List[LTop].ParentActive and
        not FCond.List[LTop].AnyTaken;
      if FCond.List[LTop].ThisActive then
        FCond.List[LTop].AnyTaken := True;
    end;
  end
  else if LKind = pdEndif then
  begin
    LTop := FCond.Count - 1;
    CheckCrossInclude(AFileId, AToken, LTop);
    if LTop < 0 then
      Diag(ppUnbalancedEndif, AFileId, AToken.Start, AToken.Len)
    else
    begin
      // {$LEGACYIFEND ON} at the closer: an $IF (or $ELSEIF) chain takes
      // $IFEND, the others $ENDIF; the wrong one is E2029 and still closes
      // - in a dead branch too (1.3.2, dcc64 37.0). LNameLen 5 is either
      // word; an `I` starts $IFEND.
      if FOpt.LegacyIfEnd and
         (FCond.List[LTop].WantsIfEnd <> CharInSet(LText^, ['I', 'i'])) then
        if FCond.List[LTop].WantsIfEnd then
          Diag(ppWrongConditionalEnd, AFileId, AToken.Start, AToken.Len,
            '$IFEND')
        else
          Diag(ppWrongConditionalEnd, AFileId, AToken.Start, AToken.Len,
            '$ENDIF');
      FCond.Delete(LTop);
      if LTop < FCondBase then
        FCondBase := LTop;
    end;
  end
  // $DEFINE/$UNDEF are RECORDED whether active or not (a search must show a
  // dead branch's define, flagged) but APPLIED only in live code.
  else if LKind in [pdDefine, pdUndef] then
  begin
    LArg := SymbolArg;
    // E2173 in live text alone: a skipped one is not read (dcc64 37.0).
    if LParent then
      if LKind = pdDefine then
        NoSymbol('$DEFINE')
      else
        NoSymbol('$UNDEF');
    if LKind = pdDefine then
      AddSymbolRef(LArg, drDefine, LParent)
    else
      AddSymbolRef(LArg, drUndef, LParent);
    if not LParent then
      // ignore
    else if LKind = pdDefine then
      FDefines.Define(LArg)
    else
      FDefines.Undefine(LArg);
  end
  // ---- everything below acts only in active regions ----
  else if not LParent then
    // ignore
  // A directive with no name: E1030 quoting the dollar and the character
  // after it (1.3.1); what follows is read as before.
  else if (LRawFirst <= ' ') or (LLen = 0) or
          not CharInSet(LText^, ['A'..'Z', 'a'..'z']) then
  begin
    if LRawFirst <= ' ' then
      DirError(AFileId, AToken, 'E1030 Invalid compiler directive: ''$ ''')
    else
      DirError(AFileId, AToken, 'E1030 Invalid compiler directive: ''$' +
        LRawFirst + '''');
    if LKind = pdSwitch then
      DoSwitchGroup;
  end
  else if LKind = pdInclude then
  begin
    CheckDirectiveForm(AFileId, AToken, LText, LLen);
    DoInclude;
  end
  else if LKind = pdPushopt then
  begin
    FSwitchStack.Push(FOpt);
    FPushSites.Add(TPair<Integer, Integer>.Create(AFileId, AToken.Start));
    AddOptionRef(AFileId, AToken, orPush);
  end
  else if LKind = pdPopopt then
  begin
    // A snapshot the file did not push itself - its includer's - is W1078
    // and is restored all the same; the row answers to the state before the
    // restore (dcc 37.0: warnbreadth m5_i3 .. m5_i17, m5_s1 .. m5_s3).
    if FSwitchStack.Count <= FPushBase then
    begin
      Diag(ppPopWithoutPush, AFileId, AToken.Start, AToken.Len);
      if FSwitchStack.Count > 0 then
        FPushBase := FSwitchStack.Count - 1;
    end;
    if FSwitchStack.Count > 0 then
    begin
      // The snapshot back whole; the positional options through their
      // setters first, which journal a change.
      var LOpt := FSwitchStack.Pop;
      if FPushSites.Count > 0 then
        FPushSites.Delete(FPushSites.Count - 1);
      SetScopedEnums(LOpt.ScopedEnums);
      SetPointerMath(LOpt.PointerMath);
      SetRealCompat(LOpt.RealCompat);
      SetTextBlock(LOpt.TextBlock);
      SetZeroBased(LOpt.ZeroBasedStrings);
      SetMinEnumSize(LOpt.MinEnumSize);
      SetAlign(LOpt.Align);
      // The hints / warnings state comes back with the rest (1.3.6).
      var LWarnMoved := not PasSameWarnSettings(FOpt.Warn, LOpt.Warn);
      FOpt := LOpt;
      AddOptionRef(AFileId, AToken, orPop);
      if LWarnMoved then
        AddWarnRef(AFileId, AToken);
    end;
  end
  else
  begin
    CheckDirectiveForm(AFileId, AToken, LText, LLen);
    if LKind = pdSwitch then
      DoSwitchGroup
    else
      DoLong;
  end;
end;


procedure TPasPreprocessor.AddOptionRef(AFileId: Integer;
  const AToken: TPasToken; AKind: TPasOptionRefKind);
var
  LRef: TPasOptionRef;
begin
  LRef.FileId := AFileId;
  LRef.Start := AToken.Start;
  LRef.Len := AToken.Len;
  LRef.Kind := AKind;
  if AKind = orSet then
    LRef.Touched := FTouched
  else
    LRef.Touched := [];
  LRef.State := FOpt;
  FOptionRefs.Add(LRef);
  var LMask := PasSemaSwitchMask(FOpt.Switches);
  if LMask <> FSemaSwitches then
  begin
    FSemaSwitches := LMask;
    Journal(FSwitchEvents, LMask);
  end;
  LMask := Ord(FOpt.Switches['C']) or (Ord(FOpt.Switches['O']) shl 1) or
    (Ord(FOpt.Switches['B']) shl 2) or (Ord(FOpt.Switches['R']) shl 3) or
    (Ord(FOpt.Switches['Q']) shl 4);
  if LMask <> FFlowSwitches then
  begin
    FFlowSwitches := LMask;
    Journal(FFlowEvents, LMask);
  end;
end;

procedure TPasPreprocessor.DirError(AFileId: Integer; const AToken: TPasToken;
  const ARow: string);
begin
  Diag(ppDirectiveError, AFileId, AToken.Start, AToken.Len, ARow);
end;

type
  // What a long-form directive takes (spec 1.3.1, "What each long form
  // takes"); dfAny is every directive whose argument is not checked here -
  // a number, a quoted text, an identifier, a clause list read elsewhere
  // ({$RTTI}: CheckRtti; the hints / warnings family: HandleWarnDirective).
  TDirArgForm = (dfAny, dfOnOff, dfOnOffAuto, dfAlign, dfMinEnum, dfAppType,
    dfTextBlock, dfOptWord, dfDebugInfo);
  TDirFormRow = record
    Name: string;
    Form: TDirArgForm;
  end;

const
  // Every directive name dcc 37.0 knows past the conditionals and the
  // switch letters, with what it takes; a name not here is E1030.
  cDirForms: array[0..109] of TDirFormRow = (
    (Name: 'ASSERTIONS'; Form: dfOnOff), (Name: 'AUTOBOX'; Form: dfOnOff),
    (Name: 'BOOLEVAL'; Form: dfOnOff), (Name: 'EXTENDEDSYNTAX'; Form: dfOnOff),
    (Name: 'FINITEFLOAT'; Form: dfOnOff), (Name: 'HINTS'; Form: dfAny),
    (Name: 'IMPORTEDDATA'; Form: dfOnOff), (Name: 'IOCHECKS'; Form: dfOnOff),
    (Name: 'IMPLICITBUILD'; Form: dfOnOff), (Name: 'LOCALSYMBOLS'; Form: dfOnOff),
    (Name: 'LONGSTRINGS'; Form: dfOnOff), (Name: 'OPENSTRINGS'; Form: dfOnOff),
    (Name: 'OPTIMIZATION'; Form: dfOnOff), (Name: 'OVERFLOWCHECKS'; Form: dfOnOff),
    (Name: 'RANGECHECKS'; Form: dfOnOff), (Name: 'REALCOMPATIBILITY'; Form: dfOnOff),
    (Name: 'REFERENCEINFO'; Form: dfOnOff), (Name: 'DEFINITIONINFO'; Form: dfOnOff),
    (Name: 'SAFEDIVIDE'; Form: dfOnOff), (Name: 'STACKCHECKS'; Form: dfOnOff),
    (Name: 'STACKFRAMES'; Form: dfOnOff), (Name: 'TYPEDADDRESS'; Form: dfOnOff),
    (Name: 'TYPEINFO'; Form: dfOnOff), (Name: 'UNSAFECODE'; Form: dfOnOff),
    (Name: 'METHODINFO'; Form: dfOnOff), (Name: 'VARSTRINGCHECKS'; Form: dfOnOff),
    (Name: 'WRITEABLECONST'; Form: dfOnOff), (Name: 'OBJEXPORTALL'; Form: dfOnOff),
    (Name: 'NATIVE_CPP_INTERFACES'; Form: dfOnOff),
    (Name: 'DYNAMICBASE'; Form: dfOnOff), (Name: 'SCOPEDENUMS'; Form: dfOnOff),
    (Name: 'POINTERMATH'; Form: dfOnOff),
    (Name: 'COMPATIBLELITERALS'; Form: dfOnOff),
    (Name: 'HIGHCHARUNICODE'; Form: dfOnOff), (Name: 'STRINGCHECKS'; Form: dfOnOff),
    (Name: 'OLDTYPELAYOUT'; Form: dfOnOff), (Name: 'WEAKLINKRTTI'; Form: dfOnOff),
    (Name: 'STRONGLINKTYPES'; Form: dfOnOff),
    (Name: 'EXCESSPRECISION'; Form: dfOnOff),
    (Name: 'EXTENDEDCOMPATIBILITY'; Form: dfOnOff),
    (Name: 'ZEROBASEDSTRINGS'; Form: dfOnOff), (Name: 'LEGACYIFEND'; Form: dfOnOff),
    (Name: 'ALLOWISOLATION'; Form: dfOnOff), (Name: 'ALLOWBIND'; Form: dfOnOff),
    (Name: 'HIGHENTROPYVA'; Form: dfOnOff),
    (Name: 'LARGEADDRESSAWARE'; Form: dfOnOff), (Name: 'NXCOMPAT'; Form: dfOnOff),
    (Name: 'TSAWARE'; Form: dfOnOff), (Name: 'DEBUGINFO'; Form: dfDebugInfo),
    (Name: 'INLINE'; Form: dfOnOffAuto), (Name: 'ALIGN'; Form: dfAlign),
    (Name: 'MINENUMSIZE'; Form: dfMinEnum), (Name: 'APPTYPE'; Form: dfAppType),
    (Name: 'TEXTBLOCK'; Form: dfTextBlock),
    (Name: 'DENYPACKAGEUNIT'; Form: dfOptWord), (Name: 'DESIGNONLY'; Form: dfOptWord),
    (Name: 'RUNONLY'; Form: dfOptWord), (Name: 'VARPROPSETTER'; Form: dfOptWord),
    (Name: 'DUPLICATEENABLE'; Form: dfOptWord),
    (Name: 'CODEALIGN'; Form: dfAny), (Name: 'IMAGEBASE'; Form: dfAny),
    (Name: 'MAXSTACKSIZE'; Form: dfAny), (Name: 'MINSTACKSIZE'; Form: dfAny),
    (Name: 'RESOURCERESERVE'; Form: dfAny), (Name: 'OBJPRIORITY'; Form: dfAny),
    (Name: 'MAXPAGESIZE'; Form: dfAny), (Name: 'EXTENSION'; Form: dfAny),
    (Name: 'INCLUDE'; Form: dfAny), (Name: 'LINK'; Form: dfAny),
    (Name: 'RESOURCE'; Form: dfAny), (Name: 'DESCRIPTION'; Form: dfAny),
    (Name: 'HPPEMIT'; Form: dfAny), (Name: 'NOINCLUDE'; Form: dfAny),
    (Name: 'SONAME'; Form: dfAny), (Name: 'SOVERSION'; Form: dfAny),
    (Name: 'SOPREFIX'; Form: dfAny), (Name: 'SOSUFFIX'; Form: dfAny),
    (Name: 'LIBVERSION'; Form: dfAny), (Name: 'LIBPREFIX'; Form: dfAny),
    (Name: 'LIBSUFFIX'; Form: dfAny), (Name: 'WEAKPACKAGEUNIT'; Form: dfAny),
    (Name: 'WARNINGS'; Form: dfAny), (Name: 'EXTERNALSYM'; Form: dfAny),
    (Name: 'NODEFINE'; Form: dfAny), (Name: 'OBJTYPENAME'; Form: dfAny),
    (Name: 'YD'; Form: dfAny), (Name: 'OLDOBJWARN'; Form: dfAny),
    (Name: 'WARN'; Form: dfAny), (Name: 'MESSAGE'; Form: dfAny),
    (Name: 'SETPEFLAGS'; Form: dfAny), (Name: 'SETPEOPTFLAGS'; Form: dfAny),
    (Name: 'SETPEOSVERSION'; Form: dfAny),
    (Name: 'SETPESUBSYSVERSION'; Form: dfAny),
    (Name: 'SETPEUSERVERSION'; Form: dfAny), (Name: 'REGION'; Form: dfAny),
    (Name: 'ENDREGION'; Form: dfAny), (Name: 'LINE'; Form: dfAny),
    (Name: 'RTTI'; Form: dfAny), (Name: 'PUSHOPT'; Form: dfAny),
    (Name: 'POPOPT'; Form: dfAny), (Name: 'IFDEF'; Form: dfAny),
    (Name: 'IFNDEF'; Form: dfAny), (Name: 'IFOPT'; Form: dfAny),
    (Name: 'ELSE'; Form: dfAny), (Name: 'ENDIF'; Form: dfAny),
    (Name: 'IF'; Form: dfAny), (Name: 'IFEND'; Form: dfAny),
    (Name: 'ELSEIF'; Form: dfAny), (Name: 'DEFINE'; Form: dfAny),
    (Name: 'UNDEF'; Form: dfAny));

// The long-form name AText[AFrom..AEnd) in cDirForms taking any argument
// (dfAny): CheckDirectiveForm says nothing then. No string is built.
function DirNameTakesAny(AText: PChar; AFrom, AEnd: Integer): Boolean;
var
  LIdx, LLen: Integer;
  LFirst: Char;
begin
  LLen := AEnd - AFrom;
  LFirst := UpCase(AText[AFrom]);
  for LIdx := Low(cDirForms) to High(cDirForms) do
    if (Length(cDirForms[LIdx].Name) = LLen) and
       (cDirForms[LIdx].Name[1] = LFirst) and
       SliceEqualsWord(AText + AFrom, LLen, cDirForms[LIdx].Name) then
      Exit(cDirForms[LIdx].Form = dfAny);
  Result := False;
end;

// Does CheckDirectiveForm certainly give no row for this body - a known
// name taking any argument, a switch group of `X+` / `X-` items, the I, L
// or R directive with a file? Its rules for exactly those shapes, read with
// no string built; any other shape (False) goes to CheckDirectiveFormRows,
// so this decides speed only. The managed locals there made every live
// directive pay a finalization frame and four string clears.
function DirFormPlain(AText: PChar; ALen: Integer): Boolean;

  function At(AIdx: Integer): Char;
  begin
    if AIdx < ALen then
      Result := AText[AIdx]
    else
      Result := #0;
  end;

  function LongAny(AFrom: Integer): Boolean;
  var
    LN: Integer;
  begin
    LN := AFrom;
    while (LN < ALen) and PasIsIdentChar(AText[LN]) do
      Inc(LN);
    Result := DirNameTakesAny(AText, AFrom, LN);
  end;

var
  LPos: Integer;
begin
  if (ALen = 0) or not CharInSet(AText^, ['A'..'Z', 'a'..'z']) then
    Exit(True);
  if CharInSet(At(1), ['A'..'Z', 'a'..'z', '_']) then
    Exit(LongAny(0));
  if CharInSet(UpCase(AText^), ['I', 'L', 'R']) and
     not CharInSet(At(1), ['+', '-']) then
    Exit(True);
  LPos := 0;
  while True do
  begin
    if not CharInSet(At(LPos + 1), ['+', '-']) then
      Exit(False);
    Inc(LPos, 2);
    if At(LPos) <> ',' then
      Exit(True);
    Inc(LPos);
    if not CharInSet(At(LPos), ['A'..'Z', 'a'..'z']) then
      Exit(False);
    if CharInSet(At(LPos + 1), ['A'..'Z', 'a'..'z', '_']) then
      Exit(LongAny(LPos));
  end;
end;

// The forms of a switch or long-form directive dcc refuses with E1030, in
// live text (spec 1.3.1, dcc64 37.0, 2026-11-29 and 2026-12-02). AText /
// ALen is the trimmed body, which starts with a letter. One row a
// directive; a refused directive is still read as before (error tolerance:
// the readers above change nothing for a form they do not know).
procedure TPasPreprocessor.CheckDirectiveForm(AFileId: Integer;
  const AToken: TPasToken; AText: PChar; ALen: Integer);
begin
  if not DirFormPlain(AText, ALen) then
    CheckDirectiveFormRows(AFileId, AToken, AText, ALen);
end;

procedure TPasPreprocessor.CheckDirectiveFormRows(AFileId: Integer;
  const AToken: TPasToken; AText: PChar; ALen: Integer);
var
  LPos, LN: Integer;
  LLetter, LNext: Char;
  LName, LWord, LNum, LToken: string;
  LHex: Integer;

  function At(AIdx: Integer): Char;
  begin
    if AIdx < ALen then
      Result := AText[AIdx]
    else
      Result := #0;
  end;

  procedure Bad(const AQuoted: string);
  begin
    DirError(AFileId, AToken, 'E1030 Invalid compiler directive: ''' +
      AQuoted + '''');
  end;

  function IsLetter(C: Char): Boolean;
  begin
    Result := CharInSet(C, ['A'..'Z', 'a'..'z']);
  end;

  // The word and the number the argument after the name starts with.
  procedure ReadArg(AFrom: Integer);
  var
    LAt, LEnd: Integer;
  begin
    // Blanks and tabs: what stands on the next line is not read (1.3.1).
    LAt := AFrom;
    while (LAt < ALen) and ((AText[LAt] = ' ') or (AText[LAt] = #9)) do
      Inc(LAt);
    LEnd := LAt;
    while (LEnd < ALen) and CharInSet(AText[LEnd], ['A'..'Z', 'a'..'z',
          '0'..'9']) do
      Inc(LEnd);
    SetString(LToken, AText + LAt, LEnd - LAt);
    LToken := UpperCase(LToken);
    LHex := -1;
    if At(LAt) = '$' then
    begin
      LEnd := LAt + 1;
      LHex := 0;
      while (LEnd < ALen) and CharInSet(AText[LEnd], ['0'..'9', 'A'..'F',
            'a'..'f']) and (LHex < $10000) do
      begin
        LHex := LHex * 16 + StrToInt('$' + AText[LEnd]);
        Inc(LEnd);
      end;
      if LEnd = LAt + 1 then
        LHex := -1;
    end;
    LEnd := LAt;
    while (LEnd < ALen) and IsLetter(AText[LEnd]) do
      Inc(LEnd);
    SetString(LWord, AText + LAt, LEnd - LAt);
    LWord := UpperCase(LWord);
    LEnd := LAt;
    while (LEnd < ALen) and CharInSet(AText[LEnd], ['0'..'9']) do
      Inc(LEnd);
    SetString(LNum, AText + LAt, LEnd - LAt);
    LPos := LAt;
  end;

  // `{$M min[,max]}` (1.3.1): a number, decimal or $hex, of at least 1024;
  // after a comma a second one no smaller; the rest is not read.
  function MPair(AFrom: Integer): Boolean;
  var
    LAt, LPart: Integer;
    LValue, LMin: Int64;
    LHexNum: Boolean;
  begin
    LAt := AFrom;
    LMin := 0;
    for LPart := 0 to 1 do
    begin
      while (LAt < ALen) and (AText[LAt] <= ' ') do
        Inc(LAt);
      LHexNum := At(LAt) = '$';
      if LHexNum then
        Inc(LAt);
      if not (CharInSet(At(LAt), ['0'..'9']) or
              (LHexNum and CharInSet(At(LAt), ['A'..'F', 'a'..'f']))) then
        Exit(False);
      LValue := 0;
      while CharInSet(At(LAt), ['0'..'9']) or
            (LHexNum and CharInSet(At(LAt), ['A'..'F', 'a'..'f'])) do
      begin
        if LValue < $100000000 then
          if LHexNum then
            LValue := LValue * 16 + StrToInt('$' + At(LAt))
          else
            LValue := LValue * 10 + Ord(At(LAt)) - Ord('0');
        Inc(LAt);
      end;
      if LPart = 0 then
      begin
        if LValue < 1024 then
          Exit(False);
        LMin := LValue;
        while (LAt < ALen) and (AText[LAt] <= ' ') do
          Inc(LAt);
        if At(LAt) <> ',' then
          Exit(True);
        Inc(LAt);
      end
      else if LValue < LMin then
        Exit(False);
    end;
    Result := True;
  end;

  procedure CheckLong(AFrom: Integer);
  var
    LForm: TDirArgForm;
    LFound: Boolean;
    LIdx: Integer;
  begin
    LN := AFrom;
    while (LN < ALen) and PasIsIdentChar(AText[LN]) do
      Inc(LN);
    SetString(LName, AText + AFrom, LN - AFrom);
    LFound := False;
    LForm := dfAny;
    for LIdx := Low(cDirForms) to High(cDirForms) do
      if (Length(cDirForms[LIdx].Name) = LN - AFrom) and
         SliceEqualsWord(AText + AFrom, LN - AFrom, cDirForms[LIdx].Name) then
      begin
        LFound := True;
        LForm := cDirForms[LIdx].Form;
        Break;
      end;
    if not LFound then
    begin
      Bad(LName);
      Exit;
    end;
    if LForm = dfAny then
      Exit;
    ReadArg(LN);
    case LForm of
      dfOnOff:
        LFound := (LWord = 'ON') or (LWord = 'OFF');
      dfOnOffAuto:
        LFound := (LWord = 'ON') or (LWord = 'OFF') or (LWord = 'AUTO');
      dfAlign:
        LFound := (LWord = 'ON') or (LWord = 'OFF') or (LNum = '1') or
          (LNum = '2') or (LNum = '4') or (LNum = '8') or (LNum = '16') or
          (LHex = 1) or (LHex = 2) or (LHex = 4) or (LHex = 8) or (LHex = 16);
      dfDebugInfo:
        LFound := (LWord = 'ON') or (LWord = 'OFF') or (LToken = '0') or
          (LToken = '1') or (LToken = '2');
      dfMinEnum:
        LFound := (LNum = '1') or (LNum = '2') or (LNum = '4');
      dfAppType:
        LFound := (LWord = 'CONSOLE') or (LWord = 'GUI');
      dfTextBlock:
        LFound := (LWord = 'NATIVE') or (LWord = 'CR') or (LWord = 'LF') or
          (LWord = 'CRLF');
      dfOptWord:
        LFound := not CharInSet(At(LPos), ['A'..'Z', 'a'..'z', '0'..'9']) or
          (LWord = 'ON') or (LWord = 'OFF');
    end;
    if not LFound then
      Bad(LName);
  end;

begin
  LPos := 0;
  if (ALen = 0) or not IsLetter(AText^) then
    Exit;
  // A name: two or more name characters (`{$YD}` too).
  if IsLetter(At(1)) or (At(1) = '_') then
  begin
    CheckLong(0);
    Exit;
  end;
  // A switch group.
  while True do
  begin
    LLetter := UpCase(At(LPos));
    LNext := At(LPos + 1);
    // {$I name}, {$L name}, {$R name}: a file, read elsewhere.
    if (LPos = 0) and CharInSet(LLetter, ['I', 'L', 'R']) and
       not CharInSet(LNext, ['+', '-']) then
      Exit;
    if CharInSet(LNext, ['+', '-']) then
      Inc(LPos, 2)
    else if CharInSet(LNext, ['0'..'9']) then
    begin
      if (LLetter = 'A') and (LNext = '1') and (At(LPos + 2) = '6') then
        Inc(LPos, 3)
      else if ((LLetter = 'A') and CharInSet(LNext, ['1', '2', '4', '8'])) or
              ((LLetter = 'Z') and CharInSet(LNext, ['1', '2', '4'])) or
              ((LLetter = 'D') and CharInSet(LNext, ['0', '1', '2'])) then
        Inc(LPos, 2)
      else
      begin
        Bad('$' + At(LPos) + LNext);
        Exit;
      end;
    end
    else if LNext = #0 then
    begin
      // A letter alone: the group's last item quotes it; at the head B, E
      // and Z compile, I, L and R name a file, and A, D, Y quote the brace.
      if LPos > 0 then
        Bad('$' + At(LPos))
      else if CharInSet(LLetter, ['A', 'D', 'Y']) then
        Bad('$' + At(LPos) + '}')
      else if not CharInSet(LLetter, ['B', 'E', 'Z', 'I', 'L', 'R']) then
        Bad('$' + At(LPos));
      Exit;
    end
    else if (LNext <= ' ') and (LPos = 0) then
    begin
      // The parameter directive of the letter (1.3.1).
      ReadArg(1);
      case LLetter of
        'A', 'Y', 'Z':
          if CharInSet(At(LPos), ['0'..'9']) and (LPos = 2) then
            Bad('$' + At(0) + ' ' + At(2))
          else
            Bad('$' + At(0) + ' ');
        'D':
          if At(LPos) <> '''' then
            if CharInSet(At(LPos), ['+', '-']) then
              Bad('$Z ')
            else
              Bad('$A ');
        'M':
          if not MPair(1) then
            Bad('$M');
      end;
      Exit;
    end
    else
      // After a comma the group's last item of another kind; anything else
      // ends the directive unread.
      Exit;
    if At(LPos) <> ',' then
      Exit;
    Inc(LPos);
    if not IsLetter(At(LPos)) then
    begin
      if At(LPos) = #0 then
        Bad('$}')
      else
        Bad('$' + At(LPos));
      Exit;
    end;
    // A name after the comma is the group's long-form last item.
    if IsLetter(At(LPos + 1)) or (At(LPos + 1) = '_') then
    begin
      CheckLong(LPos);
      Exit;
    end;
  end;
end;

procedure TPasPreprocessor.AddReject(AFileId, AStart, ANumber: Integer;
  const AText: string);
var
  LRef: TPasRejectRef;
begin
  LRef.FileId := AFileId;
  LRef.Start := AStart;
  LRef.Number := ANumber;
  LRef.Text := AText;
  LRef.PushFile := -1;
  LRef.PushStart := 0;
  LRef.WarnSeq := FWarnRefs.Count;
  LRef.MsgSeq := FMessages.Count;
  FRejects.Add(LRef);
end;

// The file AFileId ends with a {$PUSHOPT} open: one row a file, naming the
// innermost one (dcc 37.0, local/warnings/probe-b7 m01, p01).
procedure TPasPreprocessor.NoteOpenPush(AFileId: Integer);
var
  LRef: TPasRejectRef;
begin
  LRef.FileId := AFileId;
  LRef.Start := 0;
  LRef.Number := 1079;
  LRef.Text := '';
  LRef.PushFile := FPushSites[FPushSites.Count - 1].Key;
  LRef.PushStart := FPushSites[FPushSites.Count - 1].Value;
  if AFileId = 0 then
    LRef.Open := FPushSites.ToArray
  else
    LRef.Open := nil;
  LRef.WarnSeq := FWarnRefs.Count;
  LRef.MsgSeq := FMessages.Count;
  FRejects.Add(LRef);
end;

procedure TPasPreprocessor.AddWarnRef(AFileId: Integer;
  const AToken: TPasToken);
var
  LRef: TPasWarnRef;
begin
  LRef.VisIndex := FVisibleCount;
  LRef.FileId := AFileId;
  LRef.Start := AToken.Start;
  LRef.Len := AToken.Len;
  LRef.State := FOpt.Warn;
  FWarnRefs.Add(LRef);
end;

// The hints / warnings directives as dcc 37.0 reads them (spec 1.3.6,
// local/warnings/probe-infra P1, P2, P9, P13, P15):
//   $HINTS ON|OFF     $WARNINGS ON|OFF|ERROR
//   $WARN <id> ON|OFF|ERROR|DEFAULT
//   $MESSAGE [HINT|WARN|ERROR|FATAL] 'text'
// Words in any case; no + / - form; text after the state word (or after the
// message's literal) is ignored, a comma included. Anything dcc answers with
// E1030 - an unknown identifier, a missing or unknown state word, a message
// with no quoted text - changes nothing and records nothing here. DEFAULT is
// the state the unit started in.
function TPasPreprocessor.HandleWarnDirective(AFileId: Integer;
  const AToken: TPasToken; AWord: PChar; AWordLen: Integer; AArg: PChar;
  AArgLen: Integer): Boolean;
type
  TStateWord = (swNone, swOn, swOff, swError, swDefault);
var
  LPos: Integer;

  procedure SkipBlanks;
  begin
    while (LPos < AArgLen) and (AArg[LPos] <= ' ') do
      Inc(LPos);
  end;

  // The run of identifier characters at LPos, as a slice.
  procedure WordAt(out AP: PChar; out AN: Integer);
  begin
    AP := AArg + LPos;
    AN := 0;
    while (LPos + AN < AArgLen) and
          CharInSet(AArg[LPos + AN], ['A'..'Z', 'a'..'z', '0'..'9', '_']) do
      Inc(AN);
    Inc(LPos, AN);
  end;

  function StateWord: TStateWord;
  var
    LP: PChar;
    LN: Integer;
  begin
    SkipBlanks;
    WordAt(LP, LN);
    if SliceEqualsWord(LP, LN, 'ON') then Result := swOn
    else if SliceEqualsWord(LP, LN, 'OFF') then Result := swOff
    else if SliceEqualsWord(LP, LN, 'ERROR') then Result := swError
    else if SliceEqualsWord(LP, LN, 'DEFAULT') then Result := swDefault
    else Result := swNone;
  end;

  procedure Changed(const ABefore: TPasWarnSettings);
  begin
    if not PasSameWarnSettings(ABefore, FOpt.Warn) then
      AddWarnRef(AFileId, AToken);
  end;

var
  LBefore: TPasWarnSettings;
  LP: PChar;
  LN, LId: Integer;
  LMsg: TPasMessageRef;
  LText: string;
  LBroken: Boolean;
begin
  LPos := 0;
  LBefore := FOpt.Warn;
  // The argument is what the directive's FIRST line holds of it: a state
  // word, an identifier or a text on a later line is not read - E1030, and
  // for a text begun on the line E2052 with the text up to the line's end
  // (dcc 37.0: warnbreadth m5_ml2 .. m5_ml12, m5_l1 .. m5_l6). INLINE is not
  // probed for it.
  LBroken := False;
  if not SliceEqualsWord(AWord, AWordLen, 'INLINE') then
  begin
    LP := AWord + AWordLen;
    while LP < AArg do
    begin
      if (LP^ = #10) or (LP^ = #13) then
      begin
        AArgLen := 0;
        Break;
      end;
      Inc(LP);
    end;
    for LN := 0 to AArgLen - 1 do
      if (AArg[LN] = #10) or (AArg[LN] = #13) then
      begin
        AArgLen := LN;
        LBroken := True;
        Break;
      end;
  end;
  if SliceEqualsWord(AWord, AWordLen, 'HINTS') then
  begin
    case StateWord of
      swOn: FOpt.Warn.Hints := True;
      swOff: FOpt.Warn.Hints := False;
    else
      // Refused, and the hints are off all the same - `{$WARNINGS}` refused
      // leaves the warnings as they were (dcc 37.0: warnbreadth m5_h1 .. m5_h10).
      FOpt.Warn.Hints := False;
      AddReject(AFileId, AToken.Start, 1030, 'HINTS');
    end;
    Changed(LBefore);
    Exit(True);
  end;
  if SliceEqualsWord(AWord, AWordLen, 'WARNINGS') then
  begin
    case StateWord of
      swOn: FOpt.Warn.Warnings := wsOn;
      swOff: FOpt.Warn.Warnings := wsOff;
      swError: FOpt.Warn.Warnings := wsError;
    else
      AddReject(AFileId, AToken.Start, 1030, 'WARNINGS');
    end;
    Changed(LBefore);
    Exit(True);
  end;
  if SliceEqualsWord(AWord, AWordLen, 'WARN') then
  begin
    WordAt(LP, LN);
    LId := PasWarnIdOfName(LP, LN);
    if LId >= 0 then
      case StateWord of
        swOn: FOpt.Warn.SetId(LId, wsOn);
        swOff: FOpt.Warn.SetId(LId, wsOff);
        swError: FOpt.Warn.SetId(LId, wsError);
        swDefault: FOpt.Warn.SetId(LId, FStartState.Warn.Id(LId));
      else
        AddReject(AFileId, AToken.Start, 1030, 'WARN');
      end
    else
    begin
      // The word that is no identifier of the table, as written.
      SetString(LText, LP, LN);
      AddReject(AFileId, AToken.Start, 1030, LText);
    end;
    Changed(LBefore);
    Exit(True);
  end;
  // {$INLINE ON | OFF | AUTO} (6.4.1): journaled with the hints state, which
  // H2443 / H2445 are read beside.
  if SliceEqualsWord(AWord, AWordLen, 'INLINE') then
  begin
    SkipBlanks;
    WordAt(LP, LN);
    if SliceEqualsWord(LP, LN, 'OFF') then
      FOpt.Warn.NoInline := True
    else if SliceEqualsWord(LP, LN, 'ON') or
            SliceEqualsWord(LP, LN, 'AUTO') then
      FOpt.Warn.NoInline := False;
    Changed(LBefore);
    Exit(True);
  end;
  if not SliceEqualsWord(AWord, AWordLen, 'MESSAGE') then
    Exit(False);
  Result := True;
  LMsg.Kind := mkHint;
  if (LPos < AArgLen) and (AArg[LPos] <> '''') then
  begin
    WordAt(LP, LN);
    if SliceEqualsWord(LP, LN, 'HINT') then LMsg.Kind := mkHint
    else if SliceEqualsWord(LP, LN, 'WARN') then LMsg.Kind := mkWarn
    else if SliceEqualsWord(LP, LN, 'ERROR') then LMsg.Kind := mkError
    else if SliceEqualsWord(LP, LN, 'FATAL') then LMsg.Kind := mkFatal
    else
    begin
      // E1030 naming the word
      SetString(LText, LP, LN);
      AddReject(AFileId, AToken.Start, 1030, LText);
      Exit;
    end;
    SkipBlanks;
  end
  else if AArgLen = 0 then
  begin
    AddReject(AFileId, AToken.Start, 1030, '');
    Exit;
  end;
  if (LPos >= AArgLen) or (AArg[LPos] <> '''') then
  begin
    // E1030 'MESSAGE': no quoted text
    AddReject(AFileId, AToken.Start, 1030, 'MESSAGE');
    Exit;
  end;
  // One string literal, a doubled quote is a quote; the rest is ignored.
  Inc(LPos);
  LText := '';
  while LPos < AArgLen do
  begin
    if AArg[LPos] = '''' then
    begin
      if (LPos + 1 < AArgLen) and (AArg[LPos + 1] = '''') then
        Inc(LPos)
      else
        Break;
    end;
    LText := LText + AArg[LPos];
    Inc(LPos);
  end;
  LMsg.FileId := AFileId;
  LMsg.Start := AToken.Start;
  LMsg.Len := AToken.Len;
  LMsg.Text := LText;
  LMsg.WarnSeq := FWarnRefs.Count;
  LMsg.VisIndex := FVisibleCount;
  LMsg.Unterminated := LBroken and (LPos >= AArgLen);
  if LMsg.Unterminated then
    AddReject(AFileId, AToken.Start, 2052, '');
  FMessages.Add(LMsg);
end;

procedure TPasPreprocessor.HandleInclude(AFileId: Integer;
  const AToken: TPasToken; const AArg: string);
var
  LResolved, LKey: string;
  LNewId, LRefIdx, LBase, LIdx, LPushDepth: Integer;
  LFound: Boolean;
  LStream: TPasTokenStream;
  LRef: TPasIncludeRef;
begin
  // The site is recorded FIRST, whatever becomes of the file: a Go To list
  // shows the directive that is there, and a broken include is the one a
  // reader most wants to jump to. IncludedFileId is patched in below once
  // the file has an id.
  LRef.FileId := AFileId;
  LRef.Start := AToken.Start;
  LRef.Len := AToken.Len;
  LRef.Arg := AArg;
  LRef.Path := '';
  LRef.IncludedFileId := -1;
  LRef.VisIndex := FVisibleCount;
  LRefIdx := FIncludeRefs.Add(LRef);
  // Looked up beside the MAIN file (id 0), whichever file names it - dcc's
  // rule; the naming file is only the manager's last-resort tolerance. A
  // name the manager refuses is not found; a file-system raise past that
  // (a device name that exists and cannot be read) is too - dcc's F1026 at
  // the directive, never an exception that drops the whole unit.
  try
    LFound := FSourceManager.ResolveInclude(FFileNames[0],
      FFileNames[AFileId], AArg, LResolved);
  except
    on EInOutError do
      LFound := False;
    on EArgumentException do
      LFound := False;
  end;
  if not LFound then
  begin
    Diag(ppIncludeNotFound, AFileId, AToken.Start, AToken.Len, AArg);
    Exit;
  end;
  LRef.Path := LResolved;
  FIncludeRefs[LRefIdx] := LRef;
  LKey := LowerCase(LResolved);
  if FIncludePathStack.Contains(LKey) then
  begin
    Diag(ppIncludeCycle, AFileId, AToken.Start, AToken.Len, LResolved);
    Exit;
  end;
  if FIncludePathStack.Count >= MAX_INCLUDE_DEPTH then
  begin
    Diag(ppIncludeTooDeep, AFileId, AToken.Start, AToken.Len, LResolved);
    Exit;
  end;

  // Shared across includers (see TPasSourceManager.FIncludeStreams): the
  // stream is includer-independent; the per-includer conditional state only
  // decides which of its tokens land in THIS unit's Visible/Skipped.
  try
    LStream := FSourceManager.IncludeStream(LResolved);
  except
    on E: EInOutError do
    begin
      Diag(ppIncludeNotFound, AFileId, AToken.Start, AToken.Len, AArg);
      Exit;
    end;
    on E: EStreamError do
    begin
      Diag(ppIncludeNotFound, AFileId, AToken.Start, AToken.Len, AArg);
      Exit;
    end;
  end;
  FFileNames.Add(LResolved);
  FFiles.Add(LStream);
  FSkipped.Add(TList<TPasSkippedRegion>.Create);
  FDeadDirectives.Add(TList<TPasSkippedRegion>.Create);
  LNewId := FFiles.Count - 1;
  LRef.IncludedFileId := LNewId;
  FIncludeRefs[LRefIdx] := LRef;

  LBase := FCondBase;
  FCondBase := FCond.Count;
  FIncludePathStack.Add(LKey);
  LPushDepth := FPushBase;
  FPushBase := FPushSites.Count;
  try
    ProcessFile(LNewId);
  finally
    FIncludePathStack.Delete(FIncludePathStack.Count - 1);
  end;
  // A {$PUSHOPT} the include opened and left open: W1079 at its end, though
  // the includer may still close it - which is no W1078 there: what an
  // include leaves open is its includer's. What the include popped of its
  // includer's is gone for the includer too.
  if not FStopped and (FPushSites.Count > FPushBase) then
    NoteOpenPush(LNewId);
  if FPushBase > LPushDepth then
    FPushBase := LPushDepth;
  // A conditional the include opened and left open: dcc's E2280, at the
  // include (F22). It stays open here and the includer may close it. Not
  // after a stop inside the include (StopAtImplementation).
  if not FStopped then
  for LIdx := 0 to FCond.Count - 1 do
    if FCond.List[LIdx].OpenFile = LNewId then
      Diag(ppUnterminatedConditional, LNewId, FCond.List[LIdx].OpenStart,
        FCond.List[LIdx].OpenLen);
  if LBase < FCond.Count then
    FCondBase := LBase
  else
    FCondBase := FCond.Count;
end;

procedure TPasPreprocessor.PushCond(AFileId: Integer; const AToken: TPasToken;
  AParent, ATaken, AWantsIfEnd: Boolean);
var
  LFrame: TCondFrame;
begin
  LFrame.ParentActive := AParent;
  LFrame.AnyTaken := ATaken;
  LFrame.ThisActive := ATaken;
  LFrame.SeenElse := False;
  LFrame.WantsIfEnd := AWantsIfEnd;
  LFrame.OpenFile := AFileId;
  LFrame.OpenStart := AToken.Start;
  LFrame.OpenLen := AToken.Len;
  // The 33rd conditional nested in 32 open ones, live or skipped (1.3.2).
  if FCond.Count = MAX_COND_NESTING then
    DirError(AFileId, AToken, 'E2279 Too many nested conditional directives');
  FCond.Add(LFrame);
end;

// An $ELSE/$ELSEIF/$ENDIF/$IFEND whose conditional (ATop) the includer of
// this file opened: dcc 37.0 never pairs a directive across an include
// boundary (F22). Acted on all the same - the tolerance of the unit header.
procedure TPasPreprocessor.CheckCrossInclude(AFileId: Integer;
  const AToken: TPasToken; ATop: Integer);
begin
  if (ATop >= 0) and (ATop < FCondBase) then
    Diag(ppCrossIncludeConditional, AFileId, AToken.Start, AToken.Len);
end;

function TPasPreprocessor.ApplySwitches(const ABody: string): Integer;
var
  LOpt: TPasOptState;
begin
  // One reader for the in-file switch and the command line (ApplySwitchText);
  // a changed $A / $Z goes through its setter, which records the event. The
  // result is ApplySwitchText's: where the group's last item of another kind
  // starts.
  LOpt := FOpt;
  Result := ApplySwitchText(LOpt, ABody, FTouched);
  FOpt.Switches := LOpt.Switches;
  FOpt.DebugLevel1 := LOpt.DebugLevel1;
  FOpt.YRefs := LOpt.YRefs;
  SetMinEnumSize(LOpt.MinEnumSize);
  SetAlign(LOpt.Align);
end;

// The ON / OFF argument of a long-form switch; False for anything else, which
// changes nothing.
// The state word is the argument's leading run of letters: what follows it
// is ignored (1.3.1 - `{$RANGECHECKS ON,Q+}` and `{$RANGECHECKS OFF,
// OVERFLOWCHECKS OFF}` change R alone, dcc64 37.0, 2026-11-29).
// The leading run of letters of a directive argument - the word a switch
// reads; what follows it is not read (1.3.1).
function PasLeadingWord(const AArg: string): string;
var
  LLen: Integer;
begin
  LLen := 0;
  while (LLen < Length(AArg)) and
        CharInSet(AArg[LLen + 1], ['A'..'Z', 'a'..'z']) do
    Inc(LLen);
  Result := Copy(AArg, 1, LLen);
end;

function TryOnOff(const AArg: string; out AOn: Boolean): Boolean;
var
  LLen: Integer;
  LWord: string;
begin
  LLen := 0;
  while (LLen < Length(AArg)) and
        CharInSet(AArg[LLen + 1], ['A'..'Z', 'a'..'z']) do
    Inc(LLen);
  LWord := Copy(AArg, 1, LLen);
  AOn := SameText(LWord, 'ON');
  Result := AOn or SameText(LWord, 'OFF');
end;

procedure TPasPreprocessor.ApplyLongSwitch(AKind: TLongSwitch;
  const AArg: string);
var
  LOn: Boolean;

  procedure SetSwitch(ALetter: Char);
  begin
    if not TryOnOff(AArg, LOn) then
      Exit;
    FOpt.Switches[ALetter] := LOn;
    Include(FTouched, TPasOption(Ord(ALetter) - Ord('A')));
  end;

begin
  if AKind = lsRangeChecks then SetSwitch('R')
  else if AKind = lsOverflowChecks then SetSwitch('Q')
  else if AKind = lsIOChecks then SetSwitch('I')
  else if AKind = lsOptimization then SetSwitch('O')
  else if AKind = lsBoolEval then SetSwitch('B')
  else if AKind = lsWriteableConst then SetSwitch('J')
  else if AKind = lsTypedAddress then SetSwitch('T')
  else if AKind = lsExtendedSyntax then SetSwitch('X')
  else if AKind = lsLongStrings then SetSwitch('H')
  else if AKind = lsStackFrames then SetSwitch('W')
  else if AKind = lsSafeDivide then SetSwitch('U')
  else if AKind = lsOpenStrings then SetSwitch('P')
  else if AKind = lsAssertions then SetSwitch('C')
  else if AKind = lsDebugInfo then
  begin
    SetSwitch('D');
    FOpt.DebugLevel1 := False;
  end
  else if AKind = lsLocalSymbols then SetSwitch('L')
  else if AKind = lsReferenceInfo then
  begin
    SetSwitch('Y');
    FOpt.YRefs := FOpt.Switches['Y'];
  end
  // The long forms with no entry here before - dcc64 37.0 moves the letter
  // $IFOPT reads for each (local/probe-b62 T): TYPEINFO is $M (19.1.1),
  // DEFINITIONINFO is $YD, Y+ to $IFOPT, and its OFF is Y-; STACKCHECKS is
  // $S. A `{$IFOPT M+}` after `{$TYPEINFO ON}` took the other branch (audit
  // E2-17).
  else if AKind = lsTypeInfo then SetSwitch('M')
  else if AKind = lsDefinitionInfo then
  begin
    SetSwitch('Y');
    FOpt.YRefs := False;
  end
  else if AKind = lsStackChecks then SetSwitch('S')
  // `{$YD}` is a two-letter word, so it is classified here, not as a
  // switch group; it is Y+ and ends the group (ApplySwitchText's rule).
  else if AKind = lsYD then
  begin
    FOpt.Switches['Y'] := True;
    FOpt.YRefs := False;
    Include(FTouched, optY);
  end
  else if AKind = lsAppType then
  begin
    if SameText(AArg, 'CONSOLE') or SameText(AArg, 'GUI') then
    begin
      var LApp: TPasAppTypeEvent;
      LApp.VisIndex := FVisibleCount;
      LApp.Console := SameText(AArg, 'CONSOLE');
      FAppTypeEvents.Add(LApp);
    end;
  end
  else if AKind = lsImportedData then SetSwitch('G')
  else if AKind = lsVarStringChecks then SetSwitch('V')
  else if AKind = lsPointerMath then
  begin
    // Long-form only, positional (10.1.4): read at an operator and at a
    // pointer type's declaration - see PointerMathEvents.
    if not TryOnOff(AArg, LOn) then
      Exit;
    SetPointerMath(LOn);
  end
  else if AKind = lsRealCompat then
  begin
    // Long-form only, positional (4.10): read where `Real` is written -
    // see RealCompatEvents.
    if not TryOnOff(AArg, LOn) then
      Exit;
    SetRealCompat(LOn);
  end
  else if AKind = lsHighCharUnicode then
  begin
    // Long-form only, positional (7.3.2): read at each character escape
    // - see HighCharEvents.
    if not TryOnOff(AArg, LOn) or (LOn = FHighChar) then
      Exit;
    FHighChar := LOn;
    Journal(FHighCharEvents, Ord(LOn));
  end
  else if AKind = lsMethodInfo then
  begin
    // `{$IFOPT M+}` reads it beside the letter - TPasOptState.MethodInfo.
    if not TryOnOff(AArg, LOn) then
      Exit;
    FOpt.MethodInfo := LOn;
    Include(FTouched, optM);
  end
  else if AKind = lsZeroBasedStrings then
  begin
    // Read by `{$IF Low(string) ..}` (EvalIfExpression's context) and,
    // positionally, by ZeroBasedStringsAt.
    if not TryOnOff(AArg, LOn) then
      Exit;
    SetZeroBased(LOn);
  end
  else if AKind = lsScopedEnums then
  begin
    // Long-form only (no single-letter twin). Positional: the resolver reads
    // the state at each enum's declaration site - see TPasStateEvent.
    if not TryOnOff(AArg, LOn) then
      Exit;
    SetScopedEnums(LOn);
    Include(FTouched, optScopedEnums);
  end
  else if AKind = lsRtti then
  begin
    ApplyRtti(AArg);
    Include(FTouched, optRtti);
  end
  else if AKind = lsMinEnumSize then
  begin
    // The long form of {$Z1/2/4} (13.0 docs list both). Positional - see
    // TPasStateEvent.
    if (Length(AArg) = 1) and CharInSet(AArg[1], ['1', '2', '4']) then
    begin
      SetMinEnumSize(Ord(AArg[1]) - Ord('0'));
      Include(FTouched, optZ);
    end;
  end
  else if AKind = lsAlign then
  begin
    // The long form of {$A1/2/4/8/16}, plus ON/OFF for {$A+}/{$A-}.
    // Positional - see TPasStateEvent. dcc rejects any other value (E1030 on
    // `{$ALIGN 32}`), so an unrecognized argument changes nothing rather than
    // inventing a cap.
    if TryOnOff(AArg, LOn) then
    begin
      if LOn then
        SetAlign(8)
      else
        SetAlign(1);
    end
    else if (AArg = '1') or (AArg = '2') or (AArg = '4') or (AArg = '8') or
            (AArg = '16') then
      SetAlign(StrToInt(AArg))
    else
      Exit;
    Include(FTouched, optA);
  end
  else if AKind = lsVarPropSetter then
  begin
    // 13.1.6. Long-form-only ON/OFF like SCOPEDENUMS, but NOT positional:
    // nothing reads it per-declaration yet, because PasTree emits no E2282.
    if not TryOnOff(AArg, LOn) then
      Exit;
    FOpt.VarPropSetter := LOn;
    Include(FTouched, optVarPropSetter);
  end
  else if AKind = lsTextBlock then
  begin
    // B.6.3: NATIVE, CR, LF or CRLF; text after the word is not read. Any
    // other word, or none, changes nothing (E1030, CheckDirectiveForm).
    var LWord := PasLeadingWord(AArg);
    if SameText(LWord, 'NATIVE') then
      SetTextBlock(PAS_TEXTBLOCK_NATIVE)
    else if SameText(LWord, 'CR') then
      SetTextBlock(PAS_TEXTBLOCK_CR)
    else if SameText(LWord, 'LF') then
      SetTextBlock(PAS_TEXTBLOCK_LF)
    else if SameText(LWord, 'CRLF') then
      SetTextBlock(PAS_TEXTBLOCK_CRLF);
  end
  else if AKind = lsLegacyIfEnd then
  begin
    // 1.3.2. Read at each closer, not at its opener: `{$IF X}{$LEGACYIFEND
    // ON}{$ENDIF}` is E2029. {$PUSHOPT} saves it and an include's setting
    // outlives the include, like any switch (dcc64 37.0).
    if not TryOnOff(AArg, LOn) then
      Exit;
    FOpt.LegacyIfEnd := LOn;
    Include(FTouched, optLegacyIfEnd);
  end;
end;

// {$RTTI mode METHODS(set) FIELDS(set) PROPERTIES(set)} (19.2.1). Real
// grammar, not an ON/OFF flag -- AArg is everything after the word RTTI,
// e.g. 'EXPLICIT METHODS([vcPublic,vcPublished]) FIELDS([vcPrivate..vcPublic])'.
// A malformed clause simply stops the scan (leaving whatever was parsed so
// far) rather than raising a diagnostic -- this mirrors ApplySwitches'
// existing "no boolean state to track, just stop" tolerance, since a
// misparsed RTTI directive must never cascade into an unrelated E-code the
// way the brace-comment/`{$SCOPEDENUMS}` lesson (test-coverage-plan batch 5)
// warns about for directive text in general.
{ dcc's verdicts on an RTTI directive's clause list (spec 19.2.1; dcc64 37.0, spec
  audit g6 R01-R05, local/sa4-intf/rtti): an optional INHERIT / EXPLICIT
  first, then METHODS / FIELDS / PROPERTIES clauses, each once, separated by
  blanks only, each with one parenthesised constant expression. Anything
  else - no word at all, a mode word after a clause or twice, an unknown
  word, a comma between clauses, a repeat, a clause with no parentheses or
  unbalanced ones - is E1030 'RTTI', one per directive. The expression is a
  TVisibilityClasses constant: a string or a number there (`FIELDS(5)`,
  `FIELDS([1])`) is E2572; a misspelt visibility name in the brackets
  (vc-prefixed, not one of the four) is E2003 for the first one. Before the
  module header the directive is E2609, and every name in it is E2003 there
  (System is not in scope yet). A name that is not vc-prefixed (a declared
  constant, `DefaultFieldRttiVisibility`, an undeclared one) is the semantic
  side's: recorded in RttiNames, in order, up to the first row said here -
  and once one is recorded, a misspelt visibility name after it is recorded
  too rather than said, since dcc's one E2003 is for the first undeclared
  name whichever it is (`FIELDS([NoSuch1, NoSuch2])` is NoSuch1's; dcc64
  37.0, 2026-12-18). }
procedure TPasPreprocessor.CheckRtti(AFileId: Integer; const AToken: TPasToken;
  const AArg: string);
const
  CVis: array[0..3] of string = ('VCPRIVATE', 'VCPROTECTED', 'VCPUBLIC',
    'VCPUBLISHED');
var
  LPos, LLen, LDepth, LStart, LIdx: Integer;
  LWord, LSeen: string;
  LBefore, LClause, LReported, LNamed: Boolean;

  procedure SkipWs;
  begin
    while (LPos <= LLen) and CharInSet(AArg[LPos], [' ', #9, #13, #10]) do
      Inc(LPos);
  end;

  function ReadWord: string;
  begin
    LStart := LPos;
    while (LPos <= LLen) and
          CharInSet(AArg[LPos], ['A'..'Z', 'a'..'z', '0'..'9', '_']) do
      Inc(LPos);
    Result := UpperCase(Copy(AArg, LStart, LPos - LStart));
  end;

  procedure Report(ACode: TPasPPDiagCode; const ADetail: string = '');
  begin
    Diag(ACode, AFileId, AToken.Start, AToken.Len, ADetail);
  end;

  procedure Note(const AName: string);
  var
    LName: TPasRttiName;
  begin
    LName.FileId := AFileId;
    LName.Start := AToken.Start;
    LName.Len := AToken.Len;
    LName.Name := AName;
    FRttiNames.Add(LName);
    LNamed := True;
  end;

  function IsOperatorWord(const AUpper: string): Boolean;
  begin
    Result := (AUpper = 'NOT') or (AUpper = 'AND') or (AUpper = 'OR') or
      (AUpper = 'XOR') or (AUpper = 'IN') or (AUpper = 'DIV') or
      (AUpper = 'MOD') or (AUpper = 'SHL') or (AUpper = 'SHR') or
      (AUpper = 'IS') or (AUpper = 'AS');
  end;

  function IsVis(const AUpper: string): Boolean;
  begin
    for var LV in CVis do
      if LV = AUpper then
        Exit(True);
    Result := False;
  end;

  // The expression between the clause's parentheses, AArg[AFrom..ATo].
  procedure CheckExpr(AFrom, ATo: Integer);
  var
    LP, LS: Integer;
    LName: string;
    LInSet, LLiteral: Boolean;
  begin
    LP := AFrom;
    LInSet := False;
    LLiteral := False;
    while LP <= ATo do
    begin
      case AArg[LP] of
        '[':
          begin
            LInSet := True;
            Inc(LP);
          end;
        // A literal whole - a string's letters and a number's hex digits
        // or exponent are no names.
        '''':
          begin
            LLiteral := True;
            Inc(LP);
            while (LP <= ATo) and (AArg[LP] <> '''') do
              Inc(LP);
            Inc(LP);
          end;
        '0'..'9', '#', '$':
          begin
            LLiteral := True;
            Inc(LP);
            while (LP <= ATo) and
                  CharInSet(AArg[LP], ['A'..'Z', 'a'..'z', '0'..'9', '_', '$']) do
              Inc(LP);
          end;
        'A'..'Z', 'a'..'z', '_':
          begin
            // A dotted name whole (`System.DefaultFieldRttiVisibility`,
            // `TRec.K`): its segments are no names of their own.
            LS := LP;
            // A range's `..` ends the name (`vcPrivate..vcPublic`).
            while (LP <= ATo) and
                  (CharInSet(AArg[LP], ['A'..'Z', 'a'..'z', '0'..'9', '_']) or
                   (AArg[LP] = '.') and (LP < ATo) and
                   CharInSet(AArg[LP + 1], ['A'..'Z', 'a'..'z', '_'])) do
              Inc(LP);
            LName := Copy(AArg, LS, LP - LS);
            if IsOperatorWord(UpperCase(LName)) then
              // `not`, `and`, `in`...: no name.
            else if LReported then
              // One row per directive.
            else if LBefore or (not LNamed and LInSet and
               SameText(Copy(LName, 1, 2), 'vc') and
               not IsVis(UpperCase(LName))) then
            begin
              Report(ppRttiUndeclared, LName);
              LReported := True;
            end
            else if not SameText(Copy(LName, 1, 2), 'vc') or
               not IsVis(UpperCase(LName)) then
              Note(LName);
          end;
      else
        Inc(LP);
      end;
    end;
    if LLiteral and not LReported then
    begin
      Report(ppRttiSetExpected);
      LReported := True;
    end;
  end;

begin
  LLen := Length(AArg);
  LPos := 1;
  LReported := False;
  LNamed := False;
  LBefore := (AFileId = 0) and (FVisibleCount = 0);
  if LBefore then
    Report(ppRttiBeforeHeader);
  SkipWs;
  LWord := ReadWord;
  LClause := (LWord = 'EXPLICIT') or (LWord = 'INHERIT');   // a mode word
  if LClause then
  begin
    SkipWs;
    LWord := ReadWord;
  end;
  if LWord = '' then
  begin
    // `{$RTTI}` or `{$RTTI ,}`; `{$RTTI EXPLICIT}` alone is dcc's.
    if (LPos <= LLen) or not LClause then
      Report(ppRttiInvalid, 'RTTI');
    Exit;
  end;
  LSeen := '|';
  repeat
    if ((LWord <> 'METHODS') and (LWord <> 'FIELDS') and
        (LWord <> 'PROPERTIES')) or (Pos('|' + LWord + '|', LSeen) > 0) then
    begin
      Report(ppRttiInvalid, 'RTTI');
      Exit;
    end;
    LSeen := LSeen + LWord + '|';
    SkipWs;
    if (LPos > LLen) or (AArg[LPos] <> '(') then
    begin
      Report(ppRttiInvalid, 'RTTI');
      Exit;
    end;
    LIdx := LPos;
    LDepth := 0;
    LClause := False;
    while LPos <= LLen do
    begin
      if AArg[LPos] = '(' then
        Inc(LDepth)
      else if AArg[LPos] = ')' then
      begin
        Dec(LDepth);
        if LDepth = 0 then
        begin
          LClause := True;
          Break;
        end;
      end
      else if AArg[LPos] = '''' then
      begin
        Inc(LPos);
        while (LPos <= LLen) and (AArg[LPos] <> '''') do
          Inc(LPos);
      end;
      Inc(LPos);
    end;
    if not LClause then
    begin
      // The directive's end inside an open set bracket is dcc's expression
      // reader's E2029 at the closing brace (19.2.1, probe d_unbalanced);
      // other unbalanced parentheses E1030.
      if Length(StringReplace(Copy(AArg, LIdx, MaxInt), '[', '',
           [rfReplaceAll])) < Length(StringReplace(Copy(AArg, LIdx, MaxInt),
           ']', '', [rfReplaceAll])) then
        DirError(AFileId, AToken,
          'E2029 '']'' expected but identifier ''}'' found')
      else
        Report(ppRttiInvalid, 'RTTI');
      Exit;
    end;
    // `FIELDS()`: no expression (probe d_empty_parens).
    if Trim(Copy(AArg, LIdx + 1, LPos - LIdx - 1)) = '' then
    begin
      DirError(AFileId, AToken, 'E2029 Expression expected but '')'' found');
      Exit;
    end;
    CheckExpr(LIdx + 1, LPos - 1);
    Inc(LPos);   // ')'
    SkipWs;
    if LPos > LLen then
      Break;
    LWord := ReadWord;
    if LWord = '' then
    begin
      Report(ppRttiInvalid, 'RTTI');   // a `,` or another stray token
      Exit;
    end;
  until False;
end;

procedure TPasPreprocessor.ApplyRtti(const AArg: string);
var
  LPos: Integer;

  procedure SkipWs;
  begin
    while (LPos <= Length(AArg)) and CharInSet(AArg[LPos], [' ', #9]) do
      Inc(LPos);
  end;

  function ReadIdent: string;
  var
    LStart: Integer;
  begin
    SkipWs;
    LStart := LPos;
    while (LPos <= Length(AArg)) and
      CharInSet(AArg[LPos], ['A'..'Z', 'a'..'z']) do
      Inc(LPos);
    Result := UpperCase(Copy(AArg, LStart, LPos - LStart));
  end;

  function ReadVisibility(out AVis: TPasRttiVisibility): Boolean;
  var
    LName: string;
  begin
    LName := ReadIdent;
    if LName = 'VCPRIVATE' then AVis := rvPrivate
    else if LName = 'VCPROTECTED' then AVis := rvProtected
    else if LName = 'VCPUBLIC' then AVis := rvPublic
    else if LName = 'VCPUBLISHED' then AVis := rvPublished
    else Exit(False);
    Result := True;
  end;

  function ReadVisibilitySet(out ASet: TPasRttiVisibilitySet): Boolean;
  var
    LFrom, LTo, LV: TPasRttiVisibility;
  begin
    ASet := [];
    SkipWs;
    if (LPos > Length(AArg)) or (AArg[LPos] <> '[') then
      Exit(False);
    Inc(LPos); // '['
    SkipWs;
    while (LPos <= Length(AArg)) and (AArg[LPos] <> ']') do
    begin
      if not ReadVisibility(LFrom) then
        Exit(False);
      LTo := LFrom;
      SkipWs;
      if (LPos + 1 <= Length(AArg)) and (AArg[LPos] = '.') and
        (AArg[LPos + 1] = '.') then
      begin
        Inc(LPos, 2);
        if not ReadVisibility(LTo) then
          Exit(False);
      end;
      for LV := LFrom to LTo do
        Include(ASet, LV);
      SkipWs;
      if (LPos <= Length(AArg)) and (AArg[LPos] = ',') then
      begin
        Inc(LPos);
        SkipWs;
      end;
    end;
    if (LPos > Length(AArg)) or (AArg[LPos] <> ']') then
      Exit(False);
    Inc(LPos); // ']'
    Result := True;
  end;

  // METHODS/FIELDS/PROPERTIES ( [set] ) -- AName already read.
  function ReadCategory(const AName: string; out ASet: TPasRttiVisibilitySet)
    : Boolean;
  begin
    Result := False;
    SkipWs;
    if (LPos > Length(AArg)) or (AArg[LPos] <> '(') then
      Exit;
    Inc(LPos); // '('
    if not ReadVisibilitySet(ASet) then
      Exit;
    SkipWs;
    if (LPos > Length(AArg)) or (AArg[LPos] <> ')') then
      Exit;
    Inc(LPos); // ')'
    Result := True;
  end;

var
  LWord: string;
  LSet: TPasRttiVisibilitySet;
begin
  LPos := 1;
  LWord := ReadIdent;
  if LWord = 'EXPLICIT' then
    FOpt.Rtti.Mode := rmExplicit
  else if LWord = 'INHERIT' then
    FOpt.Rtti.Mode := rmInherit
  else
    Exit; // no recognizable mode word -- nothing else to trust either

  while True do
  begin
    SkipWs;
    if LPos > Length(AArg) then
      Exit;
    LWord := ReadIdent;
    if LWord = '' then
      Exit;
    if LWord = 'METHODS' then
    begin
      if not ReadCategory(LWord, LSet) then Exit;
      FOpt.Rtti.HasMethods := True;
      FOpt.Rtti.Methods := LSet;
    end
    else if LWord = 'FIELDS' then
    begin
      if not ReadCategory(LWord, LSet) then Exit;
      FOpt.Rtti.HasFields := True;
      FOpt.Rtti.Fields := LSet;
    end
    else if LWord = 'PROPERTIES' then
    begin
      if not ReadCategory(LWord, LSet) then Exit;
      FOpt.Rtti.HasProperties := True;
      FOpt.Rtti.Properties := LSet;
    end
    else
      Exit; // unrecognized clause -- stop rather than guess
  end;
end;

// A positional option's change (TPasStateEvent), journaled at the CURRENT end
// of the visible stream: the directive token itself is trivia (never
// visible), so the new state holds from the next visible token on. The
// setters below call it only for a real change, so the journal stays
// minimal.
procedure TPasPreprocessor.Journal(AEvents: TList<TPasStateEvent>;
  AValue: Integer);
var
  LEvent: TPasStateEvent;
begin
  LEvent.VisIndex := FVisibleCount;
  LEvent.Value := AValue;
  AEvents.Add(LEvent);
end;

procedure TPasPreprocessor.SetTextBlock(AValue: Integer);
begin
  if FOpt.TextBlock = AValue then
    Exit;
  FOpt.TextBlock := AValue;
  Journal(FTextBlockEvents, AValue);
end;

procedure TPasPreprocessor.SetZeroBased(AValue: Boolean);
begin
  if FOpt.ZeroBasedStrings = AValue then
    Exit;
  FOpt.ZeroBasedStrings := AValue;
  Journal(FZeroBasedEvents, Ord(AValue));
end;

procedure TPasPreprocessor.SetPointerMath(AValue: Boolean);
begin
  if FOpt.PointerMath = AValue then
    Exit;
  FOpt.PointerMath := AValue;
  Journal(FPointerMathEvents, Ord(AValue));
end;

procedure TPasPreprocessor.SetRealCompat(AValue: Boolean);
begin
  if FOpt.RealCompat = AValue then
    Exit;
  FOpt.RealCompat := AValue;
  Journal(FRealCompatEvents, Ord(AValue));
end;

procedure TPasPreprocessor.SetScopedEnums(AValue: Boolean);
begin
  if FOpt.ScopedEnums = AValue then
    Exit;
  FOpt.ScopedEnums := AValue;
  Journal(FScopedEnumsEvents, Ord(AValue));
end;

procedure TPasPreprocessor.SetMinEnumSize(AValue: Integer);
begin
  // The boolean table and the SIZE are two views of one setting, and every
  // writer has to keep both: `{$Z4}` and `{$MINENUMSIZE 4}` used to move the
  // size only, so `{$IFOPT Z+}` right after them read the stale default.
  // dcc's own equivalence is {$Z+} = {$Z4}, so anything above 1 is "+".
  FOpt.Switches['Z'] := AValue > 1;
  if FOpt.MinEnumSize = AValue then
    Exit;
  FOpt.MinEnumSize := AValue;
  Journal(FMinEnumEvents, AValue);
end;

procedure TPasPreprocessor.SetAlign(AValue: Integer);
begin
  FOpt.Switches['A'] := AValue > 1;   // {$A+} is {$A8} - see SetMinEnumSize
  if FOpt.Align = AValue then
    Exit;
  FOpt.Align := AValue;
  Journal(FAlignEvents, AValue);
end;
// The DefineRefs and IfNameRefs of one `$IF`/`$ELSEIF` expression, from spans
// relative to its text (CondEval's DefinedSpans / NameSpans). Not a method:
// TPasCondSpan is CondEval's, which only the implementation may use.
procedure RecordIfRefs(APre: TPasPreprocessor; const AExpr: string;
  AFileId, AExprStart: Integer; AActive: Boolean;
  const ADefined, ANames: TArray<TPasCondSpan>);
var
  LIdx: Integer;
  LRef: TPasDefineRef;
  LNameRef: TPasIfNameRef;
begin
  for LIdx := 0 to High(ADefined) do
  begin
    LRef.FileId := AFileId;
    LRef.Start := AExprStart + ADefined[LIdx].Start;
    LRef.Len := ADefined[LIdx].Len;
    LRef.Name := APre.FDefineNames.Intern(
      PChar(Pointer(AExpr)) + ADefined[LIdx].Start, LRef.Len);
    LRef.Kind := drDefined;
    LRef.Active := AActive;
    APre.FDefineRefs.Add(LRef);
  end;
  // CompilerVersion, a constant, a callee - for a hover or a jump on it, see
  // TPasIfNameRef.
  for LIdx := 0 to High(ANames) do
  begin
    LNameRef.FileId := AFileId;
    LNameRef.Start := AExprStart + ANames[LIdx].Start;
    LNameRef.Len := ANames[LIdx].Len;
    LNameRef.Name := APre.FDefineNames.Intern(
      PChar(Pointer(AExpr)) + ANames[LIdx].Start, LNameRef.Len);
    LNameRef.Active := AActive;
    APre.FIfNameRefs.Add(LNameRef);
  end;
end;

procedure TPasPreprocessor.RecordUnevaluatedIf(const AExpr: string; AFileId,
  AExprStart: Integer; AActive: Boolean; const AToken: TPasToken);
var
  LDefined, LNames: TArray<TPasCondSpan>;
  LRow: string;
begin
  // dcc reads an expression it takes no branch on, in a skipped region and
  // after a taken branch, and reports its E2029 / E2012 (1.3.2).
  CheckCondText(AExpr, LDefined, LNames, LRow);
  if LRow <> '' then
    DirError(AFileId, AToken, LRow);
  RecordIfRefs(Self, AExpr, AFileId, AExprStart, AActive, LDefined, LNames);
end;

// The `$IF`/`$ELSEIF` expression: parsed by the REAL parser and evaluated by
// PasTree.CondEval (tri-state; see its unit comment for grammar ownership,
// Kleene and/or, and the dcc-probed divergence on genuinely undeclared
// names). Trailing junk after a complete expression is tolerated by
// construction - the parser consumes one expression and ignores the rest,
// which is dcc's own behavior (System.ObjAuto.pas ships
// '$IF SizeOf(Extended) >= 10)' with a stray closing paren).
function TPasPreprocessor.EvalIfExpression(const AExpr: string;
  AFileId, AExprStart: Integer; AActive: Boolean;
  const AToken: TPasToken): Boolean;
var
  LCtx: TPasCondContext;
  LValue: TPasCondValue;
  LBad, LSeen: Boolean;
  LName: string;
  LSym: TPasUnresolvedSymbol;
  LIdx: Integer;
  LAsk: TPasDeclaredAsk;
begin
  LCtx := Default(TPasCondContext);
  LCtx.Defines := FDefines;
  LCtx.OnDeclared := FOnDeclared;
  LCtx.DirPos.FileName := FFileNames[AFileId];
  LCtx.DirPos.Offset := AToken.Start;
  LCtx.OnSymbol := FOnSymbol;
  LCtx.CompilerVersion := FCompilerVersion;
  LCtx.Target := FTarget;
  LCtx.ZeroBasedStrings := FOpt.ZeroBasedStrings;
  LValue := EvalCondText(AExpr, LCtx, LBad);
  // Every Defined(X) the expression MENTIONS (a tree walk in CondEval, not
  // the evaluation - `Defined(A) and Defined(B)` short-circuits past B when A
  // is off, and B is still a reference), and every other name it mentions.
  RecordIfRefs(Self, AExpr, AFileId, AExprStart, AActive, LCtx.DefinedSpans,
    LCtx.NameSpans);
  // Unanswered Declared() names and symbol questions feed the second pass
  // (RunDeclaredPass) - but only when they could still CHANGE anything: a
  // verdict settled by a clean side alone (`False and Declared(X)`) is final
  // no matter what X turns out to be, so recording X would only buy a wasted
  // re-parse. A FAILED expression still records, the old evaluator's
  // deliberate behavior - a half-parsed expression that mentioned a name is
  // still a case worth a second look.
  if LBad or LValue.Guessed then
  begin
    for LName in LCtx.UnknownDeclared do
    begin
      // Case-insensitively, like UnresolvedSymbols below: `Declared(Foo)`
      // and `Declared(foo)` are one name (audit B2-11).
      LSeen := False;
      for LIdx := 0 to FUnresolvedDeclared.Count - 1 do
        if SameText(FUnresolvedDeclared[LIdx], LName) then
        begin
          LSeen := True;
          Break;
        end;
      if not LSeen then
        FUnresolvedDeclared.Add(LName);
      LAsk.Name := LName;
      LAsk.FileId := AFileId;
      LAsk.Offset := AToken.Start;
      FDeclaredAsks.Add(LAsk);
    end;
    for LSym in LCtx.UnknownSymbols do
    begin
      LSeen := False;
      for LIdx := 0 to FUnresolvedSymbols.Count - 1 do
        if (FUnresolvedSymbols[LIdx].Query = LSym.Query) and
           SameText(FUnresolvedSymbols[LIdx].Name, LSym.Name) then
        begin
          LSeen := True;
          Break;
        end;
      if not LSeen then
        FUnresolvedSymbols.Add(LSym);
    end;
  end;
  if LCtx.ErrorRow <> '' then
    DirError(AFileId, AToken, LCtx.ErrorRow);
  if LBad then
  begin
    Diag(ppBadIfExpression, AFileId, AToken.Start, AToken.Len, AExpr);
    Exit(False);
  end;
  // Flagged only when a guess actually REACHED the verdict, not whenever an
  // unknown name was merely touched: `Defined(FPC) and (FPC_FULLVERSION <
  // 30301)` decides False on the left side alone, exactly as dcc's
  // short-circuit does, and a second pass could not change it.
  if LValue.Guessed then
    DiagUn(ppIfNeedsSemantics, AFileId, AToken.Start, AToken.Len, AExpr,
      LCtx.UnknownSymbols);
  Result := CondAsBool(LValue);
end;

initialization
  // One shared, immutable comparer for every defines dictionary; interface-
  // refcounted, so no finalization pair is needed.
  GDefinesComparer := TDefinesNameComparer.Create;

end.
