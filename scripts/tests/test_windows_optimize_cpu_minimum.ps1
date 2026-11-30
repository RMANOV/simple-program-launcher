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
function Reset-Machine([string]$Scheme, [int]$Ac, [int]$Dc, $ReportAfterSet = $null) {
    $script:scheme = $Scheme; $script:ac = $Ac; $script:dc = $Dc; $script:reportAfterSet = $ReportAfterSet
    $script:calls = New-Object System.Collections.ArrayList
}
function Get-ActiveScheme { $script:scheme }
function Invoke-PowerCfg {
    [void]$script:calls.Add(($args -join ' '))
    switch ($args[0]) {
        '/query' { return @('Power Setting GUID: 893dee8e-2bef-41e0-89c6-b55d0929964c  (Minimum processor state)',
                            ('    Current AC Power Setting Index: 0x{0:x8}' -f $script:ac),
                            ('    Current DC Power Setting Index: 0x{0:x8}' -f $script:dc)) }
        '/setacvalueindex' { $script:ac = if ($null -ne $script:reportAfterSet) { [int]$script:reportAfterSet } else { [int]$args[4] }; return }
        '/setactive' { return }
        default { throw "unexpected powercfg call: $($args -join ' ')" }
    }
}
$results = @()
function Check([string]$Name, [bool]$Pass, [string]$Detail) { $script:results += [pscustomobject]@{ Case = $Name; Pass = $Pass; Detail = $Detail } }
function Set-Calls { @($script:calls | Where-Object { $_ -like '/set*' }) }

Reset-Machine $HP 100 5
$out = Set-IdleProcessorMinimum 6>&1 | Out-String
$sets = @($script:calls | Where-Object { $_ -like '/setacvalueindex*' })
Check 'High performance, AC 100 -> AC 1, DC 5 kept' (($sets.Count -eq 1) -and ($sets[0] -eq "/setacvalueindex $HP SUB_PROCESSOR PROCTHROTTLEMIN 1") -and ($script:ac -eq 1) -and ($script:dc -eq 5) -and ($out -match 'AC processor minimum is 1%')) ($script:calls -join ' ; ')
Check 'no DC value and no maximum touched' (-not ($script:calls | Where-Object { $_ -match 'setdcvalueindex|PROCTHROTTLEMAX' })) ''

Reset-Machine $HP 100 5 5
$threw = $false
try { Set-IdleProcessorMinimum 6>&1 | Out-Null } catch { $threw = $_.Exception.Message -match 'could not be verified' }
Check 'readback 5 after setting 1 -> failure, not success' $threw ''

Reset-Machine '381b4222-f694-41f0-9685-ff5bb260df2e' 100 5
$out = Set-IdleProcessorMinimum 6>&1 | Out-String
Check 'other active plan -> SKIP, nothing set' (((Set-Calls).Count -eq 0) -and ($out -match 'not High performance')) ''

Reset-Machine $HP 5 5
$out = Set-IdleProcessorMinimum 6>&1 | Out-String
Check 'existing non-default AC 5 -> SKIP, unchanged' (((Set-Calls).Count -eq 0) -and ($script:ac -eq 5) -and ($out -match 'Existing AC processor minimum: 5%')) ''

$results | Format-Table Case, Pass -AutoSize | Out-String -Width 200 | Write-Host
$pass = @($results | Where-Object { -not $_.Pass }).Count -eq 0
Write-Host ('CPU MINIMUM MOCK: {0} ({1}/{2} cases)' -f $(if ($pass) { 'PASS' } else { 'FAIL' }), @($results | Where-Object Pass).Count, $results.Count)
exit $(if ($pass) { 0 } else { 1 })
