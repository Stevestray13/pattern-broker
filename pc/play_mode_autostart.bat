@echo off
rem Pattern Broker: start play mode with Windows, minimised, so the newest prices are always on disk for the
rem addon (Blizzard publishes every hour; /reload or the "Load latest prices" button loads them in game).
rem Run this once. To stop it starting with Windows, run:  play_mode_autostart.bat remove

set "COMPANION=%~dp0..\companion"
set "LINK=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\Pattern Broker play mode.lnk"

if /i "%~1"=="remove" (
  del "%LINK%" 2>nul
  echo Play mode no longer starts with Windows.
  pause
  exit /b 0
)

if not exist "%COMPANION%\play_companion.bat" (
  echo Can't find companion\play_companion.bat next to this folder.
  pause
  exit /b 1
)

powershell -NoProfile -Command "$s = (New-Object -ComObject WScript.Shell).CreateShortcut($env:LINK); $s.TargetPath = (Resolve-Path $env:COMPANION).Path + '\play_companion.bat'; $s.WorkingDirectory = (Resolve-Path $env:COMPANION).Path; $s.WindowStyle = 7; $s.Description = 'Pattern Broker play mode'; $s.Save()"
if errorlevel 1 (
  echo Couldn't create the shortcut.
  pause
  exit /b 1
)
echo Done: play mode now starts with Windows, minimised on the taskbar.
echo Starting it now as well...
start "Pattern Broker play mode" /min "%COMPANION%\play_companion.bat"
pause
