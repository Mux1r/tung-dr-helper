#Requires -Version 5.1
<#
  童童醫師助手（網頁版）：本機伺服器
  只聽 127.0.0.1，網址帶一次性的通關碼；網頁（web\index.html）在 Chrome／Edge 的 App 視窗裡打開。
  操作出勤系統、住院醫囑系統的工作跟桌面版一樣交給 tasks\*.ps1（另一個 PowerShell 跑），進度從 run.log 讀給網頁。
  網頁關掉（約 25 秒沒有心跳）而且沒有工作在跑，伺服器就自己結束、清掉暫存資料夾。
    powershell -STA -ExecutionPolicy Bypass -File web\server.ps1 [-NoBrowser]
#>
param([switch]$NoBrowser, [switch]$TrayOnly)   # NoBrowser：測試用；TrayOnly：開機自啟僅常駐狀態欄不開視窗
$ErrorActionPreference = 'Stop'
$Dir = Split-Path -Parent $PSScriptRoot
Add-Type -AssemblyName System.Windows.Forms, System.Drawing   # 剪貼簿、訊息框、系統匣圖示

# 單一實體保護：若已在狀態欄常駐，直接喚醒已開的伺服器開啟視窗，不重複啟動
$ActiveFile = Join-Path $env:TEMP '童童醫師助手-active.json'
$TrayMutexCreated = $false
$TrayMutex = New-Object System.Threading.Mutex($true, 'Local\TungDrHelper_Tray_v1', [ref]$TrayMutexCreated)
if (-not $TrayMutexCreated) {
    $TrayMutex.Dispose()
    if (-not $TrayOnly -and (Test-Path $ActiveFile)) {
        try {
            $act = Get-Content $ActiveFile -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($act.port -and $act.token) {
                $null = Invoke-RestMethod -Uri "http://127.0.0.1:$($act.port)/api/show" -Method Post -Headers @{ 'X-Token' = [string]$act.token } -Body '{}' -ContentType 'application/json' -TimeoutSec 3
            }
        } catch {}
    }
    return
}
# 把童童醫師助手的主視窗叫到最前面（從懸浮視窗回來時）。伺服器在背景，Windows 不讓它直接搶前景，借目前前景視窗的輸入佇列切過去
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing @'
using System; using System.Runtime.InteropServices;
public static class AppFront {
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern IntPtr FindWindow(string c, string t);
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
  [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] static extern int GetSystemMetrics(int nIndex);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern IntPtr LoadImage(IntPtr hInst, string name, uint type, int cx, int cy, uint fuLoad);
  [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr hIcon);
  [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h, System.Text.StringBuilder s, int n);
  static IntPtr _hBig = IntPtr.Zero, _hSmall = IntPtr.Zero;
  public static bool ApplyIcon(string title, string icoPath) {
    IntPtr h = FindWindow("Chrome_WidgetWin_1", title);
    if (h == IntPtr.Zero || string.IsNullOrEmpty(icoPath)) return false;
    int bigSz = GetSystemMetrics(11); if (bigSz <= 0) bigSz = 32;
    int smlSz = GetSystemMetrics(49); if (smlSz <= 0) smlSz = 16;
    if (_hBig == IntPtr.Zero) _hBig = LoadImage(IntPtr.Zero, icoPath, 1, bigSz, bigSz, 0x0010);
    if (_hSmall == IntPtr.Zero) _hSmall = LoadImage(IntPtr.Zero, icoPath, 1, smlSz, smlSz, 0x0010);
    bool changed = false;
    if (_hBig != IntPtr.Zero && SendMessage(h, 0x007F, (IntPtr)1, IntPtr.Zero) != _hBig) {
      SendMessage(h, 0x0080, (IntPtr)1, _hBig); changed = true;
    }
    if (_hSmall != IntPtr.Zero && SendMessage(h, 0x007F, (IntPtr)0, IntPtr.Zero) != _hSmall) {
      SendMessage(h, 0x0080, (IntPtr)0, _hSmall); changed = true;
    }
    return changed;
  }
  public static bool FrontByTitleContains(string needle) {
    IntPtr target = IntPtr.Zero;
    EnumWindows((h, l) => {
      if (!IsWindowVisible(h)) return true;
      var cls = new System.Text.StringBuilder(64); GetClassName(h, cls, 64);
      if (cls.ToString() != "Chrome_WidgetWin_1") return true;
      var sb = new System.Text.StringBuilder(256); GetWindowText(h, sb, 256);
      if (sb.ToString().Contains(needle)) { target = h; return false; }
      return true;
    }, IntPtr.Zero);
    if (target == IntPtr.Zero) return false;
    if (IsIconic(target)) ShowWindow(target, 9);
    IntPtr fg = GetForegroundWindow(); uint pid; uint fgT = fg == IntPtr.Zero ? 0 : GetWindowThreadProcessId(fg, out pid), me = GetCurrentThreadId();
    bool att = fgT != 0 && fgT != me && AttachThreadInput(me, fgT, true);
    try { BringWindowToTop(target); SetForegroundWindow(target); } finally { if (att) AttachThreadInput(me, fgT, false); }
    return GetForegroundWindow() == target;
  }
  public static bool Front(string title) {
    IntPtr h = FindWindow("Chrome_WidgetWin_1", title);
    if (h == IntPtr.Zero) return false;
    if (IsIconic(h)) ShowWindow(h, 9);
    IntPtr fg = GetForegroundWindow(); uint pid; uint fgT = fg == IntPtr.Zero ? 0 : GetWindowThreadProcessId(fg, out pid), me = GetCurrentThreadId();
    bool att = fgT != 0 && fgT != me && AttachThreadInput(me, fgT, true);
    try { BringWindowToTop(h); SetForegroundWindow(h); } finally { if (att) AttachThreadInput(me, fgT, false); }
    return GetForegroundWindow() == h;
  }
  // 懸浮視窗（Chrome 子母畫面）改大小：Chrome 常沿用上次的大小，不照網頁要求的。
  // 找童童醫師助手那個 Chrome（pid）底下、永遠在最上層的可見視窗，就是懸浮視窗（標題跟主視窗一樣，不能用標題分）
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
  delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
  [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
  [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hh, uint f);
  [StructLayout(LayoutKind.Sequential)] struct MONINFO { public int cb; public RECT mon, work; public uint flags; }
  [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr h, uint f);
  [DllImport("user32.dll")] static extern bool GetMonitorInfo(IntPtr m, ref MONINFO i);
  // 直接設成 w×h（實際像素，含外框）：重複呼叫結果一樣（以前用「差多少補多少」，量到舊大小會補兩次，視窗縮到不見）。
  // 右下角對齊原本的位置，但一定留在螢幕工作區內
  public static string Resize(uint chromePid, int w, int h) {
    string res = "notfound";
    if (w < 200) w = 200; if (h < 100) h = 100;
    IntPtr target = FindWindow("Chrome_WidgetWin_1", "Synaphis Desktop（進度）");
    if (target == IntPtr.Zero) target = FindWindow("Chrome_WidgetWin_1", "童童醫師助手（進度）");
    if (target == IntPtr.Zero) {
      EnumWindows((hw, l) => {
        uint pid; GetWindowThreadProcessId(hw, out pid);
        if (pid != chromePid || !IsWindowVisible(hw)) return true;
        var c = new System.Text.StringBuilder(64); GetClassName(hw, c, 64); if (c.ToString() != "Chrome_WidgetWin_1") return true;
        if ((GetWindowLong(hw, -20) & 0x8) == 0) return true;
        target = hw; return false;
      }, IntPtr.Zero);
    }
    if (target != IntPtr.Zero) {
      RECT r; GetWindowRect(target, out r);
      var mi = new MONINFO(); mi.cb = Marshal.SizeOf(mi); GetMonitorInfo(MonitorFromWindow(target, 2), ref mi);
      int right = Math.Min(Math.Max(r.R, mi.work.L + w), mi.work.R), bottom = Math.Min(Math.Max(r.B, mi.work.T + h), mi.work.B);
      if (r.R - r.L < 50 || r.B - r.T < 50) { right = mi.work.R - 16; bottom = mi.work.B - 16; }
      SetWindowPos(target, IntPtr.Zero, right - w, bottom - h, w, h, 0x0014);
      res = w + "x" + h + " @" + (right - w) + "," + (bottom - h);
    }
    return res;
  }
}
// 執行中按 Esc 暫停：全域鍵盤攔截（只在有工作在跑時攔 Esc，其他鍵都不擋），只認實體鍵盤按的 Esc，不認程式送的（貼上時程式自己也會送 Esc 關視窗）
public static class EscWatch {
  public static volatile string ControlFile = null;   // 有值 = 有工作在跑，按 Esc 就把它寫成 pause
  public static string LogFile = null;   // 記下偵測到的 Esc（查「按了沒反應」用）
  static void Note(string s) { try { if (LogFile != null) System.IO.File.AppendAllText(LogFile, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  Esc：" + s + Environment.NewLine); } catch { } }
  delegate IntPtr HookProc(int code, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int id, HookProc f, IntPtr mod, uint tid);
  [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int code, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern int GetMessage(out MSG m, IntPtr h, uint a, uint b);
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] static extern IntPtr GetModuleHandle(string n);
  [StructLayout(LayoutKind.Sequential)] struct MSG { public IntPtr h; public uint m; public IntPtr w, l; public uint t; public int x, y; }
  static HookProc proc; static IntPtr hook;
  public static void Start() {
    if (proc != null) return;
    proc = OnKey;
    var th = new System.Threading.Thread(() => { hook = SetWindowsHookEx(13, proc, GetModuleHandle(null), 0); MSG m; while (GetMessage(out m, IntPtr.Zero, 0, 0) > 0) { } });
    th.IsBackground = true; th.Start();
  }
  static IntPtr OnKey(int code, IntPtr w, IntPtr l) {
    try {
      if (code >= 0 && (int)w == 0x100) {   // WM_KEYDOWN
        int vk = Marshal.ReadInt32(l), flags = Marshal.ReadInt32(l, 8);
        string f = string.IsNullOrEmpty(ControlFile) ? null : ControlFile;   // PowerShell 指定 $null 會變成空字串
        if (vk == 0x1B && (flags & 0x10) == 0) Note(f == null ? "沒有工作在跑，不處理" : "暫停（控制檔原本是 " + System.IO.File.ReadAllText(f).Trim() + "）");
        if (vk == 0x1B && (flags & 0x10) == 0 && f != null) {   // VK_ESCAPE，不是 LLKHF_INJECTED
          if (System.IO.File.ReadAllText(f).Trim() == "run") System.IO.File.WriteAllText(f, "pause");
          return (IntPtr)1;   // 這個 Esc 不傳給住院醫囑系統（不然會關掉正在處理的視窗）
        }
      }
    } catch { }
    return CallNextHookEx(hook, code, w, l);
  }
}
// PMENU 下方空白處自動貼附「更換使用者」按鈕（純視窗追蹤，不修改/注入 pmenu.exe，Z-order 緊貼於 pmenu 之上）
public class PmenuBtnForm : System.Windows.Forms.Form {
  [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
  delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern IntPtr FindWindow(string c, string t);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr p, EnumProc f, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
  [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
  [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hh, uint f);
  [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);

  const uint GW_HWNDPREV = 3;
  const uint SWP_NOZORDER = 0x0004;
  const uint SWP_NOACTIVATE = 0x0010;
  const uint SWP_SHOWWINDOW = 0x0040;
  const int SW_HIDE = 0;

  public Action OnRestartClick;
  bool _hover, _pressed, _busy, _shown;
  int _busyUntil;
  int _lastX, _lastY, _lastW, _lastH;
  System.Windows.Forms.ToolTip _tip;
  System.Drawing.Image _avatar;

  public PmenuBtnForm() {
    FormBorderStyle = System.Windows.Forms.FormBorderStyle.None;
    ShowInTaskbar = false;
    StartPosition = System.Windows.Forms.FormStartPosition.Manual;
    BackColor = System.Drawing.Color.FromArgb(240, 240, 240);
    Cursor = System.Windows.Forms.Cursors.Hand;
    DoubleBuffered = true;
    SetStyle(System.Windows.Forms.ControlStyles.AllPaintingInWmPaint | System.Windows.Forms.ControlStyles.UserPaint | System.Windows.Forms.ControlStyles.OptimizedDoubleBuffer, true);
    _tip = new System.Windows.Forms.ToolTip();
    _tip.SetToolTip(this, "重開 PMENU（更換使用者）— Synaphis Desktop");
    CreateHandle();
  }

  public void LoadAvatar(string path) {
    try {
      if (string.IsNullOrEmpty(path) || !System.IO.File.Exists(path)) return;
      byte[] bytes = System.IO.File.ReadAllBytes(path);
      using (var ms = new System.IO.MemoryStream(bytes))
      using (var tmp = System.Drawing.Image.FromStream(ms)) {
        if (_avatar != null) { _avatar.Dispose(); _avatar = null; }
        _avatar = new System.Drawing.Bitmap(tmp);
      }
      Invalidate();
    } catch { }
  }

  protected override void Dispose(bool disposing) {
    if (disposing) {
      if (_avatar != null) { _avatar.Dispose(); _avatar = null; }
      if (_tip != null) { _tip.Dispose(); _tip = null; }
    }
    base.Dispose(disposing);
  }

  protected override bool ShowWithoutActivation { get { return true; } }
  protected override System.Windows.Forms.CreateParams CreateParams {
    get {
      var cp = base.CreateParams;
      cp.ExStyle |= 0x08000000 | 0x00000080; // WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW
      return cp;
    }
  }

  protected override void OnMouseEnter(EventArgs e) { _hover = true; Invalidate(); base.OnMouseEnter(e); }
  protected override void OnMouseLeave(EventArgs e) { _hover = false; _pressed = false; Invalidate(); base.OnMouseLeave(e); }
  protected override void OnMouseDown(System.Windows.Forms.MouseEventArgs e) {
    if (e.Button == System.Windows.Forms.MouseButtons.Left && !_busy) { _pressed = true; Invalidate(); }
    base.OnMouseDown(e);
  }
  protected override void OnMouseUp(System.Windows.Forms.MouseEventArgs e) {
    bool fire = _pressed && e.Button == System.Windows.Forms.MouseButtons.Left && !_busy && ClientRectangle.Contains(e.Location);
    _pressed = false;
    if (fire) {
      _busy = true;
      _busyUntil = Environment.TickCount + 3500;
      Invalidate();
      if (OnRestartClick != null) { try { OnRestartClick(); } catch { } }
    } else {
      Invalidate();
    }
    base.OnMouseUp(e);
  }

  static System.Drawing.Drawing2D.GraphicsPath RoundRect(System.Drawing.Rectangle r, int rad) {
    var p = new System.Drawing.Drawing2D.GraphicsPath();
    int d = rad * 2;
    p.AddArc(r.X, r.Y, d, d, 180, 90);
    p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
    p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
    p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
    p.CloseFigure();
    return p;
  }

  protected override void OnPaint(System.Windows.Forms.PaintEventArgs e) {
    var g = e.Graphics;
    g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
    g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
    g.Clear(System.Drawing.Color.FromArgb(240, 240, 240));

    var rect = new System.Drawing.Rectangle(1, 1, Width - 3, Height - 3);
    System.Drawing.Color bg = _busy
      ? System.Drawing.Color.FromArgb(100, 116, 139)
      : (_pressed ? System.Drawing.Color.FromArgb(18, 94, 84)
        : (_hover ? System.Drawing.Color.FromArgb(23, 115, 103)
          : System.Drawing.Color.FromArgb(30, 136, 122)));
    System.Drawing.Color bd = _busy
      ? System.Drawing.Color.FromArgb(71, 85, 105)
      : System.Drawing.Color.FromArgb(15, 92, 82);

    using (var path = RoundRect(rect, 7))
    using (var br = new System.Drawing.SolidBrush(bg))
    using (var pen = new System.Drawing.Pen(bd, 1f)) {
      g.FillPath(br, path);
      g.DrawPath(pen, path);
    }

    string label = _busy ? "重開中…" : "更換使用者";
    using (var font = new System.Drawing.Font("Microsoft JhengHei UI", 11.5f, System.Drawing.FontStyle.Bold))
    using (var tbr = new System.Drawing.SolidBrush(System.Drawing.Color.White)) {
      var tsz = g.MeasureString(label, font);
      float cy = Height / 2f;
      if (_avatar != null) {
        float avSz = Math.Min(38f, Height - 10f);
        float gap = 5f;
        float totalW = avSz + gap + tsz.Width;
        float sx = (Width - totalW) / 2f - 1f;
        g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
        g.PixelOffsetMode = System.Drawing.Drawing2D.PixelOffsetMode.HighQuality;
        g.DrawImage(_avatar, sx, cy - avSz / 2f, avSz, avSz);
        g.DrawString(label, font, tbr, sx + avSz + gap, (Height - tsz.Height) / 2f + 0.5f);
      } else {
        using (var ipen = new System.Drawing.Pen(System.Drawing.Color.White, 2.2f)) {
          ipen.StartCap = System.Drawing.Drawing2D.LineCap.Round;
          ipen.EndCap = System.Drawing.Drawing2D.LineCap.Round;
          float iconSz = 16f, gap = 7f;
          float totalW = iconSz + gap + tsz.Width;
          float sx = (Width - totalW) / 2f;
          g.DrawArc(ipen, sx, cy - iconSz / 2f, iconSz, iconSz, -50, 290);
          float ax = sx + iconSz - 2.5f, ay = cy - iconSz / 2f + 3.2f;
          g.DrawLine(ipen, ax - 4.2f, ay - 0.5f, ax + 0.5f, ay + 0.5f);
          g.DrawLine(ipen, ax + 0.5f, ay + 0.5f, ax - 0.5f, ay - 4.2f);
          g.DrawString(label, font, tbr, sx + iconSz + gap, (Height - tsz.Height) / 2f + 0.5f);
        }
      }
    }
  }

  bool TryGetSlot(IntPtr pmenu, out int bx, out int by, out int bw, out int bh) {
    bx = by = bw = bh = 0;
    RECT pr;
    if (!GetWindowRect(pmenu, out pr)) return false;
    int pw = pr.R - pr.L, ph = pr.B - pr.T;
    if (pw < 500 || ph < 300) return false;

    int rightBound = pr.R - 182;
    int leftBound = -1;
    int barTop = pr.B - 63;
    int barBot = pr.B - 2;

    EnumChildWindows(pmenu, (ch, l) => {
      if (!IsWindowVisible(ch)) return true;
      var cls = new System.Text.StringBuilder(32);
      GetClassName(ch, cls, 32);
      if (cls.ToString() != "TPanel") return true;
      RECT r;
      if (!GetWindowRect(ch, out r)) return true;
      int w = r.R - r.L, h = r.B - r.T;
      if (r.T >= pr.B - 80 && r.B >= pr.B - 12 && h >= 48 && h <= 70) {
        if (r.R >= pr.R - 10 && w >= 120 && w <= 260) {
          rightBound = r.L;
          barTop = r.T;
          barBot = r.B;
        }
      }
      return true;
    }, IntPtr.Zero);

    EnumChildWindows(pmenu, (ch, l) => {
      if (!IsWindowVisible(ch)) return true;
      var cls = new System.Text.StringBuilder(32);
      GetClassName(ch, cls, 32);
      if (cls.ToString() != "TPanel") return true;
      RECT r;
      if (!GetWindowRect(ch, out r)) return true;
      int w = r.R - r.L, h = r.B - r.T;
      if (r.T >= pr.B - 80 && r.B >= pr.B - 12 && h >= 48 && h <= 70) {
        if (r.R <= rightBound - 20 && w >= 55 && w <= 95 && r.R > leftBound) {
          leftBound = r.R;
        }
      }
      return true;
    }, IntPtr.Zero);

    if (leftBound < 0) leftBound = pr.L + 575;
    int slotL = leftBound + 6;
    int slotR = rightBound - 6;
    int slotW = slotR - slotL;
    if (slotW < 115) return false;

    bw = Math.Min(184, slotW);
    bh = Math.Min(52, Math.Max(40, (barBot - barTop) - 8));
    bx = slotL + (slotW - bw) / 2;
    by = barTop + ((barBot - barTop) - bh) / 2;
    return true;
  }

  public void HideOverlay() {
    if (_shown) {
      ShowWindow(Handle, SW_HIDE);
      _shown = false;
      _hover = false; _pressed = false;
    }
  }

  public void Sync(bool enabled) {
    if (_busy && unchecked(Environment.TickCount - _busyUntil) > 0) {
      _busy = false;
      Invalidate();
    }
    if (!enabled) { HideOverlay(); return; }
    IntPtr pmenu = FindWindow("TfmUcPmenu", null);
    if (pmenu == IntPtr.Zero || !IsWindowVisible(pmenu) || IsIconic(pmenu)) {
      HideOverlay();
      return;
    }
    int bx, by, bw, bh;
    if (!TryGetSlot(pmenu, out bx, out by, out bw, out bh)) {
      HideOverlay();
      return;
    }
    IntPtr prev = GetWindow(pmenu, GW_HWNDPREV);
    bool moved = (!_shown || bx != _lastX || by != _lastY || bw != _lastW || bh != _lastH);
    if (prev == Handle) {
      if (moved) {
        SetWindowPos(Handle, IntPtr.Zero, bx, by, bw, bh, SWP_NOACTIVATE | SWP_NOZORDER | SWP_SHOWWINDOW);
        _lastX = bx; _lastY = by; _lastW = bw; _lastH = bh; _shown = true;
      }
    } else {
      SetWindowPos(Handle, prev, bx, by, bw, bh, SWP_NOACTIVATE | SWP_SHOWWINDOW);
      _lastX = bx; _lastY = by; _lastW = bw; _lastH = bh; _shown = true;
    }
  }
}
'@
. (Join-Path $Dir 'lib\app-log.ps1')
. (Join-Path $Dir 'lib\shift-rules.ps1')
. (Join-Path $Dir 'lib\admission-import.ps1')
. (Join-Path $Dir 'lib\default-files.ps1')
. (Join-Path $Dir 'lib\genlab.ps1')
. (Join-Path $Dir 'lib\mo00-assign.ps1')
. (Join-Path $Dir 'lib\cdp-entry.ps1')
$Utf8 = New-Object Text.UTF8Encoding $false
$AppVersion = ([regex]"AppVersion = '([\d.]+)'").Match([IO.File]::ReadAllText((Join-Path $Dir '童童醫師助手.ps1'))).Groups[1].Value

# ── 開機自動啟動（HKCU Run，免管理員權限，靜默常駐於狀態欄） ──
$BootRegPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$BootRegName = 'TungDrHelper'
function Get-BootAutoStart {
    try {
        $v = (Get-ItemProperty -Path $BootRegPath -Name $BootRegName -ErrorAction SilentlyContinue).$BootRegName
        return [bool](-not [string]::IsNullOrWhiteSpace([string]$v))
    } catch { return $false }
}
function Set-BootAutoStart([bool]$Enable, [switch]$AutoInit) {
    $flag = Join-Path (Join-Path $Dir 'update') 'boot-disabled.txt'
    if ($Enable) {
        $vbs = Join-Path $Dir 'tray-launch.vbs'
        $cmd = "wscript.exe `"$vbs`" -TrayOnly"
        Set-ItemProperty -Path $BootRegPath -Name $BootRegName -Value $cmd
        if (-not $AutoInit) { Remove-Item $flag -Force -ErrorAction SilentlyContinue }
    } else {
        Remove-ItemProperty -Path $BootRegPath -Name $BootRegName -ErrorAction SilentlyContinue
        if (-not $AutoInit) {
            try {
                New-Item -ItemType Directory -Force (Split-Path $flag) | Out-Null
                Set-Content $flag (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') -Encoding UTF8
            } catch { Write-ServerLog "記不住「關閉開機自動啟動」，下次開啟可能又會打開：$($_.Exception.Message)" }
        }
    }
    return (Get-BootAutoStart)
}

# ── 多人共用：程式資料夾不留個人資料（跟桌面版同一套：暫存資料夾、關閉時刪掉） ──
$WorkDir = Join-Path $env:TEMP "童童醫師助手-$PID"
Get-ChildItem $env:TEMP -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(童童醫師助手|住醫小幫手|出勤小幫手)-\d+$' } | ForEach-Object {   # 上次沒正常關閉留下的
    $id = 0; if ([int]::TryParse(($_.Name -replace '^.+-', ''), [ref]$id) -and (Get-Process -Id $id -ErrorAction SilentlyContinue)) { return }
    Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
}
New-Item -ItemType Directory -Force $WorkDir | Out-Null
$RunLog = Join-Path $WorkDir 'run.log'
$ControlFile = Join-Path $WorkDir 'control.txt'
$Schedule = @{}; $ScheduleMonth = $null; $ScheduleEmp = ''
$Settings = [ordered]@{ KindIndex = 0; KindPrefix = '1:'; Reason = '值班'; EmpNo = ''; DayStart = '1730'; DayEnd = '2400'; NextStart = '0000'; NextEnd = '0800' }
$KindChoices = @('1:領錢', '2:積時數', '3:補時數', '4:積時數-特定On Call', '6:領錢(達文西)', '7:加班費-特定On Call', '8:加班費', 'A:特定積時數-夜間支援社保')
$AdmFieldNames = [ordered]@{ CC = '主訴'; PI = '現病史'; PH = '過去病史'; PSH = '個人歷史'; ROS = 'ROS'; PE = 'PE'; LAB = '檢查／檢驗報告'; DX = '疾病診斷'; PLAN = '住院診療計畫' }
$UpdDir = Join-Path $Dir 'update'
$Repo = 'Mux1r/tung-dr-helper'; $Branch = 'main'
$AdmResultFile = Join-Path $WorkDir 'adm-result.txt'   # 院內 AI 的結果（collect.ps1 -GenLab 寫，匯入後刪掉）
$BackgroundTasks = '收集病人資料', '院內 AI 產生'         # 只讀資料、大多在等伺服器回應：不攔截 Esc，按停止就直接結束程式

# ── 背景工作：一次一個，進度寫在 run.log，控制寫進 control.txt（同桌面版） ──
$Task = $null
function Start-Task([string]$Name, [string]$Script, [string]$ArgLine) {
    if ($Task -and -not $Task.Proc.HasExited) { throw "「$($Task.Name)」還在執行，請等它結束或先停止。" }
    [IO.File]::WriteAllText($RunLog, ''); [IO.File]::WriteAllText($ControlFile, 'run')
    $opt = [ordered]@{}; foreach ($k in $Settings.Keys) { $opt[$k] = $Settings[$k] }
    if ($Script -like '*overtime.ps1') { $opt.EmpNo = Get-OtEmpNo }   # 員編沒有另外設定就用登入 PMENU 的人
    $b64 = [Convert]::ToBase64String($Utf8.GetBytes((ConvertTo-Json -Compress ([pscustomobject]$opt))))
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $psi.Arguments = "-NoProfile -STA -ExecutionPolicy Bypass -File `"$(Join-Path $Dir $Script)`" $ArgLine -WorkDir `"$WorkDir`" -SettingsB64 $b64"
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $script:Task = @{ Name = $Name; Proc = [System.Diagnostics.Process]::Start($psi) }
    [EscWatch]::ControlFile = if ($Name -in $BackgroundTasks) { $null } else { $ControlFile }
}
# 停止背景的收集／院內 AI：程式可能正卡在等回應，不會來看控制檔，所以直接結束它並補上狀態
function Stop-BackgroundTask {
    try { if (-not $Task.Proc.HasExited) { $Task.Proc.Kill(); $null = $Task.Proc.WaitForExit(3000) } } catch {}
    [IO.File]::AppendAllText($RunLog, "`r`nSTATE`tstopped`r`n", $Utf8)
}
function Test-TaskRunning { $r = $Task -and -not $Task.Proc.HasExited; if (-not $r) { [EscWatch]::ControlFile = $null }; $r }
# 從 run.log 第 Pos 個位元組起讀新的完整行；順便把班表存進記憶體（匯出用）
function Read-TaskLines([long]$Pos) {
    $lines = @(); $new = $Pos
    if (Test-Path $RunLog) {
        $fs = [IO.File]::Open($RunLog, 'Open', 'Read', 'ReadWrite')
        try {
            if ($fs.Length -gt $Pos) {
                $fs.Position = $Pos; $buf = New-Object byte[] ($fs.Length - $Pos); $null = $fs.Read($buf, 0, $buf.Length)
                $text = $Utf8.GetString($buf); $cut = $text.LastIndexOf("`n")
                if ($cut -ge 0) {
                    $new = $Pos + $Utf8.GetByteCount($text.Substring(0, $cut + 1))
                    foreach ($l in $text.Substring(0, $cut).Split("`n")) {
                        $l = $l.TrimEnd("`r"); if (-not $l) { continue }
                        $p = $l.Split("`t", 2); $lines += , @($p[0], $(if ($p.Count -gt 1) { $p[1] } else { '' }))
                        if ($p[0] -eq 'SCHEDULE') { Set-ScheduleFromJson $p[1] }
                    }
                }
            }
        } finally { $fs.Dispose() }
    }
    @{ Lines = $lines; Pos = $new }
}
function Set-ScheduleFromJson([string]$Json) {
    $o = ConvertFrom-Json -InputObject $Json
    $script:Schedule = @{}
    foreach ($r in @($o.Rows | ForEach-Object { $_ })) { $Schedule[$r.D] = $r.C }
    $script:ScheduleMonth = [DateTime]::new([int]$o.Year, [int]$o.Month, 1)
}
function Get-ScheduleRows {
    if (-not $ScheduleMonth) { return @() }
    $y = $ScheduleMonth.Year; $m = $ScheduleMonth.Month
    @(for ($d = 1; $d -le [DateTime]::DaysInMonth($y, $m); $d++) {
        $dt = [DateTime]::new($y, $m, $d); $code = $Schedule[(Format-IsoDate $dt)]
        [ordered]@{ date = (Format-Roc $dt); wd = (Get-WeekdayText $dt); weekend = ($dt.DayOfWeek -in 'Saturday', 'Sunday')
                    code = $code; oncall = (Test-OncallNight $dt $Schedule); text = (Get-ShiftText $code) }
    })
}

# ── 入院記錄：讀住院醫囑系統目前的病人（UI Automation 掃視窗，放在另一個工作裡跑，同桌面版） ──
function Get-AdmPatients {
    $job = Start-Job -ArgumentList (Join-Path $Dir 'lib\moclient.ps1') -ScriptBlock {
        param($Lib); . $Lib
        @(Get-MoAdmissionWindows | ForEach-Object { [pscustomobject]@{ H = [long]$_.H; Chart = $_.Chart; Name = $_.Name; Label = $_.Label } })
    }
    # shortcut: 等的時候伺服器不回應其他請求（最多 30 秒）；量大再改成非同步
    $null = Wait-Job $job -Timeout 30
    $r = if ($job.State -eq 'Completed') { @(Receive-Job $job) } else { @() }
    Remove-Job $job -Force -ErrorAction SilentlyContinue
    @($r | Where-Object { $_ })
}
# 預設內容 defaults\<欄位名稱><Suffix>.txt；Suffix '-18歲以下' 是 PI 年齡未滿 18 歲時用的版本（目前只有個人歷史）
function Get-AdmDefaults([string]$Suffix = '') {
    $d = [ordered]@{}
    foreach ($k in $AdmFieldNames.Keys) {
        $f = Get-DefaultFile $Dir "$($AdmFieldNames[$k])$Suffix.txt"
        $d[$k] = if (Test-Path $f) { ([IO.File]::ReadAllText($f, $Utf8) -replace "`r?`n", "`n").TrimEnd("`n") } else { '' }
    }
    $d
}

# ── 設定（只在記憶體，關閉後恢復預設；同桌面版） ──
function ConvertTo-Hhmm([string]$V) {
    $v = $V.Trim() -replace '[:：]', ''
    if ($v -match '^\d{3}$') { $v = '0' + $v }
    if ($v -notmatch '^\d{4}$') { return $null }
    $h = [int]$v.Substring(0, 2); $m = [int]$v.Substring(2, 2)
    if ($m -gt 59 -or $h -gt 24 -or ($h -eq 24 -and $m -ne 0)) { return $null }
    $v
}
function Set-SettingsFrom($B) {
    $t = [ordered]@{}
    foreach ($k in 'DayStart', 'DayEnd', 'NextStart', 'NextEnd') { $v = ConvertTo-Hhmm ([string]$B.$k); if (-not $v) { throw "時間格式不對：$($B.$k)" }; $t[$k] = $v }
    $reason = ([string]$B.Reason).Trim(); if (-not $reason) { throw '加班理由不能空白' }
    $ki = [int]$B.KindIndex; if ($ki -lt 0 -or $ki -ge $KindChoices.Count) { throw '加班類別不對' }
    foreach ($k in $t.Keys) { $Settings[$k] = $t[$k] }
    $Settings.KindIndex = $ki; $Settings.KindPrefix = $KindChoices[$ki].Split(':')[0] + ':'; $Settings.Reason = $reason
    if ($null -ne $B.EmpNo) {
        $emp = ([string]$B.EmpNo).Trim()
        if ($emp -and $emp -notmatch '^\d+$') { throw '員工編號必須為數字' }
        $Settings.EmpNo = $emp
    }
}

# ── 關於與更新（呼叫 update.ps1，同桌面版） ──
# 查排程要 1～2 秒，查過就記著；開關自動更新後再重查
$AutoUpdOn = $null
function Get-AutoUpdOn {
    if ($null -eq $script:AutoUpdOn) { $script:AutoUpdOn = [bool](Get-ScheduledTask -TaskName 'tung-helper-AutoUpdate' -ErrorAction SilentlyContinue) }
    $script:AutoUpdOn
}
function Get-VersionInfo {
    $curVer = try { ([regex]"AppVersion = '([\d.]+)'").Match([IO.File]::ReadAllText((Join-Path $Dir '童童醫師助手.ps1'))).Groups[1].Value } catch { $AppVersion }
    if (-not $curVer) { $curVer = $AppVersion }
    $v = @(Get-Content (Join-Path $UpdDir 'version.txt') -Encoding UTF8 -ErrorAction SilentlyContinue)
    $sha = if ($v) { "$($v[0])".Trim() } else { '' }
    # 若為 git clone 儲存庫，以 .git/HEAD 為準，避免未寫入 version.txt 時誤判有更新
    $repoRoot = Split-Path -Parent $Dir
    $gitHeadFile = Join-Path $repoRoot '.git\HEAD'
    if (Test-Path $gitHeadFile) {
        try {
            $h = [IO.File]::ReadAllText($gitHeadFile).Trim()
            if ($h -like 'ref:*') {
                $refRel = $h.Substring(4).Trim() -replace '/', '\'
                $refFile = Join-Path $repoRoot ".git\$refRel"
                if (Test-Path $refFile) {
                    $gitSha = [IO.File]::ReadAllText($refFile).Trim()
                    if ($gitSha -match '^[0-9a-f]{40}$') { $sha = $gitSha }
                }
            } elseif ($h -match '^[0-9a-f]{40}$') {
                $sha = $h
            }
        } catch {}
    }
    $log = Join-Path $UpdDir 'update.log'
    [ordered]@{
        app = $curVer; sha = $sha; label = "v$curVer"
        canRollback = (Test-Path (Join-Path $UpdDir 'backup')) -and (Test-Path (Join-Path $UpdDir 'backup-version.txt'))
        auto = (Get-AutoUpdOn)
        log = $(if (Test-Path $log) { (Get-Content $log -Encoding UTF8 -Tail 30) -join "`n" } else { '' })
    }
}
function Invoke-Update([string]$Flag, [int]$MaxSec = 300) {
    $p = Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -NonInteractive -File `"$(Join-Path $Dir 'update.ps1')`" $Flag" -WindowStyle Hidden -PassThru
    $null = $p.WaitForExit($MaxSec * 1000)
}
# 預設自動開啟「背景自動更新」（除非使用者手動關閉過，會在 app\update\auto-disabled.txt 留記號）
$AutoUpdDisabledFile = Join-Path $UpdDir 'auto-disabled.txt'
if (-not (Test-Path $AutoUpdDisabledFile)) {
    try {
        $ut = Get-ScheduledTask -TaskName 'tung-helper-AutoUpdate' -ErrorAction SilentlyContinue
        if (-not $ut -or ($ut.Actions.Arguments -notlike '*\app\update-launch.vbs*')) {
            Invoke-Update '-Install' 15
        } else { $AutoUpdOn = $true }
    } catch { Write-ServerLog "開啟背景自動更新失敗：$($_.Exception.Message)" }
}
# 預設自動開啟「開機自動啟動並常駐狀態欄」（除非使用者手動關閉過，會在 app\update\boot-disabled.txt 留記號）
$BootDisabledFile = Join-Path $UpdDir 'boot-disabled.txt'
if (-not $NoBrowser -and -not (Test-Path $BootDisabledFile)) {
    try { [void](Set-BootAutoStart $true -AutoInit) } catch { Write-ServerLog "設定開機自動啟動失敗：$($_.Exception.Message)" }
}
$CheckUpdate = {   # 也丟到背景工作跑（開啟時檢查），所以參數都從外面傳進來
    param($Repo, $Branch, $local)
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    try {
        $c = Invoke-RestMethod "https://api.github.com/repos/$Repo/commits/$Branch" -TimeoutSec 15
        $list = @()
        if ($local -and $local -ne $c.sha) {
            try { $list = @((Invoke-RestMethod "https://api.github.com/repos/$Repo/compare/$local...$($c.sha)" -TimeoutSec 15).commits | ForEach-Object { "$("$($_.commit.author.date)".Substring(0, 10))　$(($_.commit.message -split "`n")[0])" }) } catch {}
        }
        if (-not $list) { $list = @("$("$($c.commit.author.date)".Substring(0, 10))　$(($c.commit.message -split "`n")[0])") }
        [ordered]@{ ok = $true; latest = ($c.sha -eq $local); list = $list }
    } catch { [ordered]@{ ok = $false; err = $_.Exception.Message } }
}
function Get-UpdateCheck { & $CheckUpdate $Repo $Branch (Get-VersionInfo).sha }
# 開啟時在背景查一次，網頁用 /api/update/peek 來拿結果（GitHub 慢也不會卡住其他請求）
$UpdPeek = $null; $UpdJob = try { Start-Job -ScriptBlock $CheckUpdate -ArgumentList $Repo, $Branch, (Get-VersionInfo).sha } catch { $null }
function Get-UpdatePeek {
    if ($script:UpdJob) {
        if ($script:UpdJob.State -eq 'Running' -or $script:UpdJob.State -eq 'NotStarted') { return [ordered]@{ pending = $true } }
        $r = @(Receive-Job $script:UpdJob -ErrorAction SilentlyContinue)[0]; Remove-Job $script:UpdJob -Force -ErrorAction SilentlyContinue; $script:UpdJob = $null
        $script:UpdPeek = if ($r) { [ordered]@{ ok = [bool]$r.ok; latest = [bool]$r.latest; list = @($r.list); err = "$($r.err)" } } else { [ordered]@{ ok = $false; err = '背景檢查沒有結果' } }
    }
    if ($script:UpdPeek) { $script:UpdPeek } else { [ordered]@{ ok = $false; err = '沒有檢查' } }
}

# ── HTTP ──
function Send($Ctx, [int]$Code, $Body, [string]$Type = 'application/json; charset=utf-8') {
    $r = $Ctx.Response
    $bytes = if ($Body -is [byte[]]) { $Body } elseif ($Type -like 'application/json*') { $Utf8.GetBytes((ConvertTo-Json -InputObject $Body -Depth 8 -Compress)) } else { $Utf8.GetBytes([string]$Body) }
    if ($null -eq $bytes) { $bytes = [byte[]]@() }   # 空字串轉出來的空陣列會被 PowerShell 攤成 $null
    $r.StatusCode = $Code; $r.ContentType = $Type
    $r.Headers['Cache-Control'] = 'no-store'; $r.Headers['X-Content-Type-Options'] = 'nosniff'
    $r.ContentLength64 = $bytes.Length; $r.OutputStream.Write($bytes, 0, $bytes.Length); $r.OutputStream.Close()
}
function Read-Body($Ctx) {
    $sr = New-Object IO.StreamReader($Ctx.Request.InputStream, $Utf8)
    $t = $sr.ReadToEnd(); $sr.Dispose()
    if ($t) { ConvertFrom-Json $t } else { [pscustomobject]@{} }
}
function Get-QueryParam($Ctx, [string]$Key) {
    # .NET Framework HttpListenerRequest.QueryString 在繁中 Windows 會以 Big5 解碼 %XX，導致中文關鍵字變亂碼；
    # 直接從 RawUrl 以 UTF-8 解碼確保中英文查詢參數皆正確。
    $raw = [string]$Ctx.Request.RawUrl
    $qIdx = $raw.IndexOf('?')
    if ($qIdx -lt 0) { return '' }
    foreach ($pair in ($raw.Substring($qIdx + 1) -split '&')) {
        if (-not $pair) { continue }
        $eq = $pair.IndexOf('=')
        $k = if ($eq -ge 0) { $pair.Substring(0, $eq) } else { $pair }
        try { $k = [Uri]::UnescapeDataString(($k -replace '\+', ' ')) } catch {}
        if ($k -ceq $Key) {
            $v = if ($eq -ge 0) { $pair.Substring($eq + 1) } else { '' }
            try { return [Uri]::UnescapeDataString(($v -replace '\+', ' ')) } catch { return $v }
        }
    }
    return ''
}
function Test-CdpExtensionInstalled {
    $extPath = (Join-Path $Dir 'extension').TrimEnd('\').ToLowerInvariant()
    $prefs = @(
        (Join-Path $Dir 'data\chrome-cdp\Default\Preferences'),
        (Join-Path $Dir 'data\chrome-cdp\Default\Secure Preferences')
    )
    foreach ($pf in $prefs) {
        if (-not (Test-Path $pf)) { continue }
        try {
            $raw = [IO.File]::ReadAllText($pf, [Text.Encoding]::UTF8)
            if ($raw.ToLowerInvariant().Contains($extPath.Replace('\', '\\')) -or $raw.ToLowerInvariant().Contains($extPath)) {
                return $true
            }
        } catch {}
    }
    return $false
}

function Open-Thing([string]$What) {
    switch ($What) {   # 只開這幾個固定的東西，網頁不能叫伺服器開任意網址或程式
        'mail'     { Start-Process 'https://ms3.sltung.com.tw/' }   # 登入 CDP 收驗證碼
        'extension' {   # 一般 Chrome 開啟安裝教學
            $chrome = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
                        "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
            if (-not $chrome) { throw '找不到 Chrome' }
            $guide = ([Uri](Join-Path $Dir 'extension\install.html')).AbsoluteUri
            Start-Process $chrome "`"$guide`""
        }
        { $_ -in 'cdp', 'cdp-profile' } {   # 作業專用的獨立 Chrome（已裝擴充功能）開職涯作業系統；沿用 PMENU 本次登入的 apiSID 免帳密，見 lib\cdp-entry.ps1
            $chrome = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
                        "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
            if (-not $chrome) { throw '找不到 Chrome' }
            $prof = Join-Path $Dir 'data\chrome-cdp'
            if (-not (Test-Path $prof)) { New-Item -ItemType Directory -Force $prof | Out-Null }
            Start-Process $chrome "--user-data-dir=`"$prof`" --no-first-run --no-default-browser-check `"$(Get-CdpEntryUrl)`""
        }
        'extension-folder' {   # 打開檔案總管並直接選取 extension 資料夾，方便使用者拖曳進 chrome://extensions 安裝
            $extDir = Join-Path $Dir 'extension'
            Start-Process explorer.exe "/select,`"$extDir`""
        }
        'chrome-ext-tab' {   # 由 install.html 按鈕觸發：此時該 Chrome 已在最前景，直接送 Ctrl+T → chrome://extensions → Enter，並預先複製擴充資料夾路徑
            $extDir = Join-Path $Dir 'extension'
            [System.Windows.Forms.Clipboard]::SetText('chrome://extensions')
            Start-Sleep -Milliseconds 60
            [System.Windows.Forms.SendKeys]::SendWait('^t')
            Start-Sleep -Milliseconds 250
            [System.Windows.Forms.SendKeys]::SendWait('^v')
            Start-Sleep -Milliseconds 150
            [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
            Start-Sleep -Milliseconds 300
            [System.Windows.Forms.Clipboard]::SetText($extDir)
        }
        'extension-profile' {   # 醫院用：獨立 Chrome 設定檔開啟安裝頁（由網頁上按鈕再觸發開 chrome://extensions）
            $chrome = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
                        "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
            if (-not $chrome) { throw '找不到 Chrome' }
            $prof = Join-Path $Dir 'data\chrome-cdp'
            if (-not (Test-Path $prof)) { New-Item -ItemType Directory -Force $prof | Out-Null }
            $extDir = Join-Path $Dir 'extension'
            $guide = "http://127.0.0.1:$Port/install.html?t=$Token&ext=$([Uri]::EscapeDataString($extDir))"
            Start-Process $chrome "--user-data-dir=`"$prof`" --no-first-run --no-default-browser-check `"$guide`""
        }
        'github'   { Start-Process "https://github.com/$Repo" }
        'folder'   { Start-Process explorer.exe (Split-Path $Dir) }   # 外層（使用者看到的那層）
        default    { throw "不認得：$What" }
    }
}



$script:RosterById = $null
# 失敗就丟出原因（在背景工作裡執行，由 Get-CurrentUser 寫進紀錄檔）
function Sync-EipRoster([string]$OutPath) {
    try {
        $ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36'
        $url = 'https://eip.sltung.com.tw/EIP/pmenu.php?gofunc=TEMS0001'
        $sess = New-Object Microsoft.PowerShell.Commands.WebRequestSession
        for ($i = 0; $i -lt 6; $i++) {
            $r = Invoke-WebRequest -Uri $url -UserAgent $ua -WebSession $sess -UseBasicParsing -TimeoutSec 6
            if ($r.Content -match "HTTP-EQUIV=['`"]?REFRESH['`"]?[^>]+URL=([^'`">\s]+)") {
                $url = ([Uri]::new([Uri]$url, $Matches[1])).AbsoluteUri
            } else { break }
        }
        $mainUrl = 'https://eip.sltung.com.tw/EIP/main.php?gofunc=TEMS0001'
        $rm = Invoke-WebRequest -Uri $mainUrl -UserAgent $ua -WebSession $sess -UseBasicParsing -TimeoutSec 8
        $body = @{}
        foreach ($m in [regex]::Matches($rm.Content, '<input\b[^>]*>', 'IgnoreCase')) {
            $tag = $m.Value
            if ($tag -match '\bname=[''"]?([^''">\s]+)') {
                $nm = $Matches[1]
                $val = if ($tag -match '\bvalue=[''"]([^''"]*)[''"]') { [System.Net.WebUtility]::HtmlDecode($Matches[1]) } else { '' }
                $body[$nm] = $val
            }
        }
        $body['searchA'] = ''; $body['searchB'] = ''; $body['searchC'] = ''; $body['searchD'] = ''
        $body['searchTyp'] = 'E'; $body['searchE'] = '%'
        if ($body.ContainsKey('search')) { $body['dc_hidden_frm'] = 'search' }
        $rp = Invoke-WebRequest -Uri $mainUrl -Method Post -Body $body -UserAgent $ua -WebSession $sess -UseBasicParsing -TimeoutSec 15
        $html = $rp.Content
        $idx = $html.IndexOf('手機全碼')
        if ($idx -lt 0) { throw '院內通訊錄頁面上沒有名單（可能改版，或需要登入）' }
        $tStart = $html.LastIndexOf('<table', $idx, [StringComparison]::OrdinalIgnoreCase)
        $tEnd = $html.IndexOf('</table>', $idx, [StringComparison]::OrdinalIgnoreCase)
        if ($tStart -lt 0 -or $tEnd -lt 0) { throw '院內通訊錄的表格不完整' }
        $tbl = $html.Substring($tStart, $tEnd - $tStart + 8)
        $trs = [regex]::Matches($tbl, '<tr\b[\s\S]*?</tr>', 'IgnoreCase')
        if ($trs.Count -lt 51) { throw "院內通訊錄只有 $($trs.Count) 列，看起來不完整" }
        $strip = { param($s) [System.Net.WebUtility]::HtmlDecode(($s -replace '<[^>]+>', '')) -replace '\s+', ' ' }
        $head = @([regex]::Matches($trs[0].Value, '<t[hd]\b[\s\S]*?</t[hd]>', 'IgnoreCase') | ForEach-Object { (& $strip $_.Value).Trim() })
        $col = [ordered]@{ name='員工姓名'; id='員工代號'; ext='手機簡碼'; mobile='手機全碼'; deptId='部門代號'; dept='部門名稱'; title='職稱' }
        $cIdx = @{}; foreach ($k in $col.Keys) { $cIdx[$k] = [Array]::IndexOf($head, $col[$k]) }
        $rows = New-Object System.Collections.ArrayList
        for ($i = 1; $i -lt $trs.Count; $i++) {
            $cells = @([regex]::Matches($trs[$i].Value, '<t[hd]\b[\s\S]*?</t[hd]>', 'IgnoreCase') | ForEach-Object { (& $strip $_.Value).Trim() })
            $o = [ordered]@{}
            foreach ($k in $col.Keys) { $ci = $cIdx[$k]; $o[$k] = if ($ci -ge 0 -and $ci -lt $cells.Count) { $cells[$ci] } else { '' } }
            if ($o.name) { [void]$rows.Add($o) }
        }
        if ($rows.Count -lt 50) { throw "院內通訊錄只讀到 $($rows.Count) 人，看起來不完整" }
        $outDir = Split-Path -Parent $OutPath
        if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Force $outDir | Out-Null }
        $payload = [ordered]@{ updated = (Get-Date -Format 'yyyy-MM-dd HH:mm'); rows = $rows }
        [IO.File]::WriteAllText($OutPath, (ConvertTo-Json -InputObject $payload -Depth 4 -Compress), (New-Object Text.UTF8Encoding $false))
    } catch { throw "$($_.Exception.Message)" }
}
# 登入 PMENU 的員工編號（查不到回傳空字串）
function Get-PmenuEmpNo {
    try {
        $pm = Get-CimInstance Win32_Process -Filter "Name='pmenu.exe'" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($pm -and $pm.CommandLine -match '\bT(\d{3,6})\b') { return $Matches[1] }
    } catch {}
    ''
}
# 查班表用的員編：設定裡有填就用填的，沒有就用登入的人；都沒有就空白（改讀出勤系統畫面）
function Get-OtEmpNo { $e = ([string]$Settings.EmpNo).Trim(); if ($e) { $e } else { Get-PmenuEmpNo } }
$RosterJob = $null; $RosterTried = $false
function Get-CurrentUser {
    $rp = Join-Path $Dir 'data\roster.json'
    # 名單滿 7 天在背景重抓（連院內網站可能很久），這段時間先用舊的；每次開啟只抓一次
    if (-not $script:RosterTried) {
        $script:RosterTried = $true
        if (-not (Test-Path $rp) -or ((Get-Date) - (Get-Item $rp).LastWriteTime).TotalDays -ge 7) {
            try { $script:RosterJob = Start-Job -ArgumentList $rp, ${function:Sync-EipRoster}.ToString() -ScriptBlock { param($Out, $Src); [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; $null = & ([scriptblock]::Create($Src)) $Out } } catch { Write-ServerLog "更新員工名單失敗：$($_.Exception.Message)" }
        }
    }
    if ($script:RosterJob -and $script:RosterJob.State -notin 'Running', 'NotStarted') {
        if ($script:RosterJob.State -ne 'Completed') { Write-ServerLog "更新員工名單失敗，下次開啟再試：$($script:RosterJob.ChildJobs[0].JobStateInfo.Reason.Message)" }
        Remove-Job $script:RosterJob -Force -ErrorAction SilentlyContinue; $script:RosterJob = $null; $script:RosterById = $null
    }
    if ($null -eq $script:RosterById) {
        $script:RosterById = @{}
        if (Test-Path $rp) {
            try {
                $rj = [IO.File]::ReadAllText($rp, [Text.Encoding]::UTF8) | ConvertFrom-Json
                foreach ($row in @($rj.rows)) {
                    $id = ([string]$row.id).Trim()
                    if ($id -and -not $script:RosterById.ContainsKey($id)) {
                        $script:RosterById[$id] = $row
                    }
                }
            } catch { Write-ServerLog "讀取員工名單失敗：$($_.Exception.Message)" }
        }
    }
    $empNo = Get-PmenuEmpNo
    $src = if ($empNo) { 'pmenu' } else { 'default' }
    if (-not $empNo -and $Settings.EmpNo) { $empNo = ([string]$Settings.EmpNo).Trim() }
    $name = ''; $dept = ''; $title = ''; $surname = ''
    if ($empNo -and $script:RosterById.ContainsKey($empNo)) {
        $u = $script:RosterById[$empNo]
        $name = ([string]$u.name).Trim()
        $dept = ([string]$u.dept).Trim()
        $title = ([string]$u.title).Trim()
        if ($name.Length -ge 3 -and $name -match '^(歐陽|司馬|諸葛|上官|司徒|皇甫|東方|南宮|夏侯|端木|張簡|范姜|周黃|陳林)') {
            $surname = $name.Substring(0, 2)
        } elseif ($name.Length -ge 1) {
            $surname = $name.Substring(0, 1)
        }
    }
    return [ordered]@{ empNo = $empNo; name = $name; surname = $surname; dept = $dept; title = $title; source = $src; syncing = [bool]$script:RosterJob }
}

# ── 三層身分組判別（PMENU 自動認人 + 節點白名單／權限矩陣同步 + PIN 覆蓋切換） ──
$script:PinOverride = $null
$script:RoleCacheFile = Join-Path $Dir 'data\role-cache.json'
$script:RoleMemCache = $null
$script:RoleMemKey = ''
$script:RoleMemAt = [datetime]::MinValue
$script:RoleClusterNodes = @(
    'http://127.0.0.1:8080',
    'https://wpb005.tail54a813.ts.net',
    'https://wpb128.tail54a813.ts.net',
    'https://wpb265.tail54a813.ts.net',
    'https://wpi018.tail54a813.ts.net'
)

function Get-DefaultRoleFeatures([string]$Role) {
    $r = if ($Role) { $Role.Trim().ToLowerInvariant() } else { 'general' }
    if ($r -eq 'admin') {
        return [ordered]@{ or = $true; timeline = $true; codes = $true; consults = $true; adm = $true; work = $true; cdp = $true; surgery = $true; cert = $true; mo00 = $true; cluster = $true }
    }
    if ($r -eq 'ent') {
        return [ordered]@{ or = $true; timeline = $true; codes = $true; consults = $true; adm = $true; work = $true; cdp = $true; surgery = $true; cert = $true; mo00 = $true; cluster = $false }
    }
    return [ordered]@{ or = $true; timeline = $true; codes = $true; consults = $false; adm = $true; work = $true; cdp = $true; surgery = $false; cert = $false; mo00 = $false; cluster = $false }
}

function ConvertTo-FeatureMap($Obj, [string]$Role) {
    $base = Get-DefaultRoleFeatures $Role
    if ($null -eq $Obj -or $Role -eq 'admin') { return $base }
    $keys = @($base.Keys)
    foreach ($k in $keys) {
        if ($k -eq 'cluster') { $base[$k] = ($Role -eq 'admin'); continue }
        $p = $Obj.PSObject.Properties[$k]
        if ($null -ne $p -and $null -ne $p.Value) { $base[$k] = [bool]$p.Value }
    }
    return $base
}

function Read-RoleDiskCache {
    if (Test-Path -LiteralPath $script:RoleCacheFile) {
        try { return ([IO.File]::ReadAllText($script:RoleCacheFile, [Text.Encoding]::UTF8) | ConvertFrom-Json) } catch {}
    }
    return $null
}

function Save-RoleDiskCache($Data) {
    try {
        $d = Split-Path -Parent $script:RoleCacheFile
        if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force $d | Out-Null }
        [IO.File]::WriteAllText($script:RoleCacheFile, (ConvertTo-Json -InputObject $Data -Depth 6 -Compress), $Utf8)
    } catch {}
}

function Invoke-BridgeRoleResolve([string]$EmpNo, [string]$Dept) {
    $qs = "empNo=$([Uri]::EscapeDataString($EmpNo))&dept=$([Uri]::EscapeDataString($Dept))"
    foreach ($base in $script:RoleClusterNodes) {
        try {
            $req = [System.Net.HttpWebRequest]::Create("$base/api/role/resolve?$qs")
            $req.Proxy = $null
            $req.Timeout = if ($base -like 'http://127.0.0.1*') { 1200 } else { 2200 }
            $resp = $req.GetResponse()
            try {
                $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
                $json = $sr.ReadToEnd()
                $sr.Close()
                $obj = ConvertFrom-Json -InputObject $json
                if ($obj -and $obj.ok) { return $obj }
            } finally { $resp.Close() }
        } catch {}
    }
    return $null
}

function Invoke-BridgePinVerify([string]$Pin) {
    if (-not $Pin) { throw '請輸入 PIN 密碼' }
    # 優先向院內節點驗證（具備完整 funnel-pin.sha256），本機 127.0.0.1 作為備援
    $pinHosts = @(
        'https://wpb005.tail54a813.ts.net',
        'https://wpb128.tail54a813.ts.net',
        'https://wpb265.tail54a813.ts.net',
        'https://wpi018.tail54a813.ts.net',
        'http://127.0.0.1:8080'
    )
    $lastErr = '無法連線任何 Synaphis 節點驗證 PIN'
    foreach ($base in $pinHosts) {
        try {
            $req = [System.Net.HttpWebRequest]::Create("$base/api/auth?verifyPin=1")
            $req.Proxy = $null
            $req.Timeout = 4000
            $req.Headers.Add('X-OR-PIN', $Pin)
            $resp = $req.GetResponse()
            try {
                $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
                $obj = ConvertFrom-Json -InputObject $sr.ReadToEnd()
                $sr.Close()
                if ($obj -and $obj.ok -and $obj.role) { return $obj }
            } finally { $resp.Close() }
        } catch [System.Net.WebException] {
            $wResp = $_.Exception.Response
            if ($wResp) {
                $code = [int]$wResp.StatusCode
                $bodyTxt = ''
                try {
                    $sr = New-Object IO.StreamReader($wResp.GetResponseStream(), [Text.Encoding]::UTF8)
                    $bodyTxt = $sr.ReadToEnd(); $sr.Close()
                } catch {}
                $wResp.Close()
                if ($code -eq 401 -or $code -eq 429) {
                    $errMsg = 'PIN 密碼錯誤'
                    try { $j = ConvertFrom-Json -InputObject $bodyTxt; if ($j.error) { $errMsg = [string]$j.error } } catch {}
                    throw $errMsg
                }
                $lastErr = "HTTP $code"
            } else {
                $lastErr = $_.Exception.Message
            }
        } catch {
            $lastErr = $_.Exception.Message
        }
    }
    throw $lastErr
}

function Get-EffectiveRole($User, [switch]$ForceRefresh) {
    if ($null -ne $script:PinOverride) {
        $r = [string]$script:PinOverride.role
        return [ordered]@{
            role      = $r
            mode      = 'pin'
            reason    = 'pin-login'
            features  = (ConvertTo-FeatureMap $script:PinOverride.features $r)
            pin       = [string]$script:PinOverride.pin
            bridgeUrl = 'http://127.0.0.1:8080'
        }
    }
    $empNo = if ($User -and $User.empNo) { ([string]$User.empNo).Trim() } else { '' }
    $dept = if ($User -and $User.dept) { ([string]$User.dept).Trim() } else { '' }
    $cacheKey = "$empNo|$dept"
    if (-not $ForceRefresh -and $null -ne $script:RoleMemCache -and $script:RoleMemKey -eq $cacheKey -and ((Get-Date) - $script:RoleMemAt).TotalSeconds -lt 60) {
        return $script:RoleMemCache
    }

    $resolved = $null
    if (-not $NoBrowser -or $ForceRefresh) {
        $resolved = Invoke-BridgeRoleResolve $empNo $dept
    }
    $role = 'general'
    $reason = if ($empNo) { 'default' } else { 'no-pmenu' }
    $features = $null

    if ($resolved) {
        $role = if ($resolved.role) { ([string]$resolved.role).ToLowerInvariant() } else { 'general' }
        $reason = if ($resolved.reason) { [string]$resolved.reason } else { 'node' }
        $features = ConvertTo-FeatureMap $resolved.features $role
        Save-RoleDiskCache ([ordered]@{
            empNo             = $empNo
            dept              = $dept
            role              = $role
            reason            = $reason
            features          = $features
            allFeaturesByRole = $resolved.allFeaturesByRole
            savedAt           = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        })
    } else {
        $disk = Read-RoleDiskCache
        if ($disk -and $empNo -and ([string]$disk.empNo) -eq $empNo -and $disk.role) {
            $role = ([string]$disk.role).ToLowerInvariant()
            $reason = 'disk-cache'
            $features = ConvertTo-FeatureMap $disk.features $role
        } else {
            if ($dept -match '耳鼻喉|ENT') { $role = 'ent'; $reason = 'offline-dept' }
            $cachedAll = if ($disk -and $disk.allFeaturesByRole) { $disk.allFeaturesByRole.PSObject.Properties[$role] } else { $null }
            $features = if ($cachedAll) { ConvertTo-FeatureMap $cachedAll.Value $role } else { Get-DefaultRoleFeatures $role }
        }
    }

    $out = [ordered]@{
        role      = $role
        mode      = 'account'
        reason    = $reason
        features  = $features
        bridgeUrl = 'http://127.0.0.1:8080'
    }
    $script:RoleMemCache = $out
    $script:RoleMemKey = $cacheKey
    $script:RoleMemAt = Get-Date
    return $out
}

# ── OCR 快速複製工具（OcrCopy.exe）管理 ──
$OcrDir = Join-Path $Dir 'tools\ocr-copy'
$OcrExe = Join-Path $OcrDir 'OcrCopy.exe'
$OcrCfgIni = Join-Path $OcrDir 'config.ini'
$OcrStateFile = Join-Path $Dir 'data\ocr-copy.json'
function Get-OcrCopyTargets {
    if (Test-Path $OcrCfgIni) {
        try {
            foreach ($line in [IO.File]::ReadAllLines($OcrCfgIni, [Text.Encoding]::UTF8)) {
                if ($line -match '^\s*TargetProcesses\s*=\s*(.+)$') { return $Matches[1].Trim() }
            }
        } catch {}
    }
    return 'ORCLIENT,MOCLIENT'
}
function Get-OcrCopyRunning {
    @(Get-Process -Name 'OcrCopy' -ErrorAction SilentlyContinue)
}
function Get-OcrCopyEnabledPref {
    if (Test-Path $OcrStateFile) {
        try { return [bool](([IO.File]::ReadAllText($OcrStateFile, [Text.Encoding]::UTF8) | ConvertFrom-Json).enabled) } catch {}
    }
    return $false
}
function Save-OcrCopyEnabledPref([bool]$Enable) {
    $d = Split-Path -Parent $OcrStateFile
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force $d | Out-Null }
    [IO.File]::WriteAllText($OcrStateFile, (ConvertTo-Json @{ enabled = $Enable } -Compress), $Utf8)
}
function Get-OcrCopyState {
    $procs = Get-OcrCopyRunning
    return [ordered]@{
        available = (Test-Path $OcrExe)
        enabled   = (Get-OcrCopyEnabledPref)
        running   = ($procs.Count -gt 0)
        pid       = $(if ($procs.Count -gt 0) { [int]$procs[0].Id } else { 0 })
        targets   = (Get-OcrCopyTargets)
    }
}
function Set-OcrCopyEnabled([bool]$Enable) {
    Save-OcrCopyEnabledPref $Enable
    if ($Enable) {
        if (-not (Test-Path $OcrExe)) { throw "找不到 OCR 複製工具：$OcrExe" }
        if ((Get-OcrCopyRunning).Count -eq 0) {
            Start-Process -FilePath $OcrExe -WorkingDirectory $OcrDir -WindowStyle Hidden
            Start-Sleep -Milliseconds 350
        }
    } else {
        foreach ($p in (Get-OcrCopyRunning)) {
            Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Milliseconds 200
    }
    return (Get-OcrCopyState)
}
function Set-OcrCopyTargets([string]$Targets) {
    $t = ($Targets -replace '\s+', '').Trim(',')
    if (-not $t) { $t = 'ORCLIENT,MOCLIENT' }
    if (Test-Path $OcrCfgIni) {
        $raw = [IO.File]::ReadAllText($OcrCfgIni, [Text.Encoding]::UTF8)
        if ($raw -match '(?m)^\s*TargetProcesses\s*=.*$') {
            $raw = [regex]::Replace($raw, '(?m)^\s*TargetProcesses\s*=.*$', "TargetProcesses=$t")
        } else {
            $raw = "TargetProcesses=$t`r`n" + $raw
        }
        [IO.File]::WriteAllText($OcrCfgIni, $raw, $Utf8)
    }
    if ((Get-OcrCopyRunning).Count -gt 0) {
        foreach ($p in (Get-OcrCopyRunning)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Milliseconds 250
        if (Test-Path $OcrExe) { Start-Process -FilePath $OcrExe -WorkingDirectory $OcrDir -WindowStyle Hidden; Start-Sleep -Milliseconds 300 }
    }
    return (Get-OcrCopyState)
}
# 若先前已啟用 OCR 複製，隨童童醫師助手自動背景啟動
if ((Get-OcrCopyEnabledPref) -and (Test-Path $OcrExe) -and ((Get-OcrCopyRunning).Count -eq 0)) {
    try { Start-Process -FilePath $OcrExe -WorkingDirectory $OcrDir -WindowStyle Hidden } catch { Write-ServerLog "啟動 OCR 複製工具失敗：$($_.Exception.Message)" }
}

# ── PMENU 重開（更換使用者）與底部按鈕貼附管理 ──
$PmenuUcloginExe = 'O:\runtime\EXE\uclogin.exe'
$PmenuStateFile = Join-Path $Dir 'data\pmenu-overlay.json'
function Get-PmenuOverlayPref {
    if (Test-Path $PmenuStateFile) {
        try { return [bool](([IO.File]::ReadAllText($PmenuStateFile, [Text.Encoding]::UTF8) | ConvertFrom-Json).enabled) } catch {}
    }
    return $true   # 預設啟用：PMENU 開著時自動在下方空白處顯示「更換使用者」按鈕
}
function Save-PmenuOverlayPref([bool]$Enable) {
    $d = Split-Path -Parent $PmenuStateFile
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force $d | Out-Null }
    [IO.File]::WriteAllText($PmenuStateFile, (ConvertTo-Json @{ enabled = $Enable } -Compress), $Utf8)
}
function Get-PmenuState {
    $proc = Get-Process -Name 'pmenu' -ErrorAction SilentlyContinue | Select-Object -First 1
    $empNo = ''
    if ($proc) {
        try {
            $pm = Get-CimInstance Win32_Process -Filter "ProcessId=$($proc.Id)" -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($pm -and $pm.CommandLine -match '\bT(\d{3,6})\b') { $empNo = $Matches[1] }
        } catch {}
    }
    return [ordered]@{
        running        = ($null -ne $proc)
        pid            = $(if ($proc) { [int]$proc.Id } else { 0 })
        empNo          = $empNo
        exeAvailable   = (Test-Path $PmenuUcloginExe)
        overlayEnabled = (Get-PmenuOverlayPref)
    }
}
function Set-PmenuOverlayEnabled([bool]$Enable) {
    Save-PmenuOverlayPref $Enable
    if ($script:TrayState) { $script:TrayState.PmenuOverlay = $Enable }
    return (Get-PmenuState)
}
function Invoke-RestartPmenu([switch]$Interactive) {
    if (-not (Test-Path $PmenuUcloginExe)) {
        $msg = "找不到院內登入程式：`n$PmenuUcloginExe`n`n請確認 O 槽已掛載。"
        if ($Interactive) {
            [void][System.Windows.Forms.MessageBox]::Show($msg, '重開 PMENU', 'OK', 'Warning')
            return $false
        }
        throw $msg
    }
    foreach ($pname in @('uclogin', 'pmenu')) {
        foreach ($p in @(Get-Process -Name $pname -ErrorAction SilentlyContinue)) {
            try { $p.Kill(); [void]$p.WaitForExit(3000) } catch {}
            finally { try { $p.Dispose() } catch {} }
        }
    }
    Start-Sleep -Milliseconds 1000
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $PmenuUcloginExe
        $psi.WorkingDirectory = Split-Path -Parent $PmenuUcloginExe
        $psi.UseShellExecute = $true
        [void][System.Diagnostics.Process]::Start($psi)
        Write-ServerLog '已重新啟動 PMENU（uclogin.exe）'
        return $true
    } catch {
        $err = "啟動 uclogin.exe 失敗：$($_.Exception.Message)"
        Write-ServerLog $err
        if ($Interactive) {
            [void][System.Windows.Forms.MessageBox]::Show($err, '重開 PMENU', 'OK', 'Error')
            return $false
        }
        throw $err
    }
}

# ── 手術表單與自費、診斷書（lib\os99）：第一次用到才載入，放在獨立模組裡，不跟這裡的同名函式互相覆蓋 ──
$script:Os99Module = $null
$script:Os99ModuleStamp = ''
$script:Ns51Sync = $null
function Invoke-Os99([scriptblock]$Body, [object[]]$ArgList = @()) {
    $stamp = @(Get-ChildItem (Join-Path $Dir 'lib\os99') -Filter *.ps1 -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { "$($_.Name):$($_.LastWriteTimeUtc.Ticks)" }) -join '|'
    if (-not $script:Os99Module -or $stamp -ne $script:Os99ModuleStamp) {
        if ($script:Os99Module) { Remove-Module $script:Os99Module -Force -ErrorAction SilentlyContinue }
        $script:Os99Module = New-Module -Name TdhOs99 -ArgumentList $Dir -ScriptBlock {
            param($Os99AppDir)
            . (Join-Path $Os99AppDir 'lib\os99\api.ps1')
            Export-ModuleMember -Function @()
        }
        $script:Os99ModuleStamp = $stamp
    }
    & $script:Os99Module $Body @ArgList
}
function Test-Ns51Syncing { [bool]($script:Ns51Sync -and -not $script:Ns51Sync.HasExited) }
function Start-Ns51Sync {
    if (Test-Ns51Syncing) { return }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Dir 'tasks\os99-sync.ps1')`" -CachePath `"$(Join-Path $Dir 'data\ns51-cache.json')`""
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    New-Item -ItemType Directory -Force (Join-Path $Dir 'data') | Out-Null
    $script:Ns51Sync = [System.Diagnostics.Process]::Start($psi)
}
function Assert-NoTask { if (Test-TaskRunning) { throw "「$($Task.Name)」還在執行，請等它結束或先停止。" } }

function Invoke-Api($Ctx, [string]$Route) {
    switch ($Route) {
        # ── 手術表單與自費 ──
        'GET /api/surgery/catalog' {
            if (-not $script:Ns51Sync -and (Invoke-Os99 { Test-SxCatalogStale })) { Start-Ns51Sync }
            return (Invoke-Os99 { param($s) Get-SxCatalogView $s } @((Test-Ns51Syncing)))
        }
        'POST /api/surgery/sync' { Start-Ns51Sync; return @{ ok = $true } }
        'POST /api/surgery/read' {
            Assert-NoTask
            return (Invoke-Os99 { param($g, $u) Read-SxCase $g $u } @([bool](Read-Body $Ctx).useGmr, ''))
        }
        'POST /api/surgery/step' {
            $v = [string](Read-Body $Ctx).value
            if ($v -notin 'next', 'skip') { throw '不認得的控制' }
            if (-not (Test-TaskRunning) -or $Task.Name -ne '手術表單') { throw '手術表單沒有在執行' }
            [IO.File]::WriteAllText((Join-Path $WorkDir 'surgery-cmd.txt'), $v); return @{ ok = $true }
        }
        # ── 診斷書 ──
        'POST /api/cert/generate' {
            Assert-NoTask
            Wait-EmbeddedHisBridgeReady
            return (Invoke-Os99 { param($u, $d) New-CertDraft -UserId $u -DoctorCode $d -Catalog (Get-SxCatalog).items } @('', ([string](Read-Body $Ctx).doctorCode).Trim()))
        }
        'POST /api/cert/fill' {
            Assert-NoTask
            Invoke-Os99 { param($b) Set-CertFields -Chart $b.chart -ExpectedDiag $b.expectedDiag -ExpectedOrders $b.expectedOrders -Diagnosis $b.diagnosis -Orders $b.orders } @((Read-Body $Ctx)) | Out-Null
            return @{ ok = $true }
        }
        'GET /api/state' {
            try {
                $ico = Join-Path $Dir 'app.ico'
                if (-not [AppFront]::ApplyIcon('Synaphis Desktop', $ico)) { [void][AppFront]::ApplyIcon('童童醫師助手', $ico) }
            } catch {}
            $curUser = Get-CurrentUser
            $curAuth = Get-EffectiveRole $curUser
            return [ordered]@{ version = (Get-VersionInfo); settings = $Settings; kinds = $KindChoices; shifts = $ShiftCodeInfo
                               user = $curUser
                               auth = $curAuth
                               ocr = (Get-OcrCopyState)
                               pmenu = (Get-PmenuState)
                               bootAuto = (Get-BootAutoStart); trayMode = (-not $NoBrowser)
                               task = $(if ($Task) { [ordered]@{ name = $Task.Name; running = (Test-TaskRunning) } } else { $null })
                               adm = [ordered]@{ fields = $AdmFieldNames; defaults = (Get-AdmDefaults); childDefaults = (Get-AdmDefaults '-18歲以下') }
                               extGuideUrl = "http://127.0.0.1:$Port/install.html?t=$Token&ext=$([Uri]::EscapeDataString((Join-Path $Dir 'extension')))"
                               extInstalled = (Test-CdpExtensionInstalled)
                               schedule = [ordered]@{ month = $(if ($ScheduleMonth) { '{0} 年 {1} 月' -f ($ScheduleMonth.Year - 1911), $ScheduleMonth.Month } else { '' }); rows = @(Get-ScheduleRows) } }
        }
        'POST /api/auth/pin' {
            $b = Read-Body $Ctx
            $pinVal = if ($b -and $b.pin) { ([string]$b.pin).Trim() } else { '' }
            $verified = Invoke-BridgePinVerify $pinVal
            $script:PinOverride = [ordered]@{
                role     = ([string]$verified.role).ToLowerInvariant()
                pin      = $pinVal
                features = $verified.features
            }
            $script:RoleMemCache = $null
            return [ordered]@{ ok = $true; auth = (Get-EffectiveRole (Get-CurrentUser) -ForceRefresh) }
        }
        'POST /api/auth/logout' {
            $script:PinOverride = $null
            $script:RoleMemCache = $null
            return [ordered]@{ ok = $true; auth = (Get-EffectiveRole (Get-CurrentUser) -ForceRefresh) }
        }
        'POST /api/auth/refresh' {
            $script:RoleMemCache = $null
            return [ordered]@{ ok = $true; auth = (Get-EffectiveRole (Get-CurrentUser) -ForceRefresh) }
        }
        'POST /api/boot/auto' {
            $on = [bool](Read-Body $Ctx).on
            $res = Set-BootAutoStart $on
            if ($script:TrayState) { $script:TrayState.BootChecked = $res }
            return @{ ok = $true; bootAuto = $res }
        }
        'POST /api/show' {
            $b = Read-Body $Ctx
            $pg = if ($b -and $b.page) { [string]$b.page } else { '' }
            Open-AppWindow $pg
            return @{ ok = $true }
        }
        'POST /api/quit' {
            $script:QuitRequested = $true
            return @{ ok = $true }
        }
        # ── 院內代碼快速查詢（轉發至 HIS Bridge，略過院內 Proxy，含叢集備援＋隱藏備註輔助搜尋） ──
        'GET /api/his/codes' {
            $qVal = Get-QueryParam $Ctx 'q'
            $fVal = Get-QueryParam $Ctx 'filter'
            if (-not $fVal) { $fVal = 'all' }
            $lim = Get-QueryParam $Ctx 'limit'
            if (-not $lim) { $lim = '80' }
            $limInt = 80; [void][int]::TryParse($lim, [ref]$limInt); if ($limInt -le 0 -or $limInt -gt 200) { $limInt = 80 }
            $ref = Get-QueryParam $Ctx 'refresh'
            $qs = "q=$([Uri]::EscapeDataString($qVal))&filter=$([Uri]::EscapeDataString($fVal))&limit=$([Uri]::EscapeDataString($lim))"
            if ($ref -eq '1') { $qs += '&refresh=1' }
            $hosts = @('http://127.0.0.1:8080', 'https://wpb005.tail54a813.ts.net', 'https://wpb128.tail54a813.ts.net', 'https://wpb265.tail54a813.ts.net', 'https://wpi018.tail54a813.ts.net')
            Wait-EmbeddedHisBridgeReady
            $lastErr = ''
            $activeBase = $null
            $resultObj = $null
            foreach ($base in $hosts) {
                try {
                    $req = [System.Net.HttpWebRequest]::Create("$base/api/his/codes?$qs")
                    $req.Proxy = $null
                    $req.Timeout = if ($ref -eq '1') { 30000 } else { 10000 }
                    $resp = $req.GetResponse()
                    try {
                        $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
                        $json = $sr.ReadToEnd()
                        $sr.Close()
                        $resultObj = ConvertFrom-Json -InputObject $json
                        $activeBase = $base
                        break
                    } finally { $resp.Close() }
                } catch { $lastErr = $_.Exception.Message }
            }
            if ($null -eq $resultObj) { throw "無法連線 HIS Bridge 查詢代碼（$lastErr）" }

            # 隱藏搜尋備註（app\defaults\his-code-notes.json ＋ 本機 app\data\his-code-notes.json）：不顯示於介面，僅輔助查詢命中
            $qTrim = $qVal.Trim()
            if ($qTrim) {
                try {
                    $notesMap = @{}
                    foreach ($np in @((Join-Path $Dir 'defaults\his-code-notes.json'), (Join-Path $Dir 'data\his-code-notes.json'))) {
                        if (Test-Path -LiteralPath $np) {
                            $rawNotes = [IO.File]::ReadAllText($np, [Text.Encoding]::UTF8)
                            $parsedNotes = ConvertFrom-Json -InputObject $rawNotes
                            if ($parsedNotes) {
                                foreach ($prop in $parsedNotes.PSObject.Properties) {
                                    if ($prop.Name -and $prop.Value) {
                                        $k = $prop.Name.Trim().ToUpperInvariant()
                                        $v = [string]$prop.Value
                                        if ($notesMap.ContainsKey($k)) { $notesMap[$k] = ($notesMap[$k] + ' ' + $v) }
                                        else { $notesMap[$k] = $v }
                                    }
                                }
                            }
                        }
                    }

                    if ($notesMap.Count -gt 0) {
                        $tokens = @($qTrim -split '[\s　]+' | Where-Object { $_ } | ForEach-Object { $_.ToUpperInvariant() })
                        $existingCodes = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
                        $mergedItems = New-Object System.Collections.ArrayList
                        foreach ($it in @($resultObj.items)) {
                            if ($it -and $it.code) { [void]$existingCodes.Add([string]$it.code); [void]$mergedItems.Add($it) }
                        }

                        # 從本機 TSV 快取載入有備註的代碼基本資料（零網路延遲），以支援「部分字在備註、部分字在品項名」的混合查詢
                        $tsvPath = Join-Path $Dir 'data\his-codes-cache.tsv'
                        $noteRows = @{}
                        if (Test-Path -LiteralPath $tsvPath) {
                            foreach ($line in [IO.File]::ReadLines($tsvPath, [Text.Encoding]::UTF8)) {
                                if (-not $line -or $line.StartsWith('#')) { continue }
                                $tabIdx = $line.IndexOf("`t")
                                if ($tabIdx -le 0) { continue }
                                $cKey = $line.Substring(0, $tabIdx).ToUpperInvariant()
                                if ($notesMap.ContainsKey($cKey) -and -not $noteRows.ContainsKey($cKey)) {
                                    $p = $line.Split("`t")
                                    if ($p.Length -ge 7) { $noteRows[$cKey] = $p }
                                }
                            }
                        }

                        $fltLow = $fVal.Trim().ToLowerInvariant()
                        $addedByNote = 0
                        foreach ($kv in $notesMap.GetEnumerator()) {
                            $codeKey = $kv.Key
                            if ($existingCodes.Contains($codeKey)) { continue }
                            $rowParts = $noteRows[$codeKey]
                            $extraTxt = if ($rowParts -and $rowParts.Length -ge 9) { $rowParts[7] + ' ' + $rowParts[8] } elseif ($rowParts -and $rowParts.Length -ge 8) { $rowParts[7] } else { '' }
                            $haystack = ($codeKey + ' ' + $kv.Value + ' ' + $(if ($rowParts) { $rowParts[1] } else { '' }) + ' ' + $extraTxt).ToUpperInvariant()
                            $allMatch = $true
                            foreach ($tk in $tokens) {
                                if ($haystack.IndexOf($tk, [StringComparison]::Ordinal) -lt 0) { $allMatch = $false; break }
                            }
                            if (-not $allMatch) { continue }

                            $itemObj = $null
                            if ($rowParts) {
                                $kind = $rowParts[3]
                                $isSp = ($rowParts[6] -eq '1')
                                if ($fltLow -eq 'selfpay' -and -not $isSp) { continue }
                                if ($fltLow -eq 'surgery' -and $kind -ne 'surgery') { continue }
                                if ($fltLow -eq 'order' -and $kind -ne 'order') { continue }
                                if ($fltLow -eq 'material' -and $kind -ne 'material') { continue }
                                if ($fltLow -eq 'drug' -and $kind -ne 'drug') { continue }
                                $catLabel = if ($kind -eq 'surgery') { '手術' } elseif ($kind -eq 'drug') { '藥品' } elseif ($kind -eq 'material') { if ($isSp) { '自費衛材' } else { '衛材' } } else { if ($isSp) { '自費' } else { '檢查處置' } }
                                $itemObj = [ordered]@{
                                    code     = $rowParts[0]
                                    name     = $rowParts[1]
                                    tc       = $rowParts[2]
                                    kind     = $kind
                                    category = $catLabel
                                    unit     = $rowParts[4]
                                    price    = $rowParts[5]
                                    selfPay  = $isSp
                                    group    = if ($rowParts.Length -ge 8) { $rowParts[7] } else { '' }
                                    alias    = if ($rowParts.Length -ge 9) { $rowParts[8] } else { '' }
                                }
                            } elseif ($activeBase) {
                                try {
                                    $r2 = [System.Net.HttpWebRequest]::Create("$activeBase/api/his/codes?q=$([Uri]::EscapeDataString($codeKey))&filter=$([Uri]::EscapeDataString($fVal))&limit=5")
                                    $r2.Proxy = $null; $r2.Timeout = 4000
                                    $resp2 = $r2.GetResponse()
                                    try {
                                        $sr2 = New-Object IO.StreamReader($resp2.GetResponseStream(), [Text.Encoding]::UTF8)
                                        $j2 = ConvertFrom-Json -InputObject $sr2.ReadToEnd()
                                        $sr2.Close()
                                        $itemObj = @($j2.items | Where-Object { ([string]$_.code).ToUpperInvariant() -eq $codeKey }) | Select-Object -First 1
                                    } finally { $resp2.Close() }
                                } catch {}
                            }
                            if ($itemObj) {
                                [void]$existingCodes.Add($codeKey)
                                $mergedItems.Insert($addedByNote, $itemObj)
                                $addedByNote++
                            }
                        }

                        if ($addedByNote -gt 0) {
                            $finalItems = if ($mergedItems.Count -gt $limInt) { @($mergedItems[0..($limInt - 1)]) } else { @($mergedItems) }
                            return [ordered]@{
                                ok         = $resultObj.ok
                                query      = $resultObj.query
                                filter     = $resultObj.filter
                                total      = $resultObj.total
                                matched    = ([int]$resultObj.matched + $addedByNote)
                                cachedAt   = $resultObj.cachedAt
                                refreshing = $resultObj.refreshing
                                diskCached = $resultObj.diskCached
                                elapsedMs  = $resultObj.elapsedMs
                                items      = $finalItems
                            }
                        }
                    }
                } catch {}
            }
            return $resultObj
        }
        'GET /api/his/code-detail' {
            $cVal = Get-QueryParam $Ctx 'code'
            if (-not $cVal) { throw '缺少 code 參數' }
            $qs = "code=$([Uri]::EscapeDataString($cVal))"
            $hosts = @('http://127.0.0.1:8080', 'https://wpb005.tail54a813.ts.net', 'https://wpb128.tail54a813.ts.net', 'https://wpb265.tail54a813.ts.net', 'https://wpi018.tail54a813.ts.net')
            Wait-EmbeddedHisBridgeReady
            $lastErr = ''
            foreach ($base in $hosts) {
                try {
                    $req = [System.Net.HttpWebRequest]::Create("$base/api/his/code-detail?$qs")
                    $req.Proxy = $null
                    $req.Timeout = 12000
                    $resp = $req.GetResponse()
                    try {
                        $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
                        $json = $sr.ReadToEnd()
                        $sr.Close()
                        return (ConvertFrom-Json -InputObject $json)
                    } finally { $resp.Close() }
                } catch {
                    $webResp = $_.Exception.Response
                    if ($webResp -and [int]$webResp.StatusCode -eq 404) {
                        try { $webResp.Close() } catch {}
                        return [ordered]@{ ok = $true; detail = $null }
                    }
                    $lastErr = $_.Exception.Message
                }
            }
            throw "無法讀取產品詳細資訊（$lastErr）"
        }
        # ── MO00 住院醫師自動掛名 ──
        'GET /api/mo00/state' {
            $cfg = Load-Mo00Config $Dir
            $alloc = Build-Mo00Allocation $Dir
            return [ordered]@{ ok = $true; config = $cfg; allocation = $alloc }
        }
        'POST /api/mo00/config' {
            $b = Read-Body $Ctx
            if (-not $b.vsGroups -or -not $b.residents) { throw '設定格式不完整' }
            Save-Mo00Config $Dir $b
            $alloc = Build-Mo00Allocation $Dir
            return [ordered]@{ ok = $true; config = $b; allocation = $alloc }
        }
        'POST /api/mo00/reset' {
            $def = Get-Mo00DefaultConfig $Dir
            Save-Mo00Config $Dir $def
            $alloc = Build-Mo00Allocation $Dir
            return [ordered]@{ ok = $true; config = $def; allocation = $alloc }
        }
        'POST /api/mo00/scan' {
            $alloc = Invoke-Mo00Scan $Dir
            return [ordered]@{ ok = $true; allocation = $alloc }
        }
        'POST /api/mo00/fill' {
            if (Test-TaskRunning) { throw "「$($Task.Name)」正在執行，請等它結束後再進行 MO00 自動填寫。" }
            return (Invoke-Mo00Fill $Dir)
        }
        'POST /api/ping' { return @{ ok = $true } }
        'GET /api/user' { return (Get-CurrentUser) }
        # 背景更新（update.ps1）用：先問能不能更新，更新完再請這裡自己重新啟動
        'GET /api/busy' { return @{ busy = [bool](Test-TaskRunning); window = [bool]($WindowSeen -and ((Get-Date) - $WindowSeen).TotalSeconds -lt 30) } }
        'POST /api/restart' { $script:RestartSilent = $true; $script:RestartRequested = $true; return @{ ok = $true } }
        'GET /api/task' {
            $script:CtlNow = try { ([IO.File]::ReadAllText($ControlFile)).Trim() } catch { '' }
            $pos = 0L; [void][long]::TryParse($Ctx.Request.QueryString['pos'], [ref]$pos)
            $r = Read-TaskLines $pos
            return [ordered]@{ name = $(if ($Task) { $Task.Name } else { '' }); pt = $(if ($Task) { $Task.Pt } else { $null }); running = [bool](Test-TaskRunning); ctl = $CtlNow; pos = $r.Pos; lines = @($r.Lines) }
        }
        'POST /api/task' {
            $b = Read-Body $Ctx
            switch ([string]$b.kind) {
                'overtime' {
                    $a = if ($b.action -eq 'Apply') { 'Apply' } else { 'Preview' }
                    $extra = ''
                    $qy = 0; $qm = 0
                    if ($b.year)  { [void][int]::TryParse([string]$b.year,  [ref]$qy) }
                    if ($b.month) { [void][int]::TryParse([string]$b.month, [ref]$qm) }
                    if ($qy -ge 2000 -and $qy -le 2100 -and $qm -ge 1 -and $qm -le 12) {
                        $extra += " -Year $qy -Month $qm"
                    }
                    $emp = Get-OtEmpNo
                    if ($a -eq 'Apply') {   # 只能申請剛才讀過、核對過的那一份班表
                        if (-not $ScheduleMonth) { throw '還沒讀取班表，請先按「讀取班表」並核對。' }
                        if ($qy -and ($ScheduleMonth.Year -ne $qy -or $ScheduleMonth.Month -ne $qm)) { throw ('選的是 {0}/{1:D2}，但讀取的班表是 {2}/{3:D2}，沒有執行。請重新按「讀取班表」。' -f $qy, $qm, $ScheduleMonth.Year, $ScheduleMonth.Month) }
                        if ($emp -ne $ScheduleEmp) { throw "員工編號已改成 $(if ($emp) { $emp } else { '空白' })，跟讀取班表時不同，沒有執行。請重新按「讀取班表」。" }
                    }
                    else { $script:ScheduleEmp = $emp }
                    if ($a -eq 'Apply') {   # 已經讀過班表：直接用，不再重讀
                        $sf = Join-Path $WorkDir 'schedule.json'
                        $json = ConvertTo-Json -Compress -InputObject @{ Year = $ScheduleMonth.Year; Month = $ScheduleMonth.Month
                            Rows = @($Schedule.GetEnumerator() | Sort-Object Key | ForEach-Object { @{ D = $_.Key; C = $_.Value } }) }
                        [IO.File]::WriteAllText($sf, $json, $Utf8); $extra += " -ScheduleFile `"$sf`""
                    }
                    Start-Task '值班加班申請' 'tasks\overtime.ps1' "-Action $a$extra"
                }
                'schedule' { $script:ScheduleEmp = Get-OtEmpNo; Start-Task '讀取班表' 'tasks\overtime.ps1' '-Action Schedule' }
                'admission' {
                    # 送出前再讀一次病人，而且要跟網頁確認框顯示的是同一位，避免貼錯人
                    $pt = @(Get-AdmPatients)[0]
                    if (-not $pt) { throw 'MO00 沒有開在病人的「入院記錄」' }
                    if ([string]$pt.Chart -ne [string]$b.chart) { throw "MO00 現在是另一位病人（$($pt.Label)），沒有貼。請重新確認。" }
                    $data = [ordered]@{ TargetHwnd = $pt.H; Chart = $pt.Chart }
                    foreach ($k in $AdmFieldNames.Keys) { $data[$k] = ([string]$b.fields.$k) -replace "`r?`n", "`r`n" }
                    foreach ($k in 'DrugImport', 'NurseVitals', 'Nutrition', 'LabImport', 'ReportImport', 'DifficultIntubation') { $data[$k] = [bool]$b.options.$k }
                    $file = Join-Path $WorkDir ('admission-{0}.json' -f [guid]::NewGuid().ToString('N'))
                    [IO.File]::WriteAllText($file, (ConvertTo-Json ([pscustomobject]$data)), $Utf8)
                    try { Start-Task '入院記錄' 'tasks\admission.ps1' "-DataFile `"$file`"" } catch { Remove-Item $file -Force -ErrorAction SilentlyContinue; throw }
                }
                'collect' {
                    # 收集給 AI 的病人資料：提示詞由網頁組好傳來，優先透過 HIS Bridge 抓完整資料，失敗再退回 UI 自動化
                    $file = Join-Path $WorkDir 'collect-prompt.txt'
                    [IO.File]::WriteAllText($file, [string]$b.prompt, $Utf8)
                    $cStr = ([string]$b.chart).Trim()
                    if ($cStr -and $cStr -notmatch '^[0-9A-Za-z_-]+$') { throw '病歷號格式不正確' }
                    $chartArg = if ($cStr) { " -Chart `"$cStr`"" } else { '' }
                    Start-Task '收集病人資料' 'tasks\collect.ps1' "-PromptFile `"$file`"$chartArg"
                    $Task.Pt = [ordered]@{ chart = $cStr; label = [string]$b.label }   # 記下是替哪一位病人做的，匯入時網頁拿來比對
                }
                'genlab' {
                    # 院內 AI：優先透過 HIS Bridge 抓完整資料（Lab+Image/病理+OR+OS21+護理評估）並直連 GMR 生成；HIS Bridge 未開才退回舊版流程
                    $cStr = ([string]$b.chart).Trim()
                    if ($cStr -and $cStr -notmatch '^[0-9A-Za-z_-]+$') { throw '病歷號格式不正確' }
                    $chartArg = if ($cStr) { " -Chart `"$cStr`"" } else { '' }
                    $promptArg = ''
                    if ($b.prompt) {
                        $pf = Join-Path $WorkDir 'genlab-prompt.txt'
                        [IO.File]::WriteAllText($pf, [string]$b.prompt, $Utf8)
                        $promptArg = " -PromptFile `"$pf`""
                    }
                    Assert-NoTask; Remove-Item $AdmResultFile -Force -ErrorAction SilentlyContinue
                    Start-Task '院內 AI 產生' 'tasks\collect.ps1' "-GenLab$chartArg$promptArg"
                    $Task.Pt = [ordered]@{ chart = $cStr; label = [string]$b.label }
                }
                'surgery' {
                    Assert-NoTask
                    $steps = @(@($b.job.steps) | Where-Object { $_ -in 'form1', 'form2', 'form3', 'form4', 'form6', 'ns51' })
                    if (-not $steps.Count) { throw '請至少勾選一個步驟' }
                    if (-not ([string]$b.job.zhDiagnosis).Trim() -or -not ([string]$b.job.zhProcedure).Trim()) { throw '中文診斷與術式不可空白' }
                    $b.job.steps = $steps
                    if ('form4' -in $steps -and [string]$b.job.site -notin '左側', '右側', '雙側', '無左右側之分') { throw '請先選擇手術部位' }
                    if (($steps | Where-Object { $_ -in 'form3', 'form4' }) -and -not [string]$b.job.anesthesiaKey) { throw '請先選擇麻醉方式' }
                    $file = Join-Path $WorkDir 'surgery-job.json'
                    Remove-Item (Join-Path $WorkDir 'surgery-cmd.txt') -Force -ErrorAction SilentlyContinue
                    [IO.File]::WriteAllText($file, (ConvertTo-Json $b.job -Depth 6), $Utf8)
                    try { Start-Task '手術表單' 'tasks\surgery.ps1' '' } catch { Remove-Item $file -Force -ErrorAction SilentlyContinue; throw }
                    [EscWatch]::ControlFile = $null   # 這個工作大多在等使用者操作醫院程式，Esc 要留給醫院程式用
                }
                default { throw '不認得的工作' }
            }
            return @{ ok = $true }
        }
        'POST /api/task/control' {
            $v = [string](Read-Body $Ctx).value
            if ($v -notin 'run', 'pause', 'stop') { throw '不認得的控制' }
            [IO.File]::WriteAllText($ControlFile, $v)
            if ($v -eq 'stop' -and $Task -and $Task.Name -in $BackgroundTasks -and (Test-TaskRunning)) { Stop-BackgroundTask }
            return @{ ok = $true }
        }
        'POST /api/schedule/export' {
            if (-not $ScheduleMonth) { throw '還沒讀取班表' }
            $out = Join-Path (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path ('班表_{0}-{1:D2}.csv' -f ($ScheduleMonth.Year - 1911), $ScheduleMonth.Month)
            Get-ScheduleRows | ForEach-Object { [pscustomobject]@{ 日期 = $_.date; 星期 = $_.wd; 班別 = $_.code; 值班 = $(if ($_.oncall) { '值班' } else { '' }); 說明 = $_.text } } |
                Export-Csv $out -NoTypeInformation -Encoding UTF8
            Start-Process explorer.exe "/select,`"$out`""
            return @{ path = $out }
        }
        'GET /api/adm/patients' { return , @(Get-AdmPatients | ForEach-Object { [ordered]@{ chart = $_.Chart; name = $_.Name; label = $_.Label } }) }   # 逗號：空陣列也要回傳成 []
        'POST /api/adm/import' {
            if ([string](Read-Body $Ctx).source -eq 'genlab') {   # 院內 AI 的結果在暫存檔，不經過剪貼簿
                if (-not (Test-Path $AdmResultFile)) { throw '找不到院內 AI 的結果' }
                $text = [IO.File]::ReadAllText($AdmResultFile, $Utf8)
                $found = Import-AdmText $text
                Remove-Item $AdmResultFile -Force -ErrorAction SilentlyContinue
                return $(if ($found.Count) { @{ found = $found } } else { @{ found = $null; text = $text } })
            }
            $text = ''; try { $text = [System.Windows.Forms.Clipboard]::GetText() } catch {}   # 伺服器是 -STA，可以直接讀剪貼簿
            if (-not $text.Trim()) { throw '剪貼簿沒有文字' }
            $found = Import-AdmText $text
            if (-not $found.Count) { throw '剪貼簿的文字裡找不到「主訴」「現病史」這類標題' }
            return $found
        }
        'POST /api/settings' { Set-SettingsFrom (Read-Body $Ctx); return $Settings }
        'POST /api/open' { Open-Thing ([string](Read-Body $Ctx).what); return @{ ok = $true } }
        'POST /api/pipsize' {
            $b = Read-Body $Ctx
            $sz = [AppFront]::Resize(0, [int]$b.w, [int]$b.h)
            if ($sz -eq 'notfound') {
                $cp = Get-CimInstance Win32_Process -Filter "Name='chrome.exe' OR Name='msedge.exe'" | Where-Object { $_.CommandLine -like "*$ChromeProfile*" -and $_.CommandLine -notlike '*--type=*' } | Select-Object -First 1
                if ($cp) { $sz = [AppFront]::Resize([uint32]$cp.ProcessId, [int]$b.w, [int]$b.h) }
            }
            Write-ServerLog "懸浮視窗改大小：$sz"
            return @{ ok = ($sz -ne 'notfound'); size = $sz }
        }
        'POST /api/front' { return @{ ok = ([AppFront]::Front('Synaphis Desktop') -or [AppFront]::Front('童童醫師助手')) } }
        'POST /api/update/check' { return (Get-UpdateCheck) }
        'GET /api/update/peek' { return (Get-UpdatePeek) }
        'POST /api/update/apply' {
            if (Test-TaskRunning) { throw '有工作在執行，請等它結束再更新' }
            $oldSha = (Get-VersionInfo).sha
            Invoke-Update '-Apply'
            $info = Get-VersionInfo
            if ($info.sha -and $info.sha -ne $oldSha) {
                $script:RestartRequested = $true
                $info['restarted'] = $true
            }
            return $info
        }
        'POST /api/update/rollback' {
            if (Test-TaskRunning) { throw '有工作在執行，請等它結束再還原' }
            $oldSha = (Get-VersionInfo).sha
            Invoke-Update '-Rollback'
            $info = Get-VersionInfo
            if ($info.sha -and $info.sha -ne $oldSha) {
                $script:RestartRequested = $true
                $info['restarted'] = $true
            }
            return $info
        }
        'POST /api/update/auto' {
            $on = [bool](Read-Body $Ctx).on
            if ($on) {
                Remove-Item $AutoUpdDisabledFile -Force -ErrorAction SilentlyContinue
                Invoke-Update '-Install' 30
            } else {
                New-Item -ItemType Directory -Force $UpdDir | Out-Null
                [IO.File]::WriteAllText($AutoUpdDisabledFile, 'disabled', $Utf8)
                Invoke-Update '-Uninstall' 30
            }
            $script:AutoUpdOn = $null
            return (Get-VersionInfo)
        }
        'POST /api/ocr/toggle' {
            $on = [bool](Read-Body $Ctx).on
            return (Set-OcrCopyEnabled $on)
        }
        'POST /api/ocr/config' {
            $b = Read-Body $Ctx
            return (Set-OcrCopyTargets ([string]$b.targets))
        }
        'POST /api/pmenu/restart' {
            $null = Invoke-RestartPmenu
            return [ordered]@{ ok = $true; pmenu = (Get-PmenuState) }
        }
        'POST /api/pmenu/overlay' {
            $on = [bool](Read-Body $Ctx).on
            return (Set-PmenuOverlayEnabled $on)
        }
    }
    $null
}

# ── 啟動 ──
# 固定 port：Chrome 的通知權限、懸浮視窗、主題和版面設定都是跟著網址（含 port）記的，port 每次不同就每次都要重設。
# 已被占用（例如開了兩個童童醫師助手）才改用隨機 port
# 重新啟動時沿用原本的通關碼，還開著的視窗才能自己連回來（只認兩分鐘內、上一個小幫手留的）
$RestartFile = Join-Path $env:TEMP '童童醫師助手-restart.json'
function Get-StartToken {
    $new = [guid]::NewGuid().ToString('N')
    if (-not (Test-Path $RestartFile)) { return $new }
    try {
        $rs = [IO.File]::ReadAllText($RestartFile, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if (((Get-Date) - (Get-Item $RestartFile).LastWriteTime).TotalSeconds -lt 120 -and $rs.token -match '^[0-9a-f]{32}$') { return $rs.token }
        Write-ServerLog '上次留下的通關碼過期或格式不對，改用新的；重新啟動前就開著的視窗要關掉再開'
    } catch { Write-ServerLog "讀不到上次留下的通關碼，改用新的；重新啟動前就開著的視窗要關掉再開（$($_.Exception.Message)）" }
    finally { Remove-Item $RestartFile -Force -ErrorAction SilentlyContinue }
    $new
}
function Save-RestartToken {
    try { [IO.File]::WriteAllText($RestartFile, (ConvertTo-Json -Compress @{ token = $Token }), $Utf8) }
    catch { Write-ServerLog "通關碼沒有存成功，開著的視窗重新啟動後連不回來，要關掉再開（$($_.Exception.Message)）" }
}
$Token = Get-StartToken
$ChromeProfile = Join-Path $Dir 'data\chrome'   # 童童醫師助手自己的 Chrome 設定檔（放程式資料夾的 data\：不進 GitHub、更新不會蓋掉）
[void][AppFront]::SetProcessDPIAware()
[EscWatch]::LogFile = $ServerLog; [EscWatch]::Start()
$Port = 47616
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$Port/")
try { $listener.Start() } catch {
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $Port = $probe.LocalEndpoint.Port; $probe.Stop()
    $listener = New-Object System.Net.HttpListener
    $listener.Prefixes.Add("http://127.0.0.1:$Port/")
    $listener.Start()
}
$HostOk = "127.0.0.1:$Port"
$Url = "http://127.0.0.1:$Port/?t=$Token"
$IndexFile = Join-Path $PSScriptRoot 'index.html'
try { [IO.File]::WriteAllText($ActiveFile, (ConvertTo-Json -Compress @{ pid = $PID; port = $Port; token = $Token }), $Utf8) } catch { Write-ServerLog "寫不進 $ActiveFile，背景更新會不知道小幫手正在使用：$($_.Exception.Message)" }

# 自己結束或重新啟動才刪。意外關掉（例如登出 Windows 又取消）要留著，背景更新（update.ps1）看到才會把小幫手叫回來
function Clear-ActiveFile {
    if ($script:QuitRequested -or $script:RestartRequested -or $NoBrowser) { Remove-Item $ActiveFile -Force -ErrorAction SilentlyContinue }
}
function Open-AppWindow([string]$Page = '') {
    $targetUrl = if ($Page) { "$Url#$Page" } else { $Url }
    if (-not $Page -and ([AppFront]::Front('Synaphis Desktop') -or [AppFront]::Front('童童醫師助手'))) {
        try {
            $ico = Join-Path $Dir 'app.ico'
            if (-not [AppFront]::ApplyIcon('Synaphis Desktop', $ico)) { [void][AppFront]::ApplyIcon('童童醫師助手', $ico) }
        } catch {}
        return
    }
    $exe = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
             "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe") |
           Where-Object { Test-Path $_ } | Select-Object -First 1
    $profileDir = $ChromeProfile
    if ($exe) { Start-Process $exe "--user-data-dir=`"$profileDir`" --no-first-run --no-default-browser-check --app=$targetUrl --window-size=1120,780" } else { Start-Process $targetUrl }
}

# ── 系統匣（狀態欄）常駐圖示 ──
$script:QuitRequested = $false
$script:TrayIcon = $null
$script:TrayBootMenuItem = $null
$script:TrayRunspace = $null
if (-not $NoBrowser) {
    $trayIco = Join-Path $Dir 'tray.ico'
    $script:TrayState = [hashtable]::Synchronized(@{
        Quit = $false; Restart = $false; OpenPage = $null; ToggleBoot = $false; BootChecked = (Get-BootAutoStart)
        RestartPmenu = $false; PmenuOverlay = (Get-PmenuOverlayPref)
        PmenuAvatarPath = (Join-Path $Dir 'web\avatars\calm.png')
        IconPath = $(if (Test-Path $trayIco) { $trayIco } else { Join-Path $Dir 'app.ico' })
    })
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'STA'
    $rs.ThreadOptions = 'ReuseThread'
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('TrayState', $script:TrayState)
    $psTray = [powershell]::Create()
    $psTray.Runspace = $rs
    [void]$psTray.AddScript({
        Add-Type -AssemblyName System.Windows.Forms, System.Drawing
        $ni = New-Object System.Windows.Forms.NotifyIcon
        $ni.Text = 'Synaphis Desktop（點一下開啟）'
        if (Test-Path $TrayState.IconPath) { $ni.Icon = New-Object System.Drawing.Icon($TrayState.IconPath, [System.Windows.Forms.SystemInformation]::SmallIconSize) }
        else { $ni.Icon = [System.Drawing.SystemIcons]::Application }

        $menu = New-Object System.Windows.Forms.ContextMenuStrip
        $miOpen = $menu.Items.Add('開啟 Synaphis Desktop')
        $miOpen.Font = New-Object System.Drawing.Font($miOpen.Font, [System.Drawing.FontStyle]::Bold)
        $miOpen.Add_Click({ $TrayState.OpenPage = '' })

        [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
        $miWork = $menu.Items.Add('值班加班申請'); $miWork.Add_Click({ $TrayState.OpenPage = 'work' })
        $miAdm  = $menu.Items.Add('入院記錄');     $miAdm.Add_Click({ $TrayState.OpenPage = 'adm' })
        $miMo00 = $menu.Items.Add('住院醫師掛名 (MO00)'); $miMo00.Add_Click({ $TrayState.OpenPage = 'mo00' })
        $miCdp  = $menu.Items.Add('作業填寫 (CDP)'); $miCdp.Add_Click({ $TrayState.OpenPage = 'cdp' })

        [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
        $miPmenu = $menu.Items.Add('重開 PMENU（更換使用者）')
        $miPmenu.Add_Click({ $TrayState.RestartPmenu = $true })

        [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
        $miBoot = New-Object System.Windows.Forms.ToolStripMenuItem '開機自動啟動'
        $miBoot.CheckOnClick = $true
        $miBoot.Checked = [bool]$TrayState.BootChecked
        $miBoot.Add_Click({ $TrayState.BootChecked = $miBoot.Checked; $TrayState.ToggleBoot = $true })
        [void]$menu.Items.Add($miBoot)

        $miRestart = $menu.Items.Add('重新啟動 Synaphis Desktop')
        $miRestart.Add_Click({ $TrayState.Restart = $true; [System.Windows.Forms.Application]::ExitThread() })

        $miExit = $menu.Items.Add('結束 Synaphis Desktop')
        $miExit.Add_Click({ $TrayState.Quit = $true; [System.Windows.Forms.Application]::ExitThread() })

        $ni.ContextMenuStrip = $menu
        $ni.Add_MouseClick({
            param($s, $e)
            if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { $TrayState.OpenPage = '' }
        })
        $ni.Visible = $true

        $pmenuBtn = New-Object PmenuBtnForm
        $pmenuBtn.LoadAvatar([string]$TrayState.PmenuAvatarPath)
        $pmenuBtn.OnRestartClick = [System.Action]{ $TrayState.RestartPmenu = $true }

        $tmr = New-Object System.Windows.Forms.Timer
        $tmr.Interval = 180
        $tmr.Add_Tick({
            if ($miBoot.Checked -ne [bool]$TrayState.BootChecked) { $miBoot.Checked = [bool]$TrayState.BootChecked }
            try { $pmenuBtn.Sync([bool]$TrayState.PmenuOverlay) } catch {}
            if ($TrayState.Quit -or $TrayState.Restart) {
                $tmr.Stop()
                try { $pmenuBtn.HideOverlay(); $pmenuBtn.Dispose() } catch {}
                $ni.Visible = $false; $ni.Dispose(); [System.Windows.Forms.Application]::ExitThread()
            }
        })
        $tmr.Start()
        [System.Windows.Forms.Application]::Run()
        try { $pmenuBtn.HideOverlay(); $pmenuBtn.Dispose() } catch {}
        $ni.Visible = $false; $ni.Dispose()
    })
    $script:TrayAsync = $psTray.BeginInvoke()
    $script:TrayPs = $psTray
    $script:TrayRunspace = $rs
}

if ($NoBrowser) { Write-Host $Url }
elseif (-not $TrayOnly) { Open-AppWindow }

Write-ServerLog "啟動（PID $PID，port $Port，TrayOnly=$TrayOnly）"

# ── 內建 HIS Bridge（純本機 127.0.0.1:8080，免 Tailscale；若本機已有獨立版則直接共用） ──
$script:EmbeddedBridgeProc = $null
$script:EmbeddedBridgeStartAt = $null
function Test-LocalHisBridge {
    try {
        $probe = [System.Net.HttpWebRequest]::Create('http://127.0.0.1:8080/api/auth')
        $probe.Proxy = $null; $probe.Timeout = 400; $probe.ReadWriteTimeout = 400
        $resp = $probe.GetResponse(); $resp.Close()
        return $true
    } catch { return $false }
}
function Wait-EmbeddedHisBridgeReady {
    if (-not $script:EmbeddedBridgeProc -or -not $script:EmbeddedBridgeStartAt) { return }
    if (((Get-Date) - $script:EmbeddedBridgeStartAt).TotalSeconds -gt 8) { return }
    if ($script:EmbeddedBridgeProc.HasExited) { return }
    for ($i = 0; $i -lt 16; $i++) {
        if (Test-LocalHisBridge) { return }
        if ($script:EmbeddedBridgeProc.HasExited) { return }
        Start-Sleep -Milliseconds 250
    }
}
function Start-EmbeddedHisBridge {
    $bridgeScript = Join-Path $Dir 'his-bridge\Start-EmbeddedBridge.ps1'
    if (-not (Test-Path $bridgeScript)) { return }
    if (Test-LocalHisBridge) {
        Write-ServerLog '偵測到本機 127.0.0.1:8080 已有 HIS Bridge，直接共用'
        return
    }
    try {
        $bArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$bridgeScript`"", '-Port', '8080', '-ParentPid', "$PID")
        $script:EmbeddedBridgeProc = Start-Process -FilePath 'powershell.exe' -ArgumentList $bArgs -WindowStyle Hidden -PassThru
        $script:EmbeddedBridgeStartAt = Get-Date
        Write-ServerLog "已於背景啟動內建 HIS Bridge（127.0.0.1:8080，PID $($script:EmbeddedBridgeProc.Id)）"
    } catch {
        Write-ServerLog "啟動內建 HIS Bridge 失敗：$($_.Exception.Message)"
    }
}
Start-EmbeddedHisBridge

# 常駐狀態欄模式：視窗關掉不會結束伺服器，點擊系統匣圖示隨時秒開；僅在點「結束童童醫師助手」或 -NoBrowser 逾時時結束
$started = Get-Date; $lastSeen = $null; $byeAt = $null; $WindowSeen = $null; $script:RestartRequested = $false; $script:RestartSilent = $false
try {
    while ($true) {
        if ($script:RestartRequested -and -not (Test-TaskRunning)) { Write-ServerLog '更新完成，準備自動重啟'; return }
        $wait = $listener.GetContextAsync()
        while (-not $wait.Wait(350)) {
            try {
                $ico = Join-Path $Dir 'app.ico'
                if (-not [AppFront]::ApplyIcon('Synaphis Desktop', $ico)) { [void][AppFront]::ApplyIcon('童童醫師助手', $ico) }
            } catch {}
            if ($script:TrayState) {
                if ($null -ne $script:TrayState.OpenPage) {
                    $pg = [string]$script:TrayState.OpenPage
                    $script:TrayState.OpenPage = $null
                    try { Open-AppWindow $pg } catch { Write-ServerLog "從狀態欄開啟視窗失敗：$($_.Exception.Message)" }
                }
                if ($script:TrayState.ToggleBoot) {
                    $script:TrayState.ToggleBoot = $false
                    try { $script:TrayState.BootChecked = Set-BootAutoStart ([bool]$script:TrayState.BootChecked) } catch { Write-ServerLog "切換開機自動啟動失敗：$($_.Exception.Message)" }
                }
                if ($script:TrayState.RestartPmenu) {
                    $script:TrayState.RestartPmenu = $false
                    try { $null = Invoke-RestartPmenu -Interactive } catch { Write-ServerLog "重開 PMENU 失敗：$($_.Exception.Message)" }
                }
                if ($script:TrayState.Restart) { $script:RestartRequested = $true }
                if ($script:TrayState.Quit) { $script:QuitRequested = $true }
            }
            if ($script:RestartRequested -and -not (Test-TaskRunning)) { Write-ServerLog '重新啟動：使用者從狀態欄重啟'; return }
            if ($script:QuitRequested -and -not (Test-TaskRunning)) { Write-ServerLog '結束：使用者從狀態欄關閉'; return }
            if ($NoBrowser) {
                $now = Get-Date
                $reason = if ($byeAt -and ($now - $byeAt).TotalSeconds -gt 5) { '視窗已關閉' }
                          elseif ($lastSeen -and ($now - $lastSeen).TotalMinutes -gt 10) { '10 分鐘沒有心跳' }
                          elseif (-not $lastSeen -and ($now - $started).TotalMinutes -gt 2) { '開了 2 分鐘都沒有連上' }
                if ($reason -and -not (Test-TaskRunning)) { Write-ServerLog "結束：$reason"; return }
            }
        }
        try { $ctx = $wait.Result } catch { Write-ServerLog "接收請求失敗：$($_.Exception.Message)"; continue }
        try {
            $req = $ctx.Request
            $path = $req.Url.AbsolutePath
            if ($req.Headers['Host'] -ne $HostOk) { Send $ctx 403 '' 'text/plain'; continue }   # 擋 DNS rebinding
            if ($path -eq '/' -and $req.HttpMethod -eq 'GET') {
                if ($req.QueryString['t'] -ne $Token) { Send $ctx 403 '請點「Synaphis Desktop.cmd」或「童童醫師助手.cmd」開啟。' 'text/plain; charset=utf-8'; continue }
                Send $ctx 200 ([IO.File]::ReadAllBytes($IndexFile)) 'text/html; charset=utf-8'; continue
            }
            if ($path -eq '/favicon.ico' -and $req.HttpMethod -eq 'GET') {
                $ic = Join-Path $Dir 'app.ico'
                if (Test-Path $ic) { Send $ctx 200 ([IO.File]::ReadAllBytes($ic)) 'image/x-icon' } else { Send $ctx 404 '' 'text/plain' }
                continue
            }
            if (($path -eq '/icon-128.png' -or $path -eq '/icon-256.png' -or $path -eq '/synaphis-pro.png' -or $path -eq '/synaphis-mascot.webp') -and $req.HttpMethod -eq 'GET') {
                $asset = Join-Path $Dir ("web\" + $path.TrimStart('/'))
                $mime = if ($path -like '*.webp') { 'image/webp' } else { 'image/png' }
                if (Test-Path $asset) { Send $ctx 200 ([IO.File]::ReadAllBytes($asset)) $mime } else { Send $ctx 404 '' 'text/plain' }
                continue
            }
            if ($path -match '^/avatars/(base|calm|smile|wink|thinking|surprised|sleepy|sparkle|question|sweat|ok)\.png$' -and $req.HttpMethod -eq 'GET') {
                $av = Join-Path $Dir ("web\" + ($path.TrimStart('/') -replace '/', '\'))
                if (Test-Path $av) { Send $ctx 200 ([IO.File]::ReadAllBytes($av)) 'image/png' } else { Send $ctx 404 '' 'text/plain' }
                continue
            }
            if (($path -eq '/vendor/gsap.min.js' -or $path -eq '/vendor/motion.min.js') -and $req.HttpMethod -eq 'GET') {
                $js = Join-Path $Dir ("web\" + ($path.TrimStart('/') -replace '/', '\'))
                if (Test-Path $js) { Send $ctx 200 ([IO.File]::ReadAllBytes($js)) 'application/javascript; charset=utf-8' } else { Send $ctx 404 '' 'text/plain' }
                continue
            }
            if ($path -eq '/install.html' -and $req.HttpMethod -eq 'GET') {
                if ($req.QueryString['t'] -ne $Token) { Send $ctx 403 '請從 Synaphis Desktop 開啟。' 'text/plain; charset=utf-8'; continue }
                Send $ctx 200 ([IO.File]::ReadAllBytes((Join-Path $Dir 'extension\install.html'))) 'text/html; charset=utf-8'; continue
            }
            if ($path -notlike '/api/*') { Send $ctx 404 '' 'text/plain'; continue }
            # 視窗關掉時網頁用 sendBeacon 通知；它不能帶自訂標頭，所以這一個用網址上的通關碼
            if ($path -eq '/api/bye' -and $req.HttpMethod -eq 'POST' -and $req.QueryString['t'] -eq $Token) { $byeAt = Get-Date; $WindowSeen = $null; Send $ctx 200 @{ ok = $true }; continue }
            # 別的網頁不能呼叫：要帶自訂標頭（跨網站會被瀏覽器的預檢擋下，伺服器也不回 CORS）
            if ($req.Headers['X-Token'] -ne $Token) { Send $ctx 403 @{ error = '通關碼不對' }; continue }
            if ($path -notin '/api/busy', '/api/restart') { $WindowSeen = Get-Date }   # 有視窗在用
            $lastSeen = Get-Date; $byeAt = $null   # 重新整理後的新請求：取消剛才的關閉通知
            $res = Invoke-Api $ctx "$($req.HttpMethod) $path"
            if ($null -eq $res) { Send $ctx 404 @{ error = '沒有這個功能' } } else { Send $ctx 200 $res }
        } catch {
            if ($ctx.Request.Url.AbsolutePath -eq '/api/state') { Write-ServerLog "讀取狀態失敗：$($_.Exception.Message)" }
            try { Send $ctx 400 @{ error = $_.Exception.Message } } catch {}
        } finally { $lastSeen = if ($lastSeen) { Get-Date } else { $null } }   # 長的請求（更新、讀病人）做完才開始算閒置
    }
} catch {
    Write-ServerLog "意外結束：$($_.Exception.Message)"; throw
} finally {
    if ($script:TrayState) { $script:TrayState.Quit = $true }
    if ($script:TrayAsync) {
        for ($i = 0; $i -lt 16 -and -not $script:TrayAsync.IsCompleted; $i++) { Start-Sleep -Milliseconds 50 }
    }
    if ($script:TrayPs) { try { $script:TrayPs.Dispose() } catch {} }
    if ($script:TrayRunspace) { try { $script:TrayRunspace.Close(); $script:TrayRunspace.Dispose() } catch {} }
    try { $listener.Stop() } catch {}
    if ($script:EmbeddedBridgeProc) {
        try {
            if (-not $script:EmbeddedBridgeProc.HasExited) {
                Stop-Process -Id $script:EmbeddedBridgeProc.Id -Force -ErrorAction SilentlyContinue
                $null = $script:EmbeddedBridgeProc.WaitForExit(1500)
            }
        } catch {}
    }
    if (Test-TaskRunning) {
        [IO.File]::WriteAllText($ControlFile, 'stop')
        if (-not $Task.Proc.WaitForExit(5000)) { try { $Task.Proc.Kill() } catch {} }
    }
    Clear-ActiveFile
    Remove-Item $WorkDir -Recurse -Force -ErrorAction SilentlyContinue
    try { $TrayMutex.ReleaseMutex(); $TrayMutex.Dispose() } catch {}
    if ($script:RestartRequested) {
        $vbs = Join-Path $Dir 'tray-launch.vbs'
        Save-RestartToken
        $silent = if ($script:RestartSilent) { ' -TrayOnly' } else { '' }   # 背景更新：不另外開視窗
        if (Test-Path $vbs) { Start-Process -FilePath 'wscript.exe' -ArgumentList "`"$vbs`"$silent" -WindowStyle Hidden }
    }
}
