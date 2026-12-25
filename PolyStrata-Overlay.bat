@echo off
rem Start PolyStrata live overlay (translucent always-on-top widget) without a console window.
start "" wscript.exe "%~dp0strata-overlay-launch.vbs"
exit /b 0
