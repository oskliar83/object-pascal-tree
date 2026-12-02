program SpecCov_g1_Lex;

{ Spec coverage, group g1: the lexer's token stream for appendix B (B.2
  comments and directives, B.3 identifiers, B.5 numbers, B.6 strings and
  characters, B.7 punctuation). A case is a source and the kinds of its
  non-trivia tokens, joined by blanks (the TPasTokenKind name without its tk
  prefix; a `|` names the token's source text where the kind alone does not
  tell the case). The expectations are the spec's, read from the grammar and
  the notes of the section named in the case - not the lexer's own output.
  Every case also holds the full-fidelity property of B.1 (the token texts
  put together are the source) and, for the cases that say so, the number of
  lexer diagnostics. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.TypInfo,
  PasTree.Types,
  PasTree.Lexer,
  PasTree.TestKit;

type
  TCase = record
    Sec, Name, Source, Expected: string;
    Diags: Integer;   // lexer diagnostics; -1 = not checked
    Gap: Boolean;     // a filed gap (bugs 13): the case must still FAIL
  end;

const
  CASES: array[0..122] of TCase = (
    // ---- B.2.1 comments ----
    (Sec: 'B.2.1'; Name: 'line comment is trivia'; Source: 'a // b'#10'c'; Expected: 'Identifier Identifier'; Diags: 0),
    (Sec: 'B.2.1'; Name: 'brace comment'; Source: 'a { b } c'; Expected: 'Identifier Identifier'; Diags: 0),
    (Sec: 'B.2.1'; Name: 'paren-star comment'; Source: 'a (* b *) c'; Expected: 'Identifier Identifier'; Diags: 0),
    (Sec: 'B.2.1'; Name: 'comments do not nest, brace holds paren-star'; Source: 'a { (* } b'; Expected: 'Identifier Identifier'; Diags: 0),
    (Sec: 'B.2.1'; Name: 'comments do not nest, paren-star holds brace'; Source: 'a (* { *) b'; Expected: 'Identifier Identifier'; Diags: 0),
    (Sec: 'B.2.1'; Name: 'brace comment around a paren-star one'; Source: 'a { (* *) } b'; Expected: 'Identifier Identifier'; Diags: 0),
    (Sec: 'B.2.1'; Name: 'paren-star opener star is not shared with a closer'; Source: 'a (*) b *) c'; Expected: 'Identifier Identifier'; Diags: 0),
    (Sec: 'B.2.1'; Name: 'unclosed brace comment runs to the end'; Source: 'a { b c'; Expected: 'Identifier'; Diags: 1),
    (Sec: 'B.2.1'; Name: 'unclosed paren-star comment runs to the end'; Source: 'a (* b c'; Expected: 'Identifier'; Diags: 1),
    (Sec: 'B.2.1'; Name: 'stray closing brace is no comment'; Source: 'a } b'; Expected: 'Identifier Unknown Identifier'; Diags: 1),
    (Sec: 'B.2.1'; Name: 'stray star-paren is two tokens'; Source: 'a *) b'; Expected: 'Identifier Star RParen Identifier'; Diags: 0),
    (Sec: 'B.2.1'; Name: 'triple slash is a plain line comment'; Source: '/// x { y'#10'a'; Expected: 'Identifier'; Diags: 0),
    (Sec: 'B.2.1'; Name: 'brace-bang ends at the first brace'; Source: '{! a { b } c'; Expected: 'Identifier'; Diags: 0),
    (Sec: 'B.2.1'; Name: 'line comment ends at a lone CR'; Source: 'a // b'#13'c'; Expected: 'Identifier Identifier'; Diags: 0),
    (Sec: 'B.2.1'; Name: 'line comment ends at CR LF'; Source: 'a // b'#13#10'c'; Expected: 'Identifier Identifier'; Diags: 0),
    // ---- B.2.2 directives ----
    (Sec: 'B.2.2'; Name: 'brace dollar is a directive'; Source: '{$R+}'; Expected: 'Directive'; Diags: 0),
    (Sec: 'B.2.2'; Name: 'paren-star dollar is a directive'; Source: '(*$R+*)'; Expected: 'Directive'; Diags: 0),
    (Sec: 'B.2.2'; Name: 'dollar after a blank is a comment'; Source: '{ $R+}'; Expected: ''; Diags: 0),
    (Sec: 'B.2.2'; Name: 'unterminated directive'; Source: '{$R+'; Expected: 'Directive'; Diags: 1),
    // ---- B.1 / B.2 whitespace ----
    (Sec: 'B.2'; Name: 'control characters are whitespace'; Source: 'a'#3#2#18'b'; Expected: 'Identifier Identifier'; Diags: 0),
    (Sec: 'B.2'; Name: 'NUL is whitespace'; Source: 'a'#0'b'; Expected: 'Identifier Identifier'; Diags: 0),
    (Sec: 'B.2'; Name: 'form feed and vertical tab are whitespace'; Source: 'a'#12#11'b'; Expected: 'Identifier Identifier'; Diags: 0),
    (Sec: 'B.2'; Name: 'DEL is an illegal character'; Source: 'a'#127'b'; Expected: 'Identifier Unknown Identifier'; Diags: 1),
    (Sec: 'B.2'; Name: 'NBSP is an identifier character'; Source: 'a'#$00A0'b'; Expected: 'Identifier'; Diags: 0),
    (Sec: 'B.2'; Name: 'U+2028 is an identifier character'; Source: 'a'#$2028'b'; Expected: 'Identifier'; Diags: 0),
    // ---- B.3 identifiers ----
    (Sec: 'B.3'; Name: 'underscore starts a name'; Source: '_1'; Expected: 'Identifier'; Diags: 0),
    (Sec: 'B.3'; Name: 'digit does not start a name'; Source: '1a'; Expected: 'IntLiteral Identifier'; Diags: 0),
    (Sec: 'B.3'; Name: 'ampersand escapes a reserved word'; Source: '&begin'; Expected: 'Identifier'; Diags: 0),
    (Sec: 'B.3'; Name: 'a reserved word is a keyword'; Source: 'begin'; Expected: 'Begin'; Diags: 0),
    (Sec: 'B.3'; Name: 'a reserved word is case-insensitive'; Source: 'BeGiN'; Expected: 'Begin'; Diags: 0),
    (Sec: 'B.3'; Name: 'only the first ampersand escapes'; Source: '&&op_Equality'; Expected: 'Identifier'; Diags: 0),
    (Sec: 'B.3'; Name: 'three ampersands are still one name'; Source: '&&&op_Equality'; Expected: 'Identifier'; Diags: 0),
    (Sec: 'B.3'; Name: 'ampersand before a number'; Source: '&1'; Expected: 'IntLiteral'; Diags: 0),
    (Sec: 'B.3'; Name: 'ampersand alone'; Source: '& ;'; Expected: 'Unknown Semicolon'; Diags: 1),
    (Sec: 'B.3'; Name: 'non-ASCII letter'; Source: #$00E4#$00DF; Expected: 'Identifier'; Diags: 0),
    (Sec: 'B.3'; Name: 'em dash continues a name'; Source: 'a'#$2014'b'; Expected: 'Identifier'; Diags: 0),
    (Sec: 'B.3'; Name: 'combining mark continues a name'; Source: 'a'#$0301'b'; Expected: 'Identifier'; Diags: 0),
    // ---- B.4.2 directives are plain identifiers ----
    (Sec: 'B.4.2'; Name: 'a directive word is an identifier'; Source: 'virtual override overload'; Expected: 'Identifier Identifier Identifier'; Diags: 0),
    (Sec: 'B.4.1'; Name: 'string is reserved'; Source: 'string file'; Expected: 'String File'; Diags: 0),
    // ---- B.5.1 integers ----
    (Sec: 'B.5.1'; Name: 'decimal'; Source: '123'; Expected: 'IntLiteral'; Diags: 0),
    (Sec: 'B.5.1'; Name: 'hex'; Source: '$FF'; Expected: 'IntLiteral'; Diags: 0),
    (Sec: 'B.5.1'; Name: 'binary'; Source: '%1010'; Expected: 'IntLiteral'; Diags: 0),
    (Sec: 'B.5.1'; Name: 'separators doubled'; Source: '1__0'; Expected: 'IntLiteral'; Diags: 0),
    (Sec: 'B.5.1'; Name: 'trailing separator'; Source: '1_'; Expected: 'IntLiteral'; Diags: 0),
    (Sec: 'B.5.1'; Name: 'hex leading separator'; Source: '$_FF'; Expected: 'IntLiteral'; Diags: 0),
    (Sec: 'B.5.1'; Name: 'hex trailing separator'; Source: '$FF_'; Expected: 'IntLiteral'; Diags: 0),
    (Sec: 'B.5.1'; Name: 'binary leading separator'; Source: '%_1'; Expected: 'IntLiteral'; Diags: 0),
    (Sec: 'B.5.1'; Name: 'underscore first is a name'; Source: '_1'; Expected: 'Identifier'; Diags: 0),
    (Sec: 'B.5.1'; Name: 'a lone dollar is the number 0'; Source: '$ + 1'; Expected: 'IntLiteral Plus IntLiteral'; Diags: -1),
    (Sec: 'B.5.1'; Name: 'a dollar and separator is the number 0'; Source: '$_'; Expected: 'IntLiteral'; Diags: -1),
    (Sec: 'B.5.1'; Name: 'a lone percent is the number 0'; Source: '%'; Expected: 'IntLiteral'; Diags: -1),
    (Sec: 'B.5.1'; Name: 'hex stops at a non-digit'; Source: '$FFx'; Expected: 'IntLiteral Identifier'; Diags: 0),
    (Sec: 'B.5.1'; Name: 'hex g is dollar then name'; Source: '$G'; Expected: 'IntLiteral Identifier'; Diags: -1),
    (Sec: 'B.5.1'; Name: 'decimal then letters'; Source: '12ab'; Expected: 'IntLiteral Identifier'; Diags: 0),
    (Sec: 'B.5.1'; Name: 'binary stops at 2'; Source: '%2'; Expected: 'IntLiteral IntLiteral'; Diags: -1),
    (Sec: 'B.5.1'; Name: 'range after an integer'; Source: '1..2'; Expected: 'IntLiteral DotDot IntLiteral'; Diags: 0),
    // ---- B.5.2 reals ----
    (Sec: 'B.5.2'; Name: 'fraction'; Source: '1.5'; Expected: 'RealLiteral'; Diags: 0),
    (Sec: 'B.5.2'; Name: 'exponent only'; Source: '2e10'; Expected: 'RealLiteral'; Diags: 0),
    (Sec: 'B.5.2'; Name: 'fraction and signed exponent'; Source: '3.14e-2'; Expected: 'RealLiteral'; Diags: 0),
    (Sec: 'B.5.2'; Name: 'capital E'; Source: '1.5E+3'; Expected: 'RealLiteral'; Diags: 0),
    (Sec: 'B.5.2'; Name: 'empty fraction'; Source: '100. - X'; Expected: 'RealLiteral Minus Identifier'; Diags: 0),
    (Sec: 'B.5.2'; Name: 'empty fraction before semicolon'; Source: '1.;'; Expected: 'RealLiteral Semicolon'; Diags: 0),
    (Sec: 'B.5.2'; Name: 'dot e is member access'; Source: '100.e2'; Expected: 'IntLiteral Dot Identifier'; Diags: 0),
    (Sec: 'B.5.2'; Name: 'dot capital e is member access'; Source: '2.E1'; Expected: 'IntLiteral Dot Identifier'; Diags: 0),
    (Sec: 'B.5.2'; Name: 'dot underscore is member access'; Source: '1._5'; Expected: 'IntLiteral Dot Identifier'; Diags: 0),
    (Sec: 'B.5.2'; Name: 'underscore after the fraction'; Source: '1.5_'; Expected: 'RealLiteral'; Diags: 0),
    (Sec: 'B.5.2'; Name: 'underscore before the dot'; Source: '1_.5'; Expected: 'RealLiteral'; Diags: 0),
    (Sec: 'B.5.2'; Name: 'separators in the exponent after a digit'; Source: '1e1_0'; Expected: 'RealLiteral'; Diags: 0),
    (Sec: 'B.5.2'; Name: 'dot paren is the legacy bracket'; Source: '(X * 100.)'; Expected: 'LParen Identifier Star IntLiteral RBracket'; Diags: 0),
    (Sec: 'B.5.2'; Name: 'dot blank paren keeps the real'; Source: '(X * 100. )'; Expected: 'LParen Identifier Star RealLiteral RParen'; Diags: 0),
    (Sec: 'B.5.2'; Name: 'dollar prefix takes no fraction'; Source: '$1.5'; Expected: 'IntLiteral Dot IntLiteral'; Diags: 0),
    // ---- B.6.1 strings ----
    (Sec: 'B.6.1'; Name: 'quoted string'; Source: '''abc'''; Expected: 'StringLiteral'; Diags: 0),
    (Sec: 'B.6.1'; Name: 'doubled quote stays inside'; Source: '''It''''s'''; Expected: 'StringLiteral'; Diags: 0),
    (Sec: 'B.6.1'; Name: 'string of one doubled quote'; Source: ''''''''''; Expected: 'StringLiteral'; Diags: 0),
    (Sec: 'B.6.1'; Name: 'empty string'; Source: ''''''; Expected: 'StringLiteral'; Diags: 0),
    (Sec: 'B.6.1'; Name: 'unterminated at a line break'; Source: '''abc'#10'x'; Expected: 'StringLiteral Identifier'; Diags: 1),
    (Sec: 'B.6.1'; Name: 'control character'; Source: '#13'; Expected: 'ControlChar'; Diags: 0),
    (Sec: 'B.6.1'; Name: 'hex control character'; Source: '#$0A'; Expected: 'ControlChar'; Diags: 0),
    (Sec: 'B.6.1'; Name: 'control character with separator'; Source: '#1_0'; Expected: 'ControlChar'; Diags: 0),
    (Sec: 'B.6.1'; Name: 'touching elements are one literal'; Source: '''a''#10''b'''; Expected: 'StringLiteral'; Diags: 0; Gap: True),
    (Sec: 'B.6.1'; Name: 'blank between elements breaks the literal'; Source: '''a'' #10'; Expected: 'StringLiteral ControlChar'; Diags: 0),
    (Sec: 'B.6.1'; Name: 'comment between elements breaks the literal'; Source: '''a''{x}''b'''; Expected: 'StringLiteral StringLiteral'; Diags: 0),
    (Sec: 'B.6.1'; Name: 'two quoted strings with a blank'; Source: '''a'' ''b'''; Expected: 'StringLiteral StringLiteral'; Diags: 0),
    (Sec: 'B.6.1'; Name: 'hash alone'; Source: '#'; Expected: 'ControlChar'; Diags: 1),
    (Sec: 'B.6.1'; Name: 'hash dollar alone'; Source: '#$'; Expected: 'ControlChar'; Diags: 1),
    // ---- B.6.2 caret characters ----
    (Sec: 'B.6.2'; Name: 'caret then a non-letter is a caret character'; Source: '^['; Expected: 'CaretChar'; Diags: 0),
    (Sec: 'B.6.2'; Name: 'caret caret'; Source: '^^'; Expected: 'CaretChar'; Diags: 0),
    (Sec: 'B.6.2'; Name: 'caret question'; Source: '^?'; Expected: 'CaretChar'; Diags: 0),
    (Sec: 'B.6.2'; Name: 'caret at sign'; Source: '^@'; Expected: 'CaretChar'; Diags: 0),
    (Sec: 'B.6.2'; Name: 'caret then a letter in operand position'; Source: ':= ^M'; Expected: 'Assign Caret Identifier'; Diags: 0),
    (Sec: 'B.6.2'; Name: 'caret after an operand is a dereference'; Source: 'P^'; Expected: 'Identifier Caret'; Diags: 0),
    (Sec: 'B.6.2'; Name: 'double dereference'; Source: 'P^^.A'; Expected: 'Identifier Caret Caret Dot Identifier'; Diags: 0),
    // ---- B.6.3 multiline strings ----
    (Sec: 'B.6.3'; Name: 'multiline literal is one token'; Source: ''''''''#13#10'  abc'#13#10''''''''; Expected: 'MultilineString'; Diags: 0),
    (Sec: 'B.6.3'; Name: 'multiline literal with LF'; Source: ''''''''#10'  abc'#10'  '''''''; Expected: 'MultilineString'; Diags: 0),
    (Sec: 'B.6.3'; Name: 'five-quote run holds three'; Source: #1#1#1#1#1#10'  a '#1#1#1' b'#10'  '#1#1#1#1#1; Expected: 'MultilineString'; Diags: 0),
    (Sec: 'B.6.3'; Name: 'unterminated multiline literal'; Source: ''''''''#10'  abc'#10; Expected: 'MultilineString'; Diags: 1),
    (Sec: 'B.6.3'; Name: 'plus joins a multiline literal'; Source: ''''''''#10'a'#10''''''' + #65'; Expected: 'MultilineString Plus ControlChar'; Diags: 0),
    (Sec: 'B.6.3'; Name: 'under-indented line'; Source: ''''''''#10'a'#10'    '''''''; Expected: 'MultilineString'; Diags: 1),
    // ---- B.7 punctuation ----
    (Sec: 'B.7'; Name: 'assign'; Source: ':='; Expected: 'Assign'; Diags: 0),
    (Sec: 'B.7'; Name: 'colon then equal with a blank'; Source: ': ='; Expected: 'Colon Equal'; Diags: 0),
    (Sec: 'B.7'; Name: 'comparison operators'; Source: '<> <= >= < > ='; Expected: 'NotEqual LessEqual GreaterEqual Less Greater Equal'; Diags: 0),
    (Sec: 'B.7'; Name: 'less greater glued is not-equal'; Source: '<>'; Expected: 'NotEqual'; Diags: 0),
    (Sec: 'B.7'; Name: 'arithmetic'; Source: '+ - * /'; Expected: 'Plus Minus Star Slash'; Diags: 0),
    (Sec: 'B.7'; Name: 'brackets and parens'; Source: '( ) [ ]'; Expected: 'LParen RParen LBracket RBracket'; Diags: 0),
    (Sec: 'B.7'; Name: 'dot and range'; Source: '. ..'; Expected: 'Dot DotDot'; Diags: 0),
    (Sec: 'B.7'; Name: 'comma colon semicolon at'; Source: ', : ; @'; Expected: 'Comma Colon Semicolon At'; Diags: 0),
    (Sec: 'B.7'; Name: 'legacy open bracket'; Source: '(. 1 .)'; Expected: 'LBracket IntLiteral RBracket'; Diags: 0),
    (Sec: 'B.7'; Name: 'legacy brackets glued'; Source: 'A(.1.)'; Expected: 'Identifier LBracket IntLiteral RBracket'; Diags: 0),
    (Sec: 'B.7'; Name: 'legacy brackets in an array type'; Source: 'array(.0..3.)'; Expected: 'Array LBracket IntLiteral DotDot IntLiteral RBracket'; Diags: 0),
    (Sec: 'B.7'; Name: 'question mark is illegal'; Source: '?'; Expected: 'Unknown'; Diags: 1),
    (Sec: 'B.7'; Name: 'exclamation mark is illegal'; Source: '!'; Expected: 'Unknown'; Diags: 1),
    (Sec: 'B.7'; Name: 'backslash is illegal'; Source: '\'; Expected: 'Unknown'; Diags: 1),
    (Sec: 'B.7'; Name: 'backquote is illegal'; Source: '`'; Expected: 'Unknown'; Diags: 1),
    (Sec: 'B.7'; Name: 'tilde is illegal'; Source: '~'; Expected: 'Unknown'; Diags: 1),
    (Sec: 'B.7'; Name: 'pipe is illegal'; Source: '|'; Expected: 'Unknown'; Diags: 1),
    (Sec: 'B.7'; Name: 'double quote is illegal'; Source: '"'; Expected: 'Unknown'; Diags: 1),
    (Sec: 'B.7'; Name: 'word operators are keywords'; Source: 'and or xor not div mod shl shr in is as'; Expected: 'And Or Xor Not Div Mod Shl Shr In Is As'; Diags: 0),
    (Sec: 'B.7'; Name: 'slash slash is a comment, not two slashes'; Source: '/ /'; Expected: 'Slash Slash'; Diags: 0),
    (Sec: 'B.7'; Name: 'paren star is a comment, not a paren and a star'; Source: '( *'; Expected: 'LParen Star'; Diags: 0),
    (Sec: 'B.7'; Name: 'dot paren not a bracket after a name'; Source: 'A.(B)'; Expected: 'Identifier Dot LParen Identifier RParen'; Diags: 0),
    (Sec: 'B.1'; Name: 'a lone CR is a line break between tokens'; Source: 'a'#13'b'; Expected: 'Identifier Identifier'; Diags: 0),
    (Sec: 'B.1'; Name: 'empty source has no tokens'; Source: ''; Expected: ''; Diags: 0),
    (Sec: 'B.1'; Name: 'only whitespace has no tokens'; Source: '  '#13#10#9; Expected: ''; Diags: 0)
  );

var
  GCounter: TPasSuiteCounter;

function KindName(AKind: TPasTokenKind): string;
begin
  Result := Copy(GetEnumName(TypeInfo(TPasTokenKind), Ord(AKind)), 3, MaxInt);
end;

procedure RunCase(const ACase: TCase);
var
  LStream: TPasTokenStream;
  LIdx, LMismatch: Integer;
  LActual, LText, LSource: string;
begin
  LSource := StringReplace(ACase.Source, #1, '''', [rfReplaceAll]);
  LStream := TPasLexer.Tokenize(LSource);
  LActual := '';
  LText := '';
  for LIdx := 0 to High(LStream.Tokens) do
  begin
    LText := LText + LStream.TokenText(LStream.Tokens[LIdx]);
    if LStream.Tokens[LIdx].Kind in [tkWhitespace, tkCommentLine,
      tkCommentBrace, tkCommentParen, tkEndOfFile] then
      Continue;
    if LActual <> '' then
      LActual := LActual + ' ';
    LActual := LActual + KindName(LStream.Tokens[LIdx].Kind);
  end;
  if ACase.Gap then
    GCounter.Ok(Format('%s %s: a filed gap is closed, drop Gap (got [%s])',
      [ACase.Sec, ACase.Name, LActual]), LActual <> ACase.Expected)
  else
    GCounter.Ok(Format('%s %s: expected [%s], got [%s]',
      [ACase.Sec, ACase.Name, ACase.Expected, LActual]),
      LActual = ACase.Expected);
  GCounter.Ok(Format('%s %s: the tokens put together are the source',
    [ACase.Sec, ACase.Name]), LText = LSource);
  if ACase.Diags >= 0 then
    GCounter.Ok(Format('%s %s: %d lexer diagnostics expected, got %d',
      [ACase.Sec, ACase.Name, ACase.Diags, Length(LStream.Diagnostics)]),
      Length(LStream.Diagnostics) = ACase.Diags);
  if not RoundtripHolds(LSource, LMismatch) then
    GCounter.Ok(ACase.Name + ': RoundtripHolds', False);
end;

var
  LIdx: Integer;
begin
  GCounter.Init;
  for LIdx := 0 to High(CASES) do
    RunCase(CASES[LIdx]);
  if GCounter.Finish('SpecCov_g1_Lex') then
    ExitCode := 1;
end.
