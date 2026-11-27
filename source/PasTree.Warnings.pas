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

implementation

uses
  System.SysUtils;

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

function PasIsWarnSwitch(const AArg: string): Boolean;
begin
  Result := (Length(AArg) >= 3) and (AArg[1] = '-') and
    CharInSet(AArg[2], ['W', 'w', 'H', 'h']) and
    CharInSet(AArg[3], ['+', '-', '^']);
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

end.
