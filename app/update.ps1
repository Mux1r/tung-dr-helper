#Requires -Version 5.1
# 從 GitHub 抓最新版覆蓋整個程式資料夾（這支在 app\ 裡，蓋的是外層；做法比照 tungwifi 的 update.ps1）。
# 只蓋程式檔：app\update\（版本、備份、紀錄）、.git\、捷徑不碰。新版裡只要有一支腳本語法錯誤就整批不更新。
#
# 用法：
#   update.ps1              檢查一次，有新版就裝（給每天的排程跑）
#   update.ps1 -Apply       立即更新到最新版（「關於與更新」頁的按鈕）
#   update.ps1 -Rollback    退回更新前的版本，並跳過這一版
#   update.ps1 -Install     註冊每天 09:00 自動更新的排程（電腦沒醒就醒來補跑）
#   update.ps1 -Uninstall   移除自動更新排程
param([switch]$Install, [switch]$Uninstall, [switch]$Apply, [switch]$Rollback)

$Repo     = 'Mux1r/tung-dr-helper'
$Branch   = 'main'
$TaskName = 'tung-helper-AutoUpdate'   # 改名前就有的排程，沿用舊名才不會變兩個
$Dir      = $PSScriptRoot              # app\
$Root     = Split-Path $Dir            # 程式資料夾外層（GitHub 上 repo 的最上層）
$HospProxy = 'http://proxy.sltung.com.tw:3128'

if ($Install) {
    $updVbs = Join-Path $Dir 'update-launch.vbs'
    if (Test-Path $updVbs) {
        $action = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument "`"$updVbs`"" -WorkingDirectory $Dir
    } else {
        $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" `
            -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -NonInteractive -File `"$PSCommandPath`""
    }
    $tLogon = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $tLogon.Delay = 'PT45S'
    $tRepeat = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(2) -RepetitionInterval (New-TimeSpan -Minutes 30)
    Register-ScheduledTask -TaskName $TaskName -Force -ErrorAction Stop `
        -Trigger @($tLogon, $tRepeat) `
        -Principal (New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited) `
        -Settings (New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries `
                        -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -MultipleInstances IgnoreNew) `
        -Description '童童醫師助手背景靜默自動更新（登入自檢 + 每 30 分鐘檢查 GitHub）' `
        -Action $action | Out-Null
    Write-Host "已註冊 $TaskName（登入時 + 每 30 分鐘背景靜默檢查更新）。" -ForegroundColor Green
    return
}
if ($Uninstall) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host "已移除 $TaskName。"
    return
}

# 版本、備份、紀錄放 update\（不是個人資料，也不進 GitHub）
$UpdDir      = Join-Path $Dir 'update'
New-Item -ItemType Directory -Force $UpdDir | Out-Null
$LogFile     = Join-Path $UpdDir 'update.log'
$VersionFile = Join-Path $UpdDir 'version.txt'        # 第一行 sha，第二行「日期 說明」給畫面顯示
$SkipFile    = Join-Path $UpdDir 'skip.txt'           # 退回過的版本，不再自動裝回來
$BackupDir   = Join-Path $UpdDir 'backup'             # 只留更新前那一版
$BackupVer   = Join-Path $UpdDir 'backup-version.txt'
function Log([string]$Msg) { try { Add-Content $LogFile "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $Msg" -Encoding UTF8 } catch {}; Write-Host $Msg }

function Get-LocalSha { if (Test-Path $VersionFile) { "$(Get-Content $VersionFile -TotalCount 1)".Trim() } else { '' } }

# 程式檔清單（路徑相對於外層）：除了 app\update\、.git\、捷徑、紀錄以外的檔案。
function Get-ProgramFiles([string]$Base) {
    Get-ChildItem $Base -Recurse -File -Force | Where-Object {
        $rel = $_.FullName.Substring($Base.Length + 1)
        $rel -notlike 'app\update\*' -and $rel -notlike 'update\*' -and $rel -notlike '.git\*' -and $rel -notlike 'data\*' -and $rel -notlike 'app\data\*' -and
        $_.Extension -notin '.log', '.lnk', '.csv'
    }
}
function Copy-Program([string]$From, [string]$To) {
    foreach ($f in (Get-ProgramFiles $From)) {
        $dest = Join-Path $To $f.FullName.Substring($From.Length + 1)
        New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
        Copy-Item $f.FullName $dest -Force
    }
}

# 值班加班申請、入院記錄貼上正在跑就別換檔：換到一半的腳本可能出錯
function Test-TaskBusy {
    [bool](Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match 'tasks\\(overtime|admission|surgery)\.ps1' })
}
function Wait-TaskIdle {
    for ($i = 0; $i -lt 20 -and (Test-TaskBusy); $i++) { Start-Sleep -Seconds 30 }   # 最多等 10 分鐘
    -not (Test-TaskBusy)
}

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# ── 退回上一版 ─────────────────────────────────────────────
if ($Rollback) {
    $bakSha = if ((Test-Path $BackupVer) -and (Test-Path $BackupDir)) { "$(Get-Content $BackupVer -TotalCount 1)".Trim() } else { '' }
    if (-not $bakSha) { Log '無可還原的版本（尚未更新過，或已還原）'; return }
    if (-not (Test-Path (Join-Path $BackupDir 'app'))) { Log '上一版是改名、搬家前的舊結構，不能直接還原；需要舊版請到 GitHub 下載'; return }
    if (-not (Wait-TaskIdle)) { Log '值班加班申請進行中，本次未還原'; return }
    $badSha = Get-LocalSha
    try {
        Copy-Program $BackupDir $Root
        Copy-Item $BackupVer $VersionFile -Force
        Set-Content $SkipFile $badSha   # 自動更新別又把這版裝回來
        Remove-Item $BackupDir, $BackupVer -Recurse -Force   # 退過就沒有「上一版」了，避免連按兩次來回跳
        Log "退回到 $($bakSha.Substring(0, 7))，跳過 $($badSha.Substring(0, [Math]::Min(7, $badSha.Length)))"
    } catch { Log "退版失敗：$($_.Exception.Message)" }
    return
}

# ── 檢查／更新 ─────────────────────────────────────────────
function Invoke-GhRest([string]$Uri) {
    try { return (Invoke-RestMethod $Uri -TimeoutSec 20) } catch {}
    return (Invoke-RestMethod $Uri -Proxy $HospProxy -TimeoutSec 25)
}
function Invoke-GhDownload([string]$Uri, [string]$OutFile) {
    try { Invoke-WebRequest $Uri -OutFile $OutFile -UseBasicParsing -TimeoutSec 90; return } catch {}
    Invoke-WebRequest $Uri -OutFile $OutFile -Proxy $HospProxy -UseBasicParsing -TimeoutSec 120
}
function Restart-TraySilent {
    $trayVbs = Join-Path $Dir 'tray-launch.vbs'
    if (-not (Test-Path $trayVbs)) { return }
    $allPs = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessId -ne $PID -and $_.Name -match 'powershell'
    })
    $mainRunning = @($allPs | Where-Object { $_.CommandLine -match '童童醫師助手' })
    if ($mainRunning.Count -eq 0) { return }   # 原本沒開在常駐就不主動啟動
    $bridgeRunning = @($allPs | Where-Object { $_.CommandLine -match 'Start-EmbeddedBridge\.ps1' })
    foreach ($p in @($mainRunning + $bridgeRunning)) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 600
    Start-Process -FilePath 'wscript.exe' -ArgumentList "`"$trayVbs`" -TrayOnly" -WindowStyle Hidden
}

# 若為 git 儲存庫（開發機／git clone 電腦）：直接走 git pull --ff-only 保持 git 狀態同步
$gitDir = Join-Path $Root '.git'
$gitExe = Get-Command git -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -First 1
if (-not $gitExe) {
    foreach ($cand in @("$env:ProgramFiles\Git\cmd\git.exe", "${env:ProgramFiles(x86)}\Git\cmd\git.exe", "$env:LOCALAPPDATA\Programs\Git\cmd\git.exe")) {
        if (Test-Path $cand) { $gitExe = $cand; break }
    }
}
if ((Test-Path $gitDir) -and $gitExe -and -not $Rollback) {
    $prevEap = $ErrorActionPreference
    try {
        Push-Location $Root
        $ErrorActionPreference = 'Continue'
        $fetched = $false
        $null = & $gitExe -c "http.proxy=$HospProxy" -c "https.proxy=$HospProxy" fetch origin $Branch --quiet 2>&1
        if ($LASTEXITCODE -eq 0) { $fetched = $true }
        if (-not $fetched) {
            $null = & $gitExe fetch origin $Branch --quiet 2>&1
            if ($LASTEXITCODE -eq 0) { $fetched = $true }
        }
        if ($fetched) {
            $headSha = (& $gitExe rev-parse HEAD 2>$null | Out-String).Trim()
            $remSha  = (& $gitExe rev-parse "origin/$Branch" 2>$null | Out-String).Trim()
            if ($remSha -and $headSha -eq $remSha) {
                $curVerSha = Get-LocalSha
                if ($curVerSha -ne $headSha) {
                    $msg = (& $gitExe log -1 --format=%s 2>$null | Out-String).Trim()
                    $now = Get-Date
                    $rocDate = '{0}-{1:D2}-{2:D2}' -f ($now.Year - 1911), $now.Month, $now.Day
                    [IO.File]::WriteAllText($VersionFile, "$headSha`r`n$rocDate $msg", (New-Object Text.UTF8Encoding $false))
                }
                if ($Apply) { Log '目前已是最新版本' }
                Pop-Location; $ErrorActionPreference = $prevEap; return
            }
            $dirty = (& $gitExe status --porcelain -uno 2>$null | Out-String).Trim()
            if ($dirty) {
                Log "偵測到遠端新版 ($($remSha.Substring(0,7)))，但本機 git 有未提交修改，略過自動更新。"
                Pop-Location; $ErrorActionPreference = $prevEap; return
            }
            if (-not (Wait-TaskIdle)) { Log '背景任務進行中，這次不更新'; Pop-Location; $ErrorActionPreference = $prevEap; return }
            $null = & $gitExe merge --ff-only "origin/$Branch" 2>&1
            $merged = ($LASTEXITCODE -eq 0)
            if (-not $merged) {
                # 遠端歷史改寫過：目前版本若曾是 origin 發布的版本（沒有本機自己的 commit），直接銜接新歷史
                $fork = (& $gitExe merge-base --fork-point "origin/$Branch" HEAD 2>$null | Out-String).Trim()
                if ($fork -and $fork -eq $headSha) {
                    $null = & $gitExe reset --hard "origin/$Branch" 2>&1
                    $merged = ($LASTEXITCODE -eq 0)
                    if ($merged) { Log '遠端歷史已改寫，已銜接新歷史' }
                } else {
                    Log '遠端歷史已改寫，但本機有自己的 commit，略過自動更新，請手動處理'
                    Pop-Location; $ErrorActionPreference = $prevEap; return
                }
            }
            if ($merged) {
                $newSha = (& $gitExe rev-parse HEAD 2>$null | Out-String).Trim()
                $msg = (& $gitExe log -1 --format=%s 2>$null | Out-String).Trim()
                $now = Get-Date
                $rocDate = '{0}-{1:D2}-{2:D2}' -f ($now.Year - 1911), $now.Month, $now.Day
                [IO.File]::WriteAllText($VersionFile, "$newSha`r`n$rocDate $msg", (New-Object Text.UTF8Encoding $false))
                Remove-Item $SkipFile -ErrorAction SilentlyContinue
                Log "已透過 git 更新到 $($newSha.Substring(0, 7))：$msg"
                if (-not $Apply) { Restart-TraySilent }
                Pop-Location; $ErrorActionPreference = $prevEap; return
            }
        }
        Pop-Location
    } catch { try { Pop-Location } catch {} }
    finally { $ErrorActionPreference = $prevEap }
}

$tmp = Join-Path $env:TEMP "tung-dr-helper-update-$PID"
try {
    $commit = Invoke-GhRest "https://api.github.com/repos/$Repo/commits/$Branch"
    $sha    = $commit.sha
    $local  = Get-LocalSha
    if ($sha -eq $local) { if ($Apply) { Log '目前已是最新版本' }; return }
    $skipped = (Test-Path $SkipFile) -and ("$(Get-Content $SkipFile -TotalCount 1)".Trim() -eq $sha)
    if ($skipped -and -not $Apply) { return }   # 退回過的版本，手動按「立即更新」才裝

    if (-not (Wait-TaskIdle)) { Log '值班加班申請進行中，這次不更新'; return }

    New-Item -ItemType Directory -Force $tmp | Out-Null
    Invoke-GhDownload "https://codeload.github.com/$Repo/zip/$sha" "$tmp\src.zip"
    Expand-Archive "$tmp\src.zip" "$tmp\src" -Force
    $src = (Get-ChildItem "$tmp\src" -Directory | Select-Object -First 1).FullName   # zip 裡多包一層 tung-dr-helper-<sha>

    # 新版每支腳本都要能解析，有一支壞就整批不更新
    $broken = Get-ChildItem $src -Recurse -Filter *.ps1 | Where-Object {
        $err = $null
        [void][Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$null, [ref]$err)
        $err
    }
    if ($broken) { throw "新版本語法錯誤（$($broken.Name -join ', ')）" }

    # 先備份目前這版，壞了可以「還原上一版」
    if ($local) {
        Remove-Item $BackupDir -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Force $BackupDir | Out-Null
        Copy-Program $Root $BackupDir
        Copy-Item $VersionFile $BackupVer -Force
    }
    Copy-Program $src $Root
    $msg = ($commit.commit.message -split "`n")[0]
    Set-Content $VersionFile @($sha, "$(Get-Date -Format 'yyyy-MM-dd') $msg") -Encoding UTF8
    Remove-Item $SkipFile -ErrorAction SilentlyContinue
    Log "更新到 $($sha.Substring(0, 7))：$msg"
    # 已經存在的捷徑換成新圖示（只改現有的）；改名、搬家的收尾交給啟動時的 lib\migrate-layout.ps1
    if (Test-Path "$Dir\app.ico") {
        try {
            $ws = New-Object -ComObject WScript.Shell
            foreach ($lnk in "$Root\童童醫師助手.lnk", (Join-Path ([Environment]::GetFolderPath('Desktop')) '童童醫師助手.lnk')) {
                if (Test-Path -LiteralPath $lnk) { $sc = $ws.CreateShortcut($lnk); $sc.IconLocation = "$Dir\app.ico,0"; $sc.Save() }
            }
        } catch {}
    }
    if (-not $Apply) { Restart-TraySilent }
} catch {
    Log "更新失敗：$($_.Exception.Message)"
} finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
