unit WelcomePage;

{ Aba "Welcome": lista de discos e volumes (modelo, tamanho, setor,
  esquema, partições) e atalhos para abrir disco ou arquivo-imagem. }

interface

uses
  System.SysUtils, System.Classes, Vcl.Controls, Vcl.StdCtrls, Vcl.ExtCtrls,
  Vcl.ComCtrls, Vcl.Graphics, UI.Contracts;

type
  TOpenDiskEvent = procedure(Sender: TObject; const Disk: TDiskInfo) of object;

  TWelcomePage = class(TPanel)
  private
    FTitle: TLabel;
    FSubtitle: TLabel;
    FList: TListView;
    FButtons: TPanel;
    FBtnOpen, FBtnImage, FBtnRefresh: TButton;
    FDisks: TArray<TDiskInfo>;
    FOnOpenDisk: TOpenDiskEvent;
    FOnOpenImage: TNotifyEvent;
    FOnRefresh: TNotifyEvent;
    procedure OpenSelected(Sender: TObject);
    procedure ImageClick(Sender: TObject);
    procedure RefreshClick(Sender: TObject);
    procedure ListSelect(Sender: TObject; Item: TListItem; Selected: Boolean);
    function MakeButton(const ACaption: string; AWidth: Integer; AClick: TNotifyEvent): TButton;
  public
    constructor Create(AOwner: TComponent); override;
    procedure SetDisks(const Disks: TArray<TDiskInfo>);
    property OnOpenDisk: TOpenDiskEvent read FOnOpenDisk write FOnOpenDisk;
    property OnOpenImage: TNotifyEvent read FOnOpenImage write FOnOpenImage;
    property OnRefresh: TNotifyEvent read FOnRefresh write FOnRefresh;
  end;

implementation

constructor TWelcomePage.Create(AOwner: TComponent);

  procedure AddCol(const ACaption: string; AWidth: Integer;
    AAlign: TAlignment = taLeftJustify);
  begin
    with FList.Columns.Add do
    begin
      Caption := ACaption;
      Width := AWidth;
      Alignment := AAlign;
    end;
  end;

begin
  inherited;
  BevelOuter := bvNone;
  ShowCaption := False;
  Color := clWindow;
  ParentBackground := False;
  Padding.SetBounds(16, 12, 16, 12);

  FTitle := TLabel.Create(Self);
  FTitle.Parent := Self;
  FTitle.Align := alTop;
  FTitle.Caption := 'Disk Editor';
  FTitle.Font.Size := 18;
  FTitle.Font.Style := [fsBold];

  FSubtitle := TLabel.Create(Self);
  FSubtitle.Parent := Self;
  FSubtitle.Align := alTop;
  FSubtitle.Top := 100;
  FSubtitle.Caption := 'Escolha um disco físico, volume ou arquivo-imagem. ' +
    'Tudo abre em somente leitura; a edição precisa ser ativada.';
  FSubtitle.Font.Color := clGrayText;
  FSubtitle.AlignWithMargins := True;
  FSubtitle.Margins.SetBounds(0, 2, 0, 10);

  FButtons := TPanel.Create(Self);
  FButtons.Parent := Self;
  FButtons.Align := alBottom;
  FButtons.Height := 40;
  FButtons.BevelOuter := bvNone;
  FButtons.ShowCaption := False;
  FButtons.ParentBackground := False;
  FButtons.Padding.SetBounds(0, 8, 0, 0);

  // alRight empilha da direita para a esquerda na ordem de criação
  FBtnOpen := MakeButton('Abrir selecionado', 130, OpenSelected);
  FBtnImage := MakeButton('Abrir arquivo-imagem...', 160, ImageClick);
  FBtnRefresh := MakeButton('Atualizar lista', 110, RefreshClick);
  FBtnOpen.Default := True;
  FBtnOpen.Enabled := False;

  FList := TListView.Create(Self);
  FList.Parent := Self;
  FList.Align := alClient;
  FList.ViewStyle := vsReport;
  FList.ReadOnly := True;
  FList.RowSelect := True;
  FList.HideSelection := False;
  FList.ColumnClick := False;
  AddCol('Disco / volume', 160);
  AddCol('Modelo', 200);
  AddCol('Tamanho', 90, taRightJustify);
  AddCol('Setor', 60, taRightJustify);
  AddCol('Esquema', 70);
  AddCol('Partições', 220);
  FList.OnDblClick := OpenSelected;
  FList.OnSelectItem := ListSelect;
end;

function TWelcomePage.MakeButton(const ACaption: string; AWidth: Integer;
  AClick: TNotifyEvent): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := FButtons;
  Result.Align := alRight;
  Result.Width := AWidth;
  Result.Caption := ACaption;
  Result.AlignWithMargins := True;
  Result.Margins.SetBounds(6, 0, 0, 0);
  Result.OnClick := AClick;
end;

procedure TWelcomePage.SetDisks(const Disks: TArray<TDiskInfo>);
var
  D: TDiskInfo;
begin
  FDisks := Disks;
  FList.Items.BeginUpdate;
  try
    FList.Items.Clear;
    for D in Disks do
      with FList.Items.Add do
      begin
        if D.IsSystem then
          Caption := D.Path + '  (Windows)'
        else
          Caption := D.Path;
        SubItems.Add(D.Model);
        SubItems.Add(FormatSize(D.Size));
        SubItems.Add(IntToStr(D.SectorSize));
        SubItems.Add(D.Scheme);
        SubItems.Add(D.Partitions);
      end;
  finally
    FList.Items.EndUpdate;
  end;
  FBtnOpen.Enabled := False;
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

procedure TWelcomePage.RefreshClick(Sender: TObject);
begin
  if Assigned(FOnRefresh) then FOnRefresh(Self);
end;

end.
