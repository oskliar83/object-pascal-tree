unit SpecCovKit;

{ The harness the spec coverage suites (SpecCov_*.dpr) share: the probe
  fixtures, the comparison of rows with the known gaps in them, the counted
  exemptions of known defects, the watchdog, the tree checker's verdict and
  the paths. One copy of each, so that a rule of the harness - what a known
  row means, when an exemption fails - is the same in every suite.

  PROBE FIXTURES (fixtures\speccov-g*\*.txt):
    ; text                          a comment
    ### <name> [<word>...]          a probe; the words are the suite's (rtl,
                                    cp=<N>, codes=A,B, a dcc switch, ...)
    @@ <file>                       a source file, its text following; the
                                    first file is the root
    == <row>                        a row dcc prints and PasTree must give
    =~ <row>                        a row dcc prints that PasTree is KNOWN not
                                    to give (a filed defect)
    !! <row>                        a row PasTree gives that dcc does not -
                                    a KNOWN false row (a filed defect)
    =? <row>                        a row dcc prints that PasTree may or may
                                    not give: what follows dcc's first syntax
                                    error is its own recovery (never a defect)
  A row is `file(line) code [text]`; each suite compares it in its own key
  (most cut the text). The two known forms are assertions, not excuses: a
  `=~` row PasTree starts to give fails ("now given: make it ==") and a `!!`
  row it stops giving fails ("gone: delete the line"). So a fix is seen by
  the suite that holds the probe, and the fixture is edited by single lines.

  EXEMPTIONS (fixtures\speccov-g*\exempt-*.txt), for the suites that judge
  generated input (fuzzers, mutants, the tree checker) where no row can be
  written down:
    <key> | <needle> | <note>
  A finding whose text contains <needle> (a `*` in it: any text, the parts in
  their order) is counted against <key> instead of
  failing. At the end every exemption must have been counted at least once:
  one that no longer matches fails ("no longer hit: delete it"). A fix
  therefore removes its line. }

interface

uses
  Winapi.Windows,
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.SyncObjs,
  System.Generics.Collections,
  System.Generics.Defaults,
  PasTree.Types,
  PasTree.Preprocessor,
  PasTree.Ast,
  PasTree.Ast.Check,
  PasTree.Parser,
  PasTree.TestKit;

type
  TSpecFile = TPair<string, string>;   // name, text

  TSpecProbe = record
    Name: string;
    Words: TArray<string>;    // the header's words after the name
    Files: TArray<TSpecFile>;
    Rows: TArray<string>;     // `==`, as written
    Missed: TArray<string>;   // `=~`, as written
    Extra: TArray<string>;    // `!!`, as written
    Optional: TArray<string>; // `=?`, as written
    Dcc: TArray<string>;      // `==`, `=~` and `=?`: every row dcc printed,
                              // in its order (a "first error" rule reads it)
    function HasWord(const AWord: string): Boolean;
    { The value of a word `<key>=<value>`, '' when there is none. }
    function WordValue(const AKey: string): string;
    { The words that are a dcc switch (`-W+X`, `-H-`). }
    function Switches: TArray<string>;
    function Known: Boolean;
  end;

  TSpecRowKey = reference to function(const ARow: string): string;

  { Counted exemptions of known defects; see the unit comment. }
  TSpecExemptions = class
  private
    FKeys, FNeedles, FNotes: TList<string>;
    FHits: TList<Integer>;
    FLock: TCriticalSection;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Add(const AKey, ANeedle, ANote: string);
    { Loads `<key> | <needle> | <note>` lines; a missing file is no
      exemption. }
    procedure Load(const AFile: string);
    { True (and counted) when AText falls under an exemption. }
    function Match(const AText: string): Boolean;
    function HitsOf(const AKey: string): Integer;
    { One check per exemption: it was hit. }
    procedure Finish(var ACounter: TPasSuiteCounter);
    function Count: Integer;
  end;

{ ---- paths ---- }

{ fixtures\<ARel> beside the suites, whatever the current directory. }
function SpecFixture(const ARel: string): string;
{ A scratch directory of this process alone, created empty: two suites (or
  two worktrees) running at once never share one. }
function SpecTempDir(const ATag: string): string;
{ ARoot\AName, created empty. }
function SpecFreshDir(const ARoot, AName: string): string;
procedure SpecRemoveDir(const ADir: string);
function SpecStudioRoot: string;
function SpecRtlDirs: TArray<string>;

{ ---- probes ---- }

{ The probe files of fixtures\ADir (*.txt), sorted: never an exempt-*.txt,
  known.txt only with AKnown. }
function SpecProbeFiles(const ADir: string; AKnown: Boolean): TArray<string>;
{ Appends the probes of AFile to AProbes. }
procedure SpecLoadProbes(const AFile: string; var AProbes: TArray<TSpecProbe>);
procedure SpecWriteProbe(const AProbe: TSpecProbe; const ADir: string);
{ `file(line) code [text]` -> `file(line) code`. }
function SpecRowKey(const ARow: string): string;
{ The keys of ARows, sorted, each once. }
function SpecKeys(const ARows: TArray<string>; const AKey: TSpecRowKey = nil):
  TArray<string>;

{ The difference of the rows dcc printed (AExp) and the rows PasTree gave
  (AAct), with the probe's known rows (AMissed: `=~`, AExtra: `!!`), every
  set in the same key: '' when they agree, else one indented line per
  difference. A known row whose gap closed is a difference too. An optional
  row (AOptional: `=?`) is never a difference, given or not. }
function SpecDiff(const AExp, AAct, AMissed, AExtra: TArray<string>;
  const AOptional: TArray<string> = nil): string;
{ The same for a probe, its rows keyed by AKey (default SpecRowKey). }
function SpecProbeDiff(const AProbe: TSpecProbe; const AAct: TArray<string>;
  const AKey: TSpecRowKey = nil): string;

{ ---- the watchdog ---- }

{ A thread that ends the process (exit code 2, a FAIL line naming the item
  and its text) once no SpecWatch call came for AQuietSeconds: a hang fails
  the build instead of stopping it. }
procedure SpecWatchStart(const ASuite: string; AQuietSeconds: Integer);
{ The item now running; also the sign of progress. }
procedure SpecWatch(const AWhat: string; const AText: string = '');
procedure SpecWatchStop;

{ ---- the tree checker ---- }

{ The checker's verdict on a parsed tree, '' when it holds: CheckTree, the
  tree against a second parse of the same text and (AInterfacePrefix, for a
  file) the interface-only parse against the full one. Each finding is one
  line indented by four. }
function SpecTreeVerdict(const APre: TPasPreprocessed; const ATree: TPasTree;
  AStatements, AValid: Boolean; AInterfacePrefix: Boolean = True): string;

implementation

{ ---- TSpecProbe ---- }

function TSpecProbe.HasWord(const AWord: string): Boolean;
var
  LWord: string;
begin
  for LWord in Words do
    if SameText(LWord, AWord) then
      Exit(True);
  Result := False;
end;

function TSpecProbe.WordValue(const AKey: string): string;
var
  LWord: string;
begin
  for LWord in Words do
    if LWord.StartsWith(AKey + '=', True) then
      Exit(Copy(LWord, Length(AKey) + 2, MaxInt));
  Result := '';
end;

function TSpecProbe.Switches: TArray<string>;
var
  LWord: string;
begin
  Result := nil;
  for LWord in Words do
    if LWord.StartsWith('-') then
      Result := Result + [LWord];
end;

function TSpecProbe.Known: Boolean;
begin
  Result := (Length(Missed) > 0) or (Length(Extra) > 0);
end;

{ ---- TSpecExemptions ---- }

constructor TSpecExemptions.Create;
begin
  inherited Create;
  FKeys := TList<string>.Create;
  FNeedles := TList<string>.Create;
  FNotes := TList<string>.Create;
  FHits := TList<Integer>.Create;
  FLock := TCriticalSection.Create;
end;

destructor TSpecExemptions.Destroy;
begin
  FLock.Free;
  FHits.Free;
  FNotes.Free;
  FNeedles.Free;
  FKeys.Free;
  inherited;
end;

procedure TSpecExemptions.Add(const AKey, ANeedle, ANote: string);
begin
  FKeys.Add(AKey);
  FNeedles.Add(ANeedle);
  FNotes.Add(ANote);
  FHits.Add(0);
end;

procedure TSpecExemptions.Load(const AFile: string);
var
  LLine: string;
  LParts: TArray<string>;
begin
  if not TFile.Exists(AFile) then
    Exit;
  for LLine in TFile.ReadAllLines(AFile, TEncoding.UTF8) do
  begin
    if (LLine.Trim = '') or LLine.StartsWith(';') then
      Continue;
    LParts := LLine.Split(['|'], 3);
    if Length(LParts) < 2 then
      raise Exception.CreateFmt('%s: an exemption is "key | needle | note": %s',
        [AFile, LLine]);
    if Length(LParts) = 2 then
      Add(LParts[0].Trim, LParts[1].Trim, '')
    else
      Add(LParts[0].Trim, LParts[1].Trim, LParts[2].Trim);
  end;
end;

// The parts of ANeedle between its `*`s occur in AText in their order.
function NeedleIn(const ANeedle, AText: string): Boolean;
var
  LPart: string;
  LAt, LFound: Integer;
begin
  LAt := 1;
  for LPart in ANeedle.Split(['*']) do
    if LPart <> '' then
    begin
      LFound := Pos(LPart, AText, LAt);
      if LFound = 0 then
        Exit(False);
      LAt := LFound + Length(LPart);
    end;
  Result := True;
end;

function TSpecExemptions.Match(const AText: string): Boolean;
var
  LIdx: Integer;
begin
  for LIdx := 0 to FNeedles.Count - 1 do
    if NeedleIn(FNeedles[LIdx], AText) then
    begin
      FLock.Enter;
      try
        FHits[LIdx] := FHits[LIdx] + 1;
      finally
        FLock.Leave;
      end;
      Exit(True);
    end;
  Result := False;
end;

function TSpecExemptions.HitsOf(const AKey: string): Integer;
var
  LIdx: Integer;
begin
  Result := 0;
  for LIdx := 0 to FKeys.Count - 1 do
    if FKeys[LIdx] = AKey then
      Inc(Result, FHits[LIdx]);
end;

function TSpecExemptions.Count: Integer;
begin
  Result := FKeys.Count;
end;

procedure TSpecExemptions.Finish(var ACounter: TPasSuiteCounter);
var
  LIdx: Integer;
begin
  for LIdx := 0 to FKeys.Count - 1 do
  begin
    Writeln(Format('  exempt %s: %d (%s)', [FKeys[LIdx], FHits[LIdx],
      FNotes[LIdx]]));
    ACounter.Ok(Format('the known defect %s is still there (no longer hit: ' +
      'delete its exemption) [%s]', [FKeys[LIdx], FNeedles[LIdx]]),
      FHits[LIdx] > 0);
  end;
end;

{ ---- paths ---- }

function SpecFixture(const ARel: string): string;
begin
  Result := TPath.GetFullPath(TPath.Combine(ExtractFilePath(ParamStr(0)),
    '..\fixtures\' + ARel));
end;

function SpecTempDir(const ATag: string): string;
begin
  Result := TPath.Combine(TPath.GetTempPath, Format('PasTreeSpecCov_%s_%d_%d',
    [ATag, GetCurrentProcessId, GetTickCount]));
  SpecRemoveDir(Result);
  TDirectory.CreateDirectory(Result);
end;

function SpecFreshDir(const ARoot, AName: string): string;
begin
  Result := TPath.Combine(ARoot, AName);
  SpecRemoveDir(Result);
  TDirectory.CreateDirectory(Result);
end;

procedure SpecRemoveDir(const ADir: string);
begin
  if (ADir <> '') and TDirectory.Exists(ADir) then
    try
      TDirectory.Delete(ADir, True);
    except
      // a scanner holding a file: the next run's directory is another one
    end;
end;

function SpecStudioRoot: string;
begin
  Result := ExcludeTrailingPathDelimiter(GetEnvironmentVariable('BDS'));
  if Result = '' then
    Result := 'C:\Program Files (x86)\Embarcadero\Studio\37.0';
end;

function SpecRtlDirs: TArray<string>;
begin
  Result := [SpecStudioRoot + '\source\rtl\sys',
    SpecStudioRoot + '\source\rtl\common', SpecStudioRoot + '\source\rtl\win'];
end;

{ ---- probes ---- }

function SpecProbeFiles(const ADir: string; AKnown: Boolean): TArray<string>;
var
  LFile, LName: string;
begin
  Result := nil;
  for LFile in TDirectory.GetFiles(SpecFixture(ADir), '*.txt') do
  begin
    LName := ExtractFileName(LFile);
    if LName.ToLower.StartsWith('exempt-') or
       (not AKnown and SameText(LName, 'known.txt')) then
      Continue;
    Result := Result + [LFile];
  end;
  TArray.Sort<string>(Result);
end;

procedure SpecLoadProbes(const AFile: string; var AProbes: TArray<TSpecProbe>);
var
  LLine, LText, LFileName, LWord: string;
  LCur: Integer;
  LFirst: Boolean;

  procedure CloseFile;
  begin
    if (LCur >= 0) and (LFileName <> '') then
      AProbes[LCur].Files := AProbes[LCur].Files +
        [TSpecFile.Create(LFileName, LText)];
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
      SetLength(AProbes, Length(AProbes) + 1);
      LCur := High(AProbes);
      AProbes[LCur] := Default(TSpecProbe);
      LFirst := True;
      for LWord in Copy(LLine, 5, MaxInt).Trim.Split([' '],
        TStringSplitOptions.ExcludeEmpty) do
        if LFirst then
        begin
          AProbes[LCur].Name := LWord;
          LFirst := False;
        end
        else
          AProbes[LCur].Words := AProbes[LCur].Words + [LWord];
    end
    else if LLine.StartsWith('@@ ') then
    begin
      CloseFile;
      LFileName := Copy(LLine, 4, MaxInt).Trim;
    end
    else if LLine.StartsWith('== ') or LLine.StartsWith('=~ ') or
       LLine.StartsWith('=? ') or LLine.StartsWith('!! ') then
    begin
      CloseFile;
      if LCur < 0 then
        Continue;
      if LLine[1] <> '!' then
        AProbes[LCur].Dcc := AProbes[LCur].Dcc + [Copy(LLine, 4, MaxInt)];
      if LLine[1] = '!' then
        AProbes[LCur].Extra := AProbes[LCur].Extra + [Copy(LLine, 4, MaxInt)]
      else if LLine[2] = '?' then
        AProbes[LCur].Optional := AProbes[LCur].Optional + [Copy(LLine, 4, MaxInt)]
      else if LLine[2] = '~' then
        AProbes[LCur].Missed := AProbes[LCur].Missed + [Copy(LLine, 4, MaxInt)]
      else
        AProbes[LCur].Rows := AProbes[LCur].Rows + [Copy(LLine, 4, MaxInt)];
    end
    else if LFileName <> '' then
      LText := LText + LLine + #13#10;
  end;
  CloseFile;
end;

procedure SpecWriteProbe(const AProbe: TSpecProbe; const ADir: string);
var
  LPair: TSpecFile;
  LPath: string;
begin
  for LPair in AProbe.Files do
  begin
    LPath := TPath.Combine(ADir, LPair.Key.Replace('/', '\'));
    TDirectory.CreateDirectory(ExtractFilePath(LPath));
    TFile.WriteAllText(LPath, LPair.Value, TEncoding.ANSI);
  end;
end;

function SpecRowKey(const ARow: string): string;
var
  LParts: TArray<string>;
begin
  LParts := ARow.Trim.Split([' '], 3);
  if Length(LParts) >= 2 then
    Result := LParts[0] + ' ' + LParts[1]
  else
    Result := ARow.Trim;
end;

function SpecKeys(const ARows: TArray<string>; const AKey: TSpecRowKey):
  TArray<string>;
var
  LSet: TDictionary<string, Byte>;
  LRow: string;
begin
  LSet := TDictionary<string, Byte>.Create;
  try
    for LRow in ARows do
      if Assigned(AKey) then
        LSet.AddOrSetValue(AKey(LRow), 0)
      else
        LSet.AddOrSetValue(SpecRowKey(LRow), 0);
    Result := LSet.Keys.ToArray;
    TArray.Sort<string>(Result);
  finally
    LSet.Free;
  end;
end;

function SpecDiff(const AExp, AAct, AMissed, AExtra,
  AOptional: TArray<string>): string;
var
  LRow: string;
begin
  Result := '';
  for LRow in AExp do
    if not TArray.Contains<string>(AAct, LRow) then
      Result := Result + #13#10'      only dcc: ' + LRow;
  for LRow in AAct do
    if not TArray.Contains<string>(AExp, LRow) and
       not TArray.Contains<string>(AExtra, LRow) and
       not TArray.Contains<string>(AMissed, LRow) and
       not TArray.Contains<string>(AOptional, LRow) then
      Result := Result + #13#10'      only pastree: ' + LRow;
  for LRow in AMissed do
    if TArray.Contains<string>(AAct, LRow) then
      Result := Result + #13#10'      known missed row now given (make it ==): ' +
        LRow;
  for LRow in AExtra do
    if not TArray.Contains<string>(AAct, LRow) then
      Result := Result + #13#10'      known false row gone (delete the !! line): ' +
        LRow;
end;

function SpecProbeDiff(const AProbe: TSpecProbe; const AAct: TArray<string>;
  const AKey: TSpecRowKey): string;
begin
  Result := SpecDiff(SpecKeys(AProbe.Rows, AKey), AAct,
    SpecKeys(AProbe.Missed, AKey), SpecKeys(AProbe.Extra, AKey),
    SpecKeys(AProbe.Optional, AKey));
end;

{ ---- the watchdog ---- }

type
  TSpecWatchdog = class(TThread)
  protected
    procedure Execute; override;
  end;

var
  GWatchLock: TCriticalSection;
  GWatchSuite, GWatchWhat, GWatchText: string;
  GWatchBeat: Integer;
  GWatchQuiet: Integer;
  GWatchdog: TSpecWatchdog;

procedure TSpecWatchdog.Execute;
var
  LLast, LStill: Integer;
  LWhat, LText: string;
begin
  LLast := -1;
  LStill := 0;
  while not Terminated do
  begin
    Sleep(1000);
    if Terminated then
      Break;
    if GWatchBeat = LLast then
      Inc(LStill)
    else
      LStill := 0;
    LLast := GWatchBeat;
    if LStill >= GWatchQuiet then
    begin
      GWatchLock.Enter;
      try
        LWhat := GWatchWhat;
        LText := GWatchText;
      finally
        GWatchLock.Leave;
      end;
      Writeln(Format('FAIL: no progress for %d s (a hang) on: %s',
        [GWatchQuiet, LWhat]));
      if LText <> '' then
        Writeln(Copy(LText, 1, 4000));
      Writeln(Format('=== %s: aborted ===', [GWatchSuite]));
      ExitProcess(2);
    end;
  end;
end;

procedure SpecWatchStart(const ASuite: string; AQuietSeconds: Integer);
begin
  SpecWatchStop;
  GWatchSuite := ASuite;
  GWatchQuiet := AQuietSeconds;
  GWatchWhat := '(start)';
  GWatchText := '';
  GWatchdog := TSpecWatchdog.Create(False);
end;

procedure SpecWatch(const AWhat, AText: string);
begin
  GWatchLock.Enter;
  try
    GWatchWhat := AWhat;
    GWatchText := AText;
  finally
    GWatchLock.Leave;
  end;
  AtomicIncrement(GWatchBeat);
end;

procedure SpecWatchStop;
begin
  if GWatchdog <> nil then
  begin
    GWatchdog.Terminate;
    GWatchdog.WaitFor;
    FreeAndNil(GWatchdog);
  end;
end;

{ ---- the tree checker ---- }

function SpecTreeVerdict(const APre: TPasPreprocessed; const ATree: TPasTree;
  AStatements, AValid, AInterfacePrefix: Boolean): string;
var
  LReport: TPasCheckReport;
  LDiags: TArray<TPasParseDiag>;
  LLines: TArray<string>;
  LIdx: Integer;
begin
  LReport.Init;
  CheckTree(ATree, AValid, LReport);
  if AStatements then
    CompareTrees(ATree, TPasParser.ParseStatements(APre, LDiags), LReport)
  else
  begin
    CompareTrees(ATree, TPasParser.ParseFile(APre, LDiags), LReport);
    if AInterfacePrefix then
      CheckInterfacePrefix(TPasParser.ParseFile(APre, LDiags, True), ATree,
        LReport);
  end;
  Result := '';
  LLines := CheckReportText(ATree, LReport).Split([sLineBreak],
    TStringSplitOptions.ExcludeEmpty);
  for LIdx := 0 to High(LLines) do
    Result := Result + '    ' + LLines[LIdx] + sLineBreak;
end;

initialization
  GWatchLock := TCriticalSection.Create;

finalization
  SpecWatchStop;
  GWatchLock.Free;

end.
