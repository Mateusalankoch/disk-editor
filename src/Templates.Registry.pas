unit Templates.Registry;

{ Lista dos templates embutidos, na ordem do combo. }

{$mode delphi}{$H+}

interface

uses
  UI.Contracts;

function BuiltInTemplates: TArray<ITemplate>;
{ Nome do template de boot sector para um sistema de arquivos. }
function BootTemplateName(K: TFsKind): string;

implementation

uses
  Templates.MBR, Templates.GPT, Templates.NTFS, Templates.FAT;

function BuiltInTemplates: TArray<ITemplate>;
begin
  Result := nil;
  SetLength(Result, 8);
  Result[0] := TMBRTemplate.Create;
  Result[1] := TGPTHeaderTemplate.Create;
  Result[2] := TGPTEntryTemplate.Create;
  Result[3] := TNTFSBootTemplate.Create;
  Result[4] := TMFTRecordTemplate.Create;
  Result[5] := TFAT32BootTemplate.Create;
  Result[6] := TExFATBootTemplate.Create;
  Result[7] := TFATDirEntryTemplate.Create;
end;

function BootTemplateName(K: TFsKind): string;
begin
  case K of
    fsNTFS: Result := 'NTFS Boot Sector';
    fsFAT32: Result := 'FAT32 Boot Sector';
    fsExFAT: Result := 'exFAT Boot Sector';
  else
    Result := '';
  end;
end;

end.
