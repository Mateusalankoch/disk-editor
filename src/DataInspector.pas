unit DataInspector;

{ Painel Data Inspector: mostra os bytes sob o cursor em vários formatos.
  Não lê o disco: recebe os bytes prontos (via HexView.ReadAt). }

{$mode delphi}{$H+}

interface

uses
  Windows, SysUtils, Classes, DateUtils, Controls, StdCtrls, ExtCtrls,
  ComCtrls, LazUTF8;

type
  TDataInspector = class(TPanel)
  private
    FList: TListView;
    FBigEndian: TCheckBox;
    FLast: TBytes;
    FLastValid: Boolean;
    procedure EndianClick(Sender: TObject);
    procedure SetRow(Index: Integer; const AValue: string);
    function GetNum(const D: TBytes; Count: Integer; out V: QWord): Boolean;
  public
    constructor Create(AOwner: TComponent); override;
    { Data = bytes a partir do cursor (16 bastam). Valid=False: ilegível. }
    procedure ShowBytes(const Data: TBytes; Valid: Boolean);
    procedure Clear;
  end;

implementation

const
  ROW_NAMES: array[0..17] of string = (
    '8 bit, binário', 'Caractere ANSI', 'Caractere Unicode',
    '8 bit, com sinal', '8 bit, sem sinal',
    '16 bit, com sinal', '16 bit, sem sinal',
    '32 bit, com sinal', '32 bit, sem sinal',
    '64 bit, com sinal', '64 bit, sem sinal',
    'Float (32 bit)', 'Double (64 bit)', 'GUID',
    'Data DOS', 'FILETIME do Windows', 'Data UNIX (32 bit)',
    'Data UNIX (64 bit)');

constructor TDataInspector.Create(AOwner: TComponent);
var
  Col: TListColumn;
  I: Integer;
  Item: TListItem;
begin
  inherited;
  BevelOuter := bvNone;
  Caption := '';

  FBigEndian := TCheckBox.Create(Self);
  FBigEndian.Parent := Self;
  FBigEndian.Align := alBottom;
  FBigEndian.Caption := 'Big-endian';
  FBigEndian.BorderSpacing.Around := 4;
  FBigEndian.OnClick := EndianClick;

  FList := TListView.Create(Self);
  FList.Parent := Self;
  FList.Align := alClient;
  FList.ViewStyle := vsReport;
  FList.ReadOnly := True;
  FList.RowSelect := True;
  FList.GridLines := True;
  FList.ColumnClick := False;
  Col := FList.Columns.Add;
  Col.Caption := 'Nome';
  Col.Width := 150;
  Col := FList.Columns.Add;
  Col.Caption := 'Valor';
  Col.Width := 230;
  for I := Low(ROW_NAMES) to High(ROW_NAMES) do
  begin
    Item := FList.Items.Add;
    Item.Caption := ROW_NAMES[I];
    Item.SubItems.Add('');
  end;
end;

procedure TDataInspector.SetRow(Index: Integer; const AValue: string);
begin
  FList.Items[Index].SubItems[0] := AValue;
end;

function TDataInspector.GetNum(const D: TBytes; Count: Integer; out V: QWord): Boolean;
var
  I: Integer;
begin
  V := 0;
  Result := Length(D) >= Count;
  if not Result then Exit;
  if FBigEndian.Checked then
    for I := 0 to Count - 1 do
      V := (V shl 8) or D[I]
  else
    for I := Count - 1 downto 0 do
      V := (V shl 8) or D[I];
end;

procedure TDataInspector.Clear;
var
  I: Integer;
begin
  FLast := nil;
  FLastValid := False;
  FList.Items.BeginUpdate;
  try
    for I := 0 to FList.Items.Count - 1 do
      SetRow(I, '');
  finally
    FList.Items.EndUpdate;
  end;
end;

procedure TDataInspector.EndianClick(Sender: TObject);
begin
  ShowBytes(FLast, FLastValid);
end;

procedure TDataInspector.ShowBytes(const Data: TBytes; Valid: Boolean);
const
  NA = '-';
var
  V: QWord;
  B: Byte;
  S: string;
  I: Integer;
  F32: Single;
  F64: Double;
  C32: Cardinal;
  G: TGUID;
  FT, LFT: Windows.FILETIME;
  ST: Windows.SYSTEMTIME;
  DosDate, DosTime: Word;
  DT: TDateTime;

  function Num(Count: Integer; out X: QWord): Boolean;
  begin
    Result := Valid and GetNum(Data, Count, X);
  end;

begin
  FLast := Copy(Data);
  FLastValid := Valid;
  FList.Items.BeginUpdate;
  try
    if not Valid or (Length(Data) = 0) then
    begin
      for I := 0 to FList.Items.Count - 1 do
        SetRow(I, '??');
      Exit;
    end;
    B := Data[0];

    S := '';
    for I := 7 downto 0 do
      S := S + IntToStr((B shr I) and 1);
    SetRow(0, S);

    // ANSI: interpreta como Latin-1 para exibir em UTF-8
    if B >= 32 then SetRow(1, UnicodeToUTF8(B)) else SetRow(1, '.');

    if Num(2, V) and (Word(V) >= 32) and not ((Word(V) >= $D800) and (Word(V) <= $DFFF)) then
      SetRow(2, UnicodeToUTF8(Word(V)))
    else
      SetRow(2, '.');

    SetRow(3, IntToStr(ShortInt(B)));
    SetRow(4, IntToStr(B));

    if Num(2, V) then
    begin
      SetRow(5, IntToStr(SmallInt(V)));
      SetRow(6, IntToStr(Word(V)));
    end
    else
    begin
      SetRow(5, NA);
      SetRow(6, NA);
    end;

    if Num(4, V) then
    begin
      SetRow(7, FormatFloat('#,##0', LongInt(V)));
      SetRow(8, FormatFloat('#,##0', Cardinal(V)));
      C32 := Cardinal(V);
      Move(C32, F32, 4);
      SetRow(11, FloatToStrF(F32, ffGeneral, 8, 0));
    end
    else
    begin
      SetRow(7, NA); SetRow(8, NA); SetRow(11, NA);
    end;

    if Num(8, V) then
    begin
      SetRow(9, IntToStr(Int64(V)));
      SetRow(10, UIntToStr(V));
      Move(V, F64, 8);
      SetRow(12, FloatToStrF(F64, ffGeneral, 15, 0));
    end
    else
    begin
      SetRow(9, NA); SetRow(10, NA); SetRow(12, NA);
    end;

    // GUID: layout do Windows
    if Length(Data) >= 16 then
    begin
      Move(Data[0], G, 16);
      SetRow(13, GUIDToString(G));
    end
    else
      SetRow(13, NA);

    // Data DOS: 2 bytes de hora seguidos de 2 bytes de data
    if Length(Data) >= 4 then
    begin
      DosTime := Data[0] or (Data[1] shl 8);
      DosDate := Data[2] or (Data[3] shl 8);
      if TryEncodeDateTime(1980 + (DosDate shr 9), (DosDate shr 5) and $0F,
        DosDate and $1F, DosTime shr 11, (DosTime shr 5) and $3F,
        (DosTime and $1F) * 2, 0, DT) then
        SetRow(14, DateTimeToStr(DT))
      else
        SetRow(14, 'inválida');
    end
    else
      SetRow(14, NA);

    // FILETIME: intervalos de 100 ns desde 1601-01-01 UTC
    if Num(8, V) then
    begin
      FT.dwLowDateTime := DWORD(V and $FFFFFFFF);
      FT.dwHighDateTime := DWORD(V shr 32);
      if (V <> 0) and (V < QWord($7FFFFFFFFFFFFFFF)) and
        FileTimeToLocalFileTime(FT, LFT) and FileTimeToSystemTime(LFT, ST) and
        TryEncodeDateTime(ST.wYear, ST.wMonth, ST.wDay, ST.wHour, ST.wMinute,
          ST.wSecond, ST.wMilliseconds, DT) then
        SetRow(15, DateTimeToStr(DT))
      else
        SetRow(15, 'inválida');
    end
    else
      SetRow(15, NA);

    if Num(4, V) then
      SetRow(16, DateTimeToStr(UnixToDateTime(Int64(Cardinal(V)))))
    else
      SetRow(16, NA);

    if Num(8, V) and (Int64(V) >= -62135596800) and (Int64(V) <= 253402300799) then
      SetRow(17, DateTimeToStr(UnixToDateTime(Int64(V))))
    else if Length(Data) >= 8 then
      SetRow(17, 'fora do intervalo')
    else
      SetRow(17, NA);
  finally
    FList.Items.EndUpdate;
  end;
end;

end.
