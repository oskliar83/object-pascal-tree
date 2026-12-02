program SpecCov_g4_Sema;

{
  Spec coverage, group g4 (chapters 07 strings, 08 arrays, 09 records,
  10 pointers and files): what dcc 37.0 says of a program, PasTree says too.

  The cases are DATA: fixtures\speccov-g4\*.txt hold probe programs and the
  rows dcc64 37.0 printed for them (2026-12-01; only codes PasTree
  implements are kept). A probe's switches follow its name. Every row is
  `file(line) code`: dcc's rows and PasTree's must be the same set - a
  missed error, a false error and a wrong line all fail the probe. A row
  dcc prints twice counts once. The message text is not compared.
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
    Switches: TArray<string>;
    Source: string;
    Rows: TArray<string>;    // `file(line) code`
  end;

var
  GCounter: TPasSuiteCounter;
  GProbes: TArray<TProbe>;
  GDir: string;

function RtlDirs: TArray<string>;
var
  LRoot: string;
begin
  LRoot := ExcludeTrailingPathDelimiter(GetEnvironmentVariable('BDS'));
  if LRoot = '' then
    LRoot := 'C:\Program Files (x86)\Embarcadero\Studio\37.0';
  Result := [LRoot + '\source\rtl\sys', LRoot + '\source\rtl\common',
    LRoot + '\source\rtl\win'];
end;

function FreshDir(const AName: string): string;
begin
  Result := TPath.Combine(GDir, AName);
  if TDirectory.Exists(Result) then
    TDirectory.Delete(Result, True);
  TDirectory.CreateDirectory(Result);
end;

// `file(line) code message` -> `file(line) code`
function RowKey(const ARow: string): string;
var
  LP: TArray<string>;
begin
  LP := ARow.Split([' ']);
  Result := LP[0] + ' ' + LP[1];
end;

procedure LoadProbes(const AFile: string);
var
  LLine, LWord: string;
  LCur: Integer;
  LInSource: Boolean;
begin
  LCur := -1;
  LInSource := False;
  for LLine in TFile.ReadAllText(AFile).Replace(#13#10, #10).Split([#10]) do
  begin
    if LLine.StartsWith('### ') then
    begin
      SetLength(GProbes, Length(GProbes) + 1);
      LCur := High(GProbes);
      LInSource := False;
      GProbes[LCur].Name := '';
      for LWord in Copy(LLine, 5, MaxInt).Trim.Split([' '],
        TStringSplitOptions.ExcludeEmpty) do
        if GProbes[LCur].Name = '' then
          GProbes[LCur].Name := LWord
        else
          GProbes[LCur].Switches := GProbes[LCur].Switches + [LWord];
    end
    else if LLine.StartsWith('@@ ') then
      LInSource := True
    else if LLine.StartsWith('== ') then
    begin
      LInSource := False;
      if LCur >= 0 then
        GProbes[LCur].Rows := GProbes[LCur].Rows +
          [RowKey(Copy(LLine, 4, MaxInt))];
    end
    else if LInSource and (LCur >= 0) then
      GProbes[LCur].Source := GProbes[LCur].Source + LLine + #13#10
    else
      Continue;
  end;
end;

// Every diagnostic that is an error or a warning, `file(line) code`.
function ProjectRows(AProj: TPasSemaProject): TArray<string>;
var
  LSet: TDictionary<string, Byte>;
  LId, LIdx: Integer;
  LM: TPasSemaModel;
  LFile: string;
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
        if (LM.Diags[LIdx].Code = '') or (LM.Diags[LIdx].Code[1] = 'H') then
          Continue;
        if (LM.Diags[LIdx].FileId >= 0) and
           (LM.Diags[LIdx].FileId <= High(LM.Tree.Source.FileNames)) then
          LFile := LM.Tree.Source.FileNames[LM.Diags[LIdx].FileId]
        else
          LFile := AProj.ModelFile(LId);
        LSet.AddOrSetValue(Format('%s(%d) %s', [ExtractFileName(LFile),
          LM.Diags[LIdx].Line, LM.Diags[LIdx].Code]), 0);
      end;
    end;
    Result := LSet.Keys.ToArray;
    TArray.Sort<string>(Result);
  finally
    LSet.Free;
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

procedure TestProbes(const AFile: string);
var
  LProbe: TProbe;
  LDir, LDiff: string;
  LProj: TPasSemaProject;
  LExpect: TArray<string>;
begin
  for LProbe in GProbes do
  begin
    LDir := FreshDir(LProbe.Name);
    TFile.WriteAllText(TPath.Combine(LDir, LProbe.Name + '.dpr'),
      LProbe.Source, TEncoding.ANSI);
    LProj := TPasSemaProject.Create(pfWin64, [LDir] + RtlDirs, []);
    try
      LProj.LightPaths := RtlDirs;
      LProj.SwitchStart := PasStartOptState(LProbe.Switches);
      LProj.ReportOptions := [roWarnings];
      LProj.DccErrorCut := True;
      LProj.CodePage := 1252;
      LProj.AnalyzeProject(TPath.Combine(LDir, LProbe.Name + '.dpr'));
      LExpect := Copy(LProbe.Rows);
      TArray.Sort<string>(LExpect);
      GCounter.Ok(Format('%s: %s: dcc''s %d row(s)%s', [AFile, LProbe.Name,
        Length(LExpect),
        IfThen(Same(LExpect, ProjectRows(LProj), LDiff), '', LDiff)]),
        LDiff = '');
    finally
      LProj.Free;
    end;
  end;
end;

var
  LFile: string;
begin
  GCounter.Init;
  GDir := TPath.Combine(TPath.GetTempPath, 'PasTreeSpecCovG4Sema_' +
    IntToStr(GetCurrentProcessId));
  try
    try
      TDirectory.CreateDirectory(GDir);
      for LFile in TDirectory.GetFiles(TPath.Combine(
        ExtractFilePath(ParamStr(0)), '..\fixtures\speccov-g4'), '*.txt') do
      begin
        GProbes := nil;
        LoadProbes(LFile);
        GCounter.Ok(ExtractFileName(LFile) + ': the fixture holds probes',
          Length(GProbes) >= 1);
        TestProbes(ExtractFileName(LFile));
      end;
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
  if GCounter.Finish('SpecCov_g4_Sema') then
    ExitCode := 1;
end.
