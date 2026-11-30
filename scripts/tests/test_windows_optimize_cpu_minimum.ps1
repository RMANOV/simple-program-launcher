# Mock test for the CPU power step of windows_optimize_admin.ps1 (AC processor minimum under High performance).
# No elevation and no powercfg: the two functions are loaded from the script's syntax tree, powercfg is mocked,
# and the real power settings are never read or changed. Refuses to run from an elevated session.
# Usage: powershell -NoProfile -File tests\test_windows_optimize_cpu_minimum.ps1
$ErrorActionPreference = 'Stop'
if (([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Refusing to run from an elevated session.'
    exit 2
}
$target = Join-Path (Split-Path -Parent $PSScriptRoot) 'windows_optimize_admin.ps1'
$tokens = $null; $errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($target, [ref]$tokens, [ref]$errors)
if ($errors.Count) { Write-Host "PARSE ERRORS: $($errors.Count)"; exit 1 }
$wanted = 'Get-AcProcessorMinimum', 'Set-IdleProcessorMinimum'
$defs = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $wanted -contains $n.Name }, $true))
if ($defs.Count -ne 2) { Write-Host 'The two CPU functions were not found.'; exit 1 }
foreach ($d in $defs) { . ([scriptblock]::Create($d.Extent.Text)) }

$HP = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
$allCalls = New-Object System.Collections.ArrayList
function Reset-Machine([string]$Scheme, [int]$Ac, [int]$Dc, $ReportAfterSet = $null) {
    $script:scheme = $Scheme; $script:ac = $Ac; $script:dc = $Dc; $script:reportAfterSet = $ReportAfterSet
    $script:calls = New-Object System.Collections.ArrayList
}
function Get-ActiveScheme { $script:scheme }
function Invoke-PowerCfg {
    $line = $args -join ' '
    [void]$script:calls.Add($line); [void]$script:allCalls.Add($line)
    switch ($args[0]) {
        '/query' { return @('Power Setting GUID: 893dee8e-2bef-41e0-89c6-b55d0929964c  (Minimum processor state)',
                            ('    Current AC Power Setting Index: 0x{0:x8}' -f $script:ac),
                            ('    Current DC Power Setting Index: 0x{0:x8}' -f $script:dc)) }
        '/setacvalueindex' { $script:ac = if ($null -ne $script:reportAfterSet) { [int]$script:reportAfterSet } else { [int]$args[4] }; return }
        '/setactive' { return }
        default { throw "unexpected powercfg call: $line" }
    }
}
$results = @()
function Check([string]$Name, [bool]$Pass) { $script:results += [pscustomobject]@{ Case = $Name; Pass = $Pass } }
function Writes { @($script:calls | Where-Object { $_ -like '/set*' }) }
function Run-Step { Set-IdleProcessorMinimum 6>&1 | Out-String }
$expectedSet = "/setacvalueindex $HP SUB_PROCESSOR PROCTHROTTLEMIN 1"

Reset-Machine $HP 100 5; $out = Run-Step
Check 'AC 100 -> 1, DC 5 kept' (((Writes)[0] -eq $expectedSet) -and ($script:ac -eq 1) -and ($script:dc -eq 5) -and ($out -match 'minimum is 1% \(was 100%\)'))

Reset-Machine $HP 5 5; $out = Run-Step
Check 'AC 5 (previous version) -> 1' (((Writes)[0] -eq $expectedSet) -and ($script:ac -eq 1) -and ($out -match 'minimum is 1% \(was 5%\)'))

Reset-Machine $HP 1 5; $out = Run-Step
Check 'AC 1 -> no write (idempotent)' (((Writes).Count -eq 0) -and ($script:ac -eq 1) -and ($out -match 'already 1%'))

Reset-Machine '381b4222-f694-41f0-9685-ff5bb260df2e' 100 5; $out = Run-Step
Check 'other active plan -> no write' (((Writes).Count -eq 0) -and ($out -match 'not High performance'))

Reset-Machine $HP 0 5; $out = Run-Step
Check 'AC 0 -> not raised, reported separately' (((Writes).Count -eq 0) -and ($script:ac -eq 0) -and ($out -match 'below the 1% target; not raised'))

Reset-Machine $HP 100 5 5
$threw = $false
try { Set-IdleProcessorMinimum 6>&1 | Out-Null } catch { $threw = $_.Exception.Message -match 'could not be verified' }
Check 'readback 5 after setting 1 -> failure, not success' $threw

Reset-Machine $HP 101 5
$threw = $false
try { Set-IdleProcessorMinimum 6>&1 | Out-Null } catch { $threw = $_.Exception.Message -match 'Unexpected AC processor minimum' }
Check 'invalid AC 101 -> error, no write' ($threw -and ((Writes).Count -eq 0))

Check 'no DC value and no maximum touched in any case' (-not ($allCalls | Where-Object { $_ -match 'setdcvalueindex|PROCTHROTTLEMAX' }))

$results | Format-Table Case, Pass -AutoSize | Out-String -Width 200 | Write-Host
$pass = @($results | Where-Object { -not $_.Pass }).Count -eq 0
Write-Host ('CPU MINIMUM MOCK: {0} ({1}/{2} cases)' -f $(if ($pass) { 'PASS' } else { 'FAIL' }), @($results | Where-Object Pass).Count, $results.Count)
exit $(if ($pass) { 0 } else { 1 })
