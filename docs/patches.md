# Patches

A patch changes something of Windows itself, such as an error that a later service pack fixed. Each one is a `.ps1` file in the `patches` folder. `USETUPNG.ps1` loads all the files that it finds there, so to add a patch you only add a file. What text-mode setup would have done is not a patch, and is in the installer.

| Patch | For | What it does |
|---|---|---|
| `w2k-logon-key` | Windows 2000 | Prevents the error *The Logon User Interface DLL msgina.dll failed to load* of SP3 (KB 329316) |
| `w2k-progress-cover` | Windows 2000 | Covers the progress bar at the end of GUI setup. It [only acts in Hyper-V](how-it-works.md#the-window-over-the-progress-bar) |
| `w2k-file-cache` | Windows 2000 with `-Unattended` | Fills `system32\dllcache` [after the installation](unattended.md). It needs the copy of the CD |
| `w2k3-no-ie-hardening` | Server 2003 with `-Unattended` | **Optional.** Leaves out the [Enhanced Security Configuration of Internet Explorer](#internet-explorer-without-enhanced-security) |

`-ListOptions` shows the ones for a media. To leave some out, give their names, which are the file names without `.ps1`:

```powershell
.\USETUPNG.ps1 -Source D:\w2k.iso -VhdPath D:\vm\w2k.vhd -SkipPatches w2k-file-cache
```

To never use one, move its file out of the folder.

Optional patches are not used unless you ask for them:

```powershell
.\USETUPNG.ps1 -Source D:\w2k3.iso -VhdPath D:\vm\w2k3.vhd -Unattended -ProductKey XXXXX-XXXXX-XXXXX-XXXXX-XXXXX -AddPatches w2k3-no-ie-hardening
```

If one that you ask for is not for that media or those options, the installer stops before it changes anything. In [`configs.json`](tools.md#configsjson), it is `"AddPatches": ["w2k3-no-ie-hardening"]` in the `options` of a configuration.

### Internet Explorer without enhanced security

Internet Explorer in Server 2003 blocks scripts and downloads on most sites, and warns about it at each new one. This is the Enhanced Security Configuration (ESC). Setup installs it as two Windows components, for administrators and for other users. Each one turns on an entry in Active Setup, which then changes the settings of every user at their first logon.

With this patch, the answer file leaves both components out. The entries stay in Active Setup with `IsInstalled` at 0, so Windows does not run them for anybody.

| With the patch | Without it |
|---|---|
| ![Internet Explorer says that ESC is not enabled](../screenshots/62_w2k3_ie_with_patch.png) | ![Internet Explorer says that ESC is enabled](../screenshots/63_w2k3_ie_without_patch.png) |
| ![Both IsInstalled values are 0](../screenshots/64_w2k3_active_setup_with_patch.png) | ![Both IsInstalled values are 1](../screenshots/65_w2k3_active_setup_without_patch.png) |

To turn ESC on later, add *Internet Explorer Enhanced Security Configuration* in *Add/Remove Windows Components*.

With your own answer file, add these lines instead:

```ini
[Components]
IEHardenAdmin=Off
IEHardenUser=Off
```

## Writing a patch

The file returns one hashtable:

```powershell
@{
    Description = 'Turns off the welcome window of Windows 2000'
    AppliesTo   = { param($Setup) $Setup.Version -eq '5.0' }
    Registry    = {
        param($Setup)
        $InfHive::SetDword('DEFAULT', 'Software\Microsoft\Windows\CurrentVersion\Policies\Explorer', 'NoWelcomeScreen', 1)
    }
}
```

| Entry | Type | Use |
|---|---|---|
| `AppliesTo` | script block, required | Returns whether the patch is for this installation. It runs before anything is changed |
| `Description` | text | For `-ListOptions` |
| `Optional` | `$true` or `$false` | If it is `$true`, the patch is only used with `-AddPatches` |
| `Registry` | script block | Runs when the files are in place and the registry hives are open. It can change both |
| `Answers` | script block | Returns lines for the end of the answer file. Only with `-Unattended` |
| `FirstLogon` | text | VBScript that runs at the first logon, before the restart into the account of the user. Only with `-Unattended` |

Patches run in the order of their file names. A file that returns something else, or has an entry that is not in the table, stops the installer before it changes anything.

**A patch is a script that runs with administrator rights.** Only add the ones you trust.

### $Setup

| Entry | Content |
|---|---|
| `Version`, `ServicePack` | For example, `5.0` and `3`. `ServicePack` is 0 if the media has none |
| `ProductType` | `winnt`, or `servernt` for a server |
| `Architecture` | `i386` or `amd64` |
| `ComputerType` | HAL, as in `-ComputerType` |
| `Unattended`, `CdCopy` | Whether `-Unattended` is used, and whether the CD is copied to the disk |
| `Sif`, `Ansi` | Sections of `TXTSETUP.SIF`, and the code page of the media |
| `WindowsFolder` | For example, `WINNT` |
| `Windows`, `System32` | Full paths on the disk that is being made. Not in `AppliesTo` |
| `Staging` | Folder with the expanded files of the media. Not in `AppliesTo` |

### Registry

`$InfHive` writes to the hives `SYSTEM`, `SOFTWARE`, `DEFAULT` and `USERDIFF`, with `CreateKey`, `SetString`, `SetDword`, `SetQword`, `SetMultiString` and `SetBinary`. In `SYSTEM`, use `ControlSet001`, as there is no `CurrentControlSet` yet. The functions of `lib\Common.ps1` are also there.

- `SetValue(hive, path, name, type, data)` writes a value of any type, from its `REG_*` number and its bytes.
- `DeleteValue(hive, path, name)` returns `$false` if there was nothing to delete. Put `[void]` before it if you do not need the answer.
- For a large DWORD, write `[uint32]::MaxValue` and not `0xFFFFFFFF`, which PowerShell reads as -1.

A function of the patch has to be inside the script block that uses it, and temporary files in `system32` should start with `usetupng`.

### FirstLogon

The code runs in a `Sub` of its own, in a script with `Option Explicit`. It can use `reg` (a `WScript.Shell` object), `winlogon` (path of the `Winlogon` key, with a backslash at the end) and `net` (`WScript.Network`).
