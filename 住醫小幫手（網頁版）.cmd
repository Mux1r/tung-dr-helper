@echo off
rem Double-click to start the web version (no shortcut needed).
start "" "%SystemRoot%\System32\conhost.exe" --headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0web\server.ps1"
