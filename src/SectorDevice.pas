unit SectorDevice;

{ Base das origens de setores (disco físico, volume, arquivo-imagem,
  disco de demonstração). Trabalha sempre em setores inteiros; quem
  converte para bytes é o SectorCache. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, UI.Contracts;

type
  TSectorDevice = class
  protected
    FPath: string;
    FName: string;
    FKind: TSourceKind;
    FSize: Int64;
    FSectorSize: Cardinal;
    FPhysicalSectorSize: Cardinal;
    FReadOnly: Boolean;
  public
    { Lê Count setores a partir de LBA em Buf (alinhado, Count*SectorSize
      bytes). Setores além do fim voltam zerados. False = erro de leitura. }
    function ReadSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean; virtual; abstract;

    { Escrita: abre o handle de escrita (só ao ativar a edição). }
    function OpenWrite(out ErrorMsg: string): Boolean; virtual; abstract;
    procedure CloseWrite; virtual; abstract;
    function WriteOpened: Boolean; virtual; abstract;
    function WriteSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean; virtual; abstract;
    function Flush: Boolean; virtual;
    { Releitura para conferir a gravação (sem passar por cache). }
    function VerifyRead(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean; virtual;
    { Antes de gravar: trava os volumes afetados. }
    function PrepareWrite(const LBAs: TArray<Int64>; Confirm: TConfirmFunc;
      out ErrorMsg: string): Boolean; virtual;
    { Depois de gravar (com ou sem sucesso): destrava. }
    procedure FinishWrite(const LBAs: TArray<Int64>); virtual;

    function SectorCount: Int64;
    property Path: string read FPath;
    property Name: string read FName;
    property Kind: TSourceKind read FKind;
    property Size: Int64 read FSize;
    property SectorSize: Cardinal read FSectorSize;
    property PhysicalSectorSize: Cardinal read FPhysicalSectorSize;
    property ReadOnly: Boolean read FReadOnly;
  end;

implementation

function TSectorDevice.Flush: Boolean;
begin
  Result := True;
end;

function TSectorDevice.VerifyRead(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean;
begin
  Result := ReadSectors(LBA, Count, Buf);
end;

function TSectorDevice.PrepareWrite(const LBAs: TArray<Int64>; Confirm: TConfirmFunc;
  out ErrorMsg: string): Boolean;
begin
  ErrorMsg := '';
  Result := True;
end;

procedure TSectorDevice.FinishWrite(const LBAs: TArray<Int64>);
begin
end;

function TSectorDevice.SectorCount: Int64;
begin
  if FSectorSize = 0 then
    Result := 0
  else
    Result := (FSize + FSectorSize - 1) div FSectorSize;
end;

end.
