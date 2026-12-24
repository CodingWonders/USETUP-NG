# How it works

Setup of Windows 2000, XP and Server 2003 has two halves. Text-mode setup is the blue screen that copies files. GUI setup is the graphical part, which installs devices and asks for names. USETUP-NG does the work of the first half from another Windows, and lets Microsoft's second half run unchanged.

- [Overview](#overview)
- [Reading the media](#reading-the-media)
- [Files](#files)
- [Registry](#registry)
- [What text-mode setup adds itself](#what-text-mode-setup-adds-itself)
- [Restarting an interrupted setup](#restarting-an-interrupted-setup)
- [Handing over to GUI setup](#handing-over-to-gui-setup)
- [Boot](#boot)
- [Server 2003 and x64 editions](#server-2003-and-x64-editions)
- [Differences from text-mode setup](#differences-from-text-mode-setup)

## Overview

```
setup media                           target volume
-----------                           -------------
TXTSETUP.SIF  --- file lists ------>  \WINDOWS, \WINNT
*.??_, *.cab  --- expanded -------->  \WINDOWS\system32\...
HIVE*.INF     --- AddReg entries -->  \WINDOWS\system32\config\system, software, default, userdiff
SETUPREG.HIV  --- defaults -------->  (the same system hive)
answers       --------------------->  \WINDOWS\system32\$winnt$.inf
NTLDR, ...    --------------------->  \NTLDR, \NTDETECT.COM, \BOOT.INI, boot sector
```

Everything that can be wrong with the parameters is checked before the first change.

## Reading the media

`TXTSETUP.SIF` drives text-mode setup, and it drives this script too. It is read twice. The first time finds the code pages in `[nls]`. The second time uses the OEM code page of the language, because texts and long file names in that file are written in it. INF files are read in the ANSI code page. Without this, accented file names come out wrong.

`MajorVersion` has to be 5 and `Architecture` i386 or amd64, or the script stops.

## Files

1. The media is copied to a work folder. Compressed files (`*.??_`) are expanded with `expand.exe`, which gives them the long name they have inside. If several share one, each is expanded again to the name that it has on the media. [Server 2003 needs this](#files-that-share-a-name).
2. The cabinets in `DriverCabName` are extracted in order. The one of the service pack is last, so its files win.
3. The folders in `[WinntDirectories]` are created.
4. A list of files is made. The first entry for a target name wins, so the order matters:
   1. the kernel, HAL and class drivers, renamed as `[SpecialFiles]` and `[hal]` say
   2. bus, storage, keyboard, mouse and video drivers
   3. code pages, case table and fonts of the language
   4. everything in `[SourceDisksFiles]` and `[SourceDisksFiles.x86]` (`.amd64` on x64 media) that is meant for a clean installation
5. The files are copied with robocopy, in groups for each folder. Every copy uses as many threads as the computer has processors (`/MT`), up to the 128 that robocopy takes.

The fields of a `[SourceDisksFiles]` line that matter here, counting from 0:

| Field | Meaning |
|---|---|
| 0 | Source disk. Disks other than `I386` are optional CDs, and their files are skipped |
| 1 | Subfolder on the media |
| 7 | Number of the target folder in `[WinntDirectories]` |
| 9 | Clean installation: 0 copies, 1 only replaces an existing file, 2 copies if there is none, 3 never copies |
| 10 | New name, which may refer to `[Strings]` |

Files with an empty field 9 depend on the hardware or language, and steps 1 to 3 of the list take care of them.

## Registry

`lib\InfHive.cs` builds the hives. It opens them as private application hives, so nothing is ever mounted under `HKEY_LOCAL_MACHINE` of your computer.

The INF files in `[HiveInfs.Fresh]` are applied in order. Their roots go to these hives:

| Root in the INF | Hive |
|---|---|
| `HKLM\SYSTEM\CurrentControlSet` | `system`, under `ControlSet001` |
| `HKLM\SYSTEM` | `system` |
| `HKLM\SOFTWARE` | `software` |
| `HKCR` | `software`, under `Classes` |
| `HKCU`, `HKU\.DEFAULT` | `default` |
| `HKR` | `userdiff` |

The hives are saved in the standard format that Windows 2000 and XP read. `SAM` and `SECURITY` are created empty, and Windows fills them in.

Some media has irregular lines, and the reader follows what text-mode setup does with them:

- Line ends of CR CR LF, which look like empty lines in the middle of an entry.
- A backslash at the end of a line that is not a continuation.
- Flags that are not a number (`REG_DWORD`), which count as 0.
- Numbers in hexadecimal without `0x`.
- The *overwrite only* flag (0x20), which is ignored.

## What text-mode setup adds itself

The INF files alone do not make a system that starts. Text-mode setup writes these parts from its own code, and so does the script:

| Part | Without it |
|---|---|
| Code pages, case table and OEM font in `Control\Nls` | The loader does not find its files |
| `CriticalDeviceDatabase`, from `[HardwareIdsDatabase]` | Blue screen 0x7B |
| Resource and PCI settings, copied from `SETUPREG.HIV` | Blue screen 0x7B |
| `Start=0` for bus and storage drivers | Blue screen 0x7B |
| Services for PS/2, serial and USB input | No keyboard or mouse in GUI setup |
| The pristine hardware profile (`IDConfigDB`) | The kernel has nothing to make the profile in use from |
| `MountedDevices` | The system volume may not be `C:` |
| `Setup\SystemPrefix` | *Evaluation copy* notices, or blue screen 0x9A |
| `Setup\Pid` | GUI setup refuses the product key |
| `ProductOptions\ProductSuite`, on media that has suites | Windows does not know that it is, for example, the Enterprise edition |

`SystemPrefix` is 8 bytes with licence data: evaluation time, licensed processors and whether it is a server. The script reads those from the `setupdd` key of `SETUPREG.HIV` on the media and packs them as text-mode setup does. GUI setup does not check whether the value is there. If it is missing, it reads whatever is in memory and may take it for an evaluation period.

`SETUPREG.HIV` is in a form that current Windows refuses to load, so `InfHive.cs` has its own reader for it.

## Restarting an interrupted setup

If the computer is turned off during GUI setup, setup starts that half again at the next boot. Two things make this work:

- `system32\config` has copies of the hives as they were before GUI setup: `system.sav`, `software.sav` and `default.sav`.
- `sprestrt.exe`, listed in `BootExecute`, runs at every boot until GUI setup ends. It looks at `HKLM\SYSTEM\Setup\RestartSetup`:

| `RestartSetup` | Meaning | What `sprestrt` does |
|---|---|---|
| 0 | First boot | Sets it to 1 and says nothing |
| 1 | GUI setup had already started | Says *Setup is being restarted* and puts the `.sav` copies back |

So the hive that boots has to have 0, and the `.sav` copy has to have 1, which makes a restored copy count as a restart too. The script does what `setupdd.sys` does: it sets 1, saves the copies, sets 0, and saves the hives.

Early versions left 1 in both. The installation worked, but the first boot showed *Setup is being restarted* although nothing had been interrupted.

## Handing over to GUI setup

These values in `HKLM\SYSTEM\Setup` make Windows run setup instead of the logon screen:

| Value | Data |
|---|---|
| `SetupType` | 1 |
| `SystemSetupInProgress` | 1 |
| `CmdLine` | `setup -newsetup` |
| `SystemPartition` | Device name of the partition |

`system32\$winnt$.inf` tells GUI setup how text-mode setup ran: the source, the product type, whether it is an upgrade, and the answers. Without it, setup stops with *Internal Setup data structures are corrupted*. `UnattendSwitch` has to be in its `[data]` section, not only in `[Unattended]`.

### Where GUI setup finds its files

`sourcepath` in `[data]` is a device path. Text-mode setup writes `\device\cdrom0\`. These scripts write the partition and the folder with the copy of the CD, for example `\device\harddisk0\partition1\CD`.

GUI setup turns it into `C:\CD`, and saves that in `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup` as `SourcePath` and `ServicePackSourcePath`. Files are then read from the `I386` folder in there. Files such as `CDROM_IP.5` or `WIN51IP.SP3` in the root of the CD tell setup which CD it is, so they have to be in the copy too.

`WINNT32.EXE` does the same with its `$WIN_NT$.~LS` folder, which setup deletes at the end. It only does that when `msdosinitiated` is `yes`, and here it is `no`, so the copy stays.

### The window over the progress bar

This is the patch [`w2k-progress-cover`](patches.md).

At the end of GUI setup, Windows 2000 moves its progress bar for each of about 2,400 files. Hyper-V emulates every access to the 16-color screen, so that takes minutes. With the bar covered it takes less than one.

1. `RunOnce` in the `SOFTWARE` hive starts `system32\usetupng.cmd` in the middle of GUI setup.
2. It ends at once if the ACPI tables of the computer are not from Hyper-V (`MSFTVM`).
3. It waits for `repair\secsetup.inf`, which setup makes some seconds before the first slow step, and opens the window.
4. The window closes when setup writes to `setupact.log` that it has finished, just before the countdown.

The text of that last message comes from `SYSSETUP.DLL` on the media (number `0xEE96`), so it is in the language of the media. `findstr` gets it from `usetupng.pat`, in the code page of the log, and compares the bytes. Tested in full in English, Spanish and Italian; Russian, Greek, Japanese and Chinese only with simulated messages. The window also closes on message `0xEE99`, a fatal error, so that it does not hide it. If the media does not have the message, the window stays until the restart.

## Boot

`bootsect /nt52` writes the boot sector and the MBR code. `NTLDR`, `NTDETECT.COM` and, on media that has it, `BOOTFONT.BIN` are copied from the media. `BOOT.INI` gets one entry, in the OEM code page. XP with SP2 or later, and XP x64, also get `/noexecute=optin`. Server 2003 with SP1 or later gets `/noexecute=optout`.

`-NoBoot` skips all of this, for when another tool prepares the boot.

## Server 2003 and x64 editions

Both are NT 5.2. The way this version packs its licence data comes from the code of its `setupdd.sys`, in x86 and x64.

### Licence data of NT 5.2

The `setupdd` key of `SETUPREG.HIV` has four numbers: evaluation minutes, one that is not used here, licensed processors, and product suites.

- **Processors.** In `SystemPrefix`, 2000 and XP keep the inverse of the number of processors minus one. NT 5.2 keeps its base 2 logarithm in the same bits: 3 is 8 processors. It only takes powers of two, up to 32 on x86 and 64 on x64.
- **Suites.** Each bit is a name in `ControlSet001\Control\ProductOptions\ProductSuite`. Bit 1 is `Enterprise`, bit 7 `DataCenter` and bit 10 `Blade` (Web Edition).

### Side-by-side assemblies

`[asmcabs]` in `TXTSETUP.SIF` names a cabinet, `ASMS01.CAB`, and the folder to unpack it to, `WinSxS`. GUI setup of NT 5.2 needs it there from the start, and otherwise stops with *One of the components that Windows needs to continue setup could not be installed* (error 14001). XP has no such section: its assemblies are in the `ASMS` folder of the CD, and GUI setup installs them itself.

### Files that share a name

Server 2003 media has five files with `dpcdll.dll` inside: `DPCDLL.DL_`, and `KNENTDPC`, `KNSTDDPC`, `KNEVLDPC` and `KNVLKDPC` for other kinds of licence. Expanded all at once, the last one wins. It was the one for volume licences, and with another kind of key Windows then stops at the logon with *A problem is preventing Windows from accurately checking the license for this computer* (0x80004005). `TXTSETUP.SIF` asks for `dpcdll.dll`, which is `DPCDLL.DL_`.

### Files of x64 media

An x64 CD has two folders. `AMD64` has `TXTSETUP.SIF` and the 64-bit files. `I386` has the 32-bit files for `SysWOW64`, and also `NTLDR` and `NTDETECT.COM`.

The 32-bit files have a `w` in front of their name (`wshell32.dll`), and `TXTSETUP.SIF` gives them their real one. They are expanded to a folder of their own and only looked for there. Otherwise, a missing 32-bit file could be replaced with the 64-bit one of the same name, and nothing would say so.

The 32-bit part of the registry (`Wow6432Node`) comes from two more INF files, `HIVSFT32.INF` and `HIVCLS32.INF`. They are in `[HiveInfs.Fresh]` like the others.

## Differences from text-mode setup

- **No hardware detection.** You give the HAL and storage drivers, and all the input drivers are installed.
- **No third-party storage drivers** (the F6 floppy).
- **No `$OEM$` folders**, and no files from a second CD.
- **No upgrade or repair** of an existing Windows.
- **No partitioning or formatting** of existing disks.
