# 本機服務：工作的啟動與停止、送出前的檢查、失敗有沒有留紀錄。只取函式來跑，不會開真的伺服器
. (Join-Path $PSScriptRoot '_common.ps1')
$root = New-TestDir 'server'; $Dir = "$root\app"; $WorkDir = "$root\work"
foreach ($d in "$Dir\data\defaults", "$Dir\defaults", "$Dir\lib", "$Dir\tasks", $WorkDir, "$root\tmp") { New-Item -ItemType Directory -Force $d | Out-Null }
$env:TEMP = $env:TMP = "$root\tmp"   # 紀錄檔也寫在這裡，不會混進真的紀錄
[IO.File]::WriteAllText("$Dir\defaults\個人歷史.txt", 'factory'); [IO.File]::WriteAllText("$Dir\defaults\PE.txt", 'pe'); [IO.File]::WriteAllText("$Dir\data\defaults\個人歷史.txt", 'MINE')
# 假的工作：記下參數；院內 AI 那種會跑很久
foreach ($t in 'collect', 'overtime') {
    [IO.File]::WriteAllText("$Dir\tasks\$t.ps1", @'
param($WorkDir, $SettingsB64, [switch]$GenLab, $Chart, $PromptFile, $Action, $Year, $Month, $ScheduleFile)
[IO.File]::WriteAllText("$WorkDir\args.txt", "A=$Action Y=$Year M=$Month SF=$ScheduleFile SET=" + [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($SettingsB64)))
[IO.File]::AppendAllText("$WorkDir\run.log", "STATE`trunning`r`n")
if ($GenLab) { Start-Sleep 40 }
'@, (New-Object Text.UTF8Encoding $true))
}
Add-Type 'public static class EscWatch { public static string ControlFile; }'
$serverFile = Join-Path $App 'web\server.ps1'
foreach ($f in Get-FileFunctions $serverFile) { . ([scriptblock]::Create($f)) }
foreach ($n in 'app-log', 'default-files', 'admission-import', 'cdp-entry') { . (Join-Path $App "lib\$n.ps1") }
function Get-Log { if (Test-Path $ServerLog) { [IO.File]::ReadAllText($ServerLog) } else { '' } }
# 記號檔：自己結束或重新啟動才刪；意外結束要留著，背景更新才知道要叫回來
$ActiveFile = "$root\tmp\active.json"
foreach ($c in @(@('按結束', $true, $false, $false), @('重新啟動', $false, $true, $false), @('測試模式', $false, $false, $true), @('意外結束', $false, $false, $false))) {
    [IO.File]::WriteAllText($ActiveFile, '{}'); $script:QuitRequested = $c[1]; $script:RestartRequested = $c[2]; $NoBrowser = $c[3]
    Clear-ActiveFile
    Check "記號檔：$($c[0])" ((Test-Path $ActiveFile) -eq ($c[0] -eq '意外結束'))
}
$script:QuitRequested = $script:RestartRequested = $NoBrowser = $false
function Clear-Log { Remove-Item $ServerLog -Force -ErrorAction SilentlyContinue }

$RunLog = "$WorkDir\run.log"; $ControlFile = "$WorkDir\control.txt"; $Schedule = @{}; $ScheduleMonth = $null; $ScheduleEmp = ''; $Task = $null
$Settings = [ordered]@{ KindIndex = 0; KindPrefix = '1:'; Reason = '值班'; EmpNo = ''; DayStart = '1730'; DayEnd = '2400'; NextStart = '0000'; NextEnd = '0800' }
$AdmFieldNames = [ordered]@{ CC = '主訴'; PI = '現病史'; PH = '過去病史'; PSH = '個人歷史'; ROS = 'ROS'; PE = 'PE'; LAB = '檢查／檢驗報告'; DX = '疾病診斷'; PLAN = '住院診療計畫' }
$AdmResultFile = "$WorkDir\adm-result.txt"; $BackgroundTasks = '收集病人資料', '院內 AI 產生'; $WindowSeen = $null
$script:Who = '88888'; function Get-PmenuEmpNo { $script:Who }   # 假的 PMENU 登入者
function Read-Body { $script:Body }
$Ctx = [pscustomobject]@{ Request = [pscustomobject]@{ QueryString = @{ pos = '0' } } }
function Call([string]$Route, $Body = @{}) { $script:Body = [pscustomobject]$Body; try { Invoke-Api $Ctx $Route } catch { @{ err = $_.Exception.Message } } }
function Wait-Task { $null = $Task.Proc.WaitForExit(15000); Start-Sleep -Milliseconds 100 }
function Json($o) { $o | ConvertTo-Json -Compress -Depth 5 }

$d = Get-AdmDefaults; Check '自己改過的預設內容優先' ($d.PSH -eq 'MINE' -and $d.PE -eq 'pe') $d.PSH
Check '沒事時不算忙' (-not (Call 'GET /api/busy').busy)
$WindowSeen = Get-Date; Check '視窗開著' (Call 'GET /api/busy').window
$WindowSeen = (Get-Date).AddMinutes(-5); Check '視窗關了' (-not (Call 'GET /api/busy').window)

# 院內 AI：可以停、不搶 Esc、結果從檔案讀
$r = Call 'POST /api/task' @{ kind = 'genlab'; chart = '1111111'; label = '1111111 測試甲' }; Check 'AI 開始' (-not $r.err) $r.err
for ($i = 0; $i -lt 60 -and -not ((Test-Path $RunLog) -and (Get-Content $RunLog -Raw) -match 'running'); $i++) { Start-Sleep -Milliseconds 200 }
$t = Call 'GET /api/task'; Check 'AI 記得是哪位病人' ($t.pt.chart -eq '1111111' -and $t.running) (Json $t)
Check 'AI 執行時 Esc 不歸小幫手' (-not [EscWatch]::ControlFile); Check 'AI 執行時算忙' (Call 'GET /api/busy').busy
$r = Call 'POST /api/task' @{ kind = 'overtime'; action = 'Preview' }; Check '同時只能跑一個工作' ([bool]$r.err) (Json $r)
$sw = [Diagnostics.Stopwatch]::StartNew(); $null = Call 'POST /api/task/control' @{ value = 'stop' }; $t = Call 'GET /api/task'
Check 'AI 馬上停止' (-not $t.running -and $sw.Elapsed.TotalSeconds -lt 4 -and (Json $t.lines) -match 'stopped') (Json $t)
[IO.File]::WriteAllText($AdmResultFile, "主訴`n右耳聽力下降`n現病史`n三天", $Utf8); $r = Call 'POST /api/adm/import' @{ source = 'genlab' }
Check 'AI 結果分段，讀完就刪' ($r.found.CC -match '右耳聽力下降' -and -not (Test-Path $AdmResultFile)) (Json $r)
[IO.File]::WriteAllText($AdmResultFile, '沒有標題的文字', $Utf8); $r = Call 'POST /api/adm/import' @{ source = 'genlab' }
Check 'AI 結果沒有標題就整段交回' (-not $r.found -and $r.text -eq '沒有標題的文字') (Json $r)

# 加班：月份、登入的人都要跟讀到的班表一致才能送出
$r = Call 'POST /api/task' @{ kind = 'overtime'; action = 'Apply'; year = '2026'; month = '12' }; Check '還沒讀班表不能送出' ($r.err -match '還沒讀取班表') $r.err
$r = Call 'POST /api/task' @{ kind = 'overtime'; action = 'Preview'; year = '2026'; month = '12' }; Wait-Task; $a = Get-Content "$WorkDir\args.txt" -Raw -Encoding UTF8
Check '用登入者的員編' (-not $r.err -and $a -match '"EmpNo":"88888"' -and $a -match 'Y=2026 M=12') "$($r.err) $a"
Check '加班時 Esc 歸小幫手' ([EscWatch]::ControlFile -eq $ControlFile)
$ScheduleMonth = @{ Year = 2026; Month = 12 }; $Schedule = @{ '2026-12-05' = '9076' }
$r = Call 'POST /api/task' @{ kind = 'overtime'; action = 'Apply'; year = '2026'; month = '11' }; Check '月份不同不送出' ($r.err -match '沒有執行') $r.err
$script:Who = '77777'; $r = Call 'POST /api/task' @{ kind = 'overtime'; action = 'Apply'; year = '2026'; month = '12' }; Check '換人登入不送出' ($r.err -match '員工編號') $r.err
$script:Who = '88888'; $r = Call 'POST /api/task' @{ kind = 'overtime'; action = 'Apply'; year = '2026'; month = '12' }; Wait-Task
Check '都一致才送出' (-not $r.err -and (Get-Content "$WorkDir\args.txt" -Raw) -match 'A=Apply.*schedule\.json') $r.err

# 手術表單：判斷不出來的要使用者自己選
$job = @{ zhDiagnosis = 'a'; zhProcedure = 'b' }
$r = Call 'POST /api/task' @{ kind = 'surgery'; job = [pscustomobject]($job + @{ steps = @('form4'); site = ''; anesthesiaKey = 'GA' }) }; Check '沒選手術部位不能填查核表' ($r.err -match '手術部位') $r.err
$r = Call 'POST /api/task' @{ kind = 'surgery'; job = [pscustomobject]($job + @{ steps = @('form3'); site = '左側'; anesthesiaKey = '' }) }; Check '沒選麻醉不能填評估紀錄' ($r.err -match '麻醉') $r.err
$null = Call 'POST /api/restart'; Check '更新後要求重新啟動' ($script:RestartRequested -and $script:RestartSilent)

# 重新啟動的通關碼
$RestartFile = "$root\tmp\restart.json"; $Token = 'a' * 32
Save-RestartToken; Clear-Log; $got = Get-StartToken
Check '重新啟動沿用通關碼，用過就刪' ($got -eq $Token -and -not (Test-Path $RestartFile) -and -not (Get-Log)) "$got $(Get-Log)"
$got = Get-StartToken; Check '平常啟動用新的' ($got -match '^[0-9a-f]{32}$' -and $got -ne $Token -and -not (Get-Log)) "$got $(Get-Log)"
[IO.File]::WriteAllText($RestartFile, '{壞掉'); $got = Get-StartToken
Check '通關碼讀不到：換新的並留紀錄' ($got -match '^[0-9a-f]{32}$' -and (Get-Log) -match '讀不到上次留下的通關碼') (Get-Log)
Save-RestartToken; (Get-Item $RestartFile).LastWriteTime = (Get-Date).AddMinutes(-5); Clear-Log; $got = Get-StartToken
Check '通關碼過期：換新的並留紀錄' ($got -ne $Token -and (Get-Log) -match '過期') (Get-Log)
$RestartFile = "$root\沒有這個資料夾\restart.json"; Clear-Log; Save-RestartToken
Check '通關碼存不進去會留紀錄' ((Get-Log) -match '通關碼沒有存成功') (Get-Log)

# 員工名單：在背景另一個程序裡更新，函式不可以用到伺服器的變數
$fn = [Management.Automation.Language.Parser]::ParseInput(((Get-FileFunctions $serverFile 'Sync-EipRoster') -join ''), [ref]$null, [ref]$null)
$find = { param($T) $fn.FindAll({ param($n) $n -is $T }.GetNewClosure(), $true) }
$set = @(& $find ([Management.Automation.Language.AssignmentStatementAst]) | ForEach-Object { $_.Left.Extent.Text -replace '^.*\$', '' }) +
       @(& $find ([Management.Automation.Language.ForEachStatementAst]) | ForEach-Object { $_.Variable.VariablePath.UserPath }) +
       @(& $find ([Management.Automation.Language.ParameterAst]) | ForEach-Object { $_.Name.VariablePath.UserPath }) + '_', 'Matches', 'true', 'false', 'null'
$free = @(& $find ([Management.Automation.Language.VariableExpressionAst]) | ForEach-Object { $_.VariablePath.UserPath } | Sort-Object -Unique | Where-Object { $_ -notin $set })
Check '名單更新不靠外面的變數' (-not $free) ($free -join ', ')
$script:Page = ''; function Invoke-WebRequest { [pscustomobject]@{ Content = $script:Page } }   # 假的院內通訊錄
$roster = "$Dir\data\roster.json"
$sync = { try { Sync-EipRoster $roster; '' } catch { $_.Exception.Message } }
$e = & $sync; Check '通訊錄沒有名單會說原因' ($e -match '沒有名單' -and -not (Test-Path $roster)) $e
$head = '<table><tr><th>員工姓名</th><th>員工代號</th><th>手機全碼</th></tr>'
$script:Page = $head + '<tr><td>測試</td><td>1</td><td>0</td></tr></table>'; $e = & $sync; Check '名單太短不採用' ($e -match '看起來不完整' -and -not (Test-Path $roster)) $e
$script:Page = $head + ((1..60 | ForEach-Object { "<tr><td>測試$_</td><td>$(80000 + $_)</td><td>0</td></tr>" }) -join '') + '</table>'; $e = & $sync
Check '名單正常就存起來' (-not $e -and @(([IO.File]::ReadAllText($roster) | ConvertFrom-Json).rows).Count -eq 60) $e
function Wait-Roster { for ($i = 0; $i -lt 80; $i++) { $u = Get-CurrentUser; if (-not $u.syncing) { return $u }; Start-Sleep -Milliseconds 250 } }
(Get-Item $roster).LastWriteTime = (Get-Date).AddDays(-8); $RosterJob = $null; $RosterTried = $false; $RosterById = $null; $script:Who = '80007'; Clear-Log
function Sync-EipRoster { param($OutPath) throw '測試：連不到院內網站' }
$u = Wait-Roster
Check '背景更新失敗：沿用舊名單並留紀錄' ($u.name -eq '測試7' -and (Get-Log) -match '更新員工名單失敗.*連不到院內網站') "$(Json $u) $(Get-Log)"
function Sync-EipRoster { param($OutPath) [IO.File]::WriteAllText($OutPath, '{"rows":[{"id":"80007","name":"新名字"}]}', (New-Object Text.UTF8Encoding $false)) }
$RosterTried = $false; Clear-Log; $u = Wait-Roster
Check '背景更新成功就換新名單，不留失敗紀錄' ($u.name -eq '新名字' -and -not (Get-Log)) "$(Json $u) $(Get-Log)"
[IO.File]::WriteAllText($roster, '{壞掉'); $RosterById = $null; Clear-Log; $null = Get-CurrentUser
Check '名單檔壞掉會留紀錄' ((Get-Log) -match '讀取員工名單失敗') (Get-Log)
# 開職涯作業系統：作業專用的 Chrome，沿用 PMENU 本次登入的 apiSID 進 UCLA（免帳密）
$sidFile = "$root\tmp\apisid.txt"; $fakeSid = 'a1b2' * 10; $fakePwd = 'SECRETpw9527'
[IO.File]::WriteAllText($sidFile, '{"ltyp":"P","id":"88888","pwd":"' + $fakePwd + '","loc_no":50,"val":"' + $fakeSid + '"}', (New-Object Text.UTF8Encoding $false))
$script:CdpApiSidFile = $sidFile
$script:Started = @(); function Start-Process { $script:Started += , @($args) }
Clear-Log
foreach ($w in "cdp", "cdp-profile") {
    $script:Started = @(); $e = try { Open-Thing $w; "" } catch { $_.Exception.Message }; $a = "$($script:Started | ForEach-Object { $_ })"
    Check "開 CDP（$w）：專用 Chrome 進 UCLA 帶 apiSID" (-not $e -and $a.Contains("$Dir\data\chrome-cdp") -and $a.Contains("https://tias.sltung.com.tw/VUE/UCLA/?apiSID=$fakeSid#tdh-passport") -and $a -notmatch "eip\.") "$e $a"
    Check "開 CDP（$w）：只帶 apiSID，不帶帳密" (-not $a.Contains($fakePwd)) $a
}
# 拿不到 apiSID（PMENU 沒登入）就開純入口，讓使用者自己登入
$script:CdpApiSidFile = "$root\tmp\沒有這個檔.txt"
$script:Started = @(); $null = Open-Thing 'cdp'; $a = "$($script:Started | ForEach-Object { $_ })"
Check '開 CDP：拿不到 apiSID 就開純入口' ($a.Contains('https://tias.sltung.com.tw/VUE/UCLA/#tdh-passport') -and $a -notmatch "apiSID=") $a
Check '開 CDP：apiSID 不寫進紀錄' ((Get-Log) -notmatch [regex]::Escape($fakeSid)) (Get-Log)
Remove-Item Function:\Start-Process
Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
Complete-Test
