#requires -Version 7.4
# Expose local functions to the C probe without changing the optimizer's
# view of the codec. COFF llvm-objcopy cannot globalize local symbols.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$build = "$PSScriptRoot/../build/llvm"
$target = '--target=aarch64-w64-windows-gnu'

function Get-TextBytes([string]$Path) {
    $data = [IO.File]::ReadAllBytes($Path)
    # ARM64 COFF object with .text as its first section.
    $section = 20 + [BitConverter]::ToUInt16($data, 16)
    if ([BitConverter]::ToUInt16($data, 0) -ne 0xaa64 -or
        [Text.Encoding]::ASCII.GetString($data, $section, 8).TrimEnd([char]0) -cne '.text') {
        throw "Unexpected object layout in $Path"
    }
    $size = [BitConverter]::ToUInt32($data, $section + 16)
    $start = [BitConverter]::ToUInt32($data, $section + 20)
    if (!$size -or $start + $size -gt $data.Length) { throw "Bad .text range in $Path" }
    return ,([byte[]]$data[$start..($start + $size - 1)])
}

foreach ($variant in 'faster','lean_zip') {
    $probe = "$build/${variant}_huffman"
    $define = if ($variant -eq 'lean_zip') { '-DLEAN_ZIP' } else { '-DFASTER' }
    $alias = if ($variant -eq 'lean_zip') {
        ".globl probe_fill`n.set probe_fill, rt_lean_inflate.table.Table.fill"
    } else {
        ".globl probe_find`n.set probe_find, rt_common.code.Code.find"
    }
    clang $target -mcpu=native -O3 -S "$build/$variant.ll" -o "$probe.s"
    Add-Content -LiteralPath "$probe.s" -Value "`n.globl probe_set`n.set probe_set, rt_common.code.Code.set`n$alias"
    clang $target -c "$probe.s" -o "$probe.obj"
    if (![Linq.Enumerable]::SequenceEqual[byte]((Get-TextBytes "$build/$variant.obj"), (Get-TextBytes "$probe.obj"))) {
        throw "The $variant probe differs from the original codec object."
    }
    clang $target -O2 -Wall -Wextra -Werror -DBENCHMARK $define @(
        "$PSScriptRoot/llvm/runtime.c","$PSScriptRoot/llvm/huffman_probe.c",
        "$probe.obj","$build/checksum.obj",'-o',"$probe.exe"
    )
    Write-Host "Checking $variant"
    & "$probe.exe"
}
