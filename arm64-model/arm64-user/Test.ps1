#requires -Version 7.4
# Run after rattle/windows-arm64/Test.ps1 and TestControl.ps1.
[CmdletBinding()]
param([string]$Checker)
$ErrorActionPreference='Stop'
$runner="$PSScriptRoot/../arm64-run/Run.ps1"
$build="$PSScriptRoot/../../rattle/windows-arm64/build"
$cases=@{
    answer=42; constant=255; precedence=50; depth=47; zero=0; limit=49
    count=42; recursion=18; output=3; early=60
}
foreach ($name in $cases.Keys) {
    $file="$build/$name/$name.exe"
    $observed=& $runner $file -PE -Checker $Checker
    $expected=[byte[]]@()
    if ($name -in 'count','output') { $expected=[IO.File]::ReadAllBytes("$build/$name/expected.txt") }
    if ($observed.ExitCode -ne $cases[$name] -or
        ![Linq.Enumerable]::SequenceEqual[byte]($expected,$observed.Bytes)) {
        throw "$name PE model disagrees with the native test."
    }
    Write-Host "$name returned $($observed.ExitCode) and wrote $($observed.Bytes.Length) bytes."
}
$file="$build/count/count.exe"
foreach ($mode in 'Fail','Short') {
    $r=& $runner $file -PE -Checker $Checker -WriteMode $mode
    $expected=if ($mode -eq 'Fail') { '' } else { 'Hello from ARM64 Windows!' }
    if ($r.ExitCode -ne 256 -or $r.Stdout -cne $expected) { throw "Incorrect $mode write path." }
}
# Exercise the trusted extractor on copies held in memory only.
. "$PSScriptRoot/../arm64-run/Image.ps1"
function Test-Rejection([byte[]]$Image,[string]$Reason) {
    try { Read-Arm64Image $Image | Out-Null }
    catch {
        if ($_.Exception.Message -like "$Reason*") { return }
        throw
    }
    throw "Accepted malformed image. Expected $Reason"
}
$image=[IO.File]::ReadAllBytes($file)
$pe=[BitConverter]::ToUInt32($image,60)
$bad=$image.Clone()
$bad[$pe+4]=0
Test-Rejection $bad 'Expected an ARM64'
$bad=$image.Clone()
$bad[$pe+40]=1
Test-Rejection $bad 'Expected entry'
$at=[Text.Encoding]::ASCII.GetString($image).IndexOf("WriteFile`0",[StringComparison]::Ordinal)
if ($at -lt 0) { throw 'Missing WriteFile import.' }
$image[$at]=0x41
Test-Rejection $image 'Unsupported or repeated import'
Write-Host 'Windows PE, output, failure and malformed image tests passed.'
