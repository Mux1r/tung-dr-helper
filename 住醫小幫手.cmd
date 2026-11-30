@echo off
rem Double-click to start (no shortcut needed). conhost --headless hides the console; this window closes right away.
start "" "%SystemRoot%\System32\conhost.exe" --headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dpn0.ps1"
