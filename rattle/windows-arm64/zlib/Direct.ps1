#requires -Version 7.4
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
. "$PSScriptRoot/../Dialect.ps1"
$out = "$PSScriptRoot/../build/zlib"
$example = Resolve-Path "$PSScriptRoot/../../examples/zlib"
Initialize-Dialect $out

function Build-Library([string]$name, [string]$path, [string[]]$deps = @()) {
    Build-DialectCrate $out $name "$example/$path/src/lib.rt" $deps
}
Build-Library bytes bytes
Build-Library common common bytes
Build-Library blocks blocks bytes,common
Build-Library deflate deflate bytes,common,blocks
Build-Library inflate inflate bytes,common
Build-Library codec variants/faster common,deflate,inflate
Build-DialectCrate $out checksum "$example/../../third_party/adler2/checksum/src/lib.rt" @() -Kernel
Build-Library zip zip bytes,checksum,codec
Build-Library cli cli
Build-Library format format
foreach ($lib in 'lean_blocks','lean_matches','lean_optimal','lean_deflate','lean_inflate') {
    $deps = switch ($lib) {
        lean_matches { 'lean_blocks' }
        lean_optimal { 'lean_blocks' }
        lean_deflate { 'lean_blocks','lean_matches','lean_optimal' }
    }
    Build-Library $lib "../../third_party/lean-zip/$lib" (@('bytes','common') + @($deps | Where-Object { $_ }))
}
Build-Library lean_codec variants/lean_zip common,lean_deflate,lean_inflate
Build-Library lean_zip zip bytes,checksum,'codec=lean_codec'
foreach ($name in 'compress','decompress','round_trip','sized') {
    $source = "$example/$name/src/main.rt"
    Build-DialectCrate $out $name $source cli,zip -Program
    Build-DialectCrate $out "lean_$name" $source cli,'zip=lean_zip' -Program
}
Build-DialectCrate $out reference "$example/reference/src/main.rt" cli,format -Program
Build-DialectCrate $out driver "$example/benchmark/drivers/rattle/src/main.rt" codec,zip -Program
