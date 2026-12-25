#requires -Version 7.3
param([ValidateSet('canterbury','silesia')] [string]$Corpus = 'canterbury')
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$benchmark = Resolve-Path "$PSScriptRoot/../../examples/zlib/benchmark"
$build = New-Item -ItemType Directory -Force "$PSScriptRoot/build"
$sources = Get-Content "$benchmark/sources.txt"

function Get-Archive([string]$name) {
    $record = $sources | Where-Object { $_ -match "^\S+ $name https://" }
    if (!$record) { throw "Missing source $name" }
    $hash, $id, $url = $record -split '\s+'
    $archive = "$build/$(Split-Path -Leaf $id).archive"
    if (!(Test-Path $archive)) {
        Invoke-WebRequest $url -OutFile "$archive.tmp"
        Move-Item "$archive.tmp" $archive
    }
    if (!$hash.StartsWith('files:') -and (Get-FileHash $archive).Hash -ne $hash) {
        throw "SHA-256 mismatch in $archive"
    }
    return $archive
}

# Implement the files: digest from benchmark/unpack.sh for the GitHub tarball.
function Test-LibraryTree([string]$dir) {
    $root = Resolve-Path $dir
    $lines = [string[]](Get-ChildItem $root -File -Recurse -Force | ForEach-Object {
        $path = [IO.Path]::GetRelativePath($root, $_.FullName).Replace('\','/')
        (Get-FileHash $_.FullName).Hash.ToLowerInvariant() + '  ./' + $path
    })
    [array]::Sort($lines, [StringComparer]::Ordinal)
    $bytes = [Text.Encoding]::UTF8.GetBytes(($lines -join [char]10) + [char]10)
    $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
    if (!($sources -match "^files:$digest libdeflate ")) { throw 'libdeflate files differ from sources.txt' }
}

$folder = New-Item -ItemType Directory -Force "$build/$Corpus"
if ($Corpus -eq 'canterbury') {
    tar -xf (Get-Archive canterbury) -C $folder --strip-components 3 '*/corpora/canterbury/*'
}
$inputs = foreach ($line in Get-Content "$benchmark/corpus.sha256") {
    if ($line -match "^(\w+)  corpus/$Corpus/(\S+)$") {
        $hash, $name = $Matches[1], $Matches[2]
        if ($Corpus -eq 'silesia') {
            tar -xf (Get-Archive "silesia/$name") -C $folder $name
        }
        $path = Join-Path $folder $name
        if ((Get-FileHash $path).Hash -ne $hash) { throw "Corpus mismatch in $path" }
        $path
    }
}
if (!$inputs) { throw 'Empty corpus' }
Set-Content "$build/$Corpus.txt" $inputs -Encoding utf8NoBOM

$zlib = "$build/zlib-1.4"
$lib = "$build/libdeflate-1.26"
tar -xf (Get-Archive zlib) -C $build
tar -xf (Get-Archive libdeflate) -C $build
Test-LibraryTree $lib

# Keep similarly named object files in separate archives.
function Build-Archive($name, $files) {
    $obj = New-Item -ItemType Directory -Force "$build/obj-$name"
    Push-Location $obj
    try {
        clang -O3 -mcpu=native -c -I $zlib -I $lib @files
        $objects = @($files | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) + '.o' })
        llvm-ar rcs "$build/lib$name.a" @objects
    } finally { Pop-Location }
}
Build-Archive zref @('adler32','crc32','deflate','inffast','inflate','inftrees','trees','zutil').ForEach({ "$zlib/$_.c" })
Build-Archive dref @('adler32','arm/cpu_features','deflate_compress','deflate_decompress','utils','zlib_compress','zlib_decompress').ForEach({ "$lib/lib/$_.c" })
Build-Archive wrapper @("$PSScriptRoot/baselines.c")
