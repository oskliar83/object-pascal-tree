program SpecCov_g4_Parser;

{
  Spec coverage, group g4 (chapters 07 strings, 08 arrays, 09 records,
  10 pointers and files), the parser layer:

  - G4_STMT_CASES / G4_DECL_CASES: golden rows for the declaration and
    statement shapes of the four chapters that no suite pinned - the dump of
    each was read against the spec's AST hints and against what dcc 37.0
    accepts, not copied blind. Every row's tree also goes through the tree
    checker (PasTree.Ast.Check, I1-I8) like ParserSmoke's rows do.
  - Truncation: every proper prefix of a complete unit or program (cut after
    each token) lacks its final `end.`, so dcc rejects it - the parser must
    report a diagnostic, must not raise and must not hang, and the tree it
    builds must satisfy the invariants of an invalid parse.
  - Mutation: deleting, doubling or swapping one token of a valid unit must
    neither raise nor hang, keep the lexer's full-fidelity round trip and
    leave a tree the checker accepts.
  The seeds are the valid probes of fixtures\speccov-g4 (dcc 37.0 compiled
  them) and the declaration rows above. A hang ends the run through the
  watchdog (SpecCovKit); a checker finding of a filed defect is counted
  against its exemption in fixtures\speccov-g4\exempt-parser.txt, and each
  exemption must still be met.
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
  PasTree.Lexer in '..\source\PasTree.Lexer.pas',
  PasTree.SourceManager in '..\source\PasTree.SourceManager.pas',
  PasTree.Dcu in '..\source\PasTree.Dcu.pas',
  PasTree.Dcp in '..\source\PasTree.Dcp.pas',
  PasTree.Dcu.Source in '..\source\PasTree.Dcu.Source.pas',
  PasTree.Warnings in '..\source\PasTree.Warnings.pas',
  PasTree.Preprocessor in '..\source\PasTree.Preprocessor.pas',
  PasTree.Platforms in '..\source\PasTree.Platforms.pas',
  PasTree.Ast in '..\source\PasTree.Ast.pas',
  PasTree.Ast.Check in '..\source\PasTree.Ast.Check.pas',
  PasTree.Parser in '..\source\PasTree.Parser.pas',
  PasTree.TestKit in 'PasTree.TestKit.pas',
  SpecCovKit in 'SpecCovKit.pas';

{$I SpecCov_g4_Rows.inc}

var
  GExempt: TSpecExemptions;
  GInput: string;          // the seed now mutated: the exemptions' input
  FailCap: Integer = 5;    // failing mutants shown per case; -v: all

{ The checker's verdict on a tree, '' when it holds (RunSuite's callback). }
function TreeVerdict(const APre: TPasPreprocessed; const ATree: TPasTree;
  AStatements, AValid: Boolean): string;
begin
  Result := SpecTreeVerdict(APre, ATree, AStatements, AValid, False);
end;

{ Cut offsets after each token of ASource: a run of letters, digits and
  underscores, or any other single non-blank character. }
function CutOffsets(const ASource: string): TArray<Integer>;
var
  LIdx, LLen, LCount: Integer;

  function IsWordCh(C: Char): Boolean;
  begin
    Result := CharInSet(C, ['A'..'Z', 'a'..'z', '0'..'9', '_']);
  end;

begin
  LLen := Length(ASource);
  SetLength(Result, LLen);
  LCount := 0;
  LIdx := 1;
  while LIdx <= LLen do
  begin
    if CharInSet(ASource[LIdx], [' ', #9, #10, #13]) then
      Inc(LIdx)
    else
    begin
      if IsWordCh(ASource[LIdx]) then
        while (LIdx < LLen) and IsWordCh(ASource[LIdx + 1]) do
          Inc(LIdx);
      Result[LCount] := LIdx;      // the cut keeps ASource[1..LIdx]
      Inc(LCount);
      Inc(LIdx);
    end;
  end;
  SetLength(Result, LCount);
end;

{ True when every violation line of a verdict falls under an exemption. }
function OnlyFiled(const AVerdict: string): Boolean;
var
  LLine: string;
begin
  Result := True;
  for LLine in AVerdict.Split([sLineBreak], TStringSplitOptions.ExcludeEmpty) do
    if not GExempt.Match(GInput, LLine) then
      Result := False;
end;

{ Parses AText as a file; AMsg is '' when nothing went wrong. ADiags is the
  parse's diagnostic count. }
procedure ParseChecked(APP: TPasPreprocessor; const AText: string;
  out ADiags: Integer; out AMsg: string; ARoundtrip: Boolean);
var
  LPre: TPasPreprocessed;
  LDiags: TArray<TPasParseDiag>;
  LTree: TPasTree;
  LMismatch: Integer;
  LVerdict: string;
begin
  AMsg := '';
  ADiags := -1;
  SpecWatch('a g4 mutant', AText);
  try
    if ARoundtrip and not RoundtripHolds(AText, LMismatch) then
      AMsg := 'lexer round trip breaks at offset ' + IntToStr(LMismatch);
    LPre := APP.ProcessText('m.pas', AText);
    LTree := TPasParser.ParseFile(LPre, LDiags);
    ADiags := Length(LDiags);
    LVerdict := SpecTreeVerdict(LPre, LTree, False, ADiags = 0, False);
    if (LVerdict <> '') and not OnlyFiled(LVerdict) then
      AMsg := AMsg + LVerdict;
  except
    on E: Exception do
      AMsg := AMsg + 'raised ' + E.ClassName + ': ' + E.Message;
  end;
end;

{ ---- seeds ---- }

var
  GSeeds: TArray<string>;      // complete valid units and programs
  GSeedNames: TArray<string>;  // their names: the probe's, the row's

// A third of the fixture probes, chosen by name: a probe added to a fixture
// does not shift which of the others are seeds.
function SeedPick(const AName: string): Boolean;
var
  LSum: Cardinal;
  LIdx: Integer;
begin
  LSum := 0;
  for LIdx := 1 to Length(AName) do
    LSum := (LSum * 31 + Ord(AName[LIdx])) mod 65521;   // no overflow under $Q+
  Result := LSum mod 3 = 0;
end;

procedure AddSeedsFromFixtures;
var
  LFile, LLine, LCur, LName: string;
  LHasRows, LIn: Boolean;

  procedure Flush;
  begin
    if (LCur <> '') and not LHasRows and SeedPick(LName) then
    begin
      GSeeds := GSeeds + [LCur];
      GSeedNames := GSeedNames + [LName];
    end;
    LCur := '';
    LHasRows := False;
    LIn := False;
  end;

begin
  LCur := '';
  LName := '';
  // known.txt holds filed defects: not a valid seed
  for LFile in SpecProbeFiles('speccov-g4', False) do
  begin
    LHasRows := False;
    LIn := False;
    for LLine in TFile.ReadAllText(LFile).Replace(#13#10, #10).Split([#10]) do
    begin
      if LLine.StartsWith('### ') then
      begin
        Flush;
        LName := Copy(LLine, 5, MaxInt).Trim.Split([' '])[0];
      end
      else if LLine.StartsWith('@@ ') then
        LIn := True
      else if LLine.StartsWith('== ') or LLine.StartsWith('=~ ') then
        LHasRows := True
      else if LIn then
        LCur := LCur + LLine + #13#10;
    end;
    Flush;
  end;
end;

procedure AddSeedsFromRows;
var
  LRow: TPasCaseRow;
begin
  for LRow in G4_DECL_CASES do
  begin
    GSeeds := GSeeds + [DeclCaseText(LRow.Source)];
    GSeedNames := GSeedNames + ['row ' + LRow.Section + ' ' + LRow.Name];
  end;
end;

{ ---- the fuzz cases ---- }

type
  TFuzzKind = (fkTruncate, fkDelete, fkDouble, fkSwap);

function FuzzCase(const AName: string; APP: TPasPreprocessor;
  AKind: TFuzzKind): TPasCustomCase;
begin
  Result.Section := 'g4';
  Result.Name := AName;
  Result.Run :=
    function: TPasCheckResult
    var
      LSeed, LText, LMsg, LFails: string;
      LCuts: TArray<Integer>;
      LIdx, LDiags, LBadCount, LRuns, LStart, LEnd, LSeedIdx: Integer;
    begin
      Result.Passed := False;
      Result.Message := '';
      LFails := '';
      LBadCount := 0;
      LRuns := 0;
      for LSeedIdx := 0 to High(GSeeds) do
      begin
        LSeed := GSeeds[LSeedIdx];
        GInput := GSeedNames[LSeedIdx];
        LCuts := CutOffsets(LSeed);
        for LIdx := 0 to High(LCuts) do
        begin
          case AKind of
            fkTruncate:
              if LIdx = High(LCuts) then
                Continue
              else
                LText := Copy(LSeed, 1, LCuts[LIdx]);
            fkDelete, fkDouble, fkSwap:
              begin
                if LIdx mod 3 <> 0 then
                  Continue;            // a third of the tokens
                if LIdx = 0 then
                  LStart := 1
                else
                  LStart := LCuts[LIdx - 1] + 1;
                LEnd := LCuts[LIdx];
                if AKind = fkDelete then
                  LText := Copy(LSeed, 1, LStart - 1) +
                    Copy(LSeed, LEnd + 1, MaxInt)
                else if AKind = fkDouble then
                  LText := Copy(LSeed, 1, LEnd) + Copy(LSeed, LStart, MaxInt)
                else if LIdx < High(LCuts) then
                  // the token and the next one trade places
                  LText := Copy(LSeed, 1, LStart - 1) +
                    Copy(LSeed, LCuts[LIdx] + 1, LCuts[LIdx + 1] - LCuts[LIdx]) +
                    ' ' + Copy(LSeed, LStart, LCuts[LIdx] - LStart + 1) +
                    Copy(LSeed, LCuts[LIdx + 1] + 1, MaxInt)
                else
                  Continue;
              end;
          end;
          Inc(LRuns);
          ParseChecked(APP, LText, LDiags, LMsg, AKind <> fkTruncate);
          if (AKind = fkTruncate) and (LDiags = 0) and (LMsg = '') then
            LMsg := 'a proper prefix of a unit parsed with no diagnostic';
          if LMsg <> '' then
          begin
            Inc(LBadCount);
            if LBadCount <= FailCap then
              LFails := LFails + '  ' + LMsg + #13#10'  source:'#13#10 +
                LText + #13#10;
          end;
        end;
      end;
      Result.Passed := (LBadCount = 0) and (LRuns > 1000);
      if not Result.Passed then
        Result.Message := Format('  %d of %d mutants failed (%d seeds)'#13#10'%s',
          [LBadCount, LRuns, Length(GSeeds), LFails]);
    end;
end;

{ ---- hand-written broken sources: dcc 37.0 rejects each (spec 7.1.3, 8.1.1,
  9.1.3 ...); the parser must say so. ---- }

function BrokenCase(const ASection, AName, ASource: string;
  APP: TPasPreprocessor): TPasCustomCase;
begin
  Result.Section := ASection;
  Result.Name := 'broken: ' + AName;
  Result.Run :=
    function: TPasCheckResult
    var
      LDiags: Integer;
      LMsg: string;
    begin
      ParseChecked(APP, DeclCaseText(ASource), LDiags, LMsg, True);
      Result.Passed := (LMsg = '') and (LDiags > 0);
      Result.Message := '';
      if not Result.Passed then
        Result.Message := Format('  %d diagnostics; %s', [LDiags, LMsg]);
    end;
end;

function BuildBrokenCases(APP: TPasPreprocessor): TPasCustomCases;
begin
  Result := [
    BrokenCase('7.1.3', 'string[] empty capacity',
      'type T = string[];', APP),
    BrokenCase('7.1.3', 'string[ unclosed',
      'type T = string[5;', APP),
    BrokenCase('8.1.1', 'array with no of',
      'type T = array[0..1] Integer;', APP),
    BrokenCase('8.1.1', 'array with no element type',
      'type T = array[0..1] of ;', APP),
    BrokenCase('8.1.1', 'array bracket unclosed',
      'type T = array[0..1 of Integer;', APP),
    BrokenCase('8.1.1', 'array bracket closed twice',
      'type T = array[0..1]] of Integer;', APP),
    BrokenCase('8.1.1', 'array of of',
      'type T = array of of Integer;', APP),
    BrokenCase('8.1.1', 'dynamic array with bounds and no of',
      'type T = array[0..2];', APP),
    BrokenCase('8.1.1', 'array keyword alone',
      'type T = array;', APP),
    BrokenCase('8.1.1', 'typed constant array, unclosed aggregate',
      'const A: array[0..1] of Integer = (1, 2;', APP),
    BrokenCase('8.1.1', 'typed constant array, no opening paren',
      'const A: array[0..1] of Integer = 1, 2);', APP),
    BrokenCase('8.1.1', 'typed constant array, doubled comma',
      'const A: array[0..1] of Integer = (1,, 2);', APP),
    BrokenCase('9.1.1', 'record field with no type',
      'type T = record X, Y: ; end;', APP),
    BrokenCase('9.1.1', 'record field with no colon',
      'type T = record X Integer; end;', APP),
    BrokenCase('9.1.1', 'record field with two colons',
      'type T = record X:: Integer; end;', APP),
    BrokenCase('9.1.1', 'record with a number for a field name',
      'type T = record 1: Integer; end;', APP),
    BrokenCase('9.1.1', 'record with a reserved word for a field name',
      'type T = record begin: Integer; end;', APP),
    BrokenCase('9.1.1', 'record with a leading comma',
      'type T = record , X: Integer; end;', APP),
    BrokenCase('9.1.1', 'record closed twice',
      'type T = record X: Integer; end end;', APP),
    BrokenCase('9.1.1', 'record never closed',
      'type T = record X: Integer;', APP),
    BrokenCase('9.1.1', 'record field list ends in a comma',
      'type T = record X, end;', APP),
    BrokenCase('9.1.2', 'packed twice',
      'type T = packed packed record X: Integer; end;', APP),
    BrokenCase('9.1.2', 'packed with nothing after it',
      'type T = packed;', APP),
    BrokenCase('9.1.2', 'record align with no number',
      'type T = record X: Byte; end align;', APP),
    BrokenCase('9.1.3', 'variant arm without parentheses',
      'type T = record case Integer of 0: I: Integer; end;', APP),
    BrokenCase('9.1.3', 'two variant arms with no semicolon',
      'type T = record case Integer of 0: (I: Integer) 1: (J: Integer); end;',
      APP),
    BrokenCase('9.1.3', 'variant part with no selector type',
      'type T = record case of 0: (I: Integer); end;', APP),
    BrokenCase('9.1.3', 'variant part with no of',
      'type T = record case Integer 0: (I: Integer); end;', APP),
    BrokenCase('9.1.3', 'variant range label',
      'type T = record case Byte of 0..3: (I: Integer); end;', APP),
    BrokenCase('9.1.3', 'variant arm with no label',
      'type T = record case Byte of : (I: Integer); end;', APP),
    BrokenCase('9.1.3', 'variant arm paren unclosed',
      'type T = record case Byte of 0: (I: Integer; end;', APP),
    BrokenCase('9.1.3', 'tag with no colon type',
      'type T = record case Tag: of 0: (I: Integer); end;', APP),
    BrokenCase('9.1.3', 'a field after the variant part',
      'type T = record case Integer of 0: (I: Integer); X: Integer; end;', APP),
    BrokenCase('9.1.3', 'a second case in one record',
      'type T = record case Integer of 0: (I: Integer); case Integer of 1: ' +
      '(J: Integer); end;', APP),
    BrokenCase('9.2.1', 'method with no parameter list close',
      'type T = record procedure P(A: Integer; end;', APP),
    BrokenCase('9.2.1', 'record helper with no for',
      'type TH = record helper TR procedure P; end;', APP),
    BrokenCase('9.2.1', 'record helper for nothing',
      'type TH = record helper for end;', APP),
    BrokenCase('9.2.2', 'constructor with no name',
      'type T = record constructor (A: Integer); end;', APP),
    BrokenCase('9.3.1', 'class operator with no name',
      'type T = record class operator (A, B: T): T; end;', APP),
    BrokenCase('9.3.1', 'class operator with no parameter list close',
      'type T = record class operator Add(A, B: T: T; end;', APP),
    BrokenCase('9.3.1', 'class with no member after it',
      'type T = record class end;', APP),
    BrokenCase('10.1.1', 'pointer to nothing',
      'type P = ^;', APP),
    BrokenCase('10.1.1', 'double caret type',
      'type P = ^^Integer;', APP),
    BrokenCase('10.2.1', 'file of nothing',
      'type F = file of;', APP),
    BrokenCase('10.2.1', 'file with no of',
      'type F = file Integer;', APP),
    BrokenCase('10.2.1', 'file of of',
      'type F = file of of Byte;', APP),
    BrokenCase('10.2.1', 'file with a bracket',
      'type F = file[0..1] of Byte;', APP)
  ];
end;

var
  GSM: TPasSourceManager;
  GDefines: TPasDefines;
  GPP: TPasPreprocessor;
  GPassed, GFailed, LD: Integer;
  LM: string;
  LCounter: TPasSuiteCounter;
begin
  GExempt := TSpecExemptions.Create;
  GExempt.Load(SpecFixture('speccov-g4\exempt-parser.txt'));
  GSM := TPasSourceManager.Create([]);
  GDefines := TPasDefines.Create(['MSWINDOWS', 'WIN64']);
  GPP := TPasPreprocessor.Create(GSM, GDefines);
  try
    if ParamStr(1) = '-v' then
      FailCap := 100000;
    if ParamStr(1) = '-f' then
    begin
      ParseChecked(GPP, TFile.ReadAllText(ParamStr(2)), LD, LM, True);
      Writeln(LD, ' diagnostics; ', LM);
      Halt(0);
    end;
    AddSeedsFromRows;
    AddSeedsFromFixtures;
    SpecWatchStart('SpecCov_g4_Parser', 60, 5000);
    SpecWatch('the golden rows and the broken cases', '', False);
    RunSuite('SpecCov_g4_Parser', GPP, G4_STMT_CASES, G4_DECL_CASES,
      BuildBrokenCases(GPP) + [
        FuzzCase('every proper prefix of a unit is rejected', GPP, fkTruncate),
        FuzzCase('deleting one token breaks nothing', GPP, fkDelete),
        FuzzCase('doubling one token breaks nothing', GPP, fkDouble),
        FuzzCase('swapping two tokens breaks nothing', GPP, fkSwap)],
      GPassed, GFailed, TreeVerdict);
    SpecWatchStop;
    LCounter.Init;
    GExempt.Finish(LCounter);
    SpecWatchFinish(LCounter);
    if LCounter.Finish('SpecCov_g4_Parser exemptions and time') then
      Inc(GFailed);
    if GFailed > 0 then
      ExitCode := 1;
  finally
    GExempt.Free;
    GPP.Free;
    GDefines.Free;
    GSM.Free;
  end;
end.
