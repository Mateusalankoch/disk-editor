unit Volumes;

{ Reconhecimento de volumes (boot sector NTFS, FAT32, exFAT) e leitura da
  tabela de partições (MBR com partições lógicas, ou GPT). Usado pela
  navegação (menu Navegar, Ir para cluster) e pelo contexto dos templates.
  Toda leitura passa por TReadFunc, então inclui alterações pendentes. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, Math, UI.Contracts, Templates.Core;

{ Reconhece o boot sector em Boot (lido em Base). }
function DetectVolume(const Boot: TBytes; Base: Int64; out V: TVolumeInfo): Boolean;

{ Partições da tabela no início do disco. Scheme: 'MBR', 'GPT' ou 'RAW'. }
function ListPartitions(Read: TReadFunc; DiskSize: Int64; SectorSize: Cardinal;
  out Scheme: string): TArray<TPartitionInfo>;

function FsKindName(K: TFsKind): string;

implementation

function FsKindName(K: TFsKind): string;
begin
  case K of
    fsNTFS: Result := 'NTFS';
    fsFAT32: Result := 'FAT32';
    fsExFAT: Result := 'exFAT';
  else
    Result := '';
  end;
end;

function Sig(const B: TBytes; P: Integer; const S: AnsiString): Boolean;
var
  K: Integer;
begin
  for K := 1 to Length(S) do
    if U8(B, P + K - 1) <> Ord(S[K]) then Exit(False);
  Result := True;
end;

function DetectVolume(const Boot: TBytes; Base: Int64; out V: TVolumeInfo): Boolean;
var
  BPS, SPC, Reserved, FATs, Clu: Int64;
  SPF, RootClu, TotSec: Int64;
  RecSz: ShortInt;
  BpsShift, SpcShift: Integer;
  DataStart: Int64;
begin
  V := EmptyVolume;
  Result := False;
  if Length(Boot) < 512 then Exit;

  if Sig(Boot, 3, 'NTFS    ') then
  begin
    BPS := U16(Boot, 11);
    SPC := U8(Boot, 13);
    if SPC > $80 then SPC := Int64(1) shl (256 - SPC);   // clusters grandes
    if not IsPow2(BPS) or (BPS < 256) or (BPS > 4096) or not IsPow2(SPC) then Exit;
    Clu := BPS * SPC;
    TotSec := U64(Boot, 40);
    if (TotSec <= 0) or (U64(Boot, 48) < 0) then Exit;
    V.Kind := fsNTFS;
    V.Base := Base;
    V.BytesPerSector := BPS;
    V.ClusterSize := Clu;
    V.ClusterBase := Base;
    V.Size := (TotSec + 1) * BPS;   // + cópia do boot sector no último setor
    V.MftOffset := Base + U64(Boot, 48) * Clu;
    V.MftMirrOffset := Base + U64(Boot, 56) * Clu;
    RecSz := I8(Boot, 64);
    if RecSz < 0 then
      V.MftRecordSize := 1 shl (-RecSz)
    else
      V.MftRecordSize := RecSz * Clu;
    if (V.MftRecordSize < 256) or (V.MftRecordSize > 65536) then
      V.MftRecordSize := 1024;
    V.BackupBootOffset := Base + TotSec * BPS;
    Exit(True);
  end;

  if Sig(Boot, 3, 'EXFAT   ') then
  begin
    BpsShift := U8(Boot, 108);
    SpcShift := U8(Boot, 109);
    if (BpsShift < 9) or (BpsShift > 12) or (BpsShift + SpcShift > 25) then Exit;
    BPS := Int64(1) shl BpsShift;
    Clu := BPS shl SpcShift;
    V.Kind := fsExFAT;
    V.Base := Base;
    V.BytesPerSector := BPS;
    V.ClusterSize := Clu;
    V.Size := U64(Boot, 72) * BPS;
    V.Fat1Offset := Base + Int64(U32(Boot, 80)) * BPS;
    if U8(Boot, 110) >= 2 then
      V.Fat2Offset := V.Fat1Offset + Int64(U32(Boot, 84)) * BPS;
    DataStart := Base + Int64(U32(Boot, 88)) * BPS;
    V.ClusterBase := DataStart - 2 * Clu;     // o cluster 2 é o primeiro
    RootClu := U32(Boot, 96);
    if RootClu >= 2 then
      V.RootDirOffset := DataStart + (RootClu - 2) * Clu;
    V.BackupBootOffset := Base + 12 * BPS;
    Exit(True);
  end;

  // FAT32: assinatura "FAT32   " ou BPB com FATSz16 = 0 e RootEntCnt = 0
  BPS := U16(Boot, 11);
  SPC := U8(Boot, 13);
  Reserved := U16(Boot, 14);
  FATs := U8(Boot, 16);
  SPF := U32(Boot, 36);
  if (Sig(Boot, 82, 'FAT32   ') or ((U16(Boot, 22) = 0) and (U16(Boot, 17) = 0) and (SPF > 0)))
    and IsPow2(BPS) and (BPS >= 512) and (BPS <= 4096) and IsPow2(SPC) and
    (Reserved > 0) and (FATs > 0) and (FATs <= 4) and (SPF > 0) and
    (U16(Boot, 510) = $AA55) then
  begin
    Clu := BPS * SPC;
    V.Kind := fsFAT32;
    V.Base := Base;
    V.BytesPerSector := BPS;
    V.ClusterSize := Clu;
    V.Size := Int64(U32(Boot, 32)) * BPS;
    V.Fat1Offset := Base + Reserved * BPS;
    if FATs >= 2 then
      V.Fat2Offset := V.Fat1Offset + SPF * BPS;
    DataStart := Base + (Reserved + FATs * SPF) * BPS;
    V.ClusterBase := DataStart - 2 * Clu;
    RootClu := U32(Boot, 44);
    if RootClu >= 2 then
      V.RootDirOffset := DataStart + (RootClu - 2) * Clu;
    if (U16(Boot, 48) > 0) and (U16(Boot, 48) < Reserved) then
      V.FsInfoOffset := Base + Int64(U16(Boot, 48)) * BPS;
    if (U16(Boot, 50) > 0) and (U16(Boot, 50) < Reserved) then
      V.BackupBootOffset := Base + Int64(U16(Boot, 50)) * BPS;
    Exit(True);
  end;
end;

{ ---- partições ---- }

procedure AddPart(var Parts: TArray<TPartitionInfo>; const P: TPartitionInfo);
begin
  SetLength(Parts, Length(Parts) + 1);
  Parts[High(Parts)] := P;
end;

function ReadGpt(Read: TReadFunc; DiskSize: Int64; SS: Cardinal; HeaderLBA: Int64;
  out Parts: TArray<TPartitionInfo>): Boolean;
var
  H, E: TBytes;
  HdrSize, Count, EntSize, I: Integer;
  EntLBA, First, Last: Int64;
  Crc: Cardinal;
  P: TPartitionInfo;
  TypeG: string;
begin
  Parts := nil;
  Result := False;
  if not Read(HeaderLBA * SS, SS, H) or (Length(H) < 92) or
    not Sig(H, 0, 'EFI PART') then Exit;
  HdrSize := U32(H, 12);
  if (HdrSize < 92) or (HdrSize > Length(H)) then Exit;
  // CRC do cabeçalho, com o próprio campo zerado
  Crc := U32(H, 16);
  H[16] := 0; H[17] := 0; H[18] := 0; H[19] := 0;
  if CRC32(H, 0, HdrSize) <> Crc then Exit;
  EntLBA := U64(H, 72);
  Count := U32(H, 80);
  EntSize := U32(H, 84);
  if (EntSize < 128) or (EntSize > 4096) or (Count <= 0) or (Count > 4096) or
    (Int64(Count) * EntSize > 4 * 1024 * 1024) then Exit;
  if (DiskSize > 0) and ((EntLBA <= 0) or (EntLBA * SS >= DiskSize)) then Exit;
  if not Read(EntLBA * SS, Count * EntSize, E) or (Length(E) < Count * EntSize) then Exit;
  for I := 0 to Count - 1 do
  begin
    if IsZero(E, I * EntSize, 16) then Continue;
    First := U64(E, I * EntSize + 32);
    Last := U64(E, I * EntSize + 40);
    if (First <= 0) or (Last < First) then Continue;
    P := Default(TPartitionInfo);
    P.Number := I + 1;
    P.Start := First * SS;
    P.Length := (Last - First + 1) * SS;
    TypeG := GuidStr(E, I * EntSize);
    P.TypeText := GptTypeName(TypeG);
    P.Name := Utf16Str(E, I * EntSize + 56, 36);
    P.EntryOffset := EntLBA * SS + Int64(I) * EntSize;
    AddPart(Parts, P);
  end;
  Result := True;
end;

function ListPartitions(Read: TReadFunc; DiskSize: Int64; SectorSize: Cardinal;
  out Scheme: string): TArray<TPartitionInfo>;
var
  MBR, EBR: TBytes;
  I, N, Guard: Integer;
  Typ: Byte;
  Start, Count, ExtStart, Cur: Int64;
  P: TPartitionInfo;
  IsGpt: Boolean;
  SS: Int64;
begin
  Result := nil;
  Scheme := 'RAW';
  SS := SectorSize;
  if (SS = 0) or not Assigned(Read) then Exit;
  if not Read(0, 512, MBR) or (Length(MBR) < 512) or (U16(MBR, 510) <> $AA55) then Exit;
  // um volume sem tabela também termina em 55 AA: não é MBR
  if Sig(MBR, 3, 'NTFS    ') or Sig(MBR, 3, 'EXFAT   ') or Sig(MBR, 82, 'FAT32   ') then Exit;

  IsGpt := False;
  for I := 0 to 3 do
    if U8(MBR, 446 + I * 16 + 4) = $EE then IsGpt := True;
  if IsGpt then
  begin
    Scheme := 'GPT';
    if ReadGpt(Read, DiskSize, SS, 1, Result) then Exit;
    // cabeçalho principal corrompido: tenta o de backup (último LBA)
    if (DiskSize > 0) and ReadGpt(Read, DiskSize, SS, DiskSize div SS - 1, Result) then Exit;
    Result := nil;
    Exit;
  end;

  Scheme := 'MBR';
  ExtStart := -1;
  for I := 0 to 3 do
  begin
    Typ := U8(MBR, 446 + I * 16 + 4);
    Start := U32(MBR, 446 + I * 16 + 8);
    Count := U32(MBR, 446 + I * 16 + 12);
    if (Typ = 0) or (Count = 0) then Continue;
    if Typ in [$05, $0F, $85] then
    begin
      ExtStart := Start;
      Continue;
    end;
    P := Default(TPartitionInfo);
    P.Number := I + 1;
    P.Start := Start * SS;
    P.Length := Count * SS;
    P.TypeText := Format('%s (%s)', [MbrTypeName(Typ), HexByte(Typ)]);
    P.EntryOffset := 446 + I * 16;
    AddPart(Result, P);
  end;

  // partições lógicas: cadeia de EBRs dentro da estendida
  if ExtStart > 0 then
  begin
    N := 5;
    Cur := ExtStart;
    Guard := 0;
    while (Cur > 0) and (Guard < 128) do
    begin
      Inc(Guard);
      if (DiskSize > 0) and (Cur * SS >= DiskSize) then Break;
      if not Read(Cur * SS, 512, EBR) or (Length(EBR) < 512) or (U16(EBR, 510) <> $AA55) then Break;
      Typ := U8(EBR, 446 + 4);
      Start := U32(EBR, 446 + 8);
      Count := U32(EBR, 446 + 12);
      if (Typ <> 0) and (Count > 0) then
      begin
        P := Default(TPartitionInfo);
        P.Number := N;
        P.Start := (Cur + Start) * SS;       // relativo a este EBR
        P.Length := Count * SS;
        P.TypeText := Format('%s (%s, lógica)', [MbrTypeName(Typ), HexByte(Typ)]);
        P.EntryOffset := Cur * SS + 446;
        AddPart(Result, P);
        Inc(N);
      end;
      // próximo EBR: relativo ao início da estendida
      if U32(EBR, 462 + 8) = 0 then Break;
      Cur := ExtStart + U32(EBR, 462 + 8);
    end;
  end;
end;

end.
