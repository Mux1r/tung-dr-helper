#Requires -Version 5.1
<#
  將 HIS Bridge 抓回的 NPCLIENT 入院護理評估（npAssessment）精準套入
  app\defaults\個人歷史.txt（成人）或 個人歷史-18歲以下.txt（未滿 18 歲），
  並合併 AI 從門急診病歷讀到的菸酒檳榔細節，確保 16 項表單排版 100% 不跑掉。
#>

function Extract-PshHabitDetail([string]$aiPsh, [string]$pattern) {
    if (-not $aiPsh) { return '' }
    foreach ($line in ($aiPsh -split "`r?`n")) {
        $t = $line.Trim()
        if ($t -match $pattern) {
            # 若原文僅為 denied / none / non-contributory 則不視為陽性細節
            if ($t -match '(?i)\b(denied|deny|nil|none|no\s+smoking|no\s+alcohol|no\s+betel|non-?contributory)\b') { continue }
            $val = ($t -replace '^[-•*]\s*', '' -replace '^\(\d+\)\s*', '' -replace '(?i)^(smoking|alcohol|betel\s*nut|betelnut)\s*[:：]?\s*', '').Trim()
            if ($val) { return $val }
        }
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

    $tplPath = Join-Path $AppRoot $(if ($isPed) { 'defaults\個人歷史-18歲以下.txt' } else { 'defaults\個人歷史.txt' })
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
    $habits = if ($np -and $np.habits) { @($np.habits | Where-Object { $_ -and $_ -ne '無' }) } else { @() }
    $hasSmoke  = ($habits | Where-Object { $_ -eq '菸' -or ($_ -match '菸' -and $_ -notmatch '同住家人|照顧者') }).Count -gt 0
    $hasSecond = ($habits | Where-Object { $_ -match '同住家人|照顧者' }).Count -gt 0
    $hasAlc    = ($habits | Where-Object { $_ -eq '酒' -or $_ -match '酒' }).Count -gt 0
    $hasBetel  = ($habits | Where-Object { $_ -match '檳榔' }).Count -gt 0
    $hasDrug   = ($habits | Where-Object { $_ -match '藥癮' }).Count -gt 0

    $aiSmoke = Extract-PshHabitDetail $AiPshText '(?i)(smoking|smoker|pack-?year|菸|抽菸)'
    $aiAlc   = Extract-PshHabitDetail $AiPshText '(?i)(alcohol|drinking|酒)'
    $aiBetel = Extract-PshHabitDetail $AiPshText '(?i)(betel\s*nut|betelnut|檳榔)'

    $smokeVal = if ($aiSmoke) { $aiSmoke } elseif ($hasSmoke) { 'yes' } elseif ($hasSecond) { 'denied (secondhand smoke at home)' } else { 'denied' }
    $alcVal   = if ($aiAlc)   { $aiAlc }   elseif ($hasAlc)   { 'yes' } else { 'denied' }
    $betelVal = if ($aiBetel) { $aiBetel } elseif ($hasBetel) { 'yes' } else { 'denied' }
    $drugVal  = if ($hasDrug) { 'yes' } else { 'denied' }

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

function Merge-PshIntoAdmissionNote([string]$NoteText, $Bundle, [string]$AppRoot = '') {
    if (-not $NoteText) { return $NoteText }
    # 先擷取 AI 原本輸出的「個人歷史：」段落（保留其中可能有的菸酒檳榔細節）
    $aiPsh = ''
    $mPsh = [regex]::Match($NoteText, '(?ms)^個人歷史[：:]\s*\r?\n(.*?)(?=\r?\n(?:ROS|PE|疾病診斷|住院診療計畫)[：:]|\z)')
    if ($mPsh.Success) { $aiPsh = $mPsh.Groups[1].Value.Trim() }

    $formattedPsh = (Build-PshFromNp $Bundle $aiPsh $AppRoot).TrimEnd()
    $pshBlock = "個人歷史：`r`n$formattedPsh"

    if ($mPsh.Success) {
        return $NoteText.Substring(0, $mPsh.Index) + $pshBlock + "`r`n" + $NoteText.Substring($mPsh.Index + $mPsh.Length)
    }
    # 若 AI 省略了個人歷史，自動插在 ROS：前面
    $mRos = [regex]::Match($NoteText, '(?m)^ROS[：:]')
    if ($mRos.Success) {
        return $NoteText.Substring(0, $mRos.Index) + $pshBlock + "`r`n`r`n" + $NoteText.Substring($mRos.Index)
    }
    return $NoteText + "`r`n`r`n" + $pshBlock
}
