# Compila o DiskEditor (Win64) pela linha de comando, sem abrir a IDE.
# Uso:  powershell -ExecutionPolicy Bypass -File build.ps1 [-Run]
param([switch]$Run)

$ErrorActionPreference = 'Stop'
$proj = $PSScriptRoot

# 1. Localiza o RAD Studio mais recente pelo registro (23.0 = Delphi 12, 37.0 = Delphi 13)
$root = $null
foreach ($hive in 'HKCU:\Software\Embarcadero\BDS', 'HKLM:\SOFTWARE\WOW6432Node\Embarcadero\BDS') {
    if (-not (Test-Path $hive)) { continue }
    $ver = Get-ChildItem $hive |
        Where-Object { (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).RootDir } |
        Sort-Object { [double]$_.PSChildName } -Descending | Select-Object -First 1
    if ($ver) { $root = (Get-ItemProperty $ver.PSPath).RootDir.TrimEnd('\'); break }
}
if (-not $root) { throw 'Delphi/RAD Studio não encontrado no registro.' }
$dcc = Join-Path $root 'bin\dcc64.exe'
if (-not (Test-Path $dcc)) { throw "dcc64.exe não encontrado em $root\bin (instale a plataforma Win64)." }
Write-Host "RAD Studio: $root"

# 2. Gera DiskEditor.res (manifesto: temas, Per Monitor v2, asInvoker) se a IDE ainda não criou
$res = Join-Path $proj 'DiskEditor.res'
if (-not (Test-Path $res)) {
    $tmp = Join-Path $proj 'build'
    New-Item -ItemType Directory -Force $tmp | Out-Null
    @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <dependency><dependentAssembly>
    <assemblyIdentity type="win32" name="Microsoft.Windows.Common-Controls" version="6.0.0.0"
      processorArchitecture="*" publicKeyToken="6595b64144ccf1df" language="*"/>
  </dependentAssembly></dependency>
  <trustInfo xmlns="urn:schemas-microsoft-com:asm.v3"><security><requestedPrivileges>
    <requestedExecutionLevel level="asInvoker" uiAccess="false"/>
  </requestedPrivileges></security></trustInfo>
  <application xmlns="urn:schemas-microsoft-com:asm.v3"><windowsSettings>
    <dpiAware xmlns="http://schemas.microsoft.com/SMI/2005/WindowsSettings">true/pm</dpiAware>
    <dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2</dpiAwareness>
  </windowsSettings></application>
</assembly>
'@ | Set-Content -Encoding UTF8 (Join-Path $tmp 'DiskEditor.manifest')
    '1 24 "DiskEditor.manifest"' | Set-Content -Encoding ASCII (Join-Path $tmp 'DiskEditor.rc')
    & (Join-Path $root 'bin\brcc32.exe') -fo"$res" (Join-Path $tmp 'DiskEditor.rc')
    if ($LASTEXITCODE -ne 0) { throw 'brcc32 falhou ao gerar DiskEditor.res.' }
}

# 3. Compila
$lib = Join-Path $root 'lib\win64\release'
$out = Join-Path $proj 'bin\Win64'
$dcu = Join-Path $proj 'dcu\Win64'
New-Item -ItemType Directory -Force $out, $dcu | Out-Null
$env:BDS = $root
Push-Location $proj
try {
    & $dcc -B -Q "-E$out" "-NU$dcu" "-U$lib" "-R$lib" "-I$lib" 'DiskEditor.dpr'
    $code = $LASTEXITCODE
} finally { Pop-Location }
if ($code -ne 0) { throw "Compilação falhou (código $code)." }
Write-Host "OK: $out\DiskEditor.exe"

if ($Run) { Start-Process (Join-Path $out 'DiskEditor.exe') }
