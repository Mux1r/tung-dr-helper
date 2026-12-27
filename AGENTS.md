# AGENTS.md — tung-dr-helper (tdh)

## 專案縮寫與名稱約定

- **`tdh` / `TDH`** = **`tung-dr-helper`**（童童醫師助手，GitHub repo: `Mux1r/tung-dr-helper`）。
- 與使用者對話或撰寫紀錄、commit、文件時，提到 `tdh` 即指本專案 `tung-dr-helper`。

## 專案結構速覽

- `童童醫師助手.cmd`：使用者入口批次檔（須維持 CRLF 換行，見 `.gitattributes`）。
- `app/web/`：本機網頁介面與 PowerShell 伺服器（`server.ps1`、`index.html`）。
- `app/his-bridge/`：**HIS Bridge 內建版**（純本機 `127.0.0.1:8080`，由 `server.ps1` 自動啟停）。
  - 對照的 **HIS Bridge 節點版**是獨立 repo `his-bridge`，供手機、DS 與其他電腦連線。核心檔一律在節點版修改，再用 `Sync-FromHisBridge.ps1` 同步過來。
  - **綁定發佈**：使用者同意推送節點版，就同時包含本專案的同步、升修訂版、commit 與推送，不再另外詢問。測試沒過、同步衝突，或差異含敏感資料時才停下來問。
  - 同一台電腦以節點版優先：節點版在跑時內建版不啟動，執行中偵測到節點版也會自動讓位。
- `app/extension/`：職涯作業系統（CDP）Chrome 擴充功能。
- `DESIGN.md`：視覺與互動設計規範。
- `README.md`：功能與使用說明。

## 版本號必升規範

- 每次程式碼或功能更新（含同步 `app/his-bridge/` 或修改擴充功能），commit / push 前**必須**依 SemVer 同步更新以下兩處版號（兩邊必須完全一致）：
  1. `app/童童醫師助手.ps1` 的 `$script:AppVersion`
  2. `app/extension/manifest.json` 的 `"version"`
- 升版原則：大改升 `X.0.0`、新功能升 `x.Y.0`、修 bug／微調／同步內部橋接檔升 `x.y.Z`。
- 本 repo 附有 `.githooks/pre-push` 版本防呆檢查（啟用指令：`git config core.hooksPath .githooks`）。

## 測試

- 改程式後、推送前執行 `app/tests/run.ps1`，全部通過才推。只用自編的假資料，不可放真實病人資料。
- 修 bug 時先在 `app/tests/` 加一個會失敗的例子，再改程式。
- 失敗但可以繼續的地方不要只寫 `catch {}`，用 `Write-ServerLog`（`app/lib/app-log.ps1`）留紀錄，內容不可含病人資料。
- 檢驗名稱與分類的規則寫在 `his-bridge` 的 `LAB_RULES.md`（測試是 `app/tests/lab.ps1`）；程式在節點版改，再同步過來。

## 院內造字字型（`HospitalEUDC`）統一規範

本專案（含 `app/web/index.html`、`app/extension/fill.js`、`app/his-bridge/web/index.html`）與 `his-bridge`、`ENT-list`、`DS` 共用同一套院內造字字型規範，修改樣式或新增介面時必須遵守：
1. **字型檔同步**：`app/his-bridge/fonts/hospital-eudc.ttf` 必須與 `his-bridge/fonts/hospital-eudc.ttf` 保持位元組一致，不得自行替換其他造字檔。
2. **`@font-face` 統一宣告**：固定使用 `font-family: "HospitalEUDC"; unicode-range: U+E000-F8FF; font-display: swap;`，並列出本機 `127.0.0.1:8080` 與全部叢集節點（`wpb005`、`wpb128`、`wpb265`、`wpi018`）之 `/fonts/hospital-eudc.ttf` 備援。
3. **`font-family` 一律排第一順位**：凡顯示病患／醫師姓名或院內文字的樣式（`body`、`.log`、`.editor`、代碼表、CDP 擴充面板與 `textarea` 等），`"HospitalEUDC"` 必須放在 `font-family` **第一位**，避免系統字型搶先以錯字或方框渲染 `U+E000–U+F8FF`。
4. **造字與缺字**：造字一律由 HIS Bridge 轉成標準字，完整規則見 `his-bridge` 的 `HANDOVER.md` 8.3；`app/web/index.html` 另有一行 `text=` 補 Noto Sans TC 缺的字，要和其他專案一致。
