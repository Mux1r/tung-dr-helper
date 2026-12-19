#Requires -Version 5.1
<#
  使用 Windows 內建 .NET Framework 4.x csc.exe 重新編譯根目錄「童童醫師助手.exe」並內嵌 app\app.ico。
    powershell -ExecutionPolicy Bypass -File .\app\launcher\build-exe.ps1
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot)
$csc  = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = 'C:\Windows\Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path $csc)) { throw '找不到系統內建 csc.exe（.NET Framework 4.x）' }

$src = Join-Path $PSScriptRoot 'Launcher.cs'
$ico = Join-Path $root 'app\app.ico'
$out = Join-Path $root '童童醫師助手.exe'

& $csc /nologo /target:winexe /optimize+ /utf8output "/win32icon:$ico" /r:System.Windows.Forms.dll "/out:$out" $src
if ($LASTEXITCODE -ne 0) { throw "csc 編譯失敗 (Exit=$LASTEXITCODE)" }
Write-Host "已建置：$out ($((Get-Item $out).Length) bytes)" -ForegroundColor Green
