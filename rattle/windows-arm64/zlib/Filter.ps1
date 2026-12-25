function Invoke-Filter([string]$name, [byte[]]$data, [string]$level, [int]$expected = 0, [string]$folder = $build) {
    $info = [Diagnostics.ProcessStartInfo]::new("$folder/$name.exe", $level)
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $process = [Diagnostics.Process]::Start($info)
    $output = [IO.MemoryStream]::new()
    try {
        $copy = $process.StandardOutput.BaseStream.CopyToAsync($output)
        $process.StandardInput.BaseStream.Write($data, 0, $data.Length)
        $process.StandardInput.Close()
        $copy.GetAwaiter().GetResult() | Out-Null
        $process.WaitForExit()
        if ($process.ExitCode -ne $expected) {
            throw "$name $level exited with $($process.ExitCode), expected $expected"
        }
        return ,$output.ToArray()
    } finally {
        $output.Dispose()
        $process.Dispose()
    }
}
