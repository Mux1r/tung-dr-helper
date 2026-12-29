#Requires -Version 5.1
<#
  背景工作：依序開啟 OS99「同意書表單」1～4、6 與 NS51 自費，填好後等使用者核對存檔，再接下一張
  由童童醫師助手呼叫。內容從 <WorkDir>\surgery-job.json 讀（讀完就刪，含病人資料）。
  進度寫到 <WorkDir>\run.log，一行一筆「TYPE<TAB>內容」：
    LOG 訊息 / STATE running|paused|done|stopped|error / STEP 步驟代號<TAB>名稱 / WAIT 提示（空白＝沒有在等）
  <WorkDir>\control.txt：run / pause / stop；<WorkDir>\surgery-cmd.txt：next（下一張）/ skip（略過），讀到就刪
  不會按任何一張表單的存檔；「手術同意書」存檔後開啟的簽名頁會自動代主治醫師簽名（規則見 lib\os99\selfiesign.ps1）
#>
param(
    [Parameter(Mandatory = $true)][string]$WorkDir,
    [string]$SettingsB64 = ''   # Start-Task 固定會傳，這裡用不到
)
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot
$RunLog = Join-Path $WorkDir 'run.log'
$Control = Join-Path $WorkDir 'control.txt'
$CmdFile = Join-Path $WorkDir 'surgery-cmd.txt'
$JobFile = Join-Path $WorkDir 'surgery-job.json'
$Utf8 = New-Object Text.UTF8Encoding $false

function Emit([string]$Type, [string]$Payload) {
    $line = "$Type`t" + ($Payload -replace '[\r\n]+', ' ')
    for ($i = 0; $i -lt 5; $i++) { try { [IO.File]::AppendAllText($RunLog, "$line`r`n", $Utf8); break } catch { Start-Sleep -Milliseconds 50 } }
}
function Log([string]$Msg) { Emit 'LOG' ('{0:HH:mm:ss}  {1}' -f [DateTime]::Now, $Msg) }
function Add-Log([string]$Msg) { Log $Msg }   # lib\os99 用這個名字記警告
function Get-Control { try { ([IO.File]::ReadAllText($Control)).Trim() } catch { 'run' } }
function Read-Cmd {
    if (-not (Test-Path $CmdFile)) { return '' }
    try { $c = ([IO.File]::ReadAllText($CmdFile)).Trim(); Remove-Item $CmdFile -Force; $c } catch { '' }
}

# 停止就丟出 __STOP__；暫停就在這裡等到繼續
function Test-Control {
    if ((Get-Control) -eq 'pause') {
        Emit 'STATE' 'paused'; Log '已暫停'
        while ((Get-Control) -eq 'pause') { Start-Sleep -Milliseconds 300 }
        if ((Get-Control) -ne 'stop') { Emit 'STATE' 'running'; Log '繼續執行' }
    }
    if ((Get-Control) -eq 'stop') { throw '__STOP__' }
}

# 等條件成立，或使用者按「下一張」「略過」；回傳 done / next / skip
function Wait-Until([string]$Hint, [scriptblock]$Condition, [int]$MinWaitMs = 1500) {
    [void](Read-Cmd)   # 上一步多按的不算
    Emit 'WAIT' $Hint
    $sw = [Diagnostics.Stopwatch]::StartNew(); $result = ''
    while (-not $result) {
        Test-Control
        $c = Read-Cmd
        if ($c -eq 'next') { Log '手動進入下一步'; $result = 'next' }
        elseif ($c -eq 'skip') { Log '手動略過此步驟'; $result = 'skip' }
        elseif ($sw.ElapsedMilliseconds -ge $MinWaitMs -and (& $Condition)) { $result = 'done' }
        else { Start-Sleep -Milliseconds 300 }
    }
    Emit 'WAIT' ''
    $result
}

function Test-ConsentMenuInForeground {
    $fg = [Os99Win32]::GetForegroundWindow()
    $fg -ne [IntPtr]::Zero -and [Os99Win32]::GetClass($fg) -eq 'TfmOsargfrm'
}
function Test-FormClosed([IntPtr]$H) { $H -eq [IntPtr]::Zero -or -not [Os99Win32]::IsWindow($H) -or -not [Os99Win32]::IsWindowVisible($H) }

# 等使用者核對的時候可能已經換了病人，所以每一張表單開之前都重新比對
function Assert-SamePatient { Assert-Os99SamePatient -Chart ([string]$job.chart) -Diagnosis ([string]$job.srcDiagnosis) -Procedure ([string]$job.srcProcedure) }

try {
    foreach ($n in 'win32', 'os99', 'selfiesign') { . (Join-Path $Root "lib\os99\$n.ps1") }
    $job = [IO.File]::ReadAllText($JobFile, $Utf8) | ConvertFrom-Json
    Remove-Item $JobFile -Force
    Emit 'STATE' 'running'
    Assert-SamePatient
    Close-ConsentMenu   # 可能是上一位病人留下來的「同意書表單」，關掉後從現在的手術通知重新開

    foreach ($step in @($job.steps)) {
        Test-Control
        switch ($step) {
            'form1' {
                Emit 'STEP' "form1`t1 手術說明書"; Assert-SamePatient; Log '開啟「1 手術說明書」'
                [void](Click-ConsentMenuButton -MatchText '1 手術說明書')
                [void](Wait-Until -MinWaitMs 3000 -Hint '已在瀏覽器開啟「1 手術說明書」，可複製中文診斷與術式貼上。完成後切回「同意書表單」視窗，或按「下一張」。' -Condition { Test-ConsentMenuInForeground })
            }
            'form2' {
                Emit 'STEP' "form2`t2 手術同意書"; Assert-SamePatient; Log '開啟「2 手術同意書」'
                Initialize-SelfieSign
                [void](Click-ConsentMenuButton -MatchText '2 手術同意書')
                $hwnd = Fill-Form2Consent -ZhDiagnosis $job.zhDiagnosis -ZhProcedure $job.zhProcedure -Reason $job.reason
                Log '已填入診斷、術式與原因'
                $tracker = New-Form2SignTracker
                $lastHint = ''
                [void](Wait-Until -MinWaitMs 1500 -Hint '已填入「2 手術同意書」。請核對後存檔：跳出簽名頁並完成簽名後，才會開啟第 3 張表單。' -Condition {
                    $closed = Test-FormClosed $hwnd
                    $ss = Step-SelfieSign -WakeUnfocused:$closed
                    if ($ss.Message) { Log $ss.Message }
                    if ($closed -and -not $tracker.SignDone) {
                        $nextHint = if ($ss.State -eq 'manual_wait') { '請先在簽名頁完成手術同意書簽名（顯示「簽署完成」或關閉簽名頁後會自動開啟第 3 張表單）。' }
                                    elseif ($ss.State -eq 'loading') { '已偵測到手術同意書簽名頁，正在自動完成簽名…' }
                                    else { '等待手術同意書簽名頁開啟並完成簽名…（若未存檔略過簽名，可按「下一張」）' }
                        if ($nextHint -ne $lastHint) { $script:lastHint = $nextHint; Emit 'WAIT' $nextHint }
                    }
                    Test-Form2StepDone -Tracker $tracker -FormClosed $closed -ConsentMenuForeground (Test-ConsentMenuInForeground) -SignStep $ss
                })
                Start-Sleep -Milliseconds 400
            }
            'form3' {
                Emit 'STEP' "form3`t3 手術前評估紀錄"; Assert-SamePatient; Log '開啟「3 手術前評估紀錄」'
                [void](Click-ConsentMenuButton -MatchText '3 手術前評估紀錄')
                $hwnd = Fill-Form3PreOpEval -AnesthesiaKey $job.anesthesiaKey
                Log "已勾選麻醉（$($job.anesthesiaKey)）與預設評估選項"
                [void](Wait-Until -Hint '已勾選「3 手術前評估紀錄」。請核對後存檔並關閉，會自動接下一張。' -Condition { Test-FormClosed $hwnd })
                Start-Sleep -Milliseconds 500
            }
            'form4' {
                Emit 'STEP' "form4`t4 安全辨識查核表"; Assert-SamePatient; Log '開啟「4 手術病患安全辨識查核表」'
                [void](Click-ConsentMenuButton -MatchText '4 手術病患安全辨識查核表')
                $hwnd = Fill-Form4SafetyCheck -AnesthesiaKey $job.anesthesiaKey -Site $job.site
                Log "已勾選麻醉（$($job.anesthesiaKey)）與部位（$($job.site)），並開啟繪圖"
                [void](Wait-Until -Hint '已勾選麻醉與部位並開啟「繪圖」。請完成畫圖、存檔並關閉，會自動接下一張。' -Condition { Test-FormClosed $hwnd })
                Start-Sleep -Milliseconds 500
            }
            'form6' {
                Emit 'STEP' "form6`t6 麻醉同意書"; Assert-SamePatient; Log '開啟「6 麻醉說明暨同意書」'
                [void](Click-ConsentMenuButton -MatchText '6 麻醉說明暨同意書')
                $hwnd = Fill-Form6Anesthesia -ZhProcedure $job.zhProcedure
                Log '已勾選：局部麻醉、過去病史無、風險低'
                [void](Wait-Until -Hint '已填入「6 麻醉說明暨同意書」。請核對後存檔並關閉，會自動接下一步。' -Condition { Test-FormClosed $hwnd })
                Start-Sleep -Milliseconds 500
            }
            'ns51' {
                Emit 'STEP' "ns51`tNS51 自費"
                $items = @($job.selfPayItems | Where-Object { $_ })
                if (-not $items.Count) { Log '沒有自費項目，略過 NS51'; break }
                Assert-SamePatient
                Close-ConsentMenu
                Start-Sleep -Milliseconds 300
                if ((Find-Ns51Window) -eq [IntPtr]::Zero) {
                    Log '自動點選 OS99 左側「自費材料 (NS51)」…'
                    Emit 'WAIT' '正在自動開啟「自費材料系統 (NS51)」並等待載入…'
                    [void](Open-Ns51Window -TimeoutSec 18)
                    Emit 'WAIT' ''
                }
                if ((Find-Ns51Window) -eq [IntPtr]::Zero) {
                    $popErr = Get-HisPopupErrorText
                    $nsHint = if ($popErr -match '無開立手術通知') { 'OS99 提示本次看診尚未存檔手術通知：請先在 OS99「手術通知」按確認存檔，開啟 NS51 後會自動填入代碼。' }
                              else { '未能自動開出 NS51，請按 OS99 左下角「自費材料」，視窗開啟後會自動填入代碼；填入的幾秒請勿操作滑鼠與鍵盤。' }
                    if ($popErr) { Log "⚠ $popErr" }
                    $res = Wait-Until -MinWaitMs 500 -Hint $nsHint -Condition { (Find-Ns51Window) -ne [IntPtr]::Zero }
                    if ($res -eq 'skip') { break }
                    Start-Sleep -Milliseconds 800
                }
                Emit 'WAIT' '正在等待 NS51 載入病人資料並自動勾選自費代碼，請勿操作滑鼠與鍵盤…'
                [void](Fill-Ns51SelfPay -Items $items -ExpectedChart $job.chart -WaitChartMs 20000 -OnLog { param($m) Log $m })
                Emit 'WAIT' ''
                Log 'NS51 自費代碼已填入，請核對後自行存檔'
            }
        }
    }
    Log '✓ 選定的步驟都已完成，請核對最後一張表單並自行存檔'
    Emit 'STATE' 'done'
} catch {
    Emit 'WAIT' ''
    if ($_.Exception.Message -eq '__STOP__') { Log '已停止，後面的步驟沒有執行'; Emit 'STATE' 'stopped' }
    else { Log "✗ $($_.Exception.Message)"; Emit 'STATE' 'error' }
} finally { Remove-Item $JobFile, $CmdFile -Force -ErrorAction SilentlyContinue }
