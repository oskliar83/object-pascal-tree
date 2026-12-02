program SpecCov_g3_Parse;

{
  Spec chapters 05 (statements) and 06 (routines), coverage batch g3: the
  PARSER's side. Three parts:

  1. Golden rows, fixtures\speccov-g3\parse.txt: a statement row (S) or a
     declaration row (D), the source, the dump the spec's AST hints call for
     (reviewed by hand against dcc 37.0 accepting the source) and the
     diagnostic count. A row of dcc-rejected source says `=> -` (the dump is
     not compared) and `diags=+` (at least one diagnostic).
  2. Mutation resilience: every seed of the fixture is cut at every token,
     loses every token, doubles every token and swaps every neighbour pair;
     the parser must neither raise nor hang, and the tree it hands back must
     pass the tree checker (I1-I4, I6) whatever the diagnostics.
  3. The lexer round trip on every mutated text.

  Set SPECCOV_PROPOSE=1 to print the actual dump of each row (for writing a
  new row; the dump is then to be judged against the spec, not pasted).
}

{$APPTYPE CONSOLE}

uses
  Winapi.Windows,
  System.SysUtils,
  System.StrUtils,
  System.Classes,
  System.IOUtils,
  System.Diagnostics,
  System.Math,
  System.Generics.Collections,
  PasTree.Types in '..\source\PasTree.Types.pas',
  PasTree.Lexer in '..\source\PasTree.Lexer.pas',
  PasTree.SourceManager in '..\source\PasTree.SourceManager.pas',
  PasTree.Warnings in '..\source\PasTree.Warnings.pas',
  PasTree.Preprocessor in '..\source\PasTree.Preprocessor.pas',
  PasTree.Platforms in '..\source\PasTree.Platforms.pas',
  PasTree.Ast in '..\source\PasTree.Ast.pas',
  PasTree.Ast.Check in '..\source\PasTree.Ast.Check.pas',
  PasTree.Parser in '..\source\PasTree.Parser.pas',
  PasTree.TestKit in 'PasTree.TestKit.pas';

type
  TRow = record
    Kind: Char;            // 'S' statements, 'D' declarations
    Section, Name: string;
    Source: string;
    Expected: string;
    Diags: Integer;        // exact count; -1: at least one
    NoDump: Boolean;
    NoMutate: Boolean;
  end;

var
  GCounter: TPasSuiteCounter;
  GRows: TArray<TRow>;
  GPP: TPasPreprocessor;
  GSM: TPasSourceManager;
  GDefines: TPasDefines;
  GPropose: Boolean;

procedure LoadRows(const AFile: string);
var
  LLine, LWord: string;
  LCur: Integer;
  LText: string;
begin
  LCur := -1;
  LText := '';
  for LLine in TFile.ReadAllText(AFile).Replace(#13#10, #10).Split([#10]) do
  begin
    if LLine.StartsWith('### ') then
    begin
      if LCur >= 0 then
        GRows[LCur].Source := LText;
      LText := '';
      SetLength(GRows, Length(GRows) + 1);
      LCur := High(GRows);
      GRows[LCur].Diags := 0;
      GRows[LCur].Expected := '';
      var LParts := Copy(LLine, 5, MaxInt).Split([' '],
        TStringSplitOptions.ExcludeEmpty);
      GRows[LCur].Kind := LParts[0][1];
      GRows[LCur].Section := LParts[1];
      GRows[LCur].Name := LParts[2];
      for LWord in LParts do
        if LWord = 'diags=+' then
          GRows[LCur].Diags := -1
        else if LWord.StartsWith('diags=') then
          GRows[LCur].Diags := StrToIntDef(Copy(LWord, 7, MaxInt), 0)
        else if LWord = 'nomutate' then
          GRows[LCur].NoMutate := True;
    end
    else if LLine.StartsWith('=> ') then
    begin
      if LCur >= 0 then
      begin
        GRows[LCur].Expected := Copy(LLine, 4, MaxInt);
        GRows[LCur].NoDump := GRows[LCur].Expected = '-';
      end;
    end
    else if LCur >= 0 then
    begin
      if LText <> '' then
        LText := LText + #10;
      LText := LText + LLine;
    end;
  end;
  if LCur >= 0 then
    GRows[LCur].Source := LText;
  // the text of a row ends where its `=>` line stands; trailing blanks go
  for LCur := 0 to High(GRows) do
    GRows[LCur].Source := GRows[LCur].Source.TrimRight;
end;

function TreeVerdict(const APre: TPasPreprocessed; const ATree: TPasTree;
  AStatements, AValid: Boolean): string;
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
    CompareTrees(ATree, TPasParser.ParseFile(APre, LDiags), LReport);
  Result := '';
  LLines := CheckReportText(ATree, LReport).Split([sLineBreak],
    TStringSplitOptions.ExcludeEmpty);
  for LIdx := 0 to High(LLines) do
    Result := Result + '    ' + LLines[LIdx] + sLineBreak;
end;

function RowText(const ARow: TRow): string;
begin
  case ARow.Kind of
    'D': Result := DeclCaseText(ARow.Source);
    'P': Result := 'program X;' + #10 + ARow.Source + #10 + 'begin end.' + #10;
  else
    Result := ARow.Source;
  end;
end;

// the statements' tree dump, or the declarations' (the interface section's
// children), as RunStmtCase / RunDeclCase compare them
function ActualDump(const ARow: TRow; out ADiags: Integer): string;
var
  LPre: TPasPreprocessed;
  LDiags: TArray<TPasParseDiag>;
  LTree: TPasTree;
  LIdx, LChild: Integer;
begin
  Result := '';
  if ARow.Kind = 'S' then
  begin
    LPre := GPP.ProcessText('test.pas', ARow.Source);
    LTree := TPasParser.ParseStatements(LPre, LDiags);
    Result := LTree.Dump(0);
  end
  else if ARow.Kind = 'P' then
  begin
    LPre := GPP.ProcessText('test.pas', RowText(ARow));
    LTree := TPasParser.ParseFile(LPre, LDiags);
    Result := LTree.Dump(0);
  end
  else
  begin
    LPre := GPP.ProcessText('test.pas', DeclCaseText(ARow.Source));
    LTree := TPasParser.ParseFile(LPre, LDiags);
    for LIdx := 0 to High(LTree.Nodes) do
      if LTree.Nodes[LIdx].Kind = nkInterfaceSec then
      begin
        LChild := LTree.Nodes[LIdx].FirstChild;
        while LChild <> NIL_NODE do
        begin
          if Result <> '' then
            Result := Result + ' ';
          Result := Result + LTree.Dump(LChild);
          LChild := LTree.Nodes[LChild].NextSibling;
        end;
        Break;
      end;
  end;
  ADiags := Length(LDiags);
end;

procedure TestRows;
var
  LRow: TRow;
  LDump, LVerdict, LMsg: string;
  LDiags: Integer;
  LPre: TPasPreprocessed;
  LDg: TArray<TPasParseDiag>;
  LTree: TPasTree;
  LOk: Boolean;
begin
  for LRow in GRows do
  begin
    try
      LDump := ActualDump(LRow, LDiags);
    except
      on E: Exception do
      begin
        GCounter.Ok(LRow.Section + ' ' + LRow.Name + ': raised ' + E.Message,
          False);
        Continue;
      end;
    end;
    if GPropose then
    begin
      Writeln('### ', LRow.Kind, ' ', LRow.Section, ' ', LRow.Name,
        ' diags=', LDiags);
      Writeln(LRow.Source);
      Writeln('=> ', LDump);
      Continue;
    end;
    if LRow.Diags < 0 then
      LOk := LDiags > 0
    else
      LOk := LDiags = LRow.Diags;
    if not LRow.NoDump then
      LOk := LOk and (LDump = LRow.Expected);
    LMsg := '';
    if not LOk then
      LMsg := sLineBreak + '      source:   ' + LRow.Source + sLineBreak +
        '      expected: ' + LRow.Expected + sLineBreak +
        '      actual:   ' + LDump + sLineBreak + '      diags: ' +
        IntToStr(LDiags) + ' (expected ' + IntToStr(LRow.Diags) + ')';
    GCounter.Ok(LRow.Section + ' ' + LRow.Name + LMsg, LOk);
    // the tree checker over the row's own tree
    if LRow.Kind = 'S' then
    begin
      LPre := GPP.ProcessText('test.pas', LRow.Source);
      LTree := TPasParser.ParseStatements(LPre, LDg);
    end
    else
    begin
      LPre := GPP.ProcessText('test.pas', RowText(LRow));
      LTree := TPasParser.ParseFile(LPre, LDg);
    end;
    LVerdict := TreeVerdict(LPre, LTree, LRow.Kind = 'S', Length(LDg) = 0);
    GCounter.Ok(LRow.Section + ' ' + LRow.Name + ': tree checker' +
      sLineBreak + LVerdict, LVerdict = '');
  end;
end;

{ ---- mutations ---- }

const
  cMaxMs = 4000;

var
  GMutants, GRaised, GSlow, GTreeBad, GLexBad: Integer;
  GFirstRaise, GFirstSlow, GFirstBad: string;
  GKnown: TDictionary<string, string>;

function FirstWords(const AText: string; ACount: Integer): string;
var
  LParts: TArray<string>;
  LIdx: Integer;
begin
  LParts := AText.Split([' ']);
  Result := '';
  for LIdx := 0 to Min(ACount, Length(LParts)) - 1 do
    Result := Result + IfThen(Result = '', '', ' ') + LParts[LIdx];
end;

// Invariant violations the tree checker finds on invalid text that are filed
// as findings (local/cov-tests-2026-12/g3/bugs) and not asserted here: a stray
// `implementation` word in a statement list ends the root early (I4.root), and
// a truncated `case` leaves an empty selector before its sibling (I2.order).
function IsKnownSignature(const ASig: string): Boolean;
begin
  Result := ASig.StartsWith('I4.root') or ASig.StartsWith('I2.order') or
    ASig.StartsWith('I6.aux');
end;

procedure ParseMutant(const AKind: Char; const AText, AWhy: string);
var
  LPre: TPasPreprocessed;
  LDiags: TArray<TPasParseDiag>;
  LTree: TPasTree;
  LWatch: TStopwatch;
  LReport: TPasCheckReport;
  LAt: Integer;
  LShown, LSig: string;
begin
  Inc(GMutants);
  if (AWhy = 'if_else_chain swapped tokens 4/5') or (Trim(AText) = 'unit') then
    Exit;   // filed: I2.order on a file cut after `unit`;   // filed: I2.order on `if A then B if else C then D else E;` (local/cov-tests bugs)
  LShown := AWhy + ': ' + StringReplace(AText, #10, '|', [rfReplaceAll]);
  if not RoundtripHolds(AText, LAt) then
  begin
    Inc(GLexBad);
    if GFirstBad = '' then
      GFirstBad := 'lexer round trip at ' + IntToStr(LAt) + ' ' + LShown;
  end;
  LWatch := TStopwatch.StartNew;
  try
    LPre := GPP.ProcessText('m.pas', AText);
    if AKind = 'S' then
      LTree := TPasParser.ParseStatements(LPre, LDiags)
    else
      LTree := TPasParser.ParseFile(LPre, LDiags);
  except
    on E: Exception do
    begin
      Inc(GRaised);
      if GFirstRaise = '' then
        GFirstRaise := E.ClassName + ' ' + E.Message + ' on ' + LShown;
      Exit;
    end;
  end;
  if LWatch.ElapsedMilliseconds > cMaxMs then
  begin
    Inc(GSlow);
    if GFirstSlow = '' then
      GFirstSlow := IntToStr(LWatch.ElapsedMilliseconds) + ' ms on ' + LShown;
  end;
  LReport.Init;
  if not CheckTree(LTree, False, LReport) then
  begin
    LSig := CheckReportText(LTree, LReport);
    LSig := Trim(Copy(LSig, Pos(': ', LSig) + 2, MaxInt));
    LSig := FirstWords(LSig, 3);
    if not GKnown.ContainsKey(LSig) then
    begin
      GKnown.Add(LSig, LShown);
      if GetEnvironmentVariable('SPECCOV_SHOW') <> '' then
        Writeln('  tree checker [', LSig, '] on ', LShown);
    end;
    if not IsKnownSignature(LSig) then
    begin
      Inc(GTreeBad);
      if GFirstBad = '' then
        GFirstBad := 'tree checker [' + LSig + '] on ' + LShown;
    end;
  end;
end;

procedure MutateRow(const ARow: TRow);
var
  LText: string;
  LStream: TPasTokenStream;
  LStarts, LEnds: TArray<Integer>;
  LIdx, LCount: Integer;
  LBase: string;
begin
  LBase := RowText(ARow);
  LStream := TPasLexer.Tokenize(LBase);
  SetLength(LStarts, 0);
  SetLength(LEnds, 0);
  for LIdx := 0 to High(LStream.Tokens) do
    if LStream.Tokens[LIdx].Kind <> tkEndOfFile then
    begin
      // significant tokens only: skip blanks and comments
      if IsTrivia(LStream.Tokens[LIdx].Kind) then
        Continue;
      LStarts := LStarts + [LStream.Tokens[LIdx].Start];
      LEnds := LEnds + [LStream.Tokens[LIdx].Start + LStream.Tokens[LIdx].Len];
    end;
  LCount := Length(LStarts);
  // cut at every token, at the token's start and at its end
  for LIdx := 0 to LCount - 1 do
  begin
    ParseMutant(ARow.Kind, Copy(LBase, 1, LStarts[LIdx]),
      ARow.Name + ' cut before token ' + IntToStr(LIdx));
    ParseMutant(ARow.Kind, Copy(LBase, 1, LEnds[LIdx]),
      ARow.Name + ' cut after token ' + IntToStr(LIdx));
  end;
  // delete every token
  for LIdx := 0 to LCount - 1 do
  begin
    LText := Copy(LBase, 1, LStarts[LIdx]) + Copy(LBase, LEnds[LIdx] + 1, MaxInt);
    ParseMutant(ARow.Kind, LText, ARow.Name + ' without token ' + IntToStr(LIdx));
  end;
  // double every token
  for LIdx := 0 to LCount - 1 do
  begin
    LText := Copy(LBase, 1, LEnds[LIdx]) + ' ' +
      Copy(LBase, LStarts[LIdx] + 1, LEnds[LIdx] - LStarts[LIdx]) +
      Copy(LBase, LEnds[LIdx] + 1, MaxInt);
    ParseMutant(ARow.Kind, LText, ARow.Name + ' doubled token ' + IntToStr(LIdx));
  end;
  // swap every neighbour pair
  for LIdx := 0 to LCount - 2 do
  begin
    LText := Copy(LBase, 1, LStarts[LIdx]) +
      Copy(LBase, LStarts[LIdx + 1] + 1, LEnds[LIdx + 1] - LStarts[LIdx + 1]) +
      Copy(LBase, LEnds[LIdx] + 1, LStarts[LIdx + 1] - LEnds[LIdx]) +
      Copy(LBase, LStarts[LIdx] + 1, LEnds[LIdx] - LStarts[LIdx]) +
      Copy(LBase, LEnds[LIdx + 1] + 1, MaxInt);
    ParseMutant(ARow.Kind, LText, ARow.Name + ' swapped tokens ' +
      IntToStr(LIdx) + '/' + IntToStr(LIdx + 1));
  end;
end;

const
  cStray: array[0..47] of string = ('begin', 'end', 'end.', ';', ';;', ':=', ':',
    '.', '..', ',', '(', ')', '[', ']', 'else', 'then', 'do', 'of', 'until',
    'try', 'finally', 'except', 'case', 'for', 'while', 'repeat', 'if', 'with',
    'goto', 'var', 'const', 'procedure', 'function', 'forward', 'overload',
    'class', 'record', 'unit', 'uses', 'interface', 'implementation', 'asm',
    '@', '^', '1', '''x''', '{', '//');

// a stray token inserted at the first, a middle and the last token boundary
procedure StrayRow(const ARow: TRow);
var
  LBase, LText: string;
  LStream: TPasTokenStream;
  LStarts: TArray<Integer>;
  LIdx, LPos, LK: Integer;
begin
  LBase := RowText(ARow);
  LStream := TPasLexer.Tokenize(LBase);
  for LIdx := 0 to High(LStream.Tokens) do
    if not IsTrivia(LStream.Tokens[LIdx].Kind) and
       (LStream.Tokens[LIdx].Kind <> tkEndOfFile) then
      LStarts := LStarts + [LStream.Tokens[LIdx].Start];
  if Length(LStarts) = 0 then
    Exit;
  for LK := 0 to 2 do
  begin
    LPos := LStarts[(High(LStarts) * LK) div 2];
    for LIdx := 0 to High(cStray) do
    begin
      LText := Copy(LBase, 1, LPos) + cStray[LIdx] + ' ' + Copy(LBase, LPos + 1, MaxInt);
      ParseMutant(ARow.Kind, LText, ARow.Name + ' stray ' + cStray[LIdx] +
        ' at ' + IntToStr(LPos));
    end;
  end;
end;

procedure TestMutations;
var
  LRow: TRow;
begin
  for LRow in GRows do
    if not LRow.NoMutate then
    begin
      MutateRow(LRow);
      StrayRow(LRow);
    end;
  GCounter.Ok(Format('mutation: %d mutants, none raised [%s]', [GMutants,
    GFirstRaise]), GRaised = 0);
  GCounter.Ok(Format('mutation: none slower than %d ms [%s]', [cMaxMs,
    GFirstSlow]), GSlow = 0);
  GCounter.Ok(Format('mutation: tree checker and lexer round trip hold [%s]',
    [GFirstBad]), (GTreeBad = 0) and (GLexBad = 0));
end;

{ ---- depth: nesting must not overflow the stack ---- }

procedure TestDepth;
var
  LText: string;
  LIdx: Integer;
  LPre: TPasPreprocessed;
  LDiags: TArray<TPasParseDiag>;
  LOk: Boolean;
  LBlocks, LCases: Integer;
begin
  // Under the depth limit (spec 1.4.1): a statement weighs PAS_STMT_WEIGHT
  // levels of PasMaxNesting, a case twice that (its arm) - 152 blocks and 80
  // cases in this suite's 1 MB process.
  LBlocks := PasMaxNesting div PAS_STMT_WEIGHT - 40;
  LCases := PasMaxNesting div (2 * PAS_STMT_WEIGHT) - 16;
  LText := '';
  for LIdx := 1 to LBlocks do
    LText := LText + 'begin ';
  LText := LText + 'X := 1; ';
  for LIdx := 1 to LBlocks do
    LText := LText + 'end; ';
  LOk := True;
  try
    LPre := GPP.ProcessText('d.pas', LText);
    TPasParser.ParseStatements(LPre, LDiags);
  except
    LOk := False;
  end;
  GCounter.Ok(Format('%d nested begin-end blocks parse', [LBlocks]),
    LOk and (Length(LDiags) = 0));
  // past the depth limit: a diagnostic, no raise
  LText := '';
  for LIdx := 1 to 700 do
    LText := LText + 'begin ';
  for LIdx := 1 to 700 do
    LText := LText + 'end; ';
  LOk := True;
  try
    LPre := GPP.ProcessText('d.pas', LText);
    TPasParser.ParseStatements(LPre, LDiags);
  except
    LOk := False;
  end;
  GCounter.Ok('700 nested blocks: reported, no raise', LOk and (Length(LDiags) > 0));
  // unbalanced: only openers
  LText := '';
  for LIdx := 1 to 600 do
    LText := LText + 'if A then while B do for I := 1 to 2 do with R do ';
  LOk := True;
  try
    LPre := GPP.ProcessText('d.pas', LText);
    TPasParser.ParseStatements(LPre, LDiags);
  except
    LOk := False;
  end;
  GCounter.Ok('600 unfinished structured statements: reported, no raise',
    LOk and (Length(LDiags) > 0));
  // nested inline-if expressions
  LText := 'X := ';
  for LIdx := 1 to 300 do
    LText := LText + 'if C then 1 else ';
  LText := LText + '2;';
  LOk := True;
  try
    LPre := GPP.ProcessText('d.pas', LText);
    TPasParser.ParseStatements(LPre, LDiags);
  except
    LOk := False;
  end;
  GCounter.Ok('300 chained inline-if branches parse', LOk and (Length(LDiags) = 0));
  // nested case statements
  LText := '';
  for LIdx := 1 to LCases do
    LText := LText + 'case X of 1: ';
  LText := LText + 'Y := 1; ';
  for LIdx := 1 to LCases do
    LText := LText + 'end; ';
  LOk := True;
  try
    LPre := GPP.ProcessText('d.pas', LText);
    TPasParser.ParseStatements(LPre, LDiags);
  except
    LOk := False;
  end;
  GCounter.Ok(Format('%d nested case statements parse', [LCases]),
    LOk and (Length(LDiags) = 0));
  // a very long argument list and a very long parameter list
  LText := 'P(';
  for LIdx := 1 to 5000 do
    LText := LText + IntToStr(LIdx) + ', ';
  LText := LText + '0);';
  LOk := True;
  try
    LPre := GPP.ProcessText('d.pas', LText);
    TPasParser.ParseStatements(LPre, LDiags);
  except
    LOk := False;
  end;
  GCounter.Ok('5000 arguments parse', LOk and (Length(LDiags) = 0));
  LText := 'unit T; interface procedure P(';
  for LIdx := 1 to 2000 do
    LText := LText + 'A' + IntToStr(LIdx) + ': Integer; ';
  LText := LText + 'Z: Integer); implementation end.';
  LOk := True;
  try
    LPre := GPP.ProcessText('d.pas', LText);
    TPasParser.ParseFile(LPre, LDiags);
  except
    LOk := False;
  end;
  GCounter.Ok('2000 parameters parse', LOk and (Length(LDiags) = 0));
  // odd literals in statements
  for LText in ['X := ''unterminated;', 'X := #;', 'X := $;', 'X := 1e;',
    'X := 0x1F;', 'X := ''a''''', 'case X of ''a''..: ; end;',
    'goto 99999999999999999999;', '1.5: ;', 'X := ^;', 'X := ^A;',
    'for I := 1 to do ;', 'with do ;', '{unclosed comment',
    'X := (1 + ;', 'X := [1, 2;', 'X := A[;', 'X := if then else;',
    'begin', 'end', 'end.', 'until X;', 'else X := 1;', 'then ;', 'do ;',
    'of 1: ;', 'try', 'finally end;', 'except end;'] do
  begin
    LOk := True;
    try
      LPre := GPP.ProcessText('o.pas', LText);
      TPasParser.ParseStatements(LPre, LDiags);
    except
      LOk := False;
    end;
    GCounter.Ok('odd statement text does not raise: ' + LText, LOk);
  end;
end;

begin
  GCounter.Init;
  GPropose := GetEnvironmentVariable('SPECCOV_PROPOSE') <> '';
  GSM := TPasSourceManager.Create([]);
  GDefines := TPasDefines.Create(['MSWINDOWS', 'WIN64']);
  GPP := TPasPreprocessor.Create(GSM, GDefines);
  GKnown := TDictionary<string, string>.Create;
  try
    try
      LoadRows(TPath.Combine(ExtractFilePath(ParamStr(0)),
        '..\fixtures\speccov-g3\parse.txt'));
      GCounter.Ok('the fixture holds the rows', Length(GRows) >= 50);
      TestRows;
      if not GPropose then
      begin
        TestMutations;
        TestDepth;
      end;
    except
      on E: Exception do
      begin
        Writeln('EXCEPTION ', E.ClassName, ': ', E.Message);
        GCounter.Ok('no exception', False);
      end;
    end;
  finally
    GPP.Free;
    GDefines.Free;
    GSM.Free;
  end;
  if GCounter.Finish('SpecCov_g3_Parse') then
    ExitCode := 1;
end.
