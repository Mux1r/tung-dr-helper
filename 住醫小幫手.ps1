#Requires -Version 5.1
# 舊版相容（2026-11 改名「童童醫師助手」，程式搬進 app\）：不要點這個，請點「童童醫師助手.cmd」。
# 舊的「住醫小幫手」「出勤小幫手」捷徑、舊版更新完自動重開，都會執行這支；
# 它轉去開新版，新版啟動時會把資料夾整理好（app\lib\migrate-layout.ps1），也會把這個檔案刪掉。
param([switch]$Desktop)
& (Join-Path $PSScriptRoot 'app\童童醫師助手.ps1') -Desktop:$Desktop
