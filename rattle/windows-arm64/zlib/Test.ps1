#requires -Version 7.4
# Exercise the actual PE filters, including binary stdin, stdout and exit codes.
param([switch]$Direct, [switch]$LLVM, [switch]$CompareAdapter, [switch]$Canterbury)
$ErrorActionPreference = 'Stop'
if ($Direct -and $LLVM) { throw 'Choose either -LLVM or -Direct.' }
if ($CompareAdapter -and !$Direct -and !$LLVM) { throw 'Choose a build to compare with the adapter.' }
if ($Canterbury -and !$CompareAdapter) { throw 'Use -Canterbury with -CompareAdapter.' }
$build = if ($LLVM) { "$PSScriptRoot/../build/llvm" } elseif ($Direct) { "$PSScriptRoot/../build/zlib" } else { "$PSScriptRoot/build" }
. "$PSScriptRoot/Filter.ps1"

foreach ($name in 'compress','decompress','lean_compress','lean_decompress') {
    $header = [IO.File]::ReadAllBytes("$build/$name.exe")
    $pe = [BitConverter]::ToInt32($header, 0x3c)
    if ([BitConverter]::ToUInt16($header, $pe + 4) -ne 0xaa64) { throw "$name is not ARM64" }
}
$bytes = [byte[]]::new(131073)
[Random]::new(42).NextBytes($bytes)
[Array]::Clear($bytes, 8192, 114688)
foreach ($prefix in '', 'lean_') {
    $encoder = $prefix + 'compress'
    $decoder = if ($prefix) { 'decompress' } else { 'lean_decompress' }
    foreach ($level in 0..10) {
        $stream = Invoke-Filter $encoder $bytes $level
        if ($CompareAdapter) {
            $baseline = Invoke-Filter $encoder $bytes $level -folder "$PSScriptRoot/build"
            if (![Linq.Enumerable]::SequenceEqual[byte]($baseline, $stream)) {
                throw "$encoder $level produced different bytes from the adapter"
            }
        }
        $out = Invoke-Filter $decoder $stream
        if (![Linq.Enumerable]::SequenceEqual[byte]($out, $bytes)) { throw "$encoder $level failed" }
    }
    if ($LLVM) {
        # The zlib payload is exactly the raw DEFLATE stream.
        $raw = Invoke-Filter $encoder $bytes '10 --raw'
        if (![Linq.Enumerable]::SequenceEqual[byte]($raw, [byte[]]$stream[2..($stream.Length-5)])) {
            throw 'Unexpected DEFLATE payload'
        }
        $decoded = Invoke-Filter $decoder $raw '--raw'
        if (![Linq.Enumerable]::SequenceEqual[byte]($bytes,$decoded)) { throw 'Raw decode failed' }
        $archive = [IO.MemoryStream]::new($raw)
        $reader = [IO.Compression.DeflateStream]::new($archive, [IO.Compression.CompressionMode]::Decompress)
        $data = [IO.MemoryStream]::new()
        try {
            $reader.CopyTo($data)
            if (![Linq.Enumerable]::SequenceEqual[byte]($data.ToArray(),$bytes)) { throw '.NET decode mismatch' }
        } finally { $reader.Dispose(); $data.Dispose(); $archive.Dispose() }
        Invoke-Filter $decoder ([byte[]]($raw + 0)) '--raw' 2 | Out-Null
        Invoke-Filter $decoder @(7) '--raw' 2 | Out-Null
        Invoke-Filter $decoder ([byte[]]($stream + 0)) '' 2 | Out-Null
    }
    if ($Canterbury) {
        $paths = @(Get-Content "$PSScriptRoot/build/canterbury.txt")
        if ($paths.Count -ne 11) { throw 'Prepare the Canterbury corpus first.' }
        foreach ($path in $paths) {
            $inputBytes = [IO.File]::ReadAllBytes($path)
            foreach ($level in 0..10) {
                $actual = Invoke-Filter $encoder $inputBytes $level
                $expected = Invoke-Filter $encoder $inputBytes $level -folder "$PSScriptRoot/build"
                if (![Linq.Enumerable]::SequenceEqual[byte]($actual,$expected)) {
                    throw "$encoder $level produced different bytes for $path"
                }
                $decoded = Invoke-Filter $decoder $actual
                if (![Linq.Enumerable]::SequenceEqual[byte]($inputBytes,$decoded)) {
                    throw "$decoder failed for $path at level $level"
                }
            }
        }
        Write-Host "$encoder matched all 121 Canterbury streams."
    }
    if ($Direct) {
        Invoke-Filter ($prefix + 'round_trip') @() 'sample' | Out-Null
        Invoke-Filter ($prefix + 'sized') $stream '16' 3 | Out-Null
        $chunk = [byte[]]([BitConverter]::GetBytes([int]$stream.Length) + $stream)
        $result = Invoke-Filter reference $chunk
        $expected = [byte[]]([BitConverter]::GetBytes([int]$bytes.Length) + $bytes)
        if (![Linq.Enumerable]::SequenceEqual[byte]($result, $expected)) { throw 'Reference decoder mismatch' }
    }
    $stream = Invoke-Filter $encoder @()
    if ((Invoke-Filter $decoder $stream).Length) { throw 'Empty stream failed' }
    $stream[-1] = $stream[-1] -bxor 1
    if ((Invoke-Filter $decoder $stream '' 2).Length) { throw 'Output on invalid checksum' }
    if ((Invoke-Filter $decoder @(120,156) '' 2).Length) { throw 'Output on truncated stream' }
}
Write-Host 'ARM64 filters passed levels 0 through 10, empty input, bad checksum and truncation.'
