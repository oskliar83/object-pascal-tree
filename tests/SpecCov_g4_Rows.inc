const
  G4_STMT_CASES: array[0..42] of TPasCaseRow = (
    (Section: '7.2.1'; Name: 'stmt-index-string';
     Source: 'C := S[1];';
     Expected: 'Block(Assign(Ident''C'' Index(Ident''S'' IntLit''1'')))';
     ExpectDiags: 0),
    (Section: '8.1.1'; Name: 'stmt-index-2d';
     Source: 'A[1, 2] := 1;';
     Expected: 'Block(Assign(Index(Ident''A'' IntLit''1'' IntLit''2'') IntLit''1''))';
     ExpectDiags: 0),
    (Section: '8.1.1'; Name: 'stmt-index-chain';
     Source: 'A[1][2] := 1;';
     Expected: 'Block(Assign(Index(Index(Ident''A'' IntLit''1'') IntLit''2'') IntLit''1''))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'stmt-ptr-deref';
     Source: 'P^ := 1;';
     Expected: 'Block(Assign(Deref(Ident''P'') IntLit''1''))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'stmt-ptr-deref-field';
     Source: 'P^.X := 1;';
     Expected: 'Block(Assign(Member(Deref(Ident''P'') Ident''X'') IntLit''1''))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'stmt-ptr-deref-index';
     Source: 'P^[1] := 1;';
     Expected: 'Block(Assign(Index(Deref(Ident''P'') IntLit''1'') IntLit''1''))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'stmt-ptr-chain';
     Source: 'P^.N^.X := 1;';
     Expected: 'Block(Assign(Member(Deref(Member(Deref(Ident''P'') Ident''N'')) Ident''X'') IntLit''1''))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'stmt-addr';
     Source: 'P := @X;';
     Expected: 'Block(Assign(Ident''P'' UnaryOp''@''(Ident''X'')))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'stmt-addr-index';
     Source: 'P := @A[0];';
     Expected: 'Block(Assign(Ident''P'' UnaryOp''@''(Index(Ident''A'' IntLit''0''))))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'stmt-addr-method';
     Source: 'P := @R.M;';
     Expected: 'Block(Assign(Ident''P'' UnaryOp''@''(Member(Ident''R'' Ident''M''))))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'stmt-addr-addr';
     Source: 'P := @@Q;';
     Expected: 'Block(Assign(Ident''P'' UnaryOp''@''(UnaryOp''@''(Ident''Q''))))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'stmt-new';
     Source: 'New(P);';
     Expected: 'Block(ExprStmt(Call(Ident''New'' Ident''P'')))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'stmt-pointer-math';
     Source: 'P := PByte(P) + 1;';
     Expected: 'Block(Assign(Ident''P'' BinaryOp''+''(Call(Ident''PByte'' Ident''P'') IntLit''1'')))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'stmt-pointer-cast-deref';
     Source: 'PInteger(P)^ := 1;';
     Expected: 'Block(Assign(Deref(Call(Ident''PInteger'' Ident''P'')) IntLit''1''))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'stmt-pointer-cast-index';
     Source: 'PByte(P)[0] := 1;';
     Expected: 'Block(Assign(Index(Call(Ident''PByte'' Ident''P'') IntLit''0'') IntLit''1''))';
     ExpectDiags: 0),
    (Section: '9.2.2'; Name: 'stmt-record-ctor-call';
     Source: 'R := TR.Create(1);';
     Expected: 'Block(Assign(Ident''R'' Call(Member(Ident''TR'' Ident''Create'') IntLit''1'')))';
     ExpectDiags: 0),
    (Section: '9.2.2'; Name: 'stmt-static-call';
     Source: 'TR.Reset;';
     Expected: 'Block(ExprStmt(Member(Ident''TR'' Ident''Reset'')))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'stmt-with-record';
     Source: 'with R do X := 1;';
     Expected: 'Block(WithStmt(Ident''R'' Assign(Ident''X'' IntLit''1'')))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'stmt-with-two';
     Source: 'with R, Q do begin X := 1; end;';
     Expected: 'Block(WithStmt(Ident''R'' Ident''Q'' Block(Assign(Ident''X'' IntLit''1''))))';
     ExpectDiags: 0),
    (Section: '8.2.2'; Name: 'stmt-array-literal-assign';
     Source: 'D := [1, 2, 3];';
     Expected: 'Block(Assign(Ident''D'' SetCtor(IntLit''1'' IntLit''2'' IntLit''3'')))';
     ExpectDiags: 0),
    (Section: '8.2.2'; Name: 'stmt-array-concat';
     Source: 'D := D + [4];';
     Expected: 'Block(Assign(Ident''D'' BinaryOp''+''(Ident''D'' SetCtor(IntLit''4''))))';
     ExpectDiags: 0),
    (Section: '8.2.2'; Name: 'stmt-array-create';
     Source: 'D := TArray<Integer>.Create(1, 2);';
     Expected: 'Block(Assign(Ident''D'' Call(Member(TypeArgs(Ident''TArray'' Ident''Integer'') Ident''Create'') IntLit''1'' IntLit''2'')))';
     ExpectDiags: 0),
    (Section: '8.2.2'; Name: 'stmt-array-of-const-call';
     Source: 'Format(''%d'', [1]);';
     Expected: 'Block(ExprStmt(Call(Ident''Format'' StrLit''''%d'''' SetCtor(IntLit''1''))))';
     ExpectDiags: 0),
    (Section: '8.2.2'; Name: 'stmt-tbytes-create';
     Source: 'B := TBytes.Create(1, 2);';
     Expected: 'Block(Assign(Ident''B'' Call(Member(Ident''TBytes'' Ident''Create'') IntLit''1'' IntLit''2'')))';
     ExpectDiags: 0),
    (Section: '9.2.1'; Name: 'stmt-string-helper';
     Source: 'I := S.Length;';
     Expected: 'Block(Assign(Ident''I'' Member(Ident''S'' Ident''Length'')))';
     ExpectDiags: 0),
    (Section: '9.2.1'; Name: 'stmt-string-literal-helper';
     Source: 'I := ''abc''.Length;';
     Expected: 'Block(Assign(Ident''I'' Member(StrLit''''abc'''' Ident''Length'')))';
     ExpectDiags: 0),
    (Section: '9.2.1'; Name: 'stmt-string-static-helper';
     Source: 'S := string.Join('','', A);';
     Expected: 'Block(Assign(Ident''S'' Call(Member(Ident''string'' Ident''Join'') StrLit'''','''' Ident''A'')))';
     ExpectDiags: 0),
    (Section: '7.2.1'; Name: 'stmt-string-element-assign';
     Source: 'S[1] := ''a'';';
     Expected: 'Block(Assign(Index(Ident''S'' IntLit''1'') StrLit''''a''''))';
     ExpectDiags: 0),
    (Section: '7.2.1'; Name: 'stmt-shortstring-zero';
     Source: 'S[0] := #3;';
     Expected: 'Block(Assign(Index(Ident''S'' IntLit''0'') StrLit''#3''))';
     ExpectDiags: 0),
    (Section: '8.2.2'; Name: 'stmt-array-of-array-elem';
     Source: 'A[I][J] := A[J][I];';
     Expected: 'Block(Assign(Index(Index(Ident''A'' Ident''I'') Ident''J'') Index(Index(Ident''A'' Ident''J'') Ident''I'')))';
     ExpectDiags: 0),
    (Section: '8.3.1'; Name: 'stmt-slice';
     Source: 'P(Slice(A, 2));';
     Expected: 'Block(ExprStmt(Call(Ident''P'' Call(Ident''Slice'' Ident''A'' IntLit''2''))))';
     ExpectDiags: 0),
    (Section: '10.2.1'; Name: 'stmt-write-file';
     Source: 'Write(F, X);';
     Expected: 'Block(ExprStmt(Call(Ident''Write'' Ident''F'' Ident''X'')))';
     ExpectDiags: 0),
    (Section: '10.2.1'; Name: 'stmt-blockread';
     Source: 'BlockRead(F, Buf, SizeOf(Buf), N);';
     Expected: 'Block(ExprStmt(Call(Ident''BlockRead'' Ident''F'' Ident''Buf'' Call(Ident''SizeOf'' Ident''Buf'') Ident''N'')))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'stmt-inc-pointer';
     Source: 'Inc(P);';
     Expected: 'Block(ExprStmt(Call(Ident''Inc'' Ident''P'')))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'stmt-inc-pointer-n';
     Source: 'Inc(P, 2);';
     Expected: 'Block(ExprStmt(Call(Ident''Inc'' Ident''P'' IntLit''2'')))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'stmt-assign-op';
     Source: 'A[0] := A[0] + 1;';
     Expected: 'Block(Assign(Index(Ident''A'' IntLit''0'') BinaryOp''+''(Index(Ident''A'' IntLit''0'') IntLit''1'')))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'stmt-in-array-set';
     Source: 'if C in [''a''..''z''] then ;';
     Expected: 'Block(IfStmt(BinaryOp''in''(Ident''C'' SetCtor(Range(StrLit''''a'''' StrLit''''z''''))) EmptyStmt))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'stmt-for-in-array';
     Source: 'for I in A do ;';
     Expected: 'Block(ForInStmt(Ident''I'' Ident''A'' EmptyStmt))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'stmt-for-in-string';
     Source: 'for C in S do ;';
     Expected: 'Block(ForInStmt(Ident''C'' Ident''S'' EmptyStmt))';
     ExpectDiags: 0),
    (Section: '9.4.1'; Name: 'stmt-initialize';
     Source: 'Initialize(R);';
     Expected: 'Block(ExprStmt(Call(Ident''Initialize'' Ident''R'')))';
     ExpectDiags: 0),
    (Section: '9.4.1'; Name: 'stmt-finalize';
     Source: 'Finalize(R);';
     Expected: 'Block(ExprStmt(Call(Ident''Finalize'' Ident''R'')))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'stmt-inherited-record';
     Source: 'Result := Self;';
     Expected: 'Block(Assign(Ident''Result'' Ident''Self''))';
     ExpectDiags: 0),
    (Section: '9.4.1'; Name: 'stmt-default';
     Source: 'R := Default(TR);';
     Expected: 'Block(Assign(Ident''R'' Call(Ident''Default'' Ident''TR'')))';
     ExpectDiags: 0)
  );

  G4_DECL_CASES: array[0..77] of TPasCaseRow = (
    (Section: '7.1.3'; Name: 'short-const-cap';
     Source: 'type TS = string[N + 1];';
     Expected: 'TypeSec(TypeDecl(Ident''TS'' StringType(BinaryOp''+''(Ident''N'' IntLit''1''))))';
     ExpectDiags: 0),
    (Section: '7.1.3'; Name: 'short-zero';
     Source: 'type TS = string[0];';
     Expected: 'TypeSec(TypeDecl(Ident''TS'' StringType(IntLit''0'')))';
     ExpectDiags: 0),
    (Section: '7.1.3'; Name: 'short-in-array';
     Source: 'type TA = array[0..2] of string[5];';
     Expected: 'TypeSec(TypeDecl(Ident''TA'' ArrayType(Subrange(IntLit''0'' IntLit''2'') StringType(IntLit''5''))))';
     ExpectDiags: 0),
    (Section: '7.1.3'; Name: 'short-in-file';
     Source: 'type TF = file of string[10];';
     Expected: 'TypeSec(TypeDecl(Ident''TF'' FileType(StringType(IntLit''10''))))';
     ExpectDiags: 0),
    (Section: '7.1.3'; Name: 'short-in-record';
     Source: 'type TR = record A: string[3]; B: string[4]; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(VarDecl(Ident''A''#name StringType(IntLit''3'')) VarDecl(Ident''B''#name StringType(IntLit''4'')))))';
     ExpectDiags: 0),
    (Section: '7.1.3'; Name: 'short-typed-const';
     Source: 'const K: string[4] = ''abcd'';';
     Expected: 'ConstSec''const''(ConstDecl(Ident''K'' StringType(IntLit''4'') StrLit''''abcd''''))';
     ExpectDiags: 0),
    (Section: '7.1.3'; Name: 'short-generic-arg';
     Source: 'var G: TG<string[10]>;';
     Expected: 'VarSec''var''(VarDecl(Ident''G''#name TypeArgs(Ident''TG'' StringType(IntLit''10''))))';
     ExpectDiags: 0),
    (Section: '7.1.2'; Name: 'ansi-codepage';
     Source: 'type T1252 = type AnsiString(1252);';
     Expected: 'TypeSec(TypeDecl#distinct(Ident''T1252'' Call(Ident''AnsiString'' IntLit''1252'')))';
     ExpectDiags: 0),
    (Section: '8.1.1'; Name: 'static-const-bounds';
     Source: 'type T = array[1..N * 2] of Integer;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ArrayType(Subrange(IntLit''1'' BinaryOp''*''(Ident''N'' IntLit''2'')) Ident''Integer'')))';
     ExpectDiags: 0),
    (Section: '8.1.1'; Name: 'static-enum-index';
     Source: 'type T = array[TE] of Integer;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ArrayType(Ident''TE'' Ident''Integer'')))';
     ExpectDiags: 0),
    (Section: '8.1.1'; Name: 'static-bool-index';
     Source: 'type T = array[Boolean] of Integer;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ArrayType(Ident''Boolean'' Ident''Integer'')))';
     ExpectDiags: 0),
    (Section: '8.1.1'; Name: 'static-char-index';
     Source: 'type T = array[''a''..''z''] of Integer;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ArrayType(Subrange(StrLit''''a'''' StrLit''''z'''') Ident''Integer'')))';
     ExpectDiags: 0),
    (Section: '8.1.1'; Name: 'static-neg';
     Source: 'type T = array[-2..2] of Integer;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ArrayType(Subrange(UnaryOp''-''(IntLit''2'') IntLit''2'') Ident''Integer'')))';
     ExpectDiags: 0),
    (Section: '8.1.1'; Name: 'static-array-of-array';
     Source: 'type T = array[0..1] of array[0..2] of Integer;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ArrayType(Subrange(IntLit''0'' IntLit''1'') ArrayType(Subrange(IntLit''0'' IntLit''2'') Ident''Integer''))))';
     ExpectDiags: 0),
    (Section: '8.1.2'; Name: 'static-multi3';
     Source: 'type T = array[0..1, 0..2, 0..3] of Byte;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ArrayType(Subrange(IntLit''0'' IntLit''1'') Subrange(IntLit''0'' IntLit''2'') Subrange(IntLit''0'' IntLit''3'') Ident''Byte'')))';
     ExpectDiags: 0),
    (Section: '8.2.2'; Name: 'dyn-of-dyn';
     Source: 'type T = array of array of Integer;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ArrayType(ArrayType(Ident''Integer''))))';
     ExpectDiags: 0),
    (Section: '8.2.2'; Name: 'dyn-of-static';
     Source: 'type T = array of array[0..1] of Integer;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ArrayType(ArrayType(Subrange(IntLit''0'' IntLit''1'') Ident''Integer''))))';
     ExpectDiags: 0),
    (Section: '9.1.2'; Name: 'packed-array';
     Source: 'type T = packed array[0..3] of Byte;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' ArrayType#packed(Subrange(IntLit''0'' IntLit''3'') Ident''Byte'')))';
     ExpectDiags: 0),
    (Section: '8.1.1'; Name: 'const-array';
     Source: 'const A: array[0..2] of Integer = (1, 2, 3);';
     Expected: 'ConstSec''const''(ConstDecl(Ident''A'' ArrayType(Subrange(IntLit''0'' IntLit''2'') Ident''Integer'') Aggregate(IntLit''1'' IntLit''2'' IntLit''3'')))';
     ExpectDiags: 0),
    (Section: '8.1.1'; Name: 'const-array-2d';
     Source: 'const A: array[0..1, 0..1] of Integer = ((1, 2), (3, 4));';
     Expected: 'ConstSec''const''(ConstDecl(Ident''A'' ArrayType(Subrange(IntLit''0'' IntLit''1'') Subrange(IntLit''0'' IntLit''1'') Ident''Integer'') Aggregate(Aggregate(IntLit''1'' IntLit''2'') Aggregate(IntLit''3'' IntLit''4''))))';
     ExpectDiags: 0),
    (Section: '8.1.1'; Name: 'const-array-indexed';
     Source: 'const A: array[TE] of string = (''a'', ''b'', ''c'');';
     Expected: 'ConstSec''const''(ConstDecl(Ident''A'' ArrayType(Ident''TE'' Ident''string'') Aggregate(StrLit''''a'''' StrLit''''b'''' StrLit''''c'''')))';
     ExpectDiags: 0),
    (Section: '8.1.1'; Name: 'const-array-of-record';
     Source: 'const A: array[0..1] of TP = ((X: 1; Y: 2), (X: 3; Y: 4));';
     Expected: 'ConstSec''const''(ConstDecl(Ident''A'' ArrayType(Subrange(IntLit''0'' IntLit''1'') Ident''TP'') Aggregate(Aggregate(AggregateField(Ident''X'' IntLit''1'') AggregateField(Ident''Y'' IntLit''2'')) Aggregate(AggregateField(Ident''X'' IntLit''3'') AggregateField(Ident''Y'' IntLit''4'')))))';
     ExpectDiags: 0),
    (Section: '8.1.1'; Name: 'var-array-init';
     Source: 'var A: array[0..2] of Integer = (1, 2, 3);';
     Expected: 'VarSec''var''(VarDecl(Ident''A''#name ArrayType(Subrange(IntLit''0'' IntLit''2'') Ident''Integer'') Aggregate(IntLit''1'' IntLit''2'' IntLit''3'')))';
     ExpectDiags: 0),
    (Section: '8.3.1'; Name: 'open-array-param';
     Source: 'procedure P(const A: array of Integer);';
     Expected: 'Routine''procedure''(Ident''P''#name Params(Param#const(Ident''A''#name ArrayType(Ident''Integer''))))';
     ExpectDiags: 0),
    (Section: '8.3.1'; Name: 'open-array-of-const';
     Source: 'procedure P(const A: array of const);';
     Expected: 'Routine''procedure''(Ident''P''#name Params(Param#const(Ident''A''#name ArrayType#ofconst)))';
     ExpectDiags: 0),
    (Section: '8.3.1'; Name: 'open-array-var';
     Source: 'procedure P(var A: array of string);';
     Expected: 'Routine''procedure''(Ident''P''#name Params(Param#var(Ident''A''#name ArrayType(Ident''string''))))';
     ExpectDiags: 0),
    (Section: '8.3.1'; Name: 'open-array-result';
     Source: 'function F(A: array of Integer): TArray<Integer>;';
     Expected: 'Routine''function''(Ident''F''#name Params(Param(Ident''A''#name ArrayType(Ident''Integer''))) TypeArgs(Ident''TArray'' Ident''Integer''))';
     ExpectDiags: 0),
    (Section: '8.2.2'; Name: 'tarray-generic';
     Source: 'type T = TArray<Integer>;';
     Expected: 'TypeSec(TypeDecl(Ident''T'' TypeArgs(Ident''TArray'' Ident''Integer'')))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'record-empty';
     Source: 'type TR = record end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'record-multi-field';
     Source: 'type TR = record A, B, C: Integer; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(VarDecl(Ident''A''#name Ident''B''#name Ident''C''#name Ident''Integer''))))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'record-trailing-semi-missing';
     Source: 'type TR = record A: Integer end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(VarDecl(Ident''A''#name Ident''Integer''))))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'record-vis';
     Source: 'type TR = record private FA: Integer; public property A: Integer read FA; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(Visibility''private'' VarDecl(Ident''FA''#name Ident''Integer'') Visibility''public'' PropertyDecl(Ident''A'' Ident''Integer'' PropSpec''read''(Ident''FA'')))))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'record-strict-private';
     Source: 'type TR = record strict private FA: Integer; public procedure P; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(Visibility''private''#strict VarDecl(Ident''FA''#name Ident''Integer'') Visibility''public'' Routine''procedure''(Ident''P''#name))))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'record-nested-type';
     Source: 'type TR = record type TN = Integer; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(TypeSec(TypeDecl(Ident''TN'' Ident''Integer'')))))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'record-const-section';
     Source: 'type TR = record const K = 5; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(ConstSec''const''(ConstDecl(Ident''K'' IntLit''5'')))))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'record-method-static';
     Source: 'type TR = record class function F: Integer; static; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(Routine''function''#class(Ident''F''#name Ident''Integer'' Directive''static''))))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'record-ctor';
     Source: 'type TR = record constructor Create(A: Integer); end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(Routine''constructor''(Ident''Create''#name Params(Param(Ident''A''#name Ident''Integer''))))))';
     ExpectDiags: 0),
    (Section: '9.1.1'; Name: 'record-property-index';
     Source: 'type TR = record property Items[I: Integer]: Integer read GetItem write SetItem; default; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(PropertyDecl(Ident''Items'' Params(Param(Ident''I''#name Ident''Integer'')) Ident''Integer'' PropSpec''read''(Ident''GetItem'') PropSpec''write''(Ident''SetItem'') PropSpec''default''))))';
     ExpectDiags: 0),
    (Section: '9.1.2'; Name: 'record-aligned';
     Source: 'type TR = record A: Byte; end align 4;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(VarDecl(Ident''A''#name Ident''Byte'') IntLit''4'')))';
     ExpectDiags: 0),
    (Section: '9.1.2'; Name: 'record-packed-aligned';
     Source: 'type TR = packed record A: Byte; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType#packed(VarDecl(Ident''A''#name Ident''Byte''))))';
     ExpectDiags: 0),
    (Section: '9.1.3'; Name: 'record-variant';
     Source: 'type TR = record case Integer of 0: (I: Integer); 1: (S: Single); end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(VariantPart(Ident''Integer'' VariantBranch(IntLit''0'' VarDecl(Ident''I''#name Ident''Integer'')) VariantBranch(IntLit''1'' VarDecl(Ident''S''#name Ident''Single''))))))';
     ExpectDiags: 0),
    (Section: '9.1.3'; Name: 'record-variant-tag';
     Source: 'type TR = record case Tag: Byte of 0: (I: Integer); 1, 2: (S: Single); end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(VariantPart(Ident''Tag'' Ident''Byte'' VariantBranch(IntLit''0'' VarDecl(Ident''I''#name Ident''Integer'')) VariantBranch(IntLit''1'' IntLit''2'' VarDecl(Ident''S''#name Ident''Single''))))))';
     ExpectDiags: 0),
    (Section: '9.1.3'; Name: 'record-variant-after-fields';
     Source: 'type TR = record A: Integer; case Byte of 0: (B: Byte); end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(VarDecl(Ident''A''#name Ident''Integer'') VariantPart(Ident''Byte'' VariantBranch(IntLit''0'' VarDecl(Ident''B''#name Ident''Byte''))))))';
     ExpectDiags: 0),
    (Section: '9.1.3'; Name: 'record-variant-empty-arm';
     Source: 'type TR = record case Byte of 0: (); 1: (X: Integer); end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(VariantPart(Ident''Byte'' VariantBranch(IntLit''0'') VariantBranch(IntLit''1'' VarDecl(Ident''X''#name Ident''Integer''))))))';
     ExpectDiags: 0),
    (Section: '9.1.3'; Name: 'record-variant-nested';
     Source: 'type TR = record case Byte of 0: (R: record X, Y: Integer; end); 1: (A: array[0..1] of Integer); end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(VariantPart(Ident''Byte'' VariantBranch(IntLit''0'' VarDecl(Ident''R''#name RecordType(VarDecl(Ident''X''#name Ident''Y''#name Ident''Integer'')))) VariantBranch(IntLit''1'' VarDecl(Ident''A''#name ArrayType(Subrange(IntLit''0'' IntLit''1'') Ident''Integer'')))))))';
     ExpectDiags: 0),
    (Section: '9.1.3'; Name: 'record-variant-nested-case';
     Source: 'type TR = record case Byte of 0: (case Byte of 0: (X: Integer); 1: (Y: Byte)); 1: (Z: Word); end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(VariantPart(Ident''Byte'' VariantBranch(IntLit''0'' VariantPart(Ident''Byte'' VariantBranch(IntLit''0'' VarDecl(Ident''X''#name Ident''Integer'')) VariantBranch(IntLit''1'' VarDecl(Ident''Y''#name Ident''Byte'')))) VariantBranch(IntLit''1'' VarDecl(Ident''Z''#name Ident''Word''))))))';
     ExpectDiags: 0),
    (Section: '9.1.3'; Name: 'record-variant-const-label';
     Source: 'type TR = record case Integer of K: (X: Integer); K + 1: (Y: Byte); end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(VariantPart(Ident''Integer'' VariantBranch(Ident''K'' VarDecl(Ident''X''#name Ident''Integer'')) VariantBranch(BinaryOp''+''(Ident''K'' IntLit''1'') VarDecl(Ident''Y''#name Ident''Byte''))))))';
     ExpectDiags: 0),
    (Section: '9.1.3'; Name: 'record-variant-semicolon-end';
     Source: 'type TR = record case Byte of 0: (X: Integer); 1: (Y: Byte); end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(VariantPart(Ident''Byte'' VariantBranch(IntLit''0'' VarDecl(Ident''X''#name Ident''Integer'')) VariantBranch(IntLit''1'' VarDecl(Ident''Y''#name Ident''Byte''))))))';
     ExpectDiags: 0),
    (Section: '9.2.1'; Name: 'record-helper';
     Source: 'type TH = record helper for TR procedure P; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TH'' HelperType#record(Ident''TR'' Routine''procedure''(Ident''P''#name))))';
     ExpectDiags: 0),
    (Section: '9.2.1'; Name: 'record-helper-intrinsic';
     Source: 'type TH = record helper for Integer function Twice: Integer; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TH'' HelperType#record(Ident''Integer'' Routine''function''(Ident''Twice''#name Ident''Integer''))))';
     ExpectDiags: 0),
    (Section: '9.2.1'; Name: 'record-helper-ancestor';
     Source: 'type TH2 = record helper(TH) for TR procedure Q; end;';
     // A record helper has no ancestor: `helper` is a field (15.3.1; dcc64
     // 37.0, 2026-12-15: E2029 ',' or ':' expected but '(' found).
     Expected: 'TypeSec(TypeDecl(Ident''TH2'' RecordType(VarDecl(Ident''helper''#name EnumType(EnumValue(Ident''TH''))) VarDecl(Ident''TR''#name) Routine''procedure''(Ident''Q''#name))))';
     ExpectDiags: 3),
    (Section: '9.3.1'; Name: 'class-operator-binary';
     Source: 'type TR = record class operator Add(const A, B: TR): TR; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(Routine''operator''#class(Ident''Add''#name Params(Param#const(Ident''A''#name Ident''B''#name Ident''TR'')) Ident''TR''))))';
     ExpectDiags: 0),
    (Section: '9.3.1'; Name: 'class-operator-unary';
     Source: 'type TR = record class operator Negative(const A: TR): TR; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(Routine''operator''#class(Ident''Negative''#name Params(Param#const(Ident''A''#name Ident''TR'')) Ident''TR''))))';
     ExpectDiags: 0),
    (Section: '9.3.1'; Name: 'class-operator-implicit';
     Source: 'type TR = record class operator Implicit(A: Integer): TR; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(Routine''operator''#class(Ident''Implicit''#name Params(Param(Ident''A''#name Ident''Integer'')) Ident''TR''))))';
     ExpectDiags: 0),
    (Section: '9.3.1'; Name: 'class-operator-explicit';
     Source: 'type TR = record class operator Explicit(const A: TR): Integer; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(Routine''operator''#class(Ident''Explicit''#name Params(Param#const(Ident''A''#name Ident''TR'')) Ident''Integer''))))';
     ExpectDiags: 0),
    (Section: '9.3.1'; Name: 'class-operator-in';
     Source: 'type TR = record class operator In(const A: TR; const B: TR): Boolean; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(Routine''operator''#class(Ident''In''#name Params(Param#const(Ident''A''#name Ident''TR'') Param#const(Ident''B''#name Ident''TR'')) Ident''Boolean''))))';
     ExpectDiags: 0),
    (Section: '9.3.1'; Name: 'class-operator-inc';
     Source: 'type TR = record class operator Inc(const A: TR): TR; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(Routine''operator''#class(Ident''Inc''#name Params(Param#const(Ident''A''#name Ident''TR'')) Ident''TR''))))';
     ExpectDiags: 0),
    (Section: '9.3.1'; Name: 'class-operator-trunc';
     Source: 'type TR = record class operator Trunc(const A: TR): TR; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(Routine''operator''#class(Ident''Trunc''#name Params(Param#const(Ident''A''#name Ident''TR'')) Ident''TR''))))';
     ExpectDiags: 0),
    (Section: '9.4.1'; Name: 'class-operator-managed';
     Source: 'type TR = record class operator Initialize(out D: TR); class operator Finalize(var D: TR); class operator Assign(var D: TR; const [ref] S: TR); end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(Routine''operator''#class(Ident''Initialize''#name Params(Param#out(Ident''D''#name Ident''TR''))) Routine''operator''#class(Ident''Finalize''#name Params(Param#var(Ident''D''#name Ident''TR''))) Routine''operator''#class(Ident''Assign''#name Params(Param#var(Ident''D''#name Ident''TR'') Param#const(AttrGroup(Attribute#ref(Ident''ref'')) Ident''S''#name Ident''TR''))))))';
     ExpectDiags: 0),
    (Section: '9.4.1'; Name: 'class-operator-managed-self';
     Source: 'type TR = record class operator Initialize; class operator Finalize; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(Routine''operator''#class(Ident''Initialize''#name) Routine''operator''#class(Ident''Finalize''#name))))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'typed-pointer';
     Source: 'type PI = ^Integer;';
     Expected: 'TypeSec(TypeDecl(Ident''PI'' PointerType(Ident''Integer'')))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'pointer-forward';
     Source: 'type PR = ^TR; TR = record N: PR; end;';
     Expected: 'TypeSec(TypeDecl(Ident''PR'' PointerType(Ident''TR'')) TypeDecl(Ident''TR'' RecordType(VarDecl(Ident''N''#name Ident''PR''))))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'pointer-to-pointer';
     Source: 'type PP = ^PInteger;';
     Expected: 'TypeSec(TypeDecl(Ident''PP'' PointerType(Ident''PInteger'')))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'pointer-to-array';
     Source: 'type PA = ^TArr;';
     Expected: 'TypeSec(TypeDecl(Ident''PA'' PointerType(Ident''TArr'')))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'pointer-to-generic';
     Source: 'type P = ^TList<Integer>;';
     Expected: 'TypeSec(TypeDecl(Ident''P'' PointerType(TypeArgs(Ident''TList'' Ident''Integer''))))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'pointer-qualified';
     Source: 'type P = ^System.Integer;';
     Expected: 'TypeSec(TypeDecl(Ident''P'' PointerType(Member(Ident''System'' Ident''Integer''))))';
     ExpectDiags: 0),
    (Section: '10.1.1'; Name: 'pointer-to-string';
     Source: 'type P = ^string;';
     Expected: 'TypeSec(TypeDecl(Ident''P'' PointerType(Ident''string'')))';
     ExpectDiags: 0),
    (Section: '10.1.2'; Name: 'untyped-pointer';
     Source: 'var P: Pointer;';
     Expected: 'VarSec''var''(VarDecl(Ident''P''#name Ident''Pointer''))';
     ExpectDiags: 0),
    (Section: '10.2.1'; Name: 'file-typed';
     Source: 'type F = file of Integer;';
     Expected: 'TypeSec(TypeDecl(Ident''F'' FileType(Ident''Integer'')))';
     ExpectDiags: 0),
    (Section: '10.2.1'; Name: 'file-untyped';
     Source: 'var F: file;';
     Expected: 'VarSec''var''(VarDecl(Ident''F''#name FileType))';
     ExpectDiags: 0),
    (Section: '10.2.1'; Name: 'file-text';
     Source: 'var T: TextFile;';
     Expected: 'VarSec''var''(VarDecl(Ident''T''#name Ident''TextFile''))';
     ExpectDiags: 0),
    (Section: '10.2.1'; Name: 'file-of-record';
     Source: 'type F = file of TR;';
     Expected: 'TypeSec(TypeDecl(Ident''F'' FileType(Ident''TR'')))';
     ExpectDiags: 0),
    (Section: '10.2.1'; Name: 'file-of-array';
     Source: 'type F = file of array[0..3] of Byte;';
     Expected: 'TypeSec(TypeDecl(Ident''F'' FileType(ArrayType(Subrange(IntLit''0'' IntLit''3'') Ident''Byte''))))';
     ExpectDiags: 0),
    (Section: '10.2.1'; Name: 'file-of-enum';
     Source: 'type F = file of (a, b);';
     Expected: 'TypeSec(TypeDecl(Ident''F'' FileType(EnumType(EnumValue(Ident''a'') EnumValue(Ident''b'')))))';
     ExpectDiags: 0),
    (Section: '10.2.1'; Name: 'file-of-subrange';
     Source: 'type F = file of 1..10;';
     Expected: 'TypeSec(TypeDecl(Ident''F'' FileType(Subrange(IntLit''1'' IntLit''10''))))';
     ExpectDiags: 0),
    (Section: '10.2.1'; Name: 'file-in-record';
     Source: 'type TR = record F: file; end;';
     Expected: 'TypeSec(TypeDecl(Ident''TR'' RecordType(VarDecl(Ident''F''#name FileType))))';
     ExpectDiags: 0),
    (Section: '10.2.1'; Name: 'file-param-var';
     Source: 'procedure P(var F: file);';
     Expected: 'Routine''procedure''(Ident''P''#name Params(Param#var(Ident''F''#name FileType)))';
     ExpectDiags: 0),
    (Section: '10.2.1'; Name: 'file-param-text';
     Source: 'procedure P(var T: Text);';
     Expected: 'Routine''procedure''(Ident''P''#name Params(Param#var(Ident''T''#name Ident''Text'')))';
     ExpectDiags: 0)
  );
