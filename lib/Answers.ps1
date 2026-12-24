# The answers for GUI setup, and the script of the first logon

function Hide-Secret([string]$Line) {
    # For lines of an answer file that are going to be shown
    return $Line -replace '^(\s*(ProductKey|ProductID|AdminPassword|\w*Password)\s*=\s*).+$', '$1(hidden)'
}

function Get-SetupKey([string]$Src, $Sif, [string]$ProductKey) {
    # The product key line of the answer file. 2000 calls it ProductID
    $xp = (Get-SifValue $Sif 'setupdata' 'MinorVersion') -ne '0'
    $entry = if ($xp) { 'ProductKey' } else { 'ProductID' }
    if ($ProductKey) { return "$entry=`"$($ProductKey.ToUpperInvariant())`"" }
    $setupp = Join-Path $Src 'SETUPP.INI'
    $mediaPid = if (Test-Path -LiteralPath $setupp) { "$(Get-SifValue (Get-SifSections (Read-AnsiLines $setupp)) 'pid' 'Pid')" }
    # GUI setup of XP SP3 lets you leave the key for later. In an answer file, that is this key
    $sp3 = (Get-SifValue $Sif 'setupdata' 'MinorVersion') -eq '1' -and (Get-SifValue $Sif 'setupdata' 'DriverCabName') -match 'sp3\.cab'
    if ($sp3 -and $mediaPid -notmatch '270$') { return "$entry=`"00000-00000-00000-00000-00000`"" }
    throw 'This media cannot be installed unattended without a product key. Give one with -ProductKey'
}

function Write-UnattendedAnswers([string]$Path, [string]$KeyLine, [string]$UserName, [string]$ComputerName, [string]$Resolution, [string]$WindowsFolder, [string]$SoftwareInf, [string[]]$ExtraLines, [bool]$Server, [Text.Encoding]$Ansi) {
    # The time zone of this computer, by the number that HIVESFT.INF gives it. 85 is London
    $zone = 85; $pattern = 'Time Zones\\' + [regex]::Escape((Get-TimeZone).Id) + '"?\s*,\s*"?Index"?\s*,[^,]*,\s*(\d+)'
    foreach ($l in (Read-AnsiLines $SoftwareInf)) { if ($l -match $pattern) { $zone = [int]$Matches[1]; break } }
    $lines = @(
        '[Unattended]', 'UnattendMode=FullUnattended', 'UnattendSwitch="yes"', 'OemSkipEula=Yes', 'OemPreinstall=No'
        "TargetPath=\$WindowsFolder", 'DriverSigningPolicy=Ignore', 'WaitForReboot="No"', ''
        '[GuiUnattended]', 'AdminPassword=*', 'AutoLogon=Yes', 'AutoLogonCount=1', 'OemSkipRegional=1', 'OemSkipWelcome=1', "TimeZone=$zone", ''
        '[UserData]', "FullName=`"$UserName`"", 'OrgName=""', "ComputerName=$ComputerName", $KeyLine, ''
        '[Identification]', 'JoinWorkgroup=WORKGROUP', '', '[Networking]', 'InstallDefaultComponents=Yes', ''
        '[GuiRunOnce]', "Command0=`"wscript.exe C:\$WindowsFolder\system32\usetupng.vbs`"", ''
    )
    if ($Resolution) {
        $x, $y = $Resolution.Split('x')
        $lines += '[Display]', 'BitsPerPel=32', "Xresolution=$x", "Yresolution=$y", 'Vrefresh=60'
    }
    # Server editions ask for the licensing mode. This is what setup itself proposes
    if ($Server) { $lines += '', '[LicenseFilePrintData]', 'AutoMode=PerServer', 'AutoUsers=5' }
    if ($ExtraLines) { $lines += @('') + $ExtraLines }
    # GUI setup reads the answers in the ANSI code page of the media
    [IO.File]::WriteAllLines($Path, [string[]]$lines, $Ansi)
}

function Write-FirstLogonScript([string]$Path, [string]$UserName, $Patches, [Text.Encoding]$Ansi) {
    # GUI setup cannot create users. This runs once, when Administrator logs on after setup: it creates the user and
    # restarts into its account. Before the restart it runs the code of the patches, each one in a Sub of its own.
    # Windows Script Host reads it in the ANSI code page of the new Windows
    $script = @'
Option Explicit
Dim name, net, admins, computer, user, reg, os, winlogon
name = "@NAME@"
winlogon = "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon\"
Set net = CreateObject("WScript.Network")
Set reg = CreateObject("WScript.Shell")
If LCase(net.UserName) = LCase(name) Then WScript.Quit
Set computer = GetObject("WinNT://" & net.ComputerName & ",computer")
Set user = computer.Create("user", name)
user.FullName = name
user.SetInfo
user.Put "UserFlags", user.Get("UserFlags") Or &H10000
user.SetInfo
' The name of the Administrators group depends on the language
admins = GetObject("winmgmts:root\cimv2:Win32_SID.SID='S-1-5-32-544'").AccountName
GetObject("WinNT://" & net.ComputerName & "/" & admins & ",group").Add "WinNT://" & net.ComputerName & "/" & name
reg.RegWrite winlogon & "DefaultUserName", name
reg.RegWrite winlogon & "DefaultDomainName", net.ComputerName
reg.RegWrite winlogon & "DefaultPassword", ""
reg.RegWrite winlogon & "AutoAdminLogon", "1"
On Error Resume Next
reg.RegDelete winlogon & "AutoLogonCount"
On Error GoTo 0
@PATCHES@For Each os In GetObject("winmgmts:{impersonationLevel=impersonate,(Shutdown)}!root\cimv2").InstancesOf("Win32_OperatingSystem")
    os.Win32Shutdown 6
Next
'@
    $code = ''; $n = 0
    foreach ($p in @($Patches | Where-Object { $_.FirstLogon })) { $n++; $code += "' $($p.Name)`nPatch$n`nSub Patch$n`n$($p.FirstLogon)`nEnd Sub`n" }
    Write-DebugLog "Writing $Path"
    [IO.File]::WriteAllText($Path, ($script.Replace('@PATCHES@', $code).Replace('@NAME@', $UserName) -replace '\r?\n', "`r`n"), $Ansi)
}

function Write-SetupAnswers([string]$Path, [string]$AnswerFile, [string]$SourcePath, [string]$ProductType) {
    # $winnt$.inf tells GUI setup how text-mode setup ran. Without it, GUI setup stops with "Internal Setup data
    # structures are corrupted". The sections of the answer file are carried over, as text-mode setup does
    # From sourcepath, GUI setup makes the drive letter and folder that Windows keeps as its installation source. It
    # deletes that folder at the end only if msdosinitiated is yes
    $data = [ordered]@{
        msdosinitiated = 'no'; floppylessbootpath = 'no'; producttype = $ProductType; standardserverupgrade = 'no'
        winntupgrade = 'no'; win9xupgrade = 'no'; win31upgrade = 'no'; sourcepath = $SourcePath
        unattendedinstall = $(if ($AnswerFile) { 'yes' } else { 'no' })
    }
    $rest = New-Object System.Collections.Generic.List[string]
    $inData = $false
    if ($AnswerFile) {
        foreach ($l in (Read-AnsiLines $AnswerFile)) {
            if ($l -match '^\s*\[(.+)\]') { $inData = $Matches[1].Trim() -eq 'data'; if ($inData) { continue } }
            if (-not $inData) { $rest.Add($l) }
            elseif ($l -match '^\s*([^;=\s]+)\s*=\s*(.*)$') { $data[$Matches[1].ToLowerInvariant()] = $Matches[2].Trim().Trim('"') }
        }
        # GUI setup reads this one from [data], where text-mode setup puts it
        $switch = Get-SifValue (Get-SifSections ([string[]]$rest)) 'unattended' 'UnattendSwitch'
        if ($switch -and -not $data.Contains('unattendswitch')) { $data['unattendswitch'] = $switch.Trim('"') }
    }
    $lines = @('[data]') + @($data.Keys | ForEach-Object { '{0}="{1}"' -f $_, $data[$_] }) + '' + $rest
    Write-DebugLog "Writing $Path"
    foreach ($l in $lines) { Write-DebugLog "  $(Hide-Secret $l)" }
    [IO.File]::WriteAllLines($Path, [string[]]$lines, [Text.Encoding]::GetEncoding(28591))
}
