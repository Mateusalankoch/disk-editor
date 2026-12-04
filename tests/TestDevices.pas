unit TestDevices;

{ Testes de leitura e gravação: arquivo-imagem (inclusive VHD fixo, setor
  de 4 KB, último setor incompleto e arquivo somente leitura), o fluxo
  Commit do TDiskSource (validação, gravação, releitura) e os discos de
  demonstração. Nenhum teste abre disco físico para gravação. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, Classes, fpcunit, testregistry, UI.Contracts, SectorDevice, DiskSource,
  DiskApi, DiskEnum, DemoDisk, TestHelpers;

type
  TImageTest = class(TTestCase)
  private
    FFile: string;
    procedure MakeImage(Size: Integer);
    function Change(const Src: IDiskSource; LBA: Int64; Fill: Byte): TSectorChange;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure ReadsImage;
    procedure CommitWritesAndVerifies;
    procedure CommitNeedsEditMode;
    procedure PartialLastSector;
    procedure ReadOnlyFileCannotBeEdited;
    procedure VhdFooterIsHidden;
    procedure Detects4KSectorGpt;
  end;

  TCommitTest = class(TTestCase)
  published
    procedure RejectsInvalidChanges;
    procedure ReportsVerifyMismatch;
    procedure ReportsWriteFailure;
    procedure CacheSeesCommittedData;
  end;

  TDemoDeviceTest = class(TTestCase)
  protected
    procedure TearDown; override;
  published
    procedure BadSectorReadFails;
    procedure CommitChangesStore;
    procedure CommitToBadSectorFails;
    procedure VolumeSharesStoreWithDisk;
  end;

  TEnumTest = class(TTestCase)
  published
    procedure ListIncludesDemoDisks;
    procedure MissingDriveRaises;
  end;

implementation

function Filled(Size: Integer; Fill: Byte): TBytes;
begin
  Result := nil;
  SetLength(Result, Size);
  FillChar(Result[0], Size, Fill);
end;

{ ---- arquivo-imagem ---- }

procedure TImageTest.SetUp;
begin
  FFile := TempFile('imgtest');
end;

procedure TImageTest.TearDown;
begin
  if FileExists(FFile) then
  begin
    FileSetAttr(FFile, 0);
    DeleteFile(FFile);
  end;
end;

procedure TImageTest.MakeImage(Size: Integer);
var
  B: TBytes;
  I: Integer;
begin
  SetLength(B, Size);
  for I := 0 to Size - 1 do
    B[I] := Byte(I mod 251);
  WriteFileBytes(FFile, B);
end;

function TImageTest.Change(const Src: IDiskSource; LBA: Int64; Fill: Byte): TSectorChange;
begin
  Result.LBA := LBA;
  Result.Before := ReadAll(Src, LBA * 512, 512);
  Result.After := Filled(512, Fill);
end;

procedure TImageTest.ReadsImage;
var
  Src: IDiskSource;
  B: TBytes;
begin
  MakeImage(65536);
  Src := TDiskSource.Create(TImageFileDevice.Create(FFile));
  AssertEquals(65536, Src.Size);
  AssertEquals(512, Src.SectorSize);
  AssertFalse(Src.IsReadOnly);
  B := ReadAll(Src, 1000, 10);
  AssertEquals(Byte(1000 mod 251), B[0]);
  AssertEquals(Byte(1009 mod 251), B[9]);
end;

procedure TImageTest.CommitWritesAndVerifies;
var
  Src: IDiskSource;
  W: IWritableSource;
  C: TArray<TSectorChange>;
  Err: string;
  OnDisk: TBytes;
begin
  MakeImage(65536);
  Src := TDiskSource.Create(TImageFileDevice.Create(FFile));
  AssertTrue(Supports(Src, IWritableSource, W));
  AssertTrue(W.BeginEdit(Err));
  AssertTrue(W.InEdit);
  SetLength(C, 2);
  C[0] := Change(Src, 3, $AB);
  C[1] := Change(Src, 100, $CD);
  AssertTrue(Err, W.Commit(C, nil, Err));
  W.EndEdit;
  AssertFalse(W.InEdit);
  OnDisk := ReadFileBytes(FFile);
  AssertEquals(65536, Length(OnDisk));
  AssertEquals($AB, OnDisk[3 * 512]);
  AssertEquals($AB, OnDisk[4 * 512 - 1]);
  AssertEquals('vizinho intacto', Byte((4 * 512) mod 251), OnDisk[4 * 512]);
  AssertEquals($CD, OnDisk[100 * 512 + 7]);
  AssertEquals('leitura pela origem já mostra o novo conteúdo', $AB, ReadAll(Src, 3 * 512, 1)[0]);
end;

procedure TImageTest.CommitNeedsEditMode;
var
  Src: IDiskSource;
  W: IWritableSource;
  C: TArray<TSectorChange>;
  Err: string;
begin
  MakeImage(8192);
  Src := TDiskSource.Create(TImageFileDevice.Create(FFile));
  W := Src as IWritableSource;
  SetLength(C, 1);
  C[0] := Change(Src, 1, 0);
  AssertFalse(W.Commit(C, nil, Err));
  AssertTrue(Err <> '');
  AssertEquals('nada gravado', Byte(512 mod 251), ReadFileBytes(FFile)[512]);
end;

procedure TImageTest.PartialLastSector;
var
  Src: IDiskSource;
  W: IWritableSource;
  C: TArray<TSectorChange>;
  Err: string;
  OnDisk: TBytes;
begin
  MakeImage(1000);    // 1 setor e meio
  Src := TDiskSource.Create(TImageFileDevice.Create(FFile));
  AssertEquals(100, Length(ReadAll(Src, 900, 200)));
  W := Src as IWritableSource;
  AssertTrue(W.BeginEdit(Err));
  SetLength(C, 1);
  C[0].LBA := 1;
  C[0].Before := Filled(512, 0);
  C[0].After := Filled(512, 0);
  FillChar(C[0].After[0], 488, $EE);   // só os bytes que existem no arquivo
  AssertTrue(Err, W.Commit(C, nil, Err));
  W.EndEdit;
  OnDisk := ReadFileBytes(FFile);
  AssertEquals('o arquivo não cresce', 1000, Length(OnDisk));
  AssertEquals($EE, OnDisk[512]);
  AssertEquals($EE, OnDisk[999]);
end;

procedure TImageTest.ReadOnlyFileCannotBeEdited;
var
  Src: IDiskSource;
  Err: string;
begin
  MakeImage(4096);
  FileSetAttr(FFile, faReadOnly);
  Src := TDiskSource.Create(TImageFileDevice.Create(FFile));
  AssertTrue(Src.IsReadOnly);
  AssertFalse((Src as IWritableSource).BeginEdit(Err));
  AssertTrue(Err <> '');
end;

procedure TImageTest.VhdFooterIsHidden;
var
  B, OnDisk: TBytes;
  Src: IDiskSource;
  Dev: TImageFileDevice;
  W: IWritableSource;
  C: TArray<TSectorChange>;
  Err: string;
begin
  B := Filled(65536 + 512, 0);
  Move(AnsiString('conectix')[1], B[65536], 8);
  WriteFileBytes(FFile, B);
  Dev := TImageFileDevice.Create(FFile);
  AssertTrue(Dev.IsVhd);
  Src := TDiskSource.Create(Dev);
  AssertEquals('o rodapé não aparece', 65536, Src.Size);
  W := Src as IWritableSource;
  AssertTrue(W.BeginEdit(Err));
  SetLength(C, 1);
  C[0].LBA := 127;   // último setor de dados
  C[0].Before := Filled(512, 0);
  C[0].After := Filled(512, $11);
  AssertTrue(Err, W.Commit(C, nil, Err));
  SetLength(C, 1);
  C[0].LBA := 128;   // seria o rodapé
  AssertFalse('não grava sobre o rodapé', W.Commit(C, nil, Err));
  W.EndEdit;
  OnDisk := ReadFileBytes(FFile);
  AssertEquals($11, OnDisk[65535]);
  AssertEquals(Ord('c'), OnDisk[65536]);
end;

procedure TImageTest.Detects4KSectorGpt;
var
  B: TBytes;
  Src: IDiskSource;
begin
  B := Filled(65536, 0);
  Move(AnsiString('EFI PART')[1], B[4096], 8);
  WriteFileBytes(FFile, B);
  Src := TDiskSource.Create(TImageFileDevice.Create(FFile));
  AssertEquals(4096, Src.SectorSize);
end;

{ ---- Commit ---- }

procedure TCommitTest.RejectsInvalidChanges;
var
  Dev: TMemDevice;
  Src: IDiskSource;
  W: IWritableSource;
  C: TArray<TSectorChange>;
  Err: string;
begin
  Dev := TMemDevice.Create(8192);
  Src := TDiskSource.Create(Dev);
  W := Src as IWritableSource;
  AssertTrue(W.BeginEdit(Err));
  SetLength(C, 2);
  C[0].LBA := 1;
  C[0].After := Filled(512, 1);
  C[1].LBA := 2;
  C[1].After := Filled(100, 1);        // tamanho errado
  AssertFalse(W.Commit(C, nil, Err));
  AssertEquals('nada gravado (validação antes de tudo)', 0, Dev.Data[512]);
  C[1].After := Filled(512, 1);
  C[1].LBA := 16;                      // além do fim
  AssertFalse(W.Commit(C, nil, Err));
  AssertEquals(0, Dev.Data[512]);
  C[1].LBA := 2;
  AssertTrue(Err, W.Commit(C, nil, Err));
  AssertEquals(1, Dev.Data[512]);
  AssertEquals(1, Dev.Data[1024]);
end;

procedure TCommitTest.ReportsVerifyMismatch;
var
  Dev: TMemDevice;
  Src: IDiskSource;
  W: IWritableSource;
  C: TArray<TSectorChange>;
  Err: string;
begin
  Dev := TMemDevice.Create(8192);
  Dev.CorruptVerify := True;
  Src := TDiskSource.Create(Dev);
  W := Src as IWritableSource;
  AssertTrue(W.BeginEdit(Err));
  SetLength(C, 1);
  C[0].LBA := 3;
  C[0].After := Filled(512, 9);
  AssertFalse(W.Commit(C, nil, Err));
  AssertTrue(Err, Pos('releitura', Err) > 0);
end;

procedure TCommitTest.ReportsWriteFailure;
var
  Dev: TMemDevice;
  Src: IDiskSource;
  W: IWritableSource;
  C: TArray<TSectorChange>;
  Err: string;
begin
  Dev := TMemDevice.Create(8192);
  Dev.FailWrites := True;
  Src := TDiskSource.Create(Dev);
  W := Src as IWritableSource;
  AssertTrue(W.BeginEdit(Err));
  SetLength(C, 1);
  C[0].LBA := 3;
  C[0].After := Filled(512, 9);
  AssertFalse(W.Commit(C, nil, Err));
  AssertTrue(Err, Pos('Falha ao gravar o setor 3', Err) > 0);
end;

procedure TCommitTest.CacheSeesCommittedData;
var
  Dev: TMemDevice;
  Src: IDiskSource;
  W: IWritableSource;
  C: TArray<TSectorChange>;
  Err: string;
begin
  Dev := TMemDevice.Create(256 * 1024);
  Src := TDiskSource.Create(Dev);
  AssertEquals(0, ReadAll(Src, 5 * 512, 1)[0]);   // bloco vai para o cache
  W := Src as IWritableSource;
  AssertTrue(W.BeginEdit(Err));
  SetLength(C, 1);
  C[0].LBA := 5;
  C[0].After := Filled(512, $5A);
  AssertTrue(Err, W.Commit(C, nil, Err));
  AssertEquals($5A, ReadAll(Src, 5 * 512, 1)[0]);
end;

{ ---- discos de demonstração ---- }

procedure TDemoDeviceTest.TearDown;
begin
  ResetDemoDisks;
end;

procedure TDemoDeviceTest.BadSectorReadFails;
var
  Src: IDiskSource;
  B: TBytes;
begin
  ResetDemoDisks;
  Src := TDiskSource.Create(CreateDemoDevice(DEMO_MBR));
  AssertFalse(Src.ReadBytes(Int64(DEMO_BAD_LBA) * 512, 512, B));
  AssertTrue(Src.ReadBytes(Int64(DEMO_BAD_LBA - 1) * 512, 512, B));
  AssertTrue(Src.ReadBytes(Int64(DEMO_BAD_LBA + 1) * 512, 512, B));
end;

procedure TDemoDeviceTest.CommitChangesStore;
var
  Src, Again: IDiskSource;
  W: IWritableSource;
  C: TArray<TSectorChange>;
  Err: string;
begin
  ResetDemoDisks;
  Src := TDiskSource.Create(CreateDemoDevice(DEMO_MBR));
  W := Src as IWritableSource;
  AssertTrue(W.BeginEdit(Err));
  SetLength(C, 1);
  C[0].LBA := 60;
  C[0].Before := ReadAll(Src, 60 * 512, 512);
  C[0].After := Filled(512, $42);
  AssertTrue(Err, W.Commit(C, nil, Err));
  Again := TDiskSource.Create(CreateDemoDevice(DEMO_MBR));
  AssertEquals('outra aba vê a gravação', $42, ReadAll(Again, 60 * 512, 1)[0]);
end;

procedure TDemoDeviceTest.CommitToBadSectorFails;
var
  Src: IDiskSource;
  W: IWritableSource;
  C: TArray<TSectorChange>;
  Err: string;
begin
  ResetDemoDisks;
  Src := TDiskSource.Create(CreateDemoDevice(DEMO_MBR));
  W := Src as IWritableSource;
  AssertTrue(W.BeginEdit(Err));
  SetLength(C, 1);
  C[0].LBA := DEMO_BAD_LBA;
  C[0].After := Filled(512, 1);
  AssertFalse(W.Commit(C, nil, Err));
end;

procedure TDemoDeviceTest.VolumeSharesStoreWithDisk;
var
  Vol, Disk: IDiskSource;
begin
  ResetDemoDisks;
  Vol := TDiskSource.Create(CreateDemoDevice(DEMO_VOL));
  Disk := TDiskSource.Create(CreateDemoDevice(DEMO_MBR));
  AssertEquals(Int64(DEMO_NTFS_SECTORS) * 512, Vol.Size);
  AssertEquals('o offset 0 do volume é o boot sector da partição 1',
    ReadAll(Disk, Int64(DEMO_NTFS_LBA) * 512 + 3, 1)[0], ReadAll(Vol, 3, 1)[0]);
  AssertEquals(Ord('N'), ReadAll(Vol, 3, 1)[0]);
end;

{ ---- enumeração ---- }

procedure TEnumTest.ListIncludesDemoDisks;
var
  L: TArray<TDiskInfo>;
  I, Demos: Integer;
begin
  L := ListAllDisks(True);
  Demos := 0;
  for I := 0 to High(L) do
  begin
    if L[I].NoMedia then
    begin
      // leitor de cartão vazio: aparece, mas sem tamanho
      AssertEquals(L[I].Path, Ord(skDisk), Ord(L[I].Kind));
      AssertEquals(L[I].Path, 0, L[I].Size);
      Continue;
    end;
    AssertTrue(L[I].Path + ' sem tamanho', L[I].Size > 0);
    AssertTrue(L[I].Path + ' setor inválido', (L[I].SectorSize = 512) or
      (L[I].SectorSize = 4096) or (L[I].SectorSize = 1024) or (L[I].SectorSize = 2048));
    if L[I].Kind = skDemo then Inc(Demos);
  end;
  AssertEquals(3, Demos);
  AssertEquals(Length(L) - 3, Length(ListAllDisks(False)));
end;

procedure TEnumTest.MissingDriveRaises;
var
  Raised: Boolean;
  D: TSectorDevice;
begin
  Raised := False;
  try
    D := TWinDevice.CreatePhysical('\\.\PhysicalDrive99');
    D.Free;
  except
    on E: Exception do Raised := True;
  end;
  AssertTrue(Raised);
end;

initialization
  RegisterTest('Dispositivos', TImageTest);
  RegisterTest('Dispositivos', TCommitTest);
  RegisterTest('Dispositivos', TDemoDeviceTest);
  RegisterTest('Dispositivos', TEnumTest);
end.
