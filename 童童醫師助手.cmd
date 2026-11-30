@echo off
rem Double-click to start (no shortcut needed); opens the web version. conhost --headless hides the console; this window closes right away.
start "" "%SystemRoot%\System32\conhost.exe" --headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0app\%~n0.ps1"
