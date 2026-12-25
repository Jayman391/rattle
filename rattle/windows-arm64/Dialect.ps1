#requires -Version 7.4
# Shared driver for unverified Rattle crates targeting Windows ARM64.
function Initialize-Dialect([string]$OutDir) {
    $dir = "$PSScriptRoot/frontend/dialect"
    New-Item -ItemType Directory -Force $OutDir | Out-Null
    cargo +stable-aarch64-pc-windows-gnullvm build --locked --manifest-path "$dir/Cargo.toml"
    rustc +stable-aarch64-pc-windows-gnullvm --edition=2021 -Copt-level=3 -Cpanic=abort -Ctarget-cpu=native --crate-name rt_std --crate-type rlib "$dir/runtime.rs" --out-dir $OutDir
}

function Build-DialectCrate {
    param([string]$OutDir, [string]$Name, [string]$Source, [string[]]$Dependencies, [switch]$Program, [switch]$Kernel)
    $root = (Resolve-Path -LiteralPath $Source).Path
    $plugin = "$PSScriptRoot/frontend/dialect/target/debug/rt_dialect.dll"
    $kind = if ($Program) { 'bin' } else { 'rlib' }
    $flags = @('+stable-aarch64-pc-windows-gnullvm','--edition=2021','-Copt-level=3','-Ctarget-cpu=native',
        '-Cmetadata=rt_arm64_dialect','-Ccodegen-units=1','-Cpanic=abort','-Aunused-labels','-Aunused-variables','-Adead-code',
        '-Amismatched-lifetime-syntaxes','--crate-name',$Name,'--crate-type',$kind,
        '--out-dir',$OutDir,'-L',"dependency=$OutDir",'--extern',"rt_dialect=$plugin")
    foreach ($dep in @('rt_std') + @($Dependencies | Where-Object { $_ })) {
        $alias, $crate = $dep -split '='
        if (!$crate) { $crate = $alias }
        $flags += @('--extern', "$alias=$OutDir/lib$crate.rlib")
    }
    Write-Verbose "Compiling $Name from $root"
    $entry = 'compile'
    if ($Kernel) {
        $entry = 'kernel'
        & "$PSScriptRoot/frontend/dialect/target/debug/rt-kernel.exe" $root "$OutDir/$Name.ll"
        clang -O3 -mcpu=native -c "$OutDir/$Name.ll" -o "$OutDir/$Name.obj"
        llvm-ar rcs "$OutDir/librt_kernels.a" "$OutDir/$Name.obj"
        $flags += @('-L',"native=$OutDir")
    }
    "rt_dialect::$entry" + '!(r#"' + $root + '"#);' | rustc @flags -
}
