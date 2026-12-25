#Requires -Version 5.1
# 手術部位（左右側）判斷的自我檢查：powershell -NoProfile -ExecutionPolicy Bypass -File app\lib\os99\test-site.ps1
# 例子都是自編的，不放真實病人資料。改 Detect-SiteLocal 前後都要跑；遇到判錯的寫法，先加進來再改程式。
# 原則：可以留空讓使用者自己選，但不可以把雙側判成單側、把右側判成左側。
. (Join-Path $PSScriptRoot 'gmr.ps1')

$cases = @(
    # 一般寫法
    @('Lt COM', 'Lt tympanoplasty', '左側'), @('Left chronic otitis media', '', '左側'), @("L't thyroid nodule", '', '左側')
    @('Rt cholesteatoma', 'Rt mastoidectomy', '右側'), @('Right parotid tumor', '', '右側'), @("R't OME", "R't grommet", '右側')
    @('RT OME', 'RT GROMMET', '右側'), @('Rt. ear COM', '', '右側'), @('Hearing loss (Rt)', '', '右側'), @('Rt-sided hearing loss', '', '右側')
    @('COM, L', 'tympanoplasty (L)', '左側'), @('L ear COM', '', '左側'), @('R parotid mass', '', '右側'), @('OME, Rt', '', '右側'), @('rt. tonsil cancer', '', '右側')
    @('Rt 2nd branchial cleft cyst', 'excision', '右側'), @('Rt 3 cm neck mass', '', '右側')
    @('左耳中耳炎', '', '左側'), @('右側甲狀腺結節', '', '右側'), @('Lt耳廔管', '', '左側'), @('Rt中耳炎', '', '右側')
    @('Admitted for Rt tympanoplasty', '', '右側'), @('CRS s/p FESS', 'Rt revision FESS', '右側')
    # 雙側
    @('Bilateral CRS', 'FESS', '雙側'), @('OME, bil.', '', '雙側'), @('B/L OME', '', '雙側'), @('雙側鼻竇炎', '', '雙側')
    @('Lt COM and Rt otosclerosis', '', '雙側'), @('Lt cholesteatoma', 'Lt tympanoplasty and Rt myringotomy', '雙側')
    @('Left cholesteatoma with Rt otitis media', '', '雙側'), @('Rt and Lt OME', '', '雙側'), @('Rt & Lt OME', '', '雙側'), @('Lt and Rt OME', '', '雙側')
    @('Lt otitis media, prior Rt mastoidectomy', '', '雙側'), @('Lt COM s/p Rt mastoidectomy', '', '雙側')
    @('Lt parotid tumor', 'Lt parotidectomy + Rt neck dissection', '雙側'), @('Lt tonsil cancer and Rt tongue base tumor', '', '雙側')
    @('Lt中耳炎', 'Rt grommet', '雙側'), @('左耳中耳炎', '右耳通氣管置入', '雙側'), @('Lt vocal polyp for Rt vocal nodule', '', '雙側')
    @('Lt COM s/p rt. grommet insertion', '', '雙側'), @('Lt COM and rt. otosclerosis', '', '雙側'), @('Lt tonsil cancer, rt. parotid tumor', '', '雙側')
    # RT＝放射治療
    @('NPC s/p RT, Lt OME', 'Lt grommet', '左側'), @('NPC s/p CCRT, Lt OME', '', '左側'), @('NPC s/p CT/RT, Lt OME', '', '左側'), @('NPC s/p chemo-RT, Rt OME', '', '右側')
    @('Lt tongue cancer s/p RT', '', '左側'), @('Lt tongue cancer s/p OP and RT', '', '左側'), @('Lt tonsil cancer post-RT', '', '左側'), @('Lt tonsil cancer, RT completed', '', '左側')
    @('Lt neck mass, NPC s/p RT 70Gy/35Fx', '', '左側'), @('NPC s/p RT 2019, Lt OME', '', '左側'), @('NPC s/p RT 112/05, Lt OME', '', '左側'), @('NPC s/p RT for 7 weeks, Lt OME', '', '左側')
    @('RT-induced Lt hearing loss', '', '左側'), @('Lt hearing loss due to RT-related otitis', '', '左側')
    @('Tonsil cancer s/p OP + RT, Lt OME', 'biopsy', '左側'), @('Tonsil cancer post RT, Lt OME', '', '左側'), @('NPC under RT, Lt OME', '', '左側')
    @('NPC s/p RT, Rt OME', '', '右側'), @('Rt tonsil cancer s/p RT', '', '右側'), @('Rt vocal cord cancer', '', '右側'), @('Rt buccal cancer', '', '右側')
    # 分不出來的留空，由使用者自己選
    @('NPC s/p RT', '', ''), @('NPC s/p CCRT', '', ''), @('Laryngeal cancer', 'Port-A for RT', ''), @('Tonsil hypertrophy', 'Tonsillectomy', ''), @('', '', '')
    @('Lt tongue cancer with RT', '', ''), @('Lt tongue cancer, RT', '', ''), @('NPC (RT), Lt OME', '', ''), @('Lt neck mass, NPC s/p RT trismus', '', '')
    @('Lt COM', 'Lt tympanoplasty, R myringotomy', ''), @('Rt COM', 'Rt tympanoplasty, L myringotomy', '')
    @('Lt COM status post rt. otitis media', '', ''), @('COM s/p Rt and Lt tympanoplasty', '', ''), @('COM s/p Rt, Lt tympanoplasty', '', ''), @('NPC s/p RT. Lt OME', '', '')
    # 不是左右側的 R、L
    @('Lt neck mass, R/O lymphoma', '', '左側'), @('R/O NPC', 'biopsy', ''), @('Lt neck mass, r/o TB', '', '左側')
)
$bad = 0
foreach ($c in $cases) {
    $got = [string](Detect-SiteLocal -Diagnosis $c[0] -Procedure $c[1])
    if ($got -cne $c[2]) { $bad++; "✗ $($c[0]) / $($c[1])：得到「$got」，應為「$($c[2])」" }
}
if ($bad) { "$bad / $($cases.Count) 個不對"; exit 1 }
"ok（$($cases.Count) 個）"
