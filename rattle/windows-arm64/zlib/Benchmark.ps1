#requires -Version 7.4
param(
    [ValidateSet('canterbury','silesia')] [string]$Corpus = 'canterbury',
    [ValidateRange(1,9)] [int[]]$Level = @(6),
    [ValidateRange(1,99)] [int]$Repeats = 5,
    [switch]$Direct,
    [switch]$LLVM,
    [string]$Compiler,
    [switch]$ReportOnly
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$inputs = "$PSScriptRoot/build"
if ($Direct -and $LLVM) { throw 'Choose either -LLVM or -Direct.' }
if ($Compiler -and !$LLVM) { throw '-Compiler is an option for -LLVM.' }
$build = if ($LLVM) { "$PSScriptRoot/../build/llvm" } elseif ($Direct) { "$PSScriptRoot/../build/zlib" } else { $inputs }
if (!$ReportOnly) {
    if ($LLVM) { & "$PSScriptRoot/LLVM.ps1" -Compiler $Compiler }
    elseif ($Direct) { & "$PSScriptRoot/Direct.ps1" }
    else { & "$PSScriptRoot/Build.ps1" }
    & "$PSScriptRoot/Prepare.ps1" -Corpus $Corpus
    if ($LLVM) {
        clang -O3 -mcpu=native -Wall -Wextra -Werror -municode -DBENCHMARK @(
            "$PSScriptRoot/llvm/runtime.c", "$PSScriptRoot/llvm/benchmark.c",
            "$build/faster.obj", "$build/lean_zip.obj", "$build/checksum.obj",
            "$inputs/libwrapper.a", "$inputs/libzref.a", "$inputs/libdref.a",
            '-Wl,--stack,16777216', '-o', "$build/bench.exe"
        )
    } else {
        $extra = @()
        if ($Direct) { $extra = @('-L', "dependency=$PSScriptRoot/../frontend/dialect/target/debug") }
        rustc +stable-aarch64-pc-windows-gnullvm --edition=2021 -Copt-level=3 -Ctarget-cpu=native -Ccodegen-units=1 -Cpanic=abort @extra @(
            '-L', "dependency=$build", '-L', "native=$inputs", '--extern', "zip=$build/libzip.rlib", '--extern', "lean_zip=$build/liblean_zip.rlib",
            '-l', 'static=wrapper', '-l', 'static=zref', '-l', 'static=dref', "$PSScriptRoot/bench.rs", '--out-dir', $build
        )
    }
}

function Get-Speed($rows) {
    # Give each input (file and encoder) equal weight.
    $logs = foreach ($stream in $rows | Group-Object file,encoder) {
        $ns = @($stream.Group.ns | ForEach-Object { [double]$_ } | Sort-Object)
        $middle = [int][Math]::Floor($ns.Count / 2)
        $median = ($ns[$middle] + $ns[$ns.Count - 1 - $middle]) / 2
        [Math]::Log([double]$stream.Group[0].size * 1e9 / $median / 1MB)
    }
    [Math]::Round([Math]::Exp(($logs | Measure-Object -Average).Average), 2)
}

foreach ($setting in $Level) {
    $csv = "$build/$Corpus-$setting.csv"
    if (!$ReportOnly) {
        'trial,file,size,coded,level,encoder,task,codec,ns' | Set-Content "$csv.tmp"
        foreach ($trial in 1..$Repeats) {
            Write-Host "$Corpus level $setting, repeat $trial of $Repeats"
            if ($LLVM) {
                $paths = @(Get-Content "$inputs/$Corpus.txt")
                & "$build/bench.exe" $trial $setting @paths >> "$csv.tmp"
            } else {
                & "$build/bench.exe" "$inputs/$Corpus.txt" $trial $setting >> "$csv.tmp"
            }
        }
        Move-Item -Force "$csv.tmp" $csv
    }
    $results = Import-Csv $csv
    $files = @(Get-Content "$inputs/$Corpus.txt")
    if ($results.Count -ne 20 * $files.Count * $Repeats) {
        throw "Incomplete data or wrong -Repeats for $csv"
    }
    $summary = foreach ($codec in $results | Group-Object codec) {
        $encode = $codec.Group | Where-Object task -eq encode
        $decode = $codec.Group | Where-Object task -eq decode
        $total = ($encode | Measure-Object size -Sum).Sum
        $coded = ($encode | Measure-Object coded -Sum).Sum
        [pscustomobject]@{
            Corpus = $Corpus
            Level = $setting
            Codec = $codec.Name
            EncodeMiBs = Get-Speed $encode
            DecodeMiBs = Get-Speed $decode
            SizePercent = [Math]::Round(100 * $coded / $total, 2)
        }
    }
    $summary | Export-Csv "$build/$Corpus-$setting-summary.csv"
    $summary
}
