program SpecCov_g2_Depth;

{
  Spec chapters 02-04, group g2 of the coverage audit: HUGE input. Generated
  text for the constructs of the chapters - nested parentheses, unary chains
  (- not @ ^), operator chains, nested if-expressions, set constructors, calls,
  casts, index and member chains, aggregates, type constructors, blocks and
  anonymous methods; and flat width - a 200,000-member enumeration, a
  100,000-element set constructor and array initializer, a 100,000-term
  string concatenation, a megabyte identifier, string literal and number.

  Each case goes through the parser AND the whole analysis (hints and
  warnings on): a recursion with no guard is a stack overflow, which no
  `except` catches and which ends the process. So this is a driver: run with
  no argument it starts itself once per case (with a time limit), and a case
  passes only when its own process exits 0. The promise being tested is the
  parser's depth limit (PasMaxNesting, EnterGuard): a tree too deep for the
  analysis' stack is ONE diagnostic (F2084), never a crash, a hang, an
  exception or a row per token - and the child checks it got exactly that.
}

{$APPTYPE CONSOLE}

uses
  Winapi.Windows,
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.StrUtils,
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

var
  N: Integer = 100000;   // the size: a child run's second argument

const
  LIMIT_MS = 120000;
  HEAD =
    'program M;'#13#10 +
    'type TRec = record B: TRec; end; PRec = ^TRec;'#13#10 +
    'var I: Integer; B: Boolean; P: PInteger; S: string; O: TObject; St: set of Byte;'#13#10 +
    '  A: array[0..1] of Integer; R: TRec; PR: PRec;'#13#10 +
    'function F(X: Integer): Integer; begin Result := X; end;'#13#10 +
    'begin'#13#10;
  TAIL = #13#10'end.'#13#10;

function Stmt(const AText: string): string;
begin
  Result := HEAD + AText + TAIL;
end;

function Gen(ACase: Integer; out AName: string): string;
var
  LSb: TStringBuilder;
  LIdx: Integer;
begin
  Result := '';
  case ACase of
    0: begin AName := 'parentheses'; Result := Stmt('I := ' + DupeString('(', N) + '1' + DupeString(')', N) + ';'); end;
    1: begin AName := 'unary minus chain'; Result := Stmt('I := ' + DupeString('-', N) + '1;'); end;
    2: begin AName := 'not chain'; Result := Stmt('B := ' + DupeString('not ', N) + 'B;'); end;
    3: begin AName := 'plus chain'; Result := Stmt('I := 1' + DupeString(' + 1', N) + ';'); end;
    4: begin AName := 'mixed precedence chain'; Result := Stmt('I := 1' + DupeString(' + 2 * 3 - 4 div 5', N div 4) + ';'); end;
    5: begin AName := 'nested if-expressions (else side)'; Result := Stmt('I := ' + DupeString('if B then 1 else ', N) + '2;'); end;
    6: begin AName := 'nested if-expressions (then side)'; Result := Stmt('I := ' + DupeString('if B then ', N) + '1' + DupeString(' else 2', N) + ';'); end;
    7: begin AName := 'nested set constructors'; Result := Stmt('St := ' + DupeString('[', N) + DupeString(']', N) + ';'); end;
    8: begin AName := 'nested calls'; Result := Stmt('I := ' + DupeString('F(', N) + '1' + DupeString(')', N) + ';'); end;
    9: begin AName := 'deref chain'; Result := Stmt('I := PR' + DupeString('^', N) + ';'); end;
    10: begin AName := 'address chain'; Result := Stmt('P := ' + DupeString('@', N) + 'I;'); end;
    11: begin AName := 'index chain'; Result := Stmt('I := A' + DupeString('[0]', N) + ';'); end;
    12: begin AName := 'member chain'; Result := Stmt('R' + DupeString('.B', N) + '.B := R;'); end;
    13: begin AName := 'nested casts'; Result := Stmt('I := ' + DupeString('Integer(', N) + '1' + DupeString(')', N) + ';'); end;
    14: begin AName := 'nested begin-end'; Result := Stmt(DupeString('begin ', N) + DupeString(' end;', N)); end;
    15: begin AName := 'nested inline var blocks'; Result := Stmt(DupeString('begin var X := 1; ', N) + DupeString(' end;', N)); end;
    16: begin AName := 'nested if statements'; Result := Stmt(DupeString('if B then ', N) + 'I := 1;'); end;
    17: begin AName := 'nested anonymous methods'; Result := Stmt('S := ' + DupeString('function: string begin Result := ', N div 4) + '''x''' + DupeString('; end()', N div 4) + ';'); end;
    18: begin AName := 'nested array-of types'; Result := 'program M;'#13#10'type T = ' + DupeString('array of ', N) + 'Integer;'#13#10'begin'#13#10'end.'#13#10; end;
    19: begin AName := 'nested pointer types'; Result := 'program M;'#13#10'type T = ' + DupeString('^', N) + 'Integer;'#13#10'begin'#13#10'end.'#13#10; end;
    20: begin AName := 'nested parenthesised enum types'; Result := 'program M;'#13#10'type T = ' + DupeString('array[(', N div 10) + 'a)] of ' + 'Integer;'#13#10'begin'#13#10'end.'#13#10; end;
    21: begin AName := 'nested aggregate constants'; Result := 'program M;'#13#10'const C: Integer = ' + DupeString('(', N) + '1' + DupeString(')', N) + ';'#13#10'begin'#13#10'end.'#13#10; end;
    22: begin AName := 'nested set of arrays'; Result := 'program M;'#13#10'type T = ' + DupeString('set of ', N) + 'Byte;'#13#10'begin'#13#10'end.'#13#10; end;
    23: begin AName := 'relational chain'; Result := Stmt('B := 1' + DupeString(' < 1', N) + ';'); end;
    24: begin AName := 'is not chain'; Result := Stmt('B := O' + DupeString(' is not TObject', N) + ';'); end;
    25: begin AName := 'as chain'; Result := Stmt('O := O' + DupeString(' as TObject', N) + ';'); end;
    26: begin AName := 'set of nested subrange bounds'; Result := 'program M;'#13#10'type T = ' + DupeString('(1 + ', N div 10) + '1' + DupeString(')', N div 10) + '..9;'#13#10'begin'#13#10'end.'#13#10; end;
    27: begin AName := 'case labels'; LSb := TStringBuilder.Create; try LSb.Append('case I of '); for LIdx := 1 to N do LSb.Append(LIdx).Append(': ; '); LSb.Append('end;'); Result := Stmt(LSb.ToString); finally LSb.Free; end; end;
    28: begin AName := '200,000-member enumeration'; LSb := TStringBuilder.Create; try LSb.Append('program M;'#13#10'type T = ('); for LIdx := 1 to 2 * N do begin if LIdx > 1 then LSb.Append(', '); LSb.Append('e').Append(LIdx); end; LSb.Append(');'#13#10'var V: T;'#13#10'begin'#13#10'  V := e2;'#13#10'end.'#13#10); Result := LSb.ToString; finally LSb.Free; end; end;
    29: begin AName := '100,000-element set constructor'; LSb := TStringBuilder.Create; try LSb.Append('St := ['); for LIdx := 1 to N do begin if LIdx > 1 then LSb.Append(', '); LSb.Append(LIdx mod 256); end; LSb.Append('];'); Result := Stmt(LSb.ToString); finally LSb.Free; end; end;
    30: begin AName := '100,000-element array initializer'; LSb := TStringBuilder.Create; try LSb.Append('program M;'#13#10'const C: array[0..').Append(N - 1).Append('] of Integer = ('); for LIdx := 1 to N do begin if LIdx > 1 then LSb.Append(', '); LSb.Append(LIdx); end; LSb.Append(');'#13#10'begin'#13#10'end.'#13#10); Result := LSb.ToString; finally LSb.Free; end; end;
    31: begin AName := '100,000-term string concatenation'; Result := Stmt('S := ''a''' + DupeString(' + ''a''', N) + ';'); end;
    32: begin AName := 'megabyte identifier'; Result := Stmt('I := ' + DupeString('a', 1000000) + ';'); end;
    33: begin AName := 'megabyte string literal'; Result := Stmt('S := ''' + DupeString('a', 1000000) + ''';'); end;
    34: begin AName := 'megabyte decimal literal'; Result := Stmt('I := ' + DupeString('9', 1000000) + ';'); end;
    35: begin AName := 'megabyte hex literal'; Result := Stmt('I := $' + DupeString('F', 1000000) + ';'); end;
    36: begin AName := 'megabyte real literal'; Result := Stmt('S := 1.' + DupeString('5', 1000000) + 'e10;'); end;
    37: begin AName := 'megabyte char-code literal'; Result := Stmt('S := #' + DupeString('1', 1000000) + ';'); end;
    38: begin AName := '100,000 hash char literals'; Result := Stmt('S := ' + DupeString('#65', N) + ';'); end;
    39: begin AName := '100,000 statements'; Result := Stmt(DupeString('I := I + 1;'#13#10, N)); end;
    40: begin AName := '100,000 inline vars'; LSb := TStringBuilder.Create; try for LIdx := 1 to N do LSb.Append('var V').Append(LIdx).Append(' := ').Append(LIdx).Append(';'#13#10); Result := Stmt(LSb.ToString); finally LSb.Free; end; end;
    41: begin AName := '100,000 variables in one list'; LSb := TStringBuilder.Create; try LSb.Append('program M;'#13#10'var '); for LIdx := 1 to N do begin if LIdx > 1 then LSb.Append(', '); LSb.Append('v').Append(LIdx); end; LSb.Append(': Integer;'#13#10'begin'#13#10'end.'#13#10); Result := LSb.ToString; finally LSb.Free; end; end;
    42: begin AName := '100,000 constants'; LSb := TStringBuilder.Create; try LSb.Append('program M;'#13#10'const '#13#10); for LIdx := 1 to N do LSb.Append('k').Append(LIdx).Append(' = ').Append(LIdx).Append(';'#13#10); LSb.Append('begin'#13#10'end.'#13#10); Result := LSb.ToString; finally LSb.Free; end; end;
    43: begin AName := '100,000 chained constants'; LSb := TStringBuilder.Create; try LSb.Append('program M;'#13#10'const k0 = 1;'#13#10); for LIdx := 1 to N do LSb.Append('k').Append(LIdx).Append(' = k').Append(LIdx - 1).Append(' + 1;'#13#10); LSb.Append('begin'#13#10'end.'#13#10); Result := LSb.ToString; finally LSb.Free; end; end;
    44: begin AName := '100,000 chained aliases'; LSb := TStringBuilder.Create; try LSb.Append('program M;'#13#10'type t0 = Integer;'#13#10); for LIdx := 1 to N do LSb.Append('t').Append(LIdx).Append(' = t').Append(LIdx - 1).Append(';'#13#10); LSb.Append('var V: t').Append(N).Append(';'#13#10'begin'#13#10'  V := 1;'#13#10'end.'#13#10); Result := LSb.ToString; finally LSb.Free; end; end;
    45: begin AName := '100,000 chained subranges'; LSb := TStringBuilder.Create; try LSb.Append('program M;'#13#10'type t0 = 0..9;'#13#10); for LIdx := 1 to N do LSb.Append('t').Append(LIdx).Append(' = Low(t').Append(LIdx - 1).Append(')..High(t').Append(LIdx - 1).Append(');'#13#10); LSb.Append('begin'#13#10'end.'#13#10); Result := LSb.ToString; finally LSb.Free; end; end;
    46: begin AName := 'self-referencing constants'; Result := 'program M;'#13#10'const a = b; b = c; c = a;'#13#10'begin'#13#10'end.'#13#10; end;
    47: begin AName := 'self-referencing absolute chain'; LSb := TStringBuilder.Create; try LSb.Append('program M;'#13#10'var v0: Integer;'#13#10); for LIdx := 1 to 20000 do LSb.Append('v').Append(LIdx).Append(': Integer absolute v').Append(LIdx - 1).Append(';'#13#10); LSb.Append('begin'#13#10'end.'#13#10); Result := LSb.ToString; finally LSb.Free; end; end;
    48: begin AName := 'cyclic aliases'; Result := 'program M;'#13#10'type a = b; b = c; c = a;'#13#10'var V: a;'#13#10'begin'#13#10'end.'#13#10; end;
    49: begin AName := 'cyclic subranges'; Result := 'program M;'#13#10'type a = Low(b)..9; b = Low(a)..9;'#13#10'begin'#13#10'end.'#13#10; end;
    50: begin AName := 'record containing itself'; Result := 'program M;'#13#10'type R = record F: R; end;'#13#10'var V: R;'#13#10'begin'#13#10'  V.F.F.F.F := V;'#13#10'end.'#13#10; end;
    51: begin AName := 'static array of itself'; Result := 'program M;'#13#10'type A = array[0..1] of A;'#13#10'begin'#13#10'end.'#13#10; end;
    52: begin AName := 'huge array bounds'; Result := 'program M;'#13#10'var A: array[0..2147483647] of array[0..2147483647] of Byte; B: array[-9223372036854775808..9223372036854775807] of Byte;'#13#10'begin'#13#10'  A[0][0] := 1;'#13#10'end.'#13#10; end;
    53: begin AName := 'enum value overflow chain'; Result := 'program M;'#13#10'type T = (a = 2147483647, b, c, d);'#13#10'var V: set of T;'#13#10'begin'#13#10'end.'#13#10; end;
    54: begin AName := 'huge constant folding'; Result := 'program M;'#13#10'const a = 9223372036854775807 * 9223372036854775807 * 9223372036854775807; b = -9223372036854775808 div -1; c = 1 shl 100000; d = 1 / 0; e = 1e999999 * 1e999999;'#13#10'begin'#13#10'end.'#13#10; end;
  else
    AName := '';
  end;
end;

const
  CASE_COUNT = 55;
  SMALL = 1000;     // every case, whatever the analysis does with the big one
  BIG = 100000;     // the cases that survive it

// The cases too SLOW at BIG to run in a suite (spec 1.4.1 and
// docs/coverage.md, "Nesting depth": flat but huge input is not bounded):
// over 2 minutes for 28 (the 200,000-member enumeration), 13-28 s for 27
// (case labels) and 41 (the variable list). The SMALL run keeps them. The
// deep chains that overflowed the stack (3, 4, 9, 11, 12, 45) and the nested
// blocks that once gave a row per token (14, 15) run at BIG.
function BigIsSlow(ACase: Integer): Boolean;
begin
  Result := ACase in [27, 28, 41];
end;

{ What the parse of a case must report at size AN (docs/coverage.md,
  "Nesting depth"): ACut rows "F2084 Expression too complex"; ANest: one
  "F2084 Nesting too deep" row (a recursion or depth limit), else none;
  AOnly: no other row at all. }
procedure Expected(ACase, AN: Integer; out ACut: Integer; out ANest,
  AOnly: Boolean);
begin
  // A chain built by a loop - operators, selectors - past PasMaxNesting:
  // one cut. The mixed chain (4) is 500 operators at SMALL. A chain of
  // literals (3, 31) is built balanced and never cut.
  ACut := Ord((ACase in [9, 11, 12, 23, 24, 25]) or
    ((ACase = 4) and (AN > SMALL)));
  // Nesting by recursion past PAS_MAX_RECURSION: parentheses, unary chains,
  // if-expressions, set constructors, calls, casts, blocks, if statements,
  // anonymous methods, types, aggregates; the parenthesised enumerations
  // (20) are AN div 10 deep.
  ANest := (ACase in [0, 1, 2, 5, 6, 7, 8, 10, 13, 14, 15, 16, 17, 18, 21,
    22]) or ((ACase = 20) and (AN > SMALL));
  // The depth rows alone - the rest of the deep construct is skipped, not
  // read a token at a time - but where the text has errors of its own: an
  // anonymous method called with no parentheses round it (17, E2066 at
  // each), a pointer to a pointer type (19), parenthesised enumerations as
  // index types (20), a subrange bound of nested sums (26).
  AOnly := not (ACase in [17, 19, 20, 26]);
end;

// One case, in this process: parse, then analyze. Exit code 0 when neither
// raised and the parse reported what Expected says, 4 when it did not.
function RunOne(ACase: Integer): Integer;
var
  LName, LText, LDir, LFile: string;
  LPP: TPasPreprocessor;
  LSM: TPasSourceManager;
  LPre: TPasPreprocessed;
  LDiags: TArray<TPasParseDiag>;
  LProj: TPasSemaProject;
  LCut, LNest, LIdx, LWantCut: Integer;
  LWantNest, LOnly: Boolean;
begin
  Result := 0;
  LText := Gen(ACase, LName);
  LSM := TPasSourceManager.Create([]);
  LPP := TPasPreprocessor.Create(LSM, TPasDefines.Create(['MSWINDOWS', 'WIN64']));
  try
    try
      LPre := LPP.ProcessText('deep.pas', LText);
      TPasParser.ParseFile(LPre, LDiags);
      LCut := 0;
      LNest := 0;
      for LIdx := 0 to High(LDiags) do
        if LDiags[LIdx].Code = 'F2084' then
          if StartsText('Expression too complex', LDiags[LIdx].Msg) then
            Inc(LCut)
          else
            Inc(LNest);
      Writeln('parsed, ', Length(LDiags), ' diagnostic(s), cut ', LCut,
        ', nesting ', LNest);
      Expected(ACase, N, LWantCut, LWantNest, LOnly);
      if (LCut <> LWantCut) or (Ord(LWantNest) <> LNest) or
         (LOnly and (Length(LDiags) <> LCut + LNest)) then
      begin
        Writeln(Format('expected: cut %d, nesting %s, %s', [LWantCut,
          BoolToStr(LWantNest, True), IfThen(LOnly, 'nothing else',
          'other rows allowed')]));
        Result := 4;
      end;
      Flush(Output);
    except
      on E: Exception do
      begin
        Writeln('parser raised ', E.ClassName, ': ', E.Message);
        Exit(2);
      end;
    end;
  finally
    LPP.Free;
    LSM.Free;
  end;
  LDir := TPath.Combine(TPath.GetTempPath, 'PasTreeSpecCovG2Depth_' +
    IntToStr(GetCurrentProcessId));
  LFile := TPath.Combine(LDir, 'M.dpr');
  TDirectory.CreateDirectory(LDir);
  try
    TFile.WriteAllText(LFile, LText, TEncoding.ANSI);
    try
      LProj := TPasSemaProject.Create(pfWin64, [LDir], []);
      try
        LProj.ReportOptions := [roWarnings, roHints];
        LProj.DccErrorCut := True;
        LProj.AnalyzeProject(LFile);
      finally
        LProj.Free;
      end;
    except
      on E: Exception do
      begin
        Writeln('analysis raised ', E.ClassName, ': ', E.Message);
        Result := 3;
      end;
    end;
  finally
    try
      TDirectory.Delete(LDir, True);
    except
    end;
  end;
end;

// Starts this program on one case; the exit code, or -1 on a time-out.
function Spawn(ACase, ANum: Integer; out AExit: Cardinal): Boolean;
var
  LSI: TStartupInfo;
  LPI: TProcessInformation;
  LCmd: string;
begin
  FillChar(LSI, SizeOf(LSI), 0);
  LSI.cb := SizeOf(LSI);
  LCmd := '"' + ParamStr(0) + '" ' + IntToStr(ACase) + ' ' + IntToStr(ANum);
  UniqueString(LCmd);
  if not CreateProcess(nil, PChar(LCmd), nil, nil, False, 0, nil, nil, LSI, LPI) then
    Exit(False);
  try
    Result := WaitForSingleObject(LPI.hProcess, LIMIT_MS) = WAIT_OBJECT_0;
    if Result then
      GetExitCodeProcess(LPI.hProcess, AExit)
    else
    begin
      TerminateProcess(LPI.hProcess, 99);
      AExit := 99;
    end;
  finally
    CloseHandle(LPI.hProcess);
    CloseHandle(LPI.hThread);
  end;
end;

var
  GCounter: TPasSuiteCounter;
  LCase: Integer;
  LName: string;
  LExit: Cardinal;
  LDone: Boolean;
begin
  if ParamCount >= 2 then
  begin
    N := StrToInt(ParamStr(2));
    ExitCode := RunOne(StrToInt(ParamStr(1)));
    Exit;
  end;
  GCounter.Init;
  for LCase := 0 to CASE_COUNT - 1 do
  begin
    Gen(LCase, LName);
    LDone := Spawn(LCase, SMALL, LExit);
    GCounter.Ok(Format('%s, depth %d: exit %d%s', [LName, SMALL, LExit,
      IfThen(LDone, '', ' (time-out)')]), LDone and (LExit = 0));
    if not BigIsSlow(LCase) then
    begin
      LDone := Spawn(LCase, BIG, LExit);
      GCounter.Ok(Format('%s, depth %d: exit %d%s', [LName, BIG, LExit,
        IfThen(LDone, '', ' (time-out)')]), LDone and (LExit = 0));
    end;
  end;
  if GCounter.Finish('SpecCov_g2_Depth') then
    ExitCode := 1;
end.
