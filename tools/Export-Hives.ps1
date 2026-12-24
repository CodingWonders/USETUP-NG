# Copies the registry hives, BOOT.INI and $winnt$.inf out of a VHD (attached read-only) for inspection with regf_inspect.py
param(
    [Parameter(Mandatory)][string]$VhdPath,
    [Parameter(Mandatory)][string]$OutputFolder,
    [string]$WindowsFolder,
    [int]$PartitionNumber = 1
)
. "$PSScriptRoot\..\lib\Common.ps1"
Assert-Administrator
$VhdPath = (Resolve-Path -LiteralPath $VhdPath).ProviderPath
$OutputFolder = Resolve-FullPath $OutputFolder
New-Item -ItemType Directory -Force $OutputFolder | Out-Null
$disk = Mount-VHD -Path $VhdPath -ReadOnly -NoDriveLetter -Passthru | Get-Disk
try {
    $volume = (Get-Partition -DiskNumber $disk.Number -PartitionNumber $PartitionNumber).AccessPaths | Where-Object { $_ -like '\\?\Volume*' } | Select-Object -First 1
    if (-not $WindowsFolder) { $WindowsFolder = 'WINDOWS', 'WINNT' | Where-Object { [IO.File]::Exists("$volume$_\system32\config\system") } | Select-Object -First 1 }
    if (-not $WindowsFolder) { throw 'No Windows folder found. Give it with -WindowsFolder' }
    $files = @('system', 'software', 'default', 'sam', 'security', 'userdiff' | ForEach-Object { "$WindowsFolder\system32\config\$_" }) + "$WindowsFolder\system32\`$winnt`$.inf", 'boot.ini'
    foreach ($rel in $files) {
        if (-not [IO.File]::Exists($volume + $rel)) { Write-Host "Not present: $rel"; continue }
        [IO.File]::Copy($volume + $rel, (Join-Path $OutputFolder (Split-Path $rel -Leaf)), $true)
        Write-Host "Copied $rel"
    }
} finally { Dismount-VHD -Path $VhdPath }
