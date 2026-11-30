#Requires -RunAsAdministrator
[CmdletBinding()]
param([switch]$ShowResult)

$ErrorActionPreference = 'Stop'

function Test-PendingWindowsUpdate {
    $paths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Orchestrator\RebootRequired'
    )
    foreach ($path in $paths) {
        if (Test-Path -LiteralPath $path) { return $true }
    }
    $updates = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Updates' -ErrorAction Ignore
    return ($null -ne $updates -and ([int]$updates.UpdateExeVolatile) -ne 0)
}

function Disable-VerifiedService([string]$Name) {
    try {
        $service = Get-Service -Name $Name -ErrorAction Stop
    } catch {
        if ($_.FullyQualifiedErrorId -like 'NoServiceFoundForGivenName*') {
            Write-Host "[N/A] $Name is not installed."
            return
        }
        throw
    }

    if ($service.StartType -ne 'Disabled') { Set-Service -Name $Name -StartupType Disabled }
    if ($service.Status -ne 'Stopped') {
        Stop-Service -Name $Name
        $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
    }
    $state = Get-Service -Name $Name
    if ($state.Status -ne 'Stopped' -or $state.StartType -ne 'Disabled') {
        throw "Readback: $($state.Status), startup $($state.StartType)."
    }
    Write-Host "[OK] $Name - Stopped, Disabled" -ForegroundColor Green
}

function Invoke-PowerCfg {
    $output = & "$env:SystemRoot\System32\powercfg.exe" @args
    if ($LASTEXITCODE -ne 0) { throw "powercfg $args failed ($LASTEXITCODE): $output" }
    return $output
}

function Get-ActiveScheme {
    $output = Invoke-PowerCfg /getactivescheme
    if (($output -join ' ') -notmatch '[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}') {
        throw "Cannot read the active power scheme: $output"
    }
    return $Matches[0]
}

function Get-AcProcessorMinimum([string]$Scheme) {
    $lines = @(Invoke-PowerCfg /query $Scheme SUB_PROCESSOR PROCTHROTTLEMIN | Where-Object { $_.Trim() })
    # The final two records are the current AC and DC indices, in that order.
    if ($lines.Count -lt 2 -or $lines[-1] -notmatch ':\s*0x[0-9a-f]+\s*$' -or
        $lines[-2] -notmatch ':\s*0x([0-9a-f]+)\s*$') {
        throw 'Cannot read the processor minimum from powercfg.'
    }
    return [Convert]::ToInt32($Matches[1], 16)
}

function Set-IdleProcessorMinimum {
    $highPerformance = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
    # AC only (desktop without a battery, decision of 30.11.2026): DC values and the maximum stay untouched.
    $targetMinimum = 1
    if ((Get-ActiveScheme) -ne $highPerformance) {
        Write-Host '[SKIP] The active scheme is not High performance.'
        return
    }
    $minimum = Get-AcProcessorMinimum $highPerformance
    if ($minimum -lt 0 -or $minimum -gt 100) { throw "Unexpected AC processor minimum: $minimum." }
    if ($minimum -eq $targetMinimum) {
        Write-Host "[OK] High performance: AC processor minimum is already $targetMinimum%." -ForegroundColor Green
        return
    }
    if ($minimum -lt $targetMinimum) {
        # This step only lowers the minimum: a lower value is left as it is and reported on its own line.
        Write-Host "[SKIP] AC processor minimum is $minimum%, below the $targetMinimum% target; not raised."
        return
    }
    if ((Get-ActiveScheme) -ne $highPerformance) {
        Write-Host '[SKIP] Power scheme changed before the adjustment.'
        return
    }
    Invoke-PowerCfg /setacvalueindex $highPerformance SUB_PROCESSOR PROCTHROTTLEMIN $targetMinimum
    if ((Get-ActiveScheme) -ne $highPerformance) {
        throw 'AC minimum saved to High performance. The active scheme changed before applying it.'
    }
    # Resolve SCHEME_CURRENT at invocation. Never switch back to the previous plan.
    Invoke-PowerCfg /setactive SCHEME_CURRENT
    if ((Get-ActiveScheme) -ne $highPerformance -or (Get-AcProcessorMinimum $highPerformance) -ne $targetMinimum) {
        throw 'The active plan and its AC processor minimum could not be verified together.'
    }
    Write-Host "[OK] High performance: AC processor minimum is $targetMinimum% (was $minimum%)." -ForegroundColor Green
}

$exitCode = 0
try {
    if (Test-PendingWindowsUpdate) {
        Write-Warning 'Pending Windows Update. Settings skipped.'
        $exitCode = 2
    } else {
        try { Disable-VerifiedService 'WSearch' } catch {
            Write-Host "[FAILED] Windows Search: $_" -ForegroundColor Red
            $exitCode = 1
        }
        try { Set-IdleProcessorMinimum } catch {
            Write-Host "[FAILED] CPU power setting: $_" -ForegroundColor Red
            $exitCode = 1
        }
    }
} catch {
    Write-Host "[FAILED] $_" -ForegroundColor Red
    $exitCode = 1
}
if ($ShowResult) { Start-Sleep -Seconds 5 }
exit $exitCode
