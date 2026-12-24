# Setup media: finding it, and what TXTSETUP.SIF says about it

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

function Get-SifNames($Sif, [string[]]$Sections) {
    foreach ($s in $Sections) { foreach ($l in $Sif[$s]) { if ($l -match '^([^=\s]+)\s*=') { $Matches[1] } } }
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

function Open-SetupMedia([string]$Source, [hashtable]$Media) {
    # Fills $Media with what the rest needs to know. It is filled as it goes: if this fails halfway, Close-SetupMedia can
    # still dismount the disc
    $Source = (Resolve-Path -LiteralPath $Source).ProviderPath
    if (Test-Path -LiteralPath $Source -PathType Leaf) {
        $Media.Iso = $Source
        try { $Media.Root = Mount-SetupIso $Source }
        catch {
            Write-Warning "$_"
            $Media.IsoFolder = Join-Path ([IO.Path]::GetTempPath()) ('nt5iso_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
            Expand-SetupIso $Source $Media.IsoFolder
            $Media.Root = $Media.IsoFolder
        }
    } else { $Media.Root = $Source }
    $root = $Media.Root
    # An x64 CD has an I386 folder too, for the 32-bit files, but only AMD64 has TXTSETUP.SIF
    $src = @($root, (Join-Path $root 'AMD64'), (Join-Path $root 'I386')) | Where-Object { Test-Path -LiteralPath (Join-Path $_ 'TXTSETUP.SIF') } | Select-Object -First 1
    if (-not $src) { throw "TXTSETUP.SIF was not found in $root or its I386 or AMD64 folder: this is not x86 or x64 setup media of Windows 2000, XP or Server 2003" }
    $src = $src.TrimEnd('\')
    $sif = Get-SifSections (Read-AnsiLines (Join-Path $src 'TXTSETUP.SIF'))
    # INFs are in the ANSI code page of the language, but TXTSETUP.SIF and BOOT.INI are in the OEM one: read it again for
    # the texts and long file names that are not plain ASCII
    $codePage = @{}
    foreach ($c in @('AnsiCodepage', 1252), @('OemCodepage', 437)) {
        $n = if ("$(Get-SifValue $sif 'nls' $c[0])" -match ',\s*(\d+)') { [int]$Matches[1] } else { $c[1] }
        $codePage[$c[0]] = [Text.Encoding]::GetEncoding($n)
    }
    $Media.Ansi = $codePage['AnsiCodepage']; $Media.Oem = $codePage['OemCodepage']
    $sif = Get-SifSections ([IO.File]::ReadAllLines((Join-Path $src 'TXTSETUP.SIF'), $Media.Oem))
    $major = Get-SifValue $sif 'setupdata' 'MajorVersion'; $minor = Get-SifValue $sif 'setupdata' 'MinorVersion'
    $arch = Get-SifValue $sif 'setupdata' 'Architecture'
    if ($major -ne '5') { throw "This media installs Windows NT $major.$minor. Only NT 5.x is supported" }
    if ($arch -and $arch -notin 'i386', 'amd64') { throw "This media is for $arch. Only x86 (i386) and x64 (amd64) are supported" }
    $x64 = $arch -eq 'amd64'
    # Folder of the setup files, and the ending of the sections that are only for this architecture
    $Media.MainFolder = $(if ($x64) { 'AMD64' } else { 'I386' }); $Media.SectionSuffix = $(if ($x64) { 'amd64' } else { 'x86' })
    $Media.Folders = @($src)
    if ($x64) {
        # The 32-bit files of an x64 Windows, and its NTLDR, are in the I386 folder of the same CD
        $src32 = Join-Path (Split-Path $src) 'I386'
        if (-not (Test-Path -LiteralPath $src32)) { throw "This is x64 media, and its I386 folder with the 32-bit files is missing: $src32" }
        $Media.Folders += $src32
    }
    Write-DebugLog "TXTSETUP.SIF: $($sif.Count) sections; code pages: ANSI $($Media.Ansi.CodePage), OEM $($Media.Oem.CodePage)"
    $productType = if ((Get-SifValue $sif 'setupdata' 'ProductType') -in $null, '', '0') { 'winnt' } else { 'servernt' }
    # The name is only a label for BOOT.INI, and it may refer to [Strings]
    $label = Expand-SifString $sif "$(Get-SifValue $sif 'setupdata' 'LoadIdentifier')"
    if (-not $label) { $label = "Windows NT $major.$minor" }
    Write-Host "Setup media: $label (NT $major.$minor, $productType) in $src" -ForegroundColor Cyan
    $sp = if ("$(Get-SifValue $sif 'setupdata' 'DriverCabName')" -match 'sp(\d+)\.cab') { [int]$Matches[1] } else { 0 }
    # x64 Windows came out with SP1 included, and has no cabinet of it
    if ($x64 -and -not $sp) { $sp = 1 }

    $Media.Folder = $src; $Media.Sif = $sif; $Media.Major = $major; $Media.Minor = $minor; $Media.ServicePack = $sp; $Media.X64 = $x64
    $Media.Architecture = $(if ($x64) { 'amd64' } else { 'i386' }); $Media.ProductType = $productType; $Media.Server = $productType -eq 'servernt'; $Media.Label = $label
}

function Close-SetupMedia([hashtable]$Media) {
    if ($Media.Iso) { Dismount-SetupIso $Media.Iso }
    if ($Media.IsoFolder -and (Test-Path -LiteralPath $Media.IsoFolder)) { Write-DebugLog "Deleting $($Media.IsoFolder)"; Remove-Item -LiteralPath $Media.IsoFolder -Recurse -Force -Confirm:$false }
}

function Show-MediaOptions([hashtable]$Media, $Patches) {
    # What -ListOptions shows
    $sif = $Media.Sif
    Write-Host "`nWindows folder: $(Get-SifValue $sif 'setupdata' 'DefaultPath')"
    Write-Host "`nComputer types (-ComputerType):"
    foreach ($n in (Get-SifNames $sif 'hal')) { Write-Host ('  {0,-13} {1}' -f $n, "$(Get-SifValue $sif 'computer' $n)".Split('"')[0]) }
    Write-Host "`nStorage drivers (-BootDrivers):"
    foreach ($n in (@(Get-SifNames $sif 'scsi.load') + @(Get-SifNames $sif 'busextenders.load' | Where-Object { $_ -like '*ide' }) | Sort-Object -Unique)) { Write-Host ('  {0,-13} {1}' -f $n, (Get-SifValue $sif 'scsi' $n)) }
    Write-Host "`nPatches (-SkipPatches leaves them out, and -AddPatches adds the optional ones):"
    foreach ($p in $Patches) { Write-Host ('  {0,-21} {1}{2}' -f $p.Name, $(if ($p.Optional) { 'Optional. ' }), $p.Description) }
    if (-not $Patches) { Write-Host '  none for this media' }
}

function Get-DriverLine($Sif, [string]$Driver) {
    # Lines of a storage driver in the sections that text-mode setup loads drivers from
    foreach ($s in 'busextenders.load', 'scsi.load') { $l = Get-SifValue $Sif $s $Driver; if ($l) { $l } }
}

function Get-SetupHardware($Sif, [string]$ComputerType, [string[]]$BootDrivers) {
    # The hardware that was asked for, once it is known that the media has it
    $halLine = Get-SifValue $Sif 'hal' $ComputerType
    if (-not $halLine) { throw "The media has no computer type $ComputerType. It has: $((Get-SifNames $Sif 'hal') -join ', ')" }
    $known = @(Get-SifNames $Sif 'busextenders.load', 'scsi.load')
    foreach ($d in $BootDrivers) { if ($d -notin $known) { throw "The media has no storage driver $d. Use -ListOptions to see the ones it has" } }
    $acpi = $ComputerType -like 'acpi*'
    $bus = @('pci', 'isapnp'); if ($acpi) { $bus += 'acpi' }
    return @{ ComputerType = $ComputerType; HalLine = $halLine; Acpi = $acpi; Bus = $bus; BootDrivers = $BootDrivers }
}
