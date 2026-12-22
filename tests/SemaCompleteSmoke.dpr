program SemaCompleteSmoke;

{ Caret-primitive smoke tests for code completion (stage A): given a source
  with a `|` caret marker, TPasCompletion.CaretAt must classify the position
  (prefix / after-dot / fresh / none), anchor it to the right token and node,
  find the scope in effect, and expose the member-access base for a dot.
  Mirrors SemaSmoke's harness: one fixture analyzed, several Ok() asserts
  against it. The caret cases deliberately include the parser-recovery
  shapes the plan calls traps: `Foo.` stealing the next line's identifier,
  carets in trivia, comments, strings and $IFDEF'd-out regions. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.IOUtils,
  System.Math,
  System.StrUtils,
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
  PasTree.Parser in '..\source\PasTree.Parser.pas',
  PasTree.Sema.Diagnostics in '..\source\PasTree.Sema.Diagnostics.pas',
  PasTree.Sema.Model in '..\source\PasTree.Sema.Model.pas',
  PasTree.Sema.Builtins in '..\source\PasTree.Sema.Builtins.pas',
  PasTree.Sema.Resolver in '..\source\PasTree.Sema.Resolver.pas',
  PasTree.Sema.Project in '..\source\PasTree.Sema.Project.pas',
  PasTree.Sema.Complete in '..\source\PasTree.Sema.Complete.pas',
  PasTree.TestKit in 'PasTree.TestKit.pas';

var
  GSM: TPasSourceManager;
  GDefines: TPasDefines;
  GPP: TPasPreprocessor;
  GCounter: TPasSuiteCounter;
  GModel: TPasSemaModel;
  GTree: TPasTree;
  GComp: TPasCompletion;
  GInfo: TPasCaretInfo;
  GHit: Boolean;
  // stage C: the mini-project the bridged collection cases run against
  GProj: TPasSemaProject;
  GProjMid: Integer;
  GCtx: TPasComplContext;
  GItems: TArray<TPasComplItem>;
  // sec. 8: signature help
  GCall: TPasCallInfo;

{ Parses/analyzes ASource with its single `|` caret marker STRIPPED, then runs
  CaretAt at the marker's (line, col). The marker means "the caret is here";
  what the analysis sees never contains it. }
procedure CaretCase(const ASource: string);
var
  LAt, LIdx, LLine, LCol: Integer;
  LClean: string;
  LPre: TPasPreprocessed;
  LDiags: TArray<TPasParseDiag>;
begin
  LAt := Pos('|', ASource);
  if LAt = 0 then
    raise Exception.Create('caret case has no | marker');
  LClean := StringReplace(ASource, '|', '', []);
  LLine := 1;
  LCol := LAt;
  for LIdx := 1 to LAt - 1 do
    if ASource[LIdx] = #10 then
    begin
      Inc(LLine);
      LCol := LAt - LIdx;
    end;

  GComp.Free;
  GComp := nil;
  GModel.Free;
  LClean := TPasCompletion.CaretSource(LClean, LLine, LCol);
  LPre := GPP.ProcessText('test.pas', LClean);
  GTree := TPasParser.ParseFile(LPre, LDiags);
  GModel := TPasSemaResolver.Analyze(GTree);
  GComp := TPasCompletion.Create(GModel);
  GHit := GComp.CaretAt(LLine, LCol, GInfo);
end;

// The scope chain at the caret resolves ANameLower (the assertion that the
// caret landed in the RIGHT scope, not merely in some scope).
function ScopeSees(const ANameLower: string): Boolean;
begin
  Result := (GInfo.Scope <> NIL_SCOPE) and
    (GModel.ResolveAt(GInfo.Scope, ANameLower, -1) <> NIL_SYM);
end;

function DotBaseText: string;
begin
  if GInfo.DotBase = NIL_NODE then
    Result := ''
  else
    Result := GTree.NodeText(GInfo.DotBase);
end;

function StructName: string;
var
  LSym: Integer;
begin
  LSym := GComp.EnclosingStructSym(GInfo.Scope);
  if LSym = NIL_SYM then
    Result := ''
  else
    Result := GModel.Symbols[LSym].Name;
end;

{ Like CaretCase, but BRIDGED: the overlay is parsed against the mini-project
  built in the main block (GProj/GProjMid), and the whole CompleteAt pipeline
  runs - context classification plus candidate collection. }
{ AVirtual: the caret stands that many columns right of the marker, past the
  line's end - an editor's virtual space, the blanks it does not keep. }
procedure ProjCase(const ASource: string; AVirtual: Integer = 0);
var
  LAt, LIdx, LLine, LCol: Integer;
  LClean: string;
  LPre: TPasPreprocessed;
  LDiags: TArray<TPasParseDiag>;
begin
  LAt := Pos('|', ASource);
  if LAt = 0 then
    raise Exception.Create('proj case has no | marker');
  LClean := StringReplace(ASource, '|', '', []);
  LLine := 1;
  LCol := LAt;
  for LIdx := 1 to LAt - 1 do
    if ASource[LIdx] = #10 then
    begin
      Inc(LLine);
      LCol := LAt - LIdx;
    end;
  Inc(LCol, AVirtual);

  GComp.Free;
  GComp := nil;
  GModel.Free;
  LClean := TPasCompletion.CaretSource(LClean, LLine, LCol);
  LPre := GPP.ProcessText('mainu.pas', LClean);
  GTree := TPasParser.ParseFile(LPre, LDiags);
  GModel := TPasSemaResolver.Analyze(GTree);
  GComp := TPasCompletion.Create(GModel, GProj, GProjMid);
  GHit := GComp.CompleteAt(LLine, LCol, GInfo, GCtx, GItems);
end;

{ Like ProjCase, but runs CallAt at the marker - the sec. 8B signature-help
  primitive over the same bridged mini-project. }
procedure CallCase(const ASource: string);
var
  LAt, LIdx, LLine, LCol: Integer;
  LClean: string;
  LPre: TPasPreprocessed;
  LDiags: TArray<TPasParseDiag>;
begin
  LAt := Pos('|', ASource);
  if LAt = 0 then
    raise Exception.Create('call case has no | marker');
  LClean := StringReplace(ASource, '|', '', []);
  LLine := 1;
  LCol := LAt;
  for LIdx := 1 to LAt - 1 do
    if ASource[LIdx] = #10 then
    begin
      Inc(LLine);
      LCol := LAt - LIdx;
    end;

  GComp.Free;
  GComp := nil;
  GModel.Free;
  LPre := GPP.ProcessText('mainu.pas', LClean);
  GTree := TPasParser.ParseFile(LPre, LDiags);
  GModel := TPasSemaResolver.Analyze(GTree);
  GComp := TPasCompletion.Create(GModel, GProj, GProjMid);
  GHit := GComp.CallAt(LLine, LCol, GCall);
end;

// Number of CallAt targets carrying AName - the overload count, since
// CallAt reports each overload as its own target.
function TargetsNamed(const AName: string): Integer;
var
  LIdx: Integer;
begin
  Result := 0;
  for LIdx := 0 to High(GCall.Targets) do
    if SameText(GCall.Targets[LIdx].Name, AName) then
      Inc(Result);
end;

function TargetOf(const AName: string): TPasCallTarget;
var
  LIdx: Integer;
begin
  for LIdx := 0 to High(GCall.Targets) do
    if SameText(GCall.Targets[LIdx].Name, AName) then
      Exit(GCall.Targets[LIdx]);
  Result := Default(TPasCallTarget);
end;

function ItemNamed(const AName: string): TPasComplItem;
var
  LIdx: Integer;
begin
  for LIdx := 0 to High(GItems) do
    if SameText(GItems[LIdx].Name, AName) then
      Exit(GItems[LIdx]);
  Result := Default(TPasComplItem);
  Result.Sym := NIL_SYM;
end;

function Has(const AName: string): Boolean;
var
  LIdx: Integer;
begin
  for LIdx := 0 to High(GItems) do
    if SameText(GItems[LIdx].Name, AName) then
      Exit(True);
  Result := False;
end;

function BucketOf(const AName: string): TPasComplBucket;
var
  LIdx: Integer;
begin
  for LIdx := 0 to High(GItems) do
    if SameText(GItems[LIdx].Name, AName) then
      Exit(GItems[LIdx].Bucket);
  Result := cbKeyword;   // "not found" reads as the wrong bucket in a FAIL
end;

function OverloadsOf(const AName: string): Integer;
var
  LIdx: Integer;
begin
  for LIdx := 0 to High(GItems) do
    if SameText(GItems[LIdx].Name, AName) then
      Exit(GItems[LIdx].Overloads);
  Result := -1;
end;

const
  // One unit, reused by most carets: a record type with members, a global,
  // and a routine with a local of that type.
  FIXTURE_HEAD =
    'unit u;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TPoint = record'#10 +
    '    X, Y: Integer;'#10 +
    '  end;'#10 +
    'var'#10 +
    '  GTotal: Integer;'#10 +
    'implementation'#10 +
    'procedure P;'#10 +
    'var'#10 +
    '  Foo: TPoint;'#10 +
    'begin'#10;
  FIXTURE_TAIL =
    'end;'#10 +
    'end.'#10;

  // The mini-project (self-contained, no RTL on the path - deliberately, so
  // the suite stays a unit test: builtins remain seeds and TObject has no
  // real body to walk into).
  EXTA_UNIT =
    'unit exta;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TBase = class'#10 +
    '  private'#10 +
    '    FSecret: Integer;'#10 +
    '  protected'#10 +
    '    FProt: Integer;'#10 +
    '  public'#10 +
    '    constructor Create;'#10 +
    '    class function CF: Integer;'#10 +
    '    /// Public method of TBase.'#10 +
    '    procedure Pub;'#10 +
    '    procedure Over(A: Integer); overload;'#10 +
    '    procedure Over(A: string); overload;'#10 +
    '    property Prop: Integer read FProt;'#10 +
    '  end;'#10 +
    '  TExtGen<T> = class'#10 +
    '  public'#10 +
    '    procedure Put(AValue: T);'#10 +
    '    function Get: T;'#10 +
    '  end;'#10 +
    'procedure ExtProc;'#10 +
    'var'#10 +
    '  ExtVar: Integer;'#10 +
    'implementation'#10 +
    'constructor TBase.Create;'#10'begin'#10'end;'#10 +
    'class function TBase.CF: Integer;'#10'begin'#10'  Result := 0;'#10 +
    'end;'#10 +
    'procedure TBase.Pub;'#10'begin'#10'end;'#10 +
    'procedure TBase.Over(A: Integer);'#10'begin'#10'end;'#10 +
    'procedure TBase.Over(A: string);'#10'begin'#10'end;'#10 +
    'procedure TExtGen<T>.Put(AValue: T);'#10'begin'#10'end;'#10 +
    'function TExtGen<T>.Get: T;'#10'begin'#10'end;'#10 +
    'procedure ExtProc;'#10'begin'#10'end;'#10 +
    'end.'#10;
  // Helpers for builtins, kept apart so that a member of a string or a Char
  // means one of these. The Char helper has no Substring: a Char-typed base
  // that finds Substring was typed as a string.
  EXTH_UNIT =
    'unit exth;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TStrH = record helper for string'#10 +
    '    function Substring(A, B: Integer): string;'#10 +
    '  end;'#10 +
    '  TChH = record helper for Char'#10 +
    '    function Twice(A: Integer): string;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'function TStrH.Substring(A, B: Integer): string;'#10'begin'#10'end;'#10 +
    'function TChH.Twice(A: Integer): string;'#10'begin'#10'end;'#10 +
    'end.'#10;
  // Untyped constants have no written type: theirs is the initializer's.
  HELPER_HEAD =                     // the case line is 13
    'unit mainu;'#10 +
    'interface'#10 +
    'uses exth;'#10 +
    'implementation'#10 +
    'procedure P;'#10 +
    'const'#10 +
    '  CStr = ''MORE-STUFF'';'#10 +
    '  CChar = ''x'';'#10 +
    '  CSum = ''AB'' + ''CD'';'#10 +
    '  CTyped: string = ''abc'';'#10 +
    'var S: string;'#10 +
    'begin'#10;
  PROJ_HEAD =                       // lines 1..21; the case line is 22
    'unit mainu;'#10 +
    'interface'#10 +
    'uses exta, exth;'#10 +
    'type'#10 +
    '  TMy = class(TBase)'#10 +
    '  public'#10 +
    '    procedure Own;'#10 +
    '  end;'#10 +
    '  TArr = array of TBase;'#10 +
    '  PBase = ^TBase;'#10 +
    'implementation'#10 +
    'var'#10 +
    '  ImplVar: Integer;'#10 +
    'procedure TMy.Own;'#10 +
    'var'#10 +
    '  B: TBase;'#10 +
    '  G: TExtGen<Integer>;'#10 +
    '  M: TMy;'#10 +
    '  Arr: TArr;'#10 +
    '  PB: PBase;'#10 +
    'begin'#10;
  MIX_HEAD =
    'unit mainu;'#10 +
    'interface'#10 +
    'implementation'#10 +
    'function Mix(A: Integer): string; overload; begin end;'#10 +
    'function Mix(A, B: Integer): string; overload; begin end;'#10 +
    'function Mix(A: Integer; const B: string): string; overload; begin end;'#10 +
    'function Mix(const A: string; B: Integer; C: Double): string; overload; begin end;'#10 +
    'function Mix(A: Double; B: Boolean): string; overload; begin end;'#10 +
    'procedure P;'#10 +
    'var S: string; I: Integer;'#10 +
    'begin'#10;
  MIXI_HEAD =                       // the overloads in the interface
    'unit mainu;'#10 +
    'interface'#10 +
    'function Mix(A: Integer): string; overload;'#10 +
    'function Mix(A, B: Integer): string; overload;'#10 +
    'function Mix(A: Integer; const B: string): string; overload;'#10 +
    'function Mix(const A: string; B: Integer; C: Double): string; overload;'#10 +
    'implementation'#10 +
    'function Mix(A: Integer): string; begin end;'#10 +
    'function Mix(A, B: Integer): string; begin end;'#10 +
    'function Mix(A: Integer; const B: string): string; begin end;'#10 +
    'function Mix(const A: string; B: Integer; C: Double): string; begin end;'#10 +
    'procedure P;'#10 +
    'var S: string; I: Integer;'#10 +
    'begin'#10;
  PROJ_TAIL =
    'end;'#10 +
    'end.'#10;

  // Audit B47: the overlay's type references - generic arity, anonymous
  // arrays, own-unit aliases, inline pointers, index counts, array
  // properties. A mini-project of its own: ext47 and plain47 each declare a
  // name at the arity the other lacks, and plain47 is imported LAST, so a
  // by-name lookup lands on the wrong one both ways (16.1.2).
  B47_EXT =
    'unit ext47;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TItem = class'#10 +
    '  public'#10 +
    '    ItemVal: Integer;'#10 +
    '  end;'#10 +
    '  TCell = record'#10 +
    '    CellVal: Integer;'#10 +
    '  end;'#10 +
    '  TExtArr = array of TCell;'#10 +
    '  TExtMat = array of TExtArr;'#10 +
    '  TExtSq = array[0..1, 0..1] of TCell;'#10 +
    '  TExtRec = record'#10 +
    '    ExtF: Integer;'#10 +
    '  end;'#10 +
    '  TOwner = class'#10 +
    '  private'#10 +
    '    function GetItem(I: Integer): TItem;'#10 +
    '  public'#10 +
    '    Cells: array of TCell;'#10 +
    '    CellPtr: ^TCell;'#10 +
    '    property Items[I: Integer]: TItem read GetItem; default;'#10 +
    '  end;'#10 +
    '  TBox<T> = class'#10 +
    '  public'#10 +
    '    BoxF: T;'#10 +
    '  end;'#10 +
    '  TBag = class'#10 +
    '  public'#10 +
    '    BagF: Integer;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'function TOwner.GetItem(I: Integer): TItem;'#10 +
    'begin'#10 +
    '  Result := nil;'#10 +
    'end;'#10 +
    'end.'#10;
  B47_PLAIN =
    'unit plain47;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TBox = class'#10 +
    '  public'#10 +
    '    PlainF: Integer;'#10 +
    '  end;'#10 +
    '  TBag<T> = class'#10 +
    '  public'#10 +
    '    GenBagF: T;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'end.'#10;
  B47_HEAD =
    'unit mainu;'#10 +
    'interface'#10 +
    'uses ext47, plain47;'#10 +
    'type'#10 +
    '  TRecArr = array of TCell;'#10 +
    '  TRecArrAlias = TRecArr;'#10 +
    '  TExtAlias = TExtArr;'#10 +
    '  TItems = array of TItem;'#10 +
    '  TItems2 = TItems;'#10 +
    '  TBoxes = TBox<TItem>;'#10 +
    '  PCell = ^TCell;'#10 +
    '  PCellAlias = PCell;'#10 +
    '  TNestOwner = class'#10 +
    '  type'#10 +
    '    TNested = record'#10 +
    '      NestF: Integer;'#10 +
    '    end;'#10 +
    '  public'#10 +
    '    procedure Run;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'procedure P(const Q: array of TCell);'#10 +
    'var'#10 +
    '  A: array of TCell;'#10 +
    '  M: array of array of TCell;'#10 +
    '  S2: array[0..1, 0..1] of TCell;'#10 +
    '  A1: TRecArrAlias;'#10 +
    '  A2: TExtAlias;'#10 +
    '  A6: TExtMat;'#10 +
    '  A7: TExtSq;'#10 +
    '  I2: TItems2;'#10 +
    '  P1: ^TCell;'#10 +
    '  P3: PCellAlias;'#10 +
    '  P4: ^TExtRec;'#10 +
    '  O: TOwner;'#10 +
    '  D: TBox<TItem>;'#10 +
    '  DB: TBoxes;'#10 +
    '  B2: TBag;'#10 +
    '  R: record X: TItem; end;'#10 +
    'begin'#10;

  // Audit B48: how an overlay symbol gets its type and its rows - the class
  // scope (inherited members from another unit included) before the unit,
  // the overlay's call targets, intrinsic results, redeclared properties,
  // for-in elements, the class side.
  B48_EXT =
    'unit ext48;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TRec48 = record'#10 +
    '    RecF: Integer;'#10 +
    '  end;'#10 +
    '  TItem48 = class'#10 +
    '  public'#10 +
    '    ItemF: Integer;'#10 +
    '  end;'#10 +
    '  TWrap48 = record'#10 +
    '    Inner: TItem48;'#10 +
    '  end;'#10 +
    '  TStrH48 = record helper for string'#10 +
    '    function Up: string;'#10 +
    '  end;'#10 +
    '  TChH48 = record helper for Char'#10 +
    '    function IsUp: Boolean;'#10 +
    '  end;'#10 +
    '  TBase48 = class'#10 +
    '  private'#10 +
    '    FBP: TRec48;'#10 +
    '  public'#10 +
    '    Canvas: TItem48;'#10 +
    '    Tag: Integer;'#10 +
    '    class function CF: Integer;'#10 +
    '    property BP: TRec48 read FBP;'#10 +
    '    property ext48: TItem48 read Canvas;'#10 +
    '    function GetObj: TItem48; overload;'#10 +
    '    function GetObj(I: Integer): TRec48; overload;'#10 +
    '    function Remove(I: Integer): TItem48; overload; virtual;'#10 +
    '  end;'#10 +
    '  TBase48Class = class of TBase48;'#10 +
    '  TEnum48 = class'#10 +
    '  public'#10 +
    '    function GetCurrent: TItem48;'#10 +
    '    function MoveNext: Boolean;'#10 +
    '    property Current: TItem48 read GetCurrent;'#10 +
    '  end;'#10 +
    '  TList48 = class'#10 +
    '  public'#10 +
    '    function GetEnumerator: TEnum48;'#10 +
    '  end;'#10 +
    '  TBox<T> = class'#10 +
    '  public'#10 +
    '    BoxF: T;'#10 +
    '  end;'#10 +
    '  TCol48 = class'#10 +
    '  public'#10 +
    '    constructor Create(AItem: Integer);'#10 +
    '  end;'#10 +
    '  TPlain48 = class'#10 +
    '  public'#10 +
    '    procedure PM(A: Integer); virtual;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'procedure TPlain48.PM(A: Integer);'#10'begin'#10'end;'#10 +
    'constructor TCol48.Create(AItem: Integer);'#10'begin'#10'end;'#10 +
    'function TStrH48.Up: string;'#10'begin'#10'end;'#10 +
    'function TChH48.IsUp: Boolean;'#10'begin'#10'end;'#10 +
    'class function TBase48.CF: Integer;'#10'begin'#10'end;'#10 +
    'function TBase48.GetObj: TItem48;'#10'begin'#10'end;'#10 +
    'function TBase48.GetObj(I: Integer): TRec48;'#10'begin'#10'end;'#10 +
    'function TBase48.Remove(I: Integer): TItem48;'#10'begin'#10'end;'#10 +
    'function TEnum48.GetCurrent: TItem48;'#10'begin'#10'end;'#10 +
    'function TEnum48.MoveNext: Boolean;'#10'begin'#10'end;'#10 +
    'function TList48.GetEnumerator: TEnum48;'#10'begin'#10'end;'#10 +
    'end.'#10;
  B48_HEAD =
    'unit mainu;'#10 +
    'interface'#10 +
    'uses ext48;'#10 +
    'type'#10 +
    '  TBox = class'#10 +
    '  public'#10 +
    '    OwnF: Integer;'#10 +
    '  end;'#10 +
    '  TPlain48<T> = class'#10 +
    '  end;'#10 +
    '  TUse = class(TPlain48)'#10 +
    '  public'#10 +
    '    procedure PM(A: Integer); override;'#10 +
    '    procedure Go;'#10 +
    '  end;'#10 +
    '  TKid = class(TBase48)'#10 +
    '  public'#10 +
    '    property BP;'#10 +
    '    procedure Remove(const S: string); reintroduce; overload;'#10 +
    '    procedure M;'#10 +
    '    class procedure CM;'#10 +
    '  end;'#10 +
    'var'#10 +
    '  Tag: string;'#10 +
    '  Canvas: TRec48;'#10 +
    'function Pick: TItem48; overload;'#10 +
    'function Pick(I: Integer): TRec48; overload;'#10 +
    'implementation'#10 +
    'function Pick: TItem48;'#10'begin'#10'end;'#10 +
    'function Pick(I: Integer): TRec48;'#10'begin'#10'end;'#10 +
    'procedure TKid.Remove(const S: string);'#10'begin'#10'end;'#10 +
    'class procedure TKid.CM;'#10 +
    'begin'#10 +
    '  Self.CF;'#10 +
    'end;'#10 +
    'procedure TKid.M;'#10 +
    'var'#10 +
    '  L: TList48;'#10 +
    '  C: TBase48Class;'#10 +
    '  W: TWrap48;'#10 +
    '  S: string;'#10 +
    '  B: TBase48;'#10 +
    '  GB: TBox<TItem48>;'#10 +
    '  CA: array of TBase48Class;'#10 +
    'begin'#10;

  // The completion findings of 2026-10-15 (local/completion-findings-2026-
  // 10-15.md): what the list holds at a constrained type parameter, a
  // protected member, a declaration below the caret, `Self`, a parameter's
  // type, a member's start, after `inherited`, and an override's row. The
  // System stub gives TObject a body, so `T: class` has members to find.
  CF_SYSTEM =
    'unit System;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TObject = class'#10 +
    '  public'#10 +
    '    procedure Free;'#10 +
    '    function ClassName: string;'#10 +
    '  protected'#10 +
    '    function GetDisposed: Boolean;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'procedure TObject.Free;'#10'begin'#10'end;'#10 +
    'function TObject.ClassName: string;'#10'begin'#10'end;'#10 +
    'function TObject.GetDisposed: Boolean;'#10'begin'#10'end;'#10 +
    'end.'#10;
  CF_EXT =
    'unit extcf;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TCfBase = class'#10 +
    '  protected'#10 +
    '    procedure BaseProt;'#10 +
    '  public'#10 +
    '    type TNest = Integer;'#10 +
    '    const KC = 1;'#10 +
    '  public'#10 +
    '    BaseF: Integer;'#10 +
    '    procedure BaseVirt; virtual;'#10 +
    '    procedure Ov(A: Integer); overload; virtual;'#10 +
    '    procedure Ov(const S: string); overload;'#10 +
    '    property BaseP: Integer read BaseF;'#10 +
    '  end;'#10 +
    '  TCfMid = class(TCfBase)'#10 +
    '  public'#10 +
    '    procedure BaseVirt; override;'#10 +
    '    procedure Ov(A: Integer); overload; override;'#10 +
    '  end;'#10 +
    '  TCfGen<T> = class'#10 +
    '  protected'#10 +
    '    procedure GenProt;'#10 +
    '  public'#10 +
    '    type TItems = array of T;'#10 +
    '    procedure GenPub;'#10 +
    '    function Get: T;'#10 +
    '    function Items: TItems;'#10 +
    '  end;'#10 +
    '  THRoot = class'#10 +
    '  public'#10 +
    '    constructor Create;'#10 +
    '  end;'#10 +
    '  THComp = class(THRoot)'#10 +
    '  public'#10 +
    '    constructor Create(AOwner: TObject); virtual;'#10 +
    '    procedure HM; overload;'#10 +
    '    procedure HP;'#10 +
    '  end;'#10 +
    '  THForm = class(THComp)'#10 +
    '  public'#10 +
    '    constructor Create(AOwner: TObject); override;'#10 +
    '    procedure HM(A: Integer);'#10 +
    '    procedure HP(A: Integer); overload;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'constructor THRoot.Create;'#10'begin'#10'end;'#10 +
    'constructor THComp.Create(AOwner: TObject);'#10'begin'#10'end;'#10 +
    'procedure THComp.HM;'#10'begin'#10'end;'#10 +
    'procedure THComp.HP;'#10'begin'#10'end;'#10 +
    'constructor THForm.Create(AOwner: TObject);'#10'begin'#10'end;'#10 +
    'procedure THForm.HM(A: Integer);'#10'begin'#10'end;'#10 +
    'procedure THForm.HP(A: Integer);'#10'begin'#10'end;'#10 +
    'procedure TCfBase.BaseProt;'#10'begin'#10'end;'#10 +
    'procedure TCfBase.BaseVirt;'#10'begin'#10'end;'#10 +
    'procedure TCfBase.Ov(A: Integer);'#10'begin'#10'end;'#10 +
    'procedure TCfBase.Ov(const S: string);'#10'begin'#10'end;'#10 +
    'procedure TCfMid.BaseVirt;'#10'begin'#10'end;'#10 +
    'procedure TCfMid.Ov(A: Integer);'#10'begin'#10'end;'#10 +
    'procedure TCfGen<T>.GenProt;'#10'begin'#10'end;'#10 +
    'procedure TCfGen<T>.GenPub;'#10'begin'#10'end;'#10 +
    'function TCfGen<T>.Get: T;'#10'begin'#10'end;'#10 +
    'function TCfGen<T>.Items: TItems;'#10'begin'#10'end;'#10 +
    'end.'#10;
  // `//X` comment lines are the caret sites CfCase replaces.
  CF_MAIN =
    'unit mainu;'#10 +
    'interface'#10 +
    'uses extcf;'#10 +
    'type'#10 +
    '  TCfE = (ceA, ceB);'#10 +
    '//TSEC'#10 +
    '  TOwnFoo = class(TCfBase)'#10 +
    '  end;'#10 +
    '  TOwnList<T: class> = class(TCfGen<T>)'#10 +
    '  public'#10 +
    '    FItem: T;'#10 +
    '    procedure Go(const V: T);'#10 +
    '  end;'#10 +
    '  TOwnBox<T: TCfBase> = class'#10 +
    '  public'#10 +
    '    procedure Go(const V: T);'#10 +
    '  end;'#10 +
    '  TOwnU<T> = class'#10 +
    '  public'#10 +
    '    procedure Go(const V: T);'#10 +
    '  end;'#10 +
    '  TOwnBase<T> = class'#10 +
    '  public'#10 +
    '    function First: T;'#10 +
    '    function GetItem(I: Integer): T;'#10 +
    '    property Items[I: Integer]: T read GetItem; default;'#10 +
    '  end;'#10 +
    '  TOwnObjList<T: class> = class(TOwnBase<T>)'#10 +
    '  public'#10 +
    '    procedure Go2;'#10 +
    '  end;'#10 +
    '  TOwnSub = class(TOwnBase<TCfBase>)'#10 +
    '  public'#10 +
    '    procedure Go3;'#10 +
    '  end;'#10 +
    '  TUseGen = class'#10 +
    '  public'#10 +
    '//DECL'#10 +
    '    procedure Run(G: TCfGen<Integer>);'#10 +
    '    class function CS: Integer; static;'#10 +
    '    class function CN: Integer;'#10 +
    '  end;'#10 +
    '  TKidCf = class(TCfMid)'#10 +
    '  public'#10 +
    '    procedure BaseVirt; override;'#10 +
    '  end;'#10 +
    'const'#10 +
    '  IntfK = 1;'#10 +
    'var'#10 +
    '  GG: TCfGen<Integer>;'#10 +
    '  GB: TCfBase;'#10 +
    '  GF: TOwnFoo;'#10 +
    'procedure Probe;'#10 +
    'implementation'#10 +
    'const'#10 +
    '  EarlyK = 1;'#10 +
    'procedure TOwnList<T>.Go(const V: T);'#10'begin'#10'//LIST'#10'end;'#10 +
    'function TOwnBase<T>.First: T;'#10'begin'#10'end;'#10 +
    'function TOwnBase<T>.GetItem(I: Integer): T;'#10'begin'#10'end;'#10 +
    'procedure TOwnObjList<T>.Go2;'#10'begin'#10'//OBJ'#10'end;'#10 +
    'procedure TOwnSub.Go3;'#10'begin'#10'//SUB'#10'end;'#10 +
    'procedure TOwnBox<T>.Go(const V: T);'#10'begin'#10'//BOX'#10'end;'#10 +
    'procedure TOwnU<T>.Go(const V: T);'#10'begin'#10'//U'#10'end;'#10 +
    'procedure TUseGen.Run(G: TCfGen<Integer>);'#10'begin'#10'//RUN'#10 +
    'end;'#10 +
    'class function TUseGen.CS: Integer;'#10'begin'#10'//CS'#10'end;'#10 +
    'class function TUseGen.CN: Integer;'#10'begin'#10'//CN'#10'end;'#10 +
    'procedure TKidCf.BaseVirt;'#10'begin'#10'//KID'#10'end;'#10 +
    'procedure Probe;'#10'begin'#10'//PROBE'#10'end;'#10 +
    'const'#10 +
    '  LateK = 2;'#10 +
    'procedure LateProc;'#10'begin'#10'end;'#10 +
    'end.'#10;

  // Audit C1/C2 (local/ALIAS-GENERIC-AUDIT-2026-11.md): the overload a call
  // binds to, by its arguments' types in project space, and the frame a
  // generic method's written type arguments make. TCustOv's own field
  // CreatedF tells its rows from TObjOv's.
  OV_EXT =
    'unit extov;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TObjOv = class'#10 +
    '  public'#10 +
    '    IdF: Integer;'#10 +
    '  end;'#10 +
    '  TCustOv = class(TObjOv)'#10 +
    '  public'#10 +
    '    CreatedF: Integer;'#10 +
    '  end;'#10 +
    '  TCustOvClass = class of TCustOv;'#10 +
    '  TBoxOv<T> = class'#10 +
    '  public'#10 +
    '    BoxF: T;'#10 +
    '  end;'#10 +
    '  TCustBoxU = TBoxOv<TCustOv>;'#10 +
    '  TStrsU = array of string;'#10 +
    '  TUtilU = class'#10 +
    '  public'#10 +
    '    class function FirstOf<T>(const B: TBoxOv<T>): T; static;'#10 +
    '    class function Make<T>: T; static;'#10 +
    '  end;'#10 +
    // An ancestor's generic overload beside a derived plain one (16.5.1), a
    // generic method of a generic class (its result the class's T), and an
    // anonymous-method literal beside an `of object` type (6.3.1).
    '  TBaseOv = class'#10 +
    '  public'#10 +
    '    function GetV<T>: T; overload;'#10 +
    '  end;'#10 +
    '  TDerOv = class(TBaseOv)'#10 +
    '  public'#10 +
    '    function GetV: TObjOv; overload;'#10 +
    '  end;'#10 +
    '  TGenOv<T> = class'#10 +
    '  public'#10 +
    '    function Pair<U>(const A: U): T;'#10 +
    '  end;'#10 +
    '  TNotifyOv = procedure(Sender: TObject) of object;'#10 +
    '  TProcOv = reference to procedure;'#10 +
    'function URun(E: TNotifyOv): TObjOv; overload;'#10 +
    'function URun(P: TProcOv): TCustOv; overload;'#10 +
    'function UPick(const S: string): TObjOv; overload;'#10 +
    'function UPick(const C: TCustOv): TCustOv; overload;'#10 +
    'function UJoin(const A: array of const): TObjOv; overload;'#10 +
    'function UJoin(const A: array of string): TCustOv; overload;'#10 +
    'function UDyn(const A: array of const): TObjOv; overload;'#10 +
    'function UDyn(const A: TStrsU): TCustOv; overload;'#10 +
    // Ranked (6.3.1): each pair's second overload is the one dcc64 binds
    // (local/type-conv-2026-11/mig6/probe).
    'function UNum(I: Integer): TObjOv; overload;'#10 +
    'function UNum(B: Byte): TCustOv; overload;'#10 +
    'function UWid(I: Int64): TObjOv; overload;'#10 +
    'function UWid(I: Integer): TCustOv; overload;'#10 +
    'function UFlt(D: Double): TObjOv; overload;'#10 +
    'function UFlt(I: Int64): TCustOv; overload;'#10 +
    'function UVar(var I: Integer): TObjOv; overload;'#10 +
    'function UVar(const I: Int64): TCustOv; overload;'#10 +
    'function UCls(O: TObject): TObjOv; overload;'#10 +
    'function UCls(O: TObjOv): TCustOv; overload;'#10 +
    'function UUnt(const V: Variant): TObjOv; overload;'#10 +
    'function UUnt(const X): TCustOv; overload;'#10 +
    'implementation'#10 +
    'class function TUtilU.FirstOf<T>(const B: TBoxOv<T>): T;'#10 +
    'begin'#10'end;'#10 +
    'class function TUtilU.Make<T>: T;'#10'begin'#10'end;'#10 +
    'function TBaseOv.GetV<T>: T;'#10'begin'#10'end;'#10 +
    'function TDerOv.GetV: TObjOv;'#10'begin'#10'end;'#10 +
    'function TGenOv<T>.Pair<U>(const A: U): T;'#10'begin'#10'end;'#10 +
    'function URun(E: TNotifyOv): TObjOv;'#10'begin'#10'end;'#10 +
    'function URun(P: TProcOv): TCustOv;'#10'begin'#10'end;'#10 +
    'function UPick(const S: string): TObjOv;'#10'begin'#10'end;'#10 +
    'function UPick(const C: TCustOv): TCustOv;'#10'begin'#10'end;'#10 +
    'function UJoin(const A: array of const): TObjOv;'#10'begin'#10'end;'#10 +
    'function UJoin(const A: array of string): TCustOv;'#10'begin'#10'end;'#10 +
    'function UDyn(const A: array of const): TObjOv;'#10'begin'#10'end;'#10 +
    'function UDyn(const A: TStrsU): TCustOv;'#10'begin'#10'end;'#10 +
    'function UNum(I: Integer): TObjOv;'#10'begin'#10'end;'#10 +
    'function UNum(B: Byte): TCustOv;'#10'begin'#10'end;'#10 +
    'function UWid(I: Int64): TObjOv;'#10'begin'#10'end;'#10 +
    'function UWid(I: Integer): TCustOv;'#10'begin'#10'end;'#10 +
    'function UFlt(D: Double): TObjOv;'#10'begin'#10'end;'#10 +
    'function UFlt(I: Int64): TCustOv;'#10'begin'#10'end;'#10 +
    'function UVar(var I: Integer): TObjOv;'#10'begin'#10'end;'#10 +
    'function UVar(const I: Int64): TCustOv;'#10'begin'#10'end;'#10 +
    'function UCls(O: TObject): TObjOv;'#10'begin'#10'end;'#10 +
    'function UCls(O: TObjOv): TCustOv;'#10'begin'#10'end;'#10 +
    'function UUnt(const V: Variant): TObjOv;'#10'begin'#10'end;'#10 +
    'function UUnt(const X): TCustOv;'#10'begin'#10'end;'#10 +
    'end.'#10;
  OV_MAIN =
    'unit mainu;'#10 +
    'interface'#10 +
    'uses extov;'#10 +
    'type'#10 +
    '  TCustAliasM = TCustOv;'#10 +
    '  TCustBoxM = TBoxOv<TCustOv>;'#10 +
    '  TStrsM = array of string;'#10 +
    '  TIntsM = array of Integer;'#10 +
    '  TUtilM = class'#10 +
    '  public'#10 +
    '    class function FirstOf<T>(const B: TBoxOv<T>): T; static;'#10 +
    '    class function Make<T>: T; static;'#10 +
    '    class function Get: TObjOv; overload; static;'#10 +
    '    class function Get<T>: T; overload; static;'#10 +
    '    class function Two<A, B>(const X: A): B; static;'#10 +
    '    class procedure Inner; static;'#10 +
    '  end;'#10 +
    'function MRun(E: TNotifyOv): TObjOv; overload;'#10 +
    'function MRun(P: TProcOv): TCustOv; overload;'#10 +
    'function Pick(const S: string): TObjOv; overload;'#10 +
    'function Pick(const B: TBoxOv<TCustOv>): TCustOv; overload;'#10 +
    'function PickC(const S: string): TObjOv; overload;'#10 +
    'function PickC(const C: TCustOv): TCustOv; overload;'#10 +
    'function Reg(O: TCustOv): TObjOv; overload;'#10 +
    'function Reg(C: TCustOvClass): TCustOv; overload;'#10 +
    'function MJoin(const A: array of const): TObjOv; overload;'#10 +
    'function MJoin(const A: array of string): TCustOv; overload;'#10 +
    'function MDyn(const A: array of const): TObjOv; overload;'#10 +
    'function MDyn(const A: TIntsM): TCustOv; overload;'#10 +
    'function MNum(I: Integer): TObjOv; overload;'#10 +
    'function MNum(B: Byte): TCustOv; overload;'#10 +
    'function MWid(I: Int64): TObjOv; overload;'#10 +
    'function MWid(I: Integer): TCustOv; overload;'#10 +
    'function MVar(var I: Integer): TObjOv; overload;'#10 +
    'function MVar(const I: Int64): TCustOv; overload;'#10 +
    'implementation'#10 +
    'class function TUtilM.FirstOf<T>(const B: TBoxOv<T>): T;'#10 +
    'begin'#10'end;'#10 +
    'class function TUtilM.Make<T>: T;'#10'begin'#10'end;'#10 +
    'class function TUtilM.Get: TObjOv;'#10'begin'#10'end;'#10 +
    'class function TUtilM.Get<T>: T;'#10'begin'#10'end;'#10 +
    'class function TUtilM.Two<A, B>(const X: A): B;'#10'begin'#10'end;'#10 +
    'class procedure TUtilM.Inner;'#10'begin'#10'//OV2'#10'end;'#10 +
    'function MRun(E: TNotifyOv): TObjOv;'#10'begin'#10'end;'#10 +
    'function MRun(P: TProcOv): TCustOv;'#10'begin'#10'end;'#10 +
    'function Pick(const S: string): TObjOv;'#10'begin'#10'end;'#10 +
    'function Pick(const B: TBoxOv<TCustOv>): TCustOv;'#10'begin'#10'end;'#10 +
    'function PickC(const S: string): TObjOv;'#10'begin'#10'end;'#10 +
    'function PickC(const C: TCustOv): TCustOv;'#10'begin'#10'end;'#10 +
    'function Reg(O: TCustOv): TObjOv;'#10'begin'#10'end;'#10 +
    'function Reg(C: TCustOvClass): TCustOv;'#10'begin'#10'end;'#10 +
    'function MJoin(const A: array of const): TObjOv;'#10'begin'#10'end;'#10 +
    'function MJoin(const A: array of string): TCustOv;'#10'begin'#10'end;'#10 +
    'function MDyn(const A: array of const): TObjOv;'#10'begin'#10'end;'#10 +
    'function MDyn(const A: TIntsM): TCustOv;'#10'begin'#10'end;'#10 +
    'function MNum(I: Integer): TObjOv;'#10'begin'#10'end;'#10 +
    'function MNum(B: Byte): TCustOv;'#10'begin'#10'end;'#10 +
    'function MWid(I: Int64): TObjOv;'#10'begin'#10'end;'#10 +
    'function MWid(I: Integer): TCustOv;'#10'begin'#10'end;'#10 +
    'function MVar(var I: Integer): TObjOv;'#10'begin'#10'end;'#10 +
    'function MVar(const I: Int64): TCustOv;'#10'begin'#10'end;'#10 +
    'procedure Go(BM: TCustBoxM; CM: TCustAliasM; CD: TCustOv;'#10 +
    '  BU: TCustBoxU; SU: TStrsU; SM: TStrsM; const OA: array of string;'#10 +
    '  I: Integer; DD: TDerOv; GG: TGenOv<TCustOv>; B: Byte);'#10 +
    'begin'#10 +
    '//OV'#10 +
    'end;'#10 +
    'end.'#10;

var
  GDir: string;
  B50_Src: string;

// One completion-findings case: the marker `//AMarker` replaced by ALine,
// and the list there holds AWant and not ANot ('' = no check).
procedure CfCase(const AMarker, ALine, AWant, ANot: string);
begin
  ProjCase(StringReplace(CF_MAIN, '//' + AMarker, ALine, []));
  GCounter.Ok(Format('CF %s %s lists %s%s', [AMarker, Trim(ALine),
    IfThen(AWant <> '', AWant, '(any)'), IfThen(ANot <> '', ', not ' + ANot,
    '')]),
    GHit and ((AWant = '') or Has(AWant)) and
    ((ANot = '') or not Has(ANot)),
    procedure
    begin
      Write('    ctx=', Ord(GCtx), ' items=', Length(GItems), ':');
      for var LFi := 0 to Min(High(GItems), 9) do
        Write(' ', GItems[LFi].Name);
      Writeln;
    end);
end;

// One B48 overlay case: the list at the marker (a ccMember or a bare-name
// position) holds AWant and not ANot ('' = no check).
procedure B48Case(const ALine, AWant, ANot: string);
begin
  ProjCase(B48_HEAD + '  ' + ALine + #10 + PROJ_TAIL);
  GCounter.Ok(Format('B48 %s lists %s%s', [ALine, IfThen(AWant <> '',
    AWant, '(any)'), IfThen(ANot <> '', ', not ' + ANot, '')]),
    GHit and ((AWant = '') or Has(AWant)) and
    ((ANot = '') or not Has(ANot)),
    procedure
    begin
      Write('    ctx=', Ord(GCtx), ' items=', Length(GItems), ':');
      for var LFi := 0 to Min(High(GItems), 9) do
        Write(' ', GItems[LFi].Name);
      Writeln;
    end);
end;

// One C1/C2 case: the marker `//OV` of OV_MAIN replaced by ALine, and the
// list there holds AWant and not ANot ('' = no check).
procedure OvCase(const ALine, AWant, ANot: string;
  const AMarker: string = '//OV'#10);
begin
  ProjCase(StringReplace(OV_MAIN, AMarker, '  ' + ALine + #10, []));
  GCounter.Ok(Format('C1/C2 %s lists %s%s', [ALine, AWant,
    IfThen(ANot <> '', ', not ' + ANot, '')]),
    GHit and Has(AWant) and ((ANot = '') or not Has(ANot)),
    procedure
    begin
      Write('    ctx=', Ord(GCtx), ' items=', Length(GItems), ':');
      for var LFi := 0 to Min(High(GItems), 9) do
        Write(' ', GItems[LFi].Name);
      Writeln;
    end);
end;

const
  // 6.3.3, the candidate set of a call: the overload a call takes lives in
  // an ancestor, a helper or another used unit, and a level without
  // `overload` ends the walk. Each overload answers a record of its own, so
  // the field listed after `F(x).` names the overload taken. The verdicts
  // are dcc64 37.0's over these three units (2026-12-21).
  OS_B =
    'unit ovb;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TRA = record FA: Integer; end;'#10 +
    '  TRB = record FB: Integer; end;'#10 +
    '  TRC = record FC: Integer; end;'#10 +
    '  TRH = record FH: Integer; end;'#10 +
    '  TKey = record K: Integer; end;'#10 +
    // a level without `overload` joins and ends the walk
    '  TA0 = class function Take(D: Double): TRA; overload; end;'#10 +
    '  TB0 = class(TA0) function Take(A: Integer): TRB; end;'#10 +
    '  TC0 = class(TB0) function Take(const S: string): TRC; overload; end;'#10 +
    // the type's helper, its own set and its ancestor's
    '  TA1 = class function Take(D: Double): TRA; overload; end;'#10 +
    '  TB1 = class(TA1) function Take(const S: string): TRB; overload; end;'#10 +
    '  TB1H = class helper for TB1 function Take(const K: TKey): TRH; overload; end;'#10 +
    // an ancestor level's helper, declared above the type below it
    '  TA2 = class function Take(D: Double): TRA; overload; end;'#10 +
    '  TA2H = class helper for TA2 function Take(const K: TKey): TRH; end;'#10 +
    '  TB2 = class(TA2) function Take(const S: string): TRB; overload; end;'#10 +
    // an override lets the walk go on
    '  TA3 = class'#10 +
    '    function Take(D: Double): TRA; overload; virtual;'#10 +
    '    function Take(const S: string): TRB; overload; virtual;'#10 +
    '  end;'#10 +
    '  TB3 = class(TA3) function Take(D: Double): TRA; override; end;'#10 +
    // a helper's set without `overload` is the whole set
    '  TA4 = class function Take(D: Double): TRA; overload; end;'#10 +
    '  TA4H = class helper for TA4 function Take(const K: TKey): TRH; end;'#10 +
    // a private overload is no candidate in another unit; its level joins
    '  TA5 = class function Take(D: Double): TRA; overload; end;'#10 +
    '  TB5 = class(TA5) private function Take(A: Integer): TRB; overload; end;'#10 +
    '  TC5 = class(TB5) function Take(const S: string): TRC; overload; end;'#10 +
    // a level the edited unit declares a helper for
    '  TA6 = class function Take(D: Double): TRA; overload; end;'#10 +
    'function UF(D: Double): TRA; overload;'#10 +
    'function UP(D: Double): TRA;'#10 +
    'function UQ(D: Double): TRA; overload;'#10 +
    'implementation'#10 +
    'function TA0.Take(D: Double): TRA; begin end;'#10 +
    'function TB0.Take(A: Integer): TRB; begin end;'#10 +
    'function TC0.Take(const S: string): TRC; begin end;'#10 +
    'function TA1.Take(D: Double): TRA; begin end;'#10 +
    'function TB1.Take(const S: string): TRB; begin end;'#10 +
    'function TB1H.Take(const K: TKey): TRH; begin end;'#10 +
    'function TA2.Take(D: Double): TRA; begin end;'#10 +
    'function TA2H.Take(const K: TKey): TRH; begin end;'#10 +
    'function TB2.Take(const S: string): TRB; begin end;'#10 +
    'function TA3.Take(D: Double): TRA; begin end;'#10 +
    'function TA3.Take(const S: string): TRB; begin end;'#10 +
    'function TB3.Take(D: Double): TRA; begin end;'#10 +
    'function TA4.Take(D: Double): TRA; begin end;'#10 +
    'function TA4H.Take(const K: TKey): TRH; begin end;'#10 +
    'function TA5.Take(D: Double): TRA; begin end;'#10 +
    'function TB5.Take(A: Integer): TRB; begin end;'#10 +
    'function TC5.Take(const S: string): TRC; begin end;'#10 +
    'function TA6.Take(D: Double): TRA; begin end;'#10 +
    'function UF(D: Double): TRA; begin end;'#10 +
    'function UP(D: Double): TRA; begin end;'#10 +
    'function UQ(D: Double): TRA; begin end;'#10 +
    'end.'#10;
  OS_C =
    'unit ovc;'#10 +
    'interface'#10 +
    'uses ovb;'#10 +
    'function UF(const S: string): TRB; overload;'#10 +
    'function UQ(const S: string): TRB;'#10 +
    'implementation'#10 +
    'function UF(const S: string): TRB; begin end;'#10 +
    'function UQ(const S: string): TRB; begin end;'#10 +
    'end.'#10;
  OS_MAIN =
    'unit mainu;'#10 +
    'interface'#10 +
    'uses ovb, ovc;'#10 +
    'type'#10 +
    // the edited unit's own class over a used unit's levels
    '  TD1 = class(TB1) function Take(C: Char): TRC; overload; end;'#10 +
    // the edited unit's helper for a used unit's class
    '  TA1H = class helper for TA1 function Take(C: Char): TRC; overload; end;'#10 +
    // the edited unit's helper for an ancestor of its own class: a class of
    // the unit itself, and a used unit's
    '  TE0 = class function Take(D: Double): TRA; overload; end;'#10 +
    '  TE0H = class helper for TE0 function Take(const K: TKey): TRH; end;'#10 +
    '  TE1 = class(TE0) function Take(const S: string): TRB; overload; end;'#10 +
    '  TA6H = class helper for TA6 function Take(const K: TKey): TRH; end;'#10 +
    '  TF1 = class(TA6) function Take(C: Char): TRC; overload; end;'#10 +
    // ...and one written below the class joins no set
    '  TG0 = class function Take(D: Double): TRA; overload; end;'#10 +
    '  TG2 = class(TG0) function Take(C: Char): TRC; overload; end;'#10 +
    '  TG0H = class helper for TG0 function Take(const K: TKey): TRH; end;'#10 +
    'function UF(const K: TKey): TRC; overload;'#10 +
    'function UP(const S: string): TRB; overload;'#10 +
    'function UQ(const K: TKey): TRC; overload;'#10 +
    'implementation'#10 +
    'function TD1.Take(C: Char): TRC; begin end;'#10 +
    'function TA1H.Take(C: Char): TRC; begin end;'#10 +
    'function TE0.Take(D: Double): TRA; begin end;'#10 +
    'function TE0H.Take(const K: TKey): TRH; begin end;'#10 +
    'function TE1.Take(const S: string): TRB; begin end;'#10 +
    'function TA6H.Take(const K: TKey): TRH; begin end;'#10 +
    'function TF1.Take(C: Char): TRC; begin end;'#10 +
    'function TG0.Take(D: Double): TRA; begin end;'#10 +
    'function TG2.Take(C: Char): TRC; begin end;'#10 +
    'function TG0H.Take(const K: TKey): TRH; begin end;'#10 +
    'function UF(const K: TKey): TRC; begin end;'#10 +
    'function UP(const S: string): TRB; begin end;'#10 +
    'function UQ(const K: TKey): TRC; begin end;'#10 +
    'procedure P;'#10 +
    'var'#10 +
    '  C0: TC0; B1: TB1; B2: TB2; B3: TB3; A4: TA4; D1: TD1; KV: TKey;'#10 +
    '  A1: TA1; C5: TC5; E1: TE1; F1: TF1; G2: TG2;'#10 +
    'begin'#10 +
    '//OS'#10 +
    'end;'#10 +
    'end.'#10;

// One 6.3.3 case: the marker `//OS` of OS_MAIN replaced by ALine, and of
// the four result fields FA, FB, FC, FH the list there holds AWant alone.
procedure OsCase(const ALine, AWant: string);
var
  LGot: string;
begin
  ProjCase(StringReplace(OS_MAIN, '//OS'#10, '  ' + ALine + #10, []));
  LGot := '';
  for var LName in TArray<string>.Create('FA', 'FB', 'FC', 'FH') do
    if GHit and Has(LName) then
      LGot := LGot + LName;
  GCounter.Ok(Format('6.3.3 %s lists %s', [ALine, AWant]), LGot = AWant,
    procedure
    begin
      Writeln('    got [', LGot, '] ctx=', Ord(GCtx), ' items=', Length(GItems));
    end);
end;

// The signature help of a 6.3.3 case: ACount signatures, and the active one
// has the parameters AActive ('' = no check).
procedure OsCall(const ALine: string; ACount: Integer; const AActive: string);
var
  LGot: string;
begin
  CallCase(StringReplace(OS_MAIN, '//OS'#10, '  ' + ALine + #10, []));
  LGot := '?';
  if GHit and (GCall.ActiveTarget >= 0) and
     (GCall.ActiveTarget <= High(GCall.Targets)) then
    LGot := GCall.Targets[GCall.ActiveTarget].ParamsText;
  GCounter.Ok(Format('6.3.3 %s: %d signatures, active %s', [ALine, ACount,
    AActive]), GHit and (Length(GCall.Targets) = ACount) and
    ((AActive = '') or (LGot = AActive)),
    procedure
    begin
      Write('    active ', LGot, ' of', Length(GCall.Targets), ':');
      for var LT in GCall.Targets do
        Write(' ', LT.ParamsText);
      Writeln;
    end);
end;

// A dot inside a wrapping construct - a call's argument list, a condition, an
// index, a set constructor: the list is the members of what stands before the
// dot, never the scope's names (pastree-lsp, 2026-10-22: `Assigned(Decl.|)`
// listed every global).
// AMember is one member the list must hold: a function where the left side
// of `:=` expects a value, since a procedure is then left out.
procedure DotCase(const ALine: string; const AMember: string = 'Pub');
begin
  ProjCase(PROJ_HEAD + '  ' + ALine + #10 + PROJ_TAIL);
  GCounter.Ok(Format('dot in context: %s lists the members only', [ALine]),
    GHit and (GCtx = ccMember) and Has(AMember) and not Has('ImplVar') and
    not Has('ExtProc'),
    procedure
    begin
      Write('    ctx=', Ord(GCtx), ' items=', Length(GItems), ':');
      for var LFi := 0 to Min(High(GItems), 9) do
        Write(' ', GItems[LFi].Name);
      Writeln;
    end);
end;

// A type slot in a `type` section (ADecl, `const`'s COwn, an enum, a record, a
// set and an interface declared above it): the list holds every name of the
// comma-separated AWant and none of ANot.
procedure TypeSlotCase(const ADecl, AWant, ANot: string);
var
  LOk: Boolean;
begin
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'uses exta;'#10 +
    'const'#10 +
    '  COwn = 1;'#10 +
    'type'#10 +
    '  TEnum = (eA, eB);'#10 +
    '  TSet = set of TEnum;'#10 +
    '  TRec = record end;'#10 +
    '  IOwn = interface end;'#10 +
    ADecl + #10 +
    'implementation'#10 +
    'end.'#10);
  LOk := GHit and (GCtx = ccType);
  for var LName in AWant.Split([',']) do
    LOk := LOk and Has(LName);
  for var LName in ANot.Split([',']) do
    LOk := LOk and ((LName = '') or not Has(LName));
  GCounter.Ok(Format('type slot: %s lists %s, not %s', [Trim(ADecl), AWant,
    ANot]), LOk,
    procedure
    begin
      Write('    ctx=', Ord(GCtx), ' items=', Length(GItems), ':');
      for var LName in AWant.Split([',']) do
        if not Has(LName) then
          Write(' missing ', LName);
      for var LName in ANot.Split([',']) do
        if (LName <> '') and Has(LName) then
          Write(' has ', LName);
      Writeln;
    end);
end;

// One B47 overlay case: the members a dot after ABase lists must hold
// AWant and not ANot ('' = no check).
procedure B47Case(const ABase, AWant, ANot: string);
begin
  ProjCase(B47_HEAD + '  ' + ABase + '.|'#10 + PROJ_TAIL);
  GCounter.Ok(Format('B47 %s. lists %s%s', [ABase, IfThen(AWant <> '',
    AWant, '(any)'), IfThen(ANot <> '', ', not ' + ANot, '')]),
    GHit and (GCtx = ccMember) and ((AWant = '') or Has(AWant)) and
    ((ANot = '') or not Has(ANot)),
    procedure
    begin
      Write('    ctx=', Ord(GCtx), ' items=', Length(GItems), ':');
      for var LFi := 0 to Min(High(GItems), 9) do
        Write(' ', GItems[LFi].Name);
      Writeln;
    end);
end;

const
  // Expected-type ranking (pastree-lsp, 2026-11-04): a mini-project of its
  // own - an enumeration and a class hierarchy in a used unit, a procedural
  // type, an enumeration of the edited unit itself.
  EXP_EXT =
    'unit extexp;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TColor2 = (clRed, clGreen);'#10 +
    '  TShape2 = (shRound, shSquare);'#10 +
    '  TAnimal = class end;'#10 +
    '  TDog = class(TAnimal) end;'#10 +
    '  TPuppy = class(TDog) end;'#10 +
    '  TCar = class end;'#10 +
    '  TNotify = procedure;'#10 +
    '  TIntArr = array of Integer;'#10 +
    '  TColorArr = array of TColor2;'#10 +
    '  TSub = -5..5;'#10 +
    '  TBig = Low(Integer)..High(Integer);'#10 +
    '  TVal = record class operator Implicit(A: Integer): TVal; end;'#10 +
    // An operand of an operator: a record's own `class operator`s.
    '  TVec = record X: string;'#10 +
    '    class operator Add(const A, B: TVec): TVec;'#10 +
    '    class operator Multiply(const A: TVec; K: Double): TVec;'#10 +
    '  end;'#10 +
    '  THuge = -$7FFFFFFF-1..$7FFFFFFF;'#10 +
    '  TQual = extexp.THuge;'#10 +
    '  TOwner = class'#10 +
    '    Pet: TAnimal;'#10 +
    '    Dog: TDog;'#10 +
    '    Color: TColor2;'#10 +
    '    Count: Integer;'#10 +
    '    Next: TOwner;'#10 +
    '    procedure Reset;'#10 +
    '    function Car: TCar;'#10 +
    '    procedure Paint(AColor: TColor2);'#10 +
    '    property Total: Integer read Count;'#10 +
    '  end;'#10 +
    '  TUtil = class'#10 +
    '    class function Max<T>(A, B: T): T; static;'#10 +
    '  end;'#10 +
    '  TGuid2 = record'#10 +
    '    D1: Cardinal;'#10 +
    '    D4: array[0..7] of Byte;'#10 +
    '    Name: string;'#10 +
    '    class function Make: TGuid2; static;'#10 +
    '  end;'#10 +
    '  THasColor = record Tag: Integer; Color: TColor2; end;'#10 +
    '  TNested = record G: TGuid2; H: THasColor; end;'#10 +
    '  TWithObj = record Count: Integer; Owner: TOwner; end;'#10 +
    // For-in collections: a set, a class enumerated through GetEnumerator.
    '  TColorSet = set of TColor2;'#10 +
    '  TBagEnum = class'#10 +
    '    function MoveNext: Boolean;'#10 +
    '    function GetCurrent: TColor2;'#10 +
    '    property Current: TColor2 read GetCurrent;'#10 +
    '  end;'#10 +
    '  TBag = class function GetEnumerator: TBagEnum; end;'#10 +
    // A helper of an ordinal type with GetEnumerator: dcc 37 still rejects
    // `for X in S` (E2430).
    // A literal integer's helper is its value-sized type's (3.2.1).
    '  TSiH = record helper for ShortInt function SiTwice: ShortInt; end;'#10 +
    '  TSmH = record helper for SmallInt function SmTwice: SmallInt; end;'#10 +
    '  TShapeH = record helper for TShape2'#10 +
    '    function GetEnumerator: TBagEnum;'#10 +
    '  end;'#10 +
    // Value casts to a record: one of an Integer's size, one of a Double's.
    '  TRec4 = record A: Integer; end;'#10 +
    '  TRec8 = record A, B: Integer; end;'#10 +
    // Indexes: a static array over an enumeration, a two-dimensional one,
    // array properties - a default one and a named one of two parameters.
    '  TColorIdx = array[TColor2] of Integer;'#10 +
    '  TGrid = array[0..3, TShape2] of Integer;'#10 +
    '  TDict2 = class'#10 +
    '    function GetItem(AColor: TColor2): Integer;'#10 +
    '    function GetNamed(const S: string; N: TShape2): Integer;'#10 +
    '    property Items[AColor: TColor2]: Integer read GetItem; default;'#10 +
    '    property Named[const S: string; N: TShape2]: Integer read GetNamed;'#10 +
    '  end;'#10 +
    // Raised objects: an exception hierarchy (no SysUtils here; the name
    // is what completion asks for). Events: a method pointer, a reference
    // type, a class with handlers of and not of their signature.
    '  Exception = class end;'#10 +
    '  EFoo = class(Exception) end;'#10 +
    '  TClick = procedure(Sender: TAnimal) of object;'#10 +
    '  TRefClick = reference to procedure(Sender: TAnimal);'#10 +
    '  TFrm = class'#10 +
    '    OnClick: TClick;'#10 +
    '    procedure Click(Sender: TAnimal);'#10 +
    '    procedure Other(A, B: Integer);'#10 +
    '  end;'#10 +
    'const'#10 +
    '  CRed = clRed;'#10 +
    '  CGreenT: TColor2 = clGreen;'#10 +
    'var'#10 +
    '  ExtColor: TColor2;'#10 +
    '  ExtCount: Integer;'#10 +
    '  ExtOwner: TOwner;'#10 +
    '  ExtFlags: TIntArr;'#10 +
    '  ExtColors: TColorArr;'#10 +
    '  ExtP: PChar;'#10 +
    '  ExtPOwner: ^TOwner;'#10 +
    '  ExtSub: TSub;'#10 +
    '  ExtVal: TVal;'#10 +
    '  ExtBig: TBig;'#10 +
    '  ExtHuge: THuge;'#10 +
    '  ExtQual: TQual;'#10 +
    '  ExtGuid: TGuid2;'#10 +
    '  ExtHas: THasColor;'#10 +
    '  ExtNested: TNested;'#10 +
    '  ExtWithObj: TWithObj;'#10 +
    '  ExtPtr: Pointer;'#10 +
    '  ExtSet: TColorSet;'#10 +
    '  ExtBag: TBag;'#10 +
    '  ExtStr: string;'#10 +
    '  ExtCh: Char;'#10 +
    '  ExtVec: TVec;'#10 +
    '  ExtByColor: TColorIdx;'#10 +
    '  ExtGrid: TGrid;'#10 +
    '  ExtDict: TDict2;'#10 +
    '  ExtErr: EFoo;'#10 +
    '  ExtOnClick: TClick;'#10 +
    '  ExtRef: TRefClick;'#10 +
    '  ExtR4: TRec4;'#10 +
    '  ExtR8: TRec8;'#10 +
    '  ExtSingle: Single;'#10 +
    'function ExtErrOf: EFoo;'#10 +
    'procedure ExtClickProc(Sender: TAnimal);'#10 +
    'function ExtGuidOf(const S: string): TGuid2;'#10 +
    'function ExtColorOf: TColor2;'#10 +
    'procedure ExtReset;'#10 +
    'function ExtSubOf(const S: string): TSub;'#10 +
    'function ExtIntOf(const S: string): Integer;'#10 +
    // Call arguments: overloads, `var` parameters, an untyped and an open
    // array one, a procedural one, a function to nest.
    'procedure ExtOne(A: TColor2);'#10 +
    'procedure ExtTake(A: TColor2; B: Integer); overload;'#10 +
    'procedure ExtTake(A: TAnimal; B: TShape2); overload;'#10 +
    'procedure ExtSwap(var A: TColor2; out B: Integer);'#10 +
    'procedure ExtUntyped(const X; N: Integer);'#10 +
    'procedure ExtOpen(const A: array of Integer);'#10 +
    'procedure ExtOnEvent(N: TNotify);'#10 +
    // Overloads told apart by an enumeration of this unit as the argument.
    'procedure ExtPut(A: TColor2; B: Integer); overload;'#10 +
    'procedure ExtPut(A: TShape2; B: TColor2); overload;'#10 +
    'function ExtPick(S: TShape2): TColor2;'#10 +
    // A constructor taking an argument: a call, never a cast.
    'type TPen = class constructor Create(AColor: TColor2); end;'#10 +
    // Type positions: interfaces and an implementer, a class reference,
    // attributes, generics under each kind of constraint, a generic method.
    'type'#10 +
    '  IShape = interface end;'#10 +
    '  IRound = interface(IShape) end;'#10 +
    '  TBall = class(TAnimal, IShape) end;'#10 +
    '  TAnimalClass = class of TAnimal;'#10 +
    '  TCustomAttribute = class end;'#10 +
    '  TableAttribute = class(TCustomAttribute) end;'#10 +
    '  TBoxC<T: class> = class end;'#10 +
    '  TBoxR<T: record> = class end;'#10 +
    '  TBoxK<T: constructor> = class end;'#10 +
    '  TBoxA<T: TAnimal> = class end;'#10 +
    '  TBoxI<T: IShape> = class end;'#10 +
    '  TPair2<K; V: class> = class end;'#10 +
    '  TFree<T> = class end;'#10 +
    '  TPick = class class function Get<T: TAnimal>: T; static; end;'#10 +
    '  IPaint = interface end;'#10 +
    // Property accessors and `inherited`: an ancestor in another unit with
    // a member of each accessor shape, right and wrong.
    '  TAccBase = class'#10 +
    '  private'#10 +
    '    FPriv: Integer;'#10 +
    '  protected'#10 +
    '    FBase: Integer;'#10 +
    '    FBaseB: Byte;'#10 +
    '    FFlag: Boolean;'#10 +
    '    FRecB: THasColor;'#10 +
    '    class var FCount: Integer;'#10 +
    '    function GetBase: Integer;'#10 +
    '    function GetBaseB: Byte;'#10 +
    '    procedure SetBase(V: Integer);'#10 +
    '    procedure SetVarB(var V: Integer);'#10 +
    '    function GetAt(I: Integer): Integer;'#10 +
    '    function GetAtC(const I: Integer): Integer;'#10 +
    '    procedure SetAt(I: Integer; V: Integer);'#10 +
    '    function IsStored: Boolean;'#10 +
    '    function IsStoredAt(I: Integer): Boolean;'#10 +
    '    class function GetCount: Integer; static;'#10 +
    '    class function GetClassVal: Integer;'#10 +
    '    property BaseProp: Integer read FBase;'#10 +
    '  public'#10 +
    '    constructor Create;'#10 +
    '    procedure Run; virtual;'#10 +
    '    procedure Plain;'#10 +
    '  end;'#10 +
    'const'#10 +
    '  CMax = 9;'#10 +
    '  CName = ''abc'';'#10 +
    'var'#10 +
    '  ExtClass: TAnimalClass;'#10 +
    '  ExtShape: IShape;'#10 +
    'function ExtClassOf: TAnimalClass;'#10 +
    'implementation'#10 +
    'function TAccBase.GetBase: Integer;'#10'begin'#10'  Result := 0;'#10'end;'#10 +
    'function TAccBase.GetBaseB: Byte;'#10'begin'#10'  Result := 0;'#10'end;'#10 +
    'procedure TAccBase.SetBase(V: Integer);'#10'begin'#10'end;'#10 +
    'procedure TAccBase.SetVarB(var V: Integer);'#10'begin'#10'end;'#10 +
    'function TAccBase.GetAt(I: Integer): Integer;'#10'begin'#10'  Result := 0;'#10'end;'#10 +
    'function TAccBase.GetAtC(const I: Integer): Integer;'#10'begin'#10'  Result := 0;'#10'end;'#10 +
    'procedure TAccBase.SetAt(I: Integer; V: Integer);'#10'begin'#10'end;'#10 +
    'function TAccBase.IsStored: Boolean;'#10'begin'#10'  Result := False;'#10'end;'#10 +
    'function TAccBase.IsStoredAt(I: Integer): Boolean;'#10'begin'#10'  Result := False;'#10'end;'#10 +
    'class function TAccBase.GetCount: Integer;'#10'begin'#10'  Result := 0;'#10'end;'#10 +
    'class function TAccBase.GetClassVal: Integer;'#10'begin'#10'  Result := 0;'#10'end;'#10 +
    'constructor TAccBase.Create;'#10'begin'#10'end;'#10 +
    'procedure TAccBase.Run;'#10'begin'#10'end;'#10 +
    'procedure TAccBase.Plain;'#10'begin'#10'end;'#10 +
    'constructor TPen.Create(AColor: TColor2);'#10'begin'#10'end;'#10 +
    'procedure ExtOne(A: TColor2);'#10'begin'#10'end;'#10 +
    'procedure ExtTake(A: TColor2; B: Integer);'#10'begin'#10'end;'#10 +
    'procedure ExtTake(A: TAnimal; B: TShape2);'#10'begin'#10'end;'#10 +
    'procedure ExtSwap(var A: TColor2; out B: Integer);'#10'begin'#10'end;'#10 +
    'procedure ExtUntyped(const X; N: Integer);'#10'begin'#10'end;'#10 +
    'procedure ExtOpen(const A: array of Integer);'#10'begin'#10'end;'#10 +
    'procedure ExtOnEvent(N: TNotify);'#10'begin'#10'end;'#10 +
    'procedure ExtPut(A: TColor2; B: Integer);'#10'begin'#10'end;'#10 +
    'procedure ExtPut(A: TShape2; B: TColor2);'#10'begin'#10'end;'#10 +
    'function TShapeH.GetEnumerator: TBagEnum;'#10'begin'#10 +
    '  Result := nil;'#10'end;'#10 +
    'function ExtErrOf: EFoo;'#10'begin'#10'  Result := nil;'#10'end;'#10 +
    'procedure ExtClickProc(Sender: TAnimal);'#10'begin'#10'end;'#10 +
    'procedure TFrm.Click(Sender: TAnimal);'#10'begin'#10'end;'#10 +
    'procedure TFrm.Other(A, B: Integer);'#10'begin'#10'end;'#10 +
    'function ExtPick(S: TShape2): TColor2;'#10'begin'#10'  Result := clRed;'#10'end;'#10 +
    'procedure TOwner.Paint(AColor: TColor2);'#10'begin'#10'end;'#10 +
    'class function TUtil.Max<T>(A, B: T): T;'#10'begin'#10'  Result := A;'#10'end;'#10 +
    'class function TPick.Get<T>: T;'#10'begin'#10'  Result := nil;'#10'end;'#10 +
    'function ExtClassOf: TAnimalClass;'#10'begin'#10'  Result := nil;'#10'end;'#10 +
    'class function TGuid2.Make: TGuid2;'#10'begin'#10'end;'#10 +
    'function ExtGuidOf(const S: string): TGuid2;'#10'begin'#10'end;'#10 +
    'function ExtSubOf(const S: string): TSub;'#10'begin'#10'  Result := 0;'#10'end;'#10 +
    'function ExtIntOf(const S: string): Integer;'#10'begin'#10'  Result := 0;'#10'end;'#10 +
    'class operator TVal.Implicit(A: Integer): TVal;'#10'begin'#10'end;'#10 +
    'class operator TVec.Add(const A, B: TVec): TVec;'#10'begin'#10'end;'#10 +
    'class operator TVec.Multiply(const A: TVec; K: Double): TVec;'#10 +
    'begin'#10'end;'#10 +
    'function ExtColorOf: TColor2;'#10'begin'#10'  Result := clRed;'#10 +
    'end;'#10 +
    'procedure ExtReset;'#10'begin'#10'end;'#10 +
    'procedure TOwner.Reset;'#10'begin'#10'end;'#10 +
    'function TBagEnum.MoveNext: Boolean;'#10'begin'#10'  Result := False;'#10'end;'#10 +
    'function TBagEnum.GetCurrent: TColor2;'#10'begin'#10'  Result := clRed;'#10'end;'#10 +
    'function TBag.GetEnumerator: TBagEnum;'#10'begin'#10'  Result := nil;'#10'end;'#10 +
    'function TOwner.Car: TCar;'#10'begin'#10'  Result := nil;'#10'end;'#10 +
    'function TDict2.GetItem(AColor: TColor2): Integer;'#10'begin'#10 +
    '  Result := 0;'#10'end;'#10 +
    'function TDict2.GetNamed(const S: string; N: TShape2): Integer;'#10 +
    'begin'#10'  Result := 0;'#10'end;'#10 +
    'end.'#10;
  EXP_HEAD_A =                      // TYPES_HERE marks the overlay's extras
    'unit mainu;'#10 +
    'interface'#10 +
    'uses extexp;'#10 +
    'type'#10 +
    '  TLocalEnum = (leOne, leTwo);'#10 +
    '  TAnimalCls = class of TAnimal;'#10 +
    '  TIntProcT = procedure(A: Integer);'#10;
  EXP_HEAD_B =
    'implementation'#10 +
    'procedure LocalProc;'#10'begin'#10'end;'#10 +
    'procedure Run;'#10 +
    'var'#10 +
    '  C: TColor2;'#10 +
    '  S: TShape2;'#10 +
    '  A: TAnimal;'#10 +
    '  D: TDog;'#10 +
    '  K: TCar;'#10 +
    '  N: TNotify;'#10 +
    '  I: Integer;'#10 +
    '  F: Double;'#10 +
    '  LE: TLocalEnum;'#10 +
    '  B: Boolean;'#10 +
    '  Arr: TIntArr;'#10 +
    'begin'#10;

{ One expected-type case: ALine is the statement typed in Run's body (with
  the caret marker), AExtra a type declaration the overlay alone has. Each
  list is comma-separated, '' = no check: AExact / ACompat / AOther / ALeads
  must be listed with that match, AAbsent must not be listed at all. }
procedure ExpSrc(const ASource, AExact, ACompat, AOther, AAbsent: string;
  const ALeads: string = ''; const ATitle: string = '');
var
  LOk: Boolean;
  LWhy: string;

  procedure Want(const ANames: string; AMatch: TPasComplMatch);
  begin
    for var LName in ANames.Split([',']) do
      if LName <> '' then
        if not Has(LName) then
        begin
          LOk := False;
          LWhy := LWhy + ' missing ' + LName;
        end
        else if ItemNamed(LName).Match <> AMatch then
        begin
          LOk := False;
          LWhy := LWhy + Format(' %s=%d', [LName,
            Ord(ItemNamed(LName).Match)]);
        end;
  end;

begin
  ProjCase(ASource);
  LOk := GHit and (GCtx in [ccExpression, ccMember]);
  LWhy := '';
  Want(AExact, cmExact);
  Want(ACompat, cmCompatible);
  Want(AOther, cmOther);
  Want(ALeads, cmLeads);
  for var LName in AAbsent.Split([',']) do
    if (LName <> '') and Has(LName) then
    begin
      LOk := False;
      LWhy := LWhy + ' has ' + LName;
    end;
  GCounter.Ok(Format('expected type: %s', [ATitle]), LOk,
    procedure
    begin
      Writeln('    ctx=', Ord(GCtx), ' items=', Length(GItems), ':', LWhy);
    end);
end;

procedure ExpCase(const ALine, AExact, ACompat, AOther, AAbsent: string;
  const AExtra: string = ''; const ALeads: string = '');
begin
  ExpSrc(EXP_HEAD_A + AExtra + EXP_HEAD_B + '  ' + ALine + #10 + PROJ_TAIL,
    AExact, ACompat, AOther, AAbsent, ALeads, ALine);
end;

{ A ranked type position (`is` / `as`, a handler, a generic argument or
  constraint, an attribute): like ExpSrc, but the context must be ccType. }
procedure TypSrc(const ASource, AExact, ACompat, AOther, AAbsent: string;
  const ALeads: string = ''; const ATitle: string = '');
var
  LOk: Boolean;
  LWhy: string;

  procedure Want(const ANames: string; AMatch: TPasComplMatch);
  begin
    for var LName in ANames.Split([',']) do
      if LName <> '' then
        if not Has(LName) then
        begin
          LOk := False;
          LWhy := LWhy + ' missing ' + LName;
        end
        else if ItemNamed(LName).Match <> AMatch then
        begin
          LOk := False;
          LWhy := LWhy + Format(' %s=%d', [LName,
            Ord(ItemNamed(LName).Match)]);
        end;
  end;

begin
  ProjCase(ASource);
  LOk := GHit and (GCtx = ccType);
  LWhy := '';
  Want(AExact, cmExact);
  Want(ACompat, cmCompatible);
  Want(AOther, cmOther);
  Want(ALeads, cmLeads);
  for var LName in AAbsent.Split([',']) do
    if (LName <> '') and Has(LName) then
    begin
      LOk := False;
      LWhy := LWhy + ' has ' + LName;
    end;
  GCounter.Ok(Format('type position: %s', [ATitle]), LOk,
    procedure
    begin
      Writeln('    ctx=', Ord(GCtx), ' items=', Length(GItems), ':', LWhy);
    end);
end;

// A type position in Run's body (ALine with the caret marker).
procedure TypCase(const ALine, AExact, ACompat, AOther, AAbsent: string;
  const ALeads: string = '');
begin
  TypSrc(EXP_HEAD_A + EXP_HEAD_B + '  ' + ALine + #10 + PROJ_TAIL,
    AExact, ACompat, AOther, AAbsent, ALeads, ALine);
end;

// A type position in the interface section (ADecl a declaration line).
procedure TypDecl(const ADecl, AExact, ACompat, AOther, AAbsent: string;
  const ALeads: string = '');
begin
  TypSrc(EXP_HEAD_A + ADecl + #10'implementation'#10'end.'#10, AExact,
    ACompat, AOther, AAbsent, ALeads, Trim(ADecl));
end;

{ The keywords the last ProjCase listed: every one of AHas present (as a
  keyword or a builtin of that name), no keyword of AHasNot (comma lists). }
procedure KwCheck(const ATitle, AHas, AHasNot: string);
var
  LOk: Boolean;
  LWhy: string;
  function KwIn(const AWord: string): Boolean;
  begin
    Result := False;
    for var LIt in GItems do
      if (LIt.Bucket = cbKeyword) and SameText(LIt.Name, AWord) then
        Exit(True);
  end;
begin
  LOk := GHit;
  LWhy := '';
  // `string` and `nil` are listed as the builtin type and constant of
  // that name, which the keyword deduplicates against.
  for var LW in AHas.Split([',']) do
    if (LW <> '') and not KwIn(LW) and not Has(LW) then
    begin
      LOk := False;
      LWhy := LWhy + ' missing ' + LW;
    end;
  for var LW in AHasNot.Split([',']) do
    if (LW <> '') and KwIn(LW) then
    begin
      LOk := False;
      LWhy := LWhy + ' has ' + LW;
    end;
  GCounter.Ok(Format('keywords: %s', [ATitle]), LOk,
    procedure
    begin
      Writeln('    ctx=', Ord(GCtx), ':', LWhy);
    end);
end;

function ShortIntLit(const AText, AWant: string): TPair<string, string>;
begin
  Result := TPair<string, string>.Create(AText, AWant);
end;

{ A list made of exactly these rows (pastree-lsp audit 2026-12-11): every
  declared name listed is one of ANames, every keyword one of AWords, and
  each of both is listed (comma lists; AWords '*' leaves keywords alone). }
procedure ListIs(const ATitle, ANames, AWords: string);
var
  LOk: Boolean;
  LWhy: string;

  function InList(const AName, AList: string): Boolean;
  begin
    Result := False;
    for var LW in AList.Split([',']) do
      if SameText(LW, AName) then
        Exit(True);
  end;

begin
  LOk := GHit;
  LWhy := '';
  for var LIt in GItems do
    if LIt.Bucket = cbKeyword then
    begin
      if (AWords <> '*') and not InList(LIt.Name, AWords) then
      begin
        LOk := False;
        LWhy := LWhy + ' keyword ' + LIt.Name;
      end;
    end
    else if not InList(LIt.Name, ANames) then
    begin
      LOk := False;
      LWhy := LWhy + ' name ' + LIt.Name;
    end;
  for var LW in (ANames + ',' + AWords).Split([',']) do
    if (LW <> '') and (LW <> '*') and not Has(LW) then
    begin
      LOk := False;
      LWhy := LWhy + ' missing ' + LW;
    end;
  GCounter.Ok(Format('list: %s', [ATitle]), LOk,
    procedure
    begin
      Writeln('    ctx=', Ord(GCtx), ' rows=', Length(GItems), ':', LWhy);
    end);
end;

{ An expected-type case in routines of its own: ARoutines is the whole
  implementation section's code, the caret marker inside it. }
procedure ExpRoutines(const ATitle, ARoutines, AExact, ACompat, AOther,
  AAbsent: string; const ALeads: string = '');
begin
  ExpSrc(EXP_HEAD_A + 'implementation'#10 + ARoutines + 'end.'#10, AExact,
    ACompat, AOther, AAbsent, ALeads, ATitle);
end;

{ A ranked case whose context is ACtx (a property accessor, `inherited`):
  like ExpSrc otherwise. }
procedure CtxSrc(ACtx: TPasComplContext; const ATitle, ASource, AExact,
  ACompat, AOther, AAbsent: string; const ALeads: string = '');
var
  LOk: Boolean;
  LWhy: string;

  procedure Want(const ANames: string; AMatch: TPasComplMatch);
  begin
    for var LName in ANames.Split([',']) do
      if LName <> '' then
        if not Has(LName) then
        begin
          LOk := False;
          LWhy := LWhy + ' missing ' + LName;
        end
        else if ItemNamed(LName).Match <> AMatch then
        begin
          LOk := False;
          LWhy := LWhy + Format(' %s=%d', [LName,
            Ord(ItemNamed(LName).Match)]);
        end;
  end;

begin
  ProjCase(ASource);
  LOk := GHit and (GCtx = ACtx);
  LWhy := '';
  Want(AExact, cmExact);
  Want(ACompat, cmCompatible);
  Want(AOther, cmOther);
  Want(ALeads, cmLeads);
  for var LName in AAbsent.Split([',']) do
    if (LName <> '') and Has(LName) then
    begin
      LOk := False;
      LWhy := LWhy + ' has ' + LName;
    end;
  GCounter.Ok(ATitle, LOk,
    procedure
    begin
      Writeln('    ctx=', Ord(GCtx), ' items=', Length(GItems), ':', LWhy);
    end);
end;

const
  // A class over TAccBase (another unit's) with own members of each
  // accessor shape; ACC_PROP marks where the property under test goes.
  ACC_HEAD =
    '  TAcc = class(TAccBase)'#10 +
    '    FOwn: Integer;'#10 +
    '    FOwnS: string;'#10 +
    '    FL: TLocalEnum;'#10 +
    '    function GetOwn: Integer;'#10 +
    '    procedure SetOwn(const V: Integer);'#10 +
    '    function GetL: TLocalEnum;'#10;
  ACC_TAIL = '  end;'#10'implementation'#10'end.'#10;

// A property accessor case: AProp is the property line, caret inside.
procedure AccCase(ACtx: TPasComplContext; const AProp, AExact, ACompat,
  AOther, AAbsent: string; const ALeads: string = '');
begin
  CtxSrc(ACtx, 'accessor: ' + Trim(AProp), EXP_HEAD_A + ACC_HEAD + AProp +
    #10 + ACC_TAIL, AExact, ACompat, AOther, AAbsent, ALeads);
end;

{ The conversion grade inside "fits" (TPasComplItem.Conv, XConvDistX): ALine
  typed in Run's body with CONV_VARS added to its variables; AOrder lists
  names that must each be cmCompatible with a strictly growing Conv, AExact
  one that must be cmExact with Conv 0. }
const
  CONV_VARS =
    '  Sg: Single;'#10'  By: Byte;'#10'  Wd: Word;'#10'  I6: Int64;'#10 +
    '  Pup: TPuppy;'#10'  V: Variant;'#10;

procedure ConvOrder(const ALine, AExact, AOrder: string);
var
  LOk: Boolean;
  LWhy: string;
  LPrev: Integer;
begin
  ProjCase(EXP_HEAD_A + Copy(EXP_HEAD_B, 1, Length(EXP_HEAD_B) - 6) +
    CONV_VARS + 'begin'#10 + '  ' + ALine + #10 + PROJ_TAIL);
  LOk := GHit;
  LWhy := '';
  if AExact <> '' then
    if not Has(AExact) or (ItemNamed(AExact).Match <> cmExact) or
       (ItemNamed(AExact).Conv <> 0) then
    begin
      LOk := False;
      LWhy := LWhy + ' exact ' + AExact;
    end;
  LPrev := -1;
  for var LName in AOrder.Split([',']) do
  begin
    if not Has(LName) then
    begin
      LOk := False;
      LWhy := LWhy + ' missing ' + LName;
      Continue;
    end;
    LWhy := LWhy + Format(' %s=%d/%d', [LName, Ord(ItemNamed(LName).Match),
      ItemNamed(LName).Conv]);
    if (ItemNamed(LName).Match <> cmCompatible) or
       (ItemNamed(LName).Conv <= LPrev) then
      LOk := False;
    LPrev := ItemNamed(LName).Conv;
  end;
  GCounter.Ok(Format('conversion grade: %s - %s', [ALine, AOrder]), LOk,
    procedure
    begin
      Writeln('    ctx=', Ord(GCtx), ' items=', Length(GItems), ':', LWhy);
    end);
end;

// One item's fit and grade (AConv -1: any) for ASource's caret.
procedure FitCase(const ATitle, ASource, AName: string; AMatch: TPasComplMatch;
  AConv: Integer = -1);
var
  LOk: Boolean;
begin
  ProjCase(ASource);
  LOk := GHit and Has(AName) and (ItemNamed(AName).Match = AMatch) and
    ((AConv < 0) or (ItemNamed(AName).Conv = AConv));
  GCounter.Ok(Format('fit: %s - %s', [ATitle, AName]), LOk,
    procedure
    begin
      Write('    ctx=', Ord(GCtx), ' items=', Length(GItems));
      if Has(AName) then
        Write(' ', AName, '=', Ord(ItemNamed(AName).Match), '/',
          ItemNamed(AName).Conv);
      Writeln;
    end);
end;

// Run's body holding ALine, with CONV_VARS and AVars among its variables.
function ConvSrc(const ALine: string; const AVars: string = ''): string;
begin
  Result := EXP_HEAD_A + Copy(EXP_HEAD_B, 1, Length(EXP_HEAD_B) - 6) +
    CONV_VARS + AVars + 'begin'#10 + '  ' + ALine + #10 + PROJ_TAIL;
end;

const
  // The member tails of the pastree-lsp audit (2026-12-11, completion-members
  // L4, L6-L8, L10-L12): each shape dcc 37 compiles, listed from a used unit
  // and from the edited one.
  TAILS_EXT =
    'unit exttl;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TShapeT = class'#10 +
    '  public'#10 +
    '    Area: Integer;'#10 +
    '    constructor Create;'#10 +
    '    procedure Draw;'#10 +
    '  end;'#10 +
    '  TSubT = class(TShapeT)'#10 +
    '  public'#10 +
    '    Extra: Integer;'#10 +
    '  end;'#10 +
    '  TFacT = reference to function: TShapeT;'#10 +
    '  TBoxT<T> = class'#10 +
    '  public'#10 +
    '    FValue: T;'#10 +
    '    function Get: T;'#10 +
    '    class function Wrap(const AValue: T): TBoxT<T>;'#10 +
    '  end;'#10 +
    '  TStampT = record Tick: Integer; end;'#10 +
    '  TToolsT = class'#10 +
    '  public'#10 +
    '    class function Pick<T>(const A, B: T): T;'#10 +
    '    class function MakeBox<T>(const A: T): TBoxT<T>;'#10 +
    '  end;'#10 +
    '  TIntArrT = array of Integer;'#10 +
    '  TIntArrH = record helper for TIntArrT function Count: Integer; end;'#10 +
    '  TPlainT = (ptOne, ptTwo);'#10 +
    'implementation'#10 +
    'constructor TShapeT.Create;'#10'begin'#10'end;'#10 +
    'procedure TShapeT.Draw;'#10'begin'#10'end;'#10 +
    'function TBoxT<T>.Get: T;'#10'begin'#10'end;'#10 +
    'class function TBoxT<T>.Wrap(const AValue: T): TBoxT<T>;'#10 +
    'begin'#10'  Result := nil;'#10'end;'#10 +
    'class function TToolsT.Pick<T>(const A, B: T): T;'#10 +
    'begin'#10'  Result := A;'#10'end;'#10 +
    'class function TToolsT.MakeBox<T>(const A: T): TBoxT<T>;'#10 +
    'begin'#10'  Result := nil;'#10'end;'#10 +
    'function TIntArrH.Count: Integer;'#10'begin'#10'  Result := 0;'#10 +
    'end;'#10 +
    'end.'#10;
  TAILS_HEAD =
    'unit mainu;'#10 +
    'interface'#10 +
    'uses exttl;'#10 +
    'type'#10 +
    '  TLocFac = reference to function: TShapeT;'#10 +
    '  TLocMode = (lmOne, lmTwo);'#10 +
    '  TLocArr = array of Integer;'#10 +
    '  TLocArrH = record helper for TLocArr function LocCount: Integer; end;'#10 +
    '  TLocH = class helper for TShapeT procedure BaseHelp; end;'#10 +
    '  TLocH2 = class helper(TLocH) for TShapeT procedure SubHelp; end;'#10 +
    '  TLocItem<T: TShapeT> = class procedure Work; end;'#10 +
    '  TLocAnimal = class Legs: Integer; end;'#10 +
    '  TLocBox<T> = class'#10 +
    '  public'#10 +
    '    FValue: T;'#10 +
    '    class function Wrap(const AValue: T): TLocBox<T>;'#10 +
    '  end;'#10 +
    '  TLocAH = class helper for TLocAnimal procedure ABase; end;'#10 +
    '  TLocAH2 = class helper(TLocAH) for TLocAnimal procedure ASub; end;'#10 +
    'implementation'#10 +
    'function TLocArrH.LocCount: Integer;'#10'begin'#10'  Result := 0;'#10 +
    'end;'#10 +
    'procedure TLocH.BaseHelp;'#10'begin'#10'end;'#10 +
    'procedure TLocH2.SubHelp;'#10'begin'#10'  //SELF'#10'end;'#10 +
    'procedure TLocItem<T>.Work;'#10'begin'#10'  //ITEM'#10'end;'#10 +
    'procedure TLocAH.ABase;'#10'begin'#10'end;'#10 +
    'class function TLocBox<T>.Wrap(const AValue: T): TLocBox<T>;'#10 +
    'begin'#10'  Result := nil;'#10'end;'#10 +
    'procedure TLocAH2.ASub;'#10'begin'#10'  //ASELF'#10'end;'#10 +
    'procedure P;'#10 +
    'var'#10 +
    '  Fac: TFacT;'#10 +
    '  LFac: TLocFac;'#10 +
    '  Shape: TShapeT;'#10 +
    '  Sub: TSubT;'#10 +
    '  Arr: TIntArrT;'#10 +
    '  LArr: TLocArr;'#10 +
    '  Stamps: array of TStampT;'#10 +
    '  Animal: TLocAnimal;'#10 +
    'begin'#10 +
    '  var Anon := function: TShapeT'#10 +
    '    begin'#10 +
    '      Result := nil;'#10 +
    '    end;'#10 +
    '  //HERE'#10 +
    'end;'#10 +
    'end.'#10;

// ATyped (with its `|`) put on the //HERE line (or AAt's) of TAILS_HEAD.
procedure TailCase(const ATitle, ATyped, AHas, AHasNot: string;
  const AAt: string = '//HERE');
var
  LOk: Boolean;
  LWhy: string;
begin
  ProjCase(StringReplace(TAILS_HEAD, AAt, ATyped, []));
  LOk := GHit;
  LWhy := '';
  for var LW in AHas.Split([',']) do
    if (LW <> '') and not Has(LW) then
    begin
      LOk := False;
      LWhy := LWhy + ' missing ' + LW;
    end;
  for var LW in AHasNot.Split([',']) do
    if (LW <> '') and Has(LW) then
    begin
      LOk := False;
      LWhy := LWhy + ' listed ' + LW;
    end;
  GCounter.Ok('tails: ' + ATitle, LOk,
    procedure
    var
      LNames: string;
    begin
      LNames := '';
      for var LIt in GItems do
        if Length(LNames) < 200 then
          LNames := LNames + ' ' + LIt.Name;
      Writeln('    ctx=', Ord(GCtx), ' rows=', Length(GItems), ':', LWhy,
        ' |', LNames);
    end);
end;

procedure TailsCases;
begin
  GDir := TPath.Combine(TPath.GetTempPath, 'pastree_complete_smoke_tails');
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  TDirectory.CreateDirectory(GDir);
  TFile.WriteAllText(TPath.Combine(GDir, 'exttl.pas'), TAILS_EXT);
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'), TAILS_HEAD);
  GProj := TPasSemaProject.Create(pfWin32, [GDir], []);
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  GCounter.Ok('tails mini-project analyzed', GProjMid >= 0);
  // L6: a call of a method reference, written or implied (6.6.1).
  TailCase('used unit''s method reference called', 'Fac().|', 'Area,Draw', '');
  TailCase('used unit''s method reference auto-called', 'Fac.|', 'Area,Draw', '');
  TailCase('own method reference called', 'LFac().|', 'Area,Draw', '');
  TailCase('own method reference auto-called', 'LFac.|', 'Area,Draw', '');
  TailCase('anonymous method called', 'Anon().|', 'Area,Draw', '');
  TailCase('anonymous method auto-called', 'Anon.|', 'Area,Draw', '');
  // L7: a generic method's type argument inferred from its arguments.
  TailCase('inferred type argument', 'TToolsT.Pick(Shape, Shape).|',
    'Area,Draw', '');
  TailCase('inferred type argument, chained', 'TToolsT.MakeBox(Sub).FValue.|',
    'Area,Draw,Extra', '');
  // L8: a class function on a specialization.
  TailCase('class function on a specialization',
    'TBoxT<TStampT>.Wrap(Stamps[0]).FValue.|', 'Tick', '');
  TailCase('class function on a specialization of an own type',
    'TLocBox<TStampT>.Wrap(Stamps[0]).FValue.|', 'Tick', '');
  // L10: a record helper for a dynamic array.
  TailCase('dynamic-array helper of a used unit', 'Arr.|', 'Count', '');
  TailCase('dynamic-array helper of the own unit', 'LArr.|', 'LocCount', '');
  // L11: the ancestor helper of a helper declared in the same unit.
  TailCase('inherited helper, same unit', 'Shape.|', 'SubHelp,BaseHelp', '');
  TailCase('inside the descendant helper', 'Self.|', 'SubHelp,BaseHelp', '',
    '//SELF');
  TailCase('inherited helper of an own class', 'Animal.|', 'ASub,ABase,Legs', '');
  TailCase('inside the descendant helper of an own class', 'Self.|',
    'ASub,ABase,Legs', '', '//ASELF');
  // L12: the own unit's plain enumeration values.
  TailCase('own unit''s enumeration values', 'mainu.|', 'lmOne,lmTwo', '');
  // E2568: no constructor constraint, no `T.Create`.
  TailCase('T.Create needs the constructor constraint', 'T.|', '', 'Create',
    '//ITEM');
  GComp.Free;
  GComp := nil;
  GProj.Free;
  GProj := nil;
  GProjMid := -1;
  TDirectory.Delete(GDir, True);
end;

const
  // Declaration rows (TPasCompletion.CollectDeclRows): the ancestors and
  // interfaces of another unit. The unit compiles on dcc as it stands.
  DECL_EXT =
    'unit extd;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TGenBase<T> = class'#10 +
    '  public'#10 +
    '    procedure Add(const Item: T); virtual;'#10 +
    '    function Get(Index: Integer): T; virtual; abstract;'#10 +
    '    function Pair: TArray<T>; virtual;'#10 +
    '  end;'#10 +
    '  TMidG<U> = class(TGenBase<U>)'#10 +
    '  end;'#10 +
    '  IRoot = interface'#10 +
    '    procedure RootA;'#10 +
    '    function RootF(X: Integer): string; stdcall;'#10 +
    '  end;'#10 +
    '  IChild = interface(IRoot)'#10 +
    '    procedure ChildA(const S: string);'#10 +
    '    procedure Over(A: Integer); overload;'#10 +
    '    procedure Over(const A: string); overload;'#10 +
    '  end;'#10 +
    '  IGen<T> = interface'#10 +
    '    function Value: T;'#10 +
    '  end;'#10 +
    '  TExtBase = class'#10 +
    '  private'#10 +
    '    procedure PrivV; virtual;'#10 +
    '  strict private'#10 +
    '    procedure SPrivV; virtual;'#10 +
    '  protected'#10 +
    '    procedure ProtV; virtual;'#10 +
    '    procedure RootA;'#10 +
    '  strict protected'#10 +
    '    procedure SProtV(var X: Integer); dynamic;'#10 +
    '  public'#10 +
    '    constructor Create(AOwner: TObject); virtual;'#10 +
    '    destructor Destroy; override;'#10 +
    '    class function Make: TExtBase; virtual;'#10 +
    '    class procedure Reg; static;'#10 +
    '    procedure Plain;'#10 +
    '    procedure Ov(A: Integer); overload; virtual;'#10 +
    '    procedure Ov(const A: string); overload; virtual;'#10 +
    '    procedure Fin; virtual;'#10 +
    '    procedure Msg(var M: Integer); message 5;'#10 +
    '    function Conv(X: Integer): Integer; virtual; stdcall;'#10 +
    '    procedure Abs; virtual; abstract;'#10 +
    '  end;'#10 +
    '  TExtMid = class(TExtBase)'#10 +
    '  public'#10 +
    '    procedure Fin; override; final;'#10 +
    '    procedure ProtV; override;'#10 +
    '    procedure Hidden; virtual;'#10 +
    '  end;'#10 +
    '  TExtHide = class(TExtMid)'#10 +
    '  public'#10 +
    '    procedure Hidden(X: Integer);'#10 +
    '  end;'#10 +
    '  TExtImpl = class(TExtMid, IInterface, IRoot)'#10 +
    '  public'#10 +
    '    function QueryInterface(const IID: TGUID; out Obj): HResult; stdcall;'#10 +
    '    function _AddRef: Integer; stdcall;'#10 +
    '    function _Release: Integer; stdcall;'#10 +
    '    function RootF(X: Integer): string; stdcall;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'procedure TGenBase<T>.Add(const Item: T); begin end;'#10 +
    'function TGenBase<T>.Pair: TArray<T>; begin Result := nil; end;'#10 +
    'procedure TExtBase.PrivV; begin end;'#10 +
    'procedure TExtBase.SPrivV; begin end;'#10 +
    'procedure TExtBase.ProtV; begin end;'#10 +
    'procedure TExtBase.RootA; begin end;'#10 +
    'procedure TExtBase.SProtV(var X: Integer); begin end;'#10 +
    'constructor TExtBase.Create(AOwner: TObject); begin end;'#10 +
    'destructor TExtBase.Destroy; begin inherited; end;'#10 +
    'class function TExtBase.Make: TExtBase; begin Result := nil; end;'#10 +
    'class procedure TExtBase.Reg; begin end;'#10 +
    'procedure TExtBase.Plain; begin end;'#10 +
    'procedure TExtBase.Ov(A: Integer); begin end;'#10 +
    'procedure TExtBase.Ov(const A: string); begin end;'#10 +
    'procedure TExtBase.Fin; begin end;'#10 +
    'procedure TExtBase.Msg(var M: Integer); begin end;'#10 +
    'function TExtBase.Conv(X: Integer): Integer; begin Result := 0; end;'#10 +
    'procedure TExtMid.Fin; begin end;'#10 +
    'procedure TExtMid.ProtV; begin end;'#10 +
    'procedure TExtMid.Hidden; begin end;'#10 +
    'procedure TExtHide.Hidden(X: Integer); begin end;'#10 +
    'function TExtImpl.QueryInterface(const IID: TGUID; out Obj): HResult; begin Result := 0; end;'#10 +
    'function TExtImpl._AddRef: Integer; begin Result := 0; end;'#10 +
    'function TExtImpl._Release: Integer; begin Result := 0; end;'#10 +
    'function TExtImpl.RootF(X: Integer): string; begin Result := ''''; end;'#10 +
    'end.'#10;
  DECL_HEAD =
    'unit mainu;'#10 +
    'interface'#10 +
    'uses extd;'#10 +
    'type'#10;
  DECL_TAIL =
    #10'  end;'#10 +
    'implementation'#10 +
    'end.'#10;

// The InsertText of the declaration row named AName whose text contains
// APart ('' = the first of the name); '' when there is none.
function DeclText(const AName: string; const APart: string = ''): string;
var
  LIdx: Integer;
begin
  Result := '';
  for LIdx := 0 to High(GItems) do
    if (GItems[LIdx].Bucket = cbDeclare) and
       SameText(GItems[LIdx].Name, AName) and
       ((APart = '') or (Pos(APart, GItems[LIdx].InsertText) > 0)) then
      Exit(GItems[LIdx].InsertText);
end;

function DeclCount(const AName: string = ''): Integer;
var
  LIdx: Integer;
begin
  Result := 0;
  for LIdx := 0 to High(GItems) do
    if (GItems[LIdx].Bucket = cbDeclare) and
       ((AName = '') or SameText(GItems[LIdx].Name, AName)) then
      Inc(Result);
end;

function DeclKind(const AName: string): TPasComplDecl;
var
  LIdx: Integer;
begin
  Result := cdNone;
  for LIdx := 0 to High(GItems) do
    if (GItems[LIdx].Bucket = cbDeclare) and
       SameText(GItems[LIdx].Name, AName) then
      Exit(GItems[LIdx].Decl);
end;

procedure DeclRowCases;
begin
  GDir := TPath.Combine(TPath.GetTempPath, 'pastree_complete_smoke_decl');
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  TDirectory.CreateDirectory(GDir);
  TFile.WriteAllText(TPath.Combine(GDir, 'extd.pas'), DECL_EXT);
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'),
    DECL_HEAD + '  TDummy = class' + DECL_TAIL);
  GProj := TPasSemaProject.Create(pfWin32, [GDir], []);
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  GCounter.Ok('declaration rows mini-project analyzed', GProjMid >= 0);

  // An empty line of a class over an ancestor of another unit: what it may
  // override, each overload a row (12.2.1; dcc 37.0 compiles every text).
  ProjCase(DECL_HEAD + '  TDer = class(TExtMid)'#10'  public'#10 +
    '    procedure Ov(A: Integer); override;'#10'    |' + DECL_TAIL);
  GCounter.Ok('an override of the nearest ancestor''s override',
    (DeclText('ProtV') = 'procedure ProtV; override;') and
    (DeclKind('ProtV') = cdOverride) and (DeclCount('ProtV') = 1));
  GCounter.Ok('a virtual method of the direct ancestor',
    DeclText('Hidden') = 'procedure Hidden; override;');
  GCounter.Ok('a strict protected dynamic method, parameters as written',
    DeclText('SProtV') = 'procedure SProtV(var X: Integer); override;');
  GCounter.Ok('a virtual constructor',
    DeclText('Create') = 'constructor Create(AOwner: TObject); override;');
  GCounter.Ok('the destructor',
    DeclText('Destroy') = 'destructor Destroy; override;');
  GCounter.Ok('a virtual class method',
    DeclText('Make') = 'class function Make: TExtBase; override;');
  GCounter.Ok('the overload not overridden yet, without `overload`',
    (DeclCount('Ov') = 1) and
    (DeclText('Ov') = 'procedure Ov(const A: string); override;'));
  GCounter.Ok('an override leaves the calling convention out',
    DeclText('Conv') = 'function Conv(X: Integer): Integer; override;');
  GCounter.Ok('an abstract method, no `abstract`',
    DeclText('Abs') = 'procedure Abs; override;');
  GCounter.Ok('no private or strict private method of another unit',
    (DeclCount('PrivV') = 0) and (DeclCount('SPrivV') = 0));
  GCounter.Ok('no plain, static, final or message method',
    (DeclCount('Plain') = 0) and (DeclCount('Reg') = 0) and
    (DeclCount('Fin') = 0) and (DeclCount('Msg') = 0));
  GCounter.Ok('the keywords stay, ahead of the rows',
    Has('private') and Has('procedure') and
    (BucketOf('private') = cbKeyword) and (Ord(cbDeclare) > Ord(cbKeyword)));
  GCounter.Ok('a row names the ancestor''s declaration',
    (ItemNamed('Hidden').Mid >= 0) and (ItemNamed('Hidden').Sym <> NIL_SYM) and
    (GComp.ItemHeadWord(ItemNamed('Hidden')) = 'procedure'));
  // A class between that declares the name without `overload` ends the
  // search (E2170 for an override below it).
  ProjCase(DECL_HEAD + '  TDer = class(TExtHide)'#10'    |' + DECL_TAIL);
  GCounter.Ok('no override past a hiding declaration',
    (DeclCount('Hidden') = 0) and (DeclCount('ProtV') = 1));
  // Private is the unit's (dcc 37.0: E2137 in another unit); strict private
  // never (E2137 in its own unit too).
  ProjCase(DECL_HEAD + '  TLoc = class'#10'  private'#10 +
    '    procedure LP; virtual;'#10'  strict private'#10 +
    '    procedure LSP; virtual;'#10'  end;'#10 +
    '  TLoc2 = class(TLoc)'#10'    |' + DECL_TAIL);
  GCounter.Ok('a private virtual method of the own unit, not a strict one',
    (DeclText('LP') = 'procedure LP; override;') and (DeclCount('LSP') = 0) and
    (ItemNamed('LP').Mid = -1));
  // After a visibility word, and with a prefix typed: the whole text.
  for var LAt in ['  protected'#10'    |', '  strict private'#10'    |',
    '    Pro|', '    procedure Plain2;'#10'    |'] do
  begin
    ProjCase(DECL_HEAD + '  TDer = class(TExtMid)'#10 + LAt + DECL_TAIL);
    GCounter.Ok('rows at ' + StringReplace(LAt, #10, ' ', [rfReplaceAll]),
      (DeclText('ProtV') = 'procedure ProtV; override;') and
      (DeclText('Make') = 'class function Make: TExtBase; override;'));
  end;
  // After a typed head word: rows of that head and side, from the name.
  ProjCase(DECL_HEAD + '  TDer = class(TExtMid)'#10'    procedure |' + DECL_TAIL);
  GCounter.Ok('procedure |: instance procedures, from the name',
    (DeclText('ProtV') = 'ProtV; override;') and
    (DeclText('SProtV') = 'SProtV(var X: Integer); override;') and
    (DeclCount('Create') = 0) and (DeclCount('Make') = 0) and
    (DeclCount('Conv') = 0) and (DeclCount('Destroy') = 0));
  ProjCase(DECL_HEAD + '  TDer = class(TExtMid)'#10'    function Co|' + DECL_TAIL);
  GCounter.Ok('function Co|: instance functions',
    (DeclText('Conv') = 'Conv(X: Integer): Integer; override;') and
    (DeclCount('Make') = 0) and (DeclCount('ProtV') = 0));
  ProjCase(DECL_HEAD + '  TDer = class(TExtMid)'#10'    class function |' + DECL_TAIL);
  GCounter.Ok('class function |: class functions',
    (DeclText('Make') = 'Make: TExtBase; override;') and (DeclCount = 1));
  ProjCase(DECL_HEAD + '  TDer = class(TExtMid)'#10'    class |' + DECL_TAIL);
  GCounter.Ok('class |: class methods, from the head word',
    (DeclText('Make') = 'function Make: TExtBase; override;') and
    (DeclCount = 1) and Has('procedure'));
  ProjCase(DECL_HEAD + '  TDer = class(TExtMid)'#10'    constructor |' + DECL_TAIL);
  GCounter.Ok('constructor |',
    (DeclText('Create') = 'Create(AOwner: TObject); override;') and
    (DeclCount = 1));
  ProjCase(DECL_HEAD + '  TDer = class(TExtMid)'#10'    destructor Dest|' + DECL_TAIL);
  GCounter.Ok('destructor Dest|',
    (DeclText('Destroy') = 'Destroy; override;') and (DeclCount = 1));
  // A generic ancestor: the instance's arguments written in (16.3).
  ProjCase(DECL_HEAD + '  TInts = class(TGenBase<Integer>)'#10'    |' + DECL_TAIL);
  GCounter.Ok('TGenBase<Integer>: T written as Integer',
    (DeclText('Add') = 'procedure Add(const Item: Integer); override;') and
    (DeclText('Get') = 'function Get(Index: Integer): Integer; override;') and
    (DeclText('Pair') = 'function Pair: TArray<Integer>; override;'));
  ProjCase(DECL_HEAD + '  TMine<K> = class(TGenBase<K>)'#10'    |' + DECL_TAIL);
  GCounter.Ok('TGenBase<K> in a generic class: the class''s own parameter',
    DeclText('Add') = 'procedure Add(const Item: K); override;');
  ProjCase(DECL_HEAD + '  TBytes2 = class(TMidG<Byte>)'#10'    |' + DECL_TAIL);
  GCounter.Ok('through a generic class between',
    (DeclText('Add') = 'procedure Add(const Item: Byte); override;') and
    (DeclText('Pair') = 'function Pair: TArray<Byte>; override;'));
  ProjCase(DECL_HEAD + '  TLocG<T> = class'#10 +
    '    procedure Put(const V: T; N: Integer); virtual;'#10'  end;'#10 +
    '  TLocD = class(TLocG<string>)'#10'    |' + DECL_TAIL);
  GCounter.Ok('a generic ancestor of the buffer',
    DeclText('Put') = 'procedure Put(const V: string; N: Integer); override;');
  ProjCase(DECL_HEAD + '  TIntAlias = TGenBase<Integer>;'#10 +
    '  TViaAlias = class(TIntAlias)'#10'    |' + DECL_TAIL);
  GCounter.Ok('through an alias of an instance',
    DeclText('Add') = 'procedure Add(const Item: Integer); override;');

  // The interfaces the class lists (14.2.1): what nothing implements yet.
  ProjCase(DECL_HEAD + '  TImp = class(TExtMid, IChild)'#10'  public'#10 +
    '    procedure ChildA(const S: string);'#10'    |' + DECL_TAIL);
  GCounter.Ok('an ancestor interface''s method, its calling convention kept',
    (DeclText('RootF') = 'function RootF(X: Integer): string; stdcall;') and
    (DeclKind('RootF') = cdImplement));
  GCounter.Ok('an inherited protected method implements',
    DeclCount('RootA') = 0);
  GCounter.Ok('a method the class declares implements',
    DeclCount('ChildA') = 0);
  GCounter.Ok('the interface''s overloads say `overload`',
    (DeclCount('Over') = 2) and
    (DeclText('Over', 'Integer') = 'procedure Over(A: Integer); overload;') and
    (DeclText('Over', 'string') = 'procedure Over(const A: string); overload;'));
  GCounter.Ok('the overrides are listed beside them',
    DeclText('ProtV') = 'procedure ProtV; override;');
  // A resolution clause maps its method (14.2.2); a declared method of
  // another signature does not implement.
  ProjCase(DECL_HEAD + '  TImp = class(TExtMid, IChild)'#10'  public'#10 +
    '    procedure IChild.ChildA = DoChild;'#10 +
    '    procedure DoChild(const S: string);'#10 +
    '    function RootF(X: string): string; stdcall;'#10'    |' + DECL_TAIL);
  GCounter.Ok('a method a resolution clause maps is no row',
    DeclCount('ChildA') = 0);
  GCounter.Ok('a method of another signature does not implement',
    DeclText('RootF') = 'function RootF(X: Integer): string; overload; stdcall;');
  // An ancestor class that lists the interface implements it.
  ProjCase(DECL_HEAD + '  TImp = class(TExtImpl, IChild)'#10'    |' + DECL_TAIL);
  GCounter.Ok('an interface an ancestor class lists is implemented',
    (DeclCount('RootF') = 0) and (DeclCount('RootA') = 0) and
    (DeclText('ChildA') = 'procedure ChildA(const S: string);'));
  ProjCase(DECL_HEAD + '  TImp = class(TExtImpl, IRoot)'#10'    |' + DECL_TAIL);
  GCounter.Ok('an interface listed again has its methods',
    (DeclCount('RootF') = 0) and (DeclCount('RootA') = 0) and
    (DeclCount('ProtV') = 1));
  // A delegated interface (14.4.1) asks for nothing, its ancestors too.
  ProjCase(DECL_HEAD + '  TImp = class(TExtMid, IChild, IGen<Integer>)'#10 +
    '  private'#10'    FInner: IChild;'#10'  public'#10 +
    '    property Inner: IChild read FInner implements IChild;'#10'    |' +
    DECL_TAIL);
  GCounter.Ok('a delegated interface is no row',
    (DeclCount('ChildA') = 0) and (DeclCount('Over') = 0) and
    (DeclCount('RootF') = 0));
  GCounter.Ok('a generic interface: the argument written in',
    DeclText('Value') = 'function Value: Integer;');
  // After a typed head word: the interface's methods of that head, and the
  // interface names a resolution clause starts with stay.
  ProjCase(DECL_HEAD + '  TImp = class(TExtMid, IChild)'#10'    function |' +
    DECL_TAIL);
  GCounter.Ok('function |: the interface''s functions, from the name',
    (DeclText('RootF') = 'RootF(X: Integer): string; stdcall;') and
    (DeclCount('ChildA') = 0) and Has('IChild'));
  ProjCase(DECL_HEAD + '  TImp = class(TExtMid, IChild)'#10'    class procedure |' +
    DECL_TAIL);
  GCounter.Ok('class procedure |: a class method implements nothing',
    DeclCount = 0);
  // An interface of the buffer, with an ancestor interface.
  ProjCase(DECL_HEAD + '  ILocA = interface'#10'    procedure LA;'#10'  end;'#10 +
    '  ILocB = interface(ILocA)'#10'    function LB(const S: string = ''''): Boolean; safecall;'#10 +
    '  end;'#10'  TLocImp = class(TExtMid, ILocB)'#10'    |' + DECL_TAIL);
  GCounter.Ok('an interface of the buffer and its ancestor',
    (DeclText('LA') = 'procedure LA;') and
    (DeclText('LB') = 'function LB(const S: string = ''''): Boolean; safecall;') and
    (ItemNamed('LB').Mid = -1));

  // Nothing to declare: a record, an interface, a class with no ancestor
  // that has a virtual method; and no row outside a member's start.
  ProjCase(DECL_HEAD + '  TRec = record'#10'    |' + DECL_TAIL);
  GCounter.Ok('a record has no declaration rows',
    (DeclCount = 0) and Has('case') and Has('procedure'));
  ProjCase(DECL_HEAD + '  IMine = interface(IChild)'#10'    |' + DECL_TAIL);
  GCounter.Ok('an interface has no declaration rows',
    (DeclCount = 0) and Has('procedure'));
  ProjCase(DECL_HEAD + '  TPlainC = class'#10'    procedure M; virtual;'#10 +
    '    |' + DECL_TAIL);
  GCounter.Ok('a class with nothing above has no declaration rows',
    (DeclCount = 0) and Has('private'));
  ProjCase(DECL_HEAD + '  TDer = class(TExtMid)'#10'    F: |' + DECL_TAIL);
  GCounter.Ok('a field''s type position is a type position still',
    (DeclCount = 0) and (GCtx = ccType) and Has('TExtBase'));
  ProjCase(DECL_HEAD + '  TDer = class(TExtMid)'#10 +
    '    procedure M(A: |);' + DECL_TAIL);
  GCounter.Ok('a parameter''s type position has no declaration rows',
    (DeclCount = 0) and Has('TExtBase'));
  ProjCase(DECL_HEAD + '  TDer = class(TExtMid)'#10'    procedure M;'#10'  end;'#10 +
    'implementation'#10'procedure |'#10'end.'#10);
  GCounter.Ok('an implementation heading has no declaration rows',
    (DeclCount = 0) and Has('TDer'));
  GComp.Free;
  GComp := nil;
  GProj.Free;
  GProj := nil;
  GProjMid := -1;
  TDirectory.Delete(GDir, True);
end;

begin
  GSM := TPasSourceManager.Create([]);
  GDefines := TPasDefines.Create(['MSWINDOWS', 'WIN32']);
  GPP := TPasPreprocessor.Create(GSM, GDefines);
  GCounter.Init;

  // --- dot completion, empty prefix -----------------------------------------
  CaretCase(FIXTURE_HEAD + '  Foo.|'#10 + FIXTURE_TAIL);
  GCounter.Ok('Foo.| classifies ckAfterDot', GHit and (GInfo.Kind = ckAfterDot));
  GCounter.Ok('Foo.| base is the Foo expression', DotBaseText = 'Foo');
  GCounter.Ok('Foo.| scope sees the local', ScopeSees('foo'));
  GCounter.Ok('Foo.| scope sees the unit global through the chain',
    ScopeSees('gtotal'));
  GCounter.Ok('Foo.| prefix is empty', GInfo.Prefix = '');

  // The parser adopts the NEXT LINE's identifier as the member name (`Foo.X`
  // out of `Foo.` + `X := 1;`). The caret answer must be immune: still a dot
  // position, still base Foo - the stolen name is what completion REPLACES.
  CaretCase(FIXTURE_HEAD + '  Foo.|'#10'  GTotal := 1;'#10 + FIXTURE_TAIL);
  GCounter.Ok('next-line theft: still ckAfterDot',
    GHit and (GInfo.Kind = ckAfterDot));
  GCounter.Ok('next-line theft: base is still Foo', DotBaseText = 'Foo');

  // A caret past the end of the line (virtual space) clamps to the line end.
  // Reuses the previous fixture's analysis, re-asking at a far column of the
  // `  Foo.` line (line 14 of the fixture).
  CaretCase(FIXTURE_HEAD + '  Foo.|'#10 + FIXTURE_TAIL);
  GHit := GComp.CaretAt(14, 200, GInfo);
  GCounter.Ok('caret past EOL clamps and still answers ckAfterDot',
    GHit and (GInfo.Kind = ckAfterDot) and (DotBaseText = 'Foo'));

  // Virtual space on a NON-LAST line (code audit 2026-08-31, finding 2.8.1).
  // The clamp used LineStarts[ALine], which is the next line's first
  // character - already past the break - so the caret landed on the FOLLOWING
  // line: a line ending in an identifier never classified as ckIdent, and the
  // replace span pointed at the wrong line's column 1.
  CaretCase(FIXTURE_HEAD + '  GTotal|'#10'  GTotal := 1;'#10 + FIXTURE_TAIL);
  GCounter.Ok('virtual space: the exact-EOL caret is a prefix position',
    GHit and (GInfo.Kind = ckIdent) and (GInfo.Prefix = 'GTotal'));
  GHit := GComp.CaretAt(14, 200, GInfo);
  GCounter.Ok('virtual space: a caret far past EOL clamps to the LINE END, '
    + 'not onto the next line',
    GHit and (GInfo.Kind = ckIdent) and (GInfo.Prefix = 'GTotal') and
    (GInfo.PrefixColFrom = 3));

  // --- dot completion, prefix being typed ------------------------------------
  CaretCase(FIXTURE_HEAD + '  Foo.Ba|'#10 + FIXTURE_TAIL);
  GCounter.Ok('Foo.Ba| classifies ckIdent', GHit and (GInfo.Kind = ckIdent));
  GCounter.Ok('Foo.Ba| prefix is Ba', GInfo.Prefix = 'Ba');
  GCounter.Ok('Foo.Ba| base is Foo', DotBaseText = 'Foo');

  // Mid-word invocation: the prefix stops at the caret, the replace range
  // covers the whole word.
  CaretCase(FIXTURE_HEAD + '  Foo.X| := 1;'#10 + FIXTURE_TAIL);
  GCounter.Ok('Foo.X| prefix is X', GHit and (GInfo.Prefix = 'X'));
  GCounter.Ok('Foo.X| replace range is one column wide',
    GInfo.PrefixColTo = GInfo.PrefixColFrom + 1);

  CaretCase(FIXTURE_HEAD + '  GTo|tal := 1;'#10 + FIXTURE_TAIL);
  GCounter.Ok('GTo|tal prefix stops at the caret',
    GHit and (GInfo.Kind = ckIdent) and (GInfo.Prefix = 'GTo'));
  GCounter.Ok('GTo|tal replace range covers the whole word',
    GInfo.PrefixColTo - GInfo.PrefixColFrom = 6);
  GCounter.Ok('GTo|tal is not a member position', GInfo.DotBase = NIL_NODE);

  // A RESERVED word under the caret is still a prefix (`th` of `then`) - the
  // candidate list legitimately contains keywords.
  CaretCase(FIXTURE_HEAD + '  if True th|en GTotal := 1;'#10 + FIXTURE_TAIL);
  GCounter.Ok('caret inside a keyword is a prefix',
    GHit and (GInfo.Kind = ckIdent) and (GInfo.Prefix = 'th'));

  // --- fresh (empty-prefix) positions ----------------------------------------
  CaretCase(FIXTURE_HEAD + '  |'#10'  GTotal := 1;'#10 + FIXTURE_TAIL);
  GCounter.Ok('statement position classifies ckFresh',
    GHit and (GInfo.Kind = ckFresh));
  GCounter.Ok('statement position scope sees the local', ScopeSees('foo'));

  CaretCase(
    'unit u;'#10 +
    'interface'#10 +
    '|'#10 +
    'implementation'#10 +
    'end.'#10);
  GCounter.Ok('interface-section caret classifies ckFresh',
    GHit and (GInfo.Kind = ckFresh));
  GCounter.Ok('interface-section caret lands in the unit scope',
    (GInfo.Scope <> NIL_SCOPE) and
    (GModel.Scopes[GInfo.Scope].Kind = sckUnit));

  // --- struct context ---------------------------------------------------------
  CaretCase(
    'unit u;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TFoo = class'#10 +
    '    FBar: Integer;'#10 +
    '    |'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'end.'#10);
  GCounter.Ok('caret inside a class declaration sees the struct',
    GHit and (StructName = 'TFoo'));

  CaretCase(
    'unit u;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TFoo = class'#10 +
    '    procedure M;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'procedure TFoo.M;'#10 +
    'begin'#10 +
    '  |'#10 +
    'end;'#10 +
    'end.'#10);
  GCounter.Ok('caret inside a method body sees the struct (Self context)',
    GHit and (StructName = 'TFoo'));
  GCounter.Ok('caret inside a method body has an enclosing routine',
    GInfo.Routine <> NIL_NODE);

  // --- refusals ---------------------------------------------------------------
  CaretCase(FIXTURE_HEAD + '  { a comm|ent }'#10 + FIXTURE_TAIL);
  GCounter.Ok('caret inside a comment refuses', not GHit);

  CaretCase(FIXTURE_HEAD + '  GTotal := Ord(''a|b'');'#10 + FIXTURE_TAIL);
  GCounter.Ok('caret inside a string literal refuses', not GHit);

  CaretCase(FIXTURE_HEAD + '  GTotal := 12|34;'#10 + FIXTURE_TAIL);
  GCounter.Ok('caret inside a number literal refuses', not GHit);

  CaretCase(FIXTURE_HEAD +
    '{$IFDEF NEVER_DEFINED}'#10'  Foo|'#10'{$ENDIF}'#10 + FIXTURE_TAIL);
  GCounter.Ok('caret in an $IFDEF''d-out region refuses', not GHit);

  CaretCase('|unit u;'#10'interface'#10'implementation'#10'end.'#10);
  GCounter.Ok('caret at the very start of the file refuses', not GHit);

  // After the final `end.` dot there is no member access: an after-dot
  // classification with NO base - the classifier upstairs sees DotBase =
  // NIL_NODE and offers nothing.
  CaretCase('unit u;'#10'interface'#10'implementation'#10'end.|'#10);
  GCounter.Ok('the end. dot is after-dot with no base',
    GHit and (GInfo.Kind = ckAfterDot) and (GInfo.DotBase = NIL_NODE));

  // ======== stage C: context classification + bridged collection ==========
  GDir := TPath.Combine(TPath.GetTempPath, 'pastree_complete_smoke');
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  TDirectory.CreateDirectory(GDir);
  TFile.WriteAllText(TPath.Combine(GDir, 'exta.pas'), EXTA_UNIT);
  // Never used by anything: only the search-path directory scan can offer
  // this one in a uses clause (the analyzed closure cannot).
  TFile.WriteAllText(TPath.Combine(GDir, 'Unused.Extb.pas'),
    'unit Unused.Extb;'#10'interface'#10'implementation'#10'end.'#10);
  TFile.WriteAllText(TPath.Combine(GDir, 'exth.pas'), EXTH_UNIT);
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'),
    PROJ_HEAD + PROJ_TAIL);
  GProj := TPasSemaProject.Create(pfWin32, [GDir], []);
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  GCounter.Ok('mini-project analyzed', GProjMid >= 0);

  // --- member completion on a bridged type ---------------------------------
  ProjCase(PROJ_HEAD + '  B.|'#10 + PROJ_TAIL);
  GCounter.Ok('B.| classifies ccMember', GHit and (GCtx = ccMember));
  GCounter.Ok('B.| lists the public method', Has('Pub'));
  GCounter.Ok('B.| lists the property', Has('Prop'));
  // In a descendant's method, an ancestor's protected member is reachable
  // through a value of a class this unit declares, not through a TBase
  // (dcc: E2362; local/probe-cc UB_viaA) - the caret struct descending
  // from TBase is not enough.
  GCounter.Ok('B.| hides the protected field of another unit''s class',
    not Has('FProt'));
  GCounter.Ok('B.| hides the private field of another unit',
    not Has('FSecret'));
  GCounter.Ok('B.| collapses the overload pair into one item',
    Has('Over') and (OverloadsOf('Over') = 1));

  // The parser steals the next line's identifier as the member name; the
  // LIST must be the same as for a clean trailing dot.
  ProjCase(PROJ_HEAD + '  B.|'#10'  ImplVar := 1;'#10 + PROJ_TAIL);
  GCounter.Ok('next-line theft: list still holds the members',
    GHit and (GCtx = ccMember) and Has('Pub'));

  // A call argument takes a value: the procedure Pub is none (an
  // intrinsic's untyped parameter, an overload's typed one).
  DotCase('if Assigned(B.|) then;', 'CF');
  DotCase('if Assigned(B.|', 'CF');
  DotCase('if Assigned(B.Pu|) then;', 'CF');
  DotCase('M.Over(1, B.|);');
  DotCase('M.Over(B.|, 1);', 'CF');
  DotCase('ImplVar := Ord(B.|);', 'CF');
  DotCase('ImplVar := B.| + 1;', 'CF');
  DotCase('ImplVar := 1 + B.|;', 'CF');
  // A condition expects a Boolean: the procedure Pub is no operand there.
  DotCase('if B.| then;', 'CF');
  DotCase('if not B.| then;', 'CF');
  DotCase('while B.| do;', 'CF');
  DotCase('if (B.|) then;', 'CF');
  DotCase('if (ImplVar = 1) and (B.|) then;', 'CF');
  // An index takes a value: the procedure Pub is none.
  DotCase('Arr[B.|] := nil;', 'CF');
  DotCase('ImplVar := [B.|];');
  // A `with` item and a raised object are values: the procedure Pub is none.
  DotCase('with B.| do;', 'CF');
  // A case selector takes an ordinal: the procedure Pub is none.
  DotCase('case B.| of 1: ; end;', 'CF');
  // A for bound takes the counter's type: the procedure Pub is no bound.
  DotCase('for ImplVar := B.| to 1 do;', 'CF');
  DotCase('raise B.|;', 'CF');
  // An untyped inline variable takes a value: the procedure Pub is none.
  DotCase('var V := B.|;', 'CF');
  DotCase('ImplVar := Ord(Assigned(B.|));', 'CF');
  DotCase('M.Over(TBase(B).|);', 'CF');
  // Write / Writeln take no procedure (dcc E2054).
  DotCase('Writeln(B.|);', 'CF');

  // Instance of the OWN class: own members + bridged inherited ones.
  ProjCase(PROJ_HEAD + '  M.|'#10 + PROJ_TAIL);
  GCounter.Ok('M.| lists the own method', Has('Own'));
  GCounter.Ok('M.| lists the inherited method', Has('Pub'));
  GCounter.Ok('M.| lists the inherited protected field (an own-unit class)',
    Has('FProt'));

  // Inside a HALF-OPEN with body (5.7): TMy is declared in the overlay, its
  // ancestor TBase in exta. The body must offer the own member AND the
  // inherited ones - the with is recorded as WithUnopened for exactly this
  // reason, and the with-target path reads the bridged type's members.
  ProjCase(PROJ_HEAD + '  with M do begin |'#10'  end;'#10 + PROJ_TAIL);
  GCounter.Ok('with M do | lists the own method', Has('Own'));
  GCounter.Ok('with M do | lists the inherited public method', Has('Pub'));
  GCounter.Ok('with M do | lists the inherited property', Has('Prop'));

  // Class-side (type reference): constructors and class methods, not
  // instance members.
  ProjCase(PROJ_HEAD + '  TBase.|'#10 + PROJ_TAIL);
  GCounter.Ok('TBase.| lists the constructor', Has('Create'));
  GCounter.Ok('TBase.| lists the class function', Has('CF'));
  GCounter.Ok('TBase.| hides instance methods', not Has('Pub'));
  GCounter.Ok('TBase.| hides instance fields', not Has('FProt'));

  // Generic instantiation declared in the OVERLAY.
  ProjCase(PROJ_HEAD + '  G.|'#10 + PROJ_TAIL);
  GCounter.Ok('G.| lists the generic''s method', Has('Put'));

  // Indexing and dereferencing in the OVERLAY (no ExprTypeX cache there).
  ProjCase(PROJ_HEAD + '  Arr[0].|'#10 + PROJ_TAIL);
  GCounter.Ok('Arr[0].| lists the element type''s members', Has('Pub'),
    procedure
    begin
      Writeln('    ctx=', Ord(GCtx), ' items=', Length(GItems));
      for var LFi := 0 to High(GItems) do
        Writeln('      ', GItems[LFi].Name, ' mid=', GItems[LFi].Mid,
          ' sym=', GItems[LFi].Sym);
    end);
  ProjCase(PROJ_HEAD + '  PB^.|'#10 + PROJ_TAIL);
  GCounter.Ok('PB^.| lists the pointee''s members', Has('Pub'),
    procedure
    begin
      Writeln('    ctx=', Ord(GCtx), ' items=', Length(GItems));
    end);

  // `inherited |` - the ancestor's members, not the own class's.
  ProjCase(PROJ_HEAD + '  inherited |'#10 + PROJ_TAIL);
  GCounter.Ok('inherited | classifies ccInherited',
    GHit and (GCtx = ccInherited));
  GCounter.Ok('inherited | lists the ancestor method', Has('Pub'));
  GCounter.Ok('inherited | does not list the own method', not Has('Own'));

  // `goto |` - labels only.
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'implementation'#10 +
    'procedure P;'#10 +
    'label'#10 +
    '  Again;'#10 +
    'begin'#10 +
    '  Again:'#10 +
    '  goto |'#10 +
    'end;'#10 +
    'end.'#10);
  GCounter.Ok('goto | classifies ccLabel', GHit and (GCtx = ccLabel));
  GCounter.Ok('goto | lists the label', Has('Again'));
  GCounter.Ok('goto | lists nothing else', Length(GItems) = 1);

  // --- unqualified scope ----------------------------------------------------
  ProjCase(PROJ_HEAD + '  |'#10 + PROJ_TAIL);
  GCounter.Ok('body caret classifies ccStatement',
    GHit and (GCtx = ccStatement));
  GCounter.Ok('body: the local, as a local',
    Has('B') and (BucketOf('B') = cbLocal));
  GCounter.Ok('body: the own struct method through the join',
    Has('Own') and (BucketOf('Own') = cbStructMember));
  GCounter.Ok('body: the INHERITED method through the bridge',
    Has('Pub') and (BucketOf('Pub') = cbStructMember));
  GCounter.Ok('body: the implementation-section global', Has('ImplVar'));
  GCounter.Ok('body: the used unit''s routine, as an import',
    Has('ExtProc') and (BucketOf('ExtProc') = cbUses));
  GCounter.Ok('body: the used unit''s type', Has('TBase'));
  GCounter.Ok('body: a statement keyword', Has('begin'));
  GCounter.Ok('body: a compiler seed, as a builtin',
    Has('Integer') and (BucketOf('Integer') = cbBuiltin));

  // Interface-section caret: implementation names and implementation-only
  // uses must not leak (here: ImplVar).
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'uses exta;'#10 +
    '|'#10 +
    'implementation'#10 +
    'end.'#10);
  // (A declaration's start lists keywords alone since the pastree-lsp audit
  // 2026-12-11: the imports are checked at a type.)
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'uses exta;'#10 +
    'var V: |'#10 +
    'implementation'#10 +
    'end.'#10);
  GCounter.Ok('interface: uses imports visible', Has('TBase'));
  ProjCase('unit mainu;'#10'interface'#10'uses exta;'#10'|'#10 +
    'implementation'#10'end.'#10);
  GCounter.Ok('interface: declaration keywords', Has('type') and
    not Has('ExtProc'));

  // --- type position --------------------------------------------------------
  ProjCase(PROJ_HEAD + '  var X: |'#10 + PROJ_TAIL);
  GCounter.Ok('var X: classifies ccType', GHit and (GCtx = ccType));
  GCounter.Ok('type position lists types', Has('TBase') and Has('TMy'));
  GCounter.Ok('type position filters non-types', not Has('ExtProc'));
  GCounter.Ok('type position keyword', Has('array'));

  // A declaration's colon lists types alone, a heritage list the types it
  // can name (pastree-lsp, 2026-10-22).
  TypeSlotCase('var V: |;', 'TRec,TBase,IOwn,array', 'COwn,eA,ExtProc');
  TypeSlotCase('const C2: | = 1;', 'TRec,TBase', 'COwn,eA');
  TypeSlotCase('  TR2 = record F: |; end;', 'TRec,TBase', 'COwn,eA');
  TypeSlotCase('  TC2 = class procedure P(A: |); end;', 'TRec', 'COwn,eA');
  TypeSlotCase('  TC2 = class function F: |; end;', 'TRec', 'COwn,eA');
  TypeSlotCase('  TC2 = class property P: | read X; end;', 'TRec', 'COwn,eA');
  TypeSlotCase('  TSub = |;', 'COwn,eA,TRec', '');
  TypeSlotCase('  TNew = class(|);',
    'TBase,IOwn,TExtGen',
    'TRec,TEnum,Integer,string,COwn,eA,ExtProc,array,TSet,TNew');
  TypeSlotCase('  TNew = class(TBase, |);', 'IOwn',
    'TRec,TEnum,Integer,COwn');
  TypeSlotCase('  TNew = class(TB|);', 'TBase', 'TRec');
  TypeSlotCase('  INew = interface(|);', 'IOwn',
    'TBase,TObject,TRec,TEnum,Integer,array,INew');

  // --- uses clause ----------------------------------------------------------
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'uses |'#10 +
    'implementation'#10 +
    'end.'#10);
  GCounter.Ok('uses caret classifies ccUses', GHit and (GCtx = ccUses));
  GCounter.Ok('uses lists the known unit', Has('exta'));
  GCounter.Ok('uses lists the search-path unit nothing analyzed',
    Has('Unused.Extb'));

  // Dotted uses prefixes: the caret's prefix and replace-span must cover the
  // WHOLE dotted chain typed so far, not the last segment - a client filters
  // 'Unused.Ex' against 'Unused.Extb' and replaces the full name.
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'uses exta, Unused.Ex|'#10 +
    'implementation'#10 +
    'end.'#10);
  GCounter.Ok('dotted uses prefix spans the chain',
    GHit and (GCtx = ccUses) and (GInfo.Prefix = 'Unused.Ex'));
  GCounter.Ok('dotted uses replace-span starts at the first segment',
    GInfo.PrefixColFrom = 12);
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'uses Unused.|'#10 +
    'implementation'#10 +
    'end.'#10);
  GCounter.Ok('uses after-dot prefix carries the qualifier',
    GHit and (GInfo.Prefix = 'Unused.') and (GInfo.PrefixColFrom = 6));

  // --- property accessor positions (read/write signature filter) -----------
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'uses exta;'#10 +
    'type'#10 +
    '  TP = class(TBase)'#10 +
    '  private'#10 +
    '    FVal: Integer;'#10 +
    '    function GetVal: Integer;'#10 +
    '    procedure SetVal(AValue: Integer);'#10 +
    '  public'#10 +
    '    property Val: Integer read |'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'end.'#10);
  GCounter.Ok('read | classifies ccPropRead', GHit and (GCtx = ccPropRead));
  GCounter.Ok('read | lists the field', Has('FVal'));
  GCounter.Ok('read | lists the getter function', Has('GetVal'));
  GCounter.Ok('read | filters the procedure', not Has('SetVal'));
  GCounter.Ok('read | reaches the INHERITED field', Has('FProt'));
  GCounter.Ok('read | offers no keywords', not Has('nil'));
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'uses exta;'#10 +
    'type'#10 +
    '  TP = class(TBase)'#10 +
    '  private'#10 +
    '    FVal: Integer;'#10 +
    '    function GetVal: Integer;'#10 +
    '    procedure SetVal(AValue: Integer);'#10 +
    '  public'#10 +
    '    property Val: Integer read FVal write |'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'end.'#10);
  GCounter.Ok('write | classifies ccPropWrite', GHit and (GCtx = ccPropWrite));
  GCounter.Ok('write | lists the setter procedure', Has('SetVal'));
  GCounter.Ok('write | filters the function', not Has('GetVal'));
  GCounter.Ok('write | lists the field', Has('FVal'));

  // --- overlay-generic frames -----------------------------------------------
  // The generic's argument is an OVERLAY-declared type: the frame must close
  // by bridging TMy into this file's last-good model, so Get's T substitutes
  // and the chained dot lists TMy's members. (Used to stay an open generic.)
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'uses exta;'#10 +
    'type'#10 +
    '  TMy = class(TBase)'#10 +
    '  public'#10 +
    '    procedure Own;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'procedure P;'#10 +
    'var'#10 +
    '  GM: TExtGen<TMy>;'#10 +
    'begin'#10 +
    '  GM.Get.|'#10 +
    'end;'#10 +
    'end.'#10);
  GCounter.Ok('overlay-generic frame closes: chained dot sees the arg type',
    GHit and (GCtx = ccMember) and Has('Own'));
  GCounter.Ok('overlay-generic frame: inherited members through the arg',
    Has('Pub'));

  // --- overlay visibility (code audit 2026-08-31, finding 3.7) ---------------
  // The overlay-side member collection applied NO visibility filter, so a
  // strict private member of a same-unit class was offered from outside its
  // declaring class - the one rule `strict` exists to state.
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'uses exta;'#10 +
    'type'#10 +
    '  TVis = class'#10 +
    '  strict private'#10 +
    '    FSecret: Integer;'#10 +
    '  private'#10 +
    '    FFriend: Integer;'#10 +
    '  public'#10 +
    '    FOpen: Integer;'#10 +
    '  end;'#10 +
    '  TOther = class'#10 +
    '    procedure Use;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'procedure TOther.Use;'#10 +
    'var V: TVis;'#10 +
    'begin'#10 +
    '  V.|'#10 +
    'end;'#10 +
    'end.'#10);
  GCounter.Ok('overlay visibility: public members are offered',
    GHit and (GCtx = ccMember) and Has('FOpen'));
  GCounter.Ok('overlay visibility: same-unit private still is (friend rule)',
    Has('FFriend'));
  GCounter.Ok('overlay visibility: STRICT private is not',
    not Has('FSecret'));

  // --- keyword rows carry skKeyword ------------------------------------------
  ProjCase(PROJ_HEAD + '  |'#10 + PROJ_TAIL);
  GCounter.Ok('keyword rows carry skKeyword',
    Has('begin') and (ItemNamed('begin').Kind = skKeyword));

  // ======== sec. 8D: doc comments =================================================
  // Overlay-declared members: the marker strips, lines join, an ordinary //
  // is not doc, a blank line breaks attachment, an attribute group between
  // the doc and the declaration does not.
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'uses exta;'#10 +
    'type'#10 +
    '  TDoc = class'#10 +
    '  public'#10 +
    '    /// <summary>Frobnicates the doodad.</summary>'#10 +
    '    /// <param name="ACount">How many.</param>'#10 +
    '    procedure Frob(ACount: Integer);'#10 +
    '    // not doc'#10 +
    '    procedure Plain;'#10 +
    '    /// Detached by a blank line.'#10 +
    ''#10 +
    '    procedure Detached;'#10 +
    '    /// Above the attribute.'#10 +
    '    [Deprecated]'#10 +
    '    procedure Attr;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'procedure P;'#10 +
    'var D: TDoc;'#10 +
    'begin'#10 +
    '  D.|'#10 +
    'end;'#10 +
    'end.'#10);
  GCounter.Ok('doc: two /// lines strip and join',
    GComp.ItemDocComment(ItemNamed('Frob')) =
      '<summary>Frobnicates the doodad.</summary>'#10 +
      '<param name="ACount">How many.</param>');
  GCounter.Ok('doc: an ordinary // comment is not doc',
    GComp.ItemDocComment(ItemNamed('Plain')) = '');
  GCounter.Ok('doc: a blank line breaks attachment',
    GComp.ItemDocComment(ItemNamed('Detached')) = '');
  GCounter.Ok('doc: an attribute group between doc and decl is stepped over',
    GComp.ItemDocComment(ItemNamed('Attr')) = 'Above the attribute.');

  // Cross-unit: the doc travels through the bridge (exta's Pub), and the
  // project-level accessor answers the same from a (Mid, Sym) pair - the
  // hover path.
  ProjCase(PROJ_HEAD + '  B.|'#10 + PROJ_TAIL);
  GCounter.Ok('doc: a BRIDGED member''s doc comes from its own unit',
    GComp.ItemDocComment(ItemNamed('Pub')) = 'Public method of TBase.');
  GCounter.Ok('doc: SymDocComment answers the same for the hover path',
    GProj.SymDocComment(ItemNamed('Pub').Mid, ItemNamed('Pub').Sym) =
      'Public method of TBase.');
  GCounter.Ok('doc: an undocumented member answers empty',
    GComp.ItemDocComment(ItemNamed('Prop')) = '');
  GCounter.Ok('doc: a builtin answers empty',
    GProj.SymDocComment(-1, 0) = '');

  // B51 (A1-17): the doc of an enum value is its own line's, not its type's;
  // `class` before a class member, `class var`, and the section word before
  // a section's first declaration written on the same line sit outside the
  // declaration's span and are crossed.
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'type'#10 +
    '  /// Doc of TColor.'#10 +
    '  TColor = ('#10 +
    '    /// Doc of cRed.'#10 +
    '    cRed,'#10 +
    '    cGreen);'#10 +
    '/// The answer.'#10 +
    'const Answer = 42;'#10 +
    '/// Doc of GVal.'#10 +
    'var GVal: Integer;'#10 +
    '/// Doc of TBar.'#10 +
    'type TBar = Integer;'#10 +
    'implementation'#10 +
    'procedure P;'#10 +
    'begin'#10 +
    '  |'#10 +
    'end;'#10 +
    'end.'#10);
  GCounter.Ok('doc B51: an enum value shows its own doc',
    Has('cRed') and (GComp.ItemDocComment(ItemNamed('cRed')) = 'Doc of cRed.'));
  GCounter.Ok('doc B51: an undocumented enum value shows none, not its type''s',
    Has('cGreen') and (GComp.ItemDocComment(ItemNamed('cGreen')) = ''));
  GCounter.Ok('doc B51: the enum type keeps its doc',
    GComp.ItemDocComment(ItemNamed('TColor')) = 'Doc of TColor.');
  GCounter.Ok('doc B51: `const Answer` on the section line',
    GComp.ItemDocComment(ItemNamed('Answer')) = 'The answer.');
  GCounter.Ok('doc B51: `var GVal` on the section line',
    GComp.ItemDocComment(ItemNamed('GVal')) = 'Doc of GVal.');
  GCounter.Ok('doc B51: `type TBar` on the section line',
    GComp.ItemDocComment(ItemNamed('TBar')) = 'Doc of TBar.');
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TDoc = class'#10 +
    '  public'#10 +
    '    /// Doc of Create2.'#10 +
    '    class function Create2: TDoc;'#10 +
    '    /// Doc of CVar.'#10 +
    '    class var CVar: Integer;'#10 +
    '    /// Doc of CProp.'#10 +
    '    class property CProp: Integer read CVar;'#10 +
    '    /// Doc of Plain.'#10 +
    '    procedure Plain;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'procedure P;'#10 +
    'var D: TDoc;'#10 +
    'begin'#10 +
    '  D.|'#10 +
    'end;'#10 +
    'end.'#10);
  GCounter.Ok('doc B51: a class function',
    GComp.ItemDocComment(ItemNamed('Create2')) = 'Doc of Create2.');
  GCounter.Ok('doc B51: a class var',
    GComp.ItemDocComment(ItemNamed('CVar')) = 'Doc of CVar.');
  GCounter.Ok('doc B51: a class property',
    GComp.ItemDocComment(ItemNamed('CProp')) = 'Doc of CProp.');
  GCounter.Ok('doc B51: a plain method (control)',
    GComp.ItemDocComment(ItemNamed('Plain')) = 'Doc of Plain.');

  // ======== sec. 8A: per-item accessors ==========================================
  ProjCase(PROJ_HEAD + '  B.|'#10 + PROJ_TAIL);
  GCounter.Ok('ItemParamsText: parameterless method answers empty',
    GComp.ItemParamsText(ItemNamed('Pub')) = '');
  GCounter.Ok('ItemHasParams: parameterless method answers False',
    not GComp.ItemHasParams(ItemNamed('Pub')));
  GCounter.Ok('ItemParamsText: the first-listed overload''s params',
    GComp.ItemParamsText(ItemNamed('Over')) = '(A: Integer)');
  GCounter.Ok('ItemHasParams: a routine with a parameter answers True',
    GComp.ItemHasParams(ItemNamed('Over')));

  // A text-demoted unit (audit C1-35): a row's head word and has-params are
  // read from symbols and nodes - asked of every row, they rehydrated it;
  // the parameter text does rehydrate it.
  GProj.DemoteText([TPath.Combine(GDir, 'mainu.pas')]);
  var LExtA := -1;
  for var LMi := 0 to GProj.ModelCount - 1 do
    if SameText(TPath.GetFileName(GProj.ModelFile(LMi)), 'exta.pas') then
      LExtA := LMi;
  ProjCase(PROJ_HEAD + '  B.|'#10 + PROJ_TAIL);
  GCounter.Ok('demoted: exta is demoted, B.| still lists Over',
    (LExtA >= 0) and GProj.Model(LExtA).Demoted and Has('Over'));
  GCounter.Ok('demoted: head word and has-params from the symbols',
    (GComp.ItemHeadWord(ItemNamed('Over')) = 'procedure') and
    GComp.ItemHasParams(ItemNamed('Over')) and
    not GComp.ItemHasParams(ItemNamed('Pub')));
  GCounter.Ok('demoted: ...without rehydrating exta',
    GProj.Model(LExtA).Demoted);
  GCounter.Ok('demoted: the params text rehydrates it',
    (GComp.ItemParamsText(ItemNamed('Over')) = '(A: Integer)') and
    not GProj.Model(LExtA).Demoted);

  // Empty `()` must answer False (the auto-parenthesis driver), and a
  // multi-line list must collapse to one display line.
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'implementation'#10 +
    'procedure Q();'#10'begin'#10'end;'#10 +
    'procedure R(const S: string;'#10 +
    '  N: Integer);'#10'begin'#10'end;'#10 +
    'procedure P;'#10 +
    'begin'#10 +
    '  |'#10 +
    'end;'#10 +
    'end.'#10);
  GCounter.Ok('ItemHasParams: empty () answers False',
    Has('Q') and not GComp.ItemHasParams(ItemNamed('Q')));
  GCounter.Ok('ItemParamsText: empty () answers empty',
    GComp.ItemParamsText(ItemNamed('Q')) = '');
  GCounter.Ok('ItemParamsText: multi-line list collapses to one line',
    GComp.ItemParamsText(ItemNamed('R')) = '(const S: string; N: Integer)');
  // sec. 8C: a compiler seed answers the curated display signature.
  GCounter.Ok('ItemParamsText: builtin answers the curated signature',
    GComp.ItemParamsText(ItemNamed('SetLength')) =
      '(var S; NewLength: NativeInt)');
  GCounter.Ok('ItemHasParams: builtin takes-arguments flag',
    GComp.ItemHasParams(ItemNamed('SetLength')));
  GCounter.Ok('ItemHasParams: optional-only builtin answers False',
    Has('Exit') and not GComp.ItemHasParams(ItemNamed('Exit')));

  // ======== sec. 8B: CallAt ======================================================
  // The bridged member call, both overloads as separate signatures.
  CallCase(PROJ_HEAD + '  B.Over(|'#10 + PROJ_TAIL);
  GCounter.Ok('B.Over(| answers', GHit);
  GCounter.Ok('B.Over(| finds the ( position',
    (GCall.OpenLine = 22) and (GCall.OpenCol = 9));
  GCounter.Ok('B.Over(| argument 0', GCall.ArgIndex = 0);
  GCounter.Ok('B.Over(| reports BOTH overloads as separate targets',
    TargetsNamed('Over') = 2);
  GCounter.Ok('B.Over(| first overload params',
    TargetOf('Over').ParamsText = '(A: Integer)');
  GCounter.Ok('B.Over(| head word', TargetOf('Over').HeadWord = 'procedure');

  // Active argument: top-level commas; a nested call binds to ITS name.
  CallCase(PROJ_HEAD + '  B.Over(1, |'#10 + PROJ_TAIL);
  GCounter.Ok('B.Over(1, | argument 1', GHit and (GCall.ArgIndex = 1));
  CallCase(PROJ_HEAD + '  B.Over(Ord(|'#10 + PROJ_TAIL);
  GCounter.Ok('nested call: the INNERMOST call wins',
    GHit and (TargetsNamed('Ord') = 1));

  // The freshly typed CROSS-UNIT call - the gap the LSP interim cannot
  // close, and the reason CallAt exists (plan sec. 8B).
  CallCase(PROJ_HEAD + '  ExtProc(|'#10 + PROJ_TAIL);
  GCounter.Ok('freshly typed cross-unit call resolves through the bridge',
    GHit and (TargetsNamed('ExtProc') = 1));
  GCounter.Ok('cross-unit target lives in the project space',
    TargetOf('ExtProc').Mid >= 0);

  // A builtin callee renders the curated signature (sec. 8C through CallAt).
  CallCase(PROJ_HEAD + '  SetLength(|'#10 + PROJ_TAIL);
  GCounter.Ok('SetLength(| target params from the seed table',
    GHit and (TargetOf('SetLength').ParamsText =
      '(var S; NewLength: NativeInt)'));
  GCounter.Ok('SetLength(| is a procedure',
    GHit and (TargetOf('SetLength').HeadWord = 'procedure'));
  // The display result is the typers' shape (audit B2-15, D1-16): Hi is
  // Word (dcc - the table said Byte), High a function with no fixed result.
  CallCase(PROJ_HEAD + '  Hi(|'#10 + PROJ_TAIL);
  GCounter.Ok('Hi(| result is Word, a function',
    GHit and (TargetOf('Hi').ResultText = 'Word') and
    (TargetOf('Hi').HeadWord = 'function'));
  CallCase(PROJ_HEAD + '  High(|'#10 + PROJ_TAIL);
  GCounter.Ok('High(| has no fixed result but is a function',
    GHit and (TargetOf('High').ResultText = '') and
    (TargetOf('High').HeadWord = 'function'));
  CallCase(PROJ_HEAD + '  NameOf(|'#10 + PROJ_TAIL);
  GCounter.Ok('NameOf(| result is string',
    GHit and (TargetOf('NameOf').ResultText = 'string'));

  // A constructor is a target, with its head word.
  CallCase(PROJ_HEAD + '  TBase.Create(|'#10 + PROJ_TAIL);
  GCounter.Ok('TBase.Create(| resolves the constructor',
    GHit and (TargetOf('Create').HeadWord = 'constructor'));

  // A member call on an INDEXED base - the designator walk, not a name scan.
  CallCase(PROJ_HEAD + '  Arr[0].Pub(|'#10 + PROJ_TAIL);
  GCounter.Ok('Arr[0].Pub(| types the element and finds the method',
    GHit and (TargetsNamed('Pub') = 1));

  // Grouping parens and casts are stepped over to the enclosing call.
  CallCase(PROJ_HEAD + '  B.Over((1 + |'#10 + PROJ_TAIL);
  GCounter.Ok('grouping paren steps out to the call',
    GHit and (TargetsNamed('Over') = 2) and (GCall.ArgIndex = 0));
  CallCase(PROJ_HEAD + '  B.Over(Integer(|'#10 + PROJ_TAIL);
  GCounter.Ok('a cast steps out to the call',
    GHit and (TargetsNamed('Over') = 2));

  // The active overload (TPasCallInfo.ActiveTarget, 0.255.20): what the
  // call binds to over its arguments, or for a call still being typed the
  // overload the arguments so far fit best - not the first one with enough
  // parameters (6.3.1).
  CallCase(MIX_HEAD + '  S := Mix(1, ''two|'');'#10 + PROJ_TAIL);
  GCounter.Ok('ActiveTarget, a complete call: the analysis''s choice',
    GHit and (GCall.ActiveTarget = 2));
  CallCase(MIX_HEAD + '  S := Mix(''s'', |'#10 + PROJ_TAIL);
  GCounter.Ok('ActiveTarget, typed: a string first',
    GHit and (GCall.ActiveTarget = 3));
  CallCase(MIX_HEAD + '  S := Mix(1.5, |'#10 + PROJ_TAIL);
  GCounter.Ok('ActiveTarget, typed: a real first',
    GHit and (GCall.ActiveTarget = 4));
  CallCase(MIX_HEAD + '  S := Mix(I, S|'#10 + PROJ_TAIL);
  GCounter.Ok('ActiveTarget, typed: variables Integer, string',
    GHit and (GCall.ActiveTarget = 2));
  CallCase(MIX_HEAD + '  S := Mix(|'#10 + PROJ_TAIL);
  GCounter.Ok('ActiveTarget, no argument yet: the first',
    GHit and (GCall.ActiveTarget = 0));
  // Closed, but the caret's argument not written yet: not the analysis's
  // choice over `Mix('s', )`.
  CallCase(MIX_HEAD + '  S := Mix(''s'', |);'#10 + PROJ_TAIL);
  GCounter.Ok('ActiveTarget, closed, typed: a string first',
    GHit and (GCall.ActiveTarget = 3));
  CallCase(MIX_HEAD + '  S := Mix(1.5, |);'#10 + PROJ_TAIL);
  GCounter.Ok('ActiveTarget, closed, typed: a real first',
    GHit and (GCall.ActiveTarget = 4));
  // Declared in the interface, bodies below: the binding and the targets
  // are the same identities.
  CallCase(MIXI_HEAD + '  Writeln(Mix(I, |''two''));'#10 + PROJ_TAIL);
  GCounter.Ok('ActiveTarget, interface set, a closed call',
    GHit and (GCall.ActiveTarget = 2));
  CallCase(MIXI_HEAD + '  S := Mix(''s'', |'#10 + PROJ_TAIL);
  GCounter.Ok('ActiveTarget, interface set, typed: a string first',
    GHit and (GCall.ActiveTarget = 3));

  // A helper method on an UNTYPED constant or a literal. The constant has no
  // type node, so the overlay typed it as nothing and `CStr.Substring(` had no
  // target - signature help empty, Annotate arguments "the callee did not
  // resolve" - while Ctrl+click, through the analysis, went to Substring.
  // The helpers are active because the analyzed mainu (PROJ_HEAD) uses exth.
  CallCase(HELPER_HEAD + '  S := CStr.Substring(|'#10 + PROJ_TAIL);
  GCounter.Ok('untyped string constant: the string helper''s method',
    GHit and (TargetsNamed('Substring') = 1));
  CallCase(HELPER_HEAD + '  S := CChar.Twice(|'#10 + PROJ_TAIL);
  GCounter.Ok('untyped one-char constant: the Char helper''s method',
    GHit and (TargetsNamed('Twice') = 1));
  CallCase(HELPER_HEAD + '  S := CChar.Substring(|'#10 + PROJ_TAIL);
  GCounter.Ok('untyped one-char constant is a Char, not a string',
    GHit and (Length(GCall.Targets) = 0));
  CallCase(HELPER_HEAD + '  S := CSum.Substring(|'#10 + PROJ_TAIL);
  GCounter.Ok('untyped constant of a string sum: the string helper',
    GHit and (TargetsNamed('Substring') = 1));
  CallCase(HELPER_HEAD + '  S := ''lit''.Substring(|'#10 + PROJ_TAIL);
  GCounter.Ok('a string literal base: the string helper',
    GHit and (TargetsNamed('Substring') = 1));
  CallCase(HELPER_HEAD + '  S := CTyped.Substring(|'#10 + PROJ_TAIL);
  GCounter.Ok('typed constant (worked before): the string helper',
    GHit and (TargetsNamed('Substring') = 1));
  ProjCase(HELPER_HEAD + '  CStr.|'#10 + PROJ_TAIL);
  GCounter.Ok('CStr.| lists the string helper''s method',
    GHit and Has('Substring'));

  // Refusals: no call, and a DECLARATION's parameter list.
  CallCase(PROJ_HEAD + '  |'#10 + PROJ_TAIL);
  GCounter.Ok('statement caret is in no call', not GHit);
  CallCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'implementation'#10 +
    'procedure T(|'#10 +
    'end.'#10);
  GCounter.Ok('a declaration''s parameter list is not a call', not GHit);

  // ======== audit B49: candidates and caret context ==========================
  // B2-30: never the edited unit itself or System in a uses clause.
  ProjCase(StringReplace(PROJ_HEAD, 'uses exta, exth;', 'uses exta, exth, |;',
    []) + PROJ_TAIL);
  // ... nor a unit the clause already names (contexts L2, dcc 37: E2004).
  GCounter.Ok('B49 uses | offers no own unit, no System, no used unit',
    GHit and (GCtx = ccUses) and not Has('exta') and not Has('exth') and
    not Has('mainu') and not Has('System'));
  // The item being typed is not "already named": it is the name sought.
  ProjCase(StringReplace(PROJ_HEAD, 'uses exta, exth;', 'uses exth, ext|;',
    []) + PROJ_TAIL);
  GCounter.Ok('B49 uses ext| still offers the unused exta',
    GHit and (GCtx = ccUses) and Has('exta') and not Has('exth'));
  // ... and the implementation's clause skips the interface's units too.
  ProjCase(StringReplace(PROJ_HEAD, 'implementation', 'implementation'#10 +
    'uses |;', []) + PROJ_TAIL);
  GCounter.Ok('B49 implementation uses | skips the interface''s units',
    GHit and (GCtx = ccUses) and not Has('exta') and not Has('exth'));
  // B2-32: the unit qualifying itself reaches its implementation names.
  ProjCase(PROJ_HEAD + '  mainu.|'#10 + PROJ_TAIL);
  GCounter.Ok('B49 mainu.| lists the implementation var and the types',
    GHit and Has('ImplVar') and Has('TMy'));
  // E2-48: the dynamic-array pseudo-constructor; a heading's qualifier.
  ProjCase(PROJ_HEAD + '  TArr.|'#10 + PROJ_TAIL);
  GCounter.Ok('B49 TArr.| (a dynamic array type) offers Create',
    GHit and Has('Create'));
  ProjCase(StringReplace(PROJ_HEAD, 'procedure TMy.Own;',
    'procedure TMy.|Own;', []) + PROJ_TAIL);
  GCounter.Ok('B49 procedure TMy.| lists the declared method',
    GHit and Has('Own') and not Has('ImplVar'));
  // B2-34, D1-32: one innermost-first with walk - an inner opened record
  // with beats an outer unopened class with, as a with member.
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'uses exta;'#10 +
    'type'#10 +
    '  TRecW = record'#10 +
    '    Zeta: Integer;'#10 +
    '  end;'#10 +
    '  TFooW = class(TBase)'#10 +
    '    Zeta: string;'#10 +
    '    procedure Run;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'procedure TFooW.Run;'#10 +
    'var'#10 +
    '  R: TRecW;'#10 +
    '  F: TFooW;'#10 +
    'begin'#10 +
    '  with F do with R do Ze|'#10 +
    'end;'#10 +
    'end.'#10);
  GCounter.Ok('B49 with F do with R do Ze| is the record''s Zeta',
    GHit and Has('Zeta') and (ItemNamed('Zeta').Mid = -1) and
    (GModel.Scopes[GModel.Symbols[ItemNamed('Zeta').Sym].Scope].StructSym <>
      NIL_SYM) and
    (GModel.Symbols[GModel.Scopes[GModel.Symbols[ItemNamed('Zeta').Sym].
      Scope].StructSym].Name = 'TRecW') and
    (ItemNamed('Zeta').Bucket = cbWithMember));
  // E2-47, B2-29, B2-36: class operators and class constructors are never
  // offered; a unit's enum values rank as unit symbols.
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TE49 = (eAlpha, eBeta);'#10 +
    '  TVec = record'#10 +
    '    X: Integer;'#10 +
    '    class operator Add(const A, B: TVec): TVec;'#10 +
    '    class operator Implicit(const A: TVec): Integer;'#10 +
    '    function Len: Integer;'#10 +
    '  end;'#10 +
    '  TFoo49 = class'#10 +
    '    class constructor InitZz;'#10 +
    '    class destructor DoneZz;'#10 +
    '    procedure Run;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'class operator TVec.Add(const A, B: TVec): TVec;'#10'begin'#10'end;'#10 +
    'class operator TVec.Implicit(const A: TVec): Integer;'#10 +
    'begin'#10'end;'#10 +
    'function TVec.Len: Integer;'#10'begin'#10'end;'#10 +
    'class constructor TFoo49.InitZz;'#10'begin'#10'end;'#10 +
    'class destructor TFoo49.DoneZz;'#10'begin'#10'end;'#10 +
    'procedure TFoo49.Run;'#10 +
    'var'#10 +
    '  V: TVec;'#10 +
    'begin'#10 +
    '  V.|'#10 +
    'end;'#10 +
    'end.'#10);
  GCounter.Ok('B49 V.| lists X and Len, no class operator',
    GHit and Has('X') and Has('Len') and not Has('Add') and
    not Has('Implicit'));
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TE49 = (eAlpha, eBeta);'#10 +
    '  TFoo49 = class'#10 +
    '    class constructor InitZz;'#10 +
    '    class destructor DoneZz;'#10 +
    '    procedure Run;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'class constructor TFoo49.InitZz;'#10'begin'#10'end;'#10 +
    'class destructor TFoo49.DoneZz;'#10'begin'#10'end;'#10 +
    'procedure TFoo49.Run;'#10 +
    'begin'#10 +
    '  |'#10 +
    'end;'#10 +
    'end.'#10);
  GCounter.Ok('B49 a method body offers no class constructor / destructor',
    GHit and Has('Run') and not Has('InitZz') and not Has('DoneZz'));
  GCounter.Ok('B49 a unit''s enum value is a unit symbol',
    Has('eAlpha') and (BucketOf('eAlpha') = cbUnitSym));
  // ======== audit B50: signature help =========================================
  // An own function's result type from another unit is typed as the
  // project types it (the overlay had no TypeSym for it: '').
  CallCase(StringReplace(PROJ_HEAD, 'procedure TMy.Own;'#10,
    'function Mk(A: Integer): TBase;'#10'begin'#10'end;'#10 +
    'procedure TMy.Own;'#10, []) + '  Mk(|'#10 + PROJ_TAIL);
  GCounter.Ok('B50 an own function''s cross-unit result text',
    GHit and (TargetsNamed('Mk') = 1) and
    (TargetOf('Mk').ResultText = 'TBase'),
    procedure
    begin
      Writeln('    result=''', TargetOf('Mk').ResultText, '''');
    end);
  GProj.Free;
  GProj := nil;

  // B49 standalone cases (no project): keywords by position, comments,
  // array aggregates.
  GProjMid := -1;
  ProjCase('program p2;'#10'var G: Integer;'#10'begin'#10 +
    '  G := 1;'#10'  wh|'#10'end.'#10);
  GCounter.Ok('B49 a program''s main block offers while',
    GHit and Has('while'));
  ProjCase('unit u;'#10'interface'#10'implementation'#10 +
    'var H: Integer;'#10'initialization'#10'  H := 1;'#10'  wh|'#10'end.'#10);
  GCounter.Ok('B49 an initialization section offers while',
    GHit and Has('while'));
  ProjCase('unit u;'#10'interface'#10'implementation'#10 +
    'procedure P;'#10'var X: Integer;'#10'co|'#10'begin'#10'end;'#10'end.'#10);
  GCounter.Ok('B49 a routine''s declaration part offers const',
    GHit and Has('const') and not Has('while'));
  ProjCase('unit u;'#10'interface'#10'implementation'#10 +
    'procedure P;'#10'begin'#10'end;'#10'|'#10'end.'#10);
  GCounter.Ok('B49 after a routine''s end; the unit words',
    GHit and Has('procedure') and Has('initialization'));
  ProjCase('unit u;'#10'interface'#10'implementation'#10 +
    'procedure P;'#10'var B: Boolean;'#10'begin'#10'  if no|'#10'end;'#10 +
    'end.'#10);
  GCounter.Ok('B49 if no| offers not (an expression)',
    GHit and (GCtx = ccExpression) and Has('not'));
  ProjCase('unit u;'#10'interface'#10'implementation'#10 +
    'procedure P;'#10'var B: Boolean;'#10'begin'#10 +
    '  while B and no|'#10'end;'#10'end.'#10);
  GCounter.Ok('B49 while B and no| offers not', GHit and Has('not'));
  ProjCase('unit u;'#10'interface'#10'implementation'#10 +
    'procedure P;'#10'var X: Integer;'#10'begin'#10 +
    '  X := 1; // note|'#10'end;'#10'end.'#10);
  GCounter.Ok('B49 the right edge of a // comment offers nothing', not GHit);
  ProjCase('unit u;'#10'interface'#10'const'#10'  K1 = 1;'#10 +
    '  A: array[0..1] of Integer = (1, |);'#10'implementation'#10'end.'#10);
  GCounter.Ok('B49 (1, | in an array constant is an expression',
    GHit and (GCtx = ccExpression) and Has('K1'));
  ProjCase('unit u;'#10'interface'#10'type'#10 +
    '  TRec = record Alpha, Beta: Integer; end;'#10'const'#10 +
    '  R: TRec = (|);'#10'implementation'#10'end.'#10);
  GCounter.Ok('B49 (| in a record constant is a field name',
    GHit and (GCtx = ccRecField) and Has('Alpha'));

  // B50 standalone signature-help cases.
  B50_Src :=
    'unit u;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TProc0 = reference to procedure;'#10 +
    '  TCb = procedure(A: Integer; const S: string);'#10 +
    '  TFn = function(X: Integer): string;'#10 +
    '  TB = class'#10 +
    '    procedure M(A: Integer); overload; virtual;'#10 +
    '  end;'#10 +
    '  TD = class(TB)'#10 +
    '    procedure M(const S: string); overload;'#10 +
    '    procedure Run;'#10 +
    '  end;'#10 +
    'procedure Foo(P: TProc0; I: Integer);'#10 +
    'procedure Foo8(A: Integer); overload;'#10;
  for var LOv := 1 to 20 do
  begin
    B50_Src := B50_Src + 'procedure Ov(';
    for var LP := 1 to LOv do
    begin
      if LP > 1 then
        B50_Src := B50_Src + '; ';
      B50_Src := B50_Src + 'A' + IntToStr(LP) + ': Integer';
    end;
    B50_Src := B50_Src + '); overload;'#10;
  end;
  B50_Src := B50_Src +
    'implementation'#10 +
    'procedure Foo8(const S: string; B: Boolean); overload;'#10 +
    'begin'#10'end;'#10 +
    'procedure TD.Run;'#10 +
    'var'#10 +
    '  FCb: TCb;'#10 +
    '  G: TFn;'#10 +
    '  C: Boolean;'#10 +
    'begin'#10;
  CallCase(B50_Src + '  Foo(if C then nil else nil, |3);'#10'end;'#10'end.'#10);
  GCounter.Ok('B50 after an inline-if argument: Foo, argument 1',
    GHit and (TargetsNamed('Foo') = 1) and (GCall.ArgIndex = 1));
  CallCase(B50_Src + '  Foo(procedure begin end, |3);'#10'end;'#10'end.'#10);
  GCounter.Ok('B50 after an anonymous-method argument: Foo, argument 1',
    GHit and (TargetsNamed('Foo') = 1) and (GCall.ArgIndex = 1));
  CallCase(B50_Src + '  Foo(procedure begin Foo8(1); end, |3);'#10'end;'#10 +
    'end.'#10);
  GCounter.Ok('B50 an anonymous method with a call inside is one argument',
    GHit and (TargetsNamed('Foo') = 1) and (GCall.ArgIndex = 1));
  CallCase(B50_Src + '  Foo(procedure begin |'#10'end;'#10'end.'#10);
  GCounter.Ok('B50 a caret inside an anonymous method is not Foo''s argument',
    not GHit or (TargetsNamed('Foo') = 0));
  CallCase(B50_Src + '  Ov(|'#10'end;'#10'end.'#10);
  GCounter.Ok('B50 a 20-overload family lists all 20',
    GHit and (TargetsNamed('Ov') = 20),
    procedure
    begin
      Writeln('    n=', TargetsNamed('Ov'));
    end);
  CallCase(B50_Src + '  Foo8(|1)'#10'end;'#10'end.'#10);
  GCounter.Ok('B50 interface and implementation overloads are one family',
    GHit and (TargetsNamed('Foo8') = 2));
  CallCase(B50_Src + '  M(|'#10'end;'#10'end.'#10);
  GCounter.Ok('B50 an overload family goes on into the ancestor',
    GHit and (TargetsNamed('M') = 2));
  CallCase(B50_Src + '  FCb(1, |'#10'end;'#10'end.'#10);
  GCounter.Ok('B50 a procedural value shows its type''s parameters',
    GHit and (TargetOf('FCb').ParamsText = '(A: Integer; const S: string)')
    and TargetOf('FCb').HasParams and (TargetOf('FCb').ResultText = '') and
    (TargetOf('FCb').HeadWord = 'procedure'),
    procedure
    begin
      Writeln('    params=''', TargetOf('FCb').ParamsText, ''' result=''',
        TargetOf('FCb').ResultText, ''' head=', TargetOf('FCb').HeadWord);
    end);
  CallCase(B50_Src + '  G(|'#10'end;'#10'end.'#10);
  GCounter.Ok('B50 a function-typed value shows its result',
    GHit and (TargetOf('G').ResultText = 'string') and
    (TargetOf('G').HeadWord = 'function'));
  ProjCase(B50_Src + '  Len|'#10'end;'#10'end.'#10);
  GCounter.Ok('B50 a builtin row''s head word is function',
    GHit and Has('Length') and
    (GComp.ItemHeadWord(ItemNamed('Length')) = 'function'));

  // ======== audit B47: overlay type references ===============================
  GDir := TPath.Combine(TPath.GetTempPath, 'pastree_complete_smoke47');
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  TDirectory.CreateDirectory(GDir);
  TFile.WriteAllText(TPath.Combine(GDir, 'ext47.pas'), B47_EXT);
  TFile.WriteAllText(TPath.Combine(GDir, 'plain47.pas'), B47_PLAIN);
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'),
    B47_HEAD + PROJ_TAIL);
  GProj := TPasSemaProject.Create(pfWin32, [GDir], []);
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  GCounter.Ok('B47 mini-project analyzed', GProjMid >= 0);
  // A1-21: the written arity, both ways.
  B47Case('D', 'BoxF', 'PlainF');
  B47Case('D.BoxF', 'ItemVal', '');
  B47Case('DB.BoxF', 'ItemVal', '');
  B47Case('B2', 'BagF', 'GenBagF');
  // A1-22, B2-31: anonymous arrays and records.
  B47Case('A[0]', 'CellVal', '');
  B47Case('Q[0]', 'CellVal', '');
  B47Case('M[0, 1]', 'CellVal', '');
  B47Case('M[0][1]', 'CellVal', '');
  B47Case('R.X', 'ItemVal', '');
  B47Case('O.Cells[0]', 'CellVal', '');
  // A1-23: own-unit aliases.
  B47Case('A1[0]', 'CellVal', '');
  B47Case('A2[0]', 'CellVal', '');
  B47Case('I2[0]', 'ItemVal', '');
  B47Case('P3^', 'CellVal', '');
  // A1-24: inline pointers, explicit and implicit dereference.
  B47Case('P1^', 'CellVal', '');
  B47Case('P1', 'CellVal', '');
  B47Case('P4^', 'ExtF', '');
  B47Case('O.CellPtr^', 'CellVal', '');
  // A1-25: one dimension per index.
  B47Case('A6[0, 1]', 'CellVal', '');
  B47Case('A6[0][1]', 'CellVal', '');
  B47Case('A7[0, 1]', 'CellVal', '');
  B47Case('A7[0][1]', 'CellVal', '');
  B47Case('S2[0][1]', 'CellVal', '');
  B47Case('A7[0]', '', 'CellVal');
  // A1-20, E2-45: an array property's type is the element's.
  B47Case('O.Items[0]', 'ItemVal', '');
  B47Case('O[0]', 'ItemVal', '');
  // A nested own type as a type argument, written bare in its class's
  // method: the frame closes through the outer type's last-good twin.
  ProjCase(B47_HEAD + 'end;'#10 +
    'procedure TNestOwner.Run;'#10 +
    'var'#10 +
    '  NB: TBox<TNested>;'#10 +
    'begin'#10 +
    '  NB.BoxF.|'#10 + PROJ_TAIL);
  GCounter.Ok('B47 TBox<TNested> in TNestOwner.Run: NB.BoxF. lists NestF',
    GHit and Has('NestF'));
  GProj.Free;
  GProj := nil;

  // ======== audit B48: overlay symbol typing ==================================
  GDir := TPath.Combine(TPath.GetTempPath, 'pastree_complete_smoke48');
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  TDirectory.CreateDirectory(GDir);
  TFile.WriteAllText(TPath.Combine(GDir, 'ext48.pas'), B48_EXT);
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'),
    B48_HEAD + PROJ_TAIL);
  GProj := TPasSemaProject.Create(pfWin32, [GDir], []);
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  GCounter.Ok('B48 mini-project analyzed', GProjMid >= 0);
  // A1-18: a bare inherited member outranks a same-named unit global.
  B48Case('Canvas.|', 'ItemF', 'RecF');
  // A1-19: the row of a bare name is the inherited member's.
  ProjCase(B48_HEAD + '  Ta|'#10 + PROJ_TAIL);
  GCounter.Ok('B48 Ta| gives the inherited field''s row, not the unit var''s',
    GHit and Has('Tag') and (ItemNamed('Tag').Mid >= 0) and
    (ItemNamed('Tag').Bucket = cbStructMember));
  // A1-26: the overload the arguments pick.
  B48Case('GetObj(1).|', 'RecF', 'ItemF');
  B48Case('B.GetObj(1).|', 'RecF', 'ItemF');
  B48Case('Pick(1).|', 'RecF', 'ItemF');
  // A1-27: intrinsic call results.
  B48Case('Copy(S, 1, 2).|', 'Up', '');
  B48Case('Chr(65).|', 'IsUp', 'Up');
  // A1-28: a bare property redeclaration in the edited unit.
  B48Case('BP.|', 'RecF', '');
  B48Case('Self.BP.|', 'RecF', '');
  // A1-29: an inferred for-in variable.
  ProjCase(B48_HEAD + '  for var X in L do'#10'    X.|'#10 + PROJ_TAIL);
  GCounter.Ok('B48 for var X in L do X.| lists the enumerator''s Current',
    GHit and Has('ItemF'));
  // B2-27: a class-reference value is class side.
  B48Case('C.|', 'CF', 'Tag');
  B48Case('CA[0].|', 'CF', 'Tag');
  B48Case('TBase48Class(B.ClassType).|', 'CF', 'Tag');
  // B2-28: Self in a class method is the class.
  ProjCase(StringReplace(B48_HEAD, '  Self.CF;', '  Self.|', []) + 'end;'#10 +
    'end.'#10);
  GCounter.Ok('B48 Self.| in a class method lists class members only',
    GHit and Has('CF') and not Has('Tag'));
  // An unopened with over another unit's record; `as`; `inherited Name(`.
  B48Case('with W do Inner.|', 'ItemF', '');
  B48Case('(B as TItem48).|', 'ItemF', '');
  CallCase(B48_HEAD + '  inherited Remove(|'#10 + PROJ_TAIL);
  GCounter.Ok('B48 inherited Remove( is the ancestor''s Remove',
    GHit and (TargetsNamed('Remove') >= 1) and
    (TargetOf('Remove').ParamsText = '(I: Integer)'));
  // `inherited Create(` in a constructor: the ancestor's constructor.
  CallCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'uses ext48;'#10 +
    'type'#10 +
    '  TMyCol = class;'#10 +
    '  TMyCol = class(TCol48)'#10 +
    '  public'#10 +
    '    constructor Create(const S: string);'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'constructor TMyCol.Create(const S: string);'#10 +
    'begin'#10 +
    '  inherited Create(|'#10 +
    'end;'#10 +
    'end.'#10);
  GCounter.Ok('B48 inherited Create( in a constructor is the ancestor''s',
    GHit and (TargetsNamed('Create') >= 1) and
    (TargetOf('Create').ParamsText = '(AItem: Integer)'),
    procedure
    begin
      Writeln('    hit=', GHit, ' targets=', Length(GCall.Targets));
      for var LT in GCall.Targets do
        Writeln('      ', LT.Name, LT.ParamsText, ' mid=', LT.Mid);
    end);
  // A member named like a unit hides the unit only in a routine body
  // (3.3.2 step 4): a field's type in the class declaration is the unit's.
  ProjCase(StringReplace(B48_HEAD, '    property BP;'#10,
    '    property BP;'#10'    FX: ext48.|'#10, []) + PROJ_TAIL);
  GCounter.Ok('B48 ext48.| in a class declaration lists the unit''s types',
    GHit and Has('TRec48') and not Has('ItemF'));
  B48Case('ext48.|', 'ItemF', 'TRec48');
  // B50: a bare ancestor name beside an own generic of that name is the
  // used unit's plain class (16.1.2) - `inherited PM(` reaches it; and an
  // override's signature is listed once.
  CallCase(StringReplace(B48_HEAD, 'implementation'#10,
    'implementation'#10'procedure TUse.Go;'#10'begin'#10 +
    '  inherited PM(|'#10'end;'#10, []) + PROJ_TAIL);
  GCounter.Ok('B50 inherited PM( beside an own generic TPlain48<T>',
    GHit and (TargetsNamed('PM') = 1) and (TargetOf('PM').Mid >= 0),
    procedure
    begin
      for var LT in GCall.Targets do
        Writeln('      ', LT.Name, LT.ParamsText, ' mid=', LT.Mid);
    end);
  CallCase(StringReplace(B48_HEAD, 'implementation'#10,
    'implementation'#10'procedure TUse.Go;'#10'begin'#10 +
    '  PM(|'#10'end;'#10, []) + PROJ_TAIL);
  GCounter.Ok('B50 an override and its ancestor''s method are one signature',
    GHit and (TargetsNamed('PM') = 1));
  // A plain own TBox written with type arguments is the generic one.
  B48Case('GB.BoxF.|', 'ItemF', '');
  GProj.Free;
  GProj := nil;

  // B2-38: standalone (no project) - an ancestor's strict protected members.
  GProjMid := -1;
  ProjCase(
    'unit mainu;'#10 +
    'interface'#10 +
    'type'#10 +
    '  TOwn = class'#10 +
    '  strict protected'#10 +
    '    SPField: Integer;'#10 +
    '  end;'#10 +
    '  TOwnKid = class(TOwn)'#10 +
    '    procedure KM;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'procedure TOwnKid.KM;'#10 +
    'begin'#10 +
    '  SP|'#10 +
    'end;'#10 +
    'end.'#10);
  GCounter.Ok('B48 standalone: an ancestor''s strict protected field',
    GHit and Has('SPField'));

  // ======== completion findings 2026-10-15 ====================================
  GDir := TPath.Combine(TPath.GetTempPath, 'pastree_complete_smokecf');
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  TDirectory.CreateDirectory(GDir);
  TFile.WriteAllText(TPath.Combine(GDir, 'System.pas'), CF_SYSTEM);
  TFile.WriteAllText(TPath.Combine(GDir, 'extcf.pas'), CF_EXT);
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'), CF_MAIN);
  GProj := TPasSemaProject.Create(pfWin32, [GDir], []);
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  GCounter.Ok('CF mini-project analyzed', GProjMid >= 0);
  // 1. A constrained type parameter has its constraint's members (16.4.1),
  // on the overlay too; an unconstrained one has none.
  CfCase('LIST', '  V.|', 'Free', 'GetDisposed');
  CfCase('LIST', '  FItem.|', 'ClassName', '');
  CfCase('LIST', '  Self.Get.|', 'Free', '');
  CfCase('LIST', '  Get.|', 'Free', '');
  CfCase('BOX', '  V.|', 'BaseVirt', 'BaseProt');
  // Members L4: a type parameter names its constraint's class side (dcc 37:
  // an instance field through T E2096, an instance method E2076).
  CfCase('BOX', '  T.|', 'KC', 'BaseVirt');
  CfCase('BOX', '  T.|', 'TNest', 'BaseF');
  CfCase('U', '  V.|', '', 'Free');
  // ... and through a member of a generic ancestor of the same unit, its
  // frame applied (0.107.0 re-probe: `Self.First.` in TObjectList<T>).
  CfCase('OBJ', '  Self.First.|', 'Free', '');
  CfCase('OBJ', '  First.|', 'ClassName', '');
  CfCase('OBJ', '  Items[0].|', 'Free', '');
  CfCase('SUB', '  First.|', 'BaseVirt', '');
  CfCase('SUB', '  Self[0].|', 'BaseVirt', '');
  // 2. A generic's plain protected is reachable from a method body only
  // (11.2.1); an own-unit descendant reaches its ancestors' protected.
  CfCase('RUN', '  G.|', 'GenProt', '');
  CfCase('CS', '  GG.|', 'GenProt', '');
  CfCase('PROBE', '  GG.|', 'GenPub', 'GenProt');
  CfCase('PROBE', '  GB.|', 'BaseVirt', 'BaseProt');
  CfCase('PROBE', '  GF.|', 'BaseProt', '');
  // 3. A unit-level declaration below the caret is not visible yet.
  CfCase('RUN', '  |', 'EarlyK', 'LateK');
  CfCase('RUN', '  |', 'IntfK', 'LateProc');
  // 4. Self, in a method body with one (11.3.3).
  CfCase('LIST', '  |', 'Self', '');
  CfCase('CN', '  |', 'Self', '');
  CfCase('CS', '  |', '', 'Self');
  CfCase('PROBE', '  |', '', 'Self');
  // 5. A parameter's type is a type identifier (6.2).
  CfCase('DECL', '    procedure Pr(const A: |', 'TCfE', 'IntfK');
  CfCase('DECL', '    procedure Pr(const A: |', 'TCfBase', 'ceA');
  CfCase('DECL', '    function Fr: |', 'TCfE', 'ceA');
  // 6. A member's start in a class declaration: keywords, no names.
  CfCase('DECL', '    |', 'procedure', 'TCfBase');
  CfCase('DECL', '    pro|', 'property', 'Probe');
  // ... and after `procedure` a new method's name: no class (pastree-lsp
  // audit 2026-12-11) - an interface of the class's own heritage list only
  // (`procedure IFoo.M = DoM;`, 14.2.2), which TUseGen has none of.
  CfCase('DECL', '    procedure |', '', 'TCfBase');
  // A later type of the same section: a class reference's target only.
  CfCase('TSEC', '  TLaterRef = class of |;', 'TOwnFoo', '');
  CfCase('TSEC', '  TRecX = record X: |; end;', 'TCfBase', 'TOwnFoo');
  // 7. `inherited` names a method or a property (12.1.2).
  CfCase('KID', '  inherited |', 'BaseVirt', 'BaseF');
  CfCase('KID', '  inherited |', 'BaseP', 'TNest');
  CfCase('KID', '  inherited |', 'Ov', 'KC');
  // 8. An override chain is one signature, an overload another.
  ProjCase(StringReplace(CF_MAIN, '//KID', '  Self.|', []));
  GCounter.Ok('CF Self.| counts an override chain as no overload',
    GHit and (OverloadsOf('BaseVirt') = 0) and (OverloadsOf('Ov') = 1),
    procedure
    begin
      Writeln('    BaseVirt +', OverloadsOf('BaseVirt'), ', Ov +',
        OverloadsOf('Ov'));
    end);
  // 9. An ancestor's routine above the level that ended the family is no
  // overload of the name (6.3.3): THBase's `Create; overload` joins THForm's
  // override and THComp's plain virtual, which ends the walk - THRoot's
  // parameterless Create is hidden (`THKid.Create` is E2250), as TObject's
  // is under a form (THRoot stands for it in the fixture). HM: THForm's
  // plain HM(A) joins THBase's and hides THComp's. HP: THForm says
  // `overload`, so THComp's plain HP joins.
  const CF_HIDE =
    'unit mainu;'#10'interface'#10'uses extcf;'#10'type'#10 +
    '  THBase = class(THForm)'#10'  public'#10 +
    '    constructor Create(AOwner: TObject; X: Integer); reintroduce; ' +
    'overload;'#10 +
    '    procedure HM(const S: string); overload;'#10'  end;'#10 +
    '  THKid = class(THBase)'#10'  end;'#10 +
    '  THPlain = class(THComp)'#10'  end;'#10 +
    'procedure Probe;'#10'implementation'#10 +
    'constructor THBase.Create(AOwner: TObject; X: Integer);'#10 +
    'begin'#10'end;'#10 +
    'procedure THBase.HM(const S: string);'#10'begin'#10'end;'#10 +
    'procedure Probe;'#10'var'#10'  K: THKid;'#10'begin'#10'//HIDE'#10 +
    'end;'#10'end.'#10;
  ProjCase(StringReplace(CF_HIDE, '//HIDE', '  K := THKid.|', []));
  GCounter.Ok('CF THKid.| leaves out the Create the family hides',
    GHit and (OverloadsOf('Create') = 1),
    procedure
    begin
      Writeln('    Create +', OverloadsOf('Create'));
    end);
  ProjCase(StringReplace(CF_HIDE, '//HIDE', '  K := THPlain.|', []));
  GCounter.Ok('CF THPlain.| lists the one Create a plain one leaves',
    GHit and (OverloadsOf('Create') = 0),
    procedure
    begin
      Writeln('    Create +', OverloadsOf('Create'));
    end);
  ProjCase(StringReplace(CF_HIDE, '//HIDE', '  K.|', []));
  GCounter.Ok('CF K.| ends a family at the level without overload',
    GHit and (OverloadsOf('HM') = 1) and (OverloadsOf('HP') = 1),
    procedure
    begin
      Writeln('    HM +', OverloadsOf('HM'), ', HP +', OverloadsOf('HP'));
    end);
  // XTypeText of a type nested in a generic names the outer instantiation.
  ProjCase(StringReplace(CF_MAIN, '//PROBE', '  GG.|', []));
  var LText := '';
  if Has('Items') then
    LText := GProj.XTypeText(GProj.SubstX(GProj.SymDeclTypeX(
      ItemNamed('Items').Mid, ItemNamed('Items').Sym), ItemNamed('Items').Ctx,
      0));
  GCounter.Ok('CF XTypeText of TCfGen<Integer>''s nested TItems',
    LText = 'TCfGen<Integer>.TItems',
    procedure
    begin
      Writeln('    got ''', LText, '''');
    end);
  GProj.Free;
  GProj := nil;
  GProjMid := -1;

  // ======== 11.1.1: the implicit root on the overlay (audit P7, C1-11) ======
  // A heritage-less class of the edited unit lists System.TObject's members,
  // not those of a TObject its used unit declares (dcc64: E2003).
  GDir := TPath.Combine(TPath.GetTempPath, 'pastree_complete_root');
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  TDirectory.CreateDirectory(GDir);
  TFile.WriteAllText(TPath.Combine(GDir, 'System.pas'), CF_SYSTEM);
  TFile.WriteAllText(TPath.Combine(GDir, 'ufake.pas'),
    'unit ufake;'#10'interface'#10'type'#10 +
    '  TObject = class(System.TObject) procedure OnlyOnFake; end;'#10 +
    'implementation'#10'procedure TObject.OnlyOnFake; begin end;'#10'end.'#10);
  var LRootMain :=
    'unit mainu;'#10'interface'#10'uses ufake;'#10'type'#10 +
    '  TBar = class end;'#10 +
    'implementation'#10'procedure P;'#10'var B: TBar;'#10'begin'#10 +
    '  //ROOT'#10'end;'#10'end.'#10;
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'), LRootMain);
  GProj := TPasSemaProject.Create(pfWin32, [GDir], []);
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  ProjCase(StringReplace(LRootMain, '//ROOT', 'B.|', []));
  GCounter.Ok('11.1.1: B. on a heritage-less class lists System.TObject''s ' +
    'Free, not the used unit''s TObject.OnlyOnFake',
    GHit and Has('Free') and not Has('OnlyOnFake'));
  GComp.Free;
  GComp := nil;
  GProj.Free;
  GProj := nil;
  GProjMid := -1;
  TDirectory.Delete(GDir, True);

  // ======== `Self` is typed (11.3.3: it has no symbol) ======================
  // An IDE test (2026-11-08): `if self|` listed Self untyped, fit 3, after
  // every `SELF...` constant, with no type in its row. Self is now a value
  // of the method's type - a class reference in a class method.
  GDir := TPath.Combine(TPath.GetTempPath, 'pastree_complete_self');
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  TDirectory.CreateDirectory(GDir);
  var LSelfMain :=
    'unit mainu;'#10'interface'#10'type'#10 +
    '  TSelfBase = class'#10'  public'#10 +
    '    function GetInProgress: Boolean; virtual;'#10 +
    '    procedure BaseProc;'#10 +
    '    property Busy: Boolean read GetInProgress;'#10'  end;'#10 +
    '  TSelfK = class(TSelfBase)'#10'  public'#10'    Name: string;'#10 +
    '    procedure Inst;'#10'    class procedure Cls;'#10 +
    '    function GetInProgress: Boolean; override;'#10'  end;'#10 +
    '  TSelfKClass = class of TSelfK;'#10 +
    '  TSelfR = record'#10'    S: string;'#10'    procedure RInst;'#10 +
    '  end;'#10 +
    'implementation'#10 +
    'var'#10'  GK: TSelfK;'#10'  GI: Integer;'#10'  GC: TSelfKClass;'#10 +
    'procedure TSelfK.Inst;'#10'begin'#10'  //INST'#10'end;'#10 +
    'class procedure TSelfK.Cls;'#10'begin'#10'  //CLS'#10'end;'#10 +
    'procedure TSelfR.RInst;'#10'begin'#10'  //REC'#10'end;'#10 +
    'function TSelfBase.GetInProgress: Boolean;'#10'begin'#10'end;'#10 +
    'procedure TSelfBase.BaseProc;'#10'begin'#10'end;'#10 +
    'function TSelfK.GetInProgress: Boolean;'#10'begin'#10 +
    '  Result := False;'#10'  //FN'#10'end;'#10 +
    'end.'#10;
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'), LSelfMain);
  GProj := TPasSemaProject.Create(pfWin32, [GDir], []);
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  ProjCase(StringReplace(LSelfMain, '//INST', 'if self| then;', []));
  GCounter.Ok('Self: `if self|` lists Self as a value of the class, fit 2',
    GHit and Has('Self') and (ItemNamed('Self').Match = cmLeads),
    procedure
    begin
      Writeln('    hit=', GHit, ' has=', Has('Self'), ' match=',
        Ord(ItemNamed('Self').Match));
    end);
  GCounter.Ok('Self: the row''s type is the class',
    GComp.IsSelfItem(ItemNamed('Self')) and (GComp.SelfTypeText = 'TSelfK'),
    procedure
    begin
      Writeln('    type=', GComp.SelfTypeText);
    end);
  ProjCase(StringReplace(LSelfMain, '//INST', 'GK := |;', []));
  GCounter.Ok('Self: `X := |` with X of the class ranks Self fit 0',
    GHit and Has('Self') and (ItemNamed('Self').Match = cmExact),
    procedure
    begin
      Writeln('    match=', Ord(ItemNamed('Self').Match));
    end);
  // A constant expression takes no Self (E2026), no variable.
  ProjCase(StringReplace(LSelfMain, '//INST', 'case GI of |: ; end;', []));
  GCounter.Ok('Self: a `case` label lists no Self and no variable',
    GHit and not Has('Self') and not Has('GI'));
  ProjCase(StringReplace(LSelfMain, '//REC', 'GI := |;', []));
  GCounter.Ok('Self: a record''s Self with nothing that reaches an ' +
    'Integer is fit 3', GHit and Has('Self') and
    (ItemNamed('Self').Match = cmOther) and (GComp.SelfTypeText = 'TSelfR'),
    procedure
    begin
      Writeln('    match=', Ord(ItemNamed('Self').Match), ' type=',
        GComp.SelfTypeText);
    end);
  ProjCase(StringReplace(LSelfMain, '//CLS', 'GC := |;', []));
  GCounter.Ok('Self: in a class method Self is the class reference, ' +
    'ranked as the class''s name', GHit and Has('Self') and
    (GComp.SelfTypeText = 'class of TSelfK') and Has('TSelfK') and
    (ItemNamed('Self').Match = ItemNamed('TSelfK').Match),
    procedure
    begin
      Writeln('    type=', GComp.SelfTypeText, ' match=',
        Ord(ItemNamed('Self').Match), ' class=',
        Ord(ItemNamed('TSelfK').Match));
    end);

  // `inherited |` as a function's last statement, unterminated, `end;` on
  // the next line - and the same with the blank after `inherited` only an
  // editor's virtual space: RAD Studio keeps no trailing blank, so the
  // buffer held `  inherited` with the caret a column right of it, and the
  // whole statement list came back (an IDE test, 2026-11-08).
  for var LVirtual := 0 to 1 do
  begin
    if LVirtual = 0 then
      ProjCase(StringReplace(LSelfMain, '//FN', 'inherited |', []))
    else
      ProjCase(StringReplace(LSelfMain, '//FN', 'inherited|', []), 1);
    GCounter.Ok(Format('inherited: a function''s unterminated last ' +
      'statement lists the ancestors'' methods and properties, its own ' +
      'name first (virtual space %d)', [LVirtual]),
      GHit and (GCtx = ccInherited) and
      Has('GetInProgress') and (ItemNamed('GetInProgress').Match = cmExact) and
      Has('BaseProc') and (ItemNamed('BaseProc').Match = cmCompatible) and
      Has('Busy') and (ItemNamed('Busy').Match = cmCompatible) and
      not Has('Self') and not Has('Result') and not Has('Name') and
      not Has('GK') and not Has('TSelfK') and not Has('Inst'),
      procedure
      begin
        Writeln('    hit=', GHit, ' ctx=', Ord(GCtx), ' items=',
          Length(GItems), ' self=', Has('Self'), ' result=', Has('Result'),
          ' own=', Ord(ItemNamed('GetInProgress').Match));
      end);
  end;
  // A caret in virtual space after a dot is still a member list, and the
  // blanks reach no other line.
  ProjCase(StringReplace(LSelfMain, '//FN', 'GK.|', []), 2);
  GCounter.Ok('virtual space after `GK.` still lists its members',
    GHit and (GCtx = ccMember) and Has('BaseProc'));
  GComp.Free;
  GComp := nil;
  GProj.Free;
  GProj := nil;
  GProjMid := -1;
  TDirectory.Delete(GDir, True);

  // ======== `if Self is |`: Self typed, no helper or non-class ============
  // An IDE test: `if Self is t| then` in a form's method listed record
  // helpers, an integer alias and a record among the classes, all of one
  // fit, by name. Self is the method's class: its descendants fit, the
  // class and its ancestors lead (the test is true), an unrelated class is
  // wrong; a helper is no class (dcc 37: E2015 for a class and a record
  // helper alike), nor a record, an alias of a non-class type or an
  // enumeration.
  GDir := TPath.Combine(TPath.GetTempPath, 'pastree_complete_selfis');
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  // The same with the types in a library unit read interface-only (light
  // mode, as the server reads the RTL and VCL): a distinct type of an
  // integer (`HDC = type UINT_PTR`), an alias of it in another unit
  // (`TCanvasDC = HDC`), a distinct alias of a record (`TOFNotifyEx =
  // type ...`) and a helper were listed after `if Self is t|` in the IDE,
  // leading: CanonTypeX stops at a distinct type, which has no category.
  GDir := TPath.Combine(TPath.GetTempPath, 'pastree_complete_selfis_light');
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  TDirectory.CreateDirectory(TPath.Combine(GDir, 'lib'));
  TFile.WriteAllText(TPath.Combine(TPath.Combine(GDir, 'lib'), 'libz.pas'),
    'unit libz;'#10'interface'#10'type'#10 +
    '  THandleL = type NativeUInt;'#10'  TRecW = record end;'#10 +
    '  TRecL = TRecW;'#10'  TBaseL = class end;'#10 +
    '  TIntHelperL = record helper for Integer end;'#10 +
    'implementation'#10'end.'#10);
  TDirectory.CreateDirectory(TPath.Combine(GDir, 'lib2'));
  TFile.WriteAllText(TPath.Combine(TPath.Combine(GDir, 'lib2'), 'liby.pas'),
    'unit liby;'#10'interface'#10'uses libz;'#10'type'#10 +
    '  TDcL = THandleL;'#10'  TRecL2 = type TRecL;'#10 +
    'implementation'#10'end.'#10);
  var LLightMain :=
    'unit mainu;'#10'interface'#10'uses libz, liby;'#10'type'#10 +
    '  TMyFrm = class(TBaseL)'#10'    procedure Click;'#10'  end;'#10 +
    'implementation'#10 +
    'procedure TMyFrm.Click;'#10'begin'#10'  //IS'#10'end;'#10 +
    'end.'#10;
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'), LLightMain);
  GProj := TPasSemaProject.Create(pfWin32, [GDir, TPath.Combine(GDir, 'lib'),
    TPath.Combine(GDir, 'lib2')], []);
  GProj.LightPaths := [TPath.Combine(GDir, 'lib'),
    TPath.Combine(GDir, 'lib2')];
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  ProjCase(StringReplace(LLightMain, '//IS', 'if Self is | then Exit;', []));
  GCounter.Ok('`if Self is |` over light units: no distinct integer type, ' +
    'no alias of one or of a record, no helper',
    GHit and Has('TBaseL') and not Has('THandleL') and not Has('TDcL') and
    not Has('TRecL') and not Has('TRecL2') and not Has('TIntHelperL'),
    procedure
    begin
      Writeln('    hit=', GHit, ' base=', Has('TBaseL'), ' h=',
        Has('THandleL'), ' dc=', Has('TDcL'), ' rec=', Has('TRecL'),
        Has('TRecL2'), ' helper=', Has('TIntHelperL'));
    end);
  GComp.Free;
  GComp := nil;
  GProj.Free;
  GProj := nil;
  GProjMid := -1;
  TDirectory.Delete(GDir, True);

  TDirectory.CreateDirectory(GDir);
  var LIsMain :=
    'unit mainu;'#10'interface'#10'type'#10 +
    '  TAnimal = class end;'#10'  TDog = class(TAnimal) end;'#10 +
    '  TCar = class end;'#10 +
    '  TMyFrm = class(TDog)'#10'    procedure Click;'#10'  end;'#10 +
    '  TMyKid = class(TMyFrm) end;'#10 +
    '  TDogHelper = class helper for TDog end;'#10 +
    '  TIntHelper = record helper for Integer end;'#10 +
    '  TMyInt = Integer;'#10'  TMyRec = record end;'#10 +
    '  TDogAlias = TDog;'#10'  TColorZ = (czA, czB);'#10 +
    '  THandleZ = type NativeUInt;'#10'  TDcZ = THandleZ;'#10 +
    '  TRecZ = record end;'#10'  TRecAliasZ = type TRecZ;'#10 +
    'implementation'#10 +
    'procedure TMyFrm.Click;'#10'begin'#10'  //IS'#10'end;'#10 +
    'end.'#10;
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'), LIsMain);
  GProj := TPasSemaProject.Create(pfWin32, [GDir], []);
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  for var LPre in ['', 'T'] do
  begin
    ProjCase(StringReplace(LIsMain, '//IS', 'if Self is ' + LPre +
      '| then Exit;', []));
    GCounter.Ok('`if Self is ' + LPre + '|`: descendants fit, the class ' +
      'and its ancestors lead, an unrelated class is wrong',
      GHit and (GCtx = ccType) and Has('TMyKid') and
      (ItemNamed('TMyKid').Match = cmCompatible) and
      (ItemNamed('TMyFrm').Match = cmLeads) and
      (ItemNamed('TDog').Match = cmLeads) and
      (ItemNamed('TAnimal').Match = cmLeads) and
      (ItemNamed('TDogAlias').Match = cmLeads) and
      (ItemNamed('TCar').Match = cmOther),
      procedure
      begin
        Writeln('    hit=', GHit, ' ctx=', Ord(GCtx), ' kid=',
          Ord(ItemNamed('TMyKid').Match), ' frm=',
          Ord(ItemNamed('TMyFrm').Match), ' car=',
          Ord(ItemNamed('TCar').Match));
      end);
    GCounter.Ok('`if Self is ' + LPre + '|`: no helper, record, alias ' +
      'of a non-class type, enumeration or routine',
      not Has('TDogHelper') and not Has('TIntHelper') and
      not Has('TMyInt') and not Has('TMyRec') and not Has('TColorZ') and
      not Has('THandleZ') and not Has('TDcZ') and not Has('TRecAliasZ') and
      not Has('Click'),
      procedure
      begin
        Writeln('    helper=', Has('TDogHelper'), Has('TIntHelper'),
          ' int=', Has('TMyInt'), ' rec=', Has('TMyRec'), ' h=',
          Has('THandleZ'), Has('TDcZ'), Has('TRecAliasZ'));
      end);
  end;
  GComp.Free;
  GComp := nil;
  GProj.Free;
  GProj := nil;
  GProjMid := -1;
  TDirectory.Delete(GDir, True);

  // ======== type positions: helpers, aliases, heritage, builtins first ======
  // (pastree-lsp audit 2026-11-09, every rule checked against dcc 37.)
  GDir := TPath.Combine(TPath.GetTempPath, 'pastree_complete_typepos');
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  TDirectory.CreateDirectory(GDir);
  TFile.WriteAllText(TPath.Combine(GDir, 'extz.pas'),
    'unit extz;'#10'interface'#10'type'#10 +
    '  TBaseZ = class end;'#10'  IExtZ = interface end;'#10 +
    '  TBaseZH = class helper for TBaseZ end;'#10 +
    '  TExtRecH = record helper for Integer end;'#10 +
    '  TBaseQ = extz.TBaseZ;'#10'  TExtInt = Integer;'#10 +
    '  TExtArr = array of TBaseZ;'#10'  TExtArrA = TExtArr;'#10 +
    '  TExtRec = record end;'#10'  TExtRecA = TExtRec;'#10 +
    'implementation'#10'end.'#10);
  var LTpMain :=
    'unit mainu;'#10'interface'#10'uses extz;'#10'type'#10 +
    '  TAnimalZ = class end;'#10'  TDogZ = class(TAnimalZ) end;'#10 +
    '  IShapeZ = interface end;'#10 +
    '  TDogZH = class helper for TDogZ end;'#10 +
    '  TIntZH = record helper for Integer end;'#10 +
    '  TDogQ = mainu.TDogZ;'#10'  TIntZ = Integer;'#10 +
    '  TDogArr = array of TDogZ;'#10'  TDogArrA = TDogArr;'#10 +
    '  TBoxZ<T> = class end;'#10 +
    '//SLOT'#10 +
    'implementation'#10'end.'#10;
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'), LTpMain);
  GProj := TPasSemaProject.Create(pfWin32, [GDir], []);
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  // A helper is named only in a generic argument, a pointer's base and a
  // type declaration's right side; a declaration is E2527.
  for var LSlot in ['var V1: |;', 'var V1: array of |;',
    '  TArrZ = array of |;', 'procedure P(A: |);', 'function F: |;',
    'const C1: | = nil;', '  TRecZ = record F: |; end;'] do
  begin
    ProjCase(StringReplace(LTpMain, '//SLOT', LSlot, []));
    GCounter.Ok('type position `' + LSlot + '`: no helper (E2527)',
      GHit and (GCtx = ccType) and Has('TDogZ') and Has('Integer') and
      not Has('TDogZH') and not Has('TIntZH') and not Has('TBaseZH') and
      not Has('TExtRecH'),
      procedure
      begin
        Writeln('    hit=', GHit, ' ctx=', Ord(GCtx), ' helpers=',
          Has('TDogZH'), Has('TIntZH'), Has('TBaseZH'), Has('TExtRecH'));
      end);
  end;
  for var LSlot in ['var V1: TBoxZ<|>;', 'var V1: ^|;', 'var V1: ^ |;',
    '  TPtrZ = ^|;', '  TNewZ = |;', '  TNewZ = type |;'] do
  begin
    ProjCase(StringReplace(LTpMain, '//SLOT', LSlot, []));
    GCounter.Ok('type position `' + LSlot + '`: helpers listed (dcc 37 ' +
      'takes them)', GHit and (GCtx = ccType) and Has('TDogZH') and
      Has('TIntZH') and Has('TBaseZH') and Has('TExtRecH'),
      procedure
      begin
        Writeln('    hit=', GHit, ' ctx=', Ord(GCtx), ' items=',
          Length(GItems));
      end);
  end;
  // A type declared at `T = |` is not its own right side (E2086).
  ProjCase(StringReplace(LTpMain, '//SLOT', '  TNewZ = |;', []));
  GCounter.Ok('`TNewZ = |` does not list TNewZ', GHit and Has('TDogZ') and
    not Has('TNewZ'));
  ProjCase(StringReplace(LTpMain, '//SLOT', '  TNewP = ^|;', []));
  GCounter.Ok('`TNewP = ^|` lists TNewP (a pointer names its own type)',
    GHit and Has('TNewP'));
  // A declaration's type, an array's element, a pointer's base, a generic
  // argument: the compiler's simple types first (Conv 0, others 1).
  for var LSlot in ['var V1: |;', 'var V1: array of |;', 'var V1: ^|;',
    'var V1: TBoxZ<|>;', 'procedure P(A: |);'] do
  begin
    ProjCase(StringReplace(LTpMain, '//SLOT', LSlot, []));
    GCounter.Ok('type position `' + LSlot + '`: builtin types first',
      GHit and Has('Integer') and Has('Boolean') and Has('Double') and
      (ItemNamed('Integer').Conv = 0) and (ItemNamed('Boolean').Conv = 0) and
      (ItemNamed('Double').Conv = 0) and (ItemNamed('Int64').Conv = 1) and
      (ItemNamed('TDogZ').Conv = 3) and
      (ItemNamed('TIntZ').Conv = 3),
      procedure
      begin
        Writeln('    Integer=', ItemNamed('Integer').Conv, ' Boolean=',
          ItemNamed('Boolean').Conv, ' TDogZ=', ItemNamed('TDogZ').Conv,
          ' TIntZ=', ItemNamed('TIntZ').Conv);
      end);
  end;
  // ... not at `T = |`, where the type constructors lead.
  ProjCase(StringReplace(LTpMain, '//SLOT', '  TNewZ = |;', []));
  GCounter.Ok('`TNewZ = |`: Integer ties with TDogZ',
    GHit and (ItemNamed('Integer').Conv = ItemNamed('TDogZ').Conv));
  // A heritage list: the first entry a class (an interface is E2021),
  // after a comma the interfaces (a class is E2205); an alias by the type
  // it names (a qualified one too), no helper, no other category.
  const HERITAGE_NOT = 'TDogZH,TIntZH,TBaseZH,TExtRecH,TIntZ,TExtInt,' +
    'TDogArr,TDogArrA,TExtArr,TExtArrA,TExtRec,TExtRecA,Integer';
  ProjCase(StringReplace(LTpMain, '//SLOT', '  TNewC = class(|) end;', []));
  var LHerOk := GHit and (GCtx = ccType) and
    (ItemNamed('TDogZ').Match = cmCompatible) and
    (ItemNamed('TBaseZ').Match = cmCompatible) and
    (ItemNamed('TBaseQ').Match = cmCompatible) and
    (ItemNamed('TDogQ').Match = cmCompatible) and
    (ItemNamed('IShapeZ').Match = cmOther) and
    (ItemNamed('IExtZ').Match = cmOther);
  for var LName in HERITAGE_NOT.Split([',']) do
    LHerOk := LHerOk and not Has(LName);
  GCounter.Ok('`class(|`: classes fit, interfaces wrong, no helper or ' +
    'alias of another category', LHerOk,
    procedure
    begin
      Writeln('    dog=', Ord(ItemNamed('TDogZ').Match), ' q=',
        Ord(ItemNamed('TBaseQ').Match), Ord(ItemNamed('TDogQ').Match),
        ' i=', Ord(ItemNamed('IShapeZ').Match), ' intz=', Has('TIntZ'),
        ' extint=', Has('TExtInt'), ' arr=', Has('TDogArrA'),
        Has('TExtArrA'), ' rec=', Has('TExtRecA'), ' h=', Has('TDogZH'));
    end);
  ProjCase(StringReplace(LTpMain, '//SLOT',
    '  TNewC = class(TDogZ, |) end;', []));
  GCounter.Ok('`class(TDogZ, |`: interfaces fit, a class is wrong',
    GHit and (ItemNamed('IShapeZ').Match = cmCompatible) and
    (ItemNamed('IExtZ').Match = cmCompatible) and
    (ItemNamed('TBaseZ').Match = cmOther) and not Has('TDogZH'));
  ProjCase(StringReplace(LTpMain, '//SLOT',
    '  INewI = interface(|) end;', []));
  GCounter.Ok('`interface(|`: interfaces alone',
    GHit and (ItemNamed('IShapeZ').Match = cmCompatible) and
    not Has('TDogZ') and not Has('TBaseQ') and not Has('TDogQ'));
  // A helper's type: no helper (E2021 / E2474), a class helper classes
  // alone, a record helper no class - through a qualified alias too - and
  // never the helper itself.
  ProjCase(StringReplace(LTpMain, '//SLOT',
    '  TNewH = class helper for |'#10'  end;', []));
  GCounter.Ok('`class helper for |`: classes, no helper or integer alias',
    GHit and Has('TDogZ') and Has('TBaseQ') and Has('TDogQ') and
    not Has('TDogZH') and not Has('TBaseZH') and not Has('TIntZ') and
    not Has('TExtInt') and not Has('TNewH') and not Has('TExtRecA'),
    procedure
    begin
      Writeln('    q=', Has('TBaseQ'), Has('TDogQ'), ' h=', Has('TDogZH'),
        Has('TBaseZH'), ' int=', Has('TIntZ'), Has('TExtInt'), ' self=',
        Has('TNewH'), ' rec=', Has('TExtRecA'));
    end);
  ProjCase(StringReplace(LTpMain, '//SLOT',
    '  TNewH = record helper for |'#10'  end;', []));
  GCounter.Ok('`record helper for |`: value types, no helper, no class ' +
    'through an alias', GHit and Has('TIntZ') and Has('TExtInt') and
    Has('Integer') and Has('TExtRecA') and not Has('TIntZH') and
    not Has('TExtRecH') and not Has('TBaseQ') and not Has('TDogQ') and
    not Has('TNewH'),
    procedure
    begin
      Writeln('    int=', Has('TIntZ'), Has('TExtInt'), ' h=', Has('TIntZH'),
        Has('TExtRecH'), ' q=', Has('TBaseQ'), Has('TDogQ'), ' self=',
        Has('TNewH'));
    end);
  // A constraint: an alias of an array is no class or interface.
  ProjCase(StringReplace(LTpMain, '//SLOT', '  TNewG<T: |> = class end;', []));
  GCounter.Ok('`<T: |>`: no alias of an array, no helper',
    GHit and Has('TDogZ') and Has('TDogQ') and not Has('TDogArr') and
    not Has('TDogArrA') and not Has('TExtArr') and not Has('TExtArrA') and
    not Has('TDogZH'),
    procedure
    begin
      Writeln('    arr=', Has('TDogArr'), Has('TDogArrA'), Has('TExtArr'),
        Has('TExtArrA'), ' q=', Has('TDogQ'));
    end);
  // `^|;` is no caret character: CaretSource splits it.
  GCounter.Ok('CaretSource splits `^;`, `^)`, `^,`',
    (TPasCompletion.CaretSource('  P: ^;', 1, 7) = '  P: ^ ;') and
    (TPasCompletion.CaretSource('(A: ^)', 1, 6) = '(A: ^ )') and
    (TPasCompletion.CaretSource('(A: ^,', 1, 6) = '(A: ^ ,') and
    (TPasCompletion.CaretSource('  P: ^;', 1, 8) = '  P: ^;'));
  for var LSlot in ['var V1: ^|;', '  TPtrZ = ^|;'] do
  begin
    ProjCase(StringReplace(LTpMain, '//SLOT', LSlot, []));
    GCounter.Ok('`' + LSlot + '` lists the types', GHit and
      (GCtx = ccType) and Has('TDogZ') and Has('Integer'));
  end;
  GComp.Free;
  GComp := nil;
  GProj.Free;
  GProj := nil;
  GProjMid := -1;
  TDirectory.Delete(GDir, True);

  // ======== 16.4.1: a lone `constructor` unlocks T.Create only ==============
  // (local/probe-ctor C1-C7: V.Free, V.ClassName, T.Create.Free are E2003.)
  GDir := TPath.Combine(TPath.GetTempPath, 'pastree_complete_ctor');
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  TDirectory.CreateDirectory(GDir);
  TFile.WriteAllText(TPath.Combine(GDir, 'System.pas'),
    'unit System;'#10'interface'#10'type'#10 +
    '  TObject = class constructor Create; procedure Free; end;'#10 +
    'implementation'#10 +
    'constructor TObject.Create; begin end;'#10 +
    'procedure TObject.Free; begin end;'#10'end.'#10);
  var LCtorMain :=
    'unit mainu;'#10'interface'#10'type'#10 +
    '  TG<T: constructor> = class procedure Run(const V: T); end;'#10 +
    '  TC<T: class, constructor> = class procedure Run(const V: T); end;'#10 +
    'implementation'#10 +
    'procedure TG<T>.Run(const V: T);'#10'begin'#10'  //G'#10'end;'#10 +
    'procedure TC<T>.Run(const V: T);'#10'begin'#10'  //C'#10'end;'#10 +
    'end.'#10;
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'), LCtorMain);
  GProj := TPasSemaProject.Create(pfWin32, [GDir], []);
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  ProjCase(StringReplace(LCtorMain, '//G', 'T.|', []));
  GCounter.Ok('16.4.1: T. under a lone constructor lists Create, not Free',
    GHit and Has('Create') and not Has('Free'));
  ProjCase(StringReplace(LCtorMain, '//G', 'V.|', []));
  // Not Create either: dcc's `V.Create` is E2003 - the constraint unlocks
  // the TYPE's Create only (dcc64 37.0, 2026-11-13).
  GCounter.Ok('16.4.1: V. under a lone constructor lists no TObject member, ' +
    'not even Create', GHit and not Has('Free') and not Has('Create'));
  ProjCase(StringReplace(LCtorMain, '//C', 'V.|', []));
  GCounter.Ok('16.4.1: V. under class, constructor lists Free',
    GHit and Has('Free'));
  GComp.Free;
  GComp := nil;
  GProj.Free;
  GProj := nil;
  GProjMid := -1;
  TDirectory.Delete(GDir, True);

  // ======== a type written in place as a generic argument ==================
  // 16.3.1 (dcc64 37.0, 2026-11-27): `TG<record X, Y: Integer; end>`,
  // `TG<array[0..1] of TPt>`, `TG<^TPt>`. The instance's field is typed by
  // the argument, in the edited unit too - its argument has no name to bridge
  // by, so OwnModelAnonX finds the last-good twin by position. Written
  // before the caret, unchanged by the edit, as in the IDE.
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  TDirectory.CreateDirectory(GDir);
  var LAnonMain :=
    'unit mainu;'#10'interface'#10'type'#10 +
    '  TPt = record PX, PY: Integer; end;'#10 +
    '  TG<T> = record F: T; end;'#10 +
    '  TGA = TG<array[0..1] of TPt>;'#10 +
    '  THold = class'#10 +
    '    FR: TG<record X, Y: Integer; end>;'#10 +
    '  end;'#10 +
    'var'#10 +
    '  RE: TG<record X, Y: Integer; end>;'#10 +
    '  RA: TGA;'#10 +
    '  RP: TG<^TPt>;'#10 +
    '  RS: TG<(sA, sB)>;'#10 +
    'implementation'#10 +
    'procedure Run(H: THold);'#10'begin'#10'  //X'#10'end;'#10 +
    'end.'#10;
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'), LAnonMain);
  GProj := TPasSemaProject.Create(pfWin32, [GDir], []);
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  ProjCase(StringReplace(LAnonMain, '//X', 'RE.F.|', []));
  GCounter.Ok('16.3.1: RE.F. over an anonymous record argument lists X, Y',
    GHit and Has('X') and Has('Y'));
  ProjCase(StringReplace(LAnonMain, '//X', 'H.FR.F.|', []));
  GCounter.Ok('16.3.1: a field''s anonymous record argument lists X, Y',
    GHit and Has('X') and Has('Y'));
  ProjCase(StringReplace(LAnonMain, '//X', 'RA.F[0].|', []));
  GCounter.Ok('16.3.1: RA.F[0]. through an alias over an array argument ' +
    'lists PX', GHit and Has('PX'));
  ProjCase(StringReplace(LAnonMain, '//X', 'RP.F.|', []));
  GCounter.Ok('16.3.1: RP.F. over a pointer argument lists PX (implicit ^)',
    GHit and Has('PX'));
  ProjCase(StringReplace(LAnonMain, '//X', 'RS.F := s|', []));
  GCounter.Ok('16.3.1: an anonymous enumeration argument''s values complete',
    GHit and Has('sA') and Has('sB'));
  GComp.Free;
  GComp := nil;
  GProj.Free;
  GProj := nil;
  GProjMid := -1;
  TDirectory.Delete(GDir, True);

  // ======== dotted unit names as qualifiers ================================
  // A used unit is listed under its filed name (`uses Alpha` under the scope
  // name Ns is Ns.Alpha - the row writes the qualified name), and a unit
  // qualifier's list continues into the longer unit names under it (`Ns.`
  // is unit Ns AND the head of Ns.Alpha / Ns.Deep.Beta) - only the used ones.
  GDir := TPath.Combine(TPath.GetTempPath, 'pastree_complete_dotted');
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  TDirectory.CreateDirectory(GDir);
  TFile.WriteAllText(TPath.Combine(GDir, 'System.pas'), CF_SYSTEM);
  TFile.WriteAllText(TPath.Combine(GDir, 'Ns.pas'),
    'unit Ns;'#10'interface'#10'type TNsOwn = class end;'#10 +
    'implementation'#10'end.'#10);
  TFile.WriteAllText(TPath.Combine(GDir, 'Ns.Alpha.pas'),
    'unit Ns.Alpha;'#10'interface'#10'type TAlpha = class end;'#10 +
    'implementation'#10'end.'#10);
  TFile.WriteAllText(TPath.Combine(GDir, 'Ns.Deep.Beta.pas'),
    'unit Ns.Deep.Beta;'#10'interface'#10'type TBeta = class end;'#10 +
    'implementation'#10'end.'#10);
  TFile.WriteAllText(TPath.Combine(GDir, 'Zz.Leaf.pas'),
    'unit Zz.Leaf;'#10'interface'#10'type TLeaf = class end;'#10 +
    'implementation'#10'end.'#10);
  TFile.WriteAllText(TPath.Combine(GDir, 'Ns.Gamma.pas'),
    'unit Ns.Gamma;'#10'interface'#10'type TGamma = class end;'#10 +
    'implementation'#10'end.'#10);
  var LDotMain :=
    'unit mainu;'#10'interface'#10'uses Ns, Alpha, Ns.Deep.Beta, Zz.Leaf;'#10 +
    'implementation'#10'procedure P;'#10'var X: //V;'#10'begin'#10 +
    'end;'#10'end.'#10;
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'), LDotMain);
  GProj := TPasSemaProject.Create(pfWin32, [GDir], []);
  GProj.SetNamespaces(['Ns']);
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  ProjCase(StringReplace(LDotMain, '//V', 'Alph|', []));
  GCounter.Ok('dotted: a scope-name-completed unit lists its full name',
    GHit and Has('Ns.Alpha') and not Has('Alpha'));
  ProjCase(StringReplace(LDotMain, '//V', 'Ns.|', []));
  GCounter.Ok('dotted: a unit qualifier lists its own exports',
    GHit and Has('TNsOwn'));
  GCounter.Ok('dotted: ... and the used units under it, one segment each',
    Has('Alpha') and Has('Deep') and (BucketOf('Alpha') = cbUnitName) and
    not Has('Ns.Alpha'));
  GCounter.Ok('dotted: ... but no unit the file does not use',
    not Has('Gamma'));
  ProjCase(StringReplace(LDotMain, '//V', 'Ns.Deep.|', []));
  GCounter.Ok('dotted: a pending qualifier lists the next segments',
    GHit and Has('Beta'));
  ProjCase(StringReplace(LDotMain, '//V', 'Zz.|', []));
  GCounter.Ok('dotted: a first segment that is no unit lists the next ones',
    GHit and Has('Leaf'));
  ProjCase(StringReplace(StringReplace(LDotMain, '//V', 'Integer', []),
    'implementation', 'type TQ = Zz.|;'#10'implementation', []));
  GCounter.Ok('dotted: ... in a type declaration too', GHit and Has('Leaf'));
  GComp.Free;
  GComp := nil;
  GProj.Free;
  GProj := nil;
  GProjMid := -1;
  TDirectory.Delete(GDir, True);

  // ======== audit C1/C2: the overload and the frame a call types in =========
  GDir := TPath.Combine(TPath.GetTempPath, 'pastree_complete_ov');
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  TDirectory.CreateDirectory(GDir);
  TFile.WriteAllText(TPath.Combine(GDir, 'extov.pas'), OV_EXT);
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'), OV_MAIN);
  GProj := TPasSemaProject.Create(pfWin32, [GDir], []);
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  GCounter.Ok('C1/C2 mini-project analyzed', GProjMid >= 0);
  // C1: an alias the edited unit declares has no category for its own unit
  // typer, which scored it assignable to `string` - declared first here. An
  // alias of an instantiation is that instance (16.3.1), another unit's too.
  OvCase('Pick(BM).|', 'CreatedF', '');
  OvCase('Pick(TCustBoxM(nil)).|', 'CreatedF', '');
  OvCase('Pick(BU).|', 'CreatedF', '');
  // ...and the same type under two names is an exact match (6.3.1), another
  // unit's class included.
  OvCase('PickC(CM).|', 'CreatedF', '');
  OvCase('PickC(CD).|', 'CreatedF', '');
  OvCase('PickC(''xy'').|', 'IdF', 'CreatedF');
  // A used unit's family was chosen by the argument count alone.
  OvCase('UPick(CD).|', 'CreatedF', '');
  OvCase('UPick(''xy'').|', 'IdF', 'CreatedF');
  // A type name is a class reference: the `class of` overload (15.2.1).
  OvCase('Reg(TCustOv).|', 'CreatedF', '');
  // An open array is scored by its element (6.2.6): an array of string takes
  // `array of string` over `array of const` declared first - a used unit's
  // family and the edited unit's own (read off the buffer's nodes).
  OvCase('UJoin(SU).|', 'CreatedF', '');
  OvCase('MJoin(SM).|', 'CreatedF', '');
  OvCase('MJoin(SU).|', 'CreatedF', '');
  // A `[...]` by its worst element, an inline-typed array by its element
  // (6.3.1, 6.2.6): an exact bracket and an open-array parameter passed on
  // take `array of string` over `array of const` declared first; one
  // element converted leaves `array of const` (a control).
  OvCase('UJoin([''a'', ''b'']).|', 'CreatedF', '');
  OvCase('MJoin([''a'', SU[0]]).|', 'CreatedF', '');
  OvCase('MJoin(OA).|', 'CreatedF', '');
  OvCase('UJoin(OA).|', 'CreatedF', '');
  OvCase('MJoin([1, ''b'']).|', 'IdF', 'CreatedF');
  // A `[...]` for a named dynamic array (6.3.1, fe): exact elements take it
  // (`array of const`, whose TVarRec no unit declares here, scores nothing),
  // an element it does not take leaves it out.
  OvCase('UDyn([''a'', SU[0]]).|', 'CreatedF', '');
  OvCase('UDyn([1, ''b'']).|', 'IdF', 'CreatedF');
  OvCase('MDyn([I]).|', 'CreatedF', '');
  // Type-conversion migration 6: the overload is RANKED as dcc ranks the
  // conversion (6.3.1), the first declared no longer winning a tie of two
  // conversions: `5` takes Byte over Integer (its value, read off the
  // buffer), a Byte Integer over Int64, an Integer Int64 over Double, a
  // class its nearer ancestor, an untyped `const` beats Variant; a `var`
  // parameter refuses a literal. A used unit's family and the edited unit's
  // own; dcc64 probe local/type-conv-2026-11/mig6/probe.
  OvCase('UNum(5).|', 'CreatedF', '');
  OvCase('UNum(I).|', 'IdF', 'CreatedF');
  OvCase('UWid(B).|', 'CreatedF', '');
  OvCase('UFlt(I).|', 'CreatedF', '');
  OvCase('UVar(5).|', 'CreatedF', '');
  OvCase('UVar(I).|', 'IdF', 'CreatedF');
  OvCase('UCls(CD).|', 'CreatedF', '');
  OvCase('UUnt(I).|', 'CreatedF', '');
  OvCase('MNum(5).|', 'CreatedF', '');
  OvCase('MNum(I).|', 'IdF', 'CreatedF');
  OvCase('MWid(B).|', 'CreatedF', '');
  OvCase('MVar(5).|', 'CreatedF', '');
  OvCase('MVar(I).|', 'IdF', 'CreatedF');
  // C2: the written type arguments are the answer (16.5.1), for a generic
  // method of the edited unit and of a used one.
  OvCase('TUtilM.FirstOf<TCustOv>(BU).|', 'CreatedF', '');
  OvCase('TUtilM.FirstOf<TCustAliasM>(BM).|', 'CreatedF', '');
  OvCase('TUtilU.FirstOf<TCustOv>(BU).|', 'CreatedF', '');
  // ...called without parentheses (6.6.1), and beside a plain overload of
  // the name: the written arguments pick the generic one, either way.
  OvCase('TUtilM.Make<TCustOv>.|', 'CreatedF', '');
  OvCase('TUtilU.Make<TCustOv>.|', 'CreatedF', '');
  OvCase('TUtilM.Get<TCustOv>.|', 'CreatedF', '');
  OvCase('TUtilM.Get<TCustOv>().|', 'CreatedF', '');
  OvCase('TUtilM.Get.|', 'IdF', 'CreatedF');
  // Review of 0.146.7-0.146.13 (dcc64 37.0, 2026-11-03): an ancestor's
  // generic overload reached past a derived plain one (16.5.1); a generic
  // method of a generic class instance, its result the class's T closed
  // over the instance; two written type arguments in an unqualified call,
  // which the parser cannot tell from comparisons (nkAmbiguous); an
  // anonymous-method literal takes the `reference to` overload over an `of
  // object` one declared first (6.3.1, LiteralFits).
  OvCase('DD.GetV<TCustOv>.|', 'CreatedF', '');
  OvCase('DD.GetV<TCustOv>().|', 'CreatedF', '');
  OvCase('DD.GetV.|', 'IdF', 'CreatedF');
  OvCase('GG.Pair<Integer>(1).|', 'CreatedF', '');
  OvCase('Two<Integer, TCustOv>(1).|', 'CreatedF', '', '//OV2'#10);
  OvCase('URun(procedure begin end).|', 'CreatedF', '');
  OvCase('MRun(procedure begin end).|', 'CreatedF', '');
  GComp.Free;
  GComp := nil;
  GProj.Free;
  GProj := nil;
  GProjMid := -1;
  TDirectory.Delete(GDir, True);

  // ======== expected-type ranking (pastree-lsp, 2026-11-04) ================
  GDir := TPath.Combine(TPath.GetTempPath, 'pastree_complete_smoke_exp');
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  TDirectory.CreateDirectory(GDir);
  TFile.WriteAllText(TPath.Combine(GDir, 'extexp.pas'), EXP_EXT);
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'),
    EXP_HEAD_A + EXP_HEAD_B + PROJ_TAIL);
  GProj := TPasSemaProject.Create(pfWin32, [GDir], []);
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  GCounter.Ok('expected-type mini-project analyzed', GProjMid >= 0);
  // The enumeration of the left side first - its values, its variables,
  // its constants, a function returning it; another enumeration, an
  // integer after them, proven wrong; the type itself fits as a cast
  // (`TColor2(X)`), another enumeration type does not; a class and a class
  // value lead somewhere (`A.Color`); no procedure at all.
  ExpCase('if C = | then;', 'clRed,clGreen,C,ExtColor,ExtColorOf,CRed',
    'TColor2', 'shRound,S,I,TShape2', 'ExtReset,LocalProc', '', 'A,TAnimal');
  ExpCase('C := |;', 'clRed,C,ExtColor,ExtColorOf', '', 'shSquare,I',
    'ExtReset,LocalProc');
  ExpCase('if C <> cl| then;', 'clRed,clGreen', '', '', 'ExtReset');
  ExpCase('if (I = 1) and (C = |) then;', 'clRed', '', 'shRound', 'ExtReset');
  // A class: itself, then a descendant and nil; an unrelated class leads
  // through its members, an enumeration is wrong.
  ExpCase('A := |;', 'A', 'D,nil', 'C', 'ExtReset', '', 'K');
  ExpCase('if A <> | then;', 'A', 'D,nil', '', 'ExtReset', '', 'K');
  // Numbers: an integer fits a float, not the reverse.
  ExpCase('I := |;', 'I,ExtCount', '', 'F,C', 'ExtReset');
  // The compiler's own routines by the seed table: Str and Inc are
  // procedures, High and Copy functions.
  GCounter.Ok('expected type: I := | leaves out Str and Inc, keeps High',
    not Has('Str') and not Has('Inc') and Has('High') and Has('Copy'));
  ExpCase('F := |;', 'F', 'I,ExtCount', 'C', 'ExtReset');
  // The edited unit's own enumeration, which the analysis knows...
  ExpCase('LE := |;', 'leOne,leTwo,LE', '', 'clRed', 'ExtReset');
  // ...and one only the overlay has (declared since the last analysis).
  ExpCase('var Fresh: TFresh := frA; if Fresh = | then;', 'frA,frB', '',
    'clRed,leOne', 'ExtReset', '  TFresh = (frA, frB);'#10);
  // A procedural left side takes a procedure: nothing is filtered.
  ExpCase('N := |;', '', 'nil', '', '');
  GCounter.Ok('expected type: N := | lists the procedures',
    Has('ExtReset') and Has('LocalProc') and Has('Str'));
  // An operand of an operator is ranked by its left operand (the operator
  // rows below), and lists no procedure. A comparison's longer left side
  // is typed as the expression it is: the sum, the concatenation.
  ExpCase('I := I + |;', 'I', 'F', 'C,clRed', 'ExtReset');
  ExpCase('if I + 1 = | then;', 'I,ExtCount', '', 'C,ExtStr', 'ExtReset');
  ExpCase('if ExtStr + ExtCh <> | then;', 'ExtStr', 'ExtCh', 'I', 'ExtReset');
  ExpCase('if 1 < | then;', 'I', '', 'ExtStr', 'ExtReset');
  // The seeded True and False are Booleans; nil fits a dynamic array; a
  // dynamic array whose element fits starts `A[I]`.
  // A comparison makes a Boolean of any value: nothing is wrong there.
  ExpCase('B := |;', 'True,False,B', '', '', 'ExtReset', '', 'I,C');
  // An array of enumerations reaches no array of integers - not itself,
  // not through `[I]` (until ValueReaches it was taken as leading).
  ExpCase('Arr := |;', 'Arr,ExtFlags', 'nil', 'I,ExtColors', 'ExtReset');
  ExpCase('I := |;', 'I', 'ExtFlags,Arr', 'ExtColors', 'ExtReset');
  ExpCase('C := |;', 'C', 'ExtColors', 'ExtFlags', 'ExtReset');
  // After a dot the same holds for the members: the operator stands before
  // the whole chain.
  ExpCase('A := ExtOwner.|;', 'Pet', 'Dog', 'Color,Count', 'Reset', '',
    'Car,Next');
  ExpCase('C := ExtOwner.Next.|;', 'Color', '', 'Count', 'Reset', '', 'Pet');
  // A compiler function the engine cannot type leads somewhere.
  ExpCase('I := |;', '', '', '', 'ExtReset', '', 'Ord,Copy');
  // An inline declaration expects its own type, as an assignment would.
  ExpCase('var Z: TColor2 := |;', 'clRed,C', '', 'shSquare,I', 'ExtReset');
  ExpCase('const Z: TColor2 = |;', 'clRed', '', 'shSquare', 'ExtReset');
  ExpCase('var Z: TAnimal := |;', 'A', 'D,nil', '', 'ExtReset', '', 'K');
  ExpCase('I := 0;', 'clRed', '', 'shSquare', '',
    '  TCb = procedure(Z: TColor2 = |);'#10);
  // A subrange is its base type, a function with parameters its result.
  ExpCase('C := |;', '', '', 'ExtSub,ExtSubOf,ExtIntOf,ExtBig,ExtHuge,ExtQual', 'ExtReset');
  ExpCase('I := |;', 'ExtIntOf', 'ExtSub,ExtSubOf', '', 'ExtReset');
  // A record with a conversion operator takes the values its operators
  // take - `Implicit(A: Integer)` an Integer, not an enumeration.
  ExpCase('ExtVal := |;', 'ExtVal', 'I,ExtCount', 'C', 'ExtReset');
  // A pointer leads where it points: to members, not to a Char.
  ExpCase('C := |;', '', '', 'ExtP', 'ExtReset', '', 'ExtPOwner');
  // A record leads only where a member, an element of an array member, a
  // static function's result does: TGuid2 (a TGUID - integers, an array of
  // Byte, a string, itself) reaches no enumeration, THasColor and a record
  // holding one do, a class member may reach anything. A type name is
  // judged as its value: `TGuid2(...)` and the seeded `string` are wrong.
  ExpCase('C := |;', '', '', 'ExtGuid,ExtGuidOf,TGuid2,string', 'ExtReset',
    '', 'ExtHas,ExtNested,ExtWithObj');
  ExpCase('I := |;', '', '', '', 'ExtReset', '', 'ExtGuid,ExtGuidOf');
  // An untyped Pointer converts to a class (dcc takes `A := P`) but is no
  // value anyone assigns there: it leads (a cast), below the fits.
  ExpCase('A := |;', 'A', 'D', '', 'ExtReset', '', 'ExtPtr');
  ExpCase('Arr := |;', '', '', '', 'ExtReset', '', 'ExtPtr');
  ExpCase('ExtP := |;', '', 'ExtPtr', '', 'ExtReset');
  // A condition expects a Boolean: no procedure is listed, an intrinsic is
  // typed by the table's result (Assigned, Odd), and nothing is wrong - a
  // comparison makes a Boolean of any value.
  ExpCase('if | then;', 'B,Assigned,Odd,True', '', '', 'ExtReset,LocalProc',
    '', 'I,C,ExtOwner');
  ExpCase('if Ass| then;', 'Assigned', '', '', 'Assert');
  ExpCase('while not | do;', 'B,Assigned', '', '', 'ExtReset');
  ExpCase('repeat until |;', 'B', '', '', 'ExtReset');
  ExpCase('if ExtOwner.| then;', '', '', '', 'Reset', '', 'Color,Count');
  ExpCase('I := |;', 'SizeOf', '', '', 'ExtReset');
  // An operand of `and` / `or` / `xor` takes the left one's type: a Boolean
  // (logical), an integer (bitwise); `and` binds tighter than `=`, so in
  // `I = I and |` the left operand is the second I. No procedure is listed.
  ExpCase('if B and | then;', 'B,Assigned', '', '', 'ExtReset,LocalProc');
  ExpCase('while (I > 0) or | do;', 'B', '', '', 'ExtReset');
  ExpCase('B := B xor |;', 'B', '', '', 'ExtReset');
  ExpCase('I := I and |;', 'I', '', '', 'ExtReset,LocalProc');
  ExpCase('if I = I and | then;', 'I', '', '', 'ExtReset');
  ExpCase('if B and not | then;', 'B', '', '', 'ExtReset');
  // A grouping paren stands where the `(` does - except where that is a
  // Boolean: right after the `(` a comparison's left side is typed, a value
  // of any type, so nothing is ranked there (decided by Alex, 2026-11-09);
  // inside the paren, after a Boolean operator, the Boolean is back.
  for var LFresh in ['if (| then;', 'if ((| then;', 'if (B) and (| then;',
    'while (| do;', 'if not (| then;', 'B := (|;'] do
  begin
    ProjCase(EXP_HEAD_A + EXP_HEAD_B + '  ' + LFresh + #10 + PROJ_TAIL);
    var LRanked := False;
    for var LIt in GItems do
      if LIt.Match in [cmExact, cmCompatible] then
        LRanked := True;
    GCounter.Ok('a fresh paren in a Boolean position ranks nothing: ' + LFresh,
      GHit and Has('B') and Has('I') and not LRanked and not Has('ExtReset'));
  end;
  ExpCase('if (B and | then;', 'B', '', '', 'ExtReset');
  ExpCase('if (I > 0) and (B or | then;', 'B', '', '', 'ExtReset');
  ExpCase('I := (|;', 'I', '', '', 'ExtReset');
  // `not` elsewhere: a Boolean where a Boolean is expected, the integer
  // where an integer is (a bitwise not).
  ExpCase('B := not |;', 'B', '', '', 'ExtReset');
  ExpCase('I := not |;', 'I', '', '', 'ExtReset');
  ExpCase('Assert(not |);', 'B', '', '', 'ExtReset');
  // An operand of an arithmetic operator, ranked by the left operand's
  // family, no procedure listed. A number: after `+` `-` `*` `/` the left
  // one's own type first, any integer or float fits; `div` `mod` `shl`
  // `shr` want an integer, a float is wrong there.
  ExpCase('I := I + |;', 'I,ExtCount', 'F', 'B,C,ExtStr,ExtSet',
    'ExtReset,LocalProc');
  ExpCase('F := F * |;', 'F', 'I,ExtCount', 'B,ExtStr', 'ExtReset');
  ExpCase('F := I / |;', 'I', 'F', 'B', 'ExtReset');
  ExpCase('F := F - |;', 'F', 'I', 'ExtCh', 'ExtReset');
  ExpCase('I := I div |;', 'I,ExtCount', '', 'F,B', 'ExtReset,LocalProc');
  ExpCase('I := I mod |;', 'I', '', 'F', 'ExtReset');
  ExpCase('I := I shl |;', 'I', '', 'F', 'ExtReset');
  ExpCase('I := I shr |;', 'I', '', 'F', 'ExtReset');
  ExpCase('I := I + ExtOwner.|;', 'Count,Total', '', 'Color', 'Reset');
  // A string or a Char after `+`: a string, a Char converts.
  ExpCase('ExtStr := ExtStr + |;', 'ExtStr', 'ExtCh', 'I,F,C',
    'ExtReset,LocalProc');
  ExpCase('ExtStr := ExtCh + |;', 'ExtStr', 'ExtCh', 'I', 'ExtReset');
  // A set after `+` `-` `*`: the set; `S + [|` is the set-element context.
  ExpCase('ExtSet := ExtSet + |;', 'ExtSet', '', 'I,C', 'ExtReset');
  ExpCase('ExtSet := ExtSet - [|];', 'C,clRed,ExtColor', '', 'I,ExtSet',
    'ExtReset,LocalProc');
  ExpCase('ExtSet := ExtSet * [clRed, |];', 'C,clGreen', '', 'I',
    'ExtReset');
  ExpCase('if C in ExtSet + [|] then;', 'C', '', 'I', 'ExtReset');
  // A dynamic array after `+`: its own type, its element inside `[`.
  ExpCase('Arr := Arr + |;', 'Arr,ExtFlags', '', 'I', 'ExtReset');
  ExpCase('Arr := Arr + [|];', 'I,ExtCount', '', 'C', 'ExtReset');
  // A typed pointer after `+` `-`: an integer (dcc 37 takes `P + I` for a
  // PChar); an untyped Pointer takes no arithmetic and ranks nothing.
  ExpCase('ExtP := ExtP + |;', 'I,ExtCount', '', 'F,ExtStr', 'ExtReset');
  ExpCase('ExtP := ExtP - |;', 'I', '', 'F', 'ExtReset');
  ExpCase('ExtPtr := ExtPtr + |;', '', '', '', 'ExtReset,LocalProc');
  GCounter.Ok('operator: an untyped Pointer ranks nothing',
    Has('I') and (ItemNamed('I').Match = cmOther));
  // A record: its `class operator`'s right parameter for that operator -
  // Add takes a TVec, Multiply a Double.
  ExpCase('ExtVec := ExtVec + |;', 'ExtVec', '', 'I,F,ExtStr', 'ExtReset');
  ExpCase('ExtVec := ExtVec * |;', 'F', 'I', 'ExtStr', 'ExtReset');
  // No family the operator takes: nothing is ranked, no procedure listed.
  ExpCase('I := B + |;', '', '', '', 'ExtReset,LocalProc');
  GCounter.Ok('operator: a Boolean left of `+` ranks nothing',
    Has('B') and (ItemNamed('B').Match = cmOther));
  ExpCase('ExtStr := ExtStr - |;', '', '', '', 'ExtReset');
  GCounter.Ok('operator: a string left of `-` ranks nothing',
    Has('ExtStr') and (ItemNamed('ExtStr').Match = cmOther));
  ExpCase('F := F div |;', '', '', '', 'ExtReset');
  GCounter.Ok('operator: a float left of `div` ranks nothing',
    Has('I') and (ItemNamed('I').Match = cmOther));
  // Precedence (5.2.1): the left operand of `*` in `F + I * |` is I, of `+`
  // in `B = I + |` is I (`=` binds loosest), of `+` in `I - F + |` the
  // difference (left-associative: Extended, so neither I nor F is exact).
  ExpCase('F := F + I * |;', 'I', 'F', 'B', 'ExtReset');
  ExpCase('if B = I + | then;', 'I', 'F', 'B', 'ExtReset');
  ExpCase('F := I - F + |;', '', 'I,F', 'B', 'ExtReset');
  ExpCase('F := (I + F) * |;', '', 'I,F', 'B', 'ExtReset');
  ExpCase('I := (I) + |;', 'I', 'F', 'B', 'ExtReset');
  ExpCase('I := 2 * I + |;', 'I', 'F', 'B', 'ExtReset');
  ExpCase('F := 1.5 + |;', '', 'I,F', 'B', 'ExtReset');
  ExpCase('ExtStr := ''a'' + |;', 'ExtStr', 'ExtCh', 'I', 'ExtReset');
  ExpCase('ExtStr := ''ab'' + |;', 'ExtStr', 'ExtCh', 'I', 'ExtReset');
  // A left operand longer than a designator for `and` / `or` / `xor`: the
  // product, the conjunction; `and` binds tighter than `>`, so in
  // `I + 1 > I and |` the left operand is I.
  ExpCase('I := I * I and |;', 'I', '', 'B', 'ExtReset');
  ExpCase('if (I > 0) and B or | then;', 'B', '', '', 'ExtReset');
  ExpCase('if I + 1 > I and | then;', 'I', '', '', 'ExtReset');
  // A sign stands where its position puts it: an integer as it is (a float
  // is wrong for `I := -|`), a float with any number fitting.
  ExpCase('I := -|;', 'I', '', 'F', 'ExtReset,LocalProc');
  ExpCase('F := -|;', 'F', 'I', 'B', 'ExtReset');
  ExpCase('I := I + -|;', 'I', 'F', 'B', 'ExtReset');
  ExpCase('I := I * -I + |;', 'I', 'F', 'B', 'ExtReset');
  ExpCase('if C = ExtOwner.Co| then;', 'Color', '', 'Count', 'Reset');
  // A member access as an argument is no value of the left side's type:
  // the argument's own parameter decides - Ord's is untyped, so nothing is
  // ranked, but a procedure is no argument.
  ExpCase('I := Ord(ExtOwner.|);', '', '', 'Color,Pet', 'Reset');
  // A call argument expects its parameter's type; no procedure is listed.
  ExpCase('ExtOne(|);', 'clRed,C,ExtColor,ExtColorOf,CRed', 'TColor2',
    'shRound,I', 'ExtReset,LocalProc', '', 'A,ExtOwner');
  // A routine of the unit being edited, called from another routine of it
  // (an IDE test: `Test(|)` ranked nothing).
  ExpRoutines('a routine of this unit as the callee',
    'procedure Take(AC: TColor2);'#10'begin'#10'end;'#10 +
    'procedure Run;'#10'var'#10'  C: TColor2;'#10'  I: Integer;'#10 +
    'begin'#10'  Take(|)'#10'end;'#10,
    'clRed,C', '', 'shRound,I', 'ExtReset,Run');
  // The IDE's shape: a plain routine of the unit called from a method of
  // its class, the statement unterminated, the parameter a class (the
  // mini-project has no TObject: TAnimal stands for it).
  ExpSrc(EXP_HEAD_A + '  TFrm = class'#10 +
    '    procedure Click(Sender: TAnimal);'#10'  end;'#10 +
    'implementation'#10 +
    'procedure Take(AObj: TAnimal);'#10'begin'#10'end;'#10 +
    'procedure TFrm.Click(Sender: TAnimal);'#10'var'#10 +
    '  Act: Integer;'#10'  D: TDog;'#10'begin'#10'  Take(|)'#10'end;'#10 +
    'end.'#10, 'Sender', 'D', 'Act', 'Take,Click,ExtReset', '',
    'a class parameter of this unit''s routine, from a method');
  ExpCase('ExtOne(cl|);', 'clRed,clGreen', '', '', 'ExtReset');
  // Overloads: the best fit for the arguments already written, among
  // those taking this many; with none written, the first declared.
  ExpCase('ExtTake(|);', 'clRed,C', '', 'shRound', 'ExtReset');
  ExpCase('ExtTake(C, |);', 'I,ExtCount', '', 'C,shRound', 'ExtReset');
  ExpCase('ExtTake(A, |);', 'shRound,S', '', 'clRed,I', 'ExtReset');
  ExpCase('ExtTake(D, |);', 'shSquare,S', '', 'clRed', 'ExtReset');
  // An argument naming another unit's enumeration value picks the overload
  // as a variable of its type does.
  ExpCase('ExtPut(shRound, |);', 'clRed,C', '', 'I,shSquare', 'ExtReset');
  ExpCase('ExtPut(clGreen, |);', 'I,ExtCount', '', 'C,shRound', 'ExtReset');
  ExpCase('ExtPut(S, |);', 'clRed,C', '', 'I', 'ExtReset');
  // A later argument written after the caret counts as well (the caret on
  // a name: an empty first argument, `(, X)`, parses as no call).
  ExpCase('ExtTake(A|, S);', 'A', '', '', 'ExtReset');
  ExpCase('ExtTake(C|, S);', 'A', '', '', 'ExtReset');
  ExpCase('ExtTake(C|, I);', 'C', '', '', 'ExtReset');
  // A method; a member after a dot inside the argument.
  ExpCase('ExtOwner.Paint(|);', 'clRed,C', '', 'I', 'ExtReset');
  ExpCase('ExtOne(ExtOwner.|);', 'Color', '', 'Count', 'Reset', '',
    'Pet,Car');
  ExpCase('ExtTake(A, ExtOwner.Next.|);', '', '', 'Color,Count', 'Reset', '',
    'Pet');
  // Nested calls: the innermost argument list decides; an argument typed
  // by a call picks the overload.
  ExpCase('ExtOne(ExtPick(|));', 'shRound,S', '', 'clRed', 'ExtReset');
  ExpCase('ExtTake(ExtPick(S), |);', 'I', '', 'shRound', 'ExtReset');
  ExpCase('ExtTake(ExtPick(|), 1);', 'shRound', '', 'clRed', 'ExtReset');
  // A procedural parameter takes a procedure.
  ExpCase('ExtOnEvent(|);', 'ExtReset,LocalProc', 'nil',
    'ExtClickProc,ExtTake', '');
  GCounter.Ok('expected type: a procedural argument lists the procedures',
    Has('ExtReset') and Has('LocalProc') and Has('ExtClickProc'));
  // A `var` / `out` argument: a variable of exactly that type; no constant,
  // no function, no procedure; a value that converts is wrong, a class may
  // reach one, a property is no variable.
  ExpCase('ExtSwap(|);', 'C,ExtColor', '', 'I,S', 'clRed,CRed,ExtColorOf,' +
    'ExtReset,True,ExtPick', '', 'ExtOwner,A');
  ExpCase('ExtSwap(C, |);', 'I,ExtCount', '', 'ExtSub,F,C', 'ExtIntOf,' +
    'ExtReset,clRed');
  ExpCase('ExtSwap(C, ExtOwner.|);', 'Count', '', 'Color,Total', 'Car,Reset',
    '', 'Next');
  // An intrinsic's `var` parameter: no constant, function or procedure.
  // Its shape ranks (the replay of every context: 5% of `Inc(` / `Dec(` /
  // `SetLength(` ranked): Inc takes an ordinal or a typed pointer - an
  // integer, an enumeration, a Boolean fit, a float is wrong, an object
  // leads; SetLength a string or a dynamic array.
  ExpCase('Inc(|);', '', 'I,C,B,LE', 'F', 'clRed,CRed,ExtColorOf,ExtReset,' +
    'True', '', 'A');
  ExpCase('Dec(|, 2);', '', 'I,C', 'F', 'clRed,ExtReset', '', 'A');
  ExpCase('SetLength(|, 2);', '', 'Arr', 'I,F,C', 'clRed,ExtReset', '', 'A');
  // `Assigned(|` a reference: a class, a procedural value, a dynamic array
  // fit; a scalar is wrong (dcc 37: a string is E2008); no procedure.
  ExpCase('if Assigned(|) then;', '', 'A,D,N,Arr', 'I,F,C', 'ExtReset,' +
    'LocalProc');
  // Their later arguments are values, unranked as before.
  ExpCase('Inc(I, |);', '', '', '', 'ExtReset');
  // An intrinsic's typed value parameter is ranked by the table.
  ExpCase('Assert(|);', 'B,True', '', '', 'ExtReset');
  ExpCase('Odd(|);', 'I', '', 'C', 'ExtReset');
  // An untyped, an open-array or a generic parameter expects no type, and
  // still takes no procedure.
  ExpCase('ExtUntyped(|);', '', '', 'I,C,clRed', 'ExtReset,LocalProc');
  ExpCase('ExtUntyped(C, |);', 'I', '', 'C', 'ExtReset');
  ExpCase('ExtOpen(|);', '', '', 'I,C', 'ExtReset');
  ExpCase('TUtil.Max(|);', '', '', 'I,C', 'ExtReset');
  ExpCase('FillChar(|);', '', '', 'I,C', 'clRed,ExtColorOf,ExtReset');
  // A grouping paren is no argument: it stands where its `(` does, here
  // the right side of `:=` (no procedure); a cast is its own context
  // (below).
  ExpCase('I := (|);', 'I', '', 'C', 'ExtReset');
  ExpCase('ExtOwner.|;', '', '', 'Color,Pet', '');
  GCounter.Ok('expected type: members in a statement keep the procedures',
    Has('Reset'));
  // `Exit(|` returns the enclosing routine's result: a function's type is
  // expected and no procedure listed; a procedure (Run), a procedure
  // nested in a function and an anonymous procedure expect nothing.
  ExpRoutines('Exit in a function',
    'function Fn: TColor2;'#10'var I: Integer;'#10'begin'#10 +
    '  Exit(|);'#10'end;'#10, 'clRed,ExtColor,ExtColorOf,CRed', 'TColor2',
    'shRound,I', 'ExtReset');
  ExpRoutines('Exit with a prefix',
    'function Fn: TColor2;'#10'begin'#10'  Exit(cl|);'#10'end;'#10,
    'clRed,clGreen', '', '', 'ExtReset');
  // In a procedure `Exit(X)` is E2025 (dcc 37): nothing is listed.
  ProjCase(EXP_HEAD_A + EXP_HEAD_B + '  Exit(|);'#10 + PROJ_TAIL);
  GCounter.Ok('expected type: Exit in a procedure lists nothing',
    GHit and (Length(GItems) = 0),
    procedure
    begin
      Writeln('    items=', Length(GItems));
    end);
  ProjCase(EXP_HEAD_A + 'implementation'#10 +
    'function Fn: TColor2;'#10 +
    '  procedure Inner;'#10'  begin'#10'    Exit(|);'#10'  end;'#10 +
    'begin'#10'  Result := clRed;'#10'end;'#10'end.'#10);
  GCounter.Ok('expected type: Exit in a procedure nested in a function ' +
    'lists nothing', GHit and (Length(GItems) = 0),
    procedure
    begin
      Writeln('    items=', Length(GItems));
    end);
  ProjCase(EXP_HEAD_A + 'implementation'#10 +
    'type TLoc = class constructor Create; end;'#10 +
    'constructor TLoc.Create;'#10'begin'#10'  Exit(|);'#10'end;'#10'end.'#10);
  GCounter.Ok('expected type: Exit in a constructor lists nothing',
    GHit and (Length(GItems) = 0));
  // `Exit;` with no parenthesis in a procedure is a statement as before.
  ProjCase(EXP_HEAD_A + EXP_HEAD_B + '  Exit; |'#10 + PROJ_TAIL);
  GCounter.Ok('expected type: a statement after Exit lists the scope',
    GHit and Has('ExtReset'));
  ExpRoutines('Exit in a function nested in a procedure',
    'procedure Outer;'#10 +
    '  function Inner: TShape2;'#10'  begin'#10'    Exit(|);'#10'  end;'#10 +
    'begin'#10'end;'#10, 'shRound,shSquare', '', 'clRed', 'ExtReset');
  ExpRoutines('Exit in a method',
    'type TLoc = class function Get: TShape2; end;'#10 +
    'function TLoc.Get: TShape2;'#10'begin'#10'  Exit(|);'#10'end;'#10,
    'shRound', '', 'clRed', 'ExtReset');
  // A `case` selector takes any ordinal - an integer, an enumeration, a
  // Char, a Boolean; a float or a string type is wrong, a class leads to
  // one, and since 0.174.0 so does a string value (`case S[I] of`).
  ExpCase('case | of end;', '', 'C,I,LE,B,True,ExtColorOf,clRed,Integer',
    'F,string', 'ExtReset,LocalProc', '', 'A,ExtOwner');
  ExpCase('case ExtOwner.| of end;', '', 'Color,Count,Total', '', 'Reset',
    '', 'Pet,Next');
  // A `case` label is a constant of the selector's type: no variable, no
  // typed constant, no function or procedure (an intrinsic a constant
  // expression may call stays). Over an enumeration of another unit, on
  // the first label line, a later one, after `,` and `..`.
  ExpCase('case C of | end;', 'clRed,clGreen,CRed', 'TColor2', 'shRound',
    'C,ExtColor,ExtColorOf,CGreenT,ExtReset,I,ExtPick,LocalProc', '', 'Ord');
  ExpCase('case C of cl| end;', 'clRed,clGreen', '', '', 'ExtColorOf');
  ExpCase('case C of clRed: ; | end;', 'clGreen', '', 'shRound',
    'C,ExtColorOf,ExtReset');
  ExpCase('case C of clRed: begin I := 1; end; | end;', 'clGreen', '',
    'shRound', 'C,ExtReset');
  ExpCase('case C of clRed: if B then I := 1 else I := 2; | end;', 'clGreen',
    '', '', 'C,ExtReset');
  ExpCase('case C of clRed, | : ; end;', 'clGreen', '', 'shRound',
    'C,ExtColorOf');
  ExpCase('case C of clRed..| : ; end;', 'clGreen', '', 'shRound', 'C');
  ExpCase('case I of 1, 2..| : ; end;', '', '', 'clRed', 'I,ExtCount');
  ExpCase('case LE of | end;', 'leOne,leTwo', '', 'clRed', 'LE');
  ExpCase('case ExtOwner.Color of | end;', 'clRed', '', 'shRound',
    'ExtColor');
  // A nested case: the innermost open one decides; past its `end` the
  // outer one again.
  ExpCase('case S of shRound: case C of clRed: ; | end; end;', 'clGreen', '',
    'shRound', 'C');
  ExpCase('case S of shRound: case C of clRed: ; end; | end;', 'shSquare',
    '', 'clRed', 'S');
  // Not a label: an argument inside an arm, a statement inside an arm's
  // block, the case's `else` part.
  ExpCase('case C of clRed: ExtTake(C, |); end;', 'I,ExtCount', '',
    'shRound', 'ExtReset');
  ProjCase(EXP_HEAD_A + EXP_HEAD_B +
    '  case C of clRed: begin I := 1; | end; end;'#10 + PROJ_TAIL);
  GCounter.Ok('expected type: a statement in an arm''s block lists ' +
    'variables', (GCtx = ccStatement) and Has('I') and Has('ExtReset'));
  ProjCase(EXP_HEAD_A + EXP_HEAD_B +
    '  case C of clRed: ; else I := 1; | end;'#10 + PROJ_TAIL);
  GCounter.Ok('expected type: the case''s else part lists variables',
    (GCtx = ccStatement) and Has('I') and Has('ExtReset'));
  // `for` bounds expect the counter's type - the first, after `to`, after
  // `downto`; an enumeration counter takes its constants.
  ExpCase('for I := | to 10 do;', 'I,ExtCount', '', 'F,C', 'ExtReset');
  ExpCase('for I := 0 to | do;', 'I,ExtCount', '', 'F,C', 'ExtReset');
  ExpCase('for I := 10 downto | do;', 'I,ExtCount', '', 'F,C', 'ExtReset');
  ExpCase('for I := Length(Arr) - 1 downto | do;', 'I', '', 'C', 'ExtReset');
  ExpCase('for C := | to clGreen do;', 'clRed,C,ExtColor', '', 'shSquare,I',
    'ExtReset');
  ExpCase('for C := clRed to | do;', 'clGreen,C', '', 'shSquare,I',
    'ExtReset');
  // An inline counter: a declared type is expected, an inferred one is not
  // known yet - no procedure either way.
  ExpCase('for var J: Integer := | to 10 do;', 'I,ExtCount', '', 'C',
    'ExtReset');
  ExpCase('for var J := | to 10 do;', '', '', '', 'ExtReset');
  ExpCase('for var J := 0 to | do;', '', '', '', 'ExtReset');
  // For-in: what can be enumerated - an array, a set, a string, a class
  // with GetEnumerator - its element of the counter's type first; a value
  // with members leads, a scalar is wrong.
  ExpCase('for I in | do;', 'Arr,ExtFlags', '', 'I,F,C,ExtCount', 'ExtReset',
    '', 'ExtColors,ExtSet,ExtBag,ExtOwner');
  ExpCase('for C in | do;', 'ExtColors,ExtSet,ExtBag', '', 'I,C,ExtCount',
    'ExtReset', '', 'Arr,ExtOwner');
  ExpCase('for var X in | do;', '', 'Arr,ExtFlags,ExtColors,ExtSet,ExtBag,ExtStr',
    'I,F,C,ExtCount', 'ExtReset', '', 'ExtOwner');
  // A helper of an ordinal type providing GetEnumerator does not make it a
  // collection: dcc 37 rejects `for X in S` (E2430).
  ExpCase('for C in | do;', '', '', 'S,I', 'ExtReset');
  ExpCase('for C in Ext| do;', 'ExtColors,ExtSet,ExtBag', '', 'ExtCount',
    'ExtReset', '', 'ExtFlags');
  ExpRoutines('for Ch in |',
    'procedure P;'#10'var'#10'  Ch: Char;'#10'begin'#10 +
    '  for Ch in | do;'#10'end;'#10, 'ExtStr', '', 'ExtCount,ExtColor',
    'ExtReset', 'ExtFlags,ExtSet');
  // An index: Integer for a dynamic array and a string, the declared type
  // of a static array's dimension, an array property's parameter (a default
  // one through the bare brackets); never a procedure.
  ExpCase('I := Arr[|];', 'I,ExtCount', '', 'F,C', 'ExtReset');
  ExpCase('I := ExtStr[|];', 'I,ExtCount', '', 'F,C', 'ExtReset');
  ExpCase('I := ExtByColor[|];', 'clRed,C,ExtColor', '', 'shSquare,I',
    'ExtReset');
  ExpCase('I := ExtGrid[|, shRound];', 'I,ExtCount', '', 'C', 'ExtReset');
  ExpCase('I := ExtGrid[0, |];', 'shRound,S', '', 'clRed,I', 'ExtReset');
  ExpCase('I := ExtDict[|];', 'clRed,C', '', 'shSquare,I', 'ExtReset');
  ExpCase('I := ExtDict.Items[|];', 'clRed,C', '', 'shSquare,I', 'ExtReset');
  ExpCase('I := ExtDict.Named[ExtStr, |];', 'shRound,S', '', 'clRed,I',
    'ExtReset');
  ExpCase('Arr[|] := 0;', 'I,ExtCount', '', 'C', 'ExtReset');
  ExpCase('I := Arr[ExtOwner.|];', 'Count', '', 'Color', 'Reset');
  ExpCase('I := GLA[|];', 'leOne,LE', '', 'clRed,I', 'ExtReset',
    '  TLocalArr = array[TLocalEnum] of Integer;'#10'var GLA: TLocalArr;'#10);
  // A set element: the set's base - after `,` and `..` too; for `in` the
  // left operand's type; Include's second argument; an open array
  // argument's element.
  ExpCase('ExtSet := [|];', 'clRed,C,ExtColor', '', 'shSquare,I', 'ExtReset');
  ExpCase('ExtSet := [clRed, |];', 'clGreen,C', '', 'shSquare,I', 'ExtReset');
  ExpCase('ExtSet := [clRed..|];', 'clGreen,C', '', 'shSquare,I', 'ExtReset');
  ExpCase('if C in [|] then;', 'clRed,C', '', 'shSquare,I', 'ExtReset');
  ExpCase('if C in [clRed, |] then;', 'clGreen,C', '', 'shSquare,I',
    'ExtReset');
  ExpCase('if ExtSet = [|] then;', 'clRed,C', '', 'shSquare,I', 'ExtReset');
  ExpCase('Include(ExtSet, |);', 'clRed,C', '', 'shSquare,I', 'ExtReset');
  ExpCase('ExtOpen([|]);', 'I,ExtCount', '', 'C', 'ExtReset');
  ExpCase('ExtOpen([1, |]);', 'I,ExtCount', '', 'C', 'ExtReset');
  ExpCase('Arr := [|];', 'I,ExtCount', '', 'C', '');
  // A value typecast ranks by the cast's family, not its type: any ordinal
  // for an ordinal type, any reference for a class or a pointer type; a
  // procedure is never its operand. A constructor's `(` is a call.
  ExpCase('I := Int64(|);', '', 'I,C,ExtCount,clRed,B', 'F,ExtStr',
    'ExtReset,LocalProc', '', 'ExtOwner');
  ExpCase('I := Byte(|);', '', 'I,C,clRed', 'F,ExtStr', 'ExtReset');
  ExpCase('ExtOne(TColor2(|));', '', 'I,C,shRound,S', 'F,ExtStr', 'ExtReset');
  ExpCase('C := TColor2(|);', '', 'I,C,shRound', 'F,ExtStr', 'ExtReset');
  ExpCase('C := TLocalEnum(|);', '', 'I,LE,C', 'F,ExtStr', 'ExtReset');
  ExpCase('A := TAnimal(|);', '', 'A,D,K,ExtOwner,ExtPtr,N,nil', 'F,C,ExtStr,B',
    'ExtReset,LocalProc', '', 'I,ExtCount');
  ExpCase('A := TAnimal(Ext|);', '', 'ExtOwner,ExtPtr', 'ExtColor,ExtStr',
    'ExtReset', '', 'ExtCount');
  ExpCase('ExtP := PChar(|);', '', 'ExtStr,ExtPtr,A,Arr', 'F,C',
    'ExtReset', '', 'I');
  ExpCase('ExtPtr := Pointer(|);', '', 'Arr,ExtStr,A,nil', 'F,C', 'ExtReset');
  // A float cast: any number, and a value of exactly its size (dcc 37,
  // E2089 otherwise); a record of another size leads. A record cast: a
  // value of exactly its size, never a true constant or an enumeration
  // value (E2089).
  ExpCase('F := Double(|);', '', 'I,F,ExtCount,ExtSingle,ExtR8',
    'C,B,clRed,ExtCh', 'ExtReset,LocalProc', '', 'ExtR4,ExtGuid');
  ExpCase('ExtSingle := Single(|);', '', 'I,F,ExtR4', 'C,B', 'ExtReset', '',
    'ExtR8,ExtGuid');
  ExpCase('ExtR4 := TRec4(|);', '', 'I,ExtCount,ExtSingle,ExtR4',
    'F,C,B,ExtCh,CMax,clRed', 'ExtReset,LocalProc', '', 'ExtR8,ExtGuid');
  ExpCase('ExtR8 := TRec8(|);', '', 'F,ExtR8', 'I,ExtSingle,C', 'ExtReset', '',
    'ExtR4,ExtGuid');
  ExpCase('A := TPen.Create(|);', 'C,clRed', '', 'I,shRound', 'ExtReset');
  // A `with` item is a value with members: a class, a record, an
  // interface, a class's name; a scalar is wrong, an array or a pointer
  // leads; no procedure. After a `,` of the list too; a `,` of an
  // argument list inside the body is the argument's.
  ExpCase('with | do;', '', 'A,ExtOwner,ExtHas,TOwner,ExtErrOf', 'I,C,F,ExtStr,B,ExtSet',
    'ExtReset,LocalProc', '', 'Arr,ExtPtr');
  ExpCase('with A, | do;', '', 'ExtOwner,ExtHas', 'I,C', 'ExtReset');
  // A type's name: a class's compiles, class members or none (`with TCar
  // do`); a record's is E2029 bare, so it only leads through a member the
  // type names (`with TGuid2.Make do`) and is wrong without one.
  ExpCase('with T| do;', '', 'TOwner,TCar', 'THasColor,TRec4,TColor2',
    'ExtReset', '', 'TGuid2');
  ExpCase('with ExtOwner.| do;', '', 'Pet,Next,Car', 'Count,Color', 'Reset');
  ExpCase('with A do ExtTake(C, |);', 'I,ExtCount', '', 'shRound', 'ExtReset');
  // A raised object: an Exception's descendant fits - a variable, a
  // function, the class's name (`EFoo.Create`); another class leads, a
  // scalar is wrong; no procedure.
  ExpCase('raise |;', '', 'ExtErr,ExtErrOf,EFoo,Exception', 'I,C,ExtStr,B',
    'ExtReset,LocalProc', '', 'A,ExtOwner,TAnimal');
  ExpCase('raise Ext|;', '', 'ExtErr,ExtErrOf', 'ExtCount', 'ExtReset', '',
    'ExtOwner');
  // `raise X at |`: an address - a pointer (dcc 37: E2017 for an integer or
  // an object); a value with members leads.
  ExpCase('raise ExtErr at |;', '', 'ExtPtr,ExtP,nil', 'I,ExtCount,C,ExtStr',
    'ExtReset,LocalProc', '', 'ExtOwner,ExtGuid');
  ExpCase('raise ExtErrOf at Ext|;', '', 'ExtPtr,ExtP', 'ExtCount', 'ExtReset',
    '', 'ExtOwner');
  // A procedural left side: a routine of its signature first - a plain
  // type a plain routine, `of object` a method, `reference to` either;
  // one of another signature, or of the other kind, is wrong.
  ExpCase('N := |;', 'ExtReset,LocalProc,N', 'nil', 'ExtClickProc,ExtTake,Str',
    '');
  ExpCase('ExtOnClick := |;', 'ExtOnClick', 'nil', 'ExtClickProc,ExtReset',
    '');
  ExpCase('ExtRef := |;', 'ExtClickProc,ExtRef', 'nil', 'ExtReset,ExtTake',
    '');
  // Go, which only the buffer declares (the last analysis has no TMyFrm),
  // has no signature to compare yet: it leads.
  ExpSrc(EXP_HEAD_A + '  TMyFrm = class(TFrm) procedure Go; end;'#10 +
    'implementation'#10'procedure TMyFrm.Go;'#10'begin'#10 +
    '  OnClick := |;'#10'end;'#10'end.'#10, 'Click,OnClick', 'nil',
    'Other,ExtClickProc,ExtReset', '', 'Go', 'OnClick := | in a method');
  ExpSrc(EXP_HEAD_A + '  TMyFrm = class(TFrm) procedure Go; end;'#10 +
    'implementation'#10'procedure TMyFrm.Go;'#10'begin'#10 +
    '  ExtRef := |;'#10'end;'#10'end.'#10, 'Click,ExtClickProc', '',
    'Other,ExtReset', '', '', 'ExtRef := | in a method');
  // A parameter's default, a typed constant, an initialized variable: a
  // constant expression - no variable, no typed constant, no function, the
  // intrinsics a constant expression may call kept. A procedural one takes
  // a routine; an inline variable's `:=` is no constant.
  ExpSrc(EXP_HEAD_A + 'procedure P(X: TColor2 = |);'#10'implementation'#10 +
    'procedure P(X: TColor2);'#10'begin'#10'end;'#10'end.'#10,
    'clRed,clGreen,CRed', '', 'shRound',
    'ExtColor,ExtColorOf,CGreenT,ExtReset,ExtPick', '', '(X: TColor2 = |)');
  GCounter.Ok('expected type: a default keeps Ord', Has('Ord'));
  ExpSrc(EXP_HEAD_A + 'const CC: TColor2 = |;'#10'implementation'#10'end.'#10,
    'clRed,CRed', '', 'shRound', 'ExtColor,ExtColorOf,CGreenT,ExtReset', '',
    'const CC: TColor2 = |');
  ExpSrc(EXP_HEAD_A + 'const CI: Integer = |;'#10'implementation'#10'end.'#10,
    '', '', '', 'ExtCount,ExtIntOf,ExtReset,ExtOwner', '', 'const CI: Integer = |');
  GCounter.Ok('expected type: a typed constant keeps High and SizeOf',
    Has('High') and Has('SizeOf') and Has('Ord'));
  ExpSrc(EXP_HEAD_A + 'var GV: Integer = |;'#10'implementation'#10'end.'#10,
    '', '', '', 'ExtCount,ExtIntOf,ExtReset', '', 'var GV: Integer = |');
  ExpSrc(EXP_HEAD_A + 'const CP: TNotify = |;'#10'implementation'#10'end.'#10,
    'ExtReset', '', 'ExtClickProc', '', '', 'const CP: TNotify = |');
  ExpCase('var V: Integer := |;', 'I,ExtCount', '', 'C', 'ExtReset');
  // ======== type positions (pastree-lsp COMPLETION.md) =====================
  // `is` / `as` after a class: types alone - a descendant fits, the type
  // itself and an ancestor lead, an unrelated class is wrong (E2010), an
  // interface is wrong after `is` (E2015) and fits after `as`; a
  // class-reference value leads (dcc 37 takes `O is C`, below the types);
  // no other value, no routine, no scalar type. `not` is offered right
  // after `is` (Delphi 13's `is not`).
  TypCase('if A is | then;', '', 'TDog,TBall', 'TCar,EFoo,IShape',
    'I,C,A,D,ExtOwner,ExtErr,ExtReset,ExtCount,TColor2,TLocalEnum,clRed,TGuid2,ExtErrOf',
    'TAnimal,ExtClass,ExtClassOf');
  GCounter.Ok('type position: `not` after `is`', Has('not') and not Has('and'));
  TypCase('if A is not | then;', '', 'TDog', 'TCar,IShape', 'I,ExtReset,not',
    'TAnimal');
  TypCase('if A is T| then;', '', 'TDog,TBall', 'TCar', 'TColor2,TLocalEnum');
  // `as` takes its target's type (pastree-lsp R2, dcc 37): in `D := A as |`
  // the cast must be assignable to D's TDog - TDog fit 0, its descendants
  // fit 1, an ancestor, an unrelated class and an interface wrong (E2010).
  TypCase('D := A as |;', 'TDog', 'TPuppy', 'TCar,TAnimal,TBall,IShape,IRound',
    'I,ExtReset,not');
  TypCase('(A as |).Free;', '', 'TDog', 'TCar', 'I,ExtReset');
  TypCase('if D is | then;', '', '', 'TBall,TCar', '', 'TDog,TAnimal');
  // After an interface any class fits; another interface only after `as`.
  TypCase('if ExtShape is | then;', '', 'TCar,TDog', 'IRound', 'I,ExtReset');
  TypCase('A := ExtShape as |;', 'TAnimal', 'TDog,TBall', 'TCar,IRound',
    'I,ExtReset');
  // An interface target: the interface fit 0, a descendant and a class
  // implementing it fit 1, another class wrong (E2010).
  TypCase('ExtShape := A as |;', 'IShape', 'IRound,TBall', 'TDog,TCar',
    'I,ExtReset');
  // A value parameter's type is the target too.
  TypCase('ExtClickProc(ExtShape as |);', 'TAnimal', 'TDog,TBall', 'TCar',
    'I,ExtReset');
  // In a grouping paren the cast is mostly read through (`(X as T).Y`): no
  // target narrows it.
  TypCase('A := (ExtShape as |', '', 'TCar,TDog,IRound', '', 'I,ExtReset');
  // A left side that is no class or interface ranks nothing, but the
  // position is still a type position.
  TypCase('if I is | then;', '', '', '', 'I,ExtReset,TColor2');
  GCounter.Ok('type position: `I is |` still lists the classes',
    Has('TDog') and Has('IShape'));
  // Alex's IDE test of 0.169.0: `if AObject is | then` in a method listed
  // Self's inherited `ClassType` / `ClassParent` first, then a unit's
  // string constant, then the types - every constant passed the filter.
  // Now a constant only of a class-reference type, and a class-reference
  // value (a method of Self's too) leads, below the types; a function of
  // another type, a plain constant and a string constant are not listed.
  TypSrc(EXP_HEAD_A +
    '  TIsBase = class'#10'    function ClassType: TAnimalClass;'#10 +
    '    function ClassParent: TAnimalClass;'#10 +
    '    function GetName: string;'#10'  end;'#10 +
    '  TIsObj = class(TIsBase)'#10'    procedure Go(AObject: TAnimal);'#10 +
    '  end;'#10'const'#10'  SSorry = ''Sorry'';'#10'  CTen = 10;'#10 +
    '  CText: string = ''x'';'#10'  CDogClass: TAnimalClass = TDog;'#10 +
    'implementation'#10'procedure TIsObj.Go(AObject: TAnimal);'#10 +
    'begin'#10'  if AObject is | then'#10'    Exit;'#10'end;'#10'end.'#10,
    '', 'TDog,TBall', 'TCar',
    'SSorry,CTen,CText,GetName,AObject,Go,ExtReset,TColor2,TLocalEnum',
    'TAnimal,ClassType,ClassParent,CDogClass,ExtClass,ExtClassOf',
    'a method body, `if AObject is | then`');
  TypSrc(EXP_HEAD_A + 'const'#10'  SSorry = ''Sorry'';'#10 +
    'implementation'#10'procedure P(AObject: TAnimal);'#10 +
    'begin'#10'  if AObject is S| then'#10'    Exit;'#10'end;'#10'end.'#10,
    '', '', '', 'SSorry', '', '`is S|` with a string constant SSorry');
  // An exception handler: an Exception's descendant fits, another class is
  // wrong; no value, no non-class type.
  TypSrc(EXP_HEAD_A + 'implementation'#10'procedure P;'#10'begin'#10 +
    '  try'#10'  except'#10'    on E: | do ;'#10'  end;'#10'end;'#10'end.'#10,
    '', 'EFoo,Exception', 'TCar,TAnimal,TableAttribute',
    'ExtErr,ExtReset,TColor2,TLocalEnum,IShape,clRed', '', 'on E: |');
  TypSrc(EXP_HEAD_A + 'implementation'#10'procedure P;'#10'begin'#10 +
    '  try'#10'  except'#10'    on | do ;'#10'  end;'#10'end;'#10'end.'#10,
    '', 'EFoo,Exception', 'TCar', 'ExtErr,ExtReset,TColor2', '', 'on |');
  TypSrc(EXP_HEAD_A + 'implementation'#10'procedure P;'#10'begin'#10 +
    '  try'#10'  except'#10'    on E: EFoo do ;'#10'    on X: E| do ;'#10 +
    '  end;'#10'end;'#10'end.'#10, '', 'EFoo', '', 'ExtErr,ExtErrOf', '',
    'on X: E| after another handler');
  // Keywords by position, each checked against dcc 37 (an IDE test: `arr:
  // array of int|` listed `interface` among the types). KwCheck: the words
  // a position must list and those it must not.
  ProjCase(EXP_HEAD_A + 'var V1: array of int|;' + #10'implementation'#10'end.'#10);
  KwCheck('array of int|', '', 'interface,class,reference,of,object,nil,begin');
  ProjCase(EXP_HEAD_A + 'var V1: array of |;' + #10'implementation'#10'end.'#10);
  KwCheck('array of |', 'array,record,string,procedure,set', 'interface,class,reference,of,object');
  ProjCase(EXP_HEAD_A + 'var V1: |;' + #10'implementation'#10'end.'#10);
  KwCheck('var V1: |', 'array,record,string,procedure,file,packed', 'interface,class,reference,of,object,dispinterface');
  ProjCase(EXP_HEAD_A + '  TMyT = |;' + #10'implementation'#10'end.'#10);
  KwCheck('T = |', 'interface,class,reference,type,record,object', 'of,nil');
  ProjCase(EXP_HEAD_A + '  TMyC = class function F: |; end;' + #10'implementation'#10'end.'#10);
  KwCheck('a result type', 'string', 'array,file,record,interface');
  ProjCase(EXP_HEAD_A + '  TMyC = class procedure P(A: |); end;' + #10'implementation'#10'end.'#10);
  KwCheck('a parameter type', 'array,string,file', 'record,interface,class');
  ProjCase(EXP_HEAD_A + '  TMyC = class procedure P(A: array of |); end;' + #10'implementation'#10'end.'#10);
  KwCheck('an open array element', 'const,string', 'record,array,interface');
  ProjCase(EXP_HEAD_A + 'var V1: ^|'#10'  ;' + #10'implementation'#10'end.'#10);
  KwCheck('a pointer type', 'string', 'record,array,interface');
  ProjCase(EXP_HEAD_A + 'var V1: TBoxA<|>;' + #10'implementation'#10'end.'#10);
  // A type written in place is an argument too (16.3.1, dcc 37): a
  // variable's type words, no class-like one (E2058).
  KwCheck('a generic argument', 'string,array,record', 'interface,class');
  ProjCase(EXP_HEAD_A + 'var V1: set of |;' + #10'implementation'#10'end.'#10);
  KwCheck('set of', '', 'array,record,interface,string');
  ProjCase(EXP_HEAD_A + '  TMyCR = class of |;' + #10'implementation'#10'end.'#10);
  KwCheck('class of', '', 'array,record,interface,class');
  ProjCase(EXP_HEAD_A + EXP_HEAD_B + '  ' + 'I := |;' + #10 + PROJ_TAIL);
  KwCheck('an operand', 'nil,not,if,inherited,function,procedure', 'and,div,in,then,interface,begin');
  ProjCase(EXP_HEAD_A + EXP_HEAD_B + '  ' + 'if I | then;' + #10 + PROJ_TAIL);
  KwCheck('after an operand', 'and,or,div,in,is,not', 'nil,begin,interface');
  ProjCase(EXP_HEAD_A + EXP_HEAD_B + '  ' + '|' + #10 + PROJ_TAIL);
  KwCheck('a statement', 'begin,if,var,const,while,try', 'then,do,to,downto,of,interface,and');
  // A constant expression starts with `nil` or `not` alone: `inherited`,
  // an anonymous method and an if-expression are E2026 there (dcc 37) - a
  // `case` label, a default, a typed and an untyped constant, an array
  // bound, after an operator inside one too.
  ProjCase(EXP_HEAD_A + EXP_HEAD_B + '  case LE of |: ; end;' + #10 + PROJ_TAIL);
  KwCheck('a case label', 'nil,not', 'inherited,function,procedure,if,and');
  ProjCase(EXP_HEAD_A + '  TMyC = class procedure P(A: Integer = |); end;' + #10'implementation'#10'end.'#10);
  KwCheck('a default', 'nil,not', 'inherited,function,procedure,if,and');
  ProjCase(EXP_HEAD_A + 'const CX: Integer = |;' + #10'implementation'#10'end.'#10);
  KwCheck('a typed constant', 'nil,not', 'inherited,function,procedure,if,and');
  ProjCase(EXP_HEAD_A + 'const CX = |;' + #10'implementation'#10'end.'#10);
  KwCheck('an untyped constant', 'nil,not', 'inherited,function,procedure,if,and');
  ProjCase(EXP_HEAD_A + 'const CX = 1 + |;' + #10'implementation'#10'end.'#10);
  KwCheck('after an operator in a constant', 'nil,not', 'inherited,function,procedure,if,and');
  ProjCase(EXP_HEAD_A + '  TMyB = array[0..|] of Integer;' + #10'implementation'#10'end.'#10);
  KwCheck('an array bound', 'nil,not', 'inherited,function,procedure,if,and');
  // An inline constant is initialized at run time: an operand as anywhere.
  ProjCase(EXP_HEAD_A + EXP_HEAD_B + '  const LC = |;' + #10 + PROJ_TAIL);
  KwCheck('an inline constant', 'nil,not,inherited,if', 'and');
  // A `var` argument is a variable: no keyword starts one.
  ProjCase(EXP_HEAD_A + EXP_HEAD_B + '  Inc(|);' + #10 + PROJ_TAIL);
  KwCheck('a var argument', '', 'nil,not,inherited,function,procedure,if,and');
  // A directive word is no operand: the operand starts after it, so no
  // binary operator - `raise X at |`, a property's `default |` / `index |`.
  ProjCase(EXP_HEAD_A + EXP_HEAD_B + '  raise EFoo.Create at |' + #10 + PROJ_TAIL);
  KwCheck('raise at', 'nil', 'and,or,xor,div,mod,shl,shr,is,as,in');
  ProjCase(EXP_HEAD_A + '  TMyC = class FN: Integer; property P: Integer read FN default |; end;' + #10'implementation'#10'end.'#10);
  KwCheck('property default', 'nil,not', 'and,or,xor,div,mod,shl,shr,is,as,in,inherited,if');
  ProjCase(EXP_HEAD_A + '  TMyC = class function G(I: Integer): Integer; property P: Integer index | read G; end;' + #10'implementation'#10'end.'#10);
  KwCheck('property index', 'nil,not', 'and,or,xor,div,mod,shl,shr,is,as,in,inherited,if');
  ExpSrc(EXP_HEAD_A + '  TMyC = class FN: Integer; property P: Integer read FN default 1 + |; end;'#10 +
    'implementation'#10'end.'#10, '', '', '',
    'ExtColor,ExtCount,ExtReset,ExtColorOf,CGreenT', '',
    'after an operator in a property default');
  // An accessor names a member, whatever the type declaration around it.
  ProjCase(EXP_HEAD_A + '  TMyC = class FOrig: Integer; property P: Integer read FOri|; end;' + #10'implementation'#10'end.'#10);
  GCounter.Ok('keywords: an accessor keeps its field', GHit and Has('FOrig'));
  ProjCase(EXP_HEAD_A + '  TMyC = class'#10'    FOrig: Integer;'#10'    property P: Integer read FOri|'#10'    procedure M;'#10'  end;' + #10'implementation'#10'end.'#10);
  GCounter.Ok('keywords: an accessor keeps its field, the line half typed', GHit and Has('FOrig'));
  // ... but an identifier of that spelling is an operand.
  ProjCase(EXP_HEAD_A + EXP_HEAD_B + '  I := at |;' + #10 + PROJ_TAIL);
  KwCheck('after an identifier `at`', 'and,or', 'nil,inherited');

  // A constant's value - untyped too, after an operator too - lists
  // constants alone: no variable, function, procedure or typed constant
  // (E2026), only the intrinsics a constant expression may call.
  ExpSrc(EXP_HEAD_A + 'const CX = |;'#10'implementation'#10'end.'#10, '', '',
    '', 'ExtColor,ExtCount,ExtReset,ExtColorOf,CGreenT', '',
    'an untyped constant');
  GCounter.Ok('expected type: an untyped constant lists the constants',
    Has('CRed') and Has('clRed') and Has('Ord'));
  ExpSrc(EXP_HEAD_A + 'const CX = Ord(CRed) + |;'#10'implementation'#10'end.'#10,
    '', '', '', 'ExtColor,ExtCount,ExtReset,ExtColorOf,CGreenT', '',
    'after an operator in an untyped constant');
  ExpSrc(EXP_HEAD_A + 'const CX: Integer = 1 + |;'#10'implementation'#10'end.'#10,
    '', '', '', 'ExtColor,ExtCount,ExtReset,ExtColorOf,CGreenT', '',
    'after an operator in a typed constant');
  ExpSrc(EXP_HEAD_A + 'var GX: Integer = 2 * |;'#10'implementation'#10'end.'#10,
    '', '', '', 'ExtColor,ExtCount,ExtReset,ExtColorOf,CGreenT', '',
    'after an operator in an initialized global');
  ExpSrc(EXP_HEAD_A + '  TMyC = class procedure P(A: Integer = 1 + |); end;'#10 +
    'implementation'#10'end.'#10, '', '', '',
    'ExtColor,ExtCount,ExtReset,ExtColorOf,CGreenT', '',
    'after an operator in a default');
  // A procedural constant's value is a routine; an inline constant's and
  // an `absolute` target are run-time values.
  ExpSrc(EXP_HEAD_A + 'const CP: TNotify = |;'#10'implementation'#10'end.'#10,
    '', '', '', '', '', 'a procedural constant');
  GCounter.Ok('expected type: a procedural constant lists the procedures',
    Has('ExtReset'));
  ExpCase('const LC = ExtCount + |;', '', '', '', 'ExtReset,LocalProc');
  GCounter.Ok('expected type: an inline constant lists the variables',
    Has('ExtCount') and Has('ExtColorOf'));
  // An untyped inline variable (`var X := |`) takes a value: no procedure
  // (dcc 37 compiles `var X := Proc` into an uncallable 'Procedure').
  ExpCase('var LV := |;', '', '', '', 'ExtReset,LocalProc');
  GCounter.Ok('expected type: an untyped inline variable lists the ' +
    'functions and variables', Has('ExtCount') and Has('ExtColorOf'));
  ExpCase('for var LI := |', '', '', '', 'ExtReset,LocalProc');
  // A type declaration's right side: the type constructors lead the types
  // of their fit.
  ProjCase(EXP_HEAD_A + '  TMyT = |;' + #10'implementation'#10'end.'#10);
  GCounter.Ok('type position: `T = |` ranks the type keywords first',
    GHit and Has('class') and Has('TAnimal') and
    ((Ord(ItemNamed('class').Match) < Ord(ItemNamed('TAnimal').Match)) or
     (ItemNamed('class').Match = ItemNamed('TAnimal').Match) and
     (ItemNamed('class').Conv < ItemNamed('TAnimal').Conv)),
    procedure
    begin
      Writeln('    class=', Ord(ItemNamed('class').Match), '.',
        ItemNamed('class').Conv, ' TAnimal=',
        Ord(ItemNamed('TAnimal').Match), '.', ItemNamed('TAnimal').Conv);
    end);
  ProjCase(EXP_HEAD_A + '  TMyT = type |;' + #10'implementation'#10'end.'#10);
  GCounter.Ok('type position: `T = type |` grades no type by a keyword',
    GHit and Has('TAnimal') and (ItemNamed('TAnimal').Conv = 0));

  // A type constructor's tail lists types alone - no constant, variable or
  // routine - as a declaration's `Name: |` does (an IDE test: `arr: array
  // of acc|` listed the ACCESS_ constants among the types).
  TypDecl('var V1: array of |;', '', '', '',
    'clRed,ExtReset,ExtCount,CRed');
  TypDecl('var V1: array of TC|;', '', '', '',
    'clRed,ExtReset,ExtCount,CRed');
  TypDecl('var V1: array[0..1] of |;', '', '', '',
    'clRed,ExtReset,ExtCount,CRed');
  TypDecl('var V1: file of |;', '', '', '',
    'clRed,ExtReset,ExtCount,CRed');
  TypDecl('  TMyArr = array of |;', '', '', '',
    'clRed,ExtReset,ExtCount,CRed');
  TypDecl('  TMyR = record F: array of |; end;', '', '', '',
    'clRed,ExtReset,ExtCount,CRed');
  TypDecl('  TMyC = class procedure P(const A: array of |); end;', '', '', '',
    'clRed,ExtReset,ExtCount,CRed');
  TypDecl('  TMyC = class function F: TBoxA<|>; end;', '', '', '',
    'clRed,ExtReset,ExtCount,CRed');
  TypDecl('  TMyC = class F: TBoxA<|>; end;', '', '', '',
    'clRed,ExtReset,ExtCount,CRed');
  // A pointer type's `^`, the caret before a `;` (CaretSource splits the caret
  // character literal `^;`), at the line's end or after a blank.
  TypDecl('var V1: ^TC|;', '', '', '',
    'clRed,ExtReset,ExtCount,CRed');
  TypDecl('var V1: ^ |;', '', '', '',
    'clRed,ExtReset,ExtCount,CRed');
  TypDecl('var V1: ^|;', '', '', '',
    'clRed,ExtReset,ExtCount,CRed');
  TypDecl('var V1: ^|'#10'  ;', '', '', '',
    'clRed,ExtReset,ExtCount,CRed');
  TypDecl('  TMyP = ^|'#10'  ;', '', '', '',
    'clRed,ExtReset,ExtCount,CRed');
  // `class of |` takes a class (E2021): classes fit, nothing else listed.
  TypDecl('  TMyCR = class of |;', '', 'TAnimal,TDog,TCar', '',
    'TColor2,IShape,Integer,'+'clRed,ExtReset,ExtCount,CRed');
  // `set of |` an ordinal: of at most 256 values in 0..255 fits, a wider
  // one is wrong (E2028); no class, no record.
  TypDecl('var V1: set of |;', '', 'TColor2,TShape2,TLocalEnum', 'Integer',
    'TAnimal,IShape,TGuid2,'+'clRed,ExtReset,ExtCount,CRed');
  TypDecl('  TMyS = set of |;', '', 'TColor2', 'Integer', 'TAnimal,clRed');
  // A generic argument: what the parameter's constraint admits fits, what
  // it rejects is wrong; no value. An empty `<>` is one token.
  TypDecl('var V1: TBoxC<|>;', '', 'TAnimal,TDog,TCar,TPen', 'TColor2,IShape,TGuid2,Integer',
    'clRed,ExtReset,ExtCount,CRed');
  TypDecl('var V1: TBoxC<|;', '', 'TAnimal', 'TColor2', 'clRed');
  TypDecl('var V1: TBoxR<|>;', '', 'TColor2,TGuid2,Integer,TLocalEnum',
    'TAnimal,IShape', 'clRed');
  TypDecl('var V1: TBoxK<|>;', '', 'TAnimal,TPen', 'TGuid2,TColor2', 'clRed');
  TypDecl('var V1: TBoxA<|>;', '', 'TAnimal,TDog,TBall', 'TCar,TColor2,IShape',
    'clRed');
  TypDecl('var V1: TBoxI<|>;', '', 'TBall,IShape,IRound', 'TColor2', 'clRed',
    'TCar');
  TypDecl('var V1: TPair2<string, |>;', '', 'TAnimal', 'TColor2', 'clRed');
  TypDecl('var V1: TPair2<|, TDog>;', '', '', '', 'clRed,ExtReset');
  GCounter.Ok('type position: an unconstrained parameter lists every type',
    Has('TColor2') and Has('TAnimal'));
  // A generic the edited unit declares itself.
  TypDecl('  TOwnC<T: class> = class end;'#10'var V1: TOwnC<|>;', '', 'TAnimal',
    'TColor2', 'clRed');
  TypDecl('var V1: TFree<|>;', '', '', '', 'clRed,ExtReset,ExtCount');
  GCounter.Ok('type position: TFree<|> lists every type',
    Has('TColor2') and Has('TAnimal') and Has('IShape'));
  TypCase('var V := TBoxA<|>.Create;', '', 'TDog', 'TCar', 'I,ExtReset');
  TypCase('A := TPick.Get<|>;', '', 'TDog', 'TCar,TColor2', 'I,ExtReset');
  TypCase('A := TPick.Get<|', '', 'TDog', 'TCar', 'I,ExtReset');
  // A comparison stays one: `I < |` is no generic argument.
  ExpCase('if I < | then;', 'I,ExtCount', '', '', 'ExtReset');
  // A generic constraint: the keywords first, then classes and interfaces;
  // no other type, no value.
  TypDecl('  TMyBox<T: |> = class end;', 'class,record,constructor,unmanaged',
    'TAnimal,IShape,TDog', '', 'TColor2,Integer,clRed,ExtCount,TGuid2');
  // A generic argument in a declaration's type takes a type written in
  // place (16.3.1, dcc 37): `array`, `set`, `record`... are offered there;
  // in an expression and an inline var's type, a type name alone.
  ProjCase(EXP_HEAD_A + 'var V1: TFree<|>;'#10'implementation'#10'end.'#10);
  KwCheck('generic argument in a declaration: types in place',
    'array,set,record,string,procedure', 'class,interface');
  ProjCase(EXP_HEAD_A + EXP_HEAD_B + '  var V := TBoxA<|>.Create;'#10 +
    PROJ_TAIL);
  KwCheck('generic argument in an expression: a type name', 'string',
    'array,set,record');
  // The IDE report (2026-11-27): an alias of an instance over a type written
  // in place lists the instance's field after `.`.
  ProjCase(EXP_HEAD_A + '  TMyRec<T: unmanaged> = record F: T; end;'#10 +
    '  TMyRecArray = TMyRec<array[1..2] of Char>;'#10 +
    'var RA: TMyRecArray;'#10 + EXP_HEAD_B + '  RA.|'#10 + PROJ_TAIL);
  GCounter.Ok('member: RA. over TMyRec<array[1..2] of Char> lists F',
    Has('F'));
  TypDecl('  TMyBox<T: class, |> = class end;', 'constructor', 'IShape', '',
    'TColor2');
  TypDecl('  TMyBox<A; B: I|> = class end;', '', 'IShape,IRound', '',
    'Integer');
  TypDecl('  TMyU = class procedure F<T: |>; end;', 'class,record',
    'TAnimal', '', 'TColor2,string');
  // `<A, |>` names a new parameter: no constraint there.
  ProjCase(EXP_HEAD_A + '  TMyBox<A, |> = class end;'#10'implementation'#10 +
    'end.'#10);
  GCounter.Ok('type position: <A, |> is no constraint',
    not Has('constructor'));
  // An attribute: TCustomAttribute's descendants fit, another class is
  // wrong; no value, no other type. Its arguments and a set constructor
  // keep their own contexts.
  TypDecl('  [|]'#10'  TMyA = class end;', '', 'TableAttribute', 'TAnimal,EFoo',
    'TColor2,clRed,ExtCount,ExtReset,IShape,TLocalEnum');
  TypDecl('  [Table|]'#10'  TMyA = class end;', '', 'TableAttribute', '',
    'TColor2');
  TypDecl('  [TableAttribute, |]'#10'  TMyA = class end;', '', 'TableAttribute',
    'TAnimal', 'clRed');
  TypDecl('  TMyA = class'#10'    [|]'#10'    F: Integer;'#10'  end;', '',
    'TableAttribute', 'TAnimal', 'clRed,ExtCount');
  TypDecl('  TMyA = class'#10'    procedure M([|] X: Integer);'#10'  end;', '',
    'TableAttribute', 'TAnimal', 'clRed');
  ProjCase(EXP_HEAD_A + '  [TableAttribute(|)]'#10'  TMyA = class end;'#10 +
    'implementation'#10'end.'#10);
  // ... a constant expression (dcc 37: a variable there is E2026).
  GCounter.Ok('type position: an attribute''s argument is a constant expression',
    (GCtx = ccExpression) and Has('CRed') and not Has('ExtCount'));
  // ======== declaration contexts (pastree-lsp COMPLETION.md) ==============
  // `implements |`: interfaces alone; those the class's own heritage list
  // names and the property's own type first (fit 0), any other interface
  // fit 1 (dcc: E2265 until the heritage list names it); no class (E2205),
  // no other type, no value.
  TypDecl('  TMyI = class(TAnimal, IShape)'#10'    FS: IRound;'#10 +
    '    property S: IRound read FS implements |;'#10'  end;', 'IShape,IRound',
    'IPaint', '', 'TAnimal,TDog,TBall,TColor2,TGuid2,Integer,clRed,CMax,' +
    'ExtCount,ExtReset,ExtShape,FS');
  TypDecl('  TMyI = class(TAnimal, IShape)'#10'    FS: IRound;'#10 +
    '    property S: IRound read FS implements IShape, |;'#10'  end;',
    'IShape,IRound', 'IPaint', '', 'TAnimal,clRed,ExtCount');
  TypDecl('  TMyI = class(TAnimal, IShape)'#10'    FS: IRound;'#10 +
    '    property S: IRound read FS implements I|;'#10'  end;', 'IShape',
    'IPaint', '', 'Integer,TAnimal');
  // A class-typed property: its type is no interface - the heritage list's
  // lead.
  TypDecl('  TMyI = class(TAnimal, IPaint)'#10'    FB: TBall;'#10 +
    '    property B: TBall read FB implements |;'#10'  end;', 'IPaint',
    'IShape,IRound', '', 'TBall,TAnimal,ExtReset');
  // `read |` / `write |` keep their own context.
  ProjCase(EXP_HEAD_A + '  TMyI = class(TAnimal, IShape)'#10'    FS: IRound;'#10 +
    '    property S: IRound read |;'#10'  end;'#10'implementation'#10'end.'#10);
  GCounter.Ok('declaration: `read |` is no implements', Has('FS') and
    not Has('IPaint'));
  // `class helper for |`: classes alone; `record helper for |`: a record
  // or a simple type - an ordinal, a float, a string, a set, a pointer, a
  // dynamic array, a Variant (dcc: E2474 for a static array, a procedural
  // type, an interface, a class or a class reference). No value, no
  // routine, no keyword.
  TypDecl('  TMyH = class helper for |'#10'  end;',
    '', 'TAnimal,TDog,TCar,EFoo,TBall', '',
    'IShape,TColor2,TGuid2,Integer,string,TAnimalClass,TClick,clRed,CMax,' +
    'ExtCount,ExtReset,ExtErrOf,class,record');
  TypDecl('  TMyH = class helper for TD|'#10'  end;', '', 'TDog', '',
    'TColor2');
  TypDecl('  TMyH = record helper for |'#10'  end;', '',
    'TGuid2,TColor2,TLocalEnum,Integer,Double,string,TSub,TColorSet,TIntArr,' +
    'Pointer,Boolean', '',
    'TAnimal,TDog,IShape,TAnimalClass,TColorIdx,TGrid,TClick,TNotify,clRed,' +
    'CMax,ExtCount,ExtReset,ExtColorOf,class,array');
  TypDecl('  TMyH = record helper for TC|'#10'  end;', '', 'TColor2,TColorSet',
    '', 'TCar,TClick');
  // A type declaration's right side: types and the words that introduce a
  // type (fit 1), a constant or an enumeration value that can start a
  // subrange (`= Low..High`) after them (fit 2), a constant of no ordinal
  // type wrong (fit 3); no variable, typed constant or routine (E2026).
  TypDecl('  TMyT = |;', '', 'TAnimal,TColor2,Integer,IShape,TGuid2,class,' +
    'record,array,set,type,interface,procedure,reference,packed', 'CName',
    'CGreenT,ExtCount,ExtReset,ExtColorOf,ExtShape', 'clRed,CRed,CMax,leOne');
  TypDecl('  TMyT = T|;', '', 'TAnimal,TColor2', '', 'ExtColorOf');
  // `= type |` names a type: no constant, no keyword (`type 1..5` and
  // `type array of` are E2029).
  TypDecl('  TMyT = type |;', '', 'TAnimal,TColor2,Integer', '',
    'clRed,CRed,CMax,CGreenT,ExtCount,ExtReset,class,record,array,type');
  // After a subrange's `..` a constant of the low bound's type: the
  // case-label rules.
  ExpSrc(EXP_HEAD_A + '  TMyT = clRed..|;'#10'implementation'#10'end.'#10,
    'clGreen,CRed', '', 'leOne,shRound', 'ExtColor,ExtColorOf,CGreenT,' +
    'ExtReset,ExtCount', '', 'TMyT = clRed..|');
  ExpSrc(EXP_HEAD_A + '  TMyT = 0..|;'#10'implementation'#10'end.'#10,
    'CMax', '', 'clRed,CName', 'ExtCount,ExtReset,ExtIntOf,CGreenT', '',
    'TMyT = 0..|');
  ExpSrc(EXP_HEAD_A + '  TMyT = leOne..|;'#10'implementation'#10'end.'#10,
    'leTwo', '', 'clRed', 'ExtColor,ExtReset', '', 'TMyT = leOne..| (own)');
  ExpSrc(EXP_HEAD_A + 'var V1: clRed..|;'#10'implementation'#10'end.'#10,
    'clGreen,CRed', '', 'leOne', 'ExtColor,CGreenT,ExtReset', '',
    'var V1: clRed..|');
  TypDecl('  TMyH = class helper(TObject) for |'#10'  end;', '', 'TAnimal', '',
    'TColor2,IShape,clRed');
  // A static array's bounds: a constant expression of an ordinal type -
  // an ordinal type fits exactly where a whole range may stand (0.174.0:
  // fit 0 - the commonest bound), an ordinal constant fits, a type or a
  // constant of another scalar kind is wrong; the intrinsics a constant expression may
  // call stay; no variable, typed constant, function or procedure.
  ExpSrc(EXP_HEAD_A + 'var V1: array[|] of Integer;'#10'implementation'#10 +
    'end.'#10, 'TColor2,TSub,Integer,Boolean,TLocalEnum', 'clRed,CRed,CMax',
    'Double,CName', 'ExtCount,ExtColor,CGreenT,ExtReset,ExtColorOf,ExtIntOf',
    '', 'var V1: array[|] of Integer');
  GCounter.Ok('declaration: an array bound offers High', Has('High') and
    Has('SizeOf'));
  ExpSrc(EXP_HEAD_A + 'var V1: array[TColor2, |] of Integer;'#10 +
    'implementation'#10'end.'#10, 'TShape2', 'CMax', 'CName',
    'ExtCount,CGreenT,ExtReset', '', 'array[TColor2, |]');
  ExpSrc(EXP_HEAD_A + 'var V1: array[0..|] of Integer;'#10'implementation'#10 +
    'end.'#10, 'CMax', '', 'clRed,CName', 'ExtCount,CGreenT,ExtReset,ExtIntOf',
    '', 'array[0..|]');
  ExpSrc(EXP_HEAD_A + '  TArrT = array[clRed..|] of Integer;'#10 +
    'implementation'#10'end.'#10, 'clGreen,CRed', '', 'leOne',
    'ExtColor,CGreenT,ExtReset', '', 'array[clRed..|]');
  ExpSrc(EXP_HEAD_A + '  TArrT = packed array[|] of Integer;'#10 +
    'implementation'#10'end.'#10, 'TColor2', 'CMax', 'CName',
    'ExtCount,ExtReset', '', 'packed array[|]');
  ExpSrc(EXP_HEAD_A + '  TMyA = class'#10'    F: array[TColor2, |] of Byte;'#10 +
    '  end;'#10'implementation'#10'end.'#10, 'TShape2', 'CMax', '',
    'ExtCount,CGreenT,ExtReset', '', 'a field''s array[TColor2, |]');
  ExpSrc(EXP_HEAD_A + EXP_HEAD_B + '  var L: array[|] of Integer;'#10 +
    PROJ_TAIL, 'TColor2', 'CMax', '', 'I,C,ExtCount,ExtReset,LocalProc', '',
    'an inline var''s array[|]');
  // A value's index and a set constructor keep their contexts.
  ExpCase('I := ExtByColor[|];', 'clRed,C,ExtColor', '', 'shSquare,I',
    'ExtReset');
  ExpCase('I := Arr[|];', 'I,ExtCount', '', '', 'ExtReset');
  ExpCase('ExtSet := [|];', 'clRed,C,ExtColor', '', 'shSquare,I', 'ExtReset');
  // `in` as the set operator is no for-in: a set ranks, no procedure
  // (dcc E2015).
  ProjCase(EXP_HEAD_A + EXP_HEAD_B + '  if C in | then;'#10 + PROJ_TAIL);
  GCounter.Ok('expected type: the set operator `in` is no for-in',
    Has('ExtSet') and not Has('ExtReset'));
  // ======== property accessors (pastree-lsp COMPLETION.md) ================
  // `read |`: a field of the property's type and a getter returning it fit
  // 0 (a non-static class function too); the same shapes of another type,
  // a class var, a static class method fit 3 (E2010 / E2008 / E2356); a
  // record field leads (`read FRecB.Tag`). No procedure, no property, no
  // private member of another unit, nothing outside the class.
  AccCase(ccPropRead, '    property P: Integer read |;',
    'FBase,FOwn,GetBase,GetOwn,GetClassVal', '',
    'FBaseB,FOwnS,FFlag,FL,GetBaseB,GetL,FCount,GetCount,GetAt,IsStored',
    'SetBase,SetOwn,SetAt,FPriv,BaseProp,Create,Run,Plain,ExtCount,' +
    'ExtReset,TColor2,nil', 'FRecB');
  AccCase(ccPropRead, '    property P: Integer read GetB|;', 'GetBase', '',
    'GetBaseB', 'SetBase');
  // `write |`: a setter taking the value by value or const; `var` is E2282,
  // a procedure of another shape fit 3.
  AccCase(ccPropWrite, '    property P: Integer read FOwn write |;',
    'FBase,FOwn,SetBase,SetOwn', '', 'FBaseB,SetVarB,SetAt,FCount,Run,Plain',
    'GetBase,GetOwn,FPriv,BaseProp', 'FRecB');
  // An array property: methods taking its indices, the same types and
  // modes (`const I` for `I` is E2008); a field is wrong.
  AccCase(ccPropRead, '    property Items[I: Integer]: Integer read |;',
    'GetAt', '', 'GetAtC,GetBase,FBase,FOwn,IsStoredAt', 'SetAt,SetBase');
  AccCase(ccPropRead, '    property Items[const I: Integer]: Integer read |;',
    'GetAtC', '', 'GetAt', '');
  AccCase(ccPropWrite,
    '    property Items[I: Integer]: Integer read GetAt write |;', 'SetAt', '',
    'SetBase,SetOwn,FBase', 'GetAt');
  // `index N`: the methods take an Integer after the indices (value or
  // const); a field still compiles.
  AccCase(ccPropRead, '    property P: Integer index 3 read |;',
    'GetAt,GetAtC,FBase', '', 'GetBase,GetOwn', 'SetAt');
  AccCase(ccPropWrite, '    property P: Integer index 3 read GetAt write |;',
    'SetAt', '', 'SetBase', '');
  // `stored |`: a Boolean field or a parameterless Boolean function (with
  // `index N` the Integer), `True` / `False`.
  AccCase(ccPropStored, '    property P: Integer read FBase stored |;',
    'True,False,FFlag,IsStored', '', 'FBase,GetBase,IsStoredAt',
    'SetBase,ExtCount,FPriv,ExtReset', 'FRecB');
  AccCase(ccPropStored,
    '    property P: Integer index 2 read GetAt stored |;', 'IsStoredAt,FFlag',
    '', 'IsStored', '');
  // A class property: a class var or a static class method (E2355).
  AccCase(ccPropRead, '    class property CP: Integer read |;',
    'FCount,GetCount', '', 'FBase,GetBase,GetClassVal,FOwn', '');
  // A type the edited unit declares.
  // A redeclaration without a type (`property BaseProp read |`) keeps the
  // inherited property's type: TAccBase.BaseProp's Integer.
  AccCase(ccPropRead, '    property BaseProp read |;', 'FBase,FOwn,GetBase,GetOwn',
    '', 'FBaseB,GetBaseB,FOwnS,FL,GetL', 'SetBase');
  AccCase(ccPropWrite, '    property BaseProp write |;', 'FBase,SetBase,SetOwn',
    '', 'FBaseB,SetVarB,FOwnS', 'GetBase');
  AccCase(ccPropRead, '    property PL: TLocalEnum read |;', 'FL,GetL', '',
    'FOwn,GetOwn', '');
  // `default |` and `index |`: constant expressions of the property's
  // type, of Integer.
  CtxSrc(ccExpression, 'accessor: default |', EXP_HEAD_A + ACC_HEAD +
    '    property PC: TColor2 read FC default |;'#10 + ACC_TAIL,
    'clRed,CRed', '', 'shRound', 'ExtColor,ExtColorOf,CGreenT,ExtReset');
  CtxSrc(ccExpression, 'accessor: index |', EXP_HEAD_A + ACC_HEAD +
    '    property P: Integer index | read GetAt;'#10 + ACC_TAIL, 'CMax', '',
    '', 'ExtCount,ExtReset,ExtIntOf');
  // ======== `inherited` ====================================================
  // The ancestors' methods and properties (dcc 37: `X := inherited Prop`
  // compiles, `inherited FField` is E2096); the enclosing method's own
  // name first - what a bare `inherited` calls.
  CtxSrc(ccInherited, 'inherited | in an override', EXP_HEAD_A +
    '  TInh = class(TAccBase)'#10'    constructor Create;'#10 +
    '    procedure Run; override;'#10'    procedure Own;'#10'  end;'#10 +
    'implementation'#10'procedure TInh.Run;'#10'begin'#10'  inherited |'#10 +
    'end;'#10'end.'#10, 'Run', 'Plain,Create,GetBase,SetBase,BaseProp,GetCount',
    '', 'FBase,FFlag,FCount,FPriv,Own,ExtCount,ExtReset,TColor2,TAccBase');
  CtxSrc(ccInherited, 'inherited | in a constructor', EXP_HEAD_A +
    '  TInh = class(TAccBase)'#10'    constructor Create;'#10'  end;'#10 +
    'implementation'#10'constructor TInh.Create;'#10'begin'#10 +
    '  inherited |'#10'end;'#10'end.'#10, 'Create', 'Run,Plain', '', 'FBase');
  CtxSrc(ccInherited, 'inherited Cr| in a constructor', EXP_HEAD_A +
    '  TInh = class(TAccBase)'#10'    constructor Create;'#10'  end;'#10 +
    'implementation'#10'constructor TInh.Create;'#10'begin'#10 +
    '  inherited Cr|'#10'end;'#10'end.'#10, 'Create', 'Run', '', 'FBase');
  // A new method has no namesake: nothing is fit 0.
  CtxSrc(ccInherited, 'inherited | in a new method', EXP_HEAD_A +
    '  TInh = class(TAccBase)'#10'    procedure Own;'#10'  end;'#10 +
    'implementation'#10'procedure TInh.Own;'#10'begin'#10'  inherited |'#10 +
    'end;'#10'end.'#10, '', 'Run,Plain', '', 'Own,FBase');
  // Outside a method nothing is an ancestor's.
  ProjCase(EXP_HEAD_A + 'implementation'#10'procedure Free1;'#10'begin'#10 +
    '  inherited |'#10'end;'#10'end.'#10);
  GCounter.Ok('inherited | outside a method lists nothing',
    Length(GItems) = 0);
  // In a class method an ancestor's instance method or property is wrong
  // (dcc 37: E2076, E2233); a class method, a static one and a constructor
  // stay.
  CtxSrc(ccInherited, 'inherited | in a class method', EXP_HEAD_A +
    '  TInh = class(TAccBase)'#10'    class function GetClassVal: Integer;'#10 +
    '  end;'#10 +
    'implementation'#10'class function TInh.GetClassVal: Integer;'#10 +
    'begin'#10'  inherited |'#10'end;'#10'end.'#10, 'GetClassVal',
    'GetCount,Create', 'Run,Plain,GetBase,SetBase,BaseProp', 'FBase,FCount');
  // `inherited |`: the ancestor's own namesake leads in an instance method
  // still (a class method of the ancestor stays fit 1 there).
  CtxSrc(ccInherited, 'inherited | in an instance method keeps class methods',
    EXP_HEAD_A +
    '  TInh = class(TAccBase)'#10'    procedure Run; override;'#10'  end;'#10 +
    'implementation'#10'procedure TInh.Run;'#10'begin'#10'  inherited |'#10 +
    'end;'#10'end.'#10, 'Run', 'GetCount,GetClassVal,Plain', '', '');
  // `inherited SetBase(|` keeps the call-argument context.
  CtxSrc(ccExpression, 'inherited SetBase(| is a call argument', EXP_HEAD_A +
    '  TInh = class(TAccBase)'#10'    procedure Run; override;'#10'  end;'#10 +
    'implementation'#10'procedure TInh.Run;'#10'begin'#10 +
    '  inherited SetBase(|'#10'end;'#10'end.'#10, 'FBase,ExtCount', '', '',
    'ExtReset');
  // The conversion grade inside fit 1 (0.174.0), halved: for a Double
  // target a Single (0) before an Integer (2) before a Byte (4), a Variant
  // last of all; for an Int64 an Integer (0) before a Word before a Byte; an
  // operand of `+` alike.
  ConvOrder('F := |;', 'F', 'Sg,I,By,V');
  FitCase('F := | (a Single)', ConvSrc('F := |;'), 'Sg', cmCompatible, 0);
  FitCase('I6 := | (an Integer)', ConvSrc('I6 := |;'), 'I', cmCompatible, 0);
  ConvOrder('I6 := |;', 'I6', 'I,Wd,By');
  // A class is not graded by its hops (measured: `Sender = actSave`).
  FitCase('A := | (a descendant)', ConvSrc('A := |;'), 'D', cmCompatible, 0);
  FitCase('A := | (a deeper one)', ConvSrc('A := |;'), 'Pup', cmCompatible, 0);
  ConvOrder('F := F + |;', 'F', 'Sg,I,By');
  // `is` / `as` grades no descendant: the class tested for is mostly a deep
  // one (`Sender is TStringGrid` from a TObject), so nearer-first would bury
  // it - measured on a large project.
  FitCase('if A is | then', ConvSrc('if A is | then'), 'TDog', cmCompatible, 0);
  FitCase('if A is | then', ConvSrc('if A is | then'), 'TPuppy', cmCompatible,
    0);
  // `case S[I] of`: a string leads to the Char its `[` reads (it was fit 3).
  FitCase('case | of (a string)', ConvSrc('case | of', '  Str: string;'#10),
    'Str', cmLeads, 1);
  FitCase('case | of (an array leads first)', ConvSrc('case | of'), 'Arr',
    cmLeads, 0);
  // A true constant takes the type it meets in its own category: no grade
  // for an integer target; for a float it is still an integer (2).
  FitCase('I6 := | (a true constant)', ConvSrc('I6 := |;'), 'CMax',
    cmCompatible, 0);
  FitCase('F := | (a true integer constant)', ConvSrc('F := |;'), 'CMax',
    cmCompatible, 2);
  // High / Low / Pred / Succ return their argument's ordinal: fit 1 where an
  // integer is read, not "leads" below every typed integer.
  FitCase('for I := 0 to |', ConvSrc('for I := 0 to | do'), 'High',
    cmCompatible);
  FitCase('I := |', ConvSrc('I := |;'), 'Low', cmCompatible);
  // `array[|]`: an ordinal type is fit 0, an ordinal constant fit 1.
  FitCase('array[| (a type)', ConvSrc('var Q: array[|] of Integer;'),
    'TLocalEnum', cmExact);
  FitCase('array[| (a constant)', ConvSrc('var Q: array[|] of Integer;'),
    'leTwo', cmCompatible);
  // A Boolean's literals lead its fit outside a condition; inside one they
  // do not.
  FitCase('B := | (True)', ConvSrc('B := |;'), 'True', cmExact, 0);
  FitCase('B := | (a variable)', ConvSrc('B := |;'), 'B', cmExact, 1);
  FitCase('if | (a variable)', ConvSrc('if | then'), 'B', cmExact, 0);
  // A comparison's constant leads its fit: `C = clRed` before `C = C`.
  FitCase('if C = | (a value)', ConvSrc('if C = | then'), 'clRed', cmExact, 0);
  FitCase('if C = | (a unit''s variable)', ConvSrc('if C = | then'),
    'ExtColor', cmExact, 1);
  FitCase('if C = | (a local)', ConvSrc('if C = | then'), 'C', cmExact, 0);
  // `inherited |` in a constructor: an ancestor's constructor is fit 0.
  FitCase('inherited | in a constructor', EXP_HEAD_A +
    '  TInh = class(TAccBase)'#10'    constructor CreateNew;'#10'  end;'#10 +
    'implementation'#10'constructor TInh.CreateNew;'#10'begin'#10 +
    '  inherited |'#10'end;'#10'end.'#10, 'Create', cmExact);
  // ======== audit series C (pastree-lsp AUDIT-2026-11-09) =================
  // A parenthesized comparison or membership test before `and` / `or` is a
  // Boolean, whatever its operands - `nil` included (item 9).
  ExpCase('if (I <> 0) and | then;', 'B', '', '', 'ExtReset');
  ExpCase('if (A = nil) or | then;', 'B', '', '', 'ExtReset');
  ExpCase('if (C in ExtSet) and | then;', 'B', '', '', 'ExtReset');
  // After `is` / `as` a class-reference value leads below the types of its
  // fit (item 10).
  TypCase('if A is | then;', '', 'TDog', '', '', 'TAnimal,ExtClass');
  GCounter.Ok('type position: a class reference below the types of its fit',
    Has('ExtClass') and Has('TAnimal') and
    (ItemNamed('ExtClass').Conv > ItemNamed('TAnimal').Conv));
  // A true set constant left of `+` (item 15).
  ExpCase('LS := CLocSet + [|];', 'leOne,leTwo', '', '', 'ExtReset',
    '  TLocSet = set of TLocalEnum;'#10'const'#10'  CLocSet = [leOne];'#10 +
    'var'#10'  LS: TLocSet;'#10);
  // A set casts to an ordinal of its size, not of another (item 16).
  FitCase('Byte(| (a set of its size)', ConvSrc('By := Byte(|);'),
    'ExtSet', cmCompatible);
  FitCase('Word(| (a set of another size)', ConvSrc('Wd := Word(|);'),
    'ExtSet', cmOther);
  // A string leads where a Char is read: `S[I]` (item 16).
  FitCase('Ch := | (a string)', ConvSrc('Ch := |;',
    '  Ch: Char;'#10'  St: string;'#10), 'St', cmLeads);
  // Overloads the written arguments cannot tell apart: an item takes its
  // best fit over their types at the caret (item 16).
  ExpCase('ExtPut(|', 'C,S,clRed,shRound', '', 'I', 'ExtReset');
  // `read FOr|` lexes as `read for`: still the accessor (item 19).
  AccCase(ccPropRead, '    property PK: Integer read FOr|;', 'FOwn', '', '',
    'SetOwn');
  // A narrower target than TObject / IInterface keeps exact before a
  // descendant (pastree-lsp R1; the roots themselves need System, which this
  // mini-project has not - LspClientSmoke checks them).
  FitCase('A := | (a narrower target)', ConvSrc('A := |;'), 'A', cmExact);
  FitCase('A := | (a descendant)', ConvSrc('A := |;'), 'D', cmCompatible);
  // ======== pastree-lsp audit 2026-12-11 =================================
  // Contexts L1: where a NEW name is declared no declared name is listed -
  // only the keywords that may stand there instead.
  ProjCase(EXP_HEAD_A + 'var'#10'  GOld: Integer;'#10'  GN|'#10 +
    'implementation'#10'end.'#10);
  ListIs('a global variable''s name', '', 'type,var,const,procedure,' +
    'function,implementation,resourcestring,threadvar,exports');
  ProjCase(EXP_HEAD_A + 'const'#10'  C1 = 1;'#10'  CN|'#10'implementation'#10 +
    'end.'#10);
  ListIs('a constant''s name', '', '*');
  ProjCase(EXP_HEAD_A + '  TN|'#10'implementation'#10'end.'#10);
  ListIs('a type''s name', '', '*');
  ProjCase(EXP_HEAD_A + 'procedure PN|'#10'implementation'#10'end.'#10);
  ListIs('a routine''s name in the interface', '', '');
  ProjCase(EXP_HEAD_A + 'procedure PNew(|'#10'implementation'#10'end.'#10);
  ListIs('a first parameter''s name', '', 'const,var,out');
  ProjCase(EXP_HEAD_A + 'procedure PNew(A: Integer; |'#10'implementation'#10 +
    'end.'#10);
  ListIs('a next parameter''s name', '', 'const,var,out');
  ProjCase(EXP_HEAD_A + 'procedure PNew(const |'#10'implementation'#10'end.'#10);
  ListIs('a parameter''s name after const', '', '');
  ProjCase(EXP_HEAD_A + 'procedure PNew(out |'#10'implementation'#10'end.'#10);
  ListIs('a parameter''s name after out', '', '');
  ProjCase(EXP_HEAD_A + 'procedure PNew(A, |'#10'implementation'#10'end.'#10);
  ListIs('a parameter''s name after a comma', '', '');
  ProjCase(EXP_HEAD_A + '  TNew = (enA, en|'#10'implementation'#10'end.'#10);
  ListIs('an enumeration value''s name', '', '');
  ProjCase(EXP_HEAD_A + '  TNew<TA, |'#10'implementation'#10'end.'#10);
  ListIs('a type parameter''s name', '', '');
  ProjCase(EXP_HEAD_A + '  TNew<TA: class, |> = class end;'#10'implementation'#10 +
    'end.'#10);
  KwCheck('a constraint after a comma is no name', 'record,constructor', '');
  ProjCase(EXP_HEAD_A + '  TNew = class'#10'    property PN|'#10'  end;'#10 +
    'implementation'#10'end.'#10);
  ListIs('a property''s name', '', '');
  // ... but an ancestor's property may be redeclared (`property P;`).
  ProjCase(EXP_HEAD_A + '  TOwnA = class'#10'  private'#10'    FV: Integer;'#10 +
    '  public'#10'    property PA: Integer read FV;'#10'  end;'#10 +
    '  TNew = class(TOwnA)'#10'  published'#10'    property |'#10'  end;'#10 +
    'implementation'#10'end.'#10);
  ListIs('a property''s name redeclaring an ancestor''s', 'PA', '');
  ProjCase(EXP_HEAD_A + '  TNew = class'#10'    procedure |'#10'  end;'#10 +
    'implementation'#10'end.'#10);
  ListIs('a method''s name in a class body', '', '');
  ProjCase(EXP_HEAD_A + '  IOwnA = interface procedure M; end;'#10 +
    '  IOwnB = interface procedure N; end;'#10 +
    '  TNew = class(TInterfacedObject, IOwnA)'#10'    procedure |'#10 +
    '  end;'#10'implementation'#10'end.'#10);
  // ... and the interface's method the class has yet to implement, as a
  // declaration row (CollectDeclRows).
  ListIs('a method resolution clause''s interface', 'IOwnA,M', '');
  ProjCase(EXP_HEAD_A + 'implementation'#10'procedure P;'#10'var'#10 +
    '  LA: Integer;'#10'  LN|'#10'begin'#10'end;'#10'end.'#10);
  ListIs('a local variable''s name', '', '*');
  ProjCase(EXP_HEAD_A + 'implementation'#10'procedure P;'#10'var'#10 +
    '  LA, |'#10'begin'#10'end;'#10'end.'#10);
  ListIs('a name list''s next name', '', '');
  ProjCase(EXP_HEAD_A + 'implementation'#10'procedure P;'#10'begin'#10 +
    '  for var LN|'#10'end;'#10'end.'#10);
  ListIs('a for loop''s inline variable', '', '');
  ProjCase(EXP_HEAD_A + 'implementation'#10'procedure P;'#10'begin'#10 +
    '  var LN|'#10'end;'#10'end.'#10);
  ListIs('an inline variable''s name', '', '');
  ProjCase(EXP_HEAD_A + 'implementation'#10'procedure P;'#10'begin'#10 +
    '  const |'#10'end;'#10'end.'#10);
  ListIs('an inline constant''s name', '', '');
  ProjCase(EXP_HEAD_A + 'implementation'#10'label |'#10'end.'#10);
  ListIs('a label''s name', '', '');
  // `procedure |` at the implementation's level may qualify a method: the
  // unit's own classes and records, nothing else.
  ProjCase(EXP_HEAD_A + '  TOwnC = class procedure M; end;'#10 +
    '  TOwnR = record X: Integer; end;'#10'  IOwn = interface end;'#10 +
    'var'#10'  GOwn: Integer;'#10'implementation'#10'procedure |'#10'end.'#10);
  ListIs('a routine''s name in the implementation', 'TOwnC,TOwnR', '');
  // ... and the interface's or a `forward`'s routine no heading completes
  // yet (6.1.2) - a completed one again is E2004.
  ProjCase(EXP_HEAD_A + 'procedure PDone;'#10'procedure PTodo;'#10 +
    'function FTodo: Integer;'#10'implementation'#10 +
    'procedure PDone;'#10'begin'#10'end;'#10'procedure PFwd; forward;'#10 +
    'procedure PImpl;'#10'begin'#10'end;'#10'procedure |'#10'end.'#10);
  ListIs('a routine''s name implementing a declaration', 'PTodo,FTodo,PFwd', '');
  // A declaration part lists keywords alone (contexts L5): the interface
  // section no begin / initialization / label / end, `uses` only after
  // `interface`; the implementation no second `implementation`.
  ProjCase(EXP_HEAD_A + 'var'#10'  GOwn: Integer;'#10'|'#10'implementation'#10 +
    'end.'#10);
  ListIs('the interface section', '', 'type,var,const,procedure,function,' +
    'implementation,resourcestring,threadvar,exports');
  ProjCase('unit mainu;'#10'interface'#10'|'#10'implementation'#10'end.'#10);
  KwCheck('uses right after interface', 'uses', 'begin');
  ProjCase(EXP_HEAD_A + 'implementation'#10'procedure P;'#10'begin'#10'end;'#10 +
    '|'#10'end.'#10);
  ListIs('the implementation section', '', 'type,var,const,procedure,' +
    'function,constructor,destructor,initialization,finalization,end,' +
    'begin,resourcestring,threadvar,label,class,exports');
  // `procedure Bad(;` is a broken heading, not an empty parameter: the list
  // stays error-tolerant.
  ProjCase(EXP_HEAD_A + 'procedure Bad(;'#10'|'#10'implementation'#10'end.'#10);
  GCounter.Ok('a broken heading keeps the scope', Has('TLocalEnum'));
  // Members L1 / L9, contexts L7: right at a number's end nothing is
  // written but more of it; `5.` is a member of the integer 5, which dcc
  // types by value (3.2.1: 5 a ShortInt, 300 and -200 SmallInts) - its
  // helper binds, nothing in scope is listed.
  ProjCase(EXP_HEAD_A + 'implementation'#10'procedure P;'#10'var I: Integer;'#10 +
    'begin'#10'  I := 12|'#10'end;'#10'end.'#10);
  GCounter.Ok('nothing at a number''s end', Length(GItems) = 0);
  for var LNum in [ShortIntLit('5.|', 'SiTwice'), ShortIntLit('(5).|', 'SiTwice'),
    ShortIntLit('(300).|', 'SmTwice'), ShortIntLit('(-200).|', 'SmTwice'),
    ShortIntLit('(40000).|', '')] do
  begin
    ProjCase(EXP_HEAD_A + 'implementation'#10 +
      'procedure P;'#10'var I: Integer;'#10'begin'#10'  I := ' + LNum.Key +
      #10'end;'#10'end.'#10);
    ListIs(LNum.Key + ' takes its value-sized helper', LNum.Value, '');
  end;
  // Contexts L3, members L5: a class method sees no instance member (dcc
  // E2124 / E2076 / E2233), a static one no constructor (E2382) and no Self
  // (E2003).
  for var LBody in ['class procedure TCm.CM;', 'class procedure TCm.SM;'] do
  begin
    ProjCase(EXP_HEAD_A + '  TCm = class'#10'    FInst: Integer;'#10 +
      '    class var CV: Integer;'#10'    procedure IM;'#10 +
      '    class procedure CM;'#10'    class procedure SM; static;'#10 +
      '    constructor Create;'#10'  end;'#10'implementation'#10 +
      LBody + #10'begin'#10'  |'#10'end;'#10'end.'#10);
    GCounter.Ok(LBody + ' lists the class side',
      Has('CV') and Has('CM') and not Has('FInst') and not Has('IM') and
      (Has('Create') = (LBody = 'class procedure TCm.CM;')));
  end;
  ProjCase(EXP_HEAD_A + '  TCm = class'#10'    FInst: Integer;'#10 +
    '    class var CV: Integer;'#10'    class procedure SM; static;'#10 +
    '  end;'#10'implementation'#10'class procedure TCm.SM;'#10'begin'#10 +
    '  Self.|'#10'end;'#10'end.'#10);
  GCounter.Ok('Self. in a static method lists nothing', Length(GItems) = 0);
  // Members L2: an ancestor's strict protected member is reached through an
  // expression of exactly the caret's class, never through the ancestor's
  // (E2362) - in its own unit too.
  for var LDot in ['B.|', 'Self.|'] do
  begin
    ProjCase(EXP_HEAD_A + '  TSb = class'#10'  strict protected'#10 +
      '    FSp: Integer;'#10'  public'#10'    FPub: Integer;'#10'  end;'#10 +
      '  TSd = class(TSb)'#10'    procedure M(B: TSb);'#10'  end;'#10 +
      'implementation'#10'procedure TSd.M(B: TSb);'#10'begin'#10'  ' + LDot +
      #10'end;'#10'end.'#10);
    GCounter.Ok('strict protected through ' + LDot,
      Has('FPub') and (Has('FSp') = (LDot = 'Self.|')));
  end;
  // Members L3: an enumeration value is no member of a value (E2003 /
  // E2018), only of the type.
  for var LDot in ['E.|', 'leOne.|', 'TLocalEnum.|'] do
  begin
    ProjCase(EXP_HEAD_A + 'implementation'#10'procedure P;'#10 +
      'var E: TLocalEnum;'#10'begin'#10'  ' + LDot + #10'end;'#10'end.'#10);
    GCounter.Ok('enumeration values after ' + LDot,
      Has('leTwo') = (LDot = 'TLocalEnum.|'));
  end;
  // Members L4: a type parameter names its constraint's class side (E2076
  // for an instance method through T).
  // Contexts L12: a constraint never names its own parameter (E2510), an
  // earlier one it may.
  ProjCase(EXP_HEAD_A + '  TNew<TA: class; TB: |> = class end;'#10 +
    'implementation'#10'end.'#10);
  GCounter.Ok('a constraint names an earlier parameter, not its own',
    Has('TA') and not Has('TB'));
  // Contexts L5: a member's start by the structured type and the word
  // before (dcc 37: `case` in a class E2029, `class type` E2123, `strict
  // public` E2375, protected in a record E2184, a record destructor E2465,
  // a visibility in an interface E2210, `static` on an instance method
  // E2376).
  for var LBody in [
    TArray<string>.Create('TNew = class'#10'    |', 'private,published,end',
      'case'),
    TArray<string>.Create('TNew = class'#10'    class |',
      'procedure,var,constructor,property', 'private,type,const,end'),
    TArray<string>.Create('TNew = class'#10'    strict |', 'private,protected',
      'public,procedure'),
    TArray<string>.Create('TNew = record'#10'    |', 'case,public,constructor',
      'protected,published,destructor'),
    TArray<string>.Create('TNew = record'#10'    class |', 'operator,procedure',
      'type'),
    TArray<string>.Create('TNew = interface'#10'    |', 'procedure,property',
      'private,var,constructor'),
    TArray<string>.Create('TNew = class'#10'    procedure M; |',
      'virtual,override,overload,procedure', 'static'),
    TArray<string>.Create('TNew = class'#10'    class procedure M; |',
      'static,virtual', '')] do
  begin
    ProjCase(EXP_HEAD_A + '  ' + LBody[0] + #10'  end;'#10'implementation'#10 +
      'end.'#10);
    KwCheck(StringReplace(LBody[0], #10, ' ', [rfReplaceAll]), LBody[1],
      LBody[2]);
  end;
  // An asm block takes no statement word (`asm begin end` E2003); its
  // operands are the scope's names.
  ProjCase(EXP_HEAD_A + 'implementation'#10'procedure P;'#10'var LV: Integer;'#10 +
    'asm'#10'  |'#10'end;'#10'end.'#10);
  KwCheck('an asm block', 'end', 'begin,while,var');
  GCounter.Ok('an asm block lists its operands', Has('LV'));
  // Contexts L7: right after an operand an operator or the part's closing
  // word, never a value - on the operand's own line.
  for var LFlow in [TPair<string, string>.Create('I := I |', 'and'),
    TPair<string, string>.Create('if I > 0 |', 'then,and'),
    TPair<string, string>.Create('while I > 0 |', 'do'),
    TPair<string, string>.Create('case I |', 'of'),
    TPair<string, string>.Create('for I := 0 |', 'to,downto'),
    TPair<string, string>.Create('for I := 0 to 5 |', 'do')] do
  begin
    ProjCase(EXP_HEAD_A + 'implementation'#10'procedure P;'#10 +
      'var I: Integer;'#10'begin'#10'  ' + LFlow.Key + #10'end;'#10'end.'#10);
    KwCheck(LFlow.Key, LFlow.Value, 'begin');
    GCounter.Ok(LFlow.Key + ' lists no value', not Has('I'));
  end;
  ProjCase(EXP_HEAD_A + 'implementation'#10'procedure P;'#10 +
    'var I: Integer;'#10'begin'#10'  I := I'#10'  |'#10'end;'#10'end.'#10);
  GCounter.Ok('an operand on the line before starts a statement', Has('I'));
  // Contexts L11: an escaped identifier names - `&beg` is no keyword's start.
  ProjCase(EXP_HEAD_A + 'implementation'#10'procedure P;'#10 +
    'var I: Integer;'#10'begin'#10'  &beg|'#10'end;'#10'end.'#10);
  KwCheck('an escaped identifier', '', 'begin,if');
  GCounter.Ok('an escaped identifier lists the scope', Has('I'));
  // In a routine's heading a directive's word takes its operand.
  ProjCase(EXP_HEAD_A + 'implementation'#10'const Lib = ''x'';'#10 +
    'procedure Q; external |'#10'end.'#10);
  GCounter.Ok('external | lists the scope', Has('Lib'));
  ProjCase(EXP_HEAD_A + 'implementation'#10'procedure P;'#10 +
    'var I: Integer;'#10'  J: Cardinal absolute |'#10'begin'#10'end;'#10'end.'#10);
  GCounter.Ok('absolute | lists the scope', Has('I'));
  // Contexts L10: the unit's own name and System qualify (`mainu.X`,
  // `System.Inc(I)` compile).
  ProjCase(EXP_HEAD_A + 'implementation'#10'procedure P;'#10'begin'#10'  |'#10 +
    'end;'#10'end.'#10);
  GCounter.Ok('the own unit and System qualify', Has('mainu') and Has('System'));
  // Contexts L4: right after `do` the body is the with's, nothing typed yet.
  for var LDo in ['with R do |', 'with R do'#10'    |'] do
  begin
    ProjCase(EXP_HEAD_A + '  TWr = record FieldW: Integer; end;'#10 +
      'implementation'#10'procedure P;'#10'var R: TWr;'#10'begin'#10'  ' + LDo +
      #10'end;'#10'end.'#10);
    GCounter.Ok(StringReplace(LDo, #10, ' ', []) + ' lists the target''s members',
      Has('FieldW') and Has('R'));
  end;
  // Contexts L9 (pastree-lsp audit 2026-12-11): expected types at the
  // positions that ranked nothing. A class-reference target: the classes it
  // refers to (dcc 37: E2010 for a procedure there).
  ExpRoutines('RC := |', 'procedure P;'#10'var'#10'  RC: TAnimalCls;'#10 +
    'begin'#10'  RC := |'#10'end;'#10, 'RC,TAnimal', 'TDog', 'ExtCount,ExtColor',
    'ExtReset');
  // Overloads no written argument tells apart rank the first argument by
  // each one's type.
  ExpCase('ExtTake(|);', 'C,A', 'D', 'I', 'ExtReset');
  ExpRoutines('own overloads (|', 'procedure Ov(A: Integer; B: TColor2); overload;'#10 +
    'begin'#10'end;'#10'procedure Ov(const A: string; B: Boolean); overload;'#10 +
    'begin'#10'end;'#10'procedure P;'#10'var'#10'  I: Integer;'#10'  S: string;'#10 +
    '  C: TColor2;'#10'begin'#10'  Ov(|'#10'end;'#10, 'I,S,ExtStr', '', 'C', 'ExtReset');
  // A call through a procedural variable takes its type's parameters.
  ExpRoutines('NV(|', 'procedure P;'#10'var'#10'  NV: TIntProcT;'#10 +
    '  I: Integer;'#10'  C: TColor2;'#10'begin'#10'  NV(|'#10'end;'#10, 'I', '',
    'C', 'ExtReset');
  // Write / Writeln take values of any type, never a procedure (E2054).
  ExpCase('Writeln(|);', '', '', '', 'ExtReset,LocalProc');
  ExpCase('Writeln(I, |);', '', '', '', 'ExtReset,LocalProc');
  // A bare `in`: a set of the left operand's type.
  ExpCase('if C in | then;', 'ExtSet', '', 'I', 'ExtReset');
  GComp.Free;
  GComp := nil;
  GProj.Free;
  GProj := nil;
  GProjMid := -1;
  TDirectory.Delete(GDir, True);

  // ======== 6.3.3: the candidate set of a call ==============================
  GDir := TPath.Combine(TPath.GetTempPath, 'pastree_complete_os');
  if TDirectory.Exists(GDir) then
    TDirectory.Delete(GDir, True);
  TDirectory.CreateDirectory(GDir);
  TFile.WriteAllText(TPath.Combine(GDir, 'ovb.pas'), OS_B);
  TFile.WriteAllText(TPath.Combine(GDir, 'ovc.pas'), OS_C);
  TFile.WriteAllText(TPath.Combine(GDir, 'mainu.pas'), OS_MAIN);
  GProj := TPasSemaProject.Create(pfWin32, [GDir], []);
  GProjMid := GProj.AnalyzeProject(TPath.Combine(GDir, 'mainu.pas'));
  GCounter.Ok('6.3.3 mini-project analyzed', GProjMid >= 0);
  // A joined set without `overload` joins and ends the walk: TB0's takes
  // the Integer, TA0's beyond it is never a candidate (`C0.Take(1.5)` is
  // E2250 - the callee stands).
  OsCase('C0.Take(1).|', 'FB');
  OsCase('C0.Take(1.5).|', 'FC');
  // The helper found first, the type's own set, its ancestor's.
  OsCase('B1.Take(1.5).|', 'FA');
  OsCase('B1.Take(KV).|', 'FH');
  OsCase('B1.Take(''s'').|', 'FB');
  // An ancestor level's helper joins whatever it says, and the walk goes
  // on by the type's own directive.
  OsCase('B2.Take(KV).|', 'FH');
  OsCase('B2.Take(1.5).|', 'FA');
  // An override hides nothing.
  OsCase('B3.Take(''s'').|', 'FB');
  // A helper's set without `overload` is the whole set (`A4.Take(1.5)` is
  // E2010 against its TKey).
  OsCase('A4.Take(KV).|', 'FH');
  OsCase('A4.Take(1.5).|', 'FH');
  // The edited unit's own class: its set, then the used unit's levels.
  OsCase('D1.Take(1.5).|', 'FA');
  OsCase('D1.Take(KV).|', 'FH');
  OsCase('D1.Take(''c'').|', 'FC');
  OsCase('D1.Take(''str'').|', 'FB');
  // The edited unit's helper is the level in front of the class it helps;
  // written below TB1, it joins no set that walks up through TB1 (15.3.3).
  OsCase('A1.Take(''c'').|', 'FC');
  OsCase('A1.Take(1.5).|', 'FA');
  OsCase('B1.Take(''c'').|', 'FB');
  // A bare unit-level name: the used units' sets join while they say
  // `overload`, the last used first.
  OsCase('UF(1.5).|', 'FA');
  OsCase('UF(''s'').|', 'FB');
  OsCase('UF(KV).|', 'FC');
  // A used unit's set without `overload` does not join (E2250), and ends
  // the search: ovb's UQ beyond ovc's plain one is not reached.
  OsCase('UP(1.5).|', 'FB');
  OsCase('UQ(1.5).|', 'FC');
  OsCase('UQ(''s'').|', 'FC');
  // Qualified with its unit: that unit's set alone (`ovb.UF('s')`: E2250).
  OsCase('ovb.UF(1.5).|', 'FA');
  OsCase('ovb.UF(''s'').|', 'FA');
  // Signature help lists the same set, and its active signature is the
  // overload the arguments take.
  OsCall('C0.Take(1|', 2, '(A: Integer)');
  OsCall('B1.Take(KV|', 3, '(const K: TKey)');
  OsCall('B1.Take(1.5|', 3, '(D: Double)');
  OsCall('B2.Take(KV|', 3, '(const K: TKey)');
  OsCall('B3.Take(''s''|', 2, '(const S: string)');
  OsCall('A4.Take(|', 1, '(const K: TKey)');
  OsCall('D1.Take(1.5|', 4, '(D: Double)');
  OsCall('A1.Take(1.5|', 2, '(D: Double)');
  OsCall('UF(1.5|', 3, '(D: Double)');
  OsCall('UF(''s''|', 3, '(const S: string)');
  OsCall('UP(|', 1, '(const S: string)');
  OsCall('UQ(|', 1, '(const K: TKey)');
  OsCall('ovb.UF(|', 1, '(D: Double)');
  // A private overload of another unit is no candidate (dcc64 37.0,
  // 2026-12-21: `C5.Take(1)` calls TA5's Double overload).
  OsCall('C5.Take(1|', 2, '(D: Double)');
  OsCase('C5.Take(1).|', 'FA');
  // A helper the edited unit declares for an ancestor of its own class - a
  // class of the unit or a used unit's - is that level's when it stands
  // above the class (15.3.3); one written below it joins no set.
  OsCall('E1.Take(KV|', 3, '(const K: TKey)');
  OsCase('E1.Take(KV).|', 'FH');
  OsCall('F1.Take(KV|', 3, '(const K: TKey)');
  OsCase('F1.Take(KV).|', 'FH');
  OsCall('G2.Take(1.5|', 2, '(D: Double)');
  GComp.Free;
  GComp := nil;
  GProj.Free;
  GProj := nil;
  GProjMid := -1;
  TDirectory.Delete(GDir, True);

  TailsCases;
  DeclRowCases;

  if GCounter.Finish('SemaCompleteSmoke') then
    ExitCode := 1;
  GComp.Free;
  GModel.Free;
  GPP.Free;
  GDefines.Free;
  GSM.Free;
end.
