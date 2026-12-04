unit PhysMap;

{ Posição física no disco do que está aberto numa aba.

  Arquivo comum: o sistema de arquivos informa em quais clusters ele está
  (FSCTL_GET_RETRIEVAL_POINTERS: VCN -> LCN). O offset no volume é
  LCN x tamanho do cluster, somado ao início da área de clusters (0 no
  NTFS; no FAT32/exFAT, a área de dados depois das FATs). O offset no disco
  físico soma o início da partição (IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS).

  Volume: offset no disco = início da partição + offset no volume.

  Nada disso exige administrador: as consultas usam handles sem acesso de
  leitura aos dados. Só o fallback do FAT (ler o boot sector) precisa. }

{$mode delphi}{$H+}

interface

uses
  Windows, SysUtils, UI.Contracts;

type
  { Trecho contínuo: Len bytes a partir de Start (offset na origem) estão
    em DiskOff no disco físico. DiskOff = -1: trecho sem setor (esparso). }
  TPhysRun = record
    Start: Int64;
    Len: Int64;
    DiskOff: Int64;
  end;

  { Extent de FSCTL_GET_RETRIEVAL_POINTERS. }
  TClusterExtent = record
    Vcn: Int64;      // primeiro cluster do arquivo no trecho
    Count: Int64;    // clusters
    Lcn: Int64;      // cluster no volume; -1 = esparso/comprimido
  end;

  TPhysKind = (
    pkNone,          // sem posição física (Note explica)
    pkMapped,        // Runs válidos
    pkResident,      // arquivo pequeno: dados dentro do registro da MFT
    pkEmpty);        // arquivo vazio: não ocupa setores

  TPhysMap = record
    Kind: TPhysKind;
    DiskPath: string;          // \\.\PhysicalDrive1 (ou DEMO-MBR)
    VolumeName: string;        // C:, E: ou caminho do volume
    FileSystem: string;        // NTFS, FAT32, exFAT...
    DiskSectorSize: Cardinal;  // setor do disco físico (para o LBA)
    ClusterSize: Int64;
    MftRecord: Int64;          // pkResident: registro da MFT (-1 se não se sabe)
    Note: string;              // pkNone: motivo
    Runs: TArray<TPhysRun>;    // em ordem de Start
    { Offset no disco físico do byte Off da origem; -1 se não há. }
    function ToDisk(Off: Int64): Int64;
    { LBA no disco físico; -1 se não há. }
    function DiskLBA(Off: Int64): Int64;
    { 'PhysicalDrive1' sem o prefixo \\.\ }
    function DiskShortName: string;
  end;

function NoMap(const Why: string = ''): TPhysMap;

{ Um trecho só: Len bytes da origem a partir do offset DiskStart do disco. }
function LinearMap(const DiskPath, VolumeName: string; DiskStart, Len: Int64;
  SectorSize: Cardinal): TPhysMap;

{ Trechos do arquivo em offsets do disco. AreaBase = offset (no volume)
  do LCN 0; VolumeStart = offset do volume no disco. }
function RunsFromExtents(const Ext: array of TClusterExtent; ClusterSize,
  AreaBase, VolumeStart: Int64): TArray<TPhysRun>;

// Volume aberto como \\.\E: (ou pelo caminho \\?\Volume{GUID}).
function MapVolume(const VolumePath: string; VolumeSize: Int64): TPhysMap;

{ Arquivo comum num volume local. }
function MapFile(const FileName: string): TPhysMap;

{ Tamanho do setor lógico do volume onde está o arquivo (512 se não sabe). }
function FileVolumeSectorSize(const FileName: string): Cardinal;

implementation

uses
  Math, DiskApi, Volumes;

const
  FSCTL_GET_RETRIEVAL_POINTERS     = $00090073;
  FSCTL_GET_RETRIEVAL_POINTER_BASE = $00090234;
  FILE_READ_ATTRIBUTES_            = $0080;
  ERROR_HANDLE_EOF_                = 38;
  ERROR_MORE_DATA_                 = 234;

function GetVolumePathNameW(lpszFileName, lpszVolumePathName: PWideChar;
  cchBufferLength: DWORD): BOOL; stdcall; external 'kernel32.dll';
function GetVolumeNameForVolumeMountPointW(lpszVolumeMountPoint,
  lpszVolumeName: PWideChar; cchBufferLength: DWORD): BOOL; stdcall;
  external 'kernel32.dll';

{ TPhysMap }

function TPhysMap.ToDisk(Off: Int64): Int64;
var
  Lo, Hi, Mid: Integer;
begin
  Result := -1;
  if (Kind <> pkMapped) or (Length(Runs) = 0) or (Off < 0) then Exit;
  // último trecho com Start <= Off
  Lo := 0;
  Hi := High(Runs);
  while Lo < Hi do
  begin
    Mid := (Lo + Hi + 1) div 2;
    if Runs[Mid].Start <= Off then Lo := Mid else Hi := Mid - 1;
  end;
  if (Off >= Runs[Lo].Start) and (Off < Runs[Lo].Start + Runs[Lo].Len) and
    (Runs[Lo].DiskOff >= 0) then
    Result := Runs[Lo].DiskOff + (Off - Runs[Lo].Start);
end;

function TPhysMap.DiskLBA(Off: Int64): Int64;
var
  D: Int64;
begin
  D := ToDisk(Off);
  if (D < 0) or (DiskSectorSize = 0) then
    Result := -1
  else
    Result := D div DiskSectorSize;
end;

function TPhysMap.DiskShortName: string;
begin
  Result := StringReplace(DiskPath, '\\.\', '', []);
end;

function NoMap(const Why: string): TPhysMap;
begin
  Result := Default(TPhysMap);
  Result.Kind := pkNone;
  Result.MftRecord := -1;
  Result.DiskSectorSize := 512;
  Result.Note := Why;
end;

function LinearMap(const DiskPath, VolumeName: string; DiskStart, Len: Int64;
  SectorSize: Cardinal): TPhysMap;
begin
  Result := NoMap;
  Result.Kind := pkMapped;
  Result.DiskPath := DiskPath;
  Result.VolumeName := VolumeName;
  if SectorSize > 0 then
    Result.DiskSectorSize := SectorSize;
  SetLength(Result.Runs, 1);
  Result.Runs[0].Start := 0;
  Result.Runs[0].Len := Len;
  Result.Runs[0].DiskOff := DiskStart;
end;

function RunsFromExtents(const Ext: array of TClusterExtent; ClusterSize,
  AreaBase, VolumeStart: Int64): TArray<TPhysRun>;
var
  I, N: Integer;
  R: TPhysRun;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(Ext) do
  begin
    if Ext[I].Count <= 0 then Continue;
    R.Start := Ext[I].Vcn * ClusterSize;
    R.Len := Ext[I].Count * ClusterSize;
    if Ext[I].Lcn < 0 then
      R.DiskOff := -1
    else
      R.DiskOff := VolumeStart + AreaBase + Ext[I].Lcn * ClusterSize;
    // trecho seguido do anterior também no disco: junta
    if (N > 0) and (Result[N - 1].Start + Result[N - 1].Len = R.Start) and
      (((Result[N - 1].DiskOff < 0) and (R.DiskOff < 0)) or
       ((Result[N - 1].DiskOff >= 0) and
        (Result[N - 1].DiskOff + Result[N - 1].Len = R.DiskOff))) then
      Inc(Result[N - 1].Len, R.Len)
    else
    begin
      SetLength(Result, N + 1);
      Result[N] := R;
      Inc(N);
    end;
  end;
end;

{ ---- consultas ao Windows ---- }

function DiskSectorSizeOf(DiskNumber: Cardinal; Default: Cardinal): Cardinal;
var
  H: THandle;
  Size: Int64;
  BPS: Cardinal;
begin
  Result := Default;
  H := OpenDevice(Format('\\.\PhysicalDrive%d', [DiskNumber]), 0);
  if H = INVALID_HANDLE_VALUE then Exit;
  try
    if QueryDiskGeometry(H, Size, BPS) and (BPS > 0) then
      Result := BPS;
  finally
    CloseHandle(H);
  end;
end;

{ Extent único do volume no disco físico. }
function VolumeExtent(const DevicePath: string; out E: TDiskExtent;
  out Why: string): Boolean;
var
  H: THandle;
  Ext: TArray<TDiskExtent>;
begin
  Result := False;
  Why := '';
  H := OpenDevice(DevicePath, 0);
  if H = INVALID_HANDLE_VALUE then
  begin
    Why := 'não foi possível consultar o volume: ' + LastErrorText(GetLastError);
    Exit;
  end;
  try
    if not QueryVolumeExtents(H, Ext) or (Length(Ext) = 0) then
      Why := 'o volume não está num disco físico local (rede, RAM disk ou virtual)'
    else if Length(Ext) > 1 then
      Why := 'o volume ocupa mais de um trecho de disco (volume dinâmico)'
    else
    begin
      E := Ext[0];
      Result := True;
    end;
  finally
    CloseHandle(H);
  end;
end;

function LetterOf(const VolPath: string): string;
begin
  if (Length(VolPath) >= 2) and (VolPath[2] = ':') then
    Result := UpperCase(Copy(VolPath, 1, 2))
  else
    Result := ExcludeTrailingPathDelimiter(VolPath);
end;

function MapVolume(const VolumePath: string; VolumeSize: Int64): TPhysMap;
var
  E: TDiskExtent;
  Why, Name: string;
begin
  if not VolumeExtent(VolumePath, E, Why) then
    Exit(NoMap('Posição no disco indisponível: ' + Why + '.'));
  Name := StringReplace(VolumePath, '\\.\', '', []);
  Result := LinearMap(Format('\\.\PhysicalDrive%d', [E.DiskNumber]), Name,
    E.Start, Max(VolumeSize, E.Length), DiskSectorSizeOf(E.DiskNumber, 512));
end;

{ Início da área de clusters (offset no volume do LCN 0). }
function ClusterAreaBase(const DevicePath, FileSystem: string; out Base: Int64;
  out Why: string): Boolean;
const
  ACCESS: array[0..2] of DWORD = (FILE_READ_ATTRIBUTES_, 0, GENERIC_READ);
var
  H: THandle;
  I: Integer;
  Sectors: Int64;
  BPS: Cardinal;
  Buf: Pointer;
  Got: DWORD;
  Boot: TBytes;
  V: TVolumeInfo;
begin
  Base := 0;
  Why := '';
  // NTFS e ReFS: o LCN 0 é o primeiro setor do volume
  if SameText(FileSystem, 'NTFS') or SameText(FileSystem, 'ReFS') then
    Exit(True);
  // FAT/exFAT: o LCN 0 é o primeiro cluster da área de dados (cluster 2)
  for I := 0 to High(ACCESS) do
  begin
    H := OpenDevice(DevicePath, ACCESS[I]);
    if H = INVALID_HANDLE_VALUE then Continue;
    try
      Sectors := 0;
      if Ioctl(H, FSCTL_GET_RETRIEVAL_POINTER_BASE, nil, 0, @Sectors, SizeOf(Sectors)) and
        QuerySectorSize(H, BPS) then
      begin
        Base := Sectors * BPS;
        Exit(True);
      end;
    finally
      CloseHandle(H);
    end;
  end;
  // último recurso (administrador): ler o boot sector do volume
  Result := False;
  H := OpenDevice(DevicePath, GENERIC_READ);
  if H <> INVALID_HANDLE_VALUE then
  begin
    Buf := AllocAligned(4096);
    try
      Got := 0;
      if ReadFile(H, Buf^, 4096, Got, nil) and (Got >= 512) then
      begin
        SetLength(Boot, 512);
        Move(Buf^, Boot[0], 512);
        if DetectVolume(Boot, 0, V) and (V.Kind in [fsFAT32, fsExFAT]) and
          (V.ClusterBase >= 0) then
        begin
          Base := V.ClusterBase + 2 * V.ClusterSize;
          Result := True;
        end;
      end;
    finally
      FreeAligned(Buf);
      CloseHandle(H);
    end;
  end;
  if not Result then
    Why := Format('o Windows não informou onde começa a área de dados do %s ' +
      '(rode como administrador para ler o boot sector)', [FileSystem]);
end;

function QueryExtents(H: THandle; out Ext: TArray<TClusterExtent>;
  out Code: DWORD): Boolean;
const
  BUF_SIZE = 64 * 1024;
var
  Buf: TBytes;
  StartVcn, Vcn, NextVcn: Int64;
  Ret: DWORD;
  Ok: Boolean;
  N, I, Count: Integer;
  P: Integer;
begin
  Ext := nil;
  Count := 0;
  Code := 0;
  SetLength(Buf, BUF_SIZE);
  StartVcn := 0;
  repeat
    Ret := 0;
    FillChar(Buf[0], 16, 0);
    Ok := DeviceIoControl(H, FSCTL_GET_RETRIEVAL_POINTERS, @StartVcn, SizeOf(StartVcn),
      @Buf[0], BUF_SIZE, Ret, nil);
    Code := 0;
    if not Ok then
    begin
      Code := GetLastError;
      if Code <> ERROR_MORE_DATA_ then
        Exit(False);
    end;
    // RETRIEVAL_POINTERS_BUFFER: ExtentCount (4) + pad (4) + StartingVcn (8)
    // + Extents[] (NextVcn 8, Lcn 8)
    N := PInteger(@Buf[0])^;
    Vcn := PInt64(@Buf[8])^;
    if N <= 0 then Break;
    for I := 0 to N - 1 do
    begin
      P := 16 + I * 16;
      if P + 16 > BUF_SIZE then Break;
      NextVcn := PInt64(@Buf[P])^;
      SetLength(Ext, Count + 1);
      Ext[Count].Vcn := Vcn;
      Ext[Count].Count := NextVcn - Vcn;
      Ext[Count].Lcn := PInt64(@Buf[P + 8])^;
      Inc(Count);
      Vcn := NextVcn;
    end;
    StartVcn := Vcn;
  until Ok;
  Result := True;
end;

function MapFile(const FileName: string): TPhysMap;
var
  W: UnicodeString;
  VolBuf: array[0..MAX_PATH] of WideChar;
  GuidBuf: array[0..63] of WideChar;
  FsBuf: array[0..MAX_PATH] of WideChar;
  VolPath, DevPath, Why: string;
  SPC, BPS, FreeC, TotalC, Serial, MaxComp, Flags, Code: DWORD;
  E: TDiskExtent;
  Base, FileSize: Int64;
  H: THandle;
  Info: BY_HANDLE_FILE_INFORMATION;
  Ext: TArray<TClusterExtent>;
begin
  Result := NoMap;
  W := UTF8Decode(ExpandFileName(FileName));

  // volume onde o arquivo está
  FillChar(VolBuf, SizeOf(VolBuf), 0);
  if not GetVolumePathNameW(PWideChar(W), VolBuf, Length(VolBuf)) then
    Exit(NoMap('Posição no disco indisponível: não foi possível achar o volume do arquivo.'));
  VolPath := UTF8Encode(UnicodeString(PWideChar(@VolBuf[0])));
  if Copy(VolPath, 1, 2) = '\\' then
    if not SameText(Copy(VolPath, 1, 4), '\\?\') then
      Exit(NoMap('Posição no disco indisponível: o arquivo está numa pasta de rede.'));
  Result.VolumeName := LetterOf(VolPath);
  FillChar(FsBuf, SizeOf(FsBuf), 0);
  if GetVolumeInformationW(VolBuf, nil, 0, @Serial, MaxComp, Flags, FsBuf, Length(FsBuf)) then
    Result.FileSystem := UTF8Encode(UnicodeString(PWideChar(@FsBuf[0])));
  if not GetDiskFreeSpaceW(VolBuf, SPC, BPS, FreeC, TotalC) or (SPC * BPS = 0) then
    Exit(NoMap('Posição no disco indisponível: tamanho do cluster desconhecido.'));
  Result.ClusterSize := Int64(SPC) * BPS;

  // \\?\Volume{...}\ -> \\?\Volume{...} (handle do volume)
  FillChar(GuidBuf, SizeOf(GuidBuf), 0);
  if GetVolumeNameForVolumeMountPointW(VolBuf, GuidBuf, Length(GuidBuf)) then
    DevPath := ExcludeTrailingPathDelimiter(UTF8Encode(UnicodeString(PWideChar(@GuidBuf[0]))))
  else
    DevPath := '\\.\' + Result.VolumeName;
  if not VolumeExtent(DevPath, E, Why) then
    Exit(NoMap('Posição no disco indisponível: ' + Why + '.'));
  Result.DiskPath := Format('\\.\PhysicalDrive%d', [E.DiskNumber]);
  Result.DiskSectorSize := DiskSectorSizeOf(E.DiskNumber, BPS);

  // clusters do arquivo
  H := CreateFileW(PWideChar(W), FILE_READ_ATTRIBUTES_,
    FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE, nil, OPEN_EXISTING, 0, 0);
  if H = INVALID_HANDLE_VALUE then
  begin
    Result.Note := 'Posição no disco indisponível: ' + LastErrorText(GetLastError) + '.';
    Exit;
  end;
  try
    FileSize := 0;
    if GetFileInformationByHandle(H, Info) then
      FileSize := (Int64(Info.nFileSizeHigh) shl 32) or Info.nFileSizeLow;
    if not QueryExtents(H, Ext, Code) then
    begin
      if Code = ERROR_HANDLE_EOF_ then
      begin
        if FileSize = 0 then
          Result.Kind := pkEmpty
        else
        begin
          // NTFS: arquivo pequeno guardado dentro do próprio registro da MFT
          Result.Kind := pkResident;
          if SameText(Result.FileSystem, 'NTFS') then
            Result.MftRecord := ((Int64(Info.nFileIndexHigh) and $FFFF) shl 32) or
              Info.nFileIndexLow;
        end;
      end
      else
        Result.Note := 'Posição no disco indisponível: o sistema de arquivos não ' +
          'informou os clusters (' + LastErrorText(Code) + ').';
      Exit;
    end;
  finally
    CloseHandle(H);
  end;
  if Length(Ext) = 0 then
  begin
    if FileSize = 0 then Result.Kind := pkEmpty
    else Result.Note := 'Posição no disco indisponível: nenhum cluster informado.';
    Exit;
  end;

  if not ClusterAreaBase(DevPath, Result.FileSystem, Base, Why) then
  begin
    Result.Note := 'Posição no disco indisponível: ' + Why + '.';
    Exit;
  end;
  Result.Runs := RunsFromExtents(Ext, Result.ClusterSize, Base, E.Start);
  Result.Kind := pkMapped;
end;

function FileVolumeSectorSize(const FileName: string): Cardinal;
var
  W: UnicodeString;
  VolBuf: array[0..MAX_PATH] of WideChar;
  SPC, BPS, FreeC, TotalC: DWORD;
begin
  Result := 512;
  W := UTF8Decode(ExpandFileName(FileName));
  FillChar(VolBuf, SizeOf(VolBuf), 0);
  if GetVolumePathNameW(PWideChar(W), VolBuf, Length(VolBuf)) and
    GetDiskFreeSpaceW(VolBuf, SPC, BPS, FreeC, TotalC) and
    ((BPS = 512) or (BPS = 1024) or (BPS = 2048) or (BPS = 4096)) then
    Result := BPS;
end;

end.
