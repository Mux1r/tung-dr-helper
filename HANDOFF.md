# 交接：作業填寫免帳密進職涯作業系統（CDP）

更新：2027-01-01，版本 3.44.0（commit b48951b，已推送）。**3.44.0 有 bug，還沒修。**

## 要修的問題

按「開啟職涯作業系統」後停在 EIP 首頁一直重整，進不了 UCLA（使用者實際使用時發生）。

- 位置：`app/extension/cdp-login.js` 的 `look()`。頁面載完 1.5 秒沒抓到連結就 `location.replace` 重整 EIP，最多重複 20 秒。
- 推測是 EIP 較慢時一直被重整打斷；慢在哪一步還沒確認。
- 開發時冷啟動測兩次都約 4 秒成功，所以沒測出來。

## 使用者的要求

- 不要輸入帳密。
- 不要模擬點擊 PMENU 的按鈕，要照按鈕本身的開法。
- 一定要用作業專用的 Chrome（`app/data/chrome-cdp`，擴充功能裝在這裡）。
- 希望直接開 UCLA，不要經過 EIP 首頁。

## 已確認的事

- PMENU 右下角綠色 LEARNING 按鈕，功能代號是 `UCLA`，入口是 `https://tias.sltung.com.tw/VUE/UCLA/?apiSID=<登入憑證>`。
- 直接開 `/VUE/UCLA/`、不帶 `apiSID`，會轉到 `/VUE/UCLA/login` 要帳密。網頁程式裡沒看到它會記住登入。
- 登入頁和登入後的頁面標題都是「快速連結」，測試時要看網址是不是 `/login`，不能只看標題。
- EIP（`https://eip.sltung.com.tw/EIP/`）在作業 Chrome 裡會自動登入。首頁上方「雲端硬碟」連結（`drive.sltung.com.tw/nclogin.php?sid=`）的 `sid` 可以當 `apiSID` 用，已實測能登入。
- EIP 第一次進入會用 META REFRESH 轉址：第一頁的 `URL=` 是空的，接著是 `./?toModule=8&`。剛開 Chrome 的第一次，載完的頁面沒有那條連結，再載入一次才有。
- `EIP/pmenu.php?gofunc=UCLA` 沒有用，只會出現空白底圖。
- 「快速連結」頁點「學習護照」會開新分頁，把 token 送到 `cdp.sltung.com.tw/login/erp_sso_login`。這一步到填寫面板出現，還沒實測。

## 建議改法（已向使用者提出，還沒動工）

1. `app/web/server.ps1` 的 `Open-Thing`（`cdp`、`cdp-profile`）和 `app/modules/40-cdp.ps1` 直接開 `https://tias.sltung.com.tw/VUE/UCLA/`。
2. 擴充功能加 tias 的權限和 content script。落在 `/login` 時，請 `background.js` 在背景向 EIP 拿 `sid`，再轉到 `?apiSID=`。這是 Vue 單頁程式，進 `/login` 不一定會重新載入頁面，要留意網址變化。
3. 背景抓取可參考 `background.js` 的 `fetchEipRoster`（會跟著 META REFRESH 走）。要處理第一頁 `URL=` 是空的情況。
4. 每次開啟只試一次，要有逾時。拿不到就停在登入頁並顯示原因，不可以重試迴圈。
5. `sid` 不存檔、不寫紀錄、不放進程式啟動參數。
6. 拿掉 `#synaphis-cdp` 的 EIP 轉址，`popup.js` 的「職涯系統」一起改（院外連不到 EIP 時照舊開 CDP）。

## 測試

- 冷啟動多測幾次，也要測 EIP 很慢、拿不到 `sid` 的情況；最後點「學習護照」確認面板會出現。
- `app/tests/server.ps1` 和 `app/cdp/test.js` 的新測試是照 3.44.0 的做法寫的，要跟著改。
- `app/tests/run.ps1`：`consult-duty` 有 3 項跨年日期不過，3.44.0 之前就有。`cdp`、`web` 需要 Node.js，原本那台沒有：`cdp` 改用 Chrome 無頭模式跑過，`web` 沒跑。
- 擴充功能選單的「職涯系統」和舊版視窗的按鈕，3.44.0 改了但沒實際按過。
- 改完要升版號，`app/童童醫師助手.ps1` 和 `app/extension/manifest.json` 兩處一致。

修好後這個檔案可以刪掉。
