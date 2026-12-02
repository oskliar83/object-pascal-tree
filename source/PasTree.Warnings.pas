unit PasTree.Warnings;

{
  PasTree - dcc's hints and warnings: the identifier table, the settings
  record and the verdict (spec 1.3.6).

  ONE table: message number <-> `$WARN` identifier <-> `DCC_` project
  property <-> the compiler's default state. A later stage that implements a
  message adds nothing here unless dcc grows an identifier; it asks
  PasMessageVerdict (through TPasPreprocessed.MessageAt or the project's
  ReportsAt / EmitWarnAt) and never re-implements the gate.

  The model, probed on dcc 37.0: one state for all hints (on / off), one for
  all warnings (on / off / error), one per warning identifier (on / off /
  error). A warning is reported when neither its identifier's state nor the
  warnings state is off, and as an ERROR when either is `error` - its code
  then reads E1000 for W1000. A hint answers to the hints state, and to its
  identifier's when it has one (H1054, MESSAGE_DIRECTIVE): off silences it,
  `error` leaves it a hint.

  This unit sits below the preprocessor (which journals the directives) and
  depends on nothing of PasTree's.
}

interface

type
  // What a diagnostic IS for a host. A warning raised by `{$WARN X ERROR}`,
  // `{$WARNINGS ERROR}` or `DCC_X=error` is svError.
  TPasSeverity = (svError, svWarning, svHint);

  TPasWarnState = (wsOff, wsOn, wsError);

  // The host's choice of what to report at all - both off by default, and
  // with both off nothing below costs or changes anything.
  TPasReportOption = (roHints, roWarnings);
  TPasReportOptions = set of TPasReportOption;

const
  // The routine-end rows reported of one body that ends at or past its
  // unit's first error (TPasSemaProject.DccErrorCut).
  PAS_ROWS_PAST_ERROR = 10;

type

  TPasWarnIdInfo = record
    Number: Integer;      // 1000 for W1000
    Name: string;         // the `{$WARN}` identifier, upper case
    Prop: string;         // the .dproj property, '' when the DCC task has none
    DefaultOn: Boolean;   // dcc's state with no switch given
    // The default MSBuild's DCC task holds for the property: it passes a
    // switch only for a value that differs from it. DefaultOn everywhere
    // but COMBINING_SIGNED_UNSIGNED64, which the compiler has on and the
    // task's table off - so its `true` passes -W+ID and its `false` nothing.
    PropDefaultOn: Boolean;
  end;

const
  PAS_WARN_ID_COUNT = 88;

  { dcc 37.0's identifier table, in the compiler's own order: W1000..W1079
    by number, then the XML documentation warnings W1201..W1208 - so an
    identifier's index is its number less 1000 (less 1121 for the XML run),
    see PasWarnIdOfNumber. Every name is accepted by `$WARN name ON`
    (dcc64 37.0, local/warnings/probe-infra PIds). Prop and DefaultOn are
    the DCC task's (Borland.Build.Tasks.Delphi, CodeGear.Delphi.Targets):
    the task has no property for eleven of them, and reads
    CVT_WIDENING_STRING_LOST from a property spelled without the CVT_.
    DefaultOn is the compiler's own state, probed message by message where
    the message can be produced (spec appendix C; local/warnings/ids.tsv) -
    an identifier whose message could not be produced is taken as on. }
  PAS_WARN_IDS: array[0..PAS_WARN_ID_COUNT - 1] of TPasWarnIdInfo = (
    (Number: 1000; Name: 'SYMBOL_DEPRECATED';
      Prop: 'DCC_SYMBOL_DEPRECATED'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1001; Name: 'SYMBOL_LIBRARY';
      Prop: 'DCC_SYMBOL_LIBRARY'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1002; Name: 'SYMBOL_PLATFORM';
      Prop: 'DCC_SYMBOL_PLATFORM'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1003; Name: 'SYMBOL_EXPERIMENTAL';
      Prop: 'DCC_SYMBOL_EXPERIMENTAL'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1004; Name: 'UNIT_LIBRARY';
      Prop: 'DCC_UNIT_LIBRARY'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1005; Name: 'UNIT_PLATFORM';
      Prop: 'DCC_UNIT_PLATFORM'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1006; Name: 'UNIT_DEPRECATED';
      Prop: 'DCC_UNIT_DEPRECATED'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1007; Name: 'UNIT_EXPERIMENTAL';
      Prop: 'DCC_UNIT_EXPERIMENTAL'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1008; Name: 'HRESULT_COMPAT';
      Prop: 'DCC_HRESULT_COMPAT'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1009; Name: 'HIDING_MEMBER';
      Prop: 'DCC_HIDING_MEMBER'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1010; Name: 'HIDDEN_VIRTUAL';
      Prop: 'DCC_HIDDEN_VIRTUAL'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1011; Name: 'GARBAGE';
      Prop: 'DCC_GARBAGE'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1012; Name: 'BOUNDS_ERROR';
      Prop: 'DCC_BOUNDS_ERROR'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1013; Name: 'ZERO_NIL_COMPAT';
      Prop: 'DCC_ZERO_NIL_COMPAT'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1014; Name: 'STRING_CONST_TRUNCED';
      Prop: 'DCC_STRING_CONST_TRUNCED'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1015; Name: 'FOR_LOOP_VAR_VARPAR';
      Prop: 'DCC_FOR_LOOP_VAR_VARPAR'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1016; Name: 'TYPED_CONST_VARPAR';
      Prop: 'DCC_TYPED_CONST_VARPAR'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1017; Name: 'ASG_TO_TYPED_CONST';
      Prop: 'DCC_ASG_TO_TYPED_CONST'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1018; Name: 'CASE_LABEL_RANGE';
      Prop: 'DCC_CASE_LABEL_RANGE'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1019; Name: 'FOR_VARIABLE';
      Prop: 'DCC_FOR_VARIABLE'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1020; Name: 'CONSTRUCTING_ABSTRACT';
      Prop: 'DCC_CONSTRUCTING_ABSTRACT'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1021; Name: 'COMPARISON_FALSE';
      Prop: 'DCC_COMPARISON_FALSE'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1022; Name: 'COMPARISON_TRUE';
      Prop: 'DCC_COMPARISON_TRUE'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1023; Name: 'COMPARING_SIGNED_UNSIGNED';
      Prop: 'DCC_COMPARING_SIGNED_UNSIGNED'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1024; Name: 'COMBINING_SIGNED_UNSIGNED';
      Prop: 'DCC_COMBINING_SIGNED_UNSIGNED'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1025; Name: 'UNSUPPORTED_CONSTRUCT';
      Prop: 'DCC_UNSUPPORTED_CONSTRUCT'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1026; Name: 'FILE_OPEN';
      Prop: 'DCC_FILE_OPEN'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1027; Name: 'FILE_OPEN_UNITSRC';
      Prop: 'DCC_FILE_OPEN_UNITSRC'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1028; Name: 'BAD_GLOBAL_SYMBOL';
      Prop: 'DCC_BAD_GLOBAL_SYMBOL'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1029; Name: 'DUPLICATE_CTOR_DTOR';
      Prop: 'DCC_DUPLICATE_CTOR_DTOR'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1030; Name: 'INVALID_DIRECTIVE';
      Prop: 'DCC_INVALID_DIRECTIVE'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1031; Name: 'PACKAGE_NO_LINK';
      Prop: 'DCC_PACKAGE_NO_LINK'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1032; Name: 'PACKAGED_THREADVAR';
      Prop: 'DCC_PACKAGED_THREADVAR'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1033; Name: 'IMPLICIT_IMPORT';
      Prop: 'DCC_IMPLICIT_IMPORT'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1034; Name: 'HPPEMIT_IGNORED';
      Prop: 'DCC_HPPEMIT_IGNORED'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1035; Name: 'NO_RETVAL';
      Prop: 'DCC_NO_RETVAL'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1036; Name: 'USE_BEFORE_DEF';
      Prop: 'DCC_USE_BEFORE_DEF'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1037; Name: 'FOR_LOOP_VAR_UNDEF';
      Prop: 'DCC_FOR_LOOP_VAR_UNDEF'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1038; Name: 'UNIT_NAME_MISMATCH';
      Prop: 'DCC_UNIT_NAME_MISMATCH'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1039; Name: 'NO_CFG_FILE_FOUND';
      Prop: 'DCC_NO_CFG_FILE_FOUND'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1040; Name: 'IMPLICIT_VARIANTS';
      Prop: 'DCC_IMPLICIT_VARIANTS'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1041; Name: 'UNICODE_TO_LOCALE';
      Prop: 'DCC_UNICODE_TO_LOCALE'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1042; Name: 'LOCALE_TO_UNICODE';
      Prop: 'DCC_LOCALE_TO_UNICODE'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1043; Name: 'IMAGEBASE_MULTIPLE';
      Prop: 'DCC_IMAGEBASE_MULTIPLE'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1044; Name: 'SUSPICIOUS_TYPECAST';
      Prop: 'DCC_SUSPICIOUS_TYPECAST'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1045; Name: 'PRIVATE_PROPACCESSOR';
      Prop: 'DCC_PRIVATE_PROPACCESSOR'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1046; Name: 'UNSAFE_TYPE';
      Prop: 'DCC_UNSAFE_TYPE'; DefaultOn: False; PropDefaultOn: False),
    (Number: 1047; Name: 'UNSAFE_CODE';
      Prop: 'DCC_UNSAFE_CODE'; DefaultOn: False; PropDefaultOn: False),
    (Number: 1048; Name: 'UNSAFE_CAST';
      Prop: 'DCC_UNSAFE_CAST'; DefaultOn: False; PropDefaultOn: False),
    (Number: 1049; Name: 'OPTION_TRUNCATED';
      Prop: 'DCC_OPTION_TRUNCATED'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1050; Name: 'WIDECHAR_REDUCED';
      Prop: 'DCC_WIDECHAR_REDUCED'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1051; Name: 'DUPLICATES_IGNORED';
      Prop: 'DCC_DUPLICATES_IGNORED'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1052; Name: 'UNIT_INIT_SEQ';
      Prop: 'DCC_UNIT_INIT_SEQ'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1053; Name: 'LOCAL_PINVOKE';
      Prop: 'DCC_LOCAL_PINVOKE'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1054; Name: 'MESSAGE_DIRECTIVE';
      Prop: 'DCC_MESSAGE_DIRECTIVE'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1055; Name: 'TYPEINFO_IMPLICITLY_ADDED';
      Prop: 'DCC_TYPEINFO_IMPLICITLY_ADDED'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1056; Name: 'RLINK_WARNING';
      Prop: ''; DefaultOn: True; PropDefaultOn: True),
    (Number: 1057; Name: 'IMPLICIT_STRING_CAST';
      Prop: 'DCC_IMPLICIT_STRING_CAST'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1058; Name: 'IMPLICIT_STRING_CAST_LOSS';
      Prop: 'DCC_IMPLICIT_STRING_CAST_LOSS'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1059; Name: 'EXPLICIT_STRING_CAST';
      Prop: 'DCC_EXPLICIT_STRING_CAST'; DefaultOn: False; PropDefaultOn: False),
    (Number: 1060; Name: 'EXPLICIT_STRING_CAST_LOSS';
      Prop: 'DCC_EXPLICIT_STRING_CAST_LOSS'; DefaultOn: False; PropDefaultOn: False),
    (Number: 1061; Name: 'CVT_WCHAR_TO_ACHAR';
      Prop: 'DCC_CVT_WCHAR_TO_ACHAR'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1062; Name: 'CVT_NARROWING_STRING_LOST';
      Prop: 'DCC_CVT_NARROWING_STRING_LOST'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1063; Name: 'CVT_ACHAR_TO_WCHAR';
      Prop: 'DCC_CVT_ACHAR_TO_WCHAR'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1064; Name: 'CVT_WIDENING_STRING_LOST';
      Prop: 'DCC_WIDENING_STRING_LOST'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1065; Name: 'NON_PORTABLE_TYPECAST';
      Prop: ''; DefaultOn: True; PropDefaultOn: True),
    (Number: 1066; Name: 'LOST_EXTENDED_PRECISION';
      Prop: ''; DefaultOn: False; PropDefaultOn: False),
    (Number: 1067; Name: 'LNKDFM_NOTFOUND';
      Prop: ''; DefaultOn: True; PropDefaultOn: True),
    (Number: 1068; Name: 'IMMUTABLE_STRINGS';
      Prop: 'DCC_IMMUTABLE_STRINGS'; DefaultOn: False; PropDefaultOn: False),
    (Number: 1069; Name: 'MOBILE_DELPHI';
      Prop: ''; DefaultOn: True; PropDefaultOn: True),
    (Number: 1070; Name: 'UNSAFE_VOID_POINTER';
      Prop: ''; DefaultOn: False; PropDefaultOn: False),
    (Number: 1071; Name: 'IMPLICIT_INTEGER_CAST_LOSS';
      Prop: 'DCC_IMPLICIT_INTEGER_CAST_LOSS'; DefaultOn: False; PropDefaultOn: False),
    (Number: 1072; Name: 'IMPLICIT_CONVERSION_LOSS';
      Prop: 'DCC_IMPLICIT_CONVERSION_LOSS'; DefaultOn: False; PropDefaultOn: False),
    (Number: 1073; Name: 'COMBINING_SIGNED_UNSIGNED64';
      Prop: 'DCC_COMBINING_SIGNED_UNSIGNED64'; DefaultOn: True; PropDefaultOn: False),
    (Number: 1074; Name: 'UNKNOWN_CUSTOM_ATTRIBUTE';
      Prop: 'DCC_UNKNOWN_CUSTOM_ATTRIBUTE'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1075; Name: 'OVERLOADING_ARRAY_PROPERTY';
      Prop: ''; DefaultOn: True; PropDefaultOn: True),
    (Number: 1076; Name: 'POINTER_CAST_NARROWER';
      Prop: ''; DefaultOn: False; PropDefaultOn: False),
    (Number: 1077; Name: 'POINTER_CAST_MIGRATION';
      Prop: ''; DefaultOn: False; PropDefaultOn: False),
    (Number: 1078; Name: 'POPOPT_WITH_NO_MATCHING';
      Prop: ''; DefaultOn: True; PropDefaultOn: True),
    (Number: 1079; Name: 'MISSING_POPOPT';
      Prop: ''; DefaultOn: True; PropDefaultOn: True),
    (Number: 1201; Name: 'XML_WHITESPACE_NOT_ALLOWED';
      Prop: 'DCC_XML_WHITESPACE_NOT_ALLOWED'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1202; Name: 'XML_UNKNOWN_ENTITY';
      Prop: 'DCC_XML_UNKNOWN_ENTITY'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1203; Name: 'XML_INVALID_NAME_START';
      Prop: 'DCC_XML_INVALID_NAME_START'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1204; Name: 'XML_INVALID_NAME';
      Prop: 'DCC_XML_INVALID_NAME'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1205; Name: 'XML_EXPECTED_CHARACTER';
      Prop: 'DCC_XML_EXPECTED_CHARACTER'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1206; Name: 'XML_CREF_NO_RESOLVE';
      Prop: 'DCC_XML_CREF_NO_RESOLVE'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1207; Name: 'XML_NO_PARM';
      Prop: 'DCC_XML_NO_PARM'; DefaultOn: True; PropDefaultOn: True),
    (Number: 1208; Name: 'XML_NO_MATCHING_PARM';
      Prop: 'DCC_XML_NO_MATCHING_PARM'; DefaultOn: True; PropDefaultOn: True));

  PAS_WARN_ID_MESSAGE_DIRECTIVE = 54;      // W1054 / H1054, `{$MESSAGE}`
  PAS_WARN_ID_UNSUPPORTED_CONSTRUCT = 25;  // W1025

type
  { The hints / warnings state at one position. Ids packs one TPasWarnState
    per identifier in two bits (Id / SetId): the record rides in every option
    snapshot the preprocessor keeps, so it is 24 bytes, not 90. Compared
    with PasSameWarnSettings. }
  TPasWarnSettings = record
  private
    FIds: array[0..(PAS_WARN_ID_COUNT + 3) div 4 - 1] of Byte;
  public
    Hints: Boolean;
    Warnings: TPasWarnState;
    // Inline expansion, which H2443 / H2445 are said under (spec 6.4.1):
    // InlineOff - the project's `--inline:off` (DCC_Inlining), which no
    // directive lifts; NoInline - the source's `{$INLINE OFF}`.
    InlineOff: Boolean;
    NoInline: Boolean;
    // C++ output asked for on the command line (`-JPHNE`, any `-J` form
    // but the package one `-JL`; MSBuild's DCC_CBuilderOutput): what makes
    // the compilers other than dcc64 say W1029 (spec 11.3.1).
    CppOutput: Boolean;
    function Id(AIndex: Integer): TPasWarnState; inline;
    procedure SetId(AIndex: Integer; AState: TPasWarnState);
  end;
  PPasWarnSettings = ^TPasWarnSettings;

{ dcc's state with no switch at all: hints on, warnings on, every identifier
  at its DefaultOn. }
function PasWarnDefaults: TPasWarnSettings;

function PasSameWarnSettings(const A, B: TPasWarnSettings): Boolean;

{ The identifier's index in PAS_WARN_IDS, -1 when there is none: by message
  number (1000), by `$WARN` name (any case; a slice, so a directive builds
  no string), by .dproj property name (any case). }
function PasWarnIdOfNumber(ANumber: Integer): Integer; inline;
function PasWarnIdOfName(AText: PChar; ALen: Integer): Integer; overload;
function PasWarnIdOfName(const AName: string): Integer; overload;
function PasWarnIdOfProp(const AProp: string): Integer;

{ One command-line switch as dcc reads it (spec 1.3.6): `-H+` `-H-`, `-W+`
  `-W-` `-W^`, `-W+ID` `-W-ID` `-W^ID`, the leading `-` required, letter and
  identifier in any case. False - and nothing changed - for anything else,
  an unknown identifier included (dcc's F1030). }
function PasApplyWarnSwitch(var ASettings: TPasWarnSettings;
  const AArg: string): Boolean;
{ True when AArg has the shape PasApplyWarnSwitch reads - `-W` or `-H` and
  one of + - ^ - whether or not its identifier is known. }
function PasIsWarnSwitch(const AArg: string): Boolean;
{ W1066: the real literal AText, as written, is a value a Double does not
  hold where the compiler held an Extended - see the implementation. }
function PasRealLiteralLosesExtended(const AText: string): Boolean;

{ The switches MSBuild's DCC task passes for a project's properties, in its
  order: AHints / AWarnings are DCC_Hints / DCC_Warnings, AIdValues[I] the
  value of PAS_WARN_IDS[I].Prop ('' when absent; shorter than the table is
  fine). `false` is `-H-` / `-W-`, `error` `-W^` / `-W^ID`; for an
  identifier the task passes only what differs from its own default
  (PropDefaultOn) - `false` is `-W-ID` for one on by default, `true`
  `-W+ID` for one off by default.
  Any other value passes nothing (the build fails on it before dcc runs). }
function PasWarnSwitchesOfProps(const AHints, AWarnings: string;
  const AIdValues: array of string): TArray<string>;

{ 'W1000' -> 'W', 1000. False for a code that is not a letter and digits
  (PPIF, WLEX, ''). }
function PasSplitDiagCode(const ACode: string; out AKind: Char;
  out ANumber: Integer): Boolean;

{ THE GATE. Is message AKind + ANumber ('W', 1000; 'H', 2164) reported under
  ASettings, and as what? AKind 'W': a warning - reported unless the
  warnings state or its identifier's is off, svError when either is `error`.
  AKind 'H': a hint - reported when hints are on and its identifier, if it
  has one, is not off; always svHint. Any other letter is an error and
  always reported. }
function PasMessageVerdict(const ASettings: TPasWarnSettings; AKind: Char;
  ANumber: Integer; out ASeverity: TPasSeverity): Boolean;

{ The severity a code's letter says with no settings applied: 'W' svWarning,
  'H' svHint, anything else svError. }
function PasSeverityOfCode(const ACode: string): TPasSeverity;

{ A warning's code or code-prefixed message as dcc prints it once raised to
  an error: the leading 'W' becomes 'E' ('W1000 Symbol...' -> 'E1000
  Symbol...'). Anything not starting with 'W' is returned as it is. }
function PasPromoted(const AText: string): string;

{ The string and character conversion warnings (W1057 - W1060, W1044, spec
  7.3.2, 4.7): the rule set over what a value and a target ARE, with no
  model behind it - the project classifies its types (TPasStrCls) and names
  them, this decides which conversions dcc reports. Every row is a dcc64 /
  dcc32 37.0 probe (local/warnings/probe-b3 matrices). }
type
  // pskAnsi: a long 1-byte string - AnsiString, `type AnsiString(N)`,
  // UTF8String, RawByteString, a distinct `type AnsiString`. pskShort:
  // ShortString and `string[N]`. The two array kinds are STATIC arrays of
  // the character.
  TPasStrKind = (pskNone, pskUni, pskWide, pskAnsi, pskShort, pskChar,
    pskAnsiChar, pskPChar, pskPAnsiChar, pskCharArr, pskAnsiCharArr,
    pskVariant);

  TPasStrCls = record
    Kind: TPasStrKind;
    // pskAnsi: the code page the type declares; 0 the compiler's own
    // (AnsiString), CPasRawCodePage RawByteString's.
    CodePage: Word;
    // pskShort: the capacity; pskAnsiChar: 1; the two array kinds: the
    // number of elements, 0 where it is not read.
    MaxLen: Integer;
  end;

  // The name a row prints: the source's / the target's own, or a fixed one.
  TPasStrName = (psnSrc, psnDst, psnString, psnWideString, psnShortString,
    psnAnsiString);

  // One reported conversion: Loss says W1058 (W1060 for a cast), else W1057
  // (W1059).
  TPasStrStep = record
    Loss: Boolean;
    From, Into: TPasStrName;
  end;

  TPasStrSteps = record
    Count: Integer;
    Items: array[0..1] of TPasStrStep;
  end;

  // `L + R` or a comparison of two text operands: each operand's rows (a
  // step's psnSrc is that operand), the value's class and name - psnSrc the
  // left operand's own name, psnDst the right's. Value.Kind = pskNone: no
  // verdict.
  TPasStrOp = record
    Left, Right: TPasStrSteps;
    Value: TPasStrCls;
    ValueName: TPasStrName;
    // The right operand's FIRST step is reported before the left operand's:
    // a Char array narrowed to an AnsiString on the right of a 1-byte string.
    RightFirst: Boolean;
  end;

const
  CPasRawCodePage = $FFFF;
  CPasUtf8CodePage = 65001;
  PAS_STR_WIDE = [pskUni, pskWide, pskChar, pskPChar];
  PAS_STR_ANSI = [pskAnsi, pskShort, pskAnsiChar, pskPAnsiChar];

function PasStrCls(AKind: TPasStrKind; ACodePage: Word = 0;
  AMaxLen: Integer = 0): TPasStrCls;

{ A value of ASrc where ADst is expected - an assignment, a value or const
  argument, a result, an initializer: the conversions dcc reports, in its
  order. ADefCP is the compiler's code page, what the 0 of AnsiString means. }
function PasStrConvSteps(const ASrc, ADst: TPasStrCls;
  ADefCP: Cardinal): TPasStrSteps;

{ The cast ADst(ASrc): what W1059 / W1060 report (psnDst is the type of the
  cast as written). }
function PasStrCastSteps(const ASrc, ADst: TPasStrCls): TPasStrSteps;

{ `AL + AR` (AConcat) or a comparison: the common type of 4.7 and the
  conversions of the operands. A static array of characters is an operand of
  its own (4.7, the array rows): one of AnsiChar is a short string of its
  length - a pointer beside a Char or a Variant - one of Char a string
  beside a Unicode one and narrowed to an AnsiString beside a long 1-byte
  one; every pair dcc rejects (E2008, E2015) is no verdict. }
function PasStrOpSteps(const AL, AR: TPasStrCls; ADefCP: Cardinal;
  AConcat: Boolean): TPasStrOp;

{ Does the code page hold every character of AText (W1061 / W1062)?
  ASingle: as ONE byte each (an AnsiChar). A best-fit substitute is a loss;
  UTF-8 holds everything but a lone surrogate. An unknown code page holds
  (no verdict). }
function PasCodePageHolds(ACodePage: Cardinal; const AText: string;
  ASingle: Boolean): Boolean;

{ The code page dcc assumes with no `--codepage`: the ANSI one of the
  system. }
function PasDefaultCodePage: Cardinal;

{ ABytes - one byte a character - read in the code page: the characters an
  AnsiChar / AnsiString constant stands for. }
function PasDecodeAnsi(ACodePage: Cardinal; const ABytes: string): string;

{ Do ABytes - one byte a character - read as text of the code page (W1063 /
  W1064)? Always in a single-byte code page; in a multi-byte one (UTF-8,
  932, 950) a lead byte with no trail byte of the page after it does not
  (`#$81` alone under 932, `#$81#$81` under 950), and dcc then keeps the
  constant a 1-byte one. }
function PasAnsiBytesValid(ACodePage: Cardinal; const ABytes: string): Boolean;

{ Is ACodePage a double-byte one (932, 936, 949, 950), where a lead byte and
  the byte after it are ONE character? UTF-8 and the single-byte pages are
  not. }
function PasLeadBytePage(ACodePage: Cardinal): Boolean;

{ AText in the code page, one byte a character: what a cast of a constant to
  a 1-byte type holds (`AnsiChar(#$0100)` under UTF-8 is the bytes C4 80).
  A code page this machine lacks gives the text as written. }
function PasEncodeAnsi(ACodePage: Cardinal; const AText: string): string;

{ Integers: the sign and range warnings (spec 2.2.1, 2.6.1, 4.2.1, 4.5) -
  W1012 / E1012, W1021 / W1022, W1023, W1024, W1073, W1071 / W1072. The rules
  over an operand read as TPasIntOpnd; the project only classifies its
  values. Each a dcc64 / dcc32 37.0 probe matrix (PasTree local/warnings/
  probe-b4).

  The HOST of an integer value is the first of ShortInt, Byte, SmallInt,
  Word, Integer, Cardinal, Int64 that holds its range - a builtin type its
  own, a subrange by its bounds (`0..127` a ShortInt, `0..128` a Byte,
  `0..300` a SmallInt) - and UInt64 is its own. Size and Uns are the host's;
  Lo .. Hi the values the type takes (a subrange's own bounds). Full64: the
  whole of UInt64, which Hi cannot hold. IsConst: a constant read by its
  value (a literal, a true constant naming one, an operator over them): its
  host is the ladder's for the value, and beside a variable it takes the
  variable's host when that holds it (PasIntBeside). }
type
  TPasIntOpnd = record
    Ok: Boolean;
    Size: Byte;
    Uns: Boolean;
    Full64: Boolean;
    IsConst: Boolean;
    Lo, Hi: Int64;
    Value: Int64;
  end;

  // What the operands of an operator do to each other: nothing, both
  // widened (W1023 under a comparison, W1024 under an operator), the signed
  // one read as unsigned beside a UInt64 (W1073).
  TPasIntMix = (pimNone, pimWiden, pimUnsigned64);
  // The operators by the rule they follow: a comparison; `+ - * div mod`;
  // `or` / `xor`; the rest (`and`, the shifts: never a row).
  TPasIntOpKind = (piokCompare, piokArith, piokOrXor, piokOther);
  TPasIntRel = (pirEQ, pirNE, pirLT, pirLE, pirGT, pirGE);
  // A value for a target it may not fit: W1071 (a host no larger than the
  // target's), W1072 (a larger one).
  TPasIntLoss = (pilNone, pilSign, pilNarrow);
  // A constant for a target (2.6.1): it fits, W1012, E1012.
  TPasIntBounds = (pibFits, pibWarn, pibError);

{ A builtin integer type of ASize bytes. }
function PasIntOpndType(ASize: Byte; AUns: Boolean): TPasIntOpnd;
{ A subrange ALo .. AHi: its host by the ladder. }
function PasIntOpndRange(ALo, AHi: Int64): TPasIntOpnd;
{ A constant read by its value: the ladder's host for it. }
function PasIntOpndConst(AValue: Int64): TPasIntOpnd;
{ The constant AK as it computes beside AOther (4.2.1): AOther's host when
  that holds the value, unless the value needs 64 bits (`U64 + 4294967296`
  is a signed 64-bit operand); else its own. Anything else is itself. }
function PasIntBeside(const AK, AOther: TPasIntOpnd): TPasIntOpnd;
{ Operands AL and AR - constants already through PasIntBeside - under an
  operator of kind AKind:
  - a comparison, `or`, `xor`: widened when one host is unsigned and the
    other operand can be negative in a host no larger (`Sh < B`, `Sm < W`,
    `I < C`; `Sm < B` and `I < W` are not: the signed host holds the other),
    never with a 64-bit operand;
  - `+ - * div mod`: widened when a 4-byte unsigned host meets an operand
    of 4 bytes or less that can be negative; pimUnsigned64 when a UInt64
    meets one that can be negative or a signed 64-bit host. }
function PasIntMix(AKind: TPasIntOpKind; const AL, AR: TPasIntOpnd): TPasIntMix;
{ Is `V ARel K` (AConstLeft: `K ARel V`) the same for every value of the
  variable operand AV (4.5)? AResult: what it always is. AV's values are
  its HOST's, not its subrange's - but a subrange with no negative value
  in a SmallInt or Integer host starts at 0 (`0..300`: 0 .. 32767; `0..9`
  stays -128 .. 127). Never for a 64-bit operand. }
function PasIntCompareDecided(ARel: TPasIntRel; const AV: TPasIntOpnd;
  AK: Int64; AConstLeft: Boolean; out AResult: Boolean): Boolean;
{ A value of ASrc going to a target of ADst (W1071 / W1072): none when the
  target's values hold the source's. }
function PasIntLoss(const ASrc, ADst: TPasIntOpnd): TPasIntLoss;
{ The constant AValue for the target ADst (2.6.1). A64: the constant's own
  type is 64-bit (its value needs it, or a cast / an intrinsic says so);
  ABig: a UInt64 above High(Int64), AValue its bits.
  - a 64-bit constant: E1012 for a target under 4 bytes, for a subrange of
    a 4-byte signed host inside Integer's bounds and for a UInt64 (a
    negative value), W1012 for the rest;
  - a 32-bit one: W1012 only for a Cardinal value in a signed target that
    holds it read as an Integer (`I := $FFFFFFFF`, `Sh := $FFFFFFFF`),
    E1012 otherwise. }
function PasIntBounds(AValue: Int64; A64, ABig: Boolean;
  const ADst: TPasIntOpnd): TPasIntBounds;
{ dcc's name for the value of an integer operator in W1071 / W1072. }
function PasIntOpName(ASize: Byte; AUns: Boolean): string;

implementation

uses
  Winapi.Windows, System.SysUtils;

function TPasWarnSettings.Id(AIndex: Integer): TPasWarnState;
begin
  Result := TPasWarnState((FIds[AIndex shr 2] shr ((AIndex and 3) * 2)) and 3);
end;

procedure TPasWarnSettings.SetId(AIndex: Integer; AState: TPasWarnState);
var
  LShift: Integer;
begin
  LShift := (AIndex and 3) * 2;
  FIds[AIndex shr 2] := Byte((FIds[AIndex shr 2] and not (3 shl LShift)) or
    (Ord(AState) shl LShift));
end;

function PasWarnDefaults: TPasWarnSettings;
var
  LIdx: Integer;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Hints := True;
  Result.Warnings := wsOn;
  for LIdx := 0 to PAS_WARN_ID_COUNT - 1 do
    if PAS_WARN_IDS[LIdx].DefaultOn then
      Result.SetId(LIdx, wsOn);
end;

function PasSameWarnSettings(const A, B: TPasWarnSettings): Boolean;
begin
  Result := (A.Hints = B.Hints) and (A.Warnings = B.Warnings) and
    (A.InlineOff = B.InlineOff) and (A.NoInline = B.NoInline) and
    (A.CppOutput = B.CppOutput) and
    CompareMem(@A.FIds, @B.FIds, SizeOf(A.FIds));
end;

function PasWarnIdOfNumber(ANumber: Integer): Integer;
begin
  if (ANumber >= 1000) and (ANumber <= 1079) then
    Result := ANumber - 1000
  else if (ANumber >= 1201) and (ANumber <= 1208) then
    Result := ANumber - 1121
  else
    Result := -1;
end;

function PasWarnIdOfName(AText: PChar; ALen: Integer): Integer;
var
  LIdx, LCh: Integer;
  LName: PChar;
  LSame: Boolean;
begin
  for LIdx := 0 to PAS_WARN_ID_COUNT - 1 do
    if Length(PAS_WARN_IDS[LIdx].Name) = ALen then
    begin
      LName := PChar(Pointer(PAS_WARN_IDS[LIdx].Name));
      LSame := True;
      for LCh := 0 to ALen - 1 do
        // The table is upper case and ASCII; so is the fold.
        if (AText[LCh] <> LName[LCh]) and
           not ((AText[LCh] >= 'a') and (AText[LCh] <= 'z') and
                (Chr(Ord(AText[LCh]) - 32) = LName[LCh])) then
        begin
          LSame := False;
          Break;
        end;
      if LSame then
        Exit(LIdx);
    end;
  Result := -1;
end;

function PasWarnIdOfName(const AName: string): Integer;
begin
  Result := PasWarnIdOfName(PChar(Pointer(AName)), Length(AName));
end;

function PasWarnIdOfProp(const AProp: string): Integer;
var
  LIdx: Integer;
begin
  if AProp <> '' then
    for LIdx := 0 to PAS_WARN_ID_COUNT - 1 do
      if SameText(PAS_WARN_IDS[LIdx].Prop, AProp) then
        Exit(LIdx);
  Result := -1;
end;

{ W1066 (spec 2.3.1, C.2.67): does the real literal AText lose precision where
  Extended is Double? The compiler holds the literal's value rounded to an
  Extended's 64-bit mantissa and warns when a Double does not hold that value
  exactly - but for a literal it can hold as an exact decimal: one written
  with no exponent, at most four digits after the point and a value within
  Currency's range (`0.1`, `1.2345`, `922337203685477.5807` are silent,
  `1.0E-1`, `1.23456` and `922337203685477.5808` warn). 906 literals against
  dcc64 37.0, no difference (local/gd/p66). }
function PasRealLiteralLosesExtended(const AText: string): Boolean;
type
  TBig = TArray<Cardinal>;   // least significant limb first, no zero limb on top

  function IsZero(const A: TBig): Boolean;
  begin
    Result := Length(A) = 0;
  end;

  procedure Trim(var A: TBig);
  var
    LLen: Integer;
  begin
    LLen := Length(A);
    while (LLen > 0) and (A[LLen - 1] = 0) do
      Dec(LLen);
    SetLength(A, LLen);
  end;

  procedure MulAdd(var A: TBig; AMul, AAdd: Cardinal);
  var
    LIdx: Integer;
    LAcc: UInt64;
  begin
    LAcc := AAdd;
    for LIdx := 0 to High(A) do
    begin
      LAcc := UInt64(A[LIdx]) * AMul + LAcc;
      A[LIdx] := Cardinal(LAcc and $FFFFFFFF);
      LAcc := LAcc shr 32;
    end;
    if LAcc <> 0 then
      A := A + [Cardinal(LAcc)];
  end;

  function BitLen(const A: TBig): Integer;
  var
    LTop: Cardinal;
  begin
    Result := 0;
    if Length(A) = 0 then
      Exit;
    Result := (Length(A) - 1) * 32;
    LTop := A[High(A)];
    while LTop <> 0 do
    begin
      Inc(Result);
      LTop := LTop shr 1;
    end;
  end;

  procedure ShiftLeft(var A: TBig; ACount: Integer);
  var
    LLimbs, LBits, LIdx, LOld: Integer;
    LRes: TBig;
    LVal: UInt64;
  begin
    if (ACount <= 0) or (Length(A) = 0) then
      Exit;
    LLimbs := ACount div 32;
    LBits := ACount mod 32;
    LOld := Length(A);
    SetLength(LRes, LOld + LLimbs + 1);
    for LIdx := 0 to LOld - 1 do
    begin
      LVal := UInt64(A[LIdx]) shl LBits;
      LRes[LIdx + LLimbs] := LRes[LIdx + LLimbs] or Cardinal(LVal and $FFFFFFFF);
      LRes[LIdx + LLimbs + 1] := Cardinal(LVal shr 32);
    end;
    A := LRes;
    Trim(A);
  end;

  function Compare(const A, B: TBig): Integer;
  var
    LIdx: Integer;
  begin
    if Length(A) <> Length(B) then
      Exit(Length(A) - Length(B));
    for LIdx := High(A) downto 0 do
      if A[LIdx] <> B[LIdx] then
      begin
        if A[LIdx] > B[LIdx] then
          Exit(1);
        Exit(-1);
      end;
    Result := 0;
  end;

  // A := A - B, for A >= B.
  procedure Subtract(var A: TBig; const B: TBig);
  var
    LIdx: Integer;
    LDiff, LBorrow: Int64;
  begin
    LBorrow := 0;
    for LIdx := 0 to High(A) do
    begin
      LDiff := Int64(A[LIdx]) - LBorrow;
      if LIdx <= High(B) then
        LDiff := LDiff - Int64(B[LIdx]);
      if LDiff < 0 then
      begin
        LDiff := LDiff + Int64($100000000);
        LBorrow := 1;
      end
      else
        LBorrow := 0;
      A[LIdx] := Cardinal(LDiff);
    end;
    Trim(A);
  end;

const
  CCurrencyMax = '9223372036854775807';
var
  LInt, LFrac, LDigits, LScaled: string;
  LIdx, LLen, LExp, LExpSign, LShift, LDrop, LBit: Integer;
  LHasExp, LRound, LSticky: Boolean;
  LNum, LDen: TBig;
  LMant: UInt64;
  LCh: Char;
begin
  Result := False;
  LInt := '';
  LFrac := '';
  LExp := 0;
  LExpSign := 1;
  LHasExp := False;
  LLen := Length(AText);
  LIdx := 1;
  while (LIdx <= LLen) and (CharInSet(AText[LIdx], ['0'..'9']) or
        (AText[LIdx] = '_')) do
  begin
    if AText[LIdx] <> '_' then
      LInt := LInt + AText[LIdx];
    Inc(LIdx);
  end;
  if (LIdx <= LLen) and (AText[LIdx] = '.') then
  begin
    Inc(LIdx);
    while (LIdx <= LLen) and (CharInSet(AText[LIdx], ['0'..'9']) or
          (AText[LIdx] = '_')) do
    begin
      if AText[LIdx] <> '_' then
        LFrac := LFrac + AText[LIdx];
      Inc(LIdx);
    end;
  end;
  if (LIdx <= LLen) and CharInSet(AText[LIdx], ['e', 'E']) then
  begin
    LHasExp := True;
    Inc(LIdx);
    if (LIdx <= LLen) and CharInSet(AText[LIdx], ['+', '-']) then
    begin
      if AText[LIdx] = '-' then
        LExpSign := -1;
      Inc(LIdx);
    end;
    while (LIdx <= LLen) and CharInSet(AText[LIdx], ['0'..'9']) do
    begin
      if LExp < 100000 then
        LExp := LExp * 10 + Ord(AText[LIdx]) - Ord('0');
      Inc(LIdx);
    end;
    LExp := LExp * LExpSign;
  end;
  // Not a real literal as the lexer reads one: no verdict.
  if LIdx <= LLen then
    Exit;
  // Held as an exact decimal: no exponent, four fraction digits at most, the
  // value times 10000 within Int64.
  if not LHasExp and (Length(LFrac) <= 4) then
  begin
    LScaled := LInt + LFrac + StringOfChar('0', 4 - Length(LFrac));
    LIdx := 1;
    while (LIdx < Length(LScaled)) and (LScaled[LIdx] = '0') do
      Inc(LIdx);
    LScaled := Copy(LScaled, LIdx, MaxInt);
    if (Length(LScaled) < Length(CCurrencyMax)) or
       ((Length(LScaled) = Length(CCurrencyMax)) and
        (LScaled <= CCurrencyMax)) then
      Exit;
  end;
  // The value is LDigits * 10^LExp.
  LDigits := LInt + LFrac;
  LExp := LExp - Length(LFrac);
  LIdx := 1;
  while (LIdx <= Length(LDigits)) and (LDigits[LIdx] = '0') do
    Inc(LIdx);
  LDigits := Copy(LDigits, LIdx, MaxInt);
  while (LDigits <> '') and (LDigits[Length(LDigits)] = '0') do
  begin
    SetLength(LDigits, Length(LDigits) - 1);
    Inc(LExp);
  end;
  if LDigits = '' then
    Exit;   // zero
  // Far outside a Double's range either way.
  if (Length(LDigits) - 1 + LExp > 400) or (Length(LDigits) - 1 + LExp < -400) then
    Exit(True);
  LNum := nil;
  for LCh in LDigits do
    MulAdd(LNum, 10, Ord(LCh) - Ord('0'));
  LDen := [1];
  if LExp >= 0 then
    for LIdx := 1 to LExp do
      MulAdd(LNum, 10, 0)
  else
    for LIdx := 1 to -LExp do
      MulAdd(LDen, 10, 0);
  // LNum / LDen as m * 2^LShift with m in [1, 2): 64 quotient bits, the next
  // one and whether anything is left - round to nearest, ties to even.
  LShift := BitLen(LNum) - BitLen(LDen);
  if LShift >= 0 then
    ShiftLeft(LDen, LShift)
  else
    ShiftLeft(LNum, -LShift);
  if Compare(LNum, LDen) < 0 then
  begin
    ShiftLeft(LNum, 1);
    Dec(LShift);
  end;
  LMant := 0;
  for LBit := 1 to 64 do
  begin
    LMant := LMant shl 1;
    if Compare(LNum, LDen) >= 0 then
    begin
      LMant := LMant or 1;
      Subtract(LNum, LDen);
    end;
    ShiftLeft(LNum, 1);
  end;
  LRound := Compare(LNum, LDen) >= 0;
  if LRound then
    Subtract(LNum, LDen);
  LSticky := not IsZero(LNum);
  if LRound and (LSticky or Odd(LMant)) then
  begin
    if LMant = High(UInt64) then
    begin
      LMant := UInt64(1) shl 63;
      Inc(LShift);
    end
    else
      Inc(LMant);
  end;
  // A Double keeps 53 of the 64 bits, fewer below its normal range.
  if LShift > 1023 then
    Exit(True);
  LDrop := 11;
  if LShift < -1022 then
    Inc(LDrop, -1022 - LShift);
  if LDrop >= 64 then
    Exit(True);
  Result := (LMant and ((UInt64(1) shl LDrop) - 1)) <> 0;
end;

function PasIsCppOutputSwitch(const AArg: string): Boolean; forward;

function PasIsWarnSwitch(const AArg: string): Boolean;
begin
  Result := ((Length(AArg) >= 3) and (AArg[1] = '-') and
    CharInSet(AArg[2], ['W', 'w', 'H', 'h']) and
    CharInSet(AArg[3], ['+', '-', '^'])) or
    AArg.StartsWith('--inline:', True) or PasIsCppOutputSwitch(AArg);
end;

// `-J`, `-JP..`, `-JH..`: object files or headers for C++. Not `-JL` (the
// package form, which changes nothing for a unit) and not `-JF:` (the object
// file format).
function PasIsCppOutputSwitch(const AArg: string): Boolean;
begin
  Result := (Length(AArg) >= 2) and (AArg[1] = '-') and
    CharInSet(AArg[2], ['J', 'j']) and
    ((Length(AArg) = 2) or CharInSet(AArg[3], ['P', 'p', 'H', 'h']));
end;

function PasApplyWarnSwitch(var ASettings: TPasWarnSettings;
  const AArg: string): Boolean;
var
  LState: TPasWarnState;
  LId: Integer;
begin
  Result := False;
  if not PasIsWarnSwitch(AArg) then
    Exit;
  // `--inline:off` (MSBuild's DCC_Inlining): no expansion, whatever a
  // source directive says; `on` and `auto` are the default.
  if AArg.StartsWith('--inline:', True) then
  begin
    ASettings.InlineOff := SameText(Copy(AArg, 10, MaxInt), 'off');
    Exit(True);
  end;
  if PasIsCppOutputSwitch(AArg) then
  begin
    ASettings.CppOutput := True;
    Exit(True);
  end;
  case AArg[3] of
    '+': LState := wsOn;
    '-': LState := wsOff;
  else
    LState := wsError;
  end;
  if CharInSet(AArg[2], ['H', 'h']) then
  begin
    // -H+ / -H-; there is no -H^ and no per-hint identifier.
    if (Length(AArg) > 3) or (LState = wsError) then
      Exit;
    ASettings.Hints := LState = wsOn;
    Exit(True);
  end;
  if Length(AArg) = 3 then
  begin
    ASettings.Warnings := LState;
    Exit(True);
  end;
  LId := PasWarnIdOfName(PChar(Pointer(AArg)) + 3, Length(AArg) - 3);
  if LId < 0 then
    Exit;
  ASettings.SetId(LId, LState);
  Result := True;
end;

function PasWarnSwitchesOfProps(const AHints, AWarnings: string;
  const AIdValues: array of string): TArray<string>;
var
  LIdx: Integer;
  LVal: string;
begin
  Result := nil;
  if SameText(Trim(AHints), 'false') then
    Result := Result + ['-H-'];
  LVal := Trim(AWarnings);
  if SameText(LVal, 'false') then
    Result := Result + ['-W-']
  else if SameText(LVal, 'error') then
    Result := Result + ['-W^'];
  for LIdx := 0 to High(AIdValues) do
  begin
    if LIdx >= PAS_WARN_ID_COUNT then
      Break;
    LVal := Trim(AIdValues[LIdx]);
    if LVal = '' then
      Continue;
    if SameText(LVal, 'false') then
    begin
      // Only where it differs from the task's default, like `true` below.
      if PAS_WARN_IDS[LIdx].PropDefaultOn then
        Result := Result + ['-W-' + PAS_WARN_IDS[LIdx].Name];
    end
    else if SameText(LVal, 'error') then
      Result := Result + ['-W^' + PAS_WARN_IDS[LIdx].Name]
    else if SameText(LVal, 'true') and not PAS_WARN_IDS[LIdx].PropDefaultOn then
      Result := Result + ['-W+' + PAS_WARN_IDS[LIdx].Name];
  end;
end;

function PasSplitDiagCode(const ACode: string; out AKind: Char;
  out ANumber: Integer): Boolean;
var
  LIdx: Integer;
begin
  AKind := #0;
  ANumber := 0;
  if Length(ACode) < 2 then
    Exit(False);
  AKind := UpCase(ACode[1]);
  if not CharInSet(AKind, ['A'..'Z']) then
    Exit(False);
  for LIdx := 2 to Length(ACode) do
  begin
    if not CharInSet(ACode[LIdx], ['0'..'9']) then
      Exit(False);
    ANumber := ANumber * 10 + Ord(ACode[LIdx]) - Ord('0');
  end;
  Result := True;
end;

function PasMessageVerdict(const ASettings: TPasWarnSettings; AKind: Char;
  ANumber: Integer; out ASeverity: TPasSeverity): Boolean;
var
  LId: Integer;
  LState: TPasWarnState;
begin
  LId := PasWarnIdOfNumber(ANumber);
  if LId >= 0 then
    LState := ASettings.Id(LId)
  else
    LState := wsOn;
  case AKind of
    'W', 'w':
      begin
        if (ASettings.Warnings = wsError) or (LState = wsError) then
          ASeverity := svError
        else
          ASeverity := svWarning;
        Result := (ASettings.Warnings <> wsOff) and (LState <> wsOff);
      end;
    'H', 'h':
      begin
        ASeverity := svHint;
        Result := ASettings.Hints and (LState <> wsOff);
      end;
  else
    ASeverity := svError;
    Result := True;
  end;
end;

function PasSeverityOfCode(const ACode: string): TPasSeverity;
begin
  if ACode = '' then
    Exit(svError);
  case ACode[1] of
    'W', 'w': Result := svWarning;
    'H', 'h': Result := svHint;
  else
    Result := svError;
  end;
end;

function PasPromoted(const AText: string): string;
begin
  Result := AText;
  if (Result <> '') and (Result[1] = 'W') then
    Result[1] := 'E';
end;

function PasStrCls(AKind: TPasStrKind; ACodePage: Word;
  AMaxLen: Integer): TPasStrCls;
begin
  Result.Kind := AKind;
  Result.CodePage := ACodePage;
  Result.MaxLen := AMaxLen;
end;

procedure AddStep(var ASteps: TPasStrSteps; ALoss: Boolean; AFrom,
  AInto: TPasStrName);
begin
  ASteps.Items[ASteps.Count].Loss := ALoss;
  ASteps.Items[ASteps.Count].From := AFrom;
  ASteps.Items[ASteps.Count].Into := AInto;
  Inc(ASteps.Count);
end;

// Do two long 1-byte strings hold different code pages? RawByteString
// meets every one.
function CodePagesDiffer(const A, B: TPasStrCls; ADefCP: Cardinal): Boolean;
var
  LA, LB: Cardinal;
begin
  if (A.CodePage = CPasRawCodePage) or (B.CodePage = CPasRawCodePage) then
    Exit(False);
  LA := A.CodePage;
  if LA = 0 then
    LA := ADefCP;
  LB := B.CodePage;
  if LB = 0 then
    LB := ADefCP;
  Result := LA <> LB;
end;

function PasStrConvSteps(const ASrc, ADst: TPasStrCls;
  ADefCP: Cardinal): TPasStrSteps;
var
  LLoss: Boolean;
begin
  Result.Count := 0;
  case ADst.Kind of
    pskUni:
      if ASrc.Kind in PAS_STR_ANSI + [pskAnsiCharArr] then
        AddStep(Result, False, psnSrc, psnString);
    pskWide:
      if ASrc.Kind in PAS_STR_ANSI + [pskAnsiCharArr] then
        AddStep(Result, False, psnSrc, psnWideString);
    pskAnsi:
      begin
        // UTF-8 holds every character: no loss, W1057.
        LLoss := ADst.CodePage <> CPasUtf8CodePage;
        if ASrc.Kind in PAS_STR_WIDE + [pskCharArr, pskVariant] then
          AddStep(Result, LLoss, psnSrc, psnDst)
        // Two code pages: through a UnicodeString, both legs reported.
        else if (ASrc.Kind = pskAnsi) and
                CodePagesDiffer(ASrc, ADst, ADefCP) then
        begin
          AddStep(Result, False, psnSrc, psnString);
          AddStep(Result, LLoss, psnString, psnDst);
        end;
      end;
    pskShort:
      case ASrc.Kind of
        pskUni, pskWide, pskVariant:
          AddStep(Result, True, psnSrc, psnShortString);
        // A Char goes through a string; a PChar is read in place, silent.
        pskChar:
          AddStep(Result, True, psnString, psnShortString);
      end;
  end;
end;

function PasStrCastSteps(const ASrc, ADst: TPasStrCls): TPasStrSteps;
begin
  Result.Count := 0;
  case ADst.Kind of
    pskUni, pskWide:
      if ASrc.Kind in PAS_STR_ANSI then
        AddStep(Result, False, psnSrc, psnDst);
    pskAnsi:
      if ASrc.Kind in PAS_STR_WIDE + [pskVariant] then
        AddStep(Result, ADst.CodePage <> CPasUtf8CodePage, psnSrc, psnDst);
    pskShort:
      if ASrc.Kind in PAS_STR_WIDE + [pskVariant] then
        AddStep(Result, True, psnSrc, psnDst);
    pskVariant:
      if ASrc.Kind in [pskAnsi, pskShort, pskAnsiChar] then
        AddStep(Result, False, psnSrc, psnDst);
  end;
end;

function PasStrOpSteps(const AL, AR: TPasStrCls; ADefCP: Cardinal;
  AConcat: Boolean): TPasStrOp;
var
  LLP, LRP: TPasStrCls;
  LLOwn, LROwn: Boolean;

  function FromOf(AOwn: Boolean): TPasStrName;
  begin
    if AOwn then
      Result := psnSrc
    else
      Result := psnAnsiString;
  end;

  // One operand is a static array of characters, AArr; AOther is the other.
  // ALeftArr: the array is the left operand.
  procedure ArrayOp(const AArr, AOther: TPasStrCls; ALeftArr: Boolean);
  var
    LSub: TPasStrCls;
    LNarrow: Boolean;
    LStep: TPasStrStep;
  begin
    LNarrow := False;
    if AArr.Kind = pskAnsiCharArr then
      case AOther.Kind of
        // The array widens with the other's rows, named by its character.
        pskUni, pskWide, pskAnsi:
          LSub := PasStrCls(pskShort, 0, 255);
        // A short value of its length: over 255 elements it is none.
        pskShort, pskAnsiChar, pskAnsiCharArr:
          begin
            if (AArr.MaxLen <= 0) or (AArr.MaxLen > 255) then
              Exit;
            LSub := PasStrCls(pskShort, 0, AArr.MaxLen);
          end;
        // Beside a Char or a Variant it is read as its pointer.
        pskChar, pskVariant:
          LSub := PasStrCls(pskPAnsiChar);
      else
        Exit;   // a pointer: addresses compared, `+` is E2015
      end
    else
      case AOther.Kind of
        pskUni:
          begin
            Result.Value := PasStrCls(pskUni);
            Exit;
          end;
        pskWide:
          begin
            Result.Value := PasStrCls(pskWide);
            Result.ValueName := psnWideString;
            Exit;
          end;
        // Narrowed to an AnsiString, which then meets the other operand.
        pskAnsi:
          begin
            LSub := PasStrCls(pskShort, 0, 255);
            LNarrow := True;
          end;
      else
        Exit;   // E2008 beside anything short, a character, a Variant
      end;
    if ALeftArr then
      Result := PasStrOpSteps(LSub, AOther, ADefCP, AConcat)
    else
      Result := PasStrOpSteps(AOther, LSub, ADefCP, AConcat);
    if not LNarrow or (Result.Value.Kind = pskNone) then
      Exit;
    LStep.Loss := True;
    LStep.From := psnSrc;
    LStep.Into := psnAnsiString;
    if ALeftArr then
    begin
      Result.Left.Items[1] := Result.Left.Items[0];
      Result.Left.Items[0] := LStep;
      Inc(Result.Left.Count);
    end
    else
    begin
      Result.Right.Items[1] := Result.Right.Items[0];
      Result.Right.Items[0] := LStep;
      Inc(Result.Right.Count);
      Result.RightFirst := True;
    end;
  end;

begin
  Result.Left.Count := 0;
  Result.Right.Count := 0;
  Result.Value := PasStrCls(pskNone);
  Result.ValueName := psnString;
  Result.RightFirst := False;
  if (AL.Kind = pskNone) or (AR.Kind = pskNone) then
    Exit;
  if AL.Kind in [pskCharArr, pskAnsiCharArr] then
  begin
    // Two arrays: of AnsiChar two short values, with a Char one E2008.
    if AR.Kind = pskCharArr then
      Exit;
    if AR.Kind = pskAnsiCharArr then
    begin
      if (AL.Kind = pskAnsiCharArr) and (AR.MaxLen > 0) and
         (AR.MaxLen <= 255) then
        ArrayOp(AL, PasStrCls(pskShort, 0, AR.MaxLen), True);
      Exit;
    end;
    ArrayOp(AL, AR, True);
    Exit;
  end;
  if AR.Kind in [pskCharArr, pskAnsiCharArr] then
  begin
    ArrayOp(AR, AL, False);
    Exit;
  end;
  // Two pointers: a comparison of addresses, no text.
  if (AL.Kind in [pskPChar, pskPAnsiChar]) and
     (AR.Kind in [pskPChar, pskPAnsiChar]) then
    Exit;
  // A Variant operand: the operation is the Variant's own. Beside a pointer
  // the Variant narrows to a ShortString instead, and in a concatenation a
  // PChar to an AnsiString - the value is an AnsiString.
  if (AL.Kind = pskVariant) or (AR.Kind = pskVariant) then
  begin
    if (AL.Kind in [pskPChar, pskPAnsiChar]) or
       (AR.Kind in [pskPChar, pskPAnsiChar]) then
    begin
      if AL.Kind = pskVariant then
      begin
        AddStep(Result.Left, True, psnSrc, psnShortString);
        if AConcat and (AR.Kind = pskPChar) then
          AddStep(Result.Right, True, psnString, psnAnsiString);
      end
      else
      begin
        AddStep(Result.Right, True, psnSrc, psnShortString);
        if AConcat and (AL.Kind = pskPChar) then
          AddStep(Result.Left, True, psnString, psnAnsiString);
      end;
      Result.Value := PasStrCls(pskAnsi);
      Result.ValueName := psnAnsiString;
      Exit;
    end;
    Result.Value := PasStrCls(pskVariant);
    if AL.Kind = pskVariant then
      Result.ValueName := psnSrc
    else
      Result.ValueName := psnDst;
    Exit;
  end;
  if (AL.Kind in PAS_STR_WIDE) and (AR.Kind in PAS_STR_WIDE) then
  begin
    if (AL.Kind = pskWide) and (AR.Kind = pskWide) then
    begin
      Result.Value := PasStrCls(pskWide);
      Result.ValueName := psnWideString;
    end
    else
      Result.Value := PasStrCls(pskUni);
    Exit;
  end;
  if (AL.Kind in PAS_STR_WIDE) or (AR.Kind in PAS_STR_WIDE) then
  begin
    // A Char beside a PAnsiChar: the Char narrows (through a string to a
    // ShortString), the value an AnsiString.
    if ((AL.Kind = pskChar) and (AR.Kind = pskPAnsiChar)) or
       ((AR.Kind = pskChar) and (AL.Kind = pskPAnsiChar)) then
    begin
      if AL.Kind = pskChar then
        AddStep(Result.Left, True, psnString, psnShortString)
      else
        AddStep(Result.Right, True, psnString, psnShortString);
      Result.Value := PasStrCls(pskAnsi);
      Result.ValueName := psnAnsiString;
      Exit;
    end;
    // The 1-byte side widens to the string of the other: WideString beside
    // a WideString, `string` beside anything else.
    if (AL.Kind = pskWide) or (AR.Kind = pskWide) then
    begin
      Result.Value := PasStrCls(pskWide);
      Result.ValueName := psnWideString;
    end
    else
      Result.Value := PasStrCls(pskUni);
    if AL.Kind in PAS_STR_ANSI then
      AddStep(Result.Left, False, psnSrc, Result.ValueName)
    else
      AddStep(Result.Right, False, psnSrc, Result.ValueName);
    Exit;
  end;
  if not (AL.Kind in PAS_STR_ANSI) or not (AR.Kind in PAS_STR_ANSI) then
    Exit;
  // Two short values that fit one ShortString together: the capacities sum
  // to 254 or less (`string[250] + string[4]`; with a `string[5]` the value
  // is an AnsiString - dcc64 / dcc32 37.0, 2026-11-30).
  if (AL.Kind in [pskShort, pskAnsiChar]) and
     (AR.Kind in [pskShort, pskAnsiChar]) and
     (AL.MaxLen + AR.MaxLen <= 254) then
  begin
    Result.Value := PasStrCls(pskShort, 0, AL.MaxLen + AR.MaxLen);
    Result.ValueName := psnShortString;
    Exit;
  end;
  // Anything short joins as an AnsiString; two code pages meet in `string`.
  LLOwn := AL.Kind = pskAnsi;
  LROwn := AR.Kind = pskAnsi;
  if LLOwn then
    LLP := AL
  else
    LLP := PasStrCls(pskAnsi);
  if LROwn then
    LRP := AR
  else
    LRP := PasStrCls(pskAnsi);
  if CodePagesDiffer(LLP, LRP, ADefCP) then
  begin
    AddStep(Result.Left, False, FromOf(LLOwn), psnString);
    AddStep(Result.Right, False, FromOf(LROwn), psnString);
    Result.Value := PasStrCls(pskUni);
    Exit;
  end;
  Result.Value := LLP;
  Result.ValueName := FromOf(LLOwn);
end;

function PasDefaultCodePage: Cardinal;
begin
  Result := GetACP;
end;

function PasLeadBytePage(ACodePage: Cardinal): Boolean;
var
  LInfo: TCPInfo;
begin
  Result := (ACodePage <> CP_UTF8) and GetCPInfo(ACodePage, LInfo) and
    (LInfo.MaxCharSize > 1) and (LInfo.LeadByte[0] <> 0);
end;

function PasAnsiBytesValid(ACodePage: Cardinal; const ABytes: string): Boolean;
var
  LInfo: TCPInfo;
  LRaw: TBytes;
  LIdx: Integer;
begin
  if (ABytes = '') or not GetCPInfo(ACodePage, LInfo) or
     (LInfo.MaxCharSize <= 1) then
    Exit(True);
  // A double-byte code page: a lead byte needs a trail byte of the page
  // after it (`#$E9` alone under 932 is no text; `#$81#$81` is a
  // character under 932 and none under 950), every other byte is a
  // character (`#$FF`, `#$80`, `#$A0`).
  if LInfo.LeadByte[0] <> 0 then
  begin
    SetLength(LRaw, 2);
    LIdx := 1;
    while LIdx <= Length(ABytes) do
    begin
      if IsDBCSLeadByteEx(ACodePage, Byte(Ord(ABytes[LIdx]))) then
      begin
        if LIdx = Length(ABytes) then
          Exit(False);
        LRaw[0] := Byte(Ord(ABytes[LIdx]));
        LRaw[1] := Byte(Ord(ABytes[LIdx + 1]));
        if MultiByteToWideChar(ACodePage, MB_ERR_INVALID_CHARS,
             PAnsiChar(@LRaw[0]), 2, nil, 0) <= 0 then
          Exit(False);
        Inc(LIdx);
      end;
      Inc(LIdx);
    end;
    Exit(True);
  end;
  SetLength(LRaw, Length(ABytes));
  for LIdx := 1 to Length(ABytes) do
    LRaw[LIdx - 1] := Byte(Ord(ABytes[LIdx]));
  Result := MultiByteToWideChar(ACodePage, MB_ERR_INVALID_CHARS,
    PAnsiChar(@LRaw[0]), Length(LRaw), nil, 0) > 0;
end;

function PasEncodeAnsi(ACodePage: Cardinal; const AText: string): string;
var
  LRaw: TBytes;
  LIdx, LLen: Integer;
begin
  Result := AText;
  if AText = '' then
    Exit;
  LLen := WideCharToMultiByte(ACodePage, 0, PWideChar(AText), Length(AText),
    nil, 0, nil, nil);
  if LLen <= 0 then
    Exit;
  SetLength(LRaw, LLen);
  LLen := WideCharToMultiByte(ACodePage, 0, PWideChar(AText), Length(AText),
    PAnsiChar(@LRaw[0]), LLen, nil, nil);
  if LLen <= 0 then
    Exit;
  SetLength(Result, LLen);
  for LIdx := 1 to LLen do
    Result[LIdx] := Char(LRaw[LIdx - 1]);
end;

function PasDecodeAnsi(ACodePage: Cardinal; const ABytes: string): string;
var
  LRaw: TBytes;
  LIdx, LLen: Integer;
begin
  Result := '';
  if ABytes = '' then
    Exit;
  SetLength(LRaw, Length(ABytes));
  for LIdx := 1 to Length(ABytes) do
    LRaw[LIdx - 1] := Byte(Ord(ABytes[LIdx]));
  SetLength(Result, Length(LRaw));
  LLen := MultiByteToWideChar(ACodePage, 0, PAnsiChar(@LRaw[0]), Length(LRaw),
    PWideChar(Result), Length(Result));
  if LLen <= 0 then
    Exit(ABytes);   // not a code page of this machine: as written
  SetLength(Result, LLen);
end;

function PasCodePageHolds(ACodePage: Cardinal; const AText: string;
  ASingle: Boolean): Boolean;
var
  LUsed: LongBool;
  LLen, LIdx: Integer;
begin
  if AText = '' then
    Exit(True);
  if (ACodePage = CPasUtf8CodePage) or (ACodePage = 65000) then
  begin
    if ASingle then
    begin
      for LIdx := 1 to Length(AText) do
        if Ord(AText[LIdx]) > $7F then
          Exit(False);
      Exit(True);
    end;
    LLen := WideCharToMultiByte(ACodePage, 8 {WC_ERR_INVALID_CHARS},
      PWideChar(AText), Length(AText), nil, 0, nil, nil);
    Exit((LLen > 0) or (ACodePage = 65000));
  end;
  LUsed := False;
  LLen := WideCharToMultiByte(ACodePage, WC_NO_BEST_FIT_CHARS,
    PWideChar(AText), Length(AText), nil, 0, nil, @LUsed);
  if LLen = 0 then
    Exit(True);   // not a code page of this machine: no verdict
  Result := not LUsed and (not ASingle or (LLen = Length(AText)));
end;

const
  CIntLo32 = -2147483648;
  CIntHi32 = 2147483647;
  CCardHi = 4294967295;

procedure IntHostRange(ASize: Byte; AUns: Boolean; out ALo, AHi: Int64);
begin
  case ASize of
    1:
      if AUns then begin ALo := 0; AHi := 255; end
      else begin ALo := -128; AHi := 127; end;
    2:
      if AUns then begin ALo := 0; AHi := 65535; end
      else begin ALo := -32768; AHi := 32767; end;
    4:
      if AUns then begin ALo := 0; AHi := CCardHi; end
      else begin ALo := CIntLo32; AHi := CIntHi32; end;
  else
    if AUns then begin ALo := 0; AHi := High(Int64); end
    else begin ALo := Low(Int64); AHi := High(Int64); end;
  end;
end;

function PasIntOpndType(ASize: Byte; AUns: Boolean): TPasIntOpnd;
begin
  Result := Default(TPasIntOpnd);
  Result.Ok := ASize in [1, 2, 4, 8];
  Result.Size := ASize;
  Result.Uns := AUns;
  Result.Full64 := (ASize = 8) and AUns;
  IntHostRange(ASize, AUns, Result.Lo, Result.Hi);
end;

function PasIntOpndRange(ALo, AHi: Int64): TPasIntOpnd;
const
  CSize: array[0..6] of Byte = (1, 1, 2, 2, 4, 4, 8);
  CUns: array[0..6] of Boolean = (False, True, False, True, False, True,
    False);
var
  LIdx: Integer;
  LLo, LHi: Int64;
begin
  Result := Default(TPasIntOpnd);
  if ALo > AHi then
    Exit;
  for LIdx := 0 to 6 do
  begin
    IntHostRange(CSize[LIdx], CUns[LIdx], LLo, LHi);
    if (ALo >= LLo) and (AHi <= LHi) then
    begin
      Result.Ok := True;
      Result.Size := CSize[LIdx];
      Result.Uns := CUns[LIdx];
      Result.Lo := ALo;
      Result.Hi := AHi;
      Exit;
    end;
  end;
end;

function PasIntOpndConst(AValue: Int64): TPasIntOpnd;
begin
  Result := PasIntOpndRange(AValue, AValue);
  Result.IsConst := True;
  Result.Value := AValue;
end;

function PasIntBeside(const AK, AOther: TPasIntOpnd): TPasIntOpnd;
var
  LLo, LHi: Int64;
begin
  Result := AK;
  if not AK.Ok or not AK.IsConst or (AK.Size = 8) or not AOther.Ok or
     AOther.IsConst then
    Exit;
  if AOther.Full64 then
  begin
    if AK.Value < 0 then
      Exit;
  end
  else
  begin
    IntHostRange(AOther.Size, AOther.Uns, LLo, LHi);
    if (AK.Value < LLo) or (AK.Value > LHi) then
      Exit;
  end;
  Result.Size := AOther.Size;
  Result.Uns := AOther.Uns;
end;

function IntNeg(const A: TPasIntOpnd): Boolean; inline;
begin
  Result := not A.Uns and (A.Lo < 0);
end;

function PasIntMix(AKind: TPasIntOpKind; const AL, AR: TPasIntOpnd): TPasIntMix;

  function Narrow(const AUn, ASg: TPasIntOpnd): Boolean;
  begin
    Result := AUn.Uns and IntNeg(ASg) and (ASg.Size <= AUn.Size);
  end;

  function Arith32(const AUn, ASg: TPasIntOpnd): Boolean;
  begin
    Result := AUn.Uns and (AUn.Size = 4) and IntNeg(ASg) and (ASg.Size <= 4);
  end;

  function Arith64(const AUn, ASg: TPasIntOpnd): Boolean;
  begin
    Result := AUn.Uns and (AUn.Size = 8) and not ASg.Uns and
      (IntNeg(ASg) or (ASg.Size = 8));
  end;

begin
  Result := pimNone;
  if not AL.Ok or not AR.Ok then
    Exit;
  case AKind of
    piokCompare, piokOrXor:
      if (AL.Size <= 4) and (AR.Size <= 4) and
         (Narrow(AL, AR) or Narrow(AR, AL)) then
        Result := pimWiden;
    piokArith:
      if Arith64(AL, AR) or Arith64(AR, AL) then
        Result := pimUnsigned64
      else if Arith32(AL, AR) or Arith32(AR, AL) then
        Result := pimWiden;
  end;
end;

function PasIntCompareDecided(ARel: TPasIntRel; const AV: TPasIntOpnd;
  AK: Int64; AConstLeft: Boolean; out AResult: Boolean): Boolean;
const
  CMirror: array[TPasIntRel] of TPasIntRel = (pirEQ, pirNE, pirGT, pirGE,
    pirLT, pirLE);
var
  LLo, LHi: Int64;
  LAtLo, LAtHi: Boolean;

  function Rel(AV: Int64): Boolean;
  begin
    case ARel of
      pirLT: Result := AV < AK;
      pirLE: Result := AV <= AK;
      pirGT: Result := AV > AK;
    else
      Result := AV >= AK;
    end;
  end;

begin
  Result := False;
  AResult := False;
  if not AV.Ok or (AV.Size > 4) then
    Exit;
  if AConstLeft then
    ARel := CMirror[ARel];
  IntHostRange(AV.Size, AV.Uns, LLo, LHi);
  if not AV.Uns and (AV.Size in [2, 4]) and (AV.Lo >= 0) then
    LLo := 0;
  case ARel of
    pirEQ, pirNE:
      begin
        Result := (AK < LLo) or (AK > LHi);
        AResult := ARel = pirNE;
      end;
  else
    LAtLo := Rel(LLo);
    LAtHi := Rel(LHi);
    Result := LAtLo = LAtHi;
    AResult := LAtLo;
  end;
end;

function PasIntLoss(const ASrc, ADst: TPasIntOpnd): TPasIntLoss;
var
  LHeld: Boolean;
begin
  Result := pilNone;
  if not ASrc.Ok or not ADst.Ok then
    Exit;
  if ASrc.Full64 then
    LHeld := ADst.Full64
  else if ADst.Full64 then
    LHeld := ASrc.Lo >= 0
  else
    LHeld := (ASrc.Lo >= ADst.Lo) and (ASrc.Hi <= ADst.Hi);
  if LHeld then
    Exit;
  if ASrc.Size > ADst.Size then
    Result := pilNarrow
  else
    Result := pilSign;
end;

function PasIntBounds(AValue: Int64; A64, ABig: Boolean;
  const ADst: TPasIntOpnd): TPasIntBounds;
var
  LFits: Boolean;
  LWrap: Int64;
begin
  Result := pibFits;
  if not ADst.Ok then
    Exit;
  if ABig then
    // 9223372036854775808 goes to an Int64 unsaid (the literal of
    // Low(Int64) without its sign).
    LFits := ADst.Full64 or ((AValue = Low(Int64)) and (ADst.Size = 8) and
      (ADst.Lo = Low(Int64)))
  else if ADst.Full64 then
    LFits := AValue >= 0
  else
    LFits := (AValue >= ADst.Lo) and (AValue <= ADst.Hi);
  if LFits then
    Exit;
  if A64 or ABig or (AValue < CIntLo32) or (AValue > CCardHi) then
  begin
    // A subrange in a 4-byte signed host that reaches neither bound of
    // Integer is an error too (`0..65536`, `-1..65535`; a `0..2147483647`
    // is the warning).
    if (ADst.Size < 4) or ADst.Full64 or
       ((ADst.Size = 4) and not ADst.Uns and (ADst.Lo > CIntLo32) and
        (ADst.Hi < CIntHi32)) then
      Result := pibError
    else
      Result := pibWarn;
    Exit;
  end;
  Result := pibError;
  if (AValue > CIntHi32) and not ADst.Uns then
  begin
    LWrap := AValue - 4294967296;
    if (LWrap >= ADst.Lo) and (LWrap <= ADst.Hi) then
      Result := pibWarn;
  end;
end;

function PasIntOpName(ASize: Byte; AUns: Boolean): string;
const
  CSign: array[Boolean] of string = ('signed', 'unsigned');
begin
  Result := Format('%s %d-bit integer', [CSign[AUns], ASize * 8]);
end;

end.
