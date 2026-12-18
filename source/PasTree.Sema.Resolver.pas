unit PasTree.Sema.Resolver;

{
  PasTree semantics - Phase 1 resolver (per unit).

  Passes over the immutable CST, in order:
    1. Collect         - open scopes (unit / struct / routine / block), add a
                          symbol for every declaration, chain routine
                          overloads, and flag same-scope duplicates,
                          redeclarations of the module's own name and inline
                          declarations taking a name the module's body
                          already holds (E2004).
    2. Resolve         - bind each identifier/member reference to a symbol via
                          the scope chain. Unresolved refs (e.g. names from a
                          not-yet-indexed used unit, or a `with`-target's
                          member, not yet in scope) are left NIL and flagged
                          sfExternalUnresolved - no diagnostic in Phase 1.
    3. BindTypes       - bind each declaration's declared type to a type
                          symbol.
    4. ResolveWithStmts - NOW that types are bound, open each `with` target's
                          member scope and retry whatever its body left
                          unresolved in pass 2 (see its own header comment for
                          why this can only run this late).

  Names vs. type are separated by the ':' token (leading idents joined by ','
  are names; the child after ':' is the type) - see TPasParser.ParseParamList /
  the var section in PasTree.Parser.pas.
}

interface

uses
  PasTree.Types,
  PasTree.Ast,
  PasTree.Platforms,
  PasTree.Sema.Model;

type
  { The flow intrinsic a statement head names (TPasSemaResolver.
    CheckFlowExitsOf): 0 none - another declaration, or unbound -, 1 Break or
    Continue, 2 Exit. }
  TPasFlowHeadFunc = reference to function(AIdent: Integer): Integer;
  { Does the block statement ABlock (an nkBlock) declare an inline variable
    of a managed type (5.6.4, E2127) - True only where that is sure. }
  TPasManagedBlockFunc = reference to function(ABlock: Integer): Boolean;

  // A structured typed-const/var initializer (3.2.2, `X: TPoint = (X: 0;
  // Y: 0)`) noted during Collect, resolved once BindTypes has run - see
  // ResolveAggregates for why this can't happen any earlier.
  TPasPendingAggr = record
    AggrNode: Integer;   // the nkAggregate node
    TypeNode: Integer;   // the declaration's OWN type-expression node
  end;

  // A `class/record helper for T` (15.3) noted during Collect: the helper's
  // nkHelperType node and its OWN type symbol. The extended type T cannot be
  // looked up while collecting (a helper may be declared before the type it
  // extends), so the two member scopes are wired together in a pass of its
  // own - see JoinHelperScopes.
  TPasPendingHelper = record
    Node: Integer;       // the nkHelperType node
    HelperSym: Integer;  // the helper's own skType symbol
  end;

  // Which of the resolver's tree walks WalkOperatorChain stands in for.
  TPasChainWalk = (cwCollect, cwResolve, cwRepoint, cwUnbind);

  TPasSemaResolver = class
  private
    FModel: TPasSemaModel;
    FTree: TPasTree;
    // CheckFlowExits' binding test when a project asks (CheckFlowExitsOf);
    // nil: the unit's own RefMap.
    FFlowHead: TPasFlowHeadFunc;
    // CheckFlowExits' managed-block test (E2127); nil: no block is one.
    FManagedBlock: TPasManagedBlockFunc;
    FSys: Integer;
    FIntf: Integer;   // interface scope (importable)
    FImpl: Integer;   // implementation scope (parent = FIntf)
    // The module's own name as a lookup key, '' for a dotted one, and whether
    // CollectRoot is inside the finalization section - for RedeclaresOwnName
    // and, the flag, RedeclaresBodyName.
    FOwnName: string;
    FInFinalization: Boolean;
    // The unscoped enum values declared so far, by the scope each counts in
    // (CollectEnum): FEnumAt[scope] is 1 + its FEnumValues entry, 0 for none.
    // Collect-time only, for HoldsEnumValue.
    FEnumAt: TArray<Integer>;
    FEnumValues: TArray<TSemaNames>;
    // The one scope a target scope joins for ALL its unscoped enums
    // (EnumAggregate): FEnumAggAt[target] is 1 + that scope, 0 for none.
    FEnumAggAt: TArray<Integer>;
    // The visible index of the first include that did not load (MaxInt for
    // none): an enum past it may be scoped by that file, and CollectEnum
    // skips its values' clash checks.
    FEnumsUncertainFrom: Integer;
    // The declaration nodes reported E2004 - one report per declaration,
    // whichever check finds it first (ReportRedeclared). Sized on the first.
    FReported: TArray<Boolean>;
    // The forward declarations (`TA = class;`, `I = interface;`) collected
    // and not yet checked, as (symbol, name node, scope) triples: the end of
    // their `type` section reports each still open (ReportOpenForwards).
    FForwards: TArray<Integer>;
    FForwardCount: Integer;
    FNodeScope: TArray<Integer>;
    FIsDeclName: TArray<Boolean>;
    FPendingAggr: TArray<TPasPendingAggr>;
    FPendingHelpers: TArray<TPasPendingHelper>;
    // FModel.UsesList's filled prefix during Run - appends double the array
    // instead of re-copying it per uses entry; Analyze trims before returning.
    FUsesCount: Integer;
    FSkipTyper: Boolean;   // see Analyze
    // The filled prefix of FModel.WithUnopened while ResolveWithStmts runs.
    FWithUnopenedCount: Integer;
    // Does the tree hold an `inherited` at all (InheritedNameSym)? 0 not
    // looked yet, 1 no, 2 yes - asked of every unbound name, answered once.
    FInheritedSeen: Byte;
    // RoutineBodyOf's last answer: FBodyMemoFor is 1 + the node asked for,
    // 0 for none yet; FBodyMemoNode its nkRoutineBody child or NIL_NODE.
    FBodyMemoFor: Integer;
    FBodyMemoNode: Integer;
    // The routine declarations an implementation header has completed, by
    // symbol (CompletionOf): a declaration is completed once, so a second
    // header of the name is another overload.
    FCompleted: TArray<Boolean>;
    // Two consumers: the builtin seed, and one `set of` rule in the typer.
    FPlatform: TPasPlatform;
    // tree helpers
    function KindOf(ANode: Integer): TPasNodeKind; inline;
    function FirstChild(ANode: Integer): Integer; inline;
    function NextSib(ANode: Integer): Integer; inline;
    function NodeText(ANode: Integer): string; inline;
    function NodeNameLower(ANode: Integer): string; inline;
    // The same name as a lookup key, read off the token (no string).
    function NodeKey(ANode: Integer): TSemaKey; inline;
    class function SameNodeKey(const A, B: TSemaKey): Boolean; static;
    function SkipAttr(AChild: Integer): Integer;
    function IsAttributeTypeRef(ANode: Integer): Boolean;
    function IsBareTypeUse(ANode: Integer): Boolean;
    function IsHeritageRef(ANode: Integer): Boolean;
    function DeclaredAfter(ASym, ANode: Integer): Boolean;
    function InAttributeArgs(ANode: Integer): Boolean;
    function InOwnStructDecl(ANode, ASym, ATok: Integer): Boolean;
    function TargetAtToken(ANode: Integer): Integer;
    function IsTypeParamSym(ASym: Integer): Boolean;
    function InAccessorSpecifier(ANode: Integer): Boolean;
    function RanksAfterUnit(ANode, ASym: Integer): Boolean;
    function UnitDeclFirst(ANode: Integer; const AKey: TSemaKey): Integer;
    function EnumJoinTarget(AScope: Integer): Integer;
    procedure NotePendingAggregate(ATypeNode: Integer);
    function SepKindAfter(ANode: Integer): TPasTokenKind;
    // Part of a declared name (nfName): a name of a var, field, parameter or
    // inline var list, a segment of a routine's name - not its type.
    function IsDeclName(ANode: Integer): Boolean; inline;
    procedure CollectRoot(ARoot: Integer);
    function FindChildKind(ANode: Integer; AKind: TPasNodeKind): Integer;
    function CountImplParamNames(ARoutineNode: Integer): Integer;
    function RoutineParamNameCount(ASym: Integer): Integer;
    function BareHeaderTarget(AHead: Integer): Integer;
    function HasDirective(ARoutineNode: Integer; const AWord: string): Boolean;
    function SlotTypeKey(ATypeNode, AScope: Integer): string;
    function ParamSlotKeys(ARoutineNode, AScope: Integer): TArray<string>;
    function IsCompleted(ASym: Integer): Boolean;
    function CompletionOf(AHead, ANode, AScope: Integer;
      AForwardOnly: Boolean): Integer;
    procedure NodePos(ANode: Integer; out AFileId, ALine, ACol: Integer);
    // collect
    procedure MarkDeclName(ANode, ASym: Integer);
    procedure ReportRedeclared(ADeclNode: Integer);
    function PropertyMarkedDefault(ANameNode: Integer): Boolean;
    // A generic parameter list's text without blanks, `<` and `>` included.
    function GenericListText(AGen: Integer): string;
    function HasResultType(ARoutine: Integer): Boolean;
    procedure ReportNoResultType(ANameNode: Integer);
    procedure CheckImplQualifier(ANode, AScope, AFirst, AArity: Integer);
    procedure ReportNotCompletelyDefined(ANode, ASym: Integer);
    procedure CheckSelfTypeRefs;
    procedure ReportOpenForwards(ASection: Integer);
    { A parameter list's names, each nkParam declared into AScope, which is
      the list's own scope too (a climb from inside it lands there). }
    procedure DeclareParamList(AParams, AScope: Integer);
    { The implicit `Result` of a function - a routine or a literal - in its
      scope, typed by ATypeNode (NIL_NODE: the procedure literal's shadow),
      unless a parameter already holds the name (ReportHeldParam's E2004). }
    procedure DeclareImplicitResult(AScope, ATypeNode: Integer);
    // The routine header ANode's name - its last segment's ident - or
    // NIL_NODE (a header cut short after a dot).
    function RoutineNameNode(ANode: Integer): Integer;
    // The method's OWN nkGenericParams (`procedure TC.M<T>`), not its
    // class's (`procedure TG<T>.M`), of the routine scope ARoutine; NIL_NODE.
    function OwnGenericParams(ARoutine: Integer): Integer;
    // Does the body of the routine scope ARoutine hold `Self`? False when
    // that is not known (see the implementation).
    function MethodHasSelf(ARoutine: Integer): Boolean;
    // Is a bare `Self` at AScope the implicit Self of an enclosing method,
    // which hides ASym, found outside the routine blocks? (3.3.2 step 2.)
    function SelfHidesFound(AScope, ASym: Integer): Boolean;
    // A parameter named AKey that the body of ARoutine holds - of its own
    // header, or of the declaration a header without a list completes.
    function HeldParam(ARoutine: Integer; const AKey: TSemaKey): Integer;
    procedure ReportHeldParam(ARoutine, AAnchor: Integer; AResult: Boolean);
    function BodyScope(AScope: Integer): Integer;
    function RedeclaresOwnName(AScope: Integer; AKind: TSemaSymbolKind;
      ADeclNode: Integer; const AKey: TSemaKey): Boolean;
    function HoldsEnumValue(AScope: Integer; const AKey: TSemaKey): Boolean;
    procedure AddEnumValue(AScope, ASym: Integer);
    function EnumAggregate(AScope: Integer): Integer;
    function HoldsName(AScope: Integer; const AKey: TSemaKey): Boolean;
    function RoutineHolds(ARoutine: Integer; const AKey: TSemaKey): Boolean;
    function RedeclaresBodyName(AScope, ADeclNode: Integer;
      const AKey: TSemaKey): Boolean;
    function InterfaceHolds(AKind: TSemaSymbolKind; ADeclNode: Integer;
      const AKey: TSemaKey): Boolean;
    function RedeclaresOuterName(AScope: Integer; AKind: TSemaSymbolKind;
      ADeclNode: Integer; const AKey: TSemaKey): Boolean;
    { AOverloadOnClash chains onto a same-named, same-kind symbol instead of
      reporting a redeclaration - for the one non-routine case that is legal,
      a generic type name declared at several ARITIES (16.1.2). The name is
      ADeclNode's own token (NodeText), read as a slice. }
    function DeclareSym(AScope: Integer; AKind: TSemaSymbolKind;
      ADeclNode: Integer; AOverloadOnClash: Boolean = False): Integer;
    { DeclareSym for a caller that already holds ADeclNode's key (NodeKey):
      the token is sliced and hashed once per declaration, not twice. }
    function DeclareSymKeyed(AScope: Integer; AKind: TSemaSymbolKind;
      ADeclNode: Integer; const AKey: TSemaKey;
      AOverloadOnClash: Boolean = False): Integer;
    function MethodResolutionArity(ANode: Integer): Integer;
    function GenericArityOfParamsNode(ANode: Integer): Integer;
    function GenericArityOfDecl(ATypeDeclNode: Integer): Integer;
    function GenericArityOfSym(ASym: Integer): Integer;
    { The first type on the overload chain from AHead (AHead included) that
      declares AArity type parameters; NIL_SYM when none. A name's arities
      share one chain (CollectTypeDecl), and only its first is registered
      under the name. }
    function ArityOnChain(AHead, AArity: Integer): Integer;
    { A type symbol's definition node - the sibling after its name, past the
      generic parameters; NIL_NODE when there is none (a seeded type, a
      parameter). The alias walks (AliasedMemberScope, AliasStructSym,
      ElementOfTypeSym, PointeeTypeSym) read a link or their terminal kind
      from it. }
    function TypeDefNode(ASym: Integer): Integer;
    procedure DeclareNamesAndType(ADecl, AScope: Integer;
      AKind: TSemaSymbolKind);
    function IsForwardTypeSym(ASym: Integer): Boolean;
    function IsForwardTypeDecl(ADecl: Integer): Boolean;
    procedure CollectTypeDecl(ANode, AScope: Integer);
    function ResolveSkipping(AScope: Integer; const ANameLower: string;
      ASkipSym: Integer): Integer;
    function DeclareAnonStruct(AScope, ANode: Integer): Integer;
    procedure DeclareAnonValueType(AScope, AType: Integer);
    procedure DeclareAnonTypeArg(AScope, AArg: Integer);
    procedure TypeAnonEnumValues(AScope, AEnum, ASym: Integer);
    procedure DeclareAnonOrdinal(AScope, AType: Integer);
    procedure CollectStruct(ANode, AOuter, ATypeSym: Integer);
    function VisibilityOf(ANode: Integer): TSemaVisibility;
    procedure CollectEnum(ANode, AOuter, ATypeSym: Integer);
    procedure CollectVariantPart(ANode, AScope: Integer);
    procedure CollectUsesItem(AItem, AScope: Integer);
    procedure CheckImplHeaderMember(ATypeSym, ANameNode: Integer);
    procedure CollectRoutine(ANode, AScope: Integer);
    function DeclaresInOwnScope(ANode: Integer): Boolean;
    procedure CollectInlineDecl(ANode, AScope: Integer);
    procedure CollectMethodResolution(ANode, AScope: Integer);
    procedure CollectExceptOn(ANode, AScope: Integer);
    procedure Collect(ANode, AScope: Integer);
    // helpers (ch.15 sec. 15.3) - see JoinHelperScopes for why this is its own
    // pass rather than something CollectStruct could do inline.
    function HelperForTypeRef(ANode: Integer): Integer;
    procedure JoinHelperScopes;
    // resolve
    function DesignatorHead(ANode: Integer): Integer;
    function RoutineBodyOf(ARoutine: Integer): Integer;
    function AttributeSuffixedSym(ANode, AScope, AAtToken: Integer): Integer;
    procedure ResolveMethodResolution(ANode: Integer);
    procedure ResolveNode(ANode: Integer);
    procedure BindTypes;
    // structured typed-const/var initializers (3.2.2) - see ResolveAggregates
    // for why this also runs as its own pass, after BindTypes.
    function StructMemberScope(ATypeSym: Integer): Integer;
    function AliasStructSym(ATypeSym: Integer): Integer;
    procedure ResolveAggregateAgainst(AAggrNode, AStructScope: Integer);
    procedure ResolveAggregates;
    // with (ch.05 sec. 5.7) - see ResolveWithStmts for why this runs as its own
    // pass, after BindTypes, rather than inline in Collect/ResolveNode.
    function FindMemberUpChain(ATypeSym: Integer;
      const AKey: TSemaKey): Integer;
    function AncestorTypeSym(ATypeSym: Integer): Integer;
    function AncestryLeavesUnit(ATypeSym: Integer): Boolean;
    function IsArrayPropDesignator(ABaseNode: Integer): Boolean;
    function DefaultArrayPropTypeSym(ATypeSym: Integer): Integer;
    function WithTargetTypeSym(ANode: Integer): Integer;
    function InheritedNameSym(ANode: Integer): Integer;
    function PointeeTypeSym(ATypeSym: Integer): Integer;
    function ElemOfArrayNode(ANode: Integer): Integer;
    function ElementTypeOf(ABaseNode: Integer): Integer;
    function ElementOfTypeSym(ATypeSym: Integer): Integer;
    procedure RepointScope(ANode, ANewScope: Integer);
    procedure UnbindShadowedByWith(ANode, AWithScope: Integer);
    procedure WalkOperatorChain(ANode: Integer; AWalk: TPasChainWalk;
      AScope: Integer);
    procedure ResolveOneWithStmt(AWith: Integer);
    procedure BindNestedToWith(ABody, AWithScope: Integer);
    procedure ResolveWithStmts;
    procedure CheckForCounters;
    procedure CheckCounterPlace(AFor: Integer);
    procedure CheckBareRaises;
    procedure CheckCaptures;
    procedure CheckSlicePositions;
    procedure CheckFlowExits;
    function RepeatedParam(AParams: Integer): Integer;
    procedure CheckParamDupAtBody(ARoutine: Integer);
    procedure CheckParamDupsAtBody;
    function ReachesRoot(ANode: Integer): Boolean;
    procedure AppendHit(var AHits: TArray<Integer>; var ACount: Integer;
      ANode: Integer);
    procedure SortHitsBySource(var AHits: TArray<Integer>; ACount: Integer);
    procedure StampRetainedFlags;
    procedure CollectBuiltinShadows;
    procedure Run;
  public
    { ASkipTyper skips the final expression type-check (Phase 3a) - for
      TRANSIENT models only (the async parser's interface-only wave, whose
      models are replaced by fully-analyzed ones before anyone reads
      diagnostics or ExprType). Collect/Resolve/BindTypes still run, so
      scopes, symbols, RefMap and declared-type bindings - everything
      navigation and cross-unit resolution read - are complete.
      AProjectAssign: a project analyzes the model and decides E2010 at an
      assignment itself (TPasSemaModel.ProjectAssign). }
    class function Analyze(const ATree: TPasTree;
      ASkipTyper: Boolean = False;
      APlatform: TPasPlatform = pfWin32;
      AProjectAssign: Boolean = False): TPasSemaModel; static;
    { The flow-control limits (CheckFlowExits) over a model a project has
      cross-resolved: AFlowHead says which statement heads are the
      intrinsics. A project model's Phase 1 leaves them to this call - only
      the cross pass knows a used unit's own `Break` (BuiltinShadows) and
      what `System.Exit` binds. }
    class procedure CheckFlowExitsOf(AModel: TPasSemaModel;
      const AFlowHead: TPasFlowHeadFunc;
      const AManagedBlock: TPasManagedBlockFunc); static;
  end;

{ Is the nkInherited node AInherited outside every method - in a plain
  routine (and the routines nested in it), or the main block? dcc's E2075
  there, whatever follows the word (12.1.2; dcc64 37.0, 2026-12-02, cov-g5
  02 / 32): a routine nested in a method, an anonymous method in one and a
  record's method are inside. A method is told by its qualified name, or a
  name that did not parse (nothing said then). }
function PasInheritedOutsideMethod(const ATree: TPasTree;
  AInherited: Integer): Boolean;

implementation

uses
  System.SysUtils,
  System.Generics.Collections,
  PasTree.Preprocessor,
  PasTree.Sema.Builtins,
  PasTree.Sema.Diagnostics,
  PasTree.Sema.Types;

function PasInheritedOutsideMethod(const ATree: TPasTree;
  AInherited: Integer): Boolean;
var
  LUp, LKid, LNames: Integer;
begin
  LUp := ATree.Nodes[AInherited].Parent;
  while LUp <> NIL_NODE do
  begin
    case ATree.Nodes[LUp].Kind of
      nkRoutine:
        begin
          LNames := 0;
          LKid := ATree.Nodes[LUp].FirstChild;
          while (LKid <> NIL_NODE) and
                ((nfName in ATree.Nodes[LKid].Flags) or
                 (ATree.Nodes[LKid].Kind = nkGenericParams)) do
          begin
            if ATree.Nodes[LKid].Kind = nkMissing then
              Exit(False);
            if nfName in ATree.Nodes[LKid].Flags then
              Inc(LNames);
            LKid := ATree.Nodes[LKid].NextSibling;
          end;
          if (LNames <> 1) then
            Exit(False);
        end;
      nkClassType, nkRecordType, nkObjectType, nkHelperType,
      nkInterfaceType:
        Exit(False);
    end;
    LUp := ATree.Nodes[LUp].Parent;
  end;
  Result := True;
end;

class function TPasSemaResolver.Analyze(const ATree: TPasTree;
  ASkipTyper: Boolean = False;
  APlatform: TPasPlatform = pfWin32;
  AProjectAssign: Boolean = False): TPasSemaModel;
var
  LR: TPasSemaResolver;
begin
  LR := TPasSemaResolver.Create;
  try
    LR.FTree := ATree;
    LR.FSkipTyper := ASkipTyper;
    LR.FPlatform := APlatform;
    LR.FModel := TPasSemaModel.Create(ATree);
    LR.FModel.ProjectAssign := AProjectAssign;
    SetLength(LR.FNodeScope, Length(ATree.Nodes));
    SetLength(LR.FIsDeclName, Length(ATree.Nodes));
    for var LIdx := 0 to High(LR.FNodeScope) do
      LR.FNodeScope[LIdx] := NIL_SCOPE;   // unvisited => no scope => resolves NIL
    // Published BEFORE Run, not after: the LATER PHASES OF THIS SAME RUN are
    // model-level consumers too - the typer asks the model for the struct
    // enclosing a call site (EnclosingStructSym), and it runs inside Run.
    // Sharing the array rather than copying it is the point: a dynamic array
    // assignment shares the reference and element writes are visible through
    // both, so Collect keeps filling exactly what the model publishes (the
    // array is sized once here and never re-SetLength'd, which is what makes
    // that safe). Entries a phase has not reached yet read NIL_SCOPE - the
    // same answer they gave before this moved.
    LR.FModel.NodeScope := LR.FNodeScope;
    try
      LR.FModel.BeginNamePool;
      try
        LR.Run;
      finally
        LR.FModel.EndNamePool;
      end;
      // Standalone (non-project) consumers enumerate Diags right after this
      // returns; the project driver re-trims after its own cross passes.
      LR.FModel.TrimDiags;
      // UsesList grew with capacity slack (see FUsesCount); every consumer
      // enumerates it with Length/High, so cut it exact before publishing.
      SetLength(LR.FModel.UsesList, LR.FUsesCount);
      // The symbol arena grew by doubling and nothing adds to it after Phase
      // 1: exact length drops the slack, 54 of 207 MB on the client closure -
      // through TPasArrayTrim, since a plain SetLength shrink kept most of it.
      TPasArrayTrim.Exact<TSemaSymbol>(LR.FModel.Symbols, LR.FModel.SymCount);
      // Likewise the scope array (and nothing adds a scope after Phase 1).
      LR.FModel.Scopes.Trim;
    except
      // Nothing else owns the model yet: a raise out of Phase 1 leaked it
      // whole, once per analysis of the failing unit in a long-lived host.
      FreeAndNil(LR.FModel);
      raise;
    end;
    Result := LR.FModel;
  finally
    LR.Free;
  end;
end;

{ tree helpers }

function TPasSemaResolver.KindOf(ANode: Integer): TPasNodeKind;
begin
  Result := FTree.Nodes[ANode].Kind;
end;

// Both answer NIL_NODE for NIL_NODE. Without that guard `NextSib(NIL_NODE)`
// reads Nodes[-1]: a range error under checks, and in a release build an
// arbitrary node index - on a `property` with no name (the author mid-word)
// it came back as the ROOT, Collect recursed into the whole unit again and
// the analysis died of EStackOverflow, which the module path reported as
// `parse-failed` and the host answered with a 25 s rebuild (2026-09-04).
function TPasSemaResolver.FirstChild(ANode: Integer): Integer;
begin
  if ANode = NIL_NODE then
    Exit(NIL_NODE);
  Result := FTree.Nodes[ANode].FirstChild;
end;

function TPasSemaResolver.NextSib(ANode: Integer): Integer;
begin
  if ANode = NIL_NODE then
    Exit(NIL_NODE);
  Result := FTree.Nodes[ANode].NextSibling;
end;

function TPasSemaResolver.NodeText(ANode: Integer): string;
begin
  Result := FTree.NodeText(ANode);
end;

function TPasSemaResolver.NodeNameLower(ANode: Integer): string;
begin
  Result := FTree.NodeNameLower(ANode);
end;

function TPasSemaResolver.NodeKey(ANode: Integer): TSemaKey;
begin
  Result := PasNodeKey(FTree, ANode);
end;

// Do two keys name the same identifier? Length and hash first, then the folded
// characters (either key may be raw source spelling).
class function TPasSemaResolver.SameNodeKey(const A, B: TSemaKey): Boolean;
var
  LIdx: Integer;
  LA, LB: Char;
begin
  if (A.Len <> B.Len) or (A.Hash <> B.Hash) then
    Exit(False);
  for LIdx := 0 to A.Len - 1 do
  begin
    LA := A.Text[LIdx];
    LB := B.Text[LIdx];
    if A.Raw then
      LA := PasFoldChar(LA);
    if B.Raw then
      LB := PasFoldChar(LB);
    if LA <> LB then
      Exit(False);
  end;
  Result := True;
end;

// Every leading attribute group: a parameter adopts one before its modifier
// and one after it (`[Unsafe] const [Ref] A`), and skipping only the first
// left the second in front of the name - a parameter counted with no names,
// and its routine linked to no declaration (audit B4-15).
function TPasSemaResolver.SkipAttr(AChild: Integer): Integer;
begin
  Result := AChild;
  while (Result <> NIL_NODE) and (KindOf(Result) = nkAttrGroup) do
    Result := NextSib(Result);
end;

// ATypeNode is a var/const/field declaration's OWN type-expression node
// (`TWndClass` in `UtilWindowClass: TWndClass = (style: 0; ...)`); if it is
// immediately followed by a structured aggregate initializer (3.2.2), note
// it for ResolveAggregates - which needs ATypeNode's designator RESOLVED
// (RefMap, filled by ResolveNode) to find the target type, so field-name
// resolution can't happen inline here, in Collect.
procedure TPasSemaResolver.NotePendingAggregate(ATypeNode: Integer);
var
  LInit: Integer;
begin
  if ATypeNode = NIL_NODE then
    Exit;
  LInit := NextSib(ATypeNode);
  if (LInit <> NIL_NODE) and (KindOf(LInit) = nkAggregate) then
  begin
    SetLength(FPendingAggr, Length(FPendingAggr) + 1);
    FPendingAggr[High(FPendingAggr)].AggrNode := LInit;
    FPendingAggr[High(FPendingAggr)].TypeNode := ATypeNode;
  end;
end;

// ANode is an attribute usage's TypeRef (`[Table]` in `[Table] TFoo = class`)
// if its parent is the nkAttribute node AND it sits in that node's TypeRef
// position (FirstChild) rather than among its `(...)` argument expressions.
// See PasTree.Sema.Project.IsAttributeTypeRef (same check, project-level
// tree) for why this matters: 19.3.1 lets the `Attribute` suffix be omitted
// at the use site. The name an interface's nkGuid holds is looked up the
// same way (14.1.1).
function TPasSemaResolver.IsAttributeTypeRef(ANode: Integer): Boolean;
begin
  Result := PasIsAttributeTypeRef(FTree, ANode);
end;

{ True when ANode is a name written WITHOUT type arguments - i.e. not the head of
  an `nkTypeArgs` (`TFoo<T>`). Only the head matters: an ident that is an
  ARGUMENT inside `<...>` is itself a bare reference (`TDict<Pointer, TList>`
  means the builtin Pointer), and the parser puts arguments after the head under
  the same node, so the first-child test tells the two apart. }
function TPasSemaResolver.IsBareTypeUse(ANode: Integer): Boolean;
var
  LParent: Integer;
begin
  LParent := FTree.Nodes[ANode].Parent;
  Result := (LParent = NIL_NODE) or
    not (KindOf(LParent) in [nkTypeArgs, nkAmbiguous]) or
    (FirstChild(LParent) <> ANode);
end;

{ True when ANode is a type reference in a HERITAGE clause - the ancestor or an
  implemented interface of a class/interface/object declaration. Those are the
  struct node's leading children, before any member, which is the same
  convention AncestorTypeSym and the project pass already read the clause by.
  The head of a `TFoo<T>` heritage reference counts too: its nkTypeArgs is the
  struct's child. }
function TPasSemaResolver.IsHeritageRef(ANode: Integer): Boolean;
var
  LParent: Integer;
begin
  LParent := FTree.Nodes[ANode].Parent;
  if (LParent <> NIL_NODE) and (KindOf(LParent) = nkTypeArgs) and
     (FirstChild(LParent) = ANode) then
    LParent := FTree.Nodes[LParent].Parent;
  Result := (LParent <> NIL_NODE) and
    (KindOf(LParent) in [nkClassType, nkInterfaceType, nkObjectType]);
end;

{ Is ASym's declaration written BELOW ANode in this unit? The declaration name
  node's first token against ANode's, both in this model - the cheapest total
  order the tree has. }
{ The token a reference ANode is looked up at: its own, but for the target
  of a pointer type `^T` or a class reference `class of T` declared in a
  `type` section, the section's last - such a target is completed anywhere
  in that section, ahead of a used unit's same name (10.1.1, 15.2.1; dcc64
  37.0, local/type-conv-2026-11/late P3). Elsewhere a declaration exists
  from its position on (3.3.2, general approach point 3). }
function TPasSemaResolver.TargetAtToken(ANode: Integer): Integer;
var
  LUp: Integer;
begin
  Result := FTree.Nodes[ANode].FirstToken;
  LUp := FTree.Nodes[ANode].Parent;
  if (LUp = NIL_NODE) or not (KindOf(LUp) in [nkPointerType, nkClassOf]) then
    Exit;
  LUp := FTree.Nodes[LUp].Parent;
  if (LUp = NIL_NODE) or (KindOf(LUp) <> nkTypeDecl) then
    Exit;
  LUp := FTree.Nodes[LUp].Parent;
  if (LUp <> NIL_NODE) and (KindOf(LUp) = nkTypeSec) then
    Result := FTree.Nodes[LUp].LastToken;
end;

// Does ANode stand in an attribute's arguments - past the attribute's
// name, in a call of it, not the name itself (19.3.4)?
function TPasSemaResolver.InAttributeArgs(ANode: Integer): Boolean;
var
  LPrev, LUp: Integer;
  LArg: Boolean;
begin
  Result := False;
  LArg := False;
  LPrev := ANode;
  LUp := FTree.Nodes[ANode].Parent;
  for var LHop := 1 to 64 do
  begin
    if LUp = NIL_NODE then
      Exit;
    case KindOf(LUp) of
      nkAttribute:
        Exit(LArg or (FTree.Nodes[LUp].FirstChild <> LPrev));
      nkCall:
        if FTree.Nodes[LUp].FirstChild <> LPrev then
          LArg := True;
      nkAttrGroup, nkTypeDecl, nkVarDecl, nkConstDecl, nkRoutine,
      nkClassType, nkRecordType, nkBlock:
        Exit;
    end;
    LPrev := LUp;
    LUp := FTree.Nodes[LUp].Parent;
  end;
end;

{ Does ANode, bound to ASym - a member of a structured type declared below
  ANode - stand in a structured type's DECLARATION, where a member is in
  scope only from its own declaration on (3.3.2; dcc64 37.0, 2026-12-18)?
  `A: array[0..KP] of Integer` above `const KP = 3`, a field, a parameter or
  a result typed by a nested type declared below, `default KD` and `index
  KI` above their constants, `message KM` above it, and a nested type's
  field naming an outer member below are each E2003. Not a property's
  accessor or a method resolution clause (a member lookup, 13.1.1 / 14.2.2:
  `read F` below is E2168, judged by CheckProperty; `IFoo.M = Bar` with Bar
  below compiles), not a pointer's or class reference's target completed in
  its own type section (`type PN = ^TN; TN = record end;` in a class
  compiles; with `type` again before TN, E2003), and not a name whose forward declaration
  stands above ANode. Called only after the scope and position tests. }
function TPasSemaResolver.InOwnStructDecl(ANode, ASym, ATok: Integer): Boolean;
var
  LUp, LFwdTok: Integer;
begin
  Result := False;
  LUp := TargetAtToken(ANode);
  if (LUp <> ATok) and not FModel.DeclaredAfter(ASym, LUp) then
    Exit;
  if (sfCompletesForward in FModel.Symbols[ASym].Flags) and
     FModel.ForwardTokens.TryGetValue(ASym, LFwdTok) and (LFwdTok < ATok) then
    Exit;
  LUp := FTree.Nodes[ANode].Parent;
  for var LHop := 1 to 256 do
  begin
    if LUp = NIL_NODE then
      Exit;
    case KindOf(LUp) of
      // `index` and `default` read a constant expression; the accessors and
      // `stored` are member lookups (`stored` below: dcc is silent on some
      // names and says E2003 for others - not judged).
      nkPropSpec:
        Exit(FTree.NodeTextEquals(LUp, 'index') or
          FTree.NodeTextEquals(LUp, 'default'));
      nkMethodResolution:
        Exit;
      nkBlock:
        Exit;
      nkClassType, nkRecordType, nkInterfaceType, nkObjectType, nkHelperType:
        Exit(True);
    end;
    LUp := FTree.Nodes[LUp].Parent;
  end;
end;

function TPasSemaResolver.DeclaredAfter(ASym, ANode: Integer): Boolean;
var
  LDecl: Integer;
begin
  Result := False;
  if ASym = NIL_SYM then
    Exit;
  LDecl := FModel.Symbols[ASym].DeclNode;
  if LDecl = NIL_NODE then
    Exit;
  // The model's rule: an inline declaration is visible past its end.
  Result := FModel.DeclaredAfter(ASym, FTree.Nodes[ANode].FirstToken);
end;

{ A TYPE's type parameter - `T` of `TGen<T>`, in the type's declaration or
  in a method implementation's qualifier `TGen<T>.M` - as opposed to a
  generic METHOD's own (`M<U>`), which shares the implementation's scope.
  ident -> nkGenericParam -> nkGenericParams; in a routine header the
  parameters are a qualifier's when another name segment follows them. }
function TPasSemaResolver.IsTypeParamSym(ASym: Integer): Boolean;
var
  LScope, LDecl, LParams, LNext: Integer;
begin
  Result := False;
  if (ASym = NIL_SYM) or
     (FModel.Symbols[ASym].Kind <> skGenericParam) then
    Exit;
  LScope := FModel.Symbols[ASym].Scope;
  if (LScope = NIL_SCOPE) or
     (FModel.Scopes[LScope].Kind <> sckGenericParams) then
    Exit;
  if KindOf(FModel.Scopes[LScope].OwnerNode) <> nkRoutine then
    Exit(True);
  LDecl := FModel.Symbols[ASym].DeclNode;
  if (LDecl = NIL_NODE) or (FTree.Nodes[LDecl].Parent = NIL_NODE) then
    Exit;
  LParams := FTree.Nodes[FTree.Nodes[LDecl].Parent].Parent;
  if (LParams = NIL_NODE) or (KindOf(LParams) <> nkGenericParams) then
    Exit;
  LNext := NextSib(LParams);
  Result := (LNext <> NIL_NODE) and IsDeclName(LNext);
end;

{ ANode inside a property's ACCESSOR specifier - read, write, stored,
  implements: a MEMBER lookup, where the type's own members and its
  ancestors' come first (dcc64 37.0, local x-f53 P6: `property P: Integer
  read F` takes the field `F` past a unit variable `F` declared above the
  type). Not `index` or `default`, whose values are constant expressions
  read like the rest of the declaration (P9, P10: `index KX` and `default
  KX` are the unit's `KX = 10` above the type, not its own `KX = 1`). A method
  resolution clause (`function IFoo.M = GetPrice;`) is a member lookup
  too. }
function TPasSemaResolver.InAccessorSpecifier(ANode: Integer): Boolean;
var
  LCur, LTok: Integer;
begin
  Result := False;
  LCur := ANode;
  while LCur <> NIL_NODE do
  begin
    case KindOf(LCur) of
      nkPropSpec:
        begin
          LTok := FTree.Nodes[LCur].FirstToken;
          Exit(not FTree.Source.VisibleTextEquals(LTok, 'index') and
            not FTree.Source.VisibleTextEquals(LTok, 'default') and
            not FTree.Source.VisibleTextEquals(LTok, 'dispid'));
        end;
      nkMethodResolution:
        Exit(True);
      nkPropertyDecl, nkRoutine, nkClassType, nkRecordType, nkInterfaceType,
      nkObjectType, nkHelperType:
        Exit(False);
    end;
    LCur := FTree.Nodes[LCur].Parent;
  end;
end;

{ True when ASym, the declaration ANode was bound to by the scope walk, is
  one dcc ranks AFTER the unit's own declarations made above ANode - so a
  unit-level declaration of the name there wins (spec 3.3.2, step 5 and
  "Outside a routine body"; dcc64 37.0 probes, local x-f52 and x-f53):
  - a GENERIC TYPE's own type parameter, anywhere - in the type's
    declaration and in its method bodies: a unit-level `T = Int64` above
    `TGen<T>` makes `F: T` and a body's `var L: T` Int64s for TGen<Word>
    (F54). Not a generic METHOD's own parameter: `M<U>` keeps its `U`;
  - a member of the type being declared, or of a type it is nested in, in
    that DECLARATION - a field's type, a constant's value, a method's
    parameter, default and result types, a property's type: with a unit
    `TX = Int64` above TOuter, its `F: TX` is an Int64 although TOuter
    declares `TX = Byte` (F53). Not in a property's specifier, a member
    lookup; only for a type declared at unit level (a routine's local type
    was not probed);
  - the same heading repeated on a method's implementation (`procedure
    TOuter.P(A: TX)`) - a unit `TX` declared between TOuter and the
    implementation makes it differ from the declaration, E2037 (F53);
  - in a method of a NESTED type, an outer type's member, body and heading
    (F52).
  The type's own members still come first in a method BODY (step 3). }
function TPasSemaResolver.RanksAfterUnit(ANode, ASym: Integer): Boolean;
var
  LSymScope, LScope, LUp: Integer;
begin
  Result := False;
  LSymScope := FModel.Symbols[ASym].Scope;
  if LSymScope = NIL_SCOPE then
    Exit;
  case FModel.Scopes[LSymScope].Kind of
    sckGenericParams:
      Exit(IsTypeParamSym(ASym));
    sckStruct:
      if FModel.Scopes[LSymScope].StructSym = NIL_SYM then
        Exit;
  else
    Exit;
  end;
  LScope := FNodeScope[ANode];
  while (LScope <> NIL_SCOPE) and
        (FModel.Scopes[LScope].StructSym = NIL_SYM) do
    LScope := FModel.Scopes[LScope].Parent;
  if LScope = NIL_SCOPE then
    Exit;
  if FModel.Scopes[LScope].Kind = sckStruct then
  begin
    // A type's declaration: of a unit-level type, nested or not.
    LUp := LScope;
    while (LUp <> NIL_SCOPE) and
          (FModel.Scopes[LUp].Kind in [sckStruct, sckGenericParams]) do
      LUp := FModel.Scopes[LUp].Parent;
    Result := (LUp <> NIL_SCOPE) and
      (FModel.Scopes[LUp].Kind in [sckUnit, sckImplementation]) and
      not InAccessorSpecifier(ANode);
  end
  else if FModel.IsOuterStructHit(LScope, ASym) then
    Result := True
  else
    Result := (FModel.Scopes[LSymScope].StructSym =
      FModel.Scopes[LScope].StructSym) and FModel.InMethodHeading(ANode, LScope);
end;

{ The unit's own declaration of AKey made above ANode
  (TPasSemaModel.UnitDeclBefore) - of the generic arity ANode is written
  with when it is a type (16.1.2: a bare `TEnumerator` in TList<T> passes
  over the unit's `TEnumerator<T>`). NIL_SYM when there is none. }
function TPasSemaResolver.UnitDeclFirst(ANode: Integer;
  const AKey: TSemaKey): Integer;
var
  LWant: Integer;
begin
  Result := FModel.UnitDeclBefore(FNodeScope[ANode], AKey,
    FTree.Nodes[ANode].FirstToken);
  if (Result = NIL_SYM) or (FModel.Symbols[Result].Kind <> skType) then
    Exit;
  if IsBareTypeUse(ANode) then
    LWant := 0
  else
    LWant := GenericArityOfParamsNode(FTree.Nodes[ANode].Parent);
  while (Result <> NIL_SYM) and
        ((FModel.Symbols[Result].Kind <> skType) or
         (GenericArityOfSym(Result) <> LWant) or
         (DeclaredAfter(Result, ANode) and not FModel.ForwardVisibleAt(Result,
          FTree.Nodes[ANode].FirstToken))) do
    Result := FModel.Symbols[Result].NextOverload;
end;

// KIND of the visible token immediately after ANode's last token. Every
// consumer asks about a single punctuation token (':' ',' '.' '<'), and the
// kind answers that without materializing the text - this runs per declared
// name and per parameter, hundreds of thousands of times on a big closure.
// tkUnknown when there is no next token. Note the kinds keep the old string
// compares exact: ':=' is ONE token (tkAssign, never tkColon) and '..' is
// tkDotDot (never tkDot).
function TPasSemaResolver.SepKindAfter(ANode: Integer): TPasTokenKind;
var
  LNext: Integer;
begin
  LNext := FTree.Nodes[ANode].LastToken + 1;
  if (LNext >= 0) and (LNext <= High(FTree.Source.Visible)) then
    Result := FTree.Source.VisibleKind(LNext)
  else
    Result := tkUnknown;
end;

function TPasSemaResolver.IsDeclName(ANode: Integer): Boolean;
begin
  Result := nfName in FTree.Nodes[ANode].Flags;
end;

function TPasSemaResolver.FindChildKind(ANode: Integer;
  AKind: TPasNodeKind): Integer;
begin
  Result := FirstChild(ANode);
  while Result <> NIL_NODE do
  begin
    if KindOf(Result) = AKind then
      Exit;
    Result := NextSib(Result);
  end;
end;

// Total parameter NAME count of a routine's parameter list; -1 if the list is
// omitted (external / forward completion that doesn't repeat the params).
function TPasSemaResolver.CountImplParamNames(ARoutineNode: Integer): Integer;
var
  LParams: Integer;
begin
  LParams := FindChildKind(ARoutineNode, nkParams);
  if LParams = NIL_NODE then
    Exit(-1);
  // Attribute groups mid-list skipped: undercounting the names mismatches an
  // implementation against the wrong interface overload.
  Result := PasParamNameCount(FTree, LParams);
end;

// Parameter count of an already-collected routine symbol (its param scope).
function TPasSemaResolver.RoutineParamNameCount(ASym: Integer): Integer;
var
  LScope, LIdx: Integer;
  LSyms: TSemaSymList;
begin
  // Index loop, not for-in: runs per interface-head candidate when matching
  // impl routines to overload chains, and a for-in over TList allocates.
  Result := 0;
  LScope := FModel.Symbols[ASym].MemberScope;
  if LScope = NIL_SCOPE then
    Exit;
  LSyms := FModel.Scopes[LScope].Symbols;
  if LSyms.Count = 0 then
    Exit;
  for LIdx := 0 to LSyms.Count - 1 do
    if FModel.Symbols[LSyms[LIdx]].Kind = skParam then
      Inc(Result);
end;

{ The declaration an implementation header with no parameter list completes
  (`procedure TFoo.Bar;`, `procedure P;`): the routine AHead heads or - for an
  overloaded name - its overload without parameters. An overload's
  implementation repeats its parameter list, so a bare header can mean only
  that one (dcc64 37.0: a bare header of `M(A: Integer)` beside `M(B:
  string)` is E2037). The chain's head is merely whichever overload came
  first, and joining its parameter scope made them the body's: a local named
  like one was a false E2004 (RoutineHolds), 19 of them in the third-party
  trees. No overload without parameters leaves the head, as before. }
function TPasSemaResolver.BareHeaderTarget(AHead: Integer): Integer;
var
  LCand: Integer;
begin
  Result := AHead;
  if (AHead = NIL_SYM) or (FModel.Symbols[AHead].NextOverload = NIL_SYM) then
    Exit;
  LCand := AHead;
  while LCand <> NIL_SYM do
  begin
    if (FModel.Symbols[LCand].Kind = skRoutine) and
       (RoutineParamNameCount(LCand) = 0) then
      Exit(LCand);
    LCand := FModel.Symbols[LCand].NextOverload;
  end;
end;

// Whether the routine header ARoutineNode carries the directive AWord.
function TPasSemaResolver.HasDirective(ARoutineNode: Integer;
  const AWord: string): Boolean;
var
  LChild, LVis: Integer;
begin
  LChild := FirstChild(ARoutineNode);
  while LChild <> NIL_NODE do
  begin
    if KindOf(LChild) = nkDirective then
    begin
      LVis := FTree.Nodes[LChild].FirstToken;
      if (LVis >= 0) and (LVis <= High(FTree.Source.Visible)) and
         FTree.Source.VisibleTextEquals(LVis, AWord) then
        Exit(True);
    end;
    LChild := NextSib(LChild);
  end;
  Result := False;
end;

{ A parameter type's identity for pairing an implementation header with its
  declaration, as far as this unit can tell it. dcc pairs them by type
  IDENTITY, not spelling: `P(A: TMyCard)` with `TMyCard = Cardinal`
  completes `P(A: Cardinal)`, while `TMyCard = type Cardinal` makes it a new
  overload (dcc64 37.0, local/probe-b21). So a type name is followed through
  plain aliases (`T = U`, never `T = type U`) to the type it ends at - that
  type's symbol - and a name this unit cannot resolve (declared in another
  unit) stays its text, as does any other type expression (`array of T`). }
function TPasSemaResolver.SlotTypeKey(ATypeNode, AScope: Integer): string;
var
  LNode, LScope, LSym, LDecl, LHop, LFirst, LLast, LIdx: Integer;
begin
  LNode := ATypeNode;
  LScope := AScope;
  Result := '';
  for LHop := 1 to 16 do
  begin
    if KindOf(LNode) <> nkIdent then
      Break;
    LSym := FModel.Resolve(LScope, NodeKey(LNode));
    // A name this unit cannot resolve is declared in another unit: '~' marks
    // a key that may yet be the same type as another (CompletionOf).
    if LSym = NIL_SYM then
    begin
      Result := '~';
      Break;
    end;
    if FModel.Symbols[LSym].Kind = skBuiltinType then
      Exit('#' + IntToStr(LSym));
    if FModel.Symbols[LSym].Kind <> skType then
      Break;
    Result := '#' + IntToStr(LSym);
    // The aliased expression: the nkTypeDecl's child after the name and its
    // generic parameters (a type symbol keeps no TypeNode).
    LDecl := FModel.Symbols[LSym].DeclNode;
    if (LDecl = NIL_NODE) or (KindOf(LDecl) <> nkIdent) or
       (FTree.Nodes[LDecl].Parent = NIL_NODE) or
       (KindOf(FTree.Nodes[LDecl].Parent) <> nkTypeDecl) or
       (FTree.Nodes[FTree.Nodes[LDecl].Parent].Aux = 1) then
      Exit;
    LDecl := NextSib(LDecl);
    while (LDecl <> NIL_NODE) and (KindOf(LDecl) = nkGenericParams) do
      LDecl := NextSib(LDecl);
    if (LDecl = NIL_NODE) or (KindOf(LDecl) <> nkIdent) then
      Exit;
    LNode := LDecl;
    LScope := FModel.Symbols[LSym].Scope;
    Result := '';
  end;
  // The text of the type expression the walk stopped at, its visible tokens
  // with no separators (`array of string` is not `string`).
  LFirst := FTree.NodeLeftmostVis(LNode);
  LLast := FTree.Nodes[LNode].LastToken;
  if (LFirst < 0) or (LLast < LFirst) or
     (LLast > High(FTree.Source.Visible)) then
    Exit('?');
  for LIdx := LFirst to LLast do
    Result := Result + FTree.Source.VisibleText(LIdx);
  Result := PasFoldName(Result);
end;

// One key per parameter SLOT of a routine header (`A, B: Integer` is two):
// the mode (var / const / out: an implementation repeats it or is E2037;
// overloads never differ in it alone - the second declaration is E2037,
// dcc64 37.0) and the type's SlotTypeKey, '?' for an untyped parameter,
// joined by '|'. Nil for no list.
function TPasSemaResolver.ParamSlotKeys(ARoutineNode,
  AScope: Integer): TArray<string>;
var
  LParams, LParam, LChild, LNames, LI: Integer;
  LKey: string;
begin
  Result := nil;
  LParams := FindChildKind(ARoutineNode, nkParams);
  if LParams = NIL_NODE then
    Exit;
  LParam := FirstChild(LParams);
  while LParam <> NIL_NODE do
  begin
    if KindOf(LParam) = nkParam then
    begin
      LNames := 0;
      LChild := SkipAttr(FirstChild(LParam));
      while (LChild <> NIL_NODE) and IsDeclName(LChild) do
      begin
        Inc(LNames);
        LChild := SkipAttr(NextSib(LChild));
      end;
      if nfVar in FTree.Nodes[LParam].Flags then
        LKey := 'var|'
      else if nfConst in FTree.Nodes[LParam].Flags then
        LKey := 'const|'
      else if nfOut in FTree.Nodes[LParam].Flags then
        LKey := 'out|'
      else
        LKey := '|';
      if LChild <> NIL_NODE then
        LKey := LKey + SlotTypeKey(LChild, AScope)
      else
        LKey := LKey + '?';
      for LI := 1 to LNames do
        Result := Result + [LKey];
    end;
    LParam := NextSib(LParam);
  end;
end;

function TPasSemaResolver.IsCompleted(ASym: Integer): Boolean;
begin
  Result := (ASym >= 0) and (ASym <= High(FCompleted)) and FCompleted[ASym];
end;

{ The declaration the implementation header ANode (in AScope) completes, in
  the overload chain AHead heads, or NIL_SYM when it completes none and is a
  routine of its own. AForwardOnly: only a declaration marked `forward` (a
  same-scope chain); the interface's routines are forward by being there.

  dcc's rule (dcc64 37.0, local/probe-b21; spec 6.1.2, 6.3.1): a header with
  a parameter list completes the declaration whose parameters have the same
  modes and identical types (SlotTypeKey); with `overload` and no such
  declaration it is a NEW overload, which the implementation may add (6.3.1)
  - without the directive that is E2254, so a header without it always
  completes one. A header with no list completes the parameterless overload,
  or a declaration that is not overloaded; beside overloads with parameters
  only a header carrying `overload` is a new parameterless one. A
  declaration is completed once (IsCompleted).

  What this unit cannot see: a type declared in another unit is a name with
  no symbol here ('~' in its key), and System.SysUtils completes
  `StrLen(const Str: PAnsiChar); overload;` with `StrLen(const Str:
  MarshaledAString); overload;` - System's alias. So when nothing matches
  exactly, a declaration whose slots each equal the header's or are such a
  name on either side may be the one; among several, the one with the most
  slots alike, leaving out any a later header of the scope matches exactly
  (`StrLen(const Str: PWideChar)` is completed below it). A header without
  `overload` takes the best slot match regardless.

  The match used to be by parameter COUNT alone: an implementation-only
  overload of the interface's arity was swallowed by it (A3-02), a bare
  `overload` header became the completion of an overload with parameters
  (A3-03), and a same-scope `forward` was never looked up (E3-04). }
function TPasSemaResolver.CompletionOf(AHead, ANode, AScope: Integer;
  AForwardOnly: Boolean): Integer;
var
  LCand, LCount, LRoutines, LScore, LBestScore, LI: Integer;
  LKeys, LCandKeys: TArray<string>;
  LOverload, LTied: Boolean;

  function Eligible(ASym: Integer): Boolean;
  begin
    Result := (FModel.Symbols[ASym].Kind = skRoutine) and
      (FModel.Symbols[ASym].DeclNode <> NIL_NODE) and
      (not AForwardOnly or (sfForward in FModel.Symbols[ASym].Flags)) and
      not IsCompleted(ASym);
  end;

  function KeysOf(ASym: Integer): TArray<string>;
  begin
    Result := ParamSlotKeys(FTree.Nodes[FModel.Symbols[ASym].DeclNode].Parent,
      FModel.Symbols[ASym].Scope);
  end;

  function SameKeys(const A, B: TArray<string>): Boolean;
  var
    I: Integer;
  begin
    Result := Length(A) = Length(B);
    I := 0;
    while Result and (I <= High(A)) do
    begin
      Result := A[I] = B[I];
      Inc(I);
    end;
  end;

  // One slot of each: the same key, or the same mode and a type on either
  // side that this unit cannot see.
  function SlotMayMatch(const A, B: string): Boolean;
  var
    LA, LB: Integer;
  begin
    if A = B then
      Exit(True);
    LA := Pos('|', A);
    LB := Pos('|', B);
    Result := (Copy(A, 1, LA) = Copy(B, 1, LB)) and
      ((Copy(A, LA + 1, 1) = '~') or (Copy(B, LB + 1, 1) = '~'));
  end;

  // Whether a later unqualified header of the same name in ANode's section
  // matches ASym's declaration exactly - that header is its completion.
  function ClaimedLater(ASym: Integer; const ACandKeys: TArray<string>):
    Boolean;
  var
    LNext, LNameNode: Integer;
  begin
    Result := False;
    LNext := NextSib(ANode);
    while LNext <> NIL_NODE do
    begin
      if KindOf(LNext) = nkRoutine then
      begin
        LNameNode := SkipAttr(FirstChild(LNext));
        if (LNameNode <> NIL_NODE) and IsDeclName(LNameNode) and
           (KindOf(LNameNode) = nkIdent) and
           ((NextSib(LNameNode) = NIL_NODE) or
            not IsDeclName(NextSib(LNameNode))) and
           (NodeNameLower(LNameNode) = NodeNameLower(
             FModel.Symbols[ASym].DeclNode)) and
           SameKeys(ParamSlotKeys(LNext, AScope), ACandKeys) then
          Exit(True);
      end;
      LNext := NextSib(LNext);
    end;
  end;

begin
  Result := NIL_SYM;
  if (AHead = NIL_SYM) or (FModel.Symbols[AHead].Kind <> skRoutine) then
    Exit;
  // Every answer below is an Eligible declaration, or AHead's
  // BareHeaderTarget when AForwardOnly is off. With it on and no `forward`
  // in the chain - every overloaded method of a class body - there is none,
  // and the slot keys built for the header were the only work done (perf
  // audit 2026-10, C6).
  if AForwardOnly then
  begin
    LCand := AHead;
    while (LCand <> NIL_SYM) and not Eligible(LCand) do
      LCand := FModel.Symbols[LCand].NextOverload;
    if LCand = NIL_SYM then
      Exit;
  end;
  LOverload := HasDirective(ANode, 'overload');
  LCount := CountImplParamNames(ANode);
  if LCount < 0 then
  begin
    LRoutines := 0;
    LCand := AHead;
    while LCand <> NIL_SYM do
    begin
      if FModel.Symbols[LCand].Kind = skRoutine then
        Inc(LRoutines);
      if Eligible(LCand) and (RoutineParamNameCount(LCand) = 0) then
        Exit(LCand);
      LCand := FModel.Symbols[LCand].NextOverload;
    end;
    // The sole declaration, parameters and all (6.1.2) - unless the header
    // says `overload`: a bare header of a declaration with parameters is
    // E2037 then, so it can only be a new parameterless overload.
    if (LRoutines = 1) and Eligible(AHead) and not LOverload then
    begin
      // A declaration that says `overload` is not completed by a bare
      // header: the header is a new routine, E2254 (6.1.2; dcc64 37.0,
      // 2026-12-11: its body does not see the declaration's parameters,
      // and the declaration is still E2065 without a later completion).
      if (RoutineParamNameCount(AHead) > 0) and
         (FModel.Scopes[FModel.Symbols[AHead].Scope].Kind <> sckStruct) and
         HasDirective(FTree.Nodes[FModel.Symbols[AHead].DeclNode].Parent,
         'overload') then
        Exit(NIL_SYM);
      Exit(AHead);
    end;
    // Overloads with parameters only: a new parameterless overload when the
    // header says so; otherwise dcc's E2037 / E2254, and the head is linked
    // as before.
    if not LOverload and (not AForwardOnly or Eligible(AHead)) then
      Result := BareHeaderTarget(AHead);
    Exit;
  end;
  LKeys := ParamSlotKeys(ANode, AScope);
  LCand := AHead;
  while LCand <> NIL_SYM do
  begin
    if Eligible(LCand) and (RoutineParamNameCount(LCand) = LCount) and
       SameKeys(KeysOf(LCand), LKeys) then
      Exit(LCand);
    LCand := FModel.Symbols[LCand].NextOverload;
  end;
  // No exact match: the best slot match - for an `overload` header only
  // among declarations every slot of which may match.
  LBestScore := -1;
  LTied := False;
  LCand := AHead;
  while LCand <> NIL_SYM do
  begin
    if Eligible(LCand) and (RoutineParamNameCount(LCand) = LCount) then
    begin
      LCandKeys := KeysOf(LCand);
      LScore := 0;
      for LI := 0 to High(LKeys) do
        if LI > High(LCandKeys) then
          LScore := -1
        else if LScore >= 0 then
          if LKeys[LI] = LCandKeys[LI] then
            Inc(LScore)
          else if LOverload and not SlotMayMatch(LKeys[LI], LCandKeys[LI]) then
            LScore := -1;
      if (LScore >= 0) and LOverload and ClaimedLater(LCand, LCandKeys) then
        LScore := -1;
      if LScore > LBestScore then
      begin
        LBestScore := LScore;
        Result := LCand;
        LTied := False;
      end
      else if (LScore >= 0) and (LScore = LBestScore) then
        LTied := True;
    end;
    LCand := FModel.Symbols[LCand].NextOverload;
  end;
  // Two declarations as likely as each other: an `overload` header is left
  // a routine of its own rather than given either's identity.
  if LOverload and LTied then
    Result := NIL_SYM;
end;

procedure TPasSemaResolver.NodePos(ANode: Integer;
  out AFileId, ALine, ACol: Integer);
var
  LVis: TPasVisibleToken;
  LTok: Integer;
begin
  AFileId := 0; ALine := 0; ACol := 0;
  LTok := FTree.Nodes[ANode].FirstToken;
  if (LTok < 0) or (LTok > High(FTree.Source.Visible)) then
    Exit;
  LVis := FTree.Source.Visible[LTok];
  AFileId := LVis.FileId;
  FTree.Source.Files[LVis.FileId].OffsetToLineCol(
    FTree.Source.Files[LVis.FileId].Tokens[LVis.TokenIndex].Start, ALine, ACol);
end;

{ collect }

procedure TPasSemaResolver.MarkDeclName(ANode, ASym: Integer);
begin
  if ANode <> NIL_NODE then
  begin
    FIsDeclName[ANode] := True;
    FModel.RefMap[ANode] := ASym;
  end;
end;

procedure TPasSemaResolver.DeclareParamList(AParams, AScope: Integer);
var
  LParam: Integer;
begin
  FNodeScope[AParams] := AScope;
  LParam := FirstChild(AParams);
  while LParam <> NIL_NODE do
  begin
    if KindOf(LParam) = nkParam then
      DeclareNamesAndType(LParam, AScope, skParam);
    LParam := NextSib(LParam);
  end;
end;

procedure TPasSemaResolver.DeclareImplicitResult(AScope, ATypeNode: Integer);
var
  LRes: Integer;
begin
  LRes := FModel.FindLocal(AScope, 'result');
  if LRes = NIL_SYM then
  begin
    LRes := FModel.AddSymbol(AScope, skVar, 'Result', NIL_NODE, 'result');
    FModel.Symbols[LRes].TypeNode := ATypeNode;
    FModel.BindName(AScope, LRes);
  end;
end;

function TPasSemaResolver.RoutineNameNode(ANode: Integer): Integer;
var
  LChild: Integer;
begin
  Result := NIL_NODE;
  LChild := SkipAttr(FirstChild(ANode));
  while (LChild <> NIL_NODE) and IsDeclName(LChild) do
  begin
    if KindOf(LChild) = nkMissing then
      Exit(NIL_NODE);
    Result := LChild;
    LChild := NextSib(LChild);
    while (LChild <> NIL_NODE) and (KindOf(LChild) = nkGenericParams) do
      LChild := NextSib(LChild);
  end;
end;

function TPasSemaResolver.OwnGenericParams(ARoutine: Integer): Integer;
var
  LName: Integer;
begin
  Result := NIL_NODE;
  LName := RoutineNameNode(FModel.Scopes[ARoutine].OwnerNode);
  if LName <> NIL_NODE then
  begin
    LName := NextSib(LName);
    if (LName <> NIL_NODE) and (KindOf(LName) = nkGenericParams) then
      Result := LName;
  end;
end;

{ 3.1.3 (dcc64 37.0, probed 2026-11-13): an instance method has Self - a
  record's and a helper's, a constructor and a destructor too - and of the
  class methods only a non-static `class procedure` or `class function`; a
  `class ... static` one, a class constructor or destructor and a class
  operator do not. Only the declaration says `static`, so a class method's
  implementation is paired with it as the header binding pairs it
  (CompletionOf) - a header pairing with none is not known, and answers
  False, as a routine that is no method does. }
function TPasSemaResolver.MethodHasSelf(ARoutine: Integer): Boolean;
var
  LStruct, LNode, LName, LDecl: Integer;
begin
  LStruct := FModel.Scopes[ARoutine].StructSym;
  if LStruct = NIL_SYM then
    Exit(False);
  LNode := FModel.Scopes[ARoutine].OwnerNode;
  if FTree.Nodes[LNode].Aux <> 1 then
    Exit(True);
  LName := RoutineNameNode(LNode);
  if (LName = NIL_NODE) or
     (FModel.Symbols[LStruct].MemberScope = NIL_SCOPE) then
    Exit(False);
  LDecl := CompletionOf(FModel.FindLocal(FModel.Symbols[LStruct].MemberScope,
    NodeKey(LName)), LNode, FModel.Scopes[ARoutine].Parent, False);
  if LDecl = NIL_SYM then
    Exit(False);
  LNode := FTree.Nodes[FModel.Symbols[LDecl].DeclNode].Parent;
  Result := (FTree.Nodes[LNode].Aux = 1) and
    (FModel.RoutineHead(LDecl) in [rhProcedure, rhFunction]) and
    not HasDirective(LNode, 'static');
end;

{ 3.3.2 step 2: `Self` belongs to the block of a method that has one (and of
  every routine nested in it), so it comes before Self's members (step 3)
  and before the unit scope: a class's `property Self[Index: Integer]: T
  read GetItem; default;` does not hide it - `P(Self)` in a method of that
  class passes the instance, and `I := Self` for an I of the property's
  type is E2010 'T' and '<the class>' (dcc64 37.0, 2026-12-18). Only a
  `with` target's member outranks it (step 1): a `with` met on the way out
  leaves the binding as found, for CrossResolveWith to judge. A local or a
  parameter named Self is E2004 (3.3.1) and stays bound. }
function TPasSemaResolver.SelfHidesFound(AScope, ASym: Integer): Boolean;
var
  LCur, LOwn: Integer;
begin
  Result := False;
  LOwn := FModel.Symbols[ASym].Scope;
  if (LOwn <> NIL_SCOPE) and
     (FModel.Scopes[LOwn].Kind in [sckRoutine, sckBlock]) then
    Exit;
  LCur := AScope;
  for var LHop := 1 to 256 do
  begin
    if LCur = NIL_SCOPE then
      Exit;
    case FModel.Scopes[LCur].Kind of
      sckRoutine:
        if MethodHasSelf(LCur) then
          Exit(True);
      sckBlock, sckGenericParams:
        ;
    else
      Exit;
    end;
    LCur := FModel.Scopes[LCur].Parent;
  end;
end;

function TPasSemaResolver.HeldParam(ARoutine: Integer;
  const AKey: TSemaKey): Integer;
var
  LScope: PSemaScope;
  LIdx, LJoined: Integer;
begin
  Result := FModel.FindLocal(ARoutine, AKey);
  if (Result <> NIL_SYM) and (FModel.Symbols[Result].Kind = skParam) then
    Exit;
  // The joins read through the scope's pointer, not a TArray local (a
  // refcount pair and a finalization per call): the loop only looks up.
  LScope := FModel.Scopes[ARoutine];
  for LIdx := 0 to High(LScope.Additional) do
  begin
    LJoined := LScope.Additional[LIdx];
    if FModel.Scopes[LJoined].Kind = sckRoutine then
    begin
      Result := FModel.FindLocal(LJoined, AKey);
      if (Result <> NIL_SYM) and (FModel.Symbols[Result].Kind = skParam) then
        Exit;
    end;
  end;
  Result := NIL_SYM;
end;

{ 3.1.3, 17 (dcc64 37.0, probed 2026-11-13): a body declares the names its
  routine brings - the method's own type parameters, Self, Result - and a
  parameter already holding one is E2004, once per body: the first such
  parameter that is Self or a type parameter, in parameter order, else one
  named Result (`G<T>(T, Self: Integer)` reports T, `M<T>(Result, Self, T:
  Integer)` and `F(Result, Self: Integer)` Self), at AAnchor: a routine's first token after its heading (its first
  local declaration, or its `begin`), a literal's alike. A declaration
  without a body brings nothing; a class's own type parameter (`procedure
  TG<T>.M(T: Integer)`) is no clash. AResult: the routine is a function. }
procedure TPasSemaResolver.ReportHeldParam(ARoutine, AAnchor: Integer;
  AResult: Boolean);

  procedure Report(AParam: Integer);
  var
    LFileId, LLine, LCol: Integer;
  begin
    if FReported = nil then
      SetLength(FReported, Length(FTree.Nodes));
    if FReported[AAnchor] then
      Exit;
    FReported[AAnchor] := True;
    NodePos(AAnchor, LFileId, LLine, LCol);
    FModel.AddDiag(MakeDiag('E2004', Format(SE2004_IdentifierRedeclared,
      [NodeText(FModel.Symbols[AParam].DeclNode)]), AAnchor, LFileId, LLine,
      LCol));
  end;

var
  LFirst: Integer;

  // AParam, if it comes before the first one taken so far.
  procedure Take(AParam: Integer);
  begin
    if (AParam <> NIL_SYM) and ((LFirst = NIL_SYM) or
       (FModel.Symbols[AParam].DeclNode < FModel.Symbols[LFirst].DeclNode)) then
      LFirst := AParam;
  end;

var
  LGen, LParam, LName: Integer;
begin
  if AAnchor = NIL_NODE then
    Exit;
  LFirst := NIL_SYM;
  LGen := OwnGenericParams(ARoutine);
  if LGen <> NIL_NODE then
  begin
    // ident -> nkGenericParam -> nkGenericParams
    LParam := FirstChild(LGen);
    while LParam <> NIL_NODE do
    begin
      LName := FirstChild(LParam);
      while LName <> NIL_NODE do
      begin
        if KindOf(LName) = nkIdent then
          Take(HeldParam(ARoutine, NodeKey(LName)));
        LName := NextSib(LName);
      end;
      LParam := NextSib(LParam);
    end;
  end;
  LParam := HeldParam(ARoutine, SemaKey('self'));
  if (LParam <> NIL_SYM) and MethodHasSelf(ARoutine) then
    Take(LParam);
  if (LFirst = NIL_SYM) and AResult then
    LFirst := HeldParam(ARoutine, SemaKey('result'));
  if LFirst <> NIL_SYM then
    Report(LFirst);
end;

{ 11.1.1 (dcc64 37.0, spec audit g4 CFwd, local/probe-park/sa4-classes fwd
  W1-W3): a forward class or interface still open at the end of its `type`
  section - never completed, or completed in a later section (an E2004 of
  its own, CollectTypeDecl) - is `E2086 Type 'TA' is not yet completely
  defined` at the forward, a nested type named with the types around it
  (`TOuter.TIn`). }
procedure TPasSemaResolver.ReportOpenForwards(ASection: Integer);
var
  LIdx, LKeep, LSym, LName, LScope, LFileId, LLine, LCol: Integer;
  LText: string;
begin
  LKeep := 0;
  LIdx := 0;
  while LIdx < FForwardCount do
  begin
    LSym := FForwards[LIdx];
    LName := FForwards[LIdx + 1];
    LScope := FForwards[LIdx + 2];
    if FTree.Nodes[FTree.Nodes[LName].Parent].Parent <> ASection then
    begin
      FForwards[LKeep] := LSym;
      FForwards[LKeep + 1] := LName;
      FForwards[LKeep + 2] := LScope;
      Inc(LKeep, 3);
    end
    else if (FModel.Symbols[LSym].DeclNode = LName) and
            IsForwardTypeSym(LSym) then
    begin
      LText := NodeText(LName);
      while (LScope <> NIL_SCOPE) and
            (FModel.Scopes[LScope].Kind = sckStruct) and
            (FModel.Scopes[LScope].StructSym <> NIL_SYM) and
            (FModel.Symbols[FModel.Scopes[LScope].StructSym].DeclNode <>
             NIL_NODE) do
      begin
        LText := NodeText(FModel.Symbols[FModel.Scopes[LScope].StructSym].
          DeclNode) + '.' + LText;
        LScope := FModel.Scopes[LScope].Parent;
      end;
      NodePos(LName, LFileId, LLine, LCol);
      FModel.AddDiag(MakeDiag('E2086', Format(SE2086_NotCompletelyDefined,
        [LText]), LName, LFileId, LLine, LCol));
    end;
    Inc(LIdx, 3);
  end;
  FForwardCount := LKeep;
end;

{ Whether a routine heading writes a result type: a child that is none of
  its names, generic parameters, parameter list, directives and body. }
function TPasSemaResolver.HasResultType(ARoutine: Integer): Boolean;
var
  LKid: Integer;
begin
  LKid := FTree.Nodes[ARoutine].FirstChild;
  while LKid <> NIL_NODE do
  begin
    if not (nfName in FTree.Nodes[LKid].Flags) and
       not (FTree.Nodes[LKid].Kind in [nkParams, nkGenericParams, nkDirective,
       nkRoutineBody, nkAttrGroup, nkAttribute]) then
      Exit(True);
    LKid := FTree.Nodes[LKid].NextSibling;
  end;
  Result := False;
end;

{ 6.1 / 11.1.3 (dcc64 37.0, 2026-12-11): a `procedure X.M` header reads
  X.M as a method's only when X names a struct type of this unit visible
  where the header stands, at its written arity: otherwise `procedure X` is
  a plain procedure and the `.` is `E2029 ';' expected but '.' found` -
  an undeclared X, another unit's type (`procedure TObject.Foo`), a type
  nested in a class (`procedure TInner.M` for `TOuter.TInner`), a generic
  written without its parameters (`procedure TG.M` for `TG<T>`). Only for
  the word `procedure` (a `function` is E2023, `class procedure` and a
  constructor E2003, a name of another kind E2004 - the module's own name
  or a used unit's among them) and only where the `.` directly follows the
  name, with no unread include before the header. }
procedure TPasSemaResolver.CheckImplQualifier(ANode, AScope, AFirst,
  AArity: Integer);
var
  LCand, LTok, LFileId, LLine, LCol, LIdx: Integer;
  LVis: TPasVisibleToken;
  LName: string;

  function NamesUnit(const AUnitLower: string): Boolean;
  begin
    Result := (AUnitLower = LName) or
      AUnitLower.StartsWith(LName + '.');
  end;

begin
  LTok := FTree.Nodes[ANode].FirstToken;
  if (LTok < 1) or (LTok > High(FTree.Source.Visible)) or
     (LTok >= FEnumsUncertainFrom) or
     (FTree.Source.VisibleKind(LTok) <> tkProcedure) or
     (FTree.Source.VisibleKind(LTok - 1) = tkClass) then
    Exit;
  LName := NodeNameLower(AFirst);
  if NamesUnit(FModel.UnitNameLower) then
    Exit;
  for LIdx := 0 to High(FModel.UsesList) do
    if NamesUnit(PasFoldName(FModel.UsesList[LIdx].NameFull)) then
      Exit;
  LTok := FTree.Nodes[AFirst].LastToken + 1;
  if (LTok > High(FTree.Source.Visible)) or
     (FTree.Source.VisibleKind(LTok) <> tkDot) then
    Exit;
  LCand := FModel.Resolve(AScope, NodeKey(AFirst));
  if LCand <> NIL_SYM then
  begin
    if (FModel.Symbols[LCand].Kind <> skType) or (AArity <> 0) or
       (GenericArityOfSym(LCand) = 0) or
       (ArityOnChain(FModel.Symbols[LCand].NextOverload, 0) <> NIL_SYM) then
      Exit;
  end;
  LVis := FTree.Source.Visible[LTok];
  LFileId := LVis.FileId;
  FTree.Source.Files[LVis.FileId].OffsetToLineCol(
    FTree.Source.Files[LVis.FileId].Tokens[LVis.TokenIndex].Start, LLine, LCol);
  FModel.AddDiag(MakeDiag('E2029', Format(SE2029_Expected, ['''' + ';' + '''',
    '''' + '.' + '''']), AFirst, LFileId, LLine, LCol));
end;

procedure TPasSemaResolver.ReportNoResultType(ANameNode: Integer);
var
  LFileId, LLine, LCol: Integer;
begin
  NodePos(ANameNode, LFileId, LLine, LCol);
  FModel.AddDiag(MakeDiag('E2023', 'E2023 Function needs result type',
    ANameNode, LFileId, LLine, LCol));
end;

// ResolveNode's E2086: ANode names ASym, a forward completed below it.
procedure TPasSemaResolver.ReportNotCompletelyDefined(ANode, ASym: Integer);
var
  LFileId, LLine, LCol: Integer;
begin
  NodePos(ANode, LFileId, LLine, LCol);
  FModel.AddDiag(MakeDiag('E2086', Format(SE2086_NotCompletelyDefined,
    [NodeText(FModel.Symbols[ASym].DeclNode)]), ANode, LFileId, LLine, LCol));
end;

{ A type that names ITSELF where its definition needs it complete is `E2086
  Type 'T' is not yet completely defined` at the name: the target of an
  alias (`TI = TI` with no outer TI, 2.5.1), the ancestor of a class, an
  interface or an object (`TA = class(TA)`, 12.1.1, 14.1.1), the type of a
  record's field (`T = record Y: T; end`, 9.1.1) and the element of an array
  (`TA = array of TA`, 8.2.1). A pointer `^T` and a dynamic array of the
  record (`Kids: array of TR`) are no such use. Told by the binding: the
  name bound to the type being declared. Read for a type of the module's
  own sections (a nested type prints its outer path) that is not generic.
  dcc64 37.0, 2026-11-29 / 2026-12-02. }
procedure TPasSemaResolver.CheckSelfTypeRefs;
var
  LSym, LName, LDef, LKid, LType, LScope: Integer;

  procedure Check(ANode: Integer);
  begin
    if (ANode <> NIL_NODE) and (KindOf(ANode) = nkIdent) and
       (ANode <= High(FModel.RefMap)) and (FModel.RefMap[ANode] = LSym) and
       not FModel.HasDiagAt(ANode) then
      ReportNotCompletelyDefined(ANode, LSym);
  end;

begin
  for LSym := 0 to FModel.SymCount - 1 do
  begin
    if FModel.Symbols[LSym].Kind <> skType then
      Continue;
    LName := FModel.Symbols[LSym].DeclNode;
    LScope := FModel.Symbols[LSym].Scope;
    if (LName = NIL_NODE) or (KindOf(LName) <> nkIdent) or
       (FTree.Nodes[LName].Parent = NIL_NODE) or
       (KindOf(FTree.Nodes[LName].Parent) <> nkTypeDecl) or
       (sfGeneric in FModel.Symbols[LSym].Flags) or
       (LScope = NIL_SCOPE) or
       not (FModel.Scopes[LScope].Kind in [sckUnit, sckImplementation]) then
      Continue;
    LDef := NextSib(LName);
    if LDef = NIL_NODE then
      Continue;
    case KindOf(LDef) of
      nkIdent:
        Check(LDef);
      nkClassType, nkInterfaceType, nkObjectType:
        Check(FirstChild(LDef));
      nkArrayType:
        if FTree.Nodes[LDef].Aux <> 1 then
          Check(FTree.LastChild(LDef));
      nkRecordType:
        begin
          LKid := FirstChild(LDef);
          while LKid <> NIL_NODE do
          begin
            if KindOf(LKid) = nkVarDecl then
            begin
              LType := SkipAttr(FirstChild(LKid));
              while (LType <> NIL_NODE) and IsDeclName(LType) do
                LType := NextSib(LType);
              Check(LType);
            end;
            LKid := NextSib(LKid);
          end;
        end;
    end;
  end;
end;

procedure TPasSemaResolver.ReportRedeclared(ADeclNode: Integer);
var
  LFileId, LLine, LCol, LDecl, LType, LTok: Integer;
  LVis: TPasVisibleToken;
begin
  // dcc reports a declaration once however many names it clashes with, and
  // the checks overlap: a duplicate enum value is both a same-scope clash
  // and a second value in the scope the two count in.
  if FReported = nil then
    SetLength(FReported, Length(FTree.Nodes));
  if FReported[ADeclNode] then
    Exit;
  // A field on a line after a variant part (9.1.3) is a branch label for
  // dcc, which declares nothing: a tag or branch field of its name is no
  // clash (dcc64 37.0, local/probe-park/sa7-rvar V8-V10).
  if PasStrayVariantBranch(FTree, FTree.Nodes[ADeclNode].Parent) then
    Exit;
  FReported[ADeclNode] := True;
  NodePos(ADeclNode, LFileId, LLine, LCol);
  // A type is reported where dcc knows the declaration for a second one: at
  // the token after its `=` - after a class's, object's or interface's head
  // word, which dcc reads past to tell a forward from a body (11.1.1; dcc64
  // 37.0, local/probe-park/sa4-classes fwd W6, spec audit g4 CFwd).
  LDecl := FTree.Nodes[ADeclNode].Parent;
  if (LDecl <> NIL_NODE) and (KindOf(LDecl) = nkTypeDecl) then
  begin
    LType := NextSib(ADeclNode);
    while (LType <> NIL_NODE) and
          (KindOf(LType) in [nkGenericParams, nkAttrGroup]) do
      LType := NextSib(LType);
    if LType <> NIL_NODE then
    begin
      LTok := FTree.Nodes[LType].FirstToken;
      if KindOf(LType) in [nkClassType, nkObjectType, nkInterfaceType,
         nkHelperType] then
        Inc(LTok);
      if (LTok >= 0) and (LTok <= High(FTree.Source.Visible)) then
      begin
        LVis := FTree.Source.Visible[LTok];
        LFileId := LVis.FileId;
        FTree.Source.Files[LVis.FileId].OffsetToLineCol(
          FTree.Source.Files[LVis.FileId].Tokens[LVis.TokenIndex].Start,
          LLine, LCol);
      end;
    end;
  end;
  // A generic class's or interface's name carries its arity (`TA`1`), a
  // record's does not (16.1.2; dcc64 37.0, 2026-12-02).
  var LText := NodeText(ADeclNode);
  if (LDecl <> NIL_NODE) and (KindOf(LDecl) = nkTypeDecl) and
     ((FindChildKind(LDecl, nkClassType) <> NIL_NODE) or
      (FindChildKind(LDecl, nkInterfaceType) <> NIL_NODE)) and
     (FindChildKind(LDecl, nkGenericParams) <> NIL_NODE) then
    LText := LText + '`' + IntToStr(GenericArityOfParamsNode(
      FindChildKind(LDecl, nkGenericParams)));
  FModel.AddDiag(MakeDiag('E2004',
    Format(SE2004_IdentifierRedeclared, [LText]), ADeclNode,
    LFileId, LLine, LCol));
end;

function TPasSemaResolver.GenericListText(AGen: Integer): string;
var
  LTok: Integer;
begin
  Result := '';
  for LTok := FTree.Nodes[AGen].FirstToken to FTree.Nodes[AGen].LastToken do
    Result := Result + FTree.Source.VisibleText(LTok);
  if (Result = '') or (Result[1] <> '<') then
    Result := '<' + Result + '>';
end;

{ Where the blocks of a statement part lead up to - Collect's nkBlock case
  opens each as a child of the scope around it: the implementation scope from
  the initialization section, the finalization section and a program's or
  library's main block, a routine's own scope from its body - a named
  routine's or an anonymous method's. Collect-time only: the with pass later
  slots a scope of its own in between. }
function TPasSemaResolver.BodyScope(AScope: Integer): Integer;
begin
  Result := AScope;
  while (Result <> NIL_SCOPE) and (FModel.Scopes[Result].Kind = sckBlock) do
    Result := FModel.Scopes[Result].Parent;
end;

{ 1.1.2: a module whose name is ONE identifier declares that name in its own
  global scope, so a declaration spelled like it - in any case, with or
  without `&` - is E2004 (dcc64 37.0, probed 2026-09-27). No same-scope clash
  can catch it: the name is never a symbol, CollectRoot leaves it scopeless.

  Reported: whatever lands in the interface or the implementation scope - a
  var, threadvar, const, resourcestring, label, non-generic type or routine -
  and an inline var, const or `for var` counter at any depth of the
  initialization section or of a program's or library's main block, the
  module's own body to dcc. Every header reports: an overload, a forward and
  its body, an interface routine and its implementation, a forward class and
  its completion - so CollectRoutine and CollectTypeDecl ask again for the
  headers that reuse a symbol instead of declaring one. An unscoped enum's
  value counts as declared outside every type enclosing the enum, and
  CollectEnum passes that scope.

  Silent, because each of these compiles:
  - a nested scope: a routine's locals (inline ones too) and parameters, a
    field, method or property, a generic parameter, an anonymous method's
    parameters and locals even in the initialization section, and an `on E:
    T do` variable (added without DeclareSym);
  - the finalization section's inline vars, unlike the initialization's;
  - a generic type (`type U<T> = class end;` in unit U) - its declared name
    carries its arity;
  - a uses entry whose last segment is the module's name (`unit A; uses
    NS.A;`). The other side of 1.2.1: a declaration may hide a USED unit's
    name (DeclareSym's skUnitRef branch), never its own module's;
  - anything in a module with a DOTTED name, which is no single identifier -
    FOwnName is '' there.

  The name test comes first: DeclareSym asks once per declared symbol, and
  nearly every name fails it at the length compare. }
function TPasSemaResolver.RedeclaresOwnName(AScope: Integer;
  AKind: TSemaSymbolKind; ADeclNode: Integer; const AKey: TSemaKey): Boolean;
begin
  if (FOwnName = '') or not SemaKeyEquals(FOwnName, AKey) or
     (AKind = skUnitRef) then
    Exit(False);
  if (AKind = skType) and
     (GenericArityOfDecl(FTree.Nodes[ADeclNode].Parent) > 0) then
    Exit(False);
  if AScope = FIntf then
    Exit(True);
  if FInFinalization then
    Exit(False);
  // The implementation scope itself, or a block of the initialization section
  // or of a main block - never one of a routine's, named or anonymous.
  Result := BodyScope(AScope) = FImpl;
end;

{ 2.2.4: an unscoped enum's values are declared where the enum counts as
  declared - past every type enclosing it, CollectEnum's LOwnScope - and
  there they clash like any other name (dcc64 37.0, probed 2026-09-27): with
  a declaration of the same name before or after, in either section of a
  unit, and with another enum's value. Resolution reaches them through the
  enum scope joined in, which no clash lookup reads (FindLocal), so this
  index holds them for the checks alone. }
function TPasSemaResolver.HoldsEnumValue(AScope: Integer;
  const AKey: TSemaKey): Boolean;
begin
  Result := (AScope >= 0) and (AScope < Length(FEnumAt)) and
    (FEnumAt[AScope] > 0) and
    (FEnumValues[FEnumAt[AScope] - 1].Find(AKey, FModel.Symbols) <> NIL_SYM);
end;

{ The scope AScope joins for its unscoped enums' values - created and
  joined at the first one. One join per target, not one per enum (audit
  C1-07): every enum was its own Additional entry, searched before System,
  so a lookup miss walked one scope per enum of the unit (68 in a large VCL
  unit) and again per used unit. Each enum keeps its own scope as its
  MemberScope (TEnum.Value, the clash checks); its values are bound here as
  well, the later over the earlier - the order the per-enum joins were
  searched in (the last joined first). }
function TPasSemaResolver.EnumAggregate(AScope: Integer): Integer;
begin
  if AScope >= Length(FEnumAggAt) then
    SetLength(FEnumAggAt, FModel.Scopes.Count);
  if FEnumAggAt[AScope] = 0 then
  begin
    Result := FModel.AddScope(sckEnum, AScope, NIL_NODE);
    FModel.JoinScope(AScope, Result);
    FEnumAggAt[AScope] := Result + 1;
  end
  else
    Result := FEnumAggAt[AScope] - 1;
end;

procedure TPasSemaResolver.AddEnumValue(AScope, ASym: Integer);
begin
  if AScope >= Length(FEnumAt) then
    SetLength(FEnumAt, FModel.Scopes.Count);
  if FEnumAt[AScope] = 0 then
  begin
    SetLength(FEnumValues, Length(FEnumValues) + 1);
    FEnumAt[AScope] := Length(FEnumValues);
  end;
  FEnumValues[FEnumAt[AScope] - 1].AddOrSet(
    PasNameHash(FModel.Symbols[ASym].NameLower), ASym, FModel.Symbols);
end;

{ For the clashes beyond a declaration's own scope (RedeclaresBodyName,
  RoutineHolds, CollectEnum): whether AScope's own names - FindLocal, its
  joins unread - or the unscoped enum values that count in it
  (HoldsEnumValue) hold one a declaration may not take. Every kind does but
  two: a used unit's name, which a declaration may hide (1.2.1, DeclareSym's
  skUnitRef branch), and a generic type's, whose declared name carries its
  arity - `type G<T> = class end;` and `var G := 1` in the initialization
  section compile together (dcc64 37.0). A type's other arities are on its
  chain (CollectTypeDecl). }
function TPasSemaResolver.HoldsName(AScope: Integer;
  const AKey: TSemaKey): Boolean;
var
  LSym, LDepth: Integer;
begin
  LSym := FModel.FindLocal(AScope, AKey);
  for LDepth := 1 to 64 do
  begin
    if LSym = NIL_SYM then
      Break;
    case FModel.Symbols[LSym].Kind of
      skUnitRef:
        ;
      skType:
        if not (sfGeneric in FModel.Symbols[LSym].Flags) then
          Exit(True);
    else
      Exit(True);
    end;
    LSym := FModel.Symbols[LSym].NextOverload;
  end;
  Result := HoldsEnumValue(AScope, AKey);
end;

{ The names a routine's body holds beyond its scope's own (HoldsName), each
  E2004 for a local or an inline declaration there (dcc64 37.0, probed
  2026-09-27):
  - the declaration's parameters and Result, which an implementation header
    that omits them reaches through the declaration's own parameter scope -
    CollectRoutine joins it in. The struct's member scope is joined too and
    is not the body's: a local may hide a field;
  - Self, where the method has one (MethodHasSelf: an instance method, a
    non-static class procedure or function);
  - the method's own type parameters, not its class's: `procedure TC.M<T>;
    begin var T := 1; end;` is E2004, the same in `procedure TG<T>.M;`
    compiles. The two share the scope CollectRoutine opens between the
    routine and its parent; OwnGenericParams tells them apart. }
function TPasSemaResolver.RoutineHolds(ARoutine: Integer;
  const AKey: TSemaKey): Boolean;
var
  LScope: PSemaScope;
  LIdx, LJoined, LGen, LSym, LOwn: Integer;
begin
  // The joins read through the scope's pointer, as HeldParam reads them:
  // HoldsName only looks up, so no scope is added while it is held.
  LScope := FModel.Scopes[ARoutine];
  for LIdx := 0 to High(LScope.Additional) do
  begin
    LJoined := LScope.Additional[LIdx];
    if (FModel.Scopes[LJoined].Kind = sckRoutine) and
       HoldsName(LJoined, AKey) then
      Exit(True);
  end;
  if SemaKeyEquals('self', AKey) and MethodHasSelf(ARoutine) then
    Exit(True);
  LGen := FModel.Scopes[ARoutine].Parent;
  if (LGen <> NIL_SCOPE) and (FModel.Scopes[LGen].Kind = sckGenericParams) and
     (FModel.Scopes[LGen].OwnerNode = FModel.Scopes[ARoutine].OwnerNode) then
  begin
    LSym := FModel.FindLocal(LGen, AKey);
    if (LSym <> NIL_SYM) and (FModel.Symbols[LSym].Kind = skGenericParam) then
    begin
      LOwn := OwnGenericParams(ARoutine);
      // ident -> nkGenericParam -> nkGenericParams
      Exit((LOwn <> NIL_NODE) and (FTree.Nodes[FTree.Nodes[
        FModel.Symbols[LSym].DeclNode].Parent].Parent = LOwn));
    end;
  end;
  Result := False;
end;

{ 3.1.3: an inline var, const or `for var` counter may not take a name its
  body already holds - dcc64 37.0 reports E2004 (probed 2026-09-27) where the
  block rule alone would let it hide the outer name. At any block depth a
  body holds the names of its enclosing blocks - an inline declaration above,
  a `for var` counter, an `on E: T do` variable - and the names of its owner:
  - a routine's body, named or anonymous: the routine scope's own names -
    parameters, locals, nested routines, labels, a function's Result - and
    those RoutineHolds adds;
  - the module's own body - the initialization section, the legacy `begin`
    form too, and a program's or library's main block: every name of the
    module, the interface's and the implementation's; the initialization
    section is a block of the implementation scope, so the walk reaches it.
  The finalization section is a body of its own: only its enclosing blocks
  count there, so its inline vars may take any module-level name, the
  initialization's included.

  Silent, because each compiles: a used unit's name and a generic type's
  (HoldsName), a name of an earlier sibling block - out of scope, and never
  on the walk up - and anything of an enclosing body: a routine's inline var
  may hide a global or a field, a nested routine's or an anonymous method's
  its outer routine's names, a routine's own name its body's declarations.

  DeclareSym asks only once the declaring scope itself had no clash, so a
  declaration reports one E2004. }
function TPasSemaResolver.RedeclaresBodyName(AScope, ADeclNode: Integer;
  const AKey: TSemaKey): Boolean;
var
  LDecl, LBody, LScope: Integer;
begin
  LDecl := FTree.Nodes[ADeclNode].Parent;
  if (LDecl = NIL_NODE) or
     not (KindOf(LDecl) in [nkInlineVar, nkInlineConst]) then
    Exit(False);
  LBody := BodyScope(AScope);
  if (LBody = NIL_SCOPE) or ((LBody <> FImpl) and
     (FModel.Scopes[LBody].Kind <> sckRoutine)) then
    Exit(False);
  // The enclosing blocks, up to the body's owner.
  LScope := AScope;
  while FModel.Scopes[LScope].Kind = sckBlock do
  begin
    LScope := FModel.Scopes[LScope].Parent;
    if (FModel.Scopes[LScope].Kind = sckBlock) and HoldsName(LScope, AKey) then
      Exit(True);
  end;
  if LBody <> FImpl then
    // A routine's body block always opens a scope of its own for an inline
    // declaration (DeclaresInOwnScope), so AScope is never LBody itself.
    Exit(HoldsName(LBody, AKey) or RoutineHolds(LBody, AKey));
  if FInFinalization then
    Exit(False);
  Result := ((AScope <> FImpl) and HoldsName(FImpl, AKey)) or
    HoldsName(FIntf, AKey);
end;

{ 1.1.2: a unit's two sections are one scope for its own names - an
  implementation-section declaration that takes an interface name is E2004
  (dcc64 37.0, probed 2026-09-27): `interface var G: Integer; implementation
  var G: Integer;`, and so for a const, type, label, routine or enum value
  (CollectEnum asks for those) against an interface declaration or enum
  value (HoldsName) - but for three kinds of pair:
  - a used unit's name on either side: an interface one may be hidden
    (1.2.1), and `implementation uses B` beside an interface `var B`
    compiles;
  - two routines: the implementation of an interface routine, or an
    overload the implementation adds - dcc words their mismatches as E2037
    and E2267, never E2004;
  - two types of different arity, generic on either side; a generic type
    of the same arity clashes. }
function TPasSemaResolver.InterfaceHolds(AKind: TSemaSymbolKind;
  ADeclNode: Integer; const AKey: TSemaKey): Boolean;
var
  LSym, LArity: Integer;
begin
  if AKind = skUnitRef then
    Exit(False);
  LSym := FModel.FindLocal(FIntf, AKey);
  if (AKind = skRoutine) and (LSym <> NIL_SYM) and
     (FModel.Symbols[LSym].Kind = skRoutine) then
    Exit(False);
  LArity := 0;
  if AKind = skType then
    LArity := GenericArityOfDecl(FTree.Nodes[ADeclNode].Parent);
  if LArity = 0 then
    Exit(HoldsName(FIntf, AKey));
  // A generic type clashes only with a type of its own arity - the chain
  // holds a name's arities (CollectTypeDecl).
  Result := ArityOnChain(LSym, LArity) <> NIL_SYM;
end;

{ A declaration its own scope has no clash for, but that takes a name dcc64
  37.0 counts there all the same (probed 2026-09-27):
  - in the implementation section, an interface name (InterfaceHolds);
  - an unscoped enum's value declared before it and counting in its scope
    (HoldsEnumValue) - `type TE = (G, H); var G: Integer;`, a nested type's
    enum included. Not for a generic type, whose name carries its arity; the
    other order, the value after the name, is CollectEnum's;
  - in a routine's scope, a local - var, const, type, label, nested routine -
    named like one of those RoutineHolds lists. `procedure TC.M; var G:
    Integer;` completing a declared `procedure M(G: Integer);` is E2004, and
    so are `var Self` in a method and `var T` in `procedure TC.M<T>;`. A
    parameter is left out: a parameter named Self or like the method's own
    type parameter is E2004 too, reported once at the body's begin, and that
    is not modelled. }
function TPasSemaResolver.RedeclaresOuterName(AScope: Integer;
  AKind: TSemaSymbolKind; ADeclNode: Integer; const AKey: TSemaKey): Boolean;
begin
  if (AScope = FImpl) and InterfaceHolds(AKind, ADeclNode, AKey) then
    Exit(True);
  if HoldsEnumValue(AScope, AKey) and not ((AKind = skType) and
     (GenericArityOfDecl(FTree.Nodes[ADeclNode].Parent) > 0)) then
    Exit(True);
  Result := (AKind <> skParam) and
    (FModel.Scopes[AScope].Kind = sckRoutine) and RoutineHolds(AScope, AKey);
end;

// Does the property whose name is ANameNode say `default;` - the array
// property's mark, not a `default <value>` (13.1.4)?
function TPasSemaResolver.PropertyMarkedDefault(ANameNode: Integer): Boolean;
var
  LKid: Integer;
begin
  Result := False;
  if (ANameNode = NIL_NODE) or (FTree.Nodes[ANameNode].Parent = NIL_NODE) or
     (KindOf(FTree.Nodes[ANameNode].Parent) <> nkPropertyDecl) then
    Exit(True);   // not read: no verdict
  LKid := FirstChild(FTree.Nodes[ANameNode].Parent);
  while LKid <> NIL_NODE do
  begin
    if (KindOf(LKid) = nkPropSpec) and FTree.NodeTextEquals(LKid, 'default') and
       (FirstChild(LKid) = NIL_NODE) then
      Exit(True);
    LKid := NextSib(LKid);
  end;
end;

function TPasSemaResolver.DeclareSym(AScope: Integer; AKind: TSemaSymbolKind;
  ADeclNode: Integer; AOverloadOnClash: Boolean): Integer;
begin
  // One key off the token for both the clash lookup and the symbol's stored
  // key - this runs per declared symbol, and a spelling the unit already
  // declared costs no string at all (AddSymbol's pool takes the slice).
  Result := DeclareSymKeyed(AScope, AKind, ADeclNode, NodeKey(ADeclNode),
    AOverloadOnClash);
end;

function TPasSemaResolver.DeclareSymKeyed(AScope: Integer;
  AKind: TSemaSymbolKind; ADeclNode: Integer; const AKey: TSemaKey;
  AOverloadOnClash: Boolean): Integer;
var
  LExisting, LTail: Integer;
  LOwnName: Boolean;
begin
  // One E2004 per declaration: when it redeclares the module's name, a
  // same-scope clash below adds nothing.
  LOwnName := RedeclaresOwnName(AScope, AKind, ADeclNode, AKey);
  if LOwnName then
    ReportRedeclared(ADeclNode);
  LExisting := FModel.FindLocal(AScope, AKey);
  Result := FModel.AddSymbol(AScope, AKind, ADeclNode, ADeclNode, AKey);
  if (AKind = skRoutine) and (FModel.RoutineHead(Result) = rhOperator) then
    // A `class operator` name is not a member name (9.3.1), and no name ever
    // means the operator - not a member access (`R.Negative(A)` is E2003)
    // and not a bare name in the record's own methods either: `Round(V)`,
    // `Inc(I)` there call System's (local/probe-b34 P1), where binding the
    // name made them the record's operators (audit A3-05). So the operator
    // is only in the declaration order, never bound; RecordOperatorX and
    // TPasSemaModel.DeclaresOperator walk that order.
    FModel.AddToOrder(AScope, Result)
  else if LExisting = NIL_SYM then
  begin
    FModel.BindNameH(AScope, Result, AKey.Hash);
    // No clash in its own scope, but one beyond it: an inline declaration
    // against its body, a routine's local against its implicit names.
    if not LOwnName and (RedeclaresBodyName(AScope, ADeclNode, AKey) or
       RedeclaresOuterName(AScope, AKind, ADeclNode, AKey)) then
      ReportRedeclared(ADeclNode);
  end
  else if ((AKind = skRoutine) and
           (FModel.Symbols[LExisting].Kind = skRoutine)) or
          (AOverloadOnClash and (FModel.Symbols[LExisting].Kind = AKind)) then
  begin
    // overload: chain onto the head, keep the head registered under the name
    LTail := LExisting;
    while FModel.Symbols[LTail].NextOverload <> NIL_SYM do
      LTail := FModel.Symbols[LTail].NextOverload;
    FModel.Symbols[LTail].NextOverload := Result;
    FModel.Symbols[Result].Flags := FModel.Symbols[Result].Flags + [sfOverload];
    FModel.AddToOrder(AScope, Result);
  end
  else if (AKind = skProperty) and
          (FModel.Symbols[LExisting].Kind = skProperty) then
  begin
    // Overloaded array properties: `property Item[I: Integer]: T; default;`
    // + `property Item[I: string]: T; default;` is legal (13.1.4) - keep the
    // first registered under the name, no redeclaration. Only a later
    // declaration marked `default;` reuses the name: without it, E2004.
    if not LOwnName and not PropertyMarkedDefault(ADeclNode) then
      ReportRedeclared(ADeclNode);
    FModel.AddToOrder(AScope, Result);
  end
  else if (FModel.Symbols[LExisting].Kind = skUnitRef) and
          (AKind <> skUnitRef) then
    // A declaration legally HIDES a used unit's (leaf) name - e.g.
    // Winapi.WinSock2 declares `QOS = _QualityOfService` while using
    // Winapi.Qos. The new symbol takes the bare name; the unit stays
    // reachable via its fully-qualified name (UsesList keeps NameFull).
    FModel.BindName(AScope, Result)
  else
  begin
    // genuine redeclaration in the same scope
    if not LOwnName then
      ReportRedeclared(ADeclNode);
    FModel.AddToOrder(AScope, Result);
  end;
  MarkDeclName(ADeclNode, Result);
end;

// names [, names] : Type   (used by var/field sections and parameters)
procedure TPasSemaResolver.DeclareNamesAndType(ADecl, AScope: Integer;
  AKind: TSemaSymbolKind);
var
  LChild, LType: Integer;
  LSmall: array[0..7] of Integer;
  LSyms: TArray<Integer>;
  LSym: Integer;
  LCount: Integer;
  LIdx: Integer;
begin
  // Attribute groups are VISITED, not just skipped - the exact bug class
  // CollectTypeDecl documents and fixes for nkTypeDecl: SkipAttr jumps past
  // the group without ever Collecting it, so every attribute on a var, a
  // field or a parameter kept NIL_SCOPE and stayed unresolvable. Mid-list
  // groups are reached the same way below.
  LChild := FirstChild(ADecl);
  while (LChild <> NIL_NODE) and (KindOf(LChild) = nkAttrGroup) do
  begin
    Collect(LChild, AScope);
    LChild := NextSib(LChild);
  end;
  LType := NIL_NODE;
  // The first eight names in a stack buffer, the rest (rare) spilled to a
  // count-tracked doubling array: a heap array per var/field/param group was
  // 1.4M allocations over the client closure, for groups of one or two.
  LSyms := nil;
  LCount := 0;
  // The names carry nfName (PasTree.Ast); what follows them does not.
  while (LChild <> NIL_NODE) and IsDeclName(LChild) do
  begin
    LSym := DeclareSym(AScope, AKind, LChild);
    if LCount < Length(LSmall) then
      LSmall[LCount] := LSym
    else
    begin
      if LCount = Length(LSmall) then
      begin
        SetLength(LSyms, 2 * Length(LSmall));
        Move(LSmall[0], LSyms[0], SizeOf(LSmall));
      end
      else if LCount = Length(LSyms) then
        SetLength(LSyms, LCount * 2);
      LSyms[LCount] := LSym;
    end;
    Inc(LCount);
    // Step over - and VISIT - any attribute group sitting MID-LIST:
    // `const [Ref] CLSID, [Ref] IID: TGUID` is a shape the parser emits for
    // a real RTL unit, and stopping there left every later name in the
    // group undeclared AND the whole group untyped (LType stays NIL_NODE).
    LChild := NextSib(LChild);
    while (LChild <> NIL_NODE) and (KindOf(LChild) = nkAttrGroup) do
    begin
      Collect(LChild, AScope);
      LChild := NextSib(LChild);
    end;
  end;
  // The type is the child right after the names - none for an untyped
  // parameter, or for a declaration cut short (`var A: ;` while typing).
  if (LCount > 0) and (LChild <> NIL_NODE) and
     not (KindOf(LChild) in [nkDirective, nkAttrGroup]) then
    LType := LChild;
  // A parameter with a value after its type has a default (optional argument).
  var LHasDefault := (AKind = skParam) and (LType <> NIL_NODE) and
    (NextSib(LType) <> NIL_NODE);
  // {$P-} at the token after a parameter's type: a `var` ShortString one is
  // no open string (spec 1.3.1) - dcc reads the switch once the type ends.
  var LFixed := (AKind = skParam) and (LType <> NIL_NODE) and
    (Length(FTree.Source.SwitchEvents) > 0) and
    not FTree.Source.SwitchAt(FTree.Nodes[LType].LastToken + 1, optP);
  for LIdx := 0 to LCount - 1 do
  begin
    if LSyms <> nil then
      LSym := LSyms[LIdx]
    else
      LSym := LSmall[LIdx];
    FModel.Symbols[LSym].TypeNode := LType;
    if LHasDefault then
      FModel.Symbols[LSym].Flags :=
        FModel.Symbols[LSym].Flags + [sfHasDefault];
    if LFixed then
      FModel.Symbols[LSym].Flags :=
        FModel.Symbols[LSym].Flags + [sfFixedString];
  end;
  NotePendingAggregate(LType);
  if AKind in [skVar, skField] then
    DeclareAnonValueType(AScope, LType);
  // Collect the type expression and anything after it (init / default /
  // absolute) as nested content in this scope, so every node gets a scope.
  LChild := LType;
  while LChild <> NIL_NODE do
  begin
    Collect(LChild, AScope);
    LChild := NextSib(LChild);
  end;
  if AKind in [skVar, skField] then
    DeclareAnonOrdinal(AScope, LType);
end;

{ Type-parameter count of an nkGenericParams / nkTypeArgs node. For
  nkGenericParams it counts the declared NAMES, so `<T; U: class>` is 2 and
  `<T, U>` is also 2; for nkTypeArgs, the arguments written. }
{ The argument count of a method resolution clause's `<...>` - `IFoo<string,
  TList<Integer>>.Get` is 2. The parser reads that list as generic PARAMETERS
  whose entries are type references (any shape, not only an ident), so
  GenericArityOfParamsNode's ident count stops at the first nkTypeArgs. }
function TPasSemaResolver.MethodResolutionArity(ANode: Integer): Integer;
var
  LParam, LP: Integer;
begin
  Result := 0;
  LParam := FirstChild(ANode);
  while LParam <> NIL_NODE do
  begin
    if KindOf(LParam) = nkGenericParam then
    begin
      LP := FirstChild(LParam);
      while LP <> NIL_NODE do
      begin
        if not (KindOf(LP) in [nkConstraint, nkAttrGroup]) then
          Inc(Result);
        LP := NextSib(LP);
      end;
    end;
    LParam := NextSib(LParam);
  end;
end;

function TPasSemaResolver.GenericArityOfParamsNode(ANode: Integer): Integer;
var
  LParam, LP: Integer;
begin
  Result := 0;
  if ANode = NIL_NODE then
    Exit;
  if KindOf(ANode) in [nkTypeArgs, nkAmbiguous] then
  begin
    // Head then one child per argument - an nkAmbiguous's tail excluded.
    LP := FirstChild(ANode);
    if LP <> NIL_NODE then
      LP := NextSib(LP);
    while LP <> PasTypeArgsEnd(FTree, ANode) do
    begin
      Inc(Result);
      LP := NextSib(LP);
    end;
    Exit;
  end;
  if KindOf(ANode) <> nkGenericParams then
    Exit;
  LParam := FirstChild(ANode);
  while LParam <> NIL_NODE do
  begin
    if KindOf(LParam) = nkGenericParam then
    begin
      // Attribute groups may stand between the names (`<[A] K, [B] V>`).
      LP := SkipAttr(FirstChild(LParam));
      while (LP <> NIL_NODE) and (KindOf(LP) = nkIdent) do
      begin
        Inc(Result);
        LP := SkipAttr(NextSib(LP));
      end;
    end;
    LParam := NextSib(LParam);
  end;
end;

// Number of type parameters an nkTypeDecl declares; 0 for a plain type.
function TPasSemaResolver.GenericArityOfDecl(ATypeDeclNode: Integer): Integer;
begin
  if ATypeDeclNode = NIL_NODE then
    Exit(0);
  Result := GenericArityOfParamsNode(
    FindChildKind(ATypeDeclNode, nkGenericParams));
end;

// Same, for an already-declared type symbol (via its declaration's nkTypeDecl).
// A type without sfGeneric has none: CollectTypeDecl sets the flag as it
// declares the type, before anything can ask.
function TPasSemaResolver.GenericArityOfSym(ASym: Integer): Integer;
var
  LDecl, LParent: Integer;
begin
  Result := 0;
  if (ASym = NIL_SYM) or not (sfGeneric in FModel.Symbols[ASym].Flags) then
    Exit;
  LDecl := FModel.Symbols[ASym].DeclNode;
  if LDecl = NIL_NODE then
    Exit;
  LParent := FTree.Nodes[LDecl].Parent;
  if (LParent <> NIL_NODE) and (KindOf(LParent) = nkTypeDecl) then
    Result := GenericArityOfDecl(LParent);
end;

function TPasSemaResolver.TypeDefNode(ASym: Integer): Integer;
begin
  if FModel.Symbols[ASym].DeclNode = NIL_NODE then
    Exit(NIL_NODE);
  Result := NextSib(FModel.Symbols[ASym].DeclNode);
  while (Result <> NIL_NODE) and (KindOf(Result) = nkGenericParams) do
    Result := NextSib(Result);
end;

function TPasSemaResolver.ArityOnChain(AHead, AArity: Integer): Integer;
var
  LDepth: Integer;
begin
  Result := AHead;
  for LDepth := 1 to 64 do
  begin
    if Result = NIL_SYM then
      Exit;
    if (FModel.Symbols[Result].Kind = skType) and
       (GenericArityOfSym(Result) = AArity) then
      Exit;
    Result := FModel.Symbols[Result].NextOverload;
  end;
  Result := NIL_SYM;
end;

{ Is ASym's declaration a forward one - `TFoo = class;`, `IFoo =
  interface;` (dispinterface too) - that a later declaration of the same
  name completes? Read off the type node its DeclNode's declaration holds;
  CollectTypeDecl moves DeclNode to the completion, so a completed forward
  answers False. }
function TPasSemaResolver.IsForwardTypeSym(ASym: Integer): Boolean;
var
  LDecl: Integer;
begin
  Result := False;
  LDecl := FModel.Symbols[ASym].DeclNode;
  if LDecl = NIL_NODE then
    Exit;
  Result := IsForwardTypeDecl(FTree.Nodes[LDecl].Parent);
end;

// Is the type declaration ADecl (an nkTypeDecl) a forward one?
function TPasSemaResolver.IsForwardTypeDecl(ADecl: Integer): Boolean;
var
  LDecl, LChild: Integer;
begin
  Result := False;
  LDecl := ADecl;
  if (LDecl = NIL_NODE) or (KindOf(LDecl) <> nkTypeDecl) then
    Exit;
  LChild := FirstChild(LDecl);
  while LChild <> NIL_NODE do
  begin
    case KindOf(LChild) of
      nkClassType:
        Exit(FTree.Nodes[LChild].Aux = 1);
      nkInterfaceType:
        Exit(FTree.Nodes[LChild].Aux and 2 <> 0);
    end;
    LChild := NextSib(LChild);
  end;
end;

procedure TPasSemaResolver.CollectTypeDecl(ANode, AScope: Integer);
var
  LName, LChild, LSym, LExisting, LGen, LBody: Integer;
  LMatch: Integer;
  LNameKey: TSemaKey;
begin
  LChild := FirstChild(ANode);
  if (LChild <> NIL_NODE) and (KindOf(LChild) = nkAttrGroup) then
    // 19.3.1: an attribute name may omit the `Attribute` suffix its class
    // carries (IsAttributeTypeRef's fallback in ResolveNode), but that
    // fallback needs FNodeScope set on the ident inside -- SkipAttr just
    // jumps past the group without visiting it, so without this the group
    // was never Collect()ed at all and every attribute on a TYPE stayed
    // NIL_SCOPE, unresolvable no matter how the class was named. Mirrors
    // CollectRoutine's own `nkAttrGroup: Collect(LChild, LRoutine)` case.
    Collect(LChild, AScope);
  LName := SkipAttr(FirstChild(ANode));
  if (LName = NIL_NODE) or (KindOf(LName) <> nkIdent) then
    Exit;
  // Forward-declared types (`TFoo = class;`) complete later under the same
  // name - reuse the existing symbol rather than flagging a redeclaration.
  //
  // The match must be searched along the WHOLE NextOverload chain, not just at
  // its head: one name can carry several declarations at different arities
  // (16.1.2), and FindLocal returns whichever came first. One library unit
  // declares a non-generic `TJclArrayIterator`, then `TJclArrayIterator<T> =
  // class;`, then the real `TJclArrayIterator<T>`. Testing only the head found
  // the arity-0 class, read the arity mismatch as "a different type", and
  // declared a THIRD symbol - so the forward stayed the arity-1 winner with an
  // empty member scope, and every method body of the real class lost its own
  // fields and its inherited members. ~60 false E2003 in that one unit, and it
  // did not reproduce until the fixture also had the non-generic sibling.
  // The name's key and the generic parameters, each looked up once: the match
  // here, the generic scope and the alias test below share them.
  LNameKey := NodeKey(LName);
  LGen := FindChildKind(ANode, nkGenericParams);
  LExisting := FModel.FindLocal(AScope, LNameKey);
  LMatch := ArityOnChain(LExisting, GenericArityOfParamsNode(LGen));
  // A generic class or interface declared again with the arity of one
  // above but other formal parameters - names or constraints, a forward's
  // completion too - is `E2037 Declaration of 'TD<T:record;U>' differs
  // from previous declaration`, the previous one's list as written without
  // blanks, where the same list is E2004 (16.1.2, 11.1.1; dcc64 37.0,
  // 2026-12-02, cov-g6 84-87). A record's is E2004 whatever its list.
  if (LMatch <> NIL_SYM) and (LGen <> NIL_NODE) and
     (FModel.Symbols[LMatch].Kind = skType) and
     (FModel.Symbols[LMatch].DeclNode <> NIL_NODE) and
     ((FindChildKind(ANode, nkClassType) <> NIL_NODE) or
      (FindChildKind(ANode, nkInterfaceType) <> NIL_NODE)) then
  begin
    var LPrevDecl := FTree.Nodes[FModel.Symbols[LMatch].DeclNode].Parent;
    var LPrevGen := NIL_NODE;
    if (LPrevDecl <> NIL_NODE) and (KindOf(LPrevDecl) = nkTypeDecl) and
       ((FindChildKind(LPrevDecl, nkClassType) <> NIL_NODE) or
        (FindChildKind(LPrevDecl, nkInterfaceType) <> NIL_NODE)) then
      LPrevGen := FindChildKind(LPrevDecl, nkGenericParams);
    if (LPrevGen <> NIL_NODE) and
       not SameText(GenericListText(LPrevGen), GenericListText(LGen)) then
    begin
      var LFileId, LLine, LCol: Integer;
      NodePos(LName, LFileId, LLine, LCol);
      FModel.AddDiag(MakeDiag('E2037', Format(SE2037_DeclarationDiffers,
        [NodeText(FModel.Symbols[LMatch].DeclNode) +
         GenericListText(LPrevGen)]), LName, LFileId, LLine, LCol));
      if FReported = nil then
        SetLength(FReported, Length(FTree.Nodes));
      FReported[LName] := True;   // no E2004 beside it
    end;
  end;
  // Only a FORWARD is completed: `TX = Integer; TX = string;`, a complete
  // class followed by another, `TE = class(TObject);` and then a body, a
  // forward completed twice - each is E2004 (dcc64 37.0; audit B4-19).
  // DeclareSym reports it and gives the second its own symbol, so the
  // first's declaration and member scope stand.
  // The completion must stand in the forward's own `type` section (11.1.1):
  // one in a later section is a second declaration, E2004, and the forward
  // stays open (E2086 at its section's end, ReportOpenForwards).
  if (LMatch <> NIL_SYM) and
     (not IsForwardTypeSym(LMatch) or
      (FTree.Nodes[FTree.Nodes[FModel.Symbols[LMatch].DeclNode].Parent].Parent
       <> FTree.Nodes[ANode].Parent)) then
    LSym := DeclareSymKeyed(AScope, skType, LName, LNameKey)
  else if LMatch <> NIL_SYM then
  begin
    LSym := LMatch;
    MarkDeclName(LName, LSym);
    // The completing declaration supersedes the forward one (`TFoo = class;`):
    // DeclNode must reach the real definition so ancestor/generic-param walks
    // (TypeDefNode and the project's cross typer) see heritage and params.
    // The forward's own position is kept for ForwardVisibleAt.
    if FModel.Symbols[LSym].DeclNode <> NIL_NODE then
      FModel.ForwardTokens.AddOrSetValue(LSym,
        FTree.Nodes[FModel.Symbols[LSym].DeclNode].FirstToken);
    FModel.Symbols[LSym].DeclNode := LName;
    // Named from the forward on, not from here (3.3.2, general approach
    // point 3): TPasSemaModel.ForwardVisibleAt.
    FModel.Symbols[LSym].Flags := FModel.Symbols[LSym].Flags +
      [sfCompletesForward];
    // Not a new symbol, but a declaration all the same: `type U = class; U =
    // class end;` in unit U is two E2004, one per half. A forward repeated
    // (`TA = class; TA = class;`) is E2004 at the second (11.1.1).
    if RedeclaresOwnName(AScope, skType, LName, LNameKey) or
       IsForwardTypeDecl(ANode) then
      ReportRedeclared(LName);
  end
  else if (LExisting <> NIL_SYM) and
          (FModel.Symbols[LExisting].Kind = skType) then
    // Same name, DIFFERENT generic arity - `TBox<T>` and `TBox<TKey, TVal>`
    // are two distinct types (16.1.2), not a redeclaration and not a forward
    // completion. Chained like routine overloads so ResolveTypeExpr can pick
    // by argument count; without this the second declaration reused the
    // first's symbol and silently overwrote its member scope, orphaning the
    // first type's members.
    LSym := DeclareSymKeyed(AScope, skType, LName, LNameKey,
      {AOverloadOnClash} True)
  else
    LSym := DeclareSymKeyed(AScope, skType, LName, LNameKey);
  if (LSym <> NIL_SYM) and (FModel.Symbols[LSym].DeclNode = LName) and
     IsForwardTypeSym(LSym) then
  begin
    if FForwardCount + 3 > Length(FForwards) then
      SetLength(FForwards, FForwardCount * 2 + 24);
    FForwards[FForwardCount] := LSym;
    FForwards[FForwardCount + 1] := LName;
    FForwards[FForwardCount + 2] := AScope;
    Inc(FForwardCount, 3);
  end;

  // Generic type params live in a per-type scope so identical names (T, TKey...)
  // across different generic types don't collide in the unit scope.
  LBody := AScope;
  if LGen <> NIL_NODE then
  begin
    // Recorded on the SYMBOL: the project's type-reference resolution needs
    // "is this generic?" for every reference it binds, and deriving it there
    // is measurably expensive (see sfGeneric).
    FModel.Symbols[LSym].Flags := FModel.Symbols[LSym].Flags + [sfGeneric];
    LBody := FModel.AddScope(sckGenericParams, AScope, ANode);
    Collect(LGen, LBody);
  end;

  LChild := NextSib(LName);
  while LChild <> NIL_NODE do
  begin
    if LChild <> LGen then
      case KindOf(LChild) of
        nkRecordType, nkClassType, nkInterfaceType, nkObjectType, nkHelperType:
          CollectStruct(LChild, LBody, LSym);
        nkEnumType:
          CollectEnum(LChild, LBody, LSym);
      else
        begin
          // `X = X` is the RE-EXPORT idiom, and its right side means the OUTER
          // X - the name being declared cannot alias itself. FMX writes it
          // twice inside classes: `TOverlayMode = TOverlayMode deprecated ...`
          // (FMX.MultiView.Types) and `TItemAppearanceObjectsClass =
          // TItemAppearanceObjectsClass` (FMX.ListView.Appearances), and
          // dcc32 37.0-probed, `THost.TMode.AllLocal` through such an alias
          // compiles.
          //
          // Bound HERE because the declared symbol is already in scope by now,
          // so the ordinary reference pass would resolve the name to the alias
          // itself: a type that is its own definition, whose members are
          // therefore nothing. ResolveNode leaves an already-bound node alone,
          // which is what makes writing it here enough.
          // Compared as keys: every `type X = Y` alias asked, and two
          // lower-cased strings per alias only to compare them (audit C2-05).
          if (KindOf(LChild) = nkIdent) and
             SameNodeKey(NodeKey(LChild), LNameKey) then
            FModel.RefMap[LChild] := ResolveSkipping(LBody,
              NodeNameLower(LChild), LSym);
          Collect(LChild, LBody);  // alias target, array, pointer...
        end;
      end;
    LChild := NextSib(LChild);
  end;
end;

{ Resolve ANameLower from AScope outward, ignoring ASkipSym and everything
  declared beside it in the SAME scope. Only the self-alias above needs this:
  the skipped symbol is the one being declared, and a same-scope sibling of that
  name would be a redeclaration rather than a candidate. }
function TPasSemaResolver.ResolveSkipping(AScope: Integer;
  const ANameLower: string; ASkipSym: Integer): Integer;
var
  LScope, LFound: Integer;
begin
  LScope := AScope;
  while LScope <> NIL_SCOPE do
  begin
    LFound := FModel.FindLocalDeep(LScope, ANameLower);
    if (LFound <> NIL_SYM) and (LFound <> ASkipSym) then
      Exit(LFound);
    LScope := FModel.Scopes[LScope].Parent;
  end;
  Result := NIL_SYM;
end;

{ A type symbol for an ANONYMOUS structured type, so it can be named as a
  (unit, symbol) pair like every other type. Added to the scope but NOT bound to
  a name: nothing may find it by lookup, and it cannot collide or shadow. The
  declaration node is the struct node itself, which is what TypeDefNodeOf and
  the ancestor/member walks need. }
function TPasSemaResolver.DeclareAnonStruct(AScope, ANode: Integer): Integer;
begin
  Result := FModel.AddSymbol(AScope, skType, '', ANode);
end;

{ An array or pointer type written inline in a variable's or a field's type
  slot (`A: array of Integer`, `P: ^Integer`) is a type of its own, shared
  by the names of that one declaration and by no other (spec 8.1.1, 10.1.2:
  `A1 := A2` of two such declarations is E2008). It gets an unnamed type
  symbol as an inline procedural type does (AnonTypeSyms), its category set
  here - no type declaration names it for CategorizeTypes. The project types
  a variable of an ARRAY type written in place by this symbol
  (TPasSemaProject.ResolveTypeExpr); a pointer's is read only by the
  compatibility checks (CrossType's CheckAssigns) and the variable itself
  stays untyped. An open array is a parameter's and never reaches here. }
procedure TPasSemaResolver.DeclareAnonValueType(AScope, AType: Integer);
var
  LSym: Integer;
begin
  if AType = NIL_NODE then
    Exit;
  case KindOf(AType) of
    nkArrayType:
      if FTree.Nodes[AType].Aux = 1 then
        Exit;
    nkPointerType, nkSetType: ;
  else
    Exit;
  end;
  LSym := DeclareAnonStruct(AScope, AType);
  case KindOf(AType) of
    nkArrayType: FModel.Symbols[LSym].TypeCat := tcArray;
    nkSetType: FModel.Symbols[LSym].TypeCat := tcSet;
  else
    FModel.Symbols[LSym].TypeCat := tcPointer;
  end;
  FModel.AnonTypeSyms.AddOrSetValue(AType, LSym);
end;

{ One argument of an nkTypeArgs, collected - and, when it is a type written in
  place, given the unnamed type symbol it is (see the nkTypeArgs case of
  Collect). An enumeration's values are typed as it, as a named one's are:
  `A: TG<(eA, eB)>; E: (eC)` - `E := eA` is E2010 (dcc64 37.0, 2026-11-27,
  local/probe-park/unmanaged B2_14). Its values join the enclosing scope as an
  anonymous enum's do (CollectEnum): `A.F := eB` compiles. }
procedure TPasSemaResolver.DeclareAnonTypeArg(AScope, AArg: Integer);
var
  LSym: Integer;
begin
  case KindOf(AArg) of
    nkArrayType, nkPointerType:
      DeclareAnonValueType(AScope, AArg);
    nkSetType, nkEnumType, nkFileType:
      begin
        LSym := DeclareAnonStruct(AScope, AArg);
        case KindOf(AArg) of
          nkSetType: FModel.Symbols[LSym].TypeCat := tcSet;
          nkEnumType: FModel.Symbols[LSym].TypeCat := tcEnum;
        else
          FModel.Symbols[LSym].TypeCat := tcFile;
        end;
        FModel.AnonTypeSyms.AddOrSetValue(AArg, LSym);
        Collect(AArg, AScope);
        if KindOf(AArg) = nkEnumType then
          TypeAnonEnumValues(AScope, AArg, LSym);
        Exit;
      end;
  end;
  Collect(AArg, AScope);
end;

{ The values of the enumeration AEnum written in place (collected), typed as
  its unnamed type symbol ASym, whose member scope their scope becomes. }
procedure TPasSemaResolver.TypeAnonEnumValues(AScope, AEnum, ASym: Integer);
var
  LEnumScope: Integer;
  LList: TSemaSymList;
begin
  LEnumScope := FNodeScope[AEnum];
  if (LEnumScope = NIL_SCOPE) or (LEnumScope = AScope) then
    Exit;
  FModel.Symbols[ASym].MemberScope := LEnumScope;
  LList := FModel.Scopes[LEnumScope].Symbols;
  for var LIdx := 0 to LList.Count - 1 do
    if FModel.Symbols[LList[LIdx]].Kind = skEnumValue then
      FModel.Symbols[LList[LIdx]].TypeSym := ASym;
end;

{ An enumeration or a subrange written in place in a variable's, a field's
  or a typed constant's type slot (`E: (eA, eB)`, `B: 1..5`), once
  collected: a type of its own per declaration, shared by the names of one
  list (spec 2.6.1), as an array's is (DeclareAnonValueType) - its unnamed
  type symbol types the
  variable (TPasSemaProject.ResolveTypeExpr) and its values, so `E := nil`
  and `I := eA` are E2010 against it (dcc64 37.0, 2026-12-18). }
procedure TPasSemaResolver.DeclareAnonOrdinal(AScope, AType: Integer);
var
  LSym: Integer;
begin
  if (AType = NIL_NODE) or not (KindOf(AType) in [nkEnumType, nkSubrange]) or
     FModel.AnonTypeSyms.ContainsKey(AType) then
    Exit;
  LSym := DeclareAnonStruct(AScope, AType);
  FModel.AnonTypeSyms.AddOrSetValue(AType, LSym);
  // A subrange's category is its bound's, read by the typer
  // (TPasSemaTyper.CategorizeTypes through TypeDefNode).
  if KindOf(AType) = nkSubrange then
    Exit;
  FModel.Symbols[LSym].TypeCat := tcEnum;
  TypeAnonEnumValues(AScope, AType, LSym);
end;

procedure TPasSemaResolver.CollectStruct(ANode, AOuter, ATypeSym: Integer);
var
  LMembers, LChild, LFirstNew: Integer;
  LVis: TSemaVisibility;
begin
  LMembers := FModel.AddScope(sckStruct, AOuter, ANode);
  FNodeScope[ANode] := LMembers;
  if ATypeSym <> NIL_SYM then
  begin
    FModel.Symbols[ATypeSym].MemberScope := LMembers;
    // Tag the member scope with its OWN type, not just method-implementation
    // routine scopes (CollectRoutine). The project driver partitions its two
    // cross-unit passes on exactly this tag - CrossResolve defers a node when
    // StructSymOfNode finds one, CrossResolveInherited then walks the
    // ancestors for it - so anything inside a type DECLARATION was invisible
    // to the ancestor walk and got a straight E2003 instead. That is what a
    // property specifier naming an INHERITED accessor hits: `property Flag:
    // Boolean read GetWordBoolProp` where GetWordBoolProp is declared in an
    // ancestor in ANOTHER unit (System.Win.InternetExplorer over
    // System.Win.OleControls' TOleControl - 47 of the RTL's remaining false
    // E2003s). Setting it here flips both passes coherently, since they read
    // the same predicate.
    FModel.Scopes[LMembers].StructSym := ATypeSym;
    if KindOf(ANode) = nkHelperType then
    begin
      SetLength(FPendingHelpers, Length(FPendingHelpers) + 1);
      FPendingHelpers[High(FPendingHelpers)].Node := ANode;
      FPendingHelpers[High(FPendingHelpers)].HelperSym := ATypeSym;
    end;
  end;

  // Room for a name per child up front - section markers count too, which
  // only rounds up (TSemaNames.Reserve; perf audit 2026-10, C5).
  var LCount := 0;
  LChild := FirstChild(ANode);
  while LChild <> NIL_NODE do
  begin
    Inc(LCount);
    LChild := NextSib(LChild);
  end;
  FModel.ReserveNames(LMembers, LCount);

  LChild := FirstChild(ANode);
  // Members before any section marker keep svDefault rather than a guess: the
  // real default is `published` under {$M+} (a TPersistent descendant) and
  // `public` otherwise (11.2.1), which is directive- AND ancestry-dependent.
  // Recording "not stated" is the honest answer and leaves the decision to
  // whoever implements enforcement.
  LVis := svDefault;
  while LChild <> NIL_NODE do
  begin
    // Every symbol the child adds to the member scope gets the section's
    // visibility. Counted rather than returned, because a single child can
    // declare several (a `A, B: Integer` field group, a property's accessors,
    // a nested type and its enum values). Symbols is lazy - nil counts as 0.
    LFirstNew := FModel.Scopes[LMembers].Symbols.Count;
    case KindOf(LChild) of
      // ancestor / implemented-interface references: resolve in the outer scope
      nkIdent, nkMember, nkTypeArgs:
        Collect(LChild, AOuter);
      // An interface's GUID clause is one constant expression (14.1.1) whose
      // names - `[SID_IContextMenu]`, `[UK.SID_K + '']` - are references made
      // in the declaration, resolved like the heritage's (F39: nothing bound
      // them, so Find References on such a constant missed every interface).
      nkGuid:
        Collect(LChild, AOuter);
      nkVisibility:
        LVis := VisibilityOf(LChild);
      nkVarDecl:
        DeclareNamesAndType(LChild, LMembers, skField);
      nkRoutine:
        CollectRoutine(LChild, LMembers);
      nkPropertyDecl:
        begin
          var LN := SkipAttr(FirstChild(LChild));
          var LPropSym := NIL_SYM;
          if (LN <> NIL_NODE) and (KindOf(LN) = nkIdent) then
            LPropSym := DeclareSym(LMembers, skProperty, LN);
          // Array-property index parameters (`property Items[Index: Integer]:
          // T read GetItem;`) arrive as an nkParams child, SAME shape as a
          // routine's - but the generic Collect() below has no case for
          // nkParams/nkParam at all (only CollectRoutine/nkProcType/
          // nkAnonMethod special-case them), so falling through to plain
          // Collect(LC, LMembers) walks down to the index name's bare nkIdent
          // and does NOTHING with it: no DeclareSym, no FIsDeclName mark.
          // Resolve then treats it as an ordinary reference, finds no such
          // member anywhere in the class, and raises a false E2003 (real bug:
          // System.Actions.pas's `property ShortCuts[Index: Integer]`). Real
          // dcc never lets anything reference this name outside the
          // property's own signature slot (the read/write specifier matches
          // the getter/setter by position/type, not by this placeholder's
          // name), so - exactly like nkProcType's own isolated LSig scope -
          // give it a scope of its own: declared, but reachable from nowhere
          // else, which is all "not undeclared" requires.
          var LPropSig := NIL_SCOPE;
          var LC := NextSib(LN);
          while LC <> NIL_NODE do
          begin
            // The property's type is the child after the name / index params
            // and before the specifiers (see TPasParser.ParseProperty).
            if (LPropSym <> NIL_SYM) and
               (FModel.Symbols[LPropSym].TypeNode = NIL_NODE) and
               not (KindOf(LC) in [nkParams, nkPropSpec]) then
              FModel.Symbols[LPropSym].TypeNode := LC;
            if KindOf(LC) = nkParams then
            begin
              if LPropSig = NIL_SCOPE then
                LPropSig := FModel.AddScope(sckRoutine, LMembers, LChild);
              DeclareParamList(LC, LPropSig);
            end
            else
              Collect(LC, LMembers);
            LC := NextSib(LC);
          end;
        end;
    else
      Collect(LChild, LMembers);   // var/const/type sections, variant parts...
    end;
    if LVis <> svDefault then
      for var LNew := LFirstNew to FModel.Scopes[LMembers].Symbols.Count - 1 do
        FModel.Symbols[FModel.Scopes[LMembers].Symbols[LNew]].Visibility := LVis;
    LChild := NextSib(LChild);
  end;
end;

{ The visibility an nkVisibility node states. The parser puts the level in Aux
  (1..5, the order the words are listed in 11.2.1) and marks `strict` with the
  spare nfNegated flag. }
function TPasSemaResolver.VisibilityOf(ANode: Integer): TSemaVisibility;
var
  LStrict: Boolean;
begin
  LStrict := nfNegated in FTree.Nodes[ANode].Flags;
  case FTree.Nodes[ANode].Aux of
    1: if LStrict then Result := svStrictPrivate else Result := svPrivate;
    2: if LStrict then Result := svStrictProtected else Result := svProtected;
    3: Result := svPublic;
    4: Result := svPublished;
    // `automated` (11.2.1) is the legacy OLE-Automation section: published
    // plus dispatch info. Kept distinct rather than folded into svPublished so
    // a later pass can tell them apart without re-reading the tree.
    5: Result := svAutomated;
  else
    Result := svDefault;
  end;
end;

// The nearest ancestor of AScope that is NOT itself a struct (class/record/
// interface/object/helper) member scope - climbing past however many
// classes/records the point in question is nested inside, and past a generic
// type's parameter scope, which CollectTypeDecl opens between the struct and
// its section (`TG<T> = class type TE = (geA, geB); end` puts geA in the
// unit's scope like any nested enum, dcc64 37.0). A non-scoped
// enum's element names inject as if the enum sat AT THAT SCOPE directly:
// nesting an enum inside a class only namespaces the TYPE name (`TFoo.
// TInner`), never the VALUES - dcc-verified: TWO unrelated classes A/B in
// one unit, A's own `private type` nested enum's literal resolves bare
// inside B's method too, and the same literal resolves bare from a
// DIFFERENT unit that merely `uses` this one, as long as the nesting chain
// up to the enum sits entirely in the INTERFACE section (an enum nested
// inside an IMPLEMENTATION-section type stays unit-local, same as any other
// implementation declaration - real dcc E2003s a cross-unit bare reference
// to one). A routine-LOCAL nested type's enum, by contrast, stays properly
// routine-scoped (dcc-verified: real E2003 outside the declaring routine)
// - AScope is already non-struct there, so this is a no-op.
function TPasSemaResolver.EnumJoinTarget(AScope: Integer): Integer;
begin
  Result := AScope;
  while (Result <> NIL_SCOPE) and
        (FModel.Scopes[Result].Kind in [sckStruct, sckGenericParams]) do
    Result := FModel.Scopes[Result].Parent;
end;

procedure TPasSemaResolver.CollectEnum(ANode, AOuter, ATypeSym: Integer);
var
  LEnum, LChild, LName, LVal, LSym, LOwnScope: Integer;
begin
  // Each enum gets its own scope, so values of different enums never share a
  // scope (no false redeclaration). The scope is also joined into the
  // enclosing one (see EnumJoinTarget) so unqualified values resolve
  // (non-scoped enums); qualified access (Enum.Value) works via the type
  // symbol's member scope.
  LEnum := FModel.AddScope(sckEnum, AOuter, ANode);
  FNodeScope[ANode] := LEnum;
  if ATypeSym <> NIL_SYM then
    FModel.Symbols[ATypeSym].MemberScope := LEnum;
  // A value per child (perf audit 2026-10, C5).
  var LCount := 0;
  LChild := FirstChild(ANode);
  while LChild <> NIL_NODE do
  begin
    Inc(LCount);
    LChild := NextSib(LChild);
  end;
  FModel.ReserveNames(LEnum, LCount);
  // {$SCOPEDENUMS ON} (2.2.4): values do NOT inject into the enclosing scope
  // - qualified access (TEnum.Value) via the member scope above is the ONLY
  // way in. The state is positional (read at this enum's own declaration
  // site, via the preprocessor's event journal), because one unit routinely
  // toggles it around a group of declarations. Real bug when this was
  // ignored: System.Threading ({$SCOPEDENUMS ON} for the whole unit) has
  // `TLoopStateFlags = (Exception, Broken, ...)` - the leaked `Exception`
  // VALUE shadowed the `Exception` TYPE for every declaration below it, so
  // `EAggregateException = class(Exception)`'s heritage resolved to an enum
  // value, the ancestor walk died at the first hop, and every inherited
  // member (`Message`) was a false E2003.
  //
  // ANONYMOUS enums are exempt, and necessarily so: `TNeededToDo = set of
  // (SetChecked, CallClick)` (FMX.StdCtrls, a {$SCOPEDENUMS ON} unit) has no
  // enum type NAME to qualify with, so scoping the values would make them
  // unreachable by any spelling. dcc-verified: both bare values compile there,
  // while a NAMED enum's do not. ATypeSym = NIL_SYM is exactly that case - an
  // enum reached through the generic Collect fallthrough rather than as a named
  // type declaration's own definition.
  //
  // LOwnScope is where an unscoped enum's values count as declared for the
  // module's own name (RedeclaresOwnName): past every enclosing type, a generic
  // one's parameter scope included. dcc64 37.0 reports E2004 for a value named
  // like unit U in `F: (U, V)` inside a record and in `TE = (U, V)` nested in a
  // class, `TG<T>` too; a scoped enum's value clashes with nothing outside it.
  LOwnScope := NIL_SCOPE;
  // Where an explicit value's expression resolves: the enclosing scope, which
  // an unscoped enum's values are joined into - or, for a scoped one, the
  // enum's own scope, whose parent that is: `TE = (seA = 3, seB = seA + 2)`
  // under SCOPEDENUMS ON names its earlier value bare (dcc64 37.0; audit
  // B4-12).
  var LValScope := LEnum;
  var LAgg := NIL_SCOPE;
  if (ATypeSym = NIL_SYM) or
     not FTree.Source.ScopedEnumsAt(FTree.Nodes[ANode].FirstToken) then
  begin
    LValScope := AOuter;
    LOwnScope := EnumJoinTarget(AOuter);
    LAgg := EnumAggregate(LOwnScope);
    // Past an include that did not load, the enum may be scoped after all:
    // that file may switch SCOPEDENUMS on, and read unscoped a scoped enum
    // clashes with every same-named value around it. A component suite's
    // rich-edit include is exactly `{$SCOPEDENUMS ON}`, and a search path
    // without it made 98 false E2004 in one project. The values still join
    // in for resolution, as before; only the clash checks stand down.
    if FTree.Nodes[ANode].FirstToken >= FEnumsUncertainFrom then
      LOwnScope := NIL_SCOPE;
  end;
  LChild := FirstChild(ANode);
  while LChild <> NIL_NODE do
  begin
    if KindOf(LChild) = nkEnumValue then
    begin
      LName := FirstChild(LChild);
      // `([Tag] e1)` - the element's attribute group: its names are
      // references, resolved where the element's value is (19.3.2).
      while (LName <> NIL_NODE) and (KindOf(LName) = nkAttrGroup) do
      begin
        Collect(LName, LValScope);
        LName := NextSib(LName);
      end;
      if (LName <> NIL_NODE) and (KindOf(LName) = nkIdent) then
      begin
        // A value of a NAMED enum is typed as that enum (2.2.4) - it is a
        // constant of the type, and the two typers read TypeSym for a
        // constant's type. Without this a bare `cRed` had no type anywhere:
        // `var C := cRed` inferred nothing and `Pred(cBlue)` could not apply
        // the ordinal rule (4.11). An anonymous enum's values keep no type -
        // the type has no symbol to name.
        // One key off the token for the declaration and both checks below.
        var LKey := NodeKey(LName);
        LSym := DeclareSymKeyed(LEnum, skEnumValue, LName, LKey);
        if ATypeSym <> NIL_SYM then
          FModel.Symbols[LSym].TypeSym := ATypeSym;
        // Into the aggregate the name the enum's own scope holds - a
        // duplicate in one enum stays behind its first, as it did there.
        if (LAgg <> NIL_SCOPE) and (FModel.FindLocal(LEnum, LKey) = LSym) then
          FModel.BindName(LAgg, LSym);
        // Where the value counts, it clashes with the module's own name and
        // with whatever is there already - a declaration or another value
        // (HoldsName), in the implementation an interface one too
        // (InterfaceHolds); what comes after asks HoldsEnumValue in
        // DeclareSym.
        if LOwnScope <> NIL_SCOPE then
        begin
          if RedeclaresOwnName(LOwnScope, skEnumValue, LName, LKey) or
             HoldsName(LOwnScope, LKey) or ((LOwnScope = FImpl) and
             InterfaceHolds(skEnumValue, LName, LKey)) then
            ReportRedeclared(LName);
          AddEnumValue(LOwnScope, LSym);
        end;
      end;
      LVal := NextSib(LName);
      while LVal <> NIL_NODE do
      begin
        Collect(LVal, LValScope);   // explicit value expression
        LVal := NextSib(LVal);
      end;
    end;
    LChild := NextSib(LChild);
  end;
end;

// 9.1.3 `case [Tag:] OrdinalType of <labels>: (fields) ...` inside a record.
//
// The optional TAG NAME is a REAL field of the record - it occupies storage
// and is freely readable/assignable, not a cosmetic annotation on the type.
// dcc-verified both ways: `R.data := 2` compiles, and naming the tag grows
// SizeOf by the tag type's width (12 vs 8 for the same record with an
// anonymous `case Integer of`). Nothing here declared it, so the generic
// Collect fallthrough walked the name as an ordinary REFERENCE and it read as
// undeclared (real bug: System.Curl.pas's `case data: Integer of`).
//
// Presence of the tag is decided by the ':' AFTER the first child, not by its
// node kind: an anonymous tag (`case Integer of`) also leads with an nkIdent
// - the type name - so the kinds are identical in both shapes.
//
// Everything after the tag name (the tag type, then each nkVariantBranch)
// collects into the SAME scope: a branch's fields are the record's own
// members (all branches overlay one another in storage), and a branch may
// end with a NESTED variant part, which lands back here through Collect.
procedure TPasSemaResolver.CollectVariantPart(ANode, AScope: Integer);
var
  LChild, LSym: Integer;
  LKind: TSemaSymbolKind;
begin
  LChild := FirstChild(ANode);
  // `case [A] Tag: Integer of` - the group's names are references.
  while (LChild <> NIL_NODE) and (KindOf(LChild) = nkAttrGroup) do
  begin
    Collect(LChild, AScope);
    LChild := NextSib(LChild);
  end;
  if (LChild <> NIL_NODE) and (KindOf(LChild) = nkIdent) and
     (SepKindAfter(LChild) = tkColon) then
  begin
    // Mirrors the nkVarDecl case's own scope test, so a variant part reached
    // outside a struct body still declares something sane rather than a field
    // in a non-struct scope.
    if FModel.Scopes[AScope].Kind = sckStruct then
      LKind := skField
    else
      LKind := skVar;
    LSym := DeclareSym(AScope, LKind, LChild);
    FModel.Symbols[LSym].TypeNode := NextSib(LChild);   // the tag type
    LChild := NextSib(LChild);
  end;
  while LChild <> NIL_NODE do
  begin
    Collect(LChild, AScope);
    LChild := NextSib(LChild);
  end;
end;

procedure TPasSemaResolver.CollectUsesItem(AItem, AScope: Integer);
var
  LNameNode, LLeaf, LStr, LSym: Integer;
  LU: TPasUsesRef;
  LIn: string;
  LHigh, LWide: Boolean;
begin
  LNameNode := FirstChild(AItem);
  if LNameNode = NIL_NODE then
    Exit;
  // Leaf ident of the (possibly dotted) unit name.
  LLeaf := LNameNode;
  if KindOf(LNameNode) = nkMember then
  begin
    LLeaf := FirstChild(LNameNode);
    while (LLeaf <> NIL_NODE) and (NextSib(LLeaf) <> NIL_NODE) do
      LLeaf := NextSib(LLeaf);
  end;
  if (LLeaf = NIL_NODE) or (KindOf(LLeaf) <> nkIdent) then
    Exit;

  // Register the unit ref once (a unit may appear in both uses sections).
  //
  // 1.2.3: the name a `uses` entry brings into scope is the name as WRITTEN
  // there. An undotted one (`uses Log`, `-NS`-resolved to Ns.Log or not) is
  // an identifier in scope: it hides a used unit's routine `Log` - `Log('a')`
  // is E2029, `Log.Tail` qualifies. A dotted one (`uses Ns.Log`) is no
  // single identifier: its last segment is not declared - `Log('a')` calls
  // the routine, `Log.Tail` is E2035, `Other.F` with `uses Ns.Other` E2003
  // (dcc64 37.0, probed 2026-10-01). Bound under its leaf, it captured every
  // bare `Log(...)` call of a unit using `PasMcp.Log`, which then had no
  // references at all. So a dotted entry's symbol is in the scope's order
  // (the uses list, navigation, completion's enumeration) but not bound by
  // name; `Ns.Log.X` reaches the unit through UnitNameOf's full-name match.
  // The dotted text once: per earlier entry it was quadratic in a program's
  // dotted `uses` (1538 entries, 1.0 M strings; perf audit 2026-10, C4).
  LU.NameFull := FTree.DottedText(LNameNode);
  if KindOf(LNameNode) = nkMember then
  begin
    LSym := NIL_SYM;
    for var LIdx := 0 to FUsesCount - 1 do
      if PasSameName(FModel.UsesList[LIdx].NameFull, LU.NameFull) then
      begin
        LSym := FModel.UsesList[LIdx].Sym;
        Break;
      end;
    if LSym = NIL_SYM then
    begin
      LSym := FModel.AddSymbol(AScope, skUnitRef, LLeaf, LLeaf,
        NodeKey(LLeaf));
      FModel.AddToOrder(AScope, LSym);
      FModel.Symbols[LSym].Flags :=
        FModel.Symbols[LSym].Flags + [sfExternalUnresolved];
    end;
    MarkDeclName(LLeaf, LSym);
  end
  else
  begin
    LSym := FModel.FindLocal(AScope, NodeKey(LLeaf));
    if LSym = NIL_SYM then
    begin
      LSym := DeclareSym(AScope, skUnitRef, LLeaf);
      FModel.Symbols[LSym].Flags :=
        FModel.Symbols[LSym].Flags + [sfExternalUnresolved];
    end
    else
      MarkDeclName(LLeaf, LSym);
  end;

  // Optional `in 'path'`.
  LIn := '';
  LStr := NextSib(LNameNode);
  if (LStr <> NIL_NODE) and (KindOf(LStr) = nkStrLit) then
  begin
    // The literal's VALUE, in whatever spelling (1.2.1): `'a'#117'.pas'` is
    // au.pas. A spelling StrLitText does not read (a multiline literal)
    // falls back to the plain quoted form.
    LHigh := False;
    LWide := False;
    if not StrLitText(FTree, LStr, LIn, LHigh, LWide) then
    begin
      LIn := NodeText(LStr);
      if (Length(LIn) >= 2) and (LIn[1] = '''') then
        LIn := StringReplace(Copy(LIn, 2, Length(LIn) - 2), '''''', '''',
          [rfReplaceAll]);
    end;
  end;

  LU.InPath := LIn;
  LU.NameNode := LNameNode;
  LU.Sym := LSym;
  LU.UnitId := NIL_SYM;
  LU.InImpl := (AScope >= 0) and (AScope < FModel.Scopes.Count) and
    (FModel.Scopes[AScope].Kind = sckImplementation);
  if FUsesCount = Length(FModel.UsesList) then
    SetLength(FModel.UsesList, FUsesCount * 2 + 8);
  FModel.UsesList[FUsesCount] := LU;
  Inc(FUsesCount);
end;

{ 11.1.3 / 9.3.1 (dcc64 37.0, local/probe-park/sa6-small O1-O5): a method
  implementation header `TC.M` - `class operator TC.Add` too - completes a
  member the struct TC declares ITSELF. With no member of the name it is
  `E2003 Undeclared identifier: 'M'` at the name, an ancestor's `M` or
  `Create` included; a field or a property of the name is `E2037
  Declaration of 'M' differs from previous declaration`. Read only for a
  struct declared in this unit with its body here - a class, record, object
  or helper, named directly or through a plain alias (CollectRoutine) - so a
  forward-only type and another unit's type stay silent; a routine member of another signature is not judged here (that
  is CheckHeadingPairs' E2037), nor a
  header naming an operator the struct declares (which is never bound by
  name, DeclareSym). dcc's
  further E2003 at the body's `Result` is its cascade and is not repeated. }
procedure TPasSemaResolver.CheckImplHeaderMember(ATypeSym, ANameNode: Integer);
var
  LDef, LMember, LFileId, LLine, LCol: Integer;
  LCode, LMsg: string;
begin
  if FModel.Symbols[ATypeSym].MemberScope = NIL_SCOPE then
    Exit;
  LDef := TypeDefNode(ATypeSym);
  if (LDef = NIL_NODE) or not (KindOf(LDef) in [nkClassType, nkRecordType,
     nkObjectType, nkHelperType]) or
     ((KindOf(LDef) = nkClassType) and (FTree.Nodes[LDef].Aux = 1)) then
    Exit;
  LMember := FModel.FindLocal(FModel.Symbols[ATypeSym].MemberScope,
    NodeKey(ANameNode));
  if LMember = NIL_SYM then
  begin
    // A `class operator` is in the declaration order only, never bound
    // under its name (DeclareSym).
    if FModel.DeclaresOperator(FModel.Symbols[ATypeSym].MemberScope,
       NodeNameLower(ANameNode)) then
      Exit;
    LCode := 'E2003';
    LMsg := Format(SE2003_UndeclaredIdentifier, [NodeText(ANameNode)]);
  end
  else if FModel.Symbols[LMember].Kind in [skField, skProperty] then
  begin
    LCode := 'E2037';
    LMsg := Format(SE2037_DeclarationDiffers, [NodeText(ANameNode)]);
  end
  else
    Exit;
  NodePos(ANameNode, LFileId, LLine, LCol);
  FModel.AddDiag(MakeDiag(LCode, LMsg, ANameNode, LFileId, LLine, LCol));
end;

procedure TPasSemaResolver.CollectRoutine(ANode, AScope: Integer);
var
  LRoutine, LChild, LNameNode, LSegIdent, LSegLast: Integer;
  LRoutineSym, LResultNode, LGenScope: Integer;
  LQualified: Boolean;
  LQualIdents, LQualArity: TArray<Integer>;
begin
  LRoutine := FModel.AddScope(sckRoutine, AScope, ANode);
  LGenScope := NIL_SCOPE;
  FNodeScope[ANode] := AScope;
  LQualIdents := nil;
  LQualArity := nil;
  LRoutineSym := NIL_SYM;
  LResultNode := NIL_NODE;

  // Parse the (possibly dotted, possibly generic) name: each segment is
  // `ident [<...>]`, marked nfName; a segment followed by another is a
  // qualifier (TFoo. / TList<T>.), so the *last* segment's ident is the
  // routine name - none when it is the nkMissing of a header cut short after
  // a dot (`procedure TFoo.` while typing). Qualified names are method
  // implementations of existing declarations - do not redeclare them.
  LChild := SkipAttr(FirstChild(ANode));
  LNameNode := NIL_NODE;
  LQualified := False;
  while (LChild <> NIL_NODE) and IsDeclName(LChild) do
  begin
    if KindOf(LChild) = nkMissing then
    begin
      LChild := NextSib(LChild);
      Break;
    end;
    LSegIdent := LChild;
    LSegLast := LChild;
    LChild := NextSib(LChild);
    // A segment's own generic parameters follow it - `TThreadList<T>.` or
    // `Foo<T>(...)` - as nkGenericParams, which no result type ever is: in
    // `function LockList: TList<T>;` the name ends at LockList (the only
    // marked segment) and TList<T> is the nkTypeArgs of the result. That
    // result type once got eaten as segment generic-args (the two shapes
    // were told apart by the ':' alone); the result node then never
    // registered, the routine symbol's TypeNode stayed NIL, and every
    // consumer of the result type - most visibly `with FThreads.LockList do
    // Count` (System.Threading) - dead-ended.
    while (LChild <> NIL_NODE) and (KindOf(LChild) = nkGenericParams) do
    begin
      // Generic params get a scope of their OWN, between the routine and its
      // enclosing one - not the routine scope itself. A PARAMETER may reuse a
      // type parameter's name, and dcc accepts it because the two live in
      // different scopes: `class function TGenericsCast<T, TT>.Cast(const T:
      // T): TT;` (a detour library's cast helper) declares a parameter named
      // T typed by the type parameter T. Collected into one scope that was a
      // genuine same-scope redeclaration - a false E2004 on the parameter,
      // and the shadowing that makes the header legal never happened.
      // Created lazily: a non-generic routine keeps the scope chain it had.
      if LGenScope = NIL_SCOPE then
      begin
        LGenScope := FModel.AddScope(sckGenericParams, AScope, ANode);
        FModel.Scopes[LRoutine].Parent := LGenScope;
      end;
      Collect(LChild, LGenScope);  // generic params -> their own scope; args refs
      LSegLast := LChild;
      LChild := NextSib(LChild);
    end;
    // Another segment after this one - a missing one included: a qualifier.
    if (LChild <> NIL_NODE) and IsDeclName(LChild) then
    begin
      LQualified := True;          // qualifier segment; ident is a type ref
      LQualIdents := LQualIdents + [LSegIdent];  // full chain, outer -> inner
      // The segment's own type-parameter count, so an arity-overloaded name
      // (16.1.2) picks the right declaration: `TBox<TKey, TVal>.GetKey` must
      // reach the two-parameter TBox, not the one-parameter one that happens
      // to be registered under the name. 0 when the segment is not generic.
      if LSegLast <> LSegIdent then
        LQualArity := LQualArity + [GenericArityOfParamsNode(LSegLast)]
      else
        LQualArity := LQualArity + [0];
    end
    else
    begin
      LNameNode := LSegIdent;      // routine name; remaining children follow
      Break;
    end;
  end;

  // For a method implementation (TFoo.Bar - or nested, TOuter.TInner.Bar),
  // make the routine body see the struct's members (implicit Self): resolve
  // the qualifier CHAIN (first segment at AScope, each next one INSIDE the
  // previous type's member scope) and join every resolved segment's member
  // scope - outer first, innermost last, so the innermost wins lookups. The
  // innermost type is remembered as the scope's StructSym: the project
  // driver's inherited-member pass starts its cross-unit ancestor walk there.
  if LQualified then
  begin
    var LTy := NIL_SYM;
    // Every segment found at its written arity: the member check below
    // judges only such a chain (an impl-section `TSelfAr` beside the
    // interface's `TSelfAr<C>` is not the type `TSelfAr<C>.M` names).
    var LArityOk := True;
    for var LSegIdx := 0 to High(LQualIdents) do
    begin
      var LSeg := LQualIdents[LSegIdx];
      var LCand: Integer;
      if LTy = NIL_SYM then
        LCand := FModel.Resolve(AScope, NodeKey(LSeg))
      else if FModel.Symbols[LTy].MemberScope <> NIL_SCOPE then
        LCand := FModel.FindLocal(FModel.Symbols[LTy].MemberScope,
          NodeKey(LSeg))
      else
        LCand := NIL_SYM;
      if (LCand = NIL_SYM) or (FModel.Symbols[LCand].Kind <> skType) then
      begin
        LTy := NIL_SYM;
        Break;
      end;
      // Only the FIRST of an arity-overloaded set is registered under the
      // name, so walk the chain for the one this segment actually declares.
      if GenericArityOfSym(LCand) <> LQualArity[LSegIdx] then
      begin
        var LAlt := ArityOnChain(FModel.Symbols[LCand].NextOverload,
          LQualArity[LSegIdx]);
        if LAlt <> NIL_SYM then
          LCand := LAlt
        else
          LArityOk := False;
      end;
      // 11.1.3: a plain alias of a struct of this unit (`TA = TC`) names
      // that struct in a heading - `procedure TA.X` with no member X is
      // E2003, `procedure TA.P` the body of TC.P (dcc64 37.0, 2026-12-16).
      if FModel.Symbols[LCand].MemberScope = NIL_SCOPE then
      begin
        var LADef := TypeDefNode(LCand);
        if (LADef <> NIL_NODE) and (KindOf(LADef) = nkIdent) then
        begin
          var LTarget := FModel.Resolve(FModel.Symbols[LCand].Scope,
            NodeKey(LADef));
          if (LTarget <> NIL_SYM) and
             (FModel.Symbols[LTarget].Kind = skType) and
             (TypeDefNode(LTarget) <> NIL_NODE) and
             (KindOf(TypeDefNode(LTarget)) in [nkClassType, nkRecordType,
              nkObjectType]) and
             (GenericArityOfSym(LTarget) = 0) then
            LCand := LTarget;
        end;
      end;
      LTy := LCand;
      if FModel.Symbols[LTy].MemberScope <> NIL_SCOPE then
        FModel.JoinScope(LRoutine, FModel.Symbols[LTy].MemberScope);
    end;
    FModel.Scopes[LRoutine].StructSym := LTy;
    // ...and on the generic-parameter scope too, when the header opened one:
    // a type parameter's own scope is now that one, and the project's
    // constraint lookup walks UP from the symbol's scope looking for exactly
    // this link (see ConstraintsOfParamX). Parented outside the routine, that
    // walk would never pass through the routine scope again.
    if LGenScope <> NIL_SCOPE then
      FModel.Scopes[LGenScope].StructSym := LTy;
    // A qualified implementation that OMITS its own parameter list
    // (`procedure TFoo.Bar;` completing a class-declared `procedure Bar(
    // Index: Integer);` - legal dcc: the impl header may drop the params
    // when they exactly match the declaration) has NO nkParams child, so
    // the "Remaining children" loop below declares nothing into LRoutine -
    // the body then treats every omitted parameter name as an ordinary
    // (undeclared) reference: false E2003 (real bug, found analyzing
    // Vcl.CheckLst.pas: TCustomCheckListBox.ToggleClickCheck declares
    // `(Index: Integer)` but implements bodilessly as `ToggleClickCheck;`,
    // using `Index` freely in its body). Mirrors the SAME idiom the
    // unqualified branch below already honors for global routines - find
    // the class's own declared method (by name; for an overloaded name the
    // overload without parameters, BareHeaderTarget) and join ITS param scope
    // in, exactly like the struct's member scope is joined above.
    if (LTy <> NIL_SYM) and (LNameNode <> NIL_NODE) and
       (FModel.Symbols[LTy].MemberScope <> NIL_SCOPE) and
       (FindChildKind(ANode, nkParams) = NIL_NODE) then
    begin
      var LDeclSym := BareHeaderTarget(FModel.FindLocal(
        FModel.Symbols[LTy].MemberScope, NodeKey(LNameNode)));
      if (LDeclSym <> NIL_SYM) and
         (FModel.Symbols[LDeclSym].Kind = skRoutine) and
         (FModel.Symbols[LDeclSym].MemberScope <> NIL_SCOPE) then
        FModel.JoinScope(LRoutine, FModel.Symbols[LDeclSym].MemberScope);
    end;
    if (LTy <> NIL_SYM) and LArityOk and (LNameNode <> NIL_NODE) then
      CheckImplHeaderMember(LTy, LNameNode);
    // 14.1.1: an interface's method has no body - `procedure IFoo.P` is
    // `E2004 Identifier redeclared: 'IFoo'` at the `.` after the name
    // (dcc64 37.0, 2026-12-16).
    if (LTy <> NIL_SYM) and (Length(LQualIdents) = 1) and
       (TypeDefNode(LTy) <> NIL_NODE) and
       (KindOf(TypeDefNode(LTy)) = nkInterfaceType) then
    begin
      var LDot := FTree.Nodes[LQualIdents[0]].LastToken + 1;
      if (LDot <= High(FTree.Source.Visible)) and
         (FTree.Source.VisibleKind(LDot) = tkDot) then
      begin
        var LDotVis := FTree.Source.Visible[LDot];
        var LDotLine, LDotCol: Integer;
        FTree.Source.Files[LDotVis.FileId].OffsetToLineCol(
          FTree.Source.Files[LDotVis.FileId].Tokens[LDotVis.TokenIndex].Start,
          LDotLine, LDotCol);
        FModel.AddDiag(MakeDiag('E2004', Format(SE2004_IdentifierRedeclared,
          [NodeText(LQualIdents[0])]), LQualIdents[0], LDotVis.FileId,
          LDotLine, LDotCol));
      end;
    end;
    if (LTy = NIL_SYM) or not LArityOk then
      CheckImplQualifier(ANode, AScope, LQualIdents[0], LQualArity[0]);
  end;
  if (LNameNode <> NIL_NODE) and not LQualified then
  begin
    // An unqualified header that completes an earlier declaration - a
    // `forward` in this same scope (a program, an implementation section, a
    // routine's own declarations: 6.1.2), or, in the implementation section,
    // the interface's routine - is that declaration's implementation: link
    // to it (CompletionOf: by parameter modes and types, a header with no
    // list to the parameterless or sole declaration) instead of adding a
    // phantom symbol. `function X; external ...;` completing the interface's
    // X must not create a spurious 0-param X. A header that is itself
    // `forward` is a declaration, and completes nothing.
    var LLink := NIL_SYM;
    var LIsForward := HasDirective(ANode, 'forward');
    // One key for both lookups and the own-name check below.
    var LNameKey := NodeKey(LNameNode);
    if not LIsForward then
    begin
      LLink := CompletionOf(FModel.FindLocal(AScope, LNameKey),
        ANode, AScope, True);
      if (LLink = NIL_SYM) and (AScope = FImpl) then
        LLink := CompletionOf(FModel.FindLocal(FIntf, LNameKey),
          ANode, AScope, False);
    end;
    if LLink <> NIL_SYM then
    begin
      if LLink > High(FCompleted) then
        SetLength(FCompleted, FModel.SymCount + 64);
      FCompleted[LLink] := True;
      if FindChildKind(ANode, nkRoutineBody) <> NIL_NODE then
        FModel.Symbols[LLink].Flags := FModel.Symbols[LLink].Flags + [sfHasBody];
      MarkDeclName(LNameNode, LLink);
      // No new symbol, but dcc reports the module's own name at this header
      // too - `procedure U;` in both sections of unit U is two E2004.
      if RedeclaresOwnName(AScope, skRoutine, LNameNode, LNameKey) then
        ReportRedeclared(LNameNode);
      // Same gap as the qualified branch above, for a global routine: params
      // omitted here means nothing else ever declares them for THIS body -
      // join the matched declaration's own param scope in.
      if (FindChildKind(ANode, nkParams) = NIL_NODE) and
         (FModel.Symbols[LLink].MemberScope <> NIL_SCOPE) then
        FModel.JoinScope(LRoutine, FModel.Symbols[LLink].MemberScope);
    end
    else
    begin
      LRoutineSym := DeclareSymKeyed(AScope, skRoutine, LNameNode,
        LNameKey);
      // Parameter scope, so the typer can enumerate this routine's params
      // for overload selection / arity checks.
      FModel.Symbols[LRoutineSym].MemberScope := LRoutine;
      if LIsForward then
        FModel.Symbols[LRoutineSym].Flags :=
          FModel.Symbols[LRoutineSym].Flags + [sfForward];
      // 6.1.1: a function's heading names its result type; only a heading
      // completing an earlier declaration (above) may leave it out. A body
      // with none is `E2023 Function needs result type` at the heading
      // (dcc64 37.0, 2026-12-02), and so is an `external` one; any other
      // heading with no body the parser judges.
      if not LIsForward and
         (FTree.Source.VisibleKind(FTree.Nodes[ANode].FirstToken) = tkFunction)
         and ((FindChildKind(ANode, nkRoutineBody) <> NIL_NODE) or
         HasDirective(ANode, 'external')) and not HasResultType(ANode) then
        ReportNoResultType(LNameNode);
    end;
  end;

  // Remaining children: parameters, result type, directives, body.
  while LChild <> NIL_NODE do
  begin
    case KindOf(LChild) of
      nkParams:
        DeclareParamList(LChild, LRoutine);
      nkRoutineBody:
        begin
          // A parameter holding a name the body brings (T, Self, Result),
          // before the body's own declarations are judged. `operator` is the
          // one head that lexes as an identifier; it has a Result too.
          var LHead := FTree.Nodes[ANode].FirstToken;
          ReportHeldParam(LRoutine, LChild, (LHead >= 0) and
            ((FTree.Source.VisibleKind(LHead) = tkFunction) or
             FTree.Source.VisibleTextEquals(LHead, 'operator')) and
            not PasResultWithheld(FTree, ANode, False));
          Collect(LChild, LRoutine);
        end;
      nkGenericParams, nkDirective, nkAttrGroup:
        Collect(LChild, LRoutine);
    else
      if LResultNode <> NIL_NODE then
        Collect(LChild, LRoutine)
      else
      begin
        // First non-directive/body/generics child after params is the result
        // type (function). Record it for result-type binding.
        LResultNode := LChild;
        Collect(LChild, LRoutine);
        // Functions get the implicit `Result` variable, declared LOCALLY so
        // it shadows any same-named member of the enclosing class (real dcc
        // behavior - e.g. TMatch in System.RegularExpressions has a METHOD
        // named Result, yet `Result := ...` inside its other methods still
        // means the function result). Declared here, before the body: a
        // local or an inline var named Result is E2004 (dcc64 37.0), which
        // DeclareSym reports only against a Result already in the scope. A
        // parameter named Result is E2004 as well - once, where the body
        // starts (ReportHeldParam) - so a bodiless declaration stays silent.
        // No Result under {$X-} at the body (PasResultWithheld).
        if not PasResultWithheld(FTree, ANode, False) then
          DeclareImplicitResult(LRoutine, LResultNode);
      end;
    end;
    LChild := NextSib(LChild);
  end;

  if (LRoutineSym <> NIL_SYM) and (LResultNode <> NIL_NODE) then
    FModel.Symbols[LRoutineSym].TypeNode := LResultNode;
end;

{ Would Collect declare anything into a scope ANode (a block, a for, an
  `on` handler) opened for itself? That is: does its subtree hold a node
  whose Collect case declares into the scope it is handed, short of a node
  that opens its own scope for everything beneath it?

  Asked because such a scope is almost always empty: 490,717 block scopes on
  the client closure, 6,316 of them binding a name (memory census, 2026-09).
  An empty scope in a chain changes no lookup - it has no names, no joins,
  and the position rule (ResolveAt's DeclaredAfter) only filters names it
  holds - so a block that declares nothing leaves its nodes in the enclosing
  scope and costs no TSemaScope, no list slot and no extra level on every
  lookup walked from inside it.

  The declaring kinds are Collect's own: every case below that calls
  DeclareSym / AddSymbol / DeclareAnonStruct / a Collect* that declares with
  the scope it received. Listing one too many only keeps a scope; missing one
  would put its names in the enclosing scope, so a new declaring case in
  Collect belongs here too. }
function TPasSemaResolver.DeclaresInOwnScope(ANode: Integer): Boolean;
var
  LNode, LNext: Integer;
begin
  // A search of the subtree in a loop over the tree's links, not a recursion
  // per level: a block holding an operator chain of a few thousand terms
  // overflowed the stack here (audit A1-01). The answer has no order.
  LNode := FirstChild(ANode);
  while LNode <> NIL_NODE do
  begin
    case KindOf(LNode) of
      nkInlineVar, nkInlineConst, nkVarDecl, nkConstDecl, nkTypeDecl,
      nkLabelSec, nkUsesClause, nkVariantPart, nkRoutine, nkMethodResolution,
      nkRecordType, nkClassType, nkInterfaceType, nkObjectType, nkHelperType,
      nkEnumType, nkGenericParams:
        Exit(True);
      // Their own scope takes everything beneath them.
      nkBlock, nkForStmt, nkForInStmt, nkExceptOn, nkAnonMethod, nkProcType:
        ;
    else
      begin
        LNext := FirstChild(LNode);
        if LNext <> NIL_NODE then
        begin
          LNode := LNext;
          Continue;
        end;
      end;
    end;
    LNext := NextSib(LNode);
    while LNext = NIL_NODE do
    begin
      LNode := FTree.Nodes[LNode].Parent;
      if LNode = ANode then
        Exit(False);
      LNext := NextSib(LNode);
    end;
    LNode := LNext;
  end;
  Result := False;
end;

{ Collect's nkInlineVar / nkInlineConst, nkMethodResolution and nkExceptOn
  cases. Routines of their own for what they hold - a name array, a string:
  as locals of Collect each was set up and finalized for every node of the
  tree, and Collect runs once per node. }

procedure TPasSemaResolver.CollectInlineDecl(ANode, AScope: Integer);
var
  LName: Integer;
begin
  // 3.1.3: an inline var may declare SEVERAL names - `var V, S: string;`
  // (10.3+, dcc-verified) - and the parser already emits one nkIdent per
  // name. Only the FIRST was ever declared, so every other name read as
  // an undeclared identifier and the shared type bound to none of them
  // (real bug: System.SysUtils' `var V, S: string`, System.TypInfo's
  // `var sType, sEnum: string`).
  //
  // Same names-then-type walk DeclareNamesAndType does for a var
  // section, deliberately NOT reusing it: an inline var's tail may be
  // an INITIALIZER with no type at all (`var Name := Expr;`), and that
  // routine anchors its tail walk on the type node, so the initializer
  // would go uncollected.
  // The SOLE statement of an if / else, while, with or case branch is a
  // block of its own: `if B then var A := 1;` scopes A to that
  // statement, so a later `var A` in the enclosing block is no
  // redeclaration and a later `A` does not bind the dead one (dcc64
  // 37.0; audit B4-10).
  if (FTree.Nodes[ANode].Parent <> NIL_NODE) and
     (KindOf(FTree.Nodes[ANode].Parent) in [nkIfStmt, nkWhileStmt,
      nkWithStmt, nkCaseSel]) then
  begin
    AScope := FModel.AddScope(sckBlock, AScope, ANode);
    FNodeScope[ANode] := AScope;
  end;
  var LKind := skVar;
  if KindOf(ANode) = nkInlineConst then
    LKind := skConst;
  var LSyms: TArray<Integer> := nil;
  var LSymCount := 0;
  var LType := NIL_NODE;
  // The names carry nfName; LName ends on the first child after them.
  // A leading attribute group (`var [A] I := 1`) is visited, as a var
  // section's (DeclareNamesAndType).
  LName := FirstChild(ANode);
  while (LName <> NIL_NODE) and (KindOf(LName) = nkAttrGroup) do
  begin
    Collect(LName, AScope);
    LName := NextSib(LName);
  end;
  while (LName <> NIL_NODE) and IsDeclName(LName) do
  begin
    if LSymCount = Length(LSyms) then
      SetLength(LSyms, LSymCount * 2 + 4);
    LSyms[LSymCount] := DeclareSym(AScope, LKind, LName);
    Inc(LSymCount);
    LName := NextSib(LName);
  end;
  // The type, unless that child is the initializer: Aux 1 says the
  // last child is one, so a single child after the names is the type
  // only without it (`var X: K` / `var X := K`).
  if (LName <> NIL_NODE) and not ((FTree.Nodes[ANode].Aux = 1) and
     (NextSib(LName) = NIL_NODE)) then
    LType := LName;
  for var LIdx := 0 to LSymCount - 1 do
    FModel.Symbols[LSyms[LIdx]].TypeNode := LType;
  NotePendingAggregate(LType);
  if LKind in [skVar, skConst] then
    DeclareAnonValueType(AScope, LType);
  // Everything after the last NAME - the type expression and/or the
  // initializer - is ordinary content of this scope.
  while LName <> NIL_NODE do
  begin
    Collect(LName, AScope);
    LName := NextSib(LName);
  end;
  if LKind in [skVar, skConst] then
    DeclareAnonOrdinal(AScope, LType);
end;

procedure TPasSemaResolver.CollectMethodResolution(ANode, AScope: Integer);
var
  LChild: Integer;
begin
  { 14.2.2 `function IPersistStreamInit.Load = PersistStreamLoad;`.

    The name segments arrive as a FLAT sibling list (the routine-header
    convention, not an nkMember), and their roles are NOT the ones a
    qualified implementation header has:

      [interface] [<type args>]? [the INTERFACE's method] [class method]

    Only the first and last are names in THIS scope. The middle segment
    names a member of the interface, so resolving it here as an ordinary
    unqualified reference is guaranteed to fail - that was 6 false E2003 in
    Vcl.AxCtrls alone (`IPersistStorage.Load`, `.Save`, ...).

    It is left WITHOUT A SCOPE, the same device the unit's own name node
    uses, so no pass - intra-unit or cross - tries to resolve or report it.
    ResolveNode binds it against the interface's member scope where it can,
    which is the navigable case.

    The <...> segment is a type ARGUMENT of the implemented interface, not
    a generic parameter declaration (sec. 14.2.2's own warning), so its idents
    stay plain references. }
  var LIdents: TArray<Integer> := nil;
  LChild := FirstChild(ANode);
  while LChild <> NIL_NODE do
  begin
    if KindOf(LChild) = nkGenericParams then
    begin
      var LParam := FirstChild(LChild);
      while LParam <> NIL_NODE do
      begin
        var LP := FirstChild(LParam);   // idents + optional constraint
        while LP <> NIL_NODE do
        begin
          Collect(LP, AScope);
          LP := NextSib(LP);
        end;
        LParam := NextSib(LParam);
      end;
    end
    else if KindOf(LChild) = nkIdent then
      LIdents := LIdents + [LChild]
    else
      Collect(LChild, AScope);
    LChild := NextSib(LChild);
  end;
  for var LI := 0 to High(LIdents) do
    // First = the interface, last = this class's method: both are names in
    // AScope. Anything between belongs to the interface.
    if (LI = 0) or (LI = High(LIdents)) or (Length(LIdents) < 3) then
      Collect(LIdents[LI], AScope);
end;

procedure TPasSemaResolver.CollectExceptOn(ANode, AScope: Integer);
var
  LChild: Integer;
begin
  // 18.1.2 `on [E:] Type do stmt` - the handler variable (named form:
  // 3 children = ident, type, body) is scoped to THIS handler alone.
  // The unnamed form declares nothing and, like a block, gets no scope.
  LChild := FirstChild(ANode);
  var LNamed := (LChild <> NIL_NODE) and (KindOf(LChild) = nkIdent) and
    (NextSib(LChild) <> NIL_NODE) and
    (NextSib(NextSib(LChild)) <> NIL_NODE);
  var LOn := AScope;
  if LNamed or DeclaresInOwnScope(ANode) then
  begin
    LOn := FModel.AddScope(sckBlock, AScope, ANode);
    FNodeScope[ANode] := LOn;
  end;
  if LNamed then
  begin
    var LVar := FModel.AddSymbol(LOn, skVar, NodeText(LChild), LChild);
    FModel.Symbols[LVar].TypeNode := NextSib(LChild);
    FModel.BindName(LOn, LVar);
    MarkDeclName(LChild, LVar);
    LChild := NextSib(LChild);   // resolve from the TYPE on
  end;
  while LChild <> NIL_NODE do
  begin
    Collect(LChild, LOn);
    LChild := NextSib(LChild);
  end;
end;

procedure TPasSemaResolver.Collect(ANode, AScope: Integer);
var
  LChild, LName: Integer;
  LNodeKind: TPasNodeKind;
begin
  if ANode = NIL_NODE then
    Exit;
  LNodeKind := KindOf(ANode);
  if LNodeKind = nkBinaryOp then
  begin
    WalkOperatorChain(ANode, cwCollect, AScope);
    Exit;
  end;
  FNodeScope[ANode] := AScope;

  case LNodeKind of
    nkUsesClause:
      // Aux = 1 is a package `requires` clause - references to PACKAGES,
      // not units; resolving those as units would only poison the graph.
      if FTree.Nodes[ANode].Aux <> 1 then
      begin
        LChild := FirstChild(ANode);
        while LChild <> NIL_NODE do
        begin
          if KindOf(LChild) = nkUsesItem then
            CollectUsesItem(LChild, AScope);
          LChild := NextSib(LChild);
        end;
      end;

    nkTypeDecl:
      CollectTypeDecl(ANode, AScope);

    nkTypeSec:
      begin
        LChild := FirstChild(ANode);
        while LChild <> NIL_NODE do
        begin
          Collect(LChild, AScope);
          LChild := NextSib(LChild);
        end;
        ReportOpenForwards(ANode);
      end;

    nkVarDecl:
      if FModel.Scopes[AScope].Kind = sckStruct then
        DeclareNamesAndType(ANode, AScope, skField)
      else
        DeclareNamesAndType(ANode, AScope, skVar);

    // Reached both from CollectStruct's own fallthrough (a record's top-level
    // `case` part) and, recursively, from a branch that ends with a nested one.
    nkVariantPart:
      CollectVariantPart(ANode, AScope);

    nkConstDecl:
      begin
        // Visit the attribute group, do not merely skip it - see
        // DeclareNamesAndType and CollectTypeDecl for the same rule.
        LName := FirstChild(ANode);
        while (LName <> NIL_NODE) and (KindOf(LName) = nkAttrGroup) do
        begin
          Collect(LName, AScope);
          LName := NextSib(LName);
        end;
        if (LName <> NIL_NODE) and (KindOf(LName) = nkIdent) then
        begin
          var LSym := DeclareSym(AScope, skConst, LName);
          var LNext := NextSib(LName);
          // optional ': Type' before '='
          if (LNext <> NIL_NODE) and (SepKindAfter(LName) = tkColon) then
          begin
            FModel.Symbols[LSym].TypeNode := LNext;
            NotePendingAggregate(LNext);
            // An array or pointer type written in place is a type of its
            // own, as a variable's is (8.1.1, 3.2.2).
            DeclareAnonValueType(AScope, LNext);
            // {$J+} at the type's first token: a variable (spec 1.3.1).
            if (Length(FTree.Source.SwitchEvents) > 0) and
               FTree.Source.SwitchAt(FTree.Nodes[LNext].FirstToken, optJ) then
              FModel.Symbols[LSym].Flags :=
                FModel.Symbols[LSym].Flags + [sfWriteableConst];
          end;
          while LNext <> NIL_NODE do
          begin
            Collect(LNext, AScope);
            LNext := NextSib(LNext);
          end;
          DeclareAnonOrdinal(AScope, FModel.Symbols[LSym].TypeNode);
        end;
      end;

    nkInlineVar, nkInlineConst:
      CollectInlineDecl(ANode, AScope);

    nkLabelSec:
      begin
        // 5.6.4 `label Foo, Bar;` - declare each identifier label in the
        // enclosing (routine/program) scope. Without this nothing ever
        // produced a skLabel symbol, so the labeled statement's OWN `Foo:`
        // ident - which the parser does emit - resolved to nothing and Phase 2
        // reported a false E2003 (found on System.Generics.Defaults'
        // AnsiIdentHash, which jumps to a `notAscii` label).
        LChild := FirstChild(ANode);
        while LChild <> NIL_NODE do
        begin
          if KindOf(LChild) = nkIdent then
            DeclareSym(AScope, skLabel, LChild);
          LChild := NextSib(LChild);
        end;
      end;

    nkRoutine:
      CollectRoutine(ANode, AScope);

    nkAnonMethod:
      begin
        // An anonymous method owns its params/locals - two sibling literals
        // reusing a local name (both declaring `var LSer: ...`) must not read
        // as a redeclaration in the enclosing routine. It also owns its
        // implicit `Result` (typed by the child between the params and the
        // body): `Result := True` inside a function(...): Boolean literal
        // must NOT bind to (and type-check against) the ENCLOSING function's
        // Result. Params arrive in the same nkParams shape as a routine's -
        // declare them the same way.
        // The literal is a VALUE of a procedural type that has no name: it
        // gets an unnamed type symbol, as an inline procedural type does
        // (AnonTypeSyms), so `var F := function: TA begin ... end` types F
        // and `F().B` calls through it (audit E3-39).
        FModel.AnonTypeSyms.AddOrSetValue(ANode,
          DeclareAnonStruct(AScope, ANode));
        var LAnon := FModel.AddScope(sckRoutine, AScope, ANode);
        FNodeScope[ANode] := LAnon;
        LChild := FirstChild(ANode);
        var LFunc := False;
        while LChild <> NIL_NODE do
        begin
          if KindOf(LChild) = nkParams then
          begin
            DeclareParamList(LChild, LAnon);
            LChild := NextSib(LChild);
            Continue;
          end;
          // The result type is the child that is neither the parameters, a
          // directive (`procedure stdcall begin`) nor the body. A parameter
          // named Result is E2004, as in a named function and where its body
          // starts (17, dcc64 37.0). No Result under {$X-} (PasResultWithheld).
          if KindOf(LChild) = nkRoutineBody then
          begin
            ReportHeldParam(LAnon, LChild, LFunc);
            // 17.2.1: `function begin` - a function literal names its result
            // type (dcc64 37.0, 2026-12-16).
            if not LFunc and
               FTree.Source.VisibleTextEquals(FTree.Nodes[ANode].FirstToken,
                 'function') and not HasResultType(ANode) then
              ReportNoResultType(ANode);
          end
          else if KindOf(LChild) = nkDirective then
          begin
            // 17.2.1: a literal takes a calling convention, no `inline` and no
            // hint directive - `procedure inline begin` is `E1030 Invalid
            // compiler directive: 'INLINE'`, `platform`, `deprecated`,
            // `experimental` alike (dcc64 37.0, 2026-12-16).
            var LWord := LowerCase(NodeText(LChild));
            if (LWord = 'inline') or (LWord = 'platform') or
               (LWord = 'deprecated') or (LWord = 'experimental') then
            begin
              var LFileId, LLine, LCol: Integer;
              NodePos(LChild, LFileId, LLine, LCol);
              FModel.AddDiag(MakeDiag('E1030', 'E1030 Invalid compiler ' +
                'directive: ''' + UpperCase(LWord) + '''', LChild, LFileId,
                LLine, LCol));
            end;
          end
          else if (KindOf(LChild) <> nkDirective) and
             not PasResultWithheld(FTree, ANode, False) then
          begin
            DeclareImplicitResult(LAnon, LChild);
            LFunc := True;
          end;
          Collect(LChild, LAnon);
          LChild := NextSib(LChild);
        end;
        // A procedure literal has no result type child: still shadow the
        // enclosing function's implicit Result so it cannot leak into the
        // anonymous body (dcc: E2555). Only that one - in a procedure,
        // `Result` may be a field, a property or a local the literal
        // captures like any other name (dcc64 37.0; audit B4-16).
        var LOuterRes := FModel.Resolve(AScope, 'result');
        if (FModel.FindLocal(LAnon, 'result') = NIL_SYM) and
           (LOuterRes <> NIL_SYM) and
           (FModel.Symbols[LOuterRes].DeclNode = NIL_NODE) and
           (FModel.Symbols[LOuterRes].Kind = skVar) then
          DeclareImplicitResult(LAnon, NIL_NODE);
      end;

    nkMethodResolution:
      CollectMethodResolution(ANode, AScope);

    nkRecordType, nkClassType, nkInterfaceType, nkObjectType, nkHelperType:
      // An ANONYMOUS structured type - written inline in a declaration's type
      // slot rather than given a name, e.g. `TAB: array[0..1] of record
      // offset, minimum: Cardinal; end = (...)`. It gets a member scope like
      // any other struct, but until now no SYMBOL owned that scope, and every
      // cross-model type is a (unit, symbol) pair - so `with TAB[I] do` could
      // name the element type at all, and its fields read as undeclared. The
      // synthetic symbol is deliberately unnamed: nothing may resolve TO it by
      // name, it exists only to carry the member scope.
      CollectStruct(ANode, AScope, DeclareAnonStruct(AScope, ANode));

    nkBlock, nkForStmt, nkForInStmt, nkInitSec, nkFinalSec:
      begin
        // Inline vars are block-scoped: give each begin..end its own scope so
        // the same name in sibling blocks does not read as a redeclaration.
        // A for statement scopes the same way - its `for var I` counter or
        // `for var E in` element lives in the LOOP, so two sibling loops
        // reusing one name are not a redeclaration (dcc behavior). So does
        // the finalization section, a body of its own whose inline vars may
        // take a module-level name (RedeclaresBodyName) - in the
        // implementation scope they would clash with it. The initialization
        // section (or a unit's legacy `begin`) is a block too: its top-level
        // inline vars are visible from their declaration on, never to the
        // routines above it - one that hides a used unit's name hid it there
        // as well (audit A4-06). A module-level name is still E2004 there
        // (RedeclaresBodyName climbs to the implementation scope).
        // Only a block that declares something gets one (DeclaresInOwnScope).
        var LBlock := AScope;
        if DeclaresInOwnScope(ANode) then
        begin
          LBlock := FModel.AddScope(sckBlock, AScope, ANode);
          FNodeScope[ANode] := LBlock;
        end;
        LChild := FirstChild(ANode);
        while LChild <> NIL_NODE do
        begin
          Collect(LChild, LBlock);
          LChild := NextSib(LChild);
        end;
      end;

    nkExportsItem:
      begin
        // 1.1.3: `exports Foo(A: Integer) name 'FooI'` picks an overload by
        // its parameter list. The names in it are the list's own, as a
        // procedural type's are: declared in a scope nothing else reaches,
        // so they do not read as undeclared (dcc64 37.0 compiles it); the
        // types and the routine's name resolve as anywhere.
        LChild := FirstChild(ANode);
        while LChild <> NIL_NODE do
        begin
          if KindOf(LChild) = nkParams then
            DeclareParamList(LChild,
              FModel.AddScope(sckRoutine, AScope, ANode))
          else
            Collect(LChild, AScope);
          LChild := NextSib(LChild);
        end;
      end;
    nkProcType:
      begin
        // 6.6.1 procedural type: its parameter NAMES are declarations of the
        // signature, not references - declare them in a scope of their own
        // (nothing outside the signature can see them), so they neither leak
        // nor read as undeclared identifiers (`TNotifyEvent = procedure(
        // Sender: TObject)...` must not E2003 on Sender). Everything else
        // (param types, result type) resolves normally.
        // Written inline in a declaration's type slot (`var F: function:
        // TCls`), it gets an unnamed type symbol as an anonymous struct does
        // (DeclareAnonStruct): dcc calls `F.B` and `F().B` exactly as through
        // a named `TG = function: TCls` (6.6.1), and the call is typed through
        // the type's symbol (audit B3-38).
        // It is a procedural type like a named one (tcProc), which the
        // assignment rules read (6.6.1: `PV := 3` over `PV: procedure` is
        // E2010 'Procedure' and 'Integer').
        if (FTree.Nodes[ANode].Parent = NIL_NODE) or
           (KindOf(FTree.Nodes[ANode].Parent) <> nkTypeDecl) then
        begin
          var LProcSym := DeclareAnonStruct(AScope, ANode);
          FModel.Symbols[LProcSym].TypeCat := tcProc;
          FModel.AnonTypeSyms.AddOrSetValue(ANode, LProcSym);
        end;
        var LSig := FModel.AddScope(sckRoutine, AScope, ANode);
        FNodeScope[ANode] := LSig;
        LChild := FirstChild(ANode);
        while LChild <> NIL_NODE do
        begin
          if KindOf(LChild) = nkParams then
            DeclareParamList(LChild, LSig)
          else
            Collect(LChild, LSig);
          LChild := NextSib(LChild);
        end;
      end;

    nkExceptOn:
      CollectExceptOn(ANode, AScope);

    nkEnumType:
      CollectEnum(ANode, AScope, NIL_SYM);

    nkGenericParams:
      begin
        LChild := FirstChild(ANode);
        while LChild <> NIL_NODE do
        begin
          if KindOf(LChild) = nkGenericParam then
          begin
            // leading idents = parameter names; a trailing nkConstraint refs
            // types. An attribute group may stand before each name
            // (`<[A] K, [B] V>`, 19.3.2): its names are references.
            var LP := FirstChild(LChild);
            while (LP <> NIL_NODE) and (KindOf(LP) in [nkIdent, nkAttrGroup]) do
            begin
              if KindOf(LP) = nkIdent then
                DeclareSym(AScope, skGenericParam, LP)
              else
                Collect(LP, AScope);
              LP := NextSib(LP);
            end;
            while LP <> NIL_NODE do
            begin
              // A keyword constraint's word, kept past text demotion - see
              // TPasSemaModel.KeywordConstraints.
              if (KindOf(LP) = nkConstraint) and (FirstChild(LP) = NIL_NODE) and
                 (FTree.Nodes[LP].FirstToken >= 0) and
                 (FTree.Nodes[LP].FirstToken <= High(FTree.Source.Visible)) then
                FModel.KeywordConstraints.AddOrSetValue(LP,
                  Ord(FTree.Source.VisibleKind(FTree.Nodes[LP].FirstToken)));
              Collect(LP, AScope);
              LP := NextSib(LP);
            end;
          end;
          LChild := NextSib(LChild);
        end;
      end;

    nkAggregateField:
      begin
        // FirstChild is a FIELD NAME (`style` in `(style: 0; ...)`), never
        // an ordinary value reference - resolved directly against the
        // aggregate's target type once BindTypes has run (see
        // ResolveAggregates), same spirit as nkMember's own member name
        // (ResolveNode: "resolved via A's scope, never as a plain
        // identifier"). Left UNVISITED here (NIL_SCOPE stays), so it is
        // never an undeclared-identifier candidate regardless of whether
        // that later pass finds a match - a typo'd field name silently
        // stays unresolved rather than false-E2003ing, the same trade-off
        // the array-property index param fix already makes. Only the VALUE
        // needs ordinary Collect.
        Collect(NextSib(FirstChild(ANode)), AScope);
      end;

    nkNamedArg:
      begin
        // `Meth(Source := X)` on a late-bound (Variant) call, 4.10.1. FirstChild
        // is a DISPATCH PARAMETER NAME resolved by the automation server at run
        // time - dcc name-checks nothing there (`V.Add(Nonexistent := 1)`
        // compiles), so leaving it unvisited, NIL_SCOPE and all, is exactly
        // right: every undeclared-identifier path already skips scopeless nodes.
        // The VALUE is an ordinary expression and IS checked (dcc-verified:
        // `V.Add(Source := Undeclared1)` is E2003 on the value).
        Collect(NextSib(FirstChild(ANode)), AScope);
      end;

    nkAttribute:
      // An attribute that is not a name - `['abc']`, `[C + 1]`, `[(TA)]` - is
      // dcc's W1074 or an error, dropped with nothing in it looked up but the
      // name it starts with (`[(Undeclared)]`, `[C + Undeclared]` compile,
      // F32; `[C + 1]` names C, `[TA + 1]` is E2029 - PasAttrExprHead): the
      // rest is left unvisited, as nkNamedArg's name is.
      if PasAttrIsName(FTree, ANode) then
      begin
        LChild := FirstChild(ANode);
        while LChild <> NIL_NODE do
        begin
          Collect(LChild, AScope);
          LChild := NextSib(LChild);
        end;
      end
      else
      begin
        LChild := PasAttrExprHead(FTree, ANode);
        if LChild <> NIL_NODE then
          Collect(LChild, AScope);
      end;

    // A type written in place as a type argument (16.3.1): `TG<array[1..2] of
    // Char>`, `TG<(eA, eB)>`, `TG<set of Byte>`, `TG<^Integer>`. Each such
    // writing is a type of its own - two of them are two instantiations
    // (`A := B` over `TG<array[1..2] of Char>` twice is E2008) - so it gets
    // an unnamed type symbol here, as one in a variable's slot does, and the
    // instantiation takes it as its argument. A record or procedural one has
    // its symbol from its own case below.
    nkTypeArgs:
      begin
        LChild := FirstChild(ANode);
        if LChild <> NIL_NODE then
        begin
          Collect(LChild, AScope);
          LChild := NextSib(LChild);
        end;
        while LChild <> NIL_NODE do
        begin
          DeclareAnonTypeArg(AScope, LChild);
          LChild := NextSib(LChild);
        end;
      end;

  else
    begin
      // `@X` under {$T+} is a typed pointer `^T` (4.8) - a type no
      // declaration names, so it gets an unnamed type symbol as an inline
      // procedural type does (AnonTypeSyms); the project pass records what
      // it points at (AnonPointee). Under {$T-}, the default, it stays
      // Pointer and nothing is declared (audit E3-20).
      if (LNodeKind = nkUnaryOp) and
         (FTree.Nodes[ANode].Aux >= 0) and
         (FTree.Nodes[ANode].Aux <= High(FTree.Source.Visible)) and
         (FTree.Source.VisibleKind(FTree.Nodes[ANode].Aux) = tkAt) and
         FTree.Source.SwitchAt(FTree.Nodes[ANode].Aux, optT) then
        FModel.AnonTypeSyms.AddOrSetValue(ANode,
          DeclareAnonStruct(AScope, ANode));
      // The element type of an array written as another array (`array of
      // array of Integer`, `array[0..1] of array[0..2] of Integer`) is a
      // row type of that one declaration (8.1.2, 8.2.1): it gets an
      // unnamed type symbol as an array written in a variable's slot does,
      // and the element read through the outer array is typed by it. So is
      // a set written as the element (`array of set of Byte`: `Z[0] :=
      // [300]` is E1012 as `S := [300]` is, dcc64 37.0, 2026-12-18).
      if (LNodeKind = nkSetType) and
         (FTree.Nodes[ANode].Parent <> NIL_NODE) and
         (KindOf(FTree.Nodes[ANode].Parent) = nkArrayType) and
         (PasArrayElemNode(FTree, FTree.Nodes[ANode].Parent) = ANode) and
         not FModel.AnonTypeSyms.ContainsKey(ANode) then
        DeclareAnonValueType(AScope, ANode);
      if (LNodeKind = nkArrayType) and (FTree.Nodes[ANode].Aux <> 1) and
         (FTree.Nodes[ANode].Parent <> NIL_NODE) and
         (KindOf(FTree.Nodes[ANode].Parent) = nkArrayType) and
         (PasArrayElemNode(FTree, FTree.Nodes[ANode].Parent) = ANode) and
         not FModel.AnonTypeSyms.ContainsKey(ANode) then
        DeclareAnonValueType(AScope, ANode);
      LChild := FirstChild(ANode);
      while LChild <> NIL_NODE do
      begin
        Collect(LChild, AScope);
        LChild := NextSib(LChild);
      end;
    end;
  end;
end;

{ helpers (ch.15 sec. 15.3)

  A `class/record helper for T` declares members that behave, at every use
  site, as if they were T's own: a method of T sees the helper's members bare
  (`Result := Identity` inside TMatrix.CreateRotation, where Identity is a
  const of `TMatrixConstants = record helper for TMatrix` - System.Math.
  Vectors, the bug that prompted this), a qualified `T.Member` finds them, and
  - the other direction - the helper's OWN method bodies see T's members
  through their implicit Self (`FValue` inside a TThingHelper method).

  None of that could happen from CollectStruct: a helper may be declared
  before the type it extends, so the `for T` target is not necessarily a
  declared symbol yet while collecting. Hence a pass of its own, run once
  Collect has declared every type in the unit but before Resolve binds any
  name - the joins have to be in place before the first lookup.

  INTRA-UNIT ONLY. A helper whose target lives in another unit (a qualified
  `for Some.Unit.T`) is skipped: cross-model member injection belongs to the
  project driver's cross passes, not here. Skipping only costs reach, never
  correctness - an unresolved name is never itself a diagnostic. }

// The `for T` target of a helper: the LAST of the leading run of type
// references under the nkHelperType node. A class helper may also name a
// helper ANCESTOR (`class helper (TBase) for T`), which the parser adopts
// FIRST, so only the last reference is the extended type; members follow and
// are never bare type references, which is where the run ends.
function TPasSemaResolver.HelperForTypeRef(ANode: Integer): Integer;
var
  LChild: Integer;
begin
  Result := NIL_NODE;
  LChild := SkipAttr(FirstChild(ANode));
  while (LChild <> NIL_NODE) and
        (KindOf(LChild) in [nkIdent, nkMember, nkTypeArgs]) do
  begin
    Result := LChild;
    LChild := NextSib(LChild);
  end;
end;

procedure TPasSemaResolver.JoinHelperScopes;
var
  LIdx, LScope, LRef, LExtSym: Integer;
  LExtScopes: TArray<Integer>;   // parallel to FPendingHelpers; NIL_SCOPE = skip
  LOrder: TArray<Integer>;       // FPendingHelpers indexes in token order
  LAny: Boolean;

  // The member scope of ASym or of whatever it aliases, resolving each link by
  // NAME (see the call site for why RefMap is unavailable here). Depth-capped
  // like StructMemberScope, for the same malformed/circular-chain reason.
  function AliasedMemberScope(ASym: Integer): Integer;
  var
    LSym, LDef, LDepth: Integer;
  begin
    Result := NIL_SCOPE;
    LSym := ASym;
    for LDepth := 1 to 32 do
    begin
      if LSym = NIL_SYM then
        Exit;
      if FModel.Symbols[LSym].MemberScope <> NIL_SCOPE then
        Exit(FModel.Symbols[LSym].MemberScope);
      LDef := TypeDefNode(LSym);
      if (LDef = NIL_NODE) or (KindOf(LDef) <> nkIdent) then
        Exit;
      LSym := FModel.Resolve(FNodeScope[LDef], NodeKey(LDef));
    end;
  end;

begin
  if Length(FPendingHelpers) = 0 then
    Exit;
  SetLength(LExtScopes, Length(FPendingHelpers));
  LAny := False;
  for LIdx := 0 to High(FPendingHelpers) do
  begin
    LExtScopes[LIdx] := NIL_SCOPE;
    var LHelperScope := FModel.Symbols[FPendingHelpers[LIdx].HelperSym].MemberScope;
    if LHelperScope = NIL_SCOPE then
      Continue;
    LRef := HelperForTypeRef(FPendingHelpers[LIdx].Node);
    // Only a bare name is resolvable here (see the INTRA-UNIT note above).
    if (LRef = NIL_NODE) or (KindOf(LRef) <> nkIdent) then
      Continue;
    LExtSym := FModel.Resolve(FNodeScope[LRef], NodeKey(LRef));
    if (LExtSym = NIL_SYM) or (FModel.Symbols[LExtSym].Kind <> skType) then
      Continue;
    // Chase alias links, because the `for` target is often an ALIAS of the
    // real struct and only the struct's own symbol carries a member scope
    // (`TD2DMatrix3x2F = D2D_MATRIX_3X2_F`, helper declared for the alias
    // while the operator methods are on the underlying record -
    // Winapi.D2D1). NOT StructMemberScope: that chases via DesignatorHead,
    // i.e. RefMap, and this pass runs BEFORE ResolveNode has filled it (it
    // must - Resolve is what binds the names this join exists to serve). So
    // resolve each link by NAME instead. Bare names only, matching the
    // INTRA-UNIT guard on the `for` target above.
    var LExtScope := AliasedMemberScope(LExtSym);
    if LExtScope = NIL_SCOPE then
      Continue;
    // `TFoo = record helper for TFoo` is malformed but parses, and the name
    // resolves right back to the helper itself - joining a scope INTO ITSELF
    // would make FindLocalDeep recurse forever on every failed lookup. The
    // one shape that can do that, refused explicitly; every other join here
    // points from an extended type to a DIFFERENT helper, so the Additional
    // graph stays acyclic.
    if LExtScope = LHelperScope then
      Continue;
    LExtScopes[LIdx] := LExtScope;
    LAny := True;
  end;
  if not LAny then
    Exit;
  // Direction 1: T's members now include the helper's, so both a bare
  // reference from inside T's own methods (which join T's member scope) and
  // a qualified T.Member (ResolveNode's nkMember, via FindLocalDeep) find
  // them. ONE helper per type answers at a position (15.3.3): the one
  // declared last BEFORE it (15.3.4 - an own helper below a body does not
  // apply in it, and above a later helper the earlier one still does), and a
  // name it lacks is the type's own - never another helper's. So every
  // helper is joined, each from its declaration's token, and the lookup
  // picks one (TPasSemaModel.ActiveShadow); with no position, the last.
  // SHADOWING, not an ordinary join: a helper member hides the extended
  // type's own of the same name (15.3.3). Only this unit's Phase 1 reads the
  // join; the project's walks take the active helper from their registry
  // (TPasSemaModel.FindLocalNoHelpers), which keys own helpers by the same
  // token (TPasHelperReg.DeclTok).
  // Pending order is collection order, which is the tree's; ActiveShadow
  // needs token order, so a nested helper collected out of it is placed.
  SetLength(LOrder, Length(FPendingHelpers));
  for LIdx := 0 to High(FPendingHelpers) do
  begin
    var LPos := LIdx;
    while (LPos > 0) and
          (FTree.Nodes[FPendingHelpers[LOrder[LPos - 1]].Node].FirstToken >
           FTree.Nodes[FPendingHelpers[LIdx].Node].FirstToken) do
    begin
      LOrder[LPos] := LOrder[LPos - 1];
      Dec(LPos);
    end;
    LOrder[LPos] := LIdx;
  end;
  for LIdx in LOrder do
    if LExtScopes[LIdx] <> NIL_SCOPE then
      FModel.JoinScopeShadowing(LExtScopes[LIdx],
        FModel.Symbols[FPendingHelpers[LIdx].HelperSym].MemberScope,
        FTree.Nodes[FPendingHelpers[LIdx].Node].FirstToken);
  // Direction 2: the helper's own method BODIES see T's members through the
  // implicit Self. Those bodies are separate routine scopes (a method is
  // implemented outside the type), each tagged by CollectRoutine with the
  // struct it belongs to - so the tag is what identifies them. Joined into
  // the ROUTINE scope, deliberately NOT into the helper's member scope: the
  // latter would pair with direction 1 into a two-node cycle.
  for LScope := 0 to FModel.Scopes.Count - 1 do
    if FModel.Scopes[LScope].Kind = sckRoutine then
      for LIdx := 0 to High(FPendingHelpers) do
        if (LExtScopes[LIdx] <> NIL_SCOPE) and
           (FModel.Scopes[LScope].StructSym = FPendingHelpers[LIdx].HelperSym) then
          FModel.JoinScope(LScope, LExtScopes[LIdx]);
end;

{ resolve }

// The symbol a designator (nkIdent / nkMember / nkTypeArgs) resolved to.
function TPasSemaResolver.DesignatorHead(ANode: Integer): Integer;
var
  LLast: Integer;
begin
  case KindOf(ANode) of
    nkIdent:
      Result := FModel.RefMap[ANode];
    nkMember:
      begin
        LLast := FirstChild(ANode);
        while (LLast <> NIL_NODE) and (NextSib(LLast) <> NIL_NODE) do
          LLast := NextSib(LLast);
        if LLast <> NIL_NODE then
          Result := FModel.RefMap[LLast]
        else
          Result := NIL_SYM;
      end;
    nkTypeArgs:
      Result := DesignatorHead(FirstChild(ANode));
  else
    Result := NIL_SYM;
  end;
end;

{ The nkRoutineBody child of the node ARoutine (never NIL_NODE), NIL_NODE
  when it has none. ResolveNode asks per reference to a parameter or a local,
  and those come in runs of one routine, so the last answer is kept: the tree
  does not change under a resolver, and one resolver runs on one thread. }
function TPasSemaResolver.RoutineBodyOf(ARoutine: Integer): Integer;
begin
  if FBodyMemoFor <> ARoutine + 1 then
  begin
    FBodyMemoNode := FindChildKind(ARoutine, nkRoutineBody);
    FBodyMemoFor := ARoutine + 1;
  end;
  Result := FBodyMemoNode;
end;

{ 19.3.2, for ResolveNode: what the attribute name ANode means with the
  `Attribute` suffix its class carries, looked up as the bare name is - from
  AScope at AAtToken; NIL_SYM when nothing is named so. A routine of its own
  for the string it builds: ResolveNode runs once per node. }
function TPasSemaResolver.AttributeSuffixedSym(ANode, AScope,
  AAtToken: Integer): Integer;
begin
  Result := FModel.ResolveAt(AScope, NodeNameLower(ANode) + 'attribute',
    AAtToken);
end;

{ ResolveNode's nkMethodResolution case - a routine of its own for the
  segment array it holds, as AttributeSuffixedSym is. }
procedure TPasSemaResolver.ResolveMethodResolution(ANode: Integer);
var
  LChild, LHead: Integer;
begin
  // Segments are flat siblings; see Collect's own case for the roles. The
  // middle one has no scope, so the generic child walk of ResolveNode would
  // leave it unbound - bind it against the interface's members when the
  // interface is same-unit, which is what makes it navigable.
  var LSegs: TArray<Integer> := nil;
  LChild := FirstChild(ANode);
  while LChild <> NIL_NODE do
  begin
    if KindOf(LChild) = nkIdent then
      LSegs := LSegs + [LChild]
    else
      ResolveNode(LChild);
    LChild := NextSib(LChild);
  end;
  for var LI := 0 to High(LSegs) do
    if (LI = 0) or (LI = High(LSegs)) or (Length(LSegs) < 3) then
      ResolveNode(LSegs[LI]);
  // `function IFoo<Integer>.Get = GetInt;` - the `<...>` is a sibling
  // list, so the bare-name rule of ResolveNode took the non-generic IFoo
  // beside IFoo<T>. Arity is part of the identity (16.1.2): the type of the
  // written argument count (audit A4-04).
  if (Length(LSegs) >= 2) and (NextSib(LSegs[0]) <> NIL_NODE) and
     (KindOf(NextSib(LSegs[0])) = nkGenericParams) then
  begin
    var LWant := MethodResolutionArity(NextSib(LSegs[0]));
    var LAlt := ArityOnChain(
      FModel.Resolve(FNodeScope[LSegs[0]], NodeKey(LSegs[0])), LWant);
    if LAlt <> NIL_SYM then
      FModel.RefMap[LSegs[0]] := LAlt;
    // None of that arity here: the project's pass binds it across the
    // uses (FixCrossArity), which a wrong local binding would block.
    if (FModel.RefMap[LSegs[0]] <> NIL_SYM) and
       (GenericArityOfSym(FModel.RefMap[LSegs[0]]) <> LWant) then
      FModel.RefMap[LSegs[0]] := NIL_SYM;
  end;
  if Length(LSegs) >= 3 then
  begin
    LHead := FModel.RefMap[LSegs[0]];
    if (LHead <> NIL_SYM) and
       (FModel.Symbols[LHead].MemberScope <> NIL_SCOPE) then
      for var LI := 1 to High(LSegs) - 1 do
        FModel.RefMap[LSegs[LI]] := FModel.FindLocalDeep(
          FModel.Symbols[LHead].MemberScope, NodeKey(LSegs[LI]), 0,
          FTree.Nodes[LSegs[LI]].FirstToken);
  end;
end;

procedure TPasSemaResolver.ResolveNode(ANode: Integer);
var
  LChild, LBase, LName, LHead, LMemScope: Integer;
begin
  if ANode = NIL_NODE then
    Exit;

  case KindOf(ANode) of
    nkBinaryOp:
      begin
        WalkOperatorChain(ANode, cwResolve, NIL_SCOPE);
        Exit;
      end;
    nkIdent:
      if not FIsDeclName[ANode] and (FModel.RefMap[ANode] = NIL_SYM) then
      begin
        // Computed ONCE for the whole branch - the arity retry reuses it. A key
        // off the token, not a lowered copy: this is the analyzer's most
        // frequent lookup (6.7M per client closure, a fifth of all its heap
        // allocations while it built a string).
        // The name after `inherited` is the ANCESTOR's member (12.1.2), never
        // the class's own redeclaration: bound here when this unit's own
        // ancestry declares it; a member further up, in another unit, is the
        // project pass's to bind (it re-points what this leaves).
        var LInh := InheritedNameSym(ANode);
        if LInh <> NIL_SYM then
        begin
          FModel.RefMap[ANode] := LInh;
          Exit;
        end;
        var LKey := NodeKey(ANode);
        // The node's scope and first token, read once like the key. LSym is
        // the binding: the rules below rebind it, and it goes to RefMap once,
        // at the end of the branch - nothing they call reads RefMap.
        var LScope := FNodeScope[ANode];
        var LTok := FTree.Nodes[ANode].FirstToken;
        // ResolveAt, not Resolve: this is a REFERENCE, and a declaration of
        // a block, a routine or a unit section exists from its declaration
        // on (3.3.2, general approach point 3; an inline `var` / `const`
        // past its whole declaration, 3.1.3) - see TPasSemaModel.VisibleAt.
        // A pointer's and a class reference's target in a type section are
        // completed in that section (10.1.1, 15.2.1): read from its end.
        var LSym := FModel.ResolveAt(LScope, LKey, TargetAtToken(ANode));
        // `Self` in a method is its implicit parameter, never a member or an
        // outer declaration of that name (SelfHidesFound): left unbound, as
        // every `Self` is - the typer reads it off the enclosing struct.
        // Tested by the found name's length first, so other names pay one
        // compare.
        if (LSym <> NIL_SYM) and (Length(FModel.Symbols[LSym].Name) = 4) and
           SameText(FModel.Symbols[LSym].Name, 'Self') and
           SelfHidesFound(LScope, LSym) then
          LSym := NIL_SYM;
        // ARITY is part of a type's identity (16.1.2), and BOTH directions of
        // ignoring that are real - one third-party library's base unit sets both traps:
        // `Pointer<T>` beside the builtin `Pointer` (a BARE name must skip the
        // generic) and `Nullable` beside `Nullable<T>` (a `Name<T>` must skip
        // the non-generic). The project pass has had the rule for CROSS-unit
        // references (PreferNonGeneric / FindTypeInUsesArity); this is the same
        // rule where RefMap is actually written, which is also what ctrl+click
        // reads.
        //
        // The conditions are tested INLINE and in this order for the reason
        // PreferNonGeneric gives: the common case must cost one set membership
        // and no call. A type hit is common, a MISMATCHED one is not.
        if (LSym <> NIL_SYM) and (FModel.Symbols[LSym].Kind = skType) then
        begin
          var LWantGeneric := not IsBareTypeUse(ANode);
          if (sfGeneric in FModel.Symbols[LSym].Flags) <> LWantGeneric then
          begin
            LHead := FModel.ResolveByArityAt(LScope, LKey,
              TargetAtToken(ANode), LWantGeneric);
            // NIL_SYM = only the other arity is in scope, which is dcc's error
            // and not a reason to drop the binding we have.
            if LHead <> NIL_SYM then
              LSym := LHead;
          end;
          // Generic-vs-not is only half of 16.1.2: the COUNT is part of the
          // identity too, and a name declared at two generic arities registers
          // only its head. `TNodes<T>` and `TNodes<TKey, TValue>` (a third-party
          // Spring.Collections.Trees) both declare a nested
          // `PRedBlackTreeNode`, so binding the qualifier to the wrong arity
          // silently resolved the wrong nested type - and the only visible
          // difference was that its node record has `fKey` where the other has
          // `fPair`. Same walk the qualified-implementation-name case does
          // above; reached only for a name written WITH type arguments whose
          // count does not match, so the ordinary reference pays nothing.
          if LWantGeneric then
          begin
            var LWantArity := GenericArityOfParamsNode(
              FTree.Nodes[ANode].Parent);
            if (LSym <> NIL_SYM) and (LWantArity > 0) and
               (FModel.Symbols[LSym].Kind = skType) and
               (GenericArityOfSym(LSym) <> LWantArity) then
            begin
              var LAlt := ArityOnChain(FModel.Symbols[LSym].NextOverload,
                LWantArity);
              if LAlt <> NIL_SYM then
                LSym := LAlt;
            end;
          end;
        end;
        // An ANCESTOR named by a symbol declared FURTHER DOWN this same unit
        // is not that symbol: a heritage clause can only name a type already
        // visible (3.1.1 - a forward `TFoo = class;` is the sole way to name
        // one below). NB the forward is NOT what this test sees:
        // CollectTypeDecl re-points DeclNode to the COMPLETING declaration, so
        // the position compared here is the later one - the rule survives only
        // because naming a still-incomplete forward as an ancestor is E2086
        // anyway. Everywhere else in a type section forward references are
        // legal and normal (`PNode = ^TNode;`), which is why the rule is
        // narrowed to the heritage position rather than applied to ResolveAt.
        //
        // The shape is a compatibility SHIM, and it is a whole cluster when it
        // hits: a wizard library declares
        //   TCnAnsiMemIniFile = class(TMemIniFile) ... end;
        //   TMemIniFile = TCnAnsiMemIniFile;
        // where the ancestor is System.IniFiles' TMemIniFile and the alias
        // below re-points the NAME at the subclass. Binding the ancestor to
        // that alias made the class its own ancestor: the walk went in circles,
        // every inherited member of every user of the shim was undeclared
        // (Create/Free/ReadString/WriteInteger..., ~90 reports over 8 units).
        //
        // Dropping the binding rather than repointing it is deliberate: the
        // type that IS meant lives in another unit, and the cross-unit pass
        // (CrossResolve) is what binds an unresolved name against the uses
        // clause. This runs before it, and leaving NIL_SYM is exactly the
        // handoff that pass expects.
        // A later SIBLING of a nested type is not that handoff: the type
        // meant is an outer one of this unit, which no later pass searches -
        // `TOuter = class type TA = class(TB) ... end; TB = class ... end;
        // end` with a unit-level TB before TOuter derives TA from that TB
        // (dcc64 37.0; audit B4-11). So past a struct member the lookup goes
        // on outward.
        if (LSym <> NIL_SYM) and IsHeritageRef(ANode) and
           DeclaredAfter(LSym, ANode) then
        begin
          // Named by its forward above, completed below: `E2086 Type 'TFoo'
          // is not yet completely defined` at the ancestor's name (11.1.1,
          // 14.1.1; dcc64 37.0, 2026-12-02, cov-g5 03).
          // The row is built in a routine of its own: its diagnostic record
          // and strings, here, would give this recursive routine a
          // finalization frame on every node it visits.
          var LFwdTok: Integer;
          if (sfCompletesForward in FModel.Symbols[LSym].Flags) and
             FModel.ForwardTokens.TryGetValue(LSym, LFwdTok) and
             (LFwdTok < LTok) and (FModel.Symbols[LSym].DeclNode <> NIL_NODE) then
            ReportNotCompletelyDefined(ANode, LSym);
          var LLater := LSym;
          LSym := NIL_SYM;
          for var LHop := 1 to 32 do
          begin
            var LOwner := FModel.Symbols[LLater].Scope;
            if (LOwner = NIL_SCOPE) or
               (FModel.Scopes[LOwner].Kind <> sckStruct) or
               (FModel.Scopes[LOwner].Parent = NIL_SCOPE) then
              Break;
            // By the key: the same name as NodeNameLower's, and no string.
            LLater := FModel.ResolveAt(FModel.Scopes[LOwner].Parent, LKey,
              LTok);
            if LLater = NIL_SYM then
              Break;
            if not DeclaredAfter(LLater, ANode) then
            begin
              if FModel.Symbols[LLater].Kind = skType then
                LSym := LLater;
              Break;
            end;
          end;
        end;
        // An attribute's argument in a structured type's declaration sees
        // the type's members declared ABOVE it only: `[Tag(KO)] FX: Integer;
        // const KO = 1;` is E2003 for KO, and an outer KO declared before
        // the type is the one named (19.3.4, 3.3.2; dcc64 37.0, 2026-12-18).
        // So does every other name of that declaration - a field's type or
        // array bound, a constant's value, a method's parameter, default and
        // result types (InOwnStructDecl, 3.3.2).
        // The member found is dropped and the lookup goes on outward; what
        // it does not find there is the cross-unit pass's, or undeclared.
        // Tested by the scope kind and the position first, so the common
        // member reference - from a method body, below - pays two compares.
        if (LSym <> NIL_SYM) and (FModel.Symbols[LSym].Scope <> NIL_SCOPE) and
           (FModel.Scopes[FModel.Symbols[LSym].Scope].Kind = sckStruct) and
           DeclaredAfter(LSym, ANode) and
           (InAttributeArgs(ANode) or InOwnStructDecl(ANode, LSym, LTok)) then
        begin
          var LLater := LSym;
          LSym := NIL_SYM;
          for var LHop := 1 to 32 do
          begin
            var LOwner := FModel.Symbols[LLater].Scope;
            if (LOwner = NIL_SCOPE) or
               (FModel.Scopes[LOwner].Kind <> sckStruct) or
               (FModel.Scopes[LOwner].Parent = NIL_SCOPE) then
              Break;
            LLater := FModel.ResolveAt(FModel.Scopes[LOwner].Parent, LKey,
              LTok);
            if LLater = NIL_SYM then
              Break;
            // A class completed below whose forward stands above is in scope:
            // `Country = class;` ... `FCountry: Country;` ... `property
            // Country: Country` (a SOAP binding's generated style) names the
            // outer type, not the member below (3.3.2).
            var LFwd: Integer;
            if not DeclaredAfter(LLater, ANode) or
               ((sfCompletesForward in FModel.Symbols[LLater].Flags) and
                FModel.ForwardTokens.TryGetValue(LLater, LFwd) and
                (LFwd < LTok)) then
            begin
              LSym := LLater;
              Break;
            end;
          end;
        end;
        // A name in a parameter list - a parameter's type, a default - is not
        // one of the list's parameters: dcc looks it up outside the routine.
        // `var AuthenticateSoapResponse: authenticateSoapResponse` (a SOAP
        // client's generated style) bound the type to the parameter itself,
        // so the unit declaring the type was not used in the interface, and a
        // `uses` check said it could move to the implementation - moved, dcc
        // said E2003 on the header. Tested by token range against the list
        // the parameter is declared in, so a parameter's use in a body pays
        // one kind test. Not found here, the cross-unit pass binds it.
        // The RESULT type is outside the list too, so the range runs to the
        // body: `class operator Implicit(const specification:
        // ISpecification<T>): Specification<T>` (spring4d) bound the result
        // type to the parameter, and every `Result.fInstance` in the body was
        // a member of nothing (F46; dcc64 37.0, `function F(tfoo: Integer):
        // TFoo` compiles).
        if (LSym <> NIL_SYM) and (FModel.Symbols[LSym].Kind = skParam) then
        begin
          var LDecl := FModel.Symbols[LSym].DeclNode;
          var LList := NIL_NODE;
          if LDecl <> NIL_NODE then
            LList := FTree.Nodes[LDecl].Parent;
          if (LList <> NIL_NODE) and (KindOf(LList) = nkParam) then
            LList := FTree.Nodes[LList].Parent
          else
            LList := NIL_NODE;
          var LHeadEnd := -1;
          if (LList <> NIL_NODE) and (KindOf(LList) = nkParams) then
          begin
            LHeadEnd := FTree.Nodes[LList].LastToken;
            var LRoutine := FTree.Nodes[LList].Parent;
            if LRoutine <> NIL_NODE then
            begin
              var LBody := RoutineBodyOf(LRoutine);
              if LBody <> NIL_NODE then
                LHeadEnd := FTree.Nodes[LBody].FirstToken - 1
              else
                LHeadEnd := FTree.Nodes[LRoutine].LastToken;
            end;
          end;
          if (LList <> NIL_NODE) and (KindOf(LList) = nkParams) and
             (LTok >= FTree.Nodes[LList].FirstToken) and (LTok <= LHeadEnd) then
          begin
            var LOuter := FModel.Symbols[LSym].Scope;
            if LOuter <> NIL_SCOPE then
              LOuter := FModel.Scopes[LOuter].Parent;
            if LOuter <> NIL_SCOPE then
              LSym := FModel.ResolveAt(LOuter, LKey, LTok)
            else
              LSym := NIL_SYM;
          end;
        end;
        // The routine's LOCALS are no more the heading's than its parameters:
        // `class function Mock.From<T>(const value: T): Mock<T>` with a local
        // `mock: TMock` (spring4d's Spring.Mocking) bound the result type to
        // the variable (F46; dcc64 37.0: a local `tfoo` beside a result type
        // `TFoo` compiles). Only the routine's own generic parameters are in
        // reach there. Cheap first: a symbol of the very scope the name is
        // resolved in, that scope a routine's.
        if (LSym <> NIL_SYM) and
           (FModel.Symbols[LSym].Kind in
            [skVar, skConst, skType, skRoutine, skLabel]) and
           (FModel.Symbols[LSym].Scope = LScope) and
           (FModel.Scopes[LScope].Kind = sckRoutine) then
        begin
          var LRoutine := FModel.Scopes[LScope].OwnerNode;
          if (LRoutine <> NIL_NODE) and (KindOf(LRoutine) = nkRoutine) then
          begin
            var LBody := RoutineBodyOf(LRoutine);
            if (LBody <> NIL_NODE) and
               (LTok < FTree.Nodes[LBody].FirstToken) and
               (FModel.Scopes[LScope].Parent <> NIL_SCOPE) then
              LSym := FModel.ResolveAt(FModel.Scopes[LScope].Parent, LKey,
                LTok);
          end;
        end;
        // A member found ahead of the unit's own declarations where dcc ranks
        // it after them (spec 3.3.2; F52, F53, F54) - see RanksAfterUnit.
        if (LSym <> NIL_SYM) and RanksAfterUnit(ANode, LSym) then
        begin
          LHead := UnitDeclFirst(ANode, LKey);
          if LHead <> NIL_SYM then
            LSym := LHead;
        end;
        // 19.3.2: `[X]` is `XAttribute` wherever that is found, the bare `X`
        // only when it is found nowhere - a nearer bare name does not win
        // (DUnitX's `[Setup] procedure Setup;` is SetupAttribute, not the
        // method; dcc64 37.0, local/probe-b27). Here the unit's own scopes;
        // a bare hit is tentative, and CrossResolve takes a used unit's or
        // System's suffixed name over it.
        if IsAttributeTypeRef(ANode) then
        begin
          LHead := AttributeSuffixedSym(ANode, LScope, LTok);
          if LHead <> NIL_SYM then
            LSym := LHead;
        end;
        FModel.RefMap[ANode] := LSym;
      end;

    nkMethodResolution:
      ResolveMethodResolution(ANode);

    nkMember:
      begin
        LBase := FirstChild(ANode);
        LName := NextSib(LBase);
        ResolveNode(LBase);
        LHead := DesignatorHead(LBase);
        // A routine's MemberScope is its own parameter / local scope
        // (CollectRoutine), not a member set: `Make.Text` names a member of
        // Make's RESULT, never Make's parameter Text (6.6.1). Left unbound
        // here, the project walk types it through the result (audit A4-03).
        if (LName <> NIL_NODE) and (LHead <> NIL_SYM) and
           (FModel.Symbols[LHead].Kind <> skRoutine) then
        begin
          LMemScope := FModel.Symbols[LHead].MemberScope;
          // FindLocalDeep, not FindLocal: a struct's member scope carries a
          // joined scope only where one was deliberately injected into it -
          // today that is a helper's members (JoinHelperScopes), which a
          // qualified `TMatrix.Identity` must find exactly like a bare one.
          if LMemScope <> NIL_SCOPE then
          begin
            var LCc := FModel.FindLocalDeep(LMemScope, NodeKey(LName),
              0, FTree.Nodes[LName].FirstToken);
            // A class constructor or destructor is never what a name means
            // (15.1.5): `TFoo.Create` past TFoo's private `class constructor
            // Create` to the next overload, unbound when none is left so the
            // project walk climbs to an ancestor's (audit E3-12). `class`
            // is asked first: the cheaper test, and the one most routines
            // fail.
            while (LCc <> NIL_SYM) and
                  (FModel.Symbols[LCc].Kind = skRoutine) and
                  FModel.IsClassRoutine(LCc) and
                  (FModel.RoutineHead(LCc) in [rhConstructor, rhDestructor]) do
              LCc := FModel.Symbols[LCc].NextOverload;
            FModel.RefMap[LName] := LCc;
            // `TOuter.TInner<T>` beside a nested `TOuter.TInner`: the member
            // lookup answers with the chain head, and arity is part of the
            // identity (16.1.2). The arguments hang off the nkMember's
            // parent, not the name's, so the count is read from there. Same
            // chain walk as the bare case below; a chain with no such arity
            // keeps the head.
            var LQSym := LCc;
            if (LQSym <> NIL_SYM) and (FModel.Symbols[LQSym].Kind = skType) then
            begin
              var LQParent := FTree.Nodes[ANode].Parent;
              var LQWant := 0;
              if (LQParent <> NIL_NODE) and
                 (KindOf(LQParent) in [nkTypeArgs, nkAmbiguous]) and
                 (FirstChild(LQParent) = ANode) then
                LQWant := GenericArityOfParamsNode(LQParent);
              if GenericArityOfSym(LQSym) <> LQWant then
              begin
                var LQAlt := ArityOnChain(FModel.Symbols[LQSym].NextOverload,
                  LQWant);
                if LQAlt <> NIL_SYM then
                  FModel.RefMap[LName] := LQAlt;
              end;
            end;
          end;
        end;
        // LName resolved (or left NIL) here; do not recurse into it as an ident
        Exit;
      end;
  end;

  LChild := FirstChild(ANode);
  while LChild <> NIL_NODE do
  begin
    ResolveNode(LChild);
    LChild := NextSib(LChild);
  end;
  // `F(H < I1, I2 > (E))` (16.3.1): a head this unit declares decides the
  // reading now; another unit's is the cross typer's (CrossType.Walk).
  if KindOf(ANode) = nkAmbiguous then
  begin
    var LHeadSym := FModel.RefMap[FModel.AmbigHeadName(ANode)];
    if LHeadSym <> NIL_SYM then
    begin
      var LReading := FModel.AmbigReadingForSym(LHeadSym);
      if LReading <> arUnknown then
        FModel.AmbigReadings.AddOrSetValue(ANode, Ord(LReading));
    end;
  end;
end;

procedure TPasSemaResolver.BindTypes;
var
  LIdx, LHead: Integer;
begin
  for LIdx := 0 to FModel.SymCount - 1 do
    if FModel.Symbols[LIdx].TypeNode <> NIL_NODE then
    begin
      LHead := DesignatorHead(FModel.Symbols[LIdx].TypeNode);
      if (LHead <> NIL_SYM) and
         (FModel.Symbols[LHead].Kind in [skType, skBuiltinType, skGenericParam]) then
        FModel.Symbols[LIdx].TypeSym := LHead;
    end;
end;

{ structured typed-const/var initializers (3.2.2)

  `X: TWndClass = (style: 0; lpfnWndProc: ...)` - the parser already builds
  nkAggregate/nkAggregateField nodes (TPasParser.ParseConstInitializer) but
  nothing downstream resolved a field NAME against the target type; Collect
  left it deliberately unvisited (see the nkAggregateField case) rather than
  treat it as an ordinary value reference, so this pass is the only place
  that can still fill in the right answer - same two-phase shape as `with`
  above: type binding (BindTypes) must run first, so this runs right after.
  Here only a same-unit NAMED record type's labels: TWndClass itself lives
  in Winapi.Windows, and an array of records, an anonymous record and every
  type from another unit are TPasSemaProject.BindAggregateLabelsX's, after
  the cross-type walk (audit E3-05). }

// ATypeSym's own struct member scope, chasing through however many alias
// links sit in between (`TWndClass = TWndClassW = tagWNDCLASSW = record
// ... end;` - only tagWNDCLASSW's OWN symbol gets a MemberScope from
// CollectStruct; every alias in the chain has NIL_SCOPE). Depth-capped like
// AncestorTypeSym: real alias chains are shallow; this only guards a
// malformed/circular one.
function TPasSemaResolver.StructMemberScope(ATypeSym: Integer): Integer;
begin
  Result := AliasStructSym(ATypeSym);
  if Result <> NIL_SYM then
    Result := FModel.Symbols[Result].MemberScope
  else
    Result := NIL_SCOPE;
end;

// The symbol at the end of that alias chain that owns the member scope -
// ATypeSym itself for a struct - or NIL_SYM.
function TPasSemaResolver.AliasStructSym(ATypeSym: Integer): Integer;
var
  LSym, LDef, LDepth: Integer;
begin
  Result := NIL_SYM;
  LSym := ATypeSym;
  LDepth := 0;
  while (LSym <> NIL_SYM) and (LDepth < 32) do
  begin
    Inc(LDepth);
    if FModel.Symbols[LSym].MemberScope <> NIL_SCOPE then
      Exit(LSym);
    LDef := TypeDefNode(LSym);
    if (LDef <> NIL_NODE) and (KindOf(LDef) in [nkIdent, nkMember, nkTypeArgs])
    then
      LSym := DesignatorHead(LDef)
    else
      Exit;
  end;
end;

// Resolves every nkAggregateField name directly under AAggrNode against
// AStructScope (the target type's member scope - NIL_SCOPE if the type
// wasn't a struct at all, e.g. an array/set aggregate, in which case this
// is a no-op: those have no field names to resolve in the first place),
// recursing into a nested aggregate for a record-typed field. Plain
// (unnamed) elements sitting alongside field entries - an array-of-scalar
// or set aggregate - are untouched: ordinary expressions Collect/ResolveNode
// already resolve normally, nothing new needed there.
procedure TPasSemaResolver.ResolveAggregateAgainst(AAggrNode,
  AStructScope: Integer);
var
  LChild, LNameNode, LValue, LFieldSym: Integer;
begin
  if (AAggrNode = NIL_NODE) or (AStructScope = NIL_SCOPE) then
    Exit;
  LChild := FirstChild(AAggrNode);
  while LChild <> NIL_NODE do
  begin
    if KindOf(LChild) = nkAggregateField then
    begin
      LNameNode := FirstChild(LChild);
      if (LNameNode <> NIL_NODE) and (KindOf(LNameNode) = nkIdent) then
      begin
        LFieldSym := FModel.FindLocal(AStructScope,
          NodeKey(LNameNode));
        if LFieldSym <> NIL_SYM then
        begin
          FModel.RefMap[LNameNode] := LFieldSym;
          LValue := NextSib(LNameNode);
          if (LValue <> NIL_NODE) and (KindOf(LValue) = nkAggregate) then
            ResolveAggregateAgainst(LValue,
              StructMemberScope(FModel.Symbols[LFieldSym].TypeSym));
        end;
      end;
    end;
    LChild := NextSib(LChild);
  end;
end;

procedure TPasSemaResolver.ResolveAggregates;
var
  LIdx, LTypeSym: Integer;
begin
  for LIdx := 0 to High(FPendingAggr) do
  begin
    LTypeSym := DesignatorHead(FPendingAggr[LIdx].TypeNode);
    if LTypeSym = NIL_SYM then
      Continue;
    ResolveAggregateAgainst(FPendingAggr[LIdx].AggrNode,
      StructMemberScope(LTypeSym));
  end;
end;

{ with (ch.05 sec. 5.7)

  `with A, B do Body` opens an unqualified-name scope over A's and B's own
  members, right-to-left (B, the LAST target, wins a name both share) -
  Body sees them BEFORE the enclosing scope. This can only run as a
  SEPARATE, LATER pass, not inline in Collect/ResolveNode: it needs the
  TARGET's TYPE to find the member scope to open, and type information
  (TypeSym, bound by BindTypes from a symbol's own declared type node) is
  only available once BindTypes has run - which itself runs after
  ResolveNode. So: Collect/ResolveNode run as normal, unaware of `with`
  (a with-body's identifiers are Phase-1-unresolved exactly like any
  identifier from a not-yet-known scope); THEN, once BindTypes has bound
  declared types, ResolveWithStmts finds each target's type, opens a scope
  over its members, splices that scope into the with-body's existing scope
  chain (RepointScope), and re-runs ResolveNode over the body - which,
  thanks to ResolveNode's existing NIL_SYM guard, only fills in the NAMES
  that were still unresolved, never touching ones Phase 1 already got right. }

// ATypeSym's DIRECT ancestor's type symbol - same-unit only. CollectStruct
// never joins an ancestor's MemberScope into the descendant's own (that is
// the PROJECT-level CrossResolveInherited/FindMemberX pass's job, which also
// reaches CROSS-unit ancestors); this is a deliberately NARROWER intra-unit
// climb, giving `with` at least same-unit inherited members (a same-unit
// struct's own children lead with the heritage clause - ancestor first, any
// IMPLEMENTED INTERFACES after - CollectStruct's own nkIdent/nkMember/
// nkTypeArgs case list; the FIRST such child is always the true ancestor,
// same convention the project-level pass already uses). NIL_SYM (a
// cross-unit ancestor, or none) is the same graceful "can't fully type
// this" this whole feature already accepts elsewhere.
function TPasSemaResolver.AncestorTypeSym(ATypeSym: Integer): Integer;
var
  LScope, LChild, LHead: Integer;
begin
  Result := NIL_SYM;
  if ATypeSym = NIL_SYM then
    Exit;
  LScope := FModel.Symbols[ATypeSym].MemberScope;
  if LScope = NIL_SCOPE then
    Exit;
  LChild := FirstChild(FModel.Scopes[LScope].OwnerNode);
  while LChild <> NIL_NODE do
  begin
    if KindOf(LChild) in [nkIdent, nkMember, nkTypeArgs] then
    begin
      LHead := DesignatorHead(LChild);
      if (LHead <> NIL_SYM) and (FModel.Symbols[LHead].Kind = skType) then
        Result := LHead;
      Exit;
    end;
    LChild := NextSib(LChild);
  end;
end;

{ True when ATypeSym's member set does NOT end inside this unit: its ancestor
  chain continues where AncestorTypeSym cannot follow. For a class that is the
  common case, not the exception - an explicit ancestor declared in another
  unit (`TMy = class(TControl)`), or no clause at all, which means the implicit
  TObject (11.1.1); an interface likewise inherits IInterface (14.1.1). A
  record or a legacy object without a heritage clause has no ancestor, so its
  chain is complete.

  Asked ONLY at the point where AncestorTypeSym answers NIL_SYM, so "has a
  heritage clause" here means "has one that did not resolve to a same-unit
  type" - which is exactly the cross-unit case.

  Why it matters (5.7): a with-target member outranks every other name in
  scope, INHERITED members included. ResolveOneWithStmt opens a same-unit
  target's own scope, so the body reads as fully resolved intra-unit - yet the
  inherited members are not in that scope, and a body name that Phase 1 bound
  to a local, a parameter or the enclosing class's field of the same name kept
  that binding, confidently: `with C do Name := 'x'` with `C: TMy`,
  `TMy = class(TControl)` and a local `Name: Integer` was a false E2010, and
  neither the typer (no WithUnopened flag) nor the with pass (the node was
  bound, the body not "unopened") ever revisited it. dcc compiles that line:
  Name is TControl.Name. }
function TPasSemaResolver.AncestryLeavesUnit(ATypeSym: Integer): Boolean;
var
  LScope, LOwner, LChild: Integer;
begin
  Result := False;
  if ATypeSym = NIL_SYM then
    Exit;
  LScope := FModel.Symbols[ATypeSym].MemberScope;
  if LScope = NIL_SCOPE then
    Exit;
  LOwner := FModel.Scopes[LScope].OwnerNode;
  if LOwner = NIL_NODE then
    Exit;
  case KindOf(LOwner) of
    nkClassType, nkInterfaceType:
      Result := True;   // implicit root or an unresolved explicit ancestor
    nkObjectType:
      begin
        // No implicit root (11.5): only an unresolved explicit ancestor.
        LChild := FirstChild(LOwner);
        while LChild <> NIL_NODE do
        begin
          if KindOf(LChild) in [nkIdent, nkMember, nkTypeArgs] then
            Exit(True);
          LChild := NextSib(LChild);
        end;
      end;
  end;
end;

// The name AKey on ATypeSym's OWN member scope, or (same-unit only) an
// ancestor's - see AncestorTypeSym. Depth-capped defensively; real
// hierarchies are nowhere near this deep. A key off the name's token
// (NodeKey): hashed once for the whole ancestor climb, and no string built.
function TPasSemaResolver.FindMemberUpChain(ATypeSym: Integer;
  const AKey: TSemaKey): Integer;
var
  LScope, LDepth: Integer;
begin
  Result := NIL_SYM;
  LDepth := 0;
  while (ATypeSym <> NIL_SYM) and (LDepth < 32) do
  begin
    Inc(LDepth);
    LScope := FModel.Symbols[ATypeSym].MemberScope;
    if LScope <> NIL_SCOPE then
    begin
      Result := FModel.FindLocal(LScope, AKey);
      if Result <> NIL_SYM then
        Exit;
    end;
    ATypeSym := AncestorTypeSym(ATypeSym);
  end;
end;

// The with-TARGET's type, restricted to what BindTypes already established
// (a symbol's OWN declared type - not full expression-level inference,
// which is the intra-unit typer's job and runs even later than this pass).
// Matches the spec's own restriction that with-targets are plain designators
// (var/field/param/property/routine-result) or a type-cast, not arbitrary
// expressions - NIL_SYM for anything fancier (e.g. an inline-if) is a
// deliberate, graceful "leave it unresolved", not a regression.
//
// nkMember needs its OWN chain-walk, not a RefMap lookup: Phase 1's
// ResolveNode only resolves a TYPE-QUALIFIED member (TFoo.Bar) - an
// INSTANCE member chain (Obj.Field.Method, e.g. `FItems.Add` - the ACTUAL
// shape of the real bug report, Vcl.ComCtrls.pas's `with FItems.Add do`) is
// deliberately left NIL there; walking it is normally the PROJECT-level
// CrossType pass's job (FindMemberX), which runs long after this one unit's
// Run finishes - too late for `with`. So this recurses on the BASE's own
// type (via this same function - restricted to the same simple designator
// shapes) and looks the member up directly, rather than trusting a RefMap
// entry that was never going to be there.
{ Does ABaseNode name an ARRAY PROPERTY - a property that declares parameters?
  Then the brackets after it are ITS index list, the model already stores its
  declared type per-element, and nothing further may be peeled. Anything else
  (a field, a variable, a plain property) is a value being indexed, and if its
  type is a class the brackets mean that class's DEFAULT array property. }
function TPasSemaResolver.IsArrayPropDesignator(ABaseNode: Integer): Boolean;
var
  LSym: Integer;
begin
  LSym := DesignatorHead(ABaseNode);
  Result := (LSym <> NIL_SYM) and (FModel.Symbols[LSym].Kind = skProperty) and
    PasPropertyHasParams(FTree, FModel.Symbols[LSym].DeclNode);
end;

{ The declared type of ATypeSym's DEFAULT array property - the one indexing an
  instance of it means (13.1.2) - searched up the same-unit ancestor chain,
  NIL_SYM when the type has none. A property qualifies when it declares
  PARAMETERS and carries the `default` specifier, exactly as the project
  typer's IsDefaultArrayProp reads it; the model stores such a property's
  declared type per-ELEMENT already, so the type symbol IS the element's. }
function TPasSemaResolver.DefaultArrayPropTypeSym(ATypeSym: Integer): Integer;
var
  LScope, LDepth, LIdx, LSym: Integer;
  LSyms: TSemaSymList;
  LRedecl: string;
begin
  Result := NIL_SYM;
  LDepth := 0;
  LRedecl := '';
  while (ATypeSym <> NIL_SYM) and (LDepth < 32) do
  begin
    Inc(LDepth);
    LScope := FModel.Symbols[ATypeSym].MemberScope;
    // Past `property Items; default;` (no type of its own): the type is the
    // redeclared property's, the first typed one of that name up the chain.
    if (LRedecl <> '') and (LScope <> NIL_SCOPE) then
    begin
      LSym := FModel.FindLocal(LScope, LRedecl);
      if (LSym <> NIL_SYM) and (FModel.Symbols[LSym].Kind = skProperty) and
         (FModel.Symbols[LSym].TypeNode <> NIL_NODE) then
        Exit(FModel.Symbols[LSym].TypeSym);
    end
    else if LScope <> NIL_SCOPE then
    begin
      // The scope's OWN declaration list, not a scan of every symbol in the
      // unit: this runs per with-target, and a whole-model scan on a shared
      // path is the perf trap this codebase has hit three times. Index loop
      // and a slice compare - the for-in enumerator and the lowered copy per
      // prop-spec were both allocations on the same per-with-target path.
      LSyms := FModel.Scopes[LScope].Symbols;
      if LSyms.Count > 0 then
        for LIdx := 0 to LSyms.Count - 1 do
        begin
          LSym := LSyms[LIdx];
          // StampRetainedFlags read the bare `default` of an array property
          // or of a typeless redeclaration; it runs before the with pass.
          if (FModel.Symbols[LSym].Kind <> skProperty) or
             not (sfDefaultArrayProp in FModel.Symbols[LSym].Flags) then
            Continue;
          if FModel.Symbols[LSym].TypeNode <> NIL_NODE then
            Exit(FModel.Symbols[LSym].TypeSym);
          LRedecl := FModel.Symbols[LSym].NameLower;
          Break;
        end;
    end;
    ATypeSym := AncestorTypeSym(ATypeSym);
  end;
end;

{ The member the name ANode means when it is the name after `inherited`
  (12.1.2: `inherited Foo`, `inherited Foo(X)`, `inherited Items[I]`):
  looked up from the ANCESTOR of the struct whose method body this is, as
  WithTargetTypeSym's nkInherited case does - this unit's own ancestry only
  (FindMemberUpChain). NIL_SYM when ANode is no such name, the struct has no
  ancestor here, or the ancestry here does not declare it.
  An overload set is bound by its head, as any call's name is before its
  arguments choose: which overload the call means is the call's to decide
  (the unit typer's SelectOverload, the project pass's SelectCallTarget),
  and the name is typed by that choice, not by the head (TPasSemaTyper.
  TypeOfIdent leaves it untyped, CrossType types it from the winner). }
function TPasSemaResolver.InheritedNameSym(ANode: Integer): Integer;
var
  LUp, LParent, LScope, LAnc: Integer;
begin
  Result := NIL_SYM;
  if FInheritedSeen = 0 then
  begin
    FInheritedSeen := 1;
    for var LN := 0 to High(FTree.Nodes) do
      if FTree.Nodes[LN].Kind = nkInherited then
      begin
        FInheritedSeen := 2;
        Break;
      end;
  end;
  if FInheritedSeen = 1 then
    Exit;
  // The name is the leftmost leaf under the nkInherited.
  LUp := ANode;
  LParent := FTree.Nodes[LUp].Parent;
  while (LParent <> NIL_NODE) and
        (KindOf(LParent) in [nkCall, nkMember, nkIndex, nkTypeArgs]) and
        (FirstChild(LParent) = LUp) do
  begin
    LUp := LParent;
    LParent := FTree.Nodes[LUp].Parent;
  end;
  if (LParent = NIL_NODE) or (KindOf(LParent) <> nkInherited) or
     (FirstChild(LParent) <> LUp) then
    Exit;
  LScope := FNodeScope[ANode];
  while (LScope <> NIL_SCOPE) and
        (FModel.Scopes[LScope].StructSym = NIL_SYM) do
    LScope := FModel.Scopes[LScope].Parent;
  if LScope = NIL_SCOPE then
    Exit;
  LAnc := AncestorTypeSym(FModel.Scopes[LScope].StructSym);
  if LAnc <> NIL_SYM then
    Result := FindMemberUpChain(LAnc, NodeKey(ANode));
end;

function TPasSemaResolver.WithTargetTypeSym(ANode: Integer): Integer;
var
  LBase, LName, LHead, LBaseType, LScope: Integer;

  // A routine target is a call without arguments, so an overloaded name means
  // its parameterless overload (6.6.1): `with GetRec do` with GetRec(I): TR1
  // declared before GetRec: TR2 opens TR2 (audit A3-18, local/probe-b34 P1).
  // A record target is never re-typed by the project's with pass, so the
  // choice has to be right here.
  function ParamlessTarget(AHead: Integer): Integer;
  begin
    Result := AHead;
    if FModel.Symbols[AHead].Kind = skRoutine then
    begin
      Result := FModel.ParamlessOverload(AHead);
      if Result = NIL_SYM then
        Result := AHead;
    end;
  end;

begin
  Result := NIL_SYM;
  case KindOf(ANode) of
    // `with inherited Canvas do` (Vcl.ExtCtrls). 12.1.2: `inherited Name` names
    // a member of the ANCESTOR, so the target's type is that member's, looked up
    // from the ancestor of the struct whose method body this is. The project
    // typer has had this branch since the nkInherited fix; without it here the
    // SAME-unit case never opened its scope intra-unit - no false diagnostic
    // (the project pass covers it) but no navigation either.
    nkInherited:
      begin
        LName := FirstChild(ANode);
        if (LName = NIL_NODE) or (KindOf(LName) <> nkIdent) then
          Exit;
        LScope := FNodeScope[ANode];
        while (LScope <> NIL_SCOPE) and
              (FModel.Scopes[LScope].StructSym = NIL_SYM) do
          LScope := FModel.Scopes[LScope].Parent;
        if LScope = NIL_SCOPE then
          Exit;
        LHead := AncestorTypeSym(FModel.Scopes[LScope].StructSym);
        if LHead = NIL_SYM then
          Exit;
        LHead := FindMemberUpChain(LHead, NodeKey(LName));
        if LHead <> NIL_SYM then
          Result := FModel.Symbols[LHead].TypeSym;
      end;

    nkIdent:
      begin
        LHead := FModel.RefMap[ANode];
        if LHead = NIL_SYM then
          Exit;
        LHead := ParamlessTarget(LHead);
        case FModel.Symbols[LHead].Kind of
          skVar, skConst, skField, skParam, skRoutine, skProperty:
            Result := FModel.Symbols[LHead].TypeSym;
          // A bare class TYPE NAME is a legal target (5.7, dcc-verified:
          // `with TCanvas do Tick` reaches its class methods and class vars -
          // the same reach a `class of` reference gives). The target's type is
          // the type ITSELF; asking for its declared type, as the value kinds
          // above do, yields nothing.
          skType, skBuiltinType:
            Result := LHead;
        end;
      end;
    nkMember:
      begin
        LBase := FirstChild(ANode);
        LName := NextSib(LBase);
        if LName = NIL_NODE then
          Exit;
        LHead := FModel.RefMap[LName];
        if LHead = NIL_SYM then
        begin
          LBaseType := WithTargetTypeSym(LBase);
          if LBaseType = NIL_SYM then
            Exit;
          LHead := FindMemberUpChain(LBaseType, NodeKey(LName));
          if LHead = NIL_SYM then
            Exit;
          // Retroactively record it - the same thing CrossType would do
          // later for navigation purposes; a free correctness improvement
          // (e.g. ctrl+click on `Add` in `with FItems.Add do` now works
          // too), and keeps the upcoming ResolveNode(LBody) re-walk (which
          // recurses back through the targets - see ResolveWithStmts'
          // header) consistent with what this function already found.
          FModel.RefMap[LName] := LHead;
        end;
        LHead := ParamlessTarget(LHead);
        case FModel.Symbols[LHead].Kind of
          skVar, skConst, skField, skParam, skRoutine, skProperty:
            Result := FModel.Symbols[LHead].TypeSym;
        end;
      end;
    nkCall:
      begin
        LBase := FirstChild(ANode);
        // A cast T(Expr): the callee is a bare type name - resolves
        // directly (Phase 1 already gets a plain type-name reference
        // right, no chain-walk needed).
        if KindOf(LBase) = nkIdent then
        begin
          LHead := FModel.RefMap[LBase];
          if (LHead <> NIL_SYM) and
             (FModel.Symbols[LHead].Kind in [skType, skBuiltinType]) then
            Exit(LHead);
        end;
        // Otherwise a routine/property call (bare or parenthesized,
        // qualified or not) -> its own declared result type - same
        // designator-typing this function already does for a parenless
        // access, so just recurse on the callee.
        Result := WithTargetTypeSym(LBase);
      end;
    nkIndex:
      // `with Arr[I] do` - the ELEMENT type. By far the most common with-target
      // shape in the RTL: `with FList[Index] do` (System.WideStrings),
      // `with LVarBounds[I] do` (System.Variants), `with Entry.Aliases[High(
      // Entry.Aliases)] do` (System.TypInfo), `with NetResources^[I] do`
      // (System.AnsiStrings, index over a deref) - 27 false E2003s between
      // them.
      //
      // ElementTypeOf returns NIL_SYM when the base is NOT an array, which is
      // exactly the array-PROPERTY case: this model stores such a property's
      // declared type as its per-ELEMENT type already (CollectStruct's
      // nkPropertyDecl handling), so indexing must NOT peel a level there.
      // Hence the fallback to the pass-through.
      begin
        // An array PROPERTY's brackets yield its declared type, already the
        // element: ElementTypeOf's step 2 peeled a NAMED array type once
        // more (`Rows[0]` over `property Rows[I]: TRow`, TRow = array of
        // TCells, came out TCells; audit A4-05) - IndexResultX's rule.
        if IsArrayPropDesignator(FirstChild(ANode)) then
          Exit(WithTargetTypeSym(FirstChild(ANode)));
        Result := ElementTypeOf(FirstChild(ANode));
        // MULTI-INDEX: `with M[I, J] do` is ONE nkIndex with two index
        // children, one level per index (`M[I][J]` is two nodes of one each).
        // Over `TMatrix = array of TRow; TRow = array of TRec` the first peel
        // yields the NAMED row type, so peel it again per extra index; an
        // inline `array of array of T` was already descended to T by
        // ElementTypeOf, and a NIL_SYM answer keeps what the last peel gave.
        // Same shape the project typer fixes with IndexResultX (a reporting
        // library's `with FData[iPart, High(FData[iPart])] do X`).
        if (Result <> NIL_SYM) and not IsArrayPropDesignator(FirstChild(ANode))
        then
        begin
          LBase := NextSib(FirstChild(ANode));   // first index
          if LBase <> NIL_NODE then
            LBase := NextSib(LBase);              // second index onward
          while (LBase <> NIL_NODE) and (Result <> NIL_SYM) do
          begin
            LHead := ElementOfTypeSym(Result);
            if LHead = NIL_SYM then
              Break;
            Result := LHead;
            LBase := NextSib(LBase);
          end;
        end;
        // Not an array, but a CLASS/record with a DEFAULT array property is
        // indexable all the same, and then the element type is that
        // property's - `with Values[I - 1] do`, where Values is a
        // TcxValuesViewInfo and `property Values[Index]: TcxValueInfo ...
        // default` is what the brackets mean (a suite's filter control). The
        // pass-through below would open the COLLECTION instead, and the
        // damage is not a missing member but a WRONG binding: the collection
        // has a member named `Values` too, so the body's `Values.Separator`
        // bound to the element and lost Separator, with no diagnostic
        // anywhere near the cause. Tried before the pass-through, which
        // exists for the case where the base designator IS the array
        // property (its declared type is already per-element).
        // ...but ONLY when the base is not itself an array property, whose
        // stored type is per-element already - peeling a second level there
        // is how `with TaviFileList.Singleton.Files[Hospital_file] do` lost
        // its whole body (2447 reports on one project, from one `.inc`).
        if (Result = NIL_SYM) and
           not IsArrayPropDesignator(FirstChild(ANode)) then
          Result := DefaultArrayPropTypeSym(
            WithTargetTypeSym(FirstChild(ANode)));
        if Result = NIL_SYM then
          Result := WithTargetTypeSym(FirstChild(ANode));
      end;
    nkBinaryOp:
      // `with Obj as TSomething do` (System.Net.Socket) - the CAST's type, i.e.
      // the right operand. Only `as` qualifies; every other binary operator
      // yields a value whose type is not a with-openable struct anyway.
      //
      // Aux on nkBinaryOp is a TOKEN index, so it must be read through
      // Source.VisibleText - NOT NodeText, which takes a NODE index. Token
      // indices run well past the node count, so passing one to NodeText read
      // memory past the end of Nodes: garbage without range checks (this
      // comparison then usually said False, silently losing the cast, and the
      // junk it read varied per run - that was the source of the analyzer's
      // run-to-run non-determinism), ERangeError with them (whole unit
      // discarded as unparseable, reported as a missing unit). Every other
      // reader of Aux in the codebase already uses VisibleText.
      if (FTree.Nodes[ANode].Aux >= 0) and
         (FTree.Nodes[ANode].Aux <= High(FTree.Source.Visible)) and
         SameText(FTree.Source.VisibleText(FTree.Nodes[ANode].Aux), 'as') then
      begin
        LBase := FirstChild(ANode);
        if LBase <> NIL_NODE then
        begin
          LName := NextSib(LBase);
          if LName <> NIL_NODE then
          begin
            LHead := DesignatorHead(LName);
            if (LHead <> NIL_SYM) and
               (FModel.Symbols[LHead].Kind in [skType, skBuiltinType]) then
              Result := LHead;
          end;
        end;
      end;
    nkDeref:
      // `with SomePointer^ do` - the target's type is what the pointer POINTS
      // AT (System.Variants: `with LVarData^ do VType := ...`, LVarData being
      // a PVarData). Without this the whole with-body stayed unresolved.
      Result := PointeeTypeSym(WithTargetTypeSym(FirstChild(ANode)));
    nkParen:
      Result := WithTargetTypeSym(FirstChild(ANode));
  end;
end;

{ The element type SYMBOL of an inline `array ... of T` definition node -
  the innermost element (PasArrayInnermostElem): for `array[a, b] of T` and
  `array of array of T` this is T rather than the anonymous row, over-eager
  by one level when fewer indices are written, a shape too rare to model for
  a `with` target, and it can only find members of T instead of failing.
  NIL_SYM for `array of const` and anything that is no array. }
function TPasSemaResolver.ElemOfArrayNode(ANode: Integer): Integer;
var
  LLast: Integer;
begin
  Result := NIL_SYM;
  LLast := PasArrayInnermostElem(FTree, ANode);
  if LLast = NIL_NODE then
    Exit;
  // An ANONYMOUS element type (`array[...] of record ... end`) is a struct
  // NODE, not a designator, so DesignatorHead has nothing to read. Its
  // synthetic symbol is reachable through the member scope CollectStruct
  // hung off that node - see DeclareAnonStruct.
  if KindOf(LLast) in [nkRecordType, nkClassType, nkInterfaceType,
     nkObjectType] then
  begin
    if (LLast <= High(FNodeScope)) and (FNodeScope[LLast] <> NIL_SCOPE) then
      Result := FModel.Scopes[FNodeScope[LLast]].StructSym;
    Exit;
  end;
  Result := DesignatorHead(LLast);
end;

{ The ELEMENT type of an indexable designator, or NIL_SYM when it is not an
  array at all (which the caller reads as "leave the type alone").

  Two sources, because an array is often not a named type: the base's own
  declared type NODE may BE an inline `array[...] of T` (`LVarBounds:
  array[0..3] of TVarBound;`), which no symbol lookup can reach - nothing
  resolves an nkArrayType expression to a symbol. So try the declared node
  first, then the named type it resolves to. Alias links are chased in both
  (TArr = TInner = array of T), depth-capped like PointeeTypeSym. }
function TPasSemaResolver.ElementTypeOf(ABaseNode: Integer): Integer;
var
  LSym: Integer;
begin
  // 1. The base designator's own declared type node (inline array case).
  LSym := DesignatorHead(ABaseNode);
  if (LSym <> NIL_SYM) and (FModel.Symbols[LSym].TypeNode <> NIL_NODE) then
  begin
    Result := ElemOfArrayNode(FModel.Symbols[LSym].TypeNode);
    if Result <> NIL_SYM then
      Exit;
  end;
  // 2. The named type it resolves to, chasing aliases to a definition.
  Result := ElementOfTypeSym(WithTargetTypeSym(ABaseNode));
end;


{ Step 2 of ElementTypeOf on its own: the element type of a NAMED array type,
  chasing alias links to the `array ... of T` definition. Separate so a
  MULTI-INDEX with target can peel one level per index: `with M[I, J] do` over
  `TMatrix = array of TRow; TRow = array of TRec` is one nkIndex with two
  indices, and the first peel yields TRow, a named type this function then
  peels again. NIL_SYM when the type is not an array (or the element is an
  inline nesting, which ElemOfArrayNode already descended). }
function TPasSemaResolver.ElementOfTypeSym(ATypeSym: Integer): Integer;
var
  LSym, LDef, LDepth: Integer;
begin
  LSym := ATypeSym;
  for LDepth := 1 to 32 do
  begin
    if LSym = NIL_SYM then
      Exit(NIL_SYM);
    LDef := TypeDefNode(LSym);
    if LDef = NIL_NODE then
      Exit(NIL_SYM);
    case KindOf(LDef) of
      nkArrayType:
        Exit(ElemOfArrayNode(LDef));
      nkIdent, nkMember, nkTypeArgs:
        LSym := DesignatorHead(LDef);   // alias link - keep chasing
    else
      Exit(NIL_SYM);                    // not an array, and never will be
    end;
  end;
  Result := NIL_SYM;
end;

// The type a POINTER type points at: PVarData = ^TVarData -> TVarData,
// chasing through however many alias links sit in between (PFoo = PVarData),
// exactly like StructMemberScope does for member scopes. Depth-capped for the
// same reason - real chains are shallow, this only guards a malformed or
// circular one. NIL_SYM when ATypeSym is not a pointer type at all.
function TPasSemaResolver.PointeeTypeSym(ATypeSym: Integer): Integer;
var
  LSym, LDef, LDepth: Integer;
begin
  Result := NIL_SYM;
  LSym := ATypeSym;
  for LDepth := 1 to 32 do
  begin
    if LSym = NIL_SYM then
      Exit;
    LDef := TypeDefNode(LSym);
    if LDef = NIL_NODE then
      Exit;
    case KindOf(LDef) of
      nkPointerType:
        Exit(DesignatorHead(FirstChild(LDef)));
      nkIdent, nkMember, nkTypeArgs:
        LSym := DesignatorHead(LDef);   // alias link - keep chasing
    else
      Exit;                             // not a pointer, and never will be
    end;
  end;
end;

// Retroactively routes ANode's name resolution - and, transitively, every
// descendant that does NOT open its own scope - through ANewScope instead of
// whatever Collect originally assigned. A descendant that DOES own a scope
// (block, nested `with`, anon method, ...) only needs THAT scope's own
// Parent link reparented; everything beneath it already resolves relative to
// that scope's chain, so recursion stops there - one link fixes the whole
// subtree. Used to splice a with-target's member scope into an
// already-Collected body (see ResolveOneWithStmt).
procedure TPasSemaResolver.RepointScope(ANode, ANewScope: Integer);
var
  LChild, LOwnScope: Integer;
begin
  if ANode = NIL_NODE then
    Exit;
  LOwnScope := FNodeScope[ANode];
  // A node Collect left scopeless on purpose stays so:
  // the dispatch name of a named argument (`Ov.Add(Source := X)`, 4.10.1),
  // an aggregate's field name. Given the with scope, `with R do
  // Ov.Add(Nonexistent := 1)` resolved the OLE parameter name - a false
  // E2003, or a binding to a member (audit A4-02).
  if (LOwnScope <> NIL_SCOPE) and
     (FModel.Scopes[LOwnScope].OwnerNode = ANode) then
  begin
    FModel.Scopes[LOwnScope].Parent := ANewScope;
    Exit;
  end;
  if KindOf(ANode) = nkBinaryOp then
  begin
    WalkOperatorChain(ANode, cwRepoint, ANewScope);
    Exit;
  end;
  if LOwnScope <> NIL_SCOPE then
    FNodeScope[ANode] := ANewScope;
  LChild := FirstChild(ANode);
  while LChild <> NIL_NODE do
  begin
    RepointScope(LChild, ANewScope);
    LChild := NextSib(LChild);
  end;
end;

{ Unbinds every body name that the with scope ALSO offers, so ResolveNode's
  "only fill NIL_SYM" rule cannot leave a Phase-1 guess standing in front of a
  member. 5.7: a target member outranks EVERYTHING - dcc-verified against a
  local, a parameter and a unit-level global.

  ONE CASE THIS DOES NOT DELIVER, despite 5.7 covering it: an inline `var`
  declared INSIDE the with body's own block. Unbinding sends the name back
  through re-resolution, which starts at the block scope and simply re-finds
  that local - so the member never wins there. Only declarations OUTSIDE the
  body behave as described above.

  Without this the override only ever happened for targets this pass could NOT
  open (WithUnopened, revised later by the project's with pass); a target whose
  type IS same-unit resolvable opened its scope and then quietly kept the older
  binding. `with R do Shared := 'x'` with a local `Shared: Integer` in scope
  was a false E2010 - the shape the 5.7 bullet describes, and the one the RTL
  corpus happens never to contain.

  Skips the two node classes that are not bare references: a DECLARATION's own
  name (an inline `var Shared` in the body still declares Shared - only its USES
  bind to the member, which is exactly why dcc rejects that program), and the
  member name of `A.B`, which is resolved through A. }
procedure TPasSemaResolver.UnbindShadowedByWith(ANode, AWithScope: Integer);
var
  LChild, LParent: Integer;
begin
  if ANode = NIL_NODE then
    Exit;
  if KindOf(ANode) = nkBinaryOp then
  begin
    WalkOperatorChain(ANode, cwUnbind, AWithScope);
    Exit;
  end;
  if (KindOf(ANode) = nkIdent) and not FIsDeclName[ANode] and
     (FModel.RefMap[ANode] <> NIL_SYM) then
  begin
    LParent := FTree.Nodes[ANode].Parent;
    // A goto's target is a label, never a member (5.6.4): `with R do goto
    // Done` over a record with a field Done jumps to the label (dcc64 37.0;
    // audit B4-17).
    if (LParent = NIL_NODE) or
       ((KindOf(LParent) <> nkGotoStmt) and
        ((KindOf(LParent) <> nkMember) or (FirstChild(LParent) = ANode))) then
      if FModel.FindLocalDeep(AWithScope, NodeKey(ANode), 0,
           FTree.Nodes[ANode].FirstToken) <> NIL_SYM then
        FModel.RefMap[ANode] := NIL_SYM;
  end;
  LChild := FirstChild(ANode);
  while LChild <> NIL_NODE do
  begin
    UnbindShadowedByWith(LChild, AWithScope);
    LChild := NextSib(LChild);
  end;
end;

{ An operator chain `A + B + C + ...` is a LEFT spine of nkBinaryOp nodes as
  deep as the chain is long - the parser's operator loops are iterative, so
  nothing bounds it, and generated code (a string table, an embedded SQL text)
  writes thousands of terms. The four walks above recursed once per level, so
  about 1,900 terms overflowed the stack (audit A1-01). This walks the spine
  in a loop and recurses only into the operands, in the order the recursion
  visited them: every operator on the way down (Collect and RepointScope give
  it the scope there, as their recursion did on entry), then the operands as
  TPasTree.ChainFirst/ChainNext hand them out. An operator never owns a
  scope, so RepointScope's stop at a scope owner cannot apply on the spine. }
procedure TPasSemaResolver.WalkOperatorChain(ANode: Integer;
  AWalk: TPasChainWalk; AScope: Integer);

  procedure Visit(N: Integer);
  begin
    case AWalk of
      cwCollect: Collect(N, AScope);
      cwResolve: ResolveNode(N);
      cwRepoint: RepointScope(N, AScope);
      cwUnbind: UnbindShadowedByWith(N, AScope);
    end;
  end;

var
  LNode, LOp: Integer;
begin
  if AWalk in [cwCollect, cwRepoint] then
  begin
    LNode := ANode;
    while LNode <> NIL_NODE do
    begin
      FNodeScope[LNode] := AScope;
      LNode := FirstChild(LNode);
      if (LNode <> NIL_NODE) and (KindOf(LNode) <> nkBinaryOp) then
        LNode := NIL_NODE;
    end;
  end;
  LNode := FTree.ChainFirst(ANode, LOp);
  while LNode <> NIL_NODE do
  begin
    Visit(LNode);
    LNode := FTree.ChainNext(ANode, LOp, LNode);
  end;
end;

procedure TPasSemaResolver.ResolveOneWithStmt(AWith: Integer);
var
  LTarget, LBody, LWithScope, LTypeSym: Integer;
  LTargets: TArray<Integer>;
  LAnyUnopened: Boolean;
begin
  // Children: target1, target2, ..., targetN, body (body = last child;
  // TPasParser.ParseStatement's tkWith case, 5.7).
  LTargets := nil;
  LTarget := FirstChild(AWith);
  while (LTarget <> NIL_NODE) and (NextSib(LTarget) <> NIL_NODE) do
  begin
    LTargets := LTargets + [LTarget];
    LTarget := NextSib(LTarget);
  end;
  LBody := LTarget;
  if (LBody = NIL_NODE) or (Length(LTargets) = 0) then
    Exit;

  // One scope per with-statement. Every resolved target's members are
  // JOINED in LEFT-TO-RIGHT source order - Resolve()'s existing
  // Additional-scope walk already checks the MOST-RECENTLY-JOINED one first
  // ("uses/with priority", see TPasSemaModel.Resolve), which is exactly the
  // spec's right-to-left, last-target-wins precedence, for free. Each
  // target's OWN same-unit ancestor chain (see AncestorTypeSym) is ALSO
  // joined, root-most first / leaf last, so an inherited member is visible
  // too, and the type's OWN member of the same name still correctly shadows
  // it (its scope ends up "most recently added", checked first).
  LWithScope := NIL_SCOPE;
  LAnyUnopened := False;
  for LTarget in LTargets do
  begin
    // A target after the first is resolved INSIDE the ones before it - that is
    // the whole point of the multi-target form: `with DIB, dsbm, dsbmih do`
    // works because dsbm is a field of DIB and dsbmih a field of dsbm
    // (Vcl.Graphics does exactly this, and Vcl.Controls does
    // `with TDragDockObject(ADragObject), FDockRect do`). Resolving every
    // target in the ENCLOSING scope left the later ones unbound, and with them
    // every member of theirs in the body.
    //
    // Safe to do incrementally: the scope only ever GAINS the targets already
    // processed, and ResolveNode's NIL_SYM guard means a target Phase 1 already
    // bound correctly is left alone.
    if LWithScope <> NIL_SCOPE then
    begin
      RepointScope(LTarget, LWithScope);
      // UNBIND first, for the same reason the body is unbound: ResolveNode
      // leaves an already-bound node alone, so a later target that Phase 1
      // bound to an enclosing name of its own kept that binding even when an
      // earlier target's member of the same name must shadow it - a confident
      // WRONG member scope for the whole body, with no WithUnopened flag to
      // keep the typer quiet about it.
      UnbindShadowedByWith(LTarget, LWithScope);
      ResolveNode(LTarget);
    end;
    LTypeSym := WithTargetTypeSym(LTarget);
    if LTypeSym = NIL_SYM then
    begin
      LAnyUnopened := True;   // type not nameable intra-unit (usually: another unit)
      Continue;
    end;
    // Through same-unit alias links to the struct (`TAl = TRec`): an alias
    // has no member scope of its own, and the target stayed unopened in
    // Phase 1 (audit B4-20).
    if FModel.Symbols[LTypeSym].MemberScope = NIL_SCOPE then
    begin
      var LStructSym := AliasStructSym(LTypeSym);
      if LStructSym <> NIL_SYM then
        LTypeSym := LStructSym;
    end;
    var LChain: TArray<Integer> := nil;
    var LChainDepth := 0;
    var LNext: Integer;
    while (LTypeSym <> NIL_SYM) and (LChainDepth < 32) do
    begin
      Inc(LChainDepth);
      if FModel.Symbols[LTypeSym].MemberScope <> NIL_SCOPE then
        LChain := LChain + [LTypeSym];
      LNext := AncestorTypeSym(LTypeSym);
      // The chain ends here, but the TYPE's ancestry does not: an ancestor in
      // another unit (or the implicit TObject/IInterface) holds members this
      // scope will never contain, and any one of them may shadow a body name
      // Phase 1 bound elsewhere. So this target is only HALF open - the same
      // tentative state as a target with no nameable type at all, and it
      // needs the same two consequences (typer quiet, with pass revisits
      // bound names). See AncestryLeavesUnit for the false E2010 this cost.
      if (LNext = NIL_SYM) and AncestryLeavesUnit(LTypeSym) then
        LAnyUnopened := True;
      LTypeSym := LNext;
    end;
    if Length(LChain) = 0 then
    begin
      LAnyUnopened := True;   // named a type, but its members live elsewhere
      Continue;
    end;
    if LWithScope = NIL_SCOPE then
      LWithScope := FModel.AddScope(sckWith, FNodeScope[AWith], AWith);
    for var LI := High(LChain) downto 0 do
      FModel.JoinScope(LWithScope, FModel.Symbols[LChain[LI]].MemberScope);
  end;

  // A target this pass could not open leaves every Phase-1 binding in the body
  // TENTATIVE: one of that target's members may still shadow whatever the name
  // bound to instead (5.7 - and a with member outranks EVERYTHING, verified
  // against a class field, local, parameter, same-unit global and even an
  // inline var declared inside the body). Recorded so the typer withholds
  // judgement here and the project's with pass can revise the binding.
  // Count-tracked: in a form unit nearly every with lands here, and a grow by
  // one per statement was quadratic (audit C1-17). Trimmed and sealed when
  // ResolveWithStmts is over.
  if LAnyUnopened then
    AppendHit(FModel.WithUnopened, FWithUnopenedCount, AWith);

  if LWithScope = NIL_SCOPE then
    Exit;   // no target resolved to a real, member-bearing type - leave as-is

  UnbindShadowedByWith(LBody, LWithScope);
  RepointScope(LBody, LWithScope);
  ResolveNode(LBody);
  BindNestedToWith(LBody, LWithScope);
end;

{ A with member outranks a declaration nested INSIDE the body too (5.7): the
  body's own inline var, a nested block's, an anonymous method's parameter
  or local, an `on E: T do` variable, a `for var` counter - `with P do begin
  var X: string := 'a'; X := 5; end` writes P.X (dcc64 37.0). Re-resolution
  starts at the name's own scope and meets that declaration before the with
  scope, so a name bound to a symbol declared under the with scope is bound
  to the member instead (audit E3-06). A with nested in the body runs later
  and binds its own members over these. A loop over the tree's links: the
  body may hold an operator chain thousands of terms deep (A1-01). }
procedure TPasSemaResolver.BindNestedToWith(ABody, AWithScope: Integer);
var
  LNode, LParent, LSym, LScope, LMember, LHop: Integer;
  LInside: Boolean;
begin
  LNode := ABody;
  while LNode <> NIL_NODE do
  begin
    if (KindOf(LNode) = nkIdent) and not FIsDeclName[LNode] and
       (FModel.RefMap[LNode] <> NIL_SYM) and
       (FNodeScope[LNode] <> NIL_SCOPE) and
       (FNodeScope[LNode] <> AWithScope) then
    begin
      LParent := FTree.Nodes[LNode].Parent;
      if (LParent <> NIL_NODE) and (KindOf(LParent) <> nkGotoStmt) and
         ((KindOf(LParent) <> nkMember) or (FirstChild(LParent) = LNode)) then
      begin
        LSym := FModel.RefMap[LNode];
        LScope := FModel.Symbols[LSym].Scope;
        LInside := False;
        LHop := 0;
        while (LScope <> NIL_SCOPE) and (LHop < 256) do
        begin
          if LScope = AWithScope then
          begin
            LInside := True;
            Break;
          end;
          LScope := FModel.Scopes[LScope].Parent;
          Inc(LHop);
        end;
        // Declared under the with scope, and not one of its members.
        if LInside and (FModel.Symbols[LSym].Scope <> AWithScope) and
           (FModel.Scopes[FModel.Symbols[LSym].Scope].Kind <> sckWith) then
        begin
          LMember := FModel.FindLocalDeep(AWithScope, NodeKey(LNode), 0,
            FTree.Nodes[LNode].FirstToken);
          if LMember <> NIL_SYM then
            FModel.RefMap[LNode] := LMember;
        end;
      end;
    end;
    if FirstChild(LNode) <> NIL_NODE then
      LNode := FirstChild(LNode)
    else
    begin
      while (LNode <> ABody) and (NextSib(LNode) = NIL_NODE) do
        LNode := FTree.Nodes[LNode].Parent;
      if LNode = ABody then
        Break;
      LNode := NextSib(LNode);
    end;
  end;
end;

procedure TPasSemaResolver.ResolveWithStmts;
var
  LIdx: Integer;
begin
  // A flat forward scan over all nodes visits an OUTER with-statement before
  // any with NESTED in its body (node indices are assigned in parse order,
  // depth-first) - required for correctness: ResolveOneWithStmt's
  // RepointScope+ResolveNode(LBody) call for the outer one also re-resolves
  // the INNER with's own target expressions (ResolveNode recurses into
  // every child generically; nkWithStmt has no special case there), so by
  // the time this scan reaches the inner with, ITS targets are already
  // correctly resolved through the outer's scope.
  for LIdx := 0 to High(FTree.Nodes) do
    if KindOf(LIdx) = nkWithStmt then
      ResolveOneWithStmt(LIdx);
end;

procedure TPasSemaResolver.CollectRoot(ARoot: Integer);
var
  LChild, LNameNode, LIdx: Integer;
begin
  FNodeScope[ARoot] := FImpl;
  FEnumsUncertainFrom := MaxInt;
  for LIdx := 0 to High(FTree.Source.IncludeRefs) do
    if (FTree.Source.IncludeRefs[LIdx].IncludedFileId < 0) and
       (FTree.Source.IncludeRefs[LIdx].VisIndex < FEnumsUncertainFrom) then
      FEnumsUncertainFrom := FTree.Source.IncludeRefs[LIdx].VisIndex;
  // First child is the compilation unit's own name - a definition, not a
  // reference. Record it and leave it without a scope so no pass resolves it.
  LNameNode := FirstChild(ARoot);
  if (LNameNode <> NIL_NODE) and (KindOf(LNameNode) in [nkIdent, nkMember]) then
  begin
    FModel.UnitNameLower := PasFoldName(FTree.DottedText(LNameNode));
    FIsDeclName[LNameNode] := True;
    // Only an undotted name is declared in the module's own scope.
    if KindOf(LNameNode) = nkIdent then
      FOwnName := NodeNameLower(LNameNode);
  end
  else
    LNameNode := NIL_NODE;

  LChild := FirstChild(ARoot);
  while LChild <> NIL_NODE do
  begin
    if LChild <> LNameNode then
      case KindOf(LChild) of
        nkInterfaceSec:
          Collect(LChild, FIntf);
        nkImplementationSec:
          Collect(LChild, FImpl);
        nkFinalSec:
          begin
            // A body of its own: its inline vars get a block scope (Collect)
            // and may take any module-level name, the module's own included -
            // see RedeclaresBodyName and RedeclaresOwnName. The initialization
            // section's are a block of the implementation scope (Collect).
            FInFinalization := True;
            Collect(LChild, FImpl);
            FInFinalization := False;
          end;
        nkProgramParams:
          ; // F17: names that declare nothing and refer to nothing (1.1.1)
      else
        Collect(LChild, FImpl);   // uses / decls / init / block
      end;
    LChild := NextSib(LChild);
  end;
end;

{ 5.5.1: the counter of a `for` loop is read-only in the body - dcc reports
  `E2081 Assignment to FOR-Loop variable 'X'`. The writes are
  PasCounterWrites' (all dcc64 37.0-probed, local/probe-m-b/e315): `I := ...`,
  `Inc(I)` / `Dec(I)`, `Read(I)` / `ReadLn(F, I)`, `Val(S, I, C)`, a nested
  `for I` or `for I in`, the intrinsics bare or `System.`-qualified - against
  a counter named in the header or an inline `for var K`. Passing the counter
  to a var, out or untyped var parameter is only dcc's warning W1015 - the
  project's, with the option on (TPasSemaProject.CheckUnusedHints, StmtRows).

  Runs after ResolveNode because it works on BINDINGS, not names: the point is
  that the assignment target is the same SYMBOL the header declared or named,
  which is what makes a shadowed name in a nested scope not a false hit.

  Intra-unit by construction - a for counter is a local or an inline
  declaration, never reachable from another unit - so this needs none of the
  cross-unit machinery and cannot be gated on AllUsesResolved. }
procedure TPasSemaResolver.CheckForCounters;
var
  // Indexed by node, not a list: the test is per-node and this is a walk over
  // every node in the unit.
  LFlagged: TArray<Boolean>;
  LIdx, LSym, LBody, LChild: Integer;

  // The symbol the loop header's counter denotes: a declaration for the
  // `for var K` form, an ordinary reference otherwise.
  function CounterSym(AFor: Integer): Integer;
  var
    LFirst, LName: Integer;
  begin
    Result := NIL_SYM;
    LFirst := FirstChild(AFor);
    if LFirst = NIL_NODE then
      Exit;
    if KindOf(LFirst) = nkInlineVar then
    begin
      LName := FirstChild(LFirst);
      if (LName <> NIL_NODE) and (KindOf(LName) = nkIdent) then
        Result := FModel.RefMap[LName];
    end
    else if KindOf(LFirst) = nkIdent then
      Result := FModel.RefMap[LFirst];
  end;

  procedure Flag(ANode: Integer; const AName: string);
  var
    LFileId, LLine, LCol: Integer;
  begin
    // One report per offending node: nested loops mean the same assignment is
    // reached by more than one enclosing walk, and dcc reports it once.
    // Sized on the first, as FReported is: nearly every unit flags none, and
    // the array is as long as the tree.
    if LFlagged = nil then
      SetLength(LFlagged, Length(FTree.Nodes));
    if LFlagged[ANode] then
      Exit;
    LFlagged[ANode] := True;
    // In an unopened with body the binding is Phase 1's guess - a target's
    // member named like the counter outranks it; the typer's recheck decides
    // there (TPasSemaTyper.CheckCountersIn; audit B4-13).
    if FModel.InUnopenedWithBody(ANode) then
      Exit;
    NodePos(ANode, LFileId, LLine, LCol);
    FModel.AddDiag(MakeDiag('E2081',
      Format(SE2081_AssignToForLoopVar, [AName]), ANode, LFileId, LLine, LCol));
  end;

  // Walks a loop BODY looking for writes to ACounter.
  procedure Scan(ANode, ACounter: Integer; const AName: string);
  var
    LChild, LTarget: Integer;
  begin
    if ANode = NIL_NODE then
      Exit;
    // The intrinsics (Inc, Dec, Read, ReadLn, Val) are matched by NAME
    // rather than by symbol: they have no declaration to point at, and a
    // user routine that shadows one would not be an intrinsic call at all -
    // but it would also have to take a var parameter to matter, which is a
    // precision this check does not claim.
    for LTarget in PasCounterWrites(FTree, ANode) do
      if FModel.RefMap[LTarget] = ACounter then
        Flag(LTarget, AName);
    case KindOf(ANode) of
      nkBinaryOp:
        begin
          // An operator chain in a loop (TPasTree.ChainFirst, audit A1-01).
          LChild := FTree.ChainFirst(ANode, LTarget);
          while LChild <> NIL_NODE do
          begin
            Scan(LChild, ACounter, AName);
            LChild := FTree.ChainNext(ANode, LTarget, LChild);
          end;
          Exit;
        end;
    end;
    LChild := FirstChild(ANode);
    while LChild <> NIL_NODE do
    begin
      Scan(LChild, ACounter, AName);
      LChild := NextSib(LChild);
    end;
  end;

begin
  for LIdx := 0 to High(FTree.Nodes) do
  begin
    if not (KindOf(LIdx) in [nkForStmt, nkForInStmt]) then
      Continue;
    CheckCounterPlace(LIdx);
    LSym := CounterSym(LIdx);
    if LSym = NIL_SYM then
      Continue;
    // The body is the LAST child: counter, bounds/collection, then the
    // statement. Scanning only it keeps the header's own `I := 1` out.
    LBody := NIL_NODE;
    LChild := FirstChild(LIdx);
    while LChild <> NIL_NODE do
    begin
      LBody := LChild;
      LChild := NextSib(LChild);
    end;
    Scan(LBody, LSym, FModel.Symbols[LSym].Name);
  end;
end;

{ 5.5.1 / 5.5.2: what may be a `for` counter or a for-in element variable
  (dcc64 37.0, spec audit g3 ForCtr / ForInVar, local/probe-park/sa2-stmt
  F1): a local variable, `Result` or a value parameter of the innermost
  routine - an anonymous method is a routine of its own here. A const
  parameter is E2064; a unit- or program-level variable only dcc's W1019
  inside a routine (the project's StmtRows, with the option on) and silent
  in a main block; anything else
  is E1019 - a designator (`R.F`, `A[0]`, `P^`, `O.FI`), a field (a method's
  own, a `with` target's), a class var, a constant (typed or true), an
  enumeration's value, a var, out or
  untyped parameter, an enclosing routine's local, a threadvar, a variable
  declared `absolute`. A unit-qualified name (`Prog.G`) is the global it
  names; ANOTHER unit's variable is the project's to say (CrossType,
  CheckForCounter). }
procedure TPasSemaResolver.CheckCounterPlace(AFor: Integer);
var
  LCtr, LSym, LScope, LHere, LDecl, LParam, LFileId, LLine, LCol: Integer;
  LCode, LMsg: string;

  // The routine scope (sckRoutine, an anonymous method's too) AScope lies
  // in, NIL_SCOPE for none.
  function RoutineOf(AScope: Integer): Integer;
  begin
    Result := AScope;
    while (Result <> NIL_SCOPE) and
          (FModel.Scopes[Result].Kind <> sckRoutine) do
      Result := FModel.Scopes[Result].Parent;
  end;

  // A threadvar and a variable declared `absolute` are no counter, a
  // routine's own or the unit's, in a routine or in the main block.
  function NeverCounter(ASym: Integer): Boolean;
  var
    LVarDecl, LSec: Integer;
  begin
    Result := False;
    if (FModel.Symbols[ASym].Kind <> skVar) or
       (FModel.Symbols[ASym].DeclNode = NIL_NODE) then
      Exit;
    LVarDecl := FTree.Nodes[FModel.Symbols[ASym].DeclNode].Parent;
    if (LVarDecl = NIL_NODE) or (KindOf(LVarDecl) <> nkVarDecl) then
      Exit;
    if FTree.Nodes[LVarDecl].Aux = 1 then
      Exit(True);
    LSec := FTree.Nodes[LVarDecl].Parent;
    Result := (LSec <> NIL_NODE) and (KindOf(LSec) = nkVarSec) and
      FTree.Source.VisibleTextEquals(FTree.Nodes[LSec].FirstToken,
        'threadvar');
  end;

begin
  LCtr := FirstChild(AFor);
  if (LCtr = NIL_NODE) or (KindOf(LCtr) = nkInlineVar) then
    Exit;
  if FModel.InUnopenedWithBody(LCtr) then
    Exit;
  LCode := 'E1019';
  LMsg := SE1019_ForCounterNotLocal;
  if KindOf(LCtr) <> nkIdent then
  begin
    // `Prog.G` / `Unit.G`: the global, W1019 at most. A qualifier this
    // pass did not bind (the program's own name) says nothing either.
    if (KindOf(LCtr) = nkMember) and (FirstChild(LCtr) <> NIL_NODE) and
       (KindOf(FirstChild(LCtr)) = nkIdent) and
       ((FModel.RefMap[FirstChild(LCtr)] = NIL_SYM) or
        (FModel.Symbols[FModel.RefMap[FirstChild(LCtr)]].Kind = skUnitRef)) then
      Exit;
  end
  else
  begin
    LSym := FModel.RefMap[LCtr];
    if LSym = NIL_SYM then
      Exit;
    case FModel.Symbols[LSym].Kind of
      skField:
        ;
      skConst, skEnumValue:
        // A typed constant, a true one and an enumeration's value alike
        // (`const I = 1; ... for I := 1 to 3`; the value also E2064, dcc64
        // 37.0, 2026-12-17).
        ;
      skVar, skParam:
        begin
          LScope := FModel.Symbols[LSym].Scope;
          if (LScope = NIL_SCOPE) or
             (FModel.Scopes[LScope].Kind = sckStruct) then
            // a class var: E1019
          else if NeverCounter(LSym) then
            // a threadvar, an `absolute` variable: E1019 wherever declared
          else
          begin
            LScope := RoutineOf(LScope);
            if LScope = NIL_SCOPE then
              Exit;   // a global: W1019 in a routine, not reported
            if (AFor > High(FModel.NodeScope)) then
              Exit;
            LHere := RoutineOf(FModel.NodeScope[AFor]);
            if LScope = LHere then
            begin
              if FModel.Symbols[LSym].Kind = skVar then
                Exit;
              LDecl := FModel.Symbols[LSym].DeclNode;
              if LDecl = NIL_NODE then
                Exit;
              LParam := FTree.Nodes[LDecl].Parent;
              if (LParam = NIL_NODE) or (KindOf(LParam) <> nkParam) then
                Exit;
              if nfConst in FTree.Nodes[LParam].Flags then
              begin
                LCode := 'E2064';
                LMsg := SE2064_LeftSideCannotBeAssigned;
              end
              else if not ((nfVar in FTree.Nodes[LParam].Flags) or
                           (nfOut in FTree.Nodes[LParam].Flags)) then
                Exit;   // a value parameter
            end;
          end;
        end;
    else
      Exit;
    end;
  end;
  NodePos(LCtr, LFileId, LLine, LCol);
  FModel.AddDiag(MakeDiag(LCode, LMsg, LCtr, LFileId, LLine, LCol));
end;

{ The flat checks' shared pieces (CheckBareRaises, CheckSlicePositions). A
  flat scan also meets nodes no walk from the root reaches - the parser's
  MarkContextKeyword nkDirective nodes hang off nothing - so a hit counts only
  when its climb ends at the root. The hits are reported in source order, the
  order the recursive walks they replaced reported them in (preorder: a
  statement or a call precedes what it contains, in tokens as in the walk). }
function TPasSemaResolver.ReachesRoot(ANode: Integer): Boolean;
begin
  while FTree.Nodes[ANode].Parent <> NIL_NODE do
    ANode := FTree.Nodes[ANode].Parent;
  Result := ANode = 0;
end;

procedure TPasSemaResolver.AppendHit(var AHits: TArray<Integer>;
  var ACount: Integer; ANode: Integer);
begin
  if ACount = Length(AHits) then
    SetLength(AHits, ACount * 2 + 4);
  AHits[ACount] := ANode;
  Inc(ACount);
end;

procedure TPasSemaResolver.SortHitsBySource(var AHits: TArray<Integer>;
  ACount: Integer);
var
  LIdx, LPos, LNode: Integer;

  function Before(A, B: Integer): Boolean;
  begin
    Result := (FTree.Nodes[A].FirstToken < FTree.Nodes[B].FirstToken) or
      ((FTree.Nodes[A].FirstToken = FTree.Nodes[B].FirstToken) and (A < B));
  end;

begin
  // Insertion sort: the hits are a handful at most.
  for LIdx := 1 to ACount - 1 do
  begin
    LNode := AHits[LIdx];
    LPos := LIdx;
    while (LPos > 0) and Before(LNode, AHits[LPos - 1]) do
    begin
      AHits[LPos] := AHits[LPos - 1];
      Dec(LPos);
    end;
    AHits[LPos] := LNode;
  end;
end;

{ 18 sec. 18.3.1: a bare `raise` re-raises the in-flight exception and is only
  valid inside an exception handler - dcc reports `E2145 Re-raising an
  exception only allowed in exception handler`.

  The spec says "the analyzer must track handler context" without saying what
  that context is, so dcc32 37.0 was asked. It is purely LEXICAL, and the part
  of a `try` statement the `raise` sits in is what decides - the NEAREST one,
  not any enclosing one:

    try except try finally raise end end   error  (nearest part is `finally`)
    try finally try except raise end end   legal  (nearest part is `except`)
    try except try raise except end end    error  (nearest part is a try body)
    try try except raise end finally end   legal

  So a `finally` or a `try` body RESETS the context that an enclosing handler
  established. A plain anonymous method body does NOT - `raise` inside a
  `procedure begin ... end` written in a handler is accepted, and so is one in
  a literal with var, const or type sections. Two more boundaries end the
  climb with no handler (dcc64 37.0, local/probe-m-b/b418):
    - a named routine: a routine nested in an anonymous method's declarations
      is lexically inside the handler, and its `raise` is still E2145;
    - an anonymous method that DECLARES a routine: its whole body loses the
      context - its own `raise`, and one in a literal written inside it - while
      a plain literal around it keeps its own.
  A `try ... except` inside either gives the context back, as anywhere.

  All eight shapes above plus the `on ... do` and `else` branches and the
  literal shapes are pinned in SemaSmoke.

  Structural, like CheckForCounters, but unlike it needs no bindings at all -
  it runs on the tree alone. }
procedure TPasSemaResolver.CheckBareRaises;

  // An anonymous method whose declarations (its nkRoutineBody's children
  // before the block) hold a routine.
  function DeclaresRoutine(AAnon: Integer): Boolean;
  var
    LBody, LDecl: Integer;
  begin
    LBody := FTree.Nodes[AAnon].FirstChild;
    while LBody <> NIL_NODE do
    begin
      if FTree.Nodes[LBody].Kind = nkRoutineBody then
      begin
        LDecl := FTree.Nodes[LBody].FirstChild;
        while LDecl <> NIL_NODE do
        begin
          if FTree.Nodes[LDecl].Kind = nkRoutine then
            Exit(True);
          LDecl := FTree.Nodes[LDecl].NextSibling;
        end;
      end;
      LBody := FTree.Nodes[LBody].NextSibling;
    end;
    Result := False;
  end;

var
  LHits: TArray<Integer>;
  LCount, LIdx, LCur, LParent, LFileId, LLine, LCol: Integer;
  LInHandler: Boolean;
begin
  // One flat scan for the rare node, its context read by climbing from it
  // (audit C2-03: a recursion over every node of every unit, 84 ms over
  // 704 RTL files, for a check that almost never fires). The NEAREST try
  // statement decides, through the child of it the climb came up by: an
  // except part is a handler, the guarded block and a finally part are not.
  LHits := nil;
  LCount := 0;
  for LIdx := 0 to High(FTree.Nodes) do
  begin
    if (FTree.Nodes[LIdx].Kind <> nkRaiseStmt) or
       (FTree.Nodes[LIdx].FirstChild <> NIL_NODE) then
      Continue;   // an operand (and its `at` address) are the children
    LInHandler := False;
    LCur := LIdx;
    LParent := FTree.Nodes[LCur].Parent;
    while LParent <> NIL_NODE do
    begin
      if FTree.Nodes[LParent].Kind = nkTryStmt then
      begin
        LInHandler := (LCur <> FTree.Nodes[LParent].FirstChild) and
          (FTree.Nodes[LCur].Kind = nkExceptPart);
        Break;
      end;
      // The two boundaries besides a try part - see the header.
      if (FTree.Nodes[LParent].Kind = nkRoutine) or
         ((FTree.Nodes[LParent].Kind = nkAnonMethod) and
          DeclaresRoutine(LParent)) then
        Break;
      LCur := LParent;
      LParent := FTree.Nodes[LCur].Parent;
    end;
    if not LInHandler and ReachesRoot(LIdx) then
      AppendHit(LHits, LCount, LIdx);
  end;
  SortHitsBySource(LHits, LCount);
  for LIdx := 0 to LCount - 1 do
  begin
    NodePos(LHits[LIdx], LFileId, LLine, LCol);
    FModel.AddDiag(MakeDiag('E2145', SE2145_ReRaiseOutsideHandler,
      LHits[LIdx], LFileId, LLine, LCol));
  end;
end;

{ 17 sec. 17.3.1: an anonymous method cannot capture a parameter passed by
  reference - `var`, `out`, an untyped `const`, `const [ref]`, an open array
  of any mode - nor a routine nested in the routine around it: its frame may
  outlive the call. dcc reports `E2555 Cannot capture symbol 'X'` (dcc64
  37.0, local/probe-park/e316 C1-C11, V.dpr); a value or plain `const`
  parameter and a local are captured. A name is captured when the climb from
  it meets an nkAnonMethod before the routine (or literal) that declares the
  symbol - a literal nested in a literal included, and a routine declared
  INSIDE the literal is its own. dcc stops at the first; each symbol is
  reported once, at its first capture. A flat scan, skipped outright in a
  unit with no literal (audit E3-16). }
procedure TPasSemaResolver.CheckCaptures;

  // The routine or literal node whose parameter or nested routine ASym is;
  // NIL_NODE when ASym is neither a by-reference parameter nor a nested
  // routine.
  function CaptureOwner(ASym: Integer): Integer;
  var
    LDecl, LParam, LChild, LType: Integer;
    LByRef: Boolean;
  begin
    Result := NIL_NODE;
    LDecl := FModel.Symbols[ASym].DeclNode;
    if LDecl = NIL_NODE then
      Exit;
    case FModel.Symbols[ASym].Kind of
      skParam:
        begin
          LParam := FTree.Nodes[LDecl].Parent;
          if (LParam = NIL_NODE) or (KindOf(LParam) <> nkParam) then
            Exit;
          LByRef := FTree.Nodes[LParam].Flags * [nfVar, nfOut] <> [];
          LType := NIL_NODE;
          LChild := FirstChild(LParam);
          while LChild <> NIL_NODE do
          begin
            case KindOf(LChild) of
              nkAttrGroup:
                begin
                  var LAttr := FirstChild(LChild);
                  while LAttr <> NIL_NODE do
                  begin
                    if (KindOf(LAttr) = nkAttribute) and
                       (FTree.Nodes[LAttr].Aux = amaRef) then
                      LByRef := True;   // `const [ref] C`
                    LAttr := NextSib(LAttr);
                  end;
                end;
              nkIdent:
                if not (nfName in FTree.Nodes[LChild].Flags) and
                   (LType = NIL_NODE) then
                  LType := LChild;
            else
              if LType = NIL_NODE then
                LType := LChild;
            end;
            LChild := NextSib(LChild);
          end;
          // An untyped `const U` (a `var` / `out` one is by reference
          // already), and an open array of any mode.
          if (LType = NIL_NODE) and (nfConst in FTree.Nodes[LParam].Flags) then
            LByRef := True;
          if (LType <> NIL_NODE) and (KindOf(LType) = nkArrayType) and
             ((FTree.Nodes[LType].Aux = 1) or ((FirstChild(LType) <> NIL_NODE)
             and (NextSib(FirstChild(LType)) = NIL_NODE))) then
            LByRef := True;
          if not LByRef then
            Exit;
          Result := FTree.Nodes[LParam].Parent;   // nkParams
          if Result <> NIL_NODE then
            Result := FTree.Nodes[Result].Parent; // the routine or literal
        end;
      skRoutine:
        begin
          // A routine whose declaration is the routine node's own name, with
          // a routine or a literal around it: a nested one.
          Result := FTree.Nodes[LDecl].Parent;
          if (Result = NIL_NODE) or (KindOf(Result) <> nkRoutine) then
            Exit(NIL_NODE);
          Result := FTree.Nodes[Result].Parent;
          while (Result <> NIL_NODE) and
                not (KindOf(Result) in [nkRoutine, nkAnonMethod]) do
            Result := FTree.Nodes[Result].Parent;
        end;
    end;
  end;

var
  LHits: TArray<Integer>;
  LCount, LIdx, LSym, LOwner, LCur, LFileId, LLine, LCol: Integer;
  LSeen: TDictionary<Integer, Boolean>;
  LResultLit: TDictionary<Integer, Integer>;   // routine -> its first literal
  LAny, LUnderWith: Boolean;
begin
  LAny := False;
  for LIdx := 0 to High(FTree.Nodes) do
    if FTree.Nodes[LIdx].Kind = nkAnonMethod then
    begin
      LAny := True;
      Break;
    end;
  if not LAny then
    Exit;
  LHits := nil;
  LCount := 0;
  LSeen := TDictionary<Integer, Boolean>.Create;
  LResultLit := TDictionary<Integer, Integer>.Create;
  try
    for LIdx := 0 to High(FTree.Nodes) do
    begin
      if (FTree.Nodes[LIdx].Kind <> nkIdent) or (LIdx > High(FModel.RefMap)) then
        Continue;
      LSym := FModel.RefMap[LIdx];
      // The enclosing function's `Result` named in a procedure literal: the
      // shadow the literal's scope declares for it (Collect, nkAnonMethod -
      // no declaration, no type). Every one of the first such literal of the
      // routine is a row, at the name; a later literal adds none (17.3.1,
      // dcc64 37.0, 2026-12-02).
      if (LSym <> NIL_SYM) and (FModel.Symbols[LSym].Kind = skVar) and
         (FModel.Symbols[LSym].DeclNode = NIL_NODE) and
         (FModel.Symbols[LSym].TypeNode = NIL_NODE) and
         (FModel.Symbols[LSym].NameLower = 'result') then
      begin
        // Under `with` the name may be a target's member - one of a type
        // whose ancestry has no source too: not judged.
        LUnderWith := False;
        LCur := FTree.Nodes[LIdx].Parent;
        while (LCur <> NIL_NODE) and (KindOf(LCur) <> nkAnonMethod) do
        begin
          if KindOf(LCur) = nkWithStmt then
            LUnderWith := True;
          LCur := FTree.Nodes[LCur].Parent;
        end;
        if LUnderWith or (LCur = NIL_NODE) or not ReachesRoot(LIdx) then
          Continue;
        LOwner := FTree.Nodes[LCur].Parent;
        while (LOwner <> NIL_NODE) and (KindOf(LOwner) <> nkRoutine) do
        begin
          if KindOf(LOwner) = nkWithStmt then
            LUnderWith := True;
          LOwner := FTree.Nodes[LOwner].Parent;
        end;
        if LUnderWith or (LOwner = NIL_NODE) then
          Continue;
        var LFirst: Integer;
        if LResultLit.TryGetValue(LOwner, LFirst) then
        begin
          if LFirst <> LCur then
            Continue;
        end
        else
          LResultLit.Add(LOwner, LCur);
        AppendHit(LHits, LCount, LIdx);
        Continue;
      end;
      if (LSym = NIL_SYM) or (FModel.Symbols[LSym].DeclNode = LIdx) or
         not (FModel.Symbols[LSym].Kind in [skParam, skRoutine]) or
         LSeen.ContainsKey(LSym) then
        Continue;
      LOwner := CaptureOwner(LSym);
      if LOwner = NIL_NODE then
        Continue;
      LCur := FTree.Nodes[LIdx].Parent;
      while (LCur <> NIL_NODE) and (LCur <> LOwner) and
            (KindOf(LCur) <> nkAnonMethod) do
        LCur := FTree.Nodes[LCur].Parent;
      if (LCur = NIL_NODE) or (LCur = LOwner) or not ReachesRoot(LIdx) then
        Continue;
      LSeen.Add(LSym, True);
      AppendHit(LHits, LCount, LIdx);
    end;
  finally
    LResultLit.Free;
    LSeen.Free;
  end;
  SortHitsBySource(LHits, LCount);
  for LIdx := 0 to LCount - 1 do
  begin
    NodePos(LHits[LIdx], LFileId, LLine, LCol);
    FModel.AddDiag(MakeDiag('E2555', Format(SE2555_CannotCapture,
      [NodeText(LHits[LIdx])]), LHits[LIdx], LFileId, LLine, LCol));
  end;
end;

{ 4 sec. 4.11: `Slice(A, Count)` is valid only as an actual argument to an open-array
  parameter - dcc reports `E2193 Slice standard function only allowed as open
  array argument` anywhere else.

  dcc32 37.0 turned out to be STRICTER than the spec's wording, and in a way
  that decides how much of the rule is checkable here: an argument of a
  COMPILER INTRINSIC is never a valid position, even when that intrinsic's
  parameter really is an open array. `Insert(const Values: array of T; var
  Dest; Index)` is the strongest case and it is rejected, as are `Concat` and
  `Writeln` - so "open-array argument" means an argument of an ordinary call,
  and Slice's own arguments are excluded too (Slice is itself an intrinsic).

  What this reports, therefore, is every Slice call that is not an argument of a
  non-intrinsic call: an assignment RHS, a statement, an index base, an operand,
  an element of an array constructor, an argument of any intrinsic. All are
  dcc-verified.

  What it deliberately does NOT report is a Slice passed to an ordinary routine
  whose parameter at that position is NOT an open array (`TakesInt(Slice(A,3))`,
  `TakesDynArray(Slice(A,3))` - both E2193 under dcc). Deciding that needs the
  parameter of the SELECTED overload for a given argument index, which nothing
  here computes; CheckCalls only measures arity, and across units it bails on
  any candidate without param info. Claiming it from a single unbound guess is
  how a check like this acquires false positives, so the gap is left open and
  named rather than approximated.

  Needs RefMap, and only for the identity test: `Slice` is the seeded intrinsic
  (`sfBuiltin`) and not a user routine of that name, which would resolve
  elsewhere and be an ordinary call. }
procedure TPasSemaResolver.CheckSlicePositions;

  // Is ANode a call to the INTRINSIC of that name (not a same-named routine)?
  function IsIntrinsicCall(ANode: Integer; const ANameLower: string): Boolean;
  var
    LCallee, LSym: Integer;
  begin
    Result := False;
    if KindOf(ANode) <> nkCall then
      Exit;
    LCallee := FirstChild(ANode);
    if (LCallee = NIL_NODE) or (KindOf(LCallee) <> nkIdent) then
      Exit;
    LSym := FModel.RefMap[LCallee];
    if LSym = NIL_SYM then
      Exit;
    Result := (sfBuiltin in FModel.Symbols[LSym].Flags) and
      ((ANameLower = '') or (FModel.Symbols[LSym].NameLower = ANameLower));
  end;

  { Does argument AIndex of ACall land on an OPEN-ARRAY parameter? True also
    when the answer cannot be established, so that only a certain "no" reports.

    Certainty here means a single candidate: the callee is a plain name bound to
    a routine symbol with NO further overload and with its parameters visible in
    this unit. That deliberately skips overload sets rather than ranking them -
    picking the wrong candidate would invent a diagnostic, and `Slice` is rare
    enough that the precision is not worth the risk. Everything cross-unit
    (params in another model), every method call through a qualifier, and every
    call through a procedural variable also fall through to True. }
  function ParamTakesSlice(ACall, AIndex: Integer): Boolean;
  var
    LCallee, LSym, LScope, LParam, LSeen, LType: Integer;
  begin
    Result := True;
    LCallee := FirstChild(ACall);
    if (LCallee = NIL_NODE) or (KindOf(LCallee) <> nkIdent) then
      Exit;
    LSym := FModel.RefMap[LCallee];
    if (LSym = NIL_SYM) or (FModel.Symbols[LSym].Kind <> skRoutine) or
       (FModel.Symbols[LSym].NextOverload <> NIL_SYM) then
      Exit;
    LScope := FModel.Symbols[LSym].MemberScope;
    if (LScope = NIL_SCOPE) or (FModel.Scopes[LScope].Symbols.Count = 0) then
      Exit;   // a builtin, or params not recorded
    LSeen := 0;
    for LParam in FModel.Scopes[LScope].Symbols do
    begin
      if FModel.Symbols[LParam].Kind <> skParam then
        Continue;
      if LSeen = AIndex then
      begin
        // `array of T` written in a parameter is an OPEN array: an nkArrayType
        // with no dimension children, the single child being the element type.
        // `array of const` (Aux = 1) has none at all and is one too.
        LType := FModel.Symbols[LParam].TypeNode;
        if (LType = NIL_NODE) or (KindOf(LType) <> nkArrayType) then
          Exit(False);
        if FTree.Nodes[LType].Aux = 1 then
          Exit(True);
        Result := (FirstChild(LType) <> NIL_NODE) and
          (NextSib(FirstChild(LType)) = NIL_NODE);
        Exit;
      end;
      Inc(LSeen);
    end;
    // Fewer parameters than arguments: an arity error, not this rule's.
  end;

var
  LHits: TArray<Integer>;
  LCount, LIdx, LParent, LArg, LArgIdx, LCallee: Integer;
  LFileId, LLine, LCol: Integer;
  LOk: Boolean;
begin
  // One flat scan for the rare Slice call, judged by its parent alone (audit
  // C2-03: the recursion asked IsIntrinsicCall of every node and
  // ParamTakesSlice of every argument of every call, 94 ms over 704 RTL
  // files). Allowed only as an argument - not the callee - of an ordinary,
  // non-intrinsic call whose parameter there takes it; anything else (an
  // operand, a parenthesis, a statement, an index base) is not an argument.
  LHits := nil;
  LCount := 0;
  for LIdx := 0 to High(FTree.Nodes) do
  begin
    if not IsIntrinsicCall(LIdx, 'slice') then
      Continue;
    LParent := FTree.Nodes[LIdx].Parent;
    LOk := False;
    if (LParent <> NIL_NODE) and (KindOf(LParent) = nkCall) and
       (FirstChild(LParent) <> LIdx) and not IsIntrinsicCall(LParent, '') then
    begin
      LArgIdx := 0;
      LArg := NextSib(FirstChild(LParent));
      while (LArg <> NIL_NODE) and (LArg <> LIdx) do
      begin
        Inc(LArgIdx);
        LArg := NextSib(LArg);
      end;
      LOk := (LArg = LIdx) and ParamTakesSlice(LParent, LArgIdx);
    end;
    if not LOk and ReachesRoot(LIdx) then
      AppendHit(LHits, LCount, LIdx);
  end;
  SortHitsBySource(LHits, LCount);
  for LIdx := 0 to LCount - 1 do
  begin
    // On the CALLEE, not the call: that is the `Slice` token, and it is where
    // dcc points.
    LCallee := FirstChild(LHits[LIdx]);
    NodePos(LCallee, LFileId, LLine, LCol);
    FModel.AddDiag(MakeDiag('E2193', SE2193_SliceOutsideOpenArray,
      LCallee, LFileId, LLine, LCol));
  end;
end;

{ Directive facts other units ask of this unit's symbols, read off the tree
  ONCE while the text is here (see sfVarArgs in PasTree.Sema.Model): the
  asking unit may meet this model text-demoted. Same tests the readers made
  on the fly - a routine is variadic when the owner of its parameter scope
  has a `varargs` directive child, a property is a default array property
  when its declaration has both an index list and a `default` specifier.
  Runs right after collection: MemberScope is assigned there and nowhere
  after, and no symbol is added once Phase 1 has collected. }
{ TPasSemaModel.BuiltinShadows: the interface's unit-level names and enum
  values that a compiler seed also carries. Runs after collection (every
  interface symbol is there) and before helper scopes are joined (nothing of
  another unit is). The interface scope joins the System seed scope, so the
  seeds themselves are filtered out by their flag. }
procedure TPasSemaResolver.CollectBuiltinShadows;
var
  LNames: TArray<string>;
begin
  LNames := nil;
  FModel.EnumScopeDeep(FIntf,
    procedure(ASym, AScope: Integer)
    begin
      if (sfBuiltin in FModel.Symbols[ASym].Flags) or
         (FModel.Symbols[ASym].Kind = skUnitRef) or
         not (FModel.Scopes[AScope].Kind in [sckUnit, sckEnum]) then
        Exit;
      if FModel.FindLocal(FSys, FModel.Symbols[ASym].NameLower) = NIL_SYM then
        Exit;
      for var LName in LNames do
        if LName = FModel.Symbols[ASym].NameLower then
          Exit;
      LNames := LNames + [FModel.Symbols[ASym].NameLower];
    end);
  FModel.BuiltinShadows := LNames;
end;

procedure TPasSemaResolver.StampRetainedFlags;
var
  LSym, LNode, LChild: Integer;
  LHasParams, LHasDefault: Boolean;
begin
  for LSym := 0 to FModel.SymCount - 1 do
    case FModel.Symbols[LSym].Kind of
      skRoutine:
        begin
          if FModel.Symbols[LSym].MemberScope <> NIL_SCOPE then
          begin
            LNode := FModel.Scopes[FModel.Symbols[LSym].MemberScope].OwnerNode;
            LChild := FirstChild(LNode);
            while LChild <> NIL_NODE do
            begin
              if KindOf(LChild) = nkDirective then
              begin
                if FTree.NodeTextEquals(LChild, 'varargs') then
                  FModel.Symbols[LSym].Flags :=
                    FModel.Symbols[LSym].Flags + [sfVarArgs]
                else if FTree.NodeTextEquals(LChild, 'overload') then
                  FModel.Symbols[LSym].Flags :=
                    FModel.Symbols[LSym].Flags + [sfOverloadDirective]
                else if FTree.NodeTextEquals(LChild, 'override') then
                  FModel.Symbols[LSym].Flags :=
                    FModel.Symbols[LSym].Flags + [sfOverrideDirective];
              end;
              LChild := NextSib(LChild);
            end;
          end;
          // `inline` is written on the declaration (the routine node holding
          // the symbol's name); a parameterless routine has no member scope.
          // `overload` / `override` are read on both, as RoutineSaysOverload
          // read the first.
          LNode := FModel.Symbols[LSym].DeclNode;
          while (LNode <> NIL_NODE) and (KindOf(LNode) <> nkRoutine) do
            LNode := FTree.Nodes[LNode].Parent;
          if LNode = NIL_NODE then
            Continue;
          LChild := FirstChild(LNode);
          while LChild <> NIL_NODE do
          begin
            if KindOf(LChild) = nkDirective then
            begin
              if FTree.NodeTextEquals(LChild, 'inline') then
                FModel.Symbols[LSym].Flags :=
                  FModel.Symbols[LSym].Flags + [sfInline]
              else if FTree.NodeTextEquals(LChild, 'static') then
                FModel.Symbols[LSym].Flags :=
                  FModel.Symbols[LSym].Flags + [sfStatic]
              else if FTree.NodeTextEquals(LChild, 'overload') then
                FModel.Symbols[LSym].Flags :=
                  FModel.Symbols[LSym].Flags + [sfOverloadDirective]
              else if FTree.NodeTextEquals(LChild, 'override') then
                FModel.Symbols[LSym].Flags :=
                  FModel.Symbols[LSym].Flags + [sfOverrideDirective];
            end;
            LChild := NextSib(LChild);
          end;
        end;
      skProperty:
        begin
          LNode := FModel.Symbols[LSym].DeclNode;
          if LNode = NIL_NODE then
            Continue;
          LNode := FTree.Nodes[LNode].Parent;
          if (LNode = NIL_NODE) or (KindOf(LNode) <> nkPropertyDecl) then
            Continue;
          LHasParams := False;
          LHasDefault := False;
          LChild := FirstChild(LNode);
          while LChild <> NIL_NODE do
          begin
            if KindOf(LChild) = nkParams then
              LHasParams := True
            else if (KindOf(LChild) = nkPropSpec) and
                    SemaKeyEquals('default', NodeKey(LChild)) and
                    (FirstChild(LChild) = NIL_NODE) then
              LHasDefault := True;
            // The accessors it names (13.1.1), for PropertyHasAccessor: a
            // dispinterface's `readonly` / `writeonly` / `dispid` and an
            // `implements` delegation are no verdict - both.
            if KindOf(LChild) = nkPropSpec then
            begin
              if FTree.NodeTextEquals(LChild, 'read') then
                FModel.Symbols[LSym].Flags :=
                  FModel.Symbols[LSym].Flags + [sfReadSpec]
              else if FTree.NodeTextEquals(LChild, 'write') then
                FModel.Symbols[LSym].Flags :=
                  FModel.Symbols[LSym].Flags + [sfWriteSpec]
              else if FTree.NodeTextEquals(LChild, 'readonly') or
                      FTree.NodeTextEquals(LChild, 'writeonly') or
                      FTree.NodeTextEquals(LChild, 'dispid') or
                      FTree.NodeTextEquals(LChild, 'implements') then
                FModel.Symbols[LSym].Flags :=
                  FModel.Symbols[LSym].Flags + [sfReadSpec, sfWriteSpec];
            end;
            LChild := NextSib(LChild);
          end;
          // The bare `default;` (no value) of an array property - or of a
          // typeless redeclaration, `property Items; default;`, which makes
          // the inherited array property the default one from this class
          // down (dcc64 37.0; audit E3-09). `default 0` is a value spec.
          if LHasDefault and
             (LHasParams or (FModel.Symbols[LSym].TypeNode = NIL_NODE)) then
            FModel.Symbols[LSym].Flags :=
              FModel.Symbols[LSym].Flags + [sfDefaultArrayProp];
        end;
    end;
end;

// 6.2: a parameter list naming one parameter twice is E2004 at the second
// name and, where a body follows, again at the body's first token - dcc
// declares the list a second time there (dcc64 37.0, 2026-12-15). Not on
// the heading's line, where dcc says one error.
// The first parameter name of AParams that repeats an earlier one of the
// list, the clash ReportRedeclared already flagged (FReported).
function TPasSemaResolver.RepeatedParam(AParams: Integer): Integer;
var
  LParam, LName, LP2, LN2: Integer;
begin
  Result := NIL_NODE;
  LParam := FirstChild(AParams);
  while LParam <> NIL_NODE do
  begin
    LName := FirstChild(LParam);
    while (KindOf(LParam) = nkParam) and (LName <> NIL_NODE) do
    begin
      if (KindOf(LName) = nkIdent) and FReported[LName] then
      begin
        // An earlier name of the list with the same key.
        LP2 := FirstChild(AParams);
        while LP2 <> NIL_NODE do
        begin
          LN2 := FirstChild(LP2);
          while (KindOf(LP2) = nkParam) and (LN2 <> NIL_NODE) do
          begin
            if LN2 = LName then
              Break;
            if (KindOf(LN2) = nkIdent) and
               SameNodeKey(NodeKey(LN2), NodeKey(LName)) then
              Exit(LName);
            LN2 := NextSib(LN2);
          end;
          if LN2 = LName then
            Break;
          LP2 := NextSib(LP2);
        end;
      end;
      LName := NextSib(LName);
    end;
    LParam := NextSib(LParam);
  end;
end;

procedure TPasSemaResolver.CheckParamDupAtBody(ARoutine: Integer);
var
  LParams, LBody, LBlock, LDup: Integer;
  LF1, LL1, LC1, LF2, LL2, LC2: Integer;
begin
  if FReported = nil then
    Exit;   // no E2004 at all
  LParams := FindChildKind(ARoutine, nkParams);
  LBody := FindChildKind(ARoutine, nkRoutineBody);
  if (LParams = NIL_NODE) or (LBody = NIL_NODE) then
    Exit;
  LDup := RepeatedParam(LParams);
  if LDup = NIL_NODE then
    Exit;
  LBlock := FTree.LastChild(LBody);
  if (LBlock = NIL_NODE) or not (KindOf(LBlock) in [nkBlock, nkAsmStmt]) then
    Exit;
  NodePos(LDup, LF1, LL1, LC1);
  NodePos(LBlock, LF2, LL2, LC2);
  if (LF1 = LF2) and (LL1 = LL2) then
    Exit;
  NodePos(LBlock, LF2, LL2, LC2);
  FModel.AddDiag(MakeDiag('E2004', Format(SE2004_IdentifierRedeclared,
    [NodeText(LDup)]), LBlock, LF2, LL2, LC2));
end;


procedure TPasSemaResolver.CheckParamDupsAtBody;
var
  LIdx: Integer;
begin
  if FReported = nil then
    Exit;   // no E2004 at all
  for LIdx := 0 to High(FTree.Nodes) do
    if FTree.Nodes[LIdx].Kind = nkRoutine then
      CheckParamDupAtBody(LIdx);
end;

{ The flow-control statements' limits (5.6, 5.6.4, 18.2.1; dcc64 37.0, spec
  audit g3 Flow / FinBrk, g6 F1-FI, X05, X06, local/probe-park/sa4-flow):
    - `Break` / `Continue` outside a loop is E2097. A routine and an
      anonymous method end the search: a literal's body is outside the loop
      it is written in. Without a loop it is E2097 even inside a `finally`;
    - `Exit(X)` with a value where there is no result - a procedure, a
      constructor, a destructor, an anonymous procedure, a program's main
      block, a unit's initialization or finalization - is E2025. An empty
      `Exit()` is a plain Exit;
    - leaving a `finally` part with any of the three is E2126 - the part met
      on the way up to the loop (Break, Continue) or the routine (Exit),
      nested tries included - unless that try's guarded part is EMPTY (only
      empty statements and empty compounds): dcc does not check that one;
    - a `goto` whose label lies in another part of a `try` statement - the
      guarded part, the finally or the except part, at any depth - jumps
      into or out of it: E2127 at the LABEL, naming the goto, once per
      label. A block that declares an inline variable of a managed type
      counts as such a part: a goto into or out of it is E2127 alike (the
      project's FManagedBlock says which blocks; nil outside a project).
      (dcc's third E2127 case, a for-in whose enumerator has a destructor,
      is not checked.)
  The three intrinsics are told by their binding (sfBuiltin), not their
  text: a unit's own `procedure Break` is an ordinary call (5.6). A
  project's model is checked after its cross pass (CheckFlowExitsOf, with
  FFlowHead): only that pass knows a used unit's `Break` that hides the
  intrinsic and what a qualified `System.Exit` binds. In an
  unopened with body the binding is a guess, and nothing is said there.
  dcc stops at the first E2126 of a compilation; every one is reported here,
  each a real error. A flat scan over the statements; the climbs are short. }
procedure TPasSemaResolver.CheckFlowExits;
type
  TFlowKind = (fkBreak, fkExit);

  // Only empty statements and empty compounds (`try ; finally`, `try begin
  // end; finally`).
  function EmptyStmts(ANode: Integer): Boolean;
  var
    LKid: Integer;
  begin
    LKid := FirstChild(ANode);
    while LKid <> NIL_NODE do
    begin
      case KindOf(LKid) of
        nkEmptyStmt: ;
        nkBlock:
          if not EmptyStmts(LKid) then
            Exit(False);
      else
        Exit(False);
      end;
      LKid := NextSib(LKid);
    end;
    Result := True;
  end;

  // A routine (or literal, or main block) with no result: its head word.
  function HasNoResult(AOwner: Integer): Boolean;
  var
    LTok: Integer;
  begin
    if (AOwner = NIL_NODE) or (KindOf(AOwner) in [nkInitSec, nkFinalSec]) then
      Exit(True);   // a main block, an initialization / finalization
    LTok := FTree.Nodes[AOwner].FirstToken;
    if (LTok >= 0) and (LTok < High(FTree.Source.Visible)) and
       (FTree.Source.VisibleKind(LTok) = tkClass) then
      Inc(LTok);
    Result := (LTok >= 0) and (LTok <= High(FTree.Source.Visible)) and
      (FTree.Source.VisibleKind(LTok) in [tkProcedure, tkConstructor,
       tkDestructor]);
  end;

  procedure Report(ANode: Integer; const ACode, AMsg: string);
  var
    LFileId, LLine, LCol: Integer;
  begin
    NodePos(ANode, LFileId, LLine, LCol);
    FModel.AddDiag(MakeDiag(ACode, AMsg, ANode, LFileId, LLine, LCol));
  end;

  // E2029 at the comma after AArg, the call's first argument. `Exit(1 2)`
  // reaches here too (the parser's E2066 recovery keeps the second operand
  // as an argument): no comma, no E2029.
  procedure ReportAtComma(AArg: Integer);
  var
    LVis: TPasVisibleToken;
    LTok, LFileId, LLine, LCol: Integer;
  begin
    LTok := FTree.Nodes[AArg].LastToken + 1;
    if (LTok < 0) or (LTok > High(FTree.Source.Visible)) or
       (FTree.Source.VisibleKind(LTok) <> tkComma) then
      Exit;
    LVis := FTree.Source.Visible[LTok];
    LFileId := LVis.FileId;
    FTree.Source.Files[LFileId].OffsetToLineCol(
      FTree.Source.Files[LFileId].Tokens[LVis.TokenIndex].Start, LLine, LCol);
    FModel.AddDiag(MakeDiag('E2029', SE2029_RParenExpectedComma, AArg,
      LFileId, LLine, LCol));
  end;

  // The statement AStmt (an nkExprStmt) when it is Break, Continue or Exit:
  // the head ident, its call (when written with parentheses) in ACall.
  function FlowHead(AStmt: Integer; out AKind: TFlowKind;
    out ACall: Integer): Integer;
  var
    LHead, LSym: Integer;
  begin
    Result := NIL_NODE;
    ACall := NIL_NODE;
    LHead := FirstChild(AStmt);
    if LHead = NIL_NODE then
      Exit;
    if KindOf(LHead) = nkCall then
    begin
      ACall := LHead;
      LHead := FirstChild(LHead);
      if LHead = NIL_NODE then
        Exit;
    end;
    // `System.Break`: the name is the member's last child.
    if KindOf(LHead) = nkMember then
    begin
      LHead := FirstChild(LHead);
      while NextSib(LHead) <> NIL_NODE do
        LHead := NextSib(LHead);
    end;
    if (LHead = NIL_NODE) or (KindOf(LHead) <> nkIdent) or
       (LHead > High(FModel.RefMap)) then
      Exit;
    if Assigned(FFlowHead) then
    begin
      case FFlowHead(LHead) of
        1: AKind := fkBreak;
        2: AKind := fkExit;
      else
        Exit;
      end;
      Exit(LHead);
    end;
    LSym := FModel.RefMap[LHead];
    if (LSym = NIL_SYM) or not (sfBuiltin in FModel.Symbols[LSym].Flags) then
      Exit;
    if (FModel.Symbols[LSym].NameLower = 'break') or
       (FModel.Symbols[LSym].NameLower = 'continue') then
      AKind := fkBreak
    else if FModel.Symbols[LSym].NameLower = 'exit' then
      AKind := fkExit
    else
      Exit;
    Result := LHead;
  end;

  procedure CheckStmt(AStmt: Integer);
  var
    LHead, LCall, LCur, LUp, LFinally: Integer;
    LKind: TFlowKind;
    LLoop: Boolean;
  begin
    LHead := FlowHead(AStmt, LKind, LCall);
    // In an unopened with body the lone resolver's binding is a guess; the
    // project's (FFlowHead) is what its with pass bound - `with
    // TObject.Create do Exit` in a finally is E2126 (dcc64 37.0, 2026-12-17).
    if (LHead = NIL_NODE) or
       (not Assigned(FFlowHead) and FModel.InUnopenedWithBody(LHead)) then
      Exit;
    LFinally := NIL_NODE;
    LLoop := False;
    LCur := AStmt;
    LUp := FTree.Nodes[LCur].Parent;
    while LUp <> NIL_NODE do
    begin
      case KindOf(LUp) of
        nkForStmt, nkForInStmt, nkWhileStmt, nkRepeatStmt:
          if LKind = fkBreak then
          begin
            LLoop := True;
            Break;
          end;
        nkFinallyPart:
          if (LFinally = NIL_NODE) and
             (FTree.Nodes[LUp].Parent <> NIL_NODE) and
             not EmptyStmts(FirstChild(FTree.Nodes[LUp].Parent)) then
            LFinally := LUp;
        nkRoutine, nkAnonMethod, nkInitSec, nkFinalSec:
          Break;
      end;
      LCur := LUp;
      LUp := FTree.Nodes[LCur].Parent;
    end;
    // `Exit(1, 2)` in a function is dcc's parse error at the comma ahead of
    // the second argument (5.6.3) - one per call, and it wins over E2126
    // (dcc's parser never reaches the finally check). In a procedure the
    // arguments are E2025's below, with no E2029.
    if (LKind = fkExit) and (LCall <> NIL_NODE) and
       (NextSib(FirstChild(LCall)) <> NIL_NODE) and
       (NextSib(NextSib(FirstChild(LCall))) <> NIL_NODE) and
       not HasNoResult(LUp) then
    begin
      ReportAtComma(NextSib(FirstChild(LCall)));
      Exit;
    end;
    if (LKind = fkBreak) and not LLoop then
      Report(AStmt, 'E2097', SE2097_BreakOutsideLoop)
    else if LFinally <> NIL_NODE then
      Report(AStmt, 'E2126', SE2126_ExitFromFinally)
    else if (LKind = fkExit) and (LCall <> NIL_NODE) and
            (NextSib(FirstChild(LCall)) <> NIL_NODE) and
            HasNoResult(LUp) then
      Report(AStmt, 'E2025', SE2025_ProcedureResultType);
  end;

  // The routine, literal or main block AStmt belongs to, and the try parts
  // around it inside that one, innermost first.
  function TryPath(ANode: Integer; out AOwner: Integer): TArray<Integer>;
  var
    LCur, LUp: Integer;
  begin
    Result := nil;
    AOwner := NIL_NODE;
    LCur := ANode;
    LUp := FTree.Nodes[LCur].Parent;
    while LUp <> NIL_NODE do
    begin
      case KindOf(LUp) of
        nkTryStmt:
          Result := Result + [LCur];   // the guarded block or a part
        // A block declaring a managed inline variable: a jump into or out
        // of it is E2127 as one across a try part is (5.6.4).
        nkBlock:
          if Assigned(FManagedBlock) and FManagedBlock(LUp) then
            Result := Result + [LUp];
        nkRoutine, nkAnonMethod:
          begin
            AOwner := LUp;
            Exit;
          end;
      end;
      LCur := LUp;
      LUp := FTree.Nodes[LCur].Parent;
    end;
  end;

  // The routine, literal or main block ANode belongs to.
  function OwnerOf(ANode: Integer): Integer;
  begin
    Result := ANode;
    // A unit's finalization part is a block of its own: the implementation's
    // labels are not declared there (1.1.2, dcc64 37.0).
    while (Result <> NIL_NODE) and
          not (KindOf(Result) in [nkRoutine, nkAnonMethod, nkFinalSec]) do
      Result := FTree.Nodes[Result].Parent;
  end;

  // 5.6.4: a label's table is its routine's (or the main block's). Set
  // twice in it: E2073 at each setting after the first; a `goto` to it from
  // a routine nested in it: E2093 at the goto; referenced in it and never
  // set: E2074 at its declaration - not in a block holding an `asm` block,
  // whose own `L:` sets it too (dcc32 37.0). Labels told by their binding
  // (an identifier label declared in a `label` section); dcc64 37.0,
  // 2026-12-02. E2003: a label of the routine set in a routine nested in it,
  // a `goto` bound to no label (a with target's field), a numeric `goto`
  // whose spelling no block around declares.
  procedure CheckLabelTable(const AGotos, ALabels, AAsms,
    ALabelSecs: TArray<Integer>);
  var
    LFirst: TArray<Integer>;   // per label symbol: its first setting's token
    LUsed: TArray<Boolean>;    // per label symbol: a goto in its own block
    LNode, LName, LSym, LDeclOwner: Integer;

    // A numeric label is its spelling: letter case and digit separators
    // aside (5.6.4).
    function NumSpelling(AName: Integer): string;
    begin
      Result := LowerCase(StringReplace(NodeText(AName), '_', '',
        [rfReplaceAll]));
    end;

    // Is the numeric label ASpelling declared in a `label` section of
    // AOwner's block?
    function NumDeclaredIn(AOwner: Integer; const ASpelling: string): Boolean;
    var
      LSec, LKid: Integer;
    begin
      Result := False;
      for LSec in ALabelSecs do
        if OwnerOf(LSec) = AOwner then
        begin
          LKid := FirstChild(LSec);
          while LKid <> NIL_NODE do
          begin
            if (KindOf(LKid) = nkIntLit) and (NumSpelling(LKid) = ASpelling) then
              Exit(True);
            LKid := NextSib(LKid);
          end;
        end;
    end;

    // 5.6.4: `goto 10` with no label `10` of its block or a block around it
    // (`label 010` is another label) is E2003 at the number; one of a block
    // around it is E2093's, not judged here.
    procedure CheckNumericGoto(AName: Integer);
    var
      LOwner: Integer;
      LSpelling: string;
    begin
      LOwner := OwnerOf(AName);
      if (LOwner <> NIL_NODE) and (KindOf(LOwner) = nkFinalSec) then
        Exit;
      LSpelling := NumSpelling(AName);
      repeat
        if NumDeclaredIn(LOwner, LSpelling) then
          Exit;
        if LOwner = NIL_NODE then
          Break;
        LOwner := OwnerOf(FTree.Nodes[LOwner].Parent);
      until False;
      Report(AName, 'E2003', Format(SE2003_UndeclaredIdentifier,
        [NodeText(AName)]));
    end;

    // The label AName names, looked up through the scopes as a label only
    // (5.6.4: `with R do goto Done` never takes R's field Done).
    function LabelInScope(AName: Integer): Integer;
    var
      LScope, LHop: Integer;
    begin
      Result := NIL_SYM;
      if AName > High(FNodeScope) then
        Exit;
      LScope := FNodeScope[AName];
      LHop := 0;
      while (LScope <> NIL_SCOPE) and (LHop < 256) do
      begin
        Result := FModel.FindLocal(LScope, NodeKey(AName));
        if (Result <> NIL_SYM) and (FModel.Symbols[Result].Kind = skLabel) then
          Exit;
        LScope := FModel.Scopes[LScope].Parent;
        Inc(LHop);
      end;
      Result := NIL_SYM;
    end;

    function LabelSym(AName: Integer): Integer;
    begin
      Result := NIL_SYM;
      if (AName = NIL_NODE) or (KindOf(AName) <> nkIdent) or
         (AName > High(FModel.RefMap)) then
        Exit;
      Result := FModel.RefMap[AName];
      if (Result <> NIL_SYM) and ((FModel.Symbols[Result].Kind <> skLabel) or
         (FModel.Symbols[Result].DeclNode = NIL_NODE)) then
        Result := NIL_SYM;
    end;

    // 5.6.4: `label 10, 1_0;` declares one label twice - E2004 at the
    // second, named as the first is written.
    procedure CheckNumericDups;
    var
      LSeen: TArray<Integer>;
      LSec, LKid, LPrev: Integer;
    begin
      LSeen := nil;
      for LSec in ALabelSecs do
      begin
        LKid := FirstChild(LSec);
        while LKid <> NIL_NODE do
        begin
          if KindOf(LKid) = nkIntLit then
          begin
            for LPrev in LSeen do
              if (OwnerOf(LPrev) = OwnerOf(LKid)) and
                 (NumSpelling(LPrev) = NumSpelling(LKid)) then
              begin
                Report(LKid, 'E2004', Format(SE2004_IdentifierRedeclared,
                  [NodeText(LPrev)]));
                Break;
              end;
            LSeen := LSeen + [LKid];
          end;
          LKid := NextSib(LKid);
        end;
      end;
    end;

  begin
    if ALabelSecs <> nil then
      CheckNumericDups;
    if (AGotos = nil) and (ALabels = nil) then
      Exit;
    SetLength(LFirst, FModel.SymCount);
    SetLength(LUsed, FModel.SymCount);
    for LSym := 0 to High(LFirst) do
      LFirst[LSym] := -1;
    // The settings in the label's own block, the first by its position. One
    // in a finalization part names no label of its block: E2003 (1.1.2).
    for LNode in ALabels do
    begin
      LName := FirstChild(LNode);
      LSym := LabelSym(LName);
      if LSym = NIL_SYM then
        Continue;
      LDeclOwner := OwnerOf(LNode);
      if LDeclOwner <> OwnerOf(FModel.Symbols[LSym].DeclNode) then
      begin
        // In a finalization part (1.1.2), or in a routine nested in the
        // label's own (5.6.4): no label of that block.
        if (LDeclOwner <> NIL_NODE) and
           (KindOf(LDeclOwner) in [nkFinalSec, nkRoutine]) then
          Report(LName, 'E2003', Format(SE2003_UndeclaredIdentifier,
            [NodeText(LName)]));
        Continue;
      end;
      if (LFirst[LSym] < 0) or
         (FTree.Nodes[LNode].FirstToken < LFirst[LSym]) then
        LFirst[LSym] := FTree.Nodes[LNode].FirstToken;
    end;
    for LNode in ALabels do
    begin
      LName := FirstChild(LNode);
      LSym := LabelSym(LName);
      if (LSym <> NIL_SYM) and (LFirst[LSym] >= 0) and
         (FTree.Nodes[LNode].FirstToken > LFirst[LSym]) and
         (OwnerOf(LNode) = OwnerOf(FModel.Symbols[LSym].DeclNode)) then
        Report(LName, 'E2073', Format(SE2073_LabelDefined, [NodeText(LName)]));
    end;
    for LNode in AGotos do
    begin
      LName := FirstChild(LNode);
      if KindOf(LName) = nkIntLit then
      begin
        CheckNumericGoto(LName);
        Continue;
      end;
      LSym := LabelSym(LName);
      // Bound to no label (a with target's field): the label of that name,
      // or E2003.
      if (LSym = NIL_SYM) and (KindOf(LName) = nkIdent) and
         (LName <= High(FModel.RefMap)) and
         (FModel.RefMap[LName] <> NIL_SYM) then
      begin
        LSym := LabelInScope(LName);
        if LSym = NIL_SYM then
        begin
          Report(LName, 'E2003', Format(SE2003_UndeclaredIdentifier,
            [NodeText(LName)]));
          Continue;
        end;
        FModel.RefMap[LName] := LSym;
        if FModel.Symbols[LSym].DeclNode = NIL_NODE then
          Continue;
      end;
      if LSym = NIL_SYM then
        Continue;
      LDeclOwner := OwnerOf(FModel.Symbols[LSym].DeclNode);
      if OwnerOf(LNode) = LDeclOwner then
        LUsed[LSym] := True
      else
        Report(LNode, 'E2093', Format(SE2093_LabelNotHere, [NodeText(LName)]));
    end;
    for LSym := 0 to High(LUsed) do
      if LUsed[LSym] and (LFirst[LSym] < 0) then
      begin
        LDeclOwner := OwnerOf(FModel.Symbols[LSym].DeclNode);
        LName := NIL_NODE;   // an asm block of the label's own block
        for LNode in AAsms do
          if OwnerOf(LNode) = LDeclOwner then
          begin
            LName := LNode;
            Break;
          end;
        if LName = NIL_NODE then
          Report(FModel.Symbols[LSym].DeclNode, 'E2074',
            Format(SE2074_LabelNotSet, [FModel.Symbols[LSym].Name]));
      end;
  end;

var
  LIdx, LCount, LGoto, LLabel, LGotoOwner, LLabelOwner, I: Integer;
  LAsmCount: Integer;
  LGotos, LLabels, LAsms, LLabelSecs: TArray<Integer>;
  LGotoPath, LLabelPath: TArray<Integer>;
  LSame: Boolean;
  LReported: TArray<Boolean>;
begin
  LGotos := nil;
  LLabels := nil;
  LAsms := nil;
  LLabelSecs := nil;
  LAsmCount := 0;
  for LIdx := 0 to High(FTree.Nodes) do
    case FTree.Nodes[LIdx].Kind of
      nkExprStmt:
        CheckStmt(LIdx);
      nkInherited:
        if PasInheritedOutsideMethod(FTree, LIdx) then
          Report(LIdx, 'E2075', SE2075_InheritedOutsideMethod);
      nkGotoStmt:
        if FirstChild(LIdx) <> NIL_NODE then
          LGotos := LGotos + [LIdx];
      nkLabeledStmt:
        if FirstChild(LIdx) <> NIL_NODE then
          LLabels := LLabels + [LIdx];
      nkLabelSec:
        LLabelSecs := LLabelSecs + [LIdx];
      nkAsmStmt:
        begin
          if LAsmCount = Length(LAsms) then
            SetLength(LAsms, 2 * LAsmCount + 8);
          LAsms[LAsmCount] := LIdx;
          Inc(LAsmCount);
        end;
    end;
  SetLength(LAsms, LAsmCount);
  CheckLabelTable(LGotos, LLabels, LAsms, LLabelSecs);
  if (LGotos = nil) or (LLabels = nil) then
    Exit;
  SetLength(LReported, Length(LLabels));
  for LGoto in LGotos do
  begin
    LGotoPath := TryPath(LGoto, LGotoOwner);
    for LIdx := 0 to High(LLabels) do
    begin
      LLabel := LLabels[LIdx];
      if LReported[LIdx] or not SameText(NodeText(FirstChild(LGoto)),
         NodeText(FirstChild(LLabel))) then
        Continue;
      LLabelPath := TryPath(LLabel, LLabelOwner);
      if LLabelOwner <> LGotoOwner then
        Continue;
      LCount := Length(LGotoPath);
      LSame := LCount = Length(LLabelPath);
      if LSame then
        for I := 0 to LCount - 1 do
          if LGotoPath[I] <> LLabelPath[I] then
          begin
            LSame := False;
            Break;
          end;
      if LSame then
        Continue;
      LReported[LIdx] := True;
      Report(LLabel, 'E2127', Format(SE2127_GotoIntoTry,
        [NodeText(FirstChild(LGoto))]));
    end;
  end;
end;

class procedure TPasSemaResolver.CheckFlowExitsOf(AModel: TPasSemaModel;
  const AFlowHead: TPasFlowHeadFunc;
  const AManagedBlock: TPasManagedBlockFunc);
var
  LR: TPasSemaResolver;
begin
  LR := TPasSemaResolver.Create;
  try
    LR.FModel := AModel;
    LR.FTree := AModel.Tree;
    LR.FFlowHead := AFlowHead;
    LR.FManagedBlock := AManagedBlock;
    LR.CheckFlowExits;
  finally
    LR.Free;
  end;
end;

procedure TPasSemaResolver.Run;
begin
  FSys := SeedSystemScope(FModel, FPlatform);
  FModel.SystemScope := FSys;
  FIntf := FModel.AddScope(sckUnit, NIL_SCOPE, 0);
  FModel.JoinScope(FIntf, FSys);            // implicit 'uses System'
  FImpl := FModel.AddScope(sckImplementation, FIntf, 0);
  FModel.InterfaceScope := FIntf;
  FModel.ImplementationScope := FImpl;
  CollectRoot(0);
  StampRetainedFlags; // needs every symbol and param scope - see its header
  CollectBuiltinShadows; // every interface symbol - see its header
  JoinHelperScopes;   // must precede Resolve - see its own header
  ResolveNode(0);
  BindTypes;
  ResolveAggregates;  // needs BindTypes' declared types - see its own header
  ResolveWithStmts;   // needs BindTypes' declared types - see its own header
  SetLength(FModel.WithUnopened, FWithUnopenedCount);
  FModel.SealWithUnopened;
  CheckForCounters;   // needs RefMap - see its own header
  CheckBareRaises;    // structural only - see its own header
  CheckCaptures;      // needs RefMap - see its own header
  CheckSlicePositions; // needs RefMap - see its own header
  CheckSelfTypeRefs;  // needs RefMap - see its own header
  CheckParamDupsAtBody; // needs ReportRedeclared's FReported
  // A project's model is checked after its cross pass (CheckFlowExitsOf).
  if not FModel.ProjectAssign then
    CheckFlowExits;   // needs RefMap - see its own header
  FModel.TyperDiagFrom := FModel.DiagCount;
  if not FSkipTyper then
    // The platform reaches the typer for one rule only: a 64-bit ordinal
    // `set of` base is E2001 where a 32-bit one is E2028, and NativeInt is
    // whichever the target makes it.
    TPasSemaTyper.Check(FModel, FPlatform);
  FModel.TyperDiagTo := FModel.DiagCount;
end;

end.
