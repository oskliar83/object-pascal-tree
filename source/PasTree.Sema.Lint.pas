unit PasTree.Sema.Lint;

{ Unused `uses` entries: a unit listed in a unit's `uses` none of whose names
  the unit uses - removing it shortens every build of the importer.

  A name counts for the unit listing it when dcc needs that unit in scope to
  bind it: a unit-level declaration of its interface, an enum value, a
  helper's member. A member reached through a value or a type (`List.Add`,
  `TFoo.Create`) does not: dcc finds members wherever the type came from, and
  the type named is the use. So do the qualifier of `Unit.Name`, the unit's
  form file naming a class or a module the listed unit declares - or an
  ANCESTOR of a component class it names, or a component of a form it
  inherits - each a unit the IDE's designer puts back into `uses` on the
  next save (0.93.3, 0.93.4; DesignerUnits), a name bound
  through an alias of another unit (`TModalResult` of Vcl.Controls is
  System.UITypes'), a name of the interface PasTree bound to a unit of the
  implementation `uses`, and a unit an inline routine the unit calls needs
  for its expansion (InlineDeps).

  What the index cannot see is said on the entry (Doubts) rather than decided:
  a name bound to nothing that the unit declares, a branch not compiled here
  naming it, a routine called here that the unit declares too (dcc picks
  among every unit's overloads), and - since a unit can be in `uses` for what
  its initialization does, registering a class or a graphic format - the
  initialization a removal leaves out of the program: the units no other path
  of the program reaches any more, those with initialization or finalization
  code or a resource named.

  One analysis, one configuration: an entry used only in a branch the
  analysis does not compile is reported (with the doubt that names it). The
  same rule is pastree-mcp's `lint unused-uses`, which weighs every analysis
  of a group. }

interface

uses
  System.Generics.Collections,
  PasTree.Sema.Model,
  PasTree.Sema.Project,
  PasTree.Sema.Nav;

type
  TPasUnusedUse = record
    Hit: TPasRefHit;          // the entry's name in its `uses` clause
    UnitName: string;         // as written
    InInterface: Boolean;
    // Why removing it may be wrong, one sentence each; empty when nothing
    // the index sees speaks against the removal.
    Doubts: TArray<string>;
    // loAfterRows: the unused declarations (FindUnusedSymbols' rows) every
    // use of the unit sits in, by name - the entry goes with them, never
    // alone (removed first, they no longer compile). Empty for an entry
    // nothing uses.
    By: TArray<string>;
  end;

  { loHideGlobalInit: leave out what a removal would cost a unit's
    initialization that reaches OUTSIDE the unit - an unused entry naming
    such a unit (even one the program reaches another way), or whose
    removal leaves one out of the program, a unit nobody uses that
    has one (or is the only path to one). "Outside" is a routine or a
    variable of another unit, or a member of one's type named through the
    type (`RegisterClass`, `Application.Title := ...`,
    `TPicture.RegisterFileFormat`, `TProviders.Register(...)`), named in the
    initialization or in a routine of the unit it calls; a constructor, a
    type, a constant or a member reached through the unit's own variable
    (`FList := TList.Create`, `FList.Add`) stays inside. Such a unit is in
    `uses` for what it registers, which no index of names can see, so a host
    acting on the rows (removing them) is better off not offered it at all.
    Without the option those rows come with a doubt, as before.

    loTogether: FindUnusedUses weighs its rows as a host acting on them
    removes them - all together (WeighRemovedTogether). Each entry may be
    safe alone while all of them are not: a unit with initialization,
    finalization or a resource that several unused entries reach leaves the
    program with the last of them. Such a row - one whose importer the
    program still reaches while its unit it no longer does - gets the doubt
    "removed together with the other unused entries no doubt holds back, it
    leaves X out of P", and the rows are weighed again without it until
    nothing more is lost. A host that removes every row with no doubt
    (Remove All) wants it. A row with By (loAfterRows) is not removed alone:
    it is weighed as kept.

    loAfterRows: FindUnusedUses also reports the entries a unit needs only
    in its own unused declarations - FindUnusedSymbols' rows over the same
    units (and the members of row types it leaves out), the fixed point of
    rows made by rows. An entry every use of which sits in such rows - in a
    row's declaration, its body, a member or a method body of a row type -
    is a row with By naming them: removed with them it is missed by nothing.
    A use the index cannot place in a row (a form file naming the unit, a
    write of an only-assigned field, which stays in live code until the
    field goes) keeps the entry. The entry gets the doubts of an unused one
    and, for each row of By that has a doubt, "X, which needs it, has a
    doubt - ...". It costs the declaration search (FindUnusedSymbols): off
    by default. }
  TPasLintOption = (loHideGlobalInit, loTogether, loAfterRows);
  TPasLintOptions = set of TPasLintOption;

  { loTogether weighs as removed every row no doubt holds back. A host that
    removes fewer says which rows it keeps: True keeps ARow, weighed as
    staying like a row with a doubt. pastree-lsp's group mode (0.92.0)
    removes only the entries every program of the group finds unused, and
    weighs each program with that set. }
  TPasUnusedUseKept = reference to function(const ARow: TPasUnusedUse): Boolean;

  TPasUnreferencedUnit = record
    Hit: TPasRefHit;          // the unit's name in its own header
    UnitName: string;
    // Who lists it, by file name: 'Main.pas (no name of it used)',
    // 'Project.dpr (no name of it used)', 'Old.pas (itself unreferenced)'.
    // Empty when nothing does (a directory analysis).
    ListedBy: TArray<string>;
    Doubts: TArray<string>;   // as TPasUnusedUse's
  end;

// The units AMids no other unit really uses: what the program would no
// longer reach once every unused `uses` entry is gone - its own included,
// where the IDE lists every unit of a project. An entry with a doubt (a
// dead branch naming the unit, a name bound to nothing) is kept as a use.
// Without a program in the analysis (a directory), the units no other unit
// lists and uses. A unit with initialization or
// finalization code or a resource carries a doubt: it may be listed for
// what that registers. Sorted by unit name (ListedBy too). AOptions: see
// TPasLintOption.
function FindUnreferencedUnits(ANav: TPasNavigator;
  const AMids: TArray<Integer>;
  AOptions: TPasLintOptions = []): TArray<TPasUnreferencedUnit>;

// The unused `uses` entries of the units AMids of ANav's project, sorted by
// the listing file's name (its path breaking a tie), then by the unused
// unit's name. A program, a library or a package is skipped: its
// `uses` is its contents. An entry whose unit did not resolve is not judged.
// The navigator pairs an inline routine's declaration with its body.
// AOptions: see TPasLintOption.
function FindUnusedUses(ANav: TPasNavigator;
  const AMids: TArray<Integer>;
  AOptions: TPasLintOptions = []): TArray<TPasUnusedUse>; overload;

{ ---- Removed together ----

  The unused `uses` entries no doubt holds back are removed together by
  whoever acts on them, and each may be safe alone while all of them are
  not: a unit with an effect (initialization, finalization, a resource)
  reached by several of the removed edges leaves the program with the last
  of them. On a 4,000-unit group removing them all left 13 units out of the
  main program, one registering a graphic format with TPicture. Each removed
  edge whose importer the program still reaches and whose unit it no longer
  does is such a last path: its row is held back, and the check runs again
  without it until nothing more is lost. Moved here from pastree-mcp's
  `lint` (0.202.0), so both hosts weigh it alike.

  The graph is the host's: FindUnusedUses with loTogether weighs its rows in
  its own analysis; pastree-mcp weighs the rows of every analysis of a
  group, each program also in the graph without the `uses` entries its own
  defines may not compile (Worlds), with its own reading of a light unit. }
type
  { One analysis' `uses` graph as WeighRemovedTogether walks it. Model ids
    are the analysis' (TPasSemaProject); an edge is From shl 32 or Target. }
  TPasUsesGraph = class abstract
  public
    // The programs a removal is weighed for.
    function Roots: TArray<Integer>; virtual; abstract;
    // The graphs ARoot is weighed in: nil (every edge), and any edge set left
    // out as well (a program built with other defines). [nil] by default.
    function Worlds(ARoot: Integer): TArray<TDictionary<Int64, Boolean>>;
      virtual;
    // What ARoot reaches, the edges of AAlso (nil: none) left out.
    function FullReach(ARoot: Integer;
      AAlso: TDictionary<Int64, Boolean>): TArray<Boolean>; virtual; abstract;
    // The same with every edge of ASkip left out too.
    function ReachWithout(ARoot: Integer; ASkip: TDictionary<Int64, Integer>;
      AAlso: TDictionary<Int64, Boolean>): TArray<Boolean>; virtual; abstract;
    // What linking AMid into a program does by itself, '' for nothing.
    function LinkEffect(AMid: Integer): string; virtual; abstract;
    // Light mode: the units of ALost a full closure may still reach after the
    // removal (through units nobody loaded); nil when none.
    function KeptPastLoaded(const ALess,
      ALost: TArray<Boolean>): TArray<Boolean>; virtual; abstract;
    // The units with an effect AStart reaches through the units in ALost,
    // 'Name (initialization)'.
    function EffectsFrom(AStart: Integer;
      const ALost: TArray<Boolean>): TArray<string>; virtual; abstract;
    // The name a row says a program by.
    function ProgramName(ARoot: Integer): string; virtual; abstract;
  end;

  TPasTogetherEdge = record
    Graph: Integer;           // index into AGraphs
    From, Target: Integer;    // the `uses` edge, model ids of that graph
  end;

  TPasTogetherRow = record
    // The edge the entry is in each graph holding its unit.
    Edges: TArray<TPasTogetherEdge>;
    // In: kept, not removed (a doubt holds it back, or not an unused entry
    // at all). Out: also the rows this check holds back.
    Held: Boolean;
    // Out: what removing it with the others leaves out - the units
    // ('Name (initialization)') and the programs; nil when nothing.
    Units, Programs: TArray<string>;
  end;

// Weighs ARows' removal together in every graph of AGraphs, to the fixed
// point: a row not held whose edge is the last path of a program to a unit
// with an effect is held, its Units and Programs say what it would leave
// out. A row held on entry is never weighed as removed.
procedure WeighRemovedTogether(const AGraphs: TArray<TPasUsesGraph>;
  var ARows: TArray<TPasTogetherRow>);

{ LIGHT MODE (TPasSemaProject.LightPaths). TPasWorkspace.FindUnusedUses /
  FindUnreferencedUnits (PasTree.Sema.Workspace) make the lint exact
  without the host's help; LintPromotions stays for hosts not moved yet.
  The lint reads what a light unit
  never had analyzed - an inline routine's body (InlineDeps), its
  initialization (the link effects, loHideGlobalInit's test), the units its
  implementation `uses` brings in (reach) - and answers those on the safe
  side: a doubt on the row naming the unit ("the expansion of an inline
  routine of X ... is not known", "removing it leaves X out of P, analyzed
  interface-only ..."), a light unit's initialization counted as global
  under loHideGlobalInit. A unit kept, never one a removal needs called
  unused. LintPromotions is the preparation step that makes the lint exact
  instead: the light units the same lint over AMids (both reports, AOptions)
  had to treat as unknown, as file paths, sorted. The host promotes them
  (TPasSemaProject.PromoteUnit) and asks again until the answer is empty -
  a promotion loads the unit's implementation-only units light, which may
  be needed in turn - recreates its navigator, then lints. A promotion
  refused leaves its unit's doubts on the rows. The lint itself stays
  read-only. }
function LintPromotions(ANav: TPasNavigator; const AMids: TArray<Integer>;
  AOptions: TPasLintOptions = []): TArray<string>;

{ LintPromotions as the uses lint's DEMAND (TPasNavigator's light-mode
  family, docs/library-light-mode.md): the same light units, for
  TPasSemaProject.EnsureFull / PasEnsureDemand - which promote them in one
  batch, take in what their implementations import and ask again until
  nothing is left - and, as LoadOnly, the not-loaded imports of light units
  through which a full closure may still reach a unit a removal seems to
  leave out (a library body reaching it, 0.123.0): taken in light, the
  next round reads that far. Empty, at no cost, when no unit is light. Both
  reports set ANav.NotSearched: the light units their answer had to treat
  as unknown, and those imports (0 after the demand is met). }
function DemandLint(ANav: TPasNavigator; const AMids: TArray<Integer>;
  AOptions: TPasLintOptions = []): TPasDemand;

{ ---- Unused declarations ----

  A declaration of the units asked about that nothing in the analysis uses:
  no reference by name (FindReferences' rule - a property counts the
  references of its redeclaration chain, so a descendant's `property X;`
  keeps the ancestor's), no bare `inherited;` running it, no form file
  naming it (a frame's class placed on a form; a handler `OnClick = M` or a
  component `object X: TC` of the class's form, TPasFormBinder's rules),
  and for a class or record helper, which applies without being named, no
  member of it used. Kinds weighed: types,
  routines (nested ones too), unit and class variables and constants,
  fields, properties, an interface's methods and properties (reached by
  name only, but by late binding: a dispinterface's are not weighed, an
  IDispatch, IInvokable or COM-shaped one's get a doubt - IfaceDoubt). A
  routine's parameters and locals have a rule of their own (WeighValue;
  CheckUnusedSymbols, and FindUnusedSymbols with AOptions).

  A declaration every use of which sits in rows - in their bodies, their
  declarations (a property's `read GetX`, a field's type), or its own body
  (recursion) - is a row too (uhOnlyByUnused, By naming them): removed
  with them it is missed by nothing. A field or a unit or class variable
  whose every other use is the target of a plain `:=` (`FX := ...`,
  `Self.FX := ...`) is a row (uhOnlyWritten, Writes listing the
  assignments): nothing reads what it holds, and the assignments go with
  it - not an `absolute` one (a write of it writes another), not a
  record's field (the record is read whole). Both are
  decided together, to a fixed point (a type used only by a field only
  written is one; two routines calling only each other are two), over the
  declarations weighed - a use in one not weighed (another unit's in
  CheckUnusedSymbols, a virtual method) keeps it. A bare `inherited;` is
  a use placed in the routine it is written in: a static method only a
  dead descendant's hiding method runs that way is a row. A use the index
  cannot place (an include file, a form file binding it) keeps it, and a
  declaration bound more than 16 times is taken as used unsearched. Doubts
  of their own: an assignment whose value code computes - a call, a
  property (removing it drops that), an interface reference held (it
  keeps the object alive), a row using it that has a doubt - down the
  whole chain of rows made by rows, the doubted row it goes back to named.

  What is reached other than by name is not weighed, and counted
  (TPasUnusedSkip): published members, which form files and RTTI find by
  name - in a class that streams (a TPersistent descendant) the unnamed
  first section too; virtual, dynamic, abstract, override and message
  methods, run through dispatch; a dispinterface's members; a class's
  method that a library interface its class, an ancestor or a descendant
  lists names (dcc pairs them by name; a method reference type in the list
  names Invoke) - one only own interfaces name is used by them, a row made
  by them when they all are rows; operators; class constructors and destructors; the constructors
  of a TCustomAttribute descendant, which `[Name(...)]` calls; the for-in
  protocol (GetEnumerator, MoveNext, Current); generated units (`_TLB`, the
  IDE's import headers); a unit that replaces a library unit of the same
  name (a patched Vcl.Menus: a unit found under ANav.LibraryPaths or the
  installed $(BDS)\source by that name, at another path) - the library's
  .dcu files were compiled against the original interface, so removing
  anything from it breaks units the analysis does not see (F2051, F2613);
  the interface `procedure Register;` of a unit a package (.dpk) of the
  analysis contains, which the IDE calls when it loads the package; a
  library's exported declaration (TPasUnusedLibrary: by default the
  interface of a unit a package of the analysis contains), which a program
  outside the analysis may use - what it uses stays used with it, and what
  only the unit itself can name (its implementation section, a private
  member) is weighed. A false "unused" costs a deleted declaration that
  was in use, so the exceptions are the rule. A reference hit that cannot
  be mapped back to what it binds (an include file) keeps every candidate of
  its name.

  What the index cannot settle is a doubt on the row: the name written in a
  branch this configuration does not compile, or - a type - as a whole
  string literal (FindClass('TFoo'); a member only as 'TFoo.Bar': a member
  RTTI finds by name is published), in the project's own files (not under
  ANav.LibraryPaths) - for a member named like a library type's member
  (Count, Create) only written qualified ('TFoo.Count'); a record's field,
  whose record (with no managed field) may be read or written whole; another overload of the name in use (a call bound to it
  may run this one under dcc's rules); the name declared at unit level by
  another unit too (the `uses` order decides which one a unit binds); the
  name written where the analysis bound nothing (what dcc binds there is
  not known). Each
  of the last two is a binding of the index's that dcc made otherwise on a
  4,000-unit group. A helper none of whose members is used, and each such
  member: a call the index bound to the helped type's own member may run
  the helper's (27 of 27 such helpers were in use on a 4,000-unit group). A
  member of a class's unnamed first section whose ancestry the index could
  not follow to TPersistent, in a unit with a form file: published if the
  class streams, and the form may bind it by name at run time. One
  analysis, one configuration: pastree-mcp's `lint unused-symbol` keeps a
  row only when every analysis of a group holding the unit finds it
  unused. }
type
  TPasUnusedSkip = (usPublished, usDispatch, usInterface, usImplements,
    usOperator, usClassCtor, usAttribute, usForIn, usGenerated,
    usReplacesLibrary, usPackageRegister, usSignature, usExported);
  TPasUnusedSkips = array[TPasUnusedSkip] of Integer;

  // Why a row is one (TPasUnusedSymbol.How).
  TPasUnusedHow = (
    uhUnused,        // nothing uses it
    uhOnlyByUnused,  // used only by rows (By) - or by itself: dead with them
    uhOnlyWritten);  // a field or variable only assigned (Writes), any other
                     // use by rows (By): nothing reads what it holds

  // One assignment of an only-assigned row (TPasUnusedSymbol.WriteSites):
  // the name written, by its file's full path and 1-based line and column,
  // and whether the value assigned is computed by code (a call, a property -
  // removing the assignment drops that).
  TPasUnusedWrite = record
    FileName: string;
    Line, Col: Integer;
    Computed: Boolean;
  end;

  TPasUnusedSymbol = record
    UnitId, Sym: Integer;     // the declaration, in ANav's project
    FileName: string;         // the file it is written in (an include too)
    Line, Col: Integer;       // 1-based: its name
    Name: string;             // qualified by the types it is declared in
    Kind: TSemaSymbolKind;
    Head: TPasRoutineHead;    // a routine's; rhNone else
    RecordField: Boolean;
    Doubts: TArray<string>;   // one sentence each; empty when none
    How: TPasUnusedHow;
    By: TArray<string>;       // the rows using it, qualified ('' for itself)
    Writes: TArray<string>;   // uhOnlyWritten: the assignments, 'File.pas:12'
    WriteSites: TArray<TPasUnusedWrite>;  // the same, placed (0.209.0)
  end;

  { The units of a library whose interface programs outside the analysis
    use - an application group links every unit it compiles into its own
    programs, a library's are linked into programs the analysis never sees
    (pastree-mcp and pastree-lsp call PasTree's TPasWorkspace, which no
    project of PasTree's own group does). A declaration another unit can
    name (spec 1.1.2: the interface section; 11.2.1: a member of a type
    declared there, at any depth of nesting, that is not `private` or
    `strict private` - a `protected` one a descendant in that program
    reaches) of such a unit is exported: used, not weighed (usExported) -
    a program the analysis does not see may call it, and what it uses stays
    used with it. Its parameters are not weighed either: the signature is
    its callers'. What another unit cannot name - the implementation
    section, a private member - is weighed as before. The default,
    Default(TPasUnusedLibrary), takes every unit a package (.dpk) of the
    analysis contains: a package is built to be loaded by programs the
    analysis does not compile. }
  TPasUnusedLibrary = record
    // Weigh a package's units as an application's: their interface is not
    // exported (a package only the group's own programs load).
    PackagesInternal: Boolean;
    // And these, by model id - the caller's marking (a library's source
    // directory whose host programs live elsewhere).
    Units: TArray<Integer>;
  end;

// The unused declarations of the units AMids, by file, line and column.
// ASkips counts what was not weighed (generated units: one per unit).
// A member of a structured type that is a row itself - a field, a method,
// a property, a nested type or constant, at any depth of nesting - is not a
// row: the type's row says it all, removing the type removes it. Unless
// every such type has a doubt and the member has none (with doubts hidden,
// it would be shown nowhere). It still counts for what it uses: a type used
// only by such a member stays a row made by rows, its By naming the member.
// AInRowTypes: the members left out so, a host's count.
function FindUnusedSymbols(ANav: TPasNavigator; const AMids: TArray<Integer>;
  out ASkips: TPasUnusedSkips): TArray<TPasUnusedSymbol>; overload;
function FindUnusedSymbols(ANav: TPasNavigator; const AMids: TArray<Integer>;
  out ASkips: TPasUnusedSkips;
  out AInRowTypes: TArray<TPasUnusedSymbol>): TArray<TPasUnusedSymbol>;
  overload;

// The same, with the parameters and locals AOptions asks for as rows too
// (Kind skParam, skVar, skConst, skType; Name the routine's and its own):
// see CheckUnusedSymbols for the rule. A parameter or local of a routine
// that is a row is not listed - it goes with it, and so does a member of a
// local type that is a row. A local only nested routines that are rows use
// is a row made by them (By). Off by default: a parameter is part of a
// signature. Locals are not left to dcc's hints: it has none for a constant
// or a type, none for a managed variable (a string, an interface, a dynamic
// array - initialized and finalized, so "used"), and none for one read only
// by a dead nested routine.
type
  TPasUnusedOption = (uoParams, uoLocals);
  TPasUnusedOptions = set of TPasUnusedOption;

function FindUnusedSymbols(ANav: TPasNavigator; const AMids: TArray<Integer>;
  AOptions: TPasUnusedOptions; out ASkips: TPasUnusedSkips;
  out AInRowTypes: TArray<TPasUnusedSymbol>): TArray<TPasUnusedSymbol>;
  overload;
// The same, with ALibrary's exported declarations (TPasUnusedLibrary) - the
// overloads above pass Default(TPasUnusedLibrary): a package's.
function FindUnusedSymbols(ANav: TPasNavigator; const AMids: TArray<Integer>;
  AOptions: TPasUnusedOptions; const ALibrary: TPasUnusedLibrary;
  out ASkips: TPasUnusedSkips;
  out AInRowTypes: TArray<TPasUnusedSymbol>): TArray<TPasUnusedSymbol>;
  overload;

// FindUnusedSymbols' demand in light mode: the references of the
// declarations it searches (DemandReferencesOfAll) - a library body may use
// an own declaration only there.
function DemandUnusedSymbols(ANav: TPasNavigator;
  const AMids: TArray<Integer>): TPasDemand;

type
  // The verdict on one declaration asked about (CheckUnusedSymbols).
  TPasUnusedVerdict = (
    uvUnused,       // a row: Row holds it, its doubts with it
    uvUsed,         // used by name, a bare inherited, a redeclaration or a form
    uvSkipped,      // reached another way, not weighed: Skip says how
    uvNotCovered,   // not a declaration the rule weighs: an enum value,
                    // a unit, a label, a procedural type's parameter
    uvNotFound);    // TPasWorkspace.CheckUnusedSymbols: the key is no
                    // declaration of this analysis
  TPasUnusedCheck = record
    Target: TPasExtRef;
    Verdict: TPasUnusedVerdict;
    Skip: TPasUnusedSkip;     // uvSkipped
    Row: TPasUnusedSymbol;    // uvUnused
  end;

// FindUnusedSymbols for the declarations ATargets alone, one verdict each in
// their order: "is this one dead?" without the rows of its whole unit. The
// same rule - the overloads beside a routine asked about are weighed too, so
// the doubt "another overload is used" means what it means in a whole run,
// and so are the declarations its uses sit in, and theirs, up to 4 rounds
// and 300 declarations: one used only by a dead property's getter is a row.
// A parameter or a local (skParam, a routine's skVar or skConst) is weighed
// by its own rule: unused when nothing reads it - only assigned, passed only
// into parameters nothing reads, or not named - and skipped (usSignature and
// the rest) where the routine's signature is not its own to change. See
// docs/editor-features.md sec. 15.2.
function CheckUnusedSymbols(ANav: TPasNavigator;
  const ATargets: TArray<TPasExtRef>): TArray<TPasUnusedCheck>; overload;
// The same, with ALibrary's exported declarations (uvSkipped, usExported).
function CheckUnusedSymbols(ANav: TPasNavigator;
  const ATargets: TArray<TPasExtRef>;
  const ALibrary: TPasUnusedLibrary): TArray<TPasUnusedCheck>; overload;

// CheckUnusedSymbols' demand in light mode.
function DemandCheckUnusedSymbols(ANav: TPasNavigator;
  const ATargets: TArray<TPasExtRef>): TPasDemand;

// FindUnusedUses with loAfterRows over the unused declarations ARows the
// caller already has - FindUnusedSymbols' rows of AMids AND its AInRowTypes
// (a method of a row class is placed by its own body): no search of its own.
function FindUnusedUses(ANav: TPasNavigator; const AMids: TArray<Integer>;
  AOptions: TPasLintOptions;
  const ARows: TArray<TPasUnusedSymbol>): TArray<TPasUnusedUse>; overload;

// The same with loTogether weighing only the rows AKept does not keep (nil:
// every row no doubt holds back, as above).
function FindUnusedUses(ANav: TPasNavigator; const AMids: TArray<Integer>;
  AOptions: TPasLintOptions; const ARows: TArray<TPasUnusedSymbol>;
  const AKept: TPasUnusedUseKept): TArray<TPasUnusedUse>; overload;

implementation

uses
  System.SysUtils,
  System.IOUtils,
  System.StrUtils,
  System.Math,
  System.Character,
  System.RegularExpressions,
  System.Generics.Defaults,
  System.Threading,
  PasTree.Types,
  PasTree.Preprocessor,
  PasTree.Ast,
  PasTree.Dfm;

const
  // Units, places or calls named in one doubt; past them, counted.
  MAX_NAMED = 3;

type
  TLintPlace = record
    FilePath: string;
    Line: Integer;
  end;

  TLintEntry = record
    Name: string;
    NameNode: Integer;
    UnitId, Sym: Integer;
    InInterface, Used: Boolean;
    // loAfterRows: used by a use outside the unit's unused declarations
    // (Live), and the rows the others sit in (TUsesLint.FDeadRows' indexes).
    Live: Boolean;
    ByRows: TArray<Integer>;
    Doubts: TArray<string>;
  end;

  // What is read more than once over the units checked: the interface names
  // A form file as DesignerUnits reads it: whether it is there and parses,
  // its root object's class, every class name it streams (folded).
  TLintFormInfo = record
    Valid: Boolean;
    RootClass: string;
    Classes: TArray<string>;
  end;

  // of the units they list, the uses graph, what each program reaches, which
  // units run code at start.
  TUsesLint = class
  private
    FNav: TPasNavigator;
    FProj: TPasSemaProject;
    // An inline routine (model shl 32 or symbol) -> the units its expansion
    // needs; nil while it is being computed (a recursive inline routine).
    FInline: TDictionary<Int64, TArray<Integer>>;
    // A property -> its accessors marked inline.
    FAccessors: TDictionary<Int64, TArray<Int64>>;
    FNames: TObjectDictionary<Integer, TDictionary<string, Integer>>;
    FEffect: TDictionary<Integer, string>;
    FReach: TDictionary<Integer, TArray<Boolean>>;
    FStart, FEdges: TArray<Integer>;
    FRoots: TArray<Integer>;
    FRows: TList<TPasUnusedUse>;
    // Each row's edge (FRows' order): the listing model shl 32 or the unit
    // listed - what loTogether weighs.
    FRowEdges: TList<Int64>;
    FDeadEdges: TDictionary<Int64, Boolean>;   // From shl 32 or Target
    FOptions: TPasLintOptions;
    // loTogether: the rows the host keeps besides the doubted ones; nil none.
    FKept: TPasUnusedUseKept;
    FGlobalInit: TDictionary<Integer, Boolean>;
    // Light mode: an inline routine -> the LIGHT units its expansion depends
    // on (a body there is not analyzed), and every light unit an answer had
    // to treat as unknown - what LintPromotions returns.
    FInlineLight: TDictionary<Int64, TArray<Integer>>;
    FLightNeeded: TDictionary<Integer, Boolean>;
    // Light mode, the reach past the loaded models (KeptPastLoaded): the
    // units nobody loaded, as nodes ModelCount + index, by lower path; each
    // node's `uses` targets, built on first walk; and the not-loaded imports
    // of loaded units a removal's answer needs taken in - LintPromotions'
    // LoadOnly.
    FNLNodes: TDictionary<string, Integer>;
    FNLPaths: TList<string>;
    FNLOut: TDictionary<Integer, TArray<Integer>>;
    FLoadNeeded: TDictionary<string, Boolean>;
    // DesignerUnits' form files by lower-cased path: every component class
    // of every form climbs its ancestry, and each level asked the disk for
    // two files and re-parsed the one it found - 12 of the lint's 13 s on a
    // 1,566-unit project.
    FForms: TDictionary<string, TLintFormInfo>;
    // CheckUnits' lock, shared by the lints of one parallel run (nil when
    // this lint runs alone): what writes outside the lint - a hydration,
    // the word index of the units nobody loaded - takes it.
    FLock: TObject;
    // A lint of CheckUnits' run shares its main lint's walk past the loaded
    // models (FNLNodes, FNLPaths, FNLOut - taken under FLock), not owning it.
    FNLShared: Boolean;
    // Hydrated's locks, one per model id modulo their count (nil alone).
    FStripes: TArray<TObject>;
    // ImplNodeOf's answers, and PastLoadedOut's and NLPath's of the shared
    // walk: read without the lock.
    FImplNodes: TDictionary<Int64, Integer>;
    FNLOutMemo: TDictionary<Integer, TArray<Integer>>;
    FNLPathMemo: TDictionary<Integer, string>;
    // LinkEffect's answers of the whole run (CheckUnits: the main lint's
    // FEffect, under FLock), beside this lint's own.
    FSharedEffect: TDictionary<Integer, string>;
    // loAfterRows: the nodes of the unused declarations (model shl 32 or a
    // node - a routine, a declaration, a method body) -> the row they go
    // with, an index of FDeadRows (a member of a row type: that type's row).
    // Built by SetDeadRows before the check; shared, read-only, by
    // CheckUnits' lints (FDeadShared). nil: no rows weighed.
    FDeadAt: TDictionary<Int64, Integer>;
    FDeadRows: TArray<TPasUnusedSymbol>;
    FDeadShared: Boolean;
    procedure SetDeadRows(const ARows: TArray<TPasUnusedSymbol>;
      const AMids: TArray<Integer>);
    function DeadRowOf(LM: TPasSemaModel; AMid, ANode: Integer): Integer;
    class function K64(AMid, ASym: Integer): Int64; static; inline;
    procedure Lock;
    function NLPath(ANode: Integer): string;
    procedure Unlock;
    function Hydrated(AMid: Integer): Boolean;
    function ImplNodeOf(AMid, ASym: Integer): Integer;
    function NotLoadedOut(AMid: Integer; const APath: string): TArray<string>;
    procedure ScanNotLoaded(const APaths: TArray<string>);
    function FormInfo(const AFile: string): TLintFormInfo;
    function IsLight(AMid: Integer): Boolean;
    procedure BuildGraph;
    function GlobalInit(AMid: Integer): Boolean;
    function DropsGlobalInit(AFrom, ATo: Integer): Boolean;
    function ReachOf(ARoot, ASkipFrom, ASkipTo: Integer): TArray<Boolean>;
    function FullReach(ARoot: Integer): TArray<Boolean>;
    function EffectsFrom(AStart: Integer; const ALost, AKept: TArray<Boolean>;
      out AUnknown: TArray<Integer>; out APending: TArray<string>): TArray<string>;
    function NLNode(const APath: string): Integer;
    function PastLoadedOut(ANode: Integer): TArray<Integer>;
    function KeptPastLoaded(const ALess, ALost: TArray<Boolean>): TArray<Boolean>;
    function NamesOf(AMid: Integer): TDictionary<string, Integer>;
    function LinkEffect(AMid: Integer): string;
    function NeedsItsUnit(const AExt: TPasExtRef): Boolean;
    function UnitNameOf(AMid: Integer): string;
    function DropsText(AFrom, ATo: Integer; out AUnknown: string): string;
    procedure AddNodeUnits(AMid, ANode: Integer;
      AUnits: TDictionary<Integer, Boolean>);
    procedure AddTypeUnits(AMid, ASym: Integer;
      AUnits: TDictionary<Integer, Boolean>);
    function InlineAccessors(AMid, ASym: Integer): TArray<Int64>;
    function InlineDeps(AMid, ASym: Integer): TArray<Integer>;
    // After InlineDeps of the same routine (AKey = model shl 32 or symbol):
    // the light units its expansion depends on, nil for none.
    function InlineLightOf(AKey: Int64): TArray<Integer>;
    function ClassTypeIn(AMid: Integer; const ANameLower: string): TSemaXType;
    function DesignerUnits(AMid: Integer; const AFormFile: string;
      const AClasses: TArray<string>): TDictionary<Integer, Boolean>;
    // AEdges: record the unused entries no doubt holds back as FDeadEdges
    // instead of rows - a program's too (its `uses` lists units the build
    // takes in, what FindUnreferencedUnits weighs).
    procedure CheckUnit(AMid: Integer; AEdges: Boolean = False);
    function LiveUnits: TArray<Boolean>;
  public
    constructor Create(ANav: TPasNavigator);
    destructor Destroy; override;
  end;

function IsIdentChar(ACh: Char): Boolean;
begin
  Result := PasIsIdentChar(ACh);
end;

// 'a, b and 2 more'.
function NamedList(const AItems: TArray<string>; AMax: Integer): string;
begin
  Result := '';
  for var LI := 0 to Min(Length(AItems), AMax) - 1 do
  begin
    if LI > 0 then
      Result := Result + IfThen(LI = Length(AItems) - 1, ' and ', ', ');
    Result := Result + AItems[LI];
  end;
  if Length(AItems) > AMax then
    Result := Result + Format(' and %d more', [Length(AItems) - AMax]);
end;

// The module node: the root itself, or its child.
function ModuleNode(LM: TPasSemaModel): Integer;
var
  LC: Integer;
begin
  Result := NIL_NODE;
  if Length(LM.Tree.Nodes) = 0 then
    Exit;
  if LM.Tree.Nodes[0].Kind in [nkUnit, nkProgram, nkLibrary, nkPackage] then
    Exit(0);
  LC := LM.Tree.Nodes[0].FirstChild;
  while LC <> NIL_NODE do
  begin
    if LM.Tree.Nodes[LC].Kind in [nkUnit, nkProgram, nkLibrary, nkPackage] then
      Exit(LC);
    LC := LM.Tree.Nodes[LC].NextSibling;
  end;
end;

// The module's child of kind AKind, NIL_NODE when it has none.
function ModuleChild(LM: TPasSemaModel; AKind: TPasNodeKind): Integer;
var
  LMod: Integer;
begin
  Result := NIL_NODE;
  LMod := ModuleNode(LM);
  if LMod = NIL_NODE then
    Exit;
  Result := LM.Tree.Nodes[LMod].FirstChild;
  while (Result <> NIL_NODE) and (LM.Tree.Nodes[Result].Kind <> AKind) do
    Result := LM.Tree.Nodes[Result].NextSibling;
end;

// Whether ANode's subtree holds anything but empty blocks: an
// `initialization` with a statement in it.
function HasStatements(LM: TPasSemaModel; ANode: Integer): Boolean;
var
  LC: Integer;
begin
  Result := False;
  LC := LM.Tree.Nodes[ANode].FirstChild;
  while LC <> NIL_NODE do
  begin
    if not (LM.Tree.Nodes[LC].Kind in [nkBlock, nkEmptyStmt]) or
       HasStatements(LM, LC) then
      Exit(True);
    LC := LM.Tree.Nodes[LC].NextSibling;
  end;
end;

function InUsesClause(LM: TPasSemaModel; ANode: Integer): Boolean;
var
  LP: Integer;
begin
  LP := ANode;
  while LP <> NIL_NODE do
  begin
    if LM.Tree.Nodes[LP].Kind = nkUsesClause then
      Exit(True);
    LP := LM.Tree.Nodes[LP].Parent;
  end;
  Result := False;
end;

// The 1-based line of ANode's first token, in the file it is written in.
procedure NodePlace(LM: TPasSemaModel; ANode: Integer; out AFile: string;
  out ALine: Integer);
var
  LVisTok, LCol: Integer;
  LVis: TPasVisibleToken;
  LTS: TPasTokenStream;
begin
  AFile := '';
  ALine := 0;
  LVisTok := LM.Tree.NodeLeftmostVis(ANode);
  if (LVisTok < 0) or (LVisTok > High(LM.Tree.Source.Visible)) then
    Exit;
  LVis := LM.Tree.Source.Visible[LVisTok];
  LTS := LM.Tree.Source.Files[LVis.FileId];
  AFile := LM.Tree.Source.FileNames[LVis.FileId];
  LTS.OffsetToLineCol(LTS.Tokens[LVis.TokenIndex].Start, ALine, LCol);
end;

// The row of a `uses` entry: its whole (dotted) name highlighted.
function EntryHit(LM: TPasSemaModel; ANode: Integer;
  out AHit: TPasRefHit): Boolean;
var
  LFirstVis, LLastVis, LLineTo, LColTo: Integer;
  LFrom, LTo: TPasVisibleToken;
  LTS: TPasTokenStream;
begin
  Result := False;
  AHit := Default(TPasRefHit);
  LFirstVis := LM.Tree.NodeLeftmostVis(ANode);
  LLastVis := LM.Tree.Nodes[ANode].LastToken;
  if (LFirstVis < 0) or (LLastVis < LFirstVis) or
     (LLastVis > High(LM.Tree.Source.Visible)) then
    Exit;
  LFrom := LM.Tree.Source.Visible[LFirstVis];
  LTo := LM.Tree.Source.Visible[LLastVis];
  LTS := LM.Tree.Source.Files[LFrom.FileId];
  AHit.FilePath := LM.Tree.Source.FileNames[LFrom.FileId];
  LTS.OffsetToLineCol(LTS.Tokens[LFrom.TokenIndex].Start, AHit.Line, AHit.Col);
  AHit.Snippet := LTS.LineText(AHit.Line);
  AHit.HiFrom := AHit.Col - 1;
  AHit.HiTo := AHit.HiFrom + LTS.Tokens[LFrom.TokenIndex].Len;
  // A name written over several lines (or files) highlights its first
  // segment alone.
  if LTo.FileId = LFrom.FileId then
  begin
    LTS.OffsetToLineCol(LTS.Tokens[LTo.TokenIndex].EndPos, LLineTo, LColTo);
    if LLineTo = AHit.Line then
      AHit.HiTo := LColTo - 1;
  end;
  Result := True;
end;

// The words of LM's branches not compiled here, lower case -> the first
// place each is written. Only the unit's own files (FileId 0 and its
// includes): a library include's dead branches say nothing of this unit.
function SkippedWordPlaces(LM: TPasSemaModel): TDictionary<string, TLintPlace>;
var
  LText, LWord: string;
  LAt, LEnd, LCol: Integer;
  LPlace: TLintPlace;
begin
  Result := TDictionary<string, TLintPlace>.Create;
  for var LFi := 0 to Min(High(LM.Tree.Source.Skipped),
    High(LM.Tree.Source.Files)) do
    for var LR in LM.Tree.Source.Skipped[LFi] do
    begin
      LText := Copy(LM.Tree.Source.Files[LFi].Source, LR.Start + 1,
        LR.EndPos - LR.Start);
      LAt := 1;
      while LAt <= Length(LText) do
      begin
        if not IsIdentChar(LText[LAt]) or ((LAt > 1) and
          IsIdentChar(LText[LAt - 1])) then
        begin
          Inc(LAt);
          Continue;
        end;
        LEnd := LAt;
        while (LEnd <= Length(LText)) and IsIdentChar(LText[LEnd]) do
          Inc(LEnd);
        LWord := PasFoldName(Copy(LText, LAt, LEnd - LAt));
        if not Result.ContainsKey(LWord) then
        begin
          LM.Tree.Source.Files[LFi].OffsetToLineCol(LR.Start + LAt - 1,
            LPlace.Line, LCol);
          LPlace.FilePath := LM.Tree.Source.FileNames[LFi];
          Result.Add(LWord, LPlace);
        end;
        LAt := LEnd;
      end;
    end;
end;

// The identifiers of LM bound to nothing, lower case -> the first node: a
// name the index could not resolve may be one of a unit called unused. A
// member name after a dot is left out - the unit of its base decides it.
function UnboundWords(LM: TPasSemaModel): TDictionary<string, Integer>;
var
  LP, LMod: Integer;
  LSkip: TArray<TPair<Integer, Integer>>;   // token ranges: the module's
                                            // name, its uses clauses
  LOut: Boolean;
begin
  Result := TDictionary<string, Integer>.Create;
  LSkip := nil;
  LMod := ModuleNode(LM);
  if LMod <> NIL_NODE then
    LP := LM.Tree.Nodes[LMod].FirstChild
  else
    LP := NIL_NODE;
  if LP <> NIL_NODE then
    LSkip := LSkip + [TPair<Integer, Integer>.Create(
      LM.Tree.Nodes[LP].FirstToken, LM.Tree.Nodes[LP].LastToken)];
  for var LNode := 0 to High(LM.Tree.Nodes) do
    if LM.Tree.Nodes[LNode].Kind = nkUsesClause then
      LSkip := LSkip + [TPair<Integer, Integer>.Create(
        LM.Tree.Nodes[LNode].FirstToken, LM.Tree.Nodes[LNode].LastToken)];
  for var LNode := 0 to Min(High(LM.Tree.Nodes), High(LM.RefMap)) do
  begin
    if LM.Tree.Nodes[LNode].Kind <> nkIdent then
      Continue;
    LOut := False;
    for var LR in LSkip do
      if (LM.Tree.Nodes[LNode].FirstToken >= LR.Key) and
         (LM.Tree.Nodes[LNode].FirstToken <= LR.Value) then
        LOut := True;
    if LOut or (nfName in LM.Tree.Nodes[LNode].Flags) or
       (LM.RefMap[LNode] <> NIL_SYM) or LM.ExtRefMap.ContainsKey(LNode) then
      Continue;
    LP := LM.Tree.Nodes[LNode].Parent;
    if (LP <> NIL_NODE) and (LM.Tree.Nodes[LP].FirstChild <> LNode) and
       (LM.Tree.Nodes[LP].Kind = nkMember) then
      Continue;
    if (LP <> NIL_NODE) and (LM.Tree.Nodes[LP].FirstChild = LNode) and
       (LM.Tree.Nodes[LP].Kind in [nkNamedArg, nkAggregateField]) then
      Continue;
    Result.TryAdd(PasFoldName(LM.Tree.NodeText(LNode)), LNode);
  end;
end;

{ TUsesLint }

constructor TUsesLint.Create(ANav: TPasNavigator);
var
  LM: TPasSemaModel;
  LMod: Integer;
begin
  inherited Create;
  FNav := ANav;
  FProj := ANav.Project;
  FInline := TDictionary<Int64, TArray<Integer>>.Create;
  FAccessors := TDictionary<Int64, TArray<Int64>>.Create;
  FNames := TObjectDictionary<Integer, TDictionary<string, Integer>>.Create(
    [doOwnsValues]);
  FEffect := TDictionary<Integer, string>.Create;
  FReach := TDictionary<Integer, TArray<Boolean>>.Create;
  FRows := TList<TPasUnusedUse>.Create;
  FRowEdges := TList<Int64>.Create;
  FDeadEdges := TDictionary<Int64, Boolean>.Create;
  FGlobalInit := TDictionary<Integer, Boolean>.Create;
  FInlineLight := TDictionary<Int64, TArray<Integer>>.Create;
  FLightNeeded := TDictionary<Integer, Boolean>.Create;
  FNLNodes := TDictionary<string, Integer>.Create;
  FNLPaths := TList<string>.Create;
  FNLOut := TDictionary<Integer, TArray<Integer>>.Create;
  FLoadNeeded := TDictionary<string, Boolean>.Create;
  FForms := TDictionary<string, TLintFormInfo>.Create;
  FImplNodes := TDictionary<Int64, Integer>.Create;
  FNLOutMemo := TDictionary<Integer, TArray<Integer>>.Create;
  FNLPathMemo := TDictionary<Integer, string>.Create;
  for var LMid := 0 to FProj.ModelCount - 1 do
  begin
    LM := FProj.Model(LMid);
    LMod := ModuleNode(LM);
    if (LMod <> NIL_NODE) and
       (LM.Tree.Nodes[LMod].Kind in [nkProgram, nkLibrary, nkPackage]) then
      FRoots := FRoots + [LMid];
  end;
end;

destructor TUsesLint.Destroy;
begin
  FNLPathMemo.Free;
  FNLOutMemo.Free;
  FImplNodes.Free;
  FForms.Free;
  FLoadNeeded.Free;
  if not FDeadShared then
    FDeadAt.Free;
  if not FNLShared then
  begin
    FNLOut.Free;
    FNLPaths.Free;
    FNLNodes.Free;
  end;
  FLightNeeded.Free;
  FInlineLight.Free;
  FGlobalInit.Free;
  FAccessors.Free;
  FInline.Free;
  FDeadEdges.Free;
  FRowEdges.Free;
  FRows.Free;
  FReach.Free;
  FEffect.Free;
  FNames.Free;
  inherited;
end;

// A light model (TPasSemaProject.LightPaths): its implementation - bodies,
// implementation `uses`, initialization - was never analyzed.
procedure TUsesLint.Lock;
begin
  if FLock <> nil then
    TMonitor.Enter(FLock);
end;

procedure TUsesLint.Unlock;
begin
  if FLock <> nil then
    TMonitor.Exit(FLock);
end;

function TUsesLint.Hydrated(AMid: Integer): Boolean;
begin
  // Its text in place: nothing to write, no lock (EnsureHydrated's own
  // first test).
  if (AMid < 0) or (AMid >= FProj.ModelCount) or
     not FProj.Model(AMid).Demoted then
    Exit(FProj.EnsureHydrated(AMid));
  if FStripes = nil then
    Exit(FProj.EnsureHydrated(AMid));
  // One model at a time - two workers rehydrating the same one would race -
  // but different models in parallel (EnsureHydrated writes only its own
  // model, as HydrateModels runs it).
  TMonitor.Enter(FStripes[AMid mod Length(FStripes)]);
  try
    Result := FProj.EnsureHydrated(AMid);
  finally
    TMonitor.Exit(FStripes[AMid mod Length(FStripes)]);
  end;
end;

// The body node of routine (AMid, ASym): RoutineImplNode, which hydrates
// the model to pair the headers.
function TUsesLint.ImplNodeOf(AMid, ASym: Integer): Integer;
begin
  // Hydrated first, outside the shared lock; then the pairing, whose caches
  // are the navigator's (CacheOf), under it.
  if not Hydrated(AMid) then
    Exit(NIL_NODE);
  if FImplNodes.TryGetValue(K64(AMid, ASym), Result) then
    Exit;
  if FLock <> nil then
    FNav.PrepareRoutinePairs(AMid, FLock);
  Lock;
  try
    Result := FNav.RoutineImplNode(AMid, ASym);
  finally
    Unlock;
  end;
  FImplNodes.Add(K64(AMid, ASym), Result);
end;

class function TUsesLint.K64(AMid, ASym: Integer): Int64;
begin
  Result := (Int64(AMid) shl 32) or Cardinal(ASym);
end;

// A loaded model's not-loaded imports (AMid >= 0), else what the unit
// nobody loaded at APath lists (the word index, filled on first ask).
function TUsesLint.NotLoadedOut(AMid: Integer;
  const APath: string): TArray<string>;
begin
  Lock;
  try
    if AMid >= 0 then
      Result := FProj.NotLoadedImports(AMid)
    else
      Result := FProj.NotLoadedUses(APath);
  finally
    Unlock;
  end;
end;

procedure TUsesLint.ScanNotLoaded(const APaths: TArray<string>);
begin
  Lock;
  try
    FProj.ScanNotLoaded(APaths);
  finally
    Unlock;
  end;
end;

function TUsesLint.IsLight(AMid: Integer): Boolean;
begin
  Result := FProj.IsLight(AMid);
end;

function TUsesLint.UnitNameOf(AMid: Integer): string;
begin
  Result := TPath.GetFileNameWithoutExtension(FProj.ModelFile(AMid));
end;

function TUsesLint.NamesOf(AMid: Integer): TDictionary<string, Integer>;
var
  UM: TPasSemaModel;
  LNames: TDictionary<string, Integer>;
begin
  if FNames.TryGetValue(AMid, Result) then
    Exit;
  LNames := TDictionary<string, Integer>.Create;
  FNames.Add(AMid, LNames);
  Result := LNames;
  UM := FProj.Model(AMid);
  if (UM.InterfaceScope < 0) or (UM.InterfaceScope >= UM.Scopes.Count) then
    Exit;
  UM.EnumScopeDeep(UM.InterfaceScope,
    procedure(ASym, AScope: Integer)
    begin
      if (UM.Scopes[AScope].Kind in [sckUnit, sckEnum]) and
         (UM.Symbols[ASym].Kind <> skUnitRef) then
        LNames.TryAdd(UM.Symbols[ASym].NameLower, ASym);
    end);
end;

// What linking AMid into a program does by itself, '' for nothing: it has
// initialization or finalization code, or links a resource in.
function TUsesLint.LinkEffect(AMid: Integer): string;
var
  LM: TPasSemaModel;
  LSec: Integer;
  LText: string;
begin
  if FEffect.TryGetValue(AMid, Result) then
    Exit;
  // A lint of CheckUnits' run: another may have read it (the file's text).
  if FSharedEffect <> nil then
  begin
    Lock;
    try
      if FSharedEffect.TryGetValue(AMid, Result) then
      begin
        FEffect.Add(AMid, Result);
        Exit;
      end;
    finally
      Unlock;
    end;
  end;
  LM := FProj.Model(AMid);
  Result := '';
  LSec := ModuleChild(LM, nkInitSec);
  if (LSec <> NIL_NODE) and HasStatements(LM, LSec) then
    Result := 'initialization';
  LSec := ModuleChild(LM, nkFinalSec);
  if (Result = '') and (LSec <> NIL_NODE) and HasStatements(LM, LSec) then
    Result := 'finalization';
  // `{$R WindowsXP.res}` - Vcl.XPMan does nothing else. A form file's
  // `{$R *.dfm}` is not counted: its class is what a program would use.
  if Result = '' then
  begin
    try
      LText := TFile.ReadAllText(FProj.ModelFile(AMid));
    except
      LText := '';
    end;
    for var LMatch in TRegEx.Matches(LText,
      '\{\$(R|RESOURCE)\s+([^}]*)\}', [roIgnoreCase]) do
      if not TRegEx.IsMatch(LMatch.Groups[2].Value,
        '^\s*[+-]|\*\.(dfm|fmx|xfm)', [roIgnoreCase]) then
      begin
        Result := 'a resource';
        Break;
      end;
  end;
  FEffect.Add(AMid, Result);
  if FSharedEffect <> nil then
  begin
    Lock;
    try
      FSharedEffect.AddOrSetValue(AMid, Result);
    finally
      Unlock;
    end;
  end;
end;

// Whether a binding to AExt needs its unit in `uses`: a unit-level
// declaration of its interface, an enum value, a helper's member - not a
// member reached through a value or a type.
function TUsesLint.NeedsItsUnit(const AExt: TPasExtRef): Boolean;
var
  UM: TPasSemaModel;
  LScope, LOwner: Integer;
begin
  Result := False;
  if (AExt.UnitId < 0) or (AExt.UnitId >= FProj.ModelCount) then
    Exit;
  UM := FProj.Model(AExt.UnitId);
  if (AExt.Sym < 0) or (AExt.Sym >= UM.SymCount) then
    Exit;
  LScope := UM.Symbols[AExt.Sym].Scope;
  if (LScope < 0) or (LScope >= UM.Scopes.Count) then
    Exit;
  case UM.Scopes[LScope].Kind of
    sckUnit, sckEnum:
      Result := True;
    sckStruct:
      begin
        LOwner := UM.Scopes[LScope].OwnerNode;
        Result := (LOwner >= 0) and (LOwner <= High(UM.Tree.Nodes)) and
          (UM.Tree.Nodes[LOwner].Kind = nkHelperType);
      end;
  end;
end;

procedure TUsesLint.BuildGraph;
var
  LN, LTo: Integer;
  LFill: TArray<Integer>;
  LM: TPasSemaModel;
begin
  if FStart <> nil then
    Exit;
  LN := FProj.ModelCount;
  SetLength(FStart, LN + 1);
  for var LMid := 0 to LN - 1 do
  begin
    LM := FProj.Model(LMid);
    for var LU := 0 to High(LM.UsesList) do
    begin
      LTo := LM.UsesList[LU].UnitId;
      if (LTo >= 0) and (LTo < LN) then
        Inc(FStart[LMid + 1]);
    end;
  end;
  for var LI := 1 to LN do
    Inc(FStart[LI], FStart[LI - 1]);
  SetLength(FEdges, FStart[LN]);
  LFill := Copy(FStart);
  for var LMid := 0 to LN - 1 do
  begin
    LM := FProj.Model(LMid);
    for var LU := 0 to High(LM.UsesList) do
    begin
      LTo := LM.UsesList[LU].UnitId;
      if (LTo >= 0) and (LTo < LN) then
      begin
        FEdges[LFill[LMid]] := LTo;
        Inc(LFill[LMid]);
      end;
    end;
  end;
end;

// The units ARoot reaches through `uses`, the edge ASkipFrom -> ASkipTo left
// out (-1: none). nil when ASkipTo is reached all the same: whatever the edge
// led to is then reached through another path, and nothing is lost.
function TUsesLint.ReachOf(ARoot, ASkipFrom, ASkipTo: Integer): TArray<Boolean>;
var
  LQueue: TList<Integer>;
  LAt, LU: Integer;
begin
  BuildGraph;
  Result := nil;
  SetLength(Result, FProj.ModelCount);
  LQueue := TList<Integer>.Create;
  try
    Result[ARoot] := True;
    LQueue.Add(ARoot);
    LAt := 0;
    while LAt < LQueue.Count do
    begin
      LU := LQueue[LAt];
      for var LE := FStart[LU] to FStart[LU + 1] - 1 do
        if not Result[FEdges[LE]] and
           not ((LU = ASkipFrom) and (FEdges[LE] = ASkipTo)) then
        begin
          if (ASkipTo >= 0) and (FEdges[LE] = ASkipTo) then
            Exit(nil);
          Result[FEdges[LE]] := True;
          LQueue.Add(FEdges[LE]);
        end;
      Inc(LAt);
    end;
  finally
    LQueue.Free;
  end;
end;

function TUsesLint.FullReach(ARoot: Integer): TArray<Boolean>;
begin
  if not FReach.TryGetValue(ARoot, Result) then
  begin
    Result := ReachOf(ARoot, -1, -1);
    FReach.Add(ARoot, Result);
  end;
end;

// The units with an effect AStart reaches through the units in ALost,
// 'Name (initialization)'. A light unit among them is not judged - its
// initialization and what its implementation `uses` brings in are not known:
// it goes to AUnknown instead (the caller records it in FLightNeeded). A unit
// in AKept (nil: none) may stay reached through units nobody loaded: not
// judged either - a unit with an effect, or a light one, goes to APending.
function TUsesLint.EffectsFrom(AStart: Integer; const ALost,
  AKept: TArray<Boolean>; out AUnknown: TArray<Integer>;
  out APending: TArray<string>): TArray<string>;
var
  LSeen: TArray<Boolean>;
  LQueue: TList<Integer>;
  LAt, LU: Integer;
begin
  Result := nil;
  AUnknown := nil;
  APending := nil;
  SetLength(LSeen, FProj.ModelCount);
  LQueue := TList<Integer>.Create;
  try
    LSeen[AStart] := True;
    LQueue.Add(AStart);
    LAt := 0;
    while LAt < LQueue.Count do
    begin
      LU := LQueue[LAt];
      if (AKept <> nil) and AKept[LU] then
      begin
        if IsLight(LU) or (LinkEffect(LU) <> '') then
          APending := APending + [UnitNameOf(LU)];
      end
      else if IsLight(LU) then
        AUnknown := AUnknown + [LU]
      else if LinkEffect(LU) <> '' then
        Result := Result + [Format('%s (%s)', [UnitNameOf(LU),
          LinkEffect(LU)])];
      for var LE := FStart[LU] to FStart[LU + 1] - 1 do
        if ALost[FEdges[LE]] and not LSeen[FEdges[LE]] then
        begin
          LSeen[FEdges[LE]] := True;
          LQueue.Add(FEdges[LE]);
        end;
      Inc(LAt);
    end;
  finally
    LQueue.Free;
  end;
end;

// The node of a unit nobody loaded (ModelCount + index), made on first use.
function TUsesLint.NLNode(const APath: string): Integer;
var
  LKey: string;
begin
  LKey := LowerCase(APath);
  Lock;
  try
    if not FNLNodes.TryGetValue(LKey, Result) then
    begin
      Result := FProj.ModelCount + FNLPaths.Count;
      FNLPaths.Add(APath);
      FNLNodes.Add(LKey, Result);
    end;
  finally
    Unlock;
  end;
end;

// The path of NLNode ANode.
function TUsesLint.NLPath(ANode: Integer): string;
begin
  if FNLPathMemo.TryGetValue(ANode, Result) then
    Exit;
  Lock;
  try
    Result := FNLPaths[ANode - FProj.ModelCount];
  finally
    Unlock;
  end;
  FNLPathMemo.Add(ANode, Result);
end;

// The targets of ANode's `uses` past the loaded graph (FEdges): a loaded
// model's not-loaded imports, a not-loaded unit's every listed unit - a
// loaded one as its model id, the rest as NLNode.
function TUsesLint.PastLoadedOut(ANode: Integer): TArray<Integer>;
var
  LPaths: TArray<string>;
  LMid: Integer;
begin
  if FNLOutMemo.TryGetValue(ANode, Result) then
    Exit;
  Lock;
  try
    if FNLOut.TryGetValue(ANode, Result) then
    begin
      FNLOutMemo.Add(ANode, Result);
      Exit;
    end;
    if ANode < FProj.ModelCount then
      LPaths := NotLoadedOut(ANode, '')
    else
      LPaths := NotLoadedOut(-1, FNLPaths[ANode - FProj.ModelCount]);
    Result := nil;
    for var LPath in LPaths do
    begin
      LMid := FProj.ModelIdOf(LPath);
      if LMid >= 0 then
        Result := Result + [LMid]
      else
        Result := Result + [NLNode(LPath)];
    end;
    FNLOut.Add(ANode, Result);
    FNLOutMemo.Add(ANode, Result);
  finally
    Unlock;
  end;
end;

// Light mode: the units of ALost a full closure may still reach after the
// removal - through the units nobody loaded, past a light unit's
// implementation `uses` (a library body reaching a unit the removed entry
// also led to). The word index lists every name, conditional or not, so
// this over-approximates: such a unit is not called lost but PENDING, and
// the frontier of the path - the not-loaded import of a unit ALess keeps -
// goes to FLoadNeeded, taken in light by the demand. The next round walks
// the loaded graph that far, and the answer ends as the full analysis's.
// nil when nothing lost is reached that way (no light unit: no walk).
function TUsesLint.KeptPastLoaded(const ALess,
  ALost: TArray<Boolean>): TArray<Boolean>;
var
  LN, LAt, LU, LT: Integer;
  LSeen: TDictionary<Integer, Boolean>;
  LQueue: TList<Integer>;
  LTag: TDictionary<Integer, string>;   // node -> the frontier import's path
  LFrontier: string;
  LLeft, LWaveEnd: Integer;
  LWave: TArray<string>;

  procedure Visit(ANode: Integer; const AFrontier: string);
  begin
    if LSeen.ContainsKey(ANode) or
       ((ANode < LN) and ALess[ANode]) then
      Exit;
    LSeen.Add(ANode, True);
    LTag.Add(ANode, AFrontier);
    LQueue.Add(ANode);
  end;

begin
  Result := nil;
  if FProj.LightCount = 0 then
    Exit;
  LN := FProj.ModelCount;
  LSeen := TDictionary<Integer, Boolean>.Create;
  LTag := TDictionary<Integer, string>.Create;
  LQueue := TList<Integer>.Create;
  try
    // Only a light model has not-loaded imports worth a walk; the loaded
    // edges out of ALess stay inside it (the removed one aside).
    for LU := 0 to LN - 1 do
      if ALess[LU] and IsLight(LU) then
        for LT in PastLoadedOut(LU) do
          if LT >= LN then
            Visit(LT, NLPath(LT));
    // Done once every lost unit a row would name is reached.
    LLeft := 0;
    for LU := 0 to LN - 1 do
      if ALost[LU] and (IsLight(LU) or (LinkEffect(LU) <> '')) then
        Inc(LLeft);
    LAt := 0;
    LWaveEnd := 0;
    while (LAt < LQueue.Count) and (LLeft > 0) do
    begin
      // A wave's units nobody loaded are scanned together, in parallel.
      if LAt = LWaveEnd then
      begin
        LWave := nil;
        Lock;
        try
          for var LI := LAt to LQueue.Count - 1 do
            if (LQueue[LI] >= LN) and not FNLOut.ContainsKey(LQueue[LI]) then
              LWave := LWave + [FNLPaths[LQueue[LI] - LN]];
          ScanNotLoaded(LWave);
        finally
          Unlock;
        end;
        LWaveEnd := LQueue.Count;
      end;
      LU := LQueue[LAt];
      LFrontier := LTag[LU];
      if LU < LN then
      begin
        if ALost[LU] then
        begin
          if Result = nil then
            SetLength(Result, LN);
          Result[LU] := True;
          FLoadNeeded.AddOrSetValue(LFrontier, True);
          if IsLight(LU) or (LinkEffect(LU) <> '') then
            Dec(LLeft);
        end;
        for var LE := FStart[LU] to FStart[LU + 1] - 1 do
          Visit(FEdges[LE], LFrontier);
      end;
      for LT in PastLoadedOut(LU) do
        Visit(LT, LFrontier);
      Inc(LAt);
    end;
  finally
    LQueue.Free;
    LTag.Free;
    LSeen.Free;
  end;
end;

// 'removing it leaves X (initialization) out of P', '' when it leaves
// nothing with an effect out. With no program in the analysis (a directory
// of units) only the listed unit's own effect is known. AUnknown: the same
// for the light units the removal leaves out, whose effects are not known
// ('' for none) - a doubt on the safe side; and, in light mode, the units a
// library implementation not loaded may still reach (KeptPastLoaded) - not
// reported as left out, their path taken in by the demand.
function TUsesLint.DropsText(AFrom, ATo: Integer; out AUnknown: string): string;
var
  LFull, LLess, LLost, LKept: TArray<Boolean>;
  LUnits, LPrograms, LEffects, LLightUnits, LLightPrograms, LPending,
    LPendingUnits: TArray<string>;
  LUnknown: TArray<Integer>;
begin
  Result := '';
  AUnknown := '';
  LPendingUnits := nil;
  if FRoots = nil then
  begin
    if IsLight(ATo) then
    begin
      FLightNeeded.AddOrSetValue(ATo, True);
      AUnknown := Format('%s is analyzed interface-only - whether it has ' +
        'initialization a program may need linked in is not known',
        [UnitNameOf(ATo)]);
    end
    else if LinkEffect(ATo) <> '' then
      Result := Format('%s has %s - a program may need it linked in',
        [UnitNameOf(ATo), LinkEffect(ATo)]);
    Exit;
  end;
  LUnits := nil;
  LPrograms := nil;
  LLightUnits := nil;
  LLightPrograms := nil;
  for var LRoot in FRoots do
  begin
    LFull := FullReach(LRoot);
    if not LFull[AFrom] then
      Continue;
    LLess := ReachOf(LRoot, AFrom, ATo);
    if LLess = nil then
      Continue;
    SetLength(LLost, Length(LFull));
    for var LMid := 0 to High(LFull) do
      LLost[LMid] := LFull[LMid] and not LLess[LMid];
    LEffects := EffectsFrom(ATo, LLost, nil, LUnknown, LPending);
    // Light mode: what a library body may still reach is not lost yet -
    // walked only when something would be reported.
    if (LEffects <> nil) or (LUnknown <> nil) then
    begin
      LKept := KeptPastLoaded(LLess, LLost);
      if LKept <> nil then
        LEffects := EffectsFrom(ATo, LLost, LKept, LUnknown, LPending);
    end;
    for var LU in LPending do
      if not MatchText(LU, LPendingUnits) then
        LPendingUnits := LPendingUnits + [LU];
    for var LU in LEffects do
      if not MatchText(LU, LUnits) then
        LUnits := LUnits + [LU];
    if (LEffects <> nil) and not MatchText(UnitNameOf(LRoot), LPrograms) then
      LPrograms := LPrograms + [UnitNameOf(LRoot)];
    for var LU in LUnknown do
    begin
      FLightNeeded.AddOrSetValue(LU, True);
      if not MatchText(UnitNameOf(LU), LLightUnits) then
        LLightUnits := LLightUnits + [UnitNameOf(LU)];
    end;
    if (LUnknown <> nil) and
       not MatchText(UnitNameOf(LRoot), LLightPrograms) then
      LLightPrograms := LLightPrograms + [UnitNameOf(LRoot)];
  end;
  if LUnits <> nil then
    Result := Format('removing it leaves %s out of %s', [NamedList(LUnits,
      MAX_NAMED), NamedList(LPrograms, MAX_NAMED)]);
  if LLightUnits <> nil then
    AUnknown := Format('removing it leaves %s out of %s, analyzed ' +
      'interface-only - what their initialization and implementation bring ' +
      'in is not known', [NamedList(LLightUnits, MAX_NAMED),
      NamedList(LLightPrograms, MAX_NAMED)]);
  if LPendingUnits <> nil then
  begin
    if AUnknown <> '' then
      AUnknown := AUnknown + '; ';
    AUnknown := AUnknown + Format('whether removing it leaves %s out is ' +
      'not known - a library implementation not loaded may reach them',
      [NamedList(LPendingUnits, MAX_NAMED)]);
  end;
end;

// Whether AMid's initialization reaches outside the unit - see
// TPasLintOption. The section's subtree is walked, and the body of every
// routine of the unit it calls, to any depth; a binding to another unit
// decides by what it binds to.
function TUsesLint.GlobalInit(AMid: Integer): Boolean;
var
  LM, UM: TPasSemaModel;
  LSec, LNode, LChild, LScope, LBody: Integer;
  LStack: TList<Integer>;
  LSeen: TDictionary<Integer, Boolean>;   // own routine symbols walked
  LExt: TPasExtRef;
  LSym: Integer;

  // Whether ANode is the member name of `Q.Name` with Q a TYPE (`TReg.Add`,
  // `Unit.TReg.Add`) - a class member, reached without an object; a member
  // reached through a variable (`FList.Add`) is not.
  function TypeQualified(ANode: Integer): Boolean;
  var
    LP, LQ, LC: Integer;
    LQExt: TPasExtRef;
  begin
    Result := False;
    LP := LM.Tree.Nodes[ANode].Parent;
    if (LP = NIL_NODE) or (LM.Tree.Nodes[LP].Kind <> nkMember) or
       (LM.Tree.Nodes[LP].FirstChild = ANode) then
      Exit;
    LQ := LM.Tree.Nodes[LP].FirstChild;
    // A qualified qualifier: its last segment.
    while (LQ <> NIL_NODE) and (LM.Tree.Nodes[LQ].Kind = nkMember) do
    begin
      LC := LM.Tree.LastChild(LQ);
      LQ := LC;
    end;
    if LQ = NIL_NODE then
      Exit;
    if LM.ExtRefMap.TryGetValue(LQ, LQExt) then
      Result := (LQExt.UnitId >= 0) and (LQExt.UnitId < FProj.ModelCount) and
        (LQExt.Sym >= 0) and (LQExt.Sym < FProj.Model(LQExt.UnitId).SymCount) and
        (FProj.Model(LQExt.UnitId).Symbols[LQExt.Sym].Kind = skType)
    else if (LQ <= High(LM.RefMap)) and (LM.RefMap[LQ] <> NIL_SYM) and
       (LM.RefMap[LQ] < LM.SymCount) then
      Result := LM.Symbols[LM.RefMap[LQ]].Kind = skType;
  end;

  // A binding of ANode to another unit that acts on that unit's state.
  function Outside(ANode: Integer; const AExt: TPasExtRef): Boolean;
  begin
    Result := False;
    if (AExt.UnitId < 0) or (AExt.UnitId >= FProj.ModelCount) or
       (AExt.UnitId = AMid) then
      Exit;
    UM := FProj.Model(AExt.UnitId);
    if (AExt.Sym < 0) or (AExt.Sym >= UM.SymCount) then
      Exit;
    LScope := UM.Symbols[AExt.Sym].Scope;
    if (LScope < 0) or (LScope >= UM.Scopes.Count) then
      Exit;
    case UM.Scopes[LScope].Kind of
      sckUnit:
        Result := UM.Symbols[AExt.Sym].Kind in [skVar, skRoutine];
      // A class method, class var or class property: by the type's name.
      // (No symbol flag says `class` - sfClassMember is any struct member.)
      sckStruct:
        Result := (UM.Symbols[AExt.Sym].Kind in [skVar, skField, skRoutine,
          skProperty]) and
          not FProj.IsConstructorSym(AExt.UnitId, AExt.Sym) and
          TypeQualified(ANode);
    end;
  end;

begin
  if FGlobalInit.TryGetValue(AMid, Result) then
    Exit;
  // A light unit's initialization was never analyzed: unknown counts as
  // global - the safe side (its rows are held back, the unit kept).
  if IsLight(AMid) then
  begin
    FLightNeeded.AddOrSetValue(AMid, True);
    FGlobalInit.Add(AMid, True);
    Exit(True);
  end;
  Result := False;
  // Nodes and both maps only, as LinkEffect and AddNodeUnits: a
  // text-demoted model answers without hydrating (RoutineImplNode hydrates
  // what it pairs).
  LM := FProj.Model(AMid);
  LSec := ModuleChild(LM, nkInitSec);
  if (LSec <> NIL_NODE) and HasStatements(LM, LSec) then
  begin
    LStack := TList<Integer>.Create;
    LSeen := TDictionary<Integer, Boolean>.Create;
    try
      LStack.Add(LSec);
      while (LStack.Count > 0) and not Result do
      begin
        LNode := LStack.Last;
        LStack.Delete(LStack.Count - 1);
        if LM.ExtRefMap.TryGetValue(LNode, LExt) then
          Result := Outside(LNode, LExt)
        else if LNode <= High(LM.RefMap) then
        begin
          // A routine of this unit: its body runs too.
          LSym := LM.RefMap[LNode];
          if (LSym <> NIL_SYM) and (LSym < LM.SymCount) and
             (LM.Symbols[LSym].Kind = skRoutine) and
             not LSeen.ContainsKey(LSym) then
          begin
            LSeen.Add(LSym, True);
            LBody := ImplNodeOf(AMid, LSym);
            if LBody <> NIL_NODE then
              LStack.Add(LBody);
          end;
        end;
        LChild := LM.Tree.Nodes[LNode].FirstChild;
        while LChild <> NIL_NODE do
        begin
          LStack.Add(LChild);
          LChild := LM.Tree.Nodes[LChild].NextSibling;
        end;
      end;
    finally
      LSeen.Free;
      LStack.Free;
    end;
  end;
  FGlobalInit.Add(AMid, Result);
end;

// Whether removing AFrom's entry for ATo leaves a unit with a global
// initialization out of a program - ATo itself, or one only it brought in.
// With no program in the analysis, ATo's own.
function TUsesLint.DropsGlobalInit(AFrom, ATo: Integer): Boolean;
var
  LFull, LLess: TArray<Boolean>;
begin
  if FRoots = nil then
    Exit(GlobalInit(ATo));
  for var LRoot in FRoots do
  begin
    LFull := FullReach(LRoot);
    if not LFull[AFrom] then
      Continue;
    LLess := ReachOf(LRoot, AFrom, ATo);
    if LLess = nil then
      Continue;
    for var LMid := 0 to High(LFull) do
      if LFull[LMid] and not LLess[LMid] and GlobalInit(LMid) then
        Exit(True);
  end;
  Result := False;
end;

// What the program reaches through the edges FDeadEdges leaves.
function TUsesLint.LiveUnits: TArray<Boolean>;
var
  LQueue: TList<Integer>;
  LAt, LU, LN: Integer;

  function Dead(AFrom, ATo: Integer): Boolean;
  begin
    Result := FDeadEdges.ContainsKey((Int64(AFrom) shl 32) or Cardinal(ATo));
  end;

begin
  BuildGraph;
  LN := FProj.ModelCount;
  Result := nil;
  SetLength(Result, LN);
  if FRoots <> nil then
  begin
    LQueue := TList<Integer>.Create;
    try
      for var LRoot in FRoots do
      begin
        Result[LRoot] := True;
        LQueue.Add(LRoot);
      end;
      LAt := 0;
      while LAt < LQueue.Count do
      begin
        LU := LQueue[LAt];
        for var LE := FStart[LU] to FStart[LU + 1] - 1 do
          if not Result[FEdges[LE]] and not Dead(LU, FEdges[LE]) then
          begin
            Result[FEdges[LE]] := True;
            LQueue.Add(FEdges[LE]);
          end;
        Inc(LAt);
      end;
    finally
      LQueue.Free;
    end;
    Exit;
  end;
  // No program: nothing to reach from, so a unit is live while another unit
  // lists it and uses it. Not repeated: in a directory of units every unit
  // under a top one would drop with it, and the top ones are what the
  // directory is for.
  for LU := 0 to LN - 1 do
    for var LE := FStart[LU] to FStart[LU + 1] - 1 do
      if (FEdges[LE] <> LU) and not Dead(LU, FEdges[LE]) then
        Result[FEdges[LE]] := True;
end;

// The routine node a routine symbol's declaration sits in, NIL_NODE if none.
function RoutineNodeOf(LM: TPasSemaModel; ASym: Integer): Integer;
begin
  Result := LM.Symbols[ASym].DeclNode;
  while (Result <> NIL_NODE) and (LM.Tree.Nodes[Result].Kind <> nkRoutine) do
    Result := LM.Tree.Nodes[Result].Parent;
end;

// The units the bindings in ANode's subtree of model AMid belong to - a
// routine body left out (a declaration that holds its body gives its header).
// Nodes and both maps only: a text-demoted model answers too.
procedure TUsesLint.AddNodeUnits(AMid, ANode: Integer;
  AUnits: TDictionary<Integer, Boolean>);
var
  LM: TPasSemaModel;
  LStack: TList<Integer>;
  LNode, LChild: Integer;
  LExt: TPasExtRef;
begin
  if ANode = NIL_NODE then
    Exit;
  LM := FProj.Model(AMid);
  LStack := TList<Integer>.Create;
  try
    LStack.Add(ANode);
    while LStack.Count > 0 do
    begin
      LNode := LStack.Last;
      LStack.Delete(LStack.Count - 1);
      if LM.ExtRefMap.TryGetValue(LNode, LExt) then
        AUnits.AddOrSetValue(LExt.UnitId, True)
      else if (LNode <= High(LM.RefMap)) and (LM.RefMap[LNode] <> NIL_SYM) then
        AUnits.AddOrSetValue(AMid, True);
      LChild := LM.Tree.Nodes[LNode].FirstChild;
      while LChild <> NIL_NODE do
      begin
        if LM.Tree.Nodes[LChild].Kind <> nkRoutineBody then
          LStack.Add(LChild);
        LChild := LM.Tree.Nodes[LChild].NextSibling;
      end;
    end;
  finally
    LStack.Free;
  end;
end;

// The units of what a symbol's declaration names as its type: a routine's
// parameter and result types, a variable's, field's, parameter's, constant's
// or property's declared type. An inline body binding `GetY` needs the unit
// of GetY's result type though it names no symbol of it (`O := GetY`, probe
// UX3 in local/probe-inline: H2443 naming that unit).
procedure TUsesLint.AddTypeUnits(AMid, ASym: Integer;
  AUnits: TDictionary<Integer, Boolean>);
var
  LM: TPasSemaModel;
begin
  LM := FProj.Model(AMid);
  case LM.Symbols[ASym].Kind of
    skRoutine:
      AddNodeUnits(AMid, RoutineNodeOf(LM, ASym), AUnits);
    skVar, skConst, skField, skParam, skProperty:
      AddNodeUnits(AMid, LM.Symbols[ASym].TypeNode, AUnits);
  end;
end;

// A property's accessors marked inline (model shl 32 or symbol): the
// routines its `read`/`write` specifiers bind. A republished property
// (`property Caption;`) has none of its own and takes its ancestor's.
function TUsesLint.InlineAccessors(AMid, ASym: Integer): TArray<Int64>;
var
  LKey: Int64;
  LM, BM: TPasSemaModel;
  LMid, LSym, LDecl, LChild, LName, LPrevMid, LPrevSym: Integer;
  LExt: TPasExtRef;
  LBound: Boolean;
begin
  LKey := (Int64(AMid) shl 32) or Cardinal(ASym);
  if FAccessors.TryGetValue(LKey, Result) then
    Exit;
  Result := nil;
  for var LDepth := 1 to 16 do
  begin
    LM := FProj.Model(AMid);
    if LM.Symbols[ASym].DeclNode = NIL_NODE then
      Break;
    LDecl := LM.Tree.Nodes[LM.Symbols[ASym].DeclNode].Parent;
    if (LDecl = NIL_NODE) or (LM.Tree.Nodes[LDecl].Kind <> nkPropertyDecl) then
      Break;
    LBound := False;
    LChild := LM.Tree.Nodes[LDecl].FirstChild;
    while LChild <> NIL_NODE do
    begin
      LName := LM.Tree.Nodes[LChild].FirstChild;
      if (LM.Tree.Nodes[LChild].Kind = nkPropSpec) and (LName <> NIL_NODE) and
         (LM.Tree.Nodes[LName].Kind = nkIdent) then
      begin
        LMid := -1;
        LSym := NIL_SYM;
        if (LName <= High(LM.RefMap)) and (LM.RefMap[LName] <> NIL_SYM) then
        begin
          LMid := AMid;
          LSym := LM.RefMap[LName];
        end
        else if LM.ExtRefMap.TryGetValue(LName, LExt) then
        begin
          LMid := LExt.UnitId;
          LSym := LExt.Sym;
        end;
        if LMid >= 0 then
        begin
          BM := FProj.Model(LMid);
          if BM.Symbols[LSym].Kind in [skRoutine, skField] then
            LBound := True;
          if (BM.Symbols[LSym].Kind = skRoutine) and
             (sfInline in BM.Symbols[LSym].Flags) then
            Result := Result + [(Int64(LMid) shl 32) or Cardinal(LSym)];
        end;
      end;
      LChild := LM.Tree.Nodes[LChild].NextSibling;
    end;
    if LBound or not FProj.PropertyRedeclPrev(AMid, ASym, LPrevMid,
      LPrevSym) then
      Break;
    AMid := LPrevMid;
    ASym := LPrevSym;
  end;
  FAccessors.Add(LKey, Result);
end;

{ The units dcc needs in a caller's `uses` to expand a call of the inline
  routine ASym of model AMid: without one of them the call is compiled as a
  plain call and dcc says H2443 - the code changes, so the unit is used.
  Probed on dcc64 37.0 (local/probe-inline): every unit whose symbol the
  routine's declaration or body binds - a routine, a variable, a typed or a
  string constant, a type, a member reached through a value (`GetY.V`) -
  and the units of those symbols' declared types (`O := GetY`); the units an
  inline routine it calls needs (nested expansion), a property's inline
  getter included; units of the routine's implementation `uses` alike. An
  enum value folds into the code and asks for no unit; so do an ordinal
  constant, SizeOf and a cast of a constant, which this keeps (the error is
  on the safe side: a unit kept, never one called unused that is needed).
  The caller's `uses` must name each unit itself - one reaching it through
  another unit's `uses` does not do. }
function TUsesLint.InlineDeps(AMid, ASym: Integer): TArray<Integer>;
var
  LKey: Int64;
  LM: TPasSemaModel;
  LUnits: TDictionary<Integer, Boolean>;
  LNested: TList<Int64>;
  LStack: TList<Integer>;
  LDecl, LImpl, LNode, LChild: Integer;
  LExt: TPasExtRef;
  LLight: TDictionary<Integer, Boolean>;

  procedure Bind(ABMid, ABSym: Integer);
  var
    BM: TPasSemaModel;
  begin
    if (ABMid < 0) or (ABMid >= FProj.ModelCount) then
      Exit;
    BM := FProj.Model(ABMid);
    if (ABSym < 0) or (ABSym >= BM.SymCount) or
       (BM.Symbols[ABSym].Kind = skEnumValue) then
      Exit;
    LUnits.AddOrSetValue(ABMid, True);
    AddTypeUnits(ABMid, ABSym, LUnits);
    case BM.Symbols[ABSym].Kind of
      skRoutine:
        if sfInline in BM.Symbols[ABSym].Flags then
          LNested.Add((Int64(ABMid) shl 32) or Cardinal(ABSym));
      skProperty:
        LNested.AddRange(InlineAccessors(ABMid, ABSym));
    end;
  end;

  procedure Walk(ARoot: Integer);
  begin
    LStack.Clear;
    LStack.Add(ARoot);
    while LStack.Count > 0 do
    begin
      LNode := LStack.Last;
      LStack.Delete(LStack.Count - 1);
      if LM.ExtRefMap.TryGetValue(LNode, LExt) then
        Bind(LExt.UnitId, LExt.Sym)
      else if (LNode <= High(LM.RefMap)) and (LM.RefMap[LNode] <> NIL_SYM) then
        Bind(AMid, LM.RefMap[LNode]);
      LChild := LM.Tree.Nodes[LNode].FirstChild;
      while LChild <> NIL_NODE do
      begin
        LStack.Add(LChild);
        LChild := LM.Tree.Nodes[LChild].NextSibling;
      end;
    end;
  end;

begin
  LKey := (Int64(AMid) shl 32) or Cardinal(ASym);
  if FInline.TryGetValue(LKey, Result) then
    Exit;
  FInline.Add(LKey, nil);
  LUnits := TDictionary<Integer, Boolean>.Create;
  LNested := TList<Int64>.Create;
  LStack := TList<Integer>.Create;
  LLight := TDictionary<Integer, Boolean>.Create;
  try
    // A light unit's routine has no body here: what its expansion needs is
    // not known - recorded, for the doubt and for LintPromotions.
    if IsLight(AMid) then
    begin
      LLight.AddOrSetValue(AMid, True);
      FLightNeeded.AddOrSetValue(AMid, True);
    end;
    LImpl := ImplNodeOf(AMid, ASym);
    LM := FProj.Model(AMid);
    LDecl := RoutineNodeOf(LM, ASym);
    if LDecl <> NIL_NODE then
      Walk(LDecl);
    if (LImpl <> NIL_NODE) and (LImpl <> LDecl) then
      Walk(LImpl);
    for var LInner in LNested do
      if LInner <> LKey then
      begin
        for var LU in InlineDeps(LInner shr 32, Integer(LInner and $FFFFFFFF)) do
          LUnits.AddOrSetValue(LU, True);
        for var LU in InlineLightOf(LInner) do
          LLight.AddOrSetValue(LU, True);
      end;
    Result := LUnits.Keys.ToArray;
    if LLight.Count > 0 then
      FInlineLight.AddOrSetValue(LKey, LLight.Keys.ToArray);
  finally
    LLight.Free;
    LStack.Free;
    LNested.Free;
    LUnits.Free;
  end;
  FInline[LKey] := Result;
end;

function TUsesLint.FormInfo(const AFile: string): TLintFormInfo;
var
  LKey: string;
  LDoc: IPasDfmDoc;
begin
  LKey := LowerCase(AFile);
  if FForms.TryGetValue(LKey, Result) then
    Exit;
  Result := Default(TLintFormInfo);
  if FileExists(AFile) then
  begin
    LDoc := PasDfmLoad(AFile);
    if (LDoc <> nil) and (LDoc.Doc.Error = '') then
    begin
      Result.Valid := True;
      for var LI := 0 to High(LDoc.Doc.Idents) do
        if LDoc.Doc.Idents[LI].Role = dirClassName then
        begin
          if Result.Classes = nil then
            Result.RootClass := LDoc.Doc.IdentText(LI);
          Result.Classes := Result.Classes +
            [PasFoldName(LDoc.Doc.IdentText(LI))];
        end;
    end;
  end;
  FForms.Add(LKey, Result);
end;

function TUsesLint.InlineLightOf(AKey: Int64): TArray<Integer>;
begin
  if not FInlineLight.TryGetValue(AKey, Result) then
    Result := nil;
end;

// The class type ANameLower names in unit AMid - its own interface first,
// then its `uses` (a form file names classes the way the unit sees them);
// XNil when it names none.
function TUsesLint.ClassTypeIn(AMid: Integer;
  const ANameLower: string): TSemaXType;
var
  LM: TPasSemaModel;
  LSym, LRMid, LRSym: Integer;
begin
  Result := XNil;
  LM := FProj.Model(AMid);
  if LM.InterfaceScope <> NIL_SCOPE then
  begin
    LSym := LM.Resolve(LM.InterfaceScope, ANameLower);
    if (LSym <> NIL_SYM) and (LM.Symbols[LSym].Kind = skType) then
      Exit(XPlain(AMid, LSym));
  end;
  if FProj.ResolveRealDecl(AMid, ANameLower, LRMid, LRSym) and
     (FProj.Model(LRMid).Symbols[LRSym].Kind = skType) then
    Result := XPlain(LRMid, LRSym);
end;

{ The units the IDE's designer puts back into `uses` when it saves the form
  of unit AMid (AFormFile, whose class names are AClasses): the unit of
  every class each component descends from, and of every component of every
  form it inherits - though dcc needs none of them. Vcl.ImgList and
  System.ImageList for a TImageList, System.Actions for a TActionList,
  Vcl.ToolWin for a TToolBar; and for a form inheriting one that holds a
  component, that component's unit and its ancestors' too, although the
  form's own file does not name it (a descendant's file holds only what it
  changes). Removing one changes nothing a save does not undo, and the
  undoing rewrites the clause under whoever removed it: on a client's main
  form ten of the seventeen entries removed came back on the first save
  (0.93.3), and on a dialog three units of components on its third
  ancestor form did (0.93.4).

  Each class is bound in the unit whose form file names it, then climbed
  (AncestorOfX). A class on the way that is the ROOT of a form file of its
  own unit - an ancestor form, a frame - adds that file's classes, bound in
  that unit; each form file is read once. }
function TUsesLint.DesignerUnits(AMid: Integer; const AFormFile: string;
  const AClasses: TArray<string>): TDictionary<Integer, Boolean>;
var
  LQueue: TList<TPair<Integer, string>>;
  LSeen: TDictionary<string, Boolean>;
  LX: TSemaXType;
  LAt, LDepth: Integer;
  LFile: string;
  LInfo: TLintFormInfo;
begin
  Result := TDictionary<Integer, Boolean>.Create;
  LQueue := TList<TPair<Integer, string>>.Create;
  LSeen := TDictionary<string, Boolean>.Create;
  try
    LSeen.Add(LowerCase(AFormFile), True);
    for var LClass in AClasses do
      LQueue.Add(TPair<Integer, string>.Create(AMid, LClass));
    LAt := 0;
    while LAt < LQueue.Count do
    begin
      LX := ClassTypeIn(LQueue[LAt].Key, LQueue[LAt].Value);
      Inc(LAt);
      LDepth := 0;
      while XValid(LX) and (LDepth < 64) do
      begin
        Result.AddOrSetValue(LX.UnitId, True);
        for var LExt in ['.dfm', '.fmx'] do
        begin
          LFile := ChangeFileExt(FProj.ModelFile(LX.UnitId), LExt);
          if LSeen.ContainsKey(LowerCase(LFile)) then
            Continue;
          LInfo := FormInfo(LFile);
          // The file's first class is its root object's: only a form file
          // whose root IS this class holds components this form inherits.
          if not LInfo.Valid or not SameText(LInfo.RootClass,
             FProj.Model(LX.UnitId).Symbols[LX.Sym].Name) then
            Continue;
          LSeen.Add(LowerCase(LFile), True);
          for var LClass in LInfo.Classes do
            LQueue.Add(TPair<Integer, string>.Create(LX.UnitId, LClass));
        end;
        if not Hydrated(LX.UnitId) then
          Break;
        LX := FProj.AncestorOfX(LX);
        Inc(LDepth);
      end;
    end;
  finally
    LSeen.Free;
    LQueue.Free;
  end;
end;

// loAfterRows' map (FDeadAt): each row's declaration - the routine, type,
// property or constant node its name sits in; a `var` list only when every
// name of it is a row - and a routine's body apart from its heading; a member
// of a row type goes with that type's row (the outermost one). Rows of units
// not in AMids are passed over: an entry is weighed against its own unit's.
procedure TUsesLint.SetDeadRows(const ARows: TArray<TPasUnusedSymbol>;
  const AMids: TArray<Integer>);
var
  LIn: TDictionary<Integer, Boolean>;
  LNamed: TDictionary<string, Integer>;   // 'unit id|lower name' -> row
  LDeclNodes: TDictionary<Int64, Boolean>;   // every row's name node
  LM: TPasSemaModel;
  LR: TPasUnusedSymbol;
  LNode, LOwner, LIdx, LC, LImpl: Integer;
  LName: string;
  LAll: Boolean;

  function Placed(const ARow: TPasUnusedSymbol): Boolean;
  begin
    Result := LIn.ContainsKey(ARow.UnitId) and Hydrated(ARow.UnitId) and
      (ARow.Sym >= 0) and (ARow.Sym < FProj.Model(ARow.UnitId).SymCount) and
      (FProj.Model(ARow.UnitId).Symbols[ARow.Sym].DeclNode <> NIL_NODE);
  end;

begin
  FDeadRows := ARows;
  if not FDeadShared then
    FDeadAt.Free;
  FDeadShared := False;
  FDeadAt := TDictionary<Int64, Integer>.Create;
  LIn := TDictionary<Integer, Boolean>.Create;
  LNamed := TDictionary<string, Integer>.Create;
  LDeclNodes := TDictionary<Int64, Boolean>.Create;
  try
    for var LMid in AMids do
      LIn.AddOrSetValue(LMid, True);
    for var LI := 0 to High(ARows) do
      if Placed(ARows[LI]) then
      begin
        LNamed.AddOrSetValue(IntToStr(ARows[LI].UnitId) + '|' +
          LowerCase(ARows[LI].Name), LI);
        LDeclNodes.AddOrSetValue(K64(ARows[LI].UnitId, FProj.Model(
          ARows[LI].UnitId).Symbols[ARows[LI].Sym].DeclNode), True);
      end;
    for var LI := 0 to High(ARows) do
    begin
      LR := ARows[LI];
      if not Placed(LR) then
        Continue;
      LM := FProj.Model(LR.UnitId);
      LOwner := LI;
      LName := LR.Name;
      while LName.Contains('.') do
      begin
        LName := Copy(LName, 1, LName.LastIndexOf('.'));
        if LNamed.TryGetValue(IntToStr(LR.UnitId) + '|' + LowerCase(LName),
          LIdx) then
          LOwner := LIdx;
      end;
      LNode := LM.Symbols[LR.Sym].DeclNode;
      while (LNode <> NIL_NODE) and not (LM.Tree.Nodes[LNode].Kind in
        [nkRoutine, nkTypeDecl, nkConstDecl, nkVarDecl, nkPropertyDecl]) do
        LNode := LM.Tree.Nodes[LNode].Parent;
      if LNode = NIL_NODE then
        Continue;
      // `A, B: TFoo`: the type goes only when both names do.
      if LM.Tree.Nodes[LNode].Kind in [nkVarDecl, nkConstDecl] then
      begin
        LAll := True;
        LC := LM.Tree.Nodes[LNode].FirstChild;
        while LC <> NIL_NODE do
        begin
          if (nfName in LM.Tree.Nodes[LC].Flags) and
             not LDeclNodes.ContainsKey(K64(LR.UnitId, LC)) then
            LAll := False;
          LC := LM.Tree.Nodes[LC].NextSibling;
        end;
        if not LAll then
          Continue;
      end;
      FDeadAt.AddOrSetValue(K64(LR.UnitId, LNode), LOwner);
      if LR.Kind = skRoutine then
      begin
        LImpl := ImplNodeOf(LR.UnitId, LR.Sym);
        if (LImpl <> NIL_NODE) and (LImpl <> LNode) then
          FDeadAt.AddOrSetValue(K64(LR.UnitId, LImpl), LOwner);
      end;
    end;
  finally
    LDeclNodes.Free;
    LNamed.Free;
    LIn.Free;
  end;
end;

// The row (an FDeadRows index) the node ANode of model AMid sits in, -1 for
// none: the nearest of its ancestors FDeadAt holds - a nested routine goes
// with the routine it is nested in.
function TUsesLint.DeadRowOf(LM: TPasSemaModel; AMid, ANode: Integer): Integer;
var
  LN: Integer;
begin
  if FDeadAt <> nil then
  begin
    LN := ANode;
    while LN <> NIL_NODE do
    begin
      if FDeadAt.TryGetValue(K64(AMid, LN), Result) then
        Exit;
      LN := LM.Tree.Nodes[LN].Parent;
    end;
  end;
  Result := -1;
end;

procedure TUsesLint.CheckUnit(AMid: Integer; AEdges: Boolean);
var
  LM: TPasSemaModel;
  LEntries: TList<TLintEntry>;
  LByName: TDictionary<string, Integer>;
  LByUnit, LBySym: TDictionary<Integer, Integer>;
  LOrphans: TList<TPair<Integer, TPasExtRef>>;
  LImplSec, LImplTok, LE, LNode, LSym, LLine: Integer;
  LInIface: Boolean;
  LEntry: TLintEntry;
  LKey, LName, LFile, LFormFile, LText: string;
  LDoc: IPasDfmDoc;
  LFormWords: TDictionary<string, Integer>;
  LUnbound: TDictionary<string, Integer>;
  LSkipped: TDictionary<string, TLintPlace>;
  LOverCalls: TDictionary<string, Integer>;   // called routine name -> a call
  LOverLive, LOver: TDictionary<string, Integer>;   // the calls in no row
  LNames: TDictionary<string, Integer>;
  LInline: TDictionary<Integer, Boolean>;   // units inline expansions need
  LInlineLight: TArray<string>;   // light units whose expansions are unknown
  LExtM: TPasSemaModel;
  LKeys: TArray<Int64>;
  LRow: TPasUnusedUse;
  LFormClasses: TArray<string>;   // the class names the form file streams
  LDesign: TDictionary<Integer, Boolean>;
  LByIdx: Integer;

  // A use of the entry at ANode of LM (NIL_NODE: a use placed nowhere in
  // the unit's code - its form file - which no row takes away).
  procedure MarkUse(AIdx: Integer; ANode: Integer);
  var
    LX: TLintEntry;
    LDead: Integer;
  begin
    LX := LEntries[AIdx];
    LX.Used := True;
    LDead := -1;
    if (FDeadAt <> nil) and not AEdges and (ANode <> NIL_NODE) then
      LDead := DeadRowOf(LM, AMid, ANode);
    if LDead < 0 then
    begin
      LX.Live := True;
      LX.ByRows := nil;
    end
    else if not LX.Live then
    begin
      for var LB in LX.ByRows do
        if LB = LDead then
          Exit;
      LX.ByRows := LX.ByRows + [LDead];
    end;
    LEntries[AIdx] := LX;
  end;

  procedure AddDoubt(AIdx: Integer; const AText: string);
  var
    LX: TLintEntry;
  begin
    LX := LEntries[AIdx];
    if MatchText(AText, LX.Doubts) then
      Exit;
    LX.Doubts := LX.Doubts + [AText];
    LEntries[AIdx] := LX;
  end;

begin
  if not Hydrated(AMid) then
    Exit;
  LM := FProj.Model(AMid);
  // A program, a library, a package: its uses are its contents - but which
  // of them the build would still take in is a question of reach. A
  // package's `contains` is never optional.
  if (ModuleChild(LM, nkInterfaceSec) = NIL_NODE) and (not AEdges or
    (ModuleNode(LM) = NIL_NODE) or
    (LM.Tree.Nodes[ModuleNode(LM)].Kind in [nkUnit, nkPackage])) then
    Exit;
  LImplSec := ModuleChild(LM, nkImplementationSec);
  if LImplSec = NIL_NODE then
    LImplTok := MaxInt
  else
    LImplTok := LM.Tree.Nodes[LImplSec].FirstToken;
  LEntries := TList<TLintEntry>.Create;
  LByName := TDictionary<string, Integer>.Create;
  LByUnit := TDictionary<Integer, Integer>.Create;
  LBySym := TDictionary<Integer, Integer>.Create;
  LOrphans := TList<TPair<Integer, TPasExtRef>>.Create;
  LUnbound := nil;
  LSkipped := nil;
  LOverCalls := nil;
  LOverLive := nil;
  LFormWords := nil;
  LFormClasses := nil;
  try
    for var LU in LM.UsesList do
    begin
      if (LU.UnitId < 0) or (LU.NameNode = NIL_NODE) then
        Continue;
      LKey := PasFoldName(LU.NameFull);
      if LByName.ContainsKey(LKey) then
        Continue;   // listed twice (E2004): one entry
      LEntry := Default(TLintEntry);
      LEntry.Name := LU.NameFull;
      LEntry.NameNode := LU.NameNode;
      LEntry.UnitId := LU.UnitId;
      LEntry.Sym := LU.Sym;
      LEntry.InInterface := LM.Tree.Nodes[LU.NameNode].FirstToken < LImplTok;
      LE := LEntries.Add(LEntry);
      LByName.Add(LKey, LE);
      LByUnit.AddOrSetValue(LU.UnitId, LE);
      if LU.Sym <> NIL_SYM then
        LBySym.AddOrSetValue(LU.Sym, LE);
    end;
    if LEntries.Count = 0 then
      Exit;

    // What the unit binds to each entry. An interface name needs an
    // interface entry; the implementation sees both.
    for var LPair in LM.ExtRefMap do
    begin
      if not NeedsItsUnit(LPair.Value) then
        Continue;
      LInIface := LM.Tree.Nodes[LPair.Key].FirstToken < LImplTok;
      if LByUnit.TryGetValue(LPair.Value.UnitId, LE) and
         (LEntries[LE].InInterface or not LInIface) then
        MarkUse(LE, LPair.Key)
      else if (LPair.Value.UnitId <> AMid) and not MatchText(FProj.Model(
        LPair.Value.UnitId).UnitNameLower, ['system', 'sysinit']) then
        LOrphans.Add(LPair);
    end;
    // A name bound to a unit not in `uses` came through one that is: an
    // alias of it there, which the index binds through to what it names; or
    // a name of the interface bound to a unit of the implementation `uses`.
    // Every listed unit declaring the name is credited.
    for var LPair in LOrphans do
    begin
      LName := FProj.Model(LPair.Value.UnitId).Symbols[
        LPair.Value.Sym].NameLower;
      LInIface := LM.Tree.Nodes[LPair.Key].FirstToken < LImplTok;
      for LE := 0 to LEntries.Count - 1 do
        if not LEntries[LE].Live and
           (LEntries[LE].InInterface or not LInIface) and
           NamesOf(LEntries[LE].UnitId).ContainsKey(LName) then
          MarkUse(LE, LPair.Key);
    end;
    // `Unit.Name`: the qualifier binds to the uses entry itself.
    if LBySym.Count > 0 then
      for LNode := 0 to High(LM.RefMap) do
      begin
        LSym := LM.RefMap[LNode];
        if (LSym <> NIL_SYM) and LBySym.TryGetValue(LSym, LE) and
           not LEntries[LE].Live and not InUsesClause(LM, LNode) then
          MarkUse(LE, LNode);
      end;
    // The unit's form file naming a declaration of a listed unit - a
    // component class, a link to another module's component (`PopupMenu =
    // dmData.pmMain`) - uses it: the designer keeps such a unit in `uses`,
    // and a class a form streams must be linked in.
    LFile := FProj.ModelFile(AMid);
    for var LExt in ['.dfm', '.fmx'] do
      if (LFormWords = nil) and FileExists(ChangeFileExt(LFile, LExt)) then
      begin
        LDoc := PasDfmLoad(ChangeFileExt(LFile, LExt));
        if (LDoc = nil) or (LDoc.Doc.Error <> '') then
          Continue;
        LFormFile := ChangeFileExt(LFile, LExt);
        LFormWords := TDictionary<string, Integer>.Create;
        for var LI := 0 to High(LDoc.Doc.Idents) do
        begin
          if LDoc.Doc.Idents[LI].Role = dirClassName then
            LFormClasses := LFormClasses + [PasFoldName(LDoc.Doc.IdentText(LI))];
          if (LDoc.Doc.Idents[LI].Role = dirClassName) or
             ((LDoc.Doc.Idents[LI].Role = dirValue) and
             (LDoc.Doc.Idents[LI].Seg = 0) and
             (LDoc.Doc.Idents[LI].SegCount > 1)) then
            LFormWords.TryAdd(PasFoldName(LDoc.Doc.IdentText(LI)),
              LDoc.Doc.LineOf(LDoc.Doc.Idents[LI].Offset));
        end;
      end;
    if LFormWords <> nil then
      for LE := 0 to LEntries.Count - 1 do
        if not LEntries[LE].Live then
        begin
          LNames := NamesOf(LEntries[LE].UnitId);
          for var LW in LFormWords do
            if LNames.ContainsKey(LW.Key) then
            begin
              MarkUse(LE, NIL_NODE);
              Break;
            end;
        end;
    // What the IDE's designer puts back into `uses` on the next save - see
    // DesignerUnits.
    if LFormClasses <> nil then
    begin
      LDesign := DesignerUnits(AMid, LFormFile, LFormClasses);
      try
        for LE := 0 to LEntries.Count - 1 do
          if not LEntries[LE].Live and
             LDesign.ContainsKey(LEntries[LE].UnitId) then
            MarkUse(LE, NIL_NODE);
      finally
        LDesign.Free;
      end;
    end;
    // A unit the expansion of an inline routine called here needs - read or
    // written through a property too. Asked only while an entry is left: a
    // body's pairing hydrates the model declaring it.
    LInline := nil;
    LInlineLight := nil;
    for LEntry in LEntries do
      if not LEntry.Live then
      begin
        LInline := TDictionary<Integer, Boolean>.Create;
        Break;
      end;
    if LInline <> nil then
    begin
      for var LPair in LM.ExtRefMap do
      begin
        LExtM := FProj.Model(LPair.Value.UnitId);
        if (LPair.Value.Sym < 0) or (LPair.Value.Sym >= LExtM.SymCount) then
          Continue;
        LKeys := nil;
        case LExtM.Symbols[LPair.Value.Sym].Kind of
          skRoutine:
            if sfInline in LExtM.Symbols[LPair.Value.Sym].Flags then
              LKeys := [(Int64(LPair.Value.UnitId) shl 32) or
                Cardinal(LPair.Value.Sym)];
          skProperty:
            LKeys := InlineAccessors(LPair.Value.UnitId, LPair.Value.Sym);
        end;
        for var LK in LKeys do
        begin
          // Placed at the call: an expansion inside a row goes with it.
          for var LU in InlineDeps(LK shr 32, Integer(LK and $FFFFFFFF)) do
            if LByUnit.TryGetValue(LU, LE) and not LEntries[LE].Live then
              MarkUse(LE, LPair.Key);
          for var LU in InlineLightOf(LK) do
            if not MatchText(UnitNameOf(LU), LInlineLight) then
              LInlineLight := LInlineLight + [UnitNameOf(LU)];
        end;
      end;
      LInline.Free;
    end;

    // What may make a removal wrong.
    // An entry used only in rows (loAfterRows) is weighed as unused - it is,
    // once they go - and gets the doubt of each of them that has one.
    for LE := 0 to LEntries.Count - 1 do
    begin
      if LEntries[LE].Live then
        Continue;
      for var LB in LEntries[LE].ByRows do
        if FDeadRows[LB].Doubts <> nil then
          AddDoubt(LE, Format('%s, which needs it, has a doubt - %s',
            [FDeadRows[LB].Name, FDeadRows[LB].Doubts[0]]));
      LEntry := LEntries[LE];
      LNames := NamesOf(LEntry.UnitId);
      if LUnbound = nil then
        LUnbound := UnboundWords(LM);
      if LSkipped = nil then
        LSkipped := SkippedWordPlaces(LM);
      // A name bound to nothing here that the unit declares.
      for var LW in LUnbound do
        if LNames.ContainsKey(LW.Key) then
        begin
          NodePlace(LM, LW.Value, LText, LLine);
          AddDoubt(LE, Format('`%s` at %s:%d is bound to nothing and %s ' +
            'declares it', [LM.Tree.NodeText(LW.Value),
            ExtractFileName(LText), LLine, LEntry.Name]));
        end;
      // A branch not compiled here naming the unit or a name of it.
      LName := PasFoldName(LEntry.Name);
      if LName.Contains('.') then
        LName := Copy(LName, LName.LastIndexOf('.') + 2, MaxInt);
      for var LW in LSkipped do
        if LNames.ContainsKey(LW.Key) or (LW.Key = LName) then
          AddDoubt(LE, Format('a branch not compiled here names `%s` at ' +
            '%s:%d', [LW.Key, ExtractFileName(LW.Value.FilePath),
            LW.Value.Line]));
      // A routine of another unit called here that this unit declares too:
      // dcc picks among the overloads of every unit in scope, and PasTree's
      // pick may not be its.
      // An entry going with rows (loAfterRows) is removed with them: the
      // calls they make go too, only the others are weighed (LOverLive).
      if LOverCalls = nil then
      begin
        LOverCalls := TDictionary<string, Integer>.Create;
        LOverLive := TDictionary<string, Integer>.Create;
        for var LPair in LM.ExtRefMap do
          if NeedsItsUnit(LPair.Value) and (FProj.Model(
            LPair.Value.UnitId).Symbols[LPair.Value.Sym].Kind = skRoutine) then
          begin
            LOverCalls.TryAdd(FProj.Model(LPair.Value.UnitId).Symbols[
              LPair.Value.Sym].NameLower, LPair.Key);
            if DeadRowOf(LM, AMid, LPair.Key) < 0 then
              LOverLive.TryAdd(FProj.Model(LPair.Value.UnitId).Symbols[
                LPair.Value.Sym].NameLower, LPair.Key);
          end;
      end;
      LOver := LOverCalls;
      if LEntry.ByRows <> nil then
        LOver := LOverLive;
      for var LW in LOver do
        if LNames.TryGetValue(LW.Key, LSym) and
           (FProj.Model(LEntry.UnitId).Symbols[LSym].Kind = skRoutine) then
        begin
          NodePlace(LM, LW.Value, LText, LLine);
          AddDoubt(LE, Format('it declares an overload of `%s`, called at ' +
            '%s:%d - removed, the call may take another overload',
            [LM.Tree.NodeText(LW.Value), ExtractFileName(LText), LLine]));
        end;
      // An inline routine of a light unit called here: what its expansion
      // needs is not known, so any entry may be what it needs - the safe
      // side; LintPromotions names the units whose promotion settles it.
      if LInlineLight <> nil then
        AddDoubt(LE, Format('the expansion of an inline routine of %s ' +
          'called here is not known (analyzed interface-only) - it may ' +
          'need this unit', [NamedList(LInlineLight, MAX_NAMED)]));
      if not AEdges then
      begin
        LText := DropsText(AMid, LEntry.UnitId, LName);
        if LText <> '' then
          AddDoubt(LE, LText);
        if LName <> '' then
          AddDoubt(LE, LName);
      end;
    end;

    if AEdges then
    begin
      for LEntry in LEntries do
        // A unit with a global initialization stays reached: the program
        // keeps it for what it registers, and so keeps what it lists.
        if not LEntry.Used and (LEntry.Doubts = nil) and
           not ((loHideGlobalInit in FOptions) and
           GlobalInit(LEntry.UnitId)) then
          FDeadEdges.AddOrSetValue((Int64(AMid) shl 32) or
            Cardinal(LEntry.UnitId), True);
      Exit;
    end;
    for LEntry in LEntries do
    begin
      if LEntry.Live or not EntryHit(LM, LEntry.NameNode, LRow.Hit) then
        Continue;
      // The entry's own unit whether or not the program still reaches it
      // another way: it is in this `uses` for what it registers.
      if (loHideGlobalInit in FOptions) and
         (GlobalInit(LEntry.UnitId) or
         DropsGlobalInit(AMid, LEntry.UnitId)) then
        Continue;
      LRow.UnitName := LEntry.Name;
      LRow.InInterface := LEntry.InInterface;
      LRow.Doubts := LEntry.Doubts;
      LRow.By := nil;
      // An index, not `for var LB in LEntry.ByRows`: dcc64 35.0 and 36.0
      // with optimization dropped the copy of LRow.By into the open-array
      // temporary MatchText is passed, which was then read unwritten - a
      // string at $FFFFFFFFFFFFFFFF, an access violation in pastree-mcp's
      // lint built by 22.0 on any row with a By. -$O- and dcc 37.0 were
      // right; it took this routine's whole load of temporaries (a short
      // program of the same loops compiles right). Keep this loop plain.
      for LByIdx := 0 to High(LEntry.ByRows) do
        if not MatchText(FDeadRows[LEntry.ByRows[LByIdx]].Name, LRow.By) then
          LRow.By := LRow.By + [FDeadRows[LEntry.ByRows[LByIdx]].Name];
      TArray.Sort<string>(LRow.By, TIStringComparer.Ordinal);
      FRows.Add(LRow);
      FRowEdges.Add(K64(AMid, LEntry.UnitId));
    end;
  finally
    LFormWords.Free;
    LOverLive.Free;
    LOverCalls.Free;
    LSkipped.Free;
    LUnbound.Free;
    LOrphans.Free;
    LBySym.Free;
    LByUnit.Free;
    LByName.Free;
    LEntries.Free;
  end;
end;

// CheckUnit(AMid, AEdges) of every unit of AMids, into ALint - on the
// analysis's pool (TPasSemaProject.ParallelRun): the units in contiguous
// slices, each checked by a lint of its own (its own caches; one lock for
// what writes outside a lint), then merged in the slices' order - the rows
// as one loop adds them, the light units and the dead edges as sets.
// Single-threaded, or a few units: ALint checks them itself.
procedure CheckUnits(ALint: TUsesLint; const AMids: TArray<Integer>;
  AEdges: Boolean);
var
  LMids: TArray<Integer>;
  LLints: TArray<TUsesLint>;
  LLock: TObject;
  LStripes: TArray<TObject>;
  LK, LN: Integer;
begin
  LMids := nil;
  for var LMid in AMids do
    if (LMid >= 0) and (LMid < ALint.FProj.ModelCount) then
      LMids := LMids + [LMid];
  LN := Length(LMids);
  LK := Min(LN div 8, 2 * Max(1, TThreadPool.Default.MaxWorkerThreads));
  if ALint.FProj.SingleThreaded or (LK < 2) then
  begin
    for var LMid in LMids do
      ALint.CheckUnit(LMid, AEdges);
    Exit;
  end;
  // The units' own text, read by each check: hydrated here, in parallel.
  ALint.FProj.HydrateModels(LMids);
  LLock := TObject.Create;
  SetLength(LStripes, 64);
  for var LI := 0 to High(LStripes) do
    LStripes[LI] := TObject.Create;
  SetLength(LLints, LK);
  try
    for var LI := 0 to LK - 1 do
    begin
      LLints[LI] := TUsesLint.Create(ALint.FNav);
      LLints[LI].FOptions := ALint.FOptions;
      LLints[LI].FLock := LLock;
      LLints[LI].FStripes := LStripes;
      // One walk past the loaded models for all of them: what one scans of
      // the units nobody loaded, the others find done.
      LLints[LI].FNLOut.Free;
      LLints[LI].FNLPaths.Free;
      LLints[LI].FNLNodes.Free;
      LLints[LI].FNLOut := ALint.FNLOut;
      LLints[LI].FNLPaths := ALint.FNLPaths;
      LLints[LI].FNLNodes := ALint.FNLNodes;
      LLints[LI].FNLShared := True;
      LLints[LI].FSharedEffect := ALint.FEffect;
      LLints[LI].FDeadAt := ALint.FDeadAt;
      LLints[LI].FDeadRows := ALint.FDeadRows;
      LLints[LI].FDeadShared := True;
    end;
    ALint.FProj.ParallelRun(LK - 1,
      procedure(ASlice: Integer)
      begin
        for var LI := LN * ASlice div LK to LN * (ASlice + 1) div LK - 1 do
          LLints[ASlice].CheckUnit(LMids[LI], AEdges);
      end);
    for var LLint in LLints do
    begin
      ALint.FRows.AddRange(LLint.FRows);
      ALint.FRowEdges.AddRange(LLint.FRowEdges);
      for var LMid in LLint.FLightNeeded.Keys do
        ALint.FLightNeeded.AddOrSetValue(LMid, True);
      for var LPath in LLint.FLoadNeeded.Keys do
        ALint.FLoadNeeded.AddOrSetValue(LPath, True);
      for var LEdge in LLint.FDeadEdges.Keys do
        ALint.FDeadEdges.AddOrSetValue(LEdge, True);
    end;
  finally
    for var LLint in LLints do
      LLint.Free;
    for var LStripe in LStripes do
      LStripe.Free;
    LLock.Free;
  end;
end;

{ ---- removed together ---- }

function TPasUsesGraph.Worlds(
  ARoot: Integer): TArray<TDictionary<Int64, Boolean>>;
begin
  Result := [nil];
end;

procedure WeighRemovedTogether(const AGraphs: TArray<TPasUsesGraph>;
  var ARows: TArray<TPasTogetherRow>);
var
  LSkip: TDictionary<Int64, Integer>;
  LFull, LLess, LLost, LKept: TArray<Boolean>;
  LChanged, LAny: Boolean;
  LFrom, LTarget, LR: Integer;
  LG: TPasUsesGraph;
  LName: string;
begin
  LSkip := TDictionary<Int64, Integer>.Create;
  try
    repeat
      LChanged := False;
      for var LGi := 0 to High(AGraphs) do
      begin
        LG := AGraphs[LGi];
        // The edges removed in this graph, as the rows stand now: a row held
        // in an earlier graph or round is kept.
        LSkip.Clear;
        for LR := 0 to High(ARows) do
          if not ARows[LR].Held then
            for var LE in ARows[LR].Edges do
              if LE.Graph = LGi then
                LSkip.AddOrSetValue((Int64(LE.From) shl 32) or
                  Cardinal(LE.Target), LR);
        if LSkip.Count = 0 then
          Continue;
        for var LRoot in LG.Roots do
          for var LWorld in LG.Worlds(LRoot) do
          begin
            LFull := LG.FullReach(LRoot, LWorld);
            LLess := LG.ReachWithout(LRoot, LSkip, LWorld);
            SetLength(LLost, Length(LFull));
            LAny := False;
            for var LMid := 0 to High(LFull) do
            begin
              LLost[LMid] := LFull[LMid] and not LLess[LMid];
              if LLost[LMid] and (LG.LinkEffect(LMid) <> '') then
                LAny := True;
            end;
            if not LAny then
              Continue;
            // Light mode: what a library body may still reach is not lost.
            LKept := LG.KeptPastLoaded(LLess, LLost);
            if LKept <> nil then
            begin
              LAny := False;
              for var LMid := 0 to High(LKept) do
              begin
                if LKept[LMid] then
                  LLost[LMid] := False;
                if LLost[LMid] and (LG.LinkEffect(LMid) <> '') then
                  LAny := True;
              end;
              if not LAny then
                Continue;
            end;
            LName := LG.ProgramName(LRoot);
            // A removed edge whose importer stays and whose unit goes is a
            // last path to what that unit brings in.
            for var LPair in LSkip do
            begin
              LFrom := Integer(LPair.Key shr 32);
              LTarget := Integer(LPair.Key and $FFFFFFFF);
              if not LLess[LFrom] or not LLost[LTarget] then
                Continue;
              LR := LPair.Value;
              for var LU in LG.EffectsFrom(LTarget, LLost) do
                if not MatchText(LU, ARows[LR].Units) then
                  ARows[LR].Units := ARows[LR].Units + [LU];
              if Length(ARows[LR].Units) = 0 then
                Continue;
              if not MatchText(LName, ARows[LR].Programs) then
                ARows[LR].Programs := ARows[LR].Programs + [LName];
              if not ARows[LR].Held then
              begin
                ARows[LR].Held := True;
                LChanged := True;
              end;
            end;
          end;
      end;
    until not LChanged;
  finally
    LSkip.Free;
  end;
end;

type
  // A uses lint's analysis as WeighRemovedTogether walks it (loTogether):
  // its programs, its edges, its link effects. A light unit's effect is not
  // known: it counts as one, and goes to the lint's light units - the demand
  // makes it full and the next round reads it.
  TLintGraph = class(TPasUsesGraph)
  private
    FLint: TUsesLint;
  public
    constructor Create(ALint: TUsesLint);
    function Roots: TArray<Integer>; override;
    function FullReach(ARoot: Integer;
      AAlso: TDictionary<Int64, Boolean>): TArray<Boolean>; override;
    function ReachWithout(ARoot: Integer; ASkip: TDictionary<Int64, Integer>;
      AAlso: TDictionary<Int64, Boolean>): TArray<Boolean>; override;
    function LinkEffect(AMid: Integer): string; override;
    function KeptPastLoaded(const ALess,
      ALost: TArray<Boolean>): TArray<Boolean>; override;
    function EffectsFrom(AStart: Integer;
      const ALost: TArray<Boolean>): TArray<string>; override;
    function ProgramName(ARoot: Integer): string; override;
  end;

constructor TLintGraph.Create(ALint: TUsesLint);
begin
  inherited Create;
  FLint := ALint;
end;

function TLintGraph.Roots: TArray<Integer>;
begin
  Result := FLint.FRoots;
end;

function TLintGraph.FullReach(ARoot: Integer;
  AAlso: TDictionary<Int64, Boolean>): TArray<Boolean>;
begin
  // One world (Worlds' default): AAlso is nil.
  Result := FLint.FullReach(ARoot);
end;

function TLintGraph.ReachWithout(ARoot: Integer;
  ASkip: TDictionary<Int64, Integer>;
  AAlso: TDictionary<Int64, Boolean>): TArray<Boolean>;
var
  LQueue: TList<Integer>;
  LAt, LU: Integer;
  LKey: Int64;
begin
  FLint.BuildGraph;
  Result := nil;
  SetLength(Result, FLint.FProj.ModelCount);
  LQueue := TList<Integer>.Create;
  try
    Result[ARoot] := True;
    LQueue.Add(ARoot);
    LAt := 0;
    while LAt < LQueue.Count do
    begin
      LU := LQueue[LAt];
      for var LE := FLint.FStart[LU] to FLint.FStart[LU + 1] - 1 do
      begin
        LKey := (Int64(LU) shl 32) or Cardinal(FLint.FEdges[LE]);
        if not Result[FLint.FEdges[LE]] and not ASkip.ContainsKey(LKey) and
           not ((AAlso <> nil) and AAlso.ContainsKey(LKey)) then
        begin
          Result[FLint.FEdges[LE]] := True;
          LQueue.Add(FLint.FEdges[LE]);
        end;
      end;
      Inc(LAt);
    end;
  finally
    LQueue.Free;
  end;
end;

function TLintGraph.LinkEffect(AMid: Integer): string;
begin
  if FLint.IsLight(AMid) then
  begin
    FLint.FLightNeeded.AddOrSetValue(AMid, True);
    Exit('analyzed interface-only, its initialization not known');
  end;
  Result := FLint.LinkEffect(AMid);
end;

function TLintGraph.KeptPastLoaded(const ALess,
  ALost: TArray<Boolean>): TArray<Boolean>;
begin
  Result := FLint.KeptPastLoaded(ALess, ALost);
end;

function TLintGraph.EffectsFrom(AStart: Integer;
  const ALost: TArray<Boolean>): TArray<string>;
var
  LSeen: TArray<Boolean>;
  LQueue: TList<Integer>;
  LAt, LU: Integer;
begin
  Result := nil;
  FLint.BuildGraph;
  SetLength(LSeen, FLint.FProj.ModelCount);
  LQueue := TList<Integer>.Create;
  try
    LSeen[AStart] := True;
    LQueue.Add(AStart);
    LAt := 0;
    while LAt < LQueue.Count do
    begin
      LU := LQueue[LAt];
      if LinkEffect(LU) <> '' then
        Result := Result + [Format('%s (%s)', [FLint.UnitNameOf(LU),
          LinkEffect(LU)])];
      for var LE := FLint.FStart[LU] to FLint.FStart[LU + 1] - 1 do
        if ALost[FLint.FEdges[LE]] and not LSeen[FLint.FEdges[LE]] then
        begin
          LSeen[FLint.FEdges[LE]] := True;
          LQueue.Add(FLint.FEdges[LE]);
        end;
      Inc(LAt);
    end;
  finally
    LQueue.Free;
  end;
end;

function TLintGraph.ProgramName(ARoot: Integer): string;
begin
  Result := FLint.UnitNameOf(ARoot);
end;

// loTogether: ALint's rows weighed as removed together; a row held back
// gets the doubt that says what it would leave out.
procedure WeighRowsTogether(ALint: TUsesLint);
var
  LGraph: TLintGraph;
  LRows: TArray<TPasTogetherRow>;
  LEdge: TPasTogetherEdge;
  LRow: TPasUnusedUse;
begin
  if (ALint.FRoots = nil) or (ALint.FRows.Count = 0) then
    Exit;
  SetLength(LRows, ALint.FRows.Count);
  for var LI := 0 to ALint.FRows.Count - 1 do
  begin
    LEdge.Graph := 0;
    LEdge.From := Integer(ALint.FRowEdges[LI] shr 32);
    LEdge.Target := Integer(ALint.FRowEdges[LI] and $FFFFFFFF);
    LRows[LI].Edges := [LEdge];
    // A row that goes with unused declarations is not removed alone.
    LRows[LI].Held := (ALint.FRows[LI].Doubts <> nil) or
      (ALint.FRows[LI].By <> nil) or
      (Assigned(ALint.FKept) and ALint.FKept(ALint.FRows[LI]));
  end;
  LGraph := TLintGraph.Create(ALint);
  try
    WeighRemovedTogether([LGraph], LRows);
  finally
    LGraph.Free;
  end;
  for var LI := 0 to High(LRows) do
    if LRows[LI].Units <> nil then
    begin
      LRow := ALint.FRows[LI];
      LRow.Doubts := LRow.Doubts + [Format('removed together with the ' +
        'other unused entries no doubt holds back, it leaves %s out of %s - ' +
        'keep it, or another entry that says so', [NamedList(LRows[LI].Units,
        MAX_NAMED), NamedList(LRows[LI].Programs, MAX_NAMED)])];
      ALint.FRows[LI] := LRow;
    end;
end;

// FindUnreferencedUnits over a lint the caller owns (LintPromotions reads
// what it recorded).
function UnreferencedRows(LLint: TUsesLint; const AMids: TArray<Integer>;
  AOptions: TPasLintOptions): TArray<TPasUnreferencedUnit>;

  // Whether AMid, or a unit only it brings into the program (not live),
  // has a global initialization.
  function BringsGlobalInit(ALint: TUsesLint; AMid: Integer;
    const ALive: TArray<Boolean>): Boolean;
  var
    LSeen: TArray<Boolean>;
    LQueue: TList<Integer>;
    LAt, LU: Integer;
  begin
    Result := False;
    SetLength(LSeen, Length(ALive));
    LQueue := TList<Integer>.Create;
    try
      LSeen[AMid] := True;
      LQueue.Add(AMid);
      LAt := 0;
      while (LAt < LQueue.Count) and not Result do
      begin
        LU := LQueue[LAt];
        Result := ALint.GlobalInit(LU);
        for var LE := ALint.FStart[LU] to ALint.FStart[LU + 1] - 1 do
          if not ALive[ALint.FEdges[LE]] and not LSeen[ALint.FEdges[LE]] then
          begin
            LSeen[ALint.FEdges[LE]] := True;
            LQueue.Add(ALint.FEdges[LE]);
          end;
        Inc(LAt);
      end;
    finally
      LQueue.Free;
    end;
  end;

var
  LLive: TArray<Boolean>;
  LRows: TList<TPasUnreferencedUnit>;
  LRow: TPasUnreferencedUnit;
  LM: TPasSemaModel;
  LMod, LName: Integer;
  LProj: TPasSemaProject;
  LSeeds: TArray<Integer>;
  LQueue: TList<Integer>;
  LAt, LU: Integer;
begin
  LProj := LLint.FProj;
  LRows := TList<TPasUnreferencedUnit>.Create;
  try
    LLint.FOptions := AOptions;
    CheckUnits(LLint, LLint.FRoots + AMids, True);
    LLive := LLint.LiveUnits;
    // A unit kept for its global initialization - its own, or one only it
    // brings in - is not reported, and it keeps what it really uses: the
    // seeds first (against the live set as computed), then their reach over
    // the edges that are not dead.
    if loHideGlobalInit in AOptions then
    begin
      LSeeds := nil;
      for var LMid in AMids do
        if (LMid >= 0) and (LMid < LProj.ModelCount) and not LLive[LMid] and
           BringsGlobalInit(LLint, LMid, LLive) then
          LSeeds := LSeeds + [LMid];
      LQueue := TList<Integer>.Create;
      try
        for var LMid in LSeeds do
        begin
          LLive[LMid] := True;
          LQueue.Add(LMid);
        end;
        LAt := 0;
        while LAt < LQueue.Count do
        begin
          LU := LQueue[LAt];
          for var LE := LLint.FStart[LU] to LLint.FStart[LU + 1] - 1 do
            if not LLive[LLint.FEdges[LE]] and
               not LLint.FDeadEdges.ContainsKey((Int64(LU) shl 32) or
               Cardinal(LLint.FEdges[LE])) then
            begin
              LLive[LLint.FEdges[LE]] := True;
              LQueue.Add(LLint.FEdges[LE]);
            end;
          Inc(LAt);
        end;
      finally
        LQueue.Free;
      end;
    end;
    for var LMid in AMids do
    begin
      if (LMid < 0) or (LMid >= LProj.ModelCount) or LLive[LMid] or
         not LProj.EnsureHydrated(LMid) then
        Continue;
      LM := LProj.Model(LMid);
      LMod := ModuleNode(LM);
      if (LMod = NIL_NODE) or (LM.Tree.Nodes[LMod].Kind <> nkUnit) then
        Continue;
      LName := LM.Tree.Nodes[LMod].FirstChild;
      LRow := Default(TPasUnreferencedUnit);
      if (LName = NIL_NODE) or not EntryHit(LM, LName, LRow.Hit) then
        Continue;
      LRow.UnitName := LLint.UnitNameOf(LMid);
      // One row per listing file, named with its extension: a program's
      // `.dpr` and a unit's `.pas` are told apart at a glance.
      for var LFrom := 0 to LProj.ModelCount - 1 do
        for var LE := LLint.FStart[LFrom] to LLint.FStart[LFrom + 1] - 1 do
          if (LLint.FEdges[LE] = LMid) and (LFrom <> LMid) then
          begin
            if LLint.FDeadEdges.ContainsKey((Int64(LFrom) shl 32) or
              Cardinal(LMid)) then
              LRow.ListedBy := LRow.ListedBy + [ExtractFileName(
                LProj.ModelFile(LFrom)) + ' (no name of it used)']
            else
              LRow.ListedBy := LRow.ListedBy + [ExtractFileName(
                LProj.ModelFile(LFrom)) + ' (itself unreferenced)'];
            Break;   // listed twice (E2004): one row
          end;
      TArray.Sort<string>(LRow.ListedBy, TIStringComparer.Ordinal);
      if LLint.IsLight(LMid) then
      begin
        LLint.FLightNeeded.AddOrSetValue(LMid, True);
        LRow.Doubts := ['it is analyzed interface-only - whether it has ' +
          'initialization, finalization or a resource a unit can be listed ' +
          'for is not known'];
      end
      else if LLint.LinkEffect(LMid) <> '' then
        LRow.Doubts := [Format('it has %s - a unit can be listed only for ' +
          'what that registers', [LLint.LinkEffect(LMid)])];
      LRows.Add(LRow);
    end;
    Result := LRows.ToArray;
  finally
    LRows.Free;
  end;
  TArray.Sort<TPasUnreferencedUnit>(Result,
    TComparer<TPasUnreferencedUnit>.Construct(
    function(const A, B: TPasUnreferencedUnit): Integer
    begin
      Result := CompareText(A.UnitName, B.UnitName);
      if Result = 0 then
        Result := CompareText(A.Hit.FilePath, B.Hit.FilePath);
    end));
end;

function FindUnreferencedUnits(ANav: TPasNavigator;
  const AMids: TArray<Integer>;
  AOptions: TPasLintOptions): TArray<TPasUnreferencedUnit>;
var
  LLint: TUsesLint;
begin
  LLint := TUsesLint.Create(ANav);
  try
    Result := UnreferencedRows(LLint, AMids, AOptions);
    ANav.NotSearched := LLint.FLightNeeded.Count + LLint.FLoadNeeded.Count;
  finally
    LLint.Free;
  end;
end;

// LintPromotions, and the not-loaded imports to take in light (ALoad,
// KeptPastLoaded's frontier), sorted. ARows: loAfterRows' unused
// declarations (nil: none) - the entries only they use are weighed too.
function LintNeeds(ANav: TPasNavigator; const AMids: TArray<Integer>;
  AOptions: TPasLintOptions; out ALoad: TArray<string>;
  const ARows: TArray<TPasUnusedSymbol> = nil): TArray<string>;
var
  LRowsLint, LUnrefLint: TUsesLint;
  LNeeded: TDictionary<Integer, Boolean>;
  LLoad: TDictionary<string, string>;
begin
  Result := nil;
  ALoad := nil;
  LLoad := TDictionary<string, string>.Create;
  LNeeded := TDictionary<Integer, Boolean>.Create;
  LRowsLint := TUsesLint.Create(ANav);
  LUnrefLint := TUsesLint.Create(ANav);
  try
    // Both reports, run as a host runs them; every light unit an answer had
    // to treat as unknown is recorded on the way.
    LRowsLint.FOptions := AOptions;
    if (loAfterRows in AOptions) and (ARows <> nil) then
      LRowsLint.SetDeadRows(ARows, AMids);
    CheckUnits(LRowsLint, AMids, False);
    if loTogether in AOptions then
      WeighRowsTogether(LRowsLint);
    LUnrefLint.FOptions := AOptions;
    UnreferencedRows(LUnrefLint, AMids, AOptions);
    for var LMid in LRowsLint.FLightNeeded.Keys do
      LNeeded.AddOrSetValue(LMid, True);
    for var LMid in LUnrefLint.FLightNeeded.Keys do
      LNeeded.AddOrSetValue(LMid, True);
    for var LMid in LNeeded.Keys do
      Result := Result + [ANav.Project.ModelFile(LMid)];
    for var LPath in LRowsLint.FLoadNeeded.Keys do
      LLoad.AddOrSetValue(LowerCase(LPath), LPath);
    for var LPath in LUnrefLint.FLoadNeeded.Keys do
      LLoad.AddOrSetValue(LowerCase(LPath), LPath);
    ALoad := LLoad.Values.ToArray;
  finally
    LUnrefLint.Free;
    LRowsLint.Free;
    LNeeded.Free;
    LLoad.Free;
  end;
  TArray.Sort<string>(Result, TIStringComparer.Ordinal);
  TArray.Sort<string>(ALoad, TIStringComparer.Ordinal);
end;

function LintPromotions(ANav: TPasNavigator; const AMids: TArray<Integer>;
  AOptions: TPasLintOptions): TArray<string>;
var
  LLoad: TArray<string>;
begin
  Result := LintNeeds(ANav, AMids, AOptions, LLoad);
end;

function DemandLint(ANav: TPasNavigator; const AMids: TArray<Integer>;
  AOptions: TPasLintOptions): TPasDemand;
var
  LLoad: TArray<string>;
  LSymbols: TPasDemand;
  LRows, LInRowTypes: TArray<TPasUnusedSymbol>;
  LSkips: TPasUnusedSkips;
begin
  if ANav.Project.LightCount = 0 then
    Exit(Default(TPasDemand));
  // loAfterRows searches the declarations first: their demand, and once it
  // is met the entries only the rows use are weighed as the lint will -
  // what removing them leaves out reads light units too.
  LRows := nil;
  LSymbols := Default(TPasDemand);
  if loAfterRows in AOptions then
  begin
    LSymbols := DemandUnusedSymbols(ANav, AMids);
    if LSymbols.IsEmpty then
    begin
      LRows := FindUnusedSymbols(ANav, AMids, LSkips, LInRowTypes);
      LRows := LRows + LInRowTypes;
    end;
  end;
  Result := ANav.Project.DemandOfFiles(LintNeeds(ANav, AMids, AOptions,
    LLoad, LRows));
  Result.LoadOnly := LLoad;
  Inc(Result.NotSearched, Length(LLoad));
  if not LSymbols.IsEmpty then
    Result := PasMergeDemand(Result, LSymbols);
end;

function FindUnusedUses(ANav: TPasNavigator;
  const AMids: TArray<Integer>;
  AOptions: TPasLintOptions): TArray<TPasUnusedUse>;
var
  LSkips: TPasUnusedSkips;
  LRows, LInRowTypes: TArray<TPasUnusedSymbol>;
begin
  LRows := nil;
  LInRowTypes := nil;
  if loAfterRows in AOptions then
    LRows := FindUnusedSymbols(ANav, AMids, LSkips, LInRowTypes);
  Result := FindUnusedUses(ANav, AMids, AOptions, LRows + LInRowTypes);
end;

function FindUnusedUses(ANav: TPasNavigator; const AMids: TArray<Integer>;
  AOptions: TPasLintOptions;
  const ARows: TArray<TPasUnusedSymbol>): TArray<TPasUnusedUse>;
begin
  Result := FindUnusedUses(ANav, AMids, AOptions, ARows, nil);
end;

function FindUnusedUses(ANav: TPasNavigator; const AMids: TArray<Integer>;
  AOptions: TPasLintOptions; const ARows: TArray<TPasUnusedSymbol>;
  const AKept: TPasUnusedUseKept): TArray<TPasUnusedUse>;
var
  LLint: TUsesLint;
begin
  LLint := TUsesLint.Create(ANav);
  try
    LLint.FOptions := AOptions;
    LLint.FKept := AKept;
    if (loAfterRows in AOptions) and (ARows <> nil) then
      LLint.SetDeadRows(ARows, AMids);
    CheckUnits(LLint, AMids, False);
    if loTogether in AOptions then
      WeighRowsTogether(LLint);
    Result := LLint.FRows.ToArray;
    ANav.NotSearched := LLint.FLightNeeded.Count + LLint.FLoadNeeded.Count;
  finally
    LLint.Free;
  end;
  TArray.Sort<TPasUnusedUse>(Result, TComparer<TPasUnusedUse>.Construct(
    function(const A, B: TPasUnusedUse): Integer
    begin
      // By the listing file's name (a host groups by file, so one file's
      // rows stay together: the path breaks a tie of names), then by the
      // unused unit's name.
      Result := CompareText(ExtractFileName(A.Hit.FilePath),
        ExtractFileName(B.Hit.FilePath));
      if Result = 0 then
        Result := CompareText(A.Hit.FilePath, B.Hit.FilePath);
      if Result = 0 then
        Result := CompareText(A.UnitName, B.UnitName);
      if Result = 0 then
        Result := A.Hit.Line - B.Hit.Line;
      if Result = 0 then
        Result := A.Hit.Col - B.Hit.Col;
    end));
end;

{ ---- unused declarations ---- }

const
  // A candidate bound more often is taken as used, its references not
  // searched (its declaration sites are up to 3 of them).
  UNUSED_MAX_SEARCHED = 16;

type
  // One use of a candidate a reference search found (TUnusedLint.FUses).
  TUnusedSite = record
    Users: TArray<Int64>;  // the declarations it sits in; nil: none (a
                           // program's block, initialization) - a live use
    Write: Boolean;        // the target of a plain `:=`
    Call: Boolean;         // Write: the value assigned is computed by a call
    At: string;            // 'File.pas:12'
    Place: TPasUnusedWrite;  // Write: where, by full path (Computed = Call)
  end;

  // A reference hit placed by Search (TUnusedLint.PlaceHit).
  TUnusedHit = record
    Mid, Node: Integer;    // where it is
    BMid, BSym: Integer;   // what it binds
    ByName: Boolean;       // not mapped back: by the name it highlights
    Declared: Boolean;     // a declaration naming (BMid, BSym)
    Deferred: Boolean;     // on a pool worker: placed again on the caller's
    SiteReady: Boolean;    // Site made
    Site: TUnusedSite;
  end;

  // A parameter or local weighed (TUnusedLint.WeighValue): what reads it.
  TUnusedValueKind = (
    uvkNone,     // not one the rule weighs (uvNotCovered)
    uvkSkip,     // a parameter of a routine whose signature is fixed (Skip)
    uvkLive,     // read somewhere
    uvkMaybe);   // read nowhere - only assigned (Writes), passed only into
                 // other parameters (Edges), or not named at all
  TUnusedValue = record
    Kind: TUnusedValueKind;
    Skip: TPasUnusedSkip;
    Mid, Sym: Integer;        // the declaration (a method's: its class's)
    Name: string;             // the routine's name and its own
    SymKind: TSemaSymbolKind;
    FileName: string;
    Line, Col: Integer;
    Edges: TArray<Int64>;     // the parameters it is passed into
    DeadBy: TArray<Int64>;    // the rows - nested routines - its other uses
                              // sit in, keyed
    Writes: TArray<string>;   // its plain assignments, 'File.pas:12'
    Routine: Int64;           // the routine it belongs to, keyed; -1 none
    Doubts: TArray<string>;
  end;

  // One routine body's names, walked once for all its parameters and locals
  // (WeighValue): the nodes bound to each symbol, in the walk's order, and
  // the first bare identifier of each name bound to nothing. A walk per local
  // made the client group's whole run 10 s -> 15 s once locals were weighed.
  TUnusedBody = class
  public
    Seq: TList<Integer>;                                // the nodes kept, walked
    BySym: TObjectDictionary<Integer, TList<Integer>>;  // indexes into Seq
    Unbound: TDictionary<string, Integer>;              // index into Seq
    constructor Create;
    destructor Destroy; override;
  end;

  TUnusedLint = class
  private
    FNav: TPasNavigator;
    FProj: TPasSemaProject;
    FCands: TList<TPasUnusedSymbol>;
    FUsed: TDictionary<Int64, Boolean>;
    FCount: TDictionary<Int64, Integer>;  // a candidate -> its bindings
    FDeclAt: TObjectDictionary<Integer, TDictionary<Integer, Integer>>;
    FCandNames: TDictionary<string, Boolean>;  // the candidates' names
    FUnbound: TDictionary<string, string>;     // such a name bound to nothing
    FUnused: TDictionary<Int64, Boolean>;      // the rows, once known
    FIfaceNames: TDictionary<string, Boolean>;  // every interface's members
    FClassIface: TObjectDictionary<Int64,
      TDictionary<string, TArray<Int64>>>;  // InterfaceMembersOf
    FOwnUnit: TDictionary<Integer, Boolean>;   // OwnUnit's answers
    FIfaceKind: TDictionary<Int64, Integer>;   // IfaceDoubt's, per interface
    // A candidate's name a call through a Variant spells (`V.Name`): a
    // late-bound call (MarkUnbound), with where.
    FLateNames: TDictionary<string, string>;
    FEnumOf: TDictionary<Int64, Int64>;  // an enum value -> its enum type
    FDirNames: TDictionary<string, Boolean>;  // Collect's unit, DirectiveNames
    // A `$IF` name no unit-level declaration answers (the last segment of a
    // dotted one, `{$IF TFoo.CLevel > 1}`): MarkIfNamed, by name.
    FIfNames: TDictionary<string, Boolean>;
    FStreams: TDictionary<Int64, Boolean>;  // Streams' answers, per class
    FSkips: TPasUnusedSkips;
    // CheckUnusedSymbols: the declarations collected (nil: every one of a
    // unit), and why each one not weighed was skipped.
    FOnly: TDictionary<Int64, Boolean>;
    FSkipOf: TDictionary<Int64, TPasUnusedSkip>;
    // The unit names under the library trees, and a file of each (lazy).
    FLibUnits: TDictionary<string, string>;
    // Used other than by a reference hit placed in a declaration: never a
    // row of Derive. FUses: a candidate's hits, each placed.
    FHard: TDictionary<Int64, Boolean>;
    FUses: TObjectDictionary<Int64, TList<TUnusedSite>>;
    FImplSym: TDictionary<Int64, Int64>;  // a routine node -> its symbol
    // The bare `inherited;` running each routine, placed (MarkBound), until
    // PlaceInherited moves a candidate's to FUses.
    FInherits: TObjectDictionary<Int64, TList<Int64>>;  // (model, node) each
    FFormAsked: TDictionary<Int64, Boolean>;  // FormBinds' answers
    // The units a package of the analysis contains (`contains`), lazy:
    // their interface `procedure Register;` the IDE calls (InPackage).
    FPackaged: TDictionary<Integer, Boolean>;
    FFormsRead: Boolean;  // the form files read once for this run (FormBinds)
    FSearched: TDictionary<Int64, Boolean>;  // the candidates Search asked about
    // The library units whose bodies can name an own declaration
    // (LibraryWithin), once computed (FWithinDone).
    FWithin: TArray<Boolean>;
    FWithinAny, FWithinDone: Boolean;
    // Parameters and locals (WeighValue): each weighed once, by its key and
    // its declaration's; a routine's skip (-1: weighed), whether code takes
    // its address; the classes MarkDelegates found implementing an
    // interface through an `implements` property.
    FValues: TDictionary<Int64, TUnusedValue>;
    FBodies: TObjectDictionary<Int64, TUnusedBody>;  // by model and node
    FRoutineKeys: TDictionary<Int64, Int64>;         // RoutineKeyOf's
    // FindUnusedSymbols with options: a parameter's skip asked only once it
    // is read nowhere (WeighValue).
    FLazySkip: Boolean;
    FRoutineSkip: TDictionary<Int64, Integer>;
    FDelegated: TDictionary<Int64, Boolean>;
    // The interfaces an own class lists (IfaceDoubt), lazy.
    FImplemented: TDictionary<Int64, Boolean>;
    // TPasUnusedLibrary: the units marked; whether a package's are not
    // exported (False, the default: they are).
    FApiUnits: TDictionary<Integer, Boolean>;
    FPackagesInternal: Boolean;
    function LibraryWithin(out AAny: Boolean): TArray<Boolean>;
    function RoutineKeyOf(AMid, ARoutine: Integer): Int64;
    function RoutineKeyFind(AMid, ARoutine: Integer): Int64;
    function ParamNames(LM: TPasSemaModel; ARoutine: Integer): TArray<Integer>;
    function RoutineSkip(AMid, ASym: Integer): Integer;
    function AddressTaken(AMid, ASym: Integer): Boolean;
    function ParamAt(AMid, ASym, AIdx: Integer): Int64;
    function BodyOf(AMid, ANode: Integer): TUnusedBody;
    function WeighValue(AMid, ASym: Integer): TUnusedValue;
    function ValueRow(AMid, ASym: Integer; out ARow: TPasUnusedSymbol;
      out AValue: TUnusedValue): Boolean;
    procedure PlaceInherited;
    function PlaceHit(const AH: TPasRefHit; AReadOnly: Boolean): TUnusedHit;
    function PlaceHits(AHits: TList<TPasRefHit>): TArray<TUnusedHit>;
    function SiteOf(const AH: TPasRefHit; AMid, ANode: Integer;
      AReadOnly: Boolean; out AReady: Boolean): TUnusedSite;
    procedure PrepareDeclAt(const AMids: TArray<Integer>);
    function DeclMapOf(AMid: Integer): TDictionary<Integer, Integer>;
    function FormBinds(AMid, ASym: Integer): Boolean;
    procedure Hard(AKey: Int64);
    // UsersOf, PlainWrite: False when AReadOnly (on a pool worker) and a
    // step that writes was needed (the answer is then not made).
    function UsersOf(LM: TPasSemaModel; AMid, ANode: Integer;
      AReadOnly: Boolean; out AUsers: TArray<Int64>): Boolean;
    function PlainWrite(LM: TPasSemaModel; AMid, ANode: Integer;
      AReadOnly: Boolean; out AWrite, ACall: Boolean): Boolean;
    function MayBeOnlyWritten(AKey: Int64): Boolean;
    procedure Derive(ARows: Boolean);
    procedure InheritDoubts;
    function UnknownUsers: TArray<TPasExtRef>;
    procedure Restrict(const ATargets: TArray<TPasExtRef>);
    procedure Extend(const AMore: TArray<TPasExtRef>);
    class function K(AMid, ASym: Integer): Int64; static; inline;
    function VisPos(LM: TPasSemaModel; AVis: Integer; out AFileId, ALine,
      ACol: Integer): Boolean;
    function HasDirective(LM: TPasSemaModel; ARoutine: Integer;
      const AWord: string): Boolean;
    function DescendsFrom(AClass: TSemaXType; const ANameLower: string):
      Boolean;
    function Streams(AClass: TSemaXType): Boolean;
    function TypeInfoOn(const AClass: TSemaXType): Boolean;
    procedure MarkDelegates(AMid: Integer);
    procedure MarkIfNames(AMid: Integer);
    procedure MarkIfNamed;
    function AncestryKnown(AClass: TSemaXType): Boolean;
    function PublishedWeighed(const AClass: TSemaXType): Boolean;
    function NamesAncestor(const AClass: TSemaXType): Boolean;
    function IsStructType(const AX: TSemaXType; AKind: TPasNodeKind): Boolean;
    function ListedInterfaces(const AClass: TSemaXType): TArray<TSemaXType>;
    function InterfaceMembersOf(const AClass: TSemaXType):
      TDictionary<string, TArray<Int64>>;
    function OwnUnit(AMid: Integer): Boolean;
    function IfaceDoubt(AMid, AIface: Integer; const ANameLower: string):
      string;
    function QualifiedName(LM: TPasSemaModel; ASym: Integer): string;
    function Generated(LM: TPasSemaModel; const AFile: string): Boolean;
    function DelegatesInterface(LM: TPasSemaModel; ASym: Integer): Boolean;
    procedure DirectiveNames(LM: TPasSemaModel;
      ANames: TDictionary<string, Boolean>);
    procedure MarkRepublished;
    function ReplacesLibrary(AMid: Integer): Boolean;
    function IsHelperType(LM: TPasSemaModel; ASym: Integer): Boolean;
    function HelperOwner(LM: TPasSemaModel; ASym: Integer): Integer;
    function FormFileOf(AMid: Integer): string;
    function InPackage(AMid: Integer): Boolean;
    function IsPackageRegister(LM: TPasSemaModel;
      AMid, ASym: Integer): Boolean;
    procedure CollectIfaceNames;
    procedure Collect(AMid: Integer);
    function DeclaredAt(AMid, ANode: Integer; out ASym: Integer): Boolean;
    procedure MarkBound(AMid: Integer);
    procedure MarkUnbound(AMid: Integer; ANames: TDictionary<string, Boolean>);
    procedure Search;
    procedure MarkHelpers;
    function UsedOverload(AMid, ASym: Integer): Boolean;
    procedure AddDoubts;
    procedure SetLibrary(const ALibrary: TPasUnusedLibrary);
    function Exported(AMid, ASym: Integer): Boolean;
  public
    constructor Create(ANav: TPasNavigator);
    destructor Destroy; override;
  end;

constructor TUnusedLint.Create(ANav: TPasNavigator);
begin
  inherited Create;
  FNav := ANav;
  FProj := ANav.Project;
  FCands := TList<TPasUnusedSymbol>.Create;
  FUsed := TDictionary<Int64, Boolean>.Create;
  FCount := TDictionary<Int64, Integer>.Create;
  FCandNames := TDictionary<string, Boolean>.Create;
  FUnbound := TDictionary<string, string>.Create;
  FUnused := TDictionary<Int64, Boolean>.Create;
  FDeclAt := TObjectDictionary<Integer, TDictionary<Integer, Integer>>.Create(
    [doOwnsValues]);
  FIfaceNames := TDictionary<string, Boolean>.Create;
  FClassIface := TObjectDictionary<Int64,
    TDictionary<string, TArray<Int64>>>.Create([doOwnsValues]);
  FOwnUnit := TDictionary<Integer, Boolean>.Create;
  FIfaceKind := TDictionary<Int64, Integer>.Create;
  FLateNames := TDictionary<string, string>.Create;
  FValues := TDictionary<Int64, TUnusedValue>.Create;
  FBodies := TObjectDictionary<Int64, TUnusedBody>.Create([doOwnsValues]);
  FRoutineKeys := TDictionary<Int64, Int64>.Create;
  FRoutineSkip := TDictionary<Int64, Integer>.Create;
  FDelegated := TDictionary<Int64, Boolean>.Create;
  FEnumOf := TDictionary<Int64, Int64>.Create;
  FDirNames := TDictionary<string, Boolean>.Create;
  FIfNames := TDictionary<string, Boolean>.Create;
  FStreams := TDictionary<Int64, Boolean>.Create;
  FHard := TDictionary<Int64, Boolean>.Create;
  FUses := TObjectDictionary<Int64, TList<TUnusedSite>>.Create([doOwnsValues]);
  FImplSym := TDictionary<Int64, Int64>.Create;
  FSearched := TDictionary<Int64, Boolean>.Create;
  FInherits := TObjectDictionary<Int64, TList<Int64>>.Create(
    [doOwnsValues]);
  FFormAsked := TDictionary<Int64, Boolean>.Create;
  FillChar(FSkips, SizeOf(FSkips), 0);
end;

destructor TUnusedLint.Destroy;
begin
  FApiUnits.Free;
  FPackaged.Free;
  FFormAsked.Free;
  FInherits.Free;
  FSearched.Free;
  FImplSym.Free;
  FUses.Free;
  FHard.Free;
  FSkipOf.Free;
  FOnly.Free;
  FDirNames.Free;
  FIfNames.Free;
  FStreams.Free;
  FEnumOf.Free;
  FLibUnits.Free;
  FClassIface.Free;
  FOwnUnit.Free;
  FIfaceKind.Free;
  FLateNames.Free;
  FValues.Free;
  FBodies.Free;
  FRoutineKeys.Free;
  FRoutineSkip.Free;
  FDelegated.Free;
  FImplemented.Free;
  FUnused.Free;
  FUnbound.Free;
  FCandNames.Free;
  FDeclAt.Free;
  FCount.Free;
  FIfaceNames.Free;
  FUsed.Free;
  FCands.Free;
  inherited;
end;

class function TUnusedLint.K(AMid, ASym: Integer): Int64;
begin
  Result := (Int64(AMid) shl 32) or Cardinal(ASym);
end;

constructor TUnusedBody.Create;
begin
  inherited Create;
  Seq := TList<Integer>.Create;
  BySym := TObjectDictionary<Integer, TList<Integer>>.Create([doOwnsValues]);
  Unbound := TDictionary<string, Integer>.Create;
end;

destructor TUnusedBody.Destroy;
begin
  Unbound.Free;
  BySym.Free;
  Seq.Free;
  inherited;
end;

// Routine body ANode of model AMid walked once (TUnusedBody), as WeighValue
// walked it per value: a stack, children pushed in order. A node bound to a
// symbol is kept under it; a bare identifier bound to nothing, not a
// member's name and placed in a file, under its name - the first only.
function TUnusedLint.BodyOf(AMid, ANode: Integer): TUnusedBody;
var
  LM: TPasSemaModel;
  LStack: TStack<Integer>;
  LList: TList<Integer>;
  LFi, LLine, LCol: Integer;
begin
  if FBodies.TryGetValue(K(AMid, ANode), Result) then
    Exit;
  Result := TUnusedBody.Create;
  FBodies.Add(K(AMid, ANode), Result);
  LM := FProj.Model(AMid);
  LStack := TStack<Integer>.Create;
  try
    LStack.Push(ANode);
    while LStack.Count > 0 do
    begin
      var LN := LStack.Pop;
      if (LN < Length(LM.RefMap)) and (LM.RefMap[LN] <> NIL_SYM) then
      begin
        if not Result.BySym.TryGetValue(LM.RefMap[LN], LList) then
        begin
          LList := TList<Integer>.Create;
          Result.BySym.Add(LM.RefMap[LN], LList);
        end;
        LList.Add(Result.Seq.Count);
        Result.Seq.Add(LN);
      end
      else if (LM.Tree.Nodes[LN].Kind = nkIdent) and
        not (nfName in LM.Tree.Nodes[LN].Flags) and
        not LM.ExtRefMap.ContainsKey(LN) and
        not Result.Unbound.ContainsKey(LM.Tree.NodeNameLower(LN)) then
      begin
        // `X.Name` is a member of X, not a bare Name.
        var LPar := LM.Tree.Nodes[LN].Parent;
        if not ((LPar <> NIL_NODE) and (LM.Tree.Nodes[LPar].Kind = nkMember)
           and (LM.Tree.Nodes[LPar].FirstChild <> LN)) and
           VisPos(LM, LM.Tree.NodeLeftmostVis(LN), LFi, LLine, LCol) then
        begin
          Result.Unbound.Add(LM.Tree.NodeNameLower(LN), Result.Seq.Count);
          Result.Seq.Add(LN);
        end;
      end;
      var LC := LM.Tree.Nodes[LN].FirstChild;
      while LC <> NIL_NODE do
      begin
        LStack.Push(LC);
        LC := LM.Tree.Nodes[LC].NextSibling;
      end;
    end;
  finally
    LStack.Free;
  end;
end;

procedure TUnusedLint.Hard(AKey: Int64);
begin
  FUsed.AddOrSetValue(AKey, True);
  FHard.AddOrSetValue(AKey, True);
end;

function TUnusedLint.VisPos(LM: TPasSemaModel; AVis: Integer; out AFileId,
  ALine, ACol: Integer): Boolean;
var
  LTok: Integer;
begin
  Result := False;
  if (AVis < 0) or (AVis > High(LM.Tree.Source.Visible)) then
    Exit;
  AFileId := LM.Tree.Source.Visible[AVis].FileId;
  LTok := LM.Tree.Source.Visible[AVis].TokenIndex;
  if (AFileId < 0) or (AFileId > High(LM.Tree.Source.Files)) or (LTok < 0) or
     (LTok > High(LM.Tree.Source.Files[AFileId].Tokens)) then
    Exit;
  LM.Tree.Source.Files[AFileId].OffsetToLineCol(
    LM.Tree.Source.Files[AFileId].Tokens[LTok].Start, ALine, ACol);
  Result := True;
end;

function TUnusedLint.HasDirective(LM: TPasSemaModel; ARoutine: Integer;
  const AWord: string): Boolean;
var
  LChild: Integer;
begin
  LChild := LM.Tree.Nodes[ARoutine].FirstChild;
  while LChild <> NIL_NODE do
  begin
    if (LM.Tree.Nodes[LChild].Kind = nkDirective) and
       SameText(LM.Tree.NodeText(LChild), AWord) then
      Exit(True);
    LChild := LM.Tree.Nodes[LChild].NextSibling;
  end;
  Result := False;
end;

// Is AClass, or an ancestor, the class named ANameLower
function TUnusedLint.DescendsFrom(AClass: TSemaXType;
  const ANameLower: string): Boolean;
begin
  for var LDepth := 1 to 64 do
  begin
    if not XValid(AClass) then
      Break;
    if FProj.Model(AClass.UnitId).Symbols[AClass.Sym].NameLower =
       ANameLower then
      Exit(True);
    AClass := FProj.CanonTypeX(FProj.AncestorOfX(AClass));
  end;
  Result := False;
end;

// A TPersistent descendant, or a descendant of any class declared under
// `$M+` / `$TYPEINFO ON`: its unnamed first section is published - a form's
// components and handlers, a method MethodAddress('Ping') finds (dcc32 37.0:
// deleting it compiles, and the lookup returns nil).
function TUnusedLint.Streams(AClass: TSemaXType): Boolean;
var
  LKey: Int64;
begin
  LKey := K(AClass.UnitId, AClass.Sym);
  if FStreams.TryGetValue(LKey, Result) then
    Exit;
  Result := DescendsFrom(AClass, 'tpersistent');
  for var LDepth := 1 to 64 do
  begin
    if Result or not XValid(AClass) then
      Break;
    Result := TypeInfoOn(AClass);
    AClass := FProj.CanonTypeX(FProj.AncestorOfX(AClass));
  end;
  FStreams.Add(LKey, Result);
end;

// Was class AClass declared under `$M+` (`$TYPEINFO ON`)? The option state
// at its declaration: the last option directive before it (OptionRefs, kept
// when the text is demoted). One in another file - an include - is taken
// as before it when it leaves M on: a row kept, never a wrong deletion. A
// library class is TPersistent's (Streams); a unit no directive turns M on
// in, the usual one, answers at once.
function TUnusedLint.TypeInfoOn(const AClass: TSemaXType): Boolean;
var
  LM: TPasSemaModel;
  LAny: Boolean;
  LVis, LFile, LTok, LOff: Integer;
begin
  Result := False;
  if (AClass.UnitId < 0) or (AClass.UnitId >= FProj.ModelCount) then
    Exit;
  LM := FProj.Model(AClass.UnitId);
  LAny := False;
  for var LR in LM.Tree.Source.OptionRefs do
    if LR.State.Switches['M'] then
    begin
      LAny := True;
      Break;
    end;
  if not LAny or FNav.IsUnderLibraryPath(FProj.ModelFile(AClass.UnitId)) then
    Exit;
  if not FProj.EnsureHydrated(AClass.UnitId) then
    Exit(True);
  LVis := LM.Tree.NodeLeftmostVis(LM.Symbols[AClass.Sym].DeclNode);
  if (LVis < 0) or (LVis > High(LM.Tree.Source.Visible)) then
    Exit(True);
  LFile := LM.Tree.Source.Visible[LVis].FileId;
  LTok := LM.Tree.Source.Visible[LVis].TokenIndex;
  if (LFile < 0) or (LFile > High(LM.Tree.Source.Files)) or (LTok < 0) or
     (LTok > High(LM.Tree.Source.Files[LFile].Tokens)) then
    Exit(True);
  LOff := LM.Tree.Source.Files[LFile].Tokens[LTok].Start;
  for var LR in LM.Tree.Source.OptionRefs do
    if LR.FileId = LFile then
    begin
      if LR.Start >= LOff then
        Break;
      Result := LR.State.Switches['M'];
    end
    else if LR.State.Switches['M'] then
      Result := True;
end;

// Is a published member of class AClass weighed - a class whose ancestry is
// known and holds no TComponent? A component's published members are
// what a form file binds by name; a TPersistent that is no component is
// read by Assign, DefineProperties or RTTI code (Alex, 0.211.0). See
// Collect.
function TUnusedLint.PublishedWeighed(const AClass: TSemaXType): Boolean;
begin
  Result := XValid(AClass) and
    (FProj.Model(AClass.UnitId).Symbols[AClass.Sym].TypeCat = tcClass) and
    AncestryKnown(AClass) and not DescendsFrom(AClass, 'tcomponent');
end;

// Was AClass's ancestry followed all the way to TObject? Then Streams'
// answer is the compiler's: a class that does not reach TPersistent is
// never streamed, and no form binds a member of its first section.
function TUnusedLint.AncestryKnown(AClass: TSemaXType): Boolean;
var
  LNext: TSemaXType;
begin
  for var LDepth := 1 to 64 do
  begin
    if not XValid(AClass) then
      Exit(False);
    if FProj.Model(AClass.UnitId).Symbols[AClass.Sym].NameLower =
       'tobject' then
      Exit(True);
    LNext := FProj.CanonTypeX(FProj.AncestorOfX(AClass));
    // No ancestor bound: the root when the class names none (`class` is
    // TObject's), the end of what the index followed when it names one.
    if not XValid(LNext) then
      Exit(not NamesAncestor(AClass));
    AClass := LNext;
  end;
  Result := False;
end;

// Does AClass's declaration have a heritage list - `class(TBase)`? False
// too for one whose declaration the index does not hold.
function TUnusedLint.NamesAncestor(const AClass: TSemaXType): Boolean;
var
  LM: TPasSemaModel;
  LDecl, LDef, LChild: Integer;
begin
  Result := True;
  LM := FProj.Model(AClass.UnitId);
  LDecl := LM.Symbols[AClass.Sym].DeclNode;
  if LDecl = NIL_NODE then
    Exit;
  LDecl := LM.Tree.DeclRootOf(LDecl);
  if (LDecl = NIL_NODE) or (LM.Tree.Nodes[LDecl].Kind <> nkTypeDecl) then
    Exit;
  LDef := LM.Tree.Nodes[LDecl].FirstChild;
  while (LDef <> NIL_NODE) and (LM.Tree.Nodes[LDef].Kind <> nkClassType) do
    LDef := LM.Tree.Nodes[LDef].NextSibling;
  if LDef = NIL_NODE then
    Exit;
  LChild := LM.Tree.Nodes[LDef].FirstChild;
  while LChild <> NIL_NODE do
  begin
    // `class(TObject)` names the root itself: the ancestry is known even
    // where the index binds no ancestor to it.
    if LM.Tree.Nodes[LChild].Kind in [nkIdent, nkMember, nkTypeArgs] then
      Exit(not ((LM.Tree.Nodes[LChild].Kind = nkIdent) and
        LM.Tree.NodeTextEquals(LChild, 'TObject')));
    LChild := LM.Tree.Nodes[LChild].NextSibling;
  end;
  Result := False;
end;

// The class or interface node type symbol AX declares, if of AKind.
function TUnusedLint.IsStructType(const AX: TSemaXType;
  AKind: TPasNodeKind): Boolean;
var
  LM: TPasSemaModel;
  LDecl, LChild: Integer;
begin
  Result := False;
  if not XValid(AX) then
    Exit;
  LM := FProj.Model(AX.UnitId);
  LDecl := LM.Symbols[AX.Sym].DeclNode;
  if LDecl = NIL_NODE then
    Exit;
  LDecl := LM.Tree.DeclRootOf(LDecl);
  if (LDecl = NIL_NODE) or (LM.Tree.Nodes[LDecl].Kind <> nkTypeDecl) then
    Exit;
  LChild := LM.Tree.Nodes[LDecl].FirstChild;
  while LChild <> NIL_NODE do
  begin
    if LM.Tree.Nodes[LChild].Kind = AKind then
      Exit(True);
    LChild := LM.Tree.Nodes[LChild].NextSibling;
  end;
end;

// The interfaces a class's heritage list names, and those they extend.
function TUnusedLint.ListedInterfaces(
  const AClass: TSemaXType): TArray<TSemaXType>;
var
  LX: TSemaXType;
  LM: TPasSemaModel;
  LDecl, LDef, LChild: Integer;
  LList: TList<TSemaXType>;
  LInList: Boolean;
begin
  Result := nil;
  if not XValid(AClass) then
    Exit;
  LM := FProj.Model(AClass.UnitId);
  LDecl := LM.Symbols[AClass.Sym].DeclNode;
  if LDecl = NIL_NODE then
    Exit;
  LDecl := LM.Tree.DeclRootOf(LDecl);
  if (LDecl = NIL_NODE) or (LM.Tree.Nodes[LDecl].Kind <> nkTypeDecl) then
    Exit;
  LDef := LM.Tree.Nodes[LDecl].FirstChild;
  while (LDef <> NIL_NODE) and (LM.Tree.Nodes[LDef].Kind <> nkClassType) do
    LDef := LM.Tree.Nodes[LDef].NextSibling;
  if LDef = NIL_NODE then
    Exit;
  LList := TList<TSemaXType>.Create;
  try
    LInList := False;
    LChild := LM.Tree.Nodes[LDef].FirstChild;
    while LChild <> NIL_NODE do
    begin
      if LM.Tree.Nodes[LChild].Kind in [nkIdent, nkMember, nkTypeArgs] then
      begin
        LInList := True;
        LX := FProj.CanonTypeX(FProj.ResolveTypeExpr(AClass.UnitId, LChild));
        // `class(TInterfacedObject, TFunc<T>)`: a method reference type is
        // an interface whose one method is Invoke.
        if IsStructType(LX, nkProcType) then
        begin
          if not LList.Contains(LX) then
            LList.Add(LX);
        end
        else
          for var LUp := 1 to 64 do
          begin
            if not IsStructType(LX, nkInterfaceType) or LList.Contains(LX) then
              Break;
            LList.Add(LX);
            LX := FProj.CanonTypeX(FProj.AncestorOfX(LX));
          end;
      end
      else if LInList then
        Break;   // the heritage list is over: members follow
      LChild := LM.Tree.Nodes[LChild].NextSibling;
    end;
    Result := LList.ToArray;
  finally
    LList.Free;
  end;
end;

// The interface methods a call through an interface may run on AClass, by
// name: every interface the class, an ancestor or a descendant lists names
// (dcc pairs a class's method with an interface's by name). Each one keyed
// (K) - or -1 for one the rule does not weigh: a library interface's
// (IInterface, IComparer<T>: library code calls it), a method reference
// type's Invoke, a generated unit's. Per class.
function TUnusedLint.InterfaceMembersOf(
  const AClass: TSemaXType): TDictionary<string, TArray<Int64>>;
var
  LK: TSemaXType;
  LClasses: TList<TSemaXType>;
  LIM: TPasSemaModel;
  LScope, LMem: Integer;
  LKeys: TArray<Int64>;
  LKey: Int64;
  LRes: TDictionary<string, TArray<Int64>>;

  procedure AddKey(const AName: string; AKey: Int64);
  begin
    if not LRes.TryGetValue(AName, LKeys) then
      LKeys := nil;
    for var LHave in LKeys do
      if LHave = AKey then
        Exit;
    LRes.AddOrSetValue(AName, LKeys + [AKey]);
  end;

begin
  if FClassIface.TryGetValue(K(AClass.UnitId, AClass.Sym), Result) then
    Exit;
  LRes := TDictionary<string, TArray<Int64>>.Create;
  Result := LRes;
  FClassIface.Add(K(AClass.UnitId, AClass.Sym), Result);
  LClasses := TList<TSemaXType>.Create;
  try
    LK := AClass;
    for var LDepth := 1 to 64 do
    begin
      if not IsStructType(LK, nkClassType) then
        Break;
      LClasses.Add(LK);
      LK := FProj.CanonTypeX(FProj.AncestorOfX(LK));
    end;
    // The index alone (DescendantTypes): FindDescendants' demand and rows,
    // per class, were most of a project-wide run. ListedInterfaces reads a
    // descendant's tree: its model hydrated first.
    for var LD in FNav.DescendantTypes(AClass.UnitId, AClass.Sym) do
      if FProj.EnsureHydrated(LD.UnitId) then
        LClasses.Add(XPlain(LD.UnitId, LD.Sym));
    for var LC in LClasses do
      for var LI in ListedInterfaces(LC) do
      begin
        if IsStructType(LI, nkProcType) then
        begin
          AddKey('invoke', -1);
          Continue;
        end;
        if not FProj.EnsureHydrated(LI.UnitId) then
          Continue;
        LIM := FProj.Model(LI.UnitId);
        LScope := LIM.Symbols[LI.Sym].MemberScope;
        if (LScope <> NIL_SCOPE) and (LScope < LIM.Scopes.Count) then
          for var LIdx := 0 to LIM.Scopes[LScope].Symbols.Count - 1 do
          begin
            LMem := LIM.Scopes[LScope].Symbols[LIdx];
            if OwnUnit(LI.UnitId) then
              LKey := K(LI.UnitId, LMem)
            else
              LKey := -1;
            AddKey(LIM.Symbols[LMem].NameLower, LKey);
          end;
      end;
  finally
    LClasses.Free;
  end;
end;

// Is unit AMid one whose declarations the rule weighs: the project's own
// (not light, not under the library trees), not generated, not a library
// unit's replacement? Per unit.
function TUnusedLint.OwnUnit(AMid: Integer): Boolean;
begin
  if FOwnUnit.TryGetValue(AMid, Result) then
    Exit;
  Result := (AMid >= 0) and (AMid < FProj.ModelCount) and
    not FProj.IsLight(AMid) and
    not FNav.IsUnderLibraryPath(FProj.ModelFile(AMid)) and
    FProj.EnsureHydrated(AMid) and
    not Generated(FProj.Model(AMid), FProj.ModelFile(AMid)) and
    not ReplacesLibrary(AMid);
  FOwnUnit.Add(AMid, Result);
end;

// Is ASym of LM a dispinterface (nkInterfaceType Aux bit 1)? Its members
// are called by DISPID through a Variant: not weighed.
function IsDispInterface(LM: TPasSemaModel; ASym: Integer): Boolean;
var
  LDef: Integer;
begin
  LDef := TPasSemaProject.TypeDefNodeIn(LM, ASym);
  Result := (LDef <> NIL_NODE) and
    (LM.Tree.Nodes[LDef].Kind = nkInterfaceType) and
    (LM.Tree.Nodes[LDef].Aux and 1 <> 0);
end;

// What makes an own interface's members reachable other than by a name in
// the code - late binding: its doubt for each member, per interface. A
// dispinterface is not asked: its members are not weighed.
// - an IDispatch descendant: a late-bound call (a Variant, IDispatch.Invoke
//   through a type library) runs a member by its name - one a call through
//   a Variant in the project spells is named (FLateNames);
// - IInvokable's descendant, or one declared under `$M+`: RTTI lists its
//   methods - a SOAP server, TVirtualInterface or an RTTI Invoke runs one by
//   its name;
// - a GUID and a member declared stdcall or safecall: a COM interface - a
//   caller outside the analysis (the OS, another module) runs its members by
//   their slot, and removing one shifts the slots after it.
// - a GUID and no class of the analysis implementing it, or a descendant:
//   its object comes from outside (the IDE, another module) by Supports, and
//   removing a member shifts the slots after it.
function TUnusedLint.IfaceDoubt(AMid, AIface: Integer;
  const ANameLower: string): string;
var
  LM: TPasSemaModel;
  LDef, LChild, LScope, LKind, LNode: Integer;
  LGuid: Boolean;
  LAt: string;
begin
  Result := '';
  if not FIfaceKind.TryGetValue(K(AMid, AIface), LKind) then
  begin
    LKind := 0;
    LM := FProj.Model(AMid);
    if DescendsFrom(XPlain(AMid, AIface), 'idispatch') then
      LKind := 1
    else if DescendsFrom(XPlain(AMid, AIface), 'iinvokable') or
      TypeInfoOn(XPlain(AMid, AIface)) then
      LKind := 2
    else
    begin
      LDef := TPasSemaProject.TypeDefNodeIn(LM, AIface);
      LGuid := False;
      if LDef <> NIL_NODE then
      begin
        LChild := LM.Tree.Nodes[LDef].FirstChild;
        while LChild <> NIL_NODE do
        begin
          if LM.Tree.Nodes[LChild].Kind = nkGuid then
            LGuid := True;
          LChild := LM.Tree.Nodes[LChild].NextSibling;
        end;
      end;
      LScope := LM.Symbols[AIface].MemberScope;
      if LGuid and (LScope <> NIL_SCOPE) and (LScope < LM.Scopes.Count) then
        for var LIdx := 0 to LM.Scopes[LScope].Symbols.Count - 1 do
        begin
          var LMem := LM.Scopes[LScope].Symbols[LIdx];
          if LM.Symbols[LMem].Kind <> skRoutine then
            Continue;
          LNode := RoutineNodeOf(LM, LMem);
          if (LNode <> NIL_NODE) and (HasDirective(LM, LNode, 'stdcall') or
             HasDirective(LM, LNode, 'safecall')) then
          begin
            LKind := 3;
            Break;
          end;
        end;
      // A GUID and no class of the analysis implementing it (or a
      // descendant of it): the object comes from outside - an IDE, another
      // module - through Supports / QueryInterface, laid out by slot.
      if (LKind = 0) and LGuid then
      begin
        // Every interface an own class lists (with the ones they extend),
        // once: a library class cannot list an own interface.
        if FImplemented = nil then
        begin
          FImplemented := TDictionary<Int64, Boolean>.Create;
          for var LCMid := 0 to FProj.ModelCount - 1 do
          begin
            if not OwnUnit(LCMid) then
              Continue;
            var LCM := FProj.Model(LCMid);
            for var LCSym := 0 to LCM.SymCount - 1 do
              if (LCM.Symbols[LCSym].Kind = skType) and
                 (LCM.Symbols[LCSym].TypeCat = tcClass) and
                 (LCM.Symbols[LCSym].DeclNode <> NIL_NODE) then
                for var LI in ListedInterfaces(XPlain(LCMid, LCSym)) do
                  FImplemented.AddOrSetValue(K(LI.UnitId, LI.Sym), True);
          end;
        end;
        if not FImplemented.ContainsKey(K(AMid, AIface)) then
          LKind := 4;
      end;
    end;
    FIfaceKind.Add(K(AMid, AIface), LKind);
  end;
  case LKind of
    1:
      if FLateNames.TryGetValue(ANameLower, LAt) then
        Result := Format('a member of an IDispatch descendant, and a call '
          + 'through a Variant spells it (%s) - a late-bound call runs it by '
          + 'its name', [LAt])
      else
        Result := 'a member of an IDispatch descendant - a late-bound call '
          + '(a Variant, a script, another program through COM) runs it by '
          + 'its name';
    2:
      Result := 'a member of an interface with RTTI (IInvokable, $M+) - a '
        + 'SOAP server, TVirtualInterface or an RTTI Invoke runs it by its '
        + 'name';
    3:
      Result := 'a member of a COM interface (a GUID, stdcall/safecall) - a '
        + 'caller outside the analysis runs it by its slot, and removing it '
        + 'shifts the slots after it';
    4:
      Result := 'a member of an interface with a GUID no class of the '
        + 'analysis implements - its object comes from outside (another '
        + 'module, the IDE) by Supports or QueryInterface, and removing a '
        + 'member shifts the slots after it';
  end;
end;

// The name with the types it is declared in: TOuter.TInner.Member.
function TUnusedLint.QualifiedName(LM: TPasSemaModel; ASym: Integer): string;
var
  LScope, LOwner: Integer;
begin
  Result := LM.Symbols[ASym].Name;
  LScope := LM.Symbols[ASym].Scope;
  for var LDepth := 1 to 16 do
  begin
    if (LScope = NIL_SCOPE) or (LScope >= LM.Scopes.Count) or
       (LM.Scopes[LScope].Kind <> sckStruct) then
      Break;
    LOwner := LM.Scopes[LScope].StructSym;
    if LOwner = NIL_SYM then
      Break;
    Result := LM.Symbols[LOwner].Name + '.' + Result;
    LScope := LM.Symbols[LOwner].Scope;
  end;
end;

// A unit a tool writes: a type library import (`_TLB`), an XML data
// binding, the IDE's import header - its declarations are the tool's.
function TUnusedLint.Generated(LM: TPasSemaModel; const AFile: string): Boolean;
var
  LText: string;
begin
  Result := TPath.GetFileNameWithoutExtension(AFile).EndsWith('_TLB', True);
  if not Result and (Length(LM.Tree.Source.Files) > 0) then
    for var LLine := 1 to Min(40, Length(LM.Tree.Source.Files[0].LineStarts)) do
    begin
      LText := LowerCase(LM.Tree.Source.Files[0].LineText(LLine));
      if (Pos('were generated from data read from', LText) > 0) or
         (Pos('xml data binding', LText) > 0) or
         (Pos('this unit was generated', LText) > 0) or
         // A remoting framework's interface unit, from its service file.
         (Pos('was automatically generated', LText) > 0) then
        Exit(True);
    end;
end;

// A property with an `implements` specifier (14.4.1): its value supplies
// the class's methods of that interface, a use no name in code makes -
// dcc32 37.0 says E2291 for the interface's methods once it is gone.
function TUnusedLint.DelegatesInterface(LM: TPasSemaModel;
  ASym: Integer): Boolean;
var
  LNode, LChild: Integer;
begin
  Result := False;
  LNode := LM.Symbols[ASym].DeclNode;
  while (LNode <> NIL_NODE) and (LM.Tree.Nodes[LNode].Kind <> nkPropertyDecl) do
    LNode := LM.Tree.Nodes[LNode].Parent;
  if LNode = NIL_NODE then
    Exit;
  LChild := LM.Tree.Nodes[LNode].FirstChild;
  while LChild <> NIL_NODE do
  begin
    if (LM.Tree.Nodes[LChild].Kind = nkPropSpec) and
       LM.Tree.NodeTextEquals(LChild, 'implements') then
      Exit(True);
    LChild := LM.Tree.Nodes[LChild].NextSibling;
  end;
end;

// A property of model AMid delegating an interface to a class-typed value
// (`property Saver: TSaver read FSaver implements ISave`, 14.4.1): the
// methods of that class and its ancestors named like a method of the
// interface (or an ancestor of it) implement it for the owner - a use no
// name in code makes (dcc32 37.0: E2291 once TSaver.Save is gone). An
// interface-typed value's methods are its implementing class's, which
// lists the interface (usImplements).
procedure TUnusedLint.MarkDelegates(AMid: Integer);
var
  LM, LCM: TPasSemaModel;
  LNode, LSpec, LChild, LScope: Integer;
  LX, LT: TSemaXType;
  LNames: TDictionary<string, Boolean>;
begin
  LM := FProj.Model(AMid);
  LNames := nil;
  try
    for var LSym := 0 to LM.SymCount - 1 do
    begin
      if (LM.Symbols[LSym].Kind <> skProperty) or
         (LM.Symbols[LSym].DeclNode = NIL_NODE) or
         not DelegatesInterface(LM, LSym) then
        Continue;
      LT := FProj.CanonTypeX(FProj.SymDeclTypeX(AMid, LSym));
      if not IsStructType(LT, nkClassType) then
        Continue;
      LNode := LM.Symbols[LSym].DeclNode;
      while (LNode <> NIL_NODE) and
            (LM.Tree.Nodes[LNode].Kind <> nkPropertyDecl) do
        LNode := LM.Tree.Nodes[LNode].Parent;
      if LNode = NIL_NODE then
        Continue;
      if LNames = nil then
        LNames := TDictionary<string, Boolean>.Create
      else
        LNames.Clear;
      LSpec := LM.Tree.Nodes[LNode].FirstChild;
      while LSpec <> NIL_NODE do
      begin
        if (LM.Tree.Nodes[LSpec].Kind = nkPropSpec) and
           LM.Tree.NodeTextEquals(LSpec, 'implements') then
        begin
          LChild := LM.Tree.Nodes[LSpec].FirstChild;
          while LChild <> NIL_NODE do
          begin
            LX := FProj.CanonTypeX(FProj.ResolveTypeExpr(AMid, LChild));
            for var LUp := 1 to 64 do
            begin
              if not IsStructType(LX, nkInterfaceType) then
                Break;
              LCM := FProj.Model(LX.UnitId);
              LScope := LCM.Symbols[LX.Sym].MemberScope;
              if (LScope <> NIL_SCOPE) and (LScope < LCM.Scopes.Count) then
                for var LIdx := 0 to LCM.Scopes[LScope].Symbols.Count - 1 do
                  LNames.AddOrSetValue(LCM.Symbols[LCM.Scopes[LScope].
                    Symbols[LIdx]].NameLower, True);
              LX := FProj.CanonTypeX(FProj.AncestorOfX(LX));
            end;
            LChild := LM.Tree.Nodes[LChild].NextSibling;
          end;
        end;
        LSpec := LM.Tree.Nodes[LSpec].NextSibling;
      end;
      if LNames.Count = 0 then
        Continue;
      for var LUp := 1 to 64 do
      begin
        if not IsStructType(LT, nkClassType) then
          Break;
        LCM := FProj.Model(LT.UnitId);
        LScope := LCM.Symbols[LT.Sym].MemberScope;
        if (LScope <> NIL_SCOPE) and (LScope < LCM.Scopes.Count) then
          for var LIdx := 0 to LCM.Scopes[LScope].Symbols.Count - 1 do
          begin
            var LMem := LCM.Scopes[LScope].Symbols[LIdx];
            if (LCM.Symbols[LMem].Kind = skRoutine) and
               LNames.ContainsKey(LCM.Symbols[LMem].NameLower) then
            begin
              Hard(K(LT.UnitId, LMem));
              FDelegated.AddOrSetValue(K(LT.UnitId, LMem), True);
            end;
          end;
        LT := FProj.CanonTypeX(FProj.AncestorOfX(LT));
      end;
    end;
  finally
    LNames.Free;
  end;
end;

// The names the `$IF` / `$ELSEIF` expressions of model AMid read
// (IfNameRefs: a constant, `Declared(X)`'s argument - not a conditional
// symbol) are uses of what they denote: deleting `CLevel` of
// `{$IF CLevel < 2}`, or TProbe of `{$IF Declared(TProbe)}`, still compiles
// (dcc32 37.0 takes an unreadable `$IF` comparison as True, a bare unknown
// name and Declared() of it as False) - the other branch. Resolved as the
// unit's code sees the name (IfNameTarget); one no unit-level declaration
// answers - a dotted name's last segment - kept by name for MarkIfNamed. A
// directive in a branch not compiled counts too, as DirectiveNames'.
procedure TUnusedLint.MarkIfNames(AMid: Integer);
var
  LM: TPasSemaModel;
  LSeen: TDictionary<string, Boolean>;
  LTMid, LTSym: Integer;
  LName: string;
begin
  LM := FProj.Model(AMid);
  if LM.Tree.Source.IfNameRefs = nil then
    Exit;
  LSeen := TDictionary<string, Boolean>.Create;
  try
    for var LR in LM.Tree.Source.IfNameRefs do
    begin
      LName := PasFoldName(LR.Name);
      if not LSeen.TryAdd(LName, True) then
        Continue;
      if FNav.IfNameTarget(AMid, LName, LTMid, LTSym) then
        Hard(K(LTMid, LTSym))
      else
        FIfNames.AddOrSetValue(LName, True);
    end;
  finally
    LSeen.Free;
  end;
end;

// A member named by a `$IF` name MarkIfNames could not resolve - its last
// segment, `{$IF TFoo.CLevel > 1}` - is used: a row kept, never a wrong
// deletion.
procedure TUnusedLint.MarkIfNamed;
var
  LM: TPasSemaModel;
  LScope: Integer;
begin
  if FIfNames.Count = 0 then
    Exit;
  for var LC in FCands do
  begin
    LM := FProj.Model(LC.UnitId);
    LScope := LM.Symbols[LC.Sym].Scope;
    if (LScope >= 0) and (LScope < LM.Scopes.Count) and
       (LM.Scopes[LScope].Kind = sckStruct) and
       FIfNames.ContainsKey(LM.Symbols[LC.Sym].NameLower) then
      Hard(K(LC.UnitId, LC.Sym));
  end;
end;

// The names the EXTERNALSYM and NODEFINE directives of a model's files
// spell, folded: dcc binds each name (dcc32 37.0: E2003 once X is gone, or
// E2240 "$EXTERNALSYM and $NODEFINE not allowed for 'X'; only global
// symbols" when what is left of that name is no global), so the name is a
// use. The preprocessor
// drops both directives as C++ header trivia, so the text is read here; a
// directive in a branch not compiled counts too - a row kept, never a
// wrong deletion.
procedure TUnusedLint.DirectiveNames(LM: TPasSemaModel;
  ANames: TDictionary<string, Boolean>);
var
  LText, LWord: string;
  LI, LJ, LLen: Integer;
begin
  for var LFi := 0 to High(LM.Tree.Source.Files) do
  begin
    LText := LM.Tree.Source.Files[LFi].Source;
    LLen := Length(LText);
    LI := Pos('$', LText);
    while LI > 0 do
    begin
      // A directive opens with a brace or a parenthesis-star, then the
      // dollar sign and the word with no space between.
      if ((LI > 1) and (LText[LI - 1] = '{')) or ((LI > 2) and
         (LText[LI - 1] = '*') and (LText[LI - 2] = '(')) then
      begin
        LJ := LI + 1;
        while (LJ <= LLen) and CharInSet(LText[LJ], ['A'..'Z', 'a'..'z']) do
          Inc(LJ);
        LWord := UpperCase(Copy(LText, LI + 1, LJ - LI - 1));
        if (LWord = 'EXTERNALSYM') or (LWord = 'NODEFINE') then
        begin
          while (LJ <= LLen) and CharInSet(LText[LJ], [' ', #9, #10, #13]) do
            Inc(LJ);
          LI := LJ;
          while (LJ <= LLen) and (LText[LJ].IsLetterOrDigit or
            (LText[LJ] = '_')) do
            Inc(LJ);
          if LJ > LI then
            ANames.AddOrSetValue(PasFoldName(Copy(LText, LI, LJ - LI)), True);
        end;
      end;
      LI := Pos('$', LText, LI + 1);
    end;
  end;
end;

// A property a descendant redeclares - a bare `property X;`, usually
// republishing it - is used: removing it breaks the redeclaration (dcc32
// 37.0: E2147 "Property 'X' does not exist in base class"). MarkBound sees
// the redeclarations of the units it walks; this asks every descendant of
// the candidate's class, wherever it is - a library unit, a light one -
// which MarkBound does not walk. One DescendantTypes per class - the index
// alone, no demand and no rows (FindDescendants') - and a descendant's model
// hydrated only when it declares a property of the name: its symbols and
// scopes stay when its text is demoted.
procedure TUnusedLint.MarkRepublished;
var
  LM, LDM: TPasSemaModel;
  LKids: TDictionary<Int64, TArray<TPasExtRef>>;
  LHits: TArray<TPasExtRef>;
  LOwner, LScope, LP, LBMid, LBSym, LPMid, LPSym: Integer;
begin
  LKids := TDictionary<Int64, TArray<TPasExtRef>>.Create;
  try
    for var LC in FCands do
    begin
      if (LC.Kind <> skProperty) or FUsed.ContainsKey(K(LC.UnitId, LC.Sym)) then
        Continue;
      LM := FProj.Model(LC.UnitId);
      LScope := LM.Symbols[LC.Sym].Scope;
      if (LScope = NIL_SCOPE) or (LScope >= LM.Scopes.Count) or
         (LM.Scopes[LScope].Kind <> sckStruct) then
        Continue;
      LOwner := LM.Scopes[LScope].StructSym;
      if LOwner = NIL_SYM then
        Continue;
      if not LKids.TryGetValue(K(LC.UnitId, LOwner), LHits) then
      begin
        LHits := FNav.DescendantTypes(LC.UnitId, LOwner);
        LKids.Add(K(LC.UnitId, LOwner), LHits);
      end;
      for var LD in LHits do
      begin
        LDM := FProj.Model(LD.UnitId);
        LScope := LDM.Symbols[LD.Sym].MemberScope;
        if (LScope = NIL_SCOPE) or (LScope >= LDM.Scopes.Count) then
          Continue;
        LP := LDM.FindLocal(LScope, LM.Symbols[LC.Sym].NameLower);
        if (LP = NIL_SYM) or (LDM.Symbols[LP].Kind <> skProperty) or
           not FProj.EnsureHydrated(LD.UnitId) then
          Continue;
        // Every link up from the redeclaration: a link between is needed
        // as much as the candidate.
        LBMid := LD.UnitId;
        LBSym := LP;
        for var LDepth := 1 to 64 do
        begin
          if not FProj.PropertyRedeclPrev(LBMid, LBSym, LPMid, LPSym) then
            Break;
          LBMid := LPMid;
          LBSym := LPSym;
          Hard(K(LBMid, LBSym));
        end;
        if FUsed.ContainsKey(K(LC.UnitId, LC.Sym)) then
          Break;
      end;
    end;
  finally
    LKids.Free;
  end;
end;

// Does unit AMid take the place of a library unit of its name - one under
// the library trees (ANav.LibraryPaths, the installed $(BDS)\source) at
// another path, a patched Vcl.Menus? Every library .dcu that uses it was
// compiled against the original's interface: deleting a declaration of the
// copy fails in units the analysis never reads (F2051, F2613), whether the
// copy itself uses it or not.
function TUnusedLint.ReplacesLibrary(AMid: Integer): Boolean;
var
  LTrees: TArray<string>;
  LBds, LFiles, LOwn: string;
begin
  if FLibUnits = nil then
  begin
    FLibUnits := TDictionary<string, string>.Create;
    LTrees := FNav.LibraryPaths;
    LBds := GetEnvironmentVariable('BDS');
    if (LBds <> '') and TDirectory.Exists(TPath.Combine(LBds, 'source')) then
      LTrees := LTrees + [TPath.Combine(LBds, 'source')];
    for var LTree in LTrees do
      try
        if TDirectory.Exists(LTree) then
          for var LFile in TDirectory.GetFiles(LTree, '*.pas',
            TSearchOption.soAllDirectories) do
          begin
            var LKey := PasFoldName(TPath.GetFileNameWithoutExtension(LFile));
            if FLibUnits.TryGetValue(LKey, LFiles) then
              FLibUnits[LKey] := LFiles + '|' + LFile
            else
              FLibUnits.Add(LKey, LFile);
          end;
      except
        on Exception do;   // an unreadable tree names no unit
      end;
  end;
  Result := False;
  if not FLibUnits.TryGetValue(FProj.Model(AMid).UnitNameLower, LFiles) then
    Exit;
  LOwn := TPath.GetFullPath(FProj.ModelFile(AMid));
  for var LFile in LFiles.Split(['|']) do
    if not SameText(TPath.GetFullPath(LFile), LOwn) then
      Exit(True);
end;

// Is type ASym of LM a class or record helper
function TUnusedLint.IsHelperType(LM: TPasSemaModel; ASym: Integer): Boolean;
var
  LDef: Integer;
begin
  LDef := TPasSemaProject.TypeDefNodeIn(LM, ASym);
  Result := (LDef <> NIL_NODE) and (LM.Tree.Nodes[LDef].Kind = nkHelperType);
end;

// The helper member ASym of LM is declared in, or NIL_SYM.
function TUnusedLint.HelperOwner(LM: TPasSemaModel; ASym: Integer): Integer;
var
  LScope: Integer;
begin
  Result := NIL_SYM;
  LScope := LM.Symbols[ASym].Scope;
  if (LScope < 0) or (LScope >= LM.Scopes.Count) or
     (LM.Scopes[LScope].Kind <> sckStruct) or
     (LM.Scopes[LScope].StructSym = NIL_SYM) then
    Exit;
  if IsHelperType(LM, LM.Scopes[LScope].StructSym) then
    Result := LM.Scopes[LScope].StructSym;
end;

// The form file beside unit AMid (.dfm, .fmx), or ''.
function TUnusedLint.FormFileOf(AMid: Integer): string;
begin
  for var LExt in ['.dfm', '.fmx'] do
  begin
    Result := ChangeFileExt(FProj.ModelFile(AMid), LExt);
    if FileExists(Result) then
      Exit;
  end;
  Result := '';
end;

// The method names of every interface the analysis declares: a cheap no
// before InterfaceMembersOf's walk of a class's hierarchy.
procedure TUnusedLint.CollectIfaceNames;
var
  LM: TPasSemaModel;
  LScope: Integer;
begin
  // A method reference type's one method (ListedInterfaces).
  FIfaceNames.AddOrSetValue('invoke', True);
  for var LMid := 0 to FProj.ModelCount - 1 do
  begin
    LM := FProj.Model(LMid);
    for var LSym := 0 to LM.SymCount - 1 do
    begin
      if (LM.Symbols[LSym].Kind <> skType) or
         (LM.Symbols[LSym].TypeCat <> tcInterface) then
        Continue;
      LScope := LM.Symbols[LSym].MemberScope;
      if (LScope <> NIL_SCOPE) and (LScope < LM.Scopes.Count) then
        for var LIdx := 0 to LM.Scopes[LScope].Symbols.Count - 1 do
          FIfaceNames.AddOrSetValue(LM.Symbols[LM.Scopes[LScope].Symbols[LIdx]].
            NameLower, True);
    end;
  end;
end;

// Does a package (.dpk) of the analysis list unit AMid in its `contains`
// clause? The `requires` clause (Aux 1) names packages, not units.
function TUnusedLint.InPackage(AMid: Integer): Boolean;
var
  LM: TPasSemaModel;
  LN: Integer;
begin
  if FPackaged = nil then
  begin
    FPackaged := TDictionary<Integer, Boolean>.Create;
    for var LPk := 0 to FProj.ModelCount - 1 do
    begin
      if not SameText(ExtractFileExt(FProj.ModelFile(LPk)), '.dpk') or
         not FProj.EnsureHydrated(LPk) then
        Continue;
      LM := FProj.Model(LPk);
      if (Length(LM.Tree.Nodes) = 0) or
         (LM.Tree.Nodes[0].Kind <> nkPackage) then
        Continue;
      for var LU in LM.UsesList do
      begin
        if LU.UnitId < 0 then
          Continue;
        LN := LU.NameNode;
        while (LN <> NIL_NODE) and (LM.Tree.Nodes[LN].Kind <> nkUsesClause) do
          LN := LM.Tree.Nodes[LN].Parent;
        if (LN <> NIL_NODE) and (LM.Tree.Nodes[LN].Aux <> 1) then
          FPackaged.AddOrSetValue(LU.UnitId, True);
      end;
    end;
  end;
  Result := FPackaged.ContainsKey(AMid);
end;

// `procedure Register;` in the interface of a unit a package contains: the
// IDE calls it by that name when it loads the package (a design-time
// package registers its components, wizards and editors there), and no
// code of the group does.
function TUnusedLint.IsPackageRegister(LM: TPasSemaModel; AMid,
  ASym: Integer): Boolean;
begin
  Result := False;
  if (LM.Symbols[ASym].Kind <> skRoutine) or
     (LM.Symbols[ASym].NameLower <> 'register') or
     (LM.Symbols[ASym].Scope <> LM.InterfaceScope) or
     (LM.RoutineHead(ASym) <> rhProcedure) then
    Exit;
  if LM.Symbols[ASym].MemberScope <> NIL_SCOPE then
    for var LP in LM.Scopes[LM.Symbols[ASym].MemberScope].Symbols do
      if LM.Symbols[LP].Kind = skParam then
        Exit;
  Result := InPackage(AMid);
end;

procedure TUnusedLint.SetLibrary(const ALibrary: TPasUnusedLibrary);
begin
  FPackagesInternal := ALibrary.PackagesInternal;
  FreeAndNil(FApiUnits);
  if ALibrary.Units = nil then
    Exit;
  FApiUnits := TDictionary<Integer, Boolean>.Create;
  for var LMid in ALibrary.Units do
    FApiUnits.AddOrSetValue(LMid, True);
end;

// Is ASym of AMid exported (TPasUnusedLibrary): its unit a library's, and
// it a declaration another unit can name - in the interface section (spec
// 1.1.2), or a member of a type declared there, at any depth, none of the
// types on the way nor it `private` or `strict private` (11.2.1: plain
// private is the declaring unit's alone; protected a descendant reaches).
function TUnusedLint.Exported(AMid, ASym: Integer): Boolean;
var
  LM: TPasSemaModel;
  LScope, LSym: Integer;
begin
  Result := False;
  if not (((FApiUnits <> nil) and FApiUnits.ContainsKey(AMid)) or
     (not FPackagesInternal and InPackage(AMid))) then
    Exit;
  LM := FProj.Model(AMid);
  LSym := ASym;
  LScope := LM.Symbols[LSym].Scope;
  while (LScope >= 0) and (LScope < LM.Scopes.Count) and
        (LM.Scopes[LScope].Kind = sckStruct) do
  begin
    if (LM.Symbols[LSym].Visibility in [svPrivate, svStrictPrivate]) or
       (LM.Scopes[LScope].StructSym = NIL_SYM) then
      Exit;
    LSym := LM.Scopes[LScope].StructSym;
    LScope := LM.Symbols[LSym].Scope;
  end;
  Result := (LScope <> NIL_SCOPE) and (LScope = LM.InterfaceScope);
end;

// The declarations of unit AMid weighed - those not reached another way.
procedure TUnusedLint.Collect(AMid: Integer);
var
  LM: TPasSemaModel;
  LS: TSemaSymbol;
  LKind: TSemaScopeKind;
  LOwner, LNode, LFi, LLine, LCol, LTFi, LTLine, LTCol, LSym: Integer;
  LC: TPasUnusedSymbol;
  LSkip, LIface: Boolean;
  LImpl: TArray<Int64>;

  procedure Skip(AWhy: TPasUnusedSkip);
  begin
    Inc(FSkips[AWhy]);
    LSkip := True;
    if FSkipOf <> nil then
      FSkipOf.AddOrSetValue(K(AMid, LSym), AWhy);
  end;

begin
  if not FProj.EnsureHydrated(AMid) then
    Exit;
  LM := FProj.Model(AMid);
  if Generated(LM, FProj.ModelFile(AMid)) then
  begin
    Inc(FSkips[usGenerated]);
    if FOnly <> nil then
      for LSym := 0 to LM.SymCount - 1 do
        if FOnly.ContainsKey(K(AMid, LSym)) then
          FSkipOf.AddOrSetValue(K(AMid, LSym), usGenerated);
    Exit;
  end;
  if ReplacesLibrary(AMid) then
  begin
    Inc(FSkips[usReplacesLibrary]);
    if FOnly <> nil then
      for LSym := 0 to LM.SymCount - 1 do
        if FOnly.ContainsKey(K(AMid, LSym)) then
          FSkipOf.AddOrSetValue(K(AMid, LSym), usReplacesLibrary);
    Exit;
  end;
  FDirNames.Clear;
  DirectiveNames(LM, FDirNames);
  for LSym := 0 to LM.SymCount - 1 do
  begin
    if (FOnly <> nil) and not FOnly.ContainsKey(K(AMid, LSym)) then
      Continue;
    // Collected or skipped already (a unit asked about again, Extend).
    if FCount.ContainsKey(K(AMid, LSym)) or ((FSkipOf <> nil) and
       FSkipOf.ContainsKey(K(AMid, LSym))) then
      Continue;
    LS := LM.Symbols[LSym];
    // A value of a named enum (TypeSym, 2.2.4) named in code is a use of its
    // type (MarkBound): `Ord(grpError)` needs TGroups (E2003 without it).
    if (LS.Kind = skEnumValue) and (LS.TypeSym <> NIL_SYM) then
      FEnumOf.AddOrSetValue(K(AMid, LSym), K(AMid, LS.TypeSym));
    // A nameless symbol is the type an anonymous method makes for itself
    // (25 rows "unused-symbol  (type)" on a client group): nothing names it.
    if (LS.DeclNode = NIL_NODE) or (LS.NameLower = '') or
       (LS.Flags * [sfBuiltin, sfCompletesForward] <> []) or
       not (LS.Kind in [skType, skVar, skConst, skField, skRoutine,
         skProperty]) or (LS.Scope < 0) or (LS.Scope >= LM.Scopes.Count) then
      Continue;
    LKind := LM.Scopes[LS.Scope].Kind;
    // A routine's locals are dcc's hints; its nested routines are not.
    if not ((LKind in [sckUnit, sckImplementation, sckStruct]) or
       ((LKind = sckRoutine) and (LS.Kind = skRoutine))) then
      Continue;
    if not VisPos(LM, LM.Tree.NodeLeftmostVis(LS.DeclNode), LFi, LLine,
       LCol) then
      Continue;
    LSkip := False;
    LIface := False;
    LImpl := nil;
    LC := Default(TPasUnusedSymbol);
    LOwner := NIL_SYM;
    if LKind = sckStruct then
      LOwner := LM.Scopes[LS.Scope].StructSym;
    if LOwner <> NIL_SYM then
    begin
      // An interface's member is reached by its name, through the
      // interface or a descendant of it - weighed. Not a dispinterface's,
      // which a Variant call runs by its DISPID.
      if LM.Symbols[LOwner].TypeCat = tcInterface then
      begin
        if IsDispInterface(LM, LOwner) then
          Skip(usInterface)
        else
          LIface := True;
      end
      // Published in a class that is no TComponent (its ancestry followed
      // to TObject without meeting it): no form binds it by name, only
      // RTTI, Assign or DefineProperties reach it - weighed, a row always
      // with the doubt `published` (Alex, 0.211.0). That holds for a
      // TPersistent and under `$M+` / `$TYPEINFO ON`, which publish the
      // unnamed first section as well. Where the ancestry is not known, or
      // the class is a component, not weighed.
      else if ((LS.Visibility in [svPublished, svAutomated]) or
        ((LS.Visibility = svDefault) and
        (LM.Symbols[LOwner].TypeCat = tcClass) and
        Streams(XPlain(AMid, LOwner)))) and not
        PublishedWeighed(XPlain(AMid, LOwner)) then
        Skip(usPublished);
      LC.RecordField := (LS.Kind = skField) and
        (LM.Symbols[LOwner].TypeCat = tcRecord);
    end;
    if not LSkip and not LIface and (LS.Kind = skRoutine) then
    begin
      LNode := LS.DeclNode;
      while (LNode <> NIL_NODE) and (LM.Tree.Nodes[LNode].Kind <> nkRoutine) do
        LNode := LM.Tree.Nodes[LNode].Parent;
      if LM.RoutineHead(LSym) = rhOperator then
        Skip(usOperator)
      else if (sfOverrideDirective in LS.Flags) or ((LNode <> NIL_NODE) and
        (HasDirective(LM, LNode, 'virtual') or HasDirective(LM, LNode,
        'dynamic') or HasDirective(LM, LNode, 'override') or
        HasDirective(LM, LNode, 'abstract') or HasDirective(LM, LNode,
        'message'))) then
        Skip(usDispatch)
      // A class constructor or destructor runs at the unit's initialization
      // and finalization, never named. The declaration in the class starts
      // at `constructor` (the `class` word is the routine node's Aux,
      // IsClassCtorDtor); a body without one in the class at `class`.
      else if LM.IsClassCtorDtor(LSym) or ((LM.RoutineHead(LSym) in
        [rhConstructor, rhDestructor]) and (LNode <> NIL_NODE) and
        VisPos(LM, LM.Tree.NodeLeftmostVis(LNode), LTFi, LTLine, LTCol) and
        SameText(Copy(LM.Tree.Source.Files[LTFi].LineText(LTLine), LTCol, 6),
        'class ')) then
        Skip(usClassCtor)
      // `[MaxLength(10)]` runs MaxLengthAttribute.Create: an attribute's
      // constructor is called by the attribute, which names the class.
      else if (LM.RoutineHead(LSym) = rhConstructor) and (LOwner <> NIL_SYM)
        and DescendsFrom(XPlain(AMid, LOwner), 'tcustomattribute') then
        Skip(usAttribute)
      // A method an interface its class lists names implements it (dcc
      // pairs them by name): used as long as an interface method of that
      // name is - a row made by it when every one is a row (LImpl, a use
      // placed in each). Not weighed when one is a library interface's (its
      // calls are the library's) or a method reference type's Invoke.
      else if (LOwner <> NIL_SYM) and FIfaceNames.ContainsKey(LS.NameLower) and
        InterfaceMembersOf(XPlain(AMid, LOwner)).TryGetValue(LS.NameLower,
        LImpl) then
      begin
        for var LI in LImpl do
          if LI = -1 then
          begin
            Skip(usImplements);
            Break;
          end;
      end
      else if (LOwner = NIL_SYM) and IsPackageRegister(LM, AMid, LSym) then
        Skip(usPackageRegister);
    end;
    // `for X in L` calls L.GetEnumerator, then the enumerator's MoveNext and
    // Current, none of them by a name in the code.
    if not LSkip and (LOwner <> NIL_SYM) and
       (LS.Kind in [skRoutine, skProperty]) and
       ((LS.NameLower = 'getenumerator') or (LS.NameLower = 'movenext') or
       (LS.NameLower = 'current')) then
      Skip(usForIn);
    // A library's exported declaration (TPasUnusedLibrary): a program the
    // analysis does not see may use it - used, and what it uses with it.
    // Last, so a published or virtual one keeps its own reason.
    if not LSkip and Exported(AMid, LSym) then
      Skip(usExported);
    if LSkip then
      Continue;
    LC.UnitId := AMid;
    LC.Sym := LSym;
    LC.FileName := LM.Tree.Source.FileNames[LFi];
    LC.Line := LLine;
    LC.Col := LCol;
    LC.Name := QualifiedName(LM, LSym);
    LC.Kind := LS.Kind;
    if LS.Kind = skRoutine then
      LC.Head := LM.RoutineHead(LSym);
    FCands.Add(LC);
    FCount.AddOrSetValue(K(AMid, LSym), 0);
    FCandNames.AddOrSetValue(LS.NameLower, True);
    // Implementing interface methods (LImpl): a use sitting in each of them -
    // dead when they all are (Derive), live when one is not weighed here.
    if LImpl <> nil then
    begin
      var LSite := Default(TUnusedSite);
      LSite.Users := LImpl;
      LSite.At := Format('%s:%d', [ExtractFileName(LC.FileName), LC.Line]);
      var LSites: TList<TUnusedSite>;
      if not FUses.TryGetValue(K(AMid, LSym), LSites) then
      begin
        LSites := TList<TUnusedSite>.Create;
        FUses.Add(K(AMid, LSym), LSites);
      end;
      LSites.Add(LSite);
      FUsed.AddOrSetValue(K(AMid, LSym), True);
    end;
    // Used without a name in code: a property delegating an interface, a
    // global an EXTERNALSYM / NODEFINE directive names.
    if ((LS.Kind = skProperty) and DelegatesInterface(LM, LSym)) or
       ((LKind in [sckUnit, sckImplementation]) and
       FDirNames.ContainsKey(LS.NameLower)) then
      Hard(K(AMid, LSym));
  end;
end;

// The symbol of model AMid whose declaration name is ANode. A table per
// model, built on the first ask: only the models a reference hit lands on a
// declaration of are asked (a property redeclared).
function TUnusedLint.DeclaredAt(AMid, ANode: Integer;
  out ASym: Integer): Boolean;
var
  LMap: TDictionary<Integer, Integer>;
begin
  if not FDeclAt.TryGetValue(AMid, LMap) then
  begin
    LMap := DeclMapOf(AMid);
    FDeclAt.Add(AMid, LMap);
  end;
  Result := LMap.TryGetValue(ANode, ASym);
end;

// What a bare `inherited;` of model AMid runs is used: it names nothing a
// reference search finds.
procedure TUnusedLint.MarkBound(AMid: Integer);
var
  LM: TPasSemaModel;
  LBMid, LBSym, LCtx, LN: Integer;
  LEnum: Int64;
begin
  if not FProj.EnsureHydrated(AMid) then
    Exit;
  LM := FProj.Model(AMid);
  MarkDelegates(AMid);
  MarkIfNames(AMid);
  for var LI := 0 to High(LM.Tree.Nodes) do
    if (LM.Tree.Nodes[LI].Kind = nkInherited) and
       (LM.Tree.Nodes[LI].FirstChild = NIL_NODE) and
       FProj.BareInheritedTarget(AMid, LI, LBMid, LBSym, LCtx) then
    begin
      // A use placed like a reference hit, where it is written kept until
      // PlaceInherited places a candidate's (most such calls run a virtual
      // method, never a candidate): dead when the routine running it is.
      FUsed.AddOrSetValue(K(LBMid, LBSym), True);
      var LAt: TList<Int64>;
      if not FInherits.TryGetValue(K(LBMid, LBSym), LAt) then
      begin
        LAt := TList<Int64>.Create;
        FInherits.Add(K(LBMid, LBSym), LAt);
      end;
      LAt.Add(K(AMid, LI));
    end;
  // The bindings, counted: a declaration bound more often than its own
  // sites could make it (its declaration, implementation header, forward)
  // is used, and Search does not ask for its references.
  // A binding of an enum value (FEnumOf) other than its own declaration
  // marks the enum type.
  // Only uses are counted: a declared name (nfName - the implementation
  // header's, a forward's) and the declaration itself are not, so a count
  // above what the reference search places is a use it missed (Search).
  for var LI := 0 to High(LM.RefMap) do
    if LM.RefMap[LI] = NIL_SYM then
      Continue
    else if FCount.TryGetValue(K(AMid, LM.RefMap[LI]), LN) then
    begin
      if not (nfName in LM.Tree.Nodes[LI].Flags) and
         (LM.Symbols[LM.RefMap[LI]].DeclNode <> LI) then
        FCount[K(AMid, LM.RefMap[LI])] := LN + 1;
    end
    else if FEnumOf.TryGetValue(K(AMid, LM.RefMap[LI]), LEnum) and
      (LM.Symbols[LM.RefMap[LI]].DeclNode <> LI) then
      Hard(LEnum);
  for var LP in LM.ExtRefMap do
    if FCount.TryGetValue(K(LP.Value.UnitId, LP.Value.Sym), LN) then
    begin
      if not (nfName in LM.Tree.Nodes[LP.Key].Flags) then
        FCount[K(LP.Value.UnitId, LP.Value.Sym)] := LN + 1;
    end
    else if FEnumOf.TryGetValue(K(LP.Value.UnitId, LP.Value.Sym), LEnum) then
      Hard(LEnum);
  // A property redeclared below (`property X;`, a published one too) needs
  // every link above it: removing one breaks the redeclaration (E2003).
  for var LSym := 0 to LM.SymCount - 1 do
  begin
    if LM.Symbols[LSym].Kind <> skProperty then
      Continue;
    LBMid := AMid;
    LBSym := LSym;
    for var LDepth := 1 to 64 do
    begin
      if not FProj.PropertyRedeclPrev(LBMid, LBSym, LN, LCtx) then
        Break;
      LBMid := LN;
      LBSym := LCtx;
      if not FHard.TryAdd(K(LBMid, LBSym), True) then
        Break;   // the rest of the chain is marked already
      FUsed.AddOrSetValue(K(LBMid, LBSym), True);
    end;
  end;
  MarkUnbound(AMid, FCandNames);
end;

procedure TUnusedLint.MarkUnbound(AMid: Integer;
  ANames: TDictionary<string, Boolean>);
var
  LM: TPasSemaModel;
  LN: Integer;
begin
  if not FProj.EnsureHydrated(AMid) then
    Exit;
  LM := FProj.Model(AMid);
  // A name the analysis bound to nothing, where a candidate's name is
  // written: what dcc binds there is not known here (a doubt on the row).
  // Keyed by name and qualifier (UnboundKey): `X.Name` with X bound to a
  // known type is that type's member, not a candidate's of another class;
  // with X bound to nothing it is a member of a type named X, or of
  // anything ('*') when X's type is not known; a bare name is ''.
  for var LI := 0 to High(LM.Tree.Nodes) do
  begin
    // A declared name (nfName: a variable's, a parameter's, each segment of
    // `procedure TFoo.Bar`) is no use: the implementation header's TFoo and
    // Bar are bound to nothing.
    if (LM.Tree.Nodes[LI].Kind <> nkIdent) or
       (nfName in LM.Tree.Nodes[LI].Flags) or
       ((LI < Length(LM.RefMap)) and (LM.RefMap[LI] <> NIL_SYM)) or
       LM.ExtRefMap.ContainsKey(LI) then
      Continue;
    var LName := LM.Tree.NodeNameLower(LI);
    if not ANames.ContainsKey(LName) or DeclaredAt(AMid, LI, LN) then
      Continue;
    var LQual := '';
    var LP := LM.Tree.Nodes[LI].Parent;
    if (LP <> NIL_NODE) and (LM.Tree.Nodes[LP].Kind = nkMember) and
       (LM.Tree.Nodes[LP].FirstChild <> LI) then
    begin
      var LBase := LM.Tree.Nodes[LP].FirstChild;
      if ((LBase < Length(LM.RefMap)) and (LM.RefMap[LBase] <> NIL_SYM)) or
         LM.ExtRefMap.ContainsKey(LBase) then
      begin
        var LBX := FProj.CanonTypeX(FProj.WithTargetTypeX(AMid, LBase));
        if XValid(LBX) then
        begin
          // `V.Name` on a Variant: a late-bound call - the doubt of an
          // IDispatch descendant's member of that name (IfaceDoubt).
          if (FProj.Model(LBX.UnitId).Symbols[LBX.Sym].TypeCat = tcVariant)
             and not FLateNames.ContainsKey(LName) then
          begin
            var LVFi, LVLine, LVCol: Integer;
            if VisPos(LM, LM.Tree.NodeLeftmostVis(LI), LVFi, LVLine, LVCol) then
              FLateNames.Add(LName, Format('%s:%d', [ExtractFileName(
                LM.Tree.Source.FileNames[LVFi]), LVLine]));
          end;
          Continue;   // a member of a type the index knows: not ours
        end;
        LQual := '*';
      end
      else if LM.Tree.Nodes[LBase].Kind = nkIdent then
        LQual := LM.Tree.NodeNameLower(LBase)
      else
        LQual := '*';
    end;
    if FUnbound.ContainsKey(LName + '|' + LQual) then
      Continue;
    var LFi, LLine, LCol: Integer;
    if VisPos(LM, LM.Tree.NodeLeftmostVis(LI), LFi, LLine, LCol) then
      FUnbound.Add(LName + '|' + LQual, Format('%s:%d', [ExtractFileName(
        LM.Tree.Source.FileNames[LFi]), LLine]));
  end;
end;

// What hit AH binds (Search): its model and node, the declaration it is
// bound to - or declares (Declared: a descendant's `property X;`) - or
// ByName (the hit cannot be mapped back). AReadOnly: on a pool worker -
// what would write (IdentAt's cache, DeclaredAt's map, a hydration) is not
// done and Deferred says so; the caller places the hit again on its thread.
// The site (SiteOf) is made too when AH binds a candidate.
function TUnusedLint.PlaceHit(const AH: TPasRefHit;
  AReadOnly: Boolean): TUnusedHit;
var
  LM: TPasSemaModel;
  LIdent: TPasNavIdent;
  LExt: TPasExtRef;
  LNotReady: Boolean;
begin
  Result := Default(TUnusedHit);
  Result.Mid := FNav.ModelIdOf(AH.FilePath);
  Result.Node := NIL_NODE;
  LM := nil;
  if Result.Mid >= 0 then
  begin
    LM := FProj.Model(Result.Mid);
    if AH.Implicit then
      Result.Node := AH.IndexNode
    else if AReadOnly then
    begin
      if not FNav.IdentNodeAt(Result.Mid, AH.Line, AH.Col, Result.Node,
         LNotReady) then
        Result.Node := NIL_NODE;
      if LNotReady then
      begin
        Result.Deferred := True;
        Exit;
      end;
    end
    else if FNav.IdentAt(Result.Mid, AH.Line, AH.Col, LIdent) then
      Result.Node := LIdent.Node;
  end;
  if Result.Node = NIL_NODE then
  begin
    Result.ByName := True;
    Exit;
  end;
  if (Result.Node >= 0) and (Result.Node < Length(LM.RefMap)) and
     (LM.RefMap[Result.Node] <> NIL_SYM) then
  begin
    Result.BMid := Result.Mid;
    Result.BSym := LM.RefMap[Result.Node];
  end
  else if LM.ExtRefMap.TryGetValue(Result.Node, LExt) then
  begin
    Result.BMid := LExt.UnitId;
    Result.BSym := LExt.Sym;
  end
  else if AReadOnly and not FDeclAt.ContainsKey(Result.Mid) then
  begin
    Result.Deferred := True;
    Exit;
  end
  else if DeclaredAt(Result.Mid, Result.Node, Result.BSym) then
  begin
    Result.BMid := Result.Mid;
    Result.Declared := True;
  end
  else
  begin
    Result.ByName := True;
    Exit;
  end;
  // The site, for a candidate: whether it is still weighed when the hit is
  // applied (FHard) is decided then.
  if FCount.ContainsKey(K(Result.BMid, Result.BSym)) then
    Result.Site := SiteOf(AH, Result.Mid, Result.Node, AReadOnly,
      Result.SiteReady);
end;

// The site hit AH (on node ANode of model AMid) makes. AReady False: on a
// pool worker (AReadOnly), a step that writes was needed - made again on the
// caller's thread.
function TUnusedLint.SiteOf(const AH: TPasRefHit; AMid, ANode: Integer;
  AReadOnly: Boolean; out AReady: Boolean): TUnusedSite;
var
  LM: TPasSemaModel;
begin
  Result := Default(TUnusedSite);
  LM := FProj.Model(AMid);
  AReady := False;
  if not UsersOf(LM, AMid, ANode, AReadOnly, Result.Users) then
    Exit;
  if not PlainWrite(LM, AMid, ANode, AReadOnly, Result.Write, Result.Call) then
    Exit;
  Result.At := Format('%s:%d', [ExtractFileName(AH.FilePath), AH.Line]);
  Result.Place.FileName := AH.FilePath;
  Result.Place.Line := AH.Line;
  Result.Place.Col := AH.Col;
  Result.Place.Computed := Result.Call;
  AReady := True;
end;

// Every hit placed (PlaceHit), on the pool: first, on this thread, the hit
// models hydrated with their position caches and DeclaredAt's maps built.
function TUnusedLint.PlaceHits(AHits: TList<TPasRefHit>): TArray<TUnusedHit>;
var
  LMids: TArray<Integer>;
  LSeen: TDictionary<Integer, Boolean>;
  LResult: TArray<TUnusedHit>;
  LHits: TArray<TPasRefHit>;
begin
  LHits := AHits.ToArray;
  LMids := nil;
  LSeen := TDictionary<Integer, Boolean>.Create;
  try
    for var LH in LHits do
    begin
      var LMid := FNav.ModelIdOf(LH.FilePath);
      if (LMid >= 0) and LSeen.TryAdd(LMid, True) then
        LMids := LMids + [LMid];
    end;
  finally
    LSeen.Free;
  end;
  FNav.PrepareCaches(LMids);
  PrepareDeclAt(LMids);
  SetLength(LResult, Length(LHits));
  FProj.ParallelRun(High(LHits),
    procedure(AIdx: Integer)
    begin
      LResult[AIdx] := PlaceHit(LHits[AIdx], True);
    end);
  Result := LResult;
end;

// DeclaredAt's maps of AMids, built on the pool (each reads its model only)
// and added here: afterwards DeclaredAt of them only reads.
procedure TUnusedLint.PrepareDeclAt(const AMids: TArray<Integer>);
var
  LTodo: TArray<Integer>;
  LMaps: TArray<TDictionary<Integer, Integer>>;
begin
  LTodo := nil;
  for var LMid in AMids do
    if not FDeclAt.ContainsKey(LMid) then
      LTodo := LTodo + [LMid];
  SetLength(LMaps, Length(LTodo));
  FProj.ParallelRun(High(LTodo),
    procedure(AIdx: Integer)
    begin
      LMaps[AIdx] := DeclMapOf(LTodo[AIdx]);
    end);
  for var LIdx := 0 to High(LTodo) do
    FDeclAt.Add(LTodo[LIdx], LMaps[LIdx]);
end;

function TUnusedLint.DeclMapOf(AMid: Integer): TDictionary<Integer, Integer>;
var
  LM: TPasSemaModel;
begin
  Result := TDictionary<Integer, Integer>.Create;
  LM := FProj.Model(AMid);
  for var LSym := 0 to LM.SymCount - 1 do
    if LM.Symbols[LSym].DeclNode <> NIL_NODE then
      Result.AddOrSetValue(LM.Symbols[LSym].DeclNode, LSym);
end;

// The references of every candidate in one pass: a hit marks what it binds
// to, and a property every link up its redeclaration chain (a descendant's
// `property X;` binds to its own link, and removing the ancestor's breaks
// it). A class a form file names is used.
procedure TUnusedLint.Search;
var
  LRefs: TArray<TPasExtRef>;
  LExt: TPasExtRef;
  LHits: TList<TPasRefHit>;
  LByName: TDictionary<string, Boolean>;
  LBMid, LBSym, LPMid, LPSym, LN: Integer;
  LNew: TDictionary<Int64, Boolean>;
  LPlaced: TArray<TUnusedHit>;
  LPlacedN: TDictionary<Int64, Integer>;  // a new candidate's placed hits
begin
  MarkRepublished;
  // The candidates not searched yet: all of them, but in CheckUnusedSymbols'
  // later rounds (Extend) only the ones a round added.
  LNew := TDictionary<Int64, Boolean>.Create;
  for var LC in FCands do
    if FSearched.TryAdd(K(LC.UnitId, LC.Sym), True) then
      LNew.Add(K(LC.UnitId, LC.Sym), True);
  LRefs := nil;
  for var LC in FCands do
    // Used by a bare inherited alone is searched too: its other uses decide
    // whether that is all.
    if not LNew.ContainsKey(K(LC.UnitId, LC.Sym)) or
       FHard.ContainsKey(K(LC.UnitId, LC.Sym)) then
      Continue
    else if FCount[K(LC.UnitId, LC.Sym)] > UNUSED_MAX_SEARCHED then
      Hard(K(LC.UnitId, LC.Sym))
    else
    begin
      LExt.UnitId := LC.UnitId;
      LExt.Sym := LC.Sym;
      LRefs := LRefs + [LExt];
    end;
  LByName := TDictionary<string, Boolean>.Create;
  LHits := TList<TPasRefHit>.Create;
  LPlacedN := TDictionary<Int64, Integer>.Create;
  try
    if LRefs <> nil then
    begin
      // Not searched: only the library bodies the demand would have made
      // full (UnusedLintDemand) - the rest cannot name a candidate.
      var LAny: Boolean;
      var LWithin := LibraryWithin(LAny);
      FNav.CollectReferencesOfAll(LRefs, LHits, False, -1, LWithin);
    end;
    // Each hit placed on the pool (PlaceHits: what it binds, the site it
    // makes - reads only), then applied here in the hits' order, as one
    // loop did it.
    LPlaced := PlaceHits(LHits);
    for var LIdx := 0 to LHits.Count - 1 do
    begin
      var LH := LHits[LIdx];
      var LP := LPlaced[LIdx];
      if LP.Deferred then
        LP := PlaceHit(LH, False);
      // A hit that cannot be mapped back to what it binds - in an include
      // file, which no model is named after - marks every candidate of the
      // name it highlights: a use is never lost, a namesake kept at worst.
      if LP.ByName then
      begin
        LByName.AddOrSetValue(LowerCase(Copy(LH.Snippet, LH.HiFrom + 1,
          LH.HiTo - LH.HiFrom)), True);
        Continue;
      end;
      LBMid := LP.BMid;
      LBSym := LP.BSym;
      // A descendant's `property X;` is a declaration naming the
      // ancestor's: the property it declares, and every link up.
      if LP.Declared then
        Hard(K(LBMid, LBSym));
      FUsed.AddOrSetValue(K(LBMid, LBSym), True);
      if LNew.ContainsKey(K(LBMid, LBSym)) then
      begin
        if not LPlacedN.TryGetValue(K(LBMid, LBSym), LN) then
          LN := 0;
        LPlacedN.AddOrSetValue(K(LBMid, LBSym), LN + 1);
      end;
      // Placed: the declarations it sits in, and whether it is assigned.
      if FCount.ContainsKey(K(LBMid, LBSym)) and
         not FHard.ContainsKey(K(LBMid, LBSym)) then
      begin
        var LSites: TList<TUnusedSite>;
        if not FUses.TryGetValue(K(LBMid, LBSym), LSites) then
        begin
          LSites := TList<TUnusedSite>.Create;
          FUses.Add(K(LBMid, LBSym), LSites);
        end;
        if not LP.SiteReady then
          LP.Site := SiteOf(LH, LP.Mid, LP.Node, False, LP.SiteReady);
        LSites.Add(LP.Site);
      end;
      for var LDepth := 1 to 64 do
      begin
        if (FProj.Model(LBMid).Symbols[LBSym].Kind <> skProperty) or
           not FProj.PropertyRedeclPrev(LBMid, LBSym, LPMid, LPSym) then
          Break;
        LBMid := LPMid;
        LBSym := LPSym;
        Hard(K(LBMid, LBSym));
      end;
    end;
    for var LC in FCands do
      if LByName.ContainsKey(FProj.Model(LC.UnitId).Symbols[LC.Sym].NameLower)
      then
        Hard(K(LC.UnitId, LC.Sym));
    // Bound more often than the search placed: a use it does not find (on a
    // client group, calls through a record helper's method from a unit the
    // project compiles) - used, and never a row made by rows.
    for var LC in FCands do
      if LNew.ContainsKey(K(LC.UnitId, LC.Sym)) and
         not FHard.ContainsKey(K(LC.UnitId, LC.Sym)) then
      begin
        if not LPlacedN.TryGetValue(K(LC.UnitId, LC.Sym), LN) then
          LN := 0;
        if FCount[K(LC.UnitId, LC.Sym)] > LN then
          Hard(K(LC.UnitId, LC.Sym));
      end;
  finally
    LPlacedN.Free;
    LByName.Free;
    LHits.Free;
  end;
  // A class a form file names - a frame placed on a form, a module - and a
  // member of a class's unnamed first section one binds: a handler
  // (`OnClick = M`), a component (`object X: TC`). Such a member is
  // published, and not weighed, when the class is seen to stream; when its
  // ancestry is not followed to TPersistent the form still binds it by name
  // (TReader: MethodAddress, FieldAddress), and deleting it compiles and
  // fails when the form is created.
  // A used one is asked by Derive, when it may be a row made by rows.
  for var LC in FCands do
    if LNew.ContainsKey(K(LC.UnitId, LC.Sym)) and
       not FUsed.ContainsKey(K(LC.UnitId, LC.Sym)) and
       FormBinds(LC.UnitId, LC.Sym) then
      Hard(K(LC.UnitId, LC.Sym));
  LNew.Free;
end;

// Does a form file bind (AMid, ASym): a class it names, or a member of a
// class's unnamed first section (a handler, a component)? Asked once each.
function TUnusedLint.FormBinds(AMid, ASym: Integer): Boolean;
var
  LCM: TPasSemaModel;
  LScope: Integer;
begin
  if FFormAsked.TryGetValue(K(AMid, ASym), Result) then
    Exit;
  Result := False;
  LCM := FProj.Model(AMid);
  LScope := LCM.Symbols[ASym].Scope;
  if ((LCM.Symbols[ASym].Kind = skType) and
     (LCM.Symbols[ASym].TypeCat = tcClass)) or
     ((LCM.Symbols[ASym].Kind in [skRoutine, skField]) and
     (LCM.Symbols[ASym].Visibility = svDefault) and (LScope >= 0) and
     (LScope < LCM.Scopes.Count) and
     (LCM.Scopes[LScope].Kind = sckStruct) and
     (LCM.Scopes[LScope].StructSym <> NIL_SYM) and
     (LCM.Symbols[LCM.Scopes[LScope].StructSym].TypeCat = tcClass)) then
  begin
    // The form files read as they are now once per run, not once per
    // declaration asked: each read stats every form file of the group, and
    // a project-wide run asks thousands.
    Result := Length(FNav.FindFormSites(AMid, ASym, not FFormsRead)) > 0;
    FFormsRead := True;
  end;
  FFormAsked.Add(K(AMid, ASym), Result);
end;

// The bare `inherited;` uses of the candidates (MarkBound) joined to their
// placed hits; anything else they run stays used.
procedure TUnusedLint.PlaceInherited;
var
  LSites: TList<TUnusedSite>;
  LAt: TList<Int64>;
  LM: TPasSemaModel;
  LMid, LNode, LFi, LLine, LCol: Integer;
begin
  for var LC in FCands do
  begin
    var LKey := K(LC.UnitId, LC.Sym);
    if FHard.ContainsKey(LKey) or not FInherits.TryGetValue(LKey, LAt) then
      Continue;
    if not FUses.TryGetValue(LKey, LSites) then
    begin
      LSites := TList<TUnusedSite>.Create;
      FUses.Add(LKey, LSites);
    end;
    for var LWhere in LAt do
    begin
      LMid := Integer(LWhere shr 32);
      LNode := Integer(Cardinal(LWhere and $FFFFFFFF));
      LM := FProj.Model(LMid);
      var LSite := Default(TUnusedSite);
      UsersOf(LM, LMid, LNode, False, LSite.Users);
      if VisPos(LM, LM.Tree.NodeLeftmostVis(LNode), LFi, LLine, LCol) then
        LSite.At := Format('%s:%d', [ExtractFileName(
          LM.Tree.Source.FileNames[LFi]), LLine]);
      LSites.Add(LSite);
    end;
    FInherits.Remove(LKey);
  end;
end;

// A class or record helper applies without being named: a call to a member
// it adds is its use. One of its members used marks it used.
procedure TUnusedLint.MarkHelpers;
var
  LM: TPasSemaModel;
  LScope: Integer;
begin
  for var LC in FCands do
  begin
    if (LC.Kind <> skType) or FUsed.ContainsKey(K(LC.UnitId, LC.Sym)) then
      Continue;
    LM := FProj.Model(LC.UnitId);
    if not IsHelperType(LM, LC.Sym) then
      Continue;
    LScope := LM.Symbols[LC.Sym].MemberScope;
    if (LScope = NIL_SCOPE) or (LScope >= LM.Scopes.Count) then
      Continue;
    for var LIdx := 0 to LM.Scopes[LScope].Symbols.Count - 1 do
      if FUsed.ContainsKey(K(LC.UnitId, LM.Scopes[LScope].Symbols[LIdx])) then
      begin
        Hard(K(LC.UnitId, LC.Sym));
        Break;
      end;
  end;
end;

// Is another overload of routine (AMid, ASym) - in its scope, by name, and
// for a method in the ancestors' sets its own joins (6.3.3: `D.M(1)` over
// TB.M(string) overload and TA.M(Integer) chooses among both) - not a row
// itself: used, or reached another way (a virtual one)? Asked once the rows
// are known (FUnused).
function TUnusedLint.UsedOverload(AMid, ASym: Integer): Boolean;
var
  LM: TPasSemaModel;
  LS: Integer;
begin
  Result := False;
  LM := FProj.Model(AMid);
  LS := LM.FindLocal(LM.Symbols[ASym].Scope, LM.Symbols[ASym].NameLower);
  while LS <> NIL_SYM do
  begin
    if (LS <> ASym) and (LM.Symbols[LS].Kind = skRoutine) and
       not FUnused.ContainsKey(K(AMid, LS)) then
      Exit(True);
    LS := LM.Symbols[LS].NextOverload;
  end;
  for var LRef in FProj.AncestorOverloadsX(AMid, ASym) do
    if not FUnused.ContainsKey(K(LRef.UnitId, LRef.Sym)) then
      Exit(True);
end;

// The doubts of the rows left: the name written in a branch not compiled
// or in a string literal of the project's own files, a record's field.
// One file's words for AddDoubts: those of the branches it does not compile
// and those its string literals spell - each with where, in text order.
type
  TDoubtWord = record
    Word, At: string;
  end;

  TDoubtFile = record
    FileName: string;
    Inactive: TArray<TDoubtWord>;
    Strings: TArray<TDoubtWord>;
  end;

// Every word of 3 letters or more in AText (at AOffset of ATS), in order;
// a word written right after another and a dot also as the pair
// ('tfoo.create'), which a member named like a library one needs.
procedure DoubtWords(const ATS: TPasTokenStream; const AFile, AText: string;
  AOffset: Integer; AList: TList<TDoubtWord>);
var
  LJ, LK, LLine, LCol, LPrevEnd: Integer;
  LW: TDoubtWord;
  LPrev: string;
begin
  LJ := 1;
  LPrev := '';
  LPrevEnd := -1;
  while LJ <= Length(AText) do
  begin
    if (AText[LJ].IsLetter or (AText[LJ] = '_')) and ((LJ = 1) or
       not (AText[LJ - 1].IsLetterOrDigit or (AText[LJ - 1] = '_'))) then
    begin
      LK := LJ;
      while (LK <= Length(AText)) and (AText[LK].IsLetterOrDigit or
        (AText[LK] = '_')) do
        Inc(LK);
      LW.Word := LowerCase(Copy(AText, LJ, LK - LJ));
      if Length(LW.Word) >= 3 then
      begin
        ATS.OffsetToLineCol(AOffset + LJ - 1, LLine, LCol);
        LW.At := Format('%s:%d', [ExtractFileName(AFile), LLine]);
        AList.Add(LW);
        if (LPrev <> '') and (LJ = LPrevEnd + 1) and
           (AText[LPrevEnd] = '.') then
        begin
          LW.Word := LPrev + '.' + LW.Word;
          AList.Add(LW);
        end;
      end;
      LPrev := LowerCase(Copy(AText, LJ, LK - LJ));
      LPrevEnd := LK;
      LJ := LK;
    end
    else
      Inc(LJ);
  end;
end;

// The string literals of AText, outside comments: one scan. A lookup by
// name passes the name as the whole literal: FindClass('TFoo'),
// 'Unit.TFoo', 'TFoo.Bar' - a word inside a message or a query is not one
// (3,292 rows of 8,598 on a 4,000-unit group had such a doubt). Kept: the
// literal, and its last segment ('#' + it) for a type.
procedure DoubtStrings(const ATS: TPasTokenStream; const AFile: string;
  AList: TList<TDoubtWord>);
var
  LText, LWord: string;
  LI, LStart, LLine, LCol: Integer;
  LW: TDoubtWord;
begin
  LText := ATS.Source;
  LI := 1;
  while LI <= Length(LText) do
  begin
    case LText[LI] of
      '/':
        if (LI < Length(LText)) and (LText[LI + 1] = '/') then
          while (LI <= Length(LText)) and not CharInSet(LText[LI],
            [#10, #13]) do
            Inc(LI);
      '{':
        while (LI <= Length(LText)) and (LText[LI] <> '}') do
          Inc(LI);
      '''':
        begin
          LStart := LI + 1;
          Inc(LI);
          while (LI <= Length(LText)) and not CharInSet(LText[LI],
            ['''', #10, #13]) do
            Inc(LI);
          LWord := LowerCase(Trim(Copy(LText, LStart, LI - LStart)));
          if IsValidIdent(LWord, True) and (Length(LWord) >= 3) then
          begin
            ATS.OffsetToLineCol(LStart - 1, LLine, LCol);
            LW.At := Format('%s:%d', [ExtractFileName(AFile), LLine]);
            LW.Word := LWord;
            AList.Add(LW);
            if LWord.Contains('.') then
              LWord := Copy(LWord, LWord.LastIndexOf('.') + 2, MaxInt);
            LW.Word := '#' + LWord;
            AList.Add(LW);
          end;
        end;
    end;
    Inc(LI);
  end;
end;

// The doubts of the rows left: the name written in a branch not compiled
// or in a string literal of the project's own files, a record's field.
procedure TUnusedLint.AddDoubts;
var
  LOwnerName: string;
  LOwnerSym: Integer;
  LInactive, LStrings, LUnitNames: TDictionary<string, string>;
  LKind: TSemaScopeKind;
  LDone, LLibMembers: TDictionary<string, Boolean>;
  LM: TPasSemaModel;
  LFile, LWord, LAt: string;
  LCommon: Boolean;
  LC: TPasUnusedSymbol;
  LMids: TArray<Integer>;
  LFiles: TArray<TArray<Integer>>;
  LRead: TArray<TArray<TDoubtFile>>;
begin
  LInactive := TDictionary<string, string>.Create;
  LStrings := TDictionary<string, string>.Create;
  LUnitNames := TDictionary<string, string>.Create;
  LDone := TDictionary<string, Boolean>.Create;
  LLibMembers := TDictionary<string, Boolean>.Create;
  try
    // The project's own units and their own files, hydrated here; their
    // words read on the pool, each file's in order; then taken in the
    // units' and files' order as one loop took them (the first place of a
    // word wins, a file's literals once).
    LMids := nil;
    LFiles := nil;
    for var LMid := 0 to FProj.ModelCount - 1 do
      if not FProj.IsLight(LMid) and
         not FNav.IsUnderLibraryPath(FProj.ModelFile(LMid)) then
        LMids := LMids + [LMid];
    FProj.HydrateModels(LMids);
    SetLength(LFiles, Length(LMids));
    for var LIdx := 0 to High(LMids) do
      if not FProj.EnsureHydrated(LMids[LIdx]) then
        LMids[LIdx] := -1;
    FProj.ParallelRun(High(LMids),
      procedure(AIdx: Integer)
      var
        LTM: TPasSemaModel;
      begin
        if LMids[AIdx] < 0 then
          Exit;
        LTM := FProj.Model(LMids[AIdx]);
        for var LFi := 0 to High(LTM.Tree.Source.Files) do
          if not FNav.IsUnderLibraryPath(LTM.Tree.Source.FileNames[LFi]) then
            LFiles[AIdx] := LFiles[AIdx] + [LFi];
      end);
    SetLength(LRead, Length(LMids));
    FProj.ParallelRun(High(LMids),
      procedure(AIdx: Integer)
      var
        LTM: TPasSemaModel;
        LTS: TPasTokenStream;
        LList: TList<TDoubtWord>;
        LName: string;
      begin
        if LMids[AIdx] < 0 then
          Exit;
        LTM := FProj.Model(LMids[AIdx]);
        SetLength(LRead[AIdx], Length(LFiles[AIdx]));
        LList := TList<TDoubtWord>.Create;
        try
          for var LK := 0 to High(LFiles[AIdx]) do
          begin
            var LFi := LFiles[AIdx][LK];
            LName := LTM.Tree.Source.FileNames[LFi];
            LTS := LTM.Tree.Source.Files[LFi];
            LRead[AIdx][LK].FileName := LName;
            LList.Clear;
            if LFi <= High(LTM.Tree.Source.Skipped) then
              for var LR in LTM.Tree.Source.Skipped[LFi] do
                DoubtWords(LTS, LName, Copy(LTS.Source, LR.Start + 1,
                  LR.EndPos - LR.Start), LR.Start, LList);
            LRead[AIdx][LK].Inactive := LList.ToArray;
            LList.Clear;
            DoubtStrings(LTS, LName, LList);
            LRead[AIdx][LK].Strings := LList.ToArray;
          end;
        finally
          LList.Free;
        end;
      end);
    for var LIdx := 0 to High(LMids) do
      for var LK := 0 to High(LRead[LIdx]) do
      begin
        for var LW in LRead[LIdx][LK].Inactive do
          LInactive.TryAdd(LW.Word, LW.At);
        if not LDone.TryAdd(LowerCase(LRead[LIdx][LK].FileName), True) then
          Continue;
        for var LW in LRead[LIdx][LK].Strings do
          LStrings.TryAdd(LW.Word, LW.At);
      end;
    // The names every unit declares in its interface, with a unit declaring
    // each: a row's name declared by another unit is a doubt.
    // Each unit's names on the pool, taken in the units' order.
    var LLibMem: TArray<TArray<string>>;
    var LNames: TArray<TArray<string>>;
    SetLength(LNames, FProj.ModelCount);
    SetLength(LLibMem, FProj.ModelCount);
    FProj.ParallelRun(FProj.ModelCount - 1,
      procedure(AMid: Integer)
      var
        LTM: TPasSemaModel;
        LList: TList<string>;
      begin
        LTM := FProj.Model(AMid);
        LList := TList<string>.Create;
        try
          for var LSym := 0 to LTM.SymCount - 1 do
            if (LTM.Symbols[LSym].DeclNode <> NIL_NODE) and
               (LTM.Symbols[LSym].Scope >= 0) and
               (LTM.Symbols[LSym].Scope < LTM.Scopes.Count) and
               (LTM.Scopes[LTM.Symbols[LSym].Scope].Kind = sckUnit) and
               (LTM.Symbols[LSym].Kind in [skType, skVar, skConst,
               skRoutine]) then
              LList.Add(LTM.Symbols[LSym].NameLower);
          LNames[AMid] := LList.ToArray;
          // A library type's member names (TList.Count, TStrings.Add):
          // see LLibMembers below.
          if FProj.IsLight(AMid) or
             FNav.IsUnderLibraryPath(FProj.ModelFile(AMid)) then
          begin
            LList.Clear;
            for var LSym := 0 to LTM.SymCount - 1 do
              if (LTM.Symbols[LSym].DeclNode <> NIL_NODE) and
                 (LTM.Symbols[LSym].Scope >= 0) and
                 (LTM.Symbols[LSym].Scope < LTM.Scopes.Count) and
                 (LTM.Scopes[LTM.Symbols[LSym].Scope].Kind = sckStruct) and
                 (LTM.Symbols[LSym].Kind in [skField, skRoutine,
                 skProperty, skConst]) then
                LList.Add(LTM.Symbols[LSym].NameLower);
            LLibMem[AMid] := LList.ToArray;
          end;
        finally
          LList.Free;
        end;
      end);
    for var LMid := 0 to FProj.ModelCount - 1 do
      for LWord in LLibMem[LMid] do
        LLibMembers.AddOrSetValue(LWord, True);
    for var LMid := 0 to FProj.ModelCount - 1 do
    begin
      if LNames[LMid] = nil then
        Continue;
      var LUnit := TPath.GetFileNameWithoutExtension(FProj.ModelFile(LMid));
      for LWord in LNames[LMid] do
        if not LUnitNames.TryGetValue(LWord, LAt) then
          LUnitNames.Add(LWord, LUnit)
        else if (Length(LAt) < 200) and not ContainsText('|' + LAt + '|',
          '|' + LUnit + '|') then
          LUnitNames[LWord] := LAt + '|' + LUnit;
    end;
    for var LIdx := 0 to FCands.Count - 1 do
    begin
      LC := FCands[LIdx];
      LWord := LowerCase(FProj.Model(LC.UnitId).Symbols[LC.Sym].Name);
      LOwnerName := FProj.Model(LC.UnitId).UnitNameLower;
      LOwnerSym := FProj.Model(LC.UnitId).Symbols[LC.Sym].Scope;
      if (LOwnerSym >= 0) and (FProj.Model(LC.UnitId).Scopes[LOwnerSym].Kind =
         sckStruct) and (FProj.Model(LC.UnitId).Scopes[LOwnerSym].StructSym <>
         NIL_SYM) then
        LOwnerName := FProj.Model(LC.UnitId).Symbols[FProj.Model(LC.UnitId).
          Scopes[LOwnerSym].StructSym].NameLower;
      // A member named like a member of a library type (Count, Add, Items,
      // Name): its bare name written in a branch not compiled or as a whole
      // string literal is far likelier that member's, or a column's, than
      // this one's - on the client group such words gave thousands of rows
      // a doubt each, from text that names none of them. Its qualified name
      // ('TFoo.Count') still counts.
      LCommon := (LOwnerSym >= 0) and
        (FProj.Model(LC.UnitId).Scopes[LOwnerSym].Kind = sckStruct) and
        LLibMembers.ContainsKey(LWord);
      if (not LCommon and LInactive.TryGetValue(LWord, LAt)) or (LCommon and
         LInactive.TryGetValue(LOwnerName + '.' + LWord, LAt)) then
        LC.Doubts := LC.Doubts + [Format('the name is written in a branch '
          + 'this configuration does not compile (%s)', [LAt])];
      // Unbound bare, of a qualifier whose type is not known, or of one
      // named as the row's type (`TFoo.Create`) or unit (`UFoo.Proc`).
      if FUnbound.TryGetValue(LWord + '|', LAt) or
         FUnbound.TryGetValue(LWord + '|*', LAt) or
         FUnbound.TryGetValue(LWord + '|' + LOwnerName, LAt) then
        LC.Doubts := LC.Doubts + [Format('the name is written where the '
          + 'index bound nothing (%s) - it may be a use of this one', [LAt])];
      // A type looked up by its name (FindClass('TFoo'), 'Unit.TFoo'); a
      // member only by its qualified one ('TFoo.Bar'): a member found by name
      // through RTTI is published, and not weighed.
      // A method too by its bare name - extended RTTI's GetMethod('Run'),
      // which every public method answers (dcc32 37.0: deleting it compiles,
      // and the lookup returns nil); not a free routine, which no RTTI lists.
      LM := FProj.Model(LC.UnitId);
      if ((LC.Kind = skType) and LStrings.TryGetValue('#' + LWord, LAt)) or
         LStrings.TryGetValue(LOwnerName + '.' + LWord, LAt) or
         ((LC.Kind = skRoutine) and (LOwnerSym >= 0) and
         (LM.Scopes[LOwnerSym].Kind = sckStruct) and
         (LM.Symbols[LC.Sym].Visibility in [svDefault, svPublic]) and
         not LCommon and
         LStrings.TryGetValue('#' + LWord, LAt)) then
        LC.Doubts := LC.Doubts + [Format('a string literal spells it (%s) - '
          + 'a lookup by name?', [LAt])];
      // Not a managed record's (a string, an interface, a dynamic array in
      // it): such a record holds references, and is never written to a file
      // or a buffer whole.
      if LC.RecordField and not FProj.IsManagedTypeX(XPlain(LC.UnitId,
         FProj.Model(LC.UnitId).Scopes[LOwnerSym].StructSym)) then
        LC.Doubts := LC.Doubts + ['a record''s field: the record may be read '
          + 'or written whole (a file, a stream, a buffer)'];
      // An overload of a name in use: a call the index bound to a sibling
      // may run this one under dcc's rules (an AnsiString argument, a
      // nested overload - both seen on a 4,000-unit group).
      if (LC.Kind = skRoutine) and UsedOverload(LC.UnitId, LC.Sym) then
        LC.Doubts := LC.Doubts + [Format('another overload of %s is used - a '
          + 'call may run this one where the index chose that one',
          [FProj.Model(LC.UnitId).Symbols[LC.Sym].Name])];
      // Declared at unit level by another unit too: which of them a unit
      // naming it binds is the order of its `uses` (the last listed wins),
      // and a use bound to the other here may be this one's in dcc.
      LKind := FProj.Model(LC.UnitId).Scopes[FProj.Model(LC.UnitId).Symbols[
        LC.Sym].Scope].Kind;
      if (LKind in [sckUnit, sckImplementation]) and LUnitNames.TryGetValue(
         LWord, LAt) then
        for var LOther in LAt.Split(['|']) do
          if not SameText(LOther, TPath.GetFileNameWithoutExtension(
            FProj.ModelFile(LC.UnitId))) then
          begin
            LC.Doubts := LC.Doubts + [Format('%s declares %s too - which one '
              + 'a unit binds depends on the order of its `uses`', [LOther,
              FProj.Model(LC.UnitId).Symbols[LC.Sym].Name])];
            Break;
          end;
      // An interface's member late binding may reach (IfaceDoubt).
      if (LOwnerSym >= 0) and (LM.Scopes[LOwnerSym].Kind = sckStruct) and
         (LM.Scopes[LOwnerSym].StructSym <> NIL_SYM) and
         (LM.Symbols[LM.Scopes[LOwnerSym].StructSym].TypeCat = tcInterface) then
      begin
        LAt := IfaceDoubt(LC.UnitId, LM.Scopes[LOwnerSym].StructSym, LWord);
        if LAt <> '' then
          LC.Doubts := LC.Doubts + [LAt];
      end;
      // A helper no member of which is used, and such a member: a call
      // to a member it adds is its only use, and the index may have bound
      // one to the helped type's own member (overloads, an access the
      // helper widens) - 27 of 27 such helpers were in use on a 4,000-unit
      // group.
      LM := FProj.Model(LC.UnitId);
      if (LC.Kind = skType) and IsHelperType(LM, LC.Sym) then
        LC.Doubts := LC.Doubts + ['a helper applies without being named - '
          + 'no use of a member it adds was found, but a call the index bound '
          + 'to the helped type may run one']
      else if HelperOwner(LM, LC.Sym) <> NIL_SYM then
      begin
        if FUnused.ContainsKey(K(LC.UnitId, HelperOwner(LM, LC.Sym))) then
          LC.Doubts := LC.Doubts + [Format('a member of the helper %s, no '
            + 'member of which is used - a call the index bound to the helped '
            + 'type may run it', [LM.Symbols[HelperOwner(LM, LC.Sym)].Name])];
      end
      // The unnamed first section of a class not seen to stream, in a unit
      // with a form file: published if it streams after all (the ancestry
      // the index could not follow), and the form binds by name at run time.
      // Not when the ancestry was followed to TObject without meeting
      // TPersistent (`TFoo = class`): such a class never streams - the doubt
      // hid every plain class's fields in a form's unit, and with them what
      // only those fields use (a type held by an unused class's field).
      else if (LC.Kind in [skRoutine, skField, skProperty]) and
        (LM.Symbols[LC.Sym].Visibility = svDefault) and
        (LM.Scopes[LM.Symbols[LC.Sym].Scope].Kind = sckStruct) and
        (LM.Scopes[LM.Symbols[LC.Sym].Scope].StructSym <> NIL_SYM) and
        (LM.Symbols[LM.Scopes[LM.Symbols[LC.Sym].Scope].StructSym].TypeCat =
        tcClass) and not AncestryKnown(XPlain(LC.UnitId,
        LM.Scopes[LM.Symbols[LC.Sym].Scope].StructSym)) then
      begin
        LFile := FormFileOf(LC.UnitId);
        if LFile <> '' then
          LC.Doubts := LC.Doubts + [Format('in the unnamed first section of '
            + 'a class the index did not follow to TPersistent, in a unit with '
            + 'a form file (%s) - published if the class streams, and a form '
            + 'may bind it by name at run time', [ExtractFileName(LFile)])];
      end
      // Published in a class that is no TComponent (Collect weighs only
      // those; a streaming class's unnamed first section is published too):
      // RTTI may reach it by name, which no index sees.
      else if (LM.Symbols[LC.Sym].Visibility in [svPublished, svAutomated]) or
        ((LM.Symbols[LC.Sym].Visibility = svDefault) and
        (LM.Scopes[LM.Symbols[LC.Sym].Scope].Kind = sckStruct) and
        (LM.Scopes[LM.Symbols[LC.Sym].Scope].StructSym <> NIL_SYM) and
        (LM.Symbols[LM.Scopes[LM.Symbols[LC.Sym].Scope].StructSym].TypeCat =
        tcClass) and Streams(XPlain(LC.UnitId,
        LM.Scopes[LM.Symbols[LC.Sym].Scope].StructSym))) then
        LC.Doubts := LC.Doubts + ['published - RTTI (MethodAddress, '
          + 'GetPropInfo, TRttiType, a JSON or SOAP serializer, Assign) may '
          + 'reach it by name; the class is no TComponent, so no form binds '
          + 'it'];
      FCands[LIdx] := LC;
    end;
  finally
    LLibMembers.Free;
    LUnitNames.Free;
    LDone.Free;
    LStrings.Free;
    LInactive.Free;
  end;
end;

// The declarations the use ANode sits in: the innermost routine (a nested
// one, a method's implementation - its declared symbol), or the property,
// field, variable, constant or type whose declaration holds it (`read
// GetX`, a field's type; every name of `FA, FB: TX`). A routine's locals
// are passed through to the routine. nil: in none (a program's block,
// initialization, a routine not placed) - a live use.
function TUnusedLint.UsersOf(LM: TPasSemaModel; AMid, ANode: Integer;
  AReadOnly: Boolean; out AUsers: TArray<Int64>): Boolean;
var
  LN, LC, LName, LSym, LFi, LLine, LCol, LTMid, LTSym: Integer;
  LExt: TPasExtRef;
  LLocal: Boolean;
  LKey: Int64;
  LTName: string;
begin
  Result := True;
  AUsers := nil;
  LN := LM.Tree.Nodes[ANode].Parent;
  while LN <> NIL_NODE do
  begin
    case LM.Tree.Nodes[LN].Kind of
      // `procedure IFoo.Bar = DoBar;` (14.2.2): the clause goes with
      // IFoo.Bar - its own names are no use (the use sits in what it names),
      // and DoBar is used by IFoo.Bar, which it implements. Bound to nothing:
      // a live use.
      nkMethodResolution:
        begin
          LName := NIL_NODE;
          LC := LM.Tree.Nodes[LN].FirstChild;
          while LC <> NIL_NODE do
          begin
            if nfName in LM.Tree.Nodes[LC].Flags then
              LName := LC;
            LC := LM.Tree.Nodes[LC].NextSibling;
          end;
          var LBound: Int64 := -1;
          var LAt := ANode;
          if (LName <> NIL_NODE) and not (nfName in LM.Tree.Nodes[ANode].Flags)
          then
            LAt := LName;
          if (LAt < Length(LM.RefMap)) and (LM.RefMap[LAt] <> NIL_SYM) then
            LBound := K(AMid, LM.RefMap[LAt])
          else if LM.ExtRefMap.TryGetValue(LAt, LExt) then
            LBound := K(LExt.UnitId, LExt.Sym);
          if LBound <> -1 then
            AUsers := [LBound];
          Exit;
        end;
      nkRoutine:
        begin
          LName := NIL_NODE;
          LC := LM.Tree.Nodes[LN].FirstChild;
          while LC <> NIL_NODE do
          begin
            if (LM.Tree.Nodes[LC].Kind = nkIdent) and
               (nfName in LM.Tree.Nodes[LC].Flags) then
              LName := LC
            else if not (LM.Tree.Nodes[LC].Kind in [nkGenericParams,
              nkAttrGroup]) then
              Break;
            LC := LM.Tree.Nodes[LC].NextSibling;
          end;
          if LName = NIL_NODE then
            Exit;
          if DeclaredAt(AMid, LName, LSym) then
          begin
            AUsers := [K(AMid, LSym)];
            Exit;
          end;
          if (LName < Length(LM.RefMap)) and (LM.RefMap[LName] <> NIL_SYM) then
          begin
            AUsers := [K(AMid, LM.RefMap[LName])];
            Exit;
          end;
          if LM.ExtRefMap.TryGetValue(LName, LExt) then
          begin
            AUsers := [K(LExt.UnitId, LExt.Sym)];
            Exit;
          end;
          // A method's implementation header binds its name to nothing: the
          // navigator pairs it with the declaration (Find References from
          // the header). Once per routine.
          if not FImplSym.TryGetValue(K(AMid, LN), LKey) then
          begin
            if AReadOnly then
              Exit(False);   // SymbolAtFile and the memo: the caller's thread
            LKey := -1;
            if VisPos(LM, LM.Tree.NodeLeftmostVis(LName), LFi, LLine, LCol)
               and FNav.SymbolAtFile(AMid, LM.Tree.Source.FileNames[LFi],
               LLine, LCol, LTMid, LTSym, LTName) then
              LKey := K(LTMid, LTSym);
            FImplSym.Add(K(AMid, LN), LKey);
          end;
          if LKey <> -1 then
            AUsers := [LKey];
          Exit;
        end;
      nkPropertyDecl, nkVarDecl, nkConstDecl, nkTypeDecl:
        begin
          LLocal := False;
          LC := LM.Tree.Nodes[LN].FirstChild;
          while LC <> NIL_NODE do
          begin
            // An array, pointer or set type written in place has an unnamed
            // symbol of its own (the resolver's): no user - the names
            // declared beside it are.
            if DeclaredAt(AMid, LC, LSym) and (LM.Symbols[LSym].NameLower <> '')
            then
            begin
              var LScope := LM.Symbols[LSym].Scope;
              if (LScope >= 0) and (LScope < LM.Scopes.Count) and
                 (LM.Scopes[LScope].Kind = sckRoutine) then
                LLocal := True
              else
                AUsers := AUsers + [K(AMid, LSym)];
            end;
            LC := LM.Tree.Nodes[LC].NextSibling;
          end;
          if LLocal then
            AUsers := nil
          else if AUsers <> nil then
            Exit;
        end;
      nkInterfaceSec, nkImplementationSec, nkInitSec, nkFinalSec, nkUnit,
      nkProgram, nkLibrary, nkPackage:
        begin
          AUsers := nil;
          Exit;
        end;
    end;
    LN := LM.Tree.Nodes[LN].Parent;
  end;
end;

// Is the use ANode the target of a plain `:=` - `FX :=`, `Self.FX :=`,
// `Obj.FX :=`? ACall: the value assigned is not Plain - code runs to
// compute it (`TFoo.Create`, `GetX`, a property).
function TUnusedLint.PlainWrite(LM: TPasSemaModel; AMid, ANode: Integer;
  AReadOnly: Boolean; out AWrite, ACall: Boolean): Boolean;
var
  LCur, LP, LRhs: Integer;
  LExt: TPasExtRef;
  LBlocked: Boolean;   // AReadOnly: a model to hydrate first

  // A value no code runs to compute: a literal, nil, a variable, field,
  // constant, parameter or enum value, and operators over them. A call, a
  // property (its getter), a cast or a name bound to nothing is not.
  function Plain(ANo: Integer): Boolean;
  var
    LC, LBMid, LBSym: Integer;
  begin
    LBMid := -1;
    LBSym := NIL_SYM;
    if (ANo < Length(LM.RefMap)) and (LM.RefMap[ANo] <> NIL_SYM) then
    begin
      LBMid := AMid;
      LBSym := LM.RefMap[ANo];
    end
    else if LM.ExtRefMap.TryGetValue(ANo, LExt) then
    begin
      LBMid := LExt.UnitId;
      LBSym := LExt.Sym;
    end;
    case LM.Tree.Nodes[ANo].Kind of
      nkIntLit, nkRealLit, nkStrLit, nkNilLit, nkCaretChar:
        Exit(True);
      nkIdent:
        begin
          if (LBMid >= 0) and AReadOnly and FProj.Model(LBMid).Demoted then
          begin
            LBlocked := True;
            Exit(False);
          end;
          Exit((LBMid >= 0) and FProj.EnsureHydrated(LBMid) and
            (FProj.Model(LBMid).Symbols[LBSym].Kind in [skVar, skConst,
            skField, skParam, skEnumValue]));
        end;
      nkUnaryOp, nkBinaryOp, nkParen, nkSetCtor, nkRange, nkInlineIf,
      nkMember, nkIndex, nkDeref:
        begin
          if LBMid >= 0 then
            Exit(False);   // brackets bound: a default array property
          LC := LM.Tree.Nodes[ANo].FirstChild;
          while LC <> NIL_NODE do
          begin
            if not Plain(LC) then
              Exit(False);
            LC := LM.Tree.Nodes[LC].NextSibling;
          end;
          Exit(True);
        end;
    end;
    Result := False;
  end;

begin
  Result := True;
  AWrite := False;
  ACall := False;
  LBlocked := False;
  if LM.Tree.Nodes[ANode].Kind <> nkIdent then
    Exit;
  LCur := ANode;
  LP := LM.Tree.Nodes[LCur].Parent;
  // The member's name, its last child: `X.FX`.
  if (LP <> NIL_NODE) and (LM.Tree.Nodes[LP].Kind = nkMember) and
     (LM.Tree.Nodes[LP].FirstChild <> LCur) and
     (LM.Tree.Nodes[LCur].NextSibling = NIL_NODE) then
  begin
    LCur := LP;
    LP := LM.Tree.Nodes[LCur].Parent;
  end;
  if (LP = NIL_NODE) or (LM.Tree.Nodes[LP].Kind <> nkAssign) or
     (LM.Tree.Nodes[LP].FirstChild <> LCur) then
    Exit;
  AWrite := True;
  LRhs := LM.Tree.Nodes[LCur].NextSibling;
  ACall := (LRhs <> NIL_NODE) and not Plain(LRhs);
  Result := not LBlocked;
end;

// A field, or a unit or class variable, not `absolute` (its writes write
// another): what may be a row for being only written.
function TUnusedLint.MayBeOnlyWritten(AKey: Int64): Boolean;
var
  LM: TPasSemaModel;
  LSym, LDecl: Integer;
begin
  LM := FProj.Model(Integer(AKey shr 32));
  LSym := Integer(Cardinal(AKey and $FFFFFFFF));
  Result := LM.Symbols[LSym].Kind in [skField, skVar];
  if not Result then
    Exit;
  // A record's field: the record is read whole (passed, copied, written to
  // a stream), and what the field holds with it.
  var LScope := LM.Symbols[LSym].Scope;
  if (LScope >= 0) and (LScope < LM.Scopes.Count) and
     (LM.Scopes[LScope].Kind = sckStruct) and
     (LM.Scopes[LScope].StructSym <> NIL_SYM) and
     (LM.Symbols[LM.Scopes[LScope].StructSym].TypeCat = tcRecord) then
    Exit(False);
  LDecl := LM.Tree.Nodes[LM.Symbols[LSym].DeclNode].Parent;
  Result := (LDecl = NIL_NODE) or (LM.Tree.Nodes[LDecl].Kind <> nkVarDecl) or
    (LM.Tree.Nodes[LDecl].Aux <> 1);
end;

// The rows made by the rows (TPasUnusedHow): the candidates used only
// through placed hits, each kept while every use of it sits in rows, in
// itself or in the others kept, or - a field or variable - assigns it.
// A greatest fixed point: two routines calling only each other are two.
// FUnused is made afresh - the candidates nothing uses, then these; ARows:
// the rows' How, By, Writes and doubts set too (once, at the end).
procedure TUnusedLint.Derive(ARows: Boolean);
var
  LKept: TDictionary<Int64, Boolean>;
  LChanged, LOk, LDead: Boolean;
  LIdx: Integer;
  LC: TPasUnusedSymbol;
  LBy: TDictionary<Int64, Boolean>;
  LWrites: TArray<string>;

  function DeadUser(AUser, AOf: Int64): Boolean;
  begin
    Result := (AUser = AOf) or FUnused.ContainsKey(AUser) or
      LKept.ContainsKey(AUser);
  end;

begin
  FUnused.Clear;
  for var LR in FCands do
    if not FUsed.ContainsKey(K(LR.UnitId, LR.Sym)) then
      FUnused.AddOrSetValue(K(LR.UnitId, LR.Sym), True);
  LKept := TDictionary<Int64, Boolean>.Create;
  LBy := TDictionary<Int64, Boolean>.Create;
  try
    // A form file binding one keeps it, whatever uses it in code: asked of
    // the ones the fixed point keeps (few), and the point made again
    // without those a form binds.
    repeat
    LKept.Clear;
    for var LP in FUses do
      if FUsed.ContainsKey(LP.Key) and not FHard.ContainsKey(LP.Key) and
         not FUnused.ContainsKey(LP.Key) then
        LKept.Add(LP.Key, True);
    repeat
      LChanged := False;
      for var LKey in LKept.Keys.ToArray do
      begin
        LOk := True;
        for var LSite in FUses[LKey] do
        begin
          LDead := LSite.Users <> nil;
          for var LU in LSite.Users do
            if not DeadUser(LU, LKey) then
            begin
              LDead := False;
              Break;
            end;
          if not LDead and not (LSite.Write and MayBeOnlyWritten(LKey)) then
          begin
            LOk := False;
            Break;
          end;
        end;
        if not LOk then
        begin
          LKept.Remove(LKey);
          LChanged := True;
        end;
      end;
    until not LChanged;
    LChanged := False;
    for var LKey in LKept.Keys do
      if FormBinds(Integer(LKey shr 32), Integer(Cardinal(LKey and
         $FFFFFFFF))) then
      begin
        FHard.AddOrSetValue(LKey, True);
        LChanged := True;
      end;
    until not LChanged;
    for var LKey in LKept.Keys do
      FUnused.AddOrSetValue(LKey, True);
    if not ARows or (LKept.Count = 0) then
      Exit;
    for LIdx := 0 to FCands.Count - 1 do
    begin
      LC := FCands[LIdx];
      var LKey := K(LC.UnitId, LC.Sym);
      if not LKept.ContainsKey(LKey) then
        Continue;
      LBy.Clear;
      LWrites := nil;
      LC.WriteSites := nil;
      LC.How := uhOnlyByUnused;
      for var LSite in FUses[LKey] do
      begin
        LDead := LSite.Users <> nil;
        for var LU in LSite.Users do
          if not DeadUser(LU, LKey) then
            LDead := False;
        if LDead then
        begin
          for var LU in LSite.Users do
            if LBy.TryAdd(LU, True) then
              if LU = LKey then
                LC.By := LC.By + ['']
              else
                LC.By := LC.By + [QualifiedName(FProj.Model(Integer(LU shr 32)),
                  Integer(Cardinal(LU and $FFFFFFFF)))];
        end
        else
        begin
          LC.How := uhOnlyWritten;
          LWrites := LWrites + [LSite.At];
          LC.WriteSites := LC.WriteSites + [LSite.Place];
          if LSite.Call then
            LC.Doubts := LC.Doubts + [Format('the value assigned at %s is '
              + 'computed by code (a call, a property) - removing the '
              + 'assignment drops it', [LSite.At])];
        end;
      end;
      LC.Writes := LWrites;
      if LC.How = uhOnlyWritten then
      begin
        var LX := FProj.CanonTypeX(FProj.DeclTypeX(LC.UnitId, LC.Sym));
        if XValid(LX) and FProj.EnsureHydrated(LX.UnitId) and
           (FProj.Model(LX.UnitId).Symbols[LX.Sym].TypeCat = tcInterface) then
          LC.Doubts := LC.Doubts + ['it holds an interface reference - '
            + 'assigning it keeps the object alive until it is cleared'];
      end;
      FCands[LIdx] := LC;
    end;
  finally
    LBy.Free;
    LKept.Free;
  end;
end;

// A row made by rows is as sure as they are: a doubt of one using it is one
// of its own, and so down the whole chain - a row used only by a row used
// only by a doubted one is as unsure (on a package's units 600 rows hung
// two hops and more below one doubted constructor, and had no doubt). The
// doubted row each one goes back to is named; a cycle of rows none of which
// is doubted stays sure.
procedure TUnusedLint.InheritDoubts;
var
  LOwn: TDictionary<string, Boolean>;   // the rows with a doubt of their own
  LRoot: TDictionary<string, string>;   // a row -> the doubted row it goes to
  LC: TPasUnusedSymbol;
  LChanged: Boolean;
  LTo: string;
begin
  LOwn := TDictionary<string, Boolean>.Create;
  LRoot := TDictionary<string, string>.Create;
  try
    for var LR in FCands do
      if LR.Doubts <> nil then
      begin
        LOwn.AddOrSetValue(LR.Name, True);
        LRoot.AddOrSetValue(LR.Name, LR.Name);
      end;
    // To a fixed point: each pass reaches one hop further down.
    repeat
      LChanged := False;
      for LC in FCands do
        if not LRoot.ContainsKey(LC.Name) then
          for var LB in LC.By do
            if (LB <> '') and LRoot.TryGetValue(LB, LTo) then
            begin
              LRoot.Add(LC.Name, LTo);
              LChanged := True;
              Break;
            end;
    until not LChanged;
    // A row with a doubt of its own gets its users' too, as before.
    for var LIdx := 0 to FCands.Count - 1 do
    begin
      LC := FCands[LIdx];
      for var LB in LC.By do
        if (LB <> '') and LRoot.TryGetValue(LB, LTo) then
        begin
          if LOwn.ContainsKey(LB) then
            LC.Doubts := LC.Doubts + [Format('%s, which uses it, has a doubt '
              + 'of its own', [LB])]
          else
            LC.Doubts := LC.Doubts + [Format('%s, which uses it, is used only '
              + 'by rows going back to %s, which has a doubt of its own',
              [LB, LTo])];
          Break;
        end;
      FCands[LIdx] := LC;
    end;
  finally
    LRoot.Free;
    LOwn.Free;
  end;
end;

// The declarations the uses of a used candidate sit in that were not
// weighed (not in FOnly): what CheckUnusedSymbols adds for the next round.
function TUnusedLint.UnknownUsers: TArray<TPasExtRef>;
var
  LSeen: TDictionary<Int64, Boolean>;
  LExt: TPasExtRef;

  // Live whatever the declarations not weighed yet turn out to be: a use
  // in no declaration, or in one weighed and settled live - used another
  // way than by placed hits, not weighed (virtual, published), or not a
  // candidate - that is no assignment it may be only written by. Its users
  // need no next round (a call chain up to a live handler stops there).
  function LiveNow(AKey: Int64; ASites: TList<TUnusedSite>): Boolean;
  begin
    for var LSite in ASites do
    begin
      if LSite.Write and MayBeOnlyWritten(AKey) then
        Continue;
      if LSite.Users = nil then
        Exit(True);
      for var LU in LSite.Users do
        if (LU <> AKey) and FOnly.ContainsKey(LU) and
           (FHard.ContainsKey(LU) or FSkipOf.ContainsKey(LU) or
           not FCount.ContainsKey(LU)) then
          Exit(True);
    end;
    Result := False;
  end;

begin
  Result := nil;
  if FOnly = nil then
    Exit;
  LSeen := TDictionary<Int64, Boolean>.Create;
  try
    for var LP in FUses do
    begin
      if FHard.ContainsKey(LP.Key) or FUnused.ContainsKey(LP.Key) or
         LiveNow(LP.Key, LP.Value) then
        Continue;
      for var LSite in LP.Value do
        for var LU in LSite.Users do
          if not FOnly.ContainsKey(LU) and LSeen.TryAdd(LU, True) then
          begin
            LExt.UnitId := Integer(LU shr 32);
            LExt.Sym := Integer(Cardinal(LU and $FFFFFFFF));
            Result := Result + [LExt];
          end;
    end;
  finally
    LSeen.Free;
  end;
end;

// Restricted to ATargets and the overloads beside each: the doubt "another
// overload of it is used" asks whether a sibling is a row, so the siblings
// are weighed too.
procedure TUnusedLint.Restrict(const ATargets: TArray<TPasExtRef>);
var
  LM: TPasSemaModel;
  LS: Integer;
begin
  FOnly := TDictionary<Int64, Boolean>.Create;
  FSkipOf := TDictionary<Int64, TPasUnusedSkip>.Create;
  for var LT in ATargets do
  begin
    if (LT.UnitId < 0) or (LT.UnitId >= FProj.ModelCount) or
       not FProj.EnsureHydrated(LT.UnitId) then
      Continue;
    LM := FProj.Model(LT.UnitId);
    if (LT.Sym < 0) or (LT.Sym >= LM.SymCount) then
      Continue;
    FOnly.AddOrSetValue(K(LT.UnitId, LT.Sym), True);
    if (LM.Symbols[LT.Sym].Kind <> skRoutine) or
       (LM.Symbols[LT.Sym].Scope < 0) then
      Continue;
    LS := LM.FindLocal(LM.Symbols[LT.Sym].Scope, LM.Symbols[LT.Sym].NameLower);
    while LS <> NIL_SYM do
    begin
      if LM.Symbols[LS].Kind = skRoutine then
        FOnly.AddOrSetValue(K(LT.UnitId, LS), True);
      LS := LM.Symbols[LS].NextOverload;
    end;
    // And the ancestors' its set joins (6.3.3).
    for var LRef in FProj.AncestorOverloadsX(LT.UnitId, LT.Sym) do
      FOnly.AddOrSetValue(K(LRef.UnitId, LRef.Sym), True);
  end;
end;

// The declarations AMore weighed too, in a later round of
// CheckUnusedSymbols: collected (once each), the new names' unbound places
// scanned for their doubts, their references searched (only theirs - the
// group-wide marks are a whole run's already), and FUnused made afresh. Not
// counted: each is searched.
procedure TUnusedLint.Extend(const AMore: TArray<TPasExtRef>);
var
  LOldNames, LNames: TDictionary<string, Boolean>;
  LMids: TArray<Integer>;
begin
  LOldNames := TDictionary<string, Boolean>.Create;
  LNames := TDictionary<string, Boolean>.Create;
  try
    for var LName in FCandNames.Keys do
      LOldNames.Add(LName, True);
    LMids := nil;
    for var LT in AMore do
    begin
      if (LT.UnitId < 0) or (LT.UnitId >= FProj.ModelCount) or
         not FProj.EnsureHydrated(LT.UnitId) or (LT.Sym < 0) or
         (LT.Sym >= FProj.Model(LT.UnitId).SymCount) then
        Continue;
      FOnly.AddOrSetValue(K(LT.UnitId, LT.Sym), True);
      var LNew := True;
      for var LMid in LMids do
        if LMid = LT.UnitId then
          LNew := False;
      if LNew then
        LMids := LMids + [LT.UnitId];
    end;
    for var LMid in LMids do
      Collect(LMid);
    MarkIfNamed;
    // Their uses as the index binds them, as MarkBound counts the first
    // round's: what Search compares its placed hits with.
    var LFresh := TDictionary<Int64, Boolean>.Create;
    try
      for var LC in FCands do
        if not FSearched.ContainsKey(K(LC.UnitId, LC.Sym)) then
          LFresh.AddOrSetValue(K(LC.UnitId, LC.Sym), True);
      if LFresh.Count > 0 then
        for var LMid := 0 to FProj.ModelCount - 1 do
        begin
          if FProj.IsLight(LMid) or
             FNav.IsUnderLibraryPath(FProj.ModelFile(LMid)) or
             not FProj.EnsureHydrated(LMid) then
            Continue;
          var LM := FProj.Model(LMid);
          for var LI := 0 to High(LM.RefMap) do
            if (LM.RefMap[LI] <> NIL_SYM) and
               LFresh.ContainsKey(K(LMid, LM.RefMap[LI])) and
               not (nfName in LM.Tree.Nodes[LI].Flags) and
               (LM.Symbols[LM.RefMap[LI]].DeclNode <> LI) then
              FCount[K(LMid, LM.RefMap[LI])] :=
                FCount[K(LMid, LM.RefMap[LI])] + 1;
          for var LP in LM.ExtRefMap do
            if LFresh.ContainsKey(K(LP.Value.UnitId, LP.Value.Sym)) and
               not (nfName in LM.Tree.Nodes[LP.Key].Flags) then
              FCount[K(LP.Value.UnitId, LP.Value.Sym)] :=
                FCount[K(LP.Value.UnitId, LP.Value.Sym)] + 1;
        end;
    finally
      LFresh.Free;
    end;
    PlaceInherited;
    for var LName in FCandNames.Keys do
      if not LOldNames.ContainsKey(LName) then
        LNames.Add(LName, True);
    if LNames.Count > 0 then
      for var LMid := 0 to FProj.ModelCount - 1 do
        if not FProj.IsLight(LMid) and
           not FNav.IsUnderLibraryPath(FProj.ModelFile(LMid)) then
          MarkUnbound(LMid, LNames);
  finally
    LNames.Free;
    LOldNames.Free;
  end;
  Search;
  MarkHelpers;
  Derive(False);
end;

{ Parameters and locals. A parameter is weighed when its routine's signature
  is the routine's own to change: not a virtual, dynamic, override, abstract
  or message method (a descendant's or the dispatcher's signature), not an
  interface's method or a class's method an interface names (the interface
  fixes it), not an operator, not a published method or one a form binds
  (an event handler: the event type fixes it), not an external, exported or
  assembler routine or one with an asm block (it reads its parameters by
  register), not an anonymous method's, not one whose address code takes
  (`@Foo`, `Handler := Foo`, passed as a procedural value, a property's
  accessor - a procedural type fixes the signature): a reference to the
  routine that is no call; not a library's exported routine
  (TPasUnusedLibrary: its callers may be outside the analysis). Its uses are the references in the routine's
  body - its implementation's, nested routines included - bound to it
  through either header (`procedure TFoo.Bar;` may leave the list out).
  A read is a use. A plain assignment `P := X` of a value parameter is not
  (the caller never sees it); of a var or out one it is. A parameter passed
  whole, as a call's argument, into a value or const parameter of a routine
  weighed the same way is used only by that one: dead with it (a chain -
  SnippetRowFor.ACommand passed only into RowTag.ACommand, read nowhere).
  A local (a `var` or `const` of a routine body, an inline one) the same,
  but an `absolute` one, or one another aliases, whose every write is a read.
  Doubts: the name in a branch this configuration does not compile, or
  written where the index bound nothing, in the routine; another overload of
  the routine (removing the parameter may make the two clash); a value
  assigned that code computes; an interface held. }

// A parameter's mode (6.2): 0 value, 1 const, 2 var, 3 out.
function ValueParamMode(LM: TPasSemaModel; ASym: Integer): Integer;
var
  LP: Integer;
begin
  Result := 0;
  LP := LM.Tree.Nodes[LM.Symbols[ASym].DeclNode].Parent;
  if (LP = NIL_NODE) or (LM.Tree.Nodes[LP].Kind <> nkParam) then
    Exit;
  if nfVar in LM.Tree.Nodes[LP].Flags then
    Result := 2
  else if nfOut in LM.Tree.Nodes[LP].Flags then
    Result := 3
  else if nfConst in LM.Tree.Nodes[LP].Flags then
    Result := 1;
end;

// Is reference ANode to a routine a call of it: the callee of a call
// (`Foo(1)`, `X.Foo(1)`), an `inherited` one, a statement of its own
// (`Foo;`)? Anything else - `@Foo`, `H := Foo`, an argument, a property's
// accessor, `exports Foo` - may take its address.
function IsCallSite(LM: TPasSemaModel; ANode: Integer): Boolean;
var
  LCur, LP: Integer;
begin
  LCur := ANode;
  LP := LM.Tree.Nodes[LCur].Parent;
  if (LP <> NIL_NODE) and (LM.Tree.Nodes[LP].Kind = nkMember) and
     (LM.Tree.Nodes[LP].FirstChild <> LCur) then
  begin
    LCur := LP;
    LP := LM.Tree.Nodes[LCur].Parent;
  end;
  Result := (LP <> NIL_NODE) and ((LM.Tree.Nodes[LP].Kind in [nkInherited,
    nkExprStmt]) or ((LM.Tree.Nodes[LP].Kind = nkCall) and
    (LM.Tree.Nodes[LP].FirstChild = LCur)));
end;

// Does the subtree of ANode hold an asm block?
function HasAsm(LM: TPasSemaModel; ANode: Integer): Boolean;
var
  LStack: TStack<Integer>;
  LN, LC: Integer;
begin
  Result := False;
  if ANode = NIL_NODE then
    Exit;
  LStack := TStack<Integer>.Create;
  try
    LStack.Push(ANode);
    while LStack.Count > 0 do
    begin
      LN := LStack.Pop;
      if LM.Tree.Nodes[LN].Kind = nkAsmStmt then
        Exit(True);
      LC := LM.Tree.Nodes[LN].FirstChild;
      while LC <> NIL_NODE do
      begin
        LStack.Push(LC);
        LC := LM.Tree.Nodes[LC].NextSibling;
      end;
    end;
  finally
    LStack.Free;
  end;
end;

// The routine routine node ARoutine of model AMid declares or implements,
// keyed - an implementation header paired with its declaration (UsersOf's
// pairing); -1 when there is none.
function TUnusedLint.RoutineKeyOf(AMid, ARoutine: Integer): Int64;
begin
  // Asked for every local of a body and every use inside a nested routine:
  // kept.
  if FRoutineKeys.TryGetValue(K(AMid, ARoutine), Result) then
    Exit;
  Result := RoutineKeyFind(AMid, ARoutine);
  FRoutineKeys.Add(K(AMid, ARoutine), Result);
end;

function TUnusedLint.RoutineKeyFind(AMid, ARoutine: Integer): Int64;
var
  LM: TPasSemaModel;
  LName, LC: Integer;
  LUsers: TArray<Int64>;
begin
  Result := -1;
  LM := FProj.Model(AMid);
  LName := NIL_NODE;
  LC := LM.Tree.Nodes[ARoutine].FirstChild;
  while LC <> NIL_NODE do
  begin
    if (LM.Tree.Nodes[LC].Kind = nkIdent) and
       (nfName in LM.Tree.Nodes[LC].Flags) then
      LName := LC
    else if not (LM.Tree.Nodes[LC].Kind in [nkGenericParams, nkAttrGroup]) then
      Break;
    LC := LM.Tree.Nodes[LC].NextSibling;
  end;
  if (LName <> NIL_NODE) and UsersOf(LM, AMid, LName, False, LUsers) and
     (Length(LUsers) = 1) then
    Result := LUsers[0];
end;

// The parameter names routine node ARoutine's header declares, in order.
function TUnusedLint.ParamNames(LM: TPasSemaModel;
  ARoutine: Integer): TArray<Integer>;
var
  LC, LP, LN: Integer;
begin
  Result := nil;
  if ARoutine = NIL_NODE then
    Exit;
  LC := LM.Tree.Nodes[ARoutine].FirstChild;
  while (LC <> NIL_NODE) and (LM.Tree.Nodes[LC].Kind <> nkParams) do
  begin
    if LM.Tree.Nodes[LC].Kind = nkRoutineBody then
      Exit;
    LC := LM.Tree.Nodes[LC].NextSibling;
  end;
  if LC = NIL_NODE then
    Exit;
  LP := LM.Tree.Nodes[LC].FirstChild;
  while LP <> NIL_NODE do
  begin
    if LM.Tree.Nodes[LP].Kind = nkParam then
    begin
      LN := LM.Tree.Nodes[LP].FirstChild;
      while LN <> NIL_NODE do
      begin
        if (LM.Tree.Nodes[LN].Kind = nkIdent) and
           (nfName in LM.Tree.Nodes[LN].Flags) then
          Result := Result + [LN];
        LN := LM.Tree.Nodes[LN].NextSibling;
      end;
    end;
    LP := LM.Tree.Nodes[LP].NextSibling;
  end;
end;

// Does code take routine (AMid, ASym)'s address: a reference to it that is
// no call (IsCallSite)? One the index cannot place counts. Per routine.
function TUnusedLint.AddressTaken(AMid, ASym: Integer): Boolean;
var
  LHits: TList<TPasRefHit>;
  LRef: TPasExtRef;
  LP: TUnusedHit;
  LM: TPasSemaModel;
begin
  Result := False;
  LRef.UnitId := AMid;
  LRef.Sym := ASym;
  LHits := TList<TPasRefHit>.Create;
  try
    FNav.CollectReferencesOfAll([LRef], LHits);
    for var LH in LHits do
    begin
      LP := PlaceHit(LH, False);
      if LP.ByName then
        Exit(True);
      if LP.Declared or (LP.BMid <> AMid) or (LP.BSym <> ASym) then
        Continue;
      LM := FProj.Model(LP.Mid);
      if nfName in LM.Tree.Nodes[LP.Node].Flags then
        Continue;
      if not IsCallSite(LM, LP.Node) then
        Exit(True);
    end;
  finally
    LHits.Free;
  end;
end;

// Why routine (AMid, ASym)'s parameters are not weighed (Ord of a
// TPasUnusedSkip), or -1. Per routine.
function TUnusedLint.RoutineSkip(AMid, ASym: Integer): Integer;
var
  LM: TPasSemaModel;
  LS: TSemaSymbol;
  LND, LNI, LOwner: Integer;

  function Has(ANode: Integer; const AWords: array of string): Boolean;
  begin
    Result := False;
    if ANode <> NIL_NODE then
      for var LW in AWords do
        if HasDirective(LM, ANode, LW) then
          Exit(True);
  end;

begin
  if FRoutineSkip.TryGetValue(K(AMid, ASym), Result) then
    Exit;
  Result := -1;
  LM := FProj.Model(AMid);
  LS := LM.Symbols[ASym];
  LND := RoutineNodeOf(LM, ASym);
  LNI := FNav.RoutineImplNode(AMid, ASym);
  LOwner := NIL_SYM;
  if (LS.Scope >= 0) and (LS.Scope < LM.Scopes.Count) and
     (LM.Scopes[LS.Scope].Kind = sckStruct) then
    LOwner := LM.Scopes[LS.Scope].StructSym;
  if not OwnUnit(AMid) then
    Result := Ord(usGenerated)
  else if LM.RoutineHead(ASym) = rhOperator then
    Result := Ord(usOperator)
  else if (LOwner <> NIL_SYM) and (LM.Symbols[LOwner].TypeCat = tcInterface)
  then
    Result := Ord(usInterface)
  else if (sfOverrideDirective in LS.Flags) or Has(LND, ['virtual', 'dynamic',
    'override', 'abstract', 'message']) then
    Result := Ord(usDispatch)
  else if (LOwner <> NIL_SYM) and ((LS.Visibility in [svPublished,
    svAutomated]) or ((LS.Visibility = svDefault) and
    (LM.Symbols[LOwner].TypeCat = tcClass) and Streams(XPlain(AMid, LOwner)))
    or FormBinds(AMid, ASym)) then
    Result := Ord(usPublished)
  else if FDelegated.ContainsKey(K(AMid, ASym)) or ((LOwner <> NIL_SYM) and
    (LM.Symbols[LOwner].TypeCat = tcClass) and
    FIfaceNames.ContainsKey(LS.NameLower) and
    InterfaceMembersOf(XPlain(AMid, LOwner)).ContainsKey(LS.NameLower)) then
    Result := Ord(usImplements)
  else if (LNI = NIL_NODE) or Has(LND, ['external', 'export', 'assembler']) or
    Has(LNI, ['export', 'assembler']) or HasAsm(LM, LNI) or
    AddressTaken(AMid, ASym) then
    Result := Ord(usSignature)
  // A library's exported routine: its signature is its callers', and they
  // may be programs the analysis does not see.
  else if Exported(AMid, ASym) then
    Result := Ord(usExported);
  FRoutineSkip.AddOrSetValue(K(AMid, ASym), Result);
end;

// The parameter at position AIdx of routine (AMid, ASym) - its declaration's
// - keyed, when it is a value or const one; -1 else.
function TUnusedLint.ParamAt(AMid, ASym, AIdx: Integer): Int64;
var
  LM: TPasSemaModel;
  LNames: TArray<Integer>;
  LP: Integer;
begin
  Result := -1;
  if (AMid < 0) or (AMid >= FProj.ModelCount) or
     not FProj.EnsureHydrated(AMid) then
    Exit;
  LM := FProj.Model(AMid);
  if (ASym < 0) or (ASym >= LM.SymCount) or
     (LM.Symbols[ASym].Kind <> skRoutine) then
    Exit;
  LNames := ParamNames(LM, RoutineNodeOf(LM, ASym));
  if LNames = nil then
    LNames := ParamNames(LM, FNav.RoutineImplNode(AMid, ASym));
  if (AIdx < 0) or (AIdx > High(LNames)) or
     not DeclaredAt(AMid, LNames[AIdx], LP) then
    Exit;
  if ValueParamMode(LM, LP) in [0, 1] then
    Result := K(AMid, LP);
end;

// Parameter or local (AMid, ASym) weighed - its reads, assignments and the
// parameters it is passed into; once each.
function TUnusedLint.WeighValue(AMid, ASym: Integer): TUnusedValue;
var
  LM: TPasSemaModel;
  LS: TSemaSymbol;
  LRoutine, LND, LNI, LSkip, LCanon, LP, LFi, LLine, LCol: Integer;
  LKey, LRKey: Int64;
  LSyms: TDictionary<Integer, Boolean>;
  LWritable, LLive, LDeferred: Boolean;
  LLazySkip: Integer;
  LName, LOwnerName: string;
  LRes: TUnusedValue;

  procedure Finish;
  begin
    if VisPos(LM, LM.Tree.NodeLeftmostVis(LM.Symbols[LRes.Sym].DeclNode), LFi,
       LLine, LCol) then
    begin
      LRes.FileName := LM.Tree.Source.FileNames[LFi];
      LRes.Line := LLine;
      LRes.Col := LCol;
    end;
    FValues.AddOrSetValue(LKey, LRes);
    FValues.AddOrSetValue(K(LRes.Mid, LRes.Sym), LRes);
  end;

  // A reference to it: a read, a plain assignment, or an argument passed
  // whole into a value or const parameter (an edge).
  procedure Place(ANode: Integer);
  var
    LW, LCall: Boolean;
    LPar, LCallee, LIdx, LC: Integer;
    LExt: TPasExtRef;
    LEdge: Int64;
  begin
    // In a nested routine that is a row (FUnused, final when this runs): a
    // use by it - the local goes with it (a constant only dead helpers
    // read). Any routine between the use and the owner's body counts.
    LPar := LM.Tree.Nodes[ANode].Parent;
    while (LPar <> NIL_NODE) and (LPar <> LNI) do
    begin
      if LM.Tree.Nodes[LPar].Kind = nkRoutine then
      begin
        LEdge := RoutineKeyOf(AMid, LPar);
        if (LEdge <> -1) and FUnused.ContainsKey(LEdge) then
        begin
          for var LD in LRes.DeadBy do
            if LD = LEdge then
              Exit;
          LRes.DeadBy := LRes.DeadBy + [LEdge];
          Exit;
        end;
      end;
      LPar := LM.Tree.Nodes[LPar].Parent;
    end;
    // In the declaration of another local - a constant's value, a variable's
    // or a type's type (`CMaxStay = 60 * CPerDay`, `L: TLocalRec`): used by
    // it, and dead when every one declared there is (an edge, as a parameter
    // passed on).
    LPar := LM.Tree.Nodes[ANode].Parent;
    while (LPar <> NIL_NODE) and (LPar <> LNI) and
          not (LM.Tree.Nodes[LPar].Kind in [nkConstDecl, nkTypeDecl,
          nkVarDecl, nkRoutine, nkAnonMethod]) do
      LPar := LM.Tree.Nodes[LPar].Parent;
    if (LPar <> NIL_NODE) and (LPar <> LNI) and
       (LM.Tree.Nodes[LPar].Kind in [nkConstDecl, nkTypeDecl, nkVarDecl]) then
    begin
      var LDeclared: TArray<Int64> := nil;
      LC := LM.Tree.Nodes[LPar].FirstChild;
      while LC <> NIL_NODE do
      begin
        var LDS: Integer;
        if (LM.Tree.Nodes[LC].Kind = nkIdent) and
           (LC <> ANode) and DeclaredAt(AMid, LC, LDS) and (LDS <> ASym) and
           (LM.Symbols[LDS].Kind in [skVar, skConst, skType]) and
           (LM.Symbols[LDS].Scope >= 0) and
           (LM.Symbols[LDS].Scope < LM.Scopes.Count) and
           (LM.Scopes[LM.Symbols[LDS].Scope].Kind in [sckRoutine, sckBlock])
        then
          LDeclared := LDeclared + [K(AMid, LDS)];
        LC := LM.Tree.Nodes[LC].NextSibling;
      end;
      if LDeclared <> nil then
      begin
        for var LD in LDeclared do
        begin
          var LHas := False;
          for var LE in LRes.Edges do
            if LE = LD then
              LHas := True;
          if not LHas then
            LRes.Edges := LRes.Edges + [LD];
        end;
        Exit;
      end;
    end;
    if PlainWrite(LM, AMid, ANode, False, LW, LCall) and LW and LWritable then
    begin
      if VisPos(LM, LM.Tree.NodeLeftmostVis(ANode), LFi, LLine, LCol) then
      begin
        var LAt := Format('%s:%d', [ExtractFileName(
          LM.Tree.Source.FileNames[LFi]), LLine]);
        LRes.Writes := LRes.Writes + [LAt];
        if LCall then
          LRes.Doubts := LRes.Doubts + [Format('the value assigned at %s is '
            + 'computed by code (a call, a property) - removing the '
            + 'assignment drops it', [LAt])];
      end;
      Exit;
    end;
    LPar := LM.Tree.Nodes[ANode].Parent;
    if (LPar <> NIL_NODE) and (LM.Tree.Nodes[LPar].Kind = nkCall) and
       (LM.Tree.Nodes[LPar].FirstChild <> ANode) then
    begin
      LIdx := -1;
      LC := LM.Tree.Nodes[LPar].FirstChild;
      while (LC <> NIL_NODE) and (LC <> ANode) do
      begin
        Inc(LIdx);
        LC := LM.Tree.Nodes[LC].NextSibling;
      end;
      LCallee := LM.Tree.Nodes[LPar].FirstChild;
      if LM.Tree.Nodes[LCallee].Kind = nkMember then
        LCallee := LM.Tree.LastChild(LCallee);
      LEdge := -1;
      if (LCallee <> NIL_NODE) and (LCallee < Length(LM.RefMap)) and
         (LM.RefMap[LCallee] <> NIL_SYM) then
        LEdge := ParamAt(AMid, LM.RefMap[LCallee], LIdx)
      else if (LCallee <> NIL_NODE) and
        LM.ExtRefMap.TryGetValue(LCallee, LExt) then
        LEdge := ParamAt(LExt.UnitId, LExt.Sym, LIdx);
      // A library routine's parameter is never weighed (not an own unit):
      // passed into one, the value is read - said here, before weighing that
      // parameter hydrates its unit.
      if (LEdge <> -1) and not OwnUnit(Integer(LEdge shr 32)) then
        LEdge := -1;
      if LEdge <> -1 then
      begin
        for var LE in LRes.Edges do
          if LE = LEdge then
            Exit;
        LRes.Edges := LRes.Edges + [LEdge];
        Exit;
      end;
    end;
    LLive := True;
  end;

begin
  LKey := K(AMid, ASym);
  if FValues.TryGetValue(LKey, Result) then
    Exit;
  LRes := Default(TUnusedValue);
  LRes.Kind := uvkNone;
  LRes.Mid := AMid;
  LRes.Sym := ASym;
  LRes.Routine := -1;
  Result := LRes;
  if (AMid < 0) or (AMid >= FProj.ModelCount) or
     not FProj.EnsureHydrated(AMid) then
    Exit;
  LM := FProj.Model(AMid);
  if (ASym < 0) or (ASym >= LM.SymCount) then
    Exit;
  LS := LM.Symbols[ASym];
  LRes.SymKind := LS.Kind;
  // A local type (0.213.0) as a local constant: any reference reads it.
  if (LS.DeclNode = NIL_NODE) or (LS.NameLower = '') or
     not (LS.Kind in [skParam, skVar, skConst, skType]) or (LS.Scope < 0) or
     (LS.Scope >= LM.Scopes.Count) or
     not (LM.Scopes[LS.Scope].Kind in [sckRoutine, sckBlock]) then
  begin
    FValues.AddOrSetValue(LKey, LRes);
    Exit;
  end;
  // The routine - or anonymous method - it belongs to; a procedural type's
  // or an array property's parameter is no value.
  LRoutine := LM.Tree.Nodes[LS.DeclNode].Parent;
  while (LRoutine <> NIL_NODE) and not (LM.Tree.Nodes[LRoutine].Kind in
    [nkRoutine, nkAnonMethod, nkProcType, nkPropertyDecl]) do
    LRoutine := LM.Tree.Nodes[LRoutine].Parent;
  if (LRoutine = NIL_NODE) or
     (LM.Tree.Nodes[LRoutine].Kind in [nkProcType, nkPropertyDecl]) then
  begin
    FValues.AddOrSetValue(LKey, LRes);
    Exit;
  end;
  LSyms := TDictionary<Integer, Boolean>.Create;
  try
    LSyms.Add(ASym, True);
    LWritable := True;
    LNI := LRoutine;
    LOwnerName := '';
    LSkip := -1;
    LLazySkip := NIL_SYM;
    // A local's routine - its key and name - is wanted only once it is read
    // nowhere, and finding a method's from its implementation header costs:
    // asked first for every local, 3 of the 3.4 s the client group's main
    // analysis spent on locals. A parameter's decides whether it is weighed.
    LDeferred := (LS.Kind <> skParam) and
      (LM.Tree.Nodes[LRoutine].Kind = nkRoutine);
    if (LM.Tree.Nodes[LRoutine].Kind = nkRoutine) and not LDeferred then
    begin
      LRKey := RoutineKeyOf(AMid, LRoutine);
      if (LRKey <> -1) and (Integer(LRKey shr 32) = AMid) then
      begin
        var LRSym := Integer(Cardinal(LRKey and $FFFFFFFF));
        LRes.Routine := LRKey;
        LOwnerName := QualifiedName(LM, LRSym);
        if LS.Kind = skParam then
        begin
          // A whole run asks it only of a parameter read nowhere (below):
          // AddressTaken searches the group for the routine's references.
          if FLazySkip then
            LLazySkip := LRSym
          else
            LSkip := RoutineSkip(AMid, LRSym);
          LND := RoutineNodeOf(LM, LRSym);
          LNI := FNav.RoutineImplNode(AMid, LRSym);
          // Its name in both headers: the declaration's first (the key).
          LCanon := -1;
          for var LHead in [LND, LNI] do
            for var LPN in ParamNames(LM, LHead) do
              if (LM.Tree.NodeNameLower(LPN) = LS.NameLower) and
                 DeclaredAt(AMid, LPN, LP) then
              begin
                LSyms.AddOrSetValue(LP, True);
                if LCanon = -1 then
                  LCanon := LP;
              end;
          if LCanon <> -1 then
            LRes.Sym := LCanon;
          LWritable := ValueParamMode(LM, LRes.Sym) = 0;
          // Another overload beside it: a call may bind otherwise once the
          // parameter is gone, or the two clash.
          var LOv := LM.FindLocal(LM.Symbols[LRSym].Scope,
            LM.Symbols[LRSym].NameLower);
          while LOv <> NIL_SYM do
          begin
            if (LOv <> LRSym) and (LM.Symbols[LOv].Kind = skRoutine) and
               not (sfCompletesForward in LM.Symbols[LOv].Flags) then
            begin
              LRes.Doubts := LRes.Doubts + [Format('%s is overloaded - '
                + 'without the parameter its signature may clash with '
                + 'another overload''s, or a call bind to another one',
                [LM.Symbols[LRSym].Name])];
              Break;
            end;
            LOv := LM.Symbols[LOv].NextOverload;
          end;
          // The ancestors' overloads its set joins (6.3.3) are beside it
          // too: `D.M(1, 2)` chooses among both levels.
          if (LOv = NIL_SYM) and
             (Length(FProj.AncestorOverloadsX(AMid, LRSym)) > 0) then
            LRes.Doubts := LRes.Doubts + [Format('%s is overloaded - '
              + 'without the parameter its signature may clash with '
              + 'another overload''s, or a call bind to another one',
              [LM.Symbols[LRSym].Name])];
        end;
      end
      else if LS.Kind = skParam then
      begin
        FValues.AddOrSetValue(LKey, LRes);
        Exit;
      end;
    end
    else if LS.Kind = skParam then
      LSkip := Ord(usSignature)   // an anonymous method's: its type's
    else if not LDeferred then
      LOwnerName := 'anonymous method';
    if LOwnerName = '' then
      LOwnerName := LM.Symbols[ASym].Name
    else
      LOwnerName := LOwnerName + '.' + LS.Name;
    LRes.Name := LOwnerName;
    if (LSkip < 0) and not OwnUnit(AMid) then
      LSkip := Ord(usGenerated);
    if LSkip >= 0 then
    begin
      LRes.Kind := uvkSkip;
      LRes.Skip := TPasUnusedSkip(LSkip);
      Finish;
      Exit(LRes);
    end;
    if LNI = NIL_NODE then
    begin
      Finish;
      Exit(LRes);
    end;
    // `X: T absolute Y` - X's writes write Y; and a local another one
    // aliases (`absolute X` names it: a read below).
    if LS.Kind = skVar then
    begin
      var LDecl := LM.Tree.Nodes[LS.DeclNode].Parent;
      if (LDecl <> NIL_NODE) and (LM.Tree.Nodes[LDecl].Kind = nkVarDecl) and
         (LM.Tree.Nodes[LDecl].Aux = 1) then
        LWritable := False;
      // `var X := F;`: the initializer runs when it is not a plain value.
      if (LDecl <> NIL_NODE) and (LM.Tree.Nodes[LDecl].Kind = nkInlineVar) and
         (LM.Tree.Nodes[LDecl].Aux = 1) and not (LM.Tree.Nodes[
         LM.Tree.LastChild(LDecl)].Kind in [nkIntLit, nkRealLit, nkStrLit,
         nkNilLit, nkCaretChar]) then
        LRes.Doubts := LRes.Doubts + ['its initializer may run code (a '
          + 'call) - removing the declaration drops it'];
    end;
    LLive := False;
    LName := LS.NameLower;
    // The body walked once for every parameter and local of it (BodyOf); its
    // nodes visited here in the walk's order, as one walk per value did.
    var LBody := BodyOf(AMid, LNI);
    var LSeqs: TArray<Integer> := nil;
    for var LSy in LSyms.Keys do
    begin
      var LList: TList<Integer>;
      if LBody.BySym.TryGetValue(LSy, LList) then
        LSeqs := LSeqs + LList.ToArray;
    end;
    var LUnboundSeq: Integer;
    if not LBody.Unbound.TryGetValue(LName, LUnboundSeq) then
      LUnboundSeq := -1;
    TArray.Sort<Integer>(LSeqs);
    var LSi := 0;
    while (LSi <= High(LSeqs)) or (LUnboundSeq >= 0) do
    begin
      // A bare name bound to nothing may be this one (a `with` the index
      // could not follow) - said once, where the walk met it.
      if (LUnboundSeq >= 0) and ((LSi > High(LSeqs)) or
         (LUnboundSeq < LSeqs[LSi])) then
      begin
        var LN := LBody.Seq[LUnboundSeq];
        LUnboundSeq := -1;
        if VisPos(LM, LM.Tree.NodeLeftmostVis(LN), LFi, LLine, LCol) then
          LRes.Doubts := LRes.Doubts + [Format('the name is written where '
            + 'the index bound nothing (%s:%d) - it may be a use of this '
            + 'one', [ExtractFileName(LM.Tree.Source.FileNames[LFi]),
            LLine])];
        Continue;
      end;
      var LN := LBody.Seq[LSeqs[LSi]];
      Inc(LSi);
      // Not its declaration: a constant's or a type's name carries no
      // nfName, and bound to itself it read as a use (0.213.0).
      if not (nfName in LM.Tree.Nodes[LN].Flags) and
         (LM.Symbols[LM.RefMap[LN]].DeclNode <> LN) then
        Place(LN);
    end;
    // The name in a branch of the routine this configuration does not
    // compile - a doubt only a value read nowhere needs: most are read, and
    // the file's every skipped range searched for each of them cost seconds
    // a whole run once locals were weighed.
    var LFirst, LLast: Integer;
    if not LLive and LM.Tree.NodeVisRange(LNI, LFirst, LLast) and
       (LM.Tree.Source.Visible[LFirst].FileId =
       LM.Tree.Source.Visible[LLast].FileId) then
    begin
      LFi := LM.Tree.Source.Visible[LFirst].FileId;
      var LTS := LM.Tree.Source.Files[LFi];
      var LFrom := LTS.Tokens[LM.Tree.Source.Visible[LFirst].TokenIndex].Start;
      var LTo := LTS.Tokens[LM.Tree.Source.Visible[LLast].TokenIndex].Start;
      if LFi <= High(LM.Tree.Source.Skipped) then
        for var LR in LM.Tree.Source.Skipped[LFi] do
          if (LR.Start >= LFrom) and (LR.Start <= LTo) and
             TRegEx.IsMatch(Copy(LTS.Source, LR.Start + 1, LR.EndPos -
             LR.Start), '\b' + LName + '\b', [roIgnoreCase]) then
          begin
            LTS.OffsetToLineCol(LR.Start, LLine, LCol);
            LRes.Doubts := LRes.Doubts + [Format('the name is written in a '
              + 'branch this configuration does not compile (%s:%d)',
              [ExtractFileName(LM.Tree.Source.FileNames[LFi]), LLine])];
            Break;
          end;
    end;
    if (LLazySkip <> NIL_SYM) and not LLive then
    begin
      LSkip := RoutineSkip(AMid, LLazySkip);
      if LSkip >= 0 then
      begin
        LRes.Kind := uvkSkip;
        LRes.Skip := TPasUnusedSkip(LSkip);
        Finish;
        Exit(LRes);
      end;
    end;
    if LDeferred and not LLive then
    begin
      LRKey := RoutineKeyOf(AMid, LRoutine);
      if (LRKey <> -1) and (Integer(LRKey shr 32) = AMid) then
      begin
        LRes.Routine := LRKey;
        LRes.Name := QualifiedName(LM, Integer(Cardinal(LRKey and
          $FFFFFFFF))) + '.' + LS.Name;
      end;
    end;
    if LLive then
      LRes.Kind := uvkLive
    else
    begin
      LRes.Kind := uvkMaybe;
      if LRes.Writes <> nil then
      begin
        var LX := FProj.CanonTypeX(FProj.DeclTypeX(AMid, ASym));
        if XValid(LX) and FProj.EnsureHydrated(LX.UnitId) and
           (FProj.Model(LX.UnitId).Symbols[LX.Sym].TypeCat = tcInterface) then
          LRes.Doubts := LRes.Doubts + ['it holds an interface reference - '
            + 'assigning it keeps the object alive until it is cleared'];
      end;
    end;
    Finish;
    Result := LRes;
  finally
    LSyms.Free;
  end;
end;

// The verdict on parameter or local (AMid, ASym): True and its row when
// nothing reads it - the parameters it is passed into read by nothing
// either, to a fixed point (a chain dies whole, a cycle too). AValue: what
// WeighValue found.
function TUnusedLint.ValueRow(AMid, ASym: Integer; out ARow: TPasUnusedSymbol;
  out AValue: TUnusedValue): Boolean;
var
  LDead: TDictionary<Int64, Boolean>;
  LTodo: TList<Int64>;
  LV: TUnusedValue;
  LChanged: Boolean;

  function Canon(AKey: Int64): Int64;
  var
    LW: TUnusedValue;
  begin
    LW := WeighValue(Integer(AKey shr 32), Integer(Cardinal(AKey and
      $FFFFFFFF)));
    Result := K(LW.Mid, LW.Sym);
  end;

begin
  Result := False;
  ARow := Default(TPasUnusedSymbol);
  AValue := WeighValue(AMid, ASym);
  if AValue.Kind <> uvkMaybe then
    Exit;
  LDead := TDictionary<Int64, Boolean>.Create;
  LTodo := TList<Int64>.Create;
  try
    LDead.Add(K(AValue.Mid, AValue.Sym), True);
    LTodo.Add(K(AValue.Mid, AValue.Sym));
    var LI := 0;
    while (LI < LTodo.Count) and (LTodo.Count < 2000) do
    begin
      LV := FValues[LTodo[LI]];
      for var LE in LV.Edges do
      begin
        var LC := Canon(LE);
        if not LDead.ContainsKey(LC) and (FValues[LC].Kind = uvkMaybe) then
        begin
          LDead.Add(LC, True);
          LTodo.Add(LC);
        end;
      end;
      Inc(LI);
    end;
    repeat
      LChanged := False;
      for var LKey in LDead.Keys.ToArray do
        for var LE in FValues[LKey].Edges do
          if not LDead.ContainsKey(Canon(LE)) then
          begin
            LDead.Remove(LKey);
            LChanged := True;
            Break;
          end;
    until not LChanged;
    Result := LDead.ContainsKey(K(AValue.Mid, AValue.Sym));
    if not Result then
      Exit;
    ARow.UnitId := AValue.Mid;
    ARow.Sym := AValue.Sym;
    ARow.FileName := AValue.FileName;
    ARow.Line := AValue.Line;
    ARow.Col := AValue.Col;
    ARow.Name := AValue.Name;
    ARow.Kind := AValue.SymKind;
    ARow.Doubts := AValue.Doubts;
    ARow.Writes := AValue.Writes;
    // The nested routines that are rows and use it: By, their doubts with it.
    for var LD in AValue.DeadBy do
    begin
      var LDMid := Integer(LD shr 32);
      var LDSym := Integer(Cardinal(LD and $FFFFFFFF));
      var LDName := QualifiedName(FProj.Model(LDMid), LDSym);
      ARow.By := ARow.By + [LDName];
      for var LC in FCands do
        if (LC.UnitId = LDMid) and (LC.Sym = LDSym) then
        begin
          if LC.Doubts <> nil then
            ARow.Doubts := ARow.Doubts + [Format('%s, which uses it, has a '
              + 'doubt of its own', [LDName])];
          Break;
        end;
    end;
    // Passed into dead parameters: made by them. Else assigned where it
    // lives and read only by dead nested routines: only assigned, By the
    // routines (uhOnlyWritten's "any other use by rows").
    if AValue.Edges <> nil then
    begin
      ARow.How := uhOnlyByUnused;
      for var LE in AValue.Edges do
      begin
        LV := FValues[Canon(LE)];
        ARow.By := ARow.By + [LV.Name];
        if LV.Doubts <> nil then
          ARow.Doubts := ARow.Doubts + [Format('%s, which it is passed into, '
            + 'has a doubt of its own', [LV.Name])];
      end;
    end
    else if AValue.Writes <> nil then
      ARow.How := uhOnlyWritten
    else if AValue.DeadBy <> nil then
      ARow.How := uhOnlyByUnused
    else
      ARow.How := uhUnused;
  finally
    LTodo.Free;
    LDead.Free;
  end;
end;

// The candidates of AMids collected, the group-wide marks made, their
// references searched and FUnused made (RunUnusedLint's first half).
procedure GatherUnused(ALint: TUnusedLint; ANav: TPasNavigator;
  const AMids: TArray<Integer>);
begin
  ALint.CollectIfaceNames;
  for var LMid in AMids do
    if (LMid >= 0) and (LMid < ANav.Project.ModelCount) then
      ALint.Collect(LMid);
  for var LMid := 0 to ANav.Project.ModelCount - 1 do
    if not ANav.Project.IsLight(LMid) and
       not ANav.IsUnderLibraryPath(ANav.Project.ModelFile(LMid)) then
      ALint.MarkBound(LMid);
  ALint.MarkIfNamed;
  ALint.PlaceInherited;
  ALint.Search;
  ALint.MarkHelpers;
  ALint.Derive(False);
end;

// The rows left in FCands (and FUnused) with their How and doubts.
procedure FinishUnused(ALint: TUnusedLint);
var
  LKept: TList<TPasUnusedSymbol>;
begin
  LKept := TList<TPasUnusedSymbol>.Create;
  try
    ALint.Derive(True);
    for var LC in ALint.FCands do
      if ALint.FUnused.ContainsKey(TUnusedLint.K(LC.UnitId, LC.Sym)) then
        LKept.Add(LC);
    ALint.FCands.Clear;
    ALint.FCands.AddRange(LKept);
    if ALint.FCands.Count > 0 then
    begin
      ALint.AddDoubts;
      ALint.InheritDoubts;
    end;
  finally
    LKept.Free;
  end;
end;

// The candidates of AMids collected and searched, the rows left in FCands
// (and FUnused) with their doubts.
procedure RunUnusedLint(ALint: TUnusedLint; ANav: TPasNavigator;
  const AMids: TArray<Integer>);
begin
  GatherUnused(ALint, ANav, AMids);
  FinishUnused(ALint);
end;

// The references the candidates of AMids are searched for.
// Which library bodies can name an own declaration at all: see
// UnusedLintDemand. AAny: one does. nil when the analysis has no light unit.
function TUnusedLint.LibraryWithin(out AAny: Boolean): TArray<Boolean>;
var
  LWithin, LOwn: TArray<Boolean>;
  LAny, LMore: Boolean;
begin
  if FWithinDone then
  begin
    AAny := FWithinAny;
    Exit(FWithin);
  end;
  // Which library bodies can name an own declaration at all: a library unit
  // sees the project's units only through its own `uses` (either section),
  // so only one listing an own unit can (the declarations reached otherwise
  // - virtual, published, interface members - are not weighed). An own unit
  // that replaces a library unit (a patched copy kept in the project's tree,
  // usReplacesLibrary) does not count: the library's units were compiled
  // against the original's interface and bind nothing the copy adds - on a
  // 3,000-unit client group two such copies brought 186 library units into
  // every run. Usually no library unit lists an own unit: nothing to
  // analyze, and the candidates are not even collected for it. A library
  // unit listing such a library unit is one too (it may name an own member
  // through that unit's declarations): the closure, over the library units'
  // edges.
  LWithin := nil;
  LAny := False;
  SetLength(LWithin, FProj.ModelCount);
  SetLength(LOwn, FProj.ModelCount);
  for var LMid := 0 to FProj.ModelCount - 1 do
    LOwn[LMid] := not FProj.IsLightFile(FProj.ModelFile(LMid))
      and not ReplacesLibrary(LMid);
  repeat
    LMore := False;
    for var LMid := 0 to FProj.ModelCount - 1 do
    begin
      if LWithin[LMid] or not FProj.IsLight(LMid) then
        Continue;
      var LM := FProj.Model(LMid);
      for var LU := 0 to High(LM.UsesList) do
      begin
        var LTarget := LM.UsesList[LU].UnitId;
        if (LTarget >= 0) and (LTarget < FProj.ModelCount) and
           (LOwn[LTarget] or LWithin[LTarget]) then
        begin
          LWithin[LMid] := True;
          LAny := True;
          LMore := True;
          Break;
        end;
      end;
    end;
  until not LMore;
  FWithin := LWithin;
  FWithinAny := LAny;
  FWithinDone := True;
  AAny := LAny;
  Result := LWithin;
end;

function UnusedLintDemand(ALint: TUnusedLint; ANav: TPasNavigator;
  const AMids: TArray<Integer>): TPasDemand;
var
  LRefs: TArray<TPasExtRef>;
  LExt: TPasExtRef;
  LWithin: TArray<Boolean>;
  LAny: Boolean;
begin
  LWithin := ALint.LibraryWithin(LAny);
  if not LAny then
    Exit(Default(TPasDemand));
  ALint.CollectIfaceNames;
  for var LMid in AMids do
    if (LMid >= 0) and (LMid < ANav.Project.ModelCount) then
      ALint.Collect(LMid);
  LRefs := nil;
  for var LC in ALint.FCands do
  begin
    LExt.UnitId := LC.UnitId;
    LExt.Sym := LC.Sym;
    LRefs := LRefs + [LExt];
  end;
  Result := ANav.DemandReferencesOfAll(LRefs, LWithin);
end;

function TargetMids(const ATargets: TArray<TPasExtRef>): TArray<Integer>;
begin
  Result := nil;
  for var LT in ATargets do
  begin
    var LNew := True;
    for var LMid in Result do
      if LMid = LT.UnitId then
        LNew := False;
    if LNew then
      Result := Result + [LT.UnitId];
  end;
end;

// Does row AIdx of ARows go with a structured type that is a row itself -
// the type it is declared in, or one enclosing that (a nested type's member)?
// Removing the type removes it, and a member removed first only makes edits
// that clash with the type's removal. Kept only when every such type has a
// doubt and the member has none: with doubts hidden, it would be shown
// nowhere else.
function InRowType(AProj: TPasSemaProject; const ARows: TList<TPasUnusedSymbol>;
  ARowAt: TDictionary<Int64, Integer>; AIdx: Integer): Boolean;
var
  LM: TPasSemaModel;
  LScope, LOwner, LAt: Integer;
  LAny, LClean: Boolean;
begin
  LM := AProj.Model(ARows[AIdx].UnitId);
  LAny := False;
  LClean := False;   // an enclosing row type with no doubt
  LScope := LM.Symbols[ARows[AIdx].Sym].Scope;
  for var LDepth := 1 to 16 do
  begin
    if (LScope < 0) or (LScope >= LM.Scopes.Count) or
       (LM.Scopes[LScope].Kind <> sckStruct) then
      Break;
    LOwner := LM.Scopes[LScope].StructSym;
    if LOwner = NIL_SYM then
      Break;
    if ARowAt.TryGetValue(TUnusedLint.K(ARows[AIdx].UnitId, LOwner), LAt) then
    begin
      LAny := True;
      if ARows[LAt].Doubts = nil then
        LClean := True;
    end;
    LScope := LM.Symbols[LOwner].Scope;
  end;
  Result := LAny and (LClean or (ARows[AIdx].Doubts <> nil));
end;

function FindUnusedSymbols(ANav: TPasNavigator; const AMids: TArray<Integer>;
  out ASkips: TPasUnusedSkips): TArray<TPasUnusedSymbol>;
var
  LInRowTypes: TArray<TPasUnusedSymbol>;
begin
  Result := FindUnusedSymbols(ANav, AMids, ASkips, LInRowTypes);
end;

function FindUnusedSymbols(ANav: TPasNavigator; const AMids: TArray<Integer>;
  out ASkips: TPasUnusedSkips;
  out AInRowTypes: TArray<TPasUnusedSymbol>): TArray<TPasUnusedSymbol>;
begin
  Result := FindUnusedSymbols(ANav, AMids, [], ASkips, AInRowTypes);
end;

function FindUnusedSymbols(ANav: TPasNavigator; const AMids: TArray<Integer>;
  AOptions: TPasUnusedOptions; out ASkips: TPasUnusedSkips;
  out AInRowTypes: TArray<TPasUnusedSymbol>): TArray<TPasUnusedSymbol>;
begin
  Result := FindUnusedSymbols(ANav, AMids, AOptions,
    Default(TPasUnusedLibrary), ASkips, AInRowTypes);
end;

function FindUnusedSymbols(ANav: TPasNavigator; const AMids: TArray<Integer>;
  AOptions: TPasUnusedOptions; const ALibrary: TPasUnusedLibrary;
  out ASkips: TPasUnusedSkips;
  out AInRowTypes: TArray<TPasUnusedSymbol>): TArray<TPasUnusedSymbol>;
var
  LLint: TUnusedLint;
  LRowAt: TDictionary<Int64, Integer>;
  LKept, LOut: TList<TPasUnusedSymbol>;
  LCmp: IComparer<TPasUnusedSymbol>;
begin
  LLint := TUnusedLint.Create(ANav);
  LRowAt := TDictionary<Int64, Integer>.Create;
  LKept := TList<TPasUnusedSymbol>.Create;
  LOut := TList<TPasUnusedSymbol>.Create;
  try
    LLint.SetLibrary(ALibrary);
    RunUnusedLint(LLint, ANav, AMids);
    // After the fixed point and the doubts: a member of a row type still
    // made its users rows (`by` names it), it is only not listed.
    for var LIdx := 0 to LLint.FCands.Count - 1 do
      LRowAt.AddOrSetValue(TUnusedLint.K(LLint.FCands[LIdx].UnitId,
        LLint.FCands[LIdx].Sym), LIdx);
    for var LIdx := 0 to LLint.FCands.Count - 1 do
      if InRowType(ANav.Project, LLint.FCands, LRowAt, LIdx) then
        LOut.Add(LLint.FCands[LIdx])
      else
        LKept.Add(LLint.FCands[LIdx]);
    // The parameters and locals asked for: one row each (a method's both
    // headers are one), none of a routine that is a row itself.
    if AOptions <> [] then
    begin
      LLint.FLazySkip := True;
      var LSeen := TDictionary<Int64, Boolean>.Create;
      try
        for var LMid in AMids do
        begin
          if (LMid < 0) or (LMid >= ANav.Project.ModelCount) or
             not LLint.OwnUnit(LMid) then
            Continue;
          var LM := ANav.Project.Model(LMid);
          for var LSym := 0 to LM.SymCount - 1 do
          begin
            var LS := LM.Symbols[LSym];
            if not (((uoParams in AOptions) and (LS.Kind = skParam)) or
               ((uoLocals in AOptions) and
               (LS.Kind in [skVar, skConst, skType]))) or
               // An anonymous type's symbol (a local's inline array or
               // pointer type) is no name of its own.
               (LS.NameLower = '') or
               (LS.DeclNode = NIL_NODE) or (LS.Scope < 0) or
               (LS.Scope >= LM.Scopes.Count) or
               not (LM.Scopes[LS.Scope].Kind in [sckRoutine, sckBlock]) then
              Continue;
            var LRow: TPasUnusedSymbol;
            var LV: TUnusedValue;
            if LLint.ValueRow(LMid, LSym, LRow, LV) and
               LSeen.TryAdd(TUnusedLint.K(LRow.UnitId, LRow.Sym), True) and
               not LLint.FUnused.ContainsKey(LV.Routine) then
              LKept.Add(LRow);
          end;
        end;
        // A member of a local type that is a row goes with it (0.213.0), as
        // one of a row type of the unit does (InRowType).
        for var LIdx := LKept.Count - 1 downto 0 do
        begin
          var LR := LKept[LIdx];
          var LM := ANav.Project.Model(LR.UnitId);
          var LSc := LM.Symbols[LR.Sym].Scope;
          var LInRow := False;
          while (LSc >= 0) and (LSc < LM.Scopes.Count) and
                (LM.Scopes[LSc].Kind = sckStruct) and
                (LM.Scopes[LSc].StructSym <> NIL_SYM) do
          begin
            var LOwner := LM.Scopes[LSc].StructSym;
            if (LM.Symbols[LOwner].Kind = skType) and
               LSeen.ContainsKey(TUnusedLint.K(LR.UnitId, LOwner)) then
            begin
              LInRow := True;
              Break;
            end;
            LSc := LM.Symbols[LOwner].Scope;
          end;
          if LInRow then
          begin
            LOut.Add(LR);
            LKept.Delete(LIdx);
          end;
        end;
      finally
        LSeen.Free;
      end;
    end;
    Result := LKept.ToArray;
    AInRowTypes := LOut.ToArray;
    ASkips := LLint.FSkips;
  finally
    LOut.Free;
    LKept.Free;
    LRowAt.Free;
    LLint.Free;
  end;
  LCmp := TComparer<TPasUnusedSymbol>.Construct(
    function(const A, B: TPasUnusedSymbol): Integer
    begin
      Result := CompareText(A.FileName, B.FileName);
      if Result = 0 then
        Result := A.Line - B.Line;
      if Result = 0 then
        Result := A.Col - B.Col;
    end);
  TArray.Sort<TPasUnusedSymbol>(Result, LCmp);
  TArray.Sort<TPasUnusedSymbol>(AInRowTypes, LCmp);
end;

function DemandUnusedSymbols(ANav: TPasNavigator;
  const AMids: TArray<Integer>): TPasDemand;
var
  LLint: TUnusedLint;
begin
  LLint := TUnusedLint.Create(ANav);
  try
    Result := UnusedLintDemand(LLint, ANav, AMids);
  finally
    LLint.Free;
  end;
end;

function CheckUnusedSymbols(ANav: TPasNavigator;
  const ATargets: TArray<TPasExtRef>): TArray<TPasUnusedCheck>;
begin
  Result := CheckUnusedSymbols(ANav, ATargets, Default(TPasUnusedLibrary));
end;

// The routines nested in the routine a local of ATargets is declared in (a
// var, const or type of a body, at any depth): weighed with it, so a local
// only a dead nested routine uses is a row made by it, as in a whole run.
function NestedRoutinesOfLocals(ANav: TPasNavigator;
  const ATargets: TArray<TPasExtRef>): TArray<TPasExtRef>;
var
  LSeen: TDictionary<Int64, Boolean>;
begin
  Result := nil;
  LSeen := TDictionary<Int64, Boolean>.Create;
  try
    for var LT in ATargets do
      LSeen.AddOrSetValue(TUnusedLint.K(LT.UnitId, LT.Sym), True);
    for var LT in ATargets do
    begin
      if (LT.UnitId < 0) or (LT.UnitId >= ANav.Project.ModelCount) or
         not ANav.Project.EnsureHydrated(LT.UnitId) then
        Continue;
      var LM := ANav.Project.Model(LT.UnitId);
      if (LT.Sym < 0) or (LT.Sym >= LM.SymCount) then
        Continue;
      var LS := LM.Symbols[LT.Sym];
      if not (LS.Kind in [skVar, skConst, skType]) or
         (LS.DeclNode = NIL_NODE) or (LS.Scope < 0) or
         (LS.Scope >= LM.Scopes.Count) or
         not (LM.Scopes[LS.Scope].Kind in [sckRoutine, sckBlock]) then
        Continue;
      var LRoutine := LM.Tree.Nodes[LS.DeclNode].Parent;
      while (LRoutine <> NIL_NODE) and
            (LM.Tree.Nodes[LRoutine].Kind <> nkRoutine) do
        LRoutine := LM.Tree.Nodes[LRoutine].Parent;
      if LRoutine = NIL_NODE then
        Continue;
      for var LSym := 0 to LM.SymCount - 1 do
      begin
        var LR := LM.Symbols[LSym];
        if (LR.Kind <> skRoutine) or (LR.DeclNode = NIL_NODE) or
           (LR.Scope < 0) or (LR.Scope >= LM.Scopes.Count) or
           (LM.Scopes[LR.Scope].Kind <> sckRoutine) then
          Continue;
        var LN := LM.Tree.Nodes[LR.DeclNode].Parent;
        while (LN <> NIL_NODE) and (LN <> LRoutine) do
          LN := LM.Tree.Nodes[LN].Parent;
        if (LN = LRoutine) and
           LSeen.TryAdd(TUnusedLint.K(LT.UnitId, LSym), True) then
        begin
          var LExt: TPasExtRef;
          LExt.UnitId := LT.UnitId;
          LExt.Sym := LSym;
          Result := Result + [LExt];
        end;
      end;
    end;
  finally
    LSeen.Free;
  end;
end;

function CheckUnusedSymbols(ANav: TPasNavigator;
  const ATargets: TArray<TPasExtRef>;
  const ALibrary: TPasUnusedLibrary): TArray<TPasUnusedCheck>;
var
  LLint: TUnusedLint;
  LKey: Int64;
  LSkip: TPasUnusedSkip;
  LAll, LMore: TArray<TPasExtRef>;
  LRow: TPasUnusedSymbol;
  LValue: TUnusedValue;
begin
  Result := nil;
  SetLength(Result, Length(ATargets));
  // The declarations the targets' uses sit in are weighed too, and theirs,
  // round by round: a getter is dead when its property is.
  LAll := ATargets + NestedRoutinesOfLocals(ANav, ATargets);
  LLint := TUnusedLint.Create(ANav);
  try
    LLint.SetLibrary(ALibrary);
    LLint.Restrict(LAll);
    GatherUnused(LLint, ANav, TargetMids(LAll));
    for var LRound := 2 to 4 do
    begin
      LMore := LLint.UnknownUsers;
      if (LMore = nil) or (Length(LAll) + Length(LMore) > 300) then
        Break;
      LAll := LAll + LMore;
      LLint.Extend(LMore);
    end;
    FinishUnused(LLint);
    for var LI := 0 to High(ATargets) do
    begin
      Result[LI].Target := ATargets[LI];
      LKey := TUnusedLint.K(ATargets[LI].UnitId, ATargets[LI].Sym);
      if LLint.FUnused.ContainsKey(LKey) then
      begin
        Result[LI].Verdict := uvUnused;
        for var LC in LLint.FCands do
          if (LC.UnitId = ATargets[LI].UnitId) and
             (LC.Sym = ATargets[LI].Sym) then
            Result[LI].Row := LC;
      end
      else if LLint.FSkipOf.TryGetValue(LKey, LSkip) then
      begin
        Result[LI].Verdict := uvSkipped;
        Result[LI].Skip := LSkip;
      end
      // A candidate (bindings counted) not left a row.
      else if LLint.FCount.ContainsKey(LKey) then
        Result[LI].Verdict := uvUsed
      // A parameter or a local: its own rule (WeighValue).
      else if LLint.ValueRow(ATargets[LI].UnitId, ATargets[LI].Sym, LRow,
        LValue) then
      begin
        Result[LI].Verdict := uvUnused;
        Result[LI].Row := LRow;
      end
      else
        case LValue.Kind of
          uvkSkip:
            begin
              Result[LI].Verdict := uvSkipped;
              Result[LI].Skip := LValue.Skip;
            end;
          uvkLive, uvkMaybe:
            Result[LI].Verdict := uvUsed;
        else
          Result[LI].Verdict := uvNotCovered;
        end;
    end;
  finally
    LLint.Free;
  end;
end;

function DemandCheckUnusedSymbols(ANav: TPasNavigator;
  const ATargets: TArray<TPasExtRef>): TPasDemand;
var
  LLint: TUnusedLint;
begin
  LLint := TUnusedLint.Create(ANav);
  try
    LLint.Restrict(ATargets);
    Result := UnusedLintDemand(LLint, ANav, TargetMids(ATargets));
  finally
    LLint.Free;
  end;
end;

end.
