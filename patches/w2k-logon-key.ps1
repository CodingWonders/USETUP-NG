# Windows 2000: "The Logon User Interface DLL msgina.dll failed to load" (KB 329316, fixed in SP4)
# With SP3, the logon screen (MSGINA.DLL) needs MPR.DLL, which only loads if this key exists. SERVICES.EXE makes it at each
# start, as a key that is lost at shutdown. If WINLOGON.EXE is faster, the logon screen fails. A key that stays is used as it
# is, so nobody is too early. It does no harm on the other service packs
@{
    Description = 'Prevents the logon error of msgina.dll in SP3 (KB 329316)'
    AppliesTo   = { param($Setup) $Setup.Version -eq '5.0' }
    Registry    = { param($Setup) $InfHive::CreateKey('SYSTEM', 'ControlSet001\Control\NetworkProvider\HwOrder') }
}
