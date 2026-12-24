# The other scripts

Run them from an elevated PowerShell window. `Test-NT5Boot.ps1` also works in a normal one if you are in the *Hyper-V Administrators* group.

## isotests\Start-IsoTest.ps1

Builds a disk from one of the configurations in `isotests\configs.json`, puts it in a new virtual machine and starts it. It works in a normal PowerShell window: it asks for administrator rights and continues in a new one.

```powershell
.\isotests\Start-IsoTest.ps1                              # menu
.\isotests\Start-IsoTest.ps1 -List                        # shows the configurations
.\isotests\Start-IsoTest.ps1 w2k-it-sp4 -Platform VMware  # one of them, in VMware
.\isotests\Start-IsoTest.ps1 -All                         # every configuration
.\isotests\Start-IsoTest.ps1 xp-en-sp3 -WhatIf            # what it would do
```

| Parameter | Default | Description |
|---|---|---|
| `-Name` | menu | One or more configurations, separated by commas. They run one after the other, and an error stops them |
| `-All` | off | Every configuration. If one fails, it goes on with the next, and it shows a summary at the end. The machines stay on |
| `-Platform` | the one in the JSON file | `HyperV`, `VMware`, or `None` to only make the disk |
| `-Options` | none | More parameters for `USETUPNG.ps1`, such as `@{ Resolution = '800x600' }`. Needs an elevated window |
| `-NoStart` | off | Makes the machine but does not start it |
| `-ConfigFile` | `configs.json` | Another JSON file |

Each run makes a new machine with the date and time in its name, and never replaces an earlier one. Its disk is in `isotests\vms`, in a folder with the same name. Those folders take some GB each, so [remove](#isotestsremove-isotestps1) the ones you do not need.

With the option `WorkFolder`, each build uses a new folder inside the one you give, with the name of the machine. They are kept after the build, and take about 1 GB each. Without the option, the temporary files are deleted.

VMware needs VMware Workstation with `vmcli.exe`, and VirtualBox to convert the disk. Its machines open in a maximized window, and the screen is stretched to it without changing its proportions (*View > Stretch Guest*).

### configs.json

The repository only has `configs.example.json`. Copy it to `configs.json`, and put in the names of your discs and your product keys.

```json
{
  "defaults": {
    "platform": "HyperV",
    "outputFolder": "vms",
    "memoryMB": 512,
    "options": { "Unattended": true, "UserName": "User" }
  },
  "presets": {
    "w2k-vmware": { "ComputerType": "acpipic_up" }
  },
  "configs": [
    {
      "name": "w2k-en-sp4",
      "title": "Windows 2000 Professional SP4, English",
      "iso": "w2k.iso",
      "vmwareGuest": "win2000pro",
      "options": { "ProductKey": "XXXXX-XXXXX-XXXXX-XXXXX-XXXXX" },
      "platforms": { "VMware": { "Preset": "w2k-vmware" } }
    }
  ]
}
```

- `name` has only letters, digits, dots, dashes and underscores. `title` is for the menu.
- `iso` and `outputFolder` are relative to the folder of the JSON file, or absolute.
- `options` can have any parameter of [`USETUPNG.ps1`](install.md) except the source and the target. `platforms` has the ones for a single platform. The order is `defaults`, `options`, `platforms` and `-Options`, and the last one wins.
- `presets` has named sets of options. `"Preset": "w2k-vmware"`, in any place with options, adds the ones of that preset. The options next to it win. This one sets the fast HAL for Windows 2000 on VMware.
- `vmwareGuest` is the type of machine for VMware: for example, `winNetEnterprise` for Server 2003 Enterprise and `winXPPro-64` for XP x64. The types that end in `-64` get an e1000 network card, as x64 Windows has no driver for the other one.
- For a build that [shows everything it does](install.md#see-everything-it-does), add `"DebugLog": true` to the `options` of a configuration, or to `defaults` for all of them.
- A configuration can have its own `platform` and `memoryMB`.
- To have a configuration for each platform, repeat it with another `name` and `platform`. The names that end in `-vmware` do this. `-All` runs both, and `-All -Platform` makes all of them, so each disc twice, for the same platform.

**The file has your product keys in plain text.** `.gitignore` leaves it, the discs and the machines out of Git. Do not share it.

## isotests\Remove-IsoTest.ps1

Removes the machines that `Start-IsoTest.ps1` made in Hyper-V and VMware, with their disks. It shows a list and deletes nothing until you type `YES`.

```powershell
.\isotests\Remove-IsoTest.ps1 -WhatIf       # only shows the list
.\isotests\Remove-IsoTest.ps1               # all of them
.\isotests\Remove-IsoTest.ps1 xp-*          # only the ones of these configurations
```

`-Force` does not ask. **The files do not go to the Recycle Bin**, and machines that are on are turned off without shutting Windows down.

It only looks at the output folder of `configs.json`, at folders with a name that `Start-IsoTest.ps1` gives. It leaves out a machine with a disk in another folder. It does not delete a `WorkFolder` of yours. Do not run it while a disk is being built.

## Test-NT5Boot.ps1

Starts a VHD in a new Hyper-V Generation 1 VM, opens its console and saves screenshots.

```powershell
.\Test-NT5Boot.ps1 -VhdPath D:\vm\xp.vhd -ScreenshotSeconds 10, 60, 300
```

| Parameter | Default | Description |
|---|---|---|
| `-VhdPath` | required | Disk to start. The VM uses the file itself, not a copy |
| `-IsoPath` | none | CD to insert. GUI setup only needs it if the disk was made with `-NoCdCopy` |
| `-VmName` | `NT5-` and the file name | There must not be a VM with this name |
| `-Memory` | `512MB` | |
| `-OutputFolder` | `screens`, next to the VHD | For the screenshots and the VM files |
| `-ScreenshotSeconds` | `10, 30, 60` | Seconds since the VM started |
| `-NoConnect` | off | Does not open the console |
| `-RemoveVm` | off | Turns off and removes the VM at the end. The VHD is kept |

**`-RemoveVm` turns the VM off without shutting Windows down.** Do not use it on an installation you want to keep.

Without `-RemoveVm`, the VM stays on after the last screenshot. Its checkpoints are disabled and it never starts by itself.

## tools\Fix-VMConnectMouse.ps1

On some versions of Windows, moving the mouse up in a VMConnect window moves the pointer of Windows 2000 or XP down, and the other way round. This helper corrects it. It needs no elevation:

```powershell
.\tools\Fix-VMConnectMouse.ps1
```

It runs until you choose Exit in the menu of its icon in the notification area, use `-Stop`, or sign out. It only acts while a VMConnect window has captured the mouse. If up and down are right without it, do not use it: it would swap them.

## Clear-NT5Boot.ps1

Copies an installed VHD without its boot data, to test tools that create the boot configuration. The copy has no `NTLDR`, `NTDETECT.COM`, `BOOT.INI` or `BOOTFONT.BIN`, no active partition and no MBR code. The disk signature and partition table are kept, and the original is not changed.

```powershell
.\Clear-NT5Boot.ps1 -VhdPath D:\vm\xp.vhd -CopyPath D:\vm\xp_noboot.vhd
```

`-Attach` leaves the copy attached without a drive letter. `-PartitionNumber` is 1 by default. `-Force` replaces an existing copy.

## tools\Export-Hives.ps1

Copies the hives, `BOOT.INI` and `$winnt$.inf` out of a VHD, which it attaches read-only. The VM has to be off.

```powershell
.\tools\Export-Hives.ps1 -VhdPath D:\vm\xp.vhd -OutputFolder D:\vm\hives
```

It finds `WINDOWS` or `WINNT` by itself. Give any other name with `-WindowsFolder`.

## tools\regf_inspect.py

Shows the header, checksum, cells and main boot keys of one or more hive files. It needs Python 3 and nothing else, and it only reads.

```powershell
python .\tools\regf_inspect.py D:\vm\hives\system
```

## Kernel debugging

Two scripts connect the Windows in a VM to `kd` through a virtual serial port. You need `kd.exe`, from the Windows SDK or the WinDbg app.

With the VM off, turn on debugging:

```powershell
.\tools\Enable-KernelDebug.ps1 -VhdPath D:\vm\xp.vhd -VmName NT5-xp
```

This adds `/debug /debugport=com1 /baudrate=115200` to `BOOT.INI` and connects COM1 of the VM to `\\.\pipe\nt5dbg`. Then start the debugger, and after it the VM:

```powershell
.\tools\Start-KdBridge.ps1 -Folder D:\vm\kd
```

- Lines that you add to `cmd.txt` in that folder are sent to `kd`.
- Its output is in `kd.log`, in the same folder.
- `-InitialBreak` stops at the first chance during the boot.
- Symbols come from Microsoft's public server and are kept in `symbols`.

To turn debugging off, remove the three options from `BOOT.INI`.
