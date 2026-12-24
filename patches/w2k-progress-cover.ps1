# Windows 2000 in Hyper-V: a window over the progress bar at the end of GUI setup, which otherwise takes minutes
# Its last steps move the progress bar for each of 2,400 files, and Hyper-V
# takes minutes to draw that in the 16-color mode. This does what Shift+F10 does: a window covers the bar.
# RunOnce starts it in the middle of setup. Only on Hyper-V, which Windows knows by the MSFTVM of its ACPI tables.
# repair\secsetup.inf appears some seconds before the first slow step. PING is the only way to sleep here, and it fails
# until the network is installed: up to then, the loop only gets the processor time that nobody else wants.
# The window closes when setup writes to its log that it has finished, just before the page that counts down to the
# restart. The text of that message comes from the DLL of setup, in its language, and FINDSTR gets it from a file in
# the code page of the log. That compares the bytes, so any alphabet works. It has to be a part that no other message
# has: in Spanish, the one for the start of setup ends with the same words
@{
    Description = 'Covers the progress bar at the end of GUI setup, which Hyper-V takes minutes to draw'
    AppliesTo   = { param($Setup) $Setup.Version -eq '5.0' }
    Registry    = {
        param($Setup)
        function Get-SearchText([string]$Text, [string]$Others, [Text.Encoding]$Encoding) {
            # Longest part of a text that FINDSTR of Windows 2000 can look for, and that is not in the other texts. It takes up to
            # 127 bytes, and a backslash or quotation mark can change the meaning. Some letters of East Asia have those as a byte
            $parts = New-Object System.Collections.Generic.List[string]; $part = ''; $size = 0
            foreach ($c in ($Text -split '\r?\n')[0].ToCharArray()) {
                $bytes = $Encoding.GetBytes([string]$c)
                $bad = $bytes -contains 0x5C -or $bytes -contains 0x22 -or $Encoding.GetString($bytes) -ne [string]$c
                if ($bad -or $size + $bytes.Length -gt 120) { $parts.Add($part); $part = ''; $size = 0 }
                if (-not $bad) { $part += $c; $size += $bytes.Length }
            }
            $parts.Add($part)
            return $parts | ForEach-Object { $_.Trim() } | Where-Object { $_.Length -ge 5 -and $Others.IndexOf($_, [StringComparison]::Ordinal) -lt 0 } | Sort-Object Length -Descending | Select-Object -First 1
        }

        $messages = $InfHive::GetDllMessages((Join-Path $Setup.Staging 'SYSSETUP.DLL'), 0xEA60, 0xF230)
        # 0xEE96: setup has finished. 0xEE99: it ended because of a fatal error, which the window must not hide either
        $others = @($messages.Keys | Where-Object { $_ -notin 0xEE96, 0xEE99 } | ForEach-Object { $messages[$_] }) -join "`n"
        $ended = @(foreach ($id in 0xEE96, 0xEE99) { Get-SearchText "$($messages[[uint32]$id])" $others $Setup.Ansi })
        if (-not (Get-SearchText "$($messages[[uint32]0xEE96])" $others $Setup.Ansi)) { Write-Warning 'The media does not have a usable message for the end of GUI setup. The window over the progress bar will stay until the restart' }
        $script = @'
@echo off
set d=%SystemRoot%\system32
if "%1"=="low" goto low
if "%1"=="wait" goto wait
if "%1"=="cover" goto cover
regedit.exe /e %d%\usetupng.tmp HKEY_LOCAL_MACHINE\HARDWARE\ACPI\DSDT
type %d%\usetupng.tmp | find.exe "MSFTVM" >nul
if errorlevel 1 goto end
start "Setup" /min /low cmd.exe /c %d%\usetupng.cmd low
:end
del %d%\usetupng.tmp
goto exit
:low
if exist %SystemRoot%\repair\secsetup.inf goto show
ping.exe -n 2 127.0.0.1 >nul
if errorlevel 1 goto low
start "Setup" /min /normal cmd.exe /c %d%\usetupng.cmd wait
goto exit
:wait
if exist %SystemRoot%\repair\secsetup.inf goto show
ping.exe -n 2 127.0.0.1 >nul
goto wait
:show
start "Windows 2000 Setup" /normal cmd.exe /c %d%\usetupng.cmd cover
goto exit
:cover
type %d%\usetupng.txt
:covering
ping.exe -n 2 127.0.0.1 >nul
type %SystemRoot%\setupact.log | findstr.exe /l /g:%d%\usetupng.pat >nul
if errorlevel 1 goto covering
:exit
'@
        $text = @'

  Setup is finishing. This takes less than a minute.

  This window hides the progress bar, because Hyper-V takes minutes to draw it.
  Please leave it open: it closes by itself.

'@
        # Without the message, a text that is never in the log
        $pattern = Join-Path $Setup.System32 'usetupng.pat'
        Write-DebugLog "Writing $pattern"
        [IO.File]::WriteAllBytes($pattern, $Setup.Ansi.GetBytes($(if ($ended) { $ended -join "`r`n" } else { 'USETUP-NG' }) + "`r`n"))
        foreach ($f in @('usetupng.cmd', $script), @('usetupng.txt', $text)) {
            $path = Join-Path $Setup.System32 $f[0]
            Write-DebugLog "Writing $path"
            [IO.File]::WriteAllText($path, ($f[1] -replace '\r?\n', "`r`n") + "`r`n", [Text.Encoding]::ASCII)
        }
        $InfHive::SetString('SOFTWARE', 'Microsoft\Windows\CurrentVersion\RunOnce', 'USETUP-NG', "cmd.exe /c C:\$($Setup.WindowsFolder)\system32\usetupng.cmd", $false)
    }
}
