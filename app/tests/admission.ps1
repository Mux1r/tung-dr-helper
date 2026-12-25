# 入院記錄：匯入分段、生命徵象、菸酒檳榔、檢驗筆數、麻醉方式、重貼時略過已貼的
. (Join-Path $PSScriptRoot '_common.ps1')
foreach ($n in 'admission-import', 'psh-builder', 'os99\os99', 'moclient') { . (Join-Path $App "lib\$n.ps1") }

# 報告裡的 IMPRESSION、Diagnosis 不可以被當成新的段落
$r = Import-AdmText (@'
主訴：
Cough
檢查／檢驗報告：
--- 檢查／影像／病理 ---
- [2026-12-01] Neck CT
  FINDINGS: mass
  IMPRESSION:
  Suspicious laryngeal cancer, T2
  Enlarged left level III node
- [2026-12-02] Pathology
  Diagnosis: squamous cell carcinoma

疾病診斷：
1. Laryngeal cancer
住院診療計畫：
Plan A
'@)
Check '報告內容完整留在檢查報告' ($r.LAB -match 'T2' -and $r.LAB -match 'level III' -and $r.LAB -match 'squamous') $r.LAB
Check '疾病診斷' ($r.DX -eq '1. Laryngeal cancer') $r.DX
Check '診療計畫' ($r.PLAN -eq 'Plan A') $r.PLAN
$r = Import-AdmText "  主訴：`n  Cough`n  檢查／檢驗報告：`n  abc`n    IMPRESSION: x`n  疾病診斷：`n  dx1"
Check '整份縮排也能分段' ($r.DX -eq 'dx1' -and $r.LAB -match 'IMPRESSION') ($r | Out-String)

# 生命徵象：沒量到的不可以補正常值
function Get-Vitals([hashtable]$V) { Build-VitalsHeaderFromNp ([pscustomobject]@{ npVitals = [pscustomobject]$V }) }
$v = Get-Vitals @{ bt = '38.9' }; Check '只有體溫' ($v -match '38\.9 ℃' -and $v -notmatch '78|16 /|124') $v
$v = Get-Vitals @{ sbp = '88'; dbp = '50' }; Check '只有血壓' ($v -match '88/50 mmHg' -and $v -notmatch '36\.5|78') $v
$v = Get-Vitals @{ bt = '36.8'; hr = '80'; rr = '18'; sbp = '120'; dbp = '70' }
Check '都有' ($v -eq "Vital signs: Body Temperature: 36.8 ℃, Pulse Rate: 80 /min,`r`n             Respiratory Rate: 18 /min, Blood Pressure: 120/70 mmHg") $v
$v = Get-Vitals @{}; Check '都沒有' ($v -eq '') $v
$note = "PE：`r`nVital signs: Body Temperature: 36.5 ℃, Pulse Rate: 78 /min,`r`n             Respiratory Rate: 16 /min, Blood Pressure: 124/76 mmHg`r`nConsciousness: alert"
$o = Merge-PshIntoAdmissionNote $note ([pscustomobject]@{ basic = [pscustomobject]@{ age = '58' } }) $App
Check '範本的正常值換成未記錄' ($o -match 'Body Temperature: 未記錄' -and $o -notmatch '124/76' -and $o -match 'Consciousness: alert') $o

# 菸酒檳榔：AI 文字、護理評估 → 個人歷史 (4)(5)(6)
$habits = @(
    @('Smoking: 1 PPD for 30 years, denied betelnut', $null, 'Smoking: 1 PPD for 30 years \| .*Alcohol: denied \| .*Betelnut: denied'),
    @('ex-smoker, 1.5 PPD x 20 years, quit 5 years ago, none currently', $null, 'Smoking: ex-smoker, 1.5 PPD x 20 years, quit 5 years ago, none currently'),
    @("Smoking: denied`nAlcohol: denied`nBetelnut: denied", $null, 'Smoking: denied \| .*Alcohol: denied \| .*Betelnut: denied'),
    @('Smoking: 1 PPD for 30 years, no alcohol', $null, 'Smoking: 1 PPD for 30 years \| .*Alcohol: denied'),
    @('Denied smoking, alcohol, or betel nut use', $null, 'Smoking: denied \| .*Alcohol: denied \| .*Betelnut: denied'),
    @('Smoking: no, Alcohol: 1 bottle/day, Betelnut: no', $null, 'Smoking: denied \| .*Alcohol: 1 bottle/day \| .*Betelnut: denied'),
    @('Social drinker, never smoker', $null, 'Smoking: denied \| .*Alcohol: Social drinker'),
    @('', @('菸', '酒', '檳榔', '1PPD*20年'), 'Smoking: yes \(1PPD\*20年\) \| .*Alcohol: yes \(amount/duration not specified\) \| .*Betelnut: yes \(amount'),
    @('', @('菸', '酒', '每天，20年'), 'Smoking: yes \(amount/duration not specified; 護理評估備註：每天，20年\) \| .*Alcohol: yes \(amount/duration not specified\)'),
    @('', @('酒', '20年'), 'Smoking: denied \| .*Alcohol: yes \(20年\)'),
    @('', @('菸', '酒', '菸1包20年，酒1瓶/天'), 'Smoking: yes \(菸1包20年\) \| .*Alcohol: yes \(酒1瓶/天\)'),
    @('Smoking: $1 pack', $null, 'Smoking: \$1 pack'))
foreach ($c in $habits) {
    $np = if ($c[1]) { [pscustomobject]@{ habits = $c[1] } } else { [pscustomobject]@{} }
    $o = Build-PshFromNp ([pscustomobject]@{ basic = [pscustomobject]@{ age = '58' }; npAssessment = $np }) $c[0] $App
    $got = ($o -split "`r?`n" | Where-Object { $_ -match '^\((4|5|6)\)' }) -join ' | '
    Check "菸酒檳榔 $($c[0]) $($c[1])" ($got -match $c[2]) $got
}

# 檢驗太多時：異常值不管新舊都要留，並說明另有幾筆
$labs = @(foreach ($d in 1..10) { foreach ($k in 0..11) { [pscustomobject]@{ orderedDate = "2026-11-$($d.ToString('00'))"; category = 'CBC'; name = "C$k"; value = "$d"; unit = ''; isAbnormal = $false } } })
$labs += [pscustomobject]@{ orderedDate = '2026-12-20'; category = 'Bio'; name = 'K'; value = '6.8'; unit = 'mmol/L'; isAbnormal = $true; abnormalDir = 'H' }
$labs += [pscustomobject]@{ orderedDate = '2026-10-01'; category = 'Coag'; name = 'INR'; value = '3.9'; unit = ''; isAbnormal = $true; abnormalDir = 'H' }
$o = Build-LabImageSectionFromBundle ([pscustomobject]@{ labTests = $labs })
Check '異常值都留著' ($o -match 'K 6\.8' -and $o -match 'INR 3\.9' -and $o -match '另有 2 筆') $o
$o = Build-LabImageSectionFromBundle ([pscustomobject]@{ labTests = $labs[0..5] }); Check '不多就不寫另有幾筆' ($o -notmatch '另有') $o

$anes = @{ '1: G.A' = 'GA'; '2: L.A' = 'LA'; 'IVGA' = 'IVGA'; 'I.V.G.A' = 'IVGA'; 'Mask G.A' = 'MASK'; 'S.A' = 'SA'; 'E.A.' = 'EA'; 'N.B' = 'NB'; 'H.S' = 'HS'; 'S.B' = 'SB'; 'Standby' = 'SB'; '' = ''; 'GA' = 'GA' }
foreach ($k in $anes.Keys) { $g = Map-AnesthesiaKey $k; Check "麻醉方式「$k」" ($g -eq $anes[$k]) $g }

# 重貼：用看不見的文字框代替住院醫囑的欄位
Add-Type -AssemblyName System.Windows.Forms
$form = New-Object Windows.Forms.Form; $AdmSec = @{}
foreach ($k in 'CC', 'PI', 'PH', 'DX', 'PE') {
    $tb = New-Object Windows.Forms.TextBox; $tb.Multiline = $true; $tb.MaxLength = 0
    $form.Controls.Add($tb); $null = $tb.Handle; $AdmSec[$k] = @{ Edit = $tb.Handle; T = $tb }
}
$null = $form.Handle; $AdmSec.CC.T.Text = '[ ]patient  [ ]family'
$new = "Right ear hearing loss for 3 days`nand tinnitus — 耳鳴"
Check '還沒貼過' (-not (Test-AdmHas CC $new))
Add-AdmEnd CC $new -NewLine; Check '貼過就認得' (Test-AdmHas CC $new) $AdmSec.CC.T.Text
Check '只有一部分相同不算貼過' (-not (Test-AdmHas CC 'Right ear hearing'))
Add-AdmStart PH "DM`nHTN"; Check '貼在最前面也認得' (Test-AdmHas PH "DM`r`nHTN") $AdmSec.PH.T.Text
Check '順序不同不算貼過' (-not (Test-AdmHas PH "HTN`r`nDM"))
Complete-Test
