# Win32 automation helpers for OSCLIENT (OS99), MOCPTCLI (Consent Forms), and NS51 (Self-Pay)

if (-not ('Os99Win32' -as [type])) {
    $cs = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

public class Os99CtrlInfo
{
    public IntPtr Hwnd;
    public string ClassName;
    public string Text;
    public int Left;
    public int Top;
    public int Width;
    public int Height;
    public int Checked;
    public bool Visible;
}

public static class Os99Win32
{
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr hWndParent, EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Auto)] public static extern IntPtr FindWindow(string lpClassName, string lpWindowName);
    [DllImport("user32.dll", CharSet = CharSet.Auto)] public static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);
    [DllImport("user32.dll", CharSet = CharSet.Auto)] public static extern IntPtr SendMessage(IntPtr hWnd, uint Msg, IntPtr wParam, StringBuilder lParam);
    [DllImport("user32.dll", CharSet = CharSet.Auto)] public static extern IntPtr SendMessage(IntPtr hWnd, uint Msg, IntPtr wParam, string lParam);
    [DllImport("user32.dll", CharSet = CharSet.Auto)] public static extern IntPtr SendMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Auto)] public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, int dx, int dy, uint dwData, UIntPtr dwExtraInfo);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr hWnd, ref POINT lpPoint);
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr hWnd);

    [DllImport("kernel32.dll")] public static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll")] public static extern IntPtr VirtualAllocEx(IntPtr hProc, IntPtr addr, uint size, uint allocType, uint protect);
    [DllImport("kernel32.dll")] public static extern bool VirtualFreeEx(IntPtr hProc, IntPtr addr, uint size, uint freeType);
    [DllImport("kernel32.dll")] public static extern bool ReadProcessMemory(IntPtr hProc, IntPtr baseAddr, byte[] buf, uint size, out IntPtr read);
    [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr h);

    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }

    public const uint WM_SETTEXT = 0x000C;
    public const uint WM_GETTEXT = 0x000D;
    public const uint WM_KEYDOWN = 0x0100;
    public const uint WM_KEYUP   = 0x0101;
    public const uint WM_CHAR    = 0x0102;
    public const uint WM_COMMAND = 0x0111;
    public const uint WM_PASTE   = 0x0302;
    public const uint WM_CLEAR   = 0x0303;
    public const uint EM_GETSEL  = 0x00B0;
    public const uint EM_SETSEL  = 0x00B1;
    public const uint BM_GETCHECK = 0x00F0;
    public const uint BM_CLICK    = 0x00F5;
    public const uint TB_BUTTONCOUNT = 0x0418;
    public const uint TB_GETBUTTON   = 0x0417;
    public const uint TB_GETITEMRECT = 0x041D;

    public static string GetClass(IntPtr h)
    {
        var sb = new StringBuilder(256);
        GetClassName(h, sb, sb.Capacity);
        return sb.ToString();
    }

    public static string GetText(IntPtr h)
    {
        var sb = new StringBuilder(4096);
        SendMessage(h, WM_GETTEXT, (IntPtr)sb.Capacity, sb);
        return sb.ToString();
    }

    // IMPORTANT: anything that can fire a Delphi event (OnChange / OnClick) must be POSTED, never sent.
    // Inside a cross-process SendMessage the HIS cannot make DCOM calls and fails with
    // RPC_E_CANTCALLOUT_ININPUTSYNCCALL (0x8001010D).
    // Types the text via posted WM_CHAR, then waits until it reads back. Returns false on timeout.
    public static bool SetEditText(IntPtr h, string text)
    {
        string want = (text ?? "").Replace("\r\n", " ").Replace('\r', ' ').Replace('\n', ' ');
        PostMessage(h, EM_SETSEL, IntPtr.Zero, (IntPtr)(-1));
        if (want.Length == 0) PostMessage(h, WM_CLEAR, IntPtr.Zero, IntPtr.Zero);
        foreach (char c in want) PostMessage(h, WM_CHAR, (IntPtr)c, (IntPtr)1);
        DateTime end = DateTime.UtcNow.AddMilliseconds(8000);
        while (DateTime.UtcNow < end)
        {
            Thread.Sleep(40);
            if (GetText(h) == want) return true;
        }
        return false;
    }

    // Pastes one whole field at once (posted WM_PASTE), confirms it, then gives the clipboard back.
    // Falls back to typing when the clipboard holds something we could not restore, or the paste does not read back.
    public static bool PasteEditText(IntPtr h, string text)
    {
        string want = (text ?? "").Replace("\r\n", " ").Replace('\r', ' ').Replace('\n', ' ');
        if (want.Length > 0 && TryPaste(h, want)) return true;
        return SetEditText(h, want);
    }

    // Multi-line version: focuses the memo with a posted click (no real mouse movement) and replaces everything.
    // If the form swallows Enter while typing, retries with a line feed.
    public static bool SetMemoText(IntPtr h, string text)
    {
        string want = (text ?? "").Replace("\r\n", "\n").Replace('\r', '\n').TrimEnd();
        if (want.Length == 0) return false;
        PostMessage(h, 0x0201, (IntPtr)1, (IntPtr)0x00050005); // WM_LBUTTONDOWN
        PostMessage(h, 0x0202, IntPtr.Zero, (IntPtr)0x00050005); // WM_LBUTTONUP
        if (TryPaste(h, want)) return true;
        foreach (char newline in new[] { '\r', '\n' })
        {
            PostMessage(h, EM_SETSEL, IntPtr.Zero, (IntPtr)(-1));
            foreach (char c in want) PostMessage(h, WM_CHAR, (IntPtr)(c == '\n' ? newline : c), (IntPtr)1);
            if (WaitForText(h, want, 8000)) return true;
            if (want.IndexOf('\n') < 0) break;
        }
        return false;
    }

    private static bool WaitForText(IntPtr h, string want, int timeoutMs)
    {
        DateTime end = DateTime.UtcNow.AddMilliseconds(timeoutMs);
        while (DateTime.UtcNow < end)
        {
            Thread.Sleep(50);
            if (GetText(h).Replace("\r\n", "\n").TrimEnd() == want.TrimEnd()) return true;
        }
        return false;
    }

    private static bool TryPaste(IntPtr h, string want)
    {
        bool ok = false;
        var t = new Thread(() =>
        {
            try
            {
                string saved = null;
                var cur = Clipboard.GetDataObject();
                if (cur != null && cur.GetFormats(false).Length > 0)
                {
                    if (!Clipboard.ContainsText()) return; // picture, files...: leave it alone
                    saved = Clipboard.GetText();
                }
                // Both formats: ANSI Delphi controls read CF_TEXT, whose automatic conversion depends on the keyboard language
                string crlf = want.Replace("\n", "\r\n");
                var data = new DataObject();
                data.SetData(DataFormats.UnicodeText, crlf);
                data.SetData(DataFormats.Text, crlf);
                Clipboard.SetDataObject(data, true, 10, 50);
                try
                {
                    PostMessage(h, EM_SETSEL, IntPtr.Zero, (IntPtr)(-1));
                    PostMessage(h, WM_PASTE, IntPtr.Zero, IntPtr.Zero);
                    ok = WaitForText(h, want, 4000);
                }
                finally
                {
                    if (string.IsNullOrEmpty(saved)) Clipboard.Clear();
                    else Clipboard.SetDataObject(saved, true, 10, 50);
                }
            }
            catch (ExternalException) { } // clipboard busy: caller types instead
        });
        t.SetApartmentState(ApartmentState.STA);
        t.Start();
        t.Join();
        return ok;
    }

    // Waits until the target has worked through everything already queued (e.g. an Enter-triggered query):
    // posts a harmless selection change and polls for its effect.
    public static bool WaitEditQueue(IntPtr h, string currentText, int timeoutMs)
    {
        PostMessage(h, EM_SETSEL, (IntPtr)1, (IntPtr)2);
        DateTime end = DateTime.UtcNow.AddMilliseconds(timeoutMs);
        while (DateTime.UtcNow < end)
        {
            long sel = SendMessage(h, EM_GETSEL, IntPtr.Zero, IntPtr.Zero).ToInt64();
            if ((sel & 0xFFFF) == 1 && ((sel >> 16) & 0xFFFF) == 2) return true;
            if (GetText(h) != currentText) return true; // the app itself changed the box after the query
            Thread.Sleep(50);
        }
        return false;
    }

    public static int GetCheck(IntPtr h)
    {
        return (int)SendMessage(h, BM_GETCHECK, IntPtr.Zero, IntPtr.Zero).ToInt64();
    }

    public static void ClickButton(IntPtr h)
    {
        PostMessage(h, BM_CLICK, IntPtr.Zero, IntPtr.Zero);
    }

    // Returns true when the control ends up in the wanted state.
    public static bool EnsureChecked(IntPtr h, bool wantChecked)
    {
        int cur = GetCheck(h);
        bool isChk = (cur == 1);
        if (isChk == wantChecked) return true;
        PostMessage(h, BM_CLICK, IntPtr.Zero, IntPtr.Zero); // posted, see SetEditText
        DateTime end = DateTime.UtcNow.AddMilliseconds(5000);
        while (DateTime.UtcNow < end)
        {
            Thread.Sleep(40);
            if ((GetCheck(h) == 1) == wantChecked) return true;
        }
        return false;
    }

    public static void BringToFront(IntPtr h)
    {
        if (h == IntPtr.Zero) return;
        if (IsIconic(h)) ShowWindow(h, 9); // SW_RESTORE
        SetForegroundWindow(h);
    }

    public static void ClickAt(int x, int y)
    {
        SetCursorPos(x, y);
        Thread.Sleep(40);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero); // LEFTDOWN
        Thread.Sleep(30);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero); // LEFTUP
        Thread.Sleep(60);
    }

    public static void SendEnter(IntPtr h)
    {
        PostMessage(h, WM_KEYDOWN, (IntPtr)0x0D, IntPtr.Zero);
        Thread.Sleep(30);
        PostMessage(h, WM_KEYUP, (IntPtr)0x0D, IntPtr.Zero);
    }

    public static List<IntPtr> FindTopWindowsByClass(string className, bool visibleOnly)
    {
        var list = new List<IntPtr>();
        EnumWindows((h, lp) =>
        {
            if (visibleOnly && !IsWindowVisible(h)) return true;
            if (GetClass(h) == className) list.Add(h);
            return true;
        }, IntPtr.Zero);
        return list;
    }

    public static List<Os99CtrlInfo> EnumChildren(IntPtr root, bool requireWsVisible)
    {
        var list = new List<Os99CtrlInfo>();
        if (root == IntPtr.Zero) return list;
        EnumChildWindows(root, (ch, lp) =>
        {
            int style = GetWindowLong(ch, -16);
            bool wsVis = (style & 0x10000000) != 0;
            if (requireWsVisible && !wsVis) return true;
            RECT r; GetWindowRect(ch, out r);
            string cls = GetClass(ch);
            int chk = 0;
            if (cls.Contains("CheckBox") || cls.Contains("RadioButton") || cls == "TGroupButton")
                chk = GetCheck(ch);
            list.Add(new Os99CtrlInfo
            {
                Hwnd = ch,
                ClassName = cls,
                Text = GetText(ch),
                Left = r.Left,
                Top = r.Top,
                Width = r.Right - r.Left,
                Height = r.Bottom - r.Top,
                Checked = chk,
                Visible = IsWindowVisible(ch)
            });
            return true;
        }, IntPtr.Zero);
        return list;
    }

    public static List<RECT> GetVisibleToolbarButtonRects(IntPtr tb)
    {
        var rects = new List<RECT>();
        uint pid; GetWindowThreadProcessId(tb, out pid);
        long cnt = SendMessage(tb, TB_BUTTONCOUNT, IntPtr.Zero, IntPtr.Zero).ToInt64();
        if (cnt <= 0 || cnt > 200) return rects;
        IntPtr hProc = OpenProcess(0x0008 | 0x0010 | 0x0020, false, pid);
        if (hProc == IntPtr.Zero) return rects;
        IntPtr mem = VirtualAllocEx(hProc, IntPtr.Zero, 512, 0x3000, 0x04);
        try
        {
            byte[] buf = new byte[64];
            IntPtr rd;
            for (int i = 0; i < cnt; i++)
            {
                SendMessage(tb, TB_GETBUTTON, (IntPtr)i, mem);
                ReadProcessMemory(hProc, mem, buf, 20, out rd);
                byte fsState = buf[8];
                if ((fsState & 0x08) != 0) continue; // TBSTATE_HIDDEN

                SendMessage(tb, TB_GETITEMRECT, (IntPtr)i, mem);
                ReadProcessMemory(hProc, mem, buf, 16, out rd);
                int l = BitConverter.ToInt32(buf, 0);
                int t = BitConverter.ToInt32(buf, 4);
                int r = BitConverter.ToInt32(buf, 8);
                int b = BitConverter.ToInt32(buf, 12);
                int w = r - l, h = b - t;
                if (w < 20 || h < 20 || h > 200) continue; // skip separators / invalid rects
                POINT p1 = new POINT { X = l, Y = t };
                ClientToScreen(tb, ref p1);
                rects.Add(new RECT { Left = p1.X, Top = p1.Y, Right = p1.X + w, Bottom = p1.Y + h });
            }
        }
        finally
        {
            VirtualFreeEx(hProc, mem, 0, 0x8000);
            CloseHandle(hProc);
        }
        return rects;
    }
}
'@
    Add-Type -TypeDefinition $cs -ReferencedAssemblies 'System.Windows.Forms'
}
