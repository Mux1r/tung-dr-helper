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
