#Requires -Version 5.1
<#
  舊版搬家（2026-11 改名「童童醫師助手」、程式搬進 app\）。每次啟動都會呼叫，沒事要做就直接結束。
  舊版的「更新」會把新版整包蓋到舊資料夾，外層就會同時有新的 app\ 和舊的 modules\、lib\…，這裡負責收尾：
    1. 版本紀錄 update\ 搬進 app\update\（更新功能才知道目前是哪一版）
    2. 外層 defaults\ 裡自己改過的預設內容搬進 app\defaults\
    3. 舊名稱的捷徑（住醫小幫手、出勤小幫手）換成「童童醫師助手」
    4. 自動更新排程改指到 app\update.ps1
    5. 刪掉外層的舊程式檔（只刪下面列出的名稱，其他東西不碰）
#>
function Update-Layout([string]$AppDir) {
    $root = Split-Path $AppDir
    if (-not (Test-Path -LiteralPath (Join-Path $root '童童醫師助手.cmd'))) { return }   # 不是新結構就不動
    if (Test-Path -LiteralPath (Join-Path $root '.git')) { return }   # 開發用的 git 資料夾不動（外層的舊入口要留在 repo 裡給舊版接手）
    $log = @()

    $oldUpd = Join-Path $root 'update'; $newUpd = Join-Path $AppDir 'update'
    if ((Test-Path $oldUpd) -and -not (Test-Path $newUpd)) { Move-Item $oldUpd $newUpd; $log += '版本紀錄搬進 app\update' }

    $oldDef = Join-Path $root 'defaults'
    if (Test-Path $oldDef) {
        foreach ($f in Get-ChildItem $oldDef -File) {
            $to = Join-Path $AppDir "defaults\$($f.Name)"
            if (-not (Test-Path $to) -or ([IO.File]::ReadAllText($f.FullName) -ne [IO.File]::ReadAllText($to))) { Copy-Item $f.FullName $to -Force; $log += "保留改過的預設內容 $($f.Name)" }
        }
    }

    $desk = [Environment]::GetFolderPath('Desktop')
    $oldNames = '住醫小幫手', '出勤小幫手', '住醫小幫手（網頁版）'
    $inRoot = @($oldNames | Where-Object { Test-Path -LiteralPath (Join-Path $root "$_.lnk") }).Count
    $onDesk = @($oldNames | Where-Object { Test-Path -LiteralPath (Join-Path $desk "$_.lnk") }).Count
    if ($inRoot -or $onDesk) {
        $mk = Join-Path $AppDir 'make-shortcut.ps1'   # 會建新捷徑並刪掉舊名稱的
        if ($onDesk) { & $mk -Desktop | Out-Null } else { & $mk | Out-Null }
        $log += '捷徑改名為「童童醫師助手」'
    }

    $task = Get-ScheduledTask -TaskName 'tung-helper-AutoUpdate' -ErrorAction SilentlyContinue   # 排程沿用舊名，免得重複
    if ($task -and ($task.Actions.Arguments -notlike '*\app\update-launch.vbs*')) {
        & (Join-Path $AppDir 'update.ps1') -Install | Out-Null; $log += '自動更新排程已升級為 30 分鐘背景靜默更新'
    }

    $legacy = 'modules', 'lib', 'ui', 'tasks', 'web', 'cdp', 'defaults', 'app.ico', 'make-shortcut.ps1', 'update.ps1',
              '出勤小幫手.ps1', '住醫小幫手.cmd', '住醫小幫手（網頁版）.cmd', '住醫小幫手.ps1'   # 最後一個是外層的舊入口（轉接用）
    foreach ($n in $legacy) {
        $p = Join-Path $root $n
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue; $log += "刪掉外層的舊檔 $n" }
    }

    if ($log) {
        New-Item -ItemType Directory -Force $newUpd | Out-Null
        $line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] 整理成新的資料夾結構：$($log -join '；')"
        try { Add-Content (Join-Path $newUpd 'update.log') $line -Encoding UTF8 } catch {}
    }
}
