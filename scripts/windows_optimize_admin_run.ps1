# Traced runner for the "Windows optimization (admin)" launcher button.
#
# Starts windows_optimize_admin.ps1 in an elevated PowerShell (UAC) and records in ONE per-run log
# under scripts\receipts:
#   - every output stream of the elevated run, errors included, and its real exit code;
#   - afterwards, a non-elevated readback of WSearch: Status, StartType and sc.exe qc.
# The elevated side is an inline -EncodedCommand (not a script file), so even a load-time refusal of
# the optimizer (execution policy, #Requires, missing file) is written to the log instead of vanishing.
# It changes no policy and adds no bypass: whatever stops the optimizer is recorded, not hidden.
#
# Result codes: 0 OK only when the run exits 0 AND the readback proves the persistent off state:
#   Status Stopped, StartType Disabled and HKLM\SYSTEM\CurrentControlSet\Services\WSearch\Start = 4;
#   2 skipped by the optimizer (pending Windows Update); 3 exit 0 but the readback does not match;
#   4 exit 0 but the readback could not be completed (success not proven);
#   5 exit 0 but the elevated output was not captured (no [elevated] start line, or the logged
#     [elevated] exit code differs from the real process exit code), so success is not proven;
#   90 optimizer stopped before completion; 91 optimizer file missing; 92 no exit code;
#   1223 UAC cancelled (nothing ran elevated); 1224 elevated PowerShell could not be started;
#   any other value is the optimizer's own failure code.
# The [confirm] line carries the confirmation time and the last OS boot, both in UTC ISO 8601, so a
# read-only check after the next real restart can compare them. A test run proves nothing about a restart.
[CmdletBinding()]
param(
    [string]$Target = (Join-Path $PSScriptRoot 'windows_optimize_admin.ps1'),
    [string]$ReceiptDir = (Join-Path $PSScriptRoot 'receipts'),
    [string]$PowerShellExe = (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'),
    [switch]$NoElevate,          # tests only: the same path without the UAC prompt
    [switch]$NoPause,            # tests only: do not wait for Enter at the end
    [string]$SimulateReadback    # tests only, with -NoElevate: 'Status,StartType,Start' or 'unavailable'
)

$ErrorActionPreference = 'Stop'
if ($SimulateReadback -and -not $NoElevate) { throw '-SimulateReadback is a test switch and requires -NoElevate.' }
New-Item -ItemType Directory -Force -Path $ReceiptDir | Out-Null
$log = Join-Path $ReceiptDir ('WINDOWS_OPTIMIZE_{0}.log' -f (Get-Date -Format 'yyyyMMdd_HHmmss_fff'))
function Write-Log([string]$Text) { Add-Content -LiteralPath $log -Value $Text -Encoding UTF8 }

$mode = if ($NoElevate) { 'NO-ELEVATE (test)' } else { 'UAC' }
Write-Log ('[wrapper] start {0:yyyy-MM-dd HH:mm:ss} user={1} computer={2} mode={3}' -f (Get-Date), [Security.Principal.WindowsIdentity]::GetCurrent().Name, $env:COMPUTERNAME, $mode)
Write-Log ('[wrapper] optimizer {0}' -f $Target)

$code = $null
$elevatedRan = $false
if (-not (Test-Path -LiteralPath $Target -PathType Leaf)) {
    Write-Log '[wrapper] FAILED: optimizer file not found; nothing was started.'
    $code = 91
} else {
    Write-Log ('[wrapper] optimizer SHA-256 {0}' -f (Get-FileHash -LiteralPath $Target -Algorithm SHA256).Hash)
    $q = { param([string]$s) $s -replace "'", "''" }
    $inline = @"
`$ErrorActionPreference = 'Continue'
`$log = '$(& $q $log)'
`$target = '$(& $q $Target)'
function W([string]`$t) { Add-Content -LiteralPath `$log -Value `$t -Encoding UTF8 }
`$id = [Security.Principal.WindowsIdentity]::GetCurrent()
W ('[elevated] start {0:yyyy-MM-dd HH:mm:ss} user={1} admin={2}' -f (Get-Date), `$id.Name, ([Security.Principal.WindowsPrincipal]`$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))
`$code = `$null
try {
    & `$target -ShowResult *>&1 | ForEach-Object { W ('  ' + (`$_ | Out-String).TrimEnd()) }
    `$code = `$LASTEXITCODE
} catch {
    W ('[elevated] optimizer stopped before completion: {0}: {1}' -f `$_.Exception.GetType().FullName, `$_.Exception.Message)
    `$code = 90
}
if (`$null -eq `$code) { W '[elevated] optimizer returned no exit code'; `$code = 92 }
W ('[elevated] exit code {0}' -f `$code)
exit `$code
"@
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($inline))
    $argLine = "-NoLogo -NoProfile -EncodedCommand $encoded"
    # Process.Start with ShellExecute keeps the Win32 error intact: a cancelled UAC prompt arrives as
    # Win32Exception NativeErrorCode 1223 (ERROR_CANCELLED); Start-Process in PS 5.1 may wrap it away.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $PowerShellExe
    $psi.Arguments = $argLine
    $psi.UseShellExecute = $true
    if ($NoElevate) { $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden }
    else { $psi.Verb = 'runas'; Write-Host 'Requesting administrator rights (UAC)...' -ForegroundColor Yellow }
    try {
        $p = [System.Diagnostics.Process]::Start($psi)
        if ($null -eq $p) { throw 'Process.Start returned no process.' }
        $p.WaitForExit()
        $elevatedRan = $true
        $code = $p.ExitCode
        if ($null -eq $code) { Write-Log '[wrapper] elevated process exit code unavailable'; $code = 92 }
        else { Write-Log ('[wrapper] elevated process exit code {0}' -f $code) }
    } catch {
        $w = $_.Exception
        while ($w -and -not ($w -is [System.ComponentModel.Win32Exception])) { $w = $w.InnerException }
        if ($w -and $w.NativeErrorCode -eq 1223) {
            Write-Log '[wrapper] NOT RUN: the UAC prompt was cancelled; nothing ran elevated.'
            $code = 1223
        } else {
            Write-Log ('[wrapper] FAILED: the elevated PowerShell could not be started: {0}' -f $_.Exception.Message)
            $code = 1224
        }
    }
}

$captureOk = $false
if ($elevatedRan) {
    $logText = Get-Content -LiteralPath $log -Raw -Encoding UTF8
    $exitLines = [regex]::Matches($logText, '\[elevated\] exit code (-?\d+)')
    $hasStart = $logText -match '\[elevated\] start '
    $loggedCode = if ($exitLines.Count) { $exitLines[$exitLines.Count - 1].Groups[1].Value } else { 'none' }
    if ($hasStart -and $exitLines.Count -and ([int]$loggedCode -eq [int]$code)) {
        $captureOk = $true
        Write-Log '[wrapper] elevated output captured; the logged exit code matches the real exit code'
    } else {
        Write-Log ('[wrapper] WARNING: elevated output not captured completely (start line={0}, logged exit code={1}, real exit code={2})' -f $hasStart, $loggedCode, $code)
    }
}

$status = ''; $startType = ''; $regStart = $null; $readbackOk = $true
try {
    $svc = Get-Service -Name 'WSearch' -ErrorAction Stop
    $status = [string]$svc.Status; $startType = [string]$svc.StartType
    Write-Log ('[readback] WSearch Status={0} StartType={1}' -f $status, $startType)
} catch {
    $readbackOk = $false
    Write-Log ('[readback] WSearch service unavailable: {0}' -f $_.Exception.Message)
}
try {
    $reg = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\WSearch' -ErrorAction Stop
    $regStart = $reg.Start
    Write-Log ('[readback] HKLM\SYSTEM\CurrentControlSet\Services\WSearch Start={0} DelayedAutostart={1}' -f $regStart, $reg.DelayedAutostart)
} catch {
    $readbackOk = $false
    Write-Log ('[readback] registry value Start unavailable: {0}' -f $_.Exception.Message)
}
Write-Log '[readback] sc.exe qc WSearch:'
Write-Log ((& "$env:SystemRoot\System32\sc.exe" qc WSearch 2>&1 | Out-String).TrimEnd())

$simulated = $false
if ($SimulateReadback) {
    $simulated = $true
    if ($SimulateReadback -eq 'unavailable') { $readbackOk = $false; $status = ''; $startType = ''; $regStart = $null }
    else { $s = $SimulateReadback -split ','; $status = $s[0]; $startType = $s[1]; $regStart = [int]$s[2]; $readbackOk = $true }
    Write-Log ('[readback] SIMULATED FOR TEST: {0} (not a real state)' -f $SimulateReadback)
}

try { $bootUtc = (Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
catch { $bootUtc = 'unavailable' }
Write-Log ('[confirm] utc={0} last_boot_utc={1} status={2} start_type={3} registry_start={4}{5}' -f (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'), $bootUtc, $status, $startType, $regStart, $(if ($simulated) { ' simulated=true' } else { '' }))

switch ($code) {
    0 {
        if (-not $captureOk) { $verdict = 'FAILED: exit code 0 but the elevated output was not captured; success not proven'; $final = 5 }
        elseif (-not $readbackOk) { $verdict = 'FAILED: exit code 0 but the readback could not be completed; success not proven'; $final = 4 }
        elseif ($status -eq 'Stopped' -and $startType -eq 'Disabled' -and $regStart -eq 4) { $verdict = 'OK: Windows Search is stopped and disabled (Start=4)'; $final = 0 }
        else { $verdict = ('FAILED: exit code 0 but readback is {0}/{1}/Start={2}' -f $status, $startType, $regStart); $final = 3 }
    }
    2 { $verdict = 'SKIPPED: pending Windows Update; nothing was applied'; $final = 2 }
    1223 { $verdict = 'NOT RUN: UAC was cancelled'; $final = 1223 }
    default { $verdict = ('FAILED: exit code {0}' -f $code); $final = [int]$code }
}
if ($simulated) { $verdict = 'TEST ONLY - ' + $verdict }
Write-Log ('RESULT {0} (code {1})' -f $verdict, $final)
Write-Log ('[wrapper] end {0:yyyy-MM-dd HH:mm:ss}' -f (Get-Date))

Get-Content -LiteralPath $log -Encoding UTF8 | ForEach-Object { Write-Host $_ }
Write-Host ('LOG {0}' -f $log) -ForegroundColor Cyan
if (-not $NoPause) { [void](Read-Host 'Press Enter to close') }
exit $final
