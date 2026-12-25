#Requires -Version 5.1
<#
  背景工作：把童童醫師助手「入院記錄」頁的內容貼進住院醫囑系統的入院記錄（不按暫存／完成，交給使用者確認）
    powershell -STA -ExecutionPolicy Bypass -File tasks\admission.ps1 -DataFile <json> [-WorkDir <dir>]

  json：{ "CC": "...", "PI": "...", "PH": "...", "PSH": "...", "ROS": "...", "PE": "...", "DX": "...", "PLAN": "...",
          "DrugImport": true, "NurseVitals": true, "Nutrition": true, "LabImport": true, "ReportImport": true }
  各段做法：
    主訴      勾 [v]patient，接在最後（換行）
    現病史    接在最後
    過去病史  插在最前面，後面換行
    用藥記錄  進入時跳出「雲端藥歷匯入」→ Enter（預設就是匯入）；不匯入就按取消
    個人歷史  全選覆蓋
    家族史    跳過（全部貼完後游標停回個人歷史的 Occupation 行尾，沒有這行就停在家族史，讓使用者自己填）
    ROS       全選覆蓋
    PE        游標放最前面 → 護理評估 → Shift+Tab 兩次、空白鍵（確定）帶入生命徵象；再把空白的「Vital signs:」那行起到最後覆蓋成 UI 內容（已帶入有數值的生命徵象時，UI 開頭的預設 v/s 兩行不貼）
    營養風險  所有 [ ]否 打勾（成人 5 個、18 歲以下 4 個）
    檢查檢驗  近期檢驗結果（兩個月內，等資料讀完、點全選、匯入）、近期檢查報告（一個月內，全選、確定）
    疾病診斷  接在最後
    住院診療計畫  全選覆蓋
  進度寫到 <WorkDir>\run.log（LOG / STATE / ITEM 序號<TAB>狀態<TAB>說明），格式同 overtime.ps1。
#>
param(
    [Parameter(Mandatory)][string]$DataFile,
    [string]$WorkDir = (Join-Path $env:TEMP '童童醫師助手-手動'),
    [string]$SettingsB64 = ''   # 童童醫師助手統一會傳，這支用不到
)
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot
. (Join-Path $Root 'lib\moclient.ps1')
. (Join-Path $Root 'lib\genlab.ps1')   # Wait-WinIdle：等彈出視窗讀完資料
if (-not (Test-Path $WorkDir)) { New-Item -ItemType Directory -Force $WorkDir | Out-Null }
$RunLog = Join-Path $WorkDir 'run.log'
$Utf8 = New-Object Text.UTF8Encoding $false
function Emit([string]$Type, [string]$Payload) {
    for ($i = 0; $i -lt 5; $i++) { try { [IO.File]::AppendAllText($RunLog, "$Type`t$Payload`r`n", $Utf8); break } catch { Start-Sleep -Milliseconds 50 } }
    Write-Host "$Type`t$Payload"
}
function Log([string]$Msg) { Emit 'LOG' ('{0:HH:mm:ss}  {1}' -f [DateTime]::Now, $Msg) }

# 步驟清單（ITEM 序號對應這個順序，畫面上顯示每一步的狀態）
$Steps = @('主訴', '現病史', '過去病史', '用藥記錄', '個人歷史', 'ROS', 'PE', '營養風險', '檢查檢驗', '疾病診斷', '住院診療計畫')
function Step([int]$I, [string]$State, [string]$Msg = '') { Emit 'ITEM' "$I`t$State`t$Msg" }
# 暫停／停止（control.txt：run / pause / stop）：每一段開始前檢查，不會停在一段的中間。
# 按 Esc（童童醫師助手偵測實體鍵盤的 Esc）或畫面上的「暫停」都會寫 pause
$Control = Join-Path $WorkDir 'control.txt'
function Get-Control { try { ([IO.File]::ReadAllText($Control)).Trim() } catch { 'run' } }
function Wait-AdmControl {
    $ctl = Get-Control
    if ($ctl -eq 'pause') {
        Emit 'STATE' 'paused'; Log '已暫停，按「繼續」接著貼'
        while (($ctl = Get-Control) -eq 'pause') { Start-Sleep -Milliseconds 300 }
        if ($ctl -ne 'stop') { Emit 'STATE' 'running'; Log '繼續'; Set-MoFront }
    }
    if ($ctl -eq 'stop') { Log '已停止，後面的段落沒有貼'; Emit 'STATE' 'stopped'; exit 0 }
}

# 這套系統是 Big5（ANSI）文字框：先把常見的全形／特殊符號換成 Big5 有的，其他打不出來的字列出來提醒
function ConvertTo-Big5Safe([string]$S) {
    if (-not $S) { return '' }
    $S = $S -replace "[‐-―−]", '-' -replace "[‘’]", "'" -replace "[“”]", '"' -replace " ", ' ' -replace "…", '...' -replace "\t", '    '
    $S
}
function Get-NonBig5([string]$S) {
    $enc = [Text.Encoding]::GetEncoding(950, [Text.EncoderFallback]::ExceptionFallback, [Text.DecoderFallback]::ExceptionFallback)
    $bad = @()
    foreach ($ch in $S.ToCharArray()) { if ($ch -eq "`r" -or $ch -eq "`n") { continue }; try { [void]$enc.GetBytes([string]$ch) } catch { $bad += $ch } }
    ($bad | Select-Object -Unique) -join ' '
}

# 檢驗結果／檢查報告：雙擊時間範圍後等資料讀完（視窗讀資料時不回應），點「全選」，再等一下點匯入（確定），等視窗關掉。
# 以前用 Tab 數格子按全選，資料多的時候焦點會跑掉而沒選到，改成直接點按鈕
#   按鈕是真的視窗（TButton），用 PostMessage BM_CLICK 直接按，不靠滑鼠位置和焦點；沒反應才改用滑鼠點。
#   回傳清單裡有幾筆資料（TCheckListBox，-1＝讀不到），給呼叫端判斷「有資料卻沒匯入」
function Select-MoPopupAll($Pop, [string]$Go) {
    Start-Sleep -Milliseconds 800
    [void](Wait-WinIdle $Pop.H 2000 60)
    $els = @(Get-MoDescendants $Pop.El)
    $lb = $els | Where-Object { $_.Current.ClassName -match 'ListBox' } | Select-Object -First 1
    $count = if ($lb) { [int][MoW32]::SendMessage([IntPtr]$lb.Current.NativeWindowHandle, 0x18B, [IntPtr]::Zero, [IntPtr]::Zero) } else { -1 }   # LB_GETCOUNT（已讀完才查）
    if ($count -lt 0) {   # 檢查報告的清單是表格（讀不到筆數）：右邊的報告內容是空的＝這段時間沒有報告
        $memo = $els | Where-Object { $_.Current.ClassName -match 'Memo' } | Select-Object -First 1
        if ($memo) { $mt = [GenW32]::Text([IntPtr]$memo.Current.NativeWindowHandle); if ($mt -ne $null -and -not $mt.Trim()) { $count = 0 } }
    }
    if ($count -eq 0) { [void](Close-MoPopupBy $Pop '取消' '{ESC}'); return 0 }
    [void](Invoke-MoPopupButton $Pop '全選')
    Start-Sleep -Milliseconds 600
    [void](Wait-WinIdle $Pop.H 1000 20)
    if (-not (Close-MoPopupBy $Pop $Go '' 10000)) {   # 沒反應：滑鼠重點一次全選再匯入
        [void](Invoke-MoPopupButton $Pop '全選' -Mouse); Start-Sleep -Milliseconds 600
        [void](Close-MoPopupBy $Pop $Go '' 10000)
    }
    Start-Sleep -Milliseconds 800
    $count
}
# 最後把游標放回個人歷史的「Occupation:」那行最後（沒有這行就放家族歷史開頭），讓使用者接著填
function Set-AdmCaretForUser {
    $key = 'PSH'; $raw = Get-AdmRaw PSH
    $m = [regex]::Match($raw, '(?im)^[^\r\n]*Occupation:[^\r\n]*')
    if (-not $m.Success -and $AdmSec.Contains('FH')) { $key = 'FH' }
    Show-AdmBox $key; Set-MoFront
    $r = [MoW32]::Rect($AdmSec[$key].Edit); Invoke-MoClick ($r.L + 20) ($r.T + 10); Start-Sleep -Milliseconds 300
    # RichEdit 的位置以 Big5 位元組計（換行 2 個位元組），所以用 Big5 編碼算 Occupation 行尾的位置
    $pos = if ($m.Success) { [Text.Encoding]::GetEncoding(950).GetByteCount($raw.Substring(0, $m.Index + $m.Length)) } else { 0 }
    [MoW32]::Select($AdmSec[$key].Edit, $pos, $pos)
    [void][MoW32]::SendMessage($AdmSec[$key].Edit, 0xB7, [IntPtr]::Zero, [IntPtr]::Zero)   # EM_SCROLLCARET
    $AdmSectionDefs[$key] + $(if ($m.Success) { '的 Occupation' } else { '' })
}

try {
    $d = Get-Content $DataFile -Raw -Encoding UTF8 | ConvertFrom-Json
    $Txt = @{}; $script:PeWant = ''
    foreach ($k in 'CC', 'PI', 'PH', 'PSH', 'ROS', 'PE', 'LAB', 'DX', 'PLAN') {
        $Txt[$k] = ConvertTo-Big5Safe $(if ($k -eq 'PI') { ([string]$d.$k -replace '^(?:[ \t\u3000]*\r?\n)+', '').TrimEnd() } else { ([string]$d.$k).Trim() })   # 現病史保留第一段的縮排
        $bad = Get-NonBig5 $Txt[$k]
        if ($bad) { Log "⚠ $($AdmSectionDefs[$k]) 有系統打不出來的字（會變成 ?）：$bad" }
    }
    Emit 'PLAN' (ConvertTo-Json -Compress -InputObject $Steps)
    Emit 'STATE' 'running'

    Connect-MoAdmission ([int64]$d.TargetHwnd) ([string]$d.Chart)
    $pt = Get-MoPatient $MoTop
    Log "入院記錄已找到（病歷號 $($pt.Chart)），開始貼上（執行中請勿動滑鼠鍵盤）"
    [void](Enter-AdmTop)   # 失敗時會丟出原因（叫不到最前面、被蓋住、游標沒停在主訴）

    # 0 主訴
    Wait-AdmControl; Step 0 running
    # 接在原有文字上的段落（主訴、現病史、過去病史、檢驗報告、疾病診斷）先看是不是貼過了，重貼時才不會變成兩份
    if ($Txt.CC -and (Test-AdmHas CC $Txt.CC)) { Step 0 skip '已貼過，略過' }
    elseif ($Txt.CC) { [void](Set-AdmCheck CC 'patient' 1); Add-AdmEnd CC $Txt.CC -NewLine; Step 0 ok '勾 patient，接在最後' } else { Step 0 skip '沒有內容' }

    # 1 現病史
    Wait-AdmControl; Step 1 running
    [void](Enter-AdmSection PI)
    if ($Txt.PI -and (Test-AdmHas PI $Txt.PI)) { Step 1 skip '已貼過，略過' }
    elseif ($Txt.PI) { Add-AdmEnd PI $Txt.PI -NewLine; Step 1 ok '接在最後' } else { Step 1 skip '沒有內容' }

    # 2 過去病史
    Wait-AdmControl; Step 2 running
    [void](Enter-AdmSection PH)
    if ($Txt.PH -and (Test-AdmHas PH $Txt.PH)) { Step 2 skip '已貼過，略過' }
    elseif ($Txt.PH) { Add-AdmStart PH $Txt.PH; Step 2 ok '插在最前面' } else { Step 2 skip '沒有內容' }

    # 3 用藥記錄：進入就會跳出「雲端藥歷匯入」
    Wait-AdmControl; Step 3 running
    [void](Enter-AdmSection DH)
    $pop = Wait-MoPopup '雲端藥歷匯入' 6
    if ($pop) {
        if ($d.DrugImport) {
            $closed = Close-MoPopupBy $pop '匯入' '{ENTER}'                     # 直接按「匯入」；不行再用 Enter（預設就是匯入）
            Start-Sleep -Milliseconds 600
            Step 3 ($(if ($closed) { 'ok' } else { 'fail' })) $(if ($closed) { '已匯入雲端藥歷／過敏史' } else { '匯入視窗沒關，請手動處理' })
        } else {
            [void](Close-MoPopupBy $pop '取消' '{ESC}')
            Step 3 skip '不匯入'
        }
    } else { Step 3 $(if ($d.DrugImport) { 'fail' } else { 'skip' }) '沒有跳出雲端藥歷匯入' }
    # 匯入後焦點可能不在用藥記錄，點回用藥記錄再往下走
    if ([MoW32]::Focus($MoTopH) -ne $AdmSec.DH.Edit) {
        Show-AdmBox DH; Set-MoFront
        $r = [MoW32]::Rect($AdmSec.DH.Edit); Invoke-MoClick ($r.R - 30) ($r.B - 10); Start-Sleep -Milliseconds 400
        $p2 = @(Get-MoPopups) | Where-Object { $_.Title -eq '雲端藥歷匯入' } | Select-Object -First 1
        if ($p2) { [void](Close-MoPopupBy $p2 '取消' '{ESC}') }   # 再跳一次就取消，不重複匯入
    }

    # 4 個人歷史
    Wait-AdmControl; Step 4 running
    [void](Enter-AdmSection PSH)
    if ($Txt.PSH) { Set-AdmAll PSH $Txt.PSH; Step 4 ok '全選覆蓋' } else { Step 4 skip '沒有內容' }

    # 5 ROS（中間經過家族史，跳過）
    Wait-AdmControl; Step 5 running
    [void](Enter-AdmSection ROS)
    if ($Txt.ROS) { Set-AdmAll ROS $Txt.ROS; Step 5 ok '全選覆蓋' } else { Step 5 skip '沒有內容' }

    # 6 PE
    Wait-AdmControl; Step 6 running
    [void](Enter-AdmSection PE)
    [MoW32]::Select($AdmSec.PE.Edit, 0, 0)                                  # 游標放最前面，生命徵象會插在這裡
    $msg = @()
    if ($d.NurseVitals) {
        $pop = Invoke-AdmButton 'NurseVitals'
        if ($pop) {
            [void](Wait-WinIdle $pop.H 1000 15)
            $closed = Close-MoPopupBy $pop '確定' '+{TAB 2} '                 # 直接按「確定」；不行再 Shift+Tab 兩次、空白鍵
            $msg += $(if ($closed) { '已帶入生命徵象' } else { '生命徵象視窗沒關' })
        } else { $msg += '找不到「護理評估」按鈕，請手動帶入生命徵象' }
    }
    if ($d.DifficultIntubation) {
        # 困難插管評估：焦點預設在「不符合困難插管」→ 空白鍵勾選 → Shift+Tab 兩次到確定 → 空白鍵。
        # 已經勾過的話不能再按空白鍵（會取消勾選）。結果存在系統裡，不會出現在 PE 文字中；按確定後要等幾秒存檔
        $pop = Invoke-AdmButton 'DifTub'
        if ($pop) {
            # 視窗剛開時還在讀資料，先等它閒下來；勾選框可能晚一點才出現
            [void](Wait-WinIdle $pop.H 1500 20)
            $cbh = [IntPtr]::Zero
            for ($w = 0; $w -lt 12 -and $cbh -eq [IntPtr]::Zero; $w++) {
                $cb = Get-MoDescendants $pop.El | Where-Object { $_.Current.ClassName -eq 'TCheckBox' -and $_.Current.Name -match '不符合困難插管' } | Select-Object -First 1
                if ($cb) { $cbh = [IntPtr]$cb.Current.NativeWindowHandle } else { Start-Sleep -Milliseconds 250 }
            }
            $isChecked = { if ($cbh -ne [IntPtr]::Zero) { [int][MoW32]::SendMessage($cbh, 0xF0, [IntPtr]::Zero, [IntPtr]::Zero) } else { -1 } }   # BM_GETCHECK 只是查詢
            $waitChecked = { for ($w = 0; $w -lt 12 -and (& $isChecked) -eq 0; $w++) { Start-Sleep -Milliseconds 250 } }
            # 依序試：直接對勾選框送 BM_CLICK → 空白鍵（焦點預設在勾選框）→ 滑鼠點勾選框。已經勾過就不動（再按會取消勾選）
            if ((& $isChecked) -eq 0) { [void][MoW32]::PostMessage($cbh, 0xF5, [IntPtr]::Zero, [IntPtr]::Zero); & $waitChecked }
            if ((& $isChecked) -eq 0) { Send-MoPopupKeys $pop ' '; & $waitChecked }
            if ((& $isChecked) -eq 0) {
                $r = $cb.Current.BoundingRectangle; [void][MoW32]::Front($pop.H); Start-Sleep -Milliseconds 150
                Invoke-MoClick ([int]($r.X + 8)) ([int]($r.Y + $r.Height / 2)); & $waitChecked
            }
            if ((& $isChecked) -ne 1) { $msg += '困難插管：勾不到「不符合困難插管」，請手動處理'; [void](Close-MoPopupBy $pop '取消' '{ESC}') }
            else {
                $closed = Close-MoPopupBy $pop '確定' '+{TAB 2} ' 8000          # 按確定後要等幾秒存檔
                $msg += $(if ($closed) { '困難插管：不符合' } else { '困難插管視窗沒關，請手動處理' })
            }
        } else { $msg += '找不到「困難插管評估」按鈕，請手動處理' }
    }
    # 開頭兩行生命徵象可能被護理評估帶入的取代，所以比對時不算
    $peBody = $Txt.PE -replace '(?i)^\s*Vital signs:[^\r\n]*(\r?\n[ \t]*Respiratory Rate:[^\r\n]*)?(\r?\n)?', ''
    if ($Txt.PE -and $peBody.Trim() -and (Test-AdmHas PE $peBody)) { $msg += '內容已貼過，略過' }
    elseif ($Txt.PE) {
        $raw = Wait-AdmStable PE   # 護理評估／困難插管的視窗關掉後系統可能還在改 PE，等文字不再變動才讀
        # 空白的「Vital signs: Body Temperature:   ℃」那一行（溫度沒填的是範本原本那行）起到最後，換成 UI 內容
        $m = [regex]::Match($raw, '(?m)^[ \t]*Vital signs:[ \t]*Body Temperature:[ \t]+℃')
        if ($m.Success) {
            $pre = $raw.Substring(0, $m.Index); $pe = $Txt.PE
            # 護理評估已帶入有數值的生命徵象時，UI 內容開頭的預設 v/s 兩行（Vital signs… / Respiratory Rate…）就不貼，避免重複
            $vs = [regex]::Match($pe, '^\s*Vital signs:[^\r\n]*(\r?\n[ \t]*Respiratory Rate:[^\r\n]*)?(\r?\n)?', 'IgnoreCase')
            if ($pre -match 'Body Temperature:\s*\d' -and $vs.Success) { $pe = $pe.Substring($vs.Length); $msg += '已略過預設 v/s' }
            $script:PeWant = $pre + (ConvertTo-AdmText $pe)
            Set-AdmAll PE $PeWant -Raw
            if (-not (Test-AdmSame PE $PeWant)) { Start-Sleep -Milliseconds 1500; [void](Wait-AdmStable PE); Set-AdmAll PE $PeWant -Raw }
            if (Test-AdmSame PE $PeWant) { $msg += '已從空白 v/s 起覆蓋' }
            else { $msg += "寫入後內容被系統改動（應為 $($PeWant.Length) 字，實際 $((Get-AdmRaw PE).Length) 字），請檢查 PE" }
        }
        else { Add-AdmEnd PE $Txt.PE -NewLine; $msg += '找不到空白 v/s 那行，內容接在最後，請檢查' }
    }
    $peFail = ($msg -join ' ') -match '找不到|沒關|勾不到|改動'
    Step 6 $(if ($peFail) { 'fail' } elseif ($msg) { 'ok' } else { 'skip' }) ($msg -join '；')

    # 7 營養風險
    Wait-AdmControl; Step 7 running
    [void](Enter-AdmSection NRS)
    # 成人版 5 題、18 歲以下 4 題：所有「[ ]否」都勾，勾完沒有剩下未勾的、而且至少有一個「[v]否」就算成功
    if ($d.Nutrition) {
        $n = Set-AdmCheck NRS '否'
        $raw = Get-AdmRaw NRS; $left = ([regex]::Matches($raw, '\[ \]否')).Count; $done = ([regex]::Matches($raw, '\[v\]否')).Count
        Step 7 $(if ($left -eq 0 -and $done -gt 0) { 'ok' } else { 'fail' }) $(if ($left) { "勾了 $n 個「否」，還有 $left 個沒勾到，請手動處理" } elseif ($n) { "勾了 $n 個「否」" } else { "「否」都已勾過（$done 個）" })
    } else { Step 7 skip '' }

    # 8 檢查檢驗
    Wait-AdmControl; Step 8 running
    [void](Enter-AdmSection LAB)
    $msg = @(); $fail = $false
    if ($Txt.LAB -and (Test-AdmHas LAB $Txt.LAB)) { $msg += '檢驗／影像報告已貼過，略過' }
    elseif ($Txt.LAB) {
        Add-AdmEnd LAB $Txt.LAB -NewLine
        $msg += "已貼上整理後的檢驗／影像報告（$($Txt.LAB.Length) 字）"
    }
    if ($d.LabImport) {
        $before = (Get-AdmText LAB).Length
        $pop = Invoke-AdmButton 'LabResults'
        if ($pop -and (Open-MoTreeRange $pop '兩個月內')) {
            $n = Select-MoPopupAll $pop '匯入'
            $err = Close-MoMessages; $add = (Get-AdmText LAB).Length - $before
            if (Test-MoPopupOpen $pop) { $fail = $true; $msg += '檢驗結果視窗沒關，請手動處理' }
            elseif ($n -eq 0) { $msg += '兩個月內沒有檢驗結果' }
            elseif ($add -le 0) { $fail = $true; $msg += "檢驗結果有 $n 筆但沒有匯入任何內容（全選可能沒按到），請手動匯入" }
            else { $msg += "檢驗結果匯入 $add 字" + $(if ($err) { "（系統訊息：$err）" }) }
        } else { $fail = $true; $msg += '開不了近期檢驗結果，請手動匯入'; if ($pop) { [void](Invoke-MoPopupButton $pop '取消') } }
    }
    if ($d.ReportImport) {
        $before = (Get-AdmText LAB).Length
        $pop = Invoke-AdmButton 'Reports'
        if ($pop -and (Open-MoTreeRange $pop '一個月內')) {
            $n = Select-MoPopupAll $pop '確定'
            $err = Close-MoMessages; $add = (Get-AdmText LAB).Length - $before
            if (Test-MoPopupOpen $pop) { $fail = $true; $msg += '檢查報告視窗沒關，請手動處理' }
            elseif ($n -eq 0) { $msg += '一個月內沒有檢查報告' }
            elseif ($add -le 0) { $fail = $true; $msg += '檢查報告沒有匯入任何內容（可能一個月內沒有報告，或全選沒按到），請確認' }   # 清單是表格，讀不到筆數
            else { $msg += "檢查報告匯入 $add 字" + $(if ($err) { "（系統訊息：$err）" }) }
        } else { $fail = $true; $msg += '開不了近期檢查報告，請手動匯入'; if ($pop) { [void](Invoke-MoPopupButton $pop '取消') } }
    }
    Step 8 $(if ($fail) { 'fail' } elseif ($msg) { 'ok' } else { 'skip' }) ($msg -join '；')

    # 9 疾病診斷
    Wait-AdmControl; Step 9 running
    [void](Enter-AdmSection DX)
    if ($Txt.DX -and (Test-AdmHas DX $Txt.DX)) { Step 9 skip '已貼過，略過' }
    elseif ($Txt.DX) { Add-AdmEnd DX $Txt.DX -NewLine; Step 9 ok '接在最後' } else { Step 9 skip '沒有內容' }

    # 10 住院診療計畫
    Wait-AdmControl; Step 10 running
    [void](Enter-AdmSection PLAN)
    if ($Txt.PLAN) { Set-AdmAll PLAN $Txt.PLAN; Step 10 ok '全選覆蓋' } else { Step 10 skip '沒有內容' }

    # 最後再核對一次 PE：若後續步驟期間被系統改動，直接重新寫入（用訊息寫，不經焦點），再核對一次
    if ($PeWant -and -not (Test-AdmSame PE $PeWant)) {
        $now = Get-AdmText PE; $want = ($PeWant -replace "`r`n", "`r").TrimEnd("`r")
        $i = 0; while ($i -lt $now.Length -and $i -lt $want.Length -and $now[$i] -eq $want[$i]) { $i++ }
        $diff = "應為 $($want.Length) 字，實際 $($now.Length) 字，自第 $i 字起不同"
        Set-AdmAll PE $PeWant -Raw; Start-Sleep -Milliseconds 800
        if (Test-AdmSame PE $PeWant) {
            Step 6 ok "已帶入；PE 填寫後被系統改動（$diff），已重新寫入"
            Log "PE 填寫後被系統改動（$diff），已重新寫入，請確認 PE 內容完整。"
        } else {
            Step 6 fail "PE 被系統改動且重寫失敗（$diff），請檢查 PE"
            Log "⚠ PE 內容被系統改動且重新寫入失敗（$diff），請手動檢查 PE。"
        }
    }
    # 收尾：直接點擊「家族樹」按鈕，不跳回 Occupation、不開啟護理紀錄
    try {
        if ($AdmSec.Contains('FH')) {
            [void](Invoke-AdmButton 'FamilyTree')
            Log '完成。已點擊「家族樹」，請完成家族史並確認內容後按「暫存」或「完成」。'
        } else {
            Log '完成。找不到家族歷史區段（未點家族樹），請檢查內容後按「暫存」或「完成」。'
        }
    } catch {
        Log "⚠ 點擊家族樹失敗：$($_.Exception.Message)；請手動點家族樹並按「暫存」或「完成」。"
    }
    # 最後把這次貼的現病史放進剪貼簿，讓使用者貼到別處
    if ($Txt.PI) {
        try {
            [System.Windows.Forms.Clipboard]::SetDataObject((ConvertTo-AdmText $Txt.PI), $true, 10, 100)   # 剪貼簿被占用時重試
            Log '現病史已複製到剪貼簿。'
        } catch { Log "⚠ 現病史複製到剪貼簿失敗：$($_.Exception.Message)" }
    }
    Emit 'STATE' 'done'
} catch {
    Log "✗ 錯誤：$($_.Exception.Message)"
    Emit 'STATE' 'error'
} finally {
    Remove-Item $DataFile -Force -ErrorAction SilentlyContinue   # 內容含病人資料，用完就刪
}
