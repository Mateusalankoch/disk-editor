unit Templates.FAT;

{ FAT32 Boot Sector: setores reservados 14; nº de FATs 16; setores por FAT
  36; cluster raiz 44. exFAT Boot Sector: "EXFAT" em 3; offset da FAT 80;
  heap de clusters 88. Entrada de diretório FAT (32 bytes): nome 8.3,
  atributos, cluster inicial e tamanho; entradas LFN (atributo 0x0F). }

{$mode delphi}{$H+}

interface

uses
  SysUtils, Math, UI.Contracts, Templates.Core;

type
  TFAT32BootTemplate = class(TBaseTemplate)
  public
    constructor Create;
    function Parse(const Data: TBytes; BaseOffset: Int64;
      const Ctx: TTemplateContext): TTemplateNode; override;
  end;

  TExFATBootTemplate = class(TBaseTemplate)
  public
    constructor Create;
    function Parse(const Data: TBytes; BaseOffset: Int64;
      const Ctx: TTemplateContext): TTemplateNode; override;
  end;

  TFATDirEntryTemplate = class(TBaseTemplate)
  public
    constructor Create;
    function Parse(const Data: TBytes; BaseOffset: Int64;
      const Ctx: TTemplateContext): TTemplateNode; override;
  end;

function DosDateTimeStr(Date, Time: Word): string;

implementation

function DosDateTimeStr(Date, Time: Word): string;
var
  Y, M, D, H, N, S: Integer;
begin
  if Date = 0 then Exit('0');
  Y := 1980 + (Date shr 9);
  M := (Date shr 5) and $0F;
  D := Date and $1F;
  H := Time shr 11;
  N := (Time shr 5) and $3F;
  S := (Time and $1F) * 2;
  if (M < 1) or (M > 12) or (D < 1) or (D > 31) or (H > 23) or (N > 59) or (S > 59) then
    Exit(Format('%s %s (inválido)', [Hex16(Date), Hex16(Time)]));
  Result := Format('%.2d/%.2d/%.4d %.2d:%.2d:%.2d', [D, M, Y, H, N, S]);
end;

{ ---- FAT32 boot ---- }

constructor TFAT32BootTemplate.Create;
begin
  inherited Create('FAT32 Boot Sector', 512);
end;

function TFAT32BootTemplate.Parse(const Data: TBytes; BaseOffset: Int64;
  const Ctx: TTemplateContext): TTemplateNode;
var
  N: TTemplateNode;
  BPS, SPC, Reserved, FATs, SPF, TotSec, Clu, DataStart, RootClu: Int64;
  FsInfo, Backup: Integer;
begin
  if not NewRoot(Data, Result) then Exit;
  Result.Add('Jump instruction', 0, 3, HexBytes(Data, 0, 3));
  Result.Add('OEM name', 3, 8, AsciiStr(Data, 3, 8));
  BPS := U16(Data, 11);
  N := Result.Add('Bytes per sector', 11, 2, IntToStr(BPS));
  if not IsPow2(BPS) or (BPS < 512) or (BPS > 4096) then MarkInvalid(N);
  SPC := U8(Data, 13);
  N := Result.Add('Sectors per cluster', 13, 1, IntToStr(SPC));
  if not IsPow2(SPC) then MarkInvalid(N);
  Clu := BPS * SPC;
  Reserved := U16(Data, 14);
  FATs := U8(Data, 16);
  SPF := U32(Data, 36);
  if (Reserved > 0) and (BPS > 0) then
    N := Result.Add('Reserved sectors', 14, 2, Format('%d (FAT1 depois deles)', [Reserved]),
      BaseOffset + Reserved * BPS)
  else
    MarkInvalid(Result.Add('Reserved sectors', 14, 2, IntToStr(Reserved)));
  N := Result.Add('Number of FATs', 16, 1, IntToStr(FATs));
  if (FATs = 0) or (FATs > 4) then MarkInvalid(N);
  N := Result.Add('Root entries (FAT12/16)', 17, 2, IntToStr(U16(Data, 17)));
  if U16(Data, 17) <> 0 then MarkInvalid(N, 'deve ser 0 no FAT32');
  N := Result.Add('Total sectors 16', 19, 2, IntToStr(U16(Data, 19)));
  if U16(Data, 19) <> 0 then MarkInvalid(N, 'deve ser 0 no FAT32');
  Result.Add('Media descriptor', 21, 1, HexByte(U8(Data, 21)));
  N := Result.Add('Sectors per FAT (FAT12/16)', 22, 2, IntToStr(U16(Data, 22)));
  if U16(Data, 22) <> 0 then MarkInvalid(N, 'deve ser 0 no FAT32');
  Result.Add('Sectors per track', 24, 2, IntToStr(U16(Data, 24)));
  Result.Add('Number of heads', 26, 2, IntToStr(U16(Data, 26)));
  Result.Add('Hidden sectors', 28, 4, FmtNum(U32(Data, 28)));
  TotSec := U32(Data, 32);
  N := Result.Add('Total sectors', 32, 4, Format('%s (%s)', [FmtNum(TotSec), SizeText(TotSec * BPS)]));
  if TotSec = 0 then MarkInvalid(N);
  if (SPF > 0) and (FATs >= 2) and (BPS > 0) then
    N := Result.Add('Sectors per FAT', 36, 4, Format('%s (FAT2 depois da FAT1)', [FmtNum(SPF)]),
      BaseOffset + (Reserved + SPF) * BPS)
  else
    N := Result.Add('Sectors per FAT', 36, 4, FmtNum(SPF));
  if SPF = 0 then MarkInvalid(N);
  Result.Add('Extended flags', 40, 2, Hex16(U16(Data, 40)));
  Result.Add('FS version', 42, 2, Format('%d.%d', [U8(Data, 43), U8(Data, 42)]));
  RootClu := U32(Data, 44);
  DataStart := BaseOffset + (Reserved + FATs * SPF) * BPS;
  if (RootClu >= 2) and (Clu > 0) and (SPF > 0) then
    N := Result.Add('Root directory cluster', 44, 4, FmtNum(RootClu),
      DataStart + (RootClu - 2) * Clu)
  else
    MarkInvalid(Result.Add('Root directory cluster', 44, 4, FmtNum(RootClu)), 'deve ser >= 2');
  FsInfo := U16(Data, 48);
  if (FsInfo > 0) and (FsInfo < Reserved) then
    Result.Add('FSInfo sector', 48, 2, IntToStr(FsInfo), BaseOffset + FsInfo * BPS)
  else
    Result.Add('FSInfo sector', 48, 2, IntToStr(FsInfo));
  Backup := U16(Data, 50);
  if (Backup > 0) and (Backup < Reserved) then
    Result.Add('Backup boot sector', 50, 2, IntToStr(Backup), BaseOffset + Backup * BPS)
  else
    Result.Add('Backup boot sector', 50, 2, IntToStr(Backup));
  Result.Add('Drive number', 64, 1, HexByte(U8(Data, 64)));
  N := Result.Add('Extended boot signature', 66, 1, HexByte(U8(Data, 66)));
  if not (U8(Data, 66) in [$28, $29]) then MarkInvalid(N, 'esperado 0x29');
  Result.Add('Volume ID', 67, 4, Hex32(U32(Data, 67)));
  Result.Add('Volume label', 71, 11, AsciiStr(Data, 71, 11));
  N := Result.Add('File system type', 82, 8, AsciiStr(Data, 82, 8));
  if AsciiStr(Data, 82, 8) <> 'FAT32   ' then MarkInvalid(N, 'esperado "FAT32"');
  N := Result.Add('Signature', 510, 2, Hex16(U16(Data, 510)));
  if U16(Data, 510) <> $AA55 then MarkInvalid(N, 'esperado 0xAA55');
  if Clu > 0 then
    Result.ValueText := Format('%s, cluster de %d bytes, rótulo "%s"', [SizeText(TotSec * BPS),
      Clu, Trim(AsciiStr(Data, 71, 11))]);
end;

{ ---- exFAT boot ---- }

constructor TExFATBootTemplate.Create;
begin
  inherited Create('exFAT Boot Sector', 512);
end;

function TExFATBootTemplate.Parse(const Data: TBytes; BaseOffset: Int64;
  const Ctx: TTemplateContext): TTemplateNode;
var
  N: TTemplateNode;
  BpsShift, SpcShift: Integer;
  BPS, Clu, Heap, RootClu: Int64;
begin
  if not NewRoot(Data, Result) then Exit;
  Result.Add('Jump instruction', 0, 3, HexBytes(Data, 0, 3));
  N := Result.Add('File system name', 3, 8, AsciiStr(Data, 3, 8));
  if AsciiStr(Data, 3, 8) <> 'EXFAT   ' then
  begin
    MarkInvalid(N, 'esperado "EXFAT"');
    Result.ValueText := 'não é um boot sector exFAT';
  end;
  N := Result.Add('Must be zero', 11, 53, '');
  if not IsZero(Data, 11, 53) then MarkInvalid(N, 'deve ser zero');
  BpsShift := U8(Data, 108);
  SpcShift := U8(Data, 109);
  BPS := Pow2(BpsShift);
  Clu := BPS * Pow2(SpcShift);
  Result.Add('Partition offset (setores)', 64, 8, FmtNum(U64(Data, 64)));
  Result.Add('Volume length (setores)', 72, 8, Format('%s (%s)', [FmtNum(U64(Data, 72)),
    SizeText(U64(Data, 72) * BPS)]));
  Result.Add('FAT offset', 80, 4, FmtNum(U32(Data, 80)), BaseOffset + Int64(U32(Data, 80)) * BPS);
  Result.Add('FAT length', 84, 4, FmtNum(U32(Data, 84)));
  Heap := BaseOffset + Int64(U32(Data, 88)) * BPS;
  Result.Add('Cluster heap offset', 88, 4, FmtNum(U32(Data, 88)), Heap);
  Result.Add('Cluster count', 92, 4, FmtNum(U32(Data, 92)));
  RootClu := U32(Data, 96);
  if RootClu >= 2 then
    Result.Add('Root directory cluster', 96, 4, FmtNum(RootClu), Heap + (RootClu - 2) * Clu)
  else
    MarkInvalid(Result.Add('Root directory cluster', 96, 4, FmtNum(RootClu)));
  Result.Add('Volume serial number', 100, 4, Hex32(U32(Data, 100)));
  Result.Add('FS revision', 104, 2, Format('%d.%.2d', [U8(Data, 105), U8(Data, 104)]));
  Result.Add('Volume flags', 106, 2, Hex16(U16(Data, 106)));
  N := Result.Add('Bytes per sector shift', 108, 1, Format('%d (%d bytes)', [BpsShift, BPS]));
  if (BpsShift < 9) or (BpsShift > 12) then MarkInvalid(N);
  N := Result.Add('Sectors per cluster shift', 109, 1, Format('%d (cluster de %d bytes)', [SpcShift, Clu]));
  if BpsShift + SpcShift > 25 then MarkInvalid(N);
  N := Result.Add('Number of FATs', 110, 1, IntToStr(U8(Data, 110)));
  if not (U8(Data, 110) in [1, 2]) then MarkInvalid(N);
  Result.Add('Drive select', 111, 1, HexByte(U8(Data, 111)));
  Result.Add('Percent in use', 112, 1, IntToStr(U8(Data, 112)) + '%');
  N := Result.Add('Signature', 510, 2, Hex16(U16(Data, 510)));
  if U16(Data, 510) <> $AA55 then MarkInvalid(N, 'esperado 0xAA55');
  if not Result.Invalid and (Result.ValueText = '') then
    Result.ValueText := Format('%s, cluster de %d bytes', [SizeText(U64(Data, 72) * BPS), Clu]);
end;

{ ---- entrada de diretório FAT ---- }

constructor TFATDirEntryTemplate.Create;
begin
  inherited Create('FAT Directory Entry', 32);
end;

function DirAttrText(A: Byte): string;
begin
  Result := '';
  if (A and $01) <> 0 then Result := Result + 'somente leitura, ';
  if (A and $02) <> 0 then Result := Result + 'oculto, ';
  if (A and $04) <> 0 then Result := Result + 'sistema, ';
  if (A and $08) <> 0 then Result := Result + 'rótulo do volume, ';
  if (A and $10) <> 0 then Result := Result + 'diretório, ';
  if (A and $20) <> 0 then Result := Result + 'arquivo, ';
  if Result <> '' then SetLength(Result, Length(Result) - 2) else Result := 'nenhum';
  Result := HexByte(A) + ' ' + Result;
end;

function TFATDirEntryTemplate.Parse(const Data: TBytes; BaseOffset: Int64;
  const Ctx: TTemplateContext): TTemplateNode;
var
  N: TTemplateNode;
  First: Byte;
  Attr: Byte;
  Name, Ext, Part: string;
  Clu: Int64;
  Vol: TVolumeInfo;
begin
  if not NewRoot(Data, Result) then Exit;
  First := U8(Data, 0);
  Attr := U8(Data, 11);
  if First = 0 then
  begin
    Result.Add('Name', 0, 11, '');
    Result.ValueText := '(fim do diretório)';
    Exit;
  end;

  if (Attr and $3F) = $0F then
  begin
    // entrada de nome longo (LFN): 13 caracteres UTF-16 em três pedaços
    Part := Utf16Str(Data, 1, 5) + Utf16Str(Data, 14, 6) + Utf16Str(Data, 28, 2);
    N := Result.Add('Sequence number', 0, 1, Format('%s (pedaço %d)', [HexByte(First),
      First and $1F]));
    if (First and $40) <> 0 then
      N.ValueText := N.ValueText + ', último';
    Result.Add('Name 1 (chars 1-5)', 1, 10, Utf16Str(Data, 1, 5));
    Result.Add('Attributes', 11, 1, HexByte(Attr) + ' nome longo (LFN)');
    Result.Add('Type', 12, 1, IntToStr(U8(Data, 12)));
    Result.Add('Checksum of 8.3 name', 13, 1, HexByte(U8(Data, 13)));
    Result.Add('Name 2 (chars 6-11)', 14, 12, Utf16Str(Data, 14, 6));
    N := Result.Add('First cluster', 26, 2, IntToStr(U16(Data, 26)));
    if U16(Data, 26) <> 0 then MarkInvalid(N, 'deve ser 0 em LFN');
    Result.Add('Name 3 (chars 12-13)', 28, 4, Utf16Str(Data, 28, 2));
    Result.ValueText := Format('nome longo: "%s"', [Part]);
    Exit;
  end;

  Name := TrimRight(AsciiStr(Data, 0, 8));
  Ext := TrimRight(AsciiStr(Data, 8, 3));
  if First = $E5 then
    Name := '?' + Copy(Name, 2, 8);
  N := Result.Add('Name', 0, 8, Name);
  if First = $E5 then N.ValueText := N.ValueText + ' (apagado: 1º caractere perdido)';
  Result.Add('Extension', 8, 3, Ext);
  Result.Add('Attributes', 11, 1, DirAttrText(Attr));
  Result.Add('Reserved (NT)', 12, 1, HexByte(U8(Data, 12)));
  Result.Add('Created', 13, 5, DosDateTimeStr(U16(Data, 16), U16(Data, 14)));
  Result.Add('Accessed (data)', 18, 2, DosDateTimeStr(U16(Data, 18), 0));
  Result.Add('Modified', 22, 4, DosDateTimeStr(U16(Data, 24), U16(Data, 22)));
  Clu := (Int64(U16(Data, 20)) shl 16) or U16(Data, 26);
  Vol := Ctx.Volume;
  if (Clu >= 2) and (Vol.Kind in [fsFAT32, fsExFAT]) and (Vol.ClusterBase >= 0) then
    Result.Add('First cluster', 20, 8, FmtNum(Clu) + ' (alto em 20, baixo em 26)',
      Vol.ClusterBase + Clu * Vol.ClusterSize)
  else
    Result.Add('First cluster', 20, 8, FmtNum(Clu) + ' (alto em 20, baixo em 26)');
  Result.Add('File size', 28, 4, Format('%s bytes', [FmtNum(U32(Data, 28))]));
  if Ext <> '' then Name := Name + '.' + Ext;
  if (Attr and $08) <> 0 then
    Result.ValueText := Format('rótulo do volume "%s"', [TrimRight(AsciiStr(Data, 0, 11))])
  else if (Attr and $10) <> 0 then
    Result.ValueText := Name + ' [pasta]'
  else
    Result.ValueText := Format('%s, %s bytes', [Name, FmtNum(U32(Data, 28))]);
  if First = $E5 then Result.ValueText := Result.ValueText + ' (apagado)';
end;

end.
