#Requires -Version 5.1
<#
  童童醫師助手（網頁版）：本機伺服器
  只聽 127.0.0.1，網址帶一次性的通關碼；網頁（web\index.html）在 Chrome／Edge 的 App 視窗裡打開。
  操作出勤系統、住院醫囑系統的工作跟桌面版一樣交給 tasks\*.ps1（另一個 PowerShell 跑），進度從 run.log 讀給網頁。
  網頁關掉（約 25 秒沒有心跳）而且沒有工作在跑，伺服器就自己結束、清掉暫存資料夾。
    powershell -STA -ExecutionPolicy Bypass -File web\server.ps1 [-NoBrowser]
#>
param([switch]$NoBrowser)   # 測試用：不開瀏覽器，只在主控台印網址
$ErrorActionPreference = 'Stop'
$Dir = Split-Path -Parent $PSScriptRoot
Add-Type -AssemblyName System.Windows.Forms   # 剪貼簿、訊息框
. (Join-Path $Dir 'lib\shift-rules.ps1')
. (Join-Path $Dir 'lib\admission-import.ps1')
. (Join-Path $Dir 'lib\genlab.ps1')
$Utf8 = New-Object Text.UTF8Encoding $false
$AppVersion = ([regex]"AppVersion = '([\d.]+)'").Match([IO.File]::ReadAllText((Join-Path $Dir '童童醫師助手.ps1'))).Groups[1].Value

# ── 多人共用：程式資料夾不留個人資料（跟桌面版同一套：暫存資料夾、關閉時刪掉） ──
$WorkDir = Join-Path $env:TEMP "童童醫師助手-$PID"
Get-ChildItem $env:TEMP -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(童童醫師助手|住醫小幫手|出勤小幫手)-\d+$' } | ForEach-Object {   # 上次沒正常關閉留下的
    $id = 0; if ([int]::TryParse(($_.Name -replace '^.+-', ''), [ref]$id) -and (Get-Process -Id $id -ErrorAction SilentlyContinue)) { return }
    Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
}
New-Item -ItemType Directory -Force $WorkDir | Out-Null
$RunLog = Join-Path $WorkDir 'run.log'
$ControlFile = Join-Path $WorkDir 'control.txt'
$Schedule = @{}; $ScheduleMonth = $null
$Settings = [ordered]@{ KindIndex = 0; KindPrefix = '1:'; Reason = '值班'; DayStart = '1730'; DayEnd = '2400'; NextStart = '0000'; NextEnd = '0800' }
$KindChoices = @('1:領錢', '2:積時數', '3:補時數', '4:積時數-特定On Call', '6:領錢(達文西)', '7:加班費-特定On Call', '8:加班費', 'A:特定積時數-夜間支援社保')
$AdmFieldNames = [ordered]@{ CC = '主訴'; PI = '現病史'; PH = '過去病史'; PSH = '個人歷史'; ROS = 'ROS'; PE = 'PE'; DX = '疾病診斷'; PLAN = '住院診療計畫' }
$UpdDir = Join-Path $Dir 'update'
$Repo = 'Mux1r/tung-dr-helper'; $Branch = 'main'

# ── 背景工作：一次一個，進度寫在 run.log，控制寫進 control.txt（同桌面版） ──
$Task = $null
function Start-Task([string]$Name, [string]$Script, [string]$ArgLine) {
    if ($Task -and -not $Task.Proc.HasExited) { throw "「$($Task.Name)」還在執行，請等它結束或先停止。" }
    [IO.File]::WriteAllText($RunLog, ''); [IO.File]::WriteAllText($ControlFile, 'run')
    $b64 = [Convert]::ToBase64String($Utf8.GetBytes((ConvertTo-Json -Compress ([pscustomobject]$Settings))))
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $psi.Arguments = "-NoProfile -STA -ExecutionPolicy Bypass -File `"$(Join-Path $Dir $Script)`" $ArgLine -WorkDir `"$WorkDir`" -SettingsB64 $b64"
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $script:Task = @{ Name = $Name; Proc = [System.Diagnostics.Process]::Start($psi) }
}
function Test-TaskRunning { $Task -and -not $Task.Proc.HasExited }
# 從 run.log 第 Pos 個位元組起讀新的完整行；順便把班表存進記憶體（匯出用）
function Read-TaskLines([long]$Pos) {
    $lines = @(); $new = $Pos
    if (Test-Path $RunLog) {
        $fs = [IO.File]::Open($RunLog, 'Open', 'Read', 'ReadWrite')
        try {
            if ($fs.Length -gt $Pos) {
                $fs.Position = $Pos; $buf = New-Object byte[] ($fs.Length - $Pos); $null = $fs.Read($buf, 0, $buf.Length)
                $text = $Utf8.GetString($buf); $cut = $text.LastIndexOf("`n")
                if ($cut -ge 0) {
                    $new = $Pos + $Utf8.GetByteCount($text.Substring(0, $cut + 1))
                    foreach ($l in $text.Substring(0, $cut).Split("`n")) {
                        $l = $l.TrimEnd("`r"); if (-not $l) { continue }
                        $p = $l.Split("`t", 2); $lines += , @($p[0], $(if ($p.Count -gt 1) { $p[1] } else { '' }))
                        if ($p[0] -eq 'SCHEDULE') { Set-ScheduleFromJson $p[1] }
                    }
                }
            }
        } finally { $fs.Dispose() }
    }
    @{ Lines = $lines; Pos = $new }
}
function Set-ScheduleFromJson([string]$Json) {
    $o = ConvertFrom-Json -InputObject $Json
    $script:Schedule = @{}
    foreach ($r in @($o.Rows | ForEach-Object { $_ })) { $Schedule[$r.D] = $r.C }
    $script:ScheduleMonth = [DateTime]::new([int]$o.Year, [int]$o.Month, 1)
}
function Get-ScheduleRows {
    if (-not $ScheduleMonth) { return @() }
    $y = $ScheduleMonth.Year; $m = $ScheduleMonth.Month
    @(for ($d = 1; $d -le [DateTime]::DaysInMonth($y, $m); $d++) {
        $dt = [DateTime]::new($y, $m, $d); $code = $Schedule[(Format-IsoDate $dt)]
        [ordered]@{ date = (Format-Roc $dt); wd = (Get-WeekdayText $dt); weekend = ($dt.DayOfWeek -in 'Saturday', 'Sunday')
                    code = $code; oncall = (Test-OncallNight $dt $Schedule); text = (Get-ShiftText $code) }
    })
}

# ── 入院記錄：讀住院醫囑系統目前的病人（UI Automation 掃視窗，放在另一個工作裡跑，同桌面版） ──
function Get-AdmPatients {
    $job = Start-Job -ArgumentList (Join-Path $Dir 'lib\moclient.ps1') -ScriptBlock {
        param($Lib); . $Lib
        @(Get-MoAdmissionWindows | ForEach-Object { [pscustomobject]@{ H = [long]$_.H; Chart = $_.Chart; Name = $_.Name; Label = $_.Label } })
    }
    # shortcut: 等的時候伺服器不回應其他請求（最多 30 秒）；量大再改成非同步
    $null = Wait-Job $job -Timeout 30
    $r = if ($job.State -eq 'Completed') { @(Receive-Job $job) } else { @() }
    Remove-Job $job -Force -ErrorAction SilentlyContinue
    @($r | Where-Object { $_ })
}
# 預設內容 defaults\<欄位名稱><Suffix>.txt；Suffix '-18歲以下' 是 PI 年齡未滿 18 歲時用的版本（目前只有個人歷史）
function Get-AdmDefaults([string]$Suffix = '') {
    $d = [ordered]@{}
    foreach ($k in $AdmFieldNames.Keys) {
        $f = Join-Path $Dir "defaults\$($AdmFieldNames[$k])$Suffix.txt"
        $d[$k] = if (Test-Path $f) { ([IO.File]::ReadAllText($f, $Utf8) -replace "`r?`n", "`n").TrimEnd("`n") } else { '' }
    }
    $d
}

# ── 設定（只在記憶體，關閉後恢復預設；同桌面版） ──
function ConvertTo-Hhmm([string]$V) {
    $v = $V.Trim() -replace '[:：]', ''
    if ($v -match '^\d{3}$') { $v = '0' + $v }
    if ($v -notmatch '^\d{4}$') { return $null }
    $h = [int]$v.Substring(0, 2); $m = [int]$v.Substring(2, 2)
    if ($m -gt 59 -or $h -gt 24 -or ($h -eq 24 -and $m -ne 0)) { return $null }
    $v
}
function Set-SettingsFrom($B) {
    $t = [ordered]@{}
    foreach ($k in 'DayStart', 'DayEnd', 'NextStart', 'NextEnd') { $v = ConvertTo-Hhmm ([string]$B.$k); if (-not $v) { throw "時間格式不對：$($B.$k)" }; $t[$k] = $v }
    $reason = ([string]$B.Reason).Trim(); if (-not $reason) { throw '加班理由不能空白' }
    $ki = [int]$B.KindIndex; if ($ki -lt 0 -or $ki -ge $KindChoices.Count) { throw '加班類別不對' }
    foreach ($k in $t.Keys) { $Settings[$k] = $t[$k] }
    $Settings.KindIndex = $ki; $Settings.KindPrefix = $KindChoices[$ki].Split(':')[0] + ':'; $Settings.Reason = $reason
}

# ── 關於與更新（呼叫 update.ps1，同桌面版） ──
function Get-VersionInfo {
    $v = @(Get-Content (Join-Path $UpdDir 'version.txt') -Encoding UTF8 -ErrorAction SilentlyContinue)
    $sha = if ($v) { "$($v[0])".Trim() } else { '' }
    $log = Join-Path $UpdDir 'update.log'
    [ordered]@{
        app = $AppVersion; sha = $sha; label = $(if (-not $v) { "v$AppVersion（還沒透過更新功能裝過）" } elseif ($v.Count -ge 2 -and $v[1]) { "v$AppVersion · $($v[1])（$($sha.Substring(0, [Math]::Min(7, $sha.Length)))）" } else { "v$AppVersion（$($sha.Substring(0, [Math]::Min(7, $sha.Length)))）" })
        canRollback = (Test-Path (Join-Path $UpdDir 'backup')) -and (Test-Path (Join-Path $UpdDir 'backup-version.txt'))
        auto = [bool](Get-ScheduledTask -TaskName 'tung-helper-AutoUpdate' -ErrorAction SilentlyContinue)
        log = $(if (Test-Path $log) { (Get-Content $log -Encoding UTF8 -Tail 30) -join "`n" } else { '' })
    }
}
function Invoke-Update([string]$Flag, [int]$MaxSec = 300) {
    $p = Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -NonInteractive -File `"$(Join-Path $Dir 'update.ps1')`" $Flag" -WindowStyle Hidden -PassThru
    $null = $p.WaitForExit($MaxSec * 1000)
}
$CheckUpdate = {   # 也丟到背景工作跑（開啟時檢查），所以參數都從外面傳進來
    param($Repo, $Branch, $local)
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    try {
        $c = Invoke-RestMethod "https://api.github.com/repos/$Repo/commits/$Branch" -TimeoutSec 15
        $list = @()
        if ($local -and $local -ne $c.sha) {
            try { $list = @((Invoke-RestMethod "https://api.github.com/repos/$Repo/compare/$local...$($c.sha)" -TimeoutSec 15).commits | ForEach-Object { "$("$($_.commit.author.date)".Substring(0, 10))　$(($_.commit.message -split "`n")[0])" }) } catch {}
        }
        if (-not $list) { $list = @("$("$($c.commit.author.date)".Substring(0, 10))　$(($c.commit.message -split "`n")[0])") }
        [ordered]@{ ok = $true; latest = ($c.sha -eq $local); list = $list }
    } catch { [ordered]@{ ok = $false; err = $_.Exception.Message } }
}
function Get-UpdateCheck { & $CheckUpdate $Repo $Branch (Get-VersionInfo).sha }
# 開啟時在背景查一次，網頁用 /api/update/peek 來拿結果（GitHub 慢也不會卡住其他請求）
$UpdPeek = $null; $UpdJob = try { Start-Job -ScriptBlock $CheckUpdate -ArgumentList $Repo, $Branch, (Get-VersionInfo).sha } catch { $null }
function Get-UpdatePeek {
    if ($script:UpdJob) {
        if ($script:UpdJob.State -eq 'Running' -or $script:UpdJob.State -eq 'NotStarted') { return [ordered]@{ pending = $true } }
        $r = @(Receive-Job $script:UpdJob -ErrorAction SilentlyContinue)[0]; Remove-Job $script:UpdJob -Force -ErrorAction SilentlyContinue; $script:UpdJob = $null
        $script:UpdPeek = if ($r) { [ordered]@{ ok = [bool]$r.ok; latest = [bool]$r.latest; list = @($r.list); err = "$($r.err)" } } else { [ordered]@{ ok = $false; err = '背景檢查沒有結果' } }
    }
    if ($script:UpdPeek) { $script:UpdPeek } else { [ordered]@{ ok = $false; err = '沒有檢查' } }
}

# ── HTTP ──
function Send($Ctx, [int]$Code, $Body, [string]$Type = 'application/json; charset=utf-8') {
    $r = $Ctx.Response
    $bytes = if ($Body -is [byte[]]) { $Body } elseif ($Type -like 'application/json*') { $Utf8.GetBytes((ConvertTo-Json -InputObject $Body -Depth 8 -Compress)) } else { $Utf8.GetBytes([string]$Body) }
    if ($null -eq $bytes) { $bytes = [byte[]]@() }   # 空字串轉出來的空陣列會被 PowerShell 攤成 $null
    $r.StatusCode = $Code; $r.ContentType = $Type
    $r.Headers['Cache-Control'] = 'no-store'; $r.Headers['X-Content-Type-Options'] = 'nosniff'
    $r.ContentLength64 = $bytes.Length; $r.OutputStream.Write($bytes, 0, $bytes.Length); $r.OutputStream.Close()
}
function Read-Body($Ctx) {
    $sr = New-Object IO.StreamReader($Ctx.Request.InputStream, $Utf8)
    $t = $sr.ReadToEnd(); $sr.Dispose()
    if ($t) { ConvertFrom-Json $t } else { [pscustomobject]@{} }
}
function Open-Thing([string]$What) {
    switch ($What) {   # 只開這幾個固定的東西，網頁不能叫伺服器開任意網址或程式
        'cdp'      { Start-Process 'https://cdp.sltung.com.tw/' }
        'mail'     { Start-Process 'https://ms3.sltung.com.tw/' }   # 登入 CDP 收驗證碼
        'bookmark' { Start-Process (Join-Path $Dir 'cdp\install.html') }
        'eip'      { Start-Process $EipRosterUrl }   # 員工手機查詢：點書籤下載導師名單
        'extension' {   # 安裝擴充功能：複製擴充功能資料夾路徑，用 Chrome 打開擴充功能頁和安裝說明（預設瀏覽器打不開 chrome://）
            try { Set-Clipboard -Value (Join-Path $Dir 'extension') } catch { Start-Process explorer.exe (Join-Path $Dir 'extension') }   # 複製不了就改開資料夾
            $chrome = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
                        "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
            if (-not $chrome) { throw '找不到 Chrome' }
            $guide = ([Uri](Join-Path $Dir 'cdp\install.html')).AbsoluteUri + '#ext'
            Start-Process $chrome 'chrome://extensions'; Start-Sleep -Milliseconds 600
            Start-Process $chrome "`"$guide`""   # 說明頁後開，停在前面
        }
        'github'   { Start-Process "https://github.com/$Repo" }
        'folder'   { Start-Process explorer.exe (Split-Path $Dir) }   # 外層（使用者看到的那層）
        default    { throw "不認得：$What" }
    }
}

# ── 導師名單（填導師輔導紀錄表用）：在 EIP「員工手機查詢」點書籤下載全院名單，存在這台電腦的 app\data（不進 GitHub） ──
# 書籤在 CDP／EIP 的網頁裡跑，碰不到上面那個隨機 port 加通關碼的 API，所以另外開一個固定 port，只做名單、只回這兩個網站
$RosterPort = 47615
$RosterOrigins = @('https://cdp.sltung.com.tw', 'https://eip.sltung.com.tw')
$EipRosterUrl = 'https://eip.sltung.com.tw/EIP/pmenu.php?gofunc=TEMS0001'
$RosterFile = Join-Path $Dir 'data\roster.json'
function Get-Roster {
    if (-not (Test-Path $RosterFile)) { return $null }
    try { ConvertFrom-Json ([IO.File]::ReadAllText($RosterFile, $Utf8)) } catch { $null }
}
function Get-RosterInfo { $r = Get-Roster; [ordered]@{ count = $(if ($r) { @($r.rows).Count } else { 0 }); updated = $(if ($r) { $r.updated } else { '' }) } }
function Find-Roster([string]$Q) {
    $q = ($Q -replace '\s', ''); $r = Get-Roster
    if (-not $q -or -not $r) { return }
    $rows = @($r.rows)
    $hit = @($rows | Where-Object { $_.name -eq $q })
    if (-not $hit) { $hit = @($rows | Where-Object { $_.name -like "*$q*" -or $_.id -eq $q }) }
    $hit | Select-Object -First 12   # 呼叫的地方用 @() 包成陣列
}
function Save-Roster($Body) {
    $rows = @($Body.rows | Where-Object { $_.name } | ForEach-Object {
        [ordered]@{ name = [string]$_.name; id = [string]$_.id; ext = [string]$_.ext; mobile = [string]$_.mobile; deptId = [string]$_.deptId; dept = [string]$_.dept; title = [string]$_.title }
    })
    if ($rows.Count -lt 50) { throw "只抓到 $($rows.Count) 筆，不像全院名單，沒有存（舊名單保留）" }
    New-Item -ItemType Directory -Force (Split-Path $RosterFile) | Out-Null
    $data = [ordered]@{ updated = (Get-Date).ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture); rows = $rows }
    [IO.File]::WriteAllText($RosterFile, (ConvertTo-Json -InputObject $data -Depth 4 -Compress), $Utf8)
    Get-RosterInfo
}
function Invoke-Roster($Ctx, [string]$Route, [string]$Origin) {
    switch ($Route) {
        'GET /roster/info' { return (Get-RosterInfo) }
        'GET /roster/find' {
            # 自己解析網址（HttpListener 的 QueryString 不一定用 UTF-8 解中文）
            $q = ''; $raw = $Ctx.Request.Url.Query.TrimStart('?')
            foreach ($kv in $raw.Split('&')) { $p = $kv.Split('=', 2); if ($p[0] -eq 'q' -and $p.Count -gt 1) { $q = [Uri]::UnescapeDataString($p[1].Replace('+', ' ')) } }
            return [ordered]@{ info = (Get-RosterInfo); rows = @(Find-Roster $q) }
        }
        'POST /roster' {
            if ($Origin -ne 'https://eip.sltung.com.tw') { throw '名單只能從 EIP 更新' }
            return (Save-Roster (Read-Body $Ctx))
        }
        'POST /roster/genlab' {
            # 作業填寫面板：提示詞 + 病人資訊交給院內 AI（用設定的空白資料），回傳 AI 的回覆
            if ($Origin -ne 'https://cdp.sltung.com.tw') { throw '只能從職涯作業系統使用' }
            $b = Read-Body $Ctx
            $id = (Get-GenLabCfg).blankId
            if (-not $id) { throw '還沒設定院內 AI 的空白資料網址：請到童童醫師助手「作業填寫」頁設定。' }
            if (-not ([string]$b.input).Trim()) { throw '請先貼上病人資訊' }
            return @{ text = (Invoke-GenLabSummary $id ([string]$b.input) -PromptText ([string]$b.prompt) -Blank) }
        }
    }
    $null
}

# ── 院內 AI（GenLab）：空白資料（沒有匯入任何病人資料的 his_data），出院病人和作業填寫用；存在 data\genlab.json，不進 GitHub ──
$GenLabCfgFile = Join-Path $Dir 'data\genlab.json'
function Get-GenLabCfg { $c = $null; if (Test-Path $GenLabCfgFile) { try { $c = ConvertFrom-Json ([IO.File]::ReadAllText($GenLabCfgFile, $Utf8)) } catch {} }; [ordered]@{ blankId = $(if ($c) { [string]$c.blankId } else { '' }) } }
function Set-GenLabCfg([string]$Url) {
    $id = Get-GenLabIdFromText $Url
    if ($Url.Trim() -and -not $id) { throw '網址裡找不到 his_data_id（24 碼英數字）' }
    if ($id) { Assert-GenLabBlank (Invoke-GenLab '/get_his_data' @{ his_data_id = $id }) }   # 讀不到或不是空白就擋下
    New-Item -ItemType Directory -Force (Split-Path $GenLabCfgFile) | Out-Null
    [IO.File]::WriteAllText($GenLabCfgFile, (ConvertTo-Json -Compress -InputObject ([ordered]@{ blankId = $id })), $Utf8)
    Get-GenLabCfg
}

function Invoke-Api($Ctx, [string]$Route) {
    switch ($Route) {
        'GET /api/state' {
            return [ordered]@{ version = (Get-VersionInfo); settings = $Settings; kinds = $KindChoices; shifts = $ShiftCodeInfo
                               task = $(if ($Task) { [ordered]@{ name = $Task.Name; running = (Test-TaskRunning) } } else { $null })
                               adm = [ordered]@{ fields = $AdmFieldNames; defaults = (Get-AdmDefaults); childDefaults = (Get-AdmDefaults '-18歲以下') }
                               schedule = [ordered]@{ month = $(if ($ScheduleMonth) { '{0} 年 {1} 月' -f ($ScheduleMonth.Year - 1911), $ScheduleMonth.Month } else { '' }); rows = @(Get-ScheduleRows) } }
        }
        'POST /api/ping' { return @{ ok = $true } }
        'GET /api/task' {
            $pos = 0L; [void][long]::TryParse($Ctx.Request.QueryString['pos'], [ref]$pos)
            $r = Read-TaskLines $pos
            return [ordered]@{ name = $(if ($Task) { $Task.Name } else { '' }); running = [bool](Test-TaskRunning); pos = $r.Pos; lines = @($r.Lines) }
        }
        'POST /api/task' {
            $b = Read-Body $Ctx
            switch ([string]$b.kind) {
                'overtime' {
                    $a = if ($b.action -eq 'Apply') { 'Apply' } else { 'Preview' }
                    $extra = ''
                    if ($a -eq 'Apply' -and $ScheduleMonth) {   # 已經讀過班表：直接用，不再重讀
                        $sf = Join-Path $WorkDir 'schedule.json'
                        $json = ConvertTo-Json -Compress -InputObject @{ Year = $ScheduleMonth.Year; Month = $ScheduleMonth.Month
                            Rows = @($Schedule.GetEnumerator() | Sort-Object Key | ForEach-Object { @{ D = $_.Key; C = $_.Value } }) }
                        [IO.File]::WriteAllText($sf, $json, $Utf8); $extra = " -ScheduleFile `"$sf`""
                    }
                    Start-Task '值班加班申請' 'tasks\overtime.ps1' "-Action $a$extra"
                }
                'schedule' { Start-Task '讀取班表' 'tasks\overtime.ps1' '-Action Schedule' }
                'admission' {
                    # 送出前再讀一次病人，而且要跟網頁確認框顯示的是同一位，避免貼錯人
                    $pt = @(Get-AdmPatients)[0]
                    if (-not $pt) { throw '住院醫囑系統沒有開在病人的「入院記錄」' }
                    if ([string]$pt.Chart -ne [string]$b.chart) { throw "住院醫囑系統現在是另一位病人（$($pt.Label)），沒有貼。請重新確認。" }
                    $data = [ordered]@{ TargetHwnd = $pt.H; Chart = $pt.Chart }
                    foreach ($k in $AdmFieldNames.Keys) { $data[$k] = ([string]$b.fields.$k) -replace "`r?`n", "`r`n" }
                    foreach ($k in 'DrugImport', 'NurseVitals', 'Nutrition', 'LabImport', 'ReportImport', 'DifficultIntubation') { $data[$k] = [bool]$b.options.$k }
                    $file = Join-Path $WorkDir ('admission-{0}.json' -f [guid]::NewGuid().ToString('N'))
                    [IO.File]::WriteAllText($file, (ConvertTo-Json ([pscustomobject]$data)), $Utf8)
                    try { Start-Task '入院記錄' 'tasks\admission.ps1' "-DataFile `"$file`"" } catch { Remove-Item $file -Force -ErrorAction SilentlyContinue; throw }
                }
                'collect' {
                    # 收集給 AI 的病人資料：提示詞由網頁組好傳來，工作完成時連同病人資料一起放進剪貼簿
                    $file = Join-Path $WorkDir 'collect-prompt.txt'
                    [IO.File]::WriteAllText($file, [string]$b.prompt, $Utf8)
                    Start-Task '收集病人資料' 'tasks\collect.ps1' "-PromptFile `"$file`""
                }
                'genlab' {
                    # 院內 AI：收集病人資料 → 匯入GMR → GenLab 產生入院病歷，完成時結果放進剪貼簿，網頁接著自動匯入
                    $pt = @(Get-AdmPatients)[0]
                    if (-not $pt) { throw '住院醫囑系統沒有開在病人的「入院記錄」' }
                    Start-Task '院內 AI 產生' 'tasks\collect.ps1' '-GenLab'
                }
                default { throw '不認得的工作' }
            }
            return @{ ok = $true }
        }
        'POST /api/task/control' {
            $v = [string](Read-Body $Ctx).value
            if ($v -notin 'run', 'pause', 'stop') { throw '不認得的控制' }
            [IO.File]::WriteAllText($ControlFile, $v); return @{ ok = $true }
        }
        'POST /api/schedule/export' {
            if (-not $ScheduleMonth) { throw '還沒讀取班表' }
            $out = Join-Path (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path ('班表_{0}-{1:D2}.csv' -f ($ScheduleMonth.Year - 1911), $ScheduleMonth.Month)
            Get-ScheduleRows | ForEach-Object { [pscustomobject]@{ 日期 = $_.date; 星期 = $_.wd; 班別 = $_.code; 值班 = $(if ($_.oncall) { '值班' } else { '' }); 說明 = $_.text } } |
                Export-Csv $out -NoTypeInformation -Encoding UTF8
            Start-Process explorer.exe "/select,`"$out`""
            return @{ path = $out }
        }
        'GET /api/adm/patients' { return , @(Get-AdmPatients | ForEach-Object { [ordered]@{ chart = $_.Chart; name = $_.Name; label = $_.Label } }) }   # 逗號：空陣列也要回傳成 []
        'POST /api/adm/import' {
            $text = ''; try { $text = [System.Windows.Forms.Clipboard]::GetText() } catch {}   # 伺服器是 -STA，可以直接讀剪貼簿
            if (-not $text.Trim()) { throw '剪貼簿沒有文字' }
            $found = Import-AdmText $text
            if (-not $found.Count) { throw '剪貼簿的文字裡找不到「主訴」「現病史」這類標題' }
            return $found
        }
        'GET /api/roster' { return (Get-RosterInfo) }
        'GET /api/genlab' { return (Get-GenLabCfg) }
        'POST /api/genlab' { return (Set-GenLabCfg ([string](Read-Body $Ctx).url)) }
        'POST /api/settings' { Set-SettingsFrom (Read-Body $Ctx); return $Settings }
        'POST /api/open' { Open-Thing ([string](Read-Body $Ctx).what); return @{ ok = $true } }
        'POST /api/update/check' { return (Get-UpdateCheck) }
        'GET /api/update/peek' { return (Get-UpdatePeek) }
        'POST /api/update/apply' { if (Test-TaskRunning) { throw '有工作在執行，請等它結束再更新' }; Invoke-Update '-Apply'; return (Get-VersionInfo) }
        'POST /api/update/rollback' { if (Test-TaskRunning) { throw '有工作在執行，請等它結束再還原' }; Invoke-Update '-Rollback'; return (Get-VersionInfo) }
        'POST /api/update/auto' { Invoke-Update $(if ((Read-Body $Ctx).on) { '-Install' } else { '-Uninstall' }) 30; return (Get-VersionInfo) }
    }
    $null
}

# ── 啟動 ──
$probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $Port = $probe.LocalEndpoint.Port; $probe.Stop()
$Token = [guid]::NewGuid().ToString('N')
$HostOk = "127.0.0.1:$Port"
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$Port/")
$listener.Prefixes.Add("http://127.0.0.1:$RosterPort/")
try { $listener.Start() } catch {
    # 名單的固定 port 被占用（例如開了兩個童童醫師助手）：照樣啟動，只是這個視窗不提供名單
    $listener = New-Object System.Net.HttpListener
    $listener.Prefixes.Add("http://127.0.0.1:$Port/")
    $listener.Start(); $RosterPort = 0
}
$Url = "http://127.0.0.1:$Port/?t=$Token"
$IndexFile = Join-Path $PSScriptRoot 'index.html'
if ($NoBrowser) { Write-Host $Url }
else {
    $exe = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
             "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe") |
           Where-Object { Test-Path $_ } | Select-Object -First 1
    # 預設開精簡版面（一步一顆按鈕），視窗小小的；網頁切到完整版面時會自己放大
    if ($exe) { Start-Process $exe "--app=$Url --window-size=460,680" } else { Start-Process $Url }
}

# 紀錄檔：只記啟動、結束原因和錯誤（不記病人資料），在暫存資料夾外面，關掉後還查得到上一次為什麼結束
$ServerLog = Join-Path $env:TEMP '童童醫師助手.log'
function Write-ServerLog([string]$Msg) { try { [IO.File]::AppendAllText($ServerLog, ('{0:yyyy-MM-dd HH:mm:ss}  {1}{2}' -f (Get-Date), $Msg, [Environment]::NewLine), $Utf8) } catch {} }
Write-ServerLog "啟動（PID $PID，port $Port）"

# 什麼時候結束：網頁關掉時會通知（/api/bye），5 秒內沒有重新整理就結束；
# 沒收到通知時，心跳斷了 10 分鐘才結束（Chrome 會把背景視窗的計時器放慢到約一分鐘一次，太短會誤判成關掉）
$started = Get-Date; $lastSeen = $null; $byeAt = $null
try {
    while ($true) {
        $wait = $listener.GetContextAsync()
        while (-not $wait.Wait(1000)) {
            $now = Get-Date
            $reason = if ($byeAt -and ($now - $byeAt).TotalSeconds -gt 5) { '視窗已關閉' }
                      elseif ($lastSeen -and ($now - $lastSeen).TotalMinutes -gt 10) { '10 分鐘沒有心跳' }
                      elseif (-not $lastSeen -and ($now - $started).TotalMinutes -gt 2) { '開了 2 分鐘都沒有連上' }
            if ($reason -and -not (Test-TaskRunning)) { Write-ServerLog "結束：$reason"; return }
        }
        try { $ctx = $wait.Result } catch { Write-ServerLog "接收請求失敗：$($_.Exception.Message)"; continue }
        try {
            $req = $ctx.Request
            $path = $req.Url.AbsolutePath
            if ($RosterPort -and $req.Url.Port -eq $RosterPort) {
                # 名單 port：只回 CDP／EIP 兩個網站（CORS），要帶自訂標頭（別的網站送不過預檢，改不了名單）
                $origin = [string]$req.Headers['Origin']
                if ($req.Headers['Host'] -ne "127.0.0.1:$RosterPort" -or $origin -notin $RosterOrigins -or $path -notlike '/roster*') { Send $ctx 403 '' 'text/plain'; continue }
                $h = $ctx.Response.Headers
                $h['Access-Control-Allow-Origin'] = $origin; $h['Vary'] = 'Origin'
                if ($req.HttpMethod -eq 'OPTIONS') {
                    $h['Access-Control-Allow-Methods'] = 'GET, POST'; $h['Access-Control-Allow-Headers'] = 'X-Roster, Content-Type'
                    $h['Access-Control-Allow-Private-Network'] = 'true'; $h['Access-Control-Max-Age'] = '600'
                    Send $ctx 204 '' 'text/plain'; continue
                }
                if ($req.Headers['X-Roster'] -ne '1') { Send $ctx 403 @{ error = '缺少標頭' }; continue }
                $res = Invoke-Roster $ctx "$($req.HttpMethod) $path" $origin
                if ($null -eq $res) { Send $ctx 404 @{ error = '沒有這個功能' } } else { Send $ctx 200 $res }
                continue
            }
            if ($req.Headers['Host'] -ne $HostOk) { Send $ctx 403 '' 'text/plain'; continue }   # 擋 DNS rebinding
            if ($path -eq '/' -and $req.HttpMethod -eq 'GET') {
                if ($req.QueryString['t'] -ne $Token) { Send $ctx 403 '請點「童童醫師助手.cmd」開啟。' 'text/plain; charset=utf-8'; continue }
                Send $ctx 200 ([IO.File]::ReadAllBytes($IndexFile)) 'text/html; charset=utf-8'; continue
            }
            if ($path -notlike '/api/*') { Send $ctx 404 '' 'text/plain'; continue }
            # 視窗關掉時網頁用 sendBeacon 通知；它不能帶自訂標頭，所以這一個用網址上的通關碼
            if ($path -eq '/api/bye' -and $req.HttpMethod -eq 'POST' -and $req.QueryString['t'] -eq $Token) { $byeAt = Get-Date; Send $ctx 200 @{ ok = $true }; continue }
            # 別的網頁不能呼叫：要帶自訂標頭（跨網站會被瀏覽器的預檢擋下，伺服器也不回 CORS）
            if ($req.Headers['X-Token'] -ne $Token) { Send $ctx 403 @{ error = '通關碼不對' }; continue }
            $lastSeen = Get-Date; $byeAt = $null   # 重新整理後的新請求：取消剛才的關閉通知
            $res = Invoke-Api $ctx "$($req.HttpMethod) $path"
            if ($null -eq $res) { Send $ctx 404 @{ error = '沒有這個功能' } } else { Send $ctx 200 $res }
        } catch {
            if ($ctx.Request.Url.AbsolutePath -eq '/api/state') { Write-ServerLog "讀取狀態失敗：$($_.Exception.Message)" }
            try { Send $ctx 400 @{ error = $_.Exception.Message } } catch {}
        } finally { $lastSeen = if ($lastSeen) { Get-Date } else { $null } }   # 長的請求（更新、讀病人）做完才開始算閒置
    }
} catch {
    Write-ServerLog "意外結束：$($_.Exception.Message)"; throw
} finally {
    $listener.Stop()
    if (Test-TaskRunning) { [IO.File]::WriteAllText($ControlFile, 'stop'); $null = $Task.Proc.WaitForExit(15000) }
    Remove-Item $WorkDir -Recurse -Force -ErrorAction SilentlyContinue
}
