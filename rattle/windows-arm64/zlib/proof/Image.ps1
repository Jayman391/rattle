# Resolve symbol VAs using the unstripped COFF table. Read the actual
# instruction words from the executable section, never the object or listing.
function Read-FilterImage([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    $pe = [BitConverter]::ToUInt32($bytes, 60)
    if ([BitConverter]::ToUInt16($bytes, 0) -ne 0x5a4d -or
        [BitConverter]::ToUInt32($bytes, $pe) -ne 0x4550 -or
        [BitConverter]::ToUInt16($bytes, $pe + 4) -ne 0xaa64 -or
        [BitConverter]::ToUInt16($bytes, $pe + 24) -ne 0x20b) {
        throw "Expected an ARM64 PE32+ image in $Path"
    }
    $base = [BitConverter]::ToUInt64($bytes, $pe + 48)
    $count = [BitConverter]::ToUInt16($bytes, $pe + 6)
    $table = $pe + 24 + [BitConverter]::ToUInt16($bytes, $pe + 20)
    $section = $null
    $data = $null
    for ($i = 0; $i -lt $count; $i++) {
        $s = $table + 40 * $i
        $name = [Text.Encoding]::ASCII.GetString($bytes, $s, 8).TrimEnd([char]0)
        if ($name -ceq '.rdata') {
            if ($null -ne $data) { throw "Ambiguous .rdata in $Path" }
            $data = $s
        }
        if ($name -cne '.text') { continue }
        if ($null -ne $section) { throw "Ambiguous .text in $Path" }
        $section = $s
    }
    if ($null -eq $section) { throw "Missing .text in $Path" }
    $va = $base + [BitConverter]::ToUInt32($bytes, $section + 12)
    $offset = [BitConverter]::ToUInt32($bytes, $section + 20)
    $size = [Math]::Min([BitConverter]::ToUInt32($bytes, $section + 8),
                        [BitConverter]::ToUInt32($bytes, $section + 16))
    $flags = [BitConverter]::ToUInt32($bytes, $section + 36)
    if (!($flags -band 0x20000000) -or $offset + $size -gt $bytes.Length) {
        throw "Invalid executable section in $Path"
    }
    if ($null -eq $data) { throw "Missing .rdata in $Path" }
    $dataVA = $base + [BitConverter]::ToUInt32($bytes, $data + 12)
    $dataOffset = [BitConverter]::ToUInt32($bytes, $data + 20)
    $dataSize = [Math]::Min([BitConverter]::ToUInt32($bytes, $data + 8),
                            [BitConverter]::ToUInt32($bytes, $data + 16))
    if ($dataOffset + $dataSize -gt $bytes.Length) { throw "Invalid .rdata in $Path" }
    return @{ DataStart = $dataVA; DataOffset = $dataOffset; DataSize = $dataSize
              Bytes = $bytes; Start = $va; Offset = $offset; Size = $size
              Symbols = @(llvm-nm --defined-only $Path); Path = $Path }
}

function Get-DataOffset($Image, [string]$Symbol, [int]$Size) {
    $hits = @($Image.Symbols -cmatch "^[0-9a-fA-F]+\s+[Rr]\s+$([regex]::Escape($Symbol))$")
    if ($hits.Count -ne 1) { throw "Expected one read-only symbol $Symbol in $($Image.Path)" }
    $address = [Convert]::ToUInt64(($hits[0] -split '\s+')[0], 16)
    if ($address -lt $Image.DataStart -or $address + $Size -gt $Image.DataStart + $Image.DataSize) {
        throw "$Symbol outside .rdata in $($Image.Path)"
    }
    return [int]($Image.DataOffset + ($address - $Image.DataStart))
}

function Get-DataTable($Image, [string]$Symbol, [int]$Count, [ValidateSet(1,2)][int]$Width) {
    $offset = Get-DataOffset $Image $Symbol ($Count * $Width)
    $items = for ($i = 0; $i -lt $Count; $i++) {
        if ($Width -eq 1) { $Image.Bytes[$offset + $i] }
        else { [BitConverter]::ToUInt16($Image.Bytes, $offset + 2 * $i) }
    }
    return $items -join ', '
}

function Get-CodeOffset($Image, [string]$Symbol, [int]$Delta, [int]$Count) {
    $hits = @($Image.Symbols -cmatch "^[0-9a-fA-F]+\s+[Tt]\s+$([regex]::Escape($Symbol))$")
    if ($hits.Count -ne 1) { throw "Expected one text symbol $Symbol in $($Image.Path)" }
    $address = [Convert]::ToUInt64(($hits[0] -split '\s+')[0], 16) + $Delta
    if ($address % 4 -or $address -lt $Image.Start -or
        $address + 4 * $Count -gt $Image.Start + $Image.Size) {
        throw "$Symbol + $Delta outside .text or unaligned in $($Image.Path)"
    }
    return [int]($Image.Offset + ($address - $Image.Start))
}

function Get-CodeWords($Image, [string]$Symbol, [int]$Delta, [int]$Count) {
    $offset = Get-CodeOffset $Image $Symbol $Delta $Count
    $words = for ($i = 0; $i -lt $Count; $i++) {
        [BitConverter]::ToUInt32($Image.Bytes, $offset + 4 * $i)
    }
    return $words -join ', '
}

# Resolve the six ADRP X12 / LDR Qd,[X12,#imm] pairs after linking.
# The two variants put their tables at different addresses.
function Get-VectorOffset($Image, [int]$PageAt, [int]$LoadAt, [int]$Dest) {
    $pc = Get-CodeOffset $Image kernel_adler32 $PageAt 1
    $load = Get-CodeOffset $Image kernel_adler32 $LoadAt 1
    $adrp = [BitConverter]::ToUInt32($Image.Bytes, $pc)
    $ldr = [BitConverter]::ToUInt32($Image.Bytes, $load)
    if (($adrp -band 0x9f00001fu) -ne 0x9000000cu -or
        ($ldr -band 0xffc003ffu) -ne (0x3dc00180 + $Dest)) {
        throw "Unexpected SIMD constant load at +$LoadAt in $($Image.Path)"
    }
    $pages = [int]((($adrp -shr 5) -band 0x7ffff) * 4 + (($adrp -shr 29) -band 3))
    if ($pages -ge 0x100000) { $pages -= 0x200000 }
    $address = [long]$Image.Start + $pc - $Image.Offset
    $va = $address - ($address % 4096) + 4096L * $pages + 16 * (($ldr -shr 10) -band 4095)
    if ($va -lt $Image.DataStart -or $va + 16 -gt $Image.DataStart + $Image.DataSize) {
        throw "SIMD constant outside .rdata in $($Image.Path)"
    }
    return [int]($Image.DataOffset + ($va - $Image.DataStart))
}

function Get-VectorTable($Image) {
    $addresses = [Collections.Generic.List[long]]::new()
    $words = foreach ($pair in @(
        @(0x30,0x34,0), @(0x38,0x48,0), @(0x4c,0x50,2),
        @(0x54,0x58,3), @(0x5c,0x60,4), @(0x64,0x68,5)
    )) {
        $offset = Get-VectorOffset $Image $pair[0] $pair[1] $pair[2]
        $addresses.Add([long]$Image.DataStart + ($offset - $Image.DataOffset))
        foreach ($delta in 0,4,8,12) { [BitConverter]::ToUInt32($Image.Bytes, $offset + $delta) }
    }
    # The instruction replay maps these six vectors as one 96-byte pool.
    for ($i = 0; $i -lt $addresses.Count; $i++) {
        if ($addresses[$i] -ne $addresses[0] + 16 * $i -or $addresses[$i] % 16) {
            throw "Unexpected SIMD table layout in $($Image.Path)"
        }
    }
    return @{ Base = $addresses[0]; Addresses = $addresses -join ' '; Words = $words -join ', ' }
}
