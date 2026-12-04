unit TestHelpers;

{ Apoio aos testes: dispositivo em memória (com setores ruins e contador
  de leituras), leitor TReadFunc sobre um IDiskSource e busca de nós na
  árvore dos templates. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, Generics.Collections, UI.Contracts, SectorDevice, DiskSource;

type
  TMemDevice = class(TSectorDevice)
  private
    FData: TBytes;
    FBad: TList<Int64>;
    FWriteOpen: Boolean;
    FReadCalls: Integer;
    FFailWrites: Boolean;
    FCorruptVerify: Boolean;
  public
    constructor Create(ASize: Int64; ASectorSize: Cardinal = 512);
    destructor Destroy; override;
    function ReadSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean; override;
    function OpenWrite(out ErrorMsg: string): Boolean; override;
    procedure CloseWrite; override;
    function WriteOpened: Boolean; override;
    function WriteSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean; override;
    function VerifyRead(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean; override;
    procedure MarkBad(LBA: Int64);
    property Data: TBytes read FData;
    property ReadCalls: Integer read FReadCalls write FReadCalls;
    property FailWrites: Boolean read FFailWrites write FFailWrites;
    property CorruptVerify: Boolean read FCorruptVerify write FCorruptVerify;
  end;

  { TReadFunc (of object) sobre um IDiskSource. }
  TSrcReader = class
  public
    Src: IDiskSource;
    constructor Create(const ASrc: IDiskSource);
    function Read(Off: Int64; Count: Integer; out Data: TBytes): Boolean;
  end;

function FindNode(Root: TTemplateNode; const Name: string): TTemplateNode;
{ Algum nó (inclusive a raiz) marcado como inválido? }
function AnyInvalid(Root: TTemplateNode): Boolean;
function ReadAll(const Src: IDiskSource; Off: Int64; Count: Integer): TBytes;
function TempFile(const Prefix: string): string;
procedure WriteFileBytes(const FileName: string; const B: TBytes);
function ReadFileBytes(const FileName: string): TBytes;

implementation

uses
  Classes;

{ TMemDevice }

constructor TMemDevice.Create(ASize: Int64; ASectorSize: Cardinal);
begin
  inherited Create;
  FPath := 'MEM';
  FName := 'memória';
  FKind := skImage;
  FSize := ASize;
  FSectorSize := ASectorSize;
  FPhysicalSectorSize := ASectorSize;
  SetLength(FData, ASize);
  if ASize > 0 then
    FillChar(FData[0], ASize, 0);
  FBad := TList<Int64>.Create;
end;

destructor TMemDevice.Destroy;
begin
  FBad.Free;
  inherited;
end;

procedure TMemDevice.MarkBad(LBA: Int64);
begin
  FBad.Add(LBA);
end;

function TMemDevice.ReadSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean;
var
  I: Integer;
  P: PByte;
  Off: Int64;
  N: Int64;
begin
  Inc(FReadCalls);
  Result := True;
  P := Buf;
  for I := 0 to Integer(Count) - 1 do
  begin
    FillChar(P^, FSectorSize, 0);
    Off := (LBA + I) * FSectorSize;
    if FBad.Contains(LBA + I) then
      Result := False
    else if Off < FSize then
    begin
      N := FSize - Off;
      if N > FSectorSize then N := FSectorSize;
      Move(FData[Off], P^, N);
    end;
    Inc(P, FSectorSize);
  end;
end;

function TMemDevice.OpenWrite(out ErrorMsg: string): Boolean;
begin
  ErrorMsg := '';
  FWriteOpen := True;
  Result := True;
end;

procedure TMemDevice.CloseWrite;
begin
  FWriteOpen := False;
end;

function TMemDevice.WriteOpened: Boolean;
begin
  Result := FWriteOpen;
end;

function TMemDevice.WriteSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean;
begin
  Result := False;
  if not FWriteOpen or FFailWrites or (LBA < 0) or
    ((LBA + Count) * FSectorSize > FSize) then Exit;
  Move(Buf^, FData[LBA * FSectorSize], Count * FSectorSize);
  Result := True;
end;

function TMemDevice.VerifyRead(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean;
begin
  Result := ReadSectors(LBA, Count, Buf);
  if FCorruptVerify then
    PByte(Buf)^ := PByte(Buf)^ xor $FF;   // simula gravação que não "pegou"
end;

{ TSrcReader }

constructor TSrcReader.Create(const ASrc: IDiskSource);
begin
  inherited Create;
  Src := ASrc;
end;

function TSrcReader.Read(Off: Int64; Count: Integer; out Data: TBytes): Boolean;
begin
  Data := nil;
  Result := Src.ReadBytes(Off, Count, Data) and (Length(Data) = Count);
end;

{ funções }

function FindNode(Root: TTemplateNode; const Name: string): TTemplateNode;
var
  I: Integer;
begin
  Result := nil;
  if Root = nil then Exit;
  if Root.Name = Name then Exit(Root);
  for I := 0 to Root.Children.Count - 1 do
  begin
    Result := FindNode(Root.Children[I], Name);
    if Result <> nil then Exit;
  end;
end;

function AnyInvalid(Root: TTemplateNode): Boolean;
var
  I: Integer;
begin
  if Root = nil then Exit(False);
  if Root.Invalid then Exit(True);
  for I := 0 to Root.Children.Count - 1 do
    if AnyInvalid(Root.Children[I]) then Exit(True);
  Result := False;
end;

function ReadAll(const Src: IDiskSource; Off: Int64; Count: Integer): TBytes;
begin
  Result := nil;
  if not Src.ReadBytes(Off, Count, Result) then
    raise Exception.CreateFmt('leitura falhou em %d', [Off]);
end;

function TempFile(const Prefix: string): string;
begin
  Result := IncludeTrailingPathDelimiter(GetTempDir(False)) +
    Format('%s_%d_%d.img', [Prefix, GetProcessID, Random(1000000)]);
end;

procedure WriteFileBytes(const FileName: string; const B: TBytes);
var
  F: TFileStream;
begin
  F := TFileStream.Create(FileName, fmCreate);
  try
    if Length(B) > 0 then
      F.WriteBuffer(B[0], Length(B));
  finally
    F.Free;
  end;
end;

function ReadFileBytes(const FileName: string): TBytes;
var
  F: TFileStream;
begin
  Result := nil;
  F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, F.Size);
    if F.Size > 0 then
      F.ReadBuffer(Result[0], F.Size);
  finally
    F.Free;
  end;
end;

end.
