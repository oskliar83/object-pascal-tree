program SpecCov_g7_Parser;

{
  Spec coverage, group g7 - parser layer for chapters 18 (exceptions), 19 (RTTI and
  attributes) and 20 (memory management): golden rows for the shapes the chapters'
  grammar and *AST:* hints name, a table of sources dcc rejects at parse level, and a
  mutation run (truncate / delete / duplicate / swap / insert a stray token at every
  token of a corpus of valid snippets) that must neither raise, nor hang, nor build a
  tree the checker refuses, nor break the lexer's round trip.

  The oracle is the spec text and dcc 37.0: every golden snippet compiles in dcc (the
  statement rows inside a procedure body, the declaration rows in an interface
  section) and its dump is the shape the spec's AST line describes; every "must fail"
  snippet is a syntax error in dcc (E2029 / E2066 / E2153 / E2125). The rows were
  generated from a reviewed list.

  A hang ends the run through the watchdog (SpecCovKit). The tree checker's
  findings of the classes the parser's recovery is known to break (I2.order,
  I4.root, I5.own, I6.aux) are counted against the exemptions in
  fixtures\speccov-g7\exempt-parser.txt, and each exemption must still be met;
  a finding of any other class fails.
}

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.StrUtils,
  System.Classes,
  System.IOUtils,
  System.Math,
  System.Diagnostics,
  System.RegularExpressions,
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
  PasTree.Ast.Json in '..\source\PasTree.Ast.Json.pas',
  PasTree.Ast.Check in '..\source\PasTree.Ast.Check.pas',
  PasTree.Parser in '..\source\PasTree.Parser.pas',
  PasTree.Printer in '..\source\PasTree.Printer.pas',
  PasTree.Sema.Diagnostics in '..\source\PasTree.Sema.Diagnostics.pas',
  PasTree.Sema.Model in '..\source\PasTree.Sema.Model.pas',
  PasTree.Sema.Builtins in '..\source\PasTree.Sema.Builtins.pas',
  PasTree.Sema.Resolver in '..\source\PasTree.Sema.Resolver.pas',
  PasTree.TestKit in 'PasTree.TestKit.pas',
  SpecCovKit in 'SpecCovKit.pas';

var
  GVerdictPP: TPasPreprocessor;
  GSM: TPasSourceManager;
  GDefines: TPasDefines;
  GPP: TPasPreprocessor;
  GPassed, GFailed: Integer;

// T3 and T3r (PasTree.Printer) over a clean row: the structural print matches
// the row's tokens (a filed loss read in place) and parses back in both
// layouts to the same tree. '' when both hold.
function PrintVerdict(const ATree: TPasTree; AStatements: Boolean): string;
var
  LT3: TPasT3Result;
  LPrinted: TPasPrinted;
  LIdx: Integer;
  LMsg: string;
begin
  Result := '';
  LPrinted := PrintTree(ATree);
  if not CompareT3(ATree, LPrinted, LT3) then
    for LIdx := 0 to High(LT3.Sites) do
      if LT3.Sites[LIdx].Finding = '' then
        Result := Result + '    ' +
          VisSiteText(ATree.Source, LT3.Sites[LIdx].Vis) + ': T3: ' +
          LT3.Sites[LIdx].Msg + sLineBreak;
  if not CheckT3r(ATree, LPrinted,
    function(const AText: string; out ABack: TPasTree; out ADiags,
      ADiagVis: Integer; out AFirstDiag: string): Boolean
    var
      LPre: TPasPreprocessed;
      LDiags: TArray<TPasParseDiag>;
    begin
      LPre := GVerdictPP.ProcessText('print.pas', AText);
      if AStatements then
        ABack := TPasParser.ParseStatements(LPre, LDiags)
      else
        ABack := TPasParser.ParseFile(LPre, LDiags);
      ADiags := Length(LDiags);
      ADiagVis := -1;
      AFirstDiag := '';
      if ADiags > 0 then
      begin
        ADiagVis := LDiags[0].VisIndex;
        AFirstDiag := LDiags[0].Msg;
      end;
      Result := True;
    end, LMsg) then
    Result := Result + '    T3r: ' + LMsg + sLineBreak;
end;

function TreeVerdict(const APre: TPasPreprocessed; const ATree: TPasTree;
  AStatements, AValid: Boolean): string;
begin
  Result := SpecTreeVerdict(APre, ATree, AStatements, AValid);
  if AValid then
    Result := Result + PrintVerdict(ATree, AStatements);
end;

const
  GOLD_STMT: array[0..56] of TPasCaseRow = (
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do begin B; C; end; end';
     Source: 'try A; except on E: EFoo do begin B; C; end; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' Block(ExprStmt(Ident''B'') ExprStmt(Ident''C''))))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do ; end;';
     Source: 'try A; except on E: EFoo do ; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' EmptyStmt))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do B; on E: EBar do C; ';
     Source: 'try A; except on E: EFoo do B; on E: EBar do C; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' ExprStmt(Ident''B'')) ExceptOn(Ident''E'' Ident''EBar'' ExprStmt(' +
      'Ident''C'')))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do if X then Y; else Z;';
     Source: 'try A; except on E: EFoo do if X then Y; else Z; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' IfStmt(Ident''X'' ExprStmt(Ident''Y''))) Block(ExprStmt(Ident''Z' +
      ''')))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do if X then Y else Z; ';
     Source: 'try A; except on E: EFoo do if X then Y else Z; else W; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' IfStmt(Ident''X'' ExprStmt(Ident''Y'') ExprStmt(Ident''Z''))) Blo' +
      'ck(ExprStmt(Ident''W'')))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do G := 1 else G := 2; ';
     Source: 'try A; except on E: EFoo do G := 1 else G := 2; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' Assign(Ident''G'' IntLit''1'')) Block(Assign(Ident''G'' IntLit''2''' +
      ')))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do B; end;';
     Source: 'try A; except on E: EFoo do B; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' ExprStmt(Ident''B'')))))'; ExpectDiags: 0),
    (Section: '18.1.1'; Name: 'try A; except else B; C; end;';
     Source: 'try A; except else B; C; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(Block(ExprStmt(Iden' +
      't''B'') ExprStmt(Ident''C'')))))'; ExpectDiags: 0),
    (Section: '18.1.1'; Name: 'try A; B; except C; D; end;';
     Source: 'try A; B; except C; D; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'') ExprStmt(Ident''B'')) ExceptPart(' +
      'Block(ExprStmt(Ident''C'') ExprStmt(Ident''D'')))))'; ExpectDiags: 0),
    (Section: '18.2.1'; Name: 'try A; finally B; C; end;';
     Source: 'try A; finally B; C; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) FinallyPart(Block(ExprStmt(Ide' +
      'nt''B'') ExprStmt(Ident''C'')))))'; ExpectDiags: 0),
    (Section: '18.2.1'; Name: 'try A; finally end;';
     Source: 'try A; finally end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) FinallyPart(Block)))'; ExpectDiags: 0),
    (Section: '18.2.1'; Name: 'try finally B; end;';
     Source: 'try finally B; end;';
     Expected: 'Block(TryStmt(Block FinallyPart(Block(ExprStmt(Ident''B'')))))'; ExpectDiags: 0),
    (Section: '18.1.1'; Name: 'try try A; except B; end; finally C; end;';
     Source: 'try try A; except B; end; finally C; end;';
     Expected: 'Block(TryStmt(Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(Block' +
      '(ExprStmt(Ident''B''))))) FinallyPart(Block(ExprStmt(Ident''C'')))))'; ExpectDiags: 0),
    (Section: '18.1.1'; Name: 'try A; except try B; finally C; end; end;';
     Source: 'try A; except try B; finally C; end; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(Block(TryStmt(Block' +
      '(ExprStmt(Ident''B'')) FinallyPart(Block(ExprStmt(Ident''C''))))))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do try B; finally C; en';
     Source: 'try A; except on E: EFoo do try B; finally C; end; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' TryStmt(Block(ExprStmt(Ident''B'')) FinallyPart(Block(ExprStm' +
      't(Ident''C''))))))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do try B; except raise;';
     Source: 'try A; except on E: EFoo do try B; except raise; end; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' TryStmt(Block(ExprStmt(Ident''B'')) ExceptPart(Block(RaiseStm' +
      't)))))))'; ExpectDiags: 0),
    (Section: '18.2.1'; Name: 'try A; finally if X then Exit; end;';
     Source: 'try A; finally if X then Exit; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) FinallyPart(Block(IfStmt(Ident' +
      '''X'' ExprStmt(Ident''Exit''))))))'; ExpectDiags: 0),
    (Section: '18.2.1'; Name: 'try A; finally for I := 0 to 1 do Break; end;';
     Source: 'try A; finally for I := 0 to 1 do Break; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) FinallyPart(Block(ForStmt(Iden' +
      't''I'' IntLit''0'' IntLit''1'' ExprStmt(Ident''Break''))))))'; ExpectDiags: 0),
    (Section: '18.1.1'; Name: 'for I := 0 to 1 do try A; except Continue; end;';
     Source: 'for I := 0 to 1 do try A; except Continue; end;';
     Expected: 'Block(ForStmt(Ident''I'' IntLit''0'' IntLit''1'' TryStmt(Block(ExprStmt(Iden' +
      't''A'')) ExceptPart(Block(ExprStmt(Ident''Continue''))))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: Exception do Exit; end;';
     Source: 'try A; except on E: Exception do Exit; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''Exception'' ExprStmt(Ident''Exit'')))))'; ExpectDiags: 0),
    (Section: '18.3.1'; Name: 'raise;';
     Source: 'raise;';
     Expected: 'Block(RaiseStmt)'; ExpectDiags: 0),
    (Section: '18.3.1'; Name: 'raise EFoo.Create(''x'');';
     Source: 'raise EFoo.Create(''x'');';
     Expected: 'Block(RaiseStmt(Call(Member(Ident''EFoo'' Ident''Create'') StrLit''''x'''')))'; ExpectDiags: 0),
    (Section: '18.3.1'; Name: 'raise EFoo.CreateFmt(''%d'', [1]);';
     Source: 'raise EFoo.CreateFmt(''%d'', [1]);';
     Expected: 'Block(RaiseStmt(Call(Member(Ident''EFoo'' Ident''CreateFmt'') StrLit''''%d''''' +
      ' SetCtor(IntLit''1''))))'; ExpectDiags: 0),
    (Section: '18.3.1'; Name: 'raise E;';
     Source: 'raise E;';
     Expected: 'Block(RaiseStmt(Ident''E''))'; ExpectDiags: 0),
    (Section: '18.3.1'; Name: 'raise E at Addr;';
     Source: 'raise E at Addr;';
     Expected: 'Block(RaiseStmt(Ident''E'' Ident''Addr''))'; ExpectDiags: 0),
    (Section: '18.3.1'; Name: 'raise E at @P;';
     Source: 'raise E at @P;';
     Expected: 'Block(RaiseStmt(Ident''E'' UnaryOp''@''(Ident''P'')))'; ExpectDiags: 0),
    (Section: '18.3.1'; Name: 'raise E at ReturnAddress;';
     Source: 'raise E at ReturnAddress;';
     Expected: 'Block(RaiseStmt(Ident''E'' Ident''ReturnAddress''))'; ExpectDiags: 0),
    (Section: '18.3.1'; Name: 'raise Exception.Create(''x'') at nil;';
     Source: 'raise Exception.Create(''x'') at nil;';
     Expected: 'Block(RaiseStmt(Call(Member(Ident''Exception'' Ident''Create'') StrLit''''x''' +
      ''') NilLit))'; ExpectDiags: 0),
    (Section: '18.3.1'; Name: 'raise (E);';
     Source: 'raise (E);';
     Expected: 'Block(RaiseStmt(Paren(Ident''E'')))'; ExpectDiags: 0),
    (Section: '18.3.1'; Name: 'raise TObject.Create;';
     Source: 'raise TObject.Create;';
     Expected: 'Block(RaiseStmt(Member(Ident''TObject'' Ident''Create'')))'; ExpectDiags: 0),
    (Section: '18.3.1'; Name: 'try A; except raise; end;';
     Source: 'try A; except raise; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(Block(RaiseStmt))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do raise; else raise; e';
     Source: 'try A; except on E: EFoo do raise; else raise; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' RaiseStmt) Block(RaiseStmt))))'; ExpectDiags: 0),
    (Section: '18.3.1'; Name: 'if X then raise else Y;';
     Source: 'if X then raise else Y;';
     Expected: 'Block(IfStmt(Ident''X'' RaiseStmt ExprStmt(Ident''Y'')))'; ExpectDiags: 0),
    (Section: '18.3.1'; Name: 'if X then raise EFoo.Create(''a'') else raise EBar';
     Source: 'if X then raise EFoo.Create(''a'') else raise EBar.Create(''b'');';
     Expected: 'Block(IfStmt(Ident''X'' RaiseStmt(Call(Member(Ident''EFoo'' Ident''Create'')' +
      ' StrLit''''a'''')) RaiseStmt(Call(Member(Ident''EBar'' Ident''Create'') StrLit' +
      '''''b''''))))'; ExpectDiags: 0),
    (Section: '18.3.1'; Name: 'case N of 1: raise; 2: raise EFoo.Create(''a''); e';
     Source: 'case N of 1: raise; 2: raise EFoo.Create(''a''); end;';
     Expected: 'Block(CaseStmt(Ident''N'' CaseSel(CaseLabels(IntLit''1'') RaiseStmt) CaseS' +
      'el(CaseLabels(IntLit''2'') RaiseStmt(Call(Member(Ident''EFoo'' Ident''Creat' +
      'e'') StrLit''''a'''')))))'; ExpectDiags: 0),
    (Section: '18.1.1'; Name: 'while True do try A; except Break; end;';
     Source: 'while True do try A; except Break; end;';
     Expected: 'Block(WhileStmt(Ident''True'' TryStmt(Block(ExprStmt(Ident''A'')) ExceptPa' +
      'rt(Block(ExprStmt(Ident''Break''))))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo.TInner do B; end;';
     Source: 'try A; except on E: EFoo.TInner do B; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' M' +
      'ember(Ident''EFoo'' Ident''TInner'') ExprStmt(Ident''B'')))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: Unit1.EFoo do B; end;';
     Source: 'try A; except on E: Unit1.EFoo do B; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' M' +
      'ember(Ident''Unit1'' Ident''EFoo'') ExprStmt(Ident''B'')))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on EFoo do B; end;';
     Source: 'try A; except on EFoo do B; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''EFoo' +
      ''' ExprStmt(Ident''B'')))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do B; on F: EBar do C; ';
     Source: 'try A; except on E: EFoo do B; on F: EBar do C; on G: EBaz do D; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' ExprStmt(Ident''B'')) ExceptOn(Ident''F'' Ident''EBar'' ExprStmt(' +
      'Ident''C'')) ExceptOn(Ident''G'' Ident''EBaz'' ExprStmt(Ident''D'')))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EGen<Integer> do B; end;';
     Source: 'try A; except on E: EGen<Integer> do B; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' T' +
      'ypeArgs(Ident''EGen'' Ident''Integer'') ExprStmt(Ident''B'')))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EGen<Integer, string> do B; ';
     Source: 'try A; except on E: EGen<Integer, string> do B; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' T' +
      'ypeArgs(Ident''EGen'' Ident''Integer'' Ident''string'') ExprStmt(Ident''B'')))' +
      '))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: TGen<Integer>.EInner do B; e';
     Source: 'try A; except on E: TGen<Integer>.EInner do B; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' M' +
      'ember(TypeArgs(Ident''TGen'' Ident''Integer'') Ident''EInner'') ExprStmt(Ide' +
      'nt''B'')))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do E := nil; end;';
     Source: 'try A; except on E: EFoo do E := nil; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' Assign(Ident''E'' NilLit)))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do Log(E.Message); end;';
     Source: 'try A; except on E: EFoo do Log(E.Message); end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' ExprStmt(Call(Ident''Log'' Member(Ident''E'' Ident''Message''))))' +
      ')))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do raise EWrapped.Creat';
     Source: 'try A; except on E: EFoo do raise EWrapped.Create(E.Message); end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' RaiseStmt(Call(Member(Ident''EWrapped'' Ident''Create'') Member' +
      '(Ident''E'' Ident''Message'')))))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do Exception.RaiseOuter';
     Source: 'try A; except on E: EFoo do Exception.RaiseOuterException(EWrapped.Cre' +
      'ate(''x'')); end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' ExprStmt(Call(Member(Ident''Exception'' Ident''RaiseOuterExcep' +
      'tion'') Call(Member(Ident''EWrapped'' Ident''Create'') StrLit''''x'''')))))))'; ExpectDiags: 0),
    (Section: '18.1.1'; Name: 'try A; except end; B;';
     Source: 'try A; except end; B;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(Block)) ExprStmt(Id' +
      'ent''B''))'; ExpectDiags: 0),
    (Section: '18.1.1'; Name: 'try A; except B; end; C;';
     Source: 'try A; except B; end; C;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(Block(ExprStmt(Iden' +
      't''B'')))) ExprStmt(Ident''C''))'; ExpectDiags: 0),
    (Section: '18.2.1'; Name: 'try A; finally B; end; C;';
     Source: 'try A; finally B; end; C;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) FinallyPart(Block(ExprStmt(Ide' +
      'nt''B'')))) ExprStmt(Ident''C''))'; ExpectDiags: 0),
    (Section: '18.1.1'; Name: 'begin try A; except B; end; end;';
     Source: 'begin try A; except B; end; end;';
     Expected: 'Block(Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(Block(ExprStm' +
      't(Ident''B''))))))'; ExpectDiags: 0),
    (Section: '18.2.1'; Name: 'repeat try A; finally B; end; until X;';
     Source: 'repeat try A; finally B; end; until X;';
     Expected: 'Block(RepeatStmt(Block(TryStmt(Block(ExprStmt(Ident''A'')) FinallyPart(B' +
      'lock(ExprStmt(Ident''B''))))) Ident''X''))'; ExpectDiags: 0),
    (Section: '18.2.1'; Name: 'with O do try A; finally B; end;';
     Source: 'with O do try A; finally B; end;';
     Expected: 'Block(WithStmt(Ident''O'' TryStmt(Block(ExprStmt(Ident''A'')) FinallyPart(' +
      'Block(ExprStmt(Ident''B''))))))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do B; else end;';
     Source: 'try A; except on E: EFoo do B; else end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' ExprStmt(Ident''B'')) Block)))'; ExpectDiags: 0),
    (Section: '18.1.2'; Name: 'try A; except on E: EFoo do else C; end;';
     Source: 'try A; except on E: EFoo do else C; end;';
     Expected: 'Block(TryStmt(Block(ExprStmt(Ident''A'')) ExceptPart(ExceptOn(Ident''E'' I' +
      'dent''EFoo'' EmptyStmt) Block(ExprStmt(Ident''C'')))))'; ExpectDiags: 0),
    (Section: '18.3.1'; Name: 'raise at;';
     Source: 'raise at;';
     Expected: 'Block(RaiseStmt(Ident''at''))'; ExpectDiags: 0),
    (Section: '18.3.1'; Name: 'raise;;';
     Source: 'raise;;';
     Expected: 'Block(RaiseStmt)'; ExpectDiags: 0));

  GOLD_DECL: array[0..65] of TPasCaseRow = (
    (Section: '19.3.2'; Name: 'type [A] T = class end;';
     Source: 'type [A] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Ident''A'')) Ident''T'' ClassType))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type [A] [B] T = class end;';
     Source: 'type [A] [B] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Ident''A'') Attribute(Ident''B'')) Id' +
      'ent''T'' ClassType))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type [A, B] T = class end;';
     Source: 'type [A, B] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Ident''A'') Attribute(Ident''B'')) Id' +
      'ent''T'' ClassType))'; ExpectDiags: 0),
    (Section: '19.3.5'; Name: 'type [A(1, ''x'')] T = class end;';
     Source: 'type [A(1, ''x'')] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Ident''A'' IntLit''1'' StrLit''''x'''')) ' +
      'Ident''T'' ClassType))'; ExpectDiags: 0),
    (Section: '19.3.5'; Name: 'type [A.B(1)] T = class end;';
     Source: 'type [A.B(1)] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Member(Ident''A'' Ident''B'') IntLit''' +
      '1'')) Ident''T'' ClassType))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type T = class [A] FX: Integer; end;';
     Source: 'type T = class [A] FX: Integer; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(AttrGroup(Attribute(Ident''A'')) Var' +
      'Decl(Ident''FX''#name Ident''Integer''))))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type T = class [A] procedure M; end;';
     Source: 'type T = class [A] procedure M; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(AttrGroup(Attribute(Ident''A'')) Rou' +
      'tine''procedure''(Ident''M''#name))))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type T = class [A] property P: Integer read FX; ';
     Source: 'type T = class [A] property P: Integer read FX; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(AttrGroup(Attribute(Ident''A'')) Pro' +
      'pertyDecl(Ident''P'' Ident''Integer'' PropSpec''read''(Ident''FX'')))))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type T = class [A] constructor Create; end;';
     Source: 'type T = class [A] constructor Create; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(AttrGroup(Attribute(Ident''A'')) Rou' +
      'tine''constructor''(Ident''Create''#name))))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type T = class [A] [B] FX, FY: Integer; end;';
     Source: 'type T = class [A] [B] FX, FY: Integer; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(AttrGroup(Attribute(Ident''A'') Attr' +
      'ibute(Ident''B'')) VarDecl(Ident''FX''#name Ident''FY''#name Ident''Integer'')' +
      ')))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type T = class private [A] FX: Integer; public [';
     Source: 'type T = class private [A] FX: Integer; public [B] procedure M; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(Visibility''private'' AttrGroup(Attr' +
      'ibute(Ident''A'')) VarDecl(Ident''FX''#name Ident''Integer'') Visibility''pub' +
      'lic'' AttrGroup(Attribute(Ident''B'')) Routine''procedure''(Ident''M''#name))' +
      '))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type T = class [A] const K = 1; procedure M; end';
     Source: 'type T = class [A] const K = 1; procedure M; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(AttrGroup(Attribute(Ident''A'')) Con' +
      'stSec''const''(ConstDecl(Ident''K'' IntLit''1'')) Routine''procedure''(Ident''M' +
      '''#name))))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type T = record [A] X: Integer; end;';
     Source: 'type T = record [A] X: Integer; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' RecordType(AttrGroup(Attribute(Ident''A'')) Va' +
      'rDecl(Ident''X''#name Ident''Integer''))))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type I = interface [''{00000000-0000-0000-0000-00';
     Source: 'type I = interface [''{00000000-0000-0000-0000-000000000000}''] [A] proc' +
      'edure M; end;';
     Expected: 'TypeSec(TypeDecl(Ident''I'' InterfaceType(Guid(StrLit''''{00000000-0000-00' +
      '00-0000-000000000000}'''') AttrGroup(Attribute(Ident''A'')) Routine''proced' +
      'ure''(Ident''M''#name))))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'procedure P([A] X: Integer; [B] const Y: string;';
     Source: 'procedure P([A] X: Integer; [B] const Y: string; [C] var Z: Byte);';
     Expected: 'Routine''procedure''(Ident''P''#name Params(Param(AttrGroup(Attribute(Iden' +
      't''A'')) Ident''X''#name Ident''Integer'') Param#const(AttrGroup(Attribute(I' +
      'dent''B'')) Ident''Y''#name Ident''string'') Param#var(AttrGroup(Attribute(I' +
      'dent''C'')) Ident''Z''#name Ident''Byte'')))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'procedure P(const [A] X: Integer);';
     Source: 'procedure P(const [A] X: Integer);';
     Expected: 'Routine''procedure''(Ident''P''#name Params(Param#const(AttrGroup(Attribut' +
      'e(Ident''A'')) Ident''X''#name Ident''Integer'')))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'procedure P(var [A] X: Integer; out [B] Y: Integ';
     Source: 'procedure P(var [A] X: Integer; out [B] Y: Integer);';
     Expected: 'Routine''procedure''(Ident''P''#name Params(Param#var(AttrGroup(Attribute(' +
      'Ident''A'')) Ident''X''#name Ident''Integer'') Param#out(AttrGroup(Attribute' +
      '(Ident''B'')) Ident''Y''#name Ident''Integer'')))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: '[A] procedure P;';
     Source: '[A] procedure P;';
     Expected: 'AttrGroup(Attribute(Ident''A'')) Routine''procedure''(Ident''P''#name)'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: '[A] function F: Integer;';
     Source: '[A] function F: Integer;';
     Expected: 'AttrGroup(Attribute(Ident''A'')) Routine''function''(Ident''F''#name Ident''I' +
      'nteger'')'; ExpectDiags: 0),
    (Section: '19.3.6'; Name: '[Result: A] function F: Integer;';
     Source: '[Result: A] function F: Integer;';
     Expected: 'AttrGroup(Attribute#target(Ident''A'')) Routine''function''(Ident''F''#name ' +
      'Ident''Integer'')'; ExpectDiags: 0),
    (Section: '19.3.6'; Name: '[Result: A, B] function F: Integer;';
     Source: '[Result: A, B] function F: Integer;';
     Expected: 'AttrGroup(Attribute#target(Ident''A'') Attribute(Ident''B'')) Routine''func' +
      'tion''(Ident''F''#name Ident''Integer'')'; ExpectDiags: 0),
    (Section: '19.3.6'; Name: '[A, Result: B] function F: Integer;';
     Source: '[A, Result: B] function F: Integer;';
     Expected: 'AttrGroup(Attribute(Ident''A'') Attribute#target(Ident''B'')) Routine''func' +
      'tion''(Ident''F''#name Ident''Integer'')'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'var [A] X: Integer;';
     Source: 'var [A] X: Integer;';
     Expected: 'VarSec''var''(VarDecl(AttrGroup(Attribute(Ident''A'')) Ident''X''#name Ident' +
      '''Integer''))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'var X: Integer; [A] Y: Integer;';
     Source: 'var X: Integer; [A] Y: Integer;';
     Expected: 'VarSec''var''(VarDecl(Ident''X''#name Ident''Integer'') VarDecl(AttrGroup(At' +
      'tribute(Ident''A'')) Ident''Y''#name Ident''Integer''))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'const [A] K = 1;';
     Source: 'const [A] K = 1;';
     Expected: 'ConstSec''const''(ConstDecl(AttrGroup(Attribute(Ident''A'')) Ident''K'' IntL' +
      'it''1''))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type TE = ([A] e1, [A, B] e2 = 5, e3);';
     Source: 'type TE = ([A] e1, [A, B] e2 = 5, e3);';
     Expected: 'TypeSec(TypeDecl(Ident''TE'' EnumType(EnumValue(AttrGroup(Attribute(Iden' +
      't''A'')) Ident''e1'') EnumValue(AttrGroup(Attribute(Ident''A'') Attribute(Id' +
      'ent''B'')) Ident''e2'' IntLit''5'') EnumValue(Ident''e3''))))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type T<[A] X> = class end;';
     Source: 'type T<[A] X> = class end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' GenericParams(GenericParam(AttrGroup(Attribu' +
      'te(Ident''A'')) Ident''X'')) ClassType))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type T<K; [A] V: class> = class end;';
     Source: 'type T<K; [A] V: class> = class end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' GenericParams(GenericParam(Ident''K'') Generic' +
      'Param(AttrGroup(Attribute(Ident''A'')) Ident''V'' Constraint''class'')) Clas' +
      'sType))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type T = class procedure M<[A] X>; end;';
     Source: 'type T = class procedure M<[A] X>; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(Routine''procedure''(Ident''M''#name G' +
      'enericParams(GenericParam(AttrGroup(Attribute(Ident''A'')) Ident''X'')))))' +
      ')'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type R = record case Integer of 0: ([A] I: Integ';
     Source: 'type R = record case Integer of 0: ([A] I: Integer; [A] [B] J: Byte); ' +
      'end;';
     Expected: 'TypeSec(TypeDecl(Ident''R'' RecordType(VariantPart(Ident''Integer'' Varian' +
      'tBranch(IntLit''0'' AttrGroup(Attribute(Ident''A'')) VarDecl(Ident''I''#name' +
      ' Ident''Integer'') AttrGroup(Attribute(Ident''A'') Attribute(Ident''B'')) Va' +
      'rDecl(Ident''J''#name Ident''Byte''))))))'; ExpectDiags: 0),
    (Section: '19.3.7'; Name: 'type [Zork] T = class end;';
     Source: 'type [Zork] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Ident''Zork'')) Ident''T'' ClassType)' +
      ')'; ExpectDiags: 0),
    (Section: '19.3.7'; Name: 'type [1 + 2] T = class end;';
     Source: 'type [1 + 2] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(BinaryOp''+''(IntLit''1'' IntLit''2''))' +
      ') Ident''T'' ClassType))'; ExpectDiags: 0),
    (Section: '19.3.7'; Name: 'type [''abc''] T = class end;';
     Source: 'type [''abc''] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(StrLit''''abc'''')) Ident''T'' ClassTyp' +
      'e))'; ExpectDiags: 0),
    (Section: '19.3.7'; Name: 'type [Foo: Zork] T = class end;';
     Source: 'type [Foo: Zork] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute#target(Ident''Zork'')) Ident''T'' Cla' +
      'ssType))'; ExpectDiags: 0),
    (Section: '19.3.7'; Name: 'type [assembly: Zork] T = class end;';
     Source: 'type [assembly: Zork] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute#target(Ident''Zork'')) Ident''T'' Cla' +
      'ssType))'; ExpectDiags: 0),
    (Section: '19.3.6'; Name: 'type [Result: A] T = class end;';
     Source: 'type [Result: A] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute#target(Ident''A'')) Ident''T'' ClassT' +
      'ype))'; ExpectDiags: 0),
    (Section: '19.3.5'; Name: 'type [A.B.C] T = class end;';
     Source: 'type [A.B.C] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Member(Member(Ident''A'' Ident''B'') ' +
      'Ident''C''))) Ident''T'' ClassType))'; ExpectDiags: 0),
    (Section: '19.3.5'; Name: 'type [A()] T = class end;';
     Source: 'type [A()] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Ident''A'')) Ident''T'' ClassType))'; ExpectDiags: 0),
    (Section: '19.3.5'; Name: 'type [A(B(C))] T = class end;';
     Source: 'type [A(B(C))] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Ident''A'' Call(Ident''B'' Ident''C''))' +
      ') Ident''T'' ClassType))'; ExpectDiags: 0),
    (Section: '19.3.5'; Name: 'type [A([1, 2])] T = class end;';
     Source: 'type [A([1, 2])] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Ident''A'' SetCtor(IntLit''1'' IntLit' +
      '''2''))) Ident''T'' ClassType))'; ExpectDiags: 0),
    (Section: '19.3.5'; Name: 'type [A(TObject)] T = class end;';
     Source: 'type [A(TObject)] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Ident''A'' Ident''TObject'')) Ident''T' +
      ''' ClassType))'; ExpectDiags: 0),
    (Section: '19.3.5'; Name: 'type [A(nil)] T = class end;';
     Source: 'type [A(nil)] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Ident''A'' NilLit)) Ident''T'' ClassT' +
      'ype))'; ExpectDiags: 0),
    (Section: '19.3.5'; Name: 'type [A(1.5)] T = class end;';
     Source: 'type [A(1.5)] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Ident''A'' RealLit''1.5'')) Ident''T'' ' +
      'ClassType))'; ExpectDiags: 0),
    (Section: '19.3.5'; Name: 'type [A(-1)] T = class end;';
     Source: 'type [A(-1)] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Ident''A'' UnaryOp''-''(IntLit''1''))) ' +
      'Ident''T'' ClassType))'; ExpectDiags: 0),
    (Section: '19.3.5'; Name: 'type [A(''x'' + ''y'')] T = class end;';
     Source: 'type [A(''x'' + ''y'')] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Ident''A'' BinaryOp''+''(StrLit''''x'''' ' +
      'StrLit''''y''''))) Ident''T'' ClassType))'; ExpectDiags: 0),
    (Section: '19.3.5'; Name: 'type [A(SizeOf(Integer))] T = class end;';
     Source: 'type [A(SizeOf(Integer))] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Ident''A'' Call(Ident''SizeOf'' Ident' +
      '''Integer''))) Ident''T'' ClassType))'; ExpectDiags: 0),
    (Section: '19.3.5'; Name: 'type [A(TypeInfo(Integer))] T = class end;';
     Source: 'type [A(TypeInfo(Integer))] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Ident''A'' Call(Ident''TypeInfo'' Ide' +
      'nt''Integer''))) Ident''T'' ClassType))'; ExpectDiags: 0),
    (Section: '20.6.1'; Name: 'type T = class [weak] FI: IInterface; [unsafe] F';
     Source: 'type T = class [weak] FI: IInterface; [unsafe] FO: IInterface; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(AttrGroup(Attribute#weak(Ident''wea' +
      'k'')) VarDecl(Ident''FI''#name Ident''IInterface'') AttrGroup(Attribute#uns' +
      'afe(Ident''unsafe'')) VarDecl(Ident''FO''#name Ident''IInterface''))))'; ExpectDiags: 0),
    (Section: '20.6.1'; Name: 'type T = class [weak, unsafe] FI: IInterface; en';
     Source: 'type T = class [weak, unsafe] FI: IInterface; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(AttrGroup(Attribute#weak(Ident''wea' +
      'k'') Attribute#unsafe(Ident''unsafe'')) VarDecl(Ident''FI''#name Ident''IInt' +
      'erface''))))'; ExpectDiags: 0),
    (Section: '20.6.1'; Name: 'procedure P([unsafe] I: IInterface; const [weak]';
     Source: 'procedure P([unsafe] I: IInterface; const [weak] J: IInterface);';
     Expected: 'Routine''procedure''(Ident''P''#name Params(Param(AttrGroup(Attribute#unsa' +
      'fe(Ident''unsafe'')) Ident''I''#name Ident''IInterface'') Param#const(AttrGr' +
      'oup(Attribute#weak(Ident''weak'')) Ident''J''#name Ident''IInterface'')))'; ExpectDiags: 0),
    (Section: '20.6.1'; Name: '[Result: unsafe] function F: IInterface;';
     Source: '[Result: unsafe] function F: IInterface;';
     Expected: 'AttrGroup(Attribute#unsafe#target(Ident''unsafe'')) Routine''function''(Id' +
      'ent''F''#name Ident''IInterface'')'; ExpectDiags: 0),
    (Section: '20.6.1'; Name: 'var [weak] O: TObject;';
     Source: 'var [weak] O: TObject;';
     Expected: 'VarSec''var''(VarDecl(AttrGroup(Attribute#weak(Ident''weak'')) Ident''O''#na' +
      'me Ident''TObject''))'; ExpectDiags: 0),
    (Section: '19.3.3'; Name: 'type T = class [Volatile] FRef: Integer; end;';
     Source: 'type T = class [Volatile] FRef: Integer; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(AttrGroup(Attribute#volatile(Ident' +
      '''Volatile'')) VarDecl(Ident''FRef''#name Ident''Integer''))))'; ExpectDiags: 0),
    (Section: '19.3.3'; Name: 'procedure P(const [Ref] R: TRect);';
     Source: 'procedure P(const [Ref] R: TRect);';
     Expected: 'Routine''procedure''(Ident''P''#name Params(Param#const(AttrGroup(Attribut' +
      'e#ref(Ident''Ref'')) Ident''R''#name Ident''TRect'')))'; ExpectDiags: 0),
    (Section: '19.3.3'; Name: 'procedure P(var [Ref] R: TRect);';
     Source: 'procedure P(var [Ref] R: TRect);';
     Expected: 'Routine''procedure''(Ident''P''#name Params(Param#var(AttrGroup(Attribute#' +
      'ref(Ident''Ref'')) Ident''R''#name Ident''TRect'')))'; ExpectDiags: 0),
    (Section: '19.3.3'; Name: 'type T = class [Align(16)] FX: Integer; end;';
     Source: 'type T = class [Align(16)] FX: Integer; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(AttrGroup(Attribute#align(Ident''Al' +
      'ign'' IntLit''16'')) VarDecl(Ident''FX''#name Ident''Integer''))))'; ExpectDiags: 0),
    (Section: '19.3.3'; Name: 'type T = class [HPPGEN(''x'')] FX: Integer; end;';
     Source: 'type T = class [HPPGEN(''x'')] FX: Integer; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(AttrGroup(Attribute(Ident''HPPGEN'' ' +
      'StrLit''''x'''')) VarDecl(Ident''FX''#name Ident''Integer''))))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type T = class [A] end;';
     Source: 'type T = class [A] end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(AttrGroup(Attribute(Ident''A'')))))'; ExpectDiags: 0),
    (Section: '19.3.6'; Name: 'type T = class [Result: A] FX: Integer; end;';
     Source: 'type T = class [Result: A] FX: Integer; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(AttrGroup(Attribute#target(Ident''A' +
      ''')) VarDecl(Ident''FX''#name Ident''Integer''))))'; ExpectDiags: 0),
    (Section: '19.3.6'; Name: 'procedure P([Result: A] X: Integer);';
     Source: 'procedure P([Result: A] X: Integer);';
     Expected: 'Routine''procedure''(Ident''P''#name Params(Param(AttrGroup(Attribute#targ' +
      'et(Ident''A'')) Ident''X''#name Ident''Integer'')))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type [A] [B] [C] [D] [E] T = class end;';
     Source: 'type [A] [B] [C] [D] [E] T = class end;';
     Expected: 'TypeSec(TypeDecl(AttrGroup(Attribute(Ident''A'') Attribute(Ident''B'') Att' +
      'ribute(Ident''C'') Attribute(Ident''D'') Attribute(Ident''E'')) Ident''T'' Cla' +
      'ssType))'; ExpectDiags: 0),
    (Section: '19.3.2'; Name: 'type T = class [A][B][C] FX: Integer; end;';
     Source: 'type T = class [A][B][C] FX: Integer; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(AttrGroup(Attribute(Ident''A'') Attr' +
      'ibute(Ident''B'') Attribute(Ident''C'')) VarDecl(Ident''FX''#name Ident''Inte' +
      'ger''))))'; ExpectDiags: 0),
    (Section: '19.1.1'; Name: '{$RTTI INHERIT}type T = class end;';
     Source: '{$RTTI INHERIT}type T = class end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType))'; ExpectDiags: 0),
    (Section: '19.1.1'; Name: '{$M+}type T = class published FX: Integer; end;';
     Source: '{$M+}type T = class published FX: Integer; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(Visibility''published'' VarDecl(Iden' +
      't''FX''#name Ident''Integer''))))'; ExpectDiags: 0),
    (Section: '19.1.1'; Name: '{$TYPEINFO ON}type T = class end;';
     Source: '{$TYPEINFO ON}type T = class end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType))'; ExpectDiags: 0),
    (Section: '20.6.1'; Name: 'type T = class [weak] FI: IInterface; end;';
     Source: 'type T = class [weak] FI: IInterface; end;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ClassType(AttrGroup(Attribute#weak(Ident''wea' +
      'k'')) VarDecl(Ident''FI''#name Ident''IInterface''))))'; ExpectDiags: 0));

  MUST_FAIL_STMT: array[0..22] of string = (
    'try A; except B; else C; end;',
    'try A; except B else C; end;',
    'try A; except on E: EFoo do B on F: EBar do C; end;',
    'try A; except on E: EFoo do B; ; end;',
    'try A; finally B; except C; end;',
    'try A; except B; finally C; end;',
    'try A; except B; except C; end;',
    'try A; finally B; finally C; end;',
    'try A; end;',
    'try end;',
    'try A; except on do B; end;',
    'raise E at;',
    'raise E at P at Q;',
    'try A; except on E: EFoo do',
    'try A; except on E: EFoo',
    'try A; except on E:',
    'try A; except on',
    'try A; except',
    'try A; finally',
    'try',
    'begin A; except B; end;',
    'begin A; until X; end;',
    'try A; except on E: array of Integer do ; end;');

  MUST_FAIL_DECL: array[0..5] of string = (
    'type [A',
    'type [A] [B',
    'type [A(',
    'type [A(1,',
    'type [',
    'type [A] end;');

  MUST_PARSE_STMT: array[0..12] of string = (
    'try A; except on E: EFoo do B; on EBar do C; else D; end;',
    'try A; except else B; end;',
    'try A; except else end;',
    'try A; except on E: EFoo do G := 1 else G := 2; end;',
    'try A; except end;',
    'try A; except ;;; end;',
    'try A; finally end;',
    'raise E at ReturnAddress;',
    'raise E at nil;',
    'raise at at P;',
    'try A; except on E: System.SysUtils.Exception do ; end;',
    'try A; except on E: EGen<Integer> do ; end;',
    'try A; except on TObject do ; end;');

  FUZZ_STMT: array[0..82] of string = (
    'try A; except on E: EFoo do begin B; C; end; end;',
    'try A; except on E: EFoo do ; end;',
    'try A; except on E: EFoo do B; on E: EBar do C; end;',
    'try A; except else B; C; end;',
    'try A; except on E: EFoo do if X then Y; else Z; end;',
    'try A; except on E: EFoo do if X then Y else Z; else W; end;',
    'try A; except on E: EFoo do G := 1 else G := 2; end;',
    'try A; except on E: EFoo do B; end;',
    'try A; B; except C; D; end;',
    'try A; finally B; C; end;',
    'try A; finally end;',
    'try finally B; end;',
    'try try A; except B; end; finally C; end;',
    'try A; except try B; finally C; end; end;',
    'try A; except on E: EFoo do try B; finally C; end; end;',
    'try A; except on E: EFoo do try B; except raise; end; end;',
    'try A; finally if X then Exit; end;',
    'try A; finally for I := 0 to 1 do Break; end;',
    'for I := 0 to 1 do try A; except Continue; end;',
    'try A; except on E: Exception do Exit; end;',
    'raise;',
    'raise EFoo.Create(''x'');',
    'raise EFoo.CreateFmt(''%d'', [1]);',
    'raise E;',
    'raise E at Addr;',
    'raise E at @P;',
    'raise E at ReturnAddress;',
    'raise Exception.Create(''x'') at nil;',
    'raise (E);',
    'raise TObject.Create;',
    'raise at at P;',
    'raise at P;',
    'try A; except raise; end;',
    'try A; except on E: EFoo do raise; else raise; end;',
    'if X then raise else Y;',
    'if X then raise EFoo.Create(''a'') else raise EBar.Create(''b'');',
    'case N of 1: raise; 2: raise EFoo.Create(''a''); end;',
    'while True do try A; except Break; end;',
    'try A; except on E: EFoo.TInner do B; end;',
    'try A; except on E: Unit1.EFoo do B; end;',
    'try A; except on EFoo do B; end;',
    'try A; except on E: EFoo do B; on F: EBar do C; on G: EBaz do D; end;',
    'try A; except on E: EGen<Integer> do B; end;',
    'try A; except on E: EGen<Integer, string> do B; end;',
    'try A; except on E: TGen<Integer>.EInner do B; end;',
    'try A; except on E: EFoo do E := nil; end;',
    'try A; except on E: EFoo do Log(E.Message); end;',
    'try A; except on E: EFoo do raise EWrapped.Create(E.Message); end;',
    'try A; except on E: EFoo do Exception.RaiseOuterException(EWrapped.Cre' +
      'ate(''x'')); end;',
    'try A; except end; B;',
    'try A; except B; end; C;',
    'try A; finally B; end; C;',
    'try A; except ; on E: EFoo do B; end;',
    'try A; except on do B; end;',
    'begin try A; except B; end; end;',
    'repeat try A; finally B; end; until X;',
    'with O do try A; finally B; end;',
    'try A; except E: EFoo do B; end;',
    'try A; except on E: EFoo do B on F: EBar do C; end;',
    'try A; except on E: EFoo do B; ; end;',
    'try A; except B; else C; end;',
    'try A; except B else C; end;',
    'try A; except on E: EFoo do B; else end;',
    'try A; except on E: EFoo do else C; end;',
    'try A except',
    'try A; finally',
    'try A; except on E: EFoo do',
    'try A; except on E: EFoo',
    'try A; except on E:',
    'try A; except on',
    'try A; end;',
    'try end;',
    'try',
    'try A; except end end;',
    'raise at;',
    'raise E at;',
    'raise E at P at Q;',
    'raise;;',
    'raise raise;',
    'try A; finally B; except C; end;',
    'try A; except B; finally C; end;',
    'try A; except B; except C; end;',
    'try A; finally B; finally C; end;');

  FUZZ_DECL: array[0..80] of string = (
    'type [A] T = class end;',
    'type [A] [B] T = class end;',
    'type [A, B] T = class end;',
    'type [A(1, ''x'')] T = class end;',
    'type [A.B(1)] T = class end;',
    'type T = class [A] FX: Integer; end;',
    'type T = class [A] procedure M; end;',
    'type T = class [A] property P: Integer read FX; end;',
    'type T = class [A] constructor Create; end;',
    'type T = class [A] [B] FX, FY: Integer; end;',
    'type T = class private [A] FX: Integer; public [B] procedure M; end;',
    'type T = class [A] const K = 1; procedure M; end;',
    'type T = record [A] X: Integer; end;',
    'type I = interface [A] procedure M; end;',
    'type I = interface [''{00000000-0000-0000-0000-000000000000}''] [A] proc' +
      'edure M; end;',
    'procedure P([A] X: Integer; [B] const Y: string; [C] var Z: Byte);',
    'procedure P(const [A] X: Integer);',
    'procedure P(var [A] X: Integer; out [B] Y: Integer);',
    '[A] procedure P;',
    '[A] function F: Integer;',
    '[Result: A] function F: Integer;',
    '[Result: A, B] function F: Integer;',
    '[A, Result: B] function F: Integer;',
    'var [A] X: Integer;',
    'var X: Integer; [A] Y: Integer;',
    'const [A] K = 1;',
    'type TE = ([A] e1, [A, B] e2 = 5, e3);',
    'type T<[A] X> = class end;',
    'type T<K; [A] V: class> = class end;',
    'type T = class procedure M<[A] X>; end;',
    'type R = record case Integer of 0: ([A] I: Integer; [A] [B] J: Byte); ' +
      'end;',
    'type [Zork] T = class end;',
    'type [1 + 2] T = class end;',
    'type [''abc''] T = class end;',
    'type [Foo: Zork] T = class end;',
    'type [assembly: Zork] T = class end;',
    'type [Result: A] T = class end;',
    'type [A.B.C] T = class end;',
    'type [A()] T = class end;',
    'type [A(B(C))] T = class end;',
    'type [A([1, 2])] T = class end;',
    'type [A(TObject)] T = class end;',
    'type [A(nil)] T = class end;',
    'type [A(1.5)] T = class end;',
    'type [A(-1)] T = class end;',
    'type [A(''x'' + ''y'')] T = class end;',
    'type [A(SizeOf(Integer))] T = class end;',
    'type [A(TypeInfo(Integer))] T = class end;',
    'type T = class [weak] FI: IInterface; [unsafe] FO: IInterface; end;',
    'type T = class [weak, unsafe] FI: IInterface; end;',
    'procedure P([unsafe] I: IInterface; const [weak] J: IInterface);',
    '[Result: unsafe] function F: IInterface;',
    'var [weak] O: TObject;',
    'type T = class [Volatile] FRef: Integer; end;',
    'procedure P(const [Ref] R: TRect);',
    'procedure P(var [Ref] R: TRect);',
    'type T = class [Align(16)] FX: Integer; end;',
    'type T = class [HPPGEN(''x'')] FX: Integer; end;',
    'type [A',
    'type [A] [B',
    'type [A(',
    'type [A(1,',
    'type [',
    'type [A] end;',
    'type [A, ] T = class end;',
    'type [] T = class end;',
    'type [,] T = class end;',
    'type T = class [A] end;',
    'type T = class [Result: A] FX: Integer; end;',
    'procedure P([Result: A] X: Integer);',
    'type [A<Integer>] T = class end;',
    'type [A[1]] T = class end;',
    'type [A] [B] [C] [D] [E] T = class end;',
    'type T = class [A][B][C] FX: Integer; end;',
    'type [A(1)](2) T = class end;',
    '{$RTTI EXPLICIT METHODS([vcPublic]) FIELDS([vcPrivate..vcPublished])}',
    '{$RTTI}',
    '{$RTTI INHERIT}type T = class end;',
    '{$M+}type T = class published FX: Integer; end;',
    '{$TYPEINFO ON}type T = class end;',
    'type T = class [weak] FI: IInterface; end;');

  FUZZ_UNIT: array[0..11] of string = (
    'unit U; interface type [Tag(''x'')] TC = class [weak] FP: IInterface; [u' +
      'nsafe] FO: IInterface; [Tag] procedure M([Ref] const A: Integer); [Res' +
      'ult: Tag] function F: Integer; end; implementation procedure TC.M([Ref' +
      '] const A: Integer); begin try raise EFoo.Create(''x'') at ReturnAddress' +
      '; except on E: EFoo do raise; else raise; end; end; function TC.F: Int' +
      'eger; begin Result := 1; end; end.',
    'unit U; interface implementation procedure P; var [weak] O: TObject; b' +
      'egin try try A; finally B; end; except on E: Exception do begin Log(E.' +
      'Message); raise; end; end; end; end.',
    'unit U; interface type TP = reference to procedure; implementation pro' +
      'cedure P; var G: TP; begin try A; except G := procedure begin raise; e' +
      'nd; end; end; end.',
    'unit U; interface {$RTTI EXPLICIT METHODS([vcPublic]) FIELDS([vcPrivat' +
      'e..vcPublished])} type TE = ([A] e1, [B] e2 = 5); TR = record case Int' +
      'eger of 0: ([A] I: Integer; [B] J: Byte); end; implementation end.',
    'unit U; interface type TG<[A] T, [B] U: class> = class [Tag] FX: T; en' +
      'd; implementation end.',
    'unit U; interface implementation procedure P; var L: TObject; begin L ' +
      ':= TObject.Create; try L.Use; finally L.Free; end; New(Q); Dispose(Q);' +
      ' GetMem(R, 10); Initialize(R^); Finalize(R^); FreeMem(R); end; end.',
    'unit U; interface implementation procedure P; label L1; begin try goto' +
      ' L1; finally end; L1: ; for I := 0 to 1 do try Break; finally Continue' +
      '; end; end; end.',
    'unit U; interface type [A] [B] T = class end; [C] procedure P([D] X: I' +
      'nteger; const [E] Y: string); implementation [C] procedure P([D] X: In' +
      'teger; const [E] Y: string); begin end; end.',
    'unit U; interface implementation procedure P; begin try A; except on E' +
      ': EFoo do if X then Y else Z; else W; end; try A; except else B; end; ' +
      'try A; except end; end; end.',
    'unit U; interface implementation function F: IInterface; begin try Res' +
      'ult := G; except Result := nil; end; end; end.',
    'program P; type [Tag] T = class end; var [weak] V: IInterface; begin t' +
      'ry raise EFoo.Create(''x''); except on E: EFoo do WriteLn(E.Message); en' +
      'd; end.',
    'unit U; interface implementation procedure P; begin try try A; except ' +
      'raise; end; finally try B; except on E: TObject do ; end; end; end; en' +
      'd.');

  FUZZ_INSERTS: array[0..44] of string = (
    ';',
    ')',
    ']',
    '[',
    'end',
    'begin',
    'else',
    'try',
    'except',
    'finally',
    'on',
    'do',
    'raise',
    'at',
    ':',
    ',',
    '.',
    'var',
    'const',
    'type',
    '(',
    '''',
    '{',
    '(*',
    '//',
    '<',
    '>',
    'procedure',
    'class',
    'record',
    'case',
    'of',
    'if',
    'then',
    'weak',
    'Result:',
    'implementation',
    'unit',
    'label',
    'goto',
    '^',
    '@',
    '#',
    '$',
    '&');

{ ---- the mutation run ---- }

type
  TTokKind = (tkWord, tkString, tkPunct, tkSpace);

// A crude splitter: words, quoted strings, single punctuation, blanks. Concatenating the
// pieces gives the source back.
function SplitPieces(const ASrc: string): TArray<string>;
var
  LPos, LStart: Integer;
  LList: TStringList;
begin
  LList := TStringList.Create;
  try
    LPos := 1;
    while LPos <= Length(ASrc) do
    begin
      LStart := LPos;
      if CharInSet(ASrc[LPos], ['A'..'Z', 'a'..'z', '0'..'9', '_']) then
        while (LPos <= Length(ASrc)) and CharInSet(ASrc[LPos], ['A'..'Z', 'a'..'z', '0'..'9', '_']) do
          Inc(LPos)
      else if ASrc[LPos] = '''' then
      begin
        Inc(LPos);
        while (LPos <= Length(ASrc)) and (ASrc[LPos] <> '''') do
          Inc(LPos);
        if LPos <= Length(ASrc) then
          Inc(LPos);
      end
      else if ASrc[LPos] = ' ' then
        while (LPos <= Length(ASrc)) and (ASrc[LPos] = ' ') do
          Inc(LPos)
      else
        Inc(LPos);
      LList.Add(Copy(ASrc, LStart, LPos - LStart));
    end;
    Result := LList.ToStringArray;
  finally
    LList.Free;
  end;
end;

function Join(const APieces: TArray<string>; AFrom, ATo: Integer): string;
var
  LIdx: Integer;
begin
  Result := '';
  for LIdx := AFrom to ATo do
    if (LIdx >= 0) and (LIdx <= High(APieces)) then
      Result := Result + APieces[LIdx];
end;

type
  TShape = (shStmt, shDecl, shUnit);

var
  GClasses: TDictionary<string, TArray<string>>;
  GCounter: TPasSuiteCounter;
  GFuzzFailures: Integer;
  GFuzzRuns: Integer;
  GSlowest: Int64;
  GExempt: TSpecExemptions;
  GInput: string;      // the snippet now mutated: the exemptions' input

// One mutated source through the parser, the tree checker, the lexer round trip and (for
// the unit shapes) the resolver. '' when all is well, else the reason.
var
  GSoft: TDictionary<string, TArray<string>>;

// Informational findings of the mutation run (not failures): count and shortest source per class.
procedure Note(const AClsRaw, ASrc: string);
var
  LInfo: TArray<string>;
  ACls: string;
begin
  ACls := TRegEx.Replace(AClsRaw, '[0-9]+', '#');
  if GSoft.TryGetValue(ACls, LInfo) then
  begin
    LInfo[0] := IntToStr(StrToInt(LInfo[0]) + 1);
    if Length(ASrc) < Length(LInfo[1]) then
      LInfo[1] := ASrc;
    GSoft[ACls] := LInfo;
  end
  else
    GSoft.Add(ACls, ['1', ASrc]);
end;

function RunOne(const ASrc: string; AShape: TShape): string;
var
  LPre: TPasPreprocessed;
  LDiags: TArray<TPasParseDiag>;
  LTree: TPasTree;
  LText: string;
  LMismatch: Integer;
  LModel: TPasSemaModel;
  LWatch: TStopwatch;
  LLine, LBad: string;
  LReport: TPasCheckReport;
  LDiags2: TArray<TPasParseDiag>;
  LCls: TPasCheckClass;
  LVerdict: string;
begin
  Result := '';
  SpecWatch('a g7 mutant', ASrc);
  LWatch := TStopwatch.StartNew;
  try
    case AShape of
      shStmt: LText := ASrc;
      shDecl: LText := DeclCaseText(ASrc);
      else
        LText := ASrc;
    end;
    if not RoundtripHolds(LText, LMismatch) then
      Exit('lexer round trip broken at ' + IntToStr(LMismatch));
    LPre := GVerdictPP.ProcessText('fuzz.pas', LText);
    if AShape = shStmt then
      LTree := TPasParser.ParseStatements(LPre, LDiags)
    else
      LTree := TPasParser.ParseFile(LPre, LDiags);
    // the structural invariants (ranges, spans, links, flags, determinism) must hold for every
    // source, clean or not; ordering, root cover, own tokens and Aux are counted against the
    // exemptions (the errors the parser does not report show up there)
    LReport.Init;
    CheckTree(LTree, Length(LDiags) = 0, LReport);
    if AShape = shStmt then
      CompareTrees(LTree, TPasParser.ParseStatements(LPre, LDiags2), LReport)
    else
      CompareTrees(LTree, TPasParser.ParseFile(LPre, LDiags2), LReport);
    for LCls in [ccOrder, ccRoot, ccOwn, ccAux] do
      if LReport.Counts[LCls] > 0 then
        Note(IfThen(Length(LDiags) = 0, 'clean ', 'invalid ') + CheckClassName(LCls), LText);
    LBad := '';
    for LLine in CheckReportText(LTree, LReport).Split([sLineBreak],
      TStringSplitOptions.ExcludeEmpty) do
      if not LLine.StartsWith('... ') and not GExempt.Match(GInput, LLine) then
        LBad := LBad + LLine + sLineBreak;
    if LBad <> '' then
      Exit('tree invariant: ' + LBad.Trim);
    if Length(LDiags) = 0 then
    begin
      // a clean parse is also printed and read back (T3, T3r): a loss there means a token the
      // parser took in silence
      LVerdict := TreeVerdict(LPre, LTree, AShape = shStmt, True);
      if LVerdict <> '' then
        Note('clean print ' + LVerdict.Trim.Split([#10])[0].Trim, LText);
    end;
    if AShape <> shStmt then
    begin
      LModel := TPasSemaResolver.Analyze(LTree);
      LModel.Free;
    end;
  except
    on E: Exception do
      Result := 'exception ' + E.ClassName + ': ' + E.Message;
  end;
  if LWatch.ElapsedMilliseconds > GSlowest then
    GSlowest := LWatch.ElapsedMilliseconds;
end;

procedure Report(const AKind, ASrc, AWhy: string);
var
  LKey, LFirst: string;
  LInfo: TArray<string>;
begin
  Inc(GFuzzFailures);
  LFirst := AWhy.Split([#10])[0];
  LKey := TRegEx.Replace(LFirst, '[0-9]+', '#');
  if GClasses.TryGetValue(LKey, LInfo) then
  begin
    LInfo[0] := IntToStr(StrToInt(LInfo[0]) + 1);
    if Length(ASrc) < Length(LInfo[2]) then
    begin
      LInfo[1] := AKind;
      LInfo[2] := ASrc;
      LInfo[3] := AWhy;
    end;
    GClasses[LKey] := LInfo;
  end
  else
    GClasses.Add(LKey, ['1', AKind, ASrc, AWhy]);
end;

procedure Try1(const AKind, ASrc: string; AShape: TShape);
var
  LWhy: string;
begin
  Inc(GFuzzRuns);
  LWhy := RunOne(ASrc, AShape);
  if LWhy <> '' then
    Report(AKind, ASrc, LWhy);
end;

procedure Mutate(const ASrc: string; AShape: TShape);
var
  LPieces: TArray<string>;
  LK, LJ, LN: Integer;
  LTmp: string;
begin
  LPieces := SplitPieces(ASrc);
  LN := Length(LPieces);
  Try1('original', ASrc, AShape);
  for LK := 0 to LN - 1 do
  begin
    if LPieces[LK].Trim = '' then
      Continue;
    Try1('truncate', Join(LPieces, 0, LK - 1), AShape);
    Try1('delete', Join(LPieces, 0, LK - 1) + Join(LPieces, LK + 1, LN - 1), AShape);
    Try1('duplicate', Join(LPieces, 0, LK) + ' ' + Join(LPieces, LK, LN - 1), AShape);
    if LK < LN - 1 then
    begin
      LTmp := Join(LPieces, 0, LK - 1) + LPieces[LK + 1] + LPieces[LK] + Join(LPieces, LK + 2, LN - 1);
      Try1('swap', LTmp, AShape);
    end;
    for LJ := 0 to High(FUZZ_INSERTS) do
      if (LJ + LK) mod 2 = 0 then
        Try1('insert ' + FUZZ_INSERTS[LJ], Join(LPieces, 0, LK - 1) + ' ' + FUZZ_INSERTS[LJ] + ' ' +
          Join(LPieces, LK, LN - 1), AShape);
  end;
  Try1('truncate-all', '', AShape);
end;

procedure Ok(const AName: string; ACond: Boolean);
begin
  GCounter.Ok(AName, ACond);
end;

// A source dcc rejects at parse level must draw a parse diagnostic.
procedure TestMustFail;
var
  LRow: string;
  LPre: TPasPreprocessed;
  LDiags: TArray<TPasParseDiag>;
begin
  for LRow in MUST_FAIL_STMT do
  begin
    SpecWatch('must fail: ' + LRow, LRow);
    LPre := GVerdictPP.ProcessText('t.pas', LRow);
    TPasParser.ParseStatements(LPre, LDiags);
    Ok('dcc rejects (syntax), so a diagnostic: ' + LRow, Length(LDiags) >= 1);
  end;
  for LRow in MUST_FAIL_DECL do
  begin
    SpecWatch('must fail: ' + LRow, LRow);
    LPre := GVerdictPP.ProcessText('t.pas', DeclCaseText(LRow));
    TPasParser.ParseFile(LPre, LDiags);
    Ok('dcc rejects (syntax), so a diagnostic: ' + LRow, Length(LDiags) >= 1);
  end;
  for LRow in MUST_PARSE_STMT do
  begin
    SpecWatch('must parse: ' + LRow, LRow);
    LPre := GVerdictPP.ProcessText('t.pas', LRow);
    TPasParser.ParseStatements(LPre, LDiags);
    Ok('dcc accepts (syntax), so no diagnostic: ' + LRow, Length(LDiags) = 0);
  end;
end;

procedure TestFuzz;
var
  LIdx: Integer;
begin
  GFuzzFailures := 0;
  GClasses := TDictionary<string, TArray<string>>.Create;
  GSoft := TDictionary<string, TArray<string>>.Create;
  GFuzzRuns := 0;
  GSlowest := 0;
  for LIdx := 0 to High(FUZZ_STMT) do
  begin
    GInput := 'stmt ' + IntToStr(LIdx);
    Mutate(FUZZ_STMT[LIdx], shStmt);
  end;
  for LIdx := 0 to High(FUZZ_DECL) do
  begin
    GInput := 'decl ' + IntToStr(LIdx);
    Mutate(FUZZ_DECL[LIdx], shDecl);
  end;
  for LIdx := 0 to High(FUZZ_UNIT) do
  begin
    GInput := 'unit ' + IntToStr(LIdx);
    Mutate(FUZZ_UNIT[LIdx], shUnit);
  end;
  for var LP in GClasses do
    Writeln('FUZZ class x', LP.Value[0], ' [', LP.Value[1], '] ', LP.Key, sLineBreak, '   shortest: ', LP.Value[2].Replace(#13, '').Replace(#10, '\n'));
  Writeln('fuzz: ', GSoft.Count, ' classes of findings noted, not failed (set SPECCOV_VERBOSE=1 to list them; repros in the audit bugs/ dirs)');
  if GetEnvironmentVariable('SPECCOV_VERBOSE') <> '' then
   for var LS in GSoft do
    Writeln('FUZZ note ', LS.Key, ' x', LS.Value[0], ' shortest: ', LS.Value[1].Replace(#13, '').Replace(#10, '\n'));
  Writeln('fuzz: ', GFuzzRuns, ' mutated sources, slowest ', GSlowest, ' ms, ', GFuzzFailures, ' failure(s)');
  Ok('mutation run: no exception, no broken tree, no broken round trip (' +
    IntToStr(GFuzzFailures) + ' failures of ' + IntToStr(GFuzzRuns) + ')', GFuzzFailures = 0);
end;

// Deep nesting of the chapter's constructs must not blow the stack or the time.
procedure TestNesting;
var
  LDepth: Integer;
  LSrc: string;
  LWhy: string;
  LIdx: Integer;
begin
  for LDepth in [50, 200, 1000] do
  begin
    LSrc := '';
    for LIdx := 1 to LDepth do
      LSrc := LSrc + 'try ';
    LSrc := LSrc + 'A; ';
    for LIdx := 1 to LDepth do
      LSrc := LSrc + 'finally B; end; ';
    LWhy := RunOne(LSrc, shStmt);
    Ok('nested try-finally, depth ' + IntToStr(LDepth) + ': ' + LWhy, LWhy = '');
    LSrc := '';
    for LIdx := 1 to LDepth do
      LSrc := LSrc + 'try A; except on E: EFoo do ';
    LSrc := LSrc + 'B; ';
    for LIdx := 1 to LDepth do
      LSrc := LSrc + 'end; ';
    LWhy := RunOne(LSrc, shStmt);
    Ok('nested try-except-on, depth ' + IntToStr(LDepth) + ': ' + LWhy, LWhy = '');
    LSrc := '';
    for LIdx := 1 to LDepth do
      LSrc := LSrc + 'try A; except ';
    for LIdx := 1 to LDepth do
      LSrc := LSrc + 'end; ';
    LWhy := RunOne(LSrc, shStmt);
    Ok('nested try-except catch-all, depth ' + IntToStr(LDepth) + ': ' + LWhy, LWhy = '');
    // attribute groups in a row, and a long group
    LSrc := 'type ';
    for LIdx := 1 to LDepth do
      LSrc := LSrc + '[A' + IntToStr(LIdx) + '] ';
    LSrc := LSrc + 'T = class end;';
    LWhy := RunOne(LSrc, shDecl);
    Ok('attribute groups in a row, ' + IntToStr(LDepth) + ': ' + LWhy, LWhy = '');
    LSrc := 'type [';
    for LIdx := 1 to LDepth do
      LSrc := LSrc + 'A' + IntToStr(LIdx) + ', ';
    LSrc := LSrc + 'Z] T = class end;';
    LWhy := RunOne(LSrc, shDecl);
    Ok('one attribute group of ' + IntToStr(LDepth) + ' attributes: ' + LWhy, LWhy = '');
    LSrc := 'type [A(';
    for LIdx := 1 to LDepth do
      LSrc := LSrc + 'B(';
    LSrc := LSrc + '1';
    for LIdx := 1 to LDepth do
      LSrc := LSrc + ')';
    LSrc := LSrc + ')] T = class end;';
    LWhy := RunOne(LSrc, shDecl);
    Ok('attribute arguments nested ' + IntToStr(LDepth) + ' deep: ' + LWhy, LWhy = '');
    LSrc := 'type [A([';
    for LIdx := 1 to LDepth do
      LSrc := LSrc + '[';
    for LIdx := 1 to LDepth do
      LSrc := LSrc + ']';
    LSrc := LSrc + '])] T = class end;';
    LWhy := RunOne(LSrc, shDecl);
    Ok('attribute set constructors nested ' + IntToStr(LDepth) + ' deep: ' + LWhy, LWhy = '');
    // unbalanced openers
    LSrc := 'type ';
    for LIdx := 1 to LDepth do
      LSrc := LSrc + '[A(';
    LWhy := RunOne(LSrc, shDecl);
    Ok('unbalanced attribute openers ' + IntToStr(LDepth) + ': ' + LWhy, LWhy = '');
    LSrc := '';
    for LIdx := 1 to LDepth do
      LSrc := LSrc + 'try A; except on E: EFoo do ';
    LWhy := RunOne(LSrc, shStmt);
    Ok('unterminated try-except-on, depth ' + IntToStr(LDepth) + ': ' + LWhy, LWhy = '');
  end;
end;

begin
  GCounter.Init;
  GSM := TPasSourceManager.Create([]);
  GDefines := TPasDefines.Create(['MSWINDOWS', 'WIN64']);
  GPP := TPasPreprocessor.Create(GSM, GDefines);
  GVerdictPP := GPP;
  GExempt := TSpecExemptions.Create;
  SpecWatchStart('SpecCov_g7_Parser', 20, 2000);
  try
    GExempt.Load(SpecFixture('speccov-g7\exempt-parser.txt'));
    SpecWatch('the golden rows', '', False);
    RunSuite('SpecCov_g7_Parser rows', GPP, GOLD_STMT, GOLD_DECL, [], GPassed, GFailed, TreeVerdict);
    GCounter.Passed := GPassed;
    GCounter.Failed := GFailed;
    TestMustFail;
    GInput := 'nesting';
    TestNesting;
    TestFuzz;
    SpecWatchStop;
    SpecWatchFinish(GCounter);
    GExempt.Finish(GCounter);
    if GCounter.Finish('SpecCov_g7_Parser') then
      ExitCode := 1;
  finally
    SpecWatchStop;
    GExempt.Free;
    GPP.Free;
    GDefines.Free;
    GSM.Free;
  end;
end.
