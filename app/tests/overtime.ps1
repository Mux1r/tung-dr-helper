# 值班加班：試算、送出、月底值班。出勤系統和 HIS Bridge 都是假的，不會碰真的程式
. (Join-Path $PSScriptRoot '_common.ps1')
$R = New-TestDir 'overtime'
foreach ($d in 'lib', 'tasks') { New-Item -ItemType Directory -Force (Join-Path $R $d) | Out-Null }
Copy-Item (Join-Path $App 'tasks\overtime.ps1') "$R\tasks"; Copy-Item (Join-Path $App 'lib\shift-rules.ps1') "$R\lib"
# 假的出勤系統：存檔訊息照 $env:OT_MSGS 依序給（LATE: 開頭的晚一點才出現）；只有判斷存檔結果用真的程式
[IO.File]::WriteAllText("$R\lib\ofcmb.ps1", ((Get-FileFunctions (Join-Path $App 'lib\ofcmb.ps1') 'Get-OtSaveResult') + @'

Add-Type 'using System;public static class OfcW32{public static void Combo(IntPtr h,int i){}public static string Text(IntPtr h){return "\u503c\u73ed";}public static void SetText(IntPtr h,string s){}}'
$script:Msgs = New-Object Collections.Queue; "$env:OT_MSGS".Split('|') | ForEach-Object { $script:Msgs.Enqueue($_) }
$script:F = @{}; $script:Late = ''
function Connect-Ofcmb {}
function Open-OfcMenu { 1 }
function Close-OfcDialogs { $m = $script:Late; $script:Late = ''; $m }
function Get-OfcDialogs { if ($script:Late) { 1 } }
function Get-OtControls { $o = @{ H = [IntPtr]::Zero; X = 0; Y = 0 }; [pscustomobject]@{ Kind = $o; Reason = $o; Start = 's'; End = @{ X = 0; Y = 0; K = 'e' }; Date = 'd'; Hours = $null } }
function Invoke-OtBar {}
function Set-OfcFront {}
function Invoke-OfcClick {}
function Send-OfcKeys {}
function Set-OtTime($c, $t) { if ($c -is [string]) { $script:F.s = $t } else { $script:F.e = $t } }
function Set-OtDate($c, $d) { $script:F.d = $d }
function Read-OtFields { @{ 日期 = (Format-Roc $F.d); 起 = $F.s.Insert(2, ':'); 迄 = $F.e.Insert(2, ':'); 類別 = '1:x'; 理由 = '值班'; 時數 = '6' } }
function Wait-OfcSaveMessage { $m = [string]$script:Msgs.Dequeue(); if ($m.StartsWith('LATE:')) { $script:Late = $m.Substring(5); '' } else { $m } }
function Show-OtCurrentPeriod { $true }
function Read-OfcSchedule { throw '測試：不應該讀真的出勤系統' }
'@), (New-Object Text.UTF8Encoding $true))

# 12 月：5 日值班（6 日中午下班）、31 日也是全天班，要看隔年 1 月 1 日才知道有沒有值班
$rows = 1..31 | ForEach-Object { @{ D = "2026-12-$($_.ToString('00'))"; C = $(if ($_ -in 5, 31) { '9076' } elseif ($_ -eq 6) { '908' } else { '901' }) } }
$sched = "$R\schedule.json"; [IO.File]::WriteAllText($sched, (@{ Year = 2026; Month = 12; Rows = $rows } | ConvertTo-Json -Compress -Depth 4))
function Invoke-Ot([string]$Name, [hashtable]$P, [string]$Emp = '99999', [string]$Ctl = 'run', [string]$Settings = '') {
    $w = "$R\w-$Name"; New-Item -ItemType Directory -Force $w | Out-Null
    [IO.File]::WriteAllText("$w\control.txt", $Ctl)
    if (-not $Settings) { $Settings = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("{`"EmpNo`":`"$Emp`"}")) }
    $null = & "$R\tasks\overtime.ps1" -WorkDir $w -SettingsB64 $Settings @P 6>$null
    , [IO.File]::ReadAllLines("$w\run.log")
}
function Get-Plan($Lines) { , @(($Lines | Where-Object { $_ -like 'PLAN*' }).Substring(5) | ConvertFrom-Json | ForEach-Object { $_ }) }
function Show($Lines) { $Lines -join "`n" }

$file = @{ Action = 'Preview'; ScheduleFile = $sched; Year = 2026; Month = 12; BridgeUrls = @() }
$l = Invoke-Ot 'preview' $file; $p = Get-Plan $l
Check '月底值班列為需手動申請' ($p.Count -eq 4 -and @($p | Where-Object { $_.Manual }).Count -eq 2 -and @($l -match "^ITEM`t[23]`tmanual").Count -eq 2) (Show $l)
$l = Invoke-Ot 'month' ($file + @{} | ForEach-Object { $_.Month = 11; $_ })
Check '選的月份跟班表不同就停' (($l -match "STATE`terror") -and ($l -match '沒有繼續') -and -not ($l -match '^PLAN')) (Show $l)
$apply = @{ Action = 'Apply'; ScheduleFile = $sched; Year = 2026; Month = 12; BridgeUrls = @() }
$l = Invoke-Ot 'stop' $apply -Ctl 'stop'
Check '啟動途中按的停止有效' ($l[-1] -eq "STATE`tstopped" -and -not ($l -match '^PLAN')) (Show $l)
$env:OT_MSGS = '存檔成功|存檔不成功'; $l = Invoke-Ot 'apply' $apply
Check '成功和失敗分開算' (($l -match "^ITEM`t0`tok") -and ($l -match "^ITEM`t1`tfail") -and ($l -match '送出 1 筆，待核對 0 筆，失敗 1 筆')) (Show $l)
$env:OT_MSGS = 'LATE:存檔成功|'; $l = Invoke-Ot 'late' $apply
Check '晚到的訊息算在原本那一筆' (($l -match "^ITEM`t0`tcheck") -and ($l -match "^ITEM`t0`tok") -and ($l -match "^ITEM`t1`tcheck") -and ($l -match '送出 1 筆，待核對 1 筆，失敗 0 筆')) (Show $l)
$l = Invoke-Ot 'settings' $file -Settings ([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('{壞掉')))
Check '設定讀不到會留紀錄' ($l -match '讀不到加班設定') (Show $l)

# 假的 HIS Bridge：員編 1xxxx 正常、2xxxx 查 1 月會出錯、3xxxx 的 1 月還沒排
$probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
$job = Start-Job -ArgumentList $port, $rows -ScriptBlock {
    param($Port, $Rows)
    $h = New-Object Net.HttpListener; $h.Prefixes.Add("http://127.0.0.1:$Port/"); $h.Start()
    while ($true) {
        $c = $h.GetContext(); $path = $c.Request.Url.AbsolutePath; $q = $c.Request.QueryString; $o = '{"ok":true}'
        if ($path -like '*schedule') {
            $r = if ($q['month'] -eq '12') { @($Rows | ForEach-Object { @{ date = $_.D; code = $_.C } }) }
                 elseif ($q['emp'] -like '1*') { @(@{ date = '2027-01-01'; code = '908' }, @{ date = '2027-01-02'; code = '901' }) } else { @() }
            if ($q['month'] -eq '1' -and $q['emp'] -like '2*') { $c.Response.StatusCode = 500 }
            $o = @{ ok = $true; year = [int]$q['year']; month = [int]$q['month']; rocYear = [int]$q['year'] - 1911; elapsedMs = 1; rows = $r } | ConvertTo-Json -Compress -Depth 4
        }
        $b = [Text.Encoding]::UTF8.GetBytes($o); $c.Response.OutputStream.Write($b, 0, $b.Length); $c.Response.Close()
        if ($path -eq '/quit') { $h.Close(); return }
    }
}
$base = "http://127.0.0.1:$port"
$get = { param($p) $w = New-Object Net.WebClient; $w.Proxy = $null; $w.DownloadString("$base/$p") }
for ($i = 0; $i -lt 60; $i++) { try { $null = & $get 'x'; break } catch { Start-Sleep -Milliseconds 250 } }
$query = @{ Action = 'Preview'; Year = 2026; Month = 12; BridgeUrls = @($base) }
$l = Invoke-Ot 'bridge' $query '11111'; $p = Get-Plan $l
Check '查得到 1 月 1 日就不用手動' ($p.Count -eq 4 -and -not ($p | Where-Object { $_.Manual }) -and ($l -match '共 31 天')) (Show $l)
$l = Invoke-Ot 'bridge-error' $query '22222'; $p = Get-Plan $l
Check '查 1 月失敗會留紀錄，並列為手動' (@($p | Where-Object { $_.Manual }).Count -eq 2 -and ($l -match '查 2027-01-01 的班別失敗')) (Show $l)
$l = Invoke-Ot 'bridge-empty' $query '33333'
Check '1 月還沒排會說明' ($l -match '還查不到 2027-01-01 的班別') (Show $l)
$null = & $get 'quit'; $null = Wait-Job $job -Timeout 5; Remove-Job $job -Force
Remove-Item $R -Recurse -Force
Complete-Test
