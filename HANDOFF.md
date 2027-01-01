# 交接：作業填寫免帳密進職涯作業系統（CDP）

更新：2027-01-02，版本 3.45.0。免帳密進 UCLA 使用者已確認可用；3.45.0 請使用者試過後回覆「可以了」，沒有逐項回報。

## 3.44.0 的 bug 與正解

- **現象**：按「開啟職涯作業系統」停在頁面一直重整，進不了 UCLA。
- **真因**：3.44.0 想從 EIP 首頁「雲端硬碟」連結撈 `sid`，但那個連結填 `sid` 的伺服器程式被註解掉了，`sid` 永遠是空的（`ext6` 的 `href` 只到 `nclogin.php?sid=`）。舊碼把空的當成「還沒載完」就一直重整。跟 EIP 快慢無關。
- **按鈕真正的開法**：PMENU 登入時 `uclogin` 用帳密向 `eip.sltung.com.tw/EIP/gows.php?wtag=evt.sso.login` 換到本次登入的 apiSID，寫在 `C:\temp\getLoginEipApiSID_uclogin.txt` 的 `val`。綠色 LEARNING 按鈕就是拿這份現成的 apiSID 開 `tias.sltung.com.tw/VUE/UCLA/?apiSID=…`。
- **正解**：助手沿用這份 apiSID 直接開 UCLA，不再碰 EIP 撈 sid。整套 EIP 轉址（`cdp-login.js`）已刪除。

## 改了哪些檔

- 新增 `app/lib/cdp-entry.ps1`：`Get-CdpEntryUrl` 讀 `C:\temp\getLoginEipApiSID_uclogin.txt` 的 `val`，回 `UCLA/?apiSID=…`；讀不到回純入口。只讀 `val`，不碰同檔的帳密欄位；apiSID 不存檔、不寫紀錄。
- `app/web/server.ps1`（`Open-Thing` 的 `cdp` / `cdp-profile`）和 `app/modules/40-cdp.ps1`（桌面版按鈕）改用 `Get-CdpEntryUrl`。`app/童童醫師助手.ps1`、`server.ps1` 都 dot-source 這個 lib。
- `app/extension/`：刪掉 `cdp-login.js` 與 manifest 的對應 content script；`background.js` 維持原狀（3.44.0 試過的 `worker.js` 改名已還原）。popup 的「職涯系統」開不帶 apiSID 的 UCLA。
- 版本 3.45.0（`app/童童醫師助手.ps1` 與 `manifest.json` 一致）。

## 3.45.0 新增

- `app/extension/passport.js`：UCLA 網址帶 `#tdh-passport` 時自動按「學習護照」，在同一個分頁送出登入表單（原按鈕會開新分頁，非使用者親手按會被 Chrome 擋）。助手和擴充功能選單開的網址都帶這個標記。
- 面板記住的病人內容（`cdpFill.session`）：最後一次修改超過 2 小時就刪掉（`liveSes`）。原本只有按「換病人」才清。
- 換帳號（`switchOwner`）：「已填過」和預覽裡的修改不沿用，病人資訊和 JSON 留著。帳號用表單上的填寫者對導師名單，沒下載名單就認不出來。「已填過」只是提醒，不會鎖「填入」。
- CDP 伺服器本身會不會擋同一位病人重複送出，沒有查證。

## 實測

- 自動按「學習護照」、2 小時期限、換帳號：用假頁面和假資料在無頭 Chrome 驗過。

- 在作業專用 Chrome（`app/data/chrome-cdp`）用 PMENU 現成的 apiSID 開 UCLA：落在 `/VUE/UCLA/`（不是 `/login`）、畫面有渲染 → **可免帳密登入**。（用無頭 Chrome 驗證，沒有顯示憑證內容。）
- 還**沒有個別確認**：換帳號後面板的提醒、換 PMENU 使用者後 apiSID 會不會更新、apiSID 過期時會不會乖乖退到純入口。

## 注意：apiSID 會出現在 Chrome 的啟動參數

沿用 PMENU 的開法，apiSID 接在開啟網址上，會出現在 Chrome 的命令列（本機其他程序看得到）。PMENU 本身也是這樣開的；這是短效的 SSO 憑證。若要更嚴，可改成開純入口後由擴充功能向本機伺服器（帶通關碼）要 apiSID 再轉址，但擴充功能要能連到助手，會牽動「擴充功能可單獨給同事用」的設計。

## 使用者的要求（都已滿足）

- 不輸入帳密、照按鈕本身的開法、用作業專用 Chrome、直接開 UCLA。

## 測試與待辦

- `app/tests/server.ps1` 已加：開 CDP 會帶 apiSID、不帶帳密、拿不到就開純入口、apiSID 不寫進紀錄。
- `app/tests/run.ps1` 既有的 `consult-duty`（跨年日期 3 項）與 `syntax`（`launcher/build-exe.ps1` 換行 1 項）不過，與本次無關。`consult-duty` 是測試用 `ToString('yyyy-MM-dd')` 比對，WPI018 的 Windows 用民國曆會印成 `115-12-30`；值班日本身沒算錯。`cdp`、`web` 需 Node.js，WPI018 沒有：`cdp` 用 Chrome 無頭模式跑過，`web` 沒跑。
- **改完程式要重啟正在跑的助手**，按鈕才會用到新網址（這是 3.44.0 當下「看起來沒修好」的原因：舊服務還在跑）。

人工確認沒問題後，這個檔案可以刪掉。
