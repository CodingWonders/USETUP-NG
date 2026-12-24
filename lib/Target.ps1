# Target: a new VHD, or a volume that is already there. A target is a hashtable with Root, FileSystem, Disk and Partition

function Assert-NewVhd([string]$Path, [bool]$Force) {
    # Checks the path of a VHD that is going to be made, and returns it in full
    $Path = Resolve-FullPath $Path
    if ([IO.Path]::GetExtension($Path) -notin '.vhd', '.vhdx') { throw 'VhdPath has to end in .vhd or .vhdx' }
    if (Test-Path -LiteralPath $Path) {
        if (-not $Force) { throw "$Path already exists. Use -Force to replace it" }
        if ((Get-DiskImage -ImagePath $Path).Attached) { throw "$Path is attached. Detach it first" }
    }
    return $Path
}

function New-VhdTarget([string]$Path, [long]$Size, [hashtable]$Target) {
    # Makes the VHD and fills $Target. Vhd is there as soon as it is mounted, so that Close-Target can dismount it
    if (Test-Path -LiteralPath $Path) { Write-DebugLog "Deleting the old $Path"; Remove-Item -LiteralPath $Path -Force -Confirm:$false }
    New-VHD -Path $Path -SizeBytes $Size -Dynamic -Confirm:$false | Out-Null
    $disk = Mount-VHD -Path $Path -Passthru -Confirm:$false | Get-Disk
    $Target.Vhd = $Path
    Initialize-Disk -Number $disk.Number -PartitionStyle MBR -Confirm:$false
    $part = New-Partition -DiskNumber $disk.Number -UseMaximumSize -MbrType IFS -AssignDriveLetter
    Format-Volume -Partition $part -FileSystem NTFS -NewFileSystemLabel 'Windows' -Confirm:$false | Out-Null
    # Read again: the disk had no signature before Initialize-Disk, and MountedDevices needs it
    $Target.Disk = Get-Disk -Number $disk.Number
    $Target.Partition = Get-Partition -DiskNumber $disk.Number -PartitionNumber $part.PartitionNumber
    $Target.Root = "$($Target.Partition.DriveLetter):\"
    $Target.FileSystem = 'NTFS'
}

function Test-LogicalDrive($Partition) {
    # Logical drives are inside the extended partition of the disk (type 05 or 0F)
    $extended = Get-Partition -DiskNumber $Partition.DiskNumber | Where-Object { $_.MbrType -in 5, 15 -and $Partition.Offset -gt $_.Offset -and $Partition.Offset -lt $_.Offset + $_.Size }
    return [bool]$extended
}

function Get-VolumeTarget([string]$Drive, [string]$WindowsFolder, [string]$CdFolder, [bool]$Force, [bool]$NoBoot) {
    # An existing volume, once it is known that Windows can go there. $CdFolder is empty if the CD is not going to be copied
    $letter = $Drive.Substring(0, 1).ToUpperInvariant()
    $root = "${letter}:\"
    $part = Get-Partition -DriveLetter $letter
    $disk = Get-Disk -Number $part.DiskNumber
    $fileSystem = (Get-Volume -DriveLetter $letter).FileSystem
    if ($disk.PartitionStyle -ne 'MBR') { throw "$root is on a $($disk.PartitionStyle) disk. Windows NT 5.x only starts from MBR disks" }
    if ($disk.IsSystem -or $disk.IsBoot -or $part.IsBoot -or $part.IsSystem) { throw "$root is on the disk this computer starts from" }
    # Only a primary partition can be the active one, and that is set after the MBR has been replaced
    if (-not $NoBoot -and (Test-LogicalDrive $part)) { throw "$root is a logical drive, and only a primary partition can be made active. Use a primary partition, or -NoBoot and write the boot files with another tool" }
    if ($fileSystem -notin 'NTFS', 'FAT32') { throw "$root is $fileSystem. It has to be NTFS or FAT32" }
    if ((Test-Path -LiteralPath (Join-Path $root $WindowsFolder)) -and -not $Force) { throw "$root$WindowsFolder already exists. Use -Force to install over it" }
    if ($CdFolder -and (Test-Path -LiteralPath "$root$CdFolder") -and -not $Force) { throw "$root$CdFolder already exists. Use -Force to copy the setup CD over it, or -NoCdCopy" }
    return @{ Root = $root; FileSystem = $fileSystem; Disk = $disk; Partition = $part }
}

function Assert-FreeSpace([hashtable]$Target, $Sif, [long]$CdSize, [bool]$Force) {
    # The media says how much the Windows folder takes, in KB, for each cluster size: WinDirSpace512, WinDirSpace4K...
    $volume = Get-Volume -DriveLetter $Target.Root[0]
    $cluster = $volume.AllocationUnitSize
    $name = "WinDirSpace$(if ($cluster -lt 1KB) { $cluster } else { "$($cluster / 1KB)K" })"
    $windowsSize = if ("$(Get-SifValue $Sif 'diskspacerequirements' $name)" -match '^\d+') { [long]$Matches[0] * 1KB } else { 0 }
    if (-not $windowsSize) { Write-DebugLog "The media has no ${name}: only the copy of the CD counts for the free space" }
    $needed = $windowsSize + $CdSize
    Write-DebugLog "Free space of $($Target.Root): $($volume.SizeRemaining) bytes. Needed: $windowsSize for Windows and $CdSize for the copy of the CD"
    if ($volume.SizeRemaining -ge $needed) { return }
    $text = '{0} has {1:N0} MB free, and the installation needs about {2:N0} MB' -f $Target.Root, [math]::Floor($volume.SizeRemaining / 1MB), [math]::Ceiling($needed / 1MB)
    # With -Force, files that are already there may be replaced, which needs less space than this
    if ($Force) { Write-Warning $text } else { throw "$text. Free some space$(if ($CdSize -and $volume.SizeRemaining -ge $windowsSize) { ', or use -NoCdCopy to leave out the copy of the CD' })" }
}

function Close-Target([hashtable]$Target) {
    if ($Target.Vhd) { Write-DebugLog "Dismounting $($Target.Vhd)"; Dismount-VHD -Path $Target.Vhd -Confirm:$false }
}
