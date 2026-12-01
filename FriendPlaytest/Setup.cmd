@echo off
setlocal
rem Windows PowerShell must resolve its own modules even if a newer shell launched Setup.
set "PSModulePath="
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0Setup.ps1"
set "setupExitCode=%ERRORLEVEL%"
echo.
pause
exit /b %setupExitCode%
