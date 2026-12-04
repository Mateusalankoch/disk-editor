unit Templates.Core;

{ Motor dos templates: base comum, leitura segura de campos (nunca lê fora
  do buffer), formatação (GUID, FILETIME, UTF-16, tamanhos), CRC32 e nomes
  de tipos de partição. Regra: nunca confiar nos campos; valor absurdo vira
  "inválido" em vermelho, nunca exceção. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, DateUtils, UI.Contracts;

type
  TBaseTemplate = class(TInterfacedObject, ITemplate)
  protected
    FName: string;
    FSize: Integer;
    { Cria a raiz; False (raiz já marcada inválida) se faltam bytes. }
    function NewRoot(const Data: TBytes; out Root: TTemplateNode): Boolean;
  public
    constructor Create(const AName: string; ASize: Integer);
    function Name: string;
    function Size: Integer;
    function Parse(const Data: TBytes; BaseOffset: Int64;
      const Ctx: TTemplateContext): TTemplateNode; virtual; abstract;
  end;

function U8(const D: TBytes; P: Integer): Byte;
function U16(const D: TBytes; P: Integer): Word;
function U32(const D: TBytes; P: Integer): Cardinal;
function U64(const D: TBytes; P: Integer): Int64;
function I8(const D: TBytes; P: Integer): ShortInt;
function I16(const D: TBytes; P: Integer): SmallInt;
function I32(const D: TBytes; P: Integer): Integer;

function HexByte(B: Byte): string;
function Hex16(V: Word): string;
function Hex32(V: Cardinal): string;
function Hex64(V: Int64): string;
function HexBytes(const D: TBytes; P, N: Integer): string;
{ Texto ASCII (caracteres não imprimíveis viram '.'). }
function AsciiStr(const D: TBytes; P, N: Integer): string;
{ UTF-16LE com Chars caracteres; para no primeiro #0. Retorna UTF-8. }
function Utf16Str(const D: TBytes; P, Chars: Integer): string;
{ GUID no formato do Windows (três primeiros grupos little-endian). }
function GuidStr(const D: TBytes; P: Integer): string;
function IsZero(const D: TBytes; P, N: Integer): Boolean;
function FileTimeStr(V: Int64): string;
function SizeText(Bytes: Int64): string;
function CRC32(const D: TBytes; P, N: Integer): Cardinal;
function IsPow2(V: Int64): Boolean;
{ 2^N com N limitado a 0..62 (campos corrompidos não estouram). }
function Pow2(N: Integer): Int64;

function MbrTypeName(T: Byte): string;
function GptTypeName(const Guid: string): string;

{ Marca o nó em vermelho e explica o motivo. }
procedure MarkInvalid(N: TTemplateNode; const Why: string = '');

implementation

{ TBaseTemplate }

constructor TBaseTemplate.Create(const AName: string; ASize: Integer);
begin
  inherited Create;
  FName := AName;
  FSize := ASize;
end;

function TBaseTemplate.Name: string;
begin
  Result := FName;
end;

function TBaseTemplate.Size: Integer;
begin
  Result := FSize;
end;

function TBaseTemplate.NewRoot(const Data: TBytes; out Root: TTemplateNode): Boolean;
begin
  Root := TTemplateNode.Create(FName, 0, FSize, '');
  Result := Length(Data) >= FSize;
  if not Result then
  begin
    Root.ValueText := Format('dados insuficientes (%d de %d bytes)', [Length(Data), FSize]);
    Root.Invalid := True;
  end;
end;

{ leitura segura }

function U8(const D: TBytes; P: Integer): Byte;
begin
  if (P >= 0) and (P < Length(D)) then Result := D[P] else Result := 0;
end;

function U16(const D: TBytes; P: Integer): Word;
begin
  Result := U8(D, P) or (Word(U8(D, P + 1)) shl 8);
end;

function U32(const D: TBytes; P: Integer): Cardinal;
begin
  Result := Cardinal(U16(D, P)) or (Cardinal(U16(D, P + 2)) shl 16);
end;

function U64(const D: TBytes; P: Integer): Int64;
begin
  Result := Int64(U32(D, P)) or (Int64(U32(D, P + 4)) shl 32);
end;

function I8(const D: TBytes; P: Integer): ShortInt;
begin
  Result := ShortInt(U8(D, P));
end;

function I16(const D: TBytes; P: Integer): SmallInt;
begin
  Result := SmallInt(U16(D, P));
end;

function I32(const D: TBytes; P: Integer): Integer;
begin
  Result := Integer(U32(D, P));
end;

{ formatação }

function HexByte(B: Byte): string;
begin
  Result := '0x' + IntToHex(B, 2);
end;

function Hex16(V: Word): string;
begin
  Result := '0x' + IntToHex(V, 4);
end;

function Hex32(V: Cardinal): string;
begin
  Result := '0x' + IntToHex(V, 8);
end;

function Hex64(V: Int64): string;
begin
  Result := '0x' + IntToHex(V, 16);
end;

function HexBytes(const D: TBytes; P, N: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to N - 1 do
  begin
    if I > 0 then Result := Result + ' ';
    Result := Result + IntToHex(U8(D, P + I), 2);
  end;
end;

function AsciiStr(const D: TBytes; P, N: Integer): string;
var
  I: Integer;
  B: Byte;
begin
  Result := '';
  for I := 0 to N - 1 do
  begin
    B := U8(D, P + I);
    if (B >= 32) and (B < 127) then
      Result := Result + Chr(B)
    else
      Result := Result + '.';
  end;
end;

function Utf16Str(const D: TBytes; P, Chars: Integer): string;
var
  W: UnicodeString;
  I: Integer;
  C: Word;
begin
  W := '';
  for I := 0 to Chars - 1 do
  begin
    if P + I * 2 + 1 >= Length(D) then Break;
    C := U16(D, P + I * 2);
    if C = 0 then Break;
    if C < 32 then C := Ord('?');
    W := W + WideChar(C);
  end;
  Result := UTF8Encode(W);
end;

function GuidStr(const D: TBytes; P: Integer): string;
begin
  Result := IntToHex(U32(D, P), 8) + '-' + IntToHex(U16(D, P + 4), 4) + '-' +
    IntToHex(U16(D, P + 6), 4) + '-' +
    IntToHex(U8(D, P + 8), 2) + IntToHex(U8(D, P + 9), 2) + '-' +
    IntToHex(U8(D, P + 10), 2) + IntToHex(U8(D, P + 11), 2) +
    IntToHex(U8(D, P + 12), 2) + IntToHex(U8(D, P + 13), 2) +
    IntToHex(U8(D, P + 14), 2) + IntToHex(U8(D, P + 15), 2);
end;

function IsZero(const D: TBytes; P, N: Integer): Boolean;
var
  I: Integer;
begin
  for I := 0 to N - 1 do
    if U8(D, P + I) <> 0 then Exit(False);
  Result := True;
end;

function FileTimeStr(V: Int64): string;
const
  // intervalos de 100 ns entre 1601-01-01 e 1899-12-30 (TDateTime 0)
  EPOCH_DIFF = Int64(94353120000000000);
  TICKS_PER_DAY = Int64(864000000000);
var
  DT: TDateTime;
begin
  if V = 0 then Exit('0');
  if (V < 0) or (V > Int64(2650467743999999999)) then   // além do ano 9999
    Exit(Hex64(V) + ' (inválido)');
  DT := (V - EPOCH_DIFF) / TICKS_PER_DAY;
  Result := FormatDateTime('dd/mm/yyyy hh:nn:ss', DT) + ' UTC';
end;

function SizeText(Bytes: Int64): string;
begin
  Result := FormatSize(Bytes);
end;

var
  CrcTable: array[0..255] of Cardinal;

procedure InitCrc;
var
  I, K: Integer;
  C: Cardinal;
begin
  for I := 0 to 255 do
  begin
    C := I;
    for K := 0 to 7 do
      if (C and 1) <> 0 then
        C := $EDB88320 xor (C shr 1)
      else
        C := C shr 1;
    CrcTable[I] := C;
  end;
end;

function CRC32(const D: TBytes; P, N: Integer): Cardinal;
var
  I: Integer;
begin
  Result := $FFFFFFFF;
  for I := P to P + N - 1 do
    Result := CrcTable[(Result xor U8(D, I)) and $FF] xor (Result shr 8);
  Result := not Result;
end;

function IsPow2(V: Int64): Boolean;
begin
  Result := (V > 0) and ((V and (V - 1)) = 0);
end;

function Pow2(N: Integer): Int64;
begin
  if N < 0 then N := 0;
  if N > 62 then N := 62;
  Result := Int64(1) shl N;
end;

function MbrTypeName(T: Byte): string;
begin
  case T of
    $00: Result := 'vazia';
    $01: Result := 'FAT12';
    $04, $06, $0E: Result := 'FAT16';
    $05, $0F: Result := 'estendida';
    $07: Result := 'NTFS/exFAT';
    $0B, $0C: Result := 'FAT32';
    $11, $14, $16, $1B, $1C, $1E: Result := 'FAT oculta';
    $12: Result := 'diagnóstico/recuperação';
    $17: Result := 'NTFS oculta';
    $27: Result := 'Windows RE';
    $42: Result := 'disco dinâmico (LDM)';
    $82: Result := 'Linux swap';
    $83: Result := 'Linux';
    $85: Result := 'estendida Linux';
    $8E: Result := 'Linux LVM';
    $A5: Result := 'FreeBSD';
    $A8, $AF: Result := 'macOS';
    $EE: Result := 'GPT protetora';
    $EF: Result := 'EFI System';
    $FD: Result := 'Linux RAID';
  else
    Result := 'desconhecido';
  end;
end;

function GptTypeName(const Guid: string): string;
var
  G: string;
begin
  G := UpperCase(Guid);
  if G = '00000000-0000-0000-0000-000000000000' then Result := 'vazia'
  else if G = 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B' then Result := 'EFI System'
  else if G = 'E3C9E316-0B5C-4DB8-817D-F92DF00215AE' then Result := 'Microsoft Reserved'
  else if G = 'EBD0A0A2-B9E5-4433-87C0-68B6B72699C7' then Result := 'Basic Data (Windows)'
  else if G = 'DE94BBA4-06D1-4D40-A16A-BFD50179D6AC' then Result := 'Windows Recovery'
  else if G = '5808C8AA-7E8F-42E0-85D2-E1E90434CFB3' then Result := 'LDM metadata'
  else if G = 'AF9B60A0-1431-4F62-BC68-3311714A69AD' then Result := 'LDM data'
  else if G = 'E75CAF8F-F680-4CEE-AFA3-B001E56EFC2D' then Result := 'Storage Spaces'
  else if G = '0FC63DAF-8483-4772-8E79-3D69D8477DE4' then Result := 'Linux filesystem'
  else if G = '0657FD6D-A4AB-43C4-84E5-0933C84B4F4F' then Result := 'Linux swap'
  else if G = 'E6D6D379-F507-44C2-A23C-238F2A3DF928' then Result := 'Linux LVM'
  else if G = '21686148-6449-6E6F-744E-656564454649' then Result := 'BIOS boot'
  else if G = '48465300-0000-11AA-AA11-00306543ECAC' then Result := 'Apple HFS+'
  else if G = '7C3457EF-0000-11AA-AA11-00306543ECAC' then Result := 'Apple APFS'
  else Result := 'desconhecido';
end;

procedure MarkInvalid(N: TTemplateNode; const Why: string);
begin
  N.Invalid := True;
  if Why <> '' then
  begin
    if N.ValueText <> '' then
      N.ValueText := N.ValueText + ' (inválido: ' + Why + ')'
    else
      N.ValueText := 'inválido: ' + Why;
  end
  else if Pos('inválido', N.ValueText) = 0 then
    N.ValueText := N.ValueText + ' (inválido)';
end;

initialization
  InitCrc;

end.
