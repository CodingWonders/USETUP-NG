# Turns on kernel debugging over COM1 in the BOOT.INI of a VHD, and connects COM1 of its VM to a named pipe.
# The VM has to be off. Attach with Start-KdBridge.ps1 or WinDbg
param(
    [Parameter(Mandatory)][string]$VhdPath,
    [Parameter(Mandatory)][string]$VmName,
    [string]$PipeName = 'nt5dbg',
    [int]$PartitionNumber = 1
)
. "$PSScriptRoot\..\lib\Common.ps1"
Assert-Administrator
$VhdPath = (Resolve-Path -LiteralPath $VhdPath).ProviderPath
if ((Get-VM -Name $VmName).State -ne 'Off') { throw "$VmName is not off" }
$disk = Mount-VHD -Path $VhdPath -NoDriveLetter -Passthru | Get-Disk
try {
    $volume = (Get-Partition -DiskNumber $disk.Number -PartitionNumber $PartitionNumber).AccessPaths | Where-Object { $_ -like '\\?\Volume*' } | Select-Object -First 1
    $ini = $volume + 'boot.ini'
    $attrs = [IO.File]::GetAttributes($ini)
    $lines = foreach ($l in (Read-AnsiLines $ini)) {
        if ($l -match '^(multi|scsi|signature)\(' -and $l -notmatch '/debug') { $l + ' /debug /debugport=com1 /baudrate=115200' } else { $l }
    }
    [IO.File]::SetAttributes($ini, [IO.FileAttributes]::Normal)
    [IO.File]::WriteAllLines($ini, [string[]]$lines, [Text.Encoding]::GetEncoding(28591))
    [IO.File]::SetAttributes($ini, $attrs)
    $lines | ForEach-Object { Write-Host "boot.ini: $_" }
} finally { Dismount-VHD -Path $VhdPath }
Set-VMComPort -VMName $VmName -Number 1 -Path "\\.\pipe\$PipeName"
Write-Host "COM1 of $VmName -> \\.\pipe\$PipeName"
