program WarnThreadsSmoke;

{
  The hints and warnings a project reports do not depend on how the analysis
  is threaded.

  The hintuse stage (RunHintUseOver) runs CheckHintUses, CheckDeclWarnings and
  CheckUnusedHints of every unit on the pool, one unit per worker
  (ForEachIndex 'hintuse'); with SingleThreaded the same units run one after
  another on the calling thread. The checks read other units' declarations,
  constant initializers, inline bodies and property specifiers; whatever of
  that is shared and written by a worker (a project field, a memo, a flag) is
  a race that shows as a row which comes and goes. ConstOrdinalOf / TypeSizeOf
  used to be such a case (they set FOracleHydrate); the stage has its own
  HintConstOrdinal / HintTypeSize now, and this suite is what keeps it so.

  What is compared is EVERY diagnostic row of the project (file, line, column,
  severity, code, message), sorted with the duplicates kept - not a set, a
  row said twice is a defect too:

  1. every probe of the eight warning fixtures, alone: single-threaded once
     (twice for the first, so a difference is not blamed on the pool),
     multi-threaded several times;
  2. the probes folded into MULTI-UNIT projects - each single-file probe
     turned into a unit of its own (its program header a unit header, its main
     block the initialization), 50 units to a project, one project for the
     probes that need no library and one with the Studio's RTL as a light
     tree - so that many units are checked side by side;
  3. two GENERATED projects aimed at the stage: units with unused variables,
     dead stores, uninitialized reads, deprecated and platform uses, inline
     routines and constants of other units in `for` bounds and `if`
     conditions, SizeOf of records declared in other units, string and integer
     conversions, hidden virtuals, private members never used; the second one
     over a library directory (a light tree: its units read interface-only,
     their text demoted);
  4. each project after an edit and a module run (the WarnModuleRun.inc step:
     the root's text demoted, an edit in a buffer, AnalyzeModuleOnly), of the
     root and of units, single- against multi-threaded, the multi-threaded
     run repeated.

  A timing is never checked here.
}

{$APPTYPE CONSOLE}

uses
  Winapi.Windows,
  System.SysUtils,
  System.StrUtils,
  System.Classes,
  System.Math,
  System.IOUtils,
  System.Generics.Collections,
  System.Generics.Defaults,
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

const
  cFixtures: array[0..7] of string = ('hintdir', 'declwarn', 'strconv',
    'intwarn', 'unusedhint', 'flowwarn', 'stmtwarn', 'tailwarn');
  cProbeReps = 3;       // multi-threaded runs of one probe
  cProjectReps = 10;    // multi-threaded runs of one project
  cModuleReps = 4;      // multi-threaded module runs of one module
  cBatch = 50;          // units to a folded project

type
  TProbe = record
    Name: string;
    Fixture: string;
    Rtl: Boolean;
    Switches: TArray<string>;
    CodePage: Cardinal;
    Files: TArray<TPair<string, string>>;   // name, text; the first is the root
  end;

  TUnitSrc = record
    Name: string;
    Text: string;
    Rtl: Boolean;
  end;

var
  GCounter: TPasSuiteCounter;
  GProbes: TArray<TProbe>;
  GDir: string;
  GRtl: Boolean;
  GProbeRows, GProjectRows, GModuleRuns: Integer;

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

{ ---- the fixtures: sources only, the rows dcc printed are not read ---- }

procedure LoadProbes(const AFixture, AFile: string);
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
      GProbes[LCur].Fixture := AFixture;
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
      CloseFile
    else if LFileName <> '' then
      LText := LText + LLine + #13#10;
  end;
  CloseFile;
end;

procedure WriteText(const ADir, AName, AText: string);
var
  LPath: string;
begin
  LPath := TPath.Combine(ADir, AName.Replace('/', '\'));
  TDirectory.CreateDirectory(ExtractFilePath(LPath));
  TFile.WriteAllText(LPath, AText, TEncoding.ANSI);
end;

{ ---- the rows ---- }

// Every row of every model, file(line,col) severity code message, sorted;
// a row said twice stays twice.
function AllRows(AProj: TPasSemaProject): TArray<string>;
var
  LList: TList<string>;
  LId, LIdx: Integer;
  LM: TPasSemaModel;
  LFile: string;
begin
  LList := TList<string>.Create;
  try
    for LId := 0 to AProj.ModelCount - 1 do
    begin
      LM := AProj.Model(LId);
      if LM = nil then
        Continue;
      for LIdx := 0 to High(LM.Diags) do
      begin
        if (LM.Diags[LIdx].FileId >= 0) and
           (LM.Diags[LIdx].FileId <= High(LM.Tree.Source.FileNames)) then
          LFile := LM.Tree.Source.FileNames[LM.Diags[LIdx].FileId]
        else
          LFile := AProj.ModelFile(LId);
        LList.Add(Format('%s(%d,%d) %d %s %s', [LowerCase(LFile),
          LM.Diags[LIdx].Line, LM.Diags[LIdx].Col,
          Ord(LM.Diags[LIdx].Severity), LM.Diags[LIdx].Code,
          LM.Diags[LIdx].Msg]));
      end;
    end;
    LList.Sort(TComparer<string>.Construct(
      function(const A, B: string): Integer
      begin
        Result := CompareStr(A, B);
      end));
    Result := LList.ToArray;
  finally
    LList.Free;
  end;
end;

function CountCode(const ARows: TArray<string>; const ACode: string): Integer;
var
  LRow: string;
begin
  Result := 0;
  for LRow in ARows do
    if Pos(' ' + ACode + ' ', LRow) > 0 then
      Inc(Result);
end;

// Rows of A not in B and of B not in A (a multiset difference over the sorted
// arrays), the first few of each; '' when they are the same.
function Diff(const A, B: TArray<string>; const AALabel, ABLabel: string): string;
var
  LI, LJ, LN, LC: Integer;

  procedure Note(const ALabel, ARow: string);
  begin
    Inc(LN);
    if LN <= 6 then
      Result := Result + #13#10'      only ' + ALabel + ': ' + ARow;
  end;

begin
  Result := '';
  LI := 0;
  LJ := 0;
  LN := 0;
  while (LI < Length(A)) or (LJ < Length(B)) do
  begin
    if LI >= Length(A) then
      LC := 1
    else if LJ >= Length(B) then
      LC := -1
    else
      LC := CompareStr(A[LI], B[LJ]);
    if LC = 0 then
    begin
      Inc(LI);
      Inc(LJ);
    end
    else if LC < 0 then
    begin
      Note(AALabel, A[LI]);
      Inc(LI);
    end
    else
    begin
      Note(ABLabel, B[LJ]);
      Inc(LJ);
    end;
  end;
  if LN > 6 then
    Result := Result + #13#10'      ... ' + IntToStr(LN) + ' rows differ';
end;

{ ---- analyses ---- }

type
  TRun = record
    Dirs: TArray<string>;
    Root: string;
    Light: TArray<string>;
    Switches: TArray<string>;
    CodePage: Cardinal;
    Platform: TPasPlatform;
  end;

function Analyze(const ARun: TRun; AThreaded: Boolean): TPasSemaProject;
begin
  Result := TPasSemaProject.Create(ARun.Platform, ARun.Dirs, []);
  try
    Result.SingleThreaded := not AThreaded;
    Result.SwitchStart := PasStartOptState(ARun.Switches);
    Result.ReportOptions := [roHints, roWarnings];
    if ARun.CodePage <> 0 then
      Result.CodePage := ARun.CodePage
    else
      Result.CodePage := 1252;
    if ARun.Light <> nil then
      Result.LightPaths := ARun.Light;
    Result.AnalyzeProject(ARun.Root);
  except
    Result.Free;
    raise;
  end;
end;

function FullRows(const ARun: TRun; AThreaded: Boolean): TArray<string>;
var
  LProj: TPasSemaProject;
begin
  LProj := Analyze(ARun, AThreaded);
  try
    Result := AllRows(LProj);
  finally
    LProj.Free;
  end;
end;

// The edit and module run of WarnModuleRun.inc over the module AModule, its
// rows after it; the refusal as a single row.
function ModuleRows(const ARun: TRun; AThreaded: Boolean;
  const AModule: string): TArray<string>;
var
  LProj: TPasSemaProject;
  LId, LEnd: Integer;
  LText: string;
begin
  LProj := Analyze(ARun, AThreaded);
  try
    LId := LProj.ModelIdOf(AModule);
    if (LId < 0) or (LProj.Model(LId) = nil) or
       (Length(LProj.Model(LId).Tree.Source.Files) = 0) then
    begin
      Result := ['no model: ' + AModule];
      Exit;
    end;
    LText := LProj.Model(LId).Tree.Source.Files[0].Source;
    LEnd := Length(LText.TrimRight);
    Insert(' // edited', LText, LEnd + 1);
    LProj.DemoteText([AModule]);
    LProj.SetBuffer(AModule, LText, 1);
    if not LProj.AnalyzeModuleOnly(AModule) then
    begin
      Result := ['refused: ' + LProj.StageTimings];
      Exit;
    end;
    Inc(GModuleRuns);
    Result := AllRows(LProj);
  finally
    LProj.Free;
  end;
end;

// ST once and twice, MT AReps times: one check each.
procedure CheckFull(const AName: string; const ARun: TRun; AReps: Integer;
  AExpectRows: Boolean);
var
  LST, LST2, LMT: TArray<string>;
  LRep: Integer;
  LDiff: string;
begin
  LST := FullRows(ARun, False);
  Inc(GProjectRows, Length(LST));
  if AExpectRows then
    Ok(AName + ': the project reports rows [' + IntToStr(Length(LST)) + ']',
      Length(LST) > 0);
  LST2 := FullRows(ARun, False);
  LDiff := Diff(LST, LST2, 'the first single-threaded run', 'the second');
  Ok(AName + ': single-threaded twice, the same rows' + LDiff, LDiff = '');
  for LRep := 1 to AReps do
  begin
    LMT := FullRows(ARun, True);
    LDiff := Diff(LST, LMT, 'single-threaded', 'multi-threaded');
    Ok(Format('%s: multi-threaded run %d, the same %d rows%s',
      [AName, LRep, Length(LST), LDiff]), LDiff = '');
  end;
end;

procedure CheckModule(const AName: string; const ARun: TRun;
  const AModule: string; AReps: Integer);
var
  LST, LMT: TArray<string>;
  LRep: Integer;
  LDiff: string;
begin
  LST := ModuleRows(ARun, False, AModule);
  Ok(AName + ': the module run of ' + ExtractFileName(AModule) + ' ran [' +
    IfThen(Length(LST) = 1, LST[0], 'ok') + ']',
    (Length(LST) <> 1) or not (StartsText('refused', LST[0]) or
    StartsText('no model', LST[0])));
  for LRep := 1 to AReps do
  begin
    LMT := ModuleRows(ARun, True, AModule);
    LDiff := Diff(LST, LMT, 'single-threaded', 'multi-threaded');
    Ok(Format('%s: module run of %s, multi-threaded %d, the same %d rows%s',
      [AName, ExtractFileName(AModule), LRep, Length(LST), LDiff]),
      LDiff = '');
  end;
end;

{ ---- 1. every probe alone ---- }

procedure TestProbesAlone;
var
  LProbe: TProbe;
  LPair: TPair<string, string>;
  LDir, LDiff: string;
  LRun: TRun;
  LST, LMT: TArray<string>;
  LRep, LReps, LRan: Integer;
begin
  LRan := 0;
  for LProbe in GProbes do
  begin
    if LProbe.Rtl and not GRtl then
      Continue;
    LDir := FreshDir('alone_' + LProbe.Fixture + '_' + LProbe.Name);
    for LPair in LProbe.Files do
      WriteText(LDir, LPair.Key, LPair.Value);
    LRun.Root := TPath.Combine(LDir, LProbe.Files[0].Key);
    LRun.Switches := LProbe.Switches;
    LRun.CodePage := LProbe.CodePage;
    if LProbe.Name.EndsWith('_dcc32') then
      LRun.Platform := pfWin32
    else
      LRun.Platform := pfWin64;
    if LProbe.Rtl then
    begin
      LRun.Dirs := [LDir] + RtlDirs;
      LRun.Light := RtlDirs;
      LReps := 1;
    end
    else
    begin
      LRun.Dirs := [LDir];
      LRun.Light := nil;
      LReps := cProbeReps;
    end;
    LST := FullRows(LRun, False);
    Inc(GProbeRows, Length(LST));
    LDiff := '';
    for LRep := 1 to LReps do
    begin
      LMT := FullRows(LRun, True);
      LDiff := LDiff + Diff(LST, LMT, 'single-threaded', 'multi-threaded');
    end;
    Ok(Format('%s/%s: single- and multi-threaded (x%d), the same %d rows%s',
      [LProbe.Fixture, LProbe.Name, LReps, Length(LST), LDiff]), LDiff = '');
    Inc(LRan);
  end;
  Ok('the probes ran alone [' + IntToStr(LRan) + ']', LRan >= 300);
  Ok('the probes gave rows [' + IntToStr(GProbeRows) + ']', GProbeRows >= 500);
end;

{ ---- 2. the probes folded into units of a project ---- }

// A single-file probe program as a unit: the program header a unit header
// with an empty interface, the main block the initialization. False for a
// probe whose shape is not that.
function ProbeAsUnit(const AText, AUnit: string; out AOut: string): Boolean;
var
  LLines: TArray<string>;
  LIdx, LHead, LBegin, LEnd: Integer;
  LRow: string;
begin
  Result := False;
  LLines := AText.Replace(#13#10, #10).Split([#10]);
  LHead := -1;
  LBegin := -1;
  LEnd := -1;
  for LIdx := 0 to High(LLines) do
  begin
    LRow := LLines[LIdx];
    if (LHead < 0) and StartsText('program ', LRow) then
    begin
      if (Pos('uses', LowerCase(LRow)) > 0) or not LRow.TrimRight.EndsWith(';') then
        Exit;
      LHead := LIdx;
    end
    else if SameText(LRow.TrimRight, 'begin') then
      LBegin := LIdx
    else if SameText(LRow.Trim, 'end.') then
      LEnd := LIdx;
  end;
  if (LHead < 0) or (LBegin <= LHead) or (LEnd <= LBegin) then
    Exit;
  LLines[LHead] := 'unit ' + AUnit + ';'#13#10'interface'#13#10'implementation';
  LLines[LBegin] := 'initialization';
  AOut := string.Join(#13#10, LLines);
  Result := True;
end;

function FoldedUnits(ARtl: Boolean): TArray<TUnitSrc>;
var
  LProbe: TProbe;
  LText, LName: string;
  LNo: Integer;
  LUnit: TUnitSrc;
begin
  Result := nil;
  LNo := 0;
  for LProbe in GProbes do
  begin
    if (Length(LProbe.Files) <> 1) or (LProbe.Rtl <> ARtl) or
       (Length(LProbe.Switches) > 0) or LProbe.Name.EndsWith('_dcc32') then
      Continue;
    LName := Format('PU%s%d', [IfThen(ARtl, 'R', 'N'), LNo + 1]);
    if not ProbeAsUnit(LProbe.Files[0].Value, LName, LText) then
      Continue;
    Inc(LNo);
    LUnit.Name := LName;
    LUnit.Text := LText;
    LUnit.Rtl := ARtl;
    Result := Result + [LUnit];
  end;
end;

procedure TestFolded(ARtl: Boolean);
var
  LUnits, LPart: TArray<TUnitSrc>;
  LFrom, LCount, LBatch, LIdx: Integer;
  LDir, LRoot, LUses, LKind: string;
  LRun: TRun;
  LUnit: TUnitSrc;
begin
  LKind := IfThen(ARtl, 'rtl', 'plain');
  if ARtl and not GRtl then
    Exit;
  LUnits := FoldedUnits(ARtl);
  Ok(Format('folded probes (%s): the units [%d]', [LKind, Length(LUnits)]),
    Length(LUnits) >= 60);
  LFrom := 0;
  LBatch := 0;
  while LFrom < Length(LUnits) do
  begin
    LCount := Min(cBatch, Length(LUnits) - LFrom);
    LPart := Copy(LUnits, LFrom, LCount);
    Inc(LFrom, LCount);
    Inc(LBatch);
    LDir := FreshDir(Format('fold_%s_%d', [LKind, LBatch]));
    LUses := '';
    for LIdx := 0 to High(LPart) do
    begin
      LUnit := LPart[LIdx];
      WriteText(LDir, LUnit.Name + '.pas', LUnit.Text);
      LUses := LUses + IfThen(LUses = '', '', ', ') + LUnit.Name;
    end;
    LRoot := TPath.Combine(LDir, 'FoldRoot.dpr');
    WriteText(LDir, 'FoldRoot.dpr', 'program FoldRoot;'#13#10'uses ' + LUses +
      ';'#13#10'begin'#13#10'end.'#13#10);
    LRun.Root := LRoot;
    LRun.Platform := pfWin64;
    LRun.CodePage := 0;
    if ARtl then
    begin
      LRun.Dirs := [LDir] + RtlDirs;
      LRun.Light := RtlDirs;
    end
    else
    begin
      LRun.Dirs := [LDir];
      LRun.Light := nil;
    end;
    CheckFull(Format('folded %s project %d (%d units)', [LKind, LBatch,
      Length(LPart)]), LRun, cProjectReps div 2, True);
    CheckModule(Format('folded %s project %d', [LKind, LBatch]), LRun, LRoot,
      2);
    CheckModule(Format('folded %s project %d', [LKind, LBatch]), LRun,
      TPath.Combine(LDir, LPart[0].Name + '.pas'), 2);
    CheckModule(Format('folded %s project %d', [LKind, LBatch]), LRun,
      TPath.Combine(LDir, LPart[High(LPart)].Name + '.pas'), 2);
  end;
end;

{ ---- 3. generated projects ---- }

function Fill(const AText: string; AI, AA, AB, AP: Integer): string;
begin
  Result := AText.Replace('@I@', IntToStr(AI)).Replace('@A@', IntToStr(AA))
    .Replace('@B@', IntToStr(AB)).Replace('@P@', IntToStr(AP));
end;

// A library unit: constants, an inline routine, a deprecated and a platform
// routine, a record and an enum whose text is read from another unit.
function LibUnit(AK: Integer): string;
begin
  Result := Fill(
    'unit GL_@I@;'#13#10 +
    'interface'#13#10 +
    'const'#13#10 +
    '  GL_Count_@I@ = 3 + @I@;'#13#10 +
    '  GL_Flag_@I@ = False;'#13#10 +
    '  GL_Zero_@I@ = 0;'#13#10 +
    '  GL_Size_@I@ = SizeOf(Integer) * 2;'#13#10 +
    'type'#13#10 +
    '  TGL_@I@ = record'#13#10 +
    '    A: Integer;'#13#10 +
    '    B: Byte;'#13#10 +
    '  end;'#13#10 +
    '  TGLEnum_@I@ = (gl@I@a, gl@I@b, gl@I@c);'#13#10 +
    'function GL_Inl_@I@(X: Integer): Integer; inline;'#13#10 +
    'procedure GL_Old_@I@; deprecated ''use GL_New_@I@'';'#13#10 +
    'procedure GL_New_@I@;'#13#10 +
    'function GL_Plat_@I@: Integer; platform;'#13#10 +
    'implementation'#13#10 +
    'function GL_Inl_@I@(X: Integer): Integer;'#13#10 +
    'begin'#13#10 +
    '  Result := X + GL_Count_@I@;'#13#10 +
    'end;'#13#10 +
    'procedure GL_Old_@I@;'#13#10 +
    'begin'#13#10 +
    'end;'#13#10 +
    'procedure GL_New_@I@;'#13#10 +
    'begin'#13#10 +
    'end;'#13#10 +
    'function GL_Plat_@I@: Integer;'#13#10 +
    'begin'#13#10 +
    '  Result := @I@;'#13#10 +
    'end;'#13#10 +
    'end.'#13#10, AK, 0, 0, 0);
end;

// A unit of the generated project: A and B are the library units it uses, P
// the previous unit when it uses that too.
function GenUnit(AI, AA, AB, AP: Integer): string;
var
  LText: string;
begin
  LText :=
    'unit GU_@I@;'#13#10 +
    'interface'#13#10 +
    'uses GL_@A@, GL_@B@' + IfThen(AP > 0, ', GU_@P@', '') + ';'#13#10 +
    'const'#13#10 +
    '  GK_@I@ = @I@ + 2;'#13#10 +
    'type'#13#10 +
    '  TGR_@I@ = record'#13#10 +
    '    A: Integer;'#13#10 +
    '    B: Byte;'#13#10 +
    '  end;'#13#10 +
    '  TGC_@I@ = class'#13#10 +
    '  private'#13#10 +
    '    FNeverUsed: Integer;'#13#10 +
    '    procedure Hidden;'#13#10 +
    '  public'#13#10 +
    '    procedure Pub(X: Integer); virtual;'#13#10 +
    '  end;'#13#10 +
    '  TGD_@I@ = class(TGC_@I@)'#13#10 +
    '  public'#13#10 +
    '    procedure Pub(X: Integer);'#13#10 +
    '  end;'#13#10 +
    'procedure GP_@I@(X: Integer; const S: string);'#13#10 +
    'function GF_@I@(X: Integer): Integer;'#13#10 +
    'function GInl_@I@(X: Integer): Integer; inline;'#13#10 +
    'implementation'#13#10 +
    'procedure TGC_@I@.Hidden;'#13#10 +
    'begin'#13#10 +
    'end;'#13#10 +
    'procedure TGC_@I@.Pub(X: Integer);'#13#10 +
    'begin'#13#10 +
    'end;'#13#10 +
    'procedure TGD_@I@.Pub(X: Integer);'#13#10 +
    'begin'#13#10 +
    'end;'#13#10 +
    'function GInl_@I@(X: Integer): Integer;'#13#10 +
    'begin'#13#10 +
    '  Result := X + GK_@I@ + GL_Inl_@A@(X);'#13#10 +
    'end;'#13#10 +
    'procedure GP_@I@(X: Integer; const S: string);'#13#10 +
    'var'#13#10 +
    '  Unused1, Unused2: Integer;'#13#10 +
    '  I, Dead, Big: Integer;'#13#10 +
    '  Wide: string;'#13#10 +
    '  Ans: AnsiString;'#13#10 +
    '  R: TGL_@A@;'#13#10 +
    '  Q: TGR_@I@;'#13#10 +
    '  L: Int64;'#13#10 +
    '  Bt: Byte;'#13#10 +
    'begin'#13#10 +
    '  Dead := 1;'#13#10 +
    '  Dead := 2;'#13#10 +
    '  for I := 1 to GL_Count_@A@ do'#13#10 +
    '    Inc(X);'#13#10 +
    '  for I := GL_Zero_@B@ to GL_Zero_@B@ - 1 do'#13#10 +
    '    Inc(X);'#13#10 +
    '  for I := 5 to 1 do'#13#10 +
    '    Inc(X);'#13#10 +
    '  for I := 1 to GL_Size_@A@ do'#13#10 +
    '    Inc(X);'#13#10 +
    '  if GL_Flag_@A@ then'#13#10 +
    '    Inc(X);'#13#10 +
    '  if SizeOf(TGL_@B@) = 8 then'#13#10 +
    '    Inc(X);'#13#10 +
    '  if SizeOf(TGR_@I@) > GL_Count_@B@ then'#13#10 +
    '    Inc(X);'#13#10 +
    '  GL_Old_@A@;'#13#10 +
    '  GL_Old_@B@;'#13#10 +
    '  X := GL_Plat_@A@ + GL_Inl_@B@(X) + GInl_@I@(X);'#13#10 +
    '  Ans := ''abc'';'#13#10 +
    '  Wide := Ans;'#13#10 +
    '  Ans := Wide + S;'#13#10 +
    '  L := X;'#13#10 +
    '  Big := L;'#13#10 +
    '  Bt := Big;'#13#10 +
    '  R.A := Bt;'#13#10 +
    '  Q.B := R.B;'#13#10 +
    '  case TGLEnum_@A@(X) of'#13#10 +
    '    gl@A@a: Inc(X);'#13#10 +
    '  end;'#13#10 +
    IfThen(AP > 0,
      '  for I := 1 to GK_@P@ do'#13#10 +
      '    Inc(X, GInl_@P@(I));'#13#10, '') +
    'end;'#13#10 +
    'function GF_@I@(X: Integer): Integer;'#13#10 +
    'var'#13#10 +
    '  T: Integer;'#13#10 +
    '  Obj: TGD_@I@;'#13#10 +
    'begin'#13#10 +
    '  if X > 0 then'#13#10 +
    '    Result := 1;'#13#10 +
    '  Inc(T);'#13#10 +
    '  Obj.Pub(T);'#13#10 +
    'end;'#13#10 +
    'end.'#13#10;
  Result := Fill(LText, AI, AA, AB, AP);
end;

// The project: AUnits units over ALibs library units, in ADir\src and
// ADir\lib; returns the root's path.
function GenProject(const ADir: string; AUnits, ALibs: Integer): string;
var
  LI, LA, LB, LP: Integer;
  LUses, LBody: string;
begin
  LUses := '';
  LBody := '';
  for LI := 1 to ALibs do
    WriteText(ADir, 'lib\GL_' + IntToStr(LI) + '.pas', LibUnit(LI));
  for LI := 1 to AUnits do
  begin
    LA := LI mod ALibs + 1;
    LB := (LI * 3) mod ALibs + 1;
    if LI mod 3 = 0 then
      LP := LI - 1
    else
      LP := 0;
    WriteText(ADir, 'src\GU_' + IntToStr(LI) + '.pas', GenUnit(LI, LA, LB, LP));
    LUses := LUses + IfThen(LUses = '', '', ', ') + 'GU_' + IntToStr(LI);
    LBody := LBody + Format('  GP_%d(GK_%d, '''');'#13#10, [LI, LI]) +
      Format('  if GInl_%d(GK_%d) > GK_%d then Inc(N);'#13#10, [LI, LI, LI]);
  end;
  Result := TPath.Combine(ADir, 'src\GenRoot.dpr');
  WriteText(ADir, 'src\GenRoot.dpr', 'program GenRoot;'#13#10'uses ' + LUses +
    ';'#13#10'var'#13#10'  N: Integer;'#13#10'begin'#13#10 +
    '  for N := 1 to GK_1 do'#13#10'    GP_1(N, '''');'#13#10 + LBody +
    'end.'#13#10);
end;

procedure TestGenerated(const AName: string; AUnits, ALibs: Integer;
  ALight: Boolean);
var
  LDir, LRoot: string;
  LRun: TRun;
  LRows: TArray<string>;
begin
  LDir := FreshDir('gen_' + AName);
  LRoot := GenProject(LDir, AUnits, ALibs);
  LRun.Root := LRoot;
  LRun.Dirs := [TPath.Combine(LDir, 'src'), TPath.Combine(LDir, 'lib')];
  LRun.Platform := pfWin64;
  LRun.CodePage := 0;
  if ALight then
    LRun.Light := [TPath.Combine(LDir, 'lib')]
  else
    LRun.Light := nil;
  LRows := FullRows(LRun, False);
  Ok(Format('%s: the generated rows are of many kinds [%d rows; W1000 %d, ' +
    'H2164 %d, H2077 %d, W1035 %d, W1036 %d, H2219 %d]', [AName, Length(LRows),
    CountCode(LRows, 'W1000'), CountCode(LRows, 'H2164'),
    CountCode(LRows, 'H2077'), CountCode(LRows, 'W1035'),
    CountCode(LRows, 'W1036'), CountCode(LRows, 'H2219')]),
    (CountCode(LRows, 'W1000') >= AUnits) and
    (CountCode(LRows, 'H2164') >= AUnits) and
    (CountCode(LRows, 'H2077') >= AUnits) and
    (CountCode(LRows, 'W1035') >= AUnits) and
    (CountCode(LRows, 'W1036') >= AUnits));
  CheckFull(AName, LRun, cProjectReps, True);
  CheckModule(AName, LRun, LRoot, cModuleReps);
  CheckModule(AName, LRun, TPath.Combine(LDir, 'src\GU_1.pas'), cModuleReps);
  CheckModule(AName, LRun, TPath.Combine(LDir, 'src\GU_' +
    IntToStr(AUnits div 2) + '.pas'), cModuleReps);
  CheckModule(AName, LRun, TPath.Combine(LDir, 'src\GU_' +
    IntToStr(AUnits) + '.pas'), cModuleReps);
  if not ALight then
    CheckModule(AName, LRun, TPath.Combine(LDir, 'lib\GL_1.pas'), cModuleReps);
end;

var
  GMark: Cardinal;

// Progress only, for whoever waits: never a check.
procedure Mark(const AWhat: string);
begin
  Writeln(Format('  %s done at +%d ms', [AWhat, GetTickCount - GMark]));
end;

procedure LoadAll;
var
  LName: string;
begin
  for LName in cFixtures do
    LoadProbes(LName, TPath.Combine(ExtractFilePath(ParamStr(0)),
      '..\fixtures\' + LName + '\probes.txt'));
end;

begin
  GCounter.Init;
  GMark := GetTickCount;
  GDir := TPath.Combine(TPath.GetTempPath, 'PasTreeWarnThreadsSmoke_' +
    IntToStr(GetCurrentProcessId));
  try
    try
      TDirectory.CreateDirectory(GDir);
      GRtl := TDirectory.Exists(RtlDirs[0]);
      Ok('the Studio''s RTL sources are there for the rtl probes', GRtl);
      LoadAll;
      Ok('the fixtures hold the probes [' + IntToStr(Length(GProbes)) + ']',
        Length(GProbes) >= 500);
      Mark('start');
      TestGenerated('generated_60', 60, 8, False);
      Mark('generated');
      TestGenerated('generated_light_80', 80, 12, True);
      Mark('generated light');
      TestFolded(False);
      Mark('folded plain');
      TestFolded(True);
      Mark('folded rtl');
      TestProbesAlone;
      Mark('probes alone');
      Writeln(Format('  %d probe row(s), %d project row(s), %d module run(s)',
        [GProbeRows, GProjectRows, GModuleRuns]));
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
  if GCounter.Finish('WarnThreadsSmoke') then
    ExitCode := 1;
end.
