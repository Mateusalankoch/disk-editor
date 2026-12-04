unit DiskSource;

{ Origens reais de setores e a origem que a interface usa (IDiskSource):

  TWinDevice        \\.\PhysicalDriveN e \\.\C: (API Win32, exige administrador)
  TImageFileDevice  arquivo .img/.dd/.bin/.raw e VHD fixo (não exige administrador)
  TDiskSource       dispositivo + SectorCache; implementa IDiskSource e a
                    gravação segura (IWritableSource)

  Regras seguidas (plano, "Camada de acesso ao disco"):
  - abre só com GENERIC_READ; GENERIC_WRITE só ao ativar a edição;
  - offsets em Int64 e SetFilePointerEx; leituras alinhadas ao setor em
    buffers de VirtualAlloc;
  - setor ilegível não derruba nada: o cache marca e a tela mostra "??";
  - gravar: trava os volumes afetados (FSCTL_LOCK_VOLUME), oferece
    desmontar se falhar, grava setores inteiros, relê e compara, destrava. }

{$mode delphi}{$H+}

interface

uses
  Windows, SysUtils, Classes, Math, UI.Contracts, SectorDevice, SectorCache, DiskApi;

type
  { Disco físico ou volume. }
  TWinDevice = class(TSectorDevice)
  private
    FRead: THandle;
    FWrite: THandle;
    FLocked: array of THandle;     // volumes travados durante a gravação
    FReadClosedForLock: Boolean;
    procedure ReopenRead;
    function LockVolumeHandle(H: THandle; const VolName: string; IsSystemVol: Boolean;
      Confirm: TConfirmFunc; out ErrorMsg: string): Boolean;
  public
    constructor CreatePhysical(const APath: string);
    constructor CreateVolume(const APath: string);
    destructor Destroy; override;
    function ReadSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean; override;
    function OpenWrite(out ErrorMsg: string): Boolean; override;
    procedure CloseWrite; override;
    function WriteOpened: Boolean; override;
    function WriteSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean; override;
    function Flush: Boolean; override;
    function VerifyRead(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean; override;
    function PrepareWrite(const LBAs: TArray<Int64>; Confirm: TConfirmFunc;
      out ErrorMsg: string): Boolean; override;
    procedure FinishWrite(const LBAs: TArray<Int64>); override;
  end;

  { Arquivo-imagem bruto. VHD fixo: ignora o rodapé de 512 bytes.
    ARawFile = arquivo comum (foto, documento...): bytes como estão, sem
    procurar rodapé de VHD nem GPT de 4 KB. }
  TImageFileDevice = class(TSectorDevice)
  private
    FRead: THandle;
    FWrite: THandle;
    FIsVhd: Boolean;
    function DoRead(H: THandle; LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean;
  public
    constructor Create(const AFileName: string; ASectorSize: Cardinal = 0;
      ARawFile: Boolean = False);
    destructor Destroy; override;
    function ReadSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean; override;
    function OpenWrite(out ErrorMsg: string): Boolean; override;
    procedure CloseWrite; override;
    function WriteOpened: Boolean; override;
    function WriteSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean; override;
    function Flush: Boolean; override;
    function VerifyRead(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean; override;
    property IsVhd: Boolean read FIsVhd;
  end;

  TDiskSource = class(TInterfacedObject, IDiskSource, IWritableSource)
  private
    FDevice: TSectorDevice;
    FCache: TSectorCache;
  public
    { Assume a posse do dispositivo. }
    constructor Create(ADevice: TSectorDevice);
    destructor Destroy; override;
    // IDiskSource
    function DisplayName: string;
    function Size: Int64;
    function SectorSize: Cardinal;
    function IsReadOnly: Boolean;
    function ReadBytes(Offset: Int64; Count: Integer; var Buffer: TBytes): Boolean;
    // IWritableSource
    function BeginEdit(out ErrorMsg: string): Boolean;
    procedure EndEdit;
    function InEdit: Boolean;
    function Commit(const Changes: TArray<TSectorChange>; Confirm: TConfirmFunc;
      out ErrorMsg: string): Boolean;
    property Device: TSectorDevice read FDevice;
    property Cache: TSectorCache read FCache;
  end;

implementation

{ ---- E/S comum ---- }

function SeekAndRead(H: THandle; Offset: Int64; Buf: Pointer; Len: DWORD;
  out Got: DWORD): Boolean;
begin
  Got := 0;
  Result := SetFilePointerEx64(H, Offset, nil, FILE_BEGIN) and
    ReadFile(H, Buf^, Len, Got, nil);
end;

function SeekAndWrite(H: THandle; Offset: Int64; Buf: Pointer; Len: DWORD): Boolean;
var
  Put: DWORD;
begin
  Put := 0;
  Result := SetFilePointerEx64(H, Offset, nil, FILE_BEGIN) and
    WriteFile(H, Buf^, Len, Put, nil) and (Put = Len);
end;

{ TWinDevice }

constructor TWinDevice.CreatePhysical(const APath: string);
var
  BPS, Logical, Physical: Cardinal;
  DiskSize: Int64;
begin
  inherited Create;
  FPath := APath;
  FName := ExtractFileName(StringReplace(APath, '\\.\', '', []));
  FKind := skDisk;
  FWrite := INVALID_HANDLE_VALUE;
  FRead := OpenDeviceOrRaise(APath, GENERIC_READ);
  if not QueryDiskGeometry(FRead, DiskSize, BPS) or (DiskSize <= 0) then
  begin
    CloseHandle(FRead);
    FRead := INVALID_HANDLE_VALUE;
    raise EDiskError.CreateCode(Format('Não foi possível obter o tamanho de %s: %s',
      [APath, LastErrorText(GetLastError)]), GetLastError);
  end;
  FSize := DiskSize;
  if BPS = 0 then BPS := 512;
  FSectorSize := BPS;
  FPhysicalSectorSize := BPS;
  if QueryAlignment(FRead, Logical, Physical) then
    FPhysicalSectorSize := Physical;
end;

constructor TWinDevice.CreateVolume(const APath: string);
var
  BPS, Logical, Physical: Cardinal;
  Len: Int64;
begin
  inherited Create;
  FPath := APath;
  FName := StringReplace(APath, '\\.\', '', []);
  FKind := skVolume;
  FWrite := INVALID_HANDLE_VALUE;
  FRead := OpenDeviceOrRaise(APath, GENERIC_READ);
  // permite ler os últimos setores (cópia do boot sector), fora do
  // tamanho que o sistema de arquivos declara
  Ioctl(FRead, FSCTL_ALLOW_EXTENDED_DASD_IO, nil, 0, nil, 0);
  if not QueryLengthInfo(FRead, Len) or (Len <= 0) then
  begin
    CloseHandle(FRead);
    FRead := INVALID_HANDLE_VALUE;
    raise EDiskError.CreateCode(Format('Não foi possível obter o tamanho de %s: %s',
      [APath, LastErrorText(GetLastError)]), GetLastError);
  end;
  FSize := Len;
  if not QuerySectorSize(FRead, BPS) then BPS := 512;
  FSectorSize := BPS;
  FPhysicalSectorSize := BPS;
  if QueryAlignment(FRead, Logical, Physical) then
    FPhysicalSectorSize := Physical;
end;

destructor TWinDevice.Destroy;
begin
  CloseWrite;
  if FRead <> INVALID_HANDLE_VALUE then
    CloseHandle(FRead);
  inherited;
end;

procedure TWinDevice.ReopenRead;
begin
  if FRead <> INVALID_HANDLE_VALUE then Exit;
  FRead := OpenDevice(FPath, GENERIC_READ);
  if (FRead <> INVALID_HANDLE_VALUE) and (FKind = skVolume) then
    Ioctl(FRead, FSCTL_ALLOW_EXTENDED_DASD_IO, nil, 0, nil, 0);
end;

function TWinDevice.ReadSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean;
var
  Len, Avail: Int64;
  Got: DWORD;
begin
  Len := Int64(Count) * FSectorSize;
  Avail := FSize - LBA * FSectorSize;
  if (LBA < 0) or (Avail <= 0) or (FRead = INVALID_HANDLE_VALUE) then
    Exit(False);
  Result := SeekAndRead(FRead, LBA * FSectorSize, Buf, Len, Got) and (Got > 0);
  if Result and (Got < Len) then
    FillChar((PByte(Buf) + Got)^, Len - Got, 0);
end;

function TWinDevice.OpenWrite(out ErrorMsg: string): Boolean;
var
  Code: DWORD;
begin
  ErrorMsg := '';
  if FWrite <> INVALID_HANDLE_VALUE then Exit(True);
  // sem cache do sistema: a releitura confere o que está na mídia
  FWrite := OpenDevice(FPath, GENERIC_READ or GENERIC_WRITE,
    FILE_FLAG_NO_BUFFERING_ or FILE_FLAG_WRITE_THROUGH_);
  if FWrite = INVALID_HANDLE_VALUE then
  begin
    Code := GetLastError;
    if Code = ERROR_ACCESS_DENIED then
      ErrorMsg := 'Acesso negado. Gravar em discos e volumes exige executar o ' +
        'programa como administrador.'
    else
      ErrorMsg := 'Não foi possível abrir para gravação: ' + LastErrorText(Code);
    Exit(False);
  end;
  if FKind = skVolume then
    Ioctl(FWrite, FSCTL_ALLOW_EXTENDED_DASD_IO, nil, 0, nil, 0);
  Result := True;
end;

procedure TWinDevice.CloseWrite;
begin
  if FWrite <> INVALID_HANDLE_VALUE then
  begin
    CloseHandle(FWrite);
    FWrite := INVALID_HANDLE_VALUE;
  end;
end;

function TWinDevice.WriteOpened: Boolean;
begin
  Result := FWrite <> INVALID_HANDLE_VALUE;
end;

function TWinDevice.WriteSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean;
begin
  Result := (FWrite <> INVALID_HANDLE_VALUE) and (LBA >= 0) and
    ((LBA + Count) * FSectorSize <= FSize) and
    SeekAndWrite(FWrite, LBA * FSectorSize, Buf, Count * FSectorSize);
end;

function TWinDevice.Flush: Boolean;
begin
  Result := (FWrite <> INVALID_HANDLE_VALUE) and FlushFileBuffers(FWrite);
end;

function TWinDevice.VerifyRead(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean;
var
  Got: DWORD;
begin
  if FWrite = INVALID_HANDLE_VALUE then
    Exit(ReadSectors(LBA, Count, Buf));
  Result := SeekAndRead(FWrite, LBA * FSectorSize, Buf, Count * FSectorSize, Got) and
    (Got = Count * FSectorSize);
end;

function TWinDevice.LockVolumeHandle(H: THandle; const VolName: string;
  IsSystemVol: Boolean; Confirm: TConfirmFunc; out ErrorMsg: string): Boolean;
begin
  ErrorMsg := '';
  if Ioctl(H, FSCTL_LOCK_VOLUME, nil, 0, nil, 0) then Exit(True);
  if IsSystemVol then
  begin
    ErrorMsg := Format('O volume %s é o do Windows e está em uso; o Windows não ' +
      'permite travá-lo. Grave a partir de outro sistema (ex.: pendrive de ' +
      'instalação) ou edite uma imagem.', [VolName]);
    Exit(False);
  end;
  if not Assigned(Confirm) or not Confirm(Format('Não foi possível travar o volume %s: ' +
    'há arquivos abertos nele.'#13#10#13#10'Desmontar o volume? Programas que estão ' +
    'usando arquivos dele perdem o acesso até o volume ser montado de novo.', [VolName])) then
  begin
    ErrorMsg := Format('O volume %s está em uso e não foi desmontado. Nada foi gravado.',
      [VolName]);
    Exit(False);
  end;
  if not Ioctl(H, FSCTL_DISMOUNT_VOLUME, nil, 0, nil, 0) then
  begin
    ErrorMsg := Format('Falha ao desmontar %s: %s', [VolName, LastErrorText(GetLastError)]);
    Exit(False);
  end;
  // depois de desmontar, a trava deve passar
  Result := Ioctl(H, FSCTL_LOCK_VOLUME, nil, 0, nil, 0);
  if not Result then
    ErrorMsg := Format('Falha ao travar %s mesmo depois de desmontar: %s',
      [VolName, LastErrorText(GetLastError)]);
end;

function TWinDevice.PrepareWrite(const LBAs: TArray<Int64>; Confirm: TConfirmFunc;
  out ErrorMsg: string): Boolean;
var
  Vols: TArray<TVolumeEntry>;
  WinLetter: string;
  DiskNo, I, J, K: Integer;
  Off: Int64;
  Hit: Boolean;
  H: THandle;
  VolName: string;
begin
  ErrorMsg := '';
  SetLength(FLocked, 0);
  WinLetter := WindowsVolumeLetter;
  if FKind = skVolume then
  begin
    // volume: trava o próprio handle de escrita; o de leitura fecha antes
    if FRead <> INVALID_HANDLE_VALUE then
    begin
      CloseHandle(FRead);
      FRead := INVALID_HANDLE_VALUE;
      FReadClosedForLock := True;
    end;
    VolName := FName;
    Result := LockVolumeHandle(FWrite, VolName, SameText(VolName, WinLetter), Confirm, ErrorMsg);
    if Result then
    begin
      SetLength(FLocked, 1);
      FLocked[0] := FWrite;
    end
    else
    begin
      FReadClosedForLock := False;
      ReopenRead;
    end;
    Exit;
  end;

  // disco físico: trava cada volume montado que contém algum setor alterado
  DiskNo := PhysicalDriveNumber(FPath);
  Vols := EnumVolumes;
  for I := 0 to High(Vols) do
  begin
    Hit := False;
    for J := 0 to High(Vols[I].Extents) do
      if Integer(Vols[I].Extents[J].DiskNumber) = DiskNo then
        for K := 0 to High(LBAs) do
        begin
          Off := LBAs[K] * FSectorSize;
          if (Off >= Vols[I].Extents[J].Start) and
            (Off < Vols[I].Extents[J].Start + Vols[I].Extents[J].Length) then
            Hit := True;
        end;
    if not Hit then Continue;
    if Vols[I].Letter <> '' then VolName := Vols[I].Letter else VolName := Vols[I].GuidPath;
    H := OpenDevice(Vols[I].GuidPath, GENERIC_READ or GENERIC_WRITE);
    if H = INVALID_HANDLE_VALUE then
    begin
      ErrorMsg := Format('Não foi possível abrir o volume %s para travar: %s',
        [VolName, LastErrorText(GetLastError)]);
      FinishWrite(LBAs);
      Exit(False);
    end;
    if not LockVolumeHandle(H, VolName, SameText(Vols[I].Letter, WinLetter), Confirm, ErrorMsg) then
    begin
      CloseHandle(H);
      FinishWrite(LBAs);
      Exit(False);
    end;
    SetLength(FLocked, Length(FLocked) + 1);
    FLocked[High(FLocked)] := H;
  end;
  Result := True;
end;

procedure TWinDevice.FinishWrite(const LBAs: TArray<Int64>);
var
  I: Integer;
  TouchesTable: Boolean;
  Last: Int64;
begin
  for I := 0 to High(FLocked) do
  begin
    Ioctl(FLocked[I], FSCTL_UNLOCK_VOLUME, nil, 0, nil, 0);
    if FLocked[I] <> FWrite then
      CloseHandle(FLocked[I]);
  end;
  SetLength(FLocked, 0);
  if FReadClosedForLock then
  begin
    FReadClosedForLock := False;
    ReopenRead;
  end;
  // tabela de partições alterada (MBR/GPT no início ou GPT de backup no
  // fim): pede ao Windows para reler o disco
  if (FKind = skDisk) and (FWrite <> INVALID_HANDLE_VALUE) then
  begin
    TouchesTable := False;
    Last := SectorCount - 1;
    for I := 0 to High(LBAs) do
      if (LBAs[I] < 34) or (LBAs[I] > Last - 34) then
        TouchesTable := True;
    if TouchesTable then
      Ioctl(FWrite, IOCTL_DISK_UPDATE_PROPERTIES, nil, 0, nil, 0);
  end;
end;

{ TImageFileDevice }

constructor TImageFileDevice.Create(const AFileName: string; ASectorSize: Cardinal;
  ARawFile: Boolean);
var
  FileSize: Int64;
  Attr: DWORD;
  Footer: array[0..7] of AnsiChar;
  Probe: array[0..7] of AnsiChar;
  Got: DWORD;
begin
  inherited Create;
  FPath := AFileName;
  FName := ExtractFileName(AFileName);
  if ARawFile then FKind := skFile else FKind := skImage;
  FWrite := INVALID_HANDLE_VALUE;
  FRead := OpenDeviceOrRaise(AFileName, GENERIC_READ);
  FileSize := 0;
  if not GetFileSizeEx64(FRead, @FileSize) then
    raise EDiskError.CreateCode('Não foi possível obter o tamanho do arquivo: ' +
      LastErrorText(GetLastError), GetLastError);
  FSize := FileSize;
  if ARawFile then
  begin
    if ASectorSize = 0 then ASectorSize := 512;
  end
  // VHD fixo: rodapé "conectix" nos últimos 512 bytes
  else if FileSize > 512 then
    if SeekAndRead(FRead, FileSize - 512, @Footer, 8, Got) and (Got = 8) and
      CompareMem(@Footer, PAnsiChar('conectix'), 8) then
    begin
      FIsVhd := True;
      FSize := FileSize - 512;
    end;
  if ASectorSize = 0 then
  begin
    // disco GPT com setor de 4 KB: "EFI PART" em 4096 e não em 512
    ASectorSize := 512;
    if (FSize > 8192) and SeekAndRead(FRead, 512, @Probe, 8, Got) and
      not CompareMem(@Probe, PAnsiChar('EFI PART'), 8) and
      SeekAndRead(FRead, 4096, @Probe, 8, Got) and
      CompareMem(@Probe, PAnsiChar('EFI PART'), 8) then
      ASectorSize := 4096;
  end;
  FSectorSize := ASectorSize;
  FPhysicalSectorSize := ASectorSize;
  Attr := GetFileAttributesW(PWideChar(UTF8Decode(AFileName)));
  FReadOnly := (Attr <> INVALID_FILE_ATTRIBUTES) and
    ((Attr and FILE_ATTRIBUTE_READONLY) <> 0);
end;

destructor TImageFileDevice.Destroy;
begin
  CloseWrite;
  if FRead <> INVALID_HANDLE_VALUE then
    CloseHandle(FRead);
  inherited;
end;

function TImageFileDevice.DoRead(H: THandle; LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean;
var
  Off, Len, Avail: Int64;
  Got: DWORD;
begin
  Off := LBA * FSectorSize;
  Len := Int64(Count) * FSectorSize;
  Avail := FSize - Off;
  if (LBA < 0) or (Avail <= 0) then Exit(False);
  FillChar(Buf^, Len, 0);
  if Avail < Len then Len := Avail;    // fim do arquivo: o resto fica zerado
  Result := SeekAndRead(H, Off, Buf, Len, Got) and (Got = Len);
end;

function TImageFileDevice.ReadSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean;
begin
  Result := DoRead(FRead, LBA, Count, Buf);
end;

function TImageFileDevice.OpenWrite(out ErrorMsg: string): Boolean;
var
  Code: DWORD;
begin
  ErrorMsg := '';
  if FWrite <> INVALID_HANDLE_VALUE then Exit(True);
  if FReadOnly then
  begin
    ErrorMsg := 'O arquivo é somente leitura.';
    Exit(False);
  end;
  FWrite := CreateFileW(PWideChar(UTF8Decode(FPath)), GENERIC_READ or GENERIC_WRITE,
    FILE_SHARE_READ, nil, OPEN_EXISTING, 0, 0);
  if FWrite = INVALID_HANDLE_VALUE then
  begin
    Code := GetLastError;
    if Code = ERROR_SHARING_VIOLATION then
      ErrorMsg := 'O arquivo está aberto para gravação por outro programa.'
    else
      ErrorMsg := 'Não foi possível abrir o arquivo para gravação: ' + LastErrorText(Code);
    Exit(False);
  end;
  Result := True;
end;

procedure TImageFileDevice.CloseWrite;
begin
  if FWrite <> INVALID_HANDLE_VALUE then
  begin
    CloseHandle(FWrite);
    FWrite := INVALID_HANDLE_VALUE;
  end;
end;

function TImageFileDevice.WriteOpened: Boolean;
begin
  Result := FWrite <> INVALID_HANDLE_VALUE;
end;

function TImageFileDevice.WriteSectors(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean;
var
  Off, Len: Int64;
begin
  Off := LBA * FSectorSize;
  Len := Int64(Count) * FSectorSize;
  if (FWrite = INVALID_HANDLE_VALUE) or (LBA < 0) or (Off >= FSize) then Exit(False);
  // nunca passa do fim dos dados (nem sobre o rodapé do VHD)
  if Off + Len > FSize then Len := FSize - Off;
  Result := SeekAndWrite(FWrite, Off, Buf, Len);
end;

function TImageFileDevice.Flush: Boolean;
begin
  Result := (FWrite <> INVALID_HANDLE_VALUE) and FlushFileBuffers(FWrite);
end;

function TImageFileDevice.VerifyRead(LBA: Int64; Count: Cardinal; Buf: Pointer): Boolean;
begin
  if FWrite <> INVALID_HANDLE_VALUE then
    Result := DoRead(FWrite, LBA, Count, Buf)
  else
    Result := DoRead(FRead, LBA, Count, Buf);
end;

{ TDiskSource }

constructor TDiskSource.Create(ADevice: TSectorDevice);
begin
  inherited Create;
  FDevice := ADevice;
  FCache := TSectorCache.Create(ADevice);
end;

destructor TDiskSource.Destroy;
begin
  FCache.Free;
  FDevice.Free;
  inherited;
end;

function TDiskSource.DisplayName: string;
begin
  Result := FDevice.Name;
end;

function TDiskSource.Size: Int64;
begin
  Result := FDevice.Size;
end;

function TDiskSource.SectorSize: Cardinal;
begin
  Result := FDevice.SectorSize;
end;

function TDiskSource.IsReadOnly: Boolean;
begin
  Result := FDevice.ReadOnly;
end;

function TDiskSource.ReadBytes(Offset: Int64; Count: Integer; var Buffer: TBytes): Boolean;
begin
  Result := FCache.Read(Offset, Count, Buffer);
end;

function TDiskSource.BeginEdit(out ErrorMsg: string): Boolean;
begin
  ErrorMsg := '';
  if FDevice.ReadOnly then
  begin
    ErrorMsg := 'Esta origem é somente leitura.';
    Exit(False);
  end;
  Result := FDevice.OpenWrite(ErrorMsg);
end;

procedure TDiskSource.EndEdit;
begin
  FDevice.CloseWrite;
end;

function TDiskSource.InEdit: Boolean;
begin
  Result := FDevice.WriteOpened;
end;

function TDiskSource.Commit(const Changes: TArray<TSectorChange>; Confirm: TConfirmFunc;
  out ErrorMsg: string): Boolean;
var
  SS: Cardinal;
  Buf: Pointer;
  LBAs: TArray<Int64>;
  I, Written: Integer;
  Bad: string;
begin
  ErrorMsg := '';
  Result := False;
  if Length(Changes) = 0 then Exit(True);
  if not FDevice.WriteOpened then
  begin
    ErrorMsg := 'A edição não está ativa (sem handle de gravação).';
    Exit;
  end;
  SS := FDevice.SectorSize;
  SetLength(LBAs, Length(Changes));
  for I := 0 to High(Changes) do
  begin
    if (Cardinal(Length(Changes[I].After)) <> SS) or (Changes[I].LBA < 0) or
      (Changes[I].LBA >= FDevice.SectorCount) then
    begin
      ErrorMsg := Format('Alteração inválida no setor %d. Nada foi gravado.', [Changes[I].LBA]);
      Exit;
    end;
    LBAs[I] := Changes[I].LBA;
  end;

  // 3. travar os volumes afetados
  if not FDevice.PrepareWrite(LBAs, Confirm, ErrorMsg) then Exit;
  Buf := AllocAligned(SS);
  Written := 0;
  try
    // 4. gravar setores inteiros
    for I := 0 to High(Changes) do
    begin
      Move(Changes[I].After[0], Buf^, SS);
      if not FDevice.WriteSectors(Changes[I].LBA, 1, Buf) then
      begin
        ErrorMsg := Format('Falha ao gravar o setor %d: %s', [Changes[I].LBA,
          LastErrorText(GetLastError)]);
        if Written > 0 then
          ErrorMsg := ErrorMsg + Format(#13#10'%d setor(es) anterior(es) já foram ' +
            'gravados; use o backup .dbk para restaurá-los se precisar.', [Written]);
        Exit;
      end;
      Inc(Written);
    end;
    FDevice.Flush;
    // 5. reler e comparar
    Bad := '';
    for I := 0 to High(Changes) do
      if not FDevice.VerifyRead(Changes[I].LBA, 1, Buf) or
        not CompareMem(Buf, @Changes[I].After[0], SS) then
      begin
        if Bad <> '' then Bad := Bad + ', ';
        Bad := Bad + IntToStr(Changes[I].LBA);
      end;
    if Bad <> '' then
    begin
      ErrorMsg := 'Gravado, mas a releitura não confere nos setores: ' + Bad + '.';
      Exit;
    end;
    Result := True;
  finally
    FreeAligned(Buf);
    // 6. destravar e descartar o cache dos setores gravados
    FDevice.FinishWrite(LBAs);
    for I := 0 to High(Changes) do
      FCache.InvalidateRange(Changes[I].LBA * SS, SS);
  end;
end;

end.
