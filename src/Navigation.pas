unit Navigation;

{ Histórico Voltar/Avançar: pilha de posições alimentada por saltos,
  links de templates e resultados de busca. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, Generics.Collections, UI.Contracts;

type
  TNavigation = class(TInterfacedObject, INavigation)
  private
    FBack, FForward: TList<Int64>;
  public
    const MAX_HISTORY = 1000;
    constructor Create;
    destructor Destroy; override;
    procedure Push(Offset: Int64);
    function CanBack: Boolean;
    function CanForward: Boolean;
    function Back(Current: Int64): Int64;
    function Forward(Current: Int64): Int64;
  end;

implementation

constructor TNavigation.Create;
begin
  inherited;
  FBack := TList<Int64>.Create;
  FForward := TList<Int64>.Create;
end;

destructor TNavigation.Destroy;
begin
  FBack.Free;
  FForward.Free;
  inherited;
end;

procedure TNavigation.Push(Offset: Int64);
begin
  // não repete a mesma posição seguida
  if (FBack.Count > 0) and (FBack.Last = Offset) then
  begin
    FForward.Clear;
    Exit;
  end;
  FBack.Add(Offset);
  if FBack.Count > MAX_HISTORY then
    FBack.Delete(0);
  FForward.Clear;
end;

function TNavigation.CanBack: Boolean;
begin
  Result := FBack.Count > 0;
end;

function TNavigation.CanForward: Boolean;
begin
  Result := FForward.Count > 0;
end;

function TNavigation.Back(Current: Int64): Int64;
begin
  if FBack.Count = 0 then Exit(Current);
  FForward.Add(Current);
  Result := FBack.Last;
  FBack.Delete(FBack.Count - 1);
end;

function TNavigation.Forward(Current: Int64): Int64;
begin
  if FForward.Count = 0 then Exit(Current);
  FBack.Add(Current);
  Result := FForward.Last;
  FForward.Delete(FForward.Count - 1);
end;

end.
