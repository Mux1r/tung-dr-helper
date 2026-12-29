# NS51 自費勾選前的病人核對。用假的 NS51 視窗，記下按了什麼，不會碰真的程式
. (Join-Path $PSScriptRoot '_common.ps1')
Add-Type @'
using System; using System.Collections.Generic;
public class Ctl { public IntPtr Hwnd; public string ClassName = "", Text = ""; public int Left, Top, Width, Height, Checked; }
public static class Os99Win32 {
  public static List<string> Done = new List<string>(); public static string Chart = null; public static int ShowChartAfter = 0; static int reads = 0;
  public static Dictionary<int, int> WinTops = new Dictionary<int, int>();
  public static Dictionary<int, string> PastedText = new Dictionary<int, string>();
  public static void Reset(string chart, int after) { Done.Clear(); Chart = chart; ShowChartAfter = after; reads = 0; VclLabels.Clear(); SpeedClicks.Clear(); TabClicks.Clear(); TopWins.Clear(); Children.Clear(); WinTops.Clear(); PastedText.Clear(); Fg = IntPtr.Zero; }
  public static Dictionary<string, string> VclLabels = new Dictionary<string, string>();
  public static List<string> SpeedClicks = new List<string>();
  public static List<string> TabClicks = new List<string>();
  public static Dictionary<string, IntPtr[]> TopWins = new Dictionary<string, IntPtr[]>();
  public static Dictionary<int, Ctl[]> Children = new Dictionary<int, Ctl[]>();
  public static IntPtr Fg = IntPtr.Zero;
  public static IntPtr OnSpeedClickOpenNs51 = IntPtr.Zero;
  public static IntPtr[] FindTopWindowsByClass(string c, bool v) {
    if (TopWins.ContainsKey(c)) return TopWins[c];
    return c == "TfmMainfrm" ? new IntPtr[] { (IntPtr)1 } : new IntPtr[0];
  }
  public static string GetText(IntPtr h) {
    if ((int)h == 900) return "SelfieSign - Google Chrome";
    return "自費材料登錄";
  }
  public static string GetClass(IntPtr h) {
    if ((int)h == 50) return "TfmOsargfrm";
    if ((int)h == 900) return "Chrome_WidgetWin_1";
    return "";
  }
  public static IntPtr GetForegroundWindow() { return Fg; }
  public static bool IsWindow(IntPtr h) { return h != IntPtr.Zero && (int)h != 999; }
  public static bool IsWindowVisible(IntPtr h) { return IsWindow(h); }
  public static void BringToFront(IntPtr h) { Fg = h; }
  public static void ActivateMdiChild(IntPtr m, IntPtr c) { }
  public static int GetWindowTop(IntPtr h) { return WinTops.ContainsKey((int)h) ? WinTops[(int)h] : 0; }
  public static bool PasteEditText(IntPtr h, string t) { PastedText[(int)h] = t; return true; }
  public static string ReadVclFieldText(IntPtr h, string anchor, string contains, string target) {
    string k = ((int)h) + ":" + target;
    return VclLabels.ContainsKey(k) ? VclLabels[k] : "";
  }
  public static bool ClickVclSpeedButton(IntPtr h, string field, string cap) {
    SpeedClicks.Add(((int)h) + ":" + field);
    if (field == "sbNs51" && OnSpeedClickOpenNs51 != IntPtr.Zero) TopWins["TfmMainfrm"] = new[] { OnSpeedClickOpenNs51 };
    return true;
  }
  public static bool SelectTabByText(IntPtr h, string tab) {
    TabClicks.Add(tab);
    if (tab == "材料選擇" && Children.ContainsKey(-1)) Children[1] = Children[-1];
    return true;
  }
  static Ctl C(int h, string c, string t, int l = 0, int top = 0, int w = 100, int ht = 22) { return new Ctl { Hwnd = (IntPtr)h, ClassName = c, Text = t, Left = l, Top = top, Width = w, Height = ht }; }
  public static Ctl[] EnumChildren(IntPtr h, bool v) {
    if (Children.ContainsKey((int)h)) return Children[(int)h];
    if ((int)h == 10) return new[] { C(11, "TEdit", "") };
    if ((int)h == 20) return new[] { C(21, "TDBGrid", "") };
    var l = new List<Ctl> { C(10, "TGroupBox", "關鍵字"), C(20, "TTabSheet", "手術材料"), C(30, "TBitBtn", "材料匯入"), C(40, "TComboBox", "全部") };
    if (Chart != null && ++reads > ShowChartAfter && !v) l.Add(C(41, "TComboBox", Chart));
    else if (Chart != null && ++reads > ShowChartAfter && v && Chart != "__HIDDEN_ONLY__") l.Add(C(41, "TComboBox", Chart));
    return l.ToArray(); }
  public static void ClickAt(int x, int y) { Done.Add("click"); }
  public static bool SetEditText(IntPtr h, string t) { Done.Add("code " + t); return true; }
  public static void SendEnter(IntPtr h) { }
  public static bool WaitEditQueue(IntPtr h, string t, int ms) { return true; }
  public static void ClickButton(IntPtr h) { Done.Add("import"); }
}
'@
. (Join-Path $App 'lib\os99\os99.ps1')
. (Join-Path $App 'lib\os99\selfiesign.ps1')
. (Join-Path $App 'lib\os99\selfpay.ps1')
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

# 1. NS51 從 OS99 左下角帶參數開啟時，TComboBox 為空白、病歷號只在上方 LA_Chart 標籤（包含 5 碼病歷號）
[Os99Win32]::Reset([NullString]::Value, 0)
[Os99Win32]::VclLabels['1:LA_Chart'] = '54321'
$e = try { $null = Fill-Ns51SelfPay -Items $items -ExpectedChart '54321'; '' } catch { $_.Exception.Message }
Check 'NS51 上方 LA_Chart 標籤有病歷號也能核對勾選' (-not $e -and [Os99Win32]::Done -contains 'import') $e

# 2. NS51 開在「材料執行」頁籤時，會自動切到「材料選擇」頁籤再填代碼
[Os99Win32]::Reset('123456', 0)
$fullCtrls = [Os99Win32]::EnumChildren([IntPtr]1, $false)
[Os99Win32]::Children[1] = @($fullCtrls | Where-Object { $_.ClassName -ne 'TGroupBox' })   # 尚未顯示「關鍵字」
[Os99Win32]::Children[-1] = $fullCtrls
$e = try { $null = Fill-Ns51SelfPay -Items $items -ExpectedChart '123456'; '' } catch { $_.Exception.Message }
Check 'NS51 未停在材料選擇頁籤時會自動切頁籤' (-not $e -and [Os99Win32]::TabClicks -contains '材料選擇' -and [Os99Win32]::Done -contains 'import') "$e / $([Os99Win32]::TabClicks)"

# 3. OS99 從看診一覽表點進病人時，edChart 為空白、病歷號在「患者基本資料」的 TDBEdit（且同區塊有 9 碼電話 TDBEdit）
[Os99Win32]::Reset([NullString]::Value, 0)
[Os99Win32]::TopWins['TfmOssysfrm'] = @([IntPtr]100)
[Os99Win32]::Children[100] = @(
    (New-Object Ctl -Property @{ Hwnd = [IntPtr]101; ClassName = 'TfmOsoprsht'; Text = '手術通知' }),
    (New-Object Ctl -Property @{ Hwnd = [IntPtr]102; ClassName = 'TfmOsopdfrm'; Text = '門診患者基本資料' })
)
[Os99Win32]::Children[101] = @(
    (New-Object Ctl -Property @{ Hwnd = [IntPtr]111; ClassName = 'TDBMemo'; Text = 'Rt COM'; Top = 10; Width = 400 }),
    (New-Object Ctl -Property @{ Hwnd = [IntPtr]112; ClassName = 'TDBMemo'; Text = 'T-plasty'; Top = 80; Width = 400 }),
    (New-Object Ctl -Property @{ Hwnd = [IntPtr]113; ClassName = 'TDBMemo'; Text = 'THT-1'; Top = 150; Width = 400 })
)
$gbPt = New-Object Ctl -Property @{ Hwnd = [IntPtr]120; ClassName = 'TGroupBox'; Text = '患者基本資料'; Left = 77; Top = 194; Width = 800; Height = 290 }
$edSearch = New-Object Ctl -Property @{ Hwnd = [IntPtr]121; ClassName = 'TEdit'; Text = ''; Left = 114; Top = 179; Width = 67; Height = 21 }
$dbeChart = New-Object Ctl -Property @{ Hwnd = [IntPtr]122; ClassName = 'TDBEdit'; Text = '654321'; Left = 191; Top = 216; Width = 104; Height = 20 }
$dbePhone = New-Object Ctl -Property @{ Hwnd = [IntPtr]123; ClassName = 'TDBEdit'; Text = '912345678'; Left = 407; Top = 273; Width = 102; Height = 22 }
[Os99Win32]::Children[102] = @($edSearch, $gbPt, $dbePhone, $dbeChart)
[Os99Win32]::Children[120] = @($dbePhone, $dbeChart)
$ctxChart = try { (Read-Os99Context).chart } catch { "ERR:$($_.Exception.Message)" }
Check 'OS99 從患者基本資料 TDBEdit 讀出病歷號且不誤讀電話' ($ctxChart -eq '654321') $ctxChart

# 4. 自動點選 OS99 左下角「自費材料 (sbNs51)」開啟 NS51
[Os99Win32]::Reset('654321', 0)
[Os99Win32]::TopWins['TfmOssysfrm'] = @([IntPtr]100)
[Os99Win32]::TopWins['TfmMainfrm'] = @()
[Os99Win32]::OnSpeedClickOpenNs51 = [IntPtr]1
$openedNs = if (Get-Command Open-Ns51Window -ErrorAction SilentlyContinue) { Open-Ns51Window -TimeoutSec 2 } else { [IntPtr]::Zero }
Check 'NS51 未開時可由 OS99 自動點選自費材料開啟' ($openedNs -eq [IntPtr]1 -and [Os99Win32]::SpeedClicks -contains '100:sbNs51') "$openedNs / $([Os99Win32]::SpeedClicks)"
[Os99Win32]::OnSpeedClickOpenNs51 = [IntPtr]::Zero

# 5. 手術同意書關閉瞬間，即使「同意書表單」短暫回到前景，也必須等簽名頁完成才算結束（不可直接跳第 3 張）
$hasGate = [bool](Get-Command Test-Form2StepDone -ErrorAction SilentlyContinue)
if ($hasGate) {
    [Os99Win32]::Fg = [IntPtr]50   # TfmOsargfrm 短暫在前景
    $st = New-Form2SignTracker
    # 同意書剛關掉（0.2 秒）、簽名頁還沒跳出來 -> 不可放行！
    $early = Test-Form2StepDone -Tracker $st -FormClosed $true -ConsentMenuForeground $true -SignStep ([pscustomobject]@{ State = 'none'; Message = '' }) -NoSignGraceMs 5000
    # 簽名頁跳出但還在載入 / 等簽名 -> 不可放行！
    $loading = Test-Form2StepDone -Tracker $st -FormClosed $true -ConsentMenuForeground $true -SignStep ([pscustomobject]@{ State = 'loading'; Message = '' }) -NoSignGraceMs 5000
    $manualWait = Test-Form2StepDone -Tracker $st -FormClosed $true -ConsentMenuForeground $true -SignStep ([pscustomobject]@{ State = 'manual_wait'; Message = '' }) -NoSignGraceMs 5000
    # 簽名完成 -> 立刻放行進入第 3 張（不必再手動切回同意書表單）！
    [Os99Win32]::Fg = [IntPtr]900
    $signed = Test-Form2StepDone -Tracker $st -FormClosed $true -ConsentMenuForeground $false -SignStep ([pscustomobject]@{ State = 'signed'; Message = 'done' }) -NoSignGraceMs 5000
    Check '手術同意書關閉瞬間不搶跑，簽名完成才進第 3 張' (-not $early -and -not $loading -and -not $manualWait -and $signed) "early=$early loading=$loading wait=$manualWait signed=$signed"
} else {
    Check '手術同意書關閉瞬間不搶跑，簽名完成才進第 3 張' $false '缺少 Test-Form2StepDone'
}

# 6. 副螢幕（Y 偏移較大、X 為負）開啟「2 手術同意書」時，相對座標仍能找到全部 6 個寬輸入框
[Os99Win32]::Reset([NullString]::Value, 0)
[Os99Win32]::TopWins['TfmMocptfrm'] = @([IntPtr]300)
[Os99Win32]::Children[300] = @((New-Object Ctl -Property @{ Hwnd = [IntPtr]301; ClassName = 'TfrmMoinsto1'; Left = -1150; Top = 280; Width = 900; Height = 700 }))
[Os99Win32]::WinTops[301] = 280
[Os99Win32]::Children[301] = @(0..5 | ForEach-Object {
    New-Object Ctl -Property @{ Hwnd = [IntPtr](310 + $_); ClassName = 'TEdit'; Left = -1000; Top = (280 + 258 + $_ * 25); Width = 560; Height = 22 }
})
$f2 = try { [void](Fill-Form2Consent -ZhDiagnosis '右側慢性中耳炎' -ZhProcedure '右側鼓室成形術' -Reason '治療'); '' } catch { $_.Exception.Message }
Check '副螢幕開啟手術同意書也能完整填入三欄' (-not $f2 -and [Os99Win32]::PastedText[310] -eq '右側慢性中耳炎' -and [Os99Win32]::PastedText[312] -eq '右側鼓室成形術' -and [Os99Win32]::PastedText[314] -eq '治療') $f2

# 7. 自費代碼合併一律以 NS51 院內代碼為主（例如 CSV 寫 ORTH-779、CM001 / H301-7 → 輸出院內代碼 ORTH779、H301-7，且兩種寫法都比對得到）
$tmpCsv = Join-Path $env:TEMP "tdh-test-sp-$PID.csv"
$tmpNs  = Join-Path $env:TEMP "tdh-test-ns-$PID.json"
try {
    $utf8Bom = New-Object System.Text.UTF8Encoding $true
    [IO.File]::WriteAllText($tmpCsv, "類別,院內收費代碼,品項名稱與規格,費用 (NT`$),備註與簡稱`r`n骨材,ORTH-779,1cc 原生骨生長因子,27000,簡稱: DBM`r`n黏膠,CM001 / H301-7,易德鎂組織黏膠劑,3600,`r`n", $utf8Bom)
    [IO.File]::WriteAllText($tmpNs, '{"syncedAt":"2026-12-29 18:00:00","count":2,"items":[{"code":"ORTH779","name":"原生骨生長因子","price":"27,000","unit":"CC"},{"code":"H301-7","name":"CM001 Flexifuze 組織黏膠","price":"3,600","unit":"EA"}]}', $utf8Bom)
    $cat = (Load-MergedSelfPayCatalog -CsvPath $tmpCsv -Ns51CachePath $tmpNs).items
    $m1 = (Match-SelfPayRemarkLocal -Remark 'ORTH-779 + CM001' -Catalog $cat).matched
    $m2 = (Match-SelfPayRemarkLocal -Remark 'ORTH779 + H301-7' -Catalog $cat).matched
    $codes1 = ($m1 | ForEach-Object { $_.code }) -join ','
    $codes2 = ($m2 | ForEach-Object { $_.code }) -join ','
    Check '自費比對一律輸出 NS51 院內代碼（ORTH779、H301-7）' ($codes1 -eq 'ORTH779,H301-7' -and $codes2 -eq 'ORTH779,H301-7') "m1=$codes1 / m2=$codes2"
} finally {
    Remove-Item $tmpCsv, $tmpNs -Force -ErrorAction SilentlyContinue
}

# 8. 院內同時存在 ENT-2-3 與 ENT-23（或 ENT-1-5 與 ENT-15）時，絕不可因去連字號相同而互蓋或誤配
$tmpCsv2 = Join-Path $env:TEMP "tdh-test-sp2-$PID.csv"
$tmpNs2  = Join-Path $env:TEMP "tdh-test-ns2-$PID.json"
try {
    $utf8Bom = New-Object System.Text.UTF8Encoding $true
    [IO.File]::WriteAllText($tmpCsv2, "類別,院內收費代碼,品項名稱與規格,費用 (NT`$),備註與簡稱`r`n敷料,ENT-2-3,波仕克仕止血敷料 PosiSep,5000,`r`n電漿刀,ENT-15,PlasmaBlade 電漿刀,18000,`r`n監測,ENT-1-5,神經監護刺激電極組,12000,`r`n", $utf8Bom)
    [IO.File]::WriteAllText($tmpNs2, '{"syncedAt":"2026-12-29 18:00:00","count":4,"items":[{"code":"ENT-2-3","name":"波仕克仕止血敷料","price":"5,000","unit":"EA"},{"code":"ENT-23","name":"Round Diamond Bur 4.0mm 鑽石鑽頭","price":"3,000","unit":"EA"},{"code":"ENT-1-5","name":"神經監護刺激電極組","price":"12,000","unit":"EA"},{"code":"ENT-15","name":"PlasmaBlade 電漿刀","price":"18,000","unit":"EA"}]}', $utf8Bom)
    $cat2 = (Load-MergedSelfPayCatalog -CsvPath $tmpCsv2 -Ns51CachePath $tmpNs2).items
    $allCodes2 = @($cat2 | ForEach-Object { $_.code })
    $rA = (Match-SelfPayRemarkLocal -Remark 'ENT-2-3 + ENT-1-5' -Catalog $cat2).matched | ForEach-Object { $_.code }
    $rB = (Match-SelfPayRemarkLocal -Remark 'ENT-23 + ENT-15' -Catalog $cat2).matched | ForEach-Object { $_.code }
    $rAmb = (Match-SelfPayRemarkLocal -Remark 'ENT23' -Catalog $cat2)
    Check 'ENT-2-3 與 ENT-23、ENT-1-5 與 ENT-15 各自獨立保留且精確比對' (
        ($allCodes2 -contains 'ENT-2-3') -and ($allCodes2 -contains 'ENT-23') -and
        ($allCodes2 -contains 'ENT-1-5') -and ($allCodes2 -contains 'ENT-15') -and
        (($rA -join ',') -eq 'ENT-2-3,ENT-1-5') -and
        (($rB -join ',') -eq 'ENT-23,ENT-15') -and
        ($rAmb.matched.Count -eq 0 -and $rAmb.unmatched.Count -eq 1)
    ) "all=$($allCodes2 -join ',') rA=$($rA -join ',') rB=$($rB -join ',') amb=$($rAmb.matched.Count)"
} finally {
    Remove-Item $tmpCsv2, $tmpNs2 -Force -ErrorAction SilentlyContinue
}

Complete-Test
