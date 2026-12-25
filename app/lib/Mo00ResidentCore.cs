using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace Mo00ResidentTool
{
    public class GridInfo
    {
        public IntPtr MainHwnd;
        public IntPtr FormHwnd;
        public IntPtr GridHwnd;
        public int FormLeft;
        public int FormTop;
        public int FormWidth;
        public int FormHeight;
        public int GridLeft;
        public int GridTop;
        public int[] ColXs;
        public int[] RowYs;
        public int BedColIdx = 1;
        public int MrnColIdx = 2;
        public int NameColIdx = 3;
        public int VsColIdx = 9;
        public int ResidentColIdx = 10;
    }

    public class GridRowRaw
    {
        public int RowIndex;
        public int ClickX;
        public int ClickY;
        public bool ResidentHasInk;
        public string ExactBed;
        public string ExactMrn;
        public string ExactName;
        public string ExactVs;
        public string ExactResident;
        public string RowSig;   // 床號、病歷號、姓名三欄的影像特徵：填寫前重掃比對，確定還是同一位病人
    }

    public static class Win32Helper
    {
        public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);

        [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc lpEnumFunc, IntPtr lParam);
        [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr hWndParent, EnumProc lpEnumFunc, IntPtr lParam);
        [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);
        [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
        [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdcBlt, uint nFlags);
        [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
        [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
        [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
        [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
        [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
        [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
        [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
        [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
        [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, int dx, int dy, uint dwData, UIntPtr dwExtraInfo);
        [DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);
        [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vKey);
        [DllImport("user32.dll")] public static extern bool IsHungAppWindow(IntPtr hWnd);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr SendMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
        [DllImport("user32.dll", EntryPoint = "SendMessage", CharSet = CharSet.Unicode)] private static extern IntPtr SendMessageText(IntPtr hWnd, uint Msg, IntPtr wParam, StringBuilder lParam);
        private const uint WM_GETTEXT = 0x000D;
        private const uint EM_SETSEL  = 0x00B1;
        private const uint WM_PASTE   = 0x0302;
        private const uint WM_CLEAR   = 0x0303;

        public static bool WaitWindowIdle(IntPtr hwnd, int maxMs, out bool aborted)
        {
            aborted = false;
            int waited = 0;
            while (waited < maxMs)
            {
                if (IsEscapePressed()) { aborted = true; return false; }
                IntPtr res;
                bool ok = !IsHungAppWindow(hwnd) &&
                    SendMessageTimeout(hwnd, 0, IntPtr.Zero, IntPtr.Zero, 0x0002, 500, out res) != IntPtr.Zero;
                if (ok) return true;
                Thread.Sleep(150);
                waited += 150;
            }
            return false;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct RECT { public int Left, Top, Right, Bottom; }

        private const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
        private const uint MOUSEEVENTF_LEFTUP = 0x0004;
        private const uint KEYEVENTF_KEYUP = 0x0002;

        public const byte VK_RETURN = 0x0D;
        public const byte VK_ESCAPE = 0x1B;
        public const byte VK_CONTROL = 0x11;
        public const byte VK_SHIFT = 0x10;
        public const byte VK_BACK = 0x08;
        public const byte VK_HOME = 0x24;
        public const byte VK_END = 0x23;
        public const byte VK_F2 = 0x71;
        public const byte VK_A = 0x41;
        public const byte VK_V = 0x56;
        public const byte VK_TAB = 0x09;

        public static bool IsEscapePressed()
        {
            return (GetAsyncKeyState(VK_ESCAPE) & 0x8000) != 0;
        }

        public static void BringToFront(IntPtr hwnd)
        {
            if (IsIconic(hwnd)) ShowWindow(hwnd, 9);
            IntPtr fg = GetForegroundWindow();
            uint dummy;
            uint fgThread = GetWindowThreadProcessId(fg, out dummy);
            uint curThread = GetCurrentThreadId();
            if (fgThread != curThread) AttachThreadInput(curThread, fgThread, true);
            BringWindowToTop(hwnd);
            SetForegroundWindow(hwnd);
            if (fgThread != curThread) AttachThreadInput(curThread, fgThread, false);
        }

        public static void ClearInplaceEdit()
        {
            SendKey(VK_HOME);
            Thread.Sleep(25);
            keybd_event(VK_SHIFT, 0, 0, UIntPtr.Zero);
            Thread.Sleep(15);
            SendKey(VK_END);
            Thread.Sleep(15);
            keybd_event(VK_SHIFT, 0, KEYEVENTF_KEYUP, UIntPtr.Zero);
            Thread.Sleep(25);
            SendKey(VK_BACK);
            Thread.Sleep(25);
        }

        [DllImport("user32.dll")] private static extern bool OpenClipboard(IntPtr hWndNewOwner);
        [DllImport("user32.dll")] private static extern bool EmptyClipboard();
        [DllImport("user32.dll")] private static extern IntPtr SetClipboardData(uint uFormat, IntPtr hMem);
        [DllImport("user32.dll")] private static extern bool CloseClipboard();
        [DllImport("kernel32.dll")] private static extern IntPtr GlobalAlloc(uint uFlags, UIntPtr dwBytes);
        [DllImport("kernel32.dll")] private static extern IntPtr GlobalLock(IntPtr hMem);
        [DllImport("kernel32.dll")] private static extern bool GlobalUnlock(IntPtr hMem);

        public static bool SetClipboardUnicode(string text)
        {
            if (text == null) text = "";
            byte[] bytes = Encoding.Unicode.GetBytes(text + "\0");
            for (int attempt = 0; attempt < 5; attempt++)
            {
                if (OpenClipboard(IntPtr.Zero))
                {
                    try
                    {
                        EmptyClipboard();
                        IntPtr hGlobal = GlobalAlloc(0x0002, (UIntPtr)bytes.Length);
                        if (hGlobal == IntPtr.Zero) return false;
                        IntPtr ptr = GlobalLock(hGlobal);
                        Marshal.Copy(bytes, 0, ptr, bytes.Length);
                        GlobalUnlock(hGlobal);
                        SetClipboardData(13, hGlobal); // CF_UNICODETEXT = 13
                        return true;
                    }
                    finally { CloseClipboard(); }
                }
                Thread.Sleep(30);
            }
            return false;
        }

        public static IntPtr FindVisibleInplaceEdit(IntPtr gridHwnd)
        {
            if (gridHwnd == IntPtr.Zero) return IntPtr.Zero;
            IntPtr found = IntPtr.Zero;
            EnumChildWindows(gridHwnd, (h, l) =>
            {
                if (!IsWindowVisible(h)) return true;
                var cls = new StringBuilder(128);
                GetClassName(h, cls, 128);
                string c = cls.ToString();
                if (c.IndexOf("Edit", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    found = h;
                    return false;
                }
                return true;
            }, IntPtr.Zero);
            return found;
        }

        private static IntPtr WaitForInplaceEdit(IntPtr gridHwnd, int maxMs, out bool aborted)
        {
            aborted = false;
            int waited = 0;
            while (waited <= maxMs)
            {
                if (IsEscapePressed()) { aborted = true; return IntPtr.Zero; }
                IntPtr ed = FindVisibleInplaceEdit(gridHwnd);
                if (ed != IntPtr.Zero) return ed;
                Thread.Sleep(30);
                waited += 30;
            }
            return IntPtr.Zero;
        }

        private static string GetControlText(IntPtr hwnd)
        {
            if (hwnd == IntPtr.Zero) return "";
            var sb = new StringBuilder(256);
            // 跨行程讀取 EDIT 控制項文字必須用 WM_GETTEXT（GetWindowText 跨行程對 EDIT 永遠回傳空字串）
            SendMessageText(hwnd, WM_GETTEXT, (IntPtr)sb.Capacity, sb);
            return sb.ToString().Trim();
        }

        private static bool WaitForeground(IntPtr mainHwnd, int maxMs, out bool aborted)
        {
            aborted = false;
            int waited = 0;
            while (waited < maxMs)
            {
                if (IsEscapePressed()) { aborted = true; return false; }
                if (GetForegroundWindow() == mainHwnd) return true;
                BringToFront(mainHwnd);
                Thread.Sleep(80);
                waited += 80;
            }
            return GetForegroundWindow() == mainHwnd;
        }

        private static bool RegionHasTextInk(Bitmap bmp, int x0, int y0, int x1, int y1)
        {
            if (bmp == null) return true;
            x0 = Math.Max(0, x0);
            y0 = Math.Max(0, y0);
            x1 = Math.Min(bmp.Width - 1, x1);
            y1 = Math.Min(bmp.Height - 1, y1);
            if (x1 <= x0 || y1 <= y0) return false;

            int area = (x1 - x0) * (y1 - y0);
            int blueBg = 0, darkInk = 0, whiteInk = 0;
            int dMinX = int.MaxValue, dMaxX = -1;
            int wMinX = int.MaxValue, wMaxX = -1;
            for (int y = y0; y < y1; y++)
            {
                for (int x = x0; x < x1; x++)
                {
                    Color c = bmp.GetPixel(x, y);
                    bool isBlue = (c.B > 130 && c.R < 70 && c.G < 130);
                    if (isBlue)
                    {
                        blueBg++;
                    }
                    else
                    {
                        if (Math.Min(c.G, c.B) < 170)
                        {
                            darkInk++;
                            if (x < dMinX) dMinX = x;
                            if (x > dMaxX) dMaxX = x;
                        }
                        if (c.R > 190 && c.G > 190 && c.B > 190)
                        {
                            whiteInk++;
                            if (x < wMinX) wMinX = x;
                            if (x > wMaxX) wMaxX = x;
                        }
                    }
                }
            }
            // 排除焦點虛線框與 1px 游標：需有一定墨點數且水平寬度 >= 7px
            if (blueBg > area * 0.35) return (whiteInk >= 14 && (wMaxX - wMinX) >= 7);
            return (darkInk >= 14 && (dMaxX - dMinX) >= 7);
        }

        private static bool CellHasInk(Bitmap formBmp, int relX, int relY, int cellW, int cellH)
        {
            if (formBmp == null) return true;
            // relX 已對齊文字區中央（扣除右側 18px 的「...」查詢鈕）
            int textW = (cellW > 52) ? (cellW - 18) : cellW;
            int halfW = Math.Max(14, textW / 2);
            int halfH = Math.Max(6, cellH / 2);
            int x0 = relX - halfW + 2;
            int x1 = relX + halfW - 2;
            int y0 = relY - halfH + 3;
            int y1 = relY + halfH - 2;
            return RegionHasTextInk(formBmp, x0, y0, x1, y1);
        }

        private static bool FillSingleCell(IntPtr mainHwnd, IntPtr gridHwnd, int x, int y, string val, int stepDelay, bool isFirstClick, out bool aborted)
        {
            aborted = false;
            bool waitAborted;
            if (!WaitWindowIdle(mainHwnd, 8000, out waitAborted))
            {
                aborted = waitAborted;
                return false;
            }

            SetClipboardUnicode(val);
            ClickAt(x, y);
            Thread.Sleep(isFirstClick ? 200 : 140);
            if (!WaitWindowIdle(mainHwnd, 8000, out waitAborted))
            {
                aborted = waitAborted;
                return false;
            }

            // 先檢查 TDBGrid 是否已經進入編輯模式，避免對已開啟的 TInplaceEdit 盲按 F2 反而把編輯關掉（常見於第一列）
            IntPtr editHwnd = FindVisibleInplaceEdit(gridHwnd);
            if (editHwnd == IntPtr.Zero)
            {
                SendKey(VK_F2);
                editHwnd = WaitForInplaceEdit(gridHwnd, Math.Max(260, stepDelay / 2), out waitAborted);
                if (waitAborted) { aborted = true; return false; }
            }

            // 若仍未出現編輯框（例如第一下點擊只激活了 MDI 子視窗 TfmMorcrfrm），補點一次再確認
            if (editHwnd == IntPtr.Zero)
            {
                ClickAt(x, y);
                Thread.Sleep(150);
                editHwnd = FindVisibleInplaceEdit(gridHwnd);
                if (editHwnd == IntPtr.Zero)
                {
                    SendKey(VK_F2);
                    editHwnd = WaitForInplaceEdit(gridHwnd, 280, out waitAborted);
                    if (waitAborted) { aborted = true; return false; }
                }
            }

            if (IsEscapePressed()) { aborted = true; return false; }

            string want = (val ?? "").Trim();
            if (editHwnd != IntPtr.Zero)
            {
                // 直接透過 Win32 EM_SETSEL + WM_CLEAR + WM_PASTE 寫入 TInplaceEdit，不受注音輸入法影響，並正常觸發 Delphi EN_CHANGE
                SetClipboardUnicode(val);
                SendMessage(editHwnd, EM_SETSEL, IntPtr.Zero, (IntPtr)(-1));
                Thread.Sleep(20);
                SendMessage(editHwnd, WM_CLEAR, IntPtr.Zero, IntPtr.Zero);
                Thread.Sleep(20);
                SendMessage(editHwnd, WM_PASTE, IntPtr.Zero, IntPtr.Zero);
                Thread.Sleep(110);

                // 以跨行程有效的 WM_GETTEXT 驗證；只有在真的完全沒貼進去時才退回 Ctrl+V（先清空避免疊貼兩次）
                string cur = GetControlText(editHwnd);
                if (!string.IsNullOrEmpty(want) && string.IsNullOrEmpty(cur))
                {
                    SetClipboardUnicode(val);
                    SendMessage(editHwnd, EM_SETSEL, IntPtr.Zero, (IntPtr)(-1));
                    Thread.Sleep(20);
                    SendMessage(editHwnd, WM_CLEAR, IntPtr.Zero, IntPtr.Zero);
                    Thread.Sleep(20);
                    SendCtrlKey(VK_V);
                    Thread.Sleep(130);
                }
            }
            else
            {
                ClearInplaceEdit();
                SendCtrlKey(VK_V);
                Thread.Sleep(120);
            }

            SendKey(VK_RETURN);
            Thread.Sleep(stepDelay);
            // 等 MO00 處理完此列的 DCOM 驗證再繼續下一列，避免指令堆積漏列
            if (!WaitWindowIdle(mainHwnd, 8000, out waitAborted))
            {
                aborted = waitAborted;
                return false;
            }
            return true;
        }

        public static int FillCells(IntPtr mainHwnd, int[] xs, int[] ys, string[] values, int delayMs, out bool aborted)
        {
            int verified, retries;
            return FillCellsVerified(mainHwnd, IntPtr.Zero, IntPtr.Zero, xs, ys, 76, 22, values, delayMs, out aborted, out verified, out retries);
        }

        public static int FillCellsVerified(
            IntPtr mainHwnd,
            IntPtr formHwnd,
            IntPtr gridHwnd,
            int[] xs,
            int[] ys,
            int cellW,
            int cellH,
            string[] values,
            int delayMs,
            out bool aborted,
            out int verifiedCount,
            out int retryCount)
        {
            aborted = false;
            verifiedCount = 0;
            retryCount = 0;
            int done = 0;
            int stepDelay = Math.Max(420, delayMs);

            BringToFront(mainHwnd);
            bool waitAborted;
            WaitForeground(mainHwnd, 900, out waitAborted);
            if (waitAborted) { aborted = true; return 0; }
            Thread.Sleep(300);

            // 主輪：逐列填入
            for (int i = 0; i < xs.Length; i++)
            {
                if (IsEscapePressed()) { aborted = true; break; }
                bool ok = FillSingleCell(mainHwnd, gridHwnd, xs[i], ys[i], values[i], stepDelay, i == 0, out waitAborted);
                if (waitAborted) { aborted = true; break; }
                if (!ok) break;
                done++;
            }

            if (aborted || formHwnd == IntPtr.Zero || xs.Length == 0)
            {
                verifiedCount = done;
                return done;
            }

            // 事後截圖驗收 + 自動補漏（最多補 2 輪，專門抓第一列與中間偶發漏填列）
            for (int pass = 0; pass < 3; pass++)
            {
                Thread.Sleep(320);
                if (!WaitWindowIdle(mainHwnd, 6000, out waitAborted))
                {
                    if (waitAborted) aborted = true;
                    break;
                }

                RECT fr;
                GetWindowRect(formHwnd, out fr);
                var missing = new List<int>();
                using (Bitmap snap = CaptureWindow(formHwnd))
                {
                    for (int i = 0; i < xs.Length; i++)
                    {
                        int relX = xs[i] - fr.Left;
                        int relY = ys[i] - fr.Top;
                        if (!CellHasInk(snap, relX, relY, cellW, cellH))
                            missing.Add(i);
                    }
                }

                verifiedCount = xs.Length - missing.Count;
                if (missing.Count == 0 || pass == 2) break;

                // 僅針對仍為空白的列放慢速度重填
                int retryDelay = stepDelay + 140;
                foreach (int idx in missing)
                {
                    if (IsEscapePressed()) { aborted = true; break; }
                    FillSingleCell(mainHwnd, gridHwnd, xs[idx], ys[idx], values[idx], retryDelay, true, out waitAborted);
                    if (waitAborted) { aborted = true; break; }
                    retryCount++;
                }
                if (aborted) break;
            }

            return done;
        }

        public static void ClickAt(int x, int y)
        {
            SetCursorPos(x, y);
            Thread.Sleep(40);
            mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, UIntPtr.Zero);
            Thread.Sleep(25);
            mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, UIntPtr.Zero);
        }

        public static void DoubleClickAt(int x, int y)
        {
            SetCursorPos(x, y);
            Thread.Sleep(40);
            mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, UIntPtr.Zero);
            Thread.Sleep(20);
            mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, UIntPtr.Zero);
            Thread.Sleep(55);
            mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, UIntPtr.Zero);
            Thread.Sleep(20);
            mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, UIntPtr.Zero);
        }

        public static void SendCtrlKey(byte vk)
        {
            keybd_event(VK_CONTROL, 0, 0, UIntPtr.Zero);
            Thread.Sleep(20);
            keybd_event(vk, 0, 0, UIntPtr.Zero);
            Thread.Sleep(25);
            keybd_event(vk, 0, KEYEVENTF_KEYUP, UIntPtr.Zero);
            Thread.Sleep(20);
            keybd_event(VK_CONTROL, 0, KEYEVENTF_KEYUP, UIntPtr.Zero);
        }

        public static void SendKey(byte vk)
        {
            keybd_event(vk, 0, 0, UIntPtr.Zero);
            Thread.Sleep(25);
            keybd_event(vk, 0, KEYEVENTF_KEYUP, UIntPtr.Zero);
        }

        public static GridInfo FindMo00Grid()
        {
            var candidates = new List<IntPtr>();
            EnumWindows((h, l) =>
            {
                if (!IsWindowVisible(h)) return true;
                var cls = new StringBuilder(128); GetClassName(h, cls, 128);
                var txt = new StringBuilder(256); GetWindowText(h, txt, 256);
                string c = cls.ToString();
                string t = txt.ToString();
                if (t.Contains("住院醫師照顧記錄"))
                {
                    candidates.Insert(0, h); // highest priority
                }
                else if (c == "TfmMosysfrm" || t.Contains("住院醫囑系統"))
                {
                    candidates.Add(h);
                }
                return true;
            }, IntPtr.Zero);

            foreach (IntPtr mainHwnd in candidates)
            {
                IntPtr formHwnd = IntPtr.Zero;
                IntPtr gridHwnd = IntPtr.Zero;

                EnumChildWindows(mainHwnd, (h, l) =>
                {
                    if (!IsWindowVisible(h)) return true;
                    var cls = new StringBuilder(128); GetClassName(h, cls, 128);
                    var txt = new StringBuilder(256); GetWindowText(h, txt, 256);
                    if (cls.ToString() == "TfmMorcrfrm" || txt.ToString().Contains("住院醫師照顧記錄"))
                    {
                        formHwnd = h;
                        return false;
                    }
                    return true;
                }, IntPtr.Zero);

                if (formHwnd == IntPtr.Zero) continue;

                EnumChildWindows(formHwnd, (h, l) =>
                {
                    if (!IsWindowVisible(h)) return true;
                    var cls = new StringBuilder(128); GetClassName(h, cls, 128);
                    if (cls.ToString() == "TDBGrid")
                    {
                        gridHwnd = h;
                        return false;
                    }
                    return true;
                }, IntPtr.Zero);

                if (gridHwnd == IntPtr.Zero) continue;

                RECT fr, gr;
                GetWindowRect(formHwnd, out fr);
                GetWindowRect(gridHwnd, out gr);

                return new GridInfo
                {
                    MainHwnd = mainHwnd,
                    FormHwnd = formHwnd,
                    GridHwnd = gridHwnd,
                    FormLeft = fr.Left,
                    FormTop = fr.Top,
                    FormWidth = fr.Right - fr.Left,
                    FormHeight = fr.Bottom - fr.Top,
                    GridLeft = gr.Left,
                    GridTop = gr.Top
                };
            }

            return null;
        }

        public static Bitmap CaptureWindow(IntPtr hwnd)
        {
            RECT r;
            GetWindowRect(hwnd, out r);
            int w = Math.Max(1, r.Right - r.Left);
            int h = Math.Max(1, r.Bottom - r.Top);
            var bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb);
            using (var g = Graphics.FromImage(bmp))
            {
                IntPtr hdc = g.GetHdc();
                PrintWindow(hwnd, hdc, 2);
                g.ReleaseHdc(hdc);
            }
            return bmp;
        }

        // 把一列的床號～姓名欄轉成「有字／沒字」的點再算特徵值；以格子底色為準，反白的列也算得出一樣的結果
        private static string RowSignature(Bitmap src, int x0, int y0, int x1, int y1)
        {
            ulong h = 14695981039346656037UL;
            Color bg = src.GetPixel(x0, y0);
            for (int y = y0; y < y1; y++)
            {
                for (int x = x0; x < x1; x++)
                {
                    Color c = src.GetPixel(x, y);
                    int d = Math.Abs(c.R - bg.R) + Math.Abs(c.G - bg.G) + Math.Abs(c.B - bg.B);
                    h = unchecked((h ^ (d > 200 ? 1UL : 2UL)) * 1099511628211UL);
                }
            }
            return h.ToString("x16");
        }

        public static List<GridRowRaw> DetectGridAndPrepareOcrSheet(
            GridInfo info,
            string outOcrPngPath,
            out int rowPitchPx,
            out int colPitchPx,
            out int scaleOut)
        {
            scaleOut = 3;
            int rawRowPitch = 28;
            int rawColPitch = 110;
            rowPitchPx = rawRowPitch * scaleOut;
            colPitchPx = rawColPitch * scaleOut;

            using (Bitmap src = CaptureWindow(info.FormHwnd))
            {
                int gx0 = Math.Max(0, info.GridLeft - info.FormLeft);
                int gy0 = Math.Max(0, info.GridTop - info.FormTop);
                int maxX = Math.Min(src.Width - 1, gx0 + 1050);
                int maxY = Math.Min(src.Height - 1, gy0 + 820);

                // 1. Detect horizontal gridlines (grey pixels across x = gx0+30 .. gx0+400)
                var rowYs = new List<int>();
                for (int y = gy0; y < maxY; y++)
                {
                    int greyCnt = 0;
                    for (int x = gx0 + 30; x < Math.Min(maxX, gx0 + 400); x += 4)
                    {
                        Color c = src.GetPixel(x, y);
                        if (c.R >= 160 && c.R <= 225 && Math.Abs(c.R - c.G) <= 6 && Math.Abs(c.G - c.B) <= 6)
                            greyCnt++;
                    }
                    if (greyCnt >= 65)
                    {
                        if (rowYs.Count == 0 || y - rowYs[rowYs.Count - 1] >= 12)
                            rowYs.Add(y);
                    }
                }

                // 2. Detect vertical gridlines across first few data rows
                int scanY0 = rowYs.Count >= 2 ? rowYs[1] + 2 : gy0 + 22;
                int scanY1 = rowYs.Count >= 6 ? rowYs[Math.Min(rowYs.Count - 1, 6)] : Math.Min(maxY, scanY0 + 100);
                int scanSteps = Math.Max(1, (scanY1 - scanY0) / 2);
                var colXs = new List<int>();
                for (int x = gx0; x < maxX; x++)
                {
                    int greyCnt = 0;
                    for (int y = scanY0; y < scanY1; y += 2)
                    {
                        Color c = src.GetPixel(x, y);
                        if (c.R >= 160 && c.R <= 225 && Math.Abs(c.R - c.G) <= 6 && Math.Abs(c.G - c.B) <= 6)
                            greyCnt++;
                    }
                    if (greyCnt >= (int)(scanSteps * 0.65))
                    {
                        if (colXs.Count == 0 || x - colXs[colXs.Count - 1] >= 8)
                            colXs.Add(x);
                    }
                }

                info.ColXs = colXs.ToArray();
                info.RowYs = rowYs.ToArray();

                // Data rows start after header row (rowYs[1] .. rowYs[N-1])
                var rows = new List<GridRowRaw>();
                if (rowYs.Count < 3 || colXs.Count < 12) return rows;

                int dataRowCount = rowYs.Count - 2; // rowYs[0..1] is header
                int[] colsToRead = new int[] { info.VsColIdx, info.ResidentColIdx };
                OcrCopy.GlyphMatcher.EnsureInitialized();

                using (Bitmap strip = new Bitmap(colsToRead.Length * rawColPitch + 40, dataRowCount * rawRowPitch + 40, PixelFormat.Format32bppArgb))
                {
                    using (Graphics g = Graphics.FromImage(strip)) g.Clear(Color.White);

                    for (int ri = 0; ri < dataRowCount; ri++)
                    {
                        int y0 = rowYs[ri + 1] + 2;
                        int y1 = rowYs[ri + 2] - 1;
                        int rColX0 = colXs[info.ResidentColIdx] + 2;
                        int rColX1 = colXs[info.ResidentColIdx + 1] - 2;
                        bool rHasInk = false;

                        // Check if row has ink in VS column (skip empty trailing rows)
                        int vsInk = 0;
                        int vX0 = colXs[info.VsColIdx] + 2;
                        int vX1 = colXs[info.VsColIdx + 1] - 2;
                        for (int y = y0; y < y1; y++)
                        {
                            for (int x = vX0; x < vX1; x++)
                            {
                                Color c = src.GetPixel(x, y);
                                if (Math.Min(c.G, c.B) < 180) vsInk++;
                            }
                        }
                        if (vsInk < 5) continue;

                        string[] exactCols = new string[colsToRead.Length];
                        for (int ci = 0; ci < colsToRead.Length; ci++)
                        {
                            int colIdx = colsToRead[ci];
                            int x0 = colXs[colIdx] + 1;
                            int rawX1 = colXs[colIdx + 1] - 1;
                            // 住院醫師欄最右側約 19px 在作用中列會顯示「...」查詢鈕，裁切與驗墨均避開它
                            int x1 = (colIdx == info.ResidentColIdx && (rawX1 - x0) > 52) ? (rawX1 - 19) : rawX1;
                            // 頂端從 rowYs[ri+1]+2 開始，避開表頭下方 1px 黑分隔線（否則第一列會吃進黑線變亂碼）
                            int yCropTop = rowYs[ri + 1] + 2;
                            int yCropBot = rowYs[ri + 2] - 1;
                            int cw = Math.Max(1, x1 - x0);
                            int ch = Math.Max(1, yCropBot - yCropTop);

                            Color padColor = src.GetPixel(x0 + 1, Math.Min(yCropBot - 1, yCropTop + 1));
                            using (Bitmap cellCrop = new Bitmap(cw + 6, ch, PixelFormat.Format24bppRgb))
                            {
                                using (Graphics cg = Graphics.FromImage(cellCrop))
                                {
                                    cg.Clear(padColor);
                                    cg.DrawImage(src, new Rectangle(3, 0, cw, ch), new Rectangle(x0, yCropTop, cw, ch), GraphicsUnit.Pixel);
                                }
                                string matched;
                                if (OcrCopy.GlyphMatcher.TryRecognizeExact(cellCrop, out matched))
                                {
                                    exactCols[ci] = matched != null ? matched.Trim() : "";
                                }
                            }

                            if (colIdx == info.ResidentColIdx)
                            {
                                rHasInk = RegionHasTextInk(src, x0 + 2, yCropTop + 1, x1 - 1, yCropBot - 1);
                            }
                        }

                        // 點擊座標偏文字區中央，避開右側「...」查詢鈕
                        int rTextRight = ((rColX1 - rColX0) > 52) ? (rColX1 - 18) : rColX1;
                        int clickX = info.FormLeft + (rColX0 + rTextRight) / 2;
                        int clickY = info.FormTop + (y0 + y1) / 2;
                        var sig = new StringBuilder();
                        foreach (int idCol in new int[] { info.BedColIdx, info.MrnColIdx, info.NameColIdx })
                            sig.Append(RowSignature(src, colXs[idCol] + 2, y0, colXs[idCol + 1] - 1, y1)).Append('-');
                        rows.Add(new GridRowRaw
                        {
                            RowSig = sig.ToString(),
                            RowIndex = rows.Count,
                            ClickX = clickX,
                            ClickY = clickY,
                            ResidentHasInk = (rHasInk || !string.IsNullOrEmpty(exactCols[1])),
                            ExactBed = "",
                            ExactMrn = "",
                            ExactName = "",
                            ExactVs = exactCols[0],
                            ExactResident = exactCols[1]
                        });
                    }

                    // Keep outOcrPngPath valid only if needed
                    if (!string.IsNullOrEmpty(outOcrPngPath))
                    {
                        strip.Save(outOcrPngPath, ImageFormat.Png);
                    }
                }
                return rows;
            }
        }
    }
}
