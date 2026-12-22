#requires -Version 7.4
# Evaluate the A64 AnTT definitions. No instructions from the input run on the host.
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position=0)][string]$Path,
    [ValidateRange(1,100000)][int]$Fuel = 4096,
    [uint64]$Base = 4096,
    [switch]$PE,
    [ValidateSet('Success','Fail','Short')][string]$WriteMode = 'Success',
    [string]$Checker,
    [string]$Directory = "$PSScriptRoot/../build/run"
)
$ErrorActionPreference='Stop'
if (!$Checker) {
    $win = "$PSScriptRoot/../../rattle/windows-arm64"
    $Checker = "$win/tools/antt.exe"
    if (!(Test-Path -LiteralPath $Checker)) { $Checker = "$PSScriptRoot/../../antt/target/release/antt.exe" }
}
$Checker=(Resolve-Path -LiteralPath $Checker).Path
$inputPath=(Resolve-Path -LiteralPath $Path).Path
$data=[IO.File]::ReadAllBytes($inputPath)
$project=(New-Item -ItemType Directory -Force $Directory).FullName
$src=(New-Item -ItemType Directory -Force "$project/src").FullName
function Get-Mount([string]$Target) {
    [IO.Path]::GetRelativePath($project,(Resolve-Path -LiteralPath $Target).Path).Replace('\','/')
}
$mounts=@{
    std=Get-Mount "$PSScriptRoot/../../antt/lib"
    native=Get-Mount "$PSScriptRoot/../../antt/lib/native"
    arm64=Get-Mount "$PSScriptRoot/../arm64"
}
if ($PE) {
    if ($PSBoundParameters.ContainsKey('Base')) { throw 'PE mode uses the preferred image base.' }
    . "$PSScriptRoot/Image.ps1"
    $image = Read-Arm64Image $data
    $mode = @{Success=0; Fail=1; Short=2}[$WriteMode]
    $mounts.win64 = Get-Mount "$PSScriptRoot/../arm64-user"
    $source=@"
from std.List use [], ◌∷◌
from win64 use Image, Report, execute

abbrev image : Image
image = $image

pub result : Report
result = execute $Fuel image $mode
"@
} else {
    if ($WriteMode -ne 'Success') { throw 'WriteMode requires PE mode.' }
    if (!$data.Length -or $data.Length % 4 -or $Base % 4 -or
        $Base -gt [uint64]::MaxValue - $data.Length) { throw 'Expected aligned, nonempty A64 code.' }
    $words=for($i=0; $i -lt $data.Length; $i+=4) { [BitConverter]::ToUInt32($data,$i) }
    $source=@"
from std.List use [], ◌∷◌
from arm64.Program use Report, entry, execute, report

pub result : Report
result = report (execute $Fuel $Base [ $($words -join ', ') ] (entry $Base (λ _. 0)))
"@
}
$config=@{name='Example';mounts=$mounts;'native-extensions'=@('nat')} | ConvertTo-Json
[IO.File]::WriteAllText("$project/antt-project.json",$config.ReplaceLineEndings("`n"))
[IO.File]::WriteAllText("$src/Lib.antt",$source.ReplaceLineEndings("`n")+"`n")
$output=& $Checker nf --no-cache -j 1 "$src/Lib.antt" result 2>&1 | Out-String
if ($LASTEXITCODE) { throw "AnTT evaluation failed.`n$output" }
if ($output -notmatch '(?m)^\((\d+), (\d+), (\d+), (\d+), (\d+), (\d+)(?:, (\d+))?\)\s*$') {
    throw "Unexpected AnTT result.`n$output"
}
if ($Matches[1] -eq '1') { throw "Machine fault at PC $($Matches[2])" }
if ($Matches[1] -eq '2') { throw "Fuel exhausted at PC $($Matches[2])" }
if ($Matches[1] -eq '3') { throw 'Frame not restored on return.' }
$bytes=[Collections.Generic.List[byte]]::new()
if ($PE) {
    $log=[bigint]::Parse($Matches[7])
    while ($log -gt 1) {
        $bytes.Add([byte]($log % 256))
        $log=$log -shr 8
    }
    if ($log -ne 1) { throw 'Invalid output sentinel.' }
    $bytes.Reverse()
}
[pscustomobject]@{
    Stdout=[Text.Encoding]::UTF8.GetString($bytes.ToArray()); Bytes=$bytes.ToArray()
    ExitCode=[uint32]$Matches[3]; SP=[uint64]$Matches[4]
    FP=[uint64]$Matches[5]; LR=[uint64]$Matches[6]
}
