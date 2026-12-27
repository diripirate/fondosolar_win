@echo off
if not exist "%~dp0FondoSolar-GUI.ps1" (
  echo Falta FondoSolar-GUI.ps1. Extrae todos los archivos del ZIP.
  pause
  exit /b 1
)
if not exist "%~dp0FondoSolar.ps1" (
  echo Falta FondoSolar.ps1. Extrae todos los archivos del ZIP.
  pause
  exit /b 1
)
set "FONDOSOLAR_GUI=%~dp0FondoSolar-GUI.ps1"
start "" "%SystemRoot%\System32\conhost.exe" --headless "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy RemoteSigned -Command "try { & $env:FONDOSOLAR_GUI } catch { Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'FondoSolar') | Out-Null }"
