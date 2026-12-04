unit DemoDisk;

{ Discos de demonstração, gerados na memória com estruturas no formato real
  (servem para apresentar sem administrador e como dados de teste):

  DEMO-MBR  2 TB, setor de 512: MBR com NTFS (LBA 2048), FAT32 (LBA 206848)
            e uma estendida com uma lógica NTFS; setor ilegível no LBA 1000.
  DEMO-GPT  64 GB: MBR protetora, GPT com CRC válidos (cabeçalho e cópia no
            fim), EFI System em FAT32, MSR, Basic Data NTFS e Recovery.
  DEMO-VOL  a partição NTFS do DEMO-MBR aberta como volume.

  Os volumes NTFS têm registros da MFT com fixup, $STANDARD_INFORMATION,
  $FILE_NAME e $DATA residente, fragmentado (offset negativo), esparso e
  apagado. Os FAT32 têm FSInfo, duas FATs, nomes longos (LFN), subpasta e
  entrada apagada. Gravar altera só a memória (some ao fechar o programa). }

{$mode delphi}{$H+}

interface

uses
  SysUtils, Math, DateUtils, Generics.Collections, UI.Contracts, SectorDevice;

type
  TDemoStore = class
  private
    FSectors: TDictionary<Int64, TBytes>;
    FSectorSize: Cardinal;
    FSize: Int64;
    FRandLo, FRandHi, FBadLBA: Int64;
    function Sector(LBA: Int64): TBytes;
    procedure PutBytes(Off: Int64; const B: TBytes);
    procedure PutStr(Off: Int64; const S: AnsiString);
    procedure Put8(Off: Int64; V: Byte);
    procedure Put16(Off: Int64; V: Word);
    procedure Put32(Off: Int64; V: Cardinal);
    procedure Put64(Off: Int64; V: Int64);
    procedure BuildNTFS(BaseLBA, TotalSectors: Int64; const VolLabel: string; Serial: Int64);
    procedure BuildFAT32(BaseLBA, TotalSectors: Int64; SPC: Integer; const VolLabel: AnsiString;
      VolID: Cardinal);
  public
    constructor Create(ASize: Int64; ASectorSize: Cardinal);
    destructor Destroy; override;
    procedure ReadSector(LBA: Int64; Dest: PByte);
    procedure WriteSector(LBA: Int64; Src: PByte);
    function IsBad(LBA: Int64): Boolean;
    property SectorSize: Cardinal read FSectorSize;
    property Size: Int64 read FSize;
  end;

  TDemoDevice = class(TSectorDevice)
  private
    FStore: TDemoStore;
    FShift: Int64;       // em setores: > 0 abre uma partição como volume
    FWriteOpen: Boolean;
  public
    constructor Create(const APath, AName: string; AStore: TDemoStore; AShift, ASize: Int64;
      AKind: TSourceKind);
    function ReadSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean; override;
    function OpenWrite(out ErrorMsg: string): Boolean; override;
    procedure CloseWrite; override;
    function WriteOpened: Boolean; override;
    function WriteSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean; override;
  end;

const
  DEMO_MBR = 'DEMO-MBR';
  DEMO_GPT = 'DEMO-GPT';
  DEMO_VOL = 'DEMO-VOL';

  DEMO_BAD_LBA = 1000;
  DEMO_NTFS_LBA = 2048;
  DEMO_NTFS_SECTORS = 204800;
  DEMO_FAT_LBA = 206848;
  DEMO_FAT_SECTORS = 1048576;
  DEMO_EXT_LBA = 1255424;
  DEMO_EXT_SECTORS = 409600;
  DEMO_GPT_NTFS_LBA = 239616;

function DemoDisks: TArray<TDiskInfo>;
function IsDemoPath(const Path: string): Boolean;
function CreateDemoDevice(const Path: string): TSectorDevice;
{ Recria os discos de demonstração (descarta gravações; usado nos testes). }
procedure ResetDemoDisks;
{ Converte 'XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX' para os 16 bytes do GPT. }
function GuidBytes(const S: string): TBytes;

implementation

uses
  Templates.Core;

var
  StoreMBR, StoreGPT: TDemoStore;

function NextRand(var Seed: Cardinal): Byte;
begin
  Seed := Cardinal(QWord(Seed) * 1103515245 + 12345);
  Result := Byte(Seed shr 16);
end;

function Align8(N: Integer): Integer;
begin
  Result := (N + 7) and not 7;
end;

function Utf16Bytes(const S: string): TBytes;
var
  W: UnicodeString;
  I: Integer;
begin
  W := UTF8Decode(S);
  Result := nil;
  SetLength(Result, Length(W) * 2);
  for I := 1 to Length(W) do
  begin
    Result[(I - 1) * 2] := Byte(Ord(W[I]));
    Result[(I - 1) * 2 + 1] := Byte(Ord(W[I]) shr 8);
  end;
end;

function Bytes(const A: array of Byte): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(A));
  for I := 0 to High(A) do Result[I] := A[I];
end;

procedure Append(var A: TBytes; const B: TBytes);
var
  N: Integer;
begin
  N := Length(A);
  SetLength(A, N + Length(B));
  if Length(B) > 0 then
    Move(B[0], A[N], Length(B));
end;

procedure PutA(var B: TBytes; P: Integer; const S: AnsiString);
begin
  if S <> '' then
    Move(S[1], B[P], Length(S));
end;

function AnsiBytes(const S: AnsiString): TBytes;
begin
  Result := nil;
  SetLength(Result, Length(S));
  if S <> '' then Move(S[1], Result[0], Length(S));
end;

procedure W16(var B: TBytes; P: Integer; V: Word);
begin
  B[P] := Byte(V); B[P + 1] := Byte(V shr 8);
end;

procedure W32(var B: TBytes; P: Integer; V: Cardinal);
begin
  W16(B, P, Word(V)); W16(B, P + 2, Word(V shr 16));
end;

procedure W64(var B: TBytes; P: Integer; V: Int64);
begin
  W32(B, P, Cardinal(V and $FFFFFFFF)); W32(B, P + 4, Cardinal(V shr 32));
end;

function GuidBytes(const S: string): TBytes;
var
  H: string;
  I: Integer;
  Raw: array[0..15] of Byte;
begin
  H := StringReplace(S, '-', '', [rfReplaceAll]);
  for I := 0 to 15 do
    Raw[I] := StrToInt('$' + Copy(H, I * 2 + 1, 2));
  Result := nil;
  SetLength(Result, 16);
  // três primeiros grupos little-endian
  Result[0] := Raw[3]; Result[1] := Raw[2]; Result[2] := Raw[1]; Result[3] := Raw[0];
  Result[4] := Raw[5]; Result[5] := Raw[4];
  Result[6] := Raw[7]; Result[7] := Raw[6];
  for I := 8 to 15 do Result[I] := Raw[I];
end;

function DemoFileTime: Int64;
const
  EPOCH_DIFF_DAYS = 109205;   // 1601-01-01 a 1899-12-30
var
  DT: TDateTime;
begin
  DT := EncodeDateTime(2026, 11, 5, 10, 30, 0, 0);
  Result := Round((DT + EPOCH_DIFF_DAYS) * 864000000000.0);
end;

{ TDemoStore }

constructor TDemoStore.Create(ASize: Int64; ASectorSize: Cardinal);
begin
  inherited Create;
  FSectors := TDictionary<Int64, TBytes>.Create;
  FSize := ASize;
  FSectorSize := ASectorSize;
  FRandLo := -1;
  FRandHi := -1;
  FBadLBA := -1;
end;

destructor TDemoStore.Destroy;
begin
  FSectors.Free;
  inherited;
end;

function TDemoStore.Sector(LBA: Int64): TBytes;
begin
  if not FSectors.TryGetValue(LBA, Result) then
  begin
    SetLength(Result, FSectorSize);
    FillChar(Result[0], FSectorSize, 0);
    FSectors.Add(LBA, Result);
  end;
end;

procedure TDemoStore.PutBytes(Off: Int64; const B: TBytes);
var
  I, N: Integer;
  LBA, InSec: Int64;
  S: TBytes;
begin
  I := 0;
  while I < Length(B) do
  begin
    LBA := (Off + I) div FSectorSize;
    InSec := (Off + I) mod FSectorSize;
    S := Sector(LBA);
    N := Min(Int64(Length(B) - I), FSectorSize - InSec);
    Move(B[I], S[InSec], N);
    Inc(I, N);
  end;
end;

procedure TDemoStore.PutStr(Off: Int64; const S: AnsiString);
begin
  PutBytes(Off, AnsiBytes(S));
end;

procedure TDemoStore.Put8(Off: Int64; V: Byte);
var
  B: TBytes;
begin
  SetLength(B, 1);
  B[0] := V;
  PutBytes(Off, B);
end;

procedure TDemoStore.Put16(Off: Int64; V: Word);
var
  B: TBytes;
begin
  SetLength(B, 2);
  W16(B, 0, V);
  PutBytes(Off, B);
end;

procedure TDemoStore.Put32(Off: Int64; V: Cardinal);
var
  B: TBytes;
begin
  SetLength(B, 4);
  W32(B, 0, V);
  PutBytes(Off, B);
end;

procedure TDemoStore.Put64(Off: Int64; V: Int64);
var
  B: TBytes;
begin
  SetLength(B, 8);
  W64(B, 0, V);
  PutBytes(Off, B);
end;

function TDemoStore.IsBad(LBA: Int64): Boolean;
begin
  Result := LBA = FBadLBA;
end;

procedure TDemoStore.ReadSector(LBA: Int64; Dest: PByte);
var
  S: TBytes;
  Seed: Cardinal;
  I: Integer;
begin
  if FSectors.TryGetValue(LBA, S) then
    Move(S[0], Dest^, FSectorSize)
  else if (LBA >= FRandLo) and (LBA <= FRandHi) then
  begin
    Seed := Cardinal(LBA) * 2654435761;
    for I := 0 to FSectorSize - 1 do
      Dest[I] := NextRand(Seed);
  end
  else
    FillChar(Dest^, FSectorSize, 0);
end;

procedure TDemoStore.WriteSector(LBA: Int64; Src: PByte);
var
  S: TBytes;
begin
  SetLength(S, FSectorSize);
  Move(Src^, S[0], FSectorSize);
  FSectors.AddOrSetValue(LBA, S);
end;

{ ---- NTFS ---- }

function ResAttr(AType: Cardinal; Id: Word; const Value: TBytes): TBytes;
var
  Len: Integer;
begin
  Len := Align8(24 + Length(Value));
  Result := nil;
  SetLength(Result, Len);
  FillChar(Result[0], Len, 0);
  W32(Result, 0, AType);
  W32(Result, 4, Len);
  Result[8] := 0;                // residente
  W16(Result, 10, $18);          // offset do nome
  W16(Result, 14, Id);
  W32(Result, 16, Length(Value));
  W16(Result, 20, $18);          // offset do valor
  if Length(Value) > 0 then
    Move(Value[0], Result[24], Length(Value));
end;

function NonResAttr(AType: Cardinal; Id: Word; const Runs: TBytes;
  LastVCN, AllocSize, RealSize: Int64): TBytes;
var
  Len: Integer;
begin
  Len := Align8(64 + Length(Runs));
  Result := nil;
  SetLength(Result, Len);
  FillChar(Result[0], Len, 0);
  W32(Result, 0, AType);
  W32(Result, 4, Len);
  Result[8] := 1;                // não residente
  W16(Result, 10, $40);
  W16(Result, 14, Id);
  W64(Result, 16, 0);            // VCN inicial
  W64(Result, 24, LastVCN);
  W16(Result, 32, $40);          // offset dos runs
  W64(Result, 40, AllocSize);
  W64(Result, 48, RealSize);
  W64(Result, 56, RealSize);
  Move(Runs[0], Result[64], Length(Runs));
end;

function StdInfo(T: Int64; Attrs: Cardinal): TBytes;
begin
  Result := nil;
  SetLength(Result, 72);
  FillChar(Result[0], 72, 0);
  W64(Result, 0, T); W64(Result, 8, T); W64(Result, 16, T); W64(Result, 24, T);
  W32(Result, 32, Attrs);
end;

function FileNameVal(ParentRec: Int64; const Name: string; T, Alloc, RealSize: Int64;
  Flags: Cardinal): TBytes;
var
  N: TBytes;
begin
  N := Utf16Bytes(Name);
  Result := nil;
  SetLength(Result, 66 + Length(N));
  FillChar(Result[0], Length(Result), 0);
  W64(Result, 0, ParentRec or (Int64(ParentRec) shl 48));   // seq = nº do registro
  W64(Result, 8, T); W64(Result, 16, T); W64(Result, 24, T); W64(Result, 32, T);
  W64(Result, 40, Alloc);
  W64(Result, 48, RealSize);
  W32(Result, 56, Flags);
  Result[64] := Length(N) div 2;
  Result[65] := 3;               // Win32 e DOS
  if Length(N) > 0 then
    Move(N[0], Result[66], Length(N));
end;

{ Registro de 1 KB com fixup aplicado (como está no disco). }
function MftRecord(RecNo: Integer; Flags: Word; const Attrs: array of TBytes): TBytes;
const
  USN = $0001;
var
  P, I: Integer;
begin
  Result := nil;
  SetLength(Result, 1024);
  FillChar(Result[0], 1024, 0);
  Result[0] := Ord('F'); Result[1] := Ord('I'); Result[2] := Ord('L'); Result[3] := Ord('E');
  W16(Result, 4, $30);           // offset do array de fixup
  W16(Result, 6, 3);             // USN + 2 blocos de 512
  W64(Result, 8, $1000000 + RecNo);
  W16(Result, 16, 1);
  W16(Result, 18, 1);
  W16(Result, 20, $38);          // primeiro atributo
  W16(Result, 22, Flags);
  P := $38;
  for I := 0 to High(Attrs) do
  begin
    Move(Attrs[I][0], Result[P], Length(Attrs[I]));
    Inc(P, Length(Attrs[I]));
  end;
  W32(Result, P, $FFFFFFFF);
  W32(Result, 24, P + 8);        // tamanho usado
  W32(Result, 28, 1024);
  W16(Result, 40, Length(Attrs));
  W32(Result, 44, RecNo);
  // fixup: guarda os 2 últimos bytes de cada bloco e põe o USN no lugar
  W16(Result, $30, USN);
  for I := 1 to 2 do
  begin
    Result[$30 + I * 2] := Result[I * 512 - 2];
    Result[$30 + I * 2 + 1] := Result[I * 512 - 1];
    W16(Result, I * 512 - 2, USN);
  end;
end;

procedure TDemoStore.BuildNTFS(BaseLBA, TotalSectors: Int64; const VolLabel: string;
  Serial: Int64);
const
  SPC = 8;
  CLU = 4096;
  MFT_CLU = 4096;
  MIRR_CLU = 2;
  ROOT = 5;
var
  Base, MftOff: Int64;
  T: Int64;
  Rec: TBytes;
  I: Integer;
  Txt, Jpg, Data: TBytes;
  Seed: Cardinal;
  Runs: TBytes;

  procedure PutRecord(N: Integer; const R: TBytes);
  begin
    PutBytes(MftOff + Int64(N) * 1024, R);
  end;

  function Runs1(LenClu, Lcn: Int64): TBytes;
  begin
    // cabeçalho 0x21/0x31: 1 byte de contagem, 2 ou 3 de offset
    if Lcn < $8000 then
    begin
      Result := nil;
      SetLength(Result, 5);
      Result[0] := $21; Result[1] := Byte(LenClu);
      Result[2] := Byte(Lcn); Result[3] := Byte(Lcn shr 8); Result[4] := 0;
    end
    else
    begin
      SetLength(Result, 6);
      Result[0] := $31; Result[1] := Byte(LenClu);
      Result[2] := Byte(Lcn); Result[3] := Byte(Lcn shr 8); Result[4] := Byte(Lcn shr 16);
      Result[5] := 0;
    end;
  end;

  function SysFile(N: Integer; const FName: string; const Extra: array of TBytes;
    IsDir: Boolean = False): TBytes;
  var
    A: array of TBytes;
    K: Integer;
    Fl: Word;
  begin
    SetLength(A, 2 + Length(Extra));
    A[0] := ResAttr($10, 0, StdInfo(T, $06));   // oculto + sistema
    A[1] := ResAttr($30, 1, FileNameVal(ROOT, FName, T, 0, 0, $06));
    for K := 0 to High(Extra) do A[2 + K] := Extra[K];
    Fl := 1;
    if IsDir then Fl := 3;
    Result := MftRecord(N, Fl, A);
  end;

begin
  Base := BaseLBA * FSectorSize;
  T := DemoFileTime;
  // boot sector
  Put8(Base, $EB); Put8(Base + 1, $52); Put8(Base + 2, $90);
  PutStr(Base + 3, 'NTFS    ');
  Put16(Base + 11, 512);
  Put8(Base + 13, SPC);
  Put8(Base + 21, $F8);
  Put16(Base + 24, 63);
  Put16(Base + 26, 255);
  Put32(Base + 28, Cardinal(BaseLBA));
  Put64(Base + 40, TotalSectors - 1);
  Put64(Base + 48, MFT_CLU);
  Put64(Base + 56, MIRR_CLU);
  Put8(Base + 64, $F6);          // -10: registro de 1024 bytes
  Put8(Base + 68, $01);
  Put64(Base + 72, Serial);
  PutStr(Base + 400, 'A disk read error occurred'#0'BOOTMGR is missing'#0);
  Put16(Base + 510, $AA55);
  // cópia no último setor
  PutBytes(Base + (TotalSectors - 1) * 512, Copy(Sector(BaseLBA), 0, 512));

  MftOff := Base + Int64(MFT_CLU) * CLU;
  // 0 $MFT: 64 clusters (256 registros) a partir do cluster 4096
  PutRecord(0, SysFile(0, '$MFT', [NonResAttr($80, 2, Runs1(64, MFT_CLU), 63, 64 * CLU, 64 * CLU)]));
  PutRecord(1, SysFile(1, '$MFTMirr', [NonResAttr($80, 2, Runs1(1, MIRR_CLU), 0, CLU, 4096)]));
  PutRecord(2, SysFile(2, '$LogFile', [NonResAttr($80, 2, Runs1(16, 4200), 15, 16 * CLU, 16 * CLU)]));
  PutRecord(3, SysFile(3, '$Volume', [ResAttr($60, 2, Utf16Bytes(VolLabel)),
    ResAttr($70, 3, Bytes([0, 0, 0, 0, 0, 0, 0, 0, 3, 1, 0, 0]))]));
  PutRecord(4, SysFile(4, '$AttrDef', [NonResAttr($80, 2, Runs1(1, 4300), 0, CLU, 2560)]));
  PutRecord(5, SysFile(5, '.', [ResAttr($90, 2, Bytes([$30, 0, 0, 0, 1, 0, 0, 0,
    0, $10, 0, 0, 1, 0, 0, 0, $10, 0, 0, 0, $20, 0, 0, 0, $20, 0, 0, 0, 0, 0, 0, 0]))], True));
  PutRecord(6, SysFile(6, '$Bitmap', [NonResAttr($80, 2, Runs1(1, 4310), 0, CLU, 3200)]));
  PutRecord(7, SysFile(7, '$Boot', [NonResAttr($80, 2, Runs1(2, 0), 1, 2 * CLU, 8192)]));
  PutRecord(8, SysFile(8, '$BadClus', [ResAttr($80, 2, nil)]));
  PutRecord(9, SysFile(9, '$Secure', []));
  PutRecord(10, SysFile(10, '$UpCase', [NonResAttr($80, 2, Runs1(32, 4320), 31, 32 * CLU, 131072)]));
  PutRecord(11, SysFile(11, '$Extend', [], True));

  // 40 Leia-me.txt: conteúdo residente (dentro do próprio registro)
  Txt := AnsiBytes('Disk Editor - arquivo de demonstracao. Este texto fica dentro do ' +
    'proprio registro da MFT (atributo $DATA residente).');
  PutRecord(40, MftRecord(40, 1, [ResAttr($10, 0, StdInfo(T, $20)),
    ResAttr($30, 1, FileNameVal(ROOT, 'Leia-me.txt', T, 0, Length(Txt), $20)),
    ResAttr($80, 2, Txt)]));

  // 41 foto.jpg: fragmentado em 2 runs; o 2º offset é negativo (-1000)
  SetLength(Runs, 7);
  Runs[0] := $21; Runs[1] := 3; Runs[2] := $70; Runs[3] := $17;   // 3 clusters no 6000
  Runs[4] := $21; Runs[5] := 2;                                    // 2 clusters no 5000
  SetLength(Runs, 8);
  Runs[6] := $18; Runs[7] := $FC;                                  // -1000 = 0xFC18
  SetLength(Runs, 9);
  Runs[8] := 0;
  PutRecord(41, MftRecord(41, 1, [ResAttr($10, 0, StdInfo(T, $20)),
    ResAttr($30, 1, FileNameVal(ROOT, 'foto.jpg', T, 5 * CLU, 18000, $20)),
    NonResAttr($80, 2, Runs, 4, 5 * CLU, 18000)]));
  Seed := $C0FFEE;
  SetLength(Jpg, 3 * CLU);
  for I := 0 to High(Jpg) do Jpg[I] := NextRand(Seed);
  Move(AnsiBytes(#$FF#$D8#$FF#$E0#0#$10'JFIF'#0)[0], Jpg[0], 11);
  PutBytes(Base + 6000 * CLU, Jpg);
  SetLength(Jpg, 18000 - 3 * CLU);
  for I := 0 to High(Jpg) do Jpg[I] := NextRand(Seed);
  Jpg[High(Jpg) - 1] := $FF; Jpg[High(Jpg)] := $D9;
  PutBytes(Base + 5000 * CLU, Jpg);

  // 42 nome com acento + arquivo esparso: 1 cluster, 10 esparsos, 1 cluster
  SetLength(Runs, 9);
  Runs[0] := $21; Runs[1] := 1; Runs[2] := $58; Runs[3] := $1B;   // cluster 7000
  Runs[4] := $01; Runs[5] := 10;                                   // 10 clusters esparsos
  Runs[6] := $11; Runs[7] := 1; Runs[8] := 1;                     // +1 = cluster 7001
  SetLength(Runs, 10);
  Runs[9] := 0;
  PutRecord(42, MftRecord(42, 1, [ResAttr($10, 0, StdInfo(T, $220)),
    ResAttr($30, 1, FileNameVal(ROOT, 'Relatório Disk Editor.dat', T, 12 * CLU, 12 * CLU, $220)),
    NonResAttr($80, 2, Runs, 11, 12 * CLU, 12 * CLU)]));
  Data := AnsiBytes('Relatorio - inicio (cluster 7000)');
  PutBytes(Base + 7000 * CLU, Data);
  Data := AnsiBytes('Relatorio - fim (cluster 7001, depois de 10 clusters esparsos)');
  PutBytes(Base + 7001 * CLU, Data);

  // 43 apagado.txt: registro livre (flags 0), dados ainda lá
  Txt := AnsiBytes('Arquivo apagado: o registro continua na MFT ate ser reaproveitado.');
  PutRecord(43, MftRecord(43, 0, [ResAttr($10, 0, StdInfo(T, $20)),
    ResAttr($30, 1, FileNameVal(ROOT, 'apagado.txt', T, 0, Length(Txt), $20)),
    ResAttr($80, 2, Txt)]));

  // MFTMirr: cópia dos 4 primeiros registros
  Rec := nil;
  for I := 0 to 3 do
  begin
    SetLength(Rec, 1024);
    Move(Sector(MftOff div 512 + I * 2)[0], Rec[0], 512);
    Move(Sector(MftOff div 512 + I * 2 + 1)[0], Rec[512], 512);
    PutBytes(Base + Int64(MIRR_CLU) * CLU + I * 1024, Rec);
  end;
end;

{ ---- FAT32 ---- }

function LfnChecksum(const Name83: AnsiString): Byte;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to 11 do
    Result := Byte(((Result and 1) shl 7) + (Result shr 1) + Ord(Name83[I]));
end;

function DosDate(Y, M, D: Integer): Word;
begin
  Result := ((Y - 1980) shl 9) or (M shl 5) or D;
end;

function DosTime(H, N, S: Integer): Word;
begin
  Result := (H shl 11) or (N shl 5) or (S div 2);
end;

function DirEntry(const Name83: AnsiString; Attr: Byte; Cluster: Cardinal; Size: Cardinal): TBytes;
begin
  Result := nil;
  SetLength(Result, 32);
  FillChar(Result[0], 32, 0);
  PutA(Result, 0, Copy(Name83, 1, 11));
  Result[11] := Attr;
  W16(Result, 14, DosTime(10, 30, 0));
  W16(Result, 16, DosDate(2026, 11, 5));
  W16(Result, 18, DosDate(2026, 11, 5));
  W16(Result, 20, Word(Cluster shr 16));
  W16(Result, 22, DosTime(10, 30, 0));
  W16(Result, 24, DosDate(2026, 11, 5));
  W16(Result, 26, Word(Cluster));
  W32(Result, 28, Size);
end;

{ Entradas LFN (em ordem de gravação: último pedaço primeiro). }
function LfnEntries(const LongName: string; const Name83: AnsiString): TBytes;
var
  W: UnicodeString;
  Parts, P, K, Pos0: Integer;
  E: TBytes;
  Chk: Byte;
  C: Word;
  Slots: array[0..12] of Integer;
begin
  Result := nil;
  W := UTF8Decode(LongName);
  Parts := (Length(W) + 12) div 13;
  Chk := LfnChecksum(Name83);
  // posições dos 13 caracteres dentro da entrada de 32 bytes
  Slots[0] := 1; Slots[1] := 3; Slots[2] := 5; Slots[3] := 7; Slots[4] := 9;
  Slots[5] := 14; Slots[6] := 16; Slots[7] := 18; Slots[8] := 20; Slots[9] := 22; Slots[10] := 24;
  Slots[11] := 28; Slots[12] := 30;
  for P := Parts downto 1 do
  begin
    SetLength(E, 32);
    FillChar(E[0], 32, 0);
    E[0] := P;
    if P = Parts then E[0] := E[0] or $40;
    E[11] := $0F;
    E[13] := Chk;
    for K := 0 to 12 do
    begin
      Pos0 := (P - 1) * 13 + K + 1;
      if Pos0 <= Length(W) then C := Ord(W[Pos0])
      else if Pos0 = Length(W) + 1 then C := 0
      else C := $FFFF;
      W16(E, Slots[K], C);
    end;
    Append(Result, E);
  end;
end;

procedure TDemoStore.BuildFAT32(BaseLBA, TotalSectors: Int64; SPC: Integer;
  const VolLabel: AnsiString; VolID: Cardinal);
const
  RESERVED = 32;
  FATS = 2;
var
  Base, Fat1, DataStart, Clu: Int64;
  SPF, Tmp1, Tmp2: Int64;
  Fat: array of Cardinal;
  NextClu: Cardinal;
  Root, Sub, Txt, Jpg, Dir: TBytes;
  Seed: Cardinal;
  I: Integer;
  Boot: TBytes;

  function Alloc(Bytes: Int64): Cardinal;
  var
    N, K: Integer;
  begin
    N := Max(1, (Bytes + Clu - 1) div Clu);
    Result := NextClu;
    for K := 0 to N - 1 do
      if K = N - 1 then Fat[NextClu + K] := $0FFFFFFF
      else Fat[NextClu + K] := NextClu + K + 1;
    Inc(NextClu, N);
  end;

  function CluOff(C: Cardinal): Int64;
  begin
    Result := DataStart + (Int64(C) - 2) * Clu;
  end;

var
  RootClu, TxtClu, JpgClu, SubClu, NotesClu, DelClu: Cardinal;
  Notes, Del: TBytes;
  FatBytes: TBytes;
  Label11: AnsiString;
begin
  Base := BaseLBA * 512;
  Clu := Int64(SPC) * 512;
  // tamanho da FAT pela fórmula da especificação da Microsoft
  Tmp1 := TotalSectors - RESERVED;
  Tmp2 := (256 * SPC + FATS) div 2;
  SPF := (Tmp1 + Tmp2 - 1) div Tmp2;
  Fat1 := Base + RESERVED * 512;
  DataStart := Base + (RESERVED + FATS * SPF) * 512;
  SetLength(Fat, 256);
  FillChar(Fat[0], SizeOf(Cardinal) * Length(Fat), 0);
  Fat[0] := $0FFFFFF8;
  Fat[1] := $0FFFFFFF;
  NextClu := 2;

  Label11 := Copy(VolLabel + '           ', 1, 11);
  Txt := AnsiBytes('Leia-me primeiro: este arquivo esta num volume FAT32 de demonstracao.'#13#10 +
    'O nome longo fica nas entradas LFN (atributo 0x0F) antes da entrada 8.3.'#13#10);
  SetLength(Jpg, 10000);
  Seed := $BEEF;
  for I := 0 to High(Jpg) do Jpg[I] := NextRand(Seed);
  Move(AnsiBytes(#$FF#$D8#$FF#$E0#0#$10'JFIF'#0)[0], Jpg[0], 11);
  Jpg[High(Jpg) - 1] := $FF; Jpg[High(Jpg)] := $D9;
  Notes := AnsiBytes('Notas dentro da SUBPASTA.'#13#10);
  Del := AnsiBytes('Este arquivo foi apagado: a entrada comeca com 0xE5.'#13#10);

  RootClu := Alloc(Clu);
  TxtClu := Alloc(Length(Txt));
  JpgClu := Alloc(Length(Jpg));
  SubClu := Alloc(Clu);
  NotesClu := Alloc(Length(Notes));
  DelClu := NextClu;          // apagado: cluster livre na FAT, dados ainda lá
  Inc(NextClu);

  // diretório raiz
  Root := DirEntry(Label11, $08, 0, 0);
  Append(Root, LfnEntries('Leia-me primeiro.txt', 'LEIA-M~1TXT'));
  Append(Root, DirEntry('LEIA-M~1TXT', $20, TxtClu, Length(Txt)));
  Append(Root, DirEntry('FOTO    JPG', $20, JpgClu, Length(Jpg)));
  Append(Root, DirEntry('SUBPASTA   ', $10, SubClu, 0));
  Dir := DirEntry('APAGADO TXT', $20, DelClu, Length(Del));
  Dir[0] := $E5;
  Append(Root, Dir);
  PutBytes(CluOff(RootClu), Root);
  // subpasta: ".", ".." e um arquivo
  Sub := DirEntry('.          ', $10, SubClu, 0);
  Append(Sub, DirEntry('..         ', $10, 0, 0));
  Append(Sub, DirEntry('NOTAS   TXT', $20, NotesClu, Length(Notes)));
  PutBytes(CluOff(SubClu), Sub);
  PutBytes(CluOff(TxtClu), Txt);
  PutBytes(CluOff(JpgClu), Jpg);
  PutBytes(CluOff(NotesClu), Notes);
  PutBytes(CluOff(DelClu), Del);

  // FAT1 e FAT2
  SetLength(FatBytes, NextClu * 4);
  for I := 0 to NextClu - 1 do W32(FatBytes, I * 4, Fat[I]);
  PutBytes(Fat1, FatBytes);
  PutBytes(Fat1 + SPF * 512, FatBytes);

  // boot sector
  SetLength(Boot, 512);
  FillChar(Boot[0], 512, 0);
  Boot[0] := $EB; Boot[1] := $58; Boot[2] := $90;
  PutA(Boot, 3, 'MSDOS5.0');
  W16(Boot, 11, 512);
  Boot[13] := SPC;
  W16(Boot, 14, RESERVED);
  Boot[16] := FATS;
  Boot[21] := $F8;
  W16(Boot, 24, 63);
  W16(Boot, 26, 255);
  W32(Boot, 28, Cardinal(BaseLBA));
  W32(Boot, 32, Cardinal(TotalSectors));
  W32(Boot, 36, Cardinal(SPF));
  W32(Boot, 44, RootClu);
  W16(Boot, 48, 1);              // FSInfo
  W16(Boot, 50, 6);              // cópia do boot sector
  Boot[64] := $80;
  Boot[66] := $29;
  W32(Boot, 67, VolID);
  PutA(Boot, 71, Label11);
  PutA(Boot, 82, 'FAT32   ');
  PutA(Boot, 400, 'Remove disks or other media.');
  W16(Boot, 510, $AA55);
  PutBytes(Base, Boot);
  PutBytes(Base + 6 * 512, Boot);
  // FSInfo (e cópia no setor 7)
  PutStr(Base + 512, 'RRaA');
  PutStr(Base + 512 + 484, 'rrAa');
  Put32(Base + 512 + 488, Cardinal((TotalSectors - RESERVED - FATS * SPF) div SPC - (NextClu - 2)));
  Put32(Base + 512 + 492, NextClu);
  Put32(Base + 512 + 508, $AA550000);
  PutBytes(Base + 7 * 512, Copy(Sector(BaseLBA + 1), 0, 512));
end;

{ ---- discos ---- }

function BuildMBRDisk: TDemoStore;
var
  S: TDemoStore;
  Seed: Cardinal;
  I: Integer;
  B: TBytes;
  LogicalLBA: Int64;
begin
  S := TDemoStore.Create(Int64(2) * 1024 * 1024 * 1024 * 1024, 512);
  // MBR
  SetLength(B, 440);
  Seed := $33C08ED0;
  for I := 0 to 439 do B[I] := NextRand(Seed);
  S.PutBytes(0, B);
  S.PutStr(300, 'Invalid partition table'#0'Error loading operating system'#0);
  S.Put32(440, $A1B2C3D4);
  // 1: NTFS ativa
  S.Put8(446, $80); S.Put8(446 + 4, $07);
  S.Put32(446 + 8, DEMO_NTFS_LBA); S.Put32(446 + 12, DEMO_NTFS_SECTORS);
  // 2: FAT32 (LBA)
  S.Put8(462 + 4, $0C);
  S.Put32(462 + 8, DEMO_FAT_LBA); S.Put32(462 + 12, DEMO_FAT_SECTORS);
  // 3: estendida com uma lógica NTFS
  S.Put8(478 + 4, $0F);
  S.Put32(478 + 8, DEMO_EXT_LBA); S.Put32(478 + 12, DEMO_EXT_SECTORS);
  S.Put16(510, $AA55);
  // EBR: lógica a 2048 setores do EBR
  LogicalLBA := DEMO_EXT_LBA + 2048;
  S.Put8(DEMO_EXT_LBA * 512 + 446 + 4, $07);
  S.Put32(DEMO_EXT_LBA * 512 + 446 + 8, 2048);
  S.Put32(DEMO_EXT_LBA * 512 + 446 + 12, DEMO_EXT_SECTORS - 2048);
  S.Put16(DEMO_EXT_LBA * 512 + 510, $AA55);

  S.PutStr(50 * 512 + 16, 'Disk Editor - disco de demonstracao (gerado na memoria)');
  S.FRandLo := 100;
  S.FRandHi := 199;
  S.FBadLBA := DEMO_BAD_LBA;

  S.BuildNTFS(DEMO_NTFS_LBA, DEMO_NTFS_SECTORS, 'DEMO NTFS', $1234ABCD5678EF01);
  S.BuildFAT32(DEMO_FAT_LBA, DEMO_FAT_SECTORS, 8, 'DEMO FAT32', $2026ABCD);
  S.BuildNTFS(LogicalLBA, DEMO_EXT_SECTORS - 2048, 'LOGICA', $0BADF00D12345678);
  Result := S;
end;

procedure PutGptEntry(var E: TBytes; Index: Integer; const TypeGuid, UniqueGuid: string;
  First, Last: Int64; Attr: Int64; const Name: string);
var
  P: Integer;
  N: TBytes;
begin
  P := Index * 128;
  Move(GuidBytes(TypeGuid)[0], E[P], 16);
  Move(GuidBytes(UniqueGuid)[0], E[P + 16], 16);
  W64(E, P + 32, First);
  W64(E, P + 40, Last);
  W64(E, P + 48, Attr);
  N := Utf16Bytes(Name);
  Move(N[0], E[P + 56], Min(Length(N), 72));
end;

function GptHeader(CurLBA, BackupLBA, EntLBA, LastLBA: Int64; EntCrc: Cardinal): TBytes;
begin
  Result := nil;
  SetLength(Result, 512);
  FillChar(Result[0], 512, 0);
  PutA(Result, 0, 'EFI PART');
  W32(Result, 8, $00010000);
  W32(Result, 12, 92);
  W64(Result, 24, CurLBA);
  W64(Result, 32, BackupLBA);
  W64(Result, 40, 34);
  W64(Result, 48, LastLBA - 33);
  Move(GuidBytes('6D6F6364-6572-4B53-4944-454449544F52')[0], Result[56], 16);
  W64(Result, 72, EntLBA);
  W32(Result, 80, 128);
  W32(Result, 84, 128);
  W32(Result, 88, EntCrc);
  W32(Result, 16, CRC32(Result, 0, 92));
end;

function BuildGPTDisk: TDemoStore;
const
  T_ESP = 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B';
  T_MSR = 'E3C9E316-0B5C-4DB8-817D-F92DF00215AE';
  T_DATA = 'EBD0A0A2-B9E5-4433-87C0-68B6B72699C7';
  T_RE = 'DE94BBA4-06D1-4D40-A16A-BFD50179D6AC';
var
  S: TDemoStore;
  Total, Last: Int64;
  E: TBytes;
  Crc: Cardinal;
begin
  Total := Int64(64) * 1024 * 1024 * 1024 div 512;
  Last := Total - 1;
  S := TDemoStore.Create(Total * 512, 512);
  // MBR protetora
  S.Put8(446 + 4, $EE);
  S.Put32(446 + 8, 1);
  S.Put32(446 + 12, Cardinal(Min(Int64($FFFFFFFF), Total - 1)));
  S.Put16(510, $AA55);
  // entradas
  SetLength(E, 128 * 128);
  FillChar(E[0], Length(E), 0);
  PutGptEntry(E, 0, T_ESP, '11111111-2222-3333-4444-000000000001', 2048, 206847, 0,
    'EFI system partition');
  PutGptEntry(E, 1, T_MSR, '11111111-2222-3333-4444-000000000002', 206848, 239615, 0,
    'Microsoft reserved partition');
  PutGptEntry(E, 2, T_DATA, '11111111-2222-3333-4444-000000000003', DEMO_GPT_NTFS_LBA,
    DEMO_GPT_NTFS_LBA + 1048576 - 1, 0, 'Basic data partition');
  PutGptEntry(E, 3, T_RE, '11111111-2222-3333-4444-000000000004', 1288192, 1288192 + 1024000 - 1,
    Int64($8000000000000001), 'Windows RE');
  Crc := CRC32(E, 0, Length(E));
  S.PutBytes(2 * 512, E);
  S.PutBytes((Last - 32) * 512, E);
  S.PutBytes(512, GptHeader(1, Last, 2, Last, Crc));
  S.PutBytes(Last * 512, GptHeader(Last, 1, Last - 32, Last, Crc));

  S.BuildFAT32(2048, 204800, 1, 'EFI', $0E5F0E5F);
  S.BuildNTFS(DEMO_GPT_NTFS_LBA, 1048576, 'DADOS', $5EED5EED5EED5EED);
  Result := S;
end;

procedure EnsureStores;
begin
  if StoreMBR = nil then StoreMBR := BuildMBRDisk;
  if StoreGPT = nil then StoreGPT := BuildGPTDisk;
end;

procedure ResetDemoDisks;
begin
  FreeAndNil(StoreMBR);
  FreeAndNil(StoreGPT);
end;

function IsDemoPath(const Path: string): Boolean;
begin
  Result := SameText(Path, DEMO_MBR) or SameText(Path, DEMO_GPT) or SameText(Path, DEMO_VOL);
end;

function DemoDisks: TArray<TDiskInfo>;
begin
  Result := nil;
  SetLength(Result, 3);
  Result[0] := Default(TDiskInfo);
  Result[0].Kind := skDemo;
  Result[0].Path := DEMO_MBR;
  Result[0].Model := 'Disco de demonstração (MBR)';
  Result[0].Size := Int64(2) * 1024 * 1024 * 1024 * 1024;
  Result[0].SectorSize := 512;
  Result[0].Scheme := 'MBR';
  Result[0].Partitions := 'NTFS 100 MB, FAT32 512 MB, lógica NTFS 199 MB';

  Result[1] := Default(TDiskInfo);
  Result[1].Kind := skDemo;
  Result[1].Path := DEMO_GPT;
  Result[1].Model := 'Disco de demonstração (GPT)';
  Result[1].Size := Int64(64) * 1024 * 1024 * 1024;
  Result[1].SectorSize := 512;
  Result[1].Scheme := 'GPT';
  Result[1].Partitions := 'EFI 100 MB, MSR 16 MB, NTFS 512 MB, Recovery 500 MB';

  Result[2] := Default(TDiskInfo);
  Result[2].Kind := skDemo;
  Result[2].Path := DEMO_VOL;
  Result[2].Model := 'Volume de demonstração (partição 1 do DEMO-MBR)';
  Result[2].Size := Int64(DEMO_NTFS_SECTORS) * 512;
  Result[2].SectorSize := 512;
  Result[2].Scheme := 'volume';
  Result[2].Partitions := 'NTFS';
end;

function CreateDemoDevice(const Path: string): TSectorDevice;
begin
  EnsureStores;
  if SameText(Path, DEMO_MBR) then
    Result := TDemoDevice.Create(DEMO_MBR, 'Demonstração MBR', StoreMBR, 0, StoreMBR.Size, skDemo)
  else if SameText(Path, DEMO_GPT) then
    Result := TDemoDevice.Create(DEMO_GPT, 'Demonstração GPT', StoreGPT, 0, StoreGPT.Size, skDemo)
  else if SameText(Path, DEMO_VOL) then
    Result := TDemoDevice.Create(DEMO_VOL, 'Demonstração volume', StoreMBR, DEMO_NTFS_LBA,
      Int64(DEMO_NTFS_SECTORS) * 512, skVolume)
  else
    raise Exception.CreateFmt('Disco de demonstração desconhecido: %s', [Path]);
end;

{ TDemoDevice }

constructor TDemoDevice.Create(const APath, AName: string; AStore: TDemoStore;
  AShift, ASize: Int64; AKind: TSourceKind);
begin
  inherited Create;
  FPath := APath;
  FName := AName;
  FStore := AStore;
  FShift := AShift;
  FSize := ASize;
  FKind := AKind;
  FSectorSize := AStore.SectorSize;
  FPhysicalSectorSize := AStore.SectorSize;
end;

function TDemoDevice.ReadSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean;
var
  I: Integer;
  P: PByte;
begin
  if Count = 0 then Exit(True);
  if (LBA < 0) or (LBA >= SectorCount) then Exit(False);
  P := Buf;
  Result := True;
  for I := 0 to Count - 1 do
  begin
    if LBA + I >= SectorCount then
      FillChar(P^, FSectorSize, 0)
    else if FStore.IsBad(LBA + I + FShift) then
    begin
      FillChar(P^, FSectorSize, 0);
      Result := False;     // como um disco real: o bloco inteiro falha
    end
    else
      FStore.ReadSector(LBA + I + FShift, P);
    Inc(P, FSectorSize);
  end;
end;

function TDemoDevice.OpenWrite(out ErrorMsg: string): Boolean;
begin
  ErrorMsg := '';
  FWriteOpen := True;
  Result := True;
end;

procedure TDemoDevice.CloseWrite;
begin
  FWriteOpen := False;
end;

function TDemoDevice.WriteOpened: Boolean;
begin
  Result := FWriteOpen;
end;

function TDemoDevice.WriteSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean;
var
  I: Integer;
  P: PByte;
begin
  if Count = 0 then Exit(True);
  if not FWriteOpen or (LBA < 0) or (LBA + Count > SectorCount) then Exit(False);
  P := Buf;
  for I := 0 to Count - 1 do
  begin
    if FStore.IsBad(LBA + I + FShift) then Exit(False);
    FStore.WriteSector(LBA + I + FShift, P);
    Inc(P, FSectorSize);
  end;
  Result := True;
end;

finalization
  ResetDemoDisks;

end.
