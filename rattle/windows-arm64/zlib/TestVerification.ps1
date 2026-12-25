#requires -Version 7.4
# Modify independent code ranges and a SIMD mask in disposable copies. Never run them.
[CmdletBinding()]
param([string]$Checker)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../Tools.ps1"
if (!$Checker) { $Checker = Get-AnTTChecker }
$PSNativeCommandUseErrorActionPreference = $false
. "$PSScriptRoot/proof/Image.ps1"
$build = "$PSScriptRoot/../build/llvm"
$scratch = [IO.Directory]::CreateTempSubdirectory('rattle-antt-').FullName
$changes = @(
    @{ Name = 'compress'; Symbol = 'rt_common.output.copy'; Delta = 0x10; Test = 'route' }
    @{ Name = 'lean_compress'; Symbol = 'rt_common.output.copy'; Delta = 0x3c; Test = 'repeat' }
    @{ Name = 'lean_decompress'; Symbol = 'rt_common.output.copy'; Delta = 0x50; Test = 'fill_call' }
    @{ Name = 'decompress'; Symbol = 'rt_common.output.copy'; Delta = 0x64; Test = 'far_setup' }
    @{ Name = 'decompress'; Symbol = 'rt_common.output.copy'; Delta = 0xdc; Test = 'far' }
    @{ Name = 'lean_decompress'; Symbol = 'rt_common.output.copy'; Delta = 0x114; Test = 'near_setup' }
    @{ Name = 'compress'; Symbol = 'rt_common.code.Code.find'; Delta = 0x28; Test = 'find' }
    @{ Name = 'decompress'; Symbol = 'rt_common.code.Code.find'; Delta = 0x168; Test = 'search' }
    @{ Name = 'lean_compress'; Symbol = 'rt_lean_inflate.symbols.step'; Delta = 0x44; Test = 'follow' }
    @{ Name = 'lean_decompress'; Symbol = 'rt_lean_inflate.symbols.step'; Delta = 0xac; Test = 'consume' }
    @{ Name = 'lean_compress'; Symbol = 'rt_lean_inflate.symbols.step'; Delta = 0x118; Test = 'end_code' }
    @{ Name = 'lean_decompress'; Symbol = 'rt_lean_inflate.symbols.step'; Delta = 0x160; Test = 'reserved' }
    @{ Name = 'lean_decompress'; Symbol = 'rt_lean_inflate.symbols.symbols'; Delta = 0x108; Test = 'search' }
    @{ Name = 'decompress'; Symbol = 'rt_common.output.copy'; Delta = 0x13c; Test = 'copy' }
    @{ Name = 'lean_decompress'; Symbol = 'rt_common.output.copy'; Delta = 0x14c; Test = 'copy' }
    @{ Name = 'decompress'; Symbol = 'rt_common.code.Code.set'; Delta = 0xc4; Test = 'set' }
    @{ Name = 'lean_decompress'; Symbol = 'rt_common.code.Code.set'; Delta = 0x254; Test = 'set' }
    @{ Name = 'compress'; Symbol = 'rt_common.code.Code.set'; Delta = 0x2cc; Test = 'rank' }
    @{ Name = 'lean_compress'; Symbol = 'rt_common.code.Code.set'; Delta = 0x2fc; Test = 'reverse' }
    @{ Name = 'decompress'; Data = 'rt_common.tables.FIXED_LENGTHS'; Test = 'fixed_lengths' }
    @{ Name = 'lean_compress'; Data = 'rt_common.tables.REVERSED'; Test = 'reversed' }
    @{ Name = 'lean_decompress'; Data = 'rt_lean_inflate.header.ORDER'; Test = 'length_code_order' }
    @{ Name = 'compress'; Data = 'rt_common.tables.DISTANCE_BASES'; Test = 'distance_bases' }
    @{ Name = 'compress'; Symbol = 'rt_blocks.block.write_stored'; Delta = 0x23c; Test = 'len' }
    @{ Name = 'lean_compress'; Symbol = 'rt_lean_blocks.block.write_stored'; Delta = 0x2c8; Test = 'nlen' }
    @{ Name = 'decompress'; Symbol = 'rt_codec.inflate'; Delta = 0x1f8; Test = 'stored' }
    @{ Name = 'lean_decompress'; Symbol = 'rt_codec.inflate'; Delta = 0x130; Test = 'stored' }
    @{ Name = 'compress'; Symbol = 'faster_bound'; Delta = 24; Test = 'bound' }
    @{ Name = 'decompress'; Symbol = 'kernel_adler32'; Delta = 0x74; Test = 'divisor' }
    @{ Name = 'lean_compress'; Symbol = 'kernel_adler32'; Delta = 0xd4; Test = 'update' }
    @{ Name = 'lean_decompress'; Symbol = 'kernel_adler32'; Delta = 0x490; Test = 'pack' }
    @{ Name = 'compress'; Symbol = 'kernel_adler32'; Delta = 0x220; Test = 'vectors' }
    @{ Name = 'decompress'; Symbol = 'kernel_adler32'; Delta = 0x308; Test = 'vectors' }
    @{ Name = 'lean_compress'; Symbol = 'kernel_adler32'; Delta = 0x354; Test = 'scalar' }
    @{ Name = 'lean_decompress'; Symbol = 'kernel_adler32'; Delta = 0x450; Test = 'four' }
    @{ Name = 'compress'; Symbol = 'kernel_adler32'; Delta = 0x424; Test = 'singles' }
    @{ Name = 'lean_compress'; Test = 'constants' }
    @{ Name = 'lean_decompress'; Symbol = 'kernel_adler32'; Delta = 0x114; Test = 'addresses' }
    @{ Name = 'compress'; Symbol = 'kernel_adler32'; Delta = 0x04; Test = 'entry' }
    @{ Name = 'decompress'; Symbol = 'kernel_adler32'; Delta = 0x40; Test = 'tables' }
    @{ Name = 'lean_compress'; Symbol = 'kernel_adler32'; Delta = 0x19c; Test = 'guards' }
    @{ Name = 'lean_decompress'; Symbol = 'kernel_adler32'; Delta = 0x1c0; Test = 'paths' }
    @{ Name = 'compress'; Symbol = 'kernel_adler32'; Delta = 0x418; Test = 'tail' }
    @{ Name = 'decompress'; Symbol = 'kernel_adler32'; Delta = 0x440; Test = 'group' }
    @{ Name = 'lean_compress'; Symbol = 'kernel_adler32'; Delta = 0x4ac; Test = 'exit' }
    @{ Name = 'lean_decompress'; Symbol = 'kernel_adler32'; Delta = 0x4cc; Test = 'trap' }
)
try {
    foreach ($group in ($changes | Group-Object Name)) {
        $file = $group.Name + '.exe'
        $image = Read-FilterImage "$build/$file"
        foreach ($change in $group.Group) {
            $offset = if ($change.Data) {
                Get-DataOffset $image $change.Data 1
            } elseif ($change.Test -eq 'constants') {
                Get-VectorOffset $image 0x5c 0x60 4
            } else {
                Get-CodeOffset $image $change.Symbol $change.Delta 1
            }
            $image.Bytes[$offset] = $image.Bytes[$offset] -bxor 1
        }
        [IO.File]::WriteAllBytes("$scratch/$file", $image.Bytes)
    }
    $log = & pwsh -NoProfile -File "$PSScriptRoot/Verify.ps1" -Checker $Checker -Directory $scratch 2>&1 | Out-String
    if (!$LASTEXITCODE) { throw 'AnTT accepted changed ARM64 instructions.' }
    foreach ($change in $changes) {
        $id = $change.Name + '_' + $change.Test
        if (!$log.Contains(('TypeMismatch: in `{0}`' -f $id))) {
            throw "Expected a rejection of $id. Checker output follows.`n$log"
        }
    }
    Write-Host "AnTT rejected all $($changes.Count) changed code and data ranges."
} finally {
    foreach ($change in $changes) {
        $copy = Join-Path $scratch ($change.Name + '.exe')
        if (Test-Path -LiteralPath $copy) { Remove-Item -LiteralPath $copy }
    }
    [IO.Directory]::Delete($scratch)
}
# Link the exact checksum object into a guard-page and ABI test. Check
# that copy against the same AnTT layout before running it.
$PSNativeCommandUseErrorActionPreference = $true
clang --target=aarch64-w64-windows-gnu -O2 -Wall -Wextra -Werror `
    "$PSScriptRoot/llvm/adler_probe.c" "$PSScriptRoot/llvm/checked_call.s" `
    "$build/checksum.obj" -o "$build/adler_probe.exe"
& "$PSScriptRoot/Verify.ps1" -Checker $Checker -Samples -IncludeProbe
& "$build/adler_probe.exe"
& "$PSScriptRoot/TestHuffman.ps1"

# Check the actual zlib trailer using a byte-at-a-time oracle, including
# every scalar-column and tail length following the first SIMD iteration.
. "$PSScriptRoot/Filter.ps1"
$lengths = @(0,1,3,4,7,8,9,55,56,63) + (64..127) + (4088..4104) + @(8191,8192,8193)
$count = 0
foreach ($n in $lengths) {
    $data = [byte[]]::new($n)
    $a = 1
    $b = 0
    for ($i = 0; $i -lt $n; $i++) {
        $data[$i] = if ($n -eq 4096) { 255 } else { ($i * 193 + ($i -shr 3) * 13 + 29) % 256 }
        $a = ($a + $data[$i]) % 65521
        $b = ($b + $a) % 65521
    }
    foreach ($encoder in 'compress','lean_compress') {
        $stream = Invoke-Filter $encoder $data '0'
        if ($stream.Length -lt 6 -or $stream[-4] * 256 + $stream[-3] -ne $b -or
            $stream[-2] * 256 + $stream[-1] -ne $a) {
            throw "$encoder failed the Adler-32 check for $n bytes."
        }
        $count++
    }
}
Write-Host "Matched $count native Adler-32 trailers against the byte-at-a-time oracle."
