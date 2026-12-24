<#
.SYNOPSIS
    Removes the test machines that Start-IsoTest.ps1 made, in Hyper-V and VMware, with their disks.
.DESCRIPTION
    It shows what it found and asks once before it deletes anything. Machines that are on are turned off without shutting
    Windows down. Deleted files do not go to the Recycle Bin. It only looks at the output folder of the JSON file, and
    there only at folders with a name that Start-IsoTest.ps1 gives. Do not run it while Start-IsoTest.ps1 is building.
.PARAMETER Name
    Only these machines: names of configurations, or names of machines. It can have wildcards. By default, all of them.
.PARAMETER Force
    Does not ask.
.PARAMETER ConfigFile
    The JSON file that Start-IsoTest.ps1 used.
.EXAMPLE
    .\Remove-IsoTest.ps1 -WhatIf
.EXAMPLE
    .\Remove-IsoTest.ps1 w2k-it-sp4
.EXAMPLE
    .\Remove-IsoTest.ps1 xp-*
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Position = 0)][ValidatePattern('^[A-Za-z0-9._* -]+$')][string[]]$Name = '*',
    [switch]$Force,
    [string]$ConfigFile = (Join-Path $PSScriptRoot 'configs.json')
)
$ErrorActionPreference = 'Stop'
# Only this script looks at -WhatIf. Otherwise PowerShell also skips things that change nothing, like ForEach-Object Path
$dryRun = [bool]$WhatIfPreference
$WhatIfPreference = $false

$ConfigFile = (Resolve-Path -LiteralPath $ConfigFile).ProviderPath
$out = ([IO.File]::ReadAllText($ConfigFile) | ConvertFrom-Json).defaults.outputFolder
if (-not $out) { throw "$ConfigFile has no outputFolder" }
if (-not [IO.Path]::IsPathRooted($out)) { $out = Join-Path (Split-Path $ConfigFile) $out }
$out = [IO.Path]::GetFullPath($out).TrimEnd('\')

$me = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $dryRun -and -not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    # The same script in a new, elevated window. Base64 avoids any trouble with quotes and spaces
    $quote = { "'" + ("$args" -replace "'", "''") + "'" }
    $command = "& $(& $quote $PSCommandPath) -Name $((@($Name) | ForEach-Object { & $quote $_ }) -join ',') -ConfigFile $(& $quote $ConfigFile)"
    if ($Force) { $command += ' -Force' }
    $shell = (Get-Process -Id $PID).Path
    if ((Split-Path $shell -Leaf) -notin 'powershell.exe', 'pwsh.exe') { $shell = 'powershell.exe' }
    $code = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    Start-Process $shell -Verb RunAs -ArgumentList '-NoExit', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $code
    Write-Host 'Continuing in a new window with administrator rights'
    return
}

# ---- What there is
$vmw = (Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\VMware, Inc.\VMware Workstation', 'HKLM:\SOFTWARE\VMware, Inc.\VMware Workstation' -ErrorAction SilentlyContinue | Select-Object -First 1).InstallPath
$vmrun = @($vmw, "$env:ProgramFiles\VMware\VMware Workstation", "${env:ProgramFiles(x86)}\VMware\VMware Workstation") | Where-Object { $_ } |
    ForEach-Object { Join-Path $_ 'vmrun.exe' } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
function Get-RunningVmx { if ($vmrun) { @(& $vmrun list | Select-Object -Skip 1) } }

$hyperV = @()
if (Get-Command Get-VM -ErrorAction SilentlyContinue) {
    $hyperV = @(Get-VM | ForEach-Object { [pscustomobject]@{ Vm = $_; Disks = @(Get-VMHardDiskDrive -VM $_ | ForEach-Object Path) } })
}
$running = @(Get-RunningVmx)
$items = foreach ($d in Get-ChildItem -LiteralPath $out -Directory -ErrorAction SilentlyContinue | Sort-Object Name) {
    # Only a name with a date and time, as Start-IsoTest.ps1 makes them, and never a link to another place
    if ($d.Name -notmatch '^([A-Za-z0-9._-]+) \d{4}-\d{2}-\d{2} \d{6}$' -or $d.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
    $config = $Matches[1]
    if (-not ($Name | Where-Object { $config -like $_ -or $d.Name -like $_ })) { continue }
    $inside = "$($d.FullName)\"
    $vm = @($hyperV | Where-Object { @($_.Disks | Where-Object { $_.StartsWith($inside, [StringComparison]::OrdinalIgnoreCase) }) })
    $vmx = @(Get-ChildItem -LiteralPath $d.FullName -Filter '*.vmx' -File | ForEach-Object FullName)
    $problem = ''
    if ($vm.Count -gt 1 -or $vmx.Count -gt 1) { $problem = 'more than one machine uses this folder' }
    elseif ($vm -and @($vm[0].Disks | Where-Object { -not $_.StartsWith($inside, [StringComparison]::OrdinalIgnoreCase) })) { $problem = 'the machine has a disk in another folder' }
    elseif (-not $vm -and @(Get-ChildItem -LiteralPath $d.FullName -Filter '*.vhd' -File | Where-Object { (Get-DiskImage -ImagePath $_.FullName -ErrorAction SilentlyContinue).Attached })) { $problem = 'its disk is attached to this computer: it may still be being built' }
    [pscustomobject]@{
        Name    = $d.Name
        Kind    = $(if ($vm) { 'Hyper-V' } elseif ($vmx) { 'VMware' } else { 'only files' })
        On      = $(if ($vm) { "$($vm[0].Vm.State)" -ne 'Off' } elseif ($vmx) { $running -contains $vmx[0] } else { $false })
        GB      = [math]::Round((Get-ChildItem -LiteralPath $d.FullName -Recurse -File -Force | Measure-Object Length -Sum).Sum / 1GB, 1)
        Problem = $problem
        Folder  = $d.FullName
        Vm      = $(if ($vm) { $vm[0].Vm })
        Vmx     = $(if ($vmx) { $vmx[0] })
    }
}
$items = @($items)
if (-not $items) { Write-Host "There are no test machines to remove in $out"; return }
$items | Format-Table Name, Kind, On, GB, Problem -AutoSize | Out-Host
$todo = @($items | Where-Object { -not $_.Problem })
if ($todo.Count -lt $items.Count) { Write-Warning "$($items.Count - $todo.Count) will be left as they are, for the reason in the Problem column" }
if (-not $todo) { return }
$total = [math]::Round(($todo | Measure-Object GB -Sum).Sum, 1)
if ($dryRun) { Write-Host "Without -WhatIf, $($todo.Count) would be deleted ($total GB). Nothing was changed"; return }
if (-not $Force) {
    $answer = Read-Host "Delete these $($todo.Count) for good, with their disks ($total GB)? Type YES"
    if ($answer -cne 'YES') { Write-Host 'Nothing was changed'; return }
}

# ---- Removal. A failure does not stop the others
$failed = 0
foreach ($i in $todo) {
    try {
        if ($i.Vm) {
            Get-CimInstance Win32_Process -Filter "Name='vmconnect.exe'" | Where-Object { $_.CommandLine -like "*$($i.Vm.Id)*" } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -Confirm:$false }
            if ("$((Get-VM -Id $i.Vm.Id).State)" -ne 'Off') { Stop-VM -VM $i.Vm -TurnOff -Force -Confirm:$false }
            Remove-VM -VM $i.Vm -Force -Confirm:$false
        } elseif ($i.Vmx) {
            if (-not $vmrun) { throw 'vmrun.exe of VMware was not found, so it is not known whether the machine is on' }
            if (@(Get-RunningVmx) -contains $i.Vmx) { [void](Start-Process $vmrun -ArgumentList "-T ws stop `"$($i.Vmx)`" hard" -WindowStyle Hidden -PassThru).WaitForExit(30000) }
            if (@(Get-RunningVmx) -contains $i.Vmx) { throw 'VMware did not turn the machine off' }
            Get-Process vmware -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle.StartsWith("$($i.Name) -") -or $_.MainWindowTitle.StartsWith("$($i.Vmx) -") } | ForEach-Object { [void]$_.CloseMainWindow() }
        }
        # The files can stay in use for some seconds after the machine is off
        for ($n = 1; Test-Path -LiteralPath $i.Folder; $n++) {
            try { Remove-Item -LiteralPath $i.Folder -Recurse -Force -Confirm:$false } catch { if ($n -ge 15) { throw }; Start-Sleep 1 }
        }
        Write-Host "Deleted $($i.Name)" -ForegroundColor Green
    } catch { $failed++; Write-Host "FAILED $($i.Name): $_" -ForegroundColor Red }
}
Write-Host "=== $($todo.Count - $failed) of $($todo.Count) deleted" -ForegroundColor $(if ($failed) { 'Yellow' } else { 'Green' })
