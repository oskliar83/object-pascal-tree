unit PasTree.Sema.Types;

{
  PasTree semantics - Phase 3a type checker (intra-unit).

  Runs after name resolution: categorizes user-declared types, computes a type
  symbol for each expression node (ExprType), and emits E2010 (incompatible
  assignment) / E2015 (operator not applicable). Deliberately conservative -
  only definite scalar mismatches are flagged; anything with an unknown/external
  operand or a class/record/enum/set/array/pointer/variant operand (where
  inheritance or operator overloading could make it legal) is allowed. Overload
  ranking, argument-count and cross-unit typing are later slices.
}

interface

uses
  PasTree.Types,
  PasTree.Ast,
  PasTree.Platforms,
  PasTree.Sema.Model;

type
  { What dcc types a built-in operator expression as (4.2.1), as a rule over
    facts rather than over one typer's handles: the unit's typer
    (BinaryResult / UnaryResult) and the project's (OperatorResultX) each
    reduce an operand to TSemaOpFacts and map the answer to their own type
    symbols. The Phase-1 copy had drifted - the wider operand's type, so
    `B + B` over Bytes was a Byte, `Sg * Sg` a Single and Cardinal + Integer
    a Cardinal, and an alias of a builtin had no rank (audit A4-15, A4-14,
    D2-08).

    oaNone: no built-in rule applies (a record, class or mismatched pair -
    the typer's own business); oaUntyped: the operator applies but
    the type is not decided here (two string kinds dcc mixes); oaLeft /
    oaRight: the (canonical) left / right operand's own type. }
  TSemaOpAnswer = (oaNone, oaUntyped, oaBoolean, oaInteger, oaInt64, oaLeft,
    oaRight, oaExtended, oaCurrency, oaString, oaAnsiString, oaPointer,
    oaShortInt, oaByte, oaSmallInt, oaWord, oaCardinal, oaUInt64, oaComp,
    oaWideString, oaShortString);

  { The string kind of a text operand (4.2.1's text rows): stkUni string /
    UnicodeString, stkChar a Char / WideChar value, stkWide WideString,
    stkShort ShortString or `string[N]`, stkAnsi AnsiString, stkCodePage a
    code-page string (`UTF8String = type AnsiString(65001)`), stkRaw
    RawByteString, stkAnsiChar, stkLit a string literal, stkCharLit a
    one-character literal; stkNone anything else. }
  TSemaTextKind = (stkNone, stkUni, stkChar, stkWide, stkShort, stkAnsi,
    stkCodePage, stkRaw, stkAnsiChar, stkLit, stkCharLit);

  { What a `[...]` argument is passed to (CtorElemFit): an open array of T,
    a dynamic array of T - `TArray<T>`, a named `array of T` - or `array of
    const`. }
  TSemaCtorTarget = (ctOpenArray, ctDynArray, ctArrayOfConst);

  { The base type of a SET type as the scorers read it (SetCtorElemFit,
    SetsMeet): its category - an integer, a character, Boolean or an
    enumeration (tcUnknown: not read) - and its ordinal range when known. A
    set of Char is a set of AnsiChar (2.4.1): its range is 0..255. }
  TSemaSetBase = record
    Cat: TSemaTypeCat;
    HasRange: Boolean;
    Lo, Hi: Int64;
  end;

  { How one element of a `[...]` - or one bound of a range in it - stands to
    the base type of a set parameter (SetCtorElemFit): not known, out (the
    candidate is), a narrowing conversion, a widening one, a constant the
    base holds, a value of the base type itself. Ordered: the worst element
    decides. }
  TSemaSetElemFit = (sefOut, sefUnknown, sefConv, sefWiden, sefConst,
    sefExact);

  { A built-in conversion between reference types, which the ranking of
    numbers and strings (CConvRanks) does not cover (6.3.1, 14.2.1;
    local/type-conv-2026-11/n3): a class instance to an ancestor class, to
    an interface its class or an ancestor LISTS (not that interface's
    ancestors), to the untyped Pointer; an interface to an ancestor
    interface, to Variant; nil to a pointer, a procedural type, a class, an
    interface, a class reference, a dynamic array. A `reference to` type is
    an interface here (nil ranks it as one of depth 1). An untyped Pointer
    value - a variable, `@X` - to a typed pointer, a plain procedural type, a
    class, a class reference (rcPtr*, n5). A typed pointer value to the
    untyped Pointer, under $T+ to another typed pointer of its base
    (rcTyped*); a class reference to its ancestors' class references, the
    nearer first, then to Pointer (rcClassRef*, n7). }
  TSemaRefConv = (rcClassUp, rcClassIntf, rcClassPointer, rcIntfUp,
    rcIntfVariant, rcNilPointer, rcNilTypedPointer, rcNilProc, rcNilClass,
    rcNilIntf, rcNilClassRef, rcNilDynArray, rcPtrTypedPointer, rcPtrProc,
    rcPtrClass, rcPtrClassRef, rcTypedPointer, rcTypedSameBase, rcClassRefUp,
    rcClassRefPointer);

  { What a value is to the overload ranking of numbers and strings
    (ConvRank, 6.3.1): the predefined type it is stored as - an integer by
    width and sign, a real, Variant, a string or character kind
    (cnkCodePage `UTF8String` and any `type AnsiString(N)`), PChar /
    PAnsiChar - and, for an argument only, a string literal or a
    one-character one (cnkStrLit, cnkCharLit: a literal or a true constant
    naming one). cnkNone: anything else, which the ranking leaves alone. }
  { TPasSemaProject.XConvX: how a value of one type converts to another
    where the language converts implicitly (an assignment, a value
    argument). Declaration order is the preference. FIRST VERSION - the
    plan for the full one (widening distance, implements, sets, procedural
    types, overload resolution on top) is local/TYPE-CONVERSION-PLAN.md.
    Here because the one rule set (TSemaConvView) answers it. }
  TSemaConv = (
    scIdentical,  // the same type, builtin alias groups included
    scImplicit,   // converts with evidence: integer to integer or float,
                  // Char/PChar to string, a descendant class, nil to a
                  // reference, a scalar to or from a Variant, a record's
                  // `class operator Implicit` that takes it
    scMaybe,      // no evidence either way: an unknown category, a record
                  // operator whose types are not known, structured types
                  // this version does not compare
    scNone);      // proven not to convert: two scalar categories that do
                  // not, two enumerations, unrelated classes, a record
                  // whose operators do not take it

  TSemaConvKind = (cnkNone,
    cnkShortInt, cnkByte, cnkSmallInt, cnkWord, cnkInteger, cnkCardinal,
    cnkInt64, cnkUInt64,
    cnkSingle, cnkDouble, cnkExtended, cnkCurrency, cnkComp, cnkVariant,
    cnkUString, cnkWideString, cnkAnsiString, cnkCodePage, cnkRawByteString,
    cnkShortString, cnkChar, cnkAnsiChar, cnkPChar, cnkPAnsiChar,
    cnkStrLit, cnkCharLit);

const
  { An argument's score on a candidate's scale (ScoreCandidate, ScoreArgs):
    its fit (ArgFitCanonX's 3 / 2 / 1 doubled, CtorElemFit's steps) times
    this, plus the conversion's rank when the fit is a conversion (ConvRank,
    UserConvRank). A rank is below 1024, so the ranks of up to 64 arguments
    together never outweigh one step of fit: the ranks only order
    candidates whose fits tie, as dcc ranks conversions only against
    conversions. }
  CConvScale = 65536;

  { The tiers of a conversion's rank (6.3.1), one argument's conversions
    against each other: a built-in conversion that loses nothing (its raw
    rank at or above the argument's ConvThreshold) above a user conversion
    through `class operator Implicit` whose built-in part loses nothing,
    above a lossy built-in conversion, above a user conversion through a
    lossy one (UserConvRank: 1 .. 31). Each tier adds the raw rank (below
    32) or, for a user conversion, 32 times its level (UserConvLevel) plus
    the raw rank of its built-in part. A value the ranking does not cover
    (a class, a record, nil) converts by a built-in conversion of rank 0 -
    a class to its ancestor, nil to a pointer - so a user conversion of one
    ranks below 0, CRankLossless under its tier: a TMemoryStream takes
    F(TStream) over F(TRec) with `Implicit(A: TObject): TRec`. }
  CRankLossless = 768;
  CRankUser = 512;
  CRankLossy = 256;

  { The places of a `[...]` below `array of const` (CtorElemFit,
    SetCtorFit): ranks on fit 1 of the doubled scale, by the worst
    element's kind and what the brackets are passed to - an exact constant
    for a set (CCtorSetConst, `[]` too) or a dynamic array (CCtorDynConst),
    then the conversions: an open array's widening (plus its raw rank: `[B]`
    takes `array of Integer` over `array of Int64`), a set's, a dynamic
    array's (no raw rank: `[B]` for TArray<Integer> / TArray<Int64> is
    E2251), a conversion to Variant (open, then dynamic), then the
    narrowing ones the other way round - dynamic, set, open (plus its raw
    rank). dcc64 37.0 (spec 6.3.1; local/compl-c1c2-2026-11/fd, fe,
    local/type-conv-2026-11/n4, n6). }
  CCtorSetConst = 1000;
  // A `[...]` for a record through its Implicit from a set type (a user
  // conversion): the rank on ArgFitCanon's doubled scale that puts it below
  // every constructor fit (a set's, an array's: ScaledFit(1, ...)) and an
  // untyped parameter (lane-d Set B: TRset after TSE, TDA, untyped).
  CCtorUserRank = -CConvScale - CCtorSetConst;
  // An untyped parameter's fit for a constant `[...]`: below a set's and an
  // array's constructor fit, above CCtorUserRank (lane-d Set B: TSE, TDA,
  // `array of Integer` over `const A`, it over TRset, Variant, string).
  CUntypedCtorFit = CConvScale;
  CCtorDynConst = 980;
  CCtorOpenWiden = 900;
  // ConvDistance's farthest: a Variant converting to a scalar. Every other
  // distance is below it.
  CConvDistVariant = 9;
  CCtorSetWiden = 860;
  CCtorDynWiden = 840;
  CCtorOpenVariant = 820;
  CCtorDynVariant = 800;
  CCtorDynNarrow = 600;
  CCtorSetNarrow = 580;
  CCtorOpenNarrow = 500;

  { The ranks of an ARRAY value's conversions (ArrayArgFit; 6.3.1, n6):
    a dynamic array to Pointer above one to Variant, both lossless built-in
    conversions over a record's `Implicit` from the array; Variant to a
    dynamic array with its narrowing conversions, at the lossy tier's foot. }
  CArrRankPointer = CRankLossless + 2;
  CArrRankVariant = CRankLossless;
  CArrRankFromVariant = CRankLossy;

  { The ranks of a TYPED POINTER value's conversions (RefConvRank; 6.3.1,
    10.1.2; local/type-conv-2026-11/n7): under $T+ at the call to another
    typed pointer of its base (PI2 for a PI, PChar for a ^Char) above the
    untyped Pointer, both above every other conversion of the value - a
    PChar takes F(Pointer) over F(string) - and above a record's `Implicit`. }
  CPtrRankSameBase = CRankLossless + 34;
  CPtrRankPointer = CRankLossless + 32;

  { An untyped Pointer VARIABLE as the single element of `array of Pointer`
    (OpenArrFitX, OpenArrayScore): a conversion of this rank on the
    reference scale (RefConvRank), below a typed pointer (29), above a plain
    procedural type (27) and a class - not the exact match a single element
    of another type is (n7 Set B: `F(P)` takes F(PInteger) over
    F(array of Pointer), F(array of Pointer) over F(TObject)). }
  CPtrRankOpenElem = 28;

  { An UNTYPED parameter's ranks off the ConvRank scale (UntypedParamRank;
    6.3.1, local/type-conv-2026-11/n8): a reference value's - a class, a
    class reference, a pointer - below its Pointer (rcClassPointer,
    rcClassRefPointer: 2) and every other built-in conversion, above 0 (its
    user conversions, RefUserRank); an interface's above its Variant
    (rcIntfVariant: 4), below its ancestors (16 ..); a dynamic array's
    between its Variant (CArrRankVariant) and its Pointer (CArrRankPointer). }
  CUntypedRefRank = 1;
  CUntypedIntfRank = 5;
  CUntypedDynArrRank = CRankLossless + 1;

type

  { One operand, after its aliases are chased to the builtin they name - a
    distinct `type X` of a number too, whose storage is its base's (audit
    A3-32, B4-08). Rank: that builtin's NumRank (8-bit 1 .. 64-bit 4 for an
    integer, Single 1 .. Extended 3 for a real), 0 for a rankless type - a
    subrange, a type not bound here. Unsigned: Byte, Word, Cardinal,
    LongWord, UInt64, NativeUInt. Curr / Comp: a Currency / Comp VALUE (a
    variable, a typed constant). IntConst: an integer constant of value
    IntValue (a literal, signed or not, or a true constant naming one) - it
    adapts to the other operand when it fits (A3-31). RealLit: a real
    literal or a true constant naming one; CurrLit: one dcc64 reads as
    Currency (3.1.3); CurrNamed: that constant is a NAME (`KCur + 1` is
    Currency where `1.5 + 1` is Extended). Text: the string kind of a text
    operand. SetCtor: the operand is a `[...]`, which has no type of its own
    (E3-43). IntFolded: IntConst is an operator folded (FoldedIntValue) - it
    adapts by its value beside a variable when its operator's type (Rank /
    Unsigned) is 32 bits or less, never when it is 64 (`I * (Int64(5) * 2)`
    is Int64), and beside another constant it is that type, as dcc types the
    whole constant expression: `(UInt64(1) shl 48) - 1` is UInt64, where a
    value ladder says Int64. }
  TSemaOpFacts = record
    Cat: TSemaTypeCat;
    Rank: Byte;
    Unsigned, Curr, Comp, IntConst, IntFolded, RealLit, CurrLit,
      CurrNamed: Boolean;
    // An integer SUBRANGE (SubrangeOpFacts): NonNeg a rankless one whose
    // values cannot be negative, an Integer that meets a Cardinal as
    // unsigned; SubBase one past Integer's range, Rank / Unsigned its base -
    // for the operators only: as an argument it still ranks by its range
    // (ConvArgKindOf answers no kind, SubrangeConv reads the range).
    NonNeg, SubBase: Boolean;
    IntValue: Int64;
    SetCtor: Boolean;
    Text: TSemaTextKind;
  end;

  { An argument as the conversion ranking reads it (ConvRank): its facts
    and its conversion kind (ConvArgKindOf, a pointer's by the typer); an
    integer constant expression folded to its value (IntConst), as dcc
    ranks one by value.
    Read once per argument of a call, not per candidate. }
  TSemaArgConv = record
    Kind: TSemaConvKind;
    Facts: TSemaOpFacts;
    // Facts.IntConst of a constant TYPED by a cast (`Byte(5)`, sckTyped):
    // its own type is its exact match, the rest ranked by its value.
    TypedConst: Boolean;
    // A string or character argument that names a true constant: a PChar
    // takes it as it takes a literal (n7), though its facts may not say
    // so (`sLineBreak`, its value under $IFDEFs): ArgCatRejects is no rule
    // for it.
    StrConstName: Boolean;
    // A value of an integer SUBRANGE type (`1..10`; SubrangeArgConv): ranked
    // by its range SubLo..SubHi as a constant is by its value - Kind is the
    // narrowest integer holding the range.
    SubRange: Boolean;
    SubLo, SubHi: Int64;
    // An integer operator whose anonymous subrange (OpRangeConv) ranks
    // otherwise than its type: no type is its exact match, Kind / SubRange
    // say how it ranks (`B + B`, typed Integer, takes F(Cardinal) over
    // F(Int64) and is no exact match for F(Integer)'s neighbours' sake).
    OpRange: Boolean;
    // `@S[I]` of a string under {$T+} (4.8, 6.3.1): a PChar / PAnsiChar
    // value that takes its string kind over its own pointer type.
    StrElemAddr: Boolean;
    // An element of a PAnsiChar (`PA[0]`), of a `string[N]` (`S20[1]`) or of
    // a code-page AnsiString other than UTF8String (`Cy[1]`) - an AnsiChar
    // that dcc ranks below the Ansi strings for an AnsiChar parameter, above
    // ShortString (7.2.1; not `A[1]`, `SS[1]`, `U8[1]`, `PA^`).
    AnsiElem: Boolean;
  end;
  PSemaArgConv = ^TSemaArgConv;

  { What dcc compares two candidates of an overloaded call by (6.3.1, the
    candidates' arguments): per argument the conversion's CLASS (ConvClass)
    and, within one class, its place (Sub: the argument's score on the
    candidate's scale, higher better). Cls -1: a conversion the classes are
    not measured for - CompareArgCodes then leaves the pair to the sum of the
    scores. Measured False: the candidate's arguments were not all read (an
    open array, an argument list of a comparison, more than 16 arguments). }
  TSemaArgCode = record
    Cls: Integer;
    Sub: Integer;
  end;
  TSemaArgCodes = record
    Count: Integer;
    Measured: Boolean;
    Codes: array[0..15] of TSemaArgCode;
  end;

  { The nodes below an integer operator argument or operand, its operators
    and leaves (OpRangeLeaves), each leaf's range once its typer has read it
    (SetOpRangeLeaf) - what OpRangeOf computes dcc's anonymous subrange of
    the operator from. At most 16 nodes; a larger tree is not read. }
  TSemaOpRangeLeaves = record
    Count: Integer;
    Nodes: array[0..15] of Integer;
    IsOp, Known: array[0..15] of Boolean;
    Lo, Hi: array[0..15] of Int64;
  end;

  { What Ord, Pred / Succ and Low / High read of an ordinal argument
    (4.11.4; OrdAnswer, OrdStepAnswer). Builtin: the NameLower of the
    builtin it is stored as (aliases and distinct `type X` of a number
    chased), '' for an enumeration or subrange of its own; Rank that
    builtin's NumRank. IsConst: a constant expression dcc folds
    (ConstExprKind) - Ord / Hi / Lo / Swap of one is Integer. HasRange:
    Lo..Hi is the ordinal range of the enumeration or subrange type. }
  TSemaOrdFacts = record
    Cat: TSemaTypeCat;
    Builtin: string;
    Rank: Byte;
    IsConst, HasRange: Boolean;
    Lo, Hi: Int64;
  end;

  { The ordinal value a NAME node of the tree stands for - an enumeration
    value, a true constant, True / False - for OrdinalNodeValue; each typer
    supplies its own binding lookup. ADepth guards a cycle of constants. }
  TSemaOrdNameValue = reference to function(ANode, ADepth: Integer;
    out AValue: Int64): Boolean;

  { How dcc reads a constant expression (B.10, 3.2.1; dcc64 37.0, PasTree
    local/const-intrinsics-2026-11) - ConstExprKind's answer.
    - sckNone: not one - `const X = <it>` is E2026: a variable, a typed
      constant, `@X`, an inline `if`, Copy, Assigned, `Length(S)`.
    - sckValue: folded, and read by its VALUE as a literal is: an overload
      takes the narrowest parameter holding it (`FI(Low(Byte))` the ShortInt
      one), a `[...]` element ranks below `array of const` (6.3.1).
    - sckTyped: folded, but its outermost operation names a type and it is a
      value of that type there: a typecast (`Integer(5)`, `Byte(300)`,
      `Pointer(nil)`), Default(T), Ptr(X), `nil`, and a true constant whose
      value is one - `J([Integer(5)])` takes `TArray<Integer>` over `array
      of const`, `FI(Byte(300))` the Byte overload.
    Ord, Hi, Lo and Swap of either folded kind are Integer (4.11.4) - but
    mix with another operand by a row of their own (FoldedCallOpFacts). }
  TSemaConstKind = (sckNone, sckValue, sckTyped);

  { What ConstExprKind reads of one node, from the typer that asks. Role:
    scrConst a true constant or an enumeration value (Typed: its value is
    sckTyped); scrType a type name; scrIntrinsic a seeded intrinsic routine,
    Intrinsic its NameLower; scrValue anything else with a value - a
    variable, a typed constant, a parameter, an expression; scrOther what the
    typer cannot tell. The type of the value, or the type named: Cat its
    category; RunTime a long string or a dynamic array, whose High and Length
    are run-time values; OpenArray an open-array parameter (SizeOf too);
    StaticArray a static array, whose Length is a constant. Rank and
    Unsigned: for an integer type name, the builtin it is stored as
    (TSemaOpFacts) - a typecast cuts a value to it (FoldedIntValue). }
  TSemaConstRole = (scrOther, scrConst, scrType, scrIntrinsic, scrValue);
  TSemaConstFacts = record
    Role: TSemaConstRole;
    Intrinsic: string;
    Cat: TSemaTypeCat;
    Typed, RunTime, OpenArray, StaticArray: Boolean;
    Rank: Byte;
    Unsigned: Boolean;
  end;
  TSemaConstFactsFunc = reference to function(ANode, ADepth: Integer):
    TSemaConstFacts;

  { What FoldedCallOpFacts reads of an intrinsic's argument AArg, from the
    typer that asks: Ord's facts of its type read as a value (IsConst False)
    and that type's operator facts (no node). }
  TSemaArgFactsProc = reference to procedure(AArg: Integer;
    out AOrd: TSemaOrdFacts; out AOp: TSemaOpFacts);

  // The type, as one of THIS model's symbols, of an ident the model itself no
  // longer binds (its binding lives in ExtRefMap) - NIL_SYM when it cannot be
  // named in this model's terms. Supplied by the project for recheck mode.
  TSemaExtTypeFunc = reference to function(ANode: Integer): Integer;
  // Did the project's with pass type every target of with statement AWith?
  TSemaWithTypedFunc = reference to function(AWith: Integer): Boolean;

  { The three procedural kinds (6.6.1): a plain procedural type (a routine's
    address), a method pointer (`of object`), a `reference to` type. A
    routine designator is plain or a method by where it is declared
    (RoutineProcKind); pkUnknown where that cannot be read (a demoted
    model's `static`), which never rejects. }
  TSemaProcKind = (pkPlain, pkMethod, pkReference, pkUnknown);

  { A procedural value's conversion to a procedural parameter, or the call
    a parameterless function's name makes (6.3.1, 6.6.1, 17.1.1;
    local/type-conv-2026-11/n5), best first:
    - pcResultExact: the CALLED result of a procedural variable of a
      parameterless function type is of the parameter's type - below the
      variable's own type (an identical match), above the rest (a TF0 =
      function: Integer variable takes F(TF0) over F(Integer) over
      F(TRF0));
    - pcSameSig: a plain or method type of the same signature, not the
      value's own type - a routine for any of them (all tie: G1 for TP1 /
      `type TP1` is E2251), a variable for a distinct type of its signature
      (a TP1 for `type TP1`);
    - pcToReference: a `reference to` type of the same signature (every one
      ties: TR1 / TProc<Integer>);
    - pcRefCopy: another `reference to` type of the signature for a
      `reference to` value - an assignment takes it, an overload set never
      (E2250, alone too); scored as a conversion below the rest so that a
      lone non-overloaded parameter keeps its call.
    Each ranks above every built-in conversion of a parameterless function's
    called result (ProcConvRank): a TF0 routine's name takes F(TF0) and
    F(TRF0) over F(Int64), F(Byte), F(Double), F(Variant). }
  TSemaProcConv = (pcResultExact, pcSameSig, pcToReference, pcRefCopy);

  { A procedural signature (6.6.1) as TSemaConvView.ProcSigsMeet compares
    two: the model it is read in (Mid; 0 for the unit typer's), its
    parameter symbols there in order, the frame their types close over
    (Inst), whether it is a function and its result (XNil unbound), its
    kind and calling convention (DirectiveConvOf; -1 unread). Read off an
    nkProcType (ProcTypeSig) or a routine (RoutineSigX, RoutineSigSym). }
  TPasProcSig = record
    Mid, Inst, Conv: Integer;
    Params: TArray<Integer>;
    IsFunc: Boolean;
    ResultX: TSemaXType;
    Kind: TSemaProcKind;
  end;

  { One user conversion a record declares, as TSemaConvView.UserConv reads
    it: a `class operator Implicit` - Single its one parameter (an operator
    of another arity converts nothing), Q its parameter's type and R its
    result's, both in the record's frame (XNil where not read). }
  TSemaImplicitOp = record
    Single: Boolean;
    Q, R: TSemaXType;
  end;

  { THE conversion and ranking rules - an assignment's (2.6.1, 5.1.1) and an
    overload argument's (6.3.1) - in ONE implementation, over a view of the
    types (type-conversion migration step 4). The rules (the methods below
    the facts) read a type only through the facts, which each pass supplies
    its own way: the project across every model (TPasSemaProject's view -
    its X functions: XConvX, XRefConvX, UserConvX, ArgFitCanonX delegate
    here), the unit typer over its one model's symbols, a handle being
    XPlain(0, Sym) (TPasSemaTyper: ScoreArgRanked, Assignable, ProcArgSym
    delegate here). A fact a view cannot read - a type of another
    unit seen from one unit, an ancestry leaving it - is "not known" (an
    invalid handle, tcUnknown, xdUnknown, -1 for a depth), which the rules
    answer with scMaybe / no evidence, never with a rejection.
    The unit typer is no project: it runs inside TPasSemaResolver.Run, per
    unit and in parallel, before any cross-unit binding exists, and with no
    project at all for a standalone analysis (a completion buffer, the
    one-unit suites) - so it cannot ask TPasSemaProject itself, and asks the
    same rules through its own facts instead. }
  TSemaConvView = class abstract
  protected
    FPlatform: TPasPlatform;
    FWideExt: Boolean;   // Extended is wider than Double (ConvRank)
  public
    // ---- the facts: each view's own reading ----
    // The model a handle's symbol lives in.
    function Model(const AX: TSemaXType): TPasSemaModel; virtual; abstract;
    // AX after its weak aliases (CanonTypeX): a distinct `type X` stays.
    function Canon(const AX: TSemaXType): TSemaXType; virtual; abstract;
    function Cat(const AX: TSemaXType): TSemaTypeCat; virtual; abstract;
    // Does AX mention an open generic parameter (OpenX)?
    function Open(const AX: TSemaXType): Boolean; virtual; abstract;
    // Is AX declared inside a generic type (NestedInGenericX)?
    function NestedInGeneric(const AX: TSemaXType): Boolean; virtual; abstract;
    function IsDynArray(const AX: TSemaXType): Boolean; virtual; abstract;
    function IsStaticArray(const AX: TSemaXType): Boolean; virtual; abstract;
    // An array type's element type, XNil when not read.
    function ArrayElem(const AX: TSemaXType): TSemaXType; virtual; abstract;
    // The untyped Pointer, a distinct `type Pointer` too.
    function IsUntypedPointer(const AX: TSemaXType): Boolean; virtual; abstract;
    // A typed pointer type's base type, XNil when not read.
    function Pointee(const AX: TSemaXType): TSemaXType; virtual; abstract;
    // The operator facts of a VARIABLE of type AX (no node).
    function TypeOpFacts(const AX: TSemaXType): TSemaOpFacts; virtual; abstract;
    // A variable of type AX as the conversion ranking reads it (ArgConvX
    // with no node).
    function VarConv(const AX: TSemaXType): TSemaArgConv; virtual; abstract;
    // The class a `class of` type names, XNil when not read.
    function ClassRefTarget(const AX: TSemaXType): TSemaXType; virtual; abstract;
    // Is ADesc ABase or a descendant of it - ADist the hops (XDescentDistX)?
    function DescentDist(const ADesc, ABase: TSemaXType;
      out ADist: Integer): TPasDescent; virtual; abstract;
    // Does the class AClass, or an ancestor, LIST the interface (or
    // `reference to` type) AIntf (XImplementsX)?
    function Implements(const AClass, AIntf: TSemaXType): TPasDescent;
      virtual; abstract;
    // The depth of a class below TObject / an interface below IInterface
    // (XHeritageDepthX); AWhole False when the walk could not reach the root.
    function HeritageDepth(const AX: TSemaXType; out AWhole: Boolean): Integer;
      virtual; abstract;
    // The enumeration an enumeration or its subrange is of (EnumHostX).
    function EnumHost(const AX: TSemaXType): TSemaXType; virtual; abstract;
    // A set type's base (SetBaseX).
    function SetBase(const AX: TSemaXType; out ABase: TSemaSetBase;
      out AHost, AExact: TSemaXType): Boolean; virtual; abstract;
    // The signature of the procedural type AX (ProcTypeSigX).
    function ProcTypeSig(const AX: TSemaXType; out ASig: TPasProcSig): Boolean;
      virtual; abstract;
    // Is the procedural type AX a `reference to` one, for nil's rank: 1
    // yes, 0 another procedural type, -1 not read.
    function ReferenceProc(const AX: TSemaXType): Integer; virtual; abstract;
    // The declared type of the parameter AParam of ASig, in its frame.
    function ParamType(const ASig: TPasProcSig; AParam: Integer): TSemaXType;
      virtual; abstract;
    // The record AOwner's `class operator Implicit`s, in declaration order:
    // the next after AIter (start at -1), False past the last.
    function NextImplicit(const AOwner: TSemaXType; var AIter: Integer;
      out AOp: TSemaImplicitOp): Boolean; virtual; abstract;
    // System's TGUID as seen from AFrom's unit: 1 with it in AGuid, -1 none,
    // 0 not known here.
    function GuidType(const AFrom: TSemaXType; out AGuid: TSemaXType): Integer;
      virtual; abstract;
    function IsGuidType(const AX: TSemaXType): Boolean; virtual; abstract;
    // The range ALo..AHi of an ordinal SUBRANGE type AX (`1..10`, `e1..e2`
    // by ordinal), after aliases; False for a builtin, an enumeration or a
    // bound not read (OrdFactsX).
    function OrdRange(const AX: TSemaXType; out ALo, AHi: Int64): Boolean;
      virtual; abstract;
    // What a rank of the reference conversion AConv is lowered by here (0
    // in the project): the unit typer's - see its view.
    function RefRankShift(AConv: TSemaRefConv): Integer; virtual;

    // ---- read off the facts, alike for both ----
    // The same type (XSameType): one symbol, or two seeds of one builtin
    // alias group (PasBuiltinCanonSym), in one frame.
    function Same(const A, B: TSemaXType): Boolean;
    // An array type written inline in a variable's or field's declaration
    // (TPasSemaResolver.DeclareAnonValueType) - a type of its own (8.1.1).
    function AnonArray(const AX: TSemaXType): Boolean;
    // A PChar / PAnsiChar (ConvPtrKindX), a parameter's conversion kind
    // (ParConvKindX).
    function PtrConvKind(const AX: TSemaXType): TSemaConvKind;
    function ParConvKind(const AX: TSemaXType): TSemaConvKind;
    // A parameter's category for the rejections.
    function ParCat(const APar, ACanonPar: TSemaXType): TSemaTypeCat;
    // An argument of the subrange type AX that has no conversion kind: an
    // integer one ranked by its range (SubrangeArgConv), a character one as
    // a Char (lane-d Set D: `'a'..'z'` takes the Char row's strings and no
    // AnsiChar).
    procedure SubrangeConv(const AX: TSemaXType; var AConv: TSemaArgConv);
    // How general an array's element type is for `[]` between two arrays
    // (CtorEmptyFit): 0 .. 15, the wider integer, real, string kind, the
    // nearer ancestor class or interface higher; 0 for the rest.
    function EmptyCtorGenerality(const AElem: TSemaXType): Integer;
    // A `var` ShortString parameter is an OPEN string ({$P+}, the default;
    // 6.2.2): it takes a variable of any short string type - `string[10]`
    // above every conversion, a ShortString itself below the value, `const`
    // and `out` ShortString candidates, which take it exactly (lane-d Set S:
    // `var X: ShortString` beside `X: ShortString` compiles). True with
    // the fit (1) and its rank in AFit / ARank when the rule applies; an
    // `out` one is no open string (a string[10] does not reach it), nor one
    // declared under {$P-} (AFixed: the parameter's sfFixedString - a
    // `string[10]` then takes `const S: string` over it; spec 1.3.1).
    function OpenStringFit(const ACanonPar, ACanonArg: TSemaXType;
      AFixed: Boolean; var AFit, ARank: Integer): Boolean;

    // ---- the rules ----
    { The one conversion test (XConvX delegates) - see XConvX's header in
      PasTree.Sema.Project. AUser False: a user conversion's built-in legs
      (no user conversion, no assignment-only conversion). }
    function ConvCore(const ADst, ASrc: TSemaXType; AUser: Boolean): TSemaConv;
    function Conv(const ADst, ASrc: TSemaXType): TSemaConv;
    // XConvDistX: how far an implicit conversion of a value of ASrc lands
    // from ADst's own type, 0 nearest - see ConvDistance's header.
    function ConvDistance(const ADst, ASrc: TSemaXType): Integer;
    // XRefConvX: a reference conversion's rank - see TSemaRefConv.
    function RefConv(const ADst, ASrc: TSemaXType; D, S: TSemaTypeCat;
      out ARank, AUserRank: Integer; ATypedAddr: Boolean = False): Integer;
    // UserConvX: a conversion through a record's `class operator Implicit`.
    function UserConv(const ADst, ASrc: TSemaXType; AConv: PSemaArgConv;
      out ARank: Integer; out AOps: Boolean): TSemaConv;
    // Arrays (ArrayArgFit's inputs): one type, and the fit of two.
    function ArrayIdentity(const ACanonPar, ACanonArg: TSemaXType;
      APDyn, AADyn: Boolean): Integer;
    function ArrayConv(const ACanonPar, ACanonArg: TSemaXType;
      AParCat, AArgCat: TSemaTypeCat; out ARank: Integer): Integer;
    // Two set types meet (SetsMeet over SetBase).
    function SetsMeetT(const ADst, ASrc: TSemaXType): Boolean;
    // TypedPointersMeetX, AddrArgFitX: typed pointers, `@X` under $T+.
    function TypedPointersMeet(const ADst, ASrc: TSemaXType;
      ATypedAddr: Boolean): Integer;
    function AddrArgFit(const ACanonPar, APointee: TSemaXType;
      ARoutine: Boolean; out ARank: Integer): Integer;
    // ProcSigsMeetX, ProcSigFitX: procedural signatures.
    function ProcSigsMeet(const A, B: TPasProcSig): Boolean;
    function ProcSigFit(const ADst, ASrc: TPasProcSig;
      out ARank: Integer): Integer;
    // The set type AQ a `[...]` reaches the record ARec through - its first
    // `class operator Implicit` from a set type: 1, -1 none (no `[...]`
    // reaches the record), 0 an operator's type not read here. The argument
    // layer asks the set's fit of the elements (SetCtorFitX, SetCtorScore);
    // a fit ranks CCtorUserRank (lane-d Set B).
    function SetCtorRecordOp(const ARec: TSemaXType;
      out AQ: TSemaXType): Integer;
    // ArgFitCanonX: an argument's type against a parameter's - see its
    // header in PasTree.Sema.Project.
    function ArgFitCanon(const AArgX, AParX, ACanonArgX,
      ACanonParX: TSemaXType; const ATree: TPasTree; ACore: Integer;
      AProcDesig, AClassRef: Boolean; AConv: PSemaArgConv;
      out ARank: Integer): Integer;
    property Platform: TPasPlatform read FPlatform;
    property WideExt: Boolean read FWideExt;
  end;

  TPasSemaTyper = class
  private
    M: TPasSemaModel;
    T: TPasTree;
    // Only ONE rule needs it: a 64-bit ordinal `set of` base is E2001 while a
    // 32-bit one is E2028, and `NativeInt` is whichever the target says
    // (dcc32 E2028, dcc64 E2001 for the same source).
    FPlatform: TPasPlatform;
    Int, Ext, Str, Chr, Bool, Ptr, Nul: Integer;   // cached builtin type syms
    // The rest of what the intrinsic result rules (IntrinsicResult) name.
    I64, NInt, AStr, SStr: Integer;
    // What the operator facts (OpFacts) and the intrinsic rules compare a
    // canonical builtin with - ids, not names (audit A4-14).
    NUInt, Cur, Comp, Card, LWord, AChr, WChr, UStr: Integer;
    Byt, ShInt, Wrd, SmInt, U64, WStr: Integer;
    FIs64: Boolean;   // the target's pointer width, read once (audit C2-15)
    FWideExt: Boolean;   // Extended is wider than Double (ConvRank)
    // The one conversion rule set over this unit's symbols (a
    // TPasUnitConvView, made by Prepare): the scorers and Assignable ask it.
    FConv: TSemaConvView;
    // The class ScoreArgRanked found for the argument it scored last
    // (ConvClass, -1 none) and the classes of the candidate ScoreArgs scored
    // last: what SelectOverload compares two candidates by (CompareArgCodes).
    FArgCls: Integer;
    FCandCodes: TSemaArgCodes;
    // What ConstFacts, OrdNameValue and ArgFacts answer: one closure each
    // per typer, made on first use. They capture Self alone, so one serves
    // every call - a new one per call was a heap object each time. A typer
    // works on one thread, and its closures are not kept past it.
    FConstFacts: TSemaConstFactsFunc;
    FOrdNameValue: TSemaOrdNameValue;
    FArgFacts: TSemaArgFactsProc;
    function MakeConstFacts: TSemaConstFactsFunc;
    function MakeOrdNameValue: TSemaOrdNameValue;
    function MakeArgFacts: TSemaArgFactsProc;
    function Kind(N: Integer): TPasNodeKind; inline;
    function Child(N: Integer): Integer; inline;
    function Sib(N: Integer): Integer; inline;
    function Txt(N: Integer): string; inline;
    function OpKind(N: Integer): TPasTokenKind;
    function CatOf(ASym: Integer): TSemaTypeCat;
    function RankOf(ASym: Integer): Byte;
    function Head(N: Integer): Integer;
    function TypeDefNode(ASym: Integer): Integer;
    function CatOfSubrangeBound(ALo: Integer): TSemaTypeCat;
    function CatFromNode(ADef: Integer): TSemaTypeCat;
    procedure CategorizeTypes;
    function CatOfTypeNode(ANode: Integer): TSemaTypeCat;
    procedure CheckOrdinalTypePositions;
    procedure CheckConditionTypes;
    function OrdLiteral(ANode: Integer; out AValue: Int64): Boolean;
    procedure CheckSetCardinality;
    function StorageBase(ASym: Integer): Integer;
    function OpFacts(ASym, ANode: Integer): TSemaOpFacts;
    function TrueConstInit(ASym: Integer): Integer;
    function TrueConstType(ASym: Integer): Integer;
    function ConstOperandValue(ANode: Integer; out AValue: Int64;
      out AFolded: Boolean): Boolean;
    function ArgFacts: TSemaArgFactsProc;
    function OpSym(AAns: TSemaOpAnswer; ALeft, ARight: Integer;
      AKeepOwn: Boolean): Integer;
    function TypeOfIdent(N: Integer): Integer;
    function InheritedOverloadHead(N, ASym: Integer): Boolean;
    function InlineIfResult(N: Integer): Integer;
    function BinaryResult(N: Integer): Integer;
    function UnaryResult(N: Integer): Integer;
    function IntLitType(ALit: Integer; ANegated: Boolean): Integer;
    function CallResult(N: Integer): Integer;
    function ProcTypeResult(ASym: Integer): Integer;
    function IntrinsicResult(ACall, AHead: Integer): Integer;
    function WidenOrdinal(ASym: Integer): Integer;
    function OrdNameValue: TSemaOrdNameValue;
    function ConstFacts: TSemaConstFactsFunc;
    function IsConstArg(ANode: Integer): Boolean;
    function IsConstExpr(ANode: Integer): Boolean;
    function OrdFacts(ANode, ASym: Integer): TSemaOrdFacts;
    function OrdStep(ASym: Integer): Integer;
    function ArrayDefOf(ASym: Integer): Integer;
    function IsDynArrayDef(ADef: Integer): Boolean;
    function ArrayBoundType(ADef: Integer): Integer;
    function ParamsOf(AScope: Integer): TArray<Integer>;
    function ArgListTruncated(ACall: Integer): Boolean;
    function WeakAliasEnd(ASym: Integer): Integer;
    function IsProcDesignator(N: Integer): Boolean;
    function ClassRefTarget(ASym: Integer): Integer;
    function IsValuePos(N: Integer): Boolean;
    function ScoreArgs(ACall: Integer; const AParams: TArray<Integer>): Integer;
    { One argument against the parameter AParam: AArg its node, or NIL_NODE
      for a comparison an nkAmbiguous stands for (no node shape to read);
      AAt its type. A fit on the doubled scale of CtorElemFit - 6 a
      one-character literal for a Char parameter, 4 exact, 2 assignable, 0
      no evidence, a `[...]`'s odd steps between - times CConvScale, plus
      a conversion's rank (ConvRank, ScoreArgRanked); -1 rejected. }
    function ScoreArg(AArg, AAt, AParam: Integer): Integer;
    // An argument against an UNTYPED parameter (ParamIsUntyped): its
    // UntypedParamRank on the candidates' scale, 0 for no evidence.
    function UntypedArgScore(AArg, AAt: Integer): Integer;
    // An integer operator argument ANode ranks by dcc's anonymous subrange
    // of it (OpRangeConv), its operands read by this unit's types.
    procedure OpRangeArg(ANode: Integer; var AArg: TSemaArgConv);
    // An operator operand ANode beside a Cardinal (OpNonNegAsked): AF.NonNeg
    // when its anonymous subrange cannot be negative.
    procedure OpNonNeg(ANode: Integer; AOp: TPasTokenKind; var AF: TSemaOpFacts);
    // The ranges of an operator's operands (OpRangeLeaves' list), read by
    // this unit's types as ScoreArgRanked reads an argument.
    procedure FillOpRange(var ALeaves: TSemaOpRangeLeaves);
    // ScoreArg's rule against the type APt, on ArgFitCanonX's scale (3 a
    // one-character literal for a Char, 2 exact, 1 assignable, 0 no
    // evidence, -1 out), with the rank (ConvRank) of a conversion fit (1)
    // in ARank, 0 for any other fit: the argument's shape read here (a type
    // name, a routine's name, `@X`, its conversion facts), the types by the
    // one rule set (FConv.ArgFitCanon); a `[...]`'s element is scored by it
    // too (CtorScore). ARanked False: no ranking (a `var` / `out`
    // parameter, ParamIsByRef) - the fit alone.
    function ScoreArgRanked(AArg, AAt, APt: Integer; ARanked: Boolean;
      out ARank: Integer): Integer;
    // One heritage hop of the class or interface ASym of this unit: 1 with
    // its parent in AParent, 0 at one with no heritage clause (the parent
    // is the implicit root, which no unit but System declares), -1 at a
    // link this unit cannot follow (a type of another unit, none bound).
    function HeritageHop(ASym: Integer; out AParent: Integer): Integer;
    { The base type of the pointer type APtr declared in this unit (`^T`,
      through weak aliases; PasBuiltinCanonSym), NIL_SYM when it is no such
      type or the base is not bound here (a PChar: compiler-provided). }
    function PointeeSym(APtr: Integer): Integer;
    { Procedural types on this unit's symbols - the facts of TPasSemaProject's
      ProcTypeSigX, RoutineSigX: the nkProcType a type of this unit is
      (through weak aliases and distinct copies), the signature of one or of
      a routine (Mid 0; a type this unit does not bind is XNil, which meets
      anything). ProcArgSym is CrossType's ProcArgScore: a routine's name or
      a procedural value against APt, True with the fit (1 or -1) and rank
      when the rule decides. }
    function ProcTypeDefOf(ASym: Integer): Integer;
    function ProcTypeSigSym(ASym: Integer; out ASig: TPasProcSig): Boolean;
    function RoutineSigSym(ASym: Integer; out ASig: TPasProcSig): Boolean;
    function ProcArgSym(ACore, AAt, APt: Integer; AParCat: TSemaTypeCat;
      out AFit, ARank: Integer): Boolean;
    // The conversion kind of a parameter of type ASym (ConvKindOf; PChar /
    // PAnsiChar by name), or of an argument of that type, node ANode
    // (ConvArgKindOf, with its facts in AFacts).
    function ConvKindSym(ASym, ANode: Integer; AArgSide: Boolean;
      out AFacts: TSemaOpFacts): TSemaConvKind;
    // Is node N (parentheses peeled) a name or member access this unit binds
    // to a constant (skConst)? FoldConvConst's name shape (IsConstNameX).
    function IsConstName(N: Integer; ATrueOnly: Boolean = False): Boolean;
    // ScoreArg for an open-array parameter - see the implementation.
    function OpenArrayScore(AArg, AAt, ADef: Integer): Integer;
    // The array type ASym's shape (ArrayArgFit's input) - see the
    // implementation.
    procedure ArrayShapeSym(ASym: Integer; out ADyn, AStatic,
      ACharArr: Boolean);
    // Is ASym the untyped Pointer (through weak aliases)?
    function IsPointerSym(ASym: Integer): Boolean;
    // ScoreArg for a `[...]` - see the implementation.
    function CtorScore(ACtor, AElem: Integer;
      ATarget: TSemaCtorTarget): Integer;
    // Sets: a set type's base, a `[...]` for a set, a true constant whose
    // value is one - see the implementation.
    function SetBaseOf(ASym: Integer; out ABase: TSemaSetBase;
      out AHost, AExact: Integer): Boolean;
    function EnumHostOf(ASym: Integer): Integer;
    function SetCtorScore(ACtor, ASet: Integer): Integer;
    function SetConstCtor(N: Integer): Integer;
    // The type symbol an element type node names - see the implementation.
    function ElemTypeSym(ANode: Integer): Integer;
    { The type of the comparison `ALeft < ARight` / `ALeft > ARight` an
      nkAmbiguous stands for: Boolean once both operands are typed. }
    function CompareType(ALeft, ARight: Integer): Integer;

    function SelectOverload(ACall, AHead: Integer): Integer;
    function MemberSym(N: Integer): Integer;
    function MemberResult(N: Integer): Integer;
    procedure Diag(const ACode, AMsg: string; ANode: Integer);
    // Assignment compatibility of two of this unit's types: the one rule
    // set's verdict (FConv.Conv) - scNone alone rejects.
    function Assignable(ADst, ASrc: Integer): Boolean;
    function InterfaceCounterpart(AHead: Integer): Integer;
    function IsTypeNameOperand(N: Integer): Boolean;
    procedure CheckAssign(N: Integer);
    function CharCompatibleSource(N: Integer): Boolean;
    procedure CheckCondition(AStmt: Integer);
    function ExprRoot(N: Integer): Integer;
    function HoldsPastStructName(ARoot: Integer): Boolean;
    function TypeNode(N: Integer): Integer;
    procedure Prepare;
    procedure Run;
  private
    // Set while the walks Diag may withhold for PastStructRecheck run (the
    // TypeNode walk and the condition check - what a recheck re-runs).
    FPastWithhold: Boolean;
    // RECHECK mode (see RecheckWithBodies): the with-body suppression in Diag
    // is off, and an ident this model no longer binds (RefMap cleared by the
    // project's commit, ExtRefMap holding the cross-unit member) is typed
    // through the host's callback instead of read as "unknown".
    FRecheck: Boolean;
    FExtTypeOf: TSemaExtTypeFunc;
    // A recheck's node set: the three whole-tree sweeps visit only these
    // (nil = every node). See RecheckWithBodies.
    FSweepOnly: TArray<Boolean>;
    function SweepKind(AIdx: Integer): TPasNodeKind;
    procedure CheckCountersIn;
  public
    destructor Destroy; override;
    // Shared with the project pass (CheckCalls): one arity rule, one place.
    class function ArityFits(AArgs, AReq, ATot: Integer;
      ATrailing: Boolean): Boolean; static;
    class procedure Check(AModel: TPasSemaModel;
      APlatform: TPasPlatform = pfWin32); static;
    class procedure RecheckWithBodies(AModel: TPasSemaModel;
      APlatform: TPasPlatform; const AExtTypeOf: TSemaExtTypeFunc;
      const ATargetsTyped: TSemaWithTypedFunc = nil); static;
    { A typer over AModel, an analyzed model, for questions asked of it
      afterwards (ArgNodeConv): prepared, not run - it types nothing and
      reports nothing. The caller frees it. }
    class function Over(AModel: TPasSemaModel;
      APlatform: TPasPlatform): TPasSemaTyper; static;
    { The NODE half of an argument's conversion facts over this model's
      nodes, the one TPasSemaProject.ArgConvX reads off a unit of the
      closure: the caller has set AArg.Facts from the argument's TYPE (its
      category, the builtin it is stored as - OpFactsX with no node); this
      adds what the node says - a string or character literal is its own
      kind, an integer constant expression its value (folded, a true
      constant of this model followed), a real literal - then the kind
      (ConvArgKindOf) and the named-string-constant flag. The completion
      engine ranks a buffer's arguments with it (TPasSemaProject.ArgFitX):
      the buffer is no unit of the closure, so ArgConvX cannot read it. }
    procedure ArgNodeConv(ANode: Integer; var AArg: TSemaArgConv);
  end;

{ Overload scoring rules shared by the unit's typer (ScoreArgs) and the
  project's cross-unit selection (ScoreCandidate), so one call scores alike
  whichever pass decides it.

  StrLitUnits: the UTF-16 units of the nkStrLit ANode, counted over EVERY
  visible token of it - the parser joins `#13#10` and `'a'#0` into one node,
  whose NodeText is only the first piece (audit A4-07) - and capped at 2;
  -1 when a piece cannot be read (a multiline string). A caret char is one
  unit, a `#` code above $FFFF two (a surrogate pair).

  IsOneCharLiteralNode: the literal is ONE character: 'x', '''', #65, #$41,
  ^M. dcc gives such a literal the type Char (B.6.1), and it converts to a
  string too. Both passes type every literal `string`, so it scored the
  string overload of `P(C: Char)` / `P(const S: string)` exact and the Char
  one nothing - and dcc picks the Char one. A Char parameter scores it 3,
  above the string's exact 2, which leaves every pair without a Char overload
  as it was (`P(PChar)` / `P(string)` still picks the string one).

  IsCharLiteralExpr: the same constant written through parentheses or as
  both branches of an inline `if` - `('x')`, `if B then 'a' else 'b'` (or
  `^M`): dcc still takes it as a Char (6.3.1, local/probe-b32 P1), where
  both typers read the parenthesis's or the then-branch's `string` (A4-10).

  PeelParens: ANode with its enclosing parentheses taken off.

  IsParenthesizedCtor: the `[...]` ACtor is written in parentheses as an
  argument - `J((['a', 'b']))`. dcc reads it as a set constructor there
  (8.2.2), not an open-array one: it fits no open array, no `array of const`
  and no dynamic array (6.3.1: `J((['a', 'b']))` is E2250, `D(([1, 2]))`
  for `D(const A: TArray<Integer>)` E2010), and beside a set overload the set
  one is taken. The parentheses of a generic call's argument (`G<T>(X)`, an
  nkParen under nkAmbiguous) are the call's own, not the argument's.

  IsResourceStringName: ADecl, a constant's name node, is declared in a
  `resourcestring` section (its nkConstSec has Aux 1). Such a name is no
  constant (3.2.3): `const X = Length(RS)` is E2026 and `Hi(Length(RS))` is
  Word, so ConstExprKind must read it as a string value, not a true constant.

  IsScalarToReference: an argument of a scalar category (integer, float,
  Boolean, Char, string) cannot be passed to a class, interface or
  class-reference parameter at all - not assignable, no conversion - so the
  candidate is rejected rather than scored "assignable". The conservative
  rule allowed every non-scalar destination, and an Integer argument tied
  `F(const A: IFoo)` with `F(A: TId)` (`TId = type Integer`): the first
  declared won, and its sibling's calls were listed as its references. A
  record parameter is not in the rule: a string constant converts to TGUID. }
// The UTF-16 code units of string literal ANode, all of them past ACap 0
// (Length('abc'), 4.11.4); -1 when it cannot be read.
function StrLitUnitsUpTo(const ATree: TPasTree; ANode, ACap: Integer): Integer;
function StrLitUnits(const ATree: TPasTree; ANode: Integer): Integer;
{ The code units of the string literal ANode (nkStrLit, nkCaretChar; B.6)
  appended to AText. AHigh: a `#` escape in #$80..#$FF - an AnsiChar of the
  compiler's code page unless the literal holds a wider character; AWide: an
  escape above #$FF or a quoted character above #$7F. False for a literal
  not read here (a multiline string, a binary or surrogate escape). }
function StrLitText(const ATree: TPasTree; ANode: Integer; var AText: string;
  var AHigh, AWide: Boolean): Boolean;
function IsOneCharLiteralNode(const ATree: TPasTree; ANode: Integer): Boolean;
function IsCharLiteralExpr(const ATree: TPasTree; ANode: Integer): Boolean;
function PeelParens(const ATree: TPasTree; ANode: Integer): Integer;
function IsParenthesizedCtor(const ATree: TPasTree; ACtor: Integer): Boolean;
function IsResourceStringName(const ATree: TPasTree; ADecl: Integer): Boolean;
function IsScalarToReference(ADst, ASrc: TSemaTypeCat): Boolean;

{ The overload-scoring rejections both scorers apply - what makes a candidate
  OUT rather than a weak fit (6.3.1). The two passes had diverged (audit
  A4-08): the project's ScoreCandidate had learned these, the unit's
  ScoreArgs had not, so one call scored differently by which pass decided it.

  ArgShapeRejects - decided at the argument NODE: an anonymous-method
  literal or a procedure designator (ACoreKind nkAnonMethod / AIsProcDesig)
  is a procedural value and nothing else, so a parameter of another category
  rejects it (`Make(1, procedure begin end)` / `Make(1, Noop)` take the
  `reference to procedure` overload over `B: Boolean = False`, probe-b32 P1);
  a `[...]` (nkSetCtor) rejects what IsBracketToScalar names. A generic
  parameter and an unknown category never reject; a Variant rejects the
  procedural values too (n5 Set A: E2250).

  ArgCatRejects - decided on the two categories: IsScalarToReference,
  ScalarEnumMismatch, or an ordinal / float / Char value for an array; a
  number, Boolean, character, string, enumeration value or Variant for a
  pointer, a pointer for any of them (n7: E2250; a PChar for a string, a
  string literal for a PChar and a literal 0 for a pointer are ranked
  before this, so never reach it).

  ArgStructRejects - two types already known NOT to be the same type: two
  records, an array against a record, class or interface, or a number, a
  Boolean, a character, an enumeration value, a class instance, a pointer
  or a set for a record (not an interface: its type name is a TGUID), when
  no side that could convert declares an Implicit operator (AParConv, AArgConv;
  `Explicit` converts nothing implicitly). A string is no such value: a string constant converts to
  TGUID. `TextToFloat(PChar(S), E, fvExtended)` takes the `(Buffer:
  PWideChar; var Value; ValueType: TFloatValue)` overload: the enumeration
  puts `(const S: string; var Value: Extended; const AFormatSettings:
  TFormatSettings)` out (dcc64 37.0, 6.3.1). }
function ArgShapeRejects(ACoreKind: TPasNodeKind; AIsProcDesig: Boolean;
  AParCat: TSemaTypeCat; AParIsGenericParam: Boolean): Boolean;
function ArgCatRejects(AParCat, AArgCat: TSemaTypeCat): Boolean;
function ArgStructRejects(AParCat, AArgCat: TSemaTypeCat;
  AParConv, AArgConv: Boolean): Boolean;
{ Whether ArgStructRejects' answer for these categories can turn on a
  conversion operator at all: when not, it is False whatever AParConv and
  AArgConv say, and the operators need not be looked for - a member search
  per argument of every candidate scored (perf audit 2026-10, C11). }
function ArgStructNeedsConv(AParCat, AArgCat: TSemaTypeCat): Boolean;

{ An argument against an OPEN-ARRAY parameter (6.2.6), which names no type
  of its own: the rule both scorers apply to what each knows of the
  argument (TPasSemaProject.OpenArrFitX, TPasSemaTyper.OpenArrayScore), on
  the overload scores' doubled scale (CtorElemFit). The element type of
  `array of const` is System.TVarRec - it takes what an `array of TVarRec`
  takes. A `[...]` has a rule of its own (CtorElemFit).
  - an ARRAY, static or dynamic, whose element is the parameter's element
    type exactly (AElemFit 1) fits, at 3: below the exact match (4) of a
    parameter of the argument's own type, which a `TArray<string>` argument
    takes over `array of string` in either declaration order, and above
    every conversion of it - Pointer, Variant, a string for a static array
    of Char (`array of Char` over string, n6 Set C). An array of another
    element (AElemFit -1) is out - elements are not converted:
    `TArray<TComponent>` for `array of TObject` and `TArray<string>` for
    `array of const` are E2010, so `string.Join(',', A)` calls
    TStringHelper's `array of string` overload, declared after the `array
    of const` one. AElemFit 0: the element is not known. An array whose
    type is written inline - `var A: array of string`, an open-array
    parameter passed on - is such an array too (AArgCat tcArray), its
    element read off its declaration;
  - one value of the element type (AIsElem) is a one-element array when it
    is a VARIABLE (AIsVar), at 3 - below its own type, above every
    conversion of it: a Byte takes `array of Byte` over Integer, a TObject
    `array of TObject` over Pointer, a string `array of string` over
    Variant, a TBytes `array of TBytes` (n6 Sets B, C). A constant is E2192
    and any other expression E2010: no evidence, as before (`P(1)` beside
    `P(X: Double)` stays Double's);
  - one value of another type is out: a Byte variable for `array of
    Integer`, a TComponent one for `array of TObject`, a string or an
    Integer one for `array of const` (E2010);
  - `nil` is out (E2250, n6 Set A); an argument whose type is not known
    (AArgCat tcUnknown): no evidence.
  dcc64 37.0, 2026-11-02, 2026-11-06 (spec 6.2.6, 6.3.1;
  local/compl-c1c2-2026-11/fc, fd; local/type-conv-2026-11/n6). }
function OpenArrayArgFit(AArgCat: TSemaTypeCat; AIsElem, AIsVar: Boolean;
  AElemFit: Integer): Integer;

{ An ARRAY value against a parameter that is no open array, or a Variant,
  nil or an untyped Pointer against an array parameter - the rule both
  scorers apply (TPasSemaProject.ArgFitCanonX, TPasSemaTyper.ScoreArgRanked)
  on ArgFitCanonX's scale (2 exact, 1 a conversion of rank ARank, 0 no
  evidence, -1 out); -2: not this rule's pair. AParCat / AArgCat the two
  categories; AParDyn / AArgDyn whether the array side is a dynamic array,
  AParStatic / AArgStatic a static one (neither: not read); ACharArr: the
  array side (the argument when it is an array, else the parameter) is a
  static array of a character, which is a string too (4.2.1): it goes to
  a string, then to a typed character pointer (AParCharPtr: PChar,
  PAnsiChar), below the open array of its element, and to no other pointer;
  no other array takes a string (left to the string rules for one of Char);
  AIdentity for two arrays: 1 one type, -1 two types, 0 not known
  (TSemaConvView.ArrayIdentity).
  An array type is nominal (8.1.1): a typed array goes to its own type alone
  among the arrays - a second declaration of the same element, a distinct
  copy, a static array of the same shape, an array of another element are
  each E2250 - and the generic instances of one element (TArray<Integer>,
  `TG<Integer>.TDyn` for `TDyn = array of T`) are one type. A dynamic array
  goes to the untyped Pointer (AParUntypedPtr - to no typed pointer, n7)
  (CArrRankPointer), then Variant (CArrRankVariant), above
  a record's `Implicit` from it; a static one to neither; neither to a class,
  an interface, a class reference, a number, a character or a set (a string
  only from a static array of Char). Variant goes to a dynamic array with
  its narrowing conversions (CArrRankFromVariant), to no static array; nil
  to no static array (to a dynamic one: TSemaConvView.RefConv); an untyped
  Pointer to no array. dcc64 37.0, 2026-11-06 (spec 6.3.1;
  local/type-conv-2026-11/n6 Sets A-C: 2,214 lone calls, 3,764 pair calls,
  223 structural, none answered by the order). }
function ArrayArgFit(AParCat, AArgCat: TSemaTypeCat;
  AParDyn, AParStatic, AArgDyn, AArgStatic, ACharArr, AParCharPtr,
  AParUntypedPtr: Boolean; AIdentity: Integer; out ARank: Integer): Integer;

{ One ELEMENT of a `[...]` against what the brackets are passed to (ATarget:
  an open array, a dynamic array, `array of const`) - the rule both scorers
  apply to what each knows of it (TPasSemaProject.CtorFitX,
  TPasSemaTyper.CtorScore), the brackets fitting as their WORST element
  does: dcc ranks the overloads by that one, however many others fit better
  (`[B, B, B, B, I]` takes `array of Integer` over `array of Byte`), and an
  element out puts the overload out. A range in the brackets makes them a
  set, which no array takes. A score on the candidates' scale (ScaledFit):
  a fit on the DOUBLED scale - an argument's ArgFitCanonX 3 / 2 / 1 / 0 /
  -1 counts 6 / 4 / 2 / 0 / -1 in a candidate's score, the odd steps the
  dynamic array's - and, at fit 1, the CCtor* rank of a conversion:
  - `array of const` takes an element of any type a TVarRec holds at 2,
    just below an exact match - an integer, a Char, a Boolean, a float, a
    string, a pointer, an object, a class reference, an interface, a
    Variant, a dynamic array, `nil` (AElemCat). An enumeration, a record, a
    set and a static array (AStaticArray) are E2150, out; an element of no
    known type, a procedural value and a file give no evidence;
  - an open array of T: AValueFit, the element's score as a VALUE argument
    of T (the scorers' one rule: 2 exact, 3 a one-character literal for
    Char, 1 a conversion of rank AValueRank, 0 no evidence, -1 out). Exact
    is 4; a Char value (ACharValue: a one-character literal, a Char
    variable, constant or cast) fits a Char element best, at 6, and a string
    (UnicodeString) one at 4 (AParChar, AParString: T is Char, string). An
    integer constant a 32-bit or narrower T holds (AConstHeld, CtorConstHeld)
    is level with `array of const`, at 2, ordered by its rank (`[5]` takes
    `array of Byte` over `array of Integer`). A conversion is below `array
    of const`, by kind: a widening one (AValueRank in the lossless tier)
    CCtorOpenWiden plus its raw rank, to Variant (AParVariant)
    CCtorOpenVariant, a narrowing one CCtorOpenNarrow plus its raw rank;
  - a dynamic array of T takes what the open array of T takes, each element
    a step below it: an exact one at 3 (a Char value 5 for Char), above
    `array of const` and below the open array. An exact CONSTANT other than
    a string or a character (AConstant: a number, True, a true constant, an
    enumeration value, a class name, an operator over constants), and an
    integer constant T holds, at CCtorDynConst - below `array of const`,
    above every conversion, and of one rank whatever T (`[1]` for
    TArray<Integer> / TArray<Byte> is E2251). Its conversions have no raw
    rank: CCtorDynWiden, CCtorDynVariant, CCtorDynNarrow.
  A reference conversion (RefConvRank: a descendant for its ancestor, nil or
  a Pointer for a class) and an enumeration's of no rank (AValueRank 0 - a
  subrange's value for the enumeration) count as a widening; a user
  conversion and any other of no rank as a narrowing. `[]` is
  CtorEmptyFit's.
  So `array of T` beats `array of const` when every element is exact for T -
  `string.Join(',', ['a', S])` calls TStringHelper's `array of string`
  overload, declared after the `array of const` one - and loses to it when
  one is not (`[S, I]`, `[1, 'b']`, a Byte for `array of Integer`, an
  AnsiString for `array of string`); `S.Split([','])` takes `array of Char`,
  `S.Split([', '])` and `S.Split([',', 'ab'])` `array of string`; `['a', S]`
  takes `TArray<string>` over `array of const` and `array of string` over
  `TArray<string>`, `[I]` `TArray<Integer>` over `array of const` and
  `[1, 2]` `array of const` over `TArray<Integer>`; `[B]` `array of Int64`
  over TArray<Integer>, `[I64]` TArray<Integer> over `array of Integer`.
  dcc64 37.0, 2026-11-02, 2026-11-06 (spec 6.3.1;
  local/compl-c1c2-2026-11/fd, fe; local/type-conv-2026-11/n4). }
function CtorElemFit(ATarget: TSemaCtorTarget; AElemCat: TSemaTypeCat;
  AStaticArray, ACharValue, AConstant, AParChar, AParString: Boolean;
  AValueFit: Integer; AValueRank: Integer = 0; AConstHeld: Boolean = False;
  AParVariant: Boolean = False): Integer;

{ `[]` passed to ATarget, on the candidates' scale: an open array and
  `array of const` level with a set's `[]` (CCtorSetConst; E2251 between
  any two of them at one level - an ancestor's `Create(const AItems: array
  of TPair<K, V>)` yields to TObjectDictionary's own `Create(Ownerships:
  TDictionaryOwnerships)`, as a tie between class levels goes to the
  derived class), a dynamic array a step below (`[]` takes `array of
  Integer` over TArray<Integer>; beside a set dcc ties). dcc64 37.0
  (local/compl-c1c2-2026-11/fd F16, fe G25; local/type-conv-2026-11/n4,
  n6/dbg od.dpr). Between two open arrays (or two dynamic ones) the more
  GENERAL element wins - AGenerality, TSemaConvView.EmptyCtorGenerality:
  `[]` takes `array of Int64` over `array of Integer` over `array of Byte`,
  an integer over a real, Double over Single, string over WideString over
  PChar over AnsiString over ShortString, TObject over TComponent (lane-d
  Set E: 812 calls, both orders); the most general level with a set's. }
function CtorEmptyFit(ATarget: TSemaCtorTarget;
  AGenerality: Integer = 15): Integer;

{ An element's score as a value argument of T (AFit: 2 exact, 1 a
  conversion, ...) corrected by the open-array rule (6.3.1), for
  CtorElemFit's AValueFit: dcc takes exactly the elements a value argument
  of T takes, so a conversion the ranking refuses (ConvRawRank 0 for the
  element's facts AConv and T's kind AParKind: a Variant, an AnsiChar or a
  PChar for Char, a PChar for an integer, a Variant for PChar, an integer
  constant T cannot hold) is out; an AnsiChar for AnsiString and nil or an
  untyped Pointer (AElemNilPtr) for Pointer (AParPointer) are exact. dcc64
  37.0 (local/compl-c1c2-2026-11/fe G08, G10, G33, G38, G51). }
function CtorValueFit(AFit: Integer; const AConv: TSemaArgConv;
  AParKind: TSemaConvKind; AParPointer, AElemNilPtr, AWideExt: Boolean): Integer;

{ Is the element AArg - an integer constant of no type of its own - one a
  parameter of kind AParKind holds as a constant of its own: an integer of
  32 bits or less whose range holds the value (CtorElemFit's AConstHeld)? }
function CtorConstHeld(const AArg: TSemaArgConv; AParKind: TSemaConvKind;
  AWideExt: Boolean): Boolean;

{ Do two set types meet - can a value of one be passed for the other (2.4.1,
  6.3.1)? Their bases ABase / AOther must be of one category and, for two
  enumerations, of one enumeration (ASameEnum: the caller's reading of the
  enumerations or subranges of one under them); unread (tcUnknown) is not
  "no". `set of 0..5`, `set of 10..20` and `set of Byte` meet, so do `set of
  Char`, `set of AnsiChar` and `set of 'a'..'z'`, `set of TE` and `set of
  e1..e3`; `set of TE` and `set of TF` do not, nor `set of Byte` and `set of
  Char`. Each such pair converts either way, and to the overload ranking
  every one is the same conversion: a set variable takes the overload of its
  own type over any other that meets it, which all tie (dcc64 37.0,
  local/type-conv-2026-11/n4 Sets A-C). }
function SetsMeet(const ABase, AOther: TSemaSetBase; ASameEnum: Boolean): Boolean;

{ One element of a `[...]` passed to a set parameter of base ABase, or one
  bound of a range in it (`[e1..e3]`): AElemCat its category (a
  one-character literal tcChar), ASameEnum for an enumeration whether it is
  the base's enumeration or a subrange of it, AExactType whether its type is
  the base type itself (an AnsiChar for `set of Char`), AConstant whether it
  is a constant dcc folds (a literal, a true constant, an enumeration value,
  True), AHasValue / AValue its ordinal value when read:
  - out (the candidate is): a value of another category or enumeration -
    `[fsBold]` for TShiftState, `[1]` for `set of Char`; an integer constant
    outside 0..255 for an integer base (dcc picks another overload, or reports
    E1012 when there is none);
  - a value of the base type itself (a Byte variable for `set of Byte`, an
    enumeration variable for `set of` it): exact - above `array of const`,
    level with the open and the dynamic array of that type;
  - an integer or character constant the base's range holds, True or an
    enumeration value of the base type itself: a constant - below `array of
    const`, above a dynamic array's exact constant (`[5]` takes `set of Byte`
    over TArray<Byte>, `array of const` over `set of Byte`);
  - a variable of the base's family whose type's range the base holds
    (AWithin: a subrange value for `set of` its enumeration, `set of Byte`
    for a `1..3` variable): a widening conversion;
  - anything else of the base's family - a narrower or wider variable (an
    Integer for `set of Byte`, a Char for `set of Char`, an enumeration for a
    set of a subrange of it), a constant outside the base's range (`[15]` for
    `set of 0..5`), an enumeration value for a set of a subrange of it: a
    narrowing conversion;
  - an element not read: unknown.
  dcc64 37.0, 2026-11-06 (spec 6.3.1; local/type-conv-2026-11/n4 Sets A-D:
  1,242 lone calls, 1,872 + 340 pair calls, none answered by the order). }
function SetCtorElemFit(const ABase: TSemaSetBase; AElemCat: TSemaTypeCat;
  ASameEnum, AExactType, AConstant, AHasValue: Boolean;
  AValue: Int64; AWithin: Boolean = False): TSemaSetElemFit;

{ A `[...]` passed to a set parameter, scored on the overload candidates'
  scale (ScaledFit) from its WORST element's SetCtorElemFit (AWorst; AEmpty
  for `[]`, which every set takes): -1 out, 0 unknown, else as SetCtorElemFit
  places it against the arrays' CtorElemFit - an exact one at 3 (the dynamic
  array's step), a constant and `[]` at 1 + CCtorSetConst, a widening at 1 +
  CCtorSetWiden - below an open array's widening, above a dynamic one's - a
  narrowing at 1 + CCtorSetNarrow, below a dynamic array's narrowing and
  above an open one's (`[ES]` takes `array of TE` over TSE over TArray<TE>,
  `[I]` TArray<Byte> over `set of Byte` over `array of Byte`).
  dcc ranks a `[...]` the same for every set it fits, so two sets of one
  family tie (E2251) whatever their bases' widths: `[B]` for `set of Byte` /
  `set of 0..5` is ambiguous though the one ranks above TArray<Integer> and
  the other below it - an order no single score keeps, and code that
  compiles never asks it. }
function SetCtorFit(AWorst: TSemaSetElemFit; AEmpty: Boolean): Integer;

{ The conversion kind of a value or a parameter of the facts AF
  (TSemaConvKind): an integer by its rank and sign, a real (a Currency or
  Comp one by name), Variant, a string or character kind by AF.Text.
  cnkNone for anything else - a pointer included, whose PChar / PAnsiChar
  kind only the typer can tell (it reads the type's name). }
function ConvKindOf(const AF: TSemaOpFacts): TSemaConvKind;

{ The conversion kind of an ARGUMENT of the facts AF: a string literal and a
  one-character literal are kinds of their own (cnkStrLit, cnkCharLit), a
  real literal is an Extended - but a true constant dcc64 reads as Currency
  (AF.CurrNamed: `const K = 1.5`, a value that fits Currency) is a Currency;
  the rest is ConvKindOf. An integer constant is ranked by its value
  (ConvRank reads AF.IntConst). }
function ConvArgKindOf(const AF: TSemaOpFacts): TSemaConvKind;

{ How well the argument AArg (TSemaArgConv: its kind and facts)
  converts to a parameter of kind AParKind, in dcc's overload ranking of
  numbers, Variant and strings: above 0 the conversion's rank, a higher one
  preferred; 0 the parameter does not take the argument; -1 the ranking
  does not apply (a kind is cnkNone). AWideExt: Extended is wider than
  Double on the target (10 or 16 bytes; TPasPlatformInfo.ExtendedBytes).
  ConvRawRank is the rank as measured (below 32); ConvRank puts it in its
  tier - CRankLossless or CRankLossy plus the raw rank, by the argument's
  ConvThreshold - the scale a user conversion (UserConvRank) sits on too.

  The table is dcc's, measured, not derived from a principle (spec 6.3.1):
  every pair of the 14 numeric types and of the 11 string kinds, each
  declaration order, against variables, literals, constants, typecasts and
  expressions - no choice depended on the order, and each argument's
  choices form one ranking. In short, for a variable of an integer type of
  32 bits or less: its own type, the integers that hold it and the 64-bit
  ones by width (signed first), Single = Currency = Comp, Double, Extended,
  Variant, then the narrower integers (widest first, unsigned first); of a
  64-bit one: its own, Comp, Variant, Extended / Currency, Double, Single,
  the narrower integers. A real goes to the wider reals, Variant, the
  narrower ones; Currency and Comp stand beside the reals unordered. A
  Unicode string goes string > WideString > Variant > the Ansi kinds >
  ShortString, an Ansi one to its own kinds first; a string literal takes
  PChar after WideString and PAnsiChar after Variant, a one-character one
  Char first and AnsiChar = PChar after WideString. Two character
  variables never convert (Char / AnsiChar), PChar goes to no Variant.

  An integer CONSTANT (AArg.Facts.IntConst: a literal, a true constant, a
  constant expression dcc folds) has no type of its own here: the integers holding its value
  in the order ShortInt, Byte, SmallInt, Word, Integer, Cardinal, Int64,
  UInt64; then the reals and Variant as for a 32-bit or a 64-bit variable
  by the value's size; then the integers that do not hold it (widest
  first) - `F(5)` takes F(Byte) over F(Integer), `F(300)` F(Word) over
  F(Byte), `F(5000000000)` F(Int64) over F(Double). A constant TYPED by a
  cast (AArg.TypedConst) is its type's exact match, then the other
  integers by its value, then the reals and Variant by the size of its
  type: `Int64(5)` takes Int64, ShortInt, ..., Cardinal, UInt64, Comp,
  Variant. dcc64 / dcc32 37.0, 2026-11-05 (local/type-conv-2026-11/n1). }
function ConvRank(const AArg: TSemaArgConv; AParKind: TSemaConvKind;
  AWideExt: Boolean): Integer;
function ConvRawRank(const AArg: TSemaArgConv; AParKind: TSemaConvKind;
  AWideExt: Boolean): Integer;

{ An integer SUBRANGE value (6.3.1, local/type-conv-2026-11/lane-d Sets D,
  P): a variable of `1..10`, `-5..5`, `0..1000` has no conversion kind of
  its own and ranks by its RANGE as a constant ranks by its value
  (IntConstRank): the integers holding the whole range in the order
  ShortInt, Byte, SmallInt, Word, Integer, Cardinal, Int64, UInt64 (UInt64
  holds whatever Int64 holds, as for a signed variable), the reals and
  Variant, then the integers not holding it, widest first - `-5..5` takes
  Cardinal over Word over Byte, all below a record's Implicit. Marks AConv
  (an integer argument of no kind) so and gives it the narrowest kind
  holding the range. }
procedure SubrangeArgConv(var AConv: TSemaArgConv; ALo, AHi: Int64);

{ An integer OPERATOR argument (4.2.1, 6.3.1; local/cov-exprs-2026-11
  m1-m6) ranks by the anonymous subrange dcc computes it in, read from the
  ranges of its LEAVES - the operands below its integer operators, parens
  peeled: `+ - * div mod shl shr` and a sign over leaves inside Integer's
  range are `0..High(Integer)` when no leaf can be negative and no `-` is
  met, all of Integer otherwise; `and` / `or` / `xor` the hull of their
  operands' ranges, a hull inside `0..127` a ShortInt; an operand that
  folds (`B and -1`, `B and (K + 1)`) by its value. Closure-free, as
  CrossType's node typer is a nested routine: OpRangeLeaves lists the
  nodes below an operator argument - its operators and leaves (False: not
  one, or too large - the ranking stays its type's); the caller reads each
  one's argument conversion with its own typer and hands it to
  SetOpRangeLeaf (a constant's value, a leaf's subrange or integer kind),
  and OpRangeConv applies the answer. Both typers and the completion
  overlay go through these (TSemaOpRangeLeaves). }
function OpRangeLeaves(const ATree: TPasTree; ANode: Integer;
  const AArg: TSemaArgConv; out ALeaves: TSemaOpRangeLeaves): Boolean;
// Does SetOpRangeLeaf ask AFacts for leaf AIndex (a constant it may not
// fold)? A caller makes the facts closure only then.
function OpRangeLeafAsksFacts(const ATree: TPasTree;
  const ALeaves: TSemaOpRangeLeaves; AIndex: Integer;
  const AConv: TSemaArgConv): Boolean;
// Is the operator at ANode, with every operator listed below it, arithmetic
// (`+ - * div mod` or a sign, no shift)? Then one operand that is a signed
// 32- or 64-bit VARIABLE decides the range - all of Integer, or none - and
// an Integer operator's ranking stays its type's: the caller may skip the
// leaves (a cost only, never a different answer).
function OpRangeArithOnly(const ATree: TPasTree; ANode: Integer;
  const ALeaves: TSemaOpRangeLeaves): Boolean;
procedure SetOpRangeLeaf(var ALeaves: TSemaOpRangeLeaves; AIndex: Integer;
  const AConv: TSemaArgConv; const ATree: TPasTree;
  const AFacts: TSemaConstFactsFunc);
procedure OpRangeConv(const ATree: TPasTree; ANode: Integer;
  const ALeaves: TSemaOpRangeLeaves; var AArg: TSemaArgConv);
// The range of the anonymous subrange of operator node ANode, its leaves
// filled (SetOpRangeLeaf); False when a leaf is unknown or arithmetic leaves
// Integer's range. A shift reads its left operand alone.
function OpRangeOf(const ATree: TPasTree; ANode: Integer;
  const ALeaves: TSemaOpRangeLeaves; out ALo, AHi: Int64): Boolean;

{ The same anonymous subrange in a 32-bit mix (4.2.1): an operator operand
  that cannot be negative meets a Cardinal as unsigned - `C + (B + B2)`, `C
  or (B shl I)`, `C xor (W div 3)` are Cardinal, `C + (B - B2)`, `C or (I
  shl 2)` Int64 (dcc64 37.0, 2026-11-13, local/cov-exprs-2026-11 sh, sh2).
  OpNonNegAsked: does operand AF beside AOther need it read (an Integer
  operator result beside a Cardinal, for an arithmetic or bitwise AOp)?
  The typer then fills the leaves of the operand's node as for an argument
  and MarkOpNonNeg sets AF.NonNeg. A range it cannot read - an operand of
  no known type, a constant it does not fold (`SizeOf(T) shl 16`) - leaves
  the answer as before: `or` / `xor` Cardinal (AF.NonNeg set: no evidence
  it can be negative), the arithmetic Int64. }
function OpNonNegAsked(AOp: TPasTokenKind; const AF,
  AOther: TSemaOpFacts): Boolean;
procedure MarkOpNonNeg(const ATree: TPasTree; ANode: Integer;
  AOp: TPasTokenKind; const ALeaves: TSemaOpRangeLeaves;
  var AF: TSemaOpFacts);

{ The raw rank (ConvRawRank's scale) of the integer argument AArg - a
  variable, a constant, a subrange value - for a parameter of an integer
  SUBRANGE type APLo..APHi: one holding the argument's range ranks with the
  best integer of its size or wider holding it (`F(TSubB)` for a Byte next
  to its own type, `0..1000` with SmallInt), one not holding it with the
  worst integer of its size not holding it (`1..10` for an Integer with
  ShortInt) or last. dcc64 37.0 puts a subrange just above / below those
  (lane-d Set P); a tie here. -1 for an argument that is no integer. }
function SubrangeParRawRank(const AArg: TSemaArgConv; APLo, APHi: Int64;
  AWideExt: Boolean): Integer;

{ ConvRank's tier for the raw rank ARaw of the argument AArg (CRankLossless
  at or above its ConvThreshold, Variant one below its line, else
  CRankLossy). }
function ConvTier(const AArg: TSemaArgConv; AParKind: TSemaConvKind;
  ARaw: Integer; AWideExt: Boolean): Integer;

{ The lowest raw rank (ConvRawRank) at which a conversion of the argument
  AArg loses nothing: its rank of Variant - every row of the ranking puts
  the conversions that keep every value above Variant and the narrowing
  ones below it (an Integer: Single .. Int64 above, Cardinal and the
  narrower integers below; an Int64: Comp only; a string: WideString; an
  integer constant: the integers holding it and, by its size, the reals) -
  or, for a PChar / PAnsiChar, which Variant refuses, its rank of
  WideString. The line between dcc's tiers of a built-in and a user
  conversion (CRankLossless, CRankLossy; 6.3.1, local/type-conv-2026-11/n2
  Set U: 1,440 calls, none order-dependent). }
function ConvThreshold(const AArg: TSemaArgConv; AWideExt: Boolean): Integer;

{ The CLASS of one argument's conversion, as dcc weighs it between two
  candidates of an overloaded call (6.3.1, "Several arguments"), best first:
  0 the parameter's own type (AFit2 4 or 6: the same type, a character
  literal for Char - for a string it is class 2), the argument's own kind
  reached by a conversion (a subrange's base), an integer constant,
  subrange value or operator for an integer of 32 bits or less holding it;
  a 64-bit one for Int64, UInt64 and Comp; 1 a class to an ancestor; 2 a
  character to a string of its width (Char to string or WideString;
  AnsiChar / PAnsiChar to AnsiString, RawByteString, UTF8String), and those
  three Ansi strings among each other; 3 another string kind of the same
  width (string / WideString / a string literal / a PChar to WideString or
  string, ShortString to or from the Ansi kinds, AnsiString to
  RawByteString, a character literal to AnsiChar or PChar, a string literal
  to PChar), a 64-bit integer to Comp; 4 an Ansi string or
  character to a Unicode string, and every other conversion that loses
  nothing (the integers, the IEEE reals); 5 to Variant; 6 from Variant, and
  a record's `class operator Implicit`; 7 a conversion that may lose a
  value - and any between Currency or Comp and a real. -1: not measured - a pointer, nil, an
  interface, a procedural value, a set, an array, a class reference.
  AFit2 / ARank: ArgFitCanonX's fit on the doubled scale and its rank; AArg:
  the argument as the ranking reads it (AHaveArg False: none); AParKind:
  the parameter's ParConvKind; AClassUp: a class instance to a class;
  AWideExt: Extended is wider than Double on the target. }
function ConvClass(AFit2, ARank: Integer; const AArg: TSemaArgConv;
  AHaveArg: Boolean; AParKind: TSemaConvKind; AClassUp,
  AWideExt: Boolean): Integer;

{ dcc's choice between two candidates A and B of one call by their
  arguments (6.3.1, "Several arguments"), measured on dcc64 37.0: on each
  argument the two conversions differ by the WORSE one's class when their
  classes differ, else by their place in the class - a step that counts
  only below every class step, and below that still in classes 5 to 7
  (Variant, from Variant, a lossy conversion), where dcc keeps no order
  between two arguments. The argument of the largest difference decides;
  when such arguments favour both candidates the call is ambiguous (0). Not
  a sum: one argument a class better outweighs any number of arguments a
  class worse - `F(const A: AnsiString; const B, C: WideString)` beside
  `F(const A, B, C: string)` takes the first for an AnsiString and two
  strings. +1 A, -1 B, 0 a tie; ADecided False when a differing argument's
  class is not measured (ConvClass -1), or either side's arguments were
  not all read - the caller then compares by its sum. }
function CompareArgCodes(const A, B: TSemaArgCodes;
  out ADecided: Boolean): Integer;

{ The level of a user conversion (`class operator Implicit`) whose built-in
  part takes the argument AArg to the operator's parameter kind AQKind - or,
  on the result side, a variable of the operator's result kind (AArg) to the
  parameter's kind (AQKind): 7 the argument's own type (an integer constant:
  any integer of 32 bits or less holding it), 2 .. 6 a conversion that loses
  nothing, by dcc's order between them (an Ansi string to an Ansi kind above
  the Unicode ones; a one-character literal to a string above PChar /
  AnsiChar; the integers and reals one level), 1 Variant, 0 a lossy one or
  none. dcc compares two user conversions through different operators by
  these levels alone: a Byte for F(TRecInt) or F(TRecDouble) is ambiguous,
  for F(TRecByte) or F(TRecInt) takes TRecByte. Measured on dcc64 37.0
  (local/type-conv-2026-11/n2 Set V: 16,560 calls, table.ps1). }
function UserConvLevel(const AArg: TSemaArgConv; AQKind: TSemaConvKind;
  AWideExt: Boolean): Integer;

{ The rank of a user conversion of level ALevel (UserConvLevel) whose
  built-in part has the raw rank AFine (ConvRawRank; 0 when not ranked):
  in the user tier for a level above 0 (CRankUser + 32 * level + AFine),
  else below the lossy built-in ones (1 .. 31). AFine orders two routes of
  one level - through the same operator dcc ranks its result's conversion
  as for a variable of that type: a record with `Implicit(R): Integer` takes
  F(Byte) over F(ShortInt), F(Int64) over F(Double). }
function UserConvRank(ALevel, AFine: Integer): Integer;

{ The rank of a reference conversion AConv (a lossless built-in one, 1 ..
  31, above every user conversion of the value and below no other built-in
  conversion of it). AStep: for rcClassUp / rcIntfUp the distance to the
  ancestor (1 the parent), for rcClassIntf / rcNilIntf the target
  interface's depth below IInterface (0 IInterface itself), for rcNilClass
  the target class's depth below TObject. The order dcc keeps (n3, Sets
  A-D, 2,250 calls, none depending on the declaration order):
  - a class instance: its ancestors, nearer first (TObject last) > the
    interfaces it implements, an interface over its own ancestors (two
    unrelated ones tie) > Pointer;
  - an interface: its ancestors, nearer first > Variant / OleVariant;
  - nil: Pointer > a typed pointer > a plain or `of object` procedural type >
    a class, deeper first > an interface, deeper first > a class reference
    > a dynamic array;
  - an untyped Pointer value: Pointer > a typed pointer > a plain procedural
    type > a class deeper first, a class reference between TObject (AStep
    0) and its descendants; no interface, method pointer or `reference to`
    type (n3, n5 Set B);
  - a typed pointer value: its own type > (under $T+) another typed
    pointer of its base > Pointer, above every other conversion of the
    value (CPtrRank*; n7);
  - a class reference value: its ancestors' class references, the nearer
    first, > Pointer (n7).
  Where dcc ties (two unrelated interfaces, two classes off one chain) a
  depth decides here: a call between such candidates is E2251 in dcc, so
  no code that compiles meets it. }
function RefConvRank(AConv: TSemaRefConv; AStep: Integer): Integer;

{ The rank of an integer constant 0 written as a literal or folded from
  literals (`0`, `$0`, `0 + 0`; not a named constant) for a pointer
  parameter (6.3.1, 10.1.2; n7): a typed pointer (every one alike) above the
  untyped Pointer, both below the value's Variant - below every number - and
  above a record's `Implicit`. AThreshold: the value's ConvThreshold. }
function ZeroPointerRank(ATyped: Boolean; AThreshold: Integer): Integer;

{ The rank of a user conversion (`class operator Implicit`) whose built-in
  part is the reference conversion AConv - UserConvRank's levels, below 0
  as for any value the ranking does not cover: a class to its ancestor or
  to an interface one lossless level (`Implicit(A: TObject)` and
  `Implicit(A: IInterface)` tie for a TInterfacedObject), to Pointer one
  below; an interface to Variant the Variant level; nil to a pointer above
  nil to a class above nil to an interface (n3 Set B). }
function RefUserRank(AConv: TSemaRefConv): Integer;

{ An integer argument ANode of ATree that is a constant expression dcc folds
  (ConstExprKind), read as ConvRank ranks it: its value in AArg.Facts
  (IntConst, IntValue) - `KB + 1`, `-KB`, `High(Byte)` by value - and a
  constant typed by a cast (sckTyped: `Byte(5)`) marked TypedConst. A
  literal or a true constant the facts already read is left as it is; so
  is anything not folded. AFacts / AName are the asking typer's. }
procedure FoldConvConst(const ATree: TPasTree; ANode: Integer;
  const AFacts: TSemaConstFactsFunc; const AName: TSemaOrdNameValue;
  var AArg: TSemaArgConv);

{ May FoldConvConst find a value at ANode - a call, an operator? A name the
  facts did not read as a constant is a variable, and FoldConvConst's
  closures are made for nothing; asked first, by both typers. }
function MayFoldConvConst(const ATree: TPasTree; ANode: Integer): Boolean;

{ Is parameter ASym of AModel passed by reference - `var` or `out` (nfVar /
  nfOut on its nkParam)? Such a parameter takes no conversion at all, only
  its own type (E2033), so the conversion ranking (ConvRank) is not applied
  to it: `TryTextToValue(S, V, D)` for a Single V calls the `var AValue:
  Single` overload beside the `var AValue: Double` one. }
function ParamIsByRef(const AModel: TPasSemaModel; ASym: Integer): Boolean;

{ Is parameter ASym of AModel UNTYPED - `const A`, `var A`, `out A` with no
  type (6.2.7)? Its symbol has no type node. }
function ParamIsUntyped(const AModel: TPasSemaModel; ASym: Integer): Boolean;

{ The rank of an UNTYPED parameter (`const A`, `var A`, `out A`; 6.2.7,
  6.3.1) for an argument, a conversion fit's rank: below every lossless
  built-in conversion of the argument but Variant, above Variant, every user
  conversion and every lossy built-in one (a Byte takes Integer, Word and
  Double over it, it over Variant and ShortInt; a Variant its own type over
  it, it over OleVariant and every number and string). AConv: the argument
  as the conversion ranking reads it (nil or cnkNone: not a number, string,
  character or Variant) - then on the ConvRank scale its Variant line
  (ConvThreshold; ConvRank puts Variant itself one below it), for a PChar /
  PAnsiChar, which Variant refuses, one below that line (WideString).
  AArgCat, ADynArray: the argument's category otherwise, on the reference
  scale (RefConvRank): an interface above its Variant (rcIntfVariant), a
  dynamic array between its Variant (CArrRankVariant) and its Pointer, a
  class, a class reference, a pointer, a record, a set, an enumeration, a
  Boolean, a static array, a procedural value above 0 (a user conversion of
  such a value ranks below 0) and below every built-in conversion of it. 0
  for an argument the rule cannot place (no type, a number or string the
  ranking has no kind for): no evidence. dcc64 37.0 (local/type-conv-2026-11
  n7 Set D, n8 Sets U, X). }
function UntypedParamRank(AConv: PSemaArgConv; AArgCat: TSemaTypeCat;
  ADynArray, AWideExt: Boolean): Integer;

{ Does a `var` / `out` parameter - typed or untyped - refuse the argument
  for not being a variable (6.2.2, 6.2.7)? In an overload set such a
  candidate is out (E2250 alone): a literal of any kind, nil, a `[...]`, an
  operator (`I + 1`, `@X`, `not B`), an inline `if`, a constant - true or
  typed - an enumeration value, a property, a function's result; ACoreKind
  the argument's node kind through parentheses, AHeadKind what an nkIdent /
  nkMember names or an nkCall calls (skKeyword: nothing known). A function
  result for a typed parameter is E2197 after the choice, for an untyped one
  out (E2250); a cast that changes the size is out too (not read here) -
  none of them in code that compiles. AOpenArray: the parameter is a `var` /
  `out` open array and the argument a `[...]` or an array (not a single
  element: `GI` for `var A: array of Integer` is E2036). A `[...]` reaches it
  - dcc picks it, then E2197 (n8 t/vo.dpr) - and so do an array function's
  result and an array property: TList<T>.Sort
  passes its `List` property, a getter's dynamic array, to TArray.Sort<T>'s
  `var Values: array of T` (n8 t/vo2.dpr; a property read from a field is
  out there, not told apart here).
  An untyped `const` parameter takes every value to rank it (dcc reports
  E2036 for `5`, `nil`, `I + 1` after choosing it). dcc64 37.0
  (local/type-conv-2026-11/n8 Sets L, V, W). }
function ByRefShapeRejects(ACoreKind: TPasNodeKind;
  AHeadKind: TSemaSymbolKind; AOpenArray: Boolean): Boolean;

{ The kind an argument naming ASym has for the shape rules (ByRefShapeRejects'
  AHeadKind): its own, but skVar for a typed constant declared under $J+
  (sfWriteableConst), which is a variable - `F(TC)` takes `F(var A:
  Integer)` over `F(A: Int64)` then, and the Int64 one under $J- (spec
  1.3.1, 3.2.2). }
function ArgHeadKind(const ASym: TSemaSymbol): TSemaSymbolKind; inline;

{ Does the value ANode of ATree, an array (ASrcCat tcArray), refuse to go to
  a pointer (ADstCat tcPointer) because $X- is in effect at the token after
  it? A zero-based character array reaches PChar only by the extended syntax
  (spec 1.3.1: `PC := A`, `G(A)` for `G(P: PChar)` are E2010 under $X-, read
  after the value - `PC := A` with $X+ between `:=` and A compiles). An assignment and
  an argument (both typers) ask it. }
function ExtSyntaxArrayRejects(const ATree: TPasTree; ANode: Integer;
  ADstCat, ASrcCat: TSemaTypeCat): Boolean;

{ Is ANode of ATree (through parentheses) `@X`, with X in AOperand (through
  parentheses)? `@P` of a procedural variable P is the variable itself
  (4.8, 6.3.1's pointers bullet): an untyped and a `var Pointer` parameter
  take it (n7 Set B), which the shape tests are not asked about then. }
function IsAddrOfExpr(const ATree: TPasTree; ANode: Integer;
  out AOperand: Integer): Boolean;

{ Does an untyped `const` parameter refuse the argument for not being a
  variable (6.2.7: E2036)? dcc reports it after the choice - `F(5)` beside
  `F(A: Variant)` is E2036, the untyped one ranking higher - so no code that
  compiles passes such a value, and refusing it leaves the overload dcc
  takes when it compiles (`F(5)` beside `F(A: TSub)` for `TSub = 1..10`,
  which the ranking does not cover). A literal other than a string of other
  than one character (ACharLit), nil, an operator, an inline `if`, a true
  constant that is no string (AHeadKind skConst, AConstNumber), an
  enumeration value. AAddrOfElem: the argument is `@A[I]` of a DYNAMIC array,
  which dcc takes where it refuses `@X` (observed, n7 Sets B, C) - of a
  string, a static array or a PChar it is E2036 too (lane-d Set T). A
  `[...]` that is no constant (AConstCtor False: `[I]`) and a call that is
  no variable (AConvCall: `Addr(X)`, a cast that changes the size or a
  string's to a character pointer - `Integer(B)`, `PChar(S)`) are E2036 too
  (n7 Set A, n8 Set L). dcc64 37.0 (n8 Sets L, U). }
function UntypedConstShapeRejects(ACoreKind: TPasNodeKind;
  AHeadKind: TSemaSymbolKind; ACharLit, AConstNumber, AAddrOfElem,
  AConstCtor, AConvCall: Boolean): Boolean;

{ Is the argument a value an open array parameter takes as its single
  element when it is of the element type (6.2.6)? A variable, a parameter,
  a field, a typed constant, a property, a function's result (paren-less or
  called), an element (`A[0]`), a dereference (`P^`), a cast; not a literal,
  a true constant, an operator or a `[...]` (n8 Set L: `GI`, `vDA[0]`,
  `vPI^`, `Obj.Prop`, `Integer(C)` take `array of Integer`, `5`, `K5`, `I +
  1` do not). ATypedConst: a skConst head is a typed constant. }
function SingleElemShape(ACoreKind: TPasNodeKind; AHeadKind: TSemaSymbolKind;
  ATypedConst: Boolean): Boolean;

{ Does a `var` / `out` parameter refuse an argument its type scored AFit for
  (ArgFitCanonX, ScoreArgRanked: 2 / 3 the same type, 1 a conversion)? It
  takes its own type only (6.2.2, E2033; in an overload set the candidate is
  out - n8 Set W: `F(var A: Integer)` beside `F(A: Variant)` takes a Byte
  through Variant): a conversion between two known types puts it out, a weak
  alias and one type under two names are the same type. AKnown: both types
  are bound and neither is a generic parameter (an open type is not
  compared). }
function ByRefFitRejects(AFit: Integer; AKnown: Boolean): Boolean;

{ The rank of a Variant value's conversion to the interface whose name -
  lower case, after its aliases - is AIntfName (14.2.1, 6.3.1): IDispatch
  above IInterface / IUnknown, both above an untyped parameter and so above
  every number and string (a lossless built-in conversion, checked at run
  time); 0 for any other interface, which Variant does not reach (E2250).
  dcc64 37.0 (local/type-conv-2026-11/n8 Set X, t/pv.dpr). }
function VariantIntfRank(const AIntfName: string): Integer;

{ The rank of a set value's conversion to another set type its base meets
  (SetsMeet): above an untyped parameter (CUntypedRefRank), above a record's
  `Implicit` (n8 Set X: a TSE takes F(TSE2) over F(const A)). }
const
  CSetConvRank = 2;

{ The rank of the procedural conversion AConv: above the lossless tier of
  the built-in ranking (CRankLossless + 31) and below 1024 (CConvScale's
  bound for a rank). }
function ProcConvRank(AConv: TSemaProcConv): Integer;

{ Does a value of procedural kind AFrom go to a parameter of kind ATo whose
  signature it shares, and by which conversion (AConv)? A plain routine or
  type goes to a plain type and a `reference to` one, a method to a method
  pointer and a `reference to` type, a `reference to` value to a `reference
  to` type alone (pcRefCopy); never plain to `of object` or the reverse
  (E2009 'method pointer and regular procedure'). pkUnknown on either side
  goes. }
function ProcKindsMeet(AFrom, ATo: TSemaProcKind;
  out AConv: TSemaProcConv): Boolean;

{ The mode of parameter ASym of AModel (6.2): 0 a value, 1 `const`, 2 `var`,
  3 `out`; -1 when it cannot be read. Two signatures differ by a mode alone
  (E2009 'Parameter lists differ' for a `const A: Integer` type and a
  routine taking `A: Integer`). }
function ParamModeOf(const AModel: TPasSemaModel; ASym: Integer): Integer;

{ The calling convention the directives under ANode (an nkProcType, an
  nkRoutine) name - the last one written wins (6.5.1): 0 register (none
  written), 1 pascal, 2 cdecl, 3 stdcall (and winapi), 4 safecall; -1 when
  the text cannot be read (a demoted model). Two conventions differ even on
  Win64 (E2009 'Calling conventions differ', n5). }
function DirectiveConvOf(const AModel: TPasSemaModel; ANode: Integer): Integer;

{ The procedural kind of the nkProcType ADef of AModel (its Aux: 1 `of
  object`, 2 `reference to`). }
function ProcTypeKind(const AModel: TPasSemaModel; ADef: Integer): TSemaProcKind;

{ The procedural kind of the routine ASym of AModel as a value: a method -
  an instance method or a non-static class method of a class, record or
  object - is one (pkMethod: `of object`), a unit-level or nested routine
  and a static class method plain (n5 Set A: TC.SM1 goes to TP1, TC.CM1 to
  TM1); pkUnknown when `static` cannot be read. AConv: its convention
  (DirectiveConvOf of its nkRoutine). }
function RoutineProcKind(const AModel: TPasSemaModel; ASym: Integer;
  out AConv: Integer): TSemaProcKind;

{ The nkRoutine a routine symbol ASym of AModel is declared by (its
  declaration node's), NIL_NODE when there is none. }
function RoutineNodeOf(const AModel: TPasSemaModel; ASym: Integer): Integer;

{ An argument's score on a candidate's scale (CConvScale) from its fit AFit
  on the doubled scale (CtorElemFit) and, for a conversion fit, its rank
  ARank (ConvRank, UserConvRank; below 0 for a user conversion of a value
  the ranking does not cover): -1 for a rejection, 0 for no evidence. }
function ScaledFit(AFit: Integer; ARank: Integer = 0): Integer;

{ The present arguments of the nkCall ACall - its children after the callee,
  the nkMissing slot a trailing comma leaves (`F(1, 2,)`, ParseArgList) not
  counted - and whether that slot is there (ATrailing). The one count every
  arity test reads with TPasSemaTyper.ArityFits (6.2.5; audit B3-32 /
  D2-15: the project scorer counted the slot as an argument). An nkAmbiguous
  argument counts as the arguments it stands for (AModel.AmbigArgCount), and
  the count is -1 while one of them is unknown: no arity can be judged then.
  ACall may itself be an nkAmbiguous read as a generic call - its one
  argument is the tail (CallFirstArg). }
function CallArgCount(const AModel: TPasSemaModel; ACall: Integer;
  out ATrailing: Boolean): Integer;
{ The first argument node of ACall: the one after the callee of an nkCall, the
  parenthesised tail of an nkAmbiguous read as a generic call. }
function CallFirstArg(const ATree: TPasTree; ACall: Integer): Integer;

{ ScalarEnumMismatch: an enumeration argument for an integer, float,
  Boolean or Char parameter, or one of those for an enumeration parameter -
  no implicit conversion either way, so the candidate is rejected (6.3.1;
  dcc64 37.0, local/probe-b31 O3: `Seek(0, soCurrent)` against
  Seek(Longint; Word) and Seek(Int64; TSeekOrigin)). }
function ScalarEnumMismatch(ADst, ASrc: TSemaTypeCat): Boolean;

{ A `[...]` argument (nkSetCtor: a set constructor, an open array constructor
  or a dynamic array constant, B.9) is a set or an array and nothing else: a
  parameter of these categories cannot take it, so the candidate is rejected
  rather than scored nothing. `M(1, 'x', ['a'])` tied `M(A: Integer; const S:
  string = ''; const Id: string = '')` with `M(A: Integer; const S: string;
  const L: array of string)` - the bracket scored neither - and the first
  declared won: the second's calls were the first's references and the second
  read "none found" (pastree-mcp's task pilot on the client group, F6.2).
  dcc32 37.0 probed: `[...]` and `[]` pick the open array, the set or the
  dynamic array overload in either declaration order, and a string parameter
  alone is E2010. A Variant takes none either - no `[...]`, `[]` included
  (dcc64 37.0, local/type-conv-2026-11/n4 Set A: E2250 for 46 of them). A
  record (an Implicit operator) is left out, as is anything unknown. }
function IsBracketToScalar(ADst: TSemaTypeCat): Boolean;

{ The 4.2.1 rule table, both typers' one copy (dcc32 / dcc64 37.0,
  local/probe-b36 M1 M2 N1):
  - an integer constant takes the other operand's type when its value fits
    it (`C + 1`, `C and $FF` over a Cardinal are Cardinal), otherwise its
    own: ShortInt for -128..127, Byte to 255, SmallInt down to -32768,
    Integer, Cardinal, Int64 (`C + (-1)` is Int64, `B and 300` Integer);
  - `+ - * div mod`: at least Integer; a 64-bit operand gives Int64, UInt64
    when an unsigned one is 64-bit; a 32-bit unsigned operand with a signed
    one of any width is Int64 (`C + Sh`), with an unsigned one Cardinal;
  - `and or xor`: the narrowest of ShortInt / Byte / SmallInt / Word /
    Integer covering both narrow operands (`Sh and B` SmallInt), Cardinal
    beside any 32-bit unsigned, UInt64 beside a 64-bit unsigned;
  - `shl shr`: the left operand's type, at least Integer;
  - unary `-`: at least Integer, Int64 of a Cardinal; `not` keeps its
    operand's type (the caller keeps a distinct type there);
  - reals: Extended, except on a 64-bit target (AIs64), where a Currency
    value operand makes Currency, Comp with integers or Comp makes Comp,
    two Currency-shaped real constants added or subtracted make Currency (a
    named one with an integer too), and
    `/` is Currency for Currency over an integer or a real value, or an
    integer over Currency, Comp for an integer over Comp;
  - `+` over text: string when either side is UniText, the one type of two
    equal string operands (ASameType), AnsiString for AnsiString with
    AnsiChar. Sets and pointer arithmetic keep the set / pointer operand; a
    comparison is Boolean. AUnary: AR is not read.
  An integer result names the builtin of its shape, never an operand's own
  type (`NI + I` is Int64 on Win64). }
function OperatorAnswer(AOp: TPasTokenKind; AUnary: Boolean;
  const AL, AR: TSemaOpFacts; ASameType, AIs64: Boolean): TSemaOpAnswer;

{ The operator facts of an integer SUBRANGE operand ALo..AHi (4.2.1; dcc64
  37.0, 2026-11-13, local/cov-exprs-2026-11 inf2, inf3): one inside
  Integer's range stays rankless - it computes as an Integer - and, when it
  cannot be negative, meets a Cardinal as unsigned (`Su + C`, `C - Su`, `C
  div X300` are Cardinal; `XN5 + C` Int64); one past it computes in its
  base, a Cardinal for a non-negative range, else an Int64 (`X3G + B`,
  `X3G - B`, `Su + X3G` of a `0..3000000000` are Cardinal, `X3G + I`,
  `XN3G + B` of a `-1..3000000000`, `X5G + B` Int64). Called by both typers
  where the operand's type is no builtin. }
procedure SubrangeOpFacts(ALo, AHi: Int64; var AF: TSemaOpFacts);

// The width of a character type by its operator facts: 1 for AnsiChar, 2
// for Char / WideChar, 0 otherwise - TSemaConstFacts.Rank of a character
// (`High(Char)` folds to 65535 for Ord, 4.11.4).
function CharFactsWidth(const AF: TSemaOpFacts): Byte;

{ `+` over two text operands (4.2.1, dcc32 / dcc64 37.0, local/probe-b36 M2
  N1; audit A3-34): a literal takes the other operand's string type when
  that is one (`A + 'x'` AnsiString, `WS + 'x'` WideString, `U8 + 'x'`
  UTF8String; with ShortString AnsiString, with a Char string); then string
  when a side is string or Char, WideString when a side is WideString, the
  type of two equal operands (ShortString with itself AnsiString, AnsiChar
  with itself ShortString), RawByteString beside an Ansi kind the left
  operand's, AnsiString among ShortString / AnsiString / AnsiChar, string
  among Ansi kinds of different code pages. Concat folds it left to right. }
function TextJoinAnswer(const AL, AR: TSemaOpFacts;
  ASameType: Boolean): TSemaOpAnswer;

{ The type of `if C then L else R` from its branches (5.4.1, local/probe-b36
  M2 N1; audit E3-19): one type stays itself (a distinct one too);
  integers meet in the narrowest of ShortInt / Byte / SmallInt / Word /
  Integer / Cardinal / Int64 / UInt64 covering both, a constant adapting
  (`if C then B else W` Word, `C else I` Int64, `1 else C` Cardinal); two
  reals Extended, Currency on a 64-bit target with a Currency value; text
  string when a side is string, Char or a literal - a Char value with a
  one-character literal stays Char - WideString beside WideString. oaNone
  for a pair dcc rejects or this does not decide (an integer with a real);
  `nil`, classes and set constructors are the typer's. }
function InlineIfAnswer(const AL, AR: TSemaOpFacts;
  ASameType, AIs64: Boolean): TSemaOpAnswer;

{ The value of integer constant ANode of ATree - a decimal, `$` hex or `%`
  binary literal with digit separators, under parentheses and signs. False
  for anything else, and for a literal above High(Int64): that one is a
  UInt64 (3.1.3), which dcc reads as a UInt64 value in every operator and
  overload choice, so its type alone answers (TPasSemaTyper.IntLitType). }
function IntLiteralValue(const ATree: TPasTree; ANode: Integer;
  out AValue: Int64): Boolean;

{ The real literal under ANode's parentheses and signs, NIL_NODE if none. }
function RealLiteralNode(const ATree: TPasTree; ANode: Integer): Integer;

{ The builtin type name ('char', 'string', 'integer', 'currency', ...) dcc
  gives literal ANode of ATree where a type is inferred from it (3.1.3,
  TPasSemaProject.LiteralTypeX documents the rules); AIs64: the target's
  Extended is Double-sized, so a short real literal is Currency. '' when
  unreadable. }
function PasLiteralTypeName(const ATree: TPasTree; ANode: Integer;
  ANegated, AIs64: Boolean): string;

{ The ordinal value of constant ANode of ATree: an integer literal under
  parentheses and signs, a one-character literal ('a', #65, #$41, ^A), or a
  name AName resolves (an enumeration value, a true constant). False for
  anything else, and past ADepth 8. }
function OrdinalNodeValue(const ATree: TPasTree; ANode, ADepth: Integer;
  const AName: TSemaOrdNameValue; out AValue: Int64): Boolean;

{ Is expression ANode of ATree a constant dcc folds, and how is it read
  (TSemaConstKind)? The one rule both typers ask through AFacts (TPasSemaTyper
  .IsConstArg, TPasSemaProject.IsConstArgX), from dcc64 37.0's answers
  (local/const-intrinsics-2026-11): a literal, `nil`, a true constant, an
  enumeration value; an operator or a set constructor over constants (not
  `@X`); a typecast of a constant, but a string or character one to a pointer
  type (`PChar('abc')` is E2026); a call of a seeded intrinsic by its
  TPasIntrinsicFold - `Low(X)`, `SizeOf(X)`, `High` of a type or of a value
  its type alone gives (`High(I)`, a static array, a short string), `Length`
  of a string constant or a static array, `Ord` / `Succ` / `Hi` / ... of
  constants (`Ord(High(Char))`, `Swap(Byte(5))`), `Sqr` of an integer one,
  `Default` but of a record, a static array or a Variant. sckNone past
  ADepth 8 (a chain of constants). }
function ConstExprKind(const ATree: TPasTree; ANode, ADepth: Integer;
  const AFacts: TSemaConstFactsFunc): TSemaConstKind;

{ Is ANode of ATree - a true constant's initializer - one ConstExprKind may
  answer sckTyped: `nil`, a name, a call, by its top node? An operator or a
  literal never is, and the full test of one walks its operands - through
  every constant it names, at each link of a chain of constants (`P2 = P1 +
  1`), which the facts of a name ask for its Typed. }
function MayBeTypedConst(const ATree: TPasTree; ANode: Integer): Boolean;

{ The ordinal of enumeration element AElem (an nkEnumValue node of ATree):
  its explicit value, else one past the previous element's (the first is
  0). dcc keeps an explicit value's low 32 bits, signed (2.2.4). AFacts,
  when given, folds a value written with operators (`eB = K * 2`,
  FoldedIntValue); without it only what OrdinalNodeValue reads. }
function EnumElemValue(const ATree: TPasTree; AElem, ADepth: Integer;
  const AName: TSemaOrdNameValue; out AValue: Int64;
  const AFacts: TSemaConstFactsFunc = nil): Boolean;

{ The ordinal range of type definition ADef of ATree - an nkEnumType (its
  elements' least and greatest values) or an nkSubrange (its bounds); AFacts
  as EnumElemValue's (`0..K * 2`). }
function OrdinalDefRange(const ATree: TPasTree; ADef: Integer;
  const AName: TSemaOrdNameValue; out ALo, AHi: Int64;
  const AFacts: TSemaConstFactsFunc = nil): Boolean;

{ Ord's result (4.11.4; dcc32 / dcc64 37.0, local/probe-b38 T64 T32 Q2): a
  constant argument is Integer; a builtin integer keeps its type (oaLeft)
  unless 64-bit (Integer); Char / WideChar is Word, AnsiChar Byte; Boolean
  ShortInt, ByteBool Byte, WordBool Word, LongBool Integer; an enumeration
  or subrange the narrowest of ShortInt, Byte, SmallInt, Word, Integer,
  Cardinal holding its range (`0..1000` SmallInt, `0..60000` Word); Integer
  where the range is not known. }
function OrdAnswer(const AF: TSemaOrdFacts): TSemaOpAnswer;

{ The integer rule of Pred / Succ / Low / High (4.11.4): a builtin narrower
  than 32 bits is Integer, a 32- or 64-bit one keeps its type (oaLeft:
  `Succ(C)` Cardinal, `High(UInt64)` UInt64); a subrange is Integer, Int64
  when its range is past Integer's. }
function OrdStepAnswer(const AF: TSemaOrdFacts): TSemaOpAnswer;

{ The value of integer constant ANode of ATree as dcc folds it, as far as it
  is read here: what OrdinalNodeValue reads, a typecast of one to an integer
  type cut to that type (`Byte(300)` is 44, `ShortInt(200)` -56), Ord / Hi /
  Lo / Swap / Succ / Pred of one - Swap swaps the low word's bytes and drops
  the rest (`Swap(Integer($12345678))` is $7856) - High / Low of an integer
  type, and an integer operator over any of them (4.2.1, 4.4; dcc64 37.0,
  2026-11-05): `+ - * div mod` in the type 4.2.1 gives the pair, no value
  where dcc says E2099 or E2098; `and or xor` over 64 bits; `not` and the
  shifts in the left operand's type, Integer below 32 bits, the count
  masked to the width, wrapping (`not 200` -201, `-8 shr 1` 2147483644,
  `2147483647 shl 1` -2). AFacts tells a type name and an intrinsic apart
  and a name's category (an operand must be an integer: `not True` is no
  value). False for anything else, past ADepth 8 names, 64 nested
  operators and High(Int64). }
function FoldedIntValue(const ATree: TPasTree; ANode, ADepth: Integer;
  const AFacts: TSemaConstFactsFunc; const AName: TSemaOrdNameValue;
  out AValue: Int64): Boolean;

{ Does the operator ANode (an nkBinaryOp or nkUnaryOp, parentheses peeled)
  fold its operands but leave its type - FoldedIntValue's own refusal that
  is dcc's E2099 Overflow in conversion or arithmetic operation (4.2.1:
  `MaxInt + 1`, `100000 * 100000`, `Cardinal(1) - 2`, `-KMin`)? Only the
  node's own operator: an operand that does not fold answers False, so an
  enclosing operator over an overflowing one is not a second report. }
function FoldedIntOverflow(const ATree: TPasTree; ANode: Integer;
  const AFacts: TSemaConstFactsFunc; const AName: TSemaOrdNameValue): Boolean;

{ FoldedIntValue at depth 0 and FoldedIntOverflow's flag in one fold:
  AOverflow is set when ANode's own operator (parentheses peeled) folded
  its operands but left its type - with the result False. A caller that
  asks both of one node (CrossType's constant checks) folds it once. }
function FoldedIntValueOver(const ATree: TPasTree; ANode: Integer;
  const AFacts: TSemaConstFactsFunc; const AName: TSemaOrdNameValue;
  out AValue: Int64; out AOverflow: Boolean): Boolean;

{ The ordinal value of a compiler-provided constant, which has no
  declaration to fold: True / False, MaxInt / MaxLongint (High(Integer) -
  so `MaxInt + 1` is E2099, 4.2.1). }
function BuiltinConstOrdValue(const ANameLower: string;
  out AValue: Int64): Boolean;

{ The integer shape - rank and signedness, as TSemaOpFacts has them - of
  Ord's answer AAns of a fixed builtin (oaShortInt .. oaCardinal); False for
  oaLeft and the rest. }
function OrdAnswerShape(AAns: TSemaOpAnswer; out ARank: Byte;
  out AUnsigned: Boolean): Boolean;

{ Operand ANode of ATree as an intrinsic call dcc folds: such a call mixes
  with another integer operand by a row of its own, not by its type - every
  one of them is an Integer (`var V := Ord('A')`), yet `C + Ord('A')` of a
  Cardinal C is Cardinal and `C + Ord(eB)` Int64 (4.2.1; dcc64 37.0). Hi /
  Lo / Swap / Succ / Pred of a constant adapt as a literal does (AF.IntConst,
  by FoldedIntValue's value; Hi / Lo whose value is not read here are a
  Byte's 0..255). Ord of one is Ord's answer for the argument read as a
  value (`Ord('A')` Word, `Ord(eB)` and `Ord(True)` ShortInt, `Ord(Word(5))`
  Word, `Ord(Low(Byte))` Byte), and of an integer read by value - a literal,
  a folded operator - a ShortInt in -128..127 that beyond it adapts as a
  literal (`Ord(5)` ShortInt, `C + Ord(300)` Cardinal, dcc64 37.0,
  2026-11-05). High / Low of an integer is the
  argument's type (`High(Byte)` Byte). Anything else - Length, Abs, SizeOf,
  a call that does not fold - leaves AF as it is. AFacts / AName / AArg are
  the asking typer's (ConstExprKind's, OrdinalNodeValue's,
  TSemaArgFactsProc). }
procedure FoldedCallOpFacts(const ATree: TPasTree; ANode: Integer;
  const AFacts: TSemaConstFactsFunc; const AName: TSemaOrdNameValue;
  const AArg: TSemaArgFactsProc; var AF: TSemaOpFacts);

implementation

uses
  System.SysUtils,
  System.Generics.Collections,
  PasTree.Preprocessor,
  PasTree.Sema.Builtins,
  PasTree.Sema.Diagnostics;

const
  // How many declarations deep OrdinalDefRange reads a range through bounds
  // naming other types (`Low(t1)..High(t1)`): 64 hops cost about 100 KB of
  // stack on Win64 (docs/coverage.md, "Nesting depth"); real code chains
  // two or three.
  SEMA_MAX_ORD_CHAIN = 64;

threadvar
  // How many OrdinalDefRange calls are open on this thread, one inside the
  // other - see there. Per thread: the project's typing runs on the pool.
  GOrdDefDepth: Integer;

{ ---- TSemaConvView: the one conversion rule set ---- }

{ May the pair of categories be ArrayArgFit's - an array on one side, or a
  category not read (a generic instance of a dynamic array may read
  tcUnknown) beside one ArrayArgFit decides for an array: a pointer,
  Variant, a string, nil? The cheap gate before ArrayConv, asked for every
  argument of every candidate (perf: asking it for every tcUnknown side cost
  bigflat's xtype 15%). }
function MayArrayPair(AParCat, AArgCat: TSemaTypeCat): Boolean;
begin
  Result := (AParCat = tcArray) or (AArgCat = tcArray) or
    (AParCat = tcUnknown) and
    (AArgCat in [tcPointer, tcVariant, tcString, tcNil]) or
    (AArgCat = tcUnknown) and (AParCat in [tcPointer, tcVariant, tcString]);
end;

function TSemaConvView.RefRankShift(AConv: TSemaRefConv): Integer;
begin
  Result := 0;
end;

function TSemaConvView.Same(const A, B: TSemaXType): Boolean;
var
  LBuiltinA, LBuiltinB: Boolean;
begin
  if not XValid(A) or not XValid(B) or (A.Inst <> B.Inst) then
    Exit(False);
  if (A.Sym = B.Sym) and (A.UnitId = B.UnitId) then
    Exit(True);
  LBuiltinA := sfBuiltin in Model(A).Symbols[A.Sym].Flags;
  LBuiltinB := sfBuiltin in Model(B).Symbols[B.Sym].Flags;
  Result := LBuiltinA and LBuiltinB and
    ((A.Sym = B.Sym) or
     (PasBuiltinCanonSym(Model(A), A.Sym, FPlatform) =
      PasBuiltinCanonSym(Model(B), B.Sym, FPlatform)));
end;

function TSemaConvView.AnonArray(const AX: TSemaXType): Boolean;
var
  LM: TPasSemaModel;
  LDecl: Integer;
begin
  Result := False;
  if not XValid(AX) or (AX.Inst <> NIL_INST) then
    Exit;
  LM := Model(AX);
  if (LM.Symbols[AX.Sym].Kind <> skType) or (LM.Symbols[AX.Sym].Name <> '') then
    Exit;
  LDecl := LM.Symbols[AX.Sym].DeclNode;
  Result := (LDecl <> NIL_NODE) and (LDecl < Length(LM.Tree.Nodes)) and
    (LM.Tree.Nodes[LDecl].Kind = nkArrayType);
end;

function TSemaConvView.PtrConvKind(const AX: TSemaXType): TSemaConvKind;
var
  LC: TSemaXType;
  LM: TPasSemaModel;
begin
  Result := cnkNone;
  LC := Canon(AX);
  if not XValid(LC) then
    Exit;
  LM := Model(LC);
  if LM.Symbols[LC.Sym].Kind <> skBuiltinType then
    Exit;
  if (LM.Symbols[LC.Sym].NameLower = 'pchar') or
     (LM.Symbols[LC.Sym].NameLower = 'pwidechar') then
    Result := cnkPChar
  else if LM.Symbols[LC.Sym].NameLower = 'pansichar' then
    Result := cnkPAnsiChar;
end;

function TSemaConvView.ParConvKind(const AX: TSemaXType): TSemaConvKind;
begin
  if not XValid(AX) then
    Exit(cnkNone);
  case Cat(AX) of
    tcInteger, tcFloat, tcVariant, tcString, tcChar:
      Result := ConvKindOf(TypeOpFacts(AX));
    tcPointer:
      Result := PtrConvKind(AX);
  else
    Result := cnkNone;
  end;
end;

// The parameter's category for the rejections: a Byte or a record is not
// assignable to `TBytes`, or `MS.Write(B[0], N)` / `Stream.Write(Header,
// SizeOf(Header))` takes TStream's TBytes overload over the untyped one.
// Canon follows `TBytes = TArray<Byte>` to the instance, whose category is
// the array's; a dynamic array whose canonical type still has no category
// (tcUnknown, assignable to anything) is asked IsDynArray.
function TSemaConvView.ParCat(const APar,
  ACanonPar: TSemaXType): TSemaTypeCat;
begin
  Result := Cat(ACanonPar);
  if (Result = tcUnknown) and IsDynArray(APar) then
    Result := tcArray;
end;

function TSemaConvView.SetCtorRecordOp(const ARec: TSemaXType;
  out AQ: TSemaXType): Integer;
var
  LIter: Integer;
  LOp: TSemaImplicitOp;
  LQ: TSemaXType;
begin
  Result := -1;
  AQ := XNil;
  LIter := -1;
  while NextImplicit(ARec, LIter, LOp) do
  begin
    if not LOp.Single then
      Continue;
    if not XValid(LOp.Q) then
    begin
      Result := 0;
      Continue;
    end;
    LQ := Canon(LOp.Q);
    case Cat(LQ) of
      tcSet:
        begin
          AQ := LQ;
          Exit(1);
        end;
      tcUnknown:
        Result := 0;
    end;
  end;
end;

function TSemaConvView.OpenStringFit(const ACanonPar, ACanonArg: TSemaXType;
  AFixed: Boolean;
  var AFit, ARank: Integer): Boolean;
begin
  Result := not AFixed and XValid(ACanonPar) and XValid(ACanonArg) and
    (AFit > 0) and
    (Model(ACanonPar).Symbols[ACanonPar.Sym].Kind = skBuiltinType) and
    (Model(ACanonPar).Symbols[ACanonPar.Sym].NameLower = 'shortstring') and
    (Cat(ACanonArg) = tcString) and (ParConvKind(ACanonArg) = cnkShortString);
  if Result then
  begin
    AFit := 1;
    ARank := CRankLossless + 31;
  end;
end;

function TSemaConvView.EmptyCtorGenerality(const AElem: TSemaXType): Integer;
var
  LC: TSemaXType;
  LWhole: Boolean;
begin
  Result := 0;
  if not XValid(AElem) then
    Exit;
  LC := Canon(AElem);
  if not XValid(LC) then
    Exit;
  case Cat(LC) of
    tcClass, tcInterface:
      begin
        Result := HeritageDepth(LC, LWhole);
        if not LWhole or (Result < 0) then
          Exit(0);
        if Result > 15 then
          Result := 15;
        Exit(15 - Result);
      end;
    tcPointer:
      if IsUntypedPointer(LC) then
        Exit(7);
  end;
  case ParConvKind(LC) of
    cnkShortInt: Result := 8;
    cnkByte: Result := 9;
    cnkSmallInt: Result := 10;
    cnkWord: Result := 11;
    cnkInteger: Result := 12;
    cnkCardinal: Result := 13;
    cnkInt64: Result := 14;
    cnkUInt64: Result := 15;
    cnkSingle: Result := 4;
    cnkCurrency, cnkComp: Result := 5;
    cnkDouble: Result := 6;
    cnkExtended: Result := 6 + Ord(FWideExt);
    cnkUString, cnkChar: Result := 12;
    cnkWideString: Result := 11;
    cnkPChar: Result := 10;
    cnkAnsiString, cnkCodePage, cnkRawByteString: Result := 9;
    cnkShortString: Result := 8;
  end;
end;

procedure TSemaConvView.SubrangeConv(const AX: TSemaXType;
  var AConv: TSemaArgConv);
var
  LLo, LHi: Int64;
begin
  if (AConv.Kind <> cnkNone) or not XValid(AX) then
    Exit;
  case Cat(AX) of
    tcInteger:
      if not AConv.Facts.IntConst and OrdRange(AX, LLo, LHi) then
        SubrangeArgConv(AConv, LLo, LHi);
    tcChar:
      if AConv.Facts.Cat = tcChar then
        AConv.Kind := cnkChar;
  end;
end;

function TSemaConvView.Conv(const ADst, ASrc: TSemaXType): TSemaConv;
begin
  Result := ConvCore(ADst, ASrc, True);
  // A type of a generic read in two frames - its open parameters on one
  // side, an instance's arguments on the other, or a type nested in it
  // (System.Net.Mime's TAcceptValueListBase<T>.InternalNegotiate passing
  // its own TMatchMode, the m2 gate) - does not compare here: no verdict.
  if (Result = TSemaConv.scNone) and
     (Open(ADst) or Open(ASrc) or NestedInGeneric(ADst) or
      NestedInGeneric(ASrc)) then
    Result := scMaybe;
end;

function TSemaConvView.ConvCore(const ADst, ASrc: TSemaXType;
  AUser: Boolean): TSemaConv;
const
  SCALARS = [tcInteger, tcFloat, tcBoolean, tcChar, tcString, tcEnum];
  STRUCTURED = [tcPointer, tcSet, tcArray, tcRecord, tcClass, tcInterface,
    tcProc, tcClassOf, tcFile];
var
  LD, LS: TSemaXType;
  D, S: TSemaTypeCat;
  LRank, LUserRank: Integer;
  LOps: Boolean;
begin
  if not XValid(ADst) or not XValid(ASrc) then
    Exit(scMaybe);
  LD := Canon(ADst);
  LS := Canon(ASrc);
  if not XValid(LD) or not XValid(LS) then
    Exit(scMaybe);
  if Same(LD, LS) then
    Exit(scIdentical);
  D := Cat(LD);
  S := Cat(LS);
  // An array on either side (ArrayConv: an array type is nominal, a dynamic
  // array goes to Pointer and Variant, Variant to a dynamic array).
  if MayArrayPair(D, S) then
    case ArrayConv(LD, LS, D, S, LRank) of
      -1: Exit(TSemaConv.scNone);
      1: Exit(scImplicit);
      2: Exit(scIdentical);
    end;
  if (D = tcUnknown) or (S = tcUnknown) then
    Exit(scMaybe);
  if (D = tcRecord) or (S = tcRecord) then
  begin
    if AUser then
    begin
      Result := UserConv(LD, LS, nil, LRank, LOps);
      if LOps then
        Exit;
    end;
    // No operator: a record converts to and from nothing but itself.
    Exit(TSemaConv.scNone);
  end;
  // Two enumerations convert when they are one: an enumeration and its
  // subranges, two subranges of one, whatever their ranges (2.6.1; m2 Set
  // X: TE := TES, TES := TES2 compile) - and not otherwise.
  if (D = tcEnum) and (S = tcEnum) then
  begin
    var LHostD := EnumHost(LD);
    var LHostS := EnumHost(LS);
    if not XValid(LHostD) or not XValid(LHostS) then
      Exit(scMaybe);
    if Same(LHostD, LHostS) then
      Exit(scImplicit);
    Exit(TSemaConv.scNone);
  end;
  // A Variant goes to the other Variant type, to IInterface / IUnknown /
  // IDispatch among the interfaces (VariantIntfRank), and to no character,
  // pointer, class, class reference, procedural type or set (6.3.1; m2 Sets
  // A, Y: a dynamic array and a record are decided above).
  if S = tcVariant then
    case D of
      tcVariant:
        Exit(scImplicit);
      tcInterface:
        if VariantIntfRank(Model(LD).Symbols[LD.Sym].NameLower) > 0 then
          Exit(scImplicit)
        else
          Exit(TSemaConv.scNone);
      tcChar, tcPointer, tcClass, tcClassOf, tcProc, tcSet:
        Exit(TSemaConv.scNone);
    end;
  // A Char and an AnsiChar value do not convert either way (m2 Set A; a
  // one-character literal, which goes to both, is the value's rule). A
  // character subrange has no conversion kind and converts as before.
  if (D = tcChar) and (S = tcChar) then
  begin
    var LKD := ParConvKind(LD);
    var LKS := ParConvKind(LS);
    if (LKD in [cnkChar, cnkAnsiChar]) and (LKS in [cnkChar, cnkAnsiChar]) and
       (LKD <> LKS) then
      Exit(TSemaConv.scNone);
  end;
  // A procedural value converts to procedural types alone - calling a
  // parameterless function is the value's rule, not its type's - and nothing
  // but a pointer and nil (above, below) to one: no class, class reference,
  // interface, set, array or Variant either way (m2 Sets A, Y).
  if (S = tcProc) and (D <> tcProc) then
    Exit(TSemaConv.scNone);
  // A `reference to` type is an interface (17.1.1): a class whose chain
  // lists it converts to it (`TImpl = class(TInterfacedObject, TRefF)` for
  // `TRefF = reference to function: IFoo`, a client unit in the m2 gate).
  if (D = tcProc) and (S = tcClass) then
  begin
    var LSig: TPasProcSig;
    if not ProcTypeSig(LD, LSig) or (LSig.Kind in [pkReference, pkUnknown]) then
      case Implements(LS, LD) of
        xdYes: Exit(scImplicit);
        xdUnknown: Exit(scMaybe);
      end;
  end;
  if (D = tcProc) and
     (S in [tcClass, tcClassOf, tcInterface, tcSet, tcArray, tcVariant]) then
    Exit(TSemaConv.scNone);
  // No class, interface or class reference goes to an array; an instance to
  // no class reference (m2 Set A; a TYPE NAME is a class reference - the
  // caller's, not the type's, rule).
  if (D = tcArray) and (S in [tcClass, tcInterface, tcClassOf]) then
    Exit(TSemaConv.scNone);
  if (D = tcClassOf) and (S = tcClass) then
    Exit(TSemaConv.scNone);
  // Two conversions an assignment and a lone parameter of a routine that is
  // not overloaded take, which an overload set never does (6.3.1, 5.1.1;
  // m2 Set A vs n8 Set L, Set Y): any pointer - typed, PChar - to any class
  // reference, an interface to the untyped Pointer. Not for a user
  // conversion's built-in parts (AUser False), which were probed as
  // arguments only.
  if AUser then
  begin
    if (D = tcClassOf) and (S = tcPointer) then
      Exit(scImplicit);
    if (D = tcPointer) and (S = tcInterface) and IsUntypedPointer(LD) then
      Exit(scImplicit);
  end;
  // A class, an interface, nil: RefConv (14.2.1, 6.3.1).
  if S in [tcNil, tcClass, tcInterface, tcPointer, tcClassOf] then
    case RefConv(LD, LS, D, S, LRank, LUserRank) of
      1: Exit(scImplicit);
      -1: Exit(TSemaConv.scNone);
    end;
  // Two procedural types: by their kinds and signatures (ProcKindsMeet,
  // ProcSigsMeet; 6.6.1, n5) - a `reference to` value goes to another
  // `reference to` type of its signature in an assignment.
  if (D = tcProc) and (S = tcProc) then
  begin
    var LDSig, LSSig: TPasProcSig;
    var LPConv: TSemaProcConv;
    if ProcTypeSig(LD, LDSig) and ProcTypeSig(LS, LSSig) then
    begin
      if ProcKindsMeet(LSSig.Kind, LDSig.Kind, LPConv) and
         ProcSigsMeet(LDSig, LSSig) then
        Exit(scImplicit);
      Exit(TSemaConv.scNone);
    end;
  end;
  // A set converts to a set whose base is of its family (SetsMeetT) and to
  // nothing else; nothing else converts to a set (2.4.1, 6.3.1; n4 Sets A,
  // D). A record's operators are decided above; a procedural type is left
  // alone (a parameterless function in a value position is called).
  if (D = tcSet) or (S = tcSet) then
  begin
    if (D = tcSet) and (S = tcSet) and SetsMeetT(LD, LS) then
      Exit(scImplicit);
    if (D <> tcProc) and (S <> tcProc) then
      Exit(TSemaConv.scNone);
  end;
  if S = tcNil then
  begin
    if (D in [tcPointer, tcClass, tcInterface, tcClassOf, tcProc,
              tcVariant]) or
       ((D = tcArray) and IsDynArray(LD)) then
      Exit(scImplicit);
    Exit(TSemaConv.scNone);
  end;
  if (D = tcVariant) and (S in SCALARS) then
    Exit(scImplicit);
  if (S = tcVariant) and (D in SCALARS) then
    Exit(scImplicit);
  case D of
    tcInteger:
      if S = tcInteger then
        Exit(scImplicit);
    tcFloat:
      if S in [tcInteger, tcFloat] then
        Exit(scImplicit);
    tcString:
      begin
        if S in [tcString, tcChar] then
          Exit(scImplicit);
        // PChar / PAnsiChar alone: a pointer type of the source's own to a
        // character is no string (`PC2 = ^Char`: E2010; n7 Set D).
        if S = tcPointer then
        begin
          if PtrConvKind(LS) <> cnkNone then
            Exit(scImplicit);
          Exit(TSemaConv.scNone);
        end;
      end;
    tcChar, tcBoolean:
      if S = D then
        Exit(scImplicit);
    tcPointer:
      if S = tcPointer then
        Exit(scImplicit);
  end;
  if (D in SCALARS) and (S in SCALARS) then
    Exit(TSemaConv.scNone);
  // A scalar and a structured type (a class, an array, a set, a record
  // without operators, a pointer, ...) never convert implicitly; the
  // exceptions - Variant, a PChar to a string - are handled above.
  if ((D in SCALARS) and (S in STRUCTURED)) or
     ((S in SCALARS) and (D in STRUCTURED)) then
    Exit(TSemaConv.scNone);
  Result := scMaybe;
end;

function TSemaConvView.RefConv(const ADst, ASrc: TSemaXType;
  D, S: TSemaTypeCat; out ARank, AUserRank: Integer;
  ATypedAddr: Boolean): Integer;
var
  LConv: TSemaRefConv;
  LRel: TPasDescent;
  LStep: Integer;
  LWhole: Boolean;
  LSig: TPasProcSig;

  // The untyped Pointer, a distinct copy `type Pointer` too (Vcl.Themes'
  // TStyleServicesHandle goes to a TStream as a Pointer does; n7 gate).
  function Untyped(const AX: TSemaXType): Boolean;
  var
    LM: TPasSemaModel;
  begin
    LM := Model(AX);
    Result := ((LM.Symbols[AX.Sym].Kind = skBuiltinType) and
      (LM.Symbols[AX.Sym].NameLower = 'pointer')) or
      (LM.Symbols[AX.Sym].Kind = skType) and IsUntypedPointer(AX);
  end;

begin
  ARank := 0;
  AUserRank := 0;
  LStep := 0;
  LRel := xdYes;
  case S of
    tcNil:
      case D of
        tcPointer:
          if Untyped(ADst) then
            LConv := rcNilPointer
          else
            LConv := rcNilTypedPointer;
        tcProc:
          begin
            // A `reference to` type is an interface (17.1): nil ranks it as
            // one of depth 1.
            LStep := ReferenceProc(ADst);
            if LStep < 0 then
              Exit(0);
            LConv := rcNilProc;
            if LStep = 1 then
            begin
              LConv := rcNilIntf;
              LStep := 1;
            end
            else
              LStep := 0;
          end;
        // nil ranks a class or an interface by its depth - not known where
        // the ancestry cannot be walked to its root.
        tcClass:
          begin
            LConv := rcNilClass;
            LStep := HeritageDepth(ADst, LWhole);
            if not LWhole then
              Exit(0);
          end;
        tcInterface:
          begin
            LConv := rcNilIntf;
            LStep := HeritageDepth(ADst, LWhole);
            if not LWhole then
              Exit(0);
          end;
        tcClassOf:
          LConv := rcNilClassRef;
        tcArray:
          if IsDynArray(ADst) then
            LConv := rcNilDynArray
          else
            Exit(-1);
        // nil is no Variant, no string, no number (n3 Set A: E2250).
        tcVariant, tcString, tcInteger, tcFloat, tcBoolean, tcChar, tcEnum,
        tcSet:
          Exit(-1);
      else
        Exit(0);
      end;
    tcClass:
      case D of
        tcClass:
          begin
            LConv := rcClassUp;
            LRel := DescentDist(ASrc, ADst, LStep);
          end;
        tcInterface:
          begin
            LConv := rcClassIntf;
            LRel := Implements(ASrc, ADst);
            if LRel = xdYes then
              LStep := HeritageDepth(ADst, LWhole);
          end;
        tcPointer:
          if Untyped(ADst) then
            LConv := rcClassPointer
          else
            Exit(-1);
        tcVariant:
          Exit(-1);
      else
        Exit(0);
      end;
    tcInterface:
      case D of
        tcInterface:
          begin
            LConv := rcIntfUp;
            LRel := DescentDist(ASrc, ADst, LStep);
          end;
        tcVariant:
          LConv := rcIntfVariant;
        // An interface reaches no class, no pointer (n3 Set A).
        tcClass, tcPointer, tcClassOf:
          Exit(-1);
      else
        Exit(0);
      end;
    // An untyped Pointer value - a variable, `@X` (6.3.1; n3 Set C, n5 Set
    // B): a typed pointer, a plain procedural type, a class (deeper first,
    // a class reference between TObject and the rest); no interface, method
    // pointer, `reference to` type or Variant.
    tcPointer:
      begin
        // A typed pointer value (n7 Sets A, T): the untyped Pointer; under
        // {$T+} another typed pointer of its base, under {$T-} none (a
        // typed pointer type is nominal, 10.1.2); nothing else - no class,
        // class reference, procedural type, array, interface. A PChar's
        // conversions to the strings are ConvRank's, decided before.
        if not Untyped(ASrc) then
        begin
          case D of
            tcPointer:
              if Untyped(ADst) then
                LConv := rcTypedPointer
              else
                case TypedPointersMeet(ADst, ASrc, ATypedAddr) of
                  1: LConv := rcTypedSameBase;
                  -1: Exit(-1);
                else
                  Exit(0);
                end;
            // A PChar / PAnsiChar to a string is the ranking's; no other
            // pointer to a character is a string (`PC2 = ^Char`: E2010).
            tcString:
              if PtrConvKind(ASrc) <> cnkNone then
                Exit(0)
              else
                Exit(-1);
            tcClass, tcClassOf, tcProc, tcArray, tcInterface, tcVariant,
            tcInteger, tcFloat, tcBoolean, tcChar, tcEnum, tcSet:
              Exit(-1);
          else
            Exit(0);
          end;
          ARank := RefConvRank(LConv, 0) - RefRankShift(LConv);
          AUserRank := RefUserRank(LConv);
          Exit(1);
        end;
        case D of
          tcPointer:
            LConv := rcPtrTypedPointer;
          tcProc:
            begin
              if not ProcTypeSig(ADst, LSig) then
                Exit(0);
              if LSig.Kind <> pkPlain then
                Exit(-1);
              LConv := rcPtrProc;
            end;
          tcClass:
            begin
              LConv := rcPtrClass;
              LStep := HeritageDepth(ADst, LWhole);
            end;
          tcClassOf:
            LConv := rcPtrClassRef;
          tcInterface, tcVariant, tcInteger, tcFloat, tcBoolean, tcChar,
          tcEnum, tcSet:
            Exit(-1);
        else
          Exit(0);
        end;
      end;
    // A class reference value (n7): its ancestors' class references, the
    // nearer first, then the untyped Pointer; no typed pointer, class,
    // interface, procedural type, Variant or scalar.
    tcClassOf:
      case D of
        tcClassOf:
          begin
            var LSrcT := Canon(ClassRefTarget(ASrc));
            var LDstT := Canon(ClassRefTarget(ADst));
            if not XValid(LSrcT) or not XValid(LDstT) or Open(LSrcT) or
               Open(LDstT) then
              Exit(0);
            LConv := rcClassRefUp;
            LRel := DescentDist(LSrcT, LDstT, LStep);
          end;
        tcPointer:
          if Untyped(ADst) then
            LConv := rcClassRefPointer
          else
            Exit(-1);
        tcClass, tcInterface, tcProc, tcVariant, tcInteger, tcFloat, tcArray,
        tcBoolean, tcChar, tcString, tcEnum, tcSet:
          Exit(-1);
      else
        Exit(0);
      end;
  else
    Exit(0);
  end;
  case LRel of
    xdNo:
      Exit(-1);
    xdUnknown:
      Exit(0);
  end;
  ARank := RefConvRank(LConv, LStep) - RefRankShift(LConv);
  AUserRank := RefUserRank(LConv);
  Result := 1;
end;

function TSemaConvView.UserConv(const ADst, ASrc: TSemaXType;
  AConv: PSemaArgConv; out ARank: Integer; out AOps: Boolean): TSemaConv;
var
  LMaybe, LAny: Boolean;
  LBest: Integer;

  // One built-in leg: AFrom (the argument AConv when given, else a variable
  // of type AFromX) to ATo. -1 no conversion, else its user rank; ALeg the
  // leg's own verdict (ConvCore without the user conversions).
  function LegRank(const AToX, AFromX: TSemaXType; AFrom: PSemaArgConv;
    out ALeg: TSemaConv): Integer;
  var
    LArg: TSemaArgConv;
    LTo: TSemaConvKind;
    LRaw: Integer;
  begin
    ALeg := ConvCore(AToX, AFromX, False);
    // A string literal goes to PChar / PAnsiChar, a string variable does
    // not: the ranking below decides (n7 Set A: `'abc'` for TRpc).
    if (ALeg = TSemaConv.scNone) and (AFrom <> nil) and
       (AFrom.Kind in [cnkStrLit, cnkCharLit]) and
       (ParConvKind(AToX) in [cnkPChar, cnkPAnsiChar]) then
      ALeg := scImplicit;
    if ALeg = TSemaConv.scNone then
      Exit(-1);
    if AFrom <> nil then
      LArg := AFrom^
    else
      LArg := VarConv(AFromX);
    LTo := ParConvKind(AToX);
    if (LArg.Kind = cnkNone) or (LTo = cnkNone) then
    begin
      // A value the ranking does not cover (a class, a record, nil): under
      // its built-in conversions of rank 0 (a class to its ancestor, nil
      // to a pointer) - one lossless level, or its own type; a reference
      // conversion by RefUserRank (a class to Pointer below a class to its
      // ancestor; nil to a pointer above nil to a class).
      // A PChar the ranking covers keeps its own scale: through Pointer it
      // is a user conversion of the user tier, above its lossy AnsiString
      // (n7 Set B: F(TRp) with `Implicit(A: Pointer)` over F(AnsiString)).
      if ALeg = scIdentical then
        Exit(UserConvRank(7, 0) - CRankLossless);
      if RefConv(AToX, AFromX, Cat(AToX), Cat(AFromX), LRaw,
         Result) = 1 then
      begin
        if LArg.Kind <> cnkNone then
          Inc(Result, CRankLossless);
        Exit;
      end;
      Exit(UserConvRank(2, 0) - CRankLossless);
    end;
    LRaw := ConvRawRank(LArg, LTo, FWideExt);
    if LRaw <= 0 then
    begin
      // The ranking refuses it (Char / AnsiChar, a PChar for a Variant).
      ALeg := TSemaConv.scNone;
      Exit(-1);
    end;
    Result := UserConvRank(UserConvLevel(LArg, LTo, FWideExt), LRaw);
  end;

  procedure Consider(const AOwner: TSemaXType);
  var
    LIter, LRank, LRank2: Integer;
    LOp: TSemaImplicitOp;
    LQ, LR: TSemaXType;
    LPre, LPost: TSemaConv;
  begin
    if Cat(AOwner) <> tcRecord then
      Exit;
    // Walked in declaration order, not looked up by name: a member that
    // shares the operator's name owns the name (9.3.1).
    LIter := -1;
    while NextImplicit(AOwner, LIter, LOp) do
    begin
      AOps := True;
      if not LOp.Single then
        Continue;
      LQ := LOp.Q;
      LR := LOp.R;
      if not XValid(LQ) or not XValid(LR) then
      begin
        LMaybe := True;
        Continue;
      end;
      LQ := Canon(LQ);
      LR := Canon(LR);
      // The argument to the operator's parameter, then its result to the
      // wanted type; one of the two is the record itself.
      LRank := LegRank(LQ, ASrc, AConv, LPre);
      if LPre = TSemaConv.scNone then
        Continue;
      LRank2 := LegRank(ADst, LR, nil, LPost);
      if LPost = TSemaConv.scNone then
        Continue;
      if (LPre = scMaybe) or (LPost = scMaybe) then
      begin
        LMaybe := True;
        Continue;
      end;
      // The leg that converts carries the rank: the argument's to the
      // parameter, or (the parameter being the record) the result's; when
      // neither converts, the better of the two (an Integer for
      // `Implicit(A: Integer)`, a record for `Implicit(A: R): string` to a
      // string parameter).
      if (LPre = scIdentical) and (LPost <> scIdentical) then
        LRank := LRank2
      else if (LPre = scIdentical) and (LRank2 > LRank) then
        LRank := LRank2;
      LAny := True;
      if LRank > LBest then
        LBest := LRank;
    end;
  end;

begin
  Result := TSemaConv.scNone;
  ARank := 0;
  AOps := False;
  if not XValid(ADst) or not XValid(ASrc) or Same(ADst, ASrc) then
    Exit;
  // A side of no known category - a generic parameter (`From<T>(const
  // Value: T)` before its frame is applied) - may be anything.
  if (Cat(ADst) = tcUnknown) or (Cat(ASrc) = tcUnknown) or
     (Model(ADst).Symbols[ADst.Sym].Kind = skGenericParam) or
     (Model(ASrc).Symbols[ASrc.Sym].Kind = skGenericParam) then
    Exit(scMaybe);
  LMaybe := False;
  LAny := False;
  LBest := -MaxInt;
  Consider(ADst);
  Consider(ASrc);
  if LAny then
  begin
    ARank := LBest;
    Result := scImplicit;
  end
  else if LMaybe then
    Result := scMaybe;
end;

{ Are the array types ACanonPar and ACanonArg (canonical; APDyn / AADyn
  whether each is a dynamic array, IsDynArray) one type - ArrayArgFit's
  AIdentity: 1 one, -1 two, 0 not known. An array type is nominal (8.1.1):
  two declarations are two types even of one shape, and a static and a
  dynamic array are always two. A dynamic array declared in a generic type
  and instantiated (Inst set: TArray<Integer>, TStringDynArray, a
  `TG<Integer>.TDyn` for `TDyn = array of T`) is one type with every such
  instance of its element (n6 Set C) and another than a plain declaration
  of it (TDA = array of Integer). Two arrays of different elements are two
  types. A side that mentions an open generic parameter (Open), or whose
  element is not read (a seeded TArray / TBytes), is not known. }
function TSemaConvView.ArrayIdentity(const ACanonPar, ACanonArg: TSemaXType;
  APDyn, AADyn: Boolean): Integer;
var
  LPE, LAE: TSemaXType;
  LPGen, LAGen: Boolean;
begin
  Result := 0;
  if not XValid(ACanonPar) or not XValid(ACanonArg) then
    Exit;
  if Same(ACanonPar, ACanonArg) then
    Exit(1);
  if Open(ACanonPar) or Open(ACanonArg) then
    Exit;
  if APDyn <> AADyn then
    Exit(-1);
  // An array type written inline is its declaration's alone (8.1.1),
  // whatever its element - one of several dimensions has none to read.
  if AnonArray(ACanonPar) or AnonArray(ACanonArg) then
    Exit(-1);
  // Two static array types are one only as one symbol - no instance of a
  // generic dynamic array is among them - whatever their elements; the
  // element of a multi-dimensional one is a row no symbol names (8.1.2:
  // `T2 = array[0..1, 0..2] of Integer` and `T2c` of the same text are two).
  if not APDyn and not AADyn and IsStaticArray(ACanonPar) and
     IsStaticArray(ACanonArg) then
    Exit(-1);
  LPE := ArrayElem(ACanonPar);
  LAE := ArrayElem(ACanonArg);
  if not XValid(LPE) or not XValid(LAE) then
    Exit;
  LPE := Canon(LPE);
  LAE := Canon(LAE);
  if not XValid(LPE) or not XValid(LAE) or Open(LPE) or Open(LAE) then
    Exit;
  if not Same(LPE, LAE) then
    Exit(-1);
  LPGen := APDyn and (ACanonPar.Inst <> NIL_INST);
  LAGen := AADyn and (ACanonArg.Inst <> NIL_INST);
  if LPGen and LAGen then
    Exit(1);
  Result := -1;
end;

{ ArrayArgFit (6.3.1, n6) for a value of the canonical type ACanonArg
  against ACanonPar, whose categories the caller read (AParCat, AArgCat; a
  dynamic array may read tcUnknown): each side's shape (IsDynArray,
  IsStaticArray), whether the array side is a static array of a character
  (a string too), a PChar / PAnsiChar parameter, and for two arrays their
  identity (ArrayIdentity). -2 when neither side is an array, or the pair
  is not the rule's. ArgFitCanon's and ConvCore's one reading. }
function TSemaConvView.ArrayConv(const ACanonPar, ACanonArg: TSemaXType;
  AParCat, AArgCat: TSemaTypeCat; out ARank: Integer): Integer;
var
  LPDyn, LPStatic, LADyn, LAStatic, LCharArr, LCharPtr: Boolean;
  LIdent: Integer;
  LElem: TSemaXType;
begin
  ARank := 0;
  LPDyn := False;
  LPStatic := False;
  LADyn := False;
  LAStatic := False;
  // A category not read may be a dynamic array (a generic instance); a
  // static array always reads tcArray.
  if AParCat = tcArray then
  begin
    LPDyn := IsDynArray(ACanonPar);
    LPStatic := not LPDyn and IsStaticArray(ACanonPar);
  end
  else if (AParCat = tcUnknown) and IsDynArray(ACanonPar) then
  begin
    LPDyn := True;
    AParCat := tcArray;
  end;
  if AArgCat = tcArray then
  begin
    LADyn := IsDynArray(ACanonArg);
    LAStatic := not LADyn and IsStaticArray(ACanonArg);
  end
  else if (AArgCat = tcUnknown) and IsDynArray(ACanonArg) then
  begin
    LADyn := True;
    AArgCat := tcArray;
  end;
  if (AParCat <> tcArray) and (AArgCat <> tcArray) then
    Exit(-2);
  LCharArr := False;
  LElem := XNil;
  if LAStatic then
    LElem := ArrayElem(ACanonArg)
  else if LPStatic and (AArgCat = tcString) then
    LElem := ArrayElem(ACanonPar);
  if XValid(LElem) then
    LCharArr := Cat(Canon(LElem)) = tcChar;
  LIdent := 0;
  if (AParCat = tcArray) and (AArgCat = tcArray) then
    LIdent := ArrayIdentity(ACanonPar, ACanonArg, LPDyn, LADyn);
  // The character pointer of the array's own element (6.3.1): an array of
  // Char goes to PChar and an array of AnsiChar to PAnsiChar, neither to
  // the other's - `StrLen(Buf)` over an `array[0..N] of Char` is the
  // PWideChar overload, not the PAnsiChar one declared before it.
  LCharPtr := LCharArr and (AParCat = tcPointer);
  if LCharPtr then
    case PtrConvKind(ACanonPar) of
      cnkPChar:
        LCharPtr := ParConvKind(Canon(LElem)) <> cnkAnsiChar;
      cnkPAnsiChar:
        LCharPtr := ParConvKind(Canon(LElem)) <> cnkChar;
    else
      LCharPtr := False;
    end;
  Result := ArrayArgFit(AParCat, AArgCat, LPDyn, LPStatic, LADyn, LAStatic,
    LCharArr, LCharPtr,
    (AParCat = tcPointer) and IsUntypedPointer(ACanonPar), LIdent, ARank);
  // Among string parameters of both widths a character array takes the
  // string of its own character (6.3.1): an `array[0..N] of Char` the
  // `string` overload of UpperCase / Trim beside System.AnsiStrings'
  // AnsiString one, an array of AnsiChar the AnsiString one (dcc64 37.0,
  // local/warnings/probe-b3 r02).
  if (Result = 1) and LCharArr and LAStatic and (AParCat = tcString) then
    case ParConvKind(Canon(LElem)) of
      cnkChar:
        if ParConvKind(ACanonPar) in [cnkAnsiString, cnkCodePage,
             cnkRawByteString, cnkShortString] then
          Dec(ARank, 2);
      cnkAnsiChar:
        if ParConvKind(ACanonPar) in [cnkUString, cnkWideString] then
          Dec(ARank, 2);
    end;
end;

{ Do the set types ADst and ASrc meet (SetsMeet over SetBase)? True when
  either base is not read. }
function TSemaConvView.SetsMeetT(const ADst, ASrc: TSemaXType): Boolean;
var
  LD, LS: TSemaSetBase;
  LDHost, LSHost, LExact: TSemaXType;
begin
  if not SetBase(ADst, LD, LDHost, LExact) or
     not SetBase(ASrc, LS, LSHost, LExact) then
    Exit(True);
  Result := SetsMeet(LD, LS, (LD.Cat <> tcEnum) or Same(LDHost, LSHost));
end;

function TSemaConvView.TypedPointersMeet(const ADst, ASrc: TSemaXType;
  ATypedAddr: Boolean): Integer;
var
  LDB, LSB: TSemaXType;
begin
  Result := 0;
  if not XValid(ADst) or not XValid(ASrc) or (ADst.Inst <> NIL_INST) or
     (ASrc.Inst <> NIL_INST) or NestedInGeneric(ADst) or
     NestedInGeneric(ASrc) then
    Exit;
  if not ATypedAddr then
    Exit(-1);
  LDB := Pointee(ADst);
  LSB := Pointee(ASrc);
  if not XValid(LDB) or not XValid(LSB) then
    Exit;
  LDB := Canon(LDB);
  LSB := Canon(LSB);
  if not XValid(LDB) or not XValid(LSB) or Open(LDB) or Open(LSB) then
    Exit;
  if Same(LDB, LSB) then
    Result := 1
  else
    Result := -1;
end;

function TSemaConvView.AddrArgFit(const ACanonPar, APointee: TSemaXType;
  ARoutine: Boolean; out ARank: Integer): Integer;
var
  LPB, LXB: TSemaXType;
begin
  ARank := 0;
  case Cat(ACanonPar) of
    tcPointer:
      begin
        if IsUntypedPointer(ACanonPar) then
        begin
          ARank := RefConvRank(rcTypedPointer, 0);
          Exit(1);
        end;
        LXB := XNil;
        if XValid(APointee) then
          LXB := Canon(APointee);
        if ARoutine or (XValid(LXB) and (Cat(LXB) = tcProc)) then
          Exit(-1);
        LPB := Pointee(ACanonPar);
        if XValid(LPB) then
          LPB := Canon(LPB);
        if not XValid(LPB) or not XValid(LXB) or Open(LPB) or Open(LXB) then
          Exit(-2);
        if not Same(LPB, LXB) then
          Exit(-1);
        ARank := RefConvRank(rcTypedSameBase, 0);
        Result := 1;
      end;
    tcRecord, tcUnknown:
      Result := -2;
  else
    Result := -1;
  end;
end;

function TSemaConvView.ProcSigsMeet(const A, B: TPasProcSig): Boolean;

  // Is the parameter's type written as a NAME - one type wherever it is
  // written? An inline `array of T` is a type of its own declaration.
  function NamedType(const S: TPasProcSig; P: Integer): Boolean;
  var
    LM: TPasSemaModel;
    LNode: Integer;
  begin
    LM := Model(XPlain(S.Mid, P));
    LNode := LM.Symbols[P].TypeNode;
    Result := (LNode <> NIL_NODE) and
      (LM.Tree.Nodes[LNode].Kind in [nkIdent, nkMember, nkTypeArgs]);
  end;

  // Readable and closed: a type that mentions an open generic parameter
  // (Open - `TArray<T>` of a generic method's `TGetListFunc<T>`, System.Rtti's
  // GetObjectListInVisOrder<T>(_GetDeclaredFields)) is not compared.
  function Comparable(const AX: TSemaXType): Boolean;
  begin
    Result := XValid(AX) and not Open(AX);
  end;

var
  LA, LB: TSemaXType;
  LMA, LMB: TPasSemaModel;
  LModeA, LModeB: Integer;
  LTypedA, LTypedB: Boolean;
begin
  Result := False;
  if (Length(A.Params) <> Length(B.Params)) or (A.IsFunc <> B.IsFunc) or
     ((A.Conv >= 0) and (B.Conv >= 0) and (A.Conv <> B.Conv)) then
    Exit;
  LMA := Model(XPlain(A.Mid, NIL_SYM));
  LMB := Model(XPlain(B.Mid, NIL_SYM));
  for var LI := 0 to High(A.Params) do
  begin
    LModeA := ParamModeOf(LMA, A.Params[LI]);
    LModeB := ParamModeOf(LMB, B.Params[LI]);
    if (LModeA >= 0) and (LModeB >= 0) and (LModeA <> LModeB) then
      Exit;
    // An untyped parameter (`const Buffer`) against a typed one.
    LTypedA := LMA.Symbols[A.Params[LI]].TypeNode <> NIL_NODE;
    LTypedB := LMB.Symbols[B.Params[LI]].TypeNode <> NIL_NODE;
    if LTypedA <> LTypedB then
      Exit;
    if LTypedA and NamedType(A, A.Params[LI]) and NamedType(B, B.Params[LI]) then
    begin
      LA := ParamType(A, A.Params[LI]);
      LB := ParamType(B, B.Params[LI]);
      if Comparable(LA) and Comparable(LB) and
         not Same(Canon(LA), Canon(LB)) then
        Exit;
    end;
  end;
  Result := not (A.IsFunc and Comparable(A.ResultX) and
    Comparable(B.ResultX) and
    not Same(Canon(A.ResultX), Canon(B.ResultX)));
end;

function TSemaConvView.ProcSigFit(const ADst, ASrc: TPasProcSig;
  out ARank: Integer): Integer;
var
  LConv: TSemaProcConv;
begin
  ARank := 0;
  if not ProcKindsMeet(ASrc.Kind, ADst.Kind, LConv) or
     not ProcSigsMeet(ADst, ASrc) then
    Exit(-1);
  ARank := ProcConvRank(LConv);
  Result := 1;
end;

function TSemaConvView.ArgFitCanon(const AArgX, AParX, ACanonArgX,
  ACanonParX: TSemaXType; const ATree: TPasTree; ACore: Integer;
  AProcDesig, AClassRef: Boolean; AConv: PSemaArgConv;
  out ARank: Integer): Integer;
var
  LParCat, LArgCat: TSemaTypeCat;
  LTarget: TSemaXType;
  LRank, LUserRank, LDist: Integer;
  LUser: TSemaConv;
  LOps: Boolean;
  LPLo, LPHi: Int64;
  LParKind: TSemaConvKind;
begin
  Result := 0;
  ARank := 0;
  if not XValid(AParX) then
    Exit;
  // A class REFERENCE (the caller says which nodes are one) fits a `class
  // of` its class or an ancestor names, and nothing that wants an instance,
  // a record, a scalar or an interface.
  if AClassRef and XValid(AArgX) and (Cat(ACanonArgX) = tcClass) then
  begin
    case Cat(ACanonParX) of
      tcClassOf:
        begin
          LTarget := Canon(ClassRefTarget(ACanonParX));
          if XValid(LTarget) then
          begin
            if Same(LTarget, ACanonArgX) then
              Result := 2
            else if DescentDist(ACanonArgX, LTarget, LDist) = xdYes then
              Result := 1
            else if Model(LTarget).Symbols[LTarget.Sym].Kind <>
                    skGenericParam then
              Result := -1;
          end;
        end;
      tcClass, tcRecord, tcInterface, tcInteger, tcFloat, tcBoolean,
      tcChar, tcString, tcEnum, tcSet, tcArray:
        Result := -1;
    end;
    Exit;
  end;
  // An interface TYPE NAME is its GUID (14.1.1): it converts to TGUID and
  // through it to a record whose Implicit takes one (`Supports(X, IFoo)`),
  // to nothing else - not to the interface itself, IInterface, a Pointer
  // or a Variant (local/type-conv-2026-11/n3 Set A: E2250).
  if AClassRef and XValid(AArgX) and (Cat(ACanonArgX) = tcInterface) then
  begin
    case Cat(ACanonParX) of
      tcUnknown:
        Result := 0;
      tcRecord:
        if IsGuidType(ACanonParX) then
          Result := 2
        else
        begin
          var LGuid: TSemaXType;
          case GuidType(AArgX, LGuid) of
            1:
              begin
                Result := -1;
                case UserConv(ACanonParX, LGuid, nil, LRank, LOps) of
                  scImplicit:
                    begin
                      ARank := LRank;
                      Result := 1;
                    end;
                  scMaybe:
                    Result := 0;
                end;
              end;
            -1:
              Result := -1;
          end;
        end;
    else
      Result := -1;
    end;
    Exit;
  end;
  // An ANONYMOUS METHOD LITERAL rejects the candidate outright, and it is
  // the only mismatch that does. `TThread.Synchronize(nil, procedure ...
  // end)` fits BOTH the public `(const AThread: TThread; AThreadProc:
  // TThreadProcedure)` and the PRIVATE `(ASyncRec: PSynchronizeRecord;
  // QueueEvent: Boolean = False; ForceQueue: Boolean = False)` on arity,
  // `nil` scores the same against either first parameter, and the first
  // candidate - the private one - won the tie. 41 of bigflat's 111 false
  // E2361 came from that single pair.
  //
  // Deliberately SYNTACTIC and not a general type-mismatch rejection. A
  // written-out `procedure ... end` is a value of procedural type and
  // nothing else, so this is provable at the node; a general "the types do
  // not fit" rule is not, and would have to answer for record `Implicit`
  // operators, Variant, untyped parameters, and the rule that a
  // PARAMETERLESS function reference in a value position is CALLED (which
  // is why a tcProc argument in general may legitimately meet a Boolean
  // parameter - see the E2012 entry). A literal cannot be called that way.
  // The same holds for a `[...]` against a parameter it cannot be passed
  // to - a string, a scalar, a class (IsBracketToScalar).
  if (ACore <> NIL_NODE) and ArgShapeRejects(ATree.Nodes[ACore].Kind,
     AProcDesig, Cat(ACanonParX),
     Model(AParX).Symbols[AParX.Sym].Kind = skGenericParam) then
    Exit(-1);
  // A `[...]` goes to no static array and to a record only through an
  // Implicit from a set type its elements fit - not TGUID, a record without
  // one, nor an Implicit from a dynamic or static array; that one ranks as
  // a user conversion, below an untyped parameter (lane-d Set B).
  if (ACore <> NIL_NODE) and (ATree.Nodes[ACore].Kind = nkSetCtor) and
     (Model(AParX).Symbols[AParX.Sym].Kind <> skGenericParam) then
    case Cat(ACanonParX) of
      tcArray:
        if IsStaticArray(ACanonParX) then
          Exit(-1);
      tcRecord:
        begin
          var LQ: TSemaXType;
          case SetCtorRecordOp(ACanonParX, LQ) of
            -1: Exit(-1);
            0: Exit(0);
          end;
          if XValid(AArgX) and (Cat(Canon(AArgX)) = tcSet) and
             not SetsMeetT(LQ, Canon(AArgX)) then
            Exit(-1);
          ARank := CCtorUserRank;
          Exit(1);
        end;
    end;
  if not XValid(AArgX) then
    Exit;
  // A number, Variant or string against one: dcc's ranking of the
  // conversion (ConvRank), read for the conversion fit below.
  // Between variables of the same type that is the exact match, decided
  // first: the most common pair needs no parameter kind (ParConvKind). An
  // integer constant and a real one are no type's exact match (ConvRank
  // ranks them by value): `F(5)` takes F(Byte) over F(Integer), its
  // literal's type here.
  LRank := -1;
  if (AConv <> nil) and (AConv.Kind <> cnkNone) then
  begin
    if not (AConv.Facts.IntConst and not AConv.TypedConst or
            AConv.Facts.RealLit or AConv.OpRange or AConv.AnsiElem) and
       (Same(AParX, AArgX) or Same(ACanonParX, ACanonArgX)) then
      Exit(2);
    // The parameter's kind, read once for the rules of this block: it is
    // the type's alone (its category and operator facts), and not cheap.
    LParKind := ParConvKind(ACanonParX);
    LRank := ConvRank(AConv^, LParKind, FWideExt);
    if AConv.AnsiElem and (LParKind = cnkAnsiChar) then
      LRank := (ConvRank(AConv^, cnkAnsiString, FWideExt) +
        ConvRank(AConv^, cnkShortString, FWideExt)) div 2;
    // A parameter of a SUBRANGE type has no conversion kind of its own: an
    // integer one ranks with the integers of its size (SubrangeParRawRank),
    // a character one as a Char - `F(C)` for a Char takes F(TSubC) for
    // `'a'..'z'` over F(string) (lane-d Sets D, P).
    if (LRank < 0) and (LParKind = cnkNone) then
      case Cat(ACanonParX) of
        tcInteger:
          if OrdRange(ACanonParX, LPLo, LPHi) then
            LRank := ConvTier(AConv^, cnkNone,
              SubrangeParRawRank(AConv^, LPLo, LPHi, FWideExt), FWideExt);
        tcChar:
          LRank := ConvRank(AConv^, cnkChar, FWideExt);
      end;
    // A PChar reaches no ShortString parameter in an overload set, though a
    // lone one takes it; a PAnsiChar does (6.3.1; n1 Set S, m2 Set N, lane-d
    // Set S).
    if (AConv.Kind = cnkPChar) and (LParKind = cnkShortString) then
      Exit(-1);
    // A ShortString for a `string[N]` may lose characters: below Variant,
    // an untyped parameter and the other string kinds (lane-d Set S).
    if (AConv.Kind = cnkShortString) and (LRank > 0) and
       (LParKind = cnkShortString) and
       not Same(ACanonParX, ACanonArgX) and XValid(ACanonArgX) and
       (Model(ACanonArgX).Symbols[ACanonArgX.Sym].Kind = skBuiltinType) and
       (Model(ACanonParX).Symbols[ACanonParX.Sym].Kind <> skBuiltinType) then
      LRank := CRankLossy + 1;
  end;
  // An enumeration value for an enumeration of its host: its own range or
  // a wider one (the host, a subrange holding it) is a conversion losing
  // nothing - above an untyped parameter and Variant (`F(SE)` for an
  // `e1..e2` takes F(TE) over F(const A); lane-d Set D).
  if (LRank < 0) and XValid(AArgX) and (Cat(ACanonParX) = tcEnum) and
     (Cat(ACanonArgX) = tcEnum) and not Same(AParX, AArgX) and
     not Same(ACanonParX, ACanonArgX) then
  begin
    var LHostP := EnumHost(ACanonParX);
    var LHostA := EnumHost(ACanonArgX);
    var LALo, LAHi: Int64;
    if XValid(LHostP) and XValid(LHostA) and Same(LHostP, LHostA) and
       (not OrdRange(ACanonParX, LPLo, LPHi) or
        OrdRange(ACanonArgX, LALo, LAHi) and (LALo >= LPLo) and
        (LAHi <= LPHi)) then
    begin
      ARank := CRankLossless + 16;
      Exit(1);
    end;
  end;
  // A one-character literal is a Char constant (IsCharLiteralExpr -
  // through parentheses and both branches of an inline `if`, every
  // piece of `#13#10` counted): a `Char` parameter fits it best, a
  // string one next (the literal's own type here), an AnsiChar one
  // least - 'a' takes F(WideChar) over F(AnsiChar) and F(string) over
  // F(AnsiChar), either order (local/probe-b31 O2, probe-b32 P1).
  if (Cat(ACanonParX) = tcChar) and (ACore <> NIL_NODE) and
     IsCharLiteralExpr(ATree, ACore) then
  begin
    if PasBuiltinIsChar(Model(ACanonParX), ACanonParX.Sym, FPlatform) then
      Exit(3);
    if LRank > 0 then
      ARank := LRank;
    Exit(1);
  end;
  // A ranked conversion is a conversion fit of that rank. The rejections
  // below never apply to a pair the ranking takes.
  if LRank > 0 then
  begin
    ARank := LRank;
    Exit(1);
  end;
  // Not the same SYMBOL - but it may still be the same TYPE reached
  // through an alias, and the two sides are read in different units
  // by construction. `LayoutUnitsToPixels` in
  // dxDocumentLayoutUnitConverter is declared for TSize, TPoint and
  // TRect at one arity; a TRect argument matched none of them by
  // symbol, all three scored 0, and the FIRST - TSize - won the tie.
  // The call then typed as TSize: a wrong binding that costs no
  // diagnostic until something reads a member off it (`.ToRectF` in
  // a suite's ruler unit). Canonicalized only after the cheap test has
  // already failed.
  if Same(AParX, AArgX) or Same(ACanonParX, ACanonArgX) then
    Exit(2);
  LParCat := ParCat(AParX, ACanonParX);
  LArgCat := Cat(ACanonArgX);
  // A set for a set (SetsMeetT): one conversion for every set whose base is
  // of the value's family, none for another - a set variable takes its own
  // type, then any set that meets it, all of one rank (n4 Set B).
  if (LParCat = tcSet) and (LArgCat = tcSet) then
  begin
    if SetsMeetT(ACanonParX, ACanonArgX) then
    begin
      ARank := CSetConvRank;
      Exit(1);
    end;
    Exit(-1);
  end;
  // A Variant for an interface: IDispatch, IInterface / IUnknown, nothing
  // else (VariantIntfRank, n8).
  if (LParCat = tcInterface) and (LArgCat = tcVariant) then
  begin
    ARank := VariantIntfRank(Model(ACanonParX).Symbols[
      ACanonParX.Sym].NameLower);
    if ARank > 0 then
      Exit(1);
    Exit(-1);
  end;
  // Two DIFFERENT record types REJECT the candidate, and so does an
  // ARRAY parameter against a record/class/interface argument or the
  // reverse (ArgStructRejects). The general "the types do not fit"
  // rule is still not attempted (see the note above), but these
  // corners are decidable: the one thing that could make them fit -
  // a `class operator Implicit`/`Explicit` - is a MEMBER, so it can
  // be looked for. The array one matters because a binding stops at
  // the FIRST declaration of a name: a derived interface that
  // declares only the `TArray<T>` overload of a method and INHERITS
  // the single-item one leaves the array overload as the only
  // candidate, fitting on arity; rejecting it is what lets the
  // "nothing in the type's own chain fits, so this means an
  // INHERITED routine" fallback do its job. `nil` and untyped
  // arguments never reach here - they are tcNil/tcUnknown.
  //
  // A record with `class operator Implicit` on either side converts as
  // its operators say (UserConv): a user conversion of its rank, or no
  // candidate when none of them takes the argument (`F(S)` for a string
  // against F(TRecInt) with `Implicit(A: Integer)`); `Explicit` is no
  // conversion here. Ranked against the built-in ones (6.3.1): a built-in
  // conversion losing nothing first, then the user one, then a lossy
  // built-in one - an Integer takes F(Double) over F(TRecInt), F(TRecInt)
  // over F(Byte).
  LOps := False;
  if (LParCat = tcRecord) or (LArgCat = tcRecord) then
  begin
    LUser := UserConv(ACanonParX, ACanonArgX, AConv, LRank, LOps);
    if LOps then
      case LUser of
        scImplicit:
          begin
            ARank := LRank;
            Exit(1);
          end;
        TSemaConv.scNone: Exit(-1);
      end;
  end;
  if ArgStructNeedsConv(LParCat, LArgCat) and
     ArgStructRejects(LParCat, LArgCat, LOps and (LParCat = tcRecord),
       LOps and (LArgCat = tcRecord)) then
    Exit(-1);
  // An array value against a typed parameter, a Variant, nil or a Pointer
  // against an array (ArrayArgFit, 6.3.1): an array type is nominal - a
  // second declaration of the element, a distinct copy, a static array of
  // the shape, a static array where a dynamic one is wanted (`Image.Read(
  // List^, N)` takes TStream's untyped Read, not the TBytes one) are each
  // out, the generic instances of one element one type (ArrayIdentity); a
  // dynamic array goes to Pointer, then Variant, a static one to neither.
  if MayArrayPair(LParCat, LArgCat) then
    case ArrayConv(ACanonParX, ACanonArgX, LParCat, LArgCat, LRank) of
      -1:
        Exit(-1);
      1:
        begin
          ARank := LRank;
          Exit(1);
        end;
      2:
        Exit(2);
    end;
  // A scalar where a class, an interface or a class reference is
  // wanted (IsScalarToReference); an enumeration where another
  // ordinal, a Boolean, a Char or a float is wanted, or the reverse
  // (ScalarEnumMismatch: `Seek(0, soCurrent)` takes Seek(Int64;
  // TSeekOrigin) over Seek(Longint; Word), local/probe-b31 O3); an
  // ordinal for an array.
  // An integer constant 0 written as a literal or folded from literals
  // (`0`, `$0`, `0 + 0`; a named constant is no such value) goes to every
  // pointer - a typed one above Pointer, both below Variant (ZeroPointerRank;
  // n7 Sets A, C: `K0` is E2010).
  if (LParCat = tcPointer) and (LArgCat = tcInteger) and (AConv <> nil) and
     AConv.Facts.IntConst and (AConv.Facts.IntValue = 0) and
     not AConv.TypedConst and (ACore <> NIL_NODE) and
     not (ATree.Nodes[ACore].Kind in [nkIdent, nkMember]) then
  begin
    ARank := ZeroPointerRank(not IsUntypedPointer(ACanonParX),
      ConvThreshold(AConv^, FWideExt));
    Exit(1);
  end;
  // A named TRUE string constant the ranking could not read (StrConstName;
  // a typed one, `KTS: string = 'abc'`, is a string variable that no
  // pointer takes - n8 Set L):
  // a conversion of no rank, as before the pointer rules.
  if (LParCat = tcPointer) and (AConv <> nil) and AConv.StrConstName then
    Exit(1);
  if ArgCatRejects(LParCat, LArgCat) then
    Exit(-1);
  // An instance where a class reference is wanted: `RegC(Self)` in
  // an instance method takes RegC(O: TObject) over RegC(C: TClass)
  // in either order (15.1.1, local/probe-park/b330 SP.dpr; audit
  // B3-30). A type name and a class method's Self, which are class
  // references, took the AClassRef branch above.
  if (LParCat = tcClassOf) and (LArgCat = tcClass) then
    Exit(-1);
  // A class instance, an interface, nil (RefConv, RefConvRank): a class
  // to its nearer ancestor over a farther one, over an interface it
  // implements, over Pointer; out where it does not convert - an unrelated
  // class, an interface no class of its chain lists (`ShowHint(Self)`), an
  // interface to a class or a pointer, nil to a Variant or a string; a
  // typed pointer to Pointer, under {$T+} at the argument to another of its
  // base; a class reference to its ancestors' (n7).
  if LArgCat in [tcNil, tcClass, tcInterface, tcPointer, tcClassOf] then
    case RefConv(ACanonParX, ACanonArgX, LParCat, LArgCat, LRank,
           LUserRank, (LArgCat = tcPointer) and (LParCat = tcPointer) and
           (ACore <> NIL_NODE) and
           (Length(ATree.Source.SwitchEvents) > 0) and
           ATree.Source.SwitchAt(ATree.Nodes[ACore].FirstToken, optT)) of
      -1:
        Exit(-1);
      1:
        begin
          ARank := LRank;
          Exit(1);
        end;
    end;
  // The rest is the one conversion test's (Conv): a conversion fit, or the
  // candidate out where the types do not convert - scNone is backed by
  // dcc's verdict (tests/ConvSmoke.dpr), so it rejects as an assignment
  // does (2.6.1), where it scored no evidence while a category table
  // answered.
  if Conv(AParX, AArgX) <> TSemaConv.scNone then
    Result := 1
  else
    Result := -1;
end;

type
  { The unit typer's facts for the one conversion rule set: this model's
    symbols, a handle being XPlain(0, Sym). What the unit does not declare
    is not bound here (NIL_SYM, an invalid handle), an ancestry walk leaving
    the unit is xdUnknown, a generic type is never instantiated (Inst is
    NIL_INST, every frame the open one). A thin adapter, by necessity: the
    typer runs before any project exists (see TSemaConvView). }
  TPasUnitConvView = class(TSemaConvView)
  private
    FT: TPasSemaTyper;
    function OpenSym(ASym, ADepth: Integer): Boolean;
  public
    constructor Create(ATyper: TPasSemaTyper);
    function Model(const AX: TSemaXType): TPasSemaModel; override;
    function Canon(const AX: TSemaXType): TSemaXType; override;
    function Cat(const AX: TSemaXType): TSemaTypeCat; override;
    function Open(const AX: TSemaXType): Boolean; override;
    function NestedInGeneric(const AX: TSemaXType): Boolean; override;
    function IsDynArray(const AX: TSemaXType): Boolean; override;
    function IsStaticArray(const AX: TSemaXType): Boolean; override;
    function ArrayElem(const AX: TSemaXType): TSemaXType; override;
    function IsUntypedPointer(const AX: TSemaXType): Boolean; override;
    function Pointee(const AX: TSemaXType): TSemaXType; override;
    function TypeOpFacts(const AX: TSemaXType): TSemaOpFacts; override;
    function VarConv(const AX: TSemaXType): TSemaArgConv; override;
    function ClassRefTarget(const AX: TSemaXType): TSemaXType; override;
    function DescentDist(const ADesc, ABase: TSemaXType;
      out ADist: Integer): TPasDescent; override;
    function Implements(const AClass, AIntf: TSemaXType): TPasDescent; override;
    function HeritageDepth(const AX: TSemaXType;
      out AWhole: Boolean): Integer; override;
    function EnumHost(const AX: TSemaXType): TSemaXType; override;
    function SetBase(const AX: TSemaXType; out ABase: TSemaSetBase;
      out AHost, AExact: TSemaXType): Boolean; override;
    function ProcTypeSig(const AX: TSemaXType;
      out ASig: TPasProcSig): Boolean; override;
    function ReferenceProc(const AX: TSemaXType): Integer; override;
    function ParamType(const ASig: TPasProcSig;
      AParam: Integer): TSemaXType; override;
    function NextImplicit(const AOwner: TSemaXType; var AIter: Integer;
      out AOp: TSemaImplicitOp): Boolean; override;
    function GuidType(const AFrom: TSemaXType;
      out AGuid: TSemaXType): Integer; override;
    function IsGuidType(const AX: TSemaXType): Boolean; override;
    function OrdRange(const AX: TSemaXType; out ALo, AHi: Int64): Boolean;
      override;
    function RefRankShift(AConv: TSemaRefConv): Integer; override;
  end;

// A symbol of the unit typer's model as a handle (XNil for NIL_SYM).
function UX(ASym: Integer): TSemaXType; inline;
begin
  Result := XPlain(0, ASym);
end;

constructor TPasUnitConvView.Create(ATyper: TPasSemaTyper);
begin
  inherited Create;
  FT := ATyper;
  FPlatform := ATyper.FPlatform;
  FWideExt := ATyper.FWideExt;
end;

function TPasUnitConvView.Model(const AX: TSemaXType): TPasSemaModel;
begin
  Result := FT.M;
end;

function TPasUnitConvView.Canon(const AX: TSemaXType): TSemaXType;
begin
  Result := AX;
  if XValid(AX) then
    Result := UX(FT.WeakAliasEnd(AX.Sym));
end;

function TPasUnitConvView.Cat(const AX: TSemaXType): TSemaTypeCat;
begin
  if not XValid(AX) then
    Exit(tcUnknown);
  Result := FT.CatOf(AX.Sym);
end;

// A generic parameter, or an array or pointer type of one: the only open
// types a unit's own symbols name (an instance is not built here).
function TPasUnitConvView.OpenSym(ASym, ADepth: Integer): Boolean;
var
  LDef: Integer;
begin
  Result := False;
  if (ASym = NIL_SYM) or (ADepth > 4) then
    Exit;
  ASym := FT.WeakAliasEnd(ASym);
  if ASym = NIL_SYM then
    Exit;
  if FT.M.Symbols[ASym].Kind = skGenericParam then
    Exit(True);
  if FT.M.Symbols[ASym].Kind <> skType then
    Exit;
  LDef := FT.TypeDefNode(ASym);
  if LDef = NIL_NODE then
    Exit;
  case FT.Kind(LDef) of
    nkArrayType:
      Result := OpenSym(FT.ElemTypeSym(PasArrayElemNode(FT.T, LDef)),
        ADepth + 1);
    nkPointerType:
      if FT.Child(LDef) <> NIL_NODE then
        Result := OpenSym(FT.Head(FT.Child(LDef)), ADepth + 1);
  end;
end;

function TPasUnitConvView.Open(const AX: TSemaXType): Boolean;
begin
  Result := XValid(AX) and OpenSym(AX.Sym, 0);
end;

function TPasUnitConvView.NestedInGeneric(const AX: TSemaXType): Boolean;
begin
  Result := False;   // one frame here: the open one
end;

function TPasUnitConvView.IsDynArray(const AX: TSemaXType): Boolean;
var
  LStatic, LCharArr: Boolean;
begin
  Result := False;
  if XValid(AX) then
    FT.ArrayShapeSym(AX.Sym, Result, LStatic, LCharArr);
end;

function TPasUnitConvView.IsStaticArray(const AX: TSemaXType): Boolean;
var
  LDyn, LCharArr: Boolean;
begin
  Result := False;
  if XValid(AX) then
    FT.ArrayShapeSym(AX.Sym, LDyn, Result, LCharArr);
end;

function TPasUnitConvView.ArrayElem(const AX: TSemaXType): TSemaXType;
var
  LDef: Integer;
begin
  Result := XNil;
  if not XValid(AX) then
    Exit;
  LDef := FT.ArrayDefOf(AX.Sym);
  if (LDef = NIL_NODE) or (FT.T.Nodes[LDef].Aux = 1) then
    Exit;
  Result := UX(FT.ElemTypeSym(PasArrayElemNode(FT.T, LDef)));
end;

function TPasUnitConvView.IsUntypedPointer(const AX: TSemaXType): Boolean;
begin
  Result := XValid(AX) and FT.IsPointerSym(AX.Sym);
end;

function TPasUnitConvView.Pointee(const AX: TSemaXType): TSemaXType;
begin
  Result := XNil;
  if XValid(AX) then
    Result := UX(FT.PointeeSym(AX.Sym));
end;

function TPasUnitConvView.TypeOpFacts(const AX: TSemaXType): TSemaOpFacts;
begin
  Result := FT.OpFacts(AX.Sym, NIL_NODE);
end;

function TPasUnitConvView.VarConv(const AX: TSemaXType): TSemaArgConv;
begin
  Result := Default(TSemaArgConv);
  if XValid(AX) then
  begin
    Result.Kind := FT.ConvKindSym(AX.Sym, NIL_NODE, True, Result.Facts);
    SubrangeConv(AX, Result);
  end;
end;

function TPasUnitConvView.ClassRefTarget(const AX: TSemaXType): TSemaXType;
begin
  Result := XNil;
  if XValid(AX) then
    Result := UX(FT.ClassRefTarget(AX.Sym));
end;

function TPasUnitConvView.DescentDist(const ADesc, ABase: TSemaXType;
  out ADist: Integer): TPasDescent;
var
  LCur, LNext, LBase: Integer;
begin
  ADist := -1;
  if not XValid(ADesc) or not XValid(ABase) then
    Exit(xdUnknown);
  LCur := FT.WeakAliasEnd(ADesc.Sym);
  LBase := FT.WeakAliasEnd(ABase.Sym);
  for var LN := 0 to 31 do
  begin
    if LCur = LBase then
    begin
      ADist := LN;
      Exit(xdYes);
    end;
    case FT.HeritageHop(LCur, LNext) of
      0: Exit(xdNo);
      -1: Exit(xdUnknown);
    end;
    LCur := LNext;
  end;
  Result := xdUnknown;
end;

function TPasUnitConvView.Implements(const AClass,
  AIntf: TSemaXType): TPasDescent;
var
  LCur, LNext, LDef, LItem, LSym, LIntf: Integer;
  LUnknown: Boolean;
begin
  if not XValid(AClass) or not XValid(AIntf) then
    Exit(xdUnknown);
  LUnknown := False;
  LCur := FT.WeakAliasEnd(AClass.Sym);
  LIntf := FT.WeakAliasEnd(AIntf.Sym);
  for var LN := 0 to 31 do
  begin
    LDef := FT.TypeDefNode(LCur);
    if (LDef <> NIL_NODE) and (FT.Kind(LDef) = nkClassType) then
    begin
      LItem := PasHeritageRef(FT.T, LDef);
      if LItem <> NIL_NODE then
        LItem := FT.Sib(LItem);
      while (LItem <> NIL_NODE) and
            (FT.Kind(LItem) in [nkIdent, nkMember, nkTypeArgs]) do
      begin
        LSym := NIL_SYM;
        if FT.Kind(LItem) <> nkTypeArgs then
          LSym := FT.WeakAliasEnd(FT.Head(LItem));
        if LSym = LIntf then
          Exit(xdYes);
        if LSym = NIL_SYM then
          LUnknown := True;
        LItem := FT.Sib(LItem);
      end;
    end;
    case FT.HeritageHop(LCur, LNext) of
      0:
        if LUnknown then
          Exit(xdUnknown)
        else
          Exit(xdNo);
      -1:
        Exit(xdUnknown);
    end;
    LCur := LNext;
  end;
  Result := xdUnknown;
end;

// The hops to the root of this unit's chain; whole when the walk reached a
// type with no heritage clause (TObject's or IInterface's child), not when
// it left the unit.
function TPasUnitConvView.HeritageDepth(const AX: TSemaXType;
  out AWhole: Boolean): Integer;
var
  LSym, LNext: Integer;
begin
  Result := 0;
  AWhole := False;
  if not XValid(AX) then
    Exit;
  LSym := AX.Sym;
  while Result < 15 do
    case FT.HeritageHop(LSym, LNext) of
      1:
        begin
          LSym := LNext;
          Inc(Result);
        end;
      0:
        begin
          AWhole := True;
          Exit;
        end;
    else
      Exit;
    end;
end;

function TPasUnitConvView.EnumHost(const AX: TSemaXType): TSemaXType;
begin
  Result := XNil;
  if XValid(AX) then
    Result := UX(FT.EnumHostOf(AX.Sym));
end;

function TPasUnitConvView.SetBase(const AX: TSemaXType;
  out ABase: TSemaSetBase; out AHost, AExact: TSemaXType): Boolean;
var
  LHost, LExact: Integer;
begin
  AHost := XNil;
  AExact := XNil;
  ABase := Default(TSemaSetBase);
  if not XValid(AX) then
    Exit(False);
  Result := FT.SetBaseOf(AX.Sym, ABase, LHost, LExact);
  AHost := UX(LHost);
  AExact := UX(LExact);
end;

function TPasUnitConvView.ProcTypeSig(const AX: TSemaXType;
  out ASig: TPasProcSig): Boolean;
begin
  if not XValid(AX) then
  begin
    ASig := Default(TPasProcSig);
    ASig.ResultX := XNil;
    ASig.Inst := NIL_INST;
    Exit(False);
  end;
  Result := FT.ProcTypeSigSym(AX.Sym, ASig);
end;

function TPasUnitConvView.ReferenceProc(const AX: TSemaXType): Integer;
var
  LDef: Integer;
begin
  Result := -1;
  if not XValid(AX) then
    Exit;
  LDef := FT.ProcTypeDefOf(AX.Sym);
  if LDef = NIL_NODE then
    Exit;
  if ProcTypeKind(FT.M, LDef) = pkReference then
    Result := 1
  else
    Result := 0;
end;

function TPasUnitConvView.ParamType(const ASig: TPasProcSig;
  AParam: Integer): TSemaXType;
begin
  Result := UX(FT.M.Symbols[AParam].TypeSym);
end;

function TPasUnitConvView.NextImplicit(const AOwner: TSemaXType;
  var AIter: Integer; out AOp: TSemaImplicitOp): Boolean;
var
  LScope, LSym: Integer;
  LParams: TArray<Integer>;
begin
  Result := False;
  AOp := Default(TSemaImplicitOp);
  if not XValid(AOwner) then
    Exit;
  LScope := FT.M.Symbols[AOwner.Sym].MemberScope;
  if LScope = NIL_SCOPE then
    Exit;
  while AIter + 1 < FT.M.Scopes[LScope].Symbols.Count do
  begin
    Inc(AIter);
    LSym := FT.M.Scopes[LScope].Symbols[AIter];
    if (FT.M.Symbols[LSym].Kind <> skRoutine) or
       (FT.M.Symbols[LSym].NameLower <> 'implicit') or
       (FT.M.RoutineHead(LSym) <> rhOperator) then
      Continue;
    LParams := FT.ParamsOf(FT.M.Symbols[LSym].MemberScope);
    AOp.Single := Length(LParams) = 1;
    AOp.Q := XNil;
    AOp.R := XNil;
    if AOp.Single then
    begin
      AOp.Q := UX(FT.WeakAliasEnd(FT.M.Symbols[LParams[0]].TypeSym));
      AOp.R := UX(FT.WeakAliasEnd(FT.M.Symbols[LSym].TypeSym));
    end;
    Exit(True);
  end;
end;

function TPasUnitConvView.GuidType(const AFrom: TSemaXType;
  out AGuid: TSemaXType): Integer;
begin
  AGuid := XNil;
  Result := 0;   // System's TGUID is no symbol of one unit
end;

function TPasUnitConvView.IsGuidType(const AX: TSemaXType): Boolean;
begin
  Result := XValid(AX) and (FT.M.Symbols[AX.Sym].NameLower = 'tguid') and
    (FT.CatOf(AX.Sym) = tcRecord);
end;

{ A parameter of another unit has no category here and ranks 0 (no
  evidence), so a conversion that may rank below such a one - a class to an
  interface or to Pointer (TObject, another unit's ancestor, wins over
  both), an interface to Variant, a class reference to Pointer - ranks below
  0 here, above the user conversions. }
function TPasUnitConvView.OrdRange(const AX: TSemaXType; out ALo,
  AHi: Int64): Boolean;
var
  LF: TSemaOrdFacts;
begin
  ALo := 0;
  AHi := 0;
  if not XValid(AX) then
    Exit(False);
  LF := FT.OrdFacts(NIL_NODE, AX.Sym);
  Result := LF.HasRange;
  if Result then
  begin
    ALo := LF.Lo;
    AHi := LF.Hi;
  end;
end;

function TPasUnitConvView.RefRankShift(AConv: TSemaRefConv): Integer;
begin
  if AConv in [rcClassIntf, rcClassPointer, rcIntfVariant,
     rcClassRefPointer] then
    Result := 32
  else
    Result := 0;
end;

function StrLitUnitsUpTo(const ATree: TPasTree; ANode, ACap: Integer): Integer;

  // The units of the escape token AText (`#nnn`, `#$hh`, `#%bbb`): one,
  // two when the value needs a surrogate pair, -1 when it is no number. By
  // its text, and out of line: the string is a managed local, and a quoted
  // token - nearly every one - is counted where it stands.
  function EscapeUnits(AText: PChar; ALen: Integer): Integer;
  var
    LTxt: string;
    LU: UInt64;
  begin
    SetString(LTxt, AText, ALen);
    LTxt := StringReplace(LTxt, '_', '', [rfReplaceAll]);
    LTxt := Copy(LTxt, 2, MaxInt);
    if (LTxt <> '') and (LTxt[1] = '%') then
      Result := 1   // a binary escape is at most 8 bits in practice
    else if not TryStrToUInt64(LTxt, LU) then
      Result := -1
    else if LU > $FFFF then
      Result := 2
    else
      Result := 1;
  end;

var
  LText: PChar;
  LTok, LLen, LIdx, LUnits: Integer;
  LSkipLetter: Boolean;
begin
  Result := 0;
  LSkipLetter := False;
  for LTok := ATree.Nodes[ANode].FirstToken to ATree.Nodes[ANode].LastToken do
  begin
    if (LTok < 0) or (LTok > High(ATree.Source.Visible)) then
      Exit(-1);
    if LSkipLetter then
    begin
      LSkipLetter := False;
      Continue;
    end;
    // The token's own characters (0-based), no copy of them.
    ATree.Source.VisibleSlice(LTok, LText, LLen);
    if LLen <= 0 then
      Exit(-1);
    if LText[0] = '^' then
    begin
      // Caret char (B.6.2): `^[` is one token, `^M` is `^` plus a one-letter
      // identifier token - one unit either way.
      LSkipLetter := LLen = 1;
      Inc(Result);
    end
    else if LText[0] = '#' then
    begin
      LUnits := EscapeUnits(LText, LLen);
      if LUnits < 0 then
        Exit(-1);
      Inc(Result, LUnits);
    end
    else if (LLen >= 2) and (LText[0] = '''') then
    begin
      // Quoted: each character between the quotes one unit, a doubled quote
      // one unit.
      LIdx := 1;
      while LIdx < LLen - 1 do
      begin
        if LText[LIdx] = '''' then
          Inc(LIdx);   // the escape's second quote
        Inc(Result);
        Inc(LIdx);
      end;
    end
    else
      Exit(-1);   // a multiline string or anything unexpected
    if (ACap > 0) and (Result >= ACap) then
      Exit(ACap);
  end;
end;

function StrLitUnits(const ATree: TPasTree; ANode: Integer): Integer;
begin
  Result := StrLitUnitsUpTo(ATree, ANode, 2);
end;

function StrLitText(const ATree: TPasTree; ANode: Integer; var AText: string;
  var AHigh, AWide: Boolean): Boolean;
var
  LTxt: string;
  LTok, LIdx: Integer;
  LU: UInt64;
  LSkipLetter: Boolean;
  LDigits: Integer;
begin
  Result := False;
  LSkipLetter := False;
  for LTok := ATree.Nodes[ANode].FirstToken to ATree.Nodes[ANode].LastToken do
  begin
    if (LTok < 0) or (LTok > High(ATree.Source.Visible)) then
      Exit;
    if LSkipLetter then
    begin
      LSkipLetter := False;
      Continue;
    end;
    LTxt := ATree.Source.VisibleText(LTok);
    if LTxt = '' then
      Exit;
    if LTxt[1] = '^' then
    begin
      // A control character: below #$80 whatever the letter.
      LSkipLetter := Length(LTxt) = 1;
      AText := AText + #1;
    end
    else if LTxt[1] = '#' then
    begin
      LTxt := StringReplace(LTxt, '_', '', [rfReplaceAll]);
      LTxt := Copy(LTxt, 2, MaxInt);
      if (LTxt = '') or (LTxt[1] = '%') or not TryStrToUInt64(LTxt, LU) or
         (LU > $FFFF) then
        Exit;
      // `#$80`..`#$FF` is an AnsiChar - but a WideChar where the escape is
      // written in hex with three digits or more (`#$0E9`, `#$00E9`; a
      // decimal one's leading zeros change nothing) or under
      // {$HIGHCHARUNICODE ON}, read at the escape's own token (7.3.2;
      // dcc64 / dcc32 37.0, 2026-11-30).
      if LU > $FF then
        AWide := True
      else if LU > $7F then
      begin
        LDigits := 0;
        if LTxt[1] = '$' then
          LDigits := Length(LTxt) - 1;
        if (LDigits >= 3) or ATree.Source.HighCharUnicodeAt(LTok) then
          AWide := True
        else
          AHigh := True;
      end;
      AText := AText + Char(LU);
    end
    else if (Length(LTxt) >= 2) and (LTxt[1] = '''') then
    begin
      LIdx := 2;
      while LIdx < Length(LTxt) do
      begin
        if LTxt[LIdx] = '''' then
          Inc(LIdx);
        if LIdx > Length(LTxt) then
          Break;
        if Ord(LTxt[LIdx]) > $7F then
          AWide := True;
        AText := AText + LTxt[LIdx];
        Inc(LIdx);
      end;
    end
    else
      Exit;
  end;
  Result := True;
end;

function IsOneCharLiteralNode(const ATree: TPasTree; ANode: Integer): Boolean;
begin
  Result := (ANode <> NIL_NODE) and (ATree.Nodes[ANode].Kind = nkStrLit) and
    (StrLitUnits(ATree, ANode) = 1);
end;

function PeelParens(const ATree: TPasTree; ANode: Integer): Integer;
begin
  Result := ANode;
  while (Result <> NIL_NODE) and (ATree.Nodes[Result].Kind = nkParen) and
        (ATree.Nodes[Result].FirstChild <> NIL_NODE) do
    Result := ATree.Nodes[Result].FirstChild;
end;

function IsParenthesizedCtor(const ATree: TPasTree; ACtor: Integer): Boolean;
var
  LParen, LOuter: Integer;
begin
  Result := False;
  if ACtor = NIL_NODE then
    Exit;
  LParen := ATree.Nodes[ACtor].Parent;
  if (LParen = NIL_NODE) or (ATree.Nodes[LParen].Kind <> nkParen) then
    Exit;
  LOuter := ATree.Nodes[LParen].Parent;
  Result := (LOuter = NIL_NODE) or (ATree.Nodes[LOuter].Kind <> nkAmbiguous);
end;

function IsResourceStringName(const ATree: TPasTree; ADecl: Integer): Boolean;
var
  LSec: Integer;
begin
  Result := False;
  if ADecl = NIL_NODE then
    Exit;
  ADecl := ATree.Nodes[ADecl].Parent;
  if (ADecl = NIL_NODE) or (ATree.Nodes[ADecl].Kind <> nkConstDecl) then
    Exit;
  LSec := ATree.Nodes[ADecl].Parent;
  Result := (LSec <> NIL_NODE) and (ATree.Nodes[LSec].Kind = nkConstSec) and
    (ATree.Nodes[LSec].Aux = 1);
end;

function IsCharLiteralExpr(const ATree: TPasTree; ANode: Integer): Boolean;
var
  LThen, LElse: Integer;
begin
  ANode := PeelParens(ATree, ANode);
  if ANode = NIL_NODE then
    Exit(False);
  case ATree.Nodes[ANode].Kind of
    nkCaretChar:
      Result := True;
    nkStrLit:
      Result := StrLitUnits(ATree, ANode) = 1;
    nkInlineIf:
      begin
        // cond, then, else - each branch a Char constant.
        LThen := ATree.Nodes[ANode].FirstChild;
        if LThen <> NIL_NODE then
          LThen := ATree.Nodes[LThen].NextSibling;
        if LThen = NIL_NODE then
          Exit(False);
        LElse := ATree.Nodes[LThen].NextSibling;
        Result := (LElse <> NIL_NODE) and IsCharLiteralExpr(ATree, LThen) and
          IsCharLiteralExpr(ATree, LElse);
      end;
  else
    Result := False;
  end;
end;

function IsScalarToReference(ADst, ASrc: TSemaTypeCat): Boolean;
begin
  Result := (ASrc in [tcInteger, tcFloat, tcBoolean, tcChar, tcString]) and
    (ADst in [tcClass, tcInterface, tcClassOf]);
end;

function ArgShapeRejects(ACoreKind: TPasNodeKind; AIsProcDesig: Boolean;
  AParCat: TSemaTypeCat; AParIsGenericParam: Boolean): Boolean;
begin
  Result := False;
  if AParIsGenericParam then
    Exit;
  // Variant takes neither (E2250; n5 Set A: `procedure begin end`, G0,
  // O.M0).
  if ((ACoreKind = nkAnonMethod) or AIsProcDesig) and
     not (AParCat in [tcProc, tcUnknown]) then
    Exit(True);
  if (ACoreKind = nkSetCtor) and IsBracketToScalar(AParCat) then
    Exit(True);
end;

function ArgCatRejects(AParCat, AArgCat: TSemaTypeCat): Boolean;
begin
  // ...and an ordinal, float or Char value where an array is wanted: no
  // conversion makes `B[0]` a TBytes, so `Write(B[0], N)` takes TStream's
  // untyped `Write(const Buffer; Count)` (local/probe-b33 O1: P(1) beside
  // P(const A: array of Integer) calls P(Double)). A string is left out.
  // A set takes and goes to nothing but a set (and a record through its
  // operator, decided before this): no number, character, string,
  // enumeration, Variant, pointer, nil, class, interface or array (n4 Sets A,
  // D: E2250 for each). A procedural value is left out - a parameterless
  // function in a value position is called.
  // A pointer takes no number, Boolean, character, string, enumeration
  // value or Variant and goes to none of them (n7 Set A: E2250): what
  // converts - a PChar to a string, a string literal to a PChar, a literal
  // 0 to a pointer - is ranked before this.
  Result := IsScalarToReference(AParCat, AArgCat) or
    ((AParCat = tcPointer) and
     (AArgCat in [tcInteger, tcFloat, tcBoolean, tcChar, tcString, tcEnum,
      tcVariant])) or
    ((AArgCat = tcPointer) and
     (AParCat in [tcInteger, tcFloat, tcBoolean, tcChar, tcString, tcEnum,
      tcVariant])) or
    ScalarEnumMismatch(AParCat, AArgCat) or
    ((AParCat = tcArray) and
     (AArgCat in [tcInteger, tcFloat, tcBoolean, tcChar, tcEnum])) or
    ((AParCat = tcSet) and
     (AArgCat in [tcInteger, tcFloat, tcBoolean, tcChar, tcString, tcEnum,
      tcVariant, tcPointer, tcNil, tcClass, tcInterface, tcClassOf,
      tcArray])) or
    ((AArgCat = tcSet) and
     (AParCat in [tcInteger, tcFloat, tcBoolean, tcChar, tcString, tcEnum,
      tcVariant, tcPointer, tcClass, tcInterface, tcClassOf, tcArray]));
end;

function ArgStructRejects(AParCat, AArgCat: TSemaTypeCat;
  AParConv, AArgConv: Boolean): Boolean;
begin
  // Two DIFFERENT record types: distinct records are not assignable to one
  // another unless a conversion operator - a member, so it can be looked
  // for - makes them so.
  if (AParCat = tcRecord) and (AArgCat = tcRecord) then
    Exit(not AParConv and not AArgConv);
  // A scalar but a string, a class instance, a pointer, a set or an
  // interface for a record: only the record's operator converts
  // (`ShowHint(Self)` takes ShowHint(Control: TControl) beside the TRect
  // overload; dcc64 E2010 for each, 6.3.1). An interface TYPE NAME, a
  // TGUID (`Supports(X, IFoo)`), is the scorers' own case before this.
  // nil too: a record takes it through an Implicit from a pointer, a class,
  // an interface or a procedural type alone (6.3.1; n5 Set A: TMethod). A
  // class reference value as well (n7 Set A: TClass for a record of
  // `Implicit(A: Pointer)` alone).
  if (AParCat = tcRecord) and
     (AArgCat in [tcInteger, tcFloat, tcBoolean, tcChar, tcEnum, tcClass,
      tcPointer, tcSet, tcInterface, tcNil, tcClassOf]) then
    Exit(not AParConv);
  // An array against a record, class or interface, either way round.
  Result := ((AParCat = tcArray) and
             (AArgCat in [tcRecord, tcClass, tcInterface]) and not AArgConv) or
            ((AArgCat = tcArray) and
             (AParCat in [tcRecord, tcClass, tcInterface]) and not AParConv);
end;

function OpenArrayArgFit(AArgCat: TSemaTypeCat; AIsElem, AIsVar: Boolean;
  AElemFit: Integer): Integer;
begin
  Result := 0;
  if AIsElem then
  begin
    if AIsVar then
      Result := 3;
    Exit;
  end;
  if AArgCat = tcUnknown then
    Exit;
  if AArgCat = tcArray then
  begin
    if AElemFit > 0 then
      Exit(3);
    Exit(AElemFit);
  end;
  Result := -1;
end;

function ArrayArgFit(AParCat, AArgCat: TSemaTypeCat;
  AParDyn, AParStatic, AArgDyn, AArgStatic, ACharArr, AParCharPtr,
  AParUntypedPtr: Boolean; AIdentity: Integer; out ARank: Integer): Integer;
begin
  ARank := 0;
  Result := -2;
  if AArgCat = tcArray then
  begin
    case AParCat of
      tcArray:
        case AIdentity of
          1: Result := 2;
          -1: Result := -1;
        end;
      // A dynamic array to the untyped Pointer alone (n7 Set A: E2250 for
      // PInteger, PChar).
      tcPointer:
        if AArgDyn and not AParUntypedPtr then
          Result := -1
        else if AArgDyn then
        begin
          ARank := CArrRankPointer;
          Result := 1;
        end
        else if ACharArr and AParCharPtr then
        begin
          ARank := CArrRankPointer - 1;
          Result := 1;
        end
        else if AArgStatic then
          Result := -1;
      tcVariant:
        if AArgDyn then
        begin
          ARank := CArrRankVariant;
          Result := 1;
        end
        else if AArgStatic then
          Result := -1;
      tcString:
        if ACharArr then
        begin
          ARank := CArrRankPointer;
          Result := 1;
        end
        else if AArgDyn or AArgStatic then
          Result := -1;
      tcInteger, tcFloat, tcBoolean, tcChar, tcEnum, tcSet, tcClass,
      tcInterface, tcClassOf:
        Result := -1;
    end;
    Exit;
  end;
  if AParCat <> tcArray then
    Exit;
  case AArgCat of
    tcVariant:
      if AParDyn then
      begin
        ARank := CArrRankFromVariant;
        Result := 1;
      end
      else if AParStatic then
        Result := -1;
    tcNil:
      if AParStatic then
        Result := -1;   // to a dynamic one: the reference rule
    tcPointer:
      if AParDyn or AParStatic then
        Result := -1;
    tcString:
      if AParDyn or AParStatic and not ACharArr then
        Result := -1;
  end;
end;

function CtorElemFit(ATarget: TSemaCtorTarget; AElemCat: TSemaTypeCat;
  AStaticArray, ACharValue, AConstant, AParChar, AParString: Boolean;
  AValueFit, AValueRank: Integer; AConstHeld, AParVariant: Boolean): Integer;
var
  LFit, LRaw: Integer;
  LWiden: Boolean;
begin
  if ATarget = ctArrayOfConst then
  begin
    case AElemCat of
      tcUnknown, tcProc, tcFile:
        Result := 0;
      tcEnum, tcRecord, tcSet:
        Result := -1;
    else
      if AStaticArray then
        Result := -1
      else
        Result := ScaledFit(2);
    end;
    Exit;
  end;
  if ACharValue and AParChar then
    LFit := 6
  else if ACharValue and AParString then
    LFit := 4
  else if AValueFit < 0 then
    Exit(-1)
  else if AValueFit = 0 then
    Exit(0)   // nothing known
  else if AValueFit >= 2 then
  begin
    // An exact constant against a dynamic array: below `array of const`.
    if (ATarget = ctDynArray) and AConstant and
       not (AElemCat in [tcString, tcChar]) then
      Exit(ScaledFit(1, CCtorDynConst));
    LFit := 4;
  end
  else
  begin
    // A conversion: an integer constant the element type holds, else by
    // its kind and, for an open array, its raw rank.
    if AConstHeld then
    begin
      if ATarget = ctDynArray then
        Exit(ScaledFit(1, CCtorDynConst));
      Exit(ScaledFit(2, AValueRank));
    end;
    // A rank in the lossless tier and a reference conversion's (RefConvRank:
    // below CRankLossy) widen, so does an enumeration's of no rank (a
    // subrange value for its enumeration); the lossy tier, a user
    // conversion, one below 0 and any other of no rank (a Pointer for a
    // string, fe G32) narrow.
    LWiden := (AValueRank > 0) and (AValueRank < CRankLossy) or
      (AValueRank >= CRankLossless) or
      (AValueRank = 0) and (AElemCat = tcEnum);
    LRaw := 0;
    if AValueRank >= CRankLossless then
      LRaw := AValueRank - CRankLossless
    else if (AValueRank >= CRankLossy) and (AValueRank < CRankUser) then
      LRaw := AValueRank - CRankLossy
    else if AValueRank > 0 then
      LRaw := AValueRank;
    if LRaw > 31 then
      LRaw := 31;
    if AParVariant then
    begin
      if ATarget = ctDynArray then
        Exit(ScaledFit(1, CCtorDynVariant));
      Exit(ScaledFit(1, CCtorOpenVariant));
    end;
    if LWiden then
    begin
      if ATarget = ctDynArray then
        Exit(ScaledFit(1, CCtorDynWiden));
      Exit(ScaledFit(1, CCtorOpenWiden + LRaw));
    end;
    if ATarget = ctDynArray then
      Exit(ScaledFit(1, CCtorDynNarrow));
    Exit(ScaledFit(1, CCtorOpenNarrow + LRaw));
  end;
  if ATarget = ctDynArray then
    Dec(LFit);
  Result := ScaledFit(LFit);
end;

function CtorEmptyFit(ATarget: TSemaCtorTarget;
  AGenerality: Integer): Integer;
begin
  if ATarget = ctArrayOfConst then
    Exit(ScaledFit(1, CCtorSetConst));
  if AGenerality < 0 then
    AGenerality := 0
  else if AGenerality > 15 then
    AGenerality := 15;
  Result := CCtorSetConst - 2 * (15 - AGenerality);
  if ATarget = ctDynArray then
    Dec(Result);
  Result := ScaledFit(1, Result);
end;

function CtorValueFit(AFit: Integer; const AConv: TSemaArgConv;
  AParKind: TSemaConvKind; AParPointer, AElemNilPtr, AWideExt: Boolean): Integer;
begin
  Result := AFit;
  if AFit <> 1 then
    Exit;
  if AParPointer and AElemNilPtr then
    Exit(2);
  if (AConv.Kind = cnkNone) or (AParKind = cnkNone) then
    Exit;
  if (AConv.Kind = cnkAnsiChar) and (AParKind = cnkAnsiString) then
    Exit(2);
  if ConvRawRank(AConv, AParKind, AWideExt) = 0 then
    Result := -1;
end;

function CtorConstHeld(const AArg: TSemaArgConv; AParKind: TSemaConvKind;
  AWideExt: Boolean): Boolean;
begin
  Result := AArg.Facts.IntConst and (AArg.Facts.Cat = tcInteger) and
    not AArg.TypedConst and (AParKind in [cnkShortInt..cnkCardinal]) and
    (ConvRawRank(AArg, AParKind, AWideExt) >= ConvThreshold(AArg, AWideExt));
end;

function SetsMeet(const ABase, AOther: TSemaSetBase; ASameEnum: Boolean): Boolean;
begin
  if (ABase.Cat = tcUnknown) or (AOther.Cat = tcUnknown) then
    Exit(True);
  Result := (ABase.Cat = AOther.Cat) and ((ABase.Cat <> tcEnum) or ASameEnum);
end;

function SetCtorElemFit(const ABase: TSemaSetBase; AElemCat: TSemaTypeCat;
  ASameEnum, AExactType, AConstant, AHasValue: Boolean;
  AValue: Int64; AWithin: Boolean): TSemaSetElemFit;
begin
  if (ABase.Cat = tcUnknown) or (AElemCat = tcUnknown) then
    Exit(sefUnknown);
  if (AElemCat <> ABase.Cat) or ((AElemCat = tcEnum) and not ASameEnum) then
    Exit(sefOut);
  if AConstant then
  begin
    if AElemCat in [tcInteger, tcChar] then
    begin
      if not AHasValue then
        Exit(sefConst);
      // A set's integer elements are 0..255 whatever its base (2.4.1).
      if (AElemCat = tcInteger) and ((AValue < 0) or (AValue > 255)) then
        Exit(sefOut);
      if ABase.HasRange and ((AValue < ABase.Lo) or (AValue > ABase.Hi)) then
        Exit(sefConv);
      Exit(sefConst);
    end;
    if AExactType then
      Exit(sefConst);
    Exit(sefConv);
  end;
  if AExactType then
    Exit(sefExact);
  if AWithin then
    Exit(sefWiden);
  Result := sefConv;
end;

function SetCtorFit(AWorst: TSemaSetElemFit; AEmpty: Boolean): Integer;
begin
  if AEmpty then
    Exit(ScaledFit(1, CCtorSetConst));
  case AWorst of
    sefOut:
      Result := -1;
    sefExact:
      Result := ScaledFit(3);
    sefConst:
      Result := ScaledFit(1, CCtorSetConst);
    sefWiden:
      Result := ScaledFit(1, CCtorSetWiden);
    sefConv:
      Result := ScaledFit(1, CCtorSetNarrow);
  else
    Result := 0;   // not known
  end;
end;

function ConvKindOf(const AF: TSemaOpFacts): TSemaConvKind;
const
  INTS: array[1..4, Boolean] of TSemaConvKind = (
    (cnkShortInt, cnkByte), (cnkSmallInt, cnkWord), (cnkInteger, cnkCardinal),
    (cnkInt64, cnkUInt64));
begin
  Result := cnkNone;
  case AF.Cat of
    tcInteger:
      // A subrange's base is the operators' (SubrangeOpFacts): it ranks by
      // its range, as an argument (SubrangeConv) and as a parameter.
      if (AF.Rank in [1..4]) and not AF.SubBase then
        Result := INTS[AF.Rank, AF.Unsigned];
    tcFloat:
      if AF.Curr then
        Result := cnkCurrency
      else if AF.Comp then
        Result := cnkComp
      else
        case AF.Rank of
          1: Result := cnkSingle;
          2: Result := cnkDouble;
          3: Result := cnkExtended;
        end;
    tcVariant:
      Result := cnkVariant;
    tcString, tcChar:
      case AF.Text of
        stkUni: Result := cnkUString;
        stkChar: Result := cnkChar;
        stkWide: Result := cnkWideString;
        stkShort: Result := cnkShortString;
        stkAnsi: Result := cnkAnsiString;
        stkCodePage: Result := cnkCodePage;
        stkRaw: Result := cnkRawByteString;
        stkAnsiChar: Result := cnkAnsiChar;
      end;
  end;
end;

function ConvArgKindOf(const AF: TSemaOpFacts): TSemaConvKind;
begin
  case AF.Text of
    stkLit: Exit(cnkStrLit);
    stkCharLit: Exit(cnkCharLit);
  end;
  if (AF.Cat = tcFloat) and AF.RealLit then
  begin
    if AF.CurrNamed then
      Exit(cnkCurrency);
    Exit(cnkExtended);
  end;
  Result := ConvKindOf(AF);
end;

{ The rank of an integer constant of value AV against a parameter of kind
  AParKind (ConvRank): the integers holding the value in their own order,
  above the reals and Variant, above the integers not holding it, widest
  first and unsigned first at one width. A64: the reals and Variant ranked
  as for a 64-bit value (Comp, Variant, Extended, ...), else as for a
  32-bit one (Single, Double, Extended, Variant). }
function IntConstRank(AV: Int64; AParKind: TSemaConvKind;
  AWideExt, A64: Boolean): Integer;
const
  LO: array[cnkShortInt..cnkUInt64] of Int64 = (-128, 0, -32768, 0,
    -2147483648, 0, Low(Int64), 0);
  HI: array[cnkShortInt..cnkUInt64] of Int64 = (127, 255, 32767, 65535,
    2147483647, 4294967295, High(Int64), High(Int64));
var
  L32: Boolean;
begin
  if AParKind in [cnkShortInt..cnkUInt64] then
  begin
    if (AV >= LO[AParKind]) and (AV <= HI[AParKind]) then
      Exit(30 - (Ord(AParKind) - Ord(cnkShortInt)));
    // Not holding it: UInt64 8 .. ShortInt 1.
    Exit(1 + Ord(AParKind) - Ord(cnkShortInt));
  end;
  L32 := not A64;
  Result := 0;
  if L32 then
    case AParKind of
      cnkSingle, cnkCurrency, cnkComp: Result := 20;
      cnkDouble: Result := 19;
      cnkExtended: Result := 18;
      cnkVariant: Result := 17;
    end
  else
    case AParKind of
      cnkComp: Result := 20;
      cnkVariant: Result := 19;
      cnkExtended: Result := 18;
      cnkCurrency: Result := 18 - Ord(AWideExt);
      cnkDouble: Result := 17;
      cnkSingle: Result := 16;
    end;
end;

const
  CIntKindLo: array[cnkShortInt..cnkUInt64] of Int64 = (-128, 0, -32768, 0,
    -2147483648, 0, Low(Int64), 0);
  CIntKindHi: array[cnkShortInt..cnkUInt64] of Int64 = (127, 255, 32767,
    65535, 2147483647, 4294967295, High(Int64), High(Int64));

// Does the integer kind AK hold every value of ALo..AHi? UInt64 holds what
// Int64 holds: a signed range goes to it as a signed variable does (lane-d
// Set D: `-5..5` takes UInt64 above Single).
function IntKindHolds(AK: TSemaConvKind; ALo, AHi: Int64): Boolean;
begin
  if AK = cnkUInt64 then
    Exit(True);
  Result := (ALo >= CIntKindLo[AK]) and (AHi <= CIntKindHi[AK]);
end;

// The storage size of an integer subrange ALo..AHi (1, 2, 4 or 8 bytes).
function IntRangeSize(ALo, AHi: Int64): Integer;
begin
  if (ALo >= -128) and (AHi <= 127) or (ALo >= 0) and (AHi <= 255) then
    Result := 1
  else if (ALo >= -32768) and (AHi <= 32767) or (ALo >= 0) and
          (AHi <= 65535) then
    Result := 2
  else if (ALo >= -2147483648) and (AHi <= 2147483647) or (ALo >= 0) and
          (AHi <= 4294967295) then
    Result := 4
  else
    Result := 8;
end;

// IntConstRank for a RANGE (SubrangeArgConv): holding = holding all of it.
function IntRangeRank(ALo, AHi: Int64; AParKind: TSemaConvKind;
  AWideExt: Boolean): Integer;
begin
  if AParKind in [cnkShortInt..cnkUInt64] then
  begin
    if IntKindHolds(AParKind, ALo, AHi) then
      Exit(30 - (Ord(AParKind) - Ord(cnkShortInt)));
    Exit(1 + Ord(AParKind) - Ord(cnkShortInt));
  end;
  Result := IntConstRank(ALo, AParKind, AWideExt,
    (ALo < -2147483648) or (AHi > 4294967295));
end;

const
  // ConvRank's table: [Extended wider than Double, argument kind, parameter
  // kind]; a row's highest entry is the argument's own type. Generated from
  // the probe results (local/type-conv-2026-11/n1, table.ps1): dcc64 for
  // the first half, dcc32 for the second.
  CConvRanks: array[Boolean, TSemaConvKind, TSemaConvKind] of Byte = (
    (
      // target: No Sh By Sm Wo In Ca In UI Si Do Ex Cu Co Va st Wi An UT Ra Sh Ch An PC PA St Ch
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // None
      ( 0,12, 1,11, 2,10, 3, 9, 8, 7, 6, 5, 7, 7, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // ShortInt
      ( 0, 1,12,11,10, 9, 8, 7, 6, 5, 4, 3, 5, 5, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Byte
      ( 0, 1, 2,12, 3,11, 4,10, 9, 8, 7, 6, 8, 8, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // SmallInt
      ( 0, 1, 2, 3,12,11,10, 9, 8, 7, 6, 5, 7, 7, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Word
      ( 0, 1, 2, 3, 4,12, 5,11,10, 9, 8, 7, 9, 9, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Integer
      ( 0, 1, 2, 3, 4, 5,12,11,10, 9, 8, 7, 9, 9, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Cardinal
      ( 0, 1, 2, 3, 4, 5, 6,13, 7, 8, 9,10,10,12,11, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Int64
      ( 0, 1, 2, 3, 4, 5, 6, 7,13, 8, 9,10,10,12,11, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // UInt64
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 5, 4, 2, 2, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Single
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 5, 4, 2, 2, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Double
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 3, 5, 3, 3, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Extended
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 3, 4, 6, 4, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Currency
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 3, 4, 4, 6, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Comp
      ( 0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,11,11,11,12, 4, 5, 3, 3, 3, 2, 0, 0, 0, 0, 0, 0), // Variant
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 6, 5, 3, 3, 3, 2, 0, 0, 0, 0, 0, 0), // string
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 5, 6, 3, 3, 3, 2, 0, 0, 0, 0, 0, 0), // WideString
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 5, 4, 7, 6, 6, 2, 0, 0, 0, 0, 0, 0), // AnsiString
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 5, 4, 6, 7, 6, 2, 0, 0, 0, 0, 0, 0), // UTF8String
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 5, 4, 6, 7, 8, 2, 0, 0, 0, 0, 0, 0), // RawByteString
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 4, 3, 5, 6, 6, 7, 0, 0, 0, 0, 0, 0), // ShortString
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 6, 5, 3, 3, 3, 2, 7, 0, 0, 0, 0, 0), // Char
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 4, 3, 6, 7, 7, 5, 0, 8, 0, 0, 0, 0), // AnsiChar
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 3, 2, 2, 2, 1, 0, 0, 5, 0, 0, 0), // PChar
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 3, 5, 6, 6, 2, 0, 0, 0, 7, 0, 0), // PAnsiChar
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5, 8, 7, 3, 3, 3, 2, 0, 0, 6, 4, 0, 0), // StrLit
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 7, 6, 2, 2, 2, 1, 8, 5, 5, 3, 0, 0)  // CharLit
    ),
    (
      // target: No Sh By Sm Wo In Ca In UI Si Do Ex Cu Co Va st Wi An UT Ra Sh Ch An PC PA St Ch
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // None
      ( 0,12, 1,11, 2,10, 3, 9, 8, 7, 6, 5, 7, 7, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // ShortInt
      ( 0, 1,12,11,10, 9, 8, 7, 6, 5, 4, 3, 5, 5, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Byte
      ( 0, 1, 2,12, 3,11, 4,10, 9, 8, 7, 6, 8, 8, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // SmallInt
      ( 0, 1, 2, 3,12,11,10, 9, 8, 7, 6, 5, 7, 7, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Word
      ( 0, 1, 2, 3, 4,12, 5,11,10, 9, 8, 7, 9, 9, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Integer
      ( 0, 1, 2, 3, 4, 5,12,11,10, 9, 8, 7, 9, 9, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Cardinal
      ( 0, 1, 2, 3, 4, 5, 6,13, 7, 8, 9,10, 9,12,11, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Int64
      ( 0, 1, 2, 3, 4, 5, 6, 7,13, 8, 9,10, 9,12,11, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // UInt64
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 5, 4, 2, 2, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Single
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 5, 4, 2, 2, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Double
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 3, 5, 3, 3, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Extended
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 3, 5, 6, 3, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Currency
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 3, 5, 3, 6, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Comp
      ( 0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,11,10,10,12, 4, 5, 3, 3, 3, 2, 0, 0, 0, 0, 0, 0), // Variant
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 6, 5, 3, 3, 3, 2, 0, 0, 0, 0, 0, 0), // string
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 5, 6, 3, 3, 3, 2, 0, 0, 0, 0, 0, 0), // WideString
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 5, 4, 7, 6, 6, 2, 0, 0, 0, 0, 0, 0), // AnsiString
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 5, 4, 6, 7, 6, 2, 0, 0, 0, 0, 0, 0), // UTF8String
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 5, 4, 6, 7, 8, 2, 0, 0, 0, 0, 0, 0), // RawByteString
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 4, 3, 5, 6, 6, 7, 0, 0, 0, 0, 0, 0), // ShortString
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 6, 5, 3, 3, 3, 2, 7, 0, 0, 0, 0, 0), // Char
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 4, 3, 6, 7, 7, 5, 0, 8, 0, 0, 0, 0), // AnsiChar
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 3, 2, 2, 2, 1, 0, 0, 5, 0, 0, 0), // PChar
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 3, 5, 6, 6, 2, 0, 0, 0, 7, 0, 0), // PAnsiChar
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5, 8, 7, 3, 3, 3, 2, 0, 0, 6, 4, 0, 0), // StrLit
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 7, 6, 2, 2, 2, 1, 8, 5, 5, 3, 0, 0)  // CharLit
    )
  );

  // UserConvLevel's table: [argument kind, the kind it converts to]; 7 the
  // argument's own type, 2 .. 6 the lossless conversions in dcc's order
  // between them, 1 Variant, 0 lossy or none. Generated from the probe
  // results (local/type-conv-2026-11/n2, table.ps1), dcc64.
  CConvUserLevels: array[TSemaConvKind, TSemaConvKind] of Byte = (
      // param: No Sh By Sm Wo In Ca In UI Si Do Ex Cu Co Va st Wi An UT Ra Sh Ch An PC PA St Ch
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // None
      ( 0, 7, 0, 2, 0, 2, 0, 2, 2, 2, 2, 2, 2, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // ShortInt
      ( 0, 0, 7, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Byte
      ( 0, 0, 0, 7, 0, 2, 0, 2, 2, 2, 2, 2, 2, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // SmallInt
      ( 0, 0, 0, 0, 7, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Word
      ( 0, 0, 0, 0, 0, 7, 0, 2, 2, 2, 2, 2, 2, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Integer
      ( 0, 0, 0, 0, 0, 0, 7, 2, 2, 2, 2, 2, 2, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Cardinal
      ( 0, 0, 0, 0, 0, 0, 0, 7, 0, 0, 0, 0, 0, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Int64
      ( 0, 0, 0, 0, 0, 0, 0, 0, 7, 0, 0, 0, 0, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // UInt64
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 7, 2, 2, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Single
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7, 2, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Double
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Extended
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Currency
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Comp
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // Variant
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 7, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // string
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), // WideString
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 2, 7, 3, 3, 0, 0, 0, 0, 0, 0, 0), // AnsiString
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 2, 3, 7, 3, 0, 0, 0, 0, 0, 0, 0), // UTF8String
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 2, 3, 3, 7, 0, 0, 0, 0, 0, 0, 0), // RawByteString
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 2, 3, 3, 3, 7, 0, 0, 0, 0, 0, 0), // ShortString
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 2, 0, 0, 0, 0, 7, 0, 0, 0, 0, 0), // Char
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 2, 4, 4, 4, 3, 0, 7, 0, 0, 0, 0), // AnsiChar
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 2, 0, 0, 0, 0, 0, 0, 7, 0, 0, 0), // PChar
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 2, 3, 3, 3, 0, 0, 0, 0, 7, 0, 0), // PAnsiChar
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 7, 2, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0), // StrLit
      ( 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 3, 3, 0, 0, 0, 0, 7, 2, 2, 0, 0, 0)  // CharLit
  );

function ConvRawRank(const AArg: TSemaArgConv; AParKind: TSemaConvKind;
  AWideExt: Boolean): Integer;
var
  L64: Boolean;
begin
  if (AArg.Kind = cnkNone) or (AParKind in [cnkNone, cnkStrLit, cnkCharLit]) then
    Exit(-1);
  if AArg.Facts.IntConst and (AArg.Facts.Cat = tcInteger) then
  begin
    // The reals and Variant by the cast's type, or by the value's size.
    if AArg.TypedConst then
      L64 := AArg.Kind in [cnkInt64, cnkUInt64]
    else
      L64 := (AArg.Facts.IntValue < -2147483648) or
        (AArg.Facts.IntValue > 4294967295);
    Exit(IntConstRank(AArg.Facts.IntValue, AParKind, AWideExt, L64));
  end;
  if AArg.SubRange then
    Exit(IntRangeRank(AArg.SubLo, AArg.SubHi, AParKind, AWideExt));
  Result := CConvRanks[AWideExt, AArg.Kind, AParKind];
end;

procedure SubrangeArgConv(var AConv: TSemaArgConv; ALo, AHi: Int64);
var
  K: TSemaConvKind;
begin
  if (AConv.Kind <> cnkNone) or AConv.Facts.IntConst or (ALo > AHi) then
    Exit;
  for K := cnkShortInt to cnkUInt64 do
    if IntKindHolds(K, ALo, AHi) then
    begin
      AConv.Kind := K;
      AConv.Facts.Cat := tcInteger;
      AConv.SubRange := True;
      AConv.SubLo := ALo;
      AConv.SubHi := AHi;
      Exit;
    end;
end;

// The operator token of an nkBinaryOp / nkUnaryOp node.
function OpNodeTok(const ATree: TPasTree; ANode: Integer): TPasTokenKind;
begin
  if (ATree.Nodes[ANode].Aux >= 0) and
     (ATree.Nodes[ANode].Aux <= High(ATree.Source.Visible)) then
    Result := ATree.Source.VisibleKind(ATree.Nodes[ANode].Aux)
  else
    Result := tkUnknown;
end;

// Is ANode (parens peeled) an operator OpRangeLeaves walks into?
function IsRangeOpNode(const ATree: TPasTree; ANode: Integer): Boolean;
begin
  case ATree.Nodes[ANode].Kind of
    nkBinaryOp:
      Result := OpNodeTok(ATree, ANode) in [tkPlus, tkMinus, tkStar, tkDiv,
        tkMod, tkShl, tkShr, tkAnd, tkOr, tkXor];
    nkUnaryOp:
      Result := OpNodeTok(ATree, ANode) in [tkPlus, tkMinus];
  else
    Result := False;
  end;
end;

function OpRangeLeaves(const ATree: TPasTree; ANode: Integer;
  const AArg: TSemaArgConv; out ALeaves: TSemaOpRangeLeaves): Boolean;

  function Walk(N, ADepth: Integer): Boolean;
  var
    LKid: Integer;
    LOp: Boolean;
  begin
    N := PeelParens(ATree, N);
    if (N = NIL_NODE) or (ADepth > 8) or (ALeaves.Count = Length(ALeaves.Nodes)) then
      Exit(False);
    LOp := IsRangeOpNode(ATree, N);
    // The argument itself is no constant (the caller's facts say so).
    if ADepth > 0 then
    begin
      ALeaves.Nodes[ALeaves.Count] := N;
      ALeaves.IsOp[ALeaves.Count] := LOp;
      ALeaves.Known[ALeaves.Count] := False;
      Inc(ALeaves.Count);
    end;
    if not LOp then
      Exit(True);
    LKid := ATree.Nodes[N].FirstChild;
    if LKid = NIL_NODE then
      Exit(False);
    while LKid <> NIL_NODE do
    begin
      if not Walk(LKid, ADepth + 1) then
        Exit(False);
      LKid := ATree.Nodes[LKid].NextSibling;
    end;
    Result := True;
  end;

var
  LCore: Integer;
begin
  ALeaves.Count := 0;
  Result := False;
  // An integer value that is no constant (a folded one ranks by its value).
  if (ANode = NIL_NODE) or (AArg.Facts.Cat <> tcInteger) or
     AArg.Facts.IntConst or not (AArg.Kind in [cnkShortInt..cnkUInt64]) then
    Exit;
  LCore := PeelParens(ATree, ANode);
  if (LCore = NIL_NODE) or not IsRangeOpNode(ATree, LCore) then
    Exit;
  Result := Walk(LCore, 0);
end;

function OpRangeOf(const ATree: TPasTree; ANode: Integer;
  const ALeaves: TSemaOpRangeLeaves; out ALo, AHi: Int64): Boolean;
const
  CIntLo = -2147483648;
  CIntHi = 2147483647;
var
  I, LKid: Integer;
  LTok: TPasTokenKind;
  LLo2, LHi2: Int64;
begin
  ANode := PeelParens(ATree, ANode);
  // A leaf, or an operator that folds: its range as the caller read it.
  for I := 0 to ALeaves.Count - 1 do
    if ALeaves.Nodes[I] = ANode then
    begin
      if ALeaves.Known[I] then
      begin
        ALo := ALeaves.Lo[I];
        AHi := ALeaves.Hi[I];
        Exit(True);
      end;
      if not ALeaves.IsOp[I] then
        Exit(False);
      Break;
    end;
  if not IsRangeOpNode(ATree, ANode) then
    Exit(False);
  LTok := OpNodeTok(ATree, ANode);
  LKid := ATree.Nodes[ANode].FirstChild;
  if not OpRangeOf(ATree, LKid, ALeaves, ALo, AHi) then
    Exit(False);
  if ATree.Nodes[ANode].Kind = nkUnaryOp then
  begin
    // A sign: `+X` is X, `-X` computes in Integer.
    if LTok = tkPlus then
      Exit(True);
    if (ALo < CIntLo) or (AHi > CIntHi) then
      Exit(False);
    ALo := CIntLo;
    AHi := CIntHi;
    Exit(True);
  end;
  // A shift: its left operand alone, the count whatever it is (`B shl I`,
  // `1 shl (I - 1)` cannot be negative, `Sh shl 2` can).
  if LTok in [tkShl, tkShr] then
  begin
    if (ALo < CIntLo) or (AHi > CIntHi) then
      Exit(False);
    if ALo < 0 then
      ALo := CIntLo
    else
      ALo := 0;
    AHi := CIntHi;
    Exit(True);
  end;
  LKid := ATree.Nodes[LKid].NextSibling;
  if (LKid = NIL_NODE) or not OpRangeOf(ATree, LKid, ALeaves, LLo2, LHi2) then
    Exit(False);
  if LTok in [tkAnd, tkOr, tkXor] then
  begin
    // The hull of the two.
    if LLo2 < ALo then
      ALo := LLo2;
    if LHi2 > AHi then
      AHi := LHi2;
    Exit(True);
  end;
  // Arithmetic: Integer's, non-negative unless an operand can be or a `-`.
  if (ALo < CIntLo) or (AHi > CIntHi) or (LLo2 < CIntLo) or
     (LHi2 > CIntHi) then
    Exit(False);
  if (LTok = tkMinus) or (ALo < 0) or (LLo2 < 0) then
    ALo := CIntLo
  else
    ALo := 0;
  AHi := CIntHi;
  Result := True;
end;

function OpRangeLeafAsksFacts(const ATree: TPasTree;
  const ALeaves: TSemaOpRangeLeaves; AIndex: Integer;
  const AConv: TSemaArgConv): Boolean;
begin
  Result := (AConv.Facts.Cat = tcInteger) and not AConv.Facts.IntConst and
    not ALeaves.IsOp[AIndex] and
    MayFoldConvConst(ATree, ALeaves.Nodes[AIndex]);
end;

function OpRangeArithOnly(const ATree: TPasTree; ANode: Integer;
  const ALeaves: TSemaOpRangeLeaves): Boolean;

  function Arith(N: Integer): Boolean;
  begin
    case ATree.Nodes[N].Kind of
      nkBinaryOp:
        Result := OpNodeTok(ATree, N) in [tkPlus, tkMinus, tkStar, tkDiv,
          tkMod];
      nkUnaryOp:
        Result := True;   // a sign: IsRangeOpNode lists no other
    else
      Result := False;
    end;
  end;

var
  I: Integer;
begin
  Result := Arith(PeelParens(ATree, ANode));
  for I := 0 to ALeaves.Count - 1 do
    if Result and ALeaves.IsOp[I] then
      Result := Arith(ALeaves.Nodes[I]);
end;

procedure SetOpRangeLeaf(var ALeaves: TSemaOpRangeLeaves; AIndex: Integer;
  const AConv: TSemaArgConv; const ATree: TPasTree;
  const AFacts: TSemaConstFactsFunc);
var
  LKnown: Boolean;
  LN: Integer;
begin
  LKnown := True;
  LN := ALeaves.Nodes[AIndex];
  if AConv.Facts.Cat <> tcInteger then
    LKnown := False
  // A constant this typer does not fold (`SizeOf(T)`): its value unknown.
  else if OpRangeLeafAsksFacts(ATree, ALeaves, AIndex, AConv) and
          (ConstExprKind(ATree, LN, 0, AFacts) <> sckNone) then
    LKnown := False
  else if AConv.Facts.IntConst then
  begin
    ALeaves.Lo[AIndex] := AConv.Facts.IntValue;
    ALeaves.Hi[AIndex] := AConv.Facts.IntValue;
  end
  // An operator that does not fold is read from its operands.
  else if ALeaves.IsOp[AIndex] then
    LKnown := False
  else if AConv.SubRange then
  begin
    ALeaves.Lo[AIndex] := AConv.SubLo;
    ALeaves.Hi[AIndex] := AConv.SubHi;
  end
  else if AConv.Kind in [cnkShortInt..cnkUInt64] then
  begin
    ALeaves.Lo[AIndex] := CIntKindLo[AConv.Kind];
    ALeaves.Hi[AIndex] := CIntKindHi[AConv.Kind];
  end
  else
    LKnown := False;
  ALeaves.Known[AIndex] := LKnown;
end;

function OpNonNegAsked(AOp: TPasTokenKind; const AF,
  AOther: TSemaOpFacts): Boolean;
begin
  Result := (AOp in [tkPlus, tkMinus, tkStar, tkDiv, tkMod, tkAnd, tkOr,
    tkXor]) and (AF.Cat = tcInteger) and not AF.IntConst and
    not AF.NonNeg and (AF.Rank = 3) and not AF.Unsigned and
    (AOther.Cat = tcInteger) and (AOther.Rank = 3) and AOther.Unsigned;
end;

procedure MarkOpNonNeg(const ATree: TPasTree; ANode: Integer;
  AOp: TPasTokenKind; const ALeaves: TSemaOpRangeLeaves;
  var AF: TSemaOpFacts);
var
  LLo, LHi: Int64;
begin
  if OpRangeOf(ATree, ANode, ALeaves, LLo, LHi) then
    AF.NonNeg := LLo >= 0
  else
    AF.NonNeg := AOp in [tkOr, tkXor];
end;

procedure OpRangeConv(const ATree: TPasTree; ANode: Integer;
  const ALeaves: TSemaOpRangeLeaves; var AArg: TSemaArgConv);
var
  LLo, LHi: Int64;
  K, LWas: TSemaConvKind;
  LDone: Boolean;
begin
  if not OpRangeOf(ATree, ANode, ALeaves, LLo, LHi) then
    Exit;
  LWas := AArg.Kind;
  AArg.SubRange := False;
  LDone := False;
  // A hull inside 0..127 ranks as a ShortInt (`Su and Su2` over `0..9`).
  if (LLo >= 0) and (LHi <= 127) then
  begin
    AArg.Kind := cnkShortInt;
    LDone := True;
  end;
  // A whole integer type's range is that type; else a subrange of it.
  if not LDone then
    for K := cnkShortInt to cnkInt64 do
      if (CIntKindLo[K] = LLo) and (CIntKindHi[K] = LHi) then
      begin
        AArg.Kind := K;
        LDone := True;
        Break;
      end;
  if not LDone then
    for K := cnkShortInt to cnkUInt64 do
      if IntKindHolds(K, LLo, LHi) then
      begin
        AArg.Kind := K;
        AArg.SubRange := True;
        AArg.SubLo := LLo;
        AArg.SubHi := LHi;
        Break;
      end;
  AArg.OpRange := AArg.SubRange or (AArg.Kind <> LWas);
end;

function SubrangeParRawRank(const AArg: TSemaArgConv; APLo, APHi: Int64;
  AWideExt: Boolean): Integer;
var
  LLo, LHi: Int64;
  LSize: Integer;
  K: TSemaConvKind;
  LR: Integer;
begin
  Result := -1;
  if not (AArg.Kind in [cnkShortInt..cnkUInt64]) then
    Exit;
  if AArg.Facts.IntConst then
  begin
    LLo := AArg.Facts.IntValue;
    LHi := LLo;
  end
  else if AArg.SubRange then
  begin
    LLo := AArg.SubLo;
    LHi := AArg.SubHi;
  end
  else
  begin
    LLo := CIntKindLo[AArg.Kind];
    LHi := CIntKindHi[AArg.Kind];
  end;
  LSize := IntRangeSize(APLo, APHi);
  if (LLo >= APLo) and (LHi <= APHi) then
  begin
    // Holding: the best integer of its size or wider holding the argument.
    for K := cnkShortInt to cnkUInt64 do
      if (IntRangeSize(CIntKindLo[K], CIntKindHi[K]) >= LSize) and
         IntKindHolds(K, LLo, LHi) then
      begin
        LR := ConvRawRank(AArg, K, AWideExt);
        if LR > Result then
          Result := LR;
      end;
    if Result < 0 then
      Result := ConvRawRank(AArg, cnkInt64, AWideExt);
  end
  else
  begin
    // Not holding: the worst integer of its size not holding it, else last.
    Result := 1;
    LR := MaxInt;
    for K := cnkShortInt to cnkUInt64 do
      if (IntRangeSize(CIntKindLo[K], CIntKindHi[K]) = LSize) and
         not IntKindHolds(K, LLo, LHi) and
         (ConvRawRank(AArg, K, AWideExt) < LR) then
        LR := ConvRawRank(AArg, K, AWideExt);
    if (LR <> MaxInt) and (LR > 0) then
      Result := LR;
  end;
end;

function ConvTier(const AArg: TSemaArgConv; AParKind: TSemaConvKind;
  ARaw: Integer; AWideExt: Boolean): Integer;
begin
  Result := ARaw;
  if Result <= 0 then
    Exit;
  if Result >= ConvThreshold(AArg, AWideExt) then
  begin
    Inc(Result, CRankLossless);
    // Variant one below its line: an untyped parameter ranks between it and
    // the conversions above it (UntypedParamRank; no raw rank ties Variant's).
    if AParKind = cnkVariant then
      Dec(Result);
  end
  else
    Inc(Result, CRankLossy);
end;

function ConvThreshold(const AArg: TSemaArgConv; AWideExt: Boolean): Integer;
begin
  if AArg.Kind in [cnkPChar, cnkPAnsiChar] then
    Result := ConvRawRank(AArg, cnkWideString, AWideExt)
  else
    Result := ConvRawRank(AArg, cnkVariant, AWideExt);
end;

function ConvClass(AFit2, ARank: Integer; const AArg: TSemaArgConv;
  AHaveArg: Boolean; AParKind: TSemaConvKind; AClassUp,
  AWideExt: Boolean): Integer;
const
  CUni = [cnkUString, cnkWideString];
  CAnsiLong = [cnkAnsiString, cnkCodePage, cnkRawByteString];
  CInt32 = [cnkShortInt, cnkByte, cnkSmallInt, cnkWord, cnkInteger,
    cnkCardinal];
begin
  if AFit2 >= 4 then
  begin
    // A character literal scores a string parameter as its own type, but
    // dcc weighs it as a Char's conversion to a string.
    if AHaveArg and (AArg.Kind = cnkCharLit) and (AParKind in CUni) then
      Exit(2);
    Exit(0);
  end;
  Result := -1;
  if AFit2 <> 2 then
    Exit;
  // A class to an ancestor: RefConvRank's rcClassUp, the nearer the higher.
  if AClassUp then
  begin
    if (ARank >= 0) and (ARank < CRankLossy) then
      Result := 1;
    Exit;
  end;
  // An Ansi element (AnsiElem) ranks its own AnsiChar below the Ansi strings:
  // not measured here.
  if not AHaveArg or (AArg.Kind = cnkNone) or AArg.AnsiElem then
    Exit;
  if AArg.Kind = cnkVariant then
    Exit(6);
  // A ranked value to a parameter the ranking does not cover: a record's
  // Implicit (UserConvRank: its lossless tier, or 1 .. 31 through a lossy
  // built-in part).
  if AParKind = cnkNone then
  begin
    if (ARank >= CRankUser) and (ARank < CRankLossless) then
      Result := 6
    else if (ARank > 0) and (ARank < 32) then
      Result := 7;
    Exit;
  end;
  if AParKind = cnkVariant then
    Exit(5);
  // Currency and Comp stand beside the IEEE reals unordered (6.3.1): either
  // way a conversion between them and a real weighs as one that may lose -
  // but a 10-byte Extended (AWideExt, dcc32) holds a Currency or a Comp.
  if (AArg.Kind <> AParKind) and
     not (AWideExt and (AParKind = cnkExtended)) and
     (((AArg.Kind in [cnkCurrency, cnkComp]) and
       (AParKind in [cnkSingle, cnkDouble, cnkExtended, cnkCurrency,
        cnkComp])) or
      ((AArg.Kind in [cnkSingle, cnkDouble, cnkExtended]) and
       (AParKind in [cnkCurrency, cnkComp]))) then
    Exit(7);
  if ARank < CRankLossless then
  begin
    if ARank >= CRankLossy then
      Result := 7;
    Exit;
  end;
  // The argument's own kind, reached as a conversion: a subrange's base
  // (`'A'..'Z'` for Char).
  if AArg.Kind = AParKind then
    Exit(0);
  case AArg.Kind of
    cnkPChar:
      if AParKind in CUni then
        Exit(3);
    cnkChar, cnkCharLit:
      if AParKind in CUni then
        Exit(2)
      else if (AArg.Kind = cnkCharLit) and
              (AParKind in [cnkAnsiChar, cnkPChar]) then
        Exit(3);
    cnkAnsiChar, cnkPAnsiChar:
      if AParKind in CAnsiLong then
        Exit(2)
      else if AParKind = cnkShortString then
        Exit(3)
      else if AParKind in CUni then
        Exit(4);
    cnkUString, cnkWideString, cnkStrLit:
      if AParKind in CUni then
        Exit(3)
      else if (AArg.Kind = cnkStrLit) and (AParKind = cnkPChar) then
        Exit(3);
    cnkAnsiString, cnkCodePage, cnkRawByteString:
      if (AArg.Kind = cnkAnsiString) and (AParKind = cnkRawByteString) then
        Exit(3)
      else if AParKind in CAnsiLong then
        Exit(2)
      else if AParKind = cnkShortString then
        Exit(3)
      else if AParKind in CUni then
        Exit(4);
    cnkShortString:
      if AParKind in CAnsiLong then
        Exit(3)
      else if AParKind in CUni then
        Exit(4);
  end;
  // A 64-bit integer constant: Int64, UInt64 and Comp holding it.
  if AArg.Facts.IntConst and not AArg.TypedConst and
     (AArg.Kind in [cnkInt64, cnkUInt64]) and
     (AParKind in [cnkInt64, cnkUInt64, cnkComp]) then
    Exit(0);
  // A 64-bit integer variable to Comp, its one conversion that loses nothing.
  if (AArg.Kind in [cnkInt64, cnkUInt64]) and (AParKind = cnkComp) then
    Exit(3);
  // An integer constant, a subrange value and an integer operator rank by
  // their value or range (6.3.1): every integer of 32 bits or less holding
  // it is their own type.
  if ((AArg.Facts.IntConst and not AArg.TypedConst) or AArg.SubRange or
      AArg.OpRange) and (AParKind in CInt32) then
    Exit(0);
  Result := 4;
end;

function CompareArgCodes(const A, B: TSemaArgCodes;
  out ADecided: Boolean): Integer;
var
  LBest, LWin, LStr, LW, LCa, LCb: Integer;
  LMixed: Boolean;
begin
  Result := 0;
  ADecided := A.Measured and B.Measured and (A.Count = B.Count);
  if not ADecided then
    Exit;
  LBest := 0;
  LWin := 0;
  LMixed := False;
  for var LIdx := 0 to A.Count - 1 do
  begin
    LCa := A.Codes[LIdx].Cls;
    LCb := B.Codes[LIdx].Cls;
    if (LCa = LCb) and (A.Codes[LIdx].Sub = B.Codes[LIdx].Sub) then
      Continue;
    if (LCa < 0) or (LCb < 0) then
    begin
      ADecided := False;
      Exit;
    end;
    if LCa <> LCb then
    begin
      // The worse conversion's class, above every step within a class.
      if LCa > LCb then
        LStr := 10 + LCa
      else
        LStr := 10 + LCb;
      if LCa < LCb then
        LW := 1
      else
        LW := -1;
    end
    else
    begin
      if LCa >= 5 then
        LStr := 1
      else
        LStr := 2;
      if A.Codes[LIdx].Sub > B.Codes[LIdx].Sub then
        LW := 1
      else
        LW := -1;
    end;
    if LStr > LBest then
    begin
      LBest := LStr;
      LWin := LW;
      LMixed := False;
    end
    else if (LStr = LBest) and (LW <> LWin) then
      LMixed := True;
  end;
  if not LMixed then
    Result := LWin;
end;

function ConvRank(const AArg: TSemaArgConv; AParKind: TSemaConvKind;
  AWideExt: Boolean): Integer;
begin
  Result := ConvTier(AArg, AParKind, ConvRawRank(AArg, AParKind, AWideExt),
    AWideExt);
end;

{ How far an implicit conversion of a value of ASrc lands from ADst's own
  type: 0 nearest, CConvDistVariant the farthest - completion's order inside
  "fits" (TPasComplItem.Conv). Read off the tables overload resolution
  ranks by, so the order is dcc's own preference:
  - two kinds of CConvRanks (the integers, the reals, the strings, the
    characters, PChar): the row of ASrc ranks its own type highest and every
    target below it by how well it keeps the value, so the distance is that
    row's highest entry less its entry at ADst, halved - for a TDateTime
    (Double) target a Double and a Single 0, an Integer 2, a Byte 4; for an
    Int64 an Integer 0, a Word 1, a Byte 2;
  - a value of no such kind where the target has one (an enumeration value
    where an index takes any ordinal): CConvDistVariant - 1;
  - a Variant to anything but a Variant: CConvDistVariant - it converts to
    every scalar, and that is no evidence;
  - anything else (a class or an interface to an ancestor, an enumeration's
    subrange, a pointer, nil, a set, a record's Implicit): 0. A class's
    hops were measured and dropped: the object compared or assigned is as
    often a deep one (`Sender = actSave`, a TAction for a TObject) as a
    near one - only an exception handler and `raise` grade them
    (TPasCompletion). }
function TSemaConvView.ConvDistance(const ADst, ASrc: TSemaXType): Integer;
var
  LDst, LSrc: TSemaXType;
  DC, SC: TSemaTypeCat;
  D, S, K: TSemaConvKind;
  LAt, LOwn: Integer;
begin
  Result := 0;
  if not XValid(ADst) or not XValid(ASrc) then
    Exit;
  LDst := Canon(ADst);
  LSrc := Canon(ASrc);
  DC := Cat(LDst);
  SC := Cat(LSrc);
  if (SC = tcVariant) and (DC <> tcVariant) then
    Exit(CConvDistVariant);
  D := ParConvKind(LDst);
  S := ParConvKind(LSrc);
  if D in [cnkNone, cnkStrLit, cnkCharLit] then
    Exit;
  // A value with no conversion kind where the target has one - an
  // enumeration value where any ordinal fits an integer index - after
  // every value of the target's own kinds.
  if S in [cnkNone, cnkStrLit, cnkCharLit] then
    Exit(CConvDistVariant - 1);
  LAt := CConvRanks[FWideExt, S, D];
  if LAt <= 0 then
    Exit;
  LOwn := 0;
  for K := Low(TSemaConvKind) to High(TSemaConvKind) do
    if CConvRanks[FWideExt, S, K] > LOwn then
      LOwn := CConvRanks[FWideExt, S, K];
  // Halved: a step of one (an Integer for an Int64, a Single for a
  // Double) is no reason to put a value below a nearer-declared one -
  // proximity comes next.
  Result := (LOwn - LAt) div 2;
  if Result >= CConvDistVariant then
    Result := CConvDistVariant - 1;
end;

function UserConvLevel(const AArg: TSemaArgConv; AQKind: TSemaConvKind;
  AWideExt: Boolean): Integer;
var
  LRaw: Integer;
begin
  if (AArg.Kind = cnkNone) or (AQKind in [cnkNone, cnkStrLit, cnkCharLit]) then
    Exit(0);
  if AArg.Facts.IntConst and (AArg.Facts.Cat = tcInteger) and
     not (AArg.TypedConst and (AArg.Kind = AQKind)) then
  begin
    // An integer constant by its value: its own type is any integer of 32
    // bits or less holding it (`5` for TRecByte or TRecInt is ambiguous),
    // a 64-bit integer or a real holding it a lossless conversion.
    LRaw := ConvRawRank(AArg, AQKind, AWideExt);
    if LRaw < ConvThreshold(AArg, AWideExt) then
      Exit(0);
    if AQKind = cnkVariant then
      Exit(1);
    if AQKind in [cnkShortInt..cnkCardinal] then
      Exit(7);
    Exit(2);
  end;
  Result := CConvUserLevels[AArg.Kind, AQKind];
end;

function UserConvRank(ALevel, AFine: Integer): Integer;
begin
  if AFine < 0 then
    AFine := 0;
  if ALevel <= 0 then
    Exit(1 + AFine);
  Result := CRankUser + 32 * ALevel + AFine;
end;

function RefConvRank(AConv: TSemaRefConv; AStep: Integer): Integer;

  function Min(A, B: Integer): Integer;
  begin
    if A < B then
      Result := A
    else
      Result := B;
  end;

begin
  if AStep < 0 then
    AStep := 0;
  case AConv of
    rcClassUp, rcIntfUp, rcClassRefUp:
      Result := 31 - Min(AStep, 15);
    rcClassRefPointer:
      Result := 2;
    rcTypedPointer:
      Result := CPtrRankPointer;
    rcTypedSameBase:
      Result := CPtrRankSameBase;
    rcClassIntf, rcNilIntf:
      Result := 8 + Min(AStep, 7);
    rcClassPointer:
      Result := 2;
    rcIntfVariant, rcNilDynArray:
      Result := 4;
    rcNilPointer:
      Result := 31;
    rcNilTypedPointer:
      Result := 29;
    rcNilProc:
      Result := 27;
    rcNilClass:
      Result := 16 + Min(AStep, 9);
    rcNilClassRef:
      Result := 6;
    rcPtrTypedPointer:
      Result := 29;
    rcPtrProc:
      Result := 27;
    rcPtrClass:
      if AStep = 0 then
        Result := 16
      else
        Result := 17 + Min(AStep, 8);
    rcPtrClassRef:
      Result := 17;
  else
    Result := 1;
  end;
end;

function ZeroPointerRank(ATyped: Boolean; AThreshold: Integer): Integer;
begin
  // An integer constant's raw ranks below its Variant (IntConstRank: 17 or
  // 19) and above the integers not holding it (1 .. 8) are free; Variant
  // itself ranks one below its line (ConvRank).
  Result := CRankLossless + AThreshold - 3;
  if ATyped then
    Inc(Result);
  if Result < CRankLossless then
    Result := CRankLossless;
end;

function RefUserRank(AConv: TSemaRefConv): Integer;
begin
  case AConv of
    rcClassPointer, rcIntfVariant, rcTypedPointer, rcClassRefPointer:
      Result := UserConvRank(1, 0);
    // nil: to Pointer above a typed pointer (TRp over TRpc), above a class.
    rcNilPointer:
      Result := UserConvRank(2, 3);
    rcNilTypedPointer:
      Result := UserConvRank(2, 2);
    rcNilProc, rcNilClass:
      Result := UserConvRank(2, 1);
  else
    Result := UserConvRank(2, 0);
  end;
  Dec(Result, CRankLossless);
end;

function MayFoldConvConst(const ATree: TPasTree; ANode: Integer): Boolean;
begin
  ANode := PeelParens(ATree, ANode);
  Result := (ANode <> NIL_NODE) and
    (ATree.Nodes[ANode].Kind in [nkCall, nkBinaryOp, nkUnaryOp]);
end;

procedure FoldConvConst(const ATree: TPasTree; ANode: Integer;
  const AFacts: TSemaConstFactsFunc; const AName: TSemaOrdNameValue;
  var AArg: TSemaArgConv);
var
  LKind: TSemaConstKind;
  LV: Int64;
begin
  if (ANode = NIL_NODE) or (AArg.Facts.Cat <> tcInteger) or
     AArg.Facts.IntConst then
    Exit;
  LKind := ConstExprKind(ATree, ANode, 0, AFacts);
  if (LKind <> sckNone) and FoldedIntValue(ATree, ANode, 0, AFacts, AName, LV)
  then
  begin
    AArg.Facts.IntConst := True;
    AArg.Facts.IntValue := LV;
    AArg.TypedConst := LKind = sckTyped;
  end;
end;

function ParamIsByRef(const AModel: TPasSemaModel; ASym: Integer): Boolean;
var
  LDecl, LParam: Integer;
begin
  Result := False;
  if (ASym < 0) or (ASym >= AModel.SymCount) or
     (AModel.Symbols[ASym].Kind <> skParam) then
    Exit;
  LDecl := AModel.Symbols[ASym].DeclNode;
  if LDecl = NIL_NODE then
    Exit;
  LParam := AModel.Tree.Nodes[LDecl].Parent;
  Result := (LParam <> NIL_NODE) and
    (AModel.Tree.Nodes[LParam].Kind = nkParam) and
    (AModel.Tree.Nodes[LParam].Flags * [nfVar, nfOut] <> []);
end;

function ParamIsUntyped(const AModel: TPasSemaModel; ASym: Integer): Boolean;
begin
  Result := (ASym >= 0) and (ASym < AModel.SymCount) and
    (AModel.Symbols[ASym].Kind = skParam) and
    (AModel.Symbols[ASym].TypeNode = NIL_NODE) and
    (AModel.Symbols[ASym].DeclNode <> NIL_NODE);
end;

function UntypedParamRank(AConv: PSemaArgConv; AArgCat: TSemaTypeCat;
  ADynArray, AWideExt: Boolean): Integer;
begin
  if (AConv <> nil) and (AConv.Kind <> cnkNone) then
  begin
    Result := CRankLossless + ConvThreshold(AConv^, AWideExt);
    if AConv.Kind in [cnkPChar, cnkPAnsiChar] then
      Dec(Result);
    Exit;
  end;
  case AArgCat of
    tcInterface:
      Result := CUntypedIntfRank;
    tcArray:
      if ADynArray then
        Result := CUntypedDynArrRank
      else
        Result := CUntypedRefRank;
    tcClass, tcClassOf, tcPointer, tcRecord, tcSet, tcEnum, tcBoolean,
    tcProc:
      Result := CUntypedRefRank;
  else
    Result := 0;
  end;
end;

function ExtSyntaxArrayRejects(const ATree: TPasTree; ANode: Integer;
  ADstCat, ASrcCat: TSemaTypeCat): Boolean;
begin
  Result := (ADstCat = tcPointer) and (ASrcCat = tcArray) and
    (ANode <> NIL_NODE) and (Length(ATree.Source.SwitchEvents) > 0) and
    not ATree.Source.SwitchAt(ATree.Nodes[ANode].LastToken + 1, optX);
end;

function ArgHeadKind(const ASym: TSemaSymbol): TSemaSymbolKind;
begin
  Result := ASym.Kind;
  if (Result = skConst) and (sfWriteableConst in ASym.Flags) then
    Result := skVar;
end;

function ByRefShapeRejects(ACoreKind: TPasNodeKind;
  AHeadKind: TSemaSymbolKind; AOpenArray: Boolean): Boolean;
begin
  case ACoreKind of
    nkIntLit, nkRealLit, nkStrLit, nkNilLit, nkCaretChar, nkUnaryOp,
    nkBinaryOp, nkInlineIf, nkAnonMethod:
      Result := True;
    nkSetCtor:
      Result := not AOpenArray;
    nkIdent, nkMember:
      if AOpenArray then
        Result := AHeadKind in [skConst, skEnumValue]
      else
        Result := AHeadKind in [skConst, skEnumValue, skProperty, skRoutine];
    nkCall:
      Result := (AHeadKind = skRoutine) and not AOpenArray;
  else
    Result := False;
  end;
end;

function IsAddrOfExpr(const ATree: TPasTree; ANode: Integer;
  out AOperand: Integer): Boolean;
begin
  AOperand := NIL_NODE;
  ANode := PeelParens(ATree, ANode);
  Result := (ANode <> NIL_NODE) and (ATree.Nodes[ANode].Kind = nkUnaryOp) and
    (ATree.Source.VisibleKind(ATree.Nodes[ANode].Aux) = tkAt) and
    (ATree.Nodes[ANode].FirstChild <> NIL_NODE);
  if Result then
    AOperand := PeelParens(ATree, ATree.Nodes[ANode].FirstChild);
end;

function UntypedConstShapeRejects(ACoreKind: TPasNodeKind;
  AHeadKind: TSemaSymbolKind; ACharLit, AConstNumber, AAddrOfElem,
  AConstCtor, AConvCall: Boolean): Boolean;
begin
  case ACoreKind of
    nkSetCtor:
      Result := not AConstCtor;
    nkCall:
      Result := AConvCall;
    nkIntLit, nkRealLit, nkNilLit, nkCaretChar, nkBinaryOp, nkInlineIf:
      Result := True;
    nkUnaryOp:
      Result := not AAddrOfElem;
    nkStrLit:
      Result := ACharLit;
    nkIdent, nkMember:
      Result := (AHeadKind = skEnumValue) or
        (AHeadKind = skConst) and AConstNumber;
  else
    Result := False;
  end;
end;

function SingleElemShape(ACoreKind: TPasNodeKind; AHeadKind: TSemaSymbolKind;
  ATypedConst: Boolean): Boolean;
begin
  case ACoreKind of
    nkIndex, nkDeref, nkCall:
      Result := True;
    nkIdent, nkMember:
      Result := (AHeadKind in [skVar, skParam, skField, skProperty,
        skRoutine]) or (AHeadKind = skConst) and ATypedConst;
  else
    Result := False;
  end;
end;

function ByRefFitRejects(AFit: Integer; AKnown: Boolean): Boolean;
begin
  Result := AKnown and (AFit = 1);
end;

function VariantIntfRank(const AIntfName: string): Integer;
const
  // A Variant's own raw rank, its Variant line (ConvThreshold): an untyped
  // parameter ranks at CRankLossless + this.
  CVariantLine = 12;
begin
  if AIntfName = 'idispatch' then
    Result := CRankLossless + CVariantLine + 2
  else if (AIntfName = 'iinterface') or (AIntfName = 'iunknown') then
    Result := CRankLossless + CVariantLine + 1
  else
    Result := 0;
end;

function ProcConvRank(AConv: TSemaProcConv): Integer;
begin
  case AConv of
    pcResultExact: Result := 1010;
    pcSameSig: Result := 1000;
    pcToReference: Result := 990;
  else
    Result := 980;
  end;
end;

function ProcKindsMeet(AFrom, ATo: TSemaProcKind;
  out AConv: TSemaProcConv): Boolean;
begin
  AConv := pcSameSig;
  Result := True;
  if (AFrom = pkUnknown) or (ATo = pkUnknown) then
  begin
    if ATo = pkReference then
      AConv := pcToReference;
    Exit;
  end;
  if AFrom = pkReference then
  begin
    AConv := pcRefCopy;
    Exit(ATo = pkReference);
  end;
  if ATo = pkReference then
    AConv := pcToReference
  else
    Result := AFrom = ATo;
end;

function ParamModeOf(const AModel: TPasSemaModel; ASym: Integer): Integer;
var
  LDecl, LParam: Integer;
  LFlags: TPasNodeFlags;
begin
  Result := -1;
  if (ASym < 0) or (ASym >= AModel.SymCount) or
     (AModel.Symbols[ASym].Kind <> skParam) then
    Exit;
  LDecl := AModel.Symbols[ASym].DeclNode;
  if LDecl = NIL_NODE then
    Exit;
  LParam := AModel.Tree.Nodes[LDecl].Parent;
  if (LParam = NIL_NODE) or (AModel.Tree.Nodes[LParam].Kind <> nkParam) then
    Exit;
  LFlags := AModel.Tree.Nodes[LParam].Flags;
  if nfVar in LFlags then
    Result := 2
  else if nfOut in LFlags then
    Result := 3
  else if nfConst in LFlags then
    Result := 1
  else
    Result := 0;
end;

function DirectiveConvOf(const AModel: TPasSemaModel; ANode: Integer): Integer;
var
  LChild, LVis: Integer;

  function IsW(const AWord: string): Boolean;
  begin
    Result := AModel.Tree.Source.VisibleTextEquals(LVis, AWord);
  end;

begin
  Result := 0;
  if ANode = NIL_NODE then
    Exit;
  if AModel.Demoted then
    Exit(-1);
  LChild := AModel.Tree.Nodes[ANode].FirstChild;
  while LChild <> NIL_NODE do
  begin
    if AModel.Tree.Nodes[LChild].Kind = nkDirective then
    begin
      LVis := AModel.Tree.Nodes[LChild].FirstToken;
      if (LVis < 0) or (LVis > High(AModel.Tree.Source.Visible)) then
        Exit(-1);
      if IsW('register') then
        Result := 0
      else if IsW('pascal') then
        Result := 1
      else if IsW('cdecl') then
        Result := 2
      else if IsW('stdcall') or IsW('winapi') then
        Result := 3
      else if IsW('safecall') then
        Result := 4;
    end;
    LChild := AModel.Tree.Nodes[LChild].NextSibling;
  end;
end;

function ProcTypeKind(const AModel: TPasSemaModel; ADef: Integer): TSemaProcKind;
begin
  case AModel.Tree.Nodes[ADef].Aux of
    1: Result := pkMethod;
    2: Result := pkReference;
  else
    Result := pkPlain;
  end;
end;

function RoutineNodeOf(const AModel: TPasSemaModel; ASym: Integer): Integer;
begin
  Result := AModel.Symbols[ASym].DeclNode;
  while (Result <> NIL_NODE) and
        (AModel.Tree.Nodes[Result].Kind <> nkRoutine) do
    Result := AModel.Tree.Nodes[Result].Parent;
end;

function RoutineProcKind(const AModel: TPasSemaModel; ASym: Integer;
  out AConv: Integer): TSemaProcKind;
var
  LRoutine, LScope, LChild, LVis: Integer;
begin
  Result := pkPlain;
  LRoutine := RoutineNodeOf(AModel, ASym);
  AConv := DirectiveConvOf(AModel, LRoutine);
  LScope := AModel.Symbols[ASym].Scope;
  if (LScope = NIL_SCOPE) or (AModel.Scopes[LScope].StructSym = NIL_SYM) then
    Exit;
  Result := pkMethod;
  // A class method (`class` sets Aux 1 on its nkRoutine) is plain when it
  // says `static`.
  if (LRoutine = NIL_NODE) or (AModel.Tree.Nodes[LRoutine].Aux <> 1) then
    Exit;
  if AModel.Demoted then
    Exit(pkUnknown);
  LChild := AModel.Tree.Nodes[LRoutine].FirstChild;
  while LChild <> NIL_NODE do
  begin
    if AModel.Tree.Nodes[LChild].Kind = nkDirective then
    begin
      LVis := AModel.Tree.Nodes[LChild].FirstToken;
      if (LVis >= 0) and (LVis <= High(AModel.Tree.Source.Visible)) and
         AModel.Tree.Source.VisibleTextEquals(LVis, 'static') then
        Exit(pkPlain);
    end;
    LChild := AModel.Tree.Nodes[LChild].NextSibling;
  end;
end;

function ScaledFit(AFit, ARank: Integer): Integer;
begin
  if AFit < 0 then
    Exit(-1);
  if AFit = 0 then
    Exit(0);
  Result := AFit * CConvScale + ARank;
end;

function ArgStructNeedsConv(AParCat, AArgCat: TSemaTypeCat): Boolean;
begin
  // ArgStructRejects' cases, without the operators.
  Result := ((AParCat = tcRecord) and
             (AArgCat in [tcRecord, tcInteger, tcFloat, tcBoolean, tcChar,
              tcEnum, tcClass, tcPointer, tcSet, tcInterface, tcNil,
              tcClassOf])) or
            ((AParCat = tcArray) and
             (AArgCat in [tcRecord, tcClass, tcInterface])) or
            ((AArgCat = tcArray) and
             (AParCat in [tcRecord, tcClass, tcInterface]));
end;

function CallFirstArg(const ATree: TPasTree; ACall: Integer): Integer;
begin
  if ATree.Nodes[ACall].Kind = nkAmbiguous then
    Exit(ATree.LastChild(ACall));
  Result := ATree.Nodes[ACall].FirstChild;   // the callee
  if Result <> NIL_NODE then
    Result := ATree.Nodes[Result].NextSibling;
end;

function CallArgCount(const AModel: TPasSemaModel; ACall: Integer;
  out ATrailing: Boolean): Integer;
var
  LArg, LN: Integer;
begin
  Result := 0;
  ATrailing := False;
  LArg := CallFirstArg(AModel.Tree, ACall);
  while LArg <> NIL_NODE do
  begin
    case AModel.Tree.Nodes[LArg].Kind of
      nkMissing:
        ATrailing := True;
      nkAmbiguous:
        begin
          LN := AModel.AmbigArgCount(LArg);
          if LN < 0 then
            Exit(-1);
          Inc(Result, LN);
        end;
    else
      Inc(Result);
    end;
    LArg := AModel.Tree.Nodes[LArg].NextSibling;
  end;
end;

function ScalarEnumMismatch(ADst, ASrc: TSemaTypeCat): Boolean;
const
  CScalar = [tcInteger, tcFloat, tcBoolean, tcChar];
begin
  Result := ((ASrc = tcEnum) and (ADst in CScalar)) or
    ((ADst = tcEnum) and (ASrc in CScalar));
end;

function IsBracketToScalar(ADst: TSemaTypeCat): Boolean;
begin
  Result := ADst in [tcInteger, tcFloat, tcBoolean, tcChar, tcString,
    tcPointer, tcNil, tcEnum, tcClass, tcInterface, tcProc, tcClassOf, tcFile,
    tcVariant];
end;

// Does AValue fit the integer type of rank ARank / signedness AUns?
function OpFits(AValue: Int64; ARank: Integer; AUns: Boolean): Boolean;
begin
  case ARank of
    1:
      if AUns then
        Result := (AValue >= 0) and (AValue <= High(Byte))
      else
        Result := (AValue >= Low(ShortInt)) and (AValue <= High(ShortInt));
    2:
      if AUns then
        Result := (AValue >= 0) and (AValue <= High(Word))
      else
        Result := (AValue >= Low(SmallInt)) and (AValue <= High(SmallInt));
    3:
      if AUns then
        Result := (AValue >= 0) and (AValue <= High(Cardinal))
      else
        Result := (AValue >= Low(Integer)) and (AValue <= High(Integer));
  else
    Result := not AUns or (AValue >= 0);
  end;
end;

function CharFactsWidth(const AF: TSemaOpFacts): Byte;
begin
  case AF.Text of
    stkAnsiChar: Result := 1;
    stkChar: Result := 2;
  else
    Result := 0;
  end;
end;

procedure SubrangeOpFacts(ALo, AHi: Int64; var AF: TSemaOpFacts);
begin
  if (ALo > AHi) or (AF.Cat <> tcInteger) then
    Exit;
  if (ALo >= Low(Integer)) and (AHi <= High(Integer)) then
    AF.NonNeg := ALo >= 0
  else
  begin
    AF.SubBase := True;
    AF.Rank := 4;
    AF.Unsigned := False;
    if (ALo >= 0) and (AHi <= High(Cardinal)) then
    begin
      AF.Rank := 3;
      AF.Unsigned := True;
    end;
  end;
end;

// The (rank, signedness) integer operand AF computes in beside AOther: a
// rankless type is an Integer; a constant takes AOther's shape when its
// value fits it, else the shape of its value.
procedure OpShape(const AF, AOther: TSemaOpFacts; out ARank: Integer;
  out AUns: Boolean);
var
  LV: Int64;
begin
  ARank := AF.Rank;
  AUns := AF.Unsigned;
  if ARank = 0 then
  begin
    ARank := 3;
    AUns := False;
  end;
  if not AF.IntConst then
    Exit;
  // A folded operator of a 64-bit type keeps it: `I * (Int64(5) * 2)` and
  // `I + (5000000000 - 4999999990)` are Int64, where one of 32 bits or less
  // adapts by its value (`B and (Cardinal(5) * 2)` Byte; dcc64 37.0,
  // 2026-11-05).
  if AF.IntFolded and (AF.Rank = 4) then
    Exit;
  if (AOther.Cat = tcInteger) and not AOther.IntConst then
  begin
    OpShape(AOther, AF, ARank, AUns);
    if OpFits(AF.IntValue, ARank, AUns) then
      Exit;
  end
  else if AF.IntFolded and (AF.Rank > 0) then
  begin
    // Beside another constant a folded operator is its own type.
    ARank := AF.Rank;
    AUns := AF.Unsigned;
    Exit;
  end;
  LV := AF.IntValue;
  AUns := False;
  if (LV >= Low(ShortInt)) and (LV <= High(ShortInt)) then
    ARank := 1
  else if (LV >= 0) and (LV <= High(Byte)) then
  begin
    ARank := 1;
    AUns := True;
  end
  else if (LV >= Low(SmallInt)) and (LV < 0) then
    ARank := 2
  else if (LV >= Low(Integer)) and (LV <= High(Integer)) then
    ARank := 3
  else if (LV >= 0) and (LV <= High(Cardinal)) then
  begin
    ARank := 3;
    AUns := True;
  end
  else
    ARank := 4;
end;

function OperatorAnswer(AOp: TPasTokenKind; AUnary: Boolean;
  const AL, AR: TSemaOpFacts; ASameType, AIs64: Boolean): TSemaOpAnswer;

  // The builtin of integer shape (ARank, AUns) - never an operand's own
  // name: dcc says Int64 for `NI + I` on Win64 and for `Lg + I` on the LP64
  // targets, where LongInt is a type of its own (local/probe-b37 L).
  function IntAns(ARank: Integer; AUns: Boolean; ARL, ARR: Integer;
    ALU, ARU: Boolean): TSemaOpAnswer;
  begin
    case ARank of
      1:
        if AUns then Result := oaByte else Result := oaShortInt;
      2:
        if AUns then Result := oaWord else Result := oaSmallInt;
      3:
        if AUns then Result := oaCardinal else Result := oaInteger;
    else
      if AUns then Result := oaUInt64 else Result := oaInt64;
    end;
  end;

  function IsInt(const AF: TSemaOpFacts): Boolean;
  begin
    Result := AF.Cat = tcInteger;
  end;

  // A real result (audit A3-33, B4-07, B4-09).
  function RealAns: TSemaOpAnswer;
  begin
    Result := oaExtended;
    if not AIs64 then
      Exit;
    if AUnary then
    begin
      if AL.Curr or AL.CurrLit then
        Result := oaCurrency
      else if AL.Comp then
        Result := oaComp;
    end
    else if AOp = tkSlash then
    begin
      if AL.Curr and not AR.Curr then
      begin
        if IsInt(AR) or ((AR.Cat = tcFloat) and not AR.RealLit) then
          Result := oaCurrency;
      end
      else if AR.Curr and not AL.Curr then
      begin
        if IsInt(AL) then
          Result := oaCurrency;
      end
      else if AR.Comp and IsInt(AL) then
        Result := oaComp;
    end
    else if AL.Curr or AR.Curr then
      Result := oaCurrency
    else if AL.Comp or AR.Comp then
    begin
      if (AL.Comp or IsInt(AL)) and (AR.Comp or IsInt(AR)) then
        Result := oaComp;
    end
    else if AOp in [tkPlus, tkMinus] then
    begin
      // Two Currency-shaped constants add as Currency, and so does a NAMED
      // one with an integer; a literal with an integer is Extended
      // (local/probe-b36 C2, C3).
      if (AL.CurrLit and AR.CurrLit) or
         (AL.CurrLit and AL.CurrNamed and IsInt(AR)) or
         (AR.CurrLit and AR.CurrNamed and IsInt(AL)) then
        Result := oaCurrency;
    end;
  end;

  function Arith: TSemaOpAnswer;
  var
    LRL, LRR: Integer;
    LLU, LRU: Boolean;
  begin
    if (AL.Cat = tcFloat) or (AR.Cat = tcFloat) then
      Exit(RealAns);
    OpShape(AL, AR, LRL, LLU);
    OpShape(AR, AL, LRR, LRU);
    if (LRL < 3) and (LRR < 3) then
      Exit(oaInteger);
    // A subrange or an operator that cannot be negative meets a Cardinal
    // as unsigned.
    if AL.NonNeg and (LRR = 3) and LRU then
      LLU := True;
    if AR.NonNeg and (LRL = 3) and LLU then
      LRU := True;
    // So does a non-negative constant beside a Cardinal constant: `$FFFFFFFF
    // - 1`, `2 + 4294967293` are Cardinal, `4294967295 + 1` and `0 -
    // 4294967295` E2099; `-1 + 4294967295` meets it in Int64 (W1024; 4.2.1,
    // dcc64 37.0, 2026-11-21, local/probe-park/sa4-const T2).
    if AL.IntConst and AR.IntConst then
    begin
      if (AL.IntValue >= 0) and (LRR = 3) and LRU then
        LLU := True;
      if (AR.IntValue >= 0) and (LRL = 3) and LLU then
        LRU := True;
    end;
    if (LRL = 4) or (LRR = 4) then
      Exit(IntAns(4, ((LRL = 4) and LLU) or ((LRR = 4) and LRU), LRL, LRR,
        LLU, LRU));
    // A 32-bit unsigned operand beside a signed one meets it in Int64.
    if LLU <> LRU then
    begin
      if ((LRL = 3) and LLU) or ((LRR = 3) and LRU) then
        Exit(oaInt64);
      Exit(IntAns(3, False, LRL, LRR, LLU, LRU));
    end;
    Result := IntAns(3, LLU, LRL, LRR, LLU, LRU);
  end;

  function Bitwise: TSemaOpAnswer;
  const
    CLo: array[0..4] of Int64 = (Low(ShortInt), 0, Low(SmallInt), 0,
      Low(Integer));
    CHi: array[0..4] of Int64 = (High(ShortInt), High(Byte), High(SmallInt),
      High(Word), High(Integer));
    CRank: array[0..4] of Integer = (1, 1, 2, 2, 3);
    CUns: array[0..4] of Boolean = (False, True, False, True, False);
  var
    LRL, LRR, LIdx: Integer;
    LLU, LRU: Boolean;
    LLo, LHi: Int64;

    // Can operand AF (signed by OpShape: AUns False) hold a negative value?
    // A constant only when its value is one, a subrange only when its range
    // reaches below 0.
    function MayBeNegative(const AF: TSemaOpFacts; AUns: Boolean): Boolean;
    begin
      Result := not AUns and not AF.NonNeg and
        not (AF.IntConst and (AF.IntValue >= 0));
    end;

    procedure Cover(ARank: Integer; AUns: Boolean);
    var
      LI: Integer;
    begin
      for LI := 0 to 4 do
        if (CRank[LI] = ARank) and (CUns[LI] = AUns) then
        begin
          if CLo[LI] < LLo then
            LLo := CLo[LI];
          if CHi[LI] > LHi then
            LHi := CHi[LI];
        end;
    end;

  begin
    // Two constants by value fold, typed by the result as a constant
    // expression is (3.2.1): Integer, then Cardinal, then Int64 (`4 and
    // $7F`, `Cardinal($FFFFFFFF) and 1` Integer, `$FF000000 or 0`, `-1 and
    // $FFFFFFFF` Cardinal, `-1 xor KC` Int64; dcc64 37.0, 2026-11-13). A
    // folded 64-bit operator keeps its type.
    if AL.IntConst and AR.IntConst and
       not (AL.IntFolded and (AL.Rank = 4)) and
       not (AR.IntFolded and (AR.Rank = 4)) then
    begin
      case AOp of
        tkAnd: LLo := AL.IntValue and AR.IntValue;
        tkOr: LLo := AL.IntValue or AR.IntValue;
      else
        LLo := AL.IntValue xor AR.IntValue;
      end;
      if (LLo >= Low(Integer)) and (LLo <= High(Integer)) then
        Exit(oaInteger);
      if (LLo >= 0) and (LLo <= High(Cardinal)) then
        Exit(oaCardinal);
      Exit(oaInt64);
    end;
    OpShape(AL, AR, LRL, LLU);
    OpShape(AR, AL, LRR, LRU);
    if (LRL = 4) or (LRR = 4) then
      Exit(IntAns(4, ((LRL = 4) and LLU) or ((LRR = 4) and LRU), LRL, LRR,
        LLU, LRU));
    if (LRL = 3) or (LRR = 3) then
    begin
      // `or` / `xor` of a Cardinal with an operand that can be negative
      // meet in Int64 (W1024: `C or Sh`, `C xor I`, `C or -1`, `C or XN5`
      // of a `-5..5`); `and` stays Cardinal, and so does either with an
      // unsigned operand, a non-negative constant (`$FF000000 or 0`) or a
      // subrange that cannot be negative.
      // Two constants fold, typed by their value (3.2.1): not this rule.
      if (AOp in [tkOr, tkXor]) and not (AL.IntConst and AR.IntConst) and
         (((LRL = 3) and LLU and MayBeNegative(AR, LRU)) or
          ((LRR = 3) and LRU and MayBeNegative(AL, LLU))) then
        Exit(oaInt64);
      Exit(IntAns(3, ((LRL = 3) and LLU) or ((LRR = 3) and LRU), LRL, LRR,
        LLU, LRU));
    end;
    LLo := 0;
    LHi := 0;
    Cover(LRL, LLU);
    Cover(LRR, LRU);
    for LIdx := 0 to 4 do
      if (CLo[LIdx] <= LLo) and (CHi[LIdx] >= LHi) then
        Exit(IntAns(CRank[LIdx], CUns[LIdx], LRL, LRR, LLU, LRU));
    Result := oaInteger;
  end;

  // `shl` / `shr` and unary `-` / `+`: the left operand alone decides.
  function LeftOnly(ANegate: Boolean): TSemaOpAnswer;
  var
    LRL: Integer;
    LLU: Boolean;
  begin
    OpShape(AL, Default(TSemaOpFacts), LRL, LLU);
    if LRL < 3 then
      Result := oaInteger
    else if ANegate and (LRL = 3) and LLU then
      Result := oaInt64     // `-C` of a Cardinal (B4-06)
    else
      Result := IntAns(LRL, LLU, LRL, 0, LLU, False);
  end;

const
  // What meets a Variant in an operator for a Variant result (4.2.1).
  CVarPeer = [tcVariant, tcInteger, tcFloat, tcString, tcChar, tcBoolean,
    tcEnum];
var
  LNum: Boolean;
begin
  Result := oaNone;
  // A Variant operand: the operation is the Variant's, of the leftmost
  // Variant operand's type - `V + 1`, `I + V`, `-V`, `not V`, `V and Bo`
  // are Variant, `O + V` OleVariant, `V + O` Variant; a comparison stays
  // Boolean. Beside a set or a pointer dcc refuses (E2008 / E2015), and
  // `in` with a Variant on either side (E2015) - a comparison and `in`
  // too are untyped then, which leaves dcc's one error (4.2.1; dcc64 37.0,
  // 2026-11-25/26, local/sa8-2026-11 V1, V2, local/sa9-2026-11 V3, V4).
  if AUnary then
  begin
    if (AL.Cat = tcVariant) and (AOp in [tkMinus, tkPlus, tkNot]) then
      Exit(oaLeft);
  end
  else if ((AL.Cat = tcVariant) or (AR.Cat = tcVariant)) and
          ((AOp = tkIn) or (AL.Cat in [tcSet, tcPointer, tcNil]) or
           (AR.Cat in [tcSet, tcPointer, tcNil])) then
    Exit(oaNone)
  else if ((AL.Cat = tcVariant) or (AR.Cat = tcVariant)) and
          (AL.Cat in CVarPeer) and (AR.Cat in CVarPeer) and
          not (AOp in [tkEqual, tkNotEqual, tkLess, tkLessEqual, tkGreater,
            tkGreaterEqual, tkIn, tkIs]) then
  begin
    if AL.Cat = tcVariant then
      Exit(oaLeft);
    Exit(oaRight);
  end;
  if AUnary then
  begin
    case AOp of
      tkMinus, tkPlus:
        case AL.Cat of
          tcInteger: Result := LeftOnly(AOp = tkMinus);
          tcFloat: Result := RealAns;
        end;
      tkNot:
        case AL.Cat of
          tcBoolean: Result := oaBoolean;
          tcInteger: Result := oaLeft;   // `not B` over a Byte is a Byte
        end;
      tkAt:
        Result := oaPointer;
    end;
    Exit;
  end;
  if AOp in [tkEqual, tkNotEqual, tkLess, tkLessEqual, tkGreater,
     tkGreaterEqual, tkIn, tkIs] then
    Exit(oaBoolean);
  LNum := (AL.Cat in [tcInteger, tcFloat]) and (AR.Cat in [tcInteger, tcFloat]);
  case AOp of
    tkPlus:
      if LNum then
        Result := Arith
      else if (AL.Cat in [tcChar, tcString]) and
              (AR.Cat in [tcChar, tcString]) then
        Result := TextJoinAnswer(AL, AR, ASameType)
      else if (AL.Cat = tcSet) and ((AR.Cat = tcSet) or AR.SetCtor) then
        Result := oaLeft
      else if (AL.Cat = tcPointer) and (AR.Cat = tcInteger) then
        Result := oaLeft
      else if (AL.Cat = tcInteger) and (AR.Cat = tcPointer) then
        Result := oaRight;
    tkMinus, tkStar:
      if LNum then
        Result := Arith
      else if (AL.Cat = tcSet) and ((AR.Cat = tcSet) or AR.SetCtor) then
        Result := oaLeft   // `St - [e1]` is St's type; `[e1] + St` is not
      else if (AOp = tkMinus) and (AL.Cat = tcPointer) and
              (AR.Cat = tcInteger) then
        Result := oaLeft
      // Two pointers: the distance in elements, a NativeInt (`PA - PB`
      // Integer on 32-bit targets, Int64 on 64-bit ones; 4.2.1).
      else if (AOp = tkMinus) and (AL.Cat = tcPointer) and
              (AR.Cat = tcPointer) then
      begin
        if AIs64 then
          Result := oaInt64
        else
          Result := oaInteger;
      end;
    tkSlash:
      if LNum then
        Result := RealAns;
    tkDiv, tkMod:
      if IsInt(AL) and IsInt(AR) then
        Result := Arith;
    tkShl, tkShr:
      if IsInt(AL) and IsInt(AR) then
        Result := LeftOnly(False);
    tkAnd, tkOr, tkXor:
      if (AL.Cat = tcBoolean) and (AR.Cat = tcBoolean) then
        Result := oaBoolean
      else if IsInt(AL) and IsInt(AR) then
        Result := Bitwise;
  end;
end;

function TextJoinAnswer(const AL, AR: TSemaOpFacts;
  ASameType: Boolean): TSemaOpAnswer;
const
  CLit = [stkLit, stkCharLit];
  CAnsiKinds = [stkShort, stkAnsi, stkCodePage, stkRaw, stkAnsiChar];
var
  LOther: TSemaTextKind;
  LOwn: TSemaOpAnswer;
begin
  if (AL.Text in CLit) or (AR.Text in CLit) then
  begin
    if (AL.Text in CLit) and (AR.Text in CLit) then
      Exit(oaString);
    if AL.Text in CLit then
    begin
      LOther := AR.Text;
      LOwn := oaRight;
    end
    else
    begin
      LOther := AL.Text;
      LOwn := oaLeft;
    end;
    case LOther of
      stkUni, stkChar, stkAnsiChar: Result := oaString;
      stkAnsi, stkWide, stkCodePage, stkRaw: Result := LOwn;
      stkShort: Result := oaAnsiString;
    else
      Result := oaUntyped;
    end;
    Exit;
  end;
  if (AL.Text in [stkUni, stkChar]) or (AR.Text in [stkUni, stkChar]) then
    Exit(oaString);
  if (AL.Text = stkWide) or (AR.Text = stkWide) then
    Exit(oaWideString);
  if ASameType then
    case AL.Text of
      stkShort: Exit(oaAnsiString);
      stkAnsiChar: Exit(oaShortString);
      stkAnsi, stkCodePage, stkRaw: Exit(oaLeft);
    else
      Exit(oaUntyped);
    end;
  if not (AL.Text in CAnsiKinds) or not (AR.Text in CAnsiKinds) then
    Exit(oaUntyped);
  // RawByteString takes the other Ansi kind on its left (`U8 + RB` UTF8String,
  // `RB + A` RawByteString).
  if (AL.Text = stkRaw) or (AR.Text = stkRaw) then
  begin
    if AL.Text in [stkAnsi, stkCodePage, stkRaw] then
      Exit(oaLeft);
    Exit(oaUntyped);
  end;
  if (AL.Text in [stkShort, stkAnsi, stkAnsiChar]) and
     (AR.Text in [stkShort, stkAnsi, stkAnsiChar]) then
    Exit(oaAnsiString);
  // Two code pages (`U8 + A`, `SS + U8`, `U8 + AC`) meet in string.
  Result := oaString;
end;

function InlineIfAnswer(const AL, AR: TSemaOpFacts;
  ASameType, AIs64: Boolean): TSemaOpAnswer;
const
  CLo: array[0..6] of Int64 = (Low(ShortInt), 0, Low(SmallInt), 0,
    Low(Integer), 0, Low(Int64));
  CHi: array[0..6] of Int64 = (High(ShortInt), High(Byte), High(SmallInt),
    High(Word), High(Integer), High(Cardinal), High(Int64));
  CAns: array[0..6] of TSemaOpAnswer = (oaShortInt, oaByte, oaSmallInt,
    oaWord, oaInteger, oaCardinal, oaInt64);
var
  LIdx: Integer;
  LLo, LHi, LLo2, LHi2: Int64;

  // The range branch AF stands for; False for one only a UInt64 holds.
  // A variable or a typed constant (`Byte(1)`, Rank 1 or 2) has its type's
  // range; an untyped constant - a literal, a folded operator, a true
  // constant typed by its value - the range of the type its VALUE takes:
  // a negative one the narrowest signed type's, a non-negative one
  // `0..High` of the narrowest signed type holding it, or the unsigned
  // type between (128..255 Byte, 32768..65535 Word).
  function BranchRange(const AF: TSemaOpFacts; out ALo, AHi: Int64): Boolean;
  var
    LV: Int64;
  begin
    Result := True;
    if AF.IntConst and not (AF.Rank in [1, 2]) then
    begin
      LV := AF.IntValue;
      if AF.Unsigned and (AF.Rank = 4) and (LV < 0) then
        Exit(False);   // past High(Int64): a UInt64 value
      if LV < 0 then
      begin
        AHi := High(ShortInt);
        if LV >= Low(ShortInt) then
          ALo := Low(ShortInt)
        else if LV >= Low(SmallInt) then
        begin
          ALo := Low(SmallInt);
          AHi := High(SmallInt);
        end
        else if LV >= Low(Integer) then
        begin
          ALo := Low(Integer);
          AHi := High(Integer);
        end
        else
        begin
          ALo := Low(Int64);
          AHi := High(Int64);
        end;
        Exit;
      end;
      ALo := 0;
      if LV <= High(ShortInt) then
        AHi := High(ShortInt)
      else if LV <= High(Byte) then
        AHi := High(Byte)
      else if LV <= High(SmallInt) then
        AHi := High(SmallInt)
      else if LV <= High(Word) then
        AHi := High(Word)
      else if LV <= High(Integer) then
        AHi := High(Integer)
      else if LV <= High(Cardinal) then
        AHi := High(Cardinal)
      else
        AHi := High(Int64);
      Exit;
    end;
    case AF.Rank of
      1: if AF.Unsigned then LIdx := 1 else LIdx := 0;
      2: if AF.Unsigned then LIdx := 3 else LIdx := 2;
      4: if AF.Unsigned then Exit(False) else LIdx := 6;
    else
      if AF.Unsigned then LIdx := 5 else LIdx := 4;   // rankless: Integer
    end;
    ALo := CLo[LIdx];
    AHi := CHi[LIdx];
  end;

begin
  if ASameType then
    Exit(oaLeft);
  if (AL.Cat in [tcChar, tcString]) and (AR.Cat in [tcChar, tcString]) then
  begin
    if (AL.Text = stkChar) and (AR.Text = stkCharLit) then
      Exit(oaLeft);
    if (AR.Text = stkChar) and (AL.Text = stkCharLit) then
      Exit(oaRight);
    if (AL.Text in [stkUni, stkChar, stkLit, stkCharLit]) or
       (AR.Text in [stkUni, stkChar, stkLit, stkCharLit]) then
      Exit(oaString);
    if (AL.Text = stkWide) or (AR.Text = stkWide) then
      Exit(oaWideString);
    Exit(oaNone);
  end;
  if (AL.Cat = tcInteger) and (AR.Cat = tcInteger) then
  begin
    // The branches meet in the narrowest type holding both ranges
    // (BranchRange): `if B then 1 else 2` is a ShortInt (0..127), `200 else
    // 2` a Byte, `-1 else 200` a SmallInt, `1 else 300` a SmallInt
    // (0..32767), `40000 else 0` a Word, `W else -1` an Integer, `C else
    // -1` an Int64 (5.4.1; dcc32 / dcc64 37.0, 2026-12-11).
    if not BranchRange(AL, LLo, LHi) or not BranchRange(AR, LLo2, LHi2) then
      Exit(oaUInt64);
    if LLo2 < LLo then
      LLo := LLo2;
    if LHi2 > LHi then
      LHi := LHi2;
    for LIdx := 0 to 6 do
      if (CLo[LIdx] <= LLo) and (CHi[LIdx] >= LHi) then
        Exit(CAns[LIdx]);
    Exit(oaUInt64);
  end;
  if (AL.Cat = tcFloat) and (AR.Cat = tcFloat) then
  begin
    if AIs64 and (AL.Curr or AR.Curr) then
      Exit(oaCurrency);
    Exit(oaExtended);
  end;
  Result := oaNone;
end;

{ The value of the decimal integer literal ANode, read off its token's own
  characters with the `_` separators skipped - no string is made of it:
  TryStrToUInt64's answer without its conversion setup. False when the
  literal is not decimal digits alone (a `$`, `%` or `&` spelling, anything
  unexpected) or runs past High(UInt64) - the caller's reading of the text
  answers those. }
function DecimalLiteralValue(const ATree: TPasTree; ANode: Integer;
  out AValue: UInt64): Boolean;
var
  LText: PChar;
  LLen, LIdx: Integer;
  LDigit: UInt64;
begin
  Result := False;
  AValue := 0;
  ATree.NodeSlice(ANode, LText, LLen);
  for LIdx := 0 to LLen - 1 do
    if LText[LIdx] <> '_' then
    begin
      if (LText[LIdx] < '0') or (LText[LIdx] > '9') then
        Exit(False);
      LDigit := UInt64(Ord(LText[LIdx]) - Ord('0'));
      if AValue > (High(UInt64) - LDigit) div 10 then
        Exit(False);
      AValue := AValue * 10 + LDigit;
      Result := True;   // a digit at least
    end;
end;

function IntLiteralValue(const ATree: TPasTree; ANode: Integer;
  out AValue: Int64): Boolean;
var
  LU: UInt64;

  // A `%` or `$` literal, by its text. A decimal one is
  // DecimalLiteralValue's: one it refused has a stray character or is past
  // High(UInt64), and is no value.
  function Spelled(out AU: UInt64): Boolean;
  var
    LTxt: string;
    LIdx: Integer;
  begin
    Result := False;
    AU := 0;
    LTxt := ATree.NodeText(ANode);
    if Pos('_', LTxt) > 0 then
      LTxt := StringReplace(LTxt, '_', '', [rfReplaceAll]);
    if (LTxt = '') or CharInSet(LTxt[1], ['0'..'9']) then
      Exit;
    if LTxt[1] = '%' then
    begin
      for LIdx := 2 to Length(LTxt) do
      begin
        if not CharInSet(LTxt[LIdx], ['0', '1']) or
           (AU > High(UInt64) shr 1) then
          Exit;
        AU := (AU shl 1) or UInt64(Ord(LTxt[LIdx]) - Ord('0'));
      end;
    end
    else if not TryStrToUInt64(LTxt, AU) then
      Exit;
    Result := True;
  end;

begin
  Result := False;
  AValue := 0;
  ANode := PeelParens(ATree, ANode);
  if ANode = NIL_NODE then
    Exit;
  if (ATree.Nodes[ANode].Kind = nkUnaryOp) and
     (ATree.Nodes[ANode].Aux >= 0) and
     (ATree.Nodes[ANode].Aux <= High(ATree.Source.Visible)) and
     (ATree.Source.VisibleKind(ATree.Nodes[ANode].Aux) in
      [tkMinus, tkPlus]) then
  begin
    if not IntLiteralValue(ATree, ATree.Nodes[ANode].FirstChild, AValue) then
      Exit;
    if ATree.Source.VisibleKind(ATree.Nodes[ANode].Aux) = tkMinus then
      AValue := -AValue;
    Exit(True);
  end;
  if ATree.Nodes[ANode].Kind <> nkIntLit then
    Exit;
  // Decimal, the usual literal, straight off the token; the text - a string
  // made, a managed local - only for another spelling (Spelled).
  if not DecimalLiteralValue(ATree, ANode, LU) and not Spelled(LU) then
    Exit;
  if LU > UInt64(High(Int64)) then
    Exit;
  AValue := Int64(LU);
  Result := True;
end;

function OrdinalNodeValue(const ATree: TPasTree; ANode, ADepth: Integer;
  const AName: TSemaOrdNameValue; out AValue: Int64): Boolean;

  // A character literal's ordinal (`'a'`, `''''`, `#65`, `^M`), by its text
  // - out of line: the string is a managed local, and a name or a number,
  // the usual node, makes none.
  function CharLiteral: Boolean;
  var
    LTxt: string;
  begin
    Result := False;
    LTxt := ATree.NodeText(ANode);
    if ATree.Nodes[ANode].Kind = nkCaretChar then
    begin
      if Length(LTxt) = 2 then
      begin
        AValue := Ord(UpCase(LTxt[2])) xor $40;
        Result := True;
      end;
    end
    else if (Length(LTxt) = 3) and (LTxt[1] = '''') and (LTxt[3] = '''') then
    begin
      AValue := Ord(LTxt[2]);
      Result := True;
    end
    else if LTxt = '''''''''' then
    begin
      AValue := Ord('''');
      Result := True;
    end
    else if (Length(LTxt) > 1) and (LTxt[1] = '#') and
            (Pos('#', LTxt, 2) = 0) and (Pos('''', LTxt) = 0) then
      Result := TryStrToInt64(StringReplace(Copy(LTxt, 2, MaxInt), '_',
        '', [rfReplaceAll]), AValue);
  end;

begin
  Result := False;
  AValue := 0;
  if ADepth > 8 then
    Exit;
  ANode := PeelParens(ATree, ANode);
  if ANode = NIL_NODE then
    Exit;
  case ATree.Nodes[ANode].Kind of
    nkIntLit, nkUnaryOp:
      begin
        Result := IntLiteralValue(ATree, ANode, AValue);
        // `-K` of a named constant.
        if not Result and (ATree.Nodes[ANode].Kind = nkUnaryOp) and
           (ATree.Nodes[ANode].Aux >= 0) and
           (ATree.Nodes[ANode].Aux <= High(ATree.Source.Visible)) and
           (ATree.Source.VisibleKind(ATree.Nodes[ANode].Aux) =
            tkMinus) and
           OrdinalNodeValue(ATree, ATree.Nodes[ANode].FirstChild, ADepth + 1,
             AName, AValue) then
        begin
          AValue := -AValue;
          Result := True;
        end;
      end;
    nkStrLit, nkCaretChar:
      Result := CharLiteral;
    nkIdent, nkMember:
      Result := Assigned(AName) and AName(ANode, ADepth + 1, AValue);
  end;
end;

function ConstExprKind(const ATree: TPasTree; ANode, ADepth: Integer;
  const AFacts: TSemaConstFactsFunc): TSemaConstKind;

  function IsConst(N: Integer): Boolean;
  begin
    Result := ConstExprKind(ATree, N, ADepth, AFacts) <> sckNone;
  end;

  // Is every node from AFrom on, along its siblings, a constant (one at
  // least)?
  function AllConst(AFrom: Integer): Boolean;
  begin
    Result := AFrom <> NIL_NODE;
    while Result and (AFrom <> NIL_NODE) do
    begin
      Result := IsConst(AFrom);
      AFrom := ATree.Nodes[AFrom].NextSibling;
    end;
  end;

  // A name: a constant by its facts. Out of line, as Call is: the facts are
  // managed records, and the literals and operators most of a constant
  // expression is made of ask for none.
  function Name(N: Integer): TSemaConstKind;
  var
    LF: TSemaConstFacts;
  begin
    Result := sckNone;
    LF := AFacts(N, ADepth);
    if LF.Role = scrConst then
    begin
      if LF.Typed then
        Result := sckTyped
      else
        Result := sckValue;
    end
    // A bare parameterless intrinsic: Pi.
    else if (LF.Role = scrIntrinsic) and
            (PasIntrinsicFold(LF.Intrinsic) = ifAlways) then
      Result := sckValue;
  end;

  // A typecast or an intrinsic over constants.
  function Call(N: Integer): TSemaConstKind;
  var
    LCallee, LArg: Integer;
    LF, LA: TSemaConstFacts;
  begin
    Result := sckNone;
    LCallee := ATree.Nodes[N].FirstChild;
    if LCallee = NIL_NODE then
      Exit;
    LArg := ATree.Nodes[LCallee].NextSibling;
    LF := AFacts(LCallee, ADepth);
    case LF.Role of
      scrType:
        // A typecast of one constant - a string or a character one to
        // a pointer type is an address, no constant (`PChar('abc')`,
        // `PChar(KC)`); what the argument is must be known for that.
        if (LArg <> NIL_NODE) and
           (ATree.Nodes[LArg].NextSibling = NIL_NODE) and IsConst(LArg) then
        begin
          if LF.Cat <> tcPointer then
            Exit(sckTyped);
          LA := AFacts(LArg, ADepth);
          if not (LA.Cat in [tcUnknown, tcString, tcChar]) then
            Result := sckTyped;
        end;
      scrIntrinsic:
        case PasIntrinsicFold(LF.Intrinsic) of
          ifAlways:
            Result := sckValue;
          ifSizeOf:
            if (LArg <> NIL_NODE) and
               not AFacts(LArg, ADepth).OpenArray then
              Result := sckValue;
          ifArgs:
            if AllConst(LArg) then
              Result := sckValue;
          ifPtr:
            if AllConst(LArg) then
              Result := sckTyped;
          ifIntArg:
            if (LArg <> NIL_NODE) and IsConst(LArg) and
               (AFacts(LArg, ADepth).Cat = tcInteger) then
              Result := sckValue;
          ifHigh:
            if LArg <> NIL_NODE then
            begin
              LA := AFacts(LArg, ADepth);
              if (LA.Role = scrType) or
                 ((LA.Role in [scrConst, scrValue]) and
                  (LA.Cat <> tcUnknown) and not LA.RunTime and
                  not LA.OpenArray) then
                Result := sckValue;
            end;
          ifLength:
            if (LArg <> NIL_NODE) and
               (AFacts(LArg, ADepth).StaticArray or IsConst(LArg)) then
              Result := sckValue;
          ifDefault:
            if LArg <> NIL_NODE then
            begin
              LA := AFacts(LArg, ADepth);
              if (LA.Role = scrType) and not LA.StaticArray and
                 not (LA.Cat in [tcUnknown, tcRecord, tcVariant]) then
                Result := sckTyped;
            end;
        end;
    end;
  end;

begin
  Result := sckNone;
  if ADepth > 8 then
    Exit;
  ANode := PeelParens(ATree, ANode);
  if ANode = NIL_NODE then
    Exit;
  case ATree.Nodes[ANode].Kind of
    nkIntLit, nkRealLit, nkStrLit, nkCaretChar:
      Result := sckValue;
    nkNilLit:
      Result := sckTyped;   // `[nil]` takes TArray<Pointer>
    nkUnaryOp:
      if not ((ATree.Nodes[ANode].Aux >= 0) and
              (ATree.Nodes[ANode].Aux <= High(ATree.Source.Visible)) and
              (ATree.Source.VisibleKind(ATree.Nodes[ANode].Aux) = tkAt)) and
         AllConst(ATree.Nodes[ANode].FirstChild) then
        Result := sckValue;
    nkBinaryOp, nkRange:
      if AllConst(ATree.Nodes[ANode].FirstChild) then
        Result := sckValue;
    nkSetCtor:
      // `[]` too.
      if (ATree.Nodes[ANode].FirstChild = NIL_NODE) or
         AllConst(ATree.Nodes[ANode].FirstChild) then
        Result := sckValue;
    nkIdent, nkMember:
      Result := Name(ANode);
    nkCall:
      Result := Call(ANode);
  end;
end;

function MayBeTypedConst(const ATree: TPasTree; ANode: Integer): Boolean;
begin
  ANode := PeelParens(ATree, ANode);
  Result := (ANode <> NIL_NODE) and
    (ATree.Nodes[ANode].Kind in [nkNilLit, nkIdent, nkMember, nkCall]);
end;

// A bound or an enumeration value: folded when AFacts is given.
function OrdinalBoundValue(const ATree: TPasTree; ANode, ADepth: Integer;
  const AName: TSemaOrdNameValue; const AFacts: TSemaConstFactsFunc;
  out AValue: Int64): Boolean;
begin
  if Assigned(AFacts) then
    Result := FoldedIntValue(ATree, ANode, ADepth, AFacts, AName, AValue)
  else
    Result := OrdinalNodeValue(ATree, ANode, ADepth, AName, AValue);
end;

function EnumElemValue(const ATree: TPasTree; AElem, ADepth: Integer;
  const AName: TSemaOrdNameValue; out AValue: Int64;
  const AFacts: TSemaConstFactsFunc): Boolean;
var
  LCur, LValue: Integer;
  LNext: Int64;
begin
  Result := False;
  AValue := -1;
  if (AElem = NIL_NODE) or (ATree.Nodes[AElem].Parent = NIL_NODE) then
    Exit;
  LCur := ATree.Nodes[ATree.Nodes[AElem].Parent].FirstChild;
  while LCur <> NIL_NODE do
  begin
    if ATree.Nodes[LCur].Kind = nkEnumValue then
    begin
      // nkEnumValue children: attribute groups, the name, then an optional
      // value.
      LValue := PasSkipAttrGroups(ATree, ATree.Nodes[LCur].FirstChild);
      if LValue <> NIL_NODE then
        LValue := ATree.Nodes[LValue].NextSibling;
      if LValue = NIL_NODE then
        Inc(AValue)
      else if OrdinalBoundValue(ATree, LValue, ADepth + 1, AName, AFacts,
              LNext) then
      begin
        AValue := LNext and $FFFFFFFF;
        if AValue > High(Integer) then
          AValue := AValue - $100000000;
      end
      else
        Exit;
    end;
    if LCur = AElem then
      Exit(True);
    LCur := ATree.Nodes[LCur].NextSibling;
  end;
end;

// OrdinalDefRange's reading, below it.
function OrdinalDefRangeOf(const ATree: TPasTree; ADef: Integer;
  const AName: TSemaOrdNameValue; out ALo, AHi: Int64;
  const AFacts: TSemaConstFactsFunc): Boolean; forward;

function OrdinalDefRange(const ATree: TPasTree; ADef: Integer;
  const AName: TSemaOrdNameValue; out ALo, AHi: Int64;
  const AFacts: TSemaConstFactsFunc): Boolean;
begin
  Result := False;
  ALo := 0;
  AHi := 0;
  // A bound reads the range of the type it names, whose bound reads the
  // next one's: `t2 = Low(t1)..High(t1); t1 = Low(t0)..High(t0)` folds one
  // declaration inside the other (through the typer's or the project's
  // OrdFacts), about 1.5 KB of stack a hop on Win64. The compiler takes such
  // a chain at any length (spec 1.4.1: each declaration is complete when it
  // is read); past SEMA_MAX_ORD_CHAIN the range is left unknown, which
  // decides nothing, rather than overflowing the stack.
  if (ADef = NIL_NODE) or (GOrdDefDepth >= SEMA_MAX_ORD_CHAIN) then
    Exit;
  Inc(GOrdDefDepth);
  try
    Result := OrdinalDefRangeOf(ATree, ADef, AName, ALo, AHi, AFacts);
  finally
    Dec(GOrdDefDepth);
  end;
end;

function OrdinalDefRangeOf(const ATree: TPasTree; ADef: Integer;
  const AName: TSemaOrdNameValue; out ALo, AHi: Int64;
  const AFacts: TSemaConstFactsFunc): Boolean;
var
  LCur: Integer;
  LV: Int64;
  LAny: Boolean;
begin
  Result := False;
  ALo := 0;
  AHi := 0;
  case ATree.Nodes[ADef].Kind of
    nkEnumType:
      begin
        LAny := False;
        LCur := ATree.Nodes[ADef].FirstChild;
        while LCur <> NIL_NODE do
        begin
          if ATree.Nodes[LCur].Kind = nkEnumValue then
          begin
            if not EnumElemValue(ATree, LCur, 0, AName, LV, AFacts) then
              Exit;
            if not LAny or (LV < ALo) then
              ALo := LV;
            if not LAny or (LV > AHi) then
              AHi := LV;
            LAny := True;
          end;
          LCur := ATree.Nodes[LCur].NextSibling;
        end;
        Result := LAny;
      end;
    nkSubrange:
      begin
        LCur := ATree.Nodes[ADef].FirstChild;
        Result := (LCur <> NIL_NODE) and
          OrdinalBoundValue(ATree, LCur, 0, AName, AFacts, ALo) and
          (ATree.Nodes[LCur].NextSibling <> NIL_NODE) and
          OrdinalBoundValue(ATree, ATree.Nodes[LCur].NextSibling, 0, AName,
            AFacts, AHi) and (ALo <= AHi);
      end;
  end;
end;

function OrdAnswer(const AF: TSemaOrdFacts): TSemaOpAnswer;
begin
  if AF.IsConst then
    Exit(oaInteger);
  if AF.Builtin <> '' then
    case AF.Cat of
      tcInteger:
        if AF.Rank = 4 then
          Exit(oaInteger)
        else
          Exit(oaLeft);
      tcChar:
        if AF.Builtin = 'ansichar' then
          Exit(oaByte)
        else
          Exit(oaWord);
      tcBoolean:
        if AF.Builtin = 'boolean' then
          Exit(oaShortInt)
        else if AF.Builtin = 'bytebool' then
          Exit(oaByte)
        else if AF.Builtin = 'wordbool' then
          Exit(oaWord)
        else
          Exit(oaInteger);
    end;
  if not AF.HasRange then
    Exit(oaInteger);
  if (AF.Lo >= -128) and (AF.Hi <= 127) then
    Result := oaShortInt
  else if (AF.Lo >= 0) and (AF.Hi <= 255) then
    Result := oaByte
  else if (AF.Lo >= -32768) and (AF.Hi <= 32767) then
    Result := oaSmallInt
  else if (AF.Lo >= 0) and (AF.Hi <= 65535) then
    Result := oaWord
  else if (AF.Lo >= 0) and (AF.Hi > High(Integer)) and
          (AF.Hi <= High(Cardinal)) then
    Result := oaCardinal
  else
    Result := oaInteger;
end;

function OrdStepAnswer(const AF: TSemaOrdFacts): TSemaOpAnswer;
begin
  if AF.Builtin <> '' then
  begin
    if AF.Rank <= 2 then
      Result := oaInteger
    else
      Result := oaLeft;
  end
  else if AF.HasRange and
          ((AF.Lo < Low(Integer)) or (AF.Hi > High(Integer))) then
    Result := oaInt64
  else
    Result := oaInteger;
end;

// The (rank, signedness) of integer answer AAns: OrdAnswerShape's, and the
// two 64-bit ones.
function IntAnswerShape(AAns: TSemaOpAnswer; out ARank: Byte;
  out AUns: Boolean): Boolean;
begin
  Result := True;
  case AAns of
    oaInt64:
      begin
        ARank := 4;
        AUns := False;
      end;
    oaUInt64:
      begin
        ARank := 4;
        AUns := True;
      end;
  else
    Result := OrdAnswerShape(AAns, ARank, AUns);
  end;
end;

// The constant AValue read by its value: it adapts to another operand as a
// literal of that value does (TSemaOpFacts.IntConst).
function ByValueFacts(AValue: Int64): TSemaOpFacts;
begin
  Result := Default(TSemaOpFacts);
  Result.Cat := tcInteger;
  Result.IntConst := True;
  Result.IntValue := AValue;
end;

// The value of an operator that computed in a 64-bit type: a value of that
// type, as a typecast's is - it does not adapt to the next operand (4.2.1,
// step 6: `UInt64(8) * 1024 * 1024 * 1024` multiplies in UInt64 three
// times, `(UInt64(8) * 1) - 9` is E2099; dcc64 37.0, 2026-11-30). A UInt64
// past High(Int64) is held as its bits, as a cast's value is.
function Wide64Facts(AValue: Int64; AUns: Boolean): TSemaOpFacts;
begin
  Result := Default(TSemaOpFacts);
  Result.Cat := tcInteger;
  Result.Rank := 4;
  Result.Unsigned := AUns;
  Result.IntValue := AValue;
end;

{ FoldedIntValue's walk: the value of ANode and the facts it mixes by as an
  operator's operand - by its value (ByValueFacts), or a typecast's or a
  typed true constant's Rank / Unsigned, which do not adapt (4.2.1).
  AOperand: ANode is an operator's operand and must be an INTEGER - a
  character, a Boolean, an enumeration value are ordinals OrdinalNodeValue
  reads too, but `not True` is no integer `not`. ADepth counts the names
  and calls followed (the cap a cycle of constants needs, 8), ANest the
  operators and calls ANode is nested in: an operator chain's left spine is
  as deep as the chain is long (audit A1-01), and every integer operand is
  folded (OpFacts) - a chain past 64 has no value here. AOverflow, when
  given, is set when ANode's OWN operator - its operands folded - leaves its
  type (dcc's E2099; FoldedIntOverflow); the operands are asked without it. }
function FoldIntNode(const ATree: TPasTree; ANode, ADepth, ANest: Integer;
  AOperand: Boolean; const AFacts: TSemaConstFactsFunc;
  const AName: TSemaOrdNameValue; out AF: TSemaOpFacts;
  AOverflow: PBoolean = nil): Boolean;
var
  LOp: TPasTokenKind;
  LV: Int64;

  // ANode's own operator overflows: its operands folded, its result not.
  function Overflow: Boolean;
  begin
    if AOverflow <> nil then
      AOverflow^ := True;
    Result := False;
  end;

  function OpTok(N: Integer): TPasTokenKind;
  begin
    if (ATree.Nodes[N].Aux >= 0) and
       (ATree.Nodes[N].Aux <= High(ATree.Source.Visible)) then
      Result := ATree.Source.VisibleKind(ATree.Nodes[N].Aux)
    else
      Result := tkUnknown;
  end;

  // Is the unary operator N, with no parentheses of its own, the first
  // factor of a `*` / `div` / `mod` / `and` / `shl` / `shr` term?
  function LeadsTerm(N: Integer): Boolean;
  var
    LUp: Integer;
  begin
    LUp := ATree.Nodes[N].Parent;
    Result := (LUp <> NIL_NODE) and (ATree.Nodes[LUp].Kind = nkBinaryOp) and
      (ATree.Nodes[LUp].FirstChild = N) and
      (OpTok(LUp) in [tkStar, tkDiv, tkMod, tkAnd, tkShl, tkShr]);
  end;

  // `-X`, `+X`, `not X`: `not` in X's type, Integer below 32 bits (`not
  // Byte(5)` is -6, `not Cardinal(5)` 4294967290, `not 200` -201); a result
  // outside `-`'s type is dcc's E2099 (`-KMin`), so no value.
  function Unary(N: Integer): Boolean;
  var
    LA: TSemaOpFacts;
    LRank: Integer;
    LR: Byte;
    LUns: Boolean;
  begin
    Result := False;
    if not FoldIntNode(ATree, ATree.Nodes[N].FirstChild, ADepth, ANest + 1,
       True, AFacts, AName, LA) then
      Exit;
    LV := LA.IntValue;
    case LOp of
      tkPlus:
        // `+X` of a 64-bit value keeps its type (`(+Int64(8)) * 1073741824`
        // compiles), where `-X` is read by its value again (`(-Int64(8)) *
        // 1073741824` is E2099; dcc64 37.0, 2026-11-30).
        if (LA.Rank = 4) and not LA.IntConst then
        begin
          AF := LA;
          Exit(True);
        end;
      tkMinus:
        begin
          if (LV = Low(Int64)) or
             not IntAnswerShape(OperatorAnswer(tkMinus, True, LA,
               Default(TSemaOpFacts), False, False), LR, LUns) or
             not OpFits(-LV, LR, LUns) then
            Exit(Overflow);
          LV := -LV;
          // The sign written before a term is the term's: `-Int64(8) *
          // 1073741824` is `-(Int64(8) * 1073741824)` and compiles. The
          // tree hangs the sign on the first factor, so there a signed
          // 64-bit operand keeps its type.
          if (LA.Rank = 4) and not LA.IntConst and not LA.Unsigned and
             LeadsTerm(N) then
          begin
            AF := Wide64Facts(LV, False);
            Exit(True);
          end;
        end;
      tkNot:
        begin
          OpShape(LA, Default(TSemaOpFacts), LRank, LUns);
          if LRank < 3 then
          begin
            LRank := 3;
            LUns := False;
          end;
          if LRank = 3 then
          begin
            if LUns then
              LV := (not LV) and $FFFFFFFF
            else
              LV := Integer((not LV) and $FFFFFFFF);
          end
          else if LUns then
            Exit   // past High(Int64)
          else
          begin
            AF := Wide64Facts(not LV, False);
            Exit(True);
          end;
        end;
    else
      Exit;
    end;
    AF := ByValueFacts(LV);
    Result := True;
  end;

  // `L op R`: + - * div mod in the type 4.2.1 gives the pair (a result
  // outside it is E2099, a zero divisor E2098: no value); and / or / xor
  // over 64 bits, as dcc widens a mixed-sign pair; shl / shr in the left
  // operand's type, Integer below 32 bits, the count masked to its width,
  // wrapping - shr logical (`-8 shr 1` 2147483644, `1 shl 33` 2,
  // `2147483647 shl 1` -2). dcc64 37.0, 2026-11-05.
  function Binary(N: Integer): Boolean;
  var
    LL, LR: TSemaOpFacts;
    LLeft, LRank: Integer;
    LShR: Byte;
    LUns, LMix: Boolean;
    A, B: Int64;
    LU: UInt64;
  begin
    Result := False;
    LLeft := ATree.Nodes[N].FirstChild;
    if (LLeft = NIL_NODE) or (ATree.Nodes[LLeft].NextSibling = NIL_NODE) or
       not FoldIntNode(ATree, LLeft, ADepth, ANest + 1, True, AFacts, AName,
         LL) or
       not FoldIntNode(ATree, ATree.Nodes[LLeft].NextSibling, ADepth,
         ANest + 1, True, AFacts, AName, LR) then
      Exit;
    A := LL.IntValue;
    B := LR.IntValue;
    case LOp of
      tkPlus, tkMinus, tkStar, tkDiv, tkMod:
        begin
          if not IntAnswerShape(OperatorAnswer(LOp, False, LL, LR, False,
             False), LShR, LUns) then
            Exit;
          // An answer of UInt64 (4.2.1). A UInt64 operand past High(Int64)
          // (`UInt64(-1)`) is a value an Int64 does not hold: no value. A
          // UInt64 with another unsigned operand or a constant that adapts
          // to it (one of Cardinal's values) computes in UInt64 - only a result outside 0 ..
          // High(UInt64) is E2099, and `UInt64(High(Int64)) + 1` is a value
          // not held here: none, and no overflow either. Beside a signed
          // operand or a negative constant (W1073) it computes in Int64,
          // below, and the result is not asked to be a UInt64: `UInt64(5) +
          // (-6)` is -1, `UInt64(High(Int64)) + High(Int64)` E2099.
          LMix := (LShR = 4) and LUns;
          if LMix and
             ((not LL.IntConst and LL.Unsigned and (LL.Rank = 4) and (A < 0)) or
              (not LR.IntConst and LR.Unsigned and (LR.Rank = 4) and (B < 0))) then
            Exit;
          if LMix and (A >= 0) and (B >= 0) and
             (LL.Unsigned or (LL.IntConst and (A <= High(Cardinal)))) and
             (LR.Unsigned or (LR.IntConst and (B <= High(Cardinal)))) then
          begin
            case LOp of
              tkPlus:
                LU := UInt64(A) + UInt64(B);   // both below 2^63: no wrap
              tkMinus:
                begin
                  if A < B then
                    Exit(Overflow);
                  LU := UInt64(A - B);
                end;
              tkStar:
                begin
                  if (B <> 0) and (UInt64(A) > High(UInt64) div UInt64(B)) then
                    Exit(Overflow);
                  LU := UInt64(A) * UInt64(B);
                end;
            else
              if B = 0 then
                Exit;
              if LOp = tkDiv then
                LU := UInt64(A div B)
              else
                LU := UInt64(A mod B);
            end;
            if LU > UInt64(High(Int64)) then
              Exit;   // past High(Int64): a UInt64 value, not held here
            AF := Wide64Facts(Int64(LU), True);
            Exit(True);
          end;
          case LOp of
            tkPlus:
              begin
                if ((B > 0) and (A > High(Int64) - B)) or
                   ((B < 0) and (A < Low(Int64) - B)) then
                  Exit(Overflow);
                LV := A + B;
              end;
            tkMinus:
              begin
                if ((B < 0) and (A > High(Int64) + B)) or
                   ((B > 0) and (A < Low(Int64) + B)) then
                  Exit(Overflow);
                LV := A - B;
              end;
            tkStar:
              begin
                if (A <> 0) and (B <> 0) then
                begin
                  if (A = Low(Int64)) or (B = Low(Int64)) or
                     (Abs(A) > High(Int64) div Abs(B)) then
                    Exit(Overflow);
                end;
                LV := A * B;
              end;
          else
            // div / mod: truncating, as Int64's; Low(Int64) by -1 overflows.
            if B = 0 then
              Exit;
            if B = -1 then
            begin
              if A = Low(Int64) then
                Exit(Overflow);
              if LOp = tkDiv then
                LV := -A
              else
                LV := 0;
            end
            else if LOp = tkDiv then
              LV := A div B
            else
              LV := A mod B;
          end;
          if not LMix and not OpFits(LV, LShR, LUns) then
            Exit(Overflow);
          // Computed in Int64 - a UInt64 beside a signed operand too (the
          // W1073 mix): a value of Int64.
          if LShR = 4 then
          begin
            AF := Wide64Facts(LV, False);
            Exit(True);
          end;
        end;
      tkAnd, tkOr, tkXor:
        begin
          case LOp of
            tkAnd: LV := A and B;
            tkOr: LV := A or B;
          else
            LV := A xor B;
          end;
          // Over a 64-bit operand the result is of the pair's 64-bit type
          // (`(UInt64(8) or 1) - 10` is E2099, `(Int64(8) and 15) *
          // 1073741824` compiles).
          if IntAnswerShape(OperatorAnswer(LOp, False, LL, LR, False,
             False), LShR, LUns) and (LShR = 4) then
          begin
            AF := Wide64Facts(LV, LUns);
            Exit(True);
          end;
        end;
      tkShl, tkShr:
        begin
          OpShape(LL, Default(TSemaOpFacts), LRank, LUns);
          if LRank < 3 then
          begin
            LRank := 3;
            LUns := False;
          end;
          if LRank = 3 then
          begin
            LU := UInt64(A) and $FFFFFFFF;
            if LOp = tkShl then
              LU := (LU shl (B and 31)) and $FFFFFFFF
            else
              LU := LU shr (B and 31);
            if LUns then
              LV := Int64(LU)
            else
              LV := Integer(LU);
          end
          else
          begin
            if LUns and (A < 0) then
              Exit;   // past High(Int64)
            LU := UInt64(A);
            if LOp = tkShl then
              LU := LU shl (B and 63)
            else
              LU := LU shr (B and 63);
            if LUns and (LU > UInt64(High(Int64))) then
              Exit;
            AF := Wide64Facts(Int64(LU), LUns);
            Exit(True);
          end;
        end;
    else
      Exit;   // a comparison, `in`, `/`, `as`, `is`: no integer
    end;
    AF := ByValueFacts(LV);
    Result := True;
  end;

  function Call(N: Integer): Boolean;
  var
    LCallee, LArg: Integer;
    LF: TSemaConstFacts;
    LA: TSemaOpFacts;
  begin
    Result := False;
    LCallee := ATree.Nodes[N].FirstChild;
    if LCallee = NIL_NODE then
      Exit;
    LArg := ATree.Nodes[LCallee].NextSibling;
    if (LArg = NIL_NODE) or (ATree.Nodes[LArg].NextSibling <> NIL_NODE) then
      Exit;
    LF := AFacts(LCallee, ADepth + 1);
    if not (LF.Role in [scrType, scrIntrinsic]) then
      Exit;
    // High / Low of an integer type, or of a variable or a typed constant
    // of one (`High(Integer) - 1`, `Low(B)`): a value of that type. Of a
    // true constant it would be the type of its value (3.2.1), not read
    // here; of a subrange (no Rank) neither.
    if (LF.Role = scrIntrinsic) and
       ((LF.Intrinsic = 'high') or (LF.Intrinsic = 'low')) then
    begin
      var LT := AFacts(LArg, ADepth + 1);
      // Of a character type: its ordinal, for Ord and a bound - no integer
      // operand (`Ord(High(Char))` 65535, 4.11.4).
      if (LT.Role in [scrType, scrValue]) and (LT.Cat = tcChar) and
         (LT.Rank in [1, 2]) then
      begin
        if AOperand then
          Exit;
        LV := 0;
        if LF.Intrinsic = 'high' then
          if LT.Rank = 1 then
            LV := 255
          else
            LV := 65535;
        AF := ByValueFacts(LV);
        Exit(True);
      end;
      if not (LT.Role in [scrType, scrValue]) or (LT.Cat <> tcInteger) then
        Exit;
      case LT.Rank of
        1: if LT.Unsigned then LV := 255 else LV := 127;
        2: if LT.Unsigned then LV := 65535 else LV := 32767;
        3: if LT.Unsigned then LV := 4294967295 else LV := 2147483647;
        4: if LT.Unsigned then
           begin
             if LF.Intrinsic = 'high' then
               Exit;   // past High(Int64)
             LV := 0;
           end
           else
             LV := High(Int64);
      else
        Exit;
      end;
      if LF.Intrinsic = 'low' then
      begin
        if LT.Unsigned then
          LV := 0
        else
          LV := -LV - 1;
      end;
      AF := Default(TSemaOpFacts);
      AF.Cat := tcInteger;
      AF.Rank := LT.Rank;
      AF.Unsigned := LT.Unsigned;
      AF.IntValue := LV;
      Exit(True);
    end;
    // SizeOf of an integer type or value: its width - by value, as the
    // anonymous subrange SizeOf is (3.2.1: `C + SizeOf(Integer)` Cardinal).
    // Another type's size is the layout's, not read here.
    if (LF.Role = scrIntrinsic) and (LF.Intrinsic = 'sizeof') then
    begin
      var LT := AFacts(LArg, ADepth + 1);
      if not (LT.Role in [scrType, scrValue]) or (LT.Cat <> tcInteger) or
         not (LT.Rank in [1..4]) then
        Exit;
      AF := ByValueFacts(Int64(1) shl (LT.Rank - 1));
      Exit(True);
    end;
    // Length of a string literal: an Integer value (it does not adapt,
    // `C + Length('abc')` is Int64 - 4.2.1).
    if (LF.Role = scrIntrinsic) and (LF.Intrinsic = 'length') then
    begin
      var LS := PeelParens(ATree, LArg);
      if (LS = NIL_NODE) or
         not (ATree.Nodes[LS].Kind in [nkStrLit, nkCaretChar]) then
        Exit;
      LV := StrLitUnitsUpTo(ATree, LS, 0);
      if LV < 0 then
        Exit;
      AF := Default(TSemaOpFacts);
      AF.Cat := tcInteger;
      AF.Rank := 3;
      AF.IntValue := LV;
      Exit(True);
    end;
    // The argument of a typecast or of Ord may be any ordinal (`Integer('A')`,
    // `Ord(True)`); Succ / Pred of a character or an enumeration is one again,
    // no integer.
    if not FoldIntNode(ATree, LArg, ADepth + 1, ANest + 1,
       AOperand and (LF.Role = scrIntrinsic) and (LF.Intrinsic <> 'ord'),
       AFacts, AName, LA) then
      Exit;
    LV := LA.IntValue;
    if LF.Role = scrType then
    begin
      if LF.Cat <> tcInteger then
        Exit;
      case LF.Rank of
        1: if LF.Unsigned then LV := LV and $FF else LV := ShortInt(LV and $FF);
        2: if LF.Unsigned then LV := LV and $FFFF
           else LV := SmallInt(LV and $FFFF);
        3: if LF.Unsigned then LV := LV and $FFFFFFFF
           else LV := Integer(LV and $FFFFFFFF);
        4: ;
      else
        Exit;
      end;
      // A value of the cast's type: it does not adapt.
      AF := Default(TSemaOpFacts);
      AF.Cat := tcInteger;
      AF.Rank := LF.Rank;
      AF.Unsigned := LF.Unsigned;
      AF.IntValue := LV;
      Exit(True);
    end;
    if LF.Intrinsic = 'hi' then
      LV := (LV shr 8) and $FF
    else if LF.Intrinsic = 'lo' then
      LV := LV and $FF
    else if LF.Intrinsic = 'swap' then
      LV := ((LV and $FF) shl 8) or ((LV shr 8) and $FF)
    else if LF.Intrinsic = 'succ' then
    begin
      if LV = High(Int64) then
        Exit;
      Inc(LV);
    end
    else if LF.Intrinsic = 'pred' then
    begin
      if LV = Low(Int64) then
        Exit;
      Dec(LV);
    end
    else if LF.Intrinsic = 'sqr' then
    begin
      // By value, adapting (`C + Sqr(3)` Cardinal; dcc64 37.0, 2026-11-13).
      if (LV <> 0) and (Abs(LV) > 3037000499) then
        Exit;
      LV := LV * LV;
    end
    else if LF.Intrinsic = 'abs' then
    begin
      // A value of the argument's type, at least Integer - it does not
      // adapt (`C + Abs(-5)` Int64, 4.2.1); one past it is E2099.
      if LV = Low(Int64) then
        Exit;
      LV := Abs(LV);
      AF := Default(TSemaOpFacts);
      AF.Cat := tcInteger;
      AF.Rank := 3;
      if LA.Rank = 4 then
        AF.Rank := 4;
      if not OpFits(LV, AF.Rank, False) then
        Exit;
      AF.IntValue := LV;
      Exit(True);
    end
    // Chr's ordinal, for a bound (`Chr(65)..Chr(90)`); no integer operand.
    else if LF.Intrinsic = 'chr' then
    begin
      if AOperand or (LV < 0) or (LV > $FFFF) then
        Exit;
    end
    else if LF.Intrinsic <> 'ord' then
      Exit;
    AF := ByValueFacts(LV);
    Result := True;
  end;

  // The name N, of value LV, as an operator's operand: an integer constant
  // - one initialized by a typecast a value of its type (`not KC` of `KC =
  // Cardinal(5)` is 4294967290). Out of line: its facts are a managed
  // record, and a literal, an operator or a name read by its value alone
  // asks for none.
  function NameOperand(N: Integer): Boolean;
  var
    LF: TSemaConstFacts;
  begin
    LF := AFacts(N, ADepth);
    Result := (LF.Role = scrConst) and (LF.Cat = tcInteger);
    if not Result then
      Exit;
    AF := ByValueFacts(LV);
    // One of a 64-bit type keeps it too, whatever initialized it (`K64 *
    // 1024 * 1024` of `K64 = Int64(8) * 1024`; 4.2.1).
    if (LF.Typed and (LF.Rank > 0)) or (LF.Rank = 4) then
    begin
      AF.IntConst := False;
      AF.Rank := LF.Rank;
      AF.Unsigned := LF.Unsigned;
    end;
  end;

begin
  Result := False;
  AF := Default(TSemaOpFacts);
  if (ADepth > 8) or (ANest > 64) then
    Exit;
  ANode := PeelParens(ATree, ANode);
  if ANode = NIL_NODE then
    Exit;
  case ATree.Nodes[ANode].Kind of
    nkIntLit:
      if IntLiteralValue(ATree, ANode, LV) then
      begin
        AF := ByValueFacts(LV);
        Result := True;
      end;
    nkUnaryOp:
      if IntLiteralValue(ATree, ANode, LV) then
      begin
        AF := ByValueFacts(LV);
        Result := True;
      end
      else
      begin
        LOp := OpTok(ANode);
        Result := (LOp in [tkMinus, tkPlus, tkNot]) and Unary(ANode);
      end;
    nkBinaryOp:
      begin
        LOp := OpTok(ANode);
        // Binary's operators: a comparison, `in`, `/`, `as`, `is` fold to
        // no integer - known before their operands are folded.
        Result := (LOp in [tkPlus, tkMinus, tkStar, tkDiv, tkMod, tkAnd, tkOr,
          tkXor, tkShl, tkShr]) and Binary(ANode);
      end;
    nkCall:
      Result := Call(ANode);
    nkIdent, nkMember:
      // The value first: a chain of constants past the depth cap then
      // fails without asking each link's facts as well.
      if OrdinalNodeValue(ATree, ANode, ADepth, AName, LV) then
        if AOperand then
          Result := NameOperand(ANode)
        else
        begin
          AF := ByValueFacts(LV);
          Result := True;
        end;
    nkStrLit, nkCaretChar:
      if not AOperand and OrdinalNodeValue(ATree, ANode, ADepth, AName, LV) then
      begin
        AF := ByValueFacts(LV);
        Result := True;
      end;
  end;
end;

function FoldedIntValue(const ATree: TPasTree; ANode, ADepth: Integer;
  const AFacts: TSemaConstFactsFunc; const AName: TSemaOrdNameValue;
  out AValue: Int64): Boolean;
var
  LF: TSemaOpFacts;
begin
  Result := FoldIntNode(ATree, ANode, ADepth, 0, False, AFacts, AName, LF);
  AValue := LF.IntValue;
end;

function BuiltinConstOrdValue(const ANameLower: string;
  out AValue: Int64): Boolean;
begin
  Result := True;
  if (ANameLower = 'maxint') or (ANameLower = 'maxlongint') then
    AValue := High(Integer)
  else if (ANameLower = 'true') or (ANameLower = 'false') then
    AValue := Ord(ANameLower = 'true')
  else
  begin
    AValue := 0;
    Result := False;
  end;
end;

function FoldedIntOverflow(const ATree: TPasTree; ANode: Integer;
  const AFacts: TSemaConstFactsFunc; const AName: TSemaOrdNameValue): Boolean;
var
  LF: TSemaOpFacts;
  LOver: Boolean;
begin
  LOver := False;
  ANode := PeelParens(ATree, ANode);
  Result := (ANode <> NIL_NODE) and
    (ATree.Nodes[ANode].Kind in [nkBinaryOp, nkUnaryOp]) and
    not FoldIntNode(ATree, ANode, 0, 0, False, AFacts, AName, LF, @LOver) and
    LOver;
end;

function FoldedIntValueOver(const ATree: TPasTree; ANode: Integer;
  const AFacts: TSemaConstFactsFunc; const AName: TSemaOrdNameValue;
  out AValue: Int64; out AOverflow: Boolean): Boolean;
var
  LF: TSemaOpFacts;
begin
  AOverflow := False;
  Result := FoldIntNode(ATree, ANode, 0, 0, False, AFacts, AName, LF,
    @AOverflow);
  AValue := LF.IntValue;
end;

function OrdAnswerShape(AAns: TSemaOpAnswer; out ARank: Byte;
  out AUnsigned: Boolean): Boolean;
begin
  Result := True;
  AUnsigned := AAns in [oaByte, oaWord, oaCardinal];
  case AAns of
    oaShortInt, oaByte: ARank := 1;
    oaSmallInt, oaWord: ARank := 2;
    oaInteger, oaCardinal: ARank := 3;
  else
    ARank := 0;
    Result := False;
  end;
end;

procedure FoldedCallOpFacts(const ATree: TPasTree; ANode: Integer;
  const AFacts: TSemaConstFactsFunc; const AName: TSemaOrdNameValue;
  const AArg: TSemaArgFactsProc; var AF: TSemaOpFacts);
var
  LCall, LCallee, LArg: Integer;
  LF: TSemaConstFacts;
  LName: string;
  LOrd: TSemaOrdFacts;
  LArgF, LFold: TSemaOpFacts;
  LAns: TSemaOpAnswer;
  LV: Int64;
  LPeeled: Integer;
  LIsOp: Boolean;
begin
  LCall := PeelParens(ATree, ANode);
  if (LCall = NIL_NODE) or (ATree.Nodes[LCall].Kind <> nkCall) then
    Exit;
  LCallee := ATree.Nodes[LCall].FirstChild;
  if LCallee = NIL_NODE then
    Exit;
  LArg := ATree.Nodes[LCallee].NextSibling;
  if LArg = NIL_NODE then
    Exit;
  LF := AFacts(LCallee, 0);
  if LF.Role <> scrIntrinsic then
    Exit;
  LName := LF.Intrinsic;
  if (LName <> 'hi') and (LName <> 'lo') and (LName <> 'swap') and
     (LName <> 'succ') and (LName <> 'pred') and (LName <> 'ord') and
     (LName <> 'high') and (LName <> 'low') and (LName <> 'sizeof') and
     (LName <> 'sqr') then
    Exit;
  // SizeOf / Sqr: folded first - SizeOf of anything but an integer type
  // fails there at once - and only a value is asked whether it is a
  // constant dcc folds.
  if (LName = 'sizeof') or (LName = 'sqr') then
  begin
    if FoldedIntValue(ATree, LCall, 0, AFacts, AName, LV) and
       (ConstExprKind(ATree, LCall, 0, AFacts) <> sckNone) then
    begin
      AF.IntConst := True;
      AF.IntValue := LV;
    end;
    Exit;
  end;
  if ConstExprKind(ATree, LCall, 0, AFacts) = sckNone then
    Exit;
  if (LName = 'high') or (LName = 'low') or (LName = 'ord') then
  begin
    AArg(LArg, LOrd, LArgF);
    if LName <> 'ord' then
    begin
      if (LArgF.Cat = tcInteger) and (LArgF.Rank > 0) then
      begin
        AF.Rank := LArgF.Rank;
        AF.Unsigned := LArgF.Unsigned;
      end;
      Exit;
    end;
    // An integer read by value is a ShortInt in -128..127 and beyond it
    // adapts as a literal of its value: `C + Ord(5)` Int64, `C + Ord(300)`
    // Cardinal, `B and Ord(300)` as `B and 300`, `C + Ord(KB + 300)`
    // Cardinal; High / Low of an integer type are that type's value
    // (`C + Ord(Low(Byte))` Cardinal), a typecast its type's. An operator
    // folds only over integers, whatever its argument facts say (dcc64 37.0,
    // 2026-11-05).
    LPeeled := PeelParens(ATree, LArg);
    LIsOp := (LPeeled <> NIL_NODE) and
      (ATree.Nodes[LPeeled].Kind in [nkBinaryOp, nkUnaryOp]);
    if ((LArgF.Cat = tcInteger) or LIsOp) and
       (ConstExprKind(ATree, LArg, 0, AFacts) = sckValue) and
       FoldIntNode(ATree, LArg, 0, 0, LIsOp, AFacts, AName, LFold) and
       LFold.IntConst then
    begin
      LV := LFold.IntValue;
      if (LV >= Low(ShortInt)) and (LV <= High(ShortInt)) then
      begin
        AF.Rank := 1;
        AF.Unsigned := False;
      end
      else
      begin
        AF.IntConst := True;
        AF.IntValue := LV;
      end;
      Exit;
    end;
    LAns := OrdAnswer(LOrd);
    if LAns = oaLeft then
    begin
      AF.Rank := LArgF.Rank;
      AF.Unsigned := LArgF.Unsigned;
    end
    else
      OrdAnswerShape(LAns, AF.Rank, AF.Unsigned);
    Exit;
  end;
  AF.IntConst := FoldedIntValue(ATree, LCall, 0, AFacts, AName, AF.IntValue);
  if not AF.IntConst and ((LName = 'hi') or (LName = 'lo')) then
  begin
    AF.Rank := 1;
    AF.Unsigned := True;
  end;
end;

function RealLiteralNode(const ATree: TPasTree; ANode: Integer): Integer;
begin
  Result := PeelParens(ATree, ANode);
  while (Result <> NIL_NODE) and (ATree.Nodes[Result].Kind = nkUnaryOp) and
        (ATree.Nodes[Result].Aux >= 0) and
        (ATree.Nodes[Result].Aux <= High(ATree.Source.Visible)) and
        (ATree.Source.VisibleKind(ATree.Nodes[Result].Aux) in
         [tkMinus, tkPlus]) do
    Result := PeelParens(ATree, ATree.Nodes[Result].FirstChild);
  if (Result <> NIL_NODE) and (ATree.Nodes[Result].Kind <> nkRealLit) then
    Result := NIL_NODE;
end;

function PasLiteralTypeName(const ATree: TPasTree; ANode: Integer;
  ANegated, AIs64: Boolean): string;

  // An integer literal's value by its text: a `$`, `%` or `&` spelling, and
  // whatever DecimalLiteralValue refused. Out of line, as ReadsAsCurrency
  // is: the text is a managed local, and the usual literal makes none.
  function Spelled(out AU: UInt64): Boolean;
  var
    LTxt: string;
    LIdx: Integer;
  begin
    Result := False;
    AU := 0;
    LTxt := PasNumLiteralText(ATree.NodeText(ANode));
    if LTxt = '' then
      Exit;
    if LTxt[1] = '%' then
    begin
      // Binary: TryStrToUInt64 knows `$` but not `%`.
      for LIdx := 2 to Length(LTxt) do
      begin
        if not CharInSet(LTxt[LIdx], ['0', '1']) or (AU > High(UInt64) shr 1) then
          Exit;
        AU := (AU shl 1) or UInt64(Ord(LTxt[LIdx]) - Ord('0'));
      end;
    end
    else if not TryStrToUInt64(LTxt, AU) then
      Exit;
    Result := True;
  end;

  // Is the real literal one a 64-bit target reads as Currency: written
  // without an exponent, with at most four fractional digits, inside
  // Currency's range?
  function ReadsAsCurrency: Boolean;
  var
    LTxt: string;
    LIdx, LFrac: Integer;
    LHasExp, LInFrac: Boolean;
    LVal: Extended;
  begin
    Result := False;
    LTxt := StringReplace(ATree.NodeText(ANode), '_', '',
      [rfReplaceAll]);
    LHasExp := False;
    LInFrac := False;
    LFrac := 0;
    for LIdx := 1 to Length(LTxt) do
      case LTxt[LIdx] of
        'e', 'E':
          LHasExp := True;
        '.':
          LInFrac := True;
      else
        if LInFrac and not LHasExp then
          Inc(LFrac);
      end;
    if LHasExp or (LFrac > 4) then
      Exit;
    // Currency's range: |v| <= 922337203685477.5807. The text is decimal
    // with at most four fractional digits, so an Extended reads it
    // exactly enough for this comparison (the boundary itself has 19
    // significant digits, within Extended's 64-bit mantissa on Win32;
    // on a Double-sized Extended it rounds, and dcc's own comparison is
    // over the same Double - probed at the boundary both ways).
    if not TryStrToFloat(LTxt, LVal, TFormatSettings.Invariant) then
      Exit;
    Result := not (Abs(LVal) > 922337203685477.5807);
  end;

var
  LUnits: Integer;
  LU: UInt64;
begin
  Result := '';
  if ANode = NIL_NODE then
    Exit;
  case ATree.Nodes[ANode].Kind of
    nkIntLit:
      begin
        if not DecimalLiteralValue(ATree, ANode, LU) and not Spelled(LU) then
          Exit;
        if ANegated then
        begin
          if LU <= UInt64(High(Integer)) + 1 then
            Result := 'integer'
          else if LU <= UInt64(High(Int64)) + 1 then
            Result := 'int64';
          // Beyond that dcc rejects the literal; nothing to infer.
        end
        else if LU <= UInt64(High(Integer)) then
          Result := 'integer'
        else if LU <= UInt64(High(Cardinal)) then
          Result := 'cardinal'
        else if LU <= UInt64(High(Int64)) then
          Result := 'int64'
        else
          Result := 'uint64';
      end;

    nkRealLit:
      if AIs64 and ReadsAsCurrency then
        Result := 'currency'
      else
        Result := 'extended';

    nkCaretChar:
      Result := 'char';

    nkStrLit:
      begin
        // UTF-16 units over every visible token of the node (StrLitUnits,
        // the one count the scorers read too - audit A4-07).
        LUnits := StrLitUnits(ATree, ANode);
        if LUnits < 0 then
          Exit;   // a multiline string or anything unexpected: not a Char
        if LUnits = 1 then
          Result := 'char'
        else
          Result := 'string';
      end;
  end;
end;


class procedure TPasSemaTyper.Check(AModel: TPasSemaModel;
  APlatform: TPasPlatform = pfWin32);
var
  LT: TPasSemaTyper;
begin
  LT := TPasSemaTyper.Create;
  try
    LT.M := AModel;
    LT.T := AModel.Tree;
    LT.FPlatform := APlatform;
    LT.Run;
  finally
    LT.Free;
  end;
end;

class function TPasSemaTyper.Over(AModel: TPasSemaModel;
  APlatform: TPasPlatform): TPasSemaTyper;
begin
  Result := TPasSemaTyper.Create;
  try
    Result.M := AModel;
    Result.T := AModel.Tree;
    Result.FPlatform := APlatform;
    Result.Prepare;
  except
    Result.Free;
    raise;
  end;
end;

procedure TPasSemaTyper.ArgNodeConv(ANode: Integer; var AArg: TSemaArgConv);
var
  LLit: Integer;
begin
  if ANode <> NIL_NODE then
  begin
    // OpFacts' node half, the type half being the caller's.
    LLit := PeelParens(T, ANode);
    AArg.Facts.SetCtor := (LLit <> NIL_NODE) and (Kind(LLit) = nkSetCtor);
    if (LLit <> NIL_NODE) and (Kind(LLit) in [nkStrLit, nkCaretChar]) then
    begin
      if (Kind(LLit) = nkCaretChar) or IsOneCharLiteralNode(T, LLit) then
        AArg.Facts.Text := stkCharLit
      else
        AArg.Facts.Text := stkLit;
    end
    else
      case AArg.Facts.Cat of
        tcInteger:
          begin
            AArg.Facts.IntConst := ConstOperandValue(ANode,
              AArg.Facts.IntValue, AArg.Facts.IntFolded);
            if not AArg.Facts.IntConst and (LLit <> NIL_NODE) and
               (Kind(LLit) = nkCall) then
              FoldedCallOpFacts(T, ANode, ConstFacts(), OrdNameValue(),
                ArgFacts(), AArg.Facts);
          end;
        tcFloat:
          begin
            LLit := RealLiteralNode(T, ANode);
            AArg.Facts.RealLit := LLit <> NIL_NODE;
            AArg.Facts.CurrLit := AArg.Facts.RealLit and
              (PasLiteralTypeName(T, LLit, False, FIs64) = 'currency');
            AArg.Facts.Curr := AArg.Facts.Curr and not AArg.Facts.RealLit;
          end;
      end;
  end;
  AArg.Kind := ConvArgKindOf(AArg.Facts);
  AArg.StrConstName := (AArg.Facts.Cat in [tcString, tcChar]) and
    (AArg.Kind <> cnkStrLit) and (AArg.Kind <> cnkCharLit) and
    (ANode <> NIL_NODE) and IsConstName(ANode);
  if (AArg.Kind <> cnkNone) and (AArg.Facts.Cat = tcInteger) and
     not AArg.Facts.IntConst and (ANode <> NIL_NODE) and
     (MayFoldConvConst(T, ANode) or IsConstName(ANode)) then
    FoldConvConst(T, ANode, ConstFacts(), OrdNameValue(), AArg);
  OpRangeArg(ANode, AArg);
end;

procedure TPasSemaTyper.OpRangeArg(ANode: Integer; var AArg: TSemaArgConv);
var
  LLeaves: TSemaOpRangeLeaves;
begin
  if OpRangeLeaves(T, ANode, AArg, LLeaves) then
  begin
    FillOpRange(LLeaves);
    OpRangeConv(T, ANode, LLeaves, AArg);
  end;
end;

procedure TPasSemaTyper.OpNonNeg(ANode: Integer; AOp: TPasTokenKind;
  var AF: TSemaOpFacts);
var
  LLeaves: TSemaOpRangeLeaves;
  LArg: TSemaArgConv;
begin
  LArg := Default(TSemaArgConv);
  LArg.Facts := AF;
  LArg.Kind := cnkInteger;
  if OpRangeLeaves(T, ANode, LArg, LLeaves) then
  begin
    FillOpRange(LLeaves);
    MarkOpNonNeg(T, ANode, AOp, LLeaves, AF);
  end;
end;

procedure TPasSemaTyper.FillOpRange(var ALeaves: TSemaOpRangeLeaves);
var
  LLeaf: TSemaArgConv;
  LAt, LN, I: Integer;
begin
  var LFacts: TSemaConstFactsFunc := nil;
  for I := 0 to ALeaves.Count - 1 do
  begin
    LN := ALeaves.Nodes[I];
    LAt := M.IntraType(LN);
    if LAt = NIL_SYM then
      Continue;
    // ScoreArgRanked's reading of an argument, for the operand.
    LLeaf := Default(TSemaArgConv);
    LLeaf.Kind := ConvKindSym(LAt, LN, True, LLeaf.Facts);
    if (LLeaf.Kind <> cnkNone) and (LLeaf.Facts.Cat = tcInteger) and
       not LLeaf.Facts.IntConst and
       (MayFoldConvConst(T, LN) or IsConstName(LN)) then
      FoldConvConst(T, LN, ConstFacts(), OrdNameValue(), LLeaf);
    FConv.SubrangeConv(UX(LAt), LLeaf);
    if not Assigned(LFacts) and OpRangeLeafAsksFacts(T, ALeaves, I, LLeaf) then
      LFacts := ConstFacts();
    SetOpRangeLeaf(ALeaves, I, LLeaf, T, LFacts);
  end;
end;

function TPasSemaTyper.Kind(N: Integer): TPasNodeKind;
begin
  Result := T.Nodes[N].Kind;
end;

function TPasSemaTyper.Child(N: Integer): Integer;
begin
  Result := T.Nodes[N].FirstChild;
end;

function TPasSemaTyper.Sib(N: Integer): Integer;
begin
  Result := T.Nodes[N].NextSibling;
end;

function TPasSemaTyper.Txt(N: Integer): string;
begin
  Result := T.NodeText(N);
end;

// The operator's token KIND (Aux points at the operator token). Every
// operator this typer dispatches on has a dedicated kind, so no text is
// materialized - the old string version paid a LowerCase(VisibleText(...))
// copy per binary/unary node in the corpus. tkUnknown when Aux is unset, or
// when the tree has no text (a demoted model - this typer runs in Phase 1 on
// full text, so that is a caller outside the pipeline; answering "unknown"
// beats reading a nil token array, see TPasSemaProject.BinaryOpIsAs).
function TPasSemaTyper.OpKind(N: Integer): TPasTokenKind;
var
  LOpTok: Integer;
begin
  LOpTok := T.Nodes[N].Aux;
  if (LOpTok >= 0) and (LOpTok <= High(T.Source.Visible)) then
    Result := T.Source.VisibleKind(LOpTok)
  else
    Result := tkUnknown;
end;

function TPasSemaTyper.CatOf(ASym: Integer): TSemaTypeCat;
begin
  if ASym = NIL_SYM then
    Result := tcUnknown
  else
    Result := M.Symbols[ASym].TypeCat;
end;

function TPasSemaTyper.RankOf(ASym: Integer): Byte;
begin
  if ASym = NIL_SYM then
    Result := 0
  else
    Result := M.Symbols[ASym].NumRank;
end;

// Symbol a type designator resolved to (reads RefMap).
function TPasSemaTyper.Head(N: Integer): Integer;
var
  LLast: Integer;
begin
  case Kind(N) of
    nkIdent:
      Result := M.RefMap[N];
    nkMember:
      begin
        LLast := Child(N);
        while (LLast <> NIL_NODE) and (Sib(LLast) <> NIL_NODE) do
          LLast := Sib(LLast);
        if LLast <> NIL_NODE then
          Result := M.RefMap[LLast]
        else
          Result := NIL_SYM;
      end;
    nkTypeArgs:
      Result := Head(Child(N));
  else
    Result := NIL_SYM;
  end;
end;

// The type-expression node defining a user type symbol.
function TPasSemaTyper.TypeDefNode(ASym: Integer): Integer;
var
  LName, LParent: Integer;
begin
  Result := NIL_NODE;
  LName := M.Symbols[ASym].DeclNode;
  if LName = NIL_NODE then
    Exit;
  // A subrange written in place in a variable's slot: its unnamed symbol's
  // declaration is the subrange itself (TPasSemaResolver.DeclareAnonOrdinal).
  if (Kind(LName) = nkSubrange) and (M.Symbols[ASym].Name = '') then
    Exit(LName);
  LParent := T.Nodes[LName].Parent;
  if (LParent = NIL_NODE) or (Kind(LParent) <> nkTypeDecl) then
    Exit;
  Result := Sib(LName);
  while (Result <> NIL_NODE) and (Kind(Result) = nkGenericParams) do
    Result := Sib(Result);
end;

{ The category a subrange's LOW BOUND establishes - see CatFromNode: a
  literal, signed or not; True / False; an enumeration value bound here (its
  enumeration); a same-unit constant, by its declared type or else by its own
  value, followed the same way (`const N = 5; TNeg = -N..N` is an integer
  subrange, `TWork = dMon..dTue` an enumeration one - dcc picks P(TDay) for a
  TWork argument, audit E3-18, local/probe-b35 P1). A bound this cannot read
  is answered tcUnknown, which every check below treats as "say nothing";
  the project categorizes a bound bound in another unit (CrossResolve). }
function TPasSemaTyper.CatOfSubrangeBound(ALo: Integer): TSemaTypeCat;
var
  LDepth, LSym, LVal: Integer;
  LName: string;
begin
  Result := tcUnknown;
  for LDepth := 1 to 8 do
  begin
    // A signed bound (`-5..5`, `-N..N`) is an nkUnaryOp over it.
    while (ALo <> NIL_NODE) and (Kind(ALo) = nkUnaryOp) and
          (OpKind(ALo) in [tkMinus, tkPlus]) do
      ALo := Child(ALo);
    if ALo = NIL_NODE then
      Exit;
    case Kind(ALo) of
      nkIntLit:
        Exit(tcInteger);
      nkStrLit:
        if IsOneCharLiteralNode(T, ALo) then
          Exit(tcChar)
        else
          Exit;
      nkCaretChar:
        Exit(tcChar);
      nkIdent:
        begin
          if T.NodeTextEquals(ALo, 'True') or
             T.NodeTextEquals(ALo, 'False') then
            Exit(tcBoolean);
          LSym := M.RefMap[ALo];
          if LSym = NIL_SYM then
            Exit;
          case M.Symbols[LSym].Kind of
            skEnumValue:
              Exit(CatOf(M.Symbols[LSym].TypeSym));
            skConst:
              begin
                if M.Symbols[LSym].TypeSym <> NIL_SYM then
                  Exit(CatOf(M.Symbols[LSym].TypeSym));
                // A true constant: its value, the name's next sibling.
                LVal := M.Symbols[LSym].DeclNode;
                if (LVal = NIL_NODE) or (T.Nodes[LVal].Parent = NIL_NODE) or
                   (Kind(T.Nodes[LVal].Parent) <> nkConstDecl) then
                  Exit;
                ALo := Sib(LVal);
              end;
          else
            Exit;
          end;
        end;
    else
      begin
        // An expression (`N + 1..`, `Ord('a')..`, `Chr(65)..`, `Succ(N)..`;
        // 2.2.5): the category of its type when typed, else read off its
        // shape - an operator its left operand's, a typecast its type's, an
        // intrinsic its result's - as the unit categorizes its types before
        // it types expressions.
        if M.ExprType[ALo] <> NIL_SYM then
        begin
          Result := CatOf(M.ExprType[ALo]);
          if not (Result in [tcInteger, tcChar, tcEnum, tcBoolean]) then
            Result := tcUnknown;
          Exit;
        end;
        case Kind(ALo) of
          nkParen, nkBinaryOp:
            begin
              ALo := Child(ALo);
              Continue;
            end;
          nkCall:
            begin
              LSym := Head(Child(ALo));
              if LSym = NIL_SYM then
                Exit;
              case M.Symbols[LSym].Kind of
                skType, skBuiltinType:
                  begin
                    Result := CatOf(LSym);
                    if not (Result in [tcInteger, tcChar, tcEnum,
                       tcBoolean]) then
                      Result := tcUnknown;
                    Exit;
                  end;
                skRoutine:
                  if sfBuiltin in M.Symbols[LSym].Flags then
                  begin
                    LName := M.Symbols[LSym].NameLower;
                    if (LName = 'ord') or (LName = 'sizeof') or
                       (LName = 'length') or (LName = 'abs') or
                       (LName = 'sqr') or (LName = 'round') or
                       (LName = 'trunc') or (LName = 'hi') or
                       (LName = 'lo') or (LName = 'swap') then
                      Exit(tcInteger);
                    if LName = 'chr' then
                      Exit(tcChar);
                    // Succ / Pred of a value, Low / High of a type or value:
                    // the argument's category.
                    if (LName = 'succ') or (LName = 'pred') or
                       (LName = 'low') or (LName = 'high') then
                    begin
                      ALo := Sib(Child(ALo));
                      if (ALo <> NIL_NODE) and (Kind(ALo) in [nkIdent,
                         nkMember]) and (Head(ALo) <> NIL_SYM) and
                         (M.Symbols[Head(ALo)].Kind in [skType,
                          skBuiltinType]) then
                      begin
                        Result := CatOf(Head(ALo));
                        if not (Result in [tcInteger, tcChar, tcEnum,
                           tcBoolean]) then
                          Result := tcUnknown;
                        Exit;
                      end;
                      Continue;
                    end;
                  end;
              end;
            end;
        end;
        Exit;
      end;
    end;
  end;
end;

function TPasSemaTyper.CatFromNode(ADef: Integer): TSemaTypeCat;
begin
  case Kind(ADef) of
    nkRecordType, nkObjectType: Result := tcRecord;
    nkClassType: Result := tcClass;
    nkInterfaceType: Result := tcInterface;
    nkEnumType: Result := tcEnum;
    nkSetType: Result := tcSet;
    nkArrayType: Result := tcArray;
    nkPointerType: Result := tcPointer;
    nkClassOf: Result := tcClassOf;
    nkProcType: Result := tcProc;
    nkStringType: Result := tcString;
    nkFileType: Result := tcFile;
    // A subrange is the category of its BOUNDS, not always an integer one:
    // `'a'..'z'` is a Char subrange and `False..True` a Boolean one, and
    // calling both tcInteger made `C := R` a false E2010 and a Boolean
    // subrange in an `if` a false E2012 - against this typer's
    // zero-false-positive rule. Anything the literal test cannot settle
    // (a named constant, an Ord() expression) stays UNKNOWN, which reports
    // nothing.
    nkSubrange: Result := CatOfSubrangeBound(Child(ADef));
    nkIdent, nkMember, nkTypeArgs:   // alias to another named type
      Result := CatOf(Head(ADef));   // may be tcUnknown until target computed
    // `UTF8String = type AnsiString(65001)`: a code-page string reads as a
    // call of the string type (audit A3-34 - it had no category, so no
    // string rule ever saw a UTF8String or RawByteString operand).
    nkCall:
      if CatOf(Head(Child(ADef))) = tcString then
        Result := tcString
      else
        Result := tcUnknown;
  else
    Result := tcUnknown;
  end;
end;

procedure TPasSemaTyper.CategorizeTypes;
var
  LPass, LIdx, LDef: Integer;
  LChanged: Boolean;
  LCat: TSemaTypeCat;
begin
  for LPass := 1 to 8 do   // fixpoint for alias chains
  begin
    LChanged := False;
    for LIdx := 0 to M.SymCount - 1 do
      if (M.Symbols[LIdx].Kind = skType) and
         (M.Symbols[LIdx].TypeCat = tcUnknown) then
      begin
        LDef := TypeDefNode(LIdx);
        if LDef = NIL_NODE then
          Continue;
        LCat := CatFromNode(LDef);
        if LCat <> tcUnknown then
        begin
          M.Symbols[LIdx].TypeCat := LCat;
          LChanged := True;
        end;
      end;
    if not LChanged then
      Break;
  end;
end;

{ The category a type EXPRESSION node denotes - CatFromNode plus the named-type
  case, which CatFromNode delegates through Head. Separate because the ordinal
  checks below ask about type nodes written in a position (an array's index, a
  set's base), not about type symbols. }
function TPasSemaTyper.CatOfTypeNode(ANode: Integer): TSemaTypeCat;
begin
  if ANode = NIL_NODE then
    Result := tcUnknown
  else
    Result := CatFromNode(ANode);
end;

{ 2 sec. 2.1.1 / sec. 2.4.1: only an ORDINAL type may be an array's index type or a
  set's base type - dcc reports `E2001 Ordinal type required`. Same rule, same
  code, for the `for` counter's declared type, except that dcc has a dedicated
  message there: `E2032 For loop control variable must have ordinal type`.

  Verified against dcc32 37.0, and two of the answers are not guessable:

  - `Variant` is NOT ordinal in these positions (`array[Variant]`, `set of
    Variant`, `for V := 1 to 3` are all errors) even though it IS accepted as a
    `case` selector and as an `if` condition. Per-position, not per-type.
  - a SPARSE (explicitly-valued) enum is fine everywhere - as an index, a set
    base, a `case` selector and a `for` counter. sec. 2.1.1/sec. 2.2.4 claimed the
    opposite; the spec was corrected rather than the code, since dcc accepts
    `array[(spA = 0, spB = 10, spC = 99)]` and `set of` it without a murmur.

  Reports only a category that is DEFINITELY not ordinal. `tcUnknown` covers
  every cross-unit type (an imported enum's category is not computed intra-unit)
  and every generic parameter, so those stay silent - a missed report, never a
  false one. Records are included deliberately: an `Implicit` operator to an
  ordinal does NOT rescue any of these positions (dcc-verified for `case`, which
  is the one place a conversion could plausibly have applied). }
procedure TPasSemaTyper.CheckOrdinalTypePositions;
const
  // Everything that is not ordinal AND not "we do not know" - tcNil cannot
  // appear in a type position at all.
  CNotOrdinal = [tcFloat, tcString, tcPointer, tcSet, tcArray, tcRecord,
    tcClass, tcInterface, tcProc, tcClassOf, tcVariant, tcFile];
var
  LIdx, LChild, LLast, LSym, LType: Integer;
begin
  for LIdx := 0 to High(T.Nodes) do
    case SweepKind(LIdx) of
      nkArrayType:
        begin
          // Children are the index types followed by the element type - except
          // for `array of const`, which has no element child (Aux = 1). A
          // dynamic array's single child is the element type, so it has none of
          // its own to check.
          LLast := NIL_NODE;
          if T.Nodes[LIdx].Aux <> 1 then
          begin
            LLast := Child(LIdx);
            while (LLast <> NIL_NODE) and (Sib(LLast) <> NIL_NODE) do
              LLast := Sib(LLast);
          end;
          LChild := Child(LIdx);
          while (LChild <> NIL_NODE) and (LChild <> LLast) do
          begin
            if CatOfTypeNode(LChild) in CNotOrdinal then
              Diag('E2001', SE2001_OrdinalTypeRequired, LChild);
            LChild := Sib(LChild);
          end;
        end;
      nkSetType:
        if CatOfTypeNode(Child(LIdx)) in CNotOrdinal then
          Diag('E2001', SE2001_OrdinalTypeRequired, Child(LIdx));
      nkForStmt:
        begin
          // The counter: an inline `for var K` declaration's name, or an
          // ordinary reference. Its declared TYPE is what must be ordinal, so
          // an inline counter with no type annotation (inferred from the bound)
          // has nothing to check here.
          LChild := Child(LIdx);
          if LChild = NIL_NODE then
            Continue;
          if Kind(LChild) = nkInlineVar then
            LChild := Child(LChild);
          if (LChild = NIL_NODE) or (Kind(LChild) <> nkIdent) then
            Continue;
          LSym := M.RefMap[LChild];
          if LSym = NIL_SYM then
            Continue;
          LType := M.Symbols[LSym].TypeSym;
          if (LType <> NIL_SYM) and (CatOf(LType) in CNotOrdinal) then
            Diag('E2032', SE2032_ForCounterNotOrdinal, LChild);
        end;
    end;
end;

{ The two EXPRESSION positions of the same family (2 sec. 2.2.2, sec. 2.1.1), so this one
  runs after TypeNode has filled ExprType rather than beside CategorizeTypes:

  - an `if`/`while`/`until` condition must be Boolean - `E2012 Type of expression
    must be BOOLEAN`;
  - a `case` selector must be ordinal - `E2001`, the same code as the type
    positions above.

  The two exempt sets differ, and dcc32 37.0 is the only reason to know how:

  - `Variant` is accepted in BOTH a condition and a `case` selector, though it is
    an error as an array index, a set base or a `for` counter.
  - a RECORD is accepted as a condition when it has an `Implicit` operator to
    Boolean, and rejected when it has one to Integer - so whether a record
    condition is legal depends on its operators, which is not a question asked
    here. Records are therefore exempt in conditions and NOT exempt as `case`
    selectors, where dcc rejects one even with `Implicit` to an ordinal.
  - a PROCEDURAL type is exempt in both, because a parameterless function
    reference in a value position is CALLED: `if AShouldStop then` where the
    parameter is `reference to function: Boolean` is ordinary, correct code, and
    the type of the condition is the function's RESULT. Found the honest way -
    six such conditions in one component suite lit up on a real
    corpus the first time this check ran. In a TYPE position (an array index, a
    set base) a procedural type stays an error, since nothing is called there.

  Everything else is reported only when the category is definite; an unknown
  expression type (a cross-unit member, an untyped intrinsic result, a deref)
  says nothing. `Diag` additionally withholds anything inside an unresolved
  `with` body, where a binding - and so a type - is only a guess. }
procedure TPasSemaTyper.CheckConditionTypes;
const
  // The statements CheckCondition judges - it ignores every other kind, so
  // the sweep does not call it per node. Keep in step with its case.
  CCondStmts = [nkIfStmt, nkWhileStmt, nkRepeatStmt, nkCaseStmt, nkInlineIf];
var
  LIdx: Integer;
begin
  for LIdx := 0 to High(T.Nodes) do
    if SweepKind(LIdx) in CCondStmts then
      CheckCondition(LIdx);
end;

// One statement's part of CheckConditionTypes - a recheck re-runs it for the
// condition it re-typed (see RecheckWithBodies).
procedure TPasSemaTyper.CheckCondition(AStmt: Integer);
const
  // Not Boolean and not "we do not know". tcRecord, tcVariant and tcProc are
  // absent deliberately - see CheckConditionTypes' header.
  CNotBoolean = [tcInteger, tcFloat, tcChar, tcString, tcEnum, tcSet, tcArray,
    tcClass, tcInterface, tcClassOf, tcPointer, tcFile];
  // Not ordinal and not "we do not know". Variant is legal HERE; a record is
  // not, whatever operators it has.
  CNotSelector = [tcFloat, tcString, tcPointer, tcSet, tcArray, tcRecord,
    tcClass, tcInterface, tcClassOf, tcFile];
var
  LCond: Integer;

  // The characters of a constant string written as a literal, a `+` of
  // such, or a true constant of this unit naming one: 0 for '', 255 for
  // more than that; -1 when it is none of these. A sum that is not two
  // characters or more is left unknown ('a' + '' is not probed).
  function ConstStrUnits(ANode, ADepth: Integer): Integer;
  var
    LN, LSym, LDecl, LL, LR: Integer;
  begin
    Result := -1;
    LN := PeelParens(T, ANode);
    if (LN = NIL_NODE) or (ADepth > 6) then
      Exit;
    case Kind(LN) of
      nkStrLit:
        Result := StrLitUnits(T, LN);
      nkCaretChar:
        Result := 1;
      nkBinaryOp:
        if T.Source.VisibleTextEquals(T.Nodes[LN].Aux, '+') and
           (Child(LN) <> NIL_NODE) then
        begin
          LL := ConstStrUnits(Child(LN), ADepth + 1);
          LR := ConstStrUnits(Sib(Child(LN)), ADepth + 1);
          if (LL >= 0) and (LR >= 0) and (LL + LR >= 2) then
            Result := LL + LR;
        end;
      nkIdent:
        begin
          if (LN > High(M.RefMap)) or (M.RefMap[LN] = NIL_SYM) then
            Exit;
          LSym := M.RefMap[LN];
          if (M.Symbols[LSym].Kind <> skConst) or
             (M.Symbols[LSym].TypeNode <> NIL_NODE) then
            Exit;
          LDecl := M.Symbols[LSym].DeclNode;
          if (LDecl = NIL_NODE) or (T.Nodes[LDecl].Parent = NIL_NODE) or
             not (Kind(T.Nodes[LDecl].Parent) in [nkConstDecl,
               nkInlineConst]) or (Sib(LDecl) = NIL_NODE) or
             (Sib(Sib(LDecl)) <> NIL_NODE) then
            Exit;
          Result := ConstStrUnits(Sib(LDecl), ADepth + 1);
        end;
    end;
    if Result > 255 then
      Result := 255;
  end;

  // A variable, field or parameter of this unit named bare whose type is
  // written in place as a set, an array, a file, a record, a pointer or a
  // short string: none is ordinal.
  function InPlaceNotOrdinal(ANode: Integer): Boolean;
  var
    LN, LSym, LType: Integer;
  begin
    Result := False;
    LN := PeelParens(T, ANode);
    if (LN = NIL_NODE) or (Kind(LN) <> nkIdent) or (LN > High(M.RefMap)) or
       (M.RefMap[LN] = NIL_SYM) then
      Exit;
    LSym := M.RefMap[LN];
    if not (M.Symbols[LSym].Kind in [skVar, skField, skParam]) then
      Exit;
    LType := M.Symbols[LSym].TypeNode;
    Result := (LType <> NIL_NODE) and (LType <= High(T.Nodes)) and
      (Kind(LType) in [nkSetType, nkArrayType, nkFileType, nkRecordType,
        nkPointerType, nkStringType]);
  end;

begin
  LCond := NIL_NODE;
  case Kind(AStmt) of
    // An inline if's condition is a statement's (spec 5.2.1, 5.4.1).
    nkIfStmt, nkWhileStmt, nkInlineIf:
      LCond := Child(AStmt);
    nkRepeatStmt:
      // body block, then the `until` expression.
      if Child(AStmt) <> NIL_NODE then
        LCond := Sib(Child(AStmt));
    nkCaseStmt:
      begin
        LCond := Child(AStmt);
        // A one-character literal is a Char here whatever its literal's
        // type (`case 'a' of`, 5.3.1).
        if (LCond <> NIL_NODE) and not IsTypeNameOperand(LCond) and
           (CatOf(M.ExprType[LCond]) in CNotSelector) and
           not IsCharLiteralExpr(T, LCond) then
          Diag('E2001', SE2001_OrdinalTypeRequired, LCond)
        else if (LCond <> NIL_NODE) and
                not (CatOf(M.ExprType[LCond]) in CNotSelector) and
                (Kind(PeelParens(T, LCond)) = nkIdent) and
                (ConstStrUnits(LCond, 0) in [0, 2 .. 255]) then
          // A true constant of this unit that is a string of no or several
          // characters, whatever the name is typed here (`const KS = 'ab';
          // case KS of`, 5.3.2).
          Diag('E2001', SE2001_OrdinalTypeRequired, LCond)
        else if (LCond <> NIL_NODE) and
                (CatOf(M.ExprType[LCond]) = tcUnknown) and
                InPlaceNotOrdinal(LCond) then
          // A variable whose type is written in place has no category here
          // (`var S: set of Byte; case S of`, 5.3.2; dcc64 37.0, 2026-12-18).
          Diag('E2001', SE2001_OrdinalTypeRequired, LCond);
        Exit;
      end;
  end;
  // A condition bound to a TYPE name is the mis-binding CheckAssign
  // withholds judgement on - an inherited cross-unit member named `Byte`
  // (`if Byte then`) - not a non-Boolean value (audit A4-13).
  if (LCond <> NIL_NODE) and not IsTypeNameOperand(LCond) and
     (CatOf(M.ExprType[LCond]) in CNotBoolean) then
    Diag('E2012', SE2012_MustBeBoolean, LCond);
end;

{ The ordinal value of a LITERAL bound, and only of a literal: a decimal or `$`
  hex integer, either of those negated, or a one-character string literal. Named
  constants and `Ord(...)` expressions deliberately answer False - the set check
  below reports nothing it cannot compute exactly, and constant folding is not
  this pass's job. }
function TPasSemaTyper.OrdLiteral(ANode: Integer; out AValue: Int64): Boolean;
var
  LTxt: string;
  LNeg: Int64;
begin
  Result := False;
  AValue := 0;
  if ANode = NIL_NODE then
    Exit;
  if (Kind(ANode) = nkUnaryOp) and (OpKind(ANode) = tkMinus) then
  begin
    // A hex literal above High(Int64) reads as its Int64 bits (B.5.1), so a
    // negative literal here is one: `-$8000000000000000` is Low(Int64) itself
    // and anything larger is dcc's E2099, not a value.
    if OrdLiteral(Child(ANode), LNeg) then
      if LNeg = Low(Int64) then
      begin
        AValue := Low(Int64);
        Result := True;
      end
      else if (LNeg >= 0) or (Kind(Child(ANode)) <> nkIntLit) then
      begin
        AValue := -LNeg;
        Result := True;
      end;
    Exit;
  end;
  LTxt := Txt(ANode);
  case Kind(ANode) of
    nkIntLit:
      begin
        // Digit separators are legal in a literal (B.5.1) and carry no value,
        // and neither does a leading `&` (B.3).
        LTxt := PasNumLiteralText(LTxt);
        if LTxt.StartsWith('%') then
        begin
          // Binary (B.5.1): `set of 0..%111111111` is E2028 like 0..511.
          Result := (Length(LTxt) > 1) and (Length(LTxt) <= 64);
          for var LCh in LTxt.Substring(1) do
            if CharInSet(LCh, ['0', '1']) then
              AValue := (AValue shl 1) or (Ord(LCh) - Ord('0'))
            else
              Exit(False);
        end
        else
          Result := TryStrToInt64(LTxt, AValue);
      end;
    nkStrLit:
      // A single-character literal is a Char constant (B.6.1). Three characters
      // because the quotes are part of the text; '''' (an escaped quote) is
      // four and so is skipped, which costs nothing.
      if (Length(LTxt) = 3) and (LTxt[1] = '''') and (LTxt[3] = '''') then
      begin
        AValue := Ord(LTxt[2]);
        Result := True;
      end;
  end;
end;

{ 2 sec. 2.4.1: a set's base type may have at most 256 values and those values must
  lie in `0..255` - one code for both, `E2028 Sets may have at most 256
  elements`, which dcc32 37.0 also uses for a NEGATIVE lower bound (`set of
  -5..5`) rather than a separate message.

  A 64-BIT ordinal base is the exception, and not a small one: dcc answers
  `E2001 Ordinal type required` there rather than E2028, even though `Int64` is
  perfectly ordinal. `NativeInt`/`NativeUInt` follow the TARGET - dcc32 says
  E2028 for `set of NativeInt` and dcc64 says E2001 for the same line - which is
  the one thing in this typer that needs to know the platform.

  `set of Char` (and `WideChar`) is only a WARNING, `W1050 WideChar reduced to
  byte char`, so it is passed over. The `*Bool` interop types are NOT: dcc
  reports E2028 for `set of ByteBool` although it is a single byte, while
  `set of Boolean` is fine.

  Reports only a cardinality it can compute exactly:

  - a named builtin, each answer probed against dcc (both compilers for the two
    platform-sized ones).
  - a subrange with two LITERAL bounds (`OrdLiteral`, so no folded constants);
    bounds that fit neither Integer nor Cardinal make it 64-bit, so E2001.
  - an enum whose element values are literals or implicit, tracked in order so
    that `(a = 250, b, c, d, e, f, g)` is caught as well as an explicit 256. One
    non-literal explicit value abandons the whole enum.

  A named base type is followed one definition at a time (`TNeg = -5..5;
  set of TNeg`), which is also how an alias chain is handled. }
procedure TPasSemaTyper.CheckSetCardinality;
const
  // 0..255 exactly, so a set over the whole type is legal.
  CFits: array[0..2] of string = ('byte', 'boolean', 'ansichar');
  // More than 256 values but not 64-bit. `ShortInt` is here for its NEGATIVE
  // half, and the three `*Bool`s because dcc says so - `ByteBool` is one byte
  // and still E2028, while `Boolean` above is fine.
  CTooMany: array[0..11] of string = ('shortint', 'word', 'smallint', 'integer',
    'cardinal', 'longint', 'longword', 'fixedint', 'fixeduint',
    'bytebool', 'wordbool', 'longbool');
  // 64-bit ordinals, which dcc rejects with the OTHER code.
  CSixtyFour: array[0..1] of string = ('int64', 'uint64');

  // '' when the base is fine or not decidable here, else the code dcc reports.
  function BaseVerdict(ANode: Integer): string;
  var
    LDepth, LSym, LElem, LValue, LIdx: Integer;
    LLo, LHi, LCur: Int64;
    LName: string;
  begin
    Result := '';
    LDepth := 0;
    while (ANode <> NIL_NODE) and (LDepth < 8) do
    begin
      Inc(LDepth);
      case Kind(ANode) of
        nkIdent, nkMember, nkTypeArgs:
          begin
            LSym := Head(ANode);
            if LSym = NIL_SYM then
              Exit;
            LName := M.Symbols[LSym].NameLower;
            if M.Symbols[LSym].Kind = skBuiltinType then
            begin
              for LIdx := Low(CFits) to High(CFits) do
                if LName = CFits[LIdx] then
                  Exit;
              // A 64-bit ordinal is E2001 by its width: Int64 / UInt64, a
              // 64-bit NativeInt, and LongInt / LongWord on the LP64 targets
              // (ranked 4 there - audit A1-10).
              if (M.Symbols[LSym].TypeCat = tcInteger) and
                 (M.Symbols[LSym].NumRank = 4) then
                Exit('E2001');
              for LIdx := Low(CTooMany) to High(CTooMany) do
                if LName = CTooMany[LIdx] then
                  Exit('E2028');
              for LIdx := Low(CSixtyFour) to High(CSixtyFour) do
                if LName = CSixtyFour[LIdx] then
                  Exit('E2001');
              // The two platform-sized names are 64-bit only where the target
              // is, and dcc's code follows the width, not the spelling.
              if (LName = 'nativeint') or (LName = 'nativeuint') then
                if FIs64 then
                  Exit('E2001')
                else
                  Exit('E2028');
              Exit;   // Char and WideChar are W1050, a warning: not ours
            end;
            if M.Symbols[LSym].Kind <> skType then
              Exit;
            ANode := TypeDefNode(LSym);   // follow the alias / named subrange
          end;
        nkSubrange:
          begin
            // A Char subrange base is reduced to a byte char - W1050 past
            // 256 values, silence otherwise, never E2028: `set of
            // 'a'..#$100`, `set of #$410..#$42F` (2.4.1, local/probe-b35
            // S1; audit A4-12). Only integer bounds are E2028 material.
            if CatOfSubrangeBound(Child(ANode)) = tcChar then
              Exit;
            if not OrdLiteral(Child(ANode), LLo) then
              Exit;
            if not OrdLiteral(Sib(Child(ANode)), LHi) then
              Exit;
            if LLo > LHi then
              Exit;   // E2011, not a set's business
            // Bounds that fit neither Integer nor Cardinal together make a
            // 64-bit host type, and that is E2001 like `set of Int64`.
            if not (((LLo >= Low(Integer)) and (LHi <= High(Integer))) or
              ((LLo >= 0) and (LHi <= High(Cardinal)))) then
              Exit('E2001');
            if (LLo < 0) or (LHi > 255) then
              Exit('E2028')
            else
              Exit;
          end;
        nkEnumType:
          begin
            LCur := -1;
            LElem := Child(ANode);
            while LElem <> NIL_NODE do
            begin
              if Kind(LElem) = nkEnumValue then
              begin
                // nkEnumValue children: attribute groups, the name, then an
                // optional value.
                LValue := PasSkipAttrGroups(T, Child(LElem));
                if LValue <> NIL_NODE then
                  LValue := Sib(LValue);
                if LValue = NIL_NODE then
                  Inc(LCur)
                else if not OrdLiteral(LValue, LCur) then
                  Exit   // a named constant or an expression: give up
                else
                begin
                  // dcc keeps an explicit value's low 32 bits, signed, and
                  // says nothing (2 sec. 2.2.4): `(a = $100000005)` IS 5.
                  LCur := LCur and $FFFFFFFF;
                  if LCur > High(Integer) then
                    LCur := LCur - $100000000;
                end;
                if (LCur < 0) or (LCur > 255) then
                  Exit('E2028');
              end;
              LElem := Sib(LElem);
            end;
            Exit;
          end;
      else
        Exit;   // a non-ordinal base is E2001's business, not this one
      end;
    end;
  end;

var
  LIdx: Integer;
  LCode: string;
begin
  for LIdx := 0 to High(T.Nodes) do
    if SweepKind(LIdx) = nkSetType then
    begin
      LCode := BaseVerdict(Child(LIdx));
      if LCode = 'E2028' then
        Diag(LCode, SE2028_SetTooLarge, Child(LIdx))
      else if LCode = 'E2001' then
        Diag(LCode, SE2001_OrdinalTypeRequired, Child(LIdx));
    end;
end;

{ The builtin a NUMBER type ASym is stored as: weak aliases and distinct
  `type X` links followed (`TMyI64 = type Int64` computes as an Int64 -
  audit A3-32, B4-08); ASym itself when it ends at no builtin. }
function TPasSemaTyper.StorageBase(ASym: Integer): Integer;
var
  LDepth, LDef, LNext: Integer;
begin
  Result := ASym;
  for LDepth := 1 to 8 do
  begin
    if (Result = NIL_SYM) or (M.Symbols[Result].Kind <> skType) then
      Exit;
    LDef := TypeDefNode(Result);
    if (LDef = NIL_NODE) or not (Kind(LDef) in [nkIdent, nkMember]) then
      Exit;
    LNext := Head(LDef);
    if (LNext = NIL_SYM) or (LNext = Result) then
      Exit;
    Result := LNext;
  end;
end;

// The operator facts of operand node ANode of type ASym: its category, the
// rank and identity of the builtin it is stored as (`TBig = Int64` ranks as
// Int64 - audit A4-14), and whether it is a literal.
function TPasSemaTyper.OpFacts(ASym, ANode: Integer): TSemaOpFacts;
var
  LB, LLit: Integer;
begin
  Result := Default(TSemaOpFacts);
  Result.Cat := CatOf(ASym);
  LLit := PeelParens(T, ANode);
  Result.SetCtor := (LLit <> NIL_NODE) and (Kind(LLit) = nkSetCtor);
  if (LLit <> NIL_NODE) and (Kind(LLit) in [nkStrLit, nkCaretChar]) then
  begin
    // A literal is its own kind whatever ExprType says (string or Char).
    if (Kind(LLit) = nkCaretChar) or IsOneCharLiteralNode(T, LLit) then
      Result.Text := stkCharLit
    else
      Result.Text := stkLit;
    Exit;
  end;
  case Result.Cat of
    tcInteger:
      Result.IntConst := ConstOperandValue(ANode, Result.IntValue,
        Result.IntFolded);
    tcFloat:
      begin
        LLit := RealLiteralNode(T, ANode);
        Result.RealLit := LLit <> NIL_NODE;
        Result.CurrLit := Result.RealLit and
          (PasLiteralTypeName(T, LLit, False, FIs64) = 'currency');
      end;
  end;
  if Result.Cat in [tcInteger, tcFloat] then
    LB := StorageBase(ASym)
  else
    LB := WeakAliasEnd(ASym);
  if (LB = NIL_SYM) or (M.Symbols[LB].Kind <> skBuiltinType) then
  begin
    // An integer subrange computes by its range (SubrangeOpFacts).
    if (Result.Cat = tcInteger) and not Result.IntConst then
    begin
      var LOrd := OrdFacts(NIL_NODE, ASym);
      if LOrd.HasRange then
        SubrangeOpFacts(LOrd.Lo, LOrd.Hi, Result);
    end;
    Exit;
  end;
  Result.Rank := M.Symbols[LB].NumRank;
  Result.Unsigned := (LB = Byt) or (LB = Wrd) or (LB = Card) or
    (LB = LWord) or (LB = U64) or (LB = NUInt);
  // Only a call folds there (FoldedCallOpFacts); asked first, as the three
  // closures are made for the call whatever the node is.
  if (Result.Cat = tcInteger) and not Result.IntConst and (ANode <> NIL_NODE) and
     (Kind(PeelParens(T, ANode)) = nkCall) then
    FoldedCallOpFacts(T, ANode, ConstFacts(), OrdNameValue(), ArgFacts(),
      Result);
  Result.Curr := (LB = Cur) and not Result.RealLit;
  Result.Comp := LB = Comp;
  if Result.Cat in [tcChar, tcString] then
    if (LB = Str) or (LB = UStr) then
      Result.Text := stkUni
    else if (LB = Chr) or (LB = WChr) then
      Result.Text := stkChar
    else if LB = WStr then
      Result.Text := stkWide
    else if LB = SStr then
      Result.Text := stkShort
    else if LB = AStr then
      Result.Text := stkAnsi
    else if LB = AChr then
      Result.Text := stkAnsiChar;
end;

// The initializer of true constant ASym (a section `const X = ...`, no type
// written, not a resourcestring) - NIL_NODE for any other symbol.
function TPasSemaTyper.TrueConstInit(ASym: Integer): Integer;
var
  LDecl: Integer;
begin
  Result := NIL_NODE;
  if (ASym = NIL_SYM) or (M.Symbols[ASym].Kind <> skConst) or
     (sfBuiltin in M.Symbols[ASym].Flags) or
     (M.Symbols[ASym].TypeNode <> NIL_NODE) then
    Exit;
  LDecl := M.Symbols[ASym].DeclNode;
  if (LDecl = NIL_NODE) or (T.Nodes[LDecl].Parent = NIL_NODE) or
     (Kind(T.Nodes[LDecl].Parent) <> nkConstDecl) or
     IsResourceStringName(T, LDecl) then
    Exit;
  Result := Sib(LDecl);
end;

{ The type of an INTEGER true constant of this unit (3.2.1), as `var X := K`
  infers it: its initializer's, typed before any use (TypeNode is bottom-up
  in source order), a literal by its value (`5000000000` Int64). NIL_SYM for
  any other constant - a text one types as a string here, where it may be a
  Char, so it stays the cross typer's (InferredDeclTypeX). Without it every
  operand naming a constant was untyped in this pass: `KB + 300` had no
  type, nor the overload chosen for it. }
function TPasSemaTyper.TrueConstType(ASym: Integer): Integer;
var
  LInit, LLit: Integer;
  LNeg: Boolean;
  LName: string;
begin
  Result := NIL_SYM;
  LInit := TrueConstInit(ASym);
  if (LInit = NIL_NODE) or (CatOf(M.ExprType[LInit]) <> tcInteger) then
    Exit;
  Result := M.ExprType[LInit];
  LLit := PeelParens(T, LInit);
  LNeg := False;
  while (LLit <> NIL_NODE) and (Kind(LLit) = nkUnaryOp) and
        (OpKind(LLit) in [tkMinus, tkPlus]) do
  begin
    if OpKind(LLit) = tkMinus then
      LNeg := not LNeg;
    LLit := PeelParens(T, Child(LLit));
  end;
  if (LLit = NIL_NODE) or (Kind(LLit) <> nkIntLit) then
    Exit;
  LName := PasLiteralTypeName(T, LLit, LNeg, FIs64);
  if LName = 'cardinal' then
    Result := Card
  else if LName = 'int64' then
    Result := I64
  else if LName = 'uint64' then
    Result := U64;
  if Result = NIL_SYM then
    Result := M.ExprType[LInit];
end;

{ Integer operand ANode as a constant read by its VALUE, which adapts to the
  other operand (OpShape): a literal, an operator over constants (`KB +
  300`, `-KB`, `not KB`, folded - FoldedIntValue), or a true constant naming
  either, followed through this unit's constants (4.2.1: `C + K2` of `K2 =
  KB + 300` is Cardinal). AFolded: the operator case (IntFolded). }
function TPasSemaTyper.ConstOperandValue(ANode: Integer;
  out AValue: Int64; out AFolded: Boolean): Boolean;
var
  LNode, LDepth: Integer;
begin
  Result := False;
  AValue := 0;
  AFolded := False;
  if ANode = NIL_NODE then
    Exit;
  LNode := PeelParens(T, ANode);
  for LDepth := 1 to 8 do
  begin
    if (LNode = NIL_NODE) or not (Kind(LNode) in [nkIdent, nkMember]) then
      Break;
    LNode := TrueConstInit(Head(LNode));
    LNode := PeelParens(T, LNode);
  end;
  if LNode = NIL_NODE then
    Exit;
  if IntLiteralValue(T, LNode, AValue) then
    Exit(True);
  if Kind(LNode) in [nkBinaryOp, nkUnaryOp] then
  begin
    Result := FoldedIntValue(T, LNode, 0, ConstFacts(), OrdNameValue(),
      AValue);
    AFolded := Result;
  end;
end;

// FoldedCallOpFacts' view of an intrinsic's argument here: its ExprType, a
// one-character literal a Char (`Ord('A')` is Ord of a Char).
function TPasSemaTyper.ArgFacts: TSemaArgFactsProc;
begin
  // Made apart (MakeArgFacts): a routine that holds an anonymous method
  // allocates its frame on every entry, whichever branch runs.
  if not Assigned(FArgFacts) then
    FArgFacts := MakeArgFacts();
  Result := FArgFacts;
end;

function TPasSemaTyper.MakeArgFacts: TSemaArgFactsProc;
begin
  Result :=
    procedure(AArg: Integer; out AOrd: TSemaOrdFacts; out AOp: TSemaOpFacts)
    var
      LA, LLit: Integer;
    begin
      LA := M.ExprType[AArg];
      LLit := PeelParens(T, AArg);
      if (LLit <> NIL_NODE) and ((Kind(LLit) = nkCaretChar) or
         (Kind(LLit) = nkStrLit) and IsOneCharLiteralNode(T, LLit)) then
        LA := Chr
      // High / Low of an integer type is a value of that type, not the
      // Integer `var V := High(Byte)` infers: `C + Ord(Low(Byte))` is
      // Cardinal (dcc64 37.0, 2026-11-05; ArgFactsX reads it alike).
      else if (LLit <> NIL_NODE) and (Kind(LLit) = nkCall) and
              (Child(LLit) <> NIL_NODE) and (Sib(Child(LLit)) <> NIL_NODE) and
              (Sib(Sib(Child(LLit))) = NIL_NODE) then
      begin
        var LCallee := Head(Child(LLit));
        var LTy := Head(Sib(Child(LLit)));
        if (LCallee <> NIL_SYM) and (sfBuiltin in M.Symbols[LCallee].Flags) and
           ((M.Symbols[LCallee].NameLower = 'high') or
            (M.Symbols[LCallee].NameLower = 'low')) and
           (LTy <> NIL_SYM) and
           (M.Symbols[LTy].Kind in [skType, skBuiltinType]) and
           (CatOf(LTy) = tcInteger) then
          LA := LTy;
      end;
      AOrd := OrdFacts(NIL_NODE, LA);   // NIL_NODE: read as a value
      AOp := OpFacts(LA, NIL_NODE);
    end;
end;

// The type symbol OperatorAnswer's AAns names for the operands ALeft /
// ARight - a number operand as the builtin it is stored as, unless AKeepOwn
// (`not` keeps a distinct type); NIL_SYM where it names none.
function TPasSemaTyper.OpSym(AAns: TSemaOpAnswer; ALeft, ARight: Integer;
  AKeepOwn: Boolean): Integer;

  function Own(ASym: Integer): Integer;
  begin
    if not AKeepOwn and (CatOf(ASym) in [tcInteger, tcFloat]) then
      Result := StorageBase(ASym)
    else
      Result := WeakAliasEnd(ASym);
  end;

begin
  case AAns of
    oaBoolean: Result := Bool;
    oaInteger: Result := Int;
    oaInt64: Result := I64;
    oaLeft: Result := Own(ALeft);
    oaRight: Result := Own(ARight);
    oaExtended: Result := Ext;
    oaCurrency: Result := Cur;
    oaString: Result := Str;
    oaAnsiString: Result := AStr;
    oaPointer: Result := Ptr;
    oaShortInt: Result := ShInt;
    oaByte: Result := Byt;
    oaSmallInt: Result := SmInt;
    oaWord: Result := Wrd;
    oaCardinal: Result := Card;
    oaUInt64: Result := U64;
    oaComp: Result := Comp;
    oaWideString: Result := WStr;
    oaShortString: Result := SStr;
  else
    Result := NIL_SYM;
  end;
end;

// Is N where a bare routine name is a value - a member qualifier, a `with`
// target, an inline initializer (CrossType's IsValuePosition)?
function TPasSemaTyper.IsValuePos(N: Integer): Boolean;
var
  LParent: Integer;
begin
  LParent := T.Nodes[N].Parent;
  if LParent = NIL_NODE then
    Exit(False);
  case Kind(LParent) of
    nkMember:
      Result := Child(LParent) = N;
    nkWithStmt:
      Result := Sib(N) <> NIL_NODE;
    nkInlineVar, nkInlineConst:
      Result := (Sib(N) = NIL_NODE) and ((M.RefMap[N] = NIL_SYM) or
        (M.Symbols[M.RefMap[N]].DeclNode <> N));
  else
    Result := False;
  end;
end;

{ `if C then L else R` (5.4.1): the branches' common type - `nil` takes the
  other branch, a `[...]` the other branch's set type, the rest by the
  shared rule (InlineIfAnswer; audit E3-19: the THEN branch's type was the
  whole's). Two different classes are left to the project, which sees the
  whole ancestry; a branch this unit cannot type leaves the whole untyped. }
function TPasSemaTyper.InlineIfResult(N: Integer): Integer;
var
  LThen, LElse, LT, LE: Integer;
  LSame: Boolean;
begin
  Result := NIL_SYM;
  LThen := Child(N);   // cond, then, else
  if LThen <> NIL_NODE then
    LThen := Sib(LThen);
  if LThen = NIL_NODE then
    Exit;
  LElse := Sib(LThen);
  LT := M.ExprType[LThen];
  if LElse = NIL_NODE then
    Exit(LT);
  LE := M.ExprType[LElse];
  if CatOf(LT) = tcNil then
  begin
    if CatOf(LE) = tcNil then
      Exit(Ptr);
    Exit(LE);
  end;
  if CatOf(LE) = tcNil then
    Exit(LT);
  if (Kind(PeelParens(T, LElse)) = nkSetCtor) and (CatOf(LT) = tcSet) then
    Exit(WeakAliasEnd(LT));
  if (Kind(PeelParens(T, LThen)) = nkSetCtor) and (CatOf(LE) = tcSet) then
    Exit(WeakAliasEnd(LE));
  if (LT = NIL_SYM) or (LE = NIL_SYM) then
    Exit;
  // An untyped integer constant is read by its value's range even beside a
  // branch of the same type: `if B then 1 else 2` is a ShortInt
  // (InlineIfAnswer; 5.4.1).
  if (CatOf(LT) = tcInteger) and (CatOf(LE) = tcInteger) then
  begin
    var LFT := OpFacts(LT, LThen);
    var LFE := OpFacts(LE, LElse);
    if (LFT.IntConst and not (LFT.Rank in [1, 2])) or
       (LFE.IntConst and not (LFE.Rank in [1, 2])) then
      Exit(OpSym(InlineIfAnswer(LFT, LFE, False, FIs64), LT, LE, False));
  end;
  LSame := WeakAliasEnd(LT) = WeakAliasEnd(LE);
  if LSame then
    Exit(WeakAliasEnd(LT));
  if (CatOf(LT) in [tcClass, tcInterface]) or
     (CatOf(LE) in [tcClass, tcInterface]) then
    Exit;
  Result := OpSym(InlineIfAnswer(OpFacts(LT, LThen), OpFacts(LE, LElse),
    False, FIs64), LT, LE, False);
end;

{ Is N the name an `inherited` designator starts with (the leftmost leaf
  under an nkInherited), bound to ASym, a routine of an overload set - its
  scope declaring the name more than once? }
function TPasSemaTyper.InheritedOverloadHead(N, ASym: Integer): Boolean;
var
  LUp, LParent: Integer;
begin
  // Of a set: chained to a later declaration, or chained after one.
  Result := False;
  if (M.Symbols[ASym].NextOverload = NIL_SYM) and
     not (sfOverload in M.Symbols[ASym].Flags) then
    Exit;
  LUp := N;
  LParent := T.Nodes[LUp].Parent;
  while (LParent <> NIL_NODE) and
        (Kind(LParent) in [nkCall, nkMember, nkIndex, nkTypeArgs]) and
        (Child(LParent) = LUp) do
  begin
    LUp := LParent;
    LParent := T.Nodes[LUp].Parent;
  end;
  Result := (LParent <> NIL_NODE) and (Kind(LParent) = nkInherited) and
    (Child(LParent) = LUp);
end;

function TPasSemaTyper.TypeOfIdent(N: Integer): Integer;
var
  LSym: Integer;
begin
  LSym := M.RefMap[N];
  if LSym = NIL_SYM then
  begin
    // External / unresolved - unless the host can name the external binding's
    // type in THIS model's terms (recheck mode; a builtin, or a type declared
    // here). NIL_SYM otherwise, as before.
    if Assigned(FExtTypeOf) then
      Exit(FExtTypeOf(N));
    Exit(NIL_SYM);
  end;
  // The name after `inherited` bound to an ancestor's overload set (12.1.2):
  // bound by the set's head (TPasSemaResolver.InheritedNameSym), whose type
  // is not the one the call's overload returns - `inherited Add(AKey,
  // AValue)` in System.JSON.Builders' TPairs.Add is the TPairs overload,
  // the head returns TElements. Left untyped: the project pass types it
  // from the overload the call binds (CrossType, after SelectCallTarget).
  if (M.Symbols[LSym].Kind = skRoutine) and InheritedOverloadHead(N, LSym) then
    Exit(NIL_SYM);
  // A bare overloaded routine name where it is a VALUE means the overload
  // that needs no argument (6.6.1): `GetRec.R2` with GetRec(I): TR1 declared
  // before GetRec: TR2 (audit A3-18, local/probe-b34 P1).
  if (M.Symbols[LSym].Kind = skRoutine) and IsValuePos(N) then
  begin
    var LParamless := M.ParamlessOverload(LSym);
    if LParamless <> NIL_SYM then
      LSym := LParamless;
  end;
  case M.Symbols[LSym].Kind of
    skVar, skConst, skField, skParam, skRoutine, skProperty, skEnumValue:
      begin
        Result := M.Symbols[LSym].TypeSym;   // value / result / property type
        // A true constant writes no type: an integer one is its
        // initializer's (3.2.1).
        if (Result = NIL_SYM) and (M.Symbols[LSym].Kind = skConst) then
          Result := TrueConstType(LSym);
        // An inline `string[N]` slot names no type symbol: a ShortString
        // (audit E2-36).
        if (Result = NIL_SYM) and (M.Symbols[LSym].TypeNode <> NIL_NODE) and
           (Kind(M.Symbols[LSym].TypeNode) = nkStringType) then
          Result := SStr;
        // A parameterless intrinsic written bare - `Pi`, `ReturnAddress`,
        // `Eof` - is a call without its parentheses (4.11).
        if (Result = NIL_SYM) and (M.Symbols[LSym].Kind = skRoutine) and
           (sfBuiltin in M.Symbols[LSym].Flags) then
          Result := IntrinsicResult(N, LSym);
      end;
    skType, skBuiltinType:
      Result := LSym;                       // type designator (casts)
  else
    Result := NIL_SYM;
  end;
end;

{ A binary operator's type by the shared 4.2.1 table (OperatorAnswer); E2015
  only for two scalar operands no rule takes. An operand bound to a TYPE
  name says nothing - the inherited cross-unit member named `Word` / `Byte`
  that Phase 1 binds to the seeded type (CheckAssign, audit A4-13). }
function TPasSemaTyper.BinaryResult(N: Integer): Integer;
const
  CScalar = [tcInteger, tcFloat, tcBoolean, tcChar, tcString];
var
  LLeft, LRight, LL, LR: Integer;
  LOp: TPasTokenKind;
  LAns: TSemaOpAnswer;

  // A PChar / PAnsiChar operand: with a Char it is pointer arithmetic
  // (`P + 'x'`, 4.2.1), not the E2008 of a Char literal.
  function CharPtrOperand(ASym, ANode: Integer): Boolean;
  var
    LF: TSemaOpFacts;
    LP: Integer;
  begin
    Result := False;
    if CatOf(ASym) <> tcPointer then
      Exit;
    if ConvKindSym(ASym, ANode, True, LF) in [cnkPChar, cnkPAnsiChar] then
      Exit(True);
    LP := PointeeSym(ASym);
    Result := (LP <> NIL_SYM) and (CatOf(LP) = tcChar);
  end;

begin
  LLeft := Child(N);
  LRight := Sib(LLeft);
  LL := M.ExprType[LLeft];
  LR := M.ExprType[LRight];
  Result := NIL_SYM;
  // A `[...]` right operand has no type, but `St + [e1]` is St's (E3-43).
  if (LL = NIL_SYM) or ((LR = NIL_SYM) and
     (Kind(PeelParens(T, LRight)) <> nkSetCtor)) then
    Exit;
  LOp := OpKind(N);
  // A Variant beside a set, a pointer or nil, and `in` with a Variant: dcc
  // refuses the operator (E2008 / E2015, OperatorAnswer), so no Boolean -
  // the project's typing judges it (VariantRefusedX).
  if ((LL <> NIL_SYM) and (CatOf(LL) = tcVariant) or
      (LR <> NIL_SYM) and (CatOf(LR) = tcVariant)) and
     ((LOp = tkIn) or (LL <> NIL_SYM) and (CatOf(LL) in [tcSet, tcPointer,
      tcNil]) or (LR <> NIL_SYM) and (CatOf(LR) in [tcSet, tcPointer,
      tcNil])) then
    Exit;
  if LOp in [tkEqual, tkNotEqual, tkLess, tkLessEqual, tkGreater,
     tkGreaterEqual, tkIn, tkIs] then
  begin
    // A record's comparison is its `class operator`'s, whose result need
    // not be Boolean (4.5): left to the project's typing (RecordOperatorX),
    // as a record's arithmetic is.
    if (LOp <> tkIs) and
       ((CatOf(LL) = tcRecord) or (CatOf(LR) = tcRecord)) then
      Exit;
    Exit(Bool);
  end;
  if IsTypeNameOperand(LLeft) or IsTypeNameOperand(LRight) then
    Exit;
  var LFL := OpFacts(LL, LLeft);
  var LFR := OpFacts(LR, LRight);
  // An operator operand beside a Cardinal: its anonymous subrange.
  if OpNonNegAsked(LOp, LFL, LFR) then
    OpNonNeg(LLeft, LOp, LFL)
  else if OpNonNegAsked(LOp, LFR, LFL) then
    OpNonNeg(LRight, LOp, LFR);
  LAns := OperatorAnswer(LOp, False, LFL, LFR,
    WeakAliasEnd(LL) = WeakAliasEnd(LR), FIs64);
  if LAns = oaNone then
  begin
    // dcc's code depends on the pair (4.2.1; dcc64 37.0, local/probe-park/
    // e321 O1-O12): a string with an Integer, Boolean or real operand is
    // E2010 naming the string's type first, whatever the operator and the
    // order (`'ab' + 1`, `I xor S`); any other scalar mismatch is E2008
    // under `+` (`I + True`, `Ch + I`) and E2015 under the rest (audit E3-21).
    // A one-character literal is a Char here, not a string: `'a' + I`, `I
    // + 'a'`, `'a' + True`, `'a' + 1.5`, `'a' + nil`, `'a' + P` are E2008,
    // where `'ab' + I` is the E2010 (spec 4.2.1, dcc64 37.0, 2026-12-02,
    // cov-g2 c4_str_concat_*).
    if (LOp = tkPlus) and
       ((IsCharLiteralExpr(T, LLeft) and not (CatOf(LR) in [tcString,
         tcChar])) or
        (IsCharLiteralExpr(T, LRight) and not (CatOf(LL) in [tcString,
         tcChar]))) and
       (CatOf(LL) in CScalar + [tcNil, tcPointer]) and
       (CatOf(LR) in CScalar + [tcNil, tcPointer]) and
       not CharPtrOperand(LL, LLeft) and not CharPtrOperand(LR, LRight) then
      Diag('E2008', SE2008_IncompatibleTypes, N)
    else if (CatOf(LL) in CScalar) and (CatOf(LR) in CScalar) then
    begin
      // Under every operator the one-character literal is a Char: `1 -
      // 'a'`, `'a' * 2` are E2015; and a ShortString takes the E2008 /
      // E2015 of any other scalar, not the long string's E2010 (`SS + I`
      // E2008, `I div SS` E2015) - but beside a constant it is E2008 under
      // every operator (`SS div 1`, `True * SS`; 4.1.1, dcc64 37.0,
      // 2026-12-02). The same reading at the project level, over the
      // operands this typer leaves untyped: TPasSemaProject's CheckOpKinds
      // (Verdict, ReportString), CheckRelation and CheckRecordOps.
      if ((LFL.Text = stkShort) and (CatOf(LL) = tcString) and
          (CatOf(LR) in [tcInteger, tcFloat, tcBoolean]) and
          IsConstExpr(LRight)) or
         ((LFR.Text = stkShort) and (CatOf(LR) = tcString) and
          (CatOf(LL) in [tcInteger, tcFloat, tcBoolean]) and
          IsConstExpr(LLeft)) then
        Diag('E2008', SE2008_IncompatibleTypes, N)
      else if (CatOf(LL) = tcString) and not IsCharLiteralExpr(T, LLeft) and
         (LFL.Text <> stkShort) and
         (CatOf(LR) in [tcInteger, tcFloat, tcBoolean]) then
        Diag('E2010', Format(SE2010_IncompatibleTypes,
          [M.Symbols[LL].Name, M.Symbols[LR].Name]), N)
      else if (CatOf(LR) = tcString) and not IsCharLiteralExpr(T, LRight) and
              (LFR.Text <> stkShort) and
              (CatOf(LL) in [tcInteger, tcFloat, tcBoolean]) then
        Diag('E2010', Format(SE2010_IncompatibleTypes,
          [M.Symbols[LR].Name, M.Symbols[LL].Name]), N)
      else if LOp = tkPlus then
        Diag('E2008', SE2008_IncompatibleTypes, N)
      else
        Diag('E2015', SE2015_OperatorNotApplicable, N);
    end;
    Exit;
  end;
  Result := OpSym(LAns, LL, LR, False);
end;

{ The type dcc gives integer literal ALit, ANegated when a `-` stands in
  front of it (3.1.3, B.5.1): the narrowest of Integer, Cardinal, Int64 and
  UInt64 holding its value after the sign - `2147483648` Cardinal,
  `-2147483648` Integer, `5000000000` Int64, `9223372036854775808`,
  `$8000000000000000` and `18446744073709551615` UInt64. One rule with the
  project pass (PasLiteralTypeName, TPasSemaProject.LiteralTypeX). NIL_SYM
  for a literal dcc rejects (`18446744073709551616` E2102,
  `-9223372036854775809` E2099). A literal of at most nine characters
  starting with a digit is a decimal below 10^9, Integer without reading
  it - nearly every literal of a unit. }
function TPasSemaTyper.IntLitType(ALit: Integer; ANegated: Boolean): Integer;
var
  LName: string;
  LP: PChar;
  LLen: Integer;
begin
  if T.Nodes[ALit].FirstToken = T.Nodes[ALit].LastToken then
  begin
    T.Source.VisibleSlice(T.Nodes[ALit].FirstToken, LP, LLen);
    if (LLen >= 1) and (LLen <= 9) and CharInSet(LP^, ['0'..'9']) then
      Exit(Int);
  end;
  Result := NIL_SYM;
  LName := PasLiteralTypeName(T, ALit, ANegated, FIs64);
  if LName = 'integer' then
    Result := Int
  else if LName = 'cardinal' then
    Result := Card
  else if LName = 'int64' then
    Result := I64
  else if LName = 'uint64' then
    Result := U64;
end;

function TPasSemaTyper.UnaryResult(N: Integer): Integer;
var
  LOperand, LO: Integer;
  LOp: TPasTokenKind;
  LAns: TSemaOpAnswer;
begin
  LOperand := Child(N);
  LO := M.ExprType[LOperand];
  Result := NIL_SYM;
  LOp := OpKind(N);
  if LOp = tkAt then
    Exit(Ptr);
  // A sign over an integer literal is part of the literal: dcc applies it
  // before it picks the type (3.1.3), so `-2147483648` is an Integer though
  // 2147483648 alone is a Cardinal, and `-9223372036854775808` an Int64.
  // A value past Low(Int64) is dcc's E2099; the operator below types it.
  if (LOp in [tkMinus, tkPlus]) and (LOperand <> NIL_NODE) and
     (Kind(LOperand) = nkIntLit) then
  begin
    Result := IntLitType(LOperand, LOp = tkMinus);
    if Result <> NIL_SYM then
      Exit;
  end;
  if (LO = NIL_SYM) or IsTypeNameOperand(LOperand) then
    Exit;
  LAns := OperatorAnswer(LOp, True, OpFacts(LO, LOperand),
    Default(TSemaOpFacts),
    False, FIs64);
  if LAns = oaNone then
  begin
    if (LOp in [tkMinus, tkPlus, tkNot]) and
       (CatOf(LO) in [tcInteger, tcFloat, tcBoolean, tcChar, tcString]) then
      Diag('E2015', SE2015_OperatorNotApplicable, N);
    Exit;
  end;
  Result := OpSym(LAns, LO, NIL_SYM, LOp = tkNot);
end;

function TPasSemaTyper.ParamsOf(AScope: Integer): TArray<Integer>;
var
  LList: TSemaSymList;
  LIdx, LCount: Integer;
begin
  // Indexed two-pass (count, size once, fill) - runs per overload candidate;
  // the for-in enumerator and the per-append copy were both allocations.
  Result := nil;
  if AScope = NIL_SCOPE then
    Exit;
  LList := M.Scopes[AScope].Symbols;
  if LList.Count = 0 then
    Exit;   // lazy scope list - never bound
  LCount := 0;
  for LIdx := 0 to LList.Count - 1 do
    if M.Symbols[LList[LIdx]].Kind = skParam then
      Inc(LCount);
  SetLength(Result, LCount);
  LCount := 0;
  for LIdx := 0 to LList.Count - 1 do
    if M.Symbols[LList[LIdx]].Kind = skParam then
    begin
      Result[LCount] := LList[LIdx];
      Inc(LCount);
    end;
end;

// Does a candidate with (AReq, ATot) parameters admit AArgs present arguments?
// Plain: AReq <= AArgs <= ATot. After a trailing comma (6.2.5, dcc-probed):
// only when every parameter is supplied AND the last one has a default -
// the empty slot is the default, already given. dcc also refuses the comma
// on an OVERLOADED callee (E2034 even when one candidate fits); not modelled
// here, since the candidate set is rarely provably complete - a tolerant miss
// beats a false E2034.
class function TPasSemaTyper.ArityFits(AArgs, AReq, ATot: Integer;
  ATrailing: Boolean): Boolean;
begin
  if ATrailing then
    Result := (AArgs = ATot) and (AReq < ATot)
  else
    Result := (AArgs >= AReq) and (AArgs <= ATot);
end;

function TPasSemaTyper.ArgListTruncated(ACall: Integer): Boolean;
var
  LArg: Integer;
begin
  Result := False;
  LArg := CallFirstArg(T, ACall);
  while LArg <> NIL_NODE do
  begin
    if Kind(LArg) = nkError then
      Exit(True);
    LArg := Sib(LArg);
  end;
end;

{ The type a WEAK alias chain ends at: `TId = Integer`, `TMyRc = TRc` are
  their targets' own type (2.5.1), so the scorer compares the ends - an
  alias argument tied every merely assignable sibling and the first declared
  won (audit A4-08, probe-b32 P1: `F(I)` takes F(A: TId) beside F(Int64)).
  Never past a distinct `type X` (nkTypeDecl Aux = 1), never into an
  instantiation (a `TList<Integer>` is its own type). Same-unit links only,
  like ArrayDefOf: a cross-unit target is unbound here. }
function TPasSemaTyper.WeakAliasEnd(ASym: Integer): Integer;
var
  LDepth, LDef, LNext: Integer;
begin
  Result := ASym;
  for LDepth := 1 to 8 do
  begin
    if (Result = NIL_SYM) or (M.Symbols[Result].Kind <> skType) then
      Exit;
    LDef := TypeDefNode(Result);
    if (LDef = NIL_NODE) or not (Kind(LDef) in [nkIdent, nkMember]) or
       (T.Nodes[T.Nodes[LDef].Parent].Aux = 1) then
      Exit;
    LNext := Head(LDef);
    if (LNext = NIL_SYM) or (LNext = Result) then
      Exit;
    Result := LNext;
  end;
end;

// The class a `class of` type ASym (through weak aliases) refers to;
// NIL_SYM when it is not one or the target is not bound here.
function TPasSemaTyper.ClassRefTarget(ASym: Integer): Integer;
var
  LDef: Integer;
begin
  Result := NIL_SYM;
  ASym := WeakAliasEnd(ASym);
  if (ASym = NIL_SYM) or (M.Symbols[ASym].Kind <> skType) then
    Exit;
  LDef := TypeDefNode(ASym);
  if (LDef <> NIL_NODE) and (Kind(LDef) = nkClassOf) and
     (Child(LDef) <> NIL_NODE) then
    Result := WeakAliasEnd(Head(Child(LDef)));
end;

// A bare designator naming a PROCEDURE - a routine with no result - is a
// method value and nothing else (the project's IsProcedureDesignator; Head
// reads `DoIt<Integer>` through its nkTypeArgs, audit B3-27).
function TPasSemaTyper.IsProcDesignator(N: Integer): Boolean;
var
  LSym: Integer;
begin
  Result := False;
  if not (Kind(N) in [nkIdent, nkMember, nkTypeArgs]) then
    Exit;
  LSym := Head(N);
  // A seeded intrinsic has no TypeNode whatever it returns: `ErrorAt(Byte(X),
  // ReturnAddress)` is a function call (System.pas), never a method value; a
  // constructor (no TypeNode either) is called by `Put(TFoo.Create)` (A3-19).
  Result := (LSym <> NIL_SYM) and (M.Symbols[LSym].Kind = skRoutine) and
    (M.Symbols[LSym].TypeNode = NIL_NODE) and
    not (sfBuiltin in M.Symbols[LSym].Flags) and
    (M.RoutineHead(LSym) <> rhConstructor);
end;

// Sum a conservative match score of the call's args against a param list.
// Takes the params the caller already built (SelectOverload had called
// ParamsOf twice per fitting candidate - one TArray allocation each).
// The rules are the project's ScoreCandidate's, through the shared helpers
// (ArgShapeRejects, ArgCatRejects, ArgStructRejects, IsCharLiteralExpr).
function TPasSemaTyper.ScoreArgs(ACall: Integer;
  const AParams: TArray<Integer>): Integer;
var
  LArg, LIdx, LScore, LK, LL, LR: Integer;
begin
  Result := 0;
  FCandCodes.Count := 0;
  FCandCodes.Measured := True;
  LArg := CallFirstArg(T, ACall);
  LIdx := 0;
  while (LArg <> NIL_NODE) and (LIdx <= High(AParams)) do
  begin
    // The empty slot of a trailing comma is not an argument (CallArgCount).
    if Kind(LArg) = nkMissing then
      Break;
    if (Kind(LArg) = nkAmbiguous) and (M.AmbigReadingOf(LArg) = arCompare) then
    begin
      // `F(A < B, C > (D))` (16.3.1): the arguments it stands for, each
      // comparison a Boolean of its own with no node to read a shape off.
      FCandCodes.Measured := False;
      for LK := 0 to M.AmbigArgCount(LArg) - 1 do
      begin
        if LIdx > High(AParams) then
          Exit;
        if M.AmbigArg(LArg, LK, LL, LR) then
          LScore := ScoreArg(NIL_NODE, CompareType(LL, LR), AParams[LIdx])
        else
          LScore := ScoreArg(LL, M.ExprType[LL], AParams[LIdx]);
        if LScore < 0 then
          Exit(-1);
        Inc(Result, LScore);
        Inc(LIdx);
      end;
    end
    else
    begin
      FArgCls := -1;
      LScore := ScoreArg(LArg, M.ExprType[LArg], AParams[LIdx]);
      if LScore < 0 then
        Exit(-1);
      Inc(Result, LScore);
      Inc(LIdx);
      if FCandCodes.Count <= High(FCandCodes.Codes) then
      begin
        FCandCodes.Codes[FCandCodes.Count].Cls := FArgCls;
        FCandCodes.Codes[FCandCodes.Count].Sub := LScore;
        Inc(FCandCodes.Count);
      end
      else
        FCandCodes.Measured := False;
    end;
    LArg := Sib(LArg);
  end;
end;

function TPasSemaTyper.CompareType(ALeft, ARight: Integer): Integer;
begin
  Result := NIL_SYM;
  if (M.ExprType[ALeft] <> NIL_SYM) and (M.ExprType[ARight] <> NIL_SYM) then
    Result := Bool;
end;

function TPasSemaTyper.ScoreArg(AArg, AAt, AParam: Integer): Integer;
var
  LDef, LPt, LCore, LElem, LRank: Integer;
  LByRef, LUntyped, LTrueConst: Boolean;
  LHeadKind: TSemaSymbolKind;

  // The symbol a name or member access N reads: its binding, or - an
  // `Obj.Prop` whose member this unit binds later - the member its base's
  // type declares (MemberSym): a property for a `var` / `out` parameter is
  // out (ByRefShapeRejects).
  function HeadOrMember(N: Integer): Integer;
  begin
    Result := Head(N);
    if (Result = NIL_SYM) and (Kind(N) = nkMember) then
      Result := MemberSym(N);
  end;

begin
  // A `var` / `out` parameter, typed or untyped, takes a variable alone
  // (ByRefShapeRejects - CrossType's ArgScore).
  LByRef := ParamIsByRef(M, AParam);
  LUntyped := ParamIsUntyped(M, AParam);
  // `@P` of a procedural variable is the variable (IsAddrOfExpr).
  if (LByRef or LUntyped) and (AArg <> NIL_NODE) and
     not (IsAddrOfExpr(T, AArg, LElem) and
          (Kind(LElem) in [nkIdent, nkMember]) and (Head(LElem) <> NIL_SYM) and
          (M.Symbols[Head(LElem)].Kind in [skVar, skParam, skField]) and
          (M.ExprType[LElem] <> NIL_SYM) and
          (CatOf(M.ExprType[LElem]) = tcProc)) then
  begin
    LCore := PeelParens(T, AArg);
    LHeadKind := skKeyword;
    LTrueConst := False;
    LElem := NIL_SYM;
    if Kind(LCore) in [nkIdent, nkMember] then
      LElem := HeadOrMember(LCore);
    if LElem <> NIL_SYM then
    begin
      LHeadKind := ArgHeadKind(M.Symbols[LElem]);
      LTrueConst := (LHeadKind = skConst) and
        (M.Symbols[LElem].TypeNode = NIL_NODE);
    end
    else if (Kind(LCore) = nkCall) and (Child(LCore) <> NIL_NODE) then
    begin
      LElem := PeelParens(T, Child(LCore));
      if Kind(LElem) in [nkIdent, nkMember] then
      begin
        LElem := HeadOrMember(LElem);
        if LElem <> NIL_SYM then
          LHeadKind := ArgHeadKind(M.Symbols[LElem]);
      end;
    end;
    if LByRef then
    begin
      LDef := M.Symbols[AParam].TypeNode;
      if ByRefShapeRejects(Kind(LCore), LHeadKind,
         (LDef <> NIL_NODE) and (Kind(LDef) = nkArrayType) and
         ((Kind(LCore) = nkSetCtor) or
          (AAt <> NIL_SYM) and (CatOf(AAt) = tcArray))) then
        Exit(-1);
    end
    // An untyped `const` one: a value E2036 refuses after the choice
    // (UntypedConstShapeRejects - CrossType's ArgScore).
    else
    begin
      // Addr(X) is no variable (the unit typer reads no cast's size).
      var LAddrCall := (Kind(LCore) = nkCall) and (LHeadKind = skRoutine) and
        (LElem <> NIL_SYM) and (sfBuiltin in M.Symbols[LElem].Flags) and
        (M.Symbols[LElem].NameLower = 'addr');
      if UntypedConstShapeRejects(Kind(LCore), LHeadKind,
         (Kind(LCore) = nkStrLit) and IsCharLiteralExpr(T, LCore),
         LTrueConst and (AAt <> NIL_SYM) and (CatOf(AAt) <> tcString),
         IsAddrOfExpr(T, LCore, LElem) and (Kind(LElem) = nkIndex) and
         (Child(LElem) <> NIL_NODE) and
         (M.ExprType[Child(LElem)] <> NIL_SYM) and
         FConv.IsDynArray(UX(M.ExprType[Child(LElem)])),
         (Kind(LCore) <> nkSetCtor) or IsConstArg(LCore), LAddrCall) then
        Exit(-1);
    end;
  end;
  // An UNTYPED parameter ranks just above the argument's Variant line
  // (UntypedParamRank).
  if LUntyped then
    Exit(UntypedArgScore(AArg, AAt));
  // A parameter's type is a type identifier or `array of` (6.2.6): an
  // array definition in the slot is an open array, which names no type.
  LDef := M.Symbols[AParam].TypeNode;
  // A true constant whose value is a `[...]` is a set to dcc: no array
  // takes it, a set reads its elements (n4 Set A: KS, KB, KE).
  LCore := NIL_NODE;
  if (AArg <> NIL_NODE) and ((AAt = NIL_SYM) or (CatOf(AAt) = tcSet)) then
    LCore := SetConstCtor(AArg);
  if (LDef <> NIL_NODE) and (Kind(LDef) = nkArrayType) then
  begin
    if LCore <> NIL_NODE then
      Exit(-1);
    // A `var` open array is preferred to Pointer and to the single element
    // where a value one ties them (n6 Set B).
    Result := OpenArrayScore(AArg, AAt, LDef);
    if (Result > 0) and LByRef then
      Inc(Result);
    Exit;
  end;
  LPt := M.Symbols[AParam].TypeSym;
  if (LCore <> NIL_NODE) and (LPt <> NIL_SYM) then
    case CatOf(LPt) of
      tcSet:
        Exit(SetCtorScore(LCore, LPt));
      tcArray:
        Exit(-1);
    end;
  // A `[...]` for a dynamic array of a type this unit can see is scored by
  // its elements, as for the open array; one of an element not known here
  // (`TArray<string>`, an instantiation) gives no evidence. Peeled only
  // when it may be one: this runs for every argument of every candidate.
  if (AArg <> NIL_NODE) and (LPt <> NIL_SYM) and
     (Kind(AArg) in [nkSetCtor, nkParen]) then
  begin
    LCore := PeelParens(T, AArg);
    if Kind(LCore) = nkSetCtor then
    begin
      LDef := ArrayDefOf(LPt);
      if (LDef <> NIL_NODE) and IsDynArrayDef(LDef) then
      begin
        LElem := ElemTypeSym(PasArrayElemNode(T, LDef));
        if LElem = NIL_SYM then
          Exit(0);
        Exit(CtorScore(LCore, LElem, ctDynArray));
      end;
      // ...and one for a SET by its elements (SetCtorScore), for a record
      // through its Implicit from a set type (SetCtorRecordOp).
      if CatOf(LPt) = tcSet then
        Exit(SetCtorScore(LCore, LPt));
      if CatOf(LPt) = tcRecord then
      begin
        var LQ: TSemaXType;
        if (FConv.SetCtorRecordOp(UX(LPt), LQ) = 1) and XValid(LQ) then
        begin
          if SetCtorScore(LCore, LQ.Sym) > 0 then
            Exit(ScaledFit(2, CCtorUserRank));
          Exit(-1);
        end;
      end;
    end;
  end;
  Result := ScoreArgRanked(AArg, AAt, LPt, not LByRef, LRank);
  // A `var` ShortString is an open string (OpenStringFit).
  if LByRef and (AAt <> NIL_SYM) and (LPt <> NIL_SYM) and
     (ParamModeOf(M, AParam) <> 3) and
     FConv.OpenStringFit(FConv.Canon(UX(LPt)), FConv.Canon(UX(AAt)),
       sfFixedString in M.Symbols[AParam].Flags, Result,
       LRank) then
  begin
    FArgCls := -1;
    Exit(ScaledFit(2 * Result, LRank));
  end;
  // A `var` / `out` parameter takes its own type alone (ByRefFitRejects).
  if LByRef and ByRefFitRejects(Result, (AAt <> NIL_SYM) and
     (LPt <> NIL_SYM) and (CatOf(AAt) <> tcUnknown) and
     (CatOf(LPt) <> tcUnknown) and
     (M.Symbols[AAt].Kind <> skGenericParam) and
     (M.Symbols[LPt].Kind <> skGenericParam)) then
    Exit(-1);
  Result := ScaledFit(2 * Result, LRank);
end;

function TPasSemaTyper.UntypedArgScore(AArg, AAt: Integer): Integer;
var
  LCore, LRank: Integer;
  LArgC: TSemaArgConv;
  LDyn, LStatic, LCharArr: Boolean;
begin
  Result := 0;
  if (AArg <> NIL_NODE) and (Kind(PeelParens(T, AArg)) = nkSetCtor) then
    Exit(CUntypedCtorFit);
  if (AArg = NIL_NODE) or (AAt = NIL_SYM) then
    Exit;
  LCore := PeelParens(T, AArg);
  LArgC := Default(TSemaArgConv);
  LArgC.Kind := ConvKindSym(AAt, LCore, True, LArgC.Facts);
  FConv.SubrangeConv(UX(AAt), LArgC);
  OpRangeArg(LCore, LArgC);
  LDyn := False;
  if CatOf(AAt) = tcArray then
  begin
    LStatic := False;
    LCharArr := False;
    ArrayShapeSym(AAt, LDyn, LStatic, LCharArr);
  end;
  LRank := UntypedParamRank(@LArgC, CatOf(AAt), LDyn, FWideExt);
  if LRank <= 0 then
    Exit;
  // A class's, a class reference's, an interface's conversions below its
  // ancestors rank 32 lower here (RefRankShift: a parameter of another unit
  // has no category and ranks 0); so does this one, below them.
  if CatOf(AAt) in [tcClass, tcClassOf, tcInterface] then
    Dec(LRank, 32);
  Result := ScaledFit(2, LRank);
end;

function TPasSemaTyper.IsConstName(N: Integer; ATrueOnly: Boolean): Boolean;
begin
  N := PeelParens(T, N);
  if (N <> NIL_NODE) and (Kind(N) = nkMember) then
    N := T.LastChild(N);
  Result := (N <> NIL_NODE) and (Kind(N) = nkIdent) and
    (M.RefMap[N] <> NIL_SYM) and (M.Symbols[M.RefMap[N]].Kind = skConst) and
    (not ATrueOnly or (M.Symbols[M.RefMap[N]].TypeNode = NIL_NODE));
end;

function TPasSemaTyper.ConvKindSym(ASym, ANode: Integer; AArgSide: Boolean;
  out AFacts: TSemaOpFacts): TSemaConvKind;
var
  LB: Integer;
begin
  AFacts := Default(TSemaOpFacts);
  Result := cnkNone;
  case CatOf(ASym) of
    tcInteger, tcFloat, tcVariant, tcString, tcChar:
      begin
        AFacts := OpFacts(ASym, ANode);
        if AArgSide then
          Result := ConvArgKindOf(AFacts)
        else
          Result := ConvKindOf(AFacts);
      end;
    tcPointer:
      begin
        LB := PasBuiltinCanonSym(M, WeakAliasEnd(ASym), FPlatform);
        if (LB <> NIL_SYM) and (M.Symbols[LB].Kind = skBuiltinType) then
          if (M.Symbols[LB].NameLower = 'pchar') or
             (M.Symbols[LB].NameLower = 'pwidechar') then
            Result := cnkPChar
          else if M.Symbols[LB].NameLower = 'pansichar' then
            Result := cnkPAnsiChar;
      end;
  end;
end;

function TPasSemaTyper.HeritageHop(ASym: Integer;
  out AParent: Integer): Integer;
var
  LDef, LItem: Integer;
begin
  AParent := NIL_SYM;
  LDef := TypeDefNode(ASym);
  // A forward declaration says nothing of the heritage (Aux: 1 for a class,
  // bit 2 for an interface).
  if (LDef = NIL_NODE) or
     not (Kind(LDef) in [nkClassType, nkInterfaceType]) or
     (Kind(LDef) = nkClassType) and (T.Nodes[LDef].Aux = 1) or
     (Kind(LDef) = nkInterfaceType) and (T.Nodes[LDef].Aux and 2 <> 0) then
    Exit(-1);
  LItem := PasHeritageRef(T, LDef);
  if LItem = NIL_NODE then
    Exit(0);
  if Kind(LItem) = nkTypeArgs then
    Exit(-1);   // a generic ancestor: its instance is the project's to read
  AParent := WeakAliasEnd(Head(LItem));
  if (AParent = NIL_SYM) or (M.Symbols[AParent].Kind <> skType) then
    Exit(-1);
  Result := 1;
end;

function TPasSemaTyper.PointeeSym(APtr: Integer): Integer;
var
  LDef: Integer;
begin
  Result := NIL_SYM;
  APtr := WeakAliasEnd(APtr);
  if (APtr = NIL_SYM) or (M.Symbols[APtr].Kind <> skType) then
    Exit;
  LDef := TypeDefNode(APtr);
  if (LDef = NIL_NODE) or (Kind(LDef) <> nkPointerType) or
     (Child(LDef) = NIL_NODE) then
    Exit;
  Result := Head(Child(LDef));
  if Result <> NIL_SYM then
    Result := PasBuiltinCanonSym(M, WeakAliasEnd(Result), FPlatform);
end;


function TPasSemaTyper.ProcTypeDefOf(ASym: Integer): Integer;
var
  LDef: Integer;
begin
  Result := NIL_NODE;
  for var LDepth := 1 to 8 do
  begin
    ASym := WeakAliasEnd(ASym);
    if (ASym = NIL_SYM) or (M.Symbols[ASym].Kind <> skType) then
      Exit;
    LDef := TypeDefNode(ASym);
    if LDef = NIL_NODE then
      Exit;
    if Kind(LDef) = nkProcType then
      Exit(LDef);
    // A distinct copy, `type TP1`: TP1's signature.
    if not (Kind(LDef) in [nkIdent, nkMember]) then
      Exit;
    ASym := Head(LDef);
  end;
end;

function TPasSemaTyper.ProcTypeSigSym(ASym: Integer;
  out ASig: TPasProcSig): Boolean;
var
  LDef, LScope, LChild: Integer;
begin
  ASig := Default(TPasProcSig);
  ASig.Inst := NIL_INST;
  ASig.ResultX := XNil;
  LDef := ProcTypeDefOf(ASym);
  Result := LDef <> NIL_NODE;
  if not Result then
    Exit;
  LScope := NIL_SCOPE;
  if LDef <= High(M.NodeScope) then
    LScope := M.NodeScope[LDef];
  if (LScope = NIL_SCOPE) or (M.Scopes[LScope].OwnerNode <> LDef) then
    Exit(False);
  ASig.Params := ParamsOf(LScope);
  LChild := Child(LDef);
  while LChild <> NIL_NODE do
  begin
    if not (Kind(LChild) in [nkParams, nkDirective]) then
    begin
      ASig.IsFunc := True;
      if Kind(LChild) in [nkIdent, nkMember] then
        ASig.ResultX := UX(Head(LChild));
    end;
    LChild := Sib(LChild);
  end;
  ASig.Kind := ProcTypeKind(M, LDef);
  ASig.Conv := DirectiveConvOf(M, LDef);
end;

function TPasSemaTyper.RoutineSigSym(ASym: Integer;
  out ASig: TPasProcSig): Boolean;
begin
  ASig := Default(TPasProcSig);
  ASig.Inst := NIL_INST;
  ASig.ResultX := XNil;
  Result := M.Symbols[ASym].Kind = skRoutine;
  if not Result then
    Exit;
  ASig.Kind := RoutineProcKind(M, ASym, ASig.Conv);
  if M.Symbols[ASym].MemberScope <> NIL_SCOPE then
    ASig.Params := ParamsOf(M.Symbols[ASym].MemberScope);
  ASig.IsFunc := M.Symbols[ASym].TypeNode <> NIL_NODE;
  if ASig.IsFunc then
    ASig.ResultX := UX(M.Symbols[ASym].TypeSym);
end;

function TPasSemaTyper.ProcArgSym(ACore, AAt, APt: Integer;
  AParCat: TSemaTypeCat; out AFit, ARank: Integer): Boolean;

  // Does the parameter list AParams need an argument (a parameter without
  // a default)?
  function NeedsArg(const AParams: TArray<Integer>): Boolean;
  begin
    for var LP in AParams do
      if not (sfHasDefault in M.Symbols[LP].Flags) then
        Exit(True);
    Result := False;
  end;

var
  LSym, LCand, LHops, LRank, LFit: Integer;
  LDst, LSrc: TPasProcSig;
  LBare: Boolean;
begin
  Result := False;
  AFit := 0;
  ARank := 0;
  if M.Symbols[APt].Kind = skGenericParam then
    Exit;
  // A routine's name: CrossType's ProcArgScore, over this unit's routines.
  if Kind(ACore) in [nkIdent, nkMember, nkTypeArgs] then
  begin
    LSym := Head(ACore);
    // `C.M1` over a variable: the member its type declares.
    if (LSym = NIL_SYM) and (Kind(ACore) = nkMember) then
      LSym := MemberSym(ACore);
    if (LSym <> NIL_SYM) and (M.Symbols[LSym].Kind = skRoutine) and
       not (sfBuiltin in M.Symbols[LSym].Flags) and
       (M.RoutineHead(LSym) <> rhConstructor) then
    begin
      LCand := M.FindLocal(M.Symbols[LSym].Scope, M.Symbols[LSym].NameLower);
      if (LCand = NIL_SYM) or (M.Symbols[LCand].Kind <> skRoutine) then
        LCand := LSym;
      LSym := LCand;
      if AParCat = tcProc then
      begin
        if not ProcTypeSigSym(APt, LDst) then
          Exit;
        AFit := -1;
        LHops := 0;
        while (LCand <> NIL_SYM) and (LHops < 64) and
              (M.Symbols[LCand].Kind = skRoutine) do
        begin
          // Observed, not derived: a METHOD's set reaches a `reference to`
          // type through its first overload alone (ProcArgScore).
          if RoutineSigSym(LCand, LSrc) and
             not ((LDst.Kind = pkReference) and (LSrc.Kind = pkMethod) and
                  (LCand <> LSym)) and
             (FConv.ProcSigFit(LDst, LSrc, LRank) > 0) and
             ((AFit < 0) or (LRank > ARank)) then
          begin
            AFit := 1;
            ARank := LRank;
          end;
          LCand := M.Symbols[LCand].NextOverload;
          Inc(LHops);
        end;
        Exit(True);
      end;
      if AParCat = tcUnknown then
        Exit;
      LBare := False;
      LHops := 0;
      while (LCand <> NIL_SYM) and (LHops < 64) and
            (M.Symbols[LCand].Kind = skRoutine) do
      begin
        if (M.Symbols[LCand].MemberScope = NIL_SCOPE) or
           not NeedsArg(ParamsOf(M.Symbols[LCand].MemberScope)) then
        begin
          LBare := True;
          Break;
        end;
        LCand := M.Symbols[LCand].NextOverload;
        Inc(LHops);
      end;
      if not LBare then
      begin
        AFit := -1;
        Exit(True);
      end;
      Exit;
    end;
  end;
  // A procedural value: by the two signatures, or the call its name makes.
  if (AAt = NIL_SYM) or (CatOf(AAt) <> tcProc) or (AParCat = tcUnknown) then
    Exit;
  if AParCat = tcProc then
  begin
    if (WeakAliasEnd(AAt) = WeakAliasEnd(APt)) or
       not ProcTypeSigSym(APt, LDst) or not ProcTypeSigSym(AAt, LSrc) then
      Exit;
    AFit := FConv.ProcSigFit(LDst, LSrc, ARank);
    Exit(True);
  end;
  if not ProcTypeSigSym(AAt, LSrc) then
    Exit;
  if not LSrc.IsFunc or NeedsArg(LSrc.Params) then
  begin
    AFit := -1;
    Exit(True);
  end;
  if not XValid(LSrc.ResultX) then
    Exit;
  LFit := ScoreArgRanked(NIL_NODE, LSrc.ResultX.Sym, APt, True, LRank);
  if LFit >= 2 then
  begin
    AFit := 1;
    ARank := ProcConvRank(pcResultExact);
  end
  else
  begin
    AFit := LFit;
    ARank := LRank;
  end;
  Result := LFit <> 0;
end;

{ ArgFitCanonX's argument layer on this unit's nodes - the shapes the
  project's CrossType.ArgScore reads before it: a class or interface TYPE
  NAME (a class reference, a GUID: AClassRef), a routine's name or a
  procedural value (ProcArgSym), `@X` under $T+ (AddrArgFit), the
  argument's conversion facts (ConvKindSym, folded constants, a named string
  constant) - then the types by the one rule set (FConv.ArgFitCanon). }
function TPasSemaTyper.ScoreArgRanked(AArg, AAt, APt: Integer;
  ARanked: Boolean; out ARank: Integer): Integer;
var
  LCore, LRank, LFit: Integer;
  LParCat: TSemaTypeCat;
  LArgC: TSemaArgConv;
  LConv: PSemaArgConv;
  LClassRef: Boolean;
  LArgX, LParX: TSemaXType;
begin
  Result := 0;
  ARank := 0;
  if APt = NIL_SYM then
    Exit;
  LParCat := CatOf(APt);
  LCore := NIL_NODE;
  LClassRef := False;
  if AArg <> NIL_NODE then
  begin
    LCore := PeelParens(T, AArg);
    // A class TYPE NAME is a class reference (15.2.1), an interface's its
    // GUID (14.1.1), not an instance: `Reg(TFoo)` takes Reg(C: TFooClass)
    // over Reg(O: TFoo) (audit E3-25, local/probe-b34 P1).
    LClassRef := (Kind(LCore) in [nkIdent, nkMember]) and (AAt <> NIL_SYM) and
      (Head(LCore) = AAt) and (M.Symbols[AAt].Kind = skType) and
      (CatOf(AAt) in [tcClass, tcInterface]);
    if not LClassRef then
    begin
      // A routine's name or a procedural value (ProcArgSym - CrossType's
      // ProcArgScore); a by-reference parameter takes no conversion.
      if ARanked and
         ((Kind(LCore) in [nkIdent, nkMember, nkTypeArgs]) or
          (LParCat = tcProc) or
          ((AAt <> NIL_SYM) and (CatOf(AAt) = tcProc))) and
         ProcArgSym(LCore, AAt, APt, LParCat, Result, LRank) then
      begin
        if Result > 0 then
          ARank := LRank;
        Exit;
      end;
      // No array for a pointer under $X- (ExtSyntaxArrayRejects).
      if ARanked and (AAt <> NIL_SYM) and
         ExtSyntaxArrayRejects(T, LCore, CatOf(APt), CatOf(AAt)) then
        Exit(-1);
      // `@X` under $T+: a typed pointer to X's type, typed Pointer here
      // (AddrArgFit - CrossType's AddrArgFitX).
      if ARanked and (Kind(LCore) = nkUnaryOp) and
         M.AnonTypeSyms.ContainsKey(LCore) and (Child(LCore) <> NIL_NODE) then
      begin
        var LOpd := PeelParens(T, Child(LCore));
        var LRoutine := (Kind(LOpd) in [nkIdent, nkMember]) and
          (Head(LOpd) <> NIL_SYM) and (M.Symbols[Head(LOpd)].Kind = skRoutine);
        LFit := FConv.AddrArgFit(FConv.Canon(UX(APt)),
          UX(M.IntraType(Child(LCore))), LRoutine, LRank);
        if LFit <> -2 then
        begin
          if LFit = 1 then
            ARank := LRank;
          Exit(LFit);
        end;
      end;
    end;
  end;
  // The argument's conversion facts (ArgConvX on this unit's nodes): a
  // number, Variant or string ranked by ConvRank, an integer constant
  // expression by its value; none for a by-reference parameter.
  LConv := nil;
  if ARanked and (AAt <> NIL_SYM) and not LClassRef then
  begin
    LArgC := Default(TSemaArgConv);
    LArgC.Kind := ConvKindSym(AAt, LCore, True, LArgC.Facts);
    LArgC.StrConstName := (LArgC.Facts.Cat in [tcString, tcChar]) and
      (LArgC.Kind <> cnkStrLit) and (LArgC.Kind <> cnkCharLit) and
      (LCore <> NIL_NODE) and IsConstName(LCore, True);
    if (LArgC.Kind <> cnkNone) and (LArgC.Facts.Cat = tcInteger) and
       not LArgC.Facts.IntConst and (LCore <> NIL_NODE) and
       (MayFoldConvConst(T, LCore) or IsConstName(LCore)) then
      FoldConvConst(T, LCore, ConstFacts(), OrdNameValue(), LArgC);
    FConv.SubrangeConv(UX(AAt), LArgC);
    OpRangeArg(LCore, LArgC);
    LConv := @LArgC;
  end;
  LParX := UX(APt);
  LArgX := UX(AAt);
  var LCanonPar := FConv.Canon(LParX);
  var LCanonArg := FConv.Canon(LArgX);
  Result := FConv.ArgFitCanon(LArgX, LParX, LCanonArg, LCanonPar, T, LCore,
    (LCore <> NIL_NODE) and not LClassRef and IsProcDesignator(LCore),
    LClassRef, LConv, ARank);
  if LConv = nil then
    LArgC := Default(TSemaArgConv);
  FArgCls := ConvClass(2 * Result, ARank, LArgC, LConv <> nil,
    FConv.ParConvKind(LCanonPar), not LClassRef and
    (FConv.Cat(LCanonArg) = tcClass) and (FConv.Cat(LCanonPar) = tcClass),
    FWideExt);
end;

{ ScoreArg for an OPEN-ARRAY parameter whose `array of` definition is ADef:
  OpenArrayArgFit, the rule, over what this unit knows - the project's
  OpenArrFitX reads the same in project space - and a `[...]` by its
  elements (CtorScore). The element is a builtin or a type of this unit
  (ElemTypeSym), `array of const`'s System.TVarRec known here only as the
  record of that name. An argument typed by another unit's type is untyped
  here and decides nothing, and so do a generic parameter and a type name
  (a class reference, no variable). An array whose type is written INLINE
  at the declaration the argument names - a variable, a field, a typed
  constant, an open-array parameter passed on - has no type to be typed by:
  its element is read off that declaration, `array of const`'s as TVarRec. }
function TPasSemaTyper.OpenArrayScore(AArg, AAt, ADef: Integer): Integer;
var
  LCore, LElem, LArgDef, LArgElem, LElemFit, LSym, LOpd: Integer;
  LOfConst, LIsVar: Boolean;
  LArgCat: TSemaTypeCat;

  // Is ASym the record System.TVarRec, as far as this unit can tell?
  function IsVarRec(ASym: Integer): Boolean;
  begin
    Result := (CatOf(ASym) = tcRecord) and
      (M.Symbols[WeakAliasEnd(ASym)].NameLower = 'tvarrec');
  end;

  // Is the type ASym the parameter's element type?
  function IsElem(ASym: Integer): Boolean;
  begin
    if LOfConst then
      Result := IsVarRec(ASym)
    else
      Result := (ASym = LElem) or
        (PasBuiltinCanonSym(M, WeakAliasEnd(ASym), FPlatform) =
         PasBuiltinCanonSym(M, WeakAliasEnd(LElem), FPlatform));
  end;

begin
  Result := 0;
  LOfConst := T.Nodes[ADef].Aux = 1;
  LElem := NIL_SYM;
  if not LOfConst then
  begin
    LElem := ElemTypeSym(PasArrayElemNode(T, ADef));
    if LElem = NIL_SYM then
      Exit;
  end;
  LCore := NIL_NODE;
  if AArg <> NIL_NODE then
    LCore := PeelParens(T, AArg);
  if (LCore <> NIL_NODE) and (Kind(LCore) = nkSetCtor) then
  begin
    if LOfConst then
      Exit(CtorScore(LCore, LElem, ctArrayOfConst));
    Exit(CtorScore(LCore, LElem, ctOpenArray));
  end;
  LArgDef := NIL_NODE;
  if AAt <> NIL_SYM then
  begin
    if (M.Symbols[AAt].Kind = skGenericParam) or
       (LCore <> NIL_NODE) and (Kind(LCore) in [nkIdent, nkMember]) and
       (Head(LCore) = AAt) and (M.Symbols[AAt].Kind = skType) then
      Exit;
    LArgCat := CatOf(AAt);
    if LArgCat = tcArray then
      LArgDef := ArrayDefOf(AAt);
  end
  else
  begin
    if (LCore = NIL_NODE) or not (Kind(LCore) in [nkIdent, nkMember]) then
      Exit;
    LSym := Head(LCore);
    if (LSym = NIL_SYM) or
       not (M.Symbols[LSym].Kind in [skVar, skParam, skField, skConst]) then
      Exit;
    LArgDef := M.Symbols[LSym].TypeNode;
    if (LArgDef = NIL_NODE) or (Kind(LArgDef) <> nkArrayType) then
      Exit;
    LArgCat := tcArray;
  end;
  LElemFit := 0;
  if LArgDef <> NIL_NODE then
    if T.Nodes[LArgDef].Aux = 1 then
    begin
      // `array of const` passed on: an array of TVarRec.
      if LOfConst or IsVarRec(LElem) then
        LElemFit := 1
      else
        LElemFit := -1;
    end
    else if PasArrayDims(T, LArgDef) = 1 then
    begin
      LArgElem := ElemTypeSym(PasArrayElemNode(T, LArgDef));
      if LArgElem <> NIL_SYM then
        if IsElem(LArgElem) then
          LElemFit := 1
        else
          LElemFit := -1;
    end;
  // A single value of the element type is one when it is no literal or
  // operator - a variable, a field, a property, a result, an element
  // (SingleElemShape).
  LIsVar := False;
  if (AAt <> NIL_SYM) and (LCore <> NIL_NODE) then
  begin
    if Kind(LCore) in [nkIdent, nkMember] then
    begin
      LSym := Head(LCore);
      // A routine's name is one only as a function's call (`GI`), not a
      // procedure (`G1`: E2250 for `array of Integer`; n8 Set L).
      LIsVar := (LSym <> NIL_SYM) and SingleElemShape(Kind(LCore),
        M.Symbols[LSym].Kind, M.Symbols[LSym].TypeNode <> NIL_NODE) and
        not ((M.Symbols[LSym].Kind = skRoutine) and (CatOf(AAt) = tcProc));
    end
    else
    begin
      LIsVar := SingleElemShape(Kind(LCore), skKeyword, False);
      // `@P` of a procedural variable is the variable (IsAddrOfExpr).
      if not LIsVar and IsAddrOfExpr(T, LCore, LOpd) and
         (Kind(LOpd) in [nkIdent, nkMember]) and (Head(LOpd) <> NIL_SYM) and
         (M.Symbols[Head(LOpd)].Kind in [skVar, skParam, skField]) and
         (M.ExprType[LOpd] <> NIL_SYM) then
        LIsVar := CatOf(M.ExprType[LOpd]) = tcProc;
    end;
  end;
  if LIsVar and IsPointerSym(LElem) and IsPointerSym(AAt) then
    Exit(ScaledFit(2, CPtrRankOpenElem));
  Result := ScaledFit(OpenArrayArgFit(LArgCat,
    (AAt <> NIL_SYM) and IsElem(AAt), LIsVar, LElemFit));
end;

{ ScoreArg for the `[...]` ACtor passed to ATarget - an open or a dynamic
  array of AElem, `array of const` (AElem NIL_SYM): CtorElemFit over each
  element as this unit types it - its category, ScoreArgRanked against
  AElem with its rank, whether an integer constant is one AElem holds
  (CtorConstHeld), and against a dynamic array whether an exact element is a
  constant (IsConstExpr, or a type name: a class reference) - the worst
  deciding, on the candidates' scale; `[]` CtorEmptyFit's. The project's
  CtorFitX reads the same in project space. A range, or parentheses around
  the brackets (IsParenthesizedCtor), make them a set constructor, which no
  array takes. }
function TPasSemaTyper.CtorScore(ACtor, AElem: Integer;
  ATarget: TSemaCtorTarget): Integer;
var
  LKid, LAt, LDef, LFit, LElemEnd, LRank: Integer;
  LFirst, LOfConst, LParChar, LParString, LStatic, LConst, LHeld,
    LParVariant, LParPointer, LRankElems: Boolean;
  LCat: TSemaTypeCat;
  LParKind: TSemaConvKind;
  LParF: TSemaOpFacts;
  LArgC: TSemaArgConv;
begin
  if IsParenthesizedCtor(T, ACtor) then
    Exit(-1);
  if Child(ACtor) = NIL_NODE then
    Exit(CtorEmptyFit(ATarget, FConv.EmptyCtorGenerality(UX(AElem))));
  Result := 0;
  LOfConst := ATarget = ctArrayOfConst;
  LParChar := False;
  LParString := False;
  LParVariant := False;
  LParPointer := False;
  LParKind := cnkNone;
  if not LOfConst then
  begin
    LElemEnd := WeakAliasEnd(AElem);
    LParChar := PasBuiltinIsChar(M, LElemEnd, FPlatform);
    LParString := not LParChar and PasBuiltinIsUString(M, LElemEnd, FPlatform);
    LParVariant := CatOf(AElem) = tcVariant;
    LParPointer := IsPointerSym(AElem);
    LParKind := ConvKindSym(AElem, NIL_NODE, False, LParF);
  end;
  LFirst := True;
  LRankElems := PasChildCount(T, ACtor) <= 64;
  LKid := Child(ACtor);
  while LKid <> NIL_NODE do
  begin
    if Kind(LKid) = nkRange then
      Exit(-1);
    LAt := M.ExprType[LKid];
    LCat := tcUnknown;
    if (LAt <> NIL_SYM) and (M.Symbols[LAt].Kind <> skGenericParam) then
      LCat := CatOf(LAt);
    LStatic := False;
    if LCat = tcArray then
    begin
      LDef := ArrayDefOf(LAt);
      LStatic := (LDef <> NIL_NODE) and (T.Nodes[LDef].Aux <> 1) and
        not IsDynArrayDef(LDef);
    end;
    LFit := 0;
    LRank := 0;
    LConst := False;
    LHeld := False;
    if not LOfConst then
    begin
      LFit := ScoreArgRanked(LKid, LAt, AElem, True, LRank);
      // A conversion by the open-array rule (CtorValueFit), and whether an
      // integer constant is one AElem holds - not for a data table's
      // brackets (over 64 elements; CtorFitX's CMaxRankedCtor).
      if LFit = 1 then
      begin
        LArgC := Default(TSemaArgConv);
        if (LParKind <> cnkNone) and (LAt <> NIL_SYM) and LRankElems then
        begin
          LArgC.Kind := ConvKindSym(LAt, LKid, True, LArgC.Facts);
          if (LArgC.Facts.Cat = tcInteger) and not LArgC.Facts.IntConst and
             (MayFoldConvConst(T, LKid) or IsConstName(LKid)) then
            FoldConvConst(T, LKid, ConstFacts(), OrdNameValue(), LArgC);
          FConv.SubrangeConv(UX(LAt), LArgC);
        end;
        LFit := CtorValueFit(LFit, LArgC, LParKind, LParPointer,
          (LCat = tcNil) or (LCat = tcPointer) and IsPointerSym(LAt), FWideExt);
        LHeld := (LFit = 1) and (LCat = tcInteger) and
          CtorConstHeld(LArgC, LParKind, FWideExt);
      end;
      // Only an exact element against a dynamic array asks.
      LConst := (ATarget = ctDynArray) and (LFit >= 2) and
        (IsConstExpr(LKid) or (LAt <> NIL_SYM) and
         (M.Symbols[LAt].Kind = skType) and
         (Kind(LKid) in [nkIdent, nkMember]) and (Head(LKid) = LAt));
    end;
    LFit := CtorElemFit(ATarget, LCat, LStatic,
      IsCharLiteralExpr(T, LKid) or (LCat = tcChar) and
      PasBuiltinIsChar(M, WeakAliasEnd(LAt), FPlatform),
      LConst, LParChar, LParString, LFit, LRank, LHeld, LParVariant);
    if LFit < 0 then
      Exit(-1);
    if LFirst or (LFit < Result) then
      Result := LFit;
    LFirst := False;
    LKid := Sib(LKid);
  end;
end;

{ The enumeration the type ASym of this unit is of: ASym for an enumeration,
  the type of a subrange's low bound value (`TESub = e1..e3` gives TE); a distinct
  copy (`type TE`) is of its family;
  NIL_SYM when not read here - another unit's subrange among them. }
function TPasSemaTyper.EnumHostOf(ASym: Integer): Integer;
var
  LDef, LBound, LVal, LDepth: Integer;
begin
  Result := NIL_SYM;
  for LDepth := 1 to 8 do
  begin
    ASym := WeakAliasEnd(ASym);
    if (ASym = NIL_SYM) or (M.Symbols[ASym].Kind <> skType) then
      Exit;
    LDef := TypeDefNode(ASym);
    if LDef = NIL_NODE then
      Exit;
    if Kind(LDef) <> nkIdent then
      Break;
    ASym := M.RefMap[LDef];   // a distinct copy (`type TE`): its family
  end;
  if Kind(LDef) <> nkSubrange then
    Exit(ASym);
  LBound := PeelParens(T, Child(LDef));
  if (LBound = NIL_NODE) or (Kind(LBound) <> nkIdent) then
    Exit;
  LVal := M.RefMap[LBound];
  if (LVal <> NIL_SYM) and (M.Symbols[LVal].Kind = skEnumValue) then
    Result := WeakAliasEnd(M.Symbols[LVal].TypeSym);
end;

{ The base of the set type ASym as this unit reads it - TPasSemaProject's
  SetBaseX: ABase its category and range, AHost an enumeration base's
  enumeration (EnumHostOf), AExact the base type itself when a type names it
  (AnsiChar for any set of characters, a set of Char being a set of AnsiChar);
  NIL_SYM for a range written in place. Plain alias links and distinct
  copies followed, same-unit ones only (a base of another unit has no
  category here). False when ASym is no set this unit reads. }
function TPasSemaTyper.SetBaseOf(ASym: Integer; out ABase: TSemaSetBase;
  out AHost, AExact: Integer): Boolean;
var
  LDepth, LDef, LBase, LB, LBound: Integer;
begin
  Result := False;
  ABase := Default(TSemaSetBase);
  AHost := NIL_SYM;
  AExact := NIL_SYM;
  for LDepth := 1 to 8 do
  begin
    if (ASym = NIL_SYM) or (M.Symbols[ASym].Kind <> skType) then
      Exit;
    LDef := TypeDefNode(ASym);
    if LDef = NIL_NODE then
      Exit;
    case Kind(LDef) of
      nkSetType:
        Break;
      nkIdent:
        ASym := M.RefMap[LDef];   // alias link - follow it
    else
      Exit;
    end;
  end;
  if (LDef = NIL_NODE) or (Kind(LDef) <> nkSetType) then
    Exit;
  LBase := Child(LDef);
  if LBase = NIL_NODE then
    Exit;
  case Kind(LBase) of
    nkIdent, nkMember:
      begin
        LB := WeakAliasEnd(Head(LBase));
        if (LB = NIL_SYM) or
           not (M.Symbols[LB].Kind in [skType, skBuiltinType]) then
          Exit;
        ABase.Cat := CatOf(LB);
        AExact := LB;
        if M.Symbols[LB].Kind = skType then
          ABase.HasRange := OrdinalDefRange(T, TypeDefNode(LB), OrdNameValue(),
            ABase.Lo, ABase.Hi, ConstFacts())
        else if (M.Symbols[LB].NameLower = 'byte') or
                (ABase.Cat = tcChar) then
          begin
            ABase.HasRange := True;
            ABase.Hi := 255;
          end
        else if ABase.Cat = tcBoolean then
        begin
          ABase.HasRange := True;
          ABase.Hi := 1;
        end;
        if ABase.Cat = tcEnum then
          AHost := EnumHostOf(LB);
      end;
    nkSubrange:
      begin
        LBound := Child(LBase);
        if LBound = NIL_NODE then
          Exit;
        if IsCharLiteralExpr(T, LBound) then
          ABase.Cat := tcChar
        else
          ABase.Cat := CatOfSubrangeBound(LBound);
        if ABase.Cat = tcEnum then
        begin
          LBound := PeelParens(T, LBound);
          if (Kind(LBound) = nkIdent) and (M.RefMap[LBound] <> NIL_SYM) and
             (M.Symbols[M.RefMap[LBound]].Kind = skEnumValue) then
            AHost := WeakAliasEnd(M.Symbols[M.RefMap[LBound]].TypeSym);
        end;
        ABase.HasRange := OrdinalDefRange(T, LBase, OrdNameValue(), ABase.Lo,
          ABase.Hi, ConstFacts());
      end;
  else
    Exit;
  end;
  if ABase.Cat = tcChar then
    AExact := AChr;
  if (ABase.Cat = tcEnum) and (AHost = NIL_SYM) then
    ABase.Cat := tcUnknown;
  Result := ABase.Cat in [tcInteger, tcChar, tcBoolean, tcEnum];
end;

{ The `[...]` a true constant of this unit named by N holds (`const KS =
  [e1, e2]`), parentheses peeled; NIL_NODE for anything else - another
  unit's constant among them (SetConstArgX reads those). }
function TPasSemaTyper.SetConstCtor(N: Integer): Integer;
var
  LSym, LDecl: Integer;
begin
  Result := NIL_NODE;
  N := PeelParens(T, N);
  if (N = NIL_NODE) or not (Kind(N) in [nkIdent, nkMember]) then
    Exit;
  LSym := Head(N);
  if (LSym = NIL_SYM) or (M.Symbols[LSym].Kind <> skConst) or
     (M.Symbols[LSym].TypeNode <> NIL_NODE) then
    Exit;
  LDecl := M.Symbols[LSym].DeclNode;
  if (LDecl = NIL_NODE) or (T.Nodes[LDecl].Parent = NIL_NODE) or
     (Kind(T.Nodes[LDecl].Parent) <> nkConstDecl) then
    Exit;
  LDecl := PeelParens(T, Sib(LDecl));
  if (LDecl <> NIL_NODE) and (Kind(LDecl) = nkSetCtor) then
    Result := LDecl;
end;

{ ScoreArg for the `[...]` ACtor - the call's own, or a true constant's
  (SetConstCtor) - passed to the set type ASet: SetCtorElemFit over each
  element, each bound of a range one, against the set's base (SetBaseOf) -
  its category (CatOfSubrangeBound for a node not typed: a constant's
  initializer), enumeration, whether its type is the base type, its value
  against the base's range - the worst deciding (SetCtorFit); the project's
  SetCtorFitX reads the same in project space. }
function TPasSemaTyper.SetCtorScore(ACtor, ASet: Integer): Integer;
var
  LBase: TSemaSetBase;
  LHost, LExact, LKid, LBound, LAt, LElemHost: Integer;
  LWorst, LFit: TSemaSetElemFit;
  LCat: TSemaTypeCat;
  LConst, LHasValue, LCharLit, LWithin: Boolean;
  LValue, LLo, LHi: Int64;
  LElemSym, LElemDef: Integer;
begin
  if not SetBaseOf(ASet, LBase, LHost, LExact) then
    Exit(0);
  if Child(ACtor) = NIL_NODE then
    Exit(SetCtorFit(sefExact, True));
  LWorst := sefExact;
  LKid := Child(ACtor);
  while LKid <> NIL_NODE do
  begin
    if Kind(LKid) = nkRange then
      LBound := Child(LKid)
    else
      LBound := LKid;
    while LBound <> NIL_NODE do
    begin
      LAt := M.ExprType[LBound];
      if (LAt <> NIL_SYM) and (M.Symbols[LAt].Kind = skGenericParam) then
        LAt := NIL_SYM;
      LCharLit := IsCharLiteralExpr(T, LBound);
      if LCharLit then
        LCat := tcChar
      else if LAt <> NIL_SYM then
        LCat := CatOf(LAt)
      else
        LCat := CatOfSubrangeBound(LBound);
      LConst := LCharLit or IsConstExpr(LBound);
      LHasValue := False;
      LValue := 0;
      if LConst then
        case LCat of
          tcInteger:
            LHasValue := FoldedIntValue(T, LBound, 0, ConstFacts(),
              OrdNameValue(), LValue);
          tcChar:
            LHasValue := OrdinalNodeValue(T, PeelParens(T, LBound), 0,
              OrdNameValue(), LValue);
        end;
      LElemHost := NIL_SYM;
      if LCat = tcEnum then
      begin
        if LAt <> NIL_SYM then
          LElemHost := EnumHostOf(LAt)
        else if (Kind(PeelParens(T, LBound)) = nkIdent) and
                (M.RefMap[PeelParens(T, LBound)] <> NIL_SYM) and
                (M.Symbols[M.RefMap[PeelParens(T, LBound)]].Kind =
                 skEnumValue) then
          LElemHost := WeakAliasEnd(
            M.Symbols[M.RefMap[PeelParens(T, LBound)]].TypeSym);
        if LElemHost = NIL_SYM then
          LCat := tcUnknown;
      end;
      // A variable of a subrange the base's range holds: a widening.
      LWithin := False;
      if not LConst and (LAt <> NIL_SYM) and
         (LCat in [tcInteger, tcChar, tcEnum]) then
      begin
        LElemSym := WeakAliasEnd(LAt);
        if M.Symbols[LElemSym].Kind = skType then
        begin
          LElemDef := TypeDefNode(LElemSym);
          if (LElemDef <> NIL_NODE) and (Kind(LElemDef) = nkSubrange) and
             OrdinalDefRange(T, LElemDef, OrdNameValue(), LLo, LHi,
               ConstFacts()) then
            LWithin := not LBase.HasRange or
              (LLo >= LBase.Lo) and (LHi <= LBase.Hi);
        end;
      end;
      LFit := SetCtorElemFit(LBase, LCat, LElemHost = LHost,
        (LExact <> NIL_SYM) and (LAt <> NIL_SYM) and
        ((WeakAliasEnd(LAt) = LExact) or
         (PasBuiltinCanonSym(M, WeakAliasEnd(LAt), FPlatform) =
          PasBuiltinCanonSym(M, LExact, FPlatform))),
        LConst, LHasValue, LValue, LWithin);
      if LFit < LWorst then
        LWorst := LFit;
      if LWorst = sefOut then
        Exit(-1);
      if Kind(LKid) <> nkRange then
        Break;
      LBound := Sib(LBound);
    end;
    LKid := Sib(LKid);
  end;
  Result := SetCtorFit(LWorst, False);
end;

{ The type symbol the type node ANode names when this unit can see it - a
  builtin or a type of its own, named or qualified; NIL_SYM for a generic
  parameter, an instantiation, an inline type and an imported type. }
function TPasSemaTyper.ElemTypeSym(ANode: Integer): Integer;
begin
  Result := NIL_SYM;
  if (ANode = NIL_NODE) or not (Kind(ANode) in [nkIdent, nkMember]) then
    Exit;
  Result := Head(ANode);
  if (Result <> NIL_SYM) and
     not (M.Symbols[Result].Kind in [skType, skBuiltinType]) then
    Result := NIL_SYM;
end;



// Pick the best overload for typing/navigation; emit an arg-count diagnostic
// only when it is unambiguous. Returns the chosen routine's result type.
{ The INTERFACE-section counterpart of an implementation-section routine head,
  or NIL_SYM.

  6.3.1: overloads declared in the IMPLEMENTATION section join the interface
  section's set for the same unit. They are separate SYMBOLS in separate scopes,
  deliberately -- chaining them would export an implementation-only overload to
  every importer -- so each consumer that reasons over "all the overloads" has
  to consult both chains. dcc-verified: a 3-parameter `Conv` in the interface
  and a 4-parameter `Conv` in the implementation, and both calls compile.
  Missing it makes the call to the INTERFACE one look short of arguments. }
function TPasSemaTyper.InterfaceCounterpart(AHead: Integer): Integer;
begin
  Result := NIL_SYM;
  if (AHead = NIL_SYM) or (M.Symbols[AHead].Scope = NIL_SCOPE) or
     (M.Scopes[M.Symbols[AHead].Scope].Kind <> sckImplementation) then
    Exit;
  Result := M.FindLocal(M.InterfaceScope, M.Symbols[AHead].NameLower);
  if (Result <> NIL_SYM) and (M.Symbols[Result].Kind <> skRoutine) then
    Result := NIL_SYM;
end;

function TPasSemaTyper.SelectOverload(ACall, AHead: Integer): Integer;
var
  LCand, LBest, LArgs, LReq, LTot, LScore, LBestScore: Integer;
  LMinReq, LMaxTot: Integer;
  LAnyFit, LAllHaveParams, LAnyVariadic, LVariadic: Boolean;
  LParams: TArray<Integer>;
  LP, LIfaceHead, LOwnHead: Integer;
  LTrailing, LAnyOverload: Boolean;
  LCmp: Integer;
  LDecided: Boolean;
  LBestCodes: TSemaArgCodes;

  { The helped type's own routine set of AHead's name when AHead heads a
    class or record HELPER's set that says `overload` (15.3.3: the two are
    one overload set, local/type-conv-2026-11/helper-ovl P1, P6, P10);
    NIL_SYM otherwise - a helper's set without it hides the type's (P3), and
    any other head has no such partner. This unit's helpers only: the helped
    type's scope is the one JoinHelperScopes put the helper's member scope
    in front of, so a helper for another unit's type finds none. The
    ancestors' sets are the project pass's (ConsiderAncestors), as for every
    method set here. }
  function HelpedTypeSet(AHead: Integer): Integer;
  var
    LHelperScope, LScope, LDef, LSym: Integer;
    LSays: Boolean;
  begin
    Result := NIL_SYM;
    LHelperScope := M.Symbols[AHead].Scope;
    if (LHelperScope = NIL_SCOPE) or
       (M.Scopes[LHelperScope].Kind <> sckStruct) or
       (M.Scopes[LHelperScope].StructSym = NIL_SYM) then
      Exit;
    LDef := TypeDefNode(M.Scopes[LHelperScope].StructSym);
    if (LDef = NIL_NODE) or (Kind(LDef) <> nkHelperType) then
      Exit;
    LSays := False;
    LSym := AHead;
    while (LSym <> NIL_SYM) and (M.Symbols[LSym].Kind = skRoutine) do
    begin
      if M.RoutineSaysOverload(LSym) then
      begin
        LSays := True;
        Break;
      end;
      LSym := M.Symbols[LSym].NextOverload;
    end;
    if not LSays then
      Exit;
    for LScope := 0 to M.Scopes.Count - 1 do
      for var LShadow in M.Scopes[LScope].Shadowing do
        if LShadow.Scope = LHelperScope then
        begin
          Result := M.FindLocalNoHelpers(LScope,
            SemaKey(M.Symbols[AHead].NameLower));
          if (Result <> NIL_SYM) and (M.Symbols[Result].Kind <> skRoutine) then
            Result := NIL_SYM;
          Exit;
        end;
  end;

begin
  LAnyOverload := False;
  LArgs := CallArgCount(M, ACall, LTrailing);
  // An nkAmbiguous argument whose head nothing has bound yet (16.3.1): one
  // argument or several, so no overload can be chosen and no count judged.
  if LArgs < 0 then
    Exit(NIL_SYM);
  LBest := AHead; LBestScore := -1;
  LAnyFit := False; LAllHaveParams := True; LAnyVariadic := False;
  LMinReq := MaxInt; LMaxTot := -1;

  LIfaceHead := InterfaceCounterpart(AHead);
  LOwnHead := HelpedTypeSet(AHead);
  LCand := AHead;
  while LCand <> NIL_SYM do
  begin
    if M.Symbols[LCand].Kind <> skRoutine then
      Break;
    if M.RoutineSaysOverload(LCand) then
      LAnyOverload := True;
    if M.Symbols[LCand].MemberScope = NIL_SCOPE then
      LAllHaveParams := False   // e.g. a builtin - no param info
    else
    begin
      LParams := ParamsOf(M.Symbols[LCand].MemberScope);
      LTot := Length(LParams);
      LReq := 0;
      for LP in LParams do
        if sfHasDefault in M.Symbols[LP].Flags then
          Break
        else
          Inc(LReq);
      // A `varargs` directive (cdecl external) accepts any number of
      // trailing args - stamped by the resolver (StampRetainedFlags).
      LVariadic := sfVarArgs in M.Symbols[LCand].Flags;
      if LVariadic then
        LAnyVariadic := True;
      if LReq < LMinReq then LMinReq := LReq;
      if LTot > LMaxTot then LMaxTot := LTot;
      if LVariadic or ArityFits(LArgs, LReq, LTot, LTrailing) then
      begin
        LAnyFit := True;
        LScore := ScoreArgs(ACall, LParams);
        // By the arguments' classes first (CompareArgCodes, 6.3.1), by the
        // sum where they tie or cannot judge - CrossType's ConsiderChain.
        LCmp := -1;
        if LScore >= 0 then
        begin
          LCmp := 1;
          if LBestScore >= 0 then
          begin
            LCmp := CompareArgCodes(FCandCodes, LBestCodes, LDecided);
            if LCmp = 0 then
              LCmp := Ord(LScore > LBestScore) - Ord(LScore < LBestScore);
          end;
        end;
        if LCmp > 0 then
        begin
          LBestScore := LScore;
          LBest := LCand;
          LBestCodes := FCandCodes;
        end;
      end;
    end;
    LCand := M.Symbols[LCand].NextOverload;
    // 6.3.1: the interface section's overloads of the same name are part of the
    // set, and they are a separate chain in a separate scope - see
    // InterfaceCounterpart.
    if LCand = NIL_SYM then
    begin
      LCand := LIfaceHead;
      LIfaceHead := NIL_SYM;
    end;
    // 15.3.3: a helper's set saying `overload` and the helped type's own set
    // are one set - see HelpedTypeSet.
    if LCand = NIL_SYM then
    begin
      LCand := LOwnHead;
      LOwnHead := NIL_SYM;
    end;
  end;

  // Every candidate the arity admits was REJECTED by an argument (score -1):
  // none of them is the callee, whatever the uses clause says - the call is
  // dcc's E2250, or (with imports) a used unit's overload that fits. Neither
  // the head nor its result type is the answer (audit A4-09: a local
  // `Pick(O: TFoo)` typed `Pick(11)` that calls an imported Pick(Integer)).
  if LAnyFit and (LBestScore < 0) then
    Exit(NIL_SYM);

  M.CallTarget.AddOrSetValue(ACall, LBest);

  // Arg-count is only reliable when the candidate set is complete:
  //  - a plain GLOBAL routine (methods/constructors are inherited/overloaded
  //    across the class hierarchy, which we don't model),
  //  - the unit has NO `uses` (with imports, same-named overloads can live in
  //    another unit and Delphi merges them - we don't yet; cross-unit overload
  //    merging is a later slice), and
  //  - the CALL SITE is not inside a struct. That last one is the same rule
  //    from the other end, and it is not the ancestor walk the To-do assumed:
  //    inside a method, dcc searches the type's members - own AND inherited -
  //    before the unit's globals, so a same-named global we resolved to may
  //    not be the real callee at all. Walking the same-unit ancestry would
  //    not be enough to prove otherwise, because EVERY class also inherits
  //    TObject, which a `uses`-less unit has no model of (no System unit is
  //    loaded, and TObject is deliberately not seeded) - `ToString(X)` in a
  //    method of such a unit really can mean TObject.ToString. Since the
  //    candidate set inside a method is therefore never provably complete,
  //    the diagnostic stays out of methods entirely and keeps its
  //    zero-false-positive promise where it does fire: unit-level code and
  //    plain global routines. Probed: a global `Bar` beside an inherited
  //    `TBase.Bar(A: Integer)` used to report a false E2034 on `Bar(1)`,
  //    which dcc compiles.
  //  - and no candidate says `overload`: the search then goes on past this
  //    unit into System (6.3.1, 3.3.2 step 7), so a uses-less unit's own
  //    `Pos(C: Char; const S: string; X, Y: Integer); overload;` leaves
  //    System's `Pos('ab', 'xabc')` callable (dcc64 37.0, local/probe-b25
  //    P4). Phase 1 has no System; CheckCalls measures such a set.
  var LGlobal := (M.Scopes[M.Symbols[AHead].Scope].Kind in
    [sckUnit, sckImplementation]) and (Length(M.UsesList) = 0) and
    (M.EnclosingStructSym(ACall) = NIL_SYM) and not LAnyOverload;

  // 6.2.5: an empty slot (`K(1,, 2)`, `H(1, 2,,)` - the parser's nkError at
  // a comma, in a list `)` closes) past the last parameter is E2034 at it,
  // in place of the parse error's E2029 (TPasSemaModel.DropHiddenE2029);
  // within the list the E2029 stands (dcc64 37.0, 2026-12-16).
  if LGlobal and LAllHaveParams and not LAnyVariadic and (LMaxTot >= 0) and
     (T.Nodes[ACall].LastToken >= 0) and
     (T.Nodes[ACall].LastToken <= High(T.Source.Visible)) and
     (T.Source.VisibleKind(T.Nodes[ACall].LastToken) = tkRParen) then
  begin
    var LSlotIdx := 0;
    var LSlot := CallFirstArg(T, ACall);
    while LSlot <> NIL_NODE do
    begin
      if Kind(LSlot) = nkError then
      begin
        var LSlotTok := T.Nodes[LSlot].FirstToken;
        if (LSlotIdx >= LMaxTot) and (LSlotTok >= 0) and
           (LSlotTok <= High(T.Source.Visible)) and
           (T.Source.VisibleKind(LSlotTok) = tkComma) then
          Diag('E2034', SE2034_TooManyActualParams, LSlot);
        Break;
      end;
      if Kind(LSlot) <> nkMissing then
        Inc(LSlotIdx);
      LSlot := Sib(LSlot);
    end;
  end;

  // Deterministic arg-count diagnostic (independent of implicit rules).
  // Not on a list the parser cut short (`Foo(1, &4M4)` - ParseArgList adopts
  // an nkError when `)` never came): the parse error is the diagnostic.
  if LGlobal and LAllHaveParams and not LAnyVariadic and not LAnyFit and
     (LMaxTot >= 0) and not ArgListTruncated(ACall) then
  begin
    // After a trailing comma the verdict is dcc's: a parameter still due is
    // E2029 (the comma promised it), anything else E2034 (no default to
    // stand in, or too many).
    if LTrailing then
    begin
      if LArgs < LMaxTot then
        Diag('E2029', SE2029_ExpressionExpectedRParen, ACall)
      else
        Diag('E2034', SE2034_TooManyActualParams, ACall);
    end
    else if LArgs < LMinReq then
      Diag('E2035', SE2035_NotEnoughActualParams, ACall)
    else if LArgs > LMaxTot then
      Diag('E2034', SE2034_TooManyActualParams, ACall);
  end;

  // When NO local candidate admits the argument count, the real callee is
  // most likely a same-named overload in another unit (e.g. SysUtils calling
  // the 3-arg Winapi.Windows.GetEnvironmentVariable while declaring a 1-arg
  // one itself) - claiming the local head's result type would poison E2010.
  if LAllHaveParams and not LAnyVariadic and not LAnyFit and (LMaxTot >= 0) then
    Exit(NIL_SYM);

  // Same caution for argument TYPES: the unit imports something, and the
  // arity-fitting local candidates showed NO type evidence at all for a call
  // with typed arguments (best score 0 - not even one loosely-assignable
  // arg). dcc merges same-named overloads from used units into one candidate
  // set; we cannot in a pure per-unit pass - so don't claim the local result
  // type (a local `Pick(Boolean)` would mistype `Pick(11)` that really calls
  // an imported `Pick(Integer)`, poisoning E2010). The cross-unit pass
  // (CrossType) retypes the call against the properly MERGED set.
  if (Length(M.UsesList) > 0) and LAnyFit and (LBestScore = 0) then
  begin
    var LArg := CallFirstArg(T, ACall);
    while LArg <> NIL_NODE do
    begin
      if M.ExprType[LArg] <> NIL_SYM then
        Exit(NIL_SYM);   // a typed arg matched nothing local - stay silent
      LArg := Sib(LArg);
    end;
  end;

  Result := M.Symbols[LBest].TypeSym;   // result type of the chosen overload
end;

{ The RESULT type of the procedural type ASym (through plain aliases), the
  type a value of it has once CALLED; NIL_SYM for a procedure type or anything
  that is not a procedural type at all. }
function TPasSemaTyper.ProcTypeResult(ASym: Integer): Integer;
var
  LDepth, LDef, LChild: Integer;
begin
  Result := NIL_SYM;
  for LDepth := 1 to 8 do
  begin
    if (ASym = NIL_SYM) or (M.Symbols[ASym].Kind <> skType) then
      Exit;
    LDef := TypeDefNode(ASym);
    if LDef = NIL_NODE then
      Exit;
    case Kind(LDef) of
      nkIdent:
        ASym := M.RefMap[LDef];   // alias link - follow it
      nkProcType:
        begin
          LChild := Child(LDef);
          if (LChild <> NIL_NODE) and (Kind(LChild) = nkParams) then
            LChild := Sib(LChild);   // the result type follows the list
          if (LChild = NIL_NODE) or (Kind(LChild) = nkDirective) then
            Exit;   // a procedure type (`procedure stdcall`): no result
          Exit(Head(LChild));
        end;
    else
      Exit;
    end;
  end;
end;

function TPasSemaTyper.CallResult(N: Integer): Integer;
var
  LCallee, LHead: Integer;
begin
  LCallee := Child(N);
  Result := NIL_SYM;
  if LCallee = NIL_NODE then
    Exit;
  LHead := Head(LCallee);
  if LHead = NIL_SYM then
    // Not a designator (`GetFunc(1)(2)`, `Handlers[I](Sender)`): the callee
    // is an expression whose type, if procedural, is called.
    Exit(ProcTypeResult(M.ExprType[LCallee]));
  case M.Symbols[LHead].Kind of
    skType, skBuiltinType:
      Result := LHead;                    // type cast T(x) -> T
    skRoutine:
      // A seeded intrinsic has no declaration to select an overload from -
      // its result follows the rules the seed documents (4.11).
      if sfBuiltin in M.Symbols[LHead].Flags then
        Result := IntrinsicResult(N, LHead)
      else
        Result := SelectOverload(N, LHead); // choose overload + maybe arg-count
    skVar, skConst, skField, skParam, skProperty:
      // A VALUE of a procedural type called with arguments -
      // `Gateway(True, False).FillDevices` where Gateway: reference to
      // function(...): IPaymentServer. The call has the procedural type's
      // RESULT type; the project-level typer takes the same hop through
      // ProcResultX for the cross-unit case.
      Result := ProcTypeResult(M.Symbols[LHead].TypeSym);
  end;
end;

{ The widened ordinal type dcc gives Pred/Succ/Low/High/Abs of an integer
  ASym: NativeInt keeps its (platform-sized) name, a 64-bit one is Int64, and
  everything narrower - Byte, Word, SmallInt, ShortInt, Cardinal, a subrange -
  is Integer. UInt64 too: `Succ(U64)` is an Int64 under dcc. }
function TPasSemaTyper.WidenOrdinal(ASym: Integer): Integer;
begin
  // An alias of a builtin is that builtin (`TBig = Int64`, audit A4-14).
  ASym := WeakAliasEnd(ASym);
  if (ASym <> NIL_SYM) and (M.Symbols[ASym].Kind = skBuiltinType) then
  begin
    if (ASym = NInt) or (ASym = NUInt) then
      Exit(NInt);
    if RankOf(ASym) = 4 then
      Exit(I64);
  end;
  // A subrange past 32 bits is an Int64 (`Abs(X)` of a `0..5000000000`,
  // 4.11.4).
  if (ASym <> NIL_SYM) and (CatOf(ASym) = tcInteger) then
  begin
    var LOrd := OrdFacts(NIL_NODE, ASym);
    if LOrd.HasRange and ((LOrd.Lo < Low(Integer)) or
       (LOrd.Hi > High(Cardinal))) then
      Exit(I64);
  end;
  Result := Int;
end;

// The ordinal value of a name bound here: an enumeration value of this
// unit, a true constant (its initializer folded, FoldedIntValue), True /
// False.
function TPasSemaTyper.OrdNameValue: TSemaOrdNameValue;
begin
  if not Assigned(FOrdNameValue) then
    FOrdNameValue := MakeOrdNameValue();   // apart, as ArgFacts' is
  Result := FOrdNameValue;
end;

function TPasSemaTyper.MakeOrdNameValue: TSemaOrdNameValue;
begin
  Result :=
    function(ANode, ADepth: Integer; out AValue: Int64): Boolean
    var
      LName, LSym, LDecl: Integer;
    begin
      Result := False;
      AValue := 0;
      LName := ANode;
      if Kind(LName) = nkMember then
      begin
        LName := Child(LName);
        while (LName <> NIL_NODE) and (Sib(LName) <> NIL_NODE) do
          LName := Sib(LName);
      end;
      if (LName = NIL_NODE) or (Kind(LName) <> nkIdent) then
        Exit;
      LSym := M.RefMap[LName];
      if LSym = NIL_SYM then
        Exit;
      LDecl := M.Symbols[LSym].DeclNode;
      case M.Symbols[LSym].Kind of
        skEnumValue:
          Result := (LDecl <> NIL_NODE) and
            (T.Nodes[LDecl].Parent <> NIL_NODE) and
            (Kind(T.Nodes[LDecl].Parent) = nkEnumValue) and
            EnumElemValue(T, T.Nodes[LDecl].Parent, ADepth, OrdNameValue(),
              AValue, ConstFacts());
        skConst:
          if sfBuiltin in M.Symbols[LSym].Flags then
            Result := BuiltinConstOrdValue(M.Symbols[LSym].NameLower, AValue)
          else if (M.Symbols[LSym].TypeNode = NIL_NODE) and
                  (LDecl <> NIL_NODE) and (T.Nodes[LDecl].Parent <> NIL_NODE)
                  and (Kind(T.Nodes[LDecl].Parent) = nkConstDecl) then
            // Its initializer folded (`K2 = KB + 300`, `KT = Byte(300)`).
            Result := FoldedIntValue(T, Sib(LDecl), ADepth, ConstFacts(),
              OrdNameValue(), AValue);
      end;
    end;
end;

{ ConstExprKind's view of a node of this unit (TSemaConstFacts): a name by
  its binding here - a true constant's category and Typed read off its
  initializer - anything else by its ExprType; an array or a string written
  inline at a declaration (`A: array of Integer`, `S: string[10]`) by that
  declaration's type node. }
function TPasSemaTyper.ConstFacts: TSemaConstFactsFunc;
begin
  if not Assigned(FConstFacts) then
    FConstFacts := MakeConstFacts();   // apart, as ArgFacts' is
  Result := FConstFacts;
end;

function TPasSemaTyper.MakeConstFacts: TSemaConstFactsFunc;
begin
  Result :=
    function(ANode, ADepth: Integer): TSemaConstFacts
    var
      LSym, LType, LDecl, LInit, LDef: Integer;
    begin
      Result := Default(TSemaConstFacts);
      // A true constant's facts read its initializer's, which may name it
      // back (`const A = B; B = A;` in code that does not compile): the cap
      // ConstExprKind applies, or the two recurse until the stack is gone.
      if ADepth > 8 then
        Exit;
      ANode := PeelParens(T, ANode);
      if ANode = NIL_NODE then
        Exit;
      Result.Role := scrValue;
      case Kind(ANode) of
        nkIntLit: Result.Cat := tcInteger;
        nkRealLit: Result.Cat := tcFloat;
        nkCaretChar: Result.Cat := tcChar;
        nkNilLit: Result.Cat := tcNil;
        nkStrLit:
          if IsOneCharLiteralNode(T, ANode) then
            Result.Cat := tcChar
          else
          begin
            Result.Cat := tcString;
            Result.RunTime := True;   // a long string: `High(KS)` is E2026
          end;
      end;
      if Result.Cat <> tcUnknown then
        Exit;
      LType := M.ExprType[ANode];
      LDef := NIL_NODE;
      LSym := NIL_SYM;
      if Kind(ANode) in [nkIdent, nkMember, nkTypeArgs] then
        LSym := Head(ANode);
      // A field read through a variable (`FR.A`) is bound by its base's type,
      // not in RefMap: its inline type node says a static array (3.2.1).
      if (LSym = NIL_SYM) and (Kind(ANode) = nkMember) then
        LSym := MemberSym(ANode);
      if LSym <> NIL_SYM then
        case M.Symbols[LSym].Kind of
          skEnumValue:
            Result.Role := scrConst;
          skConst:
            if sfBuiltin in M.Symbols[LSym].Flags then
              Result.Role := scrConst   // True, False, MaxInt
            else if M.Symbols[LSym].TypeNode <> NIL_NODE then
              LDef := M.Symbols[LSym].TypeNode   // a typed constant: a value
            else if IsResourceStringName(T, M.Symbols[LSym].DeclNode) then
            begin
              // A string value, not a constant (3.2.3).
              Result.Cat := tcString;
              Result.RunTime := True;
              Exit;
            end
            else
            begin
              Result.Role := scrConst;
              LDecl := M.Symbols[LSym].DeclNode;
              if (LDecl <> NIL_NODE) and (T.Nodes[LDecl].Parent <> NIL_NODE) and
                 (Kind(T.Nodes[LDecl].Parent) = nkConstDecl) then
              begin
                LInit := Sib(LDecl);
                Result.Typed := MayBeTypedConst(T, LInit) and
                  (ConstExprKind(T, LInit, ADepth + 1, ConstFacts()) =
                   sckTyped);
                if LType = NIL_SYM then
                begin
                  // The type of the value it names.
                  var LV := ConstFacts()(LInit, ADepth + 1);
                  Result.Cat := LV.Cat;
                  Result.RunTime := LV.RunTime;
                  Exit;
                end;
              end;
            end;
          skType, skBuiltinType:
            begin
              Result.Role := scrType;
              LType := LSym;
            end;
          skRoutine:
            if sfBuiltin in M.Symbols[LSym].Flags then
            begin
              Result.Role := scrIntrinsic;
              Result.Intrinsic := M.Symbols[LSym].NameLower;
            end
            else
              Result.Role := scrOther;
          skVar, skParam, skField, skProperty:
            LDef := M.Symbols[LSym].TypeNode;
        else
          Result.Role := scrOther;
        end;
      if (LDef <> NIL_NODE) and (Kind(LDef) in [nkArrayType, nkStringType]) then
      begin
        // An inline array: static with an index, else dynamic - or an open
        // array, a parameter's. An inline `string[N]` is a short string.
        if Kind(LDef) = nkStringType then
          Result.Cat := tcString
        else
        begin
          Result.Cat := tcArray;
          Result.StaticArray := (Child(LDef) <> NIL_NODE) and
            (Sib(Child(LDef)) <> NIL_NODE);
          Result.OpenArray := not Result.StaticArray and
            (M.Symbols[LSym].Kind = skParam);
          Result.RunTime := not Result.StaticArray and not Result.OpenArray;
        end;
        Exit;
      end;
      Result.Cat := CatOf(LType);
      // An integer type name's storage, or an integer value's type's: a
      // typed true constant does not adapt (FoldedIntValue).
      if Result.Cat = tcInteger then
      begin
        var LOp := OpFacts(LType, NIL_NODE);
        Result.Rank := LOp.Rank;
        Result.Unsigned := LOp.Unsigned;
      end
      else if Result.Cat = tcChar then
        Result.Rank := CharFactsWidth(OpFacts(LType, NIL_NODE));
      case Result.Cat of
        tcArray:
          begin
            LDef := ArrayDefOf(LType);
            if LDef <> NIL_NODE then
            begin
              Result.RunTime := IsDynArrayDef(LDef);
              Result.StaticArray := not Result.RunTime;
            end;
          end;
        tcString:
          begin
            // A long string, but ShortString or a `string[N]` type.
            LType := WeakAliasEnd(LType);
            LDef := NIL_NODE;
            if M.Symbols[LType].Kind = skType then
              LDef := TypeDefNode(LType);
            Result.RunTime := (LType <> SStr) and
              ((LDef = NIL_NODE) or (Kind(LDef) <> nkStringType));
          end;
      end;
    end;
end;

{ Is argument ANode a constant dcc folds (ConstExprKind) - Ord / Hi / Lo /
  Swap of one are Integer, 4.11.4: `Ord(High(Char))`, `Hi(SizeOf(T))`,
  `Swap(Byte(5))`, `Ord(N + 1)` as `Ord('A')`. A typed constant is a
  variable here. }
function TPasSemaTyper.IsConstArg(ANode: Integer): Boolean;
begin
  Result := ConstExprKind(T, ANode, 0, ConstFacts()) <> sckNone;
end;

{ Is ANode a constant a `[...]`'s element is ranked as against a dynamic
  array (CtorElemFit) - one dcc folds and reads by VALUE (ConstExprKind's
  sckValue): a literal, a true constant, an enumeration value, an operator
  or an intrinsic over constants (`N + 1`, `Low(Integer)`). A typecast,
  Default and Ptr are values of their type (sckTyped), exact as any value:
  `[Integer(5)]` takes TArray<Integer> over `array of const`. `nil` is
  sckTyped too, but no parameter type matches it exactly here, so `[nil]`
  is not exact for `array of Pointer` (dcc: it is; docs/coverage.md 6.3.1). }
function TPasSemaTyper.IsConstExpr(ANode: Integer): Boolean;
begin
  Result := ConstExprKind(T, ANode, 0, ConstFacts()) = sckValue;
end;

// What Ord and the Pred / Succ / Low / High integer rule read of argument
// ANode (NIL_NODE: a type) of type ASym - TSemaOrdFacts.
function TPasSemaTyper.OrdFacts(ANode, ASym: Integer): TSemaOrdFacts;
var
  LB: Integer;
begin
  Result := Default(TSemaOrdFacts);
  Result.Cat := CatOf(ASym);
  Result.IsConst := (ANode <> NIL_NODE) and IsConstArg(ANode);
  if Result.Cat = tcInteger then
    LB := StorageBase(ASym)
  else
    LB := WeakAliasEnd(ASym);
  if LB = NIL_SYM then
    Exit;
  if M.Symbols[LB].Kind = skBuiltinType then
  begin
    Result.Builtin := M.Symbols[LB].NameLower;
    Result.Rank := M.Symbols[LB].NumRank;
  end
  else if M.Symbols[LB].Kind = skType then
    Result.HasRange := OrdinalDefRange(T, TypeDefNode(LB), OrdNameValue(),
      Result.Lo, Result.Hi, ConstFacts());
end;

{ Pred / Succ / Low / High of an ordinal of type ASym (4.11.4): an integer
  by OrdStepAnswer; an enumeration, Char or Boolean keeps its type, a
  subrange of one is its base (`Pred(CS)` of a `'a'..'z'` is Char, of an
  `e1..e2` the enumeration - local/probe-b38). NIL_SYM for a non-ordinal. }
function TPasSemaTyper.OrdStep(ASym: Integer): Integer;
var
  LB, LDef, LLo, LBound: Integer;
begin
  Result := NIL_SYM;
  case CatOf(ASym) of
    tcInteger:
      Result := OpSym(OrdStepAnswer(OrdFacts(NIL_NODE, ASym)), ASym, NIL_SYM,
        False);
    tcEnum:
      begin
        Result := ASym;
        LB := WeakAliasEnd(ASym);
        if (LB = NIL_SYM) or (M.Symbols[LB].Kind <> skType) then
          Exit;
        LDef := TypeDefNode(LB);
        if (LDef = NIL_NODE) or (Kind(LDef) <> nkSubrange) then
          Exit;
        LLo := Child(LDef);
        if (LLo = NIL_NODE) or (Kind(LLo) <> nkIdent) then
          Exit;
        LBound := M.RefMap[LLo];
        if (LBound <> NIL_SYM) and
           (M.Symbols[LBound].Kind in [skEnumValue, skConst]) and
           (M.Symbols[LBound].TypeSym <> NIL_SYM) then
          Result := M.Symbols[LBound].TypeSym;
      end;
    tcChar:
      begin
        LB := WeakAliasEnd(ASym);
        if (LB <> NIL_SYM) and (M.Symbols[LB].Kind = skBuiltinType) then
          Result := LB
        else
          Result := Chr;
      end;
    tcBoolean:
      Result := ASym;
  end;
end;

{ The nkArrayType node type symbol ASym denotes, through plain aliases;
  NIL_NODE for anything else. An ANONYMOUS inline array (`A: array of T`) has
  no type symbol and so answers nothing here - the project level reads the
  declaration's own type node for those. }
function TPasSemaTyper.ArrayDefOf(ASym: Integer): Integer;
var
  LDepth, LDef: Integer;
begin
  Result := NIL_NODE;
  for LDepth := 1 to 8 do
  begin
    if (ASym = NIL_SYM) or (M.Symbols[ASym].Kind <> skType) then
      Exit;
    LDef := TypeDefNode(ASym);
    if LDef = NIL_NODE then
      Exit;
    case Kind(LDef) of
      nkArrayType:
        Exit(LDef);
      nkIdent:
        ASym := M.RefMap[LDef];   // alias link - follow it
    else
      Exit;
    end;
  end;
end;

function TPasSemaTyper.IsPointerSym(ASym: Integer): Boolean;
var
  LB, LDef, LDepth: Integer;
begin
  Result := False;
  if ASym = NIL_SYM then
    Exit;
  // Through weak aliases and distinct copies (`type Pointer`; n7 gate).
  LB := WeakAliasEnd(ASym);
  for LDepth := 1 to 8 do
  begin
    if (LB = NIL_SYM) or (M.Symbols[LB].Kind <> skType) then
      Break;
    LDef := TypeDefNode(LB);
    if (LDef = NIL_NODE) or not (Kind(LDef) in [nkIdent, nkMember]) then
      Break;
    LB := WeakAliasEnd(Head(LDef));
  end;
  if LB = NIL_SYM then
    Exit;
  LB := PasBuiltinCanonSym(M, LB, FPlatform);
  Result := (LB <> NIL_SYM) and (M.Symbols[LB].Kind = skBuiltinType) and
    (M.Symbols[LB].NameLower = 'pointer');
end;

{ The shape of the array type ASym of this unit (ArrayArgFit): a dynamic
  array, a static one (a static array of a character type - ACharArr - is a
  string too), or neither when it is not read here. }
procedure TPasSemaTyper.ArrayShapeSym(ASym: Integer; out ADyn, AStatic,
  ACharArr: Boolean);
var
  LDef, LElem: Integer;
begin
  ADyn := False;
  AStatic := False;
  ACharArr := False;
  LDef := ArrayDefOf(ASym);
  if (LDef = NIL_NODE) or (T.Nodes[LDef].Aux = 1) then
    Exit;
  ADyn := IsDynArrayDef(LDef);
  AStatic := not ADyn;
  if AStatic then
  begin
    LElem := ElemTypeSym(PasArrayElemNode(T, LDef));
    ACharArr := (LElem <> NIL_SYM) and (CatOf(LElem) = tcChar);
  end;
end;

// `array of T` (no index child, not `array of const`) - the shape whose Length
// and High are NativeInt rather than Integer.
function TPasSemaTyper.IsDynArrayDef(ADef: Integer): Boolean;
var
  LFirst: Integer;
begin
  LFirst := Child(ADef);
  Result := (LFirst <> NIL_NODE) and (Sib(LFirst) = NIL_NODE) and
    (T.Nodes[ADef].Aux <> 1);
end;

{ The type of a STATIC array's bounds (its first index dimension, the one
  Low/High read): an explicit `lo..hi` by the category of its low bound - an
  integer literal is Integer, a character literal Char, True/False Boolean, an
  enum member its enum; a NAMED index type by the ordinal rule (`array[Word]`
  bounds are Integer, `array[TEnum]` bounds are TEnum). NIL_SYM when the bound
  cannot be read. }
function TPasSemaTyper.ArrayBoundType(ADef: Integer): Integer;
var
  LIdx, LLo, LSym: Integer;
begin
  Result := NIL_SYM;
  LIdx := Child(ADef);
  if (LIdx = NIL_NODE) or (Sib(LIdx) = NIL_NODE) then
    Exit;   // dynamic array - the caller has its own answer
  case Kind(LIdx) of
    nkSubrange:
      begin
        LLo := Child(LIdx);
        case CatOfSubrangeBound(LLo) of
          tcInteger: Exit(Int);
          tcChar: Exit(Chr);
          tcBoolean: Exit(Bool);
        end;
        // `eA..eC` - an enum member's type, which is the bound type itself;
        // only an integer one widens (ArrayBoundTypeX's rule; `High(A)` of
        // an `array[eA..eC]` is TE, dcc64 - audit A4-16). A signed literal
        // was categorized above, so what is left is a bare name.
        if (LLo <> NIL_NODE) and (Kind(LLo) = nkIdent) then
        begin
          LSym := M.RefMap[LLo];
          if (LSym <> NIL_SYM) and
             (M.Symbols[LSym].Kind in [skConst, skEnumValue]) and
             (M.Symbols[LSym].TypeSym <> NIL_SYM) then
          begin
            LSym := M.Symbols[LSym].TypeSym;
            case CatOf(LSym) of
              tcInteger: Exit(WidenOrdinal(LSym));
              tcEnum, tcChar, tcBoolean: Exit(LSym);
            end;
          end;
        end;
      end;
    nkIdent:
      begin
        LSym := M.RefMap[LIdx];
        if (LSym <> NIL_SYM) and
           (M.Symbols[LSym].Kind in [skType, skBuiltinType]) then
          Exit(OrdStep(LSym));
      end;
  end;
end;

{ The result type of a call to the seeded intrinsic AHead (4.11), by the shape
  PasTree.Sema.Builtins documents for its name. Argument types are this
  typer's own ExprType - a type-name argument (`Low(TEnum)`, `Default(TRec)`,
  `SizeOf(TRec)`) reads as that type through TypeOfIdent's cast rule, which
  is exactly what the type-argument intrinsics want. NIL_SYM wherever a rule
  needs something this unit cannot see (a cross-unit array type, System's
  TTypeKind, a Variant operand of Abs). }
function TPasSemaTyper.IntrinsicResult(ACall, AHead: Integer): Integer;
var
  LShape: TPasIntrinsicResult;
  LArg, LA, LAC, LDef, LCur: Integer;
  LSame: Boolean;
  LFacts, LNextF: TSemaOpFacts;
begin
  Result := NIL_SYM;
  LShape := PasIntrinsicResult(M.Symbols[AHead].NameLower);
  if LShape = irNone then
    Exit;
  // The first argument, if any - a bare `Pi` is an nkIdent with no children.
  LArg := NIL_NODE;
  if (Kind(ACall) = nkCall) and (Child(ACall) <> NIL_NODE) then
    LArg := CallFirstArg(T, ACall);
  LA := NIL_SYM;
  if (LArg <> NIL_NODE) and PasIntrinsicReadsArgs(LShape) then
    LA := M.ExprType[LArg];
  // The builtin an alias argument names - the rules below compare that
  // (`Sqr(X)` of a `TMy = Int64` is Int64, audit A4-14 / D2-08).
  LAC := WeakAliasEnd(LA);
  // A VALUE-taking intrinsic whose argument resolved to a TYPE NAME is the
  // same mis-binding CheckAssign withholds judgement on: a member named
  // `Word` (`Copy(Word, 1, I)` in a spell checker, where Word is a string
  // property) reads as the builtin type here because the member is inherited
  // and cross-unit. Only Low/High/Default/SizeOf/TypeInfo take a type; for
  // the others a type argument means "do not know", never "an integer".
  if (LA <> NIL_SYM) and IsTypeNameOperand(LArg) and
     (LShape in [irLength, irAbs, irSqr, irOrdinal, irSwap, irOrd,
       irFirstArg, irConcat]) then
    Exit;
  case LShape of
    irInteger:  Result := Int;
    irString:   Result := Str;
    irHiLo:
      if (LArg <> NIL_NODE) and IsConstArg(LArg) then
        Result := Int
      else
        Result := Wrd;
    irOrd:
      if (LArg <> NIL_NODE) and IsConstArg(LArg) then
        Result := Int
      else if CatOf(LA) in [tcInteger, tcChar, tcBoolean, tcEnum] then
        Result := OpSym(OrdAnswer(OrdFacts(LArg, LA)), LA, NIL_SYM, False);
    irInt64:    Result := I64;
    irBoolean:  Result := Bool;
    irChar:     Result := Chr;
    irExtended: Result := Ext;
    irPointer:  Result := Ptr;
    irTypeKind: Result := NIL_SYM;   // System.TTypeKind - project level only
    irLength:
      begin
        Result := Int;
        LDef := ArrayDefOf(LA);
        if (LDef <> NIL_NODE) and IsDynArrayDef(LDef) then
          Result := NInt;
      end;
    irAbs:
      case CatOf(LA) of
        tcVariant: Result := Ext;
        tcInteger: Result := WidenOrdinal(LA);
        tcFloat:
          if FIs64 and ((LAC = Cur) or (LAC = Comp)) then
            Result := LAC
          else
            Result := Ext;
      end;
    irSqr:
      case CatOf(LA) of
        tcInteger:
          if (LAC <> NIL_SYM) and (M.Symbols[LAC].Kind = skBuiltinType) and
             ((RankOf(LAC) = 4) or (LAC = Card) or (LAC = LWord) or
              (LAC = NInt) or (LAC = NUInt)) then
            Result := LAC
          else
            Result := Int;
        tcFloat, tcVariant: Result := Ext;
      end;
    irOrdinal:
      Result := OrdStep(LA);
    irBounds:
      case CatOf(LA) of
        tcInteger, tcEnum, tcChar, tcBoolean: Result := OrdStep(LA);
        tcString: Result := Int;
        tcArray:
          begin
            LDef := ArrayDefOf(LA);
            if LDef = NIL_NODE then
              Exit;
            if IsDynArrayDef(LDef) then
            begin
              if M.Symbols[AHead].NameLower = 'high' then
                Result := NInt
              else
                Result := Int;
            end
            else
              Result := ArrayBoundType(LDef);
          end;
      end;
    irSwap:
      if (CatOf(LA) = tcInteger) and IsConstArg(LArg) then
        Result := Int
      else if (CatOf(LA) = tcInteger) and (LAC <> NIL_SYM) and
         (M.Symbols[LAC].Kind = skBuiltinType) and (RankOf(LAC) = 1) then
        Result := SmInt   // `Swap(B)` of a Byte or ShortInt (local/probe-b38)
      else if (CatOf(LA) = tcInteger) and (LAC <> NIL_SYM) and
         (M.Symbols[LAC].Kind = skBuiltinType) and (RankOf(LAC) in [2, 3]) and
         (LAC <> NInt) and (LAC <> NUInt) then
        Result := LAC
      else if CatOf(LA) = tcInteger then
        Result := Int;
    irFirstArg:
      // A static array is no value of its type to Copy - a string when its
      // element is a character, E2008 otherwise (8.1.1): the project types
      // it (IntrinsicResultX), this unit says nothing.
      if (CatOf(LA) in [tcString, tcArray, tcInteger, tcPointer]) and
         not ((CatOf(LA) = tcArray) and (ArrayDefOf(LA) <> NIL_NODE) and
              not IsDynArrayDef(ArrayDefOf(LA))) then
        Result := LA;
    irConcat:
      begin
        if LA = NIL_SYM then
          Exit;
        if CatOf(LA) = tcArray then
        begin
          // One array type throughout.
          LSame := True;
          LCur := Sib(LArg);
          while LCur <> NIL_NODE do
          begin
            if M.ExprType[LCur] <> LA then
              LSame := False;
            LCur := Sib(LCur);
          end;
          if LSame then
            Result := LA;
          Exit;
        end;
        // Text: `+` folded left to right (TextJoinAnswer; audit A3-34:
        // Concat(A, 'x') is AnsiString, Concat(WS, A) WideString).
        LFacts := OpFacts(LA, LArg);
        if not (LFacts.Cat in [tcString, tcChar]) then
          Exit;
        Result := WeakAliasEnd(LA);
        if LFacts.Text in [stkLit, stkCharLit] then
          Result := Str;
        LCur := Sib(LArg);
        while LCur <> NIL_NODE do
        begin
          LNextF := OpFacts(M.ExprType[LCur], LCur);
          Result := OpSym(TextJoinAnswer(LFacts, LNextF,
            not (LFacts.Text in [stkLit, stkCharLit]) and
            not (LNextF.Text in [stkLit, stkCharLit]) and
            (Result = WeakAliasEnd(M.ExprType[LCur]))), Result,
            M.ExprType[LCur], False);
          if Result = NIL_SYM then
            Exit;
          LFacts := OpFacts(Result, NIL_NODE);
          LCur := Sib(LCur);
        end;
      end;
    irDefault:
      begin
        if (LA = NIL_SYM) or
           not (M.Symbols[LA].Kind in [skType, skBuiltinType]) then
          Exit;   // not a type argument, or a generic parameter
        case CatOf(LA) of
          tcClass, tcInterface, tcPointer, tcProc, tcClassOf:
            Result := Ptr;
          tcArray:
            begin
              LDef := ArrayDefOf(LA);
              if LDef = NIL_NODE then
                Exit;
              if IsDynArrayDef(LDef) then
                Result := Ptr
              else
                Result := LA;
            end;
          tcUnknown:
            Result := NIL_SYM;
        else
          Result := LA;
        end;
      end;
  end;
end;

// The member nkMember N names: its intra-unit binding, else the name looked
// up in the member scope of its base's type. NIL_SYM when neither is known.
function TPasSemaTyper.MemberSym(N: Integer): Integer;
var
  LName, LBaseTy, LScope: Integer;
begin
  Result := NIL_SYM;
  LName := Sib(Child(N));
  if LName = NIL_NODE then
    Exit;
  Result := M.RefMap[LName];                 // resolved intra-unit member?
  if Result <> NIL_SYM then
    Exit;
  LBaseTy := M.ExprType[Child(N)];
  if LBaseTy = NIL_SYM then
    Exit;
  // NodeNameLower, not LowerCase(Txt()): member keys are PasNameKey-
  // normalized (leading '&' stripped), so the LowerCase form could never
  // find an escaped member like X.&End - and it allocated twice.
  var LKey := PasNodeKey(T, LName);
  // The type's own members, then its ancestors' as far as this unit
  // declares them (HeritageHop): `Obj.Prop` of a property a same-unit
  // ancestor declares is that property (11.x inheritance).
  for var LDepth := 0 to 31 do
  begin
    LScope := M.Symbols[LBaseTy].MemberScope;
    if LScope <> NIL_SCOPE then
    begin
      Result := M.FindLocal(LScope, LKey);
      if Result <> NIL_SYM then
        Exit;
    end;
    if HeritageHop(WeakAliasEnd(LBaseTy), LBaseTy) <> 1 then
      Exit(NIL_SYM);
  end;
  Result := NIL_SYM;
end;

function TPasSemaTyper.MemberResult(N: Integer): Integer;
var
  LMem: Integer;
begin
  Result := NIL_SYM;
  LMem := MemberSym(N);
  if LMem <> NIL_SYM then
    Result := M.Symbols[LMem].TypeSym;
end;

procedure TPasSemaTyper.Diag(const ACode, AMsg: string; ANode: Integer);
var
  LVis: TPasVisibleToken;
  LFile, LLine, LCol, LTok: Integer;
begin
  // Inside a `with` whose target type could not be resolved intra-unit, a
  // name's binding - and therefore its TYPE - is only a guess: a cross-unit
  // member of the target outranks it and the project's with pass may rebind
  // it (see TPasSemaModel.WithUnopened). Type-checking a guess produces
  // confident nonsense, e.g. E2010 'Double' vs 'string' where the real member
  // is a string, so withhold every diagnostic over such a node instead.
  //
  // Withheld, not dropped: once the project's with pass has committed the
  // real bindings, RecheckWithBodies re-types exactly these bodies with the
  // suppression off, so a GENUINE error there is still reported - later, and
  // against the right binding.
  if not FRecheck and M.InUnopenedWithBody(ANode) then
    Exit;
  // The same for a name of a method body Phase 1 bound PAST the method's
  // type (TPasSemaModel.BoundPastStruct): an inherited member of that name,
  // which the project's inherited pass may find, outranks it - `Padding :=
  // 'inner'` in a nested class's method read an outer Integer field where
  // the ancestor's string field was meant (F40). The whole expression is
  // withheld and re-typed once the pass has committed.
  if FPastWithhold and not FRecheck then
  begin
    var LRoot := ExprRoot(ANode);
    if HoldsPastStructName(LRoot) then
    begin
      var LSeen := False;
      for var LHeld in M.PastStructRecheck do
        if LHeld = LRoot then
        begin
          LSeen := True;
          Break;
        end;
      if not LSeen then
        M.PastStructRecheck := M.PastStructRecheck + [LRoot];
      Exit;
    end;
  end;
  LFile := 0; LLine := 0; LCol := 0;
  LTok := T.Nodes[ANode].FirstToken;
  if (LTok >= 0) and (LTok <= High(T.Source.Visible)) then
  begin
    LVis := T.Source.Visible[LTok];
    LFile := LVis.FileId;
    T.Source.Files[LVis.FileId].OffsetToLineCol(
      T.Source.Files[LVis.FileId].Tokens[LVis.TokenIndex].Start, LLine, LCol);
  end;
  M.AddDiag(MakeDiag(ACode, AMsg, ANode, LFile, LLine, LCol));
end;

// The node a recheck re-types for a diagnostic at N: the outermost
// expression N belongs to, or the assignment / expression statement holding
// it - TypeNode over that runs every check the walk ran over N.
function TPasSemaTyper.ExprRoot(N: Integer): Integer;
var
  LParent: Integer;
begin
  Result := N;
  while True do
  begin
    LParent := T.Nodes[Result].Parent;
    if LParent = NIL_NODE then
      Exit;
    case Kind(LParent) of
      nkIdent..nkInherited:
        Result := LParent;
      nkAssign, nkExprStmt:
        Exit(LParent);
    else
      Exit;
    end;
  end;
end;

// True when an identifier under ARoot is TPasSemaModel.BoundPastStruct.
// Asked only for a diagnostic about to be emitted - rare by construction.
function TPasSemaTyper.HoldsPastStructName(ARoot: Integer): Boolean;
var
  LStack: TArray<Integer>;
  LTop, LNode, LChild: Integer;
begin
  Result := False;
  SetLength(LStack, 16);
  LStack[0] := ARoot;
  LTop := 1;
  while LTop > 0 do
  begin
    Dec(LTop);
    LNode := LStack[LTop];
    if (Kind(LNode) = nkIdent) and M.BoundPastStruct(LNode) then
      Exit(True);
    LChild := Child(LNode);
    while LChild <> NIL_NODE do
    begin
      if LTop > High(LStack) then
        SetLength(LStack, 2 * Length(LStack));
      LStack[LTop] := LChild;
      Inc(LTop);
      LChild := Sib(LChild);
    end;
  end;
end;

function TPasSemaTyper.Assignable(ADst, ASrc: Integer): Boolean;
begin
  Result := FConv.Conv(UX(ADst), UX(ASrc)) <> TSemaConv.scNone;
end;

// True when N is a bare designator that resolved to a TYPE rather than to a
// value. Deliberately narrow: only an nkIdent bound straight to a type symbol,
// so a genuine cast (`Byte(I)`, an nkCall) is untouched.
function TPasSemaTyper.IsTypeNameOperand(N: Integer): Boolean;
var
  LSym: Integer;
begin
  Result := False;
  if Kind(N) <> nkIdent then
    Exit;
  LSym := M.RefMap[N];
  Result := (LSym <> NIL_SYM) and
    (M.Symbols[LSym].Kind in [skType, skBuiltinType]);
end;

procedure TPasSemaTyper.CheckAssign(N: Integer);
var
  LDst, LSrc, LDstT, LSrcT: Integer;
  LAddrRejected: Boolean;

  { `@X` under $T+ at the `@` (an AnonTypeSyms entry) for a pointer
    target that refuses it - the argument's rule (AddrArgFit), as the
    project's AssignConvX: typed Pointer here, it goes to the typed pointers
    of X's type and to Pointer, `@` of a routine to Pointer alone (4.8). }
  function AddrRejected: Boolean;
  var
    LCore, LOpd, LRank: Integer;
  begin
    Result := False;
    LCore := PeelParens(T, LSrc);
    if (LCore = NIL_NODE) or not IsAddrOfExpr(T, LCore, LOpd) or
       (LOpd = NIL_NODE) or not M.AnonTypeSyms.ContainsKey(LCore) or
       (CatOf(WeakAliasEnd(LDstT)) <> tcPointer) then
      Exit;
    Result := FConv.AddrArgFit(FConv.Canon(UX(LDstT)), UX(M.IntraType(LOpd)),
      (Kind(LOpd) in [nkIdent, nkMember]) and (Head(LOpd) <> NIL_SYM) and
      (M.Symbols[Head(LOpd)].Kind = skRoutine), LRank) = -1;
  end;

  { The rules a VALUE has and its type does not - the project's AssignConvX
    over this unit's bindings: no verdict for a type name, `@X`, a `[...]`,
    an inline `if`, `Self`, a procedure named, a function's own name as a
    procedural target, a procedural value where none is wanted (it is
    called), a function named for a procedural target, a string or
    character constant for a character, a pointer or an array, an integer
    constant for a pointer, two pointers under $T+ at the statement. }
  function ValueWithheld: Boolean;
  var
    LCore, LOpd, LSym: Integer;
    LKind: TPasNodeKind;
    D, S: TSemaTypeCat;
    LRoutine: Boolean;
  begin
    Result := True;
    LCore := PeelParens(T, LSrc);
    if LCore = NIL_NODE then
      Exit;
    LKind := Kind(LCore);
    if LKind in [nkSetCtor, nkInlineIf] then
      Exit;
    if IsAddrOfExpr(T, LCore, LOpd) then
      Exit;
    LRoutine := False;
    if LKind in [nkIdent, nkMember, nkTypeArgs] then
    begin
      LSym := Head(LCore);
      if (LSym <> NIL_SYM) and
         (M.Symbols[LSym].Kind in [skType, skBuiltinType]) then
        Exit;
      if (LKind = nkIdent) and T.NodeTextEquals(LCore, 'Self') then
        Exit;
      LRoutine := (LSym <> NIL_SYM) and (M.Symbols[LSym].Kind = skRoutine);
      if LRoutine and (M.Symbols[LSym].TypeNode = NIL_NODE) then
        Exit;
    end;
    D := CatOf(WeakAliasEnd(LDstT));
    S := CatOf(WeakAliasEnd(LSrcT));
    LOpd := PeelParens(T, LDst);
    if (LOpd <> NIL_NODE) and (Kind(LOpd) in [nkIdent, nkMember]) and
       (Head(LOpd) <> NIL_SYM) and (M.Symbols[Head(LOpd)].Kind = skRoutine) and
       (D = tcProc) then
      Exit;
    if (S = tcProc) and (D <> tcProc) then
      Exit;
    if (D = tcProc) and (S <> tcProc) and LRoutine then
      Exit;
    if (S in [tcChar, tcString]) and (D in [tcChar, tcPointer, tcArray]) or
       (S = tcInteger) and (D = tcPointer) then
      case LKind of
        nkIdent, nkMember:
          if (Head(LCore) = NIL_SYM) or
             (M.Symbols[Head(LCore)].Kind = skConst) then
            Exit;
        nkCall:
          if IsConstArg(LCore) then
            Exit;
      else
        Exit;
      end;
    if (D = tcPointer) and (S = tcPointer) and
       (Length(T.Source.SwitchEvents) > 0) and
       T.Source.SwitchAt(T.Nodes[N].FirstToken, optT) and
       (FConv.TypedPointersMeet(UX(LDstT), UX(LSrcT), True) <> -1) then
      Exit;
    Result := False;
  end;

  { A side typed too loosely to judge - the project's Unreliable: a type
    mentioning a generic parameter, a value an overload choice typed (a
    call of a routine declared `overload`, chained or an override), an
    index over a typed pointer ($POINTERMATH), a type declared below the
    statement. }
  function Unreliable(ANode, AType: Integer): Boolean;
  var
    LCore, LHead, LSym: Integer;
  begin
    if FConv.Open(UX(AType)) then
      Exit(True);
    LCore := PeelParens(T, ANode);
    if LCore = NIL_NODE then
      Exit(True);
    LHead := LCore;
    if Kind(LHead) = nkCall then
      LHead := Child(LHead);
    if (LHead <> NIL_NODE) and (Kind(LHead) in [nkIdent, nkMember, nkTypeArgs]) then
    begin
      LSym := Head(LHead);
      if (LSym <> NIL_SYM) and (M.Symbols[LSym].Kind = skRoutine) and
         ((M.Symbols[LSym].Flags * [sfOverload, sfOverloadDirective,
            sfOverrideDirective] <> []) or
          (M.Symbols[LSym].NextOverload <> NIL_SYM)) then
        Exit(True);
    end;
    if (Kind(LCore) = nkIndex) and (Child(LCore) <> NIL_NODE) and
       (M.ExprType[Child(LCore)] <> NIL_SYM) and
       (CatOf(WeakAliasEnd(M.ExprType[Child(LCore)])) = tcPointer) then
      Exit(True);
    Result := M.DeclaredAfter(AType, T.Nodes[N].FirstToken);
  end;

begin
  // A project decides E2010 at an assignment in its cross pass, on the
  // closure's types and the one conversion test (TPasSemaProject's
  // CheckAssignsX over XConvX); this rule stays the one-unit analysis's.
  if M.ProjectAssign then
    Exit;
  LDst := Child(N);
  if LDst = NIL_NODE then
    Exit;
  LSrc := Sib(LDst);
  if LSrc = NIL_NODE then
    Exit;
  LDstT := M.ExprType[LDst];
  LSrcT := M.ExprType[LSrc];
  if (LDstT = NIL_SYM) or (LSrcT = NIL_SYM) then
    Exit;
  // A string literal is char-compatible (C := 'x'); don't flag it - nor one
  // in parentheses, nor an inline `if` whose branches are each such a
  // literal or a Char (`if B then 'a' else Ch`): the node takes the
  // then-branch's `string` (audit A4-10, probe-b32 P1). Lenient on purpose:
  // `C := 'abc'` passes too.
  if (CatOf(LDstT) = tcChar) and CharCompatibleSource(LSrc) then
    Exit;
  // An operand that resolved to a TYPE NAME is a mis-binding, not a type
  // mismatch, so this is the wrong diagnostic for it and the numbers say so:
  // dcc has its own errors for a type used as a value. It happens when a
  // MEMBER shadows a builtin type name - a class with `property Word: string`
  // makes bare `Word` in a descendant's method mean the property (dcc-verified),
  // but Phase 1 sees only the seeded type, because the member is INHERITED and
  // cross-unit and only the project's later pass can reach it. That pass cannot
  // unsay a diagnostic this one already emitted, so the judgement has to be
  // withheld here. 12 false E2010 on one real code base, all of them a member
  // named `Word`.
  if IsTypeNameOperand(LDst) or IsTypeNameOperand(LSrc) then
    Exit;
  // A value the switches refuse though its type converts: `@X` under $T+,
  // an array for a pointer under $X- (spec 1.3.1).
  LAddrRejected := AddrRejected or
    ExtSyntaxArrayRejects(T, LSrc, CatOf(LDstT), CatOf(LSrcT));
  if (LAddrRejected or not Assignable(LDstT, LSrcT) and not ValueWithheld) and
     not Unreliable(LDst, LDstT) and not Unreliable(LSrc, LSrcT) then
  begin
    // dcc names the nil literal's type `Pointer`; the seed is `_nil`.
    var LSrcName := M.Symbols[LSrcT].Name;
    if (CatOf(LSrcT) = tcNil) or LAddrRejected then
      LSrcName := 'Pointer';
    Diag('E2010', Format(SE2010_IncompatibleTypes,
      [M.Symbols[LDstT].Name, LSrcName]), LSrc);
  end;
end;

function TPasSemaTyper.CharCompatibleSource(N: Integer): Boolean;
var
  LThen, LElse: Integer;
begin
  N := PeelParens(T, N);
  if N = NIL_NODE then
    Exit(False);
  case Kind(N) of
    nkStrLit, nkCaretChar:
      Result := True;
    nkInlineIf:
      begin
        LThen := Child(N);
        if LThen <> NIL_NODE then
          LThen := Sib(LThen);
        if LThen = NIL_NODE then
          Exit(False);
        LElse := Sib(LThen);
        Result := (LElse <> NIL_NODE) and CharCompatibleSource(LThen) and
          CharCompatibleSource(LElse);
      end;
  else
    Result := CatOf(M.ExprType[N]) = tcChar;
  end;
end;

function TPasSemaTyper.TypeNode(N: Integer): Integer;
var
  LChild, LNode: Integer;
  LKind: TPasNodeKind;
begin
  if N = NIL_NODE then
    Exit(NIL_SYM);
  LKind := Kind(N);
  LChild := Child(N);
  // An operator chain's left spine is as deep as the chain is long (audit
  // A1-01, see TPasSemaResolver.WalkOperatorChain): walked in a loop, the
  // operands recursively, each operator typed after its operands - the
  // order the recursion had.
  if (LKind = nkBinaryOp) and (LChild <> NIL_NODE) and
     (Kind(LChild) = nkBinaryOp) then
  begin
    LNode := N;
    while (Child(LNode) <> NIL_NODE) and (Kind(Child(LNode)) = nkBinaryOp) do
      LNode := Child(LNode);
    TypeNode(Child(LNode));
    repeat
      LChild := Child(LNode);
      if LChild <> NIL_NODE then
        LChild := Sib(LChild);
      while LChild <> NIL_NODE do
      begin
        TypeNode(LChild);
        LChild := Sib(LChild);
      end;
      Result := BinaryResult(LNode);
      M.ExprType[LNode] := Result;
      if LNode = N then
        Break;
      LNode := T.Nodes[LNode].Parent;
    until False;
    Exit;
  end;
  while LChild <> NIL_NODE do   // type children first (bottom-up)
  begin
    TypeNode(LChild);
    LChild := Sib(LChild);
  end;

  case LKind of
    nkIntLit:
      begin
        // By its value (3.1.3): `5000000000` is an Int64, not an Integer.
        Result := IntLitType(N, False);
        if Result = NIL_SYM then
          Result := Int;   // dcc's E2102; the category is all that is left
      end;
    nkRealLit: Result := Ext;
    nkStrLit: Result := Str;
    nkCaretChar: Result := Chr;
    nkNilLit: Result := Nul;
    nkIdent: Result := TypeOfIdent(N);
    nkParen: Result := M.ExprType[Child(N)];
    nkUnaryOp: Result := UnaryResult(N);
    nkBinaryOp: Result := BinaryResult(N);
    nkCall: Result := CallResult(N);
    nkMember: Result := MemberResult(N);
    nkTypeArgs: Result := M.ExprType[Child(N)];
    // The generic call or cast an nkAmbiguous may be (16.3.1): CallResult
    // reads its head as the callee and its tail as the one argument. Read as
    // comparisons it is several arguments and no one value.
    nkAmbiguous:
      if M.AmbigReadingOf(N) = arGeneric then
        Result := CallResult(N)
      else
        Result := NIL_SYM;
    nkInlineIf:
      Result := InlineIfResult(N);
  else
    Result := NIL_SYM;
  end;
  M.ExprType[N] := Result;

  if LKind = nkAssign then
    CheckAssign(N);
end;

{ The bodies of the model's WithUnopened statements, re-typed after the
  project's with pass has committed the bindings the intra-unit pass could only
  guess at (see TPasSemaModel.WithUnopened). Every diagnostic Diag withheld in
  the first pass over these bodies is decided here instead - a genuine
  `with C do Local := 'x'` (Local an Integer, not a member of anything) was
  simply never reported before this existed, in every with over a cross-unit
  or half-open target type.

  OUTERMOST bodies only: a with nested inside another unopened with's body is
  re-typed as part of the outer body's walk, and walking it again would emit
  its diagnostics twice. TypeNode's own bottom-up walk is what re-runs, so the
  checks that ride on it (CheckAssign) are what this recovers; the whole-tree
  sweeps (CheckConditionTypes, CheckOrdinalTypePositions, CheckSetCardinality)
  are not re-run - they would re-report everything OUTSIDE the bodies too.

  Then the expressions held for a name bound past a method's type
  (PastStructRecheck - see Diag), each with its own condition check. }
class procedure TPasSemaTyper.RecheckWithBodies(AModel: TPasSemaModel;
  APlatform: TPasPlatform; const AExtTypeOf: TSemaExtTypeFunc;
  const ATargetsTyped: TSemaWithTypedFunc);
var
  LT: TPasSemaTyper;
  LIdx, LWith, LBody, LRoot, LStmt, LCond, LNode: Integer;
  LAny: Boolean;

  // An expression inside another one held too (in an anonymous method's
  // body): typing the outer one types it, and twice would report twice.
  function HeldUnder(ANode: Integer): Boolean;
  var
    LUp: Integer;
  begin
    LUp := AModel.Tree.Nodes[ANode].Parent;
    while LUp <> NIL_NODE do
    begin
      for var LHeld in AModel.PastStructRecheck do
        if LHeld = LUp then
          Exit(True);
      LUp := AModel.Tree.Nodes[LUp].Parent;
    end;
    Result := False;
  end;

begin
  if (Length(AModel.WithUnopened) = 0) and
     (Length(AModel.PastStructRecheck) = 0) then
    Exit;
  LT := TPasSemaTyper.Create;
  try
    LT.M := AModel;
    LT.T := AModel.Tree;
    LT.FPlatform := APlatform;
    LT.FRecheck := True;
    LT.FExtTypeOf := AExtTypeOf;
    LT.Prepare;
    SetLength(LT.FSweepOnly, Length(AModel.Tree.Nodes));
    LAny := False;
    for LIdx := 0 to High(AModel.WithUnopened) do
    begin
      LWith := AModel.WithUnopened[LIdx];
      if (LWith < 0) or (LWith > High(AModel.Tree.Nodes)) or
         AModel.InUnopenedWithBody(LWith) then
        Continue;
      // A target the project's with pass could not type either committed
      // nothing: the body's bindings are still Phase 1's guesses, and the
      // diagnostics over them stay withheld (audit B4-23).
      if Assigned(ATargetsTyped) and not ATargetsTyped(LWith) then
        Continue;
      LBody := AModel.Tree.WithBody(LWith);
      if LBody = NIL_NODE then
        Continue;
      LT.TypeNode(LBody);
      // The body's nodes, for the sweeps below.
      LNode := LBody;
      while LNode <> NIL_NODE do
      begin
        LT.FSweepOnly[LNode] := True;
        LAny := True;
        if AModel.Tree.Nodes[LNode].FirstChild <> NIL_NODE then
          LNode := AModel.Tree.Nodes[LNode].FirstChild
        else
        begin
          while (LNode <> LBody) and
                (AModel.Tree.Nodes[LNode].NextSibling = NIL_NODE) do
            LNode := AModel.Tree.Nodes[LNode].Parent;
          if LNode = LBody then
            Break;
          LNode := AModel.Tree.Nodes[LNode].NextSibling;
        end;
      end;
    end;
    // The whole-tree sweeps and the for-counter check, over the rechecked
    // bodies only: what Diag withheld there in the first pass - E2012,
    // E2001, E2032, E2028 (audit E4-03) and the resolver's E2081 (B4-13) -
    // is decided against the committed bindings, once.
    if LAny then
    begin
      LT.CheckOrdinalTypePositions;
      LT.CheckSetCardinality;
      LT.CheckConditionTypes;
      LT.CheckCountersIn;
    end;
    LT.FSweepOnly := nil;
    // The expressions Diag withheld over a name bound past a method's type
    // (PastStructRecheck), now typed against what the inherited pass
    // committed; a condition gets its condition check again too. One inside
    // an unopened with body was never withheld for this - the with rule
    // came first - and is re-typed with that body above.
    for LIdx := 0 to High(AModel.PastStructRecheck) do
    begin
      LRoot := AModel.PastStructRecheck[LIdx];
      if (LRoot < 0) or (LRoot > High(AModel.Tree.Nodes)) or
         HeldUnder(LRoot) then
        Continue;
      LT.TypeNode(LRoot);
      LStmt := AModel.Tree.Nodes[LRoot].Parent;
      if LStmt = NIL_NODE then
        Continue;
      LCond := NIL_NODE;
      case AModel.Tree.Nodes[LStmt].Kind of
        nkIfStmt, nkWhileStmt, nkCaseStmt:
          LCond := AModel.Tree.Nodes[LStmt].FirstChild;
        nkRepeatStmt:
          if AModel.Tree.Nodes[LStmt].FirstChild <> NIL_NODE then
            LCond := AModel.Tree.Nodes[
              AModel.Tree.Nodes[LStmt].FirstChild].NextSibling;
      end;
      if LCond = LRoot then
        LT.CheckCondition(LStmt);
    end;
  finally
    LT.Free;
  end;
end;

// The kind a whole-tree sweep sees at AIdx: nkMissing - a kind no sweep
// handles - for a node outside a recheck's set.
function TPasSemaTyper.SweepKind(AIdx: Integer): TPasNodeKind;
begin
  if (FSweepOnly <> nil) and not FSweepOnly[AIdx] then
    Result := nkMissing
  else
    Result := Kind(AIdx);
end;

{ E2081 in a rechecked with body: a write to an enclosing for loop's counter
  (PasCounterWrites - the resolver's shapes), judged on the committed
  binding. The resolver's
  CheckForCounters leaves these nodes to the recheck - Phase 1 bound `Tag` in
  `for Tag := ... do with C do Tag := 7` to the counter where the target's
  inherited member is meant (audit B4-13). }
procedure TPasSemaTyper.CheckCountersIn;

  // One written name: E2081 when an enclosing loop's body holds it and that
  // loop's counter is the name's symbol.
  procedure Judge(ATarget: Integer);
  var
    LSym, LUp, LFrom, LFirst, LBody, LCounter: Integer;
  begin
    LSym := M.RefMap[ATarget];
    if LSym = NIL_SYM then
      Exit;
    LFrom := ATarget;
    LUp := T.Nodes[ATarget].Parent;
    while LUp <> NIL_NODE do
    begin
      if Kind(LUp) in [nkForStmt, nkForInStmt] then
      begin
        LBody := Child(LUp);
        while (LBody <> NIL_NODE) and (Sib(LBody) <> NIL_NODE) do
          LBody := Sib(LBody);
        LFirst := Child(LUp);
        LCounter := NIL_SYM;
        if (LFirst <> NIL_NODE) and (Kind(LFirst) = nkInlineVar) and
           (Child(LFirst) <> NIL_NODE) then
          LCounter := M.RefMap[Child(LFirst)]
        else if (LFirst <> NIL_NODE) and (Kind(LFirst) = nkIdent) then
          LCounter := M.RefMap[LFirst];
        if (LFrom = LBody) and (LCounter = LSym) then
        begin
          Diag('E2081', Format(SE2081_AssignToForLoopVar,
            [M.Symbols[LSym].Name]), ATarget);
          Break;
        end;
      end;
      LFrom := LUp;
      LUp := T.Nodes[LUp].Parent;
    end;
  end;

var
  LIdx, LTarget: Integer;
begin
  for LIdx := 0 to High(T.Nodes) do
    if FSweepOnly[LIdx] then
      for LTarget in PasCounterWrites(T, LIdx) do
        Judge(LTarget);
end;

// The builtin-symbol cache and the type categories - what both Run and
// RecheckWithBodies need before the first TypeNode.
procedure TPasSemaTyper.Prepare;
var
  LIdx: Integer;
begin
  Int := NIL_SYM; Ext := NIL_SYM; Str := NIL_SYM; Chr := NIL_SYM;
  Bool := NIL_SYM; Ptr := NIL_SYM; Nul := NIL_SYM;
  I64 := NIL_SYM; NInt := NIL_SYM; AStr := NIL_SYM; SStr := NIL_SYM;
  NUInt := NIL_SYM; Cur := NIL_SYM; WStr := NIL_SYM; Comp := NIL_SYM;
  Card := NIL_SYM; LWord := NIL_SYM; AChr := NIL_SYM; WChr := NIL_SYM;
  UStr := NIL_SYM; Byt := NIL_SYM; ShInt := NIL_SYM; Wrd := NIL_SYM;
  SmInt := NIL_SYM; U64 := NIL_SYM;
  FIs64 := PlatformInfo(FPlatform).Is64Bit;
  FWideExt := PlatformInfo(FPlatform).ExtendedBytes > 8;
  for LIdx := 0 to M.SymCount - 1 do
    if M.Symbols[LIdx].Kind = skBuiltinType then
      if M.Symbols[LIdx].NameLower = 'integer' then Int := LIdx
      else if M.Symbols[LIdx].NameLower = 'extended' then Ext := LIdx
      else if M.Symbols[LIdx].NameLower = 'string' then Str := LIdx
      else if M.Symbols[LIdx].NameLower = 'char' then Chr := LIdx
      else if M.Symbols[LIdx].NameLower = 'boolean' then Bool := LIdx
      else if M.Symbols[LIdx].NameLower = 'pointer' then Ptr := LIdx
      else if M.Symbols[LIdx].NameLower = '_nil' then Nul := LIdx
      else if M.Symbols[LIdx].NameLower = 'int64' then I64 := LIdx
      else if M.Symbols[LIdx].NameLower = 'nativeint' then NInt := LIdx
      else if M.Symbols[LIdx].NameLower = 'ansistring' then AStr := LIdx
      else if M.Symbols[LIdx].NameLower = 'shortstring' then SStr := LIdx
      else if M.Symbols[LIdx].NameLower = 'nativeuint' then NUInt := LIdx
      else if M.Symbols[LIdx].NameLower = 'currency' then Cur := LIdx
      else if M.Symbols[LIdx].NameLower = 'comp' then Comp := LIdx
      else if M.Symbols[LIdx].NameLower = 'cardinal' then Card := LIdx
      else if M.Symbols[LIdx].NameLower = 'longword' then LWord := LIdx
      else if M.Symbols[LIdx].NameLower = 'ansichar' then AChr := LIdx
      else if M.Symbols[LIdx].NameLower = 'widechar' then WChr := LIdx
      else if M.Symbols[LIdx].NameLower = 'unicodestring' then UStr := LIdx
      else if M.Symbols[LIdx].NameLower = 'byte' then Byt := LIdx
      else if M.Symbols[LIdx].NameLower = 'shortint' then ShInt := LIdx
      else if M.Symbols[LIdx].NameLower = 'word' then Wrd := LIdx
      else if M.Symbols[LIdx].NameLower = 'smallint' then SmInt := LIdx
      else if M.Symbols[LIdx].NameLower = 'uint64' then U64 := LIdx
      else if M.Symbols[LIdx].NameLower = 'widestring' then WStr := LIdx;

  CategorizeTypes;
  FConv.Free;
  FConv := TPasUnitConvView.Create(Self);
end;

destructor TPasSemaTyper.Destroy;
begin
  FConv.Free;
  inherited;
end;

procedure TPasSemaTyper.Run;
begin
  Prepare;
  CheckOrdinalTypePositions;   // needs CategorizeTypes - see its own header
  CheckSetCardinality;         // needs RefMap only - see its own header
  FPastWithhold := True;       // what RecheckWithBodies re-runs - see Diag
  TypeNode(0);
  CheckConditionTypes;         // needs ExprType - see its own header
  FPastWithhold := False;
end;

end.
