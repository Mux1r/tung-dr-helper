using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using ComTypes = System.Runtime.InteropServices.ComTypes;

namespace OrClientTool
{
    public static class MoClient
    {
        public static readonly Guid MOQRY_CLSID = new Guid("B88C70AA-4BEB-49EC-81A8-DF6E976425D9"); // moserver.rdmMoQry
        public static readonly Guid MORPT_CLSID = new Guid("E4B262C0-9807-4DCE-B851-846BB8721153"); // MOQRYSRV.asRpt
        public static readonly Guid NPQRY_CLSID = new Guid("44BD62F9-8D11-48D6-AEE1-541E230A970F"); // npserver (TPR/SD/B/E/Npfr)
        public static readonly Guid NPSVR_CLSID = new Guid("BB141327-3F01-4EB8-84BD-ABB5433AD5AF"); // npserver (SpO2)
        public static readonly Guid OSQRY_CLSID = new Guid("6F83D55F-749F-4CC7-B9D7-63AEFE2BA86B"); // OSSERVER.rdmQry (OS21 OPD/ER)
        public const string DefaultMoServer = "wctapt8.sltung.com.tw";
        private static string _cachedNpServer = "";
        private static readonly object _npLock = new object();
        private static string _cachedOsServer = "";
        private static readonly object _osLock = new object();

        [DllImport("oleaut32.dll")]
        private static extern int VariantClear(IntPtr pvarg);

        private static int VarSize { get { return IntPtr.Size == 8 ? 24 : 16; } }

        private static void ZeroMem(IntPtr ptr, int len)
        {
            for (int i = 0; i < len; i++) Marshal.WriteByte(ptr, i, 0);
        }

        private static string NormalizeMoHost(string raw)
        {
            string s = (raw ?? "").Trim();
            if (string.IsNullOrEmpty(s)) return "";
            if (s.IndexOf('.') < 0) s += ".sltung.com.tw";
            return s;
        }

        private static bool IsPort135Open(string host, int timeoutMs)
        {
            try
            {
                using (var tc = new System.Net.Sockets.TcpClient())
                {
                    var ar = tc.BeginConnect(host, 135, null, null);
                    bool ok = ar.AsyncWaitHandle.WaitOne(timeoutMs, false) && tc.Connected;
                    return ok;
                }
            }
            catch
            {
                return false;
            }
        }

        private static bool ProbeMoServer(string srv, int timeoutMs)
        {
            if (!IsPort135Open(srv, 800)) return false;
            bool ok = false;
            var done = new System.Threading.ManualResetEvent(false);
            var th = new System.Threading.Thread(() =>
            {
                try
                {
                    Type t = Type.GetTypeFromCLSID(MOQRY_CLSID, srv, true);
                    object raw = Activator.CreateInstance(t);
                    Marshal.ReleaseComObject(raw);
                    ok = true;
                }
                catch { }
                finally { try { done.Set(); } catch { } }
            });
            th.IsBackground = true;
            th.SetApartmentState(System.Threading.ApartmentState.MTA);
            th.Start();
            done.WaitOne(timeoutMs);
            return ok;
        }

        private static readonly object _moLock = new object();
        private static string _cachedMoServer = "";

        public static string FindWorkingMoServer(string preferred, string excludeHost = "")
        {
            if (string.IsNullOrWhiteSpace(preferred))
            {
                lock (_moLock)
                {
                    if (!string.IsNullOrEmpty(_cachedMoServer) && !string.Equals(_cachedMoServer, excludeHost, StringComparison.OrdinalIgnoreCase))
                        return _cachedMoServer;
                }
            }
            var candidates = new List<string>();
            Action<string> addHost = (h) =>
            {
                string n = NormalizeMoHost(h);
                if (!string.IsNullOrEmpty(n) && !string.Equals(n, excludeHost, StringComparison.OrdinalIgnoreCase) && !candidates.Contains(n))
                    candidates.Add(n);
            };

            addHost(preferred);
            // Primary source: hospital MO server cluster list (O:\runtime\EXE\Mosrv.LST)
            string moLstPath = @"O:\runtime\EXE\Mosrv.LST";
            if (File.Exists(moLstPath))
            {
                foreach (var line in File.ReadAllLines(moLstPath))
                {
                    var s = line.Trim();
                    if (string.IsNullOrEmpty(s) || s.StartsWith(";") || s.StartsWith("#") || s.StartsWith("[")) continue;
                    addHost(s.Split(new[] { ' ', '\t', ',', '=' }, StringSplitOptions.RemoveEmptyEntries)[0]);
                }
            }
            foreach (var fallback in new[] { "wctapt8.sltung.com.tw", "wctapt5.sltung.com.tw", "wctapg5.sltung.com.tw", "wctapp9.sltung.com.tw", "wctapd2.sltung.com.tw" })
                addHost(fallback);

            foreach (var srv in candidates)
            {
                if (ProbeMoServer(srv, 4500))
                {
                    lock (_moLock) { _cachedMoServer = srv; }
                    return srv;
                }
            }
            throw new Exception("無法連線至任何 MO 後端伺服器 (" + string.Join(", ", candidates) + ")");
        }

        public static string FindWorkingNpServer(string excludeHost = "")
        {
            lock (_npLock)
            {
                if (!string.IsNullOrEmpty(_cachedNpServer) && !string.Equals(_cachedNpServer, excludeHost, StringComparison.OrdinalIgnoreCase))
                    return _cachedNpServer;
            }
            foreach (var srv in new[] {
                "wctapa8.sltung.com.tw", "wctapc9.sltung.com.tw", "wctapd4.sltung.com.tw",
                "wctapd8.sltung.com.tw", "wctapf8.sltung.com.tw", "wctapg5.sltung.com.tw", "wctapv9.sltung.com.tw"
            })
            {
                if (string.Equals(srv, excludeHost, StringComparison.OrdinalIgnoreCase)) continue;
                if (!IsPort135Open(srv, 700)) continue;
                bool ok = false;
                var done = new System.Threading.ManualResetEvent(false);
                var th = new System.Threading.Thread(() =>
                {
                    try
                    {
                        Type t = Type.GetTypeFromCLSID(NPQRY_CLSID, srv, true);
                        object raw = Activator.CreateInstance(t);
                        Marshal.ReleaseComObject(raw);
                        ok = true;
                    }
                    catch { }
                    finally { try { done.Set(); } catch { } }
                });
                th.IsBackground = true;
                th.SetApartmentState(System.Threading.ApartmentState.MTA);
                th.Start();
                done.WaitOne(3500);
                if (ok)
                {
                    lock (_npLock) { _cachedNpServer = srv; }
                    return srv;
                }
            }
            return "";
        }

        private static string FormatNpTime(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return "";
            raw = raw.Trim();
            // e.g. 20261216T07:44:00000 -> 2026-12-16 07:44
            if (raw.Length >= 14 && raw[8] == 'T')
                return raw.Substring(0, 4) + "-" + raw.Substring(4, 2) + "-" + raw.Substring(6, 2) + " " + raw.Substring(9, 5);
            if (raw.Length >= 16)
                return raw.Substring(0, 16).Replace('/', '-');
            return raw;
        }

        private static string TrimDecimal(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return "";
            double v;
            if (double.TryParse(raw.Trim(), NumberStyles.Any, CultureInfo.InvariantCulture, out v))
                return v.ToString("0.##", CultureInfo.InvariantCulture);
            return raw.Trim();
        }

        public static Dictionary<string, object> QueryNursingVitalsAndDrain(int chart, int vsn)
        {
            var res = new Dictionary<string, object>();
            if (chart <= 0 || vsn <= 0) return res;

            string npSrv = FindWorkingNpServer();
            if (string.IsNullOrEmpty(npSrv)) return res;

            DateTime d1 = DateTime.Today.AddDays(-13);
            DateTime d2 = DateTime.Today.AddDays(1);
            string s1 = d1.ToString("yyyy-MM-dd 00:00:00", CultureInfo.InvariantCulture);
            string s2 = d2.ToString("yyyy-MM-dd 23:59:59", CultureInfo.InvariantCulture);

            // Per-day map: YYYY-MM-DD -> daily vitals / drain / I&O
            var byDate = new Dictionary<string, Dictionary<string, object>>();
            // Per-timestamp map: YYYY-MM-DD HH:mm -> individual measurement point for high-res charts
            var pointMap = new Dictionary<string, Dictionary<string, object>>();
            Func<string, Dictionary<string, object>> getPoint = (ts) =>
            {
                Dictionary<string, object> pt;
                if (!pointMap.TryGetValue(ts, out pt))
                {
                    pt = new Dictionary<string, object> { { "t", ts } };
                    pointMap[ts] = pt;
                }
                return pt;
            };
            var dayLatestTprTim = new Dictionary<string, string>();
            var dayLatestBpTim = new Dictionary<string, string>();
            var dayLatestSpTim = new Dictionary<string, string>();
            var dayLatestStTim = new Dictionary<string, string>();
            var dayMaxTemp = new Dictionary<string, double>();
            Func<string, Dictionary<string, object>> getDay = (day) =>
            {
                Dictionary<string, object> dObj;
                if (!byDate.TryGetValue(day, out dObj))
                {
                    dObj = new Dictionary<string, object>();
                    byDate[day] = dObj;
                }
                return dObj;
            };

            // 1. TPR (Temperature, HeartRate, Respiration)
            try
            {
                object[] pTpr = new object[]
                {
                    new object[] { "chart", chart, 3, 1, 0, 0, 0 },
                    new object[] { "frm", vsn, 3, 1, 0, 0, 0 },
                    new object[] { "eer_tim1", d1, 9, 1, 0, 0, 0 },
                    new object[] { "eer_tim2", d2, 9, 1, 0, 0, 0 }
                };
                var tTpr = GetTable(npSrv, NPQRY_CLSID, "dspEheerTPR", pTpr, 7);
                string latestTim = "";
                double maxTemp24h = 0;
                DateTime cutoff24h = DateTime.Now.AddHours(-24);
                foreach (var r in tTpr.Rows)
                {
                    string tim = FormatNpTime(Get(r, "eer_tim"));
                    if (tim.Length < 10) continue;
                    string day = tim.Substring(0, 10);
                    string hhmm = tim.Length >= 16 ? tim.Substring(11, 5) : "";
                    string tempStr = TrimDecimal(Get(r, "temperature"));
                    string hrStr = TrimDecimal(Get(r, "heartrate"));
                    string rrStr = TrimDecimal(Get(r, "respirator"));
                    if (tim.Length >= 10 && ((!string.IsNullOrEmpty(tempStr) && tempStr != "0") || (!string.IsNullOrEmpty(hrStr) && hrStr != "0") || (!string.IsNullOrEmpty(rrStr) && rrStr != "0")))
                    {
                        var pt = getPoint(tim);
                        if (!string.IsNullOrEmpty(tempStr) && tempStr != "0") pt["bt"] = tempStr;
                        if (!string.IsNullOrEmpty(hrStr) && hrStr != "0") pt["hr"] = hrStr;
                        if (!string.IsNullOrEmpty(rrStr) && rrStr != "0") pt["rr"] = rrStr;
                    }
                    double tVal;
                    DateTime dt;
                    if (double.TryParse(tempStr, NumberStyles.Any, CultureInfo.InvariantCulture, out tVal) && tVal > 30 && tVal < 45)
                    {
                        if (!dayMaxTemp.ContainsKey(day) || tVal > dayMaxTemp[day]) dayMaxTemp[day] = tVal;
                        if (DateTime.TryParseExact(tim, "yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture, DateTimeStyles.None, out dt) && dt >= cutoff24h)
                        {
                            if (tVal > maxTemp24h) maxTemp24h = tVal;
                        }
                    }
                    string prevDayTim = dayLatestTprTim.ContainsKey(day) ? dayLatestTprTim[day] : "";
                    if (string.Compare(tim, prevDayTim, StringComparison.Ordinal) >= 0)
                    {
                        dayLatestTprTim[day] = tim;
                        var dObj = getDay(day);
                        if (!string.IsNullOrEmpty(tempStr) && tempStr != "0") dObj["bt"] = tempStr;
                        if (!string.IsNullOrEmpty(hrStr) && hrStr != "0") dObj["hr"] = hrStr;
                        if (!string.IsNullOrEmpty(rrStr) && rrStr != "0") dObj["rr"] = rrStr;
                        if (!string.IsNullOrEmpty(hhmm)) dObj["vitalTime"] = hhmm;
                    }
                    if (string.Compare(tim, latestTim, StringComparison.Ordinal) >= 0)
                    {
                        latestTim = tim;
                        if (!string.IsNullOrEmpty(tempStr) && tempStr != "0") res["bt"] = tempStr;
                        if (!string.IsNullOrEmpty(hrStr) && hrStr != "0") res["hr"] = hrStr;
                        if (!string.IsNullOrEmpty(rrStr) && rrStr != "0") res["rr"] = rrStr;
                        res["vitalTime"] = tim;
                    }
                }
                foreach (var kv in dayMaxTemp)
                {
                    if (kv.Value >= 37.5) getDay(kv.Key)["btMax"] = kv.Value.ToString("0.0", CultureInfo.InvariantCulture);
                }
                if (maxTemp24h >= 37.5) res["btMax24h"] = maxTemp24h.ToString("0.0", CultureInfo.InvariantCulture);
            }
            catch { }

            // 2. BP (Systolic / Diastolic)
            try
            {
                object[] pSd = new object[]
                {
                    new object[] { "chart", chart, 3, 1, 0, 0, 0 },
                    new object[] { "frm", vsn, 3, 1, 0, 0, 0 },
                    new object[] { "eer_tim1", d1, 9, 1, 0, 0, 0 },
                    new object[] { "eer_tim2", d2, 9, 1, 0, 0, 0 }
                };
                var tSd = GetTable(npSrv, NPQRY_CLSID, "dspEheerSD", pSd, 7);
                string latestBpTim = "";
                foreach (var r in tSd.Rows)
                {
                    string tim = FormatNpTime(Get(r, "eer_tim"));
                    if (tim.Length < 10) continue;
                    string day = tim.Substring(0, 10);
                    string hhmm = tim.Length >= 16 ? tim.Substring(11, 5) : "";
                    string sbp = TrimDecimal(Get(r, "systolic"));
                    string dbp = TrimDecimal(Get(r, "diastolic"));
                    if (string.IsNullOrEmpty(sbp) || sbp == "0") continue;

                    var bpPt = getPoint(tim);
                    bpPt["sbp"] = sbp;
                    if (!string.IsNullOrEmpty(dbp) && dbp != "0") bpPt["dbp"] = dbp;

                    string prevDayTim = dayLatestBpTim.ContainsKey(day) ? dayLatestBpTim[day] : "";
                    if (string.Compare(tim, prevDayTim, StringComparison.Ordinal) >= 0)
                    {
                        dayLatestBpTim[day] = tim;
                        var dObj = getDay(day);
                        dObj["sbp"] = sbp;
                        if (!string.IsNullOrEmpty(dbp) && dbp != "0") dObj["dbp"] = dbp;
                        if (!dObj.ContainsKey("vitalTime") && !string.IsNullOrEmpty(hhmm)) dObj["vitalTime"] = hhmm;
                    }
                    if (string.Compare(tim, latestBpTim, StringComparison.Ordinal) >= 0)
                    {
                        latestBpTim = tim;
                        res["sbp"] = sbp;
                        if (!string.IsNullOrEmpty(dbp) && dbp != "0") res["dbp"] = dbp;
                        if (!res.ContainsKey("vitalTime") || string.Compare(tim, (res["vitalTime"] ?? "").ToString(), StringComparison.Ordinal) > 0)
                            res["vitalTime"] = tim;
                    }
                }
            }
            catch { }

            // 3. SpO2 & O2 device (+ nursing catheter/tube records if present in dspNpsvrByVsn)
            var nursingTubes = new List<Dictionary<string, object>>();
            var seenTubeKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            try
            {
                object[] pSp = new object[]
                {
                    new object[] { "vsn", vsn, 3, 1, 0, 0, 0 },
                    new object[] { "rec_tim1", s1, 1, 1, 0, 0, 0 },
                    new object[] { "rec_tim2", s2, 1, 1, 0, 0, 0 }
                };
                var tSp = GetTable(npSrv, NPSVR_CLSID, "dspNpsvrByVsn", pSp, 7);
                string latestSpTim = "";
                foreach (var r in tSp.Rows)
                {
                    string itm = Get(r, "itm_nam").Trim();
                    string tim = FormatNpTime(Get(r, "rec_tim"));
                    string val = TrimDecimal(Get(r, "val"));
                    string o2 = Get(r, "lng_dsc").Trim();
                    if (itm.IndexOf("SpO2", StringComparison.OrdinalIgnoreCase) >= 0)
                    {
                        if (tim.Length < 10 || string.IsNullOrEmpty(val)) continue;
                        string day = tim.Substring(0, 10);
                        getPoint(tim)["spo2"] = val;

                        string prevDayTim = dayLatestSpTim.ContainsKey(day) ? dayLatestSpTim[day] : "";
                        if (string.Compare(tim, prevDayTim, StringComparison.Ordinal) >= 0)
                        {
                            dayLatestSpTim[day] = tim;
                            var dObj = getDay(day);
                            dObj["spo2"] = val;
                            if (!string.IsNullOrEmpty(o2)) dObj["o2Device"] = o2;
                        }
                        if (string.Compare(tim, latestSpTim, StringComparison.Ordinal) >= 0)
                        {
                            latestSpTim = tim;
                            res["spo2"] = val;
                            if (!string.IsNullOrEmpty(o2)) res["o2Device"] = o2;
                        }
                        continue;
                    }
                    // Capture catheter / line / tube records logged in nursing special items
                    string combined = itm + " " + o2 + " " + val;
                    if (!string.IsNullOrEmpty(itm) && System.Text.RegularExpressions.Regex.IsMatch(combined, @"(foley|catheter|導尿|ng\b|鼻胃管|cvc|picc|port-?a|iv\b|靜脈|留置針|hemovac|j-?p|drain|引流|氣切|tracheo|chest\s*tube|胸管|管路|a-?line|arterial|endotrach|ett)", System.Text.RegularExpressions.RegexOptions.IgnoreCase))
                    {
                        string tk = itm + "|" + o2;
                        if (!seenTubeKeys.Contains(tk))
                        {
                            seenTubeKeys.Add(tk);
                            nursingTubes.Add(new Dictionary<string, object>
                            {
                                { "name", itm },
                                { "detail", string.IsNullOrEmpty(o2) ? val : o2 },
                                { "placedAt", tim }
                            });
                        }
                    }
                }
            }
            catch { }
            if (nursingTubes.Count > 0) res["tubes"] = nursingTubes;

            // 4. Stool (dspEheerB) & Pain (dspEheerE)
            try
            {
                object[] pB = new object[]
                {
                    new object[] { "chart", chart, 3, 1, 0, 0, 0 },
                    new object[] { "frm", vsn, 3, 1, 0, 0, 0 },
                    new object[] { "eer_tim1", d1, 9, 1, 0, 0, 0 },
                    new object[] { "eer_tim2", d2, 9, 1, 0, 0, 0 }
                };
                var tB = GetTable(npSrv, NPQRY_CLSID, "dspEheerB", pB, 7);
                string latestSTim = "";
                foreach (var r in tB.Rows)
                {
                    string tim = FormatNpTime(Get(r, "eer_tim"));
                    if (tim.Length < 10) continue;
                    string day = tim.Substring(0, 10);
                    string st = TrimDecimal(Get(r, "stool"));
                    if (string.IsNullOrEmpty(st) || st == "0") continue;

                    string prevDayTim = dayLatestStTim.ContainsKey(day) ? dayLatestStTim[day] : "";
                    if (string.Compare(tim, prevDayTim, StringComparison.Ordinal) >= 0)
                    {
                        dayLatestStTim[day] = tim;
                        getDay(day)["stool"] = st;
                    }
                    if (string.Compare(tim, latestSTim, StringComparison.Ordinal) >= 0)
                    {
                        latestSTim = tim;
                        res["stool"] = st;
                    }
                }
            }
            catch { }

            try
            {
                object[] pE = new object[]
                {
                    new object[] { "chart", chart, 3, 1, 0, 0, 0 },
                    new object[] { "frm", vsn, 3, 1, 0, 0, 0 },
                    new object[] { "eer_tim1", d1, 9, 1, 0, 0, 0 },
                    new object[] { "eer_tim2", d2, 9, 1, 0, 0, 0 }
                };
                var tE = GetTable(npSrv, NPQRY_CLSID, "dspEheerE", pE, 7);
                foreach (var r in tE.Rows)
                {
                    if (Get(r, "sys") != "E") continue;
                    string pv = TrimDecimal(Get(r, "pain"));
                    double pNum;
                    if (double.TryParse(pv, NumberStyles.Any, CultureInfo.InvariantCulture, out pNum) && pNum >= 0 && pNum <= 10)
                    {
                        if (!res.ContainsKey("pain")) res["pain"] = pv;
                        string tim = FormatNpTime(Get(r, "eer_tim"));
                        if (tim.Length >= 10)
                        {
                            string day = tim.Substring(0, 10);
                            if (!getDay(day).ContainsKey("pain")) getDay(day)["pain"] = pv;
                        }
                        else
                        {
                            string todayKey = DateTime.Today.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
                            if (!getDay(todayKey).ContainsKey("pain")) getDay(todayKey)["pain"] = pv;
                        }
                    }
                }
            }
            catch { }

            // 5. Fluid / Drain / I/O (dspNpfr) — capture total Intake, total Output, Urine, Drain & per-day detailed items
            try
            {
                object[] pFr = new object[]
                {
                    new object[] { "rec_tim1", s1, 1, 1, 0, 0, 0 },
                    new object[] { "rec_tim2", s2, 1, 1, 0, 0, 0 },
                    new object[] { "vsn", vsn, 3, 1, 0, 0, 0 }
                };
                var tFr = GetTable(npSrv, NPQRY_CLSID, "dspNpfr", pFr, 7);
                var drainByDate = new Dictionary<string, List<Dictionary<string, object>>>();
                var drainSumByDate = new Dictionary<string, double>();
                var urineByDate = new Dictionary<string, double>();
                var intakeByDate = new Dictionary<string, double>();
                var outputByDate = new Dictionary<string, double>();
                var ioItemsByDate = new Dictionary<string, List<Dictionary<string, object>>>();

                Func<string, string, string> ioClsLabel = (c, c1) =>
                {
                    if (c == "O1") return "Urine";
                    if (c == "O2") return "Stool / 嘔吐";
                    if (c == "O3") return "Drain 引流";
                    if (c == "O4") return "其他排出";
                    if (c == "I1") return "口服 / 管灌";
                    if (c == "I2") return "靜脈輸液";
                    if (c == "I3") return "輸血 / 其他注入";
                    return (c1 == "I" || c.StartsWith("I")) ? ("Intake " + c).Trim() : ("Output " + c).Trim();
                };

                foreach (var r in tFr.Rows)
                {
                    string tim = FormatNpTime(Get(r, "rec_tim"));
                    if (tim.Length < 10) continue;
                    string day = tim.Substring(0, 10);
                    string hhmm = tim.Length >= 16 ? tim.Substring(11, 5) : "";
                    string cls = Get(r, "cls_typ").Trim().ToUpperInvariant();
                    string cls1 = Get(r, "cls_typ1").Trim().ToUpperInvariant();
                    double qty;
                    if (!double.TryParse(Get(r, "qty"), NumberStyles.Any, CultureInfo.InvariantCulture, out qty) || qty <= 0) continue;

                    string rawLbl = Get(r, "itm_nam").Trim();
                    if (string.IsNullOrEmpty(rawLbl)) rawLbl = Get(r, "dsc").Trim();
                    if (string.IsNullOrEmpty(rawLbl)) rawLbl = Get(r, "lng_dsc").Trim();
                    if (string.IsNullOrEmpty(rawLbl)) rawLbl = Get(r, "nam").Trim();
                    string label = !string.IsNullOrEmpty(rawLbl) ? rawLbl : ioClsLabel(cls, cls1);

                    bool isIn = (cls1 == "I") || cls.StartsWith("I");
                    bool isOut = (cls1 == "O") || cls.StartsWith("O");

                    if (cls == "O3")
                    {
                        if (!drainByDate.ContainsKey(day)) drainByDate[day] = new List<Dictionary<string, object>>();
                        drainByDate[day].Add(new Dictionary<string, object> { { "time", hhmm }, { "ml", Math.Round(qty, 1) }, { "label", label } });
                        drainSumByDate[day] = (drainSumByDate.ContainsKey(day) ? drainSumByDate[day] : 0) + qty;
                    }
                    else if (cls == "O1")
                    {
                        urineByDate[day] = (urineByDate.ContainsKey(day) ? urineByDate[day] : 0) + qty;
                    }
                    if (isIn)
                    {
                        intakeByDate[day] = (intakeByDate.ContainsKey(day) ? intakeByDate[day] : 0) + qty;
                    }
                    else if (isOut)
                    {
                        outputByDate[day] = (outputByDate.ContainsKey(day) ? outputByDate[day] : 0) + qty;
                    }
                    if (isIn || isOut)
                    {
                        if (!ioItemsByDate.ContainsKey(day)) ioItemsByDate[day] = new List<Dictionary<string, object>>();
                        ioItemsByDate[day].Add(new Dictionary<string, object>
                        {
                            { "time", hhmm },
                            { "dir", isIn ? "I" : "O" },
                            { "cls", cls },
                            { "label", label },
                            { "ml", Math.Round(qty, 1) }
                        });
                    }
                }

                if (drainSumByDate.Count > 0)
                {
                    var drainDays = new List<string>(drainSumByDate.Keys);
                    drainDays.Sort((a, b) => string.Compare(b, a, StringComparison.Ordinal));
                    var drainList = new List<Dictionary<string, object>>();
                    foreach (var dy in drainDays)
                    {
                        var entries = drainByDate[dy];
                        entries.Sort((a, b) => string.Compare((a["time"] ?? "").ToString(), (b["time"] ?? "").ToString(), StringComparison.Ordinal));
                        var dObj = getDay(dy);
                        dObj["drainTotalMl"] = Math.Round(drainSumByDate[dy], 1);
                        dObj["drainEntries"] = entries;
                        if (drainList.Count < 3)
                        {
                            drainList.Add(new Dictionary<string, object>
                            {
                                { "date", dy },
                                { "totalMl", Math.Round(drainSumByDate[dy], 1) },
                                { "entries", entries }
                            });
                        }
                    }
                    res["drains"] = drainList;
                }

                foreach (var kv in urineByDate)
                    getDay(kv.Key)["urineMl"] = Math.Round(kv.Value, 1);
                foreach (var kv in intakeByDate)
                    getDay(kv.Key)["intakeMl"] = Math.Round(kv.Value, 1);
                foreach (var kv in outputByDate)
                    getDay(kv.Key)["outputMl"] = Math.Round(kv.Value, 1);
                foreach (var kv in ioItemsByDate)
                {
                    kv.Value.Sort((a, b) => string.Compare((a["time"] ?? "").ToString(), (b["time"] ?? "").ToString(), StringComparison.Ordinal));
                    getDay(kv.Key)["ioEntries"] = kv.Value;
                }

                // Latest day's Urine, Intake & Total Output if non-zero
                if (urineByDate.Count > 0)
                {
                    var uDays = new List<string>(urineByDate.Keys);
                    uDays.Sort((a, b) => string.Compare(b, a, StringComparison.Ordinal));
                    res["urineDate"] = uDays[0];
                    res["urineMl"] = Math.Round(urineByDate[uDays[0]], 1);
                }
                if (intakeByDate.Count > 0)
                {
                    var iDays = new List<string>(intakeByDate.Keys);
                    iDays.Sort((a, b) => string.Compare(b, a, StringComparison.Ordinal));
                    res["intakeDate"] = iDays[0];
                    res["intakeMl"] = Math.Round(intakeByDate[iDays[0]], 1);
                }
                if (outputByDate.Count > 0)
                {
                    var oDays = new List<string>(outputByDate.Keys);
                    oDays.Sort((a, b) => string.Compare(b, a, StringComparison.Ordinal));
                    res["outputDate"] = oDays[0];
                    res["outputMl"] = Math.Round(outputByDate[oDays[0]], 1);
                }
            }
            catch { }

            if (byDate.Count > 0) res["byDate"] = byDate;
            if (pointMap.Count > 0)
            {
                var ptKeys = new List<string>(pointMap.Keys);
                ptKeys.Sort(StringComparer.Ordinal);
                var ptList = new List<Dictionary<string, object>>(ptKeys.Count);
                foreach (var k in ptKeys) ptList.Add(pointMap[k]);
                res["points"] = ptList;
            }

            return res;
        }

        public static MidasTable GetTable(string server, Guid clsid, string provider, object paramsObj, int options)
        {
            return GetTableCore(server, clsid, provider, "", paramsObj, options);
        }

        public static MidasTable GetTableWithSql(string server, Guid clsid, string provider, string commandText, int options)
        {
            return GetTableCore(server, clsid, provider, commandText ?? "", null, options);
        }

        private static void InvalidateServerCache(Guid clsid, string failedServer)
        {
            if (clsid == MORPT_CLSID)
            {
                lock (_rptLock) { if (string.Equals(_cachedRptServer, failedServer, StringComparison.OrdinalIgnoreCase)) _cachedRptServer = ""; }
            }
            else if (clsid == NPQRY_CLSID || clsid == NPSVR_CLSID)
            {
                lock (_npLock) { if (string.Equals(_cachedNpServer, failedServer, StringComparison.OrdinalIgnoreCase)) _cachedNpServer = ""; }
            }
            else if (clsid == OSQRY_CLSID)
            {
                lock (_osLock) { if (string.Equals(_cachedOsServer, failedServer, StringComparison.OrdinalIgnoreCase)) _cachedOsServer = ""; }
            }
            else if (clsid == MOQRY_CLSID)
            {
                lock (_moLock) { if (string.Equals(_cachedMoServer, failedServer, StringComparison.OrdinalIgnoreCase)) _cachedMoServer = ""; }
            }
        }

        private static string ReResolveServer(Guid clsid, string failedServer)
        {
            InvalidateServerCache(clsid, failedServer);
            if (clsid == MORPT_CLSID) return FindWorkingRptServer("", failedServer);
            if (clsid == NPQRY_CLSID || clsid == NPSVR_CLSID) return FindWorkingNpServer(failedServer);
            if (clsid == OSQRY_CLSID) return FindWorkingOsServer(failedServer);
            if (clsid == MOQRY_CLSID) return FindWorkingMoServer("", failedServer);
            return failedServer;
        }

        private static T RunDcomWithTimeout<T>(Func<T> action, int timeoutMs, string server)
        {
            T result = default(T);
            Exception captured = null;
            bool completed = false;
            var done = new System.Threading.ManualResetEvent(false);
            int owners = 2;
            var th = new System.Threading.Thread(() =>
            {
                try
                {
                    result = action();
                    completed = true;
                }
                catch (Exception ex)
                {
                    captured = ex;
                }
                finally
                {
                    try { done.Set(); } catch { }
                    if (System.Threading.Interlocked.Decrement(ref owners) == 0) done.Dispose();
                }
            });
            th.IsBackground = true;
            th.SetApartmentState(System.Threading.ApartmentState.MTA);
            th.Start();
            bool signaled = done.WaitOne(timeoutMs);
            if (System.Threading.Interlocked.Decrement(ref owners) == 0) done.Dispose();
            if (!signaled)
                throw new TimeoutException("DCOM 呼叫逾時 (" + server + ", " + timeoutMs + "ms)");
            if (captured != null)
                throw captured;
            if (!completed)
                throw new Exception("DCOM 呼叫未完成 (" + server + ")");
            return result;
        }

        private static MidasTable GetTableCore(string server, Guid clsid, string provider, string commandText, object paramsObj, int options)
        {
            if (clsid == MORPT_CLSID) server = FindWorkingRptServer(server);
            else if (clsid == OSQRY_CLSID) { lock (_osLock) { if (!string.IsNullOrEmpty(_cachedOsServer)) server = _cachedOsServer; } }
            else if (clsid == NPQRY_CLSID || clsid == NPSVR_CLSID) { lock (_npLock) { if (!string.IsNullOrEmpty(_cachedNpServer)) server = _cachedNpServer; } }
            else if (clsid == MOQRY_CLSID) { lock (_moLock) { if (!string.IsNullOrEmpty(_cachedMoServer)) server = _cachedMoServer; } }
            try
            {
                return RunDcomWithTimeout(() => GetTableCoreOnce(server, clsid, provider, commandText, paramsObj, options), 15000, server);
            }
            catch (Exception ex)
            {
                // 僅針對 COM / RPC / 逾時 / 連線層異常自動清快取並切換叢集節點重試一次；SQL 業務錯誤（MO 錯誤）不重試
                string msg = ex.Message ?? "";
                if (msg.StartsWith("MO 錯誤", StringComparison.Ordinal)) throw;
                string nextSrv = "";
                try { nextSrv = ReResolveServer(clsid, server); } catch { }
                if (!string.IsNullOrEmpty(nextSrv) && !string.Equals(nextSrv, server, StringComparison.OrdinalIgnoreCase))
                {
                    return RunDcomWithTimeout(() => GetTableCoreOnce(nextSrv, clsid, provider, commandText, paramsObj, options), 15000, nextSrv);
                }
                throw;
            }
        }

        private static MidasTable GetTableCoreOnce(string server, Guid clsid, string provider, string commandText, object paramsObj, int options)
        {
            Type t = Type.GetTypeFromCLSID(clsid, server, true);
            object raw = Activator.CreateInstance(t);
            try
            {
                IDispatchRaw disp = (IDispatchRaw)raw;
                Guid iidNull = Guid.Empty;
                int[] dispIds = new int[1];
                int hr = disp.GetIDsOfNames(ref iidNull, new string[] { "AS_GetRecords" }, 1, 0, dispIds);
                if (hr != 0) Marshal.ThrowExceptionForHR(hr);

                int vs = VarSize;
                IntPtr vOd = Marshal.AllocCoTaskMem(vs);
                IntPtr vP = Marshal.AllocCoTaskMem(vs);
                IntPtr pRecs = Marshal.AllocCoTaskMem(4);
                IntPtr rg = Marshal.AllocCoTaskMem(vs * 7);
                IntPtr vRes = Marshal.AllocCoTaskMem(vs);
                IntPtr pEx = Marshal.AllocCoTaskMem(64);
                ZeroMem(vOd, vs); ZeroMem(vP, vs); ZeroMem(vRes, vs); ZeroMem(rg, vs * 7); ZeroMem(pEx, 64);
                Marshal.WriteInt32(pRecs, 0);

                try
                {
                    if (paramsObj != null) Marshal.GetNativeVariantForObject(paramsObj, vP);
                    Marshal.WriteInt16(rg, 0 * vs, (short)(0x4000 | 12)); Marshal.WriteIntPtr(rg, 0 * vs + 8, vOd);
                    Marshal.WriteInt16(rg, 1 * vs, (short)(0x4000 | 12)); Marshal.WriteIntPtr(rg, 1 * vs + 8, vP);
                    Marshal.GetNativeVariantForObject(commandText ?? "", IntPtr.Add(rg, 2 * vs));
                    Marshal.GetNativeVariantForObject(options, IntPtr.Add(rg, 3 * vs));
                    Marshal.WriteInt16(rg, 4 * vs, (short)(0x4000 | 3)); Marshal.WriteIntPtr(rg, 4 * vs + 8, pRecs);
                    Marshal.GetNativeVariantForObject(-1, IntPtr.Add(rg, 5 * vs));
                    Marshal.GetNativeVariantForObject(provider, IntPtr.Add(rg, 6 * vs));

                    var dp = new ComTypes.DISPPARAMS { rgvarg = rg, cArgs = 7 };
                    uint argErr;
                    hr = disp.Invoke(dispIds[0], ref iidNull, 0, 1, ref dp, vRes, pEx, out argErr);
                    if (hr != 0)
                    {
                        if (hr == unchecked((int)0x80020009))
                        {
                            var ei = (ComTypes.EXCEPINFO)Marshal.PtrToStructure(pEx, typeof(ComTypes.EXCEPINFO));
                            throw new Exception("MO 錯誤: " + ei.bstrDescription);
                        }
                        Marshal.ThrowExceptionForHR(hr);
                    }
                    byte[] bytes = Marshal.GetObjectForNativeVariant(vRes) as byte[];
                    return MidasClient.ParsePacket(bytes);
                }
                finally
                {
                    VariantClear(vOd); VariantClear(vP); VariantClear(vRes);
                    VariantClear(IntPtr.Add(rg, 2 * vs)); VariantClear(IntPtr.Add(rg, 6 * vs));
                    Marshal.FreeCoTaskMem(vOd); Marshal.FreeCoTaskMem(vP); Marshal.FreeCoTaskMem(pRecs);
                    Marshal.FreeCoTaskMem(rg); Marshal.FreeCoTaskMem(vRes); Marshal.FreeCoTaskMem(pEx);
                }
            }
            finally
            {
                Marshal.ReleaseComObject(raw);
            }
        }

        private static string Get(Dictionary<string, string> r, string k)
        {
            string v;
            return r.TryGetValue(k, out v) && v != null ? v.Trim() : "";
        }

        private static string StripRtfToPlainText(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return "";
            string s = raw.TrimStart();
            if (!s.StartsWith(@"{\rtf", StringComparison.OrdinalIgnoreCase)) return raw;

            var sb = new System.Text.StringBuilder(s.Length);
            var hexBuf = new List<byte>();
            var big5 = System.Text.Encoding.GetEncoding(950);
            var skipStack = new Stack<bool>();
            var ucStack = new Stack<int>();
            bool skipping = false;
            int ucCount = 1;
            int skipChars = 0;

            Action flushHex = () =>
            {
                if (hexBuf.Count > 0)
                {
                    if (!skipping) sb.Append(big5.GetString(hexBuf.ToArray()));
                    hexBuf.Clear();
                }
            };

            int i = 0;
            int n = s.Length;
            while (i < n)
            {
                char ch = s[i];
                if (ch == '{')
                {
                    flushHex();
                    skipStack.Push(skipping);
                    ucStack.Push(ucCount);
                    // Check if group starts with known non-text destination
                    int j = i + 1;
                    while (j < n && (s[j] == ' ' || s[j] == '\r' || s[j] == '\n')) j++;
                    if (j + 1 < n && s[j] == '\\')
                    {
                        if (s[j + 1] == '*')
                        {
                            skipping = true;
                        }
                        else
                        {
                            int k = j + 1;
                            while (k < n && char.IsLetter(s[k])) k++;
                            string dest = s.Substring(j + 1, k - (j + 1));
                            if (dest == "fonttbl" || dest == "colortbl" || dest == "stylesheet" ||
                                dest == "info" || dest == "pict" || dest == "object" ||
                                dest == "header" || dest == "footer" || dest == "listtable" ||
                                dest == "listoverridetable" || dest == "revtbl" || dest == "rsidtbl" ||
                                dest == "generator" || dest == "xmlnstbl")
                            {
                                skipping = true;
                            }
                        }
                    }
                    i++;
                    continue;
                }
                if (ch == '}')
                {
                    flushHex();
                    if (skipStack.Count > 0) skipping = skipStack.Pop();
                    if (ucStack.Count > 0) ucCount = ucStack.Pop();
                    i++;
                    continue;
                }
                if (ch == '\r' || ch == '\n')
                {
                    i++;
                    continue;
                }
                if (ch == '\\')
                {
                    i++;
                    if (i >= n) break;
                    char nxt = s[i];
                    if (nxt == '\'' && i + 2 < n)
                    {
                        int bVal;
                        if (int.TryParse(s.Substring(i + 1, 2), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out bVal))
                        {
                            if (skipChars > 0) { skipChars--; }
                            else if (!skipping) hexBuf.Add((byte)bVal);
                        }
                        i += 3;
                        continue;
                    }
                    flushHex();
                    if (nxt == '\\' || nxt == '{' || nxt == '}')
                    {
                        if (skipChars > 0) skipChars--;
                        else if (!skipping) sb.Append(nxt);
                        i++;
                        continue;
                    }
                    if (nxt == '~') { if (!skipping) sb.Append(' '); i++; continue; }
                    if (nxt == '_') { if (!skipping) sb.Append('-'); i++; continue; }
                    if (nxt == '\r' || nxt == '\n') { if (!skipping) sb.Append('\n'); i++; continue; }
                    if (!char.IsLetter(nxt)) { i++; continue; }

                    int start = i;
                    while (i < n && char.IsLetter(s[i])) i++;
                    string word = s.Substring(start, i - start);
                    bool neg = false;
                    if (i < n && s[i] == '-') { neg = true; i++; }
                    int numStart = i;
                    while (i < n && char.IsDigit(s[i])) i++;
                    int param = 0;
                    bool hasParam = i > numStart;
                    if (hasParam)
                    {
                        int.TryParse(s.Substring(numStart, i - numStart), out param);
                        if (neg) param = -param;
                    }
                    if (i < n && s[i] == ' ') i++;

                    if (word == "uc" && hasParam)
                    {
                        ucCount = Math.Max(0, param);
                    }
                    else if (word == "u" && hasParam)
                    {
                        int code = param < 0 ? param + 65536 : param;
                        if (!skipping && code >= 0 && code <= 0xFFFF) sb.Append((char)code);
                        skipChars = ucCount;
                    }
                    else if (!skipping)
                    {
                        if (word == "par" || word == "line") sb.Append('\n');
                        else if (word == "tab") sb.Append('\t');
                        else if (word == "emdash") sb.Append('—');
                        else if (word == "endash") sb.Append('–');
                        else if (word == "lquote" || word == "rquote") sb.Append('\'');
                        else if (word == "ldblquote" || word == "rdblquote") sb.Append('"');
                    }
                    continue;
                }

                flushHex();
                if (skipChars > 0)
                {
                    skipChars--;
                }
                else if (!skipping)
                {
                    sb.Append(ch);
                }
                i++;
            }
            flushHex();

            // Normalize lines and trim
            string text = sb.ToString().Replace("\r\n", "\n").Replace('\r', '\n');
            var lines = text.Split('\n');
            var cleanLines = new List<string>();
            int blankRun = 0;
            foreach (var ln in lines)
            {
                string t = ln.TrimEnd();
                if (string.IsNullOrWhiteSpace(t))
                {
                    blankRun++;
                    if (blankRun <= 1 && cleanLines.Count > 0) cleanLines.Add("");
                }
                else
                {
                    blankRun = 0;
                    cleanLines.Add(t);
                }
            }
            while (cleanLines.Count > 0 && string.IsNullOrEmpty(cleanLines[cleanLines.Count - 1]))
                cleanLines.RemoveAt(cleanLines.Count - 1);
            return string.Join("\n", cleanLines).Trim();
        }

        private static string FormatIsoDate(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return "";
            raw = raw.Trim();
            if (raw.StartsWith("1900")) return "";
            if (raw.Length >= 8 && raw.IndexOf('-') < 0 && raw.IndexOf('/') < 0)
            {
                // YYYYMMDD
                if (raw.Length >= 8 && char.IsDigit(raw[0]))
                    return raw.Substring(0, 4) + "-" + raw.Substring(4, 2) + "-" + raw.Substring(6, 2);
            }
            if (raw.Length >= 10)
            {
                string d10 = raw.Substring(0, 10).Replace('/', '-');
                return d10;
            }
            return raw;
        }

        /// <summary>民國出生年月日轉足歲字串；未滿 1 歲為 "0"，出生年不明為空字串。</summary>
        public static string FormatAgeFromRoc(string bornYyStr, string bornMmddStr)
        {
            int by;
            if (!int.TryParse((bornYyStr ?? "").Trim(), out by) || by <= 0) return "";
            if ((by < 1900 ? by + 1911 : by) > DateTime.Today.Year) return "";
            return CalcAgeFromRoc(bornYyStr, bornMmddStr).ToString(CultureInfo.InvariantCulture);
        }

        private static int CalcAgeFromRoc(string bornYyStr, string bornMmddStr)
        {
            int rocYr;
            if (!int.TryParse(bornYyStr, out rocYr) || rocYr <= 0) return 0;
            int westYr = rocYr < 1900 ? (rocYr + 1911) : rocYr;
            int age = DateTime.Today.Year - westYr;
            int mmdd;
            if (int.TryParse(bornMmddStr, out mmdd) && mmdd >= 101 && mmdd <= 1231)
            {
                int m = mmdd / 100;
                int d = mmdd % 100;
                if (DateTime.Today.Month < m || (DateTime.Today.Month == m && DateTime.Today.Day < d))
                    age--;
            }
            return Math.Max(0, age);
        }

        private static readonly object _icdLock = new object();
        private static Dictionary<string, string> _icd10Map = null;
        private static readonly object _pomrCacheLock = new object();
        private static readonly Dictionary<int, KeyValuePair<DateTime, List<string>>> _pomrCache = new Dictionary<int, KeyValuePair<DateTime, List<string>>>();

        private static Dictionary<string, string> GetIcd10Map()
        {
            if (_icd10Map != null) return _icd10Map;
            lock (_icdLock)
            {
                if (_icd10Map != null) return _icd10Map;
                var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                try
                {
                    string icdPath = @"O:\runtime\EXE\os99_Icd10N";
                    if (System.IO.File.Exists(icdPath))
                    {
                        byte[] bytes = System.IO.File.ReadAllBytes(icdPath);
                        var tbl = MidasClient.ParseBinaryPacket(bytes);
                        foreach (var r in tbl.Rows)
                        {
                            string code = Get(r, "icd_cod").ToUpperInvariant();
                            if (string.IsNullOrEmpty(code)) continue;
                            string nameE = Get(r, "nam_e");
                            string nameC = Get(r, "nam_c");
                            string desc = !string.IsNullOrEmpty(nameE) ? nameE : nameC;
                            if (string.IsNullOrEmpty(desc)) continue;
                            if (!map.ContainsKey(code)) map[code] = desc;
                            string noDot = code.Replace(".", "");
                            if (!map.ContainsKey(noDot)) map[noDot] = desc;
                        }
                    }
                }
                catch { }
                _icd10Map = map;
                return _icd10Map;
            }
        }

        public static List<string> TranslateIcd10Items(IEnumerable<string> codes)
        {
            var map = GetIcd10Map();
            var result = new List<string>();
            foreach (var raw in codes)
            {
                string c = (raw ?? "").Trim();
                if (string.IsNullOrEmpty(c)) continue;
                string key = c.ToUpperInvariant();
                string text;
                if (!map.TryGetValue(key, out text))
                {
                    if (!map.TryGetValue(key.Replace(".", ""), out text))
                        text = c;
                }
                if (!string.IsNullOrEmpty(text) && !result.Contains(text))
                    result.Add(text);
            }
            return result;
        }

        public static string TranslateIcd10List(IEnumerable<string> codes)
        {
            return string.Join("；", TranslateIcd10Items(codes));
        }

        private static List<string> QueryPomrProblems(string moServer, int chart, int vsn, bool useCache)
        {
            if (vsn <= 0) return new List<string>();
            if (useCache)
            {
                lock (_pomrCacheLock)
                {
                    KeyValuePair<DateTime, List<string>> cached;
                    if (_pomrCache.TryGetValue(vsn, out cached) && (DateTime.Now - cached.Key).TotalMinutes < 5)
                        return new List<string>(cached.Value);
                }
            }
            var problems = new List<string>();
            try
            {
                // dspMopomrLst uses `vsn < :vsn` on the hospital DB (intended for previous visits).
                // Passing `vsn + 1` includes the current visit, then we filter strictly to `row["vsn"] == vsn`.
                object[] pPomr = new object[]
                {
                    new object[] { "chart", chart, 3, 1, 0, 0, 0 },
                    new object[] { "vsn", vsn + 1, 3, 1, 0, 0, 0 }
                };
                var tPomr = GetTable(moServer, MOQRY_CLSID, "dspMopomrLst", pPomr, 7);
                string vsnStr = vsn.ToString();
                foreach (var r in tPomr.Rows)
                {
                    if (Get(r, "vsn") != vsnStr) continue;
                    string act = System.Text.RegularExpressions.Regex.Replace(Get(r, "act_txt"), @"[\r\n]+", " ").Trim();
                    if (!string.IsNullOrEmpty(act) && !problems.Contains(act))
                        problems.Add(act);
                }
            }
            catch { }
            lock (_pomrCacheLock)
            {
                _pomrCache[vsn] = new KeyValuePair<DateTime, List<string>>(DateTime.Now, new List<string>(problems));
            }
            return problems;
        }

        public static List<Dictionary<string, object>> QueryInpatients(string moServer, short divCode, string doctorCodeFilter, Dictionary<string, string> doctorNameMap)
        {
            return QueryInpatients(moServer, divCode, doctorCodeFilter, doctorNameMap, null);
        }

        private static bool IsValidDrCode(string code)
        {
            if (string.IsNullOrEmpty(code)) return false;
            int n;
            return int.TryParse(code, out n) && n > 0;
        }

        private static Dictionary<string, object> BuildInpatientItem(
            string moServer,
            Dictionary<string, string> r,
            Dictionary<string, string> doctorNameMap,
            bool isSecondary)
        {
            string dr1 = Get(r, "a_dr1");
            var secCodes = new List<string>();
            var secNames = new List<string>();
            foreach (var dk in new[] { "a_dr2", "a_dr3", "a_dr4" })
            {
                string dc = Get(r, dk);
                if (IsValidDrCode(dc) && dc != dr1 && !secCodes.Contains(dc))
                {
                    secCodes.Add(dc);
                    secNames.Add((doctorNameMap != null && doctorNameMap.ContainsKey(dc)) ? doctorNameMap[dc] : dc);
                }
            }

            string room = Get(r, "room");
            string bed = Get(r, "bed");
            string bedNumber = (string.IsNullOrEmpty(bed) || bed == "#") ? room : (room + "-" + bed);
            string sexRaw = Get(r, "sex");
            string gender = (sexRaw == "1") ? "Male" : (sexRaw == "2" ? "Female" : "Other");
            int age = CalcAgeFromRoc(Get(r, "born_yy"), Get(r, "born_mmdd"));
            string admitDate = FormatIsoDate(Get(r, "admit_dat"));
            string drName = "";
            if (doctorNameMap != null && doctorNameMap.ContainsKey(dr1)) drName = doctorNameMap[dr1];

            var diags = new List<string>();
            foreach (var dk in new[] { "diag1", "diag2", "diag3" })
            {
                var dv = Get(r, dk);
                if (!string.IsNullOrEmpty(dv)) diags.Add(dv);
            }

            string chartStr = Get(r, "chart");
            string vsnStr = Get(r, "vsn");
            int chartInt = 0, vsnInt = 0;
            int.TryParse(chartStr, out chartInt);
            int.TryParse(vsnStr, out vsnInt);

            // Priority 1: POMR problem list (act_txt); Priority 2: ICD-10 converted to text
            var pomrList = QueryPomrProblems(moServer, chartInt, vsnInt, true);
            var resolvedProblems = (pomrList.Count > 0) ? pomrList : TranslateIcd10Items(diags);
            string resolvedDiag = string.Join("；", resolvedProblems);

            var item = new Dictionary<string, object>();
            item["chartNumber"] = chartStr;
            item["vsn"] = vsnStr;
            item["idNo"] = Get(r, "id_no");
            item["name"] = Get(r, "nam");
            item["bedNumber"] = bedNumber;
            item["ward"] = Get(r, "ward");
            item["gender"] = gender;
            item["age"] = age;
            item["admissionDate"] = admitDate;
            item["doctorCode"] = dr1;
            item["doctorName"] = drName;
            item["secondaryDoctorCodes"] = secCodes;
            item["secondaryDoctorNames"] = secNames;
            item["isSecondary"] = isSecondary;
            item["division"] = Get(r, "division");
            item["diagnosis"] = resolvedDiag;
            item["fallbackDiagnosis"] = resolvedDiag;
            item["problems"] = resolvedProblems;
            item["icd10Codes"] = string.Join("；", diags);
            return item;
        }

        public static List<Dictionary<string, object>> QueryInpatients(
            string moServer,
            short divCode,
            string doctorCodeFilter,
            Dictionary<string, string> doctorNameMap,
            HashSet<string> divDoctorCodes)
        {
            object[] p = new object[]
            {
                new object[] { "f_div", divCode, 2, 1, 0, 0, 0 },
                new object[] { "t_div", divCode, 2, 1, 0, 0, 0 }
            };
            var tbl = GetTable(moServer, MOQRY_CLSID, "dspIpdDiv", p, 7);
            var list = new List<Dictionary<string, object>>();
            var seenCharts = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            string drFilter = (doctorCodeFilter ?? "").Trim();

            foreach (var r in tbl.Rows)
            {
                string dr1 = Get(r, "a_dr1");
                string dr2 = Get(r, "a_dr2");
                string dr3 = Get(r, "a_dr3");
                string dr4 = Get(r, "a_dr4");
                bool isSec = false;
                if (!string.IsNullOrEmpty(drFilter))
                {
                    bool hitPrimary = (dr1 == drFilter);
                    bool hitSecondary = (dr2 == drFilter || dr3 == drFilter || dr4 == drFilter);
                    if (!hitPrimary && !hitSecondary) continue;
                    isSec = !hitPrimary && hitSecondary;
                }

                string chartStr = Get(r, "chart");
                if (!string.IsNullOrEmpty(chartStr)) seenCharts.Add(chartStr);
                list.Add(BuildInpatientItem(moServer, r, doctorNameMap, isSec));
            }

            // 補查跨科／後線（a_dr2~a_dr4）住院病患：以 bmptbd 單次 SQL 篩選，約 0.3 秒完成
            var targetDrNums = new List<string>();
            if (!string.IsNullOrEmpty(drFilter))
            {
                if (IsValidDrCode(drFilter)) targetDrNums.Add(drFilter);
            }
            else if (divDoctorCodes != null && divDoctorCodes.Count > 0)
            {
                foreach (var dc in divDoctorCodes)
                {
                    if (IsValidDrCode(dc)) targetDrNums.Add(dc);
                }
            }

            if (targetDrNums.Count > 0)
            {
                try
                {
                    string osSrv = FindWorkingOsServer("");
                    string inList = string.Join(",", targetDrNums.ToArray());
                    string sql =
                        "select b.chart, b.visit_no, b.admit_dat, b.division," +
                        " b.a_dr1, b.a_dr2, b.a_dr3, b.a_dr4," +
                        " b.room, b.bed, b.diag1, b.diag2, b.diag3," +
                        " m.vsn, p.nam, p.sex, p.born_yy, p.born_mmdd, p.id_no" +
                        " from bmptbd b, outer mrvcsn m, outer mrpbd1 p" +
                        " where (b.discha_sts is null or b.discha_sts = '')" +
                        " and (b.a_dr1 in (" + inList + ") or b.a_dr2 in (" + inList + ") or b.a_dr3 in (" + inList + ") or b.a_dr4 in (" + inList + "))" +
                        " and m.chart = b.chart and m.visit_no = b.visit_no" +
                        " and p.chart = b.chart";
                    var tSec = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect", sql, 7);

                    // 補查跨科原主治醫師姓名（若不在目前科別的 doctorNameMap 中）
                    var missingDrs = new HashSet<string>();
                    foreach (var r in tSec.Rows)
                    {
                        foreach (var dk in new[] { "a_dr1", "a_dr2", "a_dr3", "a_dr4" })
                        {
                            string dc = Get(r, dk);
                            if (IsValidDrCode(dc) && (doctorNameMap == null || !doctorNameMap.ContainsKey(dc)))
                                missingDrs.Add(dc);
                        }
                    }
                    if (missingDrs.Count > 0 && doctorNameMap != null)
                    {
                        try
                        {
                            var qList = new List<string>();
                            foreach (var dc in missingDrs) qList.Add("'" + dc + "'");
                            var tEmp = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                                "select emp_no, emp_nam from psepbdat where emp_no in (" + string.Join(",", qList.ToArray()) + ")", 7);
                            foreach (var er in tEmp.Rows)
                            {
                                string eno = Get(er, "emp_no").Trim();
                                string enam = Get(er, "emp_nam").Trim();
                                if (!string.IsNullOrEmpty(eno) && !string.IsNullOrEmpty(enam))
                                    doctorNameMap[eno] = enam;
                            }
                        }
                        catch { }
                    }

                    var targetSet = new HashSet<string>(targetDrNums);
                    foreach (var r in tSec.Rows)
                    {
                        string chartStr = Get(r, "chart");
                        if (string.IsNullOrEmpty(chartStr) || seenCharts.Contains(chartStr)) continue;
                        string room = Get(r, "room");
                        if (room.StartsWith("EPD", StringComparison.OrdinalIgnoreCase)) continue;

                        string dr1 = Get(r, "a_dr1");
                        bool hitPrimary = targetSet.Contains(dr1);
                        seenCharts.Add(chartStr);
                        list.Add(BuildInpatientItem(moServer, r, doctorNameMap, !hitPrimary));
                    }
                }
                catch { }
            }

            return list;
        }

        public static Dictionary<string, object> QueryPatientDetail(string moServer, int chart, int vsn, string idNo, Dictionary<string, string> doctorNameMap = null)
        {
            var result = new Dictionary<string, object>();

            // 1. Problem List (POMR)
            var problems = QueryPomrProblems(moServer, chart, vsn, false);
            result["diagnosis"] = string.Join("；", problems);
            result["problems"] = problems;

            // 2. Current Active Medications (map_no 9000~9999, tsc == 1)
            var meds = new List<Dictionary<string, object>>();
            if (vsn > 0)
            {
                try
                {
                    object[] pDug = new object[]
                    {
                        new object[] { "vsn", vsn, 3, 1, 0, 0, 0 },
                        new object[] { "map_no1", (short)9000, 2, 1, 0, 0, 0 },
                        new object[] { "map_no2", (short)9999, 2, 1, 0, 0, 0 }
                    };
                    var tDug = GetTable(moServer, MOQRY_CLSID, "dspDugList", pDug, 7);
                    foreach (var r in tDug.Rows)
                    {
                        if (Get(r, "tsc") != "1") continue;
                        string dose = (Get(r, "dos_qty") + " " + Get(r, "dos_unt")).Trim();
                        var med = new Dictionary<string, object>();
                        med["id"] = "his-med-" + Get(r, "ord_no") + "-" + Get(r, "chg_cod");
                        med["name"] = Get(r, "nam");
                        med["dose"] = dose;
                        med["frequency"] = Get(r, "usg");
                        med["startDate"] = FormatIsoDate(Get(r, "pre_dat"));
                        EnrichMedFields(med, r, doctorNameMap);
                        meds.Add(med);
                    }
                }
                catch { }
            }
            result["medications"] = meds;
            result["allergies"] = QueryPatientAllergies(chart, idNo);

            // 3. Lab Tests (CBC + BIO + SER + BLD/Coag + URI + Stool within 90 days)
            string rptSrv = FindWorkingRptServer(moServer);
            result["labTests"] = QueryAllLabTests(rptSrv, chart, idNo, 90);

            // 4. Examinations (within 180 days)
            var exams = new List<Dictionary<string, object>>();
            try
            {
                object[] pEx = new object[]
                {
                    new object[] { "chart", chart, 3, 1, 0, 0, 0 },
                    new object[] { "exe_dat", DateTime.Today.AddDays(-180), 9, 1, 0, 0, 0 }
                };
                var tEx = GetTable(moServer, MORPT_CLSID, "dspRptList", pEx, 7);
                int textFetches = 0;
                foreach (var r in tEx.Rows)
                {
                    string ordNoStr = Get(r, "ord_no");
                    string chgNam = Get(r, "chg_nam");
                    string catNam = Get(r, "nam");
                    string name = !string.IsNullOrEmpty(chgNam) ? chgNam : catNam;
                    if (string.IsNullOrEmpty(name)) continue;

                    string exeDate = FormatIsoDate(Get(r, "exe_dat"));
                    string rptDate = FormatIsoDate(Get(r, "rpt_dat"));
                    bool hasReport = !string.IsNullOrEmpty(rptDate);
                    string finding = "";

                    // Try fetching report text for up to 6 recent reported exams (reuse one COM instance)
                    int ordNoInt;
                    if (hasReport && textFetches < 6 && int.TryParse(ordNoStr, out ordNoInt))
                    {
                        textFetches++;
                        try
                        {
                            object[] pTxt = new object[] { new object[] { "ord_no", ordNoInt, 3, 1, 0, 0, 0 } };
                            var tTxt = GetTable(moServer, MORPT_CLSID, "dspRptText", pTxt, 7);
                            if (tTxt.Rows.Count > 0)
                            {
                                var tr = tTxt.Rows[0];
                                string rpt = Get(tr, "rpt");
                                string ass = Get(tr, "ass");
                                string cmt = Get(tr, "cmt");
                                string rawFinding = !string.IsNullOrEmpty(rpt) ? rpt : (!string.IsNullOrEmpty(ass) ? ass : cmt);
                                finding = StripRtfToPlainText(rawFinding);
                            }
                        }
                        catch { }
                    }

                    var ex = new Dictionary<string, object>();
                    ex["id"] = "his-exm-" + ordNoStr;
                    ex["name"] = name;
                    ex["orderedDate"] = !string.IsNullOrEmpty(exeDate) ? exeDate : rptDate;
                    ex["status"] = hasReport ? "resulted" : "pending";
                    if (!string.IsNullOrEmpty(finding)) ex["finding"] = finding;
                    exams.Add(ex);
                }
            }
            catch { }
            result["examinations"] = exams;

            // 5. Nursing Vital Signs & Drain Output (NP21)
            try
            {
                var nursing = QueryNursingVitalsAndDrain(chart, vsn);
                if (nursing.Count > 0) result["nursing"] = nursing;
            }
            catch { }

            return result;
        }

        public static string FindWorkingOsServer(string excludeHost = "")
        {
            lock (_osLock)
            {
                if (!string.IsNullOrEmpty(_cachedOsServer) && !string.Equals(_cachedOsServer, excludeHost, StringComparison.OrdinalIgnoreCase))
                    return _cachedOsServer;
            }
            string[] candidates = new[] { "wctapd1.sltung.com.tw", "wctapd4.sltung.com.tw", "wctapd2.sltung.com.tw", "wctapb2.sltung.com.tw" };
            foreach (var c in candidates)
            {
                if (string.Equals(c, excludeHost, StringComparison.OrdinalIgnoreCase)) continue;
                if (!IsPort135Open(c, 600)) continue;
                bool ok = false;
                var done = new System.Threading.ManualResetEvent(false);
                int owners = 2;
                var th = new System.Threading.Thread(() =>
                {
                    try
                    {
                        var t = GetTableCoreOnce(c, OSQRY_CLSID, "dspSelect", "select first 1 tabname from systables", null, 7);
                        if (t != null) ok = true;
                    }
                    catch { }
                    finally
                    {
                        try { done.Set(); } catch { }
                        if (System.Threading.Interlocked.Decrement(ref owners) == 0) done.Dispose();
                    }
                });
                th.IsBackground = true;
                th.SetApartmentState(System.Threading.ApartmentState.MTA);
                th.Start();
                done.WaitOne(3500);
                if (System.Threading.Interlocked.Decrement(ref owners) == 0) done.Dispose();
                if (ok)
                {
                    lock (_osLock) { _cachedOsServer = c; }
                    return c;
                }
            }
            return "wctapd1.sltung.com.tw";
        }

        private static string ParseVisitNoDate(string visitNo)
        {
            string v = (visitNo ?? "").Trim().TrimEnd('.');
            if (v.Length < 7) return "";
            int rocYr, mo, dy;
            if (int.TryParse(v.Substring(0, 3), out rocYr) &&
                int.TryParse(v.Substring(3, 2), out mo) &&
                int.TryParse(v.Substring(5, 2), out dy) &&
                mo >= 1 && mo <= 12 && dy >= 1 && dy <= 31)
            {
                return (rocYr + 1911).ToString("0000", CultureInfo.InvariantCulture) + "-" +
                       mo.ToString("00", CultureInfo.InvariantCulture) + "-" +
                       dy.ToString("00", CultureInfo.InvariantCulture);
            }
            return "";
        }

        private static bool IsBoilerplateSoapLine(string line)
        {
            if (string.IsNullOrWhiteSpace(line)) return true;
            string s = line.Trim();

            // Fever / TOCC / Fall / Pain 0 / Re-visit vital screening
            if (System.Text.RegularExpressions.Regex.IsMatch(s, @"^\[N\]\s*24\s*hr內發燒", System.Text.RegularExpressions.RegexOptions.IgnoreCase)) return true;
            if (System.Text.RegularExpressions.Regex.IsMatch(s, @"^\[N\]\s*7\s*天內發燒")) return true;
            if (System.Text.RegularExpressions.Regex.IsMatch(s, @"^三個月內旅遊地點\s*[:：]\s*(無|N|none|$)", System.Text.RegularExpressions.RegexOptions.IgnoreCase)) return true;
            if (System.Text.RegularExpressions.Regex.IsMatch(s, @"^PAIN\s*SCORE\s*[:：]\s*\[\s*0?\s*\]", System.Text.RegularExpressions.RegexOptions.IgnoreCase)) return true;
            if (System.Text.RegularExpressions.Regex.IsMatch(s, @"^\[[NY]\]\s*高危險性跌倒")) return true;
            if (System.Text.RegularExpressions.Regex.IsMatch(s, @"^(超過\d+天)?複診評估\s*[:：]")) return true;
            if (System.Text.RegularExpressions.Regex.IsMatch(s, @"^(初診評估|護理評估)\s*[:：]")) return true;

            // Standard OPD/ER disposition / education / transportation templates
            if (System.Text.RegularExpressions.Regex.IsMatch(s, @"^Diagnostic\s*[:：]\s*(檢驗|影像檢查|檢驗、影像檢查|無|$)", System.Text.RegularExpressions.RegexOptions.IgnoreCase)) return true;
            if (System.Text.RegularExpressions.Regex.IsMatch(s, @"^Therapeutic\s*[:：]\s*(門診追蹤|治療|解釋疾病|藥物使用|無|$)", System.Text.RegularExpressions.RegexOptions.IgnoreCase)) return true;
            if (System.Text.RegularExpressions.Regex.IsMatch(s, @"^Education\s*[:：]\s*(解釋疾病|藥物說明|衛教|無|$)", System.Text.RegularExpressions.RegexOptions.IgnoreCase)) return true;
            if (System.Text.RegularExpressions.Regex.IsMatch(s, @"^Transportation\s*[:：]", System.Text.RegularExpressions.RegexOptions.IgnoreCase)) return true;
            if (System.Text.RegularExpressions.Regex.IsMatch(s, @"^是否救護車接送\s*\[N\]")) return true;
            if (System.Text.RegularExpressions.Regex.IsMatch(s, @"^(TOCC|旅遊史|職業別|接觸史|群聚史)\s*[:：]\s*(無|N|\[N\])", System.Text.RegularExpressions.RegexOptions.IgnoreCase)) return true;
            if (System.Text.RegularExpressions.Regex.IsMatch(s, @"^(營養|功能|認知|跌倒|憂鬱)評估\s*[:：]")) return true;
            if (System.Text.RegularExpressions.Regex.IsMatch(s, @"^Informant\s*[:：]\s*patient\s*$", System.Text.RegularExpressions.RegexOptions.IgnoreCase)) return true;
            if (s == "無" || s == "-" || s.Equals("nil", StringComparison.OrdinalIgnoreCase) || s.Equals("none", StringComparison.OrdinalIgnoreCase)) return true;

            return false;
        }

        private static string CleanOpdSoapText(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return "";
            string text = raw.Replace("\r\n", "\n").Replace('\r', '\n');

            // Remove embedded screening XML blocks like <護理營養篩檢表>...</護理營養篩檢表>
            text = System.Text.RegularExpressions.Regex.Replace(text, @"<護理營養篩檢表>[\s\S]*?</護理營養篩檢表>", "", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
            text = System.Text.RegularExpressions.Regex.Replace(text, @"<[^>]{2,20}篩檢[^>]*>[\s\S]*?</[^>]{2,20}篩檢[^>]*>", "", System.Text.RegularExpressions.RegexOptions.IgnoreCase);

            var outLines = new List<string>();
            foreach (var ln in text.Split('\n'))
            {
                string trimmed = ln.Trim();
                // Strip inline negative travel history suffix if paired with [Y] fever
                trimmed = System.Text.RegularExpressions.Regex.Replace(trimmed, @"\s*三個月內旅遊地點\s*[:：]\s*無\s*", " ").Trim();
                if (IsBoilerplateSoapLine(trimmed)) continue;
                outLines.Add(trimmed);
            }
            return string.Join("\n", outLines).Trim();
        }

        private static string CleanErSoapText(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return "";
            string text = raw.Replace("\r\n", "\n").Replace('\r', '\n');

            // Strip embedded image placeholders: ■★■C639328469940904239.png■★■ (trailing ■ optional)
            text = System.Text.RegularExpressions.Regex.Replace(text, @"■★■[^■\n]+■★■?", "");
            // Resolve ER choice widgets: ■┌■selected■,opt1,opt2┘■ -> selected
            text = System.Text.RegularExpressions.Regex.Replace(text, @"■┌■([^■┘]+)■[^┘]*┘■?", "$1");
            // Resolve 《■selected■,》 -> selected, (preserve comma+space before next token)
            text = System.Text.RegularExpressions.Regex.Replace(text, @"《■([^■》]+)■,?》\s*", "$1, ");
            // Remove empty section labels like ■【Abrasion:】■ or 【,】
            text = System.Text.RegularExpressions.Regex.Replace(text, @"■?【\s*[A-Za-z0-9\s/]*[:：,]\s*】■?", "");
            // Unwrap remaining ■【text】■ -> text
            text = System.Text.RegularExpressions.Regex.Replace(text, @"■?【([^】]+)】■?", "$1");
            // Strip remaining template box characters
            text = text.Replace("■", "").Replace("┌", "").Replace("┘", "").Replace("《", "").Replace("》", "").Replace("★", "");

            var outLines = new List<string>();
            foreach (var ln in text.Split('\n'))
            {
                string trimmed = System.Text.RegularExpressions.Regex.Replace(ln, @"[ \t]{2,}", " ").Trim();
                if (IsBoilerplateSoapLine(trimmed)) continue;
                outLines.Add(trimmed);
            }
            return string.Join("\n", outLines).Trim();
        }

        private static bool IsBoilerplateOsOrder(string code, string name, int mapNo)
        {
            string c = (code ?? "").Trim().ToUpperInvariant();
            string n = (name ?? "").Trim();
            if (string.IsNullOrEmpty(n)) return true;
            // Always keep OP (手術通知) and ADMIS (住院通知) regardless of map_no
            if (c == "OP" || c == "ADMIS" ||
                n.IndexOf("手術通知", StringComparison.Ordinal) >= 0 ||
                n.IndexOf("住院通知", StringComparison.Ordinal) >= 0)
                return false;
            if (mapNo <= 0) return true;
            if (c == "PFE" || c == "PFEFR" || c == "PFEPACU" || c == "LONGD" ||
                c == "3800" || c == "3801" || c == "0100513" || c == "0100502" || c == "0100525" || c == "0000501")
                return true;
            if (n.IndexOf("門急診衛教", StringComparison.Ordinal) >= 0 ||
                n.IndexOf("慢性病連續處方箋", StringComparison.Ordinal) >= 0 ||
                n.IndexOf("身障鑑定", StringComparison.Ordinal) >= 0 ||
                n.IndexOf("急診留觀指引", StringComparison.Ordinal) >= 0 ||
                n.IndexOf("急診留觀結束", StringComparison.Ordinal) >= 0 ||
                n.IndexOf("運送等級判定", StringComparison.Ordinal) >= 0)
                return true;
            return false;
        }

        public static List<Dictionary<string, object>> QueryOs21Records(string moServer, int chart, int limit, int daysBack, Dictionary<string, string> doctorNameMap)
        {
            var results = new List<Dictionary<string, object>>();
            if (chart <= 0) return results;
            if (limit <= 0) limit = 8;
            if (string.IsNullOrEmpty(moServer)) moServer = FindWorkingMoServer("");

            // 1. Fetch OPD & ER visit list via MORPT.dspOsAndEo
            object[] pVis = new object[]
            {
                new object[] { "chart1", chart, 3, 1, 0, 0, 0 },
                new object[] { "chart2", chart, 3, 1, 0, 0, 0 }
            };
            var tVis = GetTable(moServer, MORPT_CLSID, "dspOsAndEo", pVis, 7);
            if (tVis.Rows.Count == 0) return results;

            string minDateStr = daysBack > 0
                ? DateTime.Today.AddDays(-daysBack).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)
                : "";

            var candidates = new List<Dictionary<string, object>>();
            var opdOrderNos = new List<int>();
            var erVsnStrs = new List<string>();

            foreach (var r in tVis.Rows)
            {
                string visitNo = Get(r, "visit_no").TrimEnd('.');
                string date = ParseVisitNoDate(visitNo);
                if (!string.IsNullOrEmpty(minDateStr) && !string.IsNullOrEmpty(date) && string.Compare(date, minDateStr, StringComparison.Ordinal) < 0)
                    continue;

                string dept = Get(r, "nam_a");
                string room = Get(r, "room");
                string drCode = Get(r, "doctor");
                string drName = (doctorNameMap != null && doctorNameMap.ContainsKey(drCode)) ? doctorNameMap[drCode] : drCode;
                int vsn = 0, orderNo = 0;
                int.TryParse(Get(r, "vsn"), out vsn);
                int.TryParse(Get(r, "order_no"), out orderNo);

                bool isEr = (orderNo <= 0) || (room == "199") || dept.StartsWith("急", StringComparison.Ordinal);
                var c = new Dictionary<string, object>();
                c["visitNo"] = visitNo;
                c["date"] = date;
                c["type"] = isEr ? "ER" : "OPD";
                c["dept"] = dept;
                c["doctor"] = drName;
                c["vsn"] = vsn;
                c["orderNo"] = orderNo;
                candidates.Add(c);

                if (isEr && vsn > 0)
                {
                    string vs = vsn.ToString(CultureInfo.InvariantCulture);
                    if (!erVsnStrs.Contains(vs)) erVsnStrs.Add(vs);
                }
                else if (!isEr && orderNo > 0)
                {
                    if (!opdOrderNos.Contains(orderNo)) opdOrderNos.Add(orderNo);
                }
                if (candidates.Count >= limit * 2) break;
            }

            if (candidates.Count == 0) return results;

            // 2. Batch-fetch S & O from OS21 server (wctapd1 / wctapd4)
            string osSrv = FindWorkingOsServer();
            var opdSubMap = new Dictionary<int, string>();
            var opdObjMap = new Dictionary<int, string>();
            var opdFlagsMap = new Dictionary<int, List<string>>();
            var erSubMap = new Dictionary<string, string>();
            var erObjMap = new Dictionary<string, string>();

            if (opdOrderNos.Count > 0)
            {
                string inClause = string.Join(",", opdOrderNos.ConvertAll(x => x.ToString(CultureInfo.InvariantCulture)).ToArray());
                try
                {
                    var tSub = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect", "select order_no, txt from ossub where order_no in (" + inClause + ")", 7);
                    foreach (var r in tSub.Rows)
                    {
                        int ono;
                        if (int.TryParse(Get(r, "order_no"), out ono))
                            opdSubMap[ono] = CleanOpdSoapText(Get(r, "txt"));
                    }
                }
                catch { }
                try
                {
                    var tObj = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect", "select order_no, txt from osobj where order_no in (" + inClause + ")", 7);
                    foreach (var r in tObj.Rows)
                    {
                        int ono;
                        if (int.TryParse(Get(r, "order_no"), out ono))
                            opdObjMap[ono] = CleanOpdSoapText(Get(r, "txt"));
                    }
                }
                catch { }
                try
                {
                    var tFlg = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect", "select order_no, item_cod from ositem where order_no in (" + inClause + ") and item_cod in ('OP', 'ADMIS')", 7);
                    foreach (var r in tFlg.Rows)
                    {
                        int ono;
                        string ic = Get(r, "item_cod").Trim().ToUpperInvariant();
                        if (int.TryParse(Get(r, "order_no"), out ono) && !string.IsNullOrEmpty(ic))
                        {
                            if (!opdFlagsMap.ContainsKey(ono)) opdFlagsMap[ono] = new List<string>();
                            if (!opdFlagsMap[ono].Contains(ic)) opdFlagsMap[ono].Add(ic);
                        }
                    }
                }
                catch { }
            }

            if (erVsnStrs.Count > 0)
            {
                string inClause = string.Join(",", erVsnStrs.ConvertAll(x => "'" + x.Replace("'", "") + "'").ToArray());
                try
                {
                    var tErS = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                        "select avisitno, aordertimes, cast(achiefcomplaint as char(800)) as cc, cast(apresentillness as char(1500)) as pi from eosoerptsubject where avisitno in (" + inClause + ") order by aordertimes", 7);
                    foreach (var r in tErS.Rows)
                    {
                        string av = Get(r, "avisitno");
                        string cc = CleanErSoapText(Get(r, "cc"));
                        string pi = CleanErSoapText(Get(r, "pi"));
                        string combined = (!string.IsNullOrEmpty(cc) && !string.IsNullOrEmpty(pi)) ? (cc + "\n" + pi) : (!string.IsNullOrEmpty(cc) ? cc : pi);
                        if (!string.IsNullOrEmpty(combined))
                            erSubMap[av] = erSubMap.ContainsKey(av) ? (erSubMap[av] + "\n" + combined) : combined;
                    }
                }
                catch { }
                try
                {
                    var tErO = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                        "select avisitno, aordertimes, cast(atitle as char(100)) as tt, cast(acontent as char(800)) as ct from eosoerptobject where avisitno in (" + inClause + ") order by aordertimes", 7);
                    var erObjParts = new Dictionary<string, List<string>>();
                    foreach (var r in tErO.Rows)
                    {
                        string av = Get(r, "avisitno");
                        string tt = Get(r, "tt").Trim();
                        string ct = CleanErSoapText(Get(r, "ct"));
                        if (string.IsNullOrEmpty(ct)) continue;
                        string flat = System.Text.RegularExpressions.Regex.Replace(ct, @"\s*\n+\s*", "; ");
                        string entry = string.IsNullOrEmpty(tt) ? flat : (tt + ": " + flat);
                        if (!erObjParts.ContainsKey(av)) erObjParts[av] = new List<string>();
                        if (!erObjParts[av].Contains(entry)) erObjParts[av].Add(entry);
                    }
                    foreach (var kv in erObjParts)
                        erObjMap[kv.Key] = string.Join("\n", kv.Value);
                }
                catch { }
            }

            // 3. Attach orders (medications + procedures/exams) via MOQRY.dspOrderList and keep only useful visits
            foreach (var c in candidates)
            {
                if (results.Count >= limit) break;
                int vsn = (int)c["vsn"];
                int orderNo = (int)c["orderNo"];
                string vType = (string)c["type"];
                string dateStr = (string)c["date"];

                string subj = "";
                string obj = "";
                if (vType == "ER")
                {
                    string vs = vsn.ToString(CultureInfo.InvariantCulture);
                    if (erSubMap.ContainsKey(vs)) subj = erSubMap[vs];
                    if (erObjMap.ContainsKey(vs)) obj = erObjMap[vs];
                }
                else
                {
                    if (opdSubMap.ContainsKey(orderNo)) subj = opdSubMap[orderNo];
                    if (opdObjMap.ContainsKey(orderNo)) obj = opdObjMap[orderNo];
                }

                var meds = new List<Dictionary<string, object>>();
                var procs = new List<Dictionary<string, object>>();
                var seenMeds = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                var seenProcs = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

                if (vsn > 0)
                {
                    try
                    {
                        DateTime vd;
                        if (!DateTime.TryParseExact(dateStr, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out vd))
                            vd = DateTime.Today;
                        object[] pOrd = new object[]
                        {
                            new object[] { "vsn", vsn, 3, 1, 0, 0, 0 },
                            new object[] { "pre_dat1", vd.AddDays(-2), 9, 1, 0, 0, 0 },
                            new object[] { "pre_dat2", vd.AddDays(7), 9, 1, 0, 0, 0 }
                        };
                        var tOrd = GetTable(moServer, MOQRY_CLSID, "dspOrderList", pOrd, 7);
                        foreach (var r in tOrd.Rows)
                        {
                            int mapNo = 0;
                            int.TryParse(Get(r, "map_no"), out mapNo);
                            string code = Get(r, "chg_cod");
                            string nam = Get(r, "nam").Trim();
                            string adv = Get(r, "adv").Trim();
                            if (string.IsNullOrEmpty(nam)) continue;
                            if (IsBoilerplateOsOrder(code, nam, mapNo)) continue;

                            if (mapNo >= 9000 && mapNo <= 9999)
                            {
                                string dose = (Get(r, "dos_qty") + " " + Get(r, "dos_unt")).Trim();
                                string usg = Get(r, "usg");
                                string key = nam + "|" + usg;
                                if (seenMeds.Contains(key)) continue;
                                seenMeds.Add(key);
                                var m = new Dictionary<string, object>();
                                m["name"] = nam;
                                if (!string.IsNullOrEmpty(dose)) m["dose"] = dose;
                                if (!string.IsNullOrEmpty(usg)) m["frequency"] = usg;
                                EnrichMedFields(m, r, null);
                                meds.Add(m);
                            }
                            else
                            {
                                string key = nam + "|" + adv;
                                if (seenProcs.Contains(key)) continue;
                                seenProcs.Add(key);
                                var pr = new Dictionary<string, object>();
                                pr["name"] = nam;
                                if (!string.IsNullOrEmpty(code)) pr["code"] = code;
                                if (!string.IsNullOrEmpty(adv)) pr["note"] = adv;
                                procs.Add(pr);
                            }
                        }
                    }
                    catch { }
                }

                // Append OP (安排手術) / ADMIS (安排住院) from ositem if not already in procs
                if (vType == "OPD" && orderNo > 0 && opdFlagsMap.ContainsKey(orderNo))
                {
                    foreach (var ic in opdFlagsMap[orderNo])
                    {
                        string lbl = (ic == "OP") ? "安排手術 (OP)" : "安排住院 (ADMIS)";
                        if (!seenProcs.Contains(lbl + "|"))
                        {
                            seenProcs.Add(lbl + "|");
                            procs.Insert(0, new Dictionary<string, object> { { "name", lbl }, { "code", ic } });
                        }
                    }
                }

                // Only include visits that have actual clinical content
                if (string.IsNullOrEmpty(subj) && string.IsNullOrEmpty(obj) && meds.Count == 0 && procs.Count == 0)
                    continue;

                var item = new Dictionary<string, object>();
                item["date"] = dateStr;
                item["type"] = vType;
                item["dept"] = c["dept"];
                item["doctor"] = c["doctor"];
                item["visitNo"] = c["visitNo"];
                if (!string.IsNullOrEmpty(subj)) item["subjective"] = subj;
                if (!string.IsNullOrEmpty(obj)) item["objective"] = obj;
                if (procs.Count > 0) item["procedures"] = procs;
                if (meds.Count > 0) item["medications"] = meds;
                results.Add(item);
            }

            return results;
        }

        public static Dictionary<string, object> QueryPatientBasicInfo(int chart)
        {
            var info = new Dictionary<string, object>();
            if (chart == 0) return info;   // 負數是院內的測試病人
            try
            {
                string osSrv = FindWorkingOsServer();
                var t = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                    "select first 1 chart, nam, id_no, sex, born_yy, born_mmdd from mrpbd1 where chart = " + chart.ToString(CultureInfo.InvariantCulture), 7);
                if (t.Rows.Count > 0)
                {
                    var r = t.Rows[0];
                    string sexRaw = Get(r, "sex");
                    info["chartNumber"] = chart.ToString(CultureInfo.InvariantCulture);
                    info["name"] = Get(r, "nam");
                    info["idNo"] = Get(r, "id_no");
                    info["gender"] = (sexRaw == "1") ? "Male" : (sexRaw == "2" ? "Female" : "Other");
                    info["age"] = CalcAgeFromRoc(Get(r, "born_yy"), Get(r, "born_mmdd"));
                }
            }
            catch { }
            return info;
        }

        public static Dictionary<string, object> QueryPatientByIdNo(string idNo)
        {
            var info = new Dictionary<string, object>();
            if (string.IsNullOrWhiteSpace(idNo)) return info;
            string clean = idNo.Trim().ToUpperInvariant();
            if (clean.Length < 6 || clean.Length > 15) return info;
            for (int i = 0; i < clean.Length; i++)
            {
                char ch = clean[i];
                if (!((ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9'))) return info;
            }
            try
            {
                string osSrv = FindWorkingOsServer();
                var t = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                    "select first 1 chart, nam, id_no, sex, born_yy, born_mmdd from mrpbd1 where id_no = '" + clean + "'", 7);
                if (t.Rows.Count > 0)
                {
                    var r = t.Rows[0];
                    string sexRaw = Get(r, "sex");
                    info["chartNumber"] = Get(r, "chart").Trim();
                    info["name"] = Get(r, "nam");
                    info["idNo"] = Get(r, "id_no");
                    info["gender"] = (sexRaw == "1") ? "Male" : (sexRaw == "2" ? "Female" : "Other");
                    info["age"] = CalcAgeFromRoc(Get(r, "born_yy"), Get(r, "born_mmdd"));
                }
            }
            catch { }
            return info;
        }

        public static Dictionary<string, object> QueryPatientTimeline(
            string moServer,
            int chart,
            int limit,
            Dictionary<string, string> doctorNameMap,
            Dictionary<string, string> divisionNameMap)
        {
            if (limit <= 0) limit = 30;
            if (string.IsNullOrEmpty(moServer)) moServer = FindWorkingMoServer("");
            string osSrv = FindWorkingOsServer();

            var patient = QueryPatientBasicInfo(chart);
            var items = new List<Dictionary<string, object>>();
            var erVsns = new HashSet<int>();

            // 1. OPD & ER visits via MORPT.dspOsAndEo
            try
            {
                object[] pVis = new object[]
                {
                    new object[] { "chart1", chart, 3, 1, 0, 0, 0 },
                    new object[] { "chart2", chart, 3, 1, 0, 0, 0 }
                };
                var tVis = GetTable(moServer, MORPT_CLSID, "dspOsAndEo", pVis, 7);
                int osCount = 0;
                foreach (var r in tVis.Rows)
                {
                    if (osCount >= limit) break;
                    string visitNo = Get(r, "visit_no").TrimEnd('.');
                    string date = ParseVisitNoDate(visitNo);
                    if (string.IsNullOrEmpty(date)) continue;

                    string dept = Get(r, "nam_a");
                    string divCode = Get(r, "division_md");
                    string room = Get(r, "room");
                    string drCode = Get(r, "doctor");
                    string drName = (doctorNameMap != null && doctorNameMap.ContainsKey(drCode)) ? doctorNameMap[drCode] : drCode;
                    int vsn = 0, orderNo = 0;
                    int.TryParse(Get(r, "vsn"), out vsn);
                    int.TryParse(Get(r, "order_no"), out orderNo);

                    bool isEr = (orderNo <= 0) || (room == "199") || dept.StartsWith("急", StringComparison.Ordinal);
                    if (isEr && vsn > 0) erVsns.Add(vsn);

                    var it = new Dictionary<string, object>();
                    it["id"] = (isEr ? "er-" : "opd-") + (vsn > 0 ? vsn.ToString(CultureInfo.InvariantCulture) : visitNo);
                    it["type"] = isEr ? "ER" : "OPD";
                    it["date"] = date;
                    it["endDate"] = date;
                    it["vsn"] = vsn;
                    it["orderNo"] = orderNo;
                    it["visitNo"] = visitNo;
                    it["division"] = divCode;
                    it["dept"] = dept;
                    it["doctor"] = drName;
                    items.Add(it);
                    osCount++;
                }
            }
            catch { }

            // 2. Inpatient stays via bmptbd + outer mrvcsn
            try
            {
                string sql = "select first " + Math.Min(limit, 30).ToString(CultureInfo.InvariantCulture) +
                    " b.visit_no, b.admit_dat, b.tp_dat, b.division, b.a_dr1, b.room, b.bed, b.diag1, b.diag2, b.diag3, b.discha_sts, m.vsn" +
                    " from bmptbd b, outer mrvcsn m" +
                    " where b.chart = " + chart.ToString(CultureInfo.InvariantCulture) +
                    " and m.chart = b.chart and m.visit_no = b.visit_no" +
                    " order by b.admit_dat desc";
                var tBm = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect", sql, 7);
                foreach (var r in tBm.Rows)
                {
                    string room = Get(r, "room");
                    string bed = Get(r, "bed");
                    string visitNo = Get(r, "visit_no").TrimEnd('.');
                    int vsn = 0;
                    int.TryParse(Get(r, "vsn"), out vsn);

                    // Skip ER observation beds already represented in ER visits
                    if (room.StartsWith("EPD", StringComparison.OrdinalIgnoreCase) || (vsn > 0 && erVsns.Contains(vsn)))
                        continue;

                    string admitDate = FormatIsoDate(Get(r, "admit_dat"));
                    string dischSts = Get(r, "discha_sts").Trim();
                    bool isCurrent = string.IsNullOrEmpty(dischSts);
                    string dischDate = isCurrent ? "" : FormatIsoDate(Get(r, "tp_dat"));
                    string divCode = Get(r, "division");
                    string dept = (divisionNameMap != null && divisionNameMap.ContainsKey(divCode)) ? divisionNameMap[divCode] : divCode;
                    string drCode = Get(r, "a_dr1");
                    string drName = (doctorNameMap != null && doctorNameMap.ContainsKey(drCode)) ? doctorNameMap[drCode] : drCode;
                    string bedStr = string.IsNullOrEmpty(bed) ? room : (room + "-" + bed);

                    var diags = new List<string>();
                    foreach (var dk in new[] { "diag1", "diag2", "diag3" })
                    {
                        var dv = Get(r, dk);
                        if (!string.IsNullOrEmpty(dv)) diags.Add(dv);
                    }
                    var pomr = QueryPomrProblems(moServer, chart, vsn, true);
                    var problems = (pomr.Count > 0) ? pomr : TranslateIcd10Items(diags);

                    var it = new Dictionary<string, object>();
                    it["id"] = "ipd-" + (vsn > 0 ? vsn.ToString(CultureInfo.InvariantCulture) : visitNo);
                    it["type"] = "IPD";
                    it["date"] = admitDate;
                    it["endDate"] = dischDate;
                    it["isCurrent"] = isCurrent;
                    it["vsn"] = vsn;
                    it["orderNo"] = 0;
                    it["visitNo"] = visitNo;
                    it["division"] = divCode;
                    it["dept"] = dept;
                    it["doctor"] = drName;
                    it["bed"] = bedStr;
                    it["problems"] = problems;
                    it["diagnosis"] = problems.Count > 0 ? problems[0] : "";
                    items.Add(it);
                }
            }
            catch { }

            // Sort newest first; IPD before OPD/ER if same date
            items.Sort((a, b) =>
            {
                string da = (a.ContainsKey("date") ? a["date"] : "").ToString();
                string db = (b.ContainsKey("date") ? b["date"] : "").ToString();
                int cmp = string.Compare(db, da, StringComparison.Ordinal);
                if (cmp != 0) return cmp;
                int ta = ((a["type"] ?? "").ToString() == "IPD") ? 0 : 1;
                int tb = ((b["type"] ?? "").ToString() == "IPD") ? 0 : 1;
                return ta.CompareTo(tb);
            });

            if (items.Count > limit) items = items.GetRange(0, limit);

            // 補查非手術科別或未在 doctorNameMap 中的主治醫師姓名（由 psepbdat 批次查詢並快取）
            ResolveMissingDoctorNames(osSrv, items);

            var res = new Dictionary<string, object>();
            res["patient"] = patient;
            res["count"] = items.Count;
            res["items"] = items;
            return res;
        }

        private static readonly object _empNameCacheLock = new object();
        private static readonly Dictionary<string, string> _empNameCache = new Dictionary<string, string>();

        private static void ResolveMissingDoctorNames(string osSrv, List<Dictionary<string, object>> items)
        {
            if (items == null || items.Count == 0 || string.IsNullOrEmpty(osSrv)) return;
            var missing = new HashSet<string>();
            lock (_empNameCacheLock)
            {
                foreach (var it in items)
                {
                    if (!it.ContainsKey("doctor") || it["doctor"] == null) continue;
                    string dr = it["doctor"].ToString().Trim();
                    if (!IsValidDrCode(dr)) continue;
                    string cached;
                    if (_empNameCache.TryGetValue(dr, out cached) && !string.IsNullOrEmpty(cached))
                        it["doctor"] = cached;
                    else
                        missing.Add(dr);
                }
            }
            if (missing.Count == 0) return;
            try
            {
                var qList = new List<string>();
                foreach (var dc in missing) qList.Add("'" + dc + "'");
                var tEmp = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                    "select emp_no, emp_nam from psepbdat where emp_no in (" + string.Join(",", qList.ToArray()) + ")", 7);
                var found = new Dictionary<string, string>();
                foreach (var er in tEmp.Rows)
                {
                    string eno = Get(er, "emp_no").Trim();
                    string enam = Get(er, "emp_nam").Trim();
                    if (!string.IsNullOrEmpty(eno) && !string.IsNullOrEmpty(enam))
                        found[eno] = enam;
                }
                if (found.Count > 0)
                {
                    lock (_empNameCacheLock)
                    {
                        foreach (var kv in found) _empNameCache[kv.Key] = kv.Value;
                    }
                    foreach (var it in items)
                    {
                        if (!it.ContainsKey("doctor") || it["doctor"] == null) continue;
                        string dr = it["doctor"].ToString().Trim();
                        string nm;
                        if (found.TryGetValue(dr, out nm))
                            it["doctor"] = nm;
                    }
                }
            }
            catch { }
        }

        // 就醫期間（前後各多一天）的檢驗；和 QueryAllLabTests 同一份資料，只是多了日期上限
        private static List<Dictionary<string, object>> QueryLabsInRange(string moServer, int chart, string idNo, DateTime startDate, DateTime endDate)
        {
            string from = startDate.Date.AddDays(-1).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            string to = endDate.Date.AddDays(1).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            int days = Math.Max(1, (DateTime.Today - startDate.Date).Days + 1);
            var labs = QueryAllLabTests(FindWorkingRptServer(moServer), chart, idNo, days).FindAll(l =>
            {
                string d = (l["orderedDate"] ?? "").ToString();
                return string.CompareOrdinal(d, from) >= 0 && string.CompareOrdinal(d, to) <= 0;
            });
            foreach (var l in labs) l["date"] = l["orderedDate"];
            return labs;
        }

        private static List<Dictionary<string, object>> QueryExamsInRange(string moServer, int chart, DateTime startDate, DateTime endDate)
        {
            var exams = new List<Dictionary<string, object>>();
            DateTime winStart = startDate.Date.AddDays(-1);
            DateTime winEnd = endDate.Date.AddDays(3);
            string winStartIso = winStart.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            string winEndIso = winEnd.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

            try
            {
                object[] pEx = new object[]
                {
                    new object[] { "chart", chart, 3, 1, 0, 0, 0 },
                    new object[] { "exe_dat", winStart, 9, 1, 0, 0, 0 }
                };
                var tEx = GetTable(moServer, MORPT_CLSID, "dspRptList", pEx, 7);
                int textFetches = 0;
                foreach (var r in tEx.Rows)
                {
                    string exeDate = FormatIsoDate(Get(r, "exe_dat"));
                    string rptDate = FormatIsoDate(Get(r, "rpt_dat"));
                    string dKey = !string.IsNullOrEmpty(exeDate) ? exeDate : rptDate;
                    if (string.IsNullOrEmpty(dKey) || string.Compare(dKey, winStartIso, StringComparison.Ordinal) < 0 || string.Compare(dKey, winEndIso, StringComparison.Ordinal) > 0)
                        continue;

                    string ordNoStr = Get(r, "ord_no");
                    string chgNam = Get(r, "chg_nam");
                    string catNam = Get(r, "nam");
                    string name = !string.IsNullOrEmpty(chgNam) ? chgNam : catNam;
                    if (string.IsNullOrEmpty(name)) continue;

                    bool hasReport = !string.IsNullOrEmpty(rptDate);
                    string finding = "";
                    int ordNoInt;
                    if (hasReport && textFetches < 12 && int.TryParse(ordNoStr, out ordNoInt))
                    {
                        textFetches++;
                        try
                        {
                            object[] pTxt = new object[] { new object[] { "ord_no", ordNoInt, 3, 1, 0, 0, 0 } };
                            var tTxt = GetTable(moServer, MORPT_CLSID, "dspRptText", pTxt, 7);
                            if (tTxt.Rows.Count > 0)
                            {
                                var tr = tTxt.Rows[0];
                                string rpt = Get(tr, "rpt");
                                string ass = Get(tr, "ass");
                                string cmt = Get(tr, "cmt");
                                string rawFinding = !string.IsNullOrEmpty(rpt) ? rpt : (!string.IsNullOrEmpty(ass) ? ass : cmt);
                                finding = StripRtfToPlainText(rawFinding);
                            }
                        }
                        catch { }
                    }

                    var ex = new Dictionary<string, object>();
                    ex["ordNo"] = ordNoStr;
                    ex["name"] = name;
                    ex["date"] = dKey;
                    ex["status"] = hasReport ? "resulted" : "pending";
                    if (!string.IsNullOrEmpty(finding)) ex["finding"] = finding;
                    exams.Add(ex);
                }
            }
            catch { }

            return exams;
        }

        public static List<Dictionary<string, object>> QueryVisitMedicationsOnly(
            string moServer, int vsn, string startStr, string endStr)
        {
            var meds = new List<Dictionary<string, object>>();
            if (vsn <= 0) return meds;
            DateTime startDt;
            if (!DateTime.TryParseExact((startStr ?? "").Trim(), "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out startDt))
                startDt = DateTime.Today;
            DateTime endDt;
            if (!DateTime.TryParseExact((endStr ?? "").Trim(), "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out endDt))
                endDt = startDt;
            if (endDt < startDt) endDt = startDt;

            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            try
            {
                object[] pOrd = new object[]
                {
                    new object[] { "vsn", vsn, 3, 1, 0, 0, 0 },
                    new object[] { "pre_dat1", startDt.AddDays(-1), 9, 1, 0, 0, 0 },
                    new object[] { "pre_dat2", endDt.AddDays(3), 9, 1, 0, 0, 0 }
                };
                var tOrd = GetTable(moServer, MOQRY_CLSID, "dspOrderList", pOrd, 7);
                foreach (var r in tOrd.Rows)
                {
                    int mapNo = 0;
                    int.TryParse(Get(r, "map_no"), out mapNo);
                    if (mapNo < 9000 || mapNo > 9999) continue;
                    string code = Get(r, "chg_cod");
                    string nam = Get(r, "nam").Trim();
                    string adv = Get(r, "adv").Trim();
                    if (string.IsNullOrEmpty(nam)) continue;
                    if (IsBoilerplateOsOrder(code, nam, mapNo)) continue;
                    string dose = (Get(r, "dos_qty") + " " + Get(r, "dos_unt")).Trim();
                    string usg = Get(r, "usg");
                    string route = Get(r, "itm1");
                    string preDat = FormatIsoDate(Get(r, "pre_dat"));
                    string key = nam + "|" + usg;
                    if (seen.Contains(key)) continue;
                    seen.Add(key);
                    var m = new Dictionary<string, object>();
                    m["name"] = nam;
                    if (!string.IsNullOrEmpty(dose)) m["dose"] = dose;
                    if (!string.IsNullOrEmpty(usg)) m["frequency"] = usg;
                    if (!string.IsNullOrEmpty(route)) m["route"] = route;
                    if (!string.IsNullOrEmpty(preDat)) m["date"] = preDat;
                    if (!string.IsNullOrEmpty(adv)) m["note"] = adv;
                    meds.Add(m);
                }
            }
            catch { }
            return meds;
        }

        public static Dictionary<string, object> QueryTimelineVisitDetail(
            string moServer,
            int chart,
            string visitType,
            int vsn,
            int orderNo,
            string idNo,
            string startStr,
            string endStr)
        {
            if (string.IsNullOrEmpty(moServer)) moServer = FindWorkingMoServer("");
            if (string.IsNullOrEmpty(idNo))
            {
                var ptInfo = QueryPatientBasicInfo(chart);
                if (ptInfo.ContainsKey("idNo")) idNo = (ptInfo["idNo"] ?? "").ToString();
            }

            DateTime startDt, endDt;
            if (!DateTime.TryParseExact(startStr ?? "", "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out startDt))
                startDt = DateTime.Today;
            if (string.IsNullOrWhiteSpace(endStr) || !DateTime.TryParseExact(endStr, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out endDt))
                endDt = (visitType == "IPD") ? DateTime.Today : startDt;
            if (endDt < startDt) endDt = startDt;

            var detail = new Dictionary<string, object>();
            detail["type"] = visitType;
            detail["vsn"] = vsn;
            detail["startDate"] = startDt.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            detail["endDate"] = endDt.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

            // 1. Labs & Exams (actual results for this visit/admission period)
            var labs = QueryLabsInRange(moServer, chart, idNo, startDt, endDt);
            var exams = QueryExamsInRange(moServer, chart, startDt, endDt);
            detail["labs"] = labs;
            detail["exams"] = exams;

            var examOrdNos = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var examNames = new List<string>();
            foreach (var ex in exams)
            {
                if (ex.ContainsKey("ordNo")) examOrdNos.Add((ex["ordNo"] ?? "").ToString());
                if (ex.ContainsKey("name")) examNames.Add((ex["name"] ?? "").ToString().ToLowerInvariant());
            }

            // 2. Visit-type specific clinical notes / problems
            if (visitType == "IPD")
            {
                var problems = QueryPomrProblems(moServer, chart, vsn, false);
                detail["problems"] = problems;
            }
            else if (visitType == "ER" && vsn > 0)
            {
                string osSrv = FindWorkingOsServer();
                string vs = vsn.ToString(CultureInfo.InvariantCulture);
                try
                {
                    var tErS = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                        "select aordertimes, cast(achiefcomplaint as char(800)) as cc, cast(apresentillness as char(1500)) as pi from eosoerptsubject where avisitno = '" + vs + "' order by aordertimes", 7);
                    var sParts = new List<string>();
                    foreach (var r in tErS.Rows)
                    {
                        string cc = CleanErSoapText(Get(r, "cc"));
                        string pi = CleanErSoapText(Get(r, "pi"));
                        if (!string.IsNullOrEmpty(cc)) sParts.Add(cc);
                        if (!string.IsNullOrEmpty(pi)) sParts.Add(pi);
                    }
                    if (sParts.Count > 0) detail["subjective"] = string.Join("\n", sParts);
                }
                catch { }
                try
                {
                    var tErO = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                        "select aordertimes, cast(atitle as char(100)) as tt, cast(acontent as char(800)) as ct from eosoerptobject where avisitno = '" + vs + "' order by aordertimes", 7);
                    var oParts = new List<string>();
                    foreach (var r in tErO.Rows)
                    {
                        string tt = Get(r, "tt").Trim();
                        string ct = CleanErSoapText(Get(r, "ct"));
                        if (string.IsNullOrEmpty(ct)) continue;
                        string flat = System.Text.RegularExpressions.Regex.Replace(ct, @"\s*\n+\s*", "; ");
                        string entry = string.IsNullOrEmpty(tt) ? flat : (tt + ": " + flat);
                        if (!oParts.Contains(entry)) oParts.Add(entry);
                    }
                    if (oParts.Count > 0) detail["objective"] = string.Join("\n", oParts);
                }
                catch { }
            }
            else if (visitType == "OPD" && orderNo > 0)
            {
                string osSrv = FindWorkingOsServer();
                string ono = orderNo.ToString(CultureInfo.InvariantCulture);
                try
                {
                    var tSub = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect", "select txt from ossub where order_no = " + ono, 7);
                    if (tSub.Rows.Count > 0)
                    {
                        string s = CleanOpdSoapText(Get(tSub.Rows[0], "txt"));
                        if (!string.IsNullOrEmpty(s)) detail["subjective"] = s;
                    }
                }
                catch { }
                try
                {
                    var tObj = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect", "select txt from osobj where order_no = " + ono, 7);
                    if (tObj.Rows.Count > 0)
                    {
                        string o = CleanOpdSoapText(Get(tObj.Rows[0], "txt"));
                        if (!string.IsNullOrEmpty(o)) detail["objective"] = o;
                    }
                }
                catch { }
            }

            // 3. Medications & Procedures from MOQRY.dspOrderList (deduplicating labs/exams already shown with actual results)
            var meds = new List<Dictionary<string, object>>();
            var procs = new List<Dictionary<string, object>>();
            var seenMeds = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var seenProcs = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            if (vsn > 0)
            {
                try
                {
                    object[] pOrd = new object[]
                    {
                        new object[] { "vsn", vsn, 3, 1, 0, 0, 0 },
                        new object[] { "pre_dat1", startDt.AddDays(-1), 9, 1, 0, 0, 0 },
                        new object[] { "pre_dat2", endDt.AddDays(3), 9, 1, 0, 0, 0 }
                    };
                    var tOrd = GetTable(moServer, MOQRY_CLSID, "dspOrderList", pOrd, 7);
                    foreach (var r in tOrd.Rows)
                    {
                        int mapNo = 0;
                        int.TryParse(Get(r, "map_no"), out mapNo);
                        string code = Get(r, "chg_cod");
                        string nam = Get(r, "nam").Trim();
                        string adv = Get(r, "adv").Trim();
                        string ordNoStr = Get(r, "ord_no");
                        if (string.IsNullOrEmpty(nam)) continue;
                        if (IsBoilerplateOsOrder(code, nam, mapNo)) continue;

                        if (mapNo >= 9000 && mapNo <= 9999)
                        {
                            string dose = (Get(r, "dos_qty") + " " + Get(r, "dos_unt")).Trim();
                            string usg = Get(r, "usg");
                            string preDat = FormatIsoDate(Get(r, "pre_dat"));
                            string tsc = Get(r, "tsc").Trim().ToUpperInvariant();
                            string nrsDat = FormatIsoDate(Get(r, "nrs_dat"));
                            bool hasRealStop = !string.IsNullOrEmpty(nrsDat) && !nrsDat.StartsWith("2999", StringComparison.Ordinal);
                            bool isActive = (tsc == "1") && !hasRealStop;
                            string key = nam + "|" + usg + "|" + (isActive ? "1" : "0");
                            if (seenMeds.Contains(key)) continue;
                            seenMeds.Add(key);
                            var m = new Dictionary<string, object>();
                            m["name"] = nam;
                            if (!string.IsNullOrEmpty(dose)) m["dose"] = dose;
                            if (!string.IsNullOrEmpty(usg)) m["frequency"] = usg;
                            if (!string.IsNullOrEmpty(preDat)) m["date"] = preDat;
                            if (hasRealStop) m["endDate"] = nrsDat;
                            if (!string.IsNullOrEmpty(tsc)) m["tsc"] = tsc;
                            m["active"] = isActive;
                            EnrichMedFields(m, r, null);
                            meds.Add(m);
                        }
                        else
                        {
                            // Skip lab orders (3000-3499) when actual lab results are present
                            if (mapNo >= 3000 && mapNo < 3500 && labs.Count > 0) continue;
                            // Skip exam orders already represented in exams with report/status
                            if (examOrdNos.Contains(ordNoStr)) continue;
                            string namLower = nam.ToLowerInvariant();
                            bool matchedExam = false;
                            foreach (var en in examNames)
                            {
                                if (en == namLower || en.Contains(namLower) || namLower.Contains(en)) { matchedExam = true; break; }
                            }
                            if (matchedExam) continue;

                            string preDat = FormatIsoDate(Get(r, "pre_dat"));
                            string tsc = Get(r, "tsc").Trim().ToUpperInvariant();
                            string nrsDat = FormatIsoDate(Get(r, "nrs_dat"));
                            string exeDat = FormatIsoDate(Get(r, "exe_dat"));
                            bool hasRealStop = (!string.IsNullOrEmpty(nrsDat) && !nrsDat.StartsWith("2999", StringComparison.Ordinal))
                                || (!string.IsNullOrEmpty(exeDat) && !exeDat.StartsWith("2999", StringComparison.Ordinal));
                            bool isActive = (tsc == "1") && !hasRealStop;
                            string key = nam + "|" + adv + "|" + (isActive ? "1" : "0");
                            if (seenProcs.Contains(key)) continue;
                            seenProcs.Add(key);
                            var pr = new Dictionary<string, object>();
                            pr["name"] = nam;
                            if (!string.IsNullOrEmpty(code)) pr["code"] = code;
                            if (!string.IsNullOrEmpty(adv)) pr["note"] = adv;
                            if (!string.IsNullOrEmpty(preDat)) pr["date"] = preDat;
                            if (hasRealStop) pr["endDate"] = !string.IsNullOrEmpty(nrsDat) && !nrsDat.StartsWith("2999", StringComparison.Ordinal) ? nrsDat : exeDat;
                            if (!string.IsNullOrEmpty(tsc)) pr["tsc"] = tsc;
                            pr["active"] = isActive;
                            procs.Add(pr);
                        }
                    }
                }
                catch { }
            }

            detail["medications"] = meds;

            // Also include OP (安排手術) / ADMIS (安排住院) from ositem for OPD visits
            if (visitType == "OPD" && orderNo > 0)
            {
                try
                {
                    string osSrv = FindWorkingOsServer();
                    var tFlg = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                        "select item_cod from ositem where order_no = " + orderNo.ToString(CultureInfo.InvariantCulture) + " and item_cod in ('OP', 'ADMIS')", 7);
                    var added = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                    foreach (var r in tFlg.Rows)
                    {
                        string ic = Get(r, "item_cod").Trim().ToUpperInvariant();
                        if (string.IsNullOrEmpty(ic) || added.Contains(ic)) continue;
                        added.Add(ic);
                        string lbl = (ic == "OP") ? "安排手術 (OP)" : "安排住院 (ADMIS)";
                        procs.Insert(0, new Dictionary<string, object> { { "name", lbl }, { "code", ic } });
                    }
                }
                catch { }
            }

            detail["procedures"] = procs;
            return detail;
        }

        // ==================== MORPT Server Selection & Full Lab Suite ====================
        private static readonly object _rptLock = new object();
        private static string _cachedRptServer = "";

        public static string FindWorkingRptServer(string fallbackMoServer, string excludeHost = "")
        {
            lock (_rptLock)
            {
                if (!string.IsNullOrEmpty(_cachedRptServer) && !string.Equals(_cachedRptServer, excludeHost, StringComparison.OrdinalIgnoreCase))
                    return _cachedRptServer;
            }
            var candidates = new List<string>();
            Action<string> addHost = (h) =>
            {
                string n = NormalizeMoHost(h);
                if (!string.IsNullOrEmpty(n) && !string.Equals(n, excludeHost, StringComparison.OrdinalIgnoreCase) && !candidates.Contains(n))
                    candidates.Add(n);
            };
            // Try known fast MORPT cluster nodes first, then Mosrv.LST, then fallback
            foreach (var h in new[] { "wctapg5.sltung.com.tw", "wctapt5.sltung.com.tw", "wctapd2.sltung.com.tw", "wctapt8.sltung.com.tw", "wctapp9.sltung.com.tw" })
                addHost(h);
            string moLstPath = @"O:\runtime\EXE\Mosrv.LST";
            if (File.Exists(moLstPath))
            {
                foreach (var line in File.ReadAllLines(moLstPath))
                {
                    var s = line.Trim();
                    if (string.IsNullOrEmpty(s) || s.StartsWith(";") || s.StartsWith("#") || s.StartsWith("[")) continue;
                    addHost(s.Split(new[] { ' ', '\t', ',', '=' }, StringSplitOptions.RemoveEmptyEntries)[0]);
                }
            }
            addHost(fallbackMoServer);

            foreach (var srv in candidates)
            {
                if (!IsPort135Open(srv, 600)) continue;
                bool ok = false;
                var done = new System.Threading.ManualResetEvent(false);
                var th = new System.Threading.Thread(() =>
                {
                    try
                    {
                        Type t = Type.GetTypeFromCLSID(MORPT_CLSID, srv, true);
                        object raw = Activator.CreateInstance(t);
                        Marshal.ReleaseComObject(raw);
                        ok = true;
                    }
                    catch { }
                    finally { try { done.Set(); } catch { } }
                });
                th.IsBackground = true;
                th.SetApartmentState(System.Threading.ApartmentState.MTA);
                th.Start();
                done.WaitOne(2500);
                if (ok)
                {
                    lock (_rptLock) { _cachedRptServer = srv; }
                    return srv;
                }
            }
            return fallbackMoServer;
        }

        private static string TrimZeroNum(string s)
        {
            if (string.IsNullOrWhiteSpace(s)) return "";
            double d;
            if (double.TryParse(s.Trim(), NumberStyles.Any, CultureInfo.InvariantCulture, out d))
                return d.ToString("0.####", CultureInfo.InvariantCulture);
            return s.Trim();
        }

        private static void EvaluateLabAbnormal(string val, string lv, string hv, out string refRange, out bool isAbn, out string abnDir)
        {
            string lClean = TrimZeroNum(lv);
            string hClean = TrimZeroNum(hv);
            double lNum, hNum;
            bool hasH = double.TryParse(hClean, NumberStyles.Any, CultureInfo.InvariantCulture, out hNum) && hNum > 0;
            bool hasL = double.TryParse(lClean, NumberStyles.Any, CultureInfo.InvariantCulture, out lNum);
            if (!hasH) hClean = "";
            if (!hasL || (lNum == 0 && !hasH)) lClean = "";

            if (!string.IsNullOrEmpty(lClean) && !string.IsNullOrEmpty(hClean)) refRange = lClean + "-" + hClean;
            else if (!string.IsNullOrEmpty(hClean)) refRange = "<" + hClean;
            else if (!string.IsNullOrEmpty(lClean)) refRange = ">" + lClean;
            else refRange = "";

            isAbn = false;
            abnDir = null;
            if (string.IsNullOrWhiteSpace(val)) return;

            string v = val.Trim();
            int op = 0; // -1 = '<', 1 = '>'
            if (v.StartsWith("<") || v.StartsWith("≦")) { op = -1; v = v.Substring(1).Trim(); }
            else if (v.StartsWith(">") || v.StartsWith("≧")) { op = 1; v = v.Substring(1).Trim(); }

            double vNum;
            if (!double.TryParse(v, NumberStyles.Any, CultureInfo.InvariantCulture, out vNum)) return;

            if (hasH && (vNum > hNum || (op == 1 && vNum >= hNum)))
            {
                isAbn = true;
                abnDir = "H";
            }
            else if (hasL && lNum > 0 && (vNum < lNum || (op == -1 && vNum <= lNum)))
            {
                isAbn = true;
                abnDir = "L";
            }
        }

        private static readonly string[] UrineChemistry = { "Na", "K", "Cl", "Ca", "Mg", "P", "Cr", "BUN", "UA", "Glu", "Alb", "Amylase", "Protein" };

        private static bool LabRx(string s, string pattern)
        {
            return System.Text.RegularExpressions.Regex.IsMatch(s, pattern, System.Text.RegularExpressions.RegexOptions.IgnoreCase);
        }

        // 去掉中文字、造字與常見方法括號，保留英文縮寫；清完是空的，或只剩分不出是哪種病毒的 IgG／IgM，就用原名
        private static string CleanLabName(string s)
        {
            string cleaned = System.Text.RegularExpressions.Regex.Replace(s, @"[\u4e00-\u9fff\u3000-\u303f\uff00-\uffef\ue000-\uf8ff]+", " ");
            cleaned = System.Text.RegularExpressions.Regex.Replace(cleaned, @"\((?:EIA|LIA|CLIA|ECLIA|快速法|[^)]{0,12})\)", " ", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
            cleaned = System.Text.RegularExpressions.Regex.Replace(cleaned, @"\s+", " ").Trim(' ', '-', '/', '(', ')', ',', '、');
            return cleaned.Length == 0 || (s.Contains("病毒") && LabRx(cleaned, @"^Ig[GMA]$")) ? s : cleaned;
        }

        public static string NormalizeLabName(string rawName)
        {
            if (string.IsNullOrWhiteSpace(rawName)) return "";
            string s = rawName.Trim();
            string up = s.ToUpperInvariant();

            // 名稱像、其實不同的項目要先挑出來，不然會被當成血液數值。例子都是院內實際的品項名稱（tung-dr-helper 的 app/tests/lab.ps1）
            // 整理過的名稱再丟進來要不變（ENT-list 會再整理一次）
            if (LabRx(s, @"^(?:24h )?U-") || s.EndsWith(" (尿)")) return s;
            if (s.Contains("K他命")) return "Ketamine";
            if (LabRx(s, @"MIXING|MIXED|^STONE|電泳|ISOENZYME|比較值")) return CleanLabName(s);
            if (LabRx(s, @"HIV.*負荷")) return "HIV viral load";
            if (LabRx(s, @"GLU|血糖") && LabRx(s, @"餐後|飯後|(?<![A-Z])PC(?![A-Z])")) return "Glu PC";
            bool insulin = up.StartsWith("INSULIN") && !up.Contains("GROWTH");
            if (insulin || up.StartsWith("C-PEPTIDE") || LabRx(s, @"OGTT|G\.T\.T") || s.Contains("耐量") || s.Contains("口服"))
            {
                string test = insulin ? "Insulin" : (up.StartsWith("C-PEPTIDE") ? "C-peptide" : "OGTT");
                if (up.Contains("GLUCAGON")) return test + " (glucagon)";
                var at = System.Text.RegularExpressions.Regex.Match(s, @"([0-9]+)\s*(小時|hr|分|min)", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
                if (at.Success) return test + " " + at.Groups[1].Value + (at.Groups[2].Value == "分" || at.Groups[2].Value.ToLowerInvariant() == "min" ? "min" : "hr");
                return test + (LabRx(s, @"空腹|(?<![A-Z])AC(?![A-Z])") ? " AC" : "");
            }
            var dial = System.Text.RegularExpressions.Regex.Match(s, @"^(?:([0-9]+)小時)?透析液\s*(.+)$");
            if (dial.Success) return NormalizeLabName(dial.Groups[2].Value) + " (透析液" + (dial.Groups[1].Success ? " " + dial.Groups[1].Value + "hr" : "") + ")";
            var fluid = System.Text.RegularExpressions.Regex.Match(s, @"^(.*?[^\s(（])\s*[(（][^()（）]*?(體液|胸水|腹水|透析液|腦脊髓液|CSF)(\s[0-9]+hr)?[^()（）]*[)）]");
            if (fluid.Success) return NormalizeLabName(fluid.Groups[1].Value) + " (" + fluid.Groups[2].Value + fluid.Groups[3].Value + ")";
            if (up.StartsWith("TP") && up.Contains("/CRE")) return "TP/CRE(u)";
            if (s.StartsWith("尿液肌酸酐")) return "U-Cr";
            if (s.StartsWith("尿蛋白(")) return "U-Protein";
            if (LabRx(s, @"HCV[- ]RNA(?! GENO)")) return "HCV RNA";
            if ((up.Contains("(U)") || up.Contains("URINE") || LabRx(s, @"[(（][^()（）]*尿(?![素酸毒])")) && !up.Contains("/CRE") && !up.Contains("MICROALB"))
            {
                string serum = NormalizeLabName(System.Text.RegularExpressions.Regex.Replace(s, @"\(\s*U\s*\)|[(（][^()（）]*(?:尿|URINE)[^()（）]*[)）]|URINE|RANDOM|24\s*H(?:RS?)?(?![A-Z])|[\u4e00-\u9fff、/]+", " ", System.Text.RegularExpressions.RegexOptions.IgnoreCase).Trim());
                if (Array.IndexOf(UrineChemistry, serum) >= 0) return (LabRx(s, @"24\s*H|24小時") ? "24h " : "") + "U-" + serum;
                if (LabRx(s, @"[(（][^()（）]*URINE")) return CleanLabName(System.Text.RegularExpressions.Regex.Replace(s, @"[(（][^()（）]*URINE.*$", " ", System.Text.RegularExpressions.RegexOptions.IgnoreCase)) + " (尿)";
            }
            var tumorCa = System.Text.RegularExpressions.Regex.Match(up, @"^CA[\s-]*(?:(125)|(15|19|72)[\s-]*([3-9]))(?![0-9])");
            if (tumorCa.Success) return "CA " + (tumorCa.Groups[1].Success ? "125" : tumorCa.Groups[2].Value + "-" + tumorCa.Groups[3].Value);
            if (up.StartsWith("TSH") && up.Contains("RECEPT")) return "TSH receptor Ab";
            if (up.Contains("AFP") || up.Contains("FETOPROTEIN")) return "AFP";
            if (LabRx(s, @"EGFR") && LabRx(s, @"突變|基因|MUTATION")) return "EGFR 基因檢測";
            if (up.Contains("DIMER")) return "D-dimer";
            if (up.StartsWith("BNP")) return "BNP";

            // 精確／高頻院內檢驗簡稱對照（合併不同機台與中英混雜寫法）
            if (up.Contains("HS-CRP") || up.Contains("HSCRP") || s.Contains("高敏感C反應")) return "hs-CRP";
            if (up.Contains("C.R.P") || up.Contains("C-REACTIVE") || up == "CRP" || up.StartsWith("CRP ")) return "CRP";
            if (up.Contains("ALB(U)/CRE(U)") || up.Contains("ALB/CRE")) return "ALB/CRE(u)";
            if (up.Contains("MICROALB") || s.Contains("尿微蛋白")) return "Microalb(u)";
            if (up.Contains("URINE CREATININE") || s.Contains("肌酐、尿")) return "U-Cr";
            if (up.Contains("APTT") || s.Contains("部份凝血")) return "APTT";
            if (up.Contains("INR")) return "INR";
            if (up.Contains("PROTHROM") || up == "PT" || up.StartsWith("PT ") || s.Contains("凝血") && s.Contains("原時間")) return "PT";
            if (up.Contains("CKMB") || up.Contains("CK-MB")) return "CK-MB";
            if (up.Contains("C.P.K") || up == "CPK" || up == "CK" || s.Contains("肌酸磷化")) return "CPK";
            if (up.Contains("TROPONIN I") || up.Contains("TROP I") || up == "TNI") return "Trop I";
            if (up.Contains("TROPONIN T") || up.Contains("TROP T") || up == "TNT") return "Trop T";
            if (up.Contains("NT-PRO") || up.Contains("PROBNP")) return "NT-proBNP";
            if (up.Contains("AMMONIA") || s.Contains("血氨")) return "Ammonia";
            if ((up.Contains("FREE T4") && !up.Contains("INDEX")) || up == "FT4") return "free T4";
            if (up.Contains("FREE T3") || up == "FT3") return "free T3";
            if (up.StartsWith("TSH")) return "TSH";
            if (up.Contains("E.S.R") || up == "ESR") return "ESR";
            if (up.Contains("HBA1C") || s.Contains("醣化血紅素")) return "HbA1c";
            if (up.StartsWith("PCT") || up.Contains("(PCT)") || up.Contains("PROCALCITONIN")) return "PCT";
            if (LabRx(s, @"(?<![A-Z])(?:S-?)?GOT(?![A-Z])|(?<![A-Z])AST(?![A-Z])")) return "AST";
            if (LabRx(s, @"(?<![A-Z])(?:S-?)?GPT(?![A-Z])|(?<![A-Z])ALT(?![A-Z])")) return "ALT";
            if (up.Contains("B.U.N") || up == "BUN" || up.StartsWith("BUN ") || up.StartsWith("BUN(")) return "BUN";
            if (up.StartsWith("C.C.R") || up == "CCR") return "CCr";
            if (LabRx(s, @"^(?:TOTAL PROTEIN|T-PROTEIN|PROTEIN[-\s,]*TOTAL)") || up == "TP") return "TP";
            if (up == "PROTEIN") return "Protein";
            if (up.StartsWith("GLOBULIN")) return "Globulin";
            if (up.StartsWith("FIBRINOGEN") || up.StartsWith("FIBR(")) return "Fibrinogen";
            if (up.Contains("EGFR")) return "eGFR";
            if (up == "CREA" || up == "CR" || up.StartsWith("CREA ") || up.StartsWith("CREA(") || up.StartsWith("CREATININ")) return "Cr";
            if (up.Contains("T-BIL") || LabRx(s, @"TOTAL BILIRUBIN|BILIRUBIN[-\s,]*TOTAL") || up.Contains("BIL-T") || up.Contains("TBIL")) return "T-Bil";
            if (up.Contains("D-BIL") || LabRx(s, @"DIRECT BILIRUBIN|BILIRUBIN[-\s,]*DIRECT") || up.Contains("BIL-D") || up.Contains("DBIL")) return "D-Bil";
            if (up.StartsWith("ALBUMIN") || up == "ALB" || up.StartsWith("ALB ")) return "Alb";
            if (up.Contains("GLUCOSE") || up == "GLU" || up.StartsWith("GLU ") || (s.Contains("血糖") && !s.Contains("刺激"))) return "Glu";
            if (up == "NA" || up.StartsWith("NA ") || up.StartsWith("NA(") || up.StartsWith("SODIUM")) return "Na";
            if (up == "K" || up.StartsWith("K ") || up.StartsWith("K(") || up.StartsWith("POTASSIUM")) return "K";
            if (up == "CL" || up.StartsWith("CL ") || up.StartsWith("CL(") || up.StartsWith("CHLORIDE")) return "Cl";
            if (up.Contains("FREE CA") || up.Contains("IONIZED CA") || up == "ICA") return "iCa";
            if (up == "CA" || up.StartsWith("CA ") || up.StartsWith("CA(") || up.StartsWith("CALCIUM")) return "Ca";
            if (up == "MG" || up.StartsWith("MG ") || up.StartsWith("MG(") || up.StartsWith("MAGNESIUM")) return "Mg";
            if (up == "P" || up.StartsWith("P ") || up.StartsWith("P(") || up.StartsWith("PHOSPHOR") || up.StartsWith("INORGANIC P")) return "P";
            if (up.Contains("HDL")) return "HDL";
            if (up.Contains("LDL")) return "LDL";
            if (up.Contains("TRIGLYCERIDE") || up == "TG") return "TG";
            if (up.Contains("CHOLESTEROL") || up == "T-CHOL" || up == "CHOL") return "T-Chol";
            if (LabRx(s, @"(?<![A-Z])URIC ACID") || up == "UA") return "UA";
            if (up.Contains("ALK-P") || LabRx(s, @"(?<![A-Z-])ALP(?![A-Z])") || up.Contains("ALKALINE PHOS")) return "ALP";
            if (up.Contains("R-GT") || up.Contains("GGT") || up.Contains("GAMMA-GT")) return "GGT";
            if (LabRx(s, @"^L\.?D\.?H(?!\s*(?:[0-9]|ISO))")) return "LDH";
            if (up.Contains("LACTATE") || up.Contains("LACTIC ACID") || LabRx(s, @"^乳酸(?!脫氫)")) return "Lactate";
            if (up.Contains("AMYLASE")) return "Amylase";
            if (up.Contains("LIPASE")) return "Lipase";
            if (up.Contains("HBS AG") || up.Contains("HBSAG")) return "HBsAg";
            if (up.Contains("ANTI-HBS")) return "Anti-HBs";
            if (up.Contains("ANTI-HBC IGM")) return "Anti-HBc IgM";
            if (up.Contains("ANTI-HBC")) return "Anti-HBc";
            if (up.Contains("HBEAG")) return "HBeAg";
            if (up.Contains("ANTI-HBE")) return "Anti-HBe";
            if (up.Contains("ANTI-HCV")) return "Anti-HCV";
            if (s.Contains("B型肝炎DNA") || up.Contains("HBV DNA") || up.Contains("HBV-DNA")) return "HBV DNA";
            if (up.StartsWith("SCC")) return "SCC";
            if (up.StartsWith("CEA")) return "CEA";
            if (up.StartsWith("IGE")) return "IgE";
            if (up.Contains("HIV")) return "HIV";
            if (up.Contains("TPPA")) return "TPPA";
            if (up.Contains("RPR")) return "RPR";
            if (up.Contains("CLO TEST")) return "CLO test";
            if (s.Contains("幽門") && !up.Contains("CLO")) return "H. pylori";
            if (up.Contains("VARICELLA ZOSTER IGM") || up.Contains("VZV IGM")) return "VZV IgM";
            if (up.Contains("VARICELLA ZOSTER IGG") || up.Contains("VZV IGG")) return "VZV IgG";
            if (up.Contains("AMPHETAMINE")) return "Amphetamine";
            if (up.Contains("MORPHINE")) return "Morphine";
            if (up.Contains("BLEEDING TIME")) return "Bleeding time";
            if (up.Contains("CLOTTING TIME")) return "Clotting time";
            if (up.Contains("BLOOD TYPE")) return "Blood type";

            return CleanLabName(s);
        }

        // 臨床常用的分類。院內是依檢驗室的報告表分（生化、血清、血液…），BUN 和 AST 會混在一起，所以改看項目名稱。
        // 沒列在這裡的都是少見項目，放「其他」。改分類時 ENT-list 的 hisService.ts（normalizeLabCategory）要一起改
        private static readonly Dictionary<string, string> LabCategoryByName = BuildLabCategories();
        private static Dictionary<string, string> BuildLabCategories()
        {
            var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (var g in new[] {
                new[] { "RFT", "BUN", "Cr", "eGFR", "CCr" },
                new[] { "LFT", "AST", "ALT", "ALP", "GGT", "T-Bil", "D-Bil", "Alb", "Globulin", "TP" },
                new[] { "電解質", "Na", "K", "Cl", "Ca", "iCa", "Mg", "P" },
                new[] { "生化", "Glu", "Glu PC", "HbA1c", "T-Chol", "TG", "HDL", "LDL", "UA", "LDH", "Lactate", "Ammonia", "Amylase", "Lipase" },
                new[] { "發炎", "CRP", "hs-CRP", "PCT", "ESR" },
                new[] { "凝血", "PT", "APTT", "INR", "Bleeding time", "Clotting time", "D-dimer", "Fibrinogen" },
                new[] { "心肌", "Trop I", "Trop T", "CK-MB", "CPK", "BNP", "NT-proBNP" },
                new[] { "感染", "HBsAg", "Anti-HBs", "Anti-HBc", "Anti-HBc IgM", "HBeAg", "Anti-HBe", "HBV DNA", "Anti-HCV", "HCV RNA", "HIV", "HIV viral load", "RPR", "TPPA" },
                new[] { "尿液", "U/A", "ALB/CRE(u)", "TP/CRE(u)", "Microalb(u)" }
            })
                for (int i = 1; i < g.Length; i++) map[g[i]] = g[0];
            return map;
        }

        private static string ResolveLabCategory(string normName, string source)
        {
            string cat;
            if (LabCategoryByName.TryGetValue(normName, out cat)) return cat;
            if (LabRx(normName, @"^(?:24h )?U-") || source == "尿液常規") return "尿液";
            return source == "CBC/DC" ? source : "其他";
        }

        public static List<Dictionary<string, object>> QueryAllLabTests(string rptServer, int chart, string idNo, int days)
        {
            var labs = new List<Dictionary<string, object>>();
            if (string.IsNullOrEmpty(idNo)) return labs;
            if (days <= 0) days = 60;
            string since = DateTime.Today.AddDays(-days).ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);

            // 從院內 lbplval 讀取該病患重點檢驗官方參考值（含 CBC 的 WBC / HGB / PLT！）
            var plRefByDate = new Dictionary<string, string[]>(StringComparer.OrdinalIgnoreCase);
            var plRefByName = new Dictionary<string, string[]>(StringComparer.OrdinalIgnoreCase);
            try
            {
                string osSrv = FindWorkingOsServer("");
                string sinceCompact = DateTime.Today.AddDays(-days).ToString("yyyyMMdd", CultureInfo.InvariantCulture);
                var tPl = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                    "select lab_nam, lv, hv, rpt_tim from lbplval where chart = " + chart.ToString(CultureInfo.InvariantCulture) +
                    " and rpt_tim >= '" + sinceCompact + "'", 7);
                foreach (var r in tPl.Rows)
                {
                    string ln = Get(r, "lab_nam").Trim().ToUpperInvariant();
                    string lv = Get(r, "lv").Trim();
                    string hv = Get(r, "hv").Trim();
                    if (string.IsNullOrEmpty(ln) || (string.IsNullOrEmpty(lv) && string.IsNullOrEmpty(hv))) continue;
                    string dt = FormatIsoDate(Get(r, "rpt_tim"));
                    string[] pair = new[] { lv, hv };
                    if (!string.IsNullOrEmpty(dt)) plRefByDate[dt + "|" + ln] = pair;
                    if (!plRefByName.ContainsKey(ln)) plRefByName[ln] = pair;
                }
            }
            catch { }

            object[] p3 = new object[]
            {
                new object[] { "id_no", idNo, 1, 1, 0, 0, 0 },
                new object[] { "chart", chart, 3, 1, 0, 0, 0 },
                new object[] { "reg_tim", since, 1, 1, 0, 0, 0 }
            };

            // 1. CBC/DC (dspLbcbcrpt) — WBC/Hb/PLT 優先用院內 lbplval 官方參考值，其餘 DC 補標準參考範圍
            try
            {
                var tCbc = GetTable(rptServer, MORPT_CLSID, "dspLbcbcrpt", p3, 7);
                var cbcCols = new[] {
                    new[] { "wbc", "WBC", "10^3/uL", "WBC", "4.0", "10.0" },
                    new[] { "rbc", "RBC", "10^6/uL", "RBC", "4.0", "5.8" },
                    new[] { "hgb", "Hb", "g/dL", "HGB", "12.0", "18.0" },
                    new[] { "hct", "Hct", "%", "HCT", "36.0", "52.0" },
                    new[] { "mcv", "MCV", "fL", "MCV", "80.0", "100.0" },
                    new[] { "plt", "PLT", "10^3/uL", "PLT", "140", "520" },
                    new[] { "band", "Band", "%", "BAND", "0", "6" },
                    new[] { "seg", "Seg", "%", "SEG", "40", "75" },
                    new[] { "lymp", "Lymph", "%", "LYMPH", "20", "45" },
                    new[] { "mono", "Mono", "%", "MONO", "2", "10" },
                    new[] { "eosi", "Eos", "%", "EOS", "0", "6" },
                    new[] { "baso", "Baso", "%", "BASO", "0", "2" }
                };
                foreach (var r in tCbc.Rows)
                {
                    string oDate = FormatIsoDate(Get(r, "reg_tim"));
                    string rDate = FormatIsoDate(Get(r, "rpt_tim"));
                    string effDate = string.IsNullOrEmpty(rDate) ? oDate : rDate;
                    foreach (var col in cbcCols)
                    {
                        string val = Get(r, col[0]);
                        if (string.IsNullOrEmpty(val)) continue;
                        string lv = col[4], hv = col[5];
                        string[] hospRef;
                        if (plRefByDate.TryGetValue(effDate + "|" + col[3], out hospRef) ||
                            plRefByDate.TryGetValue(oDate + "|" + col[3], out hospRef) ||
                            plRefByName.TryGetValue(col[3], out hospRef))
                        {
                            lv = hospRef[0];
                            hv = hospRef[1];
                        }
                        string refRange, abnDir;
                        bool isAbn;
                        EvaluateLabAbnormal(val, lv, hv, out refRange, out isAbn, out abnDir);

                        var lab = new Dictionary<string, object>();
                        lab["id"] = "his-cbc-" + oDate + "-" + Get(r, "ord_no") + "-" + col[1];
                        lab["name"] = col[1];
                        lab["orderedDate"] = oDate;
                        lab["resultDate"] = effDate;
                        lab["value"] = val;
                        lab["unit"] = col[2];
                        if (!string.IsNullOrEmpty(refRange)) lab["referenceRange"] = refRange;
                        if (isAbn) { lab["isAbnormal"] = true; lab["abnormalDir"] = abnDir; }
                        lab["status"] = "resulted";
                        lab["category"] = "CBC/DC";
                        labs.Add(lab);
                    }
                }
            }
            catch { }

            // 2. Structured row-per-item lab providers (Biochemistry, Serology, Blood/Coagulation, Stool numeric)
            var valProviders = new[] {
                new[] { "dspLbbioval", "生化" },
                new[] { "dspLbserval", "血清免疫" },
                new[] { "dspLbbldval", "血液凝血" },
                new[] { "dspLbstoval", "糞便檢驗" }
            };
            foreach (var pair in valProviders)
            {
                try
                {
                    var tLab = GetTable(rptServer, MORPT_CLSID, pair[0], p3, 7);
                    foreach (var r in tLab.Rows)
                    {
                        string val = Get(r, "val");
                        string rawNam = Get(r, "nam");
                        if (string.IsNullOrEmpty(rawNam)) continue;
                        string normNam = NormalizeLabName(rawNam);
                        string oDate = FormatIsoDate(Get(r, "reg_tim"));
                        string rDate = FormatIsoDate(Get(r, "rpt_tim"));
                        string lv = Get(r, "lv");
                        string hv = Get(r, "hv");
                        string refRange, abnDir;
                        bool isAbn;
                        EvaluateLabAbnormal(val, lv, hv, out refRange, out isAbn, out abnDir);

                        var lab = new Dictionary<string, object>();
                        lab["id"] = "his-lab-" + pair[0] + "-" + Get(r, "ord_no") + "-" + Get(r, "chg_cod");
                        lab["name"] = normNam;
                        if (normNam != rawNam) lab["rawName"] = rawNam;
                        lab["orderedDate"] = oDate;
                        lab["resultDate"] = string.IsNullOrEmpty(rDate) ? oDate : rDate;
                        lab["value"] = val;
                        lab["unit"] = Get(r, "unit");
                        if (!string.IsNullOrEmpty(refRange)) lab["referenceRange"] = refRange;
                        if (isAbn) { lab["isAbnormal"] = true; lab["abnormalDir"] = abnDir; }
                        lab["status"] = string.IsNullOrEmpty(val) ? "pending" : "resulted";
                        lab["category"] = ResolveLabCategory(normNam, pair[1]);
                        labs.Add(lab);
                    }
                }
                catch { }
            }

            // 3. Urine Routine (dspLburirpt)
            try
            {
                var tUri = GetTable(rptServer, MORPT_CLSID, "dspLburirpt", p3, 7);
                var uriCols = new[] {
                    new[] { "sp", "Urine Sp.Gr." }, new[] { "ph", "Urine pH" },
                    new[] { "pro", "Urine Protein" }, new[] { "sug", "Urine Glucose" },
                    new[] { "ket", "Urine Ketone" }, new[] { "bil", "Urine Bilirubin" },
                    new[] { "occ", "Urine OB" }, new[] { "nit", "Urine Nitrite" },
                    new[] { "leu", "Urine Leukocyte" }, new[] { "rbc", "Urine RBC" },
                    new[] { "wbc", "Urine WBC" }, new[] { "bac", "Urine Bacteria" }
                };
                foreach (var r in tUri.Rows)
                {
                    string oDate = FormatIsoDate(Get(r, "reg_tim"));
                    string rDate = FormatIsoDate(Get(r, "rpt_tim"));
                    var parts = new List<string>();
                    foreach (var col in uriCols)
                    {
                        string v = Get(r, col[0]);
                        if (!string.IsNullOrEmpty(v)) parts.Add(col[1].Replace("Urine ", "") + ":" + v);
                    }
                    if (parts.Count > 0)
                    {
                        var lab = new Dictionary<string, object>();
                        lab["id"] = "his-uri-" + oDate + "-" + Get(r, "ord_no");
                        lab["name"] = "U/A";
                        lab["orderedDate"] = oDate;
                        lab["resultDate"] = string.IsNullOrEmpty(rDate) ? oDate : rDate;
                        lab["value"] = string.Join(", ", parts);
                        lab["unit"] = "";
                        lab["status"] = "resulted";
                        lab["category"] = "尿液";
                        labs.Add(lab);
                    }
                }
            }
            catch { }

            // 4. Stool Routine (dspLbstorpt)
            try
            {
                var tSto = GetTable(rptServer, MORPT_CLSID, "dspLbstorpt", p3, 7);
                var stoCols = new[] {
                    new[] { "col", "Color" }, new[] { "con", "Consistency" },
                    new[] { "blo", "OB" }, new[] { "muc", "Mucus" },
                    new[] { "pus", "Pus" }, new[] { "rbc", "RBC" }, new[] { "wbc", "WBC" }
                };
                foreach (var r in tSto.Rows)
                {
                    string oDate = FormatIsoDate(Get(r, "reg_tim"));
                    string rDate = FormatIsoDate(Get(r, "rpt_tim"));
                    var parts = new List<string>();
                    foreach (var col in stoCols)
                    {
                        string v = Get(r, col[0]);
                        if (!string.IsNullOrEmpty(v)) parts.Add(col[1] + ":" + v);
                    }
                    if (parts.Count > 0)
                    {
                        var lab = new Dictionary<string, object>();
                        lab["id"] = "his-sto-" + oDate + "-" + Get(r, "ord_no");
                        lab["name"] = "Stool Routine";
                        lab["orderedDate"] = oDate;
                        lab["resultDate"] = string.IsNullOrEmpty(rDate) ? oDate : rDate;
                        lab["value"] = string.Join(", ", parts);
                        lab["unit"] = "";
                        lab["status"] = "resulted";
                        lab["category"] = "其他";
                        labs.Add(lab);
                    }
                }
            }
            catch { }

            return labs;
        }

        public static List<Dictionary<string, object>> QueryExaminationsWindow(string rptServer, int chart, int days, int maxTextFetches)
        {
            var exams = new List<Dictionary<string, object>>();
            if (days <= 0) days = 60;
            if (maxTextFetches <= 0) maxTextFetches = 12;
            try
            {
                object[] pEx = new object[]
                {
                    new object[] { "chart", chart, 3, 1, 0, 0, 0 },
                    new object[] { "exe_dat", DateTime.Today.AddDays(-days), 9, 1, 0, 0, 0 }
                };
                var tEx = GetTable(rptServer, MORPT_CLSID, "dspRptList", pEx, 7);
                int textFetches = 0;
                foreach (var r in tEx.Rows)
                {
                    string ordNoStr = Get(r, "ord_no");
                    string chgNam = Get(r, "chg_nam");
                    string catNam = Get(r, "nam");
                    string name = !string.IsNullOrEmpty(chgNam) ? chgNam : catNam;
                    if (string.IsNullOrEmpty(name)) continue;

                    string exeDate = FormatIsoDate(Get(r, "exe_dat"));
                    string rptDate = FormatIsoDate(Get(r, "rpt_dat"));
                    bool hasReport = !string.IsNullOrEmpty(rptDate);
                    string finding = "";

                    int ordNoInt;
                    if (hasReport && textFetches < maxTextFetches && int.TryParse(ordNoStr, out ordNoInt))
                    {
                        textFetches++;
                        try
                        {
                            object[] pTxt = new object[] { new object[] { "ord_no", ordNoInt, 3, 1, 0, 0, 0 } };
                            var tTxt = GetTable(rptServer, MORPT_CLSID, "dspRptText", pTxt, 7);
                            if (tTxt.Rows.Count > 0)
                            {
                                var tr = tTxt.Rows[0];
                                string rpt = StripRtfToPlainText(Get(tr, "rpt"));
                                string ass = StripRtfToPlainText(Get(tr, "ass"));
                                string cmt = StripRtfToPlainText(Get(tr, "cmt"));
                                finding = !string.IsNullOrEmpty(rpt) ? rpt : (!string.IsNullOrEmpty(ass) ? ass : cmt);
                            }
                        }
                        catch { }
                    }

                    var ex = new Dictionary<string, object>();
                    ex["id"] = "his-exm-" + ordNoStr;
                    ex["name"] = name;
                    ex["orderedDate"] = !string.IsNullOrEmpty(exeDate) ? exeDate : rptDate;
                    ex["status"] = hasReport ? "resulted" : "pending";
                    if (!string.IsNullOrEmpty(finding)) ex["finding"] = finding;
                    exams.Add(ex);
                }
            }
            catch { }
            return exams;
        }

        // ==================== NPCLIENT Admission Assessment (npbfr / npbfr2 / npoth / nppahr / nppohr) ====================
        private static string MapCode(Dictionary<string, string> map, string code)
        {
            if (string.IsNullOrWhiteSpace(code)) return "";
            string k = code.Trim();
            string v;
            return map.TryGetValue(k, out v) ? v : k;
        }

        public static Dictionary<string, object> QueryNursingAdmissionAssessment(int chart, int vsn)
        {
            var res = new Dictionary<string, object>();
            string osSrv = FindWorkingOsServer();

            var admMap = new Dictionary<string, string> { {"1","步行"},{"2","扶持或使用助行器"},{"3","輪椅"},{"4","推床"},{"5","抱入"},{"Z","其他"} };
            var mrtMap = new Dictionary<string, string> { {"1","已婚"},{"2","未婚"},{"3","喪偶"},{"4","離婚"},{"5","分居"},{"6","同居"},{"Z","其他"} };
            var rsdMap = new Dictionary<string, string> { {"1","與家人同住"},{"2","獨居"},{"3","安養院/護理之家"},{"4","與父母同住"},{"5","與親戚同住"},{"6","寄養家庭或機構"},{"7","單親"},{"8","同住者無照顧能力"},{"9","同住者為65歲以上長者"},{"Z","其他"} };
            var edcMap = new Dictionary<string, string> { {"1","不識字"},{"2","小學"},{"3","國中"},{"4","高中"},{"5","專科"},{"6","大學"},{"7","研究所"},{"8","博士"},{"9","幼稚園"},{"A","未入學"} };
            var ocpMap = new Dictionary<string, string> { {"1","無"},{"2","家管"},{"3","學生"},{"4","農"},{"5","工"},{"6","商"},{"7","法"},{"8","教"},{"9","公"},{"Z","其他"} };
            var mltMap = new Dictionary<string, string> { {"1","未服役"},{"2","服役中"},{"3","已役畢"},{"4","免服役"},{"X","不適用"} };
            var sayMap = new Dictionary<string, string> { {"1","國語"},{"2","台語"},{"3","客語"},{"4","原住民語"},{"5","外語"},{"6","筆談"},{"7","圖片"},{"8","手語"},{"9","唇語"},{"Z","其他"} };
            var attMap = new Dictionary<string, string> { {"1","夫或妻"},{"2","子或女"},{"3","父母"},{"4","祖父母"},{"5","兄弟姐妹"},{"6","親戚"},{"7","朋友"},{"8","看護"},{"9","外籍移工"},{"A","外祖父母"},{"B","褓母"},{"C","媳婦"},{"Z","其他"} };
            var hisMap = new Dictionary<string, string> {
                {"1","無"},{"2","糖尿病"},{"3","高血壓"},{"4","腦中風"},{"5","心臟病"},{"6","上消化道出血"},{"7","癌症"},
                {"8","白內障"},{"9","青光眼"},{"A","痛風"},{"B","癲癇"},{"C","氣喘"},{"D","慢性阻塞性肺疾病"},{"E","肺結核"},
                {"F","精神疾病"},{"G","腎臟疾病"},{"H","白內障(左)"},{"I","白內障(右)"},{"J","青光眼(左)"},{"K","青光眼(右)"},
                {"L","支氣管炎/肺炎"},{"M","中耳炎"},{"N","鼻竇炎"},{"O","熱性痙攣"},{"P","G6PD缺乏症"},{"Q","貧血"},
                {"R","先天性心臟病"},{"S","消化性潰瘍"},{"T","川崎氏症"},{"U","腦外傷"},{"V","肝炎"},{"W","慢性腎臟病"},
                {"X","高血脂"},{"Y","腎結石"},{"a","尿毒症"},{"Z","其他"}
            };
            var claMap = new Dictionary<string, string> { {"1","無"},{"2","糖尿病"},{"3","高血壓"},{"4","腦中風"},{"5","心臟病"},{"6","精神疾病"},{"7","氣喘"},{"8","癌症"},{"Z","其他"} };
            var senMap = new Dictionary<string, string> { {"1","無"},{"2","食物"},{"3","藥物"},{"4","輸血"},{"Z","其他"} };
            var rabMap = new Dictionary<string, string> { {"1","無"},{"2","菸"},{"3","酒"},{"4","檳榔"},{"5","藥癮"},{"6","同住家人/照顧者有抽菸"},{"Z","其他"} };

            // Resolve latest vsn with npbfr if current vsn has none
            int targetVsn = vsn;
            Dictionary<string, string> bfrRow = null;
            if (targetVsn > 0)
            {
                try
                {
                    var t = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                        "select first 1 vsn, adm_way, mrt_sts, rsd_sts, edc_lvl, ocp, mlt, fml_pdg from npbfr where vsn = " + targetVsn.ToString(CultureInfo.InvariantCulture), 7);
                    if (t.Rows.Count > 0) bfrRow = t.Rows[0];
                }
                catch { }
            }
            if (bfrRow == null && chart > 0)
            {
                try
                {
                    var t = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                        "select first 1 b.vsn, b.adm_way, b.mrt_sts, b.rsd_sts, b.edc_lvl, b.ocp, b.mlt, b.fml_pdg from npbfr b, ipdrec i where i.chart = " + chart.ToString(CultureInfo.InvariantCulture) + " and b.vsn = i.vsn order by b.vsn desc", 7);
                    if (t.Rows.Count > 0)
                    {
                        bfrRow = t.Rows[0];
                        int.TryParse(Get(bfrRow, "vsn"), out targetVsn);
                    }
                }
                catch { }
            }

            // Other free-text comments (npoth: 1050=occupation, 1060=lang, 1070=caregiver, 1080=past history, 1090=family history, 1100=allergy, 1110=habits)
            var othMap = new Dictionary<string, string>();
            if (targetVsn > 0)
            {
                try
                {
                    var tOth = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                        "select itm_no, oth_cmt from npoth where vsn = " + targetVsn.ToString(CultureInfo.InvariantCulture), 7);
                    foreach (var r in tOth.Rows)
                    {
                        string no = Get(r, "itm_no");
                        string cmt = Get(r, "oth_cmt");
                        if (!string.IsNullOrEmpty(no) && !string.IsNullOrEmpty(cmt)) othMap[no] = cmt;
                    }
                }
                catch { }
            }

            if (bfrRow != null)
            {
                res["vsn"] = targetVsn;
                string adm = MapCode(admMap, Get(bfrRow, "adm_way"));
                string mrt = MapCode(mrtMap, Get(bfrRow, "mrt_sts"));
                string rsd = MapCode(rsdMap, Get(bfrRow, "rsd_sts"));
                string edc = MapCode(edcMap, Get(bfrRow, "edc_lvl"));
                string ocp = MapCode(ocpMap, Get(bfrRow, "ocp"));
                if (othMap.ContainsKey("1050")) ocp = string.IsNullOrEmpty(ocp) || ocp == "其他" ? othMap["1050"] : (ocp + " (" + othMap["1050"] + ")");
                string mlt = MapCode(mltMap, Get(bfrRow, "mlt"));
                string fml = Get(bfrRow, "fml_pdg");
                if (!string.IsNullOrEmpty(adm)) res["admissionWay"] = adm;
                if (!string.IsNullOrEmpty(mrt)) res["maritalStatus"] = mrt;
                if (!string.IsNullOrEmpty(rsd)) res["residence"] = rsd;
                if (!string.IsNullOrEmpty(edc)) res["education"] = edc;
                if (!string.IsNullOrEmpty(ocp)) res["occupation"] = ocp;
                if (!string.IsNullOrEmpty(mlt)) res["military"] = mlt;
                if (!string.IsNullOrEmpty(fml)) res["familyPedigree"] = fml;
            }

            // Multi-select items from npbfr2
            var languages = new List<string>();
            var caregivers = new List<string>();
            var pastHistory = new List<string>();
            var familyHistory = new List<string>();
            var allergies = new List<string>();
            var habits = new List<string>();

            if (targetVsn > 0)
            {
                try
                {
                    var t2 = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                        "select itm_cls, sel_itm from npbfr2 where vsn = " + targetVsn.ToString(CultureInfo.InvariantCulture), 7);
                    foreach (var r in t2.Rows)
                    {
                        string cls = Get(r, "itm_cls");
                        string sel = Get(r, "sel_itm");
                        if (string.IsNullOrEmpty(cls) || string.IsNullOrEmpty(sel)) continue;
                        if (cls == "1060") { string v = MapCode(sayMap, sel); if (!languages.Contains(v)) languages.Add(v); }
                        else if (cls == "1070") { string v = MapCode(attMap, sel); if (!caregivers.Contains(v)) caregivers.Add(v); }
                        else if (cls == "1080") { string v = MapCode(hisMap, sel); if (!pastHistory.Contains(v)) pastHistory.Add(v); }
                        else if (cls == "1090") { string v = MapCode(claMap, sel); if (!familyHistory.Contains(v)) familyHistory.Add(v); }
                        else if (cls == "1100") { string v = MapCode(senMap, sel); if (!allergies.Contains(v)) allergies.Add(v); }
                        else if (cls == "1110") { string v = MapCode(rabMap, sel); if (!habits.Contains(v)) habits.Add(v); }
                    }
                }
                catch { }
            }
            if (othMap.ContainsKey("1060")) languages.Add(othMap["1060"]);
            if (othMap.ContainsKey("1070")) caregivers.Add(othMap["1070"]);
            if (othMap.ContainsKey("1080")) pastHistory.Add(othMap["1080"]);
            if (othMap.ContainsKey("1090")) familyHistory.Add(othMap["1090"]);
            if (othMap.ContainsKey("1100")) allergies.Add(othMap["1100"]);
            if (othMap.ContainsKey("1110")) habits.Add(othMap["1110"]);

            res["languages"] = languages;
            res["caregivers"] = caregivers;
            res["pastHistory"] = pastHistory;
            res["familyHistory"] = familyHistory;
            res["allergies"] = allergies;
            res["habits"] = habits;

            // Past Admissions (nppahr) & Past Surgeries (nppohr)
            var pastAdms = new List<string>();
            var pastOps = new List<string>();
            if (chart > 0)
            {
                try
                {
                    var tPa = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                        "select first 10 adm_dat, adm_rsn from nppahr where chart = " + chart.ToString(CultureInfo.InvariantCulture) + " and tsc <> 'D' order by adm_dat desc", 7);
                    foreach (var r in tPa.Rows)
                    {
                        string dt = FormatIsoDate(Get(r, "adm_dat"));
                        string rsn = Get(r, "adm_rsn");
                        if (!string.IsNullOrEmpty(rsn)) pastAdms.Add(string.IsNullOrEmpty(dt) ? rsn : (dt + " " + rsn));
                    }
                }
                catch { }
                try
                {
                    var tPo = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                        "select first 10 opr_dat, opr_nam from nppohr where chart = " + chart.ToString(CultureInfo.InvariantCulture) + " and tsc <> 'D' order by opr_dat desc", 7);
                    foreach (var r in tPo.Rows)
                    {
                        string dt = FormatIsoDate(Get(r, "opr_dat"));
                        string nam = Get(r, "opr_nam");
                        if (!string.IsNullOrEmpty(nam)) pastOps.Add(string.IsNullOrEmpty(dt) ? nam : (dt + " " + nam));
                    }
                }
                catch { }
            }
            res["pastAdmissions"] = pastAdms;
            res["pastSurgeries"] = pastOps;
            return res;
        }

        public static readonly Guid OFCMB_CLSID = new Guid("{456E7C15-C80A-4EDE-8723-5C36E7557042}");
        private static readonly string[] OfcServers = new[] { "WCTAP7" };

        /// <summary>
        /// 透過 DCOM (ofcmbsrv.rdmofcmbsrv / dsp_aie) 直查出勤系統整月排班表 (ofdofs)
        /// </summary>
        public static List<Dictionary<string, object>> QueryOfcSchedule(int empNo, int year, int month)
        {
            var rows = new List<Dictionary<string, object>>();
            if (empNo <= 0 || year < 2000 || month < 1 || month > 12) return rows;
            int lastDay = DateTime.DaysInMonth(year, month);
            string d1 = string.Format(CultureInfo.InvariantCulture, "{0:D4}/{1:D2}/01", year, month);
            string d2 = string.Format(CultureInfo.InvariantCulture, "{0:D4}/{1:D2}/{2:D2}", year, month, lastDay);
            string sql = string.Format(CultureInfo.InvariantCulture,
                "select dat, sft, sts1 from ofdofs where emp_no = {0} and dat >= \"{1}\" and dat <= \"{2}\" order by dat",
                empNo, d1, d2);

            Exception lastErr = null;
            foreach (string srv in OfcServers)
            {
                try
                {
                    var t = GetTableWithSql(srv, OFCMB_CLSID, "dsp_aie", sql, 7);
                    foreach (var r in t.Rows)
                    {
                        string rawDat = Get(r, "dat");
                        string iso = FormatIsoDate(rawDat);
                        string sft = Get(r, "sft");
                        int sts = 0;
                        int.TryParse(Get(r, "sts1"), out sts);
                        if (!string.IsNullOrEmpty(iso))
                        {
                            rows.Add(new Dictionary<string, object>
                            {
                                { "date", iso },
                                { "code", sft },
                                { "status", sts }
                            });
                        }
                    }
                    return rows;
                }
                catch (Exception ex) { lastErr = ex; }
            }
            if (lastErr != null) throw lastErr;
            return rows;
        }

        public static readonly Guid PCSPC_CLSID = new Guid("{16BC0224-55AD-4960-BCDB-68C640B7CDAF}");
        public static string HisCodeCachePath = "";
        private static readonly object _codeCacheLock = new object();
        private static readonly object _codeFetchLock = new object();
        private static volatile List<HisCodeItem> _codeCache = null;
        private static DateTime _codeCacheAt = DateTime.MinValue;
        private static volatile bool _codeRefreshing = false;
        private static bool _diskCacheTried = false;

        public class HisCodeItem
        {
            public string Code;
            public string CodeUpper;
            public string Name;
            public string NameUpper;
            public string Tc;
            public string Kind; // "order", "material", "drug", "surgery"
            public string Unit;
            public string Price;
            public bool SelfPay;
            public string Group;
            public string Alias;
            public string SearchHaystack;
            public string SearchCompact;
        }

        private static string CompactSearchKey(string s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            var sb = new System.Text.StringBuilder(s.Length);
            for (int i = 0; i < s.Length; i++)
            {
                char ch = s[i];
                if (ch == '-' || ch == '_' || ch == ' ' || ch == '\t' || ch == '　' || ch == '/' || ch == '"' || ch == '\'' || ch == '(' || ch == ')' || ch == '（' || ch == '）')
                    continue;
                sb.Append(char.ToUpperInvariant(ch));
            }
            return sb.ToString();
        }

        private static void BuildSearchIndex(HisCodeItem it)
        {
            it.CodeUpper = (it.Code ?? "").ToUpperInvariant();
            it.NameUpper = (it.Name ?? "").ToUpperInvariant();
            string hay = string.Join(" ", new[] { it.Code ?? "", it.Name ?? "", it.Group ?? "", it.Alias ?? "" });
            it.SearchHaystack = hay.ToUpperInvariant();
            it.SearchCompact = CompactSearchKey(hay);
        }

        private static List<string> GetPcspcHosts()
        {
            return new List<string> { "wctapf9.sltung.com.tw" };
        }

        private static string CleanTsvField(string s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            return s.Replace('\t', ' ').Replace('\r', ' ').Replace('\n', ' ');
        }

        private static bool LoadHisCodeDiskCache()
        {
            lock (_codeCacheLock)
            {
                _diskCacheTried = true;
                string path = HisCodeCachePath;
                if (string.IsNullOrEmpty(path) || !File.Exists(path)) return false;
                try
                {
                    var items = new List<HisCodeItem>(50000);
                    DateTime ts = File.GetLastWriteTime(path);
                    bool isV2 = false;
                    using (var sr = new StreamReader(path, new System.Text.UTF8Encoding(false)))
                    {
                        string first = sr.ReadLine();
                        if (first == null) return false;
                        if (first.StartsWith("#cachedAt=", StringComparison.Ordinal))
                        {
                            string headerRest = first.Substring(10).Trim();
                            if (headerRest.IndexOf("#v2", StringComparison.OrdinalIgnoreCase) >= 0)
                            {
                                isV2 = true;
                                headerRest = headerRest.Replace("#v2", "").Trim();
                            }
                            DateTime parsed;
                            if (DateTime.TryParseExact(headerRest, "yyyy-MM-dd HH:mm:ss",
                                CultureInfo.InvariantCulture, DateTimeStyles.None, out parsed))
                            {
                                ts = parsed;
                            }
                        }
                        string line;
                        while ((line = sr.ReadLine()) != null)
                        {
                            if (line.Length == 0) continue;
                            string[] p = line.Split('\t');
                            if (p.Length < 7) continue;
                            var it = new HisCodeItem
                            {
                                Code = p[0],
                                Name = p[1],
                                Tc = p[2],
                                Kind = p[3],
                                Unit = p[4],
                                Price = p[5],
                                SelfPay = p[6] == "1",
                                Group = p.Length >= 8 ? p[7] : "",
                                Alias = p.Length >= 9 ? p[8] : ""
                            };
                            BuildSearchIndex(it);
                            items.Add(it);
                        }
                    }
                    if (items.Count > 0)
                    {
                        _codeCache = items;
                        // 舊版快取不含別稱欄位 → 設舊時間戳讓背景自動重整補齊別稱
                        _codeCacheAt = isV2 ? ts : DateTime.MinValue;
                        return true;
                    }
                }
                catch { }
                return false;
            }
        }

        private static void SaveHisCodeDiskCache(List<HisCodeItem> items, DateTime updatedAt)
        {
            string path = HisCodeCachePath;
            if (string.IsNullOrEmpty(path) || items == null || items.Count == 0) return;
            try
            {
                string dir = Path.GetDirectoryName(path);
                if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir)) Directory.CreateDirectory(dir);
                string tmp = path + ".tmp";
                using (var sw = new StreamWriter(tmp, false, new System.Text.UTF8Encoding(false), 65536))
                {
                    sw.Write("#cachedAt=");
                    sw.Write(updatedAt.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture));
                    sw.WriteLine(" #v2");
                    for (int i = 0; i < items.Count; i++)
                    {
                        var it = items[i];
                        sw.Write(CleanTsvField(it.Code)); sw.Write('\t');
                        sw.Write(CleanTsvField(it.Name)); sw.Write('\t');
                        sw.Write(CleanTsvField(it.Tc)); sw.Write('\t');
                        sw.Write(CleanTsvField(it.Kind)); sw.Write('\t');
                        sw.Write(CleanTsvField(it.Unit)); sw.Write('\t');
                        sw.Write(CleanTsvField(it.Price)); sw.Write('\t');
                        sw.Write(it.SelfPay ? "1" : "0"); sw.Write('\t');
                        sw.Write(CleanTsvField(it.Group)); sw.Write('\t');
                        sw.WriteLine(CleanTsvField(it.Alias));
                    }
                }
                File.Copy(tmp, path, true);
                try { File.Delete(tmp); } catch { }
            }
            catch { }
        }

        private static List<HisCodeItem> FetchHisCodesFromServer()
        {
            lock (_codeFetchLock)
            {
                _codeRefreshing = true;
                try
                {
                    Exception lastErr = null;
                    foreach (string srv in GetPcspcHosts())
                    {
                        try
                        {
                            var tItems = GetTableWithSql(srv, PCSPC_CLSID, "dsp_aie",
                                "SELECT item_cod, nam, tc, sal_unit, dos_unit, usag, cast(cod_gen as char(8)) as cod_gen, cast(up_gen as char(16)) as up_gen, cast(up_lau as char(16)) as up_lau, laubau FROM hispcd@sltpce::cgsiupp", 3);
                            var tPrice = GetTableWithSql(srv, PCSPC_CLSID, "dsp_aie",
                                "SELECT chg_cod, bai_amt FROM hispcd@sltpce::cgbai WHERE eff_dat <= today AND stp_dat >= today", 3);
                            var tSelf = GetTableWithSql(srv, PCSPC_CLSID, "dsp_aie",
                                "SELECT DISTINCT itm_cod FROM stirgitm WHERE sts = \"A\"", 3);

                            // 額外載入自費材料群組名、中文/英文/俗稱/廠牌/型號別稱與簡短備註，強化搜尋容易度
                            var groupMap = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                            try
                            {
                                var tGrp = GetTableWithSql(srv, PCSPC_CLSID, "dsp_aie",
                                    "SELECT s.itm_cod, g.grp_nam FROM stirgitm s, stirgrp g WHERE s.grp_id = g.grp_id AND s.sts = \"A\"", 3);
                                foreach (var r in tGrp.Rows)
                                {
                                    string c = Get(r, "itm_cod");
                                    string gn = CleanHisVal(Get(r, "grp_nam"));
                                    if (string.IsNullOrEmpty(c) || string.IsNullOrEmpty(gn)) continue;
                                    string prev;
                                    if (!groupMap.TryGetValue(c, out prev)) groupMap[c] = gn;
                                    else if (prev.IndexOf(gn, StringComparison.OrdinalIgnoreCase) < 0 && prev.Length < 60)
                                        groupMap[c] = prev + "、" + gn;
                                }
                            }
                            catch { }

                            var aliasPartsMap = new Dictionary<string, List<string>>(StringComparer.OrdinalIgnoreCase);
                            Action<string, string> addAlias = (cod, val) =>
                            {
                                string v = CleanHisVal(val);
                                if (string.IsNullOrEmpty(cod) || string.IsNullOrEmpty(v)) return;
                                v = Regex.Replace(v, @"\s+", " ").Trim();
                                if (v.Length == 0 || v == "0") return;
                                List<string> list;
                                if (!aliasPartsMap.TryGetValue(cod, out list))
                                {
                                    list = new List<string>(4);
                                    aliasPartsMap[cod] = list;
                                }
                                for (int k = 0; k < list.Count; k++)
                                {
                                    if (list[k].IndexOf(v, StringComparison.OrdinalIgnoreCase) >= 0) return;
                                }
                                list.Add(v);
                            };
                            try
                            {
                                var tNam = GetTableWithSql(srv, PCSPC_CLSID, "dsp_aie",
                                    "SELECT chg_cod, typ, nam FROM hispcd@sltpce::cgnam WHERE typ IN (\"CN\",\"SN\",\"BD\",\"MD\",\"EN\")", 3);
                                // 優先排序：CN(中文仿單名) > SN(俗稱) > BD(廠牌) > MD(型號) > EN(英文全名)
                                var namByType = new Dictionary<string, Dictionary<string, string>>(StringComparer.OrdinalIgnoreCase);
                                foreach (var r in tNam.Rows)
                                {
                                    string c = Get(r, "chg_cod");
                                    string tp = Get(r, "typ").ToUpperInvariant();
                                    string nm = CleanHisVal(Get(r, "nam"));
                                    if (string.IsNullOrEmpty(c) || string.IsNullOrEmpty(nm)) continue;
                                    Dictionary<string, string> d;
                                    if (!namByType.TryGetValue(c, out d)) { d = new Dictionary<string, string>(); namByType[c] = d; }
                                    if (!d.ContainsKey(tp)) d[tp] = nm;
                                }
                                string[] ord = new[] { "CN", "SN", "BD", "MD", "EN" };
                                foreach (var kv in namByType)
                                {
                                    for (int k = 0; k < ord.Length; k++)
                                    {
                                        string v;
                                        if (kv.Value.TryGetValue(ord[k], out v)) addAlias(kv.Key, v);
                                    }
                                }
                            }
                            catch { }
                            try
                            {
                                var tCmt = GetTableWithSql(srv, PCSPC_CLSID, "dsp_aie",
                                    "SELECT item_cod, comment FROM hispcd@sltpce::cgcoment", 3);
                                foreach (var r in tCmt.Rows) addAlias(Get(r, "item_cod"), Get(r, "comment"));
                            }
                            catch { }

                            var priceMap = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                            foreach (var r in tPrice.Rows)
                            {
                                string c = Get(r, "chg_cod");
                                string amt = TrimDecimal(Get(r, "bai_amt"));
                                if (!string.IsNullOrEmpty(c) && !string.IsNullOrEmpty(amt))
                                    priceMap[c] = amt;
                            }
                            var selfSet = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                            foreach (var r in tSelf.Rows)
                            {
                                string c = Get(r, "itm_cod");
                                if (!string.IsNullOrEmpty(c)) selfSet.Add(c);
                            }

                            var items = new List<HisCodeItem>(tItems.Rows.Count);
                            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                            foreach (var r in tItems.Rows)
                            {
                                string code = Get(r, "item_cod");
                                if (string.IsNullOrEmpty(code) || !seen.Add(code)) continue;
                                string name = Get(r, "nam");
                                string tc = Get(r, "tc");
                                string unit = Get(r, "sal_unit");
                                string codGen = Get(r, "cod_gen");
                                string laubau = Get(r, "laubau");
                                string upGenStr = TrimDecimal(Get(r, "up_gen"));
                                string upLauStr = TrimDecimal(Get(r, "up_lau"));
                                double upGen = 0, upLau = 0;
                                double.TryParse(upGenStr, NumberStyles.Any, CultureInfo.InvariantCulture, out upGen);
                                double.TryParse(upLauStr, NumberStyles.Any, CultureInfo.InvariantCulture, out upLau);

                                string price = "";
                                priceMap.TryGetValue(code, out price);
                                if ((string.IsNullOrEmpty(price) || price == "0") && upGen > 0)
                                    price = upGenStr;

                                bool isSelf = selfSet.Contains(code) ||
                                              string.Equals(laubau, "B", StringComparison.OrdinalIgnoreCase) ||
                                              (upGen > 0 && upLau <= 0);

                                bool isSurgery = codGen == "11" || codGen == "81";
                                bool isDrug = !isSurgery && (codGen == "4" || codGen == "5" || codGen == "6" || codGen == "7" ||
                                              tc == "D" || tc == "R");
                                bool isMat = !isSurgery && !isDrug && (selfSet.Contains(code) ||
                                             codGen == "75" || codGen == "76" || codGen == "77" || codGen == "78" || codGen == "79" ||
                                             tc == "s" || tc == "S" || tc == "L");
                                string kind = isSurgery ? "surgery" : (isDrug ? "drug" : (isMat ? "material" : "order"));

                                string grp = "";
                                groupMap.TryGetValue(code, out grp);
                                string alias = "";
                                List<string> aList;
                                if (aliasPartsMap.TryGetValue(code, out aList) && aList.Count > 0)
                                {
                                    var filtered = new List<string>(aList.Count);
                                    for (int k = 0; k < aList.Count; k++)
                                    {
                                        if (!string.IsNullOrEmpty(name) && name.IndexOf(aList[k], StringComparison.OrdinalIgnoreCase) >= 0) continue;
                                        filtered.Add(aList[k]);
                                    }
                                    alias = string.Join(" · ", filtered);
                                    if (alias.Length > 260) alias = alias.Substring(0, 260);
                                }

                                var item = new HisCodeItem
                                {
                                    Code = code,
                                    Name = name,
                                    Tc = tc,
                                    Kind = kind,
                                    Unit = unit,
                                    Price = (price == "0") ? "" : (price ?? ""),
                                    SelfPay = isSelf,
                                    Group = grp ?? "",
                                    Alias = alias
                                };
                                BuildSearchIndex(item);
                                items.Add(item);
                            }
                            DateTime now = DateTime.Now;
                            lock (_codeCacheLock)
                            {
                                _codeCache = items;
                                _codeCacheAt = now;
                            }
                            SaveHisCodeDiskCache(items, now);
                            return items;
                        }
                        catch (Exception ex) { lastErr = ex; }
                    }
                    var fallback = _codeCache;
                    if (fallback != null) return fallback;
                    if (lastErr != null) throw lastErr;
                    return new List<HisCodeItem>();
                }
                finally
                {
                    _codeRefreshing = false;
                }
            }
        }

        public static void TriggerBackgroundHisCodeRefresh()
        {
            if (_codeRefreshing) return;
            System.Threading.ThreadPool.QueueUserWorkItem(_ =>
            {
                try { FetchHisCodesFromServer(); } catch { }
            });
        }

        public static void InitHisCodeCache(string cachePath)
        {
            if (!string.IsNullOrEmpty(cachePath))
            {
                HisCodeCachePath = cachePath;
                _diskCacheTried = false;
            }
            bool loaded = LoadHisCodeDiskCache();
            if (!loaded || (DateTime.Now - _codeCacheAt).TotalHours >= 1)
            {
                TriggerBackgroundHisCodeRefresh();
            }
        }

        public static Dictionary<string, object> GetHisCodeCacheStatus()
        {
            var cur = _codeCache;
            return new Dictionary<string, object>
            {
                { "total", cur != null ? cur.Count : 0 },
                { "cachedAt", _codeCacheAt == DateTime.MinValue ? "" : _codeCacheAt.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture) },
                { "refreshing", _codeRefreshing }
            };
        }

        private static List<HisCodeItem> EnsureHisCodeCache(bool forceRefresh)
        {
            if (!forceRefresh)
            {
                var cur = _codeCache;
                if (cur == null && !_diskCacheTried)
                {
                    LoadHisCodeDiskCache();
                    cur = _codeCache;
                }
                if (cur != null)
                {
                    if ((DateTime.Now - _codeCacheAt).TotalHours >= 12)
                        TriggerBackgroundHisCodeRefresh();
                    return cur;
                }
            }
            return FetchHisCodesFromServer();
        }

        private static string MapHisCodeCategory(string kind, bool selfPay)
        {
            if (kind == "surgery") return selfPay ? "自費手術" : "手術";
            if (selfPay) return "自費";
            if (kind == "drug") return "藥品";
            if (kind == "material") return "衛材特材";
            return "檢查處置";
        }

        public static Dictionary<string, object> SearchHisCodes(string query, string filter, int limit, bool forceRefresh)
        {
            var all = EnsureHisCodeCache(forceRefresh);
            string q = (query ?? "").Trim();
            string flt = (filter ?? "all").Trim().ToLowerInvariant();
            if (limit <= 0 || limit > 200) limit = 60;

            string[] tokens = q.Split(new[] { ' ', '\t', '　' }, StringSplitOptions.RemoveEmptyEntries);
            string[] compactTokens = new string[tokens.Length];
            for (int i = 0; i < tokens.Length; i++)
            {
                tokens[i] = tokens[i].ToUpperInvariant();
                compactTokens[i] = CompactSearchKey(tokens[i]);
            }
            string qUp = q.ToUpperInvariant();

            var scored = new List<KeyValuePair<int, HisCodeItem>>();
            foreach (var it in all)
            {
                if (flt == "selfpay" && !it.SelfPay) continue;
                if (flt == "surgery" && it.Kind != "surgery") continue;
                if (flt == "order" && it.Kind != "order") continue;
                if (flt == "material" && it.Kind != "material") continue;
                if (flt == "drug" && it.Kind != "drug") continue;

                if (tokens.Length == 0)
                {
                    if (scored.Count < limit) scored.Add(new KeyValuePair<int, HisCodeItem>(it.SelfPay ? 1 : 2, it));
                    continue;
                }

                string hay = it.SearchHaystack ?? (it.CodeUpper + " " + it.NameUpper);
                string cmp = it.SearchCompact ?? "";
                bool ok = true;
                bool allInCodeOrName = true;
                for (int i = 0; i < tokens.Length; i++)
                {
                    string tk = tokens[i];
                    string ctk = compactTokens[i];
                    bool hit = hay.IndexOf(tk, StringComparison.Ordinal) >= 0 ||
                               (ctk.Length >= 2 && cmp.IndexOf(ctk, StringComparison.Ordinal) >= 0);
                    if (!hit) { ok = false; break; }
                    if (it.CodeUpper.IndexOf(tk, StringComparison.Ordinal) < 0 &&
                        it.NameUpper.IndexOf(tk, StringComparison.Ordinal) < 0)
                    {
                        allInCodeOrName = false;
                    }
                }
                if (!ok) continue;

                int rank = 7;
                if (it.CodeUpper == qUp) rank = 0;
                else if (it.CodeUpper.StartsWith(qUp, StringComparison.Ordinal)) rank = 1;
                else if (it.CodeUpper.IndexOf(qUp, StringComparison.Ordinal) >= 0) rank = 2;
                else if (allInCodeOrName && it.SelfPay) rank = 3;
                else if (allInCodeOrName) rank = 4;
                else if (it.SelfPay) rank = 5;
                else if (it.Tc == "U" || it.Tc == "A") rank = 6;

                scored.Add(new KeyValuePair<int, HisCodeItem>(rank, it));
            }

            scored.Sort((a, b) =>
            {
                int c = a.Key.CompareTo(b.Key);
                if (c != 0) return c;
                return string.Compare(a.Value.Code, b.Value.Code, StringComparison.OrdinalIgnoreCase);
            });

            var resItems = new List<Dictionary<string, object>>();
            int take = Math.Min(limit, scored.Count);
            for (int i = 0; i < take; i++)
            {
                var it = scored[i].Value;
                string aliasPreview = it.Alias ?? "";
                if (aliasPreview.Length > 120) aliasPreview = aliasPreview.Substring(0, 120) + "…";
                resItems.Add(new Dictionary<string, object>
                {
                    { "code", it.Code },
                    { "name", it.Name },
                    { "tc", it.Tc },
                    { "kind", it.Kind },
                    { "category", MapHisCodeCategory(it.Kind, it.SelfPay) },
                    { "unit", it.Unit },
                    { "price", it.Price },
                    { "selfPay", it.SelfPay },
                    { "group", it.Group ?? "" },
                    { "alias", aliasPreview }
                });
            }

            return new Dictionary<string, object>
            {
                { "ok", true },
                { "query", q },
                { "filter", flt },
                { "total", all.Count },
                { "matched", scored.Count },
                { "cachedAt", _codeCacheAt == DateTime.MinValue ? "" : _codeCacheAt.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture) },
                { "refreshing", _codeRefreshing },
                { "diskCached", !string.IsNullOrEmpty(HisCodeCachePath) && File.Exists(HisCodeCachePath) },
                { "items", resItems }
            };
        }

        private static readonly object _codeDetailCacheLock = new object();
        private static readonly Dictionary<string, KeyValuePair<DateTime, Dictionary<string, object>>> _codeDetailCache =
            new Dictionary<string, KeyValuePair<DateTime, Dictionary<string, object>>>(StringComparer.OrdinalIgnoreCase);

        private static string CleanMaterialHtml(string raw)
        {
            string s = CleanHisVal(raw);
            if (string.IsNullOrEmpty(s)) return "";
            // 雙重編碼實體（例：&amp;#22625; → &#22625; → 填）
            s = s.Replace("&amp;#", "&#");
            s = Regex.Replace(s, @"&#(\d+);", m =>
            {
                int cp;
                if (int.TryParse(m.Groups[1].Value, out cp) && cp > 0 && cp <= 0xFFFF)
                    return ((char)cp).ToString();
                return m.Value;
            });
            s = Regex.Replace(s, @"&#x([0-9A-Fa-f]+);", m =>
            {
                int cp;
                if (int.TryParse(m.Groups[1].Value, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out cp) && cp > 0 && cp <= 0xFFFF)
                    return ((char)cp).ToString();
                return m.Value;
            });
            s = Regex.Replace(s, @"<br\s*/?>", "\n", RegexOptions.IgnoreCase);
            s = Regex.Replace(s, @"</(p|div|li|tr)>", "\n", RegexOptions.IgnoreCase);
            s = Regex.Replace(s, @"<([^/>][^>]*)>", m =>
            {
                string tag = m.Groups[1].Value.Trim();
                // 保留中文字段標籤（如 <用途>、<使用方法>）為可讀前綴
                if (Regex.IsMatch(tag, @"^[\u4e00-\u9fff]+$")) return "\n【" + tag + "】";
                return "";
            });
            s = Regex.Replace(s, @"</[^>]+>", "\n");
            s = s.Replace("&nbsp;", " ").Replace("&amp;", "&").Replace("&lt;", "<").Replace("&gt;", ">").Replace("&quot;", "\"");
            s = Regex.Replace(s, @"\r\n?|\n", "\n");
            s = Regex.Replace(s, @"[ \t]+\n", "\n");
            s = Regex.Replace(s, @"\n{3,}", "\n\n");
            return s.Trim();
        }

        /// <summary>
        /// 點擊院內代碼／自費材料時即時查詢詳細資訊（別稱、廠牌型號、自費理由、健保給付規範、醫材衛教說明書），不下載檔案。
        /// </summary>
        public static Dictionary<string, object> QueryHisCodeDetail(string rawCode)
        {
            if (string.IsNullOrWhiteSpace(rawCode)) return null;
            string code = Regex.Replace(rawCode.Trim(), @"[^A-Za-z0-9_\-#.]", "");
            if (string.IsNullOrEmpty(code) || code.Length > 24) return null;

            lock (_codeDetailCacheLock)
            {
                KeyValuePair<DateTime, Dictionary<string, object>> cached;
                if (_codeDetailCache.TryGetValue(code, out cached) && (DateTime.UtcNow - cached.Key).TotalMinutes < 30)
                    return cached.Value;
            }

            var pcspcHosts = GetPcspcHosts();
            string srv = pcspcHosts[0];
            string esc = code.Replace("\"", "");
            string name = "", tc = "", unit = "", price = "", nhiPrice = "", laubau = "";
            bool found = false;
            bool selfPay = false;

            // 先對主機列表做容錯探測，避免首台主機瞬斷即查無資料
            for (int hi = 0; hi < pcspcHosts.Count; hi++)
            {
                string cand = pcspcHosts[hi];
                try
                {
                    var tItem = GetTableWithSql(cand, PCSPC_CLSID, "dsp_aie",
                        "SELECT FIRST 1 item_cod, nam, tc, sal_unit, laubau, cast(up_gen as char(16)) as up_gen, cast(up_lau as char(16)) as up_lau FROM hispcd@sltpce::cgsiupp WHERE item_cod = \"" + esc + "\"", 3);
                    srv = cand;
                    if (tItem.Rows.Count > 0)
                    {
                        found = true;
                        var r = tItem.Rows[0];
                        name = CleanHisVal(Get(r, "nam"));
                        tc = CleanHisVal(Get(r, "tc"));
                        unit = CleanHisVal(Get(r, "sal_unit"));
                        laubau = CleanHisVal(Get(r, "laubau"));
                        string upGenStr = TrimDecimal(Get(r, "up_gen"));
                        string upLauStr = TrimDecimal(Get(r, "up_lau"));
                        double upGen = 0, upLau = 0;
                        double.TryParse(upGenStr, NumberStyles.Any, CultureInfo.InvariantCulture, out upGen);
                        double.TryParse(upLauStr, NumberStyles.Any, CultureInfo.InvariantCulture, out upLau);
                        if (upGen > 0) price = upGenStr;
                        if (upLau > 0) nhiPrice = upLauStr;
                        selfPay = string.Equals(laubau, "B", StringComparison.OrdinalIgnoreCase) || (upGen > 0 && upLau <= 0);
                    }
                    break;
                }
                catch { }
            }

            try
            {
                var tBai = GetTableWithSql(srv, PCSPC_CLSID, "dsp_aie",
                    "SELECT FIRST 1 bai_amt FROM hispcd@sltpce::cgbai WHERE chg_cod = \"" + esc + "\" AND eff_dat <= today AND stp_dat >= today", 3);
                if (tBai.Rows.Count > 0)
                {
                    string amt = TrimDecimal(Get(tBai.Rows[0], "bai_amt"));
                    if (!string.IsNullOrEmpty(amt) && amt != "0") price = amt;
                }
            }
            catch { }

            var groups = new List<string>();
            try
            {
                var tGrp = GetTableWithSql(srv, PCSPC_CLSID, "dsp_aie",
                    "SELECT DISTINCT g.grp_nam FROM stirgitm s, stirgrp g WHERE s.grp_id = g.grp_id AND s.sts = \"A\" AND s.itm_cod = \"" + esc + "\"", 3);
                foreach (var r in tGrp.Rows)
                {
                    string gn = CleanHisVal(Get(r, "grp_nam"));
                    if (!string.IsNullOrEmpty(gn)) { groups.Add(gn); selfPay = true; found = true; }
                }
            }
            catch { }

            string chineseName = "", englishName = "", shortName = "", brand = "", model = "", origin = "";
            try
            {
                var tNam = GetTableWithSql(srv, PCSPC_CLSID, "dsp_aie",
                    "SELECT typ, nam FROM hispcd@sltpce::cgnam WHERE chg_cod = \"" + esc + "\" AND typ IN (\"CN\",\"EN\",\"SN\",\"BD\",\"MD\",\"M1\",\"N1\")", 3);
                var origSet = new List<string>();
                foreach (var r in tNam.Rows)
                {
                    string tp = Get(r, "typ").ToUpperInvariant();
                    string v = CleanHisVal(Get(r, "nam"));
                    if (string.IsNullOrEmpty(v)) continue;
                    found = true;
                    if (tp == "CN" && string.IsNullOrEmpty(chineseName)) chineseName = v;
                    else if (tp == "EN" && string.IsNullOrEmpty(englishName)) englishName = v;
                    else if (tp == "SN" && string.IsNullOrEmpty(shortName)) shortName = v;
                    else if (tp == "BD" && string.IsNullOrEmpty(brand)) brand = v;
                    else if (tp == "MD" && string.IsNullOrEmpty(model)) model = v;
                    else if ((tp == "M1" || tp == "N1") && !origSet.Contains(v)) origSet.Add(v);
                }
                if (origSet.Count > 0) origin = string.Join(" / ", origSet);
            }
            catch { }

            string comment = "";
            try
            {
                var tCmt = GetTableWithSql(srv, PCSPC_CLSID, "dsp_aie",
                    "SELECT comment FROM hispcd@sltpce::cgcoment WHERE item_cod = \"" + esc + "\"", 3);
                var parts = new List<string>();
                foreach (var r in tCmt.Rows)
                {
                    string v = CleanHisVal(Get(r, "comment"));
                    if (!string.IsNullOrEmpty(v) && !parts.Contains(v)) parts.Add(v);
                }
                if (parts.Count > 0) { comment = string.Join("\n", parts); found = true; }
            }
            catch { }

            string selfPayReason = "", nhiRule = "", changeNote = "", usageText = "";
            try
            {
                var tTxt = GetTableWithSql(srv, PCSPC_CLSID, "dsp_aie",
                    "SELECT typ, dsc FROM hispcd@sltpce::cgtxt WHERE chg_cod = \"" + esc + "\" AND typ IN (\"NS\",\"CM\",\"DD\",\"CD\")", 3);
                foreach (var r in tTxt.Rows)
                {
                    string tp = Get(r, "typ").ToUpperInvariant();
                    string v = CleanMaterialHtml(Get(r, "dsc"));
                    if (string.IsNullOrEmpty(v)) continue;
                    found = true;
                    if (tp == "NS" && string.IsNullOrEmpty(selfPayReason)) selfPayReason = v;
                    else if (tp == "CM" && string.IsNullOrEmpty(nhiRule)) nhiRule = v;
                    else if (tp == "DD" && string.IsNullOrEmpty(changeNote)) changeNote = v;
                    else if (tp == "CD" && string.IsNullOrEmpty(usageText)) usageText = v;
                }
            }
            catch { }

            string material = "", spec = "", purchaseNote = "";
            try
            {
                var tM2 = GetTableWithSql(srv, PCSPC_CLSID, "dsp_aie",
                    "SELECT FIRST 1 qlt_cmt, spc FROM hispcd@sltpce::mtdesc2 WHERE mt_cod = \"" + esc + "\"", 3);
                if (tM2.Rows.Count > 0)
                {
                    material = CleanHisVal(Get(tM2.Rows[0], "qlt_cmt"));
                    spec = CleanHisVal(Get(tM2.Rows[0], "spc"));
                    if (!string.IsNullOrEmpty(material) || !string.IsNullOrEmpty(spec)) found = true;
                }
            }
            catch { }
            try
            {
                var tMn = GetTableWithSql(srv, PCSPC_CLSID, "dsp_aie",
                    "SELECT nam FROM hispcd@sltpce::mtnam WHERE mt_cod = \"" + esc + "\" AND seq_no = \"C\"", 3);
                var parts = new List<string>();
                foreach (var r in tMn.Rows)
                {
                    string v = CleanHisVal(Get(r, "nam"));
                    if (!string.IsNullOrEmpty(v) && !parts.Contains(v)) parts.Add(v);
                }
                if (parts.Count > 0) { purchaseNote = string.Join("\n", parts); found = true; }
            }
            catch { }

            string manufacturer = "", features = "", usage = "", sideEffects = "", precautions = "", contraindications = "";
            try
            {
                var tMat = GetTableWithSql(srv, PCSPC_CLSID, "dsp_aie",
                    "SELECT FIRST 1 nam_c, nam_e, mod, spe, manu, pro_fea, use, s_eff, note, cont FROM stmedmat WHERE cod = \"" + esc + "\"", 3);
                if (tMat.Rows.Count > 0)
                {
                    found = true;
                    var r = tMat.Rows[0];
                    if (string.IsNullOrEmpty(chineseName)) chineseName = CleanHisVal(Get(r, "nam_c"));
                    if (string.IsNullOrEmpty(englishName)) englishName = CleanHisVal(Get(r, "nam_e"));
                    if (string.IsNullOrEmpty(model)) model = CleanHisVal(Get(r, "mod"));
                    if (string.IsNullOrEmpty(spec)) spec = CleanHisVal(Get(r, "spe"));
                    manufacturer = CleanHisVal(Get(r, "manu"));
                    features = CleanMaterialHtml(Get(r, "pro_fea"));
                    usage = CleanMaterialHtml(Get(r, "use"));
                    sideEffects = CleanMaterialHtml(Get(r, "s_eff"));
                    precautions = CleanMaterialHtml(Get(r, "note"));
                    contraindications = CleanMaterialHtml(Get(r, "cont"));
                }
            }
            catch { }

            if (!found) return null;
            if (string.IsNullOrEmpty(usage) && !string.IsNullOrEmpty(usageText)) usage = usageText;

            var detail = new Dictionary<string, object>
            {
                { "code", code },
                { "name", name },
                { "tc", tc },
                { "unit", unit },
                { "price", price },
                { "nhiPrice", nhiPrice },
                { "selfPay", selfPay },
                { "group", string.Join("、", groups) },
                { "chineseName", chineseName },
                { "englishName", englishName },
                { "shortName", shortName },
                { "brand", brand },
                { "model", model },
                { "spec", spec },
                { "material", material },
                { "origin", origin },
                { "manufacturer", manufacturer },
                { "comment", comment },
                { "selfPayReason", selfPayReason },
                { "features", features },
                { "usage", usage },
                { "sideEffects", sideEffects },
                { "precautions", precautions },
                { "contraindications", contraindications },
                { "nhiRule", nhiRule },
                { "changeNote", changeNote },
                { "purchaseNote", purchaseNote }
            };

            lock (_codeDetailCacheLock)
            {
                if (_codeDetailCache.Count > 400) _codeDetailCache.Clear();
                _codeDetailCache[code] = new KeyValuePair<DateTime, Dictionary<string, object>>(DateTime.UtcNow, detail);
            }
            return detail;
        }

        private static string FormatHm(string rawHm)
        {
            string s = (rawHm ?? "").Trim();
            if (string.IsNullOrEmpty(s) || s == "0") return "";
            int n;
            if (int.TryParse(s, out n))
            {
                if (n <= 0) return "";
                string p = n.ToString("D4", CultureInfo.InvariantCulture);
                return p.Substring(0, 2) + ":" + p.Substring(2, 2);
            }
            return s;
        }

        private static string FormatYmd8(string raw)
        {
            string s = (raw ?? "").Trim();
            if (s.Length == 8 && s != "29991231" && s != "18991231")
                return s.Substring(0, 4) + "-" + s.Substring(4, 2) + "-" + s.Substring(6, 2);
            return FormatIsoDate(s);
        }

        /// <summary>耳鼻喉科住院醫師。院內的 GetDivDoctor 會把他們和主治醫師混在一起回傳，主治名單要扣掉</summary>
        public static readonly Dictionary<int, string> EntResidents = new Dictionary<int, string>
        {
            { 15300, "潘昌佑" },
            { 15631, "黃梓宸" },
            { 14412, "林挺申" },
            { 14812, "林孟鈞" },
            { 14427, "洪于婷" }
        };

        private static readonly object _onCallRLock = new object();
        private static string _onCallRDate = "";
        private static DateTime _onCallRCacheAt = DateTime.MinValue;
        private static Dictionary<string, object> _onCallRCache = null;

        /// <summary>值班日以每日 08:00 切班（當天 08:00 ～ 隔天 08:00）：00:00–07:59 仍屬前一天的值班日。</summary>
        public static DateTime GetDutyDate(DateTime now)
        {
            return now.AddHours(-8).Date;
        }

        /// <summary>判斷會診開單時間是否落在指定值班日區間 [dutyDate 08:00, dutyDate+1 08:00)。</summary>
        public static bool IsWithinDutyWindow(string ordDate, string ordTime, DateTime dutyDate)
        {
            if (string.IsNullOrWhiteSpace(ordDate)) return false;
            DateTime d;
            if (!DateTime.TryParseExact(ordDate.Trim(), "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out d))
                return false;

            DateTime start = dutyDate.Date.AddHours(8);
            DateTime end = dutyDate.Date.AddDays(1).AddHours(8);

            if (string.IsNullOrWhiteSpace(ordTime))
                return d.Date == dutyDate.Date;

            TimeSpan ts;
            if (!TimeSpan.TryParseExact(ordTime.Trim(), @"hh\:mm", CultureInfo.InvariantCulture, out ts))
                return d.Date == dutyDate.Date;

            DateTime dt = d.Date.Add(ts);
            return dt >= start && dt < end;
        }

        private static Dictionary<string, object> GetTodayOnCallResident(int divCode)
        {
            if (divCode != 330)
                return new Dictionary<string, object> { { "code", 0 }, { "name", "" } };

            DateTime dutyDate = GetDutyDate(DateTime.Now);
            string todayKey = dutyDate.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            lock (_onCallRLock)
            {
                if (_onCallRCache != null && _onCallRDate == todayKey && (DateTime.Now - _onCallRCacheAt).TotalMinutes < 30)
                    return _onCallRCache;
            }

            var res = new Dictionary<string, object> { { "code", 0 }, { "name", "" } };
            try
            {
                string d1 = dutyDate.ToString("yyyy/MM/dd", CultureInfo.InvariantCulture);
                string d2 = dutyDate.AddDays(1).ToString("yyyy/MM/dd", CultureInfo.InvariantCulture);
                string ids = string.Join(",", EntResidents.Keys);
                string sql = string.Format(CultureInfo.InvariantCulture,
                    "select emp_no, dat, sft from ofdofs where emp_no in ({0}) and dat >= \"{1}\" and dat <= \"{2}\"",
                    ids, d1, d2);

                var todaySft = new Dictionary<int, string>();
                var nextSft = new Dictionary<int, string>();
                string isoToday = dutyDate.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
                string isoNext = dutyDate.AddDays(1).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

                foreach (string srv in OfcServers)
                {
                    try
                    {
                        var t = GetTableWithSql(srv, OFCMB_CLSID, "dsp_aie", sql, 7);
                        foreach (var r in t.Rows)
                        {
                            int emp = 0; int.TryParse(Get(r, "emp_no"), out emp);
                            string iso = FormatIsoDate(Get(r, "dat"));
                            string sft = Get(r, "sft");
                            if (emp <= 0 || string.IsNullOrEmpty(iso)) continue;
                            if (iso == isoToday) todaySft[emp] = sft;
                            else if (iso == isoNext) nextSft[emp] = sft;
                        }
                        break;
                    }
                    catch { }
                }

                foreach (var kv in EntResidents)
                {
                    string s1 = todaySft.ContainsKey(kv.Key) ? todaySft[kv.Key] : "";
                    string s2 = nextSft.ContainsKey(kv.Key) ? nextSft[kv.Key] : "";
                    if (s1 == "9076" && (s2 == "906" || s2 == "908"))
                    {
                        res["code"] = kv.Key;
                        res["name"] = kv.Value;
                        break;
                    }
                }
            }
            catch { }

            lock (_onCallRLock)
            {
                _onCallRDate = todayKey;
                _onCallRCacheAt = DateTime.Now;
                _onCallRCache = res;
            }
            return res;
        }

        /// <summary>
        /// 直連院內 MO/OS 資料庫查詢指定科別會診（住院 + 急診，零延遲）與當日值班 VS（on_call=Y）及值班 R（ofdofs）
        /// </summary>
        public static Dictionary<string, object> QueryConsults(int divCode, int days, string statusFilter, int vsFilter, bool onlyOnCall)
        {
            if (divCode <= 0) divCode = 330; // 預設 ENT 耳鼻喉科
            if (days <= 0) days = 3;
            if (days > 30) days = 30;
            string stFlt = (statusFilter ?? "all").Trim().ToLowerInvariant();

            string moSrv = FindWorkingMoServer("");
            string osSrv = FindWorkingOsServer("");

            // 1. 取得該科會診醫師名單與今日值班 VS (on_call = 'Y')
            var docMap = new Dictionary<int, string>();
            var doctors = new List<Dictionary<string, object>>();
            int onCallCode = 0;
            string onCallName = "";
            try
            {
                object[] pDoc = new object[]
                {
                    new object[] { "div_no", divCode },
                    new object[] { "div_no", divCode },
                    new object[] { "div_no", divCode }
                };
                var tDoc = GetTable(moSrv, MOQRY_CLSID, "dspConDct", pDoc, 7);
                foreach (var r in tDoc.Rows)
                {
                    int emp = 0;
                    int.TryParse(Get(r, "emp_no"), out emp);
                    string nam = Get(r, "emp_nam");
                    bool oc = string.Equals(Get(r, "on_call"), "Y", StringComparison.OrdinalIgnoreCase);
                    if (emp > 0)
                    {
                        docMap[emp] = nam;
                        doctors.Add(new Dictionary<string, object>
                        {
                            { "code", emp },
                            { "name", nam },
                            { "onCall", oc }
                        });
                        if (oc && onCallCode == 0)
                        {
                            onCallCode = emp;
                            onCallName = nam;
                        }
                    }
                }
            }
            catch { }

            // 2. 查詢全科會診主檔 modsc (map_no = 8000 + divCode) + moitm + motxt
            // 值班日以 08:00 ～ 隔天 08:00 計算：days=1 表示本班（dutyDate 08:00 ~ dutyDate+1 08:00）
            int mapNo = 8000 + divCode;
            DateTime dutyDate = GetDutyDate(DateTime.Now);
            DateTime fromDate = dutyDate.AddDays(-(days - 1));
            string fromStr = fromDate.ToString("yyyy/MM/dd", CultureInfo.InvariantCulture);

            string sql =
                "SELECT FIRST 150 " +
                "d.ord_no, d.vsn, d.map_no, d.div_no, d.ord_man, d.ord_dat, d.ord_hm, " +
                "d.usg, d.sts, d.tsc, d.exe_man, d.exe_dat, d.exe_hm, " +
                "t.chart, t.sub, t.obj, t.ass, t.cmt, t.rpt_man, t.rpt_dat, t.rpt_hm, t.rpt " +
                "FROM modsc d, outer motxt t " +
                "WHERE d.map_no = " + mapNo.ToString(CultureInfo.InvariantCulture) +
                " AND d.ord_dat >= \"" + fromStr + "\"" +
                " AND d.sts = \"N\"" +
                " AND (d.tsc IS NULL OR d.tsc <> \"D\")" +
                " AND t.ord_no = d.ord_no " +
                "ORDER BY d.ord_dat DESC, d.ord_hm DESC";

            var tCon = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect", sql, 7);

            // 2b. 批次補齊 moitm.adv（急診/住院會診 seq_no 可能為 1 或 600 等，取首筆非空 adv）
            var advMap = new Dictionary<string, string>();
            var ordNoSet = new HashSet<string>();
            foreach (var r in tCon.Rows)
            {
                string ono = Get(r, "ord_no");
                if (!string.IsNullOrEmpty(ono) && ono != "0") ordNoSet.Add(ono);
            }
            if (ordNoSet.Count > 0)
            {
                try
                {
                    var tAdv = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                        "SELECT ord_no, seq_no, adv FROM moitm WHERE ord_no IN (" + string.Join(",", ordNoSet) + ") ORDER BY seq_no", 7);
                    foreach (var r in tAdv.Rows)
                    {
                        string ono = Get(r, "ord_no");
                        string av = Get(r, "adv");
                        if (!string.IsNullOrEmpty(ono) && !string.IsNullOrEmpty(av) && !advMap.ContainsKey(ono))
                            advMap[ono] = av;
                    }
                }
                catch { }
            }

            // 3. 批次補齊病人基本資料 (mrpbd1) 與最新在床床號 (bmptbd)
            var chartSet = new HashSet<string>();
            var vsnNeedChart = new HashSet<string>();
            foreach (var r in tCon.Rows)
            {
                string c = Get(r, "chart");
                if (!string.IsNullOrEmpty(c) && c != "0") chartSet.Add(c);
                else
                {
                    string v = Get(r, "vsn");
                    if (!string.IsNullOrEmpty(v) && v != "0") vsnNeedChart.Add(v);
                }
            }

            var vsnToChart = new Dictionary<string, string>();
            if (vsnNeedChart.Count > 0)
            {
                try
                {
                    var tV = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                        "SELECT vsn, chart FROM mrvcsn WHERE vsn IN (" + string.Join(",", vsnNeedChart) + ")", 7);
                    foreach (var r in tV.Rows)
                    {
                        string v = Get(r, "vsn"), c = Get(r, "chart");
                        if (!string.IsNullOrEmpty(v) && !string.IsNullOrEmpty(c))
                        {
                            vsnToChart[v] = c;
                            chartSet.Add(c);
                        }
                    }
                }
                catch { }
            }

            var ptMap = new Dictionary<string, Dictionary<string, string>>();
            var bedMap = new Dictionary<string, string>();
            if (chartSet.Count > 0)
            {
                string inCharts = string.Join(",", chartSet);
                try
                {
                    var tPt = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                        "SELECT chart, nam, sex, born_yy, born_mmdd FROM mrpbd1 WHERE chart IN (" + inCharts + ")", 7);
                    foreach (var r in tPt.Rows)
                    {
                        string c = Get(r, "chart");
                        if (!string.IsNullOrEmpty(c)) ptMap[c] = r;
                    }
                }
                catch { }
                try
                {
                    var tBed = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                        "SELECT chart, room, bed, admit_dat, acc_no FROM bmptbd WHERE chart IN (" + inCharts + ") ORDER BY admit_dat DESC, acc_no DESC", 7);
                    foreach (var r in tBed.Rows)
                    {
                        string c = Get(r, "chart");
                        if (string.IsNullOrEmpty(c) || bedMap.ContainsKey(c)) continue;
                        string rm = Get(r, "room");
                        string bd = Get(r, "bed");
                        if (!string.IsNullOrEmpty(rm))
                            bedMap[c] = string.IsNullOrEmpty(bd) ? rm : (rm + "-" + bd);
                    }
                }
                catch { }
            }

            int pendingTotal = 0;
            var items = new List<Dictionary<string, object>>();

            foreach (var r in tCon.Rows)
            {
                int toVs = 0; int.TryParse(Get(r, "exe_man"), out toVs);
                int fromDr = 0; int.TryParse(Get(r, "ord_man"), out fromDr);
                int fromDiv = 0; int.TryParse(Get(r, "div_no"), out fromDiv);
                int rptMan = 0; int.TryParse(Get(r, "rpt_man"), out rptMan);
                string tsc = Get(r, "tsc");
                if (string.Equals(tsc, "D", StringComparison.OrdinalIgnoreCase)) continue; // 排除已取消（DC）會診
                string ordDate = FormatYmd8(Get(r, "ord_dat"));
                string ordTime = FormatHm(Get(r, "ord_hm"));
                if (days == 1 && !IsWithinDutyWindow(ordDate, ordTime, dutyDate)) continue;
                string exeDatRaw = Get(r, "exe_dat");
                bool isPending = (tsc != "7") && (string.IsNullOrEmpty(exeDatRaw) || exeDatRaw == "29991231" || rptMan == 0);
                if (isPending) pendingTotal++;

                if (onlyOnCall && onCallCode > 0 && toVs != onCallCode) continue;
                if (vsFilter > 0 && toVs != vsFilter) continue;
                if (stFlt == "pending" && !isPending) continue;
                if (stFlt == "done" && isPending) continue;

                string chart = Get(r, "chart");
                if (string.IsNullOrEmpty(chart) || chart == "0")
                {
                    string v = Get(r, "vsn");
                    if (vsnToChart.ContainsKey(v)) chart = vsnToChart[v];
                }

                string ptName = "", sex = "", age = "";
                if (!string.IsNullOrEmpty(chart) && ptMap.ContainsKey(chart))
                {
                    var pr = ptMap[chart];
                    ptName = Get(pr, "nam");
                    string sx = Get(pr, "sex");
                    sex = sx == "1" ? "M" : (sx == "2" ? "F" : sx);
                    age = FormatAgeFromRoc(Get(pr, "born_yy"), Get(pr, "born_mmdd"));
                }

                string bed = (!string.IsNullOrEmpty(chart) && bedMap.ContainsKey(chart)) ? bedMap[chart] : "";
                bool isEr = (fromDiv == 0) || bed.StartsWith("EPD", StringComparison.OrdinalIgnoreCase);
                string exeDate = FormatYmd8(exeDatRaw);
                string exeTime = FormatHm(Get(r, "exe_hm"));
                string usg = Get(r, "usg");
                string toVsName = docMap.ContainsKey(toVs) ? docMap[toVs] : "";

                string ordNo = Get(r, "ord_no");
                string adv = (!string.IsNullOrEmpty(ordNo) && advMap.ContainsKey(ordNo)) ? advMap[ordNo] : "";
                string advFromDrName = "";
                if (!string.IsNullOrEmpty(adv))
                {
                    var mDr = System.Text.RegularExpressions.Regex.Match(adv, @"開立醫師[：:]\s*([^\s　：:，,。！!]+)");
                    if (mDr.Success) advFromDrName = mDr.Groups[1].Value.Trim();
                }
                // 部分急診會診回覆後 modsc.ord_man 會變成受會診 VS，此時改以 moitm.adv 內的「開立醫師」為準
                string resolvedFromDrName = "";
                if (!string.IsNullOrEmpty(advFromDrName) && (fromDr == 0 || fromDr == toVs))
                {
                    resolvedFromDrName = advFromDrName;
                    fromDr = 0;
                }

                items.Add(new Dictionary<string, object>
                {
                    { "ordNo", ordNo },
                    { "vsn", Get(r, "vsn") },
                    { "chart", chart },
                    { "patientName", ptName },
                    { "sex", sex },
                    { "age", age },
                    { "bed", bed },
                    { "isEr", isEr },
                    { "fromDiv", fromDiv },
                    { "fromDrCode", fromDr },
                    { "fromDrName", resolvedFromDrName },
                    { "toVsCode", toVs },
                    { "toVsName", toVsName },
                    { "isOnCallVs", (onCallCode > 0 && toVs == onCallCode) },
                    { "orderDate", ordDate },
                    { "orderTime", ordTime },
                    { "orderDateTime", string.IsNullOrEmpty(ordTime) ? ordDate : (ordDate + " " + ordTime) },
                    { "urgency", usg },
                    { "isUrgent", string.Equals(usg, "EMG", StringComparison.OrdinalIgnoreCase) },
                    { "pending", isPending },
                    { "tsc", tsc },
                    { "execDate", exeDate },
                    { "execTime", exeTime },
                    { "adv", adv },
                    { "sub", Get(r, "sub") },
                    { "obj", Get(r, "obj") },
                    { "ass", Get(r, "ass") },
                    { "cmt", Get(r, "cmt") },
                    { "rpt", Get(r, "rpt") },
                    { "rptMan", rptMan },
                    { "rptDate", FormatYmd8(Get(r, "rpt_dat")) }
                });
            }

            return new Dictionary<string, object>
            {
                { "ok", true },
                { "division", divCode },
                { "days", days },
                { "dutyDate", dutyDate.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) },
                { "dutyStart", dutyDate.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) + " 08:00" },
                { "dutyEnd", dutyDate.AddDays(1).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) + " 08:00" },
                { "status", stFlt },
                { "onCallDoctor", new Dictionary<string, object> { { "code", onCallCode }, { "name", onCallName } } },
                { "onCallResident", GetTodayOnCallResident(divCode) },
                { "doctors", doctors },
                { "pendingCount", pendingTotal },
                { "count", items.Count },
                { "queriedAt", DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture) },
                { "items", items }
            };
        }

        // ── 醫囑用藥擴充欄位、院內即時藥典詳情與病患藥物過敏史 ──

        private static readonly object _drugCacheLock = new object();
        private static readonly Dictionary<string, KeyValuePair<DateTime, Dictionary<string, object>>> _drugCache =
            new Dictionary<string, KeyValuePair<DateTime, Dictionary<string, object>>>(StringComparer.OrdinalIgnoreCase);

        private static readonly Dictionary<string, string> _acPcMap = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            { "A", "飯前服用" }, { "P", "飯後服用" }, { "E", "隨餐服用" }
        };

        private static readonly Dictionary<string, string> _eatTypMap = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            { "8", "小於八歲避免使用" },
            { "A", "不可與含酒精之飲料併用" },
            { "B", "勿併用葡萄柚紅麴燕麥" },
            { "C", "避免與咖啡或茶併服" },
            { "D", "勿併用西洋菜" },
            { "E", "勿併用五味子" },
            { "F", "避免與高含鐵量食物併服" },
            { "G", "不可與葡萄柚汁併服" },
            { "H", "勿併用含鈣鎂鐵" },
            { "I", "孕婦禁用" },
            { "J", "請溶於冷開水或果汁中服用" },
            { "K", "勿併用蔓越莓" },
            { "L", "勿併用含鈣食物飲料" },
            { "M", "不可與牛奶、果汁、礦泉水併用" },
            { "N", "勿併用含酒葡萄柚" },
            { "O", "勿併用柳橙飲料" },
            { "P", "孕婦、重症肌無力者禁用" },
            { "R", "孕婦及腎機能不全者禁用" },
            { "T", "勿併用含酪胺酸" },
            { "W", "併服大量開水" }
        };

        private static void EnrichMedFields(Dictionary<string, object> med, Dictionary<string, string> r, Dictionary<string, string> doctorNameMap)
        {
            string code = Get(r, "chg_cod");
            if (!string.IsNullOrEmpty(code)) med["code"] = code;

            string mapNo = Get(r, "map_no");
            string route = Get(r, "itm1");
            if (string.IsNullOrEmpty(route))
                route = (mapNo == "9510") ? "PO" : (mapNo == "9515" ? "IV" : (mapNo == "9530" ? "Topical" : ""));
            if (!string.IsNullOrEmpty(route)) med["route"] = route;

            string adv = Get(r, "adv");
            if (!string.IsNullOrEmpty(adv)) med["note"] = adv;

            string usg = Get(r, "usg");
            string usgUp = usg.ToUpperInvariant();
            string orderType = "regular";
            if (usgUp.Contains("PRN")) orderType = "prn";
            else if (usgUp.Contains("STAT") || usgUp == "ST" || usgUp.StartsWith("ST ") || usgUp.EndsWith(" ST")) orderType = "stat";
            else if (mapNo == "9520" || adv.Contains("出院") || adv.Contains("帶藥")) orderType = "discharge";
            med["orderType"] = orderType;

            int daysVal = 0;
            string itm2 = Get(r, "itm2");
            if (int.TryParse(itm2, out daysVal) && daysVal > 0 && daysVal <= 365) med["days"] = daysVal;

            double nhiQty = 0, slfQty = 0;
            double.TryParse(Get(r, "nhi_qty"), NumberStyles.Any, CultureInfo.InvariantCulture, out nhiQty);
            double.TryParse(Get(r, "slf_qty"), NumberStyles.Any, CultureInfo.InvariantCulture, out slfQty);
            double totalQty = nhiQty + slfQty;
            if (totalQty > 0) med["qty"] = Math.Round(totalQty, 2);
            if (slfQty > 0) med["selfPay"] = true;

            string ordMan = Get(r, "ord_man");
            if (!string.IsNullOrEmpty(ordMan))
            {
                string docName = (doctorNameMap != null && doctorNameMap.ContainsKey(ordMan)) ? doctorNameMap[ordMan] : ordMan;
                if (!string.IsNullOrEmpty(docName)) med["prescriber"] = docName;
            }

            string nrsDat = FormatIsoDate(Get(r, "nrs_dat"));
            if (!string.IsNullOrEmpty(nrsDat) && !nrsDat.StartsWith("2999", StringComparison.Ordinal))
            {
                string nrsHm = Get(r, "nrs_hm");
                if (nrsHm.Length == 4) nrsHm = nrsHm.Substring(0, 2) + ":" + nrsHm.Substring(2, 2);
                med["lastGivenAt"] = (string.IsNullOrEmpty(nrsHm) || nrsHm == "0") ? nrsDat : (nrsDat + " " + nrsHm);
                if (!med.ContainsKey("endDate")) med["endDate"] = nrsDat;
            }
            string dcDat = FormatIsoDate(Get(r, "dc_dat"));
            if (string.IsNullOrEmpty(dcDat)) dcDat = FormatIsoDate(Get(r, "end_dat"));
            if (string.IsNullOrEmpty(dcDat)) dcDat = FormatIsoDate(Get(r, "stp_dat"));
            if (!string.IsNullOrEmpty(dcDat) && !dcDat.StartsWith("2999", StringComparison.Ordinal)) med["endDate"] = dcDat;

            string ctl = Get(r, "ctl_dug");
            if (ctl == "1" || ctl == "2" || ctl == "3" || ctl == "4") med["controlled"] = ctl;
        }

        private static string CleanHisVal(string v)
        {
            if (string.IsNullOrWhiteSpace(v)) return "";
            string s = v.Trim();
            return s == "*" ? "" : s;
        }

        public static Dictionary<string, object> QueryDrugDetail(string drugCode)
        {
            if (string.IsNullOrWhiteSpace(drugCode)) return null;
            string code = Regex.Replace(drugCode.Trim(), @"[^A-Za-z0-9_\-]", "");
            if (string.IsNullOrEmpty(code) || code.Length > 20) return null;

            lock (_drugCacheLock)
            {
                KeyValuePair<DateTime, Dictionary<string, object>> cached;
                if (_drugCache.TryGetValue(code, out cached) && (DateTime.UtcNow - cached.Key).TotalMinutes < 30)
                    return cached.Value;
            }

            string osSrv = FindWorkingOsServer();
            var tDesc = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                "SELECT FIRST 1 drug_cod, tc, nam, content, sale_unit, dose_unit, use_typ, ac_pc, eat_typ_1, eat_typ_2, notice, ap_safe_typ, hgh_alt, cln_way, sub_cod " +
                "FROM dgdesc WHERE drug_cod = \"" + code + "\"", 7);
            if (tDesc.Rows.Count == 0) return null;

            var d = tDesc.Rows[0];
            string tc = CleanHisVal(Get(d, "tc")).ToUpperInvariant();
            string status = tc == "D" ? "discontinued" : (tc == "S" ? "suspended" : (tc == "A" ? "archived" : "active"));
            string nam = CleanHisVal(Get(d, "nam"));

            string brandName = nam, chineseName = "", genericName = "";
            try
            {
                var tNam = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                    "SELECT seq_no, nam FROM dgnam WHERE drug_cod = \"" + code + "\" ORDER BY seq_no", 7);
                foreach (var r in tNam.Rows)
                {
                    string seq = CleanHisVal(Get(r, "seq_no")).ToUpperInvariant();
                    string v = CleanHisVal(Get(r, "nam"));
                    if (string.IsNullOrEmpty(v)) continue;
                    if (seq == "0") brandName = v;
                    else if (seq == "C" && string.IsNullOrEmpty(chineseName)) chineseName = v;
                    else if (seq == "S" && string.IsNullOrEmpty(genericName)) genericName = v;
                }
            }
            catch { }

            string atcCode = "", indication = CleanHisVal(Get(d, "cln_way"));
            try
            {
                var tFom = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                    "SELECT typ, seq_no, description FROM dgfomula WHERE drug_cod = \"" + code + "\" AND tsc = \"1\" ORDER BY typ, seq_no", 7);
                var atcParts = new List<string>();
                var indParts = new List<string>();
                foreach (var r in tFom.Rows)
                {
                    string typ = CleanHisVal(Get(r, "typ")).ToUpperInvariant();
                    string desc = CleanHisVal(Get(r, "description"));
                    if (string.IsNullOrEmpty(desc)) continue;
                    if (typ == "A") atcParts.Add(desc);
                    else if (typ == "1") indParts.Add(desc);
                }
                if (atcParts.Count > 0) atcCode = string.Join("", atcParts).Trim().ToUpperInvariant();
                if (indParts.Count > 0 && string.IsNullOrEmpty(indication)) indication = string.Join(" ", indParts).Trim();
            }
            catch { }

            string maxDailyDose = "";
            bool tdmRequired = false;
            var renalDosing = new Dictionary<string, string>();
            try
            {
                var tDbd = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                    "SELECT typ, val FROM dgdbd3 WHERE drg_cod = \"" + code + "\"", 7);
                foreach (var r in tDbd.Rows)
                {
                    string typ = CleanHisVal(Get(r, "typ")).ToUpperInvariant();
                    string val = CleanHisVal(Get(r, "val"));
                    if (string.IsNullOrEmpty(typ)) continue;
                    if (typ == "DM" && !string.IsNullOrEmpty(val)) maxDailyDose = val;
                    else if (typ == "TD") tdmRequired = true;
                    else if (Regex.IsMatch(typ, @"^H[1-9A-D]$") && !string.IsNullOrEmpty(val)) renalDosing[typ] = val;
                }
            }
            catch { }

            var dosageParts = new List<string>();
            string acpcKey = CleanHisVal(Get(d, "ac_pc")).ToUpperInvariant();
            if (_acPcMap.ContainsKey(acpcKey)) dosageParts.Add(_acPcMap[acpcKey]);
            foreach (string ek in new[] { CleanHisVal(Get(d, "eat_typ_1")).ToUpperInvariant(), CleanHisVal(Get(d, "eat_typ_2")).ToUpperInvariant() })
            {
                if (_eatTypMap.ContainsKey(ek) && !dosageParts.Contains(_eatTypMap[ek]))
                    dosageParts.Add(_eatTypMap[ek]);
            }

            string controlled = "";
            var ctlMatch = Regex.Match(nam, @"\[管([1-4])\]|\(([1-4])級\)");
            if (ctlMatch.Success) controlled = !string.IsNullOrEmpty(ctlMatch.Groups[1].Value) ? ctlMatch.Groups[1].Value : ctlMatch.Groups[2].Value;

            var detail = new Dictionary<string, object>();
            detail["code"] = code;
            detail["status"] = status;
            detail["tc"] = tc;
            detail["brandName"] = brandName;
            if (!string.IsNullOrEmpty(chineseName)) detail["chineseName"] = chineseName;
            if (!string.IsNullOrEmpty(genericName)) detail["genericName"] = genericName;
            string content = CleanHisVal(Get(d, "content"));
            if (!string.IsNullOrEmpty(content)) detail["content"] = content;
            string doseUnit = CleanHisVal(Get(d, "dose_unit"));
            if (!string.IsNullOrEmpty(doseUnit)) detail["doseUnit"] = doseUnit;
            string saleUnit = CleanHisVal(Get(d, "sale_unit"));
            if (!string.IsNullOrEmpty(saleUnit)) detail["saleUnit"] = saleUnit;
            if (!string.IsNullOrEmpty(atcCode)) detail["atcCode"] = atcCode;
            if (!string.IsNullOrEmpty(indication)) detail["indication"] = indication;
            if (dosageParts.Count > 0) detail["dosage"] = string.Join("；", dosageParts);
            string preg = CleanHisVal(Get(d, "ap_safe_typ"));
            if (!string.IsNullOrEmpty(preg)) detail["pregnancy"] = preg;
            if (CleanHisVal(Get(d, "hgh_alt")).Equals("Y", StringComparison.OrdinalIgnoreCase)) detail["highAlert"] = true;
            if (!string.IsNullOrEmpty(controlled)) detail["controlled"] = controlled;
            if (!string.IsNullOrEmpty(maxDailyDose)) detail["maxDailyDose"] = maxDailyDose;
            if (tdmRequired) detail["tdmRequired"] = true;
            if (renalDosing.Count > 0) detail["renalDosing"] = renalDosing;
            string subCod = CleanHisVal(Get(d, "sub_cod"));
            if (!string.IsNullOrEmpty(subCod)) detail["subCode"] = subCod;

            lock (_drugCacheLock)
            {
                if (_drugCache.Count > 500) _drugCache.Clear();
                _drugCache[code] = new KeyValuePair<DateTime, Dictionary<string, object>>(DateTime.UtcNow, detail);
            }
            return detail;
        }

        public static List<Dictionary<string, object>> QueryPatientAllergies(int chart, string idNo)
        {
            var list = new List<Dictionary<string, object>>();
            try
            {
                string cleanId = string.IsNullOrWhiteSpace(idNo) ? "" : Regex.Replace(idNo.Trim().ToUpperInvariant(), @"[^A-Z0-9]", "");
                if (string.IsNullOrEmpty(cleanId) && chart != 0)
                {
                    var basic = QueryPatientBasicInfo(chart);
                    if (basic.ContainsKey("idNo") && basic["idNo"] != null)
                        cleanId = Regex.Replace(basic["idNo"].ToString().Trim().ToUpperInvariant(), @"[^A-Z0-9]", "");
                }
                if (string.IsNullOrEmpty(cleanId)) return list;

                string osSrv = FindWorkingOsServer();
                var tAlg = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                    "SELECT alg_nam, typ, crt_dat FROM hccalgh WHERE id_no = \"" + cleanId + "\" ORDER BY crt_dat DESC", 7);
                var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (var r in tAlg.Rows)
                {
                    string name = CleanHisVal(Get(r, "alg_nam"));
                    if (string.IsNullOrEmpty(name) || seen.Contains(name)) continue;
                    seen.Add(name);
                    var item = new Dictionary<string, object>();
                    item["name"] = name;
                    string typ = CleanHisVal(Get(r, "typ"));
                    if (!string.IsNullOrEmpty(typ)) item["type"] = typ;
                    string dt = FormatIsoDate(Get(r, "crt_dat"));
                    if (!string.IsNullOrEmpty(dt)) item["date"] = dt;
                    list.Add(item);
                }
            }
            catch { }
            return list;
        }

        // ── MO23 臨床照片／繪圖（fmmrimgm + fmmrimgd）──

        public static void MapMediaCategory(string typ1, string typ2, out string category, out string label)
        {
            string t2 = (typ2 ?? "").Trim().ToUpperInvariant();
            string t1 = (typ1 ?? "").Trim().ToUpperInvariant();
            if (t2 == "_FMORBE" || t1 == "_FMOR") { category = "or"; label = "手術室"; return; }
            if (t2 == "_FMERPC" || t1 == "_FMER") { category = "er"; label = "急診拍照"; return; }
            if (t2 == "_FMODPC" || t1 == "_FMOD") { category = "opd"; label = "門診拍照"; return; }
            if (t2 == "_FMIMMO" || t1 == "_FMIM") { category = "opd"; label = "門診繪圖"; return; }
            if (t2 == "_FMBMPC" || t2 == "_FMBMBB" || t1 == "_FMBM") { category = "ward"; label = "病房拍照"; return; }
            category = "ward";
            label = "臨床照片";
        }

        public static void FormatMediaDateTime(string raw, out string isoDate, out string takenAt)
        {
            isoDate = "";
            takenAt = "";
            if (string.IsNullOrWhiteSpace(raw)) return;
            string s = raw.Trim();
            if (s.StartsWith("1900")) return;

            // 支援西元 YYYY-MM-DD HH:mm(:ss)、YYYY/MM/DD HH:mm、YYYY-MM-DDTHH:mm、民國 YYY/MM/DD HH:mm
            var m = Regex.Match(s, @"^(\d{2,4})[-/](\d{1,2})[-/](\d{1,2})(?:[T\s]+(\d{1,2}):(\d{2}))?");
            if (m.Success)
            {
                int y = int.Parse(m.Groups[1].Value, CultureInfo.InvariantCulture);
                if (y < 1900) y += 1911;
                int mo = int.Parse(m.Groups[2].Value, CultureInfo.InvariantCulture);
                int dy = int.Parse(m.Groups[3].Value, CultureInfo.InvariantCulture);
                isoDate = string.Format(CultureInfo.InvariantCulture, "{0:D4}-{1:D2}-{2:D2}", y, mo, dy);
                if (m.Groups[4].Success && m.Groups[5].Success)
                {
                    int hh = int.Parse(m.Groups[4].Value, CultureInfo.InvariantCulture);
                    int mm = int.Parse(m.Groups[5].Value, CultureInfo.InvariantCulture);
                    takenAt = string.Format(CultureInfo.InvariantCulture, "{0} {1:D2}:{2:D2}", isoDate, hh, mm);
                }
                else
                {
                    takenAt = isoDate;
                }
                return;
            }

            // 純數字格式 YYYYMMDD[HHmm[ss]] 或 民國 YYYMMDD[HHmm]
            string digits = Regex.Replace(s, @"\D", "");
            if (digits.Length >= 8 && (digits.StartsWith("19") || digits.StartsWith("20")))
            {
                isoDate = digits.Substring(0, 4) + "-" + digits.Substring(4, 2) + "-" + digits.Substring(6, 2);
                takenAt = digits.Length >= 12
                    ? isoDate + " " + digits.Substring(8, 2) + ":" + digits.Substring(10, 2)
                    : isoDate;
                return;
            }
            if (digits.Length >= 7)
            {
                int y = int.Parse(digits.Substring(0, 3), CultureInfo.InvariantCulture) + 1911;
                isoDate = string.Format(CultureInfo.InvariantCulture, "{0:D4}-{1}-{2}", y, digits.Substring(3, 2), digits.Substring(5, 2));
                takenAt = digits.Length >= 11
                    ? isoDate + " " + digits.Substring(7, 2) + ":" + digits.Substring(9, 2)
                    : isoDate;
                return;
            }

            isoDate = FormatIsoDate(s);
            takenAt = isoDate;
        }

        public static List<Dictionary<string, object>> QueryPatientMedia(int chart)
        {
            var list = new List<Dictionary<string, object>>();
            if (chart <= 0) return list;

            string osSrv = FindWorkingOsServer();
            string sql =
                "SELECT FIRST 200 " +
                "a.rec_no, a.chart, a.vsn, a.lnk_num, a.typ1, a.typ2, a.sav_loc, a.sed_tim, " +
                "c.uno, c.seq_no " +
                "FROM fmmrimgm a, fmmrimgd c " +
                "WHERE a.chart = " + chart.ToString(CultureInfo.InvariantCulture) + " " +
                "AND c.rec_no = a.rec_no " +
                "AND a.sav_loc = \"1\" " +
                "AND a.tsc NOT IN (\"L\",\"D\",\"S\",\"H\") " +
                "AND c.tsc NOT IN (\"D\",\"L\") " +
                "AND a.typ2 IN (\"_FMBMPC\",\"_FMBMBB\",\"_FMORBE\",\"_FMERPC\",\"_FMIMMO\",\"_FMODPC\") " +
                "ORDER BY a.rec_no DESC, c.seq_no ASC";

            var tbl = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect", sql, 7);
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var r in tbl.Rows)
            {
                string uno = CleanHisVal(Get(r, "uno"));
                if (string.IsNullOrEmpty(uno) || seen.Contains(uno)) continue;
                seen.Add(uno);

                string typ1 = CleanHisVal(Get(r, "typ1"));
                string typ2 = CleanHisVal(Get(r, "typ2"));
                string category, categoryLabel;
                MapMediaCategory(typ1, typ2, out category, out categoryLabel);

                string isoDate, takenAt;
                FormatMediaDateTime(Get(r, "sed_tim"), out isoDate, out takenAt);

                long recNo = 0;
                long.TryParse(CleanHisVal(Get(r, "rec_no")), out recNo);
                int seqNo = 0;
                int.TryParse(CleanHisVal(Get(r, "seq_no")), out seqNo);

                string encUno = Uri.EscapeDataString(uno);
                var item = new Dictionary<string, object>();
                item["recNo"] = recNo;
                item["vsn"] = CleanHisVal(Get(r, "vsn"));
                string lnkNum = CleanHisVal(Get(r, "lnk_num"));
                if (!string.IsNullOrEmpty(lnkNum)) item["lnkNum"] = lnkNum;
                item["category"] = category;
                item["categoryLabel"] = categoryLabel;
                item["typ1"] = typ1;
                item["typ2"] = typ2;
                item["takenAt"] = takenAt;
                item["date"] = isoDate;
                item["uno"] = uno;
                item["seqNo"] = seqNo;
                item["thumbUrl"] = "/api/mo/media-file?uno=" + encUno + "&w=360";
                item["imageUrl"] = "/api/mo/media-file?uno=" + encUno + "&w=1600";
                list.Add(item);
            }
            return list;
        }

        // ── 病房與床位查詢（bmbed + bmptbd） ──

        private static int ExtractWardFloor(string ward)
        {
            if (string.IsNullOrEmpty(ward)) return 0;
            int i = 0;
            while (i < ward.Length && char.IsDigit(ward[i])) i++;
            if (i == 0) return 0;
            int fl = 0;
            int.TryParse(ward.Substring(0, i), out fl);
            return fl;
        }

        private static string SanitizeWardCode(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return "";
            var sb = new System.Text.StringBuilder();
            foreach (char c in raw.Trim().ToUpperInvariant())
            {
                if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) sb.Append(c);
                if (sb.Length >= 8) break;
            }
            return sb.ToString();
        }

        private static int CompareNatural(string a, string b)
        {
            a = a ?? "";
            b = b ?? "";
            int ia = 0, ib = 0;
            while (ia < a.Length && ib < b.Length)
            {
                if (char.IsDigit(a[ia]) && char.IsDigit(b[ib]))
                {
                    long na = 0, nb = 0;
                    while (ia < a.Length && char.IsDigit(a[ia])) { na = na * 10 + (a[ia] - '0'); ia++; }
                    while (ib < b.Length && char.IsDigit(b[ib])) { nb = nb * 10 + (b[ib] - '0'); ib++; }
                    if (na != nb) return na.CompareTo(nb);
                }
                else
                {
                    int cmp = char.ToUpperInvariant(a[ia]).CompareTo(char.ToUpperInvariant(b[ib]));
                    if (cmp != 0) return cmp;
                    ia++; ib++;
                }
            }
            return (a.Length - ia).CompareTo(b.Length - ib);
        }

        public static Dictionary<string, object> QueryWardsSummary(
            Dictionary<string, string> doctorNameMap = null,
            Dictionary<string, string> divisionNameMap = null)
        {
            string osSrv = FindWorkingOsServer("");
            string sql =
                "SELECT ward, count(*) AS total," +
                " sum(CASE WHEN chart > 0 THEN 1 ELSE 0 END) AS occupied," +
                " sum(CASE WHEN sts = 'N' THEN 1 ELSE 0 END) AS vacant" +
                " FROM bmbed GROUP BY ward ORDER BY ward";
            var tbl = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect", sql, 7);

            var wards = new List<Dictionary<string, object>>();
            int totalOccupied = 0;
            int totalVacant = 0;
            foreach (var r in tbl.Rows)
            {
                string ward = CleanHisVal(Get(r, "ward")).ToUpperInvariant();
                if (string.IsNullOrEmpty(ward)) continue;
                int total = 0, occupied = 0, vacant = 0;
                double dTmp;
                if (double.TryParse(CleanHisVal(Get(r, "total")), NumberStyles.Any, CultureInfo.InvariantCulture, out dTmp)) total = (int)Math.Round(dTmp);
                if (double.TryParse(CleanHisVal(Get(r, "occupied")), NumberStyles.Any, CultureInfo.InvariantCulture, out dTmp)) occupied = (int)Math.Round(dTmp);
                if (double.TryParse(CleanHisVal(Get(r, "vacant")), NumberStyles.Any, CultureInfo.InvariantCulture, out dTmp)) vacant = (int)Math.Round(dTmp);

                int floor = ExtractWardFloor(ward);
                // 略過無住院病患的非樓層代碼（如 OPD/ER/NH/BI/DW 等）與已停用空樓層
                if (occupied == 0 && (floor == 0 || vacant == 0)) continue;
                if (occupied == 0 && (ward == "2F" || ward == "3R" || ward == "5D" || ward == "5F")) continue;

                totalOccupied += occupied;
                totalVacant += vacant;

                var w = new Dictionary<string, object>();
                w["ward"] = ward;
                w["floor"] = floor;
                w["floorLabel"] = floor > 0 ? (floor.ToString(CultureInfo.InvariantCulture) + "F") : "其他";
                w["total"] = total;
                w["occupied"] = occupied;
                w["vacant"] = vacant;
                wards.Add(w);
            }

            wards.Sort((a, b) =>
            {
                int fa = Convert.ToInt32(a["floor"]);
                int fb = Convert.ToInt32(b["floor"]);
                int ga = fa > 0 ? fa : 999;
                int gb = fb > 0 ? fb : 999;
                if (ga != gb) return ga.CompareTo(gb);
                return CompareNatural((string)a["ward"], (string)b["ward"]);
            });

            // 同時彙整目前在床病患的科別與主治醫師清單（供下拉選單使用）
            var divisions = new List<Dictionary<string, object>>();
            var doctors = new List<Dictionary<string, object>>();
            try
            {
                string sqlMeta =
                    "SELECT p.division, p.a_dr1" +
                    " FROM bmbed b, bmptbd p" +
                    " WHERE b.chart > 0 AND p.acc_no = b.acc_no";
                var tMeta = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect", sqlMeta, 7);

                var divCounts = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
                var drCounts = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
                var drDivMap = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                var missingDrs = new HashSet<string>();

                foreach (var r in tMeta.Rows)
                {
                    string dv = CleanHisVal(Get(r, "division"));
                    string dr = CleanHisVal(Get(r, "a_dr1"));
                    if (!string.IsNullOrEmpty(dv))
                    {
                        int c; divCounts.TryGetValue(dv, out c); divCounts[dv] = c + 1;
                    }
                    if (IsValidDrCode(dr))
                    {
                        int c; drCounts.TryGetValue(dr, out c); drCounts[dr] = c + 1;
                        if (!string.IsNullOrEmpty(dv) && !drDivMap.ContainsKey(dr)) drDivMap[dr] = dv;
                        if (doctorNameMap == null || !doctorNameMap.ContainsKey(dr)) missingDrs.Add(dr);
                    }
                }

                if (missingDrs.Count > 0 && doctorNameMap != null)
                {
                    try
                    {
                        var qList = new List<string>();
                        foreach (var dc in missingDrs) qList.Add("'" + dc + "'");
                        var tEmp = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                            "SELECT emp_no, emp_nam FROM psepbdat WHERE emp_no IN (" + string.Join(",", qList.ToArray()) + ")", 7);
                        foreach (var er in tEmp.Rows)
                        {
                            string eno = CleanHisVal(Get(er, "emp_no"));
                            string enam = CleanHisVal(Get(er, "emp_nam"));
                            if (!string.IsNullOrEmpty(eno) && !string.IsNullOrEmpty(enam))
                                doctorNameMap[eno] = enam;
                        }
                    }
                    catch { }
                }

                foreach (var kv in divCounts)
                {
                    string dname = (divisionNameMap != null && divisionNameMap.ContainsKey(kv.Key)) ? divisionNameMap[kv.Key] : kv.Key;
                    divisions.Add(new Dictionary<string, object>
                    {
                        { "code", kv.Key },
                        { "name", dname },
                        { "count", kv.Value }
                    });
                }
                divisions.Sort((a, b) =>
                {
                    int ca = Convert.ToInt32(a["count"]);
                    int cb = Convert.ToInt32(b["count"]);
                    if (ca != cb) return cb.CompareTo(ca);
                    return CompareNatural((string)a["code"], (string)b["code"]);
                });

                foreach (var kv in drCounts)
                {
                    string nm = (doctorNameMap != null && doctorNameMap.ContainsKey(kv.Key)) ? doctorNameMap[kv.Key] : kv.Key;
                    string dv = drDivMap.ContainsKey(kv.Key) ? drDivMap[kv.Key] : "";
                    string dname = (!string.IsNullOrEmpty(dv) && divisionNameMap != null && divisionNameMap.ContainsKey(dv)) ? divisionNameMap[dv] : dv;
                    doctors.Add(new Dictionary<string, object>
                    {
                        { "code", kv.Key },
                        { "name", nm },
                        { "division", dv },
                        { "divisionName", dname },
                        { "count", kv.Value }
                    });
                }
                doctors.Sort((a, b) =>
                {
                    int ca = Convert.ToInt32(a["count"]);
                    int cb = Convert.ToInt32(b["count"]);
                    if (ca != cb) return cb.CompareTo(ca);
                    return string.Compare((string)a["name"], (string)b["name"], StringComparison.Ordinal);
                });
            }
            catch { }

            var res = new Dictionary<string, object>();
            res["wards"] = wards;
            res["divisions"] = divisions;
            res["doctors"] = doctors;
            res["totalOccupied"] = totalOccupied;
            res["totalVacant"] = totalVacant;
            return res;
        }

        public static List<Dictionary<string, object>> QueryWardBeds(
            string wardFilter,
            string floorFilter,
            string divFilter,
            string drFilter,
            string searchQuery,
            bool includeEmpty,
            Dictionary<string, string> doctorNameMap,
            Dictionary<string, string> divisionNameMap,
            string moServer = "")
        {
            string osSrv = FindWorkingOsServer("");
            string cleanWard = SanitizeWardCode(wardFilter);
            string cleanFloor = (floorFilter ?? "").Trim().ToLowerInvariant();
            string cleanDiv = SanitizeWardCode(divFilter);
            string cleanDr = SanitizeWardCode(drFilter);
            string q = (searchQuery ?? "").Trim();
            int floorNum = 0;
            bool isOtherFloor = (cleanFloor == "other" || cleanFloor == "0");
            if (!isOtherFloor && !string.IsNullOrEmpty(cleanFloor))
            {
                string digits = cleanFloor.EndsWith("f") ? cleanFloor.Substring(0, cleanFloor.Length - 1) : cleanFloor;
                int.TryParse(digits, out floorNum);
            }

            var where = new List<string>();
            if (!string.IsNullOrEmpty(cleanWard))
            {
                where.Add("b.ward = '" + cleanWard + "'");
                if (!includeEmpty || !string.IsNullOrEmpty(q))
                    where.Add("b.chart > 0");
                else
                    where.Add("b.sts IN ('I','A','N')");
            }
            else if (floorNum > 0)
            {
                where.Add("b.ward LIKE '" + floorNum.ToString(CultureInfo.InvariantCulture) + "%'");
                if (!includeEmpty || !string.IsNullOrEmpty(q))
                    where.Add("b.chart > 0");
                else
                    where.Add("b.sts IN ('I','A','N')");
            }
            else
            {
                where.Add("b.chart > 0");
            }

            if (!string.IsNullOrEmpty(cleanDiv))
                where.Add("p.division = '" + cleanDiv + "'");
            if (!string.IsNullOrEmpty(cleanDr))
                where.Add("(p.a_dr1 = '" + cleanDr + "' OR p.a_dr2 = '" + cleanDr + "' OR p.a_dr3 = '" + cleanDr + "' OR p.a_dr4 = '" + cleanDr + "')");

            string pJoin = (!string.IsNullOrEmpty(cleanDiv) || !string.IsNullOrEmpty(cleanDr)) ? "bmptbd p" : "outer bmptbd p";
            string sql =
                "SELECT b.ward, b.room, b.bed, b.sts, b.class, b.isolat, b.chart, b.acc_no," +
                " b.nam, b.sex, b.born_yy," +
                " p.division, p.a_dr1, p.admit_dat, p.diag1, p.diag2, p.diag3, p.visit_no," +
                " m.born_mmdd, m.id_no, v.vsn" +
                " FROM bmbed b, " + pJoin + ", outer mrpbd1 m, outer mrvcsn v" +
                " WHERE " + string.Join(" AND ", where.ToArray()) +
                " AND p.acc_no = b.acc_no" +
                " AND m.chart = b.chart" +
                " AND v.chart = b.chart AND v.visit_no = p.visit_no" +
                " ORDER BY b.ward, b.room, b.bed";

            var tbl = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect", sql, 7);

            // 批次補查缺漏的主治醫師姓名
            var missingDrs = new HashSet<string>();
            foreach (var r in tbl.Rows)
            {
                string dr1 = CleanHisVal(Get(r, "a_dr1"));
                if (IsValidDrCode(dr1) && (doctorNameMap == null || !doctorNameMap.ContainsKey(dr1)))
                    missingDrs.Add(dr1);
            }
            if (missingDrs.Count > 0 && doctorNameMap != null)
            {
                try
                {
                    var qList = new List<string>();
                    foreach (var dc in missingDrs) qList.Add("'" + dc + "'");
                    var tEmp = GetTableWithSql(osSrv, OSQRY_CLSID, "dspSelect",
                        "SELECT emp_no, emp_nam FROM psepbdat WHERE emp_no IN (" + string.Join(",", qList.ToArray()) + ")", 7);
                    foreach (var er in tEmp.Rows)
                    {
                        string eno = CleanHisVal(Get(er, "emp_no"));
                        string enam = CleanHisVal(Get(er, "emp_nam"));
                        if (!string.IsNullOrEmpty(eno) && !string.IsNullOrEmpty(enam))
                            doctorNameMap[eno] = enam;
                    }
                }
                catch { }
            }

            string qNorm = q.ToUpperInvariant();
            string qCompact = qNorm.Replace("-", "").Replace(" ", "");
            var list = new List<Dictionary<string, object>>();

            foreach (var r in tbl.Rows)
            {
                string ward = CleanHisVal(Get(r, "ward")).ToUpperInvariant();
                int fl = ExtractWardFloor(ward);
                if (floorNum > 0 && fl != floorNum) continue;
                if (isOtherFloor && fl != 0) continue;

                string room = CleanHisVal(Get(r, "room"));
                string bed = CleanHisVal(Get(r, "bed"));
                string bedNumber = (string.IsNullOrEmpty(bed) || bed == "#") ? room : (room + "-" + bed);
                string sts = CleanHisVal(Get(r, "sts")).ToUpperInvariant();
                int vsnInt = 0;
                int.TryParse(CleanHisVal(Get(r, "vsn")), out vsnInt);
                string bedClass = CleanHisVal(Get(r, "class"));
                string isolat = CleanHisVal(Get(r, "isolat")).ToUpperInvariant();

                int chartInt = 0;
                int.TryParse(CleanHisVal(Get(r, "chart")), out chartInt);
                bool occupied = chartInt > 0;
                string chartStr = occupied ? chartInt.ToString(CultureInfo.InvariantCulture) : "";

                string name = occupied ? CleanHisVal(Get(r, "nam")) : "";
                string sexRaw = CleanHisVal(Get(r, "sex"));
                string gender = (sexRaw == "1") ? "M" : (sexRaw == "2" ? "F" : "");
                int age = occupied ? CalcAgeFromRoc(Get(r, "born_yy"), Get(r, "born_mmdd")) : -1;
                string idNo = occupied ? CleanHisVal(Get(r, "id_no")).ToUpperInvariant() : "";

                string divCode = CleanHisVal(Get(r, "division"));
                string divName = "";
                if (!string.IsNullOrEmpty(divCode) && divisionNameMap != null && divisionNameMap.ContainsKey(divCode))
                    divName = divisionNameMap[divCode];

                string dr1 = CleanHisVal(Get(r, "a_dr1"));
                string drName = "";
                if (!string.IsNullOrEmpty(dr1) && doctorNameMap != null && doctorNameMap.ContainsKey(dr1))
                    drName = doctorNameMap[dr1];

                string admitDate = occupied ? FormatIsoDate(Get(r, "admit_dat")) : "";
                int admitDays = 0;
                if (!string.IsNullOrEmpty(admitDate))
                {
                    DateTime admDt;
                    if (DateTime.TryParseExact(admitDate, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out admDt))
                        admitDays = Math.Max(1, (DateTime.Today - admDt.Date).Days + 1);
                }

                var diags = new List<string>();
                if (occupied)
                {
                    foreach (var dk in new[] { "diag1", "diag2", "diag3" })
                    {
                        var dv = CleanHisVal(Get(r, dk));
                        if (!string.IsNullOrEmpty(dv)) diags.Add(dv);
                    }
                }
                var translatedIcd = diags.Count > 0 ? TranslateIcd10Items(diags) : new List<string>();
                string diagnosis = translatedIcd.Count > 0 ? translatedIcd[0] : "";

                if (!string.IsNullOrEmpty(qNorm))
                {
                    string bedCompact = bedNumber.ToUpperInvariant().Replace("-", "").Replace(" ", "");
                    bool hit =
                        bedNumber.ToUpperInvariant().Contains(qNorm) ||
                        bedCompact.Contains(qCompact) ||
                        ward.Contains(qNorm) ||
                        chartStr.Contains(qNorm) ||
                        (!string.IsNullOrEmpty(name) && name.ToUpperInvariant().Contains(qNorm)) ||
                        (!string.IsNullOrEmpty(idNo) && idNo.Contains(qNorm)) ||
                        (!string.IsNullOrEmpty(drName) && drName.ToUpperInvariant().Contains(qNorm)) ||
                        (!string.IsNullOrEmpty(divName) && divName.ToUpperInvariant().Contains(qNorm));
                    if (!hit) continue;
                }

                var item = new Dictionary<string, object>();
                item["ward"] = ward;
                item["floor"] = fl;
                item["floorLabel"] = fl > 0 ? (fl.ToString(CultureInfo.InvariantCulture) + "F") : "其他";
                item["room"] = room;
                item["bed"] = bed;
                item["bedNumber"] = bedNumber;
                item["sts"] = sts;
                item["occupied"] = occupied;
                item["bedClass"] = bedClass;
                item["isolat"] = isolat == "Y";
                item["chartNumber"] = chartStr;
                item["name"] = name;
                item["gender"] = gender;
                item["age"] = age >= 0 ? (object)age : null;
                item["idNo"] = idNo;
                item["division"] = divCode;
                item["divisionName"] = divName;
                item["doctorCode"] = dr1;
                item["doctorName"] = drName;
                item["admissionDate"] = admitDate;
                item["admitDays"] = admitDays;
                item["visitNo"] = vsnInt;
                item["diagnosis"] = diagnosis;
                item["icd10Codes"] = string.Join("；", diags);
                list.Add(item);
            }

            // 優先補抓 POMR 問題清單第一個作為主診斷（內建 5 分鐘快取＋並行查詢，維持高速度）
            var pomrTargets = new List<Dictionary<string, object>>();
            foreach (var it in list)
            {
                if ((bool)it["occupied"] && Convert.ToInt32(it["visitNo"]) > 0 && !string.IsNullOrEmpty((string)it["chartNumber"]))
                    pomrTargets.Add(it);
            }
            if (pomrTargets.Count > 0 && pomrTargets.Count <= 80)
            {
                try
                {
                    string useMo = !string.IsNullOrEmpty(moServer) ? moServer : FindWorkingMoServer("");
                    if (!string.IsNullOrEmpty(useMo))
                    {
                        var pOpts = new System.Threading.Tasks.ParallelOptions { MaxDegreeOfParallelism = 6 };
                        System.Threading.Tasks.Parallel.ForEach(pomrTargets, pOpts, it =>
                        {
                            try
                            {
                                int cNo = 0;
                                int.TryParse((string)it["chartNumber"], out cNo);
                                int vNo = Convert.ToInt32(it["visitNo"]);
                                if (cNo <= 0 || vNo <= 0) return;
                                var pomr = QueryPomrProblems(useMo, cNo, vNo, true);
                                if (pomr != null && pomr.Count > 0)
                                {
                                    it["diagnosis"] = pomr[0];
                                    it["problems"] = pomr;
                                }
                            }
                            catch { }
                        });
                    }
                }
                catch { }
            }

            list.Sort((a, b) =>
            {
                int fa = Convert.ToInt32(a["floor"]);
                int fb = Convert.ToInt32(b["floor"]);
                int ga = fa > 0 ? fa : 999;
                int gb = fb > 0 ? fb : 999;
                if (ga != gb) return ga.CompareTo(gb);
                int cw = CompareNatural((string)a["ward"], (string)b["ward"]);
                if (cw != 0) return cw;
                return CompareNatural((string)a["bedNumber"], (string)b["bedNumber"]);
            });

            return list;
        }
    }
}
