unit SearchEngine;

{ Busca de padrão (hex, ANSI ou UTF-16) em blocos de 1 MB, para frente ou
  para trás, num intervalo de bytes. Os blocos se sobrepõem em
  (tamanho do padrão - 1) bytes, para achar o padrão que atravessa dois
  blocos. Setor ilegível: o bloco é relido setor a setor e os bytes
  ilegíveis nunca casam. Roda na thread de busca; lê pelo cache. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, Math, UI.Contracts;

const
  SEARCH_BLOCK = 1024 * 1024;

{ RangeHi é exclusivo. Retorna o offset, -1 (não achou) ou -2 (cancelado). }
function SearchPattern(const Src: IDiskSource; const Pat: TBytes; FoldCase: Boolean;
  Start, RangeLo, RangeHi: Int64; Backward: Boolean; Cancel: PBoolean;
  Report: TProgressProc): Int64;

implementation

{ Lê o trecho; se algum setor é ilegível, relê por setor e marca em Valid
  (nil = tudo legível). }
procedure ReadBlock(const Src: IDiskSource; Off: Int64; Len: Integer;
  var Buf: TBytes; var Valid: TBytes);
var
  SS, P, N, K: Integer;
  Sec: TBytes;
  Pos0: Int64;
begin
  Valid := nil;
  if Src.ReadBytes(Off, Len, Buf) and (Length(Buf) = Len) then Exit;
  SetLength(Buf, Len);
  SetLength(Valid, Len);
  FillChar(Valid[0], Len, 0);
  SS := Max(1, Integer(Src.SectorSize));
  P := 0;
  while P < Len do
  begin
    Pos0 := Off + P;
    N := SS - Integer(Pos0 mod SS);
    if N > Len - P then N := Len - P;
    if Src.ReadBytes(Pos0, N, Sec) and (Length(Sec) = N) then
    begin
      Move(Sec[0], Buf[P], N);
      for K := P to P + N - 1 do Valid[K] := 1;
    end;
    Inc(P, N);
  end;
end;

function SearchPattern(const Src: IDiskSource; const Pat: TBytes; FoldCase: Boolean;
  Start, RangeLo, RangeHi: Int64; Backward: Boolean; Cancel: PBoolean;
  Report: TProgressProc): Int64;
var
  PL, I, J: Integer;
  P0, BStart, BEnd, EndPos, Total: Int64;
  Buf, Valid, P: TBytes;
  Len: Int64;

  function Fold(B: Byte): Byte; inline;
  begin
    if FoldCase and (B >= Ord('A')) and (B <= Ord('Z')) then
      Result := B + 32
    else
      Result := B;
  end;

  function MatchAt(Idx: Integer): Boolean;
  var
    K: Integer;
  begin
    if Fold(Buf[Idx]) <> P[0] then Exit(False);
    for K := 1 to PL - 1 do
      if Fold(Buf[Idx + K]) <> P[K] then
        Exit(False);
    if Valid <> nil then
      for K := 0 to PL - 1 do
        if Valid[Idx + K] = 0 then
          Exit(False);
    Result := True;
  end;

begin
  Result := -1;
  PL := Length(Pat);
  if (PL = 0) or (Src = nil) then Exit;
  SetLength(P, PL);
  for I := 0 to PL - 1 do
    P[I] := Fold(Pat[I]);
  if RangeLo < 0 then RangeLo := 0;
  RangeHi := Min(RangeHi, Src.Size);
  Total := Max(Int64(1), RangeHi - RangeLo);

  if not Backward then
  begin
    P0 := Max(Start, RangeLo);
    while P0 + PL <= RangeHi do
    begin
      if (Cancel <> nil) and Cancel^ then Exit(-2);
      Len := Min(Int64(SEARCH_BLOCK) + PL - 1, RangeHi - P0);
      ReadBlock(Src, P0, Len, Buf, Valid);
      for J := 0 to Length(Buf) - PL do
        if MatchAt(J) then
          Exit(P0 + J);
      Inc(P0, SEARCH_BLOCK);
      if Assigned(Report) then
        Report(Min(1.0, (P0 - RangeLo) / Total));
    end;
  end
  else
  begin
    EndPos := Min(Start, RangeHi);   // o casamento deve começar antes daqui
    while EndPos > RangeLo do
    begin
      if (Cancel <> nil) and Cancel^ then Exit(-2);
      BStart := Max(RangeLo, EndPos - SEARCH_BLOCK);
      BEnd := Min(EndPos + PL - 1, RangeHi);
      ReadBlock(Src, BStart, BEnd - BStart, Buf, Valid);
      for J := Length(Buf) - PL downto 0 do
        if (BStart + J < EndPos) and MatchAt(J) then
          Exit(BStart + J);
      EndPos := BStart;
      if Assigned(Report) then
        Report(Min(1.0, 1 - (EndPos - RangeLo) / Total));
    end;
  end;
end;

end.
