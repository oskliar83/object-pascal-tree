program FlowWarnSmoke;

{
  The flow analysis of a body (spec 5.8, 1.3.6): H2077 (a value assigned and
  never used), W1035 (a function's result that might be undefined), W1036 (a
  variable that might not have been initialized), W1037 (a for loop's counter
  read after the loop).

  The cases are DATA: fixtures\flowwarn\probes.txt holds the probe programs
  and the rows dcc 37.0 printed for them (local/warnings/probe-b8, generated
  by its mkfix.js from the compiler's own log). A probe named *_dcc32 holds
  dcc32's rows and is analyzed for Win32, the others dcc64's for Win64. Every
  row of the four codes must be dcc's: file, line, code and text; a row dcc
  prints twice counts once.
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
    2077:
      Result := ACode[1] = 'H';
    1035, 1036, 1037:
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

{ ---- the option, the settings, the limit, light mode ---- }

const
  OPT_SRC =
    'program opt;'#13#10 +
    'procedure Use(A: Integer); begin end;'#13#10 +
    'procedure P1;'#13#10 +
    'var V, W: Integer;'#13#10 +
    'begin'#13#10 +
    '  Use(V);'#13#10 +                              // 6: W1036
    '  W := 1;'#13#10 +                              // 7: H2077
    'end;'#13#10 +
    'function F1(B: Boolean): Integer;'#13#10 +
    'begin'#13#10 +
    '  if B then Result := 1;'#13#10 +
    'end;'#13#10 +                                   // 12: W1035
    'procedure P2;'#13#10 +
    'var I: Integer;'#13#10 +
    'begin'#13#10 +
    '  for I := 0 to 3 do Use(1);'#13#10 +
    '  Use(I);'#13#10 +                              // 17: W1037
    'end;'#13#10 +
    'procedure P3;'#13#10 +
    'var V, W: Integer;'#13#10 +
    'begin'#13#10 +
    '  {$WARN USE_BEFORE_DEF OFF} Use(V); {$WARN USE_BEFORE_DEF ON}'#13#10 +   // 22: said - the state after the end counts
    '  {$HINTS OFF} W := 1; {$HINTS ON}'#13#10 +     // 23: said
    'end;'#13#10 +
    'procedure P4;'#13#10 +
    'var V, W: Integer;'#13#10 +
    'begin'#13#10 +
    '  Use(V);'#13#10 +                              // 28: silent - off after the end
    '  W := 1;'#13#10 +                              // 29: silent
    'end {$WARN USE_BEFORE_DEF OFF} {$HINTS OFF} ; {$WARN USE_BEFORE_DEF ON} {$HINTS ON}'#13#10 +
    'procedure P5;'#13#10 +
    '  procedure Inner;'#13#10 +
    '  var V: Integer;'#13#10 +
    '  begin'#13#10 +
    '    Use(V);'#13#10 +                            // 35: said - the OUTER routine's end decides
    '  end {$WARNINGS OFF} ; {$WARNINGS ON}'#13#10 +
    'begin'#13#10 +
    '  Inner;'#13#10 +
    'end;'#13#10 +
    'begin'#13#10 +
    'end.'#13#10;

  MANY_SRC_HEAD =
    'program many;'#13#10 +
    'procedure P;'#13#10 +
    'var'#13#10;

function RowsOf(const ASrc, AName: string; const ASwitches: array of string;
  AReport: TPasReportOptions; APlatform: TPasPlatform = pfWin64;
  AAll: Boolean = False): string;
var
  LDir: string;
  LProj: TPasSemaProject;
  LId, LIdx: Integer;
  LM: TPasSemaModel;
begin
  LDir := FreshDir('opt');
  TFile.WriteAllText(TPath.Combine(LDir, AName), ASrc, TEncoding.ANSI);
  LProj := Analyze([LDir], TPath.Combine(LDir, AName), AReport, ASwitches,
    nil, APlatform);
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
  LRows, LSrc: string;
  LIdx: Integer;
begin
  LRows := RowsOf(OPT_SRC, 'opt.dpr', [], [], pfWin64, True);
  Ok('option off: nothing [' + LRows + ']', LRows = '');
  LRows := RowsOf(OPT_SRC, 'opt.dpr', [], [roWarnings]);
  Ok('warnings alone: W1036 x3, W1035, W1037 - no hint [' + LRows + ']',
    (Count(LRows, 'W1036') = 3) and (Count(LRows, 'W1035') = 1) and
    (Count(LRows, 'W1037') = 1) and (Count(LRows, 'H2077') = 0));
  Ok('W1036 at the read, W1035 at the token after the end, W1037 at the read',
    (Pos('opt.dpr(6) W1036 Variable ''V'' might not have been initialized',
      LRows) > 0) and
    (Pos('opt.dpr(12) W1035 Return value of function ''F1'' might be ' +
      'undefined', LRows) > 0) and
    (Pos('opt.dpr(17) W1037 FOR-Loop variable ''I'' may be undefined after ' +
      'loop', LRows) > 0));
  Ok('a directive around the statement changes nothing; after the end it ' +
    'silences; a nested routine answers at the outer end',
    (Pos('opt.dpr(22) W1036', LRows) > 0) and (Pos('opt.dpr(28)', LRows) = 0) and
    (Pos('opt.dpr(35) W1036', LRows) > 0));
  LRows := RowsOf(OPT_SRC, 'opt.dpr', [], [roHints]);
  Ok('hints alone: H2077 of P1 and P3, not of P4 [' + LRows + ']',
    (Count(LRows, 'H2077') = 2) and (Count(LRows, 'W1036') = 0) and
    (Pos('opt.dpr(7) H2077 Value assigned to ''W'' never used', LRows) > 0) and
    (Pos('opt.dpr(23) H2077', LRows) > 0) and (Pos('opt.dpr(29)', LRows) = 0));
  // The project's switches, as a .dproj's values arrive.
  LRows := RowsOf(OPT_SRC, 'opt.dpr', ['-W-USE_BEFORE_DEF'],
    [roWarnings, roHints]);
  Ok('-W-USE_BEFORE_DEF: on again from the unit''s own {$WARN .. ON} of ' +
    'line 22 - P1''s row gone, the others said [' + LRows + ']',
    (Pos('opt.dpr(6) W1036', LRows) = 0) and (Count(LRows, 'W1035') = 1) and
    (Count(LRows, 'H2077') = 2));
  LRows := RowsOf(OPT_SRC, 'opt.dpr', ['-W^NO_RETVAL'], [roWarnings]);
  Ok('-W^NO_RETVAL: W1035 is an error [' + LRows + ']',
    Pos('opt.dpr(12) W1035 Return value of function ''F1'' might be ' +
      'undefined !', LRows) > 0);
  LRows := RowsOf(OPT_SRC, 'opt.dpr', ['-H-'], [roWarnings, roHints]);
  Ok('-H-: on from the unit''s own {$HINTS ON} of line 23 - P1''s hint ' +
    'gone, P3''s said', (Pos('opt.dpr(7)', LRows) = 0) and
    (Pos('opt.dpr(23) H2077', LRows) > 0));
  // dcc judges the 31 heaviest variables it numbers in a body; no limit
  // is kept here - every variable of a body of any size is judged.
  LSrc := MANY_SRC_HEAD;
  for LIdx := 1 to 300 do
    LSrc := LSrc + Format('  V%d: Integer;'#13#10, [LIdx]);
  LSrc := LSrc + 'begin'#13#10;
  for LIdx := 1 to 300 do
    LSrc := LSrc + Format('  V%d := %d;'#13#10, [LIdx, LIdx]);
  LSrc := LSrc + 'end;'#13#10'begin'#13#10'end.'#13#10;
  LRows := RowsOf(LSrc, 'many.dpr', [], [roHints], pfWin64);
  Ok(Format('300 variables: every dead store (%d)',
    [Count(LRows, 'H2077')]), (Count(LRows, 'H2077') = 300) and
    (Pos('''V300''', LRows) > 0));
  LRows := RowsOf(LSrc, 'many.dpr', [], [roHints], pfWin32);
  Ok('the same for Win32', Count(LRows, 'H2077') = 300);
  // ... and what may not be assigned, past the 64th and the 128th.
  LSrc := MANY_SRC_HEAD;
  for LIdx := 1 to 200 do
    LSrc := LSrc + Format('  V%d: Integer;'#13#10, [LIdx]);
  LSrc := LSrc + '  A: Integer;'#13#10'begin'#13#10'  A := 0;'#13#10;
  for LIdx := 1 to 200 do
    if LIdx mod 2 = 0 then
      LSrc := LSrc + Format('  V%d := %d;'#13#10, [LIdx, LIdx]);
  for LIdx := 1 to 200 do
    LSrc := LSrc + Format('  A := A + V%d;'#13#10, [LIdx]);
  LSrc := LSrc + '  Writeln(A);'#13#10'end;'#13#10'begin'#13#10'end.'#13#10;
  LRows := RowsOf(LSrc, 'many.dpr', [], [roHints, roWarnings], pfWin64);
  Ok(Format('200 variables, every second one unassigned: W1036 x100 (%d), ' +
    'no dead store (%d)', [Count(LRows, 'W1036'), Count(LRows, 'H2077')]),
    (Count(LRows, 'W1036') = 100) and (Pos('''V199''', LRows) > 0) and
    (Pos('''V200''', LRows) = 0) and (Count(LRows, 'H2077') = 0));
end;

{ A library unit read for its interface alone says nothing of its insides;
  the project's own unit beside it does - and a library routine's noreturn
  directive is read from its interface all the same. }
procedure TestLight;
const
  LIB_SRC =
    'unit lib;'#13#10 +
    'interface'#13#10 +
    'procedure Fatal; noreturn;'#13#10 +
    'procedure Q;'#13#10 +
    'implementation'#13#10 +
    'procedure Fatal; begin Halt; end;'#13#10 +
    'procedure Q; var V: Integer; begin V := 1; end;'#13#10 +
    'end.'#13#10;
  APP_SRC =
    'program app;'#13#10 +
    'uses lib;'#13#10 +
    'function F(B: Boolean): Integer;'#13#10 +
    'begin'#13#10 +
    '  if B then Exit(1);'#13#10 +
    '  Fatal;'#13#10 +
    'end;'#13#10 +                                   // 7: silent - Fatal never returns
    'procedure P; var V: Integer; begin V := 1; end;'#13#10 +   // 8: H2077
    'begin'#13#10 +
    'end.'#13#10;
var
  LDir, LApp, LLib, LRows: string;
  LProj: TPasSemaProject;
begin
  LDir := FreshDir('light');
  // Beside the project's directory: what is under it is never light.
  LApp := TPath.Combine(LDir, 'app');
  LLib := TPath.Combine(LDir, 'lib');
  TDirectory.CreateDirectory(LApp);
  TDirectory.CreateDirectory(LLib);
  TFile.WriteAllText(TPath.Combine(LLib, 'lib.pas'), LIB_SRC, TEncoding.ANSI);
  TFile.WriteAllText(TPath.Combine(LApp, 'app.dpr'), APP_SRC, TEncoding.ANSI);
  LProj := Analyze([LApp, LLib], TPath.Combine(LApp, 'app.dpr'),
    [roWarnings, roHints], [], nil, pfWin64);
  try
    LRows := string.Join('|', ProjectRows(LProj, ''));
    Ok('full: the program''s dead store and the library''s; no W1035 after ' +
      'the noreturn call [' + LRows + ']', (Count(LRows, 'H2077') = 2) and
      (Count(LRows, 'W1035') = 0));
  finally
    LProj.Free;
  end;
  LProj := Analyze([LApp, LLib], TPath.Combine(LApp, 'app.dpr'),
    [roWarnings, roHints], [], [LLib], pfWin64);
  try
    LRows := string.Join('|', ProjectRows(LProj, ''));
    Ok('light: the program''s row alone, noreturn still read [' + LRows + ']',
      (Count(LRows, 'H2077') = 1) and (Count(LRows, 'W1035') = 0) and
      (Pos('app.dpr(8) H2077', LRows) > 0));
  finally
    LProj.Free;
  end;
end;

begin
  GCounter.Init;
  GDir := TPath.Combine(TPath.GetTempPath, 'PasTreeFlowWarnSmoke_' +
    IntToStr(GetCurrentProcessId));
  try
    try
      TDirectory.CreateDirectory(GDir);
      LoadProbes(TPath.Combine(ExtractFilePath(ParamStr(0)),
        '..\fixtures\flowwarn\probes.txt'));
      Ok('the fixture holds the probes', Length(GProbes) >= 20);
      TestProbes;
      TestOption;
      TestLight;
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
  if GCounter.Finish('FlowWarnSmoke') then
    ExitCode := 1;
end.
