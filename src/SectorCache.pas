unit SectorCache;

{ Cache LRU de blocos lidos do dispositivo. Hex view, templates e busca
  leem sempre por aqui, nunca direto do handle.
  Blocos de 64 KB alinhados; até 256 blocos (16 MB). Se a leitura do bloco
  falha, relê setor a setor e marca só os setores ilegíveis.
  Seguro para leitura concorrente (a busca roda em outra thread). }

{$mode delphi}{$H+}

interface

uses
  SysUtils, Math, SyncObjs, Generics.Collections, SectorDevice;

type
  TCacheBlock = class
  public
    Data: TBytes;
    Bad: array of Boolean;   // por setor
    AnyBad: Boolean;
    LastUse: Int64;
  end;

  TSectorCache = class
  private
    FDevice: TSectorDevice;
    FBlockSize: Integer;
    FMaxBlocks: Integer;
    FBlocks: TObjectDictionary<Int64, TCacheBlock>;
    FTick: Int64;
    FLock: TCriticalSection;
    FIoBuf: Pointer;
    FHits, FMisses: Int64;
    function LoadBlock(Index: Int64): TCacheBlock;
    function GetBlock(Index: Int64): TCacheBlock;
    procedure Evict;
  public
    constructor Create(ADevice: TSectorDevice; ABlockSize: Integer = 64 * 1024;
      AMaxBlocks: Integer = 256);
    destructor Destroy; override;
    { Copia Count bytes de Offset (cortado no fim do dispositivo).
      False se algum setor do trecho é ilegível (esses bytes vêm zerados). }
    function Read(Offset: Int64; Count: Integer; var Buffer: TBytes): Boolean;
    procedure Invalidate;
    procedure InvalidateRange(Offset, Count: Int64);
    function BlockCount: Integer;
    property BlockSize: Integer read FBlockSize;
    property MaxBlocks: Integer read FMaxBlocks;
    property Hits: Int64 read FHits;
    property Misses: Int64 read FMisses;
  end;

implementation

uses
  DiskApi;

constructor TSectorCache.Create(ADevice: TSectorDevice; ABlockSize, AMaxBlocks: Integer);
var
  SS: Integer;
begin
  inherited Create;
  FDevice := ADevice;
  SS := Max(1, Integer(ADevice.SectorSize));
  // bloco múltiplo do setor (setor de 4 KB, 64 KB por bloco)
  FBlockSize := Max(SS, (ABlockSize div SS) * SS);
  FMaxBlocks := Max(1, AMaxBlocks);
  FBlocks := TObjectDictionary<Int64, TCacheBlock>.Create([doOwnsValues]);
  FLock := TCriticalSection.Create;
  FIoBuf := AllocAligned(FBlockSize);
end;

destructor TSectorCache.Destroy;
begin
  FBlocks.Free;
  FLock.Free;
  FreeAligned(FIoBuf);
  inherited;
end;

function TSectorCache.LoadBlock(Index: Int64): TCacheBlock;
var
  SS: Cardinal;
  Start, Len: Int64;
  Sectors, I: Integer;
  FirstLBA: Int64;
begin
  SS := FDevice.SectorSize;
  Start := Index * FBlockSize;
  Len := Min(Int64(FBlockSize), FDevice.Size - Start);
  if Len < 0 then Len := 0;
  Sectors := (Len + SS - 1) div SS;
  FirstLBA := Start div SS;
  Result := TCacheBlock.Create;
  SetLength(Result.Data, Int64(Sectors) * SS);
  SetLength(Result.Bad, Sectors);
  if Sectors = 0 then Exit;
  if FDevice.ReadSectors(FirstLBA, Sectors, FIoBuf) then
    Move(FIoBuf^, Result.Data[0], Int64(Sectors) * SS)
  else
    // bloco com erro: relê setor a setor para isolar o setor ruim
    for I := 0 to Sectors - 1 do
      if FDevice.ReadSectors(FirstLBA + I, 1, FIoBuf) then
        Move(FIoBuf^, Result.Data[Int64(I) * SS], SS)
      else
      begin
        Result.Bad[I] := True;
        Result.AnyBad := True;
        FillChar(Result.Data[Int64(I) * SS], SS, 0);
      end;
end;

procedure TSectorCache.Evict;
var
  Oldest: Int64;
  OldKey, K: Int64;
  B: TCacheBlock;
begin
  Oldest := High(Int64);
  OldKey := -1;
  for K in FBlocks.Keys do
  begin
    B := FBlocks[K];
    if B.LastUse < Oldest then
    begin
      Oldest := B.LastUse;
      OldKey := K;
    end;
  end;
  if OldKey >= 0 then
    FBlocks.Remove(OldKey);
end;

function TSectorCache.GetBlock(Index: Int64): TCacheBlock;
begin
  Inc(FTick);
  if FBlocks.TryGetValue(Index, Result) then
    Inc(FHits)
  else
  begin
    Inc(FMisses);
    while FBlocks.Count >= FMaxBlocks do
      Evict;
    Result := LoadBlock(Index);
    FBlocks.Add(Index, Result);
  end;
  Result.LastUse := FTick;
end;

function TSectorCache.Read(Offset: Int64; Count: Integer; var Buffer: TBytes): Boolean;
var
  Done, InBlock, N, S, FirstSec, LastSec: Integer;
  Pos, Index: Int64;
  B: TCacheBlock;
  SS: Cardinal;
begin
  Result := True;
  if (Offset < 0) or (Offset >= FDevice.Size) then
    Count := 0
  else if Offset + Count > FDevice.Size then
    Count := FDevice.Size - Offset;
  if Count < 0 then Count := 0;
  SetLength(Buffer, Count);
  if Count = 0 then Exit;
  SS := FDevice.SectorSize;
  FLock.Enter;
  try
    Done := 0;
    while Done < Count do
    begin
      Pos := Offset + Done;
      Index := Pos div FBlockSize;
      InBlock := Pos mod FBlockSize;
      B := GetBlock(Index);
      N := Min(Count - Done, Length(B.Data) - InBlock);
      if N <= 0 then
      begin
        FillChar(Buffer[Done], Count - Done, 0);
        Break;
      end;
      Move(B.Data[InBlock], Buffer[Done], N);
      if B.AnyBad then
      begin
        FirstSec := InBlock div Integer(SS);
        LastSec := (InBlock + N - 1) div Integer(SS);
        for S := FirstSec to LastSec do
          if B.Bad[S] then
            Result := False;
      end;
      Inc(Done, N);
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TSectorCache.Invalidate;
begin
  FLock.Enter;
  try
    FBlocks.Clear;
  finally
    FLock.Leave;
  end;
end;

procedure TSectorCache.InvalidateRange(Offset, Count: Int64);
var
  I, First, Last: Int64;
begin
  if Count <= 0 then Exit;
  FLock.Enter;
  try
    First := Offset div FBlockSize;
    Last := (Offset + Count - 1) div FBlockSize;
    I := First;
    while I <= Last do
    begin
      FBlocks.Remove(I);
      Inc(I);
    end;
  finally
    FLock.Leave;
  end;
end;

function TSectorCache.BlockCount: Integer;
begin
  FLock.Enter;
  try
    Result := FBlocks.Count;
  finally
    FLock.Leave;
  end;
end;

end.
