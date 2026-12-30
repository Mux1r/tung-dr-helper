#Requires -Version 5.1
# 院內造字轉標準字（HIS Bridge 內建版的 OrWebServer.cs）。只用自編的字串，不連院內系統
. (Join-Path $PSScriptRoot '_common.ps1')
$b = Join-Path $App 'his-bridge'
Add-Type -Path @('OrClientCore.cs', 'MoClientCore.cs', 'GmrClient.cs', 'SpeechLabClient.cs', 'OrWebServer.cs' | ForEach-Object { Join-Path $b $_ }) -ReferencedAssemblies 'System.Xml', 'System.Web.Extensions', 'System.Drawing'
$flags = [Reflection.BindingFlags]'Static,NonPublic,Public'
$ws = [AppDomain]::CurrentDomain.GetAssemblies() | ForEach-Object { try { $_.GetTypes() } catch { } } | Where-Object { $_.Name -eq 'OrWebServer' } | Select-Object -First 1
$fix = { param($s) $ws.GetMethod('NormalizePua', $flags).Invoke($null, @([string]$s)) }
$got = & $fix "$([char]0xE681)復補綴牙科"
Check '贋復補綴牙科' ($got -ceq "$([char]0x8D0B)復補綴牙科") $got
$map = $ws.GetField('PuaToUnicode', $flags).GetValue($null)
$wrong = @($map.GetEnumerator() | Where-Object { [int]$_.Key -lt 0xE000 -or [int]$_.Key -gt 0xF8FF -or ([int]$_.Value -ge 0xE000 -and [int]$_.Value -le 0xF8FF) })
Check '對照表都是造字轉標準字' ($map.Count -ge 80 -and -not $wrong.Count) "共 $($map.Count) 個，不對的 $($wrong.Count) 個"
Check '沒對照到的造字和一般字不變' ((& $fix "王$([char]0xE000)A1") -ceq "王$([char]0xE000)A1") ''
Complete-Test
