#Requires -Version 5.1
<#
  開發輔助腳本：從同層的 his-bridge 專案同步最新核心檔案與造字檔到 app\his-bridge\，
  並自動套用 loopbackOnly（純 127.0.0.1 + 非同步 OR 探測）微調。
    powershell -ExecutionPolicy Bypass -File app\his-bridge\Sync-FromHisBridge.ps1 [-SourceDir D:\Pan\his-bridge]
#>
param(
    [string]$SourceDir = (Join-Path (Split-Path (Split-Path (Split-Path $PSScriptRoot))) 'his-bridge')
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path $SourceDir)) { throw "找不到來源資料夾：$SourceDir" }

$files = @('OrClientCore.cs', 'MoClientCore.cs', 'GmrClient.cs', 'SpeechLabClient.cs', 'OrWebServer.cs')
foreach ($f in $files) {
    $src = Join-Path $SourceDir $f
    if (-not (Test-Path $src)) { throw "缺少來源檔：$src" }
    Copy-Item $src (Join-Path $PSScriptRoot $f) -Force
}

$fontSrc = Join-Path $SourceDir 'fonts\hospital-eudc.ttf'
if (Test-Path $fontSrc) {
    New-Item -ItemType Directory -Force (Join-Path $PSScriptRoot 'fonts') | Out-Null
    Copy-Item $fontSrc (Join-Path $PSScriptRoot 'fonts\hospital-eudc.ttf') -Force
}

$webIdxSrc = Join-Path $SourceDir 'web\index.html'
if (Test-Path $webIdxSrc) {
    New-Item -ItemType Directory -Force (Join-Path $PSScriptRoot 'web') | Out-Null
    Copy-Item $webIdxSrc (Join-Path $PSScriptRoot 'web\index.html') -Force
}

# 版號一起帶過來，內建版才會顯示正確版本
$verSrc = Join-Path $SourceDir 'VERSION'
if (Test-Path $verSrc) { Copy-Item $verSrc (Join-Path $PSScriptRoot 'VERSION') -Force }

# 自動套用 OrWebServer.cs 的 loopbackOnly 支援（若上游尚未內建，兼容 CRLF/LF）
$wsPath = Join-Path $PSScriptRoot 'OrWebServer.cs'
$code = [IO.File]::ReadAllText($wsPath, [Text.Encoding]::UTF8)
if ($code -notmatch '_loopbackOnly') {
    $nl = if ($code.Contains("`r`n")) { "`r`n" } else { "`n" }
    $code = ([regex]'private readonly string _pin;').Replace(
        $code,
        "private readonly string _pin;${nl}        private readonly bool _loopbackOnly;",
        1
    )
    $ctorPattern = 'public OrWebServer\(int port, string webRoot, string preferredOrServer, string pin\)\r?\n        \{\r?\n            _port = port;\r?\n            _webRoot = webRoot;\r?\n            _pin = \(pin \?\? ""\)\.Trim\(\);\r?\n            _orServer = MidasClient\.FindWorkingServer\(preferredOrServer\);\r?\n            _moServer = "";\r?\n            ThreadPool\.QueueUserWorkItem\(_ => \{ try \{ _moServer = MoClient\.FindWorkingMoServer\(""\); \} catch \{ \} \}\);\r?\n        \}'
    if ($code -notmatch $ctorPattern) { throw 'OrWebServer.cs 建構子結構已變更，請手動檢查 loopbackOnly 補丁。' }
    $newCtor = @(
        'public OrWebServer(int port, string webRoot, string preferredOrServer, string pin, bool loopbackOnly = false)'
        '        {'
        '            _port = port;'
        '            _webRoot = webRoot;'
        '            _pin = (pin ?? "").Trim();'
        '            _loopbackOnly = loopbackOnly;'
        '            if (loopbackOnly)'
        '            {'
        '                _orServer = "";'
        '                ThreadPool.QueueUserWorkItem(_ => { try { _orServer = MidasClient.FindWorkingServer(preferredOrServer); } catch { } });'
        '            }'
        '            else'
        '            {'
        '                _orServer = MidasClient.FindWorkingServer(preferredOrServer);'
        '            }'
        '            _moServer = "";'
        '            ThreadPool.QueueUserWorkItem(_ => { try { _moServer = MoClient.FindWorkingMoServer(""); } catch { } });'
        '        }'
    ) -join $nl
    $code = ([regex]$ctorPattern).Replace($code, $newCtor, 1)
    $code = $code.Replace(
        '_listener = new TcpListener(IPAddress.Any, _port);',
        '_listener = new TcpListener(_loopbackOnly ? IPAddress.Loopback : IPAddress.Any, _port);'
    )
    [IO.File]::WriteAllText($wsPath, $code, (New-Object Text.UTF8Encoding $false))
}

Write-Host "已從 $SourceDir 同步 HIS Bridge 核心檔與造字檔至 $PSScriptRoot。" -ForegroundColor Green
