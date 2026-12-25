#Requires -Version 5.1
# 操作「住院醫囑系統」(MOCLIENT.EXE) 的入院記錄
# 每一段（主訴、現病史…）都是有名字的 GroupBox 裡的一個 RichEdit；文字用 Windows 訊息直接寫進那一格：
#   EM_SETSEL 選好範圍 → EM_REPLACESEL 取代，效果等於選取後貼上（會標記為已修改），不經剪貼簿、不受輸入法影響。
# 段落旁的按鈕（護理評估、近期檢驗結果…）是畫出來的，沒有視窗把手，要用滑鼠點。

Add-Type -AssemblyName System.Windows.Forms, UIAutomationClient, UIAutomationTypes
. (Join-Path $PSScriptRoot 'remote-ui.ps1')   # 樹狀清單、工具列位置；並把座標改成實體像素
if (-not ('MoW32' -as [type])) {
Add-Type @"
using System; using System.Text; using System.Runtime.InteropServices;
public class MoW32 {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [StructLayout(LayoutKind.Sequential)] public struct GUITHREADINFO { public int cbSize, flags; public IntPtr hwndActive, hwndFocus, hwndCapture, hwndMenuOwner, hwndMoveSize, hwndCaret; public RECT rcCaret; }
  [DllImport("user32.dll")] public static extern bool GetGUIThreadInfo(uint tid, ref GUITHREADINFO gi);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern int GetScrollPos(IntPtr h, int bar);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint x, uint y, int d, IntPtr e);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
  [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
  [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr h, uint flags);
  [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
  // 把視窗帶到最前面。網頁版的工作是從背景的伺服器啟動的，Windows 不讓它直接搶前景（SetForegroundWindow 會默默失敗），
  // 所以先把自己的輸入佇列接到目前前景視窗（通常是 Chrome）的執行緒上，借它的權限切過去，再接回來。
  public static bool Front(IntPtr h) {
    if (IsIconic(h)) ShowWindow(h, 9);   // SW_RESTORE
    IntPtr fg = GetForegroundWindow();
    if (fg == h) return true;
    uint pid; uint fgT = fg == IntPtr.Zero ? 0 : GetWindowThreadProcessId(fg, out pid);
    uint me = GetCurrentThreadId();
    bool att = fgT != 0 && fgT != me && AttachThreadInput(me, fgT, true);
    try { BringWindowToTop(h); SetForegroundWindow(h); }
    finally { if (att) AttachThreadInput(me, fgT, false); }
    return GetForegroundWindow() == h;
  }
  // 螢幕上這一點最上層是哪個頂層視窗（用來確認要點的地方沒被別的視窗蓋住）
  public static IntPtr RootAt(int x, int y) { var p = new POINT(); p.X = x; p.Y = y; IntPtr w = WindowFromPoint(p); return w == IntPtr.Zero ? w : GetAncestor(w, 2); }   // GA_ROOT
  public static IntPtr At(int x, int y) { var p = new POINT(); p.X = x; p.Y = y; return WindowFromPoint(p); }   // 這一點最上層的子視窗
  [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, IntPtr l);
  // 會讓系統讀資料庫的動作（切換表單、按鈕、勾選框、下拉選單）一律用 PostMessage 排進佇列：
  // 用 SendMessage 的話系統是在「處理別的程式同步送來的訊息」中讀資料庫，Windows 不允許這時對外連線，會卡住甚至當機
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, int m, IntPtr w, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, StringBuilder l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, string l);
  public static string Text(IntPtr h) {
    int n = (int)SendMessage(h, 0x0E, IntPtr.Zero, IntPtr.Zero);   // WM_GETTEXTLENGTH
    var sb = new StringBuilder(n + 16); SendMessage(h, 0x0D, (IntPtr)(n + 16), sb); return sb.ToString();
  }
  public static void Select(IntPtr h, int a, int b) { SendMessage(h, 0xB1, (IntPtr)a, (IntPtr)b); }   // EM_SETSEL
  public static void Replace(IntPtr h, string s) { SendMessage(h, 0xC2, (IntPtr)1, s); }             // EM_REPLACESEL（可復原）
  public static IntPtr Focus(IntPtr top) { uint pid; uint tid = GetWindowThreadProcessId(top, out pid); var gi = new GUITHREADINFO(); gi.cbSize = Marshal.SizeOf(gi); GetGUIThreadInfo(tid, ref gi); return gi.hwndFocus; }
  public static RECT Rect(IntPtr h) { RECT r; GetWindowRect(h, out r); return r; }
}
"@
}
$script:MoAE = [System.Windows.Automation.AutomationElement]

# 入院記錄的段落：系統上的 GroupBox 名稱開頭 → 內部代號（順序＝系統裡的順序）
$script:AdmSectionDefs = [ordered]@{
    CC    = '主訴'
    PI    = '現病史'
    PH    = '過去病史'
    DH    = '用藥記錄'
    PSH   = '個人歷史'
    FH    = '家族歷史'
    ROS   = '器官系統複查'
    PE    = '(1) 一般身體診查'
    NRS   = '(2) 營養風險篩選'
    LAB   = '檢查／檢驗報告'
    DX    = '疾病診斷'
    PLAN  = '住院診療計劃'
}

function Get-MoDescendants($El) {
    $walker = [System.Windows.Automation.TreeWalker]::RawViewWalker
    $list = New-Object System.Collections.ArrayList; $stack = New-Object System.Collections.Stack; $stack.Push($El)
    while ($stack.Count) { $cur = $stack.Pop(); $ch = $walker.GetFirstChild($cur); while ($ch) { [void]$list.Add($ch); $stack.Push($ch); $ch = $walker.GetNextSibling($ch) } }
    $list
}

# 讀某個住院醫囑系統視窗目前的病人（病人基本資料第一列：病歷號、姓名）
function Get-MoPatient($Win) {
    $gb = Get-MoDescendants $Win | Where-Object { $_.Current.ClassName -eq 'TGroupBox' -and $_.Current.Name -eq '病人基本資料' } | Select-Object -First 1
    if (-not $gb) { return @{ Chart = ''; Name = '' } }
    $eds = @(); $wk = [System.Windows.Automation.TreeWalker]::RawViewWalker; $c = $wk.GetFirstChild($gb)
    while ($c) { if ($c.Current.ClassName -eq 'TDBEdit') { $r = $c.Current.BoundingRectangle; $eds += [pscustomobject]@{ T = [int]$r.Y; L = [int]$r.X; V = $c.Current.Name } }; $c = $wk.GetNextSibling($c) }
    $row = @($eds | Sort-Object T, L | Select-Object -First 2)
    @{ Chart = $(if ($row.Count -gt 0) { $row[0].V } else { '' }); Name = $(if ($row.Count -gt 1) { $row[1].V } else { '' }) }
}
# 列出所有開在「入院記錄」的住院醫囑系統視窗（一個病人一個視窗，可能同時開好幾個）
function Get-MoAdmissionWindows {
    $list = @()
    foreach ($p in @(Get-Process -Name moclient -ErrorAction SilentlyContinue)) {
        $cond = New-Object System.Windows.Automation.PropertyCondition($MoAE::ProcessIdProperty, $p.Id)
        foreach ($w in $MoAE::RootElement.FindAll('Children', $cond)) {
            if ($w.Current.Name -notlike '*入院記錄*') { continue }
            $pt = Get-MoPatient $w
            $list += [pscustomobject]@{ H = [int64]$w.Current.NativeWindowHandle; Pid = $p.Id; Chart = $pt.Chart; Name = $pt.Name; Label = ('{0} {1}' -f $pt.Chart, $pt.Name).Trim() }
        }
    }
    $list
}
# 連到入院記錄視窗。有指定 $Hwnd 就用那個，並確認病歷號沒變（避免貼錯病人）
function Connect-MoAdmission([int64]$Hwnd = 0, [string]$Chart = '') {
    $procs = @(Get-Process -Name moclient -ErrorAction SilentlyContinue)
    if (-not $procs) { throw '找不到「住院醫囑系統」(MOCLIENT.EXE)。' }
    $script:MoTop = $null
    foreach ($p in $procs) {
        $cond = New-Object System.Windows.Automation.PropertyCondition($MoAE::ProcessIdProperty, $p.Id)
        foreach ($w in $MoAE::RootElement.FindAll('Children', $cond)) {
            if ($w.Current.Name -notlike '*入院記錄*') { continue }
            if ($Hwnd -and [int64]$w.Current.NativeWindowHandle -ne $Hwnd) { continue }
            if (-not $MoTop) { $script:MoTop = $w; $script:MoPidCond = $cond }
        }
    }
    if (-not $MoTop) { throw $(if ($Hwnd) { '選的病人入院記錄視窗已經關掉或換畫面了，請重新整理病人清單。' } else { '住院醫囑系統沒有開在「入院記錄」畫面。' }) }
    if ($Chart) {
        $now = (Get-MoPatient $MoTop).Chart
        if ($now -and $now -ne $Chart) { throw "這個視窗現在的病人（病歷號 $now）跟選的不一樣，已停止，避免貼錯病人。" }
    }
    $script:MoTopH = [IntPtr]$MoTop.Current.NativeWindowHandle
    # 主視窗是多文件介面，裡面同時開著好幾張表單（出院病摘也有「主訴」），只在入院記錄表單（TfmMoadmnot）裡找
    $cn = New-Object System.Windows.Automation.PropertyCondition($MoAE::ClassNameProperty, 'TfmMoadmnot')
    $script:MoForm = $MoTop.FindFirst('Descendants', $cn)
    if (-not $MoForm) { throw '住院醫囑系統裡找不到「入院記錄」表單。' }
    # 找每一段的 GroupBox 和裡面的 RichEdit
    $script:AdmSec = [ordered]@{}
    $all = Get-MoDescendants $MoForm
    foreach ($e in $all) {
        $c = $e.Current
        if ($c.ClassName -ne 'TGroupBox') { continue }
        foreach ($k in $AdmSectionDefs.Keys) {
            if ($AdmSec.Contains($k) -or -not $c.Name.StartsWith($AdmSectionDefs[$k])) { continue }
            $w = [System.Windows.Automation.TreeWalker]::RawViewWalker
            $ch = $w.GetFirstChild($e); $edit = $null
            while ($ch) { if ($ch.Current.ClassName -eq 'TRichEdit') { $edit = $ch; break }; $ch = $w.GetNextSibling($ch) }
            if ($edit -or $k -eq 'FH') { $AdmSec[$k] = @{ Box = [IntPtr]$c.NativeWindowHandle; Edit = $(if ($edit) { [IntPtr]$edit.Current.NativeWindowHandle } else { [IntPtr]::Zero }) } }
        }
    }
    # 家族史不貼東西（只在最後放游標），有時那段沒有文字框，缺了也照常進行
    $missing = @($AdmSectionDefs.Keys | Where-Object { $_ -ne 'FH' -and -not $AdmSec.Contains($_) })
    if ($missing.Count) { throw ('入院記錄找不到這些段落：' + (($missing | ForEach-Object { $AdmSectionDefs[$_] }) -join '、')) }
}

function Set-MoFront {
    for ($i = 0; $i -lt 3; $i++) { if ([MoW32]::Front($MoTopH)) { break }; Start-Sleep -Milliseconds 300 }
    Start-Sleep -Milliseconds 200
    $script:MoFrontOk = [MoW32]::GetForegroundWindow() -eq $MoTopH   # 不從管線回傳：其他函式直接呼叫 Set-MoFront，回傳值會混進它們的結果
}
# 把主視窗內某張表單切到最上層（WM_MDIACTIVATE 用 PostMessage 排進佇列），等它真的變成作用中的表單；回傳是否成功
function Set-MoMdiActive([IntPtr]$Form, [int]$TimeoutMs = 8000) {
    $client = [MoW32]::GetAncestor($Form, 1)   # GA_PARENT = MDIClient
    if ([MoW32]::SendMessage($client, 0x229, [IntPtr]::Zero, [IntPtr]::Zero) -eq $Form) { return $true }   # WM_MDIGETACTIVE 只是查詢，不會讀資料
    [void][MoW32]::PostMessage($client, 0x222, $Form, [IntPtr]::Zero)
    for ($t = 0; $t -lt $TimeoutMs; $t += 200) {
        Start-Sleep -Milliseconds 200
        if ([MoW32]::SendMessage($client, 0x229, [IntPtr]::Zero, [IntPtr]::Zero) -eq $Form) { Start-Sleep -Milliseconds 300; return $true }
    }
    $false
}
function Invoke-MoClick([int]$X, [int]$Y) {
    [MoW32]::SetCursorPos($X, $Y) | Out-Null; Start-Sleep -Milliseconds 60
    [MoW32]::mouse_event(2,0,0,0,[IntPtr]::Zero); [MoW32]::mouse_event(4,0,0,0,[IntPtr]::Zero); Start-Sleep -Milliseconds 80
}
function Send-MoKeys([string]$K) { [System.Windows.Forms.SendKeys]::SendWait($K) }

# 這套系統的 RichEdit 是舊式 ANSI 版：內部位置以 Big5 位元組計、換行算 2，自己算位置很容易偏。
# 所以不算位置，只用三種動作（都等於「選取後貼上」，會標記為已修改）：
#   全選後取代 / 移到最前面插入 / 移到最後面插入。要改中間某處，就在這裡算好整段新文字再全選取代。
function Get-AdmRaw([string]$Key) { [MoW32]::Text($AdmSec[$Key].Edit) }                       # 原樣（\r\n）
function Get-AdmText([string]$Key) { (Get-AdmRaw $Key) -replace "`r`n", "`r" -replace "`n", "`r" }   # 給人看／算長度用
# 等某段文字連續 $StableMs 毫秒沒變動（最多等 $MaxMs），回傳原樣文字
function Wait-AdmStable([string]$Key, [int]$StableMs = 1500, [int]$MaxMs = 8000) {
    $last = Get-AdmRaw $Key; $same = 0
    for ($t = 0; $t -lt $MaxMs -and $same -lt $StableMs; $t += 250) {
        Start-Sleep -Milliseconds 250
        $now = Get-AdmRaw $Key
        if ($now -ceq $last) { $same += 250 } else { $same = 0; $last = $now }
    }
    $last
}
# 某段目前內容是否等於預期（忽略換行寫法與結尾空行）
function Test-AdmSame([string]$Key, [string]$Want) {
    (Get-AdmText $Key).TrimEnd("`r") -ceq ($Want -replace "`r`n", "`r" -replace "`n", "`r").TrimEnd("`r")
}
function ConvertTo-AdmText([string]$S) { ($S -replace "`r`n", "`n" -replace "`r", "`n").TrimEnd("`n") -replace "`n", "`r`n" }
# 某段是不是已經有一模一樣的內容（一行一行比，忽略行首尾空白、空行和 Big5 打不出來的字）：重貼時用來略過
function Test-AdmHas([string]$Key, [string]$New) {
    $norm = { param($t) $b5 = [Text.Encoding]::GetEncoding(950); @($b5.GetString($b5.GetBytes([string]$t)) -split "[`r`n]+" | ForEach-Object { ($_ -replace '\s+', ' ').Trim() } | Where-Object { $_ }) }
    $want = @(& $norm $New); $have = @(& $norm (Get-AdmRaw $Key))
    if (-not $want.Count) { return $false }
    ("`n" + ($have -join "`n") + "`n").Contains("`n" + ($want -join "`n") + "`n")
}
function Set-AdmAll([string]$Key, [string]$New, [switch]$Raw) {
    $h = $AdmSec[$Key].Edit
    [MoW32]::Select($h, 0, -1)
    [MoW32]::Replace($h, $(if ($Raw) { $New } else { ConvertTo-AdmText $New }))
}
function Add-AdmStart([string]$Key, [string]$New) {
    $h = $AdmSec[$Key].Edit
    [MoW32]::Select($h, 0, 0)
    [MoW32]::Replace($h, (ConvertTo-AdmText $New) + "`r`n")
}
function Add-AdmEnd([string]$Key, [string]$New, [switch]$NewLine) {
    $h = $AdmSec[$Key].Edit
    $s = ConvertTo-AdmText $New
    if ($NewLine -and (Get-AdmRaw $Key).Length -gt 0) { $s = "`r`n" + $s }
    [MoW32]::Select($h, [int]::MaxValue, [int]::MaxValue)   # 超過長度會停在最後
    [MoW32]::Replace($h, $s)
}
# 把文字裡前 $Count 個「[ ]xxx」打勾成「[v]xxx」（跟點中間空白一樣）；$Count = 0 表示全部。回傳打勾幾個
function Set-AdmCheck([string]$Key, [string]$After, [int]$Count = 0) {
    $sb = New-Object System.Text.StringBuilder (Get-AdmRaw $Key)
    $find = "[ ]$After"; $n = 0; $from = 0
    while ($Count -eq 0 -or $n -lt $Count) {
        $i = $sb.ToString().IndexOf($find, $from)
        if ($i -lt 0) { break }
        $sb[$i + 1] = 'v'; $n++; $from = $i + $find.Length
    }
    if ($n -gt 0) { Set-AdmAll $Key $sb.ToString() -Raw }
    $n
}
# 捲到最上面，點主訴的文字框讓它取得焦點
function Enter-AdmTop {
    # 把入院記錄表單切到主視窗內最上層（WM_MDIACTIVATE），避免被同一視窗裡的其他表單蓋住
    $fh = [IntPtr]$MoForm.Current.NativeWindowHandle
    [void](Set-MoMdiActive $fh)
    $sb = [System.Windows.Automation.TreeWalker]::RawViewWalker.GetParent($MoAE::FromHandle($AdmSec.CC.Box))
    [MoW32]::SendMessage([IntPtr]$sb.Current.NativeWindowHandle, 0x115, [IntPtr]6, [IntPtr]::Zero) | Out-Null   # WM_VSCROLL, SB_TOP
    Start-Sleep -Milliseconds 400
    Set-MoFront; $front = $MoFrontOk
    $r = [MoW32]::Rect($AdmSec.CC.Edit)
    $x = $r.R - 30; $y = $r.B - 12
    # 點之前先確認那一點最上面真的是住院醫囑系統，不然會點到蓋在上面的視窗（例如童童醫師助手的懸浮視窗）
    $hit = [MoW32]::RootAt($x, $y)
    if ($hit -eq $MoTopH -and [MoW32]::At($x, $y) -ne $AdmSec.CC.Edit) {
        throw '無法點進主訴欄位：主訴欄位被住院醫囑系統內的其他表單蓋住。請切換至「入院記錄」表單後再試一次。'
    }
    if ($hit -ne $MoTopH) {
        $who = if ($hit -ne [IntPtr]::Zero) { try { $MoAE::FromHandle($hit).Current.Name } catch { '' } } else { '' }
        $why = if (-not $front) { '住院醫囑系統叫不到最前面' } else { '主訴欄位被別的視窗蓋住' }
        throw "無法點進主訴欄位：$why$(if ($who) { "（最上面是「$who」）" })。請把蓋住的視窗移開或縮小，讓入院記錄的主訴欄位露出來再試一次。"
    }
    Invoke-MoClick $x $y; Start-Sleep -Milliseconds 300
    if ([MoW32]::Focus($MoTopH) -ne $AdmSec.CC.Edit) { throw '無法點進主訴欄位：點了之後游標沒有停在主訴（可能跳出了別的視窗），請檢查住院醫囑系統畫面後再試一次。' }
    $true
}
# 讓某一段的 RichEdit 取得焦點（從目前位置按 Tab 往下走，捲動框會自己捲到那一段）
function Enter-AdmSection([string]$Key) {
    $target = $AdmSec[$Key].Edit
    if ([MoW32]::Focus($MoTopH) -eq $target) { return $true }
    for ($i = 0; $i -lt 16; $i++) {
        Send-MoKeys '{TAB}'; Start-Sleep -Milliseconds 250
        $f = [MoW32]::Focus($MoTopH)
        if ($f -eq $target) { return $true }
        if ($f -ne [IntPtr]::Zero -and -not (@($AdmSec.Values | ForEach-Object { $_.Edit }) -contains $f)) { return $false }   # 跳到別的地方（例如彈出視窗）
    }
    $false
}
function Get-AdmBoxRect([string]$Key) { [MoW32]::Rect($AdmSec[$Key].Box) }

# ── 段落標題列上的按鈕（TSpeedButton：畫出來的，拿不到焦點、沒有快捷鍵，只能點）──
# 位置取自程式內的表單設計（dfm2txt）或實測，單位是 100% 縮放下的像素，相對於該段 GroupBox 左上角。
# 舊程式不支援 DPI，Windows 放大時整個視窗等比例放大，所以用「GroupBox 實際寬度 ÷ 設計寬度」換算。
$script:AdmButtons = @{
    NurseVitals = @{ Key = 'PE';  DesignW = 665; X = 315;   Y = 8; Popup = '生命徵象' }       # 護理評估（執行時被程式移到標題文字後面，實測）
    DifTub      = @{ Key = 'PE';  DesignW = 665; X = 511;   Y = 8; Popup = '困難插管' }       # 困難插管評估（sbDifTub：Left 280, Width 89；整排同樣右移 186.5）
    LabResults  = @{ Key = 'LAB'; DesignW = 669; X = 384.5; Y = 9; Popup = '重要檢驗資料' }   # 近期檢驗結果（sbLabRpt：Left 313, Width 143）
    Reports     = @{ Key = 'LAB'; DesignW = 669; X = 536.5; Y = 9; Popup = '檢查報告' }       # 近期檢查報告（sbExmRpt：Left 465, Width 143）
    FamilyTree  = @{ Key = 'FH';  DesignW = 669; X = 224.5; Y = 9; Popup = '' }              # 家族樹（sbFamilyTree：Left 192, Width 65, Top 0, Height 18）
}
function Get-MoScrollBox { [IntPtr]([System.Windows.Automation.TreeWalker]::RawViewWalker.GetParent($MoAE::FromHandle($AdmSec.CC.Box)).Current.NativeWindowHandle) }
# 把某一段捲到捲動框最上面（標題列和按鈕都看得到）
function Show-AdmBox([string]$Key) {
    $sbh = Get-MoScrollBox
    for ($i = 0; $i -lt 3; $i++) {
        $d = (Get-AdmBoxRect $Key).T - [MoW32]::Rect($sbh).T - 2
        if ([math]::Abs($d) -le 2) { break }
        $pos = [math]::Max(0, [MoW32]::GetScrollPos($sbh, 1) + $d)
        [MoW32]::SendMessage($sbh, 0x115, [IntPtr](4 -bor ([int]$pos -shl 16)), [IntPtr]::Zero) | Out-Null   # SB_THUMBPOSITION
        [MoW32]::SendMessage($sbh, 0x115, [IntPtr]8, [IntPtr]::Zero) | Out-Null                              # SB_ENDSCROLL
        Start-Sleep -Milliseconds 250
    }
}
# 點段落按鈕，等它的視窗出現；跳出別的視窗就關掉。回傳彈出視窗或 $null
function Invoke-AdmButton([string]$Name) {
    $b = $AdmButtons[$Name]
    Show-AdmBox $b.Key
    Set-MoFront
    $r = Get-AdmBoxRect $b.Key
    $scale = ($r.R - $r.L) / $b.DesignW
    Invoke-MoClick ([int]($r.L + $b.X * $scale)) ([int]($r.T + $b.Y * $scale))
    if (-not $b.Popup) { return $true }
    $p = Wait-MoPopup $b.Popup 5
    if (-not $p) {
        foreach ($o in @(Get-MoPopups)) { [void][MoW32]::Front($o.H); Start-Sleep -Milliseconds 150; Send-MoKeys '{ESC}'; Start-Sleep -Milliseconds 300 }
    }
    $p
}
function Wait-MoPopup([string]$Title, [int]$Seconds = 6) {
    for ($i = 0; $i -lt $Seconds * 4; $i++) {
        $p = @(Get-MoPopups) | Where-Object { $_.Title -eq $Title } | Select-Object -First 1
        if ($p) { return $p }
        Start-Sleep -Milliseconds 250
    }
    $null
}
function Test-MoPopupOpen($Pop) { [bool](@(Get-MoPopups) | Where-Object { $_.H -eq $Pop.H }) }
# 對彈出視窗按鍵（先把它帶到最前面）
function Send-MoPopupKeys($Pop, [string]$Keys) {
    [void][MoW32]::Front($Pop.H); Start-Sleep -Milliseconds 200
    Send-MoKeys $Keys; Start-Sleep -Milliseconds 300
}
# 按彈出視窗裡有名字的按鈕（TButton、TBitBtn、TCheckBox 這類真的視窗）：
#   預設用 PostMessage BM_CLICK 直接按，不靠滑鼠位置、焦點、Tab 順序，也不會等對方處理完（避免卡住）；
#   -Mouse 改用滑鼠點按鈕中央（位置向系統查，不是寫死），給 BM_CLICK 沒反應時備援
function Invoke-MoPopupButton($Pop, [string]$Name, [switch]$Mouse) {
    $b = Get-MoDescendants $Pop.El | Where-Object { $_.Current.ClassName -match 'Button|CheckBox' -and $_.Current.Name -eq $Name } | Select-Object -First 1
    if (-not $b) { return $false }
    if (-not $Mouse) { return [MoW32]::PostMessage([IntPtr]$b.Current.NativeWindowHandle, 0xF5, [IntPtr]::Zero, [IntPtr]::Zero) }   # BM_CLICK
    $r = $b.Current.BoundingRectangle
    [void][MoW32]::Front($Pop.H); Start-Sleep -Milliseconds 150
    Invoke-MoClick ([int]($r.X + $r.Width / 2)) ([int]($r.Y + $r.Height / 2)); $true
}
# 按按鈕並等視窗關掉：BM_CLICK → 沒關就滑鼠點 →（有給 $Keys）再用鍵盤。回傳視窗是否已關
function Close-MoPopupBy($Pop, [string]$Name, [string]$Keys = '', [int]$WaitMs = 4000) {
    $wait = { for ($t = 0; $t -lt $WaitMs -and (Test-MoPopupOpen $Pop); $t += 250) { Start-Sleep -Milliseconds 250 }; -not (Test-MoPopupOpen $Pop) }
    if ((Invoke-MoPopupButton $Pop $Name) -and (& $wait)) { return $true }
    if ((Test-MoPopupOpen $Pop) -and (Invoke-MoPopupButton $Pop $Name -Mouse) -and (& $wait)) { return $true }
    if ($Keys -and (Test-MoPopupOpen $Pop)) { Send-MoPopupKeys $Pop $Keys; return (& $wait) }
    -not (Test-MoPopupOpen $Pop)
}
# 「重要檢驗資料」「檢查報告」左邊的時間範圍樹：向樹狀清單查「兩個月內」那一列的位置後雙擊（雙擊才會載入）
function Open-MoTreeRange($Pop, [string]$Text) {
    $tree = Get-MoDescendants $Pop.El | Where-Object { $_.Current.ClassName -match 'Tree' } | Select-Object -First 1
    if (-not $tree) { return $false }
    $item = [RemoteUi]::TreeItems([IntPtr]$tree.Current.NativeWindowHandle) | Where-Object { $_.Text -eq $Text } | Select-Object -First 1
    if (-not $item) { return $false }
    [void][MoW32]::Front($Pop.H); Start-Sleep -Milliseconds 200
    [MoW32]::SetCursorPos($item.X, $item.Y) | Out-Null; Start-Sleep -Milliseconds 60
    1..2 | ForEach-Object { [MoW32]::mouse_event(2,0,0,0,[IntPtr]::Zero); [MoW32]::mouse_event(4,0,0,0,[IntPtr]::Zero); Start-Sleep -Milliseconds 60 }
    $true
}
# 關掉系統跳出的訊息框（例如 RichEdit line insertion error），回傳訊息內容
function Close-MoMessages {
    $msgs = @()
    foreach ($p in @(Get-MoPopups | Where-Object { $_.Cls -eq '#32770' })) {
        $els = @(Get-MoDescendants $p.El)
        $msgs += (($els | Where-Object { $_.Current.ClassName -eq 'Static' } | ForEach-Object { $_.Current.Name }) -join ' ')
        # 直接按訊息框的確定（OK／是）；找不到按鈕或沒關才按 Enter
        $ok = $els | Where-Object { $_.Current.ClassName -eq 'Button' -and $_.Current.Name -match '^(確定|OK|是|Yes)' } | Select-Object -First 1
        if ($ok) { [void][MoW32]::PostMessage([IntPtr]$ok.Current.NativeWindowHandle, 0xF5, [IntPtr]::Zero, [IntPtr]::Zero); for ($t = 0; $t -lt 8 -and (Test-MoPopupOpen $p); $t++) { Start-Sleep -Milliseconds 150 } }
        if (Test-MoPopupOpen $p) { [void][MoW32]::Front($p.H); Start-Sleep -Milliseconds 150; Send-MoKeys '{ENTER}' }
        Start-Sleep -Milliseconds 400
    }
    ($msgs | Where-Object { $_ }) -join ' / '
}

# 住院醫囑系統跳出的視窗（不是主視窗的頂層視窗）
function Get-MoPopups {
    foreach ($w in $MoAE::RootElement.FindAll('Children', $MoPidCond)) {
        $c = $w.Current
        if ([IntPtr]$c.NativeWindowHandle -ne $MoTopH -and -not $c.IsOffscreen -and $c.BoundingRectangle.Width -gt 0) {
            [pscustomobject]@{ El = $w; H = [IntPtr]$c.NativeWindowHandle; Title = $c.Name; Cls = $c.ClassName }
        }
    }
}
