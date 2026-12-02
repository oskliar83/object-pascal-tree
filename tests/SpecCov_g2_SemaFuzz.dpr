program SpecCov_g2_SemaFuzz;

{
  Spec chapters 02-04, group g2 of the coverage audit: BROKEN code through the
  whole analysis. The seeds and the token mutations are SpecCov_g2_Fuzz's
  (fixtures\speccov-g2\fuzzseeds.txt), but each mutant goes through
  TPasSemaProject.AnalyzeProject - every stage, hints and warnings on - not
  just the parser. The invariants, for every mutant: the analysis neither
  raises nor hangs (the watchdog names the mutant), every diagnostic it holds
  can be read (code, message, line), and a seed cut before its final `.` holds
  at least one diagnostic. A subset of the stray tokens is used (the parser
  suite has all of them): the analysis is the slower part.
}

{$APPTYPE CONSOLE}

uses
  Winapi.Windows,
  System.SysUtils,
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
  TTok = record
    S, E: Integer;   // 1-based, [S, E)
  end;

const
  STRAYS: array[0..5] of string = (';', ')', 'begin', 'end', ':=', '..');
  WATCHDOG_MS = 30000;

var
  GCounter: TPasSuiteCounter;
  GDir, GFile: string;
  GCur: string;
  GTick: Cardinal;
  GFails, GMutants: Integer;

function IsWord(C: Char): Boolean;
begin
  Result := CharInSet(C, ['A'..'Z', 'a'..'z', '0'..'9', '_', '$']);
end;

function Tokenize(const AText: string): TArray<TTok>;
var
  LList: TList<TTok>;
  P, Q, L: Integer;
  T: TTok;
  LTwo: string;

  procedure Add(AStart, AEnd: Integer);
  begin
    T.S := AStart;
    T.E := AEnd;
    LList.Add(T);
  end;

begin
  LList := TList<TTok>.Create;
  try
    L := Length(AText);
    P := 1;
    while P <= L do
    begin
      LTwo := Copy(AText, P, 2);
      if AText[P] <= ' ' then
        Inc(P)
      else if IsWord(AText[P]) then
      begin
        Q := P;
        while (Q <= L) and IsWord(AText[Q]) do
          Inc(Q);
        Add(P, Q);
        P := Q;
      end
      else if AText[P] = '''' then
      begin
        Q := P + 1;
        while (Q <= L) and (AText[Q] <> '''') do
          Inc(Q);
        Add(P, Q + 1);
        P := Q + 1;
      end
      else if LTwo = '//' then
      begin
        while (P <= L) and (AText[P] <> #10) do
          Inc(P);
      end
      else if (LTwo = ':=') or (LTwo = '..') or (LTwo = '<>') or
        (LTwo = '<=') or (LTwo = '>=') then
      begin
        Add(P, P + 2);
        Inc(P, 2);
      end
      else
      begin
        Add(P, P + 1);
        Inc(P);
      end;
    end;
    Result := LList.ToArray;
  finally
    LList.Free;
  end;
end;

procedure WatchdogProc;
begin
  while True do
  begin
    Sleep(500);
    if GetTickCount - GTick > WATCHDOG_MS then
    begin
      Writeln('HANG (over ', WATCHDOG_MS, ' ms) on the mutant:');
      Writeln(GCur);
      Writeln('=== SpecCov_g2_SemaFuzz: HUNG ===');
      Flush(Output);
      ExitProcess(3);
    end;
  end;
end;

// '' when the mutant satisfies the invariants, else the failure.
function Judge(const AText: string; ACut: Boolean): string;
var
  LProj: TPasSemaProject;
  LId, LIdx, LCount: Integer;
  LM: TPasSemaModel;
  LSink: Integer;
begin
  Result := '';
  GCur := AText;
  GTick := GetTickCount;
  LCount := 0;
  try
    TFile.WriteAllText(GFile, AText, TEncoding.ANSI);
    LProj := TPasSemaProject.Create(pfWin64, [GDir], []);
    try
      LProj.ReportOptions := [roWarnings, roHints];
      LProj.DccErrorCut := True;
      LProj.AnalyzeProject(GFile);
      LSink := 0;
      for LId := 0 to LProj.ModelCount - 1 do
      begin
        LM := LProj.Model(LId);
        if LM = nil then
          Continue;
        for LIdx := 0 to High(LM.Diags) do
        begin
          Inc(LCount);
          Inc(LSink, Length(LM.Diags[LIdx].Code) + Length(LM.Diags[LIdx].Msg) +
            LM.Diags[LIdx].Line);
        end;
      end;
      if LSink < 0 then
        Result := 'impossible';
    finally
      LProj.Free;
    end;
    if ACut and (LCount = 0) then
      Result := '    a cut program holds no diagnostic' + sLineBreak;
  except
    on E: Exception do
      Result := '    raised ' + E.ClassName + ': ' + E.Message + sLineBreak;
  end;
end;

procedure Mutant(const AName, AKind: string; const AText: string; ACut: Boolean);
var
  LMsg: string;
begin
  Inc(GMutants);
  LMsg := Judge(AText, ACut);
  if LMsg <> '' then
  begin
    Inc(GFails);
    if GFails <= 5 then
    begin
      Writeln('FAIL: ', AName, ' ', AKind);
      Writeln(LMsg);
      Writeln('--- mutant:');
      Writeln(AText);
      Writeln('---');
    end;
  end;
end;

procedure FuzzSeed(const AName, AText: string);
var
  LT: TArray<TTok>;
  I, J, LDot: Integer;
  LHead, LTail, LTok, LNext: string;

  function Slice(A, B: Integer): string;
  begin
    Result := Copy(AText, A, B - A);
  end;

begin
  LT := Tokenize(AText);
  LDot := High(LT);
  for I := 0 to High(LT) do
  begin
    LHead := Slice(1, LT[I].S);
    LTok := Slice(LT[I].S, LT[I].E);
    LTail := Slice(LT[I].E, Length(AText) + 1);
    Mutant(AName, Format('cut before token %d (%s)', [I, LTok]), LHead, I >= LDot);
    Mutant(AName, Format('delete token %d (%s)', [I, LTok]), LHead + LTail, False);
    Mutant(AName, Format('double token %d (%s)', [I, LTok]),
      LHead + LTok + ' ' + LTok + LTail, False);
    if I < High(LT) then
    begin
      LNext := Slice(LT[I + 1].S, LT[I + 1].E);
      Mutant(AName, Format('swap tokens %d, %d (%s %s)', [I, I + 1, LTok, LNext]),
        LHead + LNext + ' ' + LTok + Slice(LT[I + 1].E, Length(AText) + 1), False);
    end;
    for J := 0 to High(STRAYS) do
    begin
      Mutant(AName, Format('replace token %d (%s) by %s', [I, LTok, STRAYS[J]]),
        LHead + STRAYS[J] + LTail, False);
      Mutant(AName, Format('insert %s before token %d (%s)', [STRAYS[J], I, LTok]),
        LHead + STRAYS[J] + ' ' + LTok + LTail, False);
    end;
  end;
end;

procedure LoadAndRun;
var
  LLine, LName, LBody: string;
  LSeeds: TList<TPair<string, string>>;
  LPair: TPair<string, string>;

  procedure Flush1;
  begin
    if LName <> '' then
      LSeeds.Add(TPair<string, string>.Create(LName, LBody));
    LBody := '';
  end;

begin
  LSeeds := TList<TPair<string, string>>.Create;
  try
    LName := '';
    LBody := '';
    for LLine in TFile.ReadAllText(TPath.Combine(ExtractFilePath(ParamStr(0)),
      '..\fixtures\speccov-g2\fuzzseeds.txt')).Replace(#13#10, #10).Split([#10]) do
      if LLine.StartsWith('### ') then
      begin
        Flush1;
        LName := Copy(LLine, 5, MaxInt).Trim;
      end
      else
        LBody := LBody + LLine + #13#10;
    Flush1;
    GCounter.Ok('the fixture holds the seeds', LSeeds.Count >= 10);
    for LPair in LSeeds do
    begin
      GCounter.Ok(LPair.Key + ': the seed analyzes', Judge(LPair.Value, False) = '');
      GFails := 0;
      GMutants := 0;
      FuzzSeed(LPair.Key, LPair.Value);
      GCounter.Ok(Format('%s: %d mutants, %d violations', [LPair.Key,
        GMutants, GFails]), GFails = 0);
    end;
  finally
    LSeeds.Free;
  end;
end;

begin
  GCounter.Init;
  GDir := TPath.Combine(TPath.GetTempPath, 'PasTreeSpecCovG2Fuzz_' +
    IntToStr(GetCurrentProcessId));
  GFile := TPath.Combine(GDir, 'M.dpr');
  GTick := GetTickCount;
  TThread.CreateAnonymousThread(WatchdogProc).Start;
  try
    try
      TDirectory.CreateDirectory(GDir);
      LoadAndRun;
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
  if GCounter.Finish('SpecCov_g2_SemaFuzz') then
    ExitCode := 1;
end.
