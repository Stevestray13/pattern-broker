@echo off
rem Pattern Broker updater: downloads the newest version from GitHub and installs it.
rem  - copies the addon into your AddOns folder (your prices file and saved data are kept)
rem  - updates the companion folder next to this one (config.ini and your history are kept)
rem  - adds the [cloud] settings to config.ini if they're missing
rem Close WoW first, or type /reload afterwards. Edit the ADDONS line if WoW is installed elsewhere.

set "ADDONS=C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns"
set "REPO=Stevestray13/pattern-broker"
set "COMPANION=%~dp0..\companion"
set "WORK=%TEMP%\pattern_broker_update"

if not exist "%ADDONS%" (
  echo Can't find your AddOns folder at:
  echo   "%ADDONS%"
  echo Open this file in Notepad and fix the ADDONS line.
  pause
  exit /b 1
)

echo Downloading the newest Pattern Broker...
rmdir /s /q "%WORK%" 2>nul
mkdir "%WORK%"
curl -fsSL -o "%WORK%\pb.zip" "https://github.com/%REPO%/archive/refs/heads/main.zip"
if errorlevel 1 (
  echo Download failed. Check your internet connection.
  pause
  exit /b 1
)
powershell -NoProfile -Command "Expand-Archive -Force '%WORK%\pb.zip' '%WORK%'"
for /d %%D in ("%WORK%\pattern-broker-*") do set "SRC=%%D"
if not defined SRC (
  echo Couldn't unpack the download.
  pause
  exit /b 1
)

echo Installing the addon...
robocopy "%SRC%\PatternBroker" "%ADDONS%\PatternBroker" /E /XF PatternBroker_Data.lua /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 (
  echo Couldn't copy the addon. Close WoW and try again, or run this as administrator.
  pause
  exit /b 1
)
if not exist "%ADDONS%\PatternBroker\PatternBroker_Data.lua" copy "%SRC%\PatternBroker\PatternBroker_Data.lua" "%ADDONS%\PatternBroker\" >nul

echo Updating the PC helpers...
robocopy "%SRC%\pc" "%~dp0." /E /XF update_prices.bat install_update.bat /NFL /NDL /NJH /NJS /NP >nul

echo Updating the companion...
robocopy "%SRC%\companion" "%COMPANION%" /E /XF config.ini *.sqlite *.etag /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 (
  echo Couldn't update the companion. Close play_companion and try again.
  pause
  exit /b 1
)
if not exist "%COMPANION%\config.ini" copy "%COMPANION%\config.example.ini" "%COMPANION%\config.ini" >nul
findstr /b /c:"[cloud]" "%COMPANION%\config.ini" >nul
if not errorlevel 1 goto fixrepo
>>"%COMPANION%\config.ini" echo.
>>"%COMPANION%\config.ini" echo [cloud]
>>"%COMPANION%\config.ini" echo repo = %REPO%
>>"%COMPANION%\config.ini" echo token = PUT_YOUR_GITHUB_TOKEN_HERE
goto configdone
:fixrepo
powershell -NoProfile -Command "(Get-Content -LiteralPath '%COMPANION%\config.ini') -replace '^repo = YOUR-GITHUB-NAME/pattern-broker$', 'repo = %REPO%' | Set-Content -LiteralPath '%COMPANION%\config.ini'"
:configdone

rmdir /s /q "%WORK%" 2>nul
echo.
echo Done. Pattern Broker is up to date.
findstr /c:"PUT_YOUR_GITHUB_TOKEN_HERE" "%COMPANION%\config.ini" >nul
if not errorlevel 1 (
  echo.
  echo One step left: open companion\config.ini in Notepad and put your GitHub token after "token = "
  echo so play mode can send your scans to the phone app. Then save.
)
pause
