unit TestPhys;

{ Testes dos três ajustes pedidos:
  - posição no disco físico (PhysMap): conta cluster -> volume -> disco,
    busca do trecho, arquivo real no disco do Windows (NTFS), arquivo
    residente na MFT, arquivo vazio, volume do sistema;
  - salvar no arquivo (CollectChanges + Commit), inclusive o último setor
    incompleto de um arquivo e setor ilegível;
  - detecção de discos (resumo da lista).
  Nada exige administrador nem grava em disco físico. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, Classes, fpcunit, testregistry, UI.Contracts, SectorDevice, DiskSource,
  DiskApi, DiskEnum, EditBuffer, PhysMap, TestHelpers;

type
  TPhysMapTest = class(TTestCase)
  private
    FFiles: TStringList;
    function NewFile(Size: Integer): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure NtfsExtentsToDisk;
    procedure FatAreaBase;
    procedure AdjacentExtentsMerge;
    procedure LinearMapAndLBA;
    procedure MapsRealFile;
    procedure SmallFileIsResident;
    procedure EmptyFile;
    procedure MissingFileHasNote;
    procedure SystemVolumeStartsInsideDisk;
  end;

  TSaveToFileTest = class(TTestCase)
  private
    FFile: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure SavesEditsIntoFile;
    procedure PartialLastSectorOfFile;
    procedure BadSectorStopsSave;
  end;

  TScanTest = class(TTestCase)
  published
    procedure SummaryText;
    procedure SummaryOfRealScan;
  end;

implementation

function Ext(Vcn, Count, Lcn: Int64): TClusterExtent;
begin
  Result.Vcn := Vcn;
  Result.Count := Count;
  Result.Lcn := Lcn;
end;

function Pattern(Size: Integer): TBytes;
var
  I: Integer;
begin
  SetLength(Result, Size);
  for I := 0 to Size - 1 do
    Result[I] := Byte(I mod 251);
end;

{ ---- PhysMap ---- }

procedure TPhysMapTest.SetUp;
begin
  FFiles := TStringList.Create;
end;

procedure TPhysMapTest.TearDown;
var
  F: string;
begin
  for F in FFiles do
    if FileExists(F) then DeleteFile(F);
  FFiles.Free;
end;

function TPhysMapTest.NewFile(Size: Integer): string;
begin
  Result := ChangeFileExt(TempFile('phys'), '.dat');
  WriteFileBytes(Result, Pattern(Size));
  FFiles.Add(Result);
end;

procedure TPhysMapTest.NtfsExtentsToDisk;
const
  CS = 4096;
  VOL = 1048576;          // partição começa no LBA 2048
var
  M: TPhysMap;
begin
  M := NoMap;
  M.Kind := pkMapped;
  M.DiskSectorSize := 512;
  // 16 clusters no LCN 100, 33 no LCN 5000, 25 esparsos
  M.Runs := RunsFromExtents([Ext(0, 16, 100), Ext(16, 33, 5000), Ext(49, 25, -1)],
    CS, 0, VOL);
  AssertEquals(3, Length(M.Runs));
  AssertEquals('byte 0 = início do LCN 100', VOL + 100 * CS, M.ToDisk(0));
  AssertEquals(VOL + 100 * CS + 65535, M.ToDisk(65535));
  AssertEquals('segundo fragmento', VOL + 5000 * CS, M.ToDisk(16 * CS));
  AssertEquals(VOL + 5000 * CS + 10, M.ToDisk(16 * CS + 10));
  AssertEquals('trecho esparso não tem setor', -1, M.ToDisk(49 * CS + 1));
  AssertEquals('depois do fim', -1, M.ToDisk(74 * CS));
  AssertEquals(-1, M.ToDisk(-1));
  AssertEquals('LBA no disco', (VOL + 100 * CS) div 512, M.DiskLBA(0));
end;

procedure TPhysMapTest.FatAreaBase;
const
  CS = 32768;
  VOL = 8192 * 512;       // cartão SD: partição no LBA 8192
var
  M: TPhysMap;
  DataStart: Int64;
begin
  // FAT32: reservados 32 setores + 2 FATs de 7.640 setores = área de dados
  DataStart := (32 + 2 * 7640) * 512;
  M := NoMap;
  M.Kind := pkMapped;
  M.Runs := RunsFromExtents([Ext(0, 3, 7)], CS, DataStart, VOL);
  // LCN 7 = cluster 9 do FAT (o primeiro cluster de dados é o 2)
  AssertEquals(VOL + DataStart + 7 * CS, M.ToDisk(0));
  AssertEquals(VOL + DataStart + 7 * CS + 3 * CS - 1, M.ToDisk(3 * CS - 1));
end;

procedure TPhysMapTest.AdjacentExtentsMerge;
var
  R: TArray<TPhysRun>;
begin
  R := RunsFromExtents([Ext(0, 2, 10), Ext(2, 3, 12), Ext(5, 1, 40)], 4096, 0, 0);
  AssertEquals('10-11 e 12-14 são seguidos no disco', 2, Length(R));
  AssertEquals(5 * 4096, R[0].Len);
  AssertEquals(40 * 4096, R[1].DiskOff);
end;

procedure TPhysMapTest.LinearMapAndLBA;
var
  M: TPhysMap;
begin
  M := LinearMap('\\.\PhysicalDrive1', 'E:', 1048576, 1000000000, 512);
  AssertEquals(1048576, M.ToDisk(0));
  AssertEquals(2049, M.DiskLBA(512));
  AssertEquals('PhysicalDrive1', M.DiskShortName);
  AssertEquals(-1, M.ToDisk(1000000000));
end;

procedure TPhysMapTest.MapsRealFile;
const
  SIZE = 300000;
var
  F: string;
  M, V: TPhysMap;
  I: Integer;
  Covered, VolStart, VolEnd: Int64;
begin
  F := NewFile(SIZE);
  M := MapFile(F);
  if not SameText(M.FileSystem, 'NTFS') then
  begin
    Ignore('pasta temporária não está em NTFS: ' + M.FileSystem);
    Exit;
  end;
  AssertEquals(M.Note, Ord(pkMapped), Ord(M.Kind));
  AssertEquals('\\.\PhysicalDrive', Copy(M.DiskPath, 1, 17));
  AssertTrue(M.ClusterSize >= 512);
  // os trechos cobrem o arquivo, em ordem e sem buracos
  Covered := 0;
  for I := 0 to High(M.Runs) do
  begin
    AssertEquals('trecho em sequência', Covered, M.Runs[I].Start);
    AssertTrue('setor alinhado', M.Runs[I].DiskOff mod 512 = 0);
    Inc(Covered, M.Runs[I].Len);
  end;
  AssertTrue('cobre o arquivo todo', Covered >= SIZE);
  AssertTrue(M.ToDisk(SIZE - 1) > 0);
  // tudo dentro da partição onde está o arquivo
  V := MapVolume('\\.\' + M.VolumeName, 0);
  AssertEquals(V.Note, Ord(pkMapped), Ord(V.Kind));
  AssertEquals(V.DiskPath, M.DiskPath);
  VolStart := V.Runs[0].DiskOff;
  VolEnd := VolStart + V.Runs[0].Len;
  for I := 0 to High(M.Runs) do
  begin
    AssertTrue('depois do início da partição', M.Runs[I].DiskOff >= VolStart);
    AssertTrue('antes do fim da partição', M.Runs[I].DiskOff + M.Runs[I].Len <= VolEnd);
  end;
end;

procedure TPhysMapTest.SmallFileIsResident;
var
  M: TPhysMap;
begin
  M := MapFile(NewFile(1));
  if not SameText(M.FileSystem, 'NTFS') then
  begin
    Ignore('pasta temporária não está em NTFS');
    Exit;
  end;
  AssertEquals('1 byte fica dentro do registro da MFT', Ord(pkResident), Ord(M.Kind));
  AssertTrue('número do registro', M.MftRecord > 0);
  AssertEquals(-1, M.ToDisk(0));
end;

procedure TPhysMapTest.EmptyFile;
begin
  AssertEquals(Ord(pkEmpty), Ord(MapFile(NewFile(0)).Kind));
end;

procedure TPhysMapTest.MissingFileHasNote;
var
  M: TPhysMap;
begin
  M := MapFile(IncludeTrailingPathDelimiter(GetTempDir(False)) + 'nao_existe_123456.dat');
  AssertEquals(Ord(pkNone), Ord(M.Kind));
  AssertTrue(M.Note <> '');
end;

procedure TPhysMapTest.SystemVolumeStartsInsideDisk;
var
  M: TPhysMap;
begin
  M := MapVolume('\\.\' + WindowsVolumeLetter, 0);
  AssertEquals(M.Note, Ord(pkMapped), Ord(M.Kind));
  AssertTrue('a partição do Windows não começa no setor 0', M.Runs[0].DiskOff > 0);
  AssertEquals('offset 0 do volume = início da partição', M.Runs[0].DiskOff, M.ToDisk(0));
  AssertEquals(M.Runs[0].DiskOff + 4096, M.ToDisk(4096));
end;

{ ---- salvar no arquivo ---- }

procedure TSaveToFileTest.SetUp;
begin
  FFile := ChangeFileExt(TempFile('save'), '.jpg');
end;

procedure TSaveToFileTest.TearDown;
begin
  if FileExists(FFile) then DeleteFile(FFile);
end;

procedure TSaveToFileTest.SavesEditsIntoFile;
var
  Src: IDiskSource;
  W: IWritableSource;
  E: IEditBuffer;
  C: TArray<TSectorChange>;
  Bad: Int64;
  Err: string;
  OnDisk: TBytes;
begin
  WriteFileBytes(FFile, Pattern(4096));
  Src := TDiskSource.Create(TImageFileDevice.Create(FFile, 512, True));
  E := TEditBuffer.Create;
  E.SetByte(0, $FF);
  E.SetByte(1, $D8);
  E.SetByte(2000, $42);
  AssertTrue(CollectChanges(Src, E, C, Bad));
  AssertEquals('setores 0 e 3', 2, Length(C));
  AssertEquals(0, C[0].LBA);
  AssertEquals(3, C[1].LBA);
  AssertEquals(Byte(2000 mod 251), C[1].Before[2000 - 1536]);
  AssertEquals($42, C[1].After[2000 - 1536]);
  W := Src as IWritableSource;
  AssertTrue(Err, W.BeginEdit(Err));
  AssertTrue(Err, W.Commit(C, nil, Err));
  W.EndEdit;
  OnDisk := ReadFileBytes(FFile);
  AssertEquals(4096, Length(OnDisk));
  AssertEquals($FF, OnDisk[0]);
  AssertEquals($D8, OnDisk[1]);
  AssertEquals($42, OnDisk[2000]);
  AssertEquals('resto intacto', Byte(2001 mod 251), OnDisk[2001]);
end;

procedure TSaveToFileTest.PartialLastSectorOfFile;
var
  Src: IDiskSource;
  W: IWritableSource;
  E: IEditBuffer;
  C: TArray<TSectorChange>;
  Bad: Int64;
  Err: string;
  OnDisk: TBytes;
  I: Integer;
begin
  WriteFileBytes(FFile, Pattern(1000));     // 1 setor e 488 bytes
  Src := TDiskSource.Create(TImageFileDevice.Create(FFile, 512, True));
  E := TEditBuffer.Create;
  E.SetByte(999, $EE);                      // último byte do arquivo
  AssertTrue(CollectChanges(Src, E, C, Bad));
  AssertEquals(1, Length(C));
  AssertEquals(1, C[0].LBA);
  AssertEquals('setor inteiro', 512, Length(C[0].Before));
  AssertEquals(512, Length(C[0].After));
  AssertEquals(Byte(999 mod 251), C[0].Before[487]);
  AssertEquals($EE, C[0].After[487]);
  for I := 488 to 511 do
    AssertEquals('depois do fim: zeros', 0, C[0].After[I]);
  W := Src as IWritableSource;
  AssertTrue(Err, W.BeginEdit(Err));
  AssertTrue(Err, W.Commit(C, nil, Err));
  W.EndEdit;
  OnDisk := ReadFileBytes(FFile);
  AssertEquals('o arquivo não cresce', 1000, Length(OnDisk));
  AssertEquals($EE, OnDisk[999]);
  AssertEquals(Byte(998 mod 251), OnDisk[998]);
end;

procedure TSaveToFileTest.BadSectorStopsSave;
var
  Dev: TMemDevice;
  Src: IDiskSource;
  E: IEditBuffer;
  C: TArray<TSectorChange>;
  Bad: Int64;
begin
  Dev := TMemDevice.Create(8192);
  Dev.MarkBad(3);
  Src := TDiskSource.Create(Dev);
  E := TEditBuffer.Create;
  E.SetByte(100, 1);
  E.SetByte(3 * 512 + 5, 2);
  AssertFalse(CollectChanges(Src, E, C, Bad));
  AssertEquals(3, Bad);
  AssertEquals('nada para gravar', 0, Length(C));
end;

{ ---- detecção ---- }

procedure TScanTest.SummaryText;
var
  L: TArray<TDiskInfo>;
  I: Integer;
begin
  SetLength(L, 7);
  for I := 0 to High(L) do
    L[I] := Default(TDiskInfo);
  L[0].Kind := skDisk;
  L[1].Kind := skDisk;
  L[2].Kind := skDisk;
  L[2].NoMedia := True;
  L[3].Kind := skVolume;
  L[4].Kind := skDemo;
  L[5].Kind := skDemo;
  L[6].Kind := skDemo;
  AssertEquals('2 discos físicos, 1 volume, 1 leitor sem mídia e 3 discos de demonstração',
    ScanSummary(L));
  SetLength(L, 1);
  AssertEquals('1 disco físico e 0 volumes', ScanSummary(L));
end;

procedure TScanTest.SummaryOfRealScan;
var
  L: TArray<TDiskInfo>;
  I, Vols: Integer;
begin
  L := ListAllDisks(False);
  Vols := 0;
  for I := 0 to High(L) do
    if L[I].Kind = skVolume then Inc(Vols);
  AssertTrue('o volume do Windows é detectado sem administrador', Vols >= 1);
  AssertTrue(Pos('volume', ScanSummary(L)) > 0);
end;

initialization
  RegisterTest('Ajustes', TPhysMapTest);
  RegisterTest('Ajustes', TSaveToFileTest);
  RegisterTest('Ajustes', TScanTest);
end.
