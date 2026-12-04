unit MainForm;

{ Tela principal: menus, barra de ferramentas, Templates e Data Inspector
  à esquerda, uma aba por disco no centro e a barra de status embaixo.
  Os controles são criados em código (não há .lfm).

  Ligação com o núcleo:
    CreateSourceFor / DoOpenImage / DoOpenFile -> TDiskSource (DiskSource, SectorCache)
    ListDisks          -> DiskEnum (PhysicalDrive0..31, volumes, demonstração);
                          DeviceWatch refaz a lista quando um dispositivo
                          é conectado ou removido
    TDiskTab.Phys      -> PhysMap (posição no disco físico de volume e arquivo,
                          mostrada na coluna de offset e na barra de status)
    TDiskTab.CreateTab -> EditBuffer e Navigation
    TDiskTab.Scan      -> Volumes (partições MBR/GPT e boot sectors)
    SearchWorker       -> SearchEngine
    DoSave             -> EditBuffer.CollectChanges + SectorBackup +
                          IWritableSource.Commit (lock, gravação, releitura e unlock) }

{$mode delphi}{$H+}

interface

uses
  LCLType, LCLIntf, SysUtils, Classes, Types, Math, IniFiles,
  Generics.Collections, Graphics, Controls, Forms, Dialogs, ExtCtrls, ComCtrls,
  Menus, ActnList, StdCtrls, Clipbrd,
  UI.Contracts, UI.Dialogs, HexView, DataInspector, TemplatePanel,
  WelcomePage, PhysMap, DeviceWatch;

const
  { SOMENTE VISUALIZAÇÃO. True = só visualizar: somem Editar (F2), Salvar,
    Desfazer/Refazer, Colar hex, Preencher seleção e Restaurar backup, e o
    modo Edição não pode ser ligado. Para reabilitar a edição, troque para
    False e recompile. }
  SOMENTE_VISUALIZACAO: Boolean = False;

  { True: ao abrir uma origem, a edição já vem ativada (sem F2 nem
    confirmação). Exceção: disco e volume do Windows, que continuam pedindo
    F2 com o aviso. Gravar continua exigindo Salvar + revisão. }
  EDICAO_AUTOMATICA: Boolean = True;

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
    // estrutura do disco (relida quando Scanned = False)
    Scanned: Boolean;
    Scheme: string;                  // MBR, GPT ou RAW
    Parts: TArray<TPartitionInfo>;
    PartVols: TArray<TVolumeInfo>;   // volume reconhecido em cada partição
    RootVol: TVolumeInfo;            // volume no offset 0 (volume ou imagem de partição)
    ExtraVol: TVolumeInfo;           // boot sector reconhecido por um template aplicado
    // onde os bytes desta aba estão no disco físico (volume e arquivo comum)
    Phys: TPhysMap;
    constructor CreateTab(APages: TPageControl; const ASource: IDiskSource;
      const AInfo: TDiskInfo);
    { Offset no disco físico (coluna da esquerda do hex view). }
    function DiskAddr(Off: Int64): Int64;
    function IsModified: Boolean;
    { Leitura com as alterações pendentes. }
    function ReadData(Off: Int64; Count: Integer; out Data: TBytes): Boolean;
    procedure Scan;
    { Volume que contém Off (Kind = fsUnknown se nenhum). }
    function VolumeAt(Off: Int64): TVolumeInfo;
    { O volume que contém Off; fora de volume, o único do tipo pedido. }
    function BestVolume(Off: Int64; Kind: TFsKind = fsUnknown): TVolumeInfo;
    function Context(Off: Int64): TTemplateContext;
  end;

  { Item do menu Navegar: onde ir e que template aplicar lá. }
  TNavTarget = record
    Offset: Int64;
    TplOffset: Int64;
    Template: string;
  end;

  TMainForm = class(TForm)
  private
    FActions: TActionList;
    actOpenImage, actOpenFile, actRescan, actCloseTab, actSave, actRestoreBackup, actExit,
    actEditMode, actUndo, actRedo, actCopyHex, actCopyText, actCopyPascal,
    actCopyC, actPasteHex, actFill, actSelectSector,
    actFind, actFindNext,
    actBack, actForward, actGoOffset, actGoSector, actGoCluster, actGoMftRecord,
    actAscii, actUnicode, actOffsetHex, actDiskAddr, actRow16, actRow32,
    actAbout: TAction;
    // detecção automática de discos conectados/removidos
    FDeviceWatch: TDeviceWatch;
    FRescanTimer: TTimer;
    FMenu: TMainMenu;
    FToolBar: TToolBar;
    FNavMenu: TPopupMenu;
    FNavTargets: TList<TNavTarget>;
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
    // parâmetros da busca em andamento (lidos pela thread)
    FSrchSource: IDiskSource;
    FSrchPattern: TBytes;
    FSrchFold, FSrchBackward: Boolean;
    FSrchStart, FSrchLo, FSrchHi: Int64;
    FStarted: Boolean;
    // montagem
    function Act(const ACaption, AHint: string; AShortCut: TShortCut;
      AExec: TNotifyEvent): TAction;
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
    procedure ActionsUpdate(AAction: TBasicAction; var Handled: Boolean);
    procedure UpdateStatus;
    procedure UpdateInspector;
    procedure StatusDrawPanel(StatusBar: TStatusBar; Panel: TStatusPanel; const ARect: TRect);
    procedure PageChange(Sender: TObject);
    // disco
    function ListDisks: TArray<TDiskInfo>;
    function CreateSourceFor(const Disk: TDiskInfo): IDiskSource;
    procedure OpenSource(const ASource: IDiskSource; const AInfo: TDiskInfo);
    procedure WelcomeOpenDisk(Sender: TObject; const Disk: TDiskInfo);
    procedure WelcomeRefresh(Sender: TObject);
    procedure RefreshDiskList(const Reason: string);
    procedure DeviceChanged(Sender: TObject);
    procedure RescanTimerFire(Sender: TObject);
    procedure WelcomeElevate(Sender: TObject);
    { Coluna de offset da aba: posição no disco físico ou offset na origem. }
    procedure ApplyAddressMode(T: TDiskTab);
    function AskElevate(const Why: string): Boolean;
    function ConfirmDiscard(Tab: TDiskTab): Boolean;
    function ConfirmDismount(const Msg: string): Boolean;
    // eventos do hex view e dos templates
    procedure HexCursorMove(Sender: TObject);
    procedure HexSelectionChange(Sender: TObject);
    function TemplateRead(Off: Int64; Count: Integer; out Data: TBytes): Boolean;
    function TemplateContext(Offset: Int64): TTemplateContext;
    procedure TemplateSelectField(Sender: TObject; AbsStart: Int64; Len: Integer);
    procedure TemplateLink(Sender: TObject; Target: Int64);
    procedure TemplateApplied(Sender: TObject);
    function JumpTo(Off: Int64): Boolean;
    procedure ApplyTemplateHere(Sender: TObject);
    procedure NavMenuPopup(Sender: TObject);
    procedure NavButtonClick(Sender: TObject);
    procedure NavItemClick(Sender: TObject);
    function AddNav(Parent: TMenuItem; const ACaption: string; Off: Int64;
      const Tpl: string = ''; TplOff: Int64 = -1): TMenuItem;
    procedure AddVolumeLinks(Parent: TMenuItem; T: TDiskTab; const V: TVolumeInfo);
    function SearchWorker(Cancel: PBoolean; Report: TProgressProc): Int64;
    procedure RunSearch;
    procedure DoSave;
    procedure WriteLog(Tab: TDiskTab; const Changes: TArray<TSectorChange>);
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure FormShow(Sender: TObject);
    procedure OpenFromCommandLine;
    // ações
    procedure DoOpenImage(Sender: TObject);
    procedure DoOpenFile(Sender: TObject);
    procedure OpenFilePath(const FileName: string);
    procedure DoCloseTab(Sender: TObject);
    procedure DoSaveClick(Sender: TObject);
    procedure DoRestoreBackup(Sender: TObject);
    procedure DoExitApp(Sender: TObject);
    procedure DoEditMode(Sender: TObject);
    procedure AutoBeginEdit(T: TDiskTab);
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
    procedure DoGoMftRecord(Sender: TObject);
    procedure DoToggleView(Sender: TObject);
    procedure DoRowWidth(Sender: TObject);
    procedure DoAbout(Sender: TObject);
  public
    constructor Create(TheOwner: TComponent); override;
    destructor Destroy; override;
    { Monta o menu Navegar (estruturas do disco da aba ativa) em Items. }
    procedure FillNavMenu(Items: TMenuItem);
  end;

var
  FrmMain: TMainForm;

implementation

uses
  DiskApi, SectorDevice, DiskSource, DiskEnum, DemoDisk, Volumes, Templates.Core,
  Templates.NTFS, Templates.Registry, EditBuffer, Navigation, SectorBackup,
  SearchEngine;

const
  TPL_MBR = 'Master Boot Record';
  TPL_GPT = 'GPT Header';
  TPL_GPT_ENTRY = 'GPT Partition Entry';
  TPL_MFT = 'NTFS MFT File Record';
  TPL_FAT_DIR = 'FAT Directory Entry';

  { Cores dos campos do template no hex view (tons claros, como na MBR da imagem 2). }
  FIELD_COLORS: array[0..5] of TColor = (
    TColor($00D8F0FF), TColor($00D8FFE0), TColor($00FFE8D0),
    TColor($00F0D8FF), TColor($00D0FFFF), TColor($00E8E8E8));

  SP_SECTOR = 0;
  SP_OFFSET = 1;
  SP_PHYS = 2;        // posição no disco físico (volume e arquivo)
  SP_SELECTION = 3;
  SP_MODE = 4;
  SP_DISK = 5;

  { Extensões abertas como imagem de disco (linha de comando e "Abrir
    arquivo-imagem"); o resto abre como arquivo comum. Nos dois casos a
    coluna de offset mostra a posição no disco físico. }
  IMAGE_EXTS: array[0..7] of string = ('.img', '.dd', '.bin', '.raw', '.vhd',
    '.ima', '.iso', '.dsk');

function IsImageExt(const FileName: string): Boolean;
var
  E: string;
begin
  for E in IMAGE_EXTS do
    if SameText(ExtractFileExt(FileName), E) then Exit(True);
  Result := False;
end;

{ TDiskTab }

constructor TDiskTab.CreateTab(APages: TPageControl; const ASource: IDiskSource;
  const AInfo: TDiskInfo);
begin
  inherited Create(APages);
  PageControl := APages;
  Source := ASource;
  Info := AInfo;
  Caption := ASource.DisplayName;
  Edits := TEditBuffer.Create;
  Nav := TNavigation.Create;
  RootVol := EmptyVolume;
  ExtraVol := EmptyVolume;
  Hex := THexView.Create(Self);
  Hex.Parent := Self;
  Hex.Align := alClient;
  Hex.EditBuffer := Edits;
  Hex.Source := ASource;
  Phys := NoMap;
end;

function TDiskTab.DiskAddr(Off: Int64): Int64;
begin
  Result := Phys.ToDisk(Off);
end;

function TDiskTab.IsModified: Boolean;
begin
  Result := Edits.ModifiedCount > 0;
end;

function TDiskTab.ReadData(Off: Int64; Count: Integer; out Data: TBytes): Boolean;
begin
  Data := nil;
  Result := Hex.ReadAt(Off, Count, Data) and (Length(Data) = Count);
end;

procedure TDiskTab.Scan;
var
  I: Integer;
  B: TBytes;
begin
  if Scanned then Exit;
  Scanned := True;
  Parts := ListPartitions(ReadData, Source.Size, Source.SectorSize, Scheme);
  SetLength(PartVols, Length(Parts));
  for I := 0 to High(Parts) do
    if not (ReadData(Parts[I].Start, 512, B) and
      DetectVolume(B, Parts[I].Start, PartVols[I])) then
      PartVols[I] := EmptyVolume;
  RootVol := EmptyVolume;
  if (Length(Parts) = 0) and ReadData(0, 512, B) then
    if not DetectVolume(B, 0, RootVol) then
      RootVol := EmptyVolume;
end;

function Contains(const V: TVolumeInfo; Off: Int64): Boolean;
begin
  Result := (V.Kind <> fsUnknown) and (Off >= V.Base) and
    ((V.Size <= 0) or (Off < V.Base + V.Size));
end;

function TDiskTab.VolumeAt(Off: Int64): TVolumeInfo;
var
  I: Integer;
begin
  Scan;
  if Contains(RootVol, Off) then Exit(RootVol);
  for I := 0 to High(PartVols) do
    if Contains(PartVols[I], Off) then Exit(PartVols[I]);
  if Contains(ExtraVol, Off) then Exit(ExtraVol);
  Result := EmptyVolume;
end;

function TDiskTab.BestVolume(Off: Int64; Kind: TFsKind): TVolumeInfo;
var
  I, N: Integer;
  Found: TVolumeInfo;

  procedure Consider(const V: TVolumeInfo);
  begin
    if (V.Kind <> fsUnknown) and ((Kind = fsUnknown) or (V.Kind = Kind)) then
    begin
      Inc(N);
      if N = 1 then Found := V;
    end;
  end;

var
  Dup: Boolean;
begin
  Result := VolumeAt(Off);
  if (Result.Kind <> fsUnknown) and ((Kind = fsUnknown) or (Result.Kind = Kind)) then
    Exit;
  // fora de um volume: serve se só existe um do tipo pedido
  Found := EmptyVolume;
  N := 0;
  Consider(RootVol);
  for I := 0 to High(PartVols) do
    Consider(PartVols[I]);
  Dup := ExtraVol.Base = RootVol.Base;
  for I := 0 to High(PartVols) do
    if PartVols[I].Base = ExtraVol.Base then Dup := True;
  if not Dup then
    Consider(ExtraVol);
  if N = 1 then
    Result := Found
  else
    Result := EmptyVolume;
end;

function TDiskTab.Context(Off: Int64): TTemplateContext;
begin
  Result := DefaultContext(Source.SectorSize);
  Result.DiskSize := Source.Size;
  Result.Volume := VolumeAt(Off);
  Result.Read := ReadData;
end;

{ TMainForm: montagem }

constructor TMainForm.Create(TheOwner: TComponent);
begin
  inherited Create(TheOwner);
  Caption := 'Disk Editor';
  Position := poWorkAreaCenter;
  // cabe na área útil da tela (sem passar por baixo da barra de tarefas);
  // no LCL a altura do form não inclui título e bordas
  // os tamanhos dados aqui estão em 96 dpi e o LCL os amplia depois
  // conforme a escala do Windows (125%, 150%...)
  Width := Min(1280, MulDiv(Screen.WorkAreaWidth - 40, 96, Screen.PixelsPerInch));
  Height := Min(820, MulDiv(Screen.WorkAreaHeight - 100, 96, Screen.PixelsPerInch));
  ShowHint := True;
  OnCloseQuery := FormCloseQuery;
  OnClose := FormClose;
  OnShow := FormShow;
  FNavTargets := TList<TNavTarget>.Create;
  FTemplateList := BuiltInTemplates;
  FSearch.Kind := skHex;
  FSearch.Text := '55 AA';
  CreateActions;
  CreateMenus;
  CreatePanels;
  CreateToolBar;
  // avisos do Windows chegam em rajada: espera um pouco e varre uma vez só
  FRescanTimer := TTimer.Create(Self);
  FRescanTimer.Enabled := False;
  FRescanTimer.Interval := 1500;
  FRescanTimer.OnTimer := RescanTimerFire;
  FWelcome.SetDisks(ListDisks);
  LoadLayout;
  UpdateStatus;
end;

destructor TMainForm.Destroy;
begin
  FreeAndNil(FDeviceWatch);
  FNavTargets.Free;
  inherited;
end;

function TMainForm.Act(const ACaption, AHint: string; AShortCut: TShortCut;
  AExec: TNotifyEvent): TAction;
begin
  Result := TAction.Create(FActions);
  Result.ActionList := FActions;
  Result.Caption := ACaption;
  Result.Hint := AHint;
  Result.ShortCut := AShortCut;
  Result.OnExecute := AExec;
end;

procedure TMainForm.CreateActions;
begin
  FActions := TActionList.Create(Self);
  FActions.OnUpdate := ActionsUpdate;

  actOpenImage := Act('Abrir arquivo-imagem...', 'Imagem de disco (.img, .iso, .vhd) ou ' +
    'foto (.png, .jpg): a coluna de offset mostra onde o arquivo está no disco físico',
    ShortCut(VK_O, [ssCtrl]), DoOpenImage);
  actOpenFile := Act('Abrir arquivo do disco...', 'Qualquer arquivo: a coluna de offset ' +
    'mostra onde cada byte está no disco físico (Ctrl+Shift+O)',
    ShortCut(VK_O, [ssCtrl, ssShift]), DoOpenFile);
  actRescan := Act('Detectar discos', 'Procurar de novo discos, cartões SD, pendrives e ' +
    'volumes (F5)', ShortCut(VK_F5, []), WelcomeRefresh);
  actCloseTab := Act('Fechar aba', 'Fechar o disco atual', ShortCut(VK_W, [ssCtrl]), DoCloseTab);
  actSave := Act('Salvar', 'Revisar e gravar as alterações', ShortCut(VK_S, [ssCtrl]), DoSaveClick);
  actRestoreBackup := Act('Restaurar backup...', 'Carregar um backup .dbk como alterações pendentes', 0, DoRestoreBackup);
  actExit := Act('Sair', '', 0, DoExitApp);

  actEditMode := Act('Editar', 'Ativar/desativar a edição (F2)', ShortCut(VK_F2, []), DoEditMode);
  actUndo := Act('Desfazer', '', ShortCut(VK_Z, [ssCtrl]), DoUndo);
  actRedo := Act('Refazer', '', ShortCut(VK_Y, [ssCtrl]), DoRedo);
  actCopyHex := Act('Copiar como hex', '', ShortCut(VK_C, [ssCtrl]), DoCopy);
  actCopyHex.Tag := Ord(cfHex);
  actCopyText := Act('Copiar como texto', '', ShortCut(VK_C, [ssCtrl, ssShift]), DoCopy);
  actCopyText.Tag := Ord(cfText);
  actCopyPascal := Act('Copiar como array Pascal', '', 0, DoCopy);
  actCopyPascal.Tag := Ord(cfPascal);
  actCopyC := Act('Copiar como array C', '', 0, DoCopy);
  actCopyC.Tag := Ord(cfC);
  actPasteHex := Act('Colar hex', 'Sobrescrever a partir do cursor', ShortCut(VK_V, [ssCtrl]), DoPasteHex);
  actFill := Act('Preencher seleção...', '', 0, DoFill);
  actSelectSector := Act('Selecionar setor', 'Selecionar o setor do cursor', ShortCut(VK_A, [ssCtrl]), DoSelectSector);

  actFind := Act('Buscar...', 'Buscar hex ou texto (Ctrl+F)', ShortCut(VK_F, [ssCtrl]), DoFind);
  actFindNext := Act('Buscar próximo', '', ShortCut(VK_F3, []), DoFindNext);

  actBack := Act('◀ Voltar', 'Posição anterior (Alt+Esquerda)', ShortCut(VK_LEFT, [ssAlt]), DoBack);
  actForward := Act('Avançar ▶', 'Próxima posição (Alt+Direita)', ShortCut(VK_RIGHT, [ssAlt]), DoForward);
  actGoOffset := Act('Ir para offset...', 'Ctrl+G', ShortCut(VK_G, [ssCtrl]), DoGoOffset);
  actGoSector := Act('Ir para setor...', 'Ir para um LBA (Ctrl+L)', ShortCut(VK_L, [ssCtrl]), DoGoSector);
  actGoCluster := Act('Ir para cluster...', 'Cluster do volume NTFS/FAT32/exFAT do cursor (Ctrl+K)', ShortCut(VK_K, [ssCtrl]), DoGoCluster);
  actGoMftRecord := Act('Ir para registro da MFT...', 'Registro da MFT do volume NTFS (Ctrl+M)', ShortCut(VK_M, [ssCtrl]), DoGoMftRecord);

  actAscii := Act('ASCII', 'Mostrar coluna ASCII', 0, DoToggleView);
  actAscii.Checked := True;
  actUnicode := Act('Unicode', 'Mostrar coluna Unicode (UTF-16LE)', 0, DoToggleView);
  actUnicode.Checked := True;
  actOffsetHex := Act('Offset em hexadecimal', '', 0, DoToggleView);
  actOffsetHex.Checked := True;
  actDiskAddr := Act('Offset = posição no disco físico', 'Em arquivos e ' +
    'arquivos-imagem, a coluna da esquerda mostra onde o byte está no disco ' +
    '(desmarcado: offset dentro do arquivo/imagem). Em volumes a coluna começa ' +
    'em 0 e a posição no disco aparece na barra de status', 0, DoToggleView);
  actDiskAddr.Checked := True;
  actRow16 := Act('16 bytes por linha', '', 0, DoRowWidth);
  actRow16.Tag := 16;
  actRow16.GroupIndex := 1;
  actRow16.Checked := True;
  actRow32 := Act('32 bytes por linha', '', 0, DoRowWidth);
  actRow32.Tag := 32;
  actRow32.GroupIndex := 1;

  actAbout := Act('Sobre...', '', 0, DoAbout);
end;

procedure MenuAdd(AParent: TMenuItem; AAction: TAction);
var
  M: TMenuItem;
begin
  M := TMenuItem.Create(AParent);
  M.Action := AAction;
  AParent.Add(M);
end;

procedure MenuSep(AParent: TMenuItem);
begin
  AParent.Add(NewLine);
end;

procedure TMainForm.CreateMenus;

  function TopMenu(const ACaption: string): TMenuItem;
  begin
    Result := TMenuItem.Create(FMenu);
    Result.Caption := ACaption;
    FMenu.Items.Add(Result);
  end;

var
  M, Sub: TMenuItem;
  I: Integer;
begin
  FMenu := TMainMenu.Create(Self);
  Menu := FMenu;

  M := TopMenu('&Arquivo');
  MenuAdd(M, actOpenImage); MenuAdd(M, actOpenFile); MenuAdd(M, actCloseTab); MenuSep(M);
  MenuAdd(M, actRescan); MenuSep(M);
  if not SOMENTE_VISUALIZACAO then
  begin
    MenuAdd(M, actSave); MenuAdd(M, actRestoreBackup); MenuSep(M);
  end;
  MenuAdd(M, actExit);

  M := TopMenu('&Editar');
  if not SOMENTE_VISUALIZACAO then
  begin
    MenuAdd(M, actEditMode); MenuSep(M);
    MenuAdd(M, actUndo); MenuAdd(M, actRedo); MenuSep(M);
  end;
  MenuAdd(M, actCopyHex); MenuAdd(M, actCopyText); MenuAdd(M, actCopyPascal); MenuAdd(M, actCopyC);
  if not SOMENTE_VISUALIZACAO then
  begin
    MenuAdd(M, actPasteHex); MenuAdd(M, actFill);
  end;
  MenuSep(M);
  MenuAdd(M, actSelectSector); MenuSep(M);
  MenuAdd(M, actFind); MenuAdd(M, actFindNext);

  M := TopMenu('E&xibir');
  MenuAdd(M, actAscii); MenuAdd(M, actUnicode); MenuAdd(M, actOffsetHex);
  MenuAdd(M, actDiskAddr); MenuSep(M);
  MenuAdd(M, actRow16); MenuAdd(M, actRow32);

  M := TopMenu('&Navegar');
  MenuAdd(M, actBack); MenuAdd(M, actForward); MenuSep(M);
  MenuAdd(M, actGoOffset); MenuAdd(M, actGoSector); MenuAdd(M, actGoCluster);
  MenuAdd(M, actGoMftRecord); MenuSep(M);
  Sub := TMenuItem.Create(M);
  Sub.Caption := 'Estruturas';
  Sub.OnClick := NavMenuPopup;   // reconstrói ao abrir
  Sub.Add(NewItem('(abra um disco)', 0, False, False, nil, 0, ''));
  M.Add(Sub);

  M := TopMenu('Aj&uda');
  MenuAdd(M, actAbout);

  // menu do botão Navegar
  FNavMenu := TPopupMenu.Create(Self);
  FNavMenu.OnPopup := NavMenuPopup;

  // menu de contexto do hex view
  FHexPopup := TPopupMenu.Create(Self);
  MenuAdd(FHexPopup.Items, actCopyHex); MenuAdd(FHexPopup.Items, actCopyText);
  MenuAdd(FHexPopup.Items, actCopyPascal); MenuAdd(FHexPopup.Items, actCopyC);
  MenuSep(FHexPopup.Items);
  if not SOMENTE_VISUALIZACAO then
  begin
    MenuAdd(FHexPopup.Items, actPasteHex); MenuAdd(FHexPopup.Items, actFill);
  end;
  MenuAdd(FHexPopup.Items, actSelectSector);
  MenuSep(FHexPopup.Items);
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
var
  NextLeft: Integer;

  function AddBtn(AAction: TAction; AStyle: TToolButtonStyle = tbsButton): TToolButton;
  begin
    Result := TToolButton.Create(FToolBar);
    Result.Left := NextLeft;       // garante que entra no fim da barra
    Inc(NextLeft, 1000);
    Result.Parent := FToolBar;
    Result.Style := AStyle;
    if AAction <> nil then
      Result.Action := AAction;
  end;

  procedure AddSep;
  begin
    AddBtn(nil, tbsDivider);
  end;

var
  Nav: TToolButton;
begin
  NextLeft := 1;
  FToolBar := TToolBar.Create(Self);
  FToolBar.Parent := Self;
  FToolBar.Align := alTop;
  FToolBar.ShowCaptions := True;
  FToolBar.AutoSize := True;
  FToolBar.ButtonHeight := 30;
  FToolBar.ShowHint := True;

  if not SOMENTE_VISUALIZACAO then
  begin
    AddBtn(actSave);
    AddSep;
  end;
  AddBtn(actBack);
  AddBtn(actForward);
  AddSep;
  if not SOMENTE_VISUALIZACAO then
  begin
    AddBtn(actEditMode, tbsCheck);
    AddSep;
  end;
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
  Result.Height := 24;
  Result.Caption := '  ' + ACaption;
  Result.Alignment := taLeftJustify;
  Result.BevelOuter := bvNone;
  Result.ParentColor := False;
  Result.Color := TColor($00EAD9C8);
  Result.Font.Style := [fsBold];
end;

procedure TMainForm.CreatePanels;
const
  PANEL_WIDTHS: array[0..5] of Integer = (290, 230, 320, 130, 140, 380);
var
  P: TStatusPanel;
  I: Integer;
begin
  FStatus := TStatusBar.Create(Self);
  FStatus.Parent := Self;
  FStatus.Align := alBottom;
  FStatus.SimplePanel := False;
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
  FLeft.Width := 430;
  FLeft.BevelOuter := bvNone;
  FLeft.Caption := '';

  // Data Inspector embaixo
  FInspPanel := TPanel.Create(Self);
  FInspPanel.Parent := FLeft;
  FInspPanel.Align := alBottom;
  FInspPanel.Height := 360;
  FInspPanel.BevelOuter := bvNone;
  FInspPanel.Caption := '';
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
  FTemplates.ContextProvider := TemplateContext;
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
  FWelcome.OnOpenFile := DoOpenFile;
  FWelcome.OnRefresh := WelcomeRefresh;
  FWelcome.OnElevate := WelcomeElevate;
  FWelcome.SetElevated(IsElevated);
  if SOMENTE_VISUALIZACAO then
    FWelcome.Subtitle.Caption := 'Escolha um disco físico, volume, imagem de disco ou arquivo.';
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
  if not FileExists(LayoutFile) then Exit;
  Ini := TMemIniFile.Create(LayoutFile);
  try
    R.Left := Ini.ReadInteger('Window', 'Left', Left);
    R.Top := Ini.ReadInteger('Window', 'Top', Top);
    R.Right := R.Left + Ini.ReadInteger('Window', 'Width', Width);
    R.Bottom := R.Top + Ini.ReadInteger('Window', 'Height', Height);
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
    actDiskAddr.Checked := Ini.ReadBool('View', 'DiskAddress', True);
    if Ini.ReadInteger('View', 'BytesPerRow', 16) = 32 then
      actRow32.Checked := True;
  finally
    Ini.Free;
  end;
end;

procedure TMainForm.SaveLayout;
var
  Ini: TMemIniFile;
begin
  try
    ForceDirectories(ExtractFilePath(LayoutFile));
    Ini := TMemIniFile.Create(LayoutFile);
    try
      // tamanhos gravados em 96 dpi: ao abrir, o LCL amplia de novo
      // conforme a escala (sem isso o painel crescia a cada execução).
      // Posição e tamanho só valem com a janela normal; maximizada ou
      // minimizada, mantém os valores salvos antes.
      if WindowState = wsNormal then
      begin
        Ini.WriteInteger('Window', 'Left', Left);
        Ini.WriteInteger('Window', 'Top', Top);
        Ini.WriteInteger('Window', 'Width', ScaleFormTo96(Width));
        Ini.WriteInteger('Window', 'Height', ScaleFormTo96(Height));
      end;
      Ini.WriteBool('Window', 'Maximized', WindowState = wsMaximized);
      Ini.WriteInteger('Panels', 'LeftWidth', ScaleFormTo96(FLeft.Width));
      Ini.WriteInteger('Panels', 'InspectorHeight', ScaleFormTo96(FInspPanel.Height));
      Ini.WriteBool('View', 'Ascii', actAscii.Checked);
      Ini.WriteBool('View', 'Unicode', actUnicode.Checked);
      Ini.WriteBool('View', 'OffsetHex', actOffsetHex.Checked);
      Ini.WriteBool('View', 'DiskAddress', actDiskAddr.Checked);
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

procedure TMainForm.ActionsUpdate(AAction: TBasicAction; var Handled: Boolean);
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
  actGoMftRecord.Enabled := HasTab;
  if SOMENTE_VISUALIZACAO then
  begin
    // desliga também os atalhos (F2, Ctrl+S, Ctrl+Z/Y, Ctrl+V)
    actSave.Enabled := False;
    actRestoreBackup.Enabled := False;
    actEditMode.Enabled := False;
    actUndo.Enabled := False;
    actRedo.Enabled := False;
    actPasteHex.Enabled := False;
    actFill.Enabled := False;
  end;
  Handled := True;
end;

procedure TMainForm.UpdateStatus;
var
  T: TDiskTab;
  Off, A: Int64;
  SS: Cardinal;
  I: Integer;
  V: TVolumeInfo;
  Where: string;
begin
  T := ActiveTab;
  if T = nil then
  begin
    for I := 0 to FStatus.Panels.Count - 1 do
      FStatus.Panels[I].Text := '';
    FStatus.Invalidate;
    Exit;
  end;
  Off := T.Hex.CursorPos;
  SS := Max(1, T.Source.SectorSize);
  // arquivo e volume: setor/offset relativos; a posição no disco vai em SP_PHYS
  if T.Info.Kind = skFile then
    Where := ' no arquivo'
  else if (T.Info.Kind = skImage) and (T.Phys.Kind = pkMapped) then
    Where := ' na imagem'
  else if T.Phys.Kind = pkMapped then
    Where := ' no volume'
  else
    Where := '';
  FStatus.Panels[SP_SECTOR].Text := 'Setor' + Where + ': ' + FmtNum(Off div SS);
  V := T.VolumeAt(Off);
  if (T.Info.Kind <> skFile) and (V.Kind <> fsUnknown) and (V.ClusterSize > 0) and
    (Off >= V.ClusterBase) then
    FStatus.Panels[SP_SECTOR].Text := FStatus.Panels[SP_SECTOR].Text +
      Format('   Cluster: %s (%s)', [FmtNum((Off - V.ClusterBase) div V.ClusterSize),
      FsKindName(V.Kind)]);
  FStatus.Panels[SP_OFFSET].Text := Format('Offset%s: %s (%d)', [Where, IntToHex(Off, 1), Off]);
  case T.Phys.Kind of
    pkMapped:
      begin
        A := T.Phys.ToDisk(Off);
        if A >= 0 then
          FStatus.Panels[SP_PHYS].Text := Format('No disco: LBA %s, offset %s',
            [FmtNum(A div Max(1, T.Phys.DiskSectorSize)), IntToHex(A, 1)])
        else
          FStatus.Panels[SP_PHYS].Text := 'No disco: trecho esparso (não ocupa setor)';
      end;
    pkResident:
      if T.Phys.MftRecord >= 0 then
        FStatus.Panels[SP_PHYS].Text := Format('No disco: dentro do registro %s da MFT',
          [FmtNum(T.Phys.MftRecord)])
      else
        FStatus.Panels[SP_PHYS].Text := 'No disco: dentro do registro da MFT';
    pkEmpty:
      FStatus.Panels[SP_PHYS].Text := 'Arquivo vazio: não ocupa setores';
  else
    FStatus.Panels[SP_PHYS].Text := T.Phys.Note;   // vazio para disco e imagem
  end;
  if T.Hex.HasSelection then
    FStatus.Panels[SP_SELECTION].Text := 'Seleção: ' + FmtNum(T.Hex.SelLength) + ' bytes'
  else
    FStatus.Panels[SP_SELECTION].Text := '';
  if T.Hex.EditMode then
    FStatus.Panels[SP_MODE].Text := Format('Edição (%d alterados)', [T.Edits.ModifiedCount])
  else
    FStatus.Panels[SP_MODE].Text := 'Somente leitura';
  if (T.Info.Kind in [skFile, skImage]) and (T.Phys.Kind = pkMapped) then
    FStatus.Panels[SP_DISK].Text := Format('%s  %s  em %s (%s), %d fragmento(s)',
      [ExtractFileName(T.Info.Path), FormatSize(T.Source.Size), T.Phys.DiskShortName,
      T.Phys.VolumeName, Length(T.Phys.Runs)])
  else if T.Info.Kind = skFile then
    FStatus.Panels[SP_DISK].Text := Format('%s  %s  em %s', [ExtractFileName(T.Info.Path),
      FormatSize(T.Source.Size), T.Phys.VolumeName])
  else if T.Phys.Kind = pkMapped then
    FStatus.Panels[SP_DISK].Text := Format('%s  %s  em %s a partir do LBA %s',
      [T.Info.Path, FormatSize(T.Source.Size), T.Phys.DiskShortName,
      FmtNum(T.Phys.Runs[0].DiskOff div Max(1, T.Phys.DiskSectorSize))])
  else
    FStatus.Panels[SP_DISK].Text := Format('%s  %s  setor %d B', [T.Info.Path,
      FormatSize(T.Source.Size), T.Source.SectorSize]);
  FStatus.Invalidate;
end;

procedure TMainForm.StatusDrawPanel(StatusBar: TStatusBar; Panel: TStatusPanel;
  const ARect: TRect);
var
  C: TCanvas;
  Y: Integer;
begin
  C := StatusBar.Canvas;
  if Copy(Panel.Text, 1, 3) = 'Edi' then
  begin
    C.Brush.Color := TColor($003030D0);   // vermelho: modo perigoso
    C.Font.Color := clWhite;
    C.Font.Style := [fsBold];
  end
  else
  begin
    C.Brush.Color := clBtnFace;
    C.Font.Color := clWindowText;
    C.Font.Style := [];
  end;
  C.FillRect(ARect);
  Y := ARect.Top + (ARect.Bottom - ARect.Top - C.TextHeight('Ay')) div 2;
  C.TextRect(ARect, ARect.Left + 4, Y, Panel.Text);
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
  Screen.Cursor := crHourGlass;
  try
    Result := ListAllDisks(True);
  finally
    Screen.Cursor := crDefault;
  end;
end;

function TMainForm.CreateSourceFor(const Disk: TDiskInfo): IDiskSource;
var
  Dev: TSectorDevice;
begin
  case Disk.Kind of
    skDemo: Dev := CreateDemoDevice(Disk.Path);
    skVolume: Dev := TWinDevice.CreateVolume(Disk.Path);
    skImage: Dev := TImageFileDevice.Create(Disk.Path);
    skFile: Dev := TImageFileDevice.Create(Disk.Path, FileVolumeSectorSize(Disk.Path), True);
  else
    Dev := TWinDevice.CreatePhysical(Disk.Path);
  end;
  Result := TDiskSource.Create(Dev);
end;

procedure TMainForm.WelcomeRefresh(Sender: TObject);
begin
  RefreshDiskList('');
end;

procedure TMainForm.RefreshDiskList(const Reason: string);
begin
  FRescanTimer.Enabled := False;
  FWelcome.SetDisks(ListDisks, Reason);
end;

{ Aviso do Windows (WM_DEVICECHANGE): reinicia a espera; a varredura roda
  quando os avisos param (um pendrive gera vários). }
procedure TMainForm.DeviceChanged(Sender: TObject);
begin
  FRescanTimer.Enabled := False;
  FRescanTimer.Enabled := True;
end;

procedure TMainForm.RescanTimerFire(Sender: TObject);
begin
  RefreshDiskList('atualizada sozinha: dispositivo conectado ou removido');
end;

{ Título e conteúdo da coluna da esquerda:
  - disco físico e disco de demonstração: o offset já é a posição no disco;
  - volume, arquivo e arquivo-imagem: com "Offset = posição no disco físico"
    marcado, a coluna converte para o disco; desmarcado, mostra o offset
    relativo (dentro do volume, do arquivo ou do disco da imagem). }
procedure TMainForm.ApplyAddressMode(T: TDiskTab);
var
  IsVolume: Boolean;
begin
  IsVolume := (T.Info.Kind = skVolume) or SameText(T.Info.Path, DEMO_VOL);
  // volume: a coluna começa em 0 (posição dentro do volume); a posição no
  // disco físico fica na barra de status
  if (T.Phys.Kind = pkMapped) and actDiskAddr.Checked and not IsVolume then
  begin
    T.Hex.AddressTitle := 'Offset no disco';
    T.Hex.AddressMap := T.DiskAddr;
    Exit;
  end;
  if T.Info.Kind = skFile then
    T.Hex.AddressTitle := 'Offset arquivo'
  else if T.Info.Kind = skImage then
    T.Hex.AddressTitle := 'Offset imagem'
  else if IsVolume then
    T.Hex.AddressTitle := 'Offset volume'
  else
    T.Hex.AddressTitle := 'Offset no disco';
  T.Hex.AddressMap := nil;
end;

{ Reinicia o programa como administrador (UAC). Os discos abertos são
  fechados; alterações pendentes pedem confirmação antes. }
function TMainForm.AskElevate(const Why: string): Boolean;
begin
  Result := False;
  if MessageDlg(Why + #13#10#13#10 + 'Reiniciar o Disk Editor como administrador?',
    mtConfirmation, [mbYes, mbNo], 0) <> mrYes then Exit;
  if not CloseQuery then Exit;
  if not RunElevated then
  begin
    MessageDlg('O Windows não iniciou o programa como administrador ' +
      '(pedido cancelado ou negado).', mtWarning, [mbOK], 0);
    Exit;
  end;
  Result := True;
  OnCloseQuery := nil;   // já confirmado acima
  Close;
end;

procedure TMainForm.WelcomeElevate(Sender: TObject);
begin
  AskElevate('Ler discos físicos e volumes exige privilégio de administrador.');
end;

procedure TMainForm.WelcomeOpenDisk(Sender: TObject; const Disk: TDiskInfo);
begin
  if Disk.NoMedia then
  begin
    MessageDlg(Format('%s (%s) está conectado, mas sem mídia.'#13#10 +
      'Insira o cartão e clique em Detectar discos (F5).', [Disk.Path, Disk.Model]),
      mtInformation, [mbOK], 0);
    Exit;
  end;
  try
    OpenSource(CreateSourceFor(Disk), Disk);
  except
    on E: EAccessDenied do
      if IsElevated then
        MessageDlg(Format('Acesso negado a %s:'#13#10'%s', [Disk.Path, E.Message]),
          mtError, [mbOK], 0)
      else
        AskElevate(Format('O Windows só deixa abrir %s para o programa rodando ' +
          'como administrador.', [Disk.Path]));
    on E: Exception do
      MessageDlg(Format('Não foi possível abrir %s:'#13#10'%s', [Disk.Path, E.Message]),
        mtError, [mbOK], 0);
  end;
end;

procedure TMainForm.OpenSource(const ASource: IDiskSource; const AInfo: TDiskInfo);
var
  I: Integer;
  T: TDiskTab;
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
  // onde estes bytes estão no disco físico: volume = início da partição +
  // offset; arquivo ou arquivo-imagem = clusters informados pelo sistema de
  // arquivos (só muda a coluna da esquerda; templates seguem relativos)
  if SameText(AInfo.Path, DEMO_VOL) then
    T.Phys := LinearMap(DEMO_MBR, DEMO_VOL, Int64(DEMO_NTFS_LBA) * 512, ASource.Size, 512)
  else if AInfo.Kind = skVolume then
    T.Phys := MapVolume(AInfo.Path, ASource.Size)
  else if AInfo.Kind in [skFile, skImage] then
    T.Phys := MapFile(AInfo.Path);
  ApplyAddressMode(T);
  FPages.ActivePage := T;
  FTemplates.SectorSize := ASource.SectorSize;

  // template automático: GPT -> cabeçalho GPT; MBR -> MBR;
  // volume ou imagem de partição -> boot sector do sistema de arquivos
  T.Scan;
  if T.RootVol.Kind <> fsUnknown then
    FTemplates.ApplyAt(0, BootTemplateName(T.RootVol.Kind))
  else if T.Scheme = 'GPT' then
    FTemplates.ApplyAt(ASource.SectorSize, TPL_GPT)
  else if T.Scheme = 'MBR' then
    FTemplates.ApplyAt(0, TPL_MBR)
  else
    FTemplates.Clear;
  AutoBeginEdit(T);
  PageChange(nil);
end;

function TMainForm.ConfirmDiscard(Tab: TDiskTab): Boolean;
begin
  Result := not Tab.IsModified or
    (MessageDlg(Format('%s tem %d byte(s) alterado(s) e não gravado(s). Descartar?',
      [Tab.Caption, Tab.Edits.ModifiedCount]), mtWarning, [mbYes, mbNo], 0, mbNo) = mrYes);
end;

function TMainForm.ConfirmDismount(const Msg: string): Boolean;
begin
  Result := MessageDlg(Msg, mtWarning, [mbYes, mbNo], 0, mbNo) = mrYes;
end;

{ ---- hex view e templates ---- }

procedure TMainForm.HexCursorMove(Sender: TObject);
var
  T: TDiskTab;
begin
  // com edição, a tabela de partições pode ter mudado: relê sob demanda
  T := ActiveTab;
  if (T <> nil) and T.Hex.EditMode then
    T.Scanned := False;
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

function TMainForm.TemplateContext(Offset: Int64): TTemplateContext;
var
  T: TDiskTab;
begin
  T := ActiveTab;
  if T <> nil then
    Result := T.Context(Offset)
  else
    Result := DefaultContext;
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
  B: TBytes;
  V: TVolumeInfo;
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
  // boot sector fora da tabela de partições (ex.: cópia de backup, imagem
  // de partição dentro de um arquivo): passa a valer para clusters e links
  if (Pos('Boot Sector', FTemplates.Root.Name) > 0) and not FTemplates.Root.Invalid and
    T.ReadData(FTemplates.BaseOffset, 512, B) and
    DetectVolume(B, FTemplates.BaseOffset, V) and
    (T.VolumeAt(FTemplates.BaseOffset).Base <> FTemplates.BaseOffset) then
    T.ExtraVol := V;
end;

function TMainForm.JumpTo(Off: Int64): Boolean;
var
  T: TDiskTab;
begin
  Result := False;
  T := ActiveTab;
  if T = nil then Exit;
  if (Off < 0) or (Off >= T.Source.Size) then
  begin
    MessageDlg(Format('Destino fora do disco: %s.', [FmtNum(Off)]), mtWarning, [mbOK], 0);
    Exit;
  end;
  T.Nav.Push(T.Hex.CursorPos);
  T.Hex.GoToOffset(Off);
  if T.Hex.CanFocus then
    T.Hex.SetFocus;
  Result := True;
end;

procedure TMainForm.ApplyTemplateHere(Sender: TObject);
var
  T: TDiskTab;
  Idx: Integer;
  Off: Int64;
  V: TVolumeInfo;
begin
  T := ActiveTab;
  Idx := (Sender as TMenuItem).Tag;
  if (T = nil) or (Idx < 0) or (Idx > High(FTemplateList)) then Exit;
  Off := T.Hex.CursorPos;
  // registro da MFT: volta ao início do registro em que o cursor está
  if FTemplateList[Idx].Name = TPL_MFT then
  begin
    V := T.VolumeAt(Off);
    if (V.Kind = fsNTFS) and (V.MftRecordSize > 0) then
      Off := Off - (Off - V.Base) mod V.MftRecordSize;
  end
  else if FTemplateList[Idx].Name = TPL_FAT_DIR then
    Off := Off - Off mod 32;
  FTemplates.ApplyAt(Off, FTemplateList[Idx].Name);
end;

{ ---- menu Navegar ---- }

procedure TMainForm.NavButtonClick(Sender: TObject);
var
  Btn: TToolButton;
  Pt: TPoint;
begin
  Btn := Sender as TToolButton;
  Pt := Btn.ClientToScreen(Point(0, Btn.Height));
  FNavMenu.PopUp(Pt.X, Pt.Y);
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
  N: TNavTarget;
begin
  Idx := (Sender as TMenuItem).Tag;
  if (Idx < 0) or (Idx >= FNavTargets.Count) then Exit;
  N := FNavTargets[Idx];
  if JumpTo(N.Offset) and (N.Template <> '') then
    FTemplates.ApplyAt(N.TplOffset, N.Template);
end;

function AddNavItem(Parent: TMenuItem; const ACaption: string; ATag: Integer;
  AOnClick: TNotifyEvent): TMenuItem;
begin
  Result := TMenuItem.Create(Parent);
  Result.Caption := ACaption;
  Result.Tag := ATag;
  Result.OnClick := AOnClick;
  Parent.Add(Result);
end;

function TMainForm.AddNav(Parent: TMenuItem; const ACaption: string; Off: Int64;
  const Tpl: string; TplOff: Int64): TMenuItem;
var
  N: TNavTarget;
begin
  N.Offset := Off;
  if TplOff < 0 then TplOff := Off;
  N.TplOffset := TplOff;
  N.Template := Tpl;
  Result := AddNavItem(Parent, ACaption, FNavTargets.Add(N), NavItemClick);
end;

procedure TMainForm.AddVolumeLinks(Parent: TMenuItem; T: TDiskTab; const V: TVolumeInfo);
var
  SS, Root: Int64;
  Msg: string;

  function InDisk(Off: Int64): Boolean;
  begin
    Result := (Off >= 0) and (Off < T.Source.Size);
  end;

  function Lba(Off: Int64): string;
  begin
    Result := 'LBA ' + FmtNum(Off div SS);
  end;

begin
  SS := Max(1, T.Source.SectorSize);
  case V.Kind of
    fsNTFS:
      begin
        if InDisk(V.MftOffset) then
          AddNav(Parent, Format('$MFT, registro 0 (%s)', [Lba(V.MftOffset)]), V.MftOffset, TPL_MFT);
        if MftRecordOffset(V, T.ReadData, 5, Root, Msg) and InDisk(Root) then
          AddNav(Parent, Format('Diretório raiz, registro 5 (%s)', [Lba(Root)]), Root, TPL_MFT);
        if InDisk(V.MftMirrOffset) then
          AddNav(Parent, Format('$MFTMirr (%s)', [Lba(V.MftMirrOffset)]), V.MftMirrOffset, TPL_MFT);
        if InDisk(V.BackupBootOffset) then
          AddNav(Parent, Format('Cópia do boot sector (%s)', [Lba(V.BackupBootOffset)]),
            V.BackupBootOffset, BootTemplateName(fsNTFS));
      end;
    fsFAT32:
      begin
        if InDisk(V.FsInfoOffset) then
          AddNav(Parent, Format('FSInfo (%s)', [Lba(V.FsInfoOffset)]), V.FsInfoOffset);
        if InDisk(V.BackupBootOffset) then
          AddNav(Parent, Format('Boot sector de backup (%s)', [Lba(V.BackupBootOffset)]),
            V.BackupBootOffset, BootTemplateName(fsFAT32));
        if InDisk(V.Fat1Offset) then
          AddNav(Parent, Format('FAT 1 (%s)', [Lba(V.Fat1Offset)]), V.Fat1Offset);
        if InDisk(V.Fat2Offset) then
          AddNav(Parent, Format('FAT 2 (%s)', [Lba(V.Fat2Offset)]), V.Fat2Offset);
        if InDisk(V.RootDirOffset) then
          AddNav(Parent, Format('Diretório raiz (%s)', [Lba(V.RootDirOffset)]),
            V.RootDirOffset, TPL_FAT_DIR);
      end;
    fsExFAT:
      begin
        if InDisk(V.BackupBootOffset) then
          AddNav(Parent, Format('Boot sector de backup (%s)', [Lba(V.BackupBootOffset)]),
            V.BackupBootOffset, BootTemplateName(fsExFAT));
        if InDisk(V.Fat1Offset) then
          AddNav(Parent, Format('FAT (%s)', [Lba(V.Fat1Offset)]), V.Fat1Offset);
        if InDisk(V.Fat2Offset) then
          AddNav(Parent, Format('FAT 2 (%s)', [Lba(V.Fat2Offset)]), V.Fat2Offset);
        if InDisk(V.RootDirOffset) then
          AddNav(Parent, Format('Diretório raiz (%s)', [Lba(V.RootDirOffset)]), V.RootDirOffset);
      end;
  end;
end;

procedure TMainForm.FillNavMenu(Items: TMenuItem);
var
  T: TDiskTab;
  SS, EntLba, AltLba: Int64;
  H: TBytes;
  Sub: TMenuItem;
  I: Integer;
  P: TPartitionInfo;
  V: TVolumeInfo;
  Desc: string;
  Listed: Boolean;
begin
  Items.Clear;
  FNavTargets.Clear;
  T := ActiveTab;
  if T = nil then
  begin
    AddNavItem(Items, '(abra um disco)', -1, nil).Enabled := False;
    Exit;
  end;
  SS := Max(1, T.Source.SectorSize);
  T.Scanned := False;   // relê a tabela: pode ter sido editada
  T.Scan;

  // tabela de partições
  if T.Scheme = 'MBR' then
    AddNav(Items, 'MBR (LBA 0)', 0, TPL_MBR)
  else if T.Scheme = 'GPT' then
  begin
    AddNav(Items, 'MBR protetora (LBA 0)', 0, TPL_MBR);
    AddNav(Items, 'Cabeçalho GPT (LBA 1)', SS, TPL_GPT);
    if T.ReadData(SS, 92, H) and (U64(H, 0) = $5452415020494645) then
    begin
      EntLba := U64(H, 72);
      AltLba := U64(H, 32);
      if (EntLba > 0) and (EntLba * SS < T.Source.Size) then
        AddNav(Items, Format('Entradas GPT (LBA %s)', [FmtNum(EntLba)]), EntLba * SS, TPL_GPT_ENTRY);
      if (AltLba > 1) and (AltLba * SS < T.Source.Size) then
        AddNav(Items, Format('Cabeçalho GPT de backup (LBA %s)', [FmtNum(AltLba)]),
          AltLba * SS, TPL_GPT);
    end;
  end;

  // partições
  if Length(T.Parts) > 0 then
    Items.Add(NewLine);
  for I := 0 to High(T.Parts) do
  begin
    P := T.Parts[I];
    V := T.PartVols[I];
    if V.Kind <> fsUnknown then
      Desc := FsKindName(V.Kind)
    else
      Desc := P.TypeText;
    if P.Name <> '' then
      Desc := Desc + ' "' + P.Name + '"';
    Sub := AddNavItem(Items, Format('Partição %d: %s, %s', [P.Number, Desc,
      FormatSize(P.Length)]), -1, nil);
    AddNav(Sub, Format('Início / boot sector (LBA %s)', [FmtNum(P.Start div SS)]),
      P.Start, BootTemplateName(V.Kind));
    if T.Scheme = 'GPT' then
      AddNav(Sub, 'Entrada na tabela GPT', P.EntryOffset, TPL_GPT_ENTRY)
    else if P.EntryOffset >= SS then
      AddNav(Sub, Format('Entrada no EBR (LBA %s)', [FmtNum(P.EntryOffset div SS)]),
        P.EntryOffset, TPL_MBR, P.EntryOffset - P.EntryOffset mod SS)
    else
      AddNav(Sub, 'Entrada na tabela da MBR', P.EntryOffset, TPL_MBR, 0);
    AddVolumeLinks(Sub, T, V);
  end;

  // volume sem tabela (unidade C:, imagem de uma partição)
  if T.RootVol.Kind <> fsUnknown then
  begin
    AddNav(Items, Format('Boot sector %s (LBA 0)', [FsKindName(T.RootVol.Kind)]), 0,
      BootTemplateName(T.RootVol.Kind));
    AddVolumeLinks(Items, T, T.RootVol);
  end
  else if (T.Scheme = 'RAW') then
    AddNav(Items, 'Setor 0', 0);

  // volume achado por um template aplicado fora da tabela
  if T.ExtraVol.Kind <> fsUnknown then
  begin
    Listed := T.ExtraVol.Base = T.RootVol.Base;
    for I := 0 to High(T.PartVols) do
      if T.PartVols[I].Base = T.ExtraVol.Base then Listed := True;
    if not Listed then
    begin
      Items.Add(NewLine);
      Sub := AddNavItem(Items, Format('Volume %s em LBA %s', [FsKindName(T.ExtraVol.Kind),
        FmtNum(T.ExtraVol.Base div SS)]), -1, nil);
      AddNav(Sub, 'Boot sector', T.ExtraVol.Base, BootTemplateName(T.ExtraVol.Kind));
      AddVolumeLinks(Sub, T, T.ExtraVol);
    end;
  end;

  Items.Add(NewLine);
  AddNav(Items, Format('Último setor (LBA %s)', [FmtNum((T.Source.Size - 1) div SS)]),
    T.Source.Size - 1);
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
    Dlg.Filter :=
      'Imagens de disco e fotos|*.img;*.dd;*.bin;*.raw;*.vhd;*.ima;*.iso;*.dsk;' +
        '*.png;*.jpg;*.jpeg;*.bmp;*.gif;*.webp|' +
      'Imagens de disco (*.img;*.dd;*.bin;*.raw;*.vhd;*.ima;*.iso;*.dsk)|' +
        '*.img;*.dd;*.bin;*.raw;*.vhd;*.ima;*.iso;*.dsk|' +
      'Fotos (*.png;*.jpg;*.jpeg;*.bmp;*.gif;*.webp)|*.png;*.jpg;*.jpeg;*.bmp;*.gif;*.webp|' +
      'Todos os arquivos (*.*)|*.*';
    Dlg.Options := Dlg.Options + [ofFileMustExist];
    if not Dlg.Execute then Exit;
    // foto, documento etc. não é imagem de disco: abre como arquivo comum,
    // com a coluna mostrando onde ele está no disco físico
    if not IsImageExt(Dlg.FileName) then
    begin
      OpenFilePath(Dlg.FileName);
      Exit;
    end;
    try
      Src := TDiskSource.Create(TImageFileDevice.Create(Dlg.FileName));
    except
      on E: Exception do
      begin
        MessageDlg('Não foi possível abrir o arquivo:'#13#10 + E.Message, mtError, [mbOK], 0);
        Exit;
      end;
    end;
    Info := Default(TDiskInfo);
    Info.Kind := skImage;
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

{ Arquivo comum (foto, documento...): mostra o conteúdo e, na coluna da
  esquerda, a posição de cada byte no disco físico onde ele está gravado. }
procedure TMainForm.DoOpenFile(Sender: TObject);
var
  Dlg: TOpenDialog;
begin
  Dlg := TOpenDialog.Create(Self);
  try
    Dlg.Title := 'Abrir arquivo do disco (mostra onde ele está no disco)';
    Dlg.Filter := 'Todos os arquivos (*.*)|*.*';
    Dlg.Options := Dlg.Options + [ofFileMustExist];
    if Dlg.Execute then
      OpenFilePath(Dlg.FileName);
  finally
    Dlg.Free;
  end;
end;

procedure TMainForm.OpenFilePath(const FileName: string);
var
  Src: IDiskSource;
  Info: TDiskInfo;
  T: TDiskTab;
begin
  Info := Default(TDiskInfo);
  Info.Kind := skFile;
  Info.Path := ExpandFileName(FileName);
  Info.Model := 'Arquivo';
  Info.Scheme := 'arquivo';
  try
    Src := CreateSourceFor(Info);
  except
    on E: Exception do
    begin
      MessageDlg('Não foi possível abrir o arquivo:'#13#10 + E.Message, mtError, [mbOK], 0);
      Exit;
    end;
  end;
  Info.Size := Src.Size;
  Info.SectorSize := Src.SectorSize;
  OpenSource(Src, Info);
  T := ActiveTab;
  if (T = nil) or not SameText(T.Info.Path, Info.Path) then Exit;
  case T.Phys.Kind of
    pkResident:
      if T.Phys.MftRecord >= 0 then
        MessageDlg(Format('%s é pequeno: o NTFS guardou o conteúdo dentro do próprio ' +
        'registro %s da MFT, e não em clusters separados.'#13#10#13#10 +
        'Para ver onde ele está: abra o volume %s (como administrador), ' +
        'Navegar > Ir para registro da MFT (Ctrl+M) e digite %s.',
        [ExtractFileName(Info.Path), FmtNum(T.Phys.MftRecord), T.Phys.VolumeName,
        IntToStr(T.Phys.MftRecord)]), mtInformation, [mbOK], 0);
    pkNone:
      if T.Phys.Note <> '' then
        MessageDlg(T.Phys.Note + #13#10#13#10'O conteúdo aparece com o offset ' +
          'dentro do arquivo.', mtInformation, [mbOK], 0);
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
  Bad: Int64;
  Changes: TArray<TSectorChange>;
  MakeBackup: Boolean;
  Dlg: TSaveDialog;
  Err: string;
  W: IWritableSource;
begin
  T := ActiveTab;
  if (T = nil) or not T.IsModified then Exit;
  if not Supports(T.Source, IWritableSource, W) or not W.InEdit then
  begin
    MessageDlg('A edição não está ativa nesta aba.', mtWarning, [mbOK], 0);
    Exit;
  end;
  SS := T.Source.SectorSize;

  // 1. lista de setores alterados, com antes/depois (setores inteiros; o
  // último setor de um arquivo pode ser parcial e é completado com zeros)
  if not CollectChanges(T.Source, T.Edits, Changes, Bad) then
  begin
    MessageDlg(Format('O setor %d está ilegível e não pode ser gravado com segurança.',
      [Bad]), mtError, [mbOK], 0);
    Exit;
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
        WriteSectorBackup(Dlg.FileName, SS, Changes);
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
    if not W.Commit(Changes, ConfirmDismount, Err) then
    begin
      Screen.Cursor := crDefault;
      T.Hex.Invalidate;
      MessageDlg('A gravação falhou:'#13#10 + Err, mtError, [mbOK], 0);
      Exit;
    end;
  finally
    Screen.Cursor := crDefault;
  end;
  WriteLog(T, Changes);
  T.Edits.Clear;
  T.Scanned := False;
  T.Hex.Invalidate;
  if T.LastTemplate <> '' then
    FTemplates.ApplyAt(T.TemplateBase, T.LastTemplate);
  UpdateStatus;
  UpdateInspector;
  MessageDlg(Format('%d setor(es) gravado(s) e conferido(s) por releitura.',
    [Length(Changes)]), mtInformation, [mbOK], 0);
end;

procedure TMainForm.WriteLog(Tab: TDiskTab; const Changes: TArray<TSectorChange>);
var
  F: TextFile;
  LogName: string;
  I: Integer;
begin
  LogName := IncludeTrailingPathDelimiter(GetEnvironmentVariable('APPDATA')) +
    'DiskEditor\gravacoes.log';
  try
    ForceDirectories(ExtractFilePath(LogName));
    AssignFile(F, LogName);
    if FileExists(LogName) then Append(F) else Rewrite(F);
    try
      for I := 0 to High(Changes) do
        Writeln(F, Format('%s;%s;LBA %d;1 setor', [
          FormatDateTime('yyyy-mm-dd hh:nn:ss', Now), Tab.Info.Path, Changes[I].LBA]));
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
  Cur: TBytes;
  I, K, Count: Integer;
begin
  T := ActiveTab;
  if T = nil then Exit;
  SS := 0;
  Dlg := TOpenDialog.Create(Self);
  try
    Dlg.Title := 'Restaurar backup';
    Dlg.Filter := 'Backup de setores (*.dbk)|*.dbk';
    if not Dlg.Execute then Exit;
    try
      Changes := ReadSectorBackup(Dlg.FileName, SS);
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
  for I := 0 to High(Changes) do
    if (Changes[I].LBA < 0) or (Changes[I].LBA * SS >= T.Source.Size) then
    begin
      MessageDlg(Format('O backup tem o setor %d, fora deste disco.', [Changes[I].LBA]),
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
  T.Edits.BeginGroup;   // desfaz tudo num passo só
  try
    for I := 0 to High(Changes) do
    begin
      T.Hex.ReadAt(Changes[I].LBA * SS, SS, Cur);
      // Cur é menor que o setor só no fim de um arquivo: não passa do fim
      for K := 0 to Min(High(Changes[I].After), High(Cur)) do
        if Cur[K] <> Changes[I].After[K] then
        begin
          T.Edits.SetByte(Changes[I].LBA * SS + K, Changes[I].After[K]);
          Inc(Count);
        end;
    end;
  finally
    T.Edits.EndGroup;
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
  W: IWritableSource;
  Err: string;
begin
  if SOMENTE_VISUALIZACAO then Exit;   // somente visualização: edição bloqueada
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
    T.Hex.EditMode := False;
    if Supports(T.Source, IWritableSource, W) then
      W.EndEdit;               // fecha o handle de escrita
    T.Scanned := False;
    T.Hex.Invalidate;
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
    if not Supports(T.Source, IWritableSource, W) then
    begin
      MessageDlg('Esta origem não aceita gravação.', mtInformation, [mbOK], 0);
      Exit;
    end;
    if not W.BeginEdit(Err) then  // reabre com GENERIC_WRITE
    begin
      if (Pos('administrador', Err) > 0) and not IsElevated then
        AskElevate(Err)
      else
        MessageDlg('Não foi possível ativar a edição:'#13#10 + Err, mtError, [mbOK], 0);
      Exit;
    end;
    T.Hex.EditMode := True;
  end;
  UpdateStatus;
end;

{ Edição já ativada ao abrir (EDICAO_AUTOMATICA). Sem perguntas: se não der
  (somente leitura, sem administrador, arquivo em uso), a aba fica só para
  leitura e o F2 continua disponível. Disco/volume do Windows fica de fora. }
procedure TMainForm.AutoBeginEdit(T: TDiskTab);
var
  W: IWritableSource;
  Err: string;
begin
  if SOMENTE_VISUALIZACAO or not EDICAO_AUTOMATICA then Exit;
  if (T = nil) or T.Hex.EditMode or T.Info.IsSystem or T.Source.IsReadOnly then Exit;
  if not Supports(T.Source, IWritableSource, W) then Exit;
  if W.BeginEdit(Err) then
    T.Hex.EditMode := True;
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
    UpdateStatus;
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

function TMainForm.SearchWorker(Cancel: PBoolean; Report: TProgressProc): Int64;
begin
  Result := SearchPattern(FSrchSource, FSrchPattern, FSrchFold, FSrchStart,
    FSrchLo, FSrchHi, FSrchBackward, Cancel, Report);
end;

procedure TMainForm.RunSearch;
var
  T: TDiskTab;
  SS, Found: Int64;
begin
  T := ActiveTab;
  if T = nil then Exit;
  FSrchSource := T.Source;
  SS := FSrchSource.SectorSize;
  FSrchPattern := FSearch.Pattern;
  FSrchFold := (FSearch.Kind <> skHex) and not FSearch.CaseSensitive;
  FSrchBackward := FSearch.Backward;
  if FSearch.UseRange then
  begin
    FSrchLo := FSearch.FromLBA * SS;
    FSrchHi := (FSearch.ToLBA + 1) * SS;
  end
  else
  begin
    FSrchLo := 0;
    FSrchHi := FSrchSource.Size;
  end;
  if FSrchBackward then
    FSrchStart := T.Hex.CursorPos
  else
    FSrchStart := T.Hex.CursorPos + 1;

  Found := RunSearchWithProgress('Buscando...', SearchWorker);
  FSrchSource := nil;

  if Found >= 0 then
  begin
    JumpTo(Found);
    T.Hex.SetSelection(Found, Length(FSrchPattern));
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
  V: TVolumeInfo;
  C, SS: Int64;
begin
  T := ActiveTab;
  if T = nil then Exit;
  V := T.BestVolume(T.Hex.CursorPos);
  if (V.Kind = fsUnknown) or (V.ClusterSize <= 0) then
  begin
    MessageDlg('Cluster só existe dentro de um volume (NTFS, FAT32 ou exFAT).'#13#10 +
      'Coloque o cursor dentro da partição desejada (menu Navegar > Partição > ' +
      'Início) e tente de novo.', mtInformation, [mbOK], 0);
    Exit;
  end;
  SS := Max(1, T.Source.SectorSize);
  if T.Hex.CursorPos >= V.ClusterBase then
    C := (T.Hex.CursorPos - V.ClusterBase) div V.ClusterSize
  else
    C := 0;
  if V.Kind <> fsNTFS then
    C := Max(C, 2);   // em FAT o primeiro cluster de dados é o 2
  if AskNumber('Ir para cluster', Format('Cluster do volume %s em LBA %s ' +
    '(%s bytes por cluster):', [FsKindName(V.Kind), FmtNum(V.Base div SS),
    FmtNum(V.ClusterSize)]), C) then
    JumpTo(V.ClusterBase + C * V.ClusterSize);
end;

procedure TMainForm.DoGoMftRecord(Sender: TObject);
var
  T: TDiskTab;
  V: TVolumeInfo;
  N, Off: Int64;
  Msg: string;
begin
  T := ActiveTab;
  if T = nil then Exit;
  V := T.BestVolume(T.Hex.CursorPos, fsNTFS);
  if V.Kind <> fsNTFS then
  begin
    MessageDlg('Registro da MFT só existe em volume NTFS.'#13#10 +
      'Coloque o cursor dentro da partição NTFS (menu Navegar > Partição > Início) ' +
      'e tente de novo.', mtInformation, [mbOK], 0);
    Exit;
  end;
  N := 0;
  if (T.LastTemplate = TPL_MFT) and (V.MftRecordSize > 0) and
    (T.Hex.CursorPos >= V.MftOffset) then
    N := (T.Hex.CursorPos - V.MftOffset) div V.MftRecordSize;
  if not AskNumber('Ir para registro da MFT', 'Número do registro (0 = $MFT, ' +
    '5 = diretório raiz; os arquivos do usuário começam perto do 64):', N) then Exit;
  if not MftRecordOffset(V, T.ReadData, N, Off, Msg) then
  begin
    MessageDlg('Não foi possível localizar o registro: ' + Msg, mtWarning, [mbOK], 0);
    Exit;
  end;
  if JumpTo(Off) then
    FTemplates.ApplyAt(Off, TPL_MFT);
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
      ApplyAddressMode(TDiskTab(FPages.Pages[I]));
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
var
  S: string;
begin
  S := 'Disk Editor'#13#10#13#10 +
    'Editor de setores para discos físicos, volumes, arquivos-imagem e arquivos ' +
    '(com a posição de cada byte no disco físico).'#13#10 +
    'Templates: MBR, GPT, NTFS (boot sector e registro da MFT), FAT32 e exFAT.'#13#10#13#10 +
    'Object Pascal, compilado com Lazarus/Free Pascal (Win64).';
  if IsElevated then
    S := S + #13#10'Rodando como administrador.'
  else
    S := S + #13#10'Rodando sem privilégio de administrador (discos físicos e ' +
      'volumes não abrem).';
  MessageDlg(S, mtInformation, [mbOK], 0);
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

procedure TMainForm.FormClose(Sender: TObject; var CloseAction: TCloseAction);
begin
  FRescanTimer.Enabled := False;
  FreeAndNil(FDeviceWatch);
  SaveLayout;
end;

procedure TMainForm.FormShow(Sender: TObject);
begin
  if FStarted then Exit;
  FStarted := True;
  // a partir daqui a janela existe: passa a ouvir discos conectados/removidos
  FDeviceWatch := TDeviceWatch.Create(Handle, DeviceChanged);
  OpenFromCommandLine;
end;

{ Linha de comando: DiskEditor.exe [origem] [--offset=N] [--template="Nome"]
  origem = arquivo-imagem (.img .dd .bin .raw .vhd .ima .iso .dsk),
  qualquer outro arquivo (abre mostrando a posição no disco),
  \\.\PhysicalDriveN, \\.\C: ou DEMO-MBR/GPT/VOL.
  Também é o que acontece ao arrastar um arquivo sobre o .exe. }
procedure TMainForm.OpenFromCommandLine;
var
  I: Integer;
  P, Tpl: string;
  Off: Int64;
  HasOff: Boolean;
  Info: TDiskInfo;
  Demos: TArray<TDiskInfo>;
  T: TDiskTab;
begin
  Tpl := '';
  Off := 0;
  HasOff := False;
  for I := 1 to ParamCount do
  begin
    P := ParamStr(I);
    if SameText(Copy(P, 1, 9), '--offset=') then
      HasOff := TryStrToInt64(Copy(P, 10, MaxInt), Off)
    else if SameText(Copy(P, 1, 11), '--template=') then
      Tpl := Copy(P, 12, MaxInt)
    else if (P <> '') and (P[1] <> '-') then
    begin
      Info := Default(TDiskInfo);
      Info.Path := P;
      Info.SectorSize := 512;
      if IsDemoPath(P) then
      begin
        Demos := DemoDisks;
        for Info in Demos do
          if SameText(Info.Path, P) then Break;
      end
      else if SameText(Copy(P, 1, 17), '\\.\PhysicalDrive') then
      begin
        Info.Kind := skDisk;
        Info.IsSystem := True;   // sem saber, trata como disco do sistema
      end
      else if Copy(P, 1, 4) = '\\.\' then
      begin
        Info.Kind := skVolume;
        Info.IsSystem := True;
      end
      else if not IsImageExt(P) then
      begin
        OpenFilePath(P);
        Continue;
      end
      else
      begin
        Info.Kind := skImage;
        Info.Path := ExpandFileName(P);
        Info.Model := 'Arquivo-imagem';
        Info.Scheme := 'imagem';
      end;
      WelcomeOpenDisk(Self, Info);
    end;
  end;
  T := ActiveTab;
  if T = nil then Exit;
  if HasOff then
    JumpTo(Off);
  if Tpl <> '' then
    FTemplates.ApplyAt(T.Hex.CursorPos, Tpl);
end;

end.
