unit HexView;

{ Controle visual do hexadecimal. Desenha só as linhas visíveis e pede
  à origem apenas esses bytes, então um disco de vários TB abre tão rápido
  quanto um pendrive. Todo offset é Int64. }

interface

uses
  Winapi.Windows, Winapi.Messages, System.SysUtils, System.Classes,
  System.Generics.Collections, System.Math, Vcl.Controls, Vcl.Graphics,
  Vcl.Forms, Vcl.Clipbrd, UI.Contracts;

type
  THexPane = (hpHex, hpText);
  TCopyFormat = (cfHex, cfText, cfPascal, cfC);

  THexHighlight = record
    Start: Int64;
    Len: Int64;
    Color: TColor;
  end;

  THexView = class(TCustomControl)
  private const
    SCROLL_RANGE = 100000;     // faixa da scrollbar quando o disco é grande
    MAX_COPY = 1024 * 1024;    // limite de bytes copiados
  private
    FSource: IDiskSource;
    FEditBuffer: IEditBuffer;
    FBytesPerRow: Integer;
    FOffsetHex: Boolean;
    FShowAscii: Boolean;
    FShowUnicode: Boolean;
    FEditMode: Boolean;
    FTopRow: Int64;
    FCursor: Int64;
    FAnchor: Int64;            // -1 = sem seleção
    FPane: THexPane;
    FNibble: Integer;          // 0 = alto, 1 = baixo
    FMouseDown: Boolean;
    FCW, FLH: Integer;         // largura do caractere, altura da linha
    FScaled: Boolean;
    FHighlights: TList<THexHighlight>;
    // bytes da tela atual
    FViewStart: Int64;
    FViewData: TBytes;
    FViewValid: TArray<Boolean>;
    FOnCursorMove: TNotifyEvent;
    FOnSelectionChange: TNotifyEvent;
    procedure SetSource(const Value: IDiskSource);
    procedure SetBytesPerRow(Value: Integer);
    procedure SetOffsetHex(Value: Boolean);
    procedure SetShowAscii(Value: Boolean);
    procedure SetShowUnicode(Value: Boolean);
    procedure SetEditMode(Value: Boolean);
    procedure SetTopRow(Value: Int64);
    function TotalRows: Int64;
    function VisibleRows: Integer;
    function MaxTopRow: Int64;
    function XHex: Integer;
    function HexByteX(I: Integer): Integer;
    function XAscii: Integer;
    function XUnicode: Integer;
    procedure UpdateMetrics;
    procedure UpdateScrollBar;
    procedure LoadView;
    function ViewByte(Off: Int64; out B: Byte): Boolean;
    function HitTest(X, Y: Integer; out Off: Int64; out Pane: THexPane): Boolean;
    procedure MoveCursor(NewPos: Int64; Extend: Boolean);
    procedure EnsureVisible(Off: Int64);
    function HighlightColor(Off: Int64; out C: TColor): Boolean;
    procedure DoCursorMove;
    procedure WriteByte(Off: Int64; Value: Byte);
    procedure WMVScroll(var Msg: TWMVScroll); message WM_VSCROLL;
    procedure WMGetDlgCode(var Msg: TWMGetDlgCode); message WM_GETDLGCODE;
    procedure CMFontChanged(var Msg: TMessage); message CM_FONTCHANGED;
  protected
    procedure CreateParams(var Params: TCreateParams); override;
    procedure CreateWnd; override;
    procedure Paint; override;
    procedure Resize; override;
    procedure KeyDown(var Key: Word; Shift: TShiftState); override;
    procedure KeyPress(var Key: Char); override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Integer); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    function DoMouseWheel(Shift: TShiftState; WheelDelta: Integer;
      MousePos: TPoint): Boolean; override;
    procedure DoExit; override;
    procedure DoEnter; override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    { Salta para Off: cursor no byte e linha no topo da tela. }
    procedure GoToOffset(Off: Int64);
    procedure SetSelection(Start, Len: Int64);
    function SelStart: Int64;
    function SelLength: Int64;
    function HasSelection: Boolean;
    function ReadAt(Off: Int64; Count: Integer; out Data: TBytes): Boolean;
    procedure CopySelection(Fmt: TCopyFormat);
    procedure FillSelection(Value: Byte);
    function PasteHex(const S: string): Integer;
    procedure ClearHighlights;
    procedure AddHighlight(Start, Len: Int64; Color: TColor);
    procedure Refresh;
    property Source: IDiskSource read FSource write SetSource;
    property EditBuffer: IEditBuffer read FEditBuffer write FEditBuffer;
    property CursorPos: Int64 read FCursor;
    property TopRow: Int64 read FTopRow write SetTopRow;
    property ActivePane: THexPane read FPane;
  published
    property Align;
    property Font;
    property PopupMenu;
    property TabStop default True;
    property BytesPerRow: Integer read FBytesPerRow write SetBytesPerRow default 16;
    property OffsetHex: Boolean read FOffsetHex write SetOffsetHex default True;
    property ShowAscii: Boolean read FShowAscii write SetShowAscii default True;
    property ShowUnicode: Boolean read FShowUnicode write SetShowUnicode default True;
    property EditMode: Boolean read FEditMode write SetEditMode default False;
    property OnCursorMove: TNotifyEvent read FOnCursorMove write FOnCursorMove;
    property OnSelectionChange: TNotifyEvent read FOnSelectionChange write FOnSelectionChange;
  end;

implementation

const
  CLR_HEADER_BG = $00F4EFEA;
  CLR_HEADER_FG = $00806040;
  CLR_OFFSET_FG = $00A05020;
  CLR_SECTOR_LINE = $00D0C8C0;
  CLR_CURSOR_OTHER = $00E8D8C8;
  CLR_BAD = $00808080;

{ THexView }

constructor THexView.Create(AOwner: TComponent);
begin
  inherited;
  ControlStyle := ControlStyle + [csOpaque];
  DoubleBuffered := True;
  TabStop := True;
  Color := clWindow;
  Font.Name := 'Consolas';
  Font.Size := 10;
  FBytesPerRow := 16;
  FOffsetHex := True;
  FShowAscii := True;
  FShowUnicode := True;
  FAnchor := -1;
  FHighlights := TList<THexHighlight>.Create;
  Width := 400;
  Height := 300;
end;

destructor THexView.Destroy;
begin
  FHighlights.Free;
  inherited;
end;

procedure THexView.CreateParams(var Params: TCreateParams);
begin
  inherited;
  Params.Style := Params.Style or WS_VSCROLL;
end;

procedure THexView.CreateWnd;
begin
  inherited;
  UpdateMetrics;
  UpdateScrollBar;
end;

procedure THexView.CMFontChanged(var Msg: TMessage);
begin
  inherited;
  UpdateMetrics;
  Invalidate;
end;

procedure THexView.UpdateMetrics;
begin
  if not HandleAllocated then
  begin
    FCW := 8;
    FLH := 16;
    Exit;
  end;
  Canvas.Font := Font;
  FCW := Max(1, Canvas.TextWidth('0'));
  FLH := Canvas.TextHeight('0') + 2;
end;

{ ---- geometria ---- }

function THexView.TotalRows: Int64;
begin
  if FSource = nil then
    Exit(0);
  Result := (FSource.Size + FBytesPerRow - 1) div FBytesPerRow;
end;

function THexView.VisibleRows: Integer;
begin
  if FLH = 0 then UpdateMetrics;
  Result := Max(1, (ClientHeight - FLH) div FLH);
end;

function THexView.MaxTopRow: Int64;
begin
  Result := Max(Int64(0), TotalRows - VisibleRows);
end;

function THexView.XHex: Integer;
begin
  Result := 4 + 15 * FCW;
end;

function THexView.HexByteX(I: Integer): Integer;
begin
  Result := XHex + I * 3 * FCW + (I div 8) * FCW;
end;

function THexView.XAscii: Integer;
begin
  Result := HexByteX(FBytesPerRow) + FCW;
end;

function THexView.XUnicode: Integer;
begin
  Result := XAscii;
  if FShowAscii then
    Inc(Result, (FBytesPerRow + 2) * FCW);
end;

{ ---- propriedades ---- }

procedure THexView.SetSource(const Value: IDiskSource);
begin
  FSource := Value;
  FTopRow := 0;
  FCursor := 0;
  FAnchor := -1;
  FNibble := 0;
  FHighlights.Clear;
  Refresh;
  DoCursorMove;
end;

procedure THexView.SetBytesPerRow(Value: Integer);
begin
  Value := EnsureRange(Value, 8, 64);
  Value := Value - Value mod 8;
  if Value = FBytesPerRow then Exit;
  FBytesPerRow := Value;
  FTopRow := FCursor div FBytesPerRow;
  SetTopRow(FTopRow);
  Refresh;
end;

procedure THexView.SetOffsetHex(Value: Boolean);
begin
  FOffsetHex := Value;
  Invalidate;
end;

procedure THexView.SetShowAscii(Value: Boolean);
begin
  FShowAscii := Value;
  Invalidate;
end;

procedure THexView.SetShowUnicode(Value: Boolean);
begin
  FShowUnicode := Value;
  Invalidate;
end;

procedure THexView.SetEditMode(Value: Boolean);
begin
  FEditMode := Value;
  FNibble := 0;
  Invalidate;
end;

procedure THexView.SetTopRow(Value: Int64);
begin
  Value := EnsureRange(Value, Int64(0), MaxTopRow);
  if Value = FTopRow then Exit;
  FTopRow := Value;
  UpdateScrollBar;
  Invalidate;
end;

procedure THexView.Refresh;
begin
  UpdateMetrics;
  UpdateScrollBar;
  Invalidate;
end;

procedure THexView.Resize;
begin
  inherited;
  if FTopRow > MaxTopRow then
    FTopRow := MaxTopRow;
  UpdateScrollBar;
end;

{ ---- scrollbar escalonada ---- }

procedure THexView.UpdateScrollBar;
var
  SI: TScrollInfo;
  MaxTop: Int64;
begin
  if not HandleAllocated then Exit;
  MaxTop := MaxTopRow;
  FScaled := MaxTop > SCROLL_RANGE;
  FillChar(SI, SizeOf(SI), 0);
  SI.cbSize := SizeOf(SI);
  SI.fMask := SIF_ALL or SIF_DISABLENOSCROLL;
  SI.nMin := 0;
  if FScaled then
  begin
    SI.nPage := 1000;
    SI.nMax := SCROLL_RANGE + 999;
    SI.nPos := Integer(FTopRow * SCROLL_RANGE div MaxTop);
  end
  else
  begin
    SI.nPage := VisibleRows;
    SI.nMax := Integer(MaxTop) + VisibleRows - 1;
    SI.nPos := Integer(FTopRow);
  end;
  SetScrollInfo(Handle, SB_VERT, SI, True);
end;

procedure THexView.WMVScroll(var Msg: TWMVScroll);
var
  SI: TScrollInfo;
  Pos: Int64;
begin
  case Msg.ScrollCode of
    SB_LINEUP: SetTopRow(FTopRow - 1);
    SB_LINEDOWN: SetTopRow(FTopRow + 1);
    SB_PAGEUP: SetTopRow(FTopRow - VisibleRows);
    SB_PAGEDOWN: SetTopRow(FTopRow + VisibleRows);
    SB_TOP: SetTopRow(0);
    SB_BOTTOM: SetTopRow(MaxTopRow);
    SB_THUMBTRACK, SB_THUMBPOSITION:
      begin
        FillChar(SI, SizeOf(SI), 0);
        SI.cbSize := SizeOf(SI);
        SI.fMask := SIF_TRACKPOS;
        GetScrollInfo(Handle, SB_VERT, SI);   // posição de 32 bits
        Pos := SI.nTrackPos;
        if FScaled then
          SetTopRow(Pos * MaxTopRow div SCROLL_RANGE)  // Linha = Pos * Total div Max
        else
          SetTopRow(Pos);
      end;
  end;
end;

function THexView.DoMouseWheel(Shift: TShiftState; WheelDelta: Integer;
  MousePos: TPoint): Boolean;
begin
  SetTopRow(FTopRow - (WheelDelta div WHEEL_DELTA) * 3);
  Result := True;
end;

procedure THexView.WMGetDlgCode(var Msg: TWMGetDlgCode);
begin
  Msg.Result := DLGC_WANTARROWS or DLGC_WANTCHARS or DLGC_WANTTAB;
end;

{ ---- leitura ---- }

procedure THexView.LoadView;
var
  Rows, SS: Integer;
  Len, ChunkStart, Pos: Int64;
  ChunkLen, I, Idx: Integer;
  Buf: TBytes;
  Ok: Boolean;
begin
  FViewStart := FTopRow * FBytesPerRow;
  if FSource = nil then
  begin
    FViewData := nil;
    FViewValid := nil;
    Exit;
  end;
  Rows := VisibleRows + 1;
  Len := Min(Int64(Rows) * FBytesPerRow, FSource.Size - FViewStart);
  if Len < 0 then Len := 0;
  SetLength(FViewData, Len);
  SetLength(FViewValid, Len);
  SS := Max(1, FSource.SectorSize);
  // lê por setor: um setor ilegível vira "??" sem derrubar a tela
  ChunkStart := FViewStart - FViewStart mod SS;
  while ChunkStart < FViewStart + Len do
  begin
    ChunkLen := SS;
    Ok := FSource.ReadBytes(ChunkStart, ChunkLen, Buf);
    for I := 0 to ChunkLen - 1 do
    begin
      Pos := ChunkStart + I;
      if (Pos < FViewStart) or (Pos >= FViewStart + Len) then Continue;
      Idx := Pos - FViewStart;
      FViewValid[Idx] := Ok and (I < Length(Buf));
      if FViewValid[Idx] then
        FViewData[Idx] := Buf[I];
    end;
    Inc(ChunkStart, SS);
  end;
end;

function THexView.ViewByte(Off: Int64; out B: Byte): Boolean;
var
  Idx: Int64;
begin
  if (FEditBuffer <> nil) and FEditBuffer.TryGetByte(Off, B) then
    Exit(True);
  Idx := Off - FViewStart;
  Result := (Idx >= 0) and (Idx < Length(FViewData)) and FViewValid[Idx];
  if Result then
    B := FViewData[Idx];
end;

function THexView.ReadAt(Off: Int64; Count: Integer; out Data: TBytes): Boolean;
var
  I: Integer;
  B: Byte;
begin
  Data := nil;
  if FSource = nil then Exit(False);
  Result := FSource.ReadBytes(Off, Count, Data);
  if FEditBuffer <> nil then
    for I := 0 to High(Data) do
      if FEditBuffer.TryGetByte(Off + I, B) then
        Data[I] := B;
end;

function THexView.HighlightColor(Off: Int64; out C: TColor): Boolean;
var
  H: THexHighlight;
begin
  for H in FHighlights do
    if (Off >= H.Start) and (Off < H.Start + H.Len) then
    begin
      C := H.Color;
      Exit(True);
    end;
  Result := False;
end;

{ ---- desenho ---- }

procedure THexView.Paint;
var
  R: TRect;
  Row, Rows, I, Y, X: Integer;
  RowOff, Off, SS: Int64;
  B, B2: Byte;
  Ok, Ok2, Sel, Modified: Boolean;
  SelA, SelB: Int64;
  S: string;
  W: Word;
  HC: TColor;

  procedure Cell(AX: Integer; const Txt: string; Fg, Bg: TColor);
  begin
    Canvas.Brush.Color := Bg;
    Canvas.Font.Color := Fg;
    Canvas.TextOut(AX, Y, Txt);
  end;

  procedure CursorFrame(AX, AW: Integer; Active: Boolean);
  begin
    Canvas.Brush.Style := bsClear;
    if Active and Focused then
      Canvas.Pen.Color := clHighlight
    else
      Canvas.Pen.Color := CLR_CURSOR_OTHER;
    Canvas.Pen.Width := IfThen(Active, 2, 1);
    Canvas.Rectangle(AX - 1, Y, AX + AW + 1, Y + FLH);
    Canvas.Brush.Style := bsSolid;
    Canvas.Pen.Width := 1;
  end;

begin
  UpdateMetrics;
  Canvas.Brush.Color := Color;
  Canvas.FillRect(ClientRect);
  Canvas.Font := Font;

  // cabeçalho
  R := Rect(0, 0, ClientWidth, FLH);
  Canvas.Brush.Color := CLR_HEADER_BG;
  Canvas.FillRect(R);
  Y := 1;
  Canvas.Font.Color := CLR_HEADER_FG;
  Canvas.TextOut(4, Y, 'Offset');
  for I := 0 to FBytesPerRow - 1 do
    Canvas.TextOut(HexByteX(I), Y, IntToHex(I mod 256, 2));
  if FShowAscii then
    Canvas.TextOut(XAscii, Y, 'ASCII');
  if FShowUnicode then
    Canvas.TextOut(XUnicode, Y, 'Unicode');

  if FSource = nil then
  begin
    Canvas.Brush.Color := Color;
    Canvas.Font.Color := clGrayText;
    Canvas.TextOut(XHex, FLH * 2, 'Nenhum disco aberto.');
    Exit;
  end;

  LoadView;
  SS := Max(1, FSource.SectorSize);
  if HasSelection then
  begin
    SelA := SelStart;
    SelB := SelA + SelLength - 1;
  end
  else
  begin
    SelA := -1;
    SelB := -2;
  end;

  Rows := VisibleRows + 1;
  for Row := 0 to Rows - 1 do
  begin
    RowOff := (FTopRow + Row) * FBytesPerRow;
    if RowOff >= FSource.Size then Break;
    Y := FLH + Row * FLH;

    // linha separando setores
    if (RowOff mod SS = 0) and (RowOff > 0) then
    begin
      Canvas.Pen.Color := CLR_SECTOR_LINE;
      Canvas.MoveTo(0, Y);
      Canvas.LineTo(ClientWidth, Y);
    end;

    if FOffsetHex then
      S := IntToHex(RowOff, 12)
    else
      S := Format('%.13d', [RowOff]);
    Cell(4, S, CLR_OFFSET_FG, Color);

    for I := 0 to FBytesPerRow - 1 do
    begin
      Off := RowOff + I;
      if Off >= FSource.Size then Break;
      Ok := ViewByte(Off, B);
      Sel := (Off >= SelA) and (Off <= SelB);
      Modified := (FEditBuffer <> nil) and FEditBuffer.IsModified(Off);

      // fundo: seleção > campo do template > normal
      if Sel then
        HC := clHighlight
      else if not HighlightColor(Off, HC) then
        HC := Color;

      // hex
      if not Ok then
        Cell(HexByteX(I), '??', CLR_BAD, HC)
      else if Sel then
        Cell(HexByteX(I), IntToHex(B, 2), clHighlightText, HC)
      else if Modified then
        Cell(HexByteX(I), IntToHex(B, 2), clRed, HC)
      else
        Cell(HexByteX(I), IntToHex(B, 2), clWindowText, HC);

      // ASCII
      if FShowAscii then
      begin
        X := XAscii + I * FCW;
        if not Ok then
          S := '?'
        else if (B >= 32) and (B < 127) then
          S := Char(B)
        else
          S := '.';
        if Sel then
          Cell(X, S, clHighlightText, HC)
        else
          Cell(X, S, IfThen(Modified, clRed, IfThen(Ok, clWindowText, CLR_BAD)), HC);
      end;

      // Unicode UTF-16LE, um caractere a cada 2 bytes
      if FShowUnicode and (I mod 2 = 0) then
      begin
        X := XUnicode + (I div 2) * FCW;
        Ok2 := ViewByte(Off + 1, B2);
        if Ok and Ok2 then
        begin
          W := B or (Word(B2) shl 8);
          if (W >= 32) and (W <> 127) and not ((W >= $D800) and (W <= $DFFF)) then
            S := Char(W)
          else
            S := '.';
        end
        else
          S := '?';
        Cell(X, S, IfThen(Sel, clHighlightText, clWindowText), IfThen(Sel, clHighlight, Color));
      end;

      if Off = FCursor then
      begin
        CursorFrame(HexByteX(I), 2 * FCW, FPane = hpHex);
        if FShowAscii then
          CursorFrame(XAscii + I * FCW, FCW, FPane = hpText);
      end;
    end;
  end;
end;

{ ---- cursor e seleção ---- }

procedure THexView.DoCursorMove;
begin
  if Assigned(FOnCursorMove) then
    FOnCursorMove(Self);
end;

procedure THexView.EnsureVisible(Off: Int64);
var
  Row: Int64;
begin
  Row := Off div FBytesPerRow;
  if Row < FTopRow then
    SetTopRow(Row)
  else if Row >= FTopRow + VisibleRows then
    SetTopRow(Row - VisibleRows + 1);
end;

procedure THexView.MoveCursor(NewPos: Int64; Extend: Boolean);
var
  HadSel: Boolean;
begin
  if FSource = nil then Exit;
  NewPos := EnsureRange(NewPos, Int64(0), Max(Int64(0), FSource.Size - 1));
  HadSel := HasSelection;
  if Extend then
  begin
    if FAnchor < 0 then
      FAnchor := FCursor;
  end
  else
    FAnchor := -1;
  FCursor := NewPos;
  FNibble := 0;
  EnsureVisible(FCursor);
  Invalidate;
  DoCursorMove;
  if (HadSel or HasSelection) and Assigned(FOnSelectionChange) then
    FOnSelectionChange(Self);
end;

procedure THexView.GoToOffset(Off: Int64);
begin
  if FSource = nil then Exit;
  Off := EnsureRange(Off, Int64(0), Max(Int64(0), FSource.Size - 1));
  FAnchor := -1;
  FCursor := Off;
  FNibble := 0;
  SetTopRow(Off div FBytesPerRow);
  Invalidate;
  DoCursorMove;
end;

procedure THexView.SetSelection(Start, Len: Int64);
begin
  if (FSource = nil) or (Len <= 0) then Exit;
  FCursor := Start;
  FAnchor := Start + Len - 1;
  if FAnchor = FCursor then
    FAnchor := -1;
  FNibble := 0;
  EnsureVisible(Start);
  Invalidate;
  DoCursorMove;
end;

function THexView.HasSelection: Boolean;
begin
  Result := (FAnchor >= 0) and (FAnchor <> FCursor);
end;

function THexView.SelStart: Int64;
begin
  if HasSelection then
    Result := Min(FAnchor, FCursor)
  else
    Result := FCursor;
end;

function THexView.SelLength: Int64;
begin
  if HasSelection then
    Result := Abs(FAnchor - FCursor) + 1
  else
    Result := 0;
end;

{ ---- teclado ---- }

procedure THexView.KeyDown(var Key: Word; Shift: TShiftState);
var
  Ext: Boolean;
begin
  inherited;
  if FSource = nil then Exit;
  Ext := ssShift in Shift;
  case Key of
    VK_LEFT: MoveCursor(FCursor - 1, Ext);
    VK_RIGHT: MoveCursor(FCursor + 1, Ext);
    VK_UP: MoveCursor(FCursor - FBytesPerRow, Ext);
    VK_DOWN: MoveCursor(FCursor + FBytesPerRow, Ext);
    VK_PRIOR: MoveCursor(FCursor - Int64(VisibleRows) * FBytesPerRow, Ext);
    VK_NEXT: MoveCursor(FCursor + Int64(VisibleRows) * FBytesPerRow, Ext);
    VK_HOME:
      if ssCtrl in Shift then MoveCursor(0, Ext)
      else MoveCursor(FCursor - FCursor mod FBytesPerRow, Ext);
    VK_END:
      if ssCtrl in Shift then MoveCursor(FSource.Size - 1, Ext)
      else MoveCursor(FCursor - FCursor mod FBytesPerRow + FBytesPerRow - 1, Ext);
    VK_TAB:
      begin
        if FPane = hpHex then FPane := hpText else FPane := hpHex;
        FNibble := 0;
        Invalidate;
      end;
  else
    Exit;
  end;
  Key := 0;
end;

procedure THexView.WriteByte(Off: Int64; Value: Byte);
begin
  if FEditBuffer <> nil then
    FEditBuffer.SetByte(Off, Value);
end;

procedure THexView.KeyPress(var Key: Char);
var
  V: Integer;
  B: Byte;
  Data: TBytes;
begin
  inherited;
  if (FSource = nil) or not FEditMode or (FEditBuffer = nil) then Exit;
  if FPane = hpHex then
  begin
    case Key of
      '0'..'9': V := Ord(Key) - Ord('0');
      'a'..'f': V := Ord(Key) - Ord('a') + 10;
      'A'..'F': V := Ord(Key) - Ord('A') + 10;
    else
      Exit;
    end;
    if not ReadAt(FCursor, 1, Data) or (Length(Data) = 0) then
    begin
      Beep;   // setor ilegível: não edita
      Exit;
    end;
    B := Data[0];
    if FNibble = 0 then
      B := (B and $0F) or (V shl 4)
    else
      B := (B and $F0) or V;
    WriteByte(FCursor, B);
    if FNibble = 0 then
    begin
      FNibble := 1;
      Invalidate;
      DoCursorMove;
    end
    else
      MoveCursor(FCursor + 1, False);
  end
  else
  begin
    if (Ord(Key) < 32) or (Ord(Key) > 255) then Exit;
    WriteByte(FCursor, Ord(Key));
    MoveCursor(FCursor + 1, False);
  end;
  Key := #0;
end;

{ ---- mouse ---- }

function THexView.HitTest(X, Y: Integer; out Off: Int64; out Pane: THexPane): Boolean;
var
  Row: Int64;
  I, Col: Integer;
begin
  Result := False;
  Off := 0;
  Pane := FPane;
  if (FSource = nil) or (FSource.Size = 0) then Exit;
  if Y < FLH then Y := FLH;
  Row := FTopRow + (Y - FLH) div FLH;
  Col := -1;
  if (X >= XHex) and (X < XAscii - FCW) then
  begin
    for I := 0 to FBytesPerRow - 1 do
      if X < HexByteX(I) + 3 * FCW then
      begin
        Col := I;
        Break;
      end;
    Pane := hpHex;
  end
  else if FShowAscii and (X >= XAscii) and (X < XAscii + FBytesPerRow * FCW) then
  begin
    Col := (X - XAscii) div FCW;
    Pane := hpText;
  end
  else if FShowUnicode and (X >= XUnicode) and (X < XUnicode + (FBytesPerRow div 2) * FCW) then
  begin
    Col := ((X - XUnicode) div FCW) * 2;
    Pane := hpText;
  end
  else if X < XHex then
  begin
    Col := 0;
    Pane := hpHex;
  end
  else
  begin
    Col := FBytesPerRow - 1;
  end;
  if Col < 0 then Exit;
  Off := Min(Row * FBytesPerRow + Col, FSource.Size - 1);
  Result := True;
end;

procedure THexView.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
var
  Off: Int64;
  Pane: THexPane;
begin
  inherited;
  if CanFocus then SetFocus;
  if (Button <> mbLeft) or not HitTest(X, Y, Off, Pane) then Exit;
  FPane := Pane;
  if ssShift in Shift then
    MoveCursor(Off, True)
  else
  begin
    MoveCursor(Off, False);
    FAnchor := Off;  // começo de um possível arraste
  end;
  FMouseDown := True;
end;

procedure THexView.MouseMove(Shift: TShiftState; X, Y: Integer);
var
  Off: Int64;
  Pane: THexPane;
begin
  inherited;
  if not FMouseDown then Exit;
  if Y < FLH then SetTopRow(FTopRow - 1)
  else if Y > ClientHeight then SetTopRow(FTopRow + 1);
  if HitTest(X, Y, Off, Pane) and (Off <> FCursor) then
    MoveCursor(Off, True);
end;

procedure THexView.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  inherited;
  FMouseDown := False;
  if FAnchor = FCursor then
    FAnchor := -1;
end;

procedure THexView.DoEnter;
begin
  inherited;
  Invalidate;
end;

procedure THexView.DoExit;
begin
  inherited;
  Invalidate;
end;

{ ---- destaques do template ---- }

procedure THexView.ClearHighlights;
begin
  FHighlights.Clear;
  Invalidate;
end;

procedure THexView.AddHighlight(Start, Len: Int64; Color: TColor);
var
  H: THexHighlight;
begin
  H.Start := Start;
  H.Len := Len;
  H.Color := Color;
  FHighlights.Add(H);
  Invalidate;
end;

{ ---- área de transferência e edição em bloco ---- }

procedure THexView.CopySelection(Fmt: TCopyFormat);
var
  Data: TBytes;
  Len: Int64;
  SB: TStringBuilder;
  I: Integer;
begin
  if FSource = nil then Exit;
  Len := SelLength;
  if Len = 0 then Len := 1;
  if Len > MAX_COPY then
    raise Exception.CreateFmt('Seleção grande demais para copiar (máx. %s).',
      [FormatSize(MAX_COPY)]);
  if not ReadAt(SelStart, Len, Data) then
    raise Exception.Create('A seleção contém setores ilegíveis.');
  SB := TStringBuilder.Create;
  try
    case Fmt of
      cfHex:
        for I := 0 to High(Data) do
        begin
          if I > 0 then SB.Append(' ');
          SB.Append(IntToHex(Data[I], 2));
        end;
      cfText:
        for I := 0 to High(Data) do
          if (Data[I] >= 32) and (Data[I] < 127) then
            SB.Append(Char(Data[I]))
          else
            SB.Append('.');
      cfPascal, cfC:
        begin
          if Fmt = cfPascal then
            SB.AppendFormat('const Data: array[0..%d] of Byte = (', [High(Data)])
          else
            SB.AppendFormat('unsigned char data[%d] = {', [Length(Data)]);
          for I := 0 to High(Data) do
          begin
            if I mod 16 = 0 then SB.Append(sLineBreak + '  ');
            if Fmt = cfPascal then
              SB.Append('$' + IntToHex(Data[I], 2))
            else
              SB.Append('0x' + IntToHex(Data[I], 2));
            if I < High(Data) then SB.Append(', ');
          end;
          if Fmt = cfPascal then
            SB.Append(sLineBreak + ');')
          else
            SB.Append(sLineBreak + '};');
        end;
    end;
    Clipboard.AsText := SB.ToString;
  finally
    SB.Free;
  end;
end;

procedure THexView.FillSelection(Value: Byte);
var
  I, Len: Integer;
  Start: Int64;
begin
  if (FSource = nil) or not FEditMode or (FEditBuffer = nil) then Exit;
  if SelLength > MAX_COPY then
    raise Exception.Create('Seleção grande demais para preencher.');
  Len := Max(1, Integer(SelLength));
  Start := SelStart;
  for I := 0 to Len - 1 do
    WriteByte(Start + I, Value);
  Invalidate;
  DoCursorMove;
end;

function THexView.PasteHex(const S: string): Integer;
var
  Clean: string;
  C: Char;
  I: Integer;
  Off: Int64;
begin
  Result := 0;
  if (FSource = nil) or not FEditMode or (FEditBuffer = nil) then Exit;
  Clean := '';
  for C in S do
    if CharInSet(C, ['0'..'9', 'a'..'f', 'A'..'F']) then
      Clean := Clean + C
    else if not CharInSet(C, [' ', #9, #10, #13, ',', '-']) then
      raise Exception.Create('A área de transferência não contém hex válido.');
  if Odd(Length(Clean)) then
    raise Exception.Create('Quantidade ímpar de dígitos hex.');
  Off := FCursor;
  I := 1;
  while I < Length(Clean) do
  begin
    if Off >= FSource.Size then Break;
    WriteByte(Off, StrToInt('$' + Copy(Clean, I, 2)));
    Inc(Off);
    Inc(Result);
    Inc(I, 2);
  end;
  Invalidate;
  DoCursorMove;
end;

end.
