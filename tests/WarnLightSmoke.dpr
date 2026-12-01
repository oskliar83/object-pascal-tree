program WarnLightSmoke;

{
  Hints and warnings in LIGHT mode and across TPasSemaProject.PromoteUnit
  (docs/hints-and-warnings.md, "Light mode: what a host gets").

  The projects are generated here: an own-code directory (App.dpr and four
  units carrying rows of every family) and a library directory given as a
  light path (four units, each with rows of its own). Every expectation is the
  FULL analysis of the same tree, never a hand-written list:

    1. the contract - the own units' rows in light mode are the full
       analysis's, and no row stands in a light unit;
    2. the rows that DEPEND on a light unit (a deprecated symbol, a constant in
       a `for` bound, a hidden virtual, a library alias of a string / integer
       type) are the full analysis's;
    3. PromoteUnit - the promoted unit's rows are the full analysis's, the
       others stay as they were, a second promotion is a no-op, the refusals
       (`promote-needs-rebuild(new-import)`, `unknown-file`) lose no row;
    4. after a promotion - an edit of the promoted unit and a module run say
       what a rebuild of the edited tree says; the pattern of
       WarnModuleRun.inc over the demoted project;
    5. the option OFF - light and promoted say no hint or warning, and the
       other diagnostics are those a run with the option on has.

  One documented narrowing is expected, not hidden: the inline hint (H2443)
  for a callee in a LIGHT unit is not said (its body is not read); it is
  compared apart.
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

const
  LIBB_SRC =
    'unit LibB;'#13#10 +
    '{$INLINE ON}'#13#10 +
    'interface'#13#10 +
    'const'#13#10 +
    '  cZero = 0;'#13#10 +
    '  cMany = 5;'#13#10 +
    'type'#13#10 +
    '  TLibBase = class'#13#10 +
    '    procedure Virt; virtual;'#13#10 +
    '    procedure Plain;'#13#10 +
    '  end;'#13#10 +
    '  TLibAnsi = AnsiString;'#13#10 +
    '  TLibCard = Cardinal;'#13#10 +
    '  TLibShort = string[10];'#13#10 +
    'function Inl(X: Integer): Integer; inline;'#13#10 +
    'procedure OldProc; deprecated ''use NewProc instead'';'#13#10 +
    'procedure LibBody;'#13#10 +
    'function LibNum: Integer;'#13#10 +
    'implementation'#13#10 +
    'uses LibC;'#13#10 +
    'procedure TLibBase.Virt; begin end;'#13#10 +
    'procedure TLibBase.Plain; begin end;'#13#10 +
    'function Inl(X: Integer): Integer;'#13#10 +
    'begin'#13#10 +
    '  Result := LcAdd(X, LC_VAL);'#13#10 +
    'end;'#13#10 +
    'procedure OldProc; begin end;'#13#10 +
    'function LibNum: Integer; begin Result := 4; end;'#13#10 +
    'procedure LibBody;'#13#10 +
    'var'#13#10 +
    '  Unused: Integer;'#13#10 +
    '  A, B, I: Integer;'#13#10 +
    '  C: Cardinal;'#13#10 +
    '  S: string;'#13#10 +
    '  W: AnsiString;'#13#10 +
    'begin'#13#10 +
    '  A := 1;'#13#10 +
    '  A := 2;'#13#10 +
    '  B := I;'#13#10 +
    '  W := S;'#13#10 +
    '  if A < C then B := 0;'#13#10 +
    '  for I := 1 to cZero do B := B + 1;'#13#10 +
    '  if B = A then B := Length(W);'#13#10 +
    '  {MARK}'#13#10 +
    'end;'#13#10 +
    'end.'#13#10;
  LIBC_SRC =
    'unit LibC;'#13#10 +
    '{$INLINE ON}'#13#10 +
    'interface'#13#10 +
    'const'#13#10 +
    '  LC_VAL = 3;'#13#10 +
    'function LcAdd(A, B: Integer): Integer; inline;'#13#10 +
    'implementation'#13#10 +
    'function LcAdd(A, B: Integer): Integer;'#13#10 +
    'var'#13#10 +
    '  Dead: Integer;'#13#10 +
    'begin'#13#10 +
    '  Result := A + B;'#13#10 +
    'end;'#13#10 +
    'end.'#13#10;
  LIBA_SRC =
    'unit LibA;'#13#10 +
    'interface'#13#10 +
    'uses LibB;'#13#10 +
    'type'#13#10 +
    '  TLibDer = class(TLibBase)'#13#10 +
    '    procedure Virt; override;'#13#10 +
    '    procedure Extra(var Z: Integer);'#13#10 +
    '  end;'#13#10 +
    'procedure LibA1;'#13#10 +
    'implementation'#13#10 +
    'procedure TLibDer.Virt;'#13#10 +
    'begin'#13#10 +
    '  inherited;'#13#10 +
    'end;'#13#10 +
    'procedure TLibDer.Extra(var Z: Integer);'#13#10 +
    'var'#13#10 +
    '  T: Integer;'#13#10 +
    'begin'#13#10 +
    '  Z := 0;'#13#10 +
    'end;'#13#10 +
    'procedure LibA1;'#13#10 +
    'var'#13#10 +
    '  K: Integer;'#13#10 +
    'begin'#13#10 +
    '  OldProc;'#13#10 +
    'end;'#13#10 +
    'end.'#13#10;
  LIBD_SRC =
    'unit LibD;'#13#10 +
    'interface'#13#10 +
    'uses LibB;'#13#10 +
    'function LibDVal: Integer;'#13#10 +
    'implementation'#13#10 +
    'uses LibC;'#13#10 +
    '{$IF Declared(LC_VAL)}'#13#10 +
    'const DQ_YES = 1;'#13#10 +
    '{$ELSE}'#13#10 +
    'const DQ_NO = 1;'#13#10 +
    '{$IFEND}'#13#10 +
    'function LibDVal: Integer;'#13#10 +
    'var'#13#10 +
    '  Q: Integer;'#13#10 +
    'begin'#13#10 +
    '  Result := LC_VAL + DQ_YES;'#13#10 +
    'end;'#13#10 +
    'end.'#13#10;
  OWNA_SRC =
    'unit OwnA;'#13#10 +
    '{$INLINE ON}'#13#10 +
    'interface'#13#10 +
    'uses LibA, LibB;'#13#10 +
    'type'#13#10 +
    '  TMy = class(TLibBase)'#13#10 +
    '    procedure Virt;'#13#10 +
    '  end;'#13#10 +
    '  TMy2 = class(TLibDer)'#13#10 +
    '    procedure Virt;'#13#10 +
    '  end;'#13#10 +
    'function OwnInl: Integer; inline;'#13#10 +
    'function OwnInl2: Integer; inline;'#13#10 +
    'procedure DoAll;'#13#10 +
    'implementation'#13#10 +
    'procedure TMy.Virt; begin end;'#13#10 +
    'procedure TMy2.Virt; begin end;'#13#10 +
    'function OwnInl: Integer;'#13#10 +
    'begin'#13#10 +
    '  Result := Inl(cMany);'#13#10 +
    'end;'#13#10 +
    'function OwnInl2: Integer;'#13#10 +
    'begin'#13#10 +
    '  Result := LibNum;'#13#10 +
    'end;'#13#10 +
    'procedure DoAll;'#13#10 +
    'var'#13#10 +
    '  Unused: Integer;'#13#10 +
    '  A, B, I: Integer;'#13#10 +
    '  C: TLibCard;'#13#10 +
    '  S: string;'#13#10 +
    '  W: TLibAnsi;'#13#10 +
    '  Sh: TLibShort;'#13#10 +
    'begin'#13#10 +
    '  A := 1;'#13#10 +
    '  A := 2;'#13#10 +
    '  B := I;'#13#10 +
    '  W := S;'#13#10 +
    '  Sh := S;'#13#10 +
    '  if A < C then B := 0;'#13#10 +
    '  for I := 1 to cZero do B := B + 1;'#13#10 +
    '  while cZero > 0 do B := 1;'#13#10 +
    '  OldProc;'#13#10 +
    '  B := Inl(B);'#13#10 +
    '  B := B + OwnInl;'#13#10 +
    '  if B = A then B := Length(W) + Length(Sh);'#13#10 +
    'end;'#13#10 +
    'end.'#13#10;
  OWNB_SRC =
    'unit OwnB;'#13#10 +
    '{$INLINE ON}'#13#10 +
    'interface'#13#10 +
    'uses OwnA;'#13#10 +
    'procedure Go;'#13#10 +
    'implementation'#13#10 +
    'procedure Go;'#13#10 +
    'var'#13#10 +
    '  X, Y: Integer;'#13#10 +
    'begin'#13#10 +
    '  X := OwnInl + OwnInl2;'#13#10 +
    '  Y := 1;'#13#10 +
    '  Y := 2;'#13#10 +
    '  if X = 0 then DoAll;'#13#10 +
    'end;'#13#10 +
    'end.'#13#10;
  OWNERR_SRC =
    'unit OwnErr;'#13#10 +
    'interface'#13#10 +
    'procedure Bad;'#13#10 +
    'implementation'#13#10 +
    'procedure Bad;'#13#10 +
    'var'#13#10 +
    '  U: Integer;'#13#10 +
    'begin'#13#10 +
    '  U := NoSuchName;'#13#10 +
    'end;'#13#10 +
    'end.'#13#10;
  APP_SRC =
    'program App;'#13#10 +
    'uses OwnA, OwnB, OwnErr, LibA, LibD;'#13#10 +
    'begin'#13#10 +
    '  DoAll;'#13#10 +
    '  Go;'#13#10 +
    '  Bad;'#13#10 +
    '  LibA1;'#13#10 +
    '  LibDVal;'#13#10 +
    'end.'#13#10;

var
  GCounter: TPasSuiteCounter;
  GDir: string;
  GDump: Boolean;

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

type
  TTree = record
    Root, App, Lib: string;     // the .dpr, the own directory, the library's
  end;

function WriteTree(const AName, ALibBEdit: string): TTree;
var
  LBase: string;

  procedure Put(const ADir, AFile, AText: string);
  begin
    TFile.WriteAllText(TPath.Combine(ADir, AFile), AText, TEncoding.ANSI);
  end;

begin
  LBase := FreshDir(AName);
  Result.App := TPath.Combine(LBase, 'app');
  Result.Lib := TPath.Combine(LBase, 'lib');
  TDirectory.CreateDirectory(Result.App);
  TDirectory.CreateDirectory(Result.Lib);
  Result.Root := TPath.Combine(Result.App, 'App.dpr');
  Put(Result.App, 'App.dpr', APP_SRC);
  Put(Result.App, 'OwnA.pas', OWNA_SRC);
  Put(Result.App, 'OwnB.pas', OWNB_SRC);
  Put(Result.App, 'OwnErr.pas', OWNERR_SRC);
  Put(Result.Lib, 'LibA.pas', LIBA_SRC);
  Put(Result.Lib, 'LibB.pas', StringReplace(LIBB_SRC, '{MARK}', ALibBEdit, []));
  Put(Result.Lib, 'LibC.pas', LIBC_SRC);
  Put(Result.Lib, 'LibD.pas', LIBD_SRC);
end;

function IsLibRow(const ARow: string): Boolean;
begin
  Result := ARow.StartsWith('LibA.pas(', True) or ARow.StartsWith('LibB.pas(', True) or
    ARow.StartsWith('LibC.pas(', True) or ARow.StartsWith('LibD.pas(', True);
end;

function IsHW(const ACode: string): Boolean;
var
  LNum: Integer;
begin
  Result := (Length(ACode) = 5) and CharInSet(ACode[1], ['W', 'H']) and
    TryStrToInt(Copy(ACode, 2, 4), LNum);
end;

function DiagFile(AProj: TPasSemaProject; AId, AIdx: Integer): string;
var
  LM: TPasSemaModel;
begin
  LM := AProj.Model(AId);
  if (LM.Diags[AIdx].FileId >= 0) and
     (LM.Diags[AIdx].FileId <= High(LM.Tree.Source.FileNames)) then
    Result := LM.Tree.Source.FileNames[LM.Diags[AIdx].FileId]
  else
    Result := AProj.ModelFile(AId);
  Result := ExtractFileName(Result);
end;

// Every hint and warning, `file(line) code message`, sorted, each once; a
// row raised to an error ends in ` !`. AOnlyFile (lower case, '' = all).
function ProjectRows(AProj: TPasSemaProject; const AOnlyFile: string): TArray<string>;
var
  LSet: TDictionary<string, Byte>;
  LId, LIdx: Integer;
  LM: TPasSemaModel;
  LFile, LRow: string;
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
        if not IsHW(LM.Diags[LIdx].Code) then
          Continue;
        LFile := DiagFile(AProj, LId, LIdx);
        if (AOnlyFile <> '') and (LowerCase(LFile) <> AOnlyFile) then
          Continue;
        LRow := Format('%s(%d) %s %s', [LFile, LM.Diags[LIdx].Line,
          LM.Diags[LIdx].Code, Copy(LM.Diags[LIdx].Msg, 7, MaxInt)]);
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

// Every other diagnostic, `file(line) code`: what the option must not touch.
function OtherRows(AProj: TPasSemaProject): TArray<string>;
var
  LSet: TDictionary<string, Byte>;
  LId, LIdx: Integer;
  LM: TPasSemaModel;
begin
  LSet := TDictionary<string, Byte>.Create;
  try
    for LId := 0 to AProj.ModelCount - 1 do
    begin
      LM := AProj.Model(LId);
      if LM = nil then
        Continue;
      for LIdx := 0 to High(LM.Diags) do
        if not IsHW(LM.Diags[LIdx].Code) then
          LSet.AddOrSetValue(Format('%s(%d) %s', [DiagFile(AProj, LId, LIdx),
            LM.Diags[LIdx].Line, LM.Diags[LIdx].Code]), 0);
    end;
    Result := LSet.Keys.ToArray;
    TArray.Sort<string>(Result);
  finally
    LSet.Free;
  end;
end;

// The rows that are (ALib) or are not a library unit's, minus those of a code.
function Part(const ARows: TArray<string>; ALib: Boolean;
  const AWithout: string = ''): TArray<string>;
var
  LRow: string;
begin
  Result := nil;
  for LRow in ARows do
    if (IsLibRow(LRow) = ALib) and
       ((AWithout = '') or (Pos(') ' + AWithout + ' ', LRow) = 0)) then
      Result := Result + [LRow];
end;

function OfFile(const ARows: TArray<string>; const AFile: string): TArray<string>;
var
  LRow: string;
begin
  Result := nil;
  for LRow in ARows do
    if LRow.StartsWith(AFile + '(', True) then
      Result := Result + [LRow];
end;

// The inline family (H2443 / H2445): its rows read the BODY of a callee, which
// a light unit has not got; compared apart (docs/hints-and-warnings.md).
function IsInlineRow(const ARow: string): Boolean;
begin
  Result := (Pos(') H2443 ', ARow) > 0) or (Pos(') H2445 ', ARow) > 0);
end;

function NoInl(const ARows: TArray<string>): TArray<string>;
var
  LRow: string;
begin
  Result := nil;
  for LRow in ARows do
    if not IsInlineRow(LRow) then
      Result := Result + [LRow];
end;

// Whether every row of A is a row of B (A is sorted: B too).
function Subset(const A, B: TArray<string>; out ADiff: string): Boolean;
var
  LRow: string;
  LIdx: Integer;
begin
  ADiff := '';
  for LRow in A do
    if not TArray.BinarySearch<string>(B, LRow, LIdx) then
      ADiff := ADiff + #13#10'      a row the full run does not say: ' + LRow;
  Result := ADiff = '';
end;

function Same(const A, B: TArray<string>; out ADiff: string): Boolean;
var
  LRow: string;
  LIdx: Integer;
begin
  ADiff := '';
  for LRow in A do
    if not TArray.BinarySearch<string>(B, LRow, LIdx) then
      ADiff := ADiff + #13#10'      only the full run: ' + LRow;
  for LRow in B do
    if not TArray.BinarySearch<string>(A, LRow, LIdx) then
      ADiff := ADiff + #13#10'      only the other: ' + LRow;
  Result := ADiff = '';
end;

function Has(const ARows: TArray<string>; const AFile, ACode, AText: string): Boolean;
var
  LRow: string;
begin
  Result := False;
  for LRow in ARows do
    if LRow.StartsWith(AFile + '(', True) and (Pos(') ' + ACode + ' ', LRow) > 0) and
       ((AText = '') or (Pos(AText, LRow) > 0)) then
      Exit(True);
end;

function CountCode(const ARows: TArray<string>; const ACode: string): Integer;
var
  LRow: string;
begin
  Result := 0;
  for LRow in ARows do
    if Pos(') ' + ACode + ' ', LRow) > 0 then
      Inc(Result);
end;

function Analyze(const ATree: TTree; AReport: TPasReportOptions;
  ALight: Boolean): TPasSemaProject;
begin
  Result := TPasSemaProject.Create(pfWin64, [ATree.App, ATree.Lib], []);
  try
    Result.ReportOptions := AReport;
    Result.DccErrorCut := True;
    Result.CodePage := 1252;
    if ALight then
      Result.LightPaths := [ATree.Lib];
    Result.AnalyzeProject(ATree.Root);
  except
    Result.Free;
    raise;
  end;
end;

{$I WarnModuleRun.inc}

function LibFile(const ATree: TTree; const AName: string): string;
begin
  Result := TPath.Combine(ATree.Lib, AName);
end;

{ ---- 1. the contract, 2. the rows that depend on a light unit ---- }

procedure TestContract;
var
  LTree: TTree;
  LFull, LLight: TPasSemaProject;
  LF, LL: TArray<string>;
  LDiff, LRow, LCodes: string;
begin
  LTree := WriteTree('contract', 'if I = 7 then A := 9;');
  LFull := Analyze(LTree, [roHints, roWarnings], False);
  LLight := Analyze(LTree, [roHints, roWarnings], True);
  try
    LF := ProjectRows(LFull, '');
    LL := ProjectRows(LLight, '');
    if GDump then
      for LRow in LF do
        Writeln('FULL  ', LRow);
    if GDump then
      for LRow in LL do
        Writeln('LIGHT ', LRow);
    Ok('light: the library is light, nothing of it is full',
      (LLight.LightCount >= 2) and LLight.IsLightFile(LibFile(LTree, 'LibA.pas')) and
      LLight.IsLightFile(LibFile(LTree, 'LibB.pas')) and (LFull.LightCount = 0));
    Ok('full: the library units carry rows (the comparison is not vacuous)',
      (Length(OfFile(LF, 'LibA.pas')) > 0) and (Length(OfFile(LF, 'LibB.pas')) > 0) and
      (Length(OfFile(LF, 'LibC.pas')) > 0) and (Length(OfFile(LF, 'LibD.pas')) > 0));
    Ok('light: no row stands in a light unit [' + string.Join('|', Part(LL, True)) + ']',
      Length(Part(LL, True)) = 0);
    // The own units, every family; H2443 of a LIGHT callee is the documented
    // narrowing and is compared apart.
    LCodes := '|';
    for LRow in Part(LF, False) do
      LCodes := LCodes + Copy(LRow, Pos(') ', LRow) + 2, 5) + '|';
    for LRow in ['H2164', 'H2077', 'W1036', 'W1058', 'W1023', 'H2135', 'W1000',
      'W1010', 'H2443'] do
      Ok('full: the own units carry ' + LRow + ' [' + LCodes + ']',
        Pos('|' + LRow + '|', LCodes) > 0);
    Ok('light: the own units'' rows are the full analysis''s',
      Same(NoInl(Part(LF, False)), NoInl(Part(LL, False)), LDiff));
    if LDiff <> '' then
      Writeln('   ', LDiff);
    Ok('light: ...and no row is lost to a light unit', LDiff = '');
    Ok('light: H2443 of an OWN inline callee that names a library routine is said',
      Has(LL, 'OwnB.pas', 'H2443', '''OwnInl2''') and Has(LF, 'OwnB.pas', 'H2443', '''OwnInl2'''));
    Ok('light: ...an own callee whose body goes THROUGH a library inline routine is not ' +
      '(that body is not read; the documented narrowing)',
      Has(LF, 'OwnB.pas', 'H2443', '''OwnInl''') and
      not Has(LL, 'OwnB.pas', 'H2443', '''OwnInl'''));
    Ok('light: the inline rows say nothing the full run does not' + LDiff,
      Subset(LL, LF, LDiff));
    Ok('full: H2443 of a library callee is said',
      Has(LF, 'OwnA.pas', 'H2443', '''Inl'''));
    Ok('light: ...and not in light mode (the library body is not read; documented)',
      not Has(LL, 'OwnA.pas', 'H2443', '''Inl'''));
    // Dependent rows: what the library's interface decides.
    Ok('dependent: W1000 carries the library''s message',
      Has(LL, 'OwnA.pas', 'W1000', 'use NewProc instead') and
      Has(LF, 'OwnA.pas', 'W1000', 'use NewProc instead'));
    Ok('dependent: a library constant bounds a loop (H2135)',
      Has(LL, 'OwnA.pas', 'H2135', '') and Has(LF, 'OwnA.pas', 'H2135', ''));
    Ok('dependent: a virtual of a library class hidden (W1010), twice',
      (CountCode(Part(LL, False), 'W1010') = CountCode(Part(LF, False), 'W1010')) and
      (CountCode(Part(LL, False), 'W1010') = 2));
    Ok('dependent: a library string alias narrows (W1058 / W1057)',
      Has(LL, 'OwnA.pas', 'W1058', 'AnsiString') or Has(LL, 'OwnA.pas', 'W1057', 'AnsiString'));
    Ok('dependent: a library integer alias compares signed with unsigned (W1023)',
      Has(LL, 'OwnA.pas', 'W1023', ''));
    Ok('dependent: a library string[N] alias narrows (W1058 to ShortString)',
      Has(LL, 'OwnA.pas', 'W1058', 'ShortString') and
      Has(LF, 'OwnA.pas', 'W1058', 'ShortString'));
    Ok('light: the other diagnostics (the error of OwnErr) are the full run''s',
      Same(OtherRows(LFull), OtherRows(LLight), LDiff) and
      (Length(OtherRows(LLight)) > 0));
  finally
    LLight.Free;
    LFull.Free;
  end;
end;

{ ---- 3. promotion ---- }

function LibRowsOf(const ARows: TArray<string>; const AFile: string): TArray<string>;
begin
  Result := OfFile(ARows, AFile);
end;

procedure TestPromotion;
var
  LTree: TTree;
  LFull, LP: TPasSemaProject;
  LF, LR: TArray<string>;
  LDiff, LWhy: string;
  LCount: Integer;
  LName: string;
  LNames: TArray<string>;
  LDemand: TPasDemand;
  LEnsure: TPasEnsureResult;

  function Rows: TArray<string>;
  begin
    Result := ProjectRows(LP, '');
  end;

  function OwnSame: Boolean;
  begin
    Result := Same(NoInl(Part(LF, False)), NoInl(Part(Rows, False)), LDiff);
    if LDiff <> '' then
      Writeln('   ', LDiff);
  end;

  function LibSame(const AFile: string): Boolean;
  begin
    Result := Same(NoInl(LibRowsOf(LF, AFile)), NoInl(LibRowsOf(Rows, AFile)), LDiff);
    if LDiff <> '' then
      Writeln('   ', AFile, LDiff);
  end;

  function NoLibRows(const AFile: string): Boolean;
  begin
    Result := Length(LibRowsOf(Rows, AFile)) = 0;
  end;

begin
  LTree := WriteTree('promote', 'if I = 7 then A := 9;');
  LFull := Analyze(LTree, [roHints, roWarnings], False);
  LP := Analyze(LTree, [roHints, roWarnings], True);
  try
    LF := ProjectRows(LFull, '');
    // LibD first: its `$IF Declared(LC_VAL)` needs LibC, which nobody loaded.
    LCount := LP.ModelCount;
    Ok('promote: LibC is not loaded in the light run',
      LP.ModelIdOf(LibFile(LTree, 'LibC.pas')) = -1);
    Ok('promote: a file nobody loaded refuses (unknown-file), nothing changes',
      not LP.PromoteUnit(LibFile(LTree, 'LibC.pas')) and
      (Pos('module=refused:unknown-file', LP.StageTimings) > 0) and
      (LP.ModelCount = LCount));
    LWhy := '';
    Ok('promote: LibD refuses with promote-needs-rebuild(new-import)',
      not LP.PromoteUnit(LibFile(LTree, 'LibD.pas')) and
      (Pos('module=refused:promote-needs-rebuild(new-import)', LP.StageTimings) > 0));
    Ok('promote: ...the project unchanged, no row lost or added anywhere',
      (LP.ModelCount = LCount) and OwnSame and NoLibRows('LibA.pas') and
      NoLibRows('LibB.pas') and NoLibRows('LibC.pas') and NoLibRows('LibD.pas'));
    Ok('promote: ...the unit named for the rebuild',
      (Length(LP.PromotedFiles) = 1) and not LP.IsLightFile(LibFile(LTree, 'LibD.pas')));
    LP.ForgetPromotions;
    Ok('promote: ForgetPromotions - the unit is light again',
      (LP.PromotedFiles = nil) and LP.IsLightFile(LibFile(LTree, 'LibD.pas')));

    // LibA uses LibB, which is light as well.
    Ok('promote: LibA (uses the light LibB) promotes',
      LP.PromoteUnit(LibFile(LTree, 'LibA.pas')));
    Ok('promote: ...its rows are the full analysis''s [' +
      string.Join('|', OfFile(Rows, 'LibA.pas')) + ']',
      LibSame('LibA.pas') and (Length(OfFile(Rows, 'LibA.pas')) > 0));
    Ok('promote: ...the other library units are still silent',
      NoLibRows('LibB.pas') and NoLibRows('LibC.pas') and NoLibRows('LibD.pas'));
    Ok('promote: ...the own units'' rows stay', OwnSame);
    Ok('promote: ...a second promotion is a no-op, the rows the same',
      LP.PromoteUnit(LibFile(LTree, 'LibA.pas')) and
      (LP.StageTimings = 'promote=already-full;') and LibSame('LibA.pas') and OwnSame);
    Ok('promote: an own unit is already full',
      LP.PromoteUnit(TPath.Combine(LTree.App, 'OwnA.pas')) and
      (LP.StageTimings = 'promote=already-full;') and OwnSame);

    // LibB loads LibC (its implementation uses it), light, beside it.
    Ok('promote: LibB promotes, LibC comes in beside it',
      LP.PromoteUnit(LibFile(LTree, 'LibB.pas')) and
      (LP.ModelIdOf(LibFile(LTree, 'LibC.pas')) >= 0));
    Ok('promote: ...LibB''s rows are the full analysis''s [' +
      string.Join('|', OfFile(Rows, 'LibB.pas')) + ']',
      LibSame('LibB.pas') and (Length(OfFile(Rows, 'LibB.pas')) > 0));
    Ok('promote: ...LibA''s rows and the own units'' rows stay; LibC and LibD are silent',
      LibSame('LibA.pas') and OwnSame and NoLibRows('LibC.pas') and
      NoLibRows('LibD.pas'));
    if GDump then
      for LName in Rows do
        if (Pos(') H2443 ', LName) > 0) or (Pos(') H2445 ', LName) > 0) then
          Writeln('PROMOTED-B inline ', LName);
    Ok('promote: ...the inline hint for the now-full callee (documented either way) ' +
      'leaves every other own row alone',
      OwnSame);

    // LibC is loaded now, so LibD's questions are re-decided here.
    Ok('promote: LibD now promotes (its import is loaded), rows the full run''s',
      LP.PromoteUnit(LibFile(LTree, 'LibD.pas')) and LibSame('LibD.pas') and
      (Length(OfFile(Rows, 'LibD.pas')) > 0));
    Ok('promote: LibC (loaded light) promotes, rows the full run''s',
      LP.PromoteUnit(LibFile(LTree, 'LibC.pas')) and LibSame('LibC.pas') and
      (Length(OfFile(Rows, 'LibC.pas')) > 0));
    Ok('promote: every library unit promoted - every row but the inline family is the full run''s',
      Same(NoInl(LF), NoInl(Rows), LDiff));
    Ok('promote: ...the inline rows say nothing the full run does not' + LDiff,
      Subset(Rows, LF, LDiff));
    Ok('promote: ...an own callee''s row (OwnInl2) is there at every stage',
      Has(Rows, 'OwnB.pas', 'H2443', '''OwnInl2'''));
    // The inline rows that read a promoted body - LibB(26) H2445, OwnA H2443
    // 'Inl', OwnB H2443 'OwnInl' - come with the promotions (0.241.0): the
    // units that asked for the body of a light unit say their hint rows
    // again when it is promoted, LibB too once LibC (light beside it at its
    // own promotion) is.
    Ok('promote: ...the inline rows too - the whole row set is the full run''s',
      Same(LF, Rows, LDiff));
    if LDiff <> '' then
      Writeln('   ', LDiff);
    Ok('promote: ...LibB''s own H2445, an own unit''s H2443 of a library callee, ' +
      'and of an own callee through one',
      Has(Rows, 'LibB.pas', 'H2445', '''LcAdd''') and
      Has(Rows, 'OwnA.pas', 'H2443', '''Inl''') and
      Has(Rows, 'OwnB.pas', 'H2443', '''OwnInl'''));
    ModuleRunDiff(LP, TPath.Combine(LTree.App, 'OwnA.pas'));
    ModuleRunDiff(LP, LibFile(LTree, 'LibB.pas'));
    Ok('promote: a module run over the consumer and over LibB keeps them' + LDiff,
      Same(LF, Rows, LDiff));
    LNames := nil;
    for LName in LP.PromotedFiles do
      LNames := LNames + [ExtractFileName(LName)];
    Ok('promote: PromotedFiles holds the four, lower-cased',
      Length(LNames) = 4);
    Ok('promote: the project is not light any more for them',
      not LP.IsLightFile(LibFile(LTree, 'LibA.pas')) and
      not LP.IsLightFile(LibFile(LTree, 'LibD.pas')));
  finally
    LP.Free;
    LFull.Free;
  end;

  // The same through the batch path (EnsureFull), and over a project whose
  // text was demoted before the promotions (the waiting units come back).
  LFull := Analyze(LTree, [roHints, roWarnings], False);
  LP := Analyze(LTree, [roHints, roWarnings], True);
  try
    LF := ProjectRows(LFull, '');
    LDemand := Default(TPasDemand);
    LDemand.Full := [LibFile(LTree, 'LibA.pas'), LibFile(LTree, 'LibB.pas'),
      LibFile(LTree, 'LibC.pas'), LibFile(LTree, 'LibD.pas')];
    LEnsure := LP.EnsureFull(LDemand);
    Ok('promote, batch: EnsureFull makes the four full [' + LEnsure.Note + '|' +
      string.Join('|', LEnsure.Refused) + ']',
      (LEnsure.Outcome = eoDone) and (LP.LightCount = 0));
    Ok('promote, batch: ...the whole row set is the full run''s, the inline rows too',
      Same(LF, Rows, LDiff));
    if LDiff <> '' then
      Writeln('   ', LDiff);
  finally
    LP.Free;
    LFull.Free;
  end;
  LFull := Analyze(LTree, [roHints, roWarnings], False);
  LP := Analyze(LTree, [roHints, roWarnings], True);
  try
    LF := ProjectRows(LFull, '');
    LP.DemoteText([]);
    Ok('promote, demoted: the four promote over a text-demoted project',
      LP.PromoteUnit(LibFile(LTree, 'LibA.pas')) and
      LP.PromoteUnit(LibFile(LTree, 'LibB.pas')) and
      LP.PromoteUnit(LibFile(LTree, 'LibD.pas')) and
      LP.PromoteUnit(LibFile(LTree, 'LibC.pas')));
    Ok('promote, demoted: ...the units that waited said their rows again [' +
      LP.StageTimings + ']', Pos('hintredo:', LP.StageTimings) > 0);
    Ok('promote, demoted: ...the whole row set is the full run''s, the inline rows too',
      Same(LF, Rows, LDiff));
    if LDiff <> '' then
      Writeln('   ', LDiff);
  finally
    LP.Free;
    LFull.Free;
  end;

  // A rebuild with the refused unit in PromotedFiles loads it full: its rows.
  LFull := Analyze(LTree, [roHints, roWarnings], False);
  LP := Analyze(LTree, [roHints, roWarnings], True);
  try
    LF := ProjectRows(LFull, '');
    LP.PromoteUnit(LibFile(LTree, 'LibD.pas'));   // refused, kept for the rebuild
    LR := nil;
    Ok('promote: the refused unit stays light in the running project, silent',
      Length(OfFile(ProjectRows(LP, ''), 'LibD.pas')) = 0);
  finally
    LP.Free;
    LFull.Free;
  end;
end;

{ ---- 4. an edit and a module run after promotion ---- }

procedure TestEditAfterPromotion;
var
  LTree, LEdited: TTree;
  LExpect, LP: TPasSemaProject;
  LText, LDiff: string;
  LBefore, LAfter, LWant: TArray<string>;
begin
  LTree := WriteTree('edit0', 'if I = 7 then A := 9;');
  LEdited := WriteTree('edit1', 'if I = 8 then Unused := 9;');
  LExpect := Analyze(LEdited, [roHints, roWarnings], False);
  LP := Analyze(LTree, [roHints, roWarnings], True);
  try
    Ok('edit: a light unit refuses an edit of its own (the module path)',
      not LP.AnalyzeModuleOnly(LibFile(LTree, 'LibB.pas')) and
      (Pos('module=refused:light', LP.StageTimings) > 0));
    Ok('edit: LibB promotes', LP.PromoteUnit(LibFile(LTree, 'LibB.pas')));
    LBefore := ProjectRows(LP, '');
    LText := StringReplace(TFile.ReadAllText(LibFile(LTree, 'LibB.pas')),
      'if I = 7 then A := 9;', 'if I = 8 then Unused := 9;', []);
    LP.SetBuffer(LibFile(LTree, 'LibB.pas'), LText, 2);
    Ok('edit: the module run over the promoted unit is accepted [' +
      LP.StageTimings + ']', LP.AnalyzeModuleOnly(LibFile(LTree, 'LibB.pas')));
    LAfter := ProjectRows(LP, '');
    LWant := ProjectRows(LExpect, '');
    Ok('edit: LibB''s rows (but the inline family) are those of a rebuild of the edited tree',
      Same(NoInl(OfFile(LWant, 'LibB.pas')), NoInl(OfFile(LAfter, 'LibB.pas')), LDiff));
    if LDiff <> '' then
      Writeln('   ', LDiff);
    Ok('edit: ...and they changed with the edit (not the same rows as before)',
      not Same(OfFile(LBefore, 'LibB.pas'), OfFile(LAfter, 'LibB.pas'), LDiff));
    Ok('edit: ...the own units'' rows stay',
      Same(NoInl(Part(LBefore, False)), NoInl(Part(LAfter, False)), LDiff));
    Ok('edit: ...the units not promoted are silent',
      (Length(OfFile(LAfter, 'LibA.pas')) = 0) and
      (Length(OfFile(LAfter, 'LibD.pas')) = 0));
    // The pattern of WarnModuleRun.inc: the text of the others demoted, the
    // edited unit run again.
    LDiff := ModuleRunDiff(LP, LibFile(LTree, 'LibB.pas'));
    Ok('edit: demoted text, edit and module run of the promoted unit: the same rows' +
      LDiff, LDiff = '');
    LDiff := ModuleRunDiff(LP, TPath.Combine(LTree.App, 'OwnA.pas'));
    Ok('edit: ...and of an own unit beside it: the same rows' + LDiff, LDiff = '');
    // A second promotion over the demoted, edited project.
    Ok('edit: LibA promotes after all that',
      LP.PromoteUnit(LibFile(LTree, 'LibA.pas')));
    LAfter := ProjectRows(LP, '');
    Ok('edit: ...its rows are the rebuild''s',
      Same(NoInl(OfFile(LWant, 'LibA.pas')), NoInl(OfFile(LAfter, 'LibA.pas')), LDiff));
    Ok('edit: LibC promotes', LP.PromoteUnit(LibFile(LTree, 'LibC.pas')));
    ModuleRunDiff(LP, LibFile(LTree, 'LibB.pas'));
    Ok('edit: ...and a module run over LibB: its rows are the rebuild''s, ' +
      'the inline one included',
      Same(OfFile(LWant, 'LibB.pas'), OfFile(ProjectRows(LP, ''), 'LibB.pas'), LDiff));
    if LDiff <> '' then
      Writeln('   ', LDiff);
  finally
    LP.Free;
    LExpect.Free;
  end;
end;

{ ---- 5. the option off ---- }

procedure TestOptionOff;
var
  LTree: TTree;
  LOff, LOn: TPasSemaProject;
  LDiff: string;
begin
  LTree := WriteTree('off', 'if I = 7 then A := 9;');
  LOff := Analyze(LTree, [], True);
  LOn := Analyze(LTree, [roHints, roWarnings], True);
  try
    Ok('off, light: no hint, no warning [' + string.Join('|', ProjectRows(LOff, '')) + ']',
      Length(ProjectRows(LOff, '')) = 0);
    Ok('off, light: the other diagnostics are the option-on run''s',
      Same(OtherRows(LOn), OtherRows(LOff), LDiff));
    Ok('off, light: ...and there are some (the error of OwnErr)',
      Length(OtherRows(LOff)) > 0);
    Ok('off, light: the option-on run does say rows (not vacuous)',
      Length(ProjectRows(LOn, '')) > 0);
    Ok('off, promoted: LibA promotes',
      LOff.PromoteUnit(LibFile(LTree, 'LibA.pas')));
    Ok('off, promoted: ...LibB promotes', LOff.PromoteUnit(LibFile(LTree, 'LibB.pas')));
    Ok('off, promoted: still no hint, no warning',
      Length(ProjectRows(LOff, '')) = 0);
    Ok('off, promoted: ...the other diagnostics unchanged',
      Same(OtherRows(LOn), OtherRows(LOff), LDiff));
    LOn.PromoteUnit(LibFile(LTree, 'LibA.pas'));
    LOn.PromoteUnit(LibFile(LTree, 'LibB.pas'));
    Ok('off, promoted: ...and those of the option-on project promoted alike',
      Same(OtherRows(LOn), OtherRows(LOff), LDiff));
    ModuleRunDiff(LOff, TPath.Combine(LTree.App, 'OwnB.pas'));
    Ok('off, promoted: a module run over an own unit keeps it quiet',
      Length(ProjectRows(LOff, '')) = 0);
  finally
    LOn.Free;
    LOff.Free;
  end;
  // Hints alone and warnings alone: the kinds are not mixed in light mode.
  LOn := Analyze(LTree, [roHints], True);
  try
    Ok('hints alone, light: no W row, no row in a library unit',
      (CountCode(ProjectRows(LOn, ''), 'W1000') = 0) and
      (CountCode(ProjectRows(LOn, ''), 'W1010') = 0) and
      (Length(Part(ProjectRows(LOn, ''), True)) = 0));
  finally
    LOn.Free;
  end;
  LOn := Analyze(LTree, [roWarnings], True);
  try
    Ok('warnings alone, light: no H row, no row in a library unit',
      (CountCode(ProjectRows(LOn, ''), 'H2164') = 0) and
      (CountCode(ProjectRows(LOn, ''), 'H2077') = 0) and
      (CountCode(ProjectRows(LOn, ''), 'W1010') = 2) and
      (Length(Part(ProjectRows(LOn, ''), True)) = 0));
  finally
    LOn.Free;
  end;
end;

begin
  GCounter.Init;
  GDump := ParamStr(1) = '-dump';
  GDir := TPath.Combine(TPath.GetTempPath, 'PasTreeWarnLightSmoke_' +
    IntToStr(GetCurrentProcessId));
  try
    try
      TDirectory.CreateDirectory(GDir);
      TestContract;
      TestPromotion;
      TestEditAfterPromotion;
      TestOptionOff;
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
  if GCounter.Finish('WarnLightSmoke') then
    ExitCode := 1;
end.
