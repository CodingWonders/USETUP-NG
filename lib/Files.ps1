# Files: expanding the media, deciding where each file goes, and copying it

function Invoke-Expand([string[]]$Arguments, [string]$What) {
    # By full path: Git and MSYS2 have another expand on the PATH
    $expand = Join-Path $env:SystemRoot 'System32\expand.exe'
    Write-DebugLog "$expand $Arguments"
    & $expand @Arguments | ForEach-Object { if ($DebugLog -and "$_".Trim()) { Write-DebugLog "expand: $_" } }
    if ($LASTEXITCODE -ne 0) { throw "expand failed with exit code $LASTEXITCODE for $What" }
}

function Invoke-Robocopy([string]$Log, [string]$Src, [string]$Dst, [string[]]$Names, [string[]]$Extra) {
    # With -DebugLog, every file and folder is listed
    if ($DebugLog) { $Extra = @($Extra | Where-Object { $_ -notin '/NFL', '/NDL' }) }
    # One thread for each processor. Robocopy takes from 1 to 128
    $threads = [Math]::Max(1, [Math]::Min(128, [int]$env:NUMBER_OF_PROCESSORS))
    $rcArgs = @($Src, $Dst) + $Names + $Extra + @('/R:1', '/W:1', '/NP', "/MT:$threads")
    Write-DebugLog "robocopy $rcArgs"
    robocopy @rcArgs | Tee-Object -FilePath $Log -Append | Out-Host
    if ($LASTEXITCODE -ge 8) { throw "robocopy failed with exit code $LASTEXITCODE ($Src -> $Dst)" }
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

function Copy-ExpandedMedia([string]$Log, [string]$From, [string]$To) {
    # A folder of the media with its subfolders. Compressed files are expanded, and get their long name
    Invoke-Robocopy $Log $From $To @('*.*') @('/E', '/XF', '*_', '/A-:R', '/NFL', '/NDL')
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

function New-WorkFolder([string]$Folder) {
    # Folder for the expanded files, the hives and the log. Without a name, a new one in TEMP
    $own = -not $Folder
    $Folder = if ($own) { Join-Path ([IO.Path]::GetTempPath()) ('nt5setup_' + [guid]::NewGuid().ToString('N').Substring(0, 8)) } else { Resolve-FullPath $Folder }
    $staging = Join-Path $Folder 'staging'
    # Dir32 is where the 32-bit files of x64 media go, inside the staging folder. They stay apart: many have the name of a
    # 64-bit one
    $work = @{ Folder = $Folder; Own = $own; Staging = $staging; Dir32 = '_i386'; Cabs = Join-Path $staging '_cabs'; Hives = Join-Path $Folder 'hives'; Log = Join-Path $Folder 'robocopy.log' }
    foreach ($p in $work.Staging, $work.Hives) {
        # Only an empty or missing folder is used, so that files of another installation are not mixed in or lost
        if ((Test-Path -LiteralPath $p) -and (Get-ChildItem -LiteralPath $p -Force | Select-Object -First 1)) { throw "$p is not empty. Give another -WorkFolder" }
        New-Item -ItemType Directory -Force $p | Out-Null
        Write-DebugLog "Work folder: $p"
    }
    return $work
}

function Remove-WorkFolder([hashtable]$Work, [bool]$Delete) {
    # Only the one in TEMP. A folder that somebody named is theirs
    if (-not $Work -or -not $Work.Own -or -not (Test-Path -LiteralPath $Work.Folder)) { return }
    if ($Delete) { Write-DebugLog "Deleting the work folder $($Work.Folder)"; Remove-Item -LiteralPath $Work.Folder -Recurse -Force -Confirm:$false }
    else { Write-Host "Work folder kept: $($Work.Folder)" }
}

function Expand-SetupMedia([hashtable]$Media, [hashtable]$Work) {
    Copy-ExpandedMedia $Work.Log $Media.Folder $Work.Staging
    if ($Media.X64) { Copy-ExpandedMedia $Work.Log $Media.Folders[1] (Join-Path $Work.Staging $Work.Dir32) }
    # Files that are not in I386 itself come from the driver cabinets. The service pack cabinet is listed last and wins
    New-Item -ItemType Directory -Force $Work.Cabs | Out-Null
    foreach ($cab in "$(Get-SifValue $Media.Sif 'setupdata' 'DriverCabName')".Split(',')) {
        $cabPath = Join-Path $Work.Staging $cab.Trim()
        if ($cab.Trim() -and (Test-Path -LiteralPath $cabPath)) {
            Invoke-Expand @($cabPath, '-F:*', $Work.Cabs) $cabPath
            Write-Host "Extracted $cab"
        }
    }
}

function Get-SourceDisks([hashtable]$Media, [string]$Dir32) {
    # Dirs: folder of each source disk, relative to the staging folder. $null means that it is on another CD
    # Tags: names of the files in the root that tell setup which CD it is
    $diskDirs = @{}; $cdTags = @(); $mainFolder = $Media.MainFolder
    foreach ($s in 'sourcedisksnames', "sourcedisksnames.$($Media.SectionSuffix)") {
        foreach ($l in $Media.Sif[$s]) {
            if ($l -notmatch '^([^=\s]+)\s*=\s*(.*)$') { continue }
            $id = $Matches[1]; $f = @($Matches[2].Split(','))
            $path = if ($f.Count -gt 3) { $f[3].Trim().Trim('"').Trim('\') } else { '' }
            if ($path -eq $mainFolder) { $cdTags += (Expand-SifString $Media.Sif $f[1]).Trim().Trim('"').TrimStart('\') }
            $diskDirs[$id] = if ($path -eq '' -or $path -eq $mainFolder) { '' } elseif ($path -like "$mainFolder\*") { $path.Substring($mainFolder.Length + 1) }
                elseif ($Media.X64 -and "$path\" -like 'i386\*') { $Dir32 + $path.Substring(4) } else { $null }
        }
    }
    return @{ Dirs = $diskDirs; Tags = @($cdTags | Where-Object { $_ } | Sort-Object -Unique) }
}

function Get-FileList([hashtable]$Media, [hashtable]$Work, [hashtable]$Hardware, [string]$Windows, [hashtable]$DiskDirs) {
    # Makes the folders of Windows, and decides which files go where. The first entry for a target name wins
    $sif = $Media.Sif; $staging = $Work.Staging
    $dirs = @{}
    foreach ($l in $sif['winntdirectories']) { if ($l -match '^(\d+)\s*=\s*"?([^"]*)"?') { $code = $Matches[1]; $dirs[$code] = (Expand-SifString $sif $Matches[2]).Trim().TrimStart('\') } }
    foreach ($d in $dirs.Values) { Write-DebugLog "Folder $(Join-Path $Windows $d)"; New-Item -ItemType Directory -Force (Join-Path $Windows $d) | Out-Null }

    $missing = New-Object System.Collections.Generic.List[string]
    $otherCd = New-Object System.Collections.Generic.List[string]
    # Files that keep their name, by source and target folder, and the ones that get another
    $groups = @{}; $renamed = New-Object System.Collections.Generic.List[object]; $seen = @{}
    function Add-File([string]$Name, [string]$DirCode, [string]$NewName, [string]$SubDir) {
        $NewName = if ($NewName) { Expand-SifString $sif $NewName } else { $Name }
        $key = "$NewName|$DirCode".ToLowerInvariant()
        if ($seen.ContainsKey($key)) { return }
        # expand.exe gives files their stored long name, so a renamed file may already have its final name
        # A 32-bit file is only looked for among the 32-bit ones: a 64-bit one in its place would go unnoticed
        $folders = @(Join-Path $staging $SubDir)
        if ("$SubDir\" -notlike "$($Work.Dir32)\*") { $folders += $staging, $Work.Cabs }
        foreach ($folder in $folders) {
            foreach ($n in @($Name, $NewName | Select-Object -Unique)) {
                if (-not [IO.File]::Exists((Join-Path $folder $n))) { continue }
                $seen[$key] = $true
                $folder = $folder.TrimEnd('\')
                if ($DebugLog) { Write-DebugLog "File $(Join-Path $folder $n) -> $(Join-Path (Join-Path $Windows $dirs[$DirCode]) $NewName)" }
                if ($n -eq $NewName) {
                    $pk = "$folder|$DirCode"
                    if (-not $groups.ContainsKey($pk)) { $groups[$pk] = New-Object System.Collections.Generic.List[string] }
                    $groups[$pk].Add($n)
                } else { $renamed.Add([pscustomobject]@{ From = Join-Path $folder $n; To = Join-Path (Join-Path $Windows $dirs[$DirCode]) $NewName }) }
                return
            }
        }
        $missing.Add($Name)
    }

    # Kernel, HAL and class drivers, as [SpecialFiles] and [hal] describe. They go first: [hal] names win
    $special = if ($Hardware.ComputerType -like '*_mp') { 'Multiprocessor', 'MPKrnlPa' } else { 'Uniprocessor', 'UPKrnlPa' }
    $lines = @($Hardware.HalLine) + @(($special + 'mouseclass', 'keyboardclass') | ForEach-Object { Get-SifValue $sif 'specialfiles' $_ })
    foreach ($l in $lines) {
        if (-not $l) { continue }
        $f = @($l.Split(',') | ForEach-Object { $_.Trim() })
        Add-File $f[0] $f[1] $(if ($f.Count -gt 2) { $f[2] } else { '' }) ''
    }
    # Drivers of the hardware, listed in [files.<name>], or in the .Load sections for most SCSI miniports
    foreach ($d in ($Hardware.Bus + $Hardware.BootDrivers + (Get-InputDrivers $sif) + 'i8042', 'vga', 'video')) {
        foreach ($l in $sif["files.$d"]) { $f = @($l.Split(',') | ForEach-Object { $_.Trim() }); if ($f.Count -ge 2) { Add-File $f[0] $f[1] '' '' } }
    }
    foreach ($d in $Hardware.BootDrivers) { foreach ($l in (Get-DriverLine $sif $d)) { Add-File $l.Split(',')[0].Trim() '4' '' '' } }
    # Code pages, case table and fonts of the language. Fonts go to the folder their own entry names
    $fileSections = 'sourcedisksfiles', "sourcedisksfiles.$($Media.SectionSuffix)"
    foreach ($l in $sif['nls']) {
        if ($l -notmatch '^(\w+)\s*=\s*(.+)$' -or $Matches[1] -eq 'DefaultLayout') { continue }
        foreach ($n in $Matches[2].Split(',')) {
            $n = $n.Trim()
            if ($n -match '\.nls$') { Add-File $n '2' '' '' }
            elseif ($n -match '\.fon$') {
                $entry = $fileSections | ForEach-Object { Get-SifValue $sif $_ $n } | Select-Object -First 1
                $code = if ($entry) { $entry.Split(',')[7].Trim() }
                if ($code) { Add-File $n $code '' '' }
            }
        }
    }
    # The rest. Field 7 is the target folder, field 9 what to do in a clean installation (0: copy, 2: copy if it does not
    # exist, 1: only over an existing file, 3: never; empty: the file depends on the hardware or language) and field 10 its new name
    foreach ($secName in $fileSections) {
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
            $diskDir = $DiskDirs[$f[0]]
            Add-File $name $f[7] $(if ($f.Count -gt 10) { $f[10] } else { '' }) (Join-Path "$diskDir\" $f[1])
            if ($missing.Count -gt $before -and $DiskDirs.ContainsKey($f[0]) -and $null -eq $diskDir) { $missing.RemoveAt($before); $otherCd.Add($name); Write-DebugLog "On another CD: $name" }
        }
    }
    return @{ Dirs = $dirs; Groups = $groups; Renamed = $renamed; Missing = $missing; OtherCd = $otherCd }
}

function Copy-FileList([hashtable]$List, [hashtable]$Media, [hashtable]$Work, [string]$Windows, [hashtable]$DiskDirs) {
    foreach ($pk in $List.Groups.Keys) {
        $from, $dirCode = $pk.Split('|')
        $names = $List.Groups[$pk]
        for ($i = 0; $i -lt $names.Count; $i += 60) {
            Invoke-Robocopy $Work.Log $from (Join-Path $Windows $List.Dirs[$dirCode]).TrimEnd('\') $names.GetRange($i, [Math]::Min(60, $names.Count - $i)).ToArray() @('/NJH', '/NJS', '/NDL')
        }
    }
    foreach ($s in $List.Renamed) { Copy-Item -LiteralPath $s.From $s.To -Force -Confirm:$false; Write-Host "Copied $(Split-Path $s.From -Leaf) as $($s.To)" }
    # Side-by-side assemblies. NT 5.2 has them in cabinets that text-mode setup unpacks to WinSxS, with their folders. Without
    # them, GUI setup stops with error 14001. XP has them in the ASMS folder, and GUI setup installs them
    foreach ($l in $Media.Sif['asmcabs']) {
        if ($l -notmatch '^([^=\s]+)\s*=\s*([^,\s]+)\s*,\s*(\d+)') { continue }
        $cab = $Matches[1]; $diskDir = $DiskDirs[$Matches[2]]; $code = $Matches[3]
        $cabPath = if ($null -ne $diskDir) { Join-Path (Join-Path $Work.Staging $diskDir) $cab }
        if (-not $List.Dirs.ContainsKey($code)) { throw "TXTSETUP.SIF puts $cab in folder $code, which it does not name" }
        if (-not $cabPath -or -not (Test-Path -LiteralPath $cabPath)) { $List.Missing.Add($cab); continue }
        Invoke-Expand @($cabPath, '-F:*', (Join-Path $Windows $List.Dirs[$code])) $cabPath
        Write-Host "Unpacked $cab to $($List.Dirs[$code])"
    }
    Write-Host "Files not found on the media: $($List.Missing.Count)"
    $List.Missing | ForEach-Object { Write-Host "  missing: $_" -ForegroundColor Yellow }
    if ($List.OtherCd.Count) { Write-Host "Files on another CD (optional editions), skipped: $($List.OtherCd.Count)" }
}

function Get-SetupCdSize([string]$CdRoot, [string[]]$Folders) {
    # Size of what Copy-SetupCd copies
    $from = if ($CdRoot.TrimEnd('\') -ne $Folders[0]) { $CdRoot } else { $Folders }
    return [long](Get-ChildItem -LiteralPath $from -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
}

function Copy-SetupCd([string]$Log, [string]$CdRoot, [string[]]$Folders, [string]$MainFolder, [string]$Dst, [string[]]$Tags) {
    # The whole CD, or only its setup folders if that is all the source has. Files lose the read-only attribute of a CD
    New-Item -ItemType Directory -Force $Dst | Out-Null
    $quiet = @('/E', '/A-:R', '/NFL', '/NDL')
    # No backslash at the end, except for a drive: Windows PowerShell passes "C:\my cd\" to robocopy with a wrong quote
    $CdRoot = $CdRoot.TrimEnd('\') -replace ':$', ':\'
    if ($CdRoot -ne $Folders[0]) {
        Invoke-Robocopy $Log $CdRoot $Dst @('*.*') ($quiet + @('/XD', 'System Volume Information', '$RECYCLE.BIN'))
    } else {
        Invoke-Robocopy $Log $Folders[0] (Join-Path $Dst $MainFolder) @('*.*') $quiet
        if ($Folders.Count -gt 1) { Invoke-Robocopy $Log $Folders[1] (Join-Path $Dst 'I386') @('*.*') $quiet }
    }
    # Setup knows its CD by these files in the root, and only looks at their names
    foreach ($t in $Tags) {
        $to = Join-Path $Dst $t
        if (-not (Test-Path -LiteralPath $to)) { Write-DebugLog "The source has no $t, which marks the setup CD: making an empty one"; [IO.File]::WriteAllBytes($to, [byte[]]@()) }
    }
    [IO.File]::SetAttributes($Dst, [IO.FileAttributes]'Directory, Hidden')
}
