unit PasTree.Sema.Model;

{
  PasTree semantics - the side-model bound to one immutable TPasTree.

  Everything is index-based (mirrors the AST arena): symbols live in a grown
  array, scopes in an owned list, and RefMap maps a CST node index to the
  symbol it resolved to (NIL_SYM = -1). The model is a pure product of
  (tree, builtins) so it can be built one-per-unit in parallel later.
}

interface

uses
  System.Generics.Collections,
  // Types after System units so its tk* token kinds shadow System.TTypeKind's
  // same-named members (RoutineHead switches on them); Preprocessor for
  // TPasPreprocessed (TryRehydrate's parameter).
  PasTree.Types,
  PasTree.Warnings,
  PasTree.Preprocessor,
  PasTree.Ast,
  PasTree.Parser,
  PasTree.Sema.Diagnostics;

const
  NIL_SYM = -1;
  NIL_SCOPE = -1;
  NIL_INST = -1;
  { TPasUsesRef.UnitId of an entry resolved to a file that is on purpose NOT
    loaded: an implementation `uses` entry of a light unit
    (TPasSemaProject.LightPaths) naming another light unit. Resolved as far
    as anything counting unresolved names is concerned (no F1027, no E2003
    gate); like NIL_SYM it names no model, so every "is there a model"
    test (UnitId >= 0) passes it by. }
  UNIT_NOT_LOADED = -2;

type
  // A module's progress through the project's analysis pipeline. The async
  // parser advances a module msQueued -> msIntfReady (interface parsed +
  // Phase 1) -> msFullReady (full parse + Phase 1) -> msCrossReady (cross
  // passes done); a consumer waits for / gates on the minimum status it
  // needs (see TPasSemaProject.TryGetSnapshot). Ordered so `>=` works.
  // The synchronous drivers take every model straight to msCrossReady.
  TPasModuleStatus = (msQueued, msIntfReady, msFullReady, msCrossReady);

  // How an nkAmbiguous call argument `H < I1, ..., In > (E)` reads (16.3.1):
  // by what H names. arUnknown until H is bound - every check then says
  // nothing about the call it stands in.
  TAmbigReading = (arUnknown, arGeneric, arCompare);

  TSemaSymbolKind = (skType, skVar, skConst, skField, skRoutine, skParam,
    skProperty, skEnumValue, skGenericParam, skLabel, skUnitRef, skBuiltinType,
    // Never a declared symbol: completion KEYWORD rows carry this so a host
    // mapping Kind to its own item kinds cannot mistake `begin` for a type
    // (they used to ship as skType, documented-meaningless - the review's
    // note). No resolver code path produces or consumes it.
    skKeyword);

  // sfClassMember: the symbol is declared in a struct's member scope (a
  // class, record, object, interface or helper) - a method, field, property,
  // nested type or member constant, `class` or not. Set by NewSymbol from the
  // scope's kind; a host tells a method from a plain routine by it.
  // sfGeneric: a TYPE declared with parameters (`TFoo<T>`). Set once at collect
  // time because the alternative - deriving it at lookup - sits on the hottest
  // path there is: a bare type reference must prefer the arity-0 declaration
  // (16.1.2), so EVERY type reference in the closure asks the question. Reading
  // it off the declaration there cost +1.7% even in its cheapest structural
  // form; a set membership test costs nothing.
  // sfVarArgs (a routine whose parameter scope's owner carries `varargs`) and
  // sfDefaultArrayProp (a property with an index list AND `default`) are
  // stamped at the end of Phase 1 for the same reason AND because the other
  // readers are CROSS-model: overload scoring and default-property indexing
  // ask them of a symbol in whatever unit declares it, and a text-demoted
  // declaring model has no directive text left to read (stage A1 of the
  // memory census found both answering "no" there).
  // sfInline (a routine whose declaration carries `inline`) is stamped with
  // them, for a cross-model reader too: an unused-`uses` check asks it of
  // every routine a unit calls (PasTree.Sema.Lint - a unit the body of an
  // inline routine needs is one its callers must list, or dcc does not
  // expand the call, H2443).
  // sfOverloadDirective (the routine's declaration carries `overload`) is
  // stamped with them: which sets join a call's candidates is decided by the
  // directive, across used units and ancestors (6.3.1), of whatever unit
  // declares them. sfOverload means only "chained after another declaration
  // in this scope". RoutineSaysOverload reads it. sfOverrideDirective
  // (`override`) with it: an override set never hides the ancestor's
  // overloads (local/probe-b33 O1: TDer's lone `Foo(X: Integer); override;`
  // leaves TBase's `Foo(const S: string)` callable through a TDer).
  // sfWriteableConst: a typed constant whose type begins under {$J+} - a
  // variable, which a `var` / `out` parameter takes (spec 1.3.1, 3.2.2).
  // sfFixedString: a parameter whose type is followed by {$P-} - a `var`
  // ShortString one is no open string (spec 1.3.1, 6.2.2). Both are set in
  // Phase 1 from the switch journal, so an edit of the switch changes the
  // symbol and the interface comparison sees it.
  // sfHintDeprecated .. sfHintExperimental: the declaration carries the hint
  // directive (spec 2.5.2) - or its class, interface or helper does, whose
  // members take the type's hints. sfVirtual: a method declared `virtual`,
  // `dynamic` or `override` (a call dispatched through it is reported a
  // second time, 2.5.2). All five are stamped by StampHintFlags and ONLY for
  // a model that reports warnings (ReportOptions): with the option off no
  // symbol carries one and nothing is read for them. sfNoReturn: a routine
  // declared `noreturn` (6.8.1) - what follows a call of it is not reached;
  // stamped with them, for a model that reports hints too (the flow
  // analysis reads it of a callee in whatever unit declares it). sfStatic: a
  // method declared `static` (no Self: NameOf names it, 4.11.1), stamped
  // with sfInline so a demoted model, its text gone, still tells.
  // sfReadSpec / sfWriteSpec: a property's declaration names `read` /
  // `write` - both for one with `readonly`, `writeonly`, `dispid` or
  // `implements`, whose accessors are not judged - stamped with
  // sfDefaultArrayProp: E2129 / E2130 (13.1.1) ask them of a property in
  // whatever unit declares it, and a module run meets that unit demoted
  // (`S.Length := 5` through System.SysUtils' string helper). 26 flags -
  // the set is still four bytes, the record still 48.
  TSemaSymbolFlag = (sfBuiltin, sfExternalUnresolved, sfStrict, sfOverload,
    sfClassMember, sfForward, sfHasBody, sfHasDefault, sfGeneric, sfVarArgs,
    sfDefaultArrayProp, sfInline, sfOverloadDirective, sfOverrideDirective,
    sfCompletesForward, sfWriteableConst, sfFixedString,
    sfHintDeprecated, sfHintLibrary, sfHintPlatform, sfHintExperimental,
    sfVirtual, sfNoReturn, sfStatic, sfReadSpec, sfWriteSpec);
  TSemaSymbolFlags = set of TSemaSymbolFlag;

const
  // The four hint directives, in the order of their symbol warnings
  // (W1000 deprecated, W1001 library, W1002 platform, W1003 experimental).
  SemaHintFlags = [sfHintDeprecated, sfHintLibrary, sfHintPlatform,
    sfHintExperimental];

type

  // A reference resolved to a symbol in another unit's model.
  TPasExtRef = record
    UnitId: Integer;   // index into the project's model list
    Sym: Integer;      // symbol index within that model
  end;

  // A cross-model type descriptor (Phase 3c): a type symbol in any of the
  // project's models, optionally a generic INSTANTIATION of it (Inst indexes
  // the owning TPasSemaProject's instance table; NIL_INST for a plain type).
  // Only meaningful within the project that produced it.
  TSemaXType = record
    UnitId: Integer;   // model id of the type symbol; NIL_SYM = no type
    Sym: Integer;      // type symbol index within that model
    Inst: Integer;     // project instance-table index; NIL_INST = plain type
  end;

  { An inheritance answer (TPasSemaProject.XDescent, TSemaConvView's
    DescentDist): xdUnknown when the walk met a link it cannot follow (an
    ancestor's unit missing from the path, a depth cap, a type of another
    unit seen from one unit's typer) - a diagnostic acts on xdNo only. }
  TPasDescent = (xdYes, xdNo, xdUnknown);

  // One `uses` entry, recorded by the resolver and completed by the project.
  TPasUsesRef = record
    NameFull: string;  // dotted unit name as written
    InPath: string;    // from `in '...'`, or ''
    NameNode: Integer; // CST node of the (qualified) name
    Sym: Integer;      // the skUnitRef symbol in this model
    // Resolved project model id; NIL_SYM if unresolved, UNIT_NOT_LOADED if
    // resolved to a file that is not loaded on purpose (light mode).
    UnitId: Integer;
    InImpl: Boolean;   // the entry sits in the implementation's `uses`
  end;

  // Appended, never reordered: svAutomated last so existing ordinals hold.
  TSemaVisibility = (svDefault, svStrictPrivate, svPrivate, svStrictProtected,
    svProtected, svPublic, svPublished, svAutomated);

  // A routine's HEAD word, resolved once - the display/classification facts
  // completion reads per row (see RoutineHead). Survives text demotion.
  TPasRoutineHead = (rhNone, rhProcedure, rhFunction, rhConstructor,
    rhDestructor, rhOperator);

  // Type category (mirrors DelphiAST TDataTypeID groupings) - set on
  // skType/skBuiltinType symbols; drives assignment/operator checks.
  TSemaTypeCat = (tcUnknown, tcInteger, tcFloat, tcBoolean, tcChar, tcString,
    tcPointer, tcNil, tcEnum, tcSet, tcArray, tcRecord, tcClass, tcInterface,
    tcProc, tcClassOf, tcVariant, tcFile);

  // Field order is LAYOUT: the strings, then the Integers, then the byte-sized
  // fields packed into the last word - 48 bytes, where Kind declared first
  // padded the record to 56 (memory census, 2026-09: -22 MB of symbol arrays
  // on the client closure). Nothing reads the record positionally.
  TSemaSymbol = record
    Name: string;          // original spelling
    NameLower: string;     // case-insensitive key
    DeclNode: Integer;     // CST index; NIL_NODE for builtins
    Scope: Integer;        // owning scope index
    TypeSym: Integer;      // resolved type symbol; NIL_SYM if unbound
    TypeNode: Integer;     // CST node of the declared type expr; NIL_NODE if none
    NextOverload: Integer;  // next routine of the same name in scope; NIL_SYM
    MemberScope: Integer;   // members of a type/unit for A.B lookup; NIL_SCOPE
    Flags: TSemaSymbolFlags;
    Kind: TSemaSymbolKind;
    Visibility: TSemaVisibility;
    TypeCat: TSemaTypeCat;  // category (types only); tcUnknown otherwise
    NumRank: Byte;          // numeric widening rank (int/float families); 0 else
  end;

  TSemaScopeKind = (sckSystem, sckUnit, sckImplementation, sckStruct,
    sckRoutine, sckWith, sckBlock, sckGenericParams, sckEnum);

  // Callback for EnumScopeDeep: one symbol, plus the scope it was found IN
  // (which may be a joined scope, not the one enumeration started from).
  TPasSymEnumProc = reference to procedure(ASym, AScope: Integer);

  // One slot of a TSemaNames table: the key's PasNameHash and the symbol it
  // names. S = -1 marks an empty slot (table mode only).
  TSemaNameSlot = record
    H: Cardinal;
    S: Integer;
  end;

  { A lookup key BY REFERENCE: Len chars at Text plus the key's PasNameHash.
    Two sources:
    - a key STRING (SemaKey): Text is that string's own buffer, compared
      exactly, so the string must outlive the key - a const parameter or a
      local does;
    - an identifier TOKEN (PasNodeKey / SemaSliceKey): Text is the source
      spelling, '&' already skipped, compared ASCII-folded and hashed folded -
      exactly the key PasNameKey / TPasTree.NodeNameLower would have built,
      without building it. Valid while the tree's token layer lives.
    Name keys were 45% of the analyzer's heap allocations (memory census,
    2026-09), nearly all of them a lower-cased copy of a token made only to be
    looked up once and dropped. }
  TSemaKey = record
    Text: PChar;
    Len: Integer;
    Hash: Cardinal;
    Raw: Boolean;    // Text is source spelling: PasFoldChar when comparing
  end;

  { A scope's names AND its declaration order, one record. Names: NameLower
    -> head symbol index. Replaced a TDictionary<string, Integer> per scope
    (memory audit, 2026-09): RTL dictionaries grow at 50% load and carry a
    96-byte object, so the client closure's 640k named scopes - half of them
    holding ONE name - cost ~200 B per name. Here there is no object and no
    stored key: a slot is the key's hash plus the symbol index, and the key
    itself is read from Symbols[S].NameLower, only when the hash matches.

    Up to CLinearNames names the slots are an array scanned linearly over
    its first Count slots (capacity odd while below CLinearNames, see
    AddOrSet; a spare slot is empty); beyond, an open-addressing table,
    pow2 capacity,
    at most 75% full, linear probing. The hash is kept per slot for the
    misses: most lookups walk a scope chain and miss in most of its scopes,
    and a miss that compared hashes only never touches a symbol record.

    ORDER. The linear slots are appended in bind order, so while every bound
    symbol was a NEW name they already ARE the declaration order and no order
    list exists (FOrder nil) - true in all but ~3k of the client's 640k named
    scopes. The first bind that breaks it materializes FOrder from the slots:
    a same-name bind (an overload replaces the head in its slot), an
    order-only entry (AddOrder), or the switch to table mode.

    ASyms is the owning model's Symbols array - a table is only meaningful
    against the model whose symbol indexes it holds (the shared builtin seed
    qualifies because every adopting model gets the seed symbols at the same
    indexes, see TPasSemaModel.AdoptSeededSymbols). A value type: copying the
    record SHARES the arrays, which is what the seed template relies on;
    writers go through TSemaScope.EnsureOwnedContainers first. }
  TSemaNames = record
  private
    FSlots: TArray<TSemaNameSlot>;
    FCount: Integer;
    FOrderCount: Integer;
    FOrder: TArray<Integer>;       // nil = the slots are the order
    procedure Rehash(ACapacity: Integer);
    procedure MaterializeOrder;
    procedure AppendOrder(ASym: Integer);
  public
    function Find(const AKey: TSemaKey;
      const ASyms: TArray<TSemaSymbol>): Integer; inline;
    // Binds ASyms[ASym].NameLower (hash AHash) to ASym, replacing the symbol
    // a same-key slot held - TDictionary.AddOrSetValue's contract - and
    // appends ASym to the declaration order.
    procedure AddOrSet(AHash: Cardinal; ASym: Integer;
      const ASyms: TArray<TSemaSymbol>);
    // Declaration order only, no name binding.
    procedure AddOrder(ASym: Integer);
    // Room for about ACount names before the first bind, up to the linear
    // capacity; a no-op once anything is bound.
    procedure Reserve(ACount: Integer);
    procedure MakeUnique;
    property Count: Integer read FCount;
  end;
  PSemaNames = ^TSemaNames;

  { A scope's symbols in declaration order: a read-only view over its
    TSemaNames (Scope.Symbols). No managed field, so taking one per access
    costs no refcount traffic; valid while the scope lives and unchanged. }
  TSemaSymList = record
  public type
    TEnumerator = record
    private
      FNames: PSemaNames;
      FIdx: Integer;
      function GetCurrent: Integer; inline;
    public
      function MoveNext: Boolean; inline;
      property Current: Integer read GetCurrent;
    end;
  private
    FNames: PSemaNames;
    function GetItem(AIdx: Integer): Integer; inline;
    function GetCount: Integer; inline;
  public
    function ToArray: TArray<Integer>;
    function GetEnumerator: TEnumerator; inline;
    property Count: Integer read GetCount;
    property Items[AIdx: Integer]: Integer read GetItem; default;
  end;

  { The Int32-keyed maps a model keeps per node or per symbol (ExtRefMap,
    CallTarget(X), SymTypeX, ExprTypeX, AnonStructSyms). Replaced a
    TDictionary<Integer, V> each (memory audit, 2026-09): the RTL dictionary
    grows at 50% load and stores a hash code per slot, so on the client
    closure these maps sat at 34-36% load and cost 38-61 B per entry. Here a
    slot is the key and the value only, pow2 capacity, at most 75% full,
    linear probing, deletion by backward shift (no tombstones).

    Keys are node or symbol indexes - sequential runs - so the home slot is a
    Fibonacci hash of the key, not the key itself: an identity hash would lay
    a run into one contiguous cluster that every miss inside it walks to the
    end. Low(Integer) marks an empty slot and is the one key it cannot hold.

    The method names and contracts are TDictionary's (TryGetValue writes
    Default(V) on a miss, Add raises on a duplicate, Items[] raises on a
    missing key), so callers read the same. A value type: copying the record
    SHARES the slot array and forks the count - the maps live in model fields
    and are only ever used in place. A field of a class starts zeroed; a
    LOCAL one does not (only the array is), so a local needs
    `:= Default(TPasIntMap<V>)` before first use. }
  TPasIntMap<V> = record
  public type
    TSlot = TPair<Integer, V>;
    TEnumerator = record
    private
      FSlots: TArray<TSlot>;
      FIdx: Integer;
      function GetCurrent: TSlot; inline;
    public
      function MoveNext: Boolean; inline;
      property Current: TSlot read GetCurrent;
    end;
  private const
    CEmptyKey = Low(Integer);
  private
    FSlots: TArray<TSlot>;
    FCount: Integer;
    FShift: Integer;
    function Home(AKey: Integer): Integer; inline;
    function IndexOf(AKey: Integer): Integer;
    procedure Grow;
    procedure Rebuild(ACapacity: Integer);
    function GetItem(AKey: Integer): V;
    procedure SetItem(AKey: Integer; const AValue: V);
  public
    function TryGetValue(AKey: Integer; var AValue: V): Boolean;
    function ContainsKey(AKey: Integer): Boolean; inline;
    procedure AddOrSetValue(AKey: Integer; const AValue: V);
    procedure Add(AKey: Integer; const AValue: V);
    procedure Remove(AKey: Integer);
    // Drops the slot array too: an emptied map holds no heap.
    procedure Clear;
    // Room for ACount more keys at once: one table rebuild where adding them
    // one by one doubled it again and again (perf audit 2026-10, S6). The
    // capacity is the one those doublings end at.
    procedure Reserve(ACount: Integer);
    function GetEnumerator: TEnumerator; inline;
    property Count: Integer read FCount;
    property Items[AKey: Integer]: V read GetItem write SetItem; default;
  end;

  TSemaPoolSlot = record
    H: Cardinal;
    // The pooled string - a reference the pool counts by hand, nil = empty
    // slot. As a string field every slot moved in Grow went through the
    // RTL's RTTI-driven CopyRecord, and Clear finalized the whole capacity
    // record by record (perf audit 2026-10, C1).
    P: Pointer;
  end;

  { Phase 1's spelling pool (TPasSemaModel.FNamePool): a set of strings,
    open addressing, the PasNameHash kept per slot, pow2 capacity, at most
    75% full. Intern returns the pooled instance of AText's spelling (exact,
    case-sensitive), pooling AText itself the first time. A TDictionary
    <string, string> in its place cost ~4% of the client's analysis CPU.
    A LOCAL pool must be Clear'ed before use: a record local initializes its
    managed fields only, and a garbage FCount grows the table without end.
    And after: the pool holds its strings by hand-counted references
    (TSemaPoolSlot), which only Clear releases. }
  TSemaNamePool = record
  private
    FSlots: TArray<TSemaPoolSlot>;
    FCount: Integer;
    procedure Grow;
    function InternHashed(AText: PChar; ALen: Integer; AFold: Boolean;
      AHash: Cardinal): string;
  public
    function Intern(const AText: string): string;
    // Intern of the ALen chars at AText - folded (PasFoldChar) when AFold -
    // without building the string unless the pool does not have it yet.
    function InternSlice(AText: PChar; ALen: Integer; AFold: Boolean): string;
    // InternSlice of a key's chars by the hash the key already carries.
    function InternKey(const AKey: TSemaKey): string;
    procedure Clear;
  end;

  TSemaKeyIndexSlot = record
    H: Cardinal;
    V1: Integer;     // value + 1; 0 = empty slot
    K: string;
  end;

  { Key string -> non-negative Integer, looked up by TSemaKey so a probe with a
    token's key builds no string. Open addressing, pow2 capacity, at most 75%
    full; TryAdd keeps the FIRST value added for a key (TDictionary.TryAdd).
    Keys must BE keys (PasNameKey / LowerCase form). A local one must be
    Clear'ed first, as TSemaNamePool. }
  TSemaKeyIndex = record
  private
    FSlots: TArray<TSemaKeyIndexSlot>;
    FCount: Integer;
    procedure Grow;
  public
    function TryAdd(const AKey: string; AValue: Integer): Boolean;
    function TryGet(const AKey: TSemaKey; out AValue: Integer): Boolean;
    procedure Clear;
    property Count: Integer read FCount;
  end;

  { One scope. A RECORD, stored inline in the model's TSemaScopeList: as a
    class every scope was its own heap block - a VMT and monitor slot, the
    block header and a list slot on top of the fields, 88 B per scope where
    the record is 56, and ~740k heap objects on the client closure to
    allocate and tear down (memory census, 2026-09).

    Reach it through the list (Model.Scopes[I], a PSemaScope) and never hold
    that pointer across an AddScope: the list grows by reallocation - the
    same discipline the Symbols arena has always needed. A local TSemaScope
    VARIABLE is a copy; writing to it changes nothing in the model.

    Field order is LAYOUT, as in TSemaSymbol: the byte-sized and Integer
    fields first, then the managed ones. }
  // One Shadowing join (a helper's member scope on the type it helps) and the
  // visible-stream token it applies from - the helper's declaration: an own
  // helper is active from where it is declared on (15.3.4).
  TSemaShadow = record
    Scope: Integer;
    FromToken: Integer;
  end;

  TSemaScope = record
    Kind: TSemaScopeKind;
    // True when Names SHARES its arrays with containers owned
    // elsewhere, read-only across models - today only the builtin seed
    // template (PasTree.Sema.Builtins). Any WRITE goes through
    // EnsureOwnedContainers first (copy-on-write), so a future pass that
    // declares into such a scope gets a private copy instead of corrupting
    // every other model's view.
    SharedContainers: Boolean;
    Parent: Integer;                       // scope index; NIL_SCOPE at root
    OwnerNode: Integer;                    // CST node that opened this scope
    // For a METHOD implementation's routine scope: the (innermost) struct
    // type symbol the qualified name resolved to (TFoo in TFoo.Bar). NIL_SYM
    // elsewhere. The project driver's inherited-member pass starts its
    // cross-unit ancestor walk here.
    StructSym: Integer;
    // Empty (Count 0, no heap) until the first name is bound - most scopes
    // never bind one; TPasSemaModel.BindName/AddToOrder fill it. Holds the
    // declaration order too, which Symbols reads.
    Names: TSemaNames;                     // NameLower -> symbol index (head)
    Additional: TArray<Integer>;           // joined scopes (system/with/ancestor)
    // Joined scopes checked BEFORE this scope's own names. Exactly one thing
    // needs that order and the spec is explicit about it (15.3.3): a HELPER
    // member hides the extended type's own member of the same name. Everything
    // else joined here - uses, with, ancestors, enums - is a fallback and
    // belongs in Additional. See JoinScopeShadowing. Every helper of the unit
    // for the type, in declaration order; ONE answers a lookup - the last
    // declared at or before the referring token (ActiveShadow).
    Shadowing: TArray<TSemaShadow>;
    procedure EnsureOwnedContainers;
    function GetSymbols: TSemaSymList; inline;
    // The scope's symbols in declaration order (a view over Names).
    property Symbols: TSemaSymList read GetSymbols;
  end;
  PSemaScope = ^TSemaScope;

  { A model's scopes, indexed by scope id: an array of TSemaScope records
    grown by doubling during Phase 1 and cut to exact length when it ends
    (TPasSemaResolver.Analyze). Items[I] is a POINTER into the array - valid
    until the next Add, see TSemaScope. Index-checked like the TObjectList it
    replaced. Lives inside the model object, so it starts zeroed; nothing
    else may declare one. }
  TSemaScopeList = record
  private
    FItems: TArray<TSemaScope>;
    FCount: Integer;
    class procedure RaiseIndex(AIdx, ACount: Integer); static;
    function GetItem(AIdx: Integer): PSemaScope; inline;
  public
    // A new scope: Kind/Parent/OwnerNode as given, StructSym NIL_SYM,
    // everything else empty. Returns its id.
    function Add(AKind: TSemaScopeKind; AParent, AOwnerNode: Integer): Integer;
    // Removes the scope Add returned last (the seed's fallback path).
    procedure DropLast;
    // Drops the growth slack.
    procedure Trim;
    procedure Clear;
    property Count: Integer read FCount;
    property Items[AIdx: Integer]: PSemaScope read GetItem; default;
  end;

  { What the parse-donor path reads of a donor model (TPasSemaProject.
    TryDonorLoad), copied in one step under the model's lock by
    TPasSemaModel.TakeDonorView. The donor may be serving its host's
    navigation while the adopting project loads, and navigation on a demoted
    model rehydrates it - TryRehydrate swaps Source and clears the Demoted*
    arrays - so a worker reading those fields one by one could see half of
    each, or AddRef an array the swap was releasing. The copy holds its own
    references: whatever the model does next, the view stays whole. }
  TPasSemaDonorView = record
    Demoted: Boolean;
    // The model's Light flag: its nodes are an interface-only parse.
    Light: Boolean;
    Nodes: TArray<TPasNode>;
    { The whole token layer. Demoted: the file names, include sites and
      unresolved-guard lists are kept, the text and tokens are not. }
    Source: TPasPreprocessed;
    VisCount: Integer;
    FileSizes: TArray<Integer>;
    TokenCounts: TArray<Integer>;
    FileHashes: TArray<Cardinal>;
    ParseDiags: TArray<TPasParseDiag>;
    // TPasSemaModel.DemotedFileMatches / DemotedStreamMatches over the copy.
    function FileMatches(AFileIdx: Integer; const AText: string): Boolean;
    function StreamMatches(const APre: TPasPreprocessed): Boolean;
  end;

  TPasSemaModel = class
  private
    FSymCount: Integer;
    // Diags' filled prefix. The array itself carries CAPACITY between
    // TrimDiags calls (AddDiag doubles instead of the old `Diags + [x]`,
    // which re-copied every managed record per append - O(n^2) on the
    // error-heavy units, ~2447 diags in corpus history). Everything outside
    // this unit reads Diags AFTER analysis, when TrimDiags has cut it back
    // to exact length; in-flight readers go through HasDiagAt, which stops
    // at the count.
    FDiagCount: Integer;
    // One bit per node that has carried a row (AddDiag sets it, nothing
    // clears it): HasDiagAt answers False from it without the scan for the
    // nodes that never had one. A row removed later leaves its bit, which
    // only sends that node to the scan.
    FDiagNodeBits: TArray<UInt64>;
    // Phase 1's spelling pool (BeginNamePool..EndNamePool, around the
    // resolver's Run): text -> the one heap string AddSymbol hands out for
    // it. Every symbol used to own two fresh strings, Name and NameLower,
    // copied out of the token layer - 4.3M heap strings for 1.0M distinct
    // texts on the client closure (memory audit, 2026-09). Pooling within
    // the unit keeps 92 of those 191 MB and needs no lock: a model's Phase 1
    // runs on one thread. Off outside Phase 1 - later symbols (none today)
    // would simply not be pooled.
    FNamePool: TSemaNamePool;
    FNamePoolOn: Boolean;
    procedure GrowSyms;
    { Is ASym, found in AScope, visible at AAtToken (3.3.2, general approach
      point 3): a declaration of a block, a routine, a unit's interface or
      implementation exists from its declaration on (a block's inline ones
      past their whole declaration, 3.1.3); a struct's members, a generic's
      parameters, an enumeration's values throughout. AAtToken < 0 skips the
      test. ResolveAt's and ResolveByArityAt's one rule. }
    function VisibleAt(AScope, ASym, AAtToken: Integer): Boolean; inline;
    { A new symbol slot with every field but the names at its default -
      NIL_SYM, NIL_NODE and NIL_SCOPE are not the zero GrowSyms leaves, and
      0 is a real index. Both AddSymbol overloads start here. }
    function NewSymbol(AScope: Integer; AKind: TSemaSymbolKind;
      ADeclNode: Integer): Integer;
    function FindByArityDeepK(AScope: Integer; const AKey: TSemaKey;
      AWantGeneric: Boolean; ADepth: Integer = 0;
      AAtToken: Integer = -1): Integer;
    procedure SnapshotRoutineScopeNames;
    { FindLocal over a scope already in hand: FindLocalDeep and its kin hold
      the pointer for their joins anyway, and FindLocal(AScope) would index
      Scopes a second time. }
    function FindLocalIn(AScope: PSemaScope; const AKey: TSemaKey): Integer;
      inline;
  public
    Tree: TPasTree;                 // referenced, not owned
    Symbols: TArray<TSemaSymbol>;
    Scopes: TSemaScopeList;
    RefMap: TArray<Integer>;        // node index -> symbol index; NIL_SYM
    Diags: TArray<TSemaDiag>;
    // Which of dcc's hints and warnings this model reports (spec 1.3.6) -
    // the project's TPasSemaProject.ReportOptions, set before AddParseDiags.
    // Empty: none, and the three warnings older than the option (W1011,
    // W1074, W1078) are emitted unconditionally as they always were.
    ReportOptions: TPasReportOptions;
    // A live $MESSAGE FATAL stops dcc (spec 1.3.6): no hint and no warning
    // read at a token after it is reported. 0: none; else the visible index
    // of the token that follows the directive, plus one. Set by
    // AddParseDiags.
    FatalCut: Integer;
    // Hint directives (spec 2.5.2), filled by StampHintFlags for a model that
    // reports warnings and empty otherwise. UnitHints: the unit heading's
    // (`unit U deprecated;`), as SemaHintFlags members. HintTexts: symbol ->
    // the text of its `deprecated '...'`, present only where one is written
    // (an empty text is a text). HasHints: some symbol of the model carries a
    // hint flag - what lets a reader of ExtRefMap skip the model's symbol
    // table.
    UnitHints: TSemaSymbolFlags;
    // The unit's name as its heading declares it, kept only beside UnitHints:
    // what W1004-W1007 print, when the declaring model's text may be gone.
    UnitHintName: string;
    HintTexts: TPasIntMap<string>;
    // Routine -> the last token of its implementation, for one whose hints
    // are written on the implementation heading alone: in this unit they
    // hold after it (the declaration above it is still unmarked).
    HintImplTok: TPasIntMap<Integer>;
    // Routine -> the nkRoutine node that holds its body, for the routines
    // written `inline` (on the declaration or on the implementation): what
    // H2443 / H2445 read of a callee (spec 6.4.1). Filled with the hint
    // flags, for a host that asked for hints, from the unit's own text.
    InlineImpl: TPasIntMap<Integer>;
    // The LIGHT units whose inline bodies this unit's last check asked for
    // and did not get (H2443 / H2445 say nothing of such a call): model ids,
    // each once. When one of them is promoted the module path says this
    // unit's rows again (TPasSemaProject.InlineWaiters). UnusedDiagStart:
    // where the rows of that check (CheckUnusedHints, the last of the
    // hintuse stage, itself the last stage) begin in Diags.
    InlineWaits: TArray<Integer>;
    UnusedDiagStart: Integer;
    HasHints: Boolean;
    // Phase 2: cross-unit state.
    InterfaceScope: Integer;        // scope importers may read; NIL_SCOPE
    // The unit's implementation scope (a program's too: the resolver opens
    // one for every module), whose parent chain covers the interface and
    // System scopes - one Resolve from it sees everything the module itself
    // declares. NIL_SCOPE before the resolver has run.
    ImplementationScope: Integer;
    // The implicit System scope seeded with the compiler-provided names
    // (PasTree.Sema.Builtins). Kept separately from InterfaceScope, which
    // JOINS it: answering "is this name compiler-provided?" must NOT also see
    // the unit's own declarations.
    SystemScope: Integer;
    // The compiler-provided names this unit's interface declares itself,
    // lower case (`procedure Low;`), set at the end of Phase 1. An importer
    // binds such a name to this unit's declaration, not to the seed: a used
    // unit is searched before System (dcc64 37.0 calls ULow.Low for a bare
    // `Low` - and `function Length(A: TObject): Integer; overload;` hides the
    // intrinsic altogether, `Length('abc')` is E2250). Almost always empty,
    // which is what lets the importer's check cost nothing.
    BuiltinShadows: TArray<string>;
    NodeScope: TArray<Integer>;     // node index -> scope in effect; NIL_SCOPE
    ExprType: TArray<Integer>;      // node index -> type symbol; NIL_SYM = untyped
    ExtRefMap: TPasIntMap<TPasExtRef>;           // node -> external symbol
    CallTarget: TPasIntMap<Integer>;             // nkCall node -> chosen routine
    // Cross-model call target (Phase 3c): the overload CrossType selected by
    // argument types among the merged local + used-units candidate set. Set
    // only when the winner is meaningful beyond CallTarget (cross-unit callee
    // or a real overload choice) - the future overload-precise navigation
    // jump reads this.
    CallTargetX: TPasIntMap<TPasExtRef>;
    // A `case` statement with no `else` whose labels the checks read (spec
    // 5.3.2), for the flow analysis (5.8): 1 they list every value the
    // selector's storage holds (a Boolean's two, a Byte's 256), 2 every
    // value of its enumeration or subrange, 3 not every one. Filled only
    // for a model that reports hints or warnings; no entry: not known.
    CaseTotals: TPasIntMap<Byte>;
    // Phase 3c: cross-model typing (filled by the project driver; empty in a
    // standalone per-unit analysis). Entries exist only where they ADD to the
    // intra-unit result: a declared type / expression type that lives in
    // another model, or a generic instantiation of one.
    SymTypeX: TPasIntMap<TSemaXType>;            // symbol -> declared type
    ExprTypeX: TPasIntMap<TSemaXType>;           // node -> expression type
    UsesList: TArray<TPasUsesRef>;
    { The order a bare name searches the used units in: UsesList indices,
      the WEAKEST first - a search walks it from the end. nil = the written
      order, the common case. It differs only when the interface section
      entered an implementation `uses` unit early (03 sec. 3.3.2, step 6).
      Filled lazily by TPasSemaProject.UsesOrder (UsesOrderState 1 once
      done, interlocked), reset by ResolveUses. }
    UsesOrder: TArray<Integer>;
    UsesOrderState: Integer;
    { Lower-cased `uses` names -> UnitId, each as WRITTEN in the clause -
      never a dotted name's last segment, which dcc does not declare (see
      CollectUsesItem) - first entry wins, the same answer the ascending scan
      of UsesList gives. Built by the project driver's ResolveUses once the ids
      are assigned (UsesIndexed False until then, and in a standalone
      per-unit analysis); the scan it replaces ran per namespace-qualifier
      probe and, on a main form unit with hundreds of `uses`, cost more than
      the member walk. Probed by key, so a bare identifier costs no string. }
    UsesByName: TSemaKeyIndex;
    UsesIndexed: Boolean;
    AllUsesResolved: Boolean;       // gates E2003 (set by the project driver): every import and every include loaded
    // TPasSemaProject.UsesLeafGuessed's answer, asked lazily: 0 not yet asked
    // (ResolveUses resets it), 1 no, 2 yes.
    UsesGuess: Byte;
    UnitNameLower: string;          // this unit's own name, lower-cased
    // nkWithStmt nodes whose target member set is NOT fully known intra-unit:
    // the target's type could not be resolved at all, OR it resolved to a
    // same-unit struct whose ancestry continues in another unit (a class
    // derived from a cross-unit base, or from the implicit TObject) - see
    // PasTree.Sema.Resolver.ResolveOneWithStmt and AncestryLeavesUnit. In the
    // second case the target's OWN scope is open, but the inherited members
    // are not in it. Inside such a body ANY unqualified name might be a
    // member of the target - a member that shadows everything else (ch.05
    // sec. 5.7, dcc-verified against a class field, a local, a parameter, a
    // same-unit global, and even an inline var declared in the body itself).
    // So Phase 1's binding there is a best-effort GUESS: the project's
    // with pass revises it once the cross-unit type is known, and until then
    // any type derived from it is unreliable - which is why the typer stays
    // quiet over these nodes (see InUnopenedWithBody / TPasSemaTyper.Diag).
    WithUnopened: TArray<Integer>;
    // WithUnopened sorted by node, for InUnopenedWithBody's membership test
    // (WithUnopened itself keeps its resolution order, which completion
    // reads). Filled by SealWithUnopened at the end of Phase 1.
    WithUnopenedSorted: TArray<Integer>;
    // Diags[TyperDiagFrom..TyperDiagTo - 1]: what Phase 1's typer added
    // (TPasSemaTyper.Check), for ReopenWith.
    TyperDiagFrom, TyperDiagTo: Integer;
    // The expressions (an assignment, or the outermost expression of a
    // statement) the typer withheld a diagnostic over because a name in them
    // is BoundPastStruct: the project's inherited pass may move that name
    // to an ancestor's member, and the type derived from the guess is then
    // wrong. Re-typed with WithUnopened's bodies (TPasSemaTyper.
    // RecheckWithBodies) once the pass has committed.
    PastStructRecheck: TArray<Integer>;
    { Keyword constraint node (`class`, `record`, `constructor` in a generic
      parameter list - an nkConstraint with no child) -> Ord of its token
      kind, filled by Phase 1. CheckConstraints reads the DECLARING model's
      constraints from every instantiating unit, so the answer must survive
      text demotion; a handful of entries per unit that declares generics. }
    KeywordConstraints: TPasIntMap<Byte>;
    { MEMORY-AUDIT sec. 6.4-4 stage 2 - TEXT DEMOTION state. When Demoted, the
      token layer is gone: Tree.Source.Visible is nil and every file's
      Source/Tokens/LineStarts are empty; Nodes, RefMap, ExtRefMap, Symbols,
      Scopes, SymTypeX all survive, so resolution and the generic machinery
      keep working (they are node-id/symbol-table driven - verified in the
      audit). Every text/position consumer either degrades through its
      existing bounds guards or asks TPasSemaProject.EnsureHydrated first.
      The Demoted* fields are the REHYDRATION IDENTITY CHECK: a re-preprocess
      must reproduce exactly this stream or the node token indices would lie. }
    { Snapshot ReleaseTransientMaps takes before freeing NodeScope: struct
      TYPE node -> its member scope's StructSym, for every scope owned by a
      struct-kind node. The one post-analysis reader of another model's
      NodeScope is ResolveTypeExpr's anonymous-struct branch (an inline
      `record ... end` in a type slot has no name, so RefMap has nothing) -
      this map is that branch's released-mode answer. Empty until a release;
      scopes are few, so it is tiny. }
    AnonStructSyms: TPasIntMap<Integer>;
    { The same snapshot for every OTHER scope that carries a StructSym - a
      method implementation's routine scope, keyed by its owner node: the
      `Self` context TPasSemaProject.StructSymOfNode answers from NodeScope,
      which the navigation-time probe and Go To on a bare `inherited` still
      ask after a release. Empty until a release. }
    RoutineStructSyms: TPasIntMap<Integer>;
    { A procedural type written INLINE in a declaration's type slot (`var F:
      function: TCls`, a record field, an array's element) -> the unnamed
      skType symbol the resolver declares for it, so the type is a (unit,
      symbol) pair like a named one (ResolveTypeExpr, TypeDefNodeOf). Filled
      in Phase 1 and never released: unlike a struct, a procedural type owns
      no member scope to snapshot from. }
    AnonTypeSyms: TPasIntMap<Integer>;
    { `@X` under the TYPEDADDRESS switch (an AnonTypeSyms entry on an
      nkUnaryOp) -> the type it points at, X's, recorded by the project pass
      that typed X (audit E3-20). Never released. }
    AnonPointee: TPasIntMap<TSemaXType>;
    { nkAmbiguous node -> Ord(TAmbigReading), absent = arUnknown: the reading
      of the call argument the parse left open (16.3.1, audit E2-04), decided
      by what its head binds to - the resolver for a head this unit declares,
      the cross typer for any other. The tree is never rewritten for it.
      Never released: a handful of entries in the rare unit that has one, and
      the arity checks read it after every release and demotion. }
    AmbigReadings: TPasIntMap<Byte>;
    Demoted: Boolean;
    { True when this model's FINAL token stream came from the declared-pass
      re-preprocess (the per-unit $IF oracle) rather than the plain seeded
      first pass. Such a stream depended on MID-ANALYSIS oracle state and is
      not reproducible from cold - measured on the client closure: exactly
      these units (System.pas, System.Rtti, FastMM4...) failed the rehydration
      identity check. DemoteClosedUnits therefore skips them; they keep full
      text. A handful of units against ~3750 demoted. }
    OracleStream: Boolean;
    { True when the unit is a LIGHT unit (TPasSemaProject.LightPaths): parsed
      interface-only for good, its typer run like a full model's - no
      implementation section, no bodies, no implementation `uses`. Set by the
      loader before the model is registered and never written after it (a
      promotion swaps in a new model); a plain field, so it survives
      DemoteText. Status cannot say this: after the cross passes a light
      model is msCrossReady like any other. Never set on a program, library
      or package - those parse fully whatever the tree says. }
    Light: Boolean;
    { True when a project analyzes the model (TPasSemaResolver.Analyze's
      AProjectAssign): the unit typer then leaves E2010 at an assignment to
      the project's cross pass, which decides it on the whole closure's
      types through the one conversion test (TPasSemaProject.XConvX; the
      typer sees this unit's symbols alone). Set before the typer runs and
      never written after. }
    ProjectAssign: Boolean;
    { 1.2.3: the unit-qualified members CrossResolve left to the calls pass
      (TPasSemaProject.CheckLateUnitMembers) - a with body, a method body or
      a type declaration, where a with or an inherited member may still take
      the qualifier: (member node, name node, unit id) triples. Written by
      CrossResolve, emptied when judged. }
    LateUnitMembers: TArray<Integer>;
    { 3.3.2: the forward `TFoo = class;` a completing type's symbol came from
      - symbol -> the forward name's first token (its DeclNode is the
      completion's). Written by the resolver at the completion; read by
      ForwardVisibleAt, which once walked the type section per reference. }
    ForwardTokens: TPasIntMap<Integer>;
    { The names the oracle was asked for that stream - every `Declared(X)`
      and symbol question (`SizeOf(T)`, a const) the first pass could not
      answer, lower-cased, dotted names split into their segments. Empty
      unless OracleStream. AnalyzeModuleOnly reads it: an interface edit that
      touches none of these names cannot flip a branch of this stream, so the
      model stays an ordinary consumer instead of forcing a rebuild (one
      project unit guarding on `Declared(RTLVersion131)` used to turn every
      edit of the hub unit it imports into a 7 s rebuild). A first-pass
      stream that asked is checked the same way, by its open questions
      (TPasSemaProject.OracleNamesOf), not by this field. }
    OracleNames: TArray<string>;
    DemotedVisCount: Integer;
    DemotedFileSizes: TArray<Integer>;    // Length(Files[i].Source)
    DemotedTokenCounts: TArray<Integer>;  // Length(Files[i].Tokens)
    { CONTENT fingerprint per file, not just a size one. Sizes and token
      counts alone accept any edit that keeps both - `foo` -> `bar` is the
      cheap one to reach - and rehydration would then install text and
      positions from a DIFFERENT parse than the one Symbols/RefMap were built
      from: a wrong answer where the contract above promises none. }
    DemotedFileHashes: TArray<Cardinal>;  // FNV-1a over Files[i].Source
    { TPasSemaProject.EnsureHydrated's memo of a FAILED rehydration: the
      stamp of what it read (the buffer generation and every file's write
      time and size), '' when none. A call with the same stamp fails at
      once instead of re-preprocessing the file - a changed library file
      cost a full preprocess per completion row and per reference hit
      (audit C1-35). A new model starts without one. }
    HydrateFailStamp: string;
    DemotedHeads: TArray<Byte>;           // per symbol: Ord(TPasRoutineHead)
    // PropSpecWord's answers: every `read` / `write` nkPropSpec node, in
    // node order, as node * 2 + Ord(it is a write).
    DemotedPropSpecs: TArray<Integer>;
    DemotedUnitName: string;              // DeclUnitName's answer
    // DemotedIntArg: the literal N of every `type AnsiString(N)` and
    // `string[N]` this unit declares, by N's node - filled by the project
    // (TPasSemaProject.DemoteText) before the text goes.
    DemotedArgNodes: TArray<Integer>;
    DemotedArgVals: TArray<Int64>;
    // DemotedRange: the bounds of every enumeration and subrange type this
    // unit declares, by symbol, ascending - filled by the project too.
    DemotedRangeSyms: TArray<Integer>;
    DemotedRangeLo, DemotedRangeHi: TArray<Int64>;
    { RoutineScopeName's snapshot: the routine scopes that own a named
      declaration (NamedDeclRoot), ascending, and their names. Only those -
      most routine scopes own none. }
    DemotedRoutineScopes: TArray<Integer>;
    DemotedRoutineNames: TArray<string>;
    { The parser's own rows as AddParseDiags received them (VisIndex-based),
      kept through DemoteText: a parse-donor hit reuses the tree, not the
      parse, and re-adds them from here - otherwise an unedited unit with a
      syntax error turned clean on the next rebuild. }
    ParseDiags: TArray<TPasParseDiag>;
    constructor Create(const ATree: TPasTree);

    function SymCount: Integer;
    function AddScope(AKind: TSemaScopeKind; AParent, AOwnerNode: Integer):
      Integer;
    procedure JoinScope(AScope, AAdditional: Integer);
    { Joins AShadowing so it is searched BEFORE AScope's own names - the one
      precedence a plain JoinScope cannot express - from token AFromToken on.
      See TSemaScope.Shadowing. }
    procedure JoinScopeShadowing(AScope, AShadowing, AFromToken: Integer);
    { The one Shadowing join of AScope that answers at AAtToken: the last
      joined at or before it - the helper active there (15.3.3, 15.3.4: an own
      helper applies from its declaration on, and a later one hides it). No
      position (AAtToken < 0) is the end of the unit: the last joined.
      NIL_SCOPE when none applies yet. }
    function ActiveShadow(AScope: PSemaScope; AAtToken: Integer): Integer;
      inline;
    // Adds a symbol to the arena (does not register a name). ANameKey, when
    // non-empty, is a PRECOMPUTED PasNameKey(AName) - callers that already
    // built the key for their own lookup pass it to avoid lowering twice.
    function AddSymbol(AScope: Integer; AKind: TSemaSymbolKind;
      const AName: string; ADeclNode: Integer;
      const ANameKey: string = ''): Integer; overload;
    { The same, named by the identifier token ANameNode (display name = its
      text, '&' kept; key = AKey, which must be PasNodeKey of that node): no
      string is built for a spelling the Phase-1 pool already holds. }
    function AddSymbol(AScope: Integer; AKind: TSemaSymbolKind;
      ANameNode, ADeclNode: Integer; const AKey: TSemaKey): Integer; overload;
    // Brackets Phase 1 (TPasSemaResolver.Analyze): between the two, AddSymbol
    // shares one heap string per distinct spelling (see FNamePool).
    procedure BeginNamePool;
    procedure EndNamePool;
    // Registers NameLower -> symbol in a scope's dictionary + order list.
    procedure BindName(AScope, ASym: Integer);
    // The same with the name's hash at hand (a TSemaKey's Hash, which is
    // PasNameHash of the key): DeclareSym hashed it for its FindLocal
    // already (audit C1-09).
    procedure BindNameH(AScope, ASym: Integer; AHash: Cardinal);
    // Appends to a scope's declaration-order list WITHOUT (re)binding a name -
    // the overload/duplicate branches of DeclareSym. Honours copy-on-write on
    // a shared-container scope, same as BindName.
    procedure AddToOrder(AScope, ASym: Integer);
    // TSemaNames.Reserve on a fresh scope that expects about ACount names.
    procedure ReserveNames(AScope, ACount: Integer);
    { Bulk-adopts a seed TEMPLATE: copies ASyms into Symbols[0..N-1] (string
      fields share their heap data by refcount - no per-name allocation) and
      re-stamps each record's Scope to AScope. ONLY valid on an empty symbol
      arena: the template's name dictionary maps names to indices 0..N-1.
      Returns False (and does nothing) when the arena is not empty - the
      caller then falls back to seeding symbol by symbol. }
    function AdoptSeededSymbols(const ASyms: TArray<TSemaSymbol>;
      AScope: Integer): Boolean;
    // Local lookup in one scope (no chain).
    function FindLocal(AScope: Integer; const ANameLower: string): Integer;
      overload;
    { Every lookup below also takes a TSemaKey - the string forms are that
      overload over SemaKey(ANameLower). A key built once (PasNodeKey over the
      referring identifier, or SemaKey over a string) carries its hash, so a
      chain walk over it hashes nothing. }
    function FindLocal(AScope: Integer; const AKey: TSemaKey): Integer;
      overload; inline;
    { AAtToken, when not -1, is the referring token: it picks the Shadowing
      join that answers (ActiveShadow) here and in every join followed. }
    function FindLocalDeep(AScope: Integer; const AKey: TSemaKey;
      ADepth: Integer = 0; AAtToken: Integer = -1): Integer; overload;
    function ResolveAt(AScope: Integer; const AKey: TSemaKey;
      AAtToken: Integer): Integer; overload;
    function ResolveByArityAt(AScope: Integer; const AKey: TSemaKey;
      AAtToken: Integer; AWantGeneric: Boolean): Integer; overload;
    { FindLocal / FindLocalDeep with the key's PasNameHash supplied by the
      caller. For every loop that looks ONE name up in a chain of scopes - a
      parent climb, an ancestor or helper walk, across models too (the hash
      is a function of the key alone): hash once before the loop. 84% of
      consecutive lookups on the client closure repeat the previous key, and
      rehashing it per scope was a third of the lookup cost. }
    function FindLocalH(AScope: Integer; const ANameLower: string;
      AHash: Cardinal): Integer; inline;
    function FindLocalDeepH(AScope: Integer; const ANameLower: string;
      AHash: Cardinal; ADepth: Integer = 0): Integer;
    // AScope's own names, then its Additional (joined) scopes, most-recently
    // -added first, EACH CHECKED THE SAME WAY (so a joined scope's own
    // joins are reachable too - e.g. a class's member scope has a nested
    // enum's values joined into IT; a routine implementing that class's
    // method joins the class's member scope in turn, and must still see the
    // enum values two joins deep). FindLocal alone is one level only; this
    // is what Resolve actually needs at each scope of its PARENT climb.
    function FindLocalDeep(AScope: Integer; const ANameLower: string;
      ADepth: Integer = 0): Integer; overload;
    { The ENUMERATING counterpart of FindLocalDeep, for completion: every
      symbol visible through AScope, reported in exactly the order the lookup
      would try them - Shadowing joins (recursive) first, then the scope's own
      declaration-order list, then Additional joins most-recently-added first
      (recursive). A caller deduplicating by NameLower and keeping the FIRST
      hit therefore reproduces FindLocalDeep's precedence. Does NOT climb
      Parent - that is the caller's chain walk, same split as the lookups.
      Of the Shadowing joins only the one active at AAtToken (ActiveShadow). }
    procedure EnumScopeDeep(AScope: Integer; const AOnSym: TPasSymEnumProc;
      ADepth: Integer = 0; AAtToken: Integer = -1);
    { FindLocalDeep and EnumScopeDeep without AScope's own Shadowing joins.
      A struct member scope's are its unit's helpers (JoinHelperScopes),
      joined for that unit's Phase 1; the project's member walks take the
      helper active in the REFERRING unit from the registry instead
      (TPasSemaProject.HelperMemberHit), so the joins must not answer there
      - an implementation-section helper leaked into every importer, and a
      helper hidden by a later one stayed reachable (15.3.3, 15.3.4). }
    function FindLocalNoHelpers(AScope: Integer; const AKey: TSemaKey): Integer;
    procedure EnumScopeNoHelpers(AScope: Integer;
      const AOnSym: TPasSymEnumProc);
    // Full lookup: self -> additional (reverse) -> parent -> ...
    function Resolve(AScope: Integer; const ANameLower: string): Integer;
      overload;
    function Resolve(AScope: Integer; const AKey: TSemaKey): Integer; overload;
    { Resolve without AScope's own join of SystemScope, the seeded names - for
      a used unit's interface, where a caller knows the seed cannot answer.
      See the implementation. }
    function ResolveSkipSeed(AScope: Integer; const AKey: TSemaKey): Integer;
    { Resolve honouring block-scope POSITION - see the implementation. Only a
      reference lookup passes a real AAtToken; everything else passes -1. }
    function ResolveAt(AScope: Integer; const ANameLower: string;
      AAtToken: Integer): Integer; overload;
    { ResolveAt restricted to one side of the GENERIC/non-generic split, since
      arity is part of a type's identity. See the implementation. }
    function ResolveByArityAt(AScope: Integer; const ANameLower: string;
      AAtToken: Integer; AWantGeneric: Boolean): Integer; overload;
    function FindByArityDeep(AScope: Integer; const ANameLower: string;
      AWantGeneric: Boolean): Integer;
    function DeclaredAfter(ASym, AAtToken: Integer): Boolean;
    { True when ASym, found through AScope (a method body's routine scope),
      is a member of an OUTER type of the method's qualifier: a struct scope
      joined into AScope other than the innermost type's own. }
    function IsOuterStructHit(AScope, ASym: Integer): Boolean;
    { Is ANode in the HEADING of the method implementation whose routine
      scope is ARoutineScope - its parameter list, result type, a generic
      constraint - rather than its body, a directive or an attribute? There
      the type's own members rank after the unit's declarations made so far,
      as in the type's declaration (spec 3.3.2; F53). }
    function InMethodHeading(ANode, ARoutineScope: Integer): Boolean;
    { The routine scope of the method implementation ANode sits in - its
      body, its heading, a routine nested in it; NIL_SCOPE elsewhere. }
    function MethodScopeOf(ANode: Integer): Integer;
    { A declaration of this unit itself named AKey and declared before
      AAtToken - unit level of either section, or an enum value joined there;
      not a compiler seed, not a `uses` entry's name - searched from AScope
      out. In a nested type's method it outranks the outer types' members
      (spec 3.3.2, step 5; F52); NIL_SYM when there is none. A type
      completing a forward counts from the forward on (ForwardVisibleAt):
      `I = interface;` above a member list that declares a method `I` keeps
      a parameter typed `I` the interface (3.3.2; dcc64 37.0, 2026-12-16). }
    function UnitDeclBefore(AScope: Integer; const AKey: TSemaKey;
      AAtToken: Integer): Integer;
    { ASym, declared after AAtToken, a type completing a forward `TFoo =
      class;` (sfCompletesForward) whose forward lies before AAtToken in its
      type section? }
    function ForwardVisibleAt(ASym, AAtToken: Integer): Boolean;
    { True when ANode sits in the BODY of a `with` listed in WithUnopened -
      see that field. An identifier inside a with's own TARGET expression is
      NOT in its scope (the target is evaluated in the enclosing one), hence
      the last-child test. WithUnopened is empty for the overwhelming
      majority of units, so this costs one length check on the hot path. }
    function InUnopenedWithBody(ANode: Integer): Boolean;
    // WithUnopenedSorted from WithUnopened - once Phase 1 has listed them all.
    procedure SealWithUnopened;
    { The scope a lookup of the module's own declarations starts at:
      ImplementationScope, else InterfaceScope; NIL_SCOPE before the
      resolver has run. }
    function OwnDeclScope: Integer;
    { True when ANode, an identifier in a METHOD body, is bound to a
      declaration dcc reaches only after the method's own type and its
      ancestors: a unit-level declaration of this unit (either section, an
      enum value joined there) or a member of an outer type of a nested
      method's qualifier. Phase 1 joins the type's own members into the
      body's scope but none of its ancestors' - those may live in other units,
      the project's inherited pass is what walks them - so such a binding is
      right only when no ancestor declares the name (F40: `WriteError;` in a
      TStream descendant went to System.Classes' implementation routine of
      that name). }
    function BoundPastStruct(ANode: Integer): Boolean;
    { Frees the analysis-time maps of a unit the host is not EDITING:
      ExprType (a nodes-sized array), ExprTypeX, WithUnopened and NodeScope.
      Navigation still reads them: the cross typer's probe (WithTargetTypeX,
      which Find Destructions and the with resolution of a click run) reads
      ExprType and NodeScope of any model. So every such read goes through a
      guard that answers "untyped" on a released model - IntraType for
      ExprType; NodeScope's readers check its length and fall back to the
      snapshots (AnonStructSyms, RoutineStructSyms). ExprTypeX is emptied,
      not dropped, so existing TryGetValue readers need no guard. A released
      model's probe answers are therefore the intra-unit types it lost - an
      answer degrades, it never crashes. Completion reads these maps for the
      ACTIVE file only, which the caller keeps. See
      TPasSemaProject.ReleaseTransientMaps for the contract - this is not
      called during any analysis. }
    procedure ReleaseTransientMaps;
    { ExprType[ANode] with the bound the release needs: NIL_SYM for a node
      past the array - every node of a released model (ExprType = nil). The
      reader of choice for any ExprType read a navigation-time probe can
      reach. }
    function IntraType(ANode: Integer): Integer; inline;
    { The member-scope struct symbol stamped on a struct TYPE node - from
      NodeScope while it lives, from the release-time snapshot afterwards.
      NIL_SYM when the node owns no such scope. }
    function StructSymAtNode(ANode: Integer): Integer;
    { The innermost struct whose scope ENCLOSES ANode - the `Self` context
      there, as opposed to StructSymAtNode's "this node IS the struct".
      Climbs the node's parents to the nearest scope, then that scope's
      parents: StructSym is stamped both on a struct's own member scope and
      on a method IMPLEMENTATION's routine scope, so this answers inside a
      declaration and inside a body alike. NIL_SYM outside any struct.
      Reads NodeScope, so it is an ANALYSIS-TIME query - a demoted model
      (ReleaseTransientMaps) answers NIL_SYM. }
    function EnclosingStructSym(ANode: Integer): Integer;
    { The routine head word of ASym (skRoutine), from the head token - or,
      on a demoted model, from the snapshot DemoteText took. rhNone for a
      symbol that is not a routine or has no routine node. }
    function RoutineHead(ASym: Integer): TPasRoutineHead;
    { ASym, a field or variable, is a struct's `class var`: the nkVarSec its
      declaration sits in has Aux = 1 (the parser eats both keywords and
      marks the run - a plain field written after `class var` stays one).
      Read off the tree, so a demoted model answers too. }
    function IsClassVar(ASym: Integer): Boolean;
    { Can the member ASym be named on the TYPE itself, or on a class
      reference (TFoo.X, C.X with C: class of TFoo - 15.2.1)? Constructors,
      class methods (nkRoutine.Aux = 1), class properties (nkPropertyDecl.Aux
      = 1), class vars (IsClassVar), nested types, consts,
      enum values. Node kinds and the routine head only: a demoted model
      answers. }
    function ClassSideMember(ASym: Integer): Boolean;
    { ASym, a routine, carries `overload` on its declaration or on the header
      its parameters live under (an implementation may leave it off). Read
      from sfOverloadDirective, so a demoted model answers too. }
    function RoutineSaysOverload(ASym: Integer): Boolean;
    { The reading of the nkAmbiguous ANode - AmbigReadings, arUnknown when
      nothing decided it yet. }
    function AmbigReadingOf(ANode: Integer): TAmbigReading;
    { What an nkAmbiguous head bound to ASym (a symbol of THIS model) makes
      of it (16.3.1, dcc64 37.0): a type, or a routine whose overload set
      holds a generic one, reads as type arguments; any other value - a
      variable, constant, field, parameter, property, enum value, a
      non-generic routine - as comparisons; anything else is arUnknown. }
    function AmbigReadingForSym(ASym: Integer): TAmbigReading;
    { The ONE accessor for an nkAmbiguous call argument's structure: how many
      arguments it stands for - 1 (the generic call or cast), n (n list
      items: `H < I1`, I2..In-1, `In > (E)`), -1 while the reading is
      unknown. }
    function AmbigArgCount(ANode: Integer): Integer;
    { Its AIndex-th argument (0-based, below AmbigArgCount): True for a
      comparison - ALeft and ARight its operands, the head and the first item
      (`<`) or the last item and the parenthesised tail (`>`); False for a
      node standing as it is - a middle item, or ANode itself in the generic
      reading. }
    function AmbigArg(ANode, AIndex: Integer; out ALeft, ARight: Integer):
      Boolean;
    { The nkIdent that names an nkAmbiguous's head: the head itself, or the
      last segment of a dotted one. }
    function AmbigHeadName(ANode: Integer): Integer;
    { Does the struct scope AScope declare a `class operator` named
      ANameLower (`implicit`, `explicit`, `round`, ...)? An operator is never
      bound by name (9.3.1 - TPasSemaResolver.DeclareSym), so it is found by
      walking the scope's declaration order. }
    function DeclaresOperator(AScope: Integer;
      const ANameLower: string): Boolean;
    { 6.6.1: the overload a bare routine name means where it is a VALUE (a
      qualifier, a `with` target, an inline initializer) - of AHead's chain,
      with the interface section's set beside an implementation-section head,
      the first that takes no parameters, else the first whose parameters all
      have defaults; never a class constructor or destructor (15.1.5).
      NIL_SYM when there is none. This model's declarations only. }
    function ParamlessOverload(AHead: Integer): Integer;
    // ASym is a `class` routine - its nkRoutine carries Aux = 1 (6.1).
    function IsClassRoutine(ASym: Integer): Boolean;
    { ASym is a CLASS constructor or destructor (15.1.5) - never nameable:
      no call, no member list, no completion row may offer it. Reads the
      routine node's Aux and RoutineHead, so a text-demoted model answers
      too. The one test the project's member walks and completion share. }
    function IsClassCtorDtor(ASym: Integer): Boolean;
    { The innermost struct whose scope encloses AScope - StructSym stamped on
      a struct's member scope and on a method implementation's routine
      scope. NIL_SYM outside any struct. EnclosingStructSym's scope half. }
    function EnclosingStructSymOfScope(AScope: Integer): Integer;
    { The scope a declaration that a reader looks up BY NAME ends in - the
      unit scope or the implementation scope - or NIL_SCOPE when ASym is not
      one. The one rule of every name list: the Go To outline
      (TPasNavigator.ProjectOutline), FindDeclarations, and the hosts' symbol
      searches. One is a module-level declaration, a member of a type (an
      enum's value only when AEnumValues), and a routine NESTED in a routine
      body or a type declared there with its members, at any depth. Not one:
      a routine's local variable or constant, a parameter, `Result`, what an
      anonymous method or a block declares, a builtin, a symbol with no
      declaration node. Scopes and node kinds only, so a demoted model
      answers too. (2026-10-23: Go To found no nested routine - the lists
      stopped at the first routine scope.) }
    function NamedDeclRoot(ASym: Integer; AEnumValues: Boolean): Integer;
    { The owner chain of a declaration made in AScope, outer first:
      `TOuter.TInner` for a struct member, `TFoo.Bar` for a declaration in
      the body of the method TFoo.Bar (the header's own name segments,
      qualifiers included), `TFoo.Bar.Local` one routine deeper, '' at module
      level. What NamedDeclRoot accepts always has one. }
    function ScopeOwner(AScope: Integer): string;
    { The name a NAMED routine's scope (one opened by an nkRoutine - not an
      anonymous method's, a procedural type's or a property signature's)
      spells in its header, qualifiers joined: `TFoo.Bar`, `Outer`. Read
      from the header's name segments, or on a demoted model from the
      snapshot DemoteText took of every scope ScopeOwner can reach. '' for
      any other scope. }
    function RoutineScopeName(AScope: Integer): string;
    { Stage 2 of the release: snapshots RoutineHead for every routine symbol
      and the stream identity counts, then frees the whole text layer
      (Visible + per-file Source/Tokens/LineStarts). See the Demoted field. }
    procedure DemoteText;
    { Installs APre as this model's token layer IF it is stream-identical to
      the demoted one (same file count, per-file source sizes and token
      counts, same visible count) - the guard that a changed file can only
      ever mean "no answer", never a wrong position. False leaves the model
      demoted. }
    function TryRehydrate(const APre: TPasPreprocessed): Boolean;
    { TryRehydrate's identity test alone, installing nothing: would APre
      reproduce this demoted model's stream? False on a model that is not
      demoted. The parse-donor path uses it to graft a DEMOTED donor's nodes
      onto a stream the adopting project preprocessed itself, leaving the
      donor untouched (it may be serving other readers). }
    function DemotedStreamMatches(const APre: TPasPreprocessed): Boolean;
    { The cheap half, before any preprocessing: does AText (what a run would
      read for Files[AFileIdx] now) have the demoted file's size and
      fingerprint? False on a model that is not demoted. }
    function DemotedFileMatches(AFileIdx: Integer; const AText: string): Boolean;
    { The donor path's copy of this model, taken under its lock - see
      TPasSemaDonorView. DemoteText and TryRehydrate take the same lock (a
      TMonitor on the model itself) for their writes: the only writers of
      Tree.Source and the Demoted* fields after the load. }
    function TakeDonorView: TPasSemaDonorView;
    procedure AddDiag(const ADiag: TSemaDiag);
    { The parser's own diagnostics, folded in as E2029 rows at the token they
      name. Without this a syntax error is INVISIBLE to every host that reads
      Diags - the demo showed only the false E2035 the truncated call caused,
      and nothing once that was fixed. dcc's nearest code: E2029 is its
      "X expected but Y found". }
    procedure AddParseDiags(const ADiags: TArray<TPasParseDiag>);
    { The hint directives of every declaration, read once while the text is
      here (spec 2.5.2): the four sfHint* flags, sfVirtual, HintTexts,
      UnitHints, HasHints. Called by AddParseDiags - the one call every load
      path makes after Phase 1, with ReportOptions set - and only under
      roWarnings. A standalone routine's implementation heading adds its own
      to the declaration's (HintImplTok); a method's is the body's context
      alone and is read where the body is judged. }
    procedure StampHintFlags;
    { THE QUERY a checker asks before it reports a hint or a warning (spec
      1.3.6): is ACode ('W1000', 'H2164') reported at visible token
      AVisIndex, and as what? False at once when the host did not ask for
      that kind (ReportOptions); otherwise the unit's hints / warnings state
      at that token decides - the project's settings with every live
      directive before the token applied. ASeverity is svError for a warning
      the settings raise to an error. WHICH token is the message's own rule:
      the token after the name for W1000, the token after a routine's final
      `end` for the flow messages (the spec's table). Any code that is
      neither a W nor an H is an error and always reported. ReportsAfter is
      the same for a directive that recorded its WarnRefs row count. }
    function ReportsAt(AVisIndex: Integer; const ACode: string;
      out ASeverity: TPasSeverity): Boolean;
    function ReportsAfter(ASeq: Integer; const ACode: string;
      out ASeverity: TPasSeverity): Boolean;
    function DirectiveWord(const ADiag: TPasPPDiagnostic): string;
    function AfterFinalEnd: Integer;
    function TextAfterFinalEnd(out AFile: Integer): Integer;
    { What a load path put on AFrom after its Phase 1, for a model built
      again over AFrom's own tree: the parser's and the lexer's rows (through
      AddParseDiags, from AFrom.ParseDiags) and the `$IF` oracle's verdict on
      the stream (OracleStream, OracleNames). The module path's consumer redo
      re-runs Phase 1 over a consumer's tree and swapped the result in
      without them: a consumer with a syntax error lost its E2029 rows, and an
      oracle-decided stream became an ordinary one, so the consumer-oracle
      refusal stopped guarding it (audit A3-36). }
    procedure CopyLoadState(AFrom: TPasSemaModel);
    { Cuts Diags back to its filled prefix. The project driver calls this at
      the end of every analysis entry point, BEFORE any consumer enumerates
      Diags with Length/High. Drops an E2289 that an error precedes in its
      file (DropHiddenE2289). }
    procedure TrimDiags;
    { dcc reports an E2289 only while the compile has no error yet (spec
      19.3.2, dcc64 37.0, local/probe-park/sa-parser W1-W12): an E2003, an
      argument's E2035, an earlier E2289 - any error before it, or on its
      line - hides it. Emulated within a file: an E2289 goes when an E or F
      diagnostic of the same file stands on an earlier line, on its line, or
      (another E2289) earlier on its line. Errors of a unit compiled before
      this one are not weighed. Off with GSemaAllE2289. }
    procedure DropHiddenE2289;
    { An undeclared identifier ends dcc's reading of its statement (spec
      5.1, dcc64 37.0, local/probe-park/sa2-stmt S28-S30, spec audit g6
      X07): `raise at P` with `at` undeclared is only the E2003, `G := Zork
      G` too. A parser E2066 (TPasParseDiag.Node, the construct it ends) goes
      when an E2003 stands inside that construct before it - or any syntax
      or lexical error (a row with no node: `X := A >< B`, `D := .5`, `S :=
      #$G`): after its first error dcc skips the rest of the construct up
      to the token that resumes it, so `if A >< B then G := 1 2` keeps the
      E2066 of the statement nested after `then`; one at the E2066's own
      token is the one report of that position (spec 5, dcc64 37.0). }
    procedure DropHiddenE2066;
    { dcc judges a call's argument at the token after it, so an argument
      error found there takes that token and the syntax error at it is not
      reported (spec 6.2.6, dcc64 37.0, local/sa10-2026-11/probes/r1: `P(1..3)`
      against an open array is E2192 at the `..` alone). A parser E2029 goes
      when an E2192 stands at its file, line and column - or an E2034, an
      empty argument slot past every parameter (6.2.5: `K(1,, 2)`). }
    procedure DropHiddenE2029;
    // How many Diags are filled (Length(Diags) is capacity until TrimDiags).
    property DiagCount: Integer read FDiagCount;
    // Drops the rows after the first ACount: a pass that abandons a unit to
    // run it again (TPasSemaProject.RunHintUseOver) takes back what it said.
    procedure TruncateDiags(ACount: Integer);
    { Which accessor a property specifier node (nkPropSpec) is: 1 `read`,
      2 `write`, 0 any other word, a node of another kind or a model with
      no text. Asked of the unit declaring a property by the hint and
      warning checks of the units that use it, so a text-demoted model
      answers too, from the snapshot DemoteText took. }
    function PropSpecWord(ANode: Integer): Integer;
    { The unit's name as its heading writes it (`System.SysUtils`), '' for
      a tree with no name node. A hint or warning that names a type of
      another unit asks the declaring model, so a text-demoted one answers
      too, from the snapshot DemoteText took. }
    function DeclUnitName: string;
    { The value of the literal at ANode, for a text-demoted model: the N of
      a `type AnsiString(N)` or a `string[N]` declared here, which the
      string conversion checks of another unit ask for. False for any other
      node - an N written as a constant's name is not kept. }
    function DemotedIntArg(ANode: Integer; out AValue: Int64): Boolean;
    { The bounds of the enumeration or subrange type ASym of a text-demoted
      model (TPasSemaProject.OrdFactsX reads them off the declaration's
      text otherwise). False for a type with no range read. }
    function DemotedRange(ASym: Integer; out ALo, AHi: Int64): Boolean;
    { Is a diagnostic already anchored at this CST node? For a pass that can
      reach the same failure twice (the cross-type pass runs per driver path and
      a node can be visited from more than one expression) and wants dcc's one
      report per site. Linear, so only for the error path. }
    function HasDiagAt(ANode: Integer): Boolean;
    { Lists AWith with the unopened `with` statements after Phase 1 - the
      project found a target member Phase 1 could not see (a helper of a
      type of this unit declared in a unit using it, 15.3.4) - and drops
      what Phase 1's typer said over its body, which TPasSemaTyper.Diag
      would have withheld had it been listed then: the diagnostics the typer
      added (TyperDiagFrom..TyperDiagTo) and the expressions it held for a
      recheck. RecheckWithBodies decides the body again, as for any other
      unopened one. }
    procedure ReopenWith(AWith: Integer);
    // Is AWith itself one of WithUnopened?
    function WithListedUnopened(AWith: Integer): Boolean;
  end;

{ Any name -> its lookup key: lower-cased, leading '&' stripped. `&Foo` and
  `Foo` name the same thing - see the implementation. }
function PasNameKey(const AName: string): string;

{ The hash TSemaNames keys on: FNV-1a over the key's UTF-16 code units (one
  step per char, not per byte). Pass a lookup KEY (PasNameKey form). }
function PasNameHash(const AKey: string): Cardinal; inline;

{ A key string as a TSemaKey (see there): AKey must already BE a key. }
function SemaKey(const AKey: string): TSemaKey; inline;
{ The key of the ALen source chars at AText: '&' skipped, hashed folded. }
function SemaSliceKey(AText: PChar; ALen: Integer): TSemaKey;
{ The key of identifier node ANode of ATree, straight off its token -
  TPasTree.NodeNameLower's key, not built. Empty (Len 0) where NodeNameLower
  answers '' (no such node, no token layer). }
function PasNodeKey(const ATree: TPasTree; ANode: Integer): TSemaKey;
{ Has the function ANode of ATree (a routine or a literal, the node holding
  its nkRoutineBody) no implicit Result - $X- at its body's first token, its
  first declaration or its `begin` (spec 1.3.1)? A routine without a body:
  False. With AInside, ANode is any node and the innermost routine body
  around it is asked (False outside every body). The resolver declares no
  Result then, and the project reports a `Result` nothing binds there as
  E2003, as dcc does. }
function PasResultWithheld(const ATree: TPasTree; ANode: Integer;
  AInside: Boolean): Boolean;
{ TPasTree.NodeNameLower(ANode) = ANameLower (a key string), with no string
  built and no hash taken: the length decides most nodes alone - for a scan
  that tests node after node against one name. }
function PasNodeNameIs(const ATree: TPasTree; ANode: Integer;
  const ANameLower: string): Boolean;
{ Does the key string ANameLower equal AKey? The comparison TSemaNames uses. }
function SemaKeyEquals(const ANameLower: string; const AKey: TSemaKey): Boolean;
  inline;
{ SemaKeyEquals' folding half: the AKey.Len chars at AName (a key) against a
  Raw key. Out of line - a loop does not inline. }
function SemaRawKeyEquals(AName: PChar; const AKey: TSemaKey): Boolean;
{ The key as a string (PasNameKey form) - for the rare caller that must keep
  or concatenate it. }
function SemaKeyText(const AKey: TSemaKey): string;

type
  { Where a thread's AddDiag calls on one model go instead of the model: a
    pass that splits ONE model's work over several workers gives each its
    own sink and appends the sinks to the model in work order afterwards, so
    the model's rows come out as one worker would have written them. }
  TSemaDiagSink = record
    Model: TPasSemaModel;
    Diags: TArray<TSemaDiag>;
    Count: Integer;
  end;
  PSemaDiagSink = ^TSemaDiagSink;

threadvar
  // The calling thread's sink, nil when it writes to the models directly.
  GSemaDiagSink: PSemaDiagSink;

var
  { Every E2289 where its group's walk ends, not only those dcc would show
    (TPasSemaModel.DropHiddenE2289) - for tests of the walk and for tools. }
  GSemaAllE2289: Boolean = False;

{ TSemaXType value helpers: the null value, its test, and a plain
  (uninstantiated) wrapper - so a caller of FindMemberX/WithTargetTypeX can
  build and test the record without knowing its field conventions. Here,
  beside the record, since the conversion rules (TSemaConvView,
  PasTree.Sema.Types) read types through them too. }
// Inline: about 370 call sites on per-node and per-hop paths (audit C1-25).
function XNil: TSemaXType; inline;
function XValid(const AX: TSemaXType): Boolean; inline;
function XPlain(AMid, ASym: Integer): TSemaXType; inline;

implementation

uses
  System.SysUtils,
  PasTree.SourceManager;   // PasIncludeFileName, an F1026's file name

function XNil: TSemaXType;
begin
  Result.UnitId := NIL_SYM;
  Result.Sym := NIL_SYM;
  Result.Inst := NIL_INST;
end;

function XValid(const AX: TSemaXType): Boolean;
begin
  Result := AX.Sym <> NIL_SYM;
end;

function XPlain(AMid, ASym: Integer): TSemaXType;
begin
  Result.UnitId := AMid;
  Result.Sym := ASym;
  Result.Inst := NIL_INST;
end;

const
  // Names up to this many: an exact-length array scanned linearly. Measured
  // on the client closure: 80% of named scopes hold <= 4 names, and a miss
  // over <= 8 hashes is one cache line.
  CLinearNames = 8;

// The three name hashes are PasFnv1a (PasTree.Types - the one copy of the
// algorithm and of its overflow guard, audit D1-11).
function PasNameHash(const AKey: string): Cardinal;
begin
  Result := PasFnv1a(PChar(AKey), Length(AKey), False);
end;

// PasNameHash of the folded slice - the same value PasNameHash gives the
// string PasNameKey would build from it.
function FoldedSliceHash(AText: PChar; ALen: Integer): Cardinal;
begin
  Result := PasFnv1a(AText, ALen, True);
end;

function RawSliceHash(AText: PChar; ALen: Integer): Cardinal;
begin
  Result := PasFnv1a(AText, ALen, False);
end;

function SemaKey(const AKey: string): TSemaKey;
begin
  Result.Text := Pointer(AKey);
  Result.Len := Length(AKey);
  Result.Hash := PasNameHash(AKey);
  Result.Raw := False;
end;

function SemaSliceKey(AText: PChar; ALen: Integer): TSemaKey;
begin
  if (ALen > 0) and (AText^ = '&') then
  begin
    Inc(AText);
    Dec(ALen);
  end;
  Result.Text := AText;
  Result.Len := ALen;
  Result.Hash := FoldedSliceHash(AText, ALen);
  Result.Raw := True;
end;

function PasNodeKey(const ATree: TPasTree; ANode: Integer): TSemaKey;
var
  LText: PChar;
  LLen: Integer;
begin
  ATree.NodeSlice(ANode, LText, LLen);
  Result := SemaSliceKey(LText, LLen);
end;

function PasResultWithheld(const ATree: TPasTree; ANode: Integer;
  AInside: Boolean): Boolean;
var
  LBody: Integer;
begin
  if (Length(ATree.Source.SwitchEvents) = 0) or (ANode = NIL_NODE) then
    Exit(False);
  if AInside then
  begin
    LBody := ANode;
    while (LBody <> NIL_NODE) and (ATree.Nodes[LBody].Kind <> nkRoutineBody) do
      LBody := ATree.Nodes[LBody].Parent;
  end
  else
  begin
    LBody := ATree.Nodes[ANode].FirstChild;
    while (LBody <> NIL_NODE) and (ATree.Nodes[LBody].Kind <> nkRoutineBody) do
      LBody := ATree.Nodes[LBody].NextSibling;
  end;
  Result := (LBody <> NIL_NODE) and
    not ATree.Source.SwitchAt(ATree.Nodes[LBody].FirstToken, optX);
end;

function PasNodeNameIs(const ATree: TPasTree; ANode: Integer;
  const ANameLower: string): Boolean;
var
  LText: PChar;
  LLen, LIdx: Integer;
begin
  // NodeNameLower's steps: the node's slice ('' when it has none), the '&'
  // dropped, each char folded with PasFoldChar.
  ATree.NodeSlice(ANode, LText, LLen);
  if (LLen > 0) and (LText^ = '&') then
  begin
    Inc(LText);
    Dec(LLen);
  end;
  if LLen <> Length(ANameLower) then
    Exit(False);
  for LIdx := 0 to LLen - 1 do
    if PasFoldChar(LText[LIdx]) <> ANameLower[LIdx + 1] then
      Exit(False);
  Result := True;
end;

function SemaRawKeyEquals(AName: PChar; const AKey: TSemaKey): Boolean;
var
  LIdx: Integer;
begin
  for LIdx := 0 to AKey.Len - 1 do
    if PasFoldChar(AKey.Text[LIdx]) <> AName[LIdx] then
      Exit(False);
  Result := True;
end;

function SemaKeyEquals(const ANameLower: string; const AKey: TSemaKey): Boolean;
begin
  // Same instance first: a key taken from a symbol's own (pooled) NameLower.
  if Length(ANameLower) <> AKey.Len then
    Result := False
  else if Pointer(ANameLower) = AKey.Text then
    Result := True
  else if AKey.Raw then
    Result := SemaRawKeyEquals(Pointer(ANameLower), AKey)
  else
    Result := CompareMem(Pointer(ANameLower), AKey.Text,
      AKey.Len * SizeOf(Char));
end;

function SameNameKey(const A, B: string): Boolean; inline;
begin
  Result := (Pointer(A) = Pointer(B)) or
    ((Length(A) = Length(B)) and
     CompareMem(Pointer(A), Pointer(B), Length(A) * SizeOf(Char)));
end;

function SemaKeyText(const AKey: TSemaKey): string;
var
  LIdx: Integer;
  LOut: PChar;
begin
  SetString(Result, AKey.Text, AKey.Len);
  if AKey.Raw then
  begin
    LOut := Pointer(Result);
    for LIdx := 0 to AKey.Len - 1 do
      LOut[LIdx] := PasFoldChar(LOut[LIdx]);
  end;
end;

{ TSemaNames }

function TSemaNames.Find(const AKey: TSemaKey;
  const ASyms: TArray<TSemaSymbol>): Integer;
var
  LIdx, LMask: Integer;
begin
  if FCount <= CLinearNames then
  begin
    for LIdx := 0 to FCount - 1 do
      if (FSlots[LIdx].H = AKey.Hash) and
         SemaKeyEquals(ASyms[FSlots[LIdx].S].NameLower, AKey) then
        Exit(FSlots[LIdx].S);
    Exit(NIL_SYM);
  end;
  LMask := High(FSlots);
  LIdx := Integer(AKey.Hash and Cardinal(LMask));
  repeat
    Result := FSlots[LIdx].S;
    if Result = NIL_SYM then
      Exit;   // empty slot: not here
    if (FSlots[LIdx].H = AKey.Hash) and
       SemaKeyEquals(ASyms[Result].NameLower, AKey) then
      Exit;
    LIdx := (LIdx + 1) and LMask;
  until False;
end;

procedure TSemaNames.Rehash(ACapacity: Integer);
var
  LOld: TArray<TSemaNameSlot>;
  LIdx, LAt, LMask: Integer;
begin
  LOld := FSlots;
  SetLength(FSlots, 0);
  SetLength(FSlots, ACapacity);
  for LIdx := 0 to ACapacity - 1 do
    FSlots[LIdx].S := NIL_SYM;
  LMask := ACapacity - 1;
  for LIdx := 0 to High(LOld) do
    if LOld[LIdx].S <> NIL_SYM then
    begin
      LAt := Integer(LOld[LIdx].H and Cardinal(LMask));
      while FSlots[LAt].S <> NIL_SYM do
        LAt := (LAt + 1) and LMask;
      FSlots[LAt] := LOld[LIdx];
    end;
end;

procedure TSemaNames.AddOrSet(AHash: Cardinal; ASym: Integer;
  const ASyms: TArray<TSemaSymbol>);
var
  LIdx, LMask, LCap: Integer;
begin
  if FCount <= CLinearNames then
  begin
    for LIdx := 0 to FCount - 1 do
      if (FSlots[LIdx].H = AHash) and
         SameNameKey(ASyms[FSlots[LIdx].S].NameLower, ASyms[ASym].NameLower) then
      begin
        // The head moves to ASym: the slots stop being the order.
        MaterializeOrder;
        FSlots[LIdx].S := ASym;
        AppendOrder(ASym);
        Exit;
      end;
    if FCount < CLinearNames then
    begin
      // Capacities 1, 3, 5, 7, CLinearNames. On Win64 a dynarray asks for
      // 16 + 8 per slot and the memory manager's small blocks (its own
      // 8-byte header included) come in steps of 16, so 2k+1 slots sit in
      // the very block 2k take (probed: 1 -> 32, 2..3 -> 48, 4..5 -> 64,
      // 6..7 -> 80). Growing by one reallocated for nothing every other bind
      // (2.2 M calls per client analysis, memory census 2026-09). The spare
      // slot is marked empty, so a reader of the whole array (Rehash) never
      // takes it for symbol 0.
      if FCount = Length(FSlots) then
      begin
        if FCount = 0 then
          LCap := 1
        else if FCount + 2 > CLinearNames then
          LCap := CLinearNames
        else
          LCap := FCount + 2;
        SetLength(FSlots, LCap);
        if LCap > FCount + 1 then
          FSlots[FCount + 1].S := NIL_SYM;
      end;
      FSlots[FCount].H := AHash;
      FSlots[FCount].S := ASym;
      Inc(FCount);
      if FOrder <> nil then
        AppendOrder(ASym);
      Exit;
    end;
    // The name after CLinearNames: linear array -> table, which has no order.
    MaterializeOrder;
    Rehash(16);
  end;
  LMask := High(FSlots);
  LIdx := Integer(AHash and Cardinal(LMask));
  while FSlots[LIdx].S <> NIL_SYM do
  begin
    if (FSlots[LIdx].H = AHash) and
       SameNameKey(ASyms[FSlots[LIdx].S].NameLower, ASyms[ASym].NameLower) then
    begin
      FSlots[LIdx].S := ASym;
      AppendOrder(ASym);
      Exit;
    end;
    LIdx := (LIdx + 1) and LMask;
  end;
  // A new name. Keep the table at most 75% full so a miss meets an empty
  // slot within a few probes.
  if (FCount + 1) * 4 > Length(FSlots) * 3 then
  begin
    Rehash(Length(FSlots) * 2);
    LMask := High(FSlots);
    LIdx := Integer(AHash and Cardinal(LMask));
    while FSlots[LIdx].S <> NIL_SYM do
      LIdx := (LIdx + 1) and LMask;
  end;
  FSlots[LIdx].H := AHash;
  FSlots[LIdx].S := ASym;
  Inc(FCount);
  AppendOrder(ASym);
end;

procedure TSemaNames.MaterializeOrder;
var
  LIdx: Integer;
begin
  if FOrder <> nil then
    Exit;
  // The slots are still in bind order (linear mode, every bind a new name):
  // they become the explicit list. An empty scope yields nil here, and the
  // AppendOrder that always follows makes it explicit.
  SetLength(FOrder, FCount);
  for LIdx := 0 to FCount - 1 do
    FOrder[LIdx] := FSlots[LIdx].S;
  FOrderCount := FCount;
end;

procedure TSemaNames.AppendOrder(ASym: Integer);
begin
  if FOrderCount = Length(FOrder) then
  begin
    // Exact while small - most scopes stop at a handful - then by half.
    if FOrderCount < CLinearNames then
      SetLength(FOrder, FOrderCount + 1)
    else
      SetLength(FOrder, FOrderCount + FOrderCount div 2);
  end;
  FOrder[FOrderCount] := ASym;
  Inc(FOrderCount);
end;

procedure TSemaNames.AddOrder(ASym: Integer);
begin
  MaterializeOrder;
  AppendOrder(ASym);
end;

procedure TSemaNames.Reserve(ACount: Integer);
var
  LIdx, LCap: Integer;
begin
  // Linear capacities grow 1, 3, 5, 7, CLinearNames (see AddOrSet): a struct
  // or enum scope binding seven names reallocated four times - 1.7 M
  // allocations per client analysis (perf audit 2026-10, C5). The table that
  // follows CLinearNames sizes itself.
  if (FSlots <> nil) or (ACount < 2) then
    Exit;
  LCap := ACount;
  if LCap >= CLinearNames then
    LCap := CLinearNames
  else if not Odd(LCap) then
    Inc(LCap);   // 2k+1 slots sit in the block 2k take (AddOrSet)
  SetLength(FSlots, LCap);
  // Empty slots, as AddOrSet's spare: Rehash reads the whole array.
  for LIdx := 0 to LCap - 1 do
    FSlots[LIdx].S := NIL_SYM;
end;

procedure TSemaNames.MakeUnique;
begin
  FSlots := Copy(FSlots);
  if FOrder <> nil then
    FOrder := Copy(FOrder, 0, FOrderCount);
end;

{ TSemaNamePool }

procedure TSemaNamePool.Grow;
var
  LOld: TArray<TSemaPoolSlot>;
  LIdx, LAt, LMask, LCap: Integer;
begin
  LOld := FSlots;
  LCap := Length(LOld) * 2;
  if LCap < 64 then
    LCap := 64;
  FSlots := nil;
  SetLength(FSlots, LCap);
  LMask := LCap - 1;
  for LIdx := 0 to High(LOld) do
    if LOld[LIdx].P <> nil then
    begin
      LAt := Integer(LOld[LIdx].H and Cardinal(LMask));
      while FSlots[LAt].P <> nil do
        LAt := (LAt + 1) and LMask;
      // The reference moves with the slot: no count changes.
      FSlots[LAt] := LOld[LIdx];
    end;
end;

function TSemaNamePool.Intern(const AText: string): string;
var
  LHash: Cardinal;
  LIdx, LMask: Integer;
begin
  if AText = '' then
    Exit('');
  if (FCount + 1) * 4 > Length(FSlots) * 3 then
    Grow;
  LHash := PasNameHash(AText);
  LMask := High(FSlots);
  LIdx := Integer(LHash and Cardinal(LMask));
  while FSlots[LIdx].P <> nil do
  begin
    if (FSlots[LIdx].H = LHash) and (string(FSlots[LIdx].P) = AText) then
      Exit(string(FSlots[LIdx].P));
    LIdx := (LIdx + 1) and LMask;
  end;
  FSlots[LIdx].H := LHash;
  string(FSlots[LIdx].P) := AText;   // the pool's reference
  Inc(FCount);
  Result := AText;
end;

function TSemaNamePool.InternSlice(AText: PChar; ALen: Integer;
  AFold: Boolean): string;
begin
  if ALen = 0 then
    Exit('');
  // Slots hold exact spellings hashed with PasNameHash, so a folded slice
  // hashes folded and compares folded - SemaKeyEquals' Raw mode - and an
  // exact one hashes and compares as is.
  if AFold then
    Result := InternHashed(AText, ALen, True, FoldedSliceHash(AText, ALen))
  else
    Result := InternHashed(AText, ALen, False, RawSliceHash(AText, ALen));
end;

function TSemaNamePool.InternKey(const AKey: TSemaKey): string;
begin
  if AKey.Len = 0 then
    Exit('');
  Result := InternHashed(AKey.Text, AKey.Len, AKey.Raw, AKey.Hash);
end;

function TSemaNamePool.InternHashed(AText: PChar; ALen: Integer;
  AFold: Boolean; AHash: Cardinal): string;
var
  LHash: Cardinal;
  LIdx, LMask: Integer;
  LKey: TSemaKey;
begin
  if (FCount + 1) * 4 > Length(FSlots) * 3 then
    Grow;
  LKey.Text := AText;
  LKey.Len := ALen;
  LKey.Raw := AFold;
  LHash := AHash;
  LMask := High(FSlots);
  LIdx := Integer(LHash and Cardinal(LMask));
  while FSlots[LIdx].P <> nil do
  begin
    if (FSlots[LIdx].H = LHash) and
       SemaKeyEquals(string(FSlots[LIdx].P), LKey) then
      Exit(string(FSlots[LIdx].P));
    LIdx := (LIdx + 1) and LMask;
  end;
  LKey.Hash := LHash;
  if AFold then
    Result := SemaKeyText(LKey)
  else
    SetString(Result, AText, ALen);
  FSlots[LIdx].H := LHash;
  string(FSlots[LIdx].P) := Result;   // the pool's reference
  Inc(FCount);
end;

procedure TSemaNamePool.Clear;
var
  LIdx: Integer;
begin
  for LIdx := 0 to High(FSlots) do
    if FSlots[LIdx].P <> nil then
      string(FSlots[LIdx].P) := '';   // the pool's reference released
  FSlots := nil;
  FCount := 0;
end;

{ TSemaKeyIndex }

procedure TSemaKeyIndex.Grow;
var
  LOld: TArray<TSemaKeyIndexSlot>;
  LIdx, LAt, LMask, LCap: Integer;
begin
  LOld := FSlots;
  LCap := Length(LOld) * 2;
  if LCap < 16 then
    LCap := 16;
  FSlots := nil;
  SetLength(FSlots, LCap);
  LMask := LCap - 1;
  for LIdx := 0 to High(LOld) do
    if LOld[LIdx].V1 <> 0 then
    begin
      LAt := Integer(LOld[LIdx].H and Cardinal(LMask));
      while FSlots[LAt].V1 <> 0 do
        LAt := (LAt + 1) and LMask;
      FSlots[LAt] := LOld[LIdx];
    end;
end;

function TSemaKeyIndex.TryAdd(const AKey: string; AValue: Integer): Boolean;
var
  LHash: Cardinal;
  LIdx, LMask: Integer;
begin
  if (FCount + 1) * 4 > Length(FSlots) * 3 then
    Grow;
  LHash := PasNameHash(AKey);
  LMask := High(FSlots);
  LIdx := Integer(LHash and Cardinal(LMask));
  while FSlots[LIdx].V1 <> 0 do
  begin
    if (FSlots[LIdx].H = LHash) and (FSlots[LIdx].K = AKey) then
      Exit(False);
    LIdx := (LIdx + 1) and LMask;
  end;
  FSlots[LIdx].H := LHash;
  FSlots[LIdx].V1 := AValue + 1;
  FSlots[LIdx].K := AKey;
  Inc(FCount);
  Result := True;
end;

function TSemaKeyIndex.TryGet(const AKey: TSemaKey;
  out AValue: Integer): Boolean;
var
  LIdx, LMask: Integer;
begin
  if FCount = 0 then
    Exit(False);
  LMask := High(FSlots);
  LIdx := Integer(AKey.Hash and Cardinal(LMask));
  while FSlots[LIdx].V1 <> 0 do
  begin
    if (FSlots[LIdx].H = AKey.Hash) and SemaKeyEquals(FSlots[LIdx].K, AKey) then
    begin
      AValue := FSlots[LIdx].V1 - 1;
      Exit(True);
    end;
    LIdx := (LIdx + 1) and LMask;
  end;
  Result := False;
end;

procedure TSemaKeyIndex.Clear;
begin
  FSlots := nil;
  FCount := 0;
end;

{ TSemaSymList }

function TSemaSymList.TEnumerator.GetCurrent: Integer;
begin
  if FNames.FOrder = nil then
    Result := FNames.FSlots[FIdx].S
  else
    Result := FNames.FOrder[FIdx];
end;

function TSemaSymList.TEnumerator.MoveNext: Boolean;
begin
  Inc(FIdx);
  if FNames.FOrder = nil then
    Result := FIdx < FNames.FCount
  else
    Result := FIdx < FNames.FOrderCount;
end;

function TSemaSymList.GetCount: Integer;
begin
  if FNames.FOrder = nil then
    Result := FNames.FCount
  else
    Result := FNames.FOrderCount;
end;

function TSemaSymList.GetItem(AIdx: Integer): Integer;
begin
  if FNames.FOrder = nil then
    Result := FNames.FSlots[AIdx].S
  else
    Result := FNames.FOrder[AIdx];
end;

function TSemaSymList.GetEnumerator: TEnumerator;
begin
  Result.FNames := FNames;
  Result.FIdx := -1;
end;

function TSemaSymList.ToArray: TArray<Integer>;
var
  LIdx: Integer;
begin
  SetLength(Result, GetCount);
  for LIdx := 0 to High(Result) do
    Result[LIdx] := GetItem(LIdx);
end;

{ TPasIntMap<V> }

function TPasIntMap<V>.TEnumerator.GetCurrent: TSlot;
begin
  Result := FSlots[FIdx];
end;

function TPasIntMap<V>.TEnumerator.MoveNext: Boolean;
begin
  repeat
    Inc(FIdx);
    if FIdx > High(FSlots) then
      Exit(False);
  until FSlots[FIdx].Key <> CEmptyKey;
  Result := True;
end;

function TPasIntMap<V>.Home(AKey: Integer): Integer;
begin
  // Fibonacci hashing: the top bits of key * 2^32/phi. The product is taken
  // in 64 bits so it cannot overflow under $Q+; the casts truncate, they do
  // not range-check.
  Result := Integer(Cardinal(UInt64(Cardinal(AKey)) * $9E3779B9) shr FShift);
end;

function TPasIntMap<V>.IndexOf(AKey: Integer): Integer;
var
  LMask, LKey: Integer;
begin
  if FCount = 0 then
    Exit(-1);
  LMask := High(FSlots);
  Result := Home(AKey);
  repeat
    LKey := FSlots[Result].Key;
    if LKey = AKey then
      Exit;
    if LKey = CEmptyKey then
      Exit(-1);
    Result := (Result + 1) and LMask;
  until False;
end;

procedure TPasIntMap<V>.Grow;
var
  LCap: Integer;
begin
  LCap := Length(FSlots) * 2;
  if LCap < 4 then
    LCap := 4;
  Rebuild(LCap);
end;

procedure TPasIntMap<V>.Reserve(ACount: Integer);
var
  LCap: Integer;
begin
  LCap := Length(FSlots);
  if LCap < 4 then
    LCap := 4;
  while (FCount + ACount) * 4 > LCap * 3 do
    LCap := LCap * 2;
  if LCap > Length(FSlots) then
    Rebuild(LCap);
end;

procedure TPasIntMap<V>.Rebuild(ACapacity: Integer);
var
  LOld: TArray<TSlot>;
  LIdx, LAt, LMask, LCap: Integer;
begin
  LOld := FSlots;
  LCap := ACapacity;
  FSlots := nil;
  SetLength(FSlots, LCap);
  for LIdx := 0 to LCap - 1 do
    FSlots[LIdx].Key := CEmptyKey;
  FShift := 32;
  while (1 shl (32 - FShift)) < LCap do
    Dec(FShift);
  LMask := LCap - 1;
  for LIdx := 0 to High(LOld) do
    if LOld[LIdx].Key <> CEmptyKey then
    begin
      LAt := Home(LOld[LIdx].Key);
      while FSlots[LAt].Key <> CEmptyKey do
        LAt := (LAt + 1) and LMask;
      FSlots[LAt] := LOld[LIdx];
    end;
end;

function TPasIntMap<V>.GetItem(AKey: Integer): V;
var
  LIdx: Integer;
begin
  LIdx := IndexOf(AKey);
  if LIdx < 0 then
    raise EListError.CreateFmt('TPasIntMap: key %d not found', [AKey]);
  Result := FSlots[LIdx].Value;
end;

procedure TPasIntMap<V>.SetItem(AKey: Integer; const AValue: V);
var
  LIdx: Integer;
begin
  LIdx := IndexOf(AKey);
  if LIdx < 0 then
    raise EListError.CreateFmt('TPasIntMap: key %d not found', [AKey]);
  FSlots[LIdx].Value := AValue;
end;

function TPasIntMap<V>.TryGetValue(AKey: Integer; var AValue: V): Boolean;
var
  LIdx: Integer;
begin
  LIdx := IndexOf(AKey);
  Result := LIdx >= 0;
  if Result then
    AValue := FSlots[LIdx].Value
  else
    AValue := Default(V);
end;

function TPasIntMap<V>.ContainsKey(AKey: Integer): Boolean;
begin
  Result := IndexOf(AKey) >= 0;
end;

procedure TPasIntMap<V>.AddOrSetValue(AKey: Integer; const AValue: V);
var
  LIdx, LMask: Integer;
begin
  Assert(AKey <> CEmptyKey);
  if (FCount + 1) * 4 > Length(FSlots) * 3 then
  begin
    // Grow only for a NEW key: an overwrite at the threshold must not
    // double a table that is not getting fuller.
    LIdx := IndexOf(AKey);
    if LIdx >= 0 then
    begin
      FSlots[LIdx].Value := AValue;
      Exit;
    end;
    Grow;
  end;
  LMask := High(FSlots);
  LIdx := Home(AKey);
  while FSlots[LIdx].Key <> CEmptyKey do
  begin
    if FSlots[LIdx].Key = AKey then
    begin
      FSlots[LIdx].Value := AValue;
      Exit;
    end;
    LIdx := (LIdx + 1) and LMask;
  end;
  FSlots[LIdx].Key := AKey;
  FSlots[LIdx].Value := AValue;
  Inc(FCount);
end;

procedure TPasIntMap<V>.Add(AKey: Integer; const AValue: V);
var
  LIdx, LMask: Integer;
begin
  Assert(AKey <> CEmptyKey);
  // One probe, not ContainsKey's and then AddOrSetValue's (perf audit
  // 2026-10, S6) - but at the growth threshold the duplicate check comes
  // first, so a duplicate raises with the table as it was.
  if (FCount + 1) * 4 > Length(FSlots) * 3 then
  begin
    if IndexOf(AKey) >= 0 then
      raise EListError.CreateFmt('TPasIntMap: duplicate key %d', [AKey]);
    Grow;
  end;
  LMask := High(FSlots);
  LIdx := Home(AKey);
  while FSlots[LIdx].Key <> CEmptyKey do
  begin
    if FSlots[LIdx].Key = AKey then
      raise EListError.CreateFmt('TPasIntMap: duplicate key %d', [AKey]);
    LIdx := (LIdx + 1) and LMask;
  end;
  FSlots[LIdx].Key := AKey;
  FSlots[LIdx].Value := AValue;
  Inc(FCount);
end;

procedure TPasIntMap<V>.Remove(AKey: Integer);
var
  LHole, LIdx, LHome, LMask: Integer;
begin
  LHole := IndexOf(AKey);
  if LHole < 0 then
    Exit;
  // Backward shift: pull later members of the probe run into the hole when
  // their home slot does not lie cyclically in (hole, idx] - otherwise a
  // lookup for them would stop at the hole and miss.
  LMask := High(FSlots);
  LIdx := LHole;
  repeat
    LIdx := (LIdx + 1) and LMask;
    if FSlots[LIdx].Key = CEmptyKey then
      Break;
    LHome := Home(FSlots[LIdx].Key);
    if LHole <= LIdx then
    begin
      if (LHole < LHome) and (LHome <= LIdx) then
        Continue;
    end
    else if (LHole < LHome) or (LHome <= LIdx) then
      Continue;
    FSlots[LHole] := FSlots[LIdx];
    LHole := LIdx;
  until False;
  FSlots[LHole].Key := CEmptyKey;
  FSlots[LHole].Value := Default(V);
  Dec(FCount);
end;

procedure TPasIntMap<V>.Clear;
begin
  FSlots := nil;
  FCount := 0;
  FShift := 0;
end;

function TPasIntMap<V>.GetEnumerator: TEnumerator;
begin
  Result.FSlots := FSlots;
  Result.FIdx := -1;
end;

{ TSemaScopeList }

class procedure TSemaScopeList.RaiseIndex(AIdx, ACount: Integer);
begin
  raise EArgumentOutOfRangeException.CreateFmt(
    'scope index %d out of range (count %d)', [AIdx, ACount]);
end;

function TSemaScopeList.GetItem(AIdx: Integer): PSemaScope;
begin
  if Cardinal(AIdx) >= Cardinal(FCount) then
    RaiseIndex(AIdx, FCount);
  Result := @FItems[AIdx];
end;

function TSemaScopeList.Add(AKind: TSemaScopeKind; AParent,
  AOwnerNode: Integer): Integer;
var
  LScope: PSemaScope;
begin
  if FCount = Length(FItems) then
    if FCount < 8 then
      SetLength(FItems, 8)
    else
      SetLength(FItems, FCount * 2);
  Result := FCount;
  Inc(FCount);
  // A fresh slot is zeroed (SetLength, or DropLast's Default).
  LScope := @FItems[Result];
  LScope.Kind := AKind;
  LScope.Parent := AParent;
  LScope.OwnerNode := AOwnerNode;
  LScope.StructSym := NIL_SYM;
  // Names/Symbols stay empty, with no heap behind them, until the first bind
  // (see BindName): scopes are minted per routine, per declaring block, per
  // with, per enum - and many never declare a name.
end;

procedure TSemaScopeList.DropLast;
begin
  Dec(FCount);
  FItems[FCount] := Default(TSemaScope);
end;

procedure TSemaScopeList.Trim;
begin
  // Not SetLength: see TPasArrayTrim.
  TPasArrayTrim.Exact<TSemaScope>(FItems, FCount);
end;

procedure TSemaScopeList.Clear;
begin
  FItems := nil;
  FCount := 0;
end;

{ TSemaScope }

procedure TSemaScope.EnsureOwnedContainers;
begin
  if not SharedContainers then
    Exit;
  // Copy-on-write off the shared seed containers: from here on this scope
  // owns private copies and mutating it is ordinary.
  Names.MakeUnique;
  SharedContainers := False;
end;

function TSemaScope.GetSymbols: TSemaSymList;
begin
  Result.FNames := @Names;
end;

{ TPasSemaModel }

constructor TPasSemaModel.Create(const ATree: TPasTree);
begin
  inherited Create;
  Tree := ATree;
  InterfaceScope := NIL_SCOPE;
  ImplementationScope := NIL_SCOPE;
  SystemScope := NIL_SCOPE;
  AllUsesResolved := False;
  // Symbols stays empty: AdoptSeededSymbols sizes it, GrowSyms otherwise.
  FSymCount := 0;
  SetLength(RefMap, Length(ATree.Nodes));
  SetLength(ExprType, Length(ATree.Nodes));
  for var LIdx := 0 to High(RefMap) do
  begin
    RefMap[LIdx] := NIL_SYM;
    ExprType[LIdx] := NIL_SYM;
  end;
end;

function TPasSemaModel.SymCount: Integer;
begin
  Result := FSymCount;
end;

procedure TPasSemaModel.GrowSyms;
begin
  // Phase 1 cuts the arena to exact length, possibly 0.
  if FSymCount = Length(Symbols) then
    if Length(Symbols) < 32 then
      SetLength(Symbols, 64)
    else
      SetLength(Symbols, Length(Symbols) * 2);
end;

function TPasSemaModel.AddScope(AKind: TSemaScopeKind; AParent,
  AOwnerNode: Integer): Integer;
begin
  Result := Scopes.Add(AKind, AParent, AOwnerNode);
end;

procedure TPasSemaModel.JoinScope(AScope, AAdditional: Integer);
var
  LScope: PSemaScope;
  LCount: Integer;
begin
  // Grown in place, not `Additional + [AAdditional]`: that built a
  // one-element array and a concatenation per join. SetLength copies a
  // shared array first, so a holder of the old one keeps it as it was.
  LScope := Scopes[AScope];
  LCount := Length(LScope.Additional);
  SetLength(LScope.Additional, LCount + 1);
  LScope.Additional[LCount] := AAdditional;
end;

procedure TPasSemaModel.JoinScopeShadowing(AScope, AShadowing,
  AFromToken: Integer);
var
  LJoin: TSemaShadow;
begin
  LJoin.Scope := AShadowing;
  LJoin.FromToken := AFromToken;
  Scopes[AScope].Shadowing := Scopes[AScope].Shadowing + [LJoin];
end;

function TPasSemaModel.ActiveShadow(AScope: PSemaScope;
  AAtToken: Integer): Integer;
var
  LIdx: Integer;
begin
  // Joined in declaration order, so the scan from the end stops at the
  // nearest helper declared at or before the token - nearly always the first
  // probe, and the array is empty for all but a handful of scopes.
  for LIdx := High(AScope.Shadowing) downto 0 do
    if (AAtToken < 0) or (AScope.Shadowing[LIdx].FromToken <= AAtToken) then
      Exit(AScope.Shadowing[LIdx].Scope);
  Result := NIL_SCOPE;
end;

{ Any name -> its lookup key: lower-cased, leading '&' stripped.

  `&Foo` and `Foo` name the SAME thing (see TPasTree.NodeNameLower for the
  dcc-verified detail). Callers pass a symbol's DISPLAY name here, ampersand and
  all, because that is what the source said - the key must not keep it. Applied
  at both ends on purpose: AddSymbol/DeclareSym for what gets declared, and
  FindLocal for what gets looked up, so no future call site can reintroduce the
  mismatch by building a key its own way. }
function PasNameKey(const AName: string): string;
var
  LFrom, LLen, LIdx: Integer;
  LOut: PChar;
begin
  // Fast path: a name that is already a key (no '&', nothing PasFoldChar
  // changes) is returned as-is - a refcount bump instead of an allocation.
  // Callers often pass names that are already lowered.
  LLen := Length(AName);
  LFrom := 1;
  if (LLen > 0) and (AName[1] = '&') then
  begin
    Inc(LFrom);
    Dec(LLen);
  end
  else
  begin
    LIdx := 1;
    while (LIdx <= LLen) and not PasNeedsFold(AName[LIdx]) do
      Inc(LIdx);
    if LIdx > LLen then
      Exit(AName);
  end;
  // Single pass, one allocation; PasFoldChar is dcc's fold (spec B.3).
  SetLength(Result, LLen);
  LOut := PChar(Pointer(Result));
  for LIdx := 0 to LLen - 1 do
    LOut[LIdx] := PasFoldChar(AName[LFrom + LIdx]);
end;

function TPasSemaModel.NewSymbol(AScope: Integer; AKind: TSemaSymbolKind;
  ADeclNode: Integer): Integer;
var
  LS: ^TSemaSymbol;   // the new slot, addressed once: nothing below grows the arena
begin
  GrowSyms;
  Result := FSymCount;
  Inc(FSymCount);
  LS := @Symbols[Result];
  LS.Kind := AKind;
  LS.DeclNode := ADeclNode;
  LS.Scope := AScope;
  LS.TypeSym := NIL_SYM;
  LS.TypeNode := NIL_NODE;
  // sfClassMember: declared in a struct's member scope - the one place every
  // symbol is made, so no collector can miss it.
  if (AScope >= 0) and (AScope < Scopes.Count) and
     (Scopes[AScope].Kind = sckStruct) then
    LS.Flags := [sfClassMember]
  else
    LS.Flags := [];
  LS.Visibility := svDefault;
  LS.NextOverload := NIL_SYM;
  LS.MemberScope := NIL_SCOPE;
  LS.TypeCat := tcUnknown;
  LS.NumRank := 0;
end;

function TPasSemaModel.AddSymbol(AScope: Integer; AKind: TSemaSymbolKind;
  const AName: string; ADeclNode: Integer;
  const ANameKey: string): Integer;
begin
  Result := NewSymbol(AScope, AKind, ADeclNode);
  if not FNamePoolOn then
  begin
    Symbols[Result].Name := AName;
    if ANameKey <> '' then
      Symbols[Result].NameLower := ANameKey
    else
      Symbols[Result].NameLower := PasNameKey(AName);
  end
  else
  begin
    if ANameKey <> '' then
      Symbols[Result].NameLower := FNamePool.Intern(ANameKey)
    else
      Symbols[Result].NameLower := FNamePool.Intern(PasNameKey(AName));
    // A lower-case spelling IS its key: one string for both.
    if AName = Symbols[Result].NameLower then
      Symbols[Result].Name := Symbols[Result].NameLower
    else
      Symbols[Result].Name := FNamePool.Intern(AName);
  end;
end;


function TPasSemaModel.AddSymbol(AScope: Integer; AKind: TSemaSymbolKind;
  ANameNode, ADeclNode: Integer; const AKey: TSemaKey): Integer;
var
  LText: PChar;
  LLen, LIdx: Integer;
  LIsKey: Boolean;
begin
  // The display spelling is the whole token ('&' kept, as NodeText gives it);
  // AKey is the same slice past any '&'. A spelling with no '&' and no
  // upper-case letter IS its key - one string for both, as in the string
  // overload.
  Tree.NodeSlice(ANameNode, LText, LLen);
  LIsKey := LLen = AKey.Len;
  if LIsKey then
    for LIdx := 0 to LLen - 1 do
      if PasNeedsFold(LText[LIdx]) then
      begin
        LIsKey := False;
        Break;
      end;
  if not FNamePoolOn then
  begin
    var LKeyText := SemaKeyText(AKey);
    var LName: string;
    if LIsKey then
      LName := LKeyText
    else
      SetString(LName, LText, LLen);
    Exit(AddSymbol(AScope, AKind, LName, ADeclNode, LKeyText));
  end;
  Result := NewSymbol(AScope, AKind, ADeclNode);
  // By the key's own hash: a token key is folded and hashed folded, the
  // InternSlice(.., True) it stands for.
  Symbols[Result].NameLower := FNamePool.InternKey(AKey);
  if LIsKey then
    Symbols[Result].Name := Symbols[Result].NameLower
  else
    Symbols[Result].Name := FNamePool.InternSlice(LText, LLen, False);
end;


procedure TPasSemaModel.BeginNamePool;
begin
  FNamePoolOn := True;
end;

procedure TPasSemaModel.EndNamePool;
begin
  FNamePoolOn := False;
  FNamePool.Clear;
end;

procedure TPasSemaModel.BindName(AScope, ASym: Integer);
begin
  Scopes[AScope].EnsureOwnedContainers;
  Scopes[AScope].Names.AddOrSet(PasNameHash(Symbols[ASym].NameLower), ASym,
    Symbols);
end;

procedure TPasSemaModel.BindNameH(AScope, ASym: Integer; AHash: Cardinal);
begin
  Scopes[AScope].EnsureOwnedContainers;
  Scopes[AScope].Names.AddOrSet(AHash, ASym, Symbols);
end;

procedure TPasSemaModel.ReserveNames(AScope, ACount: Integer);
begin
  if not Scopes[AScope].SharedContainers then
    Scopes[AScope].Names.Reserve(ACount);
end;

procedure TPasSemaModel.AddToOrder(AScope, ASym: Integer);
begin
  Scopes[AScope].EnsureOwnedContainers;
  Scopes[AScope].Names.AddOrder(ASym);
end;

function TPasSemaModel.AdoptSeededSymbols(const ASyms: TArray<TSemaSymbol>;
  AScope: Integer): Boolean;
var
  LIdx: Integer;
begin
  if FSymCount <> 0 then
    Exit(False);
  // The seeds plus room for the unit's own declarations, one per 8 nodes
  // and then some: the arena was 64 at Create and grew by doubling right
  // after - reallocations that moved 48-byte records, 0.75% of a client
  // build's CPU (perf audit 2026-10, C2). Phase 1 trims it exact.
  if Length(Symbols) < Length(ASyms) then
    SetLength(Symbols, Length(ASyms) + Length(Tree.Nodes) div 8 + 64);
  for LIdx := 0 to High(ASyms) do
  begin
    Symbols[LIdx] := ASyms[LIdx];
    Symbols[LIdx].Scope := AScope;   // scope INDEX is per-model - re-stamp
  end;
  FSymCount := Length(ASyms);
  Result := True;
end;

function TPasSemaModel.FindLocal(AScope: Integer;
  const AKey: TSemaKey): Integer;
var
  LScope: PSemaScope;
begin
  // ANameLower must ALREADY be a key (PasNameKey / TPasTree.NodeNameLower).
  // Normalizing defensively here instead cost 3.3x total analysis time: this is
  // the hottest function in the analyzer, and PasNameKey allocates a string per
  // call. Cheap-looking belt-and-braces on a hot path is not cheap - the
  // boundary that BUILDS the key is the only place that can normalize for free,
  // because it is already producing a string there.
  // The empty test comes BEFORE the hash: ~14% of lookups land on a scope
  // that never declared anything, and hashing first made the replacement of
  // the per-scope TDictionary measurably slower than the dictionary's own nil
  // test had been.
  LScope := Scopes[AScope];
  if LScope.Names.Count = 0 then
    Result := NIL_SYM
  else
    Result := LScope.Names.Find(AKey, Symbols);
end;

function TPasSemaModel.FindLocalIn(AScope: PSemaScope;
  const AKey: TSemaKey): Integer;
begin
  // FindLocal's body - the empty test before the hash, see there.
  if AScope.Names.Count = 0 then
    Result := NIL_SYM
  else
    Result := AScope.Names.Find(AKey, Symbols);
end;

function TPasSemaModel.FindLocal(AScope: Integer;
  const ANameLower: string): Integer;
begin
  Result := FindLocal(AScope, SemaKey(ANameLower));
end;

function TPasSemaModel.FindLocalH(AScope: Integer; const ANameLower: string;
  AHash: Cardinal): Integer;
var
  LKey: TSemaKey;
begin
  LKey.Text := Pointer(ANameLower);
  LKey.Len := Length(ANameLower);
  LKey.Hash := AHash;
  LKey.Raw := False;
  Result := FindLocal(AScope, LKey);
end;

function TPasSemaModel.FindLocalDeep(AScope: Integer;
  const ANameLower: string; ADepth: Integer): Integer;
begin
  Result := FindLocalDeep(AScope, SemaKey(ANameLower), ADepth);
end;

function TPasSemaModel.FindLocalDeepH(AScope: Integer;
  const ANameLower: string; AHash: Cardinal; ADepth: Integer): Integer;
var
  LKey: TSemaKey;
begin
  LKey.Text := Pointer(ANameLower);
  LKey.Len := Length(ANameLower);
  LKey.Hash := AHash;
  LKey.Raw := False;
  Result := FindLocalDeep(AScope, LKey, ADepth);
end;

function TPasSemaModel.FindLocalDeep(AScope: Integer;
  const AKey: TSemaKey; ADepth, AAtToken: Integer): Integer;
var
  LScope: PSemaScope;
  LIdx: Integer;
begin
  // A DEPTH CAP, not a visited set: this is the hottest lookup in the
  // analyzer and real join chains are a handful of links deep, so the cost
  // has to be one integer compare. The resolver refuses to join a scope into
  // ITSELF, but nothing stops a MUTUAL pair - `TH1 = record helper for TH2;
  // TH2 = record helper for TH1;` is illegal for dcc yet representable
  // mid-edit - and an unguarded recursion there is a stack overflow, i.e. a
  // crashed editor process, on a file the analyzer is supposed to tolerate.
  if ADepth > 16 then
    Exit(NIL_SYM);
  // SHADOWING joins first, before the scope's own names: 15.3.3 - a helper
  // member hides the extended type's own member of the same name.
  // dcc-verified, and a component suite leans on it hard: its rich-edit
  // `TdxTagBaseInnerHelper = class helper for TdxTagBase` redeclares
  // `Importer` at the DERIVED importer type, and every `Importer.TagsStack`
  // in that unit needs the helper's, not the class's own. Empty for all but a
  // handful of scopes, so the common lookup pays one length test.
  //
  // Read through the scope's pointer, never into a TArray local: a managed
  // local cost a locked refcount pair per join and a finalization per
  // call, 15-24% of Phase 1 (audit C1-06). Safe because no lookup adds a
  // scope - every AddScope/JoinScope runs in the model's own Phase 1 or the
  // seed (the PSemaScope rule at TSemaScope).
  LScope := Scopes[AScope];
  // One helper answers (15.3.3): a hidden one answers no name at all, not
  // even one the active helper lacks.
  if LScope.Shadowing <> nil then
  begin
    LIdx := ActiveShadow(LScope, AAtToken);
    if LIdx <> NIL_SCOPE then
    begin
      Result := FindLocalDeep(LIdx, AKey, ADepth + 1, AAtToken);
      if Result <> NIL_SYM then
        Exit;
    end;
  end;
  Result := FindLocalIn(LScope, AKey);
  if Result <> NIL_SYM then
    Exit;
  // Joined scopes, most-recently-added first (uses/with priority) - each
  // recursed into the SAME way, not just FindLocal'd, so a joined scope's
  // own joins are reachable too.
  for LIdx := High(LScope.Additional) downto 0 do
  begin
    Result := FindLocalDeep(LScope.Additional[LIdx], AKey, ADepth + 1,
      AAtToken);
    if Result <> NIL_SYM then
      Exit;
  end;
  Result := NIL_SYM;
end;

function TPasSemaModel.FindLocalNoHelpers(AScope: Integer;
  const AKey: TSemaKey): Integer;
var
  LScope: PSemaScope;
begin
  LScope := Scopes[AScope];
  Result := FindLocalIn(LScope, AKey);
  if Result <> NIL_SYM then
    Exit;
  for var LIdx := High(LScope.Additional) downto 0 do
  begin
    Result := FindLocalDeep(LScope.Additional[LIdx], AKey, 1);
    if Result <> NIL_SYM then
      Exit;
  end;
  Result := NIL_SYM;
end;

procedure TPasSemaModel.EnumScopeNoHelpers(AScope: Integer;
  const AOnSym: TPasSymEnumProc);
var
  LJoins: TArray<Integer>;
begin
  for var LIdx := 0 to Scopes[AScope].Symbols.Count - 1 do
    AOnSym(Scopes[AScope].Symbols[LIdx], AScope);
  LJoins := Scopes[AScope].Additional;
  for var LIdx := High(LJoins) downto 0 do
    EnumScopeDeep(LJoins[LIdx], AOnSym, 1);
end;

procedure TPasSemaModel.EnumScopeDeep(AScope: Integer;
  const AOnSym: TPasSymEnumProc; ADepth, AAtToken: Integer);
var
  LJoins: TArray<Integer>;
  LIdx: Integer;
begin
  // Same depth cap as the lookups (FindLocalDeep), for the same reason and
  // then one of its own: an enumerator visits EVERYTHING, so on a malformed
  // graph the cap costs duplicates rather than a hang.
  if ADepth > 16 then
    Exit;
  // The active helper only, as FindLocalDeep reads them (15.3.3).
  LIdx := ActiveShadow(Scopes[AScope], AAtToken);
  if LIdx <> NIL_SCOPE then
    EnumScopeDeep(LIdx, AOnSym, ADepth + 1, AAtToken);
  for LIdx := 0 to Scopes[AScope].Symbols.Count - 1 do
    AOnSym(Scopes[AScope].Symbols[LIdx], AScope);
  LJoins := Scopes[AScope].Additional;
  for LIdx := High(LJoins) downto 0 do
    EnumScopeDeep(LJoins[LIdx], AOnSym, ADepth + 1, AAtToken);
end;

function TPasSemaModel.Resolve(AScope: Integer;
  const ANameLower: string): Integer;
begin
  Result := ResolveAt(AScope, ANameLower, -1);
end;

function TPasSemaModel.Resolve(AScope: Integer; const AKey: TSemaKey): Integer;
begin
  Result := ResolveAt(AScope, AKey, -1);
end;

{ The walk through a used unit's interface pays a second lookup per unit in
  the seed scope that interface joins (`uses System` is implicit), although a
  caller often knows it cannot help: the name is not a seeded one at all, or
  a seeded symbol is rejected anyway (ResolveRealDecl wants a declaration).
  Every model's seed is the same per platform, so one lookup in the caller's
  own seed decides for all of its used units (perf audit 2026-10, C12).

  Only AScope's own join is skipped: its parents and its other joins are
  walked as Resolve walks them. }
function TPasSemaModel.ResolveSkipSeed(AScope: Integer;
  const AKey: TSemaKey): Integer;
var
  LScope: PSemaScope;
  LIdx: Integer;
begin
  LScope := Scopes[AScope];
  if LScope.Shadowing <> nil then
  begin
    LIdx := ActiveShadow(LScope, -1);
    if LIdx <> NIL_SCOPE then
    begin
      Result := FindLocalDeep(LIdx, AKey, 1);
      if Result <> NIL_SYM then
        Exit;
    end;
  end;
  Result := FindLocalIn(LScope, AKey);
  if Result <> NIL_SYM then
    Exit;
  for LIdx := High(LScope.Additional) downto 0 do
    if LScope.Additional[LIdx] <> SystemScope then
    begin
      Result := FindLocalDeep(LScope.Additional[LIdx], AKey, 1);
      if Result <> NIL_SYM then
        Exit;
    end;
  if LScope.Parent <> NIL_SCOPE then
    Result := ResolveAt(LScope.Parent, AKey, -1)
  else
    Result := NIL_SYM;
end;

{ FindLocalDeep restricted to one side of the generic split - the same-name chain
  first, then the joined scopes. See ResolveByArityAt.

  AWantGeneric False skips generic TYPES; True skips everything that is not one,
  which is deliberately narrower than "skip non-generic types": a routine or a
  variable of that name is not a wrong-arity type and must still be able to win,
  or `TFoo<T>` written where a VALUE named TFoo is in scope would resolve to a
  type it has no business finding. }
function TPasSemaModel.FindByArityDeep(AScope: Integer;
  const ANameLower: string; AWantGeneric: Boolean): Integer;
begin
  Result := FindByArityDeepK(AScope, SemaKey(ANameLower), AWantGeneric);
end;

function TPasSemaModel.FindByArityDeepK(AScope: Integer;
  const AKey: TSemaKey; AWantGeneric: Boolean;
  ADepth, AAtToken: Integer): Integer;
var
  LScope: PSemaScope;
  LIdx, LSym, LDepth: Integer;

  function Wrong(ASym: Integer): Boolean;
  begin
    if Symbols[ASym].Kind <> skType then
      Result := False   // not a type at all: not this rule's business
    else
      Result := (sfGeneric in Symbols[ASym].Flags) <> AWantGeneric;
  end;

begin
  // FindLocalDeep's depth cap, for the same mutual helper pair (`TH1 =
  // record helper for TH2; TH2 = record helper for TH1;` mid-edit): the joins
  // recurse below, and without it that pair overflowed the stack (A2-08).
  if ADepth > 16 then
    Exit(NIL_SYM);
  // SHADOWING joins first, exactly as FindLocalDeep orders them: this walk
  // searched a DIFFERENT scope set from the lookup it corrects, so a
  // right-arity candidate reachable only through a helper's shadowing join
  // stayed invisible to the arity-corrected relookup.
  // Through the pointer, as FindLocalDeep (audit C1-06).
  LScope := Scopes[AScope];
  if LScope.Shadowing <> nil then
  begin
    LIdx := ActiveShadow(LScope, AAtToken);
    if LIdx <> NIL_SCOPE then
    begin
      Result := FindByArityDeepK(LIdx, AKey, AWantGeneric, ADepth + 1,
        AAtToken);
      if Result <> NIL_SYM then
        Exit;
    end;
  end;
  LSym := FindLocal(AScope, AKey);
  // Same name, same scope: types chain through NextOverload like routines do,
  // so the other arity declared beside this one is found here. The chain is
  // capped for a malformed one, the joins by ADepth above.
  LDepth := 0;
  while (LSym <> NIL_SYM) and (LDepth < 32) do
  begin
    if not Wrong(LSym) then
      Exit(LSym);
    LSym := Symbols[LSym].NextOverload;
    Inc(LDepth);
  end;
  for LIdx := High(LScope.Additional) downto 0 do
  begin
    Result := FindByArityDeepK(LScope.Additional[LIdx], AKey, AWantGeneric,
      ADepth + 1, AAtToken);
    if Result <> NIL_SYM then
      Exit;
  end;
  Result := NIL_SYM;
end;

{ ResolveAt restricted to one side of the generic split (16 sec. 16.1.2).

  ARITY is part of a type's identity, and BOTH directions of ignoring that are
  real, both set by one third-party library's base unit:

  - a BARE name must not bind to a generic. `Pointer<T> = record ... end` does
    not shadow the builtin `Pointer`, however much nearer it is - every
    `Pointer(X) := nil` in that unit was a type error until this existed.
  - a `Name<T>` must not bind to a NON-generic. `Nullable = record class var
    HasValue: string; end` sits beside `Nullable<T>` with a Boolean `HasValue`
    property, and a parameter typed `Nullable<T>` was resolving to the arity-0
    record - so `not other.HasValue` was `not <string>`.

  Called ONLY when the ordinary lookup already answered with the wrong side, and
  the reference's form is known - both tested at the call site, because this walk
  is not free and every name in the closure would otherwise pay for it. NIL_SYM
  means "no candidate of the wanted arity anywhere", and the caller then keeps
  the binding it has rather than losing the reference: that is dcc's error, not a
  reason to unbind. }
function TPasSemaModel.VisibleAt(AScope, ASym, AAtToken: Integer): Boolean;
begin
  Result := (AAtToken < 0) or
    not (Scopes[AScope].Kind in [sckBlock, sckRoutine, sckUnit,
      sckImplementation]) or
    not DeclaredAfter(ASym, AAtToken) or ForwardVisibleAt(ASym, AAtToken);
end;

{ A forward `TFoo = class;` (interface, dispinterface) and its completion
  lie in one type section (11.1.1), and DeclNode is the completion's
  (CollectTypeDecl): the name is there from the forward on, so a reference
  between the two reads the completed type. One above the forward does not
  (3.3.2 point 3, dcc64 37.0): the search goes on outward, to a used unit's
  TFoo or E2003. The forward's token is the resolver's record
  (ForwardTokens). }
function TPasSemaModel.ForwardVisibleAt(ASym, AAtToken: Integer): Boolean;
var
  LSec, LFwd: Integer;
begin
  Result := False;
  if not (sfCompletesForward in Symbols[ASym].Flags) or
     not ForwardTokens.TryGetValue(ASym, LFwd) or (AAtToken < LFwd) then
    Exit;
  LSec := Symbols[ASym].DeclNode;
  while (LSec <> NIL_NODE) and (Tree.Nodes[LSec].Kind <> nkTypeSec) do
    LSec := Tree.Nodes[LSec].Parent;
  Result := (LSec <> NIL_NODE) and (AAtToken <= Tree.Nodes[LSec].LastToken);
end;

function TPasSemaModel.ResolveByArityAt(AScope: Integer;
  const ANameLower: string; AAtToken: Integer;
  AWantGeneric: Boolean): Integer;
begin
  Result := ResolveByArityAt(AScope, SemaKey(ANameLower), AAtToken,
    AWantGeneric);
end;

function TPasSemaModel.ResolveByArityAt(AScope: Integer;
  const AKey: TSemaKey; AAtToken: Integer; AWantGeneric: Boolean): Integer;
var
  LCur: Integer;
begin
  LCur := AScope;
  while LCur <> NIL_SCOPE do
  begin
    Result := FindByArityDeepK(LCur, AKey, AWantGeneric, 0, AAtToken);
    if (Result <> NIL_SYM) and VisibleAt(LCur, Result, AAtToken) then
      Exit;
    LCur := Scopes[LCur].Parent;
  end;
  Result := NIL_SYM;
end;

{ Resolve, but honouring the one scope kind whose names are visible only from
  their declaration onward: a BLOCK, where inline `var`/`const` live (3.1.3 -
  "visible from its declaration to the end of the enclosing block").

  Everything else stays order-independent, and deliberately: a routine's classic
  `var` section, a unit section and a struct's members are all visible
  throughout regardless of where the reference sits.

  AAtToken is the referring node's own first VISIBLE-stream index, which is
  monotonic in source order across include boundaries - that is what the
  visible stream is for - so comparing it against the declaration's is the
  whole test. Pass -1 to skip the check, which is what every lookup that is not
  resolving a reference does (a declaration completing a forward, a qualified
  segment, the aggregate walk). }
function TPasSemaModel.ResolveAt(AScope: Integer; const ANameLower: string;
  AAtToken: Integer): Integer;
begin
  Result := ResolveAt(AScope, SemaKey(ANameLower), AAtToken);
end;

function TPasSemaModel.ResolveAt(AScope: Integer; const AKey: TSemaKey;
  AAtToken: Integer): Integer;
var
  LCur: Integer;
begin
  LCur := AScope;
  while LCur <> NIL_SCOPE do
  begin
    // The token picks the helper too: a bare name in a method of a type
    // reaches the helper active where it is written (15.3.4).
    Result := FindLocalDeep(LCur, AKey, 0, AAtToken);
    if Result <> NIL_SYM then
    begin
      if VisibleAt(LCur, Result, AAtToken) then
        // A hit dcc ranks after the unit's own declarations (an outer type's
        // member of a nested method, F52, and the rest) is moved by the
        // resolver - TPasSemaResolver.RanksAfterUnit.
        Exit;
      // Declared BELOW the reference: not in scope yet, so keep walking
      // outward. Without this the inline declaration captured references
      // above it - a WRONG binding rather than a missing one, so it cost no
      // diagnostic and sent go-to-declaration to the wrong line.
    end;
    LCur := Scopes[LCur].Parent;
  end;
  Result := NIL_SYM;
end;

// Is ASym's declaration positioned after AAtToken in the visible stream?
function TPasSemaModel.DeclaredAfter(ASym, AAtToken: Integer): Boolean;
var
  LDecl: Integer;
begin
  Result := False;
  // SymCount, not High(Symbols): the array carries capacity slack, and an
  // index into the zeroed tail passed this test and read a default record.
  if (ASym = NIL_SYM) or (ASym >= SymCount) then
    Exit;
  LDecl := Symbols[ASym].DeclNode;
  if (LDecl = NIL_NODE) or (LDecl > High(Tree.Nodes)) then
    Exit;
  // An inline `var` / `const` is visible past its WHOLE declaration (3.1.3):
  // in `var X: Integer := X.Length;` the X of the initializer, and of the
  // type, is the outer X (audit A2-09).
  if (Tree.Nodes[LDecl].Parent <> NIL_NODE) and
     (Tree.Nodes[Tree.Nodes[LDecl].Parent].Kind in [nkInlineVar,
      nkInlineConst]) then
    Exit(Tree.Nodes[Tree.Nodes[LDecl].Parent].LastToken >= AAtToken);
  // So is a true constant: `const A = A + 1` names an outer A or none (E2003),
  // while a typed constant's own name is visible in its value (3.3.2; dcc64
  // 37.0, 2026-12-17).
  if (Tree.Nodes[LDecl].Parent <> NIL_NODE) and
     (Tree.Nodes[Tree.Nodes[LDecl].Parent].Kind = nkConstDecl) and
     (Tree.Nodes[LDecl].NextSibling <> NIL_NODE) and
     (Tree.Nodes[Tree.Nodes[LDecl].NextSibling].NextSibling = NIL_NODE) then
    Exit(Tree.Nodes[Tree.Nodes[LDecl].Parent].LastToken >= AAtToken);
  Result := Tree.Nodes[LDecl].FirstToken > AAtToken;
end;

function TPasSemaModel.InMethodHeading(ANode, ARoutineScope: Integer): Boolean;
var
  LRoutine, LCur, LParent: Integer;
begin
  Result := False;
  if ARoutineScope = NIL_SCOPE then
    Exit;
  LRoutine := Scopes[ARoutineScope].OwnerNode;
  LCur := ANode;
  while LCur <> NIL_NODE do
  begin
    LParent := Tree.Nodes[LCur].Parent;
    if LParent = LRoutine then
      Exit(not (Tree.Nodes[LCur].Kind in
        [nkRoutineBody, nkDirective, nkAttrGroup]));
    LCur := LParent;
  end;
end;

function TPasSemaModel.MethodScopeOf(ANode: Integer): Integer;
begin
  Result := NIL_SCOPE;
  if (ANode = NIL_NODE) or (ANode > High(NodeScope)) then
    Exit;
  Result := NodeScope[ANode];
  while (Result <> NIL_SCOPE) and (Scopes[Result].StructSym = NIL_SYM) do
    Result := Scopes[Result].Parent;
  if (Result <> NIL_SCOPE) and (Scopes[Result].Kind = sckStruct) then
    Result := NIL_SCOPE;
end;

function TPasSemaModel.IsOuterStructHit(AScope, ASym: Integer): Boolean;
var
  LOwner, LJoin: Integer;
begin
  Result := False;
  if (Scopes[AScope].StructSym = NIL_SYM) or
     (Scopes[AScope].Kind = sckStruct) or (ASym = NIL_SYM) or
     (Symbols[ASym].Scope = NIL_SCOPE) or
     (Scopes[Symbols[ASym].Scope].Kind <> sckStruct) then
    Exit;
  LOwner := Scopes[Symbols[ASym].Scope].StructSym;
  if (LOwner = NIL_SYM) or (LOwner = Scopes[AScope].StructSym) then
    Exit;
  for LJoin in Scopes[AScope].Additional do
    if (Scopes[LJoin].Kind = sckStruct) and
       (Scopes[LJoin].StructSym = LOwner) then
      Exit(True);
end;

function TPasSemaModel.UnitDeclBefore(AScope: Integer; const AKey: TSemaKey;
  AAtToken: Integer): Integer;
var
  LCur: Integer;
begin
  LCur := AScope;
  while LCur <> NIL_SCOPE do
  begin
    if Scopes[LCur].Kind in [sckUnit, sckImplementation] then
    begin
      Result := FindLocalDeep(LCur, AKey, 0);
      if (Result <> NIL_SYM) and
         not (sfBuiltin in Symbols[Result].Flags) and
         (Symbols[Result].Kind <> skUnitRef) and
         (Symbols[Result].Scope <> NIL_SCOPE) and
         (Scopes[Symbols[Result].Scope].Kind <> sckSystem) and
         (not DeclaredAfter(Result, AAtToken) or
          ForwardVisibleAt(Result, AAtToken)) then
        Exit;
    end;
    LCur := Scopes[LCur].Parent;
  end;
  Result := NIL_SYM;
end;

procedure TPasSemaModel.ReleaseTransientMaps;
var
  LScope, LOwner: Integer;
begin
  ExprType := nil;
  WithUnopened := nil;
  WithUnopenedSorted := nil;
  PastStructRecheck := nil;
  ExprTypeX.Clear;
  // NodeScope joins the released set - but its one post-analysis consumer
  // (the anonymous-struct branch, see AnonStructSyms) gets a snapshot first,
  // and so does StructSymOfNode's `Self` context (RoutineStructSyms).
  // Built from the SCOPES (a few hundred) rather than a scan of every node.
  if NodeScope <> nil then
  begin
    for LScope := 0 to Scopes.Count - 1 do
      if Scopes[LScope].StructSym <> NIL_SYM then
      begin
        LOwner := Scopes[LScope].OwnerNode;
        if (LOwner = NIL_NODE) or (LOwner > High(Tree.Nodes)) then
          Continue;
        if Tree.Nodes[LOwner].Kind in [nkRecordType, nkClassType,
             nkInterfaceType, nkObjectType] then
          AnonStructSyms.AddOrSetValue(LOwner, Scopes[LScope].StructSym)
        else
          RoutineStructSyms.AddOrSetValue(LOwner, Scopes[LScope].StructSym);
      end;
    NodeScope := nil;
  end;
end;

function TPasSemaModel.IntraType(ANode: Integer): Integer;
begin
  if (ANode >= 0) and (ANode <= High(ExprType)) then
    Result := ExprType[ANode]
  else
    Result := NIL_SYM;
end;

function TPasSemaModel.EnclosingStructSym(ANode: Integer): Integer;
var
  LScope: Integer;
begin
  Result := NIL_SYM;
  if (ANode < 0) or (NodeScope = nil) then
    Exit;
  // To the nearest scope-owning ancestor node...
  LScope := NIL_SCOPE;
  // The Parent read needs the SAME backstop the NodeScope read has (see
  // StructSymAtNode): a node id from another generation can be past this
  // tree's end, and the guarded lookup above would then be followed by an
  // unguarded array read.
  while (ANode <> NIL_NODE) and (ANode <= High(Tree.Nodes)) do
  begin
    if ANode <= High(NodeScope) then
    begin
      LScope := NodeScope[ANode];
      if LScope <> NIL_SCOPE then
        Break;
    end;
    ANode := Tree.Nodes[ANode].Parent;
  end;
  // ...then out through the enclosing scopes.
  Result := EnclosingStructSymOfScope(LScope);
end;

function TPasSemaModel.EnclosingStructSymOfScope(AScope: Integer): Integer;
begin
  Result := NIL_SYM;
  while AScope <> NIL_SCOPE do
  begin
    if Scopes[AScope].StructSym <> NIL_SYM then
      Exit(Scopes[AScope].StructSym);
    AScope := Scopes[AScope].Parent;
  end;
end;

// A routine scope a name can be declared in for a reader: one an nkRoutine
// opened. Anonymous methods, procedural types and property signatures open
// sckRoutine scopes too, and have no name to own anything by.
function IsNamedRoutineScope(AModel: TPasSemaModel; AScope: Integer): Boolean;
var
  LNode: Integer;
begin
  Result := False;
  if (AScope < 0) or (AScope >= AModel.Scopes.Count) or
     (AModel.Scopes[AScope].Kind <> sckRoutine) then
    Exit;
  LNode := AModel.Scopes[AScope].OwnerNode;
  Result := (LNode >= 0) and (LNode <= High(AModel.Tree.Nodes)) and
    (AModel.Tree.Nodes[LNode].Kind = nkRoutine);
end;

function TPasSemaModel.NamedDeclRoot(ASym: Integer;
  AEnumValues: Boolean): Integer;
var
  LScope: Integer;
  LMember: Boolean;
begin
  Result := NIL_SCOPE;
  if (ASym < 0) or (ASym >= SymCount) then
    Exit;
  if not ((Symbols[ASym].Kind in [skType, skVar, skConst, skField, skRoutine,
            skProperty]) or
          (AEnumValues and (Symbols[ASym].Kind = skEnumValue))) or
     (Symbols[ASym].DeclNode = NIL_NODE) or
     (sfBuiltin in Symbols[ASym].Flags) or
     // An anonymous type's synthetic symbol (an inline record, procedural,
     // array or pointer type) has no name to list.
     (Symbols[ASym].Name = '') then
    Exit;
  // LMember: a type's scope lies between the symbol and the routine scope,
  // so the symbol is a member of a type declared in the body, not a local.
  LMember := False;
  LScope := Symbols[ASym].Scope;
  while (LScope >= 0) and (LScope < Scopes.Count) do
  begin
    case Scopes[LScope].Kind of
      sckUnit, sckImplementation:
        Exit(LScope);
      sckStruct, sckEnum:
        LMember := True;
      sckGenericParams:
        ;
      sckRoutine:
        begin
          if not IsNamedRoutineScope(Self, LScope) then
            Exit;
          // Of a body's own declarations only a nested routine and a local
          // type are names a reader goes to; its variables and constants
          // are the body's.
          if not LMember and not (Symbols[ASym].Kind in [skRoutine, skType]) then
            Exit;
          // Further out, every routine scope is an enclosing routine.
          LMember := True;
        end;
    else
      Exit;   // a block's, a with's, System's
    end;
    LScope := Scopes[LScope].Parent;
  end;
end;

function TPasSemaModel.RoutineScopeName(AScope: Integer): string;
var
  LLo, LHi, LMid, LChild: Integer;
begin
  Result := '';
  if not IsNamedRoutineScope(Self, AScope) then
    Exit;
  if Demoted then
  begin
    LLo := 0;
    LHi := High(DemotedRoutineScopes);
    while LLo <= LHi do
    begin
      LMid := (LLo + LHi) div 2;
      if DemotedRoutineScopes[LMid] = AScope then
        Exit(DemotedRoutineNames[LMid]);
      if DemotedRoutineScopes[LMid] < AScope then
        LLo := LMid + 1
      else
        LHi := LMid - 1;
    end;
    Exit;
  end;
  // The header's name segments (nfName), as CollectRoutine walks them: an
  // identifier each, a segment's generic parameters after it.
  LChild := Tree.Nodes[Scopes[AScope].OwnerNode].FirstChild;
  while (LChild <> NIL_NODE) and (Tree.Nodes[LChild].Kind = nkAttrGroup) do
    LChild := Tree.Nodes[LChild].NextSibling;
  while LChild <> NIL_NODE do
  begin
    if Tree.Nodes[LChild].Kind <> nkGenericParams then
    begin
      if not (nfName in Tree.Nodes[LChild].Flags) or
         (Tree.Nodes[LChild].Kind <> nkIdent) then
        Break;
      if Result = '' then
        Result := Tree.NodeText(LChild)
      else
        Result := Result + '.' + Tree.NodeText(LChild);
    end;
    LChild := Tree.Nodes[LChild].NextSibling;
  end;
end;

function TPasSemaModel.ScopeOwner(AScope: Integer): string;
var
  LSt: Integer;
  LPart: string;
begin
  Result := '';
  while (AScope >= 0) and (AScope < Scopes.Count) do
  begin
    case Scopes[AScope].Kind of
      sckStruct:
        begin
          // Each struct scope carries its own type symbol, whose Scope is
          // the next level up.
          LSt := Scopes[AScope].StructSym;
          if LSt = NIL_SYM then
            Break;
          LPart := Symbols[LSt].Name;
          AScope := Symbols[LSt].Scope;
        end;
      sckGenericParams:
        begin
          AScope := Scopes[AScope].Parent;
          Continue;
        end;
      sckRoutine:
        begin
          // A method's header spells its class: nothing further out to add
          // for it, and an enclosing routine's scope is the parent.
          LPart := RoutineScopeName(AScope);
          if LPart = '' then
            Break;
          AScope := Scopes[AScope].Parent;
        end;
    else
      Break;
    end;
    if Result = '' then
      Result := LPart
    else
      Result := LPart + '.' + Result;
  end;
end;

function TPasSemaModel.IsClassCtorDtor(ASym: Integer): Boolean;
var
  LName, LRoutine: Integer;
begin
  Result := False;
  if (ASym < 0) or (ASym >= SymCount) or
     (Symbols[ASym].Kind <> skRoutine) then
    Exit;
  LName := Symbols[ASym].DeclNode;
  if (LName = NIL_NODE) or (LName > High(Tree.Nodes)) then
    Exit;
  LRoutine := Tree.Nodes[LName].Parent;
  if (LRoutine = NIL_NODE) or (Tree.Nodes[LRoutine].Kind <> nkRoutine) or
     (Tree.Nodes[LRoutine].Aux <> 1) then
    Exit;   // not a `class` routine at all - the cheap half of the test first
  Result := RoutineHead(ASym) in [rhConstructor, rhDestructor];
end;

function TPasSemaModel.StructSymAtNode(ANode: Integer): Integer;
var
  LScope: Integer;
begin
  Result := NIL_SYM;
  if (ANode < 0) or (ANode > High(Tree.Nodes)) then
    Exit;
  if NodeScope <> nil then
  begin
    if ANode > High(NodeScope) then
      Exit;
    LScope := NodeScope[ANode];
    if LScope <> NIL_SCOPE then
      Result := Scopes[LScope].StructSym;
  end
  // TryGetValue writes Default = 0 on a miss, and 0 is a real symbol index.
  else if not AnonStructSyms.TryGetValue(ANode, Result) then
    Result := NIL_SYM;
end;

// Stamped in Phase 1 (sfOverloadDirective), so a text-demoted model answers
// too.
function TPasSemaModel.RoutineSaysOverload(ASym: Integer): Boolean;
begin
  Result := (ASym >= 0) and (ASym < SymCount) and
    (Symbols[ASym].Kind = skRoutine) and
    (sfOverloadDirective in Symbols[ASym].Flags);
end;

function TPasSemaModel.AmbigReadingOf(ANode: Integer): TAmbigReading;
var
  LReading: Byte;
begin
  Result := arUnknown;
  if AmbigReadings.TryGetValue(ANode, LReading) then
    Result := TAmbigReading(LReading);
end;

function TPasSemaModel.AmbigReadingForSym(ASym: Integer): TAmbigReading;
var
  LSym, LDecl, LParams: Integer;
begin
  Result := arUnknown;
  if (ASym < 0) or (ASym >= SymCount) then
    Exit;
  case Symbols[ASym].Kind of
    skType, skBuiltinType:
      Result := arGeneric;
    skVar, skConst, skField, skParam, skProperty, skEnumValue:
      Result := arCompare;
    skRoutine:
      begin
        // The whole set: `Ovl(X: Integer)` declared before `Ovl<T, U>(X)`
        // still reads `H.Ovl<A, B>(D)` as the generic call (dcc64 37.0,
        // local/probe-park/e204 G3). The generic parameters hang off the
        // declaration's nkRoutine, as GenericParamsNodeOf reads them.
        Result := arCompare;
        LSym := ASym;
        while (LSym <> NIL_SYM) and (Symbols[LSym].Kind = skRoutine) do
        begin
          LDecl := Symbols[LSym].DeclNode;
          if LDecl <> NIL_NODE then
            LDecl := Tree.Nodes[LDecl].Parent;
          if (LDecl <> NIL_NODE) and (Tree.Nodes[LDecl].Kind = nkRoutine) then
          begin
            LParams := Tree.Nodes[LDecl].FirstChild;
            while (LParams <> NIL_NODE) and
                  (Tree.Nodes[LParams].Kind <> nkGenericParams) do
              LParams := Tree.Nodes[LParams].NextSibling;
            if LParams <> NIL_NODE then
              Exit(arGeneric);
          end;
          LSym := Symbols[LSym].NextOverload;
        end;
      end;
  end;
end;

function TPasSemaModel.AmbigArgCount(ANode: Integer): Integer;
begin
  case AmbigReadingOf(ANode) of
    arGeneric:
      Result := 1;
    arCompare:
      // Head, the n items, the tail: n arguments.
      Result := PasChildCount(Tree, ANode) - 2;
  else
    Result := -1;
  end;
end;

function TPasSemaModel.AmbigArg(ANode, AIndex: Integer; out ALeft,
  ARight: Integer): Boolean;
var
  LCount: Integer;
begin
  ALeft := ANode;
  ARight := NIL_NODE;
  Result := False;
  if AmbigReadingOf(ANode) <> arCompare then
    Exit;
  LCount := PasChildCount(Tree, ANode) - 2;
  // Children: head = 0, items 1..n, tail n + 1. Argument k (0-based) is
  // `head < item1` for k = 0, `item_n > tail` for k = n - 1, item_k + 1
  // between.
  ALeft := PasNthChild(Tree, ANode, AIndex);
  if AIndex = 0 then
  begin
    ARight := Tree.Nodes[ALeft].NextSibling;
    Result := True;
  end
  else if AIndex = LCount - 1 then
  begin
    ALeft := Tree.Nodes[ALeft].NextSibling;
    ARight := Tree.Nodes[ALeft].NextSibling;
    Result := True;
  end
  else
    ALeft := Tree.Nodes[ALeft].NextSibling;
end;

function TPasSemaModel.AmbigHeadName(ANode: Integer): Integer;
begin
  Result := Tree.Nodes[ANode].FirstChild;
  if (Result <> NIL_NODE) and (Tree.Nodes[Result].Kind = nkMember) then
    Result := Tree.LastChild(Result);
end;

function TPasSemaModel.DeclaresOperator(AScope: Integer;
  const ANameLower: string): Boolean;
var
  LList: TSemaSymList;
  LSym: Integer;
begin
  Result := False;
  if (AScope = NIL_SCOPE) or (AScope >= Scopes.Count) then
    Exit;
  LList := Scopes[AScope].Symbols;
  for var LIdx := 0 to LList.Count - 1 do
  begin
    LSym := LList[LIdx];
    if (Symbols[LSym].Kind = skRoutine) and
       (Symbols[LSym].NameLower = ANameLower) and
       (RoutineHead(LSym) = rhOperator) then
      Exit(True);
  end;
end;

function TPasSemaModel.IsClassRoutine(ASym: Integer): Boolean;
var
  LRoutine: Integer;
begin
  Result := False;
  if Demoted or (ASym < 0) or (ASym >= SymCount) or
     (Symbols[ASym].DeclNode = NIL_NODE) then
    Exit;
  LRoutine := Tree.Nodes[Symbols[ASym].DeclNode].Parent;
  Result := (LRoutine <> NIL_NODE) and
    (Tree.Nodes[LRoutine].Kind = nkRoutine) and (Tree.Nodes[LRoutine].Aux = 1);
end;

function TPasSemaModel.ParamlessOverload(AHead: Integer): Integer;
var
  LHeads: array[0..1] of Integer;
  LPass, LH, LCand, LP: Integer;
  LParams, LRequired: Integer;
  LFits: Boolean;
begin
  Result := NIL_SYM;
  if (AHead < 0) or (AHead >= SymCount) or
     (Symbols[AHead].Kind <> skRoutine) then
    Exit;
  LHeads[0] := AHead;
  LHeads[1] := NIL_SYM;
  if (Symbols[AHead].Scope <> NIL_SCOPE) and
     (Scopes[Symbols[AHead].Scope].Kind = sckImplementation) and
     (InterfaceScope <> NIL_SCOPE) then
  begin
    LHeads[1] := FindLocal(InterfaceScope, Symbols[AHead].NameLower);
    if (LHeads[1] <> NIL_SYM) and
       ((LHeads[1] = AHead) or (Symbols[LHeads[1]].Kind <> skRoutine)) then
      LHeads[1] := NIL_SYM;
  end;
  // Pass 0: no parameters; pass 1: every parameter defaulted.
  for LPass := 0 to 1 do
    for LH := 0 to 1 do
    begin
      LCand := LHeads[LH];
      while LCand <> NIL_SYM do
      begin
        if Symbols[LCand].Kind <> skRoutine then
          Break;
        LParams := 0;
        LRequired := 0;
        if Symbols[LCand].MemberScope <> NIL_SCOPE then
          for LP in Scopes[Symbols[LCand].MemberScope].Symbols do
            if Symbols[LP].Kind = skParam then
            begin
              Inc(LParams);
              if not (sfHasDefault in Symbols[LP].Flags) then
                Inc(LRequired);
            end;
        if LPass = 0 then
          LFits := LParams = 0
        else
          LFits := LRequired = 0;
        if LFits and not (sfVarArgs in Symbols[LCand].Flags) and
           not ((RoutineHead(LCand) in [rhConstructor, rhDestructor]) and
                IsClassRoutine(LCand)) then
          Exit(LCand);
        LCand := Symbols[LCand].NextOverload;
      end;
    end;
end;

function TPasSemaModel.IsClassVar(ASym: Integer): Boolean;
var
  LNode: Integer;
begin
  if not (Symbols[ASym].Kind in [skVar, skField]) then
    Exit(False);
  LNode := Symbols[ASym].DeclNode;
  while (LNode <> NIL_NODE) and (Tree.Nodes[LNode].Kind <> nkVarSec) and
        not (Tree.Nodes[LNode].Kind in [nkClassType, nkRecordType,
          nkInterfaceType, nkObjectType, nkHelperType]) do
    LNode := Tree.Nodes[LNode].Parent;
  Result := (LNode <> NIL_NODE) and (Tree.Nodes[LNode].Kind = nkVarSec) and
    (Tree.Nodes[LNode].Aux = 1);
end;

function TPasSemaModel.ClassSideMember(ASym: Integer): Boolean;
var
  LNode: Integer;
begin
  case Symbols[ASym].Kind of
    skType, skConst, skEnumValue:
      Result := True;
    skVar, skField:
      Result := IsClassVar(ASym);
    skRoutine:
      begin
        // RoutineHead, not a raw token read: a foreign model may be
        // text-demoted - the head word is what DemoteText snapshots.
        LNode := Symbols[ASym].DeclNode;
        while (LNode <> NIL_NODE) and (Tree.Nodes[LNode].Kind <> nkRoutine) do
          LNode := Tree.Nodes[LNode].Parent;
        Result := (LNode <> NIL_NODE) and
          ((Tree.Nodes[LNode].Aux = 1) and
             (RoutineHead(ASym) <> rhDestructor) or
           (RoutineHead(ASym) = rhConstructor));
      end;
    skProperty:
      begin
        LNode := Symbols[ASym].DeclNode;
        if LNode <> NIL_NODE then
          LNode := Tree.Nodes[LNode].Parent;
        Result := (LNode <> NIL_NODE) and
          (Tree.Nodes[LNode].Kind = nkPropertyDecl) and
          (Tree.Nodes[LNode].Aux = 1);
      end;
  else
    Result := False;
  end;
end;

function TPasSemaModel.RoutineHead(ASym: Integer): TPasRoutineHead;
var
  LNode, LVis: Integer;
begin
  Result := rhNone;
  if (ASym < 0) or (ASym >= SymCount) or (Symbols[ASym].Kind <> skRoutine) then
    Exit;
  if Demoted then
  begin
    if ASym <= High(DemotedHeads) then
      Result := TPasRoutineHead(DemotedHeads[ASym]);
    Exit;
  end;
  // The name node sits inside its nkRoutine; the head token is the routine's
  // first. `class` is NOT in the routine's token span (the struct-body parser
  // eats it and sets Aux = 1), so the head really is one of the five words.
  LNode := Symbols[ASym].DeclNode;
  while (LNode <> NIL_NODE) and (Tree.Nodes[LNode].Kind <> nkRoutine) do
    LNode := Tree.Nodes[LNode].Parent;
  if LNode = NIL_NODE then
    Exit;
  LVis := Tree.Nodes[LNode].FirstToken;
  if (LVis < 0) or (LVis > High(Tree.Source.Visible)) then
    Exit;
  case Tree.Source.VisibleKind(LVis) of
    tkProcedure: Result := rhProcedure;
    tkFunction: Result := rhFunction;
    tkConstructor: Result := rhConstructor;
    tkDestructor: Result := rhDestructor;
  else
    // `operator` is the one head that lexes as an identifier.
    if Tree.Source.VisibleTextEquals(LVis, 'operator') then
      Result := rhOperator;
  end;
end;

{ FNV-1a over the UTF-16 code units of a preprocessed file's source. Cheap
  (one pass, no allocation) and enough to reject the same-length edits the
  size fingerprint alone lets through - see DemotedFileHashes.

  It is PasNameHash - FNV-1a through PasFnv1a, whose header holds the
  overflow-guard story (audit D1-11). }
function SourceFingerprint(const AText: string): Cardinal;
begin
  Result := PasNameHash(AText);
end;

// Every named routine scope on the way out from a declaration NamedDeclRoot
// accepts - the scopes ScopeOwner reads a name from - with that name, while
// the text is still here.
procedure TPasSemaModel.SnapshotRoutineScopeNames;
var
  LSym, LScope, LCount: Integer;
  LMarks: TArray<Boolean>;
begin
  DemotedRoutineScopes := nil;
  DemotedRoutineNames := nil;
  LMarks := nil;
  LCount := 0;
  for LSym := 0 to SymCount - 1 do
  begin
    // The common case first: a declaration directly in a unit or
    // implementation scope has no routine on its way out.
    LScope := Symbols[LSym].Scope;
    if (LScope < 0) or (LScope >= Scopes.Count) or
       (Scopes[LScope].Kind in [sckUnit, sckImplementation, sckSystem]) then
      Continue;
    if NamedDeclRoot(LSym, True) = NIL_SCOPE then
      Continue;
    while (LScope >= 0) and (LScope < Scopes.Count) and
          not (Scopes[LScope].Kind in [sckUnit, sckImplementation]) do
    begin
      if IsNamedRoutineScope(Self, LScope) then
      begin
        if LMarks = nil then
          SetLength(LMarks, Scopes.Count);
        if not LMarks[LScope] then
        begin
          LMarks[LScope] := True;
          Inc(LCount);
        end;
      end;
      if Scopes[LScope].Kind = sckStruct then
      begin
        // As ScopeOwner climbs: through the type's own symbol.
        if Scopes[LScope].StructSym = NIL_SYM then
          Break;
        LScope := Symbols[Scopes[LScope].StructSym].Scope;
      end
      else
        LScope := Scopes[LScope].Parent;
    end;
  end;
  if LCount = 0 then
    Exit;
  SetLength(DemotedRoutineScopes, LCount);
  SetLength(DemotedRoutineNames, LCount);
  LCount := 0;
  for LScope := 0 to High(LMarks) do
    if LMarks[LScope] then
    begin
      DemotedRoutineScopes[LCount] := LScope;
      DemotedRoutineNames[LCount] := RoutineScopeName(LScope);
      Inc(LCount);
    end;
end;

procedure TPasSemaModel.DemoteText;
var
  LIdx, LSpecs, LWord: Integer;
begin
  TMonitor.Enter(Self);   // a donor reader copies these fields - see TakeDonorView
  try
    if Demoted then
      Exit;
    // Snapshot the per-row facts completion keeps reading (RoutineHead),
    // then the stream identity, THEN free - order matters, RoutineHead reads
    // text.
    SetLength(DemotedHeads, SymCount);
    for LIdx := 0 to SymCount - 1 do
      DemotedHeads[LIdx] := Byte(RoutineHead(LIdx));
    SnapshotRoutineScopeNames;
    DemotedUnitName := DeclUnitName;
    LSpecs := 0;
    SetLength(DemotedPropSpecs, 64);
    for LIdx := 0 to High(Tree.Nodes) do
      if Tree.Nodes[LIdx].Kind = nkPropSpec then
      begin
        LWord := PropSpecWord(LIdx);
        if LWord = 0 then
          Continue;
        if LSpecs = Length(DemotedPropSpecs) then
          SetLength(DemotedPropSpecs, LSpecs * 2);
        DemotedPropSpecs[LSpecs] := LIdx * 2 + (LWord - 1);
        Inc(LSpecs);
      end;
    SetLength(DemotedPropSpecs, LSpecs);
    DemotedVisCount := Length(Tree.Source.Visible);
    SetLength(DemotedFileSizes, Length(Tree.Source.Files));
    SetLength(DemotedTokenCounts, Length(Tree.Source.Files));
    SetLength(DemotedFileHashes, Length(Tree.Source.Files));
    for LIdx := 0 to High(Tree.Source.Files) do
    begin
      DemotedFileSizes[LIdx] := Length(Tree.Source.Files[LIdx].Source);
      DemotedTokenCounts[LIdx] := Length(Tree.Source.Files[LIdx].Tokens);
      DemotedFileHashes[LIdx] :=
        SourceFingerprint(Tree.Source.Files[LIdx].Source);
    end;
    Demoted := True;   // before the frees: RoutineHead must read the snapshot
    Tree.Source.Visible := nil;
    // Detached before its elements are cleared: a parse-donor hit builds its
    // model over the donor's tree, so this array may be another project's
    // live model's too (dynamic arrays are not copy-on-write), and clearing
    // it in place stripped that model's text behind its back.
    Tree.Source.Files := Copy(Tree.Source.Files);
    for LIdx := 0 to High(Tree.Source.Files) do
    begin
      Tree.Source.Files[LIdx].Source := '';
      Tree.Source.Files[LIdx].Tokens := nil;
      Tree.Source.Files[LIdx].LineStarts := nil;
    end;
  finally
    TMonitor.Exit(Self);
  end;
end;

// DemotedFileMatches / DemotedStreamMatches over explicit fingerprints, so a
// TPasSemaDonorView answers from its copy exactly as the model does. One
// file's identity is its length and its SourceFingerprint; a stream's, its
// visible count and every file's identity and token count.
function FingerprintFileMatches(AFileIdx: Integer; const AText: string;
  const ASizes: TArray<Integer>; const AHashes: TArray<Cardinal>): Boolean;
begin
  Result := (AFileIdx >= 0) and (AFileIdx <= High(ASizes)) and
    (AFileIdx <= High(AHashes)) and (Length(AText) = ASizes[AFileIdx]) and
    (SourceFingerprint(AText) = AHashes[AFileIdx]);
end;

function FingerprintStreamMatches(const APre: TPasPreprocessed;
  AVisCount: Integer; const ASizes, ACounts: TArray<Integer>;
  const AHashes: TArray<Cardinal>): Boolean;
var
  LIdx: Integer;
begin
  Result := False;
  if Length(APre.Visible) <> AVisCount then
    Exit;
  if (Length(APre.Files) <> Length(ASizes)) or
     (Length(APre.Files) <> Length(ACounts)) or
     (Length(APre.Files) <> Length(AHashes)) then
    Exit;
  for LIdx := 0 to High(APre.Files) do
    if (Length(APre.Files[LIdx].Tokens) <> ACounts[LIdx]) or
       not FingerprintFileMatches(LIdx, APre.Files[LIdx].Source, ASizes,
         AHashes) then
      Exit;
  Result := True;
end;


function TPasSemaModel.DemotedStreamMatches(
  const APre: TPasPreprocessed): Boolean;
begin
  Result := Demoted and FingerprintStreamMatches(APre, DemotedVisCount,
    DemotedFileSizes, DemotedTokenCounts, DemotedFileHashes);
end;

function TPasSemaModel.DemotedFileMatches(AFileIdx: Integer;
  const AText: string): Boolean;
begin
  Result := Demoted and FingerprintFileMatches(AFileIdx, AText,
    DemotedFileSizes, DemotedFileHashes);
end;

function TPasSemaModel.TryRehydrate(const APre: TPasPreprocessed): Boolean;
begin
  TMonitor.Enter(Self);   // a donor reader copies these fields - see TakeDonorView
  try
    if not Demoted then
      Exit(True);
    Result := DemotedStreamMatches(APre);
    if not Result then
      Exit;
    Tree.Source := APre;
    Demoted := False;
    DemotedFileSizes := nil;
    DemotedTokenCounts := nil;
    DemotedFileHashes := nil;
    DemotedHeads := nil;
    DemotedPropSpecs := nil;
    DemotedUnitName := '';
    DemotedArgNodes := nil;
    DemotedArgVals := nil;
    DemotedRangeSyms := nil;
    DemotedRangeLo := nil;
    DemotedRangeHi := nil;
    DemotedRoutineScopes := nil;
    DemotedRoutineNames := nil;
    DemotedVisCount := 0;
    Result := True;
  finally
    TMonitor.Exit(Self);
  end;
end;

function TPasSemaModel.TakeDonorView: TPasSemaDonorView;
begin
  TMonitor.Enter(Self);
  try
    Result.Demoted := Demoted;
    Result.Light := Light;
    Result.Nodes := Tree.Nodes;
    Result.Source := Tree.Source;
    Result.VisCount := DemotedVisCount;
    Result.FileSizes := DemotedFileSizes;
    Result.TokenCounts := DemotedTokenCounts;
    Result.FileHashes := DemotedFileHashes;
    Result.ParseDiags := ParseDiags;
  finally
    TMonitor.Exit(Self);
  end;
end;

{ TPasSemaDonorView }

function TPasSemaDonorView.FileMatches(AFileIdx: Integer;
  const AText: string): Boolean;
begin
  Result := Demoted and
    FingerprintFileMatches(AFileIdx, AText, FileSizes, FileHashes);
end;

function TPasSemaDonorView.StreamMatches(const APre: TPasPreprocessed): Boolean;
begin
  Result := Demoted and FingerprintStreamMatches(APre, VisCount, FileSizes,
    TokenCounts, FileHashes);
end;

function TPasSemaModel.BoundPastStruct(ANode: Integer): Boolean;
var
  LSym, LScope, LOwner, LIdx: Integer;
begin
  Result := False;
  if (ANode = NIL_NODE) or (ANode > High(RefMap)) or
     (ANode > High(NodeScope)) then
    Exit;
  LSym := RefMap[ANode];
  if (LSym = NIL_SYM) or (Symbols[LSym].Scope = NIL_SCOPE) then
    Exit;
  LOwner := NIL_SYM;
  case Scopes[Symbols[LSym].Scope].Kind of
    sckUnit, sckImplementation, sckEnum: ;
    sckStruct:
      begin
        LOwner := Scopes[Symbols[LSym].Scope].StructSym;
        if LOwner = NIL_SYM then
          Exit;
      end;
  else
    Exit;
  end;
  // The method body's routine scope: the first scope up the chain carrying
  // the qualifier's type (a type DECLARATION's own scope carries it too -
  // not a body, not this rule).
  LScope := NodeScope[ANode];
  while (LScope <> NIL_SCOPE) and (Scopes[LScope].StructSym = NIL_SYM) do
    LScope := Scopes[LScope].Parent;
  if (LScope = NIL_SCOPE) or (Scopes[LScope].Kind = sckStruct) then
    Exit;
  if LOwner = NIL_SYM then
    Exit(True);
  // A member: past the type only when it is an OUTER segment's - one of the
  // struct scopes CollectRoutine joined, other than the innermost's own.
  if LOwner = Scopes[LScope].StructSym then
    Exit;
  for LIdx := 0 to High(Scopes[LScope].Additional) do
    if (Scopes[Scopes[LScope].Additional[LIdx]].Kind = sckStruct) and
       (Scopes[Scopes[LScope].Additional[LIdx]].StructSym = LOwner) then
      Exit(True);
end;

function TPasSemaModel.InUnopenedWithBody(ANode: Integer): Boolean;

  // Binary search of WithUnopenedSorted (audit C1-17: a linear scan of the
  // list at every enclosing with, per with-body name, per with-pass round -
  // and in a form unit nearly every with is listed, as a class target's
  // ancestry always leaves the unit).
  function Listed(AWith: Integer): Boolean;
  var
    LLo, LHi, LMid: Integer;
  begin
    LLo := 0;
    LHi := High(WithUnopenedSorted);
    while LLo <= LHi do
    begin
      LMid := (LLo + LHi) shr 1;
      if WithUnopenedSorted[LMid] = AWith then
        Exit(True);
      if WithUnopenedSorted[LMid] < AWith then
        LLo := LMid + 1
      else
        LHi := LMid - 1;
    end;
    Result := False;
  end;

var
  LWith: Integer;
begin
  Result := False;
  // Bounds-checked, not just nil-checked - same cross-generation-id class the
  // other node walks guard against.
  if (Length(WithUnopened) = 0) or (ANode = NIL_NODE) or
     (ANode > High(Tree.Nodes)) then
    Exit;
  // Not sealed (a caller between ResolveWithStmts and the end of Phase 1):
  // seal now - the only writer is the resolver, on this thread.
  if Length(WithUnopenedSorted) <> Length(WithUnopened) then
    SealWithUnopened;
  LWith := Tree.EnclosingWith(ANode);
  while LWith <> NIL_NODE do
  begin
    if Listed(LWith) then
      Exit(True);
    LWith := Tree.EnclosingWith(LWith);
  end;
end;

function TPasSemaModel.OwnDeclScope: Integer;
begin
  Result := ImplementationScope;
  if Result = NIL_SCOPE then
    Result := InterfaceScope;
end;

procedure TPasSemaModel.SealWithUnopened;
var
  LIdx, LPos, LNode: Integer;
  LSorted: TArray<Integer>;
begin
  LSorted := Copy(WithUnopened);
  // Insertion sort: the list arrives almost in node order already.
  for LIdx := 1 to High(LSorted) do
  begin
    LNode := LSorted[LIdx];
    LPos := LIdx;
    while (LPos > 0) and (LSorted[LPos - 1] > LNode) do
    begin
      LSorted[LPos] := LSorted[LPos - 1];
      Dec(LPos);
    end;
    LSorted[LPos] := LNode;
  end;
  WithUnopenedSorted := LSorted;
end;

procedure TPasSemaModel.AddDiag(const ADiag: TSemaDiag);
var
  LSink: PSemaDiagSink;
begin
  LSink := GSemaDiagSink;
  if (LSink <> nil) and (LSink.Model = Self) then
  begin
    if LSink.Count = Length(LSink.Diags) then
      SetLength(LSink.Diags, LSink.Count * 2 + 8);
    LSink.Diags[LSink.Count] := ADiag;
    Inc(LSink.Count);
    Exit;
  end;
  if FDiagCount = Length(Diags) then
    SetLength(Diags, FDiagCount * 2 + 8);
  Diags[FDiagCount] := ADiag;
  Inc(FDiagCount);
  if ADiag.DeclNode >= 0 then
  begin
    var LWord := ADiag.DeclNode shr 6;
    if LWord >= Length(FDiagNodeBits) then
    begin
      var LOld := Length(FDiagNodeBits);
      SetLength(FDiagNodeBits, LWord * 2 + 16);
      FillChar(FDiagNodeBits[LOld], (Length(FDiagNodeBits) - LOld) *
        SizeOf(UInt64), 0);
    end;
    FDiagNodeBits[LWord] := FDiagNodeBits[LWord] or
      (UInt64(1) shl (ADiag.DeclNode and 63));
  end;
end;

function TPasSemaModel.DemotedRange(ASym: Integer;
  out ALo, AHi: Int64): Boolean;
var
  LLo, LHi, LAt: Integer;
begin
  ALo := 0;
  AHi := 0;
  LLo := 0;
  LHi := High(DemotedRangeSyms);
  while LLo <= LHi do
  begin
    LAt := (LLo + LHi) shr 1;
    if DemotedRangeSyms[LAt] = ASym then
    begin
      ALo := DemotedRangeLo[LAt];
      AHi := DemotedRangeHi[LAt];
      Exit(True);
    end
    else if DemotedRangeSyms[LAt] < ASym then
      LLo := LAt + 1
    else
      LHi := LAt - 1;
  end;
  Result := False;
end;

function TPasSemaModel.DemotedIntArg(ANode: Integer;
  out AValue: Int64): Boolean;
var
  LIdx: Integer;
begin
  AValue := 0;
  for LIdx := 0 to High(DemotedArgNodes) do
    if DemotedArgNodes[LIdx] = ANode then
    begin
      AValue := DemotedArgVals[LIdx];
      Exit(True);
    end;
  Result := False;
end;

function TPasSemaModel.DeclUnitName: string;
begin
  if Demoted then
    Exit(DemotedUnitName);
  Result := '';
  if (Tree.Nodes <> nil) and (Tree.Nodes[0].FirstChild <> NIL_NODE) and
     (Tree.Source.Visible <> nil) then
    Result := Tree.DottedText(Tree.Nodes[0].FirstChild);
end;

function TPasSemaModel.PropSpecWord(ANode: Integer): Integer;
var
  LLo, LHi, LMidIdx, LAt: Integer;
begin
  Result := 0;
  if (ANode < 0) or (ANode > High(Tree.Nodes)) or
     (Tree.Nodes[ANode].Kind <> nkPropSpec) then
    Exit;
  if Demoted then
  begin
    LLo := 0;
    LHi := High(DemotedPropSpecs);
    while LLo <= LHi do
    begin
      LMidIdx := (LLo + LHi) shr 1;
      LAt := DemotedPropSpecs[LMidIdx] shr 1;
      if LAt = ANode then
        Exit(1 + (DemotedPropSpecs[LMidIdx] and 1))
      else if LAt < ANode then
        LLo := LMidIdx + 1
      else
        LHi := LMidIdx - 1;
    end;
    Exit;
  end;
  if Tree.Source.Visible = nil then
    Exit;
  if Tree.NodeTextEquals(ANode, 'read') then
    Result := 1
  else if Tree.NodeTextEquals(ANode, 'write') then
    Result := 2;
end;

procedure TPasSemaModel.TruncateDiags(ACount: Integer);
var
  LIdx: Integer;
begin
  for LIdx := ACount to FDiagCount - 1 do
    Diags[LIdx] := Default(TSemaDiag);
  if ACount < FDiagCount then
    FDiagCount := ACount;
end;

procedure TPasSemaModel.CopyLoadState(AFrom: TPasSemaModel);
begin
  OracleStream := AFrom.OracleStream;
  OracleNames := AFrom.OracleNames;
  Light := AFrom.Light;
  ReportOptions := AFrom.ReportOptions;
  AddParseDiags(AFrom.ParseDiags);
end;

function TPasSemaModel.ReportsAt(AVisIndex: Integer; const ACode: string;
  out ASeverity: TPasSeverity): Boolean;
var
  LKind: Char;
  LNumber: Integer;
begin
  ASeverity := svError;
  if not PasSplitDiagCode(ACode, LKind, LNumber) then
    Exit(True);
  case LKind of
    'W': if not (roWarnings in ReportOptions) then Exit(False);
    'H': if not (roHints in ReportOptions) then Exit(False);
  else
    Exit(True);
  end;
  if (FatalCut > 0) and (AVisIndex >= FatalCut - 1) then
    Exit(False);
  Result := Tree.Source.MessageAt(AVisIndex, LKind, LNumber, ASeverity);
end;

function TPasSemaModel.ReportsAfter(ASeq: Integer; const ACode: string;
  out ASeverity: TPasSeverity): Boolean;
var
  LKind: Char;
  LNumber: Integer;
begin
  ASeverity := svError;
  if not PasSplitDiagCode(ACode, LKind, LNumber) then
    Exit(True);
  case LKind of
    'W': if not (roWarnings in ReportOptions) then Exit(False);
    'H': if not (roHints in ReportOptions) then Exit(False);
  else
    Exit(True);
  end;
  Result := Tree.Source.MessageAfter(ASeq, LKind, LNumber, ASeverity);
end;

// The value of a string literal token as dcc prints it in W1000: the quoted
// runs with `''` read as one quote, `#N` / `#$H` characters between them.
function HintTextOf(const ALit: string): string;
var
  LPos, LStart, LCode: Integer;
begin
  Result := '';
  LPos := 1;
  while LPos <= Length(ALit) do
    if ALit[LPos] = '''' then
    begin
      Inc(LPos);
      while LPos <= Length(ALit) do
      begin
        if ALit[LPos] = '''' then
        begin
          if (LPos < Length(ALit)) and (ALit[LPos + 1] = '''') then
            Inc(LPos)
          else
            Break;
        end;
        Result := Result + ALit[LPos];
        Inc(LPos);
      end;
      Inc(LPos);
    end
    else if ALit[LPos] = '#' then
    begin
      LStart := LPos + 1;
      Inc(LPos);
      while (LPos <= Length(ALit)) and (ALit[LPos] <> '''') and
            (ALit[LPos] <> '#') do
        Inc(LPos);
      LCode := StrToIntDef(Copy(ALit, LStart, LPos - LStart), -1);
      if (LCode >= 0) and (LCode <= $FFFF) then
        Result := Result + Char(LCode);
    end
    else
      Inc(LPos);
end;

procedure TPasSemaModel.StampHintFlags;
var
  LSym, LNode, LKid, LMember: Integer;
  LFlags: TSemaSymbolFlags;
  LText: string;
  LHasText, LSpread: Boolean;
  LOwners: TArray<Integer>;
  LOwnerN, LIdx: Integer;

  // The hint directives among ANode's children, into LFlags / LText; a
  // routine's dispatch directives too.
  procedure ReadHints(ANode: Integer);
  var
    LChild, LLit: Integer;
  begin
    LChild := Tree.Nodes[ANode].FirstChild;
    while LChild <> NIL_NODE do
    begin
      // Aux 3: a hint the declaration refused (E2029) - it marks nothing.
      if (Tree.Nodes[LChild].Kind = nkDirective) and
         (Tree.Nodes[LChild].Aux <> 3) then
      begin
        if Tree.NodeTextEquals(LChild, 'deprecated') then
        begin
          Include(LFlags, sfHintDeprecated);
          LLit := Tree.Nodes[LChild].FirstChild;
          // The first text stands (a second `deprecated` is E1030).
          if not LHasText and (LLit <> NIL_NODE) and
             (Tree.Nodes[LLit].Kind = nkStrLit) then
          begin
            LHasText := True;
            LText := HintTextOf(Tree.NodeText(LLit));
          end;
        end
        else if Tree.NodeTextEquals(LChild, 'platform') then
          Include(LFlags, sfHintPlatform)
        else if Tree.NodeTextEquals(LChild, 'library') then
          Include(LFlags, sfHintLibrary)
        else if Tree.NodeTextEquals(LChild, 'experimental') then
          Include(LFlags, sfHintExperimental)
        else if Tree.NodeTextEquals(LChild, 'virtual') or
                Tree.NodeTextEquals(LChild, 'dynamic') or
                Tree.NodeTextEquals(LChild, 'override') then
          Include(LFlags, sfVirtual)
        else if Tree.NodeTextEquals(LChild, 'noreturn') then
          Include(LFlags, sfNoReturn);
      end;
      LChild := Tree.Nodes[LChild].NextSibling;
    end;
  end;

  // The routine node ARoutine with a body, entered under the symbol its
  // heading names when either heading says `inline`.
  function ParamCountOf(ARoutine: Integer): Integer;
  var
    LList, LParam, LPName: Integer;
  begin
    Result := 0;
    LList := Tree.Nodes[ARoutine].FirstChild;
    while (LList <> NIL_NODE) and (Tree.Nodes[LList].Kind <> nkParams) do
      LList := Tree.Nodes[LList].NextSibling;
    if LList = NIL_NODE then
      Exit;
    LParam := Tree.Nodes[LList].FirstChild;
    while LParam <> NIL_NODE do
    begin
      LPName := Tree.Nodes[LParam].FirstChild;
      while LPName <> NIL_NODE do
      begin
        if (Tree.Nodes[LPName].Kind = nkIdent) and
           (nfName in Tree.Nodes[LPName].Flags) then
          Inc(Result);
        LPName := Tree.Nodes[LPName].NextSibling;
      end;
      LParam := Tree.Nodes[LParam].NextSibling;
    end;
  end;

  // The parameter types of a routine heading as written, blanks dropped: what
  // tells two overloads with as many parameters apart.
  function ParamTypesOf(ARoutine: Integer): string;
  var
    LList, LParam, LKid, LTok: Integer;
  begin
    Result := '';
    LList := Tree.Nodes[ARoutine].FirstChild;
    while (LList <> NIL_NODE) and (Tree.Nodes[LList].Kind <> nkParams) do
      LList := Tree.Nodes[LList].NextSibling;
    if LList = NIL_NODE then
      Exit;
    LParam := Tree.Nodes[LList].FirstChild;
    while LParam <> NIL_NODE do
    begin
      LKid := Tree.Nodes[LParam].FirstChild;
      while LKid <> NIL_NODE do
      begin
        if not ((Tree.Nodes[LKid].Kind = nkIdent) and
                (nfName in Tree.Nodes[LKid].Flags)) and
           (Tree.Nodes[LKid].Kind <> nkAttrGroup) then
        begin
          // The type alone: a default value follows it.
          for LTok := Tree.NodeLeftmostVis(LKid) to Tree.Nodes[LKid].LastToken do
            Result := Result + Tree.Source.VisibleText(LTok);
          Result := Result + ';';
          Break;
        end;
        LKid := Tree.Nodes[LKid].NextSibling;
      end;
      LParam := Tree.Nodes[LParam].NextSibling;
    end;
  end;

  // Does the routine's declaration carry `overload`?
  function SaysOverload(ASym: Integer): Boolean;
  var
    LDecl, LChild: Integer;
  begin
    Result := False;
    LDecl := Symbols[ASym].DeclNode;
    while (LDecl <> NIL_NODE) and (Tree.Nodes[LDecl].Kind <> nkRoutine) do
      LDecl := Tree.Nodes[LDecl].Parent;
    if LDecl = NIL_NODE then
      Exit;
    LChild := Tree.Nodes[LDecl].FirstChild;
    while LChild <> NIL_NODE do
    begin
      if (Tree.Nodes[LChild].Kind = nkDirective) and
         Tree.NodeTextEquals(LChild, 'overload') then
        Exit(True);
      LChild := Tree.Nodes[LChild].NextSibling;
    end;
  end;

  // Does the declaration of AFirst, or of an overload after it, say
  // `inline`?
  function AnyInlineDecl(AFirst: Integer): Boolean;
  var
    LSym, LGuard, LDecl, LChild: Integer;
  begin
    Result := False;
    LSym := AFirst;
    LGuard := 0;
    while (LSym <> NIL_SYM) and (LGuard < 64) do
    begin
      if Symbols[LSym].Kind = skRoutine then
      begin
        LDecl := Symbols[LSym].DeclNode;
        while (LDecl <> NIL_NODE) and (Tree.Nodes[LDecl].Kind <> nkRoutine) do
          LDecl := Tree.Nodes[LDecl].Parent;
        if LDecl <> NIL_NODE then
        begin
          LChild := Tree.Nodes[LDecl].FirstChild;
          while LChild <> NIL_NODE do
          begin
            if (Tree.Nodes[LChild].Kind = nkDirective) and
               Tree.NodeTextEquals(LChild, 'inline') then
              Exit(True);
            LChild := Tree.Nodes[LChild].NextSibling;
          end;
        end;
      end;
      LSym := Symbols[LSym].NextOverload;
      Inc(LGuard);
    end;
  end;

  procedure NoteInlineImpl(ARoutine: Integer);
  var
    LChild, LName, LBound, LDecl, LScope, LCand, LGuard, LOnly, LTotal: Integer;
    LInline: Boolean;
  begin
    LChild := Tree.LastChild(ARoutine);
    if (LChild = NIL_NODE) or (Tree.Nodes[LChild].Kind <> nkRoutineBody) then
      Exit;
    LName := NIL_NODE;
    LInline := False;
    LChild := Tree.Nodes[ARoutine].FirstChild;
    while LChild <> NIL_NODE do
    begin
      case Tree.Nodes[LChild].Kind of
        nkIdent:
          if nfName in Tree.Nodes[LChild].Flags then
            LName := LChild;
        nkDirective:
          if Tree.NodeTextEquals(LChild, 'inline') then
            LInline := True;
      end;
      LChild := Tree.Nodes[LChild].NextSibling;
    end;
    if (LName = NIL_NODE) or (LName > High(RefMap)) then
      Exit;
    LBound := RefMap[LName];
    LCand := NIL_SYM;
    if Tree.Source.VisibleTextEquals(Tree.Nodes[ARoutine].FirstToken,
         'operator') or
       ((Tree.Source.VisibleKind(Tree.Nodes[ARoutine].FirstToken) = tkClass) and
        Tree.Source.VisibleTextEquals(Tree.Nodes[ARoutine].FirstToken + 1,
          'operator')) then
    begin
      // A class operator's implementation. Operators are not found by name
      // (a member of that name owns it, 9.3.1): among the type's operators
      // of this name the one whose parameters are written alike - one
      // alone (two conversions that differ by their result: none).
      LBound := NIL_SYM;
      LScope := MethodScopeOf(Tree.LastChild(ARoutine));
      if (LScope = NIL_SCOPE) or (Scopes[LScope].StructSym = NIL_SYM) or
         (Symbols[Scopes[LScope].StructSym].MemberScope = NIL_SCOPE) then
        Exit;
      LTotal := 0;
      for LOnly in Scopes[Symbols[Scopes[LScope].StructSym].MemberScope]
                     .Symbols do
        if (Symbols[LOnly].Kind = skRoutine) and
           (Symbols[LOnly].NameLower = Tree.NodeNameLower(LName)) and
           (RoutineHead(LOnly) = rhOperator) then
        begin
          LDecl := Symbols[LOnly].DeclNode;
          while (LDecl <> NIL_NODE) and (Tree.Nodes[LDecl].Kind <> nkRoutine) do
            LDecl := Tree.Nodes[LDecl].Parent;
          if (LDecl <> NIL_NODE) and (LDecl <> ARoutine) and
             (ParamCountOf(LDecl) = ParamCountOf(ARoutine)) and
             SameText(ParamTypesOf(LDecl), ParamTypesOf(ARoutine)) then
          begin
            Inc(LTotal);
            LBound := LOnly;
          end;
        end;
      if LTotal <> 1 then
        Exit;
    end
    else if (LBound = NIL_SYM) or (Symbols[LBound].Kind <> skRoutine) then
    begin
      // A method's implementation: its name among the type's members.
      LScope := MethodScopeOf(Tree.LastChild(ARoutine));
      if (LScope = NIL_SCOPE) or (Scopes[LScope].StructSym = NIL_SYM) or
         (Symbols[Scopes[LScope].StructSym].MemberScope = NIL_SCOPE) then
        Exit;
      LCand := FindLocal(Symbols[Scopes[LScope].StructSym].MemberScope,
        Tree.NodeNameLower(LName));
    end
    else if (Symbols[LBound].Scope <> NIL_SCOPE) and
            (Symbols[LBound].DeclNode <> LName) and
            SaysOverload(LBound) then
      // An overloaded routine's: the heading's name is bound to one of them.
      LCand := FindLocal(Symbols[LBound].Scope, Tree.NodeNameLower(LName));
    if LCand <> NIL_SYM then
    begin
      // Neither heading says `inline`: nothing is entered below, whichever
      // of these declarations the heading completes - and the parameter
      // texts that tell them apart are strings built token by token, for
      // every method the unit implements.
      if not LInline and not AnyInlineDecl(LCand) then
        Exit;
      // Of overloads the one with as many parameters (two with as many:
      // none).
      LBound := NIL_SYM;
      LGuard := 0;
      LOnly := NIL_SYM;
      LTotal := 0;
      while (LCand <> NIL_SYM) and (LGuard < 64) do
      begin
        if (Symbols[LCand].Kind = skRoutine) and (LCand <> LOnly) then
        begin
          LOnly := LCand;
          Inc(LTotal);
          LDecl := Symbols[LCand].DeclNode;
          while (LDecl <> NIL_NODE) and (Tree.Nodes[LDecl].Kind <> nkRoutine) do
            LDecl := Tree.Nodes[LDecl].Parent;
          if (LDecl <> NIL_NODE) and
             (ParamCountOf(LDecl) = ParamCountOf(ARoutine)) and
             SameText(ParamTypesOf(LDecl), ParamTypesOf(ARoutine)) then
          begin
            if LBound <> NIL_SYM then
              Exit;
            LBound := LCand;
          end;
        end;
        LCand := Symbols[LCand].NextOverload;
        Inc(LGuard);
      end;
      // The only one of its name: its heading may leave the parameters out.
      if (LBound = NIL_SYM) and (LTotal = 1) then
        LBound := LOnly;
    end;
    if (LBound = NIL_SYM) or (Symbols[LBound].Kind <> skRoutine) then
      Exit;
    if not LInline then
    begin
      // The declaration's own directive.
      LDecl := Symbols[LBound].DeclNode;
      while (LDecl <> NIL_NODE) and (Tree.Nodes[LDecl].Kind <> nkRoutine) do
        LDecl := Tree.Nodes[LDecl].Parent;
      if (LDecl = NIL_NODE) or (LDecl = ARoutine) then
        Exit;
      LChild := Tree.Nodes[LDecl].FirstChild;
      while (LChild <> NIL_NODE) and not LInline do
      begin
        LInline := (Tree.Nodes[LChild].Kind = nkDirective) and
          Tree.NodeTextEquals(LChild, 'inline');
        LChild := Tree.Nodes[LChild].NextSibling;
      end;
      if not LInline then
        Exit;
    end;
    InlineImpl.AddOrSetValue(LBound, ARoutine);
  end;

begin
  UnitHints := [];
  UnitHintName := '';
  HasHints := False;
  InlineImpl := Default(TPasIntMap<Integer>);
  if (Tree.Nodes = nil) or (Tree.Source.Visible = nil) then
    Exit;
  LFlags := [];
  LHasText := False;
  if Tree.Nodes[0].Kind = nkUnit then
  begin
    ReadHints(0);
    UnitHints := LFlags * SemaHintFlags;
    if (UnitHints <> []) and (Tree.Nodes[0].FirstChild <> NIL_NODE) then
      UnitHintName := Tree.DottedText(Tree.Nodes[0].FirstChild);
  end;
  LOwnerN := 0;
  for LSym := 0 to SymCount - 1 do
  begin
    LNode := Symbols[LSym].DeclNode;
    if LNode = NIL_NODE then
      Continue;
    LFlags := [];
    LHasText := False;
    LSpread := False;
    case Symbols[LSym].Kind of
      skRoutine:
        begin
          while (LNode <> NIL_NODE) and (Tree.Nodes[LNode].Kind <> nkRoutine) do
            LNode := Tree.Nodes[LNode].Parent;
          if LNode <> NIL_NODE then
            ReadHints(LNode);
        end;
      skType:
        begin
          LNode := Tree.Nodes[LNode].Parent;
          if (LNode <> NIL_NODE) and (Tree.Nodes[LNode].Kind = nkTypeDecl) then
          begin
            ReadHints(LNode);
            // `end deprecated`: a struct's hints are the struct node's.
            LKid := Tree.Nodes[LNode].FirstChild;
            while LKid <> NIL_NODE do
            begin
              if Tree.Nodes[LKid].Kind in [nkClassType, nkRecordType,
                 nkInterfaceType, nkObjectType, nkHelperType] then
              begin
                ReadHints(LKid);
                // The members take the type's hints - a class's, an
                // interface's, an object's, a helper's (a record helper's
                // too) - but a record's (2.5.2).
                LSpread := Tree.Nodes[LKid].Kind <> nkRecordType;
              end;
              LKid := Tree.Nodes[LKid].NextSibling;
            end;
            Exclude(LFlags, sfVirtual);
          end;
        end;
      skVar, skConst, skField:
        begin
          LNode := Tree.Nodes[LNode].Parent;
          if (LNode <> NIL_NODE) and
             (Tree.Nodes[LNode].Kind in [nkVarDecl, nkConstDecl]) then
            ReadHints(LNode);
          Exclude(LFlags, sfVirtual);
        end;
    else
      Continue;
    end;
    if LFlags = [] then
      Continue;
    Symbols[LSym].Flags := Symbols[LSym].Flags + LFlags;
    if LFlags * SemaHintFlags = [] then
      Continue;
    HasHints := True;
    if LHasText then
      HintTexts.AddOrSetValue(LSym, LText);
    if LSpread and (Symbols[LSym].MemberScope <> NIL_SCOPE) then
    begin
      if LOwnerN = Length(LOwners) then
        SetLength(LOwners, LOwnerN * 2 + 4);
      LOwners[LOwnerN] := LSym;
      Inc(LOwnerN);
    end;
  end;
  // The members, once every type has its OWN hints: a nested type takes its
  // owner's, and its members do not take them from it in turn.
  for LIdx := 0 to LOwnerN - 1 do
  begin
    LFlags := Symbols[LOwners[LIdx]].Flags * SemaHintFlags;
    for LMember in Scopes[Symbols[LOwners[LIdx]].MemberScope].Symbols do
      if (LMember >= 0) and (LMember < SymCount) and
         (Symbols[LMember].Kind <> skGenericParam) then
        Symbols[LMember].Flags := Symbols[LMember].Flags + LFlags;
  end;
  // An implementation heading's own hints join its declaration's
  // (`procedure P; platform;` completing the interface's P): the heading's
  // name is bound to the declaration it completes. A method's is not read.
  if not Light then
    for LNode := 0 to High(Tree.Nodes) do
    begin
      if Tree.Nodes[LNode].Kind <> nkRoutine then
        Continue;
      // The inline bodies: for H2443 / H2445 and for the flow pass's
      // W1036 / H2077 of a store whose inline callee tests its argument
      // (5.8.5) - a warning wants them too.
      if ReportOptions * [roWarnings, roHints] <> [] then
        NoteInlineImpl(LNode);
      LKid := Tree.Nodes[LNode].FirstChild;
      if (LKid = NIL_NODE) or (Tree.Nodes[LKid].Kind <> nkIdent) or
         not (nfName in Tree.Nodes[LKid].Flags) or (LKid > High(RefMap)) then
        Continue;
      LSym := RefMap[LKid];
      if (LSym = NIL_SYM) or (Symbols[LSym].Kind <> skRoutine) or
         (Symbols[LSym].DeclNode = LKid) or
         (sfClassMember in Symbols[LSym].Flags) then
        Continue;
      LMember := Tree.Nodes[LKid].NextSibling;
      if (LMember <> NIL_NODE) and (Tree.Nodes[LMember].Kind = nkIdent) and
         (nfName in Tree.Nodes[LMember].Flags) then
        Continue;
      LFlags := [];
      LHasText := HintTexts.ContainsKey(LSym);
      LSpread := LHasText;
      ReadHints(LNode);
      LFlags := LFlags * SemaHintFlags;
      if LFlags = [] then
        Continue;
      // Hints the heading alone gives hold from the heading on.
      if Symbols[LSym].Flags * SemaHintFlags = [] then
        HintImplTok.AddOrSetValue(LSym, Tree.Nodes[LNode].LastToken);
      Symbols[LSym].Flags := Symbols[LSym].Flags + LFlags;
      HasHints := True;
      if LHasText and not LSpread then
        HintTexts.AddOrSetValue(LSym, LText);
    end;
end;

procedure TPasSemaModel.AddParseDiags(const ADiags: TArray<TPasParseDiag>);
var
  LIdx, LTok, LLine, LCol, LFile, LAfterEnd, LSeq, LPushFile, LPushStart,
    LFatal, LOpenCount: Integer;
  LSev: TPasSeverity;
  LCode, LMsg: string;
  LVis: TPasVisibleToken;
  LDiag: TPasPPDiagnostic;
  // What dcc does not read after the final `end.` (spec 1.1.1): in the
  // file LTailFile, from LTailFrom to LTailTo; and in the file LTextFile (the
  // one holding the first token of text behind the `end.`, wherever it
  // stands - 1.1.1) everything past that token LTextStart - with every file
  // included from there.
  LTailState, LTailDot, LTailFile, LTailFrom, LTailTo, LTextFile,
    LTextStart: Integer;
  LUnreadFile: TArray<Boolean>;
  LOpen: TArray<TPair<Integer, Integer>>;
  LMainRow, LTailPop: Boolean;

  function Unread(AFile, AStart: Integer): Boolean; forward;

  // A row at one of the names the declaration ADecl declares.
  function NameReported(ADecl: Integer): Boolean;
  var
    LKid: Integer;
  begin
    LKid := Tree.Nodes[ADecl].FirstChild;
    while LKid <> NIL_NODE do
    begin
      if (nfName in Tree.Nodes[LKid].Flags) and HasDiagAt(LKid) then
        Exit(True);
      LKid := Tree.Nodes[LKid].NextSibling;
    end;
    Result := False;
  end;

  // A lexer diagnostic of file AFile at offset AStart.
  function LexRowAt(AFile, AStart: Integer): Boolean;
  var
    LRow: Integer;
  begin
    for LRow := 0 to High(Tree.Source.Files[AFile].Diagnostics) do
      if Tree.Source.Files[AFile].Diagnostics[LRow].Start = AStart then
        Exit(True);
    Result := False;
  end;

  // B.5.1: after a literal with no exponent digit (the lexer's E2053) dcc
  // reports no syntax error on the rest of its line - `if B then I :=
  // 2else I := 3;` is the E2053 alone (dcc64 37.0, 2026-12-02). The parser
  // keeps its rows (a parse with none is valid code to the tree checker);
  // they are left out here. Asked per parser row only. The same after an
  // illegal character (E2038), which the parser reads as absent: `N := 1 ?
  // 2;` is the E2038 alone (B.1; dcc64 37.0, 2026-12-15).
  function AfterBadNumber(AFile, ALine, AStart: Integer): Boolean;
  var
    LAt, LBadLine, LBadCol: Integer;
  begin
    Result := False;
    for LAt := 0 to High(Tree.Source.Files[AFile].Diagnostics) do
      if (Tree.Source.Files[AFile].Diagnostics[LAt].Code in [dcBadRealNumber,
          dcInvalidChar]) and
         (Tree.Source.Files[AFile].Diagnostics[LAt].Start < AStart) then
      begin
        Tree.Source.Files[AFile].OffsetToLineCol(
          Tree.Source.Files[AFile].Diagnostics[LAt].Start, LBadLine, LBadCol);
        if LBadLine = ALine then
          Exit(True);
      end;
  end;

  // The file AFile ends inside a comment or a directive (the lexer's E2057).
  function EndsInComment(AFile: Integer): Boolean;
  var
    LAt: Integer;
  begin
    for LAt := 0 to High(Tree.Source.Files[AFile].Diagnostics) do
      if Tree.Source.Files[AFile].Diagnostics[LAt].Code in
         [dcUnterminatedComment, dcUnterminatedDirective] then
        Exit(True);
    Result := False;
  end;

  procedure PrepareTail;
  var
    LAt, LBy, LInc, LPass, LVisFile, LRestFile: Integer;
    LRestHas: Boolean;
    LDotVis: TPasVisibleToken;
    LDotTok, LTextTok: TPasToken;
  begin
    LTailState := 2;
    if (Length(Tree.Nodes) = 0) or (Length(Tree.Source.Visible) = 0) then
      Exit;
    LTailDot := Tree.Nodes[0].LastToken - 1;   // the `.`
    if (LTailDot < 1) or (LTailDot > High(Tree.Source.Visible)) or
       not Tree.Source.VisibleTextEquals(LTailDot, '.') or
       not Tree.Source.VisibleTextEquals(LTailDot - 1, 'end') then
      Exit;
    LDotVis := Tree.Source.Visible[LTailDot];
    LTailFile := LDotVis.FileId;
    LDotTok := Tree.Source.Files[LTailFile].Tokens[LDotVis.TokenIndex];
    LTailFrom := LDotTok.Start + LDotTok.Len;
    LTailTo := Tree.Source.SkipAfterFinalEnd(LTailFile, LTailFrom);
    LTextFile := -1;
    LTextStart := MaxInt;
    LRestHas := (TextAfterFinalEnd(LRestFile) >= 0) and (LRestFile = LTailFile);
    LTailState := 1;
    SetLength(LUnreadFile, Length(Tree.Source.Files));
    // The files included from the text not read, and from those; the second
    // pass after the first token of text is known.
    for LPass := 0 to 1 do
    begin
      for LAt := 0 to High(Tree.Source.IncludeRefs) do
      begin
        LBy := Tree.Source.IncludeRefs[LAt].FileId;
        LInc := Tree.Source.IncludeRefs[LAt].IncludedFileId;
        if (LInc <= 0) or (LInc > High(Tree.Source.Files)) or (LBy < 0) or
           (LBy > High(Tree.Source.Files)) then
          Continue;
        if Unread(LBy, Tree.Source.IncludeRefs[LAt].Start) then
          LUnreadFile[LInc] := True;
      end;
      if LPass = 0 then
        for LAt := LTailDot + 1 to High(Tree.Source.Visible) - 1 do
        begin
          LVisFile := Tree.Source.Visible[LAt].FileId;
          // The file holding the `end.` has an element of its own behind it
          // (W1011 stands there): the first token it gives is the text, and
          // the includers are read in full - not read for one of theirs.
          if LRestHas and (LVisFile <> LTailFile) then
            Continue;
          LTextTok := Tree.Source.Files[LVisFile].Tokens[
            Tree.Source.Visible[LAt].TokenIndex];
          if not Unread(LVisFile, LTextTok.Start) then
          begin
            LTextFile := LVisFile;
            LTextStart := LTextTok.Start;
            Break;
          end;
        end;
    end;
  end;

  // Is the directive at AStart of file AFile one dcc does not read?
  function Unread(AFile, AStart: Integer): Boolean;
  begin
    if LTailState = 0 then
      PrepareTail;
    if LTailState <> 1 then
      Exit(False);
    Result := ((AFile = LTailFile) and (AStart >= LTailFrom) and
        (AStart < LTailTo)) or
      ((AFile = LTextFile) and (AStart > LTextStart)) or
      ((AFile >= 0) and (AFile <= High(LUnreadFile)) and LUnreadFile[AFile]);
  end;

begin
  LTailState := 0;
  // The first {$MESSAGE FATAL} dcc reads: the compile stops there.
  FatalCut := 0;
  LFatal := MaxInt;
  for LIdx := 0 to High(Tree.Source.Messages) do
    if (Tree.Source.Messages[LIdx].Kind = mkFatal) and
       not Unread(Tree.Source.Messages[LIdx].FileId,
         Tree.Source.Messages[LIdx].Start) then
    begin
      LFatal := LIdx;
      FatalCut := Tree.Source.Messages[LIdx].VisIndex + 1;
      Break;
    end;
  if ReportOptions * [roWarnings, roHints] <> [] then
    StampHintFlags;
  ParseDiags := ParseDiags + ADiags;   // for a parse-donor hit - see ParseDiags
  for LIdx := 0 to High(ADiags) do
  begin
    LTok := ADiags[LIdx].VisIndex;
    if (LTok < 0) or (LTok > High(Tree.Source.Visible)) then
      Continue;
    LVis := Tree.Source.Visible[LTok];
    Tree.Source.Files[LVis.FileId].OffsetToLineCol(
      Tree.Source.Files[LVis.FileId].Tokens[LVis.TokenIndex].Start, LLine, LCol);
    // `... but end of file found` is said on the line after the file's last
    // one - the empty line a final line break opens is the last (spec 5;
    // dcc64 37.0, 2026-12-15).
    // A file that ends inside a comment keeps the row at the E2057, its
    // position (dcc says it three lines further on, B.2).
    if (Tree.Source.Files[LVis.FileId].Tokens[LVis.TokenIndex].Kind =
       tkEndOfFile) and not EndsInComment(LVis.FileId) then
    begin
      Tree.Source.Files[LVis.FileId].OffsetToLineCol(
        Length(Tree.Source.Files[LVis.FileId].Source), LLine, LCol);
      Inc(LLine);
      LCol := 1;
    end;
    if AfterBadNumber(LVis.FileId, LLine,
         Tree.Source.Files[LVis.FileId].Tokens[LVis.TokenIndex].Start) then
      Continue;
    // One position is reported once (spec 5): the lexer's row at the token
    // - `N := 1 ? 2` is the E2038 alone, no `';' expected` beside it
    // (dcc32 37.0, 2026-12-11).
    if LexRowAt(LVis.FileId,
       Tree.Source.Files[LVis.FileId].Tokens[LVis.TokenIndex].Start) then
      Continue;
    // A declaration's first error ends it (spec 5): a name redeclared in it
    // (the resolver's E2004, already here) is the row, not the `:` missing
    // after it - `var A: Integer; A := 1;` is the E2004 alone.
    if (ADiags[LIdx].Node >= 0) and (ADiags[LIdx].Node <= High(Tree.Nodes)) and
       (Tree.Nodes[ADiags[LIdx].Node].Kind = nkVarDecl) and
       NameReported(ADiags[LIdx].Node) then
      Continue;
    if ADiags[LIdx].Code <> '' then
      AddDiag(MakeDiag(ADiags[LIdx].Code, ADiags[LIdx].Code + ' ' +
        ADiags[LIdx].Msg, ADiags[LIdx].Node, LVis.FileId, LLine, LCol))
    else
      AddDiag(MakeDiag('E2029', 'E2029 ' + ADiags[LIdx].Msg, NIL_NODE,
        LVis.FileId, LLine, LCol));
  end;
  // The LEXER's diagnostics too, from every file of the model (includes have
  // their own token stream and their own FileId). Until now only the demo's
  // highlighter read them, so a bare `%` before garbage surfaced as nothing
  // but the parser's `")" expected` one token later. Same entry point as the
  // parser's rows so every parse path - first, incremental, rehydrated -
  // carries them alike.
  LAfterEnd := AfterFinalEnd;
  for LFile := 0 to High(Tree.Source.Files) do
    for LIdx := 0 to High(Tree.Source.Files[LFile].Diagnostics) do
    begin
      // Not from a skipped `$IFDEF` branch: dcc never lexes that text, so
      // `Windows only!` under `{$IFDEF Linux}` is not an E2038 (a real
      // client unit). The lexer runs before the preprocessor and cannot
      // know; the skip map is the place that does.
      if Tree.Source.IsSkipped(LFile,
           Tree.Source.Files[LFile].Diagnostics[LIdx].Start) then
        Continue;
      // Nor from the text after the final `end.`, which dcc ignores (W1011):
      // a change note there with an apostrophe was a false E2052 (audit
      // B2-12).
      if (LFile = 0) and (LAfterEnd >= 0) and
         (Tree.Source.Files[0].Diagnostics[LIdx].Start >= LAfterEnd) then
        Continue;
      // Nor a multiline literal that runs to the end of the file: dcc says
      // nothing of it, only the parser's error at the end of the file (B.6.3;
      // dcc64 37.0, 2026-12-18). The highlighter still reads the lexer's row.
      if Tree.Source.Files[LFile].Diagnostics[LIdx].Code =
           dcUnterminatedMultilineString then
        Continue;
      Tree.Source.Files[LFile].OffsetToLineCol(
        Tree.Source.Files[LFile].Diagnostics[LIdx].Start, LLine, LCol);
      // Nor a lexer row behind an E2038 or E2053 on its line: `A = "x";` is
      // one E2038 (B.2; dcc64 37.0, 2026-12-15).
      if AfterBadNumber(LFile, LLine,
           Tree.Source.Files[LFile].Diagnostics[LIdx].Start) then
        Continue;
      LexDiagText(Tree.Source.Files[LFile].Diagnostics[LIdx],
        Tree.Source.Files[LFile], LLine, LCode, LMsg);
      // An unclosed comment or directive is reported where the file ends
      // (B.2; dcc64 37.0, 2026-12-02, cov-g7 27), its message naming the
      // line it opened on.
      if LCode = 'E2057' then
        Tree.Source.Files[LFile].OffsetToLineCol(
          Length(Tree.Source.Files[LFile].Source), LLine, LCol);
      AddDiag(MakeDiag(LCode, LMsg, NIL_NODE, LFile, LLine, LCol));
    end;
  LTok := TextAfterFinalEnd(LFile);
  if (LTok >= 0) and (LFatal = MaxInt) then
  begin
    Tree.Source.Files[LFile].OffsetToLineCol(LTok, LLine, LCol);
    if not (roWarnings in ReportOptions) then
      AddDiag(MakeDiag('W1011',
        'W1011 Text after final ''END.'' - ignored by compiler', NIL_NODE,
        LFile, LLine, LCol))
    else
    begin
      // Under the option it answers to GARBAGE and $WARNINGS as of the
      // text itself (1.3.6): a directive that IS that text, or stands after
      // it, has not been read yet.
      LSeq := Length(Tree.Source.WarnRefs);
      while (LSeq > 0) and (Tree.Source.WarnRefs[LSeq - 1].FileId = LFile) and
            (Tree.Source.WarnRefs[LSeq - 1].Start +
             Tree.Source.WarnRefs[LSeq - 1].Len > LTok) do
        Dec(LSeq);
      if ReportsAfter(LSeq, 'W1011', LSev) then
        AddDiag(MakeWarnDiag('W1011',
          'W1011 Text after final ''END.'' - ignored by compiler', LSev,
          NIL_NODE, LFile, LLine, LCol));
    end;
  end;
  // The PREPROCESSOR's rows a compiler reports, in dcc's words (dcc64 37.0,
  // local/probe-b63 misc): until now only the guessed-$IF pair reached a
  // model (InjectGuessedIfDiags, opt-in), so a missing include was silent
  // and the E2003s after it looked like the defect (audit E2-14). The
  // guessed-$IF pair stays the project's; an include nested too deep and a
  // conditional crossing an include boundary are PasTree's own readings, not
  // a dcc row each.
  for LIdx := 0 to High(Tree.Source.Diagnostics) do
  begin
    LDiag := Tree.Source.Diagnostics[LIdx];
    if (LDiag.FileId < 0) or (LDiag.FileId > High(Tree.Source.Files)) then
      Continue;
    case LDiag.Code of
      ppIncludeNotFound:
        begin
          LCode := 'F1026';
          LMsg := Format('F1026 File not found: ''%s''',
            [PasIncludeFileName(LDiag.Detail)]);
        end;
      ppIncludeCycle:
        begin
          LCode := 'E2245';
          LMsg := 'E2245 Recursive include file ' + LDiag.Detail;
        end;
      ppUnbalancedElse, ppUnbalancedEndif:
        begin
          LCode := 'E1030';
          LMsg := Format('E1030 Invalid compiler directive: ''%s''',
            [DirectiveWord(LDiag)]);
        end;
      ppUnterminatedConditional:
        begin
          LCode := 'E2280';
          LMsg := 'E2280 Unterminated conditional directive';
        end;
      ppWrongConditionalEnd:
        begin
          LCode := 'E2029';
          LMsg := Format('E2029 %s expected but %s found',
            [LDiag.Detail, DirectiveWord(LDiag)]);
        end;
      ppPopWithoutPush:
        begin
          LCode := 'W1078';
          LMsg := Format('W1078 {$POPOPT} with no matching {$PUSHOPT} in %s',
            [Tree.Source.FileNames[LDiag.FileId]]);
        end;
      // {$RTTI} (19.2.1; TPasPreprocessor.CheckRtti).
      ppRttiInvalid:
        begin
          LCode := 'E1030';
          LMsg := 'E1030 Invalid compiler directive: ''RTTI''';
        end;
      ppRttiUndeclared:
        begin
          LCode := 'E2003';
          LMsg := Format('E2003 Undeclared identifier: ''%s''', [LDiag.Detail]);
        end;
      ppRttiSetExpected:
        begin
          LCode := 'E2572';
          LMsg := 'E2572 RTTI visibility set constant expression of type ' +
            'System.TVisibilityClasses expected';
        end;
      ppRttiBeforeHeader:
        begin
          LCode := 'E2609';
          LMsg := 'E2609 RTTI directive must be used after PROGRAM, UNIT or ' +
            'LIBRARY header';
        end;
      // The directive forms, E2173 / E2279, the $IF expression's rows: the
      // preprocessor wrote dcc's whole row (TPasPreprocessor.DirError).
      ppDirectiveError:
        begin
          LCode := Copy(LDiag.Detail, 1, 5);
          LMsg := LDiag.Detail;
        end;
    else
      Continue;
    end;
    // Not from the text after the final `end.`, where dcc matches the
    // conditionals and reads nothing else (1.1.1); nor a W1078 after a
    // {$MESSAGE FATAL}.
    if not (LDiag.Code in [ppUnbalancedElse, ppUnbalancedEndif,
         ppUnterminatedConditional, ppWrongConditionalEnd]) and
       Unread(LDiag.FileId, LDiag.Start) then
      Continue;
    // An include named anywhere behind the `end.` is not looked for.
    if (LDiag.Code in [ppIncludeNotFound, ppIncludeCycle]) and
       (LTailState = 1) and (LDiag.FileId = LTailFile) and
       (LDiag.Start >= LTailFrom) then
      Continue;
    if (LDiag.Code = ppPopWithoutPush) and (LDiag.MsgSeq > LFatal) then
      Continue;
    Tree.Source.Files[LDiag.FileId].OffsetToLineCol(LDiag.Start, LLine, LCol);
    if (LDiag.Code = ppPopWithoutPush) and (roWarnings in ReportOptions) then
    begin
      // W1078 under the option: the state the $POPOPT was read in.
      if ReportsAfter(LDiag.WarnSeq, LCode, LSev) then
        AddDiag(MakeWarnDiag(LCode, LMsg, LSev, NIL_NODE, LDiag.FileId, LLine,
          LCol));
    end
    else
      AddDiag(MakeDiag(LCode, LMsg, NIL_NODE, LDiag.FileId, LLine, LCol));
  end;
  // $MESSAGE (1.3.6), only for a host that asked for hints or warnings: no
  // kind word or HINT is H1054, WARN W1054 - each under the state it was
  // read in, MESSAGE_DIRECTIVE included - ERROR E1054 and FATAL F1054.
  // None after the final `end.`, none after a FATAL one; of a text its
  // line's end cut short (E2052 below) dcc shows no error row beside the
  // E2052 - the FATAL one it does.
  if ReportOptions <> [] then
    for LIdx := 0 to High(Tree.Source.Messages) do
    begin
      if LIdx > LFatal then
        Break;
      LFile := Tree.Source.Messages[LIdx].FileId;
      if (LFile < 0) or (LFile > High(Tree.Source.Files)) or
         Unread(LFile, Tree.Source.Messages[LIdx].Start) then
        Continue;
      case Tree.Source.Messages[LIdx].Kind of
        mkHint: LCode := 'H1054';
        mkWarn: LCode := 'W1054';
        mkError: LCode := 'E1054';
      else
        LCode := 'F1054';
      end;
      if not ReportsAfter(Tree.Source.Messages[LIdx].WarnSeq, LCode, LSev) then
        Continue;
      if Tree.Source.Messages[LIdx].Unterminated and (LSev = svError) and
         (Tree.Source.Messages[LIdx].Kind <> mkFatal) then
        Continue;
      Tree.Source.Files[LFile].OffsetToLineCol(
        Tree.Source.Messages[LIdx].Start, LLine, LCol);
      AddDiag(MakeWarnDiag(LCode, LCode + ' ' + Tree.Source.Messages[LIdx].Text,
        LSev, NIL_NODE, LFile, LLine, LCol));
    end;
  // What the hints / warnings directives leave behind (1.3.4, 1.3.6), for
  // the same hosts: E1030 for one dcc refuses - an error whatever the
  // settings -, W1079 where a file ends with a {$PUSHOPT} open - on the line
  // after its last, under the state at its end, naming the line of the
  // innermost one.
  LMainRow := False;
  if ReportOptions <> [] then
    for LIdx := 0 to High(Tree.Source.Rejects) do
    begin
      LFile := Tree.Source.Rejects[LIdx].FileId;
      if (LFile < 0) or (LFile > High(Tree.Source.Files)) or
         (Tree.Source.Rejects[LIdx].MsgSeq > LFatal) then
        Continue;
      if Tree.Source.Rejects[LIdx].Number <> 1079 then
      begin
        if Unread(LFile, Tree.Source.Rejects[LIdx].Start) then
          Continue;
        Tree.Source.Files[LFile].OffsetToLineCol(
          Tree.Source.Rejects[LIdx].Start, LLine, LCol);
        if Tree.Source.Rejects[LIdx].Number = 2052 then
          AddDiag(MakeDiag('E2052', 'E2052 Unterminated string', NIL_NODE,
            LFile, LLine, LCol))
        else
          AddDiag(MakeDiag('E1030', Format('E1030 Invalid compiler ' +
            'directive: ''%s''', [Tree.Source.Rejects[LIdx].Text]), NIL_NODE,
            LFile, LLine, LCol));
        Continue;
      end;
      // The main file's row is the replay's, below.
      if LFile = 0 then
      begin
        LMainRow := True;
        Continue;
      end;
      if not (roWarnings in ReportOptions) or Unread(LFile, 0) or
         (Tree.Source.Rejects[LIdx].PushFile < 0) or
         (Tree.Source.Rejects[LIdx].PushFile > High(Tree.Source.Files)) or
         not ReportsAfter(Tree.Source.Rejects[LIdx].WarnSeq, 'W1079', LSev) then
        Continue;
      LPushFile := Tree.Source.Rejects[LIdx].PushFile;
      LPushStart := Tree.Source.Rejects[LIdx].PushStart;
      Tree.Source.Files[LPushFile].OffsetToLineCol(LPushStart, LAfterEnd, LCol);
      Tree.Source.Files[LFile].OffsetToLineCol(
        Length(Tree.Source.Files[LFile].Source), LLine, LCol);
      AddDiag(MakeWarnDiag('W1079', Format('W1079 Previous {$PUSHOPT} on ' +
        'line %d not restored', [LAfterEnd]), LSev, NIL_NODE, LFile, LLine,
        1));
    end;
  // The unit's own W1079: the innermost {$PUSHOPT} open at its end, of the
  // directives dcc read - a {$PUSHOPT} or a {$POPOPT} after the final
  // `end.` is not one (`{$PUSHOPT} begin end. {$POPOPT}` warns), and the
  // state is the one before the first directive not read. Replayed from
  // OptionRefs when the preprocessor saw one open, or when a {$POPOPT} it
  // took stands in the text not read.
  if not (roWarnings in ReportOptions) or (LFatal < MaxInt) then
    Exit;
  LTailPop := False;
  if not LMainRow then
    for LIdx := High(Tree.Source.OptionRefs) downto 0 do
      if (Tree.Source.OptionRefs[LIdx].Kind = orPop) and
         Unread(Tree.Source.OptionRefs[LIdx].FileId,
           Tree.Source.OptionRefs[LIdx].Start) then
      begin
        LTailPop := True;
        Break;
      end;
  if not LMainRow and not LTailPop then
    Exit;
  LOpenCount := 0;
  for LIdx := 0 to High(Tree.Source.OptionRefs) do
    if (Tree.Source.OptionRefs[LIdx].Kind <> orSet) and
       not Unread(Tree.Source.OptionRefs[LIdx].FileId,
         Tree.Source.OptionRefs[LIdx].Start) then
      if Tree.Source.OptionRefs[LIdx].Kind = orPush then
      begin
        if LOpenCount = Length(LOpen) then
          SetLength(LOpen, LOpenCount + 8);
        LOpen[LOpenCount] := TPair<Integer, Integer>.Create(
          Tree.Source.OptionRefs[LIdx].FileId,
          Tree.Source.OptionRefs[LIdx].Start);
        Inc(LOpenCount);
      end
      else if LOpenCount > 0 then
        Dec(LOpenCount);
  if LOpenCount = 0 then
    Exit;
  LPushFile := LOpen[LOpenCount - 1].Key;
  LPushStart := LOpen[LOpenCount - 1].Value;
  if (LPushFile < 0) or (LPushFile > High(Tree.Source.Files)) then
    Exit;
  LSeq := Length(Tree.Source.WarnRefs);
  while (LSeq > 0) and Unread(Tree.Source.WarnRefs[LSeq - 1].FileId,
          Tree.Source.WarnRefs[LSeq - 1].Start) do
    Dec(LSeq);
  if not ReportsAfter(LSeq, 'W1079', LSev) then
    Exit;
  Tree.Source.Files[LPushFile].OffsetToLineCol(LPushStart, LAfterEnd, LCol);
  Tree.Source.Files[0].OffsetToLineCol(Length(Tree.Source.Files[0].Source),
    LLine, LCol);
  // dcc counts the main file's end one line further than an include's.
  AddDiag(MakeWarnDiag('W1079', Format('W1079 Previous {$PUSHOPT} on ' +
    'line %d not restored', [LAfterEnd]), LSev, NIL_NODE, 0, LLine + 1, 1));
end;

// The directive word of a preprocessor row's token - `$ENDIF` for
// `{$ENDIF}` or `(*$ENDIF*)` - the way dcc's E1030 quotes it.
function TPasSemaModel.DirectiveWord(const ADiag: TPasPPDiagnostic): string;
var
  LSrc: string;
  LIdx, LEnd: Integer;
begin
  LSrc := Tree.Source.Files[ADiag.FileId].Source;
  LIdx := ADiag.Start + 1;   // 1-based
  while (LIdx <= Length(LSrc)) and CharInSet(LSrc[LIdx], ['{', '(', '*']) do
    Inc(LIdx);
  LEnd := LIdx;
  if (LEnd <= Length(LSrc)) and (LSrc[LEnd] = '$') then
    Inc(LEnd);
  while (LEnd <= Length(LSrc)) and
        CharInSet(LSrc[LEnd], ['A'..'Z', 'a'..'z']) do
    Inc(LEnd);
  Result := UpperCase(Copy(LSrc, LIdx, LEnd - LIdx));
end;

// Offset in the main file just past the final `end.` - the root ends on the
// token after that `.` (docs/tree-contract.md: the end sentinel, or the text
// dcc ignores) - or -1 when the parse never reached it.
function TPasSemaModel.AfterFinalEnd: Integer;
var
  LLast: Integer;
  LVis: TPasVisibleToken;
  LTok: TPasToken;
begin
  Result := -1;
  if (Length(Tree.Nodes) = 0) or (Length(Tree.Source.Visible) = 0) then
    Exit;
  LLast := Tree.Nodes[0].LastToken - 1;   // the `.`
  if (LLast < 1) or (LLast > High(Tree.Source.Visible)) then
    Exit;
  LVis := Tree.Source.Visible[LLast];
  if (LVis.FileId <> 0) or not Tree.Source.VisibleTextEquals(LLast, '.') or
     not Tree.Source.VisibleTextEquals(LLast - 1, 'end') then
    Exit;
  LTok := Tree.Source.Files[0].Tokens[LVis.TokenIndex];
  Result := LTok.Start + LTok.Len;
end;

// Where dcc's W1011 for the text after the final `end.` stands - an offset
// in file AFile - or -1 when there is none to report. dcc64 37.0 (1.1.1):
// spaces, control characters and `//` comments are not text; anything else
// is - a `{...}` or `(*...*)` comment, a directive, a word - and the warning
// sits on the line where that first element ENDS: a comment's closer (the
// end of the file when it has none), the start of anything else. An `end.`
// an include supplies is followed by the rest of that include, then by the
// includer's text after the `{$I}` (dcc64 37.0: `{$I wend.inc}` holding
// `begin end.`, then `foo` in the program, warns on the program's line).
function TPasSemaModel.TextAfterFinalEnd(out AFile: Integer): Integer;

  function TextFrom(const ASrc: string; AFrom: Integer): Integer;
  var
    LIdx, LLen: Integer;
  begin
    Result := -1;
    LLen := Length(ASrc);
    LIdx := AFrom + 1;   // 1-based
    while LIdx <= LLen do
      if ASrc[LIdx] <= ' ' then
        Inc(LIdx)
      else if (ASrc[LIdx] = '/') and (LIdx < LLen) and (ASrc[LIdx + 1] = '/') then
        while (LIdx <= LLen) and not CharInSet(ASrc[LIdx], [#10, #13]) do
          Inc(LIdx)
      else
        Break;
    if LIdx > LLen then
      Exit;
    if ASrc[LIdx] = '{' then
      LIdx := Pos('}', ASrc, LIdx)
    else if (ASrc[LIdx] = '(') and (LIdx < LLen) and (ASrc[LIdx + 1] = '*') then
      LIdx := Pos('*)', ASrc, LIdx + 2);
    if LIdx = 0 then
      Result := LLen   // unclosed: the end of the file
    else
      Result := LIdx - 1;
  end;

var
  LLast, LOff: Integer;
  LVis: TPasVisibleToken;
  LTok: TPasToken;
begin
  Result := -1;
  AFile := 0;
  if (Length(Tree.Nodes) = 0) or (Length(Tree.Source.Visible) = 0) then
    Exit;
  LLast := Tree.Nodes[0].LastToken - 1;   // the `.`
  if (LLast < 1) or (LLast > High(Tree.Source.Visible)) or
     not Tree.Source.VisibleTextEquals(LLast, '.') or
     not Tree.Source.VisibleTextEquals(LLast - 1, 'end') then
    Exit;
  LVis := Tree.Source.Visible[LLast];
  AFile := LVis.FileId;
  LTok := Tree.Source.Files[AFile].Tokens[LVis.TokenIndex];
  LOff := LTok.Start + LTok.Len;
  Result := TextFrom(Tree.Source.Files[AFile].Source, LOff);
  if (Result >= 0) or (AFile = 0) then
    Exit;
  // Behind the include that held the `end.` its includer is read as
  // source again - a directive there is a directive, a comment a comment -
  // and the text is the first token it gives (dcc 37.0: warnbreadth m5_a23,
  // m5_a24).
  if LLast + 1 < High(Tree.Source.Visible) then
  begin
    LVis := Tree.Source.Visible[LLast + 1];
    AFile := LVis.FileId;
    Result := Tree.Source.Files[AFile].Tokens[LVis.TokenIndex].Start;
  end;
end;

procedure TPasSemaModel.DropHiddenE2289;
var
  LIdx, LOther, LKept: Integer;
  LAny, LHidden: Boolean;
begin
  if GSemaAllE2289 then
    Exit;
  LAny := False;
  for LIdx := 0 to FDiagCount - 1 do
    if Diags[LIdx].Code = 'E2289' then
    begin
      LAny := True;
      Break;
    end;
  if not LAny then
    Exit;
  LKept := 0;
  for LIdx := 0 to FDiagCount - 1 do
  begin
    LHidden := False;
    if Diags[LIdx].Code = 'E2289' then
      for LOther := 0 to FDiagCount - 1 do
        if (LOther <> LIdx) and (Diags[LOther].Code <> '') and
           CharInSet(Diags[LOther].Code[1], ['E', 'F']) and
           (Diags[LOther].FileId = Diags[LIdx].FileId) and
           ((Diags[LOther].Line < Diags[LIdx].Line) or
            ((Diags[LOther].Line = Diags[LIdx].Line) and
             ((Diags[LOther].Code <> 'E2289') or
              (Diags[LOther].Col < Diags[LIdx].Col) or
              ((Diags[LOther].Col = Diags[LIdx].Col) and
               (LOther < LIdx))))) then
        begin
          LHidden := True;
          Break;
        end;
    if not LHidden then
    begin
      if LKept <> LIdx then
        Diags[LKept] := Diags[LIdx];
      Inc(LKept);
    end;
  end;
  FDiagCount := LKept;
end;

procedure TPasSemaModel.DropHiddenE2066;
var
  LIdx, LOther, LKept, LUp: Integer;
  LAny, LHidden: Boolean;

  // Does the row ADiag (no node: a syntax or lexical one) stand at or after
  // the first token of the construct ANode?
  function InConstruct(ANode: Integer; const ADiag: TSemaDiag): Boolean;
  var
    LTok, LLine, LCol, LCh: Integer;
    LVis: TPasVisibleToken;
  begin
    Result := False;
    if (ANode < 0) or (ANode > High(Tree.Nodes)) then
      Exit;
    LTok := Tree.Nodes[ANode].FirstToken;
    LCh := Tree.Nodes[ANode].FirstChild;
    while (LCh >= 0) and (LCh <= High(Tree.Nodes)) do
    begin
      if (Tree.Nodes[LCh].FirstToken >= 0) and
         (Tree.Nodes[LCh].FirstToken < LTok) then
        LTok := Tree.Nodes[LCh].FirstToken;
      LCh := Tree.Nodes[LCh].FirstChild;
    end;
    if (LTok < 0) or (LTok > High(Tree.Source.Visible)) then
      Exit;
    LVis := Tree.Source.Visible[LTok];
    if LVis.FileId <> ADiag.FileId then
      Exit;
    Tree.Source.Files[LVis.FileId].OffsetToLineCol(
      Tree.Source.Files[LVis.FileId].Tokens[LVis.TokenIndex].Start, LLine,
      LCol);
    Result := (ADiag.Line > LLine) or
      ((ADiag.Line = LLine) and (ADiag.Col >= LCol));
  end;

begin
  LAny := False;
  for LIdx := 0 to FDiagCount - 1 do
    if (Diags[LIdx].Code = 'E2066') and (Diags[LIdx].DeclNode <> NIL_NODE) then
    begin
      LAny := True;
      Break;
    end;
  if not LAny then
    Exit;
  LKept := 0;
  for LIdx := 0 to FDiagCount - 1 do
  begin
    LHidden := False;
    if (Diags[LIdx].Code = 'E2066') and (Diags[LIdx].DeclNode <> NIL_NODE) then
      for LOther := 0 to FDiagCount - 1 do
        // An illegal character ends nothing: dcc reads on as if it were not
        // there (B.1). Nor does an unterminated string: it is a whole literal
        // up to its line's end, so `S := 'abc` with `def;` on the next line
        // is the E2052 and the E2066 at `def` (B.6.1).
        if (Diags[LOther].DeclNode = NIL_NODE) and
           (Diags[LOther].Severity = svError) and
           (Diags[LOther].Code <> 'E2038') and
           (Diags[LOther].Code <> 'E2052') and
           (Diags[LOther].FileId = Diags[LIdx].FileId) and
           ((Diags[LOther].Line < Diags[LIdx].Line) or
            ((Diags[LOther].Line = Diags[LIdx].Line) and
             (Diags[LOther].Col <= Diags[LIdx].Col))) and
           InConstruct(Diags[LIdx].DeclNode, Diags[LOther]) then
        begin
          LHidden := True;
          Break;
        end
        else if (Diags[LOther].Code = 'E2003') and
           (Diags[LOther].DeclNode <> NIL_NODE) and
           (Diags[LOther].FileId = Diags[LIdx].FileId) and
           ((Diags[LOther].Line < Diags[LIdx].Line) or
            ((Diags[LOther].Line = Diags[LIdx].Line) and
             (Diags[LOther].Col < Diags[LIdx].Col))) then
        begin
          LUp := Diags[LOther].DeclNode;
          while (LUp >= 0) and (LUp < Length(Tree.Nodes)) and
                (LUp <> Diags[LIdx].DeclNode) do
            LUp := Tree.Nodes[LUp].Parent;
          if LUp >= Length(Tree.Nodes) then
            LUp := NIL_NODE;
          if LUp <> NIL_NODE then
          begin
            LHidden := True;
            Break;
          end;
        end;
    if not LHidden then
    begin
      if LKept <> LIdx then
        Diags[LKept] := Diags[LIdx];
      Inc(LKept);
    end;
  end;
  FDiagCount := LKept;
end;

procedure TPasSemaModel.DropHiddenE2029;
var
  LIdx, LOther, LKept: Integer;
  LAny, LHidden: Boolean;
begin
  LAny := False;
  for LIdx := 0 to FDiagCount - 1 do
    if (Diags[LIdx].Code = 'E2192') or (Diags[LIdx].Code = 'E2034') then
    begin
      LAny := True;
      Break;
    end;
  if not LAny then
    Exit;
  LKept := 0;
  for LIdx := 0 to FDiagCount - 1 do
  begin
    LHidden := False;
    if (Diags[LIdx].Code = 'E2029') and (Diags[LIdx].DeclNode = NIL_NODE) then
      for LOther := 0 to FDiagCount - 1 do
        if ((Diags[LOther].Code = 'E2192') or (Diags[LOther].Code = 'E2034')) and
           (Diags[LOther].FileId = Diags[LIdx].FileId) and
           (Diags[LOther].Line = Diags[LIdx].Line) and
           (Diags[LOther].Col = Diags[LIdx].Col) then
        begin
          LHidden := True;
          Break;
        end;
    if not LHidden then
    begin
      if LKept <> LIdx then
        Diags[LKept] := Diags[LIdx];
      Inc(LKept);
    end;
  end;
  FDiagCount := LKept;
end;

procedure TPasSemaModel.TrimDiags;
var
  LTail: Integer;
begin
  // The rows from UnusedDiagStart on are hints and warnings, none of which
  // is dropped below: the mark follows the rows dropped before it.
  LTail := FDiagCount - UnusedDiagStart;
  DropHiddenE2066;
  DropHiddenE2029;
  DropHiddenE2289;
  if (LTail >= 0) and (LTail <= FDiagCount) then
    UnusedDiagStart := FDiagCount - LTail
  else
    UnusedDiagStart := FDiagCount;
  if Length(Diags) <> FDiagCount then
    SetLength(Diags, FDiagCount);
end;

function TPasSemaModel.HasDiagAt(ANode: Integer): Boolean;
begin
  // A node that never carried a row: no scan (FDiagNodeBits).
  if (ANode >= 0) and (((ANode shr 6) >= Length(FDiagNodeBits)) or
     (FDiagNodeBits[ANode shr 6] and (UInt64(1) shl (ANode and 63)) = 0)) then
    Exit(False);
  for var LIdx := 0 to FDiagCount - 1 do
    if Diags[LIdx].DeclNode = ANode then
      Exit(True);
  Result := False;
end;

function TPasSemaModel.WithListedUnopened(AWith: Integer): Boolean;
begin
  for var LListed in WithUnopened do
    if LListed = AWith then
      Exit(True);
  Result := False;
end;

procedure TPasSemaModel.ReopenWith(AWith: Integer);
var
  LBody, LIdx, LOut, LTo: Integer;
  LKeep: TArray<Integer>;

  function InBody(ANode: Integer): Boolean;
  begin
    while (ANode <> NIL_NODE) and (ANode >= 0) and
          (ANode <= High(Tree.Nodes)) do
    begin
      if ANode = LBody then
        Exit(True);
      ANode := Tree.Nodes[ANode].Parent;
    end;
    Result := False;
  end;

begin
  LBody := Tree.WithBody(AWith);
  if LBody = NIL_NODE then
    Exit;
  WithUnopened := WithUnopened + [AWith];
  SealWithUnopened;
  LOut := TyperDiagFrom;
  LTo := TyperDiagTo;
  for LIdx := TyperDiagFrom to FDiagCount - 1 do
    if (LIdx >= LTo) or not InBody(Diags[LIdx].DeclNode) then
    begin
      Diags[LOut] := Diags[LIdx];
      Inc(LOut);
    end
    else
      Dec(TyperDiagTo);
  for LIdx := LOut to FDiagCount - 1 do
    Diags[LIdx] := Default(TSemaDiag);
  FDiagCount := LOut;
  LKeep := nil;
  for LIdx in PastStructRecheck do
    if not InBody(LIdx) then
      LKeep := LKeep + [LIdx];
  PastStructRecheck := LKeep;
end;

end.
