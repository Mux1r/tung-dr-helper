#Requires -Version 5.1
<#
  院內 AI（GenLab）：從住院醫囑系統「入院記錄 → AI輔助 → 模擬出題」匯入 GMR，再直接呼叫 GenLab 後台產生入院病歷。
  需要先 . moclient.ps1，且已設定 $MoTopH。

  匯入GMR 對話框（TfmMogmrhlp）一打開就在讀資料，這段時間不回應任何訊息。
  所以打開後完全不用 UI Automation、不送會等待的訊息，只看視窗表判斷它忙不忙，按鍵用鍵盤輸入：
    等它閒下來 → Tab、Ctrl+End 選「六個月內」→ 再等它讀完 → Shift+Tab 兩次到「匯入GMR」→ 確認焦點後按 Enter
  按下後住院醫囑系統會用 Chrome 開 GenLab（網址帶 his_data_id），從 Chrome 網址列讀出這個 id。

  GenLab 網頁只是前端，後台 API 在 /genlab/api，通行碼放在公開的 /genlab/config.json（X_API_KEY），不用登入：
    get_his_data            讀這筆資料（Lab / Exam / Consultation 等參考文件）
    get_available_prompts   提示詞清單（依使用者、科別、生成類型）
    update_his_data         寫入 User Input 與選用的提示詞
    get_generative_result   執行「AI 摘要」，跑完直接回傳全文
#>

if (-not ('GenW32' -as [type])) {
Add-Type @"
using System; using System.Text; using System.Collections.Generic; using System.Runtime.InteropServices;
public class GenW32 {
  delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
  [DllImport("user32.dll")] static extern int GetWindowThreadProcessId(IntPtr h, out int pid);
  [DllImport("user32.dll")] static extern int GetWindowThreadProcessId(IntPtr h, IntPtr pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsWindowEnabled(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsHungAppWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern IntPtr SendMessageTimeout(IntPtr h, int m, IntPtr w, StringBuilder l, int f, int t, out IntPtr r);
  [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr h, int m, IntPtr w, IntPtr l, int f, int t, out IntPtr r);
  [StructLayout(LayoutKind.Sequential)] struct RECT { public int l,t,r,b; }
  [StructLayout(LayoutKind.Sequential)] struct GTI { public int cb, flags; public IntPtr active, focus, capture, menuOwner, moveSize, caret; public RECT rc; }
  [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(int tid, ref GTI g);
  // 以下除了 Alive / Text（有逾時）之外都不送訊息給目標程式，對方再忙也不會卡住
  public static string Cls(IntPtr h) { var s = new StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
  public static IntPtr FindTop(int pid, string cls) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, l) => { int p; GetWindowThreadProcessId(h, out p);
      if (p == pid && IsWindowVisible(h) && Cls(h) == cls) { found = h; return false; } return true; }, IntPtr.Zero);
    return found; }
  [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr p, EnumProc f, IntPtr l);
  public static IntPtr[] Children(IntPtr parent, string cls) {
    var list = new List<IntPtr>();
    EnumChildWindows(parent, (h, l) => { if (Cls(h) == cls) list.Add(h); return true; }, IntPtr.Zero);
    return list.ToArray(); }
  public static bool Alive(IntPtr h) { IntPtr r; return SendMessageTimeout(h, 0, IntPtr.Zero, IntPtr.Zero, 2, 500, out r) != IntPtr.Zero; }   // SMTO_ABORTIFHUNG
  public static string Text(IntPtr h) { var sb = new StringBuilder(512); IntPtr r; return SendMessageTimeout(h, 0x0D, (IntPtr)512, sb, 2, 1000, out r) == IntPtr.Zero ? null : sb.ToString(); }
  public static IntPtr Focus(IntPtr w) { var g = new GTI(); g.cb = Marshal.SizeOf(g); return GetGUIThreadInfo(GetWindowThreadProcessId(w, IntPtr.Zero), ref g) ? g.focus : IntPtr.Zero; }
}
"@
}

# 等視窗連續 $StableMs 都能即時回應（資料讀完）；回傳 $true / $false（逾時或視窗不見）
function Wait-WinIdle([IntPtr]$H, [int]$StableMs = 3000, [int]$MaxS = 180) {
    $sw = [Diagnostics.Stopwatch]::StartNew(); $ok = 0
    while ($sw.Elapsed.TotalSeconds -lt $MaxS) {
        if (-not [GenW32]::IsWindow($H)) { return $false }
        if (-not [GenW32]::IsHungAppWindow($H) -and [GenW32]::IsWindowEnabled($H) -and [GenW32]::Alive($H)) { $ok += 500 } else { $ok = 0 }
        if ($ok -ge $StableMs) { return $true }
        Start-Sleep -Milliseconds 500
    }
    $false
}

# Chrome 各視窗目前分頁的 GenLab his_data_id（從網址列讀）
function Get-GenLabIds {
    $ids = @()
    $cn = New-Object System.Windows.Automation.PropertyCondition($MoAE::ClassNameProperty, 'Chrome_WidgetWin_1')
    $ec = New-Object System.Windows.Automation.PropertyCondition($MoAE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit)
    foreach ($w in $MoAE::RootElement.FindAll('Children', $cn)) {
        try {
            if ($w.Current.Name -notmatch 'GenLab') { continue }
            $ed = $w.FindFirst('Descendants', $ec); if (-not $ed) { continue }
            $v = $ed.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value
            $m = [regex]::Match($v, 'genlab/\?his_data_id=([0-9a-f]{24})'); if ($m.Success) { $ids += $m.Groups[1].Value }
        } catch {}
    }
    $ids
}

# 入院記錄 → AI輔助 → 模擬出題（Z）→ 六個月內 → 匯入GMR；回傳新的 his_data_id
function Invoke-MoGmrImport($AdmForm, [scriptblock]$Log = {}) {
    $moPid = [int]$AdmForm.Current.ProcessId
    if (-not (Set-MoMdiActive ([IntPtr]$AdmForm.Current.NativeWindowHandle))) { throw '「入院記錄」無法切到最上層，請先點一下入院記錄頁面再試一次。' }
    # AI輔助：工具列上倒數第二個分隔線前面那顆（… AI輔助、｜、輔助、收集、說明、｜、離開）
    $tb = $AdmForm.FindFirst('Children', (New-Object System.Windows.Automation.PropertyCondition($MoAE::ClassNameProperty, 'TToolBar')))
    if (-not $tb) { throw '入院記錄找不到工具列。' }
    $dbg = [RemoteUi]::Debug; [RemoteUi]::Debug = $true
    try { $all = @([RemoteUi]::ToolbarButtons([IntPtr]$tb.Current.NativeWindowHandle)) } finally { [RemoteUi]::Debug = $dbg }
    $seps = @(for ($i = 0; $i -lt $all.Count; $i++) { if ($all[$i].Command -ge 0) { $i } })
    if ($seps.Count -lt 2 -or $seps[-2] -lt 1) { throw '入院記錄工具列找不到「AI輔助」按鈕。' }
    $btn = $all[$seps[-2] - 1]
    $before = @(Get-GenLabIds)
    # 點了之後要等下拉選單（#32768）真的出現才按 Z；系統剛忙完時選單會慢一點，太早按會被吃掉
    $menu = { [GenW32]::FindTop($moPid, '#32768') -ne [IntPtr]::Zero }
    $dlg = [IntPtr]::Zero
    for ($try = 0; $try -lt 2 -and $dlg -eq [IntPtr]::Zero; $try++) {
        if (-not (& $menu)) {
            Set-MoFront; if (-not $MoFrontOk) { throw '住院醫囑系統叫不到最前面，請先點一下住院醫囑系統視窗再試一次。' }
            Invoke-MoClick $btn.X $btn.Y
            for ($i = 0; $i -lt 25 -and -not (& $menu); $i++) { Start-Sleep -Milliseconds 200 }
            if (-not (& $menu)) { continue }
        }
        Start-Sleep -Milliseconds 300
        Send-MoKeys 'z'
        # 從這裡開始不用 UI Automation 碰住院醫囑系統
        for ($i = 0; $i -lt 30 -and $dlg -eq [IntPtr]::Zero; $i++) { Start-Sleep -Milliseconds 300; $dlg = [GenW32]::FindTop($moPid, 'TfmMogmrhlp') }
    }
    if ($dlg -eq [IntPtr]::Zero) {
        if (& $menu) { Send-MoKeys '{ESC}' }   # 別把選單留在畫面上
        throw '沒有開出「模擬出題」的資料選擇視窗，請手動按 AI輔助 → 模擬出題。'
    }
    & $Log '資料選擇視窗已開啟，等待資料讀取…'
    if (-not (Wait-WinIdle $dlg)) { throw '資料選擇視窗讀取太久（超過 3 分鐘），請手動處理。' }
    $front = { if ([GenW32]::GetForegroundWindow() -ne $dlg) { [void][GenW32]::SetForegroundWindow($dlg); Start-Sleep -Milliseconds 400 }; [GenW32]::GetForegroundWindow() -eq $dlg }
    if (-not (& $front)) { throw '資料選擇視窗叫不到最前面，請手動處理。' }
    Send-MoKeys '{TAB}'; Start-Sleep -Milliseconds 300
    Send-MoKeys '^{END}'   # 左上「全部」選最後一項「六個月內」，下面三個會跟著改
    Start-Sleep -Milliseconds 800
    & $Log '已選「六個月內」，等待重新讀取…'
    if (-not (Wait-WinIdle $dlg)) { throw '資料選擇視窗重新讀取太久，請手動處理。' }
    # 「匯入GMR」：直接對按鈕送 BM_CLICK（PostMessage，不等對方處理）；找不到才用 Shift+Tab 兩次 + Enter
    $go = @([GenW32]::Children($dlg, 'TButton') | Where-Object { [GenW32]::Text($_) -eq '匯入GMR' }) | Select-Object -First 1
    if ($go) { [void][MoW32]::PostMessage($go, 0xF5, [IntPtr]::Zero, [IntPtr]::Zero) }
    else {
        if (-not (& $front)) { throw '資料選擇視窗叫不到最前面，請手動處理。' }
        Send-MoKeys '+{TAB}'; Start-Sleep -Milliseconds 300; Send-MoKeys '+{TAB}'; Start-Sleep -Milliseconds 400
        if ([GenW32]::Text([GenW32]::Focus($dlg)) -ne '匯入GMR') { throw '找不到「匯入GMR」按鈕，請手動按「匯入GMR」。' }
        Send-MoKeys '{ENTER}'
    }
    & $Log '已按「匯入GMR」，等待 GenLab 網頁開啟…'
    for ($i = 0; $i -lt 90; $i++) {
        Start-Sleep -Milliseconds 500
        $new = @(Get-GenLabIds | Where-Object { $_ -notin $before }) | Select-Object -First 1
        if ($new) { return $new }
    }
    throw 'GenLab 網頁沒有開啟（或讀不到 Chrome 網址列）。'
}

# ── GenLab 後台 ──
$GenLabRoot = 'https://gmr.sltung.com.tw/genlab'
function Invoke-GenLab([string]$Path, $Body, [int]$TimeoutMs = 30000) {
    if (-not $script:GenLabKey) {
        $wc = New-Object Net.WebClient; $wc.Encoding = [Text.Encoding]::UTF8
        $script:GenLabKey = [string]($wc.DownloadString("$GenLabRoot/config.json") | ConvertFrom-Json).X_API_KEY
    }
    $req = [Net.HttpWebRequest]::Create("$GenLabRoot/api$Path"); $req.Method = 'POST'; $req.Timeout = $TimeoutMs; $req.ReadWriteTimeout = $TimeoutMs
    $req.ContentType = 'application/json; charset=utf-8'; $req.Headers['x-api-key'] = $script:GenLabKey
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Body -Depth 20 -Compress))
    $s = $req.GetRequestStream(); $s.Write($bytes, 0, $bytes.Length); $s.Close()
    $rd = New-Object IO.StreamReader($req.GetResponse().GetResponseStream(), [Text.Encoding]::UTF8)
    try { $r = $rd.ReadToEnd() | ConvertFrom-Json } finally { $rd.Close() }
    if ($r.status -ne 'success') { throw "GenLab 回應錯誤（$Path）：$($r.message)" }
    $r.value
}

# 寫入 User Input、選提示詞、執行 AI 摘要，回傳全文
#   -PromptName：用 GenLab 裡自己的提示詞；-PromptText：直接給提示詞全文（後台照送去的文字執行，prompt_id 只要是有效的就好）
#   -Blank：這筆是「空白資料」（沒有匯入任何病人的檢驗檢查），先確認真的是空的（免得 AI 混進別人的資料），用完把 User Input 清回空白
function Invoke-GenLabSummary([string]$Id, [string]$UserInput, [string]$PromptName = 'AI_ADM', [string]$PromptText = '', [switch]$Blank) {
    $v = Invoke-GenLab '/get_his_data' @{ his_data_id = $Id }
    if ($Blank) { Assert-GenLabBlank $v }
    $prompts = @(Invoke-GenLab '/get_available_prompts' @{ user_id = $v.user_id; medical_specialty = $v.medical_specialty; generation_preset = $v.generation_preset })
    if ($PromptText) { $pr = $prompts | Select-Object -First 1; if (-not $pr) { throw 'GenLab 這筆資料沒有可用的提示詞。' }; $text = $PromptText }
    else {
        $pr = $prompts | Where-Object { $_.short_name -eq $PromptName } | Select-Object -First 1
        if (-not $pr) { throw "GenLab 找不到名為「$PromptName」的提示詞，請先在 GenLab 建立。" }
        $text = $pr.text
    }
    $docs = @($v.reference_documents)
    $ui = $docs | Where-Object { $_.title -eq 'User Input' } | Select-Object -First 1
    if (-not $ui) { $ui = [pscustomobject]@{ title = 'User Input'; text = '' }; $docs = @($ui) + $docs }
    $ui.text = $UserInput
    [void](Invoke-GenLab '/update_his_data' @{ his_data_id = $Id; reference_documents = $docs; prompt_text = $text; prompt_id = $pr._id })
    try {
        $out = [string](Invoke-GenLab '/get_generative_result' @{ his_data_id = $Id; citation_enable = 0; citation_override = 0; use_default_prompt = 0; pii_annotation = 0 } 300000)
        # 輸出層做了 HTML 轉義（' → &#x27;），還原成原本的字；作業填寫的 JSON 也靠這步才解析得了
        if ($out -match '&(#x?[0-9a-fA-F]+|amp|lt|gt|quot|apos|nbsp);') { $out = [System.Net.WebUtility]::HtmlDecode($out) }
        $out
    }
    finally {
        if ($Blank) { $ui.text = ''; try { [void](Invoke-GenLab '/update_his_data' @{ his_data_id = $Id; reference_documents = $docs; prompt_text = ''; prompt_id = '' }) } catch {} }
    }
}

# 直接透過 /upload_his_data 建立全新的 his_data_id 並執行 GenLab AI 摘要（完全免開 MOCLIENT「模擬出題」與 Chrome）
function Invoke-GenLabDirect([string]$UserInput, [string]$PromptName = 'AI_ADM', [string]$PromptText = '', [string]$UserId = '15300', [string]$Specialty = '耳鼻') {
    $uid = if ($UserId) { $UserId.Trim() } else { '15300' }
    $spec = if ($Specialty) { $Specialty.Trim() } else { '耳鼻' }
    $presetsToTry = @('模擬出題', 'Progress Note', 'Admission Note')
    $matchedPreset = '模擬出題'
    $pr = $null
    $text = $PromptText

    # 先找出目標提示詞所在的 generation_preset（AI_ADM 等自訂提示詞位在「模擬出題」/「耳鼻」）
    foreach ($candSpec in @($spec, '耳鼻', 'ENT') | Select-Object -Unique) {
        foreach ($candPre in $presetsToTry) {
            try {
                $prompts = @(Invoke-GenLab '/get_available_prompts' @{ user_id = $uid; medical_specialty = $candSpec; generation_preset = $candPre })
            } catch { continue }
            if (-not $PromptText -and $PromptName) {
                $hit = $prompts | Where-Object { $_.short_name -eq $PromptName } | Select-Object -First 1
                if ($hit) { $pr = $hit; $text = $hit.text; $spec = $candSpec; $matchedPreset = $candPre; break }
            } elseif ($prompts.Count -gt 0) {
                $pr = $prompts | Select-Object -First 1
                $spec = $candSpec; $matchedPreset = $candPre; break
            }
        }
        if ($pr) { break }
    }
    if (-not $pr) {
        if (-not $PromptText -and $PromptName) {
            throw "GenLab 找不到名為「$PromptName」的提示詞，請先在 GenLab 建立或改勾選內建提示詞。"
        }
        throw 'GenLab 查無可用的 prompt_id。'
    }

    $docs = @(@{ title = 'User Input'; text = $UserInput })
    $id = [string](Invoke-GenLab '/upload_his_data' @{
        user_id = $uid; medical_specialty = $spec; generation_preset = $matchedPreset; output = ''; reference_documents = $docs
    })
    if (-not $id) { throw 'GenLab /upload_his_data 未回傳 his_data_id' }

    [void](Invoke-GenLab '/update_his_data' @{ his_data_id = $id; reference_documents = $docs; prompt_text = $text; prompt_id = $pr._id })
    $out = [string](Invoke-GenLab '/get_generative_result' @{ his_data_id = $id; citation_enable = 0; citation_override = 0; use_default_prompt = 0; pii_annotation = 0 } 300000)
    if ($out -match '&(#x?[0-9a-fA-F]+|amp|lt|gt|quot|apos|nbsp);') { $out = [System.Net.WebUtility]::HtmlDecode($out) }
    $out
}

# 空白資料：除了 User Input，其他參考文件（Lab / Exam / Consultation）都不能有實質內容
function Assert-GenLabBlank($V) {
    $full = @($V.reference_documents | Where-Object { $_.title -ne 'User Input' -and "$($_.text)".Trim().Length -gt 50 })
    if ($full.Count) { throw "這筆 GenLab 資料不是空白的（含 $(($full | ForEach-Object { $_.title }) -join '、')），AI 會混進那位病人的資料。請改用沒有匯入任何資料的網址。" }
}
function Get-GenLabIdFromText([string]$T) { $m = [regex]::Match($T, '(?<![0-9a-f])[0-9a-f]{24}(?![0-9a-f])'); if ($m.Success) { $m.Value } else { '' } }
