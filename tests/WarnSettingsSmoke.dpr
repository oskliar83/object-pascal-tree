program WarnSettingsSmoke;

(*
  The settings stack of the hints and warnings (docs/hints-and-warnings.md,
  spec 1.3.6): every id PasTree emits, one minimal source each, against every
  way a project or a source can set it - dcc's default, `-W-NAME` / `-W+NAME`
  / `-W^NAME`, `-W-` / `-W^`, `-H-`, `{$WARN NAME ON|OFF|ERROR|DEFAULT}`,
  `{$WARNINGS ON|OFF|ERROR}`, `{$HINTS ON|OFF}`, `{$PUSHOPT}` / `{$POPOPT}`,
  the directive over a project switch in both directions, and the cross
  cases (`{$HINTS OFF}` does not silence a warning, `{$WARNINGS OFF}` and
  `-W-` do not silence a hint).

  The cases are DATA: fixtures\warnsettings\probes.txt holds, per id, the
  source (two instances of the construct around a MID marker line, a PRE
  marker before both, so a directive can be tried before everything, between the two
  and as push / pop) and per state (`## name | switches | pre | mid`) the rows
  dcc64 printed, and, after `=32`, the rows dcc32 printed where they differ.
  Nothing is written by hand: local/warnsettings/gen.js (kept in the
  author's worktree, not tracked) runs both compilers and writes the file.
  A row raised to an error is dcc's `E` row, text included; a row that names
  a path says `%DIR%` for the probe's directory. The cases named `CUT.*`
  and `USE.*` are whole sources with a list of switches of their own: what
  dcc leaves unsaid after an error (spec 1.3.6) and the unit variables a
  deleted Initialize / Finalize names (spec 3.3.3).

  Every state is analyzed for Win64 AND Win32 and must give dcc's rows -
  file, line, code and text, a row printed twice counting once. A second leg
  writes a .dproj carrying the state as `DCC_<NAME>` = false / true / error
  (`DCC_Warnings`, `DCC_Hints`) for a handful of ids, analyzes it through
  TPasDProj.WarnSwitches, and must give the rows the command line gave.
*)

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
  PasTree.DProj in '..\source\PasTree.DProj.pas',
  PasTree.Ast in '..\source\PasTree.Ast.pas',
  PasTree.Parser in '..\source\PasTree.Parser.pas',
  PasTree.Sema.Diagnostics in '..\source\PasTree.Sema.Diagnostics.pas',
  PasTree.Sema.Model in '..\source\PasTree.Sema.Model.pas',
  PasTree.Sema.Project in '..\source\PasTree.Sema.Project.pas',
  PasTree.TestKit in 'PasTree.TestKit.pas';

type
  TState = record
    Name: string;
    Switches: TArray<string>;
    Pre, Mid: string;
    Rows64, Rows32: TArray<string>;   // `file(line) code message`, sorted
    Has32: Boolean;                   // the fixture holds its own Win32 rows
  end;

  TIdCase = record
    Id: string;                       // W1023, H2164
    Rtl: Boolean;
    CodePage: Cardinal;
    Files: TArray<TPair<string, string>>;   // name, text; the first is the root
    Variants: TArray<TState>;
  end;

var
  GCounter: TPasSuiteCounter;
  GCases: TArray<TIdCase>;
  GDir: string;
  GCurDir: string;       // what `%DIR%` stands for in a row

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

{ ---- the fixture ---- }

procedure SortRows(var ARows: TArray<string>);
begin
  TArray.Sort<string>(ARows);
end;

procedure LoadCases(const AFile: string);
var
  LLine, LText, LFileName, LWord: string;
  LCase, LVar: Integer;
  LParts: TArray<string>;
  LInVar: Boolean;

  procedure CloseFile;
  begin
    if (LCase >= 0) and (LFileName <> '') then
      GCases[LCase].Files := GCases[LCase].Files +
        [TPair<string, string>.Create(LFileName, LText)];
    LFileName := '';
    LText := '';
  end;

begin
  LCase := -1;
  LVar := -1;
  LFileName := '';
  LText := '';
  LInVar := False;
  for LLine in TFile.ReadAllText(AFile).Replace(#13#10, #10).Split([#10]) do
  begin
    if LLine.StartsWith('### ') then
    begin
      CloseFile;
      SetLength(GCases, Length(GCases) + 1);
      LCase := High(GCases);
      LInVar := False;
      for LWord in Copy(LLine, 5, MaxInt).Trim.Split([' '],
        TStringSplitOptions.ExcludeEmpty) do
        if GCases[LCase].Id = '' then
          GCases[LCase].Id := LWord
        else if LWord = 'rtl' then
          GCases[LCase].Rtl := True
        else if LWord.StartsWith('cp=') then
          GCases[LCase].CodePage := Cardinal(StrToIntDef(Copy(LWord, 4, MaxInt), 0));
    end
    else if LLine.StartsWith('@@ ') and not LInVar then
    begin
      CloseFile;
      LFileName := Copy(LLine, 4, MaxInt).Trim;
    end
    else if LLine.StartsWith('## ') then
    begin
      CloseFile;
      LInVar := True;
      SetLength(GCases[LCase].Variants, Length(GCases[LCase].Variants) + 1);
      LVar := High(GCases[LCase].Variants);
      LParts := Copy(LLine, 4, MaxInt).Split(['|']);
      with GCases[LCase].Variants[LVar] do
      begin
        Name := Trim(LParts[0]);
        if Trim(LParts[1]) <> '' then
          Switches := Trim(LParts[1]).Split([' '], TStringSplitOptions.ExcludeEmpty);
        Pre := Trim(LParts[2]);
        Mid := Trim(LParts[3]);
      end;
    end
    else if LLine.StartsWith('== ') then
      GCases[LCase].Variants[LVar].Rows64 :=
        GCases[LCase].Variants[LVar].Rows64 + [Copy(LLine, 4, MaxInt)]
    else if LLine.StartsWith('=32') then
    begin
      GCases[LCase].Variants[LVar].Has32 := True;
      if LLine.StartsWith('=32 ') then
        GCases[LCase].Variants[LVar].Rows32 :=
          GCases[LCase].Variants[LVar].Rows32 + [Copy(LLine, 5, MaxInt)];
    end
    else if LFileName <> '' then
      LText := LText + LLine + #13#10;
  end;
  CloseFile;
  for LCase := 0 to High(GCases) do
    for LVar := 0 to High(GCases[LCase].Variants) do
    begin
      SortRows(GCases[LCase].Variants[LVar].Rows64);
      if GCases[LCase].Variants[LVar].Has32 then
        SortRows(GCases[LCase].Variants[LVar].Rows32)
      else
        GCases[LCase].Variants[LVar].Rows32 := GCases[LCase].Variants[LVar].Rows64;
    end;
end;

procedure WriteCase(const ACase: TIdCase; const AVar: TState;
  const ADir: string);
var
  LPair: TPair<string, string>;
  LPath: string;
begin
  for LPair in ACase.Files do
  begin
    LPath := TPath.Combine(ADir, LPair.Key);
    TFile.WriteAllText(LPath, LPair.Value.Replace('{{PRE}}', AVar.Pre)
      .Replace('{{MID}}', AVar.Mid), TEncoding.ANSI);
  end;
end;

{ ---- the rows ---- }

function IsRowCode(const ACode: string): Boolean;
begin
  Result := (Length(ACode) = 5) and
    (CharInSet(ACode[1], ['W', 'H']) or
     ((ACode[1] = 'E') and (ACode[2] = '1')));
end;

// Every H / W row and every E1xxx one (a warning raised), `file(line) code
// message`, sorted and each once. A raised warning's own code stays W in the
// diagnostic; its message is dcc's E row.
function ProjectRows(AProj: TPasSemaProject; const AOnlyFile: string): TArray<string>;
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
        if not IsRowCode(LM.Diags[LIdx].Code) then
          Continue;
        if (LM.Diags[LIdx].FileId >= 0) and
           (LM.Diags[LIdx].FileId <= High(LM.Tree.Source.FileNames)) then
          LFile := LM.Tree.Source.FileNames[LM.Diags[LIdx].FileId]
        else
          LFile := AProj.ModelFile(LId);
        LFile := ExtractFileName(LFile);
        if (AOnlyFile <> '') and (LowerCase(LFile) <> AOnlyFile) then
          Continue;
        LSet.AddOrSetValue(Format('%s(%d) %s', [LFile, LM.Diags[LIdx].Line,
          StringReplace(LM.Diags[LIdx].Msg, GCurDir, '%DIR%',
          [rfReplaceAll, rfIgnoreCase])]), 0);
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

{$I WarnModuleRun.inc}

function Analyze(const ACase: TIdCase; const ASwitches: array of string;
  APlatform: TPasPlatform; const ADir: string): TPasSemaProject;
var
  LRoot: string;
begin
  LRoot := TPath.Combine(ADir, ACase.Files[0].Key);
  if ACase.Rtl then
    Result := TPasSemaProject.Create(APlatform, [ADir] + RtlDirs, [])
  else
    Result := TPasSemaProject.Create(APlatform, [ADir], []);
  try
    Result.SwitchStart := PasStartOptState(ASwitches);
    Result.ReportOptions := [roWarnings, roHints];
    Result.DccErrorCut := True;   // the probes hold dcc's rows
    if ACase.CodePage <> 0 then
      Result.CodePage := ACase.CodePage
    else
      Result.CodePage := 1252;
    if ACase.Rtl then
      Result.LightPaths := RtlDirs;
    Result.AnalyzeProject(LRoot);
  except
    Result.Free;
    raise;
  end;
end;

function PlatName(APlatform: TPasPlatform): string;
begin
  Result := IfThen(APlatform = pfWin64, 'Win64', 'Win32');
end;

function ExpectedOf(const AVar: TState; APlatform: TPasPlatform): TArray<string>;
begin
  if APlatform = pfWin64 then
    Result := AVar.Rows64
  else
    Result := AVar.Rows32;
end;

{ ---- the command-line leg ---- }

var
  GChecks: Integer;

procedure TestCommandLine(RtlThere: Boolean);
var
  LCase: TIdCase;
  LVar: TState;
  LDir, LDiff: string;
  LProj: TPasSemaProject;
  LPlatform: TPasPlatform;
begin
  for LCase in GCases do
  begin
    if LCase.Rtl and not RtlThere then
      Continue;
    LDir := FreshDir('id_' + LCase.Id);
    GCurDir := LDir;
    for LVar in LCase.Variants do
    begin
      WriteCase(LCase, LVar, LDir);
      for LPlatform in [pfWin64, pfWin32] do
      begin
        LProj := Analyze(LCase, LVar.Switches, LPlatform, LDir);
        try
          Inc(GChecks);
          Ok(Format('%s / %s (%s)%s%s', [LCase.Id, LVar.Name,
            PlatName(LPlatform), IfThen(Same(ExpectedOf(LVar, LPlatform),
            ProjectRows(LProj, ''), LDiff), '', LDiff), '']), LDiff = '');
          if (LVar.Name = 'd') and (LPlatform = pfWin64) then
          begin
            LDiff := ModuleRunDiff(LProj, TPath.Combine(LDir,
              LCase.Files[0].Key));
            Inc(GChecks);
            Ok(Format('%s: the same rows after an edit and a module run%s',
              [LCase.Id, LDiff]), LDiff = '');
          end;
        finally
          LProj.Free;
        end;
      end;
    end;
  end;
end;

{ ---- the .dproj leg ---- }

const
  DPROJ_HEAD =
    '<Project xmlns="http://schemas.microsoft.com/developer/msbuild/2003">'#10 +
    '  <PropertyGroup>'#10 +
    '    <MainSource>p.dpr</MainSource>'#10 +
    '    <Base>True</Base>'#10 +
    '    <Config Condition="''$(Config)''==''''">Debug</Config>'#10 +
    '    <Platform Condition="''$(Platform)''==''''">Win64</Platform>'#10 +
    '  </PropertyGroup>'#10 +
    '  <PropertyGroup Condition="''$(Base)''!=''''">'#10;
  DPROJ_TAIL =
    '  </PropertyGroup>'#10 +
    '</Project>'#10;

// The ids whose states go through a .dproj as well (each has a DCC_ property).
const
  DPROJ_IDS: array[0..10] of string = ('W1000', 'W1010', 'W1012', 'W1023',
    'W1035', 'W1047', 'W1057', 'W1059', 'W1071', 'W1073', 'H2164');

// One property line for a switch of a variant: '' where the switch is not one
// a .dproj carries (more than one switch).
function PropLineOf(const ASwitch: string; out AEffective: Boolean): string;
var
  LName: string;
  LIdx: Integer;
begin
  Result := '';
  AEffective := True;
  if ASwitch = '-H-' then
    Exit('    <DCC_Hints>false</DCC_Hints>'#10);
  if ASwitch = '-W-' then
    Exit('    <DCC_Warnings>false</DCC_Warnings>'#10);
  if ASwitch = '-W^' then
    Exit('    <DCC_Warnings>error</DCC_Warnings>'#10);
  if (Length(ASwitch) < 4) or not CharInSet(ASwitch[3], ['+', '-', '^']) then
    Exit;
  LName := Copy(ASwitch, 4, MaxInt);
  LIdx := PasWarnIdOfName(LName);
  if (LIdx < 0) or (PAS_WARN_IDS[LIdx].Prop = '') then
    Exit;
  case ASwitch[3] of
    '+': Result := Format('    <%s>true</%s>'#10, [PAS_WARN_IDS[LIdx].Prop,
           PAS_WARN_IDS[LIdx].Prop]);
    '-': Result := Format('    <%s>false</%s>'#10, [PAS_WARN_IDS[LIdx].Prop,
           PAS_WARN_IDS[LIdx].Prop]);
    '^': Result := Format('    <%s>error</%s>'#10, [PAS_WARN_IDS[LIdx].Prop,
           PAS_WARN_IDS[LIdx].Prop]);
  end;
  // MSBuild's task passes a switch only where the value differs from the
  // task's own default (PasWarnSwitchesOfProps): `false` of an id the task
  // holds off, `true` of one it holds on, pass nothing.
  case ASwitch[3] of
    '-': AEffective := PAS_WARN_IDS[LIdx].PropDefaultOn;
    '+': AEffective := not PAS_WARN_IDS[LIdx].PropDefaultOn;
  end;
end;

function VariantWith(const ACase: TIdCase; const APre, AMid: string;
  ANoSwitch: Boolean; const ASwitch: string): Integer;
var
  LIdx: Integer;
begin
  for LIdx := 0 to High(ACase.Variants) do
    if (ACase.Variants[LIdx].Pre = APre) and (ACase.Variants[LIdx].Mid = AMid) and
       (ANoSwitch = (Length(ACase.Variants[LIdx].Switches) = 0)) and
       (ANoSwitch or (ACase.Variants[LIdx].Switches[0] = ASwitch)) then
      Exit(LIdx);
  Result := -1;
end;

procedure TestDProj(RtlThere: Boolean);
var
  LCase: TIdCase;
  LVar, LExp: TState;
  LDir, LDiff, LProp, LId: string;
  LEffective, LFound: Boolean;
  LIdx, LDone: Integer;
  LD: TPasDProj;
  LProj: TPasSemaProject;
  LPlatform: TPasPlatform;
begin
  LDone := 0;
  for LId in DPROJ_IDS do
  begin
    LFound := False;
    for LCase in GCases do
      if LCase.Id = LId then
      begin
        LFound := True;
        Break;
      end;
    if not LFound then
      Continue;
    if LCase.Rtl and not RtlThere then
      Continue;
    LDir := FreshDir('dp_' + LCase.Id);
    GCurDir := LDir;
    for LVar in LCase.Variants do
    begin
      if Length(LVar.Switches) > 1 then
        Continue;
      if Length(LVar.Switches) = 0 then
        LProp := ''
      else
      begin
        LProp := PropLineOf(LVar.Switches[0], LEffective);
        if LProp = '' then
          Continue;
      end;
      // What the task passes: nothing for a value equal to its default.
      LExp := LVar;
      if (LProp <> '') and not LEffective then
      begin
        LIdx := VariantWith(LCase, LVar.Pre, LVar.Mid, True, '');
        if LIdx < 0 then
          Continue;
        LExp := LCase.Variants[LIdx];
      end;
      WriteCase(LCase, LVar, LDir);
      TFile.WriteAllText(TPath.Combine(LDir, 'p.dproj'),
        DPROJ_HEAD + LProp + DPROJ_TAIL);
      for LPlatform in [pfWin64, pfWin32] do
      begin
        if (LPlatform = pfWin32) and (LId <> 'W1023') and (LId <> 'W1073') then
          Continue;
        LD := TPasDProj.Create;
        try
          Ok(Format('dproj %s / %s: loads', [LId, LVar.Name]),
            LD.Load(TPath.Combine(LDir, 'p.dproj'), PlatName(LPlatform)));
          LProj := Analyze(LCase, LD.Switches + LD.WarnSwitches, LD.Platform,
            LDir);
          try
            Inc(GChecks);
            Inc(LDone);
            Ok(Format('dproj %s / %s (%s) [%s]%s', [LId, LVar.Name,
              PlatName(LPlatform), string.Join(' ', LD.WarnSwitches),
              IfThen(Same(ExpectedOf(LExp, LPlatform), ProjectRows(LProj, ''),
              LDiff), '', LDiff)]), LDiff = '');
          finally
            LProj.Free;
          end;
        finally
          LD.Free;
        end;
      end;
    end;
  end;
  Ok('the .dproj leg ran', LDone > 100);
end;

{ ---- the table against the fixture ---- }

procedure TestCoverage;
var
  LCase: TIdCase;
  LNames: TStringList;
  LKnownOn, LKnownOff: Integer;
  LVar: TState;
  LIdx, LNum: Integer;
begin
  Ok('the fixture holds the ids', Length(GCases) >= 60);
  LNames := TStringList.Create;
  try
    LNames.Sorted := True;
    for LCase in GCases do
    begin
      Ok(LCase.Id + ': the id is not listed twice', LNames.IndexOf(LCase.Id) < 0);
      LNames.Add(LCase.Id);
    end;
  finally
    LNames.Free;
  end;
  LKnownOn := 0;
  LKnownOff := 0;
  for LCase in GCases do
  begin
    if (LCase.Id[1] <> 'W') or (Pos('.', LCase.Id) > 0) then
      Continue;
    LNum := StrToIntDef(Copy(LCase.Id, 2, MaxInt), 0);
    LIdx := PasWarnIdOfNumber(LNum);
    Ok(LCase.Id + ': it has a row in PAS_WARN_IDS', LIdx >= 0);
    if LIdx < 0 then
      Continue;
    for LVar in LCase.Variants do
      if LVar.Name = 'd' then
      begin
        // The table's default state is what dcc did with no switch.
        if PAS_WARN_IDS[LIdx].DefaultOn then
        begin
          Inc(LKnownOn);
          Ok(LCase.Id + ': on by default - the source says its row with no switch',
            Length(LVar.Rows64) > 0);
        end
        else
        begin
          Inc(LKnownOff);
          Ok(LCase.Id + ': off by default - no row with no switch',
            Length(LVar.Rows64) = 0);
        end;
      end;
  end;
  Ok('both kinds of default are held', (LKnownOn > 30) and (LKnownOff >= 9));
end;

var
  LRtlThere: Boolean;

begin
  GCounter.Init;
  GDir := TPath.Combine(TPath.GetTempPath, 'PasTreeWarnSettingsSmoke_' +
    IntToStr(GetCurrentProcessId));
  try
    try
      TDirectory.CreateDirectory(GDir);
      LoadCases(TPath.Combine(ExtractFilePath(ParamStr(0)),
        '..\fixtures\warnsettings\probes.txt'));
      LRtlThere := TDirectory.Exists(RtlDirs[0]);
      Ok('the Studio''s RTL sources are there for the rtl probes', LRtlThere);
      TestCoverage;
      TestCommandLine(LRtlThere);
      TestDProj(LRtlThere);
      Writeln(Format('%d id x state x platform checks', [GChecks]));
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
  if GCounter.Finish('WarnSettingsSmoke') then
    ExitCode := 1;
end.
