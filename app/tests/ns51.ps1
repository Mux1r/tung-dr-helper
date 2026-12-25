# NS51 自費勾選前的病人核對。用假的 NS51 視窗，記下按了什麼，不會碰真的程式
. (Join-Path $PSScriptRoot '_common.ps1')
Add-Type @'
using System; using System.Collections.Generic;
public class Ctl { public IntPtr Hwnd; public string ClassName = "", Text = ""; public int Left, Top, Width, Height, Checked; }
public static class Os99Win32 {
  public static List<string> Done = new List<string>(); public static string Chart = null; public static int ShowChartAfter = 0; static int reads = 0;
  public static void Reset(string chart, int after) { Done.Clear(); Chart = chart; ShowChartAfter = after; reads = 0; }
  public static IntPtr[] FindTopWindowsByClass(string c, bool v) { return c == "TfmMainfrm" ? new IntPtr[] { (IntPtr)1 } : new IntPtr[0]; }
  public static string GetText(IntPtr h) { return "自費材料登錄"; }
  public static void BringToFront(IntPtr h) { }
  static Ctl C(int h, string c, string t) { return new Ctl { Hwnd = (IntPtr)h, ClassName = c, Text = t }; }
  public static Ctl[] EnumChildren(IntPtr h, bool v) {
    if ((int)h == 10) return new[] { C(11, "TEdit", "") };
    if ((int)h == 20) return new[] { C(21, "TDBGrid", "") };
    var l = new List<Ctl> { C(10, "TGroupBox", "關鍵字"), C(20, "TTabSheet", "手術材料"), C(30, "TBitBtn", "材料匯入"), C(40, "TComboBox", "全部") };
    if (Chart != null && ++reads > ShowChartAfter) l.Add(C(41, "TComboBox", Chart));
    return l.ToArray(); }
  public static void ClickAt(int x, int y) { Done.Add("click"); }
  public static bool SetEditText(IntPtr h, string t) { Done.Add("code " + t); return true; }
  public static void SendEnter(IntPtr h) { }
  public static bool WaitEditQueue(IntPtr h, string t, int ms) { return true; }
  public static void ClickButton(IntPtr h) { Done.Add("import"); }
}
'@
. (Join-Path $App 'lib\os99\os99.ps1')
$script:Warned = @(); function Add-Log([string]$m) { $script:Warned += $m }
$items = @([pscustomobject]@{ code = 'TEST01'; name = '測試材料'; qty = 1 })
# 回傳錯誤訊息；沒有錯誤就是空字串
function Invoke-Case([string]$Expected, $Ns51Chart, [int]$After = 0) {
    [Os99Win32]::Reset($(if ($null -eq $Ns51Chart) { [NullString]::Value } else { $Ns51Chart }), $After)
    try { $null = Fill-Ns51SelfPay -Items $items -ExpectedChart $Expected; '' } catch { $_.Exception.Message }
}
$acted = { [Os99Win32]::Done.Count -gt 0 }

$e = Invoke-Case '1234567' '1234567'
Check '同一位病人才勾選' (-not $e -and [Os99Win32]::Done -contains 'code TEST01' -and [Os99Win32]::Done -contains 'import') $e
$e = Invoke-Case '1234567' '7654321'
Check '不同病人停止，什麼都沒按' ($e -match '不符' -and -not (& $acted)) "$e / $([Os99Win32]::Done)"
$e = Invoke-Case '1234567' $null
Check 'NS51 讀不到病歷號就停止，什麼都沒按' ($e -match '讀不到病歷號' -and -not (& $acted)) "$e / $([Os99Win32]::Done)"
$e = Invoke-Case '' '1234567'
Check '手術通知沒有病歷號也停止' ($e -match '病歷號' -and -not (& $acted)) "$e / $([Os99Win32]::Done)"
$e = Invoke-Case '1234567' '1234567' 3
Check '視窗剛開、病歷號晚一點出現會等' (-not $e -and [Os99Win32]::Done -contains 'import') $e
$e = Invoke-Case '0123456' '123456'
Check '前面差一個 0 是同一位' (-not $e) $e
Complete-Test
