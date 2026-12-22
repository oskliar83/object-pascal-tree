unit PasTree.Sema.Diagnostics;

{
  PasTree semantics - diagnostic records and the (growing) EXXXX catalog.

  Codes and message wording mirror Delphi's compiler (and the DelphiAST
  reference, AST.Delphi.Errors.pas) so downstream tooling can match dcc output.
  The constants below are the catalog; which pass emits a code is found by
  its constant's references, not kept in a list here - one such list went
  stale (E2029, E2511, E2512 and the lexer's codes were emitted and missing).
  LexDiagText holds the lexer's codes, which have no constant.
}

interface

uses
  PasTree.Types,
  PasTree.Warnings;

type
  TSemaDiag = record
    Code: string;      // e.g. 'E2004'
    Msg: string;       // fully formatted, code-prefixed
    DeclNode: Integer; // CST node the diagnostic anchors to (-1 if none)
    FileId: Integer;   // index into TPasPreprocessed.FileNames
    Line: Integer;     // 1-based
    Col: Integer;      // 1-based
    // A second line for an editor, never part of dcc's wording (Msg stays
    // byte-for-byte dcc's, so tooling matching dcc output is unaffected):
    // why a conversion failed - an Explicit-only operator, operators that do
    // not chain, the conversions the record does declare (spec 9.3.1).
    // Empty for most diagnostics; a host shows it as related information.
    Note: string;
    // Error, warning or hint (spec 1.3.6). MakeDiag derives it from the
    // code's letter; a warning the project's settings raise to an error
    // ($WARN X ERROR, $WARNINGS ERROR, DCC_X=error) is made by MakeWarnDiag
    // and is svError, its Code and Msg reading E1000 as dcc prints them. The
    // PP* and WLEX rows are labelled by DiagSeverityLabel as before.
    Severity: TPasSeverity;
    // A routine-end row (W1035 - W1037, H2077, H2164, the `while` half of
    // H2135, H2443 / H2445), said where a body ends: what DccErrorCut drops
    // from a unit compiled after another's error (spec 1.3.6).
    EndRow: Boolean;
  end;

const
  // Delphi-matched message templates (single %s = identifier name).
  SE2003_UndeclaredIdentifier = 'E2003 Undeclared identifier: ''%s''';
  SE2004_IdentifierRedeclared = 'E2004 Identifier redeclared: ''%s''';
  SE2081_AssignToForLoopVar = 'E2081 Assignment to FOR-Loop variable ''%s''';
  // A forward class or interface left open at the end of its `type` section
  // (11 sec. 11.1.1): the name, qualified by the types around a nested one.
  SE2086_NotCompletelyDefined =
    'E2086 Type ''%s'' is not yet completely defined';
  // A record aggregate's label naming a member that is no field - a method,
  // a property, a constant (3 sec. 3.2.2).
  SE2461_NotAnInstanceField =
    'E2461 Identifier ''%s'' is not an instance field';
  // An attribute dcc drops (19 sec. 19.3.2): naming a declared non-type, the
  // name it found; an expression or an undeclared name, none.
  SW1074_UnknownCustomAttributeName = 'W1074 Unknown custom attribute: ''%s''';
  SW1074_UnknownCustomAttribute = 'W1074 Unknown custom attribute';
  // The string and character conversion warnings (spec 7.3.2), dcc's texts.
  SW1014_StringTruncated = 'W1014 String constant truncated to fit STRING[%d]';
  SW1044_SuspiciousTypecast = 'W1044 Suspicious typecast of %s to %s';
  SW1050_WideCharReduced = 'W1050 WideChar reduced to byte char in set ' +
    'expressions.  Consider using ''CharInSet'' function in ''SysUtils'' unit.';
  SW1057_ImplicitStringCast = 'W1057 Implicit string cast from ''%s'' to ''%s''';
  SW1058_ImplicitStringCastLoss = 'W1058 Implicit string cast with potential ' +
    'data loss from ''%s'' to ''%s''';
  SW1059_ExplicitStringCast = 'W1059 Explicit string cast from ''%s'' to ''%s''';
  SW1060_ExplicitStringCastLoss = 'W1060 Explicit string cast with potential ' +
    'data loss from ''%s'' to ''%s''';
  SW1061_NarrowingChar = 'W1061 Narrowing given WideChar constant (#$%.4X) ' +
    'to AnsiChar lost information';
  SW1062_NarrowingString = 'W1062 Narrowing given wide string constant lost ' +
    'information';
  SW1063_WideningChar = 'W1063 Widening given AnsiChar constant (#$%.2X) to ' +
    'WideChar lost information';
  SW1064_WideningString = 'W1064 Widening given AnsiString constant lost ' +
    'information';
  SW1068_ImmutableStrings = 'W1068 Modifying strings in place may not be ' +
    'supported in the future';
  // The integer sign and range warnings (spec 2.6.1, 4.2.1, 4.5, 5.3.2,
  // 10.1.2), dcc's texts.
  SW1012_ConstViolatesBounds =
    'W1012 Constant expression violates subrange bounds';
  SW1013_ZeroToNil = 'W1013 Constant 0 converted to NIL';
  SW1018_CaseLabelRange =
    'W1018 Case label outside of range of case expression';
  SW1021_ComparisonFalse = 'W1021 Comparison always evaluates to False';
  SW1022_ComparisonTrue = 'W1022 Comparison always evaluates to True';
  SW1023_ComparingSigned = 'W1023 Comparing signed and unsigned types - ' +
    'widened both operands';
  SW1024_CombiningSigned = 'W1024 Combining signed and unsigned types - ' +
    'widened both operands';
  SW1071_IntegerCastLoss = 'W1071 Implicit integer cast with potential data ' +
    'loss from ''%s'' to ''%s''';
  SW1072_ConversionLoss = 'W1072 Implicit conversion may lose significant ' +
    'digits from ''%s'' to ''%s''';
  SW1073_CombiningSigned64 = 'W1073 Combining signed type and unsigned ' +
    '64-bit type - treated as an unsigned type';
  // A use of a symbol declared with a hint directive, a `uses` entry naming
  // a unit whose heading carries one (2 sec. 2.5.2, 1 sec. 1.2.1). W1000 with
  // a `deprecated 'text'` ends in `: 'text'`.
  SW1000_SymbolDeprecated = 'W1000 Symbol ''%s'' is deprecated';
  SW1000_SymbolDeprecatedText = 'W1000 Symbol ''%s'' is deprecated: ''%s''';
  SW1001_SymbolLibrary = 'W1001 Symbol ''%s'' is specific to a library';
  SW1002_SymbolPlatform = 'W1002 Symbol ''%s'' is specific to a platform';
  SW1003_SymbolExperimental = 'W1003 Symbol ''%s'' is experimental';
  SW1004_UnitLibrary = 'W1004 Unit ''%s'' is specific to a library';
  SW1005_UnitPlatform = 'W1005 Unit ''%s'' is specific to a platform';
  SW1006_UnitDeprecated = 'W1006 Unit ''%s'' is deprecated';
  SW1007_UnitExperimental = 'W1007 Unit ''%s'' is experimental';
  // The declaration hints and warnings (spec 12.2.1, 12.2.3, 12.2.4, 13.1.1,
  // 13.2.1, 11.3.1, 16.2.1), dcc's own texts.
  SW1009_HidesMember = 'W1009 Redeclaration of ''%s'' hides a member in ' +
    'the base class';
  SW1010_HidesVirtual = 'W1010 Method ''%s'' hides virtual method of base ' +
    'type ''%s''';
  SW1020_ConstructingAbstract = 'W1020 Constructing instance of ''%s'' ' +
    'containing abstract method ''%s.%s''';
  SW1029_DuplicateCtorDtor = 'W1029 Duplicate %s ''%s'' with identical ' +
    'parameters will be inaccessible from C++';
  SW1055_TypeInfoAdded = 'W1055 PUBLISHED caused RTTI ($M+) to be added to ' +
    'type ''%s''';
  SH2269_LowerVisibility = 'H2269 Overriding virtual method ''%s.%s'' has ' +
    'lower visibility (%s) than base class ''%s'' (%s)';
  SH2365_OverrideCase = 'H2365 Override method %s.%s should match case of ' +
    'ancestor %s.%s';
  SH2164_VariableUnused = 'H2164 Variable ''%s'' is declared but never ' +
    'used in ''%s''';
  SH2219_PrivateUnused = 'H2219 Private symbol ''%s'' declared but never ' +
    'used';
  // The flow analysis of a routine's body (spec 5.8).
  SH2077_ValueNeverUsed = 'H2077 Value assigned to ''%s'' never used';
  SW1035_ReturnUndefined = 'W1035 Return value of function ''%s'' might ' +
    'be undefined';
  SW1036_NotInitialized = 'W1036 Variable ''%s'' might not have been ' +
    'initialized';
  SW1037_ForVarUndefined = 'W1037 FOR-Loop variable ''%s'' may be ' +
    'undefined after loop';
  // What a statement is told where it stands (spec 5.5.1, 5.5.3, 20.3.2).
  SW1015_ForVarAsVarParam = 'W1015 FOR-Loop variable ''%s'' cannot be ' +
    'passed as var parameter';
  SW1019_ForCounterNotLocal = 'W1019 For loop control variable must be ' +
    'simple local variable';
  SH2135_LoopZeroTimes = 'H2135 FOR or WHILE loop executes zero times - ' +
    'deleted';
  SH2243_NeedsNoFinal = 'H2243 Expression needs no Initialize/Finalize';
  SH2244_PointerNeedsNoFinal = 'H2244 Pointer expression needs no ' +
    'Initialize/Finalize - need ^ operator?';
  // Declarations and casts of the off-by-default family, and W1075.
  SW1046_UnsafeType = 'W1046 Unsafe type ''%s''';
  SW1047_UnsafeCode = 'W1047 Unsafe code ''%s''';
  SW1066_LostExtended = 'W1066 Lost Extended floating point precision. ' +
    'Reduced to Double';
  SW1008_HResultCompat = 'W1008 Integer and HRESULT interchanged';
  SW1048_UnsafeCast = 'W1048 Unsafe typecast of ''%s'' to ''%s''';
  SW1075_OverloadingArrayProperty = 'W1075 Overloading a similar index ' +
    'type by declaring an array property ''%s''';
  SW1076_PointerCastNarrower = 'W1076 Typecasting between pointer and ' +
    'narrower integer types: from ''%s'' to ''%s''';
  SW1077_PointerCastMigration = 'W1077 Typecasting between pointer and ' +
    '32-bit integer types can cause problems on 64-bit target: from ''%s'' ' +
    'to ''%s''';
  SW1079_MissingPopOpt = 'W1079 Previous {$PUSHOPT} on line %d not restored';
  // A call of an inline routine that is not expanded (spec 6.4.1).
  SH2443_InlineUnitMissing = 'H2443 Inline function ''%s'' has not been ' +
    'expanded because unit ''%s'' is not specified in USES list';
  SH2445_InlineImplUses = 'H2445 Inline function ''%s'' has not been ' +
    'expanded because its unit ''%s'' is specified in USES statement of ' +
    'IMPLEMENTATION section and current function is inline function or ' +
    'being inline function';
  SH2509_TypeParamConflict ='H2509 Identifier ''%s'' conflicts with type ' +
    'parameters of container type';
  // A method's implementation heading whose parameter types are not its
  // declaration's (3 sec. 3.3.2): the routine's name.
  SE2037_DeclarationDiffers =
    'E2037 Declaration of ''%s'' differs from previous declaration';
  // An anonymous method naming what it cannot capture (17 sec. 17.3.1).
  SE2555_CannotCapture = 'E2555 Cannot capture symbol ''%s''';
  // A raise operand or a handler type that is no class (instance), a raise
  // address that is no pointer (18.1.2, 18.3.1). Neither names anything.
  SE2021_ClassTypeRequired = 'E2021 Class type required';
  // A heritage item, an `implements` type (12.1.1, 14.1.1, 14.4.1) and a
  // helper's target (15.3.2) of the wrong kind.
  SE2205_InterfaceTypeRequired = 'E2205 Interface type required';
  SE2474_RecordTypeRequired = 'E2474 Record type required';
  SE2017_PointerTypeRequired = 'E2017 Pointer type required';
  // 7.2.1: a constant index 0 of a long string under 1-based strings.
  SE2157_ElementZero =
    'E2157 Element 0 inaccessible - use ''Length'' or ''SetLength''';
  // A nested routine as a plain procedural value (6.9).
  SE2094_LocalRoutineToProcVar =
    'E2094 Local procedure/function ''%s'' assigned to procedure variable';
  // Takes no argument: a bare `raise` has nothing to name (18 sec. 18.3.1).
  SE2145_ReRaiseOutsideHandler =
    'E2145 Re-raising an exception only allowed in exception handler';
  // The flow-control statements' limits (5.6, 5.6.4, 18.2.1). E2127 names
  // the goto's label.
  SE2097_BreakOutsideLoop = 'E2097 BREAK or CONTINUE outside of loop';
  SE2075_InheritedOutsideMethod = 'E2075 This form of method call only ' +
    'allowed in methods of derived types';
  SE2025_ProcedureResultType = 'E2025 Procedure cannot have a result type';
  SE2126_ExitFromFinally =
    'E2126 Cannot BREAK, CONTINUE or EXIT out of a FINALLY clause';
  SE2127_GotoIntoTry = 'E2127 ''GOTO %s'' leads into or out of TRY ' +
    'statement, FOR-IN statement whose enumerator has destructor, or a ' +
    'block containing local variable';
  // Likewise argument-free; dcc's wording says "standard function" (4 sec. 4.11).
  SE2193_SliceOutsideOpenArray =
    'E2193 Slice standard function only allowed as open array argument';
  // The ordinal/Boolean family (2 sec. 2.1.1, sec. 2.2.2, sec. 2.4.1). None takes an
  // argument - dcc names neither the type nor the position.
  SE2001_OrdinalTypeRequired = 'E2001 Ordinal type required';
  SE2012_MustBeBoolean = 'E2012 Type of expression must be BOOLEAN';
  SE2028_SetTooLarge = 'E2028 Sets may have at most 256 elements';
  // Where a file type may not stand (10.2.1).
  SE2002_FileTypeNotAllowed = 'E2002 File type not allowed here';
  SE2024_InvalidResultType = 'E2024 Invalid function result type';
  SE2155_NeedsFinalization =
    'E2155 Type ''%s'' needs finalization - not allowed in file type';
  // An interface reached by its GUID that has none (14.1.1).
  SE2232_NoInterfaceGuid =
    'E2232 Interface ''%s'' has no interface identification';
  // A `with` target of no struct type (5.7), and a write into a part of a
  // value that is no variable (5.1.1, 5.7). Neither names anything.
  SE2018_RecordObjectClassRequired =
    'E2018 Record, object or class type required';
  // The two-argument New / Dispose over a pointer to no object (20.7.1).
  SE2467_RecordObjectRequired = 'E2467 Record or object type required';
  // A name other than Create after a dynamic array TYPE (8.2.3).
  SE2412_CreateExpected = 'E2412 CREATE expected';
  SE2019_ObjectTypeRequired = 'E2019 Object type required';
  SE2064_LeftSideCannotBeAssigned = 'E2064 Left side cannot be assigned to';
  // An instance member through a class-reference value (15.2.1): a field and
  // a property by name, a method by nothing.
  SE2124_InstanceMemberInaccessible =
    'E2124 Instance member ''%s'' inaccessible here';
  SE2233_PropertyInaccessible = 'E2233 Property ''%s'' inaccessible here';
  SE2076_ClassMethodFormOnly = 'E2076 This form of method call only ' +
    'allowed for class methods or constructor';
  // An index list run past what indexes (13.1.4). Names nothing.
  SE2016_ArrayTypeRequired = 'E2016 Array type required';
  // 11 sec. 11.2.1. The single %s is the QUALIFIED member name, `TType.Member`,
  // which is how dcc spells it.
  SE2361_CannotAccessPrivate = 'E2361 Cannot access private symbol %s';
  SE2362_CannotAccessProtected = 'E2362 Cannot access protected symbol %s';
  SE2625_PrivateInaccessible = 'E2625 Private member ''%s'' is inaccessible here';
  SE2032_ForCounterNotOrdinal =
    'E2032 For loop control variable must have ordinal type';
  SE1019_ForCounterNotLocal =
    'E1019 For loop control variable must be simple local variable';
  SE1012_ConstViolatesBounds =
    'E1012 Constant expression violates subrange bounds';
  SE2430_ForInCollection =
    'E2430 for-in statement cannot operate on collection type ''%s''';
  SE2623_ArrayElemNotInferred =
    'E2623 Couldn''t infer dynamic array element type';
  SE2624_ArrayElemKindsDiffer =
    'E2624 Couldn''t infer dynamic array element type from different element types';
  SE2639_InferFromProcedure =
    'E2639 Couldn''t infer variable type from procedure result';
  // The collection, the type lacking the member, the member (5.5.2).
  SE2431_ForInMember = 'E2431 for-in statement cannot operate on collection ' +
    'type ''%s'' because ''%s'' does not contain a member for ''%s'', or it ' +
    'is inaccessible';
  SE2029_ForInTypeCollection = 'E2029 ''('' expected but ''DO'' found';
  SE2005_NotATypeIdentifier   = 'E2005 ''%s'' is not a type identifier';
  // E2010 takes two type names (dst, src). E2015 takes NOTHING - dcc's own
  // wording names no operator, so the template has no %s and every call site
  // passes it verbatim.
  SE2010_IncompatibleTypes    = 'E2010 Incompatible types: ''%s'' and ''%s''';
  // E2250 names the routine as declared (dcc: the callee's name); its
  // note (TSemaDiag.Note) lists the candidates.
  SE2250_NoOverload = 'E2250 There is no overloaded version of ''%s'' ' +
    'that can be called with these arguments';
  // E2014 names the call's result type: a function called as a statement
  // under {$X-} (spec 1.3.1).
  SE2014_StatementExpected =
    'E2014 Statement expected, but expression of type ''%s'' found';
  // E2251 names the routine as declared; its note lists the tied candidates.
  SE2251_AmbiguousOverload = 'E2251 Ambiguous overloaded call to ''%s''';
  // Two members of one struct with one parameter list (6.3.1); E2301 is the
  // conversion operators', whose result is part of the identity.
  SE2252_IdenticalParams =
    'E2252 Method ''%s'' with identical parameters already exists';
  SE2301_IdenticalParamsAndResult = 'E2301 Method ''%s'' with identical ' +
    'parameters and result type already exists';
  // A name declared twice in one scope without `overload` (6.3.1): on the
  // later declaration (E2254), or on the earlier one (E2267, reported at the
  // later).
  SE2254_OverloadNotMarked = 'E2254 Overloaded procedure ''%s'' must be ' +
    'marked with the ''overload'' directive';
  SE2267_PreviousNotMarked = 'E2267 Previous declaration of ''%s'' was not ' +
    'marked with the ''overload'' directive';
  SE2015_OperatorNotApplicable =
    'E2015 Operator not applicable to this operand type';
  // E2008 names nothing either: `I + True`, `Ch + I` (4.2.1).
  SE2008_IncompatibleTypes = 'E2008 Incompatible types';
  // Generic method type-argument inference (16.5.1).
  SE2531_ExplicitTypeArgs =
    'E2531 Method ''%s'' requires explicit type argument(s)';
  SE2532_InferDifferentTypes = 'E2532 Couldn''t infer generic type ' +
    'argument from different argument types for method ''%s''';
  // Property declarations (13.1.4, 13.1.5) and their uses (13.1.1).
  SE2132_DefaultNotArrayProperty =
    'E2132 Default property must be an array property';
  SE2146_DefaultValueType =
    'E2146 Default values must be of ordinal, pointer or small set type';
  SE2129_ReadOnlyProperty = 'E2129 Cannot assign to a read-only property';
  SE2130_WriteOnlyProperty = 'E2130 Cannot read a write-only property';
  // The formal type first, then the actual one (6.2.2).
  SE2033_VarParamNotIdentical =
    'E2033 Types of actual and formal var parameters must be identical: ' +
    '%s and %s';
  // Arguments that are no variable (6.2.2, 6.2.6, 6.2.7).
  SE2197_ConstObjectToVar =
    'E2197 Constant object cannot be passed as var parameter';
  SE2036_VariableRequired = 'E2036 Variable required';
  SE2192_ConstOpenArrayArg =
    'E2192 Constants cannot be used as open array arguments';
  // Default parameter values (6.2.5); the parameter's name.
  SE2237_DefaultNotAllowed =
    'E2237 Parameter ''%s'' not allowed here due to default value';
  SE2238_DefaultRequired = 'E2238 Default value required for ''%s''';
  SE2239_DefaultByValue =
    'E2239 Default parameter ''%s'' must be by-value or const';
  SE2268_NoDefaultForType =
    'E2268 Parameters of this type cannot have default values';
  // A `uses` name no step resolves: dcc's `F2613 Unit 'X' not found.` (1.2.2;
  // dcc64 37.0 - F1027 is said of System alone), the text adding that no
  // source is on the search path: a library shipped as .dcu only builds fine
  // and is still unanalyzable here.
  // A `uses` entry where dcc's compile ends (1.3.6, DccErrorCut only): the
  // unit it names failed, or was reached once an error was counted.
  SF2063_CouldNotCompileUsed = 'F2063 Could not compile used unit ''%s''';
  SF2613_UnitNotFound =
    'F2613 Unit ''%s'' not found (no source on the search path)';
  // The same F1027 when the search path HAS the unit compiled but the .dcu
  // reader could not read it (a compiler version it does not know, a
  // record it cannot follow): the message names that, because "no source"
  // would send the reader looking for a file that is not the problem.
  SF1027_UnitDcuUnreadable =
    'F1027 Unit not found: ''%s'' (no source on the search path; its .dcu ' +
    'could not be read: %s)';
  // ...and when its SOURCE is on the path but loading it raised (the read, the
  // parse or Phase 1 - the unit's LoadFailures row, class and message): the
  // code stays F1027 so the gating of the importer's E2003 is the same, the
  // text says the file is there and what stopped it.
  SF1027_UnitAnalysisFailed =
    'F1027 Unit not found: ''%s'' (its source is on the search path but ' +
    'could not be analyzed: %s)';
  SE2034_TooManyActualParams  = 'E2034 Too many actual parameters';
  SE2035_NotEnoughActualParams = 'E2035 Not enough actual parameters';
  SE2066_MissingOperatorOrSemicolon = 'E2066 Missing operator or semicolon';
  SE2026_ConstantExpected = 'E2026 Constant expression expected';
  // Constant folding and case labels (4.2.1, 5.3.2; dcc64 37.0 wording).
  SE2098_DivisionByZero = 'E2098 Division by zero';
  SE2099_Overflow = 'E2099 Overflow in conversion or arithmetic operation';
  SE2011_LowBoundExceedsHigh = 'E2011 Low bound exceeds high bound';
  SE2030_DuplicateCaseLabel = 'E2030 Duplicate case label';
  SE2027_DuplicateTagValue = 'E2027 Duplicate tag value';   // 9.1.3
  SE2089_InvalidTypecast = 'E2089 Invalid typecast';
  SE2054_IllegalWriteType = 'E2054 Illegal type in Write/Writeln statement';
  // The arguments of the type-taking intrinsics (4.11, 4.11.1, 19.1.2).
  SE2133_TypeInfoNeedsType =
    'E2133 TYPEINFO standard function expects a type identifier';
  SE2134_NoTypeInfo = 'E2134 Type ''%s'' has no type info';
  SE2537_DefaultNeedsType =
    'E2537 DEFAULT standard function expects a type identifier';
  // An instance field named through its type (11.3.1, 4.11.1).
  SE2096_MethodIdentExpected = 'E2096 Method identifier expected';
  SE2372_IdentifierExpected = 'E2372 Identifier expected';
  // The heap intrinsics' arguments (20.7.1).
  SE2255_NewDynArray =
    'E2255 New not supported for dynamic arrays - use SetLength';
  // A typed constant's aggregate against its type (3.2.2, 8.1.1).
  SE2072_ElementCount =
    'E2072 Number of elements (%d) differs from declaration (%d)';
  SE2083_FieldOrder =
    'E2083 Order of fields in record constant differs from declaration';
  // A routine's label table (5.6.4).
  SE2073_LabelDefined = 'E2073 Label already defined: ''%s''';
  SE2074_LabelNotSet =
    'E2074 Label declared and referenced, but not set: ''%s''';
  SE2093_LabelNotHere = 'E2093 Label ''%s'' is not declared in current procedure';
  SE2088_VariableNameExpected = 'E2088 Variable name expected';
  SE2194_ThreadVarInit = 'E2194 Cannot initialize thread local variables';
  SE2190_ThreadVarAbsolute = 'E2190 Thread local variables cannot be ABSOLUTE';
  SE2071_CannotInitialize = 'E2071 This type cannot be initialized';
  // The attribute class's name as declared, unquoted (dcc64 37.0).
  SE2289_UnresolvedCustomAttribute = 'E2289 Unresolved custom attribute: %s';
  // A trailing comma in a call (`F(1,)`) with a parameter still due: dcc's
  // syntax wording, from the arity check - the parser accepts the comma
  // (6.2.5, it compiles when the last parameter has a default).
  SE2029_ExpressionExpectedRParen =
    'E2029 Expression expected but '')'' found';
  // An attribute class with more after its name (`[TA + 1]`, 19.3.2): the
  // token, quoted - `identifier 'X'` for a name, a word upper-cased.
  SE2029_ListExpected = 'E2029 '','' or '']'' expected but %s found';
  // `Exit(1, 2)` in a function (5.6.3): the intrinsic takes one expression,
  // dcc's parser stops at the comma.
  SE2029_RParenExpectedComma = 'E2029 '')'' expected but '','' found';
  // dcc's general syntax wording: what it wanted, quoted, then the token it
  // found (TPasSemaProject.DccTokenText). A line after a record's variant
  // part (9.1.3) is one: `'(' expected but identifier 'Integer' found`.
  SE2029_Expected = 'E2029 %s expected but %s found';
  // Generic type-parameter constraints (16.4.1). Wording and codes verified
  // against dcc32 37.0; the single %s is the PARAMETER name (E2515 takes the
  // constraint type name second).
  SE2511_MustBeClass = 'E2511 Type parameter ''%s'' must be a class type';
  SE2512_MustBeValueType =
    'E2512 Type parameter ''%s'' must be a non-nullable value type';
  // dcc's own grammar, "a unmanaged" (16.4.1).
  SE2668_MustBeUnmanaged =
    'E2668 Type parameter ''%s'' must be a unmanaged type';
  SE2513_MustHaveParamlessCtor = 'E2513 Type parameter ''%s'' must have ' +
    'one public parameterless constructor named Create';
  SE2514_MustSupportInterface =
    'E2514 Type parameter ''%s'' must support interface ''%s''';
  SE2515_NotCompatibleWith =
    'E2515 Type parameter ''%s'' is not compatible with type ''%s''';

  { OUR OWN failures, not the source's - the two ways an analysis can go wrong
    quietly and leave a host staring at a flood of downstream nonsense.

    PPINT is an exception escaping a pass. Whatever it was working on is
    incomplete, so every name that unit declared is missing and its importers
    report rubbish; the one thing that must not happen is for that to be
    silent.

    PPENC is a file whose bytes did not decode under its own declared
    encoding. We recover (see TPasSourceManager.DecodeText) rather than reject
    it, because dcc accepts such files - but the recovered text is not
    necessarily what the author wrote, so it is worth saying so. This is the
    one that was missing: a malformed byte in a comment cost ~1700 false
    reports across the Alcinoe package and nothing in the log pointed at it. }
  SPPINT_PassFailed = 'Internal failure in the %s pass: %s: %s. This unit''s ' +
    'analysis is incomplete, so diagnostics in units that import it may be ' +
    'wrong.';
  SPPENC_Recovered = 'File did not decode as %s and was recovered %s. Text ' +
    'after the bad byte may differ from the source.';

function MakeDiag(const ACode, AMsg: string; ADeclNode, AFileId, ALine,
  ACol: Integer): TSemaDiag;

{ A hint or a warning with the severity its gate gave it
  (TPasPreprocessed.MessageAt, TPasSemaModel.ReportsAt): ACode and AMsg as
  for MakeDiag ('W1000', 'W1000 Symbol ...'); with ASeverity svError a
  warning's code and message start with E instead, dcc's wording for a
  warning raised to an error. }
function MakeWarnDiag(const ACode, AMsg: string; ASeverity: TPasSeverity;
  ADeclNode, AFileId, ALine, ACol: Integer): TSemaDiag;

{ How a host should LABEL a diagnostic. Not every code is an error, and a host
  that says "Error" for all of them overstates the ones that report OUR
  limitation rather than the source's: `PPIF` means an `$IF` we could not
  decide, so the branch taken may be the wrong one - worth seeing, not a
  defect in the code being analyzed. Codes are classified by their letter, the
  way dcc's own numbering already works (E/F fatal-ish, W/H advisory), with
  the PP* pair spelled out. The overload over the diagnostic itself says
  'Hint' for a hint (TSemaDiag.Severity), which the code alone labels
  'Warning' as it always has; for every other row the two agree. }
function DiagSeverityLabel(const ACode: string): string; overload;
function DiagSeverityLabel(const ADiag: TSemaDiag): string; overload;

{ The lexer's diagnostics, worded as dcc words them (probed dcc64 35.0,
  2026-09-16): an unterminated string is E2052, an unterminated comment E2057
  naming the line it opened on, a stray byte E2038 with the character and its
  code, a `#` with no value E2026. Two are NOT errors for dcc - a bare `$` or
  `%` with no digits compiles as the literal 0 - so they are reported as the
  advisory WLEX, because the text almost certainly is not what was meant
  (`%@461` in a demo sample) yet dcc would accept it. Returns the code and the
  code-prefixed message the way MakeDiag wants them; AStartLine is the
  1-based line of the diagnostic's own start, used by E2057. }
procedure LexDiagText(const ADiag: TPasDiagnostic; const AStream: TPasTokenStream;
  AStartLine: Integer; out ACode, AMsg: string);

{ True for a code of dcc's SYNTAX family - "expected but found" and the
  lexer's - WHOEVER raised it, as dcc files them: the lexer and the parser
  raise these, and so do the semantic arity checks for a trailing comma
  (`F(1,)` is E2029 "Expression expected but ')' found" in dcc too). It does
  not tell a parser row from a semantic one; nothing asks that today. Hosts
  filter on it: the demo has one checkbox for each family. The test is by
  code, so TSemaDiag keeps its shape for the consumers that already read it
  (pastree-lsp). }
function IsSyntaxDiagCode(const ACode: string): Boolean;

implementation

uses
  System.SysUtils;

procedure LexDiagText(const ADiag: TPasDiagnostic; const AStream: TPasTokenStream;
  AStartLine: Integer; out ACode, AMsg: string);
var
  LCh: Char;
begin
  case ADiag.Code of
    dcInvalidChar:
      begin
        ACode := 'E2038';
        if (ADiag.Start >= 0) and (ADiag.Start < Length(AStream.Source)) then
          LCh := AStream.Source[ADiag.Start + 1]
        else
          LCh := #0;
        AMsg := Format('E2038 Illegal character in input file: ''%s'' (#$%.2X)',
          [LCh, Ord(LCh)]);
      end;
    dcInvalidAmpersand:
      begin
        ACode := 'E2029';
        AMsg := 'E2029 Identifier expected after ''&''';
      end;
    dcMissingHexDigits:
      begin
        ACode := 'WLEX';
        AMsg := 'WLEX ''$'' with no hexadecimal digits reads as 0';
      end;
    dcMissingBinDigits:
      begin
        ACode := 'WLEX';
        AMsg := 'WLEX ''%'' with no binary digits reads as 0';
      end;
    dcMissingControlCharValue:
      begin
        ACode := 'E2026';
        AMsg := 'E2026 Constant expression expected';
      end;
    dcUnterminatedString, dcUnterminatedMultilineString:
      begin
        ACode := 'E2052';
        AMsg := 'E2052 Unterminated string';
      end;
    dcUnterminatedComment:
      begin
        ACode := 'E2057';
        AMsg := Format('E2057 Unexpected end of file in comment started on ' +
          'line %d', [AStartLine]);
      end;
    dcUnterminatedDirective:
      begin
        ACode := 'E2057';
        // dcc's word for a directive too (`{$DEFINE X` left open, B.2.1).
        AMsg := Format('E2057 Unexpected end of file in comment started on ' +
          'line %d', [AStartLine]);
      end;
    dcUnterminatedAsm:
      begin
        ACode := 'E2029';
        AMsg := 'E2029 ''END'' expected but end of file found';
      end;
    dcBadRealNumber:
      begin
        ACode := 'E2053';
        AMsg := 'E2053 Syntax error in real number';
      end;
    dcCharCodeTooBig:
      begin
        // dcc names the character '?' and its code in hexadecimal (B.6.1).
        ACode := 'E2038';
        AMsg := Format('E2038 Illegal character in input file: ''?'' (#$%X)',
          [PasControlCharCode(AStream.Source, ADiag.Start, ADiag.Len)]);
      end;
    dcInconsistentIndentChars:
      begin
        ACode := 'E2657';
        AMsg := 'E2657 Inconsistent indent characters';   // dcc's text (B.6.3)
      end;
  else
    ACode := 'E2029';
    AMsg := 'E2029 Lexical error';
  end;
end;

function IsSyntaxDiagCode(const ACode: string): Boolean;
begin
  Result := (ACode = 'E2029') or (ACode = 'E2066') or (ACode = 'E2038') or
    (ACode = 'E2052') or
    (ACode = 'E2057') or (ACode = 'E2026') or (ACode = 'E2657') or
    (ACode = 'E2067') or (ACode = 'E2375') or (ACode = 'WLEX');
end;

function MakeDiag(const ACode, AMsg: string; ADeclNode, AFileId, ALine,
  ACol: Integer): TSemaDiag;
begin
  Result.Code := ACode;
  Result.Msg := AMsg;
  Result.DeclNode := ADeclNode;
  Result.FileId := AFileId;
  Result.Line := ALine;
  Result.Col := ACol;
  Result.Note := '';
  Result.EndRow := False;
  if (ACode = 'PPIF') or (ACode = 'PPENC') then
    Result.Severity := svWarning
  else if (Length(ACode) > 1) and CharInSet(ACode[2], ['0'..'9']) then
    Result.Severity := PasSeverityOfCode(ACode)
  else if ACode = 'WLEX' then
    Result.Severity := svWarning
  else
    Result.Severity := svError;
end;

function MakeWarnDiag(const ACode, AMsg: string; ASeverity: TPasSeverity;
  ADeclNode, AFileId, ALine, ACol: Integer): TSemaDiag;
begin
  if (ASeverity = svError) and (ACode <> '') and (ACode[1] = 'W') then
    Result := MakeDiag(PasPromoted(ACode), PasPromoted(AMsg), ADeclNode,
      AFileId, ALine, ACol)
  else
    Result := MakeDiag(ACode, AMsg, ADeclNode, AFileId, ALine, ACol);
  Result.Severity := ASeverity;
end;

function DiagSeverityLabel(const ADiag: TSemaDiag): string;
begin
  if ADiag.Severity = svHint then
    Result := 'Hint'
  else
    Result := DiagSeverityLabel(ADiag.Code);
end;

function DiagSeverityLabel(const ACode: string): string;
begin
  if ACode = 'PPIF' then
    // Ours, not the source's: an $IF we could not decide. The chosen branch
    // may be wrong, which is worth surfacing without calling it an error.
    Result := 'Warning'
  else if ACode = 'PPBAD' then
    // The source's: a conditional expression that does not parse. dcc would
    // reject it too wherever that branch is live.
    Result := 'Error'
  else if ACode = 'PPINT' then
    // Ours, and the loudest thing we can say: a pass failed, so this unit is
    // only partly analyzed and its importers cannot be trusted.
    Result := 'Error'
  else if ACode = 'PPENC' then
    // Ours: the file was recovered, not rejected. Worth seeing precisely
    // because the alternative is silence.
    Result := 'Warning'
  else if (ACode <> '') and CharInSet(UpCase(ACode[1]), ['W', 'H']) then
    Result := 'Warning'
  else
    Result := 'Error';
end;

end.
