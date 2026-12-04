unit TemplatePanel;

{ Painel Templates: combo, setas anterior/próximo, campo setor:offset e
  árvore Nome/Offset/Valor. A árvore é um TListView virtual (OwnerData)
  com os nós achatados, para não depender de componentes de terceiros.
  Se o projeto adotar Virtual-TreeView depois, só esta unit muda. }

interface

uses
  Winapi.Windows, System.SysUtils, System.Classes, System.Types,
  System.Generics.Collections, Vcl.Controls, Vcl.StdCtrls, Vcl.ExtCtrls,
  Vcl.ComCtrls, Vcl.Buttons, Vcl.Graphics, UI.Contracts;

type
  TReadFunc = reference to function(Off: Int64; Count: Integer; out Data: TBytes): Boolean;
  TFieldEvent = procedure(Sender: TObject; AbsStart: Int64; Len: Integer) of object;
  TLinkEvent = procedure(Sender: TObject; Target: Int64) of object;

  TTemplatePanel = class(TPanel)
  private type
    TFlat = record
      Node: TTemplateNode;
      Depth: Integer;
    end;
  private
    FTop: TPanel;
    FCombo: TComboBox;
    FPrev, FNext: TSpeedButton;
    FPos: TEdit;
    FTree: TListView;
    FTemplates: TArray<ITemplate>;
    FRoot: TTemplateNode;
    FBase: Int64;
    FFlat: TList<TFlat>;
    FCollapsed: TList<TTemplateNode>;
    FReader: TReadFunc;
    FSectorSize: Cardinal;
    FOnSelectField: TFieldEvent;
    FOnLink: TLinkEvent;
    FOnApplied: TNotifyEvent;
    procedure Rebuild;
    procedure AddFlat(Node: TTemplateNode; Depth: Integer);
    function CurrentTemplate: ITemplate;
    procedure UpdatePosText;
    procedure TreeData(Sender: TObject; Item: TListItem);
    procedure TreeMouseDown(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure TreeDblClick(Sender: TObject);
    procedure TreeKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure TreeDrawSubItem(Sender: TCustomListView; Item: TListItem;
      SubItem: Integer; State: TCustomDrawState; Stage: TCustomDrawStage;
      var DefaultDraw: Boolean);
    procedure TreeDrawItem(Sender: TCustomListView; Item: TListItem;
      State: TCustomDrawState; Stage: TCustomDrawStage; var DefaultDraw: Boolean);
    procedure TreeMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
    procedure ComboChange(Sender: TObject);
    procedure PrevClick(Sender: TObject);
    procedure NextClick(Sender: TObject);
    procedure PosKeyPress(Sender: TObject; var Key: Char);
    procedure ToggleIndex(Index: Integer);
    function ColumnAt(X: Integer): Integer;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    procedure SetTemplates(const T: TArray<ITemplate>);
    { Aplica o template escolhido (ou TemplateName) em Offset absoluto. }
    procedure ApplyAt(Offset: Int64; const TemplateName: string = '');
    procedure Clear;
    property Root: TTemplateNode read FRoot;
    property BaseOffset: Int64 read FBase;
    property Reader: TReadFunc read FReader write FReader;
    property SectorSize: Cardinal read FSectorSize write FSectorSize;
    property OnSelectField: TFieldEvent read FOnSelectField write FOnSelectField;
    property OnLink: TLinkEvent read FOnLink write FOnLink;
    property OnApplied: TNotifyEvent read FOnApplied write FOnApplied;
  end;

implementation

const
  GLYPH_OPEN = #$25BE + ' ';    // ▾
  GLYPH_CLOSED = #$25B8 + ' ';  // ▸
  GLYPH_LEAF = '   ';

constructor TTemplatePanel.Create(AOwner: TComponent);
var
  Col: TListColumn;
begin
  inherited;
  BevelOuter := bvNone;
  ShowCaption := False;
  FSectorSize := 512;
  FFlat := TList<TFlat>.Create;
  FCollapsed := TList<TTemplateNode>.Create;

  FTop := TPanel.Create(Self);
  FTop.Parent := Self;
  FTop.Align := alTop;
  FTop.Height := 30;
  FTop.BevelOuter := bvNone;
  FTop.ShowCaption := False;

  FPos := TEdit.Create(Self);
  FPos.Parent := FTop;
  FPos.Align := alRight;
  FPos.Width := 110;
  FPos.AlignWithMargins := True;
  FPos.Hint := 'Setor:offset onde o template está aplicado. Digite e tecle Enter para mudar.';
  FPos.ShowHint := True;
  FPos.OnKeyPress := PosKeyPress;

  FNext := TSpeedButton.Create(Self);
  FNext.Parent := FTop;
  FNext.Align := alRight;
  FNext.Width := 26;
  FNext.Caption := #$25BC;  // ▼
  FNext.Font.Color := clGreen;
  FNext.Hint := 'Próxima estrutura';
  FNext.ShowHint := True;
  FNext.OnClick := NextClick;

  FPrev := TSpeedButton.Create(Self);
  FPrev.Parent := FTop;
  FPrev.Align := alRight;
  FPrev.Width := 26;
  FPrev.Caption := #$25B2;  // ▲
  FPrev.Font.Color := clGreen;
  FPrev.Hint := 'Estrutura anterior';
  FPrev.ShowHint := True;
  FPrev.OnClick := PrevClick;

  FCombo := TComboBox.Create(Self);
  FCombo.Parent := FTop;
  FCombo.Align := alClient;
  FCombo.AlignWithMargins := True;
  FCombo.Style := csDropDownList;
  FCombo.OnChange := ComboChange;

  FTree := TListView.Create(Self);
  FTree.Parent := Self;
  FTree.Align := alClient;
  FTree.ViewStyle := vsReport;
  FTree.OwnerData := True;
  FTree.ReadOnly := True;
  FTree.RowSelect := True;
  FTree.HideSelection := False;
  FTree.ColumnClick := False;
  Col := FTree.Columns.Add; Col.Caption := 'Nome'; Col.Width := 190;
  Col := FTree.Columns.Add; Col.Caption := 'Offset'; Col.Width := 55;
  Col.Alignment := taRightJustify;
  Col := FTree.Columns.Add; Col.Caption := 'Valor'; Col.Width := 140;
  FTree.OnData := TreeData;
  FTree.OnMouseDown := TreeMouseDown;
  FTree.OnMouseMove := TreeMouseMove;
  FTree.OnDblClick := TreeDblClick;
  FTree.OnKeyDown := TreeKeyDown;
  FTree.OnAdvancedCustomDrawSubItem := TreeDrawSubItem;
  FTree.OnAdvancedCustomDrawItem := TreeDrawItem;
end;

destructor TTemplatePanel.Destroy;
begin
  FRoot.Free;
  FFlat.Free;
  FCollapsed.Free;
  inherited;
end;

procedure TTemplatePanel.SetTemplates(const T: TArray<ITemplate>);
var
  Tpl: ITemplate;
begin
  FTemplates := T;
  FCombo.Items.Clear;
  for Tpl in T do
    FCombo.Items.Add(Tpl.Name);
  if FCombo.Items.Count > 0 then
    FCombo.ItemIndex := 0;
end;

function TTemplatePanel.CurrentTemplate: ITemplate;
begin
  if (FCombo.ItemIndex < 0) or (FCombo.ItemIndex > High(FTemplates)) then
    Exit(nil);
  Result := FTemplates[FCombo.ItemIndex];
end;

procedure TTemplatePanel.Clear;
begin
  FreeAndNil(FRoot);
  FCollapsed.Clear;
  FFlat.Clear;
  FTree.Items.Count := 0;
  FTree.Invalidate;
  FPos.Text := '';
end;

procedure TTemplatePanel.ApplyAt(Offset: Int64; const TemplateName: string);
var
  Tpl: ITemplate;
  Data: TBytes;
  Idx: Integer;
begin
  if TemplateName <> '' then
  begin
    Idx := FCombo.Items.IndexOf(TemplateName);
    if Idx < 0 then
      Exit;   // template ainda não implementado (ex.: GPT Header)
    FCombo.ItemIndex := Idx;
  end;
  Tpl := CurrentTemplate;
  if (Tpl = nil) or not Assigned(FReader) then Exit;
  if Offset < 0 then Offset := 0;
  Clear;
  FBase := Offset;
  if not FReader(Offset, Tpl.Size, Data) then
  begin
    FRoot := TTemplateNode.Create(Tpl.Name, 0, 0, 'setor ilegível');
    FRoot.Invalid := True;
  end
  else
    try
      FRoot := Tpl.Parse(Data, Offset);
    except
      // um parser nunca deve derrubar a tela
      on E: Exception do
      begin
        FRoot := TTemplateNode.Create(Tpl.Name, 0, 0, 'inválido: ' + E.Message);
        FRoot.Invalid := True;
      end;
    end;
  UpdatePosText;
  Rebuild;
  if Assigned(FOnApplied) then
    FOnApplied(Self);
end;

procedure TTemplatePanel.UpdatePosText;
begin
  if FSectorSize = 0 then FSectorSize := 512;
  FPos.Text := Format('%d:%.3d', [FBase div FSectorSize, FBase mod FSectorSize]);
end;

procedure TTemplatePanel.AddFlat(Node: TTemplateNode; Depth: Integer);
var
  F: TFlat;
  C: TTemplateNode;
begin
  F.Node := Node;
  F.Depth := Depth;
  FFlat.Add(F);
  if FCollapsed.Contains(Node) then Exit;
  for C in Node.Children do
    AddFlat(C, Depth + 1);
end;

procedure TTemplatePanel.Rebuild;
begin
  FFlat.Clear;
  if FRoot <> nil then
    AddFlat(FRoot, 0);
  FTree.Items.Count := FFlat.Count;
  FTree.Invalidate;
end;

procedure TTemplatePanel.TreeData(Sender: TObject; Item: TListItem);
var
  F: TFlat;
  G: string;
begin
  if Item.Index >= FFlat.Count then Exit;
  F := FFlat[Item.Index];
  if F.Node.Children.Count = 0 then
    G := GLYPH_LEAF
  else if FCollapsed.Contains(F.Node) then
    G := GLYPH_CLOSED
  else
    G := GLYPH_OPEN;
  Item.Caption := StringOfChar(' ', F.Depth * 3) + G + F.Node.Name;
  Item.SubItems.Add(IntToStr(F.Node.Offset));
  Item.SubItems.Add(F.Node.ValueText);
end;

procedure TTemplatePanel.ToggleIndex(Index: Integer);
var
  N: TTemplateNode;
begin
  if (Index < 0) or (Index >= FFlat.Count) then Exit;
  N := FFlat[Index].Node;
  if N.Children.Count = 0 then Exit;
  if FCollapsed.Contains(N) then
    FCollapsed.Remove(N)
  else
    FCollapsed.Add(N);
  Rebuild;
end;

function TTemplatePanel.ColumnAt(X: Integer): Integer;
var
  I, Acc: Integer;
begin
  Acc := -GetScrollPos(FTree.Handle, SB_HORZ);
  for I := 0 to FTree.Columns.Count - 1 do
  begin
    Inc(Acc, FTree.Columns[I].Width);
    if X < Acc then Exit(I);
  end;
  Result := -1;
end;

procedure TTemplatePanel.TreeMouseDown(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  Item: TListItem;
  N: TTemplateNode;
  GlyphEnd: Integer;
begin
  Item := FTree.GetItemAt(X, Y);
  if (Item = nil) or (Button <> mbLeft) or (Item.Index >= FFlat.Count) then Exit;
  N := FFlat[Item.Index].Node;

  // clique no triângulo: expande/recolhe
  GlyphEnd := FTree.Canvas.TextWidth(StringOfChar(' ', FFlat[Item.Index].Depth * 3) + GLYPH_OPEN) + 8;
  if (ColumnAt(X) = 0) and (X < GlyphEnd) and (N.Children.Count > 0) then
  begin
    ToggleIndex(Item.Index);
    Exit;
  end;

  // clique num valor sublinhado: segue o link
  if (ColumnAt(X) = 2) and (N.LinkTarget >= 0) and Assigned(FOnLink) then
  begin
    FOnLink(Self, N.LinkTarget);
    Exit;
  end;

  if (N.Size > 0) and Assigned(FOnSelectField) then
    FOnSelectField(Self, FBase + N.Offset, N.Size);
end;

procedure TTemplatePanel.TreeMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
var
  Item: TListItem;
begin
  Item := FTree.GetItemAt(X, Y);
  if (Item <> nil) and (Item.Index < FFlat.Count) and (ColumnAt(X) = 2) and
    (FFlat[Item.Index].Node.LinkTarget >= 0) then
    FTree.Cursor := crHandPoint
  else
    FTree.Cursor := crDefault;
end;

procedure TTemplatePanel.TreeDblClick(Sender: TObject);
begin
  if FTree.Selected <> nil then
    ToggleIndex(FTree.Selected.Index);
end;

procedure TTemplatePanel.TreeKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
var
  N: TTemplateNode;
begin
  if (FTree.Selected = nil) or (FTree.Selected.Index >= FFlat.Count) then Exit;
  N := FFlat[FTree.Selected.Index].Node;
  case Key of
    VK_RIGHT, VK_LEFT:
      if (N.Children.Count > 0) and
        ((Key = VK_RIGHT) = FCollapsed.Contains(N)) then
      begin
        ToggleIndex(FTree.Selected.Index);
        Key := 0;
      end;
    VK_RETURN:
      begin
        if (N.LinkTarget >= 0) and Assigned(FOnLink) then
          FOnLink(Self, N.LinkTarget)
        else if (N.Size > 0) and Assigned(FOnSelectField) then
          FOnSelectField(Self, FBase + N.Offset, N.Size);
        Key := 0;
      end;
  end;
end;

procedure TTemplatePanel.TreeDrawItem(Sender: TCustomListView; Item: TListItem;
  State: TCustomDrawState; Stage: TCustomDrawStage; var DefaultDraw: Boolean);
var
  N: TTemplateNode;
begin
  if Item.Index >= FFlat.Count then Exit;
  N := FFlat[Item.Index].Node;
  Sender.Canvas.Font.Color := clWindowText;
  if N.Children.Count > 0 then
    Sender.Canvas.Font.Style := [fsBold]
  else
    Sender.Canvas.Font.Style := [];
end;

procedure TTemplatePanel.TreeDrawSubItem(Sender: TCustomListView; Item: TListItem;
  SubItem: Integer; State: TCustomDrawState; Stage: TCustomDrawStage;
  var DefaultDraw: Boolean);
var
  N: TTemplateNode;
begin
  if Item.Index >= FFlat.Count then Exit;
  N := FFlat[Item.Index].Node;
  Sender.Canvas.Font.Style := [];
  Sender.Canvas.Font.Color := clWindowText;
  if SubItem = 1 then
  begin
    if N.Children.Count > 0 then
      Sender.Canvas.Font.Style := [fsBold];
  end
  else if SubItem = 2 then
  begin
    if N.Invalid then
      Sender.Canvas.Font.Color := clRed
    else if N.LinkTarget >= 0 then
    begin
      Sender.Canvas.Font.Color := clHotLight;
      Sender.Canvas.Font.Style := [fsUnderline];
    end;
  end;
end;

procedure TTemplatePanel.ComboChange(Sender: TObject);
begin
  if FRoot <> nil then
    ApplyAt(FBase);
end;

procedure TTemplatePanel.PrevClick(Sender: TObject);
var
  Tpl: ITemplate;
begin
  Tpl := CurrentTemplate;
  if (Tpl <> nil) and (FBase - Tpl.Size >= 0) then
  begin
    ApplyAt(FBase - Tpl.Size);
    if Assigned(FOnLink) then FOnLink(Self, FBase);
  end;
end;

procedure TTemplatePanel.NextClick(Sender: TObject);
var
  Tpl: ITemplate;
begin
  Tpl := CurrentTemplate;
  if Tpl <> nil then
  begin
    ApplyAt(FBase + Tpl.Size);
    if Assigned(FOnLink) then FOnLink(Self, FBase);
  end;
end;

procedure TTemplatePanel.PosKeyPress(Sender: TObject; var Key: Char);
var
  Parts: TArray<string>;
  Sec, Off: Int64;
begin
  if Key <> #13 then Exit;
  Key := #0;
  Parts := FPos.Text.Split([':']);
  if (Length(Parts) >= 1) and TryStrToInt64(Trim(Parts[0]), Sec) then
  begin
    Off := 0;
    if (Length(Parts) >= 2) and not TryStrToInt64(Trim(Parts[1]), Off) then
      Off := 0;
    ApplyAt(Sec * FSectorSize + Off);
    if Assigned(FOnLink) then FOnLink(Self, FBase);
  end
  else
    UpdatePosText;
end;

end.
