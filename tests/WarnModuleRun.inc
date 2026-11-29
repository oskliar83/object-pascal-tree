{ The step every probe of a hints / warnings suite takes after its full
  analysis: an EDIT and an INCREMENTAL pass, as a host makes them - the other
  units' text demoted (DemoteText, what a memory-lean host does after a
  build), the root edited in a buffer (a comment at the end of its last line: no
  line moves) and AnalyzeModuleOnly. The rows must be the ones the full
  analysis gave: '' then, the difference or the refusal otherwise.

  Why it is here: the checks of the hintuse stage read other units' text (a
  constant's initializer, a property's specifiers, an inline routine's body),
  and a module run meets those units demoted - an access violation in a
  release build until 0.226.7, which no suite saw because each analyzed its
  probes once, in full.

  Included by each suite after its own ProjectRows and Same. }
function ModuleRunDiff(AProj: TPasSemaProject; const ARoot: string): string;
var
  LBefore, LAfter: TArray<string>;
  LId, LEnd: Integer;
  LText: string;
begin
  LBefore := ProjectRows(AProj, '');
  LId := AProj.ModelIdOf(ARoot);
  if (LId < 0) or (AProj.Model(LId) = nil) or
     (Length(AProj.Model(LId).Tree.Source.Files) = 0) then
    Exit(' - the root has no model');
  // At the end of the last line: a row said for the line past the file's
  // end (W1079, a class completed at the end of file) stays where it was.
  LText := AProj.Model(LId).Tree.Source.Files[0].Source;
  LEnd := Length(LText.TrimRight);
  Insert(' // edited', LText, LEnd + 1);
  AProj.DemoteText([ARoot]);
  AProj.SetBuffer(ARoot, LText, 1);
  if not AProj.AnalyzeModuleOnly(ARoot) then
    Exit(' - the module run was refused: ' + AProj.StageTimings);
  LAfter := ProjectRows(AProj, '');
  if not Same(LBefore, LAfter, Result) then
    Result := StringReplace(StringReplace(Result, 'only dcc:', 'only the full run:',
      [rfReplaceAll]), 'only pastree:', 'only the module run:', [rfReplaceAll]);
end;
