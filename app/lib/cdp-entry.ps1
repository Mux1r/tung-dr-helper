# 開啟職涯作業系統（CDP）的進入網址。
#
# 免帳密的原理：PMENU 登入時，uclogin 會用帳密向 EIP 換一個本次登入的 SSO 憑證（apiSID），
# 寫在 C:\temp\getLoginEipApiSID_uclogin.txt 的 "val"。PMENU 右下角綠色 LEARNING 按鈕就是拿這份
# 現成的 apiSID 去開 https://tias.sltung.com.tw/VUE/UCLA/?apiSID=…。我們照同樣方式沿用它，不另外輸入帳密。
#
# apiSID 只接在這一次開啟的網址上，不存檔、不寫進紀錄。讀不到（PMENU 沒登入、檔案過期）就回純入口網址，
# 使用者自己輸入帳密。只取 "val"，絕不讀同檔裡的帳密欄位。
$script:CdpEntryBase = 'https://tias.sltung.com.tw/VUE/UCLA/'
$script:CdpApiSidFile = 'C:\temp\getLoginEipApiSID_uclogin.txt'   # 測試可覆寫成假檔

function Get-CdpApiSid {
    try {
        if (-not (Test-Path $script:CdpApiSidFile)) { return '' }
        $m = [regex]::Match([IO.File]::ReadAllText($script:CdpApiSidFile), '"val"\s*:\s*"([A-Za-z0-9]{16,})"')
        if ($m.Success) { return $m.Groups[1].Value }
    } catch {}
    ''
}

function Get-CdpEntryUrl {
    $sid = Get-CdpApiSid
    # #tdh-passport：擴充功能 passport.js 看到就自動按「學習護照」
    $script:CdpEntryBase + $(if ($sid) { '?apiSID=' + [Uri]::EscapeDataString($sid) }) + '#tdh-passport'
}
