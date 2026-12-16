Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
appDir = fso.GetParentFolderName(WScript.ScriptFullName)
scriptName = ChrW(&H7AE5) & ChrW(&H7AE5) & ChrW(&H91AB) & ChrW(&H5E2B) & ChrW(&H52A9) & ChrW(&H624B) & ".ps1"
extra = ""
If WScript.Arguments.Count > 0 Then extra = " " & WScript.Arguments(0)
cmd = "conhost.exe --headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & appDir & "\" & scriptName & """" & extra
sh.Run cmd, 0, False
