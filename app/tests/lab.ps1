#Requires -Version 5.1
# 檢驗項目的名稱對照與分類（HIS Bridge 內建版的 MoClientCore.cs），以及入院記錄裡分類的排列。只用自編的項目名稱，不連院內系統
. (Join-Path $PSScriptRoot '_common.ps1')
$b = Join-Path $App 'his-bridge'
Add-Type -Path @('OrClientCore.cs', 'MoClientCore.cs', 'GmrClient.cs', 'SpeechLabClient.cs', 'OrWebServer.cs' | ForEach-Object { Join-Path $b $_ }) -ReferencedAssemblies 'System.Xml', 'System.Web.Extensions', 'System.Drawing'
$mo = [OrClientTool.MoClient]
$cat = $mo.GetMethod('ResolveLabCategory', [Reflection.BindingFlags]'Static,Public,NonPublic')

# 院內名稱 → 簡稱、分類；第四欄是院內來源那張表
$cases = @(
    @('BUN 尿素氮', 'BUN', 'RFT', '生化'), @('Creatinine 肌酐酸', 'Cr', 'RFT', '生化'), @('eGFR', 'eGFR', 'RFT', '生化'),
    @('SGOT (AST)', 'AST', 'LFT', '生化'), @('SGPT (ALT)', 'ALT', 'LFT', '生化'), @('T-Bil', 'T-Bil', 'LFT', '生化'), @('D-Bil', 'D-Bil', 'LFT', '生化'),
    @('ALK-P', 'ALP', 'LFT', '生化'), @('ALP', 'ALP', 'LFT', '生化'), @('r-GT', 'GGT', 'LFT', '生化'), @('Albumin', 'Alb', 'LFT', '生化'),
    @('Na', 'Na', '電解質', '生化'), @('K (Potassium)', 'K', '電解質', '生化'), @('Ca (Calcium)', 'Ca', '電解質', '生化'), @('Free Ca', 'iCa', '電解質', '生化'),
    @('Glucose AC', 'Glu', '生化', '生化'), @('HbA1c', 'HbA1c', '生化', '血液凝血'), @('Uric acid 尿酸', 'UA', '生化', '生化'), @('Triglyceride', 'TG', '生化', '生化'),
    @('Lactate', 'Lactate', '生化', '生化'), @('Ammonia (血氨)', 'Ammonia', '生化', '生化'), @('Lipase', 'Lipase', '生化', '生化'),
    @('C.R.P', 'CRP', '發炎', '血清免疫'), @('hs-CRP', 'hs-CRP', '發炎', '生化'), @('Procalcitonin', 'PCT', '發炎', '生化'), @('E.S.R', 'ESR', '發炎', '血液凝血'),
    @('APTT 部份凝血活脢時間', 'APTT', '凝血', '血液凝血'), @('Prothromin time凝血脢原時間', 'PT', '凝血', '血液凝血'), @('INR', 'INR', '凝血', '血液凝血'), @('D-Dimer', 'D-dimer', '凝血', '血液凝血'),
    @('Troponin I', 'Trop I', '心肌', '生化'), @('CK-MB', 'CK-MB', '心肌', '生化'), @('C.P.K. 肌酸磷化脢', 'CPK', '心肌', '生化'), @('NT-proBNP', 'NT-proBNP', '心肌', '生化'),
    @('HBs Ag', 'HBsAg', '感染', '血清免疫'), @('Anti-HCV', 'Anti-HCV', '感染', '血清免疫'), @('HIV Ab', 'HIV', '感染', '血清免疫'), @('RPR', 'RPR', '感染', '血清免疫'),
    @('ALB(U)/CRE(U)', 'ALB/CRE(u)', '尿液', '生化'), @('Urine Creatinine', 'U-Cr', '尿液', '生化'),
    # 院內醫令上的正式名稱
    @('S-GOT/AST', 'AST', 'LFT', '生化'), @('S-GPT/ALT', 'ALT', 'LFT', '生化'), @('Bilirubin-direct', 'D-Bil', 'LFT', '生化'), @('bilirubin-Total', 'T-Bil', 'LFT', '生化'), @('Total Protein', 'TP', 'LFT', '生化'),
    @('C.C.R.', 'CCr', 'RFT', '生化'), @('L.D.H.', 'LDH', '生化', '生化'), @('前降鈣素原(PCT)', 'PCT', '發炎', '生化'), @('Fibr(quantitative)(PT試管)', 'Fibrinogen', '凝血', '血液凝血'),
    @('NT-pro BNP', 'NT-proBNP', '心肌', '生化'), @('HCV-RNA(定量)(黃頭管5mL)', 'HCV RNA', '感染', '血清免疫'), @('24h urine Na', '24h U-Na', '尿液', '生化'), @('尿液肌酸酐(聯合)', 'U-Cr', '尿液', '生化'),
    # 少見的一律放其他，不管來自哪張表
    @('SCC', 'SCC', '其他', '血清免疫'), @('IgE', 'IgE', '其他', '血清免疫'), @('Zinc', 'Zinc', '其他', '生化'), @('Blood type', 'Blood type', '其他', '血液凝血'), @('Color', 'Color', '其他', '糞便檢驗'),
    # 名稱像、其實不同的項目不能認錯
    @('CA 125', 'CA 125', '其他', '血清免疫'), @('CA-19-9', 'CA 19-9', '其他', '血清免疫'), @('CA153', 'CA 15-3', '其他', '血清免疫'),
    @('Alpha-Fetoprotein', 'AFP', '其他', '血清免疫'), @('Alpha-1-antitrypsin', 'Alpha-1-antitrypsin', '其他', '血清免疫'), @('TSH-Recepter Ab(聯合)', 'TSH receptor Ab', '其他', '血清免疫'),
    @('K他命確認(尿液,中山)', 'Ketamine', '其他', '血清免疫'), @('Creatinine(體液)', 'Cr (體液)', '其他', '生化'), @('4小時透析液 Glucose', 'Glu (透析液 4hr)', '其他', '生化'), @('Albumin(胸水)', 'Alb (胸水)', '其他', '生化'),
    @('Insulin (低血糖,75g OGTT,2小時,聯合)', 'Insulin 2hr', '其他', '血清免疫'), @('Hippuric acid(馬尿酸)-上班前(尿液,中榮)', 'Hippuric acid', '其他', '生化'), @('EGFR突變檢測(exon18,19,20,21)', 'EGFR 基因檢測', '其他', '生化'),
    @('LDH1', 'LDH1', '其他', '血清免疫'), @("Mixing APTT 120'", "Mixing APTT 120'", '其他', '血液凝血'), @('Bone-ALP', 'Bone-ALP', '其他', '生化'), @('登革熱病毒抗體IgM檢查', '登革熱病毒抗體IgM檢查', '其他', '血清免疫'),
    @('Na (U)', 'U-Na', '尿液', '生化'), @('Urine K', 'U-K', '尿液', '生化'), @('Creatinine (U)', 'U-Cr', '尿液', '生化'), @('Glucose (Urine)', 'U-Glu', '尿液', '生化'), @('Urine Amylase', 'U-Amylase', '尿液', '生化'))
foreach ($c in $cases) {
    $n = $mo::NormalizeLabName($c[0]); $g = $cat.Invoke($null, @($n, $c[3]))
    Check "檢驗「$($c[0])」" ($n -ceq $c[1] -and $g -eq $c[2]) "$n／$g，應該是 $($c[1])／$($c[2])"
    Check "再整理一次不變「$n」" ($mo::NormalizeLabName($n) -ceq $n) $mo::NormalizeLabName($n)
}
Check '整張表就是一類' (($cat.Invoke($null, @('U/A', '尿液常規')) -eq '尿液') -and ($cat.Invoke($null, @('WBC', 'CBC/DC')) -eq 'CBC/DC')) ''

# 入院記錄：同一天依固定順序排，不照院內回傳的順序；沒見過的分類放最後
. (Join-Path $App 'lib\psh-builder.ps1')
$mk = { param($d, $k, $n) [pscustomobject]@{ orderedDate = $d; category = $k; name = $n; value = '1'; unit = ''; isAbnormal = $false } }
$labs = @((& $mk '2026-12-20' '其他' 'Zinc'), (& $mk '2026-12-20' '新分類' 'X'), (& $mk '2026-12-20' 'LFT' 'AST'), (& $mk '2026-12-20' '電解質' 'Na'), (& $mk '2026-12-20' 'RFT' 'BUN'),
    (& $mk '2026-12-20' 'LFT' 'ALT'), (& $mk '2026-12-20' 'CBC/DC' 'WBC'), (& $mk '2026-12-21' '其他' 'IgE'))
$o = Build-LabImageSectionFromBundle ([pscustomobject]@{ labTests = $labs })
$got = @($o -split "`r?`n" | Where-Object { $_ -match '^2026' }) -join ' | '
Check '分類順序' ($got -eq '2026-12-21 (其他): IgE 1 | 2026-12-20 (CBC/DC): WBC 1 | 2026-12-20 (RFT): BUN 1 | 2026-12-20 (LFT): AST 1, ALT 1 | 2026-12-20 (電解質): Na 1 | 2026-12-20 (其他): Zinc 1 | 2026-12-20 (新分類): X 1') $got
Complete-Test
