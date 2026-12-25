#requires -Version 7.3
# Experimental source adapter for the zlib example, independent of the verified compiler.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$example = Resolve-Path "$PSScriptRoot/../../examples/zlib"
$build = "$PSScriptRoot/build"
$flags = @('+stable-aarch64-pc-windows-gnullvm', '--edition=2021', '-Copt-level=3',
    '-Ctarget-cpu=native', '-Ccodegen-units=1', '-Cpanic=abort', '-L', "dependency=$build")
$crates = [ordered]@{
    bytes='bytes'; common='common'; blocks='blocks'; deflate='deflate'; inflate='inflate'
    codec='variants/faster'; checksum='../../third_party/adler2/checksum'; zip='zip'
}
foreach ($name in 'lean_blocks','lean_matches','lean_optimal','lean_deflate','lean_inflate') {
    $crates[$name] = "../../third_party/lean-zip/$name"
}
$crates['lean_codec'] = 'variants/lean_zip'
$crates['lean_zip'] = 'zip'

function Convert-ExampleSource([string]$source) {
    # Match balanced blocks, including nested records in the contracts.
    $block = '\{(?>[^{}]+|\{(?<depth>)|\}(?<-depth>))*(?(depth)(?!))\}'
    $source = $source -creplace "(?m)^[ \t]*(?:requires|ensures|always|ghost|prove)\b[^{}\n]*$block[,;]?", ''
    $source = $source -creplace "(?m)^impl<'a> Model for \w+<'a> $block", ''
    $source = $source -creplace '(?m)^(#!?\[total\]|#!\[never_panics\]|#\[derive\(Drop\)\]|use core::marker::Model;|use core::simd::.*;)', ''
    # Keep the fallback function body following each assembly implementation.
    $source = $source -creplace '(?m)^\s*for "x86-64-[^"]+" \{[^{}]*\}', ''
    $source = $source.Replace('asm fn ', 'fn ').Replace('mod wide_plan;', '')
    # Specialize the planner to Kernels::None, the only path in variants/faster.
    $source = $source.Replace('use crate::wide_plan::WidePlan;', '')
    $source = $source -creplace 'let mut wide = if is_wide [^{}]*\{\s*Some\(WidePlan::new\(\)\)\s*\} else \{\s*None\s*\};', 'assert!(!is_wide);'
    $source = $source -creplace 'let mut whole = if len == PART [^{}]*\{\s*wide\.as_mut\(\)\s*\} else \{\s*None\s*\};\s*let is_planned = if let Some\(wide\) = &mut whole \{\s*wide\.lay_out\([^{}]*\} else', 'let is_planned ='
    $source = $source -creplace '(?s)if let Some\(wide\) = whole \{[^{}]*\} else if has_short', 'if has_short'
    $source = $source.Replace('use core::slice::chunk_at_mut;', @'
#[inline(always)]
fn chunk_at_mut<T, const N: usize>(s: &mut [T], start: usize) -> &mut [T; N] {
    (&mut s[start..start + N]).try_into().unwrap()
}
'@)
    $source = $source.Replace('use std::vec::Zeroable;', '').Replace('T: Zeroable', 'T: Default')
    $source = $source.Replace('all.extend_zeroed(len);', 'all.resize(len, T::default());')
    $source = $source.Replace('tokens.extend_zeroed(capacity);', 'tokens.resize(capacity, 0);')
    # Stable Rust equivalents of the three portable SIMD expressions.
    $source = $source.Replace('u8x16::from_slice(s.split_at(at).1.split_at(16).0).to_array()', 's[at..at + 16].try_into().unwrap()')
    $source = $source -creplace '(?s)\(u8x32::from_slice\(a\).*?\.trailing_zeros\(\) as usize', @'
for i in [0, 8, 16, 24] {
        let diff = load64(a, i) ^ load64(b, i);
        if diff != 0 { return i + (diff.trailing_zeros() / 8) as usize; }
    }
    32
'@
    $source = $source -creplace '(?m)    let both: u32x8 = .*\n    .*\.to_array\(\)', @'
    core::array::from_fn(|i| {
        0x8000_0000 | bytes[i * 2] as u32 | ((bytes[i * 2 + 1] as u32) << 23)
    })
'@
    # Adapt the two filters' buffer allocation, argument parsing and exit status.
    $source = $source -creplace 'Vec::zeroed\((compress_bound\(input\.len\(\)\)|room\.min\(most\))\)', 'vec![0; $1]'
    $source = $source.Replace('fn main() -> u8', 'fn main() { std::process::exit(run() as i32); } fn run() -> u8')
    $source = $source.Replace('arguments.next_bytes()', 'arguments.next()').Replace('match arguments.next()', 'match arguments.next().as_deref().map(str::as_bytes)')
    return "// Generated Windows Rust port, unverified.$([char]10)$source"
}

foreach ($name in $crates.Keys) {
    $out = New-Item -ItemType Directory -Force "$build/$name"
    $src = Resolve-Path "$example/$($crates[$name])/src"
    foreach ($file in Get-ChildItem $src -Recurse -Filter *.rt -Exclude wide_plan.rt) {
        $dest = Join-Path $out ([IO.Path]::GetRelativePath($src, $file.DirectoryName))
        [IO.Directory]::CreateDirectory($dest) | Out-Null
        $rust = Convert-ExampleSource ([IO.File]::ReadAllText($file.FullName).ReplaceLineEndings([char]10))
        if ($name -eq 'lean_zip') { $rust = $rust.Replace('use codec::', 'use lean_codec::') }
        [IO.File]::WriteAllText("$dest/$($file.BaseName).rs", $rust)
    }
    rustc @flags --error-format=short -Aunused-labels -Adead-code -Aunused-variables -Amismatched-lifetime-syntaxes --crate-name $name --crate-type rlib "$out/lib.rs" --out-dir $build
    $flags += @('--extern', "$name=$build/lib$name.rlib")
}

Copy-Item "$PSScriptRoot/cli.rs" $build
foreach ($name in 'compress','decompress') {
    $source = [IO.File]::ReadAllText("$example/$name/src/main.rt")
    $rust = Convert-ExampleSource $source
    [IO.File]::WriteAllText("$build/$name.rs", $rust + "`nmod cli;`n")
    rustc @flags -Aunused-labels "$build/$name.rs" --out-dir $build
    [IO.File]::WriteAllText("$build/lean_$name.rs", $rust.Replace('use zip::', 'use lean_zip::') + "`nmod cli;`n")
    rustc @flags -Aunused-labels "$build/lean_$name.rs" --out-dir $build
}
