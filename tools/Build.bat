@echo off
setlocal EnableExtensions DisableDelayedExpansion
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0Build.ps1"
set "result=%errorlevel%"
echo(
if "%result%"=="0" echo Build complete. Open Vaw.Setup.exe in this folder.
if not "%result%"=="0" echo Build failed. Review the error above.
pause
exit /b %result%
