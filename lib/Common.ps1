# Shared helpers. Everything specific to one installation is passed in as a parameter by the scripts
$ErrorActionPreference = 'Stop'

function Assert-Administrator {
    $me = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run this script from an elevated PowerShell window' }
}

function Resolve-FullPath([string]$Path) {
    # Full path of a file that may not exist yet
    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

function Read-AnsiLines([string]$Path) {
    # Latin-1 maps every byte to one character, so any ANSI text goes through unchanged on all PowerShell versions
    return [IO.File]::ReadAllLines($Path, [Text.Encoding]::GetEncoding(28591))
}

function Save-VMScreen([string]$VmName, [string]$PngPath) {
    # Grabs the console of a VM through the Hyper-V WMI provider (RGB565 thumbnail)
    Add-Type -AssemblyName System.Drawing
    $ns = 'root\virtualization\v2'
    $svc = Get-CimInstance -Namespace $ns -ClassName Msvm_VirtualSystemManagementService
    $vm = Get-CimInstance -Namespace $ns -ClassName Msvm_ComputerSystem -Filter "ElementName='$VmName'"
    $vssd = Get-CimAssociatedInstance -InputObject $vm -ResultClassName Msvm_VirtualSystemSettingData | Where-Object { $_.VirtualSystemType -eq 'Microsoft:Hyper-V:System:Realized' }
    $w = 640; $h = 480
    $res = Invoke-CimMethod -InputObject $svc -MethodName GetVirtualSystemThumbnailImage -Arguments @{ TargetSystem = $vssd; WidthPixels = [uint16]$w; HeightPixels = [uint16]$h }
    $data = $res.ImageData
    $bmp = New-Object System.Drawing.Bitmap($w, $h, [System.Drawing.Imaging.PixelFormat]::Format16bppRgb565)
    $rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
    $bd = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::WriteOnly, $bmp.PixelFormat)
    $count = [Math]::Min($data.Length, $bd.Stride * $h)
    [System.Runtime.InteropServices.Marshal]::Copy([byte[]]$data, 0, $bd.Scan0, $count)
    $bmp.UnlockBits($bd)
    $bmp.Save($PngPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
}

function Connect-VMConsole([string]$VmName) {
    # Opens the console of a VM of this computer in its own window. By ID, since names can repeat or have spaces
    $exe = Join-Path $env:SystemRoot 'System32\vmconnect.exe'
    if (-not (Test-Path -LiteralPath $exe)) { Write-Warning 'vmconnect.exe is not installed: open the console of the VM from another tool'; return }
    return Start-Process $exe -ArgumentList 'localhost', '-G', (Get-VM -Name $VmName).Id -PassThru
}

function New-Gen1Vm([string]$Name, [string]$Vhd, [string]$Path, [long]$Memory) {
    New-VM -Name $Name -Generation 1 -MemoryStartupBytes $Memory -VHDPath $Vhd -Path $Path | Out-Null
    Set-VM -Name $Name -CheckpointType Disabled -AutomaticStartAction Nothing -AutomaticStopAction TurnOff
    Set-VMProcessor -VMName $Name -Count 1
    Set-VMBios -VMName $Name -StartupOrder @('IDE', 'CD', 'LegacyNetworkAdapter', 'Floppy')
}

function Dismount-IfAttached([string]$Path) {
    Get-DiskImage -ImagePath $Path -ErrorAction SilentlyContinue | Where-Object Attached | Dismount-DiskImage | Out-Null
}

function Import-InfHive {
    # Compiles InfHive.cs under a name made from a hash of its source, and exposes the type as $InfHive (call it as
    # $InfHive::Method()). Add-Type cannot redefine a type in a PowerShell session, so a fixed name would either fail
    # or keep an older build after InfHive.cs changes. With the hash, each version of the source gets its own type
    $source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'InfHive.cs'))
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($source))[0..5] | ForEach-Object { $_.ToString('x2') }) }
    finally { $sha.Dispose() }
    $typeName = "InfHive_$hash"
    if (-not ([System.Management.Automation.PSTypeName]$typeName).Type) {
        Add-Type -TypeDefinition ($source -replace 'public static class InfHive\b', "public static class $typeName")
    }
    $global:InfHive = ([System.Management.Automation.PSTypeName]$typeName).Type
}

function Write-DebugLog([string]$Text) {
    # Only with the -DebugLog switch of the script that calls it
    if ($DebugLog) { Write-Host $Text -ForegroundColor Magenta }
}

function Use-IsoLock([string]$Path, [scriptblock]$Action) {
    # Runs the action with the file that lists who uses an ISO, one script at a time. Its lines are the processes that
    # use it, and MOUNTED if one of them mounted it
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $id = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Path.ToLowerInvariant()))[0..7] | ForEach-Object { $_.ToString('x2') }) } finally { $sha.Dispose() }
    $list = Join-Path ([IO.Path]::GetTempPath()) "usetupng_iso_$id.txt"
    $mutex = New-Object Threading.Mutex($false, "Local\USETUP-NG-ISO-$id")
    try { [void]$mutex.WaitOne() } catch [Threading.AbandonedMutexException] { }
    try {
        $lines = @(if (Test-Path -LiteralPath $list) { Get-Content -LiteralPath $list })
        # With the start time, as Windows can give the number of an ended process to another one. The time of an elevated
        # process cannot be read from a normal one: it then counts as the same process
        $users = @($lines | Where-Object { $_ -match '^(\d+) (\d+)$' -and (Get-Process -Id $Matches[1] -ErrorAction SilentlyContinue | Where-Object { -not $_.StartTime -or $_.StartTime.Ticks -eq [long]$Matches[2] }) })
        $state = @{ Users = $users; Mounted = $users.Count -gt 0 -and $lines -contains 'MOUNTED' }
        & $Action $state
        if ($state.Users.Count) { @($state.Users) + $(if ($state.Mounted) { 'MOUNTED' }) | Set-Content -LiteralPath $list -Encoding ASCII }
        elseif (Test-Path -LiteralPath $list) { Remove-Item -LiteralPath $list -Confirm:$false }
    } finally { $mutex.ReleaseMutex(); $mutex.Dispose() }
}

function Mount-SetupIso([string]$Path, [int]$Timeout = 60) {
    # Several scripts can use the same ISO at once. It is dismounted by the last one, and only if one of them mounted it
    $me = "$PID $((Get-Process -Id $PID).StartTime.Ticks)"
    $result = @{}
    Use-IsoLock $Path {
        param($State)
        $image = Get-DiskImage -ImagePath $Path
        $others = @($State.Users | Where-Object { $_ -ne $me }).Count
        if ($image.Attached) { Write-DebugLog "$Path is already mounted$(if ($others) { " and used by $others other installation(s)" } else { ', and will stay so' })" }
        else {
            Write-DebugLog "$Path is being mounted"
            # As a job: if the CD-ROM driver of Windows is stuck, Mount-DiskImage never comes back
            # It stays stuck, so other discs of this PowerShell session do not wait for it again
            if ($global:UsetupNgMountStuck) { throw 'Windows could not mount an earlier disc, and its CD-ROM driver may be stuck' }
            $job = Mount-DiskImage -ImagePath $Path -StorageType ISO -AsJob
            if (-not (Wait-Job $job -Timeout $Timeout)) { $global:UsetupNgMountStuck = $true; throw "Windows did not mount $Path in $Timeout seconds. Its CD-ROM driver may be stuck: restart the computer and try again" }
            Receive-Job $job -ErrorAction Stop | Out-Null
            Remove-Job $job -Force
            $image = Get-DiskImage -ImagePath $Path; $State.Mounted = $true
        }
        $State.Users = @($State.Users | Where-Object { $_ -ne $me }) + $me
        $letter = ($image | Get-Volume).DriveLetter
        if (-not $letter) { throw "Windows gave $Path no drive letter" }
        $result.Root = "${letter}:\"
    }
    return $result.Root
}

function Expand-SetupIso([string]$Path, [string]$Folder) {
    # For a disc that Windows cannot mount: 7-Zip reads the file by itself
    $keys = 'HKLM:\SOFTWARE\7-Zip', 'HKLM:\SOFTWARE\WOW6432Node\7-Zip', 'HKCU:\SOFTWARE\7-Zip'
    $folders = @(Get-ItemProperty $keys -ErrorAction SilentlyContinue | ForEach-Object { $_.Path64; $_.Path }) + "$env:ProgramFiles\7-Zip", "${env:ProgramFiles(x86)}\7-Zip"
    $exe = $folders | Where-Object { $_ } | ForEach-Object { Join-Path $_ '7z.exe' } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $exe) { $exe = (Get-Command 7z.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Path }
    if (-not $exe) { throw '7-Zip was not found. With it, a disc that Windows cannot mount can be extracted instead' }
    Write-Host "Extracting $Path with 7-Zip"
    Write-DebugLog "$exe -> $Folder"
    # [BOOT] is not a folder of the disc: 7-Zip shows the boot sector there
    & $exe x -y -bso0 -bsp0 "-o$Folder" '-x![BOOT]' $Path | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "7-Zip failed with exit code $LASTEXITCODE for $Path" }
}

function Dismount-SetupIso([string]$Path) {
    $me = "$PID $((Get-Process -Id $PID).StartTime.Ticks)"
    Use-IsoLock $Path {
        param($State)
        $State.Users = @($State.Users | Where-Object { $_ -ne $me })
        if ($State.Users.Count) { Write-DebugLog "$Path stays mounted for $($State.Users.Count) other installation(s)" }
        elseif ($State.Mounted) { Write-DebugLog "Dismounting $Path"; Dismount-DiskImage -ImagePath $Path -Confirm:$false | Out-Null }
    }
}

function Clear-BootData([int]$DiskNumber, [int]$PartitionNumber) {
    # Leaves a disk as if no boot code had been written: no NT5 loader files, no active partition, no MBR boot code
    $part = Get-Partition -DiskNumber $DiskNumber -PartitionNumber $PartitionNumber
    $volume = $part.AccessPaths | Where-Object { $_ -like '\\?\Volume*' } | Select-Object -First 1
    foreach ($f in 'ntldr', 'NTDETECT.COM', 'boot.ini', 'bootfont.bin') {
        if ([IO.File]::Exists($volume + $f)) {
            [IO.File]::SetAttributes($volume + $f, [IO.FileAttributes]::Normal)
            [IO.File]::Delete($volume + $f)
            Write-Host "Removed $f"
        }
    }
    Set-Partition -DiskNumber $DiskNumber -PartitionNumber $PartitionNumber -IsActive $false
    # Zero the MBR boot code (bytes 0-439), keeping the disk signature and the partition table
    $fs = New-Object System.IO.FileStream("\\.\PhysicalDrive$DiskNumber", [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::ReadWrite)
    try {
        $mbr = New-Object byte[] 512
        [void]$fs.Read($mbr, 0, 512)
        for ($i = 0; $i -lt 440; $i++) { $mbr[$i] = 0 }
        [void]$fs.Seek(0, [System.IO.SeekOrigin]::Begin)
        $fs.Write($mbr, 0, 512)
        $fs.Flush()
    } finally { $fs.Dispose() }
    Write-Host 'MBR boot code and active flag cleared'
}
