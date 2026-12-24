# Registry: the hives that text-mode setup would leave. lib\InfHive.cs does the work on them, and is in $InfHive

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

function Set-SetupState([hashtable]$Media, [hashtable]$Work, [hashtable]$Target, [int]$RDisk) {
    # What text-mode setup leaves for the kernel and for GUI setup
    $sif = $Media.Sif; $part = $Target.Partition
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
    $InfHive::SetBinary('SYSTEM', 'MountedDevices', '\DosDevices\C:', [byte[]]([BitConverter]::GetBytes([uint32]$Target.Disk.Signature) + [BitConverter]::GetBytes([uint64]$part.Offset)))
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
}

function Set-LicenceData([hashtable]$Media, [hashtable]$Work) {
    $setupReg = Join-Path $Work.Staging 'SETUPREG.HIV'
    $InfHive::SetBinary('SYSTEM', 'Setup', 'SystemPrefix', (Get-SystemPrefix $setupReg $Media.Major $Media.Minor $Media.Server $Media.X64))
    $suites = @(Get-ProductSuites $setupReg)
    if ($suites) {
        Write-Host "Product suites: $($suites -join ', ')"
        $InfHive::SetMultiString('SYSTEM', 'ControlSet001\Control\ProductOptions', 'ProductSuite', [string[]]$suites)
    }
    # The product ID base of the media, which GUI setup needs to accept its product key
    $setupp = Join-Path $Work.Staging 'SETUPP.INI'
    if (Test-Path -LiteralPath $setupp) {
        $mediaPid = Get-SifValue (Get-SifSections (Read-AnsiLines $setupp)) 'pid' 'Pid'
        if ($mediaPid) { $InfHive::SetString('SYSTEM', 'Setup\Pid', 'Pid', $mediaPid, $false) }
    }
}

function New-SetupHives([hashtable]$Media, [hashtable]$Work, [hashtable]$Target, [hashtable]$Hardware, [int]$RDisk, $Patches, [hashtable]$Setup) {
    # Builds the hives in the work folder and saves them to the config folder of the new Windows
    Import-InfHive
    $InfHive::Trace = if ($DebugLog) { [Action[string]] { param($Text) Write-DebugLog $Text } } else { $null }
    $InfHive::EnablePrivileges()
    $InfHive::InfEncoding = $Media.Ansi
    $InfHive::ResetCounters()
    $config = Join-Path $Setup.System32 'config'
    $hives = 'SYSTEM', 'SOFTWARE', 'DEFAULT', 'USERDIFF'
    foreach ($h in $hives) { $InfHive::OpenHive($h, (Join-Path $Work.Hives "$h.hiv")) }
    try {
        foreach ($l in $Media.Sif['hiveinfs.fresh']) {
            if ($l -notmatch '^AddReg\s*=\s*([^,]+),(.+)$') { continue }
            $inf = Join-Path $Work.Staging $Matches[1].Trim(); $section = $Matches[2].Trim()
            $before = $InfHive::Applied
            Write-DebugLog "Applying $inf [$section]"
            $InfHive::ApplyInf($inf, $section)
            Write-Host ('{0} [{1}]: {2} entries' -f (Split-Path $inf -Leaf), $section, ($InfHive::Applied - $before))
        }
        Write-Host ('Entries applied: {0}, skipped (roots not built): {1}, errors: {2}' -f $InfHive::Applied, $InfHive::Skipped, $InfHive::Errors)
        $InfHive::ErrorLines | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }

        Set-NlsFromSif $Media.Sif
        Set-TextModeHardware $Media.Sif (Join-Path $Work.Staging 'hivesys.inf')
        Copy-SetupRegistryDefaults (Join-Path $Work.Staging 'SETUPREG.HIV')
        Set-SetupState $Media $Work $Target $RDisk
        Set-LicenceData $Media $Work
        foreach ($svc in ($Hardware.Bus + $Hardware.BootDrivers + 'Disk', 'PartMgr', 'ftdisk', 'MountMgr')) { $InfHive::SetDword('SYSTEM', "ControlSet001\Services\$svc", 'Start', 0) }

        foreach ($p in $Patches) { if ($p.Registry) { Write-Host "Patch $($p.Name)"; & $p.Registry $Setup | Out-Host } }

        foreach ($h in 'SYSTEM', 'SOFTWARE', 'DEFAULT') { $InfHive::SaveHive($h, (Join-Path $config "$($h.ToLowerInvariant()).sav")) }
        $InfHive::SetDword('SYSTEM', 'Setup', 'RestartSetup', 0)
        foreach ($h in $hives) { $InfHive::SaveHive($h, (Join-Path $config $h.ToLowerInvariant())) }
    } finally { foreach ($h in $hives) { $InfHive::CloseHive($h) } }
    foreach ($h in 'SAM', 'SECURITY') { $InfHive::SaveEmptyHive((Join-Path $config $h.ToLowerInvariant()), (Join-Path $Work.Hives "$h.hiv")) }
}
