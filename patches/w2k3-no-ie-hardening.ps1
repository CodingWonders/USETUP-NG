# Server 2003 without the Enhanced Security Configuration of Internet Explorer (ESC), which blocks most web sites. It is
# optional: it is only used with -AddPatches.
# The media has two entries for it in Active Setup, which hardens each user at the first logon, and they start out off. GUI
# setup turns them on when it installs these two components. Without them the entries stay off, for all the users.
# Adding the components later, in Control Panel, turns it on again
@{
    Description = 'Leaves out the Enhanced Security Configuration of Internet Explorer (needs -Unattended)'
    Optional    = $true
    AppliesTo   = { param($Setup) $Setup.Version -eq '5.2' -and $Setup.ProductType -eq 'servernt' -and $Setup.Unattended }
    Answers     = { param($Setup) '[Components]', 'IEHardenAdmin=Off', 'IEHardenUser=Off' }
}
