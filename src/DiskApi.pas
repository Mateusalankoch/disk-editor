unit DiskApi;

{ Chamadas da API Win32 usadas no acesso bruto a discos e volumes:
  abertura, geometria, setor físico, descritor do dispositivo, extents de
  volume, trava/desmontagem e privilégio de administrador.
  As consultas com acesso 0 (FILE_ANY_ACCESS) funcionam sem administrador;
  ler e gravar setores exige administrador. }

{$mode delphi}{$H+}

interface

uses
  Windows, SysUtils;

const
  IOCTL_DISK_GET_DRIVE_GEOMETRY        = $00070000;
  IOCTL_DISK_GET_DRIVE_GEOMETRY_EX     = $000700A0;
  IOCTL_DISK_GET_PARTITION_INFO_EX     = $00070048;
  IOCTL_DISK_GET_LENGTH_INFO           = $0007405C;
  IOCTL_DISK_UPDATE_PROPERTIES         = $00070140;
  IOCTL_STORAGE_QUERY_PROPERTY         = $002D1400;
  IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS = $00560000;
  FSCTL_LOCK_VOLUME                    = $00090018;
  FSCTL_UNLOCK_VOLUME                  = $0009001C;
  FSCTL_DISMOUNT_VOLUME                = $00090020;
  FSCTL_ALLOW_EXTENDED_DASD_IO         = $00090083;

  FILE_FLAG_NO_BUFFERING_   = $20000000;
  FILE_FLAG_WRITE_THROUGH_  = $80000000;

  // STORAGE_BUS_TYPE
  BUS_SCSI = 1; BUS_ATAPI = 2; BUS_ATA = 3; BUS_1394 = 4; BUS_SSA = 5;
  BUS_FIBRE = 6; BUS_USB = 7; BUS_RAID = 8; BUS_ISCSI = 9; BUS_SAS = $A;
  BUS_SATA = $B; BUS_SD = $C; BUS_MMC = $D; BUS_VIRTUAL = $E;
  BUS_FILE_BACKED_VIRTUAL = $F; BUS_SPACES = $10; BUS_NVME = $11;

type
  EDiskError = class(Exception)
  public
    Code: DWORD;
    constructor CreateCode(const Msg: string; ACode: DWORD);
  end;
  { Sem privilégio de administrador. }
  EAccessDenied = class(EDiskError);

  TDiskExtent = record
    DiskNumber: Cardinal;
    Start: Int64;
    Length: Int64;
  end;

  TVolumeEntry = record
    GuidPath: string;       // \\?\Volume{...} (sem a barra final)
    Letter: string;         // 'C:' ou ''
    FileSystem: string;
    VolLabel: string;
    Extents: TArray<TDiskExtent>;
  end;

  TDeviceDescriptor = record
    Vendor, Product: string;
    BusType: Integer;
    Removable: Boolean;
  end;

function SetFilePointerEx64(hFile: THandle; liDistanceToMove: Int64;
  lpNewFilePointer: PInt64; dwMoveMethod: DWORD): BOOL; stdcall;
  external 'kernel32.dll' name 'SetFilePointerEx';
function GetFileSizeEx64(hFile: THandle; lpFileSize: PInt64): BOOL; stdcall;
  external 'kernel32.dll' name 'GetFileSizeEx';

{ CreateFileW com compartilhamento de leitura e escrita. }
function OpenDevice(const Path: string; Access: DWORD; Flags: DWORD = 0): THandle;
{ Como OpenDevice, mas levanta EDiskError/EAccessDenied. }
function OpenDeviceOrRaise(const Path: string; Access: DWORD; Flags: DWORD = 0): THandle;
function Ioctl(H: THandle; Code: DWORD; InBuf: Pointer; InSize: DWORD;
  OutBuf: Pointer; OutSize: DWORD): Boolean;

function QueryDiskGeometry(H: THandle; out DiskSize: Int64; out BytesPerSector: Cardinal): Boolean;
function QuerySectorSize(H: THandle; out BytesPerSector: Cardinal): Boolean;
function QueryLengthInfo(H: THandle; out Len: Int64): Boolean;
function QueryAlignment(H: THandle; out Logical, Physical: Cardinal): Boolean;
function QueryDescriptor(H: THandle; out D: TDeviceDescriptor): Boolean;
{ 0 = MBR, 1 = GPT, 2 = RAW }
function QueryPartitionStyle(H: THandle; out Style: Integer): Boolean;
function QueryVolumeExtents(H: THandle; out Extents: TArray<TDiskExtent>): Boolean;
function BusTypeName(Bus: Integer): string;

{ Todos os volumes montados, com letra (se houver), sistema de arquivos e
  extents nos discos físicos. Não exige administrador. }
function EnumVolumes: TArray<TVolumeEntry>;
{ 'C:' — volume onde está a pasta do Windows. }
function WindowsVolumeLetter: string;
{ Número N de '\\.\PhysicalDriveN' (-1 se não for disco físico). }
function PhysicalDriveNumber(const Path: string): Integer;

function IsElevated: Boolean;
{ Reinicia este programa pedindo elevação (UAC). }
function RunElevated: Boolean;
function LastErrorText(Code: DWORD): string;

{ Buffers alinhados para E/S sem cache (VirtualAlloc). }
function AllocAligned(Size: NativeUInt): Pointer;
procedure FreeAligned(P: Pointer);

implementation

uses
  ShellApi;

function FindFirstVolumeW(lpszVolumeName: PWideChar; cchBufferLength: DWORD): THandle;
  stdcall; external 'kernel32.dll';
function FindNextVolumeW(hFindVolume: THandle; lpszVolumeName: PWideChar;
  cchBufferLength: DWORD): BOOL; stdcall; external 'kernel32.dll';
function FindVolumeClose(hFindVolume: THandle): BOOL; stdcall; external 'kernel32.dll';
function GetVolumePathNamesForVolumeNameW(lpszVolumeName: PWideChar;
  lpszVolumePathNames: PWideChar; cchBufferLength: DWORD;
  lpcchReturnLength: PDWORD): BOOL; stdcall; external 'kernel32.dll';
function IsUserAnAdmin: BOOL; stdcall; external 'shell32.dll';

constructor EDiskError.CreateCode(const Msg: string; ACode: DWORD);
begin
  inherited Create(Msg);
  Code := ACode;
end;

function LastErrorText(Code: DWORD): string;
begin
  Result := Trim(SysErrorMessage(Code));
  if Result = '' then
    Result := Format('erro %d', [Code])
  else
    Result := Format('%s (erro %d)', [Result, Code]);
end;

function OpenDevice(const Path: string; Access: DWORD; Flags: DWORD): THandle;
var
  W: UnicodeString;
begin
  W := UTF8Decode(Path);
  Result := CreateFileW(PWideChar(W), Access, FILE_SHARE_READ or FILE_SHARE_WRITE,
    nil, OPEN_EXISTING, Flags, 0);
end;

function OpenDeviceOrRaise(const Path: string; Access: DWORD; Flags: DWORD): THandle;
var
  Code: DWORD;
begin
  Result := OpenDevice(Path, Access, Flags);
  if Result = INVALID_HANDLE_VALUE then
  begin
    Code := GetLastError;
    if Code = ERROR_ACCESS_DENIED then
      raise EAccessDenied.CreateCode(Format('Acesso negado a %s. Ler ou gravar ' +
        'discos e volumes exige executar como administrador.', [Path]), Code);
    raise EDiskError.CreateCode(Format('Não foi possível abrir %s: %s',
      [Path, LastErrorText(Code)]), Code);
  end;
end;

function Ioctl(H: THandle; Code: DWORD; InBuf: Pointer; InSize: DWORD;
  OutBuf: Pointer; OutSize: DWORD): Boolean;
var
  Ret: DWORD;
begin
  Ret := 0;
  Result := DeviceIoControl(H, Code, InBuf, InSize, OutBuf, OutSize, Ret, nil);
end;

function RdU32(const B: array of Byte; P: Integer): Cardinal;
begin
  Result := Cardinal(B[P]) or (Cardinal(B[P + 1]) shl 8) or
    (Cardinal(B[P + 2]) shl 16) or (Cardinal(B[P + 3]) shl 24);
end;

function RdI64(const B: array of Byte; P: Integer): Int64;
begin
  Result := Int64(RdU32(B, P)) or (Int64(RdU32(B, P + 4)) shl 32);
end;

function QueryDiskGeometry(H: THandle; out DiskSize: Int64; out BytesPerSector: Cardinal): Boolean;
var
  Buf: array[0..255] of Byte;
begin
  // DISK_GEOMETRY_EX: Geometry (24 bytes; BytesPerSector em 20), DiskSize em 24
  FillChar(Buf, SizeOf(Buf), 0);
  Result := Ioctl(H, IOCTL_DISK_GET_DRIVE_GEOMETRY_EX, nil, 0, @Buf, SizeOf(Buf));
  if Result then
  begin
    BytesPerSector := RdU32(Buf, 20);
    DiskSize := RdI64(Buf, 24);
  end
  else
  begin
    BytesPerSector := 0;
    DiskSize := 0;
  end;
end;

function QuerySectorSize(H: THandle; out BytesPerSector: Cardinal): Boolean;
var
  Buf: array[0..63] of Byte;
begin
  // DISK_GEOMETRY: Cylinders(8) MediaType(4) Tracks(4) Sectors(4) BytesPerSector(4)
  FillChar(Buf, SizeOf(Buf), 0);
  Result := Ioctl(H, IOCTL_DISK_GET_DRIVE_GEOMETRY, nil, 0, @Buf, SizeOf(Buf));
  BytesPerSector := 0;
  if Result then
    BytesPerSector := RdU32(Buf, 20);
  Result := Result and (BytesPerSector > 0);
end;

function QueryLengthInfo(H: THandle; out Len: Int64): Boolean;
begin
  Len := 0;
  Result := Ioctl(H, IOCTL_DISK_GET_LENGTH_INFO, nil, 0, @Len, SizeOf(Len));
end;

function QueryAlignment(H: THandle; out Logical, Physical: Cardinal): Boolean;
var
  Query: array[0..11] of Byte;   // PropertyId, QueryType, AdditionalParameters
  Buf: array[0..63] of Byte;
begin
  FillChar(Query, SizeOf(Query), 0);
  Query[0] := 6;                 // StorageAccessAlignmentProperty
  FillChar(Buf, SizeOf(Buf), 0);
  Result := Ioctl(H, IOCTL_STORAGE_QUERY_PROPERTY, @Query, SizeOf(Query), @Buf, SizeOf(Buf));
  Logical := 0;
  Physical := 0;
  if Result then
  begin
    Logical := RdU32(Buf, 16);
    Physical := RdU32(Buf, 20);
  end;
  Result := Result and (Physical > 0);
end;

function QueryDescriptor(H: THandle; out D: TDeviceDescriptor): Boolean;
var
  Query: array[0..11] of Byte;
  Buf: array[0..1023] of Byte;

  function Str(Off: Cardinal): string;
  var
    S: AnsiString;
  begin
    S := '';
    if (Off > 0) and (Off < SizeOf(Buf)) then
      while (Off < SizeOf(Buf)) and (Buf[Off] <> 0) do
      begin
        S := S + AnsiChar(Buf[Off]);
        Inc(Off);
      end;
    Result := Trim(string(S));
  end;

begin
  D := Default(TDeviceDescriptor);
  FillChar(Query, SizeOf(Query), 0);   // StorageDeviceProperty, PropertyStandardQuery
  FillChar(Buf, SizeOf(Buf), 0);
  Result := Ioctl(H, IOCTL_STORAGE_QUERY_PROPERTY, @Query, SizeOf(Query), @Buf, SizeOf(Buf));
  if not Result then Exit;
  // STORAGE_DEVICE_DESCRIPTOR: RemovableMedia 10, VendorIdOffset 12,
  // ProductIdOffset 16, BusType 28
  D.Removable := Buf[10] <> 0;
  D.Vendor := Str(RdU32(Buf, 12));
  D.Product := Str(RdU32(Buf, 16));
  D.BusType := Integer(RdU32(Buf, 28));
end;

function QueryPartitionStyle(H: THandle; out Style: Integer): Boolean;
var
  Buf: array[0..255] of Byte;
begin
  FillChar(Buf, SizeOf(Buf), 0);
  Result := Ioctl(H, IOCTL_DISK_GET_PARTITION_INFO_EX, nil, 0, @Buf, SizeOf(Buf));
  Style := 2;
  if Result then
    Style := Integer(RdU32(Buf, 0));
end;

function QueryVolumeExtents(H: THandle; out Extents: TArray<TDiskExtent>): Boolean;
var
  Buf: array[0..(8 + 24 * 32) - 1] of Byte;
  N, I: Integer;
begin
  Extents := nil;
  FillChar(Buf, SizeOf(Buf), 0);
  Result := Ioctl(H, IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS, nil, 0, @Buf, SizeOf(Buf));
  if not Result then Exit;
  // VOLUME_DISK_EXTENTS: N (4) + pad (4) + DISK_EXTENT[N] (24 bytes cada)
  N := Integer(RdU32(Buf, 0));
  if N > 32 then N := 32;
  SetLength(Extents, N);
  for I := 0 to N - 1 do
  begin
    Extents[I].DiskNumber := RdU32(Buf, 8 + I * 24);
    Extents[I].Start := RdI64(Buf, 8 + I * 24 + 8);
    Extents[I].Length := RdI64(Buf, 8 + I * 24 + 16);
  end;
end;

function BusTypeName(Bus: Integer): string;
begin
  case Bus of
    BUS_SCSI: Result := 'SCSI';
    BUS_ATAPI: Result := 'ATAPI';
    BUS_ATA: Result := 'ATA';
    BUS_1394: Result := 'FireWire';
    BUS_USB: Result := 'USB';
    BUS_RAID: Result := 'RAID';
    BUS_ISCSI: Result := 'iSCSI';
    BUS_SAS: Result := 'SAS';
    BUS_SATA: Result := 'SATA';
    BUS_SD: Result := 'SD';
    BUS_MMC: Result := 'MMC';
    BUS_VIRTUAL, BUS_FILE_BACKED_VIRTUAL: Result := 'Virtual';
    BUS_SPACES: Result := 'Espaços de Armazenamento';
    BUS_NVME: Result := 'NVMe';
  else
    Result := '';
  end;
end;

function EnumVolumes: TArray<TVolumeEntry>;
var
  FindH, H: THandle;
  Name: array[0..MAX_PATH] of WideChar;
  Paths: array[0..1023] of WideChar;
  FsName, VolName: array[0..MAX_PATH] of WideChar;
  RetLen, Serial, MaxComp, FsFlags: DWORD;
  Root, NoSlash: UnicodeString;
  E: TVolumeEntry;
  Count: Integer;
  P: PWideChar;
  S: UnicodeString;
begin
  Result := nil;
  Count := 0;
  FindH := FindFirstVolumeW(Name, Length(Name));
  if FindH = INVALID_HANDLE_VALUE then Exit;
  try
    repeat
      Root := Name;                                    // \\?\Volume{...}\
      NoSlash := Copy(Root, 1, Length(Root) - 1);
      E := Default(TVolumeEntry);
      E.GuidPath := UTF8Encode(NoSlash);
      // letra de unidade (primeiro caminho de montagem "X:\")
      FillChar(Paths, SizeOf(Paths), 0);
      RetLen := 0;
      if GetVolumePathNamesForVolumeNameW(PWideChar(Root), Paths, Length(Paths), @RetLen) then
      begin
        P := Paths;
        while P^ <> #0 do
        begin
          S := P;
          if (Length(S) = 3) and (S[2] = ':') and (E.Letter = '') then
            E.Letter := UpperCase(UTF8Encode(Copy(S, 1, 2)));
          Inc(P, Length(S) + 1);
        end;
      end;
      FillChar(FsName, SizeOf(FsName), 0);
      FillChar(VolName, SizeOf(VolName), 0);
      if GetVolumeInformationW(PWideChar(Root), VolName, Length(VolName), @Serial,
        MaxComp, FsFlags, FsName, Length(FsName)) then
      begin
        E.FileSystem := UTF8Encode(UnicodeString(FsName));
        E.VolLabel := UTF8Encode(UnicodeString(VolName));
      end;
      H := CreateFileW(PWideChar(NoSlash), 0, FILE_SHARE_READ or FILE_SHARE_WRITE,
        nil, OPEN_EXISTING, 0, 0);
      if H <> INVALID_HANDLE_VALUE then
      begin
        QueryVolumeExtents(H, E.Extents);
        CloseHandle(H);
      end;
      SetLength(Result, Count + 1);
      Result[Count] := E;
      Inc(Count);
    until not FindNextVolumeW(FindH, Name, Length(Name));
  finally
    FindVolumeClose(FindH);
  end;
end;

function WindowsVolumeLetter: string;
var
  Buf: array[0..MAX_PATH] of WideChar;
begin
  FillChar(Buf, SizeOf(Buf), 0);
  GetWindowsDirectoryW(Buf, Length(Buf));
  Result := UpperCase(Copy(UTF8Encode(UnicodeString(Buf)), 1, 2));
end;

function PhysicalDriveNumber(const Path: string): Integer;
const
  PREFIX = '\\.\PHYSICALDRIVE';
begin
  Result := -1;
  if Pos(PREFIX, UpperCase(Path)) = 1 then
    Result := StrToIntDef(Copy(Path, Length(PREFIX) + 1, 10), -1);
end;

function IsElevated: Boolean;
begin
  Result := IsUserAnAdmin;
end;

function RunElevated: Boolean;
var
  Exe: UnicodeString;
begin
  Exe := UTF8Decode(ParamStr(0));
  Result := ShellExecuteW(0, 'runas', PWideChar(Exe), nil, nil, SW_SHOWNORMAL) > 32;
end;

function AllocAligned(Size: NativeUInt): Pointer;
begin
  Result := VirtualAlloc(nil, Size, MEM_COMMIT or MEM_RESERVE, PAGE_READWRITE);
  if Result = nil then
    raise EOutOfMemory.Create('Sem memória para o buffer de E/S.');
end;

procedure FreeAligned(P: Pointer);
begin
  if P <> nil then
    VirtualFree(P, 0, MEM_RELEASE);
end;

end.
