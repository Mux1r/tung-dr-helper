#Requires -Version 5.1
<#
  MO00 住院醫師照顧記錄自動掛名核心（整合自 mo00-resident-assign）
  提供設定讀寫、MO00 畫面格線掃描、4 組 VS 與 R1-R5 優先/候補試算、與自動填入（ESC 可中止）。
#>

$script:Mo00Loaded = $false
$script:Mo00Cfg = $null
$script:Mo00LastScan = $null

function Initialize-Mo00Core([string]$AppDir) {
    if ($script:Mo00Loaded) { return }
    Add-Type -AssemblyName System.Drawing
    if (-not ([System.Management.Automation.PSTypeName]'Mo00ResidentTool.Win32Helper').Type) {
        $glyphCs = Join-Path $AppDir 'lib\GlyphMatcher.cs'
        $coreCs  = Join-Path $AppDir 'lib\Mo00ResidentCore.cs'
        Add-Type -Path @($glyphCs, $coreCs) -ReferencedAssemblies @('System.Drawing')
    }
    try { [void][Mo00ResidentTool.Win32Helper]::SetProcessDPIAware() } catch {}
    $script:Mo00Loaded = $true
}

function Normalize-Mo00Vs([string]$raw) {
    $t = ($raw -replace '\s+', '').Trim()
    if (-not $t) { return '' }
    if ($t -like '張紘*') { return '張紘䪸' }
    return $t
}

function Get-Mo00DefaultConfig([string]$AppDir) {
    $rosterPath = Join-Path $AppDir 'defaults\mo00-roster.json'
    if (Test-Path $rosterPath) {
        try {
            $r = (Get-Content -Path $rosterPath -Raw -Encoding UTF8) | ConvertFrom-Json
            if ($r -and $r.vsGroups -and $r.residents) {
                return [ordered]@{
                    rosterVersion = [string]$r.rosterVersion
                    vsGroups      = $r.vsGroups
                    residents     = $r.residents
                    keepExisting  = $true
                    fillMode      = 'name'
                    delayMs       = 320
                }
            }
        } catch {}
    }
    return [ordered]@{
        rosterVersion = '2026.12'
        vsGroups = @(
            [ordered]@{ id = 'G1'; label = '蔡青劭 / 高永銘'; doctors = @('蔡青劭', '高永銘'); assignedR = '潘昌佑' },
            [ordered]@{ id = 'G2'; label = '張紘䪸 / 朱繡棟'; doctors = @('張紘䪸', '張紘', '張紘民', '朱繡棟'); assignedR = '林孟鈞' },
            [ordered]@{ id = 'G3'; label = '陳忠雄 / 江榮山 / 柯敏正'; doctors = @('陳忠雄', '江榮山', '柯敏正'); assignedR = '黃梓宸' },
            [ordered]@{ id = 'G4'; label = '陳世偉 / 黎瓊柱'; doctors = @('陳世偉', '黎瓊柱'); assignedR = '林挺申' }
        )
        residents = @(
            [ordered]@{ rank = 'R1'; name = '潘昌佑'; priority = $true;  minCount = 7; maxCount = 10; enabled = $true },
            [ordered]@{ rank = 'R2'; name = '黃梓宸'; priority = $true;  minCount = 7; maxCount = 10; enabled = $true },
            [ordered]@{ rank = 'R3'; name = '林挺申'; priority = $true;  minCount = 7; maxCount = 10; enabled = $true },
            [ordered]@{ rank = 'R4'; name = '林孟鈞'; priority = $false; minCount = 0; maxCount = 10; enabled = $true },
            [ordered]@{ rank = 'R5'; name = '洪于婷'; priority = $false; minCount = 0; maxCount = 10; enabled = $true }
        )
        keepExisting = $true
        fillMode     = 'name'
        delayMs      = 320
    }
}

function Load-Mo00Config([string]$AppDir) {
    if ($null -ne $script:Mo00Cfg) { return $script:Mo00Cfg }
    $cfgPath = Join-Path $AppDir 'data\mo00-config.json'
    if (Test-Path $cfgPath) {
        try {
            $obj = (Get-Content -Path $cfgPath -Raw -Encoding UTF8) | ConvertFrom-Json
            if ($obj -and $obj.vsGroups -and $obj.residents) {
                $script:Mo00Cfg = $obj
                return $script:Mo00Cfg
            }
        } catch {}
    }
    $script:Mo00Cfg = Get-Mo00DefaultConfig $AppDir
    return $script:Mo00Cfg
}

function Save-Mo00Config([string]$AppDir, $cfg) {
    $dataDir = Join-Path $AppDir 'data'
    if (-not (Test-Path $dataDir)) { New-Item -ItemType Directory -Force $dataDir | Out-Null }
    $cfgPath = Join-Path $dataDir 'mo00-config.json'
    $json = $cfg | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($cfgPath, $json, [System.Text.UTF8Encoding]::new($false))
    $script:Mo00Cfg = $cfg
}

function Match-Mo00Name([string]$ocrText, [string[]]$candidates) {
    $t = ($ocrText -replace '\s+', '').Trim()
    if (-not $t) { return '' }
    if ($t -like '張紘*') { return '張紘䪸' }
    foreach ($cand in $candidates) {
        if (-not $cand) { continue }
        if ($t -eq $cand -or $cand.Contains($t) -or $t.Contains($cand)) { return (Normalize-Mo00Vs $cand) }
    }
    $best = ''; $bestScore = 0
    foreach ($cand in $candidates) {
        if (-not $cand) { continue }
        $score = 0
        foreach ($ch in $cand.ToCharArray()) { if ($t.IndexOf($ch) -ge 0) { $score++ } }
        if ($score -gt $bestScore) { $bestScore = $score; $best = $cand }
    }
    if ($bestScore -ge 2 -or ($bestScore -eq 1 -and $t.Length -le 2)) { return (Normalize-Mo00Vs $best) }
    return $t
}

function Invoke-Mo00Scan([string]$AppDir) {
    Initialize-Mo00Core $AppDir
    $cfg = Load-Mo00Config $AppDir
    $gridInfo = [Mo00ResidentTool.Win32Helper]::FindMo00Grid()
    if ($null -eq $gridInfo) {
        throw '找不到開啟中的「住院醫囑系統 - [住院醫師照顧記錄]」視窗，請先在 MO00 點開該畫面。'
    }
    $rp = 0; $cp = 0; $sc = 3
    $rawRows = [Mo00ResidentTool.Win32Helper]::DetectGridAndPrepareOcrSheet($gridInfo, '', [ref]$rp, [ref]$cp, [ref]$sc)
    if ($rawRows.Count -eq 0) {
        throw '偵測不到「照顧記錄」表格資料列，請確認視窗未最小化且已查出病患。'
    }
    $allVs = @()
    foreach ($g in $cfg.vsGroups) { $allVs += @($g.doctors) }
    $allRs = @($cfg.residents | Where-Object { $_.name } | ForEach-Object { $_.name })

    $rows = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $rawRows.Count; $i++) {
        $rr = $rawRows[$i]
        $vs = Match-Mo00Name $rr.ExactVs $allVs
        $curR = ''
        if ($rr.ResidentHasInk) {
            $curR = Match-Mo00Name $rr.ExactResident $allRs
            if (-not $curR) { $curR = '(已掛名)' }
        }
        [void]$rows.Add([PSCustomObject]@{
            RowNum    = $i + 1
            ClickX    = $rr.ClickX
            ClickY    = $rr.ClickY
            VS        = $vs
            CurrentR  = $curR
            AssignedR = ''
            Status    = ''
        })
    }
    $script:Mo00LastScan = [PSCustomObject]@{ GridInfo = $gridInfo; Rows = $rows }
    return (Build-Mo00Allocation $AppDir)
}

function Build-Mo00Allocation([string]$AppDir) {
    $cfg = Load-Mo00Config $AppDir
    if ($null -eq $script:Mo00LastScan) {
        return [ordered]@{ scanned = $false; totalRows = 0; toFillCount = 0; summary = @() }
    }
    $rows = $script:Mo00LastScan.Rows
    $activeRs = @($cfg.residents | Where-Object { $_.enabled -and -not [string]::IsNullOrWhiteSpace($_.name) })
    $rByName = @{}; $counts = @{}
    foreach ($r in $activeRs) { $rByName[$r.name] = $r; $counts[$r.name] = 0 }

    $vsToR = @{}
    foreach ($g in $cfg.vsGroups) {
        foreach ($doc in $g.doctors) {
            if ($doc) {
                $vsToR[(Normalize-Mo00Vs $doc)] = [string]$g.assignedR
                $vsToR[$doc.Trim()] = [string]$g.assignedR
            }
        }
    }

    $pool = New-Object System.Collections.ArrayList
    foreach ($row in $rows) {
        $row.AssignedR = ''; $row.Status = ''
        if ($cfg.keepExisting -and -not [string]::IsNullOrWhiteSpace($row.CurrentR)) {
            $row.Status = '保留既有'
            if ($counts.ContainsKey($row.CurrentR)) { $counts[$row.CurrentR]++ }
        } else {
            [void]$pool.Add($row)
        }
    }

    $priorityRs    = @($activeRs | Where-Object { $_.priority })
    $nonPriorityRs = @($activeRs | Where-Object { -not $_.priority })

    # Round 1: 優先 R 對應自己的 VS（未達上限）
    $rem1 = New-Object System.Collections.ArrayList
    foreach ($row in $pool) {
        $mappedR = $vsToR[$row.VS]
        if ($mappedR -and $rByName.ContainsKey($mappedR) -and $rByName[$mappedR].priority) {
            if ($counts[$mappedR] -lt [int]$rByName[$mappedR].maxCount) {
                $row.AssignedR = $mappedR; $row.Status = '對應VS'; $counts[$mappedR]++; continue
            }
        }
        [void]$rem1.Add($row)
    }

    # Round 2: 優先 R 補滿下限 minCount（人數最少優先）
    $rem2 = New-Object System.Collections.ArrayList
    foreach ($row in $rem1) {
        $needy = @($priorityRs | Where-Object { $counts[$_.name] -lt [int]$_.minCount -and $counts[$_.name] -lt [int]$_.maxCount } | Sort-Object { $counts[$_.name] })
        if ($needy.Count -gt 0) {
            $pick = $needy[0]
            $row.AssignedR = $pick.name; $row.Status = '補滿下限'; $counts[$pick.name]++
        } else { [void]$rem2.Add($row) }
    }

    # Round 3: 優先 R 先掛滿上限 maxCount（預設 10 個）才輪到候補
    $rem3 = New-Object System.Collections.ArrayList
    foreach ($row in $rem2) {
        $availPri = @($priorityRs | Where-Object { $counts[$_.name] -lt [int]$_.maxCount } | Sort-Object { $counts[$_.name] })
        if ($availPri.Count -gt 0) {
            $pick = $availPri[0]
            $row.AssignedR = $pick.name; $row.Status = '優先補滿'; $counts[$pick.name]++
        } else { [void]$rem3.Add($row) }
    }

    # Round 4: 所有優先 R 皆滿上限後，候補 R 對應自己的 VS
    $rem4 = New-Object System.Collections.ArrayList
    foreach ($row in $rem3) {
        $mappedR = $vsToR[$row.VS]
        if ($mappedR -and $rByName.ContainsKey($mappedR) -and (-not $rByName[$mappedR].priority)) {
            if ($counts[$mappedR] -lt [int]$rByName[$mappedR].maxCount) {
                $row.AssignedR = $mappedR; $row.Status = '對應VS(候補)'; $counts[$mappedR]++; continue
            }
        }
        [void]$rem4.Add($row)
    }

    # Round 5: 剩餘空位由候補 R 平均分配至上限
    foreach ($row in $rem4) {
        $avail = @($nonPriorityRs | Where-Object { $counts[$_.name] -lt [int]$_.maxCount } | Sort-Object { $counts[$_.name] })
        if ($avail.Count -gt 0) {
            $pick = $avail[0]
            $row.AssignedR = $pick.name; $row.Status = '空位候補'; $counts[$pick.name]++
        } else { $row.Status = '皆達上限' }
    }

    $summary = New-Object System.Collections.ArrayList
    $toFill = 0
    $existMap = @{}; $addMap = @{}; $vsBreak = @{}
    foreach ($r in $activeRs) { $existMap[$r.name] = 0; $addMap[$r.name] = 0; $vsBreak[$r.name] = @{} }

    foreach ($row in $rows) {
        $owner = ''
        if ($row.AssignedR) {
            $toFill++
            $owner = $row.AssignedR
            if ($addMap.ContainsKey($owner)) { $addMap[$owner]++ }
        } elseif ($row.CurrentR -and $existMap.ContainsKey($row.CurrentR)) {
            $owner = $row.CurrentR
            $existMap[$owner]++
        }
        if ($owner -and $vsBreak.ContainsKey($owner)) {
            $vn = if ($row.VS) { $row.VS } else { '未知VS' }
            if (-not $vsBreak[$owner].ContainsKey($vn)) { $vsBreak[$owner][$vn] = 0 }
            $vsBreak[$owner][$vn]++
        }
    }

    foreach ($r in $activeRs) {
        $ex = $existMap[$r.name]; $ad = $addMap[$r.name]; $tot = $ex + $ad
        $vsList = @($vsBreak[$r.name].GetEnumerator() | Sort-Object Value -Descending | ForEach-Object {
            [ordered]@{ vs = $_.Name; count = $_.Value }
        })
        [void]$summary.Add([ordered]@{
            rank     = [string]$r.rank
            name     = [string]$r.name
            priority = [bool]$r.priority
            minCount = [int]$r.minCount
            maxCount = [int]$r.maxCount
            existing = $ex
            added    = $ad
            total    = $tot
            shortage = ([bool]$r.priority -and $tot -lt [int]$r.minCount)
            vsCounts = $vsList
        })
    }

    return [ordered]@{
        scanned     = $true
        totalRows   = $rows.Count
        toFillCount = $toFill
        summary     = @($summary)
    }
}

function Invoke-Mo00Fill([string]$AppDir) {
    Initialize-Mo00Core $AppDir
    $cfg = Load-Mo00Config $AppDir
    if ($null -eq $script:Mo00LastScan) { throw '請先按「讀取 MO00 並試算」。' }
    $alloc = Build-Mo00Allocation $AppDir
    if ($alloc.toFillCount -eq 0) {
        return [ordered]@{ ok = $true; filled = 0; aborted = $false; message = '目前沒有需要新增填寫的病患列。' }
    }
    $targets = @($script:Mo00LastScan.Rows | Where-Object { -not [string]::IsNullOrWhiteSpace($_.AssignedR) })
    if ($targets.Count -eq 0) {
        return [ordered]@{ ok = $true; filled = 0; total = 0; aborted = $false; message = '目前沒有需要新增填寫的病患列。' }
    }
    $rCodeMap = @{}
    foreach ($r in $cfg.residents) { if ($r.name) { $rCodeMap[$r.name] = $r.code } }
    $fresh = [Mo00ResidentTool.Win32Helper]::FindMo00Grid()
    if (-not $fresh) {
        throw '找不到開啟中的「住院醫師照顧記錄」視窗（可能已關閉或切換畫面），已中止以免誤填。'
    }
    $dx = $fresh.FormLeft - $script:Mo00LastScan.GridInfo.FormLeft
    $dy = $fresh.FormTop  - $script:Mo00LastScan.GridInfo.FormTop
    $mainHwnd = $fresh.MainHwnd

    $xs = [int[]]@($targets | ForEach-Object { [int]($_.ClickX + $dx) })
    $ys = [int[]]@($targets | ForEach-Object { [int]($_.ClickY + $dy) })
    $vals = [string[]]@($targets | ForEach-Object {
        if ($cfg.fillMode -eq 'code' -and $rCodeMap[$_.AssignedR]) { [string]$rCodeMap[$_.AssignedR] } else { [string]$_.AssignedR }
    })
    $delay = if ($cfg.delayMs -and [int]$cfg.delayMs -ge 100) { [int]$cfg.delayMs } else { 320 }
    $aborted = $false
    $filled = [Mo00ResidentTool.Win32Helper]::FillCells($mainHwnd, $xs, $ys, $vals, $delay, [ref]$aborted)
    $msg = if ($aborted) { "已按 ESC 中止（已完成 $filled / $($targets.Count) 筆）" } else { "已完成自動填寫 $filled 筆！請回 MO00 畫面確認後再按「完成」存檔。" }
    return [ordered]@{ ok = $true; filled = $filled; total = $targets.Count; aborted = $aborted; message = $msg }
}
