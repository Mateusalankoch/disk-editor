unit TestStructures;

{ Testes das estruturas de disco: templates (MBR, GPT, NTFS, FAT32, exFAT),
  reconhecimento de volumes, tabela de partições, data runs, fixup e a
  localização de registros da MFT. Usam os discos de demonstração (gerados
  em memória) e versões corrompidas deles. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, Generics.Collections, fpcunit, testregistry, UI.Contracts,
  DiskSource, DemoDisk, Volumes, Templates.Core, Templates.MBR, Templates.GPT,
  Templates.NTFS, Templates.FAT, Templates.Registry, TestHelpers;

type
  { Leitor que troca alguns bytes (simula setor corrompido). }
  TPatchedReader = class
  public
    Src: IDiskSource;
    Patches: TDictionary<Int64, Byte>;
    constructor Create(const ASrc: IDiskSource);
    destructor Destroy; override;
    function Read(Off: Int64; Count: Integer; out Data: TBytes): Boolean;
  end;

  TDemoTestCase = class(TTestCase)
  protected
    FSrc: IDiskSource;
    FReader: TSrcReader;
    procedure Open(const Path: string);
    procedure TearDown; override;
    function Ctx(const V: TVolumeInfo): TTemplateContext; overload;
    function Ctx: TTemplateContext; overload;
    function Parse(const Tpl: ITemplate; Off: Int64; const C: TTemplateContext): TTemplateNode;
    function Volume(Off: Int64): TVolumeInfo;
  end;

  TMbrTest = class(TDemoTestCase)
  protected
    procedure SetUp; override;
  published
    procedure ParsesPartitionsWithLinks;
    procedure BadSignatureIsInvalid;
    procedure PartitionBeyondDiskIsInvalid;
    procedure ListsPrimaryAndLogical;
  end;

  TGptTest = class(TDemoTestCase)
  protected
    procedure SetUp; override;
  published
    procedure HeaderAndEntriesCrcOk;
    procedure CorruptHeaderFailsCrc;
    procedure CorruptEntryFailsEntriesCrc;
    procedure ListsPartitionsWithNames;
    procedure FallsBackToBackupHeader;
    procedure EntryTemplate;
  end;

  TNtfsTest = class(TDemoTestCase)
  private
    FVol: TVolumeInfo;
    function Rec(N: Integer): TTemplateNode;
  protected
    procedure SetUp; override;
  published
    procedure DetectsVolume;
    procedure BootSectorLinks;
    procedure FragmentedFileRuns;
    procedure SparseFileRuns;
    procedure DeletedRecord;
    procedure ResidentData;
    procedure BrokenFixupIsInvalid;
    procedure NotAnMftRecord;
    procedure DecodeRunsCases;
    procedure RecordOffsetFollowsRuns;
    procedure VolumeDeviceStartsAtBootSector;
  end;

  TFatTest = class(TDemoTestCase)
  private
    FVol: TVolumeInfo;
    function Entry(Index: Integer): TTemplateNode;
  protected
    procedure SetUp; override;
  published
    procedure DetectsVolume;
    procedure BootSectorValid;
    procedure LongFileName;
    procedure ShortEntryLinksToCluster;
    procedure DeletedEntry;
    procedure ExFatSynthetic;
  end;

  TFuzzTest = class(TTestCase)
  private
    FSeed: Cardinal;
    function Rnd: Byte;
    function RandomRead(Off: Int64; Count: Integer; out Data: TBytes): Boolean;
  published
    procedure TemplatesNeverRaise;
    procedure DetectAndListNeverRaise;
  end;

implementation

const
  NTFS_BASE = Int64(DEMO_NTFS_LBA) * 512;
  FAT_BASE = Int64(DEMO_FAT_LBA) * 512;

function Bytes(const A: array of Byte): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(A));
  for I := 0 to High(A) do Result[I] := A[I];
end;

{ TPatchedReader }

constructor TPatchedReader.Create(const ASrc: IDiskSource);
begin
  inherited Create;
  Src := ASrc;
  Patches := TDictionary<Int64, Byte>.Create;
end;

destructor TPatchedReader.Destroy;
begin
  Patches.Free;
  inherited;
end;

function TPatchedReader.Read(Off: Int64; Count: Integer; out Data: TBytes): Boolean;
var
  K: Int64;
begin
  Data := nil;
  Result := Src.ReadBytes(Off, Count, Data) and (Length(Data) = Count);
  for K in Patches.Keys do
    if (K >= Off) and (K < Off + Length(Data)) then
      Data[K - Off] := Patches[K];
end;

{ TDemoTestCase }

procedure TDemoTestCase.Open(const Path: string);
begin
  ResetDemoDisks;
  FSrc := TDiskSource.Create(CreateDemoDevice(Path));
  FReader := TSrcReader.Create(FSrc);
end;

procedure TDemoTestCase.TearDown;
begin
  FreeAndNil(FReader);
  FSrc := nil;
end;

function TDemoTestCase.Ctx(const V: TVolumeInfo): TTemplateContext;
begin
  Result := DefaultContext(FSrc.SectorSize);
  Result.DiskSize := FSrc.Size;
  Result.Volume := V;
  Result.Read := FReader.Read;
end;

function TDemoTestCase.Ctx: TTemplateContext;
begin
  Result := Ctx(EmptyVolume);
end;

function TDemoTestCase.Parse(const Tpl: ITemplate; Off: Int64;
  const C: TTemplateContext): TTemplateNode;
begin
  Result := Tpl.Parse(ReadAll(FSrc, Off, Tpl.Size), Off, C);
end;

function TDemoTestCase.Volume(Off: Int64): TVolumeInfo;
begin
  AssertTrue('boot sector reconhecido', DetectVolume(ReadAll(FSrc, Off, 512), Off, Result));
end;

{ ---- MBR ---- }

procedure TMbrTest.SetUp;
begin
  Open(DEMO_MBR);
end;

procedure TMbrTest.ParsesPartitionsWithLinks;
var
  R, P: TTemplateNode;
begin
  R := Parse(TMBRTemplate.Create, 0, Ctx);
  try
    AssertFalse('MBR íntegra não tem campo inválido', AnyInvalid(R));
    P := FindNode(R, 'Partition 1');
    AssertNotNull(P);
    AssertEquals(NTFS_BASE, FindNode(P, 'Relative sectors (LBA)').LinkTarget);
    P := FindNode(R, 'Partition 2');
    AssertEquals(FAT_BASE, FindNode(P, 'Relative sectors (LBA)').LinkTarget);
    AssertEquals('vazia', FindNode(R, 'Partition 4').ValueText);
  finally
    R.Free;
  end;
end;

procedure TMbrTest.BadSignatureIsInvalid;
var
  D: TBytes;
  R: TTemplateNode;
begin
  D := ReadAll(FSrc, 0, 512);
  D[510] := 0;
  R := TMBRTemplate.Create.Parse(D, 0, Ctx);
  try
    AssertTrue(FindNode(R, 'Signature').Invalid);
  finally
    R.Free;
  end;
end;

procedure TMbrTest.PartitionBeyondDiskIsInvalid;
var
  C: TTemplateContext;
  R: TTemplateNode;
begin
  C := Ctx;
  C.DiskSize := 1024 * 1024;   // disco "menor" que a tabela diz
  R := Parse(TMBRTemplate.Create, 0, C);
  try
    AssertTrue(AnyInvalid(R));
    AssertEquals('sem link para fora do disco', -1,
      FindNode(FindNode(R, 'Partition 1'), 'Relative sectors (LBA)').LinkTarget);
  finally
    R.Free;
  end;
end;

procedure TMbrTest.ListsPrimaryAndLogical;
var
  P: TArray<TPartitionInfo>;
  Scheme: string;
begin
  P := ListPartitions(FReader.Read, FSrc.Size, 512, Scheme);
  AssertEquals('MBR', Scheme);
  AssertEquals(3, Length(P));
  AssertEquals(1, P[0].Number);
  AssertEquals(NTFS_BASE, P[0].Start);
  AssertEquals(Int64(DEMO_NTFS_SECTORS) * 512, P[0].Length);
  AssertEquals(2, P[1].Number);
  AssertEquals(FAT_BASE, P[1].Start);
  AssertEquals('lógica começa em 5', 5, P[2].Number);
  AssertEquals(Int64(DEMO_EXT_LBA + 2048) * 512, P[2].Start);
end;

{ ---- GPT ---- }

procedure TGptTest.SetUp;
begin
  Open(DEMO_GPT);
end;

procedure TGptTest.HeaderAndEntriesCrcOk;
var
  R, Parts: TTemplateNode;
begin
  R := Parse(TGPTHeaderTemplate.Create, 512, Ctx);
  try
    AssertFalse(AnyInvalid(R));
    Parts := FindNode(R, 'Partições');
    AssertNotNull('lista as partições usadas', Parts);
    AssertEquals(4, Parts.Children.Count);
    AssertEquals(Int64(DEMO_GPT_NTFS_LBA) * 512, Parts.Children[2].LinkTarget);
  finally
    R.Free;
  end;
end;

procedure TGptTest.CorruptHeaderFailsCrc;
var
  D: TBytes;
  R: TTemplateNode;
begin
  D := ReadAll(FSrc, 512, 512);
  D[40] := D[40] xor 1;   // First usable LBA
  R := TGPTHeaderTemplate.Create.Parse(D, 512, Ctx);
  try
    AssertTrue(FindNode(R, 'Header CRC32').Invalid);
  finally
    R.Free;
  end;
end;

procedure TGptTest.CorruptEntryFailsEntriesCrc;
var
  PR: TPatchedReader;
  C: TTemplateContext;
  R: TTemplateNode;
begin
  PR := TPatchedReader.Create(FSrc);
  try
    PR.Patches.Add(2 * 512 + 56, Ord('X'));   // nome da 1ª partição
    C := Ctx;
    C.Read := PR.Read;
    R := Parse(TGPTHeaderTemplate.Create, 512, C);
    try
      AssertFalse(FindNode(R, 'Header CRC32').Invalid);
      AssertTrue(FindNode(R, 'Entries CRC32').Invalid);
    finally
      R.Free;
    end;
  finally
    PR.Free;
  end;
end;

procedure TGptTest.ListsPartitionsWithNames;
var
  P: TArray<TPartitionInfo>;
  Scheme: string;
begin
  P := ListPartitions(FReader.Read, FSrc.Size, 512, Scheme);
  AssertEquals('GPT', Scheme);
  AssertEquals(4, Length(P));
  AssertEquals('EFI system partition', P[0].Name);
  AssertEquals('Windows RE', P[3].Name);
  AssertEquals(Int64(DEMO_GPT_NTFS_LBA) * 512, P[2].Start);
  AssertEquals(Int64(1048576) * 512, P[2].Length);
  AssertEquals('entrada 3 da tabela', Int64(2 * 512 + 2 * 128), P[2].EntryOffset);
end;

procedure TGptTest.FallsBackToBackupHeader;
var
  PR: TPatchedReader;
  P: TArray<TPartitionInfo>;
  Scheme: string;
begin
  PR := TPatchedReader.Create(FSrc);
  try
    PR.Patches.Add(512 + 40, $77);   // cabeçalho principal com CRC errado
    P := ListPartitions(PR.Read, FSrc.Size, 512, Scheme);
    AssertEquals('GPT', Scheme);
    AssertEquals('usou o cabeçalho de backup', 4, Length(P));
  finally
    PR.Free;
  end;
end;

procedure TGptTest.EntryTemplate;
var
  R: TTemplateNode;
begin
  R := Parse(TGPTEntryTemplate.Create, 2 * 512 + 3 * 128, Ctx);
  try
    AssertFalse(AnyInvalid(R));
    AssertEquals('Windows RE', FindNode(R, 'Partition name').ValueText);
  finally
    R.Free;
  end;
end;

{ ---- NTFS ---- }

procedure TNtfsTest.SetUp;
begin
  Open(DEMO_MBR);
  FVol := Volume(NTFS_BASE);
end;

function TNtfsTest.Rec(N: Integer): TTemplateNode;
begin
  Result := Parse(TMFTRecordTemplate.Create, FVol.MftOffset + Int64(N) * 1024, Ctx(FVol));
end;

procedure TNtfsTest.DetectsVolume;
begin
  AssertTrue(FVol.Kind = fsNTFS);
  AssertEquals(4096, FVol.ClusterSize);
  AssertEquals(NTFS_BASE, FVol.ClusterBase);
  AssertEquals(NTFS_BASE + Int64(4096) * 4096, FVol.MftOffset);
  AssertEquals(NTFS_BASE + 2 * 4096, FVol.MftMirrOffset);
  AssertEquals(1024, FVol.MftRecordSize);
  AssertEquals('cópia no último setor', NTFS_BASE + Int64(DEMO_NTFS_SECTORS - 1) * 512,
    FVol.BackupBootOffset);
end;

procedure TNtfsTest.BootSectorLinks;
var
  R: TTemplateNode;
begin
  R := Parse(TNTFSBootTemplate.Create, NTFS_BASE, Ctx(FVol));
  try
    AssertFalse(AnyInvalid(R));
    AssertEquals(FVol.MftOffset, FindNode(R, 'MFT cluster').LinkTarget);
    AssertEquals(FVol.MftMirrOffset, FindNode(R, 'MFTMirr cluster').LinkTarget);
  finally
    R.Free;
  end;
end;

procedure TNtfsTest.FragmentedFileRuns;
var
  R: TTemplateNode;
begin
  R := Rec(41);
  try
    AssertFalse(AnyInvalid(R));
    AssertTrue(Pos('foto.jpg', R.ValueText) > 0);
    AssertEquals(NTFS_BASE + Int64(6000) * 4096, FindNode(R, 'Run 1').LinkTarget);
    AssertEquals('offset relativo negativo', NTFS_BASE + Int64(5000) * 4096,
      FindNode(R, 'Run 2').LinkTarget);
    AssertNull(FindNode(R, 'Run 3'));
  finally
    R.Free;
  end;
end;

procedure TNtfsTest.SparseFileRuns;
var
  R: TTemplateNode;
begin
  R := Rec(42);
  try
    AssertFalse(AnyInvalid(R));
    AssertTrue('nome com acento', Pos('Relatório', R.ValueText) > 0);
    AssertTrue(Pos('esparsos', FindNode(R, 'Run 2').ValueText) > 0);
    AssertEquals(-1, FindNode(R, 'Run 2').LinkTarget);
    AssertEquals(NTFS_BASE + Int64(7001) * 4096, FindNode(R, 'Run 3').LinkTarget);
  finally
    R.Free;
  end;
end;

procedure TNtfsTest.DeletedRecord;
var
  R: TTemplateNode;
begin
  R := Rec(43);
  try
    AssertTrue(Pos('(apagado)', R.ValueText) > 0);
  finally
    R.Free;
  end;
end;

procedure TNtfsTest.ResidentData;
var
  R: TTemplateNode;
begin
  R := Rec(40);
  try
    AssertFalse(AnyInvalid(R));
    AssertNotNull(FindNode(R, 'Conteúdo (residente)'));
    AssertNull('residente não tem runs', FindNode(R, 'Data runs'));
  finally
    R.Free;
  end;
end;

procedure TNtfsTest.BrokenFixupIsInvalid;
var
  D, Tmp: TBytes;
  Msg: string;
  R: TTemplateNode;
begin
  D := ReadAll(FSrc, FVol.MftOffset + 41 * 1024, 1024);
  Tmp := Copy(D, 0, 1024);
  AssertTrue(ApplyFixup(Tmp, Msg));
  D[511] := D[511] xor $FF;    // setor gravado pela metade
  Tmp := Copy(D, 0, 1024);
  AssertFalse(ApplyFixup(Tmp, Msg));
  R := TMFTRecordTemplate.Create.Parse(D, FVol.MftOffset + 41 * 1024, Ctx(FVol));
  try
    AssertTrue(FindNode(R, 'Update sequence array').Invalid);
  finally
    R.Free;
  end;
end;

procedure TNtfsTest.NotAnMftRecord;
var
  R: TTemplateNode;
begin
  R := Parse(TMFTRecordTemplate.Create, 0, Ctx(FVol));   // a MBR
  try
    AssertTrue(FindNode(R, 'Signature').Invalid);
  finally
    R.Free;
  end;
end;

procedure TNtfsTest.DecodeRunsCases;
var
  Runs: TArray<TDataRun>;
  Msg: string;
  D: TBytes;
begin
  D := Bytes([$21, $03, $70, $17, $21, $02, $18, $FC, $00]);
  AssertTrue(DecodeDataRuns(D, 0, Length(D), Runs, Msg));
  AssertEquals(2, Length(Runs));
  AssertEquals(6000, Runs[0].LCN);
  AssertEquals(3, Runs[0].Length);
  AssertEquals(5000, Runs[1].LCN);
  // esparso (sem bytes de offset)
  D := Bytes([$11, $04, $10, $01, $0A, $00]);
  AssertTrue(DecodeDataRuns(D, 0, Length(D), Runs, Msg));
  AssertEquals(-1, Runs[1].LCN);
  AssertEquals(10, Runs[1].Length);
  // cabeçalho inválido (9 bytes de tamanho)
  D := Bytes([$19, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 0]);
  AssertFalse(DecodeDataRuns(D, 0, Length(D), Runs, Msg));
  // sem terminador
  D := Bytes([$11, $04, $10]);
  AssertFalse(DecodeDataRuns(D, 0, Length(D), Runs, Msg));
  // cluster negativo
  D := Bytes([$11, $01, $F0, $00]);
  AssertFalse(DecodeDataRuns(D, 0, Length(D), Runs, Msg));
end;

procedure TNtfsTest.RecordOffsetFollowsRuns;
var
  Off: Int64;
  Msg: string;
begin
  AssertTrue(MftRecordOffset(FVol, FReader.Read, 41, Off, Msg));
  AssertEquals(FVol.MftOffset + 41 * 1024, Off);
  AssertTrue(MftRecordOffset(FVol, FReader.Read, 255, Off, Msg));
  AssertFalse('a $MFT de demonstração tem 256 registros',
    MftRecordOffset(FVol, FReader.Read, 256, Off, Msg));
  AssertFalse(MftRecordOffset(EmptyVolume, FReader.Read, 1, Off, Msg));
end;

procedure TNtfsTest.VolumeDeviceStartsAtBootSector;
var
  VSrc: IDiskSource;
  V: TVolumeInfo;
  P: TArray<TPartitionInfo>;
  Scheme: string;
  Rd: TSrcReader;
begin
  VSrc := TDiskSource.Create(CreateDemoDevice(DEMO_VOL));
  Rd := TSrcReader.Create(VSrc);
  try
    P := ListPartitions(Rd.Read, VSrc.Size, 512, Scheme);
    AssertEquals('um volume não tem tabela', 0, Length(P));
    AssertEquals('RAW', Scheme);
    AssertTrue(DetectVolume(ReadAll(VSrc, 0, 512), 0, V));
    AssertTrue(V.Kind = fsNTFS);
    AssertEquals(Int64(4096) * 4096, V.MftOffset);
  finally
    Rd.Free;
  end;
end;

{ ---- FAT32 / exFAT ---- }

procedure TFatTest.SetUp;
begin
  Open(DEMO_MBR);
  FVol := Volume(FAT_BASE);
end;

function TFatTest.Entry(Index: Integer): TTemplateNode;
begin
  Result := Parse(TFATDirEntryTemplate.Create, FVol.RootDirOffset + Index * 32, Ctx(FVol));
end;

procedure TFatTest.DetectsVolume;
var
  SPF: Int64;
begin
  AssertTrue(FVol.Kind = fsFAT32);
  AssertEquals(4096, FVol.ClusterSize);
  AssertEquals(FAT_BASE + 32 * 512, FVol.Fat1Offset);
  SPF := (FVol.Fat2Offset - FVol.Fat1Offset) div 512;
  AssertTrue(SPF > 0);
  AssertEquals('raiz no cluster 2', FVol.ClusterBase + 2 * 4096, FVol.RootDirOffset);
  AssertEquals(FAT_BASE + 32 * 512 + 2 * SPF * 512, FVol.RootDirOffset);
  AssertEquals(FAT_BASE + 512, FVol.FsInfoOffset);
  AssertEquals(FAT_BASE + 6 * 512, FVol.BackupBootOffset);
end;

procedure TFatTest.BootSectorValid;
var
  R: TTemplateNode;
begin
  R := Parse(TFAT32BootTemplate.Create, FAT_BASE, Ctx(FVol));
  try
    AssertFalse(AnyInvalid(R));
  finally
    R.Free;
  end;
end;

procedure TFatTest.LongFileName;
var
  R: TTemplateNode;
begin
  // 0 = rótulo; 1 e 2 = LFN ('Leia-me primeiro.txt' tem 20 caracteres)
  R := Entry(0);
  try
    AssertTrue(Pos('rótulo', R.ValueText) > 0);
  finally
    R.Free;
  end;
  R := Entry(1);
  try
    AssertTrue(Pos('nome longo', R.ValueText) > 0);
    AssertTrue(Pos('último', FindNode(R, 'Sequence number').ValueText) > 0);
  finally
    R.Free;
  end;
  R := Entry(2);
  try
    AssertTrue(Pos('Leia-me prime', R.ValueText) > 0);
  finally
    R.Free;
  end;
end;

procedure TFatTest.ShortEntryLinksToCluster;
var
  R: TTemplateNode;
begin
  R := Entry(3);
  try
    AssertTrue(Pos('LEIA-M~1.TXT', R.ValueText) > 0);
    AssertEquals('arquivo no cluster 3', FVol.ClusterBase + 3 * 4096,
      FindNode(R, 'First cluster').LinkTarget);
  finally
    R.Free;
  end;
end;

procedure TFatTest.DeletedEntry;
var
  R: TTemplateNode;
begin
  R := Entry(6);
  try
    AssertTrue(Pos('(apagado)', R.ValueText) > 0);
  finally
    R.Free;
  end;
end;

procedure TFatTest.ExFatSynthetic;
var
  B: TBytes;
  V: TVolumeInfo;
  R: TTemplateNode;
const
  BASE = Int64(1024) * 1024;
begin
  SetLength(B, 512);
  FillChar(B[0], 512, 0);
  B[0] := $EB; B[1] := $76; B[2] := $90;
  Move(AnsiString('EXFAT   ')[1], B[3], 8);
  B[72] := $A0; B[73] := $86; B[74] := $01;       // 100000 setores
  B[80] := 128;                                   // FAT no setor 128
  B[84] := 64;                                    // 64 setores de FAT
  B[88] := 0; B[89] := 8;                         // heap no setor 2048
  B[92] := $10; B[93] := $30;                     // clusters
  B[96] := 5;                                     // raiz no cluster 5
  B[108] := 9;                                    // 512 bytes/setor
  B[109] := 3;                                    // 8 setores/cluster
  B[110] := 1;
  B[510] := $55; B[511] := $AA;
  AssertTrue(DetectVolume(B, BASE, V));
  AssertTrue(V.Kind = fsExFAT);
  AssertEquals(4096, V.ClusterSize);
  AssertEquals(BASE + 128 * 512, V.Fat1Offset);
  AssertEquals(-1, V.Fat2Offset);
  AssertEquals(BASE + 2048 * 512 + 3 * 4096, V.RootDirOffset);
  R := TExFATBootTemplate.Create.Parse(B, BASE, DefaultContext);
  try
    AssertFalse(AnyInvalid(R));
    AssertEquals(V.RootDirOffset, FindNode(R, 'Root directory cluster').LinkTarget);
  finally
    R.Free;
  end;
end;

{ ---- dados aleatórios: nenhum parser pode lançar exceção ---- }

function TFuzzTest.Rnd: Byte;
begin
  FSeed := FSeed * 1103515245 + 12345;
  Result := Byte(FSeed shr 16);
end;

function TFuzzTest.RandomRead(Off: Int64; Count: Integer; out Data: TBytes): Boolean;
var
  I: Integer;
begin
  Data := nil;
  if (Rnd < 30) or (Count < 0) or (Count > 1024 * 1024) then Exit(False);
  SetLength(Data, Count);
  for I := 0 to Count - 1 do Data[I] := Rnd;
  Result := True;
end;

procedure TFuzzTest.TemplatesNeverRaise;
var
  Tpls: TArray<ITemplate>;
  T, Iter, I, Len: Integer;
  D: TBytes;
  C: TTemplateContext;
  R: TTemplateNode;
begin
  FSeed := 12345;
  Tpls := BuiltInTemplates;
  AssertEquals(8, Length(Tpls));
  C := DefaultContext;
  C.DiskSize := Int64(1) shl 40;
  C.Read := RandomRead;
  C.Volume.Kind := fsNTFS;
  C.Volume.ClusterSize := 4096;
  C.Volume.ClusterBase := 0;
  C.Volume.MftOffset := 0;
  for T := 0 to High(Tpls) do
    for Iter := 0 to 399 do
    begin
      case Iter mod 4 of
        0: Len := Tpls[T].Size;
        1: Len := Rnd mod 64;                 // curto demais
        2: Len := Tpls[T].Size + Rnd;
      else
        Len := Rnd * 8;
      end;
      SetLength(D, Len);
      for I := 0 to Len - 1 do D[I] := Rnd;
      // às vezes, assinatura válida com o resto aleatório
      if (Iter mod 3 = 0) and (Len >= 512) then
      begin
        Move(AnsiString('FILE')[1], D[0], 4);
        D[510] := $55; D[511] := $AA;
      end;
      if (Iter mod 5 = 0) and (Len >= 8) then
        Move(AnsiString('EFI PART')[1], D[0], 8);
      if Iter = 0 then FillChar(D[0], Len, 0);
      if Iter = 4 then FillChar(D[0], Len, $FF);
      try
        R := Tpls[T].Parse(D, Int64(Rnd) * 512, C);
      except
        on E: Exception do
          Fail(Format('%s lançou %s: %s (iteração %d, %d bytes)',
            [Tpls[T].Name, E.ClassName, E.Message, Iter, Len]));
      end;
      AssertNotNull(R);
      R.Free;
    end;
end;

procedure TFuzzTest.DetectAndListNeverRaise;
var
  Iter, I: Integer;
  D: TBytes;
  V: TVolumeInfo;
  Scheme: string;
begin
  FSeed := 777;
  SetLength(D, 512);
  for Iter := 0 to 1999 do
  begin
    for I := 0 to 511 do D[I] := Rnd;
    case Iter mod 4 of
      0: Move(AnsiString('NTFS    ')[1], D[3], 8);
      1: Move(AnsiString('EXFAT   ')[1], D[3], 8);
      2: Move(AnsiString('FAT32   ')[1], D[82], 8);
    end;
    D[510] := $55; D[511] := $AA;
    DetectVolume(D, Int64(Iter) * 512, V);
    if V.Kind <> fsUnknown then
      AssertTrue('cluster válido', V.ClusterSize > 0);
  end;
  for Iter := 0 to 199 do
    ListPartitions(RandomRead, Int64(1) shl 36, 512, Scheme);
end;

initialization
  RegisterTest('Estruturas', TMbrTest);
  RegisterTest('Estruturas', TGptTest);
  RegisterTest('Estruturas', TNtfsTest);
  RegisterTest('Estruturas', TFatTest);
  RegisterTest('Estruturas', TFuzzTest);
end.
