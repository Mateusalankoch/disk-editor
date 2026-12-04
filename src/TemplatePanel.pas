unit TemplatePanel;

{ Painel Templates: combo, setas anterior/próximo, campo setor:offset e
  árvore Nome/Offset/Valor. A árvore é um TListView virtual (OwnerData)
  com os nós achatados, para não depender de componentes de terceiros. }

{$mode delphi}{$H+}

interface

uses
  LCLType, LCLIntf, SysUtils, Classes, Types, Generics.Collections, Controls,
  StdCtrls, ExtCtrls, ComCtrls, Buttons, Graphics, UI.Contracts;

type
  { Contexto (volume, tamanho do setor e do disco) para a posição. }
  TContextFunc = function(Offset: Int64): TTemplateContext of object;
  TFieldEvent = procedure(Sender: TObject; AbsStart: Int64; Len: Integer) of object;
  TLinkEvent = procedure(Sender: TObject; Target: Int64) of object;

  TFlatNode = record
    Node: TTemplateNode;
    Depth: Integer;
  end;

  TTemplatePanel = class(TPanel)
  private
    FTop: TPanel;
    FCombo: TComboBox;
    FPrev, FNext: TSpeedButton;
    FPos: TEdit;
    FTree: TListView;
    FTemplates: TArray<ITemplate>;
    FRoot: TTemplateNode;
    FBase: Int64;
    FFlat: TList<TFlatNode>;
    FCollapsed: TList<TTemplateNode>;
    FReader: TReadFunc;
    FContext: TContextFunc;
    FSectorSize: Cardinal;
    FOnSelectField: TFieldEvent;
    FOnLink: TLinkEvent;
    FOnApplied: TNotifyEvent;
    procedure Rebuild;
    procedure AddFlat(Node: TTemplateNode; Depth: Integer);
    function CurrentTemplate: ITemplate;
    function StepSize: Integer;
    procedure UpdatePosText;
    procedure TreeData(Sender: TObject; Item: TListItem);
    procedure TreeMouseDown(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure TreeMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
    procedure TreeDblClick(Sender: TObject);
    procedure TreeKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure TreeDrawItem(Sender: TCustomListView; Item: TListItem;
      State: TCustomDrawState; Stage: TCustomDrawStage; var DefaultDraw: Boolean);
    procedure TreeDrawSubItem(Sender: TCustomListView; Item: TListItem;
      SubItem: Integer; State: TCustomDrawState; Stage: TCustomDrawStage;
      var DefaultDraw: Boolean);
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
    property ContextProvider: TContextFunc read FContext write FContext;
    function TemplateName: string;
    property SectorSize: Cardinal read FSectorSize write FSectorSize;
    property OnSelectField: TFieldEvent read FOnSelectField write FOnSelectField;
    property OnLink: TLinkEvent read FOnLink write FOnLink;
    property OnApplied: TNotifyEvent read FOnApplied write FOnApplied;
  end;

implementation

const
  GLYPH_OPEN = '▾ ';
  GLYPH_CLOSED = '▸ ';
  GLYPH_LEAF = '   ';

constructor TTemplatePanel.Create(AOwner: TComponent);
var
  Col: TListColumn;
begin
  inherited;
  BevelOuter := bvNone;
  Caption := '';
  FSectorSize := 512;
  FFlat := TList<TFlatNode>.Create;
  FCollapsed := TList<TTemplateNode>.Create;

  FTop := TPanel.Create(Self);
  FTop.Parent := Self;
  FTop.Align := alTop;
  FTop.Height := 32;
  FTop.BevelOuter := bvNone;
  FTop.Caption := '';

  // em alRight, quem tem Left maior fica mais à direita: Prev, Next, Pos
  FPos := TEdit.Create(Self);
  FPos.Left := 3000;
  FPos.Parent := FTop;
  FPos.Align := alRight;
  FPos.Width := 110;
  FPos.BorderSpacing.Around := 3;
  FPos.Hint := 'Setor:offset onde o template está aplicado. Digite e tecle Enter para mudar.';
  FPos.ShowHint := True;
  FPos.OnKeyPress := PosKeyPress;

  FNext := TSpeedButton.Create(Self);
  FNext.Left := 2000;
  FNext.Parent := FTop;
  FNext.Align := alRight;
  FNext.Width := 28;
  FNext.Caption := '▼';
  FNext.Font.Color := clGreen;
  FNext.Hint := 'Próxima estrutura';
  FNext.ShowHint := True;
  FNext.OnClick := NextClick;

  FPrev := TSpeedButton.Create(Self);
  FPrev.Left := 1000;
  FPrev.Parent := FTop;
  FPrev.Align := alRight;
  FPrev.Width := 28;
  FPrev.Caption := '▲';
  FPrev.Font.Color := clGreen;
  FPrev.Hint := 'Estrutura anterior';
  FPrev.ShowHint := True;
  FPrev.OnClick := PrevClick;

  FCombo := TComboBox.Create(Self);
  FCombo.Parent := FTop;
  FCombo.Align := alClient;
  FCombo.BorderSpacing.Around := 3;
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
  Col := FTree.Columns.Add; Col.Caption := 'Nome'; Col.Width := 200;
  Col := FTree.Columns.Add; Col.Caption := 'Offset'; Col.Width := 55;
  Col.Alignment := taRightJustify;
  Col := FTree.Columns.Add; Col.Caption := 'Valor'; Col.Width := 150;
  FTree.OnData := TreeData;
  FTree.OnMouseDown := TreeMouseDown;
  FTree.OnMouseMove := TreeMouseMove;
  FTree.OnDblClick := TreeDblClick;
  FTree.OnKeyDown := TreeKeyDown;
  FTree.OnAdvancedCustomDrawItem := TreeDrawItem;
  FTree.OnAdvancedCustomDrawSubItem := TreeDrawSubItem;
end;

destructor TTemplatePanel.Destroy;
begin
  FTree.OnData := nil;
  FTree.OnAdvancedCustomDrawItem := nil;
  FTree.OnAdvancedCustomDrawSubItem := nil;
  FreeAndNil(FRoot);
  FFlat.Free;
  FCollapsed.Free;
  inherited;
end;

procedure TTemplatePanel.SetTemplates(const T: TArray<ITemplate>);
var
  I: Integer;
begin
  FTemplates := T;
  FCombo.Items.Clear;
  for I := 0 to High(T) do
    FCombo.Items.Add(T[I].Name);
  if FCombo.Items.Count > 0 then
    FCombo.ItemIndex := 0;
end;

function TTemplatePanel.CurrentTemplate: ITemplate;
begin
  if (FCombo.ItemIndex < 0) or (FCombo.ItemIndex > High(FTemplates)) then
    Exit(nil);
  Result := FTemplates[FCombo.ItemIndex];
end;

function TTemplatePanel.TemplateName: string;
begin
  if FCombo.ItemIndex >= 0 then
    Result := FCombo.Items[FCombo.ItemIndex]
  else
    Result := '';
end;

{ Passo das setas: o tamanho real da estrutura (um registro da MFT pode ter
  4 KB), senão o tamanho padrão do template. }
function TTemplatePanel.StepSize: Integer;
var
  Tpl: ITemplate;
begin
  Result := 0;
  if (FRoot <> nil) and (FRoot.Size > 0) then
    Result := FRoot.Size;
  if Result <= 0 then
  begin
    Tpl := CurrentTemplate;
    if Tpl <> nil then Result := Tpl.Size;
  end;
  if Result <= 0 then Result := 512;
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
  Ctx: TTemplateContext;
begin
  if TemplateName <> '' then
  begin
    Idx := FCombo.Items.IndexOf(TemplateName);
    if Idx < 0 then
      Exit;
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
      if Assigned(FContext) then
        Ctx := FContext(Offset)
      else
        Ctx := DefaultContext(FSectorSize);
      if not Assigned(Ctx.Read) then
        Ctx.Read := FReader;
      FRoot := Tpl.Parse(Data, Offset, Ctx);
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
  F: TFlatNode;
  I: Integer;
begin
  F.Node := Node;
  F.Depth := Depth;
  FFlat.Add(F);
  if FCollapsed.Contains(Node) then Exit;
  for I := 0 to Node.Children.Count - 1 do
    AddFlat(Node.Children[I], Depth + 1);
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
  F: TFlatNode;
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
  Item.SubItems.Clear;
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
  GlyphEnd := FTree.Canvas.TextWidth(StringOfChar(' ', FFlat[Item.Index].Depth * 3) +
    GLYPH_OPEN) + 10;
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
begin
  if (Item = nil) or (Item.Index >= FFlat.Count) then Exit;
  Sender.Canvas.Font.Color := clWindowText;
  if FFlat[Item.Index].Node.Children.Count > 0 then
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
  if (Item = nil) or (Item.Index >= FFlat.Count) then Exit;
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
      Sender.Canvas.Font.Color := clBlue;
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
  Step: Integer;
begin
  if CurrentTemplate = nil then Exit;
  Step := StepSize;
  if FBase - Step >= 0 then
  begin
    ApplyAt(FBase - Step);
    if Assigned(FOnLink) then FOnLink(Self, FBase);
  end;
end;

procedure TTemplatePanel.NextClick(Sender: TObject);
begin
  if CurrentTemplate = nil then Exit;
  ApplyAt(FBase + StepSize);
  if Assigned(FOnLink) then FOnLink(Self, FBase);
end;

procedure TTemplatePanel.PosKeyPress(Sender: TObject; var Key: Char);
var
  S: string;
  P: Integer;
  Sec, Off: Int64;
begin
  if Key <> #13 then Exit;
  Key := #0;
  S := Trim(FPos.Text);
  P := Pos(':', S);
  Off := 0;
  if P > 0 then
  begin
    if not TryStrToInt64(Trim(Copy(S, P + 1, MaxInt)), Off) then
      Off := 0;
    S := Trim(Copy(S, 1, P - 1));
  end;
  if TryStrToInt64(S, Sec) then
  begin
    ApplyAt(Sec * FSectorSize + Off);
    if Assigned(FOnLink) then FOnLink(Self, FBase);
  end
  else
    UpdatePosText;
end;

end.
