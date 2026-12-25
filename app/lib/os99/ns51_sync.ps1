# Direct read-only DCOM sync for NS51 (pcspcsrv.rdmpcspcsrv) hospital self-pay catalog

if (-not ('Os99Ns51Dcom' -as [type])) {
    $cs = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using ComTypes = System.Runtime.InteropServices.ComTypes;

public static class Os99Ns51Dcom
{
    [ComImport, Guid("00020400-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IDispatchRaw
    {
        int GetTypeInfoCount(out uint pctinfo);
        int GetTypeInfo(uint iTInfo, uint lcid, out IntPtr ppTInfo);
        int GetIDsOfNames(ref Guid riid, [MarshalAs(UnmanagedType.LPArray, ArraySubType = UnmanagedType.LPWStr)] string[] rgszNames, uint cNames, uint lcid, [Out, MarshalAs(UnmanagedType.LPArray)] int[] rgDispId);
        int Invoke(int dispIdMember, ref Guid riid, uint lcid, ushort wFlags, ref ComTypes.DISPPARAMS pDispParams, out object pVarResult, IntPtr pExcepInfo, out uint puArgErr);
    }

    [StructLayout(LayoutKind.Sequential)]
    struct VARIANT { public ushort vt, r1, r2, r3; public IntPtr p1, p2; }

    public static string FetchSelfPayXml(string[] hosts, out string usedHost)
    {
        string sql = "SELECT DISTINCT a.itm_cod, b.nam, c.bai_amt, b.sal_unit " +
                     "FROM stirgitm a, hispcd@sltpce::cgsiupp b, outer hispcd@sltpce::cgbai c " +
                     "WHERE a.sts = \"A\" AND b.item_cod = a.itm_cod " +
                     "AND c.chg_cod = a.itm_cod AND c.eff_dat <= today AND c.stp_dat >= today " +
                     "AND b.tc NOT IN (\"D\", \"S\")";
        return FetchSqlXml(hosts, sql, out usedHost);
    }

    public static string FetchSelfPayProcXml(string[] hosts, out string usedHost)
    {
        string sql = "SELECT DISTINCT b.item_cod AS itm_cod, b.nam, b.up_gen AS bai_amt, b.sal_unit " +
                     "FROM hispcd@sltpce::cgsiupp b " +
                     "WHERE b.laubau = \"B\" AND b.up_gen > 0 AND b.tc IN (\"U\", \"A\")";
        return FetchSqlXml(hosts, sql, out usedHost);
    }

    public static string FetchSqlXml(string[] hosts, string sql, out string usedHost)
    {
        Guid clsid = new Guid("{16BC0224-55AD-4960-BCDB-68C640B7CDAF}");
        object srv = null;
        usedHost = "";
        foreach (string h in hosts)
        {
            if (string.IsNullOrWhiteSpace(h)) continue;
            try
            {
                var t = Type.GetTypeFromCLSID(clsid, h.Trim(), false);
                srv = Activator.CreateInstance(t);
                usedHost = h.Trim();
                break;
            }
            catch { }
        }
        if (srv == null) throw new Exception("無法連線至 NS51 院內伺服器 (pcspcsrv.rdmpcspcsrv)");

        var disp = (IDispatchRaw)srv;
        Guid iidNull = Guid.Empty;
        int[] ids = new int[1];
        disp.GetIDsOfNames(ref iidNull, new[] { "AS_GetRecords" }, 1, 0, ids);

        IntPtr pRecsOut = Marshal.AllocCoTaskMem(4); Marshal.WriteInt32(pRecsOut, 0);
        IntPtr pParamsVar = Marshal.AllocCoTaskMem(24);
        IntPtr pOwnerVar = Marshal.AllocCoTaskMem(24);
        for (int i = 0; i < 24; i++) { Marshal.WriteByte(pParamsVar, i, 0); Marshal.WriteByte(pOwnerVar, i, 0); }

        VARIANT[] args = new VARIANT[7];
        args[0] = new VARIANT { vt = 0x400C, p1 = pOwnerVar };
        args[1] = new VARIANT { vt = 0x400C, p1 = pParamsVar };
        args[2] = new VARIANT { vt = 8, p1 = Marshal.StringToBSTR(sql) };
        args[3] = new VARIANT { vt = 3, p1 = (IntPtr)7 }; // grMetaData|grReset|grXML
        args[4] = new VARIANT { vt = 0x4003, p1 = pRecsOut };
        args[5] = new VARIANT { vt = 3, p1 = (IntPtr)(-1) }; // all rows
        args[6] = new VARIANT { vt = 8, p1 = Marshal.StringToBSTR("dsp_aie") };

        IntPtr pArgs = Marshal.AllocCoTaskMem(24 * 7);
        for (int i = 0; i < 7; i++) Marshal.StructureToPtr(args[i], IntPtr.Add(pArgs, i * 24), false);

        try
        {
            var dp = new ComTypes.DISPPARAMS { rgvarg = pArgs, cArgs = 7, cNamedArgs = 0, rgdispidNamedArgs = IntPtr.Zero };
            object result; uint argErr;
            disp.Invoke(ids[0], ref iidNull, 0, 1, ref dp, out result, IntPtr.Zero, out argErr);
            if (result is string) return (string)result;
            byte[] b = result as byte[];
            if (b == null || b.Length == 0) throw new Exception("NS51 未回傳資料");
            return Encoding.GetEncoding(950).GetString(b);
        }
        finally
        {
            Marshal.FreeBSTR(args[2].p1);
            Marshal.FreeBSTR(args[6].p1);
            Marshal.FreeCoTaskMem(pArgs);
            Marshal.FreeCoTaskMem(pRecsOut);
            Marshal.FreeCoTaskMem(pParamsVar);
            Marshal.FreeCoTaskMem(pOwnerVar);
        }
    }
}
'@
    Add-Type -TypeDefinition $cs
}

function Sync-Ns51CatalogToCache {
    param([string]$CachePath)
    $hosts = @('wctapf9.sltung.com.tw')
    if (Test-Path 'C:\ntiersrv.lst') {
        $hosts += @(Get-Content 'C:\ntiersrv.lst' | Where-Object { $_ -and $_.Trim() -ne 'wctapf9.sltung.com.tw' })
    }
    $usedHost = ''
    $xmlStr = [Os99Ns51Dcom]::FetchSelfPayXml($hosts, [ref]$usedHost)

    # Strip any illegal XML control chars before parsing
    $xmlStr = [regex]::Replace($xmlStr, '[\x00-\x08\x0B\x0C\x0E-\x1F]', '')
    [xml]$doc = $xmlStr

    $items = New-Object System.Collections.ArrayList
    $seen = New-Object System.Collections.Generic.HashSet[string]
    foreach ($row in $doc.DATAPACKET.ROWDATA.ROW) {
        $code = ($row.itm_cod + '').Trim()
        if ([string]::IsNullOrWhiteSpace($code) -or $seen.Contains($code)) { continue }
        [void]$seen.Add($code)
        $nam = ($row.nam + '').Trim()
        $amt = ($row.bai_amt + '').Trim()
        if ($amt -match '^(\d+)\.0+$') { $amt = ([int]$Matches[1]).ToString('N0') }
        $unit = ($row.sal_unit + '').Trim()
        [void]$items.Add([PSCustomObject]@{
            code  = $code
            name  = $nam
            price = $amt
            unit  = $unit
        })
    }

    # Also merge self-pay procedures/surgeries (e.g. SP05001 達文西, tc in U/A, laubau=B, up_gen>0)
    try {
        $usedHost2 = ''
        $xmlProc = [Os99Ns51Dcom]::FetchSelfPayProcXml($hosts, [ref]$usedHost2)
        $xmlProc = [regex]::Replace($xmlProc, '[\x00-\x08\x0B\x0C\x0E-\x1F]', '')
        [xml]$docProc = $xmlProc
        foreach ($row in $docProc.DATAPACKET.ROWDATA.ROW) {
            $code = ($row.itm_cod + '').Trim()
            if ([string]::IsNullOrWhiteSpace($code) -or $seen.Contains($code)) { continue }
            [void]$seen.Add($code)
            $nam = ($row.nam + '').Trim()
            $amt = ($row.bai_amt + '').Trim()
            if ($amt -match '^(\d+)\.0+$') { $amt = ([int]$Matches[1]).ToString('N0') }
            $unit = ($row.sal_unit + '').Trim()
            [void]$items.Add([PSCustomObject]@{
                code  = $code
                name  = $nam
                price = $amt
                unit  = $unit
            })
        }
    } catch { Write-ServerLog "NS51 自費處置沒有同步到，比對自費時只有材料：$($_.Exception.Message)" }

    $payload = [PSCustomObject]@{
        syncedAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
        host     = $usedHost
        count    = $items.Count
        items    = @($items)
    }

    $dir = Split-Path -Parent $CachePath
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $tmp = "$CachePath.tmp"
    $json = $payload | ConvertTo-Json -Depth 4 -Compress
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding $false))
    Move-Item -Path $tmp -Destination $CachePath -Force
    return $payload
}
