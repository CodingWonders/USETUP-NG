# Boot: loader files, BOOT.INI, boot sector and active partition

function Install-BootFiles([hashtable]$Media, [hashtable]$Work, [hashtable]$Target, [string]$WindowsFolder, [int]$RDisk) {
    $part = $Target.Partition; $root = $Target.Root
    $arcPath = "multi(0)disk(0)rdisk($RDisk)partition($($part.PartitionNumber))\$WindowsFolder"
    # Data execution prevention: XP has it since SP2, and 5.2 since SP1. Servers use it for all programs
    $noExecute = if (($Media.Minor -eq '1' -and $Media.ServicePack -ge 2) -or ($Media.Minor -eq '2' -and $Media.ServicePack -ge 1)) { " /noexecute=$(if ($Media.Server) { 'optout' } else { 'optin' })" } else { '' }
    $bootIni = @('[boot loader]', 'timeout=5', "default=$arcPath", '[operating systems]', "$arcPath=`"$($Media.Label)`"$noExecute /fastdetect")
    foreach ($n in 'NTLDR', 'NTDETECT.COM', 'BOOTFONT.BIN', 'BOOT.INI') {
        $to = Join-Path $root $n
        # On x64 media, the loader is among the 32-bit files
        $from = @($Work.Staging, (Join-Path $Work.Staging $Work.Dir32)) | ForEach-Object { Join-Path $_ $n } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if (Test-Path -LiteralPath $to) { [IO.File]::SetAttributes($to, [IO.FileAttributes]::Normal) }
        if ($n -eq 'BOOT.INI') { [IO.File]::WriteAllLines($to, [string[]]$bootIni, $Media.Oem) }
        elseif ($from) { [IO.File]::Copy($from, $to, $true) }
        elseif ($n -eq 'BOOTFONT.BIN') { continue }
        else { throw "$n was not found on the media" }
        [IO.File]::SetAttributes($to, [IO.FileAttributes]'Hidden, System, ReadOnly')
        Write-DebugLog "Wrote $to"
    }
    foreach ($l in $bootIni) { Write-DebugLog "  BOOT.INI: $l" }
    Write-DebugLog "bootsect.exe /nt52 $($root.TrimEnd('\')) /mbr"
    bootsect.exe /nt52 $root.TrimEnd('\') /mbr | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "bootsect failed with exit code $LASTEXITCODE" }
    Set-Partition -DiskNumber $Target.Disk.Number -PartitionNumber $part.PartitionNumber -IsActive $true -Confirm:$false
    Write-DebugLog "Partition $($part.PartitionNumber) of disk $($Target.Disk.Number) is active"
}
