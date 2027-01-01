# ── 作業填寫：職涯作業系統（CDP）的教學表單（臨床教學指導紀錄表、mini-CEX） ──
# 小幫手碰不到瀏覽器裡的 CDP 分頁（同源政策），所以提示詞、預覽、填入都在 Chrome 擴充功能（extension\）裡做，
# 擴充功能直接讀頁面上的題目和選項；這頁只放步驟說明、連結和安裝說明。
$script:pgCdp = New-Page '作業填寫' $Icon.Doc $null

$script:CdpSiteUrl = 'https://eip.sltung.com.tw/EIP/#synaphis-cdp'   # 走 EIP 免帳密，由 extension\cdp-login.js 轉到職涯作業系統
$script:CdpMailUrl = 'https://ms3.sltung.com.tw/'   # 登入 CDP 收驗證碼

# 一個步驟一張卡：左邊大號數字、標題、說明，需要的話右邊放按鈕
function New-CdpStep([int]$N, [int]$Y, [string]$Title, [string]$Desc, [int]$DescW = 460) {
    $c = New-Card $pgCdp 24 $Y 690 84
    $null = New-Lbl $c "$N" 18 16 30 40 $F_Title $C_ACC
    $null = New-Lbl $c $Title 56 14 $DescW 22 $F_H $C_INK   # 跟說明同寬，不蓋到右邊的按鈕
    $null = New-Lbl $c $Desc 56 38 $DescW 40 $F_Cap $C_INK2
    $c
}

$st1 = New-CdpStep 1 72 '安裝擴充功能（只要做一次）' '打開安裝說明，依步驟在 chrome://extensions 載入 extension 資料夾。'
$btnCdpBm = New-Btn $st1 '安裝擴充功能' 534 26 140 32 $Icon.Download -Accent
$btnCdpBm.Add_Click({ Start-Process (Join-Path $Dir 'extension\install.html') })

$st2 = New-CdpStep 2 164 '打開要填的表單' '到職涯作業系統打開待辦裡的表單，等頁面載完。從 EIP 自動登入，點「學習護照」。' 316
$btnCdpSite = New-Btn $st2 '職涯作業系統' 388 26 140 32 $Icon.Globe -Accent
$btnCdpMail = New-Btn $st2 '院內信箱' 534 26 140 32 $Icon.Mail
$btnCdpSite.Add_Click({   # 用作業專用的 Chrome（擴充功能裝在這裡）
    $chrome = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
                "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($chrome) { Start-Process $chrome "--user-data-dir=`"$(Join-Path $Dir 'data\chrome-cdp')`" --no-first-run --no-default-browser-check `"$CdpSiteUrl`"" }
    else { Start-Process 'https://tias.sltung.com.tw/VUE/UCLA/' }
})
$btnCdpMail.Add_Click({ Start-Process $CdpMailUrl })

$null = New-CdpStep 3 256 '在面板問 AI' '右下角會自動出現面板。第一次先填個人資訊（之後會記住），按「複製 AI 提示詞」貼到 AI，後面接上病人資訊。'
$null = New-CdpStep 4 348 '貼回 JSON，看預覽再填入' '把 AI 回的 JSON 貼回面板，下面會列出每一題要填什麼（對不到的選項會標出來），確認後按「確認無誤，填入」。'
$null = New-CdpStep 5 440 '自己檢查，自己送出' '填完看一遍，暫存和送出都要自己按。已經有內容的欄位不會被覆蓋；教師職級一律主治醫師。'

$cardCdpNote = New-Card $pgCdp 24 532 690 148
Add-CardHead $cardCdpNote $Icon.Info '小提醒'
$null = New-Lbl $cardCdpNote '想讓面板一直浮在最上層（切到 AI 也看得到）：按面板上的「浮動視窗」。CDP 分頁關掉或換頁，浮動視窗會跟著關。' 52 44 620 40 $F_Body $C_INK2
$null = New-Lbl $cardCdpNote 'CDP 頁面每 10 秒會自動把變動存回伺服器，所以一按「填入」，內容就已經送到 CDP 了。' 52 92 620 40 $F_Body $C_WARN
