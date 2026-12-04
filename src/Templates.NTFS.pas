unit Templates.NTFS;

{ NTFS Boot Sector (1º setor do volume) e NTFS MFT File Record.

  Dois detalhes que costumam gerar bugs (plano):
  1. Fixup (update sequence): os 2 últimos bytes de cada bloco de 512 bytes
     do registro foram trocados pelo número de sequência; o original está no
     array de fixup. Restaurar antes de interpretar.
  2. Data runs: o byte de cabeçalho diz o tamanho dos campos (nibble baixo =
     bytes da contagem, nibble alto = bytes do offset). O offset tem sinal e
     é relativo ao run anterior; a tela mostra o cluster já somado. 0x00
     encerra a lista. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, Math, UI.Contracts, Templates.Core;

type
  TNTFSBootTemplate = class(TBaseTemplate)
  public
    constructor Create;
    function Parse(const Data: TBytes; BaseOffset: Int64;
      const Ctx: TTemplateContext): TTemplateNode; override;
  end;

  TMFTRecordTemplate = class(TBaseTemplate)
  public
    constructor Create;
    function Parse(const Data: TBytes; BaseOffset: Int64;
      const Ctx: TTemplateContext): TTemplateNode; override;
  end;

  TDataRun = record
    HeaderOffset: Integer;   // posição do byte de cabeçalho no registro
    ByteLen: Integer;        // bytes ocupados pelo run
    Length: Int64;           // clusters
    LCN: Int64;              // cluster absoluto (-1 = esparso)
  end;

{ Restaura o fixup de um registro (FILE/INDX). Retorna False se a
  assinatura de algum bloco não confere. Rec é alterado no lugar. }
function ApplyFixup(var Rec: TBytes; out Msg: string): Boolean;
{ Decodifica os data runs a partir de P. False se a lista é inválida. }
function DecodeDataRuns(const D: TBytes; P, Limit: Integer; out Runs: TArray<TDataRun>;
  out Msg: string): Boolean;
function AttrTypeName(T: Cardinal): string;
{ Offset absoluto do registro RecNo da MFT. Segue os data runs do $DATA do
  próprio $MFT (registro 0), então funciona com a MFT fragmentada. }
function MftRecordOffset(const Vol: TVolumeInfo; Read: TReadFunc; RecNo: Int64;
  out Offset: Int64; out Msg: string): Boolean;

implementation

{ ---- boot sector ---- }

constructor TNTFSBootTemplate.Create;
begin
  inherited Create('NTFS Boot Sector', 512);
end;

function TNTFSBootTemplate.Parse(const Data: TBytes; BaseOffset: Int64;
  const Ctx: TTemplateContext): TTemplateNode;
var
  N: TTemplateNode;
  BPS, SPC, Clu, MftClu, MirrClu, TotSec: Int64;
  RecRaw, IdxRaw: ShortInt;
begin
  if not NewRoot(Data, Result) then Exit;
  Result.Add('Jump instruction', 0, 3, HexBytes(Data, 0, 3));
  N := Result.Add('OEM ID', 3, 8, AsciiStr(Data, 3, 8));
  if AsciiStr(Data, 3, 8) <> 'NTFS    ' then
  begin
    MarkInvalid(N, 'esperado "NTFS"');
    Result.ValueText := 'não é um boot sector NTFS';
  end;
  BPS := U16(Data, 11);
  N := Result.Add('Bytes per sector', 11, 2, IntToStr(BPS));
  if not IsPow2(BPS) or (BPS < 256) or (BPS > 4096) then MarkInvalid(N);
  SPC := U8(Data, 13);
  if SPC > $80 then SPC := Int64(1) shl (256 - SPC);
  N := Result.Add('Sectors per cluster', 13, 1, IntToStr(SPC));
  if not IsPow2(SPC) then MarkInvalid(N);
  Clu := BPS * SPC;
  Result.Add('Reserved sectors', 14, 2, IntToStr(U16(Data, 14)));
  Result.Add('Media descriptor', 21, 1, HexByte(U8(Data, 21)));
  Result.Add('Sectors per track', 24, 2, IntToStr(U16(Data, 24)));
  Result.Add('Number of heads', 26, 2, IntToStr(U16(Data, 26)));
  Result.Add('Hidden sectors', 28, 4, FmtNum(U32(Data, 28)));
  TotSec := U64(Data, 40);
  N := Result.Add('Total sectors', 40, 8, Format('%s (%s)', [FmtNum(TotSec), SizeText(TotSec * BPS)]));
  if TotSec <= 0 then MarkInvalid(N);
  MftClu := U64(Data, 48);
  MirrClu := U64(Data, 56);
  if (Clu > 0) and (MftClu > 0) and (MftClu < TotSec) then
    Result.Add('MFT cluster', 48, 8, FmtNum(MftClu), BaseOffset + MftClu * Clu)
  else
    MarkInvalid(Result.Add('MFT cluster', 48, 8, FmtNum(MftClu)));
  if (Clu > 0) and (MirrClu > 0) and (MirrClu < TotSec) then
    Result.Add('MFTMirr cluster', 56, 8, FmtNum(MirrClu), BaseOffset + MirrClu * Clu)
  else
    MarkInvalid(Result.Add('MFTMirr cluster', 56, 8, FmtNum(MirrClu)));
  RecRaw := I8(Data, 64);
  if RecRaw < 0 then
    N := Result.Add('Clusters per MFT record', 64, 1, Format('%d (2^%d = %d bytes)',
      [RecRaw, -RecRaw, Pow2(-RecRaw)]))
  else
    N := Result.Add('Clusters per MFT record', 64, 1, Format('%d (%d bytes)', [RecRaw, RecRaw * Clu]));
  IdxRaw := I8(Data, 68);
  if IdxRaw < 0 then
    Result.Add('Clusters per index block', 68, 1, Format('%d (%d bytes)', [IdxRaw, Pow2(-IdxRaw)]))
  else
    Result.Add('Clusters per index block', 68, 1, Format('%d (%d bytes)', [IdxRaw, IdxRaw * Clu]));
  Result.Add('Volume serial number', 72, 8, IntToHex(U64(Data, 72), 16));
  Result.Add('Checksum', 80, 4, Hex32(U32(Data, 80)));
  Result.Add('Boot code', 84, 426, HexBytes(Data, 84, 6) + ' ...');
  N := Result.Add('Signature', 510, 2, Hex16(U16(Data, 510)));
  if U16(Data, 510) <> $AA55 then MarkInvalid(N, 'esperado 0xAA55');
  if (BPS > 0) and (TotSec > 0) and
    ((Ctx.DiskSize = 0) or (BaseOffset + TotSec * BPS < Ctx.DiskSize)) then
    Result.Add('(cópia do boot sector)', 0, 0, Format('último setor do volume, LBA %s',
      [FmtNum((BaseOffset + TotSec * BPS) div Max(Int64(1), Int64(Ctx.SectorSize)))]),
      BaseOffset + TotSec * BPS);
  if not Result.Invalid and (Result.ValueText = '') then
    Result.ValueText := Format('%s, cluster de %d bytes', [SizeText((TotSec + 1) * BPS), Clu]);
end;

{ ---- fixup e data runs ---- }

function ApplyFixup(var Rec: TBytes; out Msg: string): Boolean;
var
  UsaOfs, UsaCount, Stride, I, P: Integer;
  USN: Word;
begin
  Msg := '';
  UsaOfs := U16(Rec, 4);
  UsaCount := U16(Rec, 6);   // inclui o próprio USN
  if (UsaCount < 2) or (UsaOfs < 8) or (UsaOfs + UsaCount * 2 > Length(Rec)) then
  begin
    Msg := 'array de fixup fora do registro';
    Exit(False);
  end;
  Stride := Length(Rec) div (UsaCount - 1);
  if (Stride < 256) or ((UsaCount - 1) * Stride > Length(Rec)) then
  begin
    Msg := 'quantidade de fixups não bate com o tamanho do registro';
    Exit(False);
  end;
  USN := U16(Rec, UsaOfs);
  Result := True;
  for I := 1 to UsaCount - 1 do
  begin
    P := I * Stride - 2;
    if U16(Rec, P) <> USN then
    begin
      Result := False;
      Msg := Format('bloco %d sem o número de sequência (registro rasgado)', [I]);
    end;
    Rec[P] := Rec[UsaOfs + I * 2];
    Rec[P + 1] := Rec[UsaOfs + I * 2 + 1];
  end;
end;

function DecodeDataRuns(const D: TBytes; P, Limit: Integer; out Runs: TArray<TDataRun>;
  out Msg: string): Boolean;
var
  H, LenSz, OfsSz, K, Count: Integer;
  RunLen, Delta, LCN: Int64;
  R: TDataRun;
begin
  Runs := nil;
  Msg := '';
  LCN := 0;
  Count := 0;
  if Limit > Length(D) then Limit := Length(D);
  while P < Limit do
  begin
    H := D[P];
    if H = 0 then Exit(True);
    LenSz := H and $0F;
    OfsSz := H shr 4;
    if (LenSz = 0) or (LenSz > 8) or (OfsSz > 8) or (P + 1 + LenSz + OfsSz > Limit) then
    begin
      Msg := Format('cabeçalho de run inválido (%s) no offset %d', [HexByte(H), P]);
      Exit(False);
    end;
    RunLen := 0;
    for K := LenSz - 1 downto 0 do
      RunLen := (RunLen shl 8) or D[P + 1 + K];
    R.HeaderOffset := P;
    R.ByteLen := 1 + LenSz + OfsSz;
    R.Length := RunLen;
    if OfsSz = 0 then
      R.LCN := -1    // esparso
    else
    begin
      Delta := 0;
      for K := OfsSz - 1 downto 0 do
        Delta := (Delta shl 8) or D[P + 1 + LenSz + K];
      // extensão de sinal
      if (D[P + LenSz + OfsSz] and $80) <> 0 then
        Delta := Delta - (Int64(1) shl (OfsSz * 8));
      LCN := LCN + Delta;
      R.LCN := LCN;
      if LCN < 0 then
      begin
        Msg := Format('cluster negativo no run do offset %d', [P]);
        Exit(False);
      end;
    end;
    SetLength(Runs, Count + 1);
    Runs[Count] := R;
    Inc(Count);
    if Count > 4096 then
    begin
      Msg := 'runs demais';
      Exit(False);
    end;
    Inc(P, R.ByteLen);
  end;
  Msg := 'lista de runs sem terminador 0x00';
  Result := False;
end;

function AttrTypeName(T: Cardinal): string;
begin
  case T of
    $10: Result := '$STANDARD_INFORMATION';
    $20: Result := '$ATTRIBUTE_LIST';
    $30: Result := '$FILE_NAME';
    $40: Result := '$OBJECT_ID';
    $50: Result := '$SECURITY_DESCRIPTOR';
    $60: Result := '$VOLUME_NAME';
    $70: Result := '$VOLUME_INFORMATION';
    $80: Result := '$DATA';
    $90: Result := '$INDEX_ROOT';
    $A0: Result := '$INDEX_ALLOCATION';
    $B0: Result := '$BITMAP';
    $C0: Result := '$REPARSE_POINT';
    $D0: Result := '$EA_INFORMATION';
    $E0: Result := '$EA';
    $100: Result := '$LOGGED_UTILITY_STREAM';
  else
    Result := 'desconhecido';
  end;
end;

function FileAttrText(A: Cardinal): string;
begin
  Result := '';
  if (A and $0001) <> 0 then Result := Result + 'somente leitura, ';
  if (A and $0002) <> 0 then Result := Result + 'oculto, ';
  if (A and $0004) <> 0 then Result := Result + 'sistema, ';
  if (A and $0020) <> 0 then Result := Result + 'arquivo, ';
  if (A and $0100) <> 0 then Result := Result + 'temporário, ';
  if (A and $0200) <> 0 then Result := Result + 'esparso, ';
  if (A and $0400) <> 0 then Result := Result + 'ponto de reparse, ';
  if (A and $0800) <> 0 then Result := Result + 'compactado, ';
  if (A and $4000) <> 0 then Result := Result + 'criptografado, ';
  if (A and $10000000) <> 0 then Result := Result + 'diretório, ';
  if Result <> '' then SetLength(Result, Length(Result) - 2) else Result := 'normal';
  Result := Hex32(A) + ' ' + Result;
end;

function NamespaceText(N: Byte): string;
begin
  case N of
    0: Result := 'POSIX';
    1: Result := 'Win32';
    2: Result := 'DOS';
    3: Result := 'Win32 e DOS';
  else
    Result := 'inválido';
  end;
end;

{ ---- registro da MFT ---- }

constructor TMFTRecordTemplate.Create;
begin
  inherited Create('NTFS MFT File Record', 1024);
end;

procedure AddTimes(Parent: TTemplateNode; const D: TBytes; P: Integer);
begin
  Parent.Add('Created', P, 8, FileTimeStr(U64(D, P)));
  Parent.Add('Modified', P + 8, 8, FileTimeStr(U64(D, P + 8)));
  Parent.Add('MFT changed', P + 16, 8, FileTimeStr(U64(D, P + 16)));
  Parent.Add('Accessed', P + 24, 8, FileTimeStr(U64(D, P + 24)));
end;

function TMFTRecordTemplate.Parse(const Data: TBytes; BaseOffset: Int64;
  const Ctx: TTemplateContext): TTemplateNode;
var
  Rec, Full: TBytes;
  N, A, Runs, Sub: TTemplateNode;
  Sig, FixMsg, BestName, AName, Preview: string;
  FixOk: Boolean;
  Flags, AttrOfs, Used, Alloc, P, ALen, NameLen, NameOfs, VOfs, VLen, RunOfs, I: Integer;
  AType: Cardinal;
  NonRes: Boolean;
  RecNo, ParentRef: Int64;
  DRuns: TArray<TDataRun>;
  RunMsg: string;
  Guard, NS: Integer;
  RecSize: Integer;
  Vol: TVolumeInfo;
  ClusterOk: Boolean;
begin
  if not NewRoot(Data, Result) then Exit;
  Vol := Ctx.Volume;
  ClusterOk := (Vol.Kind = fsNTFS) and (Vol.ClusterSize > 0);

  Sig := AsciiStr(Data, 0, 4);
  N := Result.Add('Signature', 0, 4, Sig);
  if Sig = 'BAAD' then
    MarkInvalid(N, 'registro marcado como corrompido pelo chkdsk')
  else if Sig <> 'FILE' then
  begin
    MarkInvalid(N, 'esperado "FILE"');
    Result.ValueText := 'não é um registro da MFT';
    Exit;
  end;

  // registro maior que 1 KB (alguns volumes de 4 KB): relê inteiro
  Alloc := U32(Data, 28);
  Rec := Copy(Data, 0, Length(Data));
  if (Alloc > Length(Data)) and (Alloc <= 65536) and Assigned(Ctx.Read) and
    Ctx.Read(BaseOffset, Alloc, Full) and (Length(Full) = Alloc) then
    Rec := Full;
  RecSize := Length(Rec);
  if (Alloc >= 256) and (Alloc < RecSize) then
  begin
    SetLength(Rec, Alloc);
    RecSize := Alloc;
  end;

  Result.Size := RecSize;
  FixOk := ApplyFixup(Rec, FixMsg);
  N := Result.Add('Update sequence offset', 4, 2, IntToStr(U16(Rec, 4)));
  N := Result.Add('Update sequence count', 6, 2, IntToStr(U16(Rec, 6)));
  N := Result.Add('Update sequence array', U16(Rec, 4), U16(Rec, 6) * 2,
    'USN ' + Hex16(U16(Data, U16(Data, 4))));
  if FixOk then
    N.ValueText := N.ValueText + ' (fixup aplicado, confere)'
  else
    MarkInvalid(N, FixMsg);
  Result.Add('$LogFile sequence number', 8, 8, FmtNum(U64(Rec, 8)));
  Result.Add('Sequence number', 16, 2, IntToStr(U16(Rec, 16)));
  Result.Add('Hard link count', 18, 2, IntToStr(U16(Rec, 18)));
  AttrOfs := U16(Rec, 20);
  N := Result.Add('First attribute offset', 20, 2, IntToStr(AttrOfs));
  if (AttrOfs < 42) or (AttrOfs >= RecSize) then MarkInvalid(N);
  Flags := U16(Rec, 22);
  Sub := Result.Add('Flags', 22, 2, Hex16(Flags));
  if (Flags and 1) <> 0 then Sub.ValueText := Sub.ValueText + ' em uso' else Sub.ValueText := Sub.ValueText + ' livre (apagado)';
  if (Flags and 2) <> 0 then Sub.ValueText := Sub.ValueText + ', diretório';
  Used := U32(Rec, 24);
  N := Result.Add('Used size', 24, 4, IntToStr(Used));
  if (Used > RecSize) or (Used < AttrOfs) then MarkInvalid(N);
  Result.Add('Allocated size', 28, 4, IntToStr(Alloc));
  ParentRef := U64(Rec, 32);
  Result.Add('Base record reference', 32, 8, Format('registro %s, seq %d',
    [FmtNum(ParentRef and $FFFFFFFFFFFF), (ParentRef shr 48) and $FFFF]));
  Result.Add('Next attribute ID', 40, 2, IntToStr(U16(Rec, 40)));
  RecNo := U32(Rec, 44);
  Result.Add('MFT record number', 44, 4, FmtNum(RecNo));

  // atributos
  BestName := '';
  P := AttrOfs;
  Guard := 0;
  if Used > RecSize then Used := RecSize;
  while (P >= 42) and (P + 16 <= RecSize) and (Guard < 64) do
  begin
    Inc(Guard);
    AType := U32(Rec, P);
    if AType = $FFFFFFFF then
    begin
      Result.Add('End marker', P, 4, Hex32(AType));
      Break;
    end;
    ALen := U32(Rec, P + 4);
    if (ALen < 16) or (P + ALen > RecSize) or ((ALen and 7) <> 0) then
    begin
      MarkInvalid(Result.Add('Atributo', P, 8, Hex32(AType)), 'tamanho do atributo inválido');
      Break;
    end;
    NonRes := U8(Rec, P + 8) <> 0;
    NameLen := U8(Rec, P + 9);
    NameOfs := U16(Rec, P + 10);
    AName := '';
    if (NameLen > 0) and (NameOfs + NameLen * 2 <= ALen) then
      AName := ':' + Utf16Str(Rec, P + NameOfs, NameLen);
    A := Result.Add(Format('Attribute %s%s', [AttrTypeName(AType), AName]), P, ALen, '');
    A.Add('Type', P, 4, Format('%s %s', [Hex32(AType), AttrTypeName(AType)]));
    A.Add('Length', P + 4, 4, IntToStr(ALen));
    if NonRes then
      A.Add('Non-resident flag', P + 8, 1, '1 (não residente)')
    else
      A.Add('Non-resident flag', P + 8, 1, '0 (residente)');
    A.Add('Name length', P + 9, 1, IntToStr(NameLen));
    A.Add('Flags', P + 12, 2, Hex16(U16(Rec, P + 12)));
    A.Add('Attribute ID', P + 14, 2, IntToStr(U16(Rec, P + 14)));

    if not NonRes then
    begin
      VLen := U32(Rec, P + 16);
      VOfs := U16(Rec, P + 20);
      A.Add('Value length', P + 16, 4, IntToStr(VLen));
      N := A.Add('Value offset', P + 20, 2, IntToStr(VOfs));
      if (VOfs + VLen > ALen) then
      begin
        MarkInvalid(N, 'valor fora do atributo');
        P := P + ALen;
        Continue;
      end;
      VOfs := P + VOfs;   // absoluto no registro
      case AType of
        $10:
          begin
            AddTimes(A, Rec, VOfs);
            if VLen >= 36 then
              A.Add('File attributes', VOfs + 32, 4, FileAttrText(U32(Rec, VOfs + 32)));
            A.ValueText := 'datas e atributos';
          end;
        $30:
          begin
            ParentRef := U64(Rec, VOfs);
            if (Vol.Kind = fsNTFS) and (Vol.MftOffset >= 0) and (Vol.MftRecordSize > 0) then
              A.Add('Parent directory', VOfs, 8, Format('registro %s',
                [FmtNum(ParentRef and $FFFFFFFFFFFF)]),
                Vol.MftOffset + (ParentRef and $FFFFFFFFFFFF) * Vol.MftRecordSize)
            else
              A.Add('Parent directory', VOfs, 8, Format('registro %s',
                [FmtNum(ParentRef and $FFFFFFFFFFFF)]));
            AddTimes(A, Rec, VOfs + 8);
            A.Add('Allocated size', VOfs + 40, 8, FmtNum(U64(Rec, VOfs + 40)));
            A.Add('Real size', VOfs + 48, 8, FmtNum(U64(Rec, VOfs + 48)));
            A.Add('Flags', VOfs + 56, 4, FileAttrText(U32(Rec, VOfs + 56)));
            NameLen := U8(Rec, VOfs + 64);
            NS := U8(Rec, VOfs + 65);
            A.Add('Name length', VOfs + 64, 1, IntToStr(NameLen));
            A.Add('Namespace', VOfs + 65, 1, Format('%d %s', [NS, NamespaceText(NS)]));
            if 66 + NameLen * 2 <= VLen then
            begin
              AName := Utf16Str(Rec, VOfs + 66, NameLen);
              A.Add('Name', VOfs + 66, NameLen * 2, AName);
              A.ValueText := AName;
              // prefere o nome Win32 ao nome curto DOS
              if (BestName = '') or (NS <> 2) then BestName := AName;
            end
            else
              MarkInvalid(A.Add('Name', VOfs + 66, 0, ''), 'nome fora do atributo');
          end;
        $80:
          begin
            Preview := AsciiStr(Rec, VOfs, Min(VLen, 48));
            A.Add('Conteúdo (residente)', VOfs, VLen, Preview);
            A.ValueText := Format('%d bytes, no próprio registro', [VLen]);
          end;
      else
        A.ValueText := Format('%d bytes residentes', [VLen]);
      end;
    end
    else
    begin
      A.Add('Starting VCN', P + 16, 8, FmtNum(U64(Rec, P + 16)));
      A.Add('Last VCN', P + 24, 8, FmtNum(U64(Rec, P + 24)));
      RunOfs := U16(Rec, P + 32);
      A.Add('Data runs offset', P + 32, 2, IntToStr(RunOfs));
      A.Add('Compression unit', P + 34, 2, IntToStr(U16(Rec, P + 34)));
      A.Add('Allocated size', P + 40, 8, FmtNum(U64(Rec, P + 40)));
      A.Add('Real size', P + 48, 8, FmtNum(U64(Rec, P + 48)));
      A.Add('Initialized size', P + 56, 8, FmtNum(U64(Rec, P + 56)));
      A.ValueText := Format('%s, fora do registro', [SizeText(U64(Rec, P + 48))]);
      if (RunOfs < 64) or (RunOfs >= ALen) then
        MarkInvalid(A.Add('Data runs', P + RunOfs, 0, ''), 'offset dos runs inválido')
      else
      begin
        Runs := A.Add('Data runs', P + RunOfs, ALen - RunOfs, '');
        if not DecodeDataRuns(Rec, P + RunOfs, P + ALen, DRuns, RunMsg) then
          MarkInvalid(Runs, RunMsg);
        for I := 0 to High(DRuns) do
          if DRuns[I].LCN < 0 then
            Runs.Add(Format('Run %d', [I + 1]), DRuns[I].HeaderOffset, DRuns[I].ByteLen,
              Format('%s clusters esparsos (zeros)', [FmtNum(DRuns[I].Length)]))
          else if ClusterOk then
            Runs.Add(Format('Run %d', [I + 1]), DRuns[I].HeaderOffset, DRuns[I].ByteLen,
              Format('cluster %s, %s clusters (%s)', [FmtNum(DRuns[I].LCN),
              FmtNum(DRuns[I].Length), SizeText(DRuns[I].Length * Vol.ClusterSize)]),
              Vol.ClusterBase + DRuns[I].LCN * Vol.ClusterSize)
          else
            Runs.Add(Format('Run %d', [I + 1]), DRuns[I].HeaderOffset, DRuns[I].ByteLen,
              Format('cluster %s, %s clusters (aplique o boot sector do volume para ' +
              'habilitar o link)', [FmtNum(DRuns[I].LCN), FmtNum(DRuns[I].Length)]));
        if Runs.ValueText = '' then
          Runs.ValueText := Format('%d run(s)', [Length(DRuns)]);
      end;
    end;
    P := P + ALen;
  end;

  if BestName = '' then BestName := Format('registro %s', [FmtNum(RecNo)]);
  if (Flags and 1) = 0 then BestName := BestName + ' (apagado)';
  if (Flags and 2) <> 0 then BestName := BestName + ' [pasta]';
  Result.ValueText := BestName;
end;

{ ---- localização de registros ---- }

function MftRecordOffset(const Vol: TVolumeInfo; Read: TReadFunc; RecNo: Int64;
  out Offset: Int64; out Msg: string): Boolean;
var
  Rec: TBytes;
  RecSize, P, ALen, Guard, I: Integer;
  Runs: TArray<TDataRun>;
  ByteOfs, Vcn, InCluster, RunStart: Int64;
begin
  Result := False;
  Offset := -1;
  Msg := '';
  if (Vol.Kind <> fsNTFS) or (Vol.ClusterSize <= 0) or (Vol.MftOffset < 0) then
  begin
    Msg := 'não é um volume NTFS reconhecido';
    Exit;
  end;
  if RecNo < 0 then
  begin
    Msg := 'número de registro negativo';
    Exit;
  end;
  RecSize := Vol.MftRecordSize;
  if RecSize <= 0 then RecSize := 1024;
  if not Assigned(Read) or not Read(Vol.MftOffset, RecSize, Rec) or
    (Length(Rec) < RecSize) then
  begin
    Msg := 'não foi possível ler o registro 0 da MFT';
    Exit;
  end;
  if AsciiStr(Rec, 0, 4) <> 'FILE' then
  begin
    Msg := 'o registro 0 da MFT não tem a assinatura FILE';
    Exit;
  end;
  if not ApplyFixup(Rec, Msg) then
    Exit;

  // $DATA sem nome, não residente
  P := U16(Rec, 20);
  Guard := 0;
  Runs := nil;
  while (P >= 42) and (P + 16 <= RecSize) and (Guard < 64) do
  begin
    Inc(Guard);
    if U32(Rec, P) = $FFFFFFFF then Break;
    ALen := U32(Rec, P + 4);
    if (ALen < 16) or (P + ALen > RecSize) then Break;
    if (U32(Rec, P) = $80) and (U8(Rec, P + 8) <> 0) and (U8(Rec, P + 9) = 0) then
    begin
      if not DecodeDataRuns(Rec, P + U16(Rec, P + 32), P + ALen, Runs, Msg) then
        Exit;
      Break;
    end;
    Inc(P, ALen);
  end;
  if Runs = nil then
  begin
    Msg := 'o $MFT não tem data runs';
    Exit;
  end;

  ByteOfs := RecNo * RecSize;
  Vcn := ByteOfs div Vol.ClusterSize;
  InCluster := ByteOfs mod Vol.ClusterSize;
  RunStart := 0;
  for I := 0 to High(Runs) do
  begin
    if Vcn < RunStart + Runs[I].Length then
    begin
      if Runs[I].LCN < 0 then
      begin
        Msg := 'o registro cai num trecho esparso';
        Exit;
      end;
      Offset := Vol.ClusterBase + (Runs[I].LCN + (Vcn - RunStart)) * Vol.ClusterSize + InCluster;
      Exit(True);
    end;
    Inc(RunStart, Runs[I].Length);
  end;
  Msg := Format('a MFT tem só %s registros', [FmtNum(RunStart * Vol.ClusterSize div RecSize)]);
end;

end.
