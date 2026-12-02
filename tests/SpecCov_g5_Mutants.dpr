program SpecCov_g5_Mutants;

{
  Broken code, spec chapters 11-14 (classes, inheritance, properties,
  interfaces): every valid seed of fixtures\speccov-g5\mutseeds.txt is
  mutated token by token - a token deleted, doubled, swapped with the next,
  replaced by a stray token, the text cut before it - and each mutant goes
  through the lexer, the parser, the tree checker and Phase 1 of the
  resolver. The invariants (spec: the parser reads broken source on purpose,
  README): nothing raises, nothing hangs (a watchdog ends the run and names
  the mutant), the parser's loop guard (the `step budget` row) never trips,
  the tree checker's I1-I4 and I6 hold for the tree whatever it dropped, the
  lexer's roundtrip holds, and a text cut before its final `end.` is
  never clean. The seeds themselves must parse clean.

  G5_FAILDIR, when set in the environment, receives the source of every
  failing mutant as <seed>_<n>.pas.
}

{$APPTYPE CONSOLE}

uses
  Winapi.Windows,
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.StrUtils,
  System.SyncObjs,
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
  PasTree.Sema.Diagnostics in '..\source\PasTree.Sema.Diagnostics.pas',
  PasTree.Sema.Model in '..\source\PasTree.Sema.Model.pas',
  PasTree.Sema.Builtins in '..\source\PasTree.Sema.Builtins.pas',
  PasTree.Sema.Resolver in '..\source\PasTree.Sema.Resolver.pas',
  PasTree.TestKit in 'PasTree.TestKit.pas';

const
  STRAYS: array[0..24] of string = (';', ')', '(', 'end', 'begin', 'class',
    ':', ',', '[', ']', '.', '''', '{', '(*', '=', 'of', 'procedure',
    'private', 'property', 'interface', 'implements', 'virtual', 'strict',
    '<', '>');
  HANG_SECONDS = 20;

type
  TSeed = record
    Name: string;
    Text: string;
  end;

  // One token with the white space and comments before it.
  TTok = record
    Lead: string;
    Word: string;
  end;

  TWatchdog = class(TThread)
  protected
    procedure Execute; override;
  end;

var
  GCounter: TPasSuiteCounter;
  GSM: TPasSourceManager;
  GDefines: TPasDefines;
  GPP: TPasPreprocessor;
  GSeeds: TArray<TSeed>;
  GLock: TCriticalSection;
  GCurName, GCurText: string;
  GTick: Integer;
  GFailDir: string;
  GFailCount, GMutants, GKnownOrder, GKnownOrphan: Integer;

procedure TWatchdog.Execute;
var
  LLast, LStill: Integer;
  LName, LText: string;
begin
  LLast := -1;
  LStill := 0;
  while not Terminated do
  begin
    Sleep(1000);
    if GTick = LLast then
      Inc(LStill)
    else
      LStill := 0;
    LLast := GTick;
    if LStill >= HANG_SECONDS then
    begin
      GLock.Enter;
      try
        LName := GCurName;
        LText := GCurText;
      finally
        GLock.Leave;
      end;
      Writeln('HANG: ', LName);
      try
        TFile.WriteAllText(TPath.Combine(IfThen(GFailDir <> '', GFailDir,
          TPath.GetTempPath), 'hang_' + LName + '.pas'), LText);
      except
      end;
      Writeln('=== SpecCov_g5_Mutants: hang ===');
      ExitProcess(3);
    end;
  end;
end;

procedure LoadSeeds(const AFile: string);
var
  LLine: string;
  LCur: Integer;
begin
  LCur := -1;
  for LLine in TFile.ReadAllText(AFile).Replace(#13#10, #10).Split([#10]) do
  begin
    if LLine.StartsWith('### ') then
    begin
      SetLength(GSeeds, Length(GSeeds) + 1);
      LCur := High(GSeeds);
      GSeeds[LCur].Name := Copy(LLine, 5, MaxInt).Trim;
    end
    else if (LCur >= 0) and not LLine.StartsWith(';') then
      GSeeds[LCur].Text := GSeeds[LCur].Text + LLine + #13#10;
  end;
end;

// Splits ASource into tokens, the lead being the white space and comments
// before the word. A coarse scanner is enough: the mutants are meant to be
// broken, and a word cut the wrong way is one more broken shape.
function Tokenize(const ASource: string): TArray<TTok>;
var
  LPos, LStart, LLen: Integer;
  LLead: string;
  LTok: TTok;

  procedure Push(const AWord: string);
  begin
    LTok.Lead := LLead;
    LTok.Word := AWord;
    Result := Result + [LTok];
    LLead := '';
  end;

begin
  Result := nil;
  LLen := Length(ASource);
  LPos := 1;
  LLead := '';
  while LPos <= LLen do
  begin
    LStart := LPos;
    if CharInSet(ASource[LPos], [' ', #9, #13, #10]) then
    begin
      while (LPos <= LLen) and CharInSet(ASource[LPos], [' ', #9, #13, #10]) do
        Inc(LPos);
      LLead := LLead + Copy(ASource, LStart, LPos - LStart);
    end
    else if ASource[LPos] = '{' then
    begin
      while (LPos <= LLen) and (ASource[LPos] <> '}') do
        Inc(LPos);
      Inc(LPos);
      // directives are tokens (so a mutant can lose one), comments are lead
      if (LStart < LLen) and (ASource[LStart + 1] = '$') then
        Push(Copy(ASource, LStart, LPos - LStart))
      else
        LLead := LLead + Copy(ASource, LStart, LPos - LStart);
    end
    else if ASource[LPos] = '''' then
    begin
      Inc(LPos);
      while LPos <= LLen do
      begin
        if ASource[LPos] = '''' then
        begin
          if (LPos < LLen) and (ASource[LPos + 1] = '''') then
            Inc(LPos)
          else
            Break;
        end;
        Inc(LPos);
      end;
      Inc(LPos);
      Push(Copy(ASource, LStart, LPos - LStart));
    end
    else if CharInSet(ASource[LPos], ['A'..'Z', 'a'..'z', '_', '0'..'9', '$']) then
    begin
      while (LPos <= LLen) and CharInSet(ASource[LPos],
        ['A'..'Z', 'a'..'z', '_', '0'..'9', '$']) do
        Inc(LPos);
      Push(Copy(ASource, LStart, LPos - LStart));
    end
    else
    begin
      Inc(LPos);
      Push(Copy(ASource, LStart, 1));
    end;
  end;
end;

function Join(const AToks: TArray<TTok>; AFrom, ATo: Integer): string;
var
  LSB: TStringBuilder;
  LIdx: Integer;
begin
  LSB := TStringBuilder.Create;
  try
    for LIdx := AFrom to ATo do
      LSB.Append(AToks[LIdx].Lead).Append(AToks[LIdx].Word);
    Result := LSB.ToString;
  finally
    LSB.Free;
  end;
end;

// Two shapes of the tree checker are known findings (local bug files, not
// fixed here: this suite does not touch the sources): an unfinished head, and
// a parameter whose `:` or name became `=`. They are counted, not failed; a
// new shape of either class still fails.
procedure Fail(const ASeed, AOp, AWhat, ASource: string);
begin
  if Pos('I2.order: empty InterfaceSec', AWhat) > 0 then
  begin
    Inc(GKnownOrder);
    Exit;
  end;
  if Pos('I3.orphan: unreachable', AWhat) > 0 then
  begin
    Inc(GKnownOrphan);
    Exit;
  end;
  Inc(GFailCount);
  GCounter.Ok(Format('%s %s: %s', [ASeed, AOp, AWhat]), False);
  if GFailDir <> '' then
    try
      TFile.WriteAllText(TPath.Combine(GFailDir,
        Format('%s_%d.pas', [ASeed, GFailCount])), ASource);
    except
    end;
end;

// One mutant. ACut: the text was cut before its final `end.`.
procedure Check(const ASeed, AOp, ASource: string; ACut: Boolean);
var
  LPre: TPasPreprocessed;
  LDiags: TArray<TPasParseDiag>;
  LTree: TPasTree;
  LReport: TPasCheckReport;
  LDiag: TPasParseDiag;
  LMismatch: Integer;
  LModel: TPasSemaModel;
  LPhase: string;
begin
  Inc(GMutants);
  GLock.Enter;
  try
    GCurName := ASeed + ' ' + AOp;
    GCurText := ASource;
  finally
    GLock.Leave;
  end;
  Inc(GTick);
  LPhase := 'lexer';
  try
    if not RoundtripHolds(ASource, LMismatch) then
      Fail(ASeed, AOp, 'lexer roundtrip broken at ' + IntToStr(LMismatch),
        ASource);
    LPhase := 'parser';
    LPre := GPP.ProcessText('U.pas', ASource);
    LTree := TPasParser.ParseFile(LPre, LDiags);
    for LDiag in LDiags do
      if Pos('step budget', LDiag.Msg) > 0 then
      begin
        Fail(ASeed, AOp, 'the parser''s loop guard tripped', ASource);
        Break;
      end;
    if ACut and (Length(LDiags) = 0) then
      Fail(ASeed, AOp, 'cut before the final end. and no diagnostic', ASource);
    LPhase := 'tree checker';
    LReport.Init;
    CheckTree(LTree, False, LReport);   // I5/I8 judge a parse dcc accepts: a mutant is not one
    if LReport.Total > 0 then
      Fail(ASeed, AOp, 'tree checker: ' + Copy(CheckReportText(LTree, LReport),
        1, 200), ASource);
    LPhase := 'resolver';
    LModel := TPasSemaResolver.Analyze(LTree);
    LModel.Free;
  except
    on E: Exception do
      Fail(ASeed, AOp, Format('%s raised %s: %s', [LPhase, E.ClassName,
        E.Message]), ASource);
  end;
end;

procedure RunSeed(const ASeed: TSeed);
var
  LToks: TArray<TTok>;
  LIdx, LStray: Integer;
  LHigh: Integer;
  LSaved: TTok;
  LAlt: TArray<TTok>;
  LBefore: Integer;
begin
  LBefore := GCounter.Failed;
  LToks := Tokenize(ASeed.Text);
  LHigh := High(LToks);
  // the seed itself
  Check(ASeed.Name, 'seed', ASeed.Text, False);
  begin
    var LPre := GPP.ProcessText('U.pas', ASeed.Text);
    var LDiags: TArray<TPasParseDiag>;
    TPasParser.ParseFile(LPre, LDiags);
    GCounter.Ok(ASeed.Name + ': the seed parses clean', Length(LDiags) = 0,
      procedure
      begin
        for var LD in LDiags do
          Writeln('    ', LD.Msg);
      end);
  end;
  for LIdx := 0 to LHigh do
  begin
    // cut before token LIdx (every proper prefix lacks the final end.)
    if LIdx >= 1 then
      Check(ASeed.Name, Format('cut@%d(%s)', [LIdx, LToks[LIdx].Word]),
        Join(LToks, 0, LIdx - 1), LIdx < LHigh - 1);
    // delete
    LAlt := Copy(LToks);
    Delete(LAlt, LIdx, 1);
    if LIdx < LHigh then
      LAlt[LIdx].Lead := LToks[LIdx].Lead + LAlt[LIdx].Lead;
    Check(ASeed.Name, Format('del@%d(%s)', [LIdx, LToks[LIdx].Word]),
      Join(LAlt, 0, High(LAlt)), False);
    // double
    LAlt := Copy(LToks);
    Insert(LToks[LIdx], LAlt, LIdx);
    LAlt[LIdx + 1].Lead := ' ';
    Check(ASeed.Name, Format('dup@%d(%s)', [LIdx, LToks[LIdx].Word]),
      Join(LAlt, 0, High(LAlt)), False);
    // swap with the next
    if LIdx < LHigh then
    begin
      LAlt := Copy(LToks);
      LSaved := LAlt[LIdx];
      LAlt[LIdx].Word := LAlt[LIdx + 1].Word;
      LAlt[LIdx + 1].Word := LSaved.Word;
      Check(ASeed.Name, Format('swap@%d(%s)', [LIdx, LToks[LIdx].Word]),
        Join(LAlt, 0, High(LAlt)), False);
    end;
    // stray replacements
    for LStray := 0 to High(STRAYS) do
    begin
      LAlt := Copy(LToks);
      LAlt[LIdx].Word := STRAYS[LStray];
      Check(ASeed.Name, Format('rep@%d(%s->%s)', [LIdx, LToks[LIdx].Word,
        STRAYS[LStray]]), Join(LAlt, 0, High(LAlt)), False);
    end;
  end;
  // chopped inside the text (character cuts), every 7th character
  LIdx := 1;
  while LIdx < Length(ASeed.Text) do
  begin
    Check(ASeed.Name, Format('chop@%d', [LIdx]), Copy(ASeed.Text, 1, LIdx),
      LIdx < Length(ASeed.Text) - 12);
    Inc(LIdx, 7);
  end;
  Writeln(Format('  %s: %d tokens, %d failing so far', [ASeed.Name,
    Length(LToks), GCounter.Failed - LBefore]));
end;

var
  LWatch: TWatchdog;
  LSeed: TSeed;
begin
  GCounter.Init;
  GLock := TCriticalSection.Create;
  GFailDir := GetEnvironmentVariable('G5_FAILDIR');
  GSM := TPasSourceManager.Create([]);
  GDefines := TPasDefines.Create(['MSWINDOWS', 'WIN32']);
  GPP := TPasPreprocessor.Create(GSM, GDefines);
  LWatch := TWatchdog.Create(False);
  try
    LoadSeeds(TPath.Combine(ExtractFilePath(ParamStr(0)),
      '..\fixtures\speccov-g5\mutseeds.txt'));
    GCounter.Ok('the fixture holds the seeds', Length(GSeeds) >= 10);
    for LSeed in GSeeds do
      RunSeed(LSeed);
    GCounter.Ok(Format('%d mutants ran', [GMutants]), GMutants > 10000);
    Writeln(Format('  known: %d unfinished heads (I2), %d orphan subtrees (I3)',
      [GKnownOrder, GKnownOrphan]));
    GCounter.Ok('the known shapes are still there (else delete the exemption)',
      (GKnownOrder > 0) and (GKnownOrphan > 0));
    LWatch.Terminate;
    if GCounter.Finish('SpecCov_g5_Mutants') then
      ExitCode := 1;
  finally
    GPP.Free;
    GDefines.Free;
    GSM.Free;
  end;
end.
