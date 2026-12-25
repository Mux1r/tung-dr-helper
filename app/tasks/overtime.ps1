#Requires -Version 5.1
<#
  背景工作：讀班表、找值班日、填「加班申請」並存檔
  由童童醫師助手呼叫；也可以單獨執行：
    powershell -STA -ExecutionPolicy Bypass -File tasks\overtime.ps1 -Action Schedule
    powershell -STA -ExecutionPolicy Bypass -File tasks\overtime.ps1 -Action Preview
    powershell -STA -ExecutionPolicy Bypass -File tasks\overtime.ps1 -Action Apply

  程式資料夾裡不寫任何檔案（多人共用）：班表只回報給童童醫師助手，由使用者按「匯出」才存到「下載」資料夾。
  進度寫到 <WorkDir>\run.log（暫存資料夾，童童醫師助手關閉時刪掉），一行一筆「TYPE<TAB>內容」：
    LOG 訊息 / STATE running|paused|done|stopped|error / SCHEDULE 班表 json / PLAN json / ITEM 序號<TAB>狀態<TAB>說明
  控制檔 <WorkDir>\control.txt：run / pause / stop（讀班表時每天檢查、申請時每筆之間檢查，不會停在一筆的中間）
#>
param(
    [ValidateSet('Schedule', 'Preview', 'Apply')][string]$Action = 'Preview',
    [string]$WorkDir = (Join-Path $env:TEMP '童童醫師助手-手動'),
    [string]$SettingsB64 = '',   # 設定（JSON 再 Base64），由童童醫師助手傳入；沒給就用預設
    [string]$ScheduleFile = '',  # 已讀過的班表（{Year,Month,Rows:[{D,C}]}）；有給就不再讀出勤系統的班表
    [int]$Year = 0,
    [int]$Month = 0,
    [string[]]$BridgeUrls = @('http://127.0.0.1:8080', 'https://wpb005.tail54a813.ts.net', 'https://wpb128.tail54a813.ts.net', 'https://wpb265.tail54a813.ts.net', 'https://wpi018.tail54a813.ts.net'),
    [switch]$NoSave   # 測試用：填好第一筆就停，不存檔
)
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot
. (Join-Path $Root 'lib\shift-rules.ps1')
. (Join-Path $Root 'lib\ofcmb.ps1')
if (-not (Test-Path $WorkDir)) { New-Item -ItemType Directory -Force $WorkDir | Out-Null }
$RunLog = Join-Path $WorkDir 'run.log'
$Control = Join-Path $WorkDir 'control.txt'
$Utf8 = New-Object Text.UTF8Encoding $false

function Emit([string]$Type, [string]$Payload) {
    $line = "$Type`t$Payload"
    for ($i = 0; $i -lt 5; $i++) { try { [IO.File]::AppendAllText($RunLog, "$line`r`n", $Utf8); break } catch { Start-Sleep -Milliseconds 50 } }
    Write-Host $line
}
function Log([string]$Msg) { Emit 'LOG' ('{0:HH:mm:ss}  {1}' -f [DateTime]::Now, $Msg) }
function Get-Control { try { ([IO.File]::ReadAllText($Control)).Trim() } catch { 'run' } }

# ---------- 設定 ----------
$Settings = [ordered]@{ KindIndex = 0; KindPrefix = '1:'; Reason = '值班'; EmpNo = ''   # 空白＝不知道是誰，改讀出勤系統畫面上（登入者自己）的班表
                        DayStart = '1730'; DayEnd = '2400'; NextStart = '0000'; NextEnd = '0800' }
if ($SettingsB64) {
    try {
        $j = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($SettingsB64)) | ConvertFrom-Json
        foreach ($k in @($Settings.Keys)) { if ($null -ne $j.$k -and "$($j.$k)" -ne '') { $Settings[$k] = $j.$k } }
    } catch { Log "讀不到加班設定，改用預設值：$($_.Exception.Message)" }
}
function Hm([string]$T) { $T.Substring(0, 2) + ':' + $T.Substring(2, 2) }

try {
    # 控制檔由童童醫師助手在啟動前重設；這裡再寫一次會蓋掉啟動途中按的「停止」。單獨執行（沒有設定參數）才自己重設
    if (-not $SettingsB64) { [IO.File]::WriteAllText($Control, 'run') }
    Emit 'STATE' 'running'
    $ofcConnected = $false
    $wantYm = if ($Year -ge 2000 -and $Year -le 2100 -and $Month -ge 1 -and $Month -le 12) { $Year * 100 + $Month } else { 0 }
    if ((Get-Control) -eq 'stop') { Log '已停止'; Emit 'STATE' 'stopped'; return }

    # 向 HIS Bridge 查某個月的班表，查不到回傳 $null
    function Get-BridgeSchedule([string]$Base, [string]$Emp, [int]$Y, [int]$M) {
        $req = [Net.HttpWebRequest]::Create("$Base/api/ofc/schedule?emp=$Emp&year=$Y&month=$M")
        $req.Proxy = $null; $req.Timeout = 15000; $req.ReadWriteTimeout = 15000
        $resp = $req.GetResponse()
        $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
        try { $j = $sr.ReadToEnd() | ConvertFrom-Json } finally { $sr.Close(); $resp.Close() }
        if ($j -and $j.ok -and $j.rows -and @($j.rows).Count -gt 0) { $j } else { $null }
    }

    # ---------- 1. 讀班表（優先走 HIS Bridge DCOM 直查，免開出勤系統、免搶滑鼠） ----------
    if ($ScheduleFile -and (Test-Path $ScheduleFile)) {
        $o = [IO.File]::ReadAllText($ScheduleFile, $Utf8) | ConvertFrom-Json
        $s = @{ Year = [int]$o.Year; Month = [int]$o.Month; RocYear = [int]$o.Year - 1911
                Rows = @($o.Rows | ForEach-Object { [pscustomobject]@{ Date = [DateTime]::ParseExact($_.D, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture); Code = [string]$_.C } } | Sort-Object Date) }
        Log ("使用剛才讀取的班表 {0}/{1:D2}" -f $s.RocYear, $s.Month)
    } else {
        $s = $null
        $empNo = ([string]$Settings.EmpNo).Trim()
        if ($empNo -match '^\d+$' -and $BridgeUrls -and $BridgeUrls.Count -gt 0) {
            $qYear  = if ($Year -ge 2000 -and $Year -le 2100) { $Year } else { [DateTime]::Today.Year }
            $qMonth = if ($Month -ge 1 -and $Month -le 12)    { $Month } else { [DateTime]::Today.Month }
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            foreach ($bUrl in $BridgeUrls) {
                if (-not $bUrl) { continue }
                $base = $bUrl.TrimEnd('/')
                try {
                    $ping = [Net.HttpWebRequest]::Create("$base/api/auth")
                    $ping.Proxy = $null; $ping.Timeout = 2000; $ping.ReadWriteTimeout = 2000
                    $pr = $ping.GetResponse(); $pr.Close()
                } catch { continue }
                try {
                    Log "透過 HIS Bridge DCOM 直查班表（員編 $empNo，$($qYear - 1911)/$($qMonth.ToString('00'))）…"
                    $j = Get-BridgeSchedule $base $empNo $qYear $qMonth
                    if ($j) {
                        $s = @{
                            Year    = [int]$j.year
                            Month   = [int]$j.month
                            RocYear = [int]$j.rocYear
                            Rows    = @($j.rows | ForEach-Object { [pscustomobject]@{ Date = [DateTime]::ParseExact($_.date, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture); Code = [string]$_.code } } | Sort-Object Date)
                        }
                        # 月底那天有沒有值班要看下個月 1 日的班別，一起查；下個月班表還沒排就查不到
                        $last = $s.Rows[-1]
                        if ($last.Code -eq '9076' -and $last.Date.AddDays(1).Day -eq 1) {
                            $nd = $last.Date.AddDays(1)
                            try {
                                $j2 = Get-BridgeSchedule $base $empNo $nd.Year $nd.Month
                                $r2 = if ($j2) { @($j2.rows) | Where-Object { $_.date -eq (Format-IsoDate $nd) } | Select-Object -First 1 }
                                if ($r2 -and $r2.code) { $s.Rows += [pscustomobject]@{ Date = $nd; Code = [string]$r2.code } }
                                else { Log "還查不到 $(Format-IsoDate $nd) 的班別（下個月班表可能還沒排），月底值班會列為需手動申請" }
                            } catch { Log "查 $(Format-IsoDate $nd) 的班別失敗，月底值班會列為需手動申請：$($_.Exception.Message)" }
                        }
                        Log "✓ HIS Bridge DCOM 直查成功（$($j.elapsedMs) ms）"
                        break
                    }
                } catch {
                    Log "HIS Bridge（$base）查班表失敗：$($_.Exception.Message)"
                }
            }
        }
        if (-not $s) {
            Log '改由 OF00 畫面讀取排班表…'
            Connect-Ofcmb; $ofcConnected = $true
            $s = Read-OfcSchedule { (Get-Control) -eq 'stop' }
            if (-not $s) { Log '已停止'; Emit 'STATE' 'stopped'; return }
        }
    }
    # 選的月份跟讀到的不同就不往下做，免得申請到別的月份
    if ($wantYm -and ($s.Year * 100 + $s.Month) -ne $wantYm) {
        throw ("要處理的是 {0}/{1:D2}，但讀到的班表是 {2}/{3:D2}，沒有繼續。請重新讀取班表；若是從 OF00 讀取，請先在「排班申請」切到該月份。" -f ($Year - 1911), $Month, $s.RocYear, $s.Month)
    }
    $codes = @{}; foreach ($r in $s.Rows) { $codes[(Format-IsoDate $r.Date)] = $r.Code }
    $blank = @($s.Rows | Where-Object { -not $_.Code })
    if ($blank.Count) { Log ('⚠ 讀不到班別：' + (($blank | ForEach-Object { Format-Roc $_.Date }) -join '、')) }
    $monthRows = @($s.Rows | Where-Object { $_.Date.Year -eq $s.Year -and $_.Date.Month -eq $s.Month })   # Rows 可能多一天（下個月 1 日，判斷月底值班用）
    Log ("讀到 {0}/{1:D2} 共 {2} 天" -f $s.RocYear, $s.Month, $monthRows.Count)
    $schedJson = ConvertTo-Json -Compress -InputObject @{ Year = $s.Year; Month = $s.Month
        Rows = @($s.Rows | ForEach-Object { @{ D = (Format-IsoDate $_.Date); C = $_.Code } }) }
    Emit 'SCHEDULE' $schedJson
    if ($Action -eq 'Schedule') { Emit 'STATE' 'done'; return }

    # ---------- 2. 找值班日 ----------
    $duty = @(); $manual = @()
    foreach ($r in $monthRows) {
        # 隔天的班別讀不到（通常是月底、下個月還沒排）：不能判斷，列出來請使用者自己申請
        if ($r.Code -eq '9076' -and -not $codes[(Format-IsoDate $r.Date.AddDays(1))]) { $manual += $r.Date; continue }
        if (Test-OncallNight $r.Date $codes) { $duty += $r.Date }
    }
    $items = @()
    foreach ($d in $duty) { $items += [pscustomobject]@{ Date = $d; Start = $Settings.DayStart; End = $Settings.DayEnd; Round = 1 } }
    foreach ($d in $duty) { $items += [pscustomobject]@{ Date = $d.AddDays(1); Start = $Settings.NextStart; End = $Settings.NextEnd; Round = 2 } }
    $plan = @($items | ForEach-Object { @{ Date = (Format-Roc $_.Date); Time = ('{0}~{1}' -f (Hm $_.Start), (Hm $_.End)); Round = $_.Round } })
    foreach ($d in $manual) {   # 接在最後面，前面的序號才會跟 $items 一致
        $plan += @{ Date = (Format-Roc $d); Time = ('{0}~{1}' -f (Hm $Settings.DayStart), (Hm $Settings.DayEnd)); Round = 1; Manual = $true }
        $plan += @{ Date = (Format-Roc $d.AddDays(1)); Time = ('{0}~{1}' -f (Hm $Settings.NextStart), (Hm $Settings.NextEnd)); Round = 2; Manual = $true }
    }
    Emit 'PLAN' (ConvertTo-Json -InputObject $plan -Compress)
    for ($k = $items.Count; $k -lt $plan.Count; $k++) { Emit 'ITEM' "$k`tmanual`t讀不到隔天的班別，確認有值班後請自行申請" }
    $manualNote = if ($manual.Count) { "⚠ $(($manual | ForEach-Object { Format-Roc $_ }) -join '、') 讀不到隔天班別，沒有列入，有值班請自行申請。" } else { '' }
    Log "值班 $($duty.Count) 天，要申請 $($items.Count) 筆。$manualNote"
    if ($Action -eq 'Preview' -or $items.Count -eq 0) { Emit 'STATE' 'done'; return }
    if (-not $ofcConnected) { Connect-Ofcmb; $ofcConnected = $true }

    # ---------- 3. 填寫加班申請 ----------
    $form = $null; $c = $null
    function Initialize-Form {
        $script:form = Open-OfcMenu '加班申請'
        $script:c = Get-OtControls $form
        Invoke-OtBar $c '新增'; Start-Sleep -Milliseconds 800
        $m = Close-OfcDialogs; if ($m) { throw "按「新增」時出現：$m" }
        $script:c = Get-OtControls $form
        [OfcW32]::Combo($c.Kind.H, [int]$Settings.KindIndex); Start-Sleep -Milliseconds 800
        $m = Close-OfcDialogs; if ($m) { throw "選加班類別時出現：$m" }
        if ([OfcW32]::Text($c.Reason.H) -ne $Settings.Reason) { [OfcW32]::SetText($c.Reason.H, [string]$Settings.Reason); Start-Sleep -Milliseconds 300 }
    }
    function Set-RoundTime($It) { Set-OtTime $c.Start $It.Start; Set-OtTime $c.End $It.End; $script:curRound = $It.Round }

    if ((Get-Control) -eq 'stop') { Log '已停止'; Emit 'STATE' 'stopped'; return }
    Log '開啟加班申請…'
    Initialize-Form
    $curRound = 0; $ok = 0; $fail = 0; $check = 0; $lastCheck = -1
    # 晚到的訊息：上一筆存檔時沒等到，後來才跳出來，要算在上一筆
    function Update-LateResult {
        if ($script:lastCheck -lt 0) { return }
        if (@(Get-OfcDialogs).Count) {
            $late = Close-OfcDialogs; $r = Get-OtSaveResult $late
            if ($r -ne 'check') {
                $script:check--; if ($r -eq 'ok') { $script:ok++ } else { $script:fail++ }
                Emit 'ITEM' "$($script:lastCheck)`t$r`t$late"; Log "$(if ($r -eq 'ok') { '✓' } else { '✗' }) 上一筆：$late"
            }
        }
        $script:lastCheck = -1
    }
    for ($n = 0; $n -lt $items.Count; $n++) {
        $it = $items[$n]
        $label = '{0} {1}~{2}' -f (Format-Roc $it.Date), (Hm $it.Start), (Hm $it.End)

        # 暫停 / 停止：只在兩筆之間生效
        $ctl = Get-Control
        if ($ctl -eq 'pause') {
            Emit 'STATE' 'paused'; Log '已暫停，按「繼續」接著做'
            while (($ctl = Get-Control) -eq 'pause') { Start-Sleep -Milliseconds 300 }
            if ($ctl -ne 'stop') { Emit 'STATE' 'running'; Log '繼續'; Connect-Ofcmb; Initialize-Form; $curRound = 0 }   # 暫停期間可能動過畫面，整張表重填
        }
        if ($ctl -eq 'stop') {
            Log '已停止'; for ($k = $n; $k -lt $items.Count; $k++) { Emit 'ITEM' "$k`tskip`t未執行" }
            Update-LateResult
            if (($ok + $check) -gt 0 -and (Show-OtCurrentPeriod $c)) { Log '已在 OF00 查詢「當期」，請人工核對已送出的部分。' }
            Emit 'STATE' 'stopped'; return
        }

        Update-LateResult
        Emit 'ITEM' "$n`trunning`t填寫中"
        Set-OfcFront
        if ($curRound -ne $it.Round) { Set-RoundTime $it }
        [void](Set-OtDate $c.Date $it.Date)
        Invoke-OfcClick $c.End.X $c.End.Y; Start-Sleep -Milliseconds 200; Send-OfcKeys '{TAB}'; Start-Sleep -Milliseconds 500   # 讓程式重算時數
        $f = Read-OtFields $c
        $good = $f.日期 -eq (Format-Roc $it.Date) -and $f.起 -eq (Hm $it.Start) -and $f.迄 -eq (Hm $it.End) -and
                $f.類別.StartsWith([string]$Settings.KindPrefix) -and $f.理由 -eq $Settings.Reason -and (-not $c.Hours -or ($f.時數 -and $f.時數 -ne '0'))
        if (-not $good) {
            $txt = ($f.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ' '
            Log "✗ $label 欄位不符，未送出（$txt）"; Emit 'ITEM' "$n`tfail`t欄位不符，未送出"; $fail++
            $curRound = 0; continue
        }
        if ($NoSave) { Log "$label 已填好（測試模式，未存檔）"; Emit 'ITEM' "$n`ttest`t已填好，未存檔"; Emit 'STATE' 'done'; return }

        Invoke-OtBar $c '存檔'
        $msg = Wait-OfcSaveMessage; $result = Get-OtSaveResult $msg
        if ($result -eq 'fail') {
            Log "✗ $label 未送出：$msg"; Emit 'ITEM' "$n`tfail`t$msg"; $fail++
            if ($msg -match '尚未核准') {
                Log '班表尚未核准，停止。請等主管核班後再執行。'
                for ($k = $n + 1; $k -lt $items.Count; $k++) { Emit 'ITEM' "$k`tskip`t未執行" }
                Emit 'STATE' 'stopped'; return
            }
            continue
        }
        if ($result -eq 'check') {
            $check++; $lastCheck = $n
            Log "⚠ $label 已按存檔，系統沒有顯示結果，請核對"; Emit 'ITEM' "$n`tcheck`t已按存檔，系統沒有顯示結果，請到「已申請資料」核對"
            continue
        }
        $ok++
        Log "✓ $label 已送出"; Emit 'ITEM' "$n`tok`t已送出（$msg）"
    }
    Update-LateResult
    # 結果和核對方式放在同一則訊息：畫面只留最後一則
    $sum = "完成：送出 $ok 筆，待核對 $check 筆，失敗 $fail 筆。"
    if (($ok + $check) -gt 0) {
        $sum += if (Show-OtCurrentPeriod $c) { '已在 OF00 查詢「當期」，請在「已申請資料」逐筆核對（有誤可按「取消申請」）。' }
                else { '請在 OF00 按「查詢」→「當期」→「確定」，到「已申請資料」逐筆核對。' }
    }
    Log "$sum$manualNote"
    Emit 'STATE' 'done'
} catch {
    Log "✗ 錯誤：$($_.Exception.Message)"
    Emit 'STATE' 'error'
}
