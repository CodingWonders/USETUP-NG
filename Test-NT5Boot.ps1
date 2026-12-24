<#
.SYNOPSIS
    Starts a VHD in a new Hyper-V Gen1 VM, opens its console (VMConnect) and saves screenshots of it.
.PARAMETER IsoPath
    Setup CD to insert. GUI setup only needs it if the disk was made with -NoCdCopy.
.PARAMETER ScreenshotSeconds
    When to take the screenshots, in seconds since the VM started.
.PARAMETER NoConnect
    Does not open a VMConnect window.
.PARAMETER RemoveVm
    Turns off and removes the VM at the end. The VHD is kept.
#>
param(
    [Parameter(Mandatory)][string]$VhdPath,
    [string]$IsoPath,
    [string]$VmName = ('NT5-' + [IO.Path]::GetFileNameWithoutExtension($VhdPath)),
    [long]$Memory = 512MB,
    [string]$OutputFolder = (Join-Path (Split-Path $VhdPath) 'screens'),
    [int[]]$ScreenshotSeconds = @(10, 30, 60),
    [switch]$NoConnect,
    [switch]$RemoveVm
)
. "$PSScriptRoot\lib\Common.ps1"
$VhdPath = (Resolve-Path -LiteralPath $VhdPath).ProviderPath
$OutputFolder = Resolve-FullPath $OutputFolder
if (Get-VM -Name $VmName -ErrorAction SilentlyContinue) { throw "There is already a VM named $VmName. Remove it or give another -VmName" }
New-Item -ItemType Directory -Force $OutputFolder | Out-Null
New-Gen1Vm $VmName $VhdPath $OutputFolder $Memory
try {
    if ($IsoPath) { Set-VMDvdDrive -VMName $VmName -Path (Resolve-Path -LiteralPath $IsoPath).ProviderPath }
    Start-VM -Name $VmName
    if (-not $NoConnect) { $console = Connect-VMConsole $VmName }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Write-Host "$VmName started"
    foreach ($t in ($ScreenshotSeconds | Sort-Object)) {
        $left = $t - $clock.Elapsed.TotalSeconds
        if ($left -gt 0) { Start-Sleep -Milliseconds ([int]($left * 1000)) }
        $png = Join-Path $OutputFolder "$VmName`_${t}s.png"
        Save-VMScreen $VmName $png
        Write-Host "Saved $png"
    }
} finally {
    if ($RemoveVm) {
        if ($console -and -not $console.HasExited) { Stop-Process -InputObject $console -Confirm:$false }
        Stop-VM -Name $VmName -TurnOff -Force -ErrorAction SilentlyContinue; Remove-VM -Name $VmName -Force
    }
}
