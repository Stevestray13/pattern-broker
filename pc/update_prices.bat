@echo off
rem Pattern Broker: copies the latest hourly prices from your phone app's website into the addon.
rem Edit the two lines below once, then double-click this file before you play
rem (or put a shortcut to it in shell:startup so it runs when Windows starts).

set "SITE=https://YOUR-GITHUB-NAME.github.io/pattern-broker"
set "ADDON=C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\PatternBroker"

if not exist "%ADDON%\PatternBroker.toc" (
  echo Can't find the addon at:
  echo   "%ADDON%"
  echo Open this file in Notepad and fix the ADDON line.
  pause
  exit /b 1
)

curl -fsSL -o "%ADDON%\PatternBroker_Data.tmp" "%SITE%/PatternBroker_Data.lua"
if errorlevel 1 (
  echo Couldn't download prices. Check the SITE line and your internet connection.
  del "%ADDON%\PatternBroker_Data.tmp" 2>nul
  pause
  exit /b 1
)
move /y "%ADDON%\PatternBroker_Data.tmp" "%ADDON%\PatternBroker_Data.lua" >nul
echo Prices updated. If WoW is already open, type /reload in game.
timeout /t 4 >nul
