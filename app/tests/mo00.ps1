# MO00 住院醫師填寫：填完後的核對。用假的 MO00 視窗，不會碰真的程式
. (Join-Path $PSScriptRoot '_common.ps1')
Add-Type @'
using System; using System.Collections.Generic;
namespace Mo00ResidentTool {
  public class Row { public int ClickX, ClickY; public bool ResidentHasInk; public string RowSig, ExactVs, ExactResident; }
  public class Grid { public IntPtr MainHwnd, FormHwnd, GridHwnd; public int[] ColXs, RowYs; public int ResidentColIdx; }
  public static class Win32Helper {
    public static Queue<Row[]> Scans = new Queue<Row[]>(); public static int Verified = 0, Retries = 0; public static bool Abort = false; public static string[] Typed;
    public static bool SetProcessDPIAware() { return true; }
    public static Grid FindMo00Grid() { return new Grid(); }
    public static Row[] DetectGridAndPrepareOcrSheet(Grid g, string p, ref int a, ref int b, ref int c) { return Scans.Dequeue(); }
    public static int FillCellsVerified(IntPtr m, IntPtr f, IntPtr g, int[] xs, int[] ys, int w, int h, string[] v, int d, ref bool aborted, ref int verified, ref int retries) {
      Typed = v; aborted = Abort; verified = Verified; retries = Retries; return v.Length; }
  }
}
'@
. (Join-Path $App 'lib\mo00-assign.ps1')
$dir = New-TestDir 'mo00'

function New-Row([string]$Sig, [string]$Vs, [string]$Resident = '', [bool]$Ink = [bool]$Resident) {
    $r = New-Object Mo00ResidentTool.Row; $r.RowSig = $Sig; $r.ExactVs = $Vs; $r.ExactResident = $Resident; $r.ResidentHasInk = $Ink; $r
}
# 三位病人，試算後三列都要填甲一；$After 是填完重掃看到的樣子
function Invoke-Case([object[]]$After, [int]$Verified = 3, [int]$Retries = 0, [bool]$Abort = $false, [string]$Mode = 'name') {
    $script:Mo00Cfg = [pscustomobject]@{
        vsGroups = @([pscustomobject]@{ id = 'G1'; doctors = @('王主治'); assignedR = '測試甲' })
        residents = @([pscustomobject]@{ rank = 'R1'; name = '測試甲'; code = '90001'; priority = $true; minCount = 1; maxCount = 10; enabled = $true },
                      [pscustomobject]@{ rank = 'R2'; name = '練習乙'; code = '90002'; priority = $false; minCount = 0; maxCount = 10; enabled = $true })
        keepExisting = $true; fillMode = $Mode; delayMs = 100 }
    $blank = { , [Mo00ResidentTool.Row[]]@((New-Row 'a' '王主治'), (New-Row 'b' '王主治'), (New-Row 'c' '王主治')) }
    $w = [Mo00ResidentTool.Win32Helper]
    $w::Scans.Clear(); $w::Scans.Enqueue((& $blank)); $w::Scans.Enqueue((& $blank)); $w::Scans.Enqueue([Mo00ResidentTool.Row[]]$After)
    $w::Verified = $Verified; $w::Retries = $Retries; $w::Abort = $Abort
    $null = Invoke-Mo00Scan $dir
    Invoke-Mo00Fill $dir
}
$ok = { @((New-Row 'a' '王主治' '測試甲'), (New-Row 'b' '王主治' '測試甲'), (New-Row 'c' '王主治' '測試甲')) }

$r = Invoke-Case (& $ok)
Check '三列都對才說驗收通過' (-not $r.warn -and $r.message -match '全數驗收通過') $r.message
$a = & $ok; $a[1] = New-Row 'b' '王主治' '' $true
$r = Invoke-Case $a
Check '讀不出姓名的列要請使用者核對' ($r.warn -and $r.message -match '第 2 列' -and $r.message -match '讀不出' -and $r.message -notmatch '驗收通過') $r.message
$r = Invoke-Case $a -Retries 1
Check '有補漏時也一樣' ($r.warn -and $r.message -match '第 2 列' -and $r.message -notmatch '驗收通過') $r.message
$a[2] = New-Row 'c' '王主治' '練習乙'
$r = Invoke-Case $a
Check '姓名不同與讀不出分開列' ($r.warn -and $r.message -match '第 3 列[^第]*不同' -and $r.message -match '第 2 列[^第]*讀不出') $r.message
$a = & $ok; $a[0] = New-Row 'z' '王主治' '測試甲'
$r = Invoke-Case $a
Check '病人換了要警告' ($r.warn -and $r.message -match '第 1 列[^第]*不同') $r.message
$a = & $ok; $a[2] = New-Row 'c' '王主治' '' $false
$r = Invoke-Case $a -Verified 2
Check '空白的列不算完成' ($r.warn -and $r.message -match '2 / 3' -and $r.message -match '第 3 列') $r.message
$r = Invoke-Case @((& $ok)[0])
Check '填完後列數變少要警告' ($r.warn -and $r.message -match '第 2、3 列') $r.message
$r = Invoke-Case (& $ok) -Mode 'code'
Check '用代碼填，畫面顯示姓名也算對' (-not $r.warn -and [Mo00ResidentTool.Win32Helper]::Typed[0] -eq '90001') $r.message
$r = Invoke-Case (& $ok) -Verified 1 -Abort $true
Check '按 ESC 中止不說通過' ($r.aborted -and $r.message -match '中止') $r.message

# ── 分配：優先 R 人數要平均，自己 VS 的病人盡量留給自己 ──
# $Vs：每位主治的病人數，甲→R1、乙→R2、丙→R3（優先），丁→R4（候補），'?' 是沒對應的主治；$Keep：已經掛名的人數
function Get-Alloc([hashtable]$Vs, [hashtable]$Keep = @{}, [int]$Max = 10) {
    $n = 0; $script:Mo00Cfg = [pscustomobject]@{ keepExisting = $true
        vsGroups = @('甲', '乙', '丙', '丁' | ForEach-Object { $n++; [pscustomobject]@{ id = "G$n"; doctors = @("主治$_"); assignedR = "住院$_" } })
        residents = @(1..4 | ForEach-Object { [pscustomobject]@{ rank = "R$_"; name = '住院' + '甲乙丙丁'[$_ - 1]; priority = $_ -le 3; minCount = $(if ($_ -le 3) { 7 } else { 0 }); maxCount = $Max; enabled = $true } }) }
    $rows = New-Object Collections.ArrayList
    foreach ($k in $Keep.Keys) { for ($i = 0; $i -lt $Keep[$k]; $i++) { [void]$rows.Add([pscustomobject]@{ VS = "主治$k"; CurrentR = "住院$k"; AssignedR = ''; Status = '' }) } }
    foreach ($k in ($Vs.Keys | Sort-Object)) { for ($i = 0; $i -lt $Vs[$k]; $i++) { [void]$rows.Add([pscustomobject]@{ VS = "主治$k"; CurrentR = ''; AssignedR = ''; Status = '' }) } }
    $script:Mo00LastScan = [pscustomobject]@{ Rows = $rows }
    $a = Build-Mo00Allocation $dir
    [pscustomobject]@{ N = (@($a.summary | ForEach-Object { $_.total }) -join '/'); Rows = $rows; Own = @($rows | Where-Object { $_.AssignedR -and $_.AssignedR.Substring(2) -eq $_.VS.Substring(2) }).Count }
}
foreach ($c in @(
    @('一位 VS 有 10 位，其他各 7 位', @{ 甲 = 10; 乙 = 7; 丙 = 7 }, @{}, '8/8/8/0'),
    @('病人多的是 R3 也一樣', @{ 甲 = 7; 乙 = 7; 丙 = 10 }, @{}, '8/8/8/0'),
    @('除不盡時差 1 位，多的留給自己 VS 有剩的人', @{ 甲 = 7; 乙 = 7; 丙 = 8 }, @{}, '7/7/8/0'),
    @('候補的病人也平均分給優先 R', @{ 甲 = 9; 乙 = 5; 丙 = 4; 丁 = 6 }, @{}, '8/8/8/0'),
    @('沒對應的主治平均分', @{ '?' = 25 }, @{}, '9/8/8/0'),
    @('已掛名的算進人數', @{ 甲 = 6; 乙 = 5; 丙 = 4 }, @{ 甲 = 9 }, '9/8/7/0'),
    @('已掛名超過平均的不再加', @{ 甲 = 14 }, @{ 甲 = 10 }, '10/7/7/0'),
    @('優先 R 滿上限才輪到候補', @{ 甲 = 20; 乙 = 6; 丙 = 6 }, @{}, '10/10/10/2'),
    @('不夠每人 7 位時照 R1→R2→R3 補滿', @{ 甲 = 5; 乙 = 5; 丙 = 5 }, @{}, '7/7/1/0'))) {
    $r = Get-Alloc $c[1] $c[2]; Check "分配：$($c[0])（要 $($c[3])）" ($r.N -eq $c[3]) $r.N
}
# 隨機組合：每位病人都有分到、優先 R 差距不超過 1、自己 VS 的病人留到不能再多
$rnd = New-Object Random 7; $wrong = @()
for ($t = 0; $t -lt 150; $t++) {
    $v = @{ 甲 = $rnd.Next(0, 13); 乙 = $rnd.Next(0, 13); 丙 = $rnd.Next(0, 13); 丁 = $rnd.Next(0, 5); '?' = $rnd.Next(0, 4) }
    $sum = ($v.Values | Measure-Object -Sum).Sum; if ($sum -lt 21 -or $sum -gt 30) { continue }
    $r = Get-Alloc $v; $n = @($r.N -split '/' | ForEach-Object { [int]$_ }); $m = $n[0..2] | Measure-Object -Max -Min
    $left = $sum % 3; $base = [Math]::Floor($sum / 3)   # 每人 base 位，再多 left 位給自己 VS 有剩的人
    $own = 0; $over = 0; foreach ($k in '甲', '乙', '丙') { $own += [Math]::Min($v[$k], $base); if ($v[$k] -gt $base) { $over++ } }
    if (($m.Maximum - $m.Minimum) -gt 1 -or $n[3] -or @($r.Rows | Where-Object { -not $_.AssignedR }).Count -or $r.Own -ne ($own + [Math]::Min($over, $left))) { $wrong += "$($v.甲),$($v.乙),$($v.丙),$($v.丁),$($v.'?') → $($r.N) 自己 $($r.Own)" }
}
Check '分配：隨機組合' (-not $wrong) "$($wrong.Count) 組不對，例如 $($wrong | Select-Object -First 1)"
Remove-Item $dir -Recurse -Force
Complete-Test
