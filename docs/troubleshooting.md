# Troubleshooting

- [The script stops](#the-script-stops)
- [Windows does not start](#windows-does-not-start)
- [GUI setup](#gui-setup)
- [After the installation](#after-the-installation)
- [Collecting information](#collecting-information)

## The script stops

| Message | What to do |
|---|---|
| `Run this script from an elevated PowerShell window` | Open PowerShell with *Run as administrator*. Only `-ListOptions` works without it |
| `TXTSETUP.SIF was not found` | Give the ISO, the root of the CD, or its `I386` or `AMD64` folder. Media of Vista or later has no such file |
| `Only x86 (i386) and x64 (amd64) are supported` | The media is for another architecture, such as Itanium |
| `its I386 folder with the 32-bit files is missing` | x64 media needs both `AMD64` and `I386`. Give the whole CD, or copy both folders |
| `The media has no computer type` / `no storage driver` | Use a name that `-ListOptions` shows |
| `bootsect.exe was not found` | Use `-NoBoot` and prepare the boot with another tool |
| `already exists. Use -Force` | Add `-Force` to replace it. A replaced VHD cannot be recovered |
| `is attached. Detach it first` | Another program has the VHD open, or an earlier run was closed. `Dismount-DiskImage` detaches it |
| `is on a GPT disk` | NT 5.x needs an MBR disk |
| `is a logical drive` | Use a primary partition. With `-NoBoot`, a logical drive is accepted, and you prepare the boot with another tool |
| `MB free, and the installation needs about` | Free some space, use a larger volume, or add `-NoCdCopy`. `-Force` goes on with a warning |
| `is on the disk this computer starts from` | Protection: choose another disk |
| `is not empty. Give another -WorkFolder` | The folder has files of another run |
| `cannot be installed unattended without a product key` | Add `-ProductKey`. See [unattended.md](unattended.md#product-keys) |
| `SETUPREG.HIV has no product data` | The media is damaged or modified. Try the original |

When the script fails, it dismounts what it mounted and keeps the work folder, whose path it shows.

### No ISO can be mounted

If the script says *Windows did not mount ... in 60 seconds*, the CD-ROM driver of the computer is probably stuck. In Device Manager, the virtual DVD drive then has error 38. It affects every ISO, not just this one, and can happen after the last mounted one is dismounted. Restarting the computer clears it: shut down your VMs first.

You can go on without restarting if [7-Zip](https://www.7-zip.org) is installed. The script then extracts the disc to a temporary folder, uses that, and deletes it at the end. This happens by itself with any disc that Windows cannot mount.

## Windows does not start

| Symptom | Likely cause |
|---|---|
| Blue screen 0x7B (`INACCESSIBLE_BOOT_DEVICE`) | The disk controller has no driver. Add it to `-BootDrivers`, or connect the disk to an IDE controller |
| `NTLDR is missing`, or a black screen with a cursor | The partition is not active, or the boot files are missing. Was `-NoBoot` used? |
| `Windows could not start because of a computer disk hardware configuration problem` | `BOOT.INI` points to another disk. Give the right `-RDisk` |
| The blue text-mode setup appears | The computer started from the CD. Put the hard disk first |
| A stop or hang early in the boot | Often the wrong HAL. Check `-ComputerType` |
| Nothing at all in a Hyper-V VM | The VM is Generation 2. It has to be Generation 1 |

## GUI setup

**It says *Setup is being restarted*.** On the first boot, the disk was made with an early version of the scripts. It is harmless, and setup continues; a new build does not show it. On a later boot it is right: setup was interrupted and is starting again. [How it works](how-it-works.md#restarting-an-interrupted-setup) has the details.

**It asks for files or for the CD.** Setup reads them from the hidden folder `C:\CD`. Check that it is there and complete. With `-NoCdCopy`, and on disks made before the scripts copied the CD, the setup CD has to be in the drive.

**Windows 2000 is very slow at *Saves settings* and *Removes any temporary files* in Hyper-V.** New builds deal with this by themselves: a window covers the progress bar during those steps, and closes when the countdown to the restart appears. On a disk made earlier, press **Shift+F10** to get a command window that does the same. Setup then finishes within a minute.

Setup moves the bar for each of about 2,400 system files. In the 16-color mode of Windows 2000, Hyper-V has to emulate every access to the screen: we counted about 1,400 a second with the bar visible, and 2 with a window over it. Meanwhile, the check of the files has to wait. VMware is much faster at this.

**Windows 2000 with SP3 says *The Logon User Interface DLL msgina.dll failed to load*.** This is a bug of SP3 ([KB 329316](https://ftp.zx.net.nz/pub/archive/ftp.microsoft.com/MISC/KB/en-us/329/316.HTM)), and SP4 fixes it. It comes and goes: `winlogon.exe` needs the registry key `HKLM\SYSTEM\CurrentControlSet\Control\NetworkProvider\HwOrder`, which `services.exe` makes at each start, and sometimes it looks for the key too early. Press Restart until Windows logs on, then install SP4. Prefer media with SP4. New builds already have the key, which should avoid the error with SP3 too.

**It stops with error 14001, or Server 2003 says that it cannot check the licence (0x80004005) at the logon.** The disk was made with an early version of the scripts. Build it again. [The findings](server-2003-and-x64.md) explain both.

**It does not accept the product key.** Retail, OEM and volume licence media take different keys. Use one for that media.

**It asks questions although there is an answer file.** An answer is missing, or it has a value that setup does not accept. `setuplog.txt` and `setuperr.log` in the Windows folder say more.

**USB keyboard and mouse do nothing on the first pages.** XP starts them only after it installs devices. Use a PS/2 or virtual keyboard until then, or see [unattended.md](unattended.md#computers-with-only-usb-input).

## After the installation

| Symptom | Explanation |
|---|---|
| Windows says it is an evaluation copy, or 2000 stops with 0x9A | The disk was made before the licence data fix. It cannot be repaired: install again. If the script said `This is evaluation media`, it is a real evaluation copy |
| XP asks for activation | Normal for retail and OEM media |
| XP says that the resolution and colors are very low | Expected with `-Resolution 640x480` |
| *Getting Started with Windows 2000* appears at each logon | Normal. Clear *Show this screen at startup* |
| The user logs on without being asked | `-Unattended` sets that up. Change it with `control userpasswords2` |

## Collecting information

To see every step of the installer, run it again with `-DebugLog`. [Installing](install.md#see-everything-it-does) explains what it shows and how to save it to a file.

Take screenshots of a boot at chosen times:

```powershell
.\Test-NT5Boot.ps1 -VhdPath D:\vm\xp.vhd -ScreenshotSeconds 10, 30, 60, 120
```

Take the registry hives and `$winnt$.inf` out of a VHD that is not in use, and look at a hive:

```powershell
.\tools\Export-Hives.ps1 -VhdPath D:\vm\xp.vhd -OutputFolder D:\vm\hives
```

```powershell
python .\tools\regf_inspect.py D:\vm\hives\system
```

`$winnt$.inf` may contain your product key. Remove it before you share these files.

For blue screens without an obvious cause, [tools.md](tools.md#kernel-debugging) explains how to attach a kernel debugger.
