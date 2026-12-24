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
    .\Install-NT5.ps1 -Source D:\xp.iso -VhdPath D:\vm\xp.vhd
.EXAMPLE
    .\Install-NT5.ps1 -Source E:\ -TargetDrive X: -BootDrivers atapi, pciide, intelide, symc8xx -AnswerFile .\winnt.sif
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
. "$PSScriptRoot\lib\Common.ps1"
$clock = [Diagnostics.Stopwatch]::StartNew()

function Write-Step([string]$Text) {
    Write-Host "=== $Text" -ForegroundColor Cyan
    Write-DebugLog "$($clock.Elapsed.ToString('mm\:ss\.f')) since the start"
}

function Invoke-Expand([string[]]$Arguments, [string]$What) {
    # By full path: Git and MSYS2 have another expand on the PATH
    $expand = Join-Path $env:SystemRoot 'System32\expand.exe'
    Write-DebugLog "$expand $Arguments"
    & $expand @Arguments | ForEach-Object { if ($DebugLog -and "$_".Trim()) { Write-DebugLog "expand: $_" } }
    if ($LASTEXITCODE -ne 0) { throw "expand failed with exit code $LASTEXITCODE for $What" }
}

function Invoke-Robocopy([string]$Src, [string]$Dst, [string[]]$Names, [string[]]$Extra) {
    # With -DebugLog, every file and folder is listed
    if ($DebugLog) { $Extra = @($Extra | Where-Object { $_ -notin '/NFL', '/NDL' }) }
    # One thread for each processor. Robocopy takes from 1 to 128
    $threads = [Math]::Max(1, [Math]::Min(128, [int]$env:NUMBER_OF_PROCESSORS))
    $rcArgs = @($Src, $Dst) + $Names + $Extra + @('/R:1', '/W:1', '/NP', "/MT:$threads")
    Write-DebugLog "robocopy $rcArgs"
    robocopy @rcArgs | Tee-Object -FilePath $roboLog -Append | Out-Host
    if ($LASTEXITCODE -ge 8) { throw "robocopy failed with exit code $LASTEXITCODE ($Src -> $Dst)" }
}

function Get-SifNames($Sif, [string[]]$Sections) {
    foreach ($s in $Sections) { foreach ($l in $Sif[$s]) { if ($l -match '^([^=\s]+)\s*=') { $Matches[1] } } }
}

function Copy-ExpandedMedia([string]$From, [string]$To) {
    # A folder of the media with its subfolders. Compressed files are expanded, and get their long name
    Invoke-Robocopy $From $To @('*.*') @('/E', '/XF', '*_', '/A-:R', '/NFL', '/NDL')
    foreach ($dir in (Get-ChildItem -LiteralPath $From -Recurse -File -Filter '*_' | Select-Object -ExpandProperty DirectoryName -Unique)) {
        $dest = Join-Path $To $dir.Substring($From.Length).TrimStart('\')
        New-Item -ItemType Directory -Force $dest | Out-Null
        Invoke-Expand @('-r', (Join-Path $dir '*_'), $dest) $dir
        Write-Host "Expanded $dir"
        # Several files can have the same long name inside, and the last one wins. Server 2003 has five that way: DPCDLL.DL_
        # and its variants for other editions. Those are expanded again, each one to the name that it has on the media
        $clashes = Get-ChildItem -LiteralPath $dir -File -Filter '*_' | Select-Object FullName, Name, @{ n = 'Long'; e = { Get-CabinetFileName $_.FullName } } | Where-Object Long | Group-Object Long | Where-Object Count -gt 1
        foreach ($c in $clashes) {
            Write-Host "Files that share the name $($c.Name): $($c.Group.Name -join ', ')"
            Remove-Item -LiteralPath (Join-Path $dest $c.Name) -Force -Confirm:$false
            foreach ($f in $c.Group) { Invoke-Expand @($f.FullName, (Join-Path $dest ($f.Name.TrimEnd('_') + $c.Name.Substring($c.Name.Length - 1)))) $f.FullName }
        }
    }
}

function Copy-SetupCd([string]$CdRoot, [string[]]$Folders, [string]$Dst, [string[]]$Tags) {
    # The whole CD, or only its setup folders if that is all the source has. Files lose the read-only attribute of a CD
    New-Item -ItemType Directory -Force $Dst | Out-Null
    $quiet = @('/E', '/A-:R', '/NFL', '/NDL')
    # No backslash at the end, except for a drive: Windows PowerShell passes "C:\my cd\" to robocopy with a wrong quote
    $CdRoot = $CdRoot.TrimEnd('\') -replace ':$', ':\'
    if ($CdRoot -ne $Folders[0]) {
        Invoke-Robocopy $CdRoot $Dst @('*.*') ($quiet + @('/XD', 'System Volume Information', '$RECYCLE.BIN'))
    } else {
        Invoke-Robocopy $Folders[0] (Join-Path $Dst $mainFolder) @('*.*') $quiet
        if ($Folders.Count -gt 1) { Invoke-Robocopy $Folders[1] (Join-Path $Dst 'I386') @('*.*') $quiet }
    }
    # Setup knows its CD by these files in the root, and only looks at their names
    foreach ($t in $Tags) {
        $to = Join-Path $Dst $t
        if (-not (Test-Path -LiteralPath $to)) { Write-DebugLog "The source has no $t, which marks the setup CD: making an empty one"; [IO.File]::WriteAllBytes($to, [byte[]]@()) }
    }
    [IO.File]::SetAttributes($Dst, [IO.FileAttributes]'Directory, Hidden')
}

function Write-SetupAnswers([string]$Path, [string]$AnswerFile, [string]$SourcePath) {
    # $winnt$.inf tells GUI setup how text-mode setup ran. Without it, GUI setup stops with "Internal Setup data
    # structures are corrupted". The sections of the answer file are carried over, as text-mode setup does
    # From sourcepath, GUI setup makes the drive letter and folder that Windows keeps as its installation source. It
    # deletes that folder at the end only if msdosinitiated is yes
    $data = [ordered]@{
        msdosinitiated = 'no'; floppylessbootpath = 'no'; producttype = $script:productType; standardserverupgrade = 'no'
        winntupgrade = 'no'; win9xupgrade = 'no'; win31upgrade = 'no'; sourcepath = $SourcePath
        unattendedinstall = $(if ($AnswerFile) { 'yes' } else { 'no' })
    }
    $rest = New-Object System.Collections.Generic.List[string]
    $inData = $false
    if ($AnswerFile) {
        foreach ($l in (Read-AnsiLines $AnswerFile)) {
            if ($l -match '^\s*\[(.+)\]') { $inData = $Matches[1].Trim() -eq 'data'; if ($inData) { continue } }
            if (-not $inData) { $rest.Add($l) }
            elseif ($l -match '^\s*([^;=\s]+)\s*=\s*(.*)$') { $data[$Matches[1].ToLowerInvariant()] = $Matches[2].Trim().Trim('"') }
        }
        # GUI setup reads this one from [data], where text-mode setup puts it
        $switch = Get-SifValue (Get-SifSections ([string[]]$rest)) 'unattended' 'UnattendSwitch'
        if ($switch -and -not $data.Contains('unattendswitch')) { $data['unattendswitch'] = $switch.Trim('"') }
    }
    $lines = @('[data]') + @($data.Keys | ForEach-Object { '{0}="{1}"' -f $_, $data[$_] }) + '' + $rest
    Write-DebugLog "Writing $Path"
    foreach ($l in $lines) { Write-DebugLog "  $(Hide-Secret $l)" }
    [IO.File]::WriteAllLines($Path, [string[]]$lines, [Text.Encoding]::GetEncoding(28591))
}

$cdFolder = 'CD'
$iso = $null; $isoFolder = $null; $mountedVhd = $false; $ownWork = $false; $done = $false
try {
    Write-DebugLog "PowerShell $($PSVersionTable.PSVersion), Windows $([Environment]::OSVersion.Version)"
    foreach ($p in $PSBoundParameters.GetEnumerator()) { Write-DebugLog "-$($p.Key) $(if ($p.Key -eq 'ProductKey') { '(hidden)' } else { $p.Value -join ', ' })" }
    # ---- Source
    $Source = (Resolve-Path -LiteralPath $Source).ProviderPath
    if (Test-Path -LiteralPath $Source -PathType Leaf) {
        $iso = $Source
        try { $sourceRoot = Mount-SetupIso $Source }
        catch {
            Write-Warning "$_"
            $isoFolder = Join-Path ([IO.Path]::GetTempPath()) ('nt5iso_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
            Expand-SetupIso $Source $isoFolder
            $sourceRoot = $isoFolder
        }
    } else { $sourceRoot = $Source }
    # An x64 CD has an I386 folder too, for the 32-bit files, but only AMD64 has TXTSETUP.SIF
    $src = @($sourceRoot, (Join-Path $sourceRoot 'AMD64'), (Join-Path $sourceRoot 'I386')) | Where-Object { Test-Path -LiteralPath (Join-Path $_ 'TXTSETUP.SIF') } | Select-Object -First 1
    if (-not $src) { throw "TXTSETUP.SIF was not found in $sourceRoot or its I386 or AMD64 folder: this is not x86 or x64 setup media of Windows 2000, XP or Server 2003" }
    $src = $src.TrimEnd('\')
    $sif = Get-SifSections (Read-AnsiLines (Join-Path $src 'TXTSETUP.SIF'))
    # INFs are in the ANSI code page of the language, but TXTSETUP.SIF and BOOT.INI are in the OEM one: read it again for
    # the texts and long file names that are not plain ASCII
    $codePage = @{}
    foreach ($c in @('AnsiCodepage', 1252), @('OemCodepage', 437)) {
        $n = if ("$(Get-SifValue $sif 'nls' $c[0])" -match ',\s*(\d+)') { [int]$Matches[1] } else { $c[1] }
        $codePage[$c[0]] = [Text.Encoding]::GetEncoding($n)
    }
    $mediaAnsi = $codePage['AnsiCodepage']; $mediaOem = $codePage['OemCodepage']
    $sif = Get-SifSections ([IO.File]::ReadAllLines((Join-Path $src 'TXTSETUP.SIF'), $mediaOem))
    $major = Get-SifValue $sif 'setupdata' 'MajorVersion'; $minor = Get-SifValue $sif 'setupdata' 'MinorVersion'
    $arch = Get-SifValue $sif 'setupdata' 'Architecture'
    if ($major -ne '5') { throw "This media installs Windows NT $major.$minor. Only NT 5.x is supported" }
    if ($arch -and $arch -notin 'i386', 'amd64') { throw "This media is for $arch. Only x86 (i386) and x64 (amd64) are supported" }
    $x64 = $arch -eq 'amd64'
    # Folder of the setup files, and the ending of the sections that are only for this architecture
    $mainFolder = $(if ($x64) { 'AMD64' } else { 'I386' }); $archSuffix = $(if ($x64) { 'amd64' } else { 'x86' })
    $setupFolders = @($src)
    if ($x64) {
        # The 32-bit files of an x64 Windows, and its NTLDR, are in the I386 folder of the same CD
        $src32 = Join-Path (Split-Path $src) 'I386'
        if (-not (Test-Path -LiteralPath $src32)) { throw "This is x64 media, and its I386 folder with the 32-bit files is missing: $src32" }
        $setupFolders += $src32
    }
    Write-DebugLog "TXTSETUP.SIF: $($sif.Count) sections; code pages: ANSI $($mediaAnsi.CodePage), OEM $($mediaOem.CodePage)"
    $productType = if ((Get-SifValue $sif 'setupdata' 'ProductType') -in $null, '', '0') { 'winnt' } else { 'servernt' }
    # The name is only a label for BOOT.INI, and it may refer to [Strings]
    $label = Expand-SifString $sif "$(Get-SifValue $sif 'setupdata' 'LoadIdentifier')"
    if (-not $label) { $label = "Windows NT $major.$minor" }
    Write-Host "Setup media: $label (NT $major.$minor, $productType) in $src" -ForegroundColor Cyan

    # What the patches know about this installation. The folders are added when they exist
    $sp = if ("$(Get-SifValue $sif 'setupdata' 'DriverCabName')" -match 'sp(\d+)\.cab') { [int]$Matches[1] } else { 0 }
    # x64 Windows came out with SP1 included, and has no cabinet of it
    if ($x64 -and -not $sp) { $sp = 1 }
    $setup = @{
        Version = "$major.$minor"; ServicePack = $sp; Architecture = $(if ($x64) { 'amd64' } else { 'i386' }); ProductType = $productType; Sif = $sif; Ansi = $mediaAnsi; ComputerType = $ComputerType
        WindowsFolder = $WindowsFolder; Unattended = $Unattended -or $ListOptions; CdCopy = -not $NoCdCopy
    }
    $patches = @(Import-SetupPatches (Join-Path $PSScriptRoot 'patches') $setup $SkipPatches $AddPatches -AllOptional:$ListOptions)

    $driverSections = 'busextenders.load', 'scsi.load'
    if ($ListOptions) {
        Write-Host "`nWindows folder: $(Get-SifValue $sif 'setupdata' 'DefaultPath')"
        Write-Host "`nComputer types (-ComputerType):"
        foreach ($n in (Get-SifNames $sif 'hal')) { Write-Host ('  {0,-13} {1}' -f $n, "$(Get-SifValue $sif 'computer' $n)".Split('"')[0]) }
        Write-Host "`nStorage drivers (-BootDrivers):"
        foreach ($n in (@(Get-SifNames $sif 'scsi.load') + @(Get-SifNames $sif 'busextenders.load' | Where-Object { $_ -like '*ide' }) | Sort-Object -Unique)) { Write-Host ('  {0,-13} {1}' -f $n, (Get-SifValue $sif 'scsi' $n)) }
        Write-Host "`nPatches (-SkipPatches leaves them out, and -AddPatches adds the optional ones):"
        foreach ($p in $patches) { Write-Host ('  {0,-21} {1}{2}' -f $p.Name, $(if ($p.Optional) { 'Optional. ' }), $p.Description) }
        if (-not $patches) { Write-Host '  none for this media' }
        return
    }

    # ---- Everything that can be wrong is checked before anything is changed
    Assert-Administrator
    $halLine = Get-SifValue $sif 'hal' $ComputerType
    if (-not $halLine) { throw "The media has no computer type $ComputerType. It has: $((Get-SifNames $sif 'hal') -join ', ')" }
    $known = @(Get-SifNames $sif $driverSections)
    foreach ($d in $BootDrivers) { if ($d -notin $known) { throw "The media has no storage driver $d. Use -ListOptions to see the ones it has" } }
    if ($AnswerFile) { $AnswerFile = (Resolve-Path -LiteralPath $AnswerFile).ProviderPath }
    if ($Unattended) {
        if ($AnswerFile) { throw 'Use -AnswerFile or -Unattended, not both' }
        $setupKey = Get-SetupKey $src $sif $ProductKey
    } elseif ($UserName -ne 'User' -or $ProductKey -or $Resolution -or $PSBoundParameters.ContainsKey('ComputerName')) {
        throw '-UserName, -ComputerName, -ProductKey and -Resolution need -Unattended'
    }
    if (-not $WindowsFolder) { $WindowsFolder = (Get-SifValue $sif 'setupdata' 'DefaultPath').Trim('\') }
    if (-not $WindowsFolder) { throw 'The media does not name a default Windows folder. Give one with -WindowsFolder' }
    $isAcpi = $ComputerType -like 'acpi*'
    Write-DebugLog "Computer type ${ComputerType}: $halLine"
    foreach ($d in $BootDrivers) { Write-DebugLog "Boot driver ${d}: $($driverSections | ForEach-Object { Get-SifValue $sif $_ $d } | Select-Object -First 1)" }
    if (-not $isAcpi -and $ComputerType -ne 'e_isa_up') { Write-Warning "$ComputerType is not an ACPI computer type. Of those, only e_isa_up has been tested, with Windows 2000" }
    if (-not $NoBoot -and -not (Get-Command bootsect.exe -ErrorAction SilentlyContinue)) { throw 'bootsect.exe was not found. Use -NoBoot and write the boot sector with another tool' }

    if ($PSCmdlet.ParameterSetName -eq 'Vhd') {
        $VhdPath = Resolve-FullPath $VhdPath
        if ([IO.Path]::GetExtension($VhdPath) -notin '.vhd', '.vhdx') { throw 'VhdPath has to end in .vhd or .vhdx' }
        if (Test-Path -LiteralPath $VhdPath) {
            if (-not $Force) { throw "$VhdPath already exists. Use -Force to replace it" }
            if ((Get-DiskImage -ImagePath $VhdPath).Attached) { throw "$VhdPath is attached. Detach it first" }
        }
        # A new VHD needs no confirmation, but -WhatIf has to stop here
        if ($WhatIfPreference) { [void]$PSCmdlet.ShouldProcess($VhdPath, "Create the VHD and install $label"); return }
    } else {
        $letter = $TargetDrive.Substring(0, 1).ToUpperInvariant()
        $root = "${letter}:\"
        $part = Get-Partition -DriveLetter $letter
        $disk = Get-Disk -Number $part.DiskNumber
        $fileSystem = (Get-Volume -DriveLetter $letter).FileSystem
        if ($disk.PartitionStyle -ne 'MBR') { throw "$root is on a $($disk.PartitionStyle) disk. Windows NT 5.x only starts from MBR disks" }
        if ($disk.IsSystem -or $disk.IsBoot -or $part.IsBoot -or $part.IsSystem) { throw "$root is on the disk this computer starts from" }
        if ($fileSystem -notin 'NTFS', 'FAT32') { throw "$root is $fileSystem. It has to be NTFS or FAT32" }
        if ((Test-Path -LiteralPath (Join-Path $root $WindowsFolder)) -and -not $Force) { throw "$root$WindowsFolder already exists. Use -Force to install over it" }
        if (-not $NoCdCopy -and (Test-Path -LiteralPath "$root$cdFolder") -and -not $Force) { throw "$root$cdFolder already exists. Use -Force to copy the setup CD over it, or -NoCdCopy" }
        $what = "disk $($disk.Number) ($($disk.FriendlyName)), partition $($part.PartitionNumber)"
        $action = if ($NoBoot) { "Install $label" } else { "Install $label, replace the MBR and boot sector, and make the partition active" }
        if (-not $PSCmdlet.ShouldProcess("$root on $what", $action)) { return }
    }

    # ---- Work folder
    if ($WorkFolder) { $WorkFolder = Resolve-FullPath $WorkFolder }
    else { $WorkFolder = Join-Path ([IO.Path]::GetTempPath()) ('nt5setup_' + [guid]::NewGuid().ToString('N').Substring(0, 8)); $ownWork = $true }
    $staging = Join-Path $WorkFolder 'staging'; $hiveDir = Join-Path $WorkFolder 'hives'
    $roboLog = Join-Path $WorkFolder 'robocopy.log'
    foreach ($p in $staging, $hiveDir) {
        # Only an empty or missing folder is used, so that files of another installation are not mixed in or lost
        if ((Test-Path -LiteralPath $p) -and (Get-ChildItem -LiteralPath $p -Force | Select-Object -First 1)) { throw "$p is not empty. Give another -WorkFolder" }
        New-Item -ItemType Directory -Force $p | Out-Null
        Write-DebugLog "Work folder: $p"
    }

    # ---- Target
    if ($PSCmdlet.ParameterSetName -eq 'Vhd') {
        Write-Step "Creating $VhdPath"
        if (Test-Path -LiteralPath $VhdPath) { Write-DebugLog "Deleting the old $VhdPath"; Remove-Item -LiteralPath $VhdPath -Force -Confirm:$false }
        New-VHD -Path $VhdPath -SizeBytes $VhdSize -Dynamic -Confirm:$false | Out-Null
        $disk = Mount-VHD -Path $VhdPath -Passthru -Confirm:$false | Get-Disk
        $mountedVhd = $true
        Initialize-Disk -Number $disk.Number -PartitionStyle MBR -Confirm:$false
        $part = New-Partition -DiskNumber $disk.Number -UseMaximumSize -MbrType IFS -AssignDriveLetter
        Format-Volume -Partition $part -FileSystem NTFS -NewFileSystemLabel 'Windows' -Confirm:$false | Out-Null
        # Read again: the disk had no signature before Initialize-Disk, and MountedDevices needs it
        $disk = Get-Disk -Number $disk.Number
        $part = Get-Partition -DiskNumber $disk.Number -PartitionNumber $part.PartitionNumber
        $root = "$($part.DriveLetter):\"
        $fileSystem = 'NTFS'
    }
    $windows = Join-Path $root $WindowsFolder
    $setup.WindowsFolder = $WindowsFolder; $setup.Windows = $windows; $setup.System32 = Join-Path $windows 'system32'; $setup.Staging = $staging
    Write-Host "Installing to $windows"
    Write-Host "Patches: $(if ($patches) { $patches.Name -join ', ' } else { 'none' })"
    Write-DebugLog "Disk $($disk.Number), signature $('{0:X8}' -f $disk.Signature), partition $($part.PartitionNumber) at offset $($part.Offset), $($part.Size) bytes, $fileSystem"

    # ---- Files
    Write-Step "Copying and expanding $src"
    Copy-ExpandedMedia $src $staging
    # The 32-bit files stay apart: many have the name of a 64-bit one
    $dir32 = '_i386'
    if ($x64) { Copy-ExpandedMedia $src32 (Join-Path $staging $dir32) }
    # Files that are not in I386 itself come from the driver cabinets. The service pack cabinet is listed last and wins
    $cabDir = Join-Path $WorkFolder 'staging\_cabs'
    New-Item -ItemType Directory -Force $cabDir | Out-Null
    foreach ($cab in "$(Get-SifValue $sif 'setupdata' 'DriverCabName')".Split(',')) {
        $cabPath = Join-Path $staging $cab.Trim()
        if ($cab.Trim() -and (Test-Path -LiteralPath $cabPath)) {
            Invoke-Expand @($cabPath, '-F:*', $cabDir) $cabPath
            Write-Host "Extracted $cab"
        }
    }

    $dirs = @{}
    foreach ($l in $sif['winntdirectories']) { if ($l -match '^(\d+)\s*=\s*"?([^"]*)"?') { $code = $Matches[1]; $dirs[$code] = (Expand-SifString $sif $Matches[2]).Trim().TrimStart('\') } }
    foreach ($d in $dirs.Values) { Write-DebugLog "Folder $(Join-Path $windows $d)"; New-Item -ItemType Directory -Force (Join-Path $windows $d) | Out-Null }
    # Folder of each source disk, relative to the staging folder. $null means that it is on another CD
    $diskDirs = @{}; $cdTags = @()
    foreach ($s in 'sourcedisksnames', "sourcedisksnames.$archSuffix") {
        foreach ($l in $sif[$s]) {
            if ($l -notmatch '^([^=\s]+)\s*=\s*(.*)$') { continue }
            $id = $Matches[1]; $f = @($Matches[2].Split(','))
            $path = if ($f.Count -gt 3) { $f[3].Trim().Trim('"').Trim('\') } else { '' }
            if ($path -eq $mainFolder) { $cdTags += (Expand-SifString $sif $f[1]).Trim().Trim('"').TrimStart('\') }
            $diskDirs[$id] = if ($path -eq '' -or $path -eq $mainFolder) { '' } elseif ($path -like "$mainFolder\*") { $path.Substring($mainFolder.Length + 1) }
                elseif ($x64 -and "$path\" -like 'i386\*') { $dir32 + $path.Substring(4) } else { $null }
        }
    }

    $missing = New-Object System.Collections.Generic.List[string]
    $otherCd = New-Object System.Collections.Generic.List[string]
    $plan = @{}; $singles = New-Object System.Collections.Generic.List[object]; $seen = @{}; $sourceDirOf = @{}
    function Add-File([string]$Name, [string]$DirCode, [string]$NewName, [string]$SubDir) {
        $NewName = if ($NewName) { Expand-SifString $sif $NewName } else { $Name }
        $key = "$NewName|$DirCode".ToLowerInvariant()
        if ($seen.ContainsKey($key)) { return }
        # expand.exe gives files their stored long name, so a renamed file may already have its final name
        # A 32-bit file is only looked for among the 32-bit ones: a 64-bit one in its place would go unnoticed
        $folders = @(Join-Path $staging $SubDir)
        if ("$SubDir\" -notlike "$dir32\*") { $folders += $staging, $cabDir }
        foreach ($folder in $folders) {
            foreach ($n in @($Name, $NewName | Select-Object -Unique)) {
                if (-not [IO.File]::Exists((Join-Path $folder $n))) { continue }
                $seen[$key] = $true
                $folder = $folder.TrimEnd('\')
                if ($DebugLog) { Write-DebugLog "File $(Join-Path $folder $n) -> $(Join-Path (Join-Path $windows $dirs[$DirCode]) $NewName)" }
                if ($n -eq $NewName) {
                    $pk = "$folder|$DirCode"
                    if (-not $plan.ContainsKey($pk)) { $plan[$pk] = New-Object System.Collections.Generic.List[string] }
                    $plan[$pk].Add($n)
                } else { $singles.Add([pscustomobject]@{ From = Join-Path $folder $n; To = Join-Path (Join-Path $windows $dirs[$DirCode]) $NewName }) }
                return
            }
        }
        $missing.Add($Name)
    }

    # Kernel, HAL and class drivers, as [SpecialFiles] and [hal] describe. They go first: [hal] names win
    $mp = $ComputerType -like '*_mp'
    $special = if ($mp) { 'Multiprocessor', 'MPKrnlPa' } else { 'Uniprocessor', 'UPKrnlPa' }
    $lines = @($halLine) + @(($special + 'mouseclass', 'keyboardclass') | ForEach-Object { Get-SifValue $sif 'specialfiles' $_ })
    foreach ($l in $lines) {
        if (-not $l) { continue }
        $f = @($l.Split(',') | ForEach-Object { $_.Trim() })
        Add-File $f[0] $f[1] $(if ($f.Count -gt 2) { $f[2] } else { '' }) ''
    }
    # Drivers of the hardware, listed in [files.<name>], or in the .Load sections for most SCSI miniports
    $bus = @('pci', 'isapnp'); if ($isAcpi) { $bus += 'acpi' }
    foreach ($d in ($bus + $BootDrivers + (Get-InputDrivers $sif) + 'i8042', 'vga', 'video')) {
        foreach ($l in $sif["files.$d"]) { $f = @($l.Split(',') | ForEach-Object { $_.Trim() }); if ($f.Count -ge 2) { Add-File $f[0] $f[1] '' '' } }
    }
    foreach ($d in $BootDrivers) {
        foreach ($s in $driverSections) { $l = Get-SifValue $sif $s $d; if ($l) { Add-File $l.Split(',')[0].Trim() '4' '' '' } }
    }
    # Code pages, case table and fonts of the language. Fonts go to the folder their own entry names
    foreach ($l in $sif['nls']) {
        if ($l -notmatch '^(\w+)\s*=\s*(.+)$' -or $Matches[1] -eq 'DefaultLayout') { continue }
        foreach ($n in $Matches[2].Split(',')) { 
            $n = $n.Trim()
            if ($n -match '\.nls$') { Add-File $n '2' '' '' }
            elseif ($n -match '\.fon$') {
                $entry = 'sourcedisksfiles', "sourcedisksfiles.$archSuffix" | ForEach-Object { Get-SifValue $sif $_ $n } | Select-Object -First 1
                $code = if ($entry) { $entry.Split(',')[7].Trim() }
                if ($code) { Add-File $n $code '' '' }
            }
        }
    }
    # The rest. Field 7 is the target folder, field 9 what to do in a clean installation (0: copy, 2: copy if it does not
    # exist, 1: only over an existing file, 3: never; empty: the file depends on the hardware or language) and field 10 its new name
    foreach ($secName in 'sourcedisksfiles', "sourcedisksfiles.$archSuffix") {
        foreach ($l in $sif[$secName]) {
            $eq = $l.IndexOf('=')
            if ($eq -le 0) { continue }
            $f = @($l.Substring($eq + 1).Split(',') | ForEach-Object { $_.Trim().Trim('"') })
            if ($f.Count -lt 10 -or $f[9] -notin '0', '2' -or -not $dirs.ContainsKey($f[7])) {
                if ($DebugLog) { Write-DebugLog "Not for every clean installation: $l" }
                continue
            }
            $name = $l.Substring(0, $eq).Trim().Trim('"')
            $before = $missing.Count
            $diskDir = $diskDirs[$f[0]]
            Add-File $name $f[7] $(if ($f.Count -gt 10) { $f[10] } else { '' }) (Join-Path "$diskDir\" $f[1])
            if ($missing.Count -gt $before -and $diskDirs.ContainsKey($f[0]) -and $null -eq $diskDir) { $missing.RemoveAt($before); $otherCd.Add($name); Write-DebugLog "On another CD: $name" }
        }
    }

    Write-Step "Placing the files in $windows"
    foreach ($pk in $plan.Keys) {
        $from, $dirCode = $pk.Split('|')
        $names = $plan[$pk]
        for ($i = 0; $i -lt $names.Count; $i += 60) {
            Invoke-Robocopy $from (Join-Path $windows $dirs[$dirCode]).TrimEnd('\') $names.GetRange($i, [Math]::Min(60, $names.Count - $i)).ToArray() @('/NJH', '/NJS', '/NDL')
        }
    }
    foreach ($s in $singles) { Copy-Item -LiteralPath $s.From $s.To -Force -Confirm:$false; Write-Host "Copied $(Split-Path $s.From -Leaf) as $($s.To)" }
    # Side-by-side assemblies. NT 5.2 has them in cabinets that text-mode setup unpacks to WinSxS, with their folders. Without
    # them, GUI setup stops with error 14001. XP has them in the ASMS folder, and GUI setup installs them
    foreach ($l in $sif['asmcabs']) {
        if ($l -notmatch '^([^=\s]+)\s*=\s*([^,\s]+)\s*,\s*(\d+)') { continue }
        $cab = $Matches[1]; $diskDir = $diskDirs[$Matches[2]]; $code = $Matches[3]
        $cabPath = if ($null -ne $diskDir) { Join-Path (Join-Path $staging $diskDir) $cab }
        if (-not $dirs.ContainsKey($code)) { throw "TXTSETUP.SIF puts $cab in folder $code, which it does not name" }
        if (-not $cabPath -or -not (Test-Path -LiteralPath $cabPath)) { $missing.Add($cab); continue }
        Invoke-Expand @($cabPath, '-F:*', (Join-Path $windows $dirs[$code])) $cabPath
        Write-Host "Unpacked $cab to $($dirs[$code])"
    }
    Write-Host "Files not found on the media: $($missing.Count)"
    $missing | ForEach-Object { Write-Host "  missing: $_" -ForegroundColor Yellow }
    if ($otherCd.Count) { Write-Host "Files on another CD (optional editions), skipped: $($otherCd.Count)" }

    # ---- Registry
    Write-Step 'Building the registry hives'
    Import-InfHive
    $InfHive::Trace = if ($DebugLog) { [Action[string]] { param($Text) Write-DebugLog $Text } } else { $null }
    $InfHive::EnablePrivileges()
    $InfHive::InfEncoding = $mediaAnsi
    $InfHive::ResetCounters()
    $config = Join-Path $windows 'system32\config'
    $hives = 'SYSTEM', 'SOFTWARE', 'DEFAULT', 'USERDIFF'
    foreach ($h in $hives) { $InfHive::OpenHive($h, (Join-Path $hiveDir "$h.hiv")) }
    try {
        foreach ($l in $sif['hiveinfs.fresh']) {
            if ($l -notmatch '^AddReg\s*=\s*([^,]+),(.+)$') { continue }
            $inf = Join-Path $staging $Matches[1].Trim(); $section = $Matches[2].Trim()
            $before = $InfHive::Applied
            Write-DebugLog "Applying $inf [$section]"
            $InfHive::ApplyInf($inf, $section)
            Write-Host ('{0} [{1}]: {2} entries' -f (Split-Path $inf -Leaf), $section, ($InfHive::Applied - $before))
        }
        Write-Host ('Entries applied: {0}, skipped (roots not built): {1}, errors: {2}' -f $InfHive::Applied, $InfHive::Skipped, $InfHive::Errors)
        $InfHive::ErrorLines | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }

        Set-NlsFromSif $sif
        Set-TextModeHardware $sif (Join-Path $staging 'hivesys.inf')
        Copy-SetupRegistryDefaults (Join-Path $staging 'SETUPREG.HIV')
        foreach ($v in @('Current', 0), @('Default', 1), @('LastKnownGood', 1), @('Failed', 0)) { $InfHive::SetDword('SYSTEM', 'Select', $v[0], $v[1]) }
        $InfHive::SetDword('SYSTEM', 'Setup', 'SetupType', 1)
        $InfHive::SetDword('SYSTEM', 'Setup', 'SystemSetupInProgress', 1)
        $InfHive::SetString('SYSTEM', 'Setup', 'CmdLine', 'setup -newsetup', $false)
        $InfHive::SetString('SYSTEM', 'Setup', 'SystemPartition', "\Device\Harddisk$RDisk\Partition$($part.PartitionNumber)", $false)
        # sprestrt.exe runs at every boot until GUI setup ends. With 1 here, it says "Setup is being restarted" and puts the
        # .sav copies of the hives back. With 0, it only sets it to 1. So the copies have 1, and the hive that boots has 0
        $InfHive::SetDword('SYSTEM', 'Setup', 'RestartSetup', 1)
        $InfHive::SetMultiString('SYSTEM', 'ControlSet001\Control\Session Manager', 'BootExecute', @('autocheck autochk *', 'sprestrt'))
        $pageFile = Get-SifValue $sif 'setupdata' 'Pagefile'
        if ($pageFile -match '^(\d+)\s*,\s*(\d+)$') {
            $InfHive::SetMultiString('SYSTEM', 'ControlSet001\Control\Session Manager\Memory Management', 'PagingFiles', @("?:\pagefile.sys $($Matches[1]) $($Matches[2])"))
        }
        # C: is the installation partition, identified by the disk signature and the offset of the partition
        $InfHive::SetBinary('SYSTEM', 'MountedDevices', '\DosDevices\C:', [byte[]]([BitConverter]::GetBytes([uint32]$disk.Signature) + [BitConverter]::GetBytes([uint64]$part.Offset)))
        # Fonts and keyboard layout that GUI setup starts with
        foreach ($l in $sif['fontliste']) {
            if ($l -match '^"([^"]+)"\s*=\s*(\S+)') { $InfHive::SetString('SOFTWARE', 'Microsoft\Windows NT\CurrentVersion\Fonts', $Matches[1], $Matches[2], $false) }
        }
        $layout = Get-SifValue $sif 'nls' 'DefaultLayout'
        if ($layout) {
            $InfHive::SetString('DEFAULT', 'Keyboard Layout\Preload', '1', $layout, $false)
            # HIVESYS.INF does not list every layout, and the default one of the language can be among those missing
            $layoutKey = "ControlSet001\Control\Keyboard Layouts\$layout"
            $layoutFile = "$(Get-SifValue $sif 'files.keyboardlayout' $layout)".Split(',')[0].Trim()
            $layoutText = Get-SifValue $sif '"keyboard layout"' $layout
            $layoutId = Get-SifValue $sif 'keyboardlayoutid' $layout
            if ($layoutFile) { $InfHive::SetString('SYSTEM', $layoutKey, 'Layout File', $layoutFile, $false) }
            if ($layoutText) { $InfHive::SetString('SYSTEM', $layoutKey, 'Layout Text', $layoutText, $false) }
            if ($layoutId) { $InfHive::SetString('SYSTEM', $layoutKey, 'Layout Id', $layoutId, $false) }
        }
        $InfHive::SetBinary('SYSTEM', 'Setup', 'SystemPrefix', (Get-SystemPrefix (Join-Path $staging 'SETUPREG.HIV') $major $minor ($productType -eq 'servernt') $x64))
        $suites = @(Get-ProductSuites (Join-Path $staging 'SETUPREG.HIV'))
        if ($suites) {
            Write-Host "Product suites: $($suites -join ', ')"
            $InfHive::SetMultiString('SYSTEM', 'ControlSet001\Control\ProductOptions', 'ProductSuite', [string[]]$suites)
        }
        # The product ID base of the media, which GUI setup needs to accept its product key
        $setupp = Join-Path $staging 'SETUPP.INI'
        if (Test-Path -LiteralPath $setupp) {
            $ini = Get-SifSections (Read-AnsiLines $setupp)
            $mediaPid = Get-SifValue $ini 'pid' 'Pid'
            if ($mediaPid) { $InfHive::SetString('SYSTEM', 'Setup\Pid', 'Pid', $mediaPid, $false) }
        }
        foreach ($svc in ($bus + $BootDrivers + 'Disk', 'PartMgr', 'ftdisk', 'MountMgr')) { $InfHive::SetDword('SYSTEM', "ControlSet001\Services\$svc", 'Start', 0) }

        foreach ($p in $patches) { if ($p.Registry) { Write-Host "Patch $($p.Name)"; & $p.Registry $setup | Out-Host } }

        foreach ($h in 'SYSTEM', 'SOFTWARE', 'DEFAULT') { $InfHive::SaveHive($h, (Join-Path $config "$($h.ToLowerInvariant()).sav")) }
        $InfHive::SetDword('SYSTEM', 'Setup', 'RestartSetup', 0)
        foreach ($h in $hives) { $InfHive::SaveHive($h, (Join-Path $config $h.ToLowerInvariant())) }
    } finally { foreach ($h in $hives) { $InfHive::CloseHive($h) } }
    foreach ($h in 'SAM', 'SECURITY') { $InfHive::SaveEmptyHive((Join-Path $config $h.ToLowerInvariant()), (Join-Path $hiveDir "$h.hiv")) }
    if ($Unattended) {
        Write-Step "Writing the answers for GUI setup: computer $ComputerName, user $UserName"
        $AnswerFile = Join-Path $WorkFolder 'winnt.sif'
        $extraLines = @(foreach ($p in $patches) { if ($p.Answers) { & $p.Answers $setup } })
        Write-UnattendedAnswers $AnswerFile $setupKey $UserName $ComputerName $Resolution $WindowsFolder (Join-Path $staging 'HIVESFT.INF') $extraLines ($productType -eq 'servernt')
        Write-FirstLogonScript (Join-Path $windows 'system32\usetupng.vbs') $UserName $patches
    }
    if ($NoCdCopy) { $setupSource = '\device\cdrom0\' }
    else {
        Write-Step "Copying the setup CD to $root$cdFolder"
        Copy-SetupCd $sourceRoot $setupFolders (Join-Path $root $cdFolder) @($cdTags | Where-Object { $_ } | Sort-Object -Unique)
        $setupSource = "\device\harddisk$RDisk\partition$($part.PartitionNumber)\$cdFolder"
    }
    Write-SetupAnswers (Join-Path $windows 'system32\$winnt$.inf') $AnswerFile $setupSource

    # ---- Boot
    if (-not $NoBoot) {
        Write-Step 'Making the partition bootable'
        $arcPath = "multi(0)disk(0)rdisk($RDisk)partition($($part.PartitionNumber))\$WindowsFolder"
        # Data execution prevention: XP has it since SP2, and 5.2 since SP1. Servers use it for all programs
        $noExecute = if (($minor -eq '1' -and $sp -ge 2) -or ($minor -eq '2' -and $sp -ge 1)) { " /noexecute=$(if ($productType -eq 'servernt') { 'optout' } else { 'optin' })" } else { '' }
        $bootIni = @('[boot loader]', 'timeout=5', "default=$arcPath", '[operating systems]', "$arcPath=`"$label`"$noExecute /fastdetect")
        foreach ($n in 'NTLDR', 'NTDETECT.COM', 'BOOTFONT.BIN', 'BOOT.INI') {
            $to = Join-Path $root $n
            # On x64 media, the loader is among the 32-bit files
            $from = @($staging, (Join-Path $staging $dir32)) | ForEach-Object { Join-Path $_ $n } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
            if (Test-Path -LiteralPath $to) { [IO.File]::SetAttributes($to, [IO.FileAttributes]::Normal) }
            if ($n -eq 'BOOT.INI') { [IO.File]::WriteAllLines($to, [string[]]$bootIni, $mediaOem) }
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
        Set-Partition -DiskNumber $disk.Number -PartitionNumber $part.PartitionNumber -IsActive $true -Confirm:$false
        Write-DebugLog "Partition $($part.PartitionNumber) of disk $($disk.Number) is active"
    }
    Write-Host "Kernel present: $(Test-Path (Join-Path $windows 'system32\ntoskrnl.exe')); files installed: $((Get-ChildItem $windows -Recurse -File -Force).Count)"
    $done = $true
} finally {
    if ($mountedVhd) { Write-DebugLog "Dismounting $VhdPath"; Dismount-VHD -Path $VhdPath -Confirm:$false }
    if ($iso) { Dismount-SetupIso $iso }
    if ($isoFolder -and (Test-Path -LiteralPath $isoFolder)) { Write-DebugLog "Deleting $isoFolder"; Remove-Item -LiteralPath $isoFolder -Recurse -Force -Confirm:$false }
    if ($ownWork -and $WorkFolder -and (Test-Path -LiteralPath $WorkFolder)) {
        if ($done -and -not $KeepWork) { Write-DebugLog "Deleting the work folder $WorkFolder"; Remove-Item -LiteralPath $WorkFolder -Recurse -Force -Confirm:$false }
        else { Write-Host "Work folder kept: $WorkFolder" }
    }
}
Write-DebugLog "Finished in $($clock.Elapsed.ToString('mm\:ss'))"
Write-Host "=== $label installed. Start it$(if ($NoCdCopy) { ' with the setup CD in the drive' }) to continue in GUI setup" -ForegroundColor Green
