unit UI.Mock;

{ Implementações FALSAS dos contratos de UI.Contracts, só para a interface
  rodar e ser demonstrada sem o backend. Substituir pelas classes reais
  (DiskSource.pas, EditBuffer.pas, Navigation.pas, Templates.*.pas). }

interface

uses
  System.SysUtils, System.Classes, System.Math, System.Generics.Collections,
  UI.Contracts;

type
  { Disco sintético de 2 TB: MBR no LBA 0, NTFS no LBA 2048,
    setor ilegível no LBA 1000. Nada é alocado: os bytes são gerados. }
  TMockDiskSource = class(TInterfacedObject, IDiskSource)
  private
    FName: string;
    FSize: Int64;
    FShift: Int64;   // > 0 simula um volume: offset 0 = início da partição
    procedure FillSector(LBA: Int64; var S: TBytes);
  public
    constructor Create(const AName: string; ASize: Int64; AShift: Int64 = 0);
    function DisplayName: string;
    function Size: Int64;
    function SectorSize: Cardinal;
    function IsReadOnly: Boolean;
    function ReadBytes(Offset: Int64; Count: Integer; var Buffer: TBytes): Boolean;
  end;

  { Arquivo-imagem somente leitura (.img/.dd/.bin). }
  TMockImageFileSource = class(TInterfacedObject, IDiskSource)
  private
    FFileName: string;
    FStream: TFileStream;
  public
    constructor Create(const AFileName: string);
    destructor Destroy; override;
    function DisplayName: string;
    function Size: Int64;
    function SectorSize: Cardinal;
    function IsReadOnly: Boolean;
    function ReadBytes(Offset: Int64; Count: Integer; var Buffer: TBytes): Boolean;
  end;

  TMockEditBuffer = class(TInterfacedObject, IEditBuffer)
  private type
    TChange = record
      Offset: Int64;
      HadOld: Boolean;
      OldValue: Byte;
      NewValue: Byte;
    end;
  private
    FBytes: TDictionary<Int64, Byte>;
    FUndo, FRedo: TStack<TChange>;
    procedure Apply(Offset: Int64; Had: Boolean; Value: Byte);
  public
    constructor Create;
    destructor Destroy; override;
    function IsModified(Offset: Int64): Boolean;
    function TryGetByte(Offset: Int64; out Value: Byte): Boolean;
    procedure SetByte(Offset: Int64; Value: Byte);
    function CanUndo: Boolean;
    function CanRedo: Boolean;
    procedure Undo;
    procedure Redo;
    function ModifiedCount: Integer;
    function ModifiedSectors(SectorSize: Cardinal): TArray<Int64>;
    procedure Clear;
  end;

  TMockNavigation = class(TInterfacedObject, INavigation)
  private
    FBack, FForward: TStack<Int64>;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Push(Offset: Int64);
    function CanBack: Boolean;
    function CanForward: Boolean;
    function Back(Current: Int64): Int64;
    function Forward(Current: Int64): Int64;
  end;

  TDemoMBRTemplate = class(TInterfacedObject, ITemplate)
    function Name: string;
    function Size: Integer;
    function Parse(const Data: TBytes; BaseOffset: Int64): TTemplateNode;
  end;

  TDemoNTFSBootTemplate = class(TInterfacedObject, ITemplate)
    function Name: string;
    function Size: Integer;
    function Parse(const Data: TBytes; BaseOffset: Int64): TTemplateNode;
  end;

function MockListDisks: TArray<TDiskInfo>;
function MockTemplates: TArray<ITemplate>;

{ Busca simples em blocos de 1 MB (substitui SearchEngine.pas).
  RangeHi é exclusivo. Retorna o offset ou -1. }
function MockSearch(const Src: IDiskSource; const Pat: TBytes; FoldCase: Boolean;
  Start, RangeLo, RangeHi: Int64; Backward: Boolean; Cancel: PBoolean;
  const Report: TProc<Double>): Int64;

{ Backup .dbk: 'DBK1', tamanho do setor, quantidade e, para cada setor,
  LBA (Int64) + bytes originais. }
procedure MockWriteBackup(const FileName: string; SectorSize: Cardinal;
  const Changes: TArray<TSectorChange>);
{ Lê o backup; o conteúdo salvo volta em After (para virar alteração pendente). }
function MockReadBackup(const FileName: string; out SectorSize: Cardinal): TArray<TSectorChange>;
{ Gravação simulada: o backend real faz lock, grava, relê e compara. }
function MockCommit(const Src: IDiskSource; const Changes: TArray<TSectorChange>;
  out ErrorMsg: string): Boolean;

implementation

const
  SECTOR = 512;
  PART1_LBA = 2048;
  PART1_SECTORS = 204800;
  BAD_LBA = 1000;

function U16(const D: TBytes; P: Integer): Word;
begin
  Result := D[P] or (D[P + 1] shl 8);
end;

function U32(const D: TBytes; P: Integer): Cardinal;
begin
  Result := Cardinal(D[P]) or (Cardinal(D[P + 1]) shl 8) or
    (Cardinal(D[P + 2]) shl 16) or (Cardinal(D[P + 3]) shl 24);
end;

function U64(const D: TBytes; P: Integer): Int64;
begin
  Result := Int64(U32(D, P)) or (Int64(U32(D, P + 4)) shl 32);
end;

procedure Put32(var D: TBytes; P: Integer; V: Cardinal);
begin
  D[P] := V and $FF; D[P + 1] := (V shr 8) and $FF;
  D[P + 2] := (V shr 16) and $FF; D[P + 3] := (V shr 24) and $FF;
end;

procedure Put64(var D: TBytes; P: Integer; V: Int64);
begin
  Put32(D, P, Cardinal(V and $FFFFFFFF));
  Put32(D, P + 4, Cardinal(V shr 32));
end;

procedure PutStr(var D: TBytes; P: Integer; const S: AnsiString);
var
  I: Integer;
begin
  for I := 1 to Length(S) do
    D[P + I - 1] := Ord(S[I]);
end;

{ TMockDiskSource }

constructor TMockDiskSource.Create(const AName: string; ASize: Int64; AShift: Int64);
begin
  inherited Create;
  FName := AName;
  FSize := ASize;
  FShift := AShift;
end;

function TMockDiskSource.DisplayName: string;
begin
  Result := FName;
end;

function TMockDiskSource.Size: Int64;
begin
  Result := FSize;
end;

function TMockDiskSource.SectorSize: Cardinal;
begin
  Result := SECTOR;
end;

function TMockDiskSource.IsReadOnly: Boolean;
begin
  Result := False; // simula disco que permite ativar edição
end;

procedure TMockDiskSource.FillSector(LBA: Int64; var S: TBytes);
var
  I: Integer;
  Seed: Cardinal;
begin
  FillChar(S[0], SECTOR, 0);
  if LBA = 0 then
  begin
    // código de boot fictício
    Seed := $33C08ED0;
    for I := 0 to 439 do
    begin
      Seed := Seed * 1103515245 + 12345;
      S[I] := (Seed shr 16) and $FF;
    end;
    PutStr(S, 300, 'Invalid partition table'#0'Error loading operating system'#0);
    Put32(S, 440, $A1B2C3D4);
    // partição 1: ativa, NTFS
    S[446] := $80; S[446 + 4] := $07;
    Put32(S, 446 + 8, PART1_LBA);
    Put32(S, 446 + 12, PART1_SECTORS);
    // partição 2: NTFS, resto do disco (limitado a 32 bits)
    S[462 + 4] := $07;
    Put32(S, 462 + 8, PART1_LBA + PART1_SECTORS);
    Put32(S, 462 + 12, $FFFFFFFF - (PART1_LBA + PART1_SECTORS));
    S[510] := $55; S[511] := $AA;
  end
  else if LBA = PART1_LBA then
  begin
    S[0] := $EB; S[1] := $52; S[2] := $90;
    PutStr(S, 3, 'NTFS    ');
    S[11] := $00; S[12] := $02;          // 512 bytes/setor
    S[13] := 8;                           // setores/cluster
    S[21] := $F8;
    Put64(S, 40, PART1_SECTORS - 1);      // total de setores
    Put64(S, 48, 4096);                   // cluster da MFT
    Put64(S, 56, 2);                      // cluster da MFTMirr
    S[64] := $F6;                         // -10 => 1024 bytes/registro
    S[68] := $01;
    Put64(S, 72, $1234ABCD5678EF01);      // serial
    PutStr(S, 400, 'A disk read error occurred'#0'BOOTMGR is missing'#0);
    S[510] := $55; S[511] := $AA;
  end
  else if LBA = PART1_LBA + 4096 * 8 then
  begin
    PutStr(S, 0, 'FILE0');
    PutStr(S, 200, 'S'#0'D'#0'i'#0's'#0'k'#0' '#0'E'#0'd'#0'i'#0't'#0'o'#0'r'#0);
  end
  else if LBA = 50 then
    PutStr(S, 16, 'Disk Editor - disco sintetico de demonstracao (UI.Mock)')
  else if (LBA >= 100) and (LBA < 200) then
  begin
    Seed := Cardinal(LBA) * 2654435761;
    for I := 0 to SECTOR - 1 do
    begin
      Seed := Seed * 1103515245 + 12345;
      S[I] := (Seed shr 16) and $FF;
    end;
  end;
end;

function TMockDiskSource.ReadBytes(Offset: Int64; Count: Integer;
  var Buffer: TBytes): Boolean;
var
  Sec: TBytes;
  Pos: Int64;
  Done, InSec, N: Integer;
  LBA: Int64;
begin
  Result := True;
  if Offset + Count > FSize then
    Count := FSize - Offset;
  if Count < 0 then
    Count := 0;
  SetLength(Buffer, Count);
  SetLength(Sec, SECTOR);
  Done := 0;
  while Done < Count do
  begin
    Pos := FShift + Offset + Done;
    LBA := Pos div SECTOR;
    InSec := Pos mod SECTOR;
    N := SECTOR - InSec;
    if N > Count - Done then
      N := Count - Done;
    if LBA = BAD_LBA then
      Exit(False);
    FillSector(LBA, Sec);
    Move(Sec[InSec], Buffer[Done], N);
    Inc(Done, N);
  end;
end;

{ TMockImageFileSource }

constructor TMockImageFileSource.Create(const AFileName: string);
begin
  inherited Create;
  FFileName := AFileName;
  FStream := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyNone);
end;

destructor TMockImageFileSource.Destroy;
begin
  FStream.Free;
  inherited;
end;

function TMockImageFileSource.DisplayName: string;
begin
  Result := ExtractFileName(FFileName);
end;

function TMockImageFileSource.Size: Int64;
begin
  Result := FStream.Size;
end;

function TMockImageFileSource.SectorSize: Cardinal;
begin
  Result := SECTOR;
end;

function TMockImageFileSource.IsReadOnly: Boolean;
begin
  Result := True;
end;

function TMockImageFileSource.ReadBytes(Offset: Int64; Count: Integer;
  var Buffer: TBytes): Boolean;
begin
  if Offset + Count > FStream.Size then
    Count := FStream.Size - Offset;
  if Count < 0 then
    Count := 0;
  SetLength(Buffer, Count);
  TMonitor.Enter(FStream);   // a busca lê em outra thread
  try
    FStream.Position := Offset;
    Result := (Count = 0) or (FStream.Read(Buffer[0], Count) = Count);
  finally
    TMonitor.Exit(FStream);
  end;
end;

{ TMockEditBuffer }

constructor TMockEditBuffer.Create;
begin
  inherited;
  FBytes := TDictionary<Int64, Byte>.Create;
  FUndo := TStack<TChange>.Create;
  FRedo := TStack<TChange>.Create;
end;

destructor TMockEditBuffer.Destroy;
begin
  FBytes.Free;
  FUndo.Free;
  FRedo.Free;
  inherited;
end;

procedure TMockEditBuffer.Apply(Offset: Int64; Had: Boolean; Value: Byte);
begin
  if Had then
    FBytes.AddOrSetValue(Offset, Value)
  else
    FBytes.Remove(Offset);
end;

function TMockEditBuffer.IsModified(Offset: Int64): Boolean;
begin
  Result := FBytes.ContainsKey(Offset);
end;

function TMockEditBuffer.TryGetByte(Offset: Int64; out Value: Byte): Boolean;
begin
  Result := FBytes.TryGetValue(Offset, Value);
end;

procedure TMockEditBuffer.SetByte(Offset: Int64; Value: Byte);
var
  C: TChange;
begin
  C.Offset := Offset;
  C.HadOld := FBytes.TryGetValue(Offset, C.OldValue);
  C.NewValue := Value;
  FUndo.Push(C);
  FRedo.Clear;
  FBytes.AddOrSetValue(Offset, Value);
end;

function TMockEditBuffer.CanUndo: Boolean;
begin
  Result := FUndo.Count > 0;
end;

function TMockEditBuffer.CanRedo: Boolean;
begin
  Result := FRedo.Count > 0;
end;

procedure TMockEditBuffer.Undo;
var
  C: TChange;
begin
  if not CanUndo then Exit;
  C := FUndo.Pop;
  Apply(C.Offset, C.HadOld, C.OldValue);
  FRedo.Push(C);
end;

procedure TMockEditBuffer.Redo;
var
  C: TChange;
begin
  if not CanRedo then Exit;
  C := FRedo.Pop;
  Apply(C.Offset, True, C.NewValue);
  FUndo.Push(C);
end;

function TMockEditBuffer.ModifiedCount: Integer;
begin
  Result := FBytes.Count;
end;

function TMockEditBuffer.ModifiedSectors(SectorSize: Cardinal): TArray<Int64>;
var
  L: TList<Int64>;
  Off, LBA: Int64;
begin
  L := TList<Int64>.Create;
  try
    for Off in FBytes.Keys do
    begin
      LBA := Off div SectorSize;
      if not L.Contains(LBA) then
        L.Add(LBA);
    end;
    L.Sort;
    Result := L.ToArray;
  finally
    L.Free;
  end;
end;

procedure TMockEditBuffer.Clear;
begin
  FBytes.Clear;
  FUndo.Clear;
  FRedo.Clear;
end;

{ TMockNavigation }

constructor TMockNavigation.Create;
begin
  inherited;
  FBack := TStack<Int64>.Create;
  FForward := TStack<Int64>.Create;
end;

destructor TMockNavigation.Destroy;
begin
  FBack.Free;
  FForward.Free;
  inherited;
end;

procedure TMockNavigation.Push(Offset: Int64);
begin
  FBack.Push(Offset);
  FForward.Clear;
end;

function TMockNavigation.CanBack: Boolean;
begin
  Result := FBack.Count > 0;
end;

function TMockNavigation.CanForward: Boolean;
begin
  Result := FForward.Count > 0;
end;

function TMockNavigation.Back(Current: Int64): Int64;
begin
  FForward.Push(Current);
  Result := FBack.Pop;
end;

function TMockNavigation.Forward(Current: Int64): Int64;
begin
  FBack.Push(Current);
  Result := FForward.Pop;
end;

{ TDemoMBRTemplate }

function TDemoMBRTemplate.Name: string;
begin
  Result := 'Master Boot Record';
end;

function TDemoMBRTemplate.Size: Integer;
begin
  Result := 512;
end;

function TDemoMBRTemplate.Parse(const Data: TBytes; BaseOffset: Int64): TTemplateNode;
var
  I, P: Integer;
  Part, N: TTemplateNode;
  StartLBA: Cardinal;
begin
  Result := TTemplateNode.Create(Name, 0, 512, '');
  if Length(Data) < 512 then
  begin
    Result.ValueText := 'dados insuficientes';
    Result.Invalid := True;
    Exit;
  end;
  Result.Add('Bootstrap code', 0, 440, Format('%.2x %.2x %.2x %.2x ...',
    [Data[0], Data[1], Data[2], Data[3]]));
  Result.Add('Disk serial number', 440, 4, Format('%.8x', [U32(Data, 440)]));
  Result.Add('(reserved)', 444, 2, Format('%.4x', [U16(Data, 444)]));
  for I := 0 to 3 do
  begin
    P := 446 + I * 16;
    Part := Result.Add(Format('Partition %d', [I + 1]), P, 16, '');
    Part.Add('Active partition flag', P, 1, Format('0x%.2x', [Data[P]]));
    Part.Add('Start head', P + 1, 1, IntToStr(Data[P + 1]));
    Part.Add('File system ID', P + 4, 1, Format('0x%.2x', [Data[P + 4]]));
    Part.Add('End head', P + 5, 1, IntToStr(Data[P + 5]));
    StartLBA := U32(Data, P + 8);
    if StartLBA <> 0 then
      Part.Add('First sector', P + 8, 4, Format('%.0n', [StartLBA * 1.0]),
        Int64(StartLBA) * SECTOR)
    else
      Part.Add('First sector', P + 8, 4, '0');
    Part.Add('Total sectors', P + 12, 4, Format('%.0n', [U32(Data, P + 12) * 1.0]));
  end;
  N := Result.Add('Signature', 510, 2, Format('0x%.4x', [U16(Data, 510)]));
  N.Invalid := U16(Data, 510) <> $AA55;
  if N.Invalid then
    N.ValueText := N.ValueText + ' (inválido)';
end;

{ TDemoNTFSBootTemplate }

function TDemoNTFSBootTemplate.Name: string;
begin
  Result := 'NTFS Boot Sector';
end;

function TDemoNTFSBootTemplate.Size: Integer;
begin
  Result := 512;
end;

function TDemoNTFSBootTemplate.Parse(const Data: TBytes; BaseOffset: Int64): TTemplateNode;
var
  Oem: string;
  I, BPS, SPC: Integer;
  ClusterBytes, MftClu: Int64;
  N: TTemplateNode;
begin
  Result := TTemplateNode.Create(Name, 0, 512, '');
  if Length(Data) < 512 then
  begin
    Result.Invalid := True;
    Result.ValueText := 'dados insuficientes';
    Exit;
  end;
  Oem := '';
  for I := 3 to 10 do
    Oem := Oem + Char(Data[I]);
  N := Result.Add('OEM ID', 3, 8, Oem);
  N.Invalid := Trim(Oem) <> 'NTFS';
  BPS := U16(Data, 11);
  SPC := Data[13];
  Result.Add('Bytes per sector', 11, 2, IntToStr(BPS));
  Result.Add('Sectors per cluster', 13, 1, IntToStr(SPC));
  Result.Add('Media descriptor', 21, 1, Format('0x%.2x', [Data[21]]));
  Result.Add('Total sectors', 40, 8, Format('%.0n', [U64(Data, 40) * 1.0]));
  ClusterBytes := Int64(BPS) * SPC;
  MftClu := U64(Data, 48);
  if (ClusterBytes > 0) and (BaseOffset + MftClu * ClusterBytes > 0) then
    Result.Add('MFT cluster', 48, 8, Format('%.0n', [MftClu * 1.0]),
      BaseOffset + MftClu * ClusterBytes)
  else
    Result.Add('MFT cluster', 48, 8, 'inválido').Invalid := True;
  Result.Add('MFTMirr cluster', 56, 8, Format('%.0n', [U64(Data, 56) * 1.0]),
    BaseOffset + U64(Data, 56) * ClusterBytes);
  if ShortInt(Data[64]) < 0 then
    Result.Add('MFT record size', 64, 1, Format('%d bytes', [1 shl (-ShortInt(Data[64]))]))
  else
    Result.Add('MFT record size', 64, 1, Format('%d clusters', [Data[64]]));
  Result.Add('Volume serial', 72, 8, IntToHex(U64(Data, 72), 16));
  N := Result.Add('Signature', 510, 2, Format('0x%.4x', [U16(Data, 510)]));
  N.Invalid := U16(Data, 510) <> $AA55;
end;

function MockListDisks: TArray<TDiskInfo>;
begin
  SetLength(Result, 3);
  Result[0].Path := '\\.\PhysicalDrive0';
  Result[0].Model := 'Disco sintético (demo)';
  Result[0].Size := Int64(2) * 1024 * 1024 * 1024 * 1024;
  Result[0].SectorSize := 512;
  Result[0].Scheme := 'MBR';
  Result[0].Partitions := 'NTFS (100 MB), NTFS';
  Result[0].IsSystem := True;

  Result[1].Path := '\\.\PhysicalDrive1';
  Result[1].Model := 'Pendrive sintético (demo)';
  Result[1].Size := Int64(16) * 1024 * 1024 * 1024;
  Result[1].SectorSize := 512;
  Result[1].Scheme := 'MBR';
  Result[1].Partitions := 'FAT32';
  Result[1].IsSystem := False;

  Result[2].Path := '\\.\C:';
  Result[2].Model := 'Volume C: (demo)';
  Result[2].Size := Int64(PART1_SECTORS) * SECTOR;
  Result[2].SectorSize := 512;
  Result[2].Scheme := '-';
  Result[2].Partitions := 'NTFS';
  Result[2].IsSystem := True;
end;

function MockSearch(const Src: IDiskSource; const Pat: TBytes; FoldCase: Boolean;
  Start, RangeLo, RangeHi: Int64; Backward: Boolean; Cancel: PBoolean;
  const Report: TProc<Double>): Int64;
const
  BLOCK = 1024 * 1024;
var
  PL, I, J, Len: Integer;
  Pos, BStart, BEnd, EndPos, Total: Int64;
  Buf, P: TBytes;

  function Fold(B: Byte): Byte;
  begin
    if FoldCase and (B >= Ord('A')) and (B <= Ord('Z')) then
      Result := B + 32
    else
      Result := B;
  end;

  function MatchAt(Idx: Integer): Boolean;
  var
    K: Integer;
  begin
    for K := 0 to PL - 1 do
      if Fold(Buf[Idx + K]) <> P[K] then
        Exit(False);
    Result := True;
  end;

begin
  Result := -1;
  PL := Length(Pat);
  if (PL = 0) or (Src = nil) then Exit;
  SetLength(P, PL);
  for I := 0 to PL - 1 do
    P[I] := Fold(Pat[I]);
  RangeHi := Min(RangeHi, Src.Size);
  Total := Max(Int64(1), RangeHi - RangeLo);

  if not Backward then
  begin
    Pos := Max(Start, RangeLo);
    while Pos + PL <= RangeHi do
    begin
      if Cancel^ then Exit;
      // sobrepõe PL-1 bytes para achar padrão que atravessa dois blocos
      Len := Min(Int64(BLOCK) + PL - 1, RangeHi - Pos);
      if Src.ReadBytes(Pos, Len, Buf) then
        for J := 0 to Length(Buf) - PL do
          if MatchAt(J) then
            Exit(Pos + J);
      Inc(Pos, BLOCK);
      Report((Pos - RangeLo) / Total);
    end;
  end
  else
  begin
    EndPos := Min(Start, RangeHi);   // casamentos devem começar antes daqui
    while EndPos > RangeLo do
    begin
      if Cancel^ then Exit;
      BStart := Max(RangeLo, EndPos - BLOCK);
      BEnd := Min(EndPos + PL - 1, RangeHi);
      if Src.ReadBytes(BStart, BEnd - BStart, Buf) then
        for J := Length(Buf) - PL downto 0 do
          if (BStart + J < EndPos) and MatchAt(J) then
            Exit(BStart + J);
      EndPos := BStart;
      Report(1 - (EndPos - RangeLo) / Total);
    end;
  end;
end;

const
  DBK_MAGIC: array[0..3] of AnsiChar = ('D', 'B', 'K', '1');

procedure MockWriteBackup(const FileName: string; SectorSize: Cardinal;
  const Changes: TArray<TSectorChange>);
var
  FS: TFileStream;
  N: Integer;
  C: TSectorChange;
begin
  FS := TFileStream.Create(FileName, fmCreate);
  try
    FS.WriteBuffer(DBK_MAGIC, 4);
    FS.WriteBuffer(SectorSize, SizeOf(SectorSize));
    N := Length(Changes);
    FS.WriteBuffer(N, SizeOf(N));
    for C in Changes do
    begin
      if Cardinal(Length(C.Before)) <> SectorSize then
        raise Exception.CreateFmt('Setor %d com tamanho inesperado.', [C.LBA]);
      FS.WriteBuffer(C.LBA, SizeOf(C.LBA));
      FS.WriteBuffer(C.Before[0], SectorSize);
    end;
  finally
    FS.Free;
  end;
end;

function MockReadBackup(const FileName: string; out SectorSize: Cardinal): TArray<TSectorChange>;
var
  FS: TFileStream;
  Magic: array[0..3] of AnsiChar;
  N, I: Integer;
begin
  FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    FS.ReadBuffer(Magic, 4);
    if not CompareMem(@Magic, @DBK_MAGIC, 4) then
      raise Exception.Create('Arquivo não é um backup .dbk.');
    FS.ReadBuffer(SectorSize, SizeOf(SectorSize));
    FS.ReadBuffer(N, SizeOf(N));
    if (SectorSize = 0) or (SectorSize > 65536) or (N < 0) or
      (Int64(N) * (8 + SectorSize) > FS.Size - FS.Position) then
      raise Exception.Create('Backup .dbk corrompido.');
    SetLength(Result, N);
    for I := 0 to N - 1 do
    begin
      FS.ReadBuffer(Result[I].LBA, SizeOf(Int64));
      SetLength(Result[I].After, SectorSize);
      FS.ReadBuffer(Result[I].After[0], SectorSize);
    end;
  finally
    FS.Free;
  end;
end;

function MockCommit(const Src: IDiskSource; const Changes: TArray<TSectorChange>;
  out ErrorMsg: string): Boolean;
begin
  ErrorMsg := '';
  if Src.IsReadOnly then
  begin
    ErrorMsg := 'A origem está aberta em somente leitura.';
    Exit(False);
  end;
  Result := True;  // simulado: nada é gravado de verdade
end;

function MockTemplates: TArray<ITemplate>;
begin
  SetLength(Result, 2);
  Result[0] := TDemoMBRTemplate.Create;
  Result[1] := TDemoNTFSBootTemplate.Create;
end;

end.
