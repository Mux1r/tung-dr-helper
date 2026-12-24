using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Text;
using System.Web.Script.Serialization;

namespace OrClientTool
{
    public static class GmrClient
    {
        private const string GenLabRoot = "https://gmr.sltung.com.tw/genlab";
        private static JavaScriptSerializer NewJson() { return new JavaScriptSerializer { MaxJsonLength = int.MaxValue }; }
        private static readonly object KeyLock = new object();
        private static string _cachedApiKey;
        private static readonly object PromptIdLock = new object();
        private static readonly Dictionary<string, string> PromptIdCache = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

        private static string GetCachedPromptId(string uid, string spec, string preset)
        {
            string key = uid + "|" + spec + "|" + preset;
            lock (PromptIdLock)
            {
                string cached;
                if (PromptIdCache.TryGetValue(key, out cached) && !string.IsNullOrEmpty(cached))
                    return cached;
            }
            var prRes = PostJson("/get_available_prompts", new
            {
                user_id = uid,
                medical_specialty = spec,
                generation_preset = preset
            }, 15000);

            string promptId = "";
            var prList = prRes["value"] as System.Collections.ArrayList;
            if (prList != null && prList.Count > 0)
            {
                var first = prList[0] as Dictionary<string, object>;
                if (first != null && first.ContainsKey("_id") && first["_id"] != null)
                    promptId = first["_id"].ToString();
            }
            if (string.IsNullOrEmpty(promptId))
                throw new Exception("GenLab 查無可用的 prompt_id");
            lock (PromptIdLock)
            {
                PromptIdCache[key] = promptId;
            }
            return promptId;
        }

        private static string GetApiKey()
        {
            lock (KeyLock)
            {
                if (!string.IsNullOrEmpty(_cachedApiKey)) return _cachedApiKey;
                ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
                var req = (HttpWebRequest)WebRequest.Create(GenLabRoot + "/config.json");
                req.Proxy = null; // Intranet host — bypass hospital outbound proxy
                req.Timeout = 10000;
                using (var resp = req.GetResponse())
                using (var sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                {
                    var cfg = NewJson().Deserialize<Dictionary<string, object>>(sr.ReadToEnd());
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
            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            var json = NewJson();
            for (int attempt = 0; attempt < 2; attempt++)
            {
                string apiKey = GetApiKey();
                var req = (HttpWebRequest)WebRequest.Create(GenLabRoot + "/api" + path);
                req.Proxy = null;
                req.Method = "POST";
                req.Timeout = timeoutMs;
                req.ReadWriteTimeout = timeoutMs;
                req.ContentType = "application/json; charset=utf-8";
                req.Headers["x-api-key"] = apiKey;

                byte[] bytes = Encoding.UTF8.GetBytes(json.Serialize(bodyObj));
                using (var s = req.GetRequestStream()) { s.Write(bytes, 0, bytes.Length); }

                try
                {
                    using (var resp = req.GetResponse())
                    using (var sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                    {
                        var res = json.Deserialize<Dictionary<string, object>>(sr.ReadToEnd());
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
                    int statusCode = 0;
                    string errBody = "";
                    if (wex.Response != null)
                    {
                        using (var errResp = wex.Response)
                        {
                            var hResp = errResp as HttpWebResponse;
                            if (hResp != null) statusCode = (int)hResp.StatusCode;
                            using (var sr = new StreamReader(errResp.GetResponseStream(), Encoding.UTF8))
                                errBody = sr.ReadToEnd();
                        }
                    }
                    if (attempt == 0 && (statusCode == 401 || statusCode == 403))
                    {
                        lock (KeyLock) { _cachedApiKey = null; }
                        continue;
                    }
                    throw new Exception("GenLab HTTP 錯誤 (" + path + "): " + (string.IsNullOrEmpty(errBody) ? wex.Message : errBody));
                }
            }
            throw new Exception("GenLab 呼叫失敗 (" + path + ")");
        }

        public static string GenerateBriefing(string userId, string specialty, string clinicalDataText, string promptText)
        {
            var docs = new List<Dictionary<string, string>>
            {
                new Dictionary<string, string> { { "title", "User Input" }, { "text", clinicalDataText ?? "" } }
            };
            return GenerateBriefingWithDocs(userId, specialty, docs, promptText);
        }

        public static string GenerateBriefingWithDocs(string userId, string specialty, List<Dictionary<string, string>> referenceDocs, string promptText)
        {
            string uid = string.IsNullOrWhiteSpace(userId) ? "15300" : userId.Trim();
            string spec = string.IsNullOrWhiteSpace(specialty) ? "ENT" : specialty.Trim();
            string preset = "Progress Note";

            var docs = new List<Dictionary<string, string>>();
            if (referenceDocs != null)
            {
                foreach (var d in referenceDocs)
                {
                    if (d == null) continue;
                    string title = d.ContainsKey("title") && d["title"] != null ? d["title"].Trim() : "";
                    string text = d.ContainsKey("text") && d["text"] != null ? d["text"].Trim() : "";
                    if (!string.IsNullOrEmpty(title) && !string.IsNullOrEmpty(text))
                        docs.Add(new Dictionary<string, string> { { "title", title }, { "text", text } });
                }
            }
            if (docs.Count == 0)
                docs.Add(new Dictionary<string, string> { { "title", "User Input" }, { "text", "" } });

            // 1. Upload HIS clinical data directly to create a fresh his_data_id (no MOCLIENT UI needed!)
            var upRes = PostJson("/upload_his_data", new
            {
                user_id = uid,
                medical_specialty = spec,
                generation_preset = preset,
                output = "",
                reference_documents = docs
            }, 20000);

            string hisDataId = (upRes["value"] ?? "").ToString();
            if (string.IsNullOrEmpty(hisDataId))
                throw new Exception("GenLab upload_his_data 未回傳 his_data_id");

            // 2. Get cached valid prompt_id for this preset & attach custom prompt_text
            string promptId = GetCachedPromptId(uid, spec, preset);

            // 3. Attach custom prompt_text + categorized clinical reference documents
            try
            {
                PostJson("/update_his_data", new
                {
                    his_data_id = hisDataId,
                    reference_documents = docs,
                    prompt_text = promptText ?? "",
                    prompt_id = promptId
                }, 20000);
            }
            catch
            {
                lock (PromptIdLock) { PromptIdCache.Remove(uid + "|" + spec + "|" + preset); }
                promptId = GetCachedPromptId(uid, spec, preset);
                PostJson("/update_his_data", new
                {
                    his_data_id = hisDataId,
                    reference_documents = docs,
                    prompt_text = promptText ?? "",
                    prompt_id = promptId
                }, 20000);
            }

            // 4. Run hospital AI generation
            var genRes = PostJson("/get_generative_result", new
            {
                his_data_id = hisDataId,
                citation_enable = 0,
                citation_override = 0,
                use_default_prompt = 0,
                pii_annotation = 0
            }, 180000);

            string output = (genRes["value"] ?? "").ToString();
            if (output.IndexOf('&') >= 0)
                output = WebUtility.HtmlDecode(output);
            return output;
        }
    }
}
