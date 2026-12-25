#Requires -Version 7.2
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/Tools.ps1"
$checker = Get-AnTTChecker
& $checker check -j 1 --no-cache "$PSScriptRoot/control/src"
if ($LASTEXITCODE) { throw 'Control-flow model failed.' }
$tests = Join-Path $PSScriptRoot 'build/tests'
[void][IO.Directory]::CreateDirectory($tests)

function Test-NativeCase([string] $File, [int] $Status, [string] $Stdout) {
    $name = [IO.Path]::GetFileNameWithoutExtension($File)
    & "$PSScriptRoot/Build.ps1" -Source $File -Run
    $dir = "$PSScriptRoot/build/$name"
    $observed = Get-Content -Raw -LiteralPath "$dir/program.json" | ConvertFrom-Json
    if ($observed.exit -ne $Status -or [IO.File]::ReadAllText("$dir/expected.txt") -cne $Stdout) {
        throw "$name disagrees with the test case."
    }
}
Test-NativeCase "$PSScriptRoot/examples/count.rt" 42 "Hello from ARM64 Windows!`n"
$imports = & llvm-readobj --coff-imports "$PSScriptRoot/build/count/count.exe"
foreach ($api in 'GetStdHandle','WriteFile','ExitProcess') {
    if ("$imports" -notmatch "Symbol: $api ") { throw "Missing $api import." }
}

@'
fn main() -> u8 { combine(fact(4), fact(3)) }
fn combine(x: u8, y: u8) -> u8 { x - y }
fn fact(n: u8) -> u8 {
    if n <= 1 { return 1; }
    n * fact(n - 1)
}
'@ | Set-Content -LiteralPath "$tests/recursion.rt" -Encoding utf8NoBOM
Test-NativeCase "$tests/recursion.rt" 18 ''

@'
fn main() -> u8 {
    let mut x: u8 = 0;
    while x != 3 {
        if x > 0 { print!("+"); } else { print!("A"); }
        x += 1;
    }
    while x < 3 { x += 1; }
    if x >= 3 { println!("é"); }
    if x == 2 { 99 } else { x }
}
'@ | Set-Content -LiteralPath "$tests/output.rt" -Encoding utf8NoBOM
Test-NativeCase "$tests/output.rt" 3 "A++é`n"

@'
fn main() -> u8 {
    let mut n: u8 = 5;
    let mut v: u8 = 1;
    while n > 0 {
        let factor: u8 = n;
        v *= factor;
        n -= 1;
        if n == 2 { return v; }
    }
    0
}
'@ | Set-Content -LiteralPath "$tests/early.rt" -Encoding utf8NoBOM
Test-NativeCase "$tests/early.rt" 60 ''

# Invalid inputs must fail before assembly, including calls in dead branches.
$frontend = Get-PackagedTool frontend
if (!$frontend) { $frontend = "$PSScriptRoot/build/frontend.exe" }
$invalid = @{
    'fn main() -> u8 { let x: u8 = 1; x += 2; x }' = 'immutable binding'
    'fn main() -> u8 { if 1 == 2 { return missing(); } 0 }' = 'unknown function'
    'fn f(x: u8) -> u8 { x } fn main() -> u8 { f() }' = 'wrong arity'
    'fn main() -> u8 { while 0 < 1 { } 0 }' = 'evaluation limit'
    'fn main() -> u8 { if 1 == 0 { return 0; } }' = 'fall through'
    'fn main() -> u8 { main() }' = 'call depth'
    'fn main() -> u8 { println!("{}"); 0 }' = 'format placeholders'
    'fn main() -> u8 { let mut n: u8 = 255; n += 1; n }' = 'out of range'
}
foreach ($case in $invalid.GetEnumerator()) {
    $case.Key | Set-Content -LiteralPath "$tests/bad.rt" -Encoding utf8NoBOM
    $errorText = & $frontend "$tests/bad.rt" $tests 2>&1
    if ($LASTEXITCODE -ne 1 -or "$errorText" -notmatch $case.Value) {
        throw "Unexpected result for $($case.Key) -- $errorText"
    }
}

# Check that a changed output sequence and a changed program word are rejected.
$reject = "$PSScriptRoot/build/control-reject"
[void][IO.Directory]::CreateDirectory("$reject/src")
Copy-Item -LiteralPath "$PSScriptRoot/build/count/antt-project.json" -Destination $reject
$original = [IO.File]::ReadAllText("$PSScriptRoot/build/count/src/Lib.antt")
foreach ($bad in @(
    $original.Replace('≡ done 42 1', '≡ done 42 2')
    $original.Replace('emitted_bytes : part0 ≡', 'emitted_bytes : part0 + 1 ≡')
)) {
    if ($bad -ceq $original) { throw 'Negative proof test did not modify the statement.' }
    [IO.File]::WriteAllText("$reject/src/Lib.antt", $bad)
    $log = & $checker check -j 1 --no-cache "$reject/src/Lib.antt" 2>&1
    if ($LASTEXITCODE -ne 1 -or "$log" -notmatch 'TypeMismatch') { throw "Expected proof rejection. $log" }
}
Write-Host 'Control flow, native stdout, imports and rejection tests passed.'
