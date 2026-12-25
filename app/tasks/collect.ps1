#Requires -Version 5.1
<#
  背景工作：收集寫入院病歷要給 AI 的病人資料，連同提示詞一起放進剪貼簿（只讀取，不修改任何系統資料）
    powershell -STA -ExecutionPolicy Bypass -File tasks\collect.ps1 [-PromptFile <txt>] [-WorkDir <dir>]

  資料來源（都從住院醫囑系統目前的病人）：
    基本資料    「病人基本資料」的性別；年齡由出生日期（民國年/月/日）計算
    手術紀錄    Alt+V → O 開「手術歷程」，讀 Preoperative Diagnosis（pnOpr01）與 Operation（pnOpr04 的下面那格）；
                沒有手術時系統會跳訊息框，按 Enter 關掉後略過
    門急診紀錄  Alt+4 開「門急診就醫管理系統」（已開著同一位病人就直接用）。左側清單最新在最上面：
                最上面一筆是今天的急診就用它；不是的話勾「本科」篩選，取本科最新一筆。讀右側全文（去掉病歷號、姓名）
  -GenLab：收集完不複製，改走院內 AI（需要住院醫囑系統開在「入院記錄」）：
                入院記錄 → AI輔助 → 模擬出題 → 六個月內 → 匯入GMR，再呼叫 GenLab 後台，
                以收集到的資料為 User Input、用 -PromptName 提示詞執行 AI 摘要，結果寫進 <WorkDir>\adm-result.txt 給網頁匯入（見 lib\genlab.ps1）
  進度寫到 <WorkDir>\run.log（LOG / STATE / PLAN / ITEM），格式同 admission.ps1。
#>
param(
    [string]$PromptFile = '',
    [switch]$GenLab,
    [string]$PromptName = 'AI_ADM',
    [string]$Chart = '',
    [string[]]$BridgeUrls = @('http://127.0.0.1:8080', 'https://wpb005.tail54a813.ts.net', 'https://wpb128.tail54a813.ts.net', 'https://wpb265.tail54a813.ts.net', 'https://wpi018.tail54a813.ts.net'),
    [string]$WorkDir = (Join-Path $env:TEMP '童童醫師助手-手動'),
    [string]$SettingsB64 = ''   # 童童醫師助手統一會傳，這支用不到
)
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot
. (Join-Path $Root 'lib\moclient.ps1')
. (Join-Path $Root 'lib\genlab.ps1')
. (Join-Path $Root 'lib\psh-builder.ps1')
if (-not (Test-Path $WorkDir)) { New-Item -ItemType Directory -Force $WorkDir | Out-Null }
$RunLog = Join-Path $WorkDir 'run.log'
$Utf8 = New-Object Text.UTF8Encoding $false
function Emit([string]$Type, [string]$Payload) {
    for ($i = 0; $i -lt 5; $i++) { try { [IO.File]::AppendAllText($RunLog, "$Type`t$Payload`r`n", $Utf8); break } catch { Start-Sleep -Milliseconds 50 } }
    Write-Host "$Type`t$Payload"
}
function Log([string]$Msg) { Emit 'LOG' ('{0:HH:mm:ss}  {1}' -f [DateTime]::Now, $Msg) }
$Steps = if ($GenLab) { @('基本資料', '手術紀錄', '門急診紀錄', '匯入GMR', 'AI 摘要') } else { @('基本資料', '手術紀錄', '門急診紀錄', '複製到剪貼簿') }
# 院內 AI 的結果寫進暫存檔給網頁讀，不動剪貼簿：背景執行時使用者可能正在複製別的東西
function Save-AiResult([string]$Text) { [IO.File]::WriteAllText((Join-Path $WorkDir 'adm-result.txt'), ($Text -replace "`r?`n", "`r`n"), $Utf8) }
function Step([int]$I, [string]$State, [string]$Msg = '') { Emit 'ITEM' "$I`t$State`t$Msg" }

if (-not ('CollectW32' -as [type])) {
Add-Type @"
using System; using System.Runtime.InteropServices;
public class CollectW32 { [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, int m, IntPtr w, IntPtr l); }
"@
}
$Walker = [System.Windows.Automation.TreeWalker]::RawViewWalker
function Find-Desc($El, [string]$Cls, [string]$Name = $null) {
    $c = New-Object System.Windows.Automation.PropertyCondition($MoAE::ClassNameProperty, $Cls)
    if ($Name -ne $null -and $Name -ne '') { $c = New-Object System.Windows.Automation.AndCondition($c, (New-Object System.Windows.Automation.PropertyCondition($MoAE::NameProperty, $Name))) }
    $El.FindAll('Descendants', $c)
}
function Get-ActiveMdi { [MoW32]::SendMessage($MdiH, 0x229, [IntPtr]::Zero, [IntPtr]::Zero) }   # WM_MDIGETACTIVE
function Send-MoShortcut([string]$K1, [string]$K2 = '') {
    Set-MoFront
    if (-not $MoFrontOk) { throw '住院醫囑系統叫不到最前面，請先點一下住院醫囑系統視窗再試一次。' }
    Send-MoKeys $K1; Start-Sleep -Milliseconds 400
    if ($K2) { Send-MoKeys $K2 }
}

# ── 年齡：民國年可能只有兩位數（79/05/12），超過 100 歲不合理時當成民國 1xx 年 ──
function Get-AgeText([string]$Birth) {
    $m = [regex]::Match($Birth, '^(\d{2,3})/(\d{1,2})/(\d{1,2})$'); if (-not $m.Success) { return '' }
    $y = [int]$m.Groups[1].Value; $now = Get-Date
    if ($m.Groups[1].Value.Length -le 2 -and ($y + 100 + 1911) -le $now.Year) { $y += 100 }
    try { $b = Get-Date -Year ($y + 1911) -Month ([int]$m.Groups[2].Value) -Day ([int]$m.Groups[3].Value) } catch { return '' }
    $months = ($now.Year - $b.Year) * 12 + $now.Month - $b.Month; if ($now.Day -lt $b.Day) { $months-- }
    if ($months -ge 12) { return "$([math]::Floor($months / 12)) 歲" }
    if ($months -ge 1) { return "$months 個月" }
    "$([int]($now.Date - $b.Date).TotalDays) 天"
}

try {
    $prompt = if ($PromptFile -and (Test-Path $PromptFile)) { [IO.File]::ReadAllText($PromptFile, $Utf8) } else { '' }
    if ($GenLab -and -not $prompt.Trim()) {
        $builtinAdm = Get-DefaultFile $Root 'ai-adm-prompt.txt'
        if (Test-Path $builtinAdm) { $prompt = [IO.File]::ReadAllText($builtinAdm, $Utf8) }
    }

    # ── 優先走 HIS Bridge（純 DCOM 抓近 60 天 Lab + Image/病理 + 手術 + OS21 + NPCLIENT 護理評估）→ 直連 GMR ──
    $chartNo = $Chart.Trim()
    if (-not $chartNo) {
        $frameProbe = $MoAE::RootElement.FindFirst('Children', (New-Object System.Windows.Automation.PropertyCondition($MoAE::ClassNameProperty, 'TfmMosysfrm')))
        if ($frameProbe) {
            $ptProbe = Get-MoPatient $frameProbe
            if ($ptProbe -and $ptProbe.Chart) { $chartNo = [string]$ptProbe.Chart }
        }
    }
    $bridgeOk = $false
    $bundle = $null
    $lastBridgeErr = ''
    if ($chartNo -and $BridgeUrls -and $BridgeUrls.Count -gt 0) {
        $StepsBridge = if ($GenLab) { @('HIS Bridge 擷取資料', '直連 GMR 生成') } else { @('HIS Bridge 擷取資料', '複製到剪貼簿') }
        Emit 'PLAN' (ConvertTo-Json -Compress -InputObject $StepsBridge)
        Emit 'STATE' 'running'
        Step 0 running
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        foreach ($bUrl in $BridgeUrls) {
            if (-not $bUrl) { continue }
            $base = $bUrl.TrimEnd('/')
            # 先以 2.5 秒快速探測該節點是否有開機，避免離線節點卡等 45 秒
            try {
                $ping = [Net.HttpWebRequest]::Create("$base/api/auth")
                $ping.Proxy = $null; $ping.Timeout = 2500; $ping.ReadWriteTimeout = 2500
                $pr = $ping.GetResponse(); $pr.Close()
            } catch {
                Log "HIS Bridge（$base）未啟動或無回應，略過…"
                continue
            }
            try {
                $qChart = [Uri]::EscapeDataString($chartNo)
                $req = [Net.HttpWebRequest]::Create("$base/api/mo/admission-bundle?chart=$qChart&days=60")
                $req.Proxy = $null; $req.Timeout = 60000; $req.ReadWriteTimeout = 60000
                Log "透過 HIS Bridge（$base）擷取病歷號 $chartNo 近 60 天完整資料…"
                $resp = $req.GetResponse()
                $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
                try { $bundle = $sr.ReadToEnd() | ConvertFrom-Json } finally { $sr.Close(); $resp.Close() }
                if ($bundle -and $bundle.clinicalText) { $bridgeOk = $true; break }
                $lastBridgeErr = '回傳的 clinicalText 為空'
                Log "HIS Bridge（$base）回傳資料為空，嘗試下一個節點…"
                continue
            } catch {
                $lastBridgeErr = $_.Exception.Message
                Log "HIS Bridge（$base）擷取失敗：$lastBridgeErr，嘗試下一個節點…"
                continue
            }
        }
        if (-not $bridgeOk) {
            if ($GenLab) {
                throw $(if ($lastBridgeErr) { "HIS Bridge 擷取失敗：$lastBridgeErr" } else { '找不到運行中的 HIS Bridge（本機 127.0.0.1:8080 或 wpb005），請先啟動 HIS Bridge 後再試。' })
            }
            Log '所有 HIS Bridge 節點皆無法連線，自動改用住院醫囑系統畫面擷取…'
        }
    }

    if ($bridgeOk) {
        $st = $bundle.stats
        $summaryMsg = "護理評估 $($st.npAssessmentFields) 欄 / 手術 $($st.surgeries) / OS21 $($st.os21) / Lab $($st.labs) / 檢查影像病理 $($st.exams)"
        Step 0 ok $summaryMsg
        Log "HIS Bridge 完成（$($bundle.elapsedMs) ms）：$summaryMsg"
        if ($bundle.npAssessment) {
            $npMeta = [ordered]@{
                chart         = $chartNo
                maritalStatus = if ($bundle.npAssessment.maritalStatus) { [string]$bundle.npAssessment.maritalStatus } else { '' }
                residence     = if ($bundle.npAssessment.residence)     { [string]$bundle.npAssessment.residence }     else { '' }
                caregivers    = if ($bundle.npAssessment.caregivers)    { (@($bundle.npAssessment.caregivers) -join '、') } else { '' }
            }
            Emit 'META' (ConvertTo-Json -Compress -InputObject $npMeta)
        }
        if ($GenLab) {
            Step 1 running
            Log "直連院內 GMR（/upload_his_data）生成入院病歷，約需 15–25 秒…"
            $res = Invoke-GenLabDirect ([string]$bundle.clinicalText) $PromptName $prompt
            if (-not $res.Trim()) { throw '院內 AI 沒有產生內容。' }
            $res = Merge-PshIntoAdmissionNote $res $bundle $Root
            Save-AiResult $res
            Step 1 ok "$($res.Length) 字"
            Log "完成，院內 AI 已透過 HIS Bridge + GMR 產生入院病歷（$($res.Length) 字）。"
            Emit 'STATE' 'done'
            return
        } else {
            Step 1 running
            $text = $prompt + [string]$bundle.clinicalText
            [System.Windows.Forms.Clipboard]::SetText(($text -replace "`r?`n", "`r`n"))
            Step 1 ok "$($text.Length) 字"
            Log "完成，已複製提示詞與 HIS Bridge 完整資料（$($text.Length) 字）。"
            Emit 'STATE' 'done'
            return
        }
    }

    Emit 'PLAN' (ConvertTo-Json -Compress -InputObject $Steps)
    Emit 'STATE' 'running'

    # 住院醫囑系統主視窗（一個病人一個）
    $frame = $MoAE::RootElement.FindFirst('Children', (New-Object System.Windows.Automation.PropertyCondition($MoAE::ClassNameProperty, 'TfmMosysfrm')))
    if (-not $frame) { throw '找不到住院醫囑系統，請先開啟病人。' }
    $script:MoTop = $frame; $script:MoTopH = [IntPtr]$frame.Current.NativeWindowHandle
    $script:MoPidCond = New-Object System.Windows.Automation.PropertyCondition($MoAE::ProcessIdProperty, [int]$frame.Current.ProcessId)
    $script:MdiH = [IntPtr]$frame.FindFirst('Children', (New-Object System.Windows.Automation.PropertyCondition($MoAE::ClassNameProperty, 'MDIClient'))).Current.NativeWindowHandle
    $pt = Get-MoPatient $frame
    if (-not $pt.Chart) { throw '住院醫囑系統讀不到病人，請先開啟病人。' }
    if ($GenLab) {   # 匯入GMR 要從入院記錄的工具列進去，先確認有開，免得收集完才失敗
        $admForm = $frame.FindFirst('Descendants', (New-Object System.Windows.Automation.PropertyCondition($MoAE::ClassNameProperty, 'TfmMoadmnot')))
        if (-not $admForm) { throw '住院醫囑系統沒有開「入院記錄」，請先開啟後再試一次。' }
    }
    Log "病人病歷號 $($pt.Chart)，開始收集（執行中請勿操作滑鼠與鍵盤）"
    $out = New-Object System.Text.StringBuilder

    # 0 基本資料
    Step 0 running
    $gb = @(Find-Desc $frame 'TGroupBox' '病人基本資料')[0]
    $eds = @(); $c = $Walker.GetFirstChild($gb)
    while ($c) { if ($c.Current.ClassName -eq 'TDBEdit') { $r = $c.Current.BoundingRectangle; $eds += [pscustomobject]@{ T = [int]$r.Y; L = [int]$r.X; V = $c.Current.Name.Trim() } }; $c = $Walker.GetNextSibling($c) }
    $sex = ($eds | Where-Object { $_.V -in '男', '女' } | Select-Object -First 1).V
    $birth = ($eds | Where-Object { $_.V -match '^\d{2,3}/\d{1,2}/\d{1,2}$' } | Select-Object -First 1).V
    $age = Get-AgeText $birth
    [void]$out.AppendLine('【基本資料】')
    [void]$out.AppendLine("年齡：$(if ($age) { $age } else { '（讀不到）' })；性別：$(if ($sex) { $sex } else { '（讀不到）' })")
    Step 0 $(if ($age -and $sex) { 'ok' } else { 'fail' }) "$age $sex".Trim()

    # 1 手術紀錄
    Step 1 running
    Send-MoShortcut '%v' 'o'
    $op = $null; $popMsg = ''
    for ($i = 0; $i -lt 32; $i++) {
        Start-Sleep -Milliseconds 250
        $msgBox = @(Get-MoPopups | Where-Object { $_.Cls -eq '#32770' })
        if ($msgBox.Count) { $popMsg = Close-MoMessages; break }
        $a = Get-ActiveMdi
        if ($a -ne [IntPtr]::Zero) { $ae = $MoAE::FromHandle($a); if ($ae.Current.ClassName -eq 'TfmMooprrpt') { $op = $ae; break } }
    }
    if ($op) {
        Start-Sleep -Milliseconds 800   # 等資料載入
        $pre = @(Find-Desc $op 'TPanel' 'pnOpr01' | ForEach-Object { @(Find-Desc $_ 'TDBMemo') }) | Select-Object -First 1
        $opn = @(Find-Desc $op 'TPanel' 'pnOpr04') | Sort-Object { $_.Current.BoundingRectangle.Y } | Select-Object -Last 1   # 同名兩格：上面是 Pre OP Planning，下面是 Operation
        $opm = if ($opn) { @(Find-Desc $opn 'TDBMemo')[0] } else { $null }
        $preT = if ($pre) { [MoW32]::Text([IntPtr]$pre.Current.NativeWindowHandle).Trim() } else { '' }
        $opT = if ($opm) { [MoW32]::Text([IntPtr]$opm.Current.NativeWindowHandle).Trim() } else { '' }
        if ($preT -or $opT) {
            [void]$out.AppendLine(); [void]$out.AppendLine('【手術紀錄】')
            if ($preT) { [void]$out.AppendLine('Preoperative Diagnosis:'); [void]$out.AppendLine($preT) }
            if ($opT) { [void]$out.AppendLine('Operation:'); [void]$out.AppendLine($opT) }
            Step 1 ok '已讀取術前診斷與術式'
        } else { Step 1 skip '手術紀錄沒有內容' }
    } elseif ($popMsg) { Step 1 skip "沒有手術紀錄（系統訊息：$popMsg）" }
    else { Step 1 skip '沒有開出手術紀錄，略過' }

    # 2 門急診紀錄
    Step 2 running
    $today = (Get-Date).ToString('yyyy/MM/dd', [Globalization.CultureInfo]::InvariantCulture)   # 這台電腦的日期格式是民國年，門急診系統顯示西元年
    function Find-Viewer {
        foreach ($p in @(Get-Process -Name osqrycli -ErrorAction SilentlyContinue)) {
            $pc = New-Object System.Windows.Automation.PropertyCondition($MoAE::ProcessIdProperty, [int]$p.Id)
            foreach ($t in $MoAE::RootElement.FindAll('Children', $pc)) {
                $v = $t.FindFirst('Descendants', (New-Object System.Windows.Automation.PropertyCondition($MoAE::ClassNameProperty, 'TfmOsviewer')))
                if (-not $v) { continue }
                $re = @(Find-Desc $v 'TRichEdit')[0]; $grid = @(Find-Desc $v 'TDBGrid')[0]; $ck = @(Find-Desc $v 'TCheckBox' '本科')[0]
                if (-not ($re -and $grid)) { continue }
                $txt = [MoW32]::Text([IntPtr]$re.Current.NativeWindowHandle)
                if ($txt -match "病歷號:\s*$([regex]::Escape($pt.Chart))\b") {
                    return @{ Re = [IntPtr]$re.Current.NativeWindowHandle; Grid = [IntPtr]$grid.Current.NativeWindowHandle; Ck = $(if ($ck) { [IntPtr]$ck.Current.NativeWindowHandle } else { [IntPtr]::Zero }) }
                }
            }
        }
        $null
    }
    $vw = Find-Viewer
    if (-not $vw) {
        Log '開啟門急診就醫管理系統（Alt+4），載入需要一點時間…'
        # 從住院醫囑系統的病人主畫面按 Alt+4
        $ipd = $frame.FindFirst('Descendants', (New-Object System.Windows.Automation.PropertyCondition($MoAE::ClassNameProperty, 'TfmMoipdfrm')))
        if ($ipd) { [void](Set-MoMdiActive ([IntPtr]$ipd.Current.NativeWindowHandle)) }
        Send-MoShortcut '%4'
        for ($i = 0; $i -lt 60 -and -not $vw; $i++) { Start-Sleep -Milliseconds 500; $vw = Find-Viewer }
    }
    if (-not $vw) { Step 2 fail '門急診就醫管理系統沒有開出這位病人，請手動按 Alt+4 開啟後再試一次' }
    else {
        function Get-Visit { $t = [MoW32]::Text($vw.Re); $m = [regex]::Match($t, '科別:\s*(\S+).*?(\d{4}/\d{2}/\d{2})'); @{ Text = $t; Dept = $m.Groups[1].Value; Date = $m.Groups[2].Value } }
        function Send-GridKey([int]$Vk, [int]$Times = 1) { for ($k = 0; $k -lt $Times; $k++) { [void][CollectW32]::PostMessage($vw.Grid, 0x100, [IntPtr]$Vk, [IntPtr]1); [void][CollectW32]::PostMessage($vw.Grid, 0x101, [IntPtr]$Vk, [IntPtr]0xC0000001) }; Start-Sleep -Milliseconds 1500 }
        function Move-Top { Send-GridKey 0x28; Send-GridKey 0x21 5 }   # 先下一筆再 PageUp 到最上面，確保右側內容跟著更新
        $isChecked = { if ($vw.Ck -ne [IntPtr]::Zero) { [int][MoW32]::SendMessage($vw.Ck, 0xF0, [IntPtr]::Zero, [IntPtr]::Zero) } else { -1 } }   # BM_GETCHECK 只是查詢
        # 切換本科：BM_CLICK 會讓系統重新讀資料，用 PostMessage 排進佇列，等勾選狀態真的改變
        function Switch-Dept { $was = & $isChecked; [void][MoW32]::PostMessage($vw.Ck, 0xF5, [IntPtr]::Zero, [IntPtr]::Zero); for ($t = 0; $t -lt 30 -and (& $isChecked) -eq $was; $t++) { Start-Sleep -Milliseconds 200 }; Start-Sleep -Milliseconds 1500 }
        $ck0 = & $isChecked
        if ($ck0 -eq 1) { Switch-Dept }   # 先取消本科，看全部的最新一筆
        Move-Top; $v = Get-Visit; $src = ''
        if ($v.Dept -match '^急' -and $v.Date -eq $today) { $src = '今天急診' }
        elseif ($vw.Ck -ne [IntPtr]::Zero) {
            Switch-Dept   # 勾本科
            Move-Top; $v = Get-Visit; $src = '本科最新一筆'
        } else { $src = '最新一筆（找不到「本科」勾選框）' }
        if ((& $isChecked) -ne $ck0 -and $ck0 -ge 0) { Switch-Dept }   # 本科勾選恢復原狀
        # 第一行的病歷號、姓名不給 AI
        $body = ($v.Text -replace '病歷號:\s*\S+\s*', '' -replace '姓名:\s*\S+\s*', '').Trim()
        [void]$out.AppendLine(); [void]$out.AppendLine("【門急診紀錄】（$src：$($v.Dept) $($v.Date)）"); [void]$out.AppendLine($body)
        Step 2 ok "$src：$($v.Dept) $($v.Date)"
    }

    if ($GenLab) {
        # 3 匯入GMR → 4 GenLab AI 摘要
        Step 3 running
        $id = Invoke-MoGmrImport $admForm { param($m) Log $m }
        Step 3 ok '已匯入 GMR'
        Step 4 running
        Log "院內 AI 以「$PromptName」提示詞產生中，約需 20 秒…"
        $res = Invoke-GenLabSummary $id $out.ToString().TrimEnd() $PromptName
        if (-not $res.Trim()) { throw '院內 AI 沒有產生內容。' }
        Save-AiResult $res
        Step 4 ok "$($res.Length) 字"
        Log "完成，院內 AI 已產生入院病歷（$($res.Length) 字）。"
        Emit 'STATE' 'done'
        return
    }

    # 3 複製
    Step 3 running
    $text = $prompt + $out.ToString().TrimEnd()
    [System.Windows.Forms.Clipboard]::SetText(($text -replace "`r?`n", "`r`n"))
    Step 3 ok "$($text.Length) 字"
    Log "完成，已複製提示詞與病人資料（$($text.Length) 字）。請貼到 AI，複製 AI 的回覆後按「從剪貼簿匯入」。"
    Emit 'STATE' 'done'
} catch {
    Log "✗ 錯誤：$($_.Exception.Message)"
    Emit 'STATE' 'error'
}
