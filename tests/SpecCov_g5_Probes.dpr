program SpecCov_g5_Probes;

{
  Spec chapters 11-14 (classes, inheritance, properties/events, interfaces):
  probe programs and the rows dcc64 37.0 printed for them
  (fixtures\speccov-g5\probes.txt, written by local tooling that compiles
  each probe). A probe passes when a full analysis reports, for the codes it
  tracks, exactly the (file, line, code) rows dcc printed. Every error code
  is tracked; of the warnings and hints only the set in DEFAULT_CODES, or the
  header word codes=A,B of a probe. Format as DeclWarnSmoke's fixture.
}

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.StrUtils,
  System.Classes,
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

type
  TProbe = record
    Name: string;
    All: Boolean;                           // every error row, not the first
    Codes: string;                          // ' W1000 H2219 ' tracked beyond E
    Files: TArray<TPair<string, string>>;   // name, text; the first is the root
    Rows: TArray<string>;                   // `file(line) code`
  end;

const
  DEFAULT_CODES = ' W1000 W1009 W1010 W1020 W1029 W1055 H2219 H2269 H2365 ' +
    'H2509 ';

var
  GCounter: TPasSuiteCounter;
  GProbes: TArray<TProbe>;
  GDir: string;
  GProbeDir: string;   // the directory of the probe being analyzed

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
      GProbes[LCur].Codes := DEFAULT_CODES;
      LHead := Copy(LLine, 5, MaxInt).Trim;
      GProbes[LCur].Name := LHead.Split([' '])[0];
      for LWord in LHead.Split([' ']) do
      begin
        if LWord = 'all' then
          GProbes[LCur].All := True;
        if LWord.StartsWith('codes=') then
          GProbes[LCur].Codes := ' ' + Copy(LWord, 7, MaxInt).Replace(',', ' ')
            + ' ';
      end;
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
        GProbes[LCur].Rows := GProbes[LCur].Rows +
          [string.Join(' ', Copy(LLine, 4, MaxInt).Split([' ']), 0, 2)];
    end
    else if LFileName <> '' then
      LText := LText + LLine + #13#10;
  end;
  CloseFile;
end;

procedure WriteProbe(const AProbe: TProbe; const ADir: string);
var
  LPair: TPair<string, string>;
begin
  for LPair in AProbe.Files do
    TFile.WriteAllText(TPath.Combine(ADir, LPair.Key), LPair.Value,
      TEncoding.ANSI);
end;

function StudioRoot: string;
begin
  Result := ExcludeTrailingPathDelimiter(GetEnvironmentVariable('BDS'));
  if Result = '' then
    Result := 'C:\Program Files (x86)\Embarcadero\Studio\37.0';
end;

// The library the probes see: the Studio's win64 .dcu directory, as a host
// reads it (System, SysUtils, Classes ... with no source).
function LibDirs: TArray<string>;
begin
  Result := [StudioRoot + '\lib\win64\release'];
end;

function Tracked(const AProbe: TProbe; const ACode: string): Boolean;
begin
  Result := (ACode <> '') and ((ACode[1] = 'E') or
    (Pos(' ' + ACode + ' ', AProbe.Codes) > 0));
end;

function ProjectRows(AProj: TPasSemaProject; const AProbe: TProbe):
  TArray<string>;
var
  LSet: TDictionary<string, Byte>;
  LId, LIdx: Integer;
  LM: TPasSemaModel;
  LFile, LCode: string;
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
        LCode := LM.Diags[LIdx].Code;
        // a warning the state raises is an error with its number
        if (LCode <> '') and (LCode[1] = 'E') and
           Tracked(AProbe, 'W' + Copy(LCode, 2, 4)) then
          LCode := 'W' + Copy(LCode, 2, 4);
        if not Tracked(AProbe, LCode) then
          Continue;
        if (LM.Diags[LIdx].FileId >= 0) and
           (LM.Diags[LIdx].FileId <= High(LM.Tree.Source.FileNames)) then
          LFile := LM.Tree.Source.FileNames[LM.Diags[LIdx].FileId]
        else
          LFile := AProj.ModelFile(LId);
        if not LFile.StartsWith(GProbeDir, True) then
          Continue;   // a unit of the library
        LSet.AddOrSetValue(Format('%s(%d) %s', [ExtractFileName(LFile),
          LM.Diags[LIdx].Line, LCode]), 0);
      end;
    end;
    Result := LSet.Keys.ToArray;
    TArray.Sort<string>(Result);
  finally
    LSet.Free;
  end;
end;

function RowLine(const ARow: string): Integer;
var
  LP: Integer;
begin
  LP := Pos('(', ARow);
  Result := StrToIntDef(Copy(ARow, LP + 1, Pos(')', ARow) - LP - 1), 0);
end;

function RowCode(const ARow: string): string;
begin
  Result := Copy(ARow, Pos(' ', ARow) + 1, MaxInt);
end;

function IsErr(const ARow: string): Boolean;
begin
  Result := RowCode(ARow).StartsWith('E');
end;

// The rows of the code kinds the probe tracks, as dcc printed them
// (ADcc) or sorted (pastree). Without the probe's word `all` only the
// FIRST error is compared: dcc's later errors are its recovery from the
// first, not a rule of the spec.
// dcc says no hint or warning once it has said an error: of such a probe only
// the first error is judged, unless the probe's word is `all`.
function DccHasError(const AProbe: TProbe): Boolean;
var
  LRow: string;
begin
  for LRow in AProbe.Rows do
    if IsErr(LRow) then
      Exit(True);
  Result := False;
end;

function Expected(const AProbe: TProbe): TArray<string>;
var
  LRow: string;
  LFirst: string;
begin
  Result := nil;
  LFirst := '';
  for LRow in AProbe.Rows do
    if Tracked(AProbe, RowCode(LRow)) then
    begin
      if not IsErr(LRow) and not AProbe.All and DccHasError(AProbe) then
        Continue
      else if not IsErr(LRow) or AProbe.All then
      begin
        if not TArray.Contains<string>(Result, LRow) then
          Result := Result + [LRow];
      end
      else if LFirst = '' then
        LFirst := LRow;
    end;
  if LFirst <> '' then
    Result := Result + [LFirst];
  TArray.Sort<string>(Result);
end;

// pastree's rows in the same form. Of the errors: dcc's first one if
// pastree says it, with any error pastree says on an EARLIER line that dcc
// does not print at all; if pastree does not say it, every error it says.
function Reduce(const AProbe: TProbe; const AActual, AExpected: TArray<string>):
  TArray<string>;
var
  LRow, LDccErr: string;
begin
  if AProbe.All then
    Exit(AActual);
  Result := nil;
  LDccErr := '';
  for LRow in AExpected do
    if IsErr(LRow) then
      LDccErr := LRow;
  for LRow in AActual do
    if not IsErr(LRow) then
    begin
      if not DccHasError(AProbe) then
        Result := Result + [LRow];
    end
    else if (LDccErr = '') or (LRow = LDccErr) then
      Result := Result + [LRow]
    else if (RowLine(LRow) < RowLine(LDccErr)) and
            not TArray.Contains<string>(AProbe.Rows, LRow) then
      Result := Result + [LRow]
    else if not TArray.Contains<string>(AActual, LDccErr) then
      Result := Result + [LRow];
  TArray.Sort<string>(Result);
end;

function Diff(const A, B: TArray<string>): string;
var
  LRow: string;
begin
  Result := '';
  for LRow in A do
    if not TArray.Contains<string>(B, LRow) then
      Result := Result + #13#10'      only dcc: ' + LRow;
  for LRow in B do
    if not TArray.Contains<string>(A, LRow) then
      Result := Result + #13#10'      only pastree: ' + LRow;
end;

procedure TestProbes;
var
  LProbe: TProbe;
  LDir, LDiff: string;
  LProj: TPasSemaProject;
  LExp: TArray<string>;
begin
  for LProbe in GProbes do
  begin
    LDir := TPath.Combine(GDir, LProbe.Name);
    TDirectory.CreateDirectory(LDir);
    WriteProbe(LProbe, LDir);
    GProbeDir := LDir;
    LProj := TPasSemaProject.Create(pfWin64, [LDir] + LibDirs, []);
    try
      LProj.SwitchStart := PasStartOptState([]);
      LProj.ReportOptions := [roWarnings, roHints];
      LProj.ReportVisibility := True;   // E2361 / E2362 are opt-in
      LProj.DccErrorCut := GetEnvironmentVariable('G5NOCUT') = '';
      LProj.AnalyzeProject(TPath.Combine(LDir, LProbe.Files[0].Key));
      if GetEnvironmentVariable('G5DEBUG') = LProbe.Name then
        for var LId := 0 to LProj.ModelCount - 1 do
          if LProj.Model(LId) <> nil then
            for var LIdx := 0 to High(LProj.Model(LId).Diags) do
              Writeln('  DBG ', LProj.ModelFile(LId), ' ',
                LProj.Model(LId).Diags[LIdx].Line, ' ',
                LProj.Model(LId).Diags[LIdx].Code);
      LExp := Expected(LProbe);
      LDiff := Diff(LExp, Reduce(LProbe, ProjectRows(LProj, LProbe), LExp));
      GCounter.Ok(Format('%s: dcc''s %d row(s)%s', [LProbe.Name,
        Length(LExp), LDiff]), LDiff = '');
    finally
      LProj.Free;
    end;
  end;
end;

begin
  GCounter.Init;
  GDir := TPath.Combine(TPath.GetTempPath, 'PasTreeSpecCovG5_' +
    IntToStr(TThread.CurrentThread.ThreadID));
  try
    try
      TDirectory.CreateDirectory(GDir);
      LoadProbes(TPath.Combine(ExtractFilePath(ParamStr(0)),
        '..\fixtures\speccov-g5\probes.txt'));
      GCounter.Ok('the fixture holds the probes', Length(GProbes) >= 1);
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
  if GCounter.Finish('SpecCov_g5_Probes') then
    ExitCode := 1;
end.
