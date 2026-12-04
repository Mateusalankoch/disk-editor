program DiskEditor;

{ Disk Editor - editor de setores para discos físicos, volumes e
  arquivos-imagem (Lazarus/LCL, Win64). Interface em src\MainForm.pas e
  vizinhas; núcleo em src\DiskSource.pas, SectorCache, Templates.* etc. }

{$mode delphi}{$H+}

uses
  Interfaces, // widgetset do LCL (win32/win64)
  Forms, SysUtils, Translations,
  UI.Contracts, UI.Dialogs, HexView, DataInspector, TemplatePanel,
  WelcomePage, MainForm,
  // núcleo
  DiskApi, SectorDevice, SectorCache, DiskSource, DiskEnum, DemoDisk,
  EditBuffer, Navigation, SectorBackup, SearchEngine, Volumes,
  Templates.Core, Templates.MBR, Templates.GPT, Templates.NTFS, Templates.FAT,
  Templates.Registry;

{$R *.res}

{ Textos padrão do LCL (Sim/Não, Informação...) em português.
  Procura languages\ ao lado do .exe ou na pasta acima (bin\..\languages). }
procedure TranslateLCL;
const
  PO = 'languages' + PathDelim + 'lclstrconsts.pt_BR.po';
var
  Dir: string;
begin
  Dir := ExtractFilePath(ParamStr(0));
  if FileExists(Dir + PO) then
    TranslateUnitResourceStrings('LCLStrConsts', Dir + PO)
  else if FileExists(Dir + '..' + PathDelim + PO) then
    TranslateUnitResourceStrings('LCLStrConsts', Dir + '..' + PathDelim + PO);
end;

begin
  RequireDerivedFormResource := False;   // os forms são montados em código
  TranslateLCL;
  Application.Scaled := True;
  Application.Title := 'Disk Editor';
  Application.Initialize;
  Application.CreateForm(TMainForm, FrmMain);
  Application.Run;
end.
