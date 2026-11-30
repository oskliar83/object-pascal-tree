program HintDirectiveSmoke;

{ The hint-directive warnings W1000-W1007 (spec 2.5.2, 1.2.1): a use of a
  symbol declared `deprecated` / `library` / `platform` / `experimental`, a
  `uses` entry naming a unit whose heading carries one.

  The cases are DATA: fixtures\hintdir\probes.txt holds the probe programs
  and, for each, the rows dcc64 37.0 printed - every rule the spec states
  for these messages is a probe there. A probe passes when a full analysis
  with warnings on reports exactly dcc's rows (file, line, code, text; a row
  dcc prints twice counts once). The same probes are then analyzed with
  their used units present only as .dcu, compiled here by the Studio's
  dcc64, for the ones dcc itself was asked that way.

  Beside the data: the option off (no row, no flag stamped), a state that
  raises the warning to an error, a library unit read in light mode. }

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
    Files: TArray<TPair<string, string>>;   // name, text; the first is the root
    Rows: TArray<string>;                   // `file(line) code message`
  end;

var
  GCounter: TPasSuiteCounter;
  GProbes: TArray<TProbe>;
  GDir: string;

const
  // The probes dcc was also asked with the used units as .dcu alone
  // (local/warnings/probe-b1/dcuonly.sh): its rows for the root file were
  // the ones of the compile from source.
  // (Not c04_multi: a .dcu does not tell `deprecated ''` from `deprecated`,
  // and dcc itself then prints no text.)
  DCU_PROBES: array[0..22] of string = ('b07_dcu', 'u01_basic',
    'h01_operators', 'h02_conversions', 'h03_forin_abstract',
    'h04_if_names', 'h05_operator_overloads',
    'a01_sites', 'a02_members', 'b01_qual', 'c01_unitqual', 'e08_helpers',
    'b05_generic', 'u02_text', 'a05_const_alias', 'a08_library', 'a15_misc',
    'c03_virtual', 'e06_override', 'u06_dotted', 'c14_propacc',
    'f01_intfimpl', 'g02_override_ovl');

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

procedure LoadProbes(const AFile: string);
var
  LLine, LText, LFileName: string;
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
      GProbes[LCur].Name := Copy(LLine, 5, MaxInt).Trim;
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

// Every W1000-W1007 row of the project, `file(line) code message`, sorted
// and each once; AOnlyFile (lower case, '' = all) narrows to one file. A
// row raised to an error ends in ` !`.
function ProjectRows(AProj: TPasSemaProject; const AOnlyFile: string): TArray<string>;
var
  LSet: TDictionary<string, Byte>;
  LId, LIdx, LNum: Integer;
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
        // A warning the state raises is dcc's E1000.
        LCode := LM.Diags[LIdx].Code;
        if (Length(LCode) <> 5) or not CharInSet(LCode[1], ['W', 'E']) or
           not TryStrToInt(Copy(LCode, 2, 4), LNum) or (LNum < 1000) or
           (LNum > 1007) then
          Continue;
        LCode[1] := 'W';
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
        if LM.Diags[LIdx].Severity = svError then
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
  const ALight: TArray<string> = nil): TPasSemaProject;
begin
  Result := TPasSemaProject.Create(pfWin64, ADirs, []);
  try
    Result.SwitchStart := PasStartOptState(ASwitches);
    Result.ReportOptions := AReport;
    Result.DccErrorCut := True;   // the probes hold dcc's rows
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
begin
  for LProbe in GProbes do
  begin
    LDir := FreshDir('src_' + LProbe.Name);
    WriteProbe(LProbe, LDir);
    LProj := Analyze([LDir], TPath.Combine(LDir, LProbe.Files[0].Key),
      [roWarnings], []);
    try
      Ok(Format('%s: dcc''s %d row(s)%s', [LProbe.Name, Length(LProbe.Rows),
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

{ ---- the used units as .dcu alone ---- }

function RunProcess(const ACmd, ADir: string): Integer;
var
  LSI: TStartupInfo;
  LPI: TProcessInformation;
  LCmd: string;
  LCode: DWORD;
begin
  Result := -1;
  FillChar(LSI, SizeOf(LSI), 0);
  LSI.cb := SizeOf(LSI);
  LCmd := ACmd;
  UniqueString(LCmd);
  if not CreateProcess(nil, PChar(LCmd), nil, nil, False, CREATE_NO_WINDOW,
    nil, PChar(ADir), LSI, LPI) then
    Exit;
  try
    WaitForSingleObject(LPI.hProcess, 120000);
    if GetExitCodeProcess(LPI.hProcess, LCode) then
      Result := Integer(LCode);
  finally
    CloseHandle(LPI.hThread);
    CloseHandle(LPI.hProcess);
  end;
end;

function StudioRoot: string;
begin
  Result := ExcludeTrailingPathDelimiter(GetEnvironmentVariable('BDS'));
  if Result = '' then
    Result := 'C:\Program Files (x86)\Embarcadero\Studio\37.0';
end;

procedure TestDcu;
var
  LName, LSrc, LLib, LApp, LRoot, LDiff, LCmd: string;
  LProbe: TProbe;
  LFound: Boolean;
  LProj: TPasSemaProject;
begin
  for LName in DCU_PROBES do
  begin
    LFound := False;
    for LProbe in GProbes do
      if LProbe.Name = LName then
      begin
        LFound := True;
        LSrc := FreshDir('dsrc_' + LName);
        LLib := FreshDir('dlib_' + LName);
        LApp := FreshDir('dapp_' + LName);
        WriteProbe(LProbe, LSrc);
        LRoot := LProbe.Files[0].Key;
        LCmd := Format('"%s\bin\dcc64.exe" -B -Q -NU"%s" -E"%s" ' +
          '-U"%s\lib\win64\release" -NSSystem "%s"', [StudioRoot, LLib, LLib,
          StudioRoot, LRoot]);
        if RunProcess(LCmd, LSrc) <> 0 then
        begin
          Ok(LName + ' as .dcu: the probe compiles', False);
          Break;
        end;
        TFile.Copy(TPath.Combine(LSrc, LRoot), TPath.Combine(LApp, LRoot));
        LProj := Analyze([LApp, LLib], TPath.Combine(LApp, LRoot),
          [roWarnings], []);
        try
          Ok(Format('%s as .dcu: the root''s rows%s', [LName,
            IfThen(Same(Expected(LProbe, LowerCase(LRoot)),
              ProjectRows(LProj, LowerCase(LRoot)), LDiff), '', LDiff)]),
            LDiff = '');
          Ok(LName + ' as .dcu: nothing is reported inside a .dcu',
            Length(ProjectRows(LProj, '')) =
            Length(ProjectRows(LProj, LowerCase(LRoot))));
        finally
          LProj.Free;
        end;
        Break;
      end;
    Ok(LName + ' as .dcu: the probe is in the fixture', LFound);
  end;
end;

{ ---- the option, the state, light mode ---- }

const
  UNIT_LIB =
    'unit HLib;'#13#10'interface'#13#10 +
    'type'#13#10 +
    '  TOld = class'#13#10 +
    '    procedure M;'#13#10 +
    '  end deprecated ''gone'';'#13#10 +
    'procedure Old; deprecated;'#13#10 +
    'procedure Plat; platform;'#13#10 +
    'procedure Uses2;'#13#10 +
    'implementation'#13#10 +
    'procedure TOld.M; begin end;'#13#10 +
    'procedure Old; begin end;'#13#10 +
    'procedure Plat; begin end;'#13#10 +
    'procedure Uses2;'#13#10 +                  // 14
    'begin'#13#10 +
    '  Old;'#13#10 +                            // 16 W1000 (a full unit only)
    'end;'#13#10 +
    'end.'#13#10;
  PROGRAM_APP =
    'program HApp;'#13#10 +
    'uses HLib;'#13#10 +
    'var C: TOld;'#13#10 +                      // 3 W1000 TOld
    'begin'#13#10 +
    '  Old;'#13#10 +                            // 5 W1000
    '  Plat;'#13#10 +                           // 6 W1002
    '  {$WARN SYMBOL_DEPRECATED ERROR}'#13#10 +
    '  Old;'#13#10 +                            // 8 raised
    '  {$WARN SYMBOL_DEPRECATED OFF}'#13#10 +
    '  Old;'#13#10 +                            // 10 silent
    '  C := nil;'#13#10 +
    '  C.M;'#13#10 +                            // 12 silent (off)
    'end.'#13#10;

procedure TestOptionAndState;
var
  LApp, LLib: string;
  LProj: TPasSemaProject;
  LId, LSym: Integer;
  LFlags, LHas: Boolean;
  LRows: string;
begin
  LApp := FreshDir('opt_app');
  LLib := FreshDir('opt_lib');
  TFile.WriteAllText(TPath.Combine(LLib, 'HLib.pas'), UNIT_LIB);
  TFile.WriteAllText(TPath.Combine(LApp, 'HApp.dpr'), PROGRAM_APP);

  // Off: no row, and nothing stamped - no symbol carries a hint flag.
  LProj := Analyze([LApp, LLib], TPath.Combine(LApp, 'HApp.dpr'), [], []);
  try
    LFlags := False;
    LHas := False;
    for LId := 0 to LProj.ModelCount - 1 do
    begin
      LHas := LHas or LProj.Model(LId).HasHints or
        (LProj.Model(LId).UnitHints <> []);
      for LSym := 0 to LProj.Model(LId).SymCount - 1 do
        if LProj.Model(LId).Symbols[LSym].Flags * (SemaHintFlags +
             [sfVirtual]) <> [] then
          LFlags := True;
    end;
    Ok('off: no W1000-W1007 row', ProjectRows(LProj, '') = nil);
    Ok('off: no hint flag on any symbol, no model marked', not LFlags and
      not LHas);
  finally
    LProj.Free;
  end;

  // On: the rows, the raised one an error, the OFF stretch silent.
  LProj := Analyze([LApp, LLib], TPath.Combine(LApp, 'HApp.dpr'),
    [roWarnings], []);
  try
    LRows := string.Join('|', ProjectRows(LProj, ''));
    Ok('on: the uses, E1000 where the state raises it, silence where it ' +
      'is off [' + LRows + ']', LRows =
      'HApp.dpr(3) W1000 Symbol ''TOld'' is deprecated: ''gone''|' +
      'HApp.dpr(5) W1000 Symbol ''Old'' is deprecated|' +
      'HApp.dpr(6) W1002 Symbol ''Plat'' is specific to a platform|' +
      'HApp.dpr(8) W1000 Symbol ''Old'' is deprecated !|' +
      'HLib.pas(16) W1000 Symbol ''Old'' is deprecated');
  finally
    LProj.Free;
  end;

  // The project's own switch: -W-SYMBOL_PLATFORM (DCC_SYMBOL_PLATFORM=false).
  LProj := Analyze([LApp, LLib], TPath.Combine(LApp, 'HApp.dpr'),
    [roWarnings], ['-W-SYMBOL_PLATFORM']);
  try
    LRows := string.Join('|', ProjectRows(LProj, 'happ.dpr'));
    Ok('on, -W-SYMBOL_PLATFORM: W1002 is gone, W1000 stays [' + LRows + ']',
      (Pos('W1002', LRows) = 0) and (Pos('HApp.dpr(5) W1000', LRows) > 0));
  finally
    LProj.Free;
  end;

  // Light: the library unit is read for its interface - the program's rows
  // are the same, the library's own body reports nothing.
  LProj := Analyze([LApp, LLib], TPath.Combine(LApp, 'HApp.dpr'),
    [roWarnings], [], [LLib]);
  try
    LRows := string.Join('|', ProjectRows(LProj, ''));
    Ok('light: the program''s rows from the interface alone [' + LRows + ']',
      LRows =
      'HApp.dpr(3) W1000 Symbol ''TOld'' is deprecated: ''gone''|' +
      'HApp.dpr(5) W1000 Symbol ''Old'' is deprecated|' +
      'HApp.dpr(6) W1002 Symbol ''Plat'' is specific to a platform|' +
      'HApp.dpr(8) W1000 Symbol ''Old'' is deprecated !');
  finally
    LProj.Free;
  end;
end;

begin
  GCounter.Init;
  GDir := TPath.Combine(TPath.GetTempPath, 'PasTreeHintDirSmoke_' +
    IntToStr(GetCurrentProcessId));
  try
    try
      TDirectory.CreateDirectory(GDir);
      LoadProbes(TPath.Combine(ExtractFilePath(ParamStr(0)),
        '..\fixtures\hintdir\probes.txt'));
      Ok('the fixture holds the probes', Length(GProbes) >= 50);
      TestProbes;
      TestDcu;
      TestOptionAndState;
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
  if GCounter.Finish('HintDirectiveSmoke') then
    ExitCode := 1;
end.
