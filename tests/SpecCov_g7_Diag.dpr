program SpecCov_g7_Diag;

{
  Spec coverage, group g7 (ch.18 exceptions, ch.19 RTTI and attributes, ch.20 memory
  management, appendix C diagnostics): probe programs whose expected rows are what
  dcc 37.0 printed for them (fixtures\speccov-g7\*.txt, written by a generator that
  compiles each probe - the oracle is dcc, not PasTree). Same host
  as WarnBreadthSmoke: a probe named *_dcc32 is dcc32's and analyzed for Win32; a
  header word codes=A,B narrows the compared codes; rtl uses the Studio RTL sources.
  Format and the known rows (`=~`, `!!`): SpecCovKit; a known row is written as the
  difference prints it. known.txt holds the probes of filed defects.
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
  PasTree.TestKit in 'PasTree.TestKit.pas',
  SpecCovKit in 'SpecCovKit.pas',
  SpecCovRepeat in 'SpecCovRepeat.pas';

type
  TProbe = record
    Name: string;
    Rtl: Boolean;
    Codes: string;              // ' W1000 W1001 ' - the codes compared
    Switches: TArray<string>;   // dcc's own, `-W+EXPLICIT_STRING_CAST`
    CodePage: Cardinal;         // dcc's --codepage (0: none given)
    Files: TArray<TPair<string, string>>;   // name, text; the first is the root
    Rows: TArray<string>;                   // `file(line) code message`
    Missed, Extra: TArray<string>;          // the known rows, as compared
  end;

var
  GCounter: TPasSuiteCounter;
  GProbes: TArray<TProbe>;
  GDir: string;

procedure Ok(const AName: string; ACond: Boolean);
begin
  GCounter.Ok(AName, ACond);
end;

procedure LoadProbes(const AFile: string);
var
  LSpec: TArray<TSpecProbe>;
  LIdx: Integer;
  LCodes: string;
begin
  LSpec := nil;
  SpecLoadProbes(AFile, LSpec);
  for LIdx := 0 to High(LSpec) do
  begin
    SetLength(GProbes, Length(GProbes) + 1);
    with GProbes[High(GProbes)] do
    begin
      Name := LSpec[LIdx].Name;
      Rtl := LSpec[LIdx].HasWord('rtl');
      LCodes := LSpec[LIdx].WordValue('codes');
      if LCodes <> '' then
        Codes := ' ' + LCodes.Replace(',', ' ') + ' ';
      CodePage := Cardinal(StrToIntDef(LSpec[LIdx].WordValue('cp'), 0));
      Switches := LSpec[LIdx].Switches;
      Files := LSpec[LIdx].Files;
      Rows := LSpec[LIdx].Rows;
      Missed := LSpec[LIdx].Missed;
      Extra := LSpec[LIdx].Extra;
    end;
  end;
end;

const
  CODES =
    'E2145 E2126 E2127 E2021 E2017 E2003 E2010 E2029 E2066 E2153 E2289 E2565 E2572 E2609 E2134 E2133 E2584 ' +
    'E2026 E2034 E2035 E2250 E1012 E2192 E2033 E2197 E2036 E2067 E2097 E1030 W1074 W1025 W1055 W1012 ' +
    'H2077 W1000 W1035 W1036 H2164 H2219 W1002 W1016 W1047 W1048 W1049 H2443 E2004';

var
  GCodes: string = ' ' + CODES + ' ';   // the codes of the probe being compared
  GProbeDir: string;                    // the directory the probe is written to: %DIR% in a row

function IsBatchCode(const ACode: string; out ARow: string): Boolean;
begin
  ARow := ACode;
  Result := Pos(' ' + ACode + ' ', GCodes) > 0;
  if (not Result) and (Length(ACode) = 5) and (ACode[1] = 'E') then
  begin
    // a warning raised to an error keeps its number, the letter changes
    ARow := 'W' + Copy(ACode, 2, 4);
    Result := Pos(' ' + ARow + ' ', GCodes) > 0;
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
    if (Pos(' ' + Copy(LRow, Pos(') ', LRow) + 2, 5) + ' ', GCodes) > 0) and
       (AOnlyFile = '') or LowerCase(LRow).StartsWith(AOnlyFile + '(') then
      Result := Result + [LRow.Replace('%DIR%', GProbeDir)];
  TArray.Sort<string>(Result);
end;

function Analyze(const ADirs: TArray<string>; const ARoot: string;
  AReport: TPasReportOptions; const ASwitches: array of string;
  const ALight: TArray<string> = nil;
  APlatform: TPasPlatform = pfWin64;
  ACodePage: Cardinal = 1252): TPasSemaProject;
begin
  Result := TPasSemaProject.Create(APlatform, ADirs, []);
  try
    Result.SwitchStart := PasStartOptState(ASwitches);
    Result.ReportOptions := AReport;
    Result.DccErrorCut := True;   // the probes hold dcc's rows
    Result.ReportUnresolvedMembers := True;   // dcc's E2003 after a dot
    if ACodePage = 0 then
      Result.CodePage := 1252
    else
      Result.CodePage := ACodePage;
    if ALight <> nil then
      Result.LightPaths := ALight;
    Result.AnalyzeProject(ARoot);
  except
    Result.Free;
    raise;
  end;
end;

function Same(const A, B: TArray<string>; out ADiff: string): Boolean;
begin
  ADiff := SpecDiff(A, B, nil, nil);
  Result := ADiff = '';
end;

// The known rows of a probe, %DIR% read.
function KnownRows(const ARows: TArray<string>): TArray<string>;
var
  LRow: string;
begin
  Result := nil;
  for LRow in ARows do
    Result := Result + [LRow.Replace('%DIR%', GProbeDir)];
end;

{ A syntax error is dcc's text and dcc's recovery: PasTree words its parse errors itself and
  (like dcc) says less after the first. For a probe holding one, compare the FIRST syntax row
  by file, line and code alone (the rule of spec 18 is that the first error is the one);
  every other row is compared whole. }
function NormSyntax(const ARows: TArray<string>): TArray<string>;
const
  SYNTAX = ' E2029 E2066 E2153 E2125 E2053 ';
var
  LRow, LCode, LBest: string;
  LLine, LBestLine: Integer;
  LOther: TArray<string>;
begin
  LBest := '';
  LBestLine := MaxInt;
  LOther := nil;
  for LRow in ARows do
  begin
    LCode := Copy(LRow, Pos(') ', LRow) + 2, 5);
    if Pos(' ' + LCode + ' ', SYNTAX) > 0 then
    begin
      LLine := StrToIntDef(Copy(LRow, Pos('(', LRow) + 1, Pos(')', LRow) - Pos('(', LRow) - 1), 0);
      if LLine < LBestLine then
      begin
        LBestLine := LLine;
        LBest := Copy(LRow, 1, Pos(') ', LRow)) + ' (syntax)';
      end;
    end
    else
      LOther := LOther + [LRow];
  end;
  // a syntax row on the line of an earlier-printed semantic error is dcc's recovery
  for LRow in LOther do
    if (LBest <> '') and (Copy(LRow, 1, Pos(') ', LRow)) = Copy(LBest, 1, Pos(') ', LBest))) then
      LBest := '';
  Result := LOther;
  if LBest <> '' then
    Result := Result + [LBest];
  TArray.Sort<string>(Result);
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
  LRtl := TDirectory.Exists(SpecRtlDirs[0]);
  Ok('the Studio''s RTL sources are there for the rtl probes', LRtl);
  for LProbe in GProbes do
  begin
    SpecWatch('probe ' + LProbe.Name);
    if LProbe.Rtl and not LRtl then
      Continue;
    LDir := SpecFreshDir(GDir, 'src_' + LProbe.Name);
    for var LPair in LProbe.Files do
    begin
      TDirectory.CreateDirectory(ExtractFilePath(TPath.Combine(LDir, LPair.Key)));
      TFile.WriteAllText(TPath.Combine(LDir, LPair.Key), LPair.Value,
        TEncoding.ANSI);
    end;
    GProbeDir := ExcludeTrailingPathDelimiter(LDir);
    if LProbe.Codes <> '' then
      GCodes := LProbe.Codes
    else
      GCodes := ' ' + CODES + ' ';
    // PasTree labels every parse error E2029 (and E2066); dcc's E2153 / E2125 are the same rows
    if (Pos(' E2029 ', GCodes) + Pos(' E2066 ', GCodes) + Pos(' E2153 ', GCodes) +
        Pos(' E2125 ', GCodes) + Pos(' E2053 ', GCodes)) > 0 then
      GCodes := GCodes + ' E2029 E2066 E2153 E2125 E2053 ';
    if LProbe.Name.EndsWith('_dcc32') then
      LPlatform := pfWin32
    else
      LPlatform := pfWin64;
    begin
      if LProbe.Rtl then
        LProj := Analyze([LDir] + SpecRtlDirs, TPath.Combine(LDir,
          LProbe.Files[0].Key), [roWarnings, roHints], LProbe.Switches,
          SpecRtlDirs, LPlatform, LProbe.CodePage)
      else
        LProj := Analyze([LDir], TPath.Combine(LDir, LProbe.Files[0].Key),
          [roWarnings, roHints], LProbe.Switches, nil, LPlatform,
          LProbe.CodePage);
      try
        LDiff := SpecDiff(NormSyntax(Expected(LProbe, '')),
          NormSyntax(ProjectRows(LProj, '')),
          NormSyntax(KnownRows(LProbe.Missed)), KnownRows(LProbe.Extra));
        Ok(Format('%s (%s): dcc''s %d row(s)%s', [LProbe.Name,
          IfThen(LPlatform = pfWin64, 'Win64', 'Win32'), Length(LProbe.Rows),
          LDiff]), LDiff = '');
        LDiff := SpecRepeatDiff(LProj, LProbe.Name, LDir);
        Ok(Format('%s: no row reported twice%s', [LProbe.Name, LDiff]),
          LDiff = '');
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

begin
  GCounter.Init;
  SpecWatchStart('SpecCov_g7_Diag', 300);
  GDir := SpecTempDir('g7diag');
  try
    try
      for var LF in SpecProbeFiles('speccov-g7', False) do
        LoadProbes(LF);
      Ok('the fixtures hold the probes', Length(GProbes) >= 700);
      LoadProbes(SpecFixture('speccov-g7\known.txt'));
      begin
        var LKnown: TArray<TSpecProbe> := nil;
        SpecLoadProbes(SpecFixture('speccov-g7\known.txt'), LKnown);
        SpecCheckKnown(LKnown, GCounter,
        function(const ARow: string): string begin Result := ARow.Trim end);
      end;
      TestProbes;
    except
      on E: Exception do
      begin
        Writeln('EXCEPTION ', E.ClassName, ': ', E.Message);
        GCounter.Ok('no exception', False);
      end;
    end;
  finally
    SpecWatchStop;
    SpecRemoveDir(GDir);
  end;
  if GCounter.Finish('SpecCov_g7_Diag') then
    ExitCode := 1;
end.
