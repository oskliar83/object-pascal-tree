program SpecCov_g1_Cond;

{ Spec coverage, group g1 (chapter 01, sec. 1.3.2 conditional compilation,
  1.3.7 conditional symbols, 1.3.8 the IF expression, 1.3.9 Declared).

  The cases are DATA: fixtures\speccov-g1\cond.txt and expr.txt. A row is a
  declaration fragment in which `const Mk=1;` marks a point of the text;
  it says which markers must survive preprocessing (`visible:`, `?` = the
  directive is in error and dcc's branch choice is not stated by the spec),
  which preprocessor diagnostics must come out, in order (`diag:`), and
  what dcc64 37.0 says about the fragment (`dcc:`). The oracle is dcc, not
  PasTree: every row was compiled as `program P; <fragment> begin end.`
  with checks that exactly the visible markers are declared and that the
  error codes are the row's (local\cov-tests-2026-12\g1\cond-dcc.js).

  Two layers read every row:
  - the preprocessor alone (rows tagged `sema: 1` need declarations and are
    left to the second layer): visible markers and diagnostic names;
  - the whole sema project over the row as a unit (the preprocessor then
    answers IF names from the real symbol table): visible markers only,
    read off the symbols the unit declares. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.TypInfo,
  System.Generics.Collections,
  PasTree.Types,
  PasTree.Lexer,
  PasTree.SourceManager,
  PasTree.Preprocessor,
  PasTree.Platforms,
  PasTree.Ast,
  PasTree.Parser,
  PasTree.Warnings,
  PasTree.Sema.Diagnostics,
  PasTree.Sema.Model,
  PasTree.Sema.Project,
  PasTree.TestKit;

type
  TRow = record
    Name: string;
    Visible: string;     // '1 3', '' (none) or '?' (not stated)
    Diag: string;        // PasTree names, space separated
    Dcc: string;         // dcc64 error codes, space separated; 'ok' = none
    Kind: string;        // whole-file row: program, unit or library
    FileName: string;    // the file's name when it is not the unit's
    Follow: string;      // codes dcc prints as consequences; PasTree may or may not
    NeedsSema: Boolean;
    Known: string;       // layers where PasTree is known to differ: ppvis ppdiag semvis semerr
    Source: string;
  end;

var
  GCounter: TPasSuiteCounter;
  GRows: TArray<TRow>;

function Unescape(const AText: string): string;
var
  LIdx, LStar, LEnd: Integer;
begin
  Result := '';
  LIdx := 1;
  while LIdx <= Length(AText) do
    if (Copy(AText, LIdx, 2) = '<<') and (LIdx + 3 <= Length(AText)) and
       (AText[LIdx + 3] = '*') then
    begin
      // <<c*N>>: the character c, N times
      LStar := LIdx + 3;
      LEnd := Pos('>>', AText, LStar);
      Result := Result + StringOfChar(AText[LIdx + 2],
        StrToInt(Copy(AText, LStar + 1, LEnd - LStar - 1)));
      LIdx := LEnd + 2;
    end
    else if (AText[LIdx] = '\') and (LIdx + 5 <= Length(AText)) and
       (AText[LIdx + 1] = 'u') then
    begin
      Result := Result + Char(StrToInt('$' + Copy(AText, LIdx + 2, 4)));
      Inc(LIdx, 6);
    end
    else
    begin
      Result := Result + AText[LIdx];
      Inc(LIdx);
    end;
end;

procedure LoadRows(const AFile: string);
var
  LLine, LKey, LVal: string;
  LCur: Integer;
  LInSrc: Boolean;
  LColon: Integer;
begin
  LCur := -1;
  LInSrc := False;
  for LLine in TFile.ReadAllText(AFile, TEncoding.UTF8)
    .Replace(#13#10, #10).Split([#10]) do
  begin
    if LLine.StartsWith('### ') then
    begin
      SetLength(GRows, Length(GRows) + 1);
      LCur := High(GRows);
      GRows[LCur] := Default(TRow);
      GRows[LCur].Name := Copy(LLine, 5, MaxInt).Trim;
      LInSrc := False;
    end
    else if (LCur < 0) or LLine.StartsWith(';') then
      Continue
    else if LLine = '---' then
      LInSrc := True
    else if LInSrc then
      GRows[LCur].Source := GRows[LCur].Source + Unescape(LLine) + #13#10
    else
    begin
      LColon := Pos(':', LLine);
      if LColon = 0 then
        Continue;
      LKey := Copy(LLine, 1, LColon - 1).Trim;
      LVal := Copy(LLine, LColon + 1, MaxInt).Trim;
      if LKey = 'visible' then
        GRows[LCur].Visible := LVal
      else if LKey = 'diag' then
        GRows[LCur].Diag := LVal
      else if LKey = 'dcc' then
        GRows[LCur].Dcc := LVal
      else if LKey = 'kind' then
        GRows[LCur].Kind := LVal
      else if LKey = 'file' then
        GRows[LCur].FileName := LVal
      else if LKey = 'follow' then
        GRows[LCur].Follow := LVal
      else if LKey = 'known' then
        GRows[LCur].Known := LVal
      else if LKey = 'sema' then
        GRows[LCur].NeedsSema := True;
    end;
  end;
end;

// The k of every `M<k>` identifier among the visible tokens, sorted, once
// each, space separated.
function VisibleMarkers(const APre: TPasPreprocessed): string;
var
  LIdx, LNum, LCode: Integer;
  LText: string;
  LSet: TList<Integer>;
begin
  LSet := TList<Integer>.Create;
  try
    for LIdx := 0 to High(APre.Visible) do
      if APre.VisibleKind(LIdx) = tkIdentifier then
      begin
        LText := APre.VisibleText(LIdx);
        if (Length(LText) >= 2) and (UpCase(LText[1]) = 'M') then
        begin
          Val(Copy(LText, 2, MaxInt), LNum, LCode);
          if (LCode = 0) and (LSet.IndexOf(LNum) < 0) then
            LSet.Add(LNum);
        end;
      end;
    LSet.Sort;
    Result := '';
    for LNum in LSet do
      Result := Result + IntToStr(LNum) + ' ';
    Result := Result.Trim;
  finally
    LSet.Free;
  end;
end;

function DiagNames(const APre: TPasPreprocessed): string;
var
  LIdx: Integer;
begin
  Result := '';
  for LIdx := 0 to High(APre.Diagnostics) do
    // The informational "needs the semantic phase" row is no error of dcc's.
    if APre.Diagnostics[LIdx].Code <> ppIfNeedsSemantics then
      Result := Result + GetEnumName(TypeInfo(TPasPPDiagCode),
        Ord(APre.Diagnostics[LIdx].Code)) + ' ';
  Result := Result.Trim;
end;

// A row's assertion in one layer. A layer the row lists in `known:` is a
// documented gap (docscoverage.md or a filed bug, localcov-tests-2026-12\n// g1ugs): it must still FAIL - when it starts to pass, the tag has to go.
procedure Check(const ARow: TRow; const ALayer, AText: string; ACond: Boolean);
begin
  if (' ' + ARow.Known + ' ').Contains(' ' + ALayer + ' ') then
    GCounter.Ok('known gap closed, drop the tag [' + ARow.Name + ' ' + ALayer +
      ']: ' + AText, not ACond)
  else
    GCounter.Ok(AText, ACond);
end;

procedure RunPreprocessorLayer(APP: TPasPreprocessor);
var
  LRow: TRow;
  LPre: TPasPreprocessed;
  LVis, LDiag: string;
begin
  for LRow in GRows do
  begin
    if LRow.NeedsSema or (LRow.Kind <> '') then
      Continue;
    try
      LPre := APP.ProcessText('row.pas', LRow.Source);
      if LRow.Visible <> '?' then
      begin
        LVis := VisibleMarkers(LPre);
        Check(LRow, 'ppvis', 'pp visible [' + LRow.Name + ']: expected "' +
          LRow.Visible + '", got "' + LVis + '"', LVis = LRow.Visible);
      end;
      LDiag := DiagNames(LPre);
      Check(LRow, 'ppdiag', 'pp diag [' + LRow.Name + ']: expected "' + LRow.Diag +
        '", got "' + LDiag + '"', LDiag = LRow.Diag);
    except
      on E: Exception do
        GCounter.Ok('pp [' + LRow.Name + '] raised ' + E.ClassName + ': ' +
          E.Message, False);
    end;
  end;
end;

// A row's lines starting `procedure Q` (a routine WITH a body) belong to the
// implementation section of the unit it is wrapped in; the rest stays in the
// interface, which a body there would break.
function SplitPart(const ASource: string; AImpl: Boolean): string;
var
  LLine: string;
begin
  Result := '';
  for LLine in ASource.Replace(#13#10, #10).Split([#10]) do
    if (LLine.StartsWith('procedure Q') or LLine.StartsWith('class function R.')) =
       AImpl then
      Result := Result + LLine + #13#10;
end;

procedure RunSemaLayer;
var
  LDir, LUnit: string;
  LRow: TRow;
  LIdx: Integer;
  LProj: TPasSemaProject;
  LModel: TPasSemaModel;
  LVis: string;
  LSym, LNum, LCode, LD: Integer;
  LCodes, LWant: TList<string>;
  LGot, LExp: string;
  LName: string;
  LSet: TList<Integer>;
begin
  LDir := TPath.Combine(TPath.GetTempPath, 'pastree_speccov_g1_cond');
  if TDirectory.Exists(LDir) then
    TDirectory.Delete(LDir, True);
  TDirectory.CreateDirectory(LDir);
  for LIdx := 0 to High(GRows) do
    if GRows[LIdx].Kind = '' then
    TFile.WriteAllText(TPath.Combine(LDir, Format('R%d.pas', [LIdx])),
      Format('unit R%d;'#13#10'interface'#13#10, [LIdx]) +
      SplitPart(GRows[LIdx].Source, False) + #13#10'implementation'#13#10 +
      SplitPart(GRows[LIdx].Source, True) + #13#10'end.'#13#10,
      TEncoding.UTF8);
  LProj := TPasSemaProject.Create(pfWin64, [LDir], []);
  LProj.ReportOptions := [roWarnings];   // MESSAGE rows are an option's
  try
    LProj.AnalyzeDirectory(LDir);
    for LIdx := 0 to High(GRows) do
    begin
      LRow := GRows[LIdx];
      if LRow.Kind <> '' then
        Continue;
      LUnit := Format('r%d', [LIdx]);
      LModel := nil;
      for LSym := 0 to LProj.ModelCount - 1 do
        if LProj.Model(LSym).UnitNameLower = LUnit then
          LModel := LProj.Model(LSym);
      if LModel = nil then
      begin
        GCounter.Ok('sema [' + LRow.Name + ']: no model', False);
        Continue;
      end;
      // The errors dcc printed, as a sorted set: the model's E/F codes of
      // the same row must be the same set.
      LCodes := TList<string>.Create;
      LWant := TList<string>.Create;
      try
        for LD := 0 to High(LModel.Diags) do
          if (LModel.Diags[LD].Code <> '') and
             CharInSet(LModel.Diags[LD].Code[1], ['E', 'F']) and
             not ((LModel.Diags[LD].Code = 'E2029') and
               (LRow.Dcc.Contains('E2280') or LRow.Dcc.Contains('E2057')) and
               not LRow.Dcc.Contains('E2029')) and
             ((' ' + LRow.Follow + ' ').IndexOf(' ' + LModel.Diags[LD].Code +
               ' ') < 0) and
             (LCodes.IndexOf(LModel.Diags[LD].Code) < 0) then
            LCodes.Add(LModel.Diags[LD].Code);
        LCodes.Sort;
        for LExp in LRow.Dcc.Split([' ']) do
          if (LExp <> '') and (LExp <> 'ok') and (LExp <> 'F2084') and
             (LWant.IndexOf(LExp) < 0) then
            LWant.Add(LExp);
        LWant.Sort;
        LGot := string.Join(' ', LCodes.ToArray);
        LExp := string.Join(' ', LWant.ToArray);
        Check(LRow, 'semerr', 'sema errors [' + LRow.Name + ']: dcc says "' + LExp +
          '", got "' + LGot + '"', LGot = LExp);
      finally
        LCodes.Free;
        LWant.Free;
      end;
      if LRow.Visible = '?' then
        Continue;
      LSet := TList<Integer>.Create;
      try
        for LSym := 0 to LModel.SymCount - 1 do
        begin
          LName := LModel.Symbols[LSym].NameLower;
          if (Length(LName) >= 2) and (LName[1] = 'm') then
          begin
            Val(Copy(LName, 2, MaxInt), LNum, LCode);
            if (LCode = 0) and (LSet.IndexOf(LNum) < 0) then
              LSet.Add(LNum);
          end;
        end;
        LSet.Sort;
        LVis := '';
        for LNum in LSet do
          LVis := LVis + IntToStr(LNum) + ' ';
        LVis := LVis.Trim;
      finally
        LSet.Free;
      end;
      Check(LRow, 'semvis', 'sema visible [' + LRow.Name + ']: expected "' +
        LRow.Visible + '", got "' + LVis + '"', LVis = LRow.Visible);
    end;
  finally
    LProj.Free;
    TDirectory.Delete(LDir, True);
  end;
end;

// Whole-file rows: each in a directory of its own with two stub RTL units,
// analysed as a project; the E/F codes of every model but the stubs are the
// set dcc printed (a `follow:` code may come in addition).
procedure RunStructLayer;
var
  LRoot, LDir, LMain, LText: string;
  LRow: TRow;
  LIdx, LM, LD: Integer;
  LProj: TPasSemaProject;
  LCodes, LWant: TList<string>;
  LGot, LExp, LCode: string;
begin
  LRoot := TPath.Combine(TPath.GetTempPath, 'pastree_speccov_g1_struct');
  if TDirectory.Exists(LRoot) then
    TDirectory.Delete(LRoot, True);
  for LIdx := 0 to High(GRows) do
  begin
    LRow := GRows[LIdx];
    if LRow.Kind = '' then
      Continue;
    LDir := TPath.Combine(LRoot, 'r' + IntToStr(LIdx));
    TDirectory.CreateDirectory(LDir);
    TFile.WriteAllText(TPath.Combine(LDir, 'System.SysUtils.pas'),
      'unit System.SysUtils;'#13#10'interface'#13#10'procedure Beep;'#13#10 +
      'implementation'#13#10'procedure Beep; begin end;'#13#10'end.'#13#10);
    TFile.WriteAllText(TPath.Combine(LDir, 'System.Classes.pas'),
      'unit System.Classes;'#13#10'interface'#13#10'implementation'#13#10'end.'#13#10);
    if LRow.Kind = 'unit' then
    begin
      LMain := LRow.FileName;
      if LMain = '' then
        LMain := 'U';
      LMain := LMain + '.pas';
    end
    else
      LMain := 'Main.dpr';
    TFile.WriteAllText(TPath.Combine(LDir, LMain), LRow.Source, TEncoding.UTF8);
    LCodes := TList<string>.Create;
    LWant := TList<string>.Create;
    LProj := TPasSemaProject.Create(pfWin64, [LDir], []);
    LProj.ReportOptions := [roWarnings];
    try
      try
        LProj.AnalyzeDirectory(LDir);
        for LM := 0 to LProj.ModelCount - 1 do
          if not LProj.Model(LM).UnitNameLower.StartsWith('system.') then
            for LD := 0 to High(LProj.Model(LM).Diags) do
            begin
              LCode := LProj.Model(LM).Diags[LD].Code;
              if (LCode <> '') and CharInSet(LCode[1], ['E', 'F']) and
                 ((' ' + LRow.Follow + ' ').IndexOf(' ' + LCode + ' ') < 0) and
                 (LCodes.IndexOf(LCode) < 0) then
                LCodes.Add(LCode);
            end;
      except
        on E: Exception do
          LCodes.Add('RAISED ' + E.ClassName);
      end;
      LCodes.Sort;
      for LCode in LRow.Dcc.Split([' ']) do
        if (LCode <> '') and (LCode <> 'ok') and (LWant.IndexOf(LCode) < 0) then
          LWant.Add(LCode);
      LWant.Sort;
      LGot := string.Join(' ', LCodes.ToArray);
      LExp := string.Join(' ', LWant.ToArray);
      Check(LRow, 'semerr', 'struct [' + LRow.Name + ']: dcc says "' + LExp +
        '", got "' + LGot + '"', LGot = LExp);
    finally
      LProj.Free;
      LCodes.Free;
      LWant.Free;
    end;
  end;
  if TDirectory.Exists(LRoot) then
    TDirectory.Delete(LRoot, True);
end;

var
  GSM: TPasSourceManager;
  GDefines: TPasDefines;
  GPP: TPasPreprocessor;
begin
  GCounter.Init;
  LoadRows('fixtures\speccov-g1\cond.txt');
  LoadRows('fixtures\speccov-g1\expr.txt');
  LoadRows('fixtures\speccov-g1\lex.txt');
  LoadRows('fixtures\speccov-g1\struct.txt');
  LoadRows('fixtures\speccov-g1\dir.txt');
  GSM := TPasSourceManager.Create([]);
  GDefines := CreatePlatformDefines(pfWin64);
  GPP := TPasPreprocessor.Create(GSM, GDefines);
  try
    RunPreprocessorLayer(GPP);
    RunSemaLayer;
    RunStructLayer;
  finally
    GPP.Free;
    GDefines.Free;
    GSM.Free;
  end;
  Writeln(Format('rows: %d', [Length(GRows)]));
  if GCounter.Finish('SpecCov_g1_Cond') then
    ExitCode := 1;
end.
