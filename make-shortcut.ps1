#Requires -Version 5.1
# 在程式資料夾（和桌面，可選）建立「住醫小幫手」捷徑，指向這個資料夾目前的位置。
# 資料夾搬家後重新執行一次即可。
#   powershell -ExecutionPolicy Bypass -File .\make-shortcut.ps1 [-Desktop]
param([switch]$Desktop)
$root = $PSScriptRoot
$ps = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
# 只建一個「住醫小幫手」捷徑：住醫小幫手.ps1 預設開網頁版（桌面版先隱藏，要用時加 -Desktop）
$apps = @(, @('住醫小幫手', '住醫小幫手.ps1'))
$folders = @($root); if ($Desktop) { $folders += [Environment]::GetFolderPath('Desktop') }
$ws = New-Object -ComObject WScript.Shell
foreach ($f in $folders) {
    foreach ($a in $apps) {
        $t = Join-Path $f "$($a[0]).lnk"
        $lnk = $ws.CreateShortcut($t)
        # conhost --headless：不開任何主控台視窗（Windows 11 的終端機會無視「隱藏視窗」）
        $lnk.TargetPath = "$env:SystemRoot\System32\conhost.exe"
        $lnk.Arguments = "--headless `"$ps`" -NoProfile -STA -ExecutionPolicy Bypass -File `"$root\$($a[1])`""
        $lnk.WorkingDirectory = $root
        $lnk.IconLocation = Join-Path $root 'app.ico'
        $lnk.WindowStyle = 7
        $lnk.Save()
        Write-Host "已建立：$t"
    }
    Remove-Item (Join-Path $f '住醫小幫手（網頁版）.lnk') -ErrorAction SilentlyContinue   # 前一版另外建的，現在同一個捷徑就是網頁版
}
