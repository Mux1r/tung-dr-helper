#Requires -Version 5.1
# 執行全部測試：powershell -NoProfile -ExecutionPolicy Bypass -File app\tests\run.ps1
# 只跑其中幾個：run.ps1 site ns51。全部用自編的假資料和假視窗，不會碰院內系統，也不會動到正在用的小幫手
param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Only)
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$App = Split-Path $PSScriptRoot
$node = Get-Command node -ErrorAction SilentlyContinue
$tests = @(Get-ChildItem $PSScriptRoot -Filter *.ps1 | Where-Object { $_.Name -notin '_common.ps1', 'run.ps1' } | ForEach-Object { @{ Name = $_.BaseName; File = $_.FullName } })
$tests += @{ Name = 'cdp'; File = (Join-Path $App 'cdp\test.js') }, @{ Name = 'web'; File = (Join-Path $PSScriptRoot 'web\run.js') }
if ($Only) { $tests = @($tests | Where-Object { $_.Name -in $Only }) }
if (-not $tests.Count) { '沒有這個測試'; exit 1 }
$failed = @(); $skipped = @()
foreach ($t in $tests) {
    if ($t.File -like '*.js' -and -not $node) { $skipped += $t.Name; "── $($t.Name)：略過（沒有 Node.js）"; continue }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $out = if ($t.File -like '*.js') { & $node.Source $t.File } else { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $t.File }
    $code = $LASTEXITCODE
    if ($code) { $failed += $t.Name } elseif ("$out" -match '^略過') { $skipped += $t.Name }
    "── $($t.Name)（$([int]$sw.Elapsed.TotalSeconds) 秒）"; $out
}
''
if ($skipped) { "沒有跑：$($skipped -join '、')" }
if ($failed) { "有問題：$($failed -join '、')"; exit 1 }
'全部通過'
