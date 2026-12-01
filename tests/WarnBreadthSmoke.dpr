program WarnBreadthSmoke;

{
  Breadth of dcc's hints and warnings: the ids with the fewest rows in the
  other suites, over the SHAPES of what they are about (the kind of symbol, where
  it is declared, how it is used, the message's variant), and, for every row of
  spec 1.3.6's table "where a message's state is read", a directive pair
  around each token of the construct in turn, so the fixture shows which
  positions silence the row in dcc64 and in dcc32.

  The cases are DATA: fixtures\warnbreadth\probes.txt holds the probe programs
  and the rows dcc 37.0 printed for them (local/wb, the node generator that
  compiles each probe with both compilers). A probe named *_dcc32 holds dcc32's
  rows and is analyzed for Win32, the others dcc64's for Win64. A probe whose
  header names codes=W1000,W1001 is compared on those codes alone; else on every
  code of CODES below. Each row is dcc's: file, line, code and text; a row dcc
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
    Codes: string;              // ' W1000 W1001 ' - the codes compared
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
        else if LWord.StartsWith('codes=') then
          GProbes[LCur].Codes := ' ' + Copy(LWord, 7, MaxInt).Replace(',', ' ') + ' '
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

const
  CODES =
    'W1000 W1001 W1002 W1003 W1004 W1005 W1006 W1007 W1008 W1009 W1010 W1011 W1012 W1013 W1014 W1015 ' +
    'W1018 W1019 W1020 W1021 W1022 W1023 W1024 W1025 W1029 W1035 W1036 W1037 W1044 W1046 W1048 W1050 ' +
    'W1054 W1055 W1057 W1058 W1059 W1060 W1061 W1062 W1063 W1064 W1068 W1071 W1072 W1073 W1074 W1075 ' +
    'W1076 W1077 W1078 W1079 H1054 H2077 H2135 H2164 H2219 H2243 H2244 H2269 H2365 H2443 H2445 H2509 ' +
    'E1030 E1054';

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
    GProbeDir := ExcludeTrailingPathDelimiter(LDir);
    if LProbe.Codes <> '' then
      GCodes := LProbe.Codes
    else
      GCodes := ' ' + CODES + ' ';
    if LProbe.Name.EndsWith('_dcc32') then
      LPlatform := pfWin32
    else
      LPlatform := pfWin64;
    begin
      if LProbe.Rtl then
        LProj := Analyze([LDir] + RtlDirs, TPath.Combine(LDir,
          LProbe.Files[0].Key), [roWarnings, roHints], LProbe.Switches,
          RtlDirs, LPlatform, LProbe.CodePage)
      else
        LProj := Analyze([LDir], TPath.Combine(LDir, LProbe.Files[0].Key),
          [roWarnings, roHints], LProbe.Switches, nil, LPlatform,
          LProbe.CodePage);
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

begin
  GCounter.Init;
  GDir := TPath.Combine(TPath.GetTempPath, 'PasTreeWarnBreadthSmoke_' +
    IntToStr(GetCurrentProcessId));
  try
    try
      TDirectory.CreateDirectory(GDir);
      LoadProbes(TPath.Combine(ExtractFilePath(ParamStr(0)),
        '..\fixtures\warnbreadth\probes.txt'));
      Ok('the fixture holds the probes', Length(GProbes) >= 100);
      TestProbes;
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
  if GCounter.Finish('WarnBreadthSmoke') then
    ExitCode := 1;
end.
