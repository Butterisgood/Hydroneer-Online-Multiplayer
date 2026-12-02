@echo off
setlocal
set "PSModulePath="
set "peerPython=%LOCALAPPDATA%\HydroMultiplayer\FriendRuntime\python.exe"
if not exist "%peerPython%" set "peerPython=%LOCALAPPDATA%\HydroMultiplayer\PeerEnv\Scripts\python.exe"
"%peerPython%" -B "%~dp0FriendSession.py" %1 %2
exit /b %errorlevel%
