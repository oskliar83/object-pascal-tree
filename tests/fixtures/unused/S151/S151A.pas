unit S151A;
interface
type
  TBase = class
    function M(X: Integer): Integer; overload;
    function P(X: Integer): Integer;
  end;
  TDerived = class(TBase)
    function M(const S: string): Integer; overload;
    function P(const S: string): Integer;
  end;
implementation
function TBase.M(X: Integer): Integer; begin Result := X; end;
function TBase.P(X: Integer): Integer; begin Result := X; end;
function TDerived.M(const S: string): Integer; begin Result := Length(S); end;
function TDerived.P(const S: string): Integer; begin Result := Length(S); end;
var D: TDerived; B: TBase;
initialization
  D := TDerived.Create;
  B := D;
  if D.M(1) + B.P(2) <> 3 then Halt(3);
  D.Free;
end.
