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
Remove-Item $dir -Recurse -Force
Complete-Test
