unit Templates.GPT;

{ GPT Header (LBA 1): "EFI PART" em 0; CRC32 em 16; LBA das entradas em 72;
  quantidade em 80; tamanho em 84; CRC32 das entradas em 88.
  GPT Partition Entry (128 bytes): tipo 0; GUID único 16; primeiro LBA 32;
  último LBA 40; atributos 48; nome UTF-16 em 56. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, UI.Contracts, Templates.Core;

type
  TGPTHeaderTemplate = class(TBaseTemplate)
  public
    constructor Create;
    function Parse(const Data: TBytes; BaseOffset: Int64;
      const Ctx: TTemplateContext): TTemplateNode; override;
  end;

  TGPTEntryTemplate = class(TBaseTemplate)
  public
    constructor Create;
    function Parse(const Data: TBytes; BaseOffset: Int64;
      const Ctx: TTemplateContext): TTemplateNode; override;
  end;

implementation

const
  MAX_ENTRY_BYTES = 4 * 1024 * 1024;

constructor TGPTHeaderTemplate.Create;
begin
  inherited Create('GPT Header', 512);
end;

function LbaNode(Parent: TTemplateNode; const AName: string; P: Integer; const D: TBytes;
  SS: Int64; const Ctx: TTemplateContext): TTemplateNode;
var
  V: Int64;
begin
  V := U64(D, P);
  if (V >= 0) and ((Ctx.DiskSize = 0) or (V * SS < Ctx.DiskSize)) then
    Result := Parent.Add(AName, P, 8, FmtNum(V), V * SS)
  else
  begin
    Result := Parent.Add(AName, P, 8, FmtNum(V));
    MarkInvalid(Result, 'além do fim do disco');
  end;
end;

function TGPTHeaderTemplate.Parse(const Data: TBytes; BaseOffset: Int64;
  const Ctx: TTemplateContext): TTemplateNode;
var
  N, Parts, PN: TTemplateNode;
  Copy: TBytes;
  HdrSize, Count, EntSize, I, Used: Integer;
  Crc, Calc: Cardinal;
  SS, EntLBA, EntAbs, First, Last: Int64;
  Ents: TBytes;
  CanRead: Boolean;
  TypeG, PName: string;
begin
  if not NewRoot(Data, Result) then Exit;
  SS := Ctx.SectorSize;
  if SS = 0 then SS := 512;
  N := Result.Add('Signature', 0, 8, AsciiStr(Data, 0, 8));
  if AsciiStr(Data, 0, 8) <> 'EFI PART' then
  begin
    MarkInvalid(N, 'esperado "EFI PART"');
    Result.ValueText := 'não é um cabeçalho GPT';
  end;
  Result.Add('Revision', 8, 4, Format('%d.%d', [U16(Data, 10), U16(Data, 8)]));
  HdrSize := U32(Data, 12);
  N := Result.Add('Header size', 12, 4, IntToStr(HdrSize));
  if (HdrSize < 92) or (HdrSize > Length(Data)) then
    MarkInvalid(N, 'esperado 92');

  Crc := U32(Data, 16);
  N := Result.Add('Header CRC32', 16, 4, Hex32(Crc));
  if (HdrSize >= 92) and (HdrSize <= Length(Data)) then
  begin
    Copy := System.Copy(Data, 0, HdrSize);
    Copy[16] := 0; Copy[17] := 0; Copy[18] := 0; Copy[19] := 0;
    Calc := CRC32(Copy, 0, HdrSize);
    if Calc = Crc then
      N.ValueText := N.ValueText + ' (confere)'
    else
      MarkInvalid(N, 'calculado ' + Hex32(Calc));
  end;
  Result.Add('(reserved)', 20, 4, Hex32(U32(Data, 20)));
  LbaNode(Result, 'Current LBA', 24, Data, SS, Ctx);
  LbaNode(Result, 'Backup LBA', 32, Data, SS, Ctx);
  Result.Add('First usable LBA', 40, 8, FmtNum(U64(Data, 40)));
  Result.Add('Last usable LBA', 48, 8, FmtNum(U64(Data, 48)));
  Result.Add('Disk GUID', 56, 16, GuidStr(Data, 56));
  LbaNode(Result, 'Partition entries LBA', 72, Data, SS, Ctx);
  Count := U32(Data, 80);
  EntSize := U32(Data, 84);
  EntLBA := U64(Data, 72);
  N := Result.Add('Number of entries', 80, 4, IntToStr(Count));
  if (Count <= 0) or (Count > 4096) then MarkInvalid(N);
  N := Result.Add('Size of entry', 84, 4, IntToStr(EntSize));
  if (EntSize < 128) or (EntSize > 4096) or not IsPow2(EntSize) then MarkInvalid(N, 'esperado 128');
  N := Result.Add('Entries CRC32', 88, 4, Hex32(U32(Data, 88)));

  // tabela de entradas: confere o CRC e lista as partições usadas
  CanRead := Assigned(Ctx.Read) and (Count > 0) and (Count <= 4096) and
    (EntSize >= 128) and (EntSize <= 4096) and (Int64(Count) * EntSize <= MAX_ENTRY_BYTES) and
    (EntLBA > 0) and ((Ctx.DiskSize = 0) or (EntLBA * SS < Ctx.DiskSize));
  if CanRead and Ctx.Read(EntLBA * SS, Count * EntSize, Ents) and
    (Length(Ents) = Count * EntSize) then
  begin
    Calc := CRC32(Ents, 0, Count * EntSize);
    if Calc = U32(Data, 88) then
      N.ValueText := N.ValueText + ' (confere)'
    else
      MarkInvalid(N, 'calculado ' + Hex32(Calc));
    EntAbs := EntLBA * SS;
    Parts := Result.Add('Partições', EntAbs - BaseOffset, 0, '');
    Used := 0;
    for I := 0 to Count - 1 do
    begin
      if IsZero(Ents, I * EntSize, 16) then Continue;
      Inc(Used);
      TypeG := GuidStr(Ents, I * EntSize);
      First := U64(Ents, I * EntSize + 32);
      Last := U64(Ents, I * EntSize + 40);
      PName := Utf16Str(Ents, I * EntSize + 56, 36);
      if PName = '' then PName := GptTypeName(TypeG);
      PN := Parts.Add(Format('Entrada %d', [I + 1]), EntAbs + Int64(I) * EntSize - BaseOffset,
        EntSize, Format('%s, %s, LBA %s', [PName, SizeText((Last - First + 1) * SS),
        FmtNum(First)]));
      if (First > 0) and (Last >= First) and
        ((Ctx.DiskSize = 0) or (First * SS < Ctx.DiskSize)) then
        PN.LinkTarget := First * SS
      else
        MarkInvalid(PN, 'LBAs fora do disco');
    end;
    Parts.ValueText := Format('%d em uso', [Used]);
  end
  else if Assigned(Ctx.Read) then
    N.ValueText := N.ValueText + ' (tabela não lida)';

  if not Result.Invalid and (Result.ValueText = '') then
    Result.ValueText := GuidStr(Data, 56);
end;

{ TGPTEntryTemplate }

constructor TGPTEntryTemplate.Create;
begin
  inherited Create('GPT Partition Entry', 128);
end;

function AttrText(A: Int64): string;
begin
  Result := '';
  if (A and 1) <> 0 then Result := Result + 'plataforma requer, ';
  if (A and 2) <> 0 then Result := Result + 'EFI ignora, ';
  if (A and 4) <> 0 then Result := Result + 'boot BIOS legado, ';
  if (A and (Int64(1) shl 60)) <> 0 then Result := Result + 'somente leitura, ';
  if (A and (Int64(1) shl 61)) <> 0 then Result := Result + 'cópia de sombra, ';
  if (A and (Int64(1) shl 62)) <> 0 then Result := Result + 'oculta, ';
  if (A and (Int64(1) shl 63)) <> 0 then Result := Result + 'sem letra de unidade, ';
  if Result <> '' then
    SetLength(Result, Length(Result) - 2)
  else
    Result := 'nenhum';
end;

function TGPTEntryTemplate.Parse(const Data: TBytes; BaseOffset: Int64;
  const Ctx: TTemplateContext): TTemplateNode;
var
  N: TTemplateNode;
  SS, First, Last: Int64;
  TypeG, PName: string;
begin
  if not NewRoot(Data, Result) then Exit;
  SS := Ctx.SectorSize;
  if SS = 0 then SS := 512;
  TypeG := GuidStr(Data, 0);
  Result.Add('Partition type GUID', 0, 16, Format('%s (%s)', [TypeG, GptTypeName(TypeG)]));
  if IsZero(Data, 0, 16) then
  begin
    Result.ValueText := '(entrada vazia)';
    Exit;
  end;
  Result.Add('Unique partition GUID', 16, 16, GuidStr(Data, 16));
  First := U64(Data, 32);
  Last := U64(Data, 40);
  if (First > 0) and ((Ctx.DiskSize = 0) or (First * SS < Ctx.DiskSize)) then
    N := Result.Add('First LBA', 32, 8, FmtNum(First), First * SS)
  else
  begin
    N := Result.Add('First LBA', 32, 8, FmtNum(First));
    MarkInvalid(N, 'fora do disco');
  end;
  N := Result.Add('Last LBA', 40, 8, Format('%s (%s)', [FmtNum(Last),
    SizeText((Last - First + 1) * SS)]));
  if Last < First then
    MarkInvalid(N, 'menor que o primeiro')
  else if (Ctx.DiskSize > 0) and ((Last + 1) * SS > Ctx.DiskSize) then
    MarkInvalid(N, 'além do fim do disco');
  Result.Add('Attributes', 48, 8, Hex64(U64(Data, 48)) + ' ' + AttrText(U64(Data, 48)));
  PName := Utf16Str(Data, 56, 36);
  Result.Add('Partition name', 56, 72, PName);
  if PName = '' then PName := GptTypeName(TypeG);
  Result.ValueText := Format('%s, %s', [PName, SizeText((Last - First + 1) * SS)]);
end;

end.
