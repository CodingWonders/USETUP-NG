# Installing

How to use `USETUPNG.ps1`, from the first command to the Windows desktop. For an installation without questions, read [unattended.md](unattended.md) too.

- [What you need](#what-you-need)
- [Quick start](#quick-start)
- [1. Choose the source](#1-choose-the-source)
- [2. Look at the media](#2-look-at-the-media)
- [3. Choose the target](#3-choose-the-target)
- [4. Choose the hardware](#4-choose-the-hardware)
- [5. Read the output](#5-read-the-output)
- [6. Start it](#6-start-it)
- [All parameters](#all-parameters)

## What you need

| Item | Why |
|---|---|
| Windows with PowerShell 5.1 or 7 | Runs the scripts |
| An elevated window | Disks, privileges for registry hives, and the boot sector |
| x86 or x64 setup media of Windows 2000, XP or Server 2003 | The scripts contain no Windows files |
| The Hyper-V PowerShell module | Only to create VHDs (`-VhdPath`) and for the test scripts |
| `bootsect.exe` | Only without `-NoBoot`. It writes the NT 5.x boot sector and the MBR code |

If PowerShell refuses to run scripts, allow them for the current window only:

```powershell
Set-ExecutionPolicy -Scope Process Bypass
```

## Quick start

```powershell
.\USETUPNG.ps1 -Source D:\iso\xp.iso -VhdPath D:\vm\xp.vhd
```

```powershell
.\Test-NT5Boot.ps1 -VhdPath D:\vm\xp.vhd
```

The first command makes a VHD that is ready for GUI setup. The second one starts it in a new Hyper-V VM and opens its console. No CD is needed: the disk has a [copy of it](#the-copy-of-the-setup-cd).

## 1. Choose the source

`-Source` takes any of these:

- a setup ISO, which is mounted and then dismounted. Several installations can use the same ISO at once: the last one to finish dismounts it. If you had mounted it yourself, it stays mounted
- the root of a setup CD, or a copy of one
- an `I386` folder, or the `AMD64` folder of x64 media with its `I386` folder next to it

The script looks for `TXTSETUP.SIF` in that folder and in its `AMD64` and `I386` folders. The version, language, service pack, file lists and driver cabinets all come from the media, so there is nothing to select.

## 2. Look at the media

```powershell
.\USETUPNG.ps1 -Source D:\iso\xp.iso -ListOptions
```

This shows the version, the default Windows folder, the computer types for `-ComputerType` and the storage drivers for `-BootDrivers`. It changes nothing and needs no elevation.

## 3. Choose the target

### A new VHD

```powershell
.\USETUPNG.ps1 -Source D:\iso\xp.iso -VhdPath D:\vm\xp.vhd -VhdSize 20GB
```

The VHD is dynamic, with an MBR and one active NTFS partition. The default size is 8 GB. An existing file is only replaced with `-Force`, and never while it is attached.

Use `.vhd` for Hyper-V Gen1 VMs and for other virtualization software that reads VHDs. `.vhdx` also works, in Hyper-V.

### An existing volume

```powershell
.\USETUPNG.ps1 -Source E:\ -TargetDrive X:
```

The volume is never formatted, and you have to confirm before anything is written. The script refuses:

- the disk this computer starts from
- GPT disks, because NT 5.x cannot start from them
- logical drives, because only a primary partition can be made active. `-NoBoot` allows them
- anything that is not NTFS or FAT32
- a volume that already has the Windows folder, unless you give `-Force`
- a volume without enough free space for Windows, as the media states it, and the [copy of the setup CD](#the-copy-of-the-setup-cd). With `-Force`, this is only a warning

Unless you use `-NoBoot`, the MBR code and boot sector are replaced and the partition becomes the active one. **Another system on that disk may stop starting.**

Add `-WhatIf` to stop before any change.

### Which disk number

`BOOT.INI` refers to disks by the order in which the BIOS of the *target* computer lists them. `-RDisk 0`, the default, is right if Windows will be on the first disk. Use another number if the disk will be, for example, the second one.

## 4. Choose the hardware

Text-mode setup detects the hardware. An offline installation cannot, so you describe it.

### Computer type (HAL)

**Windows 2000 on VMware: use `-ComputerType acpipic_up`.** The HALs that use the APIC are slow there. Spanish SP4 took 16 min 27 s to the desktop with `acpiapic_up`, 6 min 19 s with `acpipic_up` and 6 min 15 s with `e_isa_up`, although the last two ran side by side. `e_isa_up` has no ACPI, so the window over the progress bar does not open with it in Hyper-V.

| `-ComputerType` | For |
|---|---|
| `acpiapic_up` (default) | ACPI computers with an APIC and one processor. Suits a VM with one processor |
| `acpiapic_mp` | The same with several processors. Also installs the multiprocessor kernel |
| `acpipic_up` | ACPI without an APIC. The fast one for Windows 2000 on VMware |
| `e_isa_up` | Standard PC, without ACPI. Windows cannot turn the computer off |

x64 media only has `acpiapic_up` and `acpiapic_mp`.

The media may list more, which `-ListOptions` shows. Of the ones that are not ACPI, only `e_isa_up` has been tested, with Windows 2000 on VMware. The others give a warning. The wrong type usually means that Windows does not start, so go by the hardware.

### Storage drivers

`-BootDrivers` lists the drivers that start at boot. The default (`atapi`, `pciide`, `intelide`) suits IDE disks. If the disk needs a driver that is not in the list, Windows stops with blue screen 0x7B.

The list you give replaces the default one, so repeat the ones you still need:

```powershell
.\USETUPNG.ps1 -Source E:\ -TargetDrive X: -BootDrivers atapi, pciide, intelide, symc8xx
```

Only drivers that are on the media can be used. There is no equivalent of the F6 floppy.

### Keyboard and mouse

The PS/2, serial and USB drivers on the media are always installed.

## 5. Read the output

A good run ends like this (numbers vary with the media):

```
Files not found on the media: 0
...
Entries applied: 12178, skipped (roots not built): 0, errors: 0
...
Kernel present: True; files installed: 3373
=== Microsoft Windows XP Professional installed. Start it to continue in GUI setup
```

Check three things:

1. **Files not found on the media** should be 0. Missing files are listed by name.
2. **errors** in the registry line should be 0. The lines that failed are listed after it.
3. **Kernel present** should be `True`.

`Files on another CD (optional editions), skipped` is normal for media with a second CD, such as Tablet PC or Media Center.

If the script stops with an error, the work folder is kept and its path is shown. `robocopy.log` is in there.

### The copy of the setup CD

GUI setup reads more files from the setup CD. So that you do not need it, the whole CD is copied to `CD`, a hidden folder in the root of the partition, and setup is told to use that.

- It takes the size of the CD, usually 350 to 650 MB.
- Windows keeps `C:\CD` as its installation source. Adding Windows components or restoring a system file later does not ask for the CD either.
- You can delete the folder once Windows is installed. Windows then asks for the CD when it needs a file from it.
- If `-Source` is an `I386` folder, only that folder is copied (for `AMD64`, that one and `I386`), with the small files that identify the CD.
- With `-TargetDrive`, an existing `CD` folder stops the script. `-Force` copies over it, without deleting what is there.

`-NoCdCopy` does not make the copy. The CD then has to be in the drive during GUI setup.

### See everything it does

```powershell
.\USETUPNG.ps1 -Source D:\iso\xp.iso -VhdPath D:\vm\xp.vhd -DebugLog
```

`-DebugLog` adds these lines to the normal output, in magenta:

- the parameters, and the time at which each step starts
- the full `robocopy`, `expand` and `bootsect` commands, and every file they list
- each file with its source and target, and the ones skipped because they depend on the hardware or language
- each registry key and value, with its hive, type and data
- `$winnt$.inf` and `BOOT.INI`, line by line

There are tens of thousands of lines, so it is easier to read in a file. `*>` saves all the output, and nothing is shown in the window:

```powershell
.\USETUPNG.ps1 -Source D:\iso\xp.iso -VhdPath D:\vm\xp.vhd -DebugLog *> D:\vm\debug.log
```

Product keys and passwords are replaced with `(hidden)`. Names of users, computers and folders are not, so look through the file before you share it.

`-ListOptions` also takes `-DebugLog`. It is not the same as `-Debug`, a common parameter of PowerShell that adds nothing here.

## 6. Start it

Start the computer or VM. The setup CD is not needed, unless you used `-NoCdCopy`. The script leaves the disk where text-mode setup would, just before the first restart.

For your own Hyper-V VM, use Generation 1, connect the VHD to the IDE controller, and put IDE before CD in the startup order. If there is a CD in the drive and it goes first, the VM may start Microsoft's text-mode setup instead.

GUI setup then runs as usual, and asks for the product key, names and network settings unless there is an answer file.

## All parameters

| Parameter | Default | Description |
|---|---|---|
| `-Source` | required | ISO, setup CD, copy of a CD, or `I386` or `AMD64` folder |
| `-VhdPath` | | VHD or VHDX to create |
| `-VhdSize` | `8GB` | Size of the new VHD, from 1 GB to 127 GB |
| `-TargetDrive` | | Existing volume to install to, instead of `-VhdPath` |
| `-ListOptions` | off | Only shows what the media offers |
| `-WindowsFolder` | from the media | `WINNT` or `WINDOWS`, unless you give another name. No spaces |
| `-ComputerType` | `acpiapic_up` | HAL |
| `-BootDrivers` | `atapi, pciide, intelide` | Storage drivers that start at boot |
| `-AnswerFile` | none | Your own `WINNT.SIF` or `UNATTEND.TXT` |
| `-Unattended` | off | Writes the answers for you |
| `-UserName` | `User` | With `-Unattended`: administrator account to create |
| `-ComputerName` | `USETUPNG-<number>` | With `-Unattended`: up to 15 letters, digits and hyphens |
| `-ProductKey` | none | With `-Unattended`: product key |
| `-Resolution` | Windows chooses | With `-Unattended`: for example, `640x480` |
| `-NoCdCopy` | off | Does not [copy the setup CD](#the-copy-of-the-setup-cd) to the partition. GUI setup then needs it in the drive |
| `-SkipPatches` | none | [Patches](patches.md) to leave out |
| `-AddPatches` | none | Optional [patches](patches.md) to use |
| `-NoBoot` | off | Writes no boot sector, loader files or `BOOT.INI`, and sets no active partition |
| `-RDisk` | `0` | Disk number for `BOOT.INI`, from 0 to 7 |
| `-WorkFolder` | new folder in `TEMP` | Folder for the expanded files, hives and logs. Its `staging` and `hives` folders have to be empty or missing |
| `-KeepWork` | off | Keeps the default work folder after a good run. One you name with `-WorkFolder` is always kept |
| `-Force` | off | Replaces an existing VHD, or installs over existing Windows and `CD` folders, even if the free space looks too small |
| `-DebugLog` | off | [Shows everything the script does](#see-everything-it-does) |
| `-WhatIf`, `-Confirm` | | The usual PowerShell ones |

The same text is available with:

```powershell
Get-Help .\USETUPNG.ps1 -Full
```
