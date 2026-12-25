#Requires -Version 5.1
# 紀錄檔：只記啟動、結束原因和失敗（不記病人資料），在暫存資料夾外面，關掉後還查得到。
# 功能失敗但可以繼續時（改用舊資料、略過這一步）也要在這裡留一筆，不要只寫 catch {}
$ServerLog = Join-Path $env:TEMP '童童醫師助手.log'
function Write-ServerLog([string]$Msg) { try { [IO.File]::AppendAllText($ServerLog, ('{0:yyyy-MM-dd HH:mm:ss}  {1}{2}' -f (Get-Date), $Msg, [Environment]::NewLine), (New-Object Text.UTF8Encoding $false)) } catch {} }
