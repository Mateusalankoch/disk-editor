unit SectorBackup;

{ Backup .dbk dos setores originais, gravado antes de cada Salvar:
  'DBK1', tamanho do setor (4), quantidade (4) e, para cada setor,
  LBA (Int64) + bytes originais. "Restaurar backup" lê de volta. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, Classes, UI.Contracts;

procedure WriteSectorBackup(const FileName: string; SectorSize: Cardinal;
  const Changes: TArray<TSectorChange>);
{ O conteúdo salvo volta em After (para virar alteração pendente). }
function ReadSectorBackup(const FileName: string; out SectorSize: Cardinal): TArray<TSectorChange>;

implementation

const
  DBK_MAGIC: array[0..3] of AnsiChar = ('D', 'B', 'K', '1');

procedure WriteSectorBackup(const FileName: string; SectorSize: Cardinal;
  const Changes: TArray<TSectorChange>);
var
  FS: TFileStream;
  N, I: Integer;
begin
  for I := 0 to High(Changes) do
    if Cardinal(Length(Changes[I].Before)) <> SectorSize then
      raise Exception.CreateFmt('Setor %d com tamanho inesperado.', [Changes[I].LBA]);
  FS := TFileStream.Create(FileName, fmCreate);
  try
    FS.WriteBuffer(DBK_MAGIC, 4);
    FS.WriteBuffer(SectorSize, SizeOf(SectorSize));
    N := Length(Changes);
    FS.WriteBuffer(N, SizeOf(N));
    for I := 0 to N - 1 do
    begin
      FS.WriteBuffer(Changes[I].LBA, SizeOf(Int64));
      FS.WriteBuffer(Changes[I].Before[0], SectorSize);
    end;
  finally
    FS.Free;
  end;
end;

function ReadSectorBackup(const FileName: string; out SectorSize: Cardinal): TArray<TSectorChange>;
var
  FS: TFileStream;
  Magic: array[0..3] of AnsiChar;
  N, I: Integer;
begin
  SectorSize := 0;
  N := 0;
  Result := nil;
  FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    if FS.Size < 12 then
      raise Exception.Create('Arquivo não é um backup .dbk.');
    FS.ReadBuffer(Magic, 4);
    if not CompareMem(@Magic, @DBK_MAGIC, 4) then
      raise Exception.Create('Arquivo não é um backup .dbk.');
    FS.ReadBuffer(SectorSize, SizeOf(SectorSize));
    FS.ReadBuffer(N, SizeOf(N));
    if (SectorSize = 0) or (SectorSize > 65536) or (N < 0) or
      (Int64(N) * (8 + SectorSize) <> FS.Size - FS.Position) then
      raise Exception.Create('Backup .dbk corrompido.');
    SetLength(Result, N);
    for I := 0 to N - 1 do
    begin
      FS.ReadBuffer(Result[I].LBA, SizeOf(Int64));
      if Result[I].LBA < 0 then
        raise Exception.Create('Backup .dbk corrompido (LBA negativo).');
      SetLength(Result[I].After, SectorSize);
      FS.ReadBuffer(Result[I].After[0], SectorSize);
    end;
  finally
    FS.Free;
  end;
end;

end.
