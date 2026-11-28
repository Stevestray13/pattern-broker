@echo off
rem Starts the Pattern Broker companion. Put a shortcut to this file in shell:startup to run it with Windows.
cd /d "%~dp0"
python pattern_broker_companion.py run
pause
