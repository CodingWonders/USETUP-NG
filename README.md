# USETUP-NG

Installs Windows 2000, XP or Server 2003 (x86 or x64) offline from any current Windows computer. The scripts do the work of text-mode setup (USETUP) without running it: they copy the files, build the registry hives and leave the installation ready to continue in GUI setup.

Version, Windows folder, driver cabinets, code pages, HALs and file lists are read from `TXTSETUP.SIF` on the media, so any language and service pack level should work.

It has been tested with Windows 2000, XP (x86 and x64) and Server 2003 in Hyper-V and VMware Workstation, from first boot to desktop. Real hardware and Server 2003 x64 have not been tested; see [what has been tested](docs/development.md#what-has-been-tested).

## Latest changes

- **Windows Server 2003 and XP x64** can be installed. Server 2003 R2 Enterprise SP2 (x86) and XP Professional x64 Edition reach the desktop in Hyper-V and VMware. [What came up](docs/server-2003-and-x64.md), with screenshots.
- **`Install-NT5.ps1` is now `USETUPNG.ps1`**, with the same parameters. Its code is split into [modules](docs/development.md#modules-of-the-installer) in `lib`, one for each task.
- **Optional patches**, which are only used if you ask for them with `-AddPatches`. The first one, `w2k3-no-ie-hardening`, turns off Internet Explorer Enhanced Security Configuration in Server 2003.
- **Faster copies**: the setup CD is copied with one thread for each processor.
- **Test configurations** for Server 2003 and XP x64 in `isotests\configs.example.json`. Debug logging is off in all of them unless you add `"DebugLog": true` to the options.

## Documentation

| Guide | Contents |
|---|---|
| [Installing](docs/install.md) | Step by step, choosing the target and hardware, all parameters |
| [Unattended GUI setup](docs/unattended.md) | `-Unattended`, product keys, your own answer file |
| [Troubleshooting](docs/troubleshooting.md) | Error messages, blue screens and setup problems |
| [How it works](docs/how-it-works.md) | What text-mode setup does, and how the scripts do it |
| [Patches](docs/patches.md) | Fixes for Windows that the installer loads from `patches`, and writing your own |
| [Other scripts](docs/tools.md) | Testing in Hyper-V, inspecting hives, kernel debugging |
| [Development](docs/development.md) | Layout of the code, rules, testing |
| [Server 2003 and XP x64](docs/server-2003-and-x64.md) | What came up when testing them, with screenshots |

## Requirements

- An elevated PowerShell window (Windows PowerShell 5.1 or PowerShell 7).
- The Hyper-V PowerShell module, to create VHDs and test VMs. Installing to an existing volume does not need it.
- `bootsect.exe`, unless `-NoBoot` is used.
- Optional: [7-Zip](https://www.7-zip.org), to extract an ISO that Windows [cannot mount](docs/troubleshooting.md#no-iso-can-be-mounted).

## Install

See what the media offers (no elevation needed):

```powershell
.\USETUPNG.ps1 -Source D:\iso\xp.iso -ListOptions
```

Install to a new VHD:

```powershell
.\USETUPNG.ps1 -Source D:\iso\xp.iso -VhdPath D:\vm\xp.vhd
```

Install to an existing NTFS or FAT32 volume on an MBR disk. It is never formatted, and you are asked to confirm:

```powershell
.\USETUPNG.ps1 -Source E:\ -TargetDrive X: -BootDrivers atapi, pciide, intelide, symc8xx
```

Install Server 2003 without Internet Explorer Enhanced Security Configuration. This patch needs `-Unattended`:

```powershell
.\USETUPNG.ps1 -Source D:\iso\w2k3.iso -VhdPath D:\vm\w2k3.vhd -Unattended -ProductKey XXXXX-XXXXX-XXXXX-XXXXX-XXXXX -AddPatches w2k3-no-ie-hardening
```

`-Source` takes an ISO, a CD (or a copy of one), or an `I386` or `AMD64` folder. The other options are in `Get-Help .\USETUPNG.ps1 -Detailed`; the main ones:

| Option | Default | Use |
|---|---|---|
| `-ComputerType` | `acpiapic_up` | HAL. `acpiapic_mp` for several processors, `acpipic_up` for ACPI without an APIC, much [faster for Windows 2000 on VMware](docs/install.md) |
| `-BootDrivers` | `atapi`, `pciide`, `intelide` | Storage drivers to start at boot |
| `-AnswerFile` | none | `WINNT.SIF` for an unattended GUI setup |
| `-Unattended` | off | Writes the answers for you; see below |
| `-WindowsFolder` | from the media | Windows folder name |
| `-NoCdCopy` | off | Saves the space of the CD copy, but GUI setup needs the CD in the drive |
| `-SkipPatches` | none | [Patches](docs/patches.md) to leave out |
| `-AddPatches` | none | Optional [patches](docs/patches.md) to use, such as `w2k3-no-ie-hardening` |
| `-NoBoot` | off | Leaves the boot sector, `NTLDR` and `BOOT.INI` to another tool |
| `-DebugLog` | off | Shows everything the script does |
| `-WorkFolder`, `-KeepWork` | temporary folder | Keep the expanded files and logs |

GUI setup needs more files from the setup CD, so the CD is copied to the hidden folder `CD` of the partition and setup reads it from there. You can start the result without a CD. `-NoCdCopy` leaves the copy out.

Text-mode setup only installs drivers for the hardware it finds. These scripts cannot detect hardware, so they install the PS/2, serial and USB input drivers on the media every time, and the storage drivers in `-BootDrivers`.

XP ignores USB mice and keyboards until GUI setup has installed devices; Microsoft's own setup does the same. An answer file with `UnattendMode=ProvideDefault` shows a Welcome page before that point, and `OemSkipWelcome=1` does not remove it, so a PC with only USB input gets stuck there. Use no answer file or `UnattendMode=FullUnattended` on such a PC.

## Unattended GUI setup

```powershell
.\USETUPNG.ps1 -Source D:\xp.iso -VhdPath D:\vm\xp.vhd -Unattended -UserName Alice -Resolution 640x480
```

- `-UserName` becomes an administrator without a password. GUI setup cannot create users, so Administrator logs on once, a script creates the user, and Windows restarts into its account. Administrator has no password either.
- `-ComputerName` is `USETUPNG-` and a random number by default.
- `-ProductKey` is needed for everything but XP SP3 retail and OEM media, where setup itself lets you leave the key for later. Windows still has to be activated.
- `-Resolution` sets the screen resolution, in 32-bit color.
- The time zone is the one of this computer. The language and keyboard are those of the media.
- Windows 2000 fills its cache of system files in the background after the first logon, instead of during setup.
- In Hyper-V, a window [covers the progress bar](docs/how-it-works.md#the-window-over-the-progress-bar) of Windows 2000 at the end of setup, which saves several minutes.
- It accepts the licence of Windows for you.
- The product key stays in `system32\$winnt$.inf` of the installation, and in `winnt.sif` in the work folder with `-KeepWork`.

## Other scripts

| Script | Use |
|---|---|
| `isotests\Start-IsoTest.ps1` | Builds and starts a test machine from [a configuration in a JSON file](docs/tools.md#isotestsstart-isotestps1) |
| `isotests\Remove-IsoTest.ps1` | Removes those machines, with their disks |
| `Test-NT5Boot.ps1` | Starts a VHD in a new Hyper-V Gen1 VM, opens it in VMConnect (unless `-NoConnect`) and saves screenshots |
| `tools\Fix-VMConnectMouse.ps1` | Corrects a mouse whose up and down are swapped in VMConnect |
| `Clear-NT5Boot.ps1` | Copies a VHD without any boot data, to test boot configuration tools |
| `tools\Export-Hives.ps1` | Copies the hives, `BOOT.INI` and `$winnt$.inf` out of a VHD |
| `tools\regf_inspect.py` | Shows the structure of a hive file (needs Python) |
| `tools\Enable-KernelDebug.ps1` | Turns on kernel debugging over a named pipe |
| `tools\Start-KdBridge.ps1` | Runs `kd` against that pipe |

## Limits

- x86 and x64 only. Itanium media is refused.
- Files on a second CD (Tablet PC, Media Center) and `$OEM$` folders are not copied.
- Third-party storage drivers (the F6 floppy) are not supported.
- Computer types that are not ACPI show a warning. Only `e_isa_up` has been tested, with Windows 2000 on VMware.

## License

Copyright (C) 2026 CodingWonders

USETUP-NG is free software under the [GNU General Public License v3.0](LICENSE). It comes without any warranty.

This covers the scripts and the documentation of this project. It has no Windows files: you need your own setup media and product keys, under the license of Microsoft.
