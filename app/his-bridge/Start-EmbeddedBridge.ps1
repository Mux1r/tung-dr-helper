#Requires -Version 5.1
<#
  HIS Bridge 內建版（隨童童醫師助手啟動；純本機 127.0.0.1，免 Tailscale、免管理員權限、不開對外 port）。
  由 app\web\server.ps1 於背景自動啟動：
    - 若本機 <Port> 已有節點版（his-bridge repo）在跑，直接退出不搶 port；執行中偵測到節點版啟動也會自動讓位。
    - 只綁定 127.0.0.1，不會觸發防火牆彈窗，也無外部連入風險。
    - 監看 -ParentPid：主程式結束（即使是強制結束）後 0.5 秒內自動關閉，不留背景殘留。
#>
param(
    [int]$Port = 8080,
    [int]$ParentPid = 0
)

$ErrorActionPreference = 'Stop'

# 單一實體保護（與獨立版使用不同 Mutex，避免誤擋；port 衝突改由探測與 TcpListener 處理）
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, "Local\TungDrHelper_EmbeddedBridge_Port_$Port", [ref]$createdNew)
if (-not $createdNew) {
    $mutex.Dispose()
    exit 0
}

$logFile = Join-Path $env:TEMP '童童醫師助手-bridge.log'
$utf8 = New-Object System.Text.UTF8Encoding $false
function Write-BridgeLog([string]$Msg) {
    try {
        if ((Test-Path $logFile) -and ((Get-Item $logFile).Length -gt 262144)) {
            Move-Item -Path $logFile -Destination "$logFile.old" -Force -ErrorAction SilentlyContinue
        }
        [IO.File]::AppendAllText($logFile, ('[{0:yyyy-MM-dd HH:mm:ss}] {1}{2}' -f (Get-Date), $Msg, [Environment]::NewLine), $utf8)
    } catch {}
}

# 先快速確認 port 是否已經有其他 HIS Bridge 在聽（例如獨立版）
function Test-PortAlreadyServing([int]$P) {
    try {
        $req = [System.Net.HttpWebRequest]::Create("http://127.0.0.1:$P/api/auth")
        $req.Proxy = $null
        $req.Timeout = 500
        $req.ReadWriteTimeout = 500
        $resp = $req.GetResponse()
        $resp.Close()
        return $true
    } catch {
        return $false
    }
}

# 節點版監聽 0.0.0.0，內建版只監聽 127.0.0.1；Windows 允許兩者同時綁同一個 port，
# 而且本機連線（含 Tailscale 轉入）會被內建版接走，所以不能靠綁定失敗來判斷。
function Test-NodeBridgeListening([int]$P) {
    foreach ($ep in [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()) {
        if ($ep.Port -eq $P -and $ep.Address.Equals([System.Net.IPAddress]::Any)) { return $true }
    }
    return $false
}

$srv = $null
$parentProc = $null
try {
    if ($ParentPid -gt 0) {
        try { $parentProc = [System.Diagnostics.Process]::GetProcessById($ParentPid) } catch { exit 0 }
    }

    if ((Test-NodeBridgeListening $Port) -or (Test-PortAlreadyServing $Port)) {
        Write-BridgeLog "127.0.0.1:$Port 已有其他 HIS Bridge 運行中，略過啟動內建版。"
        exit 0
    }

    $corePath   = Join-Path $PSScriptRoot 'OrClientCore.cs'
    $moCorePath = Join-Path $PSScriptRoot 'MoClientCore.cs'
    $gmrPath    = Join-Path $PSScriptRoot 'GmrClient.cs'
    $speechPath = Join-Path $PSScriptRoot 'SpeechLabClient.cs'
    $webSrvPath = Join-Path $PSScriptRoot 'OrWebServer.cs'

    if (-not ([System.Management.Automation.PSTypeName]'OrClientTool.OrWebServer').Type) {
        Add-Type -Path @($corePath, $moCorePath, $gmrPath, $speechPath, $webSrvPath) -ReferencedAssemblies @('System.Xml', 'System.Web.Extensions', 'System.Drawing')
    }

    $webRoot = Join-Path $PSScriptRoot 'web'
    if (-not (Test-Path $webRoot)) { $webRoot = $PSScriptRoot }
    $srv = New-Object OrClientTool.OrWebServer($Port, $webRoot, '', '', $true)
    try {
        $srv.Start()
    } catch {
        # 競態情況：編譯期間另一個 HIS Bridge 剛把 port 占走
        if (Test-PortAlreadyServing $Port) {
            Write-BridgeLog "127.0.0.1:$Port 已被其他 HIS Bridge 啟用，內建版退出。"
            exit 0
        }
        throw
    }

    Write-BridgeLog "HIS Bridge 內建版已啟動（127.0.0.1:$Port，PID=$PID，ParentPid=$ParentPid）"

    # 立即載入本機院內代碼快取（若尚未下載或超過 1 小時則自動於背景從 HIS 更新存檔）
    try {
        $codeCachePath = Join-Path (Split-Path $PSScriptRoot) 'data\his-codes-cache.tsv'
        [OrClientTool.MoClient]::InitHisCodeCache($codeCachePath)
    } catch {
        Write-BridgeLog "初始化院內代碼本機快取失敗：$($_.Exception.Message)"
    }

    $tick = 0
    while ($true) {
        if ($null -ne $parentProc -and $parentProc.HasExited) {
            Write-BridgeLog "主程式（PID=$ParentPid）已結束，內建 HIS Bridge 自動關閉。"
            break
        }
        # 每 2 秒看一次：開機或節點版更新重啟時，內建版可能先啟動
        if ((++$tick % 4) -eq 0 -and (Test-NodeBridgeListening $Port)) {
            Write-BridgeLog "偵測到 HIS Bridge 節點版已啟動（port $Port），內建版自動讓位。"
            break
        }
        Start-Sleep -Milliseconds 500
    }
} catch {
    Write-BridgeLog "內建 HIS Bridge 異常：$($_.Exception.Message)"
} finally {
    if ($srv) { try { $srv.Stop() } catch {} }
    if ($parentProc) { try { $parentProc.Dispose() } catch {} }
    try { $mutex.ReleaseMutex() } catch {}
    try { $mutex.Dispose() } catch {}
}
