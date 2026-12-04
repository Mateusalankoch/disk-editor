unit UI.Contracts;

{ Contratos entre a interface (LCL) e o núcleo.
  A interface só conhece estes tipos; o backend (DiskSource, SectorCache,
  EditBuffer, Templates.*, Navigation, SearchEngine) implementa-os. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, Generics.Collections;

type
  { Leitura de bytes usada por templates e pela navegação (já inclui as
    alterações pendentes do EditBuffer). }
  TReadFunc = function(Off: Int64; Count: Integer; out Data: TBytes): Boolean of object;

  { Pergunta de sim/não feita pelo núcleo à interface (ex.: desmontar volume). }
  TConfirmFunc = function(const Msg: string): Boolean of object;

  { Origem de dados: disco físico, volume ou imagem. Offsets sempre Int64. }
  IDiskSource = interface
    ['{6C1F4C2A-3E7B-4C55-9D7E-1A2B3C4D5E01}']
    function DisplayName: string;
    function Size: Int64;
    function SectorSize: Cardinal;
    function IsReadOnly: Boolean;
    { Lê Count bytes a partir de Offset (o cache cuida do alinhamento).
      Retorna False se a região tem setor ilegível; a tela mostra "??". }
    function ReadBytes(Offset: Int64; Count: Integer; var Buffer: TBytes): Boolean;
  end;

  { Setor alterado: conteúdo original e novo (setor inteiro). }
  TSectorChange = record
    LBA: Int64;
    Before, After: TBytes;
  end;

  { Gravação. Só existe enquanto a edição está ativa (handle de escrita). }
  IWritableSource = interface
    ['{6C1F4C2A-3E7B-4C55-9D7E-1A2B3C4D5E05}']
    { Reabre a origem com acesso de escrita. }
    function BeginEdit(out ErrorMsg: string): Boolean;
    procedure EndEdit;
    function InEdit: Boolean;
    { Trava os volumes afetados, grava setores inteiros, relê e compara,
      destrava. Confirm é chamado se for preciso desmontar um volume. }
    function Commit(const Changes: TArray<TSectorChange>; Confirm: TConfirmFunc;
      out ErrorMsg: string): Boolean;
  end;

  { Alterações ainda não gravadas (só sobrescrita). }
  IEditBuffer = interface
    ['{6C1F4C2A-3E7B-4C55-9D7E-1A2B3C4D5E02}']
    function IsModified(Offset: Int64): Boolean;
    function TryGetByte(Offset: Int64; out Value: Byte): Boolean;
    procedure SetByte(Offset: Int64; Value: Byte);
    { Tudo entre BeginGroup e EndGroup desfaz/refaz num passo só
      (preencher seleção, colar, restaurar backup). }
    procedure BeginGroup;
    procedure EndGroup;
    function CanUndo: Boolean;
    function CanRedo: Boolean;
    procedure Undo;
    procedure Redo;
    function ModifiedCount: Integer;
    { LBAs com pelo menos um byte alterado, em ordem crescente. }
    function ModifiedSectors(SectorSize: Cardinal): TArray<Int64>;
    procedure Clear;
  end;

  TFsKind = (fsUnknown, fsNTFS, fsFAT32, fsExFAT);

  { Volume reconhecido pelo boot sector. Offsets absolutos na origem;
    -1 quando não se aplica. }
  TVolumeInfo = record
    Kind: TFsKind;
    Base: Int64;            // offset do boot sector
    Size: Int64;            // bytes
    BytesPerSector: Cardinal;
    ClusterSize: Int64;
    ClusterBase: Int64;     // offset do cluster 0
    MftOffset: Int64;       // NTFS
    MftMirrOffset: Int64;
    MftRecordSize: Integer;
    Fat1Offset: Int64;      // FAT32 / exFAT
    Fat2Offset: Int64;
    RootDirOffset: Int64;
    FsInfoOffset: Int64;    // FAT32
    BackupBootOffset: Int64;
  end;

  { Partição da tabela MBR (inclusive lógicas) ou GPT. }
  TPartitionInfo = record
    Number: Integer;
    Start: Int64;           // bytes
    Length: Int64;          // bytes
    TypeText: string;
    Name: string;           // nome GPT
    EntryOffset: Int64;     // onde está a entrada na tabela
  end;

  { O que o template sabe além dos próprios bytes. }
  TTemplateContext = record
    SectorSize: Cardinal;
    DiskSize: Int64;        // 0 = desconhecido
    Volume: TVolumeInfo;    // Kind = fsUnknown se nenhum volume reconhecido
    Read: TReadFunc;        // leitura extra (pode ser nil)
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
    { Bytes lidos a partir da posição; também o passo das setas ▲▼. }
    function Size: Integer;
    function Parse(const Data: TBytes; BaseOffset: Int64;
      const Ctx: TTemplateContext): TTemplateNode;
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

  { skImage = imagem de disco (offset = posição dentro do disco da imagem);
    skFile = arquivo comum (a tela mostra onde ele está no disco físico). }
  TSourceKind = (skDisk, skVolume, skImage, skDemo, skFile);

  { Item da tela inicial (lista de discos e volumes). }
  TDiskInfo = record
    Kind: TSourceKind;
    Path: string;        // \\.\PhysicalDrive0, \\.\C:, arquivo, DEMO-MBR
    Model: string;
    Size: Int64;
    SectorSize: Cardinal;
    Scheme: string;      // MBR, GPT, RAW, volume, imagem, arquivo
    Partitions: string;
    IsSystem: Boolean;   // disco/volume do Windows: confirmação extra
    NoMedia: Boolean;    // leitor conectado sem cartão/mídia
  end;

  { Progresso de 0 a 1, chamado pela thread de busca. }
  TProgressProc = procedure(P: Double) of object;

function FormatSize(Bytes: Int64): string;
{ Inteiro com separador de milhar (1.234.567). Usa Double, exato até 2^53;
  não use "X * 1.0": no FPC a constante 1.0 é Single e arredonda. }
function FmtNum(V: Int64): string;
function EmptyVolume: TVolumeInfo;
function DefaultContext(SectorSize: Cardinal = 512): TTemplateContext;

implementation

function FmtNum(V: Int64): string;
var
  D: Double;
begin
  D := V;
  Result := Format('%.0n', [D]);
end;

function EmptyVolume: TVolumeInfo;
begin
  Result := Default(TVolumeInfo);
  Result.Kind := fsUnknown;
  Result.Base := -1;
  Result.ClusterBase := -1;
  Result.MftOffset := -1;
  Result.MftMirrOffset := -1;
  Result.Fat1Offset := -1;
  Result.Fat2Offset := -1;
  Result.RootDirOffset := -1;
  Result.FsInfoOffset := -1;
  Result.BackupBootOffset := -1;
end;

function DefaultContext(SectorSize: Cardinal): TTemplateContext;
begin
  Result := Default(TTemplateContext);
  Result.SectorSize := SectorSize;
  Result.Volume := EmptyVolume;
  Result.Read := nil;
end;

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
