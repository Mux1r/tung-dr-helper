#Requires -Version 5.1
<#
  將 HIS Bridge 抓回的 NPCLIENT 入院護理評估（npAssessment）精準套入
  app\defaults\個人歷史.txt（成人）或 個人歷史-18歲以下.txt（未滿 18 歲），
  並合併 AI 從門急診病歷讀到的菸酒檳榔細節，確保 16 項表單排版 100% 不跑掉。
#>

. (Join-Path $PSScriptRoot 'default-files.ps1')
$PshHabitRe = @{
    Smoke = '(?i)(smok|pack-?year|ppd|cigarette|tobacco|菸|煙)'
    Alc   = '(?i)(alcohol|drink|\bbeer|\bwine|whisk|酒)'
    Betel = '(?i)(betel|areca|檳榔)'
}
# 護理備註常只寫用量，從單位看得出是哪一種
$PshUnitRe = @{
    Smoke = '(?i)(\d\s*ppd|包|支|根)'
    Alc   = '(?i)(瓶|罐|杯|高粱|\d\s*(ml|cc)\b|\bcans?\b|\bbottles?\b|\bcups?\b)'
    Betel = '(顆|粒)'
}
# 把一行依逗號、分號拆開，挑出屬於某一種習慣的部分。沒寫是哪一種的（例如「quit 5 years ago」）算在前面那一種
function Select-PshHabitClause([string]$Text, [string]$Key, [switch]$ByUnit) {
    $clauses = @($Text -split '\s*[,;，；。]\s*' | Where-Object { $_.Trim() })
    $owners = foreach ($c in $clauses) {
        $o = @('Smoke', 'Alc', 'Betel' | Where-Object { $c -match $PshHabitRe[$_] })
        if (-not $o.Count -and $ByUnit) { $o = @('Smoke', 'Alc', 'Betel' | Where-Object { $c -match $PshUnitRe[$_] }) }
        ($o -join ' ')
    }
    $owners = @($owners); $last = [string]($owners | Where-Object { $_ } | Select-Object -First 1); $out = @()
    for ($i = 0; $i -lt $clauses.Count; $i++) {
        if ($owners[$i]) { $last = $owners[$i] }
        if ($Key -in ($last -split ' ')) { $out += $clauses[$i].Trim() }
    }
    $out -join ', '
}
# AI 寫的個人歷史裡，某一種習慣的用量細節；那一項整個就是否認（或沒寫）時回傳空字串
function Extract-PshHabitDetail([string]$aiPsh, [string]$Key) {
    if (-not $aiPsh) { return '' }
    foreach ($line in ($aiPsh -split "`r?`n")) {
        $t = ($line.Trim() -replace '^[-•*]\s*', '' -replace '^\(\d+\)\s*', '').Trim()
        if ($t -notmatch $PshHabitRe[$Key]) { continue }
        # 「Denied smoking, alcohol, or betel nut use」：開頭的否認管到整行，後面沒有用量就都算沒有
        if ($t -match '(?i)^(denied|denies|deny|no|never|否認|無)' -and $t -notmatch '(?i)\d|\b(but|except|social|occasional|former|quit)|但|偶爾|戒') { continue }
        $val = Select-PshHabitClause $t $Key
        $val = ($val -replace '(?i)^(smoking|alcohol(\s+drinking)?|drinking|betel[\s-]*nut)\s*[:：]\s*', '' -replace '^(抽菸|吸菸|菸|喝酒|飲酒|酒|檳榔)\s*[:：]\s*', '').Trim()
        if (-not $val) { continue }
        # 有用量、年數或「曾經」的一定保留原文；沒有這些、又寫著否認的，才算沒有
        $positive = $val -match '(?i)(\d|\bex-?\s*smoker|\bformer|\bquit|\bcurrent\s+(smoker|drinker)|\bsocial|\boccasional|戒|偶爾|應酬)'
        $denied = $val -match '(?i)(\b(denied|denies|deny|nil|none|non-?contributory|non-?smoker|never)\b|^no\b|\bno\s+(smok|alcohol|drink|betel)|否認|^無)'
        if ($denied -and -not $positive) { continue }
        return $val
    }
    return ''
}

function Build-PshFromNp($Bundle, [string]$AiPshText = '', [string]$AppRoot = '') {
    if (-not $AppRoot) { $AppRoot = Split-Path $PSScriptRoot }

    # 判斷是否未滿 18 歲
    $isPed = $false
    if ($Bundle -and $Bundle.basic -and $Bundle.basic.age) {
        $mAge = [regex]::Match([string]$Bundle.basic.age, '(\d+)')
        if ($mAge.Success -and [int]$mAge.Groups[1].Value -lt 18) { $isPed = $true }
    }

    $tplPath = Get-DefaultFile $AppRoot $(if ($isPed) { '個人歷史-18歲以下.txt' } else { '個人歷史.txt' })
    if (-not (Test-Path $tplPath)) { return $AiPshText }
    $tpl = [IO.File]::ReadAllText($tplPath, [Text.UTF8Encoding]::new($false))

    $np = if ($Bundle -and $Bundle.npAssessment) { $Bundle.npAssessment } else { $null }
    if (-not $np -and -not $AiPshText) { return $tpl }

    if ($isPed) {
        # 未滿 18 歲僅視需要填非藥物過敏
        if ($np -and $np.allergies) {
            $nonDrug = @($np.allergies | Where-Object { $_ -and $_ -ne '無' -and $_ -ne '藥物' })
            if ($nonDrug.Count -gt 0) {
                $tpl = $tpl -replace '(?m)^(\(2\)[ \t]*Allergy:[ \t]*)[^\r\n]*', "`${1}$($nonDrug -join ', ')"
            }
        }
        return $tpl
    }

    # ── 成人版（個人歷史.txt）──
    # (1) Allergy other than drug allergy
    if ($np -and $np.allergies) {
        $nonDrug = @($np.allergies | Where-Object { $_ -and $_ -ne '無' -and $_ -ne '藥物' })
        if ($nonDrug.Count -gt 0) {
            $tpl = $tpl -replace '(?m)^(\(1\)[ \t]*Allergy other than drug allergy:[ \t]*)[^\r\n]*', "`${1}$($nonDrug -join ', ')"
        }
    }

    # (2) Language
    if ($np -and $np.languages -and @($np.languages).Count -gt 0) {
        $langs = @($np.languages | Where-Object { $_ -and $_.Trim() })
        if ($langs.Count -gt 0) {
            $lLine = '(2) Language:[ ]國語 [ ]閩南 [ ]客家 [ ]英文 [ ]越南語 [ ]印尼語 [ ]其他:'
            $others = @()
            $anyHit = $false
            foreach ($lg in $langs) {
                if ($lg -match '國語')           { $lLine = $lLine.Replace('[ ]國語', '[v]國語'); $anyHit = $true }
                elseif ($lg -match '台語|閩南')  { $lLine = $lLine.Replace('[ ]閩南', '[v]閩南'); $anyHit = $true }
                elseif ($lg -match '客語|客家')  { $lLine = $lLine.Replace('[ ]客家', '[v]客家'); $anyHit = $true }
                elseif ($lg -match '英文|英語')  { $lLine = $lLine.Replace('[ ]英文', '[v]英文'); $anyHit = $true }
                elseif ($lg -match '越南')       { $lLine = $lLine.Replace('[ ]越南語', '[v]越南語'); $anyHit = $true }
                elseif ($lg -match '印尼')       { $lLine = $lLine.Replace('[ ]印尼語', '[v]印尼語'); $anyHit = $true }
                elseif ($lg -ne '其他')          { $others += $lg }
            }
            if ($others.Count -gt 0) {
                $lLine = $lLine.Replace('[ ]其他:', "[v]其他:$($others -join '、')")
                $anyHit = $true
            }
            if ($anyHit) {
                $tpl = $tpl -replace '(?m)^\(2\)[ \t]*Language:[^\r\n]*', $lLine
            }
        }
    }

    # (3) Occupation
    if ($np -and $np.occupation) {
        $ocp = ([string]$np.occupation).Trim()
        if ($ocp) {
            $tpl = $tpl -replace '(?m)^(\(3\)[ \t]*Occupation:[ \t]*)[^\r\n]*', "`${1}$ocp"
        }
    }

    # (4) Smoking / (5) Alcohol / (6) Betelnut / (7) Recreational drug use
    $habits = @(if ($np -and $np.habits) { $np.habits | Where-Object { $_ -and $_ -ne '無' } })
    $hasSmoke  = ($habits | Where-Object { $_ -eq '菸' -or ($_ -match '菸' -and $_ -notmatch '同住家人|照顧者') }).Count -gt 0
    $hasSecond = ($habits | Where-Object { $_ -match '同住家人|照顧者' }).Count -gt 0
    $hasAlc    = ($habits | Where-Object { $_ -eq '酒' -or $_ -match '酒' }).Count -gt 0
    $hasBetel  = ($habits | Where-Object { $_ -match '檳榔' }).Count -gt 0
    $hasDrug   = ($habits | Where-Object { $_ -match '藥癮' }).Count -gt 0
    # NPCLIENT npoth (itm_cls=1110) 可能有手打用量備註
    $npHabitNote = (@($habits | Where-Object { $_ -notin @('菸', '酒', '檳榔', '藥癮', '其他', '同住家人/照顧者有抽菸') }) -join '; ').Trim()

    $aiSmoke = Extract-PshHabitDetail $AiPshText 'Smoke'
    $aiAlc   = Extract-PshHabitDetail $AiPshText 'Alc'
    $aiBetel = Extract-PshHabitDetail $AiPshText 'Betel'

    # 用量備註分到對應的習慣；只勾一種就全部算那一種。分不出來的只列一次，標明是護理原文
    $on = @(if ($hasSmoke) { 'Smoke' }; if ($hasAlc) { 'Alc' }; if ($hasBetel) { 'Betel' })
    $noteOf = @{ Smoke = ''; Alc = ''; Betel = '' }
    if ($npHabitNote) {
        if ($on.Count -eq 1) { $noteOf[$on[0]] = $npHabitNote }
        else {
            foreach ($k in $on) { $noteOf[$k] = Select-PshHabitClause $npHabitNote $k -ByUnit }
            if ($on.Count -and -not ($on | Where-Object { $noteOf[$_] })) { $noteOf[$on[0]] = "amount/duration not specified; 護理評估備註：$npHabitNote" }
        }
    }
    $yes = { param($k) if ($noteOf[$k]) { "yes ($($noteOf[$k]))" } else { 'yes (amount/duration not specified)' } }

    $smokeVal = if ($aiSmoke) { $aiSmoke } elseif ($hasSmoke) { & $yes 'Smoke' } elseif ($hasSecond) { 'denied (secondhand smoke at home)' } else { 'denied' }
    $alcVal   = if ($aiAlc)   { $aiAlc }   elseif ($hasAlc)   { & $yes 'Alc' } else { 'denied' }
    $betelVal = if ($aiBetel) { $aiBetel } elseif ($hasBetel) { & $yes 'Betel' } else { 'denied' }
    $drugVal  = if ($hasDrug) { 'yes' } else { 'denied' }

    # 取代字串裡的 $ 有特殊意義，內容先轉義
    $smokeVal = $smokeVal.Replace('$', '$$'); $alcVal = $alcVal.Replace('$', '$$'); $betelVal = $betelVal.Replace('$', '$$')
    $tpl = $tpl -replace '(?m)^(\(4\)[ \t]*Smoking:[ \t]*)[^\r\n]*', "`${1}$smokeVal"
    $tpl = $tpl -replace '(?m)^(\(5\)[ \t]*Alcohol:[ \t]*)[^\r\n]*', "`${1}$alcVal"
    $tpl = $tpl -replace '(?m)^(\(6\)[ \t]*Betelnut:[ \t]*)[^\r\n]*', "`${1}$betelVal"
    $tpl = $tpl -replace '(?m)^(\(7\)[ \t]*Recreational drug use:[ \t]*)[^\r\n]*', "`${1}$drugVal"

    # (11) Education
    if ($np -and $np.education) {
        $edu = ([string]$np.education).Trim()
        $eduKey = ''
        if ($edu -match '不識字|未入學|幼稚園') { $eduKey = '不識字' }
        elseif ($edu -match '小學|國小')        { $eduKey = '國小' }
        elseif ($edu -match '國中')             { $eduKey = '國中' }
        elseif ($edu -match '高中|高職')        { $eduKey = '高中(職)' }
        elseif ($edu -match '專科')             { $eduKey = '專科' }
        elseif ($edu -match '大學')             { $eduKey = '大學' }
        elseif ($edu -match '研究所|碩士|博士') { $eduKey = '研究所以上' }
        if ($eduKey) {
            $tpl = $tpl.Replace('[v]國中', '[ ]國中')
            $tpl = $tpl.Replace("[ ]$eduKey", "[v]$eduKey")
        }
    }

    # (14) 社會: (1) 居住狀況
    if ($np -and $np.residence) {
        $rsd = ([string]$np.residence).Trim()
        $rsdKey = ''
        if ($rsd -match '獨居')                         { $rsdKey = '獨居' }
        elseif ($rsd -match '安養|護理之家|機構')       { $rsdKey = '住特殊機構' }
        elseif ($rsd -match '家人|父母|親戚|單親|長者') { $rsdKey = '親友同住' }
        elseif ($rsd)                                   { $rsdKey = '其他' }
        if ($rsdKey) {
            $tpl = $tpl.Replace('[v]親友同住', '[ ]親友同住')
            $tpl = $tpl.Replace("[ ]$rsdKey", "[v]$rsdKey")
        }
    }

    return $tpl
}

function Build-VitalsHeaderFromNp($Bundle) {
    if (-not $Bundle -or -not $Bundle.npVitals) { return '' }
    $v = $Bundle.npVitals
    $hasAny = $false
    foreach ($k in 'bt', 'hr', 'rr', 'sbp', 'dbp') {
        if ($v.$k -and "$($v.$k)".Trim()) { $hasAny = $true; break }
    }
    if (-not $hasAny) { return '' }

    # 護理沒有記的項目寫「未記錄」，不可以補數字：看起來會跟真的量到的一樣
    $none = '未記錄'
    $bt = if ($v.bt -and "$($v.bt)".Trim()) {
        $num = 0.0
        if ([double]::TryParse("$($v.bt)".Trim(), [ref]$num)) { $num.ToString('0.0', [Globalization.CultureInfo]::InvariantCulture) + ' ℃' } else { "$($v.bt)".Trim() + ' ℃' }
    } else { $none }
    $hr = if ($v.hr -and "$($v.hr)".Trim()) {
        $num = 0.0
        if ([double]::TryParse("$($v.hr)".Trim(), [ref]$num)) { [math]::Round($num).ToString() + ' /min' } else { "$($v.hr)".Trim() + ' /min' }
    } else { $none }
    $rr = if ($v.rr -and "$($v.rr)".Trim()) {
        $num = 0.0
        if ([double]::TryParse("$($v.rr)".Trim(), [ref]$num)) { [math]::Round($num).ToString() + ' /min' } else { "$($v.rr)".Trim() + ' /min' }
    } else { $none }
    $sbp = "$($v.sbp)".Trim(); $dbp = "$($v.dbp)".Trim()
    $bp = if ($sbp -and $dbp) { "$sbp/$dbp mmHg" } elseif ($sbp) { "$sbp/$none mmHg" } elseif ($dbp) { "$none/$dbp mmHg" } else { $none }

    return "Vital signs: Body Temperature: $bt, Pulse Rate: $hr,`r`n             Respiratory Rate: $rr, Blood Pressure: $bp"
}

$LabCategoryOrder = 'CBC/DC', 'RFT', 'LFT', '電解質', '生化', '發炎', '凝血', '心肌', '感染', '尿液', '其他'
function Build-LabImageSectionFromBundle($Bundle) {
    if (-not $Bundle) { return '' }
    $sb = New-Object System.Text.StringBuilder

    # 1. Laboratory Data（依日期與分類整理，異常標示 H/L/*）
    $labs = @(if ($Bundle.labTests) { $Bundle.labTests })
    if ($labs.Count -gt 0) {
        [void]$sb.AppendLine('--- 檢驗結果 (Lab) ---')
        $groups = [ordered]@{}
        # 新的排前面，同一天依分類排（沒見過的分類放最後），同一類照原本的順序。超過 120 筆時異常值全部保留，其餘留最新的，並寫明省略幾筆
        $idx = 0
        $sorted = @($labs | ForEach-Object { [pscustomobject]@{ L = $_; D = ([string]$_.orderedDate -replace '\D', ''); C = [Array]::IndexOf($LabCategoryOrder, [string]$_.category); I = $idx++ } } |
                    Sort-Object @{ e = 'D'; Descending = $true }, @{ e = { if ($_.C -lt 0) { 99 } else { $_.C } }; Descending = $false }, @{ e = 'I'; Descending = $false })
        $omitted = 0
        if ($sorted.Count -gt 120) {
            $room = [Math]::Max(0, 120 - @($sorted | Where-Object { $_.L.isAbnormal }).Count)
            $keep = @(foreach ($s in $sorted) { if ($s.L.isAbnormal) { $s } elseif ($room -gt 0) { $room--; $s } })
            $omitted = $sorted.Count - $keep.Count; $sorted = $keep
        }
        foreach ($s in $sorted) {
            $l = $s.L
            $dt  = if ($l.orderedDate) { [string]$l.orderedDate } else { '未知日期' }
            $cat = if ($l.category)    { [string]$l.category }    else { 'Lab' }
            $key = "$dt ($cat)"
            if (-not $groups.Contains($key)) { $groups[$key] = New-Object System.Collections.ArrayList }
            $val = "$($l.value)".Trim()
            $unit = if ($l.unit -and "$($l.unit)".Trim()) { " $("$($l.unit)".Trim())" } else { '' }
            $flag = ''
            if ($l.isAbnormal) {
                $dir = "$($l.abnormalDir)".Trim()
                $flag = if ($dir) { " [$dir]" } else { ' [*]' }
            }
            [void]$groups[$key].Add("$($l.name) $val$unit$flag")
        }
        foreach ($k in $groups.Keys) {
            [void]$sb.AppendLine("$k`: $($groups[$k] -join ', ')")
        }
        if ($omitted) { [void]$sb.AppendLine("（另有 $omitted 筆較舊且未標示異常的檢驗未列出）") }
    }

    # 2. Imaging / Examinations / Pathology
    $exams = @(if ($Bundle.examinations) { $Bundle.examinations })
    if ($exams.Count -gt 0) {
        if ($sb.Length -gt 0) { [void]$sb.AppendLine() }
        [void]$sb.AppendLine('--- 檢查／影像／病理 ---')
        foreach ($ex in $exams) {
            $dt = if ($ex.orderedDate) { [string]$ex.orderedDate } else { '' }
            $nm = if ($ex.name) { [string]$ex.name } else { '檢查' }
            $st = if ($ex.status) { " ($($ex.status))" } else { '' }
            $fnd = if ($ex.finding) { ([string]$ex.finding).Trim() } else { '' }
            [void]$sb.AppendLine("- [$dt] $nm$st")
            if ($fnd) {
                foreach ($fl in ($fnd -split "`r?`n")) {
                    $ft = $fl.Trim()
                    if ($ft) { [void]$sb.AppendLine("  $ft") }
                }
            }
        }
    }

    return $sb.ToString().TrimEnd()
}

function Merge-PshIntoAdmissionNote([string]$NoteText, $Bundle, [string]$AppRoot = '') {
    if (-not $NoteText) { return $NoteText }
    $out = $NoteText

    # 0. 現病史：確保最後一段「Under the impression」獨立換段落（前有空行 + 四格縮排）
    $mPi = [regex]::Match($out, '(?ms)^現病史[：:][ \t]*\r?\n(.*?)(?=\r?\n(?:過去病史|個人歷史|ROS|PE|檢查[／/]檢驗報告|疾病診斷|住院診療計畫)[：:]|\z)')
    if ($mPi.Success) {
        $piBody = $mPi.Groups[1].Value
        # 前一個字到這句之間的空白與換行整段換掉，不管原本是接在句尾、只換一行還是已經空好行，結果都一樣
        $piFixed = [regex]::Replace($piBody, '(?i)(\S)\s+(Under\s+the\s+impression\b)', "`$1`r`n`r`n    `$2")
        $out = $out.Substring(0, $mPi.Groups[1].Index) + $piFixed + $out.Substring($mPi.Groups[1].Index + $mPi.Groups[1].Length)
    }

    # 1. 個人歷史：套用 NPCLIENT 精準表單
    $aiPsh = ''
    $mPsh = [regex]::Match($out, '(?ms)^個人歷史[：:]\s*\r?\n(.*?)(?=\r?\n(?:ROS|PE|檢查[／/]檢驗報告|疾病診斷|住院診療計畫)[：:]|\z)')
    if ($mPsh.Success) { $aiPsh = $mPsh.Groups[1].Value.Trim() }
    $formattedPsh = (Build-PshFromNp $Bundle $aiPsh $AppRoot).TrimEnd()
    $pshBlock = "個人歷史：`r`n$formattedPsh"
    if ($mPsh.Success) {
        $out = $out.Substring(0, $mPsh.Index) + $pshBlock + "`r`n" + $out.Substring($mPsh.Index + $mPsh.Length)
    } else {
        $mRos = [regex]::Match($out, '(?m)^ROS[：:]')
        if ($mRos.Success) { $out = $out.Substring(0, $mRos.Index) + $pshBlock + "`r`n`r`n" + $out.Substring($mRos.Index) }
        else { $out = $out + "`r`n`r`n" + $pshBlock }
    }

    # 2. PE 開頭 Vital signs：若有 NP21 生命徵象，直接覆蓋精準兩行格式
    $vsHeader = Build-VitalsHeaderFromNp $Bundle
    # 護理完全沒記時，AI 可能照舊版提示詞填了一組預設數字（36.5／78／16／124/76）：不是量到的，改成未記錄
    if (-not $vsHeader -and $out -match '(?i)Vital signs:\s*Body Temperature:\s*36\.5\s*℃,\s*Pulse Rate:\s*78\s*/min,\s*Respiratory Rate:\s*16\s*/min,\s*Blood Pressure:\s*124/76') {
        $vsHeader = "Vital signs: Body Temperature: 未記錄, Pulse Rate: 未記錄,`r`n             Respiratory Rate: 未記錄, Blood Pressure: 未記錄"
    }
    if ($vsHeader) {
        $mPe = [regex]::Match($out, '(?ms)^PE[：:][ \t]*\r?\n(.*?)(?=\r?\n(?:檢查[／/]檢驗報告|疾病診斷|住院診療計畫)[：:]|\z)')
        if ($mPe.Success) {
            $peBody = $mPe.Groups[1].Value
            $mVs = [regex]::Match($peBody, '(?i)^\s*Vital signs:[^\r\n]*(\r?\n[ \t]*Respiratory Rate:[^\r\n]*)?')
            if ($mVs.Success) {
                $newPeBody = $vsHeader + $peBody.Substring($mVs.Index + $mVs.Length)
            } else {
                $newPeBody = $vsHeader + "`r`n" + $peBody
            }
            $out = $out.Substring(0, $mPe.Groups[1].Index) + $newPeBody + $out.Substring($mPe.Groups[1].Index + $mPe.Groups[1].Length)
        }
    }

    # 3. 檢查／檢驗報告：帶入 HIS Bridge 整理好的 Lab + 影像／病理報告（插在 疾病診斷：前）
    $labText = Build-LabImageSectionFromBundle $Bundle
    if ($labText) {
        $labBlock = "檢查／檢驗報告：`r`n$labText"
        $mLab = [regex]::Match($out, '(?ms)^檢查[／/]檢驗報告[：:]\s*\r?\n(.*?)(?=\r?\n(?:疾病診斷|住院診療計畫)[：:]|\z)')
        if ($mLab.Success) {
            $out = $out.Substring(0, $mLab.Index) + $labBlock + "`r`n" + $out.Substring($mLab.Index + $mLab.Length)
        } else {
            $mDx = [regex]::Match($out, '(?m)^疾病診斷[：:]')
            if ($mDx.Success) {
                $out = $out.Substring(0, $mDx.Index) + $labBlock + "`r`n`r`n" + $out.Substring($mDx.Index)
            } else {
                $out = $out + "`r`n`r`n" + $labBlock
            }
        }
    }

    return $out
}
