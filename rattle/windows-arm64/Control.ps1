function Invoke-ControlBuild([string] $SourcePath, [string] $Dir, [string] $Name,
                             [string] $CheckerPath, [bool] $Execute) {
    $frontend = Get-PackagedTool frontend
    if (!$frontend) {
        $frontend = "$PSScriptRoot/build/frontend.exe"
        $files = Get-ChildItem -LiteralPath "$PSScriptRoot/frontend" -File
        if (!(Test-Path -LiteralPath $frontend) -or
            ($files | Where-Object LastWriteTimeUtc -gt (Get-Item -LiteralPath $frontend).LastWriteTimeUtc)) {
            & rustc +stable-aarch64-pc-windows-gnullvm --edition 2024 "$PSScriptRoot/frontend/main.rs" -o $frontend
            if ($LASTEXITCODE) { throw 'Failed to build ARM64 front end.' }
        }
    }
    & $frontend $SourcePath $Dir
    if ($LASTEXITCODE) { throw 'Invalid program or unsupported control flow.' }
    $program = Get-Content -Raw -LiteralPath "$Dir/program.json" | ConvertFrom-Json
    $project = Get-Content -Raw -LiteralPath "$PSScriptRoot/control/antt-project.json" | ConvertFrom-Json
    $project.mounts.std = '../../../../antt/lib'
    $project.mounts.arm64 = '../../../../arm64-model/arm64'
    $project.mounts.native = '../../../../antt/lib/native'
    $project.mounts.winarm = '../../model'
    [IO.File]::WriteAllText("$Dir/antt-project.json", ($project | ConvertTo-Json).Replace("`r`n", "`n"))

    $candidate = "$Dir/linked.tmp"
    $exe = "$Dir/$Name.exe"
    $link = @('--target=aarch64-w64-windows-gnu','-nostdlib',
        '-Wl,--entry,entry,--subsystem,console,--no-insert-timestamp', "$Dir/entry.s")
    if ($program.messages) { $link += '-lkernel32' }
    & clang @link -o $candidate
    if ($LASTEXITCODE) { throw 'Windows ARM64 assembly or link failed.' }
    $text = Get-EntryCode $candidate
    $size = 4 * $program.words
    if ($text.Length -lt $size -or (!$program.messages -and $text.Length -ne $size)) {
        throw 'Unexpected entry code size.'
    }
    $number = [bigint]::new([byte[]]$text[0..($size - 1)], $true, $false)
    $log = [bigint]0
    foreach ($eventId in $program.events) { $log = $log * 256 + $eventId }
    $model = [IO.File]::ReadAllText("$PSScriptRoot/control/src/Lib.antt")
    $parts = [IO.File]::ReadAllText("$Dir/program.antt")
    $certificate = @"
$model

$parts
pub emitted_bytes : part0 ≡ $number
emitted_bytes = refl

pub checked_result : (a b : ℕ) →
    run 2048 part0 $($program.words) $($program.messages) (more (record start { w0 = a; w1 = b })) ≡ done $($program.exit) $log
checked_result a b = refl
"@
    $proof = "$Dir/src/Lib.antt"
    [IO.File]::WriteAllText($proof, $certificate.Replace("`r`n", "`n") + "`n")
    & $CheckerPath check -j 1 --no-cache $proof
    if ($LASTEXITCODE) { throw 'AnTT rejected the emitted instructions or execution result.' }
    [IO.File]::Move($candidate, $exe, $true)
    Write-Host "AnTT checked $size ARM64 program bytes and $($program.events.Count) output events. Expected exit $($program.exit)."
    Write-Host $exe
    if ($Execute) {
        $start = [Diagnostics.ProcessStartInfo]::new($exe)
        $start.UseShellExecute = $false
        $start.RedirectStandardOutput = $true
        $start.CreateNoWindow = $true
        $process = [Diagnostics.Process]::Start($start)
        $capture = [IO.MemoryStream]::new()
        try {
            $copy = $process.StandardOutput.BaseStream.CopyToAsync($capture)
            if (!$process.WaitForExit(10000)) {
                $process.Kill()
                throw 'Native program timed out.'
            }
            $null = $copy.GetAwaiter().GetResult()
            $bytes = $capture.ToArray()
            if ($process.ExitCode -ne $program.exit) { throw "Unexpected native exit $($process.ExitCode)." }
            if (![Linq.Enumerable]::SequenceEqual($bytes, [IO.File]::ReadAllBytes("$Dir/expected.txt"))) {
                throw 'Native stdout differs from the reference evaluator.'
            }
            Write-Host -NoNewline ([Text.Encoding]::UTF8.GetString($bytes))
            Write-Host "Native exit $($process.ExitCode)"
        } finally {
            $capture.Dispose()
            $process.Dispose()
        }
    }
}
