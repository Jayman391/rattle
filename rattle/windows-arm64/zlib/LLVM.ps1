#requires -Version 7.4
# Compile the original .rt modules to LLVM IR. Supply a prebuilt host
# compiler to run the entire target build with only LLVM MinGW installed.
[CmdletBinding()]
param([string]$Compiler, [switch]$Verify, [string]$Checker)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
. "$PSScriptRoot/../Tools.ps1"
if (!$Compiler) { $Compiler = Get-PackagedTool rt-kernel }
$frontend = "$PSScriptRoot/../frontend/dialect"
if (!$Compiler) {
    cargo +stable-aarch64-pc-windows-gnullvm build --locked --bin rt-kernel --manifest-path "$frontend/Cargo.toml" --target-dir "$frontend/target"
    $Compiler = "$frontend/target/debug/rt-kernel.exe"
}
$compilerPath = (Resolve-Path -LiteralPath $Compiler).Path
$example = (Resolve-Path "$PSScriptRoot/../../examples/zlib").Path
$out = (New-Item -ItemType Directory -Force "$PSScriptRoot/../build/llvm").FullName
$flags = @('--target=aarch64-w64-windows-gnu','-O3','-mcpu=native')
& $compilerPath "$PSScriptRoot/../../third_party/adler2/checksum/src/lib.rt" "$out/checksum.ll"
clang @flags -c "$out/checksum.ll" -o "$out/checksum.obj"
foreach ($variant in 'faster','lean_zip') {
    & $compilerPath codec $example $variant "$out/$variant.ll"
    clang @flags -c "$out/$variant.ll" -o "$out/$variant.obj"
    $prefix = if ($variant -eq 'lean_zip') { 'lean_' } else { '' }
    $defines = if ($variant -eq 'lean_zip') { '-DLEAN_ZIP' } else { '-DFASTER' }
    # The kernel and codec objects contain all zlib and raw DEFLATE logic.
    clang @flags $defines -Wall -Wextra -Werror "$PSScriptRoot/llvm/runtime.c" "$out/$variant.obj" "$out/checksum.obj" '-Wl,--stack,16777216' -o "$out/$($prefix)compress.exe"
    Copy-Item -Force "$out/$($prefix)compress.exe" "$out/$($prefix)decompress.exe"
}
Write-Host "Built experimental ARM64 LLVM filters in $out"
if ($Verify) { & "$PSScriptRoot/Verify.ps1" -Directory $out -Checker $Checker }
