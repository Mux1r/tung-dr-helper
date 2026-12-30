#Requires -Version 5.1
# 網頁版本端點 /api/page-version（HIS Bridge 內建版）。只開本機暫時連接埠、用自編網頁，不連院內系統
. (Join-Path $PSScriptRoot '_common.ps1')
$b = Join-Path $App 'his-bridge'
Add-Type -Path @('OrClientCore.cs', 'MoClientCore.cs', 'GmrClient.cs', 'SpeechLabClient.cs', 'OrWebServer.cs' | ForEach-Object { Join-Path $b $_ }) -ReferencedAssemblies 'System.Xml', 'System.Web.Extensions', 'System.Drawing'
$ws = [AppDomain]::CurrentDomain.GetAssemblies() | ForEach-Object { try { $_.GetTypes() } catch { } } | Where-Object { $_.Name -eq 'OrWebServer' } | Select-Object -First 1
$flags = [Reflection.BindingFlags]'Instance,NonPublic'
$root = Join-Path ([IO.Path]::GetTempPath()) ('tdh-page-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $root | Out-Null
$page = Join-Path $root 'index.html'
[IO.File]::WriteAllText($page, '<title>test</title>')
$probe = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback, 0); $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
# 正常的建構子會去找院內伺服器，所以跳過它，只填需要的欄位
$server = [Runtime.Serialization.FormatterServices]::GetUninitializedObject($ws)
@{ _port = $port; _webRoot = $root; _pin = '1234'; _loopbackOnly = $true }.GetEnumerator() | ForEach-Object { $ws.GetField($_.Key, $flags).SetValue($server, $_.Value) }
$ws.GetField('_pinFailLock', $flags).SetValue($server, (New-Object object))
$fails = $ws.GetField('_pinFails', $flags); $fails.SetValue($server, [Activator]::CreateInstance($fails.FieldType))
$get = { $c = New-Object Net.WebClient; $c.Proxy = $null; try { $c.DownloadString("http://127.0.0.1:$port/api/page-version") } catch { "$_" } finally { $c.Dispose() } }
try {
    $server.Start()
    $first = & $get
    Check '不用 PIN 就能讀到網頁版本' ($first -match '^\{"page":"[0-9A-F]{16}"\}$') $first
    Check '網頁沒變，版本就不變' ((& $get) -ceq $first) ''
    [IO.File]::WriteAllText($page, "<title>test</title>`n"); $lf = & $get
    [IO.File]::WriteAllText($page, "<title>test</title>`r`n")
    Check '只有換行或時間不同，版本不變' ((& $get) -ceq $lf) ''
    [IO.File]::WriteAllText($page, '<title>new</title>')
    Check '網頁更新後版本會變' ((& $get) -cne $first) ''
    $c = New-Object Net.WebClient; $c.Proxy = $null
    $denied = try { $c.DownloadString("http://127.0.0.1:$port/api/meta"); '讀到了' } catch { "$_" }
    Check '其他資料仍然要 PIN' ($denied -match '401') $denied
} finally {
    $server.Stop()
    Remove-Item $page; Remove-Item $root
}
Complete-Test
