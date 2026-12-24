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

function Hide-Secret([string]$Line) {
    # For lines of an answer file that are going to be shown
    return $Line -replace '^(\s*(ProductKey|ProductID|AdminPassword|\w*Password)\s*=\s*).+$', '$1(hidden)'
}

function Get-CabinetFileName([string]$Path) {
    # Long name of the first file in a cabinet, as in the compressed files of setup media (*.??_). Nothing if it is not a cabinet
    $buffer = New-Object byte[] 512
    $file = [IO.File]::OpenRead($Path)
    try {
        if ($file.Read($buffer, 0, 36) -lt 36 -or [BitConverter]::ToUInt32($buffer, 0) -ne 0x4643534D) { return }
        # After the offset of the list of files, each entry has 16 bytes and then the name
        $file.Position = [BitConverter]::ToUInt32($buffer, 16) + 16
        $size = $file.Read($buffer, 0, 260)
    } finally { $file.Dispose() }
    $end = [Array]::IndexOf($buffer, [byte]0, 0, $size)
    if ($end -gt 0) { [Text.Encoding]::GetEncoding(28591).GetString($buffer, 0, $end) }
}

function Get-SifValue($Sif, [string]$Section, [string]$Name) {
    foreach ($l in $Sif[$Section]) {
        if ($l -match ('^"?' + [regex]::Escape($Name) + '"?\s*=\s*(.*)$')) { return $Matches[1].Trim().Trim('"') }
    }
}

function Expand-SifString($Sif, [string]$Text) {
    # Replaces %name% with its text in [Strings]. Files with long or localized names are listed that way
    return [regex]::Replace($Text, '%([^%]+)%', { param($m) $v = Get-SifValue $Sif 'strings' $m.Groups[1].Value; if ($null -ne $v) { $v } else { $m.Value } })
}

function Get-SifSections([string[]]$Lines) {
    # Returns section name (lower case) -> list of lines; repeated sections are merged
    $sections = @{}
    $current = $null
    foreach ($raw in $Lines) {
        $line = $raw.Trim()
        if ($line -eq '' -or $line.StartsWith(';')) { continue }
        if ($line -match '^\[(.+)\]') {
            $name = $Matches[1].Trim().ToLowerInvariant()
            if (-not $sections.ContainsKey($name)) { $sections[$name] = New-Object System.Collections.Generic.List[string] }
            $current = $sections[$name]
            continue
        }
        if ($null -ne $current) { $current.Add($line) }
    }
    return $sections
}

function Set-NlsFromSif($Sif) {
    # What text-mode setup does with the [nls] section of TXTSETUP.SIF: the code pages, case table and OEM font that
    # the loader reads from the SYSTEM hive. HIVESYS.INF only lists the code pages with empty file names
    $cp = 'ControlSet001\Control\Nls\CodePage'
    $lang = 'ControlSet001\Control\Nls\Language'
    foreach ($l in $Sif['nls']) {
        if ($l -notmatch '^(\w+)\s*=\s*(.+)$') { continue }
        $name = $Matches[1]
        $f = @($Matches[2].Split(',') | ForEach-Object { $_.Trim() })
        switch ($name) {
            'AnsiCodepage' { $InfHive::SetString('SYSTEM', $cp, 'ACP', $f[1], $false); $InfHive::SetString('SYSTEM', $cp, $f[1], $f[0], $false) }
            'MacCodepage' { $InfHive::SetString('SYSTEM', $cp, 'MACCP', $f[1], $false); $InfHive::SetString('SYSTEM', $cp, $f[1], $f[0], $false) }
            'OemCodepage' {
                $InfHive::SetString('SYSTEM', $cp, 'OEMCP', $f[1], $false)
                for ($i = 0; $i + 1 -lt $f.Count; $i += 2) { $InfHive::SetString('SYSTEM', $cp, $f[$i + 1], $f[$i], $false) }
            }
            'UnicodeCasetable' {
                $InfHive::SetString('SYSTEM', $lang, $f[1], $f[0], $false)
                $InfHive::SetString('SYSTEM', $lang, 'Default', $f[1], $false)
                $InfHive::SetString('SYSTEM', $lang, 'InstallLanguage', $f[1], $false)
            }
            'OemHalFont' { $InfHive::SetString('SYSTEM', $cp, 'OEMHAL', $f[0], $false) }
        }
        Write-Host "NLS: $l"
    }
}

function Get-InputDrivers($Sif) {
    # USB and serial drivers for keyboards and mice. Text-mode setup installs those of the hardware it finds. This is an
    # offline installation, so all of them are installed: they are only loaded if the computer has the device
    $names = @(foreach ($section in 'inputdevicessupport.load', 'keyboard.load') {
        foreach ($l in $Sif[$section]) { if ($l -match '^(\w+)\s*=\s*(\w+)\.sys' -and $Matches[2] -ne 'i8042prt') { $Matches[1].ToLowerInvariant() } }
    }) + 'mouhid', 'sermouse'
    # These always have a service of their own
    return @($names | Where-Object { $_ -notin 'kbdclass', 'mouclass' } | Select-Object -Unique)
}

function Set-TextModeHardware($Sif, [string]$HiveSysInf) {
    # The hardware part of text-mode setup: critical device database, computer device node and hardware profiles
    $cs = 'ControlSet001'
    $classes = @{
        'System' = '{4D36E97D-E325-11CE-BFC1-08002BE10318}'; 'hdc' = '{4D36E96A-E325-11CE-BFC1-08002BE10318}'
        'SCSIAdapter' = '{4D36E97B-E325-11CE-BFC1-08002BE10318}'; 'fdc' = '{4D36E969-E325-11CE-BFC1-08002BE10318}'
        'Keyboard' = '{4D36E96B-E325-11CE-BFC1-08002BE10318}'; 'Mouse' = '{4D36E96F-E325-11CE-BFC1-08002BE10318}'
        'USB' = '{36FC9E60-C465-11CF-8056-444553540000}'; 'Computer' = '{4D36E966-E325-11CE-BFC1-08002BE10318}'
    }
    # Service groups from HIVESYS.INF decide the device class of each driver
    $groups = @{}
    foreach ($l in [IO.File]::ReadAllLines($HiveSysInf)) {
        if ($l -match '^HKLM,"SYSTEM\\CurrentControlSet\\Services\\([^"\\]+)","Group",[^,]*,"?([^"]*)"?') { $groups[$Matches[1].ToLowerInvariant()] = $Matches[2] }
    }
    $count = 0
    foreach ($l in $Sif['hardwareidsdatabase']) {
        if ($l -notmatch '^([^=]+?)\s*=\s*"?([^",]+)"?\s*(,\s*(\{[0-9A-Fa-f-]+\}))?') { continue }
        $id = $Matches[1].Trim().Trim('"'); $svc = $Matches[2].Trim(); $guid = $Matches[4]
        if (-not $guid) {
            $g = $groups[$svc.ToLowerInvariant()]
            $guid = switch -Regex ($g) {
                'SCSI miniport' { $classes['SCSIAdapter'] }
                'Keyboard' { $classes['Keyboard'] }
                'Pointer' { $classes['Mouse'] }
                default {
                    if ($svc -match 'ide$|^atapi$') { $classes['hdc'] }
                    elseif ($svc -match '^usb|hid') { $classes['USB'] }
                    elseif ($svc -eq 'fdc') { $classes['fdc'] }
                    else { $classes['System'] }
                }
            }
        }
        $keyPath = "$cs\Control\CriticalDeviceDatabase\" + $id.ToLowerInvariant().Replace('\', '#')
        $InfHive::SetString('SYSTEM', $keyPath, 'Service', $svc, $false)
        $InfHive::SetString('SYSTEM', $keyPath, 'ClassGUID', $guid, $false)
        $count++
    }
    foreach ($ch in 'primary_ide_channel', 'secondary_ide_channel') {
        $InfHive::SetString('SYSTEM', "$cs\Control\CriticalDeviceDatabase\$ch", 'Service', 'atapi', $false)
        $InfHive::SetString('SYSTEM', "$cs\Control\CriticalDeviceDatabase\$ch", 'ClassGUID', $classes['hdc'], $false)
    }
    Write-Host "Critical device database: $count entries from [HardwareIdsDatabase] plus the IDE channels"

    # The computer device node (ROOT\ACPI_HAL) is created by the kernel at boot, so it is not written here

    # Keyboard and mouse drivers, and serial ports. HIVESYS.INF does not have these services: text-mode setup creates them
    # for the hardware it finds, and without them there is no keyboard or mouse in GUI setup
    $i8042 = "$cs\Services\i8042prt"
    $InfHive::SetDword('SYSTEM', $i8042, 'Type', 1); $InfHive::SetDword('SYSTEM', $i8042, 'Start', 1); $InfHive::SetDword('SYSTEM', $i8042, 'ErrorControl', 0)
    $InfHive::SetString('SYSTEM', $i8042, 'Group', 'Pointer Port', $false)
    foreach ($svc in @(Get-InputDrivers $Sif) + 'serial', 'serenum') {
        foreach ($v in @('Type', 1), @('Start', 3), @('ErrorControl', 1)) { $InfHive::SetDword('SYSTEM', "$cs\Services\$svc", $v[0], $v[1]) }
    }
    $InfHive::SetString('SYSTEM', "$cs\Control\Setup", 'keyboard', 'STANDARD', $false)
    $InfHive::SetString('SYSTEM', "$cs\Control\Setup", 'pointer', 'msps2', $false)
    $InfHive::SetString('SYSTEM', "$cs\Control\Setup", 'video', 'VGA', $false)

    # Hardware profiles: only the pristine one. The kernel makes the one in use from it at the first boot
    $id = "$cs\Control\IDConfigDB"
    $InfHive::SetDword('SYSTEM', $id, 'CurrentConfig', 0)
    $InfHive::SetDword('SYSTEM', $id, 'UserWaitInterval', 30)
    $InfHive::SetDword('SYSTEM', "$id\Hardware Profiles\0000", 'PreferenceOrder', [uint32]::MaxValue)
    $InfHive::SetDword('SYSTEM', "$id\Hardware Profiles\0000", 'Pristine', 1)
    $InfHive::SetDword('SYSTEM', "$id\Hardware Profiles\0000", 'Aliasable', 0)
    $InfHive::CreateKey('SYSTEM', "$cs\Hardware Profiles\0000\Software")
    $InfHive::CreateKey('SYSTEM', "$cs\Hardware Profiles\0000\System")
    Write-Host 'Input services and hardware profile created'
}

function Copy-SetupRegistryDefaults([string]$SetupRegHiv) {
    # Machine defaults the kernel needs that text-mode setup carries over from its own registry (SETUPREG.HIV):
    # resource arbiter ordering and reservations, PnP settings, HAL settings, and the Parameters keys of the boot bus
    # and disk drivers (PCI fails to start without its hack table in Services\Pci\Parameters). Values the INFs set are kept
    $total = 0
    foreach ($key in 'Control\Arbiters', 'Control\Pnp', 'Control\HAL', 'Services\Pci\Parameters', 'Services\atapi\Parameters',
        'Services\isapnp\Parameters', 'Control\UsbFlags') {
        $n = $InfHive::ImportFromHiveFile($SetupRegHiv, "ControlSet001\$key", 'SYSTEM', "ControlSet001\$key")
        if ($n -lt 0) { Write-Host "  SETUPREG.HIV has no $key" } else { $total += $n }
    }
    Write-Host "SETUPREG.HIV defaults: $total values added"
}

function Get-ProductData([string]$SetupRegHiv) {
    # Four numbers that text-mode setup reads from the setupdd key of SETUPREG.HIV: the evaluation time in minutes, one that
    # is not used here, the licensed processors and the product suites
    $data = $InfHive::ReadHiveFileValue($SetupRegHiv, 'ControlSet001\Services\setupdd', '')
    if (-not $data -or $data.Length -ne 16) { throw "SETUPREG.HIV has no product data: cannot tell whether this media is an evaluation copy" }
    , $data
}

function Get-ProductSuites([string]$SetupRegHiv) {
    # The names that text-mode setup writes to ProductSuite, one for each bit. Without Enterprise, for example, Windows
    # takes itself for the Standard edition
    $names = 'Small Business', 'Enterprise', 'BackOffice', 'CommunicationServer', 'Terminal Server', 'Small Business(Restricted)', 'EmbeddedNT', 'DataCenter', '', 'Personal', 'Blade'
    $mask = [BitConverter]::ToUInt32((Get-ProductData $SetupRegHiv), 12)
    for ($i = 0; $i -lt $names.Count; $i++) { if ($names[$i] -and $mask -band (1 -shl $i)) { $names[$i] } }
}

function Get-SystemPrefix([string]$SetupRegHiv, [string]$Major, [string]$Minor, [bool]$Server, [bool]$X64) {
    # The evaluation time and the processor licence of the media
    $data = Get-ProductData $SetupRegHiv
    $minutes = [BitConverter]::ToUInt32($data, 0)
    $processors = [BitConverter]::ToUInt32($data, 8)
    if (-not $processors) { $processors = if ($Server -and "$Major.$Minor" -eq '5.0') { 4 } else { 2 } }
    if ($minutes) { Write-Host "This is evaluation media: Windows will expire $([math]::Round($minutes / 1440)) days after setup" -ForegroundColor Yellow }
    if ("$Major.$Minor" -eq '5.2') { , $InfHive::MakeSystemPrefix52($minutes, $processors, $Server, $X64) }
    else { , $InfHive::MakeSystemPrefix($minutes, $processors, $Server) }
}

function Get-SetupKey([string]$Src, $Sif, [string]$ProductKey) {
    # The product key line of the answer file. 2000 calls it ProductID
    $xp = (Get-SifValue $Sif 'setupdata' 'MinorVersion') -ne '0'
    $entry = if ($xp) { 'ProductKey' } else { 'ProductID' }
    if ($ProductKey) { return "$entry=`"$($ProductKey.ToUpperInvariant())`"" }
    $setupp = Join-Path $Src 'SETUPP.INI'
    $mediaPid = if (Test-Path -LiteralPath $setupp) { "$(Get-SifValue (Get-SifSections (Read-AnsiLines $setupp)) 'pid' 'Pid')" }
    # GUI setup of XP SP3 lets you leave the key for later. In an answer file, that is this key
    $sp3 = (Get-SifValue $Sif 'setupdata' 'MinorVersion') -eq '1' -and (Get-SifValue $Sif 'setupdata' 'DriverCabName') -match 'sp3\.cab'
    if ($sp3 -and $mediaPid -notmatch '270$') { return "$entry=`"00000-00000-00000-00000-00000`"" }
    throw 'This media cannot be installed unattended without a product key. Give one with -ProductKey'
}

function Write-UnattendedAnswers([string]$Path, [string]$KeyLine, [string]$UserName, [string]$ComputerName, [string]$Resolution, [string]$WindowsFolder, [string]$SoftwareInf, [string[]]$ExtraLines, [bool]$Server) {
    # The time zone of this computer, by the number that HIVESFT.INF gives it. 85 is London
    $zone = 85; $pattern = 'Time Zones\\' + [regex]::Escape((Get-TimeZone).Id) + '"?\s*,\s*"?Index"?\s*,[^,]*,\s*(\d+)'
    foreach ($l in (Read-AnsiLines $SoftwareInf)) { if ($l -match $pattern) { $zone = [int]$Matches[1]; break } }
    $lines = @(
        '[Unattended]', 'UnattendMode=FullUnattended', 'UnattendSwitch="yes"', 'OemSkipEula=Yes', 'OemPreinstall=No'
        "TargetPath=\$WindowsFolder", 'DriverSigningPolicy=Ignore', 'WaitForReboot="No"', ''
        '[GuiUnattended]', 'AdminPassword=*', 'AutoLogon=Yes', 'AutoLogonCount=1', 'OemSkipRegional=1', 'OemSkipWelcome=1', "TimeZone=$zone", ''
        '[UserData]', "FullName=`"$UserName`"", 'OrgName=""', "ComputerName=$ComputerName", $KeyLine, ''
        '[Identification]', 'JoinWorkgroup=WORKGROUP', '', '[Networking]', 'InstallDefaultComponents=Yes', ''
        '[GuiRunOnce]', "Command0=`"wscript.exe C:\$WindowsFolder\system32\usetupng.vbs`"", ''
    )
    if ($Resolution) {
        $x, $y = $Resolution.Split('x')
        $lines += '[Display]', 'BitsPerPel=32', "Xresolution=$x", "Yresolution=$y", 'Vrefresh=60'
    }
    # Server editions ask for the licensing mode. This is what setup itself proposes
    if ($Server) { $lines += '', '[LicenseFilePrintData]', 'AutoMode=PerServer', 'AutoUsers=5' }
    if ($ExtraLines) { $lines += @('') + $ExtraLines }
    [IO.File]::WriteAllLines($Path, [string[]]$lines, [Text.Encoding]::GetEncoding(28591))
}

function Write-FirstLogonScript([string]$Path, [string]$UserName, $Patches) {
    # GUI setup cannot create users. This runs once, when Administrator logs on after setup: it creates the user and
    # restarts into its account. Before the restart it runs the code of the patches, each one in a Sub of its own
    $script = @'
Option Explicit
Dim name, net, admins, computer, user, reg, os, winlogon
name = "@NAME@"
winlogon = "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon\"
Set net = CreateObject("WScript.Network")
Set reg = CreateObject("WScript.Shell")
If LCase(net.UserName) = LCase(name) Then WScript.Quit
Set computer = GetObject("WinNT://" & net.ComputerName & ",computer")
Set user = computer.Create("user", name)
user.FullName = name
user.SetInfo
user.Put "UserFlags", user.Get("UserFlags") Or &H10000
user.SetInfo
' The name of the Administrators group depends on the language
admins = GetObject("winmgmts:root\cimv2:Win32_SID.SID='S-1-5-32-544'").AccountName
GetObject("WinNT://" & net.ComputerName & "/" & admins & ",group").Add "WinNT://" & net.ComputerName & "/" & name
reg.RegWrite winlogon & "DefaultUserName", name
reg.RegWrite winlogon & "DefaultDomainName", net.ComputerName
reg.RegWrite winlogon & "DefaultPassword", ""
reg.RegWrite winlogon & "AutoAdminLogon", "1"
On Error Resume Next
reg.RegDelete winlogon & "AutoLogonCount"
On Error GoTo 0
@PATCHES@For Each os In GetObject("winmgmts:{impersonationLevel=impersonate,(Shutdown)}!root\cimv2").InstancesOf("Win32_OperatingSystem")
    os.Win32Shutdown 6
Next
'@
    $code = ''; $n = 0
    foreach ($p in @($Patches | Where-Object { $_.FirstLogon })) { $n++; $code += "' $($p.Name)`nPatch$n`nSub Patch$n`n$($p.FirstLogon)`nEnd Sub`n" }
    Write-DebugLog "Writing $Path"
    [IO.File]::WriteAllText($Path, ($script.Replace('@PATCHES@', $code).Replace('@NAME@', $UserName) -replace '\r?\n', "`r`n"), [Text.Encoding]::GetEncoding(28591))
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

function Import-SetupPatches([string]$Folder, $Setup, [string[]]$Skip, [string[]]$Add, [switch]$AllOptional) {
    # Every .ps1 file of the folder is a patch: a script that returns a hashtable. docs\patches.md describes it. Returns the
    # ones for this media, by file name. A patch that cannot be used stops here, before anything has been changed. Optional
    # patches are only returned if they are in $Add, or with -AllOptional, which is for showing them
    $files = @(Get-ChildItem -LiteralPath $Folder -Filter '*.ps1' -File -ErrorAction SilentlyContinue | Sort-Object Name)
    foreach ($s in @($Skip) + @($Add)) { if ($s -and $s -notin $files.BaseName) { throw "There is no patch $s. There are: $($files.BaseName -join ', ')" } }
    foreach ($s in $Add) { if ($s -in $Skip) { throw "The patch $s is in -AddPatches and in -SkipPatches" } }
    foreach ($f in $files) {
        $patch = @(& $f.FullName)
        if ($patch.Count -ne 1 -or $patch[0] -isnot [hashtable]) { throw "$($f.FullName) has to return one hashtable" }
        $patch = $patch[0]
        foreach ($k in $patch.Keys) {
            $type = switch ($k) { 'Description' { [string] } 'FirstLogon' { [string] } 'Optional' { [bool] } { $_ -in 'AppliesTo', 'Registry', 'Answers' } { [scriptblock] } }
            if (-not $type) { throw "$($f.Name) has an unknown entry: $k" }
            if ($patch[$k] -isnot $type) { throw "$k of $($f.Name) has to be a $($type.Name)" }
        }
        if (-not $patch.AppliesTo) { throw "$($f.Name) has no AppliesTo" }
        $patch.Name = $f.BaseName
        if ($f.BaseName -in $Skip) { Write-DebugLog "Patch $($f.BaseName): skipped with -SkipPatches"; continue }
        if ($patch.Optional -and $f.BaseName -notin $Add -and -not $AllOptional) { Write-DebugLog "Patch $($f.BaseName): optional, and not in -AddPatches"; continue }
        $applies = & $patch.AppliesTo $Setup
        # Somebody asked for this one, so do not leave it out without a word
        if (-not $applies -and $f.BaseName -in $Add) { throw "The patch $($f.BaseName) cannot be used with this media and these options: $($patch.Description)" }
        if (-not $applies) { Write-DebugLog "Patch $($f.BaseName): not for this installation"; continue }
        $patch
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
