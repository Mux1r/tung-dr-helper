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
    public delegate bool PropEnumProcEx(IntPtr hWnd, IntPtr lpszString, IntPtr hData, UIntPtr dwData);

    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr hWndParent, EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Auto)] public static extern int EnumPropsEx(IntPtr hWnd, PropEnumProcEx lpEnumFunc, IntPtr lParam);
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
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, int dx, int dy, uint dwData, UIntPtr dwExtraInfo);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr hWnd, ref POINT lpPoint);
    [DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr hWnd, ref POINT lpPoint);
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr hWnd);

    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("kernel32.dll")] public static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll")] public static extern IntPtr VirtualAllocEx(IntPtr hProc, IntPtr addr, uint size, uint allocType, uint protect);
    [DllImport("kernel32.dll")] public static extern bool VirtualFreeEx(IntPtr hProc, IntPtr addr, uint size, uint freeType);
    [DllImport("kernel32.dll")] public static extern bool ReadProcessMemory(IntPtr hProc, IntPtr baseAddr, byte[] buf, uint size, out IntPtr read);
    [DllImport("kernel32.dll")] public static extern bool WriteProcessMemory(IntPtr hProc, IntPtr baseAddr, byte[] buf, uint size, out IntPtr written);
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

    static Os99Win32()
    {
        try { SetProcessDPIAware(); } catch { }
    }

    public static int GetWindowTop(IntPtr h)
    {
        if (h == IntPtr.Zero) return 0;
        RECT r;
        return GetWindowRect(h, out r) ? r.Top : 0;
    }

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
        IntPtr fg = GetForegroundWindow();
        uint pid;
        uint fgT = fg == IntPtr.Zero ? 0 : GetWindowThreadProcessId(fg, out pid);
        uint me = GetCurrentThreadId();
        bool att = fgT != 0 && fgT != me && AttachThreadInput(me, fgT, true);
        try { BringWindowToTop(h); SetForegroundWindow(h); }
        finally { if (att) AttachThreadInput(me, fgT, false); }
    }

    public static void PostClickClient(IntPtr h, int clientX, int clientY)
    {
        if (h == IntPtr.Zero) return;
        IntPtr lp = (IntPtr)(((clientY & 0xFFFF) << 16) | (clientX & 0xFFFF));
        PostMessage(h, 0x0201, (IntPtr)1, lp); // WM_LBUTTONDOWN
        PostMessage(h, 0x0202, IntPtr.Zero, lp); // WM_LBUTTONUP
    }

    public static void ActivateMdiChild(IntPtr mainHwnd, IntPtr childHwnd)
    {
        if (mainHwnd == IntPtr.Zero || childHwnd == IntPtr.Zero) return;
        foreach (var c in EnumChildren(mainHwnd, false))
        {
            if (c.ClassName == "MDIClient")
            {
                PostMessage(c.Hwnd, 0x0222, childHwnd, IntPtr.Zero); // WM_MDIACTIVATE
                break;
            }
        }
    }

    private static IntPtr GetVclObject(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero) return IntPtr.Zero;
        IntPtr found = IntPtr.Zero;
        EnumPropsEx(hwnd, (h, s, data, lp) =>
        {
            if ((long)s > 0xFFFF)
            {
                string name = Marshal.PtrToStringAuto(s);
                if (name != null && name.StartsWith("ControlOfs", StringComparison.Ordinal)) { found = data; return false; }
            }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    private static int ReadProcI32(IntPtr hProc, int addr)
    {
        if (addr <= 0x10000) return 0;
        byte[] b = new byte[4]; IntPtr rd;
        return (ReadProcessMemory(hProc, (IntPtr)addr, b, 4, out rd) && (int)rd == 4) ? BitConverter.ToInt32(b, 0) : 0;
    }

    private static string ReadDelphiAnsi(IntPtr hProc, int strPtr)
    {
        if (strPtr <= 0x10000) return "";
        int len = ReadProcI32(hProc, strPtr - 4);
        if (len <= 0 || len > 256) return "";
        byte[] b = new byte[len]; IntPtr rd;
        if (!ReadProcessMemory(hProc, (IntPtr)strPtr, b, (uint)len, out rd) || (int)rd != len) return "";
        return Encoding.GetEncoding(950).GetString(b);
    }

    private static int FindPublishedField(IntPtr hProc, int objPtr, string wantName)
    {
        int cls = ReadProcI32(hProc, objPtr);
        for (int depth = 0; depth < 10 && cls > 0x10000; depth++)
        {
            foreach (int vmtOff in new[] { -56, -52 })
            {
                int ft = ReadProcI32(hProc, cls + vmtOff);
                if (ft > 0x400000 && ft < 0x10000000)
                {
                    byte[] hdr = new byte[6]; IntPtr rd;
                    if (ReadProcessMemory(hProc, (IntPtr)ft, hdr, 6, out rd) && (int)rd == 6)
                    {
                        int count = BitConverter.ToUInt16(hdr, 0);
                        int classTab = BitConverter.ToInt32(hdr, 2);
                        if (count > 0 && count < 1000 && classTab > 0x400000 && classTab < 0x10000000)
                        {
                            int pos = ft + 6;
                            for (int i = 0; i < count; i++)
                            {
                                int fOff = ReadProcI32(hProc, pos);
                                byte[] nl = new byte[1];
                                if (!ReadProcessMemory(hProc, (IntPtr)(pos + 6), nl, 1, out rd)) break;
                                int nLen = nl[0];
                                if (nLen <= 0 || nLen > 64) break;
                                byte[] nb = new byte[nLen];
                                if (!ReadProcessMemory(hProc, (IntPtr)(pos + 7), nb, (uint)nLen, out rd)) break;
                                string nm = Encoding.ASCII.GetString(nb);
                                if (string.Equals(nm, wantName, StringComparison.OrdinalIgnoreCase))
                                    return ReadProcI32(hProc, objPtr + fOff);
                                pos += 7 + nLen;
                            }
                        }
                    }
                }
            }
            int parentPtr = ReadProcI32(hProc, cls - 36);
            cls = parentPtr > 0x10000 ? ReadProcI32(hProc, parentPtr) : 0;
        }
        return 0;
    }

    // Reads a windowless VCL TLabel / TDBText Caption by calibrating TControl.FText offset against a known sibling label.
    public static string ReadVclFieldText(IntPtr formHwnd, string anchorField, string anchorContains, string targetField)
    {
        IntPtr formObjPtr = GetVclObject(formHwnd);
        if (formObjPtr == IntPtr.Zero) return "";
        uint pid; GetWindowThreadProcessId(formHwnd, out pid);
        IntPtr hProc = OpenProcess(0x0010, false, pid);
        if (hProc == IntPtr.Zero) return "";
        try
        {
            int formObj = (int)formObjPtr.ToInt64();
            int anchorPtr = FindPublishedField(hProc, formObj, anchorField);
            int targetPtr = FindPublishedField(hProc, formObj, targetField);
            if (anchorPtr == 0 || targetPtr == 0) return "";
            for (int off = 0x38; off <= 0x80; off += 4)
            {
                string a = ReadDelphiAnsi(hProc, ReadProcI32(hProc, anchorPtr + off));
                if (!string.IsNullOrEmpty(a) && a.IndexOf(anchorContains, StringComparison.OrdinalIgnoreCase) >= 0)
                    return (ReadDelphiAnsi(hProc, ReadProcI32(hProc, targetPtr + off)) ?? "").Trim();
            }
            return "";
        }
        finally { CloseHandle(hProc); }
    }

    // Clicks a Delphi TSpeedButton by component field name without moving the mouse cursor.
    public static bool ClickVclSpeedButton(IntPtr formHwnd, string buttonField, string expectedCaptionPart)
    {
        IntPtr formObjPtr = GetVclObject(formHwnd);
        if (formObjPtr == IntPtr.Zero) return false;
        uint pid; GetWindowThreadProcessId(formHwnd, out pid);
        IntPtr hProc = OpenProcess(0x0010, false, pid);
        if (hProc == IntPtr.Zero) return false;
        try
        {
            int formObj = (int)formObjPtr.ToInt64();
            int btnPtr = FindPublishedField(hProc, formObj, buttonField);
            if (btnPtr == 0) return false;

            if (!string.IsNullOrEmpty(expectedCaptionPart))
            {
                bool capOk = false;
                for (int off = 0x38; off <= 0x80; off += 4)
                {
                    string s = ReadDelphiAnsi(hProc, ReadProcI32(hProc, btnPtr + off));
                    if (!string.IsNullOrEmpty(s) && s.IndexOf(expectedCaptionPart, StringComparison.OrdinalIgnoreCase) >= 0) { capOk = true; break; }
                }
                if (!capOk) return false;
            }

            // In every 32-bit Delphi TControl, FLeft/FTop/FWidth/FHeight immediately follow FWindowProc.Data (== btnPtr).
            int selfOff = 0;
            for (int off = 0x28; off <= 0x54; off += 4)
            {
                if (ReadProcI32(hProc, btnPtr + off) == btnPtr) { selfOff = off; break; }
            }
            if (selfOff == 0) return false;
            int left = ReadProcI32(hProc, btnPtr + selfOff + 4);
            int top  = ReadProcI32(hProc, btnPtr + selfOff + 8);
            int w    = ReadProcI32(hProc, btnPtr + selfOff + 12);
            int h    = ReadProcI32(hProc, btnPtr + selfOff + 16);
            if (w < 12 || w > 500 || h < 12 || h > 300) return false;

            // Match FParent pointer against child HWNDs' ControlOfs property.
            var map = new Dictionary<int, IntPtr>();
            map[formObj] = formHwnd;
            foreach (var ch in EnumChildren(formHwnd, false))
            {
                IntPtr co = GetVclObject(ch.Hwnd);
                if (co != IntPtr.Zero) map[(int)co.ToInt64()] = ch.Hwnd;
            }
            IntPtr parentHwnd = IntPtr.Zero;
            for (int off = 0x24; off < selfOff; off += 4)
            {
                int p = ReadProcI32(hProc, btnPtr + off);
                if (p != 0 && map.ContainsKey(p)) { parentHwnd = map[p]; break; }
            }
            if (parentHwnd == IntPtr.Zero) return false;

            PostClickClient(parentHwnd, left + w / 2, top + h / 2);
            return true;
        }
        finally { CloseHandle(hProc); }
    }

    // Switches a Delphi TPageControl tab by matching tab header text via TCM_GETITEMA + TCM_GETITEMRECT.
    public static bool SelectTabByText(IntPtr rootHwnd, string tabText)
    {
        if (rootHwnd == IntPtr.Zero || string.IsNullOrEmpty(tabText)) return false;
        uint pid; GetWindowThreadProcessId(rootHwnd, out pid);
        IntPtr hProc = OpenProcess(0x0008 | 0x0010 | 0x0020, false, pid);
        if (hProc == IntPtr.Zero) return false;
        IntPtr mem = VirtualAllocEx(hProc, IntPtr.Zero, 512, 0x3000, 0x04);
        if (mem == IntPtr.Zero) { CloseHandle(hProc); return false; }
        try
        {
            foreach (var pg in EnumChildren(rootHwnd, true))
            {
                if (pg.ClassName != "TPageControl") continue;
                int cnt = (int)SendMessage(pg.Hwnd, 0x1304, IntPtr.Zero, IntPtr.Zero).ToInt64(); // TCM_GETITEMCOUNT
                if (cnt <= 0 || cnt > 30) continue;

                for (int i = 0; i < cnt; i++)
                {
                    // 32-bit TCITEMA: mask=TCIF_TEXT(1), dwState=0, dwStateMask=0, pszText=mem+64, cchTextMax=128
                    byte[] tc = new byte[28];
                    BitConverter.GetBytes(1).CopyTo(tc, 0);
                    BitConverter.GetBytes((int)mem.ToInt64() + 64).CopyTo(tc, 12);
                    BitConverter.GetBytes(128).CopyTo(tc, 16);
                    IntPtr wr;
                    string itemText = "";
                    if (WriteProcessMemory(hProc, mem, tc, 28, out wr) && SendMessage(pg.Hwnd, 0x1305, (IntPtr)i, mem) != IntPtr.Zero) // TCM_GETITEMA
                    {
                        byte[] tb = new byte[128]; IntPtr trd;
                        if (ReadProcessMemory(hProc, IntPtr.Add(mem, 64), tb, 128, out trd))
                        {
                            int nul = Array.IndexOf(tb, (byte)0);
                            if (nul < 0) nul = 128;
                            itemText = Encoding.GetEncoding(950).GetString(tb, 0, nul);
                        }
                    }
                    if (string.IsNullOrEmpty(itemText) || itemText.IndexOf(tabText, StringComparison.OrdinalIgnoreCase) < 0) continue;
                    if (SendMessage(pg.Hwnd, 0x130A, (IntPtr)i, mem) != IntPtr.Zero) // TCM_GETITEMRECT
                    {
                        byte[] rb = new byte[16]; IntPtr rd;
                        if (ReadProcessMemory(hProc, mem, rb, 16, out rd) && (int)rd == 16)
                        {
                            int l = BitConverter.ToInt32(rb, 0), t = BitConverter.ToInt32(rb, 4), r = BitConverter.ToInt32(rb, 8), b = BitConverter.ToInt32(rb, 12);
                            PostClickClient(pg.Hwnd, (l + r) / 2, (t + b) / 2);
                            return true;
                        }
                    }
                }
            }
            return false;
        }
        finally
        {
            VirtualFreeEx(hProc, mem, 0, 0x8000);
            CloseHandle(hProc);
        }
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
