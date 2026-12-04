unit MainForm;

{ Tela principal: menus, barra de ferramentas, Templates e Data Inspector
  à esquerda, uma aba por disco no centro e a barra de status embaixo.
  Os controles são criados em código (o .dfm só guarda o form vazio).

  PONTOS DE INTEGRAÇÃO COM O BACKEND (hoje ligados a UI.Mock):
    CreateSourceFor  -> fábrica de IDiskSource (DiskSource.pas)
    ListDisks        -> enumeração de discos/volumes
    TDiskTab.Create  -> EditBuffer.pas e Navigation.pas
    RunSearch        -> SearchEngine.pas
    DoSave           -> backup, lock do volume, gravação e releitura }

interface

uses
  Winapi.Windows, Winapi.Messages, System.SysUtils, System.Classes,
  System.Math, System.IniFiles, System.Generics.Collections, System.Actions,
  System.UITypes, Vcl.Graphics, Vcl.Controls, Vcl.Forms, Vcl.Dialogs,
  Vcl.ExtCtrls, Vcl.ComCtrls, Vcl.Menus, Vcl.ActnList, Vcl.ToolWin,
  Vcl.StdCtrls, Vcl.Clipbrd,
  UI.Contracts, UI.Mock, UI.Dialogs, HexView, DataInspector, TemplatePanel,
  WelcomePage;

type
  { Uma aba por disco, volume ou imagem aberta. }
  TDiskTab = class(TTabSheet)
  public
    Hex: THexView;
    Source: IDiskSource;
    Edits: IEditBuffer;
    Nav: INavigation;
    Info: TDiskInfo;
    LastTemplate: string;
    TemplateBase: Int64;
    ClusterBase: Int64;     // offset do cluster 0 (-1 = desconhecido)
    ClusterSize: Int64;
    constructor CreateTab(APages: TPageControl; const ASource: IDiskSource;
      const AInfo: TDiskInfo);
    function IsModified: Boolean;
  end;

  TMainForm = class(TForm)
    procedure FormCreate(Sender: TObject);
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
  private
    FActions: TActionList;
    actOpenImage, actCloseTab, actSave, actRestoreBackup, actExit,
    actEditMode, actUndo, actRedo, actCopyHex, actCopyText, actCopyPascal,
    actCopyC, actPasteHex, actFill, actSelectSector,
    actFind, actFindNext,
    actBack, actForward, actGoOffset, actGoSector, actGoCluster,
    actAscii, actUnicode, actOffsetHex, actRow16, actRow32,
    actAbout: TAction;
    FMenu: TMainMenu;
    FToolBar: TToolBar;
    FNavMenu: TPopupMenu;
    FNavTargets: TList<Int64>;
    FHexPopup: TPopupMenu;
    FTplSubMenu: TMenuItem;
    FLeft: TPanel;
    FLeftSplitter, FInspSplitter: TSplitter;
    FInspPanel: TPanel;
    FTemplates: TTemplatePanel;
    FInspector: TDataInspector;
    FPages: TPageControl;
    FWelcomeTab: TTabSheet;
    FWelcome: TWelcomePage;
    FStatus: TStatusBar;
    FTemplateList: TArray<ITemplate>;
    FSearch: TSearchOptions;
    FHasSearched: Boolean;
    // montagem
    function Act(const ACaption, AHint, AShortCut: string; AExec: TNotifyEvent): TAction;
    procedure CreateActions;
    procedure CreateMenus;
    procedure CreateToolBar;
    procedure CreatePanels;
    function HeaderPanel(AParent: TWinControl; const ACaption: string): TPanel;
    procedure LoadLayout;
    procedure SaveLayout;
    function LayoutFile: string;
    // estado
    function ActiveTab: TDiskTab;
    function ActiveHex: THexView;
    procedure ActionsUpdate(Action: TBasicAction; var Handled: Boolean);
    procedure UpdateStatus;
    procedure UpdateInspector;
    procedure StatusDrawPanel(StatusBar: TStatusBar; Panel: TStatusPanel; const Rect: TRect);
    procedure PageChange(Sender: TObject);
    // disco
    function ListDisks: TArray<TDiskInfo>;
    function CreateSourceFor(const Disk: TDiskInfo): IDiskSource;
    procedure OpenSource(const ASource: IDiskSource; const AInfo: TDiskInfo);
    procedure WelcomeOpenDisk(Sender: TObject; const Disk: TDiskInfo);
    procedure WelcomeRefresh(Sender: TObject);
    function ConfirmDiscard(Tab: TDiskTab): Boolean;
    procedure DetectVolume(Tab: TDiskTab; Base: Int64);
    // eventos do hex view e dos templates
    procedure HexCursorMove(Sender: TObject);
    procedure HexSelectionChange(Sender: TObject);
    function TemplateRead(Off: Int64; Count: Integer; out Data: TBytes): Boolean;
    procedure TemplateSelectField(Sender: TObject; AbsStart: Int64; Len: Integer);
    procedure TemplateLink(Sender: TObject; Target: Int64);
    procedure TemplateApplied(Sender: TObject);
    procedure JumpTo(Off: Int64);
    procedure ApplyTemplateHere(Sender: TObject);
    procedure NavMenuPopup(Sender: TObject);
    procedure NavButtonClick(Sender: TObject);
    procedure NavItemClick(Sender: TObject);
    procedure FillNavMenu(Items: TMenuItem);
    procedure AddTemplateLinks(Parent: TMenuItem; const TplName: string; Offset: Int64);
    procedure RunSearch;
    procedure DoSave;
    procedure WriteLog(Tab: TDiskTab; const Changes: TArray<TSectorChange>);
    // ações
    procedure DoOpenImage(Sender: TObject);
    procedure DoCloseTab(Sender: TObject);
    procedure DoSaveClick(Sender: TObject);
    procedure DoRestoreBackup(Sender: TObject);
    procedure DoExitApp(Sender: TObject);
    procedure DoEditMode(Sender: TObject);
    procedure DoUndo(Sender: TObject);
    procedure DoRedo(Sender: TObject);
    procedure DoCopy(Sender: TObject);
    procedure DoPasteHex(Sender: TObject);
    procedure DoFill(Sender: TObject);
    procedure DoSelectSector(Sender: TObject);
    procedure DoFind(Sender: TObject);
    procedure DoFindNext(Sender: TObject);
    procedure DoBack(Sender: TObject);
    procedure DoForward(Sender: TObject);
    procedure DoGoOffset(Sender: TObject);
    procedure DoGoSector(Sender: TObject);
    procedure DoGoCluster(Sender: TObject);
    procedure DoToggleView(Sender: TObject);
    procedure DoRowWidth(Sender: TObject);
    procedure DoAbout(Sender: TObject);
  public
    destructor Destroy; override;
  end;

var
  MainForm: TMainForm;

implementation

{$R *.dfm}

const
  { Cores dos campos do template no hex view (tons claros, como na MBR da imagem 2). }
  FIELD_COLORS: array[0..5] of TColor = (
    $00D8F0FF, $00D8FFE0, $00FFE8D0, $00F0D8FF, $00D0FFFF, $00E8E8E8);

  SP_SECTOR = 0;
  SP_OFFSET = 1;
  SP_SELECTION = 2;
  SP_MODE = 3;
  SP_DISK = 4;

{ TDiskTab }

constructor TDiskTab.CreateTab(APages: TPageControl; const ASource: IDiskSource;
  const AInfo: TDiskInfo);
begin
  inherited Create(APages);
  PageControl := APages;
  Source := ASource;
  Info := AInfo;
  Caption := ASource.DisplayName;
  Edits := TMockEditBuffer.Create;      // backend: EditBuffer.pas
  Nav := TMockNavigation.Create;        // backend: Navigation.pas
  ClusterBase := -1;
  Hex := THexView.Create(Self);
  Hex.Parent := Self;
  Hex.Align := alClient;
  Hex.EditBuffer := Edits;
  Hex.Source := ASource;
end;

function TDiskTab.IsModified: Boolean;
begin
  Result := Edits.ModifiedCount > 0;
end;

{ TMainForm: montagem }

procedure TMainForm.FormCreate(Sender: TObject);
begin
  Caption := 'Disk Editor';
  FNavTargets := TList<Int64>.Create;
  FTemplateList := MockTemplates;        // backend: Templates.*.pas
  FSearch.Kind := skHex;
  FSearch.Text := '55 AA';
  CreateActions;
  CreateMenus;
  CreatePanels;
  CreateToolBar;
  FWelcome.SetDisks(ListDisks);
  LoadLayout;
  UpdateStatus;
end;

function TMainForm.Act(const ACaption, AHint, AShortCut: string;
  AExec: TNotifyEvent): TAction;
begin
  Result := TAction.Create(FActions);
  Result.ActionList := FActions;
  Result.Caption := ACaption;
  Result.Hint := AHint;
  if AShortCut <> '' then
    Result.ShortCut := TextToShortCut(AShortCut);
  Result.OnExecute := AExec;
end;

procedure TMainForm.CreateActions;
begin
  FActions := TActionList.Create(Self);
  FActions.OnUpdate := ActionsUpdate;

  actOpenImage := Act('Abrir arquivo-imagem...', 'Abrir .img, .dd ou .bin', 'Ctrl+O', DoOpenImage);
  actCloseTab := Act('Fechar aba', 'Fechar o disco atual', 'Ctrl+W', DoCloseTab);
  actSave := Act('Salvar', 'Revisar e gravar as alterações', 'Ctrl+S', DoSaveClick);
  actRestoreBackup := Act('Restaurar backup...', 'Carregar um backup .dbk como alterações pendentes', '', DoRestoreBackup);
  actExit := Act('Sair', '', '', DoExitApp);

  actEditMode := Act('Editar', 'Ativar/desativar a edição', 'F2', DoEditMode);
  actEditMode.AutoCheck := False;
  actUndo := Act('Desfazer', '', 'Ctrl+Z', DoUndo);
  actRedo := Act('Refazer', '', 'Ctrl+Y', DoRedo);
  actCopyHex := Act('Copiar como hex', '', 'Ctrl+C', DoCopy);
  actCopyHex.Tag := Ord(cfHex);
  actCopyText := Act('Copiar como texto', '', 'Ctrl+Shift+C', DoCopy);
  actCopyText.Tag := Ord(cfText);
  actCopyPascal := Act('Copiar como array Pascal', '', '', DoCopy);
  actCopyPascal.Tag := Ord(cfPascal);
  actCopyC := Act('Copiar como array C', '', '', DoCopy);
  actCopyC.Tag := Ord(cfC);
  actPasteHex := Act('Colar hex', 'Sobrescrever a partir do cursor', 'Ctrl+V', DoPasteHex);
  actFill := Act('Preencher seleção...', '', '', DoFill);
  actSelectSector := Act('Selecionar setor', 'Selecionar o setor do cursor', 'Ctrl+A', DoSelectSector);

  actFind := Act('Buscar...', 'Buscar hex ou texto', 'Ctrl+F', DoFind);
  actFindNext := Act('Buscar próximo', '', 'F3', DoFindNext);

  actBack := Act('Voltar', 'Posição anterior', 'Alt+Left', DoBack);
  actForward := Act('Avançar', 'Próxima posição', 'Alt+Right', DoForward);
  actGoOffset := Act('Ir para offset...', '', 'Ctrl+G', DoGoOffset);
  actGoSector := Act('Ir para setor...', 'Ir para um LBA', 'Ctrl+L', DoGoSector);
  actGoCluster := Act('Ir para cluster...', 'Só dentro de um volume reconhecido', 'Ctrl+K', DoGoCluster);

  actAscii := Act('ASCII', 'Mostrar coluna ASCII', '', DoToggleView);
  actAscii.Checked := True;
  actUnicode := Act('Unicode', 'Mostrar coluna Unicode (UTF-16LE)', '', DoToggleView);
  actUnicode.Checked := True;
  actOffsetHex := Act('Offset em hexadecimal', '', '', DoToggleView);
  actOffsetHex.Checked := True;
  actRow16 := Act('16 bytes por linha', '', '', DoRowWidth);
  actRow16.Tag := 16;
  actRow16.GroupIndex := 1;
  actRow16.Checked := True;
  actRow32 := Act('32 bytes por linha', '', '', DoRowWidth);
  actRow32.Tag := 32;
  actRow32.GroupIndex := 1;

  actAbout := Act('Sobre...', '', '', DoAbout);
end;

procedure TMainForm.CreateMenus;

  function Top(const ACaption: string): TMenuItem;
  begin
    Result := TMenuItem.Create(FMenu);
    Result.Caption := ACaption;
    FMenu.Items.Add(Result);
  end;

  procedure Add(AParent: TMenuItem; AAction: TAction);
  var
    M: TMenuItem;
  begin
    M := TMenuItem.Create(AParent);
    M.Action := AAction;
    AParent.Add(M);
  end;

  procedure Sep(AParent: TMenuItem);
  begin
    AParent.Add(NewLine);
  end;

var
  M, Sub: TMenuItem;
  I: Integer;
begin
  FMenu := TMainMenu.Create(Self);
  Menu := FMenu;

  M := Top('&Arquivo');
  Add(M, actOpenImage); Add(M, actCloseTab); Sep(M);
  Add(M, actSave); Add(M, actRestoreBackup); Sep(M);
  Add(M, actExit);

  M := Top('&Editar');
  Add(M, actEditMode); Sep(M);
  Add(M, actUndo); Add(M, actRedo); Sep(M);
  Add(M, actCopyHex); Add(M, actCopyText); Add(M, actCopyPascal); Add(M, actCopyC);
  Add(M, actPasteHex); Add(M, actFill); Sep(M);
  Add(M, actSelectSector); Sep(M);
  Add(M, actFind); Add(M, actFindNext);

  M := Top('E&xibir');
  Add(M, actAscii); Add(M, actUnicode); Add(M, actOffsetHex); Sep(M);
  Add(M, actRow16); Add(M, actRow32);

  M := Top('&Navegar');
  Add(M, actBack); Add(M, actForward); Sep(M);
  Add(M, actGoOffset); Add(M, actGoSector); Add(M, actGoCluster); Sep(M);
  Sub := TMenuItem.Create(M);
  Sub.Caption := 'Estruturas';
  Sub.OnClick := NavMenuPopup;   // reconstrói ao abrir
  Sub.Add(NewItem('(abra um disco)', 0, False, False, nil, 0, ''));
  M.Add(Sub);

  M := Top('Aj&uda');
  Add(M, actAbout);

  // menu do botão Navegar
  FNavMenu := TPopupMenu.Create(Self);
  FNavMenu.OnPopup := NavMenuPopup;

  // menu de contexto do hex view
  FHexPopup := TPopupMenu.Create(Self);
  Add(FHexPopup.Items, actCopyHex); Add(FHexPopup.Items, actCopyText);
  Add(FHexPopup.Items, actCopyPascal); Add(FHexPopup.Items, actCopyC);
  Sep(FHexPopup.Items);
  Add(FHexPopup.Items, actPasteHex); Add(FHexPopup.Items, actFill);
  Add(FHexPopup.Items, actSelectSector);
  Sep(FHexPopup.Items);
  FTplSubMenu := TMenuItem.Create(FHexPopup);
  FTplSubMenu.Caption := 'Aplicar template aqui';
  FHexPopup.Items.Add(FTplSubMenu);
  for I := 0 to High(FTemplateList) do
  begin
    Sub := TMenuItem.Create(FTplSubMenu);
    Sub.Caption := FTemplateList[I].Name;
    Sub.Tag := I;
    Sub.OnClick := ApplyTemplateHere;
    FTplSubMenu.Add(Sub);
  end;
end;

procedure TMainForm.CreateToolBar;

  function AddBtn(AAction: TAction; AStyle: TToolButtonStyle = tbsButton): TToolButton;
  begin
    Result := TToolButton.Create(FToolBar);
    Result.Left := 30000;          // garante que entra no fim da barra
    Result.Parent := FToolBar;
    Result.Style := AStyle;
    if AAction <> nil then
      Result.Action := AAction;
  end;

  procedure AddSep;
  begin
    AddBtn(nil, tbsSeparator).Width := 8;
  end;

var
  Nav: TToolButton;
begin
  FToolBar := TToolBar.Create(Self);
  FToolBar.Parent := Self;
  FToolBar.Align := alTop;
  FToolBar.ShowCaptions := True;
  FToolBar.AutoSize := True;
  FToolBar.ButtonHeight := 30;
  FToolBar.ShowHint := True;
  FToolBar.Indent := 4;

  AddBtn(actSave);
  AddSep;
  AddBtn(actBack);
  AddBtn(actForward);
  AddSep;
  AddBtn(actEditMode, tbsCheck);
  AddSep;
  AddBtn(actFind);
  Nav := AddBtn(nil, tbsDropDown);
  Nav.Caption := 'Navegar';
  Nav.Hint := 'Saltar para MBR, GPT, partições, boot sector, MFT...';
  Nav.DropdownMenu := FNavMenu;
  Nav.OnClick := NavButtonClick;
  AddBtn(actGoOffset);
  AddBtn(actGoSector);
  AddSep;
  AddBtn(actAscii, tbsCheck);
  AddBtn(actUnicode, tbsCheck);
end;

function TMainForm.HeaderPanel(AParent: TWinControl; const ACaption: string): TPanel;
begin
  Result := TPanel.Create(Self);
  Result.Parent := AParent;
  Result.Align := alTop;
  Result.Height := 22;
  Result.Caption := '  ' + ACaption;
  Result.Alignment := taLeftJustify;
  Result.BevelOuter := bvNone;
  Result.ParentBackground := False;
  Result.Color := $00EAD9C8;
  Result.Font.Style := [fsBold];
end;

procedure TMainForm.CreatePanels;
const
  PANEL_WIDTHS: array[0..4] of Integer = (150, 230, 170, 150, 300);
var
  P: TStatusPanel;
  I: Integer;
begin
  FStatus := TStatusBar.Create(Self);
  FStatus.Parent := Self;
  FStatus.Align := alBottom;
  for I := Low(PANEL_WIDTHS) to High(PANEL_WIDTHS) do
  begin
    P := FStatus.Panels.Add;
    P.Width := PANEL_WIDTHS[I];
  end;
  FStatus.Panels[SP_MODE].Style := psOwnerDraw;
  FStatus.OnDrawPanel := StatusDrawPanel;

  FLeft := TPanel.Create(Self);
  FLeft.Parent := Self;
  FLeft.Align := alLeft;
  FLeft.Width := 420;
  FLeft.BevelOuter := bvNone;
  FLeft.ShowCaption := False;

  // Data Inspector embaixo
  FInspPanel := TPanel.Create(Self);
  FInspPanel.Parent := FLeft;
  FInspPanel.Align := alBottom;
  FInspPanel.Height := 340;
  FInspPanel.BevelOuter := bvNone;
  FInspPanel.ShowCaption := False;
  HeaderPanel(FInspPanel, 'Data Inspector');
  FInspector := TDataInspector.Create(Self);
  FInspector.Parent := FInspPanel;
  FInspector.Align := alClient;

  FInspSplitter := TSplitter.Create(Self);
  FInspSplitter.Parent := FLeft;
  FInspSplitter.Align := alBottom;
  FInspSplitter.Top := FInspPanel.Top - 5;
  FInspSplitter.Height := 5;
  FInspSplitter.MinSize := 120;
  FInspSplitter.ResizeStyle := rsUpdate;

  // Templates em cima
  HeaderPanel(FLeft, 'Templates');
  FTemplates := TTemplatePanel.Create(Self);
  FTemplates.Parent := FLeft;
  FTemplates.Align := alClient;
  FTemplates.SetTemplates(FTemplateList);
  FTemplates.Reader := TemplateRead;
  FTemplates.OnSelectField := TemplateSelectField;
  FTemplates.OnLink := TemplateLink;
  FTemplates.OnApplied := TemplateApplied;

  FLeftSplitter := TSplitter.Create(Self);
  FLeftSplitter.Parent := Self;
  FLeftSplitter.Align := alLeft;
  FLeftSplitter.Left := FLeft.Left + FLeft.Width + 1;
  FLeftSplitter.Width := 5;
  FLeftSplitter.MinSize := 200;
  FLeftSplitter.ResizeStyle := rsUpdate;

  FPages := TPageControl.Create(Self);
  FPages.Parent := Self;
  FPages.Align := alClient;
  FPages.OnChange := PageChange;

  FWelcomeTab := TTabSheet.Create(FPages);
  FWelcomeTab.PageControl := FPages;
  FWelcomeTab.Caption := 'Welcome';
  FWelcome := TWelcomePage.Create(Self);
  FWelcome.Parent := FWelcomeTab;
  FWelcome.Align := alClient;
  FWelcome.OnOpenDisk := WelcomeOpenDisk;
  FWelcome.OnOpenImage := DoOpenImage;
  FWelcome.OnRefresh := WelcomeRefresh;
end;

{ ---- layout salvo ---- }

function TMainForm.LayoutFile: string;
begin
  Result := IncludeTrailingPathDelimiter(GetEnvironmentVariable('APPDATA')) +
    'DiskEditor\layout.ini';
end;

procedure TMainForm.LoadLayout;
var
  Ini: TMemIniFile;
  R: TRect;
begin
  Width := 1280;
  Height := 820;
  if not FileExists(LayoutFile) then Exit;
  Ini := TMemIniFile.Create(LayoutFile);
  try
    R := Rect(Ini.ReadInteger('Window', 'Left', Left), Ini.ReadInteger('Window', 'Top', Top),
      0, 0);
    R.Width := Ini.ReadInteger('Window', 'Width', Width);
    R.Height := Ini.ReadInteger('Window', 'Height', Height);
    // só restaura se a janela continuar visível em algum monitor
    if Screen.MonitorFromRect(R, mdNull) <> nil then
    begin
      Position := poDesigned;
      BoundsRect := R;
    end;
    if Ini.ReadBool('Window', 'Maximized', False) then
      WindowState := wsMaximized;
    FLeft.Width := Ini.ReadInteger('Panels', 'LeftWidth', FLeft.Width);
    FInspPanel.Height := Ini.ReadInteger('Panels', 'InspectorHeight', FInspPanel.Height);
    actAscii.Checked := Ini.ReadBool('View', 'Ascii', True);
    actUnicode.Checked := Ini.ReadBool('View', 'Unicode', True);
    actOffsetHex.Checked := Ini.ReadBool('View', 'OffsetHex', True);
    if Ini.ReadInteger('View', 'BytesPerRow', 16) = 32 then
      actRow32.Checked := True;
  finally
    Ini.Free;
  end;
end;

procedure TMainForm.SaveLayout;
var
  Ini: TMemIniFile;
  WP: TWindowPlacement;
begin
  try
    ForceDirectories(ExtractFilePath(LayoutFile));
    Ini := TMemIniFile.Create(LayoutFile);
    try
      WP.length := SizeOf(WP);
      GetWindowPlacement(Handle, @WP);   // posição "normal", mesmo maximizada
      Ini.WriteInteger('Window', 'Left', WP.rcNormalPosition.Left);
      Ini.WriteInteger('Window', 'Top', WP.rcNormalPosition.Top);
      Ini.WriteInteger('Window', 'Width', WP.rcNormalPosition.Width);
      Ini.WriteInteger('Window', 'Height', WP.rcNormalPosition.Height);
      Ini.WriteBool('Window', 'Maximized', WindowState = wsMaximized);
      Ini.WriteInteger('Panels', 'LeftWidth', FLeft.Width);
      Ini.WriteInteger('Panels', 'InspectorHeight', FInspPanel.Height);
      Ini.WriteBool('View', 'Ascii', actAscii.Checked);
      Ini.WriteBool('View', 'Unicode', actUnicode.Checked);
      Ini.WriteBool('View', 'OffsetHex', actOffsetHex.Checked);
      Ini.WriteInteger('View', 'BytesPerRow', IfThen(actRow32.Checked, 32, 16));
      Ini.UpdateFile;
    finally
      Ini.Free;
    end;
  except
    // falhar ao salvar o layout não deve impedir o fechamento
  end;
end;

{ ---- estado ---- }

function TMainForm.ActiveTab: TDiskTab;
begin
  if (FPages <> nil) and (FPages.ActivePage is TDiskTab) then
    Result := TDiskTab(FPages.ActivePage)
  else
    Result := nil;
end;

function TMainForm.ActiveHex: THexView;
var
  T: TDiskTab;
begin
  T := ActiveTab;
  if T <> nil then Result := T.Hex else Result := nil;
end;

procedure TMainForm.ActionsUpdate(Action: TBasicAction; var Handled: Boolean);
var
  T: TDiskTab;
  HasTab, Ed: Boolean;
begin
  T := ActiveTab;
  HasTab := T <> nil;
  Ed := HasTab and T.Hex.EditMode;
  actCloseTab.Enabled := HasTab;
  actSave.Enabled := HasTab and T.IsModified;
  actRestoreBackup.Enabled := HasTab and not T.Source.IsReadOnly;
  actEditMode.Enabled := HasTab;
  actEditMode.Checked := Ed;
  actUndo.Enabled := Ed and T.Edits.CanUndo;
  actRedo.Enabled := Ed and T.Edits.CanRedo;
  actCopyHex.Enabled := HasTab;
  actCopyText.Enabled := HasTab;
  actCopyPascal.Enabled := HasTab;
  actCopyC.Enabled := HasTab;
  actPasteHex.Enabled := Ed;
  actFill.Enabled := Ed;
  actSelectSector.Enabled := HasTab;
  actFind.Enabled := HasTab;
  actFindNext.Enabled := HasTab and FHasSearched;
  actBack.Enabled := HasTab and T.Nav.CanBack;
  actForward.Enabled := HasTab and T.Nav.CanForward;
  actGoOffset.Enabled := HasTab;
  actGoSector.Enabled := HasTab;
  actGoCluster.Enabled := HasTab;
  Handled := True;
end;

procedure TMainForm.UpdateStatus;
var
  T: TDiskTab;
  Off: Int64;
  SS: Cardinal;
begin
  T := ActiveTab;
  if T = nil then
  begin
    FStatus.Panels[SP_SECTOR].Text := '';
    FStatus.Panels[SP_OFFSET].Text := '';
    FStatus.Panels[SP_SELECTION].Text := '';
    FStatus.Panels[SP_MODE].Text := '';
    FStatus.Panels[SP_DISK].Text := '';
    Exit;
  end;
  Off := T.Hex.CursorPos;
  SS := Max(1, T.Source.SectorSize);
  FStatus.Panels[SP_SECTOR].Text := Format('Setor: %.0n', [Off div SS * 1.0]);
  FStatus.Panels[SP_OFFSET].Text := Format('Offset: %s (%d)', [IntToHex(Off, 1), Off]);
  if T.Hex.HasSelection then
    FStatus.Panels[SP_SELECTION].Text := Format('Seleção: %.0n bytes', [T.Hex.SelLength * 1.0])
  else
    FStatus.Panels[SP_SELECTION].Text := '';
  if T.Hex.EditMode then
    FStatus.Panels[SP_MODE].Text := Format('Edição (%d alterados)', [T.Edits.ModifiedCount])
  else
    FStatus.Panels[SP_MODE].Text := 'Somente leitura';
  FStatus.Panels[SP_DISK].Text := Format('%s  %s  setor %d B', [T.Info.Path,
    FormatSize(T.Source.Size), T.Source.SectorSize]);
  FStatus.Invalidate;
end;

procedure TMainForm.StatusDrawPanel(StatusBar: TStatusBar; Panel: TStatusPanel;
  const Rect: TRect);
var
  C: TCanvas;
  R: TRect;
begin
  C := StatusBar.Canvas;
  R := Rect;
  if Panel.Text.StartsWith('Edição') then
  begin
    C.Brush.Color := $003030D0;   // vermelho: modo perigoso
    C.Font.Color := clWhite;
    C.Font.Style := [fsBold];
  end
  else
  begin
    C.Brush.Color := StatusBar.Color;
    C.Font.Color := clWindowText;
    C.Font.Style := [];
  end;
  C.FillRect(R);
  InflateRect(R, -4, 0);
  DrawText(C.Handle, PChar(Panel.Text), -1, R, DT_SINGLELINE or DT_VCENTER or DT_LEFT);
end;

procedure TMainForm.UpdateInspector;
var
  H: THexView;
  Data: TBytes;
  Ok: Boolean;
begin
  H := ActiveHex;
  if H = nil then
  begin
    FInspector.Clear;
    Exit;
  end;
  Ok := H.ReadAt(H.CursorPos, 16, Data);
  FInspector.ShowBytes(Data, Ok);
end;

procedure TMainForm.PageChange(Sender: TObject);
var
  T: TDiskTab;
begin
  T := ActiveTab;
  if T = nil then
    FTemplates.Clear
  else
  begin
    FTemplates.SectorSize := T.Source.SectorSize;
    if T.LastTemplate <> '' then
      FTemplates.ApplyAt(T.TemplateBase, T.LastTemplate)
    else
      FTemplates.Clear;
    if T.Hex.CanFocus then
      T.Hex.SetFocus;
  end;
  UpdateStatus;
  UpdateInspector;
end;

{ ---- discos ---- }

function TMainForm.ListDisks: TArray<TDiskInfo>;
begin
  Result := MockListDisks;   // backend: PhysicalDrive0..31 / WMI + volumes
end;

function TMainForm.CreateSourceFor(const Disk: TDiskInfo): IDiskSource;
begin
  // backend: TPhysicalDiskSource / TVolumeSource (DiskSource.pas)
  if Disk.Scheme = '-' then
    Result := TMockDiskSource.Create(Disk.Path, Disk.Size, Int64(2048) * 512)
  else
    Result := TMockDiskSource.Create(Disk.Path, Disk.Size);
end;

procedure TMainForm.WelcomeRefresh(Sender: TObject);
begin
  FWelcome.SetDisks(ListDisks);
end;

procedure TMainForm.WelcomeOpenDisk(Sender: TObject; const Disk: TDiskInfo);
begin
  try
    OpenSource(CreateSourceFor(Disk), Disk);
  except
    on E: Exception do
      MessageDlg(Format('Não foi possível abrir %s:'#13#10'%s', [Disk.Path, E.Message]),
        mtError, [mbOK], 0);
  end;
end;

procedure TMainForm.OpenSource(const ASource: IDiskSource; const AInfo: TDiskInfo);
var
  I: Integer;
  T: TDiskTab;
  Boot: TBytes;
begin
  // mesmo disco já aberto: só ativa a aba
  for I := 0 to FPages.PageCount - 1 do
    if (FPages.Pages[I] is TDiskTab) and
      SameText(TDiskTab(FPages.Pages[I]).Info.Path, AInfo.Path) then
    begin
      FPages.ActivePageIndex := I;
      PageChange(nil);
      Exit;
    end;

  T := TDiskTab.CreateTab(FPages, ASource, AInfo);
  T.Hex.ShowAscii := actAscii.Checked;
  T.Hex.ShowUnicode := actUnicode.Checked;
  T.Hex.OffsetHex := actOffsetHex.Checked;
  T.Hex.BytesPerRow := IfThen(actRow32.Checked, 32, 16);
  T.Hex.PopupMenu := FHexPopup;
  T.Hex.OnCursorMove := HexCursorMove;
  T.Hex.OnSelectionChange := HexSelectionChange;
  FPages.ActivePage := T;
  FTemplates.SectorSize := ASource.SectorSize;

  // template automático: disco -> MBR no LBA 0; volume/imagem -> boot sector
  if T.Hex.ReadAt(0, 512, Boot) and (Length(Boot) >= 512) then
  begin
    if (Boot[3] = Ord('N')) and (Boot[4] = Ord('T')) and (Boot[5] = Ord('F')) and
      (Boot[6] = Ord('S')) then
    begin
      FTemplates.ApplyAt(0, 'NTFS Boot Sector');
      DetectVolume(T, 0);
    end
    else if (Boot[510] = $55) and (Boot[511] = $AA) then
    begin
      FTemplates.ApplyAt(0, 'Master Boot Record');
      if Boot[446 + 4] = $EE then   // MBR protetora: o disco é GPT
        FTemplates.ApplyAt(ASource.SectorSize, 'GPT Header');
    end;
  end;
  PageChange(nil);
end;

function TMainForm.ConfirmDiscard(Tab: TDiskTab): Boolean;
begin
  Result := not Tab.IsModified or
    (MessageDlg(Format('%s tem %d byte(s) alterado(s) e não gravado(s). Descartar?',
      [Tab.Caption, Tab.Edits.ModifiedCount]), mtWarning, [mbYes, mbNo], 0, mbNo) = mrYes);
end;

procedure TMainForm.DetectVolume(Tab: TDiskTab; Base: Int64);
var
  B: TBytes;
  BPS, SPC, Reserved, FATs: Integer;
  SPF: Cardinal;

  function Sig(P: Integer; const S: AnsiString): Boolean;
  var
    K: Integer;
  begin
    for K := 1 to Length(S) do
      if B[P + K - 1] <> Ord(S[K]) then Exit(False);
    Result := True;
  end;

begin
  if not Tab.Hex.ReadAt(Base, 512, B) or (Length(B) < 512) then Exit;
  BPS := B[11] or (B[12] shl 8);
  SPC := B[13];
  if not ((BPS = 512) or (BPS = 1024) or (BPS = 2048) or (BPS = 4096)) or
    (SPC = 0) or (SPC and (SPC - 1) <> 0) then Exit;
  if Sig(3, 'NTFS    ') then
  begin
    Tab.ClusterSize := BPS * SPC;
    Tab.ClusterBase := Base;
  end
  else if Sig(82, 'FAT32   ') then
  begin
    Reserved := B[14] or (B[15] shl 8);
    FATs := B[16];
    SPF := B[36] or (B[37] shl 8) or (B[38] shl 16) or (Cardinal(B[39]) shl 24);
    Tab.ClusterSize := BPS * SPC;
    // o cluster 2 é o primeiro da área de dados
    Tab.ClusterBase := Base + (Int64(Reserved) + Int64(FATs) * SPF) * BPS - 2 * Tab.ClusterSize;
  end;
end;

{ ---- hex view e templates ---- }

procedure TMainForm.HexCursorMove(Sender: TObject);
begin
  UpdateStatus;
  UpdateInspector;
end;

procedure TMainForm.HexSelectionChange(Sender: TObject);
begin
  UpdateStatus;
end;

function TMainForm.TemplateRead(Off: Int64; Count: Integer; out Data: TBytes): Boolean;
var
  H: THexView;
begin
  H := ActiveHex;
  Data := nil;
  Result := (H <> nil) and H.ReadAt(Off, Count, Data) and (Length(Data) = Count);
end;

procedure TMainForm.TemplateSelectField(Sender: TObject; AbsStart: Int64; Len: Integer);
var
  H: THexView;
begin
  H := ActiveHex;
  if H <> nil then
    H.SetSelection(AbsStart, Len);
end;

procedure TMainForm.TemplateLink(Sender: TObject; Target: Int64);
begin
  JumpTo(Target);
end;

procedure TMainForm.TemplateApplied(Sender: TObject);
var
  T: TDiskTab;
  I: Integer;
  N: TTemplateNode;
begin
  T := ActiveTab;
  if (T = nil) or (FTemplates.Root = nil) then Exit;
  T.LastTemplate := FTemplates.Root.Name;
  T.TemplateBase := FTemplates.BaseOffset;
  T.Hex.ClearHighlights;
  for I := 0 to FTemplates.Root.Children.Count - 1 do
  begin
    N := FTemplates.Root.Children[I];
    if N.Size > 0 then
      T.Hex.AddHighlight(FTemplates.BaseOffset + N.Offset, N.Size,
        FIELD_COLORS[I mod Length(FIELD_COLORS)]);
  end;
  if FTemplates.Root.Name.Contains('Boot Sector') and not FTemplates.Root.Invalid then
    DetectVolume(T, FTemplates.BaseOffset);
end;

procedure TMainForm.JumpTo(Off: Int64);
var
  T: TDiskTab;
begin
  T := ActiveTab;
  if T = nil then Exit;
  if (Off < 0) or (Off >= T.Source.Size) then
  begin
    MessageDlg(Format('Destino fora do disco: %d.', [Off]), mtWarning, [mbOK], 0);
    Exit;
  end;
  T.Nav.Push(T.Hex.CursorPos);
  T.Hex.GoToOffset(Off);
  if T.Hex.CanFocus then
    T.Hex.SetFocus;
end;

procedure TMainForm.ApplyTemplateHere(Sender: TObject);
var
  H: THexView;
  Idx: Integer;
begin
  H := ActiveHex;
  Idx := (Sender as TMenuItem).Tag;
  if (H <> nil) and (Idx >= 0) and (Idx <= High(FTemplateList)) then
    FTemplates.ApplyAt(H.CursorPos, FTemplateList[Idx].Name);
end;

{ ---- menu Navegar ---- }

procedure TMainForm.NavButtonClick(Sender: TObject);
var
  Btn: TToolButton;
  Pt: TPoint;
begin
  Btn := Sender as TToolButton;
  Pt := Btn.ClientToScreen(Point(0, Btn.Height));
  FNavMenu.Popup(Pt.X, Pt.Y);
end;

procedure TMainForm.NavMenuPopup(Sender: TObject);
begin
  if Sender is TPopupMenu then
    FillNavMenu(TPopupMenu(Sender).Items)
  else if Sender is TMenuItem then
    FillNavMenu(TMenuItem(Sender));
end;

procedure TMainForm.NavItemClick(Sender: TObject);
var
  Idx: Integer;
begin
  Idx := (Sender as TMenuItem).Tag;
  if (Idx >= 0) and (Idx < FNavTargets.Count) then
    JumpTo(FNavTargets[Idx]);
end;

function AddNavItem(Parent: TMenuItem; const ACaption: string; Tag: Integer;
  OnClick: TNotifyEvent): TMenuItem;
begin
  Result := TMenuItem.Create(Parent);
  Result.Caption := ACaption;
  Result.Tag := Tag;
  Result.OnClick := OnClick;
  Parent.Add(Result);
end;

procedure TMainForm.AddTemplateLinks(Parent: TMenuItem; const TplName: string;
  Offset: Int64);
var
  Tpl, X: ITemplate;
  Data: TBytes;
  Root, N: TTemplateNode;
begin
  Tpl := nil;
  for X in FTemplateList do
    if SameText(X.Name, TplName) then Tpl := X;
  if (Tpl = nil) or not TemplateRead(Offset, Tpl.Size, Data) then Exit;
  try
    Root := Tpl.Parse(Data, Offset);
  except
    Exit;
  end;
  try
    if Root.Invalid then Exit;
    for N in Root.Children do
      if N.Invalid then Exit;   // não é este tipo de estrutura
    for N in Root.Children do
      if N.LinkTarget >= 0 then
        AddNavItem(Parent, N.Name.Replace(' cluster', ''), FNavTargets.Add(N.LinkTarget),
          NavItemClick);
  finally
    Root.Free;
  end;
end;

procedure TMainForm.FillNavMenu(Items: TMenuItem);
var
  T: TDiskTab;
  SS: Int64;
  Tpl, X: ITemplate;
  Data: TBytes;
  Root, Part, N: TTemplateNode;
  Sub: TMenuItem;
  PartNo: Integer;

  procedure AddBootLinks(Parent: TMenuItem; Off: Int64);
  var
    B: ITemplate;
  begin
    for B in FTemplateList do
      if B.Name.Contains('Boot Sector') then
        AddTemplateLinks(Parent, B.Name, Off);
  end;

begin
  Items.Clear;
  FNavTargets.Clear;
  T := ActiveTab;
  if T = nil then
  begin
    AddNavItem(Items, '(abra um disco)', -1, nil).Enabled := False;
    Exit;
  end;
  SS := T.Source.SectorSize;

  if T.Info.Scheme <> '-' then
  begin
    AddNavItem(Items, 'MBR (LBA 0)', FNavTargets.Add(0), NavItemClick);
    AddNavItem(Items, 'Cabeçalho GPT (LBA 1)', FNavTargets.Add(SS), NavItemClick);
    Tpl := nil;
    for X in FTemplateList do
      if X.Name = 'Master Boot Record' then Tpl := X;
    if (Tpl <> nil) and TemplateRead(0, Tpl.Size, Data) then
    begin
      Root := Tpl.Parse(Data, 0);
      try
        PartNo := 0;
        for Part in Root.Children do
          if Part.Name.StartsWith('Partition') then
          begin
            Inc(PartNo);
            for N in Part.Children do
              if (N.LinkTarget > 0) and (N.LinkTarget < T.Source.Size) then
              begin
                if PartNo = 1 then Items.Add(NewLine);
                Sub := AddNavItem(Items, Format('Partição %d', [PartNo]), -1, nil);
                AddNavItem(Sub, Format('Início / boot sector (LBA %d)', [N.LinkTarget div SS]),
                  FNavTargets.Add(N.LinkTarget), NavItemClick);
                AddBootLinks(Sub, N.LinkTarget);
              end;
          end;
      finally
        Root.Free;
      end;
    end;
  end
  else
  begin
    AddNavItem(Items, 'Boot sector (offset 0)', FNavTargets.Add(0), NavItemClick);
    AddBootLinks(Items, 0);
  end;

  Items.Add(NewLine);
  AddNavItem(Items, 'Fim do disco', FNavTargets.Add(T.Source.Size - 1), NavItemClick);
end;

{ ---- arquivo ---- }

procedure TMainForm.DoOpenImage(Sender: TObject);
var
  Dlg: TOpenDialog;
  Src: IDiskSource;
  Info: TDiskInfo;
begin
  Dlg := TOpenDialog.Create(Self);
  try
    Dlg.Title := 'Abrir arquivo-imagem';
    Dlg.Filter := 'Imagens de disco (*.img;*.dd;*.bin;*.raw)|*.img;*.dd;*.bin;*.raw|Todos os arquivos (*.*)|*.*';
    Dlg.Options := Dlg.Options + [ofFileMustExist];
    if not Dlg.Execute then Exit;
    try
      Src := TMockImageFileSource.Create(Dlg.FileName);  // backend: TImageFileSource
    except
      on E: Exception do
      begin
        MessageDlg('Não foi possível abrir o arquivo:'#13#10 + E.Message, mtError, [mbOK], 0);
        Exit;
      end;
    end;
    Info := Default(TDiskInfo);
    Info.Path := Dlg.FileName;
    Info.Model := 'Arquivo-imagem';
    Info.Size := Src.Size;
    Info.SectorSize := Src.SectorSize;
    Info.Scheme := 'imagem';
    OpenSource(Src, Info);
  finally
    Dlg.Free;
  end;
end;

procedure TMainForm.DoCloseTab(Sender: TObject);
var
  T: TDiskTab;
begin
  T := ActiveTab;
  if (T = nil) or not ConfirmDiscard(T) then Exit;
  FTemplates.Clear;
  T.Free;
  PageChange(nil);
end;

procedure TMainForm.DoSaveClick(Sender: TObject);
begin
  DoSave;
end;

procedure TMainForm.DoSave;
var
  T: TDiskTab;
  SS: Cardinal;
  LBAs: TArray<Int64>;
  Changes: TArray<TSectorChange>;
  I: Integer;
  MakeBackup: Boolean;
  Dlg: TSaveDialog;
  Err: string;
begin
  T := ActiveTab;
  if (T = nil) or not T.IsModified then Exit;
  SS := T.Source.SectorSize;

  // 1. lista de setores alterados, com antes/depois
  LBAs := T.Edits.ModifiedSectors(SS);
  SetLength(Changes, Length(LBAs));
  for I := 0 to High(LBAs) do
  begin
    Changes[I].LBA := LBAs[I];
    if not T.Source.ReadBytes(LBAs[I] * SS, SS, Changes[I].Before) or
      (Cardinal(Length(Changes[I].Before)) <> SS) then
    begin
      MessageDlg(Format('O setor %d está ilegível e não pode ser gravado com segurança.',
        [LBAs[I]]), mtError, [mbOK], 0);
      Exit;
    end;
    T.Hex.ReadAt(LBAs[I] * SS, SS, Changes[I].After);
  end;
  if not ReviewChanges(Changes, T.Info.Path, T.Info.IsSystem, MakeBackup) then Exit;

  // 2. backup dos setores originais
  if MakeBackup then
  begin
    Dlg := TSaveDialog.Create(Self);
    try
      Dlg.Title := 'Salvar backup dos setores originais';
      Dlg.Filter := 'Backup de setores (*.dbk)|*.dbk';
      Dlg.DefaultExt := 'dbk';
      Dlg.FileName := Format('backup_%s.dbk', [FormatDateTime('yyyymmdd_hhnnss', Now)]);
      Dlg.Options := Dlg.Options + [ofOverwritePrompt];
      if not Dlg.Execute then Exit;   // sem backup escolhido, nada é gravado
      try
        MockWriteBackup(Dlg.FileName, SS, Changes);
      except
        on E: Exception do
        begin
          MessageDlg('Falha ao salvar o backup. Nada foi gravado no disco.'#13#10 +
            E.Message, mtError, [mbOK], 0);
          Exit;
        end;
      end;
    finally
      Dlg.Free;
    end;
  end;

  // 3-6. lock, gravação de setores inteiros, releitura e unlock (backend)
  Screen.Cursor := crHourGlass;
  try
    if not MockCommit(T.Source, Changes, Err) then
    begin
      MessageDlg('A gravação falhou:'#13#10 + Err, mtError, [mbOK], 0);
      Exit;
    end;
  finally
    Screen.Cursor := crDefault;
  end;
  WriteLog(T, Changes);
  T.Edits.Clear;
  T.Hex.Invalidate;
  UpdateStatus;
  UpdateInspector;
  MessageDlg(Format('%d setor(es) gravado(s) e conferido(s).'#13#10 +
    '(Modo demonstração: o backend ainda não grava no disco.)', [Length(Changes)]),
    mtInformation, [mbOK], 0);
end;

procedure TMainForm.WriteLog(Tab: TDiskTab; const Changes: TArray<TSectorChange>);
var
  F: TextFile;
  Name: string;
  C: TSectorChange;
begin
  Name := IncludeTrailingPathDelimiter(GetEnvironmentVariable('APPDATA')) +
    'DiskEditor\gravacoes.log';
  try
    ForceDirectories(ExtractFilePath(Name));
    AssignFile(F, Name);
    if FileExists(Name) then Append(F) else Rewrite(F);
    try
      for C in Changes do
        Writeln(F, Format('%s;%s;LBA %d;1 setor', [
          FormatDateTime('yyyy-mm-dd hh:nn:ss', Now), Tab.Info.Path, C.LBA]));
    finally
      CloseFile(F);
    end;
  except
    on E: Exception do
      MessageDlg('Não foi possível registrar a gravação no log: ' + E.Message,
        mtWarning, [mbOK], 0);
  end;
end;

procedure TMainForm.DoRestoreBackup(Sender: TObject);
var
  T: TDiskTab;
  Dlg: TOpenDialog;
  Changes: TArray<TSectorChange>;
  SS: Cardinal;
  C: TSectorChange;
  Cur: TBytes;
  I, Count: Integer;
begin
  T := ActiveTab;
  if T = nil then Exit;
  Dlg := TOpenDialog.Create(Self);
  try
    Dlg.Title := 'Restaurar backup';
    Dlg.Filter := 'Backup de setores (*.dbk)|*.dbk';
    if not Dlg.Execute then Exit;
    try
      Changes := MockReadBackup(Dlg.FileName, SS);
    except
      on E: Exception do
      begin
        MessageDlg(E.Message, mtError, [mbOK], 0);
        Exit;
      end;
    end;
  finally
    Dlg.Free;
  end;
  if SS <> T.Source.SectorSize then
  begin
    MessageDlg(Format('O backup usa setores de %d bytes; este disco usa %d.',
      [SS, T.Source.SectorSize]), mtError, [mbOK], 0);
    Exit;
  end;
  for C in Changes do
    if (C.LBA < 0) or ((C.LBA + 1) * SS > T.Source.Size) then
    begin
      MessageDlg(Format('O backup tem o setor %d, fora deste disco.', [C.LBA]),
        mtError, [mbOK], 0);
      Exit;
    end;
  if Length(Changes) = 0 then Exit;
  if MessageDlg(Format('Carregar %d setor(es) do backup como alterações pendentes?'#13#10 +
    'Nada é gravado agora: revise e clique em Salvar.', [Length(Changes)]),
    mtConfirmation, [mbYes, mbNo], 0) <> mrYes then Exit;
  if not T.Hex.EditMode then
  begin
    DoEditMode(nil);
    if not T.Hex.EditMode then Exit;
  end;
  Count := 0;
  for C in Changes do
  begin
    T.Hex.ReadAt(C.LBA * SS, SS, Cur);
    for I := 0 to High(C.After) do
      if (I > High(Cur)) or (Cur[I] <> C.After[I]) then
      begin
        T.Edits.SetByte(C.LBA * SS + I, C.After[I]);
        Inc(Count);
      end;
  end;
  JumpTo(Changes[0].LBA * SS);
  T.Hex.Invalidate;
  UpdateStatus;
  MessageDlg(Format('%d byte(s) diferem do backup e ficaram pendentes (em vermelho).',
    [Count]), mtInformation, [mbOK], 0);
end;

procedure TMainForm.DoExitApp(Sender: TObject);
begin
  Close;
end;

{ ---- edição ---- }

procedure TMainForm.DoEditMode(Sender: TObject);
var
  T: TDiskTab;
begin
  T := ActiveTab;
  if T = nil then Exit;
  if T.Hex.EditMode then
  begin
    if T.IsModified then
    begin
      if MessageDlg('Desativar a edição descarta as alterações não gravadas. Continuar?',
        mtWarning, [mbYes, mbNo], 0, mbNo) <> mrYes then Exit;
      T.Edits.Clear;
    end;
    T.Hex.EditMode := False;   // backend: fechar o handle de escrita
  end
  else
  begin
    if T.Source.IsReadOnly then
    begin
      MessageDlg('Esta origem está aberta em somente leitura e não pode ser editada.',
        mtInformation, [mbOK], 0);
      Exit;
    end;
    if T.Info.IsSystem then
    begin
      if not ConfirmDanger('Ativar edição',
        Format('Você vai ativar a edição de %s. Nada é gravado até você clicar em ' +
        'Salvar e confirmar a revisão.', [T.Info.Path]),
        'Este é o disco onde o Windows está instalado. Um byte errado no setor ' +
        'errado pode impedir o sistema de iniciar ou destruir dados.',
        'Ativar edição') then Exit;
    end
    else if MessageDlg(Format('Ativar a edição de %s?'#13#10 +
      'Nada é gravado até você clicar em Salvar.', [T.Info.Path]),
      mtConfirmation, [mbYes, mbNo], 0) <> mrYes then Exit;
    T.Hex.EditMode := True;    // backend: reabrir com GENERIC_WRITE
  end;
  UpdateStatus;
end;

procedure TMainForm.DoUndo(Sender: TObject);
var
  T: TDiskTab;
begin
  T := ActiveTab;
  if T = nil then Exit;
  T.Edits.Undo;
  T.Hex.Invalidate;
  UpdateStatus;
  UpdateInspector;
end;

procedure TMainForm.DoRedo(Sender: TObject);
var
  T: TDiskTab;
begin
  T := ActiveTab;
  if T = nil then Exit;
  T.Edits.Redo;
  T.Hex.Invalidate;
  UpdateStatus;
  UpdateInspector;
end;

procedure TMainForm.DoCopy(Sender: TObject);
var
  H: THexView;
begin
  // com o foco num campo de texto, Ctrl+C copia o texto normalmente
  if (ActiveControl is TCustomEdit) and ((Sender as TAction) = actCopyHex) then
  begin
    TCustomEdit(ActiveControl).CopyToClipboard;
    Exit;
  end;
  H := ActiveHex;
  if H = nil then Exit;
  try
    H.CopySelection(TCopyFormat((Sender as TAction).Tag));
  except
    on E: Exception do
      MessageDlg(E.Message, mtWarning, [mbOK], 0);
  end;
end;

procedure TMainForm.DoPasteHex(Sender: TObject);
var
  H: THexView;
  N: Integer;
begin
  if ActiveControl is TCustomEdit then
  begin
    TCustomEdit(ActiveControl).PasteFromClipboard;
    Exit;
  end;
  H := ActiveHex;
  if H = nil then Exit;
  try
    N := H.PasteHex(Clipboard.AsText);
    FStatus.Panels[SP_SELECTION].Text := Format('%d byte(s) colados', [N]);
  except
    on E: Exception do
      MessageDlg(E.Message, mtWarning, [mbOK], 0);
  end;
end;

procedure TMainForm.DoFill(Sender: TObject);
var
  H: THexView;
  V: Int64;
begin
  H := ActiveHex;
  if H = nil then Exit;
  V := 0;
  if not AskNumber('Preencher seleção', 'Valor de cada byte (0 a 255; ex.: 0 ou 0xFF):', V) then
    Exit;
  if V > 255 then
  begin
    MessageDlg('O valor precisa estar entre 0 e 255.', mtWarning, [mbOK], 0);
    Exit;
  end;
  try
    H.FillSelection(Byte(V));
  except
    on E: Exception do
      MessageDlg(E.Message, mtWarning, [mbOK], 0);
  end;
end;

procedure TMainForm.DoSelectSector(Sender: TObject);
var
  T: TDiskTab;
  SS: Int64;
begin
  if ActiveControl is TCustomEdit then
  begin
    TCustomEdit(ActiveControl).SelectAll;
    Exit;
  end;
  T := ActiveTab;
  if T = nil then Exit;
  SS := T.Source.SectorSize;
  T.Hex.SetSelection(T.Hex.CursorPos - T.Hex.CursorPos mod SS, SS);
end;

{ ---- busca ---- }

procedure TMainForm.DoFind(Sender: TObject);
begin
  if ActiveTab = nil then Exit;
  if ShowSearchDialog(FSearch) then
  begin
    FHasSearched := True;
    RunSearch;
  end;
end;

procedure TMainForm.DoFindNext(Sender: TObject);
begin
  if FHasSearched then RunSearch;
end;

procedure TMainForm.RunSearch;
var
  T: TDiskTab;
  Src: IDiskSource;
  Pat: TBytes;
  FoldCase, Backward: Boolean;
  Lo, Hi, Start, Found: Int64;
  SS: Int64;
begin
  T := ActiveTab;
  if T = nil then Exit;
  Src := T.Source;
  SS := Src.SectorSize;
  Pat := FSearch.Pattern;
  FoldCase := (FSearch.Kind <> skHex) and not FSearch.CaseSensitive;
  Backward := FSearch.Backward;
  if FSearch.UseRange then
  begin
    Lo := FSearch.FromLBA * SS;
    Hi := (FSearch.ToLBA + 1) * SS;
  end
  else
  begin
    Lo := 0;
    Hi := Src.Size;
  end;
  if Backward then
    Start := T.Hex.CursorPos
  else
    Start := T.Hex.CursorPos + 1;

  // backend: SearchEngine.pas
  Found := RunSearchWithProgress('Buscando...',
    function(const Cancel: PBoolean; const Report: TProc<Double>): Int64
    begin
      Result := MockSearch(Src, Pat, FoldCase, Start, Lo, Hi, Backward, Cancel, Report);
    end);

  if Found >= 0 then
  begin
    JumpTo(Found);
    T.Hex.SetSelection(Found, Length(Pat));
  end
  else if Found = -1 then
    MessageDlg('Padrão não encontrado.', mtInformation, [mbOK], 0);
  // -2: cancelado pelo usuário
end;

{ ---- navegação ---- }

procedure TMainForm.DoBack(Sender: TObject);
var
  T: TDiskTab;
begin
  T := ActiveTab;
  if (T <> nil) and T.Nav.CanBack then
    T.Hex.GoToOffset(T.Nav.Back(T.Hex.CursorPos));
end;

procedure TMainForm.DoForward(Sender: TObject);
var
  T: TDiskTab;
begin
  T := ActiveTab;
  if (T <> nil) and T.Nav.CanForward then
    T.Hex.GoToOffset(T.Nav.Forward(T.Hex.CursorPos));
end;

procedure TMainForm.DoGoOffset(Sender: TObject);
var
  T: TDiskTab;
  V: Int64;
begin
  T := ActiveTab;
  if T = nil then Exit;
  V := T.Hex.CursorPos;
  if AskNumber('Ir para offset', Format('Offset em bytes (0 a %d; decimal ou 0x hex):',
    [T.Source.Size - 1]), V) then
    JumpTo(V);
end;

procedure TMainForm.DoGoSector(Sender: TObject);
var
  T: TDiskTab;
  V, SS: Int64;
begin
  T := ActiveTab;
  if T = nil then Exit;
  SS := T.Source.SectorSize;
  V := T.Hex.CursorPos div SS;
  if AskNumber('Ir para setor', Format('Setor (LBA, 0 a %d):',
    [(T.Source.Size - 1) div SS]), V) then
    JumpTo(V * SS);
end;

procedure TMainForm.DoGoCluster(Sender: TObject);
var
  T: TDiskTab;
  V: Int64;
begin
  T := ActiveTab;
  if T = nil then Exit;
  if (T.ClusterSize = 0) or (T.ClusterBase < 0) then
  begin
    MessageDlg('Cluster só vale dentro de um volume com boot sector reconhecido.'#13#10 +
      'Aplique o template de boot sector (NTFS ou FAT32) no início da partição ' +
      '(menu Navegar > Partição > Início).', mtInformation, [mbOK], 0);
    Exit;
  end;
  V := 0;
  if AskNumber('Ir para cluster', Format('Cluster (volume no offset %d, %d bytes/cluster):',
    [T.ClusterBase, T.ClusterSize]), V) then
    JumpTo(T.ClusterBase + V * T.ClusterSize);
end;

{ ---- exibição ---- }

procedure TMainForm.DoToggleView(Sender: TObject);
var
  A: TAction;
  I: Integer;
  H: THexView;
begin
  A := Sender as TAction;
  A.Checked := not A.Checked;
  for I := 0 to FPages.PageCount - 1 do
    if FPages.Pages[I] is TDiskTab then
    begin
      H := TDiskTab(FPages.Pages[I]).Hex;
      H.ShowAscii := actAscii.Checked;
      H.ShowUnicode := actUnicode.Checked;
      H.OffsetHex := actOffsetHex.Checked;
    end;
end;

procedure TMainForm.DoRowWidth(Sender: TObject);
var
  I: Integer;
begin
  (Sender as TAction).Checked := True;
  for I := 0 to FPages.PageCount - 1 do
    if FPages.Pages[I] is TDiskTab then
      TDiskTab(FPages.Pages[I]).Hex.BytesPerRow := (Sender as TAction).Tag;
end;

procedure TMainForm.DoAbout(Sender: TObject);
begin
  MessageDlg('Disk Editor - interface (VCL)'#13#10#13#10 +
    'Editor de setores para discos físicos, volumes e arquivos-imagem.'#13#10 +
    'Esta versão roda com dados de demonstração (UI.Mock) até o backend ' +
    'ser ligado.', mtInformation, [mbOK], 0);
end;

{ ---- fechamento ---- }

procedure TMainForm.FormCloseQuery(Sender: TObject; var CanClose: Boolean);
var
  I: Integer;
begin
  for I := 0 to FPages.PageCount - 1 do
    if (FPages.Pages[I] is TDiskTab) and not ConfirmDiscard(TDiskTab(FPages.Pages[I])) then
    begin
      FPages.ActivePageIndex := I;
      CanClose := False;
      Exit;
    end;
end;

procedure TMainForm.FormClose(Sender: TObject; var Action: TCloseAction);
begin
  SaveLayout;
end;

destructor TMainForm.Destroy;
begin
  FNavTargets.Free;
  inherited;
end;

end.
