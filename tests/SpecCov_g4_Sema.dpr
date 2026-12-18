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
  known.txt holds the probes of filed defects, their known rows marked
  `=~` / `!!` (SpecCovKit).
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
  SpecCovKit in 'SpecCovKit.pas';

var
  GCounter: TPasSuiteCounter;
  GDir: string;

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

// dcc reads the body of every inline routine it expands; a light unit has
// none. What a hint or warning of the probe waits on (TPasSemaModel.
// InlineWaits: `C := UpCase(C)`, 5.8.5) is what a host promotes to answer as
// a full analysis does - the promotion says the waiting unit's rows again.
procedure PromoteWaited(AProj: TPasSemaProject);
var
  LPaths: TArray<string>;
  LId, LWait: Integer;
  LM: TPasSemaModel;
  LPath: string;
begin
  LPaths := nil;
  for LId := 0 to AProj.ModelCount - 1 do
  begin
    LM := AProj.Model(LId);
    if (LM = nil) or LM.Light then
      Continue;
    for LWait in LM.InlineWaits do
      if AProj.IsLight(LWait) then
      begin
        LPath := AProj.ModelFile(LWait);
        if (LPath <> '') and (IndexStr(LPath, LPaths) < 0) then
          LPaths := LPaths + [LPath];
      end;
  end;
  for LPath in LPaths do
    AProj.PromoteUnit(LPath);
end;

procedure TestProbes(const AFile: string; const AProbes: TArray<TSpecProbe>);
var
  LProbe: TSpecProbe;
  LDir, LDiff, LRoot: string;
  LProj: TPasSemaProject;
begin
  for LProbe in AProbes do
  begin
    SpecWatch('probe ' + LProbe.Name);
    LDir := SpecFreshDir(GDir, LProbe.Name);
    SpecWriteProbe(LProbe, LDir);
    LRoot := TPath.Combine(LDir, LProbe.Files[0].Key);
    LProj := TPasSemaProject.Create(pfWin64, [LDir] + SpecRtlDirs, []);
    try
      LProj.LightPaths := SpecRtlDirs;
      LProj.SwitchStart := PasStartOptState(LProbe.Switches);
      LProj.ReportOptions := [roWarnings];
      // dcc reports E2361 / E2362 always; the switch is a host's opt-in
      LProj.ReportVisibility := True;
      LProj.DccErrorCut := True;
      LProj.ReportUnresolvedMembers := True;   // dcc's E2003 after a dot
      LProj.CodePage := 1252;
      LProj.AnalyzeProject(LRoot);
      PromoteWaited(LProj);
      LDiff := SpecProbeDiff(LProbe, ProjectRows(LProj));
      GCounter.Ok(Format('%s: %s: dcc''s %d row(s)%s', [AFile, LProbe.Name,
        Length(LProbe.Rows), LDiff]), LDiff = '');
    finally
      LProj.Free;
    end;
  end;
end;

type
  TFloor = record
    Key: string;
    Value: Integer;
  end;

const
  // The probes each fixture holds, at least (a fixture cut short fails).
  FLOORS: array[0..6] of TFloor = (
    (Key: 'arrays.txt'; Value: 320), (Key: 'pointers.txt'; Value: 520),
    (Key: 'records.txt'; Value: 240), (Key: 'strings.txt'; Value: 400),
    (Key: 'variables.txt'; Value: 95), (Key: 'casts.txt'; Value: 420),
    (Key: 'assigns.txt'; Value: 100));

var
  LFile: string;
  LProbes: TArray<TSpecProbe>;
  LFloor: TFloor;
begin
  GCounter.Init;
  SpecWatchStart('SpecCov_g4_Sema', 300);
  GDir := SpecTempDir('g4sema');
  try
    try
      for LFloor in FLOORS do
        GCounter.Ok('the fixture ' + LFloor.Key + ' is there',
          TFile.Exists(SpecFixture('speccov-g4\' + LFloor.Key)));
      for LFile in SpecProbeFiles('speccov-g4', True) do
      begin
        LProbes := nil;
        SpecLoadProbes(LFile, LProbes);
        for LFloor in FLOORS do
          if SameText(LFloor.Key, ExtractFileName(LFile)) then
            GCounter.Ok(Format('%s: the fixture holds %d probes or more',
              [LFloor.Key, LFloor.Value]), Length(LProbes) >= LFloor.Value);
        if SameText(ExtractFileName(LFile), 'known.txt') then
          SpecCheckKnown(LProbes, GCounter);
        TestProbes(ExtractFileName(LFile), LProbes);
      end;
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
  if GCounter.Finish('SpecCov_g4_Sema') then
    ExitCode := 1;
end.
