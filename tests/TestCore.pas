unit TestCore;

{ Testes do núcleo sem estrutura de disco: EditBuffer, Navigation,
  SectorBackup, SectorCache e SearchEngine. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, UI.Contracts, EditBuffer, Navigation,
  SectorBackup, SectorCache, SearchEngine, DiskSource, TestHelpers;

type
  TEditBufferTest = class(TTestCase)
  published
    procedure SetUndoRedo;
    procedure GroupUndoIsOneStep;
    procedure UndoRestoresEarlierValueOfSameByte;
    procedure NewEditClearsRedo;
    procedure ModifiedSectorsSortedAndUnique;
  end;

  TNavigationTest = class(TTestCase)
  published
    procedure BackAndForward;
    procedure NoDuplicateAndForwardCleared;
    procedure HistoryIsBounded;
  end;

  TBackupTest = class(TTestCase)
  published
    procedure RoundTrip;
    procedure RejectsWrongSectorSize;
    procedure RejectsCorruptedFile;
  end;

  TCacheTest = class(TTestCase)
  private
    FDev: TMemDevice;
    FCache: TSectorCache;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure HitAfterMiss;
    procedure ReadAcrossBlocks;
    procedure BadSectorIsolated;
    procedure InvalidateRangeRereads;
    procedure EvictsOldBlocks;
    procedure ClampsAtEnd;
  end;

  TSearchTest = class(TTestCase)
  private
    FDev: TMemDevice;
    FSrc: IDiskSource;
    procedure Put(Off: Int64; const S: AnsiString);
    function Pat(const S: AnsiString): TBytes;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure ForwardAcrossBlockBoundary;
    procedure BackwardFindsPreviousMatch;
    procedure CaseFolding;
    procedure RangeLimitsSearch;
    procedure BadSectorNeverMatches;
    procedure CancelReturnsMinus2;
  end;

implementation

{ ---- EditBuffer ---- }

procedure TEditBufferTest.SetUndoRedo;
var
  E: IEditBuffer;
  B: Byte;
begin
  E := TEditBuffer.Create;
  E.SetByte(10, $AA);
  AssertTrue(E.IsModified(10));
  AssertTrue(E.TryGetByte(10, B));
  AssertEquals($AA, B);
  AssertEquals(1, E.ModifiedCount);
  E.Undo;
  AssertFalse(E.IsModified(10));
  AssertTrue(E.CanRedo);
  E.Redo;
  AssertTrue(E.TryGetByte(10, B));
  AssertEquals($AA, B);
end;

procedure TEditBufferTest.GroupUndoIsOneStep;
var
  E: IEditBuffer;
  I: Integer;
begin
  E := TEditBuffer.Create;
  E.SetByte(0, 1);
  E.BeginGroup;
  for I := 100 to 199 do
    E.SetByte(I, $FF);
  AssertFalse('sem desfazer no meio do grupo', E.CanUndo);
  E.EndGroup;
  AssertEquals(101, E.ModifiedCount);
  E.Undo;                       // desfaz o grupo inteiro
  AssertEquals(1, E.ModifiedCount);
  AssertTrue(E.IsModified(0));
  E.Redo;
  AssertEquals(101, E.ModifiedCount);
end;

procedure TEditBufferTest.UndoRestoresEarlierValueOfSameByte;
var
  E: IEditBuffer;
  B: Byte;
begin
  E := TEditBuffer.Create;
  E.SetByte(5, 1);
  E.BeginGroup;
  E.SetByte(5, 2);
  E.SetByte(5, 3);
  E.EndGroup;
  E.Undo;
  AssertTrue(E.TryGetByte(5, B));
  AssertEquals('volta ao valor de antes do grupo', 1, B);
  E.Undo;
  AssertFalse(E.IsModified(5));
end;

procedure TEditBufferTest.NewEditClearsRedo;
var
  E: IEditBuffer;
begin
  E := TEditBuffer.Create;
  E.SetByte(1, 1);
  E.Undo;
  AssertTrue(E.CanRedo);
  E.SetByte(2, 2);
  AssertFalse(E.CanRedo);
end;

procedure TEditBufferTest.ModifiedSectorsSortedAndUnique;
var
  E: IEditBuffer;
  L: TArray<Int64>;
begin
  E := TEditBuffer.Create;
  E.SetByte(5000, 1);
  E.SetByte(10, 1);
  E.SetByte(511, 1);
  E.SetByte(512, 1);
  E.SetByte(5001, 1);
  L := E.ModifiedSectors(512);
  AssertEquals(3, Length(L));
  AssertEquals(0, L[0]);
  AssertEquals(1, L[1]);
  AssertEquals(9, L[2]);
  L := E.ModifiedSectors(4096);
  AssertEquals(2, Length(L));
  E.Clear;
  AssertEquals(0, E.ModifiedCount);
  AssertFalse(E.CanUndo);
end;

{ ---- Navigation ---- }

procedure TNavigationTest.BackAndForward;
var
  N: INavigation;
begin
  N := TNavigation.Create;
  AssertFalse(N.CanBack);
  N.Push(100);
  N.Push(200);
  AssertEquals(200, N.Back(300));
  AssertEquals(100, N.Back(200));
  AssertFalse(N.CanBack);
  AssertTrue(N.CanForward);
  AssertEquals(200, N.Forward(100));
  AssertEquals(300, N.Forward(200));
  AssertFalse(N.CanForward);
end;

procedure TNavigationTest.NoDuplicateAndForwardCleared;
var
  N: INavigation;
begin
  N := TNavigation.Create;
  N.Push(1);
  N.Push(1);
  AssertEquals(1, N.Back(2));
  AssertFalse('a posição repetida não entra duas vezes', N.CanBack);
  AssertTrue(N.CanForward);
  N.Push(5);
  AssertFalse('novo salto apaga o Avançar', N.CanForward);
end;

procedure TNavigationTest.HistoryIsBounded;
var
  N: INavigation;
  I, Count: Integer;
  Cur: Int64;
begin
  N := TNavigation.Create;
  for I := 1 to 1500 do
    N.Push(I);
  Count := 0;
  Cur := 0;
  while N.CanBack do
  begin
    Cur := N.Back(Cur);
    Inc(Count);
  end;
  AssertEquals(TNavigation.MAX_HISTORY, Count);
  AssertEquals('as mais antigas saem primeiro', 501, Cur);
end;

{ ---- SectorBackup ---- }

function Sector(Fill: Byte; Size: Integer = 512): TBytes;
begin
  Result := nil;
  SetLength(Result, Size);
  FillChar(Result[0], Size, Fill);
end;

procedure TBackupTest.RoundTrip;
var
  C, R: TArray<TSectorChange>;
  F: string;
  SS: Cardinal;
begin
  SetLength(C, 2);
  C[0].LBA := 0; C[0].Before := Sector($11); C[0].After := Sector($22);
  C[1].LBA := 123456789; C[1].Before := Sector($33); C[1].After := Sector($44);
  F := TempFile('dbk');
  try
    WriteSectorBackup(F, 512, C);
    R := ReadSectorBackup(F, SS);
    AssertEquals(512, SS);
    AssertEquals(2, Length(R));
    AssertEquals(0, R[0].LBA);
    AssertEquals(123456789, R[1].LBA);
    // o backup guarda o conteúdo ORIGINAL; ao ler ele volta em After
    AssertEquals($11, R[0].After[0]);
    AssertEquals($33, R[1].After[511]);
  finally
    DeleteFile(F);
  end;
end;

procedure TBackupTest.RejectsWrongSectorSize;
var
  C: TArray<TSectorChange>;
  F: string;
  Raised: Boolean;
begin
  SetLength(C, 1);
  C[0].LBA := 0;
  C[0].Before := Sector(1, 100);
  F := TempFile('dbk');
  Raised := False;
  try
    WriteSectorBackup(F, 512, C);
  except
    Raised := True;
  end;
  DeleteFile(F);
  AssertTrue(Raised);
end;

procedure TBackupTest.RejectsCorruptedFile;
var
  C, R: TArray<TSectorChange>;
  F: string;
  B: TBytes;
  SS: Cardinal;
  Raised: Boolean;
begin
  SetLength(C, 1);
  C[0].LBA := 7; C[0].Before := Sector(9);
  F := TempFile('dbk');
  try
    WriteSectorBackup(F, 512, C);
    B := ReadFileBytes(F);
    SetLength(B, Length(B) - 1);           // truncado
    WriteFileBytes(F, B);
    Raised := False;
    try
      R := ReadSectorBackup(F, SS);
    except
      Raised := True;
    end;
    AssertTrue('arquivo truncado', Raised);
    B[0] := Ord('X');                      // assinatura errada
    WriteFileBytes(F, B);
    Raised := False;
    try
      R := ReadSectorBackup(F, SS);
    except
      Raised := True;
    end;
    AssertTrue('assinatura errada', Raised);
  finally
    DeleteFile(F);
  end;
end;

{ ---- SectorCache ---- }

procedure TCacheTest.SetUp;
var
  I: Integer;
begin
  FDev := TMemDevice.Create(1024 * 1024);
  for I := 0 to High(FDev.Data) do
    FDev.Data[I] := Byte(I * 7 + I shr 9);
  FCache := TSectorCache.Create(FDev, 64 * 1024, 4);
end;

procedure TCacheTest.TearDown;
begin
  FCache.Free;
  FDev.Free;
end;

procedure TCacheTest.HitAfterMiss;
var
  B: TBytes;
begin
  AssertTrue(FCache.Read(0, 100, B));
  AssertEquals(1, FCache.Misses);
  AssertTrue(FCache.Read(50, 100, B));
  AssertEquals(1, FCache.Misses);
  AssertTrue(FCache.Hits >= 1);
  AssertEquals(1, FDev.ReadCalls);
end;

procedure TCacheTest.ReadAcrossBlocks;
var
  B: TBytes;
  I: Integer;
  Off: Int64;
begin
  Off := 64 * 1024 - 10;
  AssertTrue(FCache.Read(Off, 30, B));
  AssertEquals(30, Length(B));
  for I := 0 to 29 do
    AssertEquals(FDev.Data[Off + I], B[I]);
  AssertEquals(2, FCache.BlockCount);
end;

procedure TCacheTest.BadSectorIsolated;
var
  B: TBytes;
  I: Integer;
begin
  FDev.MarkBad(5);
  AssertFalse('o trecho com o setor 5 falha', FCache.Read(0, 8 * 512, B));
  for I := 5 * 512 to 6 * 512 - 1 do
    AssertEquals('setor ruim vem zerado', 0, B[I]);
  for I := 6 * 512 to 7 * 512 - 1 do
    AssertEquals('setor vizinho é lido normalmente', FDev.Data[I], B[I]);
  AssertTrue('setor 0 do mesmo bloco continua legível', FCache.Read(0, 512, B));
  AssertTrue(FCache.Read(6 * 512, 512, B));
end;

procedure TCacheTest.InvalidateRangeRereads;
var
  B: TBytes;
begin
  AssertTrue(FCache.Read(1000, 1, B));
  FDev.Data[1000] := FDev.Data[1000] xor $FF;
  AssertTrue(FCache.Read(1000, 1, B));
  AssertTrue('ainda vem do cache', B[0] <> FDev.Data[1000]);
  FCache.InvalidateRange(1000, 1);
  AssertTrue(FCache.Read(1000, 1, B));
  AssertEquals(FDev.Data[1000], B[0]);
end;

procedure TCacheTest.EvictsOldBlocks;
var
  B: TBytes;
  I: Integer;
begin
  for I := 0 to 9 do
    AssertTrue(FCache.Read(I * 64 * 1024, 16, B));
  AssertTrue(FCache.BlockCount <= 4);
  FCache.Invalidate;
  AssertEquals(0, FCache.BlockCount);
end;

procedure TCacheTest.ClampsAtEnd;
var
  B: TBytes;
begin
  AssertTrue(FCache.Read(FDev.Size - 10, 100, B));
  AssertEquals(10, Length(B));
  AssertTrue(FCache.Read(FDev.Size + 10, 100, B));
  AssertEquals(0, Length(B));
end;

{ ---- SearchEngine ---- }

procedure TSearchTest.SetUp;
begin
  FDev := TMemDevice.Create(3 * 1024 * 1024);
  FSrc := TDiskSource.Create(FDev);   // a origem é dona do dispositivo
end;

procedure TSearchTest.TearDown;
begin
  FSrc := nil;
end;

procedure TSearchTest.Put(Off: Int64; const S: AnsiString);
begin
  Move(S[1], FDev.Data[Off], Length(S));
end;

function TSearchTest.Pat(const S: AnsiString): TBytes;
begin
  Result := nil;
  SetLength(Result, Length(S));
  Move(S[1], Result[0], Length(S));
end;

procedure TSearchTest.ForwardAcrossBlockBoundary;
var
  Off: Int64;
begin
  Off := SEARCH_BLOCK - 3;
  Put(Off, 'AGULHA');
  AssertEquals(Off, SearchPattern(FSrc, Pat('AGULHA'), False, 0, 0, FSrc.Size, False, nil, nil));
  AssertEquals('depois do único casamento', -1,
    SearchPattern(FSrc, Pat('AGULHA'), False, Off + 1, 0, FSrc.Size, False, nil, nil));
end;

procedure TSearchTest.BackwardFindsPreviousMatch;
begin
  Put(1000, 'XYZ');
  Put(2 * SEARCH_BLOCK + 5, 'XYZ');
  AssertEquals(2 * SEARCH_BLOCK + 5,
    SearchPattern(FSrc, Pat('XYZ'), False, FSrc.Size, 0, FSrc.Size, True, nil, nil));
  AssertEquals(1000,
    SearchPattern(FSrc, Pat('XYZ'), False, 2 * SEARCH_BLOCK + 5, 0, FSrc.Size, True, nil, nil));
end;

procedure TSearchTest.CaseFolding;
begin
  Put(4096, 'Disk Editor');
  AssertEquals(4096, SearchPattern(FSrc, Pat('disk editor'), True, 0, 0, FSrc.Size, False, nil, nil));
  AssertEquals(-1, SearchPattern(FSrc, Pat('disk editor'), False, 0, 0, FSrc.Size, False, nil, nil));
end;

procedure TSearchTest.RangeLimitsSearch;
begin
  Put(10000, 'FIM');
  AssertEquals(-1, SearchPattern(FSrc, Pat('FIM'), False, 0, 0, 10002, False, nil, nil));
  AssertEquals(10000, SearchPattern(FSrc, Pat('FIM'), False, 0, 0, 10003, False, nil, nil));
  AssertEquals(-1, SearchPattern(FSrc, Pat('FIM'), False, 0, 10001, FSrc.Size, False, nil, nil));
end;

procedure TSearchTest.BadSectorNeverMatches;
begin
  Put(5 * 512 + 100, 'SEGREDO');       // dentro do setor ruim
  Put(900000, 'SEGREDO');
  FDev.MarkBad(5);
  AssertEquals(900000, SearchPattern(FSrc, Pat('SEGREDO'), False, 0, 0, FSrc.Size, False, nil, nil));
  // zeros do setor ruim também não casam
  AssertEquals(-1, SearchPattern(FSrc, Sector(0, 600), False, 0, 4 * 512, 7 * 512, False, nil, nil));
end;

procedure TSearchTest.CancelReturnsMinus2;
var
  Cancel: Boolean;
begin
  Cancel := True;
  AssertEquals(-2, SearchPattern(FSrc, Pat('QUALQUER'), False, 0, 0, FSrc.Size, False, @Cancel, nil));
end;

initialization
  RegisterTest('Núcleo', TEditBufferTest);
  RegisterTest('Núcleo', TNavigationTest);
  RegisterTest('Núcleo', TBackupTest);
  RegisterTest('Núcleo', TCacheTest);
  RegisterTest('Núcleo', TSearchTest);
end.
