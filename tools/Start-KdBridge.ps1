# Runs kd against the COM1 pipe of a VM. Lines appended to <Folder>\cmd.txt are sent to kd; its output goes to <Folder>\kd.log
param(
    [Parameter(Mandatory)][string]$Folder,
    [string]$PipeName = 'nt5dbg',
    [string]$KdExe,
    [string]$SymbolFolder = (Join-Path $Folder 'symbols'),
    [switch]$InitialBreak
)
$ErrorActionPreference = 'Stop'
if (-not $KdExe) {
    # kd.exe from the PATH, the Windows SDK or the WinDbg app
    $KdExe = @(
        (Get-Command kd.exe -ErrorAction SilentlyContinue).Source
        "${env:ProgramFiles(x86)}\Windows Kits\10\Debuggers\x64\kd.exe"
        (Get-AppxPackage Microsoft.WinDbg -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.InstallLocation 'amd64\kd.exe' })
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    if (-not $KdExe) { throw 'kd.exe was not found. Give its path with -KdExe' }
}
$Folder = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Folder)
$SymbolFolder = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($SymbolFolder)
New-Item -ItemType Directory -Force $Folder, $SymbolFolder | Out-Null
$Dir = $Folder
$cmdFile = Join-Path $Dir 'cmd.txt'
$log = Join-Path $Dir 'kd.log'
Set-Content $cmdFile -Value $null
Remove-Item $log -ErrorAction SilentlyContinue

$kdArgs = @('-k', "com:pipe,port=\\.\pipe\$PipeName,resets=0,reconnect",
            '-y', "`"srv*$SymbolFolder*https://msdl.microsoft.com/download/symbols`"",
            '-logo', "`"$log`"")
if ($InitialBreak) { $kdArgs = @('-b') + $kdArgs }

$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $KdExe
$psi.Arguments = $kdArgs -join ' '
$psi.UseShellExecute = $false
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.CreateNoWindow = $true
$proc = [System.Diagnostics.Process]::Start($psi)
# Drain stdout/stderr so kd never blocks (the log file keeps the full session)
$proc.BeginOutputReadLine()
$proc.BeginErrorReadLine()

$sent = 0
while (-not $proc.HasExited) {
    $lines = @(Get-Content $cmdFile -ErrorAction SilentlyContinue)
    while ($sent -lt $lines.Count) {
        $proc.StandardInput.WriteLine($lines[$sent])
        $proc.StandardInput.Flush()
        $sent++
    }
    Start-Sleep -Milliseconds 300
}
"kd exited with code $($proc.ExitCode)" | Add-Content $log
