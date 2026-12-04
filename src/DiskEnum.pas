unit DiskEnum;

{ Detecção de discos para a tela inicial: discos físicos (PhysicalDrive0 a
  31, inclusive leitor de cartão sem mídia), volumes com letra e os discos
  de demonstração. Usa só consultas com acesso 0, que funcionam sem
  administrador (modelo, barramento, tamanho, setor, esquema e volumes);
  abrir para ler é que exige administrador. A tela chama de novo sozinha
  quando o Windows avisa que um dispositivo foi conectado ou removido. }

{$mode delphi}{$H+}

interface

uses
  Windows, SysUtils, UI.Contracts;

function ListAllDisks(IncludeDemo: Boolean = True): TArray<TDiskInfo>;

{ Resultado da detecção em texto: "2 discos físicos, 3 volumes, 1 leitor
  sem mídia e 3 discos de demonstração". }
function ScanSummary(const Disks: TArray<TDiskInfo>): string;

implementation

uses
  DiskApi, DemoDisk;

function Plural(N: Integer; const One, Many: string): string;
begin
  if N = 1 then
    Result := '1 ' + One
  else
    Result := IntToStr(N) + ' ' + Many;
end;

function ScanSummary(const Disks: TArray<TDiskInfo>): string;
var
  I, NDisk, NVol, NEmpty, NDemo: Integer;
  Parts: array of string;

  procedure Add(const S: string);
  begin
    SetLength(Parts, Length(Parts) + 1);
    Parts[High(Parts)] := S;
  end;

begin
  NDisk := 0; NVol := 0; NEmpty := 0; NDemo := 0;
  for I := 0 to High(Disks) do
    if Disks[I].NoMedia then Inc(NEmpty)
    else
      case Disks[I].Kind of
        skDisk: Inc(NDisk);
        skVolume: Inc(NVol);
        skDemo: Inc(NDemo);
      end;
  Parts := nil;
  Add(Plural(NDisk, 'disco físico', 'discos físicos'));
  Add(Plural(NVol, 'volume', 'volumes'));
  if NEmpty > 0 then
    Add(Plural(NEmpty, 'leitor sem mídia', 'leitores sem mídia'));
  if NDemo > 0 then
    Add(Plural(NDemo, 'disco de demonstração', 'discos de demonstração'));
  Result := Parts[0];
  for I := 1 to High(Parts) do
    if I = High(Parts) then
      Result := Result + ' e ' + Parts[I]
    else
      Result := Result + ', ' + Parts[I];
end;

procedure AddInfo(var L: TArray<TDiskInfo>; const D: TDiskInfo);
begin
  SetLength(L, Length(L) + 1);
  L[High(L)] := D;
end;

function ModelText(H: THandle; N: Integer): string;
var
  Desc: TDeviceDescriptor;
  Bus: string;
begin
  Result := '';
  if QueryDescriptor(H, Desc) then
  begin
    Result := Trim(Desc.Vendor + ' ' + Desc.Product);
    Bus := BusTypeName(Desc.BusType);
    if Bus <> '' then Result := Result + ' (' + Bus + ')';
  end;
  if Result = '' then Result := 'Disco ' + IntToStr(N);
end;

{ Leitor de cartão ou unidade removível conectada, mas sem mídia: o
  Windows cria o PhysicalDriveN e a consulta de geometria falha. }
function IsEmptyRemovable(H: THandle): Boolean;
var
  Desc: TDeviceDescriptor;
begin
  Result := QueryDescriptor(H, Desc) and (Desc.Removable or
    (Desc.BusType = BUS_USB) or (Desc.BusType = BUS_SD) or (Desc.BusType = BUS_MMC));
end;

function ListAllDisks(IncludeDemo: Boolean): TArray<TDiskInfo>;
var
  Vols: TArray<TVolumeEntry>;
  WinLetter, Parts: string;
  I, J, V, Style: Integer;
  H: THandle;
  D: TDiskInfo;
  Size, VolSize: Int64;
  BPS, Logical, Physical: Cardinal;
  Demo: TArray<TDiskInfo>;
  BytesPerSec, SecPerClu, FreeClu, TotalClu: DWORD;
begin
  Result := nil;
  Vols := EnumVolumes;
  WinLetter := WindowsVolumeLetter;

  for I := 0 to 31 do
  begin
    H := OpenDevice(Format('\\.\PhysicalDrive%d', [I]), 0);
    if H = INVALID_HANDLE_VALUE then Continue;
    try
      D := Default(TDiskInfo);
      D.Kind := skDisk;
      D.Path := Format('\\.\PhysicalDrive%d', [I]);
      if not QueryDiskGeometry(H, Size, BPS) or (Size <= 0) then
      begin
        if IsEmptyRemovable(H) then
        begin
          D.Model := ModelText(H, I);
          D.NoMedia := True;
          D.Partitions := 'sem mídia (insira o cartão e clique em Detectar discos)';
          AddInfo(Result, D);
        end;
        Continue;
      end;
      D.Size := Size;
      if BPS = 0 then BPS := 512;
      D.SectorSize := BPS;
      D.Model := ModelText(H, I);
      if QueryAlignment(H, Logical, Physical) and (Physical <> BPS) then
        D.Model := D.Model + Format(', setor físico %d', [Physical]);
      if QueryPartitionStyle(H, Style) then
        case Style of
          0: D.Scheme := 'MBR';
          1: D.Scheme := 'GPT';
        else
          D.Scheme := 'RAW';
        end;
      // volumes deste disco
      Parts := '';
      for V := 0 to High(Vols) do
        for J := 0 to High(Vols[V].Extents) do
          if Integer(Vols[V].Extents[J].DiskNumber) = I then
          begin
            if Parts <> '' then Parts := Parts + ', ';
            if Vols[V].Letter <> '' then
              Parts := Parts + Vols[V].Letter + ' ';
            if Vols[V].FileSystem <> '' then
              Parts := Parts + Vols[V].FileSystem + ' '
            else
              Parts := Parts + 'sem letra ';
            Parts := Parts + FormatSize(Vols[V].Extents[J].Length);
            if SameText(Vols[V].Letter, WinLetter) then
              D.IsSystem := True;
          end;
      D.Partitions := Parts;
      AddInfo(Result, D);
    finally
      CloseHandle(H);
    end;
  end;

  // volumes com letra (fixos e removíveis)
  for V := 0 to High(Vols) do
  begin
    if Vols[V].Letter = '' then Continue;
    case GetDriveTypeW(PWideChar(UTF8Decode(Vols[V].Letter + '\'))) of
      DRIVE_FIXED, DRIVE_REMOVABLE: ;
    else
      Continue;
    end;
    D := Default(TDiskInfo);
    D.Kind := skVolume;
    D.Path := '\\.\' + Vols[V].Letter;
    D.Model := 'Volume ' + Vols[V].Letter;
    if Vols[V].VolLabel <> '' then
      D.Model := D.Model + ' "' + Vols[V].VolLabel + '"';
    VolSize := 0;
    for J := 0 to High(Vols[V].Extents) do
      Inc(VolSize, Vols[V].Extents[J].Length);
    D.Size := VolSize;
    D.SectorSize := 512;
    if GetDiskFreeSpaceW(PWideChar(UTF8Decode(Vols[V].Letter + '\')), SecPerClu, BytesPerSec,
      FreeClu, TotalClu) and (BytesPerSec > 0) then
      D.SectorSize := BytesPerSec;
    D.Scheme := 'volume';
    D.Partitions := Vols[V].FileSystem;
    D.IsSystem := SameText(Vols[V].Letter, WinLetter);
    AddInfo(Result, D);
  end;

  if IncludeDemo then
  begin
    Demo := DemoDisks;
    for I := 0 to High(Demo) do
      AddInfo(Result, Demo[I]);
  end;
end;

end.
