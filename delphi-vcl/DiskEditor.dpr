program DiskEditor;

{ Disk Editor - interface (VCL). Alvo: Win64, Delphi 12 Athens / 13 Florence.
  Roda com dados de demonstração (src\UI.Mock.pas) até o backend existir. }

uses
  Vcl.Forms,
  UI.Contracts in 'src\UI.Contracts.pas',
  UI.Mock in 'src\UI.Mock.pas',
  UI.Dialogs in 'src\UI.Dialogs.pas',
  HexView in 'src\HexView.pas',
  DataInspector in 'src\DataInspector.pas',
  TemplatePanel in 'src\TemplatePanel.pas',
  WelcomePage in 'src\WelcomePage.pas',
  MainForm in 'src\MainForm.pas' {MainForm};

{$R *.res}

begin
  ReportMemoryLeaksOnShutdown := DebugHook <> 0;
  Application.Initialize;
  Application.MainFormOnTaskbar := True;
  Application.Title := 'Disk Editor';
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
