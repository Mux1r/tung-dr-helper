#Requires -Version 5.1
# 測試共用：Check 記錄結果，Complete-Test 印出總數並結束。假資料一律自編，不放真實病人資料
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$App = Split-Path $PSScriptRoot
$Utf8 = New-Object Text.UTF8Encoding $false
$script:Bad = 0; $script:Total = 0
function Check([string]$Name, $Ok, $Got = '') {
    $script:Total++
    if (-not $Ok) { $script:Bad++; "✗ ${Name}：$Got" }
}
function Complete-Test {
    if ($script:Bad) { "$($script:Bad) / $($script:Total) 個不對"; exit 1 }
    "ok（$($script:Total) 個）"; exit 0
}
# 測試用的暫存資料夾，每次重建
function New-TestDir([string]$Name) {
    $d = Join-Path ([IO.Path]::GetTempPath()) "tdh-test-$PID-$Name"
    New-Item -ItemType Directory -Force $d | Out-Null
    $d
}
# 只取出檔案裡的函式，不執行檔案本身（server.ps1 一執行就會開伺服器）
function Get-FileFunctions([string]$Path, [string[]]$Name = @()) {
    $err = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$err)
    if ($err) { throw "$Path 有語法錯誤：$($err[0].Message)" }
    $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $false) |
        Where-Object { -not $Name.Count -or $_.Name -in $Name } | ForEach-Object { $_.Extent.Text }
}
