program TailWarnSmoke;

{
  The last batch of dcc's hints and warnings (spec 6.4.1, 13.1.4, 4.10,
  9.1.3, 1.3.4, 1.3.6): H2443 / H2445 (a call of an inline routine that is not
  expanded), W1075 (an array property over an inherited one with another
  whole-number index), W1076 / W1077 / W1048 (casts between pointers and
  whole numbers, off by default), W1046 (a variant record, off by default),
  W1079 (a $PUSHOPT left open) and E1030 for a hints / warnings directive
  dcc refuses.

  The cases are DATA: fixtures\tailwarn\probes.txt holds the probe programs
  and the rows dcc 37.0 printed for them (local/warnings/probe-b7, generated
  by its mkfix.js from the compiler's own log). A probe named *_dcc32 holds
  dcc32's rows and is analyzed for Win32, the others dcc64's for Win64. Every
  row of the batch's codes must be dcc's: file, line, code and text; a row
  dcc prints twice counts once.
}

{$APPTYPE CONSOLE}

uses
  Winapi.Windows,
  System.SysUtils,
  System.StrUtils,
  System.Classes,
  System.IOUtils,
  System.Generics.Collections,
  PasTree.Types in '..\source\PasTree.Types.pas',
  PasTree.Warnings in '..\source\PasTree.Warnings.pas',
  PasTree.Lexer in '..\source\PasTree.Lexer.pas',
  PasTree.SourceManager in '..\source\PasTree.SourceManager.pas',
  PasTree.Preprocessor in '..\source\PasTree.Preprocessor.pas',
  PasTree.Platforms in '..\source\PasTree.Platforms.pas',
  PasTree.Ast in '..\source\PasTree.Ast.pas',
  PasTree.Parser in '..\source\PasTree.Parser.pas',
  PasTree.Sema.Diagnostics in '..\source\PasTree.Sema.Diagnostics.pas',
  PasTree.Sema.Model in '..\source\PasTree.Sema.Model.pas',
  PasTree.Sema.Project in '..\source\PasTree.Sema.Project.pas',
  PasTree.TestKit in 'PasTree.TestKit.pas';

type
  TProbe = record
    Name: string;
    Rtl: Boolean;
    Switches: TArray<string>;   // dcc's own, `-W+EXPLICIT_STRING_CAST`
    CodePage: Cardinal;         // dcc's --codepage (0: none given)
    Files: TArray<TPair<string, string>>;   // name, text; the first is the root
    Rows: TArray<string>;                   // `file(line) code message`
  end;

var
  GCounter: TPasSuiteCounter;
  GProbes: TArray<TProbe>;
  GDir: string;

procedure Ok(const AName: string; ACond: Boolean);
begin
  GCounter.Ok(AName, ACond);
end;

function FreshDir(const AName: string): string;
begin
  Result := TPath.Combine(GDir, AName);
  if TDirectory.Exists(Result) then
    TDirectory.Delete(Result, True);
  TDirectory.CreateDirectory(Result);
end;

function StudioRoot: string;
begin
  Result := ExcludeTrailingPathDelimiter(GetEnvironmentVariable('BDS'));
  if Result = '' then
    Result := 'C:\Program Files (x86)\Embarcadero\Studio\37.0';
end;

function RtlDirs: TArray<string>;
begin
  Result := [StudioRoot + '\source\rtl\sys', StudioRoot + '\source\rtl\common',
    StudioRoot + '\source\rtl\win'];
end;

procedure LoadProbes(const AFile: string);
var
  LLine, LText, LFileName, LHead, LWord: string;
  LCur: Integer;

  procedure CloseFile;
  begin
    if (LCur >= 0) and (LFileName <> '') then
      GProbes[LCur].Files := GProbes[LCur].Files +
        [TPair<string, string>.Create(LFileName, LText)];
    LFileName := '';
    LText := '';
  end;

begin
  LCur := -1;
  LFileName := '';
  LText := '';
  for LLine in TFile.ReadAllText(AFile).Replace(#13#10, #10).Split([#10]) do
  begin
    if LLine.StartsWith('### ') then
    begin
      CloseFile;
      SetLength(GProbes, Length(GProbes) + 1);
      LCur := High(GProbes);
      LHead := Copy(LLine, 5, MaxInt).Trim;
      GProbes[LCur].Name := '';
      for LWord in LHead.Split([' '], TStringSplitOptions.ExcludeEmpty) do
        if GProbes[LCur].Name = '' then
          GProbes[LCur].Name := LWord
        else if LWord = 'rtl' then
          GProbes[LCur].Rtl := True
        else if LWord.StartsWith('cp=') then
          GProbes[LCur].CodePage := Cardinal(StrToIntDef(Copy(LWord, 4, MaxInt), 0))
        else
          GProbes[LCur].Switches := GProbes[LCur].Switches + [LWord];
    end
    else if LLine.StartsWith('@@ ') then
    begin
      CloseFile;
      LFileName := Copy(LLine, 4, MaxInt).Trim;
    end
    else if LLine.StartsWith('== ') then
    begin
      CloseFile;
      if LCur >= 0 then
        GProbes[LCur].Rows := GProbes[LCur].Rows + [Copy(LLine, 4, MaxInt)];
    end
    else if LFileName <> '' then
      LText := LText + LLine + #13#10
    else if (LCur < 0) or LLine.StartsWith(';') or (LLine = '') then
      Continue;
  end;
  CloseFile;
end;

procedure WriteProbe(const AProbe: TProbe; const ADir: string);
var
  LPair: TPair<string, string>;
  LPath: string;
begin
  for LPair in AProbe.Files do
  begin
    LPath := TPath.Combine(ADir, LPair.Key.Replace('/', '\'));
    TDirectory.CreateDirectory(ExtractFilePath(LPath));
    TFile.WriteAllText(LPath, LPair.Value, TEncoding.ANSI);
  end;
end;

function IsBatchCode(const ACode: string; out ARow: string): Boolean;
var
  LNum: Integer;
begin
  Result := False;
  ARow := ACode;
  if (Length(ACode) <> 5) or not CharInSet(ACode[1], ['W', 'E', 'H']) or
     not TryStrToInt(Copy(ACode, 2, 4), LNum) then
    Exit;
  case LNum of
    2443, 2445:
      Result := ACode[1] = 'H';
    1008, 1046, 1047, 1048, 1066, 1075, 1076, 1077, 1079:
      begin
        Result := True;
        ARow := 'W' + Copy(ACode, 2, 4);
      end;
  end;
end;

// Every row of the batch's codes, `file(line) code message`, sorted and
// each once; AOnlyFile (lower case, '' = all) narrows to one file. A row
// raised to an error ends in ` !`.
function ProjectRows(AProj: TPasSemaProject; const AOnlyFile: string): TArray<string>;
var
  LSet: TDictionary<string, Byte>;
  LId, LIdx: Integer;
  LM: TPasSemaModel;
  LFile, LCode, LRow: string;
begin
  LSet := TDictionary<string, Byte>.Create;
  try
    for LId := 0 to AProj.ModelCount - 1 do
    begin
      LM := AProj.Model(LId);
      if LM = nil then
        Continue;
      for LIdx := 0 to High(LM.Diags) do
      begin
        if not IsBatchCode(LM.Diags[LIdx].Code, LCode) then
          Continue;
        if (LM.Diags[LIdx].FileId >= 0) and
           (LM.Diags[LIdx].FileId <= High(LM.Tree.Source.FileNames)) then
          LFile := LM.Tree.Source.FileNames[LM.Diags[LIdx].FileId]
        else
          LFile := AProj.ModelFile(LId);
        LFile := ExtractFileName(LFile);
        if (AOnlyFile <> '') and (LowerCase(LFile) <> AOnlyFile) then
          Continue;
        // The message carries its code first, a raised one dcc's E.
        LRow := Format('%s(%d) %s %s', [LFile, LM.Diags[LIdx].Line, LCode,
          Copy(LM.Diags[LIdx].Msg, 7, MaxInt)]);
        if (LM.Diags[LIdx].Severity = svError) and (LCode[1] = 'W') then
          LRow := LRow + ' !';
        LSet.AddOrSetValue(LRow, 0);
      end;
    end;
    Result := LSet.Keys.ToArray;
    TArray.Sort<string>(Result);
  finally
    LSet.Free;
  end;
end;

function Expected(const AProbe: TProbe; const AOnlyFile: string): TArray<string>;
var
  LRow: string;
begin
  Result := nil;
  for LRow in AProbe.Rows do
    if (AOnlyFile = '') or LowerCase(LRow).StartsWith(AOnlyFile + '(') then
      Result := Result + [LRow];
  TArray.Sort<string>(Result);
end;

function Analyze(const ADirs: TArray<string>; const ARoot: string;
  AReport: TPasReportOptions; const ASwitches: array of string;
  const ALight: TArray<string> = nil;
  APlatform: TPasPlatform = pfWin64): TPasSemaProject;
begin
  Result := TPasSemaProject.Create(APlatform, ADirs, []);
  try
    Result.SwitchStart := PasStartOptState(ASwitches);
    Result.ReportOptions := AReport;
    Result.DccErrorCut := True;   // the probes hold dcc's rows
    Result.CodePage := 1252;
    if ALight <> nil then
      Result.LightPaths := ALight;
    Result.AnalyzeProject(ARoot);
  except
    Result.Free;
    raise;
  end;
end;

function Same(const A, B: TArray<string>; out ADiff: string): Boolean;
var
  LRow: string;
  LIdx: Integer;
begin
  ADiff := '';
  for LRow in A do
    if not TArray.BinarySearch<string>(B, LRow, LIdx) then
      ADiff := ADiff + #13#10'      only dcc: ' + LRow;
  for LRow in B do
    if not TArray.BinarySearch<string>(A, LRow, LIdx) then
      ADiff := ADiff + #13#10'      only pastree: ' + LRow;
  Result := ADiff = '';
end;

{ ---- every probe, from source ---- }

{$I WarnModuleRun.inc}

procedure TestProbes;
var
  LProbe: TProbe;
  LDir, LDiff: string;
  LProj: TPasSemaProject;
  LRtl: Boolean;
  LPlatform: TPasPlatform;
begin
  LRtl := TDirectory.Exists(RtlDirs[0]);
  Ok('the Studio''s RTL sources are there for the rtl probes', LRtl);
  for LProbe in GProbes do
  begin
    if LProbe.Rtl and not LRtl then
      Continue;
    LDir := FreshDir('src_' + LProbe.Name);
    WriteProbe(LProbe, LDir);
    if LProbe.Name.EndsWith('_dcc32') then
      LPlatform := pfWin32
    else
      LPlatform := pfWin64;
    begin
      if LProbe.Rtl then
        LProj := Analyze([LDir] + RtlDirs, TPath.Combine(LDir,
          LProbe.Files[0].Key), [roWarnings, roHints], LProbe.Switches,
          RtlDirs, LPlatform)
      else
        LProj := Analyze([LDir], TPath.Combine(LDir, LProbe.Files[0].Key),
          [roWarnings, roHints], LProbe.Switches, nil, LPlatform);
      try
        Ok(Format('%s (%s): dcc''s %d row(s)%s', [LProbe.Name,
          IfThen(LPlatform = pfWin64, 'Win64', 'Win32'), Length(LProbe.Rows),
          IfThen(Same(Expected(LProbe, ''), ProjectRows(LProj, ''), LDiff), '',
          LDiff)]), LDiff = '');
        LDiff := ModuleRunDiff(LProj, TPath.Combine(LDir,
          LProbe.Files[0].Key));
        Ok(Format('%s: the same rows after an edit and a module run%s',
          [LProbe.Name, LDiff]), LDiff = '');
      finally
        LProj.Free;
      end;
    end;
  end;
end;

{ ---- the option, the settings, light mode ---- }

const
  UY_SRC =
    'unit UY;'#13#10 +
    'interface'#13#10 +
    'function GY: Integer;'#13#10 +
    'implementation'#13#10 +
    'function GY: Integer; begin Result := 2; end;'#13#10 +
    'end.'#13#10;
  UX_SRC =
    'unit UX;'#13#10 +
    'interface'#13#10 +
    'uses UY;'#13#10 +
    'type'#13#10 +
    '  TBase = class'#13#10 +
    '    function GetN(Index: NativeInt): Integer;'#13#10 +
    '    property Items[Index: NativeInt]: Integer read GetN; default;'#13#10 +
    '  end;'#13#10 +
    'function Inl: Integer; inline;'#13#10 +
    'implementation'#13#10 +
    'function TBase.GetN(Index: NativeInt): Integer; begin Result := 0; end;'#13#10 +
    'function Inl: Integer; begin Result := GY; end;'#13#10 +
    'end.'#13#10;
  OPT_SRC =
    'program opt;'#13#10 +
    'uses UX;'#13#10 +
    'type'#13#10 +
    '  TDer = class(TBase)'#13#10 +
    '    function GetI(Index: Byte): Integer;'#13#10 +
    '    property Items[Index: Byte]: Integer read GetI; default;'#13#10 +
    '  end;'#13#10 +                                 // 7: W1075
    '  TVar = record'#13#10 +
    '    case Integer of 0: (A: Integer); 1: (B: Byte);'#13#10 +   // 9: W1046 (off)
    '  end;'#13#10 +
    'function TDer.GetI(Index: Byte): Integer; begin Result := 0; end;'#13#10 +
    'procedure P1;'#13#10 +
    'var I: Integer; P: Pointer;'#13#10 +
    'begin'#13#10 +
    '  I := Inl;'#13#10 +                            // 15: H2443
    '  P := @I;'#13#10 +
    '  I := I + Byte(P);'#13#10 +                    // 17: W1076 (off)
    '  if I = 0 then P1;'#13#10 +
    'end;'#13#10 +
    'procedure P2;'#13#10 +
    'var I: Integer;'#13#10 +
    'begin'#13#10 +
    '  I := Inl;'#13#10 +                            // 23: silent - inline off at the end
    '  if I = 0 then P2;'#13#10 +
    '  {$INLINE OFF}'#13#10 +
    'end;'#13#10 +
    '{$INLINE ON}'#13#10 +
    '{$PUSHOPT}'#13#10 +                             // 28: the one W1079 names
    'begin'#13#10 +
    'end.'#13#10;                                    // W1079 at line 32
  BAD_SRC =
    'program bad;'#13#10 +
    '{$WARN NOSUCHID ON}'#13#10 +                    // 2: E1030 'NOSUCHID'
    '{$HINTS MAYBE}'#13#10 +                         // 3: E1030 'HINTS'
    '{$MESSAGE HINT}'#13#10 +                        // 4: E1030 'MESSAGE'
    '{$WARN SYMBOL_PLATFORM OFF}'#13#10 +
    'begin'#13#10 +
    'end.'#13#10;

const
  OFF_SRC =
    'program off;'#13#10 +
    'var'#13#10 +
    '  I: Integer; P: ^Integer; X: Extended;'#13#10 +
    'begin'#13#10 +
    '  I := 0;'#13#10 +
    '  P := @I;'#13#10 +
    '  I := P^;'#13#10 +
    '  X := 1.23456;'#13#10 +
    '  X := 0.1 + X + I;'#13#10 +
    '  if X > 0 then ;'#13#10 +
    'end.'#13#10;

function RowsOf(const ASrc, AName: string; const ASwitches: array of string;
  AReport: TPasReportOptions; APlatform: TPasPlatform = pfWin64;
  AAll: Boolean = False; ALight: Boolean = False): string;
var
  LDir, LLib: string;
  LProj: TPasSemaProject;
  LId, LIdx: Integer;
  LM: TPasSemaModel;
begin
  LDir := FreshDir('opt');
  // The library beside the project's directory: what is under it is never
  // light.
  LLib := TPath.Combine(LDir, 'lib');
  LDir := TPath.Combine(LDir, 'app');
  TDirectory.CreateDirectory(LLib);
  TDirectory.CreateDirectory(LDir);
  TFile.WriteAllText(TPath.Combine(LDir, AName), ASrc, TEncoding.ANSI);
  TFile.WriteAllText(TPath.Combine(LLib, 'UX.pas'), UX_SRC, TEncoding.ANSI);
  TFile.WriteAllText(TPath.Combine(LLib, 'UY.pas'), UY_SRC, TEncoding.ANSI);
  if ALight then
    LProj := Analyze([LDir, LLib], TPath.Combine(LDir, AName), AReport,
      ASwitches, [LLib], APlatform)
  else
    LProj := Analyze([LDir, LLib], TPath.Combine(LDir, AName), AReport,
      ASwitches, nil, APlatform);
  try
    if not AAll then
      Exit(string.Join('|', ProjectRows(LProj, '')));
    // Every diagnostic, `line code`: what the option must not change.
    Result := '';
    for LId := 0 to LProj.ModelCount - 1 do
    begin
      LM := LProj.Model(LId);
      if LM <> nil then
        for LIdx := 0 to High(LM.Diags) do
          Result := Result + Format('%d %s|', [LM.Diags[LIdx].Line,
            LM.Diags[LIdx].Code]);
    end;
  finally
    LProj.Free;
  end;
end;

function Count(const ARows, ACode: string): Integer;
var
  LPos: Integer;
begin
  Result := 0;
  LPos := Pos(') ' + ACode + ' ', ARows);
  while LPos > 0 do
  begin
    Inc(Result);
    LPos := Pos(') ' + ACode + ' ', ARows, LPos + 1);
  end;
end;

procedure TestOption;
var
  LRows: string;
begin
  LRows := RowsOf(OPT_SRC, 'opt.dpr', [], [], pfWin64, True);
  Ok('option off: nothing [' + LRows + ']', LRows = '');
  LRows := RowsOf(BAD_SRC, 'bad.dpr', [], [], pfWin64, True);
  Ok('option off: a refused directive says nothing [' + LRows + ']',
    LRows = '');
  LRows := RowsOf(OPT_SRC, 'opt.dpr', [], [roHints]);
  Ok('hints alone: H2443 once - no warning [' + LRows + ']',
    (Count(LRows, 'H2443') = 1) and (Count(LRows, 'W1075') = 0) and
    (Count(LRows, 'W1079') = 0));
  Ok('the row and its text; {$INLINE OFF} at the routine''s end silences',
    (Pos('opt.dpr(15) H2443 Inline function ''Inl'' has not been expanded ' +
      'because unit ''UY'' is not specified in USES list', LRows) > 0) and
    (Pos('opt.dpr(23)', LRows) = 0));
  LRows := RowsOf(OPT_SRC, 'opt.dpr', ['--inline:off'], [roHints]);
  Ok('--inline:off (DCC_Inlining): no inline hint at all [' + LRows + ']',
    Count(LRows, 'H2443') = 0);
  LRows := RowsOf(OPT_SRC, 'opt.dpr', ['-H-'], [roHints]);
  Ok('-H-: none', Count(LRows, 'H2443') = 0);
  LRows := RowsOf(OPT_SRC, 'opt.dpr', [], [roHints], pfWin64, False, True);
  Ok('light: the callee''s body is not read - nothing is said [' + LRows + ']',
    Count(LRows, 'H2443') = 0);
  LRows := RowsOf(OPT_SRC, 'opt.dpr', [], [roWarnings]);
  Ok('warnings alone: W1075 and W1079, the off-by-default ones silent [' +
    LRows + ']', (Count(LRows, 'W1075') = 1) and (Count(LRows, 'W1079') = 1) and
    (Count(LRows, 'W1046') = 0) and (Count(LRows, 'W1076') = 0) and
    (Count(LRows, 'H2443') = 0));
  Ok('the rows and their texts',
    (Pos('opt.dpr(7) W1075 Overloading a similar index type by declaring an ' +
      'array property ''Items''', LRows) > 0) and
    (Pos('opt.dpr(32) W1079 Previous {$PUSHOPT} on line 28 not restored',
      LRows) > 0));
  LRows := RowsOf(OPT_SRC, 'opt.dpr', [], [roWarnings], pfWin64, False, True);
  Ok('light: W1075 from the library ancestor''s interface [' + LRows + ']',
    Count(LRows, 'W1075') = 1);
  LRows := RowsOf(OPT_SRC, 'opt.dpr', ['-W+UNSAFE_TYPE',
    '-W+POINTER_CAST_NARROWER'], [roWarnings]);
  Ok('-W+UNSAFE_TYPE -W+POINTER_CAST_NARROWER: W1046 and W1076 [' + LRows + ']',
    (Pos('opt.dpr(9) W1046 Unsafe type ''TVar''', LRows) > 0) and
    (Pos('opt.dpr(17) W1076 Typecasting between pointer and narrower ' +
      'integer types: from ''Pointer'' to ''Byte''', LRows) > 0));
  LRows := RowsOf(OPT_SRC, 'opt.dpr', ['-W-OVERLOADING_ARRAY_PROPERTY',
    '-W^MISSING_POPOPT'], [roWarnings]);
  Ok('-W-OVERLOADING_ARRAY_PROPERTY -W^MISSING_POPOPT: W1075 gone, W1079 an ' +
    'error [' + LRows + ']', (Count(LRows, 'W1075') = 0) and
    (Pos('W1079 Previous {$PUSHOPT} on line 28 not restored !', LRows) > 0));
  // E1030: an error with either kind asked for, the directive changing
  // nothing.
  LRows := RowsOf(BAD_SRC, 'bad.dpr', [], [roWarnings], pfWin64, True);
  Ok('a refused $WARN / $HINTS / $MESSAGE: E1030 x3 [' + LRows + ']',
    LRows = '2 E1030|3 E1030|4 E1030|');
  LRows := RowsOf(BAD_SRC, 'bad.dpr', [], [roHints], pfWin64, True);
  Ok('the same for hints alone', LRows = '2 E1030|3 E1030|4 E1030|');
  // W1047 and W1066 are off by default; W1066 is the 64-bit compiler's.
  LRows := RowsOf(OFF_SRC, 'off.dpr', [], [roWarnings]);
  Ok('W1047 and W1066 are off by default [' + LRows + ']',
    (Count(LRows, 'W1047') = 0) and (Count(LRows, 'W1066') = 0));
  LRows := RowsOf(OFF_SRC, 'off.dpr', ['-W+UNSAFE_CODE',
    '-W+LOST_EXTENDED_PRECISION'], [roWarnings]);
  Ok('-W+UNSAFE_CODE -W+LOST_EXTENDED_PRECISION: both [' + LRows + ']',
    (Pos('off.dpr(6) W1047 Unsafe code ''@ operator''', LRows) > 0) and
    (Pos('off.dpr(7) W1047 Unsafe code ''^ operator''', LRows) > 0) and
    (Pos('off.dpr(8) W1066 Lost Extended floating point precision. ' +
      'Reduced to Double', LRows) > 0) and (Count(LRows, 'W1047') = 2) and
    (Count(LRows, 'W1066') = 1));
  LRows := RowsOf(OFF_SRC, 'off.dpr', ['-W+UNSAFE_CODE',
    '-W+LOST_EXTENDED_PRECISION'], [roWarnings], pfWin32);
  Ok('Win32: Extended keeps its precision - W1047 alone [' + LRows + ']',
    (Count(LRows, 'W1047') = 2) and (Count(LRows, 'W1066') = 0));
  LRows := RowsOf(OFF_SRC, 'off.dpr', ['-W^UNSAFE_CODE'], [roWarnings]);
  Ok('-W^UNSAFE_CODE: errors [' + LRows + ']',
    Pos('off.dpr(6) W1047 Unsafe code ''@ operator'' !', LRows) > 0);
  // The literal test itself (spec 2.3.1): exact values and exact decimals
  // are kept, everything else a Double rounds is not.
  Ok('W1066: which literals lose precision',
    not PasRealLiteralLosesExtended('0.1') and
    not PasRealLiteralLosesExtended('1.2345') and
    not PasRealLiteralLosesExtended('1.5') and
    not PasRealLiteralLosesExtended('2E22') and
    not PasRealLiteralLosesExtended('922337203685477.5807') and
    not PasRealLiteralLosesExtended('9007199254740992.0') and
    not PasRealLiteralLosesExtended('9999999999999999.9999') and
    not PasRealLiteralLosesExtended('0.0') and
    PasRealLiteralLosesExtended('1.0E-1') and
    PasRealLiteralLosesExtended('1.23456') and
    PasRealLiteralLosesExtended('0.10000') and
    PasRealLiteralLosesExtended('9E22') and
    PasRealLiteralLosesExtended('922337203685477.5808') and
    PasRealLiteralLosesExtended('9007199254740993.0') and
    PasRealLiteralLosesExtended('1.0E300') and
    PasRealLiteralLosesExtended('1.0E4932') and
    PasRealLiteralLosesExtended('4.9E-324'));
end;

begin
  GCounter.Init;
  GDir := TPath.Combine(TPath.GetTempPath, 'PasTreeTailWarnSmoke_' +
    IntToStr(GetCurrentProcessId));
  try
    try
      TDirectory.CreateDirectory(GDir);
      LoadProbes(TPath.Combine(ExtractFilePath(ParamStr(0)),
        '..\fixtures\tailwarn\probes.txt'));
      Ok('the fixture holds the probes', Length(GProbes) >= 20);
      TestProbes;
      TestOption;
    except
      on E: Exception do
      begin
        Writeln('EXCEPTION ', E.ClassName, ': ', E.Message);
        GCounter.Ok('no exception', False);
      end;
    end;
  finally
    if TDirectory.Exists(GDir) then
      try
        TDirectory.Delete(GDir, True);
      except
      end;
  end;
  if GCounter.Finish('TailWarnSmoke') then
    ExitCode := 1;
end.
