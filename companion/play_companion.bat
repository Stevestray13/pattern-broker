@echo off
rem Pattern Broker play mode: start this while you play.
rem It takes the cloud updater's prices from GitHub and adds your own trades and sales from the addon,
rem then writes the addon's price file. No Blizzard key needed. Set [cloud] repo in config.ini first.
rem Close this window when you stop playing: the cloud keeps collecting prices without your PC.
cd /d "%~dp0"
python pattern_broker_companion.py play
pause
