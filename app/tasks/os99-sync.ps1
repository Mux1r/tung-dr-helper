#Requires -Version 5.1
# 背景同步：從院內 NS51 抓自費品項存到 app\data\ns51-cache.json（唯讀查詢）
param([Parameter(Mandatory = $true)][string]$CachePath)
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path $PSScriptRoot) 'lib\os99\ns51_sync.ps1')
[void](Sync-Ns51CatalogToCache -CachePath $CachePath)
