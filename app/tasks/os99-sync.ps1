#Requires -Version 5.1
# 背景同步：從院內 NS51 抓自費品項存到 app\data\ns51-cache.json（唯讀查詢）
param([Parameter(Mandatory = $true)][string]$CachePath)
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path $PSScriptRoot) 'lib\app-log.ps1')
. (Join-Path (Split-Path $PSScriptRoot) 'lib\os99\ns51_sync.ps1')
try { [void](Sync-Ns51CatalogToCache -CachePath $CachePath) }
catch { Write-ServerLog "NS51 自費品項同步失敗，沿用上次的：$($_.Exception.Message)"; exit 1 }
