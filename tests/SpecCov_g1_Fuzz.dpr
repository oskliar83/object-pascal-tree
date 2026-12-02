program SpecCov_g1_Fuzz;

{ Spec coverage, group g1: broken-code resilience of the lexer, the
  preprocessor and the parser over chapter 01 / appendix B shapes.

  Seeds are valid modules (a program, a unit, a library, conditional
  compilation, every literal form of appendix B). Every seed is then broken
  mechanically:
  - cut at EVERY character offset (a prefix of a module is never a whole
    module: the final dot is missing, so the run must report a diagnostic);
  - one token deleted, duplicated, swapped with its neighbour, or replaced
    by a stray token (a semicolon, end, begin, a parenthesis, a quote, a
    comment or directive opener or closer, a dot, ...).
  The properties, none of which is PasTree's output: nothing raises, the
  run finishes (a mutant that takes more than 10 s is a hang and ends the
  process), the lexer is full-fidelity (every token's text concatenated is
  the source, B.1: malformed input included), a proper prefix reports a
  diagnostic, and the tree can be dumped. }

{$APPTYPE CONSOLE}

uses
  Winapi.Windows,
  System.SysUtils,
  System.Classes,
  System.SyncObjs,
  System.IOUtils,
  System.Generics.Collections,
  PasTree.Types,
  PasTree.Lexer,
  PasTree.SourceManager,
  PasTree.Preprocessor,
  PasTree.Platforms,
  PasTree.Ast,
  PasTree.Parser,
  PasTree.Sema.Diagnostics,
  PasTree.Sema.Model,
  PasTree.Sema.Project,
  PasTree.TestKit;

const
  SEEDS: array[0..15] of string = (
    // program: heading, uses, declarations, statements
    'program P(Input, Output);'#13#10 +
    'uses System.SysUtils, System.Classes;'#13#10 +
    'const C = 1; S = ''it''''s'' + #13#10;'#13#10 +
    'type TE = (a, b, c); TR = record X: Integer; end;'#13#10 +
    'var V: Integer;'#13#10 +
    'procedure Q(I: Integer); begin if I > 0 then V := I else V := 0; end;'#13#10 +
    'begin'#13#10 +
    '  for V := 1 to 3 do Q(V);'#13#10 +
    '  try Q(1); finally V := 0; end;'#13#10 +
    'end.'#13#10,
    // program: no heading, no main block
    'uses System.SysUtils;'#13#10'var X: Integer;'#13#10'end.'#13#10,
    // unit with both sections, initialization, finalization
    'unit U;'#13#10'interface'#13#10'uses System.SysUtils;'#13#10 +
    'const C = 1;'#13#10'type T = class procedure M; end;'#13#10 +
    'var V: Integer;'#13#10'procedure P;'#13#10'implementation'#13#10 +
    'uses System.Classes;'#13#10'procedure T.M; begin V := C; end;'#13#10 +
    'procedure P; begin end;'#13#10'initialization V := 1;'#13#10 +
    'finalization V := 0;'#13#10'end.'#13#10,
    // library with exports
    'library L;'#13#10'procedure Q; begin end;'#13#10'procedure R; begin end;'#13#10 +
    'exports Q index 3 name ''a'' resident, R name ''b'';'#13#10'begin end.'#13#10,
    // conditional compilation of every kind
    'program P;'#13#10'{$DEFINE X}'#13#10'{$IFDEF X}const A = 1;{$ELSEIF Defined(Y)}' +
    'const A = 2;{$ELSE}const A = 3;{$IFEND}'#13#10 +
    '{$IFOPT R+}const B = 1;{$ENDIF}'#13#10 +
    '{$IF (SizeOf(Pointer) = 8) and not Declared(Z)}const D = 4;{$ENDIF}'#13#10 +
    '{$IFNDEF Q}{$UNDEF X}{$ENDIF}'#13#10'begin end.'#13#10,
    // directives: switches, pushopt, message, warn, legacyifend
    'program P;'#13#10'{$R+,Q-}{$PUSHOPT}{$LEGACYIFEND ON}{$WARN SYMBOL_PLATFORM OFF}'#13#10 +
    '{$MESSAGE HINT ''x''}{$POPOPT}'#13#10'{$I+}{$ALIGN 4}{$SCOPEDENUMS ON}'#13#10 +
    'begin end.'#13#10,
    // comments of every kind and whitespace oddities
    'program P; // line'#13#10'{ brace (* inside *) } (* paren { inside } *)'#13#10 +
    '/// doc'#13#10'begin (*$R+*) end.'#13#10,
    // numeric literals
    'program P;'#13#10'const A = 1_000; B = $FF_FF; C = %1010; D = 1.5e+10; ' +
    'E = 100.; F = 1e1_0; G = &1;'#13#10'type T = array(.0..3.) of Byte;'#13#10 +
    'begin end.'#13#10,
    // strings, control characters, caret characters
    'program P;'#13#10'const A = ''a''#13#10''b''; B = #$41#66^M^[; C = ''''''''; ' +
    'D = ''x''^M''y'';'#13#10'begin end.'#13#10,
    // multiline strings
    'program P;'#13#10'const S ='#13#10'  '#39#39#39#13#10'  abc'#13#10'    def'#13#10 +
    '  '#39#39#39';'#13#10'{$TEXTBLOCK LF}'#13#10'begin end.'#13#10,
    // classes, interfaces, generics, properties, attributes
    'unit U;'#13#10'interface'#13#10'type'#13#10 +
    '  IA = interface [''{00000000-0000-0000-0000-000000000001}''] procedure M; end;'#13#10 +
    '  TG<T: class> = class(TObject, IA)'#13#10'  private FX: T;'#13#10 +
    '  public property X: T read FX write FX; procedure M; virtual; abstract;'#13#10 +
    '  end;'#13#10'implementation'#13#10'end.'#13#10,
    // inline variables, anonymous methods, case, with, goto, labels
    'program P;'#13#10'label L1;'#13#10'type TProc = reference to procedure(A: Integer);'#13#10 +
    'var F: TProc;'#13#10'begin'#13#10'  var X := 1;'#13#10 +
    '  F := procedure(A: Integer) begin X := A; end;'#13#10 +
    '  case X of 1: ; 2, 3: X := 0; else X := 1; end;'#13#10 +
    '  L1: if X > 0 then goto L1;'#13#10'end.'#13#10,
    // asm and inline
    'program P;'#13#10'function F(A: Integer): Integer;'#13#10'asm'#13#10 +
    '  mov eax, ecx'#13#10'  add eax, 1'#13#10'end;'#13#10'begin end.'#13#10,
    // records with variant parts, sets, arrays, pointers, packed
    'program P;'#13#10'type'#13#10'  TR = packed record case Integer of'#13#10 +
    '    0: (A: Byte); 1: (B: Word; C: ^Integer);'#13#10'  end;'#13#10 +
    '  TS = set of 0..7;'#13#10'  TA = array[0..1, 1..2] of TS;'#13#10 +
    'begin end.'#13#10,
    // uses with in-clauses and dotted names, resourcestring, threadvar, exports in a unit
    'unit U;'#13#10'interface'#13#10'uses Ns.Sub in ''Ns.Sub.pas'', System.SysUtils;'#13#10 +
    'resourcestring RS = ''x'';'#13#10'threadvar TV: Integer;'#13#10 +
    'procedure Q;'#13#10'exports Q;'#13#10'implementation'#13#10 +
    'procedure Q; begin end;'#13#10'end.'#13#10,
    // identifiers: escapes, keywords, non-ASCII
    'program P;'#13#10'var &begin, &type: Integer; Ab, AB2: Integer;'#13#10 +
    'begin &begin := 1; &type := &begin; end.'#13#10);

  STRAYS: array[0..13] of string = (';', 'end', 'begin', '(', ')', '''', '{',
    '}', '(*', '{$IFDEF X}', '{$ENDIF}', '#', '.', '..');

  HANG_MS = 10000;

var
  GCounter: TPasSuiteCounter;
  GPP: TPasPreprocessor;
  GMutants: Integer;
  GWorkDir: string;

// Runs one mutant on a worker thread; on a timeout the process ends here -
// a hung parse cannot be given back.
procedure RunMutant(const AWhat, ASource: string; AProperPrefix: Boolean);
var
  LDone: TEvent;
  LErr: string;
  LDiagCount: Integer;
  LThread: TThread;
  LMismatch: Integer;
  LWithSema: Boolean;
begin
  Inc(GMutants);
  // the semantic phase on every fourth mutant (it is the dearer one)
  LWithSema := GMutants mod 4 = 0;
  LDone := TEvent.Create;
  LErr := '';
  LDiagCount := 0;
  LMismatch := -1;
  try
    LThread := TThread.CreateAnonymousThread(
      procedure
      var
        LPre: TPasPreprocessed;
        LDiags: TArray<TPasParseDiag>;
        LTree: TPasTree;
        LDump: string;
        LProj: TPasSemaProject;
        LPath: string;
      begin
        try
          if not RoundtripHolds(ASource, LMismatch) then
            LErr := 'lexer roundtrip broken at ' + IntToStr(LMismatch);
          LPre := GPP.ProcessText('mut.pas', ASource);
          LTree := TPasParser.ParseFile(LPre, LDiags);
          LDump := LTree.Dump(0);
          LDiagCount := Length(LDiags) + Length(LPre.Diagnostics) +
            Length(LPre.Files[0].Diagnostics);
          if LDump = '' then
            LErr := 'empty dump';
          if LWithSema then
          begin
            LPath := TPath.Combine(GWorkDir, 'Mut.pas');
            TFile.WriteAllText(LPath, ASource, TEncoding.UTF8);
            LProj := TPasSemaProject.Create(pfWin64, [GWorkDir], []);
            try
              LProj.AnalyzeFile(LPath);
            finally
              LProj.Free;
            end;
          end;
        except
          on E: Exception do
            LErr := 'raised ' + E.ClassName + ': ' + E.Message;
        end;
        LDone.SetEvent;
      end);
    LThread.FreeOnTerminate := True;
    LThread.Start;
    if LDone.WaitFor(HANG_MS) <> wrSignaled then
    begin
      Writeln('HANG (> ', HANG_MS, ' ms): ', AWhat);
      Writeln(ASource);
      Halt(2);
    end;
  finally
    LDone.Free;
  end;
  if LErr <> '' then
    GCounter.Ok(AWhat + ': ' + LErr + sLineBreak + ASource, False)
  else if AProperPrefix and (LDiagCount = 0) then
    GCounter.Ok(AWhat + ': a proper prefix of a module reported nothing' +
      sLineBreak + ASource, False)
  else
    GCounter.Ok(AWhat, True);
end;

// Token boundaries of ASource (start offsets of every non-trivia token).
function TokenStarts(const ASource: string): TArray<TPasToken>;
var
  LStream: TPasTokenStream;
  LIdx: Integer;
  LList: TList<TPasToken>;
begin
  LStream := TPasLexer.Tokenize(ASource);
  LList := TList<TPasToken>.Create;
  try
    for LIdx := 0 to High(LStream.Tokens) do
      if not (LStream.Tokens[LIdx].Kind in [tkWhitespace, tkCommentLine,
        tkCommentBrace, tkCommentParen, tkEndOfFile]) then
        LList.Add(LStream.Tokens[LIdx]);
    Result := LList.ToArray;
  finally
    LList.Free;
  end;
end;

procedure FuzzSeed(ASeedNo: Integer; const ASeed: string);
var
  LToks: TArray<TPasToken>;
  LIdx, LStray: Integer;
  LTok, LNext: TPasToken;
  LText, LNextText: string;
  LName: string;
begin
  LName := 'seed ' + IntToStr(ASeedNo);
  // the seed itself is a clean module: no raise, no hang
  RunMutant(LName + ' whole', ASeed, False);
  // a proper prefix at every character offset
  // (the seed ends in end, a dot and a CR LF: the last proper prefix stops
  // before the dot)
  for LIdx := 0 to Length(ASeed) - 4 do
    RunMutant(LName + ' cut at ' + IntToStr(LIdx), Copy(ASeed, 1, LIdx),
      Trim(Copy(ASeed, 1, LIdx)) <> '');
  LToks := TokenStarts(ASeed);
  for LIdx := 0 to High(LToks) do
  begin
    LTok := LToks[LIdx];
    LText := Copy(ASeed, LTok.Start + 1, LTok.Len);
    // deleted
    RunMutant(LName + ' delete token ' + IntToStr(LIdx),
      Copy(ASeed, 1, LTok.Start) + Copy(ASeed, LTok.Start + LTok.Len + 1,
        MaxInt), False);
    // duplicated
    RunMutant(LName + ' duplicate token ' + IntToStr(LIdx),
      Copy(ASeed, 1, LTok.Start + LTok.Len) + ' ' + LText +
      Copy(ASeed, LTok.Start + LTok.Len + 1, MaxInt), False);
    // swapped with the next token
    if LIdx < High(LToks) then
    begin
      LNext := LToks[LIdx + 1];
      LNextText := Copy(ASeed, LNext.Start + 1, LNext.Len);
      RunMutant(LName + ' swap tokens ' + IntToStr(LIdx),
        Copy(ASeed, 1, LTok.Start) + LNextText +
        Copy(ASeed, LTok.Start + LTok.Len + 1,
          LNext.Start - LTok.Start - LTok.Len) + LText +
        Copy(ASeed, LNext.Start + LNext.Len + 1, MaxInt), False);
    end;
    // replaced by a stray token
    for LStray := 0 to High(STRAYS) do
      RunMutant(LName + ' replace token ' + IntToStr(LIdx) + ' by ' +
        STRAYS[LStray],
        Copy(ASeed, 1, LTok.Start) + STRAYS[LStray] +
        Copy(ASeed, LTok.Start + LTok.Len + 1, MaxInt), False);
  end;
end;

var
  GSM: TPasSourceManager;
  GDefines: TPasDefines;
  LNo: Integer;
begin
  GCounter.Init;
  GWorkDir := TPath.Combine(TPath.GetTempPath, 'pastree_speccov_g1_fuzz');
  TDirectory.CreateDirectory(GWorkDir);
  GSM := TPasSourceManager.Create([]);
  GDefines := CreatePlatformDefines(pfWin64);
  GPP := TPasPreprocessor.Create(GSM, GDefines);
  try
    for LNo := 0 to High(SEEDS) do
      FuzzSeed(LNo, SEEDS[LNo]);
  finally
    GPP.Free;
    GDefines.Free;
    GSM.Free;
  end;
  TDirectory.Delete(GWorkDir, True);
  Writeln(Format('mutants: %d', [GMutants]));
  if GCounter.Finish('SpecCov_g1_Fuzz') then
    ExitCode := 1;
end.
