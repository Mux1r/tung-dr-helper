# AGENTS.md — tung-dr-helper (tdh)

## 專案縮寫與名稱約定

- **`tdh` / `TDH`** = **`tung-dr-helper`**（童童醫師助手，GitHub repo: `Mux1r/tung-dr-helper`）。
- 與使用者對話或撰寫紀錄、commit、文件時，提到 `tdh` 即指本專案 `tung-dr-helper`。

## 專案結構速覽

- `童童醫師助手.cmd`：使用者入口批次檔（須維持 CRLF 換行，見 `.gitattributes`）。
- `app/web/`：本機網頁介面與 PowerShell 伺服器（`server.ps1`、`index.html`）。
- `app/his-bridge/`：內建純本機 HIS Bridge（`127.0.0.1:8080`，由 `server.ps1` 自動啟停）。
- `app/extension/`：職涯作業系統（CDP）Chrome 擴充功能。
- `DESIGN.md`：視覺與互動設計規範。
- `README.md`：功能與使用說明。

## 院內造字字型（`HospitalEUDC`）統一規範

本專案（含 `app/web/index.html`、`app/extension/fill.js`、`app/his-bridge/web/index.html`）與 `his-bridge`、`ENT-list`、`DS` 共用同一套院內造字字型規範，修改樣式或新增介面時必須遵守：
1. **字型檔同步**：`app/his-bridge/fonts/hospital-eudc.ttf` 必須與 `his-bridge/fonts/hospital-eudc.ttf` 保持位元組一致，不得自行替換其他造字檔。
2. **`@font-face` 統一宣告**：固定使用 `font-family: "HospitalEUDC"; unicode-range: U+E000-F8FF; font-display: swap;`，並列出本機 `127.0.0.1:8080` 與全部叢集節點（`wpb005`、`wpb128`、`wpb265`、`wpi018`）之 `/fonts/hospital-eudc.ttf` 備援。
3. **`font-family` 一律排第一順位**：凡顯示病患／醫師姓名或院內文字的樣式（`body`、`.log`、`.editor`、代碼表、CDP 擴充面板與 `textarea` 等），`"HospitalEUDC"` 必須放在 `font-family` **第一位**，避免系統字型搶先以錯字或方框渲染 `U+E000–U+F8FF`。
