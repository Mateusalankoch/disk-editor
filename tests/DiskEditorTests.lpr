program DiskEditorTests;

{ Testes do núcleo do Disk Editor (FPCUnit, console).
  Uso:  DiskEditorTests.exe --all --format=plain
  Não precisa de administrador: usa arquivos temporários, dispositivos em
  memória e os discos de demonstração. }

{$mode delphi}{$H+}

uses
  SysUtils, consoletestrunner,
  TestHelpers, TestCore, TestStructures, TestDevices, TestPhys;

var
  App: TTestRunner;
begin
  Randomize;
  DefaultFormat := fPlain;
  DefaultRunAllTests := True;
  App := TTestRunner.Create(nil);
  try
    App.Initialize;
    App.Title := 'Disk Editor - testes';
    App.Run;
  finally
    App.Free;
  end;
end.
