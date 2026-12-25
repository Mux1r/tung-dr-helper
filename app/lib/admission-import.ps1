#Requires -Version 5.1
# 入院記錄「從剪貼簿匯入」：桌面版（modules\30-admission.ps1）和網頁版（web\server.ps1）共用
# 從剪貼簿匯入：認得「主訴：」「【現病史】」「## PE」「Chief Complaint:」這類標題，標題後面到下一個標題前的內容就是那一段
$AdmHeadings = @(
    @{ Key = 'CC';   Re = '主訴|Chief\s*Complaints?|(?-i:C\.?C\.?)' }
    @{ Key = 'PI';   Re = '現病史|Present\s*Illness|History\s*of\s*Present\s*Illness|HPI|(?-i:P\.?I\.?)' }
    @{ Key = 'PH';   Re = '過去病史|Past\s*(Medical\s*)?History|PMH|(?-i:P\.?H\.?)' }
    @{ Key = 'PSH';  Re = '個人歷史|個人史|Personal(\s*and\s*Social)?\s*History|Social\s*History' }
    @{ Key = 'ROS';  Re = 'ROS|Review\s*of\s*Systems?|器官系統複查' }
    @{ Key = 'PE';   Re = '(?-i:PE|P\.E\.)|Physical\s*Exam(ination)?|身體診查|理學檢查' }
    @{ Key = 'LAB';  Re = '檢查[／/]檢驗報告|檢驗[／/]檢查報告|檢查檢驗|Lab\s*(?:&|and)\s*Image(?:s|ing)?' }
    @{ Key = 'DX';   Re = '疾病診斷|診斷|(Tentative\s*)?Diagnosis|Impression|(?-i:Dx|DX)' }
    @{ Key = 'PLAN'; Re = '住院診療計[畫劃]|診療計[畫劃]|Plan(\s*(&|and)\s*Goal)?' }
)
# 院內 AI（GenLab）的輸出會被轉成 HTML 實體（Horner's → Horner&#x27;s），還原成原本的字
function ConvertFrom-HtmlEntity([string]$T) {
    if ($T -match '&(#x?[0-9a-fA-F]+|amp|lt|gt|quot|apos|nbsp);') { [System.Net.WebUtility]::HtmlDecode($T) } else { $T }
}
# 現病史各段首行有縮排，不能用 Trim()（會吃掉第一段的縮排），只去掉前面的空行和結尾空白。
# 第一段沒縮排、後面的段落有（AI 把開頭空白吃掉，或內容接在標題同一行）時，照後面的段落補上
function Format-AdmPi([string]$T) {
    $T = ($T -replace '^(?:[ \t\u3000]*\r?\n)+', '').TrimEnd()
    $m = [regex]::Match($T, '\n[ \t]*\r?\n([ \t\u3000]+)\S')
    if ($m.Success -and $T -match '^\S') { $T = $m.Groups[1].Value + $T }
    $T
}
function Import-AdmText([string]$Text) {
    $Text = ConvertFrom-HtmlEntity $Text
    $found = @{}; $cur = $null; $buf = New-Object System.Text.StringBuilder
    $done = { if ($cur -eq 'PI') { Format-AdmPi $buf.ToString() } else { $buf.ToString().Trim() } }
    $labIndent = 0
    foreach ($line in ($Text -split "`r?`n")) {
        $hit = $null
        $indent = $line.Length - $line.TrimStart().Length
        # 檢查／檢驗報告裡比標題縮得更進去的行是報告內文：「IMPRESSION:」「Diagnosis:」是報告的結論，不是病歷的疾病診斷
        if ($cur -eq 'LAB' -and $indent -gt $labIndent) { [void]$buf.AppendLine($line); continue }
        foreach ($h in $AdmHeadings) {
            # (?![A-Za-z])：英文標題後面不能緊接字母，否則「Percussion:」會被當成 PE、「Pharynx:」被當成 PH
            $m = [regex]::Match($line, "^\s*(#+\s*|【|\[|\*\*)?\s*(" + $h.Re + ")(?![A-Za-z])\s*(】|\]|\*\*)?\s*[:：]?\s*(?<rest>.*)$", 'IgnoreCase')
            # 標題要嘛有冒號／括號／#，要嘛整行就是標題，避免把內文開頭的字誤認成標題
            if ($m.Success -and ($m.Groups[1].Success -or $m.Groups[3].Success -or $line -match '[:：]' -or -not $m.Groups['rest'].Value.Trim())) { $hit = @{ Key = $h.Key; Rest = $m.Groups['rest'].Value }; break }
        }
        if ($hit) {
            if ($cur) { $found[$cur] = & $done }
            $cur = $hit.Key; if ($cur -eq 'LAB') { $labIndent = $indent }; $buf = New-Object System.Text.StringBuilder
            if ($hit.Rest.Trim()) { [void]$buf.AppendLine($hit.Rest.Trim()) }
        } elseif ($cur) { [void]$buf.AppendLine($line) }
    }
    if ($cur) { $found[$cur] = & $done }
    $found
}
