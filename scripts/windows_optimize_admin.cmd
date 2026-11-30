@echo off
setlocal
title Admin: Windows optimization (traced)
echo.
echo   ADMIN: Windows Search off + High performance idle CPU minimum
echo   Requires administrator credentials once (UAC prompt).
echo   Every run writes one log: %~dp0receipts\WINDOWS_OPTIMIZE_*.log
echo.
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -File "%~dp0windows_optimize_admin_run.ps1" %*
exit /b %ERRORLEVEL%
