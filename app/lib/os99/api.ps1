# 手術表單與自費、診斷書的共用功能（server.ps1 用 New-Module 載入，跟 TDH 其他函式隔開：兩邊有同名函式）
# 需要先設定 $Os99AppDir（app\ 的路徑）
$ErrorActionPreference = 'Stop'
foreach ($n in 'win32', 'os99', 'selfpay', 'ns51_sync', 'gmr', 'cert') { . (Join-Path $Os99AppDir "lib\os99\$n.ps1") }

# 兩個都在 app\data（不進 GitHub）：自費代碼表（含科內簡稱）與 NS51 同步下來的品項
$script:CsvPath = Join-Path $Os99AppDir 'data\selfpay-codes.csv'
$script:Ns51Cache = Join-Path $Os99AppDir 'data\ns51-cache.json'
$script:CatalogKey = ''
$script:Merged = $null

# 檔案沒變就用記憶體裡的（NS51 有四千多筆，重讀要一點時間）
function Get-SxCatalog {
    $key = @($script:CsvPath, $script:Ns51Cache | ForEach-Object { if (Test-Path $_) { $f = Get-Item $_; "$($f.LastWriteTimeUtc.Ticks)-$($f.Length)" } else { 'none' } }) -join '|'
    if (-not $script:Merged -or $key -ne $script:CatalogKey) {
        $script:Merged = Load-MergedSelfPayCatalog -CsvPath $script:CsvPath -Ns51CachePath $script:Ns51Cache
        $script:CatalogKey = $key
    }
    $script:Merged
}

function Get-SxCatalogView([bool]$Syncing) {
    $c = Get-SxCatalog
    @{ csvCount = $c.csvCount; ns51Count = $c.ns51Count; ns51SyncedAt = $c.ns51SyncedAt; syncing = $Syncing
       items = @($c.items | ForEach-Object { @{ code = $_.code; name = $_.name; price = $_.price; note = $_.note; source = $_.source } }) }
}

# NS51 品項超過一天沒更新（或還沒有）
function Test-SxCatalogStale { -not (Test-Path $script:Ns51Cache) -or ((Get-Date) - (Get-Item $script:Ns51Cache).LastWriteTime).TotalHours -ge 24 }

# 讀 OS99 手術通知 → 本機比對自費 → 院內 GMR 翻譯與補比對
function Read-SxCase([bool]$UseGmr, [string]$UserId) {
    $catalog = (Get-SxCatalog).items
    $os99 = Read-Os99Context
    $local = Match-SelfPayRemarkLocal -Remark $os99.remark -Catalog $catalog
    $r = [ordered]@{
        os99 = $os99; zhDiagnosis = $os99.diagnosis; zhProcedure = $os99.procedure
        site = (Detect-SiteLocal -Diagnosis $os99.diagnosis -Procedure $os99.procedure); reason = '治療'
        selfPayItems = @(); unmatchedRaw = @($local.unmatched | ForEach-Object { $_.raw }); gmrUsed = $false; gmrError = ''
    }
    $candidates = @($local.matched) + @(Get-ConditionalSelfPayItems -Diagnosis $os99.diagnosis -Procedure $os99.procedure -Remark $os99.remark -Catalog $catalog)
    if ($UseGmr) {
        try {
            $g = Invoke-Os99GmrAnalyze -Diagnosis $os99.diagnosis -Procedure $os99.procedure -Remark $os99.remark `
                -UnmatchedSegments $local.unmatched -Catalog $catalog -UserId $UserId
            $r.gmrUsed = $true
            if ($g.zhDiagnosis) { $r.zhDiagnosis = $g.zhDiagnosis }
            if ($g.zhProcedure) { $r.zhProcedure = $g.zhProcedure }
            if ($g.site) { $r.site = $g.site }
            if ($g.reason) { $r.reason = $g.reason }
            $candidates += @($g.extraSelfPay)
        } catch { $r.gmrError = $_.Exception.Message }
    }
    $seen = @{}
    $r.selfPayItems = @($candidates | Where-Object { $_ -and -not $seen.ContainsKey([string]$_.code) } | ForEach-Object { $seen[[string]$_.code] = 1; $_ })
    $r
}
