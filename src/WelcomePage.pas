unit WelcomePage;

{ Aba "Welcome": discos e volumes detectados (modelo, tamanho, setor,
  esquema, partições), o resultado da última detecção e atalhos para abrir
  disco, arquivo-imagem ou arquivo comum. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, Classes, Controls, StdCtrls, ExtCtrls, ComCtrls, Graphics,
  UI.Contracts;

type
  TOpenDiskEvent = procedure(Sender: TObject; const Disk: TDiskInfo) of object;

  TWelcomePage = class(TPanel)
  private
    FTitle: TLabel;
    FSubtitle: TLabel;
    FScanInfo: TLabel;
    FList: TListView;
    FButtons: TPanel;
    FBtnOpen, FBtnImage, FBtnFile, FBtnRefresh, FBtnAdmin: TButton;
    FDisks: TArray<TDiskInfo>;
    FOnOpenDisk: TOpenDiskEvent;
    FOnOpenImage: TNotifyEvent;
    FOnOpenFile: TNotifyEvent;
    FOnRefresh: TNotifyEvent;
    FOnElevate: TNotifyEvent;
    procedure AdminClick(Sender: TObject);
    procedure OpenSelected(Sender: TObject);
    procedure ImageClick(Sender: TObject);
    procedure FileClick(Sender: TObject);
    procedure RefreshClick(Sender: TObject);
    procedure ListSelect(Sender: TObject; Item: TListItem; Selected: Boolean);
    function MakeButton(const ACaption: string; AWidth: Integer; AClick: TNotifyEvent;
      ALeft: Integer): TButton;
    procedure AddCol(const ACaption: string; AWidth: Integer;
      AAlign: TAlignment = taLeftJustify);
  public
    constructor Create(AOwner: TComponent); override;
    { Mostra a lista; Reason aparece na linha do resultado (ex.: "dispositivo
      conectado"). A seleção atual é mantida se o item continuar na lista. }
    procedure SetDisks(const Disks: TArray<TDiskInfo>; const Reason: string = '');
    { Sem administrador: mostra o botão para reiniciar elevado. }
    procedure SetElevated(Value: Boolean);
    property Subtitle: TLabel read FSubtitle;
    property OnOpenDisk: TOpenDiskEvent read FOnOpenDisk write FOnOpenDisk;
    property OnOpenImage: TNotifyEvent read FOnOpenImage write FOnOpenImage;
    property OnOpenFile: TNotifyEvent read FOnOpenFile write FOnOpenFile;
    property OnRefresh: TNotifyEvent read FOnRefresh write FOnRefresh;
    property OnElevate: TNotifyEvent read FOnElevate write FOnElevate;
  end;

implementation

uses
  DiskEnum;

constructor TWelcomePage.Create(AOwner: TComponent);
begin
  inherited;
  BevelOuter := bvNone;
  Caption := '';
  Color := clWindow;
  ParentColor := False;
  BorderWidth := 14;

  FTitle := TLabel.Create(Self);
  FTitle.Parent := Self;
  FTitle.Align := alTop;
  FTitle.Caption := 'Disk Editor';
  FTitle.Font.Size := 18;
  FTitle.Font.Style := [fsBold];

  FSubtitle := TLabel.Create(Self);
  FSubtitle.Parent := Self;
  FSubtitle.Top := 100;
  FSubtitle.Align := alTop;
  FSubtitle.Caption := 'Escolha um disco físico, volume, imagem de disco ou arquivo. ' +
    'A edição já vem ativada: altere os bytes e salve (Ctrl+S). No disco do Windows, ' +
    'ative com F2.';
  FSubtitle.Font.Color := clGrayText;
  FSubtitle.BorderSpacing.Top := 2;
  FSubtitle.BorderSpacing.Bottom := 4;

  FScanInfo := TLabel.Create(Self);
  FScanInfo.Parent := Self;
  FScanInfo.Top := 200;
  FScanInfo.Align := alTop;
  FScanInfo.Caption := '';
  FScanInfo.Font.Color := TColor($00806040);
  FScanInfo.BorderSpacing.Bottom := 8;

  FButtons := TPanel.Create(Self);
  FButtons.Parent := Self;
  FButtons.Align := alBottom;
  FButtons.Height := 44;
  FButtons.BevelOuter := bvNone;
  FButtons.Caption := '';
  FButtons.BorderSpacing.Top := 8;

  // em alRight, quem tem Left maior fica mais à direita
  FBtnRefresh := MakeButton('Detectar discos', 120, RefreshClick, 1000);
  FBtnRefresh.Hint := 'Procura de novo os discos, cartões SD, pendrives e volumes (F5)';
  FBtnRefresh.ShowHint := True;
  FBtnImage := MakeButton('Abrir arquivo-imagem...', 170, ImageClick, 2000);
  FBtnImage.Hint := 'Imagem de disco (.img, .dd, .vhd): o offset é a posição dentro do disco da imagem';
  FBtnImage.ShowHint := True;
  FBtnFile := MakeButton('Abrir arquivo do disco...', 180, FileClick, 2500);
  FBtnFile.Hint := 'Qualquer arquivo (foto, documento...): a coluna da esquerda mostra ' +
    'onde cada byte está no disco físico';
  FBtnFile.ShowHint := True;
  FBtnOpen := MakeButton('Abrir selecionado', 140, OpenSelected, 3000);
  FBtnOpen.Default := True;
  FBtnOpen.Enabled := False;
  FBtnAdmin := MakeButton('Reiniciar como administrador', 200, AdminClick, 500);
  FBtnAdmin.Visible := False;

  FList := TListView.Create(Self);
  FList.Parent := Self;
  FList.Align := alClient;
  FList.ViewStyle := vsReport;
  FList.ReadOnly := True;
  FList.RowSelect := True;
  FList.HideSelection := False;
  FList.ColumnClick := False;
  AddCol('Disco / volume', 190);
  AddCol('Modelo', 210);
  AddCol('Tamanho', 90, taRightJustify);
  AddCol('Setor', 60, taRightJustify);
  AddCol('Esquema', 75);
  AddCol('Partições', 220);
  FList.OnDblClick := OpenSelected;
  FList.OnSelectItem := ListSelect;
end;

procedure TWelcomePage.AddCol(const ACaption: string; AWidth: Integer;
  AAlign: TAlignment);
var
  C: TListColumn;
begin
  C := FList.Columns.Add;
  C.Caption := ACaption;
  C.Width := AWidth;
  C.Alignment := AAlign;
end;

function TWelcomePage.MakeButton(const ACaption: string; AWidth: Integer;
  AClick: TNotifyEvent; ALeft: Integer): TButton;
begin
  Result := TButton.Create(Self);
  Result.Left := ALeft;
  Result.Parent := FButtons;
  Result.Align := alRight;
  Result.Width := AWidth;
  Result.Caption := ACaption;
  Result.BorderSpacing.Left := 6;
  Result.BorderSpacing.Top := 6;
  Result.OnClick := AClick;
end;

procedure TWelcomePage.SetDisks(const Disks: TArray<TDiskInfo>; const Reason: string);
var
  I: Integer;
  Item: TListItem;
  Keep, Info: string;
begin
  Keep := '';
  if (FList.Selected <> nil) and (FList.Selected.Index <= High(FDisks)) then
    Keep := FDisks[FList.Selected.Index].Path;
  FDisks := Disks;
  FList.Items.BeginUpdate;
  try
    FList.Items.Clear;
    for I := 0 to High(Disks) do
    begin
      Item := FList.Items.Add;
      if Disks[I].IsSystem then
        Item.Caption := Disks[I].Path + '  (Windows)'
      else
        Item.Caption := Disks[I].Path;
      Item.SubItems.Add(Disks[I].Model);
      if Disks[I].NoMedia then
      begin
        Item.SubItems.Add('—');
        Item.SubItems.Add('—');
      end
      else
      begin
        Item.SubItems.Add(FormatSize(Disks[I].Size));
        Item.SubItems.Add(IntToStr(Disks[I].SectorSize));
      end;
      Item.SubItems.Add(Disks[I].Scheme);
      Item.SubItems.Add(Disks[I].Partitions);
      if (Keep <> '') and SameText(Disks[I].Path, Keep) then
        Item.Selected := True;
    end;
  finally
    FList.Items.EndUpdate;
  end;
  FBtnOpen.Enabled := FList.Selected <> nil;
  Info := Format('Detectados: %s. Última verificação: %s',
    [ScanSummary(Disks), FormatDateTime('hh:nn:ss', Now)]);
  if Reason <> '' then
    Info := Info + ' (' + Reason + ')';
  FScanInfo.Caption := Info + '.';
end;

procedure TWelcomePage.SetElevated(Value: Boolean);
begin
  FBtnAdmin.Visible := not Value;
end;

procedure TWelcomePage.AdminClick(Sender: TObject);
begin
  if Assigned(FOnElevate) then FOnElevate(Self);
end;

procedure TWelcomePage.ListSelect(Sender: TObject; Item: TListItem; Selected: Boolean);
begin
  FBtnOpen.Enabled := FList.Selected <> nil;
end;

procedure TWelcomePage.OpenSelected(Sender: TObject);
begin
  if (FList.Selected = nil) or (FList.Selected.Index > High(FDisks)) then Exit;
  if Assigned(FOnOpenDisk) then
    FOnOpenDisk(Self, FDisks[FList.Selected.Index]);
end;

procedure TWelcomePage.ImageClick(Sender: TObject);
begin
  if Assigned(FOnOpenImage) then FOnOpenImage(Self);
end;

procedure TWelcomePage.FileClick(Sender: TObject);
begin
  if Assigned(FOnOpenFile) then FOnOpenFile(Self);
end;

procedure TWelcomePage.RefreshClick(Sender: TObject);
begin
  if Assigned(FOnRefresh) then FOnRefresh(Self);
end;

end.
