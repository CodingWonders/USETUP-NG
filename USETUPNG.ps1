<#
.SYNOPSIS
    Installs Windows 2000, XP or Server 2003 (x86 or x64) offline, doing the work of text-mode setup without running it.
.DESCRIPTION
    Reads TXTSETUP.SIF from the setup media and does what text-mode setup would: copies the files, builds the registry
    hives from the HIVE*.INF files, enables the boot drivers and writes $winnt$.inf. The first boot continues in GUI setup,
    which reads the rest from a copy of the setup CD in the hidden folder CD of the partition. Version, folder names, cabinets, code pages and file lists come from the media.
.PARAMETER Source
    A setup ISO, the root of a setup CD (or a copy of it), or its I386 folder. For x64, its AMD64 folder, which needs the
    I386 folder next to it.
.PARAMETER VhdPath
    VHD to create, with one active NTFS partition. An existing file is only replaced with -Force.
.PARAMETER TargetDrive
    Installs to an existing NTFS or FAT32 volume (for example, X:) instead. The volume is never formatted.
.PARAMETER WindowsFolder
    Windows folder. By default, the one the media uses (WINNT or WINDOWS).
.PARAMETER ComputerType
    HAL to install, as named in the [hal] section. -ListOptions shows the ones on the media.
.PARAMETER BootDrivers
    Storage drivers to start at boot, as named in TXTSETUP.SIF. The defaults suit IDE disks, including the ones of
    Hyper-V Gen1, VirtualBox and VMware machines. For a SCSI disk, add its driver (for example, symc8xx).
.PARAMETER AnswerFile
    WINNT.SIF or UNATTEND.TXT to run GUI setup unattended. Its [Data] keys win over the ones this script writes.
.PARAMETER Unattended
    Writes the answers for a GUI setup without questions, which means that you accept the licence of Windows. Windows
    restarts once more after setup to log on as the new user.
.PARAMETER UserName
    With -Unattended: the administrator account to create, without a password. The Administrator account has none either.
    The name can only have characters of the language of the media.
.PARAMETER ComputerName
    With -Unattended: the computer name. By default, USETUPNG- and a random number.
.PARAMETER ProductKey
    With -Unattended: the product key. Only XP with SP3 can be installed without one, if it is not volume licence media.
.PARAMETER Resolution
    With -Unattended: the screen resolution (for example, 640x480). By default, Windows chooses.
.PARAMETER NoCdCopy
    Does not copy the setup CD to the partition, which saves its size. GUI setup then needs the CD in the drive.
.PARAMETER SkipPatches
    Names of patches in the patches folder to leave out. -ListOptions shows the ones for the media.
.PARAMETER AddPatches
    Names of optional patches to use. They are not used without this. -ListOptions shows the ones for the media.
.PARAMETER NoBoot
    Writes no boot sector, loader files or BOOT.INI, and leaves the partition as it is (a new VHD gets no active partition).
.PARAMETER RDisk
    Disk number for BOOT.INI, as the BIOS of the target computer orders the disks.
.PARAMETER WorkFolder
    Folder for the expanded setup files and the logs. By default, a new folder in TEMP, removed at the end unless -KeepWork is given.
.PARAMETER ListOptions
    Shows the version, computer types and storage drivers of the media, and does nothing else. Needs no elevation.
.PARAMETER DebugLog
    Shows everything the script does, in magenta: each file and where it goes, each registry value, the answers and the time of each step.
    Product keys and passwords are hidden.
.EXAMPLE
    .\USETUPNG.ps1 -Source D:\xp.iso -VhdPath D:\vm\xp.vhd
.EXAMPLE
    .\USETUPNG.ps1 -Source E:\ -TargetDrive X: -BootDrivers atapi, pciide, intelide, symc8xx -AnswerFile .\winnt.sif
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High', DefaultParameterSetName = 'Vhd')]
param(
    [Parameter(Mandatory, Position = 0)][string]$Source,
    [Parameter(Mandatory, ParameterSetName = 'Vhd')][string]$VhdPath,
    [Parameter(ParameterSetName = 'Vhd')][ValidateRange(1GB, 127GB)][long]$VhdSize = 8GB,
    [Parameter(Mandatory, ParameterSetName = 'Volume')][ValidatePattern('^[A-Za-z]:?\\?$')][string]$TargetDrive,
    [Parameter(Mandatory, ParameterSetName = 'List')][switch]$ListOptions,
    [ValidatePattern('^[^\\/:*?"<>| ]*$')][string]$WindowsFolder,
    [string]$ComputerType = 'acpiapic_up',
    [string[]]$BootDrivers = @('atapi', 'pciide', 'intelide'),
    [string]$AnswerFile,
    [switch]$Unattended,
    [ValidatePattern('^[^\\/:*?"<>|\[\];=,+@]{1,20}$')][string]$UserName = 'User',
    [ValidatePattern('^[A-Za-z0-9-]{1,15}$')][string]$ComputerName = "USETUPNG-$(Get-Random -Minimum 1000 -Maximum 1000000)",
    [ValidatePattern('^([A-Za-z0-9]{5}-){4}[A-Za-z0-9]{5}$')][string]$ProductKey,
    [ValidatePattern('^\d+x\d+$')][string]$Resolution,
    [switch]$NoCdCopy,
    [string[]]$SkipPatches,
    [string[]]$AddPatches,
    [switch]$NoBoot,
    [ValidateRange(0, 7)][int]$RDisk = 0,
    [string]$WorkFolder,
    [switch]$KeepWork,
    [switch]$Force,
    [switch]$DebugLog
)
Write-Host 'USETUPNG -- (c) CodingWonders Software'
Write-Host ''
foreach ($module in 'Common', 'Media', 'Patches', 'Target', 'Files', 'Registry', 'Answers', 'Boot') { . "$PSScriptRoot\lib\$module.ps1" }
$clock = [Diagnostics.Stopwatch]::StartNew()

function Write-Step([string]$Text) {
    Write-Host "=== $Text" -ForegroundColor Cyan
    Write-DebugLog "$($clock.Elapsed.ToString('mm\:ss\.f')) since the start"
}

# Folder of the partition for the copy of the setup CD
$cdFolder = 'CD'
$media = @{}; $target = @{}; $work = $null; $done = $false
try {
    Write-DebugLog "PowerShell $($PSVersionTable.PSVersion), Windows $([Environment]::OSVersion.Version)"
    foreach ($p in $PSBoundParameters.GetEnumerator()) { Write-DebugLog "-$($p.Key) $(if ($p.Key -eq 'ProductKey') { '(hidden)' } else { $p.Value -join ', ' })" }

    # ---- Media
    Open-SetupMedia $Source $media
    # What the patches know about this installation. The folders are added when they exist
    $setup = @{
        Version = "$($media.Major).$($media.Minor)"; ServicePack = $media.ServicePack; Architecture = $media.Architecture; ProductType = $media.ProductType; Sif = $media.Sif; Ansi = $media.Ansi
        ComputerType = $ComputerType; WindowsFolder = $WindowsFolder; Unattended = $Unattended -or $ListOptions; CdCopy = -not $NoCdCopy
    }
    $patches = @(Import-SetupPatches (Join-Path $PSScriptRoot 'patches') $setup $SkipPatches $AddPatches -AllOptional:$ListOptions)
    if ($ListOptions) { Show-MediaOptions $media $patches; return }

    # ---- Everything that can be wrong is checked before anything is changed
    Assert-Administrator
    $hardware = Get-SetupHardware $media.Sif $ComputerType $BootDrivers
    if ($AnswerFile) { $AnswerFile = (Resolve-Path -LiteralPath $AnswerFile).ProviderPath }
    if ($Unattended) {
        if ($AnswerFile) { throw 'Use -AnswerFile or -Unattended, not both' }
        $setupKey = Get-SetupKey $media.Folder $media.Sif $ProductKey
        # A letter that the code page does not have would become another one, or a question mark
        if (-not $media.Ansi.GetString($media.Ansi.GetBytes($UserName)).Equals($UserName)) { throw "The user name $UserName has characters that this media cannot store (code page $($media.Ansi.CodePage)). Give another one with -UserName" }
    } elseif ($UserName -ne 'User' -or $ProductKey -or $Resolution -or $PSBoundParameters.ContainsKey('ComputerName')) {
        throw '-UserName, -ComputerName, -ProductKey and -Resolution need -Unattended'
    }
    if (-not $WindowsFolder) { $WindowsFolder = (Get-SifValue $media.Sif 'setupdata' 'DefaultPath').Trim('\') }
    if (-not $WindowsFolder) { throw 'The media does not name a default Windows folder. Give one with -WindowsFolder' }
    Write-DebugLog "Computer type ${ComputerType}: $($hardware.HalLine)"
    foreach ($d in $BootDrivers) { Write-DebugLog "Boot driver ${d}: $(Get-DriverLine $media.Sif $d | Select-Object -First 1)" }
    if (-not $hardware.Acpi -and $ComputerType -ne 'e_isa_up') { Write-Warning "$ComputerType is not an ACPI computer type. Of those, only e_isa_up has been tested, with Windows 2000" }
    if (-not $NoBoot -and -not (Get-Command bootsect.exe -ErrorAction SilentlyContinue)) { throw 'bootsect.exe was not found. Use -NoBoot and write the boot sector with another tool' }

    if ($PSCmdlet.ParameterSetName -eq 'Vhd') {
        $VhdPath = Assert-NewVhd $VhdPath $Force
        # A new VHD needs no confirmation, but -WhatIf has to stop here
        if ($WhatIfPreference) { [void]$PSCmdlet.ShouldProcess($VhdPath, "Create the VHD and install $($media.Label)"); return }
    } else {
        $target = Get-VolumeTarget $TargetDrive $WindowsFolder $(if (-not $NoCdCopy) { $cdFolder }) $Force
        $what = "disk $($target.Disk.Number) ($($target.Disk.FriendlyName)), partition $($target.Partition.PartitionNumber)"
        $action = if ($NoBoot) { "Install $($media.Label)" } else { "Install $($media.Label), replace the MBR and boot sector, and make the partition active" }
        if (-not $PSCmdlet.ShouldProcess("$($target.Root) on $what", $action)) { return }
    }

    # ---- Work folder and target
    $work = New-WorkFolder $WorkFolder
    if ($PSCmdlet.ParameterSetName -eq 'Vhd') {
        Write-Step "Creating $VhdPath"
        New-VhdTarget $VhdPath $VhdSize $target
    }
    $windows = Join-Path $target.Root $WindowsFolder
    $setup.WindowsFolder = $WindowsFolder; $setup.Windows = $windows; $setup.System32 = Join-Path $windows 'system32'; $setup.Staging = $work.Staging
    Write-Host "Installing to $windows"
    Write-Host "Patches: $(if ($patches) { $patches.Name -join ', ' } else { 'none' })"
    Write-DebugLog "Disk $($target.Disk.Number), signature $('{0:X8}' -f $target.Disk.Signature), partition $($target.Partition.PartitionNumber) at offset $($target.Partition.Offset), $($target.Partition.Size) bytes, $($target.FileSystem)"

    # ---- Files
    Write-Step "Copying and expanding $($media.Folder)"
    Expand-SetupMedia $media $work
    $disks = Get-SourceDisks $media $work.Dir32
    $files = Get-FileList $media $work $hardware $windows $disks.Dirs
    Write-Step "Placing the files in $windows"
    Copy-FileList $files $media $work $windows $disks.Dirs

    # ---- Registry
    Write-Step 'Building the registry hives'
    New-SetupHives $media $work $target $hardware $RDisk $patches $setup

    # ---- Answers and the copy of the CD
    if ($Unattended) {
        Write-Step "Writing the answers for GUI setup: computer $ComputerName, user $UserName"
        $AnswerFile = Join-Path $work.Folder 'winnt.sif'
        $extraLines = @(foreach ($p in $patches) { if ($p.Answers) { & $p.Answers $setup } })
        Write-UnattendedAnswers $AnswerFile $setupKey $UserName $ComputerName $Resolution $WindowsFolder (Join-Path $work.Staging 'HIVESFT.INF') $extraLines $media.Server $media.Ansi
        Write-FirstLogonScript (Join-Path $setup.System32 'usetupng.vbs') $UserName $patches $media.Ansi
    }
    if ($NoCdCopy) { $setupSource = '\device\cdrom0\' }
    else {
        Write-Step "Copying the setup CD to $($target.Root)$cdFolder"
        Copy-SetupCd $work.Log $media.Root $media.Folders $media.MainFolder (Join-Path $target.Root $cdFolder) $disks.Tags
        $setupSource = "\device\harddisk$RDisk\partition$($target.Partition.PartitionNumber)\$cdFolder"
    }
    Write-SetupAnswers (Join-Path $setup.System32 '$winnt$.inf') $AnswerFile $setupSource $media.ProductType

    # ---- Boot
    if (-not $NoBoot) {
        Write-Step 'Making the partition bootable'
        Install-BootFiles $media $work $target $WindowsFolder $RDisk
    }
    Write-Host "Kernel present: $(Test-Path (Join-Path $setup.System32 'ntoskrnl.exe')); files installed: $((Get-ChildItem $windows -Recurse -File -Force).Count)"
    $done = $true
} finally {
    Close-Target $target
    Close-SetupMedia $media
    Remove-WorkFolder $work ($done -and -not $KeepWork)
}
Write-DebugLog "Finished in $($clock.Elapsed.ToString('mm\:ss'))"
Write-Host "=== $($media.Label) installed. Start it$(if ($NoCdCopy) { ' with the setup CD in the drive' }) to continue in GUI setup" -ForegroundColor Green
