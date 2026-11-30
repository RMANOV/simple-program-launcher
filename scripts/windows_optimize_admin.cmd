@echo off
setlocal
title Admin: Windows optimization (traced)
if defined WO_RECEIPTS (set "RECEIPTS=%WO_RECEIPTS%") else (set "RECEIPTS=%~dp0receipts")
if not exist "%RECEIPTS%" mkdir "%RECEIPTS%"
set "CMDLOG=%RECEIPTS%\WINDOWS_OPTIMIZE_CMD.log"
set "ERRF=%RECEIPTS%\WINDOWS_OPTIMIZE_CMD_last_stderr.txt"
echo.
echo   ADMIN: Windows Search off + High performance idle CPU minimum
echo   Requires administrator credentials once (UAC prompt).
echo   Per-run log: %RECEIPTS%\WINDOWS_OPTIMIZE_*.log
echo   Wrapper log: %CMDLOG%
echo.
>>"%CMDLOG%" echo [cmd] %date% %time% start user=%USERDOMAIN%\%USERNAME%
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -File "%~dp0windows_optimize_admin_run.ps1" -ReceiptDir "%RECEIPTS%" -NoPause %* 2>"%ERRF%"
set "RC=%ERRORLEVEL%"
>>"%CMDLOG%" echo [cmd] %date% %time% runner exit code %RC%
for %%A in ("%ERRF%") do if %%~zA GTR 0 (
    echo   Runner error output:
    type "%ERRF%"
    >>"%CMDLOG%" echo [cmd] runner stderr:
    type "%ERRF%" >>"%CMDLOG%"
)
echo.
echo   Exit code: %RC%   (0 = OK; any other value = not done, see the logs)
if not defined WO_NO_PAUSE pause
exit /b %RC%
