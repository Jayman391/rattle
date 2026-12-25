# Trusted PE32+ extraction for the small compiler. No loading a DLL, calling
# into the file, resolving symbols on the host or depending on debug symbols.
function Read-Arm64Image([byte[]]$Bytes) {
    $pe = [long][BitConverter]::ToUInt32($Bytes,60)
    if ([BitConverter]::ToUInt16($Bytes,0) -ne 0x5a4d -or $pe + 264 -gt $Bytes.Length -or
        [BitConverter]::ToUInt32($Bytes,$pe) -ne 0x4550 -or
        [BitConverter]::ToUInt16($Bytes,$pe+4) -ne 0xaa64 -or
        [BitConverter]::ToUInt16($Bytes,$pe+20) -ne 240 -or
        [BitConverter]::ToUInt16($Bytes,$pe+24) -ne 0x20b) {
        throw 'Expected an ARM64 PE32+ executable.'
    }
    $base = [BitConverter]::ToUInt64($Bytes,$pe+48)
    $entry = [BitConverter]::ToUInt32($Bytes,$pe+40)
    $imports = [long][BitConverter]::ToUInt32($Bytes,$pe+144)
    $count = [BitConverter]::ToUInt16($Bytes,$pe+6)
    if ($pe+264+40*$count -gt $Bytes.Length -or $base -lt 0x200000 -or
        $base -gt 0x0000ffff00000000L -or $base % 4096) { throw 'Unsupported image layout.' }
    $sections = @{}
    for ($i=0; $i -lt $count; $i++) {
        $p = $pe+264+40*$i
        $name = [Text.Encoding]::ASCII.GetString($Bytes,$p,8).TrimEnd([char]0)
        if ($name -notin '.text','.rdata') { continue }
        $rva = [long][BitConverter]::ToUInt32($Bytes,$p+12)
        $size = [long][BitConverter]::ToUInt32($Bytes,$p+8)
        $raw = [long][BitConverter]::ToUInt32($Bytes,$p+20)
        if ($sections.ContainsKey($name) -or !$size -or $rva % 4096 -or
            $size -gt [BitConverter]::ToUInt32($Bytes,$p+16) -or
            $raw+$size -gt $Bytes.Length -or $rva+$size -gt [uint32]::MaxValue) {
            throw "Unsupported $name section."
        }
        $sections[$name] = @{RVA=$rva; Size=$size; Raw=$raw}
    }
    $text = $sections['.text']
    $ro = $sections['.rdata']
    if (!$text -or $entry -ne $text.RVA -or $text.Size % 4 -or
        ($ro -and $text.RVA+$text.Size -gt $ro.RVA)) { throw 'Expected entry at the start of .text.' }
    $slots = @{GetStdHandle=0; WriteFile=0; ExitProcess=0}
    function Get-RawOffset([long]$Address,[int]$Size) {
        if (!$ro -or $Address -lt $ro.RVA -or $Address -gt $ro.RVA+$ro.Size-$Size) {
            throw 'Import outside .rdata.'
        }
        [int]($ro.Raw+$Address-$ro.RVA)
    }
    function Get-ImportName([long]$Address) {
        $pos = Get-RawOffset $Address 1
        $end = [Array]::IndexOf($Bytes,[byte]0,$pos,[int]($ro.Size+$ro.Raw-$pos))
        if ($end -lt 0) { throw 'Unterminated import name.' }
        [Text.Encoding]::ASCII.GetString($Bytes,$pos,$end-$pos)
    }
    if ($imports) {
        $d = Get-RawOffset $imports 40
        $lookup = [long][BitConverter]::ToUInt32($Bytes,$d)
        $iat = [long][BitConverter]::ToUInt32($Bytes,$d+16)
        $dll = Get-ImportName ([BitConverter]::ToUInt32($Bytes,$d+12))
        if ($dll -ine 'kernel32.dll' -or ($Bytes[($d+20)..($d+39)] -ne 0)) {
            throw 'Only one KERNEL32 import descriptor is supported.'
        }
        $p = Get-RawOffset $lookup 32
        $null = Get-RawOffset $iat 32
        for ($i=0; $i -lt 3; $i++) {
            $nameRva = [BitConverter]::ToUInt64($Bytes,$p+8*$i)
            if ($nameRva -gt [uint32]::MaxValue) { throw 'Unsupported ordinal import.' }
            $name = Get-ImportName ($nameRva+2)
            if ($name -cnotin $slots.Keys -or $slots[$name]) { throw "Unsupported or repeated import $name." }
            $slots[$name] = $base+$iat+8*$i
        }
        if ([BitConverter]::ToUInt64($Bytes,$p+24)) { throw 'Unexpected additional import.' }
    }
    $contents = '[]'
    $start = $size = 0
    if ($ro) {
        $start = $base+$ro.RVA
        $size = $ro.Size
        $aligned = [byte[]]::new($size+7)
        [Array]::Copy($Bytes,$ro.Raw,$aligned,0,$size)
        $items = for($i=0; $i -lt $size; $i+=8) { [BitConverter]::ToUInt64($aligned,$i) }
        $contents = "[ $($items -join ', ') ]"
    }
    $words = for($i=0; $i -lt $text.Size; $i+=4) { [BitConverter]::ToUInt32($Bytes,$text.Raw+$i) }
    @"
record { base = $($base+$entry); code = [ $($words -join ', ') ];
    rdata = $start; size = $size; contents = $contents;
    handle = $($slots.GetStdHandle); write_slot = $($slots.WriteFile); exit = $($slots.ExitProcess) }
"@
}
