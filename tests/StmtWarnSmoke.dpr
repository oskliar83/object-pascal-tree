program StmtWarnSmoke;

{
  What a statement is told where it stands (spec 5.5.1, 5.5.3, 20.3.2, 1.3.6):
  W1015 (a for loop's counter for a var parameter), W1019 (a unit's variable
  as a for loop's counter in a routine), H2135 (a loop that runs zero times),
  H2243 / H2244 (Initialize / Finalize of a value that needs none).

  The cases are DATA: fixtures\stmtwarn\probes.txt holds the probe programs
  and the rows dcc 37.0 printed for them (local/warnings/probe-b5, generated
  by its mkfix.js from the compiler's own log). A probe named *_dcc32 holds
  dcc32's rows and is analyzed for Win32, the others dcc64's for Win64. Every
  row of the five codes must be dcc's: file, line, code and text; a row dcc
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
    2135, 2243, 2244:
      Result := ACode[1] = 'H';
    1015, 1019:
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
  OPT_SRC =
    'program opt;'#13#10 +
    'var G: Integer;'#13#10 +
    'procedure PV(var X: Integer); begin end;'#13#10 +
    'procedure P1;'#13#10 +
    'var I: Integer; P: ^Integer;'#13#10 +
    'begin'#13#10 +
    '  for I := 1 to 3 do PV(I);'#13#10 +            // 7: W1015
    '  for G := 1 to 3 do ;'#13#10 +                 // 8: W1019
    '  for I := 1 to 0 do ;'#13#10 +                 // 9: H2135
    '  while False do ;'#13#10 +                     // 10: H2135
    '  Finalize(I);'#13#10 +                         // 11: H2243
    '  Finalize(P);'#13#10 +                         // 12: H2244
    'end;'#13#10 +
    'procedure P2;'#13#10 +
    'var I: Integer;'#13#10 +
    'begin'#13#10 +
    '  for I := 1 to 3 do PV(I{$WARN FOR_LOOP_VAR_VARPAR OFF}){$WARN FOR_LOOP_VAR_VARPAR ON};'#13#10 +   // 17: silent - the token after the argument
    '  for G{$WARN FOR_VARIABLE OFF} :={$WARN FOR_VARIABLE ON} 1 to 3 do ;'#13#10 +   // 18: silent - the token after the counter
    '  for I := 1 to 0{$HINTS OFF} do{$HINTS ON} ;'#13#10 +                           // 19: silent - the do
    '  {$HINTS OFF} while False do ; {$HINTS ON}'#13#10 +                             // 20: said - the routine''s end decides
    '  Finalize(I){$HINTS OFF};{$HINTS ON}'#13#10 +                                   // 21: silent - the token after the )
    'end;'#13#10 +
    'procedure P3;'#13#10 +
    'begin'#13#10 +
    '  while False do ;'#13#10 +                     // 25: silent - off after the end
    'end {$HINTS OFF} ; {$HINTS ON}'#13#10 +
    'begin'#13#10 +
    '  for G := 1 to 3 do ;'#13#10 +                 // 28: silent - the main block
    'end.'#13#10;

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
  LRows: string;
begin
  LRows := RowsOf(OPT_SRC, 'opt.dpr', [], [], pfWin64, True);
  Ok('option off: nothing [' + LRows + ']', LRows = '');
  LRows := RowsOf(OPT_SRC, 'opt.dpr', [], [roWarnings]);
  Ok('warnings alone: W1015, W1019 - no hint [' + LRows + ']',
    (Count(LRows, 'W1015') = 1) and (Count(LRows, 'W1019') = 1) and
    (Count(LRows, 'H2135') = 0) and (Count(LRows, 'H2243') = 0) and
    (Count(LRows, 'H2244') = 0));
  Ok('the rows and their texts',
    (Pos('opt.dpr(7) W1015 FOR-Loop variable ''I'' cannot be passed as var ' +
      'parameter', LRows) > 0) and
    (Pos('opt.dpr(8) W1019 For loop control variable must be simple local ' +
      'variable', LRows) > 0));
  Ok('silent under the state of the token after the argument / the counter; ' +
    'silent in the main block',
    (Pos('opt.dpr(17)', LRows) = 0) and (Pos('opt.dpr(18)', LRows) = 0) and
    (Pos('opt.dpr(28)', LRows) = 0));
  LRows := RowsOf(OPT_SRC, 'opt.dpr', [], [roHints]);
  Ok('hints alone: H2135 x3, H2243, H2244 - no warning [' + LRows + ']',
    (Count(LRows, 'H2135') = 3) and (Count(LRows, 'H2243') = 1) and
    (Count(LRows, 'H2244') = 1) and (Count(LRows, 'W1015') = 0) and
    (Count(LRows, 'W1019') = 0));
  Ok('the rows and their texts',
    (Pos('opt.dpr(9) H2135 FOR or WHILE loop executes zero times - deleted',
      LRows) > 0) and (Pos('opt.dpr(10) H2135', LRows) > 0) and
    (Pos('opt.dpr(11) H2243 Expression needs no Initialize/Finalize',
      LRows) > 0) and
    (Pos('opt.dpr(12) H2244 Pointer expression needs no Initialize/Finalize ' +
      '- need ^ operator?', LRows) > 0));
  Ok('a for loop answers at its do, a while loop at its routine''s end, ' +
    'Finalize at the token after it',
    (Pos('opt.dpr(19)', LRows) = 0) and (Pos('opt.dpr(20) H2135', LRows) > 0) and
    (Pos('opt.dpr(21)', LRows) = 0) and (Pos('opt.dpr(25)', LRows) = 0));
  // The project's switches, as a .dproj's values arrive.
  LRows := RowsOf(OPT_SRC, 'opt.dpr', ['-W-FOR_VARIABLE'],
    [roWarnings, roHints]);
  Ok('-W-FOR_VARIABLE: W1019 gone, W1015 said [' + LRows + ']',
    (Pos('opt.dpr(8)', LRows) = 0) and (Count(LRows, 'W1015') = 1));
  LRows := RowsOf(OPT_SRC, 'opt.dpr', ['-W^FOR_LOOP_VAR_VARPAR'], [roWarnings]);
  Ok('-W^FOR_LOOP_VAR_VARPAR: W1015 is an error [' + LRows + ']',
    Pos('opt.dpr(7) W1015 FOR-Loop variable ''I'' cannot be passed as var ' +
      'parameter !', LRows) > 0);
  LRows := RowsOf(OPT_SRC, 'opt.dpr', ['-H-'], [roWarnings, roHints]);
  Ok('-H-: on again from the unit''s own {$HINTS ON} of line 19 - the rows ' +
    'before it gone [' + LRows + ']', (Pos('opt.dpr(9)', LRows) = 0) and
    (Pos('opt.dpr(11)', LRows) = 0) and (Pos('opt.dpr(20) H2135', LRows) > 0));
  LRows := RowsOf(OPT_SRC, 'opt.dpr', [], [roWarnings, roHints], pfWin32);
  Ok('the same rows for Win32', (Count(LRows, 'W1015') = 1) and
    (Count(LRows, 'W1019') = 1) and (Count(LRows, 'H2135') = 3) and
    (Count(LRows, 'H2243') = 1) and (Count(LRows, 'H2244') = 1));
end;

{ A library unit read for its interface alone says nothing of its insides;
  the project's own unit beside it does - a library routine's var parameter
  and a library record's fields are read from the interface all the same. }
procedure TestLight;
const
  LIB_SRC =
    'unit lib;'#13#10 +
    'interface'#13#10 +
    'type TPlain = record A, B: Integer; end;'#13#10 +
    '  TManaged = record A: Integer; S: string; end;'#13#10 +
    'procedure TakeVar(var X: Integer);'#13#10 +
    'procedure Q;'#13#10 +
    'implementation'#13#10 +
    'procedure TakeVar(var X: Integer); begin end;'#13#10 +
    'procedure Q; var I: Integer; begin for I := 1 to 0 do ; end;'#13#10 +
    'end.'#13#10;
  APP_SRC =
    'program app;'#13#10 +
    'uses lib;'#13#10 +
    'procedure P;'#13#10 +
    'var I: Integer; R: TPlain; M: TManaged;'#13#10 +
    'begin'#13#10 +
    '  for I := 1 to 3 do TakeVar(I);'#13#10 +       // 6: W1015
    '  Finalize(R);'#13#10 +                         // 7: H2243
    '  Finalize(M);'#13#10 +
    'end;'#13#10 +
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
    Ok('full: the program''s W1015 and H2243, the library''s H2135 [' +
      LRows + ']', (Count(LRows, 'W1015') = 1) and
      (Count(LRows, 'H2243') = 1) and (Count(LRows, 'H2135') = 1));
  finally
    LProj.Free;
  end;
  LProj := Analyze([LApp, LLib], TPath.Combine(LApp, 'app.dpr'),
    [roWarnings, roHints], [], [LLib], pfWin64);
  try
    LRows := string.Join('|', ProjectRows(LProj, ''));
    Ok('light: the program''s rows alone, the library''s facts still read [' +
      LRows + ']', (Count(LRows, 'W1015') = 1) and
      (Count(LRows, 'H2243') = 1) and (Count(LRows, 'H2135') = 0) and
      (Pos('app.dpr(6) W1015', LRows) > 0) and
      (Pos('app.dpr(7) H2243', LRows) > 0));
  finally
    LProj.Free;
  end;
end;

begin
  GCounter.Init;
  GDir := TPath.Combine(TPath.GetTempPath, 'PasTreeStmtWarnSmoke_' +
    IntToStr(GetCurrentProcessId));
  try
    try
      TDirectory.CreateDirectory(GDir);
      LoadProbes(TPath.Combine(ExtractFilePath(ParamStr(0)),
        '..\fixtures\stmtwarn\probes.txt'));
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
  if GCounter.Finish('StmtWarnSmoke') then
    ExitCode := 1;
end.
