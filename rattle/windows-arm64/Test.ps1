#Requires -Version 7.2
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/Tools.ps1"
$checker = Get-AnTTChecker
& $checker check -j 1 --no-cache "$PSScriptRoot/model/src"
if ($LASTEXITCODE) { throw 'Model failed to check.' }
& "$PSScriptRoot/Build.ps1" -Run
$tests = Join-Path $PSScriptRoot 'build/tests'
[void][IO.Directory]::CreateDirectory($tests)
function Test-Expression([string] $Name, [string] $Body, [int] $Expected) {
    $source = "$tests/$Name.rt"
    "fn main() -> u8 { $Body }" | Set-Content -LiteralPath $source -Encoding utf8NoBOM
    & "$PSScriptRoot/Build.ps1" -Source $source
    & "$PSScriptRoot/build/$Name/$Name.exe"
    if ($LASTEXITCODE -ne $Expected) { throw "$Name returned $LASTEXITCODE instead of $Expected." }
}
Test-Expression constant '255' 255
Test-Expression precedence 'let x: u8 = 5; 101 - x * 9 - 6' 50
Test-Expression depth '1 + (2 * (3 + (4 * 5)))' 47
Test-Expression zero '42 - 42' 0
Test-Expression limit ('1' + ' + 1' * 48) 49
foreach ($body in '1 - 2', '255 + 1', '16 * 16', '1 + (2 + (3 + (4 + (5 + 6))))', 'x', '1; 2') {
    "fn main() -> u8 { $body }" | Set-Content -LiteralPath "$tests/invalid.rt" -Encoding utf8NoBOM
    try { & "$PSScriptRoot/Build.ps1" -Source "$tests/invalid.rt" }
    catch {
        if ($_.Exception.Message -match '^(u8 arithmetic|Expression exceeds|Expected )') { continue }
        throw
    }
    throw "Invalid source accepted: $body"
}
# The checker must reject a deliberately wrong statement about a real program.
$original = Get-Content -LiteralPath "$PSScriptRoot/build/answer/src/Lib.antt" -Raw
$reject = "$PSScriptRoot/build/reject"
[void][IO.Directory]::CreateDirectory("$reject/src")
Copy-Item -LiteralPath "$PSScriptRoot/build/answer/antt-project.json" -Destination $reject
foreach ($bad in @(
    $original.Replace('≡ returned (eval source)', '≡ returned 43')
    $original.Replace('≡ some (byte (eval source))', '≡ some (byte 43)')
    ($original -creplace 'emitted_bytes : machine_code ≡ [0-9]+', 'emitted_bytes : machine_code ≡ 0')
)) {
    if ($original -ceq $bad) { throw 'Negative proof test did not change the statement.' }
    [IO.File]::WriteAllText("$reject/src/Lib.antt", $bad)
    $log = & $checker check -j 1 --no-cache "$reject/src/Lib.antt" 2>&1
    if ($LASTEXITCODE -ne 1 -or "$log" -notmatch 'TypeMismatch') { throw "Negative proof test failed. $log" }
}
Write-Host 'Model, native programs, rejected inputs and negative proofs passed.'
