# Loads the patches of the patches folder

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
