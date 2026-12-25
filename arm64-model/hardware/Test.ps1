#requires -Version 7.4
[CmdletBinding()]
param([string]$Checker="$PSScriptRoot/../../antt/target/release/antt.exe")
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$true
if ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'Arm64' -or !$IsWindows) {
    throw 'The differential test needs native Windows ARM64.'
}
$project=(New-Item -ItemType Directory -Force "$PSScriptRoot/../build/hardware").FullName
$src=(New-Item -ItemType Directory -Force "$project/src").FullName
clang --target=aarch64-w64-windows-gnu -O2 -Wall -Wextra -Werror @(
    "$PSScriptRoot/probe.c","$PSScriptRoot/probe.s",'-o',"$project/probe.exe"
)
$lines=@(& "$project/probe.exe")
if ($lines.Count -ne 210 -or $lines[0] -notmatch '^\d+( \d+)+$') { throw 'Malformed native results.' }
$words=$lines[0].Split(' ') -join ', '
$body=@"
from Prim.Native.Nat use ℕ
from std.List use List, [], ◌∷◌
from std.Path use refl, ◌≡◌
from std.Bool use true, false
from arm64.Integer use put
from arm64.Program use entry, execute, stack, caller

abbrev code : List ℕ
code = [ $words ]

abbrev check : ℕ → ℕ → ℕ → Type 0
check a b answer =
    let initial = entry 4096 (λ _. 0) in
    let s = execute 32 4096 code (record initial { x = put (put initial.x 0 a) 1 b }) in
    (s.x 0 ≡ answer) × (s.returned ≡ true) × (s.fault ≡ false) ×
    (s.x 31 ≡ stack) × (s.x 29 ≡ 0) × (s.x 30 ≡ caller)
"@
for($i=1;$i -lt $lines.Count;$i++){
    if ($lines[$i] -notmatch '^\d+ \d+ \d+$') { throw 'Malformed sample' }
    $body+="`n`npub sample_$i : check $($lines[$i])`nsample_$i = (refl, refl, refl, refl, refl, refl)"
}
$config=@'
{
  "name": "Hardware",
  "mounts": {"arm64": "../../arm64", "std": "../../../antt/lib", "native": "../../../antt/lib/native"},
  "native-extensions": ["nat"]
}
'@
[IO.File]::WriteAllText("$project/antt-project.json",$config.ReplaceLineEndings("`n"))
[IO.File]::WriteAllText("$src/Lib.antt",$body.ReplaceLineEndings("`n")+"`n")
& $Checker check -j 1 --no-cache "$src/Lib.antt"
Write-Host '209 native results matched AnTT execution of the linked function.'
