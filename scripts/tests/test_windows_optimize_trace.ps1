# Safe tests for windows_optimize_admin_run.ps1 / windows_optimize_admin.cmd.
# No elevation, no UAC prompt, no effect on Windows Search or power settings: only stub optimizers
# run, and the real optimizer is never started. Refuses to run from an elevated session.
# Usage: powershell -NoProfile -File tests\test_windows_optimize_trace.ps1 [-Keep]
param([switch]$Keep)
$ErrorActionPreference = 'Stop'
if (([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Refusing to run from an elevated session: these tests must not run with administrator rights.'
    exit 2
}
$scripts = Split-Path -Parent $PSScriptRoot
$runner = Join-Path $scripts 'windows_optimize_admin_run.ps1'
$cmd = Join-Path $scripts 'windows_optimize_admin.cmd'
$work = Join-Path ([IO.Path]::GetTempPath()) ('wo_trace_test_{0}' -f [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $work | Out-Null
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function New-Stub([string]$Name, [string]$Body) { $p = Join-Path $work $Name; Set-Content -LiteralPath $p -Value $Body -Encoding ASCII; $p }
$stubFail = New-Stub 'stub_fail.ps1' "Write-Host 'stub: step output'`r`nWrite-Error 'stub: step error on stderr'`r`nexit 7"
$stubSkip = New-Stub 'stub_skip.ps1' "Write-Warning 'Pending Windows Update. Settings skipped.'`r`nexit 2"
$stubOk = New-Stub 'stub_ok.ps1' "Write-Host '[OK] stub claims success'`r`nexit 0"
$stubNoExit = New-Stub 'stub_noexit.ps1' "Write-Host 'stub: finished without exit'"
$stubRequires = New-Stub 'stub_requires_admin.ps1' "#Requires -RunAsAdministrator`r`nexit 0"
# Simulates lost elevated output: wipes the per-run log written so far (the runner's $log is visible here).
$stubLoseLog = New-Stub 'stub_lose_log.ps1' "Clear-Content -LiteralPath `$log`r`nexit 0"

$before = Get-Service WSearch | Select-Object Status, StartType
$results = @()
function Invoke-Case([string]$Name, [int]$Expect, [string[]]$MustContain, [string[]]$Extra, [switch]$ViaCmd, [switch]$RunnerNotStarted) {
    $receipts = Join-Path $work ($Name -replace '\W', '_')
    if ($ViaCmd) {
        $argsList = @('-NoElevate') + $Extra
        $env:WO_RECEIPTS = $receipts; $env:WO_NO_PAUSE = '1'
        $cmdLine = '"' + $cmd + '" ' + (($argsList | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' ')
        & cmd.exe /d /c "call $cmdLine" *> $null
        $exit = $LASTEXITCODE
        Remove-Item Env:WO_RECEIPTS, Env:WO_NO_PAUSE
    } else {
        $argsList = @('-NoElevate', '-NoPause', '-ReceiptDir', $receipts) + $Extra
        & $ps -NoLogo -NoProfile -File $runner @argsList *> $null
        $exit = $LASTEXITCODE
    }
    $logFile = Get-ChildItem -LiteralPath $receipts -Filter 'WINDOWS_OPTIMIZE_2*.log' -ErrorAction SilentlyContinue | Select-Object -First 1
    $cmdLog = Join-Path $receipts 'WINDOWS_OPTIMIZE_CMD.log'
    $text = if ($logFile) { Get-Content -LiteralPath $logFile.FullName -Raw -Encoding UTF8 } else { '' }
    if ($ViaCmd -and (Test-Path -LiteralPath $cmdLog)) { $text += "`n" + (Get-Content -LiteralPath $cmdLog -Raw) }
    $missing = @($MustContain | Where-Object { $text -notmatch [regex]::Escape($_) })
    $traceOk = ($text -match '\[readback\] WSearch') -and
               ($text -match '\[confirm\] utc=\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ last_boot_utc=\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ .*registry_start=')
    if ($RunnerNotStarted) { $traceOk = -not $logFile }
    $pass = ($exit -eq $Expect) -and ($missing.Count -eq 0) -and $traceOk
    $script:results += [pscustomobject]@{ Case = $Name; Expected = $Expect; Exit = $exit; Pass = $pass; Missing = ($missing -join ' | '); Log = $(if ($logFile) { $logFile.FullName } else { $cmdLog }) }
}

Invoke-Case 'missing optimizer' 91 @('optimizer file not found', 'RESULT FAILED: exit code 91') @('-Target', (Join-Path $work 'does_not_exist.ps1'))
Invoke-Case 'optimizer exit 7 with stderr' 7 @('stub: step output', 'stub: step error on stderr', '[elevated] exit code 7', 'elevated output captured', 'RESULT FAILED: exit code 7') @('-Target', $stubFail)
Invoke-Case 'optimizer skip (exit 2)' 2 @('Pending Windows Update', 'RESULT SKIPPED') @('-Target', $stubSkip)
Invoke-Case 'exit 0, readback Running/Automatic/2 -> mismatch' 3 @('[OK] stub claims success', 'RESULT TEST ONLY - FAILED: exit code 0 but readback is Running/Automatic/Start=2') @('-Target', $stubOk, '-SimulateReadback', 'Running,Automatic,2')
Invoke-Case 'exit 0 but elevated output lost -> not proven' 5 @('WARNING: elevated output not captured', 'RESULT TEST ONLY - FAILED: exit code 0 but the elevated output was not captured') @('-Target', $stubLoseLog, '-SimulateReadback', 'Stopped,Disabled,4')
Invoke-Case 'optimizer without exit code' 92 @('returned no exit code', 'RESULT FAILED: exit code 92') @('-Target', $stubNoExit)
Invoke-Case '#Requires stub, not elevated (blocked at load)' 90 @('stopped before completion', 'ScriptRequiresException', 'RESULT FAILED: exit code 90') @('-Target', $stubRequires)
Invoke-Case 'elevated PowerShell cannot start' 1224 @('could not be started', 'RESULT FAILED: exit code 1224') @('-Target', $stubOk, '-PowerShellExe', (Join-Path $work 'no_such_powershell.exe'))
Invoke-Case 'entry point .cmd passes through' 7 @('[elevated] exit code 7', 'RESULT FAILED: exit code 7', '[cmd]', 'runner exit code 7') @('-Target', $stubFail) -ViaCmd
Invoke-Case 'entry point .cmd, runner not started' 1 @('runner exit code 1', 'runner stderr:', 'NoSuchParameter') @('-Target', $stubOk, '-NoSuchParameter') -ViaCmd -RunnerNotStarted
# Verdict logic only (simulated readback, clearly marked; not evidence of a real state or a restart):
Invoke-Case 'simulated Stopped/Disabled/4 -> OK branch' 0 @('elevated output captured', 'SIMULATED FOR TEST', 'simulated=true', 'RESULT TEST ONLY - OK') @('-Target', $stubOk, '-SimulateReadback', 'Stopped,Disabled,4')
Invoke-Case 'simulated Start=3 -> mismatch' 3 @('RESULT TEST ONLY - FAILED: exit code 0 but readback is Stopped/Disabled/Start=3') @('-Target', $stubOk, '-SimulateReadback', 'Stopped,Disabled,3')
Invoke-Case 'simulated unavailable readback -> not proven' 4 @('success not proven', 'RESULT TEST ONLY - FAILED') @('-Target', $stubOk, '-SimulateReadback', 'unavailable')

$after = Get-Service WSearch | Select-Object Status, StartType
$results | Format-Table Case, Expected, Exit, Pass, Missing -AutoSize | Out-String -Width 220 | Write-Host
$unchanged = ($before.Status -eq $after.Status) -and ($before.StartType -eq $after.StartType)
Write-Host ('WSearch before {0}/{1}, after {2}/{3}, unchanged={4}' -f $before.Status, $before.StartType, $after.Status, $after.StartType, $unchanged)
$allPass = (@($results | Where-Object { -not $_.Pass }).Count -eq 0) -and $unchanged
Write-Host ('TEST RESULT: {0} ({1}/{2} cases)' -f $(if ($allPass) { 'PASS' } else { 'FAIL' }), @($results | Where-Object Pass).Count, $results.Count)
Write-Host ('Logs: {0}' -f $work)
if (-not $Keep -and $allPass) { Remove-Item -LiteralPath $work -Recurse -Force }
exit $(if ($allPass) { 0 } else { 1 })
