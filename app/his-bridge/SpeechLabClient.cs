using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

namespace OrClientTool
{
    public class SpeechLabException : Exception
    {
        public int StatusCode { get; private set; }
        public bool IsAuthError { get; private set; }
        public bool SignedInElsewhere { get; private set; }

        public SpeechLabException(int statusCode, string message, bool signedInElsewhere = false)
            : base(message)
        {
            StatusCode = statusCode;
            IsAuthError = (statusCode == 401);
            SignedInElsewhere = signedInElsewhere;
        }
    }

    public static class SpeechLabClient
    {
        private const string SpeechLabRoot = "https://gmr.sltung.com.tw/speechlab/api/v1";
        private static JavaScriptSerializer NewJson() { return new JavaScriptSerializer { MaxJsonLength = int.MaxValue }; }

        private static string ReadErrorDetail(WebException wex, out int statusCode, out bool signedInElsewhere)
        {
            statusCode = 502;
            signedInElsewhere = false;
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
            string detail = "";
            if (!string.IsNullOrWhiteSpace(errBody))
            {
                try
                {
                    var obj = NewJson().Deserialize<Dictionary<string, object>>(errBody);
                    if (obj != null)
                    {
                        if (obj.ContainsKey("detail") && obj["detail"] != null)
                            detail = obj["detail"].ToString();
                        else if (obj.ContainsKey("message") && obj["message"] != null)
                            detail = obj["message"].ToString();
                        else if (obj.ContainsKey("error") && obj["error"] != null)
                            detail = obj["error"].ToString();
                    }
                }
                catch { }
            }
            if (statusCode == 401 && string.Equals(detail, "Signed in on another device", StringComparison.OrdinalIgnoreCase))
            {
                signedInElsewhere = true;
                return "此帳號已在另一部裝置登入，請重新登入";
            }
            if (!string.IsNullOrWhiteSpace(detail)) return detail;
            return !string.IsNullOrWhiteSpace(errBody) ? errBody : wex.Message;
        }

        private static Dictionary<string, object> SendJson(string method, string path, string token, object bodyObj, int timeoutMs)
        {
            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            var json = NewJson();
            var req = (HttpWebRequest)WebRequest.Create(SpeechLabRoot + path);
            req.Proxy = null; // Intranet host — bypass hospital outbound proxy
            req.Method = method;
            req.Timeout = timeoutMs;
            req.ReadWriteTimeout = timeoutMs;
            req.Accept = "application/json";
            if (!string.IsNullOrWhiteSpace(token))
                req.Headers["Authorization"] = "Bearer " + token.Trim();

            if (bodyObj != null && (method == "POST" || method == "PUT" || method == "PATCH"))
            {
                req.ContentType = "application/json; charset=utf-8";
                byte[] bytes = Encoding.UTF8.GetBytes(json.Serialize(bodyObj));
                using (var s = req.GetRequestStream()) { s.Write(bytes, 0, bytes.Length); }
            }
            else if (method == "POST" || method == "PUT" || method == "PATCH")
            {
                req.ContentLength = 0;
            }

            try
            {
                using (var resp = (HttpWebResponse)req.GetResponse())
                using (var sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                {
                    string raw = sr.ReadToEnd();
                    if (string.IsNullOrWhiteSpace(raw)) return new Dictionary<string, object>();
                    var res = json.Deserialize<Dictionary<string, object>>(raw);
                    return res ?? new Dictionary<string, object>();
                }
            }
            catch (WebException wex)
            {
                int code;
                bool elsewhere;
                string msg = ReadErrorDetail(wex, out code, out elsewhere);
                throw new SpeechLabException(code, msg, elsewhere);
            }
        }

        private static Dictionary<string, object> SendMultipart(
            string path,
            string token,
            byte[] fileBytes,
            string fileName,
            string fileContentType,
            Dictionary<string, string> fields,
            int timeoutMs)
        {
            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            string boundary = "----SpeechLabBoundary" + Guid.NewGuid().ToString("N");
            var req = (HttpWebRequest)WebRequest.Create(SpeechLabRoot + path);
            req.Proxy = null;
            req.Method = "POST";
            req.Timeout = timeoutMs;
            req.ReadWriteTimeout = timeoutMs;
            req.ContentType = "multipart/form-data; boundary=" + boundary;
            req.Accept = "application/json";
            if (!string.IsNullOrWhiteSpace(token))
                req.Headers["Authorization"] = "Bearer " + token.Trim();

            string safeFileName = string.IsNullOrWhiteSpace(fileName) ? "upload.bin" : fileName.Replace("\"", "").Replace("\r", "").Replace("\n", "");
            string safeMime = string.IsNullOrWhiteSpace(fileContentType) ? "application/octet-stream" : fileContentType;

            using (var ms = new MemoryStream())
            {
                if (fields != null)
                {
                    foreach (var kv in fields)
                    {
                        if (string.IsNullOrEmpty(kv.Value)) continue;
                        string part = "--" + boundary + "\r\n"
                            + "Content-Disposition: form-data; name=\"" + kv.Key + "\"\r\n\r\n"
                            + kv.Value + "\r\n";
                        byte[] pb = Encoding.UTF8.GetBytes(part);
                        ms.Write(pb, 0, pb.Length);
                    }
                }
                string fileHead = "--" + boundary + "\r\n"
                    + "Content-Disposition: form-data; name=\"file\"; filename=\"" + safeFileName + "\"\r\n"
                    + "Content-Type: " + safeMime + "\r\n\r\n";
                byte[] fhBytes = Encoding.UTF8.GetBytes(fileHead);
                ms.Write(fhBytes, 0, fhBytes.Length);
                ms.Write(fileBytes, 0, fileBytes.Length);

                byte[] tail = Encoding.UTF8.GetBytes("\r\n--" + boundary + "--\r\n");
                ms.Write(tail, 0, tail.Length);

                byte[] payload = ms.ToArray();
                req.ContentLength = payload.Length;
                using (var s = req.GetRequestStream()) { s.Write(payload, 0, payload.Length); }
            }

            try
            {
                using (var resp = (HttpWebResponse)req.GetResponse())
                using (var sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                {
                    string raw = sr.ReadToEnd();
                    if (string.IsNullOrWhiteSpace(raw)) return new Dictionary<string, object>();
                    var res = NewJson().Deserialize<Dictionary<string, object>>(raw);
                    return res ?? new Dictionary<string, object>();
                }
            }
            catch (WebException wex)
            {
                int code;
                bool elsewhere;
                string msg = ReadErrorDetail(wex, out code, out elsewhere);
                throw new SpeechLabException(code, msg, elsewhere);
            }
        }

        private static string Str(Dictionary<string, object> d, string key)
        {
            if (d == null || !d.ContainsKey(key) || d[key] == null) return "";
            return d[key].ToString();
        }

        public static Dictionary<string, object> Login(string username, string password, string deviceId, string deviceType)
        {
            if (string.IsNullOrWhiteSpace(username) || string.IsNullOrEmpty(password))
                throw new SpeechLabException(400, "請輸入帳號與密碼");

            string devId = string.IsNullOrWhiteSpace(deviceId) ? Guid.NewGuid().ToString() : deviceId.Trim();
            string devType = (deviceType == "mobile" || deviceType == "computer") ? deviceType : "computer";

            var res = SendJson("POST", "/auth/login", null, new
            {
                username = username.Trim(),
                password = password,
                device_id = devId,
                device_type = devType
            }, 15000);

            string accessToken = Str(res, "access_token");
            string refreshToken = Str(res, "refresh_token");
            Dictionary<string, object> user = null;
            if (!string.IsNullOrEmpty(accessToken))
            {
                try { user = Me(accessToken); } catch { }
            }
            var outObj = new Dictionary<string, object>();
            outObj["access_token"] = accessToken;
            outObj["refresh_token"] = refreshToken;
            outObj["device_id"] = devId;
            if (user != null) outObj["user"] = user;
            return outObj;
        }

        public static Dictionary<string, object> Refresh(string refreshToken)
        {
            if (string.IsNullOrWhiteSpace(refreshToken))
                throw new SpeechLabException(400, "缺少 refresh_token");
            return SendJson("POST", "/auth/refresh", null, new { refresh_token = refreshToken.Trim() }, 15000);
        }

        public static Dictionary<string, object> Me(string token)
        {
            if (string.IsNullOrWhiteSpace(token))
                throw new SpeechLabException(401, "尚未登入 SpeechLab");
            return SendJson("GET", "/auth/me", token, null, 10000);
        }

        public static object GetNoteFormats(string token)
        {
            if (string.IsNullOrWhiteSpace(token))
                throw new SpeechLabException(401, "尚未登入 SpeechLab");
            var res = SendJson("GET", "/note-formats", token, null, 15000);
            return res.ContainsKey("items") ? res["items"] : new object[0];
        }

        public static object GetImagePrompts(string token)
        {
            if (string.IsNullOrWhiteSpace(token))
                throw new SpeechLabException(401, "尚未登入 SpeechLab");
            var res = SendJson("GET", "/image-caption-prompts", token, null, 15000);
            return res.ContainsKey("items") ? res["items"] : new object[0];
        }

        private static Dictionary<string, object> PollRecordUntilDone(string token, string recordId, int timeoutSec)
        {
            if (timeoutSec < 15) timeoutSec = 15;
            if (timeoutSec > 300) timeoutSec = 300;
            var sw = System.Diagnostics.Stopwatch.StartNew();
            int attempt = 0;
            Dictionary<string, object> last = null;
            while (sw.Elapsed.TotalSeconds < timeoutSec)
            {
                int delayMs = attempt < 4 ? 600 : (attempt < 14 ? 1000 : 1500);
                Thread.Sleep(delayMs);
                attempt++;
                last = SendJson("GET", "/records/" + Uri.EscapeDataString(recordId), token, null, 15000);
                string status = Str(last, "status").ToUpperInvariant();
                if (status == "COMPLETED" || status == "FAILED")
                    return last;
            }
            if (last != null) return last;
            throw new SpeechLabException(504, "語音／圖片辨識逾時，請稍後再試");
        }

        public static Dictionary<string, object> TranscribeAudio(
            string token,
            byte[] audioBytes,
            string fileName,
            string contentType,
            string patientId,
            bool deleteAudio,
            int timeoutSec)
        {
            if (string.IsNullOrWhiteSpace(token))
                throw new SpeechLabException(401, "尚未登入 SpeechLab");
            if (audioBytes == null || audioBytes.Length == 0)
                throw new SpeechLabException(400, "音檔內容為空");

            string targetPatient = string.IsNullOrWhiteSpace(patientId) ? "__personal_note__" : patientId.Trim();
            string fn = string.IsNullOrWhiteSpace(fileName) ? "recording.webm" : fileName.Trim();
            string ct = string.IsNullOrWhiteSpace(contentType) ? "audio/webm" : contentType.Trim();

            var fields = new Dictionary<string, string>();
            fields["recorded_at"] = DateTime.UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ");
            fields["client_upload_id"] = Guid.NewGuid().ToString();

            var uploaded = SendMultipart(
                "/patients/" + Uri.EscapeDataString(targetPatient) + "/records/audio",
                token,
                audioBytes,
                fn,
                ct,
                fields,
                120000);

            string recordId = Str(uploaded, "id");
            if (string.IsNullOrEmpty(recordId))
                throw new SpeechLabException(502, "SpeechLab 上傳音檔未回傳 record id");

            string status = Str(uploaded, "status").ToUpperInvariant();
            var finalRec = uploaded;
            if (status != "COMPLETED" && status != "FAILED")
                finalRec = PollRecordUntilDone(token, recordId, timeoutSec > 0 ? timeoutSec : 180);

            status = Str(finalRec, "status").ToUpperInvariant();
            if (status == "FAILED")
            {
                string errMsg = Str(finalRec, "error_message");
                throw new SpeechLabException(500, string.IsNullOrWhiteSpace(errMsg) ? "語音轉文字失敗" : errMsg);
            }

            if (deleteAudio && status == "COMPLETED")
            {
                try { SendJson("DELETE", "/records/" + Uri.EscapeDataString(recordId) + "/audio", token, null, 10000); }
                catch { }
            }

            var result = new Dictionary<string, object>();
            result["id"] = recordId;
            result["patient_id"] = targetPatient;
            result["status"] = status;
            result["short_title"] = Str(finalRec, "short_title");
            result["transcript"] = Str(finalRec, "transcript");
            if (finalRec.ContainsKey("audio_duration_sec")) result["audio_duration_sec"] = finalRec["audio_duration_sec"];
            if (finalRec.ContainsKey("stt_duration_ms")) result["stt_duration_ms"] = finalRec["stt_duration_ms"];
            return result;
        }

        public static Dictionary<string, object> OcrImage(
            string token,
            byte[] imageBytes,
            string fileName,
            string contentType,
            string promptId,
            string patientId,
            int timeoutSec)
        {
            if (string.IsNullOrWhiteSpace(token))
                throw new SpeechLabException(401, "尚未登入 SpeechLab");
            if (imageBytes == null || imageBytes.Length == 0)
                throw new SpeechLabException(400, "圖片內容為空");

            string pid = string.IsNullOrWhiteSpace(promptId) ? "" : promptId.Trim();
            if (string.IsNullOrEmpty(pid))
            {
                var prompts = GetImagePrompts(token) as ArrayList;
                if (prompts != null && prompts.Count > 0)
                {
                    var first = prompts[0] as Dictionary<string, object>;
                    if (first != null && first.ContainsKey("id") && first["id"] != null)
                        pid = first["id"].ToString();
                }
                if (string.IsNullOrEmpty(pid))
                    throw new SpeechLabException(400, "查無可用的圖片辨識提示詞 (prompt_id)");
            }

            string targetPatient = string.IsNullOrWhiteSpace(patientId) ? "__personal_note__" : patientId.Trim();
            string fn = string.IsNullOrWhiteSpace(fileName) ? "photo.jpg" : fileName.Trim();
            string ct = string.IsNullOrWhiteSpace(contentType) ? "image/jpeg" : contentType.Trim();

            var fields = new Dictionary<string, string>();
            fields["prompt_id"] = pid;
            fields["recorded_at"] = DateTime.UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ");
            fields["client_upload_id"] = Guid.NewGuid().ToString();

            var uploaded = SendMultipart(
                "/patients/" + Uri.EscapeDataString(targetPatient) + "/records/ocr",
                token,
                imageBytes,
                fn,
                ct,
                fields,
                120000);

            string recordId = Str(uploaded, "id");
            if (string.IsNullOrEmpty(recordId))
                throw new SpeechLabException(502, "SpeechLab 上傳圖片未回傳 record id");

            string status = Str(uploaded, "status").ToUpperInvariant();
            var finalRec = uploaded;
            if (status != "COMPLETED" && status != "FAILED")
                finalRec = PollRecordUntilDone(token, recordId, timeoutSec > 0 ? timeoutSec : 120);

            status = Str(finalRec, "status").ToUpperInvariant();
            if (status == "FAILED")
            {
                string errMsg = Str(finalRec, "error_message");
                throw new SpeechLabException(500, string.IsNullOrWhiteSpace(errMsg) ? "圖片辨識失敗" : errMsg);
            }

            var result = new Dictionary<string, object>();
            result["id"] = recordId;
            result["patient_id"] = targetPatient;
            result["prompt_id"] = pid;
            result["status"] = status;
            result["short_title"] = Str(finalRec, "short_title");
            result["transcript"] = Str(finalRec, "transcript");
            return result;
        }

        public static Dictionary<string, object> GenerateNote(
            string token,
            string patientId,
            List<string> recordIds,
            string noteFormatName,
            string timezone)
        {
            if (string.IsNullOrWhiteSpace(token))
                throw new SpeechLabException(401, "尚未登入 SpeechLab");
            if (recordIds == null || recordIds.Count == 0)
                throw new SpeechLabException(400, "請提供至少一筆 record_ids");

            string targetPatient = string.IsNullOrWhiteSpace(patientId) ? "__personal_note__" : patientId.Trim();
            string tz = string.IsNullOrWhiteSpace(timezone) ? "Asia/Taipei" : timezone.Trim();

            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            var json = NewJson();
            var req = (HttpWebRequest)WebRequest.Create(
                SpeechLabRoot + "/patients/" + Uri.EscapeDataString(targetPatient) + "/notes/preview/stream");
            req.Proxy = null;
            req.Method = "POST";
            req.Timeout = 180000;
            req.ReadWriteTimeout = 180000;
            req.ContentType = "application/json; charset=utf-8";
            req.Headers["Authorization"] = "Bearer " + token.Trim();

            var bodyMap = new Dictionary<string, object>();
            bodyMap["record_ids"] = recordIds;
            bodyMap["transcript_note_ids"] = new object[0];
            bodyMap["timezone"] = tz;
            if (!string.IsNullOrWhiteSpace(noteFormatName))
                bodyMap["note_format_name"] = noteFormatName.Trim();

            byte[] bytes = Encoding.UTF8.GetBytes(json.Serialize(bodyMap));
            using (var s = req.GetRequestStream()) { s.Write(bytes, 0, bytes.Length); }

            try
            {
                using (var resp = (HttpWebResponse)req.GetResponse())
                using (var sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                {
                    var deltaSb = new StringBuilder();
                    Dictionary<string, object> finalObj = null;
                    string line;
                    while ((line = sr.ReadLine()) != null)
                    {
                        string trimmed = line.Trim();
                        if (string.IsNullOrEmpty(trimmed)) continue;
                        Dictionary<string, object> item = null;
                        try { item = json.Deserialize<Dictionary<string, object>>(trimmed); } catch { continue; }
                        if (item == null) continue;
                        string type = Str(item, "type");
                        if (type == "delta")
                        {
                            deltaSb.Append(Str(item, "text"));
                        }
                        else if (type == "error")
                        {
                            string err = Str(item, "message");
                            throw new SpeechLabException(500, string.IsNullOrWhiteSpace(err) ? "筆記生成失敗" : err);
                        }
                        else
                        {
                            finalObj = item;
                        }
                    }

                    var outObj = new Dictionary<string, object>();
                    outObj["title"] = finalObj != null ? Str(finalObj, "title") : "";
                    string content = finalObj != null ? Str(finalObj, "content") : "";
                    if (string.IsNullOrEmpty(content)) content = deltaSb.ToString();
                    outObj["content"] = content;
                    outObj["record_ids"] = recordIds;
                    return outObj;
                }
            }
            catch (WebException wex)
            {
                int code;
                bool elsewhere;
                string msg = ReadErrorDetail(wex, out code, out elsewhere);
                throw new SpeechLabException(code, msg, elsewhere);
            }
        }
    }
}
