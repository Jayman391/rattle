#requires -Version 7.4
[CmdletBinding()]
param([string]$Checker)
$ErrorActionPreference='Stop'
$root=(New-Item -ItemType Directory -Force "$PSScriptRoot/../build/test").FullName
$path="$root/program.bin"
function Write-Words([uint32[]]$Words) {
    $data=foreach ($word in $Words) { [BitConverter]::GetBytes($word) }
    [IO.File]::WriteAllBytes($path,[byte[]]$data)
}
function Test-Failure([string]$Message,[int]$Fuel) {
    try { & "$PSScriptRoot/Run.ps1" $path -Checker $Checker -Fuel $Fuel -Directory $root }
    catch {
        if ($_.Exception.Message -like "$Message*") { return }
        throw
    }
    throw "Expected $Message"
}
# STP, BL, LDP, RET, MOV W0,#42, RET
Write-Words @(0xa9bc7bfdu, 0x94000003u, 0xa8c47bfdu, 0xd65f03c0u, 0x52800540u, 0xd65f03c0u)
$r=& "$PSScriptRoot/Run.ps1" $path -Checker $Checker -Fuel 6 -Directory $root
if ($r.ExitCode -ne 42 -or $r.SP -ne 0x100000 -or $r.FP -or $r.LR -ne 0xfffffffffffffff0ul) {
    throw 'Nested call did not restore the outer frame.'
}
Test-Failure 'Fuel exhausted' 5
Write-Words @(0x14000000u)
Test-Failure 'Fuel exhausted' 10
Write-Words @(0)
Test-Failure 'Machine fault' 1
Write-Words @(0x14000004u)
Test-Failure 'Machine fault' 2
Write-Host 'AnTT flat binary runner passed nested call, fuel, unsupported word and bad fetch tests.'
