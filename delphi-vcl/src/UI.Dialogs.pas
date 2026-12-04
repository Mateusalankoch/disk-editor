unit UI.Dialogs;

{ Diálogos da interface, montados em código (sem .dfm):
  ir para, confirmação perigosa, busca, progresso da busca e revisão
  das alterações antes de gravar. }

interface

uses
  Winapi.Windows, System.SysUtils, System.Classes, System.Math,
  System.Generics.Collections, Vcl.Controls, Vcl.Forms, Vcl.StdCtrls,
  Vcl.ExtCtrls, Vcl.ComCtrls, Vcl.Graphics, Vcl.Dialogs, UI.Contracts;

type
  TSearchKind = (skHex, skAnsi, skUtf16);

  TSearchOptions = record
    Kind: TSearchKind;
    Text: string;
    CaseSensitive: Boolean;
    Backward: Boolean;
    UseRange: Boolean;
    FromLBA, ToLBA: Int64;
    function Pattern: TBytes;   // bytes a procurar
  end;

  { Cancel é lido pela thread; Report(0..1) atualiza a barra. }
  TSearchWorker = reference to function(const Cancel: PBoolean;
    const Report: TProc<Double>): Int64;

{ Aceita 1234, 1.234, 0x4D2, $4D2 e 4D2h. }
function ParseNumber(const S: string; out V: Int64): Boolean;
function AskNumber(const ACaption, APrompt: string; var V: Int64): Boolean;
{ Confirmação com aviso em vermelho e caixa "Entendo o risco". }
function ConfirmDanger(const ACaption, AMessage, ARedWarning, AOkCaption: string): Boolean;
function ShowSearchDialog(var Opts: TSearchOptions): Boolean;
{ Retorna o offset achado, -1 se não achou, -2 se cancelado. }
function RunSearchWithProgress(const ACaption: string; Worker: TSearchWorker): Int64;
{ Lista setores com antes/depois. MakeBackup volta marcado por padrão. }
function ReviewChanges(const Changes: TArray<TSectorChange>; const DiskName: string;
  IsSystemDisk: Boolean; out MakeBackup: Boolean): Boolean;

implementation

uses
  Vcl.Clipbrd;

function ParseNumber(const S: string; out V: Int64): Boolean;
var
  T: string;
begin
  T := Trim(S).Replace('.', '').Replace(',', '').Replace(' ', '');
  if T = '' then Exit(False);
  if T.StartsWith('0x', True) then
    T := '$' + T.Substring(2)
  else if T.EndsWith('h', True) then
    T := '$' + T.Substring(0, T.Length - 1);
  Result := TryStrToInt64(T, V) and (V >= 0);
end;

function AskNumber(const ACaption, APrompt: string; var V: Int64): Boolean;
var
  S: string;
begin
  S := IntToStr(V);
  repeat
    if not InputQuery(ACaption, APrompt, S) then Exit(False);
    Result := ParseNumber(S, V);
    if not Result then
      MessageDlg('Número inválido. Use decimal (1234) ou hex (0x4D2, $4D2, 4D2h).',
        mtWarning, [mbOK], 0);
  until Result;
end;

{ ---- helpers de montagem ---- }

function NewForm(const ACaption: string; W, H: Integer): TForm;
begin
  Result := TForm.CreateNew(Application);
  Result.Caption := ACaption;
  Result.BorderStyle := bsDialog;
  Result.Position := poMainFormCenter;
  Result.ClientWidth := W;
  Result.ClientHeight := H;
  Result.Font.Name := 'Segoe UI';
  Result.Font.Size := 9;
end;

function NewButton(AParent: TWinControl; const ACaption: string;
  AResult: TModalResult; ALeft, ATop: Integer): TButton;
begin
  Result := TButton.Create(AParent);
  Result.Parent := AParent;
  Result.Caption := ACaption;
  Result.ModalResult := AResult;
  Result.SetBounds(ALeft, ATop, 100, 28);
end;

function NewLabel(AParent: TWinControl; const ACaption: string;
  ALeft, ATop, AWidth: Integer): TLabel;
begin
  Result := TLabel.Create(AParent);
  Result.Parent := AParent;
  Result.WordWrap := True;
  Result.AutoSize := True;
  Result.SetBounds(ALeft, ATop, AWidth, 20);
  Result.Width := AWidth;
  Result.Caption := ACaption;
end;

{ ---- confirmação perigosa ---- }

type
  TCheckEnabler = class(TComponent)
  public
    Check: TCheckBox;
    Btn: TButton;
    procedure Click(Sender: TObject);
  end;

procedure TCheckEnabler.Click(Sender: TObject);
begin
  Btn.Enabled := Check.Checked;
end;

function ConfirmDanger(const ACaption, AMessage, ARedWarning, AOkCaption: string): Boolean;
var
  F: TForm;
  Msg, Red: TLabel;
  Chk: TCheckBox;
  Ok: TButton;
  En: TCheckEnabler;
  Y: Integer;
begin
  F := NewForm(ACaption, 460, 200);
  try
    Msg := NewLabel(F, AMessage, 16, 16, 428);
    Y := Msg.Top + Msg.Height + 12;
    if ARedWarning <> '' then
    begin
      Red := NewLabel(F, ARedWarning, 16, Y, 428);
      Red.Font.Color := clRed;
      Red.Font.Style := [fsBold];
      Y := Red.Top + Red.Height + 12;
    end;
    Chk := TCheckBox.Create(F);
    Chk.Parent := F;
    Chk.SetBounds(16, Y, 428, 20);
    Chk.Caption := 'Entendo o risco e quero continuar';
    Y := Y + 34;
    Ok := NewButton(F, AOkCaption, mrOk, 236, Y);
    Ok.Enabled := False;
    NewButton(F, 'Cancelar', mrCancel, 344, Y).Cancel := True;
    En := TCheckEnabler.Create(F);
    En.Check := Chk;
    En.Btn := Ok;
    Chk.OnClick := En.Click;
    F.ClientHeight := Y + 44;
    Result := F.ShowModal = mrOk;
  finally
    F.Free;
  end;
end;

{ ---- busca ---- }

function TSearchOptions.Pattern: TBytes;
var
  Clean: string;
  C: Char;
  I: Integer;
begin
  case Kind of
    skHex:
      begin
        Clean := '';
        for C in Text do
          if CharInSet(C, ['0'..'9', 'a'..'f', 'A'..'F']) then
            Clean := Clean + C
          else if not CharInSet(C, [' ', ',', '-', #9]) then
            raise Exception.Create('Padrão hex inválido.');
        if (Clean = '') or Odd(Length(Clean)) then
          raise Exception.Create('O padrão hex precisa de pares de dígitos (ex.: 55 AA).');
        SetLength(Result, Length(Clean) div 2);
        for I := 0 to High(Result) do
          Result[I] := StrToInt('$' + Copy(Clean, I * 2 + 1, 2));
      end;
    skAnsi:
      Result := TEncoding.ANSI.GetBytes(Text);
    skUtf16:
      Result := TEncoding.Unicode.GetBytes(Text);
  end;
  if Length(Result) = 0 then
    raise Exception.Create('Informe o que procurar.');
end;

function ShowSearchDialog(var Opts: TSearchOptions): Boolean;
var
  F: TForm;
  Ed, EdFrom, EdTo: TEdit;
  Kind, Dir: TRadioGroup;
  Chk, ChkRange: TCheckBox;
  Ok: TButton;
begin
  F := NewForm('Buscar', 420, 290);
  try
    NewLabel(F, 'Procurar:', 16, 16, 380);
    Ed := TEdit.Create(F);
    Ed.Parent := F;
    Ed.SetBounds(16, 36, 388, 24);
    Ed.Text := Opts.Text;

    Kind := TRadioGroup.Create(F);
    Kind.Parent := F;
    Kind.SetBounds(16, 70, 190, 90);
    Kind.Caption := 'Tipo';
    Kind.Items.Add('Hex (55 AA)');
    Kind.Items.Add('Texto ANSI');
    Kind.Items.Add('Texto UTF-16');
    Kind.ItemIndex := Ord(Opts.Kind);

    Dir := TRadioGroup.Create(F);
    Dir.Parent := F;
    Dir.SetBounds(214, 70, 190, 90);
    Dir.Caption := 'Direção (a partir do cursor)';
    Dir.Items.Add('Para frente');
    Dir.Items.Add('Para trás');
    Dir.ItemIndex := Ord(Opts.Backward);

    Chk := TCheckBox.Create(F);
    Chk.Parent := F;
    Chk.SetBounds(16, 170, 388, 20);
    Chk.Caption := 'Diferenciar maiúsculas e minúsculas (texto)';
    Chk.Checked := Opts.CaseSensitive;

    ChkRange := TCheckBox.Create(F);
    ChkRange.Parent := F;
    ChkRange.SetBounds(16, 198, 150, 20);
    ChkRange.Caption := 'Só nos setores (LBA)';
    ChkRange.Checked := Opts.UseRange;
    EdFrom := TEdit.Create(F);
    EdFrom.Parent := F;
    EdFrom.SetBounds(170, 196, 100, 24);
    EdFrom.Text := IntToStr(Opts.FromLBA);
    NewLabel(F, 'até', 278, 199, 24);
    EdTo := TEdit.Create(F);
    EdTo.Parent := F;
    EdTo.SetBounds(304, 196, 100, 24);
    EdTo.Text := IntToStr(Opts.ToLBA);

    Ok := NewButton(F, 'Buscar', mrOk, 196, 246);
    Ok.Default := True;
    NewButton(F, 'Cancelar', mrCancel, 304, 246).Cancel := True;

    repeat
      Result := F.ShowModal = mrOk;
      if not Result then Exit;
      Opts.Text := Ed.Text;
      Opts.Kind := TSearchKind(Max(0, Kind.ItemIndex));
      Opts.Backward := Dir.ItemIndex = 1;
      Opts.CaseSensitive := Chk.Checked;
      Opts.UseRange := ChkRange.Checked;
      try
        Opts.Pattern;  // valida
        if Opts.UseRange then
        begin
          if not ParseNumber(EdFrom.Text, Opts.FromLBA) or
            not ParseNumber(EdTo.Text, Opts.ToLBA) or (Opts.ToLBA < Opts.FromLBA) then
            raise Exception.Create('Intervalo de setores inválido.');
        end;
        Break;
      except
        on E: Exception do
          MessageDlg(E.Message, mtWarning, [mbOK], 0);
      end;
    until False;
  finally
    F.Free;
  end;
end;

{ ---- progresso da busca ---- }

type
  TProgressForm = class(TForm)
  public
    Bar: TProgressBar;
    Info: TLabel;
    BtnCancel: TButton;
    Worker: TSearchWorker;
    Cancelled: Boolean;
    Found: Int64;
    Started: Boolean;
    procedure CancelClick(Sender: TObject);
    procedure FormShow(Sender: TObject);
  end;

procedure TProgressForm.CancelClick(Sender: TObject);
begin
  Cancelled := True;
  Info.Caption := 'Cancelando...';
  BtnCancel.Enabled := False;
end;

procedure TProgressForm.FormShow(Sender: TObject);
var
  Self_: TProgressForm;
begin
  if Started then Exit;
  Started := True;
  Self_ := Self;
  TThread.CreateAnonymousThread(
    procedure
    var
      R: Int64;
    begin
      try
        R := Self_.Worker(@Self_.Cancelled,
          procedure(P: Double)
          begin
            TThread.Queue(nil,
              procedure
              begin
                Self_.Bar.Position := Round(EnsureRange(P, 0, 1) * 1000);
                Self_.Info.Caption := Format('%.1f%%', [P * 100]);
              end);
          end);
      except
        R := -1;
      end;
      TThread.Queue(nil,
        procedure
        begin
          if Self_.Cancelled then
            Self_.Found := -2
          else
            Self_.Found := R;
          Self_.ModalResult := mrOk;
        end);
    end).Start;
end;

function RunSearchWithProgress(const ACaption: string; Worker: TSearchWorker): Int64;
var
  F: TProgressForm;
begin
  F := TProgressForm.CreateNew(Application);
  try
    F.Caption := ACaption;
    F.BorderStyle := bsDialog;
    F.BorderIcons := [];
    F.Position := poMainFormCenter;
    F.ClientWidth := 380;
    F.ClientHeight := 110;
    F.Font.Name := 'Segoe UI';
    F.Worker := Worker;
    F.Info := NewLabel(F, 'Lendo blocos de 1 MB...', 16, 12, 348);
    F.Bar := TProgressBar.Create(F);
    F.Bar.Parent := F;
    F.Bar.SetBounds(16, 36, 348, 18);
    F.Bar.Max := 1000;
    F.BtnCancel := NewButton(F, 'Cancelar', mrNone, 264, 68);
    F.BtnCancel.OnClick := F.CancelClick;
    F.OnShow := F.FormShow;
    F.ShowModal;
    Result := F.Found;
  finally
    F.Free;
  end;
end;

{ ---- revisão antes de gravar ---- }

function HexLine(const B: TBytes; Ref: TBytes; out Diffs: Integer): string;
var
  I: Integer;
begin
  Result := '';
  Diffs := 0;
  for I := 0 to High(B) do
    if (I <= High(Ref)) and (B[I] <> Ref[I]) then
    begin
      Inc(Diffs);
      Result := Result + Format('+%d: %.2x  ', [I, B[I]]);
    end;
end;

function ReviewChanges(const Changes: TArray<TSectorChange>; const DiskName: string;
  IsSystemDisk: Boolean; out MakeBackup: Boolean): Boolean;
var
  F: TForm;
  Top: TLabel;
  LV: TListView;
  Chk: TCheckBox;
  Bottom: TPanel;
  Ok, Cancel: TButton;
  C: TSectorChange;
  Diffs, I: Integer;
  BeforeS, AfterS: string;
begin
  MakeBackup := True;
  F := NewForm('Revisar alterações antes de gravar', 640, 420);
  try
    F.BorderStyle := bsSizeable;
    F.Constraints.MinWidth := 500;
    F.Constraints.MinHeight := 300;
    F.Padding.SetBounds(12, 12, 12, 8);

    Top := TLabel.Create(F);
    Top.Parent := F;
    Top.Align := alTop;
    Top.WordWrap := True;
    Top.Caption := Format('%d setor(es) serão gravados em %s. ' +
      'Confira os bytes antes e depois de cada um.', [Length(Changes), DiskName]);
    if IsSystemDisk then
    begin
      Top.Caption := Top.Caption + sLineBreak +
        'ATENÇÃO: este é o disco onde o Windows está instalado.';
      Top.Font.Color := clRed;
      Top.Font.Style := [fsBold];
    end;

    Bottom := TPanel.Create(F);
    Bottom.Parent := F;
    Bottom.Align := alBottom;
    Bottom.Height := 70;
    Bottom.BevelOuter := bvNone;
    Bottom.ShowCaption := False;

    Chk := TCheckBox.Create(F);
    Chk.Parent := Bottom;
    Chk.SetBounds(0, 6, 600, 20);
    Chk.Caption := 'Salvar os setores originais em backup (.dbk) antes de gravar';
    Chk.Checked := True;

    // largura do painel = 640 - padding 24 (o alinhamento só roda com handle)
    Bottom.Width := 616;
    Ok := NewButton(Bottom, 'Gravar', mrOk, 616 - 212, 34);
    Ok.Anchors := [akRight, akBottom];
    Cancel := NewButton(Bottom, 'Cancelar', mrCancel, 616 - 104, 34);
    Cancel.Cancel := True;
    Cancel.Default := True;   // Enter não grava por engano
    Cancel.Anchors := [akRight, akBottom];

    LV := TListView.Create(F);
    LV.Parent := F;
    LV.Align := alClient;
    LV.ViewStyle := vsReport;
    LV.ReadOnly := True;
    LV.RowSelect := True;
    LV.GridLines := True;
    LV.Font.Name := 'Consolas';
    with LV.Columns.Add do begin Caption := 'LBA'; Width := 100; end;
    with LV.Columns.Add do begin Caption := 'Bytes'; Width := 50; end;
    with LV.Columns.Add do begin Caption := 'Antes (offset: valor)'; Width := 220; end;
    with LV.Columns.Add do begin Caption := 'Depois'; Width := 220; end;
    for C in Changes do
    begin
      BeforeS := HexLine(C.Before, C.After, Diffs);
      AfterS := HexLine(C.After, C.Before, I);
      with LV.Items.Add do
      begin
        Caption := IntToStr(C.LBA);
        SubItems.Add(IntToStr(Diffs));
        SubItems.Add(BeforeS);
        SubItems.Add(AfterS);
      end;
    end;

    Result := F.ShowModal = mrOk;
    MakeBackup := Chk.Checked;
    if Result and not MakeBackup then
      Result := MessageDlg('Gravar SEM backup? Não será possível desfazer.',
        mtWarning, [mbYes, mbNo], 0, mbNo) = mrYes;
  finally
    F.Free;
  end;
end;

end.
