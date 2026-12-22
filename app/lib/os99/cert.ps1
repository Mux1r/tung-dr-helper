# Diagnosis certificate (cnclient.exe) helper: read window -> his-bridge surgery -> GMR -> fill (never saves)

$script:HisBridgeRoot = 'http://127.0.0.1:8080'

function ConvertTo-MemoText {
    param([string]$Text)
    return (($Text + '') -replace "`r`n", "`n" -replace "`r", "`n").TrimEnd()
}

function Get-CertWindow {
    param([IntPtr]$MainHwnd = [IntPtr]::Zero)
    $main = $MainHwnd
    if ($main -eq [IntPtr]::Zero) { $main = Find-FirstWindowByClass -ClassName 'TfmCnsysfrm' -VisibleOnly $true }
    if ($main -eq [IntPtr]::Zero) { throw '找不到診斷書開立系統，請先開啟並點選好住院診療與手術紀錄。' }
    $form = [Os99Win32]::EnumChildren($main, $true) | Where-Object { $_.ClassName -eq 'TfmCndcncom' } | Select-Object -First 1
    if (-not $form) { throw '診斷書系統尚未開啟「一般診斷證明書」畫面。' }

    $ctrls = [Os99Win32]::EnumChildren($form.Hwnd, $true)
    # Upper memo = 診斷(病名), lower memo = 醫師囑言
    $memos = @($ctrls | Where-Object { $_.ClassName -eq 'TDBMemo' -and $_.Width -gt 400 -and $_.Visible } | Sort-Object Top)
    if ($memos.Count -ne 2) { throw "診斷書欄位數異常（找到 $($memos.Count) 個，應為診斷、醫囑共 2 個），請確認已切到「診斷證明書」頁籤。" }

    # Chart number: TEdit sitting beside the '確定' button (lives on the patient-list tab, hidden while editing)
    $okParents = @($ctrls | Where-Object { $_.ClassName -eq 'TBitBtn' -and $_.Text -like '*確定*' } | ForEach-Object { [Os99Win32]::GetParent($_.Hwnd) })
    $charts = @($ctrls | Where-Object { $_.ClassName -eq 'TEdit' -and $_.Text.Trim() -match '^\d{4,8}$' -and ($okParents -contains [Os99Win32]::GetParent($_.Hwnd)) })
    if ($charts.Count -ne 1) { throw '無法從診斷書系統確認病歷號，請重新選取病人。' }

    return [PSCustomObject]@{
        MainHwnd  = $main
        Chart     = $charts[0].Text.Trim()
        DiagHwnd  = $memos[0].Hwnd
        OrderHwnd = $memos[1].Hwnd
        Diagnosis = ConvertTo-MemoText $memos[0].Text
        Orders    = ConvertTo-MemoText $memos[1].Text
    }
}

function Get-DatesFromText {
    param([string]$Text)
    $out = @()
    foreach ($m in [regex]::Matches(($Text + ''), '(?<!\d)(\d{3,4})\s*[/\-年]\s*(\d{1,2})\s*[/\-月]\s*(\d{1,2})(?!\d)')) {
        $y = [int]$m.Groups[1].Value
        if ($y -lt 1000) { $y += 1911 }
        try { $out += New-Object DateTime $y, ([int]$m.Groups[2].Value), ([int]$m.Groups[3].Value) } catch {}
    }
    return @($out)
}

# Splits the text the doctor clicked together into stays and surgery dates
function Get-CertSelection {
    param([string]$Orders)
    $stays = @(); $surgeryDates = @()
    foreach ($line in ((ConvertTo-MemoText $Orders) -split "`n")) {
        if ($line -match '住院') {
            $d = @(Get-DatesFromText ($line -replace '手術紀錄.*$', ''))
            for ($i = 0; $i + 1 -lt $d.Count; $i += 2) {
                # Admission and discharge day both count
                $stays += [PSCustomObject]@{ From = $d[$i]; To = $d[$i + 1]; Days = ($d[$i + 1] - $d[$i]).Days + 1 }
            }
        }
        if ($line -match '手術紀錄(.*)$') { $surgeryDates += @(Get-DatesFromText $Matches[1]) }
    }
    return [PSCustomObject]@{
        Stays        = @($stays)
        SurgeryDates = @($surgeryDates | Sort-Object -Unique)
    }
}

function Format-IsoDate {
    param([DateTime]$Date, [string]$Format = 'yyyy-MM-dd')
    return $Date.ToString($Format, [System.Globalization.CultureInfo]::InvariantCulture)
}

function Invoke-HisBridgeQuery {
    param([string]$Chart, [DateTime]$From, [DateTime]$To)
    $url = "$script:HisBridgeRoot/api/query?mode=chart&q=$Chart&d1=$(Format-IsoDate $From)&d2=$(Format-IsoDate $To)"
    try {
        $req = [System.Net.HttpWebRequest][System.Net.WebRequest]::Create($url)
        $req.Proxy = $null
        $req.Timeout = 60000
        $resp = $req.GetResponse()
        try {
            $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $data = $sr.ReadToEnd() | ConvertFrom-Json
        } finally { $resp.Close() }
    } catch {
        throw "his-bridge 查詢手術失敗（請確認 his-bridge 伺服器已啟動）：$($_.Exception.Message)"
    }
    # Never trust a row that is not this patient; drop cancelled surgery
    return @($data.rows | Where-Object { $_ -and ([string]$_.chart).Trim().TrimStart('0') -eq $Chart.TrimStart('0') -and $_.tc1 -ne '9' })
}

function Find-CertSurgery {
    param([string]$Chart, $Selection, [string]$DoctorCode = '', [int]$LookbackDays = 180)
    $rows = @()
    if ($Selection.SurgeryDates.Count -gt 0) {
        foreach ($d in $Selection.SurgeryDates) { $rows += @(Invoke-HisBridgeQuery -Chart $Chart -From $d -To $d) }
    } else {
        foreach ($s in $Selection.Stays) {
            $to = if ($s.Days -gt 60) { $s.From.AddDays(59) } else { $s.To }
            $rows += @(Invoke-HisBridgeQuery -Chart $Chart -From $s.From -To $to)
        }
    }
    if ($rows.Count -gt 0) { return [PSCustomObject]@{ Rows = @($rows); Fallback = $false } }

    # Fallback: this patient's latest surgery that really took place (2 in OR, 3 recovery, 4 left OR)
    $end = (Get-Date).Date
    $limit = $end.AddDays(-$LookbackDays)
    while ($end -gt $limit) {
        $start = $end.AddDays(-59)
        if ($start -lt $limit) { $start = $limit }
        $hit = @(Invoke-HisBridgeQuery -Chart $Chart -From $start -To $end | Where-Object {
            @('2', '3', '4') -contains $_.tc1 -and ([string]::IsNullOrWhiteSpace($DoctorCode) -or ([string]$_.opr_dr).Trim() -eq $DoctorCode.Trim())
        } | Sort-Object opr_dat, stt_hm -Descending)
        if ($hit.Count -gt 0) { return [PSCustomObject]@{ Rows = @($hit[0]); Fallback = $true } }
        $end = $start.AddDays(-1)
    }
    return [PSCustomObject]@{ Rows = @(); Fallback = $true }
}

function Get-CertPrompt {
    return @'
# cn01 - 繁體中文診斷書生成規範
根據給予的疾病、手術術式、日期等臨床資料，生成標準「純繁體中文」診斷書內容。

## 核心規則
1. 純繁體中文輸出：
   - 診斷書區塊內絕對不可出現任何英文字母。
   - 所有醫學專有名詞、縮寫、手術名稱必須翻譯為台灣標準繁體中文。
2. 特定名詞翻譯規範：
   - CHR 嚴格翻譯為：雙側肥厚性鼻炎（禁止寫出「慢性」二字）。
   - R+T 或 septomeatal plasty 嚴格翻譯為：雙側鼻中膈鼻道成形術。
3. 格式規範：
   - 診斷與醫師囑言區塊內容必須各自以 plaintext 程式碼區塊（code block）輸出。
   - 區塊結尾必須包含 -以下空白-。

## 輸出格式模板
診斷(疾病名稱)
```plaintext
1. [疾病繁體中文名稱]
2. [疾病繁體中文名稱]
-以下空白-
```

醫師囑言：
```plaintext
病人因上述疾病於YYYY年MM月DD日至YYYY年MM月DD日住院，於YYYY年MM月DD日接受[繁體中文手術名稱]手術，住院X天，後續宜門診持續追蹤。-以下空白-
```

## 補充規則
- 只能使用提供的資料，不可自行增加資料中沒有的疾病或手術；只有一個診斷時只列第 1 點。
- 手術日期與手術名稱以「醫師已點選內容」為準，手術系統紀錄用來補充診斷與完整術式。
- 住院期間與住院天數直接採用提供的資料，起訖日期都要寫完整年月日；若標示為無，則省略「於…至…住院，」與「住院X天，」。
- 沒有任何手術資料時，省略手術敘述。
- 不寫「(自費)」等計費註記；手術名稱已以「手術」或「術」結尾時，不要再重複「手術」。
- 除上述兩個區塊外，不要輸出其他說明。
'@
}

function ConvertFrom-CertOutput {
    param([string]$Raw)
    $t = ConvertTo-MemoText $Raw
    $blocks = @([regex]::Matches($t, '(?s)```[a-zA-Z]*[ \t]*\n(.*?)(?:```|\z)') | ForEach-Object { $_.Groups[1].Value })
    if ($blocks.Count -ge 2) { $diag = $blocks[0]; $orders = $blocks[1] }
    elseif ($t -match '(?s)診斷[^\n]*\n(.*?)\n\s*[#*]*\s*醫師囑言[^\n]*\n(.*)$') { $diag = $Matches[1]; $orders = $Matches[2] }
    else { throw 'GMR 回傳格式無法辨識，未填入任何內容，請再試一次。' }

    $diag = ($diag -replace '```[a-zA-Z]*', '').Trim() -replace '\s*-\s*以下空白\s*-\s*$', ''
    $orders = ($orders -replace '```[a-zA-Z]*', '').Trim() -replace '\s*-\s*以下空白\s*-\s*$', ''
    $orders = $orders -replace '手術手術', '手術' -replace '術手術', '術'
    if ([string]::IsNullOrWhiteSpace($diag) -or [string]::IsNullOrWhiteSpace($orders)) { throw 'GMR 回傳內容不完整，未填入任何內容，請再試一次。' }
    return [PSCustomObject]@{
        Diagnosis = "$($diag.Trim())`n-以下空白-"
        Orders    = "$($orders.Trim())-以下空白-"
    }
}

function Test-CertOutput {
    param($Cert, $Selection)
    $w = @()
    if (($Cert.Diagnosis + $Cert.Orders) -match '[A-Za-zＡ-Ｚａ-ｚ]') { $w += '產生內容仍含英文字母，請修改後再填入。' }
    if (($Cert.Diagnosis + $Cert.Orders) -match '[\[\]]') { $w += '產生內容仍有未填的範本括號，請修改後再填入。' }
    $outDates = @(Get-DatesFromText $Cert.Orders | ForEach-Object { Format-IsoDate $_ })
    foreach ($d in $Selection.SurgeryDates) {
        if ($outDates -notcontains (Format-IsoDate $d)) { $w += "醫囑未包含點選的手術日期 $(Format-IsoDate $d 'yyyy/MM/dd')，請核對。" }
    }
    foreach ($s in $Selection.Stays) {
        if ($outDates -notcontains (Format-IsoDate $s.From) -or $outDates -notcontains (Format-IsoDate $s.To)) {
            $w += "醫囑未完整寫入住院日期 $(Format-IsoDate $s.From 'yyyy/MM/dd')~$(Format-IsoDate $s.To 'yyyy/MM/dd')，請核對。"
        }
    }
    $total = ($Selection.Stays | Measure-Object Days -Sum).Sum
    if ($total -and $Cert.Orders -notmatch "住院\s*$total\s*天") { $w += "醫囑的住院天數與點選區間（共 $total 天）不符，請核對。" }
    return @($w)
}

# 從手術備註整理所有自費項目（材料、技術費、檢查都算），給診斷書選擇是否帶入。備註是術前寫的，不代表實際有用
function Get-CertMaterials {
    param([array]$Rows, [string]$UserId = '15300', [array]$Catalog = @())
    $remark = @($Rows | ForEach-Object {
        $t = [string]$_.cmt
        # 不把姓名、病歷號、電話送給 GMR
        foreach ($p in ([string]$_.nam).Trim(), ([string]$_.chart).Trim().TrimStart('0')) { if ($p.Length -ge 2) { $t = $t.Replace($p, '') } }
        ($t -replace '0\d{1,3}[-\s]?\d{3,4}[-\s]?\d{3,4}', '').Trim()
    } | Where-Object { $_ }) -join "`n"
    $result = [PSCustomObject]@{ Remark = $remark; Items = @(); Untranslated = @() }
    if (-not $remark) { return $result }

    # 本機比對確定的項目：編號交給 GMR 翻譯，少一項都看得出來。模糊比對的不算，讓 GMR 依備註判斷
    $known = @(); $codes = @{}; $rest = @()   # $rest：本機比不出來的片段，GMR 也沒提到的話要列給醫師看
    if ($Catalog.Count) {
        $local = Match-SelfPayRemarkLocal -Remark $remark -Catalog $Catalog
        $rest = @($local.unmatched | ForEach-Object { [string]$_.raw }) + @($local.matched | Where-Object { $_.confidence -eq 'fuzzy' } | ForEach-Object { [string]$_.sourceText })
        $hit = @($local.matched) + @(Get-ConditionalSelfPayItems -Diagnosis '' -Procedure '' -Remark $remark -Catalog $Catalog)
        $known = @($hit | Where-Object { $_ -and $_.confidence -ne 'fuzzy' -and -not $codes.ContainsKey([string]$_.code) } | ForEach-Object { $codes[[string]$_.code] = 1; $_ })
    } else { $rest = @(Parse-RemarkSegments -Remark $remark | ForEach-Object { [string]$_.raw }) }
    $n = 0
    $list = @($known | ForEach-Object { $n++; "[K$n] $($_.name)（備註：$($_.sourceText)）" })
    $data = "手術備註：`n$remark`n`n已確認的自費項目：`n$(if ($list) { $list -join "`n" } else { '無' })`n`n待判斷的備註片段：`n$(if ($rest) { $rest -join "`n" } else { '無' })"
    $prompt = @'
請把這台手術的自費項目整理成診斷書用的台灣繁體中文名稱。材料、耗材、植入物、器械、技術費、檢查都要列。
規則：
1. 「已確認的自費項目」每一項都要輸出，id 是方括號裡的編號（K1、K2…），不是品名裡的型號。
2. 「待判斷的備註片段」逐一判斷，是自費的材料、器械、技術（例如導航）或檢查就輸出，id 填空字串，source 是該片段原文，必須一字不差。已確認的不要重複。不可自行增加；一般提醒、聯絡事項、麻醉方式不要列。
3. name 只能用繁體中文，不可有英文字母、代碼、尺寸、括號或廠牌編號，用一般人看得懂的通用名稱（例如 PlasmaBlade 寫「電漿刀」、Floseal 寫「止血凝膠」、NasoPore 寫「可吸收鼻腔填塞物」；3D 寫「三維」）。name 不要加「自費」或「費」字。
4. 不確定是什麼就把 name 留空字串，不要猜。
只輸出 JSON 陣列，不要其他文字：[{"id":"K1","source":"...","name":"..."}]；沒有就輸出 []
'@
    $raw = [Os99GmrClient]::Generate($UserId, 'ENT', $data, $prompt)
    $a = $raw.IndexOf('['); $b = $raw.LastIndexOf(']')
    if ($a -lt 0 -or $b -lt $a) { throw 'GMR 回傳格式無法辨識' }
    $parsed = @(ConvertFrom-Json $raw.Substring($a, $b - $a + 1) | ForEach-Object { $_ })

    $flat = $remark -replace '\s', ''
    $entries = @()
    $used = @()
    for ($i = 1; $i -le $known.Count; $i++) {
        $nm = [string]$known[$i - 1].name
        # 先用編號對；GMR 沒照編號回時，用品名對
        $m = @($parsed | Where-Object { [string]$_.id -eq "K$i" })[0]
        if (-not $m) { $m = @($parsed | Where-Object { ([string]$_.source).Contains($nm) })[0] }
        if ($m) { $used += $m }
        $entries += @{ name = [string]$m.name; source = $nm }
    }
    foreach ($m in @($parsed | Where-Object { $used -notcontains $_ -and [string]$_.id -notmatch '^K\d+$' })) {
        $src = ([string]$m.source).Trim()
        if ($src -and $flat.IndexOf(($src -replace '\s', ''), [StringComparison]::OrdinalIgnoreCase) -ge 0) { $entries += @{ name = [string]$m.name; source = $src } }   # 備註裡沒有的不採用
    }
    $seen = @{}
    foreach ($e in $entries) {
        $name = ($e.name -replace '[（(][^）)]*[）)]', '' -replace '[，。、；,;()（）\r\n]', '' -replace '^自費', '').Trim()
        if (-not $name -or $name -match '[A-Za-zＡ-Ｚａ-ｚ]') { $result.Untranslated += $e.source; continue }
        if (-not $seen.ContainsKey($name)) { $seen[$name] = 1; $result.Items += @{ name = $name; source = $e.source } }
    }
    $said = @($entries | ForEach-Object { $_.source -replace '\s', '' })
    foreach ($s in $rest) {
        $k = $s -replace '\s', ''
        if ($k -and -not @($said | Where-Object { $_.Contains($k) -or $k.Contains($_) }).Count) { $result.Untranslated += $s }
    }
    return $result
}

function New-CertDraft {
    param([string]$UserId = '15300', [string]$DoctorCode = '', [array]$Catalog = @(), [IntPtr]$MainHwnd = [IntPtr]::Zero)
    $win = Get-CertWindow -MainHwnd $MainHwnd
    if ([string]::IsNullOrWhiteSpace($win.Orders)) { throw '診斷書醫囑欄是空的，請先點選住院診療與手術紀錄。' }
    if ($win.Orders -match '以下空白') { throw '醫囑欄已是產生後的內容，請先清除並重新點選住院診療與手術紀錄。' }

    $sel = Get-CertSelection $win.Orders
    $found = Find-CertSurgery -Chart $win.Chart -Selection $sel -DoctorCode $DoctorCode
    $warnings = @()
    if ($win.Diagnosis) { $warnings += '診斷欄原本已有內容，填入後會被取代。' }
    if ($sel.SurgeryDates.Count -eq 0 -and $sel.Stays.Count -eq 0) { $warnings += '醫囑欄讀不到住院或手術日期，請核對。' }
    if ($found.Rows.Count -eq 0) { $warnings += '查無此病人的手術紀錄，診斷可能不完整。' }
    elseif ($found.Fallback) { $warnings += "點選日期查無手術，已改用最新一次：$($found.Rows[0].opr_dat) $($found.Rows[0].emp_nam)，請確認是否正確。" }
    foreach ($r in $found.Rows) { if (@('0', '1') -contains $r.tc1) { $warnings += "$($r.opr_dat) 的手術狀態為「$($r.status)」，尚未執行，請核對。" } }

    # No name / chart number is sent to GMR
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("醫師已點選內容：`n$($win.Orders)`n")
    $total = ($sel.Stays | Measure-Object Days -Sum).Sum
    $periods = @($sel.Stays | ForEach-Object { "$(Format-IsoDate $_.From 'yyyy年MM月dd日')至$(Format-IsoDate $_.To 'yyyy年MM月dd日')" }) -join '、'
    [void]$sb.AppendLine("住院期間：$(if ($periods) { $periods } else { '無' })")
    [void]$sb.AppendLine("住院天數：$(if ($total) { "$total 天" } else { '無' })`n")
    foreach ($r in $found.Rows) {
        $kind = if ($found.Fallback) { '手術系統最近一次紀錄（日期與點選內容不同時，以點選內容的日期為準）' } else { '手術系統紀錄' }
        [void]$sb.AppendLine("$kind`n手術日期：$($r.opr_dat)`n手術診斷：$($r.sub)`n手術名稱：$($r.obj)`n")
    }
    $raw = [Os99GmrClient]::Generate($UserId, 'ENT', $sb.ToString(), (Get-CertPrompt))
    $cert = ConvertFrom-CertOutput $raw
    $warnings += @(Test-CertOutput -Cert $cert -Selection $sel)

    # 自費項目整理失敗不影響診斷書本身
    $mat = $null
    try { $mat = Get-CertMaterials -Rows $found.Rows -UserId $UserId -Catalog $Catalog }
    catch { $warnings += "自費項目整理失敗，請看備註原文自行填寫：$($_.Exception.Message)" }

    return @{
        ok             = $true
        chart          = $win.Chart
        patientName    = if ($found.Rows.Count -gt 0) { [string]$found.Rows[0].nam } else { '' }
        expectedDiag   = $win.Diagnosis
        expectedOrders = $win.Orders
        surgeries      = @($found.Rows | ForEach-Object { @{ date = $_.opr_dat; doctor = $_.emp_nam; status = $_.status; diagnosis = $_.sub; procedure = $_.obj; remark = ([string]$_.cmt).Trim() } })
        diagnosis      = $cert.Diagnosis
        orders         = $cert.Orders
        warnings       = @($warnings)
        materials      = @(if ($mat) { $mat.Items })
        untranslated   = @(if ($mat) { $mat.Untranslated })
    }
}

function Set-CertFields {
    param(
        [string]$Chart, [string]$ExpectedDiag, [string]$ExpectedOrders,
        [string]$Diagnosis, [string]$Orders, [IntPtr]$MainHwnd = [IntPtr]::Zero
    )
    $diag = ConvertTo-MemoText $Diagnosis
    $ord = ConvertTo-MemoText $Orders
    if (-not $diag -or -not $ord) { throw '診斷與醫囑都不可空白。' }
    $win = Get-CertWindow -MainHwnd $MainHwnd
    if ($win.Chart -ne $Chart) { throw "病歷號不符！產生時為 $Chart，診斷書系統目前為 $($win.Chart)，已停止填入。" }
    # Each box must still hold what we read (or what we already wrote on an earlier attempt)
    if ((@((ConvertTo-MemoText $ExpectedDiag), $diag) -notcontains $win.Diagnosis) -or (@((ConvertTo-MemoText $ExpectedOrders), $ord) -notcontains $win.Orders)) {
        throw '診斷書內容在產生後已被更動，已停止填入，請重新讀取。'
    }
    if ($win.Diagnosis -cne $diag -and -not [Os99Win32]::SetMemoText($win.DiagHwnd, $diag)) { throw '診斷欄未能確認填入正確，請人工核對診斷書畫面。' }
    if ($win.Orders -cne $ord -and -not [Os99Win32]::SetMemoText($win.OrderHwnd, $ord)) { throw '醫囑欄未能確認填入正確，請人工核對診斷書畫面。' }
    $after = Get-CertWindow -MainHwnd $MainHwnd
    if ($after.Chart -ne $Chart -or $after.Diagnosis -cne $diag -or $after.Orders -cne $ord) { throw '填入後核對不一致，請人工核對診斷書畫面。' }
    [Os99Win32]::BringToFront($win.MainHwnd)
}
