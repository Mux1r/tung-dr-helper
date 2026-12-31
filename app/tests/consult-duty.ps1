#Requires -Version 5.1
# 值班會診時段規則（當天 08:00 ～ 隔天 08:00）：HIS Bridge 內建版的 MoClientCore.cs，只用自編假時間，不連院內系統
. (Join-Path $PSScriptRoot '_common.ps1')
$b = Join-Path $App 'his-bridge'
Add-Type -Path @('OrClientCore.cs', 'MoClientCore.cs', 'GmrClient.cs', 'SpeechLabClient.cs', 'OrWebServer.cs' | ForEach-Object { Join-Path $b $_ }) -ReferencedAssemblies 'System.Xml', 'System.Web.Extensions', 'System.Drawing'

$mo = [OrClientTool.MoClient]

# GetDutyDate：08:00 切班
$d0759 = $mo::GetDutyDate([datetime]'2026-12-31 07:59:00')
Check '07:59 屬前一天值班日' ($d0759.ToString('yyyy-MM-dd') -eq '2026-12-30') $d0759
$d0800 = $mo::GetDutyDate([datetime]'2026-12-31 08:00:00')
Check '08:00 切換到當天值班日' ($d0800.ToString('yyyy-MM-dd') -eq '2026-12-31') $d0800
$d0000 = $mo::GetDutyDate([datetime]'2027-01-01 00:00:00')
Check '跨年 00:00 屬 12/31 值班日' ($d0000.ToString('yyyy-MM-dd') -eq '2026-12-31') $d0000

# IsWithinDutyWindow：[12/30 08:00, 12/31 08:00)
$duty = [datetime]'2026-12-30'
Check '當天 07:59 不算本班' (-not $mo::IsWithinDutyWindow('2026-12-30', '07:59', $duty)) ''
Check '當天 08:00 算本班' ($mo::IsWithinDutyWindow('2026-12-30', '08:00', $duty)) ''
Check '當天 23:55 算本班' ($mo::IsWithinDutyWindow('2026-12-30', '23:55', $duty)) ''
Check '隔天 00:05 算本班' ($mo::IsWithinDutyWindow('2026-12-31', '00:05', $duty)) ''
Check '隔天 07:59 算本班' ($mo::IsWithinDutyWindow('2026-12-31', '07:59', $duty)) ''
Check '隔天 08:00 屬下一班' (-not $mo::IsWithinDutyWindow('2026-12-31', '08:00', $duty)) ''
Check '跨年前一天 07:59 算 12/31 本班' ($mo::IsWithinDutyWindow('2027-01-01', '07:59', [datetime]'2026-12-31')) ''
Check '跨年隔天 08:00 不算 12/31 本班' (-not $mo::IsWithinDutyWindow('2027-01-01', '08:00', [datetime]'2026-12-31')) ''

Complete-Test
