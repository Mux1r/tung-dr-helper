# Self-pay code catalog loader & local fuzzy matcher (PowerShell 5.1)

function Get-ExactCodeKey {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $t = $Text.Trim().ToUpperInvariant()
    $t = $t -replace '[－–—]', '-' -replace '＃', '#' -replace '＋', '+' -replace '／', '/'
    return ($t -replace '\s+', '')
}

function Normalize-CodeToken {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $t = $Text.Trim().ToUpperInvariant()
    # Fullwidth to ASCII for common chars
    $t = $t -replace '＋', '+' -replace '－', '-' -replace '／', '/' -replace '×', 'X' -replace '＊', '*'
    # Keep only A-Z, 0-9, and CJK
    return ($t -replace '[^A-Z0-9\u4E00-\u9FFF]', '')
}

function Extract-PrimaryCode {
    param([string]$RawCode)
    if ([string]::IsNullOrWhiteSpace($RawCode)) { return '' }
    $c = $RawCode.Trim()
    # e.g. "GS-85/(單次)" -> "GS-85", "CM001 / H301-7" -> "CM001", "E314-2#" -> "E314-2#"
    if ($c -match '^([A-Za-z0-9\-#]+)') {
        return $Matches[1].Trim()
    }
    return $c
}

function Load-SelfPayCatalog {
    param([string]$CsvPath)
    if (-not (Test-Path $CsvPath)) {
        return @()   # 這台電腦沒有自費代碼表：只用 NS51 同步的品項（比不到科內簡稱）
    }
    $rows = Import-Csv -Path $CsvPath -Encoding UTF8
    $catalog = New-Object System.Collections.ArrayList
    foreach ($r in $rows) {
        $rawCode = ($r.'院內收費代碼' + '').Trim()
        if ([string]::IsNullOrWhiteSpace($rawCode)) { continue }
        $primary = Extract-PrimaryCode $rawCode
        $name = ($r.'品項名稱與規格' + '').Trim()
        $cat = ($r.'類別' + '').Trim()
        $price = ($r.'費用 (NT$)' + '').Trim()
        $note = ($r.'備註與簡稱' + '').Trim()

        # Build alias list from rawCode splits, note "簡稱: ..." splits, and English/code tokens in name
        $aliases = New-Object System.Collections.Generic.HashSet[string]
        [void]$aliases.Add($primary)
        foreach ($part in ($rawCode -split '[/、,，\s]+')) {
            $p = $part.Trim('()（） ')
            if ($p.Length -ge 2 -and $p -notmatch '^單次$') { [void]$aliases.Add($p) }
        }
        if ($note -match '簡稱\s*[:：]\s*(.+)') {
            $aliasStr = $Matches[1] -replace '\([^)]*\)', '' -replace '（[^）]*）', ''
            foreach ($a in ($aliasStr -split '[/、,，]+')) {
                $at = $a.Trim()
                if ($at.Length -ge 2) { [void]$aliases.Add($at) }
            }
        }
        # Extract model-like tokens from name (e.g. RK-THT-1, HAR23, LF2019, NasoPore, Floseal, Tisseel)
        foreach ($m in [regex]::Matches($name, '[A-Za-z][A-Za-z0-9\-]{2,}')) {
            $tok = $m.Value.Trim('-')
            if ($tok.Length -ge 3 -and $tok -notin @('Medtronic','Stryker','Ethicon','Bard','USA','Plus','Nasal','Dressing','Surgical','Trauma','Blood','Kit','Skin','Closure','Bone','Graft','Level','Tissue','Wound','Liquid','Scope','Injectable','Substitute','Bioabsorbable','Mesh','Topical','Adhesive','Sealant','System','Putty','Matrix')) {
                [void]$aliases.Add($tok)
            }
        }

        $normAliases = @()
        foreach ($a in $aliases) {
            $na = Normalize-CodeToken $a
            if ($na.Length -ge 2) { $normAliases += $na }
        }

        [void]$catalog.Add([PSCustomObject]@{
            code        = $primary
            exactCode   = (Get-ExactCodeKey $primary)
            rawCode     = $rawCode
            category    = $cat
            name        = $name
            price       = $price
            note        = $note
            source      = 'csv'
            aliases     = @($aliases)
            normCode    = (Normalize-CodeToken $primary)
            normAliases = @($normAliases | Select-Object -Unique)
        })
    }
    return @($catalog)
}

function Load-MergedSelfPayCatalog {
    param(
        [string]$CsvPath,
        [string]$Ns51CachePath = ''
    )
    $csvItems = Load-SelfPayCatalog -CsvPath $CsvPath
    $merged = New-Object System.Collections.ArrayList
    $byExact = @{}
    $csvByNorm = @{}
    $byAliasNorm = @{}
    $ambigAlias = @{}
    foreach ($it in $csvItems) {
        [void]$merged.Add($it)
        if (-not $byExact.ContainsKey($it.exactCode)) { $byExact[$it.exactCode] = $it }
        if (-not $csvByNorm.ContainsKey($it.normCode)) { $csvByNorm[$it.normCode] = New-Object System.Collections.ArrayList }
        [void]$csvByNorm[$it.normCode].Add($it)
        foreach ($na in $it.normAliases) {
            if ($na -eq $it.normCode) { continue }
            if ($byAliasNorm.ContainsKey($na) -and $byAliasNorm[$na] -ne $it) {
                $ambigAlias[$na] = $true
            } else {
                $byAliasNorm[$na] = $it
            }
        }
    }

    $ns51Count = 0
    $ns51SyncedAt = ''
    if (-not [string]::IsNullOrWhiteSpace($Ns51CachePath) -and (Test-Path $Ns51CachePath)) {
        try {
            $cache = ([System.IO.File]::ReadAllText($Ns51CachePath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
            $ns51SyncedAt = ($cache.syncedAt + '')
            $ns51Count = [int]$cache.count
            # 先統計 NS51 完整代碼集合與去連字號後的出現次數，避免 ENT-2-3 與 ENT-23 這類不同品項互蓋
            $nsExactSet = New-Object System.Collections.Generic.HashSet[string]
            $nsNormCount = @{}
            foreach ($n in $cache.items) {
                $c0 = ($n.code + '').Trim()
                if (-not $c0) { continue }
                $ek0 = Get-ExactCodeKey $c0
                if ($nsExactSet.Add($ek0)) {
                    $nc0 = Normalize-CodeToken $c0
                    $nsNormCount[$nc0] = 1 + [int]$nsNormCount[$nc0]
                }
            }
            $seenNsExact = New-Object System.Collections.Generic.HashSet[string]
            foreach ($n in $cache.items) {
                $code = ($n.code + '').Trim()
                if ([string]::IsNullOrWhiteSpace($code)) { continue }
                $exact = Get-ExactCodeKey $code
                if (-not $seenNsExact.Add($exact)) { continue }
                $nc = Normalize-CodeToken $code

                $ex = $null
                if ($byExact.ContainsKey($exact)) {
                    # 1. 完整代碼完全一致（含連字號與 #）：直接對應，絕不與其他品項混淆
                    $ex = $byExact[$exact]
                } elseif ([int]$nsNormCount[$nc] -eq 1) {
                    # 2. 只有在該去符號代碼於 NS51 全院唯一、且 CSV 原本代碼不存在於 NS51 時，才校正為 NS51 院內代碼（如 ORTH-779 → ORTH779、CM001 / H301-7 → H301-7）
                    if ($csvByNorm.ContainsKey($nc)) {
                        $unmatchedCsv = @($csvByNorm[$nc] | Where-Object { -not $nsExactSet.Contains($_.exactCode) })
                        if ($unmatchedCsv.Count -eq 1) { $ex = $unmatchedCsv[0] }
                    }
                    if (-not $ex -and $byAliasNorm.ContainsKey($nc) -and -not $ambigAlias[$nc] -and -not $nsExactSet.Contains($byAliasNorm[$nc].exactCode)) {
                        $ex = $byAliasNorm[$nc]
                    }
                }

                if ($ex) {
                    if ($ex.exactCode -ne $exact) {
                        $oldCode = $ex.code
                        $oldNorm = $ex.normCode
                        if ($oldCode -and ($ex.aliases -notcontains $oldCode)) { $ex.aliases = @($ex.aliases) + @($oldCode) }
                        if ($oldNorm -and ($ex.normAliases -notcontains $oldNorm)) { $ex.normAliases = @($ex.normAliases) + @($oldNorm) }
                        if ($code -and ($ex.aliases -notcontains $code)) { $ex.aliases = @($code) + @($ex.aliases) }
                        if ($nc -and ($ex.normAliases -notcontains $nc)) { $ex.normAliases = @($nc) + @($ex.normAliases) }
                        $ex.code = $code
                        $ex.exactCode = $exact
                        $ex.normCode = $nc
                        $byExact[$exact] = $ex
                    }
                    # Enrich existing CSV entry if price was '-' or empty
                    if (([string]::IsNullOrWhiteSpace($ex.price) -or $ex.price -eq '-') -and -not [string]::IsNullOrWhiteSpace($n.price)) {
                        $ex.price = $n.price
                    }
                    continue
                }
                $nm = ($n.name + '').Trim()
                $itemObj = [PSCustomObject]@{
                    code        = $code
                    exactCode   = $exact
                    rawCode     = $code
                    category    = 'NS51院內同步'
                    name        = $nm
                    price       = ($n.price + '').Trim()
                    note        = if ($n.unit) { "單位: $($n.unit)" } else { '' }
                    source      = 'ns51'
                    aliases     = @($code)
                    normCode    = $nc
                    normAliases = @($nc)
                }
                $byExact[$exact] = $itemObj
                [void]$merged.Add($itemObj)
            }
        } catch {}
    }

    return [PSCustomObject]@{
        items        = @($merged)
        csvCount     = $csvItems.Count
        ns51Count    = $ns51Count
        ns51SyncedAt = $ns51SyncedAt
    }
}

function Parse-RemarkSegments {
    param([string]$Remark)
    if ([string]::IsNullOrWhiteSpace($Remark)) { return @() }
    $clean = $Remark -replace '＋', '+' -replace '、', ',' -replace '，', ',' -replace '；', ';' -replace "`r`n", "`n" -replace "`r", "`n"
    # Split on +, comma, semicolon, newline, &
    $rawParts = $clean -split '[\+,;\n&]+'
    $segments = @()
    foreach ($rp in $rawParts) {
        $s = $rp.Trim()
        if ([string]::IsNullOrWhiteSpace($s)) { continue }
        $qty = 1
        # Detect trailing or leading quantity like "x2", "*2", "×2", "2支", "2盒", "2組", "(2)"
        if ($s -match '(?i)(?:[x×\*]\s*(\d+)|(\d+)\s*[支個盒組瓶片條包顆])\s*$') {
            $qStr = if ($Matches[1]) { $Matches[1] } else { $Matches[2] }
            $qty = [Math]::Max(1, [int]$qStr)
            $s = ($s -replace '(?i)(?:[x×\*]\s*\d+|\d+\s*[支個盒組瓶片條包顆])\s*$', '').Trim()
        } elseif ($s -match '\((\d+)\)\s*$') {
            $qty = [Math]::Max(1, [int]$Matches[1])
            $s = ($s -replace '\(\d+\)\s*$', '').Trim()
        }
        if (-not [string]::IsNullOrWhiteSpace($s)) {
            $segments += [PSCustomObject]@{
                raw = $rp.Trim()
                token = $s
                qty = $qty
            }
        }
    }
    return $segments
}

# 3D / 3-D / 3D-Scope / 3D endoscope ... -> 2899905. Not 3D navigation (8399925), 3D printing,
# or product codes / names such as D112-3D and 3DMAX.
$script:Scope3DPattern = '(?i)(?<![A-Z0-9\-])3\s*-?\s*D(?=[\s\-]*(?:endo)?scop|(?![A-Z0-9]))(?!\s*-?\s*(?:導航|navi|列印|print|聚左旋))'

# Operating room OR22 / hybrid OR / hybrid room. "OR-2-2" is a real item code and must not match here.
$script:HybridOrPattern = '(?i)\bOR\s*-?\s*22\b|hybrid\s*or\b|hybrid\s*room'

function Test-HybridOrOnly {
    param([string]$Text)
    if ($Text -notmatch $script:HybridOrPattern) { return $false }
    return ((Normalize-CodeToken ($Text -replace $script:HybridOrPattern, '')) -eq '')
}

function Test-Scope3DOnly {
    param([string]$Text)
    if ($Text -notmatch $script:Scope3DPattern) { return $false }
    $rest = $Text -replace $script:Scope3DPattern, '' -replace '(?i)(endo)?scop(e|ic|y)|surgery|內視鏡|微創|複雜|手術|技術費|自費', ''
    return ((Normalize-CodeToken $rest) -eq '')
}

function Match-SelfPayRemarkLocal {
    param(
        [string]$Remark,
        [array]$Catalog
    )
    $segments = Parse-RemarkSegments -Remark $Remark
    $matched = New-Object System.Collections.ArrayList
    $unmatched = New-Object System.Collections.ArrayList
    $seenCodes = New-Object System.Collections.Generic.HashSet[string]

    foreach ($seg in $segments) {
        $tok = $seg.token
        $exact = Get-ExactCodeKey $tok
        $norm = Normalize-CodeToken $tok
        if ($norm.Length -lt 2) { continue }
        # Room name only: handled by Get-ConditionalSelfPayItems (would otherwise normalize to item OR-2-2)
        if (Test-HybridOrOnly $tok) { continue }

        $hit = $null
        $confidence = ''

        # 1. Exact primary code match (preserves hyphens & #, so ENT-2-3 and ENT-23 never collide)
        foreach ($item in $Catalog) {
            $itemExact = if ($item.exactCode) { $item.exactCode } else { Get-ExactCodeKey $item.code }
            if ($itemExact -eq $exact) {
                $hit = $item; $confidence = 'exact'; break
            }
        }

        # 1a. Normalized primary code match ONLY when unambiguous across the entire catalog
        $normHits = @()
        if (-not $hit) {
            $normHits = @($Catalog | Where-Object { $_.normCode -eq $norm })
            if ($normHits.Count -eq 1) {
                $hit = $normHits[0]; $confidence = 'exact'
            }
        }

        # 1b. 3D / 3D-Scope -> 2899905 (technique fee, always qty 1)
        if (-not $hit -and (Test-Scope3DOnly $tok)) {
            $hit = $Catalog | Where-Object { $_.normCode -eq '2899905' } | Select-Object -First 1
            if ($hit) {
                $confidence = 'rule'
                $seg.qty = 1
                if ($seenCodes.Contains($hit.code)) { continue }
            }
        }

        # 2. Alias match (skip if token is already an ambiguous primary code like ENT23 -> ENT-2-3 vs ENT-23)
        if (-not $hit -and $normHits.Count -eq 0) {
            $exactAliasHits = @($Catalog | Where-Object {
                ($_.aliases | Where-Object { (Get-ExactCodeKey $_) -eq $exact }).Count -gt 0
            })
            if ($exactAliasHits.Count -eq 1) {
                $hit = $exactAliasHits[0]; $confidence = 'alias'
            } else {
                $aliasHits = @($Catalog | Where-Object { $_.normAliases -contains $norm })
                if ($aliasHits.Count -eq 1) {
                    $hit = $aliasHits[0]; $confidence = 'alias'
                }
            }
        }

        # 3. Substring match on normalized alias or name (only if unique, non-ambiguous, and token >= 4 chars)
        if (-not $hit -and $normHits.Count -eq 0 -and $norm.Length -ge 4) {
            $subHits = @($Catalog | Where-Object {
                ($_.normCode -eq $norm) -or
                ($_.normAliases | Where-Object { $_ -like "*$norm*" -or ($_.Length -ge 4 -and $norm -like "*$_*") }).Count -gt 0 -or
                ((Normalize-CodeToken $_.name) -like "*$norm*")
            })
            if ($subHits.Count -eq 1) {
                $hit = $subHits[0]; $confidence = 'fuzzy'
            }
        }

        if ($hit) {
            if (-not $seenCodes.Contains($hit.code)) {
                [void]$seenCodes.Add($hit.code)
                [void]$matched.Add([PSCustomObject]@{
                    code       = $hit.code
                    name       = $hit.name
                    price      = $hit.price
                    category   = $hit.category
                    qty        = $seg.qty
                    sourceText = $seg.raw
                    confidence = $confidence
                })
            } else {
                # Same code appeared twice -> accumulate qty
                foreach ($m in $matched) {
                    if ($m.code -eq $hit.code) { $m.qty += $seg.qty; break }
                }
            }
        } else {
            [void]$unmatched.Add($seg)
        }
    }

    return [PSCustomObject]@{
        matched   = @($matched)
        unmatched = @($unmatched)
    }
}

function Get-ConditionalSelfPayItems {
    param(
        [string]$Diagnosis,
        [string]$Procedure,
        [string]$Remark,
        [array]$Catalog
    )
    $allText = "$Diagnosis `n $Procedure `n $Remark"
    $extras = New-Object System.Collections.ArrayList

    # Rule: OR22 or Hybrid OR / Hybrid Room -> auto-attach 3307003 & 3399001
    if ($allText -match $script:HybridOrPattern) {
        $trigger = $Matches[0].Trim()
        $byNorm = @{}
        if ($Catalog) {
            foreach ($c in $Catalog) {
                if (-not $byNorm.ContainsKey($c.normCode)) { $byNorm[$c.normCode] = $c }
            }
        }
        $ruleDefs = @(
            @{ code = '3307003'; defaultName = '電腦斷層檢查 (hybrid room術中使用)' },
            @{ code = '3399001'; defaultName = '術中機器手臂造影系統處理費' }
        )
        foreach ($rd in $ruleDefs) {
            $nc = Normalize-CodeToken $rd.code
            $catHit = if ($byNorm.ContainsKey($nc)) { $byNorm[$nc] } else { $null }
            [void]$extras.Add([PSCustomObject]@{
                code       = $rd.code
                name       = $rd.defaultName
                price      = if ($catHit) { $catHit.price } else { '' }
                category   = 'Hybrid OR 自動附加'
                qty        = 1
                sourceText = "偵測到 $trigger"
                confidence = 'rule'
            })
        }
    }

    # Rule: remark mentions 3D together with other text (e.g. "THT-1 3D-Scope") -> 2899905
    if ($Remark -match $script:Scope3DPattern) {
        $trigger = $Matches[0].Trim()
        $catHit = $Catalog | Where-Object { $_.normCode -eq '2899905' } | Select-Object -First 1
        [void]$extras.Add([PSCustomObject]@{
            code       = '2899905'
            name       = if ($catHit) { $catHit.name } else { '3D微創複雜手術技術費' }
            price      = if ($catHit) { $catHit.price } else { '' }
            category   = '3D 自動附加'
            qty        = 1
            sourceText = "偵測到 $trigger"
            confidence = 'rule'
        })
    }
    return @($extras)
}

function Format-CatalogCompactForGmr {
    param(
        [array]$Catalog,
        [array]$UnmatchedSegments = @()
    )
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("院內收費代碼 | 品項名稱 | 簡稱/備註")
    # 1. Always include curated CSV items (ENT core ~126 items)
    $included = New-Object System.Collections.Generic.HashSet[string]
    foreach ($c in $Catalog) {
        if ($c.source -eq 'ns51') { continue }
        [void]$included.Add($c.code)
        $n = if ($c.name.Length -gt 55) { $c.name.Substring(0, 55) } else { $c.name }
        $nt = if ($c.note.Length -gt 40) { $c.note.Substring(0, 40) } else { $c.note }
        [void]$sb.AppendLine("$($c.code) | $n | $nt")
    }
    # 2. Add up to 40 candidate NS51 items that share a token with any unmatched remark segment
    if ($UnmatchedSegments -and $UnmatchedSegments.Count -gt 0) {
        $added = 0
        foreach ($seg in $UnmatchedSegments) {
            $kw = Normalize-CodeToken $seg.token
            if ($kw.Length -lt 2) { continue }
            foreach ($c in $Catalog) {
                if ($added -ge 40) { break }
                if ($c.source -ne 'ns51' -or $included.Contains($c.code)) { continue }
                if ($c.normCode -like "*$kw*" -or (Normalize-CodeToken $c.name) -like "*$kw*") {
                    [void]$included.Add($c.code)
                    $n = if ($c.name.Length -gt 55) { $c.name.Substring(0, 55) } else { $c.name }
                    [void]$sb.AppendLine("$($c.code) | $n | NS51")
                    $added++
                }
            }
        }
    }
    return $sb.ToString()
}
