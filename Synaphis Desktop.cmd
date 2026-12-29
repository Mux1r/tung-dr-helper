@echo off
rem Double-click to start Synaphis Desktop (no shortcut needed); opens the web version. conhost --headless hides the console; this window closes right away.
start "" "%SystemRoot%\System32\conhost.exe" --headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0app\童童醫師助手.ps1"
