# Windows Server platforms: Disable Shutdown Event Tracker
@{
    Description = "Disables Shutdown Event Tracker on Windows Server systems"
	AppliesTo   = { param($Setup) $Setup.ProductType -eq "servernt" }
	Registry    = { 
		param($Setup)
		$InfHive::CreateKey("SOFTWARE", "Policies\Microsoft\Windows NT\Reliability")
		$InfHive::SetDword("SOFTWARE", "Policies\Microsoft\Windows NT\Reliability", "ShutdownReasonOn", 0)
	}
}