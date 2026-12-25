# 所有程式檔：語法、編碼（PowerShell 5.1 沒有 BOM 會讀錯中文）、換行、C# 能不能編譯、版本號一致
. (Join-Path $PSScriptRoot '_common.ps1')
foreach ($f in Get-ChildItem $App -Recurse -Filter *.ps1 | Where-Object { $_.FullName -notmatch '\\app\\(data|update)\\' }) {
    $rel = $f.FullName.Substring($App.Length + 1); $err = $null
    $null = [Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$err)
    Check "$rel 語法" (-not $err) $(if ($err) { "第 $($err[0].Extent.StartLineNumber) 行 $($err[0].Message)" })
    $b = [IO.File]::ReadAllBytes($f.FullName)
    if ($b | Where-Object { $_ -gt 127 } | Select-Object -First 1) { Check "$rel 要有 BOM" ($b[0] -eq 0xEF -and $b[1] -eq 0xBB) }
    Check "$rel 要用 CRLF" ([Text.Encoding]::UTF8.GetString($b) -notmatch '(?<!\r)\n')
}
$e = ''
try { Add-Type -Path (Join-Path $App 'lib\GlyphMatcher.cs'), (Join-Path $App 'lib\Mo00ResidentCore.cs') -ReferencedAssemblies System.Drawing } catch { $e = $_.Exception.Message }
Check 'MO00 的 C# 能編譯' (-not $e) $e
$main = [regex]::Match([IO.File]::ReadAllText((Join-Path $App '童童醫師助手.ps1')), "AppVersion = '([\d.]+)'").Groups[1].Value
$ext = ([IO.File]::ReadAllText((Join-Path $App 'extension\manifest.json')) | ConvertFrom-Json).version
Check '主程式與擴充功能版本一致' ($main -and $main -eq $ext) "$main / $ext"
Complete-Test
