unit PasTree.Parser;

{
  PasTree - the parser, v1: full expression grammar (spec B.7/B.9, ch.04)
  and statements (ch.05 + ch.18). Declarations come next.

  Principles:
  - Error-tolerant: parsing never raises; unexpected input produces nkError
    nodes plus diagnostics, and the cursor always makes progress.
  - Reads the preprocessor's VISIBLE stream; trivia and directives are
    invisible here but recoverable via token indices (full fidelity).
  - Disambiguation notes reference the spec:
    * assignment vs call statement - ":=" after a parsed designator (5.1);
    * dangling else - nearest unmatched if (5.3.1);
    * inline-if expression vs if statement - by context (5.4.1);
    * generic args vs less-than - bounded speculative token scan (16.3);
    * caret control-char vs deref - operand position + raw adjacency (B.6.2);
    * "is not" / "not in" - token pairs at the relational level (4.9.1);
    * "at" / "on" - contextual directives, matched by text (18.x).
}

interface

uses
  PasTree.Types,
  PasTree.Preprocessor,
  PasTree.Ast;

type
  TPasParseDiag = record
    VisIndex: Integer;   // visible-stream position
    Msg: string;
    // dcc's code when it is not E2029 ("X expected"), Msg then its text
    // after the code (`Missing operator or semicolon` for E2066); empty for
    // E2029. Node: the construct the diagnostic belongs to, NIL_NODE when
    // none is named (TPasSemaModel.DropHiddenE2066 reads it).
    Code: string;
    Node: Integer;
  end;

  { How much of a unit ParseFile reads (ignored for a program, library or
    package): everything; the interface section; the interface section and
    the implementation's `uses` clause - what a light unit keeps
    (TPasSemaProject.LightPaths), so the units it imports there are known
    without its declarations being parsed. }
  TPasParseMode = (pmFull, pmInterface, pmInterfaceAndImplUses);

const
  { How deep a tree the parser builds (docs/coverage.md, "Nesting depth"),
    per megabyte of the stack a thread of this process starts with: the
    open statements and declarations above a point plus the height of the
    expression being built there, never more than PasMaxNesting. The
    analysis walks the tree recursively, and a stack overflow ends the
    process - no `except` catches it - so text deeper than that is a
    diagnostic (F2084, as the compiler's own failure on deep text, spec
    1.4.1) and the rest of the expression or statement is cut. Measured, not
    guessed: the heaviest walker costs about 540 bytes of stack a level on
    Win64 and 475 on Win32, so this keeps the analysis under half of the
    stack; real code reaches 122 levels (a large real project, the RTL and
    the VCL, 3,146 files). The recursion alone stops at PAS_MAX_RECURSION
    (EnterGuard). }
  PAS_MAX_NESTING = 960;
  PAS_MAX_RECURSION = 512;
  // What a statement level weighs against the depth limit, an expression
  // level weighing 1 (spec 1.4.1, docs/coverage.md "Nesting depth"): the
  // flow pass walks statements with a frame of about 2.5 KB on Win64 (1.5
  // on Win32), an expression level costs about 540 bytes (475) - measured
  // with every pass on, hints and warnings too, nested if, else-if, case,
  // try and begin statements against member, call and operator chains. So a
  // statement, and each block a try, case or repeat wraps its statements
  // in, counts this many levels, and every shape stays near 540 bytes a
  // level.
  PAS_STMT_WEIGHT = 5;

{ The depth limit in force: PAS_MAX_NESTING for every whole megabyte of the
  stack reserve the process's image declares (the MAXSTACKSIZE directive, the
  linker's default for every thread that does not ask for its own), at least
  PAS_MAX_NESTING. A 1 MB host gets 960, a 16 MB one 15,360. Read once. }
function PasMaxNesting: Integer;

type
  { Where a type is read, for the forms one position takes and another does
    not (TPasParser.FTypeSlot): a declaration's type (a type's right side, a
    variable's, a field's), a typed constant's, a distinct type's (`type
    T`), a parameter's, a result's, a pointer's target, an array's element,
    a property's. tsAny: none of them, or one with no narrower rule. }
  TPasTypeSlot = (tsAny, tsDecl, tsConst, tsDistinct, tsParam, tsResult,
    tsPointer, tsElem, tsProperty);

  TPasParser = record
  private
    FSrc: TPasPreprocessed;
    FB: TPasTreeBuilder;
    FPos: Integer;
    FLast: Integer;      // High(FSrc.Visible)
    FDiags: TArray<TPasParseDiag>;
    FDiagCount: Integer;
    FStuckPos: Integer;
    // Nesting depth of parameter lists being parsed: inside one the "next
    // declaration" cannot appear, and a wrapped parameter (`AAlign:` NEWLINE
    // `TSeGlyphAlign = kgfaCenter)`) is token-identical to one - real code in
    // Vcl.StyleAPI, 35 false diagnostics before this guard.
    FParamDepth: Integer;
    // The visible index of the first constraint's `:` the last
    // ParseGenericParamsOpt read, -1 none: a routine implementation header
    // may not repeat constraints (ParseRoutine, 16.4.1).
    FGenColon: Integer;
    // Nesting depth of statement blocks: inside one, `Ident =` or `Ident :`
    // on its own line is an expression continued after a wrapped `.` (a
    // client unit: `TTag(X).` NEWLINE `TransType = Trans_stored)`) or a case
    // label, never the next declaration - 3 false E2003 before this guard.
    FBlockDepth: Integer;
    // Set while parsing the TYPE of a typed constant or an initialized
    // variable (`C: T = ...`): there `=` legitimately follows the type, so
    // `Ident =` on its own line is the type's last name and the initializer
    // (`array[..] of` NEWLINE `TClass = (nil, ...)`), not the next
    // declaration - 4 false E2004 before this guard.
    FInitFollows: Boolean;
    // Set while parsing the declared type of a var-section variable or a
    // typed constant (a declaration-level var or threadvar, any const
    // section), where `=` may introduce the initializer: `=` then ends the
    // upper bound of the subrange that closes the type, and only that bound
    // (see ParseTypeExpr for where, and where not). Read and cleared by
    // ParseTypeExpr on entry.
    FEqEndsBound: Boolean;
    // Set while parsing the declared type of a declaration - a type, a
    // variable of any section, a field, a typed or inline constant, an inline
    // var: a procedural type that closes it may take a directive run after a
    // `;` (see ParseProcTypeExpr). Read and cleared by ParseTypeExpr on entry,
    // like FEqEndsBound.
    FProcTail: Boolean;
    // A routine's declaration part being read (ParseRoutineBody), and the
    // body that part abandoned: a statement met where a declaration stands
    // (ParseVarSection) has said its one error and skipped to the next
    // routine, so neither the missing `begin` nor the `;` after it is said.
    FRoutineDecls: Integer;
    FBodyLost: Boolean;
    // An anonymous method's declaration part being read, and whether a token
    // that starts no declaration was met there (SkipAnonDecls).
    FAnonDecls: Boolean;
    FAnonSkipped: Boolean;
    // The index in FDiags of that one error (-1: none was said there).
    FLostDiag: Integer;
    // Set for the right side of a type declaration only, the one place a
    // `reference to` type may be written (17.1.1). Read and cleared by
    // ParseTypeExpr on entry.
    FTypeDeclRhs: Boolean;
    // The position the next type is read in (TPasTypeSlot): a parameter's
    // and a result's type is a name, `string[N]` and the code-page form
    // `AnsiString(CP)` stand in a few positions only (6.2.7, 7.1.2, 7.1.3,
    // 10.1.1). Read and cleared by ParseTypeExpr on entry.
    FTypeSlot: TPasTypeSlot;
    // Above zero while parsing the declared type of an inline var or const
    // (`var V: T` in a statement, `for var I: T`): a type argument there is a
    // type NAME only - dcc reads `var V: TG<set of Byte>` as an expression
    // (E2003 on `TG`), while a var section takes it (16.3.1).
    FInlineTypeDepth: Integer;
    // Set while parsing a variant branch's labels: a member name starting its
    // line before `: (` is the label's (`TKind.` NEWLINE `A: (...)`), not the
    // next field's head (see ParseSelectors).
    FVariantLabels: Boolean;

    // How many struct bodies (ParseMemberList) enclose the parser: a
    // visibility word is a section marker only inside one (IsVisibilityWord,
    // 11.2.1) - at unit or routine level it is an ordinary name.
    FStructDepth: Integer;
    // The member list being parsed, for the rules dcc applies to a class,
    // record or object body and not to an interface's or a routine's
    // (11.1.2, 11.1.3, 15.3.1): 0 none (no struct), 1 a class / record /
    // object body, 2 a helper's, 3 an interface's (14.1.1). ParseMemberList
    // sets it and restores it.
    FMemberBody: Integer;
    FStuckCount: Integer;
    // Watchdogs (see notes on ParseGuard):
    FFuel: Int64;              // decremented in CurKind; trips at 0
    FFuelTripped: Boolean;
    FDepth: Integer;           // recursion depth across Parse* entries
    // Tree levels open above the current point that cost no recursion
    // level: an `else if` arm still open, the block a `try`, `case` or
    // `repeat` wraps its statements in. Level = FDepth + FSpine is the
    // depth of the point in the tree; ParseStatement restores FSpine.
    FSpine: Integer;
    // A "Nesting too deep" row was given and the parse has not come back
    // above the limit since: the statements beside the one cut, as deep as
    // it, fail as quietly (EnterGuard).
    FDeepQuiet: Boolean;
    // Expression height (see CutDeep). FH: the height of the expression the
    // last expression routine returned - a leaf 1, a node one more than its
    // tallest child; the routines keep it as they build, an integer and no
    // allocation. FPeak: the largest Level + FH met so far (an anonymous
    // method's height is what its body reached). FCutStop: the token the
    // last cut stopped at, -1 none - the errors the enclosing constructs
    // report there are the cut's own consequence and are not recorded;
    // stepping past it (Next) ends that.
    FH: Integer;
    FPeak: Integer;
    FCutStop: Integer;
    // PAS_MAX_NESTING, or MaxInt for a $IF expression (ParseExpressionText).
    FMaxNesting: Integer;
    // True when the token at FPos is a lexed '>=' being read as its SECOND
    // half only - see CloseGeneric. CurKind then answers tkEqual instead of
    // the real tkGreaterEqual, and the Next() that consumes it advances FPos
    // past the whole compound token exactly as an ordinary Next always does.
    FSplitEq: Boolean;
    // The first token of the call argument being parsed (ParseArgList), -1
    // outside one: an nkAmbiguous (16.3.1) is built only for a name that
    // starts the argument - a prefix or an operand to its left groups
    // differently in the comparison reading.
    FArgItemStart: Integer;
    // cursor
    { FSrc.VisibleKind, here: the parser, Ast, CondEval and the preprocessor
      use each other in a cycle, and the compiler inlines nothing across one
      - while CurKind asks at every parsing step (perf audit 2026-10, C17). }
    function VisKind(AIdx: Integer): TPasTokenKind; inline;
    function CurKind: TPasTokenKind;
    function EnterGuard: Boolean;
    procedure ErrorTooDeep;
    procedure LeaveGuard;
    { The node ANode just built has height FH: past FMaxNesting (with the
      Level it sits at) the rest of the expression is cut - see the
      implementation. ANode, or the nkError over it that ends the cut. }
    function CheckDeep(ANode: Integer): Integer; inline;
    function CutDeep(ANode: Integer): Integer;
    function Level: Integer; inline;
    { Skips the rest of a construct cut for depth and returns the nkError
      over it, from AFirst; AStmt: the cut starts at a statement. }
    function SkipCut(AFirst: Integer; AStmt: Boolean): Integer;
    { A statement too deep (Level past FMaxNesting): one F2084 and the
      statement skipped whole. }
    function CutStatement: Integer;
    { An entry point's EnterGuard said no: its level is left and the rest of
      the construct skipped (SkipCut, expression stops) - at least a token. }
    function GuardSkip: Integer;
    { A chain of literal operands joined by '+', ALeft its first: built
      balanced when it is long - see the implementation. }
    function ParseLiteralChain(ALeft: Integer): Integer;
    function PeekKind(AOffset: Integer): TPasTokenKind;
    function CurText: string;
    procedure Next;
    function Expect(AKind: TPasTokenKind; const AWhat: string): Boolean;
    function ExpectAfterExpr(AKind: TPasTokenKind; const AWhat: string): Boolean;
    function SkipStrayEnd: Boolean;
    { Consumes a generic-parameter/argument list's closing '>'. The lexer has
      no grammar context, so `T, TT >=` (no space before `=`, a `class(...)`
      or another '=' right after) lexes as ONE tkGreaterEqual token - the same
      ambiguity `>>` would be for nested generics, except this codebase's
      lexer never combines '>>' at all (Object Pascal has no shift-right
      OPERATOR, only the `shr` keyword, so nothing ever needed to). '>=' has no
      such escape: `>=` is a real comparison operator and must stay one token
      everywhere else.

      Splitting it here - consume the '>' half, leave the '=' half PENDING as
      the next token - is exactly the C++-template trick generalized to
      Delphi's own ambiguity, and safe for the reason `>>`-splitting always is:
      a real '>=' can never appear where the grammar expects a bare '>' to
      close a list. Real bug this fixes: a detour library's
      `TGenericsCast < T, TT >= class(TObject)` - dcc-verified to compile -
      lost its second parameter's every use to a false E2003, because ScanFor
      the close never advanced past the fused token and TT never entered the
      generic-parameter scope. }
    function CloseGeneric(const AWhat: string): Boolean;
    { True at a generic list's closing token OR the fused '>=' shape
      CloseGeneric splits below - the loop-continuation test beside every
      `Expect(tkGreater, ...)` this covers must stop for both, or it tries to
      parse one more argument off the wrong half of that token. }
    function AtGenericClose: Boolean;
    function IsWord(const AWord: string): Boolean;
    function AdjacentNext: Boolean;
    function AdjacentPrev: Boolean;
    function CaretLetterNext: Boolean;
    function CaretWidth: Integer;
    function StringElementFollows(AIdx: Integer): Boolean;
    function StringElementJoins(AIdx: Integer): Boolean;
    procedure SkipCaret;
    procedure SkipStringElements;
    procedure Error(const AMsg: string);
    // Error with its two commonest texts, built HERE: `AWhat expected` and
    // `AWhat expected, found "<the cursor's token>"`. A caller that
    // concatenates its own message keeps string temporaries to clear on
    // every call, error or not - and the callers are Expect, ParseFactor,
    // ParseBlockUntil.
    procedure ErrorDirective(const ACode: string; AUpper: Boolean);
    procedure ErrorSlotEnd(AVis: Integer; ASlot: TPasTypeSlot;
      const AFound: string);
    procedure ErrorExpected(const AWhat: string);
    procedure ErrorFound(const AWhat: string);
    procedure StraySemicolon(const AWhat: string);
    function SkipAnonDecls: Boolean;
    function SkipStrayUses(AStray: Boolean): Boolean;
    function AtReported: Boolean;
    function ReportedHere(const AMsg: string): Boolean;
    function ExpectDeclEnd: Boolean;
    function ExpectInitEnd(AInit, AAfter: Integer): Boolean;
    procedure CheckClassOfTarget;
    // Rare reports with a built text, kept out of the hot routines they
    // belong to for the same reason (ParseAttrGroups, ParseTypeExpr,
    // ParseRoutineBody).
    procedure ReportBareResultAttr;
    function AttrMagicAuxHere: Integer;
    procedure ReportMisplacedReference;
    procedure ReportNoBody(ANameVis: Integer);
    // An error at the visible token AVis, not the cursor; no stall guard -
    // the caller moves on.
    procedure ErrorAt(AVis: Integer; const AMsg: string);
    // An error at the cursor with a code of its own (TPasParseDiag.Code),
    // belonging to the construct ANode.
    procedure ErrorCode(const ACode, AMsg: string; ANode: Integer);
    // One operand or statement is complete and the cursor's token could
    // start another: dcc's E2066 instead of an E2029 (MissingSeparator).
    // AInParens: the operand stands inside `( )` - an argument list or a
    // parenthesised expression.
    function AtMissingOperator(AInParens: Boolean): Boolean;
    // AWant (`";"`, `")"`) is missing after the construct ANode: E2066 when
    // AtMissingOperator, else E2029 `AWant expected`.
    procedure MissingSeparator(const AWant: string; ANode: Integer;
      AInParens: Boolean);
    // After a section word: a declaration must follow (EmptySectionCheck).
    procedure EmptySectionCheck;
    // expressions
    function ParseExpression(AEqualEnds: Boolean = False): Integer;
    function ParseSimpleExpr: Integer;
    function ParseTerm: Integer;
    { The additive and multiplicative loops, continued from an operand already
      parsed: ParseSimpleExpr and ParseTerm are these over a fresh term and
      factor. The right side of `is` needs both - see ParseExpression. }
    function ParseSimpleExprFrom(ALeft: Integer): Integer;
    function ParseTermFrom(ALeft: Integer): Integer;
    { The nkBinaryOp over two parsed operands, its operator at AOp (Aux),
      ending before the cursor. }
    function MakeBinary(AOp, ALeft, ARight: Integer): Integer;
    { An expression, or `lo..hi` as an nkRange - a set constructor's element,
      a case label. }
    function ParseRangeElem: Integer;
    function IsNameShaped(ANode: Integer): Boolean;
    function ParseFactor: Integer;
    function ParseSelectors(ABase: Integer): Integer;
    function ParseTypeRef: Integer;
    { The nkTypeArgs over AHead, from the `<` at the cursor through its
      close - an expression's generic list (after ScanGenericArgs said so)
      and a type reference's. FH on exit: the tallest argument's height (the
      caller adds the node's own level over it and the head). }
    function ParseTypeArgs(AHead: Integer; AInType: Boolean): Integer;
    function ParseTypeArg: Integer;
    function ScanGenericArgs(AFrom: Integer; ADotted: Boolean): Integer;
    { True when the generic-looking list from the `<` at AFrom to the `(` at
      AParen, over the name AHead, is the one shape the parse leaves open
      (16.3.1, audit E2-04): AHead a name or a dotted name that starts the
      call argument being parsed, the list only names with a top-level
      comma, `(` one expression `)` and then the argument's `,` or `)`. }
    function AtAmbiguousArg(AHead, AFrom, AParen: Integer): Boolean;
    { The flat nkAmbiguous over AHead, from the `<` at the cursor through the
      tail's `)` - after AtAmbiguousArg said so. FH on exit: the tallest
      child's height but the head's (the caller adds the node's own level
      over it and the head). }
    function ParseAmbiguous(AHead: Integer): Integer;
    function AtMemberName: Boolean;
    function MaybeNamedArg(AArg: Integer): Integer;
    function ParseArgList(ACall: Integer): Integer;
    function FormatCallee(ACall: Integer): Integer;
    // statements
    function ParseStatement: Integer;
    function AssignableShape(ANode: Integer): Boolean;
    procedure ChainedAssign(AAssign: Integer);
    function ParseLabelTarget: Integer;
    function ParseBlockUntil(ABlock: Integer;
      const ATerminators: array of TPasTokenKind): Integer;
    function ReattachElse(ALast, AElse: Integer): Boolean;
    function AtAny(const AKinds: array of TPasTokenKind): Boolean;
    function ParseIfStmt: Integer;
    function ParseCaseStmt: Integer;
    function ParseForStmt: Integer;
    function ParseTryStmt: Integer;
    function ParseInlineVar(AConst: Boolean): Integer;
    // declarations (spec ch.01/02/03/06/09/11/13/14/15/16)
    { An nkIdent over the current token, marked as part of a declared name
      (nfName, PasTree.Ast): a name of a var, field, parameter or inline var
      list, or a segment of a routine's name. Neither adopted nor consumed. }
    function AddName: Integer;
    { The `, Name` rest of a name list - a var, field, parameter or inline
      var declaration's - each name adopted by ADecl; AAttrs: an attribute
      group may stand before each (a parameter's). A comma with no name
      after it reports AMissing. }
    procedure ParseMoreNames(ADecl: Integer; AAttrs: Boolean;
      const AMissing: string);
    function ParseQualifiedName: Integer;
    // AUnit: a unit's clause, where `in 'file'` is E2029.
    function ParseUsesClause(AUnit: Boolean = False): Integer;
    function ParseProgramParams(ALibrary: Boolean): Integer;
    function AttrIsName: Boolean;
    function GuidNameAhead: Boolean;
    procedure AddEmptyAttr(AGroup: Integer);
    function ParseAttrGroups: Integer;
    procedure ParseHintsOpt(ANode: Integer; ARefused: Boolean = False);
    function ParseTypeExpr: Integer;
    function SlotEndText(ASlot: TPasTypeSlot): string;
    procedure CheckNamedType(ASlot: TPasTypeSlot);
    procedure ReportShortStringAt(ASlot: TPasTypeSlot);
    procedure ReportCallType(AParen: Integer; ASlot: TPasTypeSlot);
    procedure CheckCodePage(AParen: Integer);
    procedure ReportProcResult;
    procedure CheckHeadDirectives(AStop: Integer);
    function FinishSubrange(ALo: Integer; AEqEnds: Boolean): Integer;
    function ParseEnumType: Integer;
    function ParseArrayType(AEqualEnds, AProcTail: Boolean): Integer;
    function ParseProcTypeExpr(ARefTo, ATail: Boolean): Integer;
    { A run of directive words at the cursor, each an nkDirective of AOwner -
      a routine's before its header's `;`, an anonymous method's before its
      body, a procedural type's. AHints: the hint words (deprecated,
      platform, experimental, library) belong to the run too; after a
      procedural type they are the declaration's (ParseHintsOpt). The first
      directive of the run, NIL_NODE when there is none. }
    function ParseDirectiveRun(AOwner: Integer; AHints: Boolean): Integer;
    function BodyAfterSemicolon: Boolean;
    function ParseClassLike(AHeadKind: TPasTokenKind): Integer;
    procedure ParseMemberList(AOwner: Integer);
    // Does a diagnostic stand at or after the visible token ATok?
    function ErrorBetween(AFrom, ATo: Integer): Boolean;
    procedure ParseVariantPart(AOwner: Integer);
    procedure ParseFieldList(AOwner: Integer;
      const ATerminators: array of TPasTokenKind);
    function ParseGenericParamsOpt: Integer;
    function ParseParamList(AClose: TPasTokenKind): Integer;
    function ParseRoutine(AClassMethod, AAllowBody: Boolean): Integer;
    function ParseRoutineDirectives(ARoutine: Integer; APlain: Boolean): Boolean; // True=no body
    function ParseRoutineBody(ANameVis: Integer): Integer;
    function ParseProperty(AClassProp: Boolean): Integer;
    function ParseTypeSection(AHeadless: Boolean = False): Integer;
    function ParseConstSection(AHeadless: Boolean = False;
      AResource: Boolean = False): Integer;
    function ParseVarSection(AClassVar: Boolean;
      AInStruct: Boolean = False): Integer;
    function ParseConstInitializer(AHasType: Boolean): Integer;
    function ParseExportsClause: Integer;
    function DirectiveNameStartsDecl: Boolean;
    function IsDirectiveWord: Boolean; overload;
    function IsDirectiveWord(AVisIndex: Integer): Boolean; overload;
    function IsHintWord(AVisIndex: Integer): Boolean;
    function LabelRepeatAfterGap(AFrom: Integer): Boolean;
    function IsWordAt(AVisIndex: Integer; const AWord: string): Boolean;
    function MemberDirectiveRank(AVisIndex: Integer): Integer;
    { At `class` with the word `operator` after it: an operator overload,
      not a class member of another kind. }
    function AtClassOperator: Boolean;
    procedure SkipToModuleHead;
    procedure ParseProgramBody(ARoot: Integer);
    function HasFinalEnd: Boolean;
    function IsCallConvStarter(AVisIndex: Integer): Boolean;
    function IsVisibilityWord: Boolean;
    { Do the attribute groups at the cursor annotate a declaration of the
      section being read - is a name, not a visibility word, what follows
      them? A group ahead of anything else belongs to the member after it
      (a routine, a property, another section - dcc64 37.0 carries it across
      a visibility word too), which the enclosing declaration list reads as
      its own sibling, so the section must end BEFORE the group. Looks ahead
      only: the cursor does not move. }
    function AttrsAnnotateDecl: Boolean;
    { Error recovery inside a type / const / var section.

      A declaration that stops short - `ttt` alone on a line while the author
      is still typing - used to take the REST of the section with it: the
      missing `=` was reported and parsing went on as if the next line were
      this declaration's type, the `;` was then missing too, and the section
      loop ended on the stray `=`; from there ParseDeclSections consumed every
      following token one "declaration expected" at a time until the next
      section keyword. In the client's core types unit that was 326 lost
      interface symbols per keystroke, 348 consumers to redo, a refusal of the
      module path and a 25 s rebuild that then reported hundreds of false
      E2003 - until the line was finished (2026-09-04, found by replaying the
      typing sequence through the differential harness).

      The rule now: a declaration ends where the next one begins. AtDeclHead
      recognizes a declaration head at the cursor - an identifier followed by
      `=`, `:`, `<` or `,` - and AtSectionBoundary a token that ends the
      section. A declaration whose `=` / `:` is missing while the cursor
      stands on a head or a boundary is closed as it is (its name IS declared)
      and nothing is consumed; a declaration whose `;` is missing skips to the
      next head or boundary (SkipToDeclHead) and loses only itself. The
      narrower AFollow sets guard the type-expression position: after a type
      section's `=`, an identifier followed by `=` or `:` is the next
      declaration (`ttt =` above `TRecno = ...` must not read TRecno as ttt's
      type) while `X = TList<Integer>` must still read TList; after a var or
      typed-const `:` only `ident :` is a head, because `A: Integer = 1` is
      one declaration. }
    function AtDeclHead: Boolean; overload;
    function AtDeclHead(const AFollow: array of TPasTokenKind): Boolean; overload;
    function AtSectionBoundary: Boolean;
    function AtExternalEnd: Boolean;
    { Does the visible token at AVisIndex begin its LINE (only whitespace
      before it since the previous line break)? Recovery-only evidence: some
      unfinished states are token-identical to valid code - `C4:` typed above
      `C2 = 2;` reads as the typed constant `C4: C2 = 2` - and the line break
      is the one thing that tells them apart. Never consulted for valid input:
      every use is behind a test that has already failed to parse the state as
      what the grammar expected. }
    function TokenStartsLine(AVisIndex: Integer): Boolean;
    { Is there a line break (or a file boundary) between visible token
      AVisIndex and the one before it? }
    function LineBreakBefore(AVisIndex: Integer): Boolean;
    { 6.10: at `asm`, through the chunks of the body up to (not past) the
      `end` closing it, adopting into AAsm the Pascal names its operands
      spell - see the implementation. }
    procedure ParseAsmBody(AAsm: Integer);
    { An identifier that starts its line and is followed by `=` or `:` - the
      head of the NEXT declaration, seen from inside an unfinished one. }
    function AtLineDeclHead: Boolean;
    { At `Ident :` after a variant part's `case`: True when an `of` and then
      a branch label's `:` follow at depth 0 before a `;`, `end` or an
      unbalanced `)` - the identifier is the tag, whatever line it starts. }
    function VariantTagAhead: Boolean;
    procedure SkipToDeclHead;
    procedure MarkContextKeyword;
    procedure ParseDeclSections(AParent: Integer; AAllowBodies: Boolean;
      const ATerminators: array of TPasTokenKind);
    { A parser over ASource at its first token: the fuel budget and the
      arena sized for it. Finish hands out the diagnostics and the tree.
      Every entry point is Start, its own parse, Finish. }
    class function Start(const ASource: TPasPreprocessed;
      AScratch: TPasNodeScratch = nil): TPasParser; static;
    function Finish(out ADiags: TArray<TPasParseDiag>): TPasTree;
  public
    class function ParseStatements(const ASource: TPasPreprocessed;
      out ADiags: TArray<TPasParseDiag>): TPasTree; static;
    { Parses a whole source file (unit/program/library/package).
      When AInterfaceOnly is True AND the file is a unit, parsing stops right
      after the interface section (the implementation/init/final/end. are NOT
      consumed) - enough for cross-unit navigation, and cheap. The flag is
      IGNORED for program/library/package (they have no interface section).
      PREFIX INVARIANT (relied on by the async parser's snapshot swap): the
      resulting tree's nodes [0..N-1] are byte-identical to a full parse of
      the same source, EXCEPT Nodes[0] (nkUnit root) LastToken and the
      nkInterfaceSec node's NextSibling (NIL_NODE here vs the impl section in
      a full parse) - see StagedParseSmoke for the exact, tested delta.
      AInterfaceOnly True is pmInterface, False pmFull. AScratch: the tree
      builder's working arrays, kept across files (TPasTreeBuilder.Init). }
    class function ParseFile(const ASource: TPasPreprocessed;
      out ADiags: TArray<TPasParseDiag>;
      AInterfaceOnly: Boolean = False;
      AScratch: TPasNodeScratch = nil): TPasTree; overload; static;
    { The same with the mode spelled out. pmInterfaceAndImplUses goes on past
      the interface: when `implementation` follows, its nkImplementationSec
      node and the clause after it, if `uses` comes next, are built as the
      full parse builds them, and the parse stops there. Still a prefix of
      the full parse, with a delta of its own: besides the root's LastToken,
      the implementation section's LastToken, FirstChild (when there is no
      `uses` clause) and NextSibling, and the clause's NextSibling. }
    class function ParseFile(const ASource: TPasPreprocessed;
      out ADiags: TArray<TPasParseDiag>; AMode: TPasParseMode;
      AScratch: TPasNodeScratch = nil): TPasTree; overload; static;
    { Parses ONE expression out of a bare text fragment (no unit around it):
      lexes AText, wraps the tokens in a minimal single-file visible stream,
      and runs the expression grammar once. ARoot is the expression's root
      node (NOT necessarily node 0 - the arena allocates leaves first, so the
      topmost operator has the HIGHEST index of its subtree). Tokens left
      over after the expression are deliberately ignored: the first consumer
      is the preprocessor's `$IF` evaluation (PasTree.CondEval), and dcc
      tolerates trailing junk there (System.ObjAuto ships
      `$IF SizeOf(Extended) >= 10)` with a stray paren). }
    class function ParseExpressionText(const AText: string;
      out ARoot: Integer;
      out ADiags: TArray<TPasParseDiag>): TPasTree; static;
  end;

implementation

uses
  {$IFDEF MSWINDOWS}Winapi.Windows,{$ENDIF}
  System.SysUtils,
  PasTree.Lexer;

const
  // How far past a depth cut the constructs that close over it may go
  // without a second row (CutDeep), and how far back above the limits the
  // parse must come before a "Nesting too deep" row is given again
  // (EnterGuard).
  DEEP_SLACK = 16;

var
  GMaxNesting: Integer = 0;

function PasMaxNesting: Integer;
var
  LReserve: UInt64;
  {$IFDEF MSWINDOWS}
  LDos: PImageDosHeader;
  LNt: PImageNtHeaders;
  {$ENDIF}
begin
  Result := GMaxNesting;
  if Result > 0 then
    Exit;
  LReserve := 0;
  {$IFDEF MSWINDOWS}
  // The image's own header: every thread created without a size of its own
  // - the RTL's TThread, the thread pool's workers - gets this reserve.
  LDos := PImageDosHeader(GetModuleHandle(nil));
  if (LDos <> nil) and (LDos.e_magic = IMAGE_DOS_SIGNATURE) then
  begin
    LNt := PImageNtHeaders(PByte(LDos) + LDos._lfanew);
    if LNt.Signature = IMAGE_NT_SIGNATURE then
      LReserve := LNt.OptionalHeader.SizeOfStackReserve;
  end;
  {$ENDIF}
  LReserve := LReserve shr 20;   // whole megabytes
  if LReserve < 1 then
    LReserve := 1
  else if LReserve > 1024 then
    LReserve := 1024;
  Result := PAS_MAX_NESTING * Integer(LReserve);
  GMaxNesting := Result;   // the same value from any thread: no lock
end;

const
  // The token sets the recovery reads, kept once: three hand-kept copies of
  // "what starts a statement" had drifted apart (audit B1-04).
  //
  // A statement starts with each of these, and ParseStatement consumes at
  // least the keyword - so a loop that hands one to it makes progress.
  STMT_STARTERS = [tkVar, tkConst, tkBegin, tkIf, tkFor, tkWhile, tkRepeat,
    tkCase, tkTry, tkWith, tkRaise, tkGoto, tkAsm, tkInherited];
  // A statement list ends at each of these: an enclosing construct owns them.
  BLOCK_ENDERS = [tkEnd, tkElse, tkUntil, tkFinally, tkExcept];
  // Words no statement list holds: a block that meets one was never closed,
  // and the section it starts is not the block's to swallow.
  SECTION_WORDS = [tkImplementation, tkInitialization, tkFinalization];
  // What a missing operand or type does NOT consume (ParseFactor's
  // fallback): a keyword that starts or ends a statement, a declaration or a
  // section, the `;` and the file's end. Where the operand is missing at the
  // author's cursor, the next token is the block's `end`, a routine's
  // `begin` or `implementation`, and eating it lost the rest of the unit
  // (audit A1-02). The caller's loop makes the progress: every word here is
  // a terminator, a separator or a construct's head somewhere above.
  FACTOR_KEEPS = STMT_STARTERS - [tkInherited] + BLOCK_ENDERS +
    SECTION_WORDS + [tkSemicolon, tkEndOfFile, tkType, tkResourcestring,
    tkThreadvar, tkLabel, tkExports, tkConstructor, tkDestructor, tkClass,
    tkProperty, tkUses];

{ TPasParser - cursor ------------------------------------------------------- }

function TPasParser.VisKind(AIdx: Integer): TPasTokenKind;
begin
  Result := FSrc.Files[FSrc.Visible[AIdx].FileId].Tokens[
    FSrc.Visible[AIdx].TokenIndex].Kind;
end;

function TPasParser.CurKind: TPasTokenKind;
begin
  // Fuel watchdog: CurKind is evaluated by every parsing loop's condition,
  // so a step budget here bounds ALL loops - including silent ones that
  // never consume and never report. Deterministic (per-token budget), so
  // parse stays a pure function: no timers, no wall-clock, thread-safe.
  if FFuel > 0 then
    Dec(FFuel)
  else if not FFuelTripped then
  begin
    FFuelTripped := True;
    Error('internal: parser step budget exhausted (loop guard)');
    FPos := FLast; // jump to EOF - every loop terminates naturally
  end;
  if FSplitEq then
    Result := tkEqual
  else
    Result := VisKind(FPos);
end;

function TPasParser.AtGenericClose: Boolean;
begin
  Result := (CurKind = tkGreater) or
    ((CurKind = tkGreaterEqual) and not FSplitEq);
end;

function TPasParser.CloseGeneric(const AWhat: string): Boolean;
begin
  Result := True;
  if CurKind = tkGreater then
    Next
  else if CurKind = tkGreaterEqual then
    FSplitEq := True   // '>' consumed; '=' is now CurKind, still at this FPos
  else
  begin
    Result := False;
    ErrorExpected(AWhat);
  end;
end;

function TPasParser.EnterGuard: Boolean;
var
  LLevel: Integer;
begin
  // Recursion-depth watchdog: guards the mutually recursive entry points
  // against stack overflow on pathological nesting, and the tree's depth
  // (Level) against the analysis' stack - see CutDeep. Callers that get
  // False must emit an error node WITHOUT recursing further. One row for a
  // deep region: the arm, the else block and the statements after the one
  // that failed fail at the same depth, quietly, until the parse is back
  // DEEP_SLACK levels above both limits.
  Inc(FDepth);
  LLevel := FDepth + FSpine;
  if LLevel > FPeak then
    FPeak := LLevel;
  if FDeepQuiet and (LLevel < FMaxNesting - DEEP_SLACK) and
     (FDepth < PAS_MAX_RECURSION - DEEP_SLACK) then
    FDeepQuiet := False;
  Result := (FDepth <= PAS_MAX_RECURSION) and (LLevel <= FMaxNesting);
  if not Result and not FDeepQuiet then
    ErrorTooDeep;
end;

// EnterGuard's row, in a routine of its own: the message's string there
// would give every guarded entry a finalization frame.
procedure TPasParser.ErrorTooDeep;
begin
  FDeepQuiet := True;
  if FDepth > PAS_MAX_RECURSION then
    ErrorCode('F2084', Format('Nesting too deep: over %d levels',
      [PAS_MAX_RECURSION]), NIL_NODE)
  else
    ErrorCode('F2084', Format('Nesting too deep: over %d levels',
      [FMaxNesting]), NIL_NODE);
end;

procedure TPasParser.LeaveGuard;
begin
  Dec(FDepth);
end;

function TPasParser.Level: Integer;
begin
  Result := FDepth + FSpine;
end;

function TPasParser.CheckDeep(ANode: Integer): Integer;
begin
  Result := ANode;
  if FH + Level > FPeak then
  begin
    FPeak := FH + Level;
    if FPeak > FMaxNesting then
      Result := CutDeep(ANode);
  end;
end;

{ Deep input (spec 1.4.1). The analysis walks the tree recursively, so the
  tree's height is the stack it costs; a left-associative operator chain or
  a selector chain (`I + I + ...`, `P^^^...`, `A[0][0]...`, `R.B.B...`) is
  built by a loop, not a recursion, and EnterGuard never sees it. So every
  expression routine keeps the height of what it built (FH) and each loop
  step and selector asks CheckDeep; past FMaxNesting (PasMaxNesting):
  - one F2084 at the token the limit was passed at;
  - the expression so far goes under an nkError, which runs over the rest of
    the expression (SkipCut);
  - what the enclosing constructs report AT the token the skip stopped at
    is the cut's consequence and not recorded (FCutStop), and parsing goes
    on. The constructs that close over the cut (the call, index or
    parenthesis it was in, past the `)` the skip stopped at) cost no second
    row: they add a level or so each, and FPeak is the cut's height plus
    DEEP_SLACK - only a chain that goes on growing past that asks again.
  The node keeps its height: the analysis walks it, at most this deep. }
function TPasParser.CutDeep(ANode: Integer): Integer;
var
  LFirst, LLeft: Integer;
begin
  if FPos = FCutStop then
    Exit(ANode);   // still at the last cut's stop: an enclosing loop's step
  ErrorCode('F2084', Format('Expression too complex: nested over %d levels',
    [FMaxNesting]), NIL_NODE);
  // The leftmost token of the subtree: a node's own FirstToken is not its
  // left edge (an operator's, a member's dot), the first child's may be.
  LFirst := FB.FirstTokenOf(ANode);
  LLeft := FB.FirstChild(ANode);
  while LLeft <> NIL_NODE do
  begin
    if FB.FirstTokenOf(LLeft) < LFirst then
      LFirst := FB.FirstTokenOf(LLeft);
    LLeft := FB.FirstChild(LLeft);
  end;
  Result := SkipCut(LFirst, False);
  FB.Adopt(Result, ANode);
  Inc(FH);
  FPeak := FH + Level + DEEP_SLACK;
end;

{ The rest of a construct cut for depth: the tokens up to its end, under an
  nkError from AFirst. The end is, outside any `begin` / `case` / `try` /
  `asm` / `record` / `repeat` or class-like body the skipped text opens and
  outside any parenthesis or bracket it opens:
  - a `)` or `]` it did not open - the enclosing call, index, parenthesis,
    attribute or ancestor list, which goes on;
  - a `;`, `end`, `until`, `finally`, `except`, a section word or the
    file's end;
  - an `else` of no `if` the skip passed;
  - for an expression (not AStmt) also `then`, `do`, `of`, `to`, `downto` -
    the clause word after it; a statement contains those. }
function TPasParser.SkipCut(AFirst: Integer; AStmt: Boolean): Integer;

  // `class` / `object` / `interface` / `dispinterface` opening a body that
  // `end` closes: after `=` (or `packed`), not a forward declaration
  // (`class;`, `class(TBase);`), not `class of`.
  function BodyAhead: Boolean;
  var
    LOff, LParens: Integer;
  begin
    Result := False;
    if not (VisKind(FPos - 1) in [tkEqual, tkPacked]) then
      Exit;
    LOff := 1;
    if PeekKind(LOff) = tkLParen then
    begin
      LParens := 0;
      repeat
        case PeekKind(LOff) of
          tkLParen:
            Inc(LParens);
          tkRParen:
            Dec(LParens);
          tkEndOfFile, tkSemicolon:
            Exit;
        end;
        Inc(LOff);
      until LParens = 0;
    end;
    Result := not (PeekKind(LOff) in [tkSemicolon, tkOf, tkEndOfFile]);
  end;

var
  LBlocks, LParens, LIfs: Integer;
  LOut: Boolean;
begin
  Result := FB.AddNode(nkError, NIL_NODE, AFirst);
  LBlocks := 0;
  LParens := 0;
  LIfs := 0;
  while True do
  begin
    LOut := (LBlocks = 0) and (LParens = 0);
    case CurKind of
      tkEndOfFile, tkImplementation, tkInitialization, tkFinalization:
        Break;
      tkBegin, tkCase, tkTry, tkAsm, tkRecord, tkRepeat:
        Inc(LBlocks);
      tkClass, tkObject, tkInterface, tkDispinterface:
        if BodyAhead then
          Inc(LBlocks);
      tkEnd, tkUntil:
        if LBlocks = 0 then
          Break
        else
          Dec(LBlocks);
      tkLParen, tkLBracket:
        Inc(LParens);
      tkRParen, tkRBracket:
        if LParens > 0 then
          Dec(LParens)
        else if LBlocks = 0 then
          Break;
      tkSemicolon, tkFinally, tkExcept:
        if LOut then
          Break;
      tkIf:
        if LOut then
          Inc(LIfs);
      tkThen:
        if LOut and not AStmt and (LIfs = 0) then
          Break;
      tkElse:
        if LOut then
          if LIfs > 0 then
            Dec(LIfs)
          else
            Break;
      tkDo, tkOf, tkTo, tkDownto:
        if LOut and not AStmt then
          Break;
    end;
    Next;
  end;
  FB.SetLast(Result, FPos - 1);
  FCutStop := FPos;
end;

{ Past a guard the parse used to take a token, give an nkError and return:
  each level above then tried the next token and failed again - a row each,
  hundreds of thousands for a deep nest. The rest of the construct goes
  instead, one row (EnterGuard's). }
function TPasParser.GuardSkip: Integer;
var
  LStart: Integer;
begin
  LeaveGuard;
  LStart := FPos;
  Result := SkipCut(LStart, False);
  if FPos = LStart then
  begin
    Next;   // a construct takes at least one token
    FB.SetLast(Result, FPos - 1);
  end;
end;

function TPasParser.CutStatement: Integer;
var
  LFirst: Integer;
begin
  LFirst := FPos;
  if not FDeepQuiet then
  begin
    FDeepQuiet := True;
    ErrorCode('F2084', Format('Nesting too deep: over %d levels',
      [FMaxNesting]), NIL_NODE);
  end;
  Result := SkipCut(LFirst, True);
  // A stray `)` or `]` where a statement was due: the skip stops there
  // without a step, and a statement must take at least one token.
  if (FPos = LFirst) and (CurKind in [tkRParen, tkRBracket]) then
  begin
    Next;
    FB.SetLast(Result, FPos - 1);
  end;
end;

function TPasParser.PeekKind(AOffset: Integer): TPasTokenKind;
var
  LIdx: Integer;
begin
  LIdx := FPos + AOffset;
  if LIdx > FLast then
    LIdx := FLast;
  Result := VisKind(LIdx);
end;

function TPasParser.CurText: string;
begin
  Result := FSrc.VisibleText(FPos);
end;

procedure TPasParser.Next;
begin
  // Clears CloseGeneric's split first - the FPos step below then moves past
  // the whole fused '>=' token, exactly the step an ordinary '>' would take.
  FSplitEq := False;
  if FPos = FCutStop then
    FCutStop := -1;   // past a cut's stop: its consequences are over
  if FPos < FLast then
    Inc(FPos);
end;

function TPasParser.Expect(AKind: TPasTokenKind; const AWhat: string): Boolean;
begin
  Result := CurKind = AKind;
  if Result then
    Next
  // At the end of the file every construct still open wants its `end`:
  // dcc says `'END' expected but end of file found` once (dcc64 37.0,
  // 2026-12-12).
  else if (AKind = tkEnd) and (CurKind = tkEndOfFile) and
          ReportedHere(AWhat + ' expected') then
  else
    ErrorExpected(AWhat);
end;

{ A statement's keyword after its expression - `then`, `of`, `to`, `do`:
  missing before a literal, `nil`, `(` or a statement word dcc says `E2066
  Missing operator or semicolon` (`if X = 1 begin`, `case X 1:`, `for X
  := 1 10`), before a name or anything else `E2029 'THEN' expected` (05,
  MissingSeparator's rule inside parentheses; dcc64 37.0, 2026-12-02). }
function TPasParser.ExpectAfterExpr(AKind: TPasTokenKind;
  const AWhat: string): Boolean;
begin
  Result := CurKind = AKind;
  if Result then
    Next
  else
    MissingSeparator(AWhat, NIL_NODE, True);
end;

// F8: an `end` where the module's `end.` belongs, with no `.` after it and
// text behind it, is a stray one - an extra `end;` in a routine body, or a
// construct broken above it. dcc stops there (`"." expected`); an editor's
// parse says the same and goes on with the section, instead of leaving the
// rest of the file in no node. `end;` or `end` at the end of the file is
// left to the caller's Expect.
function TPasParser.SkipStrayEnd: Boolean;
var
  LAfter: Integer;
begin
  Result := False;
  if (CurKind <> tkEnd) or (PeekKind(1) = tkDot) then
    Exit;
  LAfter := 1;
  if PeekKind(1) = tkSemicolon then
    LAfter := 2;
  if PeekKind(LAfter) = tkEndOfFile then
    Exit;
  Next;
  Error('"." expected');
  if CurKind = tkSemicolon then
    Next;
  Result := True;
end;

function TPasParser.IsWord(const AWord: string): Boolean;
begin
  // Slice compare - no CurText copy. This runs per token in decl-heavy code.
  Result := (CurKind = tkIdentifier) and FSrc.VisibleTextEquals(FPos, AWord);
end;

function TPasParser.AdjacentNext: Boolean;
begin
  // True when the next visible token is raw-adjacent to the current one
  // (same file, consecutive raw indices - no trivia between).
  Result := (FPos < FLast) and
    (FSrc.Visible[FPos + 1].FileId = FSrc.Visible[FPos].FileId) and
    (FSrc.Visible[FPos + 1].TokenIndex = FSrc.Visible[FPos].TokenIndex + 1);
end;

function TPasParser.AdjacentPrev: Boolean;
begin
  Result := (FPos > 0) and
    (FSrc.Visible[FPos - 1].FileId = FSrc.Visible[FPos].FileId) and
    (FSrc.Visible[FPos - 1].TokenIndex = FSrc.Visible[FPos].TokenIndex - 1);
end;

function TPasParser.CaretLetterNext: Boolean;
begin
  // At a tkCaret: is this `^M` - a raw-adjacent one-character identifier?
  Result := AdjacentNext and (PeekKind(1) = tkIdentifier) and
    (FSrc.VisibleToken(FPos + 1).Len = 1);
end;

function TPasParser.CaretWidth: Integer;
begin
  // Tokens one caret element occupies: `^[` is one, `^M` is two.
  if CurKind = tkCaretChar then
    Result := 1
  else
    Result := 2;
end;

procedure TPasParser.SkipCaret;
begin
  if CurKind = tkCaret then
    Next;
  Next;
end;

function TPasParser.StringElementFollows(AIdx: Integer): Boolean;
var
  LKind: TPasTokenKind;
begin
  // Does another string element (B.6.1) start at visible index AIdx?
  if AIdx > FLast then
    Exit(False);
  LKind := VisKind(AIdx);
  Result := LKind in [tkStringLiteral, tkMultilineString, tkControlChar,
    tkCaretChar];
  if (not Result) and (LKind = tkCaret) and (AIdx < FLast) and
     (VisKind(AIdx + 1) = tkIdentifier) and
     (FSrc.VisibleToken(AIdx + 1).Len = 1) and
     (FSrc.Visible[AIdx + 1].FileId = FSrc.Visible[AIdx].FileId) and
     (FSrc.Visible[AIdx + 1].TokenIndex = FSrc.Visible[AIdx].TokenIndex + 1)
  then
    Result := True;
end;

// Does a string element at AIdx continue the literal ending at AIdx - 1?
// Only written against it: whitespace or a comment between two elements
// ends the literal (`'a' 'b'`, `'a' #13`, `#13 #10`, `'a'(*x*)'b'` are
// E2066 Missing operator or semicolon at the second; B.6.1, dcc64 37.0,
// 2026-12-11).
function TPasParser.StringElementJoins(AIdx: Integer): Boolean;
begin
  Result := (AIdx > 0) and StringElementFollows(AIdx) and
    (FSrc.Visible[AIdx].FileId = FSrc.Visible[AIdx - 1].FileId) and
    (FSrc.Visible[AIdx].TokenIndex = FSrc.Visible[AIdx - 1].TokenIndex + 1);
end;

procedure TPasParser.SkipStringElements;
begin
  // Consume every adjacent string element after the first one.
  while StringElementJoins(FPos) do
    if CurKind = tkCaret then
      SkipCaret
    else
      Next;
end;

procedure TPasParser.ErrorAt(AVis: Integer; const AMsg: string);
begin
  if AVis = FCutStop then
    Exit;   // a cut's consequence - see Error
  if FDiagCount = Length(FDiags) then
    SetLength(FDiags, Length(FDiags) * 2 + 8);
  FDiags[FDiagCount].VisIndex := AVis;
  FDiags[FDiagCount].Msg := AMsg;
  FDiags[FDiagCount].Code := '';
  FDiags[FDiagCount].Node := NIL_NODE;
  Inc(FDiagCount);
end;

procedure TPasParser.ErrorCode(const ACode, AMsg: string; ANode: Integer);
begin
  if FPos = FCutStop then
  begin
    Error(AMsg);   // not recorded; the stall guard's step
    Exit;
  end;
  Error(AMsg);
  FDiags[FDiagCount - 1].Code := ACode;
  FDiags[FDiagCount - 1].Node := ANode;
end;

{ Spec 05 (dcc64 37.0, local/probe-park/sa2-stmt S1-S42, A1-A20, H53): where
  an expression or a statement is complete and no `;`, `)` or operator
  follows, dcc says `E2066 Missing operator or semicolon` when the next token
  is a literal, `nil`, `(` or one of begin, if, for, while, repeat, case,
  with, raise, goto - or an identifier, outside parentheses only (`Foo(1, G
  M4)` and `(1 G)` are ')' expected); any other token (`)`, `@`, `not`,
  `var`, `try`, `inherited`, `do`) is E2029 "X expected but Y found". }
function TPasParser.AtMissingOperator(AInParens: Boolean): Boolean;
begin
  Result := CurKind in [tkIntLiteral, tkRealLiteral, tkStringLiteral,
    tkMultilineString, tkControlChar, tkCaretChar, tkNil, tkLParen, tkBegin,
    tkIf, tkFor, tkWhile, tkRepeat, tkCase, tkWith, tkRaise, tkGoto];
  if not Result and not AInParens then
    Result := CurKind = tkIdentifier;
end;

procedure TPasParser.MissingSeparator(const AWant: string; ANode: Integer;
  AInParens: Boolean);
var
  LE2066: Boolean;
begin
  // One report per token: `G := (1 2)` misses the `)` and then the `;` at
  // the same `2`, and dcc says it once - an E2066 is never added where a
  // diagnostic stands, nor anything after one.
  LE2066 := AtMissingOperator(AInParens);
  if (FDiagCount > 0) and (FDiags[FDiagCount - 1].VisIndex = FPos) and
     (LE2066 or (FDiags[FDiagCount - 1].Code = 'E2066')) then
    Exit;
  if LE2066 then
    ErrorCode('E2066', 'Missing operator or semicolon', ANode)
  else
    ErrorExpected(AWant);
end;

{ B.x (DeclSection): a `var`, `threadvar`, `const`, `resourcestring` or
  `type` word needs a declaration after it - `var` then `const`, `type`
  then `begin`, `resourcestring` then `threadvar` are each `E2029
  Identifier expected but 'CONST' found` at that token (dcc64 37.0, spec
  audit g1 EmptyVar, EmptyRs). In a class or a record a visibility word may
  end a `const` or `type` section at once (`const public` compiles, sa2-decl
  S1, S6) - it is an identifier token, so it passes here; a struct's `var`
  is not asked (ParseVarSection). An attribute group passes too: what it
  stands before is judged where it is read. }
procedure TPasParser.EmptySectionCheck;
begin
  if not (CurKind in [tkIdentifier, tkLBracket]) then
    ErrorFound('identifier');
end;

procedure TPasParser.Error(const AMsg: string);
begin
  if FPos = FCutStop then
  begin
    // What the constructs around a cut report where it stopped (CutDeep).
    // Still a step of the stall guard below, the caller may repeat - but
    // every enclosing level reports here once as it unwinds, up to the
    // recursion limit, and moving on early would record the rest.
    if FPos = FStuckPos then
    begin
      Inc(FStuckCount);
      if FStuckCount > 2 * PAS_MAX_RECURSION then
      begin
        FStuckCount := 0;
        Next;
      end;
    end
    else
    begin
      FStuckPos := FPos;
      FStuckCount := 0;
    end;
    Exit;
  end;
  if FDiagCount = Length(FDiags) then
    SetLength(FDiags, Length(FDiags) * 2 + 8);
  FDiags[FDiagCount].VisIndex := FPos;
  FDiags[FDiagCount].Msg := AMsg;
  FDiags[FDiagCount].Code := '';
  FDiags[FDiagCount].Node := NIL_NODE;
  Inc(FDiagCount);
  // Anti-stall guard: repeated errors at one position mean some recovery
  // path is not consuming - force progress rather than loop forever.
  if FPos = FStuckPos then
  begin
    Inc(FStuckCount);
    if FStuckCount > 50 then
    begin
      FStuckCount := 0;
      Next;
    end;
  end
  else
  begin
    FStuckPos := FPos;
    FStuckCount := 0;
  end;
end;

{ E1030 `Invalid compiler directive: 'X'` (AUpper: the word upper-cased) or
  E2070 `Unknown directive: 'x'` at the current token. }
procedure TPasParser.ErrorDirective(const ACode: string; AUpper: Boolean);
var
  LText: string;
begin
  LText := CurText;
  if ACode = 'E2070' then
    ErrorCode(ACode, 'Unknown directive: ''' + LText + '''', NIL_NODE)
  else
  begin
    if AUpper then
      LText := UpperCase(LText);
    ErrorCode(ACode, 'Invalid compiler directive: ''' + LText + '''', NIL_NODE);
  end;
end;

{ The E2029 of a type slot's end - "';' expected, found "of"" - at AVis. }
procedure TPasParser.ErrorSlotEnd(AVis: Integer; ASlot: TPasTypeSlot;
  const AFound: string);
begin
  ErrorAt(AVis, SlotEndText(ASlot) + ' expected, found ' + AFound);
end;

procedure TPasParser.ErrorExpected(const AWhat: string);
begin
  Error(AWhat + ' expected');
end;

procedure TPasParser.ErrorFound(const AWhat: string);
begin
  Error(AWhat + ' expected, found "' + CurText + '"');
end;

{ Spec 3.1.1 / 11.1: a declaration part and a structure's body hold no empty
  declaration. A `;` where a declaration may stand - `program M; ;`,
  `procedure P; ; begin`, `end;;`, `var X: Integer;;` - is `E2029
  Declaration expected but ';' found`, one in a member list (`F: Integer;;`
  in a class, record, interface or object body) `E2029 'END' expected but
  ';' found`, at the `;` (dcc64 / dcc32 37.0, dcc32 35.0). dcc goes on after
  it as if it were not there (a `uses` clause right after `interface ;` is
  still the section's) and says a run of them on one line once. The token
  is consumed; it belongs to no node. AWhat: 'declaration' or '"end"'. }
procedure TPasParser.StraySemicolon(const AWhat: string);
var
  LMsg: string;
  LIdx: Integer;
  LSameLine: Boolean;
begin
  LMsg := AWhat + ' expected, found ";"';
  LSameLine := (FDiagCount > 0) and (FDiags[FDiagCount - 1].Msg = LMsg) and
    (FDiags[FDiagCount - 1].VisIndex < FPos);
  if LSameLine then
    for LIdx := FDiags[FDiagCount - 1].VisIndex + 1 to FPos do
      if LineBreakBefore(LIdx) then
      begin
        LSameLine := False;
        Break;
      end;
  // The `;` that ends a token already reported (`program 123;`) is that
  // report's, not one of its own.
  if not LSameLine and not ((FDiagCount > 0) and
     (FDiags[FDiagCount - 1].VisIndex = FPos - 1)) then
    Error(LMsg);
  Next;
end;

{ Spec 17.2.1: in an anonymous method's declaration part, after the one
  `E2029 Declaration expected` a token that starts no declaration gives, dcc
  reads on silently to the next section word (`var`, `const`, `type`,
  `label`, a routine's head) or `begin`, and resumes there; an `end` met
  first is `E2029 Declaration expected but 'END' found` and the compile
  stops (E2226, ParseRoutineBody). `Q := procedure(P); N := 1;` NEWLINE
  `end.` is the E2067, that E2029 at `end` and the E2226 (dcc64 37.0,
  2026-12-18). Called after the error was said; True when it skipped (only
  in such a declaration part). }
function TPasParser.SkipAnonDecls: Boolean;
begin
  Result := FAnonDecls;
  if not Result then
    Exit;
  FAnonSkipped := True;
  while not (CurKind in [tkEndOfFile, tkBegin, tkAsm, tkEnd, tkType, tkConst,
    tkResourcestring, tkVar, tkThreadvar, tkLabel, tkProcedure, tkFunction,
    tkConstructor, tkDestructor, tkClass]) do
    Next;
end;

{ After a type or a variable declaration and its hints dcc reads more hint
  directives: a name where the `;` belongs - the next declaration with this
  one's `;` missing - is `E1030 Invalid compiler directive: 'U'` at the
  name (`T = Integer` newline `U = Byte;`, `X: Integer` newline `Y: Byte;`;
  dcc64 37.0), a directive's too (`F: Integer stdcall;`); `absolute`, which
  dcc knows after a variable only, is `E2029 ';' expected but identifier
  'absolute' found` (a field's, a type's; dcc64 37.0, 2026-12-02). A
  section word in a structure ends the list as before. }
// Does a diagnostic stand at the current token already?
function TPasParser.AtReported: Boolean;
begin
  Result := (FDiagCount > 0) and (FDiags[FDiagCount - 1].VisIndex = FPos);
end;

// Does a diagnostic with the message AMsg stand at the current token?
function TPasParser.ReportedHere(const AMsg: string): Boolean;
var
  LIdx: Integer;
begin
  LIdx := FDiagCount - 1;
  while (LIdx >= 0) and (FDiags[LIdx].VisIndex = FPos) do
  begin
    if FDiags[LIdx].Msg = AMsg then
      Exit(True);
    Dec(LIdx);
  end;
  Result := False;
end;

function TPasParser.ExpectDeclEnd: Boolean;
begin
  Result := CurKind = tkSemicolon;
  if Result then
    Next
  else if (CurKind = tkIdentifier) and not IsVisibilityWord then
  begin
    // Not twice: the name may be reported already (an unfinished
    // structure's next type, E2169 / E2070).
    if AtReported then
    else if IsWord('absolute') then
      ErrorExpected('";"')
    else
      ErrorDirective('E1030', False);
  end
  // One position is reported once (spec 5): a structure left unclosed at a
  // section word has said its `end` there.
  else if not AtReported then
    ErrorExpected('";"');
end;

{ The `;` after a constant's, resource string's or variable's initializer
  AInit, the expression ending at AAfter - 1 (05 / B.4; dcc64 37.0,
  2026-12-11): missing before a literal, `nil`, `(` or a statement word
  (`const A = 1` then `begin`) it is `E2066 Missing operator or
  semicolon`, MissingSeparator's rule inside parentheses - before a name,
  `const`, `var`, `type` or `procedure` it is `';' expected`. After a
  typed constant's `( ... )` aggregate, or hint directives, the expression
  is closed: `';' expected` before anything - and so where the expression
  already stopped with a report at this token (`C: R = (X 1)`). }
function TPasParser.ExpectInitEnd(AInit, AAfter: Integer): Boolean;
begin
  Result := CurKind = tkSemicolon;
  if Result then
    Next
  else if (AInit <> NIL_NODE) and (FPos = AAfter) and
          (FB.Kind(AInit) <> nkAggregate) and
          not ((FDiagCount > 0) and (FDiags[FDiagCount - 1].VisIndex = FPos)) then
    MissingSeparator('";"', NIL_NODE, True)
  // No initializer at all, said at this token (`V: Integer =` then
  // `begin`): that row alone, as dcc's one (E2195 / E2026; dcc64 37.0,
  // 2026-12-11).
  else if (AInit <> NIL_NODE) and (FB.Kind(AInit) = nkError) and
          AtReported then
  else
    ErrorExpected('";"');
end;

{ The target of `class of` / `type of` (15.2, 15.2.2) is a type NAME: a
  keyword type (`class of string`, `type of file`) is `E2029 Identifier
  expected`, generic arguments written in place (`class of TG<Integer>`,
  `type of TList<Integer>`) `';' expected but '<' found` - an alias of the
  instance is the way (dcc64 37.0, 2026-12-02 / 2026-11-29). The target is
  read on either way. }
procedure TPasParser.CheckClassOfTarget;
var
  LIdx: Integer;
begin
  if CurKind in [tkString, tkFile] then
  begin
    ErrorFound('identifier');
    Exit;
  end;
  LIdx := FPos;
  while (LIdx <= FLast) and (VisKind(LIdx) in [tkIdentifier, tkDot]) do
    Inc(LIdx);
  if (LIdx > FPos) and (LIdx <= FLast) and (VisKind(LIdx) = tkLess) then
    ErrorAt(LIdx, '";" expected, found "<"');
end;

{ TPasParser - expressions --------------------------------------------------- }

// AEqualEnds: a top-level `=` ends the expression instead of comparing - the
// upper bound of a subrange that closes a var's or typed constant's type,
// where `=` introduces the initializer (see ParseTypeExpr). The other
// relational operators still chain: `const A: False..1 < 2 = True;` has the
// bound `1 < 2`. A `=` inside parentheses or brackets is the nested
// expression's own.
function TPasParser.ParseExpression(AEqualEnds: Boolean): Integer;
var
  LOp, LRight, LH: Integer;
  LNegated, LTypeTest, LTypeName: Boolean;
begin
  Result := ParseSimpleExpr;
  while True do
  begin
    LNegated := False;
    case CurKind of
      tkEqual, tkNotEqual, tkLess, tkGreater, tkLessEqual, tkGreaterEqual,
      tkIn:
        begin
          if AEqualEnds and (CurKind = tkEqual) then
            Break;
          LOp := FPos;
        end;
      tkIs:
        begin
          LOp := FPos;
          // "is not" (4.9.1) - negation consumed after the operator below.
        end;
      tkNot:
        begin
          // "not in" (4.9.1)
          if PeekKind(1) <> tkIn then
            Break;
          LNegated := True;
          Next; // 'not'
          LOp := FPos; // 'in'
        end;
    else
      Break;
    end;
    Next; // operator
    LH := FH;
    LTypeTest := VisKind(LOp) = tkIs;
    LTypeName := False;
    if LTypeTest and (CurKind = tkNot) then
    begin
      LNegated := True;
      Next;
    end;
    // The one exception dcc makes to the precedence table (4.9, dcc64 37.0
    // probed): a TYPE NAME on the right of `is` (`is not` alike) ends that
    // operand, and the test goes on as the LEFT operand of the multiplicative
    // and additive operators after it - `O is TFoo and C` is `(O is TFoo) and
    // C`, `O is TFoo or C and D` is `(O is TFoo) or (C and D)`. Any other
    // right operand follows the table: `O is TFooClass(CV) and C` is `O is
    // (TFooClass(CV) and C)`, E2015, while `O is TFooClass(CV)` compiles.
    // Which names are types is not known here, so a NAME-SHAPED operand is
    // taken for one; the valid code that groups differently needs a
    // name-shaped VALUE whose overloaded operator yields a class reference
    // (`O is R and C`, R a record - docs/coverage.md, 4.9).
    if LTypeTest then
    begin
      LRight := ParseFactor;
      LTypeName := IsNameShaped(LRight);
      if not LTypeName then
        LRight := ParseSimpleExprFrom(ParseTermFrom(LRight));
    end
    else
      LRight := ParseSimpleExpr;
    Result := MakeBinary(LOp, Result, LRight);
    if LNegated then
      FB.AddFlag(Result, nfNegated);
    if LH > FH then
      FH := LH;
    Inc(FH);
    Result := CheckDeep(Result);
    if LTypeName then
      Result := ParseSimpleExprFrom(ParseTermFrom(Result));
  end;
end;

// A type name written as an expression: an Ident, a Member chain over one
// (`System.TObject`, `TFoo.TInner`) and type arguments on either
// (`TBox<Integer>`, `TBox<Integer>.TInner`). A call, an index, a deref, a
// parenthesis or a literal is a value for dcc too: `O is (TFoo)` compiles,
// `O is (TFoo) and C` is E2015 - the table's grouping.
function TPasParser.IsNameShaped(ANode: Integer): Boolean;
begin
  while (ANode <> NIL_NODE) and (FB.Kind(ANode) in [nkMember, nkTypeArgs]) do
    ANode := FB.FirstChild(ANode);
  Result := (ANode <> NIL_NODE) and (FB.Kind(ANode) = nkIdent);
end;

function TPasParser.ParseSimpleExpr: Integer;
begin
  Result := ParseSimpleExprFrom(ParseTerm);
end;

function TPasParser.MakeBinary(AOp, ALeft, ARight: Integer): Integer;
begin
  Result := FB.AddNode(nkBinaryOp, NIL_NODE, AOp);
  FB.SetAux(Result, AOp);
  FB.Adopt(Result, ALeft);
  FB.Adopt(Result, ARight);
  FB.SetLast(Result, FPos - 1);
end;

{ A long chain of literal operands joined by `+` - `'..' + '..' + ...`, the
  shape a long embedded text takes, since one literal holds 255 characters at
  most, or `1 + 1 + ...` - is built BALANCED: the compiler folds it as it
  reads it and takes it at any length (spec 1.4.1, 53,198 terms before it
  ran out of memory), so a left spine as long as the chain would refuse
  valid text at the depth limit. Concatenation and the addition of literals
  are associative, so the value is the same; every operand stays a leaf, in
  order, under nkBinaryOp nodes of the chain's own `+` tokens, and the
  tree is about log2 of the chain deep. Only a chain of LIT_CHAIN_MIN pairs
  or more - real code reaches 118 operands - so the shape every other
  expression has is untouched; and only the run of `+ literal` pairs right
  after ALeft, each literal of ALeft's kind (string elements, or integers)
  and not followed by anything that binds tighter than `+` (a selector, a
  multiplying operator). What follows the run goes on as usual, over it. }
function TPasParser.ParseLiteralChain(ALeft: Integer): Integer;
const
  LIT_CHAIN_MIN = 128;
  STR_ELEMENTS = [tkStringLiteral, tkMultilineString, tkControlChar];
var
  LLeaves, LLast, LOps: TArray<Integer>;
  LStr: Boolean;
  LOff, LAt, LPairs, LIdx: Integer;

  function Build(ALo, AHi: Integer; out AH: Integer): Integer;
  var
    LMid, LHl, LHr: Integer;
  begin
    if ALo = AHi then
    begin
      AH := 1;
      Exit(LLeaves[ALo]);
    end;
    // Leaves ALo..LMid-1 on the left, LMid..AHi on the right, joined by
    // the `+` written before leaf LMid.
    LMid := (ALo + AHi + 1) shr 1;
    Result := FB.AddNode(nkBinaryOp, NIL_NODE, LOps[LMid]);
    FB.SetAux(Result, LOps[LMid]);
    FB.Adopt(Result, Build(ALo, LMid - 1, LHl));
    FB.Adopt(Result, Build(LMid, AHi, LHr));
    FB.SetLast(Result, LLast[AHi]);
    if LHl > LHr then
      AH := LHl + 1
    else
      AH := LHr + 1;
  end;

begin
  Result := ALeft;
  LStr := FB.Kind(ALeft) = nkStrLit;
  LOff := 0;
  LPairs := 0;
  while PeekKind(LOff) = tkPlus do
  begin
    LAt := LOff + 1;
    if LStr then
    begin
      if not (PeekKind(LAt) in STR_ELEMENTS) then
        Break;
      while PeekKind(LAt) in STR_ELEMENTS do
        Inc(LAt);
    end
    else
    begin
      if PeekKind(LAt) <> tkIntLiteral then
        Break;
      Inc(LAt);
    end;
    if PeekKind(LAt) in PAS_MUL_OPS + [tkDot, tkLBracket, tkLParen, tkCaret,
      tkCaretChar, tkLess] then
      Break;
    Inc(LPairs);
    LOff := LAt;
  end;
  if LPairs < LIT_CHAIN_MIN then
    Exit;
  SetLength(LLeaves, LPairs + 1);
  SetLength(LLast, LPairs + 1);
  SetLength(LOps, LPairs + 1);
  LLeaves[0] := ALeft;
  LLast[0] := FPos - 1;
  for LIdx := 1 to LPairs do
  begin
    LOps[LIdx] := FPos;
    Next;   // '+'
    if LStr then
    begin
      LLeaves[LIdx] := FB.AddNode(nkStrLit, NIL_NODE, FPos);
      Next;
      SkipStringElements;
    end
    else
    begin
      LLeaves[LIdx] := FB.AddNode(nkIntLit, NIL_NODE, FPos);
      Next;
    end;
    FB.SetLast(LLeaves[LIdx], FPos - 1);
    LLast[LIdx] := FPos - 1;
  end;
  Result := CheckDeep(Build(0, LPairs, FH));
end;

function TPasParser.ParseSimpleExprFrom(ALeft: Integer): Integer;
var
  LOp, LH: Integer;
begin
  Result := ALeft;
  if (CurKind = tkPlus) and (FB.Kind(ALeft) in [nkStrLit, nkIntLit]) then
    Result := ParseLiteralChain(ALeft);
  while CurKind in PAS_ADD_OPS do
  begin
    LOp := FPos;
    Next;
    LH := FH;
    Result := MakeBinary(LOp, Result, ParseTerm);
    if LH > FH then
      FH := LH;
    Inc(FH);
    Result := CheckDeep(Result);
  end;
end;

function TPasParser.ParseTerm: Integer;
begin
  Result := ParseTermFrom(ParseFactor);
end;

function TPasParser.ParseTermFrom(ALeft: Integer): Integer;
var
  LOp, LH: Integer;
begin
  Result := ALeft;
  while CurKind in PAS_MUL_OPS do
  begin
    LOp := FPos;
    Next;
    LH := FH;
    Result := MakeBinary(LOp, Result, ParseFactor);
    if LH > FH then
      FH := LH;
    Inc(FH);
    Result := CheckDeep(Result);
  end;
end;

function TPasParser.ParseRangeElem: Integer;
var
  LRange, LH: Integer;
begin
  Result := ParseExpression;
  if CurKind = tkDotDot then
  begin
    LH := FH;
    LRange := FB.AddNode(nkRange, NIL_NODE, FPos);
    FB.Adopt(LRange, Result);
    Next;
    FB.Adopt(LRange, ParseExpression);
    FB.SetLast(LRange, FPos - 1);
    Result := LRange;
    if LH > FH then
      FH := LH;
    Inc(FH);
  end;
end;

function TPasParser.ParseFactor: Integer;
var
  LNode, LChild, LStart, LH, LPeak: Integer;
begin
  LStart := FPos;
  if not EnterGuard then
  begin
    Result := GuardSkip;
    FH := 1;
    Exit;
  end;
  try
  // 3.1.3: dcc reads an inline declaration as an OPERAND of no value
  // wherever an expression starts - `I := (var X := 1);` is E2010 'Integer'
  // and 'procedure, untyped pointer or untyped parameter', and X is declared
  // from there on; `(var X := 1);` alone compiles. Read so when the word
  // does not start a line and a name follows: at a line's start it is the
  // next statement after an operand not yet typed (`var A :=` and then
  // `var B := 5;`), kept for it as FACTOR_KEEPS keeps every statement word.
  if (CurKind in [tkVar, tkConst]) and (PeekKind(1) = tkIdentifier) and
     not TokenStartsLine(FPos) then
  begin
    Result := ParseInlineVar(CurKind = tkConst);
    FH := 1;
    Exit;
  end;
  case CurKind of
    tkPlus, tkMinus, tkNot, tkAt:
      begin
        LNode := FB.AddNode(nkUnaryOp, NIL_NODE, LStart);
        FB.SetAux(LNode, LStart);
        Next;
        LChild := ParseFactor;
        FB.Adopt(LNode, LChild);
        FB.SetLast(LNode, FPos - 1);
        Inc(FH);
        Exit(LNode);
      end;
    tkIntLiteral:
      begin
        // Literals take selectors too: 42.ToString (XE3 helpers).
        Result := FB.AddNode(nkIntLit, NIL_NODE, LStart);
        Next;
        FH := 1;
        Exit(ParseSelectors(Result));
      end;
    tkRealLiteral:
      begin
        Result := FB.AddNode(nkRealLit, NIL_NODE, LStart);
        Next;
        FH := 1;
        Exit(ParseSelectors(Result));
      end;
    tkStringLiteral, tkMultilineString, tkControlChar:
      begin
        // Adjacent string elements concatenate into one literal (B.6.1);
        // helper calls on literals are legal: '.amazonaws.com'.Length
        // (Data.Cloud.AmazonAPI.pas).
        Result := FB.AddNode(nkStrLit, NIL_NODE, LStart);
        Next;
        SkipStringElements;
        FB.SetLast(Result, FPos - 1);
        FH := 1;
        Exit(ParseSelectors(Result));
      end;
    tkNil:
      begin
        // Even nil takes selectors: GetPaletteEntries(..., nil^)
        // (Vcl.Imaging.GIFImg.pas).
        Result := FB.AddNode(nkNilLit, NIL_NODE, LStart);
        Next;
        FH := 1;
        Exit(ParseSelectors(Result));
      end;
    tkCaret, tkCaretChar:
      begin
        // Operand position: caret control char (B.6.2). `^[ ^^ ^?` arrive
        // as one tkCaretChar token from the lexer; `^M` is tkCaret plus a
        // raw-adjacent ONE-letter identifier (dcc takes exactly one char:
        // `^Mx` is `^M` followed by a stray `x`). Either kind is a string
        // element and folds with adjacent '..', #n and further carets:
        // ^M^J, 'ab'^M#10'cd' are ONE literal (B.6.1).
        if (CurKind = tkCaret) and not CaretLetterNext then
        begin
          LNode := FB.AddNode(nkCaretChar, NIL_NODE, LStart);
          Next;
          if (CurKind = tkIdentifier) and AdjacentPrev then
          begin
            Error('"^" takes exactly one character');
            Next;
          end
          else
            Error('control character expected after "^"');
          FB.SetLast(LNode, FPos - 1);
          FH := 1;
          Exit(LNode);
        end;
        if not StringElementJoins(FPos + CaretWidth) then
        begin
          LNode := FB.AddNode(nkCaretChar, NIL_NODE, LStart);
          SkipCaret;
          FB.SetLast(LNode, FPos - 1);
          FH := 1;
          // A literal heads a designator like any other (B.8): `^A.IsLetter`
          // (audit E2-08).
          Exit(ParseSelectors(LNode));
        end;
        Result := FB.AddNode(nkStrLit, NIL_NODE, LStart);
        SkipCaret;
        SkipStringElements;
        FB.SetLast(Result, FPos - 1);
        FH := 1;
        Exit(ParseSelectors(Result));
      end;
    tkLParen:
      begin
        LNode := FB.AddNode(nkParen, NIL_NODE, LStart);
        Next;
        LChild := ParseExpression;
        FB.Adopt(LNode, LChild);
        if CurKind = tkRParen then
          Next
        else
          MissingSeparator('")"', LNode, True);
        FB.SetLast(LNode, FPos - 1);
        Inc(FH);
        Exit(ParseSelectors(LNode));
      end;
    tkLBracket:
      begin
        // Set/array constructor (B.9); elements may be ranges (a..b).
        LNode := FB.AddNode(nkSetCtor, NIL_NODE, LStart);
        Next;
        LH := 0;
        while not (CurKind in [tkRBracket, tkEndOfFile]) do
        begin
          FB.Adopt(LNode, ParseRangeElem);
          if FH > LH then
            LH := FH;
          if CurKind <> tkComma then
            Break;
          Next;
          // `[1, ]` - a `,` is followed by an element (B.9; dcc64 37.0,
          // 2026-12-11)
          if CurKind = tkRBracket then
            ErrorFound('expression');
        end;
        Expect(tkRBracket, '"]"');
        FB.SetLast(LNode, FPos - 1);
        FH := LH + 1;
        Exit(LNode);
      end;
    tkIf:
      begin
        // Inline-if expression (5.4.1): mandatory else. A missing `then`
        // or `else` is ExpectAfterExpr's: E2066 before a literal, `(` or a
        // statement word (`if B 1 else 2`, `if B then 1 2`), `'THEN'
        // expected` before a name or anything else (dcc64 37.0, 2026-12-11).
        LNode := FB.AddNode(nkInlineIf, NIL_NODE, LStart);
        Next;
        FB.Adopt(LNode, ParseExpression);
        LH := FH;
        ExpectAfterExpr(tkThen, '"then"');
        FB.Adopt(LNode, ParseExpression);
        if FH > LH then
          LH := FH;
        ExpectAfterExpr(tkElse, '"else"');
        FB.Adopt(LNode, ParseExpression);
        if LH > FH then
          FH := LH;
        Inc(FH);
        FB.SetLast(LNode, FPos - 1);
        Exit(LNode);
      end;
    tkInherited:
      begin
        LNode := FB.AddNode(nkInherited, NIL_NODE, LStart);
        Next;
        if CurKind = tkIdentifier then
        begin
          LChild := FB.AddNode(nkIdent, NIL_NODE, FPos);
          Next;
          FH := 1;
          LChild := ParseSelectors(LChild);
          FB.Adopt(LNode, LChild);
          FB.SetLast(LNode, FPos - 1);
          Inc(FH);
          Exit(LNode);
        end;
        FB.SetLast(LNode, FPos - 1);
        FH := 1;
        // Bare inherited can be selected directly:
        // inherited.AsExtended (FMX.Grid.Style.pas).
        Exit(ParseSelectors(LNode));
      end;
    tkProcedure, tkFunction:
      begin
        // Anonymous method literal (17.2.1). Params parse with the same
        // grammar (and same nkParams/nkParam shape) as a routine's, so the
        // resolver declares them like any parameter - `AIndex` inside a
        // `procedure(AIndex: Integer) begin ... end` literal is a real,
        // resolvable symbol, not opaque trivia (the retired v1 shape).
        // An anonymous method has no name. `procedure Q` here is the next
        // member or declaration, reached from an unfinished expression
        // (`const CI =` above it) - not consumed.
        if (PeekKind(1) = tkIdentifier) and not IsDirectiveWord(FPos + 1) then
        begin
          // Kept, so the node is empty: see the case's else below.
          ErrorFound('expression');
          LNode := FB.AddNode(nkError, NIL_NODE, FPos);
          FB.SetLast(LNode, FPos - 1);
          FH := 1;
          Exit(LNode);
        end;
        LNode := FB.AddNode(nkAnonMethod, NIL_NODE, LStart);
        // Its height is the depth its body reaches below it: FPeak from
        // here, the statements' recursion and the expressions in them.
        LPeak := FPeak;
        FPeak := Level;
        Next;
        if CurKind = tkLParen then
          FB.Adopt(LNode, ParseParamList(tkRParen));
        if CurKind = tkColon then
        begin
          Next;
          FB.Adopt(LNode, ParseTypeRef);
        end;
        // Directives before the body, each a child (6.5.1, 17.2.1):
        // function(AResult: HResult): HResult stdcall begin (Vcl.Edge.pas).
        // dcc64 37.0 takes the conventions, far, near, export, assembler and
        // varargs there, and the method's type follows them (a stdcall one
        // assigned to a plain `reference to` is E2010).
        ParseDirectiveRun(LNode, True);
        // An anonymous method's body is Pascal: `procedure(A: Integer) asm
        // end` is `E2029 Declaration expected but 'ASM' found` (17.2.1;
        // dcc64 37.0, 2026-12-15), read on as written.
        if CurKind = tkAsm then
          ErrorFound('declaration');
        // The body is a full routine body: anonymous methods may declare
        // locals - function(...): TValue var fx: Extended; begin ... end
        // (System.Bindings.EvalSys.pas) - and even nested routines.
        FB.Adopt(LNode, ParseRoutineBody(NIL_NODE));   // no name: see there
        FB.SetLast(LNode, FPos - 1);
        FH := FPeak - Level + 1;
        if LPeak > FPeak then
          FPeak := LPeak;
        Exit(LNode);
      end;
    tkIdentifier, tkString, tkFile:
      begin
        // tkString/tkFile: type keywords legal as cast/designator heads.
        // `string` takes a cast's `(` only: `string[10](S)` is `E2029 '('
        // expected but '[' found` (7.1.3; dcc64 37.0, 2026-12-15), read on.
        if (CurKind = tkString) and (PeekKind(1) = tkLBracket) then
          ErrorAt(FPos + 1, '"(" expected, found "["');
        LNode := FB.AddNode(nkIdent, NIL_NODE, LStart);
        Next;
        FH := 1;
        Exit(ParseSelectors(LNode));
      end;
  else
    ErrorFound('expression');
    Result := FB.AddNode(nkError, NIL_NODE, LStart);
    FH := 1;
    // Progress, unless the token is the next construct's: see FACTOR_KEEPS.
    // A token kept is not the error's either - `case ;`, `if else`: the
    // node is empty there, and the arm after it is not anchored inside it.
    if not (CurKind in FACTOR_KEEPS) then
    begin
      Next;
      // dcc reads the operand on past the keyword: `I := array[1..2];` is
      // `Expression expected but 'ARRAY' found` and the E2010 of a `Set`
      // value, `TG<array[1..2] of Char>.Create` its next row at the `of`
      // (4.1.2, dcc64 37.0, 2026-12-17). The operand read is the error's.
      if (VisKind(FPos - 1) = tkArray) and (CurKind = tkLBracket) then
      begin
        FB.Adopt(Result, ParseFactor);
        FB.SetLast(Result, FPos - 1);
        FH := 1;
      end;
    end
    else
      FB.SetLast(Result, FPos - 1);
  end;
  finally
    LeaveGuard;
  end;
end;

{ The token after a `.` as a member name (B.8): an identifier, `string` or
  `file`, or any reserved word - member position is unambiguous, so dcc
  accepts TAnimationType.In (FMX declares `&In`). But not the next
  declaration's head on its own line (`array[1.` typed above `Reserve: ...`),
  a variant branch's label excepted - it is followed by `: (` (`TKind.`
  NEWLINE `A: (B: Integer)`, dcc64 37.0), a field never; nor a keyword that
  starts or ends a construct on the next line (`Obj.` typed above `end;`, the
  most common completion state - taking it as the member lost the block,
  audit A1-03). One test for an expression's and a type's dotted names (audit
  B1-01). }
function TPasParser.AtMemberName: Boolean;
begin
  Result := ((CurKind in [tkIdentifier, tkString, tkFile]) or
      (IsKeyword(CurKind) and
       not ((CurKind in FACTOR_KEEPS) and TokenStartsLine(FPos)))) and
    (not AtLineDeclHead or (FVariantLabels and
     (PeekKind(1) = tkColon) and (PeekKind(2) = tkLParen)));
end;

function TPasParser.ParseSelectors(ABase: Integer): Integer;
var
  LNode, LChild, LScan, LH: Integer;
begin
  Result := ABase;
  while True do
    case CurKind of
      tkDot:
        begin
          LNode := FB.AddNode(nkMember, NIL_NODE, FPos);
          FB.Adopt(LNode, Result);
          Next;
          // Member position is unambiguous, so dcc accepts RESERVED WORDS
          // as member names: TAnimationType.In (FMX declares `&In` but
          // call sites write `.In`). Accept any keyword here - but not the
          // next declaration's head on its own line (`array[1.` typed above
          // `Reserve: ...`): that name is not consumed. A variant branch's
          // label is followed by `: (` (`TKind.` NEWLINE `A: (B: Integer)`,
          // dcc64 37.0), a field never. Nor a keyword that starts or ends a
          // construct on the next line (`Obj.` typed above `end;`, the most
          // common completion state): that is the construct, and taking it
          // as the member lost the block (audit A1-03).
          if AtMemberName then
          begin
            LChild := FB.AddNode(nkIdent, NIL_NODE, FPos);
            Next;
            FB.Adopt(LNode, LChild);
          end
          else
            Error('member name expected');
          FB.SetLast(LNode, FPos - 1);
          Inc(FH);
          Result := CheckDeep(LNode);
        end;
      tkLParen:
        begin
          LNode := FB.AddNode(nkCall, NIL_NODE, FPos);
          FB.Adopt(LNode, Result);
          Result := CheckDeep(ParseArgList(LNode));
        end;
      tkLBracket:
        begin
          LNode := FB.AddNode(nkIndex, NIL_NODE, FPos);
          FB.Adopt(LNode, Result);
          Next;
          LH := FH;
          // An index list has an index, and a `,` is followed by one: `A[]`
          // and `X[0, ]` are `E2029 Expression expected but ']' found`
          // (B.8; dcc64 37.0, 2026-12-11).
          if CurKind = tkRBracket then
            ErrorFound('expression');
          while not (CurKind in [tkRBracket, tkEndOfFile]) do
          begin
            // A Variant's INDEXED property takes named arguments too - see
            // MaybeNamedArg.
            FB.Adopt(LNode, MaybeNamedArg(ParseExpression));
            if FH > LH then
              LH := FH;
            if CurKind <> tkComma then
              Break;
            Next;
            if CurKind = tkRBracket then
              ErrorFound('expression');
          end;
          Expect(tkRBracket, '"]"');
          FB.SetLast(LNode, FPos - 1);
          FH := LH + 1;
          Result := CheckDeep(LNode);
        end;
      tkCaret:
        begin
          LNode := FB.AddNode(nkDeref, NIL_NODE, FPos);
          FB.Adopt(LNode, Result);
          Next;
          FB.SetLast(LNode, FPos - 1);
          Inc(FH);
          Result := CheckDeep(LNode);
        end;
      tkLess:
        begin
          // Generic args vs comparison (16.3.1): bounded speculative scan,
          // after a NAME only - a bare one or a member, whatever it is a
          // member of (`FValues[I].AsType<Integer>`); a literal, call, index
          // or parenthesis right before the `<` is a value, never a generic
          // (`F(0 < A, B >= 1)`, audit A1-06).
          if not (FB.Kind(Result) in [nkIdent, nkMember]) then
            Break;
          LScan := ScanGenericArgs(FPos, FB.Kind(Result) = nkMember);
          if LScan < 0 then
            Break;
          LH := FH;
          if (LScan <= FLast) and (FSrc.VisibleToken(LScan).Kind = tkLParen) and
             AtAmbiguousArg(Result, FPos, LScan) then
            Result := ParseAmbiguous(Result)
          else
            // An expression position: a type name only - dcc refuses a type
            // written in place there (`SizeOf(TG<set of Byte>)` is E2003 on
            // `TG`, 16.3.1).
            Result := ParseTypeArgs(Result, False);
          if LH > FH then
            FH := LH;
          Inc(FH);
          Result := CheckDeep(Result);
        end;
    else
      Break;
    end;
end;

{ Wraps AArg as an OLE-automation NAMED ARGUMENT when the next token is ':='
  (4.11.3), otherwise returns it unchanged.

  `Meth(Source := X)` on a Variant call passes a DISPATCH parameter name, not an
  identifier of this program - dcc resolves nothing there, and the compiler names
  the feature itself in `E2166 Unnamed arguments must precede named arguments in
  OLE Automation call`. Without this the argument ended at the name and the ':='
  read as an assignment whose TARGET was the whole call: two parse errors plus a
  false E2003 per site (~20 in one real project's Excel code).

  Needed in BOTH bracketed forms, because a Variant's INDEXED property takes them
  too (`V.Range[Source := 1] := 5`, dcc-verified) - that one was still a false
  E2003 after the parenthesised call was fixed.

  Only a bare identifier qualifies, which is all the syntax admits; anything else
  stays the syntax error it always was. NB this is deliberately more permissive
  than dcc in one direction: it does not check that the callee is Variant-typed
  (nothing knows that at parse time), so `Foo(A := 1)` on a real routine - an
  E2003 for dcc, even when the parameter really is named A - is silently
  accepted. A lost diagnostic, never a false one. }
function TPasParser.MaybeNamedArg(AArg: Integer): Integer;
var
  LWrap: Integer;
begin
  Result := AArg;
  if (CurKind <> tkAssign) or (FB.Kind(AArg) <> nkIdent) then
    Exit;
  LWrap := FB.AddNode(nkNamedArg, NIL_NODE, FPos);
  FB.Adopt(LWrap, AArg);
  Next;
  FB.Adopt(LWrap, ParseExpression);
  FB.SetLast(LWrap, FPos - 1);
  Result := LWrap;
end;

{ What ACall's head names, for a formatted argument (4.11.2): 1 Write or
  Writeln, 2 Str, 0 anything else - by the name as written, a unit
  qualifier allowed. }
function TPasParser.FormatCallee(ACall: Integer): Integer;
var
  LHead, LTok: Integer;
begin
  Result := 0;
  LHead := FB.FirstChild(ACall);
  if (LHead <> NIL_NODE) and (FB.Kind(LHead) = nkMember) then
    LHead := FB.LastChild(LHead);
  if (LHead = NIL_NODE) or (FB.Kind(LHead) <> nkIdent) then
    Exit;
  LTok := FB.FirstTokenOf(LHead);
  if IsWordAt(LTok, 'write') or IsWordAt(LTok, 'writeln') then
    Result := 1
  else if IsWordAt(LTok, 'str') then
    Result := 2;
end;

function TPasParser.ParseArgList(ACall: Integer): Integer;
var
  LArg, LWrap, LDepth, LOuterItem, LH, LArgH, LFmt: Integer;
begin
  // At '('. FH: the height of the call's head on entry, of the call on
  // exit.
  LH := FH;
  Next;
  LOuterItem := FArgItemStart;
  // A comma PROMISES an argument: `F(,1)` and `F(1,,2)` are each one E2029
  // for dcc. The loop therefore runs per slot, not per present expression -
  // an empty slot is reported once, marked with an nkError (so CheckCalls
  // does not count it), and the list goes on at the next comma rather than
  // breaking out and cascading into `")" expected`.
  //
  // A TRAILING comma is different (6.2.5, dcc-probed 36.0/37.0): `H(1, 2,)`
  // COMPILES when the callee is not overloaded, every parameter is supplied
  // and the last one has a default - the empty slot reads as "the default,
  // already given". Real code ships it. Anything else is E2029 (a parameter
  // still due) or E2034 (no default, or overloaded) - verdicts that need the
  // callee, so the parser stays silent and adopts an nkMissing as the last
  // child; SelectOverload and CheckCalls read it and decide.
  while not (CurKind in [tkRParen, tkEndOfFile]) do
  begin
    if CurKind = tkComma then
    begin
      ErrorFound('expression');
      FB.Adopt(ACall, FB.AddNode(nkError, NIL_NODE, FPos));
      Next;
      Continue;
    end;
    FArgItemStart := FPos;
    LArg := ParseExpression;
    FArgItemStart := LOuterItem;
    LArgH := FH;
    if CurKind = tkColon then
    begin
      // Write/Str formatted argument (4.11.2): expr:width[:prec]. Another
      // call takes none - `F(I:5)` is `E2029 ')' expected but ':' found`;
      // a third part is Str's `E2034 Too many actual parameters`, Write's
      // `',' or ')' expected` (dcc64 37.0, 2026-12-15). Read on either way.
      LFmt := FormatCallee(ACall);
      if LFmt = 0 then
        ErrorExpected('")"');
      LWrap := FB.AddNode(nkFormattedArg, NIL_NODE, FPos);
      FB.Adopt(LWrap, LArg);
      Next;
      FB.Adopt(LWrap, ParseExpression);
      if FH > LArgH then
        LArgH := FH;
      if CurKind = tkColon then
      begin
        Next;
        FB.Adopt(LWrap, ParseExpression);
        if FH > LArgH then
          LArgH := FH;
      end;
      if (CurKind = tkColon) and (LFmt = 2) then
      begin
        ErrorCode('E2034', 'Too many actual parameters', NIL_NODE);
        while CurKind = tkColon do
        begin
          Next;
          FB.Adopt(LWrap, ParseExpression);
        end;
      end;
      FB.SetLast(LWrap, FPos - 1);
      LArg := LWrap;
      Inc(LArgH);
    end
    else
    begin
      LWrap := LArg;
      LArg := MaybeNamedArg(LArg);
      if LArg <> LWrap then
      begin
        if FH > LArgH then
          LArgH := FH;
        Inc(LArgH);
      end;
    end;
    if LArgH > LH then
      LH := LArgH;
    FB.Adopt(ACall, LArg);
    if CurKind <> tkComma then
      Break;
    Next;
    if CurKind = tkRParen then
      FB.Adopt(ACall, FB.AddNode(nkMissing, NIL_NODE, FPos));   // trailing comma
  end;
  if CurKind = tkRParen then
    Next
  else
  begin
    // E2066 when another operand follows (`Writeln(1 2)`, an anonymous
    // method literal called with no parentheses around it, 17.2.1).
    MissingSeparator('")"', ACall, True);
    // The list was cut short by a syntax error (`&4M4`, `%@461`, `4 +,`):
    // what was collected is not the argument count. The marker lets
    // CheckCalls skip the arity check instead of adding a false E2035 to the
    // parse error. Then RESYNC to the list's own `)`: the garbage is inside
    // the parentheses, and leaving it there made the statement loop report
    // `";" expected` on the same token - two errors for one typo where dcc
    // reports one. Nested brackets are balanced so `F(1 G(2), 3)` closes at
    // the right paren; a `;`, a statement keyword or the file's end stops
    // the skip so a missing `)` cannot swallow the rest of the block.
    FB.Adopt(ACall, FB.AddNode(nkError, NIL_NODE, FPos));
    LDepth := 0;
    while not (CurKind in STMT_STARTERS - [tkInherited] + BLOCK_ENDERS +
      SECTION_WORDS + [tkSemicolon, tkEndOfFile]) do
    begin
      case CurKind of
        tkLParen, tkLBracket:
          Inc(LDepth);
        tkRParen, tkRBracket:
          begin
            if LDepth = 0 then
              Break;
            Dec(LDepth);
          end;
      end;
      Next;
    end;
    if CurKind = tkRParen then
      Next;
  end;
  FB.SetLast(ACall, FPos - 1);
  FH := LH + 1;
  Result := ACall;
end;

function TPasParser.ParseTypeRef: Integer;
var
  LNode, LChild, LH: Integer;
begin
  // Same recovery as ParseTypeExpr: `TRecno = Integer;` on its own line where
  // an ancestor or a type argument was due (`TG = class(`, `TL = TList<`).
  if AtLineDeclHead then
  begin
    Error('type expected');
    Exit(FB.AddNode(nkError, NIL_NODE, FPos));
  end;
  // Minimal type reference: dotted name with optional generic args per
  // segment (B.11), plus the type keywords usable as refs.
  if CurKind in [tkIdentifier, tkString, tkFile] then
  begin
    LNode := FB.AddNode(nkIdent, NIL_NODE, FPos);
    Next;
    Result := LNode;
    FH := 1;
    while True do
      case CurKind of
        tkDot:
          begin
            LNode := FB.AddNode(nkMember, NIL_NODE, FPos);
            FB.Adopt(LNode, Result);
            Next;
            // The keyword types qualify like any other System name:
            // `Nullable<System.string>` (a DI library's converter table) and
            // `System.file` both compile (probed dcc64 35.0, 2026-09-16) -
            // and any reserved word is a member name here as in an
            // expression (B.8): `TE.In..TE.Mid`, `array[TE.Begin..TE.Case]`,
            // `TArray<TC.Type>` (dcc64 37.0, audit E2-05).
            if AtMemberName then
            begin
              LChild := FB.AddNode(nkIdent, NIL_NODE, FPos);
              Next;
              FB.Adopt(LNode, LChild);
            end
            else
              Error('type name expected');
            FB.SetLast(LNode, FPos - 1);
            Inc(FH);
            Result := CheckDeep(LNode);
          end;
        tkLess:
          begin
            LH := FH;
            Result := ParseTypeArgs(Result, FInlineTypeDepth = 0);
            if LH > FH then
              FH := LH;
            Inc(FH);
            Result := CheckDeep(Result);
          end;
      else
        Break;
      end;
  end
  else
  begin
    Error('type expected');
    Result := FB.AddNode(nkError, NIL_NODE, FPos);
    FH := 1;
    Next;
  end;
end;

{ One type argument in a type position (16.3.1, dcc64 37.0, 2026-11-27,
  local/probe-park/unmanaged B1-B4): a type NAME, or a type written in place -
  `TG<array[1..2] of Char>`, `TG<(eA, eB)>`, `TG<set of Byte>`, `TG<^Integer>`,
  `TG<string[10]>`, `TG<procedure(A: Integer)>`, `TG<record X: Integer;
  end>`, `TG<file of Integer>`, `TG<array of Integer>`. A class, interface or
  object type there is E2058, as in any other non-type-section slot; a
  subrange is not writable at all - its upper bound is an expression, which
  takes the closing `>` as a comparison (`TG<1..5>;` is E2029 at the `;`),
  so it stays the type-name reading and its error. }
function TPasParser.ParseTypeArg: Integer;
begin
  case CurKind of
    tkArray, tkPacked, tkSet, tkFile, tkCaret, tkProcedure, tkFunction,
    tkRecord, tkLParen:
      Result := ParseTypeExpr;
    tkString:
      if PeekKind(1) = tkLBracket then
        Result := ParseTypeExpr
      else
        Result := ParseTypeRef;
    tkClass, tkInterface, tkDispinterface, tkObject:
      begin
        ErrorAt(FPos, 'Class, interface and object types only allowed in ' +
          'type section');
        FDiags[FDiagCount - 1].Code := 'E2058';
        Result := ParseTypeExpr;
      end;
  else
    Result := ParseTypeRef;
  end;
end;

function TPasParser.ParseTypeArgs(AHead: Integer; AInType: Boolean): Integer;
var
  LH: Integer;
begin
  Result := FB.AddNode(nkTypeArgs, NIL_NODE, FPos);
  FB.Adopt(Result, AHead);
  Next; // '<'
  LH := 1;
  // A guard level per `<`: a type argument recurses here, and in a type
  // position nothing else bounds the nesting (B1-02).
  if not EnterGuard then
    FB.Adopt(Result, SkipCut(FPos, False))   // the rest of the declaration
  else
    while not AtGenericClose and (CurKind <> tkEndOfFile) do
    begin
      // A type written in place keeps no height of its own: one level.
      FH := 1;
      if AInType then
        FB.Adopt(Result, ParseTypeArg)
      else
        FB.Adopt(Result, ParseTypeRef);
      if FH > LH then
        LH := FH;
      if CurKind <> tkComma then
        Break;
      Next;
      // 16.3.1: a `,` is followed by a type - `TG<Integer, >` is `E2029
      // Type expected but '>' found` at the `>` (dcc64 37.0).
      if AtGenericClose then
        ErrorFound('type');
    end;
  LeaveGuard;
  FH := LH;
  CloseGeneric('">"');
  FB.SetLast(Result, FPos - 1);
end;

function TPasParser.AtAmbiguousArg(AHead, AFrom, AParen: Integer): Boolean;
var
  LNode, LIdx, LDepth: Integer;
  LKind: TPasTokenKind;
  LName, LComma: Boolean;
begin
  // dcc reads `F(H < I1, I2 > (E))` by what H names (16.3.1): type arguments
  // after a generic type or routine, two comparisons after a value. The parse
  // cannot see that, so this one shape gets a node that holds both readings;
  // the model decides. Only where the two readings differ in nothing but the
  // grouping of these very leaves: H starts the argument (an operand or a
  // prefix to its left would bind to `H` alone in the comparison reading),
  // the items are names only, the tail is one parenthesised expression (a
  // comparison has one right operand) and the argument ends right after it.
  Result := False;
  if FArgItemStart < 0 then
    Exit;
  LNode := AHead;
  while FB.Kind(LNode) = nkMember do
  begin
    if (FB.LastChild(LNode) = NIL_NODE) or
       (FB.Kind(FB.LastChild(LNode)) <> nkIdent) then
      Exit;
    LNode := FB.FirstChild(LNode);
    if LNode = NIL_NODE then
      Exit;
  end;
  if (FB.Kind(LNode) <> nkIdent) or (FB.FirstTokenOf(LNode) <> FArgItemStart) then
    Exit;
  // The list: `name {. name} {, name {. name}}`, at least one comma.
  LName := False;
  LComma := False;
  for LIdx := AFrom + 1 to AParen - 2 do
    case FSrc.VisibleToken(LIdx).Kind of
      tkIdentifier:
        if LName then
          Exit
        else
          LName := True;
      tkDot:
        if not LName then
          Exit
        else
          LName := False;
      tkComma:
        if not LName then
          Exit
        else
        begin
          LName := False;
          LComma := True;
        end;
    else
      Exit;
    end;
  if not LName or not LComma or
     (FSrc.VisibleToken(AParen - 1).Kind <> tkGreater) then
    Exit;
  // The tail: one expression in parentheses, then the argument's end.
  LDepth := 0;
  LIdx := AParen;
  while LIdx <= FLast do
  begin
    LKind := FSrc.VisibleToken(LIdx).Kind;
    case LKind of
      tkLParen, tkLBracket:
        Inc(LDepth);
      tkRParen, tkRBracket:
        begin
          Dec(LDepth);
          if LDepth = 0 then
            Break;
        end;
      tkComma:
        if LDepth = 1 then
          Exit;
      tkSemicolon, tkEndOfFile:
        Exit;
    end;
    Inc(LIdx);
  end;
  if (LIdx >= FLast) or (LIdx = AParen + 1) or
     (FSrc.VisibleToken(LIdx).Kind <> tkRParen) then
    Exit;
  Result := FSrc.VisibleToken(LIdx + 1).Kind in [tkComma, tkRParen];
end;

function TPasParser.ParseAmbiguous(AHead: Integer): Integer;
var
  LParen, LH: Integer;
begin
  Result := FB.AddNode(nkAmbiguous, NIL_NODE, FPos);
  FB.Adopt(Result, AHead);
  Next; // '<'
  LH := 1;
  while CurKind <> tkGreater do
  begin
    FB.Adopt(Result, ParseTypeRef);
    if FH > LH then
      LH := FH;
    if CurKind <> tkComma then
      Break;
    Next;
  end;
  Expect(tkGreater, '">"');
  LParen := FB.AddNode(nkParen, NIL_NODE, FPos);
  Next; // '('
  FB.Adopt(LParen, ParseExpression);
  if FH + 1 > LH then
    LH := FH + 1;   // the nkParen over it
  FH := LH;
  Expect(tkRParen, '")"');
  FB.SetLast(LParen, FPos - 1);
  FB.Adopt(Result, LParen);
  FB.SetLast(Result, FPos - 1);
end;

function TPasParser.ScanGenericArgs(AFrom: Integer; ADotted: Boolean): Integer;
var
  LIdx, LDepth, LSteps: Integer;
  LKind: TPasTokenKind;
  LSawComma: Boolean;
  LOperand: set of TPasTokenKind;
begin
  // Returns the index just past the matching '>' when the token run from
  // AFrom reads as a generic argument list in an expression (16.3.1); -1
  // otherwise. Pure lookahead, no nodes.
  //
  // dcc decides by what the head NAMES (dcc64 37.0, probed for audit B55):
  // after a generic routine the list is type arguments whatever follows -
  // `N.GetData<PRec>^.X`, `V.AsType<Integer> + 1`, `W.AsType<TBytes>[0]` -
  // and after a value `F(A < B, C >= D)` and `F(A < B, C > (D))` are two
  // comparisons each. The parser cannot see that, so this is a syntactic
  // approximation, wrong in both directions at the edges; the two choices
  // it makes are below.
  Result := -1;
  LIdx := AFrom + 1;
  LDepth := 1;
  LSteps := 0;
  LSawComma := False;
  // A follower that could START AN OPERAND reads as a comparison's right
  // side. After a DOTTED head (`X.Id<...>`, a member - every generic method
  // call above) `^ [ + -` are generic: the comparison reading would compare
  // a Boolean with a number, set or pointer. A bare head keeps them as
  // operands, so a Variant chain `VA < VB > -VC` stays comparisons.
  // `(` is left out: it reads as a call or cast, see below.
  LOperand := PAS_OPERAND_STARTS - [tkLParen];
  if ADotted then
    LOperand := LOperand - [tkPlus, tkMinus, tkCaret, tkLBracket];
  while (LIdx <= FLast) and (LSteps < 64) do
  begin
    LKind := VisKind(LIdx);
    case LKind of
      tkLess:
        Inc(LDepth);
      tkGreater:
        begin
          Dec(LDepth);
          if LDepth = 0 then
          begin
            if LIdx < FLast then
            begin
              LKind := VisKind(LIdx + 1);
              // Accept unless the follower could start an operand (LOperand):
              // `;` `then` `=` `do` `and` leave the comparison reading
              // without a right operand. Covers Value.AsType<T>;,
              // AsType<char> = #0, AsType<Boolean> then, @Proc<T>;. `(` reads
              // as a call or cast, a top-level comma or not: in an argument
              // list `F(A < B, C > (D))` is two comparisons for dcc, but the
              // corpora hold none of those and seven generic calls and casts
              // of that shape (`source.Aggregate<Integer, string>(5, ...)`,
              // `IMap<TKey, TValue>(this)`) - a misread either way, the
              // rarer one kept.
              if not (LKind in LOperand) then
                Exit(LIdx + 1);
            end;
            Exit(-1);
          end;
        end;
      tkGreaterEqual:
        begin
          // The FUSED close, the same ambiguity CloseGeneric splits on the
          // declaration side: `V.AsType<Integer>=5` lexes the `>=` as one
          // token, and refusing it here made the whole thing read as
          // `(V.AsType < Integer) >= 5` - dcc-valid code, silently parsed as
          // a comparison. Without a top-level comma the follower is by
          // construction `=`, which the rule above accepts. With one,
          // `A < B, C >= D` is two complete comparisons (dcc64 37.0, audit
          // A1-06). Consumption is unaffected: AtGenericClose/CloseGeneric
          // split the token when they get there.
          if (LDepth = 1) and not LSawComma then
            Exit(LIdx + 1);
          Exit(-1);
        end;
      tkComma:
        if LDepth = 1 then
          LSawComma := True;
      tkIdentifier, tkDot, tkString, tkFile:
        ; // plausible type-list content
    else
      Exit(-1);
    end;
    Inc(LIdx);
    Inc(LSteps);
  end;
end;

{ TPasParser - statements ---------------------------------------------------- }

function TPasParser.AtAny(const AKinds: array of TPasTokenKind): Boolean;
var
  LCur, LKind: TPasTokenKind;
begin
  LCur := CurKind;
  for LKind in AKinds do
    if LCur = LKind then
      Exit(True);
  Result := False;
end;

function TPasParser.ParseBlockUntil(ABlock: Integer;
  const ATerminators: array of TPasTokenKind): Integer;
var
  LStmt, LLast: Integer;
  LAfterSemi: Boolean;
  LKind, LTerm: TPasTokenKind;
  LStop, LStray: set of TPasTokenKind;
begin
  // Everything that ends the list, as one set: a test below reads CurKind
  // once, not once per terminator (AtAny) and once per other word.
  LStop := SECTION_WORDS + [tkEndOfFile];
  for LTerm in ATerminators do
    Include(LStop, LTerm);
  // A `finally`, `except` or `until` that ends no construct of this list
  // (18.1, 5.5.4): dcc reports the word the list wanted - `try S except T
  // finally U end` is E2029 'END' expected but 'FINALLY' found, `repeat S
  // finally` 'UNTIL' expected. The list reads on past the word, so the
  // statements after it keep their nodes. Not in a try's own body, where
  // `finally` / `except` end the list and a stray `until` is the try's error.
  // The word wanted is `until` when the list ends at one, else `end` - a
  // test of LStop where it is reported, not a string kept per call.
  LStray := [];
  if not (tkFinally in LStop) and
     ((tkUntil in LStop) or (tkEnd in LStop)) then
    LStray := [tkFinally, tkExcept, tkUntil] - LStop;
  Inc(FBlockDepth);
  try
  LLast := NIL_NODE;
  while True do
  begin
    LAfterSemi := CurKind = tkSemicolon;
    while CurKind = tkSemicolon do
      Next;
    LKind := CurKind;
    if LKind in LStop then
      Break;
    if LKind in LStray then
    begin
      if tkUntil in LStop then
        ErrorFound('"until"')
      else
        ErrorFound('"end"');
      Next;
      Continue;
    end;
    if LKind = tkElse then
    begin
      // An `else` no enclosing construct of this list owns (it is not a
      // terminator here): the `;` before it ended the `if`, or there is no
      // `if` at all. dcc reports E2153 / E2029 and goes on; so does this -
      // the branch is re-attached to the `if` it was written for, the
      // nearest one without an `else` along the last statement's trailing
      // edge (5.3.1's dangling-else rule), or kept as a statement of the
      // list. Breaking out here, as the list once did, ended the begin..end
      // and lost the rest of the routine (audit A1-04).
      if LAfterSemi then
        // 5.3.1: dcc64 37.0's E2153 at the `else`.
        ErrorCode('E2153', '";" not allowed before "else"', NIL_NODE)
      else
        Error('"else" without an "if"');
      Next;
      LStmt := ParseStatement;
      if not ReattachElse(LLast, LStmt) then
      begin
        FB.Adopt(ABlock, LStmt);
        LLast := LStmt;
      end;
      Continue;
    end;
    LStmt := ParseStatement;
    FB.Adopt(ABlock, LStmt);
    LLast := LStmt;
    LKind := CurKind;
    if (LKind in LStop + LStray) or (LKind in [tkSemicolon, tkElse]) then
      Continue;   // the loop's head decides
    // A `.` after a nested statement's `end` (`begin end.`, `case .. end.`
    // in a body) is a member access on it: `E2018 Record, object or class
    // type required` (5.2.1; dcc64 37.0, 2026-12-15).
    if (LKind = tkDot) and (FPos > 0) and (VisKind(FPos - 1) = tkEnd) then
    begin
      ErrorCode('E2018', 'Record, object or class type required', NIL_NODE);
      Next;
      if (CurKind in LStop + LStray) or (CurKind in [tkSemicolon, tkElse]) then
        Continue;
    end;
    // Recovery: missing separator - resync to ';' or a terminator.
    MissingSeparator('";"', LStmt, False);
    // ...unless the token already STARTS the next statement: then the only
    // thing missing was the ';', and skipping to the next one would throw
    // that whole statement away (`var LB :=` on one line, `var LC := 5;` on
    // the next - the second declaration vanished, 3.1.3). Every keyword
    // listed makes ParseStatement consume at least itself, and an
    // identifier starts an expression statement that does; so the loop
    // progresses. An identifier counts on a line of its own: it is the
    // commonest statement, an assignment or a call, and skipping it lost
    // its references (audit B1-03); mid-line it is the garbage the resync
    // is for.
    if (CurKind in STMT_STARTERS) or
       ((CurKind = tkIdentifier) and TokenStartsLine(FPos)) then
      Continue;
    while not (CurKind in LStop + [tkSemicolon]) do
      Next;
  end;
  finally
    Dec(FBlockDepth);
  end;
  Result := ABlock;
end;

{ A stray `else` branch (see ParseBlockUntil) given to the `if` it was
  written for: the innermost `if` with no `else` along ALast's trailing edge
  - its then-branch, or the else-branch of an `else if` chain - which is the
  one 5.3.1's dangling-else rule would have chosen without the `;`. The
  spans from that `if` up to ALast grow to cover the branch. False when ALast
  ends in no such `if`. }
function TPasParser.ReattachElse(ALast, AElse: Integer): Boolean;
var
  LNode, LIf: Integer;
begin
  LIf := NIL_NODE;
  LNode := ALast;
  while (LNode <> NIL_NODE) and (FB.Kind(LNode) = nkIfStmt) do
  begin
    if FB.ChildCount(LNode) = 2 then
      LIf := LNode;
    LNode := FB.LastChild(LNode);
  end;
  if LIf = NIL_NODE then
    Exit(False);
  FB.Adopt(LIf, AElse);
  LNode := LIf;
  while True do
  begin
    FB.SetLast(LNode, FPos - 1);
    if LNode = ALast then
      Break;
    LNode := FB.ParentOf(LNode);
  end;
  Result := True;
end;

function TPasParser.ParseIfStmt: Integer;
var
  LNode, LCount: Integer;
  LOpen: TArray<Integer>;
begin
  // 5.3.1; dangling else binds to the nearest if by recursion order.
  //
  // An `else if` chain is parsed in a LOOP, not through ParseStatement: a
  // generated dispatcher of a thousand arms is flat code, but each arm used
  // to cost one EnterGuard level, so past about 510 arms the parser reported
  // its recursion limit on valid code and dropped the rest (audit A1-07).
  // The tree is the one the recursion built - each `if` after an `else` is
  // the last child of the one before it, created at the same point and
  // closed at the same position - only no guard level is charged for it.
  // It is a tree level all the same, and the analysis walks it as one
  // (spec 1.4.1): each open arm is a level of FSpine (ParseStatement drops
  // them), and an arm that would pass FMaxNesting - the arm and its
  // condition - is cut with the rest of the chain (CutStatement), the
  // else branch of the last arm kept.
  LOpen := nil;
  LCount := 0;
  repeat
    if Level + PAS_STMT_WEIGHT + 1 > FMaxNesting then
    begin
      LNode := CutStatement;
      Break;
    end;
    LNode := FB.AddNode(nkIfStmt, NIL_NODE, FPos);
    Next;
    FB.Adopt(LNode, ParseExpression);
    ExpectAfterExpr(tkThen, '"then"');
    FB.Adopt(LNode, ParseStatement);   // an empty one at `;` or `else`
    if CurKind <> tkElse then
      Break;
    Next;
    if CurKind <> tkIf then
    begin
      FB.Adopt(LNode, ParseStatement);
      Break;
    end;
    // `else if`: this if stays open until the chain after it is parsed.
    if LCount = Length(LOpen) then
      SetLength(LOpen, LCount * 2 + 8);
    LOpen[LCount] := LNode;
    Inc(LCount);
    Inc(FSpine, PAS_STMT_WEIGHT);
  until False;
  FB.SetLast(LNode, FPos - 1);
  while LCount > 0 do
  begin
    Dec(LCount);
    FB.Adopt(LOpen[LCount], LNode);
    LNode := LOpen[LCount];
    FB.SetLast(LNode, FPos - 1);
  end;
  Result := LNode;
end;

function TPasParser.ParseCaseStmt: Integer;
var
  LNode, LSel, LLabels, LElse, LArmStart: Integer;
  LNoArms: Boolean;
begin
  // 5.3.2: ordinal selector; labels are const-exprs/ranges. An arm
  // (nkCaseSel) or the else block is a tree level below the statement that
  // is no recursion (FSpine; ParseStatement drops it).
  LNode := FB.AddNode(nkCaseStmt, NIL_NODE, FPos);
  Inc(FSpine, PAS_STMT_WEIGHT);
  Next;
  FB.Adopt(LNode, ParseExpression);
  // A selector that failed where its `of` was due (`case ;`) is dcc's one
  // row, `Expression expected but ';' found`: no `of` is wanted, and the
  // `;` is passed over as an arm's (an arm read at it would repeat the
  // row; dcc64 37.0, 2026-12-12).
  LNoArms := (CurKind <> tkOf) and AtReported;
  if LNoArms then
    while CurKind = tkSemicolon do
      Next;
  // 5.3.2: a case statement has an arm - `case K of end` and `case K of
  // else ... end` are `E2029 Expression expected but 'END' found` at the
  // word (dcc64 37.0).
  if CurKind = tkOf then
  begin
    Next;
    if CurKind in [tkEnd, tkElse] then
      ErrorFound('expression');
  end
  else if not LNoArms then
    ExpectAfterExpr(tkOf, '"of"');
  // An arm cannot start at a word that ends a statement list or starts a
  // section; and an arm that consumed nothing (a missing label before a
  // keyword the expression does not take, see FACTOR_KEEPS) ends the list
  // rather than spinning on it.
  while not (CurKind in BLOCK_ENDERS + SECTION_WORDS + [tkEndOfFile]) do
  begin
    LArmStart := FPos;
    LSel := FB.AddNode(nkCaseSel, NIL_NODE, FPos);
    LLabels := FB.AddNode(nkCaseLabels, NIL_NODE, FPos);
    FB.Adopt(LSel, LLabels);
    while True do
    begin
      FB.Adopt(LLabels, ParseRangeElem);
      if CurKind = tkComma then
        Next
      else
        Break;
    end;
    FB.SetLast(LLabels, FPos - 1);
    Expect(tkColon, '":"');
    FB.Adopt(LSel, ParseStatement);
    FB.SetLast(LSel, FPos - 1);
    FB.Adopt(LNode, LSel);
    // One `;` after an arm: a second is `E2029 Expression expected but ';'
    // found` where the next label was due (`1: ;; else`, 5.3.2; dcc64
    // 37.0, 2026-12-11). Read on past them.
    if CurKind = tkSemicolon then
    begin
      Next;
      if CurKind = tkSemicolon then
        ErrorFound('expression');
      while CurKind = tkSemicolon do
        Next;
    end;
    if FPos = LArmStart then
      Break;
  end;
  if CurKind = tkElse then
  begin
    LElse := FB.AddNode(nkBlock, NIL_NODE, FPos);
    Next;
    ParseBlockUntil(LElse, [tkEnd]);
    FB.SetLast(LElse, FPos - 1);
    FB.Adopt(LNode, LElse);
  end;
  Expect(tkEnd, '"end"');
  FB.SetLast(LNode, FPos - 1);
  Result := LNode;
end;

function TPasParser.ParseForStmt: Integer;
var
  LNode, LVar: Integer;
  LIsForIn: Boolean;
begin
  // 5.5.1 / 5.5.2, incl. 10.3 inline counters.
  LNode := FB.AddNode(nkForStmt, NIL_NODE, FPos);
  Next;
  if CurKind = tkVar then
  begin
    LVar := FB.AddNode(nkInlineVar, NIL_NODE, FPos);
    Next;
    if CurKind = tkIdentifier then
    begin
      // The counter's `:=` is the loop's own, not an initializer: Aux stays
      // unset.
      FB.Adopt(LVar, AddName);
      Next;
    end
    else
      Error('counter name expected');
    if CurKind = tkColon then
    begin
      Next;
      Inc(FInlineTypeDepth);
      try
        FB.Adopt(LVar, ParseTypeExpr);   // same as ParseInlineVar - see there
      finally
        Dec(FInlineTypeDepth);
      end;
    end;
    FB.SetLast(LVar, FPos - 1);
    FB.Adopt(LNode, LVar);
  end
  else if CurKind = tkIdentifier then
  begin
    LVar := FB.AddNode(nkIdent, NIL_NODE, FPos);
    Next;
    // 5.5.1: dcc reads a whole designator as the counter - `for R.F :=`,
    // `for A[0] :=`, `for P^ in` - and rejects it semantically (E1019), so
    // the loop keeps its shape. A plain name stays the nkIdent child.
    if CurKind in [tkDot, tkLBracket, tkCaret] then
    begin
      FH := 1;
      LVar := ParseSelectors(LVar);
    end;
    FB.Adopt(LNode, LVar);
  end
  else
    Error('loop variable expected');

  LIsForIn := CurKind = tkIn;
  if LIsForIn then
  begin
    FB.SetKind(LNode, nkForInStmt);
    Next;
    FB.Adopt(LNode, ParseExpression);
  end
  else
  begin
    Expect(tkAssign, '":="');
    FB.Adopt(LNode, ParseExpression);
    if CurKind = tkDownto then
    begin
      FB.SetAux(LNode, 1);
      Next;
    end
    else
      ExpectAfterExpr(tkTo, '"to"');
    FB.Adopt(LNode, ParseExpression);
  end;
  ExpectAfterExpr(tkDo, '"do"');
  FB.Adopt(LNode, ParseStatement);
  FB.SetLast(LNode, FPos - 1);
  Result := LNode;
end;

function TPasParser.ParseTryStmt: Integer;
var
  LNode, LBody, LPart, LOn, LElse, LType: Integer;

  // To the `end` that closes the handler list, past the nested blocks.
  procedure SkipHandlerRest;
  var
    LDepth: Integer;
  begin
    LDepth := 0;
    while not (CurKind = tkEndOfFile) do
    begin
      case CurKind of
        tkBegin, tkTry, tkCase, tkAsm:
          Inc(LDepth);
        tkEnd:
          if LDepth = 0 then
            Exit
          else
            Dec(LDepth);
        tkFinally, tkExcept:
          if LDepth = 0 then
            Exit;
      end;
      Next;
    end;
  end;

begin
  // 18.1 / 18.2: one of except/finally, never both. Below the statement
  // two tree levels open that are no recursion: the part (nkFinallyPart,
  // nkExceptPart) and its block or handler (FSpine; ParseStatement drops
  // them).
  LNode := FB.AddNode(nkTryStmt, NIL_NODE, FPos);
  Inc(FSpine, 2 * PAS_STMT_WEIGHT);
  Next;
  LBody := FB.AddNode(nkBlock, NIL_NODE, FPos);
  ParseBlockUntil(LBody, [tkFinally, tkExcept, tkEnd]);
  FB.SetLast(LBody, FPos - 1);
  FB.Adopt(LNode, LBody);
  if CurKind = tkFinally then
  begin
    LPart := FB.AddNode(nkFinallyPart, NIL_NODE, FPos);
    Next;
    LBody := FB.AddNode(nkBlock, NIL_NODE, FPos);
    ParseBlockUntil(LBody, [tkEnd]);
    FB.SetLast(LBody, FPos - 1);
    FB.Adopt(LPart, LBody);
    FB.SetLast(LPart, FPos - 1);
    FB.Adopt(LNode, LPart);
  end
  else if CurKind = tkExcept then
  begin
    LPart := FB.AddNode(nkExceptPart, NIL_NODE, FPos);
    Next;
    // The handler list may be empty before its `else`: `except else S end`
    // is the catch-all again (18.1.1, dcc64 37.0), so an `else` here opens
    // the handler form too - not a catch-all list that meets a stray `else`.
    if IsWord('on') or (CurKind = tkElse) then
    begin
      // 18.1.2: on [name:] Type do stmt; ... [else ...]
      while IsWord('on') do
      begin
        LOn := FB.AddNode(nkExceptOn, NIL_NODE, FPos);
        Next;
        if (CurKind = tkIdentifier) and (PeekKind(1) = tkColon) then
        begin
          FB.Adopt(LOn, FB.AddNode(nkIdent, NIL_NODE, FPos));
          Next; // name
          Next; // ':'
        end;
        // 18.1.2: the handler type is a type name - a keyword there
        // (`on E: string`, `on E: file`, `on string do`) is `E2029
        // Identifier expected but 'STRING' found` (dcc64 37.0, 2026-12-01).
        if CurKind in [tkString, tkFile, tkArray, tkSet, tkRecord, tkCaret,
           tkLParen, tkIntLiteral, tkPacked, tkProcedure, tkFunction] then
        begin
          ErrorFound('identifier');
          // The type read for the recovery is no handler type: an nkError,
          // so the analysis adds no E2021 of its own to dcc's one row.
          LType := ParseTypeRef;
          FB.SetKind(LType, nkError);
          FB.Adopt(LOn, LType);
        end
        else
          FB.Adopt(LOn, ParseTypeRef);
        if CurKind <> tkDo then
        begin
          // 18.1.2: dcc reads no more of a handler whose `do` is missing -
          // `on E TObject do Zork1; end; Zork2;` and `on E: Integer; do
          // Zork1; end;` say nothing of Zork1, the Zork2 after the `try`'s
          // `end` is read again (dcc64 37.0, 2026-12-17). Skipped to the
          // `end` of the handler list. The handler keeps its shape: an empty
          // statement for its body.
          Expect(tkDo, '"do"');
          FB.Adopt(LOn, FB.AddNode(nkEmptyStmt, NIL_NODE, FPos));
          SkipHandlerRest;
          FB.SetLast(LOn, FPos - 1);
          FB.Adopt(LPart, LOn);
          Break;
        end;
        Next;
        FB.Adopt(LOn, ParseStatement);
        FB.SetLast(LOn, FPos - 1);
        FB.Adopt(LPart, LOn);
        // 18.1: ONE `;` separates handlers (optional after the last); a
        // second is no empty statement here - `on E: X do ; ; end` is
        // E2029 'END' expected but ';' found - and two handlers with none
        // between them are E2066 (`on A do X on B do Y`, dcc64 37.0, spec
        // audit g6 X10, X11). The handlers after either stay in the list.
        if CurKind = tkSemicolon then
        begin
          Next;
          if CurKind = tkSemicolon then
          begin
            Error('"end" expected, found ";"');
            while CurKind = tkSemicolon do
              Next;
          end;
        end
        else if IsWord('on') then
          ErrorCode('E2066', 'Missing operator or semicolon', LOn);
      end;
      if CurKind = tkElse then
      begin
        LElse := FB.AddNode(nkBlock, NIL_NODE, FPos);
        Next;
        ParseBlockUntil(LElse, [tkEnd]);
        FB.SetLast(LElse, FPos - 1);
        FB.Adopt(LPart, LElse);
        FB.SetAux(LPart, EXCEPT_HAS_ELSE);
      end
      else if CurKind in [tkFinally, tkExcept, tkUntil] then
      begin
        // `except on E: X do S; finally U end`: as after a catch-all list
        // (ParseBlockUntil), E2029 'END' expected but 'FINALLY' found, and
        // the statements after the word keep their nodes - a block of the
        // try node of its own, after the part (dcc64 37.0).
        FB.SetLast(LPart, FPos - 1);
        FB.Adopt(LNode, LPart);
        LPart := NIL_NODE;
        ErrorFound('"end"');
        Next;
        LElse := FB.AddNode(nkBlock, NIL_NODE, FPos);
        ParseBlockUntil(LElse, [tkEnd]);
        FB.SetLast(LElse, FPos - 1);
        FB.Adopt(LNode, LElse);
      end;
    end
    else
    begin
      // Catch-all form.
      LBody := FB.AddNode(nkBlock, NIL_NODE, FPos);
      ParseBlockUntil(LBody, [tkEnd]);
      FB.SetLast(LBody, FPos - 1);
      FB.Adopt(LPart, LBody);
    end;
    if LPart <> NIL_NODE then
    begin
      FB.SetLast(LPart, FPos - 1);
      FB.Adopt(LNode, LPart);
    end;
  end
  else
    Error('"finally" or "except" expected');
  Expect(tkEnd, '"end"');
  FB.SetLast(LNode, FPos - 1);
  Result := LNode;
end;

function TPasParser.ParseInlineVar(AConst: Boolean): Integer;
var
  LNamed, LMulti: Boolean;
begin
  // 3.1.3: statement-position var/const with optional type & initializer.
  if AConst then
    Result := FB.AddNode(nkInlineConst, NIL_NODE, FPos)
  else
    Result := FB.AddNode(nkInlineVar, NIL_NODE, FPos);
  Next;
  // `var [A] I := 1;` and `var [Zork] I: Integer := 1;` (W1074) compile
  // (19.3.2, dcc64 37.0): the group leads the declaration's children, as a
  // var section's nkVarDecl has it. Read as `name expected` it was a stray
  // E2029 and the name went undeclared (spec audit g6 A06).
  if CurKind = tkLBracket then
    FB.Adopt(Result, ParseAttrGroups);
  LNamed := CurKind = tkIdentifier;
  LMulti := False;
  if LNamed then
  begin
    FB.Adopt(Result, AddName);
    Next;
    LMulti := CurKind = tkComma;
    // Inline vars may declare several names: var V, S: string; (10.3+). An
    // inline const takes one (`const A, B = 5` is E2029) - read alike, for
    // the recovery.
    ParseMoreNames(Result, False, 'name expected');
  end
  else
    Error('name expected');
  // 3.1.3: an inline variable has a type or a value, a constant a value:
  // `var Q;` is `E2029 ':' expected but ';' found` at the `;` (dcc32 37.0,
  // 2026-12-11), `var Q = 1` too (`',' or ':'`), `const C;` the same with
  // '='. Not after a name already
  // reported missing.
  if LNamed and not AtReported and
     not (CurKind in [tkColon, tkAssign]) and
     not (AConst and (CurKind = tkEqual)) then
  begin
    if AConst then
      ErrorFound('"="')
    else
      ErrorFound('":"');
  end;
  if CurKind = tkColon then
  begin
    Next;
    // ParseTypeExpr, not ParseTypeRef: an inline var may be given a
    // STRUCTURAL type, exactly like any other var - `var A: array[0..1] of
    // Byte;` and `var S: set of Byte;` are dcc64-valid and used to be a hard
    // "type expected" here (3.1.3). An inline const's `=` introduces its
    // value, as a typed constant's does (dcc wants a type NAME there - E2622
    // - so this only shapes the recovery; see ParseTypeExpr). A procedural
    // type may take its directives after a `;` here too, and an inline const
    // does take one: `var P: procedure; stdcall := SP;`, `const C:
    // procedure; cdecl = CP;` and `var P: procedure; stdcall end` compile
    // (dcc64 37.0).
    FEqEndsBound := AConst;
    FProcTail := True;
    Inc(FInlineTypeDepth);
    try
      FB.Adopt(Result, ParseTypeExpr);
    finally
      Dec(FInlineTypeDepth);
      FEqEndsBound := False;
      FProcTail := False;
    end;
  end;
  // 3.1.3: an inline constant's value follows `=` - `const V := 1;` is
  // `E2029 '=' expected but ':=' found` at the `:=`, the value read on
  // (dcc64 37.0).
  if AConst and (CurKind = tkAssign) then
    ErrorFound('"="');
  // A typed one wants its value as well: `const C: Integer;` is the same
  // E2029 (dcc32 37.0, 2026-12-11).
  if AConst and LNamed and not (CurKind in [tkEqual, tkAssign]) and
     not AtReported then
    ErrorFound('"="');
  // `var Q = 1`, reported above: its value is read all the same.
  if (CurKind = tkAssign) or ((AConst or AtReported) and
     (CurKind = tkEqual)) then
  begin
    // The last child is the initializer (Aux 1): with one name and one child
    // after it, nothing else tells `var X: K` from `var X := K`.
    FB.SetAux(Result, 1);
    // 3.1.3: one name alone takes a value - `var A, B := 1;` and `var A, B:
    // Integer := 1;` are `E2196 Cannot initialize multiple variables` at
    // the `:=`; the value is read on (what dcc's recovery says after it -
    // an E2066 or E2014 where the value runs onto the next line - is not
    // followed; dcc64 37.0, 2026-12-15).
    if LMulti and not AConst and (CurKind = tkAssign) and not AtReported then
    begin
      ErrorAt(FPos, 'Cannot initialize multiple variables');
      FDiags[FDiagCount - 1].Code := 'E2196';
    end;
    Next;
    // `var A :=` with the initializer not yet typed and the next statement
    // on the following line: ParseFactor's fallback leaves that statement's
    // keyword where it is (FACTOR_KEEPS), so `var LC := 5;` keeps its `var`.
    FB.Adopt(Result, ParseExpression);
  end;
  FB.SetLast(Result, FPos - 1);
end;

// The statement after a label's `:`. A label may stand last in an
// initialization section, its statement the empty one before `finalization`
// (5.6.4, dcc64 37.0) - the one section word a statement list ends at that
// ParseStatement does not take as the end of a statement itself.
function TPasParser.ParseLabelTarget: Integer;
begin
  if CurKind = tkFinalization then
    Result := FB.AddNode(nkEmptyStmt, NIL_NODE, FPos)
  else
    Result := ParseStatement;
end;

// A designator an assignment could stand on: a name, a member, an element,
// a dereference, any of them in parentheses - no call, no literal.
function TPasParser.AssignableShape(ANode: Integer): Boolean;
begin
  while (ANode <> NIL_NODE) and (FB.Kind(ANode) = nkParen) do
    ANode := FB.FirstChild(ANode);
  Result := (ANode <> NIL_NODE) and
    (FB.Kind(ANode) in [nkIdent, nkMember, nkIndex, nkDeref]);
end;

{ A second `:=` after an assignment's value assigns to the assignment:
  `I := B := 1` is `E2064 Left side cannot be assigned to` at it, and the
  rest of the statement is not read (5.1; dcc64 37.0, 2026-12-15). }
procedure TPasParser.ChainedAssign(AAssign: Integer);
begin
  ErrorCode('E2064', 'Left side cannot be assigned to', AAssign);
  while not (CurKind in BLOCK_ENDERS + [tkSemicolon, tkEndOfFile]) do
    Next;
end;

function TPasParser.ParseStatement: Integer;
var
  LNode, LExpr, LStart, LSpine: Integer;
begin
  // A statement weighs PAS_STMT_WEIGHT levels (the flow pass's frame); past
  // the recursion or the depth limit it is skipped whole (SkipCut): one
  // row, where taking a token at a time and trying again reported every
  // token of a deep nest. The levels a try, case, repeat or else-if chain
  // opens below it end with it (LSpine).
  LSpine := FSpine;
  Inc(FSpine, PAS_STMT_WEIGHT - 1);
  if not EnterGuard then
  begin
    FSpine := LSpine;
    LeaveGuard;   // the skip recurses into nothing
    LStart := FPos;
    Result := SkipCut(LStart, True);
    // A stray `)` or `]` where a statement was due: the skip stops there
    // without a step, and a statement takes at least one token.
    if (FPos = LStart) and (CurKind in [tkRParen, tkRBracket]) then
    begin
      Next;
      FB.SetLast(Result, FPos - 1);
    end;
    Exit;
  end;
  try
  case CurKind of
    tkBegin:
      begin
        LNode := FB.AddNode(nkBlock, NIL_NODE, FPos);
        Next;
        ParseBlockUntil(LNode, [tkEnd]);
        Expect(tkEnd, '"end"');
        FB.SetLast(LNode, FPos - 1);
        Exit(LNode);
      end;
    tkIf:
      Exit(ParseIfStmt);
    tkCase:
      Exit(ParseCaseStmt);
    tkFor:
      Exit(ParseForStmt);
    tkWhile:
      begin
        LNode := FB.AddNode(nkWhileStmt, NIL_NODE, FPos);
        Next;
        FB.Adopt(LNode, ParseExpression);
        ExpectAfterExpr(tkDo, '"do"');
        FB.Adopt(LNode, ParseStatement);
        FB.SetLast(LNode, FPos - 1);
        Exit(LNode);
      end;
    tkRepeat:
      begin
        // 5.5.4: repeat brackets a statement list directly - in an
        // nkBlock, a tree level of its own (FSpine).
        LNode := FB.AddNode(nkRepeatStmt, NIL_NODE, FPos);
        Inc(FSpine, PAS_STMT_WEIGHT);
        Next;
        LExpr := FB.AddNode(nkBlock, NIL_NODE, FPos);
        ParseBlockUntil(LExpr, [tkUntil]);
        FB.SetLast(LExpr, FPos - 1);
        FB.Adopt(LNode, LExpr);
        Expect(tkUntil, '"until"');
        FB.Adopt(LNode, ParseExpression);
        FB.SetLast(LNode, FPos - 1);
        Exit(LNode);
      end;
    tkWith:
      begin
        // 5.7: multiple targets; body is the last child.
        LNode := FB.AddNode(nkWithStmt, NIL_NODE, FPos);
        Next;
        FB.Adopt(LNode, ParseExpression);
        while CurKind = tkComma do
        begin
          Next;
          FB.Adopt(LNode, ParseExpression);
        end;
        ExpectAfterExpr(tkDo, '"do"');
        FB.Adopt(LNode, ParseStatement);
        FB.SetLast(LNode, FPos - 1);
        Exit(LNode);
      end;
    tkGoto:
      begin
        LNode := FB.AddNode(nkGotoStmt, NIL_NODE, FPos);
        Next;
        // 5.6.4: an IDENTIFIER label is a reference to a `label`-section
        // declaration, so it gets a node the resolver can bind. A numeric
        // label declares no name - it is an nkIntLit leaf (F16), which the
        // resolver does not bind.
        if CurKind = tkIdentifier then
        begin
          FB.Adopt(LNode, FB.AddNode(nkIdent, NIL_NODE, FPos));
          Next;
        end
        else if CurKind = tkIntLiteral then
        begin
          FB.Adopt(LNode, FB.AddNode(nkIntLit, NIL_NODE, FPos));
          Next;
        end
        else
          Error('label expected');
        FB.SetLast(LNode, FPos - 1);
        Exit(LNode);
      end;
    tkRaise:
      begin
        // 18.3.1: bare re-raise or raise expr [at addr].
        LNode := FB.AddNode(nkRaiseStmt, NIL_NODE, FPos);
        Next;
        if not (CurKind in BLOCK_ENDERS + [tkSemicolon, tkEndOfFile]) then
        begin
          FB.Adopt(LNode, ParseExpression);
          if IsWord('at') then
          begin
            Next;
            FB.Adopt(LNode, ParseExpression);
          end;
        end;
        FB.SetLast(LNode, FPos - 1);
        Exit(LNode);
      end;
    tkTry:
      Exit(ParseTryStmt);
    tkAsm:
      begin
        // 6.10: opaque BASM token range up to the matching end.
        LNode := FB.AddNode(nkAsmStmt, NIL_NODE, FPos);
        ParseAsmBody(LNode);
        Expect(tkEnd, '"end"');
        FB.SetLast(LNode, FPos - 1);
        Exit(LNode);
      end;
    tkVar:
      Exit(ParseInlineVar(False));
    tkConst:
      Exit(ParseInlineVar(True));
    tkSemicolon, tkEnd, tkUntil, tkFinally, tkExcept, tkElse, tkEndOfFile:
      Exit(FB.AddNode(nkEmptyStmt, NIL_NODE, FPos));
    tkIdentifier:
      if PeekKind(1) = tkColon then
      begin
        // 5.6.4: label
        LNode := FB.AddNode(nkLabeledStmt, NIL_NODE, FPos);
        FB.Adopt(LNode, FB.AddNode(nkIdent, NIL_NODE, FPos));
        Next; // label
        Next; // ':'
        FB.Adopt(LNode, ParseLabelTarget);
        FB.SetLast(LNode, FPos - 1);
        Exit(LNode);
      end;
    tkIntLiteral:
      if PeekKind(1) = tkColon then
      begin
        LNode := FB.AddNode(nkLabeledStmt, NIL_NODE, FPos);
        FB.Adopt(LNode, FB.AddNode(nkIntLit, NIL_NODE, FPos));   // F16
        Next;
        Next;
        FB.Adopt(LNode, ParseLabelTarget);
        FB.SetLast(LNode, FPos - 1);
        Exit(LNode);
      end;
  end;

  // Expression statement / assignment (5.1). LStart is captured BEFORE
  // ParseExpression runs - by the time it returns, FPos has already moved
  // past the whole LHS expression, so creating the wrapper node AT THAT
  // POINT (as this used to) gave nkAssign/nkExprStmt a FirstToken sitting
  // near the END of the statement instead of its true start (the same
  // "wrapper created after its child" trap nkMember's own dot-position
  // FirstToken is - see PasTree.Ast.pas - except THAT one is a deliberate,
  // documented, worked-around-in-consumers quirk; this one was a plain
  // bug with no consumer relying on the wrong position, caught by go-to-
  // implementation landing the cursor at the end of the first line instead
  // of its start).
  LStart := FPos;
  LExpr := ParseExpression;
  if CurKind = tkAssign then
  begin
    LNode := FB.AddNode(nkAssign, NIL_NODE, LStart);
    FB.Adopt(LNode, LExpr);
    Next;
    FB.Adopt(LNode, ParseExpression);
    if CurKind = tkAssign then
      ChainedAssign(LNode);
    FB.SetLast(LNode, FPos - 1);
    Result := LNode;
  end
  else
  begin
    // `N = 1;`: a designator compared where it is assigned is `E2029 ':='
    // expected but '=' found` at the `=` - a variable, a field, an element,
    // a dereference, a parenthesized one; another comparison is the
    // analysis' E2014, and a call's own errors come first for dcc
    // (`F(1) = 2` is E2034), so a call is left to them (5.1.1, dcc32 37.0,
    // 2026-12-11). Not where the statement only follows an error said at
    // the token before it (`begin ... until G = 2;`: the `until` is the
    // one row, spec 5).
    if (LExpr <> NIL_NODE) and (FB.Kind(LExpr) = nkBinaryOp) and
       not ((FDiagCount > 0) and
            (FDiags[FDiagCount - 1].VisIndex >= LStart - 1)) and
       (FB.AuxOf(LExpr) >= 0) and (FB.AuxOf(LExpr) <= FLast) and
       (VisKind(FB.AuxOf(LExpr)) = tkEqual) and
       AssignableShape(FB.FirstChild(LExpr)) then
      ErrorAt(FB.AuxOf(LExpr), '":=" expected, found "="');
    LNode := FB.AddNode(nkExprStmt, NIL_NODE, LStart);
    FB.Adopt(LNode, LExpr);
    FB.SetLast(LNode, FPos - 1);
    Result := LNode;
  end;
  finally
    FSpine := LSpine;
    LeaveGuard;
  end;
end;

{ TPasParser - declarations ------------------------------------------------- }

function TPasParser.AddName: Integer;
begin
  Result := FB.AddNode(nkIdent, NIL_NODE, FPos);
  FB.AddFlag(Result, nfName);
end;

procedure TPasParser.ParseMoreNames(ADecl: Integer; AAttrs: Boolean;
  const AMissing: string);
var
  LAttrs: Integer;
begin
  while CurKind = tkComma do
  begin
    Next;
    if AAttrs then
    begin
      LAttrs := ParseAttrGroups;
      if LAttrs <> NIL_NODE then
        FB.Adopt(ADecl, LAttrs);
    end;
    if CurKind = tkIdentifier then
    begin
      FB.Adopt(ADecl, AddName);
      Next;
    end
    else
      Error(AMissing);
  end;
end;

function TPasParser.ParseQualifiedName: Integer;
var
  LNode, LChild: Integer;
begin
  Result := FB.AddNode(nkIdent, NIL_NODE, FPos);
  FH := 1;
  if CurKind = tkIdentifier then
    Next
  else
  begin
    // No name: the node takes no token (the next construct's, or the end
    // of the file - `unit` alone), so a sibling after it is not anchored
    // inside it.
    Error('name expected');
    FB.SetLast(Result, FPos - 1);
  end;
  while CurKind = tkDot do
  begin
    LNode := FB.AddNode(nkMember, NIL_NODE, FPos);
    FB.Adopt(LNode, Result);
    Next;
    LChild := FB.AddNode(nkIdent, NIL_NODE, FPos);
    if CurKind = tkIdentifier then
      Next
    else
      Error('name expected');
    FB.Adopt(LNode, LChild);
    FB.SetLast(LNode, FPos - 1);
    Inc(FH);
    Result := CheckDeep(LNode);
  end;
end;

function TPasParser.ParseUsesClause(AUnit: Boolean): Integer;
var
  LItem, LPath: Integer;
begin
  // 1.2.1; program-level items may carry `in 'path'`.
  Result := FB.AddNode(nkUsesClause, NIL_NODE, FPos);
  Next; // uses
  repeat
    // A list cut short - `uses UB,` with the next section's keyword on the
    // following line, the state of typing a unit into it: no item. One built
    // here was named after the keyword (`type`), looked for on the search
    // path, and its F1027 closed the unit's E2003 gate (audit B2-04).
    if CurKind <> tkIdentifier then
    begin
      Error('name expected');
      if CurKind = tkSemicolon then
        Next;   // `uses ;`, `uses A, ;` - the clause's own end
      FB.SetLast(Result, FPos - 1);
      Exit;
    end;
    LItem := FB.AddNode(nkUsesItem, NIL_NODE, FPos);
    FB.Adopt(LItem, ParseQualifiedName);
    if CurKind = tkIn then
    begin
      // A unit's `uses` takes no `in 'file'` (1.2.1; dcc64 37.0, spec audit
      // g1 UnitIn: `',' or ';' expected but 'IN' found`); the path is still
      // read into the item.
      if AUnit then
        Error('"," or ";" expected, found "in"');
      Next;
      // The path is one string literal in any spelling of B.6 (1.2.1; dcc64
      // 37.0, 2026-11-29): `'Q14'#117'.pas'`, `#81'14u.pas'`, a multiline
      // literal - every adjacent element is the one nkStrLit.
      if StringElementFollows(FPos) then
      begin
        LPath := FB.AddNode(nkStrLit, NIL_NODE, FPos);
        if CurKind = tkCaret then
          SkipCaret
        else
          Next;
        SkipStringElements;
        FB.SetLast(LPath, FPos - 1);
        FB.Adopt(LItem, LPath);
      end
      else
        Error('file path string expected');
    end;
    FB.SetLast(LItem, FPos - 1);
    FB.Adopt(Result, LItem);
    if CurKind = tkComma then
      Next
    else if CurKind = tkIdentifier then
      // A missing comma - the author is typing a unit into the list. Read on
      // as if it were there: breaking out here made every unit after the
      // cursor a stray token, 15 imports lost per keystroke on the client hub
      // unit and its whole reach redone (2026-09-04).
      Error('"," expected')
    else
      Break;
  until CurKind = tkEndOfFile;
  Expect(tkSemicolon, '";"');
  FB.SetLast(Result, FPos - 1);
end;

{ 1.1.1 (F17, dcc64 37.0 probed): the legacy parameter list of a program,
  `program X(Input, Output);` - plain identifiers, at least one, commas
  between (`()`, a number, a dotted name, `begin`, a typed `Input: Text` are
  E2029; `&begin` is a name). They declare nothing and refer to nothing, so
  each is a bare nkIdent no pass resolves. dcc gives a `library` none
  (E2029 "';' expected"): one parse diagnostic, the list read all the same. }
function TPasParser.ParseProgramParams(ALibrary: Boolean): Integer;
begin
  Result := FB.AddNode(nkProgramParams, NIL_NODE, FPos);
  if ALibrary then
    Error('";" expected');
  Next; // (
  while True do
  begin
    if CurKind <> tkIdentifier then
    begin
      Error('identifier expected');
      Break;
    end;
    FB.Adopt(Result, FB.AddNode(nkIdent, NIL_NODE, FPos));
    Next;
    if CurKind = tkComma then
      Next
    else
    begin
      if CurKind <> tkRParen then
        Error('"," or ")" expected');
      Break;
    end;
  end;
  // Recovery as before the list was read: on to the `)`, but no further
  // than the header's `;`.
  while not (CurKind in [tkRParen, tkSemicolon, tkEndOfFile]) do
    Next;
  if CurKind = tkRParen then
    Next;
  FB.SetLast(Result, FPos - 1);
end;

{ 19.3.2 (F32, dcc64 37.0 probed): whether the attribute at the cursor is
  written as a name. dcc takes ANY expression as an attribute - `['abc']`,
  `[1 + 2]`, `[-X]`, `[(TA)]`, `[1..2]`, `[inherited]`, and a name that is no
  attribute class followed by more, `[C + 1]`, `[F(1) * 2]` - and drops it
  with W1074, looking up no name in it (`[(Undeclared)]` compiles); an
  attribute class allows its name and arguments only (`[TA + 1]` is E2029).
  So the choice is syntactic: a name, dotted, its `(...)` arguments, then a
  token that does not go on with an expression - else the attribute is one
  expression. A `<` after the name is read as type arguments, as before (dcc
  refuses those, E2029, and `[C < 1]` with them). Pure lookahead. }
function TPasParser.AttrIsName: Boolean;
const
  EXPR_GOES_ON = [tkPlus, tkMinus, tkStar, tkSlash, tkEqual, tkNotEqual,
    tkGreater, tkLessEqual, tkGreaterEqual, tkLParen, tkLBracket, tkDot,
    tkDotDot, tkCaret, tkAnd, tkAs, tkDiv, tkIn, tkIs, tkMod, tkOr, tkShl,
    tkShr, tkXor];
var
  LOff, LDepth: Integer;
begin
  if not (CurKind in [tkIdentifier, tkString, tkFile]) then
    Exit(False);
  LOff := 1;
  while (PeekKind(LOff) = tkDot) and
        (PeekKind(LOff + 1) in [tkIdentifier, tkString, tkFile]) do
    Inc(LOff, 2);
  if PeekKind(LOff) = tkLParen then
  begin
    LDepth := 0;
    repeat
      case PeekKind(LOff) of
        tkLParen, tkLBracket:
          Inc(LDepth);
        tkRParen, tkRBracket:
          Dec(LDepth);
        tkSemicolon, tkEndOfFile:
          Exit(True); // cut short: the name form reports it, as before
      end;
      Inc(LOff);
    until LDepth <= 0;
  end;
  Result := not (PeekKind(LOff) in EXPR_GOES_ON);
end;

{ 14.1.1: at the `[` opening an interface body, a name - `[SID]`,
  `[Unit.SID]`, `[Mark]` - followed by `]` or `+`: the shapes read as the
  GUID clause (ParseClassLike). Pure lookahead. }
function TPasParser.GuidNameAhead: Boolean;
var
  LOff: Integer;
begin
  if PeekKind(1) <> tkIdentifier then
    Exit(False);
  LOff := 2;
  while (PeekKind(LOff) = tkDot) and (PeekKind(LOff + 1) = tkIdentifier) do
    Inc(LOff, 2);
  Result := PeekKind(LOff) in [tkRBracket, tkPlus];
end;

// `[Result]` with no `:` after it - see ParseAttrGroups, which reports
// through here so that the texts' temporaries are not its own.
procedure TPasParser.ReportBareResultAttr;
begin
  ErrorAt(FPos + 1, Format('%s expected but %s found',
    [QuotedStr(':'), QuotedStr(FSrc.VisibleText(FPos + 1))]));
  if PeekKind(1) = tkDot then
    ErrorAt(FPos + 1, Format('%s or %s expected but %s found',
      [QuotedStr(','), QuotedStr(']'), QuotedStr('.')]));
end;

// The Aux of the compiler-recognized attribute name at the cursor (19.3.3),
// amaNone for any other token.
function TPasParser.AttrMagicAuxHere: Integer;
begin
  if CurKind = tkIdentifier then
    Result := PasAttrMagicAux(LowerCase(CurText))
  else
    Result := PasAttrMagicAux('');
end;

// An empty attribute item of group AGroup, anchored at the cursor's `]`.
procedure TPasParser.AddEmptyAttr(AGroup: Integer);
var
  LAttr: Integer;
begin
  LAttr := FB.AddNode(nkAttribute, NIL_NODE, FPos);
  FB.SetLast(LAttr, FPos - 1);
  FB.SetAux(LAttr, amaNone);
  FB.Adopt(AGroup, LAttr);
end;

function TPasParser.ParseAttrGroups: Integer;
var
  LAttr, LMagic, LDepth: Integer;
  LTarget, LDropped: Boolean;
begin
  // 19.3.2: one node collecting all adjacent [ ... ] groups.
  if CurKind <> tkLBracket then
    Exit(NIL_NODE);
  Result := FB.AddNode(nkAttrGroup, NIL_NODE, FPos);
  while CurKind = tkLBracket do
  begin
    Next;
    // An empty item - `[]`, the last of `[TA,]` - is dropped with its W1074
    // as any other (19.3.7): an attribute with no child and no token, at the
    // `]` (dcc64 37.0, cov-g7 e_empty, e_trailing_comma).
    if CurKind = tkRBracket then
      AddEmptyAttr(Result);
    while not (CurKind in [tkRBracket, tkEndOfFile]) do
    begin
      // An empty item before a comma - each of `[,]`, the middle of `[TA,,
      // TB]` - is dropped with its W1074 too, at the comma (dcc64 37.0,
      // 2026-12-01).
      if CurKind = tkComma then
      begin
        AddEmptyAttr(Result);
        Next;
        if CurKind = tkRBracket then
          AddEmptyAttr(Result);
        Continue;
      end;
      LAttr := FB.AddNode(nkAttribute, NIL_NODE, FPos);
      // A target before the attribute, `[Result: Tag] function F` - one
      // attribute's, not the group's (`[Tag, Result: Other]`, dcc64 37.0,
      // local/probe-b56 R1, R2). dcc takes any word there and drops an
      // attribute with a target other than Result (W1074, PasAttrIsName);
      // of the reserved words `unit` alone is one (`[unit: Zork]`).
      LTarget := (CurKind in [tkIdentifier, tkUnit]) and
        (PeekKind(1) = tkColon);
      LDropped := False;
      if LTarget then
      begin
        LDropped := not IsWord('result') and
          not FSrc.VisibleTextEquals(FPos, '&result');
        FB.AddFlag(LAttr, nfAttrTarget);
        Next;
        Next;
      end;
      if not LTarget and (CurKind = tkUnit) then
      begin
        // `unit` with no `:` after it, as `Result` below: E2029 at the next
        // token and the attribute is dropped (dcc 37.0: warnbreadth m5_t04, m5_t05).
        ReportBareResultAttr;
        Next;
        if not (CurKind in [tkRBracket, tkComma, tkEndOfFile]) then
          FB.Adopt(LAttr, ParseRangeElem);
        FB.SetAux(LAttr, amaNone);
        LDropped := True;
      end
      else if not LTarget and (CurKind = tkIdentifier) and (IsWord('result') or
              FSrc.VisibleTextEquals(FPos, '&result')) then
      begin
        // `Result` with no `:` after it - `[Result]`, `[Result(1)]`, `[Result,
        // Tag]` - is dcc's `E2029 ':' expected but ']' found` at the next
        // token, and the attribute is dropped (W1074, PasAttrIsName); a `.`
        // after it is a second E2029 (dcc64 37.0, 2026-11-13). Read as one
        // expression, as a dropped attribute is.
        ReportBareResultAttr;
        FB.Adopt(LAttr, ParseRangeElem);
        FB.SetAux(LAttr, amaNone);
      end
      else if AttrIsName then
      begin
        // 19.3.3: captured BEFORE ParseTypeRef consumes it -- simple-name
        // only (none of the compiler-recognized names is ever realistically
        // written dotted-qualified, so a qualified spelling just misses the
        // tag rather than mis-tagging something else).
        LMagic := AttrMagicAuxHere;
        FB.Adopt(LAttr, ParseTypeRef);
        if CurKind = tkLParen then
        begin
          FH := 1;
          ParseArgList(LAttr);
        end;
        FB.SetAux(LAttr, LMagic);
      end
      else
      begin
        // F32: one expression, a range too (`[1..2]` compiles).
        FB.Adopt(LAttr, ParseRangeElem);
        FB.SetAux(LAttr, amaNone);
        LDropped := True;
      end;
      // What follows a dropped attribute is not read, up to its `,` or
      // `]` (19.3.7): `[1 + 2: Zork]`, `[Zork: Other: Third]`, `[(1):
      // Zork(Undeclared)]` compile with the one W1074.
      if LDropped then
      begin
        LDepth := 0;
        while not (CurKind in [tkEndOfFile, tkSemicolon, tkBegin, tkEnd]) do
        begin
          case CurKind of
            tkLParen:
              Inc(LDepth);
            tkRParen:
              if LDepth = 0 then
                Break
              else
                Dec(LDepth);
            tkComma, tkRBracket:
              if LDepth = 0 then
                Break;
          end;
          Next;
        end;
      end;
      FB.SetLast(LAttr, FPos - 1);
      FB.Adopt(Result, LAttr);
      if CurKind = tkComma then
      begin
        Next;
        if CurKind = tkRBracket then
          AddEmptyAttr(Result);
      end
      else
        Break;
    end;
    Expect(tkRBracket, '"]"');
  end;
  FB.SetLast(Result, FPos - 1);
end;

procedure TPasParser.ParseHintsOpt(ANode: Integer; ARefused: Boolean);
var
  LHint: Integer;
  LMessage, LDeprecated: Boolean;
begin
  // 2.5.2: the other hints may repeat, `deprecated` stands once - a second
  // one is `E1030 Invalid compiler directive: 'DEPRECATED'` at it (dcc64
  // 37.0, 2026-12-02).
  LDeprecated := False;
  // 2.5.2 hint directives after a declaration. Each hint is its own
  // nkDirective child (mirroring ParseRoutineDirectives), so the demo
  // highlighter's AST-precise BuildWeakKeywordSpans can color it - a hint
  // consumed by plain Next with no node (the old behavior) is invisible to
  // that walk and stays uncolored (real bug: `X = 1 deprecated 'msg';`).
  while IsHintWord(FPos) do
  begin
    LHint := FB.AddNode(nkDirective, NIL_NODE, FPos);
    // A hint the declaration refuses (its E2029 said) is read and kept for
    // the highlighter, Aux 3: it marks nothing (no W1000 at a use; dcc64
    // 37.0, 2026-12-15).
    if ARefused then
      FB.SetAux(LHint, 3);
    LMessage := IsWord('deprecated');
    if LMessage and LDeprecated then
      ErrorDirective('E1030', True);
    LDeprecated := LDeprecated or LMessage;
    Next;
    // `deprecated 'use Y'`: the one hint with a message.
    if LMessage and (CurKind = tkStringLiteral) then
    begin
      FB.Adopt(LHint, FB.AddNode(nkStrLit, NIL_NODE, FPos));
      Next;
    end;
    FB.SetLast(LHint, FPos - 1);
    FB.Adopt(ANode, LHint);
  end;
  FB.SetLast(ANode, FPos - 1);
end;

// `reference to` where no type declaration's right side stands: the two
// errors ParseTypeExpr describes at its call. Here, so that the text's
// temporaries are not ParseTypeExpr's own - it is entered for every type.
procedure TPasParser.ReportMisplacedReference;
begin
  ErrorAt(FPos, 'Undeclared identifier: ''reference''');
  FDiags[FDiagCount - 1].Code := 'E2003';
  ErrorAt(FPos + 3, Format('Identifier expected but ''%s'' found',
    [FSrc.VisibleText(FPos + 3)]));
  FDiags[FDiagCount - 1].Code := 'E2029';
end;

{ What dcc wants after a type in ASlot, in its E2029 text: a parameter's type
  ends at `;`, `)` or a default's `=`, a typed constant's at its `=`, the
  rest at `;` (dcc64 37.0). }
function TPasParser.SlotEndText(ASlot: TPasTypeSlot): string;
begin
  case ASlot of
    tsParam: Result := '";", ")" or "="';
    tsConst: Result := '"="';
  else
    Result := '";"';
  end;
end;

{ 6.2.7, 6.1.1, 10.1.1, 13.1.1: a parameter's type, a function's result, a
  pointer's target and a property's type are a type NAME - `string` and `file` among them, and a
  parameter's `array of T` / `array of const`. A type written in place there
  is `E2029 Identifier expected but 'SET' found` at its first token (an
  array, a set, an enumeration, a record, a pointer, a procedural type, a
  subrange; `packed` a parameter's caller reports); a parameter's `array[0..1]
  of` is `'OF' expected but '[' found`, its `file of` `';', ')' or '='
  expected but 'OF' found`, a pointer's `';' expected but 'OF' found` (dcc64 37.0, 2026-12-02). Nothing is consumed: the
  type is read as written. }
procedure TPasParser.CheckNamedType(ASlot: TPasTypeSlot);
begin
  case CurKind of
    tkIdentifier, tkString:
      ;
    tkFile:
      if (ASlot in [tsParam, tsPointer]) and (PeekKind(1) = tkOf) then
        ErrorSlotEnd(FPos + 1, ASlot, '"of"');
    tkArray:
      if ASlot <> tsParam then
        ErrorFound('identifier')
      else if PeekKind(1) = tkLBracket then
        ErrorAt(FPos + 1, '"of" expected, found "["');
    tkPacked:
      if ASlot <> tsParam then
        ErrorFound('identifier');
  else
    ErrorFound('identifier');
  end;
end;

{ 7.1.3: `string[N]` is written as a declared type, a variable's, a field's,
  a typed constant's, an element's or a type argument. A distinct `type
  string[5]`, a parameter's type, a result's and a pointer's target read
  `string` as the type and stop at the `[`: `E2029 ';' expected but '['
  found` (a parameter's `';', ')' or '='`); a property's is `E2128 INDEX,
  READ or WRITE clause expected, but '[' found` (dcc64 37.0). The cursor is
  at `string`; the capacity is still read. }
procedure TPasParser.ReportShortStringAt(ASlot: TPasTypeSlot);
begin
  if ASlot = tsProperty then
  begin
    ErrorAt(FPos + 1, 'INDEX, READ or WRITE clause expected, but ''['' found');
    FDiags[FDiagCount - 1].Code := 'E2128';
  end
  else
    ErrorSlotEnd(FPos + 1, ASlot, '"["');
end;

{ 7.1.2: a name with an argument list is no type - the code-page form
  `AnsiString(CP)` exists in a distinct type only (`type AnsiString(1252)`).
  As a declaration's, a field's, a typed constant's, a parameter's, a
  result's, a pointer's or an element's type it is `E2029 ';' expected but
  '(' found` at the `(` (a typed constant's `'='`, a parameter's `';', ')' or
  '='`), as a property's `E2128 INDEX, READ or WRITE clause expected, but
  '(' found` (dcc64 37.0, 2026-12-02). The call stays in the tree as written. }
procedure TPasParser.ReportCallType(AParen: Integer; ASlot: TPasTypeSlot);
begin
  if ASlot = tsProperty then
  begin
    ErrorAt(AParen, 'INDEX, READ or WRITE clause expected, but ''('' found');
    FDiags[FDiagCount - 1].Code := 'E2128';
  end
  else
    ErrorSlotEnd(AParen, ASlot, '"("');
end;

{ 7.1.2: the code page of `type AnsiString(CP)` is a Word - 0..65535, 0
  included; -1 and 65536 are `E1012 Constant expression violates subrange
  bounds` (dcc64 37.0, 2026-12-02). Judged here for an integer literal,
  signed or not, alone between the parentheses; any other expression is
  left to what folds it. }
procedure TPasParser.CheckCodePage(AParen: Integer);
var
  LTok: Integer;
  LValue: Int64;
begin
  LTok := AParen + 1;
  if (LTok < FLast) and (VisKind(LTok) in [tkMinus, tkPlus]) then
    Inc(LTok);
  if (LTok + 1 > FLast) or (VisKind(LTok) <> tkIntLiteral) or
     (VisKind(LTok + 1) <> tkRParen) then
    Exit;
  LValue := StrToInt64Def(FSrc.VisibleText(LTok), 0);
  if VisKind(LTok - 1) = tkMinus then
    LValue := -LValue;
  if (LValue < 0) or (LValue > 65535) then
  begin
    ErrorAt(AParen + 1, 'Constant expression violates subrange bounds');
    FDiags[FDiagCount - 1].Code := 'E1012';
  end;
end;

{ Where a subrange's upper bound ends (2.2.5, dcc64 37.0 probed 2026-09-27):
  in the declared type of a var-section variable or a typed constant
  (FEqEndsBound) a top-level `=` ends the upper bound of the subrange that
  closes the type - directly, or as the element of `set of` or of an array -
  since the initializer follows: `const A: 0..31 = 5;`, `var V: 0..31 = 7;`,
  `const S: set of 0..31 = [1];`. Everywhere else the bound is a whole
  expression, `=` included: a type declaration (`T = False..1 = 1` has the
  bound `1 = 1`), a field of a record or class, a class var, the lower bound
  (`const A: 1 = 1..True = True;` compiles), an array index inside its
  brackets (`const A: array[False..1 = 1] of Integer = (1, 2);`) and
  anything under `packed` - `var V: packed array[0..1] of False..1 = 1;`
  compiles with no initializer, and `... of 0..31 = (3, 4);` is E2029. }
function TPasParser.ParseTypeExpr: Integer;
var
  LNode, LExpr, LStart, LParen: Integer;
  LEqEnds, LProcTail, LNoPack, LRefOk: Boolean;
  LSlot: TPasTypeSlot;
begin
  LSlot := FTypeSlot;
  FTypeSlot := tsAny;
  if not EnterGuard then
    Exit(GuardSkip);
  // The flags are this type's alone: a nested type sees them only where it
  // closes this one (set of, an array's element; FProcTail also under
  // `packed` - `var A: packed array[0..1] of procedure; stdcall;` compiles).
  LEqEnds := FEqEndsBound;
  FEqEndsBound := False;
  LProcTail := FProcTail;
  FProcTail := False;
  LRefOk := FTypeDeclRhs;
  FTypeDeclRhs := False;
  try
  // The head of the NEXT declaration, on its own line, where a type was due:
  // the author has not typed the type yet (`E` above `Reserve: ...`, `TArr =
  // array` above `TRecno = Integer;`). Not consumed - the caller's recovery
  // lands on it. See TokenStartsLine for why the line break may be used.
  if AtLineDeclHead then
  begin
    Error('type expected');
    Exit(FB.AddNode(nkError, NIL_NODE, FPos));
  end;
  if LSlot in [tsParam, tsResult, tsPointer, tsProperty] then
    CheckNamedType(LSlot);
  case CurKind of
    tkPacked:
      begin
        // F3: `packed` stands before the type it packs, outside that type's
        // span - the enclosing node's token - and nfPacked on the type says
        // it was written. dcc64 37.0 takes it before a record, an array, a
        // set, a file, a class (a forward one and `class of` too) and an
        // object; before anything else, and before a second `packed`, it
        // is E2006, at the token after the word - dcc's one row there
        // (`packed Integer`, `packed;`, `packed packed record`).
        Next;
        LNoPack := not (CurKind in [tkRecord, tkArray, tkSet, tkFile,
          tkClass, tkObject]);
        if LNoPack then
        begin
          ErrorCode('E2006', 'PACKED not allowed here', NIL_NODE);
          if CurKind in [tkSemicolon, tkEndOfFile] then
            Exit(FB.AddNode(nkMissing, NIL_NODE, FPos));
        end;
        FProcTail := LProcTail;
        LNode := ParseTypeExpr;   // FEqEndsBound stays off under `packed` - see above
        if not LNoPack and (FB.Kind(LNode) in [nkRecordType, nkArrayType,
           nkSetType, nkFileType, nkClassType, nkObjectType, nkClassOf]) then
          FB.AddFlag(LNode, nfPacked);
        Exit(LNode);
      end;
    tkArray:
      Exit(ParseArrayType(LEqEnds, LProcTail));
    tkSet:
      begin
        LNode := FB.AddNode(nkSetType, NIL_NODE, FPos);
        Next;
        Expect(tkOf, '"of"');
        FEqEndsBound := LEqEnds;
        FB.Adopt(LNode, ParseTypeExpr);
        FB.SetLast(LNode, FPos - 1);
        Exit(LNode);
      end;
    tkFile:
      begin
        LNode := FB.AddNode(nkFileType, NIL_NODE, FPos);
        Next;
        if CurKind = tkOf then
        begin
          Next;
          FB.Adopt(LNode, ParseTypeExpr);
        end;
        FB.SetLast(LNode, FPos - 1);
        Exit(LNode);
      end;
    tkCaret:
      begin
        LNode := FB.AddNode(nkPointerType, NIL_NODE, FPos);
        Next;
        FTypeSlot := tsPointer;
        FB.Adopt(LNode, ParseTypeExpr);
        FB.SetLast(LNode, FPos - 1);
        Exit(LNode);
      end;
    tkClass:
      begin
        if PeekKind(1) = tkOf then
        begin
          LNode := FB.AddNode(nkClassOf, NIL_NODE, FPos);
          Next;
          Next;
          CheckClassOfTarget;
          FB.Adopt(LNode, ParseTypeRef);
          FB.SetLast(LNode, FPos - 1);
          Exit(LNode);
        end;
        Exit(ParseClassLike(tkClass));
      end;
    tkInterface, tkDispinterface, tkRecord, tkObject:
      Exit(ParseClassLike(CurKind));
    tkProcedure, tkFunction:
      // A NAMED routine header (`procedure Foo`) is not a procedural type -
      // it is the next member or declaration, and the type being declared has
      // no type yet (`type s =` typed above a method, 2026-09-04). Reading it
      // as `s = procedure` swallowed the method, and its failed `;` then
      // skipped the class's `end`, so the rest of the unit became members of
      // that class - 17959 symbols with a new identity, a refusal, a rebuild.
      // Not consumed: the caller's recovery lands on the header.
      if (PeekKind(1) = tkIdentifier) and not IsDirectiveWord(FPos + 1) then
      begin
        Error('type expected');
        Exit(FB.AddNode(nkError, NIL_NODE, FPos));
      end
      else
        Exit(ParseProcTypeExpr(False, LProcTail));
    tkLParen:
      Exit(ParseEnumType);
    tkString:
      begin
        if PeekKind(1) = tkLBracket then
        begin
          if LSlot in [tsDistinct, tsParam, tsResult, tsPointer, tsProperty] then
            ReportShortStringAt(LSlot);
          LNode := FB.AddNode(nkStringType, NIL_NODE, FPos);
          Next;
          Next;
          FB.Adopt(LNode, ParseExpression);
          Expect(tkRBracket, '"]"');
          FB.SetLast(LNode, FPos - 1);
          Exit(LNode);
        end;
        LNode := FB.AddNode(nkIdent, NIL_NODE, FPos);
        Next;
        Exit(LNode);
      end;
    tkIdentifier:
      begin
        if IsWord('reference') and (PeekKind(1) = tkTo) and
          (PeekKind(2) in [tkProcedure, tkFunction]) then
        begin
          MarkContextKeyword; // color 'reference' (lexed as an identifier)
          // 17.1.1: only a type declaration's right side reads `reference
          // to`; anywhere else - a variable's, a field's, a parameter's, a
          // result's, a constant's type, an array's element, another
          // reference type's result - `reference` is an identifier: E2003
          // there, and E2029 where the routine heading dcc then reads wants
          // its name (dcc64 37.0, spec audit g3 NestP, local/probe-park/
          // sa4-flow RT1-RT14). The type stays in the tree as written.
          if not LRefOk then
            ReportMisplacedReference;
          Next; // reference
          Next; // to
          // No directive run after a `;` (`reference to procedure; stdcall;`
          // is E2029, dcc64 37.0) - only the one written into the type.
          Exit(ParseProcTypeExpr(True, False));
        end;
        // Type-context: generics always bind (16.3); may be a subrange lo.
        LStart := FPos;
        LExpr := ParseTypeRef;
        LParen := -1;
        if CurKind = tkLParen then
          LParen := FPos;
        // Constant-expression continuations in ordinal positions:
        // array[Ord(reA)..Ord(reB)] - allow selector chains (calls etc.).
        if CurKind in [tkLParen, tkLBracket, tkCaret] then
          LExpr := ParseSelectors(LExpr);
        // An ARITHMETIC continuation says this was never a type reference at
        // all: `type T = A+1..B;` and `array[B-1..B] of Integer` are both
        // dcc-valid and used to be hard parse errors, because only selector
        // continuations were allowed after an identifier head. Re-read the
        // whole thing as the constant expression it is - the literal- and
        // call-headed forms below already take that route. The node built by
        // the type-reference attempt is simply left unadopted.
        if CurKind in PAS_REREAD_TOKENS then
        begin
          FPos := LStart;
          FSplitEq := False;
          LExpr := ParseExpression;
          LParen := -1;
        end;
        if CurKind = tkDotDot then
          Exit(FinishSubrange(LExpr, LEqEnds));
        // A name with an argument list is no type but the code-page form of
        // a distinct type (7.1.2): see ReportCallType.
        if (LParen >= 0) and (LSlot in [tsDecl, tsConst, tsParam, tsResult,
           tsPointer, tsElem, tsProperty]) then
          ReportCallType(LParen, LSlot)
        else if (LParen >= 0) and (LSlot = tsDistinct) then
          CheckCodePage(LParen);
        Exit(LExpr);
      end;
  else
    // Constant-expression subrange: -1..1, $FF..$100, Ord(x)..Ord(y)...
    // A real literal is no ordinal (`0.0..1.0`: E2029 Type expected but real
    // constant found, 2.2.5).
    if CurKind = tkRealLiteral then
      Error('Type expected but real constant found');
    LStart := FPos;
    LExpr := ParseExpression;
    if CurKind = tkDotDot then
      Exit(FinishSubrange(LExpr, LEqEnds));
    // A constant where a type is read is a subrange's lower bound: `var X:
    // 5;`, `file of 5` are E2029 '..' expected at what follows (2.2.5;
    // dcc64 37.0, 2026-12-15). Not where a name slot reported it already.
    if (VisKind(LStart) in [tkIntLiteral, tkStringLiteral, tkControlChar,
       tkCaretChar, tkMinus, tkPlus]) and
       not (LSlot in [tsParam, tsResult, tsPointer, tsProperty]) and
       not AtReported then
      ErrorExpected('".."');
    Result := LExpr;
  end;
  finally
    LeaveGuard;
  end;
end;

{ At the `..` of a subrange whose lower bound ALo is parsed: the nkSubrange
  and its upper bound. One tail for the name-headed and the literal-headed
  bound - the name-headed copy lacked the recovery below, so `array[Lo..`
  above `Reserve: Integer;` read the field's name as the bound (audit B2-05). }
function TPasParser.FinishSubrange(ALo: Integer; AEqEnds: Boolean): Integer;
begin
  Result := FB.AddNode(nkSubrange, NIL_NODE, FPos);
  FB.Adopt(Result, ALo);
  Next;
  // `array[1..` typed above `Reserve: ...`: the upper bound is not there
  // yet, and that field is not it.
  if AtLineDeclHead then
    Error('expression expected')
  else
    FB.Adopt(Result, ParseExpression(AEqEnds));
  FB.SetLast(Result, FPos - 1);
end;

function TPasParser.ParseEnumType: Integer;
var
  LValue: Integer;
begin
  // 2.2.4: ( [attrs] name [= const], ... )
  Result := FB.AddNode(nkEnumType, NIL_NODE, FPos);
  Next; // (
  // An enumerated type has an element, and a `,` is followed by one: `()`
  // and `(a, b, )` are `E2029 Identifier expected but ')' found` at the `)`,
  // which still closes the list (2.2.4; dcc64 37.0).
  if CurKind = tkRParen then
    ErrorFound('identifier');
  while not (CurKind in [tkRParen, tkEndOfFile]) do
  begin
    // `TRecno = Integer;` on its own line is the next declaration, not an
    // element with an explicit ordinal: an element's value ends with `,` or
    // `)`, never `;`. The list has no `)` yet (`TE = (` while typing).
    if AtLineDeclHead and (PeekKind(1) = tkEqual) and (PeekKind(3) = tkSemicolon) then
    begin
      Error('")" expected');
      Break;
    end;
    LValue := FB.AddNode(nkEnumValue, NIL_NODE, FPos);
    // An attribute group before an element, `([Tag] e1, [A, B] e2 = 5)`, is
    // the element's first child, as a parameter's is (2.2.4, 19.3.2; dcc64
    // 37.0, spec audit g6 A03, CB: compiles, the group checked as any other).
    if CurKind = tkLBracket then
      FB.Adopt(LValue, ParseAttrGroups);
    if CurKind = tkIdentifier then
    begin
      FB.Adopt(LValue, FB.AddNode(nkIdent, NIL_NODE, FPos));
      Next;
    end
    else
    begin
      // `(e1, [Tag])`, `(a, , b)`: one E2029 at the token, which is
      // consumed unless it closes the list or separates the next element
      // (dcc64 37.0: `Identifier expected but ',' found` alone).
      ErrorFound('identifier');
      if not (CurKind in [tkRParen, tkComma]) then
        Next;
    end;
    if CurKind = tkEqual then
    begin
      Next;
      FB.Adopt(LValue, ParseExpression);
    end;
    FB.SetLast(LValue, FPos - 1);
    FB.Adopt(Result, LValue);
    if CurKind <> tkComma then
      Break;
    Next;
    if CurKind = tkRParen then
      ErrorFound('identifier');
  end;
  Expect(tkRParen, '")"');
  FB.SetLast(Result, FPos - 1);
end;

// AEqualEnds, AProcTail: the array closes a var's or typed constant's type
// (a declaration's type), so its element type does too (see ParseTypeExpr);
// the index types, inside their brackets, never do.
function TPasParser.ParseArrayType(AEqualEnds, AProcTail: Boolean): Integer;
begin
  // 8.1/8.2: array [dims] of (const | T)
  Result := FB.AddNode(nkArrayType, NIL_NODE, FPos);
  Next; // array
  if CurKind = tkLBracket then
  begin
    Next;
    // 8.1.2: the brackets hold one index type or more, a `,` before each
    // further one: `array[]` and `array[0..1, ]` are `E2029 Type expected
    // but ']' found` at the `]` (dcc64 37.0).
    if CurKind = tkRBracket then
      ErrorFound('type');
    while not (CurKind in [tkRBracket, tkEndOfFile]) do
    begin
      FB.Adopt(Result, ParseTypeExpr);
      if CurKind <> tkComma then
        Break;
      Next;
      if CurKind = tkRBracket then
        ErrorFound('type');
    end;
    Expect(tkRBracket, '"]"');
  end;
  Expect(tkOf, '"of"');
  if CurKind = tkConst then
  begin
    FB.SetAux(Result, 1); // array of const (6.2.6)
    Next;
  end
  else
  begin
    FEqEndsBound := AEqualEnds;
    FProcTail := AProcTail;
    FTypeSlot := tsElem;
    FB.Adopt(Result, ParseTypeExpr);
  end;
  FB.SetLast(Result, FPos - 1);
end;

{ 6.6.1 procedural types; of object / reference to variants. Every directive
  is an nkDirective child after the parameters and the result type, in the
  order written - dcc64 37.0 takes them in two places (probed 2026-09-27):

  - written into the type, before and after `of object`: `procedure stdcall`,
    `function(A: Integer): Integer cdecl`, `procedure stdcall of object`. The
    conventions (register pascal cdecl stdcall safecall winapi), far, near,
    varargs, overload, export and assembler; a hint after the type is the
    DECLARATION's (`T = procedure library;` warns W1001 of T), so the run
    leaves the hint words to ParseHintsOpt.
  - after a `;`, where the type closes a declaration's type (ATail - a type,
    a variable, a field, a typed or inline constant, an inline var, directly
    or as an array's element): `TFn = function: T; stdcall;`, `P: procedure;
    cdecl = nil;`, `A: array[0..1] of procedure; stdcall;`. One run, and
    only a convention, far or near starts it - taken whatever follows, as dcc
    does: after `var P: procedure;` a statement `pascal;` is P's convention,
    not a call, while `varargs: Integer` is the next variable. The run ends
    where the declaration goes on: `;`, the `=` or `:=` of an initializer, a
    field list's `end` or `)`. Not after `reference to` (E2029). The run was
    once read by the SECTION after any declaration's `;`, and a directive
    word naming the next declaration went with it: a component suite's
    `Unsafe = class` after a method, and everything after it - 283 false
    E2003. Behind a procedural type only, and from a convention on, no
    declaration can be reached.

  The `;` of the second form is the type's own token, and the first directive
  after it has Aux 1. `procedure; stdcall` and `procedure stdcall` are one
  type, but not one `.dcu`: with a result type that names an alias and an
  EXTERNALSYM or NODEFINE directive naming the type dcc writes two records
  of its entry in the other order (F29), so the tree keeps which was
  written. The last convention wins (`procedure stdcall; cdecl` is cdecl);
  the tree keeps every one. }
procedure TPasParser.ReportProcResult;
begin
  ErrorAt(FPos, 'Procedure cannot have a result type');
  FDiags[FDiagCount - 1].Code := 'E2025';
end;

function TPasParser.ParseProcTypeExpr(ARefTo, ATail: Boolean): Integer;
var
  LFunction: Boolean;
begin
  Result := FB.AddNode(nkProcType, NIL_NODE, FPos);
  if ARefTo then
    FB.SetAux(Result, 2);
  LFunction := CurKind = tkFunction;
  Next; // procedure/function
  if CurKind = tkLParen then
    FB.Adopt(Result, ParseParamList(tkRParen));
  if CurKind = tkColon then
  begin
    if not LFunction then
      ReportProcResult;
    Next;
    FTypeSlot := tsResult;
    FB.Adopt(Result, ParseTypeExpr);
  end
  else if LFunction then
  begin
    // 6.6.1: a function type names its result (E2023, as a heading's).
    ErrorAt(FPos, 'Function needs result type');
    FDiags[FDiagCount - 1].Code := 'E2023';
  end;
  ParseDirectiveRun(Result, False);
  if (CurKind = tkOf) and (PeekKind(1) = tkObject) then
  begin
    // 17.1.1: a `reference to` type is no method pointer - `of object`
    // after it is `E2029 ';' expected but 'OF' found` (dcc64 37.0,
    // 2026-12-02); read as written.
    if ARefTo then
      ErrorFound('";"');
    FB.SetAux(Result, 1);
    Next;
    Next;
    ParseDirectiveRun(Result, False);
  end;
  if ATail and not ARefTo and (CurKind = tkSemicolon) and
     IsCallConvStarter(FPos + 1) then
  begin
    Next; // ';'
    FB.SetAux(ParseDirectiveRun(Result, False), 1);
  end;
  // 2.5.2 / 6.6.1: a procedural type takes no hint but `library` -
  // `procedure deprecated`, `function: Integer platform`, `procedure of
  // object experimental` are `E1030 Invalid compiler directive:
  // 'DEPRECATED'` at the word (dcc64 37.0, 2026-11-29 and 2026-12-02); the
  // hint is left to the declaration's run.
  if (CurKind = tkIdentifier) and IsHintWord(FPos) then
    ErrorDirective('E1030', True);
  FB.SetLast(Result, FPos - 1);
end;

function TPasParser.ParseDirectiveRun(AOwner: Integer; AHints: Boolean):
  Integer;
var
  LDir: Integer;
begin
  Result := NIL_NODE;
  while IsDirectiveWord and (AHints or not IsHintWord(FPos)) do
  begin
    LDir := FB.AddNode(nkDirective, NIL_NODE, FPos);
    Next;
    FB.SetLast(LDir, FPos - 1);
    FB.Adopt(AOwner, LDir);
    if Result = NIL_NODE then
      Result := LDir;
  end;
end;

{ At a `;` that ends a record's, an object's or an interface's head: True
  when a body follows it - a field (`A: T` / `A, B: T`) or the `end` -
  which dcc reads as the type's, the `;` alone in error. }
function TPasParser.BodyAfterSemicolon: Boolean;
begin
  Result := (PeekKind(1) = tkEnd) or
    ((PeekKind(1) = tkIdentifier) and (PeekKind(2) in [tkColon, tkComma]));
end;

function TPasParser.ParseClassLike(AHeadKind: TPasTokenKind): Integer;
var
  LKind: TPasNodeKind;
  LIsHelper, LAbstract, LSealed: Boolean;
  LPair: Integer;
begin
  case AHeadKind of
    tkRecord: LKind := nkRecordType;
    tkInterface, tkDispinterface: LKind := nkInterfaceType;
    tkObject: LKind := nkObjectType;
  else
    LKind := nkClassType;
  end;
  Result := FB.AddNode(LKind, NIL_NODE, FPos);
  // Aux on an interface is a BIT SET (1 = dispinterface, 2 = forward), so it
  // starts at a real 0 rather than the arena's NIL_NODE default.
  if LKind = nkInterfaceType then
    FB.SetAux(Result, 0);
  if AHeadKind = tkDispinterface then
    FB.SetAux(Result, 1);
  Next; // head keyword
  // F4: `class abstract` / `class sealed` (context keywords, lexed as
  // identifiers), nfAbstract / nfSealed. dcc64 37.0 reads them after
  // `class` and `object` only, right after the head word and whatever
  // follows (`class` NEWLINE `abstract: Integer` is E2029 there, not a
  // field), a repeat allowed; after `record` or `interface` the word is a
  // member's name - `record abstract: Integer; end` compiles.
  LAbstract := False;
  LSealed := False;
  LPair := -1;
  if LKind in [nkClassType, nkObjectType] then
    while IsWord('abstract') or IsWord('sealed') do
    begin
      if IsWord('abstract') then
        LAbstract := True
      else
        LSealed := True;
      if LAbstract and LSealed and (LPair < 0) then
        LPair := FPos;   // the word completing the pair: dcc's E2383 there
      MarkContextKeyword;   // color 'abstract' / 'sealed'
      Next;
    end;
  // `helper for T` / `helper(TAncestor) for T`, of a class or a record: a
  // first field named Helper is followed by `:` or `,` (dcc64 37.0, audit
  // A1-09), and an `object` takes no helper.
  // A record helper names no ancestor: in `record helper (TObject) for`
  // `helper` is a field (`',' or ':' expected but '(' found`; dcc64 37.0,
  // 2026-12-15).
  LIsHelper := IsWord('helper') and (AHeadKind in [tkClass, tkRecord]) and
    ((PeekKind(1) = tkFor) or
    ((PeekKind(1) = tkLParen) and (AHeadKind = tkClass)));
  if LIsHelper and (LAbstract or LSealed) then
    Error('"helper" expected right after "class"')
  else
  begin
    if LAbstract and LSealed then
    begin
      // E2383 at the word that completes the pair (12.2.4, dcc64 37.0,
      // 2026-12-02, cov-g5 06).
      ErrorAt(LPair, 'ABSTRACT and SEALED cannot be used together');
      FDiags[FDiagCount - 1].Code := 'E2383';
    end;
    if LAbstract then
      FB.AddFlag(Result, nfAbstract);
    if LSealed then
      FB.AddFlag(Result, nfSealed);
  end;
  if LIsHelper then
  begin
    FB.SetKind(Result, nkHelperType);
    if AHeadKind = tkRecord then
      FB.SetAux(Result, 1);
    MarkContextKeyword;   // color 'helper'
    Next; // helper
  end;
  // Forward declaration: class; / interface; - not `class abstract;` or
  // `class sealed;`, a complete class with no members of its own as
  // `class(TBase);` is (11.1.1; System.Messaging's `TMessageBase = class
  // abstract;`, dcc64 37.0, local/probe-park/sa4-classes fwd W7).
  // A record or an object has no forward form: `record;` / `object;` is
  // `E2029 'END' expected but ';' found` (dcc64 37.0), the type ended there
  // - unless a body follows (BodyAfterSemicolon): dcc reads `record;` then
  // fields and `end` as the record, one row (dcc64 37.0, 2026-12-02).
  if (CurKind = tkSemicolon) and (LKind in [nkRecordType, nkObjectType]) and
     not LIsHelper then
  begin
    ErrorFound('"end"');
    if not BodyAfterSemicolon then
    begin
      FB.SetLast(Result, FPos - 1);
      Exit;
    end;
    Next; // the stray ';'
  end;
  if (CurKind = tkSemicolon) and not LIsHelper and
     not (LAbstract or LSealed) then
  begin
    // On nkInterfaceType Aux 1 already MEANS dispinterface, so the forward
    // mark is a separate bit there - written as 1 it made every forward
    // `IFoo = interface;` indistinguishable from a dispinterface.
    if LKind = nkInterfaceType then
      FB.SetAux(Result, FB.AuxOf(Result) or 2)
    else
      FB.SetAux(Result, 1);
    FB.SetLast(Result, FPos - 1);
    Exit;
  end;
  // 12.1.1 / 14.1.1: the heritage list names one type or more, each
  // followed by a `,` only when another one follows - `class()` and
  // `class(TObject,)` are `E2029 Identifier expected but ')' found`; an
  // interface and a helper name ONE ancestor - `interface(IA, IB)`,
  // `class helper(TH0, TH1) for T` are `E2029 ')' expected but ',' found`
  // (dcc64 37.0). Reported, the list read on. (An object's second entry
  // is E2205, the analysis'.)
  // A record has no heritage list: `record(TA)` is `'END' expected but '('
  // found` (9.1; dcc64 37.0, 2026-12-15), the list read on.
  if (CurKind = tkLParen) and (LKind = nkRecordType) and not LIsHelper then
    ErrorFound('"end"');
  if CurKind = tkLParen then
  begin
    Next;
    if CurKind = tkRParen then
      ErrorFound('identifier');
    while not (CurKind in [tkRParen, tkEndOfFile]) do
    begin
      FB.Adopt(Result, ParseTypeRef);
      if CurKind = tkComma then
      begin
        if ((LKind = nkInterfaceType) or LIsHelper) and
           (FB.ChildCount(Result) = 1) then
          ErrorFound('")"');
        Next;
        if CurKind = tkRParen then
          ErrorFound('identifier');
      end
      else
        Break;
    end;
    Expect(tkRParen, '")"');
  end;
  if LIsHelper then
  begin
    // NB: `for` here is the reserved word tkFor, not an identifier.
    if CurKind = tkFor then
      Next
    else
      Error('"for" expected');
    FB.Adopt(Result, ParseTypeRef);
  end;
  // Ancestor-only shorthand: TFoo = class(TBar); - a class's only (11.1.1).
  // A record, an object, an interface with an ancestor and a helper have no
  // such form: `record;`, `object(TO);`, `interface(IA);`, `record helper
  // for TR;` are `E2029 'END' expected but ';' found` (dcc64 37.0), the
  // type ended at the `;`, as dcc ends it.
  if CurKind = tkSemicolon then
  begin
    if (LKind <> nkClassType) or LIsHelper then
    begin
      ErrorFound('"end"');
      if BodyAfterSemicolon then
        Next // the stray ';', the body read on as dcc reads it
      else
      begin
        FB.SetLast(Result, FPos - 1);
        Exit;
      end;
    end
    else
    begin
      FB.SetLast(Result, FPos - 1);
      Exit;
    end;
  end;
  // Interface GUID (14.1.1): ONE constant expression of a string or TGUID
  // type, in the first bracket after the head and the ancestor - dcc64 37.0
  // compiles a literal, a named or qualified constant, a typed TGUID one, a
  // concatenation and a parenthesized expression there (x-f15 G01-G14); a
  // second expression is E2029. Whether `[X]` IS the GUID is dcc's call by
  // X's type: a string or GUID constant is, an attribute class is the first
  // member's attribute group (x-f15 R1). The parser cannot tell - a bracket
  // that starts with a string or a `(`, or a name, dotted or not, followed
  // by `]` or `+`, is an nkGuid; anything else is an attribute group. The
  // resolver decides a NAME under nkGuid the way dcc does, as an attribute's
  // (19.3.2, suffix first: IsAttributeTypeRef): `[Mark]` binds MarkAttribute,
  // `[Unit.SID]` the constant (local/probe-b56 G1, G2).
  if (AHeadKind in [tkInterface, tkDispinterface]) and
     (CurKind = tkLBracket) and
     ((PeekKind(1) in [tkStringLiteral, tkLParen, tkRBracket]) or
      GuidNameAhead) then
  begin
    var LGuid := FB.AddNode(nkGuid, NIL_NODE, FPos);
    FB.Adopt(Result, LGuid);
    Next;   // '['
    // F15: the expression is the clause's child - a literal's nkStrLit too.
    // `[]` holds none: `E2029 Expression expected but ']' found` (14.1.1;
    // dcc64 37.0, 2026-12-15).
    if CurKind = tkRBracket then
      ErrorFound('expression')
    else
      FB.Adopt(LGuid, ParseExpression);
    Expect(tkRBracket, '"]"');
    // The SPAN covers the whole clause, brackets included - SetLast was
    // simply never called, so the node ended at its own '['.
    FB.SetLast(LGuid, FPos - 1);
  end;
  ParseMemberList(Result);
  // A member list that stopped at a token it reported (the next type's
  // head, E2169 / E2070) has said why the `end` is missing.
  if (CurKind = tkEnd) or not AtReported then
    Expect(tkEnd, '"end"');
  // Semi-documented alignment clause: `record ... end align 16;`
  // (System.SysUtils.pas). The operand is a constant expression.
  if IsWord('align') then
  begin
    Next;
    FB.Adopt(Result, ParseExpression);
  end;
  ParseHintsOpt(Result);
  FB.SetLast(Result, FPos - 1);
end;

{ A syntax error at a token AFrom..ATo - the placement rows themselves
  excepted. }
function TPasParser.ErrorBetween(AFrom, ATo: Integer): Boolean;
var
  LIdx: Integer;
begin
  for LIdx := FDiagCount - 1 downto 0 do
    // the field-placement rows themselves are no syntax error: dcc reports
    // each misplaced list of one type (spec 11.1.2)
    if (FDiags[LIdx].VisIndex >= AFrom) and (FDiags[LIdx].VisIndex <= ATo) and
       (FDiags[LIdx].Code <> 'E2169') and
       (FDiags[LIdx].Code <> 'E2599') then
      Exit(True);
  Result := False;
end;

procedure TPasParser.ParseMemberList(AOwner: Integer);
var
  LVis, LNode, LSavedBody, LBodyTok: Integer;
  LStrict, LIsThreadvar, LAfterMember: Boolean;

  // Slice-based: this test runs for EVERY member of every class body, and the
  // old string-typed version paid a VisibleText copy per call.
  function VisLevel(ATokIdx: Integer): Integer;
  var
    LText: PChar;
    LLen: Integer;
  begin
    FSrc.VisibleSlice(ATokIdx, LText, LLen);
    if SliceEqualsWord(LText, LLen, 'private') then Result := 1
    else if SliceEqualsWord(LText, LLen, 'protected') then Result := 2
    else if SliceEqualsWord(LText, LLen, 'public') then Result := 3
    else if SliceEqualsWord(LText, LLen, 'published') then Result := 4
    else if SliceEqualsWord(LText, LLen, 'automated') then Result := 5
    else Result := 0;
  end;

begin
  Inc(FStructDepth);
  LSavedBody := FMemberBody;
  case FB.Kind(AOwner) of
    nkInterfaceType: FMemberBody := 3;
    nkHelperType: FMemberBody := 2;
  else
    FMemberBody := 1;
  end;
  // A method or a property read since the last section start: a field
  // list now is E2169 (11.1.2) - once, at its first name; a visibility
  // word or a `var` / `class var` starts a new field list.
  LAfterMember := False;
  LBodyTok := FPos;   // the body's first token: the head ends before it
  try
  while not (CurKind in [tkEnd, tkEndOfFile]) do
  begin
    // A `begin` is no member and starts none: the body was never closed,
    // and dcc says `'END' expected but 'BEGIN' found` there and reads the
    // block that follows as what it is - `type T = record X: Integer;` then
    // `begin end.` is that one error (9.1.1, dcc64 37.0, 2026-12-02, cov-g4
    // r02g). The caller's `end` expectation reports it. Not `begin:`, a
    // field written with the reserved word, which dcc reads on as a field
    // list (cov-g4 r02n).
    if (CurKind = tkBegin) and (PeekKind(1) <> tkColon) then
      Break;
    // A section word likewise: `implementation` (or `initialization`,
    // `finalization`) inside a body never closed is `E2029 'END' expected
    // but 'IMPLEMENTATION' found`, and dcc reads the section from there -
    // the routines below are not members of the type (11.1.1, dcc64 37.0,
    // 2026-12-11). Read as members they were some 250 rows.
    if CurKind in [tkImplementation, tkInitialization, tkFinalization] then
      Break;
    // Visibility sections (11.2.1), incl. strict and legacy automated.
    // A bare visibility word in member position IS a section marker: a
    // field genuinely named `private` must be written `&private`, and the
    // &-escaped token slice starts with '&', so the word compare misses it -
    // the disambiguation falls out of the lexer (B.3).
    // `strict public`, `strict published`, `strict automated`: one E2375 at
    // the second word, the section read as written (11.2.1; dcc64 37.0,
    // spec audit g4 RVis2).
    LStrict := IsWord('strict') and (FPos < FLast) and
      (VisLevel(FPos + 1) > 0);
    // `strict` before anything but a visibility word is E2375 at that
    // token: in member position the word is always the prefix, never a
    // field's name (`strict: Integer`, `strict end`, `strict A: Integer`;
    // 11.2.1, dcc64 37.0, 2026-12-02, cov-g5 81). Only `strict` is read.
    if IsWord('strict') and not LStrict and (FPos < FLast) then
    begin
      Next;
      ErrorAt(FPos, 'PRIVATE or PROTECTED expected');
      FDiags[FDiagCount - 1].Code := 'E2375';
      Continue;
    end;
    // `automated` is no section word in a record: `E2169 Field definition
    // not allowed after methods or properties` at it, a field's name
    // (`automated: Integer`) or not, where dcc stops (11.2.1; dcc64 37.0,
    // 2026-12-16). As a name it is read on as the field's.
    if not LStrict and (FB.Kind(AOwner) = nkRecordType) and
       (CurKind = tkIdentifier) and (VisLevel(FPos) = 5) then
    begin
      ErrorCode('E2169',
        'Field definition not allowed after methods or properties', NIL_NODE);
      if not (PeekKind(1) in [tkColon, tkComma]) then
      begin
        Next;
        Continue;
      end;
    end
    else if LStrict or ((CurKind = tkIdentifier) and (VisLevel(FPos) > 0)) then
    begin
      LVis := FB.AddNode(nkVisibility, NIL_NODE, FPos);
      if LStrict then
      begin
        FB.AddFlag(LVis, nfNegated); // reuse flag slot: strict marker
        Next;
        if VisLevel(FPos) > 2 then
          ErrorCode('E2375', 'PRIVATE or PROTECTED expected', LVis);
      end;
      FB.SetAux(LVis, VisLevel(FPos));
      Next;
      FB.SetLast(LVis, FPos - 1);
      FB.Adopt(AOwner, LVis);
      LAfterMember := False;
      Continue;
    end;

    // 14.1.1: an interface body holds methods and properties only - a
    // `class` member, a constructor or destructor, a `var`, `const`,
    // `resourcestring` or `type` section is `E2029 'END' expected but 'X'
    // found` at its word (dcc64 37.0). Reported once, the member read as
    // written. (A field is E2209, a visibility word E2210 - the analysis'.)
    if (FMemberBody = 3) and (CurKind in [tkClass, tkConstructor,
       tkDestructor, tkVar, tkConst, tkResourcestring, tkType]) then
      ErrorFound('"end"');
    case CurKind of
      tkSemicolon:
        StraySemicolon('"end"');
      tkLBracket:
        begin
          LNode := ParseAttrGroups;
          if LNode <> NIL_NODE then
            FB.Adopt(AOwner, LNode);
        end;
      tkClass:
        begin
          // class var/threadvar/method/property/operator (15.x)
          case PeekKind(1) of
            tkVar:
              begin
                Next;
                Next;
                FB.Adopt(AOwner, ParseVarSection(True));
                LAfterMember := False;
              end;
            tkThreadvar:
              begin
                // F9: the word stays outside the section's span, nfThreadvar
                // says it was `threadvar` and not `var`.
                Next;
                Next;
                LNode := ParseVarSection(True);
                FB.AddFlag(LNode, nfThreadvar);
                FB.Adopt(AOwner, LNode);
                LAfterMember := False;
              end;
            tkProcedure, tkFunction, tkConstructor, tkDestructor:
              begin
                Next;
                FB.Adopt(AOwner, ParseRoutine(True, False));
                LAfterMember := True;
              end;
            tkProperty:
              begin
                Next;
                FB.Adopt(AOwner, ParseProperty(True));
                LAfterMember := True;
              end;
          else
            if AtClassOperator then
            begin
              Next;
              FB.Adopt(AOwner, ParseRoutine(True, False));
              LAfterMember := True;
            end
            else
            begin
              // E2123 at the token after `class` (`class class procedure`,
              // `class A: Integer`, `class end`; 15.1, dcc64 37.0,
              // 2026-12-02, cov-g5 82).
              Next;
              ErrorAt(FPos, 'PROCEDURE, FUNCTION, PROPERTY, or VAR expected');
              FDiags[FDiagCount - 1].Code := 'E2123';
            end;
          end;
        end;
      tkProcedure, tkFunction, tkConstructor, tkDestructor:
        begin
          FB.Adopt(AOwner, ParseRoutine(False, False));
          LAfterMember := True;
        end;
      tkProperty:
        begin
          FB.Adopt(AOwner, ParseProperty(False));
          LAfterMember := True;
        end;
      tkType:
        FB.Adopt(AOwner, ParseTypeSection);
      tkConst, tkResourcestring:
        begin
          // A structured type declares no resource string: `E2029 'END'
          // expected but 'RESOURCESTRING' found` (3.2.3; dcc64 37.0,
          // 2026-12-15), the section read all the same.
          if (CurKind = tkResourcestring) and not AtReported then
            Error('"end" expected');
          FB.Adopt(AOwner, ParseConstSection);
        end;
      tkVar, tkThreadvar:
        begin
          // A section marker inside a class body. dcc64 37.0: a bare
          // `threadvar` is E2029 here (only `class threadvar` is a member);
          // the section is still read, and marked, so the tree keeps the word.
          LIsThreadvar := CurKind = tkThreadvar;
          if LIsThreadvar then
            Error('"end" expected')
          else if FMemberBody = 2 then
            // A helper takes no `var` section, a class helper's no more than
            // a record helper's (15.3.1; dcc64 37.0, spec audit g5 C04,
            // local/probe-park/sa4-classes fld F4); read all the same.
            Error('"end" expected, found "var"');
          Next;
          LNode := ParseVarSection(False, True);
          if LIsThreadvar then
            FB.AddFlag(LNode, nfThreadvar);
          FB.Adopt(AOwner, LNode);
          LAfterMember := False;
        end;
      tkCase:
        begin
          // A variant part is a record's alone: in an object or a class
          // `case` is `E2029 'END' expected but 'CASE' found` (9.1.3;
          // dcc64 37.0, 2026-12-15), the part read on.
          if FB.Kind(AOwner) in [nkObjectType, nkClassType] then
            ErrorFound('"end"');
          ParseVariantPart(AOwner);
        end;
      tkIdentifier:
        // field declaration(s) - unless `Ident =`, which no member can start
        // with: it is the NEXT type declaration, and this class body has no
        // `end` yet (`TG = class` typed above `TRecno = Integer;`).
        if PeekKind(1) = tkEqual then
        begin
          // dcc reads the name as what may follow there: after a method or
          // a property of a class, record or object a field list - `E2169
          // Field definition not allowed after methods or properties`; after
          // an interface method one more directive (E2070, said already by
          // ParseRoutineDirectives) - dcc64 37.0.
          if LAfterMember and (FMemberBody = 1) then
            ErrorCode('E2169',
              'Field definition not allowed after methods or properties',
              NIL_NODE)
          else if not AtReported then
            Error('"end" expected');
          Break;
        end
        else
        begin
          // A field list in a helper is E2599 (15.3.1); after a method or a
          // property in a class, record or object body E2169 (11.1.2) - one
          // report at the list's first name, the fields read as written.
          // Not once a syntax error stands in the type's HEAD (from its first
          // token to the body's first): dcc leaves the declaration at that
          // error (spec 5, "An error ends the construct"; `record helper
          // for array of Integer end` is the E2029 alone, dcc64 37.0, cov-g6
          // 58). An error in an earlier member does not count.
          if ((FMemberBody = 2) or (LAfterMember and (FMemberBody = 1))) and
             ErrorBetween(FB.FirstTokenOf(AOwner), LBodyTok) then
            // the field list is read, unreported
          // The method's missing ';' before the field: that E2029 alone.
          else if AtReported then
          else if FMemberBody = 2 then
            ErrorCode('E2599', 'Field definition not allowed in helper type',
              NIL_NODE)
          else if LAfterMember and (FMemberBody = 1) then
            ErrorCode('E2169',
              'Field definition not allowed after methods or properties',
              NIL_NODE);
          LAfterMember := False;
          ParseFieldList(AOwner, [tkEnd, tkCase]);
        end;
      // tkString used to be routed here TOO, and it is the one dispatch that
      // could not make progress: ParseFieldList's loop is
      // `while CurKind = tkIdentifier`, so nothing was consumed, the member
      // loop re-dispatched forever, and the fuel watchdog abandoned
      // EVERYTHING after the stray token (`TR = record string end;` lost the
      // rest of the file). It falls through to the default now: one error,
      // one token consumed, the parse continues.
    else
      ErrorFound('member declaration');
      Next;
    end;
  end;
  finally
    Dec(FStructDepth);
    FMemberBody := LSavedBody;
  end;
end;

procedure TPasParser.ParseFieldList(AOwner: Integer;
  const ATerminators: array of TPasTokenKind);
var
  LDecl: Integer;
begin
  // identList : Type [hints] ; ... - stops before terminators or non-fields.
  while CurKind = tkIdentifier do
  begin
    LDecl := FB.AddNode(nkVarDecl, NIL_NODE, FPos);
    FB.Adopt(LDecl, AddName);
    Next;
    ParseMoreNames(LDecl, False, 'field name expected');
    // A field with no `:` yet, the next member or the `end` right behind
    // it: declared as it is, nothing consumed (recovery, see AtDeclHead).
    if not Expect(tkColon, '":"') and
       (AtDeclHead([tkColon, tkComma]) or AtSectionBoundary or (CurKind = tkCase)) then
    begin
      FB.SetLast(LDecl, FPos - 1);
      FB.Adopt(AOwner, LDecl);
      if CurKind = tkIdentifier then
        Continue;
      Break;
    end;
    // A procedural field may take its directives after a `;`, the last
    // field of a list before the `end` or `)` too: `F: procedure; stdcall
    // end` (see ParseProcTypeExpr).
    FProcTail := True;
    FTypeSlot := tsDecl;
    try
      FB.Adopt(LDecl, ParseTypeExpr);
    finally
      FProcTail := False;
    end;
    ParseHintsOpt(LDecl);
    FB.SetLast(LDecl, FPos - 1);
    FB.Adopt(AOwner, LDecl);
    if CurKind = tkSemicolon then
      Next
    else if (CurKind = tkIdentifier) and not IsVisibilityWord and
            (PeekKind(1) <> tkEqual) then
    begin
      // The next field with this one's `;` missing: dcc's E1030 (it reads
      // the name as a hint, 9.1.1). Reported, and the field kept - the run
      // used to end here silently and the caller read the name as a member
      // of its own (audit G12b). `Ident =` is the next type declaration
      // after an unfinished record, not a field. (ExpectDeclEnd's rule,
      // `absolute` E2029 too.)
      if IsWord('absolute') then
        ErrorExpected('";"')
      else
        ErrorDirective('E1030', False);
      Continue;
    end
    else
      Break;
    if AtAny(ATerminators) then
      Break;
    // Non-field successor ends the field run (methods, visibility, ...).
    if (CurKind <> tkIdentifier) or (PeekKind(1) = tkEqual) then
      Break;   // `Ident =` is the next type declaration, not a field
    // A visibility word starts a new section, not a field (see the note in
    // ParseMemberList: escaped &private keeps its '&' and never matches).
    if IsVisibilityWord then
      Break;
  end;
end;

procedure TPasParser.ParseVariantPart(AOwner: Integer);
var
  LPart, LBranch, LBranches, LStart: Integer;
  LLabels: Boolean;
begin
  // 9.1.3: case [tag:] OrdinalType of const,...: ( fields [variant] ); ...
  LBranches := 0;
  LPart := FB.AddNode(nkVariantPart, NIL_NODE, FPos);
  Next; // case
  // `case` alone above `Reserve: array...` while typing: that field is not
  // the tag. An empty variant part, the field stays a field. The line break
  // alone does not tell them apart - `case` NEWLINE `Tag: Byte of` is valid
  // (dcc64 37.0) - what follows does (VariantTagAhead).
  if AtLineDeclHead and not VariantTagAhead then
  begin
    Error('variant tag expected');
    FB.SetLast(LPart, FPos - 1);
    FB.Adopt(AOwner, LPart);
    Exit;
  end;
  // An attribute group before the tag, `case [A] Tag: Integer of`, is the
  // part's first child (19.3.2, dcc64 37.0 local/probe-b56 V2).
  if CurKind = tkLBracket then
    FB.Adopt(LPart, ParseAttrGroups);
  if (CurKind = tkIdentifier) and (PeekKind(1) = tkColon) then
  begin
    FB.Adopt(LPart, FB.AddNode(nkIdent, NIL_NODE, FPos));
    Next;
    Next;
  end;
  // The tag type is an ORDINAL TYPE (9.1.3 grammar), not just a type NAME:
  // besides a named ref it may be an INLINE ANONYMOUS ENUM - `case Kind:
  // (skCircle, skRect) of`, the spec's own 9.1.3 example - or a subrange
  // (`case Tag: 0..9 of`). ParseTypeRef accepts only identifiers, so it
  // errored on the '(' and every following token shifted, turning the branch
  // LABELS into fields and `(Radius: Double)` into an enum type. ParseTypeExpr
  // covers all three forms and, unlike its tkSet/tkFile branches, never
  // consumes the `of` that terminates the tag type here.
  // The tag's type is an ordinal: `case string of` is `E2029 Identifier
  // expected but 'STRING' found` (9.1.3; dcc64 37.0, 2026-12-15).
  if CurKind = tkString then
    ErrorFound('identifier');
  FB.Adopt(LPart, ParseTypeExpr);
  // No `of` yet (`case T` / `case T:` while typing): an empty variant part;
  // the fields behind it stay fields instead of becoming variant branches.
  if not Expect(tkOf, '"of"') then
  begin
    FB.SetLast(LPart, FPos - 1);
    FB.Adopt(AOwner, LPart);
    Exit;
  end;
  // A variant part holds one variant at least: `case Integer of end` is
  // `E2029 Expression expected but 'END' found` (9.1.3; dcc64 37.0,
  // 2026-12-15).
  if CurKind = tkEnd then
    ErrorFound('expression');
  while not (CurKind in [tkEnd, tkRParen, tkEndOfFile]) do
  begin
    // `Reserve: array...` on its own line after `case Tag: Byte of` while
    // typing is the next FIELD, not a branch: a branch label is followed by
    // `: (`. The variant part ends here, without it.
    if AtLineDeclHead and (PeekKind(1) = tkColon) and
       (PeekKind(2) <> tkLParen) then
    begin
      if (LBranches = 0) or (FB.Kind(AOwner) = nkVariantBranch) then
      begin
        Error('variant branch expected');
        Break;
      end;
      // After a branch, `A: Integer;` on its own line is a field after the
      // variant part - a further branch for dcc, `A` its label - and the
      // record's `end` the E2029, by what the branch still wants: a type
      // after `A: Integer;`, a `)` after more fields, a `,` or `:` with no
      // `;` (9.1.3; dcc64 37.0, spec audit g4 RVar2, local/probe-park/
      // sa2-decl V1-V3). The label's own verdict - E2003 when nothing
      // declares `A`, `"(" expected` at the type when something does - is a
      // lookup, the semantic layer's (CheckRecordDecls; local/probe-park/
      // sa7-rvar V1, V9). The tree keeps the fields as fields, in that
      // branch - the same text is the author typing the next field below a
      // `case` (ResilienceSmoke) - and Aux marks the branch, at the `:`.
      LBranch := FB.AddNode(nkVariantBranch, NIL_NODE, FPos);
      FB.SetAux(LBranch, FPos + 1);
      while CurKind = tkIdentifier do
      begin
        LStart := FPos;
        ParseFieldList(LBranch, [tkEnd, tkCase]);
        if FPos = LStart then
          Break;
      end;
      // A `string` type (`A: string;`) gives dcc's reading no type to want
      // at the `end` - a `)` instead (local/probe-park/sa7-rvar X1, W3).
      if CurKind = tkEnd then
        if (FB.ChildCount(LBranch) > 1) or
           (VisKind(FB.AuxOf(LBranch) + 1) = tkString) then
          Error('")" expected, found "end"')
        else if VisKind(FPos - 1) = tkSemicolon then
          Error('type expected, found "end"')
        else
          Error('"," or ":" expected, found "end"');
      FB.SetLast(LBranch, FPos - 1);
      FB.Adopt(LPart, LBranch);
      Break;
    end;
    LBranch := FB.AddNode(nkVariantBranch, NIL_NODE, FPos);
    // labels
    LLabels := FVariantLabels;
    FVariantLabels := True;
    try
      repeat
        FB.Adopt(LBranch, ParseExpression);
        if CurKind = tkComma then
          Next
        else
          Break;
      until False;
    finally
      FVariantLabels := LLabels;
    end;
    // A field after the variant part, `0: (I: Integer);` NEWLINE `A:
    // Integer;` NEWLINE `end`, is read by dcc as a further branch: `A` a
    // label, no `(` after its `:`, and the record's `end` where the branch
    // still wants a type, a `)` or a `,`/`:` (dcc64 37.0, spec audit g4
    // RVar2, local/probe-park/sa2-decl V1-V6). Which labels are declared
    // decides the line's own errors - the first undeclared one's E2003, or
    // `"(" expected` at the type when there is none - so they are the
    // semantic layer's (CheckRecordDecls; local/probe-park/sa7-rvar). The
    // type and the fields after it stay in the tree, in the branch, and Aux
    // marks the branch, at the `:`.
    if (LBranches > 0) and (FB.Kind(AOwner) <> nkVariantBranch) and
       (CurKind = tkColon) and (PeekKind(1) <> tkLParen) then
    begin
      FB.SetAux(LBranch, FPos);
      Next; // :
      if not (CurKind in [tkEnd, tkSemicolon, tkEndOfFile]) then
        FB.Adopt(LBranch, ParseTypeExpr);
      if CurKind <> tkSemicolon then
        ErrorFound('"," or ":"')
      else
      begin
        Next;
        if CurKind = tkEnd then
          if VisKind(FB.AuxOf(LBranch) + 1) = tkString then
            Error('")" expected, found "end"')   // as above (W2)
          else
            Error('type expected, found "end"')
        else
        begin
          while not (CurKind in [tkEnd, tkEndOfFile]) do
            if CurKind = tkIdentifier then
              ParseFieldList(LBranch, [tkEnd, tkCase])
            else if CurKind = tkLBracket then
              FB.Adopt(LBranch, ParseAttrGroups)
            else
              Break;
          if CurKind = tkEnd then
            Error('")" expected, found "end"');
        end;
      end;
      FB.SetLast(LBranch, FPos - 1);
      FB.Adopt(LPart, LBranch);
      Break;
    end;
    // An unfinished branch (`0` typed, nothing after it yet): the fields
    // behind it are the record's, not this branch's - stop before them.
    if not Expect(tkColon, '":"') or not Expect(tkLParen, '"("') then
    begin
      FB.SetLast(LBranch, FPos - 1);
      FB.Adopt(LPart, LBranch);
      Break;
    end;
    // tkEnd too: an unclosed branch (`0: (` typed) must not eat the record's
    // `end` looking for its `)`.
    // An attribute group before a field, or before a nested `case`, is the
    // branch's child before it, as in a member list (19.3.2, dcc64 37.0
    // local/probe-b56 V: `0: ([A] I: Integer; [A] [B] J: Byte)`).
    while not (CurKind in [tkRParen, tkEnd, tkEndOfFile]) do
      if CurKind = tkCase then
        ParseVariantPart(LBranch)
      else if CurKind = tkIdentifier then
        ParseFieldList(LBranch, [tkRParen, tkCase])
      else if CurKind = tkLBracket then
        FB.Adopt(LBranch, ParseAttrGroups)
      else
      begin
        Error('field expected');
        Next;
      end;
    Expect(tkRParen, '")"');
    FB.SetLast(LBranch, FPos - 1);
    FB.Adopt(LPart, LBranch);
    Inc(LBranches);
    if CurKind = tkSemicolon then
      Next
    else
      Break;
  end;
  FB.SetLast(LPart, FPos - 1);
  FB.Adopt(AOwner, LPart);
end;

function TPasParser.ParseGenericParamsOpt: Integer;
var
  LParam, LCon: Integer;
begin
  // 16.1/16.4: <T; TKey, TValue: constraints>
  if CurKind <> tkLess then
    Exit(NIL_NODE);
  Result := FB.AddNode(nkGenericParams, NIL_NODE, FPos);
  Next;
  // A parameter list for the line heuristic too: `TdxIndexBasedObject<`
  // NEWLINE `TInfo: TdxCloneable;` NEWLINE `TOptions: record> =` is how a
  // third-party library wraps its constraints, and `TInfo:` on its own line is
  // then a parameter, not the next declaration - 736 false diagnostics in one
  // project before this guard, every user of the two classes.
  Inc(FParamDepth);
  try
  while not AtGenericClose and (CurKind <> tkEndOfFile) do
  begin
    LParam := FB.AddNode(nkGenericParam, NIL_NODE, FPos);
    // A "parameter" here is a TypeRef, not a bare ident: implementation
    // headers of closed generics use type arguments - e.g. the method
    // resolution `function IEnumerator<string>.GetCurrent = ...`
    // (System.IOUtils.pas) - and TypeRef also covers plain T. An attribute
    // group may stand before each name (`TGen<[A] T; K, [B] V: class>`,
    // 19.3.2, dcc64 37.0 local/probe-b56 GP): a child of the parameter
    // group between its names, as a routine parameter's is.
    if CurKind = tkLBracket then
      FB.Adopt(LParam, ParseAttrGroups);
    FB.Adopt(LParam, ParseTypeRef);
    while CurKind = tkComma do
    begin
      Next;
      if CurKind = tkLBracket then
        FB.Adopt(LParam, ParseAttrGroups);
      FB.Adopt(LParam, ParseTypeRef);
    end;
    if CurKind = tkColon then
    begin
      if FGenColon < 0 then
        FGenColon := FPos;
      Next;
      repeat
        LCon := FB.AddNode(nkConstraint, NIL_NODE, FPos);
        case CurKind of
          tkClass, tkRecord, tkConstructor:
            Next;
          // `unmanaged` (Delphi 13; dcc 36.0 does not know it): a word of its
          // own in this slot, never a type name - with a type of that name
          // in scope, `<T: unmanaged>` is still the constraint (16.4.1,
          // dcc64 37.0, local/probe-park/unmanaged U3_2). Childless like the
          // reserved words; its head token is the one identifier among them.
          tkIdentifier:
            if IsWord('unmanaged') and
               (PeekKind(1) in [tkComma, tkSemicolon, tkGreater,
                tkGreaterEqual]) then
            begin
              MarkContextKeyword;
              Next;
            end
            else
              FB.Adopt(LCon, ParseTypeRef);
          tkString:
            begin
              // `string` is a reserved word, no type name: `<T: string>` is
              // `E2029 Identifier expected but 'STRING' found` (16.4.1;
              // dcc64 37.0, spec audit g5 G02). Read as the type it names.
              Error('identifier expected, found "string"');
              FB.Adopt(LCon, ParseTypeExpr);
            end;
        else
          FB.Adopt(LCon, ParseTypeRef);
        end;
        FB.SetLast(LCon, FPos - 1);
        FB.Adopt(LParam, LCon);
        if CurKind = tkComma then
          Next
        else
          Break;
      until False;
    end;
    FB.SetLast(LParam, FPos - 1);
    FB.Adopt(Result, LParam);
    if CurKind = tkSemicolon then
      Next
    else
      Break;
  end;
  finally
    Dec(FParamDepth);
  end;
  CloseGeneric('">"');
  FB.SetLast(Result, FPos - 1);
end;

function TPasParser.ParseParamList(AClose: TPasTokenKind): Integer;
var
  LParam, LAttrs: Integer;
  LKind: TPasTokenKind;
  LByMode: Boolean;
begin
  // 6.2: [attrs] [var|const|out] names [: [array of] T] [= default]
  Result := FB.AddNode(nkParams, NIL_NODE, FPos);
  Next; // ( or [
  Inc(FParamDepth);
  try
  while True do
  begin
    LKind := CurKind;
    if (LKind = AClose) or (LKind = tkEndOfFile) then
      Break;
    // `TRecno = Integer;` on the next line is not a parameter: the list has
    // no `)` yet (`TP = procedure(` while typing). Tested at the START of a
    // parameter, where a default value cannot stand - the depth guard in
    // AtLineDeclHead is bypassed for exactly this test.
    if (LKind = tkIdentifier) and (PeekKind(1) = tkEqual) and
       TokenStartsLine(FPos) and not IsVisibilityWord then
    begin
      Error('")" expected');
      Break;
    end;
    LParam := FB.AddNode(nkParam, NIL_NODE, FPos);
    LAttrs := ParseAttrGroups;
    if LAttrs <> NIL_NODE then
      FB.Adopt(LParam, LAttrs);
    LKind := CurKind;
    LByMode := LKind in [tkVar, tkConst];
    if LKind in [tkVar, tkConst] then
    begin
      // F18: the mode is a flag on the parameter - the word itself stands at
      // its left edge, or right after a leading attribute group.
      if LKind = tkVar then
        FB.AddFlag(LParam, nfVar)
      else
        FB.AddFlag(LParam, nfConst);
      Next;
      LAttrs := ParseAttrGroups; // const [Ref] X (6.2.3)
      if LAttrs <> NIL_NODE then
        FB.Adopt(LParam, LAttrs);
    end
    else if IsWord('out') and
            (PeekKind(1) in [tkIdentifier, tkLBracket, tkConst, tkVar]) then
    begin
      // `out` is a DIRECTIVE word, not a reserved one, so it is also a legal
      // parameter NAME: dcc accepts `procedure P(out: Integer)` and treats the
      // word as the name. The lookahead is what tells the two apart - a
      // modifier is followed by the name (or by an attribute group, as
      // `const [Ref] X` is), a name by ':' or ',' or ')'.
      //
      // Marked rather than just consumed, because a highlighter cannot colour
      // a directive word from the token alone - see nfOut.
      FB.AddFlag(LParam, nfOut);
      LByMode := True;
      Next;
      // `out const X`: a parameter takes one mode - `E2067 Missing parameter
      // type` (6.2.3; dcc64 37.0, 2026-12-15); the second word is passed
      // over, the parameter read on as an `out` one.
      if CurKind in [tkConst, tkVar] then
      begin
        ErrorCode('E2067', 'Missing parameter type', NIL_NODE);
        Next;
      end;
      LAttrs := ParseAttrGroups; // out [Ref] X, as `const [Ref] X` (dcc-probed)
      if LAttrs <> NIL_NODE then
        FB.Adopt(LParam, LAttrs);
    end;
    if CurKind = tkIdentifier then
    begin
      FB.Adopt(LParam, AddName);
      Next;
      // Attributes may precede EACH name in the list:
      // const [REF] CLSID, [REF] IID: TGUID  (Datasnap.DSIntf.pas)
      ParseMoreNames(LParam, True, 'parameter name expected');
      // A value parameter needs a type (6.2.7): its names ended by `;` or
      // the closing bracket, or by another name (FPC's `constref X: T`, `A
      // B: T`), are dcc's `E2067 Missing parameter type`, once; another
      // name is read on as the list's next (dcc then declares X, B; dcc64
      // 37.0, spec audit g6 M1, local/probe-park/sa2-decl M2-M8).
      if not LByMode and
         ((CurKind in [tkSemicolon, AClose]) or ((CurKind = tkIdentifier) and
          (PeekKind(1) in [tkColon, tkComma, tkSemicolon, AClose]))) then
      begin
        ErrorCode('E2067', 'Missing parameter type', LParam);
        if CurKind = tkIdentifier then
        begin
          FB.Adopt(LParam, AddName);
          Next;
          ParseMoreNames(LParam, True, 'parameter name expected');
        end;
      end;
    end
    else
      Error('parameter name expected');
    if CurKind = tkColon then
    begin
      Next;
      // A parameter's type is a name, `array of` or `string` for dcc:
      // `packed` there is E2029 (probed, x-f3 P20).
      if CurKind = tkPacked then
        Error('identifier expected, found "packed"');
      FTypeSlot := tsParam;
      FB.Adopt(LParam, ParseTypeExpr);
      if CurKind = tkEqual then
      begin
        Next;
        FB.Adopt(LParam, ParseExpression);
      end;
    end
    else if LByMode and (CurKind = tkEqual) then
    begin
      // An untyped parameter with a default (`const A = nil`, `var A = 0`)
      // reads on: dcc parses it and rejects it as E2268, a sema check
      // (CheckParamDefaults, 6.2.5). The value is read and left an ORPHAN -
      // never adopted: every child after the names is the type, and an
      // untyped parameter has none, so adopting it would turn the value into
      // the type for each consumer of nkParam. Its tokens stay inside the
      // parameter's span, which is how the check finds the `=`.
      Next;
      ParseExpression;
    end;
    FB.SetLast(LParam, FPos - 1);
    FB.Adopt(Result, LParam);
    if CurKind <> tkSemicolon then
      Break;
    Next;
    // 6.2: a `;` is followed by a parameter - `P(A: Integer;)` is `E2029
    // Identifier expected but ')' found` at the bracket (dcc64 37.0).
    if CurKind = AClose then
      ErrorFound('identifier');
  end;
  Expect(AClose, 'closing bracket');
  finally
    Dec(FParamDepth);
  end;
  FB.SetLast(Result, FPos - 1);
end;

{ True when the directive-looking word at FPos is really the NAME of the next
  declaration rather than a directive of the one just parsed.

  Directives are context-sensitive identifiers: a real directive is followed by
  ';', by another directive, or by its own argument - NEVER by '=' or ':'. So
  `Unsafe = class` is a type declaration and `Index: Integer` is a field, even
  though both words are in ROUTINE_DIRECTIVE_WORDS.

  Not hypothetical, and the damage is out of all proportion to the shape:
  A component suite's core unit declares `Unsafe = class` right after a method, the
  name was swallowed as that method's directive, and the type declaration -
  plus everything the interface declared AFTER it - was lost. 156 `Unsafe` and
  127 `EdxException` false E2003 across one component library, from one word.

  A procedural type's directives after a `;` avoid the trap by a different
  route: only a calling convention starts that run (ParseProcTypeExpr). }
function TPasParser.DirectiveNameStartsDecl: Boolean;
begin
  Result := (CurKind = tkIdentifier) and (FPos < FLast) and
    (VisKind(FPos + 1) in [tkEqual, tkColon]);
end;

function TPasParser.IsDirectiveWord: Boolean;
begin
  Result := IsDirectiveWord(FPos);
end;

function TPasParser.IsDirectiveWord(AVisIndex: Integer): Boolean;
var
  LText: PChar;
  LLen, LIdx: Integer;
  LKind: TPasTokenKind;
begin
  if AVisIndex > FLast then
    AVisIndex := FLast;
  LKind := FSrc.Files[FSrc.Visible[AVisIndex].FileId]
    .Tokens[FSrc.Visible[AVisIndex].TokenIndex].Kind;
  if LKind = tkInline then
    Exit(True);
  if LKind = tkLibrary then
    Exit(True);
  if LKind <> tkIdentifier then
    Exit(False);
  // One slice fetch, then a length-gated compare per word - the old loop
  // re-materialized CurText for every one of the 30 array elements.
  FSrc.VisibleSlice(AVisIndex, LText, LLen);
  for LIdx := Low(PasTree.Types.ROUTINE_DIRECTIVE_WORDS) to
              High(PasTree.Types.ROUTINE_DIRECTIVE_WORDS) do
    if SliceEqualsWord(LText, LLen, PasTree.Types.ROUTINE_DIRECTIVE_WORDS[LIdx])
    then
      Exit(True);
  Result := False;
end;

{ 5.6.4: a label read on after a missing comma (`label L1 L2;`, the E2029
  at L2) is declared, but one repeating a label of the list before it
  (`label L1 L1;`) is no second declaration - no E2004 (dcc64 37.0,
  2026-12-11), so it gets no node. AFrom: the `label` word. }
function TPasParser.LabelRepeatAfterGap(AFrom: Integer): Boolean;
var
  LIdx: Integer;
  LText: string;
begin
  Result := False;
  if (FPos <= AFrom + 1) or (VisKind(FPos - 1) = tkComma) then
    Exit;
  LText := CurText;
  for LIdx := AFrom + 1 to FPos - 1 do
    if (VisKind(LIdx) = tkIdentifier) and
       FSrc.VisibleTextEquals(LIdx, LText) then
      Exit(True);
end;

// A hint directive (2.5.2): deprecated, platform, experimental - identifiers
// - or the reserved word library.
function TPasParser.IsHintWord(AVisIndex: Integer): Boolean;
var
  LText: PChar;
  LLen: Integer;
begin
  if AVisIndex > FLast then
    AVisIndex := FLast;
  case VisKind(AVisIndex) of
    tkLibrary:
      Exit(True);
    tkIdentifier:
      begin
        FSrc.VisibleSlice(AVisIndex, LText, LLen);
        Result := SliceEqualsWord(LText, LLen, 'deprecated') or
          SliceEqualsWord(LText, LLen, 'platform') or
          SliceEqualsWord(LText, LLen, 'experimental');
      end;
  else
    Result := False;
  end;
end;

function TPasParser.IsWordAt(AVisIndex: Integer; const AWord: string): Boolean;
begin
  Result := (VisKind(AVisIndex) = tkIdentifier) and
    FSrc.VisibleTextEquals(AVisIndex, AWord);
end;

{ The group of a method directive in dcc's order (11.1.3): 1 `reintroduce`,
  2 `overload`, 3 a binding word (virtual, dynamic, override, message), 4
  any other (static, final, abstract, inline, a calling convention, a hint,
  ...). }
function TPasParser.MemberDirectiveRank(AVisIndex: Integer): Integer;
var
  LText: PChar;
  LLen: Integer;
begin
  Result := 4;
  if VisKind(AVisIndex) <> tkIdentifier then
    Exit;
  FSrc.VisibleSlice(AVisIndex, LText, LLen);
  if SliceEqualsWord(LText, LLen, 'reintroduce') then
    Result := 1
  else if SliceEqualsWord(LText, LLen, 'overload') then
    Result := 2
  else if SliceEqualsWord(LText, LLen, 'virtual') or
     SliceEqualsWord(LText, LLen, 'dynamic') or
     SliceEqualsWord(LText, LLen, 'override') or
     SliceEqualsWord(LText, LLen, 'message') then
    Result := 3;
end;

function TPasParser.AtClassOperator: Boolean;
begin
  Result := (PeekKind(1) = tkIdentifier) and
    FSrc.VisibleTextEquals(FPos + 1, 'operator');
end;

// What starts a procedural type's directive run after a `;` (dcc64 37.0,
// see ParseProcTypeExpr): a calling convention, far or near - never varargs,
// overload, export or assembler, which may only follow one.
function TPasParser.IsCallConvStarter(AVisIndex: Integer): Boolean;
const
  STARTERS: array[0..7] of string = ('register', 'pascal', 'cdecl',
    'stdcall', 'safecall', 'winapi', 'far', 'near');
var
  LText: PChar;
  LLen, LIdx: Integer;
begin
  if (AVisIndex > FLast) or
     (VisKind(AVisIndex) <> tkIdentifier) then
    Exit(False);
  FSrc.VisibleSlice(AVisIndex, LText, LLen);
  // Indexed: `for ... in` copies each word into a string local.
  for LIdx := Low(STARTERS) to High(STARTERS) do
    if SliceEqualsWord(LText, LLen, STARTERS[LIdx]) then
      Exit(True);
  Result := False;
end;

function TPasParser.AtDeclHead: Boolean;
begin
  Result := AtDeclHead([tkEqual, tkColon, tkLess, tkComma]);
end;

function TPasParser.AtDeclHead(const AFollow: array of TPasTokenKind): Boolean;
var
  LKind: TPasTokenKind;
begin
  if (CurKind <> tkIdentifier) or IsVisibilityWord then
    Exit(False);
  for LKind in AFollow do
    if PeekKind(1) = LKind then
      Exit(True);
  Result := False;
end;

{ A BASM reserved word (6.10): a register, an operand size, an expression
  operator or a data directive. In an operand it always wins over a Pascal
  name of the same spelling - `var EBX: Integer` beside `MOV EAX,EBX` reads
  the register, `type DWORD = ...` beside `DWORD PTR [EDX]` is the size
  (dcc32 / dcc64 37.0, 2026-11-14). The 64-bit registers are reserved only
  for dcc64 - dcc32 binds a Pascal `RAX` or `R8` - and are taken here for
  both: the parser does not know the target, and a Pascal name spelled like
  a register in Win32 asm is the rarer loss. }
function IsBasmReserved(const AWord: string): Boolean;
const
  WORDS: array[0..71] of string = (
    'AH', 'AL', 'AX', 'BH', 'BL', 'BP', 'BX', 'CH', 'CL', 'CX', 'DH', 'DI',
    'DL', 'DX', 'SI', 'SP', 'EAX', 'EBX', 'ECX', 'EDX', 'ESI', 'EDI', 'EBP',
    'ESP', 'CS', 'DS', 'ES', 'FS', 'GS', 'SS', 'ST', 'RAX', 'RBX', 'RCX',
    'RDX', 'RSI', 'RDI', 'RBP', 'RSP', 'RIP', 'SIL', 'DIL', 'SPL', 'BPL',
    'BYTE', 'WORD', 'DWORD', 'QWORD', 'TBYTE', 'FWORD', 'DQWORD', 'OWORD',
    'PTR', 'OFFSET', 'TYPE', 'HIGH', 'LOW', 'SMALL', 'LARGE', 'VMTOFFSET',
    'DMTINDEX', 'AND', 'OR', 'XOR', 'NOT', 'MOD', 'SHL', 'SHR', 'DB', 'DW',
    'DD', 'DQ');
var
  LUp: string;
  LNum: Integer;

  // AUp is APrefix and then a decimal number up to AMax, in LNum.
  function Numbered(const AUp, APrefix: string; AMax: Integer): Boolean;
  var
    LIdx: Integer;
  begin
    Result := False;
    if (Length(AUp) <= Length(APrefix)) or
       (Length(AUp) > Length(APrefix) + 2) or
       not AUp.StartsWith(APrefix) then
      Exit;
    LNum := 0;
    for LIdx := Length(APrefix) + 1 to Length(AUp) do
    begin
      if not CharInSet(AUp[LIdx], ['0'..'9']) then
        Exit;
      LNum := LNum * 10 + Ord(AUp[LIdx]) - Ord('0');
    end;
    Result := LNum <= AMax;
  end;

begin
  LUp := UpperCase(AWord);
  for var LWord in WORDS do
    if LWord = LUp then
      Exit(True);
  if Numbered(LUp, 'XMM', 31) or Numbered(LUp, 'YMM', 31) or
     Numbered(LUp, 'ZMM', 31) or Numbered(LUp, 'MM', 7) or
     Numbered(LUp, 'K', 7) or Numbered(LUp, 'DR', 7) then
    Exit(True);
  if Numbered(LUp, 'CR', 8) and (LNum in [0..4, 8]) then
    Exit(True);
  // R8 .. R15, and their D / W / B halves.
  if CharInSet(LUp[Length(LUp)], ['D', 'W', 'B']) then
    LUp := Copy(LUp, 1, Length(LUp) - 1);
  Result := Numbered(LUp, 'R', 15) and (LNum >= 8);
end;

{ A BASM instruction prefix: the word after it is still the mnemonic. }
function IsBasmPrefix(const AWord: string): Boolean;
begin
  Result := SameText(AWord, 'LOCK') or SameText(AWord, 'REP') or
    SameText(AWord, 'REPE') or SameText(AWord, 'REPNE') or
    SameText(AWord, 'REPZ') or SameText(AWord, 'REPNZ');
end;

function TPasParser.LineBreakBefore(AVisIndex: Integer): Boolean;
var
  LA, LB: TPasVisibleToken;
  LSrc: string;
  LFrom, LTo: Integer;
begin
  if (AVisIndex <= 0) or (AVisIndex > FLast) then
    Exit(True);
  LA := FSrc.Visible[AVisIndex - 1];
  LB := FSrc.Visible[AVisIndex];
  if LA.FileId <> LB.FileId then
    Exit(True);
  LSrc := FSrc.Files[LB.FileId].Source;
  LFrom := FSrc.Files[LA.FileId].Tokens[LA.TokenIndex].EndPos;
  LTo := FSrc.Files[LB.FileId].Tokens[LB.TokenIndex].Start;
  for var LIdx := LFrom to LTo - 1 do
    if CharInSet(LSrc[LIdx + 1], [#10, #13]) then
      Exit(True);
  Result := False;
end;

{ 6.10. A BASM body stays opaque - no instruction is parsed - but the
  Pascal names its operands spell are in the tree, each an nkIdent child of
  the nkAsmStmt or, dotted, an nkMember chain (`TFoo.FBar`, `U.TFoo.M`), so
  the analysis binds them like any other reference: what dcc binds there is
  a use (`CALL InternalHandler` in a method calls Self's method; dcc32 /
  dcc64 37.0, 2026-11-14). Which words those are, by dcc's rules:
  - the first word of an instruction - after a line break or a `;` - is the
    mnemonic, never a name (`NOP` beside a variable NOP), and the one after
    a prefix (`LOCK`, `REP`...) too; a word there followed by `:` is a label
    (`L1:` - a Pascal `label`, a name);
  - in an operand, a reserved word (IsBasmReserved) and a Pascal reserved
    word are not names; neither is a word starting with `@` (a local label,
    `@Result`), `$` or a digit (a number);
  - a word right after a lone `.` continues the name before it
    (`TFoo.FBar`), and so does one after a bracket group or a cast that
    follows it (`TBlock[ECX].FNext`, `TBlock([EBX]).FNext` - FNext is
    TBlock's field); after `[EAX].` or `+`
    it is a name of its own (`[EAX].TFoo.FBar` - TFoo looked up in scope).
    A reserved word after the dot ends the name (`Digits.Byte`, an operand
    size); an `@` word drops it (`System.@LStrClr`, a compiler routine). }
procedure TPasParser.ParseAsmBody(AAsm: Integer);
var
  LAtStart, LDot, LHolding: Boolean;
  LWords, LHeld: TArray<Integer>;   // visible indexes of a name's words
  LOut: TArray<Integer>;            // the names, in the order emitted
  LDepth, LCount, LI, LAt, LN: Integer;
  LText: string;

  // A name: its first word, then each later word as the member of the
  // name before it - the dot (or `].`) is the token before that word.
  procedure Emit(const AWords: TArray<Integer>);
  var
    LNode, LMember: Integer;
  begin
    if AWords = nil then
      Exit;
    LNode := FB.AddNode(nkIdent, NIL_NODE, AWords[0]);
    for var LIdx := 1 to High(AWords) do
    begin
      LMember := FB.AddNode(nkMember, NIL_NODE, AWords[LIdx] - 1);
      FB.Adopt(LMember, LNode);
      FB.Adopt(LMember, FB.AddNode(nkIdent, NIL_NODE, AWords[LIdx]));
      FB.SetLast(LMember, AWords[LIdx]);
      LNode := LMember;
    end;
    if LCount = Length(LOut) then
      SetLength(LOut, LCount * 2 + 8);
    LOut[LCount] := LNode;
    Inc(LCount);
  end;

  procedure FlushChain;
  begin
    Emit(LWords);
    LWords := nil;
    LDot := False;
  end;

  procedure DropHeld;
  begin
    Emit(LHeld);
    LHeld := nil;
    LHolding := False;
  end;

  function IsName(const AWord: string): Boolean;
  begin
    Result := PasIsIdentStart(AWord[1]) and not IsBasmReserved(AWord) and
      (KeywordKind(PChar(AWord), Length(AWord)) = tkIdentifier);
  end;

begin
  Next;   // past `asm`
  LAtStart := True;
  LDot := False;
  LHolding := False;
  LWords := nil;
  LHeld := nil;
  LDepth := 0;
  LCount := 0;
  while not (CurKind in [tkEnd, tkEndOfFile]) do
  begin
    if LineBreakBefore(FPos) then
    begin
      FlushChain;
      DropHeld;
      LAtStart := True;
    end;
    if CurKind <> tkAsmChunk then
    begin
      FlushChain;
      DropHeld;
    end
    else
    begin
      LText := CurText;
      if (LText <> '') and (CharInSet(LText[1], ['@', '$']) or
         PasIsIdentChar(LText[1])) then
      begin
        if LDot then
        begin
          LDot := False;
          if LText[1] = '@' then
            LWords := nil
          else if IsName(LText) then
            LWords := LWords + [FPos]
          else
            FlushChain;
        end
        else
        begin
          FlushChain;
          if LAtStart then
          begin
            if (PeekKind(1) = tkAsmChunk) and
               FSrc.VisibleText(FPos + 1).StartsWith(':') and
               not LineBreakBefore(FPos + 1) then
            begin
              // A label: `L1:` - a Pascal one is a name; `@@L1:` is not.
              if IsName(LText) then
                Emit([FPos]);
            end
            else if not IsBasmPrefix(LText) then
              LAtStart := False;
          end
          else if IsName(LText) then
            LWords := [FPos];
        end;
      end
      else
      begin
        if (LWords <> nil) and (LText = '.') and not LDot then
          LDot := True
        else if (LWords <> nil) and not LHolding and
          (LText.StartsWith('[') or LText.StartsWith('(')) then
        begin
          // `TBlock[ECX].FNext`: the name waits for the group to close.
          LHeld := LWords;
          LWords := nil;
          LDot := False;
          LHolding := True;
          LDepth := 0;
        end
        else
          FlushChain;
        if LHolding then
        begin
          for var LCh in LText do
            if CharInSet(LCh, ['[', '(']) then
              Inc(LDepth)
            else if CharInSet(LCh, [']', ')']) then
              Dec(LDepth);
          if LDepth <= 0 then
            if LText.EndsWith('].') or LText.EndsWith(').') then
            begin
              LWords := LHeld;
              LHeld := nil;
              LHolding := False;
              LDot := True;
            end
            else
              DropHeld;
        end;
        if Pos(';', LText) > 0 then
        begin
          FlushChain;
          DropHeld;
          LAtStart := True;
        end;
      end;
    end;
    Next;
  end;
  FlushChain;
  DropHeld;
  // A held name is emitted after the names inside its group (`Ov.Add(Source
  // := 1)` gives Source first): the children go in by their first token, as
  // every node's do. Nearly sorted - an insertion sort is linear here.
  for LI := 1 to LCount - 1 do
  begin
    LN := LOut[LI];
    LAt := LI;
    while (LAt > 0) and
          (FB.FirstTokenOf(LOut[LAt - 1]) > FB.FirstTokenOf(LN)) do
    begin
      LOut[LAt] := LOut[LAt - 1];
      Dec(LAt);
    end;
    LOut[LAt] := LN;
  end;
  for LI := 0 to LCount - 1 do
    FB.Adopt(AAsm, LOut[LI]);
end;

function TPasParser.TokenStartsLine(AVisIndex: Integer): Boolean;
var
  LVis: TPasVisibleToken;
  LSrc: PChar;
  LPos: Integer;
begin
  if (AVisIndex < 0) or (AVisIndex > FLast) then
    Exit(False);
  LVis := FSrc.Visible[AVisIndex];
  // Pointer(): a string local would take a reference to the file's text -
  // an include's is shared by every worker - once per declaration head.
  LSrc := PChar(Pointer(FSrc.Files[LVis.FileId].Source));
  LPos := FSrc.Files[LVis.FileId].Tokens[LVis.TokenIndex].Start;   // 0-based
  while LPos > 0 do
  begin
    case LSrc[LPos - 1] of   // the character BEFORE offset LPos
      ' ', #9: Dec(LPos);
      #10, #13: Exit(True);
    else
      Exit(False);
    end;
  end;
  Result := True;
end;

function TPasParser.AtLineDeclHead: Boolean;
begin
  Result := (FParamDepth = 0) and (FBlockDepth = 0) and (CurKind = tkIdentifier) and
    ((PeekKind(1) = tkColon) or ((PeekKind(1) = tkEqual) and not FInitFollows)) and
    not IsVisibilityWord and TokenStartsLine(FPos);
end;

function TPasParser.VariantTagAhead: Boolean;
var
  LIdx, LDepth: Integer;
  LOf: Boolean;
begin
  // A variant part has at least one branch, `Label: (`, so a valid one puts
  // a `:` at depth 0 after the tag type's `of` before anything that ends a
  // field (9.1.3, probed). The tag type may be any type - `set of Byte of`
  // compiles - so an `of` alone cannot tell: `Reserve: array[0..3] of Byte;`
  // reaches its `;` first, `F: function: Integer;` has its `:` before any
  // `of`. Pure lookahead from past `Ident :`.
  Result := False;
  if PeekKind(1) <> tkColon then
    Exit;
  LIdx := FPos + 2;
  LDepth := 0;
  LOf := False;
  while LIdx <= FLast do
  begin
    case VisKind(LIdx) of
      tkLParen, tkLBracket:
        Inc(LDepth);
      tkRParen, tkRBracket:
        begin
          if LDepth = 0 then
            Exit;
          Dec(LDepth);
        end;
      tkOf:
        if LDepth = 0 then
          LOf := True;
      tkColon:
        if LDepth = 0 then
          Exit(LOf);
      tkSemicolon:
        if LDepth = 0 then
          Exit;
      tkEnd, tkEndOfFile:
        Exit;
    end;
    Inc(LIdx);
  end;
end;

function TPasParser.AtSectionBoundary: Boolean;
begin
  Result := (CurKind in [tkType, tkConst, tkResourcestring, tkVar, tkThreadvar,
    tkLabel, tkExports, tkProcedure, tkFunction, tkConstructor, tkDestructor,
    tkClass, tkProperty, tkImplementation, tkInitialization, tkFinalization,
    tkBegin, tkEnd, tkUses, tkLBracket, tkEndOfFile]) or IsVisibilityWord;
end;

procedure TPasParser.SkipToDeclHead;
begin
  while not (AtDeclHead or AtSectionBoundary) do
    Next;
end;

function TPasParser.IsVisibilityWord: Boolean;
var
  LText: PChar;
  LLen, LIdx: Integer;
begin
  // Nested const/type/var sections inside a class body end where the next
  // visibility section starts (11.2.1). &-escaped names don't match (B.3):
  // the slice keeps the '&', so the compare misses exactly as SameText did.
  // Only inside a struct body: the words are directives, and a unit's or a
  // routine's `Public: Integer` or `Strict = Boolean` is a declaration (dcc64
  // 37.0, audit A1-08).
  if (CurKind <> tkIdentifier) or (FStructDepth = 0) then
    Exit(False);
  FSrc.VisibleSlice(FPos, LText, LLen);
  for LIdx := Low(PasTree.Types.VISIBILITY_WORDS) to
              High(PasTree.Types.VISIBILITY_WORDS) do
    if SliceEqualsWord(LText, LLen, PasTree.Types.VISIBILITY_WORDS[LIdx]) then
      Exit(True);
  Result := False;
end;

function TPasParser.AttrsAnnotateDecl: Boolean;
var
  LSave, LDepth: Integer;
begin
  LSave := FPos;
  while CurKind = tkLBracket do
  begin
    LDepth := 0;
    repeat
      case CurKind of
        tkLBracket: Inc(LDepth);
        tkRBracket: Dec(LDepth);
      end;
      Next;
    until (LDepth = 0) or (CurKind = tkEndOfFile);
  end;
  Result := (CurKind = tkIdentifier) and not IsVisibilityWord;
  FPos := LSave;
end;

// A CONTEXT keyword (reference / operator / ...) is lexed as an identifier,
// not a reserved word, so nothing colors it as a keyword. Emit a standalone
// nkDirective over the current single token purely so the editor highlighter
// treats it as one (BuildWeakKeywordSpans marks the span of every nkDirective/
// nkVisibility/nkPropSpec node). The node is intentionally an ORPHAN - never
// adopted into the tree: it carries no structure any consumer needs, and
// staying out of every child chain leaves sema, Nav, Dump, JSON and the
// routine/type name-finding logic completely unaffected (they all walk from
// the root via child links; only the highlighter's flat all-nodes walk sees
// it). Call it BEFORE consuming the token, while FPos still points at it.
procedure TPasParser.MarkContextKeyword;
begin
  FB.AddNode(nkDirective, NIL_NODE, FPos);   // FirstToken = LastToken = FPos
end;

{ What ends an `external` clause: its `;`, or the start of the next
  declaration or section (a missing `;` is tolerated, 6.5.1) - the parser's
  own AtSectionBoundary, not a copy of it: the hand-kept set this replaced
  had drifted, and a `;`-less clause followed by `resourcestring` or a
  class's `property` swallowed that keyword as an expression (audit B2-02).
  A `[` is no boundary here: dcc reads it as an index of the clause's last
  expression. }
function TPasParser.AtExternalEnd: Boolean;
begin
  Result := (CurKind in [tkSemicolon, tkEndOfFile]) or
    ((CurKind <> tkLBracket) and AtSectionBoundary);
end;

{ 6.5.1: before a heading's `;` only a CallDirective stands - a calling
  convention, far, near, varargs, overload, export, assembler. A hint,
  `inline`, `noreturn` or `unsafe` there is `E1030 Invalid compiler
  directive: 'INLINE'`, `library` `E2029 ';' expected but 'LIBRARY'
  found`, any other directive `E2070 Unknown directive: 'forward'`, at the
  word (dcc64 37.0, 2026-12-02). Reported once; the run is read on as
  before. The interface body's own check (ParseRoutineDirectives) stays. }
procedure TPasParser.CheckHeadDirectives(AStop: Integer);
var
  LIdx: Integer;

  // A CallDirective (6.5.1): one slice, the length first - Winapi's every
  // `stdcall;` heading comes through here.
  function CallDirectiveAt(AVis: Integer): Boolean;
  var
    LText: PChar;
    LLen: Integer;
  begin
    Result := False;
    if VisKind(AVis) <> tkIdentifier then
      Exit;
    FSrc.VisibleSlice(AVis, LText, LLen);
    case LLen of
      3: Result := SliceEqualsWord(LText, LLen, 'far');
      4: Result := SliceEqualsWord(LText, LLen, 'near');
      5: Result := SliceEqualsWord(LText, LLen, 'cdecl');
      6: Result := SliceEqualsWord(LText, LLen, 'pascal') or
           SliceEqualsWord(LText, LLen, 'winapi') or
           SliceEqualsWord(LText, LLen, 'export');
      7: Result := SliceEqualsWord(LText, LLen, 'stdcall') or
           SliceEqualsWord(LText, LLen, 'varargs');
      8: Result := SliceEqualsWord(LText, LLen, 'register') or
           SliceEqualsWord(LText, LLen, 'safecall') or
           SliceEqualsWord(LText, LLen, 'overload');
      9: Result := SliceEqualsWord(LText, LLen, 'assembler');
    end;
  end;

  procedure Report(AVis: Integer);
  var
    LText: string;
  begin
    LText := FSrc.VisibleText(AVis);
    if VisKind(AVis) = tkLibrary then
      ErrorAt(AVis, '";" expected, found "' + LText + '"')
    else if IsHintWord(AVis) or (VisKind(AVis) = tkInline) or
       IsWordAt(AVis, 'noreturn') or IsWordAt(AVis, 'unsafe') then
    begin
      ErrorAt(AVis, 'Invalid compiler directive: ''' + UpperCase(LText) + '''');
      FDiags[FDiagCount - 1].Code := 'E1030';
    end
    else
    begin
      ErrorAt(AVis, 'Unknown directive: ''' + LText + '''');
      FDiags[FDiagCount - 1].Code := 'E2070';
    end;
  end;

begin
  for LIdx := FPos to AStop - 1 do
  begin
    if CallDirectiveAt(LIdx) then
      Continue;
    Report(LIdx);
    Exit;
  end;
end;

function TPasParser.ParseRoutineDirectives(ARoutine: Integer;
  APlain: Boolean): Boolean;
var
  LDir, LValue: Integer;
  LIsExternal, LIsForward, LIsAbstract: Boolean;
  LHaveName, LHaveIndex, LHaveDep, LHaveDelayed, LDeprecated: Boolean;
  LStage, LRank, LRejected: Integer;

  // 14.1.1: what an interface method takes - a calling convention,
  // `overload`, `dispid` and the hints (dcc64 37.0).
  function IntfDirective: Boolean;
  var
    LText: PChar;
    LLen: Integer;
  begin
    if CurKind = tkLibrary then
      Exit(True);
    Result := False;
    if CurKind <> tkIdentifier then
      Exit;
    // One slice, the length first: this runs for every directive of every
    // interface method (Winapi's COM interfaces).
    FSrc.VisibleSlice(FPos, LText, LLen);
    case LLen of
      5: Result := SliceEqualsWord(LText, LLen, 'cdecl');
      6: Result := SliceEqualsWord(LText, LLen, 'pascal') or
           SliceEqualsWord(LText, LLen, 'winapi') or
           SliceEqualsWord(LText, LLen, 'dispid') or
           SliceEqualsWord(LText, LLen, 'unsafe');
      7: Result := SliceEqualsWord(LText, LLen, 'stdcall');
      8: Result := SliceEqualsWord(LText, LLen, 'register') or
           SliceEqualsWord(LText, LLen, 'safecall') or
           SliceEqualsWord(LText, LLen, 'overload') or
           SliceEqualsWord(LText, LLen, 'platform') or
           SliceEqualsWord(LText, LLen, 'noreturn');
      10: Result := SliceEqualsWord(LText, LLen, 'deprecated');
      12: Result := SliceEqualsWord(LText, LLen, 'experimental');
    end;
  end;

  // 6.1.2: the directives a method has and a routine of no type has not.
  function MethodDirective: Boolean;
  var
    LText: PChar;
    LLen: Integer;
  begin
    Result := False;
    if CurKind <> tkIdentifier then
      Exit;
    FSrc.VisibleSlice(FPos, LText, LLen);
    case LLen of
      5: Result := SliceEqualsWord(LText, LLen, 'final');
      6: Result := SliceEqualsWord(LText, LLen, 'static') or
           SliceEqualsWord(LText, LLen, 'dispid');
      7: Result := SliceEqualsWord(LText, LLen, 'virtual') or
           SliceEqualsWord(LText, LLen, 'dynamic') or
           SliceEqualsWord(LText, LLen, 'message');
      8: Result := SliceEqualsWord(LText, LLen, 'override') or
           SliceEqualsWord(LText, LLen, 'abstract');
      11: Result := SliceEqualsWord(LText, LLen, 'reintroduce');
    end;
  end;

begin
  // 6.x: `; directive`* - returns True when the routine has no body.
  LIsExternal := False;
  LIsForward := False;
  LIsAbstract := False;
  LDeprecated := False;
  LStage := 0;
  LRejected := -1;
  while IsDirectiveWord and not DirectiveNameStartsDecl do
  begin
    // 14.1.1: any other directive of an interface method is `E2070 Unknown
    // directive: 'virtual'`, `inline` is `E2029 'END' expected but 'INLINE'
    // found`; 6.1.2: a method's directive on a routine of no type is the
    // same E2070 (`procedure P; virtual;`). dcc64 37.0. Reported once, the
    // word read as the directive it is.
    // 2.5.2: a standalone routine's heading takes no `library` - `procedure
    // F; library;` is `E2029 Declaration expected but 'LIBRARY' found`
    // (dcc64 37.0, 2026-11-29); read on as the hint.
    if APlain and (CurKind = tkLibrary) then
      ErrorFound('declaration')
    else if ((FMemberBody = 3) and not IntfDirective) or
       (APlain and MethodDirective) then
    begin
      if CurKind = tkInline then
        ErrorFound('"end"')
      else
        ErrorDirective('E2070', False);
    end;
    // In a class, record, object or helper body dcc reads the directives in
    // one order (11.1.3): `reintroduce`, then `overload`, then one binding
    // word (virtual, dynamic, override, message), then the rest. A word of
    // an earlier group after a later one is no directive to it but the
    // start of a field - E2169 (E2599 in a helper) at the word. Reported
    // once; the word stays a directive in the tree, and the checks of the
    // heading (TPasSemaProject.CheckClassDecls) skip it and what follows.
    if (FMemberBody in [1, 2]) and (LRejected < 0) then
    begin
      LRank := MemberDirectiveRank(FPos);
      if (LRank < 4) and (LRank <= LStage) then
      begin
        LRejected := FPos;
        if FMemberBody = 2 then
          ErrorCode('E2599', 'Field definition not allowed in helper type',
            NIL_NODE)
        else
          ErrorCode('E2169',
            'Field definition not allowed after methods or properties',
            NIL_NODE);
      end
      else if LRank > LStage then
        LStage := LRank;
    end;
    LDir := FB.AddNode(nkDirective, NIL_NODE, FPos);
    if IsWord('external') then
    begin
      LIsExternal := True;
      Next;
      // external [lib] [name expr | index expr | dependency e,e | delayed]
      // dcc reads the first expression as the LIBRARY unless it is `name`:
      // `external index 3` and `external delayed` name an undeclared
      // identifier (E2003, dcc64 37.0, x-f13 E24 / E25). The clauses follow
      // in any order, each once (a repeat is E1030).
      // F13: each clause's value carries its clause flag - the word, or the
      // `,` of a dependency list, stands right before it - and `delayed`
      // (no value) is nfDelayed on the directive.
      // The clause stops at ';' OR at anything that starts the next
      // declaration - dcc tolerates a missing terminator:
      // `function F; external shell32 name 'X'` + newline + `function ...`
      // (user corpus, verified against dcc64).
      if not AtExternalEnd and not IsWord('name') then
        FB.Adopt(LDir, ParseExpression);
      LHaveName := False;
      LHaveIndex := False;
      LHaveDep := False;
      LHaveDelayed := False;
      while not AtExternalEnd do
      begin
        if IsWord('name') then
        begin
          // A clause once (6.7.2): `name 'Q' name 'R'` is `E1030 Invalid
          // compiler directive: 'EXTERNAL'` (dcc64 37.0, 2026-12-15).
          if LHaveName then
            ErrorCode('E1030', 'Invalid compiler directive: ''EXTERNAL''',
              NIL_NODE);
          LHaveName := True;
          Next;
          LValue := ParseExpression;
          FB.AddFlag(LValue, nfExtName);
          FB.Adopt(LDir, LValue);
        end
        else if IsWord('index') then
        begin
          if LHaveIndex then
            ErrorCode('E1030', 'Invalid compiler directive: ''EXTERNAL''',
              NIL_NODE);
          LHaveIndex := True;
          Next;
          LValue := ParseExpression;
          FB.AddFlag(LValue, nfExtIndex);
          FB.Adopt(LDir, LValue);
        end
        else if IsWord('dependency') then
        begin
          if LHaveDep then
            Error('duplicate `dependency` in an external clause');
          LHaveDep := True;
          Next;
          LValue := ParseExpression;
          FB.AddFlag(LValue, nfExtDependency);
          FB.Adopt(LDir, LValue);
          while CurKind = tkComma do
          begin
            Next;
            LValue := ParseExpression;
            FB.AddFlag(LValue, nfExtDependency);
            FB.Adopt(LDir, LValue);
          end;
        end
        else if IsWord('delayed') then
        begin
          if LHaveDelayed then
            Error('duplicate `delayed` in an external clause');
          LHaveDelayed := True;
          FB.AddFlag(LDir, nfDelayed);
          Next;
        end
        else
          FB.Adopt(LDir, ParseExpression);
      end;
    end
    else if IsWord('message') or IsWord('dispid') then
    begin
      Next;
      FB.Adopt(LDir, ParseExpression);
    end
    else if IsWord('deprecated') then
    begin
      // 2.5.2: `deprecated` once (dcc64 37.0, 2026-12-02).
      if LDeprecated then
        ErrorDirective('E1030', True);
      LDeprecated := True;
      Next;
      // F12: the message is an nkStrLit child, as a declaration hint's is.
      if CurKind = tkStringLiteral then
      begin
        FB.Adopt(LDir, FB.AddNode(nkStrLit, NIL_NODE, FPos));
        Next;
      end;
    end
    else
    begin
      if IsWord('forward') then
        LIsForward := True
      else if IsWord('abstract') then
        LIsAbstract := True;
      Next;
    end;
    FB.SetLast(LDir, FPos - 1);
    FB.Adopt(ARoutine, LDir);
    // dcc's reading of the rejected word as a field, at an `end` right after
    // it (dcc64 37.0, local/probe-park/sa4-classes dir, pairs): `reintroduce;`
    // lacks its `:`, and the type after it is missing; `message N;` passes.
    // A helper's E2599 has neither.
    if (LRejected >= 0) and (FMemberBody = 1) and
       (FB.FirstTokenOf(LDir) = LRejected) and
       (CurKind = tkSemicolon) and (PeekKind(1) = tkEnd) and
       not IsWordAt(LRejected, 'message') then
    begin
      if IsWordAt(LRejected, 'reintroduce') then
        ErrorAt(FPos, '"," or ":" expected, found ";"');
      ErrorAt(FPos + 1, 'type expected, found "end"');
    end;
    if CurKind = tkSemicolon then
      Next
    else if not IsDirectiveWord then
    begin
      // dcc tolerates a missing ';' after the LAST directive in a run -
      // both between directives (`platform deprecated`) and before the
      // next declaration or body (`procedure P; platform deprecated`
      // followed directly by `procedure`/`begin`; user corpus, verified) -
      // outside a type. In a class, record, object, helper or interface
      // body it is `E2029 ';' expected but 'PROCEDURE' found` at the next
      // member, the `end`, a section word or a field (11.1.3; dcc32 37.0,
      // 2026-12-11: `procedure A; virtual`, `overload`, `deprecated`,
      // `stdcall`, `inline`, `virtual; abstract`). Nothing is consumed.
      if (FMemberBody > 0) and not AtReported then
        ErrorFound('";"');
      Break;
    end;
  end;
  // 14.1.1 / 11.2.1: after an interface method's `;` dcc reads any name as
  // one more directive of it - a field's (`procedure P; F: Integer;`), a
  // section word's (`private`, `strict`), the next type's (`IB =
  // interface` under an interface with no `end`): `E2070 Unknown
  // directive: 'F'` at the name; a directive's name with a `:` after it
  // (`stdcall: Integer`) is `E2029 ';' expected but ':' found` (dcc64
  // 37.0). Nothing is consumed: the member list reads on as before, its
  // report at this token left out (ParseMemberList, CheckInterfaceBody).
  if (FMemberBody = 3) and (FPos > 0) and (VisKind(FPos - 1) = tkSemicolon)
     and (CurKind = tkIdentifier) then
  begin
    if not IsDirectiveWord then
      ErrorDirective('E2070', False)
    else if PeekKind(1) = tkColon then
      ErrorAt(FPos + 1, '";" expected, found ":"');
  end;
  // 6.7: after a routine heading's `;` outside a type no declaration starts
  // with a name, so dcc reads one as a directive: `procedure P; fastcall;`
  // is `E2070 Unknown directive: 'fastcall'`, the word and its `;` read as
  // one (dcc64 37.0, 2026-12-15).
  while (FMemberBody = 0) and (FPos > 0) and (VisKind(FPos - 1) = tkSemicolon)
     and (CurKind = tkIdentifier) and not IsDirectiveWord and
     (PeekKind(1) = tkSemicolon) do
  begin
    ErrorDirective('E2070', False);
    Next;
    Next;
  end;
  Result := LIsExternal or LIsForward or LIsAbstract;
end;

function TPasParser.ParseRoutine(AClassMethod, AAllowBody: Boolean): Integer;
var
  LSeg, LGen, LRes, LProbe, LNameVis, LSemi: Integer;
  LIsOperator, LPlain, LDotted, LNoResult, LNoBody, LIsProc: Boolean;
  LDirStart, LIdx, LOpName: Integer;
  LExternal: Boolean;
begin
  LOpName := -1;
  LRes := NIL_NODE;
  // 6.1: [class] procedure|function|constructor|destructor|operator
  Result := FB.AddNode(nkRoutine, NIL_NODE, FPos);
  LNoResult := CurKind = tkFunction;
  LIsProc := CurKind in [tkProcedure, tkConstructor, tkDestructor];
  LDotted := False;
  if AClassMethod then
    FB.SetAux(Result, 1);
  LIsOperator := IsWord('operator');
  if LIsOperator then
    MarkContextKeyword; // color 'operator' (lexed as an identifier)
  Next; // routine keyword (or 'operator' identifier)
  LNameVis := FPos;   // the "begin" expected message names it
  // A routine of no type: not a member, not a method's implementation
  // (dotted name, below) - 6.1.2's directives only.
  LPlain := (FMemberBody = 0) and not AClassMethod;
  // Name: segments with optional generic params (impl headers, 16.3).
  // Operators may be named by reserved words: class operator In(...)
  // (FMX.Graphics.pas).
  // Every segment is marked (nfName): `function A.B;` and `function A: B;`
  // build the same two nkIdent children otherwise.
  if LIsOperator and IsKeyword(CurKind) then
  begin
    LOpName := FPos;
    FB.Adopt(Result, AddName);
    Next;
  end
  else if (CurKind = tkIdentifier) and (PeekKind(1) <> tkEqual) then
  begin
    LOpName := FPos;
    LSeg := AddName;
    Next;
    FB.Adopt(Result, LSeg);
    FGenColon := -1;
    LGen := ParseGenericParamsOpt;
    if LGen <> NIL_NODE then
      FB.Adopt(Result, LGen);
    // An implementation header repeats no constraint, neither the type's
    // nor the method's own (`procedure TL<T: class>.Sort`, `procedure
    // TL.M<U: class>`): one `E2029 ',', ';' or '>' expected but ':' found`
    // at the first `:` (16.4.1; dcc64 37.0, spec audit g5 G08,
    // local/probe-park/sa2-decl G1, G2). The constraints are still read.
    if (CurKind = tkDot) and (FGenColon >= 0) then
    begin
      ErrorAt(FGenColon, '",", ";" or ">" expected, found ":"');
      FGenColon := MaxInt;
    end;
    while CurKind = tkDot do
    begin
      LPlain := False;
      LDotted := True;
      Next;
      // Operator implementations may end in a reserved word:
      // class operator TFontStyleExt.In(...) (FMX.Graphics.pas).
      if (CurKind = tkIdentifier) or (LIsOperator and IsKeyword(CurKind))
      then
      begin
        LOpName := FPos;
        FB.Adopt(Result, AddName);
        Next;
        LGen := ParseGenericParamsOpt;
        if LGen <> NIL_NODE then
          FB.Adopt(Result, LGen);
        if (FGenColon >= 0) and (FGenColon < MaxInt) then
        begin
          ErrorAt(FGenColon, '",", ";" or ">" expected, found ":"');
          FGenColon := MaxInt;
        end;
      end
      else
      begin
        // `procedure TFoo.` cut short while typing: the dot made TFoo a
        // qualifier, and a missing segment (nfName, zero-width, nothing
        // consumed) keeps it one - with TFoo the last marked segment, the
        // header would read as a routine NAMED TFoo.
        LSeg := FB.AddNode(nkMissing, NIL_NODE, FPos);
        FB.AddFlag(LSeg, nfName);
        FB.Adopt(Result, LSeg);
        Error('name expected');
        Break;
      end;
    end;
  end
  else
  begin
    // No name: a bare `function` while the author types, with the next
    // declaration right behind it. `Ident =` is that declaration's head (a
    // method resolution clause is always dotted, so it never starts so),
    // and a keyword is the next member. Neither is consumed, and unless a
    // parameter list or result type follows there is nothing more of this
    // header to read - going on would take the next declaration as the
    // `;`-less tail of this one (in an implementation section, as its BODY).
    Error('routine name expected');
    if not (CurKind in [tkLParen, tkColon]) then
    begin
      FB.SetLast(Result, FPos - 1);
      Exit;
    end;
  end;
  // Method resolution clause (14.2.2): function IFoo.M = Impl;
  if CurKind = tkEqual then
  begin
    FB.SetKind(Result, nkMethodResolution);
    Next;
    if CurKind = tkIdentifier then
    begin
      FB.Adopt(Result, FB.AddNode(nkIdent, NIL_NODE, FPos));
      Next;
    end
    else
      Error('method name expected');
    Expect(tkSemicolon, '";"');
    FB.SetLast(Result, FPos - 1);
    Exit;
  end;
  if CurKind = tkLParen then
    FB.Adopt(Result, ParseParamList(tkRParen));
  if CurKind = tkColon then
  begin
    // 6.1.1: `procedure P: Integer` is `E2025 Procedure cannot have a
    // result type` at the `:` (dcc64 37.0, 2026-12-02); the type is read.
    if LIsProc then
      ReportProcResult;
    Next;
    // 9.4.1: the lifecycle operators are procedures - `class operator
    // Initialize(..): Integer` is E2025 at the result type's first token,
    // in the declaration and the implementation (dcc64 37.0, 2026-12-15).
    if LIsOperator and (LOpName >= 0) and (IsWordAt(LOpName, 'Initialize') or
       IsWordAt(LOpName, 'Finalize') or IsWordAt(LOpName, 'Assign')) and
       not AtReported then
      ReportProcResult;
    FTypeSlot := tsResult;
    LRes := ParseTypeExpr;
    FB.Adopt(Result, LRes);
    LNoResult := False;
  end;
  // Directives before the header's `;`, children like the ones after it:
  // `function Foo(...): Bool stdcall;` (System.SysUtils.pas), `function
  // printf(...): Integer cdecl varargs;`. dcc64 37.0 takes the conventions,
  // far, near, overload, varargs, export and assembler there (6.5.1); the
  // run must end at the `;`, or it is left alone.
  LProbe := FPos;
  while (LProbe <= FLast) and IsDirectiveWord(LProbe) do
    Inc(LProbe);
  if (LProbe > FPos) and (LProbe <= FLast) and
     (VisKind(LProbe) = tkSemicolon) then
  begin
    CheckHeadDirectives(LProbe);
    ParseDirectiveRun(Result, True);
  end;
  LSemi := FPos;
  Expect(tkSemicolon, '";"');
  LDirStart := FPos;
  LNoBody := ParseRoutineDirectives(Result, LPlain);
  // Only a function with no result type asks (a slice compare per token).
  LExternal := False;
  if LNoResult and not LDotted and LNoBody then
    for LIdx := LDirStart to FPos - 1 do
      if IsWordAt(LIdx, 'external') then
        LExternal := True;
  // 6.1.1: a function's heading names its result type, unless it
  // completes an earlier declaration - a method's implementation (dotted),
  // a body or an `external` heading in an implementation section
  // (`function F; external 'x.dll';` under an interface `function F:
  // Integer;` - the resolver's: it knows the declarations). A member's
  // heading, an interface section's and a `forward` one complete nothing:
  // `E2023 Function needs result type` at its `;` (dcc64 37.0,
  // 2026-12-02).
  if LNoResult and not LDotted and ((LNoBody and not LExternal) or
     not AAllowBody or (FMemberBody > 0)) then
  begin
    ErrorAt(LSemi, 'Function needs result type');
    FDiags[FDiagCount - 1].Code := 'E2023';
  end
  // 9.3: every other operator is a function - `class operator Add(A, B:
  // TR);` is E2023 at its `;`, the implementation's heading too (dcc64
  // 37.0, 2026-12-15). Not a heading with no parameter list, which may
  // complete a declaration.
  else if LIsOperator and (LRes = NIL_NODE) and (LOpName >= 0) and
     (VisKind(LOpName + 1) = tkLParen) and
     not (IsWordAt(LOpName, 'Initialize') or IsWordAt(LOpName, 'Finalize') or
     IsWordAt(LOpName, 'Assign')) and (VisKind(LSemi) = tkSemicolon) then
  begin
    ErrorAt(LSemi, 'Function needs result type');
    FDiags[FDiagCount - 1].Code := 'E2023';
  end;
  if not LNoBody and AAllowBody then
  begin
    FB.Adopt(Result, ParseRoutineBody(LNameVis));
    if FBodyLost then
      FBodyLost := False
    else
      Expect(tkSemicolon, '";"');
  end;
  FB.SetLast(Result, FPos - 1);
end;

// A routine with neither `begin` nor `asm` - ParseRoutineBody's error, with
// the routine's name token (NIL_NODE: an anonymous method). Here, so that the
// text's temporaries are not ParseRoutineBody's own.
procedure TPasParser.ReportNoBody(ANameVis: Integer);
begin
  if ANameVis = NIL_NODE then
    Error('"begin" expected (anonymous method)')
  else
    Error('"begin" expected (routine ' + FSrc.VisibleText(ANameVis) + ')');
end;

function TPasParser.ParseRoutineBody(ANameVis: Integer): Integer;
var
  LBlock, LSaved: Integer;
  LAnon, LAnonSkipped, LSkipped: Boolean;
begin
  // 6.x + B.12: local declarations then begin..end or asm..end.
  // tkEnd in the terminators bounds the damage when a header unexpectedly
  // has no body (misalignment stops at the enclosing end instead of
  // swallowing the rest of the unit).
  // One guard level per nested routine: ParseRoutine -> ParseRoutineBody ->
  // ParseDeclSections -> ParseRoutine recurses once per nesting level, and
  // nothing else on that cycle charges the depth (audit B1-02).
  if not EnterGuard then
    Exit(GuardSkip);
  Result := FB.AddNode(nkRoutineBody, NIL_NODE, FPos);
  // An anonymous method's declarations are no routine's for that
  // recovery: skipping to the next routine would take the enclosing
  // statement and routine with it.
  LSaved := FRoutineDecls;
  LAnon := FAnonDecls;
  LAnonSkipped := FAnonSkipped;
  FAnonDecls := ANameVis = NIL_NODE;
  FAnonSkipped := False;
  if ANameVis = NIL_NODE then
    FRoutineDecls := 0
  else
    Inc(FRoutineDecls);
  try
    ParseDeclSections(Result, True, [tkBegin, tkAsm, tkEnd]);
  finally
    FRoutineDecls := LSaved;
    LSkipped := FAnonSkipped and FAnonDecls;
    FAnonDecls := LAnon;
    FAnonSkipped := LAnonSkipped;
  end;
  if CurKind = tkAsm then
  begin
    LBlock := FB.AddNode(nkAsmStmt, NIL_NODE, FPos);
    ParseAsmBody(LBlock);
    Expect(tkEnd, '"end"');
    FB.SetLast(LBlock, FPos - 1);
    FB.Adopt(Result, LBlock);
  end
  else if CurKind = tkBegin then
  begin
    LBlock := FB.AddNode(nkBlock, NIL_NODE, FPos);
    Next;
    ParseBlockUntil(LBlock, [tkEnd]);
    Expect(tkEnd, '"end"');
    FB.SetLast(LBlock, FPos - 1);
    FB.Adopt(Result, LBlock);
  end
  else if FBodyLost then
  begin
    // ParseVarSection said the one error of this routine, at dcc's
    // position; its text names the routine whose `begin` is missing,
    // as ReportNoBody does (audit B2-06).
    if (FLostDiag >= 0) and (FLostDiag < FDiagCount) then
      if ANameVis = NIL_NODE then
        FDiags[FLostDiag].Msg := '"begin" expected (anonymous method)'
      else
        FDiags[FLostDiag].Msg := '"begin" expected (routine ' +
          FSrc.VisibleText(ANameVis) + ')';
    FLostDiag := -1;
  end
  else
    // ANameVis is the routine's name token, passed in: the field it was
    // read from was overwritten by a nested routine parsed in between, and
    // an anonymous method never set it (audit B2-06).
  begin
    ReportNoBody(ANameVis);
    // An anonymous method's declaration part that skipped to an `end`: dcc
    // stops the compile there (SkipAnonDecls, spec 17.2.1).
    if LSkipped and (CurKind = tkEnd) then
      ErrorCode('E2226', 'Compilation terminated; too many errors', NIL_NODE);
  end;
  FB.SetLast(Result, FPos - 1);
  LeaveGuard;
end;

function TPasParser.ParseProperty(AClassProp: Boolean): Integer;
var
  LSpec, LRank, LLastRank, LRWAt, LCur: Integer;
  LArgless, LTyped, LOrderSaid, LNeedRW, LAdopt, LNoArg: Boolean;
  LBroke: Boolean;   // a generic property not of the shape dcc reads

  // 13.1.1: a property declared with a type in a class, record, object or
  // helper body needs `read` or `write`, after an `index` at most: the
  // first other token is `E2128 READ or WRITE clause expected, but
  // identifier 'stored' found` (`INDEX, READ or WRITE` with no `index`
  // before it, at a `;`), said once (dcc64 37.0, 2026-12-02). A
  // dispinterface's property takes readonly / dispid instead.
  procedure NeedReadWrite;
  var
    LText: string;
  begin
    LNeedRW := False;
    LRWAt := FPos;
    if (CurKind = tkSemicolon) and (LLastRank = 0) then
      LText := 'INDEX, READ or WRITE clause expected, but '
    else
      LText := 'READ or WRITE clause expected, but ';
    if CurKind = tkIdentifier then
      LText := LText + 'identifier ';
    ErrorCode('E2128', LText + '''' + CurText + ''' found', NIL_NODE);
  end;

  // 13.1: the place of a specifier in the order dcc reads them - index,
  // read, write, stored, default / nodefault, implements, readonly /
  procedure NotATypeIdentifier;
  begin
    ErrorCode('E2005', '''' + UpperCase(Copy(CurText, 1, 1)) +
      Copy(CurText, 2, MaxInt) + ''' is not a type identifier', NIL_NODE);
  end;

  // writeonly, dispid; 0 for a word that is none. ANoArg: nodefault,
  // readonly, writeonly. One slice, the length first.
  function SpecRank(AVisIndex: Integer; out ANoArg: Boolean): Integer;
  var
    LText: PChar;
    LLen: Integer;
  begin
    Result := 0;
    ANoArg := False;
    if (AVisIndex > FLast) or (VisKind(AVisIndex) <> tkIdentifier) then
      Exit;
    FSrc.VisibleSlice(AVisIndex, LText, LLen);
    case LLen of
      4: if SliceEqualsWord(LText, LLen, 'read') then Result := 2;
      5: if SliceEqualsWord(LText, LLen, 'index') then Result := 1
         else if SliceEqualsWord(LText, LLen, 'write') then Result := 3;
      6: if SliceEqualsWord(LText, LLen, 'stored') then Result := 4
         else if SliceEqualsWord(LText, LLen, 'dispid') then Result := 8;
      7: if SliceEqualsWord(LText, LLen, 'default') then Result := 5;
      8: if SliceEqualsWord(LText, LLen, 'readonly') then Result := 7;
      9: if SliceEqualsWord(LText, LLen, 'nodefault') then Result := 5
         else if SliceEqualsWord(LText, LLen, 'writeonly') then Result := 7;
      10: if SliceEqualsWord(LText, LLen, 'implements') then Result := 6;
    end;
    ANoArg := (Result = 7) or ((Result = 5) and (LLen = 9));
  end;

begin
  // 13.1: property Name[params]: T specifiers; [default;]
  Result := FB.AddNode(nkPropertyDecl, NIL_NODE, FPos);
  if AClassProp then
    FB.SetAux(Result, 1);
  Next; // property
  if CurKind = tkIdentifier then
  begin
    FB.Adopt(Result, FB.AddNode(nkIdent, NIL_NODE, FPos));
    Next;
  end
  else
    Error('property name expected');
  // A property has no type parameters (16.2): dcc reads `property P` as a
  // redeclaration (E2147, the project's), passes the `<...>` and a `: T`
  // after it, and takes a word there for a directive - `property P<T>:
  // Integer read FX;` is `E1030 Invalid compiler directive: 'read'`; what
  // follows to the `;` is its recovery (dcc64 37.0, 2026-12-18).
  // Only that shape is read so: any other is reported as the syntax error
  // it is, at the token that breaks it.
  if CurKind = tkLess then
  begin
    LBroke := False;
    Next;
    while CurKind in [tkIdentifier, tkComma] do
      Next;
    if CurKind = tkGreater then
      Next
    else
      LBroke := True;
    if not LBroke and (CurKind = tkColon) then
    begin
      Next;
      if CurKind in [tkIdentifier, tkString] then
      begin
        Next;
        while (CurKind = tkDot) and (PeekKind(1) = tkIdentifier) do
        begin
          Next;
          Next;
        end;
        if CurKind = tkIdentifier then
          ErrorCode('E1030', 'Invalid compiler directive: ''' + CurText +
            '''', NIL_NODE)
        else if CurKind <> tkSemicolon then
          LBroke := True;
      end
      else
        LBroke := True;
    end
    else
      LBroke := True;
    if LBroke then
      ErrorExpected('";"');
    while not (CurKind in [tkSemicolon, tkEnd, tkEndOfFile]) do
      Next;
    Expect(tkSemicolon, '";"');
    FB.SetLast(Result, FPos - 1);
    Exit;
  end;
  // `property Items[]` names no index: `E2029 Identifier expected but ']'
  // found` (13.1.2; dcc64 37.0, 2026-12-15).
  if (CurKind = tkLBracket) and (PeekKind(1) = tkRBracket) then
    ErrorAt(FPos + 1, 'Identifier expected but '']'' found');
  if CurKind = tkLBracket then
    FB.Adopt(Result, ParseParamList(tkRBracket));
  LTyped := CurKind = tkColon;
  if LTyped then
  begin
    Next;
    // `property X: read FX;`: no type before the specifier - `E2005 'Read'
    // is not a type identifier` at the word, which is read as the
    // specifier it is (13.1.1; dcc64 37.0, 2026-12-02).
    if (IsWord('read') or IsWord('write')) and
       (PeekKind(1) = tkIdentifier) then
      NotATypeIdentifier
    else
    begin
      FTypeSlot := tsProperty;
      FB.Adopt(Result, ParseTypeExpr);
    end;
  end;
  // Specifiers until ';' (13.1.x): read write index stored default
  // nodefault implements readonly writeonly dispid.
  LLastRank := 0;
  LRWAt := -1;
  LOrderSaid := False;
  LNeedRW := LTyped and (FMemberBody in [1, 2]);
  while not (CurKind in [tkSemicolon, tkEndOfFile]) do
  begin
    LCur := SpecRank(FPos, LArgless);
    // 13.1.1: a property with a type opens with a specifier - a hint first
    // is `E2128 READ or WRITE clause expected, but identifier 'deprecated'
    // found` at it (dcc64 37.0, 2026-12-02).
    if LTyped and (LLastRank = 0) and IsHintWord(FPos) then
    begin
      LNeedRW := True;
      NeedReadWrite;
    end
    else if LNeedRW and (not (LCur in [1, 2, 3]) or
            ((LCur = 1) and (LLastRank = 1))) then
    begin
      // `index 1 index 2` is the E2128 at the second (dcc64 37.0,
      // 2026-12-02). After `implements` in the E2128's place dcc takes a
      // `read` / `write` with no order error (`implements IA read FA`
      // is the E2128 and the analysis' E2261 alone).
      if LCur = 6 then
        LOrderSaid := True;
      NeedReadWrite;
    end
    else if LCur in [2, 3] then
      LNeedRW := False;
    // Only a specifier WORD opens a specifier. `r` half-typed before the next
    // member's `function GetP...` used to become a specifier whose expression
    // swallowed that member as an anonymous method.
    // 13.1.1: a property takes no hint - `property P: Integer read FP
    // deprecated;` is `E2029 ';' expected but identifier 'deprecated'
    // found` at the hint (dcc64 37.0, 2026-12-02; the E2128 above when no
    // specifier stands before it). It ends the specifiers; ParseHintsOpt
    // takes it and whatever hints follow, for the recovery.
    if (LCur = 0) and IsHintWord(FPos) then
    begin
      if LLastRank > 0 then
        ErrorFound('";"');
      ParseHintsOpt(Result);
      Break;
    end;
    if LCur > 0 then
    begin
      // 13.1: the specifiers come in one order, each once - one out of it
      // is `E2029 ';' expected but identifier 'read' found` at it, said
      // once, the specifier read on (dcc64 37.0, 2026-12-02).
      LRank := LCur;
      // A class's, a record's or a helper's property takes no readonly /
      // writeonly - a dispinterface's - `E2029 ';' expected but identifier
      // 'readonly' found` (dcc64 37.0, 2026-12-02).
      if ((LRank <= LLastRank) or ((LRank = 7) and (FMemberBody in [1, 2])))
         and not LOrderSaid and (LRWAt <> FPos) then
      begin
        ErrorFound('";"');
        LOrderSaid := True;
      end;
      // An `index` after read / write ends the property for dcc (its E2029
      // above): its value is not the property's, which would ask for an
      // indexed accessor (13.1.3) - an nkError keeps its text in the tree.
      LAdopt := not ((LRank = 1) and (LLastRank > 1));
      if LRank > LLastRank then
        LLastRank := LRank;
      LSpec := FB.AddNode(nkPropSpec, NIL_NODE, FPos);
      Next;
      // `index read G`: the value is missing - `E2026 Constant expression
      // expected` at the next specifier, which is read on (13.1.3);
      // `read G default;` `E2029 Expression expected but ';' found`
      // (13.1, dcc64 37.0).
      LCur := SpecRank(FPos, LNoArg);
      if (LRank in [1, 8]) and (LCur > 0) then
        ErrorCode('E2026', 'Constant expression expected', NIL_NODE)
      else if (LRank in [4, 5]) and not LArgless and (CurKind = tkSemicolon) then
        ErrorFound('expression')
      // `implements;` names no interface (14.4.1; dcc64 37.0, 2026-12-15).
      else if (LRank = 6) and (CurKind = tkSemicolon) then
        ErrorFound('identifier')
      // `read;` names no accessor: dcc takes the `;` for the name and says
      // `E2168 Field or method identifier expected` at the token after it,
      // the next member (13.1.1; dcc64 37.0, 2026-12-16).
      else if (LRank in [2, 3]) and (CurKind = tkSemicolon) and
              (FPos < FLast) then
      begin
        ErrorAt(FPos + 1, 'Field or method identifier expected');
        if (FDiagCount > 0) and (FDiags[FDiagCount - 1].VisIndex = FPos + 1) then
          FDiags[FDiagCount - 1].Code := 'E2168';
      end;
      if not LArgless and (CurKind <> tkSemicolon) and
         ((LCur = 0) or not (LRank in [1, 8])) then
      begin
        FB.Adopt(LSpec, ParseExpression);
        // implements I1, I2 (14.4.1)
        while CurKind = tkComma do
        begin
          Next;
          FB.Adopt(LSpec, ParseExpression);
        end;
      end;
      FB.SetLast(LSpec, FPos - 1);
      if not LAdopt then
        FB.SetKind(LSpec, nkError);
      FB.Adopt(Result, LSpec);
    end
    else
    begin
      // Not consumed: a stray token here is usually the `end` of the class
      // or the next member - the author has not finished this property.
      // Eating it took the class's `end` and made the next type's members
      // this class's fields.
      Error('property specifier expected');
      Break;
    end;
  end;
  if LNeedRW and (CurKind = tkSemicolon) then
    NeedReadWrite;
  Expect(tkSemicolon, '";"');
  // Trailing `default;` = default array property (13.1.4).
  if IsWord('default') and (PeekKind(1) = tkSemicolon) then
  begin
    LSpec := FB.AddNode(nkPropSpec, NIL_NODE, FPos);
    Next;
    Next;
    FB.SetLast(LSpec, FPos - 1);
    FB.Adopt(Result, LSpec);
  end;
  // 13.1.1: no hint follows a property's `;` - dcc reads `deprecated`
  // there as a field: `E2169 Field definition not allowed after methods or
  // properties` in a class or a record body, E2599 in a helper, `E2209
  // Field declarations not allowed in interface type` in an interface, at
  // it (dcc64 37.0, 2026-12-02). The hints are read on.
  // The reserved word `library` starts no field: it is `E2029 'END'
  // expected but 'LIBRARY' found` in every body (dcc64 37.0, 2026-12-11).
  if (CurKind = tkLibrary) and (FMemberBody in [1, 2, 3]) then
    ErrorFound('"end"')
  else if IsHintWord(FPos) and (FMemberBody in [1, 2, 3]) then
  begin
    if FMemberBody = 3 then
      ErrorCode('E2209', 'Field declarations not allowed in interface type',
        NIL_NODE)
    else if FMemberBody = 2 then
      ErrorCode('E2599', 'Field definition not allowed in helper type',
        NIL_NODE)
    else
      ErrorCode('E2169',
        'Field definition not allowed after methods or properties', NIL_NODE);
  end;
  // A second `;` right after the property's own is the body's: `property X:
  // Integer read FX;;` is `E2029 'END' expected but ';' found` there, as
  // after a field or a method (dcc64 37.0, 2026-12-15). The `;` after a
  // hint is the hint's.
  LCur := FPos;
  ParseHintsOpt(Result);
  if (CurKind = tkSemicolon) and (FPos > LCur) then
    Next;
  FB.SetLast(Result, FPos - 1);
end;

function TPasParser.ParseConstInitializer(AHasType: Boolean): Integer;
var
  LField: Integer;
  LIsField, LComma: Boolean;

  function LooksLikeAggregate: Boolean;
  var
    LIdx, LDepth, LInnerClose: Integer;
    LKind: TPasTokenKind;
    LFirstLParen: Boolean;
  begin
    // Distinguishes `(1, 2, 3)` / `(X: 0; Y: 1)` aggregates from plain
    // parenthesised const expressions like ((1.0/$10000) / $10000):
    // an aggregate has ',' ';' or ':' at nesting depth 1.
    Result := False;
    LIdx := FPos + 1;
    LDepth := 1;
    // Does the content open with its own '('? That used to mean "aggregate"
    // outright, which swallowed the very case this function's header names as
    // the one to reject: `((1.0/$10000) / $10000)` is a parenthesised const
    // EXPRESSION, not a one-element nested aggregate. Only the bare
    // `((...))` shape - the inner group closing immediately before the outer
    // one - is genuinely ambiguous, so that is all that is treated as one.
    LFirstLParen := VisKind(FPos + 1) = tkLParen;
    LInnerClose := -1;
    // No step cap: the scan is linear and stops at depth 0 or the file's
    // end, and a cap read a table whose FIRST element is a long nested
    // aggregate (a 2048-value row) as an expression (audit B2-01).
    while LIdx <= FLast do
    begin
      LKind := VisKind(LIdx);
      // The empty aggregate `()` closes depth immediately (OleControls).
      if (LIdx = FPos + 1) and (LKind = tkRParen) then
        Exit(True);
      case LKind of
        tkLParen, tkLBracket:
          Inc(LDepth);
        tkRParen, tkRBracket:
          begin
            Dec(LDepth);
            if (LDepth = 1) and LFirstLParen and (LInnerClose < 0) then
              LInnerClose := LIdx;
            if LDepth = 0 then
              Exit(LFirstLParen and (LInnerClose = LIdx - 1));
          end;
        tkComma, tkSemicolon, tkColon:
          if LDepth = 1 then
            Exit(True);
      end;
      Inc(LIdx);
    end;
  end;

begin
  if not EnterGuard then
    Exit(GuardSkip);
  try
  // 3.2.2: typed constants may use ( ... ) aggregates; only a typed const
  // can be an aggregate, so '(' after an untyped '=' is a paren expr -
  // and even for typed consts the parens may be a plain expression.
  if AHasType and (CurKind = tkLParen) and LooksLikeAggregate then
  begin
    Result := FB.AddNode(nkAggregate, NIL_NODE, FPos);
    Next;
    while not (CurKind in [tkRParen, tkEndOfFile]) do
    begin
      LIsField := (CurKind = tkIdentifier) and (PeekKind(1) = tkColon);
      if LIsField then
      begin
        LField := FB.AddNode(nkAggregateField, NIL_NODE, FPos);
        FB.Adopt(LField, FB.AddNode(nkIdent, NIL_NODE, FPos));
        Next;
        Next;
        FB.Adopt(LField, ParseConstInitializer(True));
        FB.SetLast(LField, FPos - 1);
        FB.Adopt(Result, LField);
      end
      else if CurKind = tkLParen then
        // Nested aggregates are unambiguous in element position.
        FB.Adopt(Result, ParseConstInitializer(True))
      else
        FB.Adopt(Result, ParseExpression);
      if not (CurKind in [tkComma, tkSemicolon]) then
        Break;
      // 3.2.2: an array constant's elements are separated by `,`, a record
      // constant's fields by `;` - the other one is `E2029 ')' expected but
      // ';' found` at it (read on as the separator), and a `,` is followed
      // by an element: `(1, 2, )` is `E2029 Expression expected but ')'
      // found` at the `)`. A record's `(A: 1; B: 2;)` compiles (dcc64 37.0).
      LComma := CurKind = tkComma;
      if LComma = LIsField then
        ErrorFound('")"');
      Next;
      if LComma and (CurKind = tkRParen) then
        ErrorFound('expression');
    end;
    Expect(tkRParen, '")"');
    FB.SetLast(Result, FPos - 1);
  end
  else
    Result := ParseExpression;
  finally
    LeaveGuard;
  end;
end;

function TPasParser.ParseTypeSection(AHeadless: Boolean): Integer;
var
  LDecl, LGen, LAttrs, LTypeOf: Integer;
  LHasEq, LRefused: Boolean;
begin
  // 2.x: type name<...> = [type] TypeExpr | type of TypeRef; ...
  Result := FB.AddNode(nkTypeSec, NIL_NODE, FPos);
  if not AHeadless then
  begin
    Next; // type
    EmptySectionCheck;
  end;
  while CurKind in [tkIdentifier, tkLBracket] do
  begin
    if IsVisibilityWord then
      Break;
    // A group before something that is no declaration of this section is
    // the next member's (F7): the section ends before it.
    if (CurKind = tkLBracket) and not AttrsAnnotateDecl then
      Break;
    LAttrs := ParseAttrGroups;
    if CurKind <> tkIdentifier then
    begin
      if LAttrs <> NIL_NODE then
        FB.Adopt(Result, LAttrs);
      Break;
    end;
    LDecl := FB.AddNode(nkTypeDecl, NIL_NODE, FPos);
    if LAttrs <> NIL_NODE then
      FB.Adopt(LDecl, LAttrs);
    FB.Adopt(LDecl, FB.AddNode(nkIdent, NIL_NODE, FPos));
    Next;
    LGen := ParseGenericParamsOpt;
    if LGen <> NIL_NODE then
      FB.Adopt(LDecl, LGen);
    // Recovery, see AtDeclHead: a declaration cut short before its `=` or
    // its type is closed as it is and the cursor is left on what follows.
    LHasEq := Expect(tkEqual, '"="');
    // `TTmp: Integer;` - a declaration written as a variable's: the one
    // E2029 at the `:`, and dcc leaves the declaration there (spec 5, "An
    // error ends the construct"; dcc32 37.0, 2026-12-11). Read as a type
    // it was two more rows, one of them E1030 at the type's name.
    if not LHasEq and (CurKind = tkColon) then
    begin
      while not (CurKind in [tkSemicolon, tkEndOfFile, tkImplementation,
            tkInitialization, tkFinalization, tkBegin, tkType, tkVar,
            tkThreadvar, tkConst, tkResourcestring]) do
        Next;
      FB.SetLast(LDecl, FPos - 1);
      FB.Adopt(Result, LDecl);
      if CurKind = tkSemicolon then
        Next;
      Continue;
    end;
    if (not LHasEq and (AtDeclHead or AtSectionBoundary)) or
       (LHasEq and AtDeclHead([tkEqual, tkColon])) then
    begin
      if LHasEq then
        Error('type expected');   // the missing `=` case was reported above
      FB.SetLast(LDecl, FPos - 1);
      FB.Adopt(Result, LDecl);
      Continue;
    end;
    // `packed type of X`: `E2006 PACKED not allowed here` at `type`, the
    // metaclass read on (15.2.2; dcc64 37.0, 2026-12-15).
    if (CurKind = tkPacked) and (PeekKind(1) = tkType) and
       (PeekKind(2) = tkOf) then
    begin
      Next;
      ErrorCode('E2006', 'PACKED not allowed here', NIL_NODE);
    end;
    if (CurKind = tkType) and (PeekKind(1) = tkOf) then
    begin
      // `T = type of X` (15.2.2): an undocumented metaclass form, legal ONLY
      // as the whole right side of a type declaration (dcc rejects it in a
      // var declaration) and only over a type NAME - no generic args, no
      // `string`. A ClassOf node marked Aux = 1, so every consumer of a
      // class reference reads it as one. `type of interface` (any interface
      // type) has no target and so no child.
      LTypeOf := FB.AddNode(nkClassOf, NIL_NODE, FPos);
      FB.SetAux(LTypeOf, 1);
      Next;
      Next;
      if CurKind = tkInterface then
        Next
      else
      begin
        CheckClassOfTarget;
        FB.Adopt(LTypeOf, ParseTypeRef);
      end;
      FB.SetLast(LTypeOf, FPos - 1);
      FB.Adopt(LDecl, LTypeOf);
    end
    else
    begin
      if CurKind = tkType then
      begin
        // Distinct alias: T = type Base (2.5.1). Base is a TypeName (02
        // umbrella): `type 5`, `type (A, B)`, `type ^Integer`, `type array
        // of Byte`, `type class end` are `E2029 Identifier expected but X
        // found`; `string` and `file` are names here (dcc64 37.0,
        // 2026-12-11). The type is read on.
        FB.SetAux(LDecl, 1);
        Next;
        if not (CurKind in [tkIdentifier, tkString, tkFile]) then
          ErrorFound('identifier');
      end;
      // `TFn = function: T; stdcall;` - the run after the `;` is the
      // procedural type's (see ParseProcTypeExpr).
      FProcTail := True;
      FTypeDeclRhs := True;
      if FB.AuxOf(LDecl) = 1 then
        FTypeSlot := tsDistinct
      else
        FTypeSlot := tsDecl;
      try
        FB.Adopt(LDecl, ParseTypeExpr);
      finally
        FProcTail := False;
        FTypeDeclRhs := False;
      end;
    end;
    // 2.5.2: a type declaration whose right side ends in a type it names - a
    // pointer's target, an array's element, `class of T`, `type T` - takes
    // no hint: `P = ^Integer deprecated;` is `E2029 ';' expected but
    // identifier 'deprecated' found` at the hint (`var P: ^Integer
    // deprecated;`, `S = set of Byte deprecated;` compile; dcc64 37.0,
    // 2026-12-02). The hints are read on, and apply to nothing: a use of
    // the type is no W1000 (dcc64 37.0, 2026-12-15).
    LRefused := IsHintWord(FPos) and ((FB.AuxOf(LDecl) = 1) or
       ((FB.LastChild(LDecl) <> NIL_NODE) and (FB.Kind(FB.LastChild(LDecl))
       in [nkPointerType, nkArrayType, nkClassOf])));
    if LRefused then
      ErrorFound('";"');
    ParseHintsOpt(LDecl, LRefused);
    FB.SetLast(LDecl, FPos - 1);
    FB.Adopt(Result, LDecl);
    if not ExpectDeclEnd then
      SkipToDeclHead;
    if IsVisibilityWord then
      Break;
  end;
  FB.SetLast(Result, FPos - 1);
end;

function TPasParser.ParseConstSection(AHeadless: Boolean;
  AResource: Boolean): Integer;
var
  LDecl, LAttrs, LInit, LAfter: Integer;
  LHasType, LHasEq: Boolean;
begin
  // 3.2: const/resourcestring entries.
  Result := FB.AddNode(nkConstSec, NIL_NODE, FPos);
  // A resourcestring section is Aux 1 (3.2.3): its entries are strings
  // whatever their literal - `SComma = ','` is no Char - and the head word
  // a headless resume lacks, or a demoted model's lost text, cannot say so.
  if (not AHeadless and (CurKind = tkResourcestring)) or
     (AHeadless and AResource) then
    FB.SetAux(Result, 1);
  if not AHeadless then
  begin
    Next;
    EmptySectionCheck;
  end;
  while CurKind in [tkIdentifier, tkLBracket] do
  begin
    if IsVisibilityWord then
      Break;
    // See ParseTypeSection: a group that annotates no declaration here is
    // the next member's.
    if (CurKind = tkLBracket) and not AttrsAnnotateDecl then
      Break;
    LAttrs := ParseAttrGroups;
    if CurKind <> tkIdentifier then
    begin
      if LAttrs <> NIL_NODE then
        FB.Adopt(Result, LAttrs);
      Break;
    end;
    LDecl := FB.AddNode(nkConstDecl, NIL_NODE, FPos);
    if LAttrs <> NIL_NODE then
      FB.Adopt(LDecl, LAttrs);
    FB.Adopt(LDecl, FB.AddNode(nkIdent, NIL_NODE, FPos));
    Next;
    LHasType := CurKind = tkColon;
    // A resource string has no type: `R: string = 'a'` is `E2029 '='
    // expected but ':' found` (3.2.3; dcc64 37.0, 2026-12-15). The type
    // is read on.
    if LHasType and (FB.AuxOf(Result) = 1) then
      ErrorFound('"="');
    if LHasType then
    begin
      Next;
      if AtDeclHead([tkColon]) then
        Error('type expected')
      else
      begin
        // A typed procedural constant may carry its calling convention after
        // a `;`, before the initializer - `exec: procedure(); cdecl = nil;`
        // (an image library's plugin unit): the procedural type's run (see
        // ParseProcTypeExpr).
        FInitFollows := True;
        FEqEndsBound := True;
        FProcTail := True;
        FTypeSlot := tsConst;
        try
          FB.Adopt(LDecl, ParseTypeExpr);
        finally
          FInitFollows := False;
          FEqEndsBound := False;
          FProcTail := False;
        end;
      end;
    end;
    // Recovery, see AtDeclHead. After the `=`, `Name :` is always the next
    // declaration, but `Name =` only when Name starts a line: `B = S = 'abc';`
    // is a Boolean constant (an equality comparison is a constant
    // expression, dcc 37.0), and treating S as the next declaration dropped
    // the initializer - B typed as nothing and S was declared twice. The
    // typing state `C3 =` above `C2 = 2;` keeps its recovery.
    LHasEq := Expect(tkEqual, '"="');
    if (not LHasEq and (AtDeclHead or AtSectionBoundary)) or
       (LHasEq and (AtDeclHead([tkColon]) or
        (AtDeclHead([tkEqual]) and TokenStartsLine(FPos)))) then
    begin
      if LHasEq then
        Error('constant expected');
      FB.SetLast(LDecl, FPos - 1);
      FB.Adopt(Result, LDecl);
      Continue;
    end;
    LInit := ParseConstInitializer(LHasType);
    LAfter := FPos;
    FB.Adopt(LDecl, LInit);
    ParseHintsOpt(LDecl);
    FB.SetLast(LDecl, FPos - 1);
    FB.Adopt(Result, LDecl);
    if not ExpectInitEnd(LInit, LAfter) then
      SkipToDeclHead;
    if IsVisibilityWord then
      Break;
  end;
  FB.SetLast(Result, FPos - 1);
end;

function TPasParser.ParseVarSection(AClassVar: Boolean;
  AInStruct: Boolean): Integer;
var
  LDecl, LAttrs, LInit, LAfter: Integer;
  LHasColon, LMulti: Boolean;
  LSaidAt, LMark, LKeep, LDiag: Integer;
begin
  // 3.1: var/threadvar entries; also used for class var sections and for a
  // `var` section in a record or class body (AInStruct). Those two declare
  // FIELDS for dcc: no initializer can follow, and a subrange's upper bound
  // takes a `=` like a field's does (`class var F: False..1 = 1;` compiles,
  // dcc64 37.0) - see ParseTypeExpr.
  //
  // A `class var` section RUNS ON exactly like a `var` one: it ends at the
  // next visibility word, section keyword or member, not after its first
  // declaration. dcc-verified - in
  //   TR = record class var Q: Integer; A: Byte; end;
  // `TR.A := 2` compiles (so A is per-TYPE storage) and SizeOf(TR) is 0 (so
  // it is not an instance field). Ending the section early made A an ordinary
  // field: a wrong member kind, and a record one byte too large.
  Result := FB.AddNode(nkVarSec, NIL_NODE, FPos);
  if AClassVar then
    FB.SetAux(Result, 1)
  else if CurKind in [tkVar, tkThreadvar] then
  begin
    Next;
    // A struct's `var` may stand empty (dcc64 37.0, sa2-decl S5); a
    // unit's, a program's or a routine's may not.
    if not AInStruct then
      EmptySectionCheck;
  end;
  while CurKind in [tkIdentifier, tkLBracket] do
  begin
    LInit := NIL_NODE;
    LAfter := -1;
    if IsVisibilityWord then
      Break;
    // See ParseTypeSection: a group that annotates no declaration here is
    // the next member's.
    if (CurKind = tkLBracket) and not AttrsAnnotateDecl then
      Break;
    LAttrs := ParseAttrGroups;
    if CurKind <> tkIdentifier then
    begin
      if LAttrs <> NIL_NODE then
        FB.Adopt(Result, LAttrs);
      Break;
    end;
    LDecl := FB.AddNode(nkVarDecl, NIL_NODE, FPos);
    if LAttrs <> NIL_NODE then
      FB.Adopt(LDecl, LAttrs);
    FB.Adopt(LDecl, AddName);
    Next;
    LMulti := CurKind = tkComma;
    ParseMoreNames(LDecl, False, 'name expected');
    // Recovery, see AtDeclHead.
    LHasColon := Expect(tkColon, '":"');
    // A statement where a routine's declarations stand - `var A: Integer;
    // A := 1; end;`, the `begin` forgotten: dcc says the one `',' or ':'
    // expected` (or, before it, the E2004 of a redeclared name) and reads
    // nothing more of the routine; the next routine is checked as before
    // (spec 5, "An error ends the construct"; dcc32 37.0, 2026-12-11). Read
    // as declarations, the statements were six rows more.
    if not LHasColon and (FRoutineDecls > 0) and (FMemberBody = 0) and
       (CurKind in [tkAssign, tkLParen, tkDot, tkCaret]) then
    begin
      FLostDiag := -1;
      if AtReported then
      begin
        FDiags[FDiagCount - 1].Node := LDecl;
        FLostDiag := FDiagCount - 1;
      end;
      while not (CurKind in [tkProcedure, tkFunction, tkConstructor,
            tkDestructor, tkBegin, tkImplementation, tkInitialization,
            tkFinalization, tkEndOfFile]) and
            not ((CurKind = tkEnd) and (PeekKind(1) = tkDot)) and
            not ((CurKind = tkClass) and (PeekKind(1) in [tkProcedure,
            tkFunction, tkConstructor, tkDestructor])) do
        Next;
      FB.SetLast(LDecl, FPos - 1);
      FB.Adopt(Result, LDecl);
      FBodyLost := CurKind <> tkBegin;
      Break;
    end;
    if (not LHasColon and (AtDeclHead or AtSectionBoundary)) or
       (LHasColon and AtDeclHead([tkColon])) then
    begin
      if LHasColon then
        Error('type expected');
      FB.SetLast(LDecl, FPos - 1);
      FB.Adopt(Result, LDecl);
      Continue;
    end;
    // A procedural variable may take its directives after a `;`, and its
    // initializer after them: `P: procedure; cdecl = nil;` (see
    // ParseProcTypeExpr) - the initializer is this declaration's, as any.
    FInitFollows := True;
    FEqEndsBound := not (AClassVar or AInStruct);
    FProcTail := True;
    FTypeSlot := tsDecl;
    try
      FB.Adopt(LDecl, ParseTypeExpr);
    finally
      FInitFollows := False;
      FEqEndsBound := False;
      FProcTail := False;
    end;
    // Hints may sit BETWEEN the type and the initializer:
    // Default8087CW: Word platform = $033F;  (System.pas)
    ParseHintsOpt(LDecl);
    if IsWord('absolute') then
    begin
      // 3.1.4. The expression is an ALIAS, not an initial value, and the two
      // land in the same child slot - so without this mark nothing downstream
      // (nor a golden dump) can tell `absolute B` from `= B`.
      FB.SetAux(LDecl, 1);
      Next;
      FB.Adopt(LDecl, ParseExpression);
    end
    else if CurKind = tkEqual then
    begin
      // A struct's `var` / `class var` / `class threadvar` takes no
      // initializer: `class var X: Integer = 5` is `E2029 ';' expected
      // but '=' found` (a field's too; 3.1 / 11.x, dcc64 37.0, 2026-12-11).
      // Read on.
      if AClassVar or AInStruct then
        ErrorFound('";"');
      Next;
      // 3.1.2: a routine's local takes no initializer (`E2195 Cannot
      // initialize local variables`, several names too), a global one name
      // alone (`E2196 Cannot initialize multiple variables`) - said at the
      // value's first token, the value read on (dcc64 37.0, 2026-12-15).
      LSaidAt := -1;
      if not (AClassVar or AInStruct) and not AtReported then
      begin
        LSaidAt := FPos;
        if FRoutineDecls > 0 then
        begin
          ErrorAt(FPos, 'Cannot initialize local variables');
          FDiags[FDiagCount - 1].Code := 'E2195';
        end
        else if LMulti then
        begin
          ErrorAt(FPos, 'Cannot initialize multiple variables');
          FDiags[FDiagCount - 1].Code := 'E2196';
        end
        else
          LSaidAt := -1;
      end;
      LMark := FDiagCount;
      LInit := ParseConstInitializer(True);
      // The one row there: no value at all (`var V: Integer =` then
      // `begin`) is dcc's E2195 alone, not an `expression expected` too.
      if LSaidAt >= 0 then
      begin
        LKeep := LMark;
        for LDiag := LMark to FDiagCount - 1 do
          if FDiags[LDiag].VisIndex <> LSaidAt then
          begin
            FDiags[LKeep] := FDiags[LDiag];
            Inc(LKeep);
          end;
        FDiagCount := LKeep;
      end;
      LAfter := FPos;
      FB.Adopt(LDecl, LInit);
    end;
    ParseHintsOpt(LDecl);
    FB.SetLast(LDecl, FPos - 1);
    FB.Adopt(Result, LDecl);
    // In a struct body the last declaration may stop at the `end`, as a
    // field does: `class var F: Integer end` and `record var F: Integer end`
    // compile (dcc64 37.0).
    if (AClassVar or AInStruct) and (CurKind = tkEnd) then
      Break;
    if LInit <> NIL_NODE then
    begin
      if not ExpectInitEnd(LInit, LAfter) then
        SkipToDeclHead;
    end
    else if not ExpectDeclEnd then
      SkipToDeclHead;
  end;
  FB.SetLast(Result, FPos - 1);
end;

function TPasParser.ParseExportsClause: Integer;
var
  LItem, LValue, LStage: Integer;
begin
  // 1.1.3: exports Name [(params)] [index e] [name e] [resident], ...;
  Result := FB.AddNode(nkExportsClause, NIL_NODE, FPos);
  Next;
  repeat
    LItem := FB.AddNode(nkExportsItem, NIL_NODE, FPos);
    FB.Adopt(LItem, ParseQualifiedName);
    if CurKind = tkLParen then
      FB.Adopt(LItem, ParseParamList(tkRParen));
    // F14: dcc takes `index`, then `name`, then `resident`, each once and in
    // that order only (E2029 otherwise, x-f14 X05 X08 X10-X13). A value
    // carries nfExtIndex / nfExtName - the word stands right before it -
    // and `resident` (no value) is nfResident on the item. Out of order or
    // repeated is a parse diagnostic, flagged all the same.
    LStage := 0;
    while IsWord('index') or IsWord('name') or IsWord('resident') do
    begin
      if IsWord('index') then
      begin
        if LStage > 0 then
          Error('`index` must come first and once in an exports item');
        LStage := 1;
        Next;
        LValue := ParseExpression;
        FB.AddFlag(LValue, nfExtIndex);
        FB.Adopt(LItem, LValue);
      end
      else if IsWord('name') then
      begin
        if LStage > 1 then
          Error('`name` must come once, before `resident`, in an exports item');
        LStage := 2;
        Next;
        LValue := ParseExpression;
        FB.AddFlag(LValue, nfExtName);
        FB.Adopt(LItem, LValue);
      end
      else
      begin
        if LStage > 2 then
          Error('`resident` twice in an exports item');
        LStage := 3;
        FB.AddFlag(LItem, nfResident);
        Next;
      end;
    end;
    FB.SetLast(LItem, FPos - 1);
    FB.Adopt(Result, LItem);
    if CurKind = tkComma then
      Next
    else
      Break;
  until False;
  Expect(tkSemicolon, '";"');
  FB.SetLast(Result, FPos - 1);
end;

procedure TPasParser.ParseDeclSections(AParent: Integer; AAllowBodies: Boolean;
  const ATerminators: array of TPasTokenKind);
var
  LNode: Integer;
  LResume: TPasTokenKind;   // the section kind a stray declaration resumes
begin
  LResume := tkType;
  while not (AtAny(ATerminators) or (CurKind = tkEndOfFile) or FBodyLost) do
    case CurKind of
      tkType:
        begin
          LResume := tkType;
          FB.Adopt(AParent, ParseTypeSection);
        end;
      tkConst, tkResourcestring:
        begin
          LResume := CurKind;
          FB.Adopt(AParent, ParseConstSection);
        end;
      tkVar, tkThreadvar:
        begin
          // Spec 3.1.5: a `threadvar` section in a routine is E2189; the
          // section is read as a `var` one all the same.
          if (CurKind = tkThreadvar) and (FB.Kind(AParent) = nkRoutineBody) then
            ErrorCode('E2189',
              'Thread local variables cannot be local to a function',
              NIL_NODE);
          LResume := tkVar;
          FB.Adopt(AParent, ParseVarSection(False));
        end;
      tkIdentifier:
        // A declaration head with no section keyword in front of it: the
        // text between the keyword and here was a declaration cut short (a
        // bare `function` above `TRecno = ...`). The section RESUMES - as the
        // kind last seen, or as what the head's shape says - instead of
        // every following token going down as "declaration expected" until
        // the next keyword, which lost the rest of the section.
        if AtDeclHead then
        begin
          ErrorFound('declaration');
          if PeekKind(1) in [tkColon, tkComma] then
          begin
            if LResume in [tkConst, tkResourcestring] then
              FB.Adopt(AParent, ParseConstSection(True,
                LResume = tkResourcestring))
            else
              FB.Adopt(AParent, ParseVarSection(False));
          end
          else if LResume in [tkConst, tkResourcestring] then
            FB.Adopt(AParent, ParseConstSection(True,
              LResume = tkResourcestring))
          else
            FB.Adopt(AParent, ParseTypeSection(True));
        end
        else
        begin
          ErrorFound('declaration');
          if not SkipAnonDecls then
            Next;
        end;
      tkLabel:
        begin
          LNode := FB.AddNode(nkLabelSec, NIL_NODE, FPos);
          Next;
          // 5.6.4: one label or more, separated by `,`: `label A, ;` and
          // `label ;` are `E2029 Identifier or number expected`, `label A
          // B;` `',' or ';' expected but identifier found` at B, which is
          // read on as the next label (dcc64 37.0).
          if not (CurKind in [tkIdentifier, tkIntLiteral]) then
            ErrorFound('identifier or number');
          while CurKind in [tkIdentifier, tkIntLiteral] do
          begin
            // 5.6.4: each identifier label DECLARES a name in the enclosing
            // routine's scope - emit a node so the resolver can declare it
            // (skLabel) and the `Foo:` / `goto Foo` references bind to it.
            // Numeric labels declare no name: an nkIntLit leaf (F16).
            if CurKind = tkIdentifier then
            begin
              if not LabelRepeatAfterGap(FB.FirstTokenOf(LNode)) then
                FB.Adopt(LNode, FB.AddNode(nkIdent, NIL_NODE, FPos));
            end
            else
              FB.Adopt(LNode, FB.AddNode(nkIntLit, NIL_NODE, FPos));
            Next;
            if CurKind = tkComma then
            begin
              Next;
              if not (CurKind in [tkIdentifier, tkIntLiteral]) then
                ErrorFound('identifier or number');
            end
            else if CurKind in [tkIdentifier, tkIntLiteral] then
              ErrorFound('"," or ";"');
          end;
          Expect(tkSemicolon, '";"');
          FB.SetLast(LNode, FPos - 1);
          FB.Adopt(AParent, LNode);
        end;
      tkExports:
        begin
          // Spec 1.1.3: `exports` stands at the global level only - in a
          // routine it is E2191, the clause kept in the tree.
          if FB.Kind(AParent) = nkRoutineBody then
            ErrorCode('E2191', 'EXPORTS allowed only at global scope',
              NIL_NODE);
          FB.Adopt(AParent, ParseExportsClause);
        end;
      tkProcedure, tkFunction, tkConstructor, tkDestructor:
        FB.Adopt(AParent, ParseRoutine(False, AAllowBodies));
      tkClass:
        // Implementation of class methods: class procedure TFoo.Bar; ...
        if PeekKind(1) in [tkProcedure, tkFunction, tkConstructor,
          tkDestructor] then
        begin
          Next;
          FB.Adopt(AParent, ParseRoutine(True, AAllowBodies));
        end
        else if AtClassOperator then
        begin
          Next;
          FB.Adopt(AParent, ParseRoutine(True, AAllowBodies));
        end
        else
        begin
          Error('declaration expected');
          Next;
        end;
      tkLBracket:
        begin
          LNode := ParseAttrGroups;
          if LNode <> NIL_NODE then
            FB.Adopt(AParent, LNode);
        end;
      tkSemicolon:
        begin
          StraySemicolon('declaration');
          SkipAnonDecls;
        end;
      tkUses:
        begin
          // A second `uses`, or one after a declaration (1.2.1): dcc reports
          // the word once and skips the clause through its `;` - its units
          // are not used (`uses NoSuch;` there is no F1026, a name of a unit
          // it lists is E2003). Reported token by token it was four E2029 on
          // one line (spec audit g1 TwoUses, UsesLate).
          ErrorFound('declaration');
          Next;
          while not (CurKind in SECTION_WORDS + [tkSemicolon, tkEndOfFile,
            tkBegin, tkType, tkConst, tkResourcestring, tkVar, tkThreadvar,
            tkProcedure, tkFunction, tkConstructor, tkDestructor, tkUses]) do
            Next;
          if CurKind = tkSemicolon then
            Next;
        end;
    else
      ErrorFound('declaration');
      if not SkipAnonDecls then
        Next;
    end;
end;

{ Junk before the module's header - a character typed on line 1, the text of
  a header comment whose opening brace was deleted - left a tree with a bare
  nkError root, and every importer reported its names undeclared (audit
  A1-05). A bounded scan for the header after it: a head word followed by a
  (dotted) name and then `;`, `(` (program parameters) or a hint, so a
  `program` in the prose of a comment is not taken. Found, the junk is one
  diagnostic and the parse starts at the header; the junk stays the root's
  own tokens. Not found, the dispatch below reports the file as before. }
{ What follows a program's or library's heading, to the final `end.`: the
  `uses` clause, the declarations, the main block. One reading for the
  module with a heading and the one without (1.1.1). }
function TPasParser.HasFinalEnd: Boolean;
var
  LIdx: Integer;
begin
  // An `end` with a `.` right after it, anywhere from the cursor on.
  for LIdx := FPos to FLast - 1 do
    if (VisKind(LIdx) = tkEnd) and (VisKind(LIdx + 1) = tkDot) then
      Exit(True);
  Result := False;
end;

{ A `uses` clause after a stray `;` - `program M; ;`, `interface ;`,
  `implementation ;` - is skipped by dcc's recovery: its units are neither
  loaded nor reported (`uses SysUtils, Nope;` there is the E2029 alone, and
  IntToStr is then undeclared; spec B.3, dcc64 37.0, 2026-12-11). True when
  it skipped one; no node is built. }
function TPasParser.SkipStrayUses(AStray: Boolean): Boolean;
begin
  Result := AStray and (CurKind = tkUses);
  if not Result then
    Exit;
  while (FPos < FLast) and not (CurKind in [tkSemicolon, tkBegin]) do
    Next;
  if CurKind = tkSemicolon then
    Next;
end;

procedure TPasParser.ParseProgramBody(ARoot: Integer);
var
  LSec: Integer;
  LStray: Boolean;
begin
  LStray := CurKind = tkSemicolon;
  while CurKind = tkSemicolon do
    StraySemicolon('declaration');
  if not SkipStrayUses(LStray) and (CurKind = tkUses) then
    FB.Adopt(ARoot, ParseUsesClause);
  // A library may end with a bare `end.` - no main begin-block
  // (DUnit's testXpgenLib.dpr: exports ...; end.)
  repeat
    ParseDeclSections(ARoot, True, [tkBegin, tkEnd]);
  until not SkipStrayEnd;
  if CurKind = tkBegin then
  begin
    LSec := FB.AddNode(nkBlock, NIL_NODE, FPos);
    Next;
    repeat
      ParseBlockUntil(LSec, [tkEnd]);
    until not SkipStrayEnd;
    FB.SetLast(LSec, FPos - 1);
    FB.Adopt(ARoot, LSec);
  end;
  Expect(tkEnd, '"end"');
  Expect(tkDot, '"."');
end;

procedure TPasParser.SkipToModuleHead;
const
  SCAN_LIMIT = 4096;
var
  LIdx, LName, LEnd: Integer;
  LKind: TPasTokenKind;
begin
  if (CurKind in [tkUnit, tkProgram, tkLibrary]) or IsWord('package') then
    Exit;
  LEnd := FPos + SCAN_LIMIT;
  if LEnd > FLast - 1 then
    LEnd := FLast - 1;
  for LIdx := FPos + 1 to LEnd do
  begin
    LKind := VisKind(LIdx);
    if not ((LKind in [tkUnit, tkProgram, tkLibrary]) or ((LKind = tkIdentifier)
       and SameText(FSrc.VisibleText(LIdx), 'package'))) then
      Continue;
    LName := LIdx + 1;
    if VisKind(LName) <> tkIdentifier then
      Continue;
    while (LName + 2 <= FLast) and (VisKind(LName + 1) = tkDot)
      and (VisKind(LName + 2) = tkIdentifier) do
      Inc(LName, 2);
    if (LName + 1 <= FLast) and
       ((VisKind(LName + 1) in [tkSemicolon, tkLParen]) or
        IsHintWord(LName + 1)) then
    begin
      Error('unit, program, library or package expected');
      FPos := LIdx;
      Exit;
    end;
  end;
end;

class function TPasParser.ParseFile(const ASource: TPasPreprocessed;
  out ADiags: TArray<TPasParseDiag>; AInterfaceOnly: Boolean;
  AScratch: TPasNodeScratch): TPasTree;
begin
  if AInterfaceOnly then
    Result := ParseFile(ASource, ADiags, pmInterface, AScratch)
  else
    Result := ParseFile(ASource, ADiags, pmFull, AScratch);
end;

class function TPasParser.ParseFile(const ASource: TPasPreprocessed;
  out ADiags: TArray<TPasParseDiag>; AMode: TPasParseMode;
  AScratch: TPasNodeScratch): TPasTree;
var
  LP: TPasParser;
  LRoot, LSec: Integer;
  LIsBegin, LStopEarly, LIsRequires, LStray: Boolean;
begin
  // Every mode but pmFull stops early; the implementation's `uses` clause
  // is the one part pmInterfaceAndImplUses reads past the interface.
  LStopEarly := AMode <> pmFull;
  LP := Start(ASource, AScratch);
  LP.SkipToModuleHead;
  case LP.CurKind of
    tkUnit:
      begin
        LRoot := LP.FB.AddNode(nkUnit, NIL_NODE, 0);
        LP.Next;
        LP.FB.Adopt(LRoot, LP.ParseQualifiedName);
        LP.ParseHintsOpt(LRoot);
        LP.Expect(tkSemicolon, '";"');
        // interface section
        LSec := LP.FB.AddNode(nkInterfaceSec, NIL_NODE, LP.FPos);
        LP.Expect(tkInterface, '"interface"');
        LStray := LP.CurKind = tkSemicolon;
        while LP.CurKind = tkSemicolon do
          LP.StraySemicolon('declaration');
        if not LP.SkipStrayUses(LStray) and (LP.CurKind = tkUses) then
          LP.FB.Adopt(LSec, LP.ParseUsesClause(True));
        LP.ParseDeclSections(LSec, False, [tkImplementation]);
        LP.FB.SetLast(LSec, LP.FPos - 1);
        LP.FB.Adopt(LRoot, LSec);
        // In interface-only mode we stop here: the implementation/init/final/
        // end. are left unparsed. Everything added above is byte-identical to
        // a full parse (append-only builder), so a later full reparse keeps
        // the same interface node indices and symbol ids (the prefix
        // invariant the async snapshot swap depends on).
        // pmInterfaceAndImplUses: the implementation section's node and its
        // `uses` clause, built exactly as the full parse below builds them
        // (the same nodes in the same order), then stop.
        if (AMode = pmInterfaceAndImplUses) and
           (LP.CurKind = tkImplementation) then
        begin
          LSec := LP.FB.AddNode(nkImplementationSec, NIL_NODE, LP.FPos);
          LP.Expect(tkImplementation, '"implementation"');
          LStray := LP.CurKind = tkSemicolon;
          while LP.CurKind = tkSemicolon do
            LP.StraySemicolon('declaration');
          if not LP.SkipStrayUses(LStray) and (LP.CurKind = tkUses) then
            LP.FB.Adopt(LSec, LP.ParseUsesClause(True));
          LP.FB.SetLast(LSec, LP.FPos - 1);
          LP.FB.Adopt(LRoot, LSec);
        end;
        if not LStopEarly then
        begin
          // implementation section
          LSec := LP.FB.AddNode(nkImplementationSec, NIL_NODE, LP.FPos);
          LP.Expect(tkImplementation, '"implementation"');
          LStray := LP.CurKind = tkSemicolon;
          while LP.CurKind = tkSemicolon do
            LP.StraySemicolon('declaration');
          if not LP.SkipStrayUses(LStray) and (LP.CurKind = tkUses) then
            LP.FB.Adopt(LSec, LP.ParseUsesClause(True));
          repeat
            LP.ParseDeclSections(LSec, True,
              [tkInitialization, tkFinalization, tkBegin, tkEnd]);
          until not LP.SkipStrayEnd;
          LP.FB.SetLast(LSec, LP.FPos - 1);
          LP.FB.Adopt(LRoot, LSec);
          // initialization / finalization (or legacy begin-as-init)
          if LP.CurKind in [tkInitialization, tkBegin] then
          begin
            LSec := LP.FB.AddNode(nkInitSec, NIL_NODE, LP.FPos);
            LIsBegin := LP.CurKind = tkBegin;
            LP.Next;
            repeat
              LP.ParseBlockUntil(LSec, [tkFinalization, tkEnd]);
            until not LP.SkipStrayEnd;
            LP.FB.SetLast(LSec, LP.FPos - 1);
            LP.FB.Adopt(LRoot, LSec);
            // A legacy `begin` has no finalization part (dcc: E2029 'END'
            // expected); the section is still read, as written.
            if LIsBegin and (LP.CurKind = tkFinalization) then
              LP.Error('"end" expected, found "finalization"');
          end;
          if LP.CurKind = tkFinalization then
          begin
            // No `finalization` without `initialization` (1.2.1; dcc64
            // 37.0, spec audit g1 FinOnly: `Declaration expected but
            // 'FINALIZATION' found`); the section is still read.
            if LP.FB.Kind(LP.FB.LastChild(LRoot)) <> nkInitSec then
              LP.Error('declaration expected, found "finalization"');
            LSec := LP.FB.AddNode(nkFinalSec, NIL_NODE, LP.FPos);
            LP.Next;
            repeat
              LP.ParseBlockUntil(LSec, [tkEnd]);
            until not LP.SkipStrayEnd;
            LP.FB.SetLast(LSec, LP.FPos - 1);
            LP.FB.Adopt(LRoot, LSec);
          end;
          LP.Expect(tkEnd, '"end"');
          LP.Expect(tkDot, '"."');
        end;
      end;
    tkProgram, tkLibrary:
      begin
        if LP.CurKind = tkProgram then
          LRoot := LP.FB.AddNode(nkProgram, NIL_NODE, 0)
        else
          LRoot := LP.FB.AddNode(nkLibrary, NIL_NODE, 0);
        LP.Next;
        // The name inside the heading is optional (1.1.1: `program;`,
        // `program (A);`, `library;` compile - dcc64 37.0): an nkMissing
        // stands where it would be, so the name stays the first child.
        if LP.CurKind = tkIdentifier then
          LP.FB.Adopt(LRoot, LP.ParseQualifiedName)
        else
          LP.FB.Adopt(LRoot, LP.FB.AddNode(nkMissing, NIL_NODE, LP.FPos));
        if LP.CurKind = tkLParen then
          LP.FB.Adopt(LRoot,
            LP.ParseProgramParams(LP.FB.Kind(LRoot) = nkLibrary));
        LP.Expect(tkSemicolon, '";"');
        LP.ParseProgramBody(LRoot);
      end;
    // The heading itself is optional (1.1.1): a file that starts at `uses`,
    // at a declaration, at `begin` or at the final `end` is a program with
    // no name (dcc64 37.0: `begin Writeln(1); end.` alone compiles, and so
    // does a file of `end.`; an `exports` clause, a `label` section and an
    // attribute's bracket start one too). Aux = 1 says the root has no
    // heading - no `program` word and no `;` of its own; the name is an
    // nkMissing as in `program;`.
    // Only a file that HAS its final `end.`: a fragment - an include file
    // opened on its own, a declaration being typed - stays the file with no
    // module it was (an nkError root), which is what a host reads "not a
    // module" from.
    tkUses, tkBegin, tkEnd, tkConst, tkVar, tkType, tkProcedure, tkFunction,
    tkLabel, tkResourcestring, tkThreadvar, tkExports, tkLBracket:
      if not LP.HasFinalEnd then
      begin
        LP.Error('unit, program, library or package expected');
        LRoot := LP.FB.AddNode(nkError, NIL_NODE, 0);
      end
      else
      begin
        LRoot := LP.FB.AddNode(nkProgram, NIL_NODE, 0);
        LP.FB.SetAux(LRoot, PROGRAM_NO_HEADING);
        LP.FB.Adopt(LRoot, LP.FB.AddNode(nkMissing, NIL_NODE, LP.FPos));
        LP.ParseProgramBody(LRoot);
      end;
  else
    if LP.IsWord('package') then
      begin
        // 'package' is a directive (B.4.2), not a reserved word. Its own token
        // index, not 0: a consumer that colours weak keywords marks the node's
        // FIRST token, and 0 only happens to be right while nothing may precede
        // the word.
        LRoot := LP.FB.AddNode(nkPackage, NIL_NODE, LP.FPos);
        LP.Next;
        LP.FB.Adopt(LRoot, LP.ParseQualifiedName);
        LP.Expect(tkSemicolon, '";"');
        repeat
          // Stray text between the clauses (`ff` typed after the directives,
          // a clause's item list cut short): dcc stops there with E2029; an
          // editor's parse reports the same once, keeps the run as one nkError
          // child, and goes on with the clauses after it - until 2026-10-24 the
          // whole package from that token on was one nkError, and an outline,
          // a Structure pane or a unit list of the broken file was empty.
          if not (LP.IsWord('requires') or LP.IsWord('contains') or
             (LP.CurKind in [tkEnd, tkEndOfFile])) then
          begin
            LP.Error('"end" expected');
            LSec := LP.FB.AddNode(nkError, NIL_NODE, LP.FPos);
            while not (LP.IsWord('requires') or LP.IsWord('contains') or
               (LP.CurKind in [tkEnd, tkEndOfFile])) and (LP.FPos < LP.FLast) do
              LP.Next;
            LP.FB.SetLast(LSec, LP.FPos - 1);
            LP.FB.Adopt(LRoot, LSec);
          end;
          if not (LP.IsWord('requires') or LP.IsWord('contains')) then
            Break;
          // A real uses clause, read by ParseUsesClause (its recovery
          // included: a missing comma, `UA in 'UA.pas'` and `UB in 'UB.pas'`
          // on the next line, keeps UB), so the semantic layer can walk a
          // package's contains-graph like a program's uses-graph. Aux = 1
          // marks `requires` (references to PACKAGES, not units).
          LIsRequires := LP.IsWord('requires');
          LSec := LP.ParseUsesClause;
          if LIsRequires then
            LP.FB.SetAux(LSec, 1);
          LP.FB.Adopt(LRoot, LSec);
        until False;
        LP.Expect(tkEnd, '"end"');
        LP.Expect(tkDot, '"."');
      end
    else
    begin
      LP.Error('unit, program, library or package expected');
      LRoot := LP.FB.AddNode(nkError, NIL_NODE, 0);
    end;
  end;
  // F8: the root spans the file. A parse that stopped short of the
  // module's `end.` - no header, a clause cut short, an `end` with text
  // after it - leaves the rest to one nkError child (the root's own tokens
  // when the root is the error). Text after a real `end.` is dcc's to
  // ignore and stays as it was: the root takes its first token only.
  // A unit's interface-only parse stops on purpose (anything else ignores
  // the flag, and must: the two parses are then one tree).
  if not (LStopEarly and (LP.FB.Kind(LRoot) = nkUnit)) and
     (LP.FPos < LP.FLast) and not ((LP.FPos >= 2) and
     (LP.VisKind(LP.FPos - 1) = tkDot) and
     (LP.VisKind(LP.FPos - 2) = tkEnd)) then
  begin
    if LP.FB.Kind(LRoot) <> nkError then
    begin
      LSec := LP.FB.AddNode(nkError, NIL_NODE, LP.FPos);
      LP.FB.SetLast(LSec, LP.FLast - 1);
      LP.FB.Adopt(LRoot, LSec);
    end;
    LP.FPos := LP.FLast;
  end;
  LP.FB.SetLast(LRoot, LP.FPos);
  Result := LP.Finish(ADiags);
end;

class function TPasParser.Start(const ASource: TPasPreprocessed;
  AScratch: TPasNodeScratch): TPasParser;
begin
  Result := Default(TPasParser);
  Result.FSrc := ASource;
  Result.FLast := High(ASource.Visible);
  Result.FFuel := Int64(Length(ASource.Visible)) * 200 + 10000;
  Result.FB.Init(Length(ASource.Visible) * 3 div 4 + 64, AScratch);
  Result.FArgItemStart := -1;
  Result.FCutStop := -1;
  Result.FMaxNesting := PasMaxNesting;
end;

function TPasParser.Finish(out ADiags: TArray<TPasParseDiag>): TPasTree;
begin
  SetLength(FDiags, FDiagCount);
  ADiags := FDiags;
  Result := FB.Build(FSrc);
end;

class function TPasParser.ParseStatements(const ASource: TPasPreprocessed;
  out ADiags: TArray<TPasParseDiag>): TPasTree;
var
  LParser: TPasParser;
  LRoot, LRest: Integer;
begin
  LParser := Start(ASource);
  LRoot := LParser.FB.AddNode(nkBlock, NIL_NODE, 0);
  LParser.ParseBlockUntil(LRoot, [tkEndOfFile]);
  // The root spans the text, as ParseFile's does (F8): a list that stopped
  // short - at a section word, `raise implementation E;` - leaves the rest
  // to one nkError child, reported at its first token unless a diagnostic
  // stands there already (`implementation try` had none).
  if LParser.FPos < LParser.FLast then
  begin
    if (LParser.FDiagCount = 0) or
       (LParser.FDiags[LParser.FDiagCount - 1].VisIndex <> LParser.FPos) then
      LParser.ErrorFound('statement');
    LRest := LParser.FB.AddNode(nkError, NIL_NODE, LParser.FPos);
    LParser.FB.SetLast(LRest, LParser.FLast - 1);
    LParser.FB.Adopt(LRoot, LRest);
    LParser.FPos := LParser.FLast;
  end;
  LParser.FB.SetLast(LRoot, LParser.FPos);
  Result := LParser.Finish(ADiags);
end;

class function TPasParser.ParseExpressionText(const AText: string;
  out ARoot: Integer; out ADiags: TArray<TPasParseDiag>): TPasTree;
var
  LParser: TPasParser;
  LStream: TPasTokenStream;
  LPre: TPasPreprocessed;
  LVisible: TArray<TPasVisibleToken>;
  LIdx, LCount: Integer;
begin
  // The same wrapping ProcessText does, minus everything a bare expression
  // cannot contain (directives, includes, conditional state): one file,
  // every non-trivia token visible, the lexer's own EOF as the sentinel.
  LStream := TPasLexer.TokenizeExpression(AText);
  LPre := Default(TPasPreprocessed);
  LPre.FileNames := ['$expr'];
  LPre.Files := [LStream];
  SetLength(LPre.Skipped, 1);
  SetLength(LVisible, Length(LStream.Tokens));
  LCount := 0;
  for LIdx := 0 to High(LStream.Tokens) do
    if (LStream.Tokens[LIdx].Kind = tkEndOfFile) or
       not IsTrivia(LStream.Tokens[LIdx].Kind) then
    begin
      LVisible[LCount].FileId := 0;
      LVisible[LCount].TokenIndex := LIdx;
      Inc(LCount);
    end;
  SetLength(LVisible, LCount);
  LPre.Visible := LVisible;

  LParser := Start(LPre);
  // No height limit: a $IF expression is evaluated and read by loops over
  // its left spine (PasTree.CondEval), never walked by the analysis, and
  // the compiler takes a 5,000-operand chain there.
  LParser.FMaxNesting := MaxInt;
  ARoot := LParser.ParseExpression;
  Result := LParser.Finish(ADiags);
end;

end.
