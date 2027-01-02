using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

namespace OrClientTool
{
    public class OrWebServer
    {
        private readonly int _port;
        private readonly string _webRoot;
        private readonly string _pin;
        private readonly object _funnelPinLock = new object();
        private readonly object _indexCacheLock = new object();
        private DateTime _cachedIndexMtime = DateTime.MinValue;
        private byte[] _cachedIndexRaw = null;
        private byte[] _cachedIndexGzip = null;
        private string _cachedIndexVer = "";
        private string _cachedFunnelPin = "";
        private DateTime _cachedFunnelPinMtime = DateTime.MinValue;
        private string _cachedFunnelPinPath = "";
        private class FunnelHashEntry
        {
            public string Role;
            public string Salt;
            public string ExpectedHex;
        }
        private List<FunnelHashEntry> _cachedFunnelHashes = new List<FunnelHashEntry>();
        private string _cachedFunnelHashKey = null;
        // 在叢集控制台改的 PIN 存在節點本機（不進 git，才不會擋住自動更新），同角色時優先於 funnel-pin.sha256
        private const string LocalPinFile = "funnel-pin.local.sha256";
        // 身分組管理設定（管理員／ENT 員編白名單與動態功能權限矩陣），存在節點本機不進 git
        private const string LocalRolesFile = "roles.local.json";
        private readonly object _rolesLock = new object();
        private Dictionary<string, object> _cachedRolesConfig = null;
        private DateTime _cachedRolesMtime = DateTime.MinValue;
        private HashSet<string> _cachedEntDivEmpNos = null;
        private DateTime _cachedEntDivAt = DateTime.MinValue;

        private class PinFailState
        {
            public int Count;
            public DateTime LockedUntilUtc;
        }
        private readonly object _pinFailLock = new object();
        private readonly Dictionary<string, PinFailState> _pinFails = new Dictionary<string, PinFailState>(StringComparer.OrdinalIgnoreCase);
        private string _orServer;
        private string _moServer;
        private TcpListener _listener;
        private volatile bool _running;
        private readonly DateTime _startedAt = DateTime.Now;
        private readonly object _gitInfoLock = new object();
        private string _gitSha = "";
        private string _gitDate = "";
        private string _gitSubject = "";
        private DateTime _gitInfoAt = DateTime.MinValue;

        // Cached metadata
        private readonly object _metaLock = new object();
        private string _cachedMetaJson;
        private DateTime _metaCachedAt = DateTime.MinValue;
        private HashSet<string> _resignedDoctors;
        private DateTime _resignedCachedAt = DateTime.MinValue;
        private readonly Dictionary<string, string> _empNameCache = new Dictionary<string, string>();
        private readonly Dictionary<int, string[]> _birthCache = new Dictionary<int, string[]>(); // chart -> [born_yy, born_mmdd]
        private readonly Dictionary<int, string> _divDocCache = new Dictionary<int, string>();
        private readonly Dictionary<short, HashSet<string>> _divDocCodesCache = new Dictionary<short, HashSet<string>>();
        private Dictionary<string, string> _doctorNameMap;
        private Dictionary<string, string> _divisionNameMap;
        private readonly Dictionary<string, string[]> _chartLookup = new Dictionary<string, string[]>(); // chart -> [vsn, idNo, admitDate, fallbackDx]
        private readonly object _orCacheLock = new object();
        private readonly Dictionary<string, KeyValuePair<DateTime, Dictionary<string, List<Dictionary<string, object>>>>> _orDivCache =
            new Dictionary<string, KeyValuePair<DateTime, Dictionary<string, List<Dictionary<string, object>>>>>();
        private readonly Dictionary<int, KeyValuePair<DateTime, List<Dictionary<string, object>>>> _orChartCache =
            new Dictionary<int, KeyValuePair<DateTime, List<Dictionary<string, object>>>>();
        private readonly Dictionary<string, KeyValuePair<DateTime, Dictionary<string, Dictionary<string, string>>>> _orRoomRegCache =
            new Dictionary<string, KeyValuePair<DateTime, Dictionary<string, Dictionary<string, string>>>>();
        private sealed class DicomSeriesMeta
        {
            public string SeriesUid = "";
            public int SeriesNum = int.MaxValue;
            public string Label = "";
        }

        private readonly object _pacsLock = new object();
        private readonly Dictionary<string, string> _pacsWadoCache = new Dictionary<string, string>(StringComparer.Ordinal);
        private readonly Queue<string> _pacsWadoOrder = new Queue<string>();
        private readonly Dictionary<string, DicomSeriesMeta> _pacsDicomMetaCache = new Dictionary<string, DicomSeriesMeta>(StringComparer.Ordinal);

        private static readonly JavaScriptSerializer Json = new JavaScriptSerializer { MaxJsonLength = int.MaxValue };

        public OrWebServer(int port, string webRoot, string preferredOrServer, string pin)
        {
            _port = port;
            _webRoot = webRoot;
            _pin = (pin ?? "").Trim();
            _orServer = MidasClient.FindWorkingServer(preferredOrServer);
            _moServer = "";
            ThreadPool.QueueUserWorkItem(_ => { try { _moServer = MoClient.FindWorkingMoServer(""); } catch { } });
        }

        public string OrServerName { get { string cur = MidasClient.CurrentServer; return !string.IsNullOrEmpty(cur) ? cur : _orServer; } }
        public string MoServerName { get { return _moServer; } }

        public void Start()
        {
            _listener = new TcpListener(IPAddress.Any, _port);
            _listener.Start();
            _running = true;

            ThreadPool.QueueUserWorkItem(_ => AcceptLoop());
        }

        public void Stop()
        {
            _running = false;
            try { if (_listener != null) _listener.Stop(); } catch { }
        }

        private void AcceptLoop()
        {
            while (_running)
            {
                try
                {
                    TcpClient client = _listener.AcceptTcpClient();
                    ThreadPool.QueueUserWorkItem(_ => HandleClient(client));
                }
                catch
                {
                    if (!_running) break;
                }
            }
        }

        private static string ReadHeaderBlock(NetworkStream ns, out byte[] leftover)
        {
            var ms = new MemoryStream();
            byte[] buf = new byte[4096];
            leftover = new byte[0];
            while (ms.Length < 65536)
            {
                int n = ns.Read(buf, 0, buf.Length);
                if (n <= 0) break;
                ms.Write(buf, 0, n);
                byte[] arr = ms.ToArray();
                for (int i = 0; i <= arr.Length - 4; i++)
                {
                    if (arr[i] == 13 && arr[i + 1] == 10 && arr[i + 2] == 13 && arr[i + 3] == 10)
                    {
                        int bodyStart = i + 4;
                        int rem = arr.Length - bodyStart;
                        if (rem > 0)
                        {
                            leftover = new byte[rem];
                            Buffer.BlockCopy(arr, bodyStart, leftover, 0, rem);
                        }
                        return Encoding.ASCII.GetString(arr, 0, i);
                    }
                }
            }
            return Encoding.ASCII.GetString(ms.ToArray());
        }

        private void HandleClient(TcpClient client)
        {
            using (client)
            {
                client.ReceiveTimeout = 15000;
                client.SendTimeout = 180000;
                try
                {
                    using (NetworkStream ns = client.GetStream())
                    {
                        byte[] leftover;
                        string headerBlock = ReadHeaderBlock(ns, out leftover);
                        if (string.IsNullOrEmpty(headerBlock)) return;

                        string[] headerLines = headerBlock.Split(new[] { "\r\n" }, StringSplitOptions.None);
                        if (headerLines.Length == 0) return;

                        string[] parts = headerLines[0].Split(' ');
                        if (parts.Length < 2) return;
                        string method = parts[0].ToUpperInvariant();
                        string rawUrl = parts[1];

                        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                        for (int i = 1; i < headerLines.Length; i++)
                        {
                            int idx = headerLines[i].IndexOf(':');
                            if (idx > 0)
                            {
                                headers[headerLines[i].Substring(0, idx).Trim()] = headerLines[i].Substring(idx + 1).Trim();
                            }
                        }

                        string origin = headers.ContainsKey("Origin") ? headers["Origin"] : "";
                        string corsOrigin = ResolveCorsOrigin(origin);

                        // 擋 DNS rebinding：外部網頁可以把自己的網域改指到 127.0.0.1，但瀏覽器送來的 Host 仍是那個網域
                        if (!IsAllowedHost(headers.ContainsKey("Host") ? headers["Host"] : ""))
                        {
                            SendJson(ns, 403, new { error = "不接受這個網址名稱。請改用 127.0.0.1、這台電腦的名稱或 IP、或 Tailscale 網址連線。" }, "");
                            return;
                        }

                        if (method == "OPTIONS")
                        {
                            SendResponse(ns, 204, "No Content", "text/plain", new byte[0], corsOrigin);
                            return;
                        }

                        string path = rawUrl;
                        string queryStr = "";
                        int qIdx = rawUrl.IndexOf('?');
                        if (qIdx >= 0)
                        {
                            path = rawUrl.Substring(0, qIdx);
                            queryStr = rawUrl.Substring(qIdx + 1);
                        }

                        bool isBinaryUpload = path.Equals("/api/speech/transcribe", StringComparison.OrdinalIgnoreCase)
                            || path.Equals("/api/speech/ocr", StringComparison.OrdinalIgnoreCase);

                        // Read exact Content-Length raw bytes; preserve raw bytes for binary audio/image uploads
                        string requestBody = "";
                        byte[] requestBodyBytes = null;
                        if (method == "POST" && headers.ContainsKey("Content-Length"))
                        {
                            int contentLen;
                            int maxBytes = isBinaryUpload ? (32 * 1024 * 1024) : (4 * 1024 * 1024);
                            if (int.TryParse(headers["Content-Length"], out contentLen) && contentLen > 0)
                            {
                                if (contentLen > maxBytes)
                                {
                                    SendJson(ns, 413, new { error = "上傳檔案超過大小上限 (" + (maxBytes / (1024 * 1024)) + " MB)" }, corsOrigin);
                                    return;
                                }
                                if (contentLen > 256 * 1024) client.ReceiveTimeout = 60000;
                                byte[] bodyBytes = new byte[contentLen];
                                int copied = Math.Min(leftover.Length, contentLen);
                                if (copied > 0) Buffer.BlockCopy(leftover, 0, bodyBytes, 0, copied);
                                while (copied < contentLen)
                                {
                                    int n = ns.Read(bodyBytes, copied, contentLen - copied);
                                    if (n <= 0) break;
                                    copied += n;
                                }
                                if (copied == contentLen)
                                    requestBodyBytes = bodyBytes;
                                else
                                {
                                    requestBodyBytes = new byte[copied];
                                    Buffer.BlockCopy(bodyBytes, 0, requestBodyBytes, 0, copied);
                                }
                                if (!isBinaryUpload || (headers.ContainsKey("Content-Type") && headers["Content-Type"].IndexOf("application/json", StringComparison.OrdinalIgnoreCase) >= 0))
                                    requestBody = Encoding.UTF8.GetString(requestBodyBytes, 0, requestBodyBytes.Length);
                            }
                        }

                        var query = ParseQueryString(queryStr);

                        bool isFunnel = headers.ContainsKey("Tailscale-Funnel-Request") && !string.IsNullOrWhiteSpace(headers["Tailscale-Funnel-Request"]);
                        string clientIp = GetClientIp(client, headers);

                        // PIN & role check for API endpoints:
                        // - Localhost / Tailnet: admin without PIN unless -Pin (_pin) is explicitly configured
                        // - Tailscale Funnel: always enforced via _pin, funnel-pin.txt, or funnel-pin.sha256 (fail-closed if missing)
                        bool pinRequired = (!string.IsNullOrEmpty(_pin)) || isFunnel;
                        if (isFunnel && path.StartsWith("/api/", StringComparison.OrdinalIgnoreCase) && !HasFunnelPinConfigured())
                        {
                            SendJson(ns, 403, new { error = "伺服器尚未設定外部存取密碼（funnel-pin.sha256 / funnel-pin.txt）", requirePin = false, isFunnel = true }, corsOrigin);
                            return;
                        }

                        string requestRole = "";
                        if (path.StartsWith("/api/", StringComparison.OrdinalIgnoreCase) && !path.Equals("/api/auth", StringComparison.OrdinalIgnoreCase) && !path.Equals("/api/page-version", StringComparison.OrdinalIgnoreCase))
                        {
                            if (pinRequired)
                            {
                                int remainMin;
                                if (IsPinLocked(clientIp, out remainMin))
                                {
                                    SendJson(ns, 429, new { error = "密碼錯誤次數過多，請 " + remainMin + " 分鐘後再試", requirePin = true, locked = true, isFunnel = isFunnel }, corsOrigin);
                                    return;
                                }
                                string reqPin = headers.ContainsKey("X-OR-PIN") ? headers["X-OR-PIN"] : (query.ContainsKey("pin") ? query["pin"] : "");
                                requestRole = ResolveRequestRole(isFunnel, reqPin);
                                if (string.IsNullOrEmpty(requestRole))
                                {
                                    if (!string.IsNullOrEmpty(reqPin) && RecordPinFailure(clientIp, out remainMin))
                                    {
                                        SendJson(ns, 429, new { error = "密碼錯誤次數過多，請 " + remainMin + " 分鐘後再試", requirePin = true, locked = true, isFunnel = isFunnel }, corsOrigin);
                                        return;
                                    }
                                    SendJson(ns, 401, new { error = "需要存取密碼", requirePin = true, isFunnel = isFunnel }, corsOrigin);
                                    return;
                                }
                                ClearPinFailure(clientIp);
                            }
                            else
                            {
                                requestRole = "admin";
                            }

                            // Role-based API access control
                            if (path.StartsWith("/api/admin/", StringComparison.OrdinalIgnoreCase) && requestRole != "admin")
                            {
                                SendJson(ns, 403, new { error = "此功能僅限管理員使用" }, corsOrigin);
                                return;
                            }
                            if (path.Equals("/api/consults", StringComparison.OrdinalIgnoreCase) && !IsFeatureEnabledForRole(requestRole, "consults"))
                            {
                                SendJson(ns, 403, new { error = "此功能未開放給目前身分使用" }, corsOrigin);
                                return;
                            }
                            if ((path.Equals("/api/wards", StringComparison.OrdinalIgnoreCase) || path.Equals("/api/ward-beds", StringComparison.OrdinalIgnoreCase))
                                && !IsFeatureEnabledForRole(requestRole, "timeline"))
                            {
                                SendJson(ns, 403, new { error = "此功能未開放給目前身分使用" }, corsOrigin);
                                return;
                            }
                        }

                        if (path.Equals("/fonts/hospital-eudc.ttf", StringComparison.OrdinalIgnoreCase))
                        {
                            string f1 = Path.Combine(_webRoot, "fonts", "hospital-eudc.ttf");
                            string parentDir = Directory.GetParent(_webRoot) != null ? Directory.GetParent(_webRoot).FullName : _webRoot;
                            string f2 = Path.Combine(parentDir, "fonts", "hospital-eudc.ttf");
                            string fontPath = File.Exists(f1) ? f1 : f2;
                            if (!File.Exists(fontPath))
                            {
                                SendJson(ns, 404, new { error = "找不到 hospital-eudc.ttf" }, "*");
                                return;
                            }
                            byte[] fontBytes = File.ReadAllBytes(fontPath);
                            SendResponse(ns, 200, "OK", "font/ttf", fontBytes, "*");
                            return;
                        }

                        // 網頁的版本，給開著的頁面判斷有沒有新版；不含任何院內資料，所以不必驗證 PIN。
                        // 用內容（忽略換行差異）計算，各節點才會一致；放在 /api/ 下，固定入口頁才會轉送
                        if (path.Equals("/api/page-version", StringComparison.OrdinalIgnoreCase))
                        {
                            string pagePath = Path.Combine(_webRoot, "index.html");
                            byte[] rawTmp, gzTmp;
                            string pageVer;
                            TryGetCachedIndex(pagePath, out rawTmp, out gzTmp, out pageVer);
                            SendJson(ns, 200, new { page = pageVer }, corsOrigin);
                            return;
                        }

                        if (path == "/" || path == "/index.html")
                        {
                            string indexPath = Path.Combine(_webRoot, "index.html");
                            byte[] htmlBytes, htmlGzip;
                            string pageVer;
                            if (!TryGetCachedIndex(indexPath, out htmlBytes, out htmlGzip, out pageVer))
                            {
                                SendJson(ns, 404, new { error = "找不到 index.html" }, corsOrigin);
                                return;
                            }
                            bool acceptsGzip = headers.ContainsKey("Accept-Encoding")
                                && headers["Accept-Encoding"].IndexOf("gzip", StringComparison.OrdinalIgnoreCase) >= 0;
                            string extraHeaders = string.IsNullOrEmpty(pageVer) ? null : ("X-Page-Version: " + pageVer + "\r\n");
                            if (acceptsGzip && htmlGzip != null && htmlGzip.Length > 0)
                            {
                                SendResponse(ns, 200, "OK", "text/html; charset=utf-8", htmlGzip, corsOrigin, "no-store", "gzip", extraHeaders);
                            }
                            else
                            {
                                SendResponse(ns, 200, "OK", "text/html; charset=utf-8", htmlBytes, corsOrigin, "no-store", null, extraHeaders);
                            }
                            return;
                        }

                        if (path.Equals("/api/auth", StringComparison.OrdinalIgnoreCase))
                        {
                            bool verifyPin = query.ContainsKey("verifyPin") && query["verifyPin"] == "1";
                            if (!pinRequired && !verifyPin)
                            {
                                SendJson(ns, 200, new { ok = true, requirePin = false, isFunnel = isFunnel, role = "admin", features = GetFeaturesForRole("admin") }, corsOrigin);
                                return;
                            }
                            int remainMin;
                            if (IsPinLocked(clientIp, out remainMin))
                            {
                                SendJson(ns, 429, new { ok = false, error = "密碼錯誤次數過多，請 " + remainMin + " 分鐘後再試", requirePin = true, locked = true, isFunnel = isFunnel }, corsOrigin);
                                return;
                            }
                            string reqPin = headers.ContainsKey("X-OR-PIN") ? headers["X-OR-PIN"] : (query.ContainsKey("pin") ? query["pin"] : "");
                            string authRole = ResolveRequestRole(isFunnel || verifyPin, reqPin);
                            if (!string.IsNullOrEmpty(authRole))
                            {
                                ClearPinFailure(clientIp);
                                SendJson(ns, 200, new { ok = true, requirePin = true, isFunnel = isFunnel, role = authRole, features = GetFeaturesForRole(authRole) }, corsOrigin);
                                return;
                            }
                            if (!string.IsNullOrEmpty(reqPin) && RecordPinFailure(clientIp, out remainMin))
                            {
                                SendJson(ns, 429, new { ok = false, error = "密碼錯誤次數過多，請 " + remainMin + " 分鐘後再試", requirePin = true, locked = true, isFunnel = isFunnel }, corsOrigin);
                                return;
                            }
                            SendJson(ns, 401, new { ok = false, error = "密碼錯誤", requirePin = true, isFunnel = isFunnel }, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/role/config", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleRoleConfig(ns, requestRole, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/role/resolve", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleRoleResolve(ns, query, requestBody, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/meta", StringComparison.OrdinalIgnoreCase))
                        {
                            string metaJson = GetOrBuildMetaJson();
                            SendResponse(ns, 200, "OK", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(NormalizePua(metaJson)), corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/div-doctors", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleDivDoctors(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/query", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleQuery(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/mo/patients", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleMoPatients(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/mo/patient-detail", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleMoPatientDetail(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/mo/drug", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleMoDrug(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/mo/allergies", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleMoAllergies(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/mo/media", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleMoMedia(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/mo/media-file", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleMoMediaFile(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/patient/lookup", StringComparison.OrdinalIgnoreCase))
                        {
                            HandlePatientLookup(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/pacs/list", StringComparison.OrdinalIgnoreCase))
                        {
                            HandlePacsList(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/pacs/image", StringComparison.OrdinalIgnoreCase))
                        {
                            HandlePacsImage(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/np/vitals", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleNpVitals(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/np/admission-assessment", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleNpAdmissionAssessment(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/mo/admission-bundle", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleAdmissionBundle(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/gmr/admission", StringComparison.OrdinalIgnoreCase) && method == "POST")
                        {
                            HandleGmrAdmission(ns, requestBody, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/os21/records", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleOs21Records(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/ofc/schedule", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleOfcSchedule(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/his/codes", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleHisCodes(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/his/code-detail", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleHisCodeDetail(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/consults", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleConsults(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/wards", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleWards(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/ward-beds", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleWardBeds(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/timeline", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleTimeline(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/timeline/detail", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleTimelineDetail(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/timeline/history", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleTimelineHistory(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/gmr/briefing", StringComparison.OrdinalIgnoreCase) && method == "POST")
                        {
                            HandleGmrBriefing(ns, requestBody, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/gmr/chat", StringComparison.OrdinalIgnoreCase) && method == "POST")
                        {
                            HandleGmrChat(ns, requestBody, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/speech/login", StringComparison.OrdinalIgnoreCase) && method == "POST")
                        {
                            HandleSpeechLogin(ns, requestBody, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/speech/refresh", StringComparison.OrdinalIgnoreCase) && method == "POST")
                        {
                            HandleSpeechRefresh(ns, requestBody, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/speech/me", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleSpeechMe(ns, headers, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/speech/formats", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleSpeechFormats(ns, headers, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/speech/transcribe", StringComparison.OrdinalIgnoreCase) && method == "POST")
                        {
                            HandleSpeechTranscribe(ns, headers, query, requestBodyBytes, requestBody, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/speech/ocr", StringComparison.OrdinalIgnoreCase) && method == "POST")
                        {
                            HandleSpeechOcr(ns, headers, query, requestBodyBytes, requestBody, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/speech/note", StringComparison.OrdinalIgnoreCase) && method == "POST")
                        {
                            HandleSpeechNote(ns, headers, requestBody, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/admin/update", StringComparison.OrdinalIgnoreCase) && method == "POST")
                        {
                            HandleAdminUpdate(ns, query, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/admin/pin", StringComparison.OrdinalIgnoreCase) && method == "POST")
                        {
                            HandleAdminPin(ns, requestBody, clientIp, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/admin/roles", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleAdminRoles(ns, method, requestBody, corsOrigin);
                            return;
                        }

                        if (path.Equals("/api/admin/status", StringComparison.OrdinalIgnoreCase))
                        {
                            HandleAdminStatus(ns, query, corsOrigin);
                            return;
                        }

                        SendJson(ns, 404, new { error = "Not Found" }, corsOrigin);
                    }
                }
                catch
                {
                    // Ignore disconnected clients
                }
            }
        }

        private string GetOrBuildMetaJson()
        {
            lock (_metaLock)
            {
                if (_cachedMetaJson != null && (DateTime.Now - _metaCachedAt).TotalMinutes < 30)
                    return _cachedMetaJson;

                var divTbl = MidasClient.QueryDivisions(_orServer);
                var divs = new List<object>();
                var divMap = new Dictionary<string, string>();
                foreach (var r in divTbl.Rows)
                {
                    string dCode = GetField(r, "division");
                    string sName = GetField(r, "nam_a");
                    string fName = GetField(r, "nam_f");
                    divs.Add(new
                    {
                        code = dCode,
                        shortName = sName,
                        fullName = fName
                    });
                    if (!string.IsNullOrEmpty(dCode))
                        divMap[dCode] = !string.IsNullOrEmpty(sName) ? sName : fName;
                }
                _divisionNameMap = divMap;

                var resigned = GetResignedDoctorSet();
                var docsRaw = MidasClient.GetAllOprDoctors(_orServer);
                var docs = new List<object>();
                var drMap = new Dictionary<string, string>();
                foreach (var d in docsRaw)
                {
                    drMap[d[0]] = d[1];
                    if (!resigned.Contains(d[0]))
                        docs.Add(new { code = d[0], name = d[1] });
                }
                _doctorNameMap = drMap;

                var rooms = MidasClient.GetOprRooms(_orServer);

                var payload = new
                {
                    server = OrServerName,
                    requirePin = !string.IsNullOrEmpty(_pin),
                    divisions = divs,
                    doctors = docs,
                    rooms = rooms
                };
                _cachedMetaJson = Json.Serialize(payload);
                _metaCachedAt = DateTime.Now;
                return _cachedMetaJson;
            }
        }

        private static bool IsResident(string code)
        {
            int emp;
            return int.TryParse(code, out emp) && MoClient.EntResidents.ContainsKey(emp);
        }

        private void HandleDivDoctors(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                string divStr = q.ContainsKey("div") ? q["div"].Trim() : "";
                int divCode;
                if (!int.TryParse(divStr, out divCode))
                {
                    SendJson(ns, 400, new { error = "無效的科別代碼" }, corsOrigin);
                    return;
                }

                string json;
                lock (_metaLock)
                {
                    if (!_divDocCache.TryGetValue(divCode, out json))
                    {
                        var resigned = GetResignedDoctorSet();
                        var docsRaw = MidasClient.GetDivDoctors(_orServer, divCode);
                        var docs = new List<object>();
                        if (_doctorNameMap == null) _doctorNameMap = new Dictionary<string, string>();
                        foreach (var d in docsRaw)
                        {
                            _doctorNameMap[d[0]] = d[1];
                            if (!resigned.Contains(d[0]) && !IsResident(d[0]))
                                docs.Add(new { code = d[0], name = d[1] });
                        }
                        json = Json.Serialize(new { division = divCode, doctors = docs });
                        _divDocCache[divCode] = json;
                    }
                }
                SendResponse(ns, 200, "OK", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(NormalizePua(json)), corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private void HandleMoPatients(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                if (string.IsNullOrEmpty(_moServer))
                    _moServer = MoClient.FindWorkingMoServer("");

                string divStr = q.ContainsKey("div") ? q["div"].Trim() : "330";
                string drStr = q.ContainsKey("dr") ? q["dr"].Trim() : "";
                short divCode;
                if (!short.TryParse(divStr, out divCode))
                {
                    SendJson(ns, 400, new { error = "無效的科別代碼" }, corsOrigin);
                    return;
                }

                // Ensure doctor name map & division doctor set include this division's VS doctors
                HashSet<string> divDrCodes = null;
                lock (_metaLock)
                {
                    if (_doctorNameMap == null) _doctorNameMap = new Dictionary<string, string>();
                    if (!_divDocCodesCache.TryGetValue(divCode, out divDrCodes))
                    {
                        divDrCodes = new HashSet<string>();
                        try
                        {
                            foreach (var d in MidasClient.GetDivDoctors(_orServer, divCode))
                            {
                                _doctorNameMap[d[0]] = d[1];
                                if (!string.IsNullOrEmpty(d[0]) && !IsResident(d[0])) divDrCodes.Add(d[0]);
                            }
                            if (divDrCodes.Count > 0) _divDocCodesCache[divCode] = divDrCodes;
                        }
                        catch { }
                    }
                }

                var sw = System.Diagnostics.Stopwatch.StartNew();
                var patients = MoClient.QueryInpatients(_moServer, divCode, drStr, _doctorNameMap, divDrCodes);
                sw.Stop();

                lock (_metaLock)
                {
                    foreach (var pt in patients)
                    {
                        string ch = pt.ContainsKey("chartNumber") ? (pt["chartNumber"] ?? "").ToString() : "";
                        string vs = pt.ContainsKey("vsn") ? (pt["vsn"] ?? "").ToString() : "";
                        string id = pt.ContainsKey("idNo") ? (pt["idNo"] ?? "").ToString() : "";
                        string adm = pt.ContainsKey("admissionDate") ? (pt["admissionDate"] ?? "").ToString() : "";
                        string fdx = pt.ContainsKey("fallbackDiagnosis") ? (pt["fallbackDiagnosis"] ?? "").ToString() : "";
                        if (!string.IsNullOrEmpty(ch)) _chartLookup[ch] = new[] { vs, id, adm, fdx };
                    }
                }

                SendJson(ns, 200, new
                {
                    server = _moServer,
                    division = divCode,
                    doctor = drStr,
                    elapsedMs = sw.ElapsedMilliseconds,
                    count = patients.Count,
                    patients = patients
                }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private void HandleMoPatientDetail(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                if (string.IsNullOrEmpty(_moServer))
                    _moServer = MoClient.FindWorkingMoServer("");

                int chart = 0, vsn = 0;
                if (q.ContainsKey("vsn")) int.TryParse(q["vsn"].Trim(), out vsn);
                string idNo;
                ResolveChartFromQuery(q, out chart, out idNo);

                if (chart == 0)
                {
                    SendJson(ns, 400, new { error = "請提供有效病歷號 chart 或身分證字號 id_no" }, corsOrigin);
                    return;
                }

                // Auto-resolve vsn, idNo, admitDate, fallbackDx from cached/fresh inpatient list
                string admitDate = "";
                string fallbackDx = "";
                {
                    string[] cached = null;
                    lock (_metaLock) { _chartLookup.TryGetValue(chart.ToString(), out cached); }
                    if (cached == null || cached.Length < 4 || vsn <= 0 || string.IsNullOrEmpty(idNo))
                    {
                        try
                        {
                            short divHint = 330;
                            if (q.ContainsKey("div")) short.TryParse(q["div"].Trim(), out divHint);
                            var pts = MoClient.QueryInpatients(_moServer, divHint, "", _doctorNameMap);
                            lock (_metaLock)
                            {
                                foreach (var pt in pts)
                                {
                                    string ch = pt.ContainsKey("chartNumber") ? (pt["chartNumber"] ?? "").ToString() : "";
                                    string vs = pt.ContainsKey("vsn") ? (pt["vsn"] ?? "").ToString() : "";
                                    string id = pt.ContainsKey("idNo") ? (pt["idNo"] ?? "").ToString() : "";
                                    string adm = pt.ContainsKey("admissionDate") ? (pt["admissionDate"] ?? "").ToString() : "";
                                    string fdx = pt.ContainsKey("fallbackDiagnosis") ? (pt["fallbackDiagnosis"] ?? "").ToString() : "";
                                    if (!string.IsNullOrEmpty(ch)) _chartLookup[ch] = new[] { vs, id, adm, fdx };
                                }
                                _chartLookup.TryGetValue(chart.ToString(), out cached);
                            }
                        }
                        catch { }
                    }
                    if (cached != null)
                    {
                        if (vsn <= 0 && cached.Length > 0) int.TryParse(cached[0], out vsn);
                        if (string.IsNullOrEmpty(idNo) && cached.Length > 1) idNo = cached[1];
                        if (cached.Length > 2) admitDate = cached[2];
                        if (cached.Length > 3) fallbackDx = cached[3];
                    }
                }

                // 補查病患姓名與（已出院病患的）id_no
                string patientName = "";
                try
                {
                    var basic = MoClient.QueryPatientBasicInfo(chart);
                    if (basic.ContainsKey("name") && basic["name"] != null) patientName = basic["name"].ToString();
                    if (string.IsNullOrEmpty(idNo) && basic.ContainsKey("idNo") && basic["idNo"] != null) idNo = basic["idNo"].ToString();
                }
                catch { }

                var sw = System.Diagnostics.Stopwatch.StartNew();
                var detail = MoClient.QueryPatientDetail(_moServer, chart, vsn, idNo, _doctorNameMap);
                if (!string.IsNullOrEmpty(patientName)) detail["patientName"] = patientName;
                if (string.IsNullOrWhiteSpace((detail["diagnosis"] ?? "").ToString()) && !string.IsNullOrWhiteSpace(fallbackDx))
                {
                    detail["diagnosis"] = fallbackDx;
                    detail["problems"] = new List<string>(fallbackDx.Split(new[] { '；', ';' }, StringSplitOptions.RemoveEmptyEntries));
                }
                string divStr = q.ContainsKey("div") && !string.IsNullOrWhiteSpace(q["div"]) ? q["div"].Trim() : "330";
                var surgeries = GetOrSurgeriesForChart(chart, divStr, admitDate);
                detail["surgeries"] = surgeries;
                if (surgeries.Count > 0)
                {
                    detail["opDate"] = surgeries[0]["opDate"];
                    detail["opProcedure"] = surgeries[0]["opProcedure"];
                }
                sw.Stop();
                detail["elapsedMs"] = sw.ElapsedMilliseconds;
                detail["chartNumber"] = chart.ToString();

                SendJson(ns, 200, detail, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private void HandleNpVitals(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                int chart = 0, vsn = 0;
                if (q.ContainsKey("chart")) int.TryParse(q["chart"].Trim(), out chart);
                if (q.ContainsKey("vsn")) int.TryParse(q["vsn"].Trim(), out vsn);
                if (chart <= 0)
                {
                    SendJson(ns, 400, new { error = "請提供有效病歷號 chart" }, corsOrigin);
                    return;
                }
                if (vsn <= 0)
                {
                    string[] cached = null;
                    lock (_metaLock) { _chartLookup.TryGetValue(chart.ToString(), out cached); }
                    if (cached == null)
                    {
                        try
                        {
                            if (string.IsNullOrEmpty(_moServer)) _moServer = MoClient.FindWorkingMoServer("");
                            short divHint = 330;
                            if (q.ContainsKey("div")) short.TryParse(q["div"].Trim(), out divHint);
                            var pts = MoClient.QueryInpatients(_moServer, divHint, "", _doctorNameMap);
                            lock (_metaLock)
                            {
                                foreach (var pt in pts)
                                {
                                    string ch = pt.ContainsKey("chartNumber") ? (pt["chartNumber"] ?? "").ToString() : "";
                                    string vs = pt.ContainsKey("vsn") ? (pt["vsn"] ?? "").ToString() : "";
                                    string id = pt.ContainsKey("idNo") ? (pt["idNo"] ?? "").ToString() : "";
                                    string adm = pt.ContainsKey("admissionDate") ? (pt["admissionDate"] ?? "").ToString() : "";
                                    string fdx = pt.ContainsKey("fallbackDiagnosis") ? (pt["fallbackDiagnosis"] ?? "").ToString() : "";
                                    if (!string.IsNullOrEmpty(ch)) _chartLookup[ch] = new[] { vs, id, adm, fdx };
                                }
                                _chartLookup.TryGetValue(chart.ToString(), out cached);
                            }
                        }
                        catch { }
                    }
                    if (cached != null && cached.Length > 0) int.TryParse(cached[0], out vsn);
                }

                var sw = System.Diagnostics.Stopwatch.StartNew();
                var nursing = MoClient.QueryNursingVitalsAndDrain(chart, vsn);
                sw.Stop();
                SendJson(ns, 200, new { chartNumber = chart.ToString(), vsn = vsn, elapsedMs = sw.ElapsedMilliseconds, nursing = nursing }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private void HandleOs21Records(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                if (string.IsNullOrEmpty(_moServer))
                    _moServer = MoClient.FindWorkingMoServer("");

                int chart = 0;
                if (q.ContainsKey("chart")) int.TryParse(q["chart"].Trim(), out chart);
                if (chart <= 0)
                {
                    SendJson(ns, 400, new { error = "請提供有效病歷號 chart" }, corsOrigin);
                    return;
                }

                int limit = 8;
                if (q.ContainsKey("limit")) int.TryParse(q["limit"].Trim(), out limit);
                if (limit <= 0) limit = 8;
                if (limit > 30) limit = 30;

                int days = 365;
                if (q.ContainsKey("days")) int.TryParse(q["days"].Trim(), out days);
                if (days < 0) days = 365;

                // Ensure doctor map is populated if available
                if (_doctorNameMap == null)
                {
                    try { GetOrBuildMetaJson(); } catch { }
                }

                var sw = System.Diagnostics.Stopwatch.StartNew();
                var records = MoClient.QueryOs21Records(_moServer, chart, limit, days, _doctorNameMap);
                sw.Stop();

                SendJson(ns, 200, new
                {
                    chartNumber = chart.ToString(),
                    elapsedMs = sw.ElapsedMilliseconds,
                    count = records.Count,
                    records = records
                }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private void HandleTimeline(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                if (string.IsNullOrEmpty(_moServer))
                    _moServer = MoClient.FindWorkingMoServer("");

                int chart = 0;
                string idNo;
                ResolveChartFromQuery(q, out chart, out idNo);
                if (chart == 0)
                {
                    SendJson(ns, 400, new { error = "請提供有效病歷號 chart 或身分證字號 id_no" }, corsOrigin);
                    return;
                }

                int limit = 30;
                if (q.ContainsKey("limit")) int.TryParse(q["limit"].Trim(), out limit);
                if (limit <= 0) limit = 30;
                if (limit > 60) limit = 60;

                if (_doctorNameMap == null || _divisionNameMap == null)
                {
                    try { GetOrBuildMetaJson(); } catch { }
                }

                var sw = System.Diagnostics.Stopwatch.StartNew();
                var res = MoClient.QueryPatientTimeline(_moServer, chart, limit, _doctorNameMap, _divisionNameMap);
                res["allergies"] = MoClient.QueryPatientAllergies(chart, idNo);
                sw.Stop();
                res["elapsedMs"] = sw.ElapsedMilliseconds;
                SendJson(ns, 200, res, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private void HandleMoDrug(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                string code = q.ContainsKey("code") ? (q["code"] ?? "").Trim() : "";
                if (string.IsNullOrEmpty(code))
                {
                    SendJson(ns, 400, new { error = "請提供藥品碼 code" }, corsOrigin);
                    return;
                }
                var drug = MoClient.QueryDrugDetail(code);
                if (drug == null)
                {
                    SendJson(ns, 404, new { error = "查無此院內藥品：" + code }, corsOrigin);
                    return;
                }
                SendJson(ns, 200, new { ok = true, drug = drug }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private void HandleMoAllergies(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                int chart = 0;
                string idNo;
                ResolveChartFromQuery(q, out chart, out idNo);
                if (chart == 0 && string.IsNullOrEmpty(idNo))
                {
                    SendJson(ns, 400, new { error = "請提供病歷號 chart 或身分證字號 id_no" }, corsOrigin);
                    return;
                }
                var allergies = MoClient.QueryPatientAllergies(chart, idNo);
                SendJson(ns, 200, new { ok = true, count = allergies.Count, allergies = allergies }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private class MediaCacheEntry
        {
            public DateTime CachedAtUtc;
            public string ContentType;
            public byte[] Bytes;
        }
        private static readonly object _mediaCacheLock = new object();
        private static readonly Dictionary<string, MediaCacheEntry> _mediaCache =
            new Dictionary<string, MediaCacheEntry>(StringComparer.Ordinal);
        private static readonly Queue<string> _mediaCacheOrder = new Queue<string>();

        private void HandleMoMedia(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                int chart = 0;
                string idNo;
                ResolveChartFromQuery(q, out chart, out idNo);
                if (chart <= 0)
                {
                    SendJson(ns, 400, new { error = "請提供有效病歷號 chart 或身分證字號 id_no" }, corsOrigin);
                    return;
                }
                var items = MoClient.QueryPatientMedia(chart);
                SendJson(ns, 200, new
                {
                    ok = true,
                    chart = chart.ToString(CultureInfo.InvariantCulture),
                    count = items.Count,
                    items = items
                }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = "臨床照片清單查詢失敗: " + ex.Message }, corsOrigin);
            }
        }

        private void HandleMoMediaFile(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                string uno = q.ContainsKey("uno") ? (q["uno"] ?? "").Trim() : "";
                if (string.IsNullOrEmpty(uno) || uno.Length > 256 || uno.IndexOfAny(new[] { '\r', '\n', ' ', '\t' }) >= 0)
                {
                    SendJson(ns, 400, new { error = "請提供有效的 uno 參數" }, corsOrigin);
                    return;
                }

                int maxWidth = 0;
                if (q.ContainsKey("w")) int.TryParse((q["w"] ?? "").Trim(), out maxWidth);
                if (maxWidth < 0) maxWidth = 0;
                if (maxWidth > 0 && maxWidth < 64) maxWidth = 64;
                if (maxWidth > 2400) maxWidth = 2400;

                string cacheKey = uno + "|" + maxWidth.ToString(CultureInfo.InvariantCulture);
                MediaCacheEntry cached = null;
                lock (_mediaCacheLock)
                {
                    MediaCacheEntry hit;
                    if (_mediaCache.TryGetValue(cacheKey, out hit) && (DateTime.UtcNow - hit.CachedAtUtc).TotalMinutes < 10)
                    {
                        cached = hit;
                    }
                }
                if (cached != null)
                {
                    SendResponse(ns, 200, "OK", cached.ContentType, cached.Bytes, corsOrigin, "no-store");
                    return;
                }

                string url = "http://tfshap.sltung.com.tw/TFS/service/gFile.php?q=" + Uri.EscapeDataString(uno);
                var req = (HttpWebRequest)WebRequest.Create(url);
                req.Proxy = null;
                req.Timeout = 15000;
                req.ReadWriteTimeout = 15000;

                byte[] rawBytes;
                string contentType;
                using (var resp = req.GetResponse())
                using (var rs = resp.GetResponseStream())
                using (var ms = new MemoryStream())
                {
                    contentType = (resp.ContentType ?? "").Split(';')[0].Trim().ToLowerInvariant();
                    if (!contentType.StartsWith("image/", StringComparison.OrdinalIgnoreCase))
                    {
                        SendJson(ns, 502, new { error = "來源回傳非圖片格式：" + contentType }, corsOrigin);
                        return;
                    }
                    rs.CopyTo(ms);
                    rawBytes = ms.ToArray();
                }

                byte[] outBytes = rawBytes;
                string outType = contentType;
                if (maxWidth > 0)
                {
                    byte[] resized;
                    if (TryResizeImageToJpeg(rawBytes, maxWidth, 85L, out resized))
                    {
                        outBytes = resized;
                        outType = "image/jpeg";
                    }
                }

                lock (_mediaCacheLock)
                {
                    if (!_mediaCache.ContainsKey(cacheKey)) _mediaCacheOrder.Enqueue(cacheKey);
                    _mediaCache[cacheKey] = new MediaCacheEntry
                    {
                        CachedAtUtc = DateTime.UtcNow,
                        ContentType = outType,
                        Bytes = outBytes
                    };
                    while (_mediaCacheOrder.Count > 80)
                    {
                        string oldKey = _mediaCacheOrder.Dequeue();
                        _mediaCache.Remove(oldKey);
                    }
                }

                SendResponse(ns, 200, "OK", outType, outBytes, corsOrigin, "no-store");
            }
            catch (Exception ex)
            {
                SendJson(ns, 502, new { error = "臨床照片下載失敗: " + ex.Message }, corsOrigin);
            }
        }

        private static bool TryResizeImageToJpeg(byte[] inputBytes, int maxWidth, long quality, out byte[] outputBytes)
        {
            outputBytes = null;
            try
            {
                using (var inMs = new MemoryStream(inputBytes))
                using (var src = Image.FromStream(inMs, true, true))
                {
                    ApplyExifOrientation(src);
                    int srcW = src.Width;
                    int srcH = src.Height;
                    if (srcW <= 0 || srcH <= 0) return false;

                    int dstW = srcW;
                    int dstH = srcH;
                    if (srcW > maxWidth)
                    {
                        dstW = maxWidth;
                        dstH = Math.Max(1, (int)Math.Round((double)srcH * maxWidth / srcW));
                    }

                    using (var bmp = new Bitmap(dstW, dstH, PixelFormat.Format24bppRgb))
                    {
                        using (var g = Graphics.FromImage(bmp))
                        {
                            g.Clear(Color.White);
                            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                            g.SmoothingMode = SmoothingMode.HighQuality;
                            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                            g.CompositingQuality = CompositingQuality.HighQuality;
                            g.DrawImage(src, 0, 0, dstW, dstH);
                        }

                        ImageCodecInfo jpegCodec = null;
                        foreach (var codec in ImageCodecInfo.GetImageEncoders())
                        {
                            if (codec.MimeType == "image/jpeg") { jpegCodec = codec; break; }
                        }

                        using (var outMs = new MemoryStream())
                        {
                            if (jpegCodec != null)
                            {
                                using (var ep = new EncoderParameters(1))
                                {
                                    ep.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, quality);
                                    bmp.Save(outMs, jpegCodec, ep);
                                }
                            }
                            else
                            {
                                bmp.Save(outMs, ImageFormat.Jpeg);
                            }
                            outputBytes = outMs.ToArray();
                            return outputBytes.Length > 0;
                        }
                    }
                }
            }
            catch
            {
                return false;
            }
        }

        private static void ApplyExifOrientation(Image img)
        {
            try
            {
                const int ExifOrientationId = 0x0112;
                if (Array.IndexOf(img.PropertyIdList, ExifOrientationId) < 0) return;
                var prop = img.GetPropertyItem(ExifOrientationId);
                if (prop == null || prop.Value == null || prop.Value.Length < 2) return;
                int orientation = BitConverter.ToUInt16(prop.Value, 0);
                RotateFlipType flip = RotateFlipType.RotateNoneFlipNone;
                switch (orientation)
                {
                    case 2: flip = RotateFlipType.RotateNoneFlipX; break;
                    case 3: flip = RotateFlipType.Rotate180FlipNone; break;
                    case 4: flip = RotateFlipType.Rotate180FlipX; break;
                    case 5: flip = RotateFlipType.Rotate90FlipX; break;
                    case 6: flip = RotateFlipType.Rotate90FlipNone; break;
                    case 7: flip = RotateFlipType.Rotate270FlipX; break;
                    case 8: flip = RotateFlipType.Rotate270FlipNone; break;
                }
                if (flip != RotateFlipType.RotateNoneFlipNone)
                {
                    img.RotateFlip(flip);
                    img.RemovePropertyItem(ExifOrientationId);
                }
            }
            catch { }
        }

        private void HandleTimelineDetail(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                if (string.IsNullOrEmpty(_moServer))
                    _moServer = MoClient.FindWorkingMoServer("");

                int chart = 0, vsn = 0, orderNo = 0;
                if (q.ContainsKey("chart")) int.TryParse(q["chart"].Trim(), out chart);
                if (q.ContainsKey("vsn")) int.TryParse(q["vsn"].Trim(), out vsn);
                if (q.ContainsKey("order_no")) int.TryParse(q["order_no"].Trim(), out orderNo);
                string visitType = q.ContainsKey("type") ? q["type"].Trim().ToUpperInvariant() : "OPD";
                string idNo = q.ContainsKey("id_no") ? q["id_no"].Trim() : "";
                string startStr = q.ContainsKey("start") ? q["start"].Trim() : "";
                string endStr = q.ContainsKey("end") ? q["end"].Trim() : "";

                if (chart == 0)
                {
                    SendJson(ns, 400, new { error = "請提供有效病歷號 chart" }, corsOrigin);
                    return;
                }

                var sw = System.Diagnostics.Stopwatch.StartNew();
                var detail = MoClient.QueryTimelineVisitDetail(_moServer, chart, visitType, vsn, orderNo, idNo, startStr, endStr);

                // For IPD stays, attach OR surgeries within the admission date range
                if (visitType == "IPD")
                {
                    var surgeries = new List<Dictionary<string, object>>();
                    try
                    {
                        DateTime sDt = ParseDate(startStr, DateTime.Today);
                        DateTime eDt = string.IsNullOrWhiteSpace(endStr) ? DateTime.Today : ParseDate(endStr, DateTime.Today);
                        if (eDt < sDt) eDt = sDt;
                        DateTime q1 = sDt.AddDays(-1);
                        DateTime q2 = eDt.AddDays(1);
                        if ((q2 - q1).TotalDays > 58) q2 = q1.AddDays(58);

                        var tbl = MidasClient.QueryByChart(_orServer, chart, q1, q2);
                        foreach (var r in tbl.Rows)
                        {
                            if (GetField(r, "tc1") == "9") continue;
                            surgeries.Add(BuildOrSurgeryItem(r));
                        }
                        surgeries.Sort((a, b) => string.Compare((b["opDate"] ?? "").ToString(), (a["opDate"] ?? "").ToString(), StringComparison.Ordinal));
                    }
                    catch { }
                    detail["surgeries"] = surgeries;
                }

                sw.Stop();
                detail["elapsedMs"] = sw.ElapsedMilliseconds;
                SendJson(ns, 200, detail, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private void HandleTimelineHistory(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                if (string.IsNullOrEmpty(_moServer))
                    _moServer = MoClient.FindWorkingMoServer("");

                int chart;
                string idNo;
                ResolveChartFromQuery(q, out chart, out idNo);
                if (chart == 0)
                {
                    SendJson(ns, 400, new { error = "請提供有效病歷號 chart 或身分證字號 id_no" }, corsOrigin);
                    return;
                }

                string kind = q.ContainsKey("kind") ? q["kind"].Trim().ToLowerInvariant() : "exams";
                int days = 180;
                if (q.ContainsKey("days")) int.TryParse(q["days"].Trim(), out days);
                if (days < 30) days = 30;
                if (days > 3650) days = 3650;

                if (string.IsNullOrEmpty(idNo))
                {
                    try
                    {
                        var basic = MoClient.QueryPatientBasicInfo(chart);
                        if (basic != null && basic.ContainsKey("idNo") && basic["idNo"] != null)
                            idNo = basic["idNo"].ToString().Trim();
                    }
                    catch { }
                }

                var sw = System.Diagnostics.Stopwatch.StartNew();
                if (kind == "surgeries")
                {
                    var surgs = GetOrSurgeriesForChart(chart, "", "");
                    sw.Stop();
                    SendJson(ns, 200, new
                    {
                        ok = true,
                        kind = "surgeries",
                        chart = chart.ToString(CultureInfo.InvariantCulture),
                        count = surgs.Count,
                        items = surgs,
                        elapsedMs = sw.ElapsedMilliseconds
                    }, corsOrigin);
                    return;
                }

                if (kind == "meds")
                {
                    if (_doctorNameMap == null || _divisionNameMap == null)
                    {
                        try { GetOrBuildMetaJson(); } catch { }
                    }
                    var tl = MoClient.QueryPatientTimeline(_moServer, chart, 10, _doctorNameMap, _divisionNameMap);
                    var tlItems = tl.ContainsKey("items") ? tl["items"] as List<Dictionary<string, object>> : null;
                    var groups = new List<Dictionary<string, object>>();
                    if (tlItems != null && tlItems.Count > 0)
                    {
                        int maxVisits = Math.Min(tlItems.Count, 6);
                        var resArr = new Dictionary<string, object>[maxVisits];
                        var medTasks = new List<System.Threading.Tasks.Task>();
                        for (int vi = 0; vi < maxVisits; vi++)
                        {
                            int ci = vi;
                            var vItem = tlItems[ci];
                            medTasks.Add(System.Threading.Tasks.Task.Factory.StartNew(() =>
                            {
                                try
                                {
                                    string vType = vItem.ContainsKey("type") ? (vItem["type"] ?? "OPD").ToString() : "OPD";
                                    int vVsn = vItem.ContainsKey("vsn") ? Convert.ToInt32(vItem["vsn"]) : 0;
                                    string vStart = vItem.ContainsKey("date") ? (vItem["date"] ?? "").ToString() : "";
                                    string vEnd = vItem.ContainsKey("endDate") ? (vItem["endDate"] ?? "").ToString() : "";
                                    var vMeds = MoClient.QueryVisitMedicationsOnly(_moServer, vVsn, vStart, vEnd);
                                    if (vMeds != null && vMeds.Count > 0)
                                    {
                                        resArr[ci] = new Dictionary<string, object>
                                        {
                                            { "id", vItem.ContainsKey("id") ? vItem["id"] : ("v-" + ci) },
                                            { "type", vType },
                                            { "date", vStart },
                                            { "endDate", vEnd },
                                            { "isCurrent", vItem.ContainsKey("isCurrent") && Convert.ToBoolean(vItem["isCurrent"]) },
                                            { "dept", vItem.ContainsKey("dept") ? vItem["dept"] : "" },
                                            { "doctor", vItem.ContainsKey("doctor") ? vItem["doctor"] : "" },
                                            { "medications", vMeds }
                                        };
                                    }
                                }
                                catch { }
                            }));
                        }
                        try { System.Threading.Tasks.Task.WaitAll(medTasks.ToArray(), 8000); } catch { }
                        for (int vi = 0; vi < maxVisits; vi++)
                        {
                            if (resArr[vi] != null) groups.Add(resArr[vi]);
                        }
                    }
                    sw.Stop();
                    SendJson(ns, 200, new
                    {
                        ok = true,
                        kind = "meds",
                        chart = chart.ToString(CultureInfo.InvariantCulture),
                        count = groups.Count,
                        items = groups,
                        elapsedMs = sw.ElapsedMilliseconds
                    }, corsOrigin);
                    return;
                }

                string rptSrv = MoClient.FindWorkingRptServer(_moServer);
                if (kind == "labs")
                {
                    var labs = MoClient.QueryAllLabTests(rptSrv, chart, idNo, days);
                    foreach (var l in labs)
                    {
                        if (!l.ContainsKey("date") && l.ContainsKey("orderedDate"))
                            l["date"] = l["orderedDate"];
                    }
                    sw.Stop();
                    SendJson(ns, 200, new
                    {
                        ok = true,
                        kind = "labs",
                        chart = chart.ToString(CultureInfo.InvariantCulture),
                        days = days,
                        count = labs.Count,
                        items = labs,
                        elapsedMs = sw.ElapsedMilliseconds
                    }, corsOrigin);
                    return;
                }

                var exams = MoClient.QueryExaminationsWindow(rptSrv, chart, days, 30);
                foreach (var ex in exams)
                {
                    if (!ex.ContainsKey("date") && ex.ContainsKey("orderedDate"))
                        ex["date"] = ex["orderedDate"];
                    if (!ex.ContainsKey("ordNo") && ex.ContainsKey("id") && ex["id"] != null)
                    {
                        string idStr = ex["id"].ToString();
                        if (idStr.StartsWith("his-exm-", StringComparison.OrdinalIgnoreCase))
                            ex["ordNo"] = idStr.Substring("his-exm-".Length);
                    }
                }
                sw.Stop();
                SendJson(ns, 200, new
                {
                    ok = true,
                    kind = "exams",
                    chart = chart.ToString(CultureInfo.InvariantCulture),
                    days = days,
                    count = exams.Count,
                    items = exams,
                    elapsedMs = sw.ElapsedMilliseconds
                }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private static string GetSpeechToken(Dictionary<string, string> headers)
        {
            if (headers != null && headers.ContainsKey("X-SpeechLab-Token") && !string.IsNullOrWhiteSpace(headers["X-SpeechLab-Token"]))
                return headers["X-SpeechLab-Token"].Trim();
            return "";
        }

        private static void SendSpeechError(NetworkStream ns, Exception ex, string corsOrigin)
        {
            var sex = ex as SpeechLabException;
            if (sex != null)
            {
                SendJson(ns, sex.StatusCode, new
                {
                    error = sex.Message,
                    speechAuthError = sex.IsAuthError,
                    signedInElsewhere = sex.SignedInElsewhere
                }, corsOrigin);
                return;
            }
            SendJson(ns, 500, new { error = "SpeechLab 錯誤: " + ex.Message }, corsOrigin);
        }

        private void HandleSpeechLogin(NetworkStream ns, string requestBody, string corsOrigin)
        {
            try
            {
                var reqData = Json.Deserialize<Dictionary<string, object>>(string.IsNullOrWhiteSpace(requestBody) ? "{}" : requestBody);
                string username = (reqData != null && reqData.ContainsKey("username") && reqData["username"] != null) ? reqData["username"].ToString() : "";
                string password = (reqData != null && reqData.ContainsKey("password") && reqData["password"] != null) ? reqData["password"].ToString() : "";
                string deviceId = (reqData != null && reqData.ContainsKey("device_id") && reqData["device_id"] != null) ? reqData["device_id"].ToString() : "";
                string deviceType = (reqData != null && reqData.ContainsKey("device_type") && reqData["device_type"] != null) ? reqData["device_type"].ToString() : "computer";

                var res = SpeechLabClient.Login(username, password, deviceId, deviceType);
                res["ok"] = true;
                SendJson(ns, 200, res, corsOrigin);
            }
            catch (Exception ex) { SendSpeechError(ns, ex, corsOrigin); }
        }

        private void HandleSpeechRefresh(NetworkStream ns, string requestBody, string corsOrigin)
        {
            try
            {
                var reqData = Json.Deserialize<Dictionary<string, object>>(string.IsNullOrWhiteSpace(requestBody) ? "{}" : requestBody);
                string refreshToken = (reqData != null && reqData.ContainsKey("refresh_token") && reqData["refresh_token"] != null) ? reqData["refresh_token"].ToString() : "";
                var res = SpeechLabClient.Refresh(refreshToken);
                res["ok"] = true;
                SendJson(ns, 200, res, corsOrigin);
            }
            catch (Exception ex) { SendSpeechError(ns, ex, corsOrigin); }
        }

        private void HandleSpeechMe(NetworkStream ns, Dictionary<string, string> headers, string corsOrigin)
        {
            try
            {
                string token = GetSpeechToken(headers);
                var user = SpeechLabClient.Me(token);
                SendJson(ns, 200, new { ok = true, user = user }, corsOrigin);
            }
            catch (Exception ex) { SendSpeechError(ns, ex, corsOrigin); }
        }

        private void HandleSpeechFormats(NetworkStream ns, Dictionary<string, string> headers, string corsOrigin)
        {
            try
            {
                string token = GetSpeechToken(headers);
                object noteFormats = new object[0];
                object imagePrompts = new object[0];
                try { noteFormats = SpeechLabClient.GetNoteFormats(token); } catch (SpeechLabException) { throw; } catch { }
                try { imagePrompts = SpeechLabClient.GetImagePrompts(token); } catch (SpeechLabException) { throw; } catch { }
                SendJson(ns, 200, new { ok = true, noteFormats = noteFormats, imagePrompts = imagePrompts }, corsOrigin);
            }
            catch (Exception ex) { SendSpeechError(ns, ex, corsOrigin); }
        }

        private void HandleSpeechTranscribe(NetworkStream ns, Dictionary<string, string> headers, Dictionary<string, string> query, byte[] bodyBytes, string bodyJson, string corsOrigin)
        {
            try
            {
                string token = GetSpeechToken(headers);
                byte[] audioBytes = bodyBytes;
                string fileName = query.ContainsKey("filename") ? query["filename"] : "recording.webm";
                string mime = headers.ContainsKey("Content-Type") ? headers["Content-Type"] : "audio/webm";
                if (mime.IndexOf(';') >= 0) mime = mime.Substring(0, mime.IndexOf(';')).Trim();
                string patientId = query.ContainsKey("patient_id") ? query["patient_id"] : "__personal_note__";
                bool deleteAudio = !query.ContainsKey("delete_audio") || query["delete_audio"] != "0";

                if (!string.IsNullOrEmpty(bodyJson) && mime.Equals("application/json", StringComparison.OrdinalIgnoreCase))
                {
                    var reqData = Json.Deserialize<Dictionary<string, object>>(bodyJson);
                    string b64 = (reqData != null && reqData.ContainsKey("audioBase64") && reqData["audioBase64"] != null) ? reqData["audioBase64"].ToString() : "";
                    if (b64.IndexOf(',') >= 0) b64 = b64.Substring(b64.IndexOf(',') + 1);
                    audioBytes = string.IsNullOrWhiteSpace(b64) ? new byte[0] : Convert.FromBase64String(b64);
                    if (reqData != null && reqData.ContainsKey("filename") && reqData["filename"] != null) fileName = reqData["filename"].ToString();
                    if (reqData != null && reqData.ContainsKey("mimeType") && reqData["mimeType"] != null) mime = reqData["mimeType"].ToString();
                    if (reqData != null && reqData.ContainsKey("patient_id") && reqData["patient_id"] != null) patientId = reqData["patient_id"].ToString();
                    if (reqData != null && reqData.ContainsKey("delete_audio") && reqData["delete_audio"] != null) deleteAudio = Convert.ToBoolean(reqData["delete_audio"]);
                }

                var sw = System.Diagnostics.Stopwatch.StartNew();
                var res = SpeechLabClient.TranscribeAudio(token, audioBytes, fileName, mime, patientId, deleteAudio, 180);
                sw.Stop();
                res["ok"] = true;
                res["elapsedMs"] = sw.ElapsedMilliseconds;
                SendJson(ns, 200, res, corsOrigin);
            }
            catch (Exception ex) { SendSpeechError(ns, ex, corsOrigin); }
        }

        private void HandleSpeechOcr(NetworkStream ns, Dictionary<string, string> headers, Dictionary<string, string> query, byte[] bodyBytes, string bodyJson, string corsOrigin)
        {
            try
            {
                string token = GetSpeechToken(headers);
                byte[] imgBytes = bodyBytes;
                string fileName = query.ContainsKey("filename") ? query["filename"] : "photo.jpg";
                string mime = headers.ContainsKey("Content-Type") ? headers["Content-Type"] : "image/jpeg";
                if (mime.IndexOf(';') >= 0) mime = mime.Substring(0, mime.IndexOf(';')).Trim();
                string promptId = query.ContainsKey("prompt_id") ? query["prompt_id"] : "";
                string patientId = query.ContainsKey("patient_id") ? query["patient_id"] : "__personal_note__";

                if (!string.IsNullOrEmpty(bodyJson) && mime.Equals("application/json", StringComparison.OrdinalIgnoreCase))
                {
                    var reqData = Json.Deserialize<Dictionary<string, object>>(bodyJson);
                    string b64 = (reqData != null && reqData.ContainsKey("imageBase64") && reqData["imageBase64"] != null) ? reqData["imageBase64"].ToString() : "";
                    if (b64.IndexOf(',') >= 0) b64 = b64.Substring(b64.IndexOf(',') + 1);
                    imgBytes = string.IsNullOrWhiteSpace(b64) ? new byte[0] : Convert.FromBase64String(b64);
                    if (reqData != null && reqData.ContainsKey("filename") && reqData["filename"] != null) fileName = reqData["filename"].ToString();
                    if (reqData != null && reqData.ContainsKey("mimeType") && reqData["mimeType"] != null) mime = reqData["mimeType"].ToString();
                    if (reqData != null && reqData.ContainsKey("prompt_id") && reqData["prompt_id"] != null) promptId = reqData["prompt_id"].ToString();
                    if (reqData != null && reqData.ContainsKey("patient_id") && reqData["patient_id"] != null) patientId = reqData["patient_id"].ToString();
                }

                var sw = System.Diagnostics.Stopwatch.StartNew();
                var res = SpeechLabClient.OcrImage(token, imgBytes, fileName, mime, promptId, patientId, 120);
                sw.Stop();
                res["ok"] = true;
                res["elapsedMs"] = sw.ElapsedMilliseconds;
                SendJson(ns, 200, res, corsOrigin);
            }
            catch (Exception ex) { SendSpeechError(ns, ex, corsOrigin); }
        }

        private void HandleSpeechNote(NetworkStream ns, Dictionary<string, string> headers, string requestBody, string corsOrigin)
        {
            try
            {
                string token = GetSpeechToken(headers);
                var reqData = Json.Deserialize<Dictionary<string, object>>(string.IsNullOrWhiteSpace(requestBody) ? "{}" : requestBody);
                string patientId = (reqData != null && reqData.ContainsKey("patient_id") && reqData["patient_id"] != null) ? reqData["patient_id"].ToString() : "__personal_note__";
                string formatName = (reqData != null && reqData.ContainsKey("note_format_name") && reqData["note_format_name"] != null) ? reqData["note_format_name"].ToString() : "";
                string timezone = (reqData != null && reqData.ContainsKey("timezone") && reqData["timezone"] != null) ? reqData["timezone"].ToString() : "Asia/Taipei";
                var recordIds = new List<string>();
                if (reqData != null && reqData.ContainsKey("record_ids") && reqData["record_ids"] is System.Collections.ArrayList)
                {
                    foreach (object o in (System.Collections.ArrayList)reqData["record_ids"])
                    {
                        if (o != null && !string.IsNullOrWhiteSpace(o.ToString()))
                            recordIds.Add(o.ToString().Trim());
                    }
                }
                var sw = System.Diagnostics.Stopwatch.StartNew();
                var res = SpeechLabClient.GenerateNote(token, patientId, recordIds, formatName, timezone);
                sw.Stop();
                res["ok"] = true;
                res["elapsedMs"] = sw.ElapsedMilliseconds;
                SendJson(ns, 200, res, corsOrigin);
            }
            catch (Exception ex) { SendSpeechError(ns, ex, corsOrigin); }
        }

        private void HandleGmrChat(NetworkStream ns, string requestBody, string corsOrigin)
        {
            try
            {
                var reqData = Json.Deserialize<Dictionary<string, object>>(string.IsNullOrWhiteSpace(requestBody) ? "{}" : requestBody);
                string prompt = (reqData != null && reqData.ContainsKey("prompt") && reqData["prompt"] != null) ? reqData["prompt"].ToString() : "";
                string context = (reqData != null && reqData.ContainsKey("context") && reqData["context"] != null) ? reqData["context"].ToString().Trim() : "";
                string userId = "";
                string specialty = (reqData != null && reqData.ContainsKey("specialty") && reqData["specialty"] != null) ? reqData["specialty"].ToString().Trim() : "ENT";

                if (string.IsNullOrWhiteSpace(prompt))
                {
                    SendJson(ns, 400, new { error = "請提供 prompt" }, corsOrigin);
                    return;
                }

                var sw = System.Diagnostics.Stopwatch.StartNew();
                string output = GmrClient.GenerateBriefing(userId, specialty, string.IsNullOrEmpty(context) ? " " : context, prompt);
                sw.Stop();

                SendJson(ns, 200, new
                {
                    ok = true,
                    output = output,
                    elapsedMs = sw.ElapsedMilliseconds
                }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = "GMR 執行失敗: " + ex.Message }, corsOrigin);
            }
        }

        private void HandleGmrBriefing(NetworkStream ns, string requestBody, string corsOrigin)
        {
            try
            {
                var reqData = Json.Deserialize<Dictionary<string, object>>(string.IsNullOrWhiteSpace(requestBody) ? "{}" : requestBody);
                string chartStr = (reqData != null && reqData.ContainsKey("chart") && reqData["chart"] != null) ? reqData["chart"].ToString().Trim() : "";
                string divStr = (reqData != null && reqData.ContainsKey("division") && reqData["division"] != null) ? reqData["division"].ToString().Trim() : "330";
                string promptText = (reqData != null && reqData.ContainsKey("promptText") && reqData["promptText"] != null) ? reqData["promptText"].ToString() : "";
                string extraNotes = (reqData != null && reqData.ContainsKey("extraNotes") && reqData["extraNotes"] != null) ? reqData["extraNotes"].ToString().Trim() : "";
                string userId = "";

                int chart = 0;
                int.TryParse(chartStr, out chart);
                if (chart <= 0 && string.IsNullOrEmpty(extraNotes))
                {
                    SendJson(ns, 400, new { error = "請提供病歷號 (chart) 或補充病歷文字" }, corsOrigin);
                    return;
                }
                if (string.IsNullOrWhiteSpace(promptText))
                {
                    SendJson(ns, 400, new { error = "請提供 promptText" }, corsOrigin);
                    return;
                }

                var sw = System.Diagnostics.Stopwatch.StartNew();
                var refDocs = new List<Dictionary<string, string>>();
                var userSb = new StringBuilder();
                int totalChars = 0;

                if (chart > 0)
                {
                    if (string.IsNullOrEmpty(_moServer))
                        _moServer = MoClient.FindWorkingMoServer("");

                    short divCode = 330;
                    short.TryParse(divStr, out divCode);
                    int vsn = 0;
                    string idNo = "";
                    Dictionary<string, object> ptInfo = null;

                    try
                    {
                        var pts = MoClient.QueryInpatients(_moServer, divCode, "", _doctorNameMap);
                        lock (_metaLock)
                        {
                            foreach (var pt in pts)
                            {
                                string ch = pt.ContainsKey("chartNumber") ? (pt["chartNumber"] ?? "").ToString() : "";
                                string vs = pt.ContainsKey("vsn") ? (pt["vsn"] ?? "").ToString() : "";
                                string id = pt.ContainsKey("idNo") ? (pt["idNo"] ?? "").ToString() : "";
                                if (!string.IsNullOrEmpty(ch)) _chartLookup[ch] = new[] { vs, id };
                                if (ch == chart.ToString()) ptInfo = pt;
                            }
                        }
                        if (ptInfo != null)
                        {
                            int.TryParse((ptInfo["vsn"] ?? "").ToString(), out vsn);
                            idNo = (ptInfo["idNo"] ?? "").ToString();
                        }
                    }
                    catch { }

                    userSb.AppendLine("【病患基本資料】");
                    if (ptInfo != null)
                    {
                        userSb.AppendFormat("床號: {0} | 病歷號: {1} | 姓名: {2} | 性別: {3} | 年齡: {4} | 入院日: {5} | 主治醫師: {6}\n",
                            ptInfo["bedNumber"], ptInfo["chartNumber"], ptInfo["name"], ptInfo["gender"], ptInfo["age"], ptInfo["admissionDate"], ptInfo["doctorName"]);
                    }
                    else
                    {
                        userSb.AppendLine("病歷號: " + chart);
                    }

                    var detail = MoClient.QueryPatientDetail(_moServer, chart, vsn, idNo);
                    string diag = (detail.ContainsKey("diagnosis") && detail["diagnosis"] != null) ? detail["diagnosis"].ToString() : "";
                    if (string.IsNullOrEmpty(diag) && ptInfo != null && ptInfo.ContainsKey("fallbackDiagnosis"))
                        diag = (ptInfo["fallbackDiagnosis"] ?? "").ToString();
                    if (!string.IsNullOrEmpty(diag))
                    {
                        userSb.AppendLine("\n【問題清單 / 診斷】");
                        userSb.AppendLine(diag);
                    }

                    var meds = detail["medications"] as List<Dictionary<string, object>>;
                    if (meds != null && meds.Count > 0)
                    {
                        var sec = new StringBuilder();
                        foreach (var m in meds)
                        {
                            sec.AppendFormat("- {0} | {1} {2} {3} (起始: {4})\n",
                                m["name"], m["dose"], m["frequency"], m["route"], m["startDate"]);
                        }
                        string t = sec.ToString().Trim();
                        if (t.Length > 0) { refDocs.Add(new Dictionary<string, string> { { "title", "Medication" }, { "text", t } }); totalChars += t.Length; }
                    }

                    var labs = detail["labTests"] as List<Dictionary<string, object>>;
                    if (labs != null && labs.Count > 0)
                    {
                        var sec = new StringBuilder();
                        int maxLabs = Math.Min(labs.Count, 80);
                        for (int i = 0; i < maxLabs; i++)
                        {
                            var l = labs[i];
                            string abn = l.ContainsKey("abnormalDir") && l["abnormalDir"] != null ? (" [" + l["abnormalDir"] + "]") : "";
                            string refR = l.ContainsKey("referenceRange") && l["referenceRange"] != null ? (" (Ref: " + l["referenceRange"] + ")") : "";
                            sec.AppendFormat("- [{0}] {1}: {2} {3}{4}{5}\n",
                                l["orderedDate"], l["name"], l["value"], l["unit"], abn, refR);
                        }
                        string t = sec.ToString().Trim();
                        if (t.Length > 0) { refDocs.Add(new Dictionary<string, string> { { "title", "Lab Data" }, { "text", t } }); totalChars += t.Length; }
                    }

                    var exams = detail["examinations"] as List<Dictionary<string, object>>;
                    if (exams != null && exams.Count > 0)
                    {
                        var sec = new StringBuilder();
                        int maxEx = Math.Min(exams.Count, 20);
                        for (int i = 0; i < maxEx; i++)
                        {
                            var ex = exams[i];
                            string fnd = ex.ContainsKey("finding") && ex["finding"] != null ? ("\n  報告: " + ex["finding"]) : "";
                            sec.AppendFormat("- [{0}] {1} ({2}){3}\n",
                                ex["orderedDate"], ex["name"], ex["status"], fnd);
                        }
                        string t = sec.ToString().Trim();
                        if (t.Length > 0) { refDocs.Add(new Dictionary<string, string> { { "title", "Exam Data" }, { "text", t } }); totalChars += t.Length; }
                    }

                    string gmrAdmitDate = (ptInfo != null && ptInfo.ContainsKey("admissionDate")) ? (ptInfo["admissionDate"] ?? "").ToString() : "";
                    var surgeries = GetOrSurgeriesForChart(chart, divStr, gmrAdmitDate);
                    if (surgeries.Count > 0)
                    {
                        var sec = new StringBuilder();
                        foreach (var s in surgeries)
                        {
                            string dt = s.ContainsKey("opDate") ? (s["opDate"] ?? "").ToString() : "";
                            string proc = s.ContainsKey("opProcedure") ? (s["opProcedure"] ?? "").ToString() : "";
                            string preDx = s.ContainsKey("preOpDx") ? (s["preOpDx"] ?? "").ToString() : "";
                            string st = s.ContainsKey("status") ? (s["status"] ?? "").ToString() : "";
                            string dr = s.ContainsKey("surgeon") ? (s["surgeon"] ?? "").ToString() : "";
                            sec.AppendFormat("- [{0}] {1}{2}{3}{4}\n",
                                dt, proc,
                                string.IsNullOrEmpty(preDx) ? "" : (" | 術前診斷: " + preDx),
                                string.IsNullOrEmpty(dr) ? "" : (" | 醫師: " + dr),
                                string.IsNullOrEmpty(st) ? "" : (" (" + st + ")"));
                        }
                        string t = sec.ToString().Trim();
                        if (t.Length > 0) { refDocs.Add(new Dictionary<string, string> { { "title", "Operation Note" }, { "text", t } }); totalChars += t.Length; }
                    }

                    var nursing = detail.ContainsKey("nursing") ? detail["nursing"] as Dictionary<string, object> : null;
                    if (nursing != null && nursing.Count > 0)
                    {
                        var sec = new StringBuilder();
                        var vParts = new List<string>();
                        if (nursing.ContainsKey("bt")) vParts.Add("BT " + nursing["bt"] + "°C");
                        if (nursing.ContainsKey("btMax24h")) vParts.Add("24h max " + nursing["btMax24h"] + "°C");
                        if (nursing.ContainsKey("hr")) vParts.Add("HR " + nursing["hr"]);
                        if (nursing.ContainsKey("rr")) vParts.Add("RR " + nursing["rr"]);
                        if (nursing.ContainsKey("sbp")) vParts.Add("BP " + nursing["sbp"] + "/" + (nursing.ContainsKey("dbp") ? nursing["dbp"] : ""));
                        if (nursing.ContainsKey("spo2")) vParts.Add("SpO2 " + nursing["spo2"] + "%" + (nursing.ContainsKey("o2Device") ? " (" + nursing["o2Device"] + ")" : ""));
                        if (nursing.ContainsKey("pain")) vParts.Add("Pain " + nursing["pain"]);
                        if (vParts.Count > 0) sec.AppendLine("- Vital Signs (" + (nursing.ContainsKey("vitalTime") ? nursing["vitalTime"] : "") + "): " + string.Join(", ", vParts));

                        var drains = nursing.ContainsKey("drains") ? nursing["drains"] as List<Dictionary<string, object>> : null;
                        if (drains != null && drains.Count > 0)
                        {
                            var dParts = new List<string>();
                            foreach (var d in drains) dParts.Add(d["date"] + ": " + d["totalMl"] + " mL");
                            sec.AppendLine("- Drain 引流量: " + string.Join(" | ", dParts));
                        }
                        if (nursing.ContainsKey("urineMl")) sec.AppendLine("- Urine (" + nursing["urineDate"] + "): " + nursing["urineMl"] + " mL");
                        if (nursing.ContainsKey("intakeMl")) sec.AppendLine("- Intake (" + nursing["intakeDate"] + "): " + nursing["intakeMl"] + " mL");
                        string t = sec.ToString().Trim();
                        if (t.Length > 0) { refDocs.Add(new Dictionary<string, string> { { "title", "Vital Sign" }, { "text", t } }); totalChars += t.Length; }
                    }

                    // Recent cleaned OPD/ER records (OS21)
                    try
                    {
                        var os21 = MoClient.QueryOs21Records(_moServer, chart, 3, 180, _doctorNameMap);
                        if (os21 != null && os21.Count > 0)
                        {
                            var sec = new StringBuilder();
                            foreach (var rec in os21)
                            {
                                sec.AppendLine(string.Format("- {0} [{1} {2} {3}]", rec["date"], rec["type"], rec["dept"], rec["doctor"]));
                                if (rec.ContainsKey("subjective")) sec.AppendLine("  S: " + rec["subjective"].ToString().Replace("\n", " / "));
                                if (rec.ContainsKey("objective")) sec.AppendLine("  O: " + rec["objective"].ToString().Replace("\n", " / "));
                                var prs = rec.ContainsKey("procedures") ? rec["procedures"] as List<Dictionary<string, object>> : null;
                                if (prs != null && prs.Count > 0)
                                {
                                    var pNames = new List<string>();
                                    foreach (var pr in prs)
                                    {
                                        string n = pr["name"].ToString();
                                        string nt = pr.ContainsKey("note") ? ("(" + pr["note"] + ")") : "";
                                        pNames.Add(n + nt);
                                    }
                                    sec.AppendLine("  檢查處置: " + string.Join("；", pNames));
                                }
                                var mds = rec.ContainsKey("medications") ? rec["medications"] as List<Dictionary<string, object>> : null;
                                if (mds != null && mds.Count > 0)
                                {
                                    var mNames = new List<string>();
                                    foreach (var md in mds)
                                    {
                                        string n = md["name"].ToString();
                                        string u = md.ContainsKey("frequency") ? (" " + md["frequency"]) : "";
                                        mNames.Add(n + u);
                                    }
                                    sec.AppendLine("  藥物: " + string.Join("；", mNames));
                                }
                            }
                            string t = sec.ToString().Trim();
                            if (t.Length > 0) { refDocs.Add(new Dictionary<string, string> { { "title", "OPD/ER Note" }, { "text", t } }); totalChars += t.Length; }
                        }
                    }
                    catch { }
                }

                if (!string.IsNullOrEmpty(extraNotes))
                {
                    userSb.AppendLine("\n【補充病歷 / 口頭交班資料】");
                    userSb.AppendLine(extraNotes);
                }

                string userText = userSb.ToString().Trim();
                if (userText.Length > 0)
                {
                    refDocs.Insert(0, new Dictionary<string, string> { { "title", "User Input" }, { "text", userText } });
                    totalChars += userText.Length;
                }

                string aiOutput = GmrClient.GenerateBriefingWithDocs(userId, "ENT", refDocs, promptText);
                sw.Stop();

                SendJson(ns, 200, new
                {
                    output = aiOutput,
                    elapsedMs = sw.ElapsedMilliseconds,
                    dataLength = totalChars,
                    docCount = refDocs.Count
                }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private void ResolveChartMeta(int chart, string division, ref int vsn, ref string idNo)
        {
            if (vsn > 0 && !string.IsNullOrEmpty(idNo)) return;
            string chartKey = chart.ToString(CultureInfo.InvariantCulture);
            string[] cached = null;
            lock (_metaLock)
            {
                _chartLookup.TryGetValue(chartKey, out cached);
            }
            if (cached == null)
            {
                short divCode = 330;
                short.TryParse(division, out divCode);
                try
                {
                    var pts = MoClient.QueryInpatients(_moServer, divCode, "", _doctorNameMap);
                    lock (_metaLock)
                    {
                        foreach (var p in pts)
                        {
                            string c = (p["chartNumber"] ?? "").ToString();
                            if (!string.IsNullOrEmpty(c))
                                _chartLookup[c] = new[] {
                                    (p["vsn"] ?? "").ToString(),
                                    (p["idNo"] ?? "").ToString(),
                                    (p["admissionDate"] ?? "").ToString(),
                                    (p["fallbackDiagnosis"] ?? "").ToString()
                                };
                        }
                        _chartLookup.TryGetValue(chartKey, out cached);
                    }
                }
                catch { }
            }
            if (cached != null)
            {
                if (vsn <= 0) int.TryParse(cached[0], out vsn);
                if (string.IsNullOrEmpty(idNo)) idNo = cached[1];
            }
            if (string.IsNullOrEmpty(idNo))
            {
                try
                {
                    var basic = MoClient.QueryPatientBasicInfo(chart);
                    if (basic != null && basic.ContainsKey("idNo")) idNo = (basic["idNo"] ?? "").ToString();
                }
                catch { }
            }
        }

        private void HandleNpAdmissionAssessment(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                int chart = 0, vsn = 0;
                if (q.ContainsKey("chart")) int.TryParse(q["chart"].Trim(), out chart);
                if (q.ContainsKey("vsn")) int.TryParse(q["vsn"].Trim(), out vsn);
                string div = q.ContainsKey("div") ? q["div"].Trim() : "330";
                if (chart <= 0 && vsn <= 0)
                {
                    SendJson(ns, 400, new { error = "請提供 chart 或 vsn" }, corsOrigin);
                    return;
                }
                if (string.IsNullOrEmpty(_moServer)) _moServer = MoClient.FindWorkingMoServer("");
                string idNo = "";
                if (chart > 0 && vsn <= 0) ResolveChartMeta(chart, div, ref vsn, ref idNo);

                var sw = System.Diagnostics.Stopwatch.StartNew();
                var data = MoClient.QueryNursingAdmissionAssessment(chart, vsn);
                sw.Stop();
                data["elapsedMs"] = sw.ElapsedMilliseconds;
                SendJson(ns, 200, data, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private Dictionary<string, object> BuildAdmissionBundle(int chart, int vsn, string idNo, string division, int days)
        {
            if (string.IsNullOrEmpty(_moServer)) _moServer = MoClient.FindWorkingMoServer("");
            if (_doctorNameMap == null || _divisionNameMap == null) { try { GetOrBuildMetaJson(); } catch { } }
            ResolveChartMeta(chart, division, ref vsn, ref idNo);
            string rptSrv = MoClient.FindWorkingRptServer(_moServer);
            if (days <= 0) days = 60;

            var sb = new StringBuilder();
            var stats = new Dictionary<string, object>();

            // 1. Basic info (de-identified: age & gender only)
            Dictionary<string, object> basic = null;
            try { basic = MoClient.QueryPatientBasicInfo(chart); } catch { }
            sb.AppendLine("【基本資料】");
            if (basic != null)
            {
                string ageStr = basic.ContainsKey("age") ? (basic["age"] + " 歲") : "（讀不到）";
                string sexRaw = basic.ContainsKey("gender") ? (basic["gender"] ?? "").ToString() : "";
                string sexZh = sexRaw == "Male" ? "男" : (sexRaw == "Female" ? "女" : sexRaw);
                sb.AppendLine(string.Format("年齡：{0}；性別：{1}", ageStr, string.IsNullOrEmpty(sexZh) ? "（讀不到）" : sexZh));
            }

            // 2. Nursing Admission Assessment (NPCLIENT: npbfr / npbfr2 / npoth / nppahr / nppohr)
            Dictionary<string, object> npAdm = null;
            try
            {
                npAdm = MoClient.QueryNursingAdmissionAssessment(chart, vsn);
                var lines = new List<string>();
                Action<string, string> addField = (k, lbl) => {
                    if (npAdm.ContainsKey(k) && npAdm[k] != null && !string.IsNullOrWhiteSpace(npAdm[k].ToString()))
                        lines.Add(lbl + "：" + npAdm[k]);
                };
                Action<string, string> addList = (k, lbl) => {
                    var lst = npAdm.ContainsKey(k) ? npAdm[k] as List<string> : null;
                    if (lst != null && lst.Count > 0) lines.Add(lbl + "：" + string.Join("、", lst));
                };
                addField("occupation", "職業");
                addField("education", "教育程度");
                addField("maritalStatus", "婚姻狀況");
                addField("residence", "居住狀況");
                addField("admissionWay", "入院方式");
                addList("languages", "語言");
                addList("caregivers", "主要照顧者/陪伴者");
                addList("habits", "個人習慣(菸酒檳榔)");
                addList("pastHistory", "護理評估過去病史");
                addList("familyHistory", "護理評估家族史");
                addList("allergies", "護理評估過敏史");
                addList("pastAdmissions", "過去住院史");
                addList("pastSurgeries", "過去手術史");
                if (lines.Count > 0)
                {
                    sb.AppendLine("\n【入院護理評估 (NPCLIENT)】");
                    foreach (var l in lines) sb.AppendLine("- " + l);
                }
                stats["npAssessmentFields"] = lines.Count;
            }
            catch { stats["npAssessmentFields"] = 0; }

            // 3. NP21 Vitals
            Dictionary<string, object> npVitals = null;
            if (vsn > 0)
            {
                try
                {
                    npVitals = MoClient.QueryNursingVitalsAndDrain(chart, vsn);
                    var vParts = new List<string>();
                    if (npVitals.ContainsKey("bt")) vParts.Add("BT " + npVitals["bt"] + "°C");
                    if (npVitals.ContainsKey("hr")) vParts.Add("HR " + npVitals["hr"]);
                    if (npVitals.ContainsKey("rr")) vParts.Add("RR " + npVitals["rr"]);
                    if (npVitals.ContainsKey("sbp") && npVitals.ContainsKey("dbp")) vParts.Add("BP " + npVitals["sbp"] + "/" + npVitals["dbp"]);
                    if (npVitals.ContainsKey("spo2")) vParts.Add("SpO2 " + npVitals["spo2"] + "%");
                    if (vParts.Count > 0)
                    {
                        sb.AppendLine("\n【最新護理生命徵象 (NP21)】");
                        sb.AppendLine(string.Join(", ", vParts));
                    }
                }
                catch { }
            }

            // 4. OR Surgery Diagnosis & Procedure (single-call QueryOrDivOpr filtered by chart — ~0.3s instead of 58 sequential daily DCOM calls!)
            var surgeries = new List<Dictionary<string, object>>();
            try
            {
                DateTime d1 = DateTime.Today.AddDays(-Math.Min(days, 60));
                DateTime d2 = DateTime.Today.AddDays(14);
                string d1Fmt = d1.ToString("yyyy/MM/dd", CultureInfo.InvariantCulture);
                string d2Fmt = d2.ToString("yyyy/MM/dd", CultureInfo.InvariantCulture);
                string chartStr = chart.ToString(CultureInfo.InvariantCulture);
                string divCode = string.IsNullOrWhiteSpace(division) ? "330" : division.Trim();
                var tOr = MidasClient.QueryOrDivOpr(_orServer, divCode, d1Fmt, d2Fmt);
                foreach (var r in tOr.Rows)
                {
                    if (GetField(r, "tc1") == "9") continue;
                    if (GetField(r, "chart").Trim() != chartStr) continue;
                    surgeries.Add(BuildOrSurgeryItem(r));
                }
                if (surgeries.Count > 0)
                {
                    sb.AppendLine("\n【手術紀錄 (OR 排程/術前診斷與術式)】");
                    foreach (var op in surgeries)
                    {
                        sb.AppendLine(string.Format("- 日期：{0} ({1})", op["opDate"], op["status"]));
                        if (op.ContainsKey("preOpDx") && !string.IsNullOrWhiteSpace(op["preOpDx"].ToString()))
                            sb.AppendLine("  Preoperative Diagnosis: " + op["preOpDx"]);
                        if (op.ContainsKey("opProcedure") && !string.IsNullOrWhiteSpace(op["opProcedure"].ToString()))
                            sb.AppendLine("  Operation: " + op["opProcedure"]);
                        if (op.ContainsKey("remark") && !string.IsNullOrWhiteSpace(op["remark"].ToString()))
                            sb.AppendLine("  備註: " + op["remark"]);
                    }
                }
            }
            catch { }
            stats["surgeries"] = surgeries.Count;

            // 5. OS21 OPD/ER Records (recent 3 visits within 180d)
            List<Dictionary<string, object>> os21 = null;
            try
            {
                os21 = MoClient.QueryOs21Records(_moServer, chart, 3, 180, _doctorNameMap);
                if (os21 != null && os21.Count > 0)
                {
                    sb.AppendLine("\n【近期門急診紀錄 (OS21)】");
                    foreach (var rec in os21)
                    {
                        sb.AppendLine(string.Format("- {0} [{1} {2} {3}]", rec["date"], rec["type"], rec["dept"], rec["doctor"]));
                        if (rec.ContainsKey("subjective")) sb.AppendLine("  S: " + rec["subjective"].ToString().Replace("\n", " / "));
                        if (rec.ContainsKey("objective")) sb.AppendLine("  O: " + rec["objective"].ToString().Replace("\n", " / "));
                        var prs = rec.ContainsKey("procedures") ? rec["procedures"] as List<Dictionary<string, object>> : null;
                        if (prs != null && prs.Count > 0)
                        {
                            var pNames = new List<string>();
                            foreach (var pr in prs)
                            {
                                string n = pr["name"].ToString();
                                string nt = pr.ContainsKey("note") ? ("(" + pr["note"] + ")") : "";
                                pNames.Add(n + nt);
                            }
                            sb.AppendLine("  檢查處置: " + string.Join("；", pNames));
                        }
                        var mds = rec.ContainsKey("medications") ? rec["medications"] as List<Dictionary<string, object>> : null;
                        if (mds != null && mds.Count > 0)
                        {
                            var mNames = new List<string>();
                            foreach (var md in mds)
                            {
                                string n = md["name"].ToString();
                                string u = md.ContainsKey("frequency") ? (" " + md["frequency"]) : "";
                                mNames.Add(n + u);
                            }
                            sb.AppendLine("  藥物: " + string.Join("；", mNames));
                        }
                    }
                }
            }
            catch { }
            stats["os21"] = os21 != null ? os21.Count : 0;

            // 6. Labs within `days` (default 60d, capped at 120 items in clinicalText to prevent GMR token overflow)
            if (days > 180) days = 180;
            var labs = MoClient.QueryAllLabTests(rptSrv, chart, idNo, days);
            if (labs.Count > 0)
            {
                sb.AppendLine(string.Format("\n【近 {0} 天檢驗結果 (Lab)】", days));
                int labLimit = Math.Min(labs.Count, 120);
                for (int li = 0; li < labLimit; li++)
                {
                    var l = labs[li];
                    string abn = (l.ContainsKey("isAbnormal") && (bool)l["isAbnormal"]) ? (" [" + (l.ContainsKey("abnormalDir") ? l["abnormalDir"] : "異常") + "]") : "";
                    string unit = l.ContainsKey("unit") && !string.IsNullOrEmpty(l["unit"].ToString()) ? (" " + l["unit"]) : "";
                    string refR = l.ContainsKey("referenceRange") ? (" (ref " + l["referenceRange"] + ")") : "";
                    sb.AppendLine(string.Format("- [{0}] ({1}) {2}: {3}{4}{5}{6}",
                        l["orderedDate"], l["category"], l["name"], l["value"], unit, refR, abn));
                }
            }
            stats["labs"] = labs.Count;

            // 7. Imaging / Examinations / Pathology within `days` (default 60d)
            var exams = MoClient.QueryExaminationsWindow(rptSrv, chart, days, 12);
            if (exams.Count > 0)
            {
                sb.AppendLine(string.Format("\n【近 {0} 天檢查／影像／病理報告】", days));
                foreach (var ex in exams)
                {
                    string fnd = ex.ContainsKey("finding") && ex["finding"] != null ? ("\n  報告: " + ex["finding"]) : "";
                    sb.AppendLine(string.Format("- [{0}] {1} ({2}){3}", ex["orderedDate"], ex["name"], ex["status"], fnd));
                }
            }
            stats["exams"] = exams.Count;

            Dictionary<string, object> safeBasic = null;
            if (basic != null)
            {
                safeBasic = new Dictionary<string, object>(basic);
                safeBasic.Remove("idNo"); // 不在 admission-bundle JSON 暴露身分證字號
            }
            var bundle = new Dictionary<string, object>();
            bundle["chart"] = chart;
            bundle["vsn"] = vsn;
            bundle["days"] = days;
            bundle["stats"] = stats;
            bundle["basic"] = safeBasic;
            bundle["npAssessment"] = npAdm;
            bundle["npVitals"] = npVitals;
            bundle["surgeries"] = surgeries;
            bundle["os21"] = os21;
            bundle["labTests"] = labs;
            bundle["examinations"] = exams;
            bundle["clinicalText"] = sb.ToString().Trim();
            return bundle;
        }

        private void ResolveChartFromQuery(Dictionary<string, string> q, out int chart, out string idNo)
        {
            chart = 0;
            idNo = "";
            if (q != null)
            {
                if (q.ContainsKey("chart") && !string.IsNullOrWhiteSpace(q["chart"]))
                    int.TryParse(q["chart"].Trim(), out chart);
                if (q.ContainsKey("id_no") && !string.IsNullOrWhiteSpace(q["id_no"]))
                    idNo = q["id_no"].Trim().ToUpperInvariant();
                else if (q.ContainsKey("idNo") && !string.IsNullOrWhiteSpace(q["idNo"]))
                    idNo = q["idNo"].Trim().ToUpperInvariant();
            }
            if (chart == 0 && !string.IsNullOrEmpty(idNo))
            {
                try
                {
                    var pt = MoClient.QueryPatientByIdNo(idNo);
                    if (pt != null && pt.ContainsKey("chartNumber") && pt["chartNumber"] != null)
                        int.TryParse(pt["chartNumber"].ToString().Trim(), out chart);
                }
                catch { }
            }
        }

        private void HandlePatientLookup(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                int chart = 0;
                string idNo = "";
                if (q.ContainsKey("chart") && !string.IsNullOrWhiteSpace(q["chart"]))
                    int.TryParse(q["chart"].Trim(), out chart);
                if (q.ContainsKey("id_no") && !string.IsNullOrWhiteSpace(q["id_no"]))
                    idNo = q["id_no"].Trim().ToUpperInvariant();
                else if (q.ContainsKey("idNo") && !string.IsNullOrWhiteSpace(q["idNo"]))
                    idNo = q["idNo"].Trim().ToUpperInvariant();

                if (chart == 0 && string.IsNullOrEmpty(idNo))
                {
                    SendJson(ns, 400, new { error = "請提供身分證字號 id_no 或病歷號 chart" }, corsOrigin);
                    return;
                }

                var sw = System.Diagnostics.Stopwatch.StartNew();
                Dictionary<string, object> pt = !string.IsNullOrEmpty(idNo)
                    ? MoClient.QueryPatientByIdNo(idNo)
                    : MoClient.QueryPatientBasicInfo(chart);
                sw.Stop();

                bool found = pt != null && pt.Count > 0 && pt.ContainsKey("chartNumber");
                SendJson(ns, 200, new
                {
                    ok = true,
                    found = found,
                    patient = found ? pt : null,
                    elapsedMs = sw.ElapsedMilliseconds
                }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private void HandlePacsList(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                int chart;
                string idNo;
                ResolveChartFromQuery(q, out chart, out idNo);
                string an = "";
                if (q.ContainsKey("an") && !string.IsNullOrWhiteSpace(q["an"])) an = q["an"].Trim();
                else if (q.ContainsKey("order_no") && !string.IsNullOrWhiteSpace(q["order_no"])) an = q["order_no"].Trim();
                else if (q.ContainsKey("ord_no") && !string.IsNullOrWhiteSpace(q["ord_no"])) an = q["ord_no"].Trim();
                if (an.StartsWith("his-exm-", StringComparison.OrdinalIgnoreCase))
                    an = an.Substring("his-exm-".Length);

                if (chart == 0 || string.IsNullOrEmpty(an))
                {
                    SendJson(ns, 400, new { error = "請提供有效病歷號 chart（或 id_no）與檢查單號 an" }, corsOrigin);
                    return;
                }

                var sw = System.Diagnostics.Stopwatch.StartNew();
                var req = (HttpWebRequest)WebRequest.Create("http://eip.sltung.com.tw/EIP/service/INFI/getInfiPacsJpg.php");
                req.Proxy = null;
                req.Method = "POST";
                req.Timeout = 10000;
                req.ReadWriteTimeout = 10000;
                req.ContentType = "application/x-www-form-urlencoded";
                string postData = "PID=" + Uri.EscapeDataString(chart.ToString(CultureInfo.InvariantCulture))
                    + "&AN=" + Uri.EscapeDataString(an);
                byte[] postBytes = Encoding.ASCII.GetBytes(postData);
                using (var s = req.GetRequestStream()) { s.Write(postBytes, 0, postBytes.Length); }

                string raw = "";
                using (var resp = req.GetResponse())
                using (var sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                    raw = (sr.ReadToEnd() ?? "").Trim();

                var images = new List<Dictionary<string, object>>();
                var seriesMap = new Dictionary<string, List<Dictionary<string, object>>>(StringComparer.Ordinal);
                var seriesOrder = new List<string>();
                if (!string.IsNullOrEmpty(raw) && !raw.Equals("null", StringComparison.OrdinalIgnoreCase) && raw.StartsWith("{"))
                {
                    var dict = Json.Deserialize<Dictionary<string, object>>(raw);
                    if (dict != null)
                    {
                        var sortedKeys = new List<string>(dict.Keys);
                        sortedKeys.Sort((a, b) =>
                        {
                            int ia, ib;
                            bool pa = int.TryParse(a, out ia), pb = int.TryParse(b, out ib);
                            if (pa && pb) return ia.CompareTo(ib);
                            return string.CompareOrdinal(a, b);
                        });
                        foreach (string k in sortedKeys)
                        {
                            var item = dict[k] as Dictionary<string, object>;
                            if (item == null) continue;
                            string uid = item.ContainsKey("SOP_INSTANCE_UID") && item["SOP_INSTANCE_UID"] != null ? item["SOP_INSTANCE_UID"].ToString().Trim() : "";
                            string wadoUrl = item.ContainsKey("WADO_URL") && item["WADO_URL"] != null ? item["WADO_URL"].ToString().Trim() : "";
                            if (string.IsNullOrEmpty(uid) || string.IsNullOrEmpty(wadoUrl)) continue;
                            if (!wadoUrl.StartsWith("http://10.", StringComparison.OrdinalIgnoreCase) && !wadoUrl.StartsWith("https://10.", StringComparison.OrdinalIgnoreCase))
                                continue;

                            lock (_pacsLock)
                            {
                                if (!_pacsWadoCache.ContainsKey(uid))
                                {
                                    _pacsWadoOrder.Enqueue(uid);
                                    while (_pacsWadoOrder.Count > 5000)
                                    {
                                        string oldUid = _pacsWadoOrder.Dequeue();
                                        _pacsWadoCache.Remove(oldUid);
                                    }
                                }
                                _pacsWadoCache[uid] = wadoUrl;
                            }

                            int lastDot = uid.LastIndexOf('.');
                            string sKey = lastDot > 0 ? uid.Substring(0, lastDot) : "default";
                            string tail = lastDot > 0 ? uid.Substring(lastDot + 1) : k;

                            int idx = 0;
                            int.TryParse(k, out idx);
                            var imgObj = new Dictionary<string, object>
                            {
                                { "index", idx > 0 ? idx : images.Count + 1 },
                                { "tail", tail },
                                { "seriesKey", sKey },
                                { "sopInstanceUid", uid },
                                { "wadoUrl", wadoUrl },
                                { "imageUrl", "/api/pacs/image?uid=" + Uri.EscapeDataString(uid) }
                            };
                            if (!seriesMap.ContainsKey(sKey))
                            {
                                seriesMap[sKey] = new List<Dictionary<string, object>>();
                                seriesOrder.Add(sKey);
                            }
                            seriesMap[sKey].Add(imgObj);
                        }
                    }
                }

                // 依 SOP Instance UID 尾碼精確排序（支援 Siemens MRI 等 >19 位數字尾碼），並以 DICOM (0020,000E) SeriesInstanceUID 切分與合併序列
                var runs = new List<List<Dictionary<string, object>>>();
                for (int oi = 0; oi < seriesOrder.Count; oi++)
                {
                    var grp = seriesMap[seriesOrder[oi]];
                    grp.Sort((a, b) =>
                    {
                        int cmp = CompareNumericTail((a["tail"] ?? "").ToString(), (b["tail"] ?? "").ToString());
                        if (cmp != 0) return cmp;
                        return Convert.ToInt32(a["index"]).CompareTo(Convert.ToInt32(b["index"]));
                    });

                    int gapCount = 0;
                    for (int i = 1; i < grp.Count; i++)
                    {
                        if (!IsConsecutiveNumericString((grp[i - 1]["tail"] ?? "").ToString(), (grp[i]["tail"] ?? "").ToString()))
                            gapCount++;
                    }

                    if (gapCount > 0 && gapCount <= 32)
                    {
                        var curRun = new List<Dictionary<string, object>> { grp[0] };
                        for (int i = 1; i < grp.Count; i++)
                        {
                            if (!IsConsecutiveNumericString((grp[i - 1]["tail"] ?? "").ToString(), (grp[i]["tail"] ?? "").ToString()))
                            {
                                runs.Add(curRun);
                                curRun = new List<Dictionary<string, object>>();
                            }
                            curRun.Add(grp[i]);
                        }
                        if (curRun.Count > 0) runs.Add(curRun);
                    }
                    else
                    {
                        runs.Add(grp);
                    }
                }

                // 平行讀取各區塊頭尾的 DICOM Header；若同區塊頭尾 SeriesInstanceUID 不同，採二分切分（上限 60 次查詢）
                var metaByUid = new Dictionary<string, DicomSeriesMeta>(StringComparer.Ordinal);
                int totalProbes = 0;
                const int MaxProbes = 60;

                Action<List<Dictionary<string, object>>> probeBatch = (itemsToProbe) =>
                {
                    var uniqueToFetch = new List<Dictionary<string, object>>();
                    var seenUid = new HashSet<string>(StringComparer.Ordinal);
                    foreach (var it in itemsToProbe)
                    {
                        string u = (it["sopInstanceUid"] ?? "").ToString();
                        if (string.IsNullOrEmpty(u) || !seenUid.Add(u)) continue;
                        bool already = false;
                        DicomSeriesMeta cached = null;
                        lock (_pacsLock)
                        {
                            already = metaByUid.ContainsKey(u);
                            if (!already) _pacsDicomMetaCache.TryGetValue(u, out cached);
                            if (!already && cached != null) metaByUid[u] = cached;
                        }
                        if (already || cached != null) continue;
                        if (totalProbes >= MaxProbes) continue;
                        totalProbes++;
                        uniqueToFetch.Add(it);
                    }
                    if (uniqueToFetch.Count == 0) return;

                    var fetchTasks = new List<System.Threading.Tasks.Task>(uniqueToFetch.Count);
                    foreach (var it in uniqueToFetch)
                    {
                        string capUid = (it["sopInstanceUid"] ?? "").ToString();
                        string capWado = (it["wadoUrl"] ?? "").ToString();
                        fetchTasks.Add(System.Threading.Tasks.Task.Factory.StartNew(() =>
                        {
                            DicomSeriesMeta meta = FetchDicomSeriesMeta(capWado);
                            if (meta != null && (!string.IsNullOrEmpty(meta.SeriesUid) || !string.IsNullOrEmpty(meta.Label)))
                            {
                                lock (_pacsLock)
                                {
                                    metaByUid[capUid] = meta;
                                    if (_pacsDicomMetaCache.Count > 4000) _pacsDicomMetaCache.Clear();
                                    _pacsDicomMetaCache[capUid] = meta;
                                }
                            }
                        }));
                    }
                    try { System.Threading.Tasks.Task.WaitAll(fetchTasks.ToArray(), 3500); } catch { }
                };

                // 最多 8 輪（涵蓋單區塊內最多 ~256 張無跳號混排序列的二分切分）
                for (int wave = 0; wave < 8; wave++)
                {
                    var toProbe = new List<Dictionary<string, object>>();
                    foreach (var run in runs)
                    {
                        if (run.Count == 0) continue;
                        toProbe.Add(run[0]);
                        if (run.Count > 1) toProbe.Add(run[run.Count - 1]);
                    }
                    probeBatch(toProbe);

                    bool anySplit = false;
                    var nextRuns = new List<List<Dictionary<string, object>>>(runs.Count);
                    lock (_pacsLock)
                    {
                        foreach (var run in runs)
                        {
                            if (run.Count <= 2)
                            {
                                if (run.Count == 2)
                                {
                                    DicomSeriesMeta m0, m1;
                                    metaByUid.TryGetValue((run[0]["sopInstanceUid"] ?? "").ToString(), out m0);
                                    metaByUid.TryGetValue((run[1]["sopInstanceUid"] ?? "").ToString(), out m1);
                                    if (m0 != null && m1 != null && !string.IsNullOrEmpty(m0.SeriesUid) && !string.IsNullOrEmpty(m1.SeriesUid) &&
                                        !string.Equals(m0.SeriesUid, m1.SeriesUid, StringComparison.Ordinal))
                                    {
                                        nextRuns.Add(new List<Dictionary<string, object>> { run[0] });
                                        nextRuns.Add(new List<Dictionary<string, object>> { run[1] });
                                        continue;
                                    }
                                }
                                nextRuns.Add(run);
                                continue;
                            }
                            DicomSeriesMeta mFirst, mLast;
                            metaByUid.TryGetValue((run[0]["sopInstanceUid"] ?? "").ToString(), out mFirst);
                            metaByUid.TryGetValue((run[run.Count - 1]["sopInstanceUid"] ?? "").ToString(), out mLast);
                            if (mFirst != null && mLast != null &&
                                !string.IsNullOrEmpty(mFirst.SeriesUid) && !string.IsNullOrEmpty(mLast.SeriesUid) &&
                                !string.Equals(mFirst.SeriesUid, mLast.SeriesUid, StringComparison.Ordinal) &&
                                totalProbes < MaxProbes)
                            {
                                int mid = run.Count / 2;
                                nextRuns.Add(run.GetRange(0, mid));
                                nextRuns.Add(run.GetRange(mid, run.Count - mid));
                                anySplit = true;
                            }
                            else
                            {
                                nextRuns.Add(run);
                            }
                        }
                    }
                    runs = nextRuns;
                    if (!anySplit) break;
                }

                // 依真實 DICOM SeriesInstanceUID 合併同序列區塊（無 UID 時退回 sKey）
                var finalMap = new Dictionary<string, List<Dictionary<string, object>>>(StringComparer.Ordinal);
                var finalMeta = new Dictionary<string, DicomSeriesMeta>(StringComparer.Ordinal);
                var finalOrder = new List<string>();
                lock (_pacsLock)
                {
                    for (int ri = 0; ri < runs.Count; ri++)
                    {
                        var run = runs[ri];
                        if (run.Count == 0) continue;
                        DicomSeriesMeta m = null;
                        metaByUid.TryGetValue((run[0]["sopInstanceUid"] ?? "").ToString(), out m);
                        if (m == null && run.Count > 1)
                            metaByUid.TryGetValue((run[run.Count - 1]["sopInstanceUid"] ?? "").ToString(), out m);

                        string key = (m != null && !string.IsNullOrEmpty(m.SeriesUid))
                            ? m.SeriesUid
                            : ((run[0]["seriesKey"] ?? "").ToString() + "#" + ri);

                        if (!finalMap.ContainsKey(key))
                        {
                            finalMap[key] = new List<Dictionary<string, object>>();
                            finalOrder.Add(key);
                            finalMeta[key] = m;
                        }
                        else if (finalMeta[key] == null && m != null)
                        {
                            finalMeta[key] = m;
                        }
                        finalMap[key].AddRange(run);
                    }
                }

                // 依 DICOM SeriesNumber 由小到大排序（無 SeriesNumber 保持原出現順序）
                var origRank = new Dictionary<string, int>(StringComparer.Ordinal);
                for (int i = 0; i < finalOrder.Count; i++) origRank[finalOrder[i]] = i;
                finalOrder.Sort((a, b) =>
                {
                    int na = (finalMeta[a] != null) ? finalMeta[a].SeriesNum : int.MaxValue;
                    int nb = (finalMeta[b] != null) ? finalMeta[b].SeriesNum : int.MaxValue;
                    int cmp = na.CompareTo(nb);
                    return cmp != 0 ? cmp : origRank[a].CompareTo(origRank[b]);
                });

                var seriesList = new List<Dictionary<string, object>>();
                var labelCounts = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
                var rawLabels = new string[finalOrder.Count];
                for (int oi = 0; oi < finalOrder.Count; oi++)
                {
                    DicomSeriesMeta m = finalMeta[finalOrder[oi]];
                    string lbl = (m != null && !string.IsNullOrEmpty(m.Label)) ? m.Label : ("Series " + (oi + 1));
                    rawLabels[oi] = lbl;
                    int cnt;
                    labelCounts[lbl] = labelCounts.TryGetValue(lbl, out cnt) ? (cnt + 1) : 1;
                }

                var labelSeen = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
                int sIdx = 0;
                for (int oi = 0; oi < finalOrder.Count; oi++)
                {
                    string fKey = finalOrder[oi];
                    sIdx++;
                    var grp = finalMap[fKey];
                    grp.Sort((a, b) =>
                    {
                        int cmp = CompareNumericTail((a["tail"] ?? "").ToString(), (b["tail"] ?? "").ToString());
                        if (cmp != 0) return cmp;
                        return Convert.ToInt32(a["index"]).CompareTo(Convert.ToInt32(b["index"]));
                    });
                    var cleanGrp = new List<Dictionary<string, object>>(grp.Count);
                    for (int i = 0; i < grp.Count; i++)
                    {
                        var item = new Dictionary<string, object>
                        {
                            { "index", i + 1 },
                            { "sopInstanceUid", grp[i]["sopInstanceUid"] },
                            { "imageUrl", grp[i]["imageUrl"] }
                        };
                        cleanGrp.Add(item);
                        images.Add(item);
                    }
                    string sLabel = rawLabels[oi];
                    if (labelCounts[sLabel] > 1)
                    {
                        int seen;
                        seen = labelSeen.TryGetValue(sLabel, out seen) ? (seen + 1) : 1;
                        labelSeen[sLabel] = seen;
                        sLabel = System.Text.RegularExpressions.Regex.Replace(sLabel, @"\s*#\d+$", "") + " #" + seen;
                    }
                    seriesList.Add(new Dictionary<string, object>
                    {
                        { "id", "S" + sIdx },
                        { "label", sLabel },
                        { "count", cleanGrp.Count },
                        { "images", cleanGrp }
                    });
                }

                sw.Stop();
                SendJson(ns, 200, new
                {
                    ok = true,
                    chart = chart.ToString(CultureInfo.InvariantCulture),
                    an = an,
                    count = images.Count,
                    series = seriesList,
                    images = images,
                    elapsedMs = sw.ElapsedMilliseconds
                }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = "PACS 清單查詢失敗: " + ex.Message }, corsOrigin);
            }
        }

        private static bool IsAllDigits(string s)
        {
            if (string.IsNullOrEmpty(s)) return false;
            for (int i = 0; i < s.Length; i++)
                if (s[i] < '0' || s[i] > '9') return false;
            return true;
        }

        private static string TrimLeadingZeros(string s)
        {
            int i = 0;
            while (i < s.Length - 1 && s[i] == '0') i++;
            return i > 0 ? s.Substring(i) : s;
        }

        private static int CompareNumericTail(string a, string b)
        {
            a = a ?? "";
            b = b ?? "";
            if (IsAllDigits(a) && IsAllDigits(b))
            {
                string na = TrimLeadingZeros(a);
                string nb = TrimLeadingZeros(b);
                if (na.Length != nb.Length) return na.Length.CompareTo(nb.Length);
                return string.CompareOrdinal(na, nb);
            }
            return string.CompareOrdinal(a, b);
        }

        private static bool IsConsecutiveNumericString(string prev, string curr)
        {
            if (!IsAllDigits(prev) || !IsAllDigits(curr)) return false;
            string a = TrimLeadingZeros(prev);
            string b = TrimLeadingZeros(curr);
            char[] chars = a.ToCharArray();
            int carry = 1;
            for (int i = chars.Length - 1; i >= 0 && carry > 0; i--)
            {
                int d = (chars[i] - '0') + carry;
                if (d == 10) { chars[i] = '0'; carry = 1; }
                else { chars[i] = (char)('0' + d); carry = 0; }
            }
            string aPlusOne = carry > 0 ? ("1" + new string(chars)) : new string(chars);
            return string.Equals(aPlusOne, b, StringComparison.Ordinal);
        }

        private static DicomSeriesMeta FetchDicomSeriesMeta(string wadoJpgUrl)
        {
            try
            {
                string dcmUrl = System.Text.RegularExpressions.Regex.Replace(
                    wadoJpgUrl, @"contentType=[^&]+", "contentType=application/dicom",
                    System.Text.RegularExpressions.RegexOptions.IgnoreCase);
                dcmUrl = System.Text.RegularExpressions.Regex.Replace(
                    dcmUrl, @"&rows=\d+", "",
                    System.Text.RegularExpressions.RegexOptions.IgnoreCase);

                var req = (HttpWebRequest)WebRequest.Create(dcmUrl);
                req.Proxy = null;
                req.Timeout = 3000;
                req.ReadWriteTimeout = 3000;
                byte[] buf = new byte[16384];
                int total = 0;
                try
                {
                    using (var resp = req.GetResponse())
                    using (var st = resp.GetResponseStream())
                    {
                        while (total < buf.Length)
                        {
                            int n = st.Read(buf, total, buf.Length - total);
                            if (n <= 0) break;
                            total += n;
                        }
                        if (total >= buf.Length) { try { req.Abort(); } catch { } }
                    }
                }
                catch { if (total < 140) return null; }
                if (total < 140) return null;
                if (buf[128] != 'D' || buf[129] != 'I' || buf[130] != 'C' || buf[131] != 'M') return null;

                string modality = "", seriesDesc = "", protocolName = "", contrastAgent = "", iop = "", seriesNum = "", seriesUid = "";
                bool isExplicit = true;
                int pos = 132;
                while (pos + 8 <= total)
                {
                    ushort group = BitConverter.ToUInt16(buf, pos);
                    ushort elem = BitConverter.ToUInt16(buf, pos + 2);
                    if (group > 0x0028) break;
                    pos += 4;

                    string vr = "";
                    uint len = 0;
                    bool explicitHere = (group == 0x0002) || isExplicit;
                    if (explicitHere && pos + 4 <= total)
                    {
                        byte b0 = buf[pos], b1 = buf[pos + 1];
                        if (b0 >= 'A' && b0 <= 'Z' && b1 >= 'A' && b1 <= 'Z')
                        {
                            vr = "" + (char)b0 + (char)b1;
                            if (vr == "OB" || vr == "OW" || vr == "OF" || vr == "SQ" || vr == "UT" || vr == "UN" || vr == "UC" || vr == "UR")
                            {
                                if (pos + 8 > total) break;
                                len = BitConverter.ToUInt32(buf, pos + 4);
                                pos += 8;
                            }
                            else
                            {
                                len = BitConverter.ToUInt16(buf, pos + 2);
                                pos += 4;
                            }
                        }
                        else
                        {
                            len = BitConverter.ToUInt32(buf, pos);
                            pos += 4;
                        }
                    }
                    else
                    {
                        len = BitConverter.ToUInt32(buf, pos);
                        pos += 4;
                    }

                    if (len == 0xFFFFFFFF)
                    {
                        // Undefined length sequence/item: track nesting depth until matching (FFFE,E0DD)
                        int depth = 1;
                        while (pos + 8 <= total && depth > 0)
                        {
                            if (buf[pos] == 0xFE && buf[pos + 1] == 0xFF)
                            {
                                ushort del = BitConverter.ToUInt16(buf, pos + 2);
                                if (del == 0xE0DD) { depth--; pos += 8; continue; }
                                if (del == 0xE000 && BitConverter.ToUInt32(buf, pos + 4) == 0xFFFFFFFF) { pos += 8; continue; }
                                if (del == 0xE00D) { pos += 8; continue; }
                            }
                            else if (pos + 12 <= total && buf[pos + 4] == 'S' && buf[pos + 5] == 'Q' && BitConverter.ToUInt32(buf, pos + 8) == 0xFFFFFFFF)
                            {
                                depth++;
                                pos += 12;
                                continue;
                            }
                            pos += 2;
                        }
                        if (depth > 0) break;
                        continue;
                    }
                    if (pos + (long)len > total) break;

                    string val = "";
                    if ((group == 0x0002 && elem == 0x0010) ||
                        (group == 0x0008 && (elem == 0x0060 || elem == 0x103E)) ||
                        (group == 0x0018 && (elem == 0x0010 || elem == 0x1030)) ||
                        (group == 0x0020 && (elem == 0x000E || elem == 0x0011 || elem == 0x0037)))
                    {
                        val = DecodeDicomString(buf, pos, (int)len);
                        if (group == 0x0002 && elem == 0x0010 && val == "1.2.840.10008.1.2")
                            isExplicit = false;
                        else if (group == 0x0008 && elem == 0x0060) modality = val;
                        else if (group == 0x0008 && elem == 0x103E) seriesDesc = val;
                        else if (group == 0x0018 && elem == 0x0010) contrastAgent = val;
                        else if (group == 0x0018 && elem == 0x1030) protocolName = val;
                        else if (group == 0x0020 && elem == 0x000E) seriesUid = val;
                        else if (group == 0x0020 && elem == 0x0011) seriesNum = val;
                        else if (group == 0x0020 && elem == 0x0037) iop = val;
                    }
                    pos += (int)len;
                }

                string plane = "";
                if (!string.IsNullOrEmpty(iop))
                {
                    var parts = iop.Split('\\');
                    if (parts.Length >= 6)
                    {
                        double rx, ry, rz, cx, cy, cz;
                        if (double.TryParse(parts[0], NumberStyles.Float, CultureInfo.InvariantCulture, out rx) &&
                            double.TryParse(parts[1], NumberStyles.Float, CultureInfo.InvariantCulture, out ry) &&
                            double.TryParse(parts[2], NumberStyles.Float, CultureInfo.InvariantCulture, out rz) &&
                            double.TryParse(parts[3], NumberStyles.Float, CultureInfo.InvariantCulture, out cx) &&
                            double.TryParse(parts[4], NumberStyles.Float, CultureInfo.InvariantCulture, out cy) &&
                            double.TryParse(parts[5], NumberStyles.Float, CultureInfo.InvariantCulture, out cz))
                        {
                            double nx = Math.Abs(ry * cz - rz * cy);
                            double ny = Math.Abs(rz * cx - rx * cz);
                            double nz = Math.Abs(rx * cy - ry * cx);
                            if (nz >= nx && nz >= ny) plane = "Ax";
                            else if (ny >= nx && ny >= nz) plane = "Cor";
                            else plane = "Sag";
                        }
                    }
                }

                string name = !string.IsNullOrEmpty(seriesDesc) ? seriesDesc : protocolName;
                if (string.IsNullOrEmpty(name))
                {
                    if (!string.IsNullOrEmpty(plane)) name = (!string.IsNullOrEmpty(modality) ? modality + " " : "") + plane;
                    else if (!string.IsNullOrEmpty(modality)) name = modality + (!string.IsNullOrEmpty(seriesNum) ? " #" + seriesNum : "");
                }
                else if (!string.IsNullOrEmpty(plane))
                {
                    string up = name.ToUpperInvariant();
                    if (!up.Contains("AX") && !up.Contains("COR") && !up.Contains("SAG") && !up.Contains("TRA") && !up.Contains("SCOUT") && !up.Contains("TOPO") && !up.Contains("LOCALIZER"))
                        name = plane + " " + name;
                }

                if (!string.IsNullOrEmpty(contrastAgent))
                {
                    string up = (name ?? "").ToUpperInvariant();
                    if (!up.Contains("C+") && !up.Contains("+C") && !up.Contains("CONTRAST") && !up.Contains("POST"))
                        name = (string.IsNullOrEmpty(name) ? "C+" : (name + " C+"));
                }

                int sNumParsed;
                int sNumVal = int.TryParse(seriesNum, out sNumParsed) ? sNumParsed : int.MaxValue;
                return new DicomSeriesMeta
                {
                    SeriesUid = seriesUid ?? "",
                    SeriesNum = sNumVal,
                    Label = (name ?? "").Trim()
                };
            }
            catch
            {
                return null;
            }
        }

        private static string DecodeDicomString(byte[] buf, int offset, int count)
        {
            if (count <= 0) return "";
            try
            {
                var strictUtf8 = new UTF8Encoding(false, true);
                return strictUtf8.GetString(buf, offset, count).Trim('\0', ' ', '\r', '\n');
            }
            catch
            {
                try { return Encoding.GetEncoding(950).GetString(buf, offset, count).Trim('\0', ' ', '\r', '\n'); }
                catch { return Encoding.ASCII.GetString(buf, offset, count).Trim('\0', ' ', '\r', '\n'); }
            }
        }

        private void HandlePacsImage(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                string uid = q.ContainsKey("uid") ? q["uid"].Trim() : "";
                if (string.IsNullOrEmpty(uid))
                {
                    SendJson(ns, 400, new { error = "請提供 uid" }, corsOrigin);
                    return;
                }
                string wadoUrl = null;
                lock (_pacsLock) { _pacsWadoCache.TryGetValue(uid, out wadoUrl); }
                if (string.IsNullOrEmpty(wadoUrl))
                {
                    SendJson(ns, 404, new { error = "找不到對應的 PACS 影像（請先呼叫 /api/pacs/list）" }, corsOrigin);
                    return;
                }

                int rows = 0;
                if (q.ContainsKey("rows")) int.TryParse(q["rows"].Trim(), out rows);
                if (rows >= 128 && rows <= 2048)
                {
                    wadoUrl = System.Text.RegularExpressions.Regex.Replace(wadoUrl, @"([?&]rows=)\d+", "${1}" + rows.ToString(CultureInfo.InvariantCulture));
                }

                var req = (HttpWebRequest)WebRequest.Create(wadoUrl);
                req.Proxy = null;
                req.Timeout = 15000;
                req.ReadWriteTimeout = 15000;
                using (var resp = req.GetResponse())
                using (var rs = resp.GetResponseStream())
                using (var ms = new MemoryStream())
                {
                    rs.CopyTo(ms);
                    byte[] imgBytes = ms.ToArray();
                    string ct = !string.IsNullOrEmpty(resp.ContentType) ? resp.ContentType : "image/jpeg";
                    SendResponse(ns, 200, "OK", ct, imgBytes, corsOrigin);
                }
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = "PACS 影像抓取失敗: " + ex.Message }, corsOrigin);
            }
        }

        private void HandleAdmissionBundle(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                int chart = 0, vsn = 0, days = 60;
                if (q.ContainsKey("vsn")) int.TryParse(q["vsn"].Trim(), out vsn);
                if (q.ContainsKey("days")) int.TryParse(q["days"].Trim(), out days);
                string idNo;
                ResolveChartFromQuery(q, out chart, out idNo);
                string div = q.ContainsKey("div") ? q["div"].Trim() : "330";
                if (chart == 0)
                {
                    SendJson(ns, 400, new { error = "請提供有效病歷號 chart 或身分證字號 id_no" }, corsOrigin);
                    return;
                }
                var sw = System.Diagnostics.Stopwatch.StartNew();
                var bundle = BuildAdmissionBundle(chart, vsn, idNo, div, days);
                sw.Stop();
                bundle["elapsedMs"] = sw.ElapsedMilliseconds;
                SendJson(ns, 200, bundle, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private void HandleGmrAdmission(NetworkStream ns, string requestBody, string corsOrigin)
        {
            try
            {
                var body = Json.Deserialize<Dictionary<string, object>>(string.IsNullOrWhiteSpace(requestBody) ? "{}" : requestBody);
                if (body == null) body = new Dictionary<string, object>();
                int chart = 0, vsn = 0, days = 60;
                if (body.ContainsKey("chart") && body["chart"] != null) int.TryParse(body["chart"].ToString().Trim(), out chart);
                if (body.ContainsKey("vsn") && body["vsn"] != null) int.TryParse(body["vsn"].ToString().Trim(), out vsn);
                if (body.ContainsKey("days") && body["days"] != null) int.TryParse(body["days"].ToString().Trim(), out days);
                string idNo = (body.ContainsKey("id_no") && body["id_no"] != null) ? body["id_no"].ToString().Trim() : "";
                string division = (body.ContainsKey("division") && body["division"] != null) ? body["division"].ToString().Trim() : "330";
                string promptText = (body.ContainsKey("promptText") && body["promptText"] != null) ? body["promptText"].ToString() : "";
                string extraNotes = (body.ContainsKey("extraNotes") && body["extraNotes"] != null) ? body["extraNotes"].ToString().Trim() : "";
                string userId = "";
                string specialty = (body.ContainsKey("specialty") && body["specialty"] != null && !string.IsNullOrWhiteSpace(body["specialty"].ToString())) ? body["specialty"].ToString().Trim() : "ENT";

                if (chart <= 0) { SendJson(ns, 400, new { error = "請提供有效病歷號 chart" }, corsOrigin); return; }
                if (string.IsNullOrWhiteSpace(promptText)) { SendJson(ns, 400, new { error = "請提供 promptText" }, corsOrigin); return; }

                var sw = System.Diagnostics.Stopwatch.StartNew();
                var bundle = BuildAdmissionBundle(chart, vsn, idNo, division, days);
                string clinicalText = (bundle["clinicalText"] ?? "").ToString();
                if (!string.IsNullOrEmpty(extraNotes)) clinicalText += "\n\n【醫師補充資料】\n" + extraNotes;

                string aiOutput = GmrClient.GenerateBriefing(userId, specialty, clinicalText, promptText);
                sw.Stop();

                SendJson(ns, 200, new
                {
                    output = aiOutput,
                    stats = bundle["stats"],
                    elapsedMs = sw.ElapsedMilliseconds,
                    dataLength = clinicalText.Length
                }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private void HandleOfcSchedule(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                int emp = 0;
                int year = DateTime.Today.Year;
                int month = DateTime.Today.Month;
                if (q.ContainsKey("emp")) int.TryParse(q["emp"].Trim(), out emp);
                if (q.ContainsKey("year")) int.TryParse(q["year"].Trim(), out year);
                if (q.ContainsKey("month")) int.TryParse(q["month"].Trim(), out month);
                if (emp <= 0) { SendJson(ns, 400, new { error = "請提供有效員工編號 emp" }, corsOrigin); return; }
                if (year < 2000 || year > 2100 || month < 1 || month > 12) { SendJson(ns, 400, new { error = "年月格式不正確" }, corsOrigin); return; }

                var sw = System.Diagnostics.Stopwatch.StartNew();
                var rows = MoClient.QueryOfcSchedule(emp, year, month);
                sw.Stop();

                SendJson(ns, 200, new
                {
                    ok = true,
                    empNo = emp,
                    year = year,
                    month = month,
                    rocYear = year - 1911,
                    count = rows.Count,
                    rows = rows,
                    elapsedMs = sw.ElapsedMilliseconds
                }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private string ResolveRepoDir()
        {
            string parentDir = Directory.GetParent(_webRoot) != null ? Directory.GetParent(_webRoot).FullName : _webRoot;
            if (Directory.Exists(Path.Combine(parentDir, ".git")) || File.Exists(Path.Combine(parentDir, "AutoUpdate-HisBridge.ps1")))
                return parentDir;
            return _webRoot;
        }

        private void RefreshGitInfoIfStale(string repoDir)
        {
            lock (_gitInfoLock)
            {
                if ((DateTime.Now - _gitInfoAt).TotalSeconds < 15 && !string.IsNullOrEmpty(_gitSha)) return;
                _gitInfoAt = DateTime.Now;
                try
                {
                    if (!Directory.Exists(Path.Combine(repoDir, ".git"))) return;
                    string gitExe = "git";
                    string pfGit = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Git", "cmd", "git.exe");
                    if (File.Exists(pfGit)) gitExe = pfGit;

                    var psi = new System.Diagnostics.ProcessStartInfo
                    {
                        FileName = gitExe,
                        Arguments = "-C \"" + repoDir + "\" log -1 --format=%h%n%ci%n%s",
                        UseShellExecute = false,
                        RedirectStandardOutput = true,
                        RedirectStandardError = true,
                        StandardOutputEncoding = Encoding.UTF8,
                        CreateNoWindow = true
                    };
                    using (var p = System.Diagnostics.Process.Start(psi))
                    {
                        string output = p.StandardOutput.ReadToEnd();
                        p.WaitForExit(2000);
                        if (p.ExitCode == 0 && !string.IsNullOrEmpty(output))
                        {
                            string[] lines = output.Replace("\r\n", "\n").Split('\n');
                            if (lines.Length > 0) _gitSha = lines[0].Trim();
                            if (lines.Length > 1) _gitDate = lines[1].Trim();
                            if (lines.Length > 2) _gitSubject = lines[2].Trim();
                        }
                    }
                }
                catch { }
            }
        }

        private static string ReadTailLines(string path, int maxLines)
        {
            try
            {
                if (!File.Exists(path)) return "";
                string[] all = File.ReadAllLines(path, Encoding.UTF8);
                int start = Math.Max(0, all.Length - maxLines);
                var sb = new StringBuilder();
                for (int i = start; i < all.Length; i++)
                {
                    if (sb.Length > 0) sb.Append('\n');
                    sb.Append(all[i]);
                }
                return sb.ToString();
            }
            catch { return ""; }
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }

        [DllImport("user32.dll")]
        private static extern bool GetLastInputInfo(ref LASTINPUTINFO lii);

        // 距離上次鍵盤滑鼠操作的秒數；只涵蓋執行本伺服器的登入工作階段，RustDesk 遠端操作也算在內
        private static object GetIdleSec()
        {
            var lii = new LASTINPUTINFO { cbSize = 8 };
            if (!GetLastInputInfo(ref lii)) return null;
            return unchecked((uint)Environment.TickCount - lii.dwTime) / 1000;
        }

        private void HandleAdminStatus(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                string repoDir = ResolveRepoDir();
                RefreshGitInfoIfStale(repoDir);
                var codeSt = MoClient.GetHisCodeCacheStatus();
                bool wantLogs = q.ContainsKey("logs") && (q["logs"] == "1" || q["logs"].Equals("true", StringComparison.OrdinalIgnoreCase));
                bool canSelfUpdate = File.Exists(Path.Combine(repoDir, "AutoUpdate-HisBridge.ps1"));
                string appVersion = "";
                try
                {
                    string vf = Path.Combine(repoDir, "VERSION");
                    if (File.Exists(vf)) appVersion = File.ReadAllText(vf, Encoding.UTF8).Trim();
                }
                catch { }

                var res = new Dictionary<string, object>
                {
                    { "ok", true },
                    { "host", Environment.MachineName },
                    { "port", _port },
                    { "version", appVersion },
                    { "startedAt", _startedAt.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture) },
                    { "uptimeSec", (long)(DateTime.Now - _startedAt).TotalSeconds },
                    { "idleSec", GetIdleSec() },
                    { "orServer", OrServerName ?? "" },
                    { "moServer", MoServerName ?? "" },
                    { "gitSha", _gitSha },
                    { "gitDate", _gitDate },
                    { "gitSubject", _gitSubject },
                    { "canSelfUpdate", canSelfUpdate },
                    { "codesTotal", codeSt["total"] },
                    { "codesCachedAt", codeSt["cachedAt"] },
                    { "codesRefreshing", codeSt["refreshing"] }
                };
                if (wantLogs)
                {
                    res["serverLog"] = ReadTailLines(Path.Combine(repoDir, "or-webserver.log"), 25);
                    res["updateLog"] = ReadTailLines(Path.Combine(repoDir, "or-autoupdate.log"), 25);
                }
                SendJson(ns, 200, res, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { ok = false, host = Environment.MachineName, error = ex.Message }, corsOrigin);
            }
        }

        private void HandleAdminUpdate(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                string parentDir = Directory.GetParent(_webRoot) != null ? Directory.GetParent(_webRoot).FullName : _webRoot;
                string s1 = Path.Combine(parentDir, "AutoUpdate-HisBridge.ps1");
                string s2 = Path.Combine(_webRoot, "AutoUpdate-HisBridge.ps1");
                string scriptPath = File.Exists(s1) ? s1 : (File.Exists(s2) ? s2 : null);

                if (string.IsNullOrEmpty(scriptPath))
                {
                    SendJson(ns, 200, new
                    {
                        ok = false,
                        triggered = false,
                        host = Environment.MachineName,
                        error = "此節點無獨立自動更新腳本（可能為內建版）"
                    }, corsOrigin);
                    return;
                }

                bool noBroadcast = q.ContainsKey("broadcast") && (q["broadcast"] == "0" || q["broadcast"].Equals("false", StringComparison.OrdinalIgnoreCase));
                string args = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + scriptPath + "\"" + (noBroadcast ? " -NoBroadcast" : "");

                var psi = new System.Diagnostics.ProcessStartInfo
                {
                    FileName = "powershell.exe",
                    Arguments = args,
                    WorkingDirectory = Path.GetDirectoryName(scriptPath),
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    WindowStyle = System.Diagnostics.ProcessWindowStyle.Hidden
                };
                System.Diagnostics.Process.Start(psi);

                SendJson(ns, 200, new
                {
                    ok = true,
                    triggered = true,
                    host = Environment.MachineName,
                    broadcast = !noBroadcast,
                    message = "已觸發背景更新（若有新版將自動重啟）"
                }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { ok = false, host = Environment.MachineName, error = ex.Message }, corsOrigin);
            }
        }

        // Tailscale 裝置免 PIN 就是管理員，所以改 PIN 一律要再驗證目前的管理員 PIN
        private void HandleAdminPin(NetworkStream ns, string requestBody, string clientIp, string corsOrigin)
        {
            try
            {
                var body = Json.Deserialize<Dictionary<string, object>>(string.IsNullOrWhiteSpace(requestBody) ? "{}" : requestBody);
                Func<string, string> field = k => (body != null && body.ContainsKey(k) && body[k] != null) ? body[k].ToString().Trim() : "";
                string role = field("role"), current = field("currentPin"), pin = field("pin");

                if (role != "admin" && role != "ent" && role != "general") { SendJson(ns, 400, new { error = "角色不正確" }, corsOrigin); return; }
                if (!System.Text.RegularExpressions.Regex.IsMatch(pin, "^[0-9]{8,32}$")) { SendJson(ns, 400, new { error = "新 PIN 需為 8 碼以上數字" }, corsOrigin); return; }

                int remainMin;
                if (IsPinLocked(clientIp, out remainMin)) { SendJson(ns, 429, new { error = "密碼錯誤次數過多，請 " + remainMin + " 分鐘後再試" }, corsOrigin); return; }

                lock (_funnelPinLock)
                {
                    var hashes = GetEffectiveFunnelHashes();
                    if (!string.IsNullOrEmpty(_pin) || !string.IsNullOrEmpty(GetEffectiveFunnelPlainPin()) || !hashes.Exists(h => h.Role == "admin"))
                    {
                        SendJson(ns, 409, new { error = "此節點不支援在這裡改 PIN" }, corsOrigin);
                        return;
                    }
                    string owner = MatchFunnelHash(hashes, pin);
                    // 有節點離線時會重送一次，已經換好的節點認得新的管理員 PIN，視為成功
                    if (MatchFunnelHash(hashes, current) != "admin" && !(role == "admin" && owner == "admin"))
                    {
                        RecordPinFailure(clientIp, out remainMin);
                        SendJson(ns, 403, new { error = "目前的管理員 PIN 不正確" }, corsOrigin);
                        return;
                    }
                    ClearPinFailure(clientIp);
                    if (owner != "" && owner != role) { SendJson(ns, 409, new { error = "新 PIN 不能和其他身分相同" }, corsOrigin); return; }

                    byte[] saltBytes = new byte[16];
                    using (var rng = RandomNumberGenerator.Create()) rng.GetBytes(saltBytes);
                    string salt = BitConverter.ToString(saltBytes).Replace("-", "").ToLowerInvariant();

                    string file = FunnelPinPath(LocalPinFile);
                    var local = ReadFunnelHashes(file);
                    local.RemoveAll(h => h.Role == role);
                    local.Add(new FunnelHashEntry { Role = role, Salt = salt, ExpectedHex = ComputeSha256Hex(salt + ":" + pin) });

                    string tmp = file + ".tmp";
                    File.WriteAllLines(tmp, local.ConvertAll(h => h.Role + "=" + h.Salt + ":" + h.ExpectedHex).ToArray());
                    if (File.Exists(file)) File.Replace(tmp, file, null); else File.Move(tmp, file);
                    _cachedFunnelHashKey = null;
                }
                SendJson(ns, 200, new { ok = true, host = Environment.MachineName }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        // ── 統一身分組管理（Synaphis 手機版 + Synaphis Desktop 共用） ──
        private static readonly string[][] RoleFeatureCatalog = new string[][]
        {
            new[] { "or",       "手術清單",       "syn",     "1", "1" },
            new[] { "timeline", "病歷查詢／PACS", "syn",     "1", "1" },
            new[] { "codes",    "代碼查詢",       "syn",     "1", "1" },
            new[] { "consults", "ENT 會診",       "syn",     "0", "1" },
            new[] { "adm",      "入院記錄",       "desktop", "1", "1" },
            new[] { "work",     "值班加班申請",   "desktop", "1", "1" },
            new[] { "cdp",      "作業填寫",       "desktop", "1", "1" },
            new[] { "surgery",  "手術表單與自費", "desktop", "0", "1" },
            new[] { "cert",     "診斷書",         "desktop", "0", "1" },
            new[] { "mo00",     "住院醫師掛名",   "desktop", "0", "1" }
        };

        private static Dictionary<string, object> BuildDefaultRolesConfig()
        {
            var features = new Dictionary<string, object>(StringComparer.Ordinal);
            foreach (var f in RoleFeatureCatalog)
            {
                features[f[0]] = new Dictionary<string, object>
                {
                    { "general", f[3] == "1" },
                    { "ent",     f[4] == "1" }
                };
            }
            return new Dictionary<string, object>
            {
                { "version", 1 },
                { "updatedAt", "" },
                { "autoEntDept", true },
                { "autoEntDivDoctors", true },
                { "adminEmpNos", new List<object>() },
                { "entEmpNos", new List<object>() },
                { "features", features }
            };
        }

        private static List<Dictionary<string, object>> NormalizeEmpWhitelist(object raw)
        {
            var outList = new List<Dictionary<string, object>>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var arr = raw as System.Collections.IEnumerable;
            if (arr == null || raw is string) return outList;
            foreach (object item in arr)
            {
                string emp = "", note = "";
                var dict = item as Dictionary<string, object>;
                if (dict != null)
                {
                    if (dict.ContainsKey("empNo") && dict["empNo"] != null) emp = dict["empNo"].ToString().Trim();
                    if (dict.ContainsKey("note") && dict["note"] != null) note = dict["note"].ToString().Trim();
                }
                else if (item != null)
                {
                    emp = item.ToString().Trim();
                }
                emp = System.Text.RegularExpressions.Regex.Replace(emp, @"\s+", "");
                if (string.IsNullOrEmpty(emp) || emp.Length > 20 || !seen.Add(emp)) continue;
                if (note.Length > 40) note = note.Substring(0, 40);
                outList.Add(new Dictionary<string, object> { { "empNo", emp }, { "note", note } });
            }
            return outList;
        }

        private Dictionary<string, object> GetEffectiveRolesConfig()
        {
            string file = FunnelPinPath(LocalRolesFile);
            lock (_rolesLock)
            {
                try
                {
                    DateTime mtime = File.Exists(file) ? File.GetLastWriteTimeUtc(file) : DateTime.MinValue;
                    if (_cachedRolesConfig != null && mtime == _cachedRolesMtime)
                        return _cachedRolesConfig;

                    var cfg = BuildDefaultRolesConfig();
                    if (File.Exists(file))
                    {
                        var parsed = Json.Deserialize<Dictionary<string, object>>(File.ReadAllText(file, Encoding.UTF8));
                        if (parsed != null)
                        {
                            if (parsed.ContainsKey("updatedAt") && parsed["updatedAt"] != null)
                                cfg["updatedAt"] = parsed["updatedAt"].ToString();
                            if (parsed.ContainsKey("autoEntDept") && parsed["autoEntDept"] != null)
                                cfg["autoEntDept"] = Convert.ToBoolean(parsed["autoEntDept"]);
                            if (parsed.ContainsKey("autoEntDivDoctors") && parsed["autoEntDivDoctors"] != null)
                                cfg["autoEntDivDoctors"] = Convert.ToBoolean(parsed["autoEntDivDoctors"]);
                            if (parsed.ContainsKey("adminEmpNos"))
                                cfg["adminEmpNos"] = NormalizeEmpWhitelist(parsed["adminEmpNos"]);
                            if (parsed.ContainsKey("entEmpNos"))
                                cfg["entEmpNos"] = NormalizeEmpWhitelist(parsed["entEmpNos"]);
                            var pFeat = parsed.ContainsKey("features") ? parsed["features"] as Dictionary<string, object> : null;
                            var defFeat = cfg["features"] as Dictionary<string, object>;
                            if (pFeat != null && defFeat != null)
                            {
                                foreach (var f in RoleFeatureCatalog)
                                {
                                    string key = f[0];
                                    if (!pFeat.ContainsKey(key)) continue;
                                    var row = pFeat[key] as Dictionary<string, object>;
                                    if (row == null) continue;
                                    var target = defFeat[key] as Dictionary<string, object>;
                                    if (row.ContainsKey("general") && row["general"] != null) target["general"] = Convert.ToBoolean(row["general"]);
                                    if (row.ContainsKey("ent") && row["ent"] != null) target["ent"] = Convert.ToBoolean(row["ent"]);
                                }
                            }
                        }
                    }
                    _cachedRolesConfig = cfg;
                    _cachedRolesMtime = mtime;
                    return cfg;
                }
                catch
                {
                    return BuildDefaultRolesConfig();
                }
            }
        }

        private Dictionary<string, bool> GetFeaturesForRole(string role)
        {
            string r = (role ?? "general").Trim().ToLowerInvariant();
            var res = new Dictionary<string, bool>(StringComparer.Ordinal);
            var cfg = GetEffectiveRolesConfig();
            var features = cfg["features"] as Dictionary<string, object>;
            foreach (var f in RoleFeatureCatalog)
            {
                string key = f[0];
                if (r == "admin") { res[key] = true; continue; }
                bool enabled = (r == "ent") ? (f[4] == "1") : (f[3] == "1");
                if (features != null && features.ContainsKey(key))
                {
                    var row = features[key] as Dictionary<string, object>;
                    if (row != null && row.ContainsKey(r) && row[r] != null)
                        enabled = Convert.ToBoolean(row[r]);
                }
                res[key] = enabled;
            }
            res["cluster"] = (r == "admin");
            return res;
        }

        private bool IsFeatureEnabledForRole(string role, string featureKey)
        {
            var map = GetFeaturesForRole(role);
            bool v;
            return map.TryGetValue(featureKey, out v) && v;
        }

        private HashSet<string> GetEntDivEmpSet()
        {
            lock (_rolesLock)
            {
                if (_cachedEntDivEmpNos != null && (DateTime.UtcNow - _cachedEntDivAt).TotalMinutes < 30)
                    return _cachedEntDivEmpNos;
            }
            var set = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            try
            {
                if (!string.IsNullOrEmpty(_orServer))
                {
                    var docsRaw = MidasClient.GetDivDoctors(_orServer, 330);
                    foreach (var d in docsRaw)
                    {
                        if (d != null && d.Length > 0 && !string.IsNullOrWhiteSpace(d[0]))
                            set.Add(d[0].Trim().TrimStart('0'));
                    }
                }
            }
            catch { }
            lock (_rolesLock)
            {
                if (set.Count > 0 || _cachedEntDivEmpNos == null)
                {
                    _cachedEntDivEmpNos = set;
                    _cachedEntDivAt = DateTime.UtcNow;
                }
                return _cachedEntDivEmpNos;
            }
        }

        private static bool WhitelistContains(object rawList, string empNo)
        {
            if (string.IsNullOrWhiteSpace(empNo)) return false;
            string norm = empNo.Trim().TrimStart('0');
            var list = rawList as System.Collections.IEnumerable;
            if (list == null) return false;
            foreach (object it in list)
            {
                var d = it as Dictionary<string, object>;
                if (d == null || !d.ContainsKey("empNo") || d["empNo"] == null) continue;
                string candidate = d["empNo"].ToString().Trim().TrimStart('0');
                if (!string.IsNullOrEmpty(candidate) && string.Equals(candidate, norm, StringComparison.OrdinalIgnoreCase))
                    return true;
            }
            return false;
        }

        private void HandleRoleConfig(NetworkStream ns, string requestRole, string corsOrigin)
        {
            var cfg = GetEffectiveRolesConfig();
            SendJson(ns, 200, new
            {
                ok = true,
                role = string.IsNullOrEmpty(requestRole) ? "general" : requestRole,
                features = GetFeaturesForRole(requestRole),
                updatedAt = cfg.ContainsKey("updatedAt") ? cfg["updatedAt"] : ""
            }, corsOrigin);
        }

        private void HandleRoleResolve(NetworkStream ns, Dictionary<string, string> q, string requestBody, string corsOrigin)
        {
            try
            {
                string empNo = q.ContainsKey("empNo") ? q["empNo"].Trim() : "";
                string dept = q.ContainsKey("dept") ? q["dept"].Trim() : "";
                if (!string.IsNullOrWhiteSpace(requestBody))
                {
                    var body = Json.Deserialize<Dictionary<string, object>>(requestBody);
                    if (body != null)
                    {
                        if (string.IsNullOrEmpty(empNo) && body.ContainsKey("empNo") && body["empNo"] != null) empNo = body["empNo"].ToString().Trim();
                        if (string.IsNullOrEmpty(dept) && body.ContainsKey("dept") && body["dept"] != null) dept = body["dept"].ToString().Trim();
                    }
                }
                var cfg = GetEffectiveRolesConfig();
                string role = "general";
                string reason = "default";
                if (WhitelistContains(cfg["adminEmpNos"], empNo))
                {
                    role = "admin"; reason = "admin-whitelist";
                }
                else if (WhitelistContains(cfg["entEmpNos"], empNo))
                {
                    role = "ent"; reason = "ent-whitelist";
                }
                else if (Convert.ToBoolean(cfg["autoEntDept"]) && !string.IsNullOrEmpty(dept) &&
                         (dept.IndexOf("耳鼻喉", StringComparison.OrdinalIgnoreCase) >= 0 || dept.IndexOf("ENT", StringComparison.OrdinalIgnoreCase) >= 0))
                {
                    role = "ent"; reason = "ent-dept";
                }
                else if (Convert.ToBoolean(cfg["autoEntDivDoctors"]) && !string.IsNullOrWhiteSpace(empNo))
                {
                    string norm = empNo.Trim().TrimStart('0');
                    if (GetEntDivEmpSet().Contains(norm)) { role = "ent"; reason = "ent-div330"; }
                }

                SendJson(ns, 200, new
                {
                    ok = true,
                    role = role,
                    reason = reason,
                    features = GetFeaturesForRole(role),
                    allFeaturesByRole = new Dictionary<string, object>
                    {
                        { "general", GetFeaturesForRole("general") },
                        { "ent",     GetFeaturesForRole("ent") },
                        { "admin",   GetFeaturesForRole("admin") }
                    },
                    updatedAt = cfg.ContainsKey("updatedAt") ? cfg["updatedAt"] : ""
                }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { ok = false, error = ex.Message }, corsOrigin);
            }
        }

        private void HandleAdminRoles(NetworkStream ns, string method, string requestBody, string corsOrigin)
        {
            try
            {
                if (method == "GET")
                {
                    var cfg = GetEffectiveRolesConfig();
                    var catalog = new List<object>();
                    foreach (var f in RoleFeatureCatalog)
                        catalog.Add(new { key = f[0], label = f[1], group = f[2] });
                    SendJson(ns, 200, new
                    {
                        ok = true,
                        host = Environment.MachineName,
                        config = cfg,
                        catalog = catalog
                    }, corsOrigin);
                    return;
                }
                if (method != "POST")
                {
                    SendJson(ns, 405, new { error = "Method Not Allowed" }, corsOrigin);
                    return;
                }

                var body = Json.Deserialize<Dictionary<string, object>>(string.IsNullOrWhiteSpace(requestBody) ? "{}" : requestBody);
                if (body == null) { SendJson(ns, 400, new { error = "無效的設定格式" }, corsOrigin); return; }

                var next = BuildDefaultRolesConfig();
                next["updatedAt"] = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);
                if (body.ContainsKey("autoEntDept") && body["autoEntDept"] != null)
                    next["autoEntDept"] = Convert.ToBoolean(body["autoEntDept"]);
                if (body.ContainsKey("autoEntDivDoctors") && body["autoEntDivDoctors"] != null)
                    next["autoEntDivDoctors"] = Convert.ToBoolean(body["autoEntDivDoctors"]);
                if (body.ContainsKey("adminEmpNos"))
                    next["adminEmpNos"] = NormalizeEmpWhitelist(body["adminEmpNos"]);
                if (body.ContainsKey("entEmpNos"))
                    next["entEmpNos"] = NormalizeEmpWhitelist(body["entEmpNos"]);
                var inFeat = body.ContainsKey("features") ? body["features"] as Dictionary<string, object> : null;
                var outFeat = next["features"] as Dictionary<string, object>;
                if (inFeat != null && outFeat != null)
                {
                    foreach (var f in RoleFeatureCatalog)
                    {
                        string key = f[0];
                        if (!inFeat.ContainsKey(key)) continue;
                        var row = inFeat[key] as Dictionary<string, object>;
                        if (row == null) continue;
                        var target = outFeat[key] as Dictionary<string, object>;
                        if (row.ContainsKey("general") && row["general"] != null) target["general"] = Convert.ToBoolean(row["general"]);
                        if (row.ContainsKey("ent") && row["ent"] != null) target["ent"] = Convert.ToBoolean(row["ent"]);
                    }
                }

                lock (_rolesLock)
                {
                    string file = FunnelPinPath(LocalRolesFile);
                    string tmp = file + ".tmp";
                    File.WriteAllText(tmp, Json.Serialize(next), new UTF8Encoding(false));
                    if (File.Exists(file)) File.Replace(tmp, file, null); else File.Move(tmp, file);
                    _cachedRolesConfig = next;
                    _cachedRolesMtime = File.GetLastWriteTimeUtc(file);
                }
                SendJson(ns, 200, new { ok = true, host = Environment.MachineName, config = next }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { ok = false, error = ex.Message }, corsOrigin);
            }
        }

        private void HandleHisCodes(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                string kw = q.ContainsKey("q") ? q["q"].Trim() : "";
                string flt = q.ContainsKey("filter") ? q["filter"].Trim() : "all";
                int limit = 60;
                if (q.ContainsKey("limit")) int.TryParse(q["limit"].Trim(), out limit);
                bool refresh = q.ContainsKey("refresh") && (q["refresh"] == "1" || q["refresh"].Equals("true", StringComparison.OrdinalIgnoreCase));

                var sw = System.Diagnostics.Stopwatch.StartNew();
                var res = MoClient.SearchHisCodes(kw, flt, limit, refresh);
                sw.Stop();
                res["elapsedMs"] = sw.ElapsedMilliseconds;
                SendJson(ns, 200, res, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private void HandleHisCodeDetail(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                string code = q.ContainsKey("code") ? q["code"].Trim() : "";
                if (string.IsNullOrEmpty(code))
                {
                    SendJson(ns, 400, new { ok = false, error = "缺少 code 參數" }, corsOrigin);
                    return;
                }
                var sw = System.Diagnostics.Stopwatch.StartNew();
                var detail = MoClient.QueryHisCodeDetail(code);
                sw.Stop();
                if (detail == null)
                {
                    SendJson(ns, 404, new { ok = false, error = "查無此代碼之詳細資訊" }, corsOrigin);
                    return;
                }
                SendJson(ns, 200, new { ok = true, detail = detail, elapsedMs = sw.ElapsedMilliseconds }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { ok = false, error = ex.Message }, corsOrigin);
            }
        }

        private void HandleConsults(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                int div = 330;
                int days = 3;
                int vs = 0;
                string status = q.ContainsKey("status") ? q["status"].Trim() : "all";
                if (q.ContainsKey("div")) int.TryParse(q["div"].Trim(), out div);
                if (q.ContainsKey("days")) int.TryParse(q["days"].Trim(), out days);
                if (q.ContainsKey("vs")) int.TryParse(q["vs"].Trim(), out vs);
                bool onlyOnCall = q.ContainsKey("onlyOnCall") && (q["onlyOnCall"] == "1" || q["onlyOnCall"].Equals("true", StringComparison.OrdinalIgnoreCase));

                var sw = System.Diagnostics.Stopwatch.StartNew();
                var res = MoClient.QueryConsults(div, days, status, vs, onlyOnCall);

                // 開單醫師員編轉姓名（查無時留空，由前端顯示員編）
                var items = (List<Dictionary<string, object>>)res["items"];
                var fromIds = new HashSet<string>();
                foreach (var it in items)
                {
                    string id = Convert.ToString(it["fromDrCode"], CultureInfo.InvariantCulture);
                    if (id != "0") fromIds.Add(id);
                }
                var fromNames = ResolveEmployeeNames(fromIds);
                foreach (var it in items)
                {
                    string existing = it.ContainsKey("fromDrName") ? Convert.ToString(it["fromDrName"], CultureInfo.InvariantCulture) : "";
                    if (!string.IsNullOrEmpty(existing)) continue;
                    string nm;
                    fromNames.TryGetValue(Convert.ToString(it["fromDrCode"], CultureInfo.InvariantCulture), out nm);
                    it["fromDrName"] = nm ?? "";
                }
                sw.Stop();
                res["elapsedMs"] = sw.ElapsedMilliseconds;
                SendJson(ns, 200, res, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private void HandleWards(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                if (_doctorNameMap == null || _divisionNameMap == null)
                {
                    try { GetOrBuildMetaJson(); } catch { }
                }
                var sw = System.Diagnostics.Stopwatch.StartNew();
                var res = MoClient.QueryWardsSummary(_doctorNameMap, _divisionNameMap);
                sw.Stop();
                res["elapsedMs"] = sw.ElapsedMilliseconds;
                SendJson(ns, 200, res, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private void HandleWardBeds(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                string ward = q.ContainsKey("ward") ? q["ward"].Trim() : "";
                string floor = q.ContainsKey("floor") ? q["floor"].Trim() : "";
                string div = q.ContainsKey("div") ? q["div"].Trim() : "";
                string dr = q.ContainsKey("dr") ? q["dr"].Trim() : "";
                string search = q.ContainsKey("q") ? q["q"].Trim() : "";
                bool includeEmpty = q.ContainsKey("includeEmpty") && (q["includeEmpty"] == "1" || q["includeEmpty"].Equals("true", StringComparison.OrdinalIgnoreCase));

                if (string.IsNullOrEmpty(ward) && string.IsNullOrEmpty(floor) && string.IsNullOrEmpty(div) && string.IsNullOrEmpty(dr) && string.IsNullOrEmpty(search))
                {
                    SendJson(ns, 400, new { error = "請選擇查詢條件" }, corsOrigin);
                    return;
                }

                if (_doctorNameMap == null || _divisionNameMap == null)
                {
                    try { GetOrBuildMetaJson(); } catch { }
                }

                var sw = System.Diagnostics.Stopwatch.StartNew();
                var beds = MoClient.QueryWardBeds(ward, floor, div, dr, search, includeEmpty, _doctorNameMap, _divisionNameMap, _moServer);
                sw.Stop();

                SendJson(ns, 200, new
                {
                    ward = ward,
                    floor = floor,
                    div = div,
                    dr = dr,
                    query = search,
                    count = beds.Count,
                    elapsedMs = sw.ElapsedMilliseconds,
                    beds = beds
                }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private void HandleQuery(NetworkStream ns, Dictionary<string, string> q, string corsOrigin)
        {
            try
            {
                string mode = q.ContainsKey("mode") ? q["mode"].Trim().ToLowerInvariant() : "div";
                string val = q.ContainsKey("q") ? q["q"].Trim() : "";
                string d1Str = q.ContainsKey("d1") ? q["d1"].Trim() : "";
                string d2Str = q.ContainsKey("d2") ? q["d2"].Trim() : "";

                if (string.IsNullOrEmpty(val))
                {
                    SendJson(ns, 400, new { error = "請輸入查詢條件" }, corsOrigin);
                    return;
                }

                DateTime d1 = string.IsNullOrEmpty(d1Str) && mode == "chart"
                    ? DateTime.Today.AddDays(-45)
                    : ParseDate(d1Str, DateTime.Today);
                DateTime d2 = string.IsNullOrEmpty(d2Str) && mode == "chart"
                    ? DateTime.Today.AddDays(15)
                    : ParseDate(d2Str, d1);
                if (d2 < d1) { var tmp = d1; d1 = d2; d2 = tmp; }

                string d1Fmt = d1.ToString("yyyy/MM/dd", CultureInfo.InvariantCulture);
                string d2Fmt = d2.ToString("yyyy/MM/dd", CultureInfo.InvariantCulture);

                var sw = System.Diagnostics.Stopwatch.StartNew();
                MidasTable tbl;

                if (mode == "div")
                {
                    tbl = MidasClient.QueryOrDivOpr(_orServer, val, d1Fmt, d2Fmt);
                }
                else if (mode == "dr")
                {
                    short drCode;
                    if (!short.TryParse(val, out drCode))
                    {
                        SendJson(ns, 400, new { error = "醫師代碼必須為數字：" + val }, corsOrigin);
                        return;
                    }
                    tbl = MidasClient.QueryByDoctor(_orServer, drCode, d1, d2);
                }
                else if (mode == "chart")
                {
                    int chartNo;
                    if (!int.TryParse(val, out chartNo))
                    {
                        SendJson(ns, 400, new { error = "病歷號必須為數字：" + val }, corsOrigin);
                        return;
                    }
                    tbl = MidasClient.QueryByChart(_orServer, chartNo, d1, d2);
                }
                else if (mode == "room")
                {
                    tbl = MidasClient.QueryByRoom(_orServer, val, d1, d2);
                }
                else
                {
                    SendJson(ns, 400, new { error = "不支援的查詢模式：" + mode }, corsOrigin);
                    return;
                }

                sw.Stop();

                // Enrich div/dr results with surgical milestone times (wait/stt/atn/atd/mnd/tmo/rip/sew/stp/quit) from dspOroprreg
                var regByOrdNo = new Dictionary<string, Dictionary<string, string>>();
                if (mode == "div" || mode == "dr")
                {
                    var roomDates = new HashSet<string>();
                    foreach (var r in tbl.Rows)
                    {
                        if (GetField(r, "tc1") == "9") continue;
                        string rm = GetField(r, "opr_room").Trim();
                        string dt = GetField(r, "opr_dat").Trim();
                        if (!string.IsNullOrEmpty(rm) && !string.IsNullOrEmpty(dt))
                            roomDates.Add(rm + "|" + dt);
                    }
                    if (roomDates.Count > 0 && roomDates.Count <= 15)
                    {
                        foreach (var key in roomDates)
                        {
                            var parts = key.Split('|');
                            var map = GetCachedRoomReg(parts[0], parts[1]);
                            foreach (var kv in map) regByOrdNo[kv.Key] = kv.Value;
                        }
                    }
                }

                // Enrich with orexec2 (anesthesia start + OR team) and orexec (shift / api_hm / opr_dr1..3)
                var exec2ByOrdNo = GetOrExec2Info(tbl.Rows);
                var shiftInfoByOrdNo = GetOrderShiftMap(tbl.Rows);

                // Resolve all staff emp_nos to names in one cached batch lookup
                var staffIdsToResolve = new HashSet<string>();
                foreach (var kv in exec2ByOrdNo)
                {
                    foreach (var roleList in kv.Value.Roles.Values)
                        foreach (var emp in roleList) staffIdsToResolve.Add(emp);
                }
                foreach (var kv in shiftInfoByOrdNo)
                {
                    for (int idx = 2; idx <= 4; idx++)
                        if (kv.Value.Length > idx && !string.IsNullOrEmpty(kv.Value[idx]) && kv.Value[idx] != "0")
                            staffIdsToResolve.Add(kv.Value[idx]);
                }
                var empNames = ResolveEmployeeNames(staffIdsToResolve);
                var ages = ResolvePatientAges(tbl.Rows);

                var rows = new List<object>();
                foreach (var r in tbl.Rows)
                {
                    string ordNo = GetField(r, "ord_no");
                    Dictionary<string, string> reg = null;
                    if (!string.IsNullOrEmpty(ordNo)) regByOrdNo.TryGetValue(ordNo, out reg);
                    string[] shiftInfo = null;
                    if (!string.IsNullOrEmpty(ordNo)) shiftInfoByOrdNo.TryGetValue(ordNo, out shiftInfo);
                    OrExec2Record exec2 = null;
                    if (!string.IsNullOrEmpty(ordNo)) exec2ByOrdNo.TryGetValue(ordNo, out exec2);
                    Func<string, string> getTimeField = (k) =>
                    {
                        string v = GetField(r, k);
                        if ((string.IsNullOrEmpty(v) || v == "0") && reg != null) v = GetField(reg, k);
                        return FormatHm(v);
                    };

                    string rm = GetField(r, "room");
                    string bed = GetField(r, "bed");
                    string ward = string.IsNullOrEmpty(bed) ? rm : (rm + "-" + bed);
                    string oprShift = GetField(r, "opr_shift");
                    if (string.IsNullOrEmpty(oprShift) && reg != null) oprShift = GetField(reg, "opr_shift");
                    if (string.IsNullOrEmpty(oprShift) && shiftInfo != null) oprShift = shiftInfo[0];
                    string apiHm = getTimeField("api_hm");
                    if (string.IsNullOrEmpty(apiHm) && shiftInfo != null && !string.IsNullOrEmpty(shiftInfo[1]))
                        apiHm = FormatHm(shiftInfo[1]);
                    string waitHm = getTimeField("wait_hm");
                    string stt = getTimeField("stt_hm");
                    string atnHm = getTimeField("atn_hm");
                    if (string.IsNullOrEmpty(atnHm) && exec2 != null && !string.IsNullOrEmpty(exec2.AneStartHm))
                        atnHm = exec2.AneStartHm;
                    string atdHm = getTimeField("atd_hm");
                    if (string.IsNullOrEmpty(atdHm) && exec2 != null && !string.IsNullOrEmpty(exec2.AneDoneHm))
                        atdHm = exec2.AneDoneHm;
                    string mndHm = getTimeField("mnd_hm");
                    string tmoHm = getTimeField("tmo_hm");
                    string ripHm = getTimeField("rip_hm");
                    string sewHm = getTimeField("sew_hm");
                    string stp = getTimeField("stp_hm");
                    string quitHm = getTimeField("quit_hm");
                    string timeRange = (!string.IsNullOrEmpty(stt) && !string.IsNullOrEmpty(stp)) ? (stt + "~" + stp) : (!string.IsNullOrEmpty(stt) ? (stt + "~") : "");
                    string sexRaw = GetField(r, "sex");
                    string sex = (sexRaw == "1") ? "男" : (sexRaw == "2" ? "女" : sexRaw);
                    string oprDr = GetField(r, "opr_dr");
                    if (string.IsNullOrEmpty(oprDr) && reg != null) oprDr = GetField(reg, "opr_dr");
                    string aneCode = GetField(r, "ane_typ").Trim();
                    if (string.IsNullOrEmpty(aneCode) && reg != null) aneCode = GetField(reg, "ane_typ").Trim();
                    if (string.IsNullOrEmpty(aneCode) && shiftInfo != null && shiftInfo.Length > 5) aneCode = shiftInfo[5];
                    string aneTyp = FormatAnesthesia(aneCode);

                    Func<string, bool, string> joinRole = (roleKey, withCode) =>
                    {
                        if (exec2 == null) return "";
                        List<string> emps;
                        if (!exec2.Roles.TryGetValue(roleKey, out emps) || emps.Count == 0) return "";
                        var names = new List<string>();
                        foreach (var eId in emps)
                        {
                            string nm;
                            bool hasNm = empNames.TryGetValue(eId, out nm) && !string.IsNullOrEmpty(nm);
                            string disp = hasNm ? (withCode ? (nm + " " + eId) : nm) : eId;
                            if (!names.Contains(disp)) names.Add(disp);
                        }
                        return string.Join("、", names.ToArray());
                    };
                    var assistDrNames = new List<string>();
                    if (shiftInfo != null)
                    {
                        for (int idx = 2; idx <= 4; idx++)
                        {
                            string eId = shiftInfo.Length > idx ? shiftInfo[idx] : "";
                            if (string.IsNullOrEmpty(eId) || eId == "0") continue;
                            string nm;
                            bool hasNm = empNames.TryGetValue(eId, out nm) && !string.IsNullOrEmpty(nm);
                            string disp = hasNm ? (nm + " " + eId) : eId;
                            if (!assistDrNames.Contains(disp)) assistDrNames.Add(disp);
                        }
                    }
                    string techStr = joinRole("T", true);
                    if (string.IsNullOrEmpty(techStr)) techStr = joinRole("H", true);
                    string assistDrStr = string.Join("、", assistDrNames.ToArray());
                    var teamObj = new
                    {
                        aneDr       = joinRole("Q", true),
                        aneNurse    = joinRole("R", false),
                        circNurse   = joinRole("P", false),
                        scrubNurse  = joinRole("F", false),
                        tech        = techStr,
                        assistantDr = assistDrStr,
                        assistant   = !string.IsNullOrEmpty(techStr) ? techStr : assistDrStr,
                        porNurse    = joinRole("r", false)
                    };

                    int chartNum;
                    string age = null;
                    if (int.TryParse(GetField(r, "chart").Trim(), out chartNum)) ages.TryGetValue(chartNum, out age);

                    rows.Add(new
                    {
                        opr_dat   = GetField(r, "opr_dat"),
                        opr_room  = GetField(r, "opr_room"),
                        opr_shift = oprShift,
                        opr_seq   = GetField(r, "opr_seq"),
                        api_hm    = apiHm,
                        time      = timeRange,
                        wait_hm   = waitHm,
                        stt_hm    = stt,
                        atn_hm    = atnHm,
                        atd_hm    = atdHm,
                        mnd_hm    = mndHm,
                        tmo_hm    = tmoHm,
                        rip_hm    = ripHm,
                        sew_hm    = sewHm,
                        stp_hm    = stp,
                        quit_hm   = quitHm,
                        chart     = GetField(r, "chart"),
                        nam       = GetField(r, "nam"),
                        sex       = sex,
                        age       = age ?? "",
                        ward      = ward,
                        opr_dr    = oprDr,
                        emp_nam   = GetField(r, "emp_nam"),
                        ane_code  = aneCode,
                        ane_typ   = aneTyp,
                        team      = teamObj,
                        pri_typ   = FormatPriority(GetField(r, "pri_typ")),
                        pri_code  = GetField(r, "pri_typ"),
                        status    = FormatStatus(GetField(r, "tc1")),
                        tc1       = GetField(r, "tc1"),
                        sub       = GetField(r, "sub"),
                        obj       = GetField(r, "obj"),
                        cmt       = GetField(r, "cmt"),
                        consent   = GetField(r, "consent"),
                        ord_no    = ordNo,
                        ord_dat   = GetField(r, "ord_dat")
                    });
                }

                SendJson(ns, 200, new
                {
                    server = OrServerName,
                    mode = mode,
                    query = val,
                    d1 = d1Fmt,
                    d2 = d2Fmt,
                    elapsedMs = sw.ElapsedMilliseconds,
                    count = rows.Count,
                    rows = rows
                }, corsOrigin);
            }
            catch (Exception ex)
            {
                SendJson(ns, 500, new { error = ex.Message }, corsOrigin);
            }
        }

        private List<Dictionary<string, object>> GetOrSurgeriesForChart(int chart, string divStr, string admitDate = "")
        {
            var result = new List<Dictionary<string, object>>();
            if (chart == 0 || string.IsNullOrEmpty(_orServer)) return result;
            string chartKey = chart.ToString();

            // Filter surgeries to current admission (>= admitDate - 1 day) when admitDate is known
            string minOpDate = "";
            if (!string.IsNullOrWhiteSpace(admitDate))
            {
                DateTime admDt;
                if (DateTime.TryParseExact(admitDate.Trim(), "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out admDt))
                    minOpDate = admDt.AddDays(-1).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            }

            try
            {
                // 1. Check 5-min cached division OR list (Today-30 .. Today+30) — fast single call for all ENT patients
                if (!string.IsNullOrWhiteSpace(divStr))
                {
                    Dictionary<string, List<Dictionary<string, object>>> byChart = null;
                    lock (_orCacheLock)
                    {
                        KeyValuePair<DateTime, Dictionary<string, List<Dictionary<string, object>>>> cached;
                        if (_orDivCache.TryGetValue(divStr, out cached) && (DateTime.Now - cached.Key).TotalMinutes < 5)
                            byChart = cached.Value;
                    }
                    if (byChart == null)
                    {
                        byChart = new Dictionary<string, List<Dictionary<string, object>>>();
                        try
                        {
                            string d1 = DateTime.Today.AddDays(-30).ToString("yyyy/MM/dd", CultureInfo.InvariantCulture);
                            string d2 = DateTime.Today.AddDays(30).ToString("yyyy/MM/dd", CultureInfo.InvariantCulture);
                            var tbl = MidasClient.QueryOrDivOpr(_orServer, divStr, d1, d2);
                            foreach (var r in tbl.Rows)
                            {
                                if (GetField(r, "tc1") == "9") continue; // skip cancelled
                                string ch = GetField(r, "chart").Trim();
                                if (string.IsNullOrEmpty(ch)) continue;
                                var entry = BuildOrSurgeryItem(r);
                                List<Dictionary<string, object>> list;
                                if (!byChart.TryGetValue(ch, out list))
                                {
                                    list = new List<Dictionary<string, object>>();
                                    byChart[ch] = list;
                                }
                                list.Add(entry);
                            }
                            foreach (var kv in byChart)
                                kv.Value.Sort((a, b) => string.Compare((b["opDate"] ?? "").ToString(), (a["opDate"] ?? "").ToString(), StringComparison.Ordinal));
                        }
                        catch { }
                        lock (_orCacheLock)
                        {
                            _orDivCache[divStr] = new KeyValuePair<DateTime, Dictionary<string, List<Dictionary<string, object>>>>(DateTime.Now, byChart);
                        }
                    }
                    List<Dictionary<string, object>> found;
                    if (byChart.TryGetValue(chartKey, out found) && found.Count > 0)
                    {
                        foreach (var item in found)
                        {
                            string dt = (item["opDate"] ?? "").ToString();
                            if (!string.IsNullOrEmpty(minOpDate) && !string.IsNullOrEmpty(dt) && string.Compare(dt, minOpDate, StringComparison.Ordinal) < 0)
                                continue;
                            result.Add(item);
                        }
                        return result;
                    }
                }

                // 2. Fallback: per-chart OR query (Today-60 .. Today+30), cached 5 min
                lock (_orCacheLock)
                {
                    KeyValuePair<DateTime, List<Dictionary<string, object>>> cachedChart;
                    if (_orChartCache.TryGetValue(chart, out cachedChart) && (DateTime.Now - cachedChart.Key).TotalMinutes < 5)
                    {
                        foreach (var item in cachedChart.Value)
                        {
                            string dt = (item["opDate"] ?? "").ToString();
                            if (!string.IsNullOrEmpty(minOpDate) && !string.IsNullOrEmpty(dt) && string.Compare(dt, minOpDate, StringComparison.Ordinal) < 0)
                                continue;
                            result.Add(item);
                        }
                        return result;
                    }
                }

                var chartList = new List<Dictionary<string, object>>();
                try
                {
                    var tbl = MidasClient.QueryByChart(_orServer, chart, DateTime.Today.AddDays(-45), DateTime.Today.AddDays(13));
                    foreach (var r in tbl.Rows)
                    {
                        if (GetField(r, "tc1") == "9") continue;
                        chartList.Add(BuildOrSurgeryItem(r));
                    }
                    chartList.Sort((a, b) => string.Compare((b["opDate"] ?? "").ToString(), (a["opDate"] ?? "").ToString(), StringComparison.Ordinal));
                }
                catch { }

                lock (_orCacheLock)
                {
                    _orChartCache[chart] = new KeyValuePair<DateTime, List<Dictionary<string, object>>>(DateTime.Now, new List<Dictionary<string, object>>(chartList));
                }
                foreach (var item in chartList)
                {
                    string dt = (item["opDate"] ?? "").ToString();
                    if (!string.IsNullOrEmpty(minOpDate) && !string.IsNullOrEmpty(dt) && string.Compare(dt, minOpDate, StringComparison.Ordinal) < 0)
                        continue;
                    result.Add(item);
                }
                return result;
            }
            catch
            {
                return result;
            }
        }

        private static Dictionary<string, object> BuildOrSurgeryItem(Dictionary<string, string> r)
        {
            string oprDat = GetField(r, "opr_dat").Trim().Replace('/', '-');
            string obj = GetField(r, "obj").Trim();
            string sub = GetField(r, "sub").Trim();
            string stt = FormatHm(GetField(r, "stt_hm"));
            string stp = FormatHm(GetField(r, "stp_hm"));
            string timeRange = (!string.IsNullOrEmpty(stt) && !string.IsNullOrEmpty(stp)) ? (stt + "~" + stp) : (!string.IsNullOrEmpty(stt) ? (stt + "~") : "");
            return new Dictionary<string, object>
            {
                { "opDate", oprDat },
                { "opProcedure", !string.IsNullOrEmpty(obj) ? obj : sub },
                { "preOpDx", sub },
                { "surgeon", GetField(r, "emp_nam").Trim() },
                { "status", FormatStatus(GetField(r, "tc1")) },
                { "time", timeRange },
                { "room", GetField(r, "opr_room").Trim() },
                { "remark", GetField(r, "cmt").Trim() }
            };
        }

        private HashSet<string> GetResignedDoctorSet()
        {
            if (_resignedDoctors != null && (DateTime.Now - _resignedCachedAt).TotalMinutes < 30)
                return _resignedDoctors;
            var set = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            try
            {
                string osSrv = MoClient.FindWorkingOsServer("");
                if (!string.IsNullOrEmpty(osSrv))
                {
                    var tbl = MoClient.GetTableWithSql(
                        osSrv,
                        MoClient.OSQRY_CLSID,
                        "dspSelect",
                        "select emp_no from psepbdat where typ = 'D' and quit_dat < today",
                        7);
                    foreach (var r in tbl.Rows)
                    {
                        string emp = GetField(r, "emp_no").Trim();
                        if (!string.IsNullOrEmpty(emp)) set.Add(emp);
                    }
                    _resignedDoctors = set;
                    _resignedCachedAt = DateTime.Now;
                }
            }
            catch { }
            return set;
        }

        private class OrExec2Record
        {
            public string AneStartHm = "";
            public string AneDoneHm = "";
            public Dictionary<string, List<string>> Roles = new Dictionary<string, List<string>>();
        }

        private static string ExtractExec2Hm(string eff)
        {
            if (string.IsNullOrEmpty(eff) || eff.StartsWith("1899")) return "";
            int tIdx = eff.IndexOf('T');
            if (tIdx >= 0 && eff.Length >= tIdx + 6)
            {
                string hm = eff.Substring(tIdx + 1, 5);
                if (hm.Length == 5 && hm[2] == ':') return hm;
            }
            return "";
        }

        private static Dictionary<string, OrExec2Record> GetOrExec2Info(List<Dictionary<string, string>> rows)
        {
            var map = new Dictionary<string, OrExec2Record>();
            if (rows == null || rows.Count == 0) return map;
            var ordIds = new List<string>();
            var seen = new HashSet<string>();
            foreach (var r in rows)
            {
                if (GetField(r, "tc1") == "9") continue;
                string ordNo = GetField(r, "ord_no").Trim();
                long tmp;
                if (!string.IsNullOrEmpty(ordNo) && long.TryParse(ordNo, out tmp) && seen.Add(ordNo))
                    ordIds.Add(ordNo);
            }
            if (ordIds.Count == 0) return map;
            try
            {
                string osSrv = MoClient.FindWorkingOsServer("");
                if (string.IsNullOrEmpty(osSrv)) return map;
                const int batchSize = 80;
                for (int i = 0; i < ordIds.Count; i += batchSize)
                {
                    int take = Math.Min(batchSize, ordIds.Count - i);
                    string inClause = string.Join(",", ordIds.GetRange(i, take).ToArray());
                    var tbl = MoClient.GetTableWithSql(
                        osSrv,
                        MoClient.OSQRY_CLSID,
                        "dspSelect",
                        "select ord_no, typ, eff_tim, emp_no from orexec2 where ord_no in (" + inClause + ") and typ in ('S','C','Q','R','P','F','T','H','r') and tsc <> 'D' order by rec_no",
                        7);
                    foreach (var r in tbl.Rows)
                    {
                        string ordNo = GetField(r, "ord_no").Trim();
                        string typ = GetField(r, "typ").Trim();
                        if (string.IsNullOrEmpty(ordNo) || string.IsNullOrEmpty(typ)) continue;
                        OrExec2Record rec;
                        if (!map.TryGetValue(ordNo, out rec))
                        {
                            rec = new OrExec2Record();
                            map[ordNo] = rec;
                        }
                        if (typ == "S")
                        {
                            if (string.IsNullOrEmpty(rec.AneStartHm))
                                rec.AneStartHm = ExtractExec2Hm(GetField(r, "eff_tim").Trim());
                        }
                        else if (typ == "C")
                        {
                            if (string.IsNullOrEmpty(rec.AneDoneHm))
                                rec.AneDoneHm = ExtractExec2Hm(GetField(r, "eff_tim").Trim());
                        }
                        else
                        {
                            string empNo = GetField(r, "emp_no").Trim();
                            long empTmp;
                            if (!string.IsNullOrEmpty(empNo) && empNo != "0" && long.TryParse(empNo, out empTmp))
                            {
                                List<string> list;
                                if (!rec.Roles.TryGetValue(typ, out list))
                                {
                                    list = new List<string>();
                                    rec.Roles[typ] = list;
                                }
                                if (!list.Contains(empNo)) list.Add(empNo);
                            }
                        }
                    }
                }
            }
            catch { }
            return map;
        }

        /// <summary>批次查病人足歲（mrpbd1，生日依病歷號快取）；查詢失敗時略過，不影響手術清單。</summary>
        private Dictionary<int, string> ResolvePatientAges(List<Dictionary<string, string>> rows)
        {
            var result = new Dictionary<int, string>();
            var charts = new HashSet<int>();
            foreach (var r in rows)
            {
                int c;
                if (int.TryParse(GetField(r, "chart").Trim(), out c) && c > 0) charts.Add(c);
            }

            var missing = new List<int>();
            lock (_metaLock)
            {
                foreach (var c in charts)
                    if (!_birthCache.ContainsKey(c)) missing.Add(c);
            }
            if (missing.Count > 0)
            {
                try
                {
                    string osSrv = MoClient.FindWorkingOsServer("");
                    const int batchSize = 100;
                    for (int i = 0; !string.IsNullOrEmpty(osSrv) && i < missing.Count; i += batchSize)
                    {
                        int take = Math.Min(batchSize, missing.Count - i);
                        var tbl = MoClient.GetTableWithSql(
                            osSrv,
                            MoClient.OSQRY_CLSID,
                            "dspSelect",
                            "select chart, born_yy, born_mmdd from mrpbd1 where chart in (" + string.Join(",", missing.GetRange(i, take)) + ")",
                            7);
                        lock (_metaLock)
                        {
                            foreach (var c in missing.GetRange(i, take)) _birthCache[c] = new string[] { "", "" };
                            foreach (var r in tbl.Rows)
                            {
                                int c;
                                if (int.TryParse(GetField(r, "chart").Trim(), out c))
                                    _birthCache[c] = new string[] { GetField(r, "born_yy"), GetField(r, "born_mmdd") };
                            }
                        }
                    }
                }
                catch { }
            }
            lock (_metaLock)
            {
                foreach (var c in charts)
                {
                    string[] b;
                    if (_birthCache.TryGetValue(c, out b)) result[c] = MoClient.FormatAgeFromRoc(b[0], b[1]);
                }
            }
            return result;
        }

        private Dictionary<string, string> ResolveEmployeeNames(HashSet<string> empNos)
        {
            var result = new Dictionary<string, string>();
            if (empNos == null || empNos.Count == 0) return result;
            var missing = new List<string>();
            lock (_metaLock)
            {
                foreach (var id in empNos)
                {
                    string cached;
                    if (_empNameCache.TryGetValue(id, out cached))
                        result[id] = cached;
                    else
                        missing.Add(id);
                }
            }
            if (missing.Count > 0)
            {
                try
                {
                    string osSrv = MoClient.FindWorkingOsServer("");
                    if (!string.IsNullOrEmpty(osSrv))
                    {
                        const int batchSize = 100;
                        for (int i = 0; i < missing.Count; i += batchSize)
                        {
                            int take = Math.Min(batchSize, missing.Count - i);
                            string inClause = string.Join(",", missing.GetRange(i, take).ToArray());
                            var tbl = MoClient.GetTableWithSql(
                                osSrv,
                                MoClient.OSQRY_CLSID,
                                "dspSelect",
                                "select emp_no, emp_nam from psepbdat where emp_no in (" + inClause + ")",
                                7);
                            lock (_metaLock)
                            {
                                foreach (var r in tbl.Rows)
                                {
                                    string eId = GetField(r, "emp_no").Trim();
                                    string eNm = GetField(r, "emp_nam").Trim();
                                    if (!string.IsNullOrEmpty(eId) && !string.IsNullOrEmpty(eNm))
                                    {
                                        _empNameCache[eId] = eNm;
                                        result[eId] = eNm;
                                    }
                                }
                            }
                        }
                    }
                }
                catch { }
            }
            return result;
        }

        private static Dictionary<string, string[]> GetOrderShiftMap(List<Dictionary<string, string>> rows)
        {
            var map = new Dictionary<string, string[]>();
            if (rows == null || rows.Count == 0) return map;
            var ordIds = new List<string>();
            var seen = new HashSet<string>();
            foreach (var r in rows)
            {
                string ordNo = GetField(r, "ord_no").Trim();
                long tmp;
                if (!string.IsNullOrEmpty(ordNo) && long.TryParse(ordNo, out tmp) && seen.Add(ordNo))
                    ordIds.Add(ordNo);
            }
            if (ordIds.Count == 0) return map;
            try
            {
                string osSrv = MoClient.FindWorkingOsServer("");
                if (string.IsNullOrEmpty(osSrv)) return map;
                const int batchSize = 80;
                for (int i = 0; i < ordIds.Count; i += batchSize)
                {
                    int take = Math.Min(batchSize, ordIds.Count - i);
                    string inClause = string.Join(",", ordIds.GetRange(i, take).ToArray());
                    var tbl = MoClient.GetTableWithSql(
                        osSrv,
                        MoClient.OSQRY_CLSID,
                        "dspSelect",
                        "select ord_no, opr_shift, api_hm, opr_dr1, opr_dr2, opr_dr3, ane_typ from orexec where ord_no in (" + inClause + ")",
                        7);
                    foreach (var r in tbl.Rows)
                    {
                        string ordNo = GetField(r, "ord_no").Trim();
                        if (!string.IsNullOrEmpty(ordNo))
                            map[ordNo] = new[] {
                                GetField(r, "opr_shift").Trim(),
                                GetField(r, "api_hm").Trim(),
                                GetField(r, "opr_dr1").Trim(),
                                GetField(r, "opr_dr2").Trim(),
                                GetField(r, "opr_dr3").Trim(),
                                GetField(r, "ane_typ").Trim()
                            };
                    }
                }
            }
            catch { }
            return map;
        }

        private Dictionary<string, Dictionary<string, string>> GetCachedRoomReg(string roomNo, string oprDatStr)
        {
            string cacheKey = roomNo + "|" + oprDatStr;
            lock (_orCacheLock)
            {
                KeyValuePair<DateTime, Dictionary<string, Dictionary<string, string>>> cached;
                if (_orRoomRegCache.TryGetValue(cacheKey, out cached) && (DateTime.Now - cached.Key).TotalSeconds < 10)
                    return cached.Value;
            }
            var map = new Dictionary<string, Dictionary<string, string>>();
            try
            {
                DateTime dt = ParseDate(oprDatStr, DateTime.Today);
                var tbl = MidasClient.QueryByRoom(_orServer, roomNo, dt, dt);
                foreach (var r in tbl.Rows)
                {
                    string ordNo = GetField(r, "ord_no");
                    if (!string.IsNullOrEmpty(ordNo)) map[ordNo] = r;
                }
            }
            catch { }
            lock (_orCacheLock)
            {
                _orRoomRegCache[cacheKey] = new KeyValuePair<DateTime, Dictionary<string, Dictionary<string, string>>>(DateTime.Now, map);
            }
            return map;
        }

        private static string GetField(Dictionary<string, string> r, string key)
        {
            string v;
            return r.TryGetValue(key, out v) && v != null ? v : "";
        }

        private static DateTime ParseDate(string s, DateTime fallback)
        {
            if (string.IsNullOrWhiteSpace(s)) return fallback;
            s = s.Trim().Replace("-", "/");
            DateTime dt;
            if (DateTime.TryParseExact(s, new[] { "yyyy/MM/dd", "yyyy/M/d", "yyyyMMdd" }, CultureInfo.InvariantCulture, DateTimeStyles.None, out dt))
                return dt;
            if (DateTime.TryParse(s, CultureInfo.InvariantCulture, DateTimeStyles.None, out dt))
                return dt;
            return fallback;
        }

        private static string FormatHm(string hm)
        {
            if (string.IsNullOrWhiteSpace(hm) || hm == "0") return "";
            string n = hm.PadLeft(4, '0');
            return n.Length == 4 ? (n.Substring(0, 2) + ":" + n.Substring(2, 2)) : hm;
        }

        private static string FormatAnesthesia(string c)
        {
            string s = (c ?? "").Trim();
            if (s == "1") return "GA";
            if (s == "2") return "Mask";
            if (s == "3") return "SA";
            if (s == "4") return "EA";
            if (s == "5") return "IVGA";
            if (s == "6") return "AB";
            if (s == "7") return "HS";
            if (s == "8") return "LA";
            if (s == "9") return "SB";
            return "";
        }

        private static string FormatPriority(string c)
        {
            if (c == "0") return "急診刀";
            if (c == "1") return "一急刀";
            if (c == "9") return "常規刀";
            return c;
        }

        private static string FormatStatus(string c)
        {
            if (c == "0") return "開立";
            if (c == "1") return "等候手術";
            if (c == "2") return "手術中";
            if (c == "3") return "麻醉恢復室";
            if (c == "4") return "離開手術室";
            if (c == "9") return "取消";
            return c;
        }

        private static Dictionary<string, string> ParseQueryString(string qs)
        {
            var dict = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (string.IsNullOrEmpty(qs)) return dict;
            foreach (var pair in qs.Split('&'))
            {
                if (string.IsNullOrEmpty(pair)) continue;
                int eq = pair.IndexOf('=');
                if (eq >= 0)
                {
                    string k = Uri.UnescapeDataString(pair.Substring(0, eq).Replace('+', ' '));
                    string v = Uri.UnescapeDataString(pair.Substring(eq + 1).Replace('+', ' '));
                    dict[k] = v;
                }
                else
                {
                    dict[Uri.UnescapeDataString(pair.Replace('+', ' '))] = "";
                }
            }
            return dict;
        }

        // 這台電腦自己的名稱：WPB000，以及加上院內網域的全名
        private static readonly HashSet<string> OwnHostNames = BuildOwnHostNames();
        private static HashSet<string> BuildOwnHostNames()
        {
            var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "localhost" };
            try { names.Add(Environment.MachineName); } catch { }
            try
            {
                string host = Dns.GetHostName();
                names.Add(host);
                string domain = System.Net.NetworkInformation.IPGlobalProperties.GetIPGlobalProperties().DomainName;
                if (!string.IsNullOrEmpty(domain)) names.Add(host + "." + domain);
            }
            catch { }
            return names;
        }

        // Host 只接受：IP（冒用網域時 Host 一定是名稱，不會是 IP）、localhost、這台電腦的名稱、自己的 Tailscale 網域。
        // 沒有 Host 的不是瀏覽器（瀏覽器一定會送），照舊放行。
        private static bool IsAllowedHost(string hostHeader)
        {
            string h = (hostHeader ?? "").Trim();
            if (h.Length == 0) return true;
            if (h[0] == '[')
            {
                int end = h.IndexOf(']');
                IPAddress v6;
                return end > 1 && IPAddress.TryParse(h.Substring(1, end - 1), out v6);
            }
            int colon = h.IndexOf(':');
            if (colon >= 0) h = h.Substring(0, colon);
            h = h.TrimEnd('.');
            if (System.Text.RegularExpressions.Regex.IsMatch(h, @"^\d{1,3}(\.\d{1,3}){3}$")) return true;
            return OwnHostNames.Contains(h) || h.EndsWith(".tail54a813.ts.net", StringComparison.OrdinalIgnoreCase);
        }

        private static string ResolveCorsOrigin(string origin)
        {
            if (string.IsNullOrEmpty(origin)) return "";
            if (origin.Equals("https://mux1r.github.io", StringComparison.OrdinalIgnoreCase) ||
                origin.StartsWith("http://localhost:", StringComparison.OrdinalIgnoreCase) ||
                origin.StartsWith("http://127.0.0.1:", StringComparison.OrdinalIgnoreCase) ||
                (origin.StartsWith("https://", StringComparison.OrdinalIgnoreCase) && origin.EndsWith(".tail54a813.ts.net", StringComparison.OrdinalIgnoreCase)))
            {
                return origin;
            }
            return "";
        }

        // Verified hospital Big5-EUDC (PUA U+E000..U+F8FF) -> standard Unicode CJK map.
        // Every entry is visually verified side-by-side against hospital-eudc.ttf and renders
        // in native sans-serif (黑體) on Android / iOS / Windows without falling back to serif EUDC.
        private static readonly Dictionary<char, char> PuaToUnicode = new Dictionary<char, char>
        {
            { '\uE44C', '\u741F' }, // 琟
            { '\uE44F', '\u748C' }, // 璌
            { '\uE45B', '\u8B69' }, // 譩
            { '\uE45F', '\u6652' }, // 晒
            { '\uE463', '\u5F81' }, // 征
            { '\uE46B', '\u866F' }, // 虯
            { '\uE472', '\u51B5' }, // 况
            { '\uE476', '\u745C' }, // 瑜
            { '\uE47F', '\u6657' }, // 晗
            { '\uE484', '\u9DC4' }, // 鷄
            { '\uE486', '\u5DCA' }, // 巊
            { '\uE488', '\u6148' }, // 慈
            { '\uE48B', '\u60DE' }, // 惞
            { '\uE491', '\u885B' }, // 衛
            { '\uE492', '\u7E09' }, // 縉
            { '\uE4A5', '\u5BDC' }, // 寜
            { '\uE4B5', '\u6F5C' }, // 潜
            { '\uE4B7', '\u66B6' }, // 暶
            { '\uE4BB', '\u84CB' }, // 蓋
            { '\uE4BC', '\u8345' }, // 荅
            { '\uE4BE', '\u6C6E' }, // 汮
            { '\uE4C0', '\u6BE1' }, // 毡
            { '\uE4C2', '\u84BC' }, // 蒼
            { '\uE4C3', '\u4E9C' }, // 亜
            { '\uE4CC', '\u9CF3' }, // 鳳
            { '\uE4D9', '\u5553' }, // 啓
            { '\uE4DF', '\u797A' }, // 祺
            { '\uE4E1', '\u8B53' }, // 譓
            { '\uE4EF', '\u8363' }, // 荣
            { '\uE4F3', '\u79E2' }, // 秢
            { '\uE4F8', '\u7476' }, // 瑶
            { '\uE4F9', '\u5D50' }, // 嵐
            { '\uE4FB', '\u84C2' }, // 蓂
            { '\uE500', '\u947D' }, // 鑽
            { '\uE508', '\u5F0D' }, // 弍
            { '\uE50E', '\u85E5' }, // 藥
            { '\uE513', '\u668E' }, // 暎
            { '\uE514', '\u5AFB' }, // 嫻
            { '\uE51E', '\u73C9' }, // 珉
            { '\uE51F', '\u80B2' }, // 育
            { '\uE523', '\u82FC' }, // 苼
            { '\uE525', '\u6E1D' }, // 渝
            { '\uE526', '\u6C6B' }, // 汫
            { '\uE52B', '\u5AE4' }, // 嫤
            { '\uE52D', '\u7232' }, // 爲
            { '\uE52E', '\u8C4A' }, // 豊
            { '\uE546', '\u7740' }, // 着
            { '\uE54B', '\u7401' }, // 琁
            { '\uE556', '\u93AE' }, // 鎮
            { '\uE557', '\u7CB8' }, // 粸
            { '\uE55D', '\u674A' }, // 杊
            { '\uE55F', '\u82EE' }, // 苮
            { '\uE563', '\u5F64' }, // 彤
            { '\uE567', '\u53C4' }, // 叄
            { '\uE56F', '\u798E' }, // 禎
            { '\uE571', '\u60F9' }, // 惹
            { '\uE578', '\u5024' }, // 値
            { '\uE582', '\u5A2A' }, // 娪
            { '\uE586', '\u5A54' }, // 婔
            { '\uE58E', '\u6670' }, // 晰
            { '\uE590', '\u6A3A' }, // 樺
            { '\uE592', '\u6C57' }, // 汗
            { '\uE597', '\u7130' }, // 焰
            { '\uE598', '\u6A49' }, // 橉
            { '\uE59B', '\u577D' }, // 坽
            { '\uE5B4', '\u66B3' }, // 暳
            { '\uE5B7', '\u6782' }, // 枂
            { '\uE5BA', '\u60A6' }, // 悦
            { '\uE5C2', '\u5C87' }, // 岇
            { '\uE5C3', '\u54B2' }, // 咲
            { '\uE5CD', '\u7444' }, // 瑄
            { '\uE5D2', '\u4F60' }, // 你
            { '\uE5D5', '\u52FA' }, // 勺
            { '\uE5E4', '\u771F' }, // 真
            { '\uE5E6', '\u88E1' }, // 裡
            { '\uE5E8', '\u73B2' }, // 玲
            { '\uE5EA', '\u5DE1' }, // 巡
            { '\uE5EB', '\u9221' }, // 鈡
            { '\uE5EC', '\u5D7B' }, // 嵻
            { '\uE5EE', '\u6D53' }, // 浓
            { '\uE5EF', '\u5F3A' }, // 强
            { '\uE5F6', '\u59F6' }, // 姶
            { '\uE5F8', '\u92ED' }, // 鋭
            { '\uE5FB', '\u57DC' }, // 埜
            { '\uE610', '\u5349' }, // 卉
            { '\uE612', '\u7CA7' }, // 粧
            { '\uE619', '\u78F7' }, // 磷
            { '\uE61D', '\u4F6B' }, // 佫
            { '\uE623', '\u6D23' }, // 洣
            { '\uE65D', '\u5BEC' }, // 寬
            { '\uE65E', '\u7418' }, // 琘
            { '\uE66E', '\u721B' }, // 爛
            { '\uE674', '\u83E1' }, // 菡
            { '\uE675', '\u82A0' }, // 芠
            { '\uE676', '\u6052' }, // 恒
            { '\uE681', '\u8D0B' }, // 贋
            { '\uE683', '\u83C0' }, // 菀
            { '\uE684', '\u507D' }, // 偽
            { '\uE688', '\u8EFD' }, // 軽
            { '\uE69B', '\u5EFC' }, // 廼
            { '\uE69E', '\u771F' }, // 真
            { '\uE6A1', '\u63C0' }, // 揀
            { '\uE6A7', '\u7950' }, // 祐
            { '\uE6B1', '\u701E' }, // 瀞
            { '\uE6BB', '\u77F4' }, // 矴
            { '\uE6BD', '\u771E' }, // 眞
            { '\uE6C2', '\u93AE' }, // 鎮
            { '\uE6D0', '\u66DC' }, // 曜
            { '\uE6E2', '\u95A8' }, // 閨
            { '\uE6F0', '\u5F5D' }, // 彝
            { '\uE70D', '\u7E3D' }, // 總
            { '\uE732', '\u7282' }, // 犂
            { '\uE73C', '\u78BD' }, // 碽
            { '\uE73E', '\u6107' }, // 愇
            { '\uE748', '\u6746' }, // 杆
            { '\uE762', '\u6765' }, // 来
            { '\uE76D', '\u614E' }, // 慎
            { '\uE76E', '\u56FD' }, // 国
            { '\uE770', '\u8453' }, // 葓
            { '\uE7AC', '\u51FD' }, // 函
            { '\uE7AD', '\u7444' }, // 瑄
            { '\uE7B7', '\u6A44' }, // 橄
            { '\uE7D6', '\u5414' }, // 吔
            { '\uE7DD', '\u92B9' }, // 銹
            { '\uE7E0', '\u856F' }, // 蕯
            { '\uE7FA', '\u784F' }, // 硏
            { '\uE801', '\u5CC6' }, // 峆
            { '\uE808', '\u7B39' }, // 笹
            { '\uE80D', '\u53C2' }, // 参
            { '\uE894', '\u92D2' }, // 鋒
            { '\uE896', '\u71C3' }, // 燃
            { '\uE89E', '\u7E1D' }, // 縝
            { '\uE89F', '\u7445' }, // 瑅
            { '\uE8A9', '\u5E06' }, // 帆
            { '\uE8AD', '\u8309' }, // 茉
            { '\uE8CE', '\u83BD' }, // 莽
            { '\uE8D2', '\u95DC' }, // 關
            { '\uE8E8', '\u6D3E' }, // 派
            { '\uE8EF', '\u7D75' }, // 絵
            { '\uE8F2', '\u7280' }, // 犀
            { '\uE900', '\u665E' }, // 晞
            { '\uE908', '\u675E' }, // 杞
            { '\uE909', '\u6EC7' }, // 滇
            { '\uE90A', '\u9426' }, // 鐦
            { '\uE916', '\u5553' }, // 啓
            { '\uE923', '\u53ED' }, // 叭
            { '\uE924', '\u614D' }, // 慍
            { '\uE928', '\u9078' }, // 選
            { '\uE92A', '\u6CA2' }, // 沢
            { '\uE92C', '\u7468' }, // 瑨
            { '\uE941', '\u5186' }, // 円
            { '\uE95A', '\u93AE' }, // 鎮
            { '\uE95B', '\u7438' }, // 琸
            { '\uE95C', '\u8A2B' }, // 訫
            { '\uE960', '\u5948' }, // 奈
            { '\uE969', '\u8861' }, // 衡
            { '\uE96C', '\u7A63' }, // 穣
            { '\uE970', '\u82B3' }, // 芳
            { '\uE972', '\u99B8' }, // 馸
            { '\uE975', '\u7D59' }, // 絙
            { '\uE984', '\u5A2F' }, // 娯
            { '\uE9A2', '\u696E' }, // 楮
            { '\uE9A7', '\u914E' }, // 酎
            { '\uEED8', '\u5803' }, // 堃
            { '\uEEDA', '\u7D89' }, // 綉
            { '\uEEDB', '\u5CEF' }, // 峯
            { '\uEEDC', '\u6D82' }, // 涂
            { '\uEEDD', '\u701E' }, // 瀞
            { '\uEEDE', '\u6667' }, // 晧
            { '\uEEDF', '\u6E78' }, // 湸
            { '\uEEE0', '\u5F63' }, // 彣
            { '\uEEE1', '\u73C9' }, // 珉
            { '\uEEE3', '\u5586' }, // 喆
            { '\uEEE4', '\u4F03' }, // 伃
            { '\uEEE8', '\u7460' }, // 瑠
            { '\uEEEB', '\u752F' }, // 甯
            { '\uEEEC', '\u70AF' }, // 炯
            { '\uEEED', '\u5101' }, // 儁
            { '\uEEEE', '\u7A93' }, // 窓
            { '\uEEF0', '\u70DF' }, // 烟
            { '\uEEF1', '\u5549' }, // 啉
            { '\uEEF3', '\u6A2B' }, // 樫
            { '\uEEF4', '\u714A' }, // 煊
            { '\uEEF6', '\u682F' }, // 栯
            { '\uEEF8', '\u36C4' }, // 㛄
            { '\uEEFD', '\u52B9' }, // 効
            { '\uEF03', '\u4EAD' }, // 亭
            { '\uEF07', '\u59C1' }, // 姁
            { '\uEF0B', '\u732E' }, // 献
            { '\uEF0C', '\u5A96' }, // 媖
            { '\uEF0F', '\u5742' }, // 坂
            { '\uEF14', '\u7081' }, // 炁
            { '\uEF16', '\u7468' }, // 瑨
            { '\uEF17', '\u5A81' }, // 媁
            { '\uEF19', '\u4E98' }, // 亘
            { '\uEF1A', '\u6822' }, // 栢
            { '\uEF1B', '\u53CC' }, // 双
            { '\uEF23', '\u4FB0' }, // 侰
            { '\uEF25', '\u664F' }, // 晏
            { '\uEF26', '\u5413' }, // 吓
            { '\uEF28', '\u664B' }, // 晋
            { '\uEF2A', '\u5B11' }, // 嬑
            { '\uEF2C', '\u5F66' }, // 彦
            { '\uEF2D', '\u6630' }, // 昰
            { '\uEF2F', '\u743C' }, // 琼
            { '\uEF32', '\u738A' }, // 玊
            { '\uEF33', '\u53C2' }, // 参
            { '\uEF35', '\u745D' }, // 瑝
            { '\uEF36', '\u4AB8' }, // 䪸
            { '\uEF37', '\u6E29' }, // 温
            { '\uEF3C', '\u7551' }, // 畑
            { '\uEF41', '\u74C8' }, // 瓈
            { '\uEF44', '\u5B46' }, // 孆
            { '\uEF45', '\u945B' }, // 鑛
            { '\uEF47', '\u598D' }, // 妍
            { '\uEF4A', '\u6900' }, // 椀
            { '\uEF4C', '\u36D3' }, // 㛓
            { '\uEF4D', '\u8471' }, // 葱
            { '\uEF4E', '\u53F6' }, // 叶
            { '\uEF4F', '\u6801' }, // 栁
            { '\uEF51', '\u6D06' }, // 洆
            { '\uEF52', '\u8493' }, // 蒓
            { '\uEF53', '\u70F1' }, // 烱
            { '\uEF54', '\u5374' }, // 却
            { '\uEF55', '\u9F90' }, // 龐
            { '\uEF56', '\u706F' }, // 灯
            { '\uEF59', '\u83D3' }, // 菓
            { '\uEF5A', '\u5BF6' }, // 寶
            { '\uEF5B', '\u5826' }, // 堦
            { '\uEF5F', '\u7439' }, // 琹
            { '\uEF61', '\u9244' }, // 鉄
            { '\uEF63', '\u5B96' }, // 宖
            { '\uEF64', '\u7089' }, // 炉
            { '\uEF67', '\u9834' }, // 頴
            { '\uEF68', '\u97F5' }, // 韵
            { '\uEF6A', '\u7B0B' }, // 笋
            { '\uEF6B', '\u920E' }, // 鈎
            { '\uEF6C', '\u51C9' }, // 凉
            { '\uEF6E', '\u548F' }, // 咏
            { '\uEF72', '\u6D1A' }, // 洚
            { '\uEF76', '\u5BFF' }, // 寿
            { '\uEF77', '\u7CAE' }, // 粮
            { '\uEF78', '\u6F64' }, // 潤
            { '\uEF7B', '\u5AC3' }, // 嫃
            { '\uEF80', '\u9262' }, // 鉢
            { '\uEF81', '\u6B35' }, // 欵
            { '\uEF82', '\u5EF8' }, // 廸
            { '\uEF83', '\u7D4C' }, // 経
            { '\uEF84', '\u9234' }, // 鈴
            { '\uEF8B', '\u59C9' }, // 姉
            { '\uEF8E', '\u6C37' }, // 氷
            { '\uEF8F', '\u7448' }, // 瑈
            { '\uEF91', '\u9D7E' }, // 鵾
            { '\uEF96', '\u68C4' }, // 棄
            { '\uEF99', '\u604A' }, // 恊
            { '\uEF9B', '\u5F10' }, // 弐
            { '\uEF9E', '\u6377' }, // 捷
            { '\uEF9F', '\u9834' }, // 頴
            { '\uEFA1', '\u5782' }, // 垂
            { '\uEFA2', '\u7DDE' }, // 緞
            { '\uEFA4', '\u4FE5' }, // 俥
            { '\uEFAE', '\u852D' }, // 蔭
            { '\uEFAF', '\u9235' }, // 鈵
            { '\uEFB0', '\u8462' }, // 葢
            { '\uEFB1', '\u97EE' }, // 韮
            { '\uEFB2', '\u52F2' }, // 勲
            { '\uEFB3', '\u4FE4' }, // 俤
            { '\uEFB7', '\u8D81' }, // 趁
            { '\uEFBB', '\u8070' }, // 聰
            { '\uEFC1', '\u5869' }, // 塩
            { '\uEFC3', '\u5A59' }, // 婙
            { '\uEFC4', '\u8F29' }, // 輩
            { '\uEFC6', '\u5B9D' }, // 宝
            { '\uEFCB', '\u7FA3' }, // 羣
            { '\uEFCD', '\u5B30' }, // 嬰
            { '\uEFCE', '\u58EC' }, // 壬
            { '\uEFCF', '\u555F' }, // 啟
            { '\uEFD0', '\u6586' }, // 斆
            { '\uEFDB', '\u73A6' }, // 玦
            { '\uEFDC', '\u7DEF' }, // 緯
            { '\uEFDE', '\u946B' }, // 鑫
            { '\uEFE1', '\u73D6' }, // 珖
            { '\uEFE2', '\u6E18' }, // 渘
            { '\uEFE3', '\u9EC4' }, // 黄
            { '\uEFE5', '\u59DA' }, // 姚
            { '\uEFE8', '\u754A' }, // 畊
            { '\uEFE9', '\u7D99' }, // 継
            { '\uEFEA', '\u51ED' }, // 凭
            { '\uEFF3', '\u8B9A' }, // 讚
            { '\uF002', '\u7F97' }, // 羗
            { '\uF007', '\u6E19' }, // 渙
            { '\uF00A', '\u8465' }, // 葥
            { '\uF00E', '\u96BD' }, // 隽
            { '\uF012', '\u771E' }, // 眞
            { '\uF017', '\u90F4' }, // 郴
            { '\uF01B', '\u6961' }, // 楡
            { '\uF01D', '\u5978' }, // 奸
            { '\uF01E', '\u4FFD' }, // 俽
            { '\uF01F', '\u771F' }, // 真
            { '\uF033', '\u5BD3' }, // 寓
            { '\uF039', '\u7A45' }, // 穅
            { '\uF03A', '\u7DA8' }, // 綨
            { '\uF03E', '\u68CA' }, // 棊
            { '\uF040', '\u5A55' }, // 婕
            { '\uF042', '\u923A' }, // 鈺
            { '\uF043', '\u80E4' }, // 胤
            { '\uF045', '\u71EE' }, // 燮
            { '\uF048', '\u71F5' }, // 燵
            { '\uF04C', '\u53D9' }, // 叙
            { '\uF04E', '\u5D21' }, // 崡
            { '\uF04F', '\u79D0' }, // 秐
            { '\uF055', '\u8AB1' }, // 誱
            { '\uF056', '\u6075' }, // 恵
            { '\uF057', '\u867E' }, // 虾
            { '\uF058', '\u55BB' }, // 喻
            { '\uF05A', '\u8209' }, // 舉
            { '\uF05E', '\u73CA' }, // 珊
            { '\uF069', '\u8276' }, // 艶
            { '\uF06F', '\u516A' }, // 兪
            { '\uF070', '\u96A0' }, // 隠
            { '\uF073', '\u59CD' }, // 姍
            { '\uF074', '\u5857' }, // 塗
            { '\uF07C', '\u5EC9' }, // 廉
            { '\uF083', '\u8525' }, // 蔥
            { '\uF089', '\u8380' }  // 莀
        };

        private static string NormalizePua(string s)
        {
            if (string.IsNullOrEmpty(s)) return s;
            StringBuilder sb = null;
            for (int i = 0; i < s.Length; i++)
            {
                char ch = s[i];
                if (ch >= '\uE000' && ch <= '\uF8FF')
                {
                    char mapped;
                    if (PuaToUnicode.TryGetValue(ch, out mapped))
                    {
                        if (sb == null)
                        {
                            sb = new StringBuilder(s.Length);
                            sb.Append(s, 0, i);
                        }
                        sb.Append(mapped);
                        continue;
                    }
                }
                if (sb != null) sb.Append(ch);
            }
            return sb != null ? sb.ToString() : s;
        }

        private string GetEffectiveFunnelPlainPin()
        {
            try
            {
                string parentDir = Directory.GetParent(_webRoot) != null ? Directory.GetParent(_webRoot).FullName : _webRoot;
                string p1 = Path.Combine(parentDir, "funnel-pin.txt");
                string p2 = Path.Combine(_webRoot, "funnel-pin.txt");
                string pinPath = File.Exists(p1) ? p1 : (File.Exists(p2) ? p2 : "");
                lock (_funnelPinLock)
                {
                    if (string.IsNullOrEmpty(pinPath))
                    {
                        _cachedFunnelPin = "";
                        _cachedFunnelPinPath = "";
                        _cachedFunnelPinMtime = DateTime.MinValue;
                        return "";
                    }
                    DateTime mtime = File.GetLastWriteTimeUtc(pinPath);
                    if (pinPath == _cachedFunnelPinPath && mtime == _cachedFunnelPinMtime)
                    {
                        return _cachedFunnelPin;
                    }
                    string raw = File.ReadAllText(pinPath, Encoding.UTF8);
                    _cachedFunnelPin = (raw ?? "").Trim().TrimStart('\uFEFF').Trim();
                    _cachedFunnelPinPath = pinPath;
                    _cachedFunnelPinMtime = mtime;
                    return _cachedFunnelPin;
                }
            }
            catch
            {
                return "";
            }
        }

        private string FunnelPinPath(string name)
        {
            string parentDir = Directory.GetParent(_webRoot) != null ? Directory.GetParent(_webRoot).FullName : _webRoot;
            string p1 = Path.Combine(parentDir, name);
            string p2 = Path.Combine(_webRoot, name);
            return !File.Exists(p1) && File.Exists(p2) ? p2 : p1;
        }

        private static List<FunnelHashEntry> ReadFunnelHashes(string path)
        {
            var list = new List<FunnelHashEntry>();
            if (!File.Exists(path)) return list;
            foreach (string rawLine in File.ReadAllLines(path, Encoding.UTF8))
            {
                string line = rawLine.Trim().TrimStart('\uFEFF').Trim();
                if (line == "" || line.StartsWith("#")) continue;
                int eq = line.IndexOf('=');
                string spec = line.Substring(eq + 1).Trim();
                int colon = spec.IndexOf(':');
                list.Add(new FunnelHashEntry
                {
                    Role = eq > 0 ? line.Substring(0, eq).Trim().ToLowerInvariant() : "ent",
                    Salt = colon > 0 ? spec.Substring(0, colon) : "",
                    ExpectedHex = spec.Substring(colon > 0 ? colon + 1 : 0).Trim().ToLowerInvariant()
                });
            }
            return list;
        }

        private List<FunnelHashEntry> GetEffectiveFunnelHashes()
        {
            try
            {
                string shared = FunnelPinPath("funnel-pin.sha256"), localFile = FunnelPinPath(LocalPinFile);
                lock (_funnelPinLock)
                {
                    string key = shared + File.GetLastWriteTimeUtc(shared).Ticks + "|" + localFile + File.GetLastWriteTimeUtc(localFile).Ticks;
                    if (key != _cachedFunnelHashKey)
                    {
                        var list = ReadFunnelHashes(localFile);
                        var localRoles = new HashSet<string>(list.ConvertAll(h => h.Role));
                        list.AddRange(ReadFunnelHashes(shared).FindAll(h => !localRoles.Contains(h.Role)));
                        _cachedFunnelHashes = list;
                        _cachedFunnelHashKey = key;
                    }
                    return _cachedFunnelHashes;
                }
            }
            catch
            {
                return new List<FunnelHashEntry>();
            }
        }

        private bool HasFunnelPinConfigured()
        {
            if (!string.IsNullOrEmpty(_pin)) return true;
            if (!string.IsNullOrEmpty(GetEffectiveFunnelPlainPin())) return true;
            var hashes = GetEffectiveFunnelHashes();
            if (hashes != null && hashes.Count > 0) return true;
            return false;
        }

        private static string ComputeSha256Hex(string input)
        {
            using (var sha = SHA256.Create())
            {
                byte[] bytes = sha.ComputeHash(Encoding.UTF8.GetBytes(input ?? ""));
                var sb = new StringBuilder(bytes.Length * 2);
                for (int i = 0; i < bytes.Length; i++) sb.Append(bytes[i].ToString("x2"));
                return sb.ToString();
            }
        }

        private string ResolveRequestRole(bool isFunnel, string reqPin)
        {
            if (!string.IsNullOrEmpty(_pin))
            {
                return FixedTimeEquals(reqPin, _pin) ? "admin" : "";
            }
            if (!isFunnel) return "admin";
            if (string.IsNullOrEmpty(reqPin)) return "";

            string plainPin = GetEffectiveFunnelPlainPin();
            if (!string.IsNullOrEmpty(plainPin) && FixedTimeEquals(reqPin, plainPin))
            {
                return "ent";
            }

            return MatchFunnelHash(GetEffectiveFunnelHashes(), reqPin);
        }

        private static string MatchFunnelHash(List<FunnelHashEntry> hashes, string reqPin)
        {
            for (int i = 0; i < hashes.Count; i++)
            {
                var h = hashes[i];
                string actualHex = !string.IsNullOrEmpty(h.Salt)
                    ? ComputeSha256Hex(h.Salt + ":" + reqPin)
                    : ComputeSha256Hex(reqPin);
                if (FixedTimeEquals(actualHex, h.ExpectedHex))
                {
                    return h.Role;
                }
            }
            return "";
        }

        private static string GetClientIp(TcpClient client, Dictionary<string, string> headers)
        {
            string xff;
            if (headers.TryGetValue("X-Forwarded-For", out xff) && !string.IsNullOrWhiteSpace(xff))
            {
                int comma = xff.IndexOf(',');
                string first = (comma >= 0 ? xff.Substring(0, comma) : xff).Trim();
                if (!string.IsNullOrEmpty(first)) return first;
            }
            try
            {
                var ep = client.Client.RemoteEndPoint as IPEndPoint;
                if (ep != null && ep.Address != null) return ep.Address.ToString();
            }
            catch { }
            return "unknown";
        }

        private static bool FixedTimeEquals(string a, string b)
        {
            if (a == null || b == null) return false;
            byte[] ba = Encoding.UTF8.GetBytes(a);
            byte[] bb = Encoding.UTF8.GetBytes(b);
            int diff = ba.Length ^ bb.Length;
            int len = Math.Min(ba.Length, bb.Length);
            for (int i = 0; i < len; i++)
            {
                diff |= ba[i] ^ bb[i];
            }
            return diff == 0;
        }

        private bool IsPinLocked(string ip, out int remainMinutes)
        {
            remainMinutes = 0;
            lock (_pinFailLock)
            {
                PinFailState st;
                if (!_pinFails.TryGetValue(ip, out st)) return false;
                if (st.LockedUntilUtc > DateTime.UtcNow)
                {
                    remainMinutes = Math.Max(1, (int)Math.Ceiling((st.LockedUntilUtc - DateTime.UtcNow).TotalMinutes));
                    return true;
                }
                if (st.LockedUntilUtc != DateTime.MinValue)
                {
                    st.LockedUntilUtc = DateTime.MinValue;
                    st.Count = 0;
                }
                return false;
            }
        }

        private bool RecordPinFailure(string ip, out int remainMinutes)
        {
            remainMinutes = 0;
            lock (_pinFailLock)
            {
                if (_pinFails.Count > 500)
                {
                    var now = DateTime.UtcNow;
                    var expired = new List<string>();
                    foreach (var kv in _pinFails)
                    {
                        if (kv.Value.LockedUntilUtc <= now && kv.Value.Count == 0) expired.Add(kv.Key);
                    }
                    foreach (var k in expired) _pinFails.Remove(k);
                }
                PinFailState st;
                if (!_pinFails.TryGetValue(ip, out st))
                {
                    st = new PinFailState();
                    _pinFails[ip] = st;
                }
                st.Count++;
                if (st.Count >= 5)
                {
                    st.LockedUntilUtc = DateTime.UtcNow.AddMinutes(10);
                    st.Count = 0;
                    remainMinutes = 10;
                    return true;
                }
                return false;
            }
        }

        private void ClearPinFailure(string ip)
        {
            lock (_pinFailLock)
            {
                _pinFails.Remove(ip);
            }
        }

        private static void SendJson(NetworkStream ns, int statusCode, object obj, string corsOrigin)
        {
            string body = NormalizePua(Json.Serialize(obj));
            string reason = statusCode == 200 ? "OK"
                : (statusCode == 400 ? "Bad Request"
                : (statusCode == 401 ? "Unauthorized"
                : (statusCode == 403 ? "Forbidden"
                : (statusCode == 404 ? "Not Found"
                : (statusCode == 413 ? "Payload Too Large"
                : (statusCode == 429 ? "Too Many Requests"
                : (statusCode == 502 ? "Bad Gateway"
                : (statusCode == 504 ? "Gateway Timeout" : "Internal Server Error"))))))));
            SendResponse(ns, statusCode, reason, "application/json; charset=utf-8", Encoding.UTF8.GetBytes(body), corsOrigin);
        }

        private bool TryGetCachedIndex(string indexPath, out byte[] raw, out byte[] gzipped, out string pageVer)
        {
            raw = null;
            gzipped = null;
            pageVer = "";
            if (!File.Exists(indexPath)) return false;
            DateTime mtime = File.GetLastWriteTimeUtc(indexPath);
            lock (_indexCacheLock)
            {
                if (_cachedIndexRaw != null && mtime == _cachedIndexMtime)
                {
                    raw = _cachedIndexRaw;
                    gzipped = _cachedIndexGzip;
                    pageVer = _cachedIndexVer;
                    return true;
                }
                byte[] bytes = File.ReadAllBytes(indexPath);
                byte[] normBytes = Encoding.UTF8.GetBytes(Encoding.UTF8.GetString(bytes).Replace("\r", ""));
                string ver;
                using (var sha = SHA256.Create())
                    ver = BitConverter.ToString(sha.ComputeHash(normBytes), 0, 8).Replace("-", "");
                byte[] gz;
                using (var ms = new MemoryStream())
                {
                    using (var gzs = new GZipStream(ms, CompressionMode.Compress, true))
                        gzs.Write(bytes, 0, bytes.Length);
                    gz = ms.ToArray();
                }
                _cachedIndexMtime = mtime;
                _cachedIndexRaw = bytes;
                _cachedIndexGzip = gz;
                _cachedIndexVer = ver;
                raw = bytes;
                gzipped = gz;
                pageVer = ver;
                return true;
            }
        }

        private static void SendResponse(NetworkStream ns, int statusCode, string reason, string contentType, byte[] body, string corsOrigin, string cacheControl = null, string contentEncoding = null, string extraHeaders = null)
        {
            var sb = new StringBuilder();
            sb.AppendFormat("HTTP/1.1 {0} {1}\r\n", statusCode, reason);
            sb.AppendFormat("Content-Type: {0}\r\n", contentType);
            if (!string.IsNullOrEmpty(contentEncoding))
            {
                sb.AppendFormat("Content-Encoding: {0}\r\n", contentEncoding);
            }
            sb.AppendFormat("Content-Length: {0}\r\n", body.Length);
            if (!string.IsNullOrEmpty(corsOrigin))
            {
                sb.AppendFormat("Access-Control-Allow-Origin: {0}\r\n", corsOrigin);
                sb.Append("Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n");
                sb.Append("Access-Control-Allow-Headers: Content-Type, X-OR-PIN, X-SpeechLab-Token\r\n");
                sb.Append("Access-Control-Expose-Headers: X-Page-Version\r\n");
                sb.Append("Access-Control-Allow-Private-Network: true\r\n");
                sb.Append(!string.IsNullOrEmpty(contentEncoding) ? "Vary: Origin, Accept-Encoding\r\n" : "Vary: Origin\r\n");
            }
            else if (!string.IsNullOrEmpty(contentEncoding))
            {
                sb.Append("Vary: Accept-Encoding\r\n");
            }
            if (!string.IsNullOrEmpty(extraHeaders))
            {
                sb.Append(extraHeaders);
            }
            string cc = !string.IsNullOrEmpty(cacheControl)
                ? cacheControl
                : (contentType == "font/ttf" ? "public, max-age=604800" : "no-store");
            sb.AppendFormat("Cache-Control: {0}\r\n", cc);
            sb.Append("Connection: close\r\n\r\n");
            byte[] headerBytes = Encoding.ASCII.GetBytes(sb.ToString());
            ns.Write(headerBytes, 0, headerBytes.Length);
            if (body.Length > 0) ns.Write(body, 0, body.Length);
            ns.Flush();
        }
    }
}
