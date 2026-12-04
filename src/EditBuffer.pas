unit EditBuffer;

{ Bytes alterados e ainda não gravados (mapa offset -> byte novo), com
  desfazer/refazer ilimitado. Só sobrescrita: o tamanho do disco é fixo.
  Operações em grupo (preencher, colar, restaurar backup) desfazem num
  passo só. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, Generics.Collections, Generics.Defaults, UI.Contracts;

type
  TEditChange = record
    Offset: Int64;
    HadOld: Boolean;
    OldValue: Byte;
    NewValue: Byte;
  end;
  TEditGroup = TArray<TEditChange>;

  TEditBuffer = class(TInterfacedObject, IEditBuffer)
  private
    FBytes: TDictionary<Int64, Byte>;
    FUndo, FRedo: TStack<TEditGroup>;
    FGroup: TList<TEditChange>;
    FGroupDepth: Integer;
    procedure PushGroup(const G: TEditGroup);
  public
    constructor Create;
    destructor Destroy; override;
    function IsModified(Offset: Int64): Boolean;
    function TryGetByte(Offset: Int64; out Value: Byte): Boolean;
    procedure SetByte(Offset: Int64; Value: Byte);
    procedure BeginGroup;
    procedure EndGroup;
    function CanUndo: Boolean;
    function CanRedo: Boolean;
    procedure Undo;
    procedure Redo;
    function ModifiedCount: Integer;
    function ModifiedSectors(SectorSize: Cardinal): TArray<Int64>;
    procedure Clear;
  end;

{ Passo 1 do Salvar: cada setor alterado, inteiro, com o conteúdo atual
  (Before) e o novo (After = Before + bytes pendentes). No último setor de
  um arquivo cujo tamanho não é múltiplo do setor, o trecho depois do fim
  vem zerado nos dois (a gravação não passa do fim do arquivo).
  False se um setor está ilegível (BadLBA): nada deve ser gravado. }
function CollectChanges(const Source: IDiskSource; const Edits: IEditBuffer;
  out Changes: TArray<TSectorChange>; out BadLBA: Int64): Boolean;

implementation

uses
  Math;

function CollectChanges(const Source: IDiskSource; const Edits: IEditBuffer;
  out Changes: TArray<TSectorChange>; out BadLBA: Int64): Boolean;
var
  SS: Cardinal;
  LBAs: TArray<Int64>;
  Got: TBytes;
  I, K, N: Integer;
  Base: Int64;
  B: Byte;
begin
  Changes := nil;
  BadLBA := -1;
  SS := Source.SectorSize;
  LBAs := Edits.ModifiedSectors(SS);
  SetLength(Changes, Length(LBAs));
  for I := 0 to High(LBAs) do
  begin
    Base := LBAs[I] * SS;
    Got := nil;
    if not Source.ReadBytes(Base, SS, Got) then
    begin
      BadLBA := LBAs[I];
      Changes := nil;
      Exit(False);
    end;
    N := Min(Length(Got), Integer(SS));   // menor que SS só no fim do arquivo
    Changes[I].LBA := LBAs[I];
    SetLength(Changes[I].Before, SS);
    FillChar(Changes[I].Before[0], SS, 0);
    if N > 0 then
      Move(Got[0], Changes[I].Before[0], N);
    Changes[I].After := Copy(Changes[I].Before);
    for K := 0 to N - 1 do
      if Edits.TryGetByte(Base + K, B) then
        Changes[I].After[K] := B;
  end;
  Result := True;
end;

constructor TEditBuffer.Create;
begin
  inherited;
  FBytes := TDictionary<Int64, Byte>.Create;
  FUndo := TStack<TEditGroup>.Create;
  FRedo := TStack<TEditGroup>.Create;
  FGroup := TList<TEditChange>.Create;
end;

destructor TEditBuffer.Destroy;
begin
  FBytes.Free;
  FUndo.Free;
  FRedo.Free;
  FGroup.Free;
  inherited;
end;

procedure TEditBuffer.PushGroup(const G: TEditGroup);
begin
  if Length(G) = 0 then Exit;
  FUndo.Push(G);
  FRedo.Clear;
end;

function TEditBuffer.IsModified(Offset: Int64): Boolean;
begin
  Result := FBytes.ContainsKey(Offset);
end;

function TEditBuffer.TryGetByte(Offset: Int64; out Value: Byte): Boolean;
begin
  Result := FBytes.TryGetValue(Offset, Value);
end;

procedure TEditBuffer.SetByte(Offset: Int64; Value: Byte);
var
  C: TEditChange;
  G: TEditGroup;
begin
  C.Offset := Offset;
  C.OldValue := 0;
  C.HadOld := FBytes.TryGetValue(Offset, C.OldValue);
  C.NewValue := Value;
  FBytes.AddOrSetValue(Offset, Value);
  if FGroupDepth > 0 then
    FGroup.Add(C)
  else
  begin
    SetLength(G, 1);
    G[0] := C;
    PushGroup(G);
  end;
end;

procedure TEditBuffer.BeginGroup;
begin
  if FGroupDepth = 0 then
    FGroup.Clear;
  Inc(FGroupDepth);
end;

procedure TEditBuffer.EndGroup;
begin
  if FGroupDepth = 0 then Exit;
  Dec(FGroupDepth);
  if FGroupDepth = 0 then
  begin
    PushGroup(FGroup.ToArray);
    FGroup.Clear;
  end;
end;

function TEditBuffer.CanUndo: Boolean;
begin
  Result := (FGroupDepth = 0) and (FUndo.Count > 0);
end;

function TEditBuffer.CanRedo: Boolean;
begin
  Result := (FGroupDepth = 0) and (FRedo.Count > 0);
end;

procedure TEditBuffer.Undo;
var
  G: TEditGroup;
  I: Integer;
begin
  if not CanUndo then Exit;
  G := FUndo.Pop;
  // ordem inversa: o mesmo byte pode aparecer mais de uma vez no grupo
  for I := High(G) downto 0 do
    if G[I].HadOld then
      FBytes.AddOrSetValue(G[I].Offset, G[I].OldValue)
    else
      FBytes.Remove(G[I].Offset);
  FRedo.Push(G);
end;

procedure TEditBuffer.Redo;
var
  G: TEditGroup;
  I: Integer;
begin
  if not CanRedo then Exit;
  G := FRedo.Pop;
  for I := 0 to High(G) do
    FBytes.AddOrSetValue(G[I].Offset, G[I].NewValue);
  FUndo.Push(G);
end;

function TEditBuffer.ModifiedCount: Integer;
begin
  Result := FBytes.Count;
end;

function TEditBuffer.ModifiedSectors(SectorSize: Cardinal): TArray<Int64>;
var
  Seen: TDictionary<Int64, Boolean>;
  L: TList<Int64>;
  Off, LBA: Int64;
begin
  if SectorSize = 0 then SectorSize := 512;
  Seen := TDictionary<Int64, Boolean>.Create;
  L := TList<Int64>.Create;
  try
    for Off in FBytes.Keys do
    begin
      LBA := Off div SectorSize;
      if not Seen.ContainsKey(LBA) then
      begin
        Seen.Add(LBA, True);
        L.Add(LBA);
      end;
    end;
    L.Sort;
    Result := L.ToArray;
  finally
    Seen.Free;
    L.Free;
  end;
end;

procedure TEditBuffer.Clear;
begin
  FBytes.Clear;
  FUndo.Clear;
  FRedo.Clear;
  FGroup.Clear;
  FGroupDepth := 0;
end;

end.
