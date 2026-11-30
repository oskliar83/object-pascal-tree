program DeclWarnSmoke;

{ The declaration hints and warnings (spec 12.2.1, 12.2.3, 12.2.4, 13.1.1,
  13.2.1, 11.3.1, 16.2.1): W1010 a method hiding a virtual one, W1009 a
  property hiding an inherited member, W1055 `published` without RTTI, W1020
  constructing a class with an abstract method, W1029 a duplicate constructor,
  H2365 an override in another letter case, H2269 one in a lower visibility,
  H2509 a type parameter named like a container's.

  The cases are DATA: fixtures\declwarn\probes.txt holds the probe programs
  and, for each, the rows dcc64 37.0 printed - every rule the spec states
  for these messages is a probe there. A probe passes when a full analysis
  with hints and warnings on reports exactly dcc's rows (file, line, code,
  text; a row dcc prints twice counts once). A probe marked `rtl` is analyzed
  with the Studio's RTL sources read in light mode. Some are analyzed again
  with their used units present only as .dcu, compiled here by the Studio's
  dcc64.

  Beside the data: the option off and each kind alone, a library unit read
  in light mode. }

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
    Files: TArray<TPair<string, string>>;   // name, text; the first is the root
    Rows: TArray<string>;                   // `file(line) code message`
  end;

var
  GCounter: TPasSuiteCounter;
  GProbes: TArray<TProbe>;
  GDir: string;

const
  // The probes dcc was also asked with the used units as .dcu alone
  // (local/warnings/probe-b2/dcuonly.sh): its rows for the root file were
  // the ones of the compile from source.
  DCU_PROBES: array[0..7] of string = ('a05_vis', 'a07_names', 'a16_helper',
    'a17_invis', 'a21_names2', 'b02_vis', 'd02_which', 'c10_dcu_ancestor');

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
  LLine, LText, LFileName, LHead: string;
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
      GProbes[LCur].Rtl := LHead.EndsWith(' rtl');
      if GProbes[LCur].Rtl then
        LHead := Copy(LHead, 1, Length(LHead) - 4).Trim;
      GProbes[LCur].Name := LHead;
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
    1009, 1010, 1020, 1029, 1055:
      begin
        Result := ACode[1] <> 'H';
        ARow[1] := 'W';   // a warning the state raises is dcc's E1010
      end;
    2269, 2365, 2509:
      Result := ACode[1] = 'H';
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
begin
  LRtl := TDirectory.Exists(RtlDirs[0]);
  Ok('the Studio''s RTL sources are there for the rtl probes', LRtl);
  for LProbe in GProbes do
  begin
    if LProbe.Rtl and not LRtl then
      Continue;
    LDir := FreshDir('src_' + LProbe.Name);
    WriteProbe(LProbe, LDir);
    if LProbe.Rtl then
      LProj := Analyze([LDir] + RtlDirs, TPath.Combine(LDir,
        LProbe.Files[0].Key), [roWarnings, roHints], [], RtlDirs)
    else
      LProj := Analyze([LDir], TPath.Combine(LDir, LProbe.Files[0].Key),
        [roWarnings, roHints], []);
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

{ ---- W1029 is dcc64's ---- }

// dcc32 (and the compilers of the other platforms) says W1029 under C++
// output alone: every g* probe, analyzed for Win32, has no row
// (local/warnings/probe-b2/cc32.js: the one message of the batch the two
// compilers differ in).
procedure TestWin32;
var
  LProbe: TProbe;
  LDir, LRows, LSwitch, LDiff: string;
  LProj: TPasSemaProject;
  LSeen, LPackaged: Integer;
begin
  LSeen := 0;
  LPackaged := 0;
  for LProbe in GProbes do
  begin
    if not LProbe.Name.StartsWith('g0') or (Length(LProbe.Rows) = 0) or
       (LProbe.Rtl and not TDirectory.Exists(RtlDirs[0])) then
      Continue;
    Inc(LSeen);
    LDir := FreshDir('w32_' + LProbe.Name);
    WriteProbe(LProbe, LDir);
    if LProbe.Rtl then
      LProj := Analyze([LDir] + RtlDirs, TPath.Combine(LDir,
        LProbe.Files[0].Key), [roWarnings, roHints], [], RtlDirs, pfWin32)
    else
      LProj := Analyze([LDir], TPath.Combine(LDir, LProbe.Files[0].Key),
        [roWarnings, roHints], [], nil, pfWin32);
    try
      LRows := string.Join('|', ProjectRows(LProj, ''));
      Ok(Format('%s for Win32: no W1029 [%s]', [LProbe.Name, LRows]),
        LRows = '');
    finally
      LProj.Free;
    end;
    // Under C++ output dcc32 says dcc64's rows (local/gd/cpp29.js: the six
    // probes under -JPHNE, -JP and -JH, 0 differences; -JL, the package
    // form, says none): the switch as a .dproj's DCC_CBuilderOutput gives
    // it.
    for LSwitch in TArray<string>.Create('-JPHNE', '-JP', '-JL') do
    begin
      if LProbe.Rtl then
        LProj := Analyze([LDir] + RtlDirs, TPath.Combine(LDir,
          LProbe.Files[0].Key), [roWarnings, roHints], [LSwitch], RtlDirs,
          pfWin32)
      else
        LProj := Analyze([LDir], TPath.Combine(LDir, LProbe.Files[0].Key),
          [roWarnings, roHints], [LSwitch], nil, pfWin32);
      try
        if LSwitch = '-JL' then
          Ok(Format('%s for Win32 under -JL: no W1029', [LProbe.Name]),
            Length(ProjectRows(LProj, '')) = 0)
        else
          Ok(Format('%s for Win32 under %s: dcc''s rows%s', [LProbe.Name,
            LSwitch, IfThen(Same(Expected(LProbe, ''), ProjectRows(LProj, ''),
            LDiff), '', LDiff)]), LDiff = '');
      finally
        LProj.Free;
      end;
    end;
    // A package's units are reported by dcc32 with no switch at all
    // (local/gd/p29: pk29.dpk, 2 rows).
    if LProbe.Files[0].Key.EndsWith('.pas', True) then
    begin
      TFile.WriteAllText(TPath.Combine(LDir, 'pk29.dpk'),
        'package pk29;'#13#10'contains ' +
        ChangeFileExt(LProbe.Files[0].Key, '') + ' in ''' +
        LProbe.Files[0].Key + ''';'#13#10'end.'#13#10, TEncoding.ANSI);
      if LProbe.Rtl then
        LProj := Analyze([LDir] + RtlDirs, TPath.Combine(LDir, 'pk29.dpk'),
          [roWarnings, roHints], [], RtlDirs, pfWin32)
      else
        LProj := Analyze([LDir], TPath.Combine(LDir, 'pk29.dpk'),
          [roWarnings, roHints], [], nil, pfWin32);
      try
        Ok(Format('%s in a package for Win32: dcc''s rows%s', [LProbe.Name,
          IfThen(Same(Expected(LProbe, ''), ProjectRows(LProj, ''), LDiff),
          '', LDiff)]), LDiff = '');
        Inc(LPackaged);
      finally
        LProj.Free;
      end;
    end;
  end;
  Ok('W1029 probes were there to analyze for Win32', LSeen >= 2);
  Ok('a W1029 probe was analyzed as a package''s unit', LPackaged >= 1);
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
        if LProbe.Rtl then
          LProj := Analyze([LApp, LLib] + RtlDirs, TPath.Combine(LApp, LRoot),
            [roWarnings, roHints], [], RtlDirs)
        else
          LProj := Analyze([LApp, LLib], TPath.Combine(LApp, LRoot),
            [roWarnings, roHints], []);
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

{ ---- the option, light mode ---- }

const
  UNIT_LIB =
    'unit DLib;'#13#10'interface'#13#10 +
    'type'#13#10 +
    '  TBase = class'#13#10 +
    '    procedure V; virtual;'#13#10 +
    '    procedure Ab; virtual; abstract;'#13#10 +
    '    constructor Make;'#13#10 +
    '  end;'#13#10 +
    '  TMid = class(TBase)'#13#10 +
    '    procedure V;'#13#10 +                  // 10 W1010 (a full unit only)
    '  end;'#13#10 +
    'implementation'#13#10 +
    'procedure TBase.V; begin end;'#13#10 +
    'constructor TBase.Make; begin end;'#13#10 +
    'procedure TMid.V; begin end;'#13#10 +
    'end.'#13#10;
  PROGRAM_APP =
    'program DApp;'#13#10 +
    'uses DLib;'#13#10 +
    'type'#13#10 +
    '  TG<T> = class'#13#10 +
    '    procedure M<T>;'#13#10 +               // 5 H2509
    '  end;'#13#10 +
    '  TC = class(TBase)'#13#10 +
    '    procedure V;'#13#10 +                  // 8 W1010
    '    procedure ab; override;'#13#10 +       // 9 H2365
    '  end;'#13#10 +
    'procedure TG<T>.M<T>; begin end;'#13#10 +
    'procedure TC.V; begin end;'#13#10 +
    'procedure TC.ab; begin end;'#13#10 +
    'begin'#13#10 +
    '  TBase.Make;'#13#10 +                    // 15 W1020
    'end.'#13#10;
  ROWS_APP =
    'DApp.dpr(15) W1020 Constructing instance of ''TBase'' containing ' +
      'abstract method ''TBase.Ab''|' +
    'DApp.dpr(5) H2509 Identifier ''T'' conflicts with type parameters of ' +
      'container type|' +
    'DApp.dpr(8) W1010 Method ''V'' hides virtual method of base type ' +
      '''TBase''|' +
    'DApp.dpr(9) H2365 Override method TC.ab should match case of ancestor ' +
      'TBase.Ab';

procedure TestOptionAndLight;
var
  LApp, LLib, LRows: string;
  LProj: TPasSemaProject;
begin
  LApp := FreshDir('opt_app');
  LLib := FreshDir('opt_lib');
  TFile.WriteAllText(TPath.Combine(LLib, 'DLib.pas'), UNIT_LIB);
  TFile.WriteAllText(TPath.Combine(LApp, 'DApp.dpr'), PROGRAM_APP);

  LProj := Analyze([LApp, LLib], TPath.Combine(LApp, 'DApp.dpr'), [], []);
  try
    Ok('off: no row', ProjectRows(LProj, '') = nil);
  finally
    LProj.Free;
  end;

  LProj := Analyze([LApp, LLib], TPath.Combine(LApp, 'DApp.dpr'),
    [roWarnings, roHints], []);
  try
    LRows := string.Join('|', ProjectRows(LProj, ''));
    Ok('on: the program''s rows and the library''s own [' + LRows + ']',
      LRows = ROWS_APP + '|DLib.pas(10) W1010 Method ''V'' hides virtual ' +
      'method of base type ''TBase''');
  finally
    LProj.Free;
  end;

  LProj := Analyze([LApp, LLib], TPath.Combine(LApp, 'DApp.dpr'),
    [roWarnings], []);
  try
    LRows := string.Join('|', ProjectRows(LProj, 'dapp.dpr'));
    Ok('warnings alone: no hint [' + LRows + ']', (Pos(' H2', LRows) = 0) and
      (Pos('W1010', LRows) > 0) and (Pos('W1020', LRows) > 0));
  finally
    LProj.Free;
  end;

  LProj := Analyze([LApp, LLib], TPath.Combine(LApp, 'DApp.dpr'),
    [roHints], []);
  try
    LRows := string.Join('|', ProjectRows(LProj, ''));
    Ok('hints alone: no warning [' + LRows + ']', (Pos(' W1', LRows) = 0) and
      (Pos('H2365', LRows) > 0) and (Pos('H2509', LRows) > 0));
  finally
    LProj.Free;
  end;

  // The project's own switch: -W-HIDDEN_VIRTUAL (DCC_HIDDEN_VIRTUAL=false).
  LProj := Analyze([LApp, LLib], TPath.Combine(LApp, 'DApp.dpr'),
    [roWarnings, roHints], ['-W-HIDDEN_VIRTUAL', '-H-']);
  try
    LRows := string.Join('|', ProjectRows(LProj, ''));
    Ok('-W-HIDDEN_VIRTUAL -H-: W1020 alone [' + LRows + ']',
      LRows = 'DApp.dpr(15) W1020 Constructing instance of ''TBase'' ' +
      'containing abstract method ''TBase.Ab''');
  finally
    LProj.Free;
  end;

  // Light: the library unit is read for its interface - the program's rows
  // are the same, the library's own class reports nothing.
  LProj := Analyze([LApp, LLib], TPath.Combine(LApp, 'DApp.dpr'),
    [roWarnings, roHints], [], [LLib]);
  try
    LRows := string.Join('|', ProjectRows(LProj, ''));
    Ok('light: the program''s rows from the interface alone [' + LRows + ']',
      LRows = ROWS_APP);
  finally
    LProj.Free;
  end;
end;

begin
  GCounter.Init;
  GDir := TPath.Combine(TPath.GetTempPath, 'PasTreeDeclWarnSmoke_' +
    IntToStr(GetCurrentProcessId));
  try
    try
      TDirectory.CreateDirectory(GDir);
      LoadProbes(TPath.Combine(ExtractFilePath(ParamStr(0)),
        '..\fixtures\declwarn\probes.txt'));
      Ok('the fixture holds the probes', Length(GProbes) >= 60);
      TestProbes;
      TestWin32;
      TestDcu;
      TestOptionAndLight;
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
  if GCounter.Finish('DeclWarnSmoke') then
    ExitCode := 1;
end.
