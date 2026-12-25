#Requires -Version 5.1
# 預設內容檔（app\defaults\*.txt）的位置：自己改過的版本放在 app\data\defaults\，有就優先用。
# data\ 不會被更新覆蓋；直接改 app\defaults\ 也可以，下次更新時 update.ps1 會把改過的檔搬到 data\defaults\。
function Get-DefaultFile([string]$AppDir, [string]$Name) {
    $own = Join-Path $AppDir "data\defaults\$Name"
    if (Test-Path -LiteralPath $own) { $own } else { Join-Path $AppDir "defaults\$Name" }
}
