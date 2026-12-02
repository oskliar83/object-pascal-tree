program SpecCov_g2_Parser;

{
  Spec chapters 02-04, group g2 of the coverage audit: parser golden rows for
  the constructs of fundamental types (enumerations, subranges, sets, aliases,
  hint directives), variables and constants (initialized, absolute,
  threadvar, inline, typed constants, resourcestring) and expressions
  (precedence, every operator, casts, is / as / is not, NameOf, formatted
  Write arguments, named arguments, if-expressions).

  The rows are DATA: fixtures\speccov-g2\parserrows.txt. A row is
    S|<section>|<name>|<statements>     parsed by ParseStatements
    D|<section>|<name>|<declarations>   parsed in a unit's interface section
  followed by one of
    = <dump>        the exact tree dump; the parse must report no diagnostic
    ! <why>         dcc 37.0 rejects the text: at least one diagnostic, and
                    no dump is compared (dcc's error count is not PasTree's)
  Every accepted row was compiled by dcc64 37.0 first (in a prelude declaring
  the names it uses) and its dump read against the spec's AST hints before it
  was written down; a rejected row is one dcc refuses with a syntax error.
  Every row's tree also goes through the tree checker (I1-I4, I6; I5, I8 for a
  clean parse; I7 a second parse equal).

  SPECCOV_DUMP=<file> in the environment writes the rows with the dumps
  PasTree gives them (the starting point for a review), and runs nothing.
}

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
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
  PasTree.TestKit in 'PasTree.TestKit.pas';

type
  TRow = record
    Kind: Char;
    Section, Name, Source, Dump: string;
    Reject: Boolean;
  end;

var
  GPP: TPasPreprocessor;
  GSM: TPasSourceManager;
  GCounter: TPasSuiteCounter;
  GRows: TList<TRow>;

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
  begin
    CompareTrees(ATree, TPasParser.ParseFile(APre, LDiags), LReport);
    CheckInterfacePrefix(TPasParser.ParseFile(APre, LDiags, True), ATree,
      LReport);
  end;
  Result := '';
  LLines := CheckReportText(ATree, LReport).Split([sLineBreak],
    TStringSplitOptions.ExcludeEmpty);
  for LIdx := 0 to High(LLines) do
    Result := Result + '    ' + LLines[LIdx] + sLineBreak;
end;

procedure LoadRows(const AFile: string);
var
  LLine: string;
  LRow: TRow;
  LParts: TArray<string>;
  LOpen: Boolean;
begin
  LOpen := False;
  for LLine in TFile.ReadAllText(AFile).Replace(#13#10, #10).Split([#10]) do
  begin
    if (LLine = '') or (LLine[1] = ';') then
      Continue;
    if CharInSet(LLine[1], ['S', 'D']) and (Length(LLine) > 1) and (LLine[2] = '|') then
    begin
      if LOpen then
        GRows.Add(LRow);
      LParts := LLine.Split(['|'], 4);
      LRow.Kind := LParts[0][1];
      LRow.Section := LParts[1];
      LRow.Name := LParts[2];
      LRow.Source := LParts[3];
      LRow.Dump := '';
      LRow.Reject := False;
      LOpen := True;
    end
    else if LLine.StartsWith('= ') then
      LRow.Dump := Copy(LLine, 3, MaxInt)
    else if LLine.StartsWith('! ') then
      LRow.Reject := True;
  end;
  if LOpen then
    GRows.Add(LRow);
end;

function ToCase(const ARow: TRow): TPasCaseRow;
begin
  Result.Section := ARow.Section;
  Result.Name := ARow.Name;
  Result.Source := ARow.Source;
  Result.Expected := ARow.Dump;
  Result.ExpectDiags := 0;
end;

// A rejected row: parsed, at least one diagnostic, the tree passes the checker
// and a second parse is the same tree.
function RunRejected(const ARow: TRow): TPasCheckResult;
var
  LPre: TPasPreprocessed;
  LDiags: TArray<TPasParseDiag>;
  LTree: TPasTree;
  LText, LMsg: string;
begin
  Result.Passed := False;
  Result.Message := '';
  try
    if ARow.Kind = 'S' then
    begin
      LPre := GPP.ProcessText('row.pas', ARow.Source);
      LTree := TPasParser.ParseStatements(LPre, LDiags);
    end
    else
    begin
      LText := DeclCaseText(ARow.Source);
      LPre := GPP.ProcessText('row.pas', LText);
      LTree := TPasParser.ParseFile(LPre, LDiags);
    end;
    LMsg := TreeVerdict(LPre, LTree, ARow.Kind = 'S', Length(LDiags) = 0);
    Result.Passed := (Length(LDiags) > 0) and (LMsg = '');
    if not Result.Passed then
      Result.Message := Format('  %d diagnostic(s) for a text dcc rejects%s%s',
        [Length(LDiags), sLineBreak, LMsg]);
  except
    on E: Exception do
      Result.Message := '  raised ' + E.ClassName + ': ' + E.Message;
  end;
end;

procedure Dump(const AOut: string);
var
  LRow: TRow;
  LB: TStringBuilder;
  LPre: TPasPreprocessed;
  LDiags: TArray<TPasParseDiag>;
  LTree: TPasTree;
  LText, LDump: string;
  LCur, LIdx: Integer;
begin
  LB := TStringBuilder.Create;
  try
    for LRow in GRows do
    begin
      LB.Append(LRow.Kind).Append('|').Append(LRow.Section).Append('|')
        .Append(LRow.Name).Append('|').Append(LRow.Source).Append(#10);
      try
        if LRow.Kind = 'S' then
        begin
          LPre := GPP.ProcessText('row.pas', LRow.Source);
          LTree := TPasParser.ParseStatements(LPre, LDiags);
          LDump := LTree.Dump(0);
        end
        else
        begin
          LText := DeclCaseText(LRow.Source);
          LPre := GPP.ProcessText('row.pas', LText);
          LTree := TPasParser.ParseFile(LPre, LDiags);
          LDump := '';
          for LIdx := 0 to High(LTree.Nodes) do
            if LTree.Nodes[LIdx].Kind = nkInterfaceSec then
            begin
              LCur := LTree.Nodes[LIdx].FirstChild;
              while LCur <> NIL_NODE do
              begin
                if LDump <> '' then
                  LDump := LDump + ' ';
                LDump := LDump + LTree.Dump(LCur);
                LCur := LTree.Nodes[LCur].NextSibling;
              end;
              Break;
            end;
        end;
        if Length(LDiags) = 0 then
          LB.Append('= ').Append(LDump).Append(#10)
        else
          LB.Append('! ').Append(IntToStr(Length(LDiags))).Append(' diag; ')
            .Append(LDiags[0].Msg).Append(#10);
      except
        on E: Exception do
          LB.Append('! raised ').Append(E.ClassName).Append(#10);
      end;
    end;
    TFile.WriteAllText(AOut, LB.ToString);
  finally
    LB.Free;
  end;
end;

procedure RunAll;
var
  LRow: TRow;
  LRes: TPasCheckResult;
  LCase: TPasCaseRow;
begin
  for LRow in GRows do
  begin
    if LRow.Reject then
      LRes := RunRejected(LRow)
    else
    begin
      LCase := ToCase(LRow);
      if LRow.Kind = 'S' then
        LRes := RunStmtCase(GPP, LCase, TreeVerdict)
      else
        LRes := RunDeclCase(GPP, LCase, TreeVerdict);
    end;
    GCounter.Ok(Format('%s %s: %s', [LRow.Section, LRow.Name, LRow.Source]),
      LRes.Passed,
      procedure
      begin
        Writeln(LRes.Message);
      end);
  end;
end;

begin
  GCounter.Init;
  GSM := TPasSourceManager.Create([]);
  GPP := TPasPreprocessor.Create(GSM, TPasDefines.Create(['MSWINDOWS', 'WIN64']));
  GRows := TList<TRow>.Create;
  try
    try
      LoadRows(TPath.Combine(ExtractFilePath(ParamStr(0)),
        '..\fixtures\speccov-g2\parserrows.txt'));
      GCounter.Ok('the fixture holds the rows', GRows.Count >= 100);
      if GetEnvironmentVariable('SPECCOV_DUMP') <> '' then
        Dump(GetEnvironmentVariable('SPECCOV_DUMP'))
      else
        RunAll;
    except
      on E: Exception do
      begin
        Writeln('EXCEPTION ', E.ClassName, ': ', E.Message);
        GCounter.Ok('no exception', False);
      end;
    end;
  finally
    GRows.Free;
    GPP.Free;
    GSM.Free;
  end;
  if GCounter.Finish('SpecCov_g2_Parser') then
    ExitCode := 1;
end.
