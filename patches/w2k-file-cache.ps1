# Windows 2000 spends time in GUI setup on copying system files to system32\dllcache. This leaves it for after the installation.
# With no room for the cache, setup does not fill it. The first logon removes the limit and makes a one-time task that has it
# filled five minutes later. That reads the files from the copy of the CD, and only works with -Unattended
@{
    Description = 'Fills system32\dllcache after setup, in the background (needs -Unattended and the copy of the CD)'
    AppliesTo   = { param($Setup) $Setup.Version -eq '5.0' -and $Setup.Unattended -and $Setup.CdCopy }
    Answers     = { param($Setup) '[SystemFileProtection]', 'SFCQuota=0' }
    FirstLogon  = @'
Dim start, i
' The size of the cache is only read at startup. -1 is no limit, as after a normal setup
reg.RegWrite winlogon & "SfcQuota", -1, "REG_DWORD"
' AT only takes hours and minutes, and fails until the Task Scheduler service has started. Not with /quiet, which changes
' the settings of SFC instead of scanning
For i = 1 To 30
    start = DateAdd("n", 5, Now)
    If reg.Run("at.exe " & Hour(start) & ":" & Right("0" & Minute(start), 2) & " sfc.exe /scannow", 0, True) = 0 Then Exit For
    WScript.Sleep 2000
Next
'@
}
