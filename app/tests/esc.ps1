# Esc 鍵：加班填寫時用來暫停；院內 AI 等其他工作執行時要留給醫院程式用。直接呼叫處理函式，不會真的攔截鍵盤
. (Join-Path $PSScriptRoot '_common.ps1')
$m = [regex]::Match([IO.File]::ReadAllText((Join-Path $App 'web\server.ps1')), '(?s)public static class EscWatch \{.*?\n\}')
Add-Type ("using System; using System.Runtime.InteropServices;`n" + $m.Value)
$onKey = [EscWatch].GetMethod('OnKey', [Reflection.BindingFlags]'NonPublic,Static')
$key = [Runtime.InteropServices.Marshal]::AllocHGlobal(32)
0..7 | ForEach-Object { [Runtime.InteropServices.Marshal]::WriteInt32($key, $_ * 4, 0) }
[Runtime.InteropServices.Marshal]::WriteInt32($key, 0x1B)
$dir = New-TestDir 'esc'; $ctl = "$dir\control.txt"; $log = "$dir\esc.log"
[IO.File]::WriteAllText($ctl, 'run'); [IO.File]::WriteAllText($log, ''); [EscWatch]::LogFile = $log
function Send-Esc { [long]$onKey.Invoke($null, @(0, [IntPtr]0x100, $key)) }
[EscWatch]::ControlFile = $null; $r = Send-Esc
Check '其他工作執行時放行，並留紀錄' ($r -eq 0 -and [IO.File]::ReadAllText($ctl) -eq 'run' -and [IO.File]::ReadAllText($log) -match '不處理') "$r"
[EscWatch]::ControlFile = $ctl; $r = Send-Esc
Check '加班填寫時暫停' ($r -eq 1 -and [IO.File]::ReadAllText($ctl).Trim() -eq 'pause') "$r $([IO.File]::ReadAllText($ctl))"
Remove-Item $dir -Recurse -Force
Complete-Test
