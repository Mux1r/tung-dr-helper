# Hospital Intranet GMR GenLab API client for OS99 translation & fuzzy self-pay matching

if (-not ('Os99GmrClient' -as [type])) {
    $gmrCs = @'
using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Text;
using System.Web.Script.Serialization;

public static class Os99GmrClient
{
    private const string GenLabRoot = "https://gmr.sltung.com.tw/genlab";
    private static readonly JavaScriptSerializer Json = new JavaScriptSerializer { MaxJsonLength = int.MaxValue };
    private static readonly object KeyLock = new object();
    private static string _cachedApiKey;

    private static string GetApiKey()
    {
        lock (KeyLock)
        {
            if (!string.IsNullOrEmpty(_cachedApiKey)) return _cachedApiKey;
            ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12 | SecurityProtocolType.Tls11 | SecurityProtocolType.Tls;
            var req = (HttpWebRequest)WebRequest.Create(GenLabRoot + "/config.json");
            req.Proxy = null;
            req.Timeout = 10000;
            using (var resp = req.GetResponse())
            using (var sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
            {
                var cfg = Json.Deserialize<Dictionary<string, object>>(sr.ReadToEnd());
                if (cfg != null && cfg.ContainsKey("X_API_KEY") && cfg["X_API_KEY"] != null)
                    _cachedApiKey = cfg["X_API_KEY"].ToString();
            }
            if (string.IsNullOrEmpty(_cachedApiKey))
                throw new Exception("無法從 GenLab config.json 取得 X_API_KEY");
            return _cachedApiKey;
        }
    }

    private static Dictionary<string, object> PostJson(string path, object bodyObj, int timeoutMs)
    {
        string apiKey = GetApiKey();
        var req = (HttpWebRequest)WebRequest.Create(GenLabRoot + "/api" + path);
        req.Proxy = null;
        req.Method = "POST";
        req.Timeout = timeoutMs;
        req.ReadWriteTimeout = timeoutMs;
        req.ContentType = "application/json; charset=utf-8";
        req.Headers["x-api-key"] = apiKey;

        byte[] bytes = Encoding.UTF8.GetBytes(Json.Serialize(bodyObj));
        using (var s = req.GetRequestStream()) { s.Write(bytes, 0, bytes.Length); }

        try
        {
            using (var resp = req.GetResponse())
            using (var sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
            {
                var res = Json.Deserialize<Dictionary<string, object>>(sr.ReadToEnd());
                if (res == null || !res.ContainsKey("status") || (res["status"] ?? "").ToString() != "success")
                {
                    string msg = (res != null && res.ContainsKey("message") && res["message"] != null) ? res["message"].ToString() : "未知錯誤";
                    throw new Exception("GenLab 錯誤 (" + path + "): " + msg);
                }
                return res;
            }
        }
        catch (WebException wex)
        {
            string errBody = "";
            if (wex.Response != null)
            {
                using (var sr = new StreamReader(wex.Response.GetResponseStream(), Encoding.UTF8))
                    errBody = sr.ReadToEnd();
            }
            throw new Exception("GenLab HTTP 錯誤 (" + path + "): " + (string.IsNullOrEmpty(errBody) ? wex.Message : errBody));
        }
    }

    public static string Generate(string userId, string specialty, string dataText, string promptText)
    {
        string uid = "";
        string spec = string.IsNullOrWhiteSpace(specialty) ? "ENT" : specialty.Trim();
        string preset = "Progress Note";

        var upRes = PostJson("/upload_his_data", new
        {
            user_id = uid,
            medical_specialty = spec,
            generation_preset = preset,
            output = "",
            reference_documents = new[]
            {
                new { title = "User Input", text = dataText ?? "" }
            }
        }, 20000);

        string hisDataId = (upRes["value"] ?? "").ToString();
        if (string.IsNullOrEmpty(hisDataId))
            throw new Exception("GenLab upload_his_data 未回傳 his_data_id");

        var prRes = PostJson("/get_available_prompts", new
        {
            user_id = uid,
            medical_specialty = spec,
            generation_preset = preset
        }, 15000);

        string promptId = "";
        var prList = prRes["value"] as ArrayList;
        if (prList != null && prList.Count > 0)
        {
            var first = prList[0] as Dictionary<string, object>;
            if (first != null && first.ContainsKey("_id") && first["_id"] != null)
                promptId = first["_id"].ToString();
        }
        if (string.IsNullOrEmpty(promptId))
            throw new Exception("GenLab 查無可用的 prompt_id");

        PostJson("/update_his_data", new
        {
            his_data_id = hisDataId,
            reference_documents = new[]
            {
                new { title = "User Input", text = dataText ?? "" }
            },
            prompt_text = promptText ?? "",
            prompt_id = promptId
        }, 20000);

        var genRes = PostJson("/get_generative_result", new
        {
            his_data_id = hisDataId,
            citation_enable = 0,
            citation_override = 0,
            use_default_prompt = 0,
            pii_annotation = 0
        }, 120000);

        string output = (genRes["value"] ?? "").ToString();
        if (output.IndexOf('&') >= 0) output = WebUtility.HtmlDecode(output);
        return output;
    }
}
'@
    Add-Type -TypeDefinition $gmrCs -ReferencedAssemblies 'System.Web.Extensions'
}

function Detect-SiteLocal {
    param([string]$Diagnosis, [string]$Procedure)
    $txt = ("$Diagnosis ; $Procedure").ToLowerInvariant() -replace '[’‘`]', "'"
    # RT 也是放射治療的縮寫：先拿掉 s/p RT、post RT、CCRT、CT/RT、RT 2019、RT 70Gy 這類寫法，剩下的 rt 才可能是右側
    $txt = $txt -replace '\b(s\s*/\s*p|status\s+post|post|after|under|during|prior|previous|h/o|hx\s+of|history\s+of|received?|receiving|completed?|adjuvant|palliative|definitive|with|for|and|\+)[\s-]*(c\s*/?\s*t|chemo\w*|op|surgery)?\s*[/+&,-]?\s*\brt\b(?!\s*\.?\s*(side|ear|eye|nose|nasal|neck|vocal|v\.?c|tonsil|thyroid|parotid|com|csom|ome|aom|ac|me|sinus|maxill))', ' '
    $txt = $txt -replace '\bcc?rt\b|\b(c\s*/?\s*t|chemo\w*)\s*[/+&-]\s*rt\b|\brt\s*[/+&-]\s*(c\s*/?\s*t|chemo\w*)\b|\brt\s*\(?\s*(\d|x\s*\d|completed|finished|course|field|dose|induced|related|for\b|on\b|since\b)', ' '
    if ($txt -match '\bbil\b|\bbilat\b|\bbilateral|\bb/l\b|雙側|兩側|雙耳|兩耳|雙眼') { return '雙側' }
    $part = '(ear|eye|nose|nasal|neck|side|vocal|tonsil|thyroid|parotid|submandib\w*|face|facial|cheek|maxill\w*|sinus|hearing|com|csom|ome|aom)\b'
    $hasL = $txt -match "\bleft\b|\bl't\b|\blt\b|\(\s*(l|lt|left)\s*\)|\bl\.?\s*$part|左(?!右)"
    $hasR = $txt -match "\bright\b|\br't\b|\(\s*(r|rt|right)\s*\)|\br\.?\s*$part|(?<!左)右"
    if ($txt -match '\brt\b') {
        # 有腫瘤診斷時，後面沒接部位的 rt 分不出是右側還是放療，不猜
        if ($txt -match "\brt\b\.?\s*$part" -or $txt -notmatch '\bnpc\b|cancer|carcinoma|\bca\b|\bscc\b|tumou?r|lymphoma|malignan|癌|腫瘤') { $hasR = $true }
        elseif (-not $hasR) { return '' }
    }
    if ($hasL -and $hasR) { return '雙側' }
    if ($hasL) { return '左側' }
    if ($hasR) { return '右側' }
    return ''   # 看不出來就留空，由使用者自己選
}

function Invoke-Os99GmrAnalyze {
    param(
        [string]$Diagnosis,
        [string]$Procedure,
        [string]$Remark,
        [array]$UnmatchedSegments,
        [array]$Catalog,
        [string]$UserId = '',
        [string]$Specialty = 'ENT'
    )

    $needSelfPayAi = ($UnmatchedSegments -and $UnmatchedSegments.Count -gt 0)

    $sbData = New-Object System.Text.StringBuilder
    [void]$sbData.AppendLine("手術診斷(原文)：$Diagnosis")
    [void]$sbData.AppendLine("手術名稱(原文)：$Procedure")
    if ($needSelfPayAi) {
        $unmatchedStr = ($UnmatchedSegments | ForEach-Object { $_.raw }) -join ' , '
        [void]$sbData.AppendLine("備註(全文)：$Remark")
        [void]$sbData.AppendLine("待比對之備註片段：$unmatchedStr")
        [void]$sbData.AppendLine("")
        [void]$sbData.AppendLine("=== 院內自費收費代碼對照表 ===")
        [void]$sbData.AppendLine((Format-CatalogCompactForGmr -Catalog $Catalog -UnmatchedSegments $UnmatchedSegments))
    }

    $prompt = @"
你是台灣醫學中心耳鼻喉科(ENT)資深主治醫師，請將手術通知資料整理為手術同意書用的繁體中文專業醫學名詞。
規則：
1. zhDiagnosis：將「手術診斷(原文)」翻譯為簡潔標準的台灣繁體中文醫學診斷（保留左右側或雙側，例如 right com -> 右側慢性中耳炎、bil CRS with NP -> 雙側慢性鼻竇炎合併鼻息肉）。
2. zhProcedure：將「手術名稱(原文)」翻譯為簡潔標準的台灣繁體中文手術名稱（保留左右側或雙側，若原文漏寫側別可依診斷補上，例如 t plasty -> 右側鼓室成形術、FESS -> 功能性內視鏡鼻竇手術）。
3. 【強制固定翻譯對照】（以下縮寫或名詞一律必須嚴格採用指定譯名，不可改成其他譯法）：
   - MLS -> 喉直達鏡顯微手術
   - CHR -> 肥厚性鼻炎
   - R+T、septoplasty -> 鼻中膈鼻道成形術
4. site：手術部位，僅能從以下四選一：「左側」、「右側」、「雙側」、「無左右側之分」。
5. reason：手術原因，僅能二選一：「治療」或「診斷」（切片/biopsy為主選「診斷」，其餘選「治療」）。
6. extraSelfPay：若有提供「待比對之備註片段」與「院內自費收費代碼對照表」，請從對照表中找出對應的「院內收費代碼」（必須完全符合表格中的代碼，不可自行編造），回傳陣列 [{"code":"...","qty":1,"sourceText":"..."}]；若沒有待比對片段或備註只是普通提醒非自費項目，請回傳空陣列 []。
7. 只輸出單一純 JSON 物件，不要加任何說明文字或 markdown 標記。
"@

    $rawOut = [Os99GmrClient]::Generate($UserId, $Specialty, $sbData.ToString(), $prompt)

    # Extract JSON object robustly
    $jsonText = $rawOut.Trim()
    $jsonText = $jsonText -replace '^```(?:json)?\s*', '' -replace '\s*```$', ''
    $start = $jsonText.IndexOf('{')
    $end = $jsonText.LastIndexOf('}')
    if ($start -ge 0 -and $end -gt $start) {
        $jsonText = $jsonText.Substring($start, $end - $start + 1)
    }

    $parsed = $jsonText | ConvertFrom-Json
    $validSites = @('左側', '右側', '雙側', '無左右側之分')
    $site = if ($parsed.site -and ($validSites -contains $parsed.site)) { $parsed.site } else { Detect-SiteLocal -Diagnosis $Diagnosis -Procedure $Procedure }
    $reason = if ($parsed.reason -eq '診斷') { '診斷' } else { '治療' }

    # Validate any extraSelfPay codes against catalog
    $extraMatched = @()
    if ($parsed.extraSelfPay -and $Catalog) {
        $byNorm = @{}
        foreach ($c in $Catalog) { $byNorm[$c.normCode] = $c }
        foreach ($ep in $parsed.extraSelfPay) {
            if (-not $ep.code) { continue }
            $nc = Normalize-CodeToken $ep.code
            if ($byNorm.ContainsKey($nc)) {
                $catItem = $byNorm[$nc]
                $q = if ($ep.qty -and [int]$ep.qty -gt 0) { [int]$ep.qty } else { 1 }
                $extraMatched += [PSCustomObject]@{
                    code       = $catItem.code
                    name       = $catItem.name
                    price      = $catItem.price
                    category   = $catItem.category
                    qty        = $q
                    sourceText = if ($ep.sourceText) { $ep.sourceText } else { $ep.code }
                    confidence = 'gmr'
                }
            }
        }
    }

    return [PSCustomObject]@{
        zhDiagnosis  = ($parsed.zhDiagnosis + '').Trim()
        zhProcedure  = ($parsed.zhProcedure + '').Trim()
        site         = $site
        reason       = $reason
        extraSelfPay = $extraMatched
        rawOutput    = $rawOut
    }
}
