# Core automation functions for OS99, Consent Forms (1, 2, 3, 4, 6), and NS51 Self-Pay

function Map-AnesthesiaKey {
    param([string]$RawLabel)
    $t = ($RawLabel + '').Trim().ToUpperInvariant()
    # 先比 IVGA、MASK（都含 GA），其他縮寫前後不能再接字母
    if ($t -match 'I\.?V\.?\s*G\.?A|INTRAVENOUS')              { return 'IVGA' }
    if ($t -match 'MASK')                                      { return 'MASK' }
    if ($t -match '(?<![A-Z])G\.?A(?![A-Z])|GENERAL')           { return 'GA' }
    if ($t -match '(?<![A-Z])L\.?A(?![A-Z])|LOCAL')             { return 'LA' }
    if ($t -match '(?<![A-Z])S\.?A(?![A-Z])|SPINAL')            { return 'SA' }
    if ($t -match '(?<![A-Z])E\.?A(?![A-Z])|EPIDURAL')          { return 'EA' }
    if ($t -match '(?<![A-Z])N\.?B(?![A-Z])|NERVE')             { return 'NB' }
    if ($t -match '(?<![A-Z])H\.?S(?![A-Z])')                   { return 'HS' }
    if ($t -match '(?<![A-Z])S\.?B(?![A-Z])|STAND\s*-?\s*BY')   { return 'SB' }
    return ''   # 讀不到或認不得：不猜，由使用者自己選
}

function Get-AnesthesiaCheckboxLabel {
    param([string]$Key, [int]$FormNum)
    # Form 3 uses 'Nerve Block：', Form 4 has typo 'Nerver Block：'
    switch ($Key) {
        'GA'   { return 'General Anesthesia' }
        'LA'   { return 'Local Anesthesia' }
        'MASK' { return 'Mask General Anesthesia' }
        'IVGA' { return 'Intravenous General Anesthesia' }
        'SA'   { return 'Spinal Anesthesia' }
        'EA'   { return 'Epidural Anesthesia' }
        'NB'   { if ($FormNum -eq 4) { return 'Nerver Block' } else { return 'Nerve Block' } }
        'SB'   { return 'Standby' }
        default { return '' }
    }
}

function Write-FormWarning {
    param([string]$Msg)
    if (Get-Command Add-Log -ErrorAction SilentlyContinue) { Add-Log "⚠ $Msg" }
}

function Set-FormText {
    param($Ctrl, [string]$Text)
    if (-not [Os99Win32]::PasteEditText($Ctrl.Hwnd, $Text)) {
        Write-FormWarning "欄位未確認填入「$Text」，請人工核對。"
    }
}

function Set-FormChecked {
    param($Ctrl)
    if (-not [Os99Win32]::EnsureChecked($Ctrl.Hwnd, $true)) {
        Write-FormWarning "選項「$($Ctrl.Text)」未確認勾選，請人工核對。"
    }
}

function Find-FirstWindowByClass {
    param([string]$ClassName, [bool]$VisibleOnly = $false)
    $list = [Os99Win32]::FindTopWindowsByClass($ClassName, $VisibleOnly)
    if ($list -and $list.Count -gt 0) { return $list[0] }
    return [IntPtr]::Zero
}

function Read-Os99PatientChart {
    param([IntPtr]$MainHwnd, [array]$AllChildren = $null)
    if (-not $AllChildren) { $AllChildren = [Os99Win32]::EnumChildren($MainHwnd, $false) }
    $opdForm = $AllChildren | Where-Object { $_.ClassName -eq 'TfmOsopdfrm' } | Select-Object -First 1
    if ($opdForm) {
        $opdCtrls = [Os99Win32]::EnumChildren($opdForm.Hwnd, $false)
        # 1. 「患者基本資料」區塊左上角第一個 TDBEdit (dbeChart)：從看診一覽表點進來的病人都填在這裡
        $gbPt = $opdCtrls | Where-Object { $_.ClassName -eq 'TGroupBox' -and $_.Text.Trim() -eq '患者基本資料' } | Select-Object -First 1
        if ($gbPt) {
            $dbEdits = @([Os99Win32]::EnumChildren($gbPt.Hwnd, $false) | Where-Object { $_.ClassName -eq 'TDBEdit' } | Sort-Object @{ Expression = { [int](($_.Top - $gbPt.Top) / 12) } }, @{ Expression = { $_.Left - $gbPt.Left } })
            if ($dbEdits.Count -gt 0 -and $dbEdits[0].Text.Trim() -match '^\d{4,8}$') {
                return $dbEdits[0].Text.Trim()
            }
        }
        # 2. 備援：看診一覽表上方病歷號搜尋框 edChart
        $chartEdit = $opdCtrls | Where-Object { $_.ClassName -eq 'TEdit' -and $_.Width -ge 50 -and $_.Text.Trim() -match '^\d{4,8}$' } | Sort-Object Top, Left | Select-Object -First 1
        if ($chartEdit) { return $chartEdit.Text.Trim() }
    }
    # 3. 備援：主視窗上方病歷號標籤 dbtChart
    $topChart = [Os99Win32]::ReadVclFieldText($MainHwnd, 'lbChart', '病歷號', 'dbtChart')
    if ($topChart -and $topChart.Trim() -match '^\d{4,8}$') { return $topChart.Trim() }
    return ''
}

function Read-Os99Context {
    $main = Find-FirstWindowByClass -ClassName 'TfmOssysfrm' -VisibleOnly $false
    if ($main -eq [IntPtr]::Zero) {
        throw '找不到 OS99，請先開啟該病人的「手術通知」。'
    }
    $children = [Os99Win32]::EnumChildren($main, $true)
    $oprForm = $children | Where-Object { $_.ClassName -eq 'TfmOsoprsht' } | Select-Object -First 1
    if (-not $oprForm) {
        throw 'OS99 沒有開在「手術通知」，請先開啟該病人的手術通知。'
    }

    $oprCtrls = [Os99Win32]::EnumChildren($oprForm.Hwnd, $true)

    # Read 3 TDBMemo controls sorted top-to-bottom: Diagnosis, Procedure, Remark
    $memos = @($oprCtrls | Where-Object { $_.ClassName -eq 'TDBMemo' -and $_.Width -gt 200 } | Sort-Object Top)
    $diag   = if ($memos.Count -ge 1) { $memos[0].Text.Trim() } else { '' }
    $proc   = if ($memos.Count -ge 2) { $memos[1].Text.Trim() } else { '' }
    $remark = if ($memos.Count -ge 3) { $memos[2].Text.Trim() } else { '' }

    # Anesthesia radio (TGroupButton with Checked == 1)
    $anesBtn = $oprCtrls | Where-Object { $_.ClassName -eq 'TGroupButton' -and $_.Checked -eq 1 } | Select-Object -First 1
    $anesRaw = if ($anesBtn) { $anesBtn.Text.Trim() } else { '' }
    $anesKey = Map-AnesthesiaKey $anesRaw

    # Surgery type radio (常規手術 / 急診手術)
    $typeBtn = $oprCtrls | Where-Object { $_.ClassName -eq 'TRadioButton' -and $_.Checked -eq 1 } | Select-Object -First 1
    $surgType = if ($typeBtn) { $typeBtn.Text.Trim() } else { '常規手術' }

    # Patient chart number from TfmOsopdfrm (患者基本資料 dbeChart / edChart) or main header dbtChart
    $chart = Read-Os99PatientChart -MainHwnd $main -AllChildren ([Os99Win32]::EnumChildren($main, $false))

    return [PSCustomObject]@{
        chart          = $chart
        diagnosis      = $diag
        procedure      = $proc
        remark         = $remark
        anesthesiaRaw  = $anesRaw
        anesthesiaKey  = $anesKey
        isLA           = ($anesKey -eq 'LA')
        surgeryType    = $surgType
        oprHwnd        = $oprForm.Hwnd.ToInt64()
        mainHwnd       = $main.ToInt64()
    }
}

# 填每一張表單前重讀手術通知，跟讀取時比對是不是同一位病人；不同或讀不到就丟出原因，不往下填
#   有病歷號就比病歷號；讀不到病歷號時改比手術通知的診斷與術式原文
function Assert-Os99SamePatient {
    param([string]$Chart, [string]$Diagnosis, [string]$Procedure)
    try { $now = Read-Os99Context } catch { throw "讀不到手術通知，無法確認是不是同一位病人，沒有填寫。請開啟該病人的手術通知，重新讀取後再填。（$($_.Exception.Message)）" }
    $same = if ($Chart -and $now.chart) { $Chart.TrimStart('0') -eq $now.chart.TrimStart('0') }
            else { $now.diagnosis -eq $Diagnosis -and $now.procedure -eq $Procedure }
    if (-not $same) {
        $who = if ($now.chart) { "病歷號 $($now.chart)" } else { '另一份手術通知' }
        throw "OS99 現在開的是$who，跟讀取時的病人（$(if ($Chart) { $Chart } else { '讀不到病歷號' })）不同，沒有填寫。請切回原病人，或重新讀取手術通知。"
    }
}

function Open-ConsentMenu {
    $existing = Find-FirstWindowByClass -ClassName 'TfmOsargfrm' -VisibleOnly $true
    if ($existing -ne [IntPtr]::Zero) {
        [Os99Win32]::BringToFront($existing)
        Start-Sleep -Milliseconds 200
        return $existing
    }

    $main = Find-FirstWindowByClass -ClassName 'TfmOssysfrm' -VisibleOnly $false
    if ($main -eq [IntPtr]::Zero) { throw '找不到 OS99 主視窗。' }

    $children = [Os99Win32]::EnumChildren($main, $true)
    $oprForm = $children | Where-Object { $_.ClassName -eq 'TfmOsoprsht' } | Select-Object -First 1
    if (-not $oprForm) { throw '找不到 OS99 手術通知視窗。' }

    [Os99Win32]::ActivateMdiChild($main, $oprForm.Hwnd)
    Start-Sleep -Milliseconds 120

    # 優先直接對工具列送出「同意/說明書」按鈕點擊（不受浮動視窗遮擋、也不移動滑鼠）
    if ([Os99Win32]::ClickVclSpeedButton($oprForm.Hwnd, 'sbHelpIndex', '同意')) {
        for ($i = 0; $i -lt 12; $i++) {
            Start-Sleep -Milliseconds 150
            $menu = Find-FirstWindowByClass -ClassName 'TfmOsargfrm' -VisibleOnly $true
            if ($menu -ne [IntPtr]::Zero) { return $menu }
        }
    }

    [Os99Win32]::BringToFront($main)
    Start-Sleep -Milliseconds 250

    $oprCtrls = [Os99Win32]::EnumChildren($oprForm.Hwnd, $true)
    $tb = $oprCtrls | Where-Object { $_.ClassName -eq 'TToolBar' } | Select-Object -First 1
    if (-not $tb) { throw '找不到 OS99 上方工具列。' }

    $btnRects = [Os99Win32]::GetVisibleToolbarButtonRects($tb.Hwnd)
    if ($btnRects.Count -lt 8) {
        throw "工具列可見按鈕數量不足（僅找到 $($btnRects.Count) 顆，無法點第 8 顆「同意/說明書」）。"
    }

    # 8th visible button (0-based index 7) = 同意/說明書
    $r = $btnRects[7]
    $cx = [int](($r.Left + $r.Right) / 2)
    $cy = [int](($r.Top + $r.Bottom) / 2)
    [Os99Win32]::ClickAt($cx, $cy)

    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 200
        $menu = Find-FirstWindowByClass -ClassName 'TfmOsargfrm' -VisibleOnly $true
        if ($menu -ne [IntPtr]::Zero) {
            return $menu
        }
    }
    throw '點擊第 8 顆按鈕後未偵測到「同意書表單」視窗，請確認 OS99 畫面是否在前景。'
}

function Click-ConsentMenuButton {
    param([string]$MatchText)
    $menu = Open-ConsentMenu
    $btns = [Os99Win32]::EnumChildren($menu, $true) | Where-Object { $_.ClassName -eq 'TBitBtn' }
    $target = $btns | Where-Object { $_.Text -like "*$MatchText*" } | Select-Object -First 1
    if (-not $target) {
        throw "在「同意書表單」中找不到按鈕：$MatchText"
    }
    [Os99Win32]::BringToFront($menu)
    Start-Sleep -Milliseconds 150
    [Os99Win32]::ClickButton($target.Hwnd)
    return $true
}

function Close-ConsentMenu {
    $menu = Find-FirstWindowByClass -ClassName 'TfmOsargfrm' -VisibleOnly $true
    if ($menu -ne [IntPtr]::Zero) {
        $btns = [Os99Win32]::EnumChildren($menu, $true) | Where-Object { $_.ClassName -eq 'TBitBtn' -and $_.Text -like '*離開*' }
        $btn = $btns | Select-Object -First 1
        if ($btn) {
            [Os99Win32]::ClickButton($btn.Hwnd)
            Start-Sleep -Milliseconds 400
        }
    }
}

function Wait-ForMocptForm {
    param(
        [string]$FrameClass,
        [int]$TimeoutSec = 30
    )
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $wins = [Os99Win32]::FindTopWindowsByClass('TfmMocptfrm', $false)
        foreach ($w in $wins) {
            $ch = [Os99Win32]::EnumChildren($w, $true)
            $frame = $ch | Where-Object { $_.ClassName -eq $FrameClass } | Select-Object -First 1
            if ($frame) {
                Start-Sleep -Milliseconds 500
                return [PSCustomObject]@{ TopHwnd = $w; FrameHwnd = $frame.Hwnd }
            }
        }
        Start-Sleep -Milliseconds 350
    }
    throw "等待醫療報告表單 ($FrameClass) 開啟逾時（超過 $TimeoutSec 秒）。"
}

function Fill-Form2Consent {
    param(
        [string]$ZhDiagnosis,
        [string]$ZhProcedure,
        [string]$Reason = '治療'
    )
    $found = Wait-ForMocptForm -FrameClass 'TfrmMoinsto1' -TimeoutSec 35
    [Os99Win32]::BringToFront($found.TopHwnd)
    Start-Sleep -Milliseconds 300

    $ctrls = [Os99Win32]::EnumChildren($found.FrameHwnd, $true)
    $frameTop = try { [Os99Win32]::GetWindowTop($found.FrameHwnd) } catch { 0 }
    # Main 6 wide TEdit boxes (relative y < 450 inside TfrmMoinsto1; subtract frameTop so secondary monitors with Y offset never chop fields): indices 0, 2, 4 are Diagnosis, Procedure, Reason
    $wideEdits = @($ctrls | Where-Object { $_.ClassName -eq 'TEdit' -and $_.Width -ge 500 -and ($_.Top - $frameTop) -lt 450 } | Sort-Object Top)
    if ($wideEdits.Count -lt 5) {
        throw "手術同意書欄位數異常（找到 $($wideEdits.Count) 個寬輸入框），請手動填寫。"
    }
    if (-not [string]::IsNullOrWhiteSpace($ZhDiagnosis)) {
        Set-FormText $wideEdits[0] $ZhDiagnosis
    }
    if (-not [string]::IsNullOrWhiteSpace($ZhProcedure)) {
        Set-FormText $wideEdits[2] $ZhProcedure
    }
    if (-not [string]::IsNullOrWhiteSpace($Reason)) {
        Set-FormText $wideEdits[4] $Reason
    }
    return $found.TopHwnd
}

function Fill-Form3PreOpEval {
    param([string]$AnesthesiaKey = '')
    $found = Wait-ForMocptForm -FrameClass 'TfrmMoinsto2' -TimeoutSec 35
    [Os99Win32]::BringToFront($found.TopHwnd)
    Start-Sleep -Milliseconds 300

    $ctrls = [Os99Win32]::EnumChildren($found.FrameHwnd, $true)
    $cbs = @($ctrls | Where-Object { $_.ClassName -eq 'TCheckBox' })

    # 1. Anesthesia checkbox matching OS99
    $anesLabel = Get-AnesthesiaCheckboxLabel -Key $AnesthesiaKey -FormNum 3
    $anesCb = if ($anesLabel) { $cbs | Where-Object { $_.Text -like "$anesLabel*" } | Select-Object -First 1 }
    if ($anesCb) { Set-FormChecked $anesCb } else { Write-FormWarning "麻醉方式「$AnesthesiaKey」找不到對應的選項，沒有勾選，請自行勾選。" }

    # 2. Fixed default checkboxes (matching user's standard filled template):
    # - 傷口照護, Non-contributory, Supine (unique labels)
    foreach ($lbl in @('傷口照護', 'Non-contributory', 'Supine')) {
        $cb = $cbs | Where-Object { $_.Text.Trim() -eq $lbl } | Select-Object -First 1
        if ($cb) { Set-FormChecked $cb }
    }

    # - All '否' checkboxes (2 of them: y~444, y~494)
    foreach ($cb in ($cbs | Where-Object { $_.Text.Trim() -eq '否' })) {
        Set-FormChecked $cb
    }

    # - All 'Nil' checkboxes (2 of them: Past Hx & Blood preparation)
    foreach ($cb in ($cbs | Where-Object { $_.Text.Trim() -eq 'Nil' })) {
        Set-FormChecked $cb
    }

    # - All 'Normal' checkboxes (3 of them: Pre-op status & 2 exam checks)
    foreach ($cb in ($cbs | Where-Object { $_.Text.Trim() -eq 'Normal' })) {
        Set-FormChecked $cb
    }

    return $found.TopHwnd
}

function Fill-Form4SafetyCheck {
    param(
        [string]$AnesthesiaKey = '',
        [string]$Site = ''
    )
    $found = Wait-ForMocptForm -FrameClass 'TfrmMoinsto3' -TimeoutSec 35
    [Os99Win32]::BringToFront($found.TopHwnd)
    Start-Sleep -Milliseconds 300

    $ctrls = [Os99Win32]::EnumChildren($found.FrameHwnd, $true)
    $cbs = @($ctrls | Where-Object { $_.ClassName -eq 'TCheckBox' })

    # 1. Anesthesia checkbox
    $anesLabel = Get-AnesthesiaCheckboxLabel -Key $AnesthesiaKey -FormNum 4
    $anesCb = if ($anesLabel) { $cbs | Where-Object { $_.Text -like "$anesLabel*" } | Select-Object -First 1 }
    if ($anesCb) { Set-FormChecked $anesCb } else { Write-FormWarning "麻醉方式「$AnesthesiaKey」找不到對應的選項，沒有勾選，請自行勾選。" }

    # 2. Surgical site checkbox
    $siteCb = if ($Site) { $cbs | Where-Object { $_.Text.Trim() -eq $Site } | Select-Object -First 1 }
    if ($siteCb) { Set-FormChecked $siteCb } else { Write-FormWarning "手術部位「$Site」找不到對應的選項，沒有勾選，請自行勾選。" }

    # 3. Click '繪圖' button so the doctor can draw directly
    $drawBtn = $ctrls | Where-Object { $_.ClassName -eq 'TButton' -and $_.Text.Trim() -eq '繪圖' } | Select-Object -First 1
    if ($drawBtn) {
        Start-Sleep -Milliseconds 200
        [Os99Win32]::ClickButton($drawBtn.Hwnd)
    }

    return $found.TopHwnd
}

function Fill-Form6Anesthesia {
    param([string]$ZhProcedure = '')
    $found = Wait-ForMocptForm -FrameClass 'TfrmMoinsto4' -TimeoutSec 35
    [Os99Win32]::BringToFront($found.TopHwnd)
    Start-Sleep -Milliseconds 300

    $ctrls = [Os99Win32]::EnumChildren($found.FrameHwnd, $true)

    # Fill Chinese procedure name if empty
    if (-not [string]::IsNullOrWhiteSpace($ZhProcedure)) {
        $procEdit = $ctrls | Where-Object { $_.ClassName -eq 'TEdit' -and $_.Width -ge 450 } | Sort-Object Top | Select-Object -First 1
        if ($procEdit -and [string]::IsNullOrWhiteSpace($procEdit.Text)) {
            Set-FormText $procEdit $ZhProcedure
        }
    }

    $cbs = @($ctrls | Where-Object { $_.ClassName -eq 'TCheckBox' })
    # LA: 局部麻醉 + 過去病史:無 + 風險:低
    foreach ($lbl in @('局部麻醉', '無', '低')) {
        $cb = $cbs | Where-Object { $_.Text.Trim() -eq $lbl } | Select-Object -First 1
        if ($cb) { Set-FormChecked $cb }
    }

    return $found.TopHwnd
}

function Find-Ns51Window {
    $wins = [Os99Win32]::FindTopWindowsByClass('TfmMainfrm', $true)
    foreach ($w in $wins) {
        $t = [Os99Win32]::GetText($w)
        if ($t -like '*自費*' -or $t -like '*材料登錄*') { return $w }
    }
    return [IntPtr]::Zero
}

function Get-HisPopupErrorText {
    foreach ($cls in @('TMessageForm', '#32770')) {
        foreach ($w in @([Os99Win32]::FindTopWindowsByClass($cls, $true))) {
            $txts = @([Os99Win32]::GetText($w)) + @([Os99Win32]::EnumChildren($w, $true) | ForEach-Object { $_.Text })
            $joined = ($txts -join ' ')
            if ($joined -match '無開立手術通知|無法預開自費|查無該筆手術|無預定手術|參數帶入開啟失敗') {
                return ($joined -replace '\s+', ' ').Trim()
            }
        }
    }
    return ''
}

# 自動點選 OS99 左側欄「自費材料 (sbNs51)」開啟 NS51；若手術通知尚未存檔跳出提示則提早結束交由使用者處理
function Open-Ns51Window {
    param([int]$TimeoutSec = 18)
    $existing = Find-Ns51Window
    if ($existing -ne [IntPtr]::Zero) { return $existing }
    $main = Find-FirstWindowByClass -ClassName 'TfmOssysfrm' -VisibleOnly $false
    if ($main -eq [IntPtr]::Zero) { return [IntPtr]::Zero }
    if (-not [Os99Win32]::ClickVclSpeedButton($main, 'sbNs51', '自費')) { return [IntPtr]::Zero }
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 300
        $ns = Find-Ns51Window
        if ($ns -ne [IntPtr]::Zero) { return $ns }
        if (Get-HisPopupErrorText) { return [IntPtr]::Zero }
    }
    return (Find-Ns51Window)
}

function Get-Ns51PatientChart {
    param([IntPtr]$Window)
    # 1. 由 OS99 左下角帶醫囑號開啟時，病歷號顯示於上方標題列 LA_Chart（TComboBox 為空且在隱藏頁籤）
    $lbl = [Os99Win32]::ReadVclFieldText($Window, 'LA1', '病歷號', 'LA_Chart')
    if ($lbl -and $lbl.Trim() -match '^\d{4,8}$') { return $lbl.Trim() }
    # 2. 手動以病歷號查詢時，病歷號在「手術患者」頁籤的 cbInput (TComboBox)
    $combo = [Os99Win32]::EnumChildren($Window, $false) | Where-Object { $_.ClassName -eq 'TComboBox' -and $_.Text.Trim() -match '^\d{4,8}$' } | Select-Object -First 1
    if ($combo) { return $combo.Text.Trim() }
    return ''
}

# 確認 NS51 現在是同一位病人；任何一邊讀不到病歷號就無法確認，跟其他表單一樣停下來
function Assert-Ns51SamePatient {
    param([IntPtr]$Window, [string]$Chart, [int]$WaitMs = 4000)
    $Chart = $Chart.Trim()
    if (-not $Chart) { throw '手術通知上讀不到病歷號，無法確認 NS51 是不是同一位病人，沒有勾選。請核對病人後在 NS51 自行勾選自費項目。' }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $nsChart = ''
    while ($true) {
        $nsChart = Get-Ns51PatientChart -Window $Window
        if ($nsChart -or $sw.ElapsedMilliseconds -ge $WaitMs) { break }
        Start-Sleep -Milliseconds 300   # 視窗剛開還在載入材料資料，病歷號可能晚一點才出現
    }
    if (-not $nsChart) { throw "NS51 讀不到病歷號，無法確認是不是 $Chart，沒有勾選。請核對病人後在 NS51 自行勾選自費項目，或重新開啟 NS51 再試。" }
    if ($nsChart.TrimStart('0') -ne $Chart.TrimStart('0')) {
        throw "病歷號不符！手術通知為 $Chart，但 NS51 目前為 $nsChart，已停止填入以避免填錯病人。"
    }
}

function Fill-Ns51SelfPay {
    param(
        [array]$Items,
        [string]$ExpectedChart = '',
        [scriptblock]$OnLog = $null,
        [int]$WaitChartMs = 4000
    )
    $nsWin = Find-Ns51Window
    if ($nsWin -eq [IntPtr]::Zero) {
        throw '找不到自費材料系統 (NS51) 視窗。'
    }
    [Os99Win32]::BringToFront($nsWin)
    Start-Sleep -Milliseconds 300

    Assert-Ns51SamePatient -Window $nsWin -Chart $ExpectedChart -WaitMs $WaitChartMs
    $ctrls = [Os99Win32]::EnumChildren($nsWin, $true)

    # Find TGroupBox '關鍵字' -> top TEdit is 品項代碼；若停在「材料執行」或外層頁籤，自動切到「材料選擇」
    $kwBox = $ctrls | Where-Object { $_.ClassName -eq 'TGroupBox' -and $_.Text -like '*關鍵字*' } | Select-Object -First 1
    if (-not $kwBox) {
        [void][Os99Win32]::ClickVclSpeedButton($nsWin, 'Tfmpreordfrm', '材料登錄')
        Start-Sleep -Milliseconds 300
        [void][Os99Win32]::SelectTabByText($nsWin, '材料登錄')
        Start-Sleep -Milliseconds 250
        if ([Os99Win32]::SelectTabByText($nsWin, '材料選擇')) { Start-Sleep -Milliseconds 350 }
        $ctrls = [Os99Win32]::EnumChildren($nsWin, $true)
        $kwBox = $ctrls | Where-Object { $_.ClassName -eq 'TGroupBox' -and $_.Text -like '*關鍵字*' } | Select-Object -First 1
    }
    if (-not $kwBox) { throw '在 NS51 找不到「關鍵字」輸入區塊（請確認已進入該筆手術的「材料選擇」頁籤）。' }

    $kwEdits = @([Os99Win32]::EnumChildren($kwBox.Hwnd, $true) | Where-Object { $_.ClassName -eq 'TEdit' } | Sort-Object Top)
    if ($kwEdits.Count -lt 1) { throw '在 NS51「關鍵字」區塊找不到品項代碼輸入框。' }
    $codeEdit = $kwEdits[0]

    # Find '手術材料' TDBGrid（若停在「所有材料」頁籤則自動切回「手術材料」）
    $matTab = $ctrls | Where-Object { $_.ClassName -eq 'TTabSheet' -and $_.Text -like '*手術材料*' } | Select-Object -First 1
    if (-not $matTab) {
        if ([Os99Win32]::SelectTabByText($nsWin, '手術材料')) {
            Start-Sleep -Milliseconds 250
            $ctrls = [Os99Win32]::EnumChildren($nsWin, $true)
            $matTab = $ctrls | Where-Object { $_.ClassName -eq 'TTabSheet' -and $_.Text -like '*手術材料*' } | Select-Object -First 1
        }
    }
    if (-not $matTab) { throw '在 NS51 找不到「手術材料」清單。' }
    $matGrid = [Os99Win32]::EnumChildren($matTab.Hwnd, $true) | Where-Object { $_.ClassName -eq 'TDBGrid' } | Select-Object -First 1
    if (-not $matGrid) { throw '在 NS51「手術材料」找不到資料表 (TDBGrid)。' }

    # Find '材料匯入' button
    $importBtn = $ctrls | Where-Object { $_.ClassName -eq 'TBitBtn' -and $_.Text -like '*材料匯入*' } | Select-Object -First 1

    foreach ($it in $Items) {
        $code = ($it.code + '').Trim()
        if ([string]::IsNullOrWhiteSpace($code)) { continue }
        if ($OnLog) { & $OnLog "NS51 輸入代碼：$code（$($it.name)）" }

        # Click codeEdit, set text, press Enter to query
        [Os99Win32]::ClickAt([int]($codeEdit.Left + 20), [int]($codeEdit.Top + 10))
        Start-Sleep -Milliseconds 100
        if (-not [Os99Win32]::SetEditText($codeEdit.Hwnd, $code)) {
            throw "NS51 代碼 $code 未能正確輸入，已停止以避免勾錯品項，請人工核對。"
        }
        Start-Sleep -Milliseconds 120
        [Os99Win32]::SendEnter($codeEdit.Hwnd)
        # Minimum settle time, then wait until NS51 has really finished the query (slow network)
        Start-Sleep -Milliseconds 700
        if (-not [Os99Win32]::WaitEditQueue($codeEdit.Hwnd, $code, 15000)) {
            throw "NS51 查詢 $code 逾時，已停止以避免勾錯品項，請人工核對。"
        }
        Start-Sleep -Milliseconds 100

        # Click first row checkbox in 手術材料 TDBGrid (left indicator ~14px + checkbox col ~12px; header ~22px + half row ~11px)
        $chkX = $matGrid.Left + 26
        $chkY = $matGrid.Top + 34
        [Os99Win32]::ClickAt($chkX, $chkY)
        Start-Sleep -Milliseconds 450
    }

    # NS51 這裡只能勾品項，數量要在材料匯入後的清單裡改
    $multi = @($Items | Where-Object { [int]$_.qty -gt 1 } | ForEach-Object { "$($_.code) × $($_.qty)" })
    if ($multi.Count) { Write-FormWarning "數量無法代填，請在 NS51 自行改成：$($multi -join '、')" }
    if ($importBtn) {
        if ($OnLog) { & $OnLog '所有自費代碼已勾選，點擊「材料匯入」（不按最終存檔，請核對後存檔）' }
        [Os99Win32]::ClickButton($importBtn.Hwnd)
    }
    return $true
}
