# SelfieSign page helper (Chrome / Edge, via UI Automation).
# Stamps the surgeon's signature on the surgery consent form and confirms it.
# Department practice: residents sign on behalf of all attending physicians, so any staff account may sign for any staff signer.

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes

$script:SelfieSignHandled = @{}
$script:SelfieSignTries = @{}

function Find-SelfieSignWindows {
    return @([Os99Win32]::FindTopWindowsByClass('Chrome_WidgetWin_1', $true) | Where-Object { [Os99Win32]::GetText($_) -like 'SelfieSign*' })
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
        if (-not [Os99Win32]::IsWindow($Hwnd) -or [Os99Win32]::GetText($Hwnd) -notlike 'SelfieSign*') { return '已按確認，但頁面在顯示結果前就關閉' }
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
        Start-Sleep -Milliseconds 600
        # The signer's own required box; other signers' boxes never carry these classes
        $all = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
        $box = @($all | Where-Object { $_.Current.ClassName -match '\bbtn_stamp\b' -and $_.Current.ClassName -match '\brequired\b' })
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

# Call before opening a consent form: pages already open (maybe another patient's) will not be touched
function Initialize-SelfieSign {
    $script:SelfieSignHandled = @{}
    $script:SelfieSignTries = @{}
    foreach ($h in @(Find-SelfieSignWindows)) {
        try { $i = Get-SelfieSignInfo $h; if ($i) { $script:SelfieSignHandled["$($i.DocId)|$($i.Block)|$($i.Signer)"] = $true } } catch {}
    }
}

# Call repeatedly while waiting. Handles each signing page once; returns a log message or ''.
function Update-SelfieSignPage {
    foreach ($h in @(Find-SelfieSignWindows)) {
        try {
            $info = Get-SelfieSignInfo $h
            if (-not $info) { continue }
            $k = "$($info.DocId)|$($info.Block)|$($info.Signer)"
            if ($script:SelfieSignHandled[$k]) { continue }
            if (-not (Test-SignAuthorized $info)) {
                $script:SelfieSignHandled[$k] = $true
                return "簽名頁為「$($info.DocName)」、簽名者 $($info.Signer)，不屬於自動簽名範圍，請自行簽名。"
            }
            $script:SelfieSignTries[$k] = 1 + $script:SelfieSignTries[$k]
            $r = Complete-SelfieSign -Hwnd $h
            if ($r -eq 'notready' -and $script:SelfieSignTries[$k] -lt 20) { continue }
            $script:SelfieSignHandled[$k] = $true
            if ($r -eq 'done') { return "已由 $($info.Operator) 代 $($info.Signer) 簽名，網站顯示「簽署完成」。" }
            if ($r -eq 'notready') { $r = '簽名頁未載入完成，請自行簽名' }
            return "⚠ 自動簽名未確認完成：$r，請自行核對簽名狀態。"
        } catch {
            if ($k) { $script:SelfieSignHandled[$k] = $true }
            return "⚠ 自動簽名未完成，請自行確認簽名狀態：$($_.Exception.Message)"
        }
    }
    return ''
}
