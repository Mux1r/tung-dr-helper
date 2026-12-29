# SelfieSign page helper (Chrome / Edge, via UI Automation).
# Stamps the surgeon's signature on the surgery consent form and confirms it.
# Department practice: residents sign on behalf of all attending physicians, so any staff account may sign for any staff signer.

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes

$script:SelfieSignHandled = @{}
$script:SelfieSignTries = @{}
$script:SelfieSignInitialHwnds = @{}
$script:SelfieSignActivatedHwnds = @{}
$script:SelfieSignWatch = $null

function Find-SelfieSignWindows {
    return @([Os99Win32]::FindTopWindowsByClass('Chrome_WidgetWin_1', $true) | Where-Object { [Os99Win32]::GetText($_) -like '*SelfieSign*' })
}

function Find-UiaFirst {
    param($Root, [string]$Name, $ControlType)
    $A = [System.Windows.Automation.AutomationElement]
    $cond = New-Object System.Windows.Automation.AndCondition(
        (New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, $ControlType)),
        (New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, $Name)))
    return $Root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond)
}

function Invoke-UiaElement {
    param($Element)
    $Element.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
}

# Reads document name, operator and signer from the page address (never logged: it carries the login token)
function ConvertFrom-SelfieSignUrl {
    param([string]$Url)
    if ($Url -notmatch '^https://selfiesign\.sltung\.com\.tw/sign/signDoc\.html\?') { return $null }
    $name = if ($Url -match '[?&]docname=([^&]+)') { [Uri]::UnescapeDataString($Matches[1]) } else { '' }
    if ($Url -notmatch '[?&]auth=[^&]*?\.([A-Za-z0-9_\-]+)\.') { return $null }
    try {
        $b = $Matches[1].Replace('-', '+').Replace('_', '/')
        $b += '=' * ((4 - $b.Length % 4) % 4)
        $d = ([System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b)) | ConvertFrom-Json).data
    } catch { return $null }
    return [PSCustomObject]@{ DocName = $name; Operator = [string]$d.userid; Signer = [string]$d.signerid; DocId = [string]$d.docid; Block = [string]$d.signblockid }
}

function Get-SelfieSignInfo {
    param([IntPtr]$Hwnd)
    $A = [System.Windows.Automation.AutomationElement]
    $doc = $A::FromHandle($Hwnd).FindFirst([System.Windows.Automation.TreeScope]::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::Document)))
    $vp = $null
    if (-not $doc -or -not $doc.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) { return $null }
    return ConvertFrom-SelfieSignUrl $vp.Current.Value
}

function Test-SignAuthorized {
    param($Info)
    # Both must be staff accounts (t + employee number), so patient / family signing pages are never touched
    return ($Info.DocName -eq '手術同意書' -and $Info.Operator -match '^t\d+$' -and $Info.Signer -match '^t\d+$')
}

# The 「確認」 button, only when the open dialog really is 「是否送出簽名結果?」
function Find-SignConfirmButton {
    param($Root)
    $btn = Find-UiaFirst $Root '確認' ([System.Windows.Automation.ControlType]::Button)
    if (-not $btn) { return $null }
    $all = $Root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
    foreach ($e in $all) { if ($e.Current.Name -like '*是否送出簽名結果*') { return $btn } }
    return $null
}

# Success only when the site itself shows the 「簽署完成」 message (a Text; the sidebar has a Button of the same name)
function Wait-SignCompleted {
    param([IntPtr]$Hwnd)
    $root = [System.Windows.Automation.AutomationElement]::FromHandle($Hwnd)
    for ($i = 0; $i -lt 50; $i++) {
        Start-Sleep -Milliseconds 300
        if (-not [Os99Win32]::IsWindow($Hwnd) -or [Os99Win32]::GetText($Hwnd) -notlike '*SelfieSign*') { return '已按確認，但頁面在顯示結果前就關閉' }
        if (Find-UiaFirst $root '簽署完成' ([System.Windows.Automation.ControlType]::Text)) {
            $ok = Find-UiaFirst $root '確認' ([System.Windows.Automation.ControlType]::Button)
            if ($ok) { Invoke-UiaElement $ok }
            return 'done'
        }
    }
    return '已按確認，但未看到「簽署完成」訊息'
}

function Complete-SelfieSign {
    param([IntPtr]$Hwnd)
    $root = [System.Windows.Automation.AutomationElement]::FromHandle($Hwnd)
    $confirm = Find-SignConfirmButton $root
    if (-not $confirm) {
        $go = Find-UiaFirst $root '前往簽名框' ([System.Windows.Automation.ControlType]::Button)
        if (-not $go) { return 'notready' }
        [Os99Win32]::BringToFront($Hwnd)
        Invoke-UiaElement $go
        Start-Sleep -Milliseconds 400
        # The signer's own required box; wait up to ~3s for smooth scroll / PDF render
        $box = @()
        for ($i = 0; $i -lt 10; $i++) {
            $all = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
            $box = @($all | Where-Object { $_.Current.ClassName -match '\bbtn_stamp\b' -and $_.Current.ClassName -match '\brequired\b' })
            if ($box.Count -eq 1) { break }
            Start-Sleep -Milliseconds 300
        }
        if ($box.Count -ne 1) { return "找到 $($box.Count) 個待簽署框，請自行簽名" }
        Invoke-UiaElement $box[0]
        # Clicked once only; the stamp takes a few seconds to load
        for ($i = 0; $i -lt 40 -and -not $confirm; $i++) {
            Start-Sleep -Milliseconds 300
            $confirm = Find-SignConfirmButton $root
        }
        if (-not $confirm) { return '點簽署框後未出現確認視窗，請自行確認簽名狀態' }
    }
    Start-Sleep -Milliseconds 300
    Invoke-UiaElement $confirm
    return (Wait-SignCompleted -Hwnd $Hwnd)
}

function Test-SelfieSignWindowCompleted {
    param([IntPtr]$Hwnd, [string]$ExpectedKey)
    if (-not [Os99Win32]::IsWindow($Hwnd) -or [Os99Win32]::GetText($Hwnd) -notlike '*SelfieSign*') { return $true }
    try {
        $info = Get-SelfieSignInfo $Hwnd
        if ($info -and "$($info.DocId)|$($info.Block)|$($info.Signer)" -ne $ExpectedKey) { return $true }
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($Hwnd)
        if (Find-UiaFirst $root '簽署完成' ([System.Windows.Automation.ControlType]::Text)) {
            $ok = Find-UiaFirst $root '確認' ([System.Windows.Automation.ControlType]::Button)
            if ($ok) { try { Invoke-UiaElement $ok } catch {} }
            return $true
        }
    } catch {}
    return $false
}

# Call before opening a consent form: pages already open (maybe another patient's) will not be touched
function Initialize-SelfieSign {
    $script:SelfieSignHandled = @{}
    $script:SelfieSignTries = @{}
    $script:SelfieSignInitialHwnds = @{}
    $script:SelfieSignActivatedHwnds = @{}
    $script:SelfieSignWatch = $null
    foreach ($h in @(Find-SelfieSignWindows)) {
        $script:SelfieSignInitialHwnds[[int64]$h] = $true
        try { $i = Get-SelfieSignInfo $h; if ($i) { $script:SelfieSignHandled["$($i.DocId)|$($i.Block)|$($i.Signer)"] = $true } } catch {}
    }
}

# Structured step result: State = none | loading | signed | manual_wait | manual_done
function Step-SelfieSign {
    param([bool]$WakeUnfocused = $false)
    if ($script:SelfieSignWatch) {
        $st = $script:SelfieSignWatch.State
        if ($st -in @('signed', 'manual_done')) {
            return [PSCustomObject]@{ State = $st; Message = '' }
        }
        if ($st -eq 'manual_wait') {
            if (Test-SelfieSignWindowCompleted -Hwnd $script:SelfieSignWatch.Hwnd -ExpectedKey $script:SelfieSignWatch.Key) {
                $script:SelfieSignWatch.State = 'manual_done'
                return [PSCustomObject]@{ State = 'manual_done'; Message = '已偵測到手術同意書簽名完成。' }
            }
            return [PSCustomObject]@{ State = 'manual_wait'; Message = '' }
        }
    }

    foreach ($h in @(Find-SelfieSignWindows)) {
        $k = ''
        try {
            $info = Get-SelfieSignInfo $h
            if (-not $info) {
                # 副螢幕的 Chrome 開新分頁時 Windows 不一定會把焦點切過去，導致 Chromium UIA 尚未喚醒或新分頁仍在載入
                if ($WakeUnfocused -and -not $script:SelfieSignActivatedHwnds[[int64]$h]) {
                    $script:SelfieSignActivatedHwnds[[int64]$h] = $true
                    [Os99Win32]::BringToFront($h)
                    Start-Sleep -Milliseconds 250
                    $info = Get-SelfieSignInfo $h
                }
                if (-not $info) {
                    return [PSCustomObject]@{ State = 'loading'; Message = '' }
                }
            }
            $k = "$($info.DocId)|$($info.Block)|$($info.Signer)"
            if ($script:SelfieSignHandled[$k]) { continue }
            if (-not (Test-SignAuthorized $info)) {
                $script:SelfieSignHandled[$k] = $true
                $script:SelfieSignWatch = @{ State = 'manual_wait'; Hwnd = $h; Key = $k }
                return [PSCustomObject]@{ State = 'manual_wait'; Message = "簽名頁為「$($info.DocName)」、簽名者 $($info.Signer)，不屬於自動簽名範圍，請先完成簽名後會自動接下一張。" }
            }
            # 確保副螢幕上的簽名視窗取得焦點以啟用完整 UIA 節點
            [Os99Win32]::BringToFront($h)
            $script:SelfieSignTries[$k] = 1 + $script:SelfieSignTries[$k]
            $r = Complete-SelfieSign -Hwnd $h
            if ($r -eq 'notready' -and $script:SelfieSignTries[$k] -lt 25) {
                return [PSCustomObject]@{ State = 'loading'; Message = '' }
            }
            $script:SelfieSignHandled[$k] = $true
            if ($r -eq 'done') {
                $script:SelfieSignWatch = @{ State = 'signed'; Hwnd = $h; Key = $k }
                return [PSCustomObject]@{ State = 'signed'; Message = "已由 $($info.Operator) 代 $($info.Signer) 簽名，網站顯示「簽署完成」。" }
            }
            if ($r -eq 'notready') { $r = '簽名頁未載入完成，請自行簽名' }
            $script:SelfieSignWatch = @{ State = 'manual_wait'; Hwnd = $h; Key = $k }
            return [PSCustomObject]@{ State = 'manual_wait'; Message = "⚠ 自動簽名未確認完成：$r，請先在簽名頁完成簽名。" }
        } catch {
            if ($k) { $script:SelfieSignHandled[$k] = $true }
            $script:SelfieSignWatch = @{ State = 'manual_wait'; Hwnd = $h; Key = $k }
            return [PSCustomObject]@{ State = 'manual_wait'; Message = "⚠ 自動簽名未完成，請先在簽名頁完成簽名：$($_.Exception.Message)" }
        }
    }
    return [PSCustomObject]@{ State = 'none'; Message = '' }
}

function Update-SelfieSignPage {
    return (Step-SelfieSign).Message
}

function New-Form2SignTracker {
    return [PSCustomObject]@{ ClosedSw = $null; SawSign = $false; SignDone = $false }
}

# 手術同意書必須等簽名完成才可進第 3 張（避免同意書視窗關閉瞬間「同意書表單」短暫回到前景就搶跑）
function Test-Form2StepDone {
    param(
        [Parameter(Mandatory = $true)]$Tracker,
        [bool]$FormClosed,
        [bool]$ConsentMenuForeground,
        $SignStep,
        [int]$NoSignGraceMs = 8000,
        [int]$BrowserGraceMs = 18000
    )
    if ($SignStep) {
        if ($SignStep.State -in @('loading', 'manual_wait', 'signed', 'manual_done')) { $Tracker.SawSign = $true }
        if ($SignStep.State -in @('signed', 'manual_done')) { $Tracker.SignDone = $true }
    }
    if (-not $FormClosed) { return $false }
    if (-not $Tracker.ClosedSw) { $Tracker.ClosedSw = [Diagnostics.Stopwatch]::StartNew() }

    if ($Tracker.SignDone) { return $true }
    if ($Tracker.SawSign) { return $false }

    $fg = [Os99Win32]::GetForegroundWindow()
    $fgTitle = if ($fg -ne [IntPtr]::Zero) { [Os99Win32]::GetText($fg) } else { '' }
    $browserFg = ($fg -ne [IntPtr]::Zero -and [Os99Win32]::GetClass($fg) -eq 'Chrome_WidgetWin_1' -and $fgTitle -notlike '*童童醫師助手*' -and $fgTitle -notlike '*Synaphis*')
    $grace = if ($browserFg) { $BrowserGraceMs } else { $NoSignGraceMs }
    if ($Tracker.ClosedSw.ElapsedMilliseconds -lt $grace) { return $false }

    return $ConsentMenuForeground
}
