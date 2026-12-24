# Development

## Layout

```
USETUPNG.ps1               the installer: parameters, order of the steps and clean-up
Test-NT5Boot.ps1           starts a disk in Hyper-V
Clear-NT5Boot.ps1          removes the boot data from a copy
lib\Common.ps1             functions shared by all the scripts
lib\Media.ps1 ...          modules of the installer, one for each task
lib\InfHive.cs             builds and reads registry hives
isotests\                  discs, configurations and loader for tests
patches\                   changes to Windows, loaded by the installer
tools\                     inspection and kernel debugging
docs\                      this documentation
screenshots\               screenshots of the tests
```

### Modules of the installer

`USETUPNG.ps1` loads them all, and calls them in this order:

| Module | Main functions | Use |
|---|---|---|
| `Media.ps1` | `Open-SetupMedia`, `Get-SetupHardware`, `Show-MediaOptions`, `Close-SetupMedia` | Finds the media and reads `TXTSETUP.SIF`. `Get-SifSections`, `Get-SifValue` and `Expand-SifString` read SIF and INI files, with section names in lower case |
| `Patches.ps1` | `Import-SetupPatches` | Loads the [patches](patches.md) for an installation |
| `Target.ps1` | `New-VhdTarget`, `Get-VolumeTarget`, `Assert-FreeSpace`, `Close-Target` | Makes the VHD, or checks an existing volume and its free space |
| `Files.ps1` | `New-WorkFolder`, `Expand-SetupMedia`, `Get-SourceDisks`, `Get-FileList`, `Copy-FileList`, `Get-SetupCdSize`, `Copy-SetupCd` | Expands the media, decides where each file goes, and copies it |
| `Registry.ps1` | `New-SetupHives` | Builds the hives. `Set-NlsFromSif`, `Set-TextModeHardware`, `Copy-SetupRegistryDefaults`, `Set-SetupState` and `Set-LicenceData` add what is not in the INF files |
| `Answers.ps1` | `Get-SetupKey`, `Write-UnattendedAnswers`, `Write-FirstLogonScript`, `Write-SetupAnswers` | `-Unattended`, and `$winnt$.inf` |
| `Boot.ps1` | `Install-BootFiles` | Loader, `BOOT.INI` and boot sector |

They only define functions, and take what they need as parameters. The only things that they use from the script are `$DebugLog`, through `Write-DebugLog`, and `$InfHive`. These hashtables go from one to the next:

| Hashtable | Made by | Content |
|---|---|---|
| `$media` | `Open-SetupMedia` | `Folder` and `Folders` of the setup files, `Sif`, code pages (`Ansi`, `Oem`), version, `X64`, `Server`, `Label` |
| `$hardware` | `Get-SetupHardware` | `HalLine`, `Acpi`, `Bus`, `BootDrivers` |
| `$work` | `New-WorkFolder` | `Staging`, `Dir32`, `Cabs`, `Hives`, `Log` |
| `$target` | `New-VhdTarget`, `Get-VolumeTarget` | `Root`, `Disk`, `Partition`, `FileSystem` |
| `$setup` | `USETUPNG.ps1` | What the [patches](patches.md#setup) can see |

`Open-SetupMedia` and `New-VhdTarget` fill a hashtable that they are given, so that the script can dismount the disc and the disk if they fail halfway.

### lib\Common.ps1

| Function | Use |
|---|---|
| `Import-InfHive` | Compiles `InfHive.cs` and puts the type in `$InfHive` |
| `Mount-SetupIso`, `Dismount-SetupIso` | Mount an ISO that several scripts can use at once |
| `Expand-SetupIso` | Extracts an ISO with 7-Zip, if it cannot be mounted |
| `Save-VMScreen`, `Connect-VMConsole`, `New-Gen1Vm` | Hyper-V |
| `Clear-BootData` | Removes boot data |
| `Write-DebugLog`, `Assert-Administrator`, `Resolve-FullPath`, `Read-AnsiLines` | Small helpers |

### lib\InfHive.cs

`Import-InfHive` gives the class a name with a hash of its source. PowerShell cannot replace a type that it has already loaded, so this lets you change the file and test it in the same window.

The usual sequence is `OpenHive`, `ApplyInf` for each INF, the `Set...` methods, `SaveHive` and `CloseHive`. The counters `Applied`, `Skipped` and `Errors` are static: call `ResetCounters` first.

## Rules

- The scripts have to run on Windows PowerShell 5.1 and on PowerShell 7. That rules out the ternary operator, `??` and `&&`.
- `InfHive.cs` is limited to C# 5, the version that PowerShell 5.1 compiles.
- Files are ASCII or UTF-8, with CRLF line ends.
- Nothing about one language or service pack goes in the code. Read it from the media.
- Check everything before the first change to a disk.
- Use `Write-DebugLog` for the details that `-DebugLog` shows, and hide keys and passwords with `Hide-Secret`. `InfHive.cs` reports through its `Trace` delegate, which is null without `-DebugLog`.
- When in doubt, do what text-mode setup does. For `RestartSetup` and `SystemPrefix`, the answer came from the code of `setupdd.sys`, not from documentation.

## Testing a change

1. Build at least one XP, one 2000, one Server 2003 and one x64. They differ in the INF files, the cabinets and the licence data, and a fix for one can break the other.
2. Check that no files are missing and there are no registry errors.
3. Start both without a CD and let them reach the desktop, not just GUI setup. Some faults only appear after the last restart.
4. Run `winver`. There should be no evaluation notice.
5. If you changed the registry or the boot, turn the VM off during GUI setup and start it again. It should say *Setup is being restarted* and go on.

If a build misbehaves, install the same disc with its own setup in another VM and compare both disks. `system32\config\system.sav` and `software.sav` are the registry as each one left it before GUI setup. 7-Zip opens the VHD of a VM that is off, without mounting it. [This found](server-2003-and-x64.md#server-2003-stopped-at-logon-with-0x80004005) the wrong `dpcdll.dll` of Server 2003.

For accented file names and code pages, also test media in a language other than English.

## What has been tested

In Hyper-V Generation 1 VMs with one processor and IDE disks:

| Media | Result |
|---|---|
| XP Professional SP3, English, retail | Desktop |
| XP Professional SP3, Spanish, volume licence | Desktop |
| 2000 Professional SP3, English | Desktop |
| 2000 Professional SP4, English | Desktop |
| 2000 Professional SP4, Spanish | Desktop |
| 2000 Professional SP4, Italian, OEM | Desktop |
| Server 2003 Enterprise SP2, English | Desktop |
| XP Professional x64 Edition (SP1), English, volume licence | Desktop |

Also in VMware Workstation 26.5 with IDE disks, converted from VHD to VMDK with `VBoxManage clonemedium`: XP SP3 in English and Spanish, 2000 SP3 English and 2000 SP4 in English, Spanish and Italian reach the desktop. 2000 SP3 also restarted 15 times without a logon error. Server 2003 Enterprise SP2 and XP Professional x64 reach the desktop too; [their findings](server-2003-and-x64.md) have screenshots.

Not tested: Server 2003 x64 and its other editions, real hardware, other virtualization software, SCSI disks, several processors, and computer types that are not ACPI, except `e_isa_up` with Windows 2000 in VMware.
