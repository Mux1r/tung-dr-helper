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
        } catch { Write-ServerLog "讀不到 $rosterPath，改用程式內建的名單：$($_.Exception.Message)" }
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
            Write-ServerLog "$cfgPath 內容不完整，MO00 分配改用預設名單"
        } catch { Write-ServerLog "讀不到 $cfgPath，MO00 分配改用預設名單：$($_.Exception.Message)" }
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
            Sig       = [string]$rr.RowSig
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

    $rankOrder = @{}
    for ($idx = 0; $idx -lt $activeRs.Count; $idx++) {
        $rr = $activeRs[$idx]
        $rk = ([string]$rr.rank).Trim().ToUpper()
        if ($rk -match '^R(\d+)$') { $rankOrder[$rr.name] = [int]$Matches[1] * 100 + $idx }
        else { $rankOrder[$rr.name] = 9000 + $idx }
    }

    $priorityRs    = @($activeRs | Where-Object { $_.priority }       | Sort-Object { $rankOrder[$_.name] })
    $nonPriorityRs = @($activeRs | Where-Object { -not $_.priority } | Sort-Object { $rankOrder[$_.name] })

    # 計算讓所有優先 R 達成 minCount（預設 7 人）還缺多少名額
    $totalMinNeed = 0
    foreach ($r in $priorityRs) {
        $targetMin = [Math]::Min([int]$r.minCount, [int]$r.maxCount)
        if ($counts[$r.name] -lt $targetMin) { $totalMinNeed += ($targetMin - $counts[$r.name]) }
    }

    # 輔助：決定從剩餘池挑哪一筆跨組病人（優先借非優先 R 的 VS → 未知 VS → 職級較後的優先 R，保留高優先 R 的自家 VS）
    function Get-Mo00BorrowWeight($row, [string]$forR) {
        $mappedR = $vsToR[$row.VS]
        if (-not $mappedR -or -not $rByName.ContainsKey($mappedR)) { return 1 }   # 未知／未對應 VS
        if (-not $rByName[$mappedR].priority) { return 0 }                       # 非優先 R（如 R4）的 VS，最優先借用
        if ($mappedR -eq $forR) { return -1 }                                    # 自己 VS
        return (10000 - $rankOrder[$mappedR])                                    # 職級越後面（如 R3→R2）越先借用
    }

    $rem = New-Object System.Collections.ArrayList
    foreach ($row in $pool) { [void]$rem.Add($row) }

    if ($rem.Count -ge $totalMinNeed) {
        # 病人足夠讓所有優先 R 都滿 7 人：
        # Phase 1: 優先 R（R1→R2→R3）先拿自己 VS，但先以 minCount（7 人）為上限，避免單人先搶到 10 人害別人未滿 7 人
        foreach ($r in $priorityRs) {
            $targetMin = [Math]::Min([int]$r.minCount, [int]$r.maxCount)
            $nextRem = New-Object System.Collections.ArrayList
            foreach ($row in $rem) {
                if ($counts[$r.name] -lt $targetMin -and $vsToR[$row.VS] -eq $r.name) {
                    $row.AssignedR = $r.name; $row.Status = '對應VS'; $counts[$r.name]++
                } else {
                    [void]$nextRem.Add($row)
                }
            }
            $rem = $nextRem
        }

        # Phase 2: 優先 R 依序（R1→R2→R3）補滿 minCount（7 人），優先借用非優先 R 的 VS，保留自家 VS
        foreach ($r in $priorityRs) {
            $targetMin = [Math]::Min([int]$r.minCount, [int]$r.maxCount)
            while ($counts[$r.name] -lt $targetMin -and $rem.Count -gt 0) {
                $bestIdx = 0; $bestW = [int]::MaxValue
                for ($i = 0; $i -lt $rem.Count; $i++) {
                    $w = Get-Mo00BorrowWeight $rem[$i] $r.name
                    if ($w -lt $bestW) { $bestW = $w; $bestIdx = $i }
                }
                $pickRow = $rem[$bestIdx]
                $rem.RemoveAt($bestIdx)
                $pickRow.AssignedR = $r.name; $pickRow.Status = '補滿下限'; $counts[$r.name]++
            }
        }
    } else {
        # 病人總數不足以讓所有優先 R 都滿 7 人：
        # 嚴格依「滿 7 人為原則，R1 最優先 → 再來 R2 → 再來 R3」依序填滿，每人先拿自家 VS 再跨組補到 7 人
        foreach ($r in $priorityRs) {
            $targetMin = [Math]::Min([int]$r.minCount, [int]$r.maxCount)
            # 先拿自己 VS 到 7 人
            $nextRem = New-Object System.Collections.ArrayList
            foreach ($row in $rem) {
                if ($counts[$r.name] -lt $targetMin -and $vsToR[$row.VS] -eq $r.name) {
                    $row.AssignedR = $r.name; $row.Status = '對應VS'; $counts[$r.name]++
                } else {
                    [void]$nextRem.Add($row)
                }
            }
            $rem = $nextRem
            # 不足 7 人時再跨組補齊（優先借非優先 VS → 職級較後的 VS）
            while ($counts[$r.name] -lt $targetMin -and $rem.Count -gt 0) {
                $bestIdx = 0; $bestW = [int]::MaxValue
                for ($i = 0; $i -lt $rem.Count; $i++) {
                    $w = Get-Mo00BorrowWeight $rem[$i] $r.name
                    if ($w -lt $bestW) { $bestW = $w; $bestIdx = $i }
                }
                $pickRow = $rem[$bestIdx]
                $rem.RemoveAt($bestIdx)
                $pickRow.AssignedR = $r.name; $pickRow.Status = '補滿下限'; $counts[$r.name]++
            }
        }
    }

    # Phase 3: 所有優先 R 皆已達 7 人（或總數 > 21）後，先拿回各自 VS 的溢出病人（上限 maxCount=10，依 R1→R2→R3）
    foreach ($r in $priorityRs) {
        $nextRem = New-Object System.Collections.ArrayList
        foreach ($row in $rem) {
            if ($counts[$r.name] -lt [int]$r.maxCount -and $vsToR[$row.VS] -eq $r.name) {
                $row.AssignedR = $r.name; $row.Status = '對應VS'; $counts[$r.name]++
            } else {
                [void]$nextRem.Add($row)
            }
        }
        $rem = $nextRem
    }

    # Phase 4: 優先 R 全部補滿上限 maxCount（預設 R1+R2+R3 = 30 人）前絕不輪到 R4；人數少優先，同人數時 R1→R2→R3
    $remAfterPri = New-Object System.Collections.ArrayList
    foreach ($row in $rem) {
        $availPri = @($priorityRs | Where-Object { $counts[$_.name] -lt [int]$_.maxCount } | Sort-Object @{Expression={ $counts[$_.name] }}, @{Expression={ $rankOrder[$_.name] }})
        if ($availPri.Count -gt 0) {
            $pick = $availPri[0]
            $row.AssignedR = $pick.name; $row.Status = '優先補滿'; $counts[$pick.name]++
        } else { [void]$remAfterPri.Add($row) }
    }

    # Phase 5: 超過 30 人（所有優先 R 皆滿上限）後才輪到候補 R（依 R4→R5 順序，先拿對應 VS 再補滿至上限）
    foreach ($r in $nonPriorityRs) {
        $nextRem = New-Object System.Collections.ArrayList
        foreach ($row in $remAfterPri) {
            if ($counts[$r.name] -lt [int]$r.maxCount -and $vsToR[$row.VS] -eq $r.name) {
                $row.AssignedR = $r.name; $row.Status = '對應VS(候補)'; $counts[$r.name]++
            } else {
                [void]$nextRem.Add($row)
            }
        }
        $remAfterPri = $nextRem
        $nextRem2 = New-Object System.Collections.ArrayList
        foreach ($row in $remAfterPri) {
            if ($counts[$r.name] -lt [int]$r.maxCount) {
                $row.AssignedR = $r.name; $row.Status = '空位候補'; $counts[$r.name]++
            } else {
                [void]$nextRem2.Add($row)
            }
        }
        $remAfterPri = $nextRem2
    }
    foreach ($row in $remAfterPri) { $row.Status = '皆達上限' }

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

# 比對兩次掃描是不是同一批病人、同樣的順序；一樣回傳空字串，不一樣回傳原因
function Compare-Mo00Rows([object[]]$Old, [object[]]$New) {
    if ($Old.Count -ne $New.Count) { return "試算時 $($Old.Count) 列，現在 $($New.Count) 列" }
    for ($i = 0; $i -lt $Old.Count; $i++) {
        if ([string]$Old[$i].Sig -cne [string]$New[$i].RowSig) { return "第 $($i + 1) 列的病人不同" }
        if ([bool]$Old[$i].CurrentR -ne [bool]$New[$i].ResidentHasInk) { return "第 $($i + 1) 列的住院醫師欄已經變動" }
    }
    ''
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
    # 填之前重掃一次：重新查詢、排序或捲動過的話，同一個位置已經是別的病人，用舊座標會填錯人
    $rp = 0; $cp = 0; $sc = 3
    $nowRows = @([Mo00ResidentTool.Win32Helper]::DetectGridAndPrepareOcrSheet($fresh, '', [ref]$rp, [ref]$cp, [ref]$sc))
    $diff = Compare-Mo00Rows @($script:Mo00LastScan.Rows) $nowRows
    if ($diff) { throw "MO00 的畫面跟試算時不一樣（$diff），沒有填寫。請重新按「讀取 MO00 並試算」，確認後再填。" }
    $mainHwnd = $fresh.MainHwnd
    $formHwnd = $fresh.FormHwnd
    $gridHwnd = $fresh.GridHwnd

    $gInfo = $fresh
    $cellW = 76
    $cellH = 22
    if ($gInfo.ColXs -and $gInfo.ColXs.Length -gt ($gInfo.ResidentColIdx + 1)) {
        $cellW = [Math]::Max(30, [int]($gInfo.ColXs[$gInfo.ResidentColIdx + 1] - $gInfo.ColXs[$gInfo.ResidentColIdx]))
    }
    if ($gInfo.RowYs -and $gInfo.RowYs.Length -ge 3) {
        $cellH = [Math]::Max(14, [int]($gInfo.RowYs[2] - $gInfo.RowYs[1]))
    }

    $xs = [int[]]@($targets | ForEach-Object { [int]$nowRows[$_.RowNum - 1].ClickX })   # 用剛剛重掃的位置
    $ys = [int[]]@($targets | ForEach-Object { [int]$nowRows[$_.RowNum - 1].ClickY })
    $vals = [string[]]@($targets | ForEach-Object {
        if ($cfg.fillMode -eq 'code' -and $rCodeMap[$_.AssignedR]) { [string]$rCodeMap[$_.AssignedR] } else { [string]$_.AssignedR }
    })
    $delay = if ($cfg.delayMs -and [int]$cfg.delayMs -ge 100) { [int]$cfg.delayMs } else { 320 }
    $aborted = $false
    $verified = 0
    $retries = 0
    $filled = [Mo00ResidentTool.Win32Helper]::FillCellsVerified($mainHwnd, $formHwnd, $gridHwnd, $xs, $ys, $cellW, $cellH, $vals, $delay, [ref]$aborted, [ref]$verified, [ref]$retries)
    # 填完再掃一次，核對每一列還是原來的病人、姓名也是試算的那位（只看格子有沒有字，填錯列也會算通過）
    $wrong = @(); $unread = @()
    if (-not $aborted) {
        $allRs = @($cfg.residents | Where-Object { $_.name } | ForEach-Object { $_.name })
        $end = [Mo00ResidentTool.Win32Helper]::FindMo00Grid()
        $after = if ($end) { @([Mo00ResidentTool.Win32Helper]::DetectGridAndPrepareOcrSheet($end, '', [ref]$rp, [ref]$cp, [ref]$sc)) } else { @() }
        foreach ($t in $targets) {
            $a = if ($t.RowNum -le $after.Count) { $after[$t.RowNum - 1] } else { $null }
            if (-not $a -or $a.RowSig -cne $t.Sig) { $wrong += $t.RowNum; continue }
            $got = ([string]$a.ExactResident).Trim()
            if (-not $got) { $unread += $t.RowNum }   # 空白，或有字但讀不出來：沒有核對到，不能算通過
            elseif ($got -ne [string]$rCodeMap[$t.AssignedR] -and (Match-Mo00Name $got $allRs) -ne $t.AssignedR) { $wrong += $t.RowNum }
        }
    }
    $check = @()
    if ($wrong.Count) { $check += "第 $($wrong -join '、') 列的病人或姓名跟試算不同" }
    if ($unread.Count) { $check += "第 $($unread -join '、') 列空白或讀不出姓名" }
    $msg = if ($check.Count) {
        "已填入 $verified / $($targets.Count) 筆，但$($check -join '，')，請在 MO00 逐列核對後再按「完成」存檔。"
    } elseif ($aborted) {
        "已按 ESC 中止（已完成 $filled / $($targets.Count) 筆）"
    } elseif ($verified -lt $targets.Count) {
        $miss = $targets.Count - $verified
        "已填入 $verified / $($targets.Count) 筆（自動補漏 $retries 次後仍有 $miss 列空白），請回 MO00 畫面確認後再按「完成」存檔。"
    } elseif ($retries -gt 0) {
        "已完成自動填寫 $($targets.Count) 筆（含自動補漏 $retries 筆，全數驗收通過）！請回 MO00 畫面確認後再按「完成」存檔。"
    } else {
        "已完成自動填寫 $($targets.Count) 筆（全數驗收通過）！請回 MO00 畫面確認後再按「完成」存檔。"
    }
    return [ordered]@{ ok = $true; filled = $verified; total = $targets.Count; retried = $retries; aborted = $aborted; warn = [bool]($check.Count -or $verified -lt $targets.Count); message = $msg }
}
