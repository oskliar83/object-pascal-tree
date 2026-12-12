unit SpecCovRepeat;

{ A row reported twice - the same file, line, column and message - is two
  checks saying one thing, or one check saying it twice. The comparison
  against dcc cannot see it: SpecCovKit reads rows as a set. This unit
  counts them, for the suites that analyze whole probes (g3, g7).

  dcc itself repeats a row in a few shapes; those are listed in
  fixtures\repeat-exempt.txt as `probe<TAB>file(line:col) message`. Any
  other repeat fails its probe - fix the cause, never filter the output. }

interface

uses
  PasTree.Sema.Project;

// The rows of AProj's files under ADir reported more than once and not
// exempt for probe AProbe, each on a line of its own; '' for none.
function SpecRepeatDiff(AProj: TPasSemaProject; const AProbe,
  ADir: string): string;

implementation

uses
  System.SysUtils,
  System.IOUtils,
  System.Generics.Collections,
  PasTree.Sema.Model,
  SpecCovKit;

var
  GExempt: TDictionary<string, Byte>;

procedure LoadExempt;
var
  LLine: string;
begin
  if GExempt <> nil then
    Exit;
  GExempt := TDictionary<string, Byte>.Create;
  if not TFile.Exists(SpecFixture('repeat-exempt.txt')) then
    Exit;
  for LLine in TFile.ReadAllLines(SpecFixture('repeat-exempt.txt')) do
    if (LLine.Trim <> '') and not LLine.StartsWith(';') then
      GExempt.AddOrSetValue(LLine.TrimRight, 0);
end;

function SpecRepeatDiff(AProj: TPasSemaProject; const AProbe,
  ADir: string): string;
var
  LSeen: TDictionary<string, Integer>;
  LId, LIdx, LCount: Integer;
  LM: TPasSemaModel;
  LFile, LKey, LDir: string;
begin
  Result := '';
  LoadExempt;
  LDir := IncludeTrailingPathDelimiter(ADir);
  LSeen := TDictionary<string, Integer>.Create;
  try
    for LId := 0 to AProj.ModelCount - 1 do
    begin
      LM := AProj.Model(LId);
      if LM = nil then
        Continue;
      for LIdx := 0 to High(LM.Diags) do
      begin
        if (LM.Diags[LIdx].FileId >= 0) and
           (LM.Diags[LIdx].FileId <= High(LM.Tree.Source.FileNames)) then
          LFile := LM.Tree.Source.FileNames[LM.Diags[LIdx].FileId]
        else
          LFile := AProj.ModelFile(LId);
        if not SameText(Copy(LFile, 1, Length(LDir)), LDir) then
          Continue;
        LKey := Format('%s(%d:%d) %s', [ExtractFileName(LFile),
          LM.Diags[LIdx].Line, LM.Diags[LIdx].Col, LM.Diags[LIdx].Msg]);
        if not LSeen.TryGetValue(LKey, LCount) then
          LCount := 0;
        LSeen.AddOrSetValue(LKey, LCount + 1);
        if (LCount = 1) and not GExempt.ContainsKey(AProbe + #9 + LKey) then
          Result := Result + #13#10'      reported twice: ' + LKey;
      end;
    end;
  finally
    LSeen.Free;
  end;
end;

initialization

finalization
  GExempt.Free;

end.
