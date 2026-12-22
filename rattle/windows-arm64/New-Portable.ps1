#requires -Version 7.4
# Run once on a developer machine. The extracted kit needs only PowerShell and LLVM MinGW.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = (Resolve-Path "$PSScriptRoot/../..").Path
$build = (New-Item -ItemType Directory -Force "$PSScriptRoot/build").FullName
$frontend = "$PSScriptRoot/frontend/dialect"
$toolchain = '+stable-aarch64-pc-windows-gnullvm'
cargo $toolchain build --release --locked --manifest-path "$root/antt/Cargo.toml" --target-dir "$root/antt/target" -j 4 -p antt
cargo $toolchain build --release --locked --manifest-path "$frontend/Cargo.toml" --target-dir "$frontend/target" --bin rt-kernel
rustc $toolchain --edition 2024 -O "$PSScriptRoot/frontend/main.rs" -o "$build/control-release.exe"

$win = 'rattle/windows-arm64'
$archive = "$build/rattle-windows-arm64.zip"
$temp = "$build/$([guid]::NewGuid()).zip"
$zip = [IO.Compression.ZipFile]::Open($temp, 'Create')
function Add-KitFile([string]$Path, [string]$Name) {
    if (!$Name) { $Name = [IO.Path]::GetRelativePath($root, $Path).Replace('\','/') }
    # Opening each file follows the AnTT library symlinks even on a checkout
    # where tar would have stored links to files outside the kit.
    [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $Path, $Name)
}
try {
    Add-KitFile "$root/antt/target/release/antt.exe" "$win/tools/antt.exe"
    Add-KitFile "$frontend/target/release/rt-kernel.exe" "$win/tools/rt-kernel.exe"
    Add-KitFile "$build/control-release.exe" "$win/tools/frontend.exe"
    Add-KitFile "$PSScriptRoot/Portable.md" 'README.md'
    foreach ($pattern in @(
        'LICENSE','antt/LICENSE','rattle/LICENSE','rattle/third_party/adler2/LICENSE-*',
        'rattle/third_party/lean-zip/LICENSE','antt/lib/antt-project.json','antt/lib/native/antt-project.json',
        "$win/Build.ps1","$win/Control.ps1","$win/Tools.ps1","$win/Test.ps1","$win/TestControl.ps1",
        'rattle/examples/zlib/benchmark/sources.txt','rattle/examples/zlib/benchmark/corpus.sha256',
        "$win/zlib/Benchmark.ps1","$win/zlib/Prepare.ps1","$win/zlib/baselines.c",
        "$win/zlib/LLVM.ps1","$win/zlib/Filter.ps1","$win/zlib/Test.ps1",
        "$win/zlib/Verify.ps1","$win/zlib/TestVerification.ps1","$win/zlib/TestHuffman.ps1"
    )) {
        foreach ($file in Get-Item "$root/$pattern") { Add-KitFile $file.FullName }
    }
    # The source checkout has a rattle/antt/lib symlink. In the archive
    # point the language libraries at the same AnTT sources as the model.
    foreach ($library in 'language','integers','ieee') {
        $name = "rattle/logic/semantics/$library/antt-project.json"
        $project = Get-Content -Raw -LiteralPath "$root/$name" | ConvertFrom-Json
        $project.mounts.std = '../../../../antt/lib'
        $project.mounts.native = '../../../../antt/lib/native'
        $writer = [IO.StreamWriter]::new($zip.CreateEntry($name).Open())
        try { $writer.Write(($project | ConvertTo-Json).ReplaceLineEndings("`n") + "`n") }
        finally { $writer.Dispose() }
    }
    foreach ($dir in @(
        'arm64-model/arm64','arm64-model/arm64-user','arm64-model/arm64-run','arm64-model/hardware',
        'arm64-model/arm64-mir','rattle/logic/semantics/language/src',
        'rattle/logic/semantics/integers/src','rattle/logic/semantics/ieee/src',
        'antt/lib/src','antt/lib/native/src',"$win/examples","$win/model","$win/control",
        "$win/zlib/llvm","$win/zlib/proof",'rattle/examples/zlib/format/specs',
        'rattle/examples/zlib/format/src','rattle/examples/zlib/lemmas/specs','rattle/third_party/adler2/checksum',
        'rattle/third_party/lean-zip','rattle/examples/zlib/variants/faster/src',
        'rattle/examples/zlib/variants/lean_zip/src'
    ) + @('bytes','common','blocks','deflate','inflate','zip' | ForEach-Object { "rattle/examples/zlib/$_/src" })) {
        Get-ChildItem "$root/$dir" -File -Recurse -Include *.rt,*.antt,antt-project.json,*.c,*.h,*.s,Image.ps1,Run.ps1,Test.ps1 |
            ForEach-Object { Add-KitFile $_.FullName }
    }
} finally { $zip.Dispose() }
Move-Item -LiteralPath $temp -Destination $archive -Force
Get-FileHash -LiteralPath $archive
