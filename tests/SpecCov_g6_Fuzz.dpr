program SpecCov_g6_Fuzz;

{
  Spec coverage, group g6 - chapters 15 (class mechanics, helpers), 16
  (generics) and 17 (anonymous methods): broken code.

  Every program of fixtures\speccov-g6\sema.txt (the chapter's probes, valid
  and invalid) and a few written here is cut up token by token: truncated at
  every token, a token deleted, a token doubled, a keyword or a punctuation
  mark of the chapters' vocabulary inserted, two neighbours swapped. For each
  the parser must

    - return (the watchdog of SpecCovKit ends the run and prints the text
      when one parse takes more than 20 s - a hang),
    - raise nothing,
    - report a diagnostic when the text is a truncation of a program that
      ends in `end.` (it cannot be complete),
    - build a tree that the tree checker (PasTree.Ast.Check) accepts as valid
      when no diagnostic was reported, and as a recovery tree otherwise. A
      finding of a filed defect is counted against its exemption in
      fixtures\speccov-g6\exempt-fuzz.txt, and each exemption must still be
      met. A longer hunt (G6FUZZROUNDS, G6FUZZSEED) also loads
      exempt-fuzz-long.txt: the defects only its extra mutants reach.

  The mutations are deterministic (a fixed pseudo-random sequence), so a
  failure names a text that reproduces. Deep nesting - generics, anonymous
  methods, parentheses, blocks - is run at depths a real unit never reaches.
}

{$APPTYPE CONSOLE}

uses
  Winapi.Windows,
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
  PasTree.TestKit in 'PasTree.TestKit.pas',
  SpecCovKit in 'SpecCovKit.pas';

const
  // What the mutations insert: the words and marks of 15, 16 and 17.
  INSERTS: array[0..47] of string = (
    'class', 'helper', 'for', 'of', 'type', 'reference', 'to', 'static',
    'threadvar', 'var', 'const', 'record', 'constructor', 'destructor',
    'unmanaged', 'procedure', 'function', 'begin', 'end', 'override',
    'virtual', 'abstract', 'overload', 'property', 'read', 'interface',
    'object', 'packed', 'private', 'strict', 'inline', 'stdcall',
    '<', '>', '>>', '>=', '(', ')', '[', ']', ';', ',', ':', '=', '.', '..',
    '^', 'asm');

var
  GExempt: TSpecExemptions;
  GInput: string;          // the probe now mutated: the exemptions' input
  GCounter: TPasSuiteCounter;
  GPP: TPasPreprocessor;
  GSM: TPasSourceManager;
  GDefines: TPasDefines;
  GSeed: Cardinal = 12345;
  GRounds: Integer = 40;   // G6FUZZROUNDS / G6FUZZSEED: a longer hunt
  GParses: Integer;
  GFails: Integer;

function Rnd(AMax: Integer): Integer;
begin
  GSeed := Cardinal((UInt64(GSeed) * 1103515245 + 12345) and $FFFFFFFF);
  Result := Integer((GSeed shr 8) mod Cardinal(AMax));
end;

// Lexemes of a program text, comments dropped, blanks kept apart.
function Lexemes(const AText: string): TArray<string>;
var
  LList: TList<string>;
  LIdx, LStart: Integer;
  LCh: Char;
begin
  LList := TList<string>.Create;
  try
    LIdx := 1;
    while LIdx <= Length(AText) do
    begin
      LCh := AText[LIdx];
      if LCh <= ' ' then
        Inc(LIdx)
      else if (LCh = '/') and (LIdx < Length(AText)) and
              (AText[LIdx + 1] = '/') then
      begin
        while (LIdx <= Length(AText)) and (AText[LIdx] <> #10) do
          Inc(LIdx);
      end
      else if LCh = '{' then
      begin
        while (LIdx <= Length(AText)) and (AText[LIdx] <> '}') do
          Inc(LIdx);
        Inc(LIdx);
      end
      else if LCh = '''' then
      begin
        LStart := LIdx;
        Inc(LIdx);
        while (LIdx <= Length(AText)) and (AText[LIdx] <> '''') do
          Inc(LIdx);
        Inc(LIdx);
        LList.Add(Copy(AText, LStart, LIdx - LStart));
      end
      else if CharInSet(LCh, ['A'..'Z', 'a'..'z', '0'..'9', '_']) then
      begin
        LStart := LIdx;
        while (LIdx <= Length(AText)) and
              CharInSet(AText[LIdx], ['A'..'Z', 'a'..'z', '0'..'9', '_']) do
          Inc(LIdx);
        LList.Add(Copy(AText, LStart, LIdx - LStart));
      end
      else if (LIdx < Length(AText)) and
              ((Copy(AText, LIdx, 2) = ':=') or (Copy(AText, LIdx, 2) = '<>') or
               (Copy(AText, LIdx, 2) = '<=') or (Copy(AText, LIdx, 2) = '>=') or
               (Copy(AText, LIdx, 2) = '..')) then
      begin
        LList.Add(Copy(AText, LIdx, 2));
        Inc(LIdx, 2);
      end
      else
      begin
        LList.Add(LCh);
        Inc(LIdx);
      end;
    end;
    Result := LList.ToArray;
  finally
    LList.Free;
  end;
end;

function Join(const ALex: TArray<string>; AFrom, ATo: Integer): string;
var
  LIdx: Integer;
begin
  Result := '';
  for LIdx := AFrom to ATo do
    Result := Result + ALex[LIdx] + ' ';
end;

// Whether two `;` stand with nothing but blanks between them.
function DoubleSemi(const AText: string): Boolean;
var
  LIdx: Integer;
  LSeen: Boolean;
begin
  LSeen := False;
  for LIdx := 1 to Length(AText) do
    if AText[LIdx] = ';' then
    begin
      if LSeen then
        Exit(True);
      LSeen := True;
    end
    else if AText[LIdx] > ' ' then
      LSeen := False;
  Result := False;
end;

// One parse. AMustDiag: the text cannot be complete. Returns the failure.
function ParseOne(const AText: string; AMustDiag: Boolean): string;
var
  LPre: TPasPreprocessed;
  LDiags: TArray<TPasParseDiag>;
  LTree: TPasTree;
  LReport: TPasCheckReport;
  LLine: string;
  LValid: Boolean;
begin
  Result := '';
  SpecWatch('a g6 mutant', AText);
  Inc(GParses);
  try
    LPre := GPP.ProcessText('fuzz.pas', AText);
    LTree := TPasParser.ParseFile(LPre, LDiags);
    if AMustDiag and (Length(LDiags) = 0) then
      Exit('no diagnostic for a text that cannot be complete');
    // A doubled `;` between declarations is the filed B01 (dcc: E2029, the
    // parser says nothing). Such a text is counted against its exemption
    // (a doubled `;` in a statement list, which is valid, is counted with
    // it) and its tree judged as a recovery tree, not as a clean one.
    LValid := Length(LDiags) = 0;
    if LValid and DoubleSemi(AText) then
    begin
      if not GExempt.Match(GInput, 'B01: a doubled `;` parsed without a diagnostic') then
        Exit('a doubled `;` parsed without a diagnostic');
      LValid := False;
    end;
    LReport.Init;
    CheckTree(LTree, LValid, LReport);
    // every finding no exemption covers is a failure
    for LLine in CheckReportText(LTree, LReport).Split([sLineBreak],
      TStringSplitOptions.ExcludeEmpty) do
      if not GExempt.Match(GInput, LLine) then
        Result := Result + ' ' + LLine;
    if Result <> '' then
      Result := 'tree check (' + IntToStr(Length(LDiags)) + ' diags):' + Result;
  except
    on E: Exception do
      Result := 'raised ' + E.ClassName + ': ' + E.Message;
  end;
end;

procedure Report(const AWhat, AFail, AText: string);
begin
  Inc(GFails);
  Writeln('FAIL ', AWhat, ': ', AFail);
  if GetEnvironmentVariable('G6FUZZLOG') <> '' then
    TFile.AppendAllText(GetEnvironmentVariable('G6FUZZLOG'), '### ' + AWhat + #13#10 + AFail + #13#10 + AText + #13#10);
  if GFails <= 40 then
    Writeln('  text: ', StringReplace(Copy(AText, 1, 600), #13#10, ' ',
      [rfReplaceAll]));
  GCounter.Ok(AWhat, False);
end;

procedure FuzzProgram(const AName, AText: string);
var
  LLex, LMut: TArray<string>;
  LIdx, LLast, LRound: Integer;
  LFail, LText: string;
begin
  GInput := AName;
  LLex := Lexemes(AText);
  if Length(LLex) < 4 then
    Exit;
  LLast := High(LLex);
  // The program's own `end .` closes it: a cut before the last lexeme
  // (the dot) leaves it open.
  for LIdx := 1 to LLast - 1 do
  begin
    LText := Join(LLex, 0, LIdx - 1);
    LFail := ParseOne(LText, True);
    if LFail <> '' then
      Report(AName + ' cut at ' + IntToStr(LIdx), LFail, LText);
  end;
  LIdx := 0;
  while LIdx <= LLast do
  begin
    // the token deleted
    LText := Join(LLex, 0, LIdx - 1) + ' ' + Join(LLex, LIdx + 1, LLast);
    LFail := ParseOne(LText, False);
    if LFail <> '' then
      Report(AName + ' without ' + IntToStr(LIdx), LFail, LText);
    // the token doubled
    LText := Join(LLex, 0, LIdx) + ' ' + Join(LLex, LIdx, LLast);
    LFail := ParseOne(LText, False);
    if LFail <> '' then
      Report(AName + ' doubled ' + IntToStr(LIdx), LFail, LText);
    // the token and the next swapped
    if LIdx < LLast then
    begin
      LMut := Copy(LLex);
      LMut[LIdx] := LLex[LIdx + 1];
      LMut[LIdx + 1] := LLex[LIdx];
      LText := Join(LMut, 0, LLast);
      LFail := ParseOne(LText, False);
      if LFail <> '' then
        Report(AName + ' swapped ' + IntToStr(LIdx), LFail, LText);
    end;
    Inc(LIdx, 2);
  end;
  for LRound := 1 to GRounds do
  begin
    LIdx := Rnd(LLast + 1);
    LText := Join(LLex, 0, LIdx - 1) + ' ' + INSERTS[Rnd(Length(INSERTS))] +
      ' ' + Join(LLex, LIdx, LLast);
    LFail := ParseOne(LText, False);
    if LFail <> '' then
      Report(AName + ' insert at ' + IntToStr(LIdx), LFail, LText);
  end;
end;

// The probes of the sema fixture: every .dpr / .pas body.
procedure FuzzFixture(const AFile: string);
var
  LLine, LName, LText: string;
  LIsCode: Boolean;
  LCount: Integer;

  procedure Flush;
  begin
    if LIsCode and (LText <> '') then
    begin
      FuzzProgram(LName, LText);
      Inc(LCount);
    end;
    LText := '';
  end;

begin
  LText := '';
  LName := '';
  LIsCode := False;
  LCount := 0;
  for LLine in TFile.ReadAllText(AFile).Replace(#13#10, #10).Split([#10]) do
  begin
    if LLine.StartsWith('### ') then
    begin
      Flush;
      LName := Copy(LLine, 5, MaxInt).Trim;
      LIsCode := False;
    end
    else if LLine.StartsWith('@@ ') then
    begin
      Flush;
      LIsCode := SameText(ExtractFileExt(Trim(Copy(LLine, 4, MaxInt))), '.dpr') or
        SameText(ExtractFileExt(Trim(Copy(LLine, 4, MaxInt))), '.pas');
    end
    else if LLine.StartsWith('==') or LLine.StartsWith('=~') or
      LLine.StartsWith('!!') or LLine.StartsWith('=?') then
      Flush
    else if LIsCode then
      LText := LText + LLine + #13#10;
  end;
  Flush;
  GCounter.Ok(Format('fuzzed %d probe texts', [LCount]), LCount > 50);
end;

function Nest(const AOpen, AClose, AInner: string; ADepth: Integer): string;
var
  LIdx: Integer;
begin
  Result := AInner;
  for LIdx := 1 to ADepth do
    Result := AOpen + Result + AClose;
end;

procedure DeepNesting;
var
  LDepth: Integer;
  LText, LFail: string;
begin
  GInput := 'deep nesting';
  for LDepth in [50, 200, 800] do
  begin
    // generics inside generics
    LText := 'program P;' + #13#10 + 'type TG<T> = class end;' + #13#10 +
      'var V: ' + Nest('TG<', '>', 'Integer', LDepth) + ';' + #13#10 +
      'begin end.';
    LFail := ParseOne(LText, False);
    GCounter.Ok(Format('nested generics, depth %d %s', [LDepth, LFail]), LFail = '');
    // the same with the closers glued: >>>>
    LText := 'program P;' + #13#10 + 'type TG<T> = class end;' + #13#10 +
      'var V: ' + StringOfChar(' ', 0) + Nest('TG<', '', 'Integer', LDepth) +
      StringOfChar('>', LDepth) + ';' + #13#10 + 'begin end.';
    LFail := ParseOne(LText, False);
    GCounter.Ok(Format('nested generics with glued closers, depth %d %s',
      [LDepth, LFail]), LFail = '');
    // an unclosed list
    LText := 'program P;' + #13#10 + 'var V: ' +
      Nest('TG<', '', 'Integer', LDepth) + ';' + #13#10 + 'begin end.';
    LFail := ParseOne(LText, True);
    GCounter.Ok(Format('unclosed generics, depth %d %s', [LDepth, LFail]), LFail = '');
    // anonymous methods inside anonymous methods
    LText := 'program P;' + #13#10 + 'type R = reference to procedure;' + #13#10 +
      'var X: R;' + #13#10 + 'begin' + #13#10 + '  X := ' +
      Nest('procedure begin var Y: R; Y := ', '; end', 'procedure begin end',
      LDepth) + ';' + #13#10 + 'end.';
    LFail := ParseOne(LText, False);
    GCounter.Ok(Format('nested anonymous methods, depth %d %s', [LDepth, LFail]),
      LFail = '');
    // an anonymous method as the argument of a call as an argument ...
    LText := 'program P;' + #13#10 + 'begin' + #13#10 + '  ' +
      Nest('F(procedure begin ', ' end)', 'F(1)', LDepth) + ';' + #13#10 + 'end.';
    LFail := ParseOne(LText, False);
    GCounter.Ok(Format('anonymous methods as nested arguments, depth %d %s',
      [LDepth, LFail]), LFail = '');
    // never closed
    LText := 'program P;' + #13#10 + 'begin' + #13#10 + '  X := ' +
      Nest('procedure begin ', '', 'procedure', LDepth) + ';' + #13#10;
    LFail := ParseOne(LText, True);
    GCounter.Ok(Format('unclosed anonymous methods, depth %d %s', [LDepth, LFail]),
      LFail = '');
    // reference to reference to ...
    LText := 'program P;' + #13#10 + 'type T = ' +
      Nest('reference to function: ', '', 'Integer', LDepth) + ';' + #13#10 +
      'begin end.';
    LFail := ParseOne(LText, False);
    GCounter.Ok(Format('reference to function: reference to ..., depth %d %s',
      [LDepth, LFail]), LFail = '');
    // nested class types with helpers
    LText := 'program P;' + #13#10 + 'type T = class ' +
      Nest('type N = class helper for TObject ', ' end;', '', LDepth) +
      ' end;' + #13#10 + 'begin end.';
    LFail := ParseOne(LText, False);
    GCounter.Ok(Format('nested helpers, depth %d %s', [LDepth, LFail]), LFail = '');
    // class of class of ...
    LText := 'program P;' + #13#10 + 'type T = ' +
      Nest('class of ', '', 'TObject', LDepth) + ';' + #13#10 + 'begin end.';
    LFail := ParseOne(LText, False);
    GCounter.Ok(Format('class of class of ..., depth %d %s', [LDepth, LFail]), LFail = '');
    // type of type of ...
    LText := 'program P;' + #13#10 + 'type T = ' +
      Nest('type of ', '', 'TObject', LDepth) + ';' + #13#10 + 'begin end.';
    LFail := ParseOne(LText, False);
    GCounter.Ok(Format('type of type of ..., depth %d %s', [LDepth, LFail]), LFail = '');
    // a constraint list as long as the depth
    LText := 'program P;' + #13#10 + 'type TG<T: ' +
      StringReplace(StringOfChar('!', LDepth), '!', 'class, ', [rfReplaceAll]) +
      'constructor> = class end;' + #13#10 + 'begin end.';
    LFail := ParseOne(LText, False);
    GCounter.Ok(Format('a long constraint list, %d %s', [LDepth, LFail]),
      LFail = '');
    // a long parameter list of one generic
    LText := 'program P;' + #13#10 + 'type TG<' +
      StringReplace(StringOfChar('!', LDepth), '!', 'T1, ', [rfReplaceAll]) +
      'Tn> = class end;' + #13#10 + 'begin end.';
    LFail := ParseOne(LText, False);
    GCounter.Ok(Format('a long type parameter list, %d %s', [LDepth, LFail]),
      LFail = '');
  end;
end;

procedure Odd;
const
  TEXTS: array[0..23] of string = (
    '', 'class', 'class of', 'type of', 'reference to', '<', '>', '<>', '<T>',
    'type TG<', 'type TG<T', 'type TG<T:', 'type TG<T: class,', 'type T = class helper',
    'type T = class helper for', 'type T = record helper for Integer', 'type T = reference to',
    'type T = reference to function: ', 'var X := procedure', 'begin X := function(',
    'begin X := procedure begin', 'type T = class class', 'type T = class class var',
    'type T = class class threadvar X');
var
  LIdx: Integer;
  LFail: string;
  LText: string;
begin
  GInput := 'odd text';
  for LIdx := 0 to High(TEXTS) do
  begin
    for LText in ['program P;' + #13#10 + TEXTS[LIdx],
                  'unit U; interface ' + TEXTS[LIdx],
                  'unit U; interface type ' + TEXTS[LIdx] + ' implementation end.',
                  TEXTS[LIdx]] do
    begin
      LFail := ParseOne(LText, False);
      GCounter.Ok(Format('odd text %d: %s', [LIdx, LFail]), LFail = '');
    end;
  end;
end;

var
  GStart: Cardinal;
begin
  GCounter.Init;
  GRounds := StrToIntDef(GetEnvironmentVariable('G6FUZZROUNDS'), 40);
  GSeed := Cardinal(StrToIntDef(GetEnvironmentVariable('G6FUZZSEED'), 12345));
  GSM := TPasSourceManager.Create([]);
  GDefines := TPasDefines.Create(['MSWINDOWS', 'WIN64']);
  GPP := TPasPreprocessor.Create(GSM, GDefines);
  GExempt := TSpecExemptions.Create;
  SpecWatchStart('SpecCov_g6_Fuzz', 20, 5000);
  GStart := GetTickCount;
  try
    try
      GExempt.Load(SpecFixture('speccov-g6\exempt-fuzz.txt'));
      // a longer hunt meets the defects a different number of times: the
      // lines filter, nothing is counted
      if (GRounds <> 40) or (GSeed <> 12345) then
      begin
        GExempt.Strict := False;
        GExempt.Load(SpecFixture('speccov-g6\exempt-fuzz-long.txt'));
      end;
      FuzzFixture(SpecFixture('speccov-g6\sema.txt'));
      DeepNesting;
      Odd;
      GExempt.Finish(GCounter);
    except
      on E: Exception do
      begin
        Writeln('EXCEPTION ', E.ClassName, ': ', E.Message);
        GCounter.Ok('no exception', False);
      end;
    end;
    Writeln(Format('%d parses, %d failures, %d ms', [GParses, GFails,
      GetTickCount - GStart]));
  finally
    SpecWatchStop;
    GExempt.Free;
    GPP.Free;
    GDefines.Free;
    GSM.Free;
  end;
  SpecWatchFinish(GCounter);
  if GCounter.Finish('SpecCov_g6_Fuzz') then
    ExitCode := 1;
end.
