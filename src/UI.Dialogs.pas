unit UI.Dialogs;

{ Diálogos da interface, montados em código (sem .lfm):
  ir para, confirmação perigosa, busca, progresso da busca e revisão
  das alterações antes de gravar. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, Classes, Math, Controls, Forms, StdCtrls, ExtCtrls, ComCtrls,
  Graphics, Dialogs, LazUTF8, UI.Contracts;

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

  { Roda numa thread. Cancel^ vira True quando o usuário cancela. }
  TSearchWorker = function(Cancel: PBoolean; Report: TProgressProc): Int64 of object;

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

function ParseNumber(const S: string; out V: Int64): Boolean;
var
  T: string;
begin
  V := 0;
  T := StringReplace(Trim(S), '.', '', [rfReplaceAll]);
  T := StringReplace(T, ',', '', [rfReplaceAll]);
  T := StringReplace(T, ' ', '', [rfReplaceAll]);
  if T = '' then Exit(False);
  if (Length(T) > 2) and (LowerCase(Copy(T, 1, 2)) = '0x') then
    T := '$' + Copy(T, 3, MaxInt)
  else if (Length(T) > 1) and (LowerCase(T[Length(T)]) = 'h') then
    T := '$' + Copy(T, 1, Length(T) - 1);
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
end;

function NewButton(AParent: TWinControl; const ACaption: string;
  AResult: TModalResult; ALeft, ATop: Integer): TButton;
begin
  Result := TButton.Create(AParent);
  Result.Parent := AParent;
  Result.Caption := ACaption;
  Result.ModalResult := AResult;
  Result.SetBounds(ALeft, ATop, 100, 30);
end;

function NewLabel(AParent: TWinControl; const ACaption: string;
  ALeft, ATop: Integer): TLabel;
begin
  Result := TLabel.Create(AParent);
  Result.Parent := AParent;
  Result.Left := ALeft;
  Result.Top := ATop;
  Result.Caption := ACaption;
end;

{ Em alTop, Top menor fica mais acima: cada controle novo vai abaixo dos
  anteriores (com Top iguais, o LCL não garante a ordem). }
function NextTop(AParent: TWinControl): Integer;
begin
  Result := 1000 + AParent.ControlCount * 100;
end;

{ Rótulo que quebra linha e ocupa a largura do form (alinhado no topo). }
function WrapLabel(AParent: TWinControl; const ACaption: string): TLabel;
begin
  Result := TLabel.Create(AParent);
  Result.Top := NextTop(AParent);  // entra abaixo dos já alinhados
  Result.Parent := AParent;
  Result.Align := alTop;
  Result.WordWrap := True;
  Result.AutoSize := True;
  Result.BorderSpacing.Around := 10;
  Result.Caption := ACaption;
end;

{ Painel de botões alinhados à direita, no topo da pilha atual. }
function ButtonBar(AParent: TWinControl): TPanel;
begin
  Result := TPanel.Create(AParent);
  Result.Top := NextTop(AParent);
  Result.Parent := AParent;
  Result.Align := alTop;
  Result.Height := 46;
  Result.BevelOuter := bvNone;
  Result.Caption := '';
end;

{ Botões criados depois ficam à esquerda dos anteriores. }
function BarButton(ABar: TPanel; const ACaption: string; AResult: TModalResult): TButton;
begin
  Result := TButton.Create(ABar);
  Result.Left := 10000 - ABar.ControlCount * 1000;
  Result.Parent := ABar;
  Result.Align := alRight;
  Result.Width := 110;
  Result.BorderSpacing.Around := 8;
  Result.Caption := ACaption;
  Result.ModalResult := AResult;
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
  Red: TLabel;
  Chk: TCheckBox;
  Bar: TPanel;
  Ok, Cancel: TButton;
  En: TCheckEnabler;
begin
  F := NewForm(ACaption, 480, 200);
  try
    F.AutoSize := True;
    F.Constraints.MinWidth := 480;
    F.Constraints.MaxWidth := 480;
    WrapLabel(F, AMessage);
    if ARedWarning <> '' then
    begin
      Red := WrapLabel(F, ARedWarning);
      Red.Font.Color := clRed;
      Red.Font.Style := [fsBold];
    end;
    Chk := TCheckBox.Create(F);
    Chk.Top := NextTop(F);
    Chk.Parent := F;
    Chk.Align := alTop;
    Chk.BorderSpacing.Around := 10;
    Chk.Caption := 'Entendo o risco e quero continuar';
    Bar := ButtonBar(F);
    Cancel := BarButton(Bar, 'Cancelar', mrCancel);
    Cancel.Cancel := True;
    Ok := BarButton(Bar, AOkCaption, mrOk);
    Ok.Enabled := False;
    En := TCheckEnabler.Create(F);
    En.Check := Chk;
    En.Btn := Ok;
    Chk.OnClick := En.Click;
    Result := F.ShowModal = mrOk;
  finally
    F.Free;
  end;
end;

{ ---- busca ---- }

function TSearchOptions.Pattern: TBytes;
var
  Clean: string;
  W: UnicodeString;
  A: RawByteString;
  I: Integer;
begin
  Result := nil;
  case Kind of
    skHex:
      begin
        Clean := '';
        for I := 1 to Length(Text) do
          if Text[I] in ['0'..'9', 'a'..'f', 'A'..'F'] then
            Clean := Clean + Text[I]
          else if not (Text[I] in [' ', ',', '-', #9]) then
            raise Exception.Create('Padrão hex inválido.');
        if (Clean = '') or Odd(Length(Clean)) then
          raise Exception.Create('O padrão hex precisa de pares de dígitos (ex.: 55 AA).');
        SetLength(Result, Length(Clean) div 2);
        for I := 0 to High(Result) do
          Result[I] := StrToInt('$' + Copy(Clean, I * 2 + 1, 2));
      end;
    skAnsi:
      begin
        A := UTF8ToWinCP(Text);
        SetLength(Result, Length(A));
        if Length(A) > 0 then
          Move(A[1], Result[0], Length(A));
      end;
    skUtf16:
      begin
        W := UTF8Decode(Text);
        SetLength(Result, Length(W) * 2);
        if Length(W) > 0 then
          Move(W[1], Result[0], Length(W) * 2);
      end;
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
  Ok, Cancel: TButton;
begin
  F := NewForm('Buscar', 440, 300);
  try
    NewLabel(F, 'Procurar:', 16, 12);
    Ed := TEdit.Create(F);
    Ed.Parent := F;
    Ed.SetBounds(16, 32, 408, 26);
    Ed.Text := Opts.Text;

    Kind := TRadioGroup.Create(F);
    Kind.Parent := F;
    Kind.SetBounds(16, 68, 200, 100);
    Kind.Caption := 'Tipo';
    Kind.Items.Add('Hex (55 AA)');
    Kind.Items.Add('Texto ANSI');
    Kind.Items.Add('Texto UTF-16');
    Kind.ItemIndex := Ord(Opts.Kind);

    Dir := TRadioGroup.Create(F);
    Dir.Parent := F;
    Dir.SetBounds(224, 68, 200, 100);
    Dir.Caption := 'Direção (a partir do cursor)';
    Dir.Items.Add('Para frente');
    Dir.Items.Add('Para trás');
    Dir.ItemIndex := Ord(Opts.Backward);

    Chk := TCheckBox.Create(F);
    Chk.Parent := F;
    Chk.SetBounds(16, 178, 408, 22);
    Chk.Caption := 'Diferenciar maiúsculas e minúsculas (texto)';
    Chk.Checked := Opts.CaseSensitive;

    ChkRange := TCheckBox.Create(F);
    ChkRange.Parent := F;
    ChkRange.SetBounds(16, 210, 150, 22);
    ChkRange.Caption := 'Só nos setores (LBA)';
    ChkRange.Checked := Opts.UseRange;
    EdFrom := TEdit.Create(F);
    EdFrom.Parent := F;
    EdFrom.SetBounds(170, 208, 100, 26);
    EdFrom.Text := IntToStr(Opts.FromLBA);
    NewLabel(F, 'até', 280, 212);
    EdTo := TEdit.Create(F);
    EdTo.Parent := F;
    EdTo.SetBounds(310, 208, 114, 26);
    EdTo.Text := IntToStr(Opts.ToLBA);

    Ok := NewButton(F, 'Buscar', mrOk, 216, 254);
    Ok.Default := True;
    Cancel := NewButton(F, 'Cancelar', mrCancel, 324, 254);
    Cancel.Cancel := True;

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
  TProgressForm = class;

  TSearchThread = class(TThread)
  private
    FForm: TProgressForm;
    FResult: Int64;
    FProgress: Double;
    procedure Report(P: Double);
    procedure ApplyProgress;
    procedure Done;
  protected
    procedure Execute; override;
  public
    constructor Create(AForm: TProgressForm);
  end;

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

constructor TSearchThread.Create(AForm: TProgressForm);
begin
  FForm := AForm;
  FreeOnTerminate := True;
  inherited Create(False);
end;

procedure TSearchThread.Report(P: Double);
begin
  // a barra tem 1000 passos: só sincroniza quando ela muda
  if Round(P * 1000) = Round(FProgress * 1000) then Exit;
  FProgress := P;
  Synchronize(ApplyProgress);
end;

procedure TSearchThread.ApplyProgress;
begin
  FForm.Bar.Position := Round(EnsureRange(FProgress, 0.0, 1.0) * 1000);
  FForm.Info.Caption := Format('%.1f%%', [FProgress * 100]);
end;

procedure TSearchThread.Done;
begin
  if FForm.Cancelled then
    FForm.Found := -2
  else
    FForm.Found := FResult;
  FForm.ModalResult := mrOk;
end;

procedure TSearchThread.Execute;
begin
  try
    FResult := FForm.Worker(@FForm.Cancelled, Report);
  except
    FResult := -1;
  end;
  Synchronize(Done);
end;

procedure TProgressForm.CancelClick(Sender: TObject);
begin
  Cancelled := True;
  Info.Caption := 'Cancelando...';
  BtnCancel.Enabled := False;
end;

procedure TProgressForm.FormShow(Sender: TObject);
begin
  if Started then Exit;
  Started := True;
  TSearchThread.Create(Self);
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
    F.ClientWidth := 400;
    F.ClientHeight := 116;
    F.Worker := Worker;
    F.Found := -1;
    F.Info := NewLabel(F, 'Lendo blocos de 1 MB...', 16, 12);
    F.Bar := TProgressBar.Create(F);
    F.Bar.Parent := F;
    F.Bar.SetBounds(16, 38, 368, 20);
    F.Bar.Max := 1000;
    F.BtnCancel := NewButton(F, 'Cancelar', mrNone, 284, 72);
    F.BtnCancel.OnClick := F.CancelClick;
    F.OnShow := F.FormShow;
    F.ShowModal;
    Result := F.Found;
  finally
    F.Free;
  end;
end;

{ ---- revisão antes de gravar ---- }

function DiffText(const B, Ref: TBytes; out Diffs: Integer): string;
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
  Head: TLabel;
  LV: TListView;
  Chk: TCheckBox;
  Bottom, Bar: TPanel;
  Ok, Cancel: TButton;
  Col: TListColumn;
  Item: TListItem;
  Diffs, Dummy, I: Integer;
begin
  MakeBackup := True;
  F := NewForm('Revisar alterações antes de gravar', 720, 440);
  try
    F.BorderStyle := bsSizeable;
    F.Constraints.MinWidth := 500;
    F.Constraints.MinHeight := 300;

    Head := WrapLabel(F, Format('%d setor(es) serão gravados em %s. ' +
      'Confira os bytes antes e depois de cada um.', [Length(Changes), DiskName]));
    if IsSystemDisk then
    begin
      Head.Caption := Head.Caption + LineEnding +
        'ATENÇÃO: este é o disco onde o Windows está instalado.';
      Head.Font.Color := clRed;
      Head.Font.Style := [fsBold];
    end;

    Bottom := TPanel.Create(F);
    Bottom.Parent := F;
    Bottom.Align := alBottom;
    Bottom.Height := 84;
    Bottom.BevelOuter := bvNone;
    Bottom.Caption := '';

    Chk := TCheckBox.Create(F);
    Chk.Parent := Bottom;
    Chk.Align := alTop;
    Chk.BorderSpacing.Around := 10;
    Chk.Caption := 'Salvar os setores originais em backup (.dbk) antes de gravar';
    Chk.Checked := True;

    Bar := ButtonBar(Bottom);
    Cancel := BarButton(Bar, 'Cancelar', mrCancel);
    Cancel.Cancel := True;
    Cancel.Default := True;   // Enter não grava por engano
    Ok := BarButton(Bar, 'Gravar', mrOk);

    LV := TListView.Create(F);
    LV.Parent := F;
    LV.Align := alClient;
    LV.BorderSpacing.Left := 10;
    LV.BorderSpacing.Right := 10;
    LV.ViewStyle := vsReport;
    LV.ReadOnly := True;
    LV.RowSelect := True;
    LV.GridLines := True;
    LV.Font.Name := 'Consolas';
    Col := LV.Columns.Add; Col.Caption := 'LBA'; Col.Width := 100;
    Col := LV.Columns.Add; Col.Caption := 'Bytes'; Col.Width := 50;
    Col := LV.Columns.Add; Col.Caption := 'Antes (offset: valor)'; Col.Width := 260;
    Col := LV.Columns.Add; Col.Caption := 'Depois'; Col.Width := 260;
    for I := 0 to High(Changes) do
    begin
      Item := LV.Items.Add;
      Item.Caption := IntToStr(Changes[I].LBA);
      Item.SubItems.Add('');
      Item.SubItems.Add(DiffText(Changes[I].Before, Changes[I].After, Diffs));
      Item.SubItems.Add(DiffText(Changes[I].After, Changes[I].Before, Dummy));
      Item.SubItems[0] := IntToStr(Diffs);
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
