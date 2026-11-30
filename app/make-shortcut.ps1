﻿#Requires -Version 5.1
# 選用：在程式資料夾外層（和桌面，可選）建立「童童醫師助手」捷徑，有程式圖示。
# 不建也可以，直接點外層的「童童醫師助手.cmd」就能用。捷徑記的是完整路徑，資料夾搬家後要重新執行一次。
#   powershell -ExecutionPolicy Bypass -File .\app\make-shortcut.ps1 [-Desktop]
param([switch]$Desktop)
$app = $PSScriptRoot               # app\
$root = Split-Path $app            # 程式資料夾外層（使用者看到的那層）
$ps = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$folders = @($root); if ($Desktop) { $folders += [Environment]::GetFolderPath('Desktop') }
$ws = New-Object -ComObject WScript.Shell
foreach ($f in $folders) {
    $t = Join-Path $f '童童醫師助手.lnk'
    $lnk = $ws.CreateShortcut($t)
    # conhost --headless：不開任何主控台視窗（Windows 11 的終端機會無視「隱藏視窗」）
    $lnk.TargetPath = "$env:SystemRoot\System32\conhost.exe"
    $lnk.Arguments = "--headless `"$ps`" -NoProfile -STA -ExecutionPolicy Bypass -File `"$app\童童醫師助手.ps1`""
    $lnk.WorkingDirectory = $app
    $lnk.IconLocation = Join-Path $app 'app.ico'
    $lnk.WindowStyle = 7
    $lnk.Save()
    Write-Host "已建立：$t"
    foreach ($old in '住醫小幫手', '出勤小幫手', '住醫小幫手（網頁版）') {   # 改名前的捷徑
        Remove-Item -LiteralPath (Join-Path $f "$old.lnk") -ErrorAction SilentlyContinue
    }
}
