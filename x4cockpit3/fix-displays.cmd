@echo off
rem Sets every monitor to its proper mode and arrangement (see fix-displays.ps1).
rem   fix-displays.cmd            apply
rem   fix-displays.cmd -WhatIf    only show what it would do
rem   fix-displays.cmd -Revert    back to the settings saved before the last apply
rem   fix-displays.cmd -Swap      the two Dells are the other way round
rem   fix-displays.cmd -Sides dsr     only the Dells: DSR 2560x1440 at y=0 (cockpit -2560,0,8560,1440)
rem   fix-displays.cmd -Sides native  only the Dells: back to 1920x1080 at y=180
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0fix-displays.ps1" %*
if errorlevel 1 pause
