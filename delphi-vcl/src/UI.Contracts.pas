unit UI.Contracts;

{ Contratos entre a interface (VCL) e o núcleo.
  A interface só conhece estes tipos; o backend (DiskSource, SectorCache,
  EditBuffer, Templates.*, Navigation) implementa-os. Enquanto o backend
  não existe, UI.Mock fornece implementações falsas para a tela rodar. }

interface

uses
  System.SysUtils, System.Generics.Collections;

type
  { Origem de dados: disco físico, volume ou imagem. A interface lê
    sempre por aqui (na prática, via cache). Offsets sempre Int64. }
  IDiskSource = interface
    ['{6C1F4C2A-3E7B-4C55-9D7E-1A2B3C4D5E01}']
    function DisplayName: string;
    function Size: Int64;
    function SectorSize: Cardinal;
    function IsReadOnly: Boolean;
    { Lê Count bytes a partir de Offset (o cache cuida do alinhamento).
      Retorna False se a região é ilegível; a tela mostra "??". }
    function ReadBytes(Offset: Int64; Count: Integer; var Buffer: TBytes): Boolean;
  end;

  { Alterações ainda não gravadas (só sobrescrita). }
  IEditBuffer = interface
    ['{6C1F4C2A-3E7B-4C55-9D7E-1A2B3C4D5E02}']
    function IsModified(Offset: Int64): Boolean;
    function TryGetByte(Offset: Int64; out Value: Byte): Boolean;
    procedure SetByte(Offset: Int64; Value: Byte);
    function CanUndo: Boolean;
    function CanRedo: Boolean;
    procedure Undo;
    procedure Redo;
    function ModifiedCount: Integer;
    { LBAs com pelo menos um byte alterado, em ordem crescente. }
    function ModifiedSectors(SectorSize: Cardinal): TArray<Int64>;
    procedure Clear;
  end;

  TTemplateNode = class
  public
    Name: string;
    Offset: Int64;       // relativo ao início da estrutura
    Size: Integer;       // bytes que o campo ocupa
    ValueText: string;
    LinkTarget: Int64;   // -1 = sem link; senão offset absoluto
    Invalid: Boolean;    // campo inválido: mostrar em vermelho
    Children: TObjectList<TTemplateNode>;
    constructor Create(const AName: string; AOffset: Int64; ASize: Integer;
      const AValue: string; ALink: Int64 = -1);
    destructor Destroy; override;
    function Add(const AName: string; AOffset: Int64; ASize: Integer;
      const AValue: string; ALink: Int64 = -1): TTemplateNode;
  end;

  ITemplate = interface
    ['{6C1F4C2A-3E7B-4C55-9D7E-1A2B3C4D5E03}']
    function Name: string;
    function Size: Integer;
    function Parse(const Data: TBytes; BaseOffset: Int64): TTemplateNode;
  end;

  { Histórico Voltar/Avançar. }
  INavigation = interface
    ['{6C1F4C2A-3E7B-4C55-9D7E-1A2B3C4D5E04}']
    procedure Push(Offset: Int64);
    function CanBack: Boolean;
    function CanForward: Boolean;
    function Back(Current: Int64): Int64;
    function Forward(Current: Int64): Int64;
  end;

  { Setor alterado: conteúdo original e novo (setor inteiro). }
  TSectorChange = record
    LBA: Int64;
    Before, After: TBytes;
  end;

  { Item da tela inicial (lista de discos e volumes). }
  TDiskInfo = record
    Path: string;        // \\.\PhysicalDrive0, \\.\C:, arquivo
    Model: string;
    Size: Int64;
    SectorSize: Cardinal;
    Scheme: string;      // MBR, GPT, -
    Partitions: string;
    IsSystem: Boolean;   // disco do Windows: confirmação extra
  end;

function FormatSize(Bytes: Int64): string;

implementation

constructor TTemplateNode.Create(const AName: string; AOffset: Int64;
  ASize: Integer; const AValue: string; ALink: Int64);
begin
  inherited Create;
  Name := AName;
  Offset := AOffset;
  Size := ASize;
  ValueText := AValue;
  LinkTarget := ALink;
  Children := TObjectList<TTemplateNode>.Create(True);
end;

destructor TTemplateNode.Destroy;
begin
  Children.Free;
  inherited;
end;

function TTemplateNode.Add(const AName: string; AOffset: Int64; ASize: Integer;
  const AValue: string; ALink: Int64): TTemplateNode;
begin
  Result := TTemplateNode.Create(AName, AOffset, ASize, AValue, ALink);
  Children.Add(Result);
end;

function FormatSize(Bytes: Int64): string;
const
  Units: array[0..4] of string = ('B', 'KB', 'MB', 'GB', 'TB');
var
  V: Double;
  I: Integer;
begin
  V := Bytes;
  I := 0;
  while (V >= 1024) and (I < High(Units)) do
  begin
    V := V / 1024;
    Inc(I);
  end;
  if I = 0 then
    Result := Format('%d B', [Bytes])
  else
    Result := Format('%.1f %s', [V, Units[I]]);
end;

end.
