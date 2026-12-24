<#
.SYNOPSIS
    Makes a copy of an installed VHD with no boot data, for testing tools that create the boot configuration.
.DESCRIPTION
    The copy has no NTLDR, NTDETECT.COM or BOOT.INI, no active partition and no MBR boot code. The original is not changed.
.PARAMETER Attach
    Leaves the copy attached without a drive letter.
#>
param(
    [Parameter(Mandatory)][string]$VhdPath,
    [Parameter(Mandatory)][string]$CopyPath,
    [int]$PartitionNumber = 1,
    [switch]$Attach,
    [switch]$Force
)
. "$PSScriptRoot\lib\Common.ps1"
Assert-Administrator
$VhdPath = (Resolve-Path -LiteralPath $VhdPath).ProviderPath
$CopyPath = Resolve-FullPath $CopyPath
if ($CopyPath -eq $VhdPath) { throw 'The copy has to be another file' }
if (Test-Path -LiteralPath $CopyPath) {
    if (-not $Force) { throw "$CopyPath already exists. Use -Force to replace it" }
    Dismount-IfAttached $CopyPath
}
Copy-Item -LiteralPath $VhdPath $CopyPath -Force
$disk = Mount-VHD -Path $CopyPath -NoDriveLetter -Passthru | Get-Disk
$ok = $false
try { Clear-BootData $disk.Number $PartitionNumber; $ok = $true }
finally { if (-not ($Attach -and $ok)) { Dismount-VHD -Path $CopyPath } }
if ($Attach) { Write-Host "$CopyPath is attached as disk $($disk.Number), without drive letters" -ForegroundColor Green }
else { Write-Host "$CopyPath is ready" -ForegroundColor Green }
