program WarningsSmoke;

{ dcc's hints and warnings - the infrastructure (spec 1.3.6): the identifier
  table, the verdict, the command-line switches and the .dproj properties
  that become them, the directives journaled by position (PUSHOPT, includes,
  dead branches, the unit-local scope), the model's query and the three
  warnings older than the option, with the option off (unchanged) and on
  (answering to the settings, raised to errors where they say so). Every
  expectation is a dcc64 37.0 probe of local/warnings/probe-infra. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.Generics.Collections,
  PasTree.Types in '..\source\PasTree.Types.pas',
  PasTree.Warnings in '..\source\PasTree.Warnings.pas',
  PasTree.Lexer in '..\source\PasTree.Lexer.pas',
  PasTree.SourceManager in '..\source\PasTree.SourceManager.pas',
  PasTree.Preprocessor in '..\source\PasTree.Preprocessor.pas',
  PasTree.Platforms in '..\source\PasTree.Platforms.pas',
  PasTree.DProj in '..\source\PasTree.DProj.pas',
  PasTree.Ast in '..\source\PasTree.Ast.pas',
  PasTree.Parser in '..\source\PasTree.Parser.pas',
  PasTree.Sema.Diagnostics in '..\source\PasTree.Sema.Diagnostics.pas',
  PasTree.Sema.Model in '..\source\PasTree.Sema.Model.pas',
  PasTree.Sema.Project in '..\source\PasTree.Sema.Project.pas',
  PasTree.Sema.Async in '..\source\PasTree.Sema.Async.pas',
  PasTree.TestKit in 'PasTree.TestKit.pas';

var
  GCounter: TPasSuiteCounter;

procedure Ok(const AName: string; ACond: Boolean);
begin
  GCounter.Ok(AName, ACond);
end;

function FreshDir(const AName: string): string;
begin
  Result := TPath.Combine(TPath.GetTempPath, AName);
  if TDirectory.Exists(Result) then
    TDirectory.Delete(Result, True);
  TDirectory.CreateDirectory(Result);
end;

function IdOf(const AName: string): Integer;
begin
  Result := PasWarnIdOfName(AName);
end;

{ ---- the identifier table ---- }

procedure TestIdTable;
var
  LIdx, LOther: Integer;
  LUnique, LNumbers: Boolean;
  LOff: string;
begin
  LUnique := True;
  LNumbers := True;
  LOff := '';
  for LIdx := 0 to PAS_WARN_ID_COUNT - 1 do
  begin
    if PasWarnIdOfNumber(PAS_WARN_IDS[LIdx].Number) <> LIdx then
      LNumbers := False;
    if PasWarnIdOfName(LowerCase(PAS_WARN_IDS[LIdx].Name)) <> LIdx then
      LUnique := False;
    for LOther := LIdx + 1 to PAS_WARN_ID_COUNT - 1 do
      if PAS_WARN_IDS[LIdx].Name = PAS_WARN_IDS[LOther].Name then
        LUnique := False;
    if not PAS_WARN_IDS[LIdx].DefaultOn then
      LOff := LOff + PAS_WARN_IDS[LIdx].Name + ' ';
  end;
  Ok('ids: a number finds its own row', LNumbers);
  Ok('ids: a name finds its own row, in any case, and is unique', LUnique);
  Ok('ids: the anchors probed with dcc',
    (PAS_WARN_IDS[IdOf('SYMBOL_DEPRECATED')].Number = 1000) and
    (PAS_WARN_IDS[IdOf('GARBAGE')].Number = 1011) and
    (PAS_WARN_IDS[IdOf('COMPARING_SIGNED_UNSIGNED')].Number = 1023) and
    (PAS_WARN_IDS[IdOf('UNSUPPORTED_CONSTRUCT')].Number = 1025) and
    (PAS_WARN_IDS[IdOf('NO_RETVAL')].Number = 1035) and
    (PAS_WARN_IDS[IdOf('USE_BEFORE_DEF')].Number = 1036) and
    (PAS_WARN_IDS[IdOf('UNSAFE_CODE')].Number = 1047) and
    (PAS_WARN_IDS[IdOf('MESSAGE_DIRECTIVE')].Number = 1054) and
    (PAS_WARN_IDS[IdOf('UNKNOWN_CUSTOM_ATTRIBUTE')].Number = 1074) and
    (PAS_WARN_IDS[IdOf('POPOPT_WITH_NO_MATCHING')].Number = 1078) and
    (PAS_WARN_IDS[IdOf('MISSING_POPOPT')].Number = 1079) and
    (PAS_WARN_IDS[IdOf('XML_NO_MATCHING_PARM')].Number = 1208));
  Ok('ids: the named constants', (IdOf('MESSAGE_DIRECTIVE') =
    PAS_WARN_ID_MESSAGE_DIRECTIVE) and (IdOf('UNSUPPORTED_CONSTRUCT') =
    PAS_WARN_ID_UNSUPPORTED_CONSTRUCT));
  Ok('ids: no row for a hint number, a gap or an unknown name',
    (PasWarnIdOfNumber(2164) = -1) and (PasWarnIdOfNumber(1080) = -1) and
    (PasWarnIdOfNumber(1200) = -1) and (IdOf('NO_SUCH_ID') = -1) and
    (IdOf('') = -1) and (IdOf('W1000') = -1));
  Ok('ids: off by default [' + LOff + ']', LOff =
    'UNSAFE_TYPE UNSAFE_CODE UNSAFE_CAST EXPLICIT_STRING_CAST ' +
    'EXPLICIT_STRING_CAST_LOSS LOST_EXTENDED_PRECISION IMMUTABLE_STRINGS ' +
    'UNSAFE_VOID_POINTER IMPLICIT_INTEGER_CAST_LOSS ' +
    'IMPLICIT_CONVERSION_LOSS POINTER_CAST_NARROWER POINTER_CAST_MIGRATION ');
  Ok('ids: the property column, the misnamed one and the missing ones',
    (PasWarnIdOfProp('DCC_SYMBOL_DEPRECATED') = 0) and
    (PasWarnIdOfProp('dcc_widening_string_lost') =
      IdOf('CVT_WIDENING_STRING_LOST')) and
    (PasWarnIdOfProp('DCC_CVT_WIDENING_STRING_LOST') = -1) and
    (PAS_WARN_IDS[IdOf('MISSING_POPOPT')].Prop = '') and
    (PasWarnIdOfProp('') = -1));
end;

{ ---- the verdict: three states, two levels ---- }

function Verdict(const AS_: TPasWarnSettings; const ACode: string): string;
var
  LKind: Char;
  LNumber: Integer;
  LSev: TPasSeverity;
begin
  if not PasSplitDiagCode(ACode, LKind, LNumber) then
    Exit('?');
  if not PasMessageVerdict(AS_, LKind, LNumber, LSev) then
    Exit('-');
  case LSev of
    svError: Result := 'E';
    svWarning: Result := 'W';
  else
    Result := 'H';
  end;
end;

procedure TestVerdict;
var
  LS: TPasWarnSettings;
  LDep: Integer;
begin
  LDep := IdOf('SYMBOL_DEPRECATED');
  LS := PasWarnDefaults;
  Ok('verdict: defaults - a warning, a hint, a default-off warning',
    (Verdict(LS, 'W1000') = 'W') and (Verdict(LS, 'H2164') = 'H') and
    (Verdict(LS, 'W1047') = '-'));
  LS.Warnings := wsOff;
  LS.SetId(LDep, wsError);
  Ok('verdict: $WARNINGS OFF silences an id that is ON or ERROR; hints stay',
    (Verdict(LS, 'W1000') = '-') and (Verdict(LS, 'W1002') = '-') and
    (Verdict(LS, 'H2164') = 'H'));
  LS.Warnings := wsOn;
  Ok('verdict: ...and the id''s ERROR is back with $WARNINGS ON',
    (Verdict(LS, 'W1000') = 'E') and (Verdict(LS, 'W1002') = 'W'));
  LS.SetId(LDep, wsOff);
  Ok('verdict: $WARNINGS ON does not bring back an id switched off',
    Verdict(LS, 'W1000') = '-');
  LS.Warnings := wsError;
  Ok('verdict: under $WARNINGS ERROR an ON id is an error, an OFF one silent',
    (Verdict(LS, 'W1000') = '-') and (Verdict(LS, 'W1002') = 'E') and
    (Verdict(LS, 'H2164') = 'H'));
  LS := PasWarnDefaults;
  LS.Hints := False;
  Ok('verdict: $HINTS OFF silences hints alone',
    (Verdict(LS, 'H2164') = '-') and (Verdict(LS, 'H1054') = '-') and
    (Verdict(LS, 'W1000') = 'W'));
  LS := PasWarnDefaults;
  LS.SetId(PAS_WARN_ID_MESSAGE_DIRECTIVE, wsOff);
  Ok('verdict: MESSAGE_DIRECTIVE off silences both letters',
    (Verdict(LS, 'H1054') = '-') and (Verdict(LS, 'W1054') = '-'));
  LS.SetId(PAS_WARN_ID_MESSAGE_DIRECTIVE, wsError);
  Ok('verdict: ...and as an error raises the warning alone',
    (Verdict(LS, 'H1054') = 'H') and (Verdict(LS, 'W1054') = 'E'));
  Ok('verdict: an error code is an error whatever the settings',
    (Verdict(LS, 'E2003') = 'E') and (Verdict(LS, 'F1054') = 'E'));
  Ok('verdict: the packed states do not bleed into their neighbours',
    (LS.Id(PAS_WARN_ID_MESSAGE_DIRECTIVE - 1) = wsOn) and
    (LS.Id(PAS_WARN_ID_MESSAGE_DIRECTIVE + 1) = wsOn) and
    PasSameWarnSettings(LS, LS) and
    not PasSameWarnSettings(LS, PasWarnDefaults));
  Ok('codes: split, severity by letter, promotion',
    (Verdict(LS, 'PPIF') = '?') and (Verdict(LS, 'WLEX') = '?') and
    (Verdict(LS, '') = '?') and
    (PasSeverityOfCode('W1000') = svWarning) and
    (PasSeverityOfCode('H2164') = svHint) and
    (PasSeverityOfCode('E2003') = svError) and
    (PasPromoted('W1000 Symbol ''Old'' is deprecated') =
      'E1000 Symbol ''Old'' is deprecated') and
    (PasPromoted('H2164') = 'H2164'));
end;

{ ---- command line and .dproj ---- }

procedure TestSwitches;
var
  LS: TPasWarnSettings;
  LOpt: TPasOptState;
  LDep: Integer;
begin
  LDep := IdOf('SYMBOL_DEPRECATED');
  LS := PasWarnDefaults;
  Ok('switch: -W-ID, any case',
    PasApplyWarnSwitch(LS, '-W-symbol_deprecated') and (LS.Id(LDep) = wsOff));
  Ok('switch: -W^ID', PasApplyWarnSwitch(LS, '-W^SYMBOL_DEPRECATED') and
    (LS.Id(LDep) = wsError));
  Ok('switch: -W+ID', PasApplyWarnSwitch(LS, '-w+SYMBOL_DEPRECATED') and
    (LS.Id(LDep) = wsOn));
  Ok('switch: -W- / -W^ / -W+ are the warnings state',
    PasApplyWarnSwitch(LS, '-W-') and (LS.Warnings = wsOff) and
    PasApplyWarnSwitch(LS, '-W^') and (LS.Warnings = wsError) and
    PasApplyWarnSwitch(LS, '-W+') and (LS.Warnings = wsOn));
  Ok('switch: -H- / -H+', PasApplyWarnSwitch(LS, '-H-') and not LS.Hints and
    PasApplyWarnSwitch(LS, '-H+') and LS.Hints);
  LS := PasWarnDefaults;
  Ok('switch: an unknown id, -H^, -H-ID and a $ switch change nothing',
    not PasApplyWarnSwitch(LS, '-W-NOSUCH') and
    not PasApplyWarnSwitch(LS, '-H^') and
    not PasApplyWarnSwitch(LS, '-H-SYMBOL_DEPRECATED') and
    not PasApplyWarnSwitch(LS, '-$W-') and not PasApplyWarnSwitch(LS, 'W-') and
    not PasApplyWarnSwitch(LS, '$W-') and
    PasSameWarnSettings(LS, PasWarnDefaults));
  // The start state: the stack-frames switch $W and the warnings switch -W
  // are told apart by their form, as dcc tells them.
  LOpt := PasStartOptState(['-$W+', '$R+', '-W-SYMBOL_DEPRECATED', '-H-',
    '-W^NO_RETVAL', '-W+UNSAFE_CODE']);
  Ok('start state: -$W+ is stack frames, -W-ID a warning',
    LOpt.Switches['W'] and LOpt.Switches['R'] and
    (LOpt.Warn.Id(LDep) = wsOff) and not LOpt.Warn.Hints and
    (LOpt.Warn.Id(IdOf('NO_RETVAL')) = wsError) and
    (LOpt.Warn.Id(IdOf('UNSAFE_CODE')) = wsOn) and
    (LOpt.Warn.Warnings = wsOn));
  LOpt := PasStartOptState([]);
  Ok('start state: dcc''s defaults with no switch',
    PasSameWarnSettings(LOpt.Warn, PasWarnDefaults) and not LOpt.Switches['W']);
  LOpt := PasStartOptState(['-W-']);
  Ok('start state: -W- leaves the stack-frames switch alone',
    (LOpt.Warn.Warnings = wsOff) and not LOpt.Switches['W']);
  Ok('props: what the DCC task passes',
    string.Join(' ', PasWarnSwitchesOfProps('false', 'error',
      ['False', '', 'ERROR', 'true'])) =
    '-H- -W^ -W-SYMBOL_DEPRECATED -W^SYMBOL_PLATFORM');
  Ok('props: a value that is the default passes nothing, nor any other word',
    (Length(PasWarnSwitchesOfProps('true', 'true', ['true', 'junk', '1'])) = 0)
    and (Length(PasWarnSwitchesOfProps('junk', 'off', [])) = 0));
  var LVals: TArray<string>;
  SetLength(LVals, PAS_WARN_ID_COUNT);
  LVals[IdOf('UNSAFE_CODE')] := 'false';
  LVals[IdOf('UNSAFE_TYPE')] := 'true';
  LVals[IdOf('UNSAFE_CAST')] := 'error';
  Ok('props: an id off by default - false nothing, true -W+ID, error -W^ID',
    string.Join(' ', PasWarnSwitchesOfProps('', '', LVals)) =
    '-W+UNSAFE_TYPE -W^UNSAFE_CAST');
  // W1073: on in the compiler, off in the task's table.
  SetLength(LVals, 0);
  SetLength(LVals, PAS_WARN_ID_COUNT);
  LVals[IdOf('COMBINING_SIGNED_UNSIGNED64')] := 'true';
  Ok('props: COMBINING_SIGNED_UNSIGNED64 - true passes -W+ID, the id is on ' +
    'with no switch',
    (string.Join(' ', PasWarnSwitchesOfProps('', '', LVals)) =
      '-W+COMBINING_SIGNED_UNSIGNED64') and
    (PasWarnDefaults.Id(IdOf('COMBINING_SIGNED_UNSIGNED64')) = wsOn));
  LVals[IdOf('COMBINING_SIGNED_UNSIGNED64')] := 'false';
  Ok('props: ...and false passes nothing',
    Length(PasWarnSwitchesOfProps('', '', LVals)) = 0);
end;

const
  DPROJ_FIXTURE =
    '<Project xmlns="http://schemas.microsoft.com/developer/msbuild/2003">'#10 +
    '  <PropertyGroup>'#10 +
    '    <MainSource>W.dpr</MainSource>'#10 +
    '    <Base>True</Base>'#10 +
    '    <Config Condition="''$(Config)''==''''">Debug</Config>'#10 +
    '    <Platform Condition="''$(Platform)''==''''">Win64</Platform>'#10 +
    '  </PropertyGroup>'#10 +
    '  <PropertyGroup Condition="''$(Config)''==''Base'' or ''$(Base)''!=''''">'#10 +
    '    <Base>true</Base>'#10 +
    '  </PropertyGroup>'#10 +
    '  <PropertyGroup Condition="''$(Config)''==''Debug'' or ''$(Cfg_1)''!=''''">'#10 +
    '    <Cfg_1>true</Cfg_1>'#10 +
    '    <CfgParent>Base</CfgParent>'#10 +
    '    <Base>true</Base>'#10 +
    '  </PropertyGroup>'#10 +
    '  <PropertyGroup Condition="''$(Config)''==''Release'' or ''$(Cfg_2)''!=''''">'#10 +
    '    <Cfg_2>true</Cfg_2>'#10 +
    '    <CfgParent>Base</CfgParent>'#10 +
    '    <Base>true</Base>'#10 +
    '  </PropertyGroup>'#10 +
    '  <PropertyGroup Condition="''$(Base)''!=''''">'#10 +
    '    <DCC_Hints>false</DCC_Hints>'#10 +
    '    <DCC_SYMBOL_PLATFORM>false</DCC_SYMBOL_PLATFORM>'#10 +
    '    <DCC_SYMBOL_DEPRECATED>true</DCC_SYMBOL_DEPRECATED>'#10 +
    '    <DCC_UNSAFE_CODE>true</DCC_UNSAFE_CODE>'#10 +
    '    <DCC_WIDENING_STRING_LOST>false</DCC_WIDENING_STRING_LOST>'#10 +
    '    <DCC_CVT_WIDENING_STRING_LOST>error</DCC_CVT_WIDENING_STRING_LOST>'#10 +
    '    <DCC_Optimize>false</DCC_Optimize>'#10 +
    '    <DCC_CBuilderOutput>None</DCC_CBuilderOutput>'#10 +
    '  </PropertyGroup>'#10 +
    '  <PropertyGroup Condition="''$(Base_Win32)''!='''' or ''$(Platform)''==''Win32''">'#10 +
    '    <DCC_NO_RETVAL>false</DCC_NO_RETVAL>'#10 +
    '  </PropertyGroup>'#10 +
    '  <PropertyGroup Condition="''$(Cfg_1)''!=''''">'#10 +
    '    <DCC_Hints>true</DCC_Hints>'#10 +
    '    <DCC_NO_RETVAL>error</DCC_NO_RETVAL>'#10 +
    '  </PropertyGroup>'#10 +
    '  <PropertyGroup Condition="''$(Cfg_2)''!=''''">'#10 +
    '    <DCC_Warnings>Error</DCC_Warnings>'#10 +
    '    <DCC_SYMBOL_PLATFORM>true</DCC_SYMBOL_PLATFORM>'#10 +
    '    <DCC_UNSAFE_CODE>false</DCC_UNSAFE_CODE>'#10 +
    '    <DCC_CBuilderOutput>JPHNE</DCC_CBuilderOutput>'#10 +
    '  </PropertyGroup>'#10 +
    '</Project>'#10;

procedure TestDProj;
var
  LDir, LPath: string;
  LD: TPasDProj;
  LOpt: TPasOptState;
begin
  LDir := FreshDir('pastree_warn_dproj');
  LPath := TPath.Combine(LDir, 'W.dproj');
  TFile.WriteAllText(LPath, DPROJ_FIXTURE);
  TFile.WriteAllText(TPath.Combine(LDir, 'W.dpr'), 'program W;'#10'begin'#10'end.'#10);
  LD := TPasDProj.Create;
  try
    Ok('dproj: loads', LD.Load(LPath));
    // Debug / Win64: Base, then Cfg_1 over it.
    Ok('dproj: Debug - the config group overrides the base, in the task''s ' +
      'order [' + string.Join(' ', LD.WarnSwitches) + ']',
      string.Join(' ', LD.WarnSwitches) =
      '-W-SYMBOL_PLATFORM -W^NO_RETVAL -W+UNSAFE_CODE ' +
      '-W-CVT_WIDENING_STRING_LOST');
    Ok('dproj: the $ switches are not touched',
      string.Join(' ', LD.Switches) = '$O-');
    LOpt := PasStartOptState(LD.Switches + LD.WarnSwitches);
    Ok('dproj: Debug start state', LOpt.Warn.Hints and
      (LOpt.Warn.Warnings = wsOn) and not LOpt.Switches['O'] and
      (LOpt.Warn.Id(IdOf('SYMBOL_PLATFORM')) = wsOff) and
      (LOpt.Warn.Id(IdOf('NO_RETVAL')) = wsError) and
      (LOpt.Warn.Id(IdOf('UNSAFE_CODE')) = wsOn) and
      (LOpt.Warn.Id(IdOf('SYMBOL_DEPRECATED')) = wsOn) and
      (LOpt.Warn.Id(IdOf('CVT_WIDENING_STRING_LOST')) = wsOff));
  finally
    LD.Free;
  end;
  LD := TPasDProj.Create;
  try
    Ok('dproj: Release / Win32 loads', LD.Load(LPath, 'Win32', 'Release'));
    // DCC_UNSAFE_CODE false in Release: the task's default, so no switch.
    Ok('dproj: Release / Win32 - base, platform and config groups chained [' +
      string.Join(' ', LD.WarnSwitches) + ']',
      string.Join(' ', LD.WarnSwitches) =
      '-H- -W^ -W-NO_RETVAL -W-CVT_WIDENING_STRING_LOST -JPHNE');
    // DCC_CBuilderOutput is dcc's -J switch: C++ output, which W1029 is
    // said under by the compilers other than dcc64 (11.3.1). `None` in the
    // base group gave Debug no switch.
    Ok('dproj: DCC_CBuilderOutput=JPHNE is C++ output',
      PasStartOptState(LD.Switches + LD.WarnSwitches).Warn.CppOutput);
    Ok('switch: -JL and -JF:COFFI are no C++ output, -J and -JH are',
      not PasStartOptState(['-JL']).Warn.CppOutput and
      not PasStartOptState(['-JF:COFFI']).Warn.CppOutput and
      not PasStartOptState([]).Warn.CppOutput and
      PasStartOptState(['-J']).Warn.CppOutput and
      PasStartOptState(['-JH']).Warn.CppOutput);
  finally
    LD.Free;
  end;
end;

{ ---- the directives, by position ---- }

var
  GSM: TPasSourceManager;
  GDefs: TPasDefines;
  GPP: TPasPreprocessor;

// The visible token spelled AWord (the AOccurrence-th), -1 when absent.
function TokOf(const APre: TPasPreprocessed; const AWord: string;
  AOccurrence: Integer = 1): Integer;
var
  LIdx: Integer;
begin
  for LIdx := 0 to High(APre.Visible) do
    if APre.VisibleTextEquals(LIdx, AWord) then
    begin
      Dec(AOccurrence);
      if AOccurrence = 0 then
        Exit(LIdx);
    end;
  Result := -1;
end;

// The verdicts for W1000 at each visible token spelled `M<n>`, n = 1.. in
// order: 'W', 'E' or '-'.
function Marks(const APre: TPasPreprocessed; const ACode: string = 'W1000'): string;
var
  LN, LTok: Integer;
  LKind: Char;
  LNumber: Integer;
  LSev: TPasSeverity;
begin
  Result := '';
  PasSplitDiagCode(ACode, LKind, LNumber);
  LN := 1;
  repeat
    LTok := TokOf(APre, 'M' + IntToStr(LN));
    if LTok < 0 then
      Break;
    if not APre.MessageAt(LTok, LKind, LNumber, LSev) then
      Result := Result + '-'
    else if LSev = svError then
      Result := Result + 'E'
    else if LSev = svWarning then
      Result := Result + 'W'
    else
      Result := Result + 'H';
    Inc(LN);
  until False;
end;

function PP(const ASource: string): TPasPreprocessed;
begin
  Result := GPP.ProcessText('C:\warn\U.pas', ASource);
end;

procedure TestDirectives;
var
  LPre: TPasPreprocessed;
  LStart: TPasOptState;
begin
  GPP.StartState := PasStartOptState([]);
  LPre := PP('M1 {$WARN SYMBOL_DEPRECATED OFF} M2 {$WARN SYMBOL_DEPRECATED ON} ' +
    'M3 {$WARN SYMBOL_DEPRECATED ERROR} M4 {$WARN SYMBOL_DEPRECATED DEFAULT} M5');
  Ok('$WARN: ON / OFF / ERROR / DEFAULT, each from its own position on [' +
    Marks(LPre) + ']', Marks(LPre) = 'W-WEW');
  Ok('$WARN: one journal row per directive that changed the state',
    Length(LPre.WarnRefs) = 3 + 1);
  LPre := PP('M1 {$warn symbol_deprecated off} M2 (*$WARN SYMBOL_DEPRECATED ON*) ' +
    'M3 {$WARN'#9'SYMBOL_DEPRECATED'#9'OFF} M4 {$WARN  SYMBOL_DEPRECATED   ON  } M5');
  Ok('$WARN: any case, the (*$ form, tabs and blanks [' + Marks(LPre) + ']',
    Marks(LPre) = 'W-W-W');
  LPre := PP('M1 {$WARN SYMBOL_DEPRECATED -} M2 {$WARN SYMBOL_DEPRECATED+} M3 ' +
    '{$WARN SYMBOL_DEPRECATED} M4 {$WARN SYMBOL_DEPRECATED MAYBE} M5 ' +
    '{$WARN SYMBOL_DEPRECATED TRUE} M6 {$WARN NO_SUCH_ID OFF} M7 ' +
    '{$WARN 1000 OFF} M8 {$WARN W1000 OFF} M9 {$WARN} M10 ' +
    '{$WARN SYMBOL_DEPRECATED OFFX} M11');
  Ok('$WARN: what dcc rejects (E1030) changes nothing [' + Marks(LPre) + ']',
    (Marks(LPre) = 'WWWWWWWWWWW') and (LPre.WarnRefs = nil));
  LPre := PP('{$WARN SYMBOL_DEPRECATED OFF,SYMBOL_PLATFORM OFF} M1 ' +
    '{$WARN SYMBOL_DEPRECATED ON junk} M2');
  Ok('$WARN: text after the state word is ignored, a comma included',
    (Marks(LPre) = '-W') and (Marks(LPre, 'W1002') = 'WW'));
  LPre := PP('M1 {$WARNINGS OFF} M2 {$WARN SYMBOL_DEPRECATED ERROR} M3 ' +
    '{$WARNINGS ON} M4 {$WARN SYMBOL_DEPRECATED OFF} {$WARNINGS ON} M5 ' +
    '{$WARN SYMBOL_DEPRECATED DEFAULT} {$WARNINGS ERROR} M6 ' +
    '{$WARN SYMBOL_DEPRECATED OFF} M7 {$WARNINGS ON} ' +
    '{$WARN SYMBOL_DEPRECATED ON} M8');
  Ok('$WARNINGS: the master over the per-id states [' + Marks(LPre) + ']',
    Marks(LPre) = 'W--E-E-W');
  LPre := PP('M1 {$WARNINGS -} M2 {$WARNINGS MAYBE} M3 {$WARNINGS DEFAULT} M4 ' +
    '{$WARNINGS} M5 {$WARNINGS OFF junk} M6 {$WARNINGS ON} ' +
    '{$HINTS OFF,WARNINGS OFF} M7');
  Ok('$WARNINGS: the forms dcc rejects, and trailing text [' + Marks(LPre) +
    ']', Marks(LPre) = 'WWWWW-W');
  LPre := PP('M1 {$HINTS OFF} M2 {$HINTS ON} M3 {$HINTS ERROR} M4 {$HINTS +} M5 ' +
    '{$HINTS} M6 {$HINTS DEFAULT} M7 {$WARNINGS OFF} M8 {$hints off} M9');
  // A $HINTS dcc refuses switches the hints OFF (dcc64 and dcc32 37.0,
  // 2026-12-01: warnbreadth m5_h1 .. m5_h9) - a refused $WARNINGS changes
  // nothing, above.
  Ok('$HINTS: ON / OFF, a refused one is OFF, independent of $WARNINGS [' +
    Marks(LPre, 'H2164') + ']', Marks(LPre, 'H2164') = 'H-H------');
  // The position rule: a directive before the token counts, one after it
  // does not; with no token between them the order of the directives does.
  LPre := PP('{$WARN SYMBOL_DEPRECATED OFF}{$WARN SYMBOL_DEPRECATED ON} M1 ' +
    '{$WARN SYMBOL_DEPRECATED ON}{$WARN SYMBOL_DEPRECATED OFF} M2 M3');
  Ok('position: the last directive before the token decides [' + Marks(LPre) +
    ']', Marks(LPre) = 'W--');
  // A dead branch changes nothing.
  LPre := PP('{$IFDEF NOPE}{$WARNINGS OFF}{$HINTS OFF}{$ENDIF} M1 ' +
    '{$IFNDEF NOPE}{$WARN SYMBOL_DEPRECATED OFF}{$ENDIF} M2');
  Ok('dead branch: its directives are not read [' + Marks(LPre) + ']',
    (Marks(LPre) = 'W-') and (Marks(LPre, 'H2164') = 'HH'));
  // A switch written in a routine body holds past its end; the next unit
  // starts from the start state again.
  LPre := PP('procedure P; begin {$WARNINGS OFF} end; M1');
  Ok('scope: no block ends a directive', Marks(LPre) = '-');
  LPre := PP('M1');
  Ok('scope: the next unit starts from the start state', (Marks(LPre) = 'W')
    and (LPre.WarnRefs = nil));
  // DEFAULT is the state the unit started in - the command line's.
  LStart := PasStartOptState(['-W-SYMBOL_DEPRECATED', '-W^SYMBOL_PLATFORM',
    '-H-']);
  GPP.StartState := LStart;
  LPre := PP('M1 {$WARN SYMBOL_DEPRECATED ON} {$WARN SYMBOL_PLATFORM OFF} M2 ' +
    '{$WARN SYMBOL_DEPRECATED DEFAULT} {$WARN SYMBOL_PLATFORM DEFAULT} M3');
  Ok('start state: the command line is where the unit starts, a directive ' +
    'overrides it, DEFAULT goes back to it [' + Marks(LPre) + '/' +
    Marks(LPre, 'W1002') + ']', (Marks(LPre) = '-W-') and
    (Marks(LPre, 'W1002') = 'E-E') and (Marks(LPre, 'H2164') = '---') and
    PasSameWarnSettings(LPre.WarnStart, LStart.Warn));
  GPP.StartState := PasStartOptState(['-W-']);
  LPre := PP('M1 {$WARN SYMBOL_DEPRECATED ON} M2 {$WARNINGS ON} M3');
  Ok('start state: -W- is overridden by $WARNINGS ON alone [' + Marks(LPre) +
    ']', Marks(LPre) = '--W');
  GPP.StartState := PasStartOptState([]);
end;

procedure TestPushPop;
var
  LPre: TPasPreprocessed;
begin
  GPP.StartState := PasStartOptState([]);
  LPre := PP('{$PUSHOPT}{$WARN SYMBOL_DEPRECATED OFF} M1 {$POPOPT} M2 ' +
    '{$PUSHOPT}{$WARNINGS OFF} M3 {$POPOPT} M4 ' +
    '{$PUSHOPT}{$WARN SYMBOL_DEPRECATED ERROR}{$PUSHOPT}' +
    '{$WARN SYMBOL_DEPRECATED OFF} M5 {$POPOPT} M6 {$POPOPT} M7');
  Ok('PUSHOPT/POPOPT: the per-id and the warnings state come back, nested [' +
    Marks(LPre) + ']', Marks(LPre) = '-W-W-EW');
  LPre := PP('{$PUSHOPT}{$HINTS OFF} M1 {$POPOPT} M2');
  Ok('PUSHOPT/POPOPT: the hints state too', Marks(LPre, 'H2164') = '-H');
  LPre := PP('{$PUSHOPT}{$R+}{$POPOPT} M1');
  Ok('PUSHOPT/POPOPT: no journal row when the state did not move',
    (LPre.WarnRefs = nil) and (Marks(LPre) = 'W'));
  LPre := PP('{$WARNINGS OFF}{$POPOPT} M1');
  Ok('POPOPT with nothing pushed restores nothing', Marks(LPre) = '-');
  Ok('POPOPT with nothing pushed: the row knows the state it was read in',
    (Length(LPre.Diagnostics) = 1) and
    (LPre.Diagnostics[0].Code = ppPopWithoutPush) and
    (LPre.Diagnostics[0].WarnSeq = 1) and
    (LPre.WarnAfter(LPre.Diagnostics[0].WarnSeq).Warnings = wsOff));
end;

procedure TestIncludes;
var
  LDir: string;
  LSM: TPasSourceManager;
  LDefs: TPasDefines;
  LPP: TPasPreprocessor;
  LPre: TPasPreprocessed;
begin
  LDir := FreshDir('pastree_warn_inc');
  TFile.WriteAllText(TPath.Combine(LDir, 'off.inc'),
    '{$WARN SYMBOL_DEPRECATED OFF}'#10'{$HINTS OFF}'#10'{$PUSHOPT}'#10);
  TFile.WriteAllText(TPath.Combine(LDir, 'U.pas'),
    'M1'#10'{$I off.inc}'#10'M2'#10'{$WARN SYMBOL_DEPRECATED ERROR}'#10 +
    '{$POPOPT}'#10'M3'#10);
  LSM := TPasSourceManager.Create([LDir]);
  LDefs := TPasDefines.Create;
  LPP := TPasPreprocessor.Create(LSM, LDefs);
  try
    LPre := LPP.Process(TPath.Combine(LDir, 'U.pas'));
    Ok('include: its directives hold in the includer after it, its PUSHOPT ' +
      'pairs with the includer''s POPOPT [' + Marks(LPre) + '/' +
      Marks(LPre, 'H2164') + ']', (Marks(LPre) = 'W--') and
      (Marks(LPre, 'H2164') = 'H--'));
    Ok('include: the journal rows name the include file',
      (Length(LPre.WarnRefs) >= 2) and (LPre.WarnRefs[0].FileId = 1) and
      (LPre.WarnRefs[High(LPre.WarnRefs)].FileId = 0));
  finally
    LPP.Free;
    LDefs.Free;
    LSM.Free;
  end;
end;

procedure TestMessages;
var
  LPre: TPasPreprocessed;
  LKinds, LTexts: string;
  LIdx: Integer;
begin
  GPP.StartState := PasStartOptState([]);
  LPre := PP('{$MESSAGE ''plain''}{$MESSAGE HINT ''h''}{$MESSAGE WARN ''w''}' +
    '{$MESSAGE ERROR ''e''}{$MESSAGE FATAL ''f''}{$message warn''x''}' +
    '{$MESSAGE Hint ''it''''s''}{$MESSAGE ''a'' ''b''}{$MESSAGE ''a'' + ''b''}' +
    '{$MESSAGE WARN ''abc'' junk}' +
    // rejected by dcc (E1030): recorded as nothing
    '{$MESSAGE WARNING ''bad''}{$MESSAGE HINT}{$MESSAGE HINT unquoted}' +
    '{$MESSAGE}{$IFDEF NOPE}{$MESSAGE ''dead''}{$ENDIF}');
  LKinds := '';
  LTexts := '';
  for LIdx := 0 to High(LPre.Messages) do
  begin
    LKinds := LKinds + 'HWEF'[Ord(LPre.Messages[LIdx].Kind) + 1];
    LTexts := LTexts + LPre.Messages[LIdx].Text + '|';
  end;
  Ok('$MESSAGE: the kind words, none is a hint [' + LKinds + ']',
    LKinds = 'HHWEFWHHHW');
  Ok('$MESSAGE: one literal, a doubled quote, the rest ignored [' + LTexts +
    ']', LTexts = 'plain|h|w|e|f|x|it''s|a|a|abc|');
  LPre := PP('{$MESSAGE ''m0''}{$HINTS OFF}{$MESSAGE ''m1''}' +
    '{$WARN MESSAGE_DIRECTIVE ERROR}{$MESSAGE WARN ''m2''}');
  Ok('$MESSAGE: each knows the state it was read in',
    (Length(LPre.Messages) = 3) and (LPre.Messages[0].WarnSeq = 0) and
    (LPre.Messages[1].WarnSeq = 1) and (LPre.Messages[2].WarnSeq = 2) and
    LPre.WarnAfter(0).Hints and not LPre.WarnAfter(1).Hints and
    (LPre.WarnAfter(2).Id(PAS_WARN_ID_MESSAGE_DIRECTIVE) = wsError));
end;

{ ---- the project: the option off and on ---- }

var
  GProj: TPasSemaProject;

function ModelByName(const ANameLower: string): TPasSemaModel;
begin
  Result := nil;
  for var LId := 0 to GProj.ModelCount - 1 do
    if GProj.Model(LId).UnitNameLower = ANameLower then
      Exit(GProj.Model(LId));
end;

// Every row of the model's whose code is a hint's or a warning's, or one
// raised to an error (E10xx / E12xx), or a $MESSAGE's - `line:Code` in line
// order, a `!` after a row whose Severity is svError and a `?` after a hint.
function Rows(AModel: TPasSemaModel): string;
var
  LKeys: TStringList;
  LCode, LKey: string;
  LIdx: Integer;
begin
  if AModel = nil then
    Exit('<no model>');
  LKeys := TStringList.Create;
  try
    for LIdx := 0 to High(AModel.Diags) do
    begin
      LCode := AModel.Diags[LIdx].Code;
      if (Length(LCode) <> 5) or not CharInSet(LCode[1], ['W', 'H', 'E', 'F']) or
         not ((LCode[2] = '1') or (LCode[1] = 'H')) then
        Continue;
      LKey := Format('%.4d:%s', [AModel.Diags[LIdx].Line, LCode]);
      case AModel.Diags[LIdx].Severity of
        svError: LKey := LKey + '!';
        svHint: LKey := LKey + '?';
      end;
      LKeys.Add(LKey);
    end;
    LKeys.Sort;
    Result := '';
    for LKey in LKeys do
      Result := Result + IntToStr(StrToInt(Copy(LKey, 1, 4))) +
        Copy(LKey, 5, MaxInt) + ' ';
    Result := Trim(Result);
  finally
    LKeys.Free;
  end;
end;

const
  SYSTEM_STUB =
    'unit System;'#10'interface'#10'type'#10'  TObject = class end;'#10 +
    '  TCustomAttribute = class(TObject) end;'#10 +
    'implementation'#10'end.'#10;

  // The three warnings older than the option, each under a directive that
  // silences it, raises it or leaves it alone - and $MESSAGE.
  UNIT_A =
    'unit UA;'#10 +                                         // 1
    'interface'#10 +                                        // 2
    'type'#10 +                                             // 3
    '  [Zork]'#10 +                                         // 4  W1074
    '  T1 = class end;'#10 +                                // 5
    '  {$WARN UNKNOWN_CUSTOM_ATTRIBUTE OFF}'#10 +           // 6
    '  [Zork]'#10 +                                         // 7  W1025
    '  T2 = class end;'#10 +                                // 8
    '  {$WARN UNSUPPORTED_CONSTRUCT ERROR}'#10 +            // 9
    '  [Zork]'#10 +                                         // 10 E1025
    '  T3 = class end;'#10 +                                // 11
    '  {$WARN UNSUPPORTED_CONSTRUCT OFF}'#10 +              // 12
    '  [Zork]'#10 +                                         // 13 -
    '  T4 = class end;'#10 +                                // 14
    '  {$WARN UNKNOWN_CUSTOM_ATTRIBUTE ERROR}'#10 +         // 15
    '  [Zork]'#10 +                                         // 16 E1074
    '  T5 = class end;'#10 +                                // 17
    '  {$WARNINGS OFF}'#10 +                                // 18
    '  [Zork]'#10 +                                         // 19 -
    '  T6 = class end;'#10 +                                // 20
    '  {$WARNINGS ON}'#10 +                                 // 21
    '  {$WARN UNKNOWN_CUSTOM_ATTRIBUTE DEFAULT}'#10 +       // 22
    '  {$WARN UNKNOWN_CUSTOM_ATTRIBUTE OFF} [ {$WARN UNKNOWN_CUSTOM_ATTRIBUTE ON} Zork]'#10 + // 23
    '  T7 = class end;'#10 +                                // 24
    'implementation'#10 +                                   // 25
    '{$POPOPT}'#10 +                                        // 26 W1078
    '{$WARNINGS OFF}'#10 +                                  // 27
    '{$POPOPT}'#10 +                                        // 28 -
    '{$WARNINGS ERROR}'#10 +                                // 29
    '{$POPOPT}'#10 +                                        // 30 E1078
    '{$WARNINGS ON}'#10 +                                   // 31
    '{$MESSAGE ''plain''}'#10 +                             // 32 H1054
    '{$MESSAGE WARN ''w''}'#10 +                            // 33 W1054
    '{$HINTS OFF}{$MESSAGE HINT ''h off''}{$HINTS ON}'#10 + // 34 -
    '{$WARN MESSAGE_DIRECTIVE OFF}{$MESSAGE ''id off''}{$MESSAGE WARN ''id off''}'#10 + // 35 -
    '{$WARN MESSAGE_DIRECTIVE ERROR}{$MESSAGE WARN ''id err''}{$MESSAGE HINT ''still a hint''}'#10 + // 36 E1054 H1054
    '{$WARN MESSAGE_DIRECTIVE ON}{$MESSAGE ERROR ''e''}'#10 + // 37 E1054
    'end.'#10 +                                             // 38
    'trailing text'#10;                                     // 39 W1011

  // The settings of one unit do not reach the next; a program's do not
  // reach its units.
  UNIT_B =
    'unit UB;'#10'interface'#10'type'#10 +
    '  [Zork]'#10 +                                         // 4 W1074
    '  T1 = class end;'#10 +
    'implementation'#10'end.'#10 +
    'text'#10;                                              // 8 W1011

  UNIT_C =
    'unit UC;'#10'interface'#10'implementation'#10 +
    '{$WARN GARBAGE OFF}'#10 +
    'end.'#10 +
    'text'#10;                                              // 6 -

  UNIT_D =
    'unit UD;'#10'interface'#10'implementation'#10 +
    '{$WARN GARBAGE ERROR}'#10 +
    'end.'#10 +
    '{$WARN GARBAGE OFF} text'#10;                          // 6 E1011: the
                                                            // directive is
                                                            // the text
  PROGRAM_P =
    'program P;'#10 +
    '{$WARNINGS OFF}{$HINTS OFF}'#10 +
    'uses UA, UB, UC, UD;'#10 +
    'type'#10 +
    '  [Zork]'#10 +                                         // 5 -
    '  TP = class end;'#10 +
    'begin'#10'end.'#10;

procedure AnalyzeFixture(const ADirName: string; AReport: TPasReportOptions;
  const ASwitches: array of string);
var
  LDir: string;
begin
  LDir := FreshDir(ADirName);
  TFile.WriteAllText(TPath.Combine(LDir, 'System.pas'), SYSTEM_STUB);
  TFile.WriteAllText(TPath.Combine(LDir, 'UA.pas'), UNIT_A);
  TFile.WriteAllText(TPath.Combine(LDir, 'UB.pas'), UNIT_B);
  TFile.WriteAllText(TPath.Combine(LDir, 'UC.pas'), UNIT_C);
  TFile.WriteAllText(TPath.Combine(LDir, 'UD.pas'), UNIT_D);
  TFile.WriteAllText(TPath.Combine(LDir, 'P.dpr'), PROGRAM_P);
  GProj := TPasSemaProject.Create(pfWin64, [LDir], []);
  GProj.SwitchStart := PasStartOptState(ASwitches);
  GProj.ReportOptions := AReport;
  GProj.AnalyzeProject(TPath.Combine(LDir, 'P.dpr'));
end;

procedure TestProject;
var
  LM: TPasSemaModel;
  LIdx: Integer;
  LSev: TPasSeverity;
  LOffA, LOffB, LOffC, LOffD, LOffP: string;
  LLabels: string;
begin
  // ---- the option off: what the library always reported ----
  AnalyzeFixture('pastree_warn_off', [], []);
  try
    Ok('off: no option by default', GProj.ReportOptions = []);
    LOffA := Rows(ModelByName('ua'));
    LOffB := Rows(ModelByName('ub'));
    LOffC := Rows(ModelByName('uc'));
    LOffD := Rows(ModelByName('ud'));
    LOffP := Rows(ModelByName('p'));
    Ok('off: W1074, W1078 and W1011 whatever the directives say, no ' +
      '$MESSAGE, nothing raised to an error [' + LOffA + ']', LOffA =
      '4:W1074 7:W1074 10:W1074 13:W1074 16:W1074 19:W1074 23:W1074 ' +
      '26:W1078 28:W1078 30:W1078 39:W1011');
    Ok('off: the other units [' + LOffB + '|' + LOffC + '|' + LOffD + '|' +
      LOffP + ']', (LOffB = '4:W1074 8:W1011') and (LOffC = '6:W1011') and
      (LOffD = '6:W1011') and (LOffP = '5:W1074'));
    LM := ModelByName('ua');
    Ok('off: the query answers no for a hint and a warning, yes for an error',
      not LM.ReportsAt(0, 'W1000', LSev) and not LM.ReportsAt(0, 'H2164', LSev)
      and LM.ReportsAt(0, 'E2003', LSev) and (LSev = svError));
    LLabels := '';
    for LIdx := 0 to High(LM.Diags) do
      if LM.Diags[LIdx].Code = 'W1011' then
        LLabels := Format('%d %s %s', [Ord(LM.Diags[LIdx].Severity),
          DiagSeverityLabel(LM.Diags[LIdx].Code),
          DiagSeverityLabel(LM.Diags[LIdx])]);
    Ok('off: a warning row carries svWarning and both labels say Warning [' +
      LLabels + ']', LLabels = Format('%d Warning Warning', [Ord(svWarning)]));
  finally
    FreeAndNil(GProj);
  end;
  // The settings alone change nothing while the option is off.
  AnalyzeFixture('pastree_warn_off2', [], ['-W-', '-H-',
    '-W^UNKNOWN_CUSTOM_ATTRIBUTE']);
  try
    Ok('off: the project''s switches change nothing either',
      (Rows(ModelByName('ua')) = LOffA) and (Rows(ModelByName('ub')) = LOffB)
      and (Rows(ModelByName('uc')) = LOffC) and
      (Rows(ModelByName('ud')) = LOffD) and (Rows(ModelByName('p')) = LOffP));
  finally
    FreeAndNil(GProj);
  end;

  // ---- both on ----
  AnalyzeFixture('pastree_warn_on', [roHints, roWarnings], []);
  try
    LM := ModelByName('ua');
    Ok('on: each row answers to the state at its place - off, raised to an ' +
      'error, W1025 where W1074 is off [' + Rows(LM) + ']', Rows(LM) =
      '4:W1074 7:W1025 10:E1025! 16:E1074! 23:W1074 26:W1078 30:E1078! ' +
      '32:H1054? 33:W1054 36:E1054! 36:H1054? 37:E1054! 39:W1011');
    LLabels := '';
    for var LLine in [16, 32] do
      for LIdx := 0 to High(LM.Diags) do
        if LM.Diags[LIdx].Line = LLine then
          LLabels := LLabels + Format('%s|%s|%s ', [LM.Diags[LIdx].Msg,
            DiagSeverityLabel(LM.Diags[LIdx].Code),
            DiagSeverityLabel(LM.Diags[LIdx])]);
    Ok('on: a raised warning reads as dcc prints it and is labelled Error, ' +
      'a hint Hint [' + LLabels + ']', LLabels =
      'E1074 Unknown custom attribute|Error|Error H1054 plain|Warning|Hint ');
    Ok('on: a unit''s last state does not reach the next unit [' +
      Rows(ModelByName('ub')) + ']', Rows(ModelByName('ub')) =
      '4:W1074 8:W1011');
    Ok('on: GARBAGE off, and as an error - a directive that is the text ' +
      'itself is not read yet [' + Rows(ModelByName('uc')) + '|' +
      Rows(ModelByName('ud')) + ']', (Rows(ModelByName('uc')) = '') and
      (Rows(ModelByName('ud')) = '6:E1011!'));
    Ok('on: the program''s directives silence the program alone',
      Rows(ModelByName('p')) = '');
    // The query by position, the one a checker asks.
    Ok('on: the query - on at the unit''s first token, off after ' +
      '$WARNINGS OFF, an error under $WARNINGS ERROR',
      LM.ReportsAt(0, 'W1000', LSev) and (LSev = svWarning) and
      LM.ReportsAt(0, 'H2164', LSev) and (LSev = svHint) and
      not LM.ReportsAt(TokOf(LM.Tree.Source, 'T6'), 'W1000', LSev) and
      LM.ReportsAt(TokOf(LM.Tree.Source, 'T6'), 'H2164', LSev) and
      LM.ReportsAt(TokOf(LM.Tree.Source, 'T5'), 'W1074', LSev) and
      (LSev = svError) and
      LM.ReportsAt(TokOf(LM.Tree.Source, 'T5'), 'W1000', LSev) and
      (LSev = svWarning));
  finally
    FreeAndNil(GProj);
  end;

  // ---- one of the two ----
  AnalyzeFixture('pastree_warn_hints', [roHints], []);
  try
    LM := ModelByName('ua');
    Ok('hints only: the old three as with the option off, the hints of ' +
      '$MESSAGE, its errors [' + Rows(LM) + ']', Rows(LM) =
      '4:W1074 7:W1074 10:W1074 13:W1074 16:W1074 19:W1074 23:W1074 ' +
      '26:W1078 28:W1078 30:W1078 32:H1054? 36:H1054? 37:E1054! 39:W1011');
  finally
    FreeAndNil(GProj);
  end;
  AnalyzeFixture('pastree_warn_warns', [roWarnings], []);
  try
    LM := ModelByName('ua');
    Ok('warnings only: no hint [' + Rows(LM) + ']', Rows(LM) =
      '4:W1074 7:W1025 10:E1025! 16:E1074! 23:W1074 26:W1078 30:E1078! ' +
      '33:W1054 36:E1054! 37:E1054! 39:W1011');
  finally
    FreeAndNil(GProj);
  end;

  // ---- the project's settings: every unit's start state ----
  AnalyzeFixture('pastree_warn_proj', [roHints, roWarnings],
    ['-W^', '-H-', '-W-POPOPT_WITH_NO_MATCHING']);
  try
    LM := ModelByName('ua');
    Ok('project switches: -W^ raises, -H- silences, -W-ID silences, until ' +
      'a directive says otherwise [' + Rows(LM) + ']', Rows(LM) =
      '4:E1074! 7:E1025! 10:E1025! 16:E1074! 23:W1074 33:W1054 36:E1054! ' +
      '36:H1054? 37:E1054! 39:W1011');
    Ok('project switches: the other units start from them too [' +
      Rows(ModelByName('ub')) + ']', Rows(ModelByName('ub')) =
      '4:E1074! 8:E1011!');
  finally
    FreeAndNil(GProj);
  end;
  AnalyzeFixture('pastree_warn_proj2', [roHints, roWarnings],
    ['-W-UNKNOWN_CUSTOM_ATTRIBUTE', '-W-GARBAGE']);
  try
    Ok('project switches: DEFAULT goes back to the project''s state [' +
      Rows(ModelByName('ua')) + ']', Rows(ModelByName('ua')) =
      '4:W1025 7:W1025 10:E1025! 16:E1074! 23:W1074 26:W1078 30:E1078! ' +
      '32:H1054? 33:W1054 36:E1054! 36:H1054? 37:E1054!');
  finally
    FreeAndNil(GProj);
  end;
end;

{ The module path (an edit re-analyzed in place): an edit that changes a
  directive and no token still changes what the unit reports. }
procedure TestModulePath;
var
  LDir, LFile: string;
  LAccepted: Boolean;
begin
  LDir := FreshDir('pastree_warn_module');
  TFile.WriteAllText(TPath.Combine(LDir, 'System.pas'), SYSTEM_STUB);
  LFile := TPath.Combine(LDir, 'UM.pas');
  TFile.WriteAllText(LFile,
    'unit UM;'#10'interface'#10'implementation'#10 +
    '{$MESSAGE WARN ''m''}'#10'end.'#10'text'#10);
  TFile.WriteAllText(TPath.Combine(LDir, 'P.dpr'),
    'program P;'#10'uses UM;'#10'begin'#10'end.'#10);
  GProj := TPasSemaProject.Create(pfWin64, [LDir], []);
  try
    GProj.ReportOptions := [roHints, roWarnings];
    GProj.AnalyzeProject(TPath.Combine(LDir, 'P.dpr'));
    Ok('module: before the edit [' + Rows(ModelByName('um')) + ']',
      Rows(ModelByName('um')) = '4:W1054 6:W1011');
    GProj.SetBuffer(LFile,
      'unit UM;'#10'interface'#10'implementation'#10 +
      '{$WARNINGS ERROR}{$MESSAGE WARN ''m''}{$WARN GARBAGE OFF}'#10 +
      'end.'#10'text'#10, 1);
    LAccepted := GProj.AnalyzeModuleOnly(LFile);
    if not LAccepted then
      GProj.AnalyzeProject(TPath.Combine(LDir, 'P.dpr'));
    Ok('module: a directive-only edit changes the rows [' +
      Rows(ModelByName('um')) + ']', Rows(ModelByName('um')) = '4:E1054!');
    Ok('module: ...and the module path took it', LAccepted);
  finally
    FreeAndNil(GProj);
  end;
end;

{ A parse donor is a project's streams handed to another: a stream carries
  the state it started in, so a project that reports warnings refuses a donor
  that started elsewhere - and one that does not report them never asks. }
procedure TestDonorGate;
var
  LDir: string;
  LDonor, LProj: TPasSemaProject;

  function NewProject(AReport: TPasReportOptions;
    const ASwitches: array of string): TPasSemaProject;
  begin
    Result := TPasSemaProject.Create(pfWin64, [LDir], []);
    Result.SwitchStart := PasStartOptState(ASwitches);
    Result.ReportOptions := AReport;
  end;

begin
  LDir := FreshDir('pastree_warn_donor');
  TFile.WriteAllText(TPath.Combine(LDir, 'System.pas'), SYSTEM_STUB);
  TFile.WriteAllText(TPath.Combine(LDir, 'P.dpr'), 'program P;'#10'begin'#10'end.'#10);
  LDonor := NewProject([], ['-W-GARBAGE']);
  try
    LDonor.AnalyzeProject(TPath.Combine(LDir, 'P.dpr'));
    LProj := NewProject([], []);
    try
      Ok('donor: with the option off the warning switches do not matter',
        LProj.AdoptParseDonor(LDonor));
    finally
      LProj.Free;
    end;
    LProj := NewProject([roWarnings], []);
    try
      Ok('donor: a project that reports refuses another start state',
        not LProj.AdoptParseDonor(LDonor));
    finally
      LProj.Free;
    end;
    LProj := NewProject([roWarnings], ['-W-GARBAGE']);
    try
      Ok('donor: ...and takes the same one', LProj.AdoptParseDonor(LDonor));
    finally
      LProj.Free;
    end;
  finally
    LDonor.Free;
  end;
end;

{ Past a unit's first error: dcc says no routine-end message of a body that
  ends at or past it (DccErrorCut); by default such a body is judged like any
  other and the first PAS_ROWS_PAST_ERROR of its rows are said - an editor
  nearly always holds an error somewhere. }
procedure TestPastError;
const
  UNIT_E =
    'unit UE;'#10'interface'#10'implementation'#10 +                    // 1 - 3
    'procedure A; var X: Integer; begin end;'#10 +                      // 4
    'procedure B; const K = MaxInt + 1; begin end;'#10 +                // 5
    'procedure C; var V1, V2, V3, V4, V5, V6, V7, V8, V9, V10, V11, ' +
    'V12, I: Integer; begin if I > 0 then ; end;'#10 +                  // 6
    'procedure D; var Y: Integer; begin end;'#10 +                      // 7
    'end.'#10;
var
  LDir, LRows: string;

  function CountOf(const ASub, AText: string): Integer;
  var
    LAt: Integer;
  begin
    Result := 0;
    LAt := Pos(ASub, AText);
    while LAt > 0 do
    begin
      Inc(Result);
      LAt := Pos(ASub, AText, LAt + Length(ASub));
    end;
  end;

  procedure Analyze(ACut: Boolean);
  begin
    GProj := TPasSemaProject.Create(pfWin64, [LDir], []);
    GProj.ReportOptions := [roHints, roWarnings];
    GProj.DccErrorCut := ACut;
    GProj.AnalyzeProject(TPath.Combine(LDir, 'P.dpr'));
    LRows := ' ' + Rows(ModelByName('ue')) + ' ';
  end;

begin
  LDir := FreshDir('pastree_warn_pasterr');
  TFile.WriteAllText(TPath.Combine(LDir, 'System.pas'), SYSTEM_STUB);
  TFile.WriteAllText(TPath.Combine(LDir, 'UE.pas'), UNIT_E);
  TFile.WriteAllText(TPath.Combine(LDir, 'P.dpr'),
    'program P;'#10'uses UE;'#10'begin'#10'end.'#10);
  try
    Analyze(False);
    Ok('past error: a body before it is judged [' + LRows + ']',
      CountOf(' 4:H2164?', LRows) = 1);
    Ok('past error: a body past it is judged, ten rows of its thirteen [' +
      IntToStr(CountOf(' 6:', LRows)) + ']',
      CountOf(' 6:', LRows) = PAS_ROWS_PAST_ERROR);
    Ok('past error: the cap is a body''s own', CountOf(' 7:H2164?', LRows) = 1);
    FreeAndNil(GProj);
    Analyze(True);
    Ok('past error, dcc''s cut-off: the body before it [' + LRows + ']',
      CountOf(' 4:H2164?', LRows) = 1);
    Ok('past error, dcc''s cut-off: nothing past it',
      (CountOf(' 6:', LRows) = 0) and (CountOf(' 7:', LRows) = 0));
  finally
    FreeAndNil(GProj);
  end;
end;

begin
  GCounter.Init;
  try
    TestIdTable;
    TestVerdict;
    TestSwitches;
    TestDProj;
    GSM := TPasSourceManager.Create([]);
    GDefs := TPasDefines.Create;
    GPP := TPasPreprocessor.Create(GSM, GDefs);
    try
      TestDirectives;
      TestPushPop;
      TestMessages;
    finally
      GPP.Free;
      GDefs.Free;
      GSM.Free;
    end;
    TestIncludes;
    TestProject;
    TestModulePath;
    TestDonorGate;
    TestPastError;
  except
    on E: Exception do
    begin
      Writeln('EXCEPTION ', E.ClassName, ': ', E.Message);
      GCounter.Ok('no exception', False);
    end;
  end;
  if GCounter.Finish('WarningsSmoke') then
    ExitCode := 1;
end.
