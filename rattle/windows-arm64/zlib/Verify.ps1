#requires -Version 7.4
[CmdletBinding()]
param(
    [string]$Checker,
    [switch]$Samples,
    [string]$StreamPath,
    [switch]$IncludeProbe,
    [string]$Directory = "$PSScriptRoot/../build/llvm"
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../Tools.ps1"
if (!$Checker) { $Checker = Get-AnTTChecker }
$PSNativeCommandUseErrorActionPreference = $true
$Checker = (Resolve-Path -LiteralPath $Checker).Path
$Directory = (Resolve-Path -LiteralPath $Directory).Path
$project = (New-Item -ItemType Directory -Force "$PSScriptRoot/../build/llvm-proof").FullName

# Older builds generated local copies before these modules moved into arm64.
foreach ($old in 'Decode.antt','Machine.antt') {
    $generated = Join-Path $project "src/$old"
    if (Test-Path -LiteralPath $generated -PathType Leaf) { Remove-Item -LiteralPath $generated }
}

function Write-Source([string]$Path, [string]$Source) {
    [IO.File]::WriteAllText("$project/$Path", $Source.Replace("`r`n", "`n") + "`n")
}

# Reuse the example's actual AnTT modules. The normal Rattle build supplies
# format.types. Here the only definitions it needs are five literal arrays.
$format = "$PSScriptRoot/../../examples/zlib/format"
New-Item -ItemType Directory -Force "$project/src/format/specs" | Out-Null
Copy-Item "$format/specs/*.antt" "$project/src/format/specs/" -Force
Write-Source 'antt-project.json' @'
{
  "name": "Rattle",
  "mounts": {
    "std": "../../../../antt/lib",
    "native": "../../../../antt/lib/native",
    "arm64": "../../../../arm64-model/arm64",
    "zlibarm": "../../zlib/proof"
  },
  "native-extensions": ["nat"]
}
'@
$proofs = 'Address','Rows','Simd','Scalar','Bridge','Dispatch','Kernel','Frame','Layout','Audit',
    'Stored','Refine','Spills','Packed','Vector','Lanes','Flow','Gates','Columns','Residual','Suffix','Native',
    'Matches','Far','Copy','Codes','Find','Canonical','Construction','Tables','SetCode','SetLoops','Totals','Lean','Continuous'
$modules = @('format','checksum','lemmas','Sums') + $proofs + @('Evidence','Samples')
Write-Source 'src/Lib.antt' (($modules | ForEach-Object { "pub mod $_" }) -join "`n")
Write-Source 'src/format/Lib.antt' "pub mod types`npub mod specs"
$types = "from Prim.Native.Nat use ℕ`nfrom std.List use List, [], ◌∷◌`n"
$source = Get-Content -Raw -LiteralPath "$format/src/tables.rt"
$pattern = 'pub static ([A-Z_]+): \[usize; (\d+)\] = \[([\d,\s]+)\];'
$tables = [regex]::Matches($source, $pattern)
if ($tables.Count -ne 5) { throw 'Unexpected DEFLATE tables in tables.rt' }
foreach ($table in $tables) {
    $name = 'tables-' + $table.Groups[1].Value
    $values = $table.Groups[3].Value.Trim().TrimEnd(',') -split ',\s*'
    if ($values.Count -ne [int]$table.Groups[2].Value) { throw "Wrong length for $name" }
    $types += "`nabbrev pub $name : List ℕ`n$name = [ $($values -join ', ') ]`n"
}
Write-Source 'src/format/types.antt' $types

# The checksum's original Sums module proves the eight-row identity.
$checksum = "$PSScriptRoot/../../third_party/adler2/checksum"
New-Item -ItemType Directory -Force "$project/src/checksum/specs","$project/src/lemmas/specs" | Out-Null
Copy-Item "$checksum/specs/*.antt" "$project/src/checksum/specs/" -Force
Copy-Item "$checksum/proofs/Sums.antt" "$project/src/Sums.antt" -Force
Write-Source 'src/checksum/Lib.antt' 'pub mod specs'
Write-Source 'src/lemmas/Lib.antt' 'pub mod specs'
# Use the original canonical-code lemmas, including their bit ordering and
# symbol predicate. The whole lemmas crate also imports the Linux backend.
$lemmas = "$PSScriptRoot/../../examples/zlib/lemmas/specs"
$deps = 'Base','Chained','Words','BitLaws','HuffmanLaws','LittleEndian','Num','Turn','Counts','Look','Limits'
Write-Source 'src/lemmas/specs/Lib.antt' (($deps | ForEach-Object { "pub mod $_" }) -join "`n")
foreach ($module in $deps) {
    Copy-Item "$lemmas/$module.antt" "$project/src/lemmas/specs/" -Force
}
foreach ($module in 'Base','Chained') {
    New-Item -ItemType Directory -Force "$project/src/lemmas/specs/$module" | Out-Null
    Copy-Item "$lemmas/$module/*.antt" "$project/src/lemmas/specs/$module/" -Force
}
foreach ($module in $proofs) {
    Copy-Item "$PSScriptRoot/proof/$module.antt" "$project/src/" -Force
}

. "$PSScriptRoot/proof/Image.ps1"
$evidence = @'
from Prim.Native.Nat use ℕ, ◌+◌, ◌-◌, ◌/◌, ◌%◌
use Rattle.Copy as Copy
use Rattle.Far as Far
from Rattle.Layout use image
from Rattle.Refine use agrees
from Rattle.Gates use Boot
from Rattle.format.specs.Adler32 use adler32
use Rattle.Stored as Stored
use Rattle.Matches as Matches
use Rattle.Codes as Codes
use Rattle.Find as Find
use Rattle.SetCode as SetCode
use Rattle.Lean as Lean
from Rattle.Continuous use Check
from Rattle.format.specs.Bits use msb, from_lsb
from Rattle.format.specs.Deflate use fixed_lengths, fixed_distances
from Rattle.format.specs.Tables use length_bases, length_extras, distance_bases, distance_extras, length_code_order
from arm64.Decode use instructions, known
from Rattle.Audit use body_safe
from std.Bool use false, true
from Rattle.Simd use constants
from native.List use drop, length, take
from std.List use List, [], ◌∷◌
from std.Path use refl, ◌≡◌
from zlibarm use bound_words
'@

# Split a single expected image at consecutive offsets for diagnostic
# locality. Each slice ends exactly where the next one starts.
$regions = [ordered]@{
    entry = 0; tables = 0x30; divisor = 0x74; update = 0x80
    addresses = 0xd8; guards = 0x11c; paths = 0x1a0; init = 0x1f0
    vectors = 0x220; reduce = 0x31c; scalar_setup = 0x348; scalar = 0x354
    tail = 0x3e4; singles = 0x424; group = 0x43c; four = 0x450
    pack = 0x490; exit = 0x49c; trap = 0x4cc
}
$end = 0x4d0
$offsets = @($regions.Values) + $end
$images = @('compress','decompress','lean_compress','lean_decompress')
if ($IncludeProbe) { $images += 'adler_probe' }
$layouts = @{}
foreach ($name in $images) {
    $pe = Read-FilterImage "$Directory/$name.exe"
    if ($name -ne 'adler_probe') {
        $bound = if ($name.StartsWith('lean_')) { 'lean_zip_bound' } else { 'faster_bound' }
        $leaf = Get-CodeWords $pe $bound 0 8
        $evidence += "`n`npub ${name}_bound : bound_words ≡ [ $leaf ]`n${name}_bound = refl`n"
        $lean = $name.StartsWith('lean_')
        $writer = if ($lean) { 'rt_lean_blocks.block.write_stored' } else { 'rt_blocks.block.write_stored' }
        $variant = if ($lean) { 'lean' } else { 'faster' }
        $check = if ($lean) { 0x118 } else { 0x1e4 }
        $header = Get-CodeWords $pe 'rt_codec.inflate' $check 7
        $len = Get-CodeWords $pe $writer 0x230 5
        $nlen = Get-CodeWords $pe $writer 0x2c8 7
        $copySymbol = 'rt_common.output.copy'
        $route = Get-CodeWords $pe $copySymbol 8 5
        $repeat = Get-CodeWords $pe $copySymbol 0x1c 13
        $callAt = Get-CodeOffset $pe $copySymbol 0x50 1
        $target = Get-CodeOffset $pe 'memset' 0 1
        $call = Get-CodeWords $pe $copySymbol 0x50 1
        $farSetup = Get-CodeWords $pe $copySymbol 0x64 3
        $far = Get-CodeWords $pe $copySymbol 0x70 33
        $nearSetup = Get-CodeWords $pe $copySymbol 0x104 8
        $copy = Get-CodeWords $pe $copySymbol 0x124 12
        $rank = Get-CodeWords $pe 'rt_common.code.Code.set' 0x2bc 8
        $reverse = Get-CodeWords $pe 'rt_common.code.Code.set' 0x2dc 9
        $mode = if ($lean) { 'true' } else { 'false' }
        $set = Get-CodeWords $pe 'rt_common.code.Code.set' 0 201
        $setOffset = Get-CodeOffset $pe 'rt_common.code.Code.set' 0 201
        $setPC = [long]$pe.Start + ($setOffset - $pe.Offset)
        $moveAt = Get-CodeOffset $pe 'memmove' 0 1
        $movePC = [long]$pe.Start + ($moveAt - $pe.Offset)
        $fillPC = [long]$pe.Start + ($target - $pe.Offset)
        $tableOffset = Get-DataOffset $pe 'rt_common.tables.REVERSED' 256
        $tableVA = [long]$pe.DataStart + ($tableOffset - $pe.DataOffset)
        $evidence += @"

pub ${name}_set : SetCode.body $mode ≡ [ $set ]
${name}_set = refl

pub ${name}_layout : (SetCode.base $mode ≡ $setPC) × (SetCode.rom $mode ≡ $tableVA) ×
    (SetCode.move_target $mode ≡ $movePC) × (SetCode.fill_target $mode ≡ $fillPC)
${name}_layout = (refl, refl, refl, refl)

"@
        if (!$lean) {
            $find = Get-CodeWords $pe 'rt_common.code.Code.find' 0 100
            $findOffset = Get-CodeOffset $pe 'rt_common.code.Code.find' 0 100
            $findPC = [long]$pe.Start + ($findOffset - $pe.Offset)
            $evidence += @"

pub ${name}_find_pc : Find.origin ≡ $findPC
${name}_find_pc = refl

pub ${name}_find_table : Find.lookup ≡ $tableVA
${name}_find_table = refl

pub ${name}_find : Find.body ≡ [ $find ]
${name}_find = refl

"@
        }
        if ($lean) {
            $step = 'rt_lean_inflate.symbols.step'
            foreach ($part in @(
                @('follow', 0x20, 17), @('consume', 0xa4, 5),
                @('end_code', 0x118, 2), @('reserved', 0x158, 3)
            )) {
                $key, $delta, $count = $part
                $linked = Get-CodeWords $pe $step $delta $count
                $evidence += @"

pub ${name}_${key} : Lean.$key ≡ [ $linked ]
${name}_${key} = refl

"@
            }
        }
        $search = if ($lean) {
            Get-CodeWords $pe 'rt_lean_inflate.symbols.symbols' 0xf8 5
        } else {
            Get-CodeWords $pe 'rt_common.code.Code.find' 0x15c 10
        }
        $method = if ($lean) { 'lean' } else { 'find' }
        $lookup = Get-DataTable $pe 'rt_common.tables.REVERSED' 256 1
        $evidence += @"

pub ${name}_route : Copy.route ≡ [ $route ]
${name}_route = refl

pub ${name}_repeat : Copy.repeat_setup ≡ [ $repeat ]
${name}_repeat = refl

pub ${name}_fill_call : $call ≡ 0x94000000 + (($target + 268435456 - $callAt) / 4) % 67108864
${name}_fill_call = refl

pub ${name}_far_setup : Copy.far_setup ≡ [ $farSetup ]
${name}_far_setup = refl

pub ${name}_far : Far.region ≡ [ $far ]
${name}_far = refl

pub ${name}_near_setup : Copy.near_setup ≡ [ $nearSetup ]
${name}_near_setup = refl

pub ${name}_copy : Matches.region ≡ [ $copy ]
${name}_copy = refl

pub ${name}_search : Codes.$method ≡ [ $search ]
${name}_search = refl

pub ${name}_rank : Codes.rank ≡ [ $rank ]
${name}_rank = refl

pub ${name}_reverse : Codes.reverse ≡ [ $reverse ]
${name}_reverse = refl

pub ${name}_reversed : Codes.table 0 256 ≡ [ $lookup ]
unfolding msb from_lsb
${name}_reversed = refl

pub ${name}_stored : Stored.$variant ≡ [ $header ]
${name}_stored = refl

pub ${name}_len : Stored.len_write ≡ [ $len ]
${name}_len = refl

pub ${name}_nlen : Stored.nlen_write ≡ [ $nlen ]
${name}_nlen = refl

"@
        $inflate = if ($lean) { 'rt_lean_inflate' } else { 'rt_inflate' }
        $lengths = if ($lean) { 'rt_common' } else { 'rt_inflate' }
        foreach ($spec in @(
            @('fixed_lengths', 'rt_common.tables.FIXED_LENGTHS', 288, 1),
            @('fixed_distances', 'rt_common.tables.FIXED_DISTANCES', 32, 1),
            @('length_bases', "$lengths.tables.LENGTH_BASES", 29, 2),
            @('length_extras', "$lengths.tables.LENGTH_EXTRAS", 29, 1),
            @('distance_bases', 'rt_common.tables.DISTANCE_BASES', 30, 2),
            @('distance_extras', 'rt_common.tables.DISTANCE_EXTRAS', 30, 1),
            @('length_code_order', "$inflate.header.ORDER", 19, 1)
        )) {
            $key, $symbol, $count, $width = $spec
            $values = Get-DataTable $pe $symbol $count $width
            $open = if ($key.StartsWith('fixed_')) { "$key native.List.replicate" } else { $key }
            $evidence += @"

pub ${name}_${key} : $key ≡ [ $values ]
unfolding $open
${name}_${key} = refl

"@
        }
    }
    $start = Get-CodeOffset $pe kernel_adler32 0 ($end / 4)
    $pc = [long]$pe.Start + ($start - $pe.Offset)
    $table = Get-VectorTable $pe
    $actual = Get-CodeWords $pe kernel_adler32 0 ($end / 4)
    $evidence += @"

pub ${name}_constants : constants ≡ [ $($table.Words) ]
${name}_constants = refl

abbrev ${name}_code : List ℕ
${name}_code = image $pc $($table.Addresses)

abbrev ${name}_linked : List ℕ
${name}_linked = [ $actual ]

pub ${name}_size : length ${name}_code ≡ $($end / 4)
${name}_size = refl

pub ${name}_exact : ${name}_code ≡ ${name}_linked
${name}_exact = refl

pub ${name}_boot : Boot $pc $($table.Base) ${name}_linked
${name}_boot r v m = (refl, refl, refl)

pub ${name}_decoded : known (instructions ${name}_linked) ≡ true
${name}_decoded = refl

pub ${name}_effects : body_safe ${name}_linked ≡ true
${name}_effects = refl

"@
    # Each certificate quantifies over the input memory. Reuse proofs for
    # identical layouts via definitional equality, including code and PC.
    $layout = "$pc/$($table.Base)/$($table.Addresses)"
    if ($name -ne 'adler_probe') {
        foreach ($n in (0..128) + @(255,256,512,1024,2048)) {
            $proof = if ($layouts.ContainsKey($layout)) {
                "$($layouts[$layout])_all_$n"
            } else {
                'λ _. (refl, refl, refl, refl, refl, refl)'
            }
            $evidence += @"

pub ${name}_all_$n : Check $pc $($table.Base) ${name}_code $n
${name}_all_$n = $proof

"@
        }
        $layouts[$layout] = $name
    }
    foreach ($n in 0,1,7,8,63,64,71,127,128,4095,4096,4097) {
        $evidence += @"

pub ${name}_replay_$n : agrees $pc $($table.Base) ${name}_linked $n ≡ true
unfolding adler32
${name}_replay_$n = refl

"@
    }
    $i = 0
    foreach ($region in $regions.Keys) {
        $at = $offsets[$i]
        $words = ($offsets[++$i] - $at) / 4
        $id = $name + '_' + $region
        $evidence += @"

pub $id : take $words (drop $($at / 4) ${name}_code) ≡ take $words (drop $($at / 4) ${name}_linked)
$id = refl

"@
    }
}
Write-Source 'src/Evidence.antt' $evidence

# Only execute binaries when explicitly requested. AnTT compares the captured
# streams to the original format decoder independently of the native codec.
$cases = ''
if ($Samples -or $StreamPath) {
    . "$PSScriptRoot/Filter.ps1"
    $build = $Directory
    $cases = [IO.File]::ReadAllText("$PSScriptRoot/proof/Samples.antt")
}
if ($Samples) {
    # Independent RFC 1951 fixtures. The fixed blocks use length 10
    # at distance 2, and the maximum length 258 at distance 1.
    # The dynamic tree has only A, end-of-block and length 3. Code 18
    # skips 65, 138 and 52 zero lengths. Distance 1 uses a lone code.
    $fixtures = @(
        # Complete dynamic tree with A and EOB at 15 bits. Both share
        # an 11-bit root and require the secondary lookup in lean.
        @{ Tag = 'subtable'; Stream = [byte[]]@(120,1,5,224,1,130,36,73,146,36,73,2,18,139,154,71,86,207,62,234,254,255,169,131,255,223,255,31,0,66,0,66); Plain = [byte[]]@(65) }
        # The fixed block's first match refers back into a stored block.
        @{ Tag = 'cross_block'; Stream = [byte[]]@(120,1,0,2,0,253,255,65,66,67,64,0,19,254,3,19); Plain = [byte[]](@(65,66) * 6) }
        @{ Tag = 'overlap'; Stream = [byte[]]@(120,1,115,116,66,64,0,19,254,3,19); Plain = [byte[]](@(65,66,65,66,65,66,65,66,65,66,65,66)) }
        @{ Tag = 'empty_distance'; Stream = [byte[]]@(120,1,3,2,0,0,0,0,1) }
        @{ Tag = 'too_far'; Stream = [byte[]]@(120,1,115,4,66,0,0,66,0,66) }
        @{ Tag = 'reserved_length'; Stream = [byte[]]@(120,1,27,3,0,0,0,0,1) }
        @{ Tag = 'reserved_distance'; Stream = [byte[]]@(120,1,115,4,62,0,0,66,0,66) }
        @{ Tag = 'long_repeat'; Stream = [byte[]]@(120,1,115,28,5,0,103,248,65,196); Plain = [byte[]](@(65) * 259) }
        # A 258-byte copy at distance 33 needs five 64-byte iterations.
        @{ Tag = 'far'; Stream = [byte[]]@(120,1,115,116,114,118,113,117,115,247,240,244,242,246,241,245,243,15,8,12,10,14,9,13,11,143,136,140,138,142,137,141,139,79,72,28,85,0,0,30,177,91,195); Plain = [byte[]]((@(65..97) * 9)[0..290]) }
        @{ Tag = 'dynamic'; Stream = [byte[]]@(120,1,13,192,129,0,0,0,0,128,32,182,252,165,62,11,2,142,1,5); Plain = [byte[]](@(65,65,65,65)) }
        @{ Tag = 'oversubscribed'; Stream = [byte[]]@(120,1,13,192,129,0,0,0,0,64,16,182,252,165,62,11,2,142,1,5) }
    )
    foreach ($fixture in $fixtures) {
        $id = 'fixture_' + $fixture.Tag
        $expected = if ($fixture.Plain) { 0 } else { 2 }
        foreach ($decoder in 'decompress','lean_decompress') {
            $bytes = Invoke-Filter $decoder $fixture.Stream '' $expected
            if ($expected -eq 0) {
                if (![Linq.Enumerable]::SequenceEqual[byte]($bytes, $fixture.Plain)) { throw "$decoder failed $id" }
            } elseif ($bytes.Length) { throw "$decoder emitted output on $id" }
        }
        $result = if ($fixture.Plain) { "some [ $($fixture.Plain -join ', ') ]" } else { 'none' }
        $cases += "`n  pub $id : decode [ $($fixture.Stream -join ', ') ] ≡ $result`n  $id = refl`n"
    }
    foreach ($prefix in '', 'lean_') {
        $encoder = $prefix + 'compress'
        $decoder = $prefix + 'decompress'
        if ((Invoke-Filter $decoder @(120,156) '' 2).Length) { throw 'Output on truncated stream' }
        foreach ($sample in @(
            @{ Tag = 'stored'; Level = '0'; Data = [byte[]]@(0,128,255) }
            @{ Tag = 'match'; Level = '6'; Data = [byte[]]@(65,66,65,66,65,66,65,66) }
            @{ Tag = 'empty'; Level = '10'; Data = [byte[]]@() }
        )) {
            $id = $encoder + '_' + $sample.Tag
            $stream = Invoke-Filter $encoder $sample.Data $sample.Level
            $decoded = Invoke-Filter $decoder $stream
            if (![Linq.Enumerable]::SequenceEqual[byte]($decoded, $sample.Data)) {
                throw "$id did not round-trip"
            }
            $plain = if ($decoded.Length) { "[ $($decoded -join ', ') ]" } else { '[]' }
            $cases += "`n  pub $id : decode [ $($stream -join ', ') ] ≡ some $plain`n  $id = refl`n"
            if ($sample.Tag -eq 'stored') {
                # Two-byte zlib header, one padded block header, LEN, NLEN.
                if (($stream[2] -band 7) -ne 1 -or [BitConverter]::ToUInt16($stream, 3) -ne 3) {
                    throw "$id did not start with the expected final stored block"
                }
                foreach ($i in 3,4,5,6) {
                    $bad = $stream.Clone()
                    $bad[$i] = $bad[$i] -bxor 1
                    if ((Invoke-Filter $decoder $bad '' 2).Length) { throw "Output on invalid stored header at $i" }
                    $cases += "`n  pub ${id}_bad_$i : decode [ $($bad -join ', ') ] ≡ none`n  ${id}_bad_$i = refl`n"
                }
                # A valid complement with a payload shorter than LEN
                # exercises the other reason for taking the error branch.
                $short = $stream.Clone()
                $short[3] = $short[4] = 255
                $short[5] = $short[6] = 0
                if ((Invoke-Filter $decoder $short '' 2).Length) { throw 'Output on short stored payload' }
                $cases += "`n  pub ${id}_short : decode [ $($short -join ', ') ] ≡ none`n  ${id}_short = refl`n"
                $stream[-1] = $stream[-1] -bxor 1
                if ((Invoke-Filter $decoder $stream '' 2).Length) { throw 'Output on invalid checksum' }
                $cases += "`n  pub ${id}_bad : decode [ $($stream -join ', ') ] ≡ none`n  ${id}_bad = refl`n"
            }
        }
    }
}
if ($StreamPath) {
    $path = (Resolve-Path -LiteralPath $StreamPath).Path
    $compressed = [IO.File]::ReadAllBytes($path)
    $out = Invoke-Filter decompress $compressed ''
    $other = Invoke-Filter lean_decompress $compressed ''
    if (![Linq.Enumerable]::SequenceEqual[byte]($out, $other)) { throw "Decoders disagree on $path" }
    $bytes = if ($out.Length) { "[ $($out -join ', ') ]" } else { '[]' }
    $cases += "`n  pub supplied : decode [ $($compressed -join ', ') ] ≡ some $bytes`n  supplied = refl`n"
}
Write-Source 'src/Samples.antt' $cases
& $Checker check -j 1 --no-cache "$project/src"
Write-Host 'AnTT checked the linked ARM64 images, Adler-32, canonical table model, faster lookup and lean decoding fragments.'
if ($StreamPath) { Write-Host "Both filters matched Zlib.decode on $($compressed.Length) input and $($out.Length) output bytes." }
if ($Samples) { Write-Host 'AnTT checked six round trips, fixed and dynamic DEFLATE fixtures and malformed streams against Zlib.decode.' }
