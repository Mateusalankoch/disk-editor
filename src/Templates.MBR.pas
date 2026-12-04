unit Templates.MBR;

{ Master Boot Record (LBA 0, 512 bytes): código de boot, assinatura do
  disco em 440, 4 partições de 16 bytes a partir de 446, 0x55AA em 510.
  Também serve para EBR (partição lógica): mesma estrutura. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, UI.Contracts, Templates.Core;

type
  TMBRTemplate = class(TBaseTemplate)
  public
    constructor Create;
    function Parse(const Data: TBytes; BaseOffset: Int64;
      const Ctx: TTemplateContext): TTemplateNode; override;
  end;

implementation

constructor TMBRTemplate.Create;
begin
  inherited Create('Master Boot Record', 512);
end;

function CHSText(const D: TBytes; P: Integer): string;
var
  Head, Sec, Cyl: Integer;
begin
  Head := U8(D, P);
  Sec := U8(D, P + 1) and $3F;
  Cyl := U8(D, P + 2) or ((U8(D, P + 1) and $C0) shl 2);
  Result := Format('C %d / H %d / S %d', [Cyl, Head, Sec]);
end;

function TMBRTemplate.Parse(const Data: TBytes; BaseOffset: Int64;
  const Ctx: TTemplateContext): TTemplateNode;
var
  I, P: Integer;
  Part, N: TTemplateNode;
  Typ, Boot: Byte;
  StartLBA, Count: Int64;
  SS: Int64;
  Used: Integer;
begin
  if not NewRoot(Data, Result) then Exit;
  SS := Ctx.SectorSize;
  if SS = 0 then SS := 512;
  Result.Add('Bootstrap code', 0, 440, HexBytes(Data, 0, 6) + ' ...');
  Result.Add('Disk signature', 440, 4, Hex32(U32(Data, 440)));
  Result.Add('(reserved)', 444, 2, Hex16(U16(Data, 444)));
  Used := 0;
  for I := 0 to 3 do
  begin
    P := 446 + I * 16;
    Typ := U8(Data, P + 4);
    Boot := U8(Data, P);
    StartLBA := U32(Data, P + 8);
    Count := U32(Data, P + 12);
    Part := Result.Add(Format('Partition %d', [I + 1]), P, 16, '');
    if Typ = 0 then
      Part.ValueText := 'vazia'
    else
    begin
      Inc(Used);
      Part.ValueText := Format('%s, %s, LBA %s', [MbrTypeName(Typ), SizeText(Count * SS),
        FmtNum(StartLBA)]);
    end;
    N := Part.Add('Boot indicator', P, 1, HexByte(Boot));
    if Boot = $80 then N.ValueText := N.ValueText + ' (ativa)'
    else if Boot <> 0 then MarkInvalid(N, 'esperado 0x00 ou 0x80');
    Part.Add('Start CHS', P + 1, 3, CHSText(Data, P + 1));
    N := Part.Add('Partition type', P + 4, 1, Format('%s %s', [HexByte(Typ), MbrTypeName(Typ)]));
    Part.Add('End CHS', P + 5, 3, CHSText(Data, P + 5));
    if (Typ <> 0) and (StartLBA > 0) then
      N := Part.Add('Relative sectors (LBA)', P + 8, 4, FmtNum(StartLBA), StartLBA * SS)
    else
      N := Part.Add('Relative sectors (LBA)', P + 8, 4, FmtNum(StartLBA));
    if (Typ <> 0) and (Ctx.DiskSize > 0) and (StartLBA * SS >= Ctx.DiskSize) then
    begin
      N.LinkTarget := -1;
      MarkInvalid(N, 'além do fim do disco');
    end;
    N := Part.Add('Total sectors', P + 12, 4, Format('%s (%s)', [FmtNum(Count),
      SizeText(Count * SS)]));
    if (Typ <> 0) and (Ctx.DiskSize > 0) and ((StartLBA + Count) * SS > Ctx.DiskSize) and
      (Typ <> $EE) then
      MarkInvalid(N, 'a partição passa do fim do disco');
  end;
  N := Result.Add('Signature', 510, 2, Hex16(U16(Data, 510)));
  if U16(Data, 510) <> $AA55 then
    MarkInvalid(N, 'esperado 0xAA55');
  if Used = 0 then
    Result.ValueText := 'sem partições'
  else
    Result.ValueText := Format('%d partição(ões)', [Used]);
end;

end.
