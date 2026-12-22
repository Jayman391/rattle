#requires -Version 7.4
# Run in a fresh PowerShell process. Rebuild everything from the archive alone.
[CmdletBinding()]
param([string]$Archive = "$PSScriptRoot/build/rattle-windows-arm64.zip")
$ErrorActionPreference = 'Stop'
$llvm = Split-Path -Parent (Get-Command clang.exe -CommandType Application).Source
$dest = Join-Path "$PSScriptRoot/build" "portable test $([guid]::NewGuid())"
[IO.Compression.ZipFile]::ExtractToDirectory((Resolve-Path -LiteralPath $Archive).Path, $dest)
$win = "$dest/rattle/windows-arm64"
Write-Host "Testing extracted kit in $dest"
if (Test-Path -LiteralPath "$win/build") { throw 'Archive contains build outputs.' }
$test = @'
$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $env:RATTLE_TEST_ROOT
$env:PATH = "$env:RATTLE_TEST_LLVM;$PSHOME;$env:SystemRoot\System32;$env:SystemRoot"
$env:CARGO_HOME = "$PWD/empty/cargo"
$env:RUSTUP_HOME = "$PWD/empty/rustup"
foreach ($tool in 'cargo','rustc','rustup') {
    if (Get-Command $tool -ErrorAction SilentlyContinue) { throw "Unexpected tool $tool" }
}
foreach ($name in 'antt','frontend','rt-kernel') {
    $pe = [IO.File]::ReadAllBytes("$PWD/tools/$name.exe")
    if ([BitConverter]::ToUInt16($pe, [BitConverter]::ToInt32($pe, 60) + 4) -ne 0xaa64) {
        throw "$name is not ARM64"
    }
}
./Test.ps1
./TestControl.ps1
$checker = "$PWD/tools/antt.exe"
& $checker check -j 1 --no-cache ../../arm64-model/arm64/src
if ($LASTEXITCODE) { throw 'ARM64 core failed to check.' }
& $checker check -j 1 --no-cache ../../arm64-model/arm64-mir/src
if ($LASTEXITCODE) { throw 'ARM64 MIR proofs failed to check.' }
../../arm64-model/arm64-run/Test.ps1 -Checker $checker
../../arm64-model/hardware/Test.ps1 -Checker $checker
../../arm64-model/arm64-user/Test.ps1 -Checker $checker
./zlib/LLVM.ps1 -Verify
./zlib/Test.ps1 -LLVM
'hello' | ./build/llvm/compress.exe 6 > ./build/hello.zlib
./zlib/Verify.ps1 -StreamPath ./build/hello.zlib
./zlib/TestVerification.ps1
'@
$process = [Diagnostics.ProcessStartInfo]::new("$PSHOME/pwsh.exe")
$process.Environment['RATTLE_TEST_ROOT'] = $win
$process.Environment['RATTLE_TEST_LLVM'] = $llvm
$process.ArgumentList.Add('-NoProfile')
$process.ArgumentList.Add('-NonInteractive')
$process.ArgumentList.Add('-Command')
$process.ArgumentList.Add($test)
$child = [Diagnostics.Process]::Start($process)
$child.WaitForExit()
if ($child.ExitCode) { throw "Portable build or tests failed in $dest" }
Write-Host "Portable ARM64 tests passed without Rust. Built programs remain in $win/build"
