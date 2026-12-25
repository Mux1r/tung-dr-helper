# 更新程式：壓縮檔更新、退回上一版、git 更新、保留自己改過的檔、什麼時候要延後。
# 不連網路：GitHub 用本機資料夾代替；也不會重新啟動真的小幫手
. (Join-Path $PSScriptRoot '_common.ps1')
$Z = New-TestDir 'update'; New-Item -ItemType Directory -Force "$Z\tmp" | Out-Null
$env:TEMP = $env:TMP = "$Z\tmp"   # 找不到真的小幫手的 active.json，就不會去問它
$src = [IO.File]::ReadAllText((Join-Path $App 'update.ps1'))
# 換掉會連網路、會動到真的小幫手的函式
$stub = @{
    'Invoke-GhRest' = 'function Invoke-GhRest($Uri) { [pscustomobject]@{ sha = $env:T_SHA; commit = [pscustomobject]@{ message = "msg" } } }'
    'Invoke-GhDownload' = 'function Invoke-GhDownload([string]$Uri, [string]$OutFile) {
        if ($Uri -match "codeload") { Copy-Item "$env:T_Z\new.zip" $OutFile; return }
        $n = [Uri]::UnescapeDataString(($Uri -split "/")[-1]); Copy-Item (Get-ChildItem "$env:T_Z\orig" -Recurse -File | Where-Object { $_.Name -eq $n } | Select-Object -First 1).FullName $OutFile }'
    'Invoke-Helper' = 'function Invoke-Helper($Method, $Path) { if ($env:T_HELPER) { $env:T_HELPER | ConvertFrom-Json } }'
    'Test-HelperRunning' = 'function Test-HelperRunning { [bool]$env:T_RUNNING }'
    'Start-HelperTray' = 'function Start-HelperTray { Log "RECOVER" }'
    'Restart-TraySilent' = 'function Restart-TraySilent { Log "RESTART" }; function Start-Sleep {}'
}
$ast = [Management.Automation.Language.Parser]::ParseInput($src, [ref]$null, [ref]$null); $done = 0
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) | Sort-Object { -$_.Extent.StartOffset }) {
    if ($stub[$f.Name]) { $src = $src.Remove($f.Extent.StartOffset, $f.Extent.EndOffset - $f.Extent.StartOffset).Insert($f.Extent.StartOffset, $stub[$f.Name]); $done++ }
}
if ($done -ne $stub.Count) { throw '更新程式的函式改名了，假的沒有換上去，先停下來' }

function New-Tree([string]$P, [string]$V, [string]$History) {
    New-Item -ItemType Directory -Force "$P\app\defaults", "$P\app\tools\ocr-copy", "$P\app\update" | Out-Null
    $files = @{ 'a.txt' = $V; 'defaults\個人歷史.txt' = $History; 'defaults\PE.txt' = "pe-$V"; 'tools\ocr-copy\config.ini' = "x=$V" }
    foreach ($k in $files.Keys) { [IO.File]::WriteAllText("$P\app\$k", $files[$k]) }
}
function Read-Text([string]$F) { if (Test-Path $F) { [IO.File]::ReadAllText($F).Trim() } else { '(沒有)' } }
# 舊版安裝，使用者改過個人歷史和 OCR 設定
function New-Install([string]$Name) {
    $p = "$Z\$Name"; New-Tree $p 'v1' 'MINE'; [IO.File]::WriteAllText("$p\app\tools\ocr-copy\config.ini", 'x=MINE')
    [IO.File]::WriteAllText("$p\app\update.ps1", $src, (New-Object Text.UTF8Encoding $true))
    [IO.File]::WriteAllText("$p\app\update\version.txt", ('1' * 40) + "`r`nold"); $p
}
function Invoke-Upd([string]$P) { $ErrorActionPreference = 'Continue'; & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$P\app\update.ps1" @args 2>&1 | Out-String }
New-Tree "$Z\orig" 'v1' 'factory1'; New-Tree "$Z\n\tdh-new" 'v2' 'factory2'; Compress-Archive "$Z\n\tdh-new" "$Z\new.zip" -Force
$env:T_Z = $Z; $env:T_SHA = '2' * 40; $env:T_HELPER = ''

$p = New-Install 'zip'; $o = Invoke-Upd $p
Check '壓縮檔更新' ((Read-Text "$p\app\a.txt") -eq 'v2') $o
Check '改過的個人歷史有保留' ((Read-Text "$p\app\data\defaults\個人歷史.txt") -eq 'MINE') $o
Check '沒改過的不用另外留' (-not (Test-Path "$p\app\data\defaults\PE.txt")) $o
Check 'OCR 設定有保留' ((Read-Text "$p\app\tools\ocr-copy\config.ini") -eq 'x=MINE') $o
Check '更新後重新啟動' ($o -match 'RESTART') $o
$o = Invoke-Upd $p -Rollback
Check '退回上一版，自己的檔案還在' ((Read-Text "$p\app\a.txt") -eq 'v1' -and (Read-Text "$p\app\data\defaults\個人歷史.txt") -eq 'MINE' -and (Read-Text "$p\app\tools\ocr-copy\config.ini") -eq 'x=MINE') $o
$p = New-Install 'window'; $env:T_HELPER = '{"busy":false,"window":true}'; $o = Invoke-Upd $p
Check '視窗開著先不更新' ((Read-Text "$p\app\a.txt") -eq 'v1' -and (Test-Path "$p\app\update\deferred.txt")) $o
Set-Content "$p\app\update\deferred.txt" @($env:T_SHA, (Get-Date).AddHours(-25).ToFileTime()); $o = Invoke-Upd $p
Check '延後超過 24 小時就更新' ((Read-Text "$p\app\a.txt") -eq 'v2') $o
$p = New-Install 'busy'; $env:T_HELPER = '{"busy":true,"window":false}'; $o = Invoke-Upd $p
Check '有工作在跑不更新' ((Read-Text "$p\app\a.txt") -eq 'v1' -and $o -match '這次不更新') $o

# 小幫手被意外關掉（例如登出 Windows 又取消）：記號檔還在就叫回來；自己按結束的（記號檔已刪）不叫
$mark = "$Z\tmp\童童醫師助手-active.json"
function Set-Mark([datetime]$At) { [IO.File]::WriteAllText($mark, '{"pid":0,"port":1,"token":"t"}'); (Get-Item $mark).LastWriteTime = $At }
$env:T_HELPER = ''; $p = New-Install 'recover'; [IO.File]::WriteAllText("$p\app\update\version.txt", $env:T_SHA)   # 已是最新版，只看會不會叫回來
Set-Mark (Get-Date); $o = Invoke-Upd $p
Check '意外關掉的會叫回來' ($o -match 'RECOVER') $o
$env:T_RUNNING = '1'; $o = Invoke-Upd $p; $env:T_RUNNING = ''
Check '還在執行就不重開' ($o -notmatch 'RECOVER') $o
$o = Invoke-Upd $p -Apply
Check '手動更新時不處理' ($o -notmatch 'RECOVER') $o
Set-Mark (Get-Date).AddYears(-1); $o = Invoke-Upd $p
Check '上次登入留下的記號不算' ($o -notmatch 'RECOVER') $o
Remove-Item $mark; $o = Invoke-Upd $p
Check '自己按結束的不叫回來' ($o -notmatch 'RECOVER') $o
Set-Mark (Get-Date); $p = New-Install 'recover-upd'; $o = Invoke-Upd $p; Remove-Item $mark
Check '叫回來之後照樣更新' ($o -match 'RECOVER' -and (Read-Text "$p\app\a.txt") -eq 'v2') $o

# git 安裝：遠端也是本機資料夾
$env:T_HELPER = ''
if (Get-Command git -ErrorAction SilentlyContinue) {
    $g = "$Z\git-src"; New-Tree $g 'v1' 'factory1'; [IO.File]::WriteAllText("$g\app\update.ps1", $src, (New-Object Text.UTF8Encoding $true))
    [IO.File]::WriteAllText("$g\.gitignore", "app/update/`napp/data/`n")
    function Git { $ErrorActionPreference = 'Continue'; $null = & git.exe -c user.name=test -c user.email=test@example.invalid -c core.autocrlf=false -c init.defaultBranch=main @args 2>&1; if ($LASTEXITCODE) { throw "git $args" } }
    Git -C $g init; Git -C $g checkout -B main; Git -C $g add -A; Git -C $g commit -m 'v1'
    $p = "$Z\git"; Git clone $g $p; New-Item -ItemType Directory -Force "$p\app\update" | Out-Null
    New-Tree $g 'v2' 'factory2'; Git -C $g add -A; [IO.File]::WriteAllText("$Z\msg.txt", '修正掛名分配 (v2)', $Utf8); Git -C $g commit -F "$Z\msg.txt"
    [IO.File]::WriteAllText("$p\app\defaults\個人歷史.txt", 'MINE'); [IO.File]::WriteAllText("$p\app\tools\ocr-copy\config.ini", 'x=MINE')
    $enc = [Console]::OutputEncoding; [Console]::OutputEncoding = [Text.Encoding]::GetEncoding(950)   # 排程執行時主控台是 Big5，不是 UTF-8
    $o = Invoke-Upd $p -Apply
    Check 'git 更新' ((Read-Text "$p\app\a.txt") -eq 'v2' -and $o -match '已透過 git 更新') $o
    $ver = "$p\app\update\version.txt"
    Check 'git：中文版本說明不是亂碼' ([IO.File]::ReadAllText($ver, $Utf8) -match '修正掛名分配 \(v2\)') ([IO.File]::ReadAllText($ver, $Utf8))
    [IO.File]::WriteAllText($ver, (([IO.File]::ReadAllLines($ver, $Utf8)[0]) + "`r`n115-01-02 ??亂掉??"), $Utf8); $null = Invoke-Upd $p; [Console]::OutputEncoding = $enc
    Check 'git：舊版留下的亂碼會補正，日期不變' ([IO.File]::ReadAllText($ver, $Utf8) -match '115-01-02 修正掛名分配 \(v2\)') ([IO.File]::ReadAllText($ver, $Utf8))
    Check 'git：改過的個人歷史有保留' ((Read-Text "$p\app\data\defaults\個人歷史.txt") -eq 'MINE' -and (Read-Text "$p\app\defaults\個人歷史.txt") -eq 'factory2') $o
    Check 'git：OCR 設定有保留' ((Read-Text "$p\app\tools\ocr-copy\config.ini") -eq 'x=MINE') $o
}
Remove-Item $Z -Recurse -Force -ErrorAction SilentlyContinue
Complete-Test
