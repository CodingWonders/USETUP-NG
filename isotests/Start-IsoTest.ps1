<#
.SYNOPSIS
    Builds a disk from one of the configurations in configs.json, and starts it in a new virtual machine.
.DESCRIPTION
    Without -Name, it shows a menu. Every run makes a new disk and a new machine with the time in the name, so it
    never replaces an earlier one. It asks for administrator rights by itself and continues in a new window.
.PARAMETER Name
    Name of one or more configurations. They run one after the other.
.PARAMETER All
    Runs every configuration. If one fails, it goes on with the next, and it shows a summary at the end.
.PARAMETER Platform
    HyperV, VMware, or None to only make the disk. By default, the platform of the configuration, or of "defaults".
.PARAMETER List
    Shows the configurations and changes nothing.
.PARAMETER Options
    More parameters for Install-NT5.ps1, which win over the ones in the JSON file. For example, @{ Resolution = '800x600' }
.PARAMETER NoStart
    Makes the machine but does not start it.
.PARAMETER ConfigFile
    Another JSON file. ISO and output paths that are not absolute are relative to its folder.
.EXAMPLE
    .\Start-IsoTest.ps1 -List
.EXAMPLE
    .\Start-IsoTest.ps1 w2k-it-sp4 -Platform VMware
.EXAMPLE
    .\Start-IsoTest.ps1 -All -Platform VMware
.EXAMPLE
    .\Start-IsoTest.ps1 xp-en-sp3 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Run')]
param(
    [Parameter(Position = 0, ParameterSetName = 'Run')][ValidatePattern('^[A-Za-z0-9._-]+$')][string[]]$Name,
    [Parameter(ParameterSetName = 'Run')][switch]$All,
    [Parameter(ParameterSetName = 'Run')][ValidateSet('HyperV', 'VMware', 'None')][string]$Platform,
    [Parameter(ParameterSetName = 'Run')][hashtable]$Options = @{},
    [Parameter(ParameterSetName = 'Run')][switch]$NoStart,
    [Parameter(Mandatory, ParameterSetName = 'List')][switch]$List,
    [string]$ConfigFile = (Join-Path $PSScriptRoot 'configs.json')
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot
$installer = Join-Path $repo 'Install-NT5.ps1'
. (Join-Path $repo 'lib\Common.ps1')

function Join-Base([string]$Path) {
    if ([IO.Path]::IsPathRooted($Path)) { $Path } else { Join-Path $base $Path }
}

function Get-Tool([string[]]$Paths, [string]$What) {
    foreach ($p in $Paths) { if ($p -and (Test-Path -LiteralPath $p)) { return $p } }
    throw "$What was not found. It is needed for VMware machines"
}

function Get-Preset([string]$Preset) {
    $found = $json.presets.$Preset
    if (-not $found) { throw "$ConfigFile has no preset $Preset. It has: $(@($json.presets.PSObject.Properties.Name) -join ', ')" }
    $found
}

function Get-InstallOptions($Config, [string]$Target) {
    # From the least to the most specific, so the last one wins
    $all = @{}
    foreach ($o in $json.defaults.options, $Config.options, $Config.platforms.$Target) {
        if (-not $o) { continue }
        # A preset is a named set of options in the JSON file. The options next to it win over the ones in it
        if ($o.Preset) { foreach ($p in (Get-Preset $o.Preset).PSObject.Properties) { $all[$p.Name] = $p.Value } }
        foreach ($p in $o.PSObject.Properties) { if ($p.Name -ne 'Preset') { $all[$p.Name] = $p.Value } }
    }
    if ($Options.Preset) { foreach ($p in (Get-Preset $Options.Preset).PSObject.Properties) { $all[$p.Name] = $p.Value } }
    foreach ($k in $Options.Keys) { if ($k -ne 'Preset') { $all[$k] = $Options[$k] } }
    $known = (Get-Command $installer).Parameters.Keys
    foreach ($k in $all.Keys) {
        if ($k -notin $known) { throw "Install-NT5.ps1 has no parameter $k (configuration $($Config.name))" }
        if ($k -in 'Source', 'VhdPath', 'TargetDrive', 'ListOptions') { throw "$k cannot be set in a configuration ($($Config.name))" }
    }
    $all
}

function New-VMwareMachine([string]$Title, [string]$Vhd, [string]$Folder, [string]$Guest, [int]$Memory) {
    # VMware cannot use a VHD, so VirtualBox makes a VMDK from it
    $vmx = Join-Path $Folder "$Title.vmx"; $disk = Join-Path $Folder 'disk.vmdk'
    # With Stop, Windows PowerShell would stop at any text on the error stream. The exit code decides
    function Invoke-VmCli { $ErrorActionPreference = 'Continue'; $o = & $vmcli @args 2>&1; if ($LASTEXITCODE) { throw "vmcli $args : $o" } }
    Invoke-VmCli VM Create -n $Title -d $Folder -c $Guest
    Invoke-VmCli $vmx Chipset SetMemSize $Memory
    $entries = @('displayName', $Title), @('ide0:0.present', 'TRUE'), @('ide0:0.fileName', 'disk.vmdk'),
        @('ethernet0.present', 'TRUE'), @('ethernet0.connectionType', 'nat'), @('ethernet0.virtualDev', $(if ($Guest -like '*-64') { 'e1000' } else { 'vlance' })),
        @('ethernet0.addressType', 'generated'), @('ethernet0.startConnected', 'FALSE'),
        # View > Stretch Guest > Keep Aspect Ratio Stretch
        @('gui.enableStretchGuest', 'TRUE'), @('gui.stretchGuestMode', 'aspect')
    foreach ($e in $entries) { Invoke-VmCli $vmx ConfigParams SetEntry $e[0] $e[1] }
    # The empty disk that vmcli makes with the machine is not used
    Remove-Item -LiteralPath (Join-Path $Folder "$Title.vmdk") -ErrorAction SilentlyContinue
    & $vbox clonemedium disk $Vhd $disk --format VMDK --variant Standard | Out-Host
    if ($LASTEXITCODE) { throw "VBoxManage could not convert $Vhd" }
    # VirtualBox keeps a list of the disks that it has seen. It may not have added these: that is not an error
    $ErrorActionPreference = 'Continue'
    foreach ($f in $disk, $Vhd) { & $vbox closemedium disk $f 2>&1 | Out-Null }
    $vmx
}

function Show-VMwareMachine([string]$Title, [string]$Vmx) {
    # In a maximized window of its own. VMware can go back to the size that it had, so this waits for the window
    Start-Process $vmware -ArgumentList "-n `"$Vmx`"" -WindowStyle Maximized
    if (-not ('UsetupNg.Window' -as [type])) {
        Add-Type -Namespace UsetupNg -Name Window -MemberDefinition '[DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr window, int command); [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr window);'
    }
    $clock = [Diagnostics.Stopwatch]::StartNew(); $steady = 0
    while ($steady -lt 3 -and $clock.Elapsed.TotalSeconds -lt 30) {
        Start-Sleep -Milliseconds 500
        $p = Get-Process vmware -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle.StartsWith("$Title -") -or $_.MainWindowTitle.StartsWith("$Vmx -") } | Select-Object -First 1
        if (-not $p) { continue }
        if ([UsetupNg.Window]::IsZoomed($p.MainWindowHandle)) { $steady++ } else { $steady = 0; [void][UsetupNg.Window]::ShowWindowAsync($p.MainWindowHandle, 3) }
    }
    if ($steady -lt 3) { Write-Warning "The VMware window of $Title could not be maximized" }
}

$ConfigFile = (Resolve-Path -LiteralPath $ConfigFile).ProviderPath
$base = Split-Path $ConfigFile
$json = [IO.File]::ReadAllText($ConfigFile) | ConvertFrom-Json
$configs = @($json.configs)
$double = $configs | Group-Object name | Where-Object Count -gt 1
if ($double) { throw "This name is there more than once in ${ConfigFile}: $($double[0].Name)" }

$table = $configs | ForEach-Object {
    [pscustomobject]@{
        Name     = $_.name
        Title    = $_.title
        Platform = $(if ($_.platform) { $_.platform } else { $json.defaults.platform })
        Key      = $(if ($_.options.ProductKey) { 'yes' } else { 'no' })
        Disc     = $(if (Test-Path -LiteralPath (Join-Base $_.iso)) { 'found' } else { 'MISSING' })
    }
}
if ($List) { return $table }

if ($All) {
    if ($Name) { throw 'Use -All or give names, not both' }
    $Name = $configs.name
} elseif (-not $Name) {
    for ($i = 0; $i -lt $configs.Count; $i++) { Write-Host ("{0,3}  {1,-14} {2}" -f ($i + 1), $configs[$i].name, $configs[$i].title) }
    $answer = Read-Host 'Number of the configuration'
    $n = 0
    if (-not [int]::TryParse($answer, [ref]$n) -or $n -lt 1 -or $n -gt $configs.Count) { throw "There is no configuration number '$answer'" }
    $Name = $configs[$n - 1].name
    if (-not $Platform) {
        $answer = Read-Host "HyperV, VMware or None (Enter for $($table[$n - 1].Platform))"
        if ($answer) { $Platform = $answer }
    }
}

# Everything is checked before anything is made. With -All, a configuration with an error is left out and is in the summary
$summary = New-Object System.Collections.Generic.List[object]
$jobs = foreach ($x in $Name) {
    try {
        $c = $configs | Where-Object name -eq $x
        if (-not $c) { throw "There is no configuration $x. There are: $($configs.name -join ', ')" }
        $iso = Join-Base $c.iso
        if (-not (Test-Path -LiteralPath $iso)) { throw "The disc of $x is missing: $iso" }
        $target = $(if ($Platform) { $Platform } elseif ($c.platform) { $c.platform } else { $json.defaults.platform })
        if ($target -notin 'HyperV', 'VMware', 'None') { throw "The platform of $x has to be HyperV, VMware or None, not '$target'" }
        $memory = $(if ($c.memoryMB) { $c.memoryMB } else { $json.defaults.memoryMB })
        if ($target -ne 'None' -and -not ($memory -as [int])) { throw "memoryMB is missing for $x" }
        [pscustomobject]@{ Config = $c; Iso = $iso; Target = $target; Memory = $memory -as [int]; Options = Get-InstallOptions $c $target }
    } catch {
        if (-not $All) { throw }
        Write-Warning "${x}: $_"
        $summary.Add([pscustomobject]@{ Name = $x; Platform = ''; Time = ''; Result = "FAILED: $_"; Folder = '' })
    }
}
if (@($jobs | Where-Object Target -eq 'VMware')) {
    $vmw = (Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\VMware, Inc.\VMware Workstation', 'HKLM:\SOFTWARE\VMware, Inc.\VMware Workstation' -ErrorAction SilentlyContinue | Select-Object -First 1).InstallPath
    $folders = @($vmw, "$env:ProgramFiles\VMware\VMware Workstation", "${env:ProgramFiles(x86)}\VMware\VMware Workstation") | Where-Object { $_ }
    $vmcli = Get-Tool ($folders | ForEach-Object { Join-Path $_ 'vmcli.exe' }) 'vmcli.exe of VMware Workstation'
    $vmware = Get-Tool ($folders | ForEach-Object { Join-Path $_ 'vmware.exe' }) 'VMware Workstation'
    $vbox = Get-Tool "$env:ProgramFiles\Oracle\VirtualBox\VBoxManage.exe" 'VBoxManage.exe of VirtualBox'
}
if (@($jobs | Where-Object Target -eq 'HyperV') -and -not (Get-Command New-VM -ErrorAction SilentlyContinue)) { throw 'The Hyper-V module for PowerShell is not installed' }

$out = Join-Base $json.defaults.outputFolder
if ($WhatIfPreference) {
    foreach ($j in $jobs) {
        $text = ($j.Options.Keys | Sort-Object | ForEach-Object { "-$_ $(if ($_ -eq 'ProductKey') { '<hidden>' } else { $j.Options[$_] })" }) -join ' '
        Write-Host "$($j.Config.name) on $($j.Target): Install-NT5.ps1 -Source '$($j.Iso)' $text"
    }
    Write-Host "The disks would be in $out. Nothing was changed"
    return
}

$me = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    if ($Options.Count) { throw 'With -Options, start this script from an elevated PowerShell window' }
    # The same script in a new, elevated window. Base64 avoids any trouble with quotes and spaces
    $quote = { "'" + ("$args" -replace "'", "''") + "'" }
    $which = $(if ($All) { '-All' } else { "-Name $((@($Name) | ForEach-Object { & $quote $_ }) -join ',')" })
    $command = "& $(& $quote $PSCommandPath) $which -ConfigFile $(& $quote $ConfigFile)"
    if ($Platform) { $command += " -Platform $Platform" }
    if ($NoStart) { $command += ' -NoStart' }
    $shell = (Get-Process -Id $PID).Path
    if ((Split-Path $shell -Leaf) -notin 'powershell.exe', 'pwsh.exe') { $shell = 'powershell.exe' }
    $code = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    Start-Process $shell -Verb RunAs -WindowStyle Maximized -ArgumentList '-NoExit', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $code
    Write-Host 'Continuing in a new window with administrator rights'
    return
}

$jobs = @($jobs); $early = New-Object System.Collections.Generic.List[string]
try {
    foreach ($j in $jobs) {
        $clock = [Diagnostics.Stopwatch]::StartNew(); $folder = ''; $result = 'ready'
        try {
            $title = "$($j.Config.name) $(Get-Date -Format 'yyyy-MM-dd HHmmss')"
            $folder = Join-Path $out $title
            New-Item -ItemType Directory -Force $folder | Out-Null
            $vhd = Join-Path $folder 'disk.vhd'
            try { $Host.UI.RawUI.WindowTitle = "USETUP-NG: $title, $($j.Target)" } catch { Write-Verbose 'This host has no window title' }
            $o = $j.Options
            # Install-NT5.ps1 needs an empty work folder and does not delete one that it was given, so each build gets its own.
            # Without spaces: Windows PowerShell passes a folder with spaces and a backslash at the end wrongly to other programs
            if ($o.WorkFolder) { $o.WorkFolder = Join-Path $o.WorkFolder ($title -replace ' ', '_') }
            # The next disc is mounted before this one is dismounted. With no disc left, Windows unloads its CD-ROM driver, and
            # that can get stuck until the computer is restarted. If it cannot be mounted, the next build says so
            $next = $jobs | Select-Object -Skip ([array]::IndexOf($jobs, $j) + 1) | Select-Object -First 1
            if ($next -and $next.Iso -ne $j.Iso) { try { [void](Mount-SetupIso $next.Iso); $early.Add($next.Iso) } catch { Write-Warning "$_" } }
            & $installer -Source $j.Iso -VhdPath $vhd -Confirm:$false @o
            if (-not (Test-Path -LiteralPath $vhd)) { throw "Install-NT5.ps1 did not make $vhd" }
            if ($j.Target -eq 'HyperV') {
                New-Gen1Vm $title $vhd $folder ($j.Memory * 1MB)
                [void](Connect-VMConsole $title)
                if (-not $NoStart) { Start-VM -Name $title }
            } elseif ($j.Target -eq 'VMware') {
                $guest = $(if ($j.Config.vmwareGuest) { $j.Config.vmwareGuest } else { 'winxppro' })
                $vmx = New-VMwareMachine $title $vhd $folder $guest $j.Memory
                # vmcli does not always come back after it starts a machine, so do not wait for it forever
                if (-not $NoStart) { [void](Start-Process $vmcli -ArgumentList "`"$vmx`" Power Start" -WindowStyle Hidden -PassThru).WaitForExit(30000) }
                Show-VMwareMachine $title $vmx
            }
            Write-Host "=== $title is ready in $folder" -ForegroundColor Green
        } catch {
            # One failure does not stop the others with -All
            if (-not $All) { throw }
            $result = "FAILED: $_"
            Write-Host "=== $($j.Config.name): $result" -ForegroundColor Red
        }
        $summary.Add([pscustomobject]@{ Name = $j.Config.name; Platform = $j.Target; Time = $clock.Elapsed.ToString('mm\:ss'); Result = $result; Folder = $folder })
    }
} finally { foreach ($i in $early) { Dismount-SetupIso $i } }
if ($All) {
    $failed = @($summary | Where-Object Result -ne 'ready').Count
    $color = $(if ($failed) { 'Yellow' } else { 'Green' })
    Write-Host "`n=== $($summary.Count - $failed) of $($summary.Count) configurations are ready" -ForegroundColor $color
    # As a list: messages and folders are too long for a table
    $summary | Format-List | Out-Host
}
