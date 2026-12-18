using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Xml;
using ComTypes = System.Runtime.InteropServices.ComTypes;

namespace OrClientTool
{
    [ComImport]
    [Guid("00020400-0000-0000-C000-000000000046")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IDispatchRaw
    {
        int GetTypeInfoCount(out uint pctinfo);
        int GetTypeInfo(uint iTInfo, uint lcid, out IntPtr ppTInfo);
        int GetIDsOfNames(
            ref Guid riid,
            [MarshalAs(UnmanagedType.LPArray, ArraySubType = UnmanagedType.LPWStr)] string[] rgszNames,
            uint cNames,
            uint lcid,
            [Out, MarshalAs(UnmanagedType.LPArray)] int[] rgDispId);

        [PreserveSig]
        int Invoke(
            int dispIdMember,
            ref Guid riid,
            uint lcid,
            ushort wFlags,
            ref ComTypes.DISPPARAMS pDispParams,
            IntPtr pVarResult,
            IntPtr pExcepInfo,
            out uint puArgErr);
    }

    public class MidasFieldDef
    {
        public string Name;
        public int FieldType;   // low 6 bits of type word
        public int TypeFlags;   // upper bits
        public int Size;        // length / subtype info
        public string SubType;
        public int Width;
    }

    public class MidasTable
    {
        public List<MidasFieldDef> Fields = new List<MidasFieldDef>();
        public List<Dictionary<string, string>> Rows = new List<Dictionary<string, string>>();
    }

    public static class MidasClient
    {
        public static readonly Guid ORSERVER_CLSID = new Guid("4CBF6CDA-7E7E-4606-AF89-B6D0278F6E5E");
        public const string DefaultServer = "wctapf4.sltung.com.tw";
        private static readonly Encoding Big5 = Encoding.GetEncoding(950);
        private static readonly object _orLock = new object();
        private static string _cachedOrServer = "";

        public static string CurrentServer
        {
            get { lock (_orLock) { return _cachedOrServer; } }
        }

        [DllImport("oleaut32.dll")]
        private static extern int VariantClear(IntPtr pvarg);

        private static int VarSize { get { return IntPtr.Size == 8 ? 24 : 16; } }

        private static bool ProbeOrServer(string srv, int timeoutMs)
        {
            try
            {
                using (var tcp = new System.Net.Sockets.TcpClient())
                {
                    var ar = tcp.BeginConnect(srv, 135, null, null);
                    if (!ar.AsyncWaitHandle.WaitOne(800) || !tcp.Connected) return false;
                    tcp.EndConnect(ar);
                }
            }
            catch { return false; }

            bool ok = false;
            var done = new System.Threading.ManualResetEvent(false);
            int owners = 2;
            var th = new System.Threading.Thread(() =>
            {
                try
                {
                    Type t = Type.GetTypeFromCLSID(ORSERVER_CLSID, srv, true);
                    object raw = Activator.CreateInstance(t);
                    Marshal.ReleaseComObject(raw);
                    ok = true;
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
            done.WaitOne(timeoutMs);
            if (System.Threading.Interlocked.Decrement(ref owners) == 0) done.Dispose();
            return ok;
        }

        public static string FindWorkingServer(string preferredServer, string excludeServer = "")
        {
            if (string.IsNullOrWhiteSpace(preferredServer))
            {
                lock (_orLock)
                {
                    if (!string.IsNullOrEmpty(_cachedOrServer) &&
                        !string.Equals(_cachedOrServer, excludeServer, StringComparison.OrdinalIgnoreCase))
                        return _cachedOrServer;
                }
            }

            var candidates = new List<string>();
            if (!string.IsNullOrWhiteSpace(preferredServer))
                candidates.Add(preferredServer.Trim());
            if (!candidates.Contains(DefaultServer))
                candidates.Add(DefaultServer);

            string lstPath = @"C:\ntiersrv.lst";
            if (File.Exists(lstPath))
            {
                foreach (var line in File.ReadAllLines(lstPath))
                {
                    var s = line.Trim();
                    if (!string.IsNullOrEmpty(s) && !candidates.Contains(s))
                        candidates.Add(s);
                }
            }

            foreach (var srv in candidates)
            {
                if (!string.IsNullOrEmpty(excludeServer) &&
                    string.Equals(srv, excludeServer, StringComparison.OrdinalIgnoreCase))
                    continue;
                if (ProbeOrServer(srv, 3500))
                {
                    lock (_orLock) { _cachedOrServer = srv; }
                    return srv;
                }
            }
            throw new Exception("無法連線至任何 ORSERVER 伺服器 (已嘗試 " + string.Join(", ", candidates) + ")");
        }

        private static T RunWithTimeout<T>(Func<T> action, int timeoutMs, string server)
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
                throw new TimeoutException("ORSERVER DCOM 呼叫逾時 (" + server + ", " + timeoutMs + "ms)");
            if (captured != null)
                throw captured;
            if (!completed)
                throw new Exception("ORSERVER 呼叫未完成 (" + server + ")");
            return result;
        }

        private static T ExecuteWithOrFailover<T>(string server, int timeoutMs, Func<string, T> action)
        {
            string target;
            lock (_orLock)
            {
                target = !string.IsNullOrEmpty(_cachedOrServer) ? _cachedOrServer : server;
            }
            if (string.IsNullOrWhiteSpace(target))
                target = FindWorkingServer("");

            try
            {
                return RunWithTimeout(() => action(target), timeoutMs, target);
            }
            catch (Exception ex)
            {
                string msg = ex.Message ?? "";
                if (msg.StartsWith("ORSERVER 錯誤", StringComparison.Ordinal)) throw;

                lock (_orLock)
                {
                    if (string.Equals(_cachedOrServer, target, StringComparison.OrdinalIgnoreCase))
                        _cachedOrServer = "";
                }
                string nextSrv = "";
                try { nextSrv = FindWorkingServer("", target); } catch { }
                if (!string.IsNullOrEmpty(nextSrv) && !string.Equals(nextSrv, target, StringComparison.OrdinalIgnoreCase))
                {
                    return RunWithTimeout(() => action(nextSrv), timeoutMs, nextSrv);
                }
                throw;
            }
        }

        public static byte[] GetRecordsRaw(string server, string provider, int count, int options, string cmdText, object paramsObj, out int recsOut)
        {
            int localRecsOut = 0;
            byte[] res = ExecuteWithOrFailover(server, 12000, srv =>
            {
                int rOut;
                byte[] b = GetRecordsRawOnce(srv, provider, count, options, cmdText, paramsObj, out rOut);
                localRecsOut = rOut;
                return b;
            });
            recsOut = localRecsOut;
            return res;
        }

        private static byte[] GetRecordsRawOnce(string server, string provider, int count, int options, string cmdText, object paramsObj, out int recsOut)
        {
            Type t = Type.GetTypeFromCLSID(ORSERVER_CLSID, server, true);
            object raw = Activator.CreateInstance(t);
            try
            {
                IDispatchRaw disp = (IDispatchRaw)raw;
                Guid iidNull = Guid.Empty;
                int[] dispIds = new int[1];
                int hr = disp.GetIDsOfNames(ref iidNull, new string[] { "AS_GetRecords" }, 1, 0, dispIds);
                if (hr != 0) Marshal.ThrowExceptionForHR(hr);

                int vs = VarSize;
                IntPtr vOwnerVal = Marshal.AllocCoTaskMem(vs);
                IntPtr vParamsVal = Marshal.AllocCoTaskMem(vs);
                IntPtr pRecsOut = Marshal.AllocCoTaskMem(4);
                IntPtr rgvarg = Marshal.AllocCoTaskMem(vs * 7);
                IntPtr pVarResult = Marshal.AllocCoTaskMem(vs);
                IntPtr pExcep = Marshal.AllocCoTaskMem(64);

                ZeroMem(vOwnerVal, vs);
                ZeroMem(vParamsVal, vs);
                ZeroMem(pVarResult, vs);
                ZeroMem(rgvarg, vs * 7);
                ZeroMem(pExcep, 64);
                Marshal.WriteInt32(pRecsOut, 0);

                try
                {
                    if (paramsObj != null) Marshal.GetNativeVariantForObject(paramsObj, vParamsVal);

                    // Reverse arg order for IDispatch::Invoke
                    // [0] OwnerData (VT_BYREF | VT_VARIANT)
                    Marshal.WriteInt16(rgvarg, 0 * vs, (short)(0x4000 | 12));
                    Marshal.WriteIntPtr(rgvarg, 0 * vs + 8, vOwnerVal);

                    // [1] Params (VT_BYREF | VT_VARIANT)
                    Marshal.WriteInt16(rgvarg, 1 * vs, (short)(0x4000 | 12));
                    Marshal.WriteIntPtr(rgvarg, 1 * vs + 8, vParamsVal);

                    // [2] CommandText
                    Marshal.GetNativeVariantForObject(cmdText ?? "", IntPtr.Add(rgvarg, 2 * vs));

                    // [3] Options
                    Marshal.GetNativeVariantForObject(options, IntPtr.Add(rgvarg, 3 * vs));

                    // [4] RecsOut (VT_BYREF | VT_I4)
                    Marshal.WriteInt16(rgvarg, 4 * vs, (short)(0x4000 | 3));
                    Marshal.WriteIntPtr(rgvarg, 4 * vs + 8, pRecsOut);

                    // [5] Count
                    Marshal.GetNativeVariantForObject(count, IntPtr.Add(rgvarg, 5 * vs));

                    // [6] ProviderName
                    Marshal.GetNativeVariantForObject(provider, IntPtr.Add(rgvarg, 6 * vs));

                    ComTypes.DISPPARAMS dp = new ComTypes.DISPPARAMS();
                    dp.rgvarg = rgvarg;
                    dp.cArgs = 7;
                    dp.cNamedArgs = 0;
                    dp.rgdispidNamedArgs = IntPtr.Zero;

                    uint argErr = 0;
                    hr = disp.Invoke(dispIds[0], ref iidNull, 0, 1, ref dp, pVarResult, pExcep, out argErr);
                    if (hr != 0)
                    {
                        if (hr == unchecked((int)0x80020009))
                        {
                            ComTypes.EXCEPINFO ei = (ComTypes.EXCEPINFO)Marshal.PtrToStructure(pExcep, typeof(ComTypes.EXCEPINFO));
                            throw new Exception("ORSERVER 錯誤: " + ei.bstrDescription + (string.IsNullOrEmpty(ei.bstrSource) ? "" : " (" + ei.bstrSource + ")"));
                        }
                        Marshal.ThrowExceptionForHR(hr);
                    }

                    recsOut = Marshal.ReadInt32(pRecsOut);
                    object resObj = Marshal.GetObjectForNativeVariant(pVarResult);
                    return resObj as byte[];
                }
                finally
                {
                    VariantClear(vOwnerVal);
                    VariantClear(vParamsVal);
                    VariantClear(pVarResult);
                    VariantClear(IntPtr.Add(rgvarg, 2 * vs));
                    VariantClear(IntPtr.Add(rgvarg, 6 * vs));
                    Marshal.FreeCoTaskMem(vOwnerVal);
                    Marshal.FreeCoTaskMem(vParamsVal);
                    Marshal.FreeCoTaskMem(pRecsOut);
                    Marshal.FreeCoTaskMem(rgvarg);
                    Marshal.FreeCoTaskMem(pVarResult);
                    Marshal.FreeCoTaskMem(pExcep);
                }
            }
            finally
            {
                Marshal.ReleaseComObject(raw);
            }
        }

        private static void ZeroMem(IntPtr ptr, int len)
        {
            for (int i = 0; i < len; i++) Marshal.WriteByte(ptr, i, 0);
        }

        public static MidasTable QueryDivisions(string server)
        {
            int recsOut;
            byte[] data = GetRecordsRaw(server, "dspDivision", -1, 7, "", null, out recsOut);
            return ParsePacket(data);
        }

        public static MidasTable QueryOrDivOpr(string server, string division, string startDate, string endDate)
        {
            object[] p = new object[]
            {
                new object[] { "division", division, 1, 1, 0, 0, 0 },
                new object[] { "opr_dat1", startDate, 1, 1, 0, 0, 0 },
                new object[] { "opr_dat2", endDate, 1, 1, 0, 0, 0 }
            };
            int recsOut;
            byte[] data = GetRecordsRaw(server, "dspOrdivopr", -1, 3, "", p, out recsOut);
            return ParsePacket(data);
        }

        public static MidasTable QueryByDoctor(string server, short doctorCode, DateTime startDate, DateTime endDate)
        {
            object[] p = new object[]
            {
                new object[] { "opr_dr", doctorCode, 2, 1, 0, 0, 0 },
                new object[] { "opr_dat1", startDate.Date, 9, 1, 0, 0, 0 },
                new object[] { "opr_dat2", endDate.Date, 9, 1, 0, 0, 0 },
                new object[] { "tc1_1", "0", 1, 1, 0, 0, 0 },
                new object[] { "tc1_2", "9", 1, 1, 0, 0, 0 }
            };
            int recsOut;
            byte[] data = GetRecordsRaw(server, "dspOrdctopr", -1, 3, "", p, out recsOut);
            return ParsePacket(data);
        }

        public static MidasTable QueryByChart(string server, int chartNo, DateTime startDate, DateTime endDate)
        {
            var merged = new MidasTable();
            DateTime d1 = startDate.Date;
            DateTime d2 = endDate.Date;
            if (d2 < d1) { var tmp = d1; d1 = d2; d2 = tmp; }
            if ((d2 - d1).TotalDays > 60)
                throw new Exception("病歷號查詢的日期區間最多支援 60 天，請縮小日期範圍。");

            for (DateTime d = d1; d <= d2; d = d.AddDays(1))
            {
                object[] p = new object[]
                {
                    new object[] { "opr_dat", d, 9, 1, 0, 0, 0 },
                    new object[] { "chart", chartNo, 3, 1, 0, 0, 0 }
                };
                int recsOut;
                byte[] data = GetRecordsRaw(server, "dspOroprreg_chart", -1, 3, "", p, out recsOut);
                var part = ParsePacket(data);
                if (merged.Fields.Count == 0 && part.Fields.Count > 0) merged.Fields = part.Fields;
                merged.Rows.AddRange(part.Rows);
            }
            return merged;
        }

        public static MidasTable QueryByRoom(string server, string roomNo, DateTime startDate, DateTime endDate)
        {
            string rm = (roomNo ?? "").Trim();
            if (rm.Length == 1 && char.IsDigit(rm[0])) rm = "0" + rm;

            var merged = new MidasTable();
            DateTime d1 = startDate.Date;
            DateTime d2 = endDate.Date;
            if (d2 < d1) { var tmp = d1; d1 = d2; d2 = tmp; }
            if ((d2 - d1).TotalDays > 31)
                throw new Exception("房號查詢的日期區間最多支援 31 天，請縮小日期範圍。");

            for (DateTime d = d1; d <= d2; d = d.AddDays(1))
            {
                object[] p = new object[]
                {
                    new object[] { "opr_room", rm, 1, 1, 0, 0, 0 },
                    new object[] { "api_room", "", 1, 1, 0, 0, 0 },
                    new object[] { "opr_dat", d, 9, 1, 0, 0, 0 }
                };
                int recsOut;
                byte[] data = GetRecordsRaw(server, "dspOroprreg", -1, 3, "", p, out recsOut);
                var part = ParsePacket(data);
                if (merged.Fields.Count == 0 && part.Fields.Count > 0) merged.Fields = part.Fields;
                merged.Rows.AddRange(part.Rows);
            }
            return merged;
        }

        public static List<string> GetOprRooms(string server)
        {
            return ExecuteWithOrFailover(server, 8000, srv =>
            {
                var list = new List<string>();
                Type t = Type.GetTypeFromCLSID(ORSERVER_CLSID, srv, true);
                object raw = Activator.CreateInstance(t);
                try
                {
                    object res = t.InvokeMember("GetOprRoom", System.Reflection.BindingFlags.InvokeMethod, null, raw, null);
                    var arr = res as Array;
                    if (arr != null)
                    {
                        foreach (var item in arr)
                        {
                            if (item != null)
                            {
                                string s = item.ToString().Trim();
                                if (!string.IsNullOrEmpty(s)) list.Add(s);
                            }
                        }
                    }
                }
                finally
                {
                    Marshal.ReleaseComObject(raw);
                }
                return list;
            });
        }

        public static List<string[]> GetAllOprDoctors(string server)
        {
            return InvokeDoctorListMethod(server, "GetAllOprDoctor", null);
        }

        public static List<string[]> GetDivDoctors(string server, int divisionCode)
        {
            return InvokeDoctorListMethod(server, "GetDivDoctor", new object[] { divisionCode });
        }

        private static List<string[]> InvokeDoctorListMethod(string server, string methodName, object[] args)
        {
            return ExecuteWithOrFailover(server, 8000, srv =>
            {
                var list = new List<string[]>();
                Type t = Type.GetTypeFromCLSID(ORSERVER_CLSID, srv, true);
                object raw = Activator.CreateInstance(t);
                try
                {
                    object res = t.InvokeMember(methodName, System.Reflection.BindingFlags.InvokeMethod, null, raw, args);
                    var arr = res as Array;
                    if (arr != null)
                    {
                        foreach (var item in arr)
                        {
                            var pair = item as Array;
                            if (pair != null && pair.Length >= 2)
                            {
                                string code = pair.GetValue(0) != null ? pair.GetValue(0).ToString().Trim() : "";
                                string name = pair.GetValue(1) != null ? pair.GetValue(1).ToString().Trim() : "";
                                if (!string.IsNullOrEmpty(code)) list.Add(new string[] { code, name });
                            }
                        }
                    }
                }
                finally
                {
                    Marshal.ReleaseComObject(raw);
                }
                return list;
            });
        }

        public static MidasTable ParsePacket(byte[] data)
        {
            if (data == null || data.Length == 0)
                return new MidasTable();

            // Check for MIDAS binary magic: 96 19 E0 BD
            if (data.Length >= 4 && data[0] == 0x96 && data[1] == 0x19 && data[2] == 0xE0 && data[3] == 0xBD)
            {
                return ParseBinaryPacket(data);
            }

            // Otherwise try XML DATAPACKET
            byte[] fixedBytes = FixBig5SplitXmlEntities(data);
            string xmlStr = Big5.GetString(fixedBytes);
            return ParseXmlPacket(xmlStr);
        }

        // Delphi MIDAS XML serializer escapes 0x5C ('\') as "&#092;" byte-by-byte even when
        // 0x5C is the 2nd byte of a Big5 character (許/功/蓋/閱/餐/擺/淚/么/茶...).
        // Reassemble [Big5 lead 0x81..0xFE] + "&#NNN;" (where NNN is a valid Big5 trail byte 0x40..0x7E or 0xA1..0xFE)
        // back into the 2-byte Big5 sequence before Big5.GetString().
        private static byte[] FixBig5SplitXmlEntities(byte[] data)
        {
            if (data == null || data.Length < 6) return data;
            var ms = new MemoryStream(data.Length);
            int i = 0;
            int n = data.Length;
            while (i < n)
            {
                byte b = data[i];
                if (b >= 0x81 && b <= 0xFE && i + 5 < n && data[i + 1] == (byte)'&' && data[i + 2] == (byte)'#')
                {
                    int j = i + 3;
                    int val = 0;
                    int digits = 0;
                    while (j < n && digits < 4 && data[j] >= (byte)'0' && data[j] <= (byte)'9')
                    {
                        val = val * 10 + (data[j] - (byte)'0');
                        j++;
                        digits++;
                    }
                    if (digits > 0 && j < n && data[j] == (byte)';' &&
                        ((val >= 0x40 && val <= 0x7E) || (val >= 0xA1 && val <= 0xFE)))
                    {
                        ms.WriteByte(b);
                        ms.WriteByte((byte)val);
                        i = j + 1;
                        continue;
                    }
                }
                ms.WriteByte(b);
                i++;
            }
            return ms.ToArray();
        }

        private static MidasTable ParseXmlPacket(string xmlStr)
        {
            var table = new MidasTable();
            var doc = new XmlDocument();
            doc.LoadXml(xmlStr);

            var fieldNodes = doc.SelectNodes("//METADATA/FIELDS/FIELD");
            if (fieldNodes != null)
            {
                foreach (XmlNode fn in fieldNodes)
                {
                    var fd = new MidasFieldDef();
                    fd.Name = fn.Attributes["attrname"] != null ? fn.Attributes["attrname"].Value : "";
                    table.Fields.Add(fd);
                }
            }

            var rowNodes = doc.SelectNodes("//ROWDATA/ROW");
            if (rowNodes != null)
            {
                foreach (XmlNode rn in rowNodes)
                {
                    var row = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                    if (rn.Attributes != null)
                    {
                        foreach (XmlAttribute attr in rn.Attributes)
                        {
                            row[attr.Name] = attr.Value;
                        }
                    }
                    table.Rows.Add(row);
                }
            }
            return table;
        }

        // MIDAS Binary DataPacket parser (Delphi ClientDataSet / DSIntf format)
        // Header (24 bytes):
        //   0..3:   96 19 E0 BD (magic)
        //   4..7:   int32 version (1)
        //   8..11:  int32 headerSize (0x18 = 24)
        //   12..13: uint16 fieldCount
        //   14..15: uint16 optionalParamCount
        //   16..19: int32 rowCount
        //   20..23: int32 metadataSize (offset from start to row data)
        public static MidasTable ParseBinaryPacket(byte[] data)
        {
            var table = new MidasTable();
            using (var ms = new MemoryStream(data))
            using (var br = new BinaryReader(ms))
            {
                uint magic = br.ReadUInt32();
                int version = br.ReadInt32();
                int headerSize = br.ReadInt32();
                ushort fieldCount = br.ReadUInt16();
                int rowCount = br.ReadInt32();
                int headerProps = br.ReadInt32();
                ushort metaSize = br.ReadUInt16();

                ms.Position = headerSize;

                // Read field descriptors
                for (int i = 0; i < fieldCount; i++)
                {
                    byte nameLen = br.ReadByte();
                    string name = Big5.GetString(br.ReadBytes(nameLen));
                    ushort size = br.ReadUInt16();
                    ushort fieldTypeWord = br.ReadUInt16();
                    ushort attrFlags = br.ReadUInt16();
                    ushort fOptCount = br.ReadUInt16();

                    var fd = new MidasFieldDef
                    {
                        Name = name,
                        Size = size,
                        FieldType = fieldTypeWord & 0x3F,
                        TypeFlags = fieldTypeWord
                    };

                    for (int p = 0; p < fOptCount; p++)
                    {
                        string pName;
                        object pVal = ReadOptParam(br, out pName);
                        if (string.Equals(pName, "SUBTYPE", StringComparison.OrdinalIgnoreCase) && pVal != null)
                            fd.SubType = pVal.ToString();
                        else if (string.Equals(pName, "WIDTH", StringComparison.OrdinalIgnoreCase) && pVal != null)
                            fd.Width = Convert.ToInt32(pVal);
                    }
                    table.Fields.Add(fd);
                }

                // Skip dataset-level optional params by jumping directly to metaSize (start of row data)
                if (metaSize > ms.Position && metaSize <= data.Length)
                    ms.Position = metaSize;

                // Status byte per row + null-bitmask: 2 bits per field (ceil(fieldCount * 2 / 8) = (fieldCount + 3) / 4 bytes)
                int nullMaskBytes = (fieldCount + 3) / 4;

                for (int r = 0; r < rowCount && ms.Position < ms.Length; r++)
                {
                    byte rowStatus = br.ReadByte();
                    byte[] nullMask = br.ReadBytes(nullMaskBytes);
                    var row = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

                    for (int f = 0; f < fieldCount; f++)
                    {
                        var fd = table.Fields[f];
                        int bitPair = (nullMask[f / 4] >> ((f % 4) * 2)) & 0x03;
                        bool isNull = (bitPair != 0); // 0 = present, 1 = blank/null, 2 = unchanged

                        if (isNull)
                        {
                            row[fd.Name] = "";
                            continue;
                        }

                        row[fd.Name] = ReadFieldValue(br, fd);
                    }
                    table.Rows.Add(row);
                }
            }
            return table;
        }

        private static object ReadOptParam(BinaryReader br, out string name)
        {
            byte nameLen = br.ReadByte();
            name = Big5.GetString(br.ReadBytes(nameLen));
            ushort pSize = br.ReadUInt16();
            ushort pTypeWord = br.ReadUInt16();
            int pType = pTypeWord & 0x3F;
            bool isVarLen = (pTypeWord & 0x0040) != 0; // dsVaryingFldType

            if (isVarLen)
            {
                int len = (pSize == 1) ? br.ReadByte() : (pSize == 2 ? br.ReadUInt16() : br.ReadInt32());
                byte[] bytes = br.ReadBytes(len);
                if (pType == 9 || pType == 11) // ZSTRING
                    return Big5.GetString(bytes).TrimEnd('\0');
                return bytes;
            }
            else
            {
                byte[] bytes = br.ReadBytes(pSize);
                if (pType == 1 && pSize == 2) return BitConverter.ToInt16(bytes, 0);
                if (pType == 1 && pSize == 4) return BitConverter.ToInt32(bytes, 0);
                if (pType == 2 && pSize == 2) return BitConverter.ToUInt16(bytes, 0);
                if (pType == 2 && pSize == 4) return BitConverter.ToUInt32(bytes, 0);
                if (pType == 9 || pType == 11) return Big5.GetString(bytes).TrimEnd('\0');
                return bytes;
            }
        }

        private static string ReadFieldValue(BinaryReader br, MidasFieldDef fd)
        {
            // DSIntf field types:
            // 1 = fldINT (signed int: size 1/2/4/8)
            // 2 = fldUINT (unsigned int: size 1/2/4/8)
            // 3 = fldBOOL (size 2)
            // 4 = fldFLOAT (double 8 bytes)
            // 5 = fldBCD
            // 6 = fldDATE (int32: days since 0001-01-01 + 1, Delphi TDateTime date stamp)
            // 7 = fldTIME (int32: milliseconds since midnight)
            // 8 = fldTIMESTAMP (double: ms since 0001-01-01)
            // 9 = fldZSTRING (fixed or varying: TypeFlags & 0x40 = varying, Size = length-prefix byte count 1/2/4)
            // 10 = fldUNICODE
            // 11 = fldZSTRING (in DSIntf: fldZSTRING = 11! fldINT=1, fldUINT=2, fldBOOL=3, fldFLOAT=4, fldBCD=5, fldDATE=6, fldTIME=7, fldTIMESTAMP=8, fldZSTRING=11, fldBLOB=12)
            bool isVarLen = (fd.TypeFlags & 0x0040) != 0;

            if (isVarLen)
            {
                int len = (fd.Size == 1) ? br.ReadByte() : (fd.Size == 2 ? br.ReadUInt16() : br.ReadInt32());
                byte[] bytes = br.ReadBytes(len);
                if (fd.FieldType == 11 || fd.FieldType == 9)
                    return Big5.GetString(bytes).TrimEnd('\0').TrimEnd();
                if (fd.FieldType == 10)
                    return Encoding.Unicode.GetString(bytes).TrimEnd('\0').TrimEnd();
                return Big5.GetString(bytes).TrimEnd('\0');
            }

            switch (fd.FieldType)
            {
                case 1: // fldINT
                    if (fd.Size == 1) return br.ReadSByte().ToString();
                    if (fd.Size == 2) return br.ReadInt16().ToString();
                    if (fd.Size == 4) return br.ReadInt32().ToString();
                    if (fd.Size == 8) return br.ReadInt64().ToString();
                    br.ReadBytes(fd.Size);
                    return "";

                case 2: // fldUINT
                    if (fd.Size == 1) return br.ReadByte().ToString();
                    if (fd.Size == 2) return br.ReadUInt16().ToString();
                    if (fd.Size == 4) return br.ReadUInt32().ToString();
                    if (fd.Size == 8) return br.ReadUInt64().ToString();
                    br.ReadBytes(fd.Size);
                    return "";

                case 3: // fldBOOL
                    ushort bVal = (fd.Size == 2) ? br.ReadUInt16() : br.ReadByte();
                    return (bVal != 0) ? "True" : "False";

                case 4: // fldFLOAT
                    if (fd.Size == 8) return br.ReadDouble().ToString();
                    if (fd.Size == 4) return br.ReadSingle().ToString();
                    br.ReadBytes(fd.Size);
                    return "";

                case 5: // fldBCD: 1 byte precision + 1 byte sign/scale + (Size * 2) bytes packed BCD
                    {
                        byte precision = br.ReadByte();
                        byte signScale = br.ReadByte();
                        int fracLen = fd.Size * 2;
                        byte[] bcd = br.ReadBytes(fracLen);
                        bool isNeg = (signScale & 0x80) != 0;
                        int scale = signScale & 0x3F;
                        var sb = new StringBuilder();
                        int digits = Math.Min((int)precision, fracLen * 2);
                        for (int i = 0; i < digits; i++)
                        {
                            byte b = bcd[i / 2];
                            int nibble = (i % 2 == 0) ? ((b >> 4) & 0x0F) : (b & 0x0F);
                            sb.Append(nibble);
                        }
                        string s = sb.ToString();
                        if (scale > 0 && scale < s.Length)
                            s = s.Insert(s.Length - scale, ".");
                        s = s.TrimStart('0');
                        if (s.Length == 0 || s.StartsWith(".")) s = "0" + s;
                        return isNeg ? ("-" + s) : s;
                    }

                case 6: // fldDATE (int32 = Delphi DateTimeToTimeStamp.Date, 1 = 0001-01-01)
                    int dVal = br.ReadInt32();
                    if (dVal <= 0) return "";
                    try
                    {
                        DateTime dt = new DateTime(1, 1, 1).AddDays(dVal - 1);
                        return dt.ToString("yyyy/MM/dd", CultureInfo.InvariantCulture);
                    }
                    catch { return dVal.ToString(); }

                case 7: // fldTIME (int32 = ms since midnight)
                    int tVal = br.ReadInt32();
                    return TimeSpan.FromMilliseconds(tVal).ToString(@"hh\:mm\:ss");

                case 8: // fldTIMESTAMP (double = ms since 0001-01-01)
                    double tsVal = br.ReadDouble();
                    if (tsVal <= 0) return "";
                    try
                    {
                        DateTime dt = new DateTime(1, 1, 1).AddMilliseconds(tsVal - 86400000.0);
                        return dt.ToString("yyyy/MM/dd HH:mm:ss", CultureInfo.InvariantCulture);
                    }
                    catch { return tsVal.ToString(); }

                case 11: // fixed ZSTRING
                case 9:
                    return Big5.GetString(br.ReadBytes(fd.Size)).TrimEnd('\0').TrimEnd();

                default:
                    br.ReadBytes(fd.Size);
                    return "";
            }
        }
    }
}
