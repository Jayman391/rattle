#Requires -Version 7.2
[CmdletBinding()]
param(
    [string] $Source = "$PSScriptRoot/examples/answer.rt",
    [string] $Checker,
    [switch] $ControlFlow,
    [switch] $UnverifiedDialect,
    [switch] $Run
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# A restricted front end for closed, single-function programs. Only validated
# decimal literals and fixed constructor names are written to the proof input.
function Read-Program([string] $Text) {
    $stream = [Collections.Generic.Queue[string]]::new()
    foreach ($match in [regex]::Matches($Text, '//[^\r\n]*|\s+|->|[a-zA-Z_][a-zA-Z_0-9]*|[0-9]+|.')) {
        if ($match.Value -notmatch '^(//|\s)') { $stream.Enqueue($match.Value) }
    }
    $stream.Enqueue('<end>')
    $vars = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    function Expect-Token([string] $Expected) {
        $got = $stream.Dequeue()
        if ($got -cne $Expected) { throw "Expected '$Expected', got '$got'." }
    }
    function Read-Expression([int] $Precedence = 0, [int] $Depth = 0) {
        if ($Depth -gt 48) { throw 'Expression nesting limit exceeded.' }
        $token = $stream.Dequeue()
        if ($token -ceq '(') {
            $left = Read-Expression 0 ($Depth + 1)
            Expect-Token ')'
        } elseif ($token -cmatch '^(0|[1-9][0-9]{0,2})$' -and [int]$token -le 255) {
            $left = @{ Tree = "(W.lit $token)"; Value = [int]$token; Slots = 0; Ops = 0 }
        } elseif ($vars.ContainsKey($token)) {
            $left = $vars[$token]
        } else { throw "Expected a u8 literal, bound variable or '(', got '$token'." }
        while ($stream.Peek() -in '+','-','*') {
            $priority = if ($stream.Peek() -eq '*') { 2 } else { 1 }
            if ($priority -le $Precedence) { break }
            $op = $stream.Dequeue()
            $right = Read-Expression $priority ($Depth + 1)
            switch ($op) {
                '+' { $name = 'plus';  $value = $left.Value + $right.Value }
                '-' { $name = 'minus'; $value = $left.Value - $right.Value }
                '*' { $name = 'times'; $value = $left.Value * $right.Value }
            }
            if ($value -lt 0 -or $value -gt 255) { throw "u8 arithmetic out of range at '$op'." }
            $slots = [Math]::Max($left.Slots, 1 + $right.Slots)
            $ops = 1 + $left.Ops + $right.Ops
            if ($slots -gt 4 -or $ops -gt 48) { throw 'Expression exceeds four spill slots or 48 binary operations.' }
            $left = @{ Tree = "(W.bin W.$name $($left.Tree) $($right.Tree))"; Value = $value; Slots = $slots; Ops = $ops }
        }
        return $left
    }
    foreach ($token in 'fn','main','(',')','->','u8','{') { Expect-Token $token }
    while ($stream.Peek() -ceq 'let') {
        Expect-Token 'let'
        $id = $stream.Dequeue()
        if ($id -cnotmatch '^[A-Za-z][A-Za-z0-9_]*$' -or $id -cin 'fn','let','return','true','false','mut') {
            throw "Unsupported binding '$id'."
        }
        Expect-Token ':'
        Expect-Token 'u8'
        Expect-Token '='
        $vars[$id] = Read-Expression
        Expect-Token ';'
    }
    $result = Read-Expression
    Expect-Token '}'
    Expect-Token '<end>'
    return $result
}

function Get-EntryCode([string] $exe) {
    # Validate the linked PE image independently of the assembler's listing.
    $pe = [IO.File]::ReadAllBytes($exe)
    $header = [BitConverter]::ToInt32($pe, 0x3c)
    if ([BitConverter]::ToUInt32($pe, $header) -ne 0x4550 -or
        [BitConverter]::ToUInt16($pe, $header + 4) -ne 0xaa64 -or
        [BitConverter]::ToUInt16($pe, $header + 24) -ne 0x20b) { throw 'Expected an ARM64 PE32+ image.' }
    $entry = [BitConverter]::ToUInt32($pe, $header + 40)
    $sections = [BitConverter]::ToUInt16($pe, $header + 6)
    $table = $header + 24 + [BitConverter]::ToUInt16($pe, $header + 20)

    for ($n = 0; $n -lt $sections; $n++) {
        $section = $table + 40 * $n
        if ([Text.Encoding]::ASCII.GetString($pe, $section, 8).TrimEnd([char]0) -cne '.text') { continue }
        $rva = [BitConverter]::ToUInt32($pe, $section + 12)
        $size = [BitConverter]::ToUInt32($pe, $section + 8)
        $offset = [BitConverter]::ToUInt32($pe, $section + 20)
        if ($entry -ne $rva -or $size -le 0 -or $offset + $size -gt $pe.Length) { throw 'Invalid entry section.' }
        return ,([byte[]]$pe[$offset..($offset + $size - 1)])
    }
    throw 'Missing .text section.'
}

$sourcePath = (Resolve-Path -LiteralPath $Source).Path
$text = [IO.File]::ReadAllText($sourcePath)
$name = [IO.Path]::GetFileNameWithoutExtension($sourcePath)
if ($name -cnotmatch '^[a-zA-Z0-9_-]+$') { throw 'Use an alphanumeric source basename.' }
if ($UnverifiedDialect) {
    if ($ControlFlow) { throw 'Choose one compiler mode.' }
    $PSNativeCommandUseErrorActionPreference = $true
    . "$PSScriptRoot/Dialect.ps1"
    $dir = "$PSScriptRoot/build/dialect/$name"
    $crate = $name.Replace('-', '_')
    Initialize-Dialect $dir
    Build-DialectCrate $dir $crate $sourcePath @() -Program
    Write-Host "Built $dir/$crate.exe (unverified dialect)"
    if ($Run) {
        $PSNativeCommandUseErrorActionPreference = $false
        & "$dir/$crate.exe"
        Write-Host "Exit code $LASTEXITCODE"
    }
    return
}
. "$PSScriptRoot/Tools.ps1"
if (!$Checker) { $Checker = Get-AnTTChecker }
$checkerPath = (Resolve-Path -LiteralPath $Checker).Path
$dir = Join-Path $PSScriptRoot "build/$name"
[void][IO.Directory]::CreateDirectory("$dir/src")
if ($ControlFlow -or ($text -replace '//[^\r\n]*','') -cmatch '#|\b(fn\s+(?!main\b)|if\b|while\b|mut\b|return\b|print(ln)?\s*!)') {
    . "$PSScriptRoot/Control.ps1"
    Invoke-ControlBuild $sourcePath $dir $name $checkerPath $Run.IsPresent
    return
}
$program = Read-Program $text
$project = @{
    name = 'ArithmeticCertificate'
    mounts = @{
        std = '../../../../antt/lib'
        winarm = '../../model'
        arm64mir = '../../../../arm64-model/arm64-mir'
    }
    'native-extensions' = @('nat','char','string')
}
[IO.File]::WriteAllText("$dir/antt-project.json", ($project | ConvertTo-Json).Replace("`r`n", "`n"))
$proof = "$dir/src/Lib.antt"
$certificate = @"
from Prim.Native.Nat use ℕ
from std.Path use refl, ◌≡◌
from std.Bool use true
from std.Option use some
use winarm as W
from winarm use Expr, image, valid, eval, execute_from, returned
from arm64mir.Arithmetic use byte
from arm64mir.Expressions use correct, interpret

abbrev pub source : Expr
source = $($program.Tree)

abbrev pub machine_code : ℕ
machine_code = image source

pub source_valid : valid source 0 ≡ true
source_valid = refl

pub source_value : eval source ≡ $($program.Value)
source_value = refl

pub mir_value : interpret source ≡ some (byte (eval source))
mir_value = correct source 0 source_valid

pub checked_return : (a b : ℕ) → execute_from machine_code a b ≡ returned (eval source)
checked_return a b = refl
"@
[IO.File]::WriteAllText($proof, $certificate.Replace("`r`n", "`n") + "`n")

# nf may normalize a definition even if later proofs fail. Bind the actual
# number it printed to the certificate and require a whole-file verdict.
$number = & $checkerPath nf -j 1 --no-cache --whole $proof machine_code
if ($LASTEXITCODE -ne 0 -or "$number" -notmatch '^[0-9]+$') { throw "AnTT failed to produce machine code. $number" }
[IO.File]::AppendAllText($proof, "`npub emitted_bytes : machine_code ≡ $number`nemitted_bytes = refl`n")
& $checkerPath check -j 1 --no-cache $proof
if ($LASTEXITCODE) { throw 'AnTT rejected the model or the generated certificate.' }
$bytes = ([bigint]::Parse("$number")).ToByteArray($true, $false)
if ($bytes.Length -ne (4 + 4 * $program.Ops) * 4) { throw 'Unexpected instruction count.' }
$assembly = [Collections.Generic.List[string]]::new()
$assembly.AddRange([string[]]@('.text','.globl entry','.seh_proc entry','entry:'))
for ($i = 0; $i -lt $bytes.Length; $i += 4) {
    if ($i -eq $bytes.Length - 8) { $assembly.Add('.seh_startepilogue') }
    $assembly.Add(('.inst 0x{0:x8}' -f [BitConverter]::ToUInt32($bytes, $i)))
    if ($i -eq 0) { $assembly.Add('.seh_stackalloc 16'); $assembly.Add('.seh_endprologue') }
    if ($i -eq $bytes.Length - 8) { $assembly.Add('.seh_stackalloc 16'); $assembly.Add('.seh_endepilogue') }
}
$assembly.Add('.seh_endproc')
$assembly | Set-Content -LiteralPath "$dir/entry.s" -Encoding ascii
& clang --target=aarch64-w64-windows-gnu -c "$dir/entry.s" -o "$dir/entry.o"
if ($LASTEXITCODE) { throw 'Assembly failed.' }
$exe = "$dir/$name.exe"
& ld.lld -m arm64pe --entry entry --subsystem console --no-insert-timestamp "$dir/entry.o" -o $exe
if ($LASTEXITCODE) { throw 'PE link failed.' }

if (![Linq.Enumerable]::SequenceEqual((Get-EntryCode $exe), $bytes)) {
    throw 'Linked .text differs from the checked code.'
}
Write-Host "ARM64 PE32+ verified against $($bytes.Length) model bytes. Expected exit $($program.Value)."
Write-Host $exe
if ($Run) {
    if ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'Arm64') { throw 'Requires Windows ARM64.' }
    & $exe
    if ($LASTEXITCODE -ne $program.Value) { throw "Unexpected process exit $LASTEXITCODE." }
    Write-Host "Native exit $LASTEXITCODE"
}
