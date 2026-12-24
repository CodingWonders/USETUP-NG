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

function Get-VolumeTarget([string]$Drive, [string]$WindowsFolder, [string]$CdFolder, [bool]$Force) {
    # An existing volume, once it is known that Windows can go there. $CdFolder is empty if the CD is not going to be copied
    $letter = $Drive.Substring(0, 1).ToUpperInvariant()
    $root = "${letter}:\"
    $part = Get-Partition -DriveLetter $letter
    $disk = Get-Disk -Number $part.DiskNumber
    $fileSystem = (Get-Volume -DriveLetter $letter).FileSystem
    if ($disk.PartitionStyle -ne 'MBR') { throw "$root is on a $($disk.PartitionStyle) disk. Windows NT 5.x only starts from MBR disks" }
    if ($disk.IsSystem -or $disk.IsBoot -or $part.IsBoot -or $part.IsSystem) { throw "$root is on the disk this computer starts from" }
    if ($fileSystem -notin 'NTFS', 'FAT32') { throw "$root is $fileSystem. It has to be NTFS or FAT32" }
    if ((Test-Path -LiteralPath (Join-Path $root $WindowsFolder)) -and -not $Force) { throw "$root$WindowsFolder already exists. Use -Force to install over it" }
    if ($CdFolder -and (Test-Path -LiteralPath "$root$CdFolder") -and -not $Force) { throw "$root$CdFolder already exists. Use -Force to copy the setup CD over it, or -NoCdCopy" }
    return @{ Root = $root; FileSystem = $fileSystem; Disk = $disk; Partition = $part }
}

function Close-Target([hashtable]$Target) {
    if ($Target.Vhd) { Write-DebugLog "Dismounting $($Target.Vhd)"; Dismount-VHD -Path $Target.Vhd -Confirm:$false }
}
